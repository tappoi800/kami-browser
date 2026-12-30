import PDFKit
import UIKit
import WebKit

/// Looks for words on the pages of one site by reading them one after the other, from the page on screen outwards.
/// What was read stays in memory only, so that the next words are found at once.
@MainActor
final class SiteSearch: ObservableObject {
    enum State: Equatable {
        case idle, reading
        /// Ended by the person, or after a hundred pages.
        case paused
        /// All links of the page were read; the rest of the site was not.
        case near
        case done
        /// The site does not want to be read page after page.
        case refused
        case stopped(String)
    }

    /// After so many pages it asks before it goes on.
    static let portion = 100
    private static let lanes = 3
    private static let staysFresh: TimeInterval = 30 * 60

    @Published private(set) var state = State.idle
    @Published private(set) var hits: [SiteText.Hit] = []
    @Published private(set) var read = 0
    @Published private(set) var failed = 0
    @Published private(set) var typed = ""
    private(set) var start: URL?
    /// The list is on screen: nobody needs to be told of the end.
    var isShown = false
    /// Reading ended while nobody looked.
    var ended: () -> Void = {}

    private let sites: WKWebsiteDataStore
    private let makePage: () -> WebTab
    private var text = SiteText()
    private var crawl: SiteCrawl?
    private var words: [String] = []
    private var begun = Date.distantPast
    private var agent = ""
    private var worker: Task<Void, Never>?
    private var parser: WKWebView?
    private var hasRules = false
    /// One for all pages: the way to the site is opened once.
    private var session: URLSession?
    /// A place in the list, once given, stays: nothing moves away under the finger.
    private var places: [String: Int] = [:]
    private var isRunning = false

    init(sites: WKWebsiteDataStore, makePage: @escaping () -> WebTab) {
        self.sites = sites
        self.makePage = makePage
    }

    var isReading: Bool { state == .reading }
    var isWide: Bool { crawl?.isWide == true }
    var left: Int { crawl?.left ?? 0 }

    /// The results at hand belong to the site of this page.
    func covers(_ url: URL?) -> Bool {
        guard let url, let start else { return false }
        return SiteCrawl.isSameHost(url, start)
    }

    func search(_ typed: String, from page: WebTab) {
        let words = SiteText.words(typed)
        guard !words.isEmpty, let url = page.webView.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        halt()
        self.typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if self.words != words { places = [:] }
        self.words = words
        let goesOn = covers(url) && Date().timeIntervalSince(begun) < Self.staysFresh
        if !goesOn { forget() }
        state = .reading
        worker = Task { [weak self] in
            guard let self else { return }
            if goesOn, crawl.map({ $0.isWide || SiteCrawl.key($0.start) == SiteCrawl.key(url) }) == true {
                crawl?.look(for: words)
            } else {
                await begin(at: url, page)
            }
            guard !Task.isCancelled else { return }
            show()
            if let crawl, !crawl.isWide, crawl.left == 0, !crawl.rules.allow(Self.root(url, "/")) { return end(.refused) }
            await go()
        }
    }

    func goOn() {
        guard !isReading, crawl != nil else { return }
        state = .reading
        worker = Task { [weak self] in await self?.go() }
    }

    func widen() {
        guard !isReading, crawl?.isWide == false else { return }
        state = .reading
        worker = Task { [weak self] in
            guard let self else { return }
            let listed = await list()
            guard !Task.isCancelled else { return }
            crawl?.widen(with: listed)
            await go()
        }
    }

    /// The person ends it; it can go on later.
    func pause() {
        guard isReading else { return }
        halt()
        state = crawl == nil ? .idle : .paused
    }

    /// For good: the profile closes.
    func close() {
        halt()
        forget()
        typed = ""
        state = .idle
        session?.invalidateAndCancel()
        session = nil
        parser = nil
    }

    private func halt() {
        worker?.cancel()
        worker = nil
    }

    private func forget() {
        text = SiteText()
        crawl = nil
        start = nil
        hits = []
        places = [:]
        (read, failed) = (0, 0)
        hasRules = false
    }

    private func show() {
        var all = text.hits(for: words)
        let have = Set(all.map(\.id))
        // Their own text says it, before the page is read.
        for link in crawl?.named ?? [] {
            let key = SiteCrawl.key(link.url)
            if !have.contains(key) { all.append(.init(id: key, url: link.url, title: link.text, lines: [], count: 0)) }
        }
        for hit in all where places[hit.id] == nil { places[hit.id] = places.count }
        hits = all.sorted { places[$0.id, default: 0] < places[$1.id, default: 0] }
        read = text.count
    }

    // MARK: Reading

    private func begin(at url: URL, _ page: WebTab) async {
        if start == nil { begun = Date() }
        start = url
        agent = await ask(page.webView, "navigator.userAgent") as? String ?? ""
        var new = SiteCrawl(start: url, words: words)
        // Taken as it is on screen: nothing has to be loaded for it.
        let found = await ask(page.webView, PageScript.read + "\n__kamiRead.read(document, location.href)")
        guard !Task.isCancelled else { return }
        let here = Self.page(found, at: url)
        if let old = crawl { new.rules = old.rules }
        if !hasRules {
            await connect()
            if let answer = try? await fetch(Self.root(url, "/robots.txt"), most: 500_000), answer.status == 200, !answer.type.contains("html") {
                new.rules = RobotRules(String(decoding: answer.data, as: UTF8.self))
            }
            guard !Task.isCancelled else { return }
            hasRules = true
        }
        if let here {
            text.add(here)
            new.add(here.links, fromStart: true)
        }
        crawl = new
    }

    /// What the lanes of one go share.
    private final class Round {
        var fresh = 0, bad = 0, active = 0
        var verdict: State?
    }

    private func go() async {
        let spare = SpareTime()
        defer { spare.end() }
        await connect()
        let round = Round()
        // A few at once, not many: the site should not take it for an attack. One, where the site asks for pauses.
        let lanes = (crawl?.rules.pause ?? 0) > 0 ? 1 : Self.lanes
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<lanes { group.addTask { [weak self] in await self?.lane(round) } }
        }
        guard !Task.isCancelled else { return }
        end(round.verdict ?? (crawl?.isWide == true ? .done : .near))
    }

    private func lane(_ round: Round) async {
        while !Task.isCancelled, round.verdict == nil {
            guard let url = crawl?.next() else {
                // The others may still bring links.
                if round.active == 0 { return }
                try? await Task.sleep(nanoseconds: 100_000_000)
                continue
            }
            // Read already, on the way from another page. Its links lead on all the same.
            let key = SiteCrawl.key(url)
            if text.has(key) {
                if let page = text.page(key) { crawl?.add(page.links, fromStart: false) }
                continue
            }
            if round.fresh >= Self.portion {
                crawl?.putBack(url)
                round.verdict = .paused
                return
            }
            round.fresh += 1
            round.active += 1
            await take(url, round)
            round.active -= 1
            try? await Task.sleep(nanoseconds: UInt64(max(0.2, crawl?.rules.pause ?? 0) * 1_000_000_000))
        }
    }

    private func take(_ url: URL, _ round: Round) async {
        while UIApplication.shared.applicationState == .background, !Task.isCancelled { try? await Task.sleep(nanoseconds: 500_000_000) }
        do {
            let page = try await get(url)
            guard !Task.isCancelled else { crawl?.putBack(url); return }
            round.bad = 0
            guard let page else { return }
            crawl?.note(page.url)
            crawl?.add(page.links, fromStart: false)
            text.add(page)
            show()
        } catch {
            guard !Task.isCancelled else { crawl?.putBack(url); return }
            if case Trouble.busy = error {
                crawl?.putBack(url)
                round.verdict = .stopped("サイトから「少し待って」と言われたので、止めました。時間をおいて続けられます。")
                return
            }
            failed += 1
            round.bad += 1
            if round.bad >= 8 { round.verdict = .stopped("続けて読めなかったので、止めました。通信か、サイトの制限かもしれません。") }
        }
    }

    private func end(_ new: State) {
        show()
        state = new
        worker = nil
        if !isShown { ended() }
    }

    private enum Trouble: Error { case busy, no }

    /// Nil: no page with text, or not of this site.
    private func get(_ url: URL) async throws -> ReadPage? {
        let answer = try await fetch(url, most: 3_000_000)
        if answer.status == 429 || answer.status == 503 { throw Trouble.busy }
        guard answer.status == 200 else { throw Trouble.no }
        guard let start, SiteCrawl.isSameHost(answer.url, start) else { return nil }
        if answer.type == "application/pdf" {
            let data = answer.data, place = answer.url
            return await Task.detached(priority: .utility) { Self.pdf(data, at: place) }.value
        }
        guard answer.type.contains("html"), !answer.data.isEmpty else { return nil }
        let found = await parse(answer)
        let page = Self.page(found, at: answer.url)
        // Hardly any text but programs: such a page writes itself only when it runs.
        if let found = found as? [String: Any], (found["size"] as? Int ?? 0) < 200, (found["scripts"] as? Int ?? 0) > 0,
           let whole = await run(answer.url) { return whole }
        return page
    }

    private struct Answer: Sendable {
        var url: URL
        var status: Int
        var type: String
        var charset: String
        var data: Data
    }

    private func fetch(_ url: URL, most: Int) async throws -> Answer {
        if session == nil { await connect() }
        guard let session else { throw Trouble.no }
        return try await Self.fetch(url, most: most, session)
    }

    /// The person's cookies go only to the site itself: pages for members need them.
    private func connect() async {
        guard let host = start?.host?.lowercased() else { return }
        let cookies = await sites.httpCookieStore.allCookies()
        guard !Task.isCancelled else { return }
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 15
        settings.timeoutIntervalForResource = 40
        settings.httpAdditionalHeaders = ["User-Agent": agent, "Accept": "text/html,application/xhtml+xml,application/pdf;q=0.9,*/*;q=0.5"]
        settings.httpMaximumConnectionsPerHost = Self.lanes
        for cookie in cookies {
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if host == domain || host.hasSuffix("." + domain) { settings.httpCookieStorage?.setCookie(cookie) }
        }
        session?.finishTasksAndInvalidate()
        session = URLSession(configuration: settings)
    }

    nonisolated private static func fetch(_ url: URL, most: Int, _ session: URLSession) async throws -> Answer {
        let (bytes, response) = try await session.bytes(from: url)
        guard let response = response as? HTTPURLResponse else { throw Trouble.no }
        let type = response.mimeType?.lowercased() ?? ""
        var answer = Answer(url: response.url ?? url, status: response.statusCode, type: type, charset: response.textEncodingName ?? "", data: Data())
        // Pictures, films and the like are left alone as soon as they say what they are.
        guard response.statusCode == 200, type.contains("html") || type.contains("text") || type.contains("xml") || type == "application/pdf" else {
            bytes.task.cancel()
            return answer
        }
        let most = type == "application/pdf" ? 20_000_000 : most
        guard response.expectedContentLength <= Int64(most) else {
            bytes.task.cancel()
            return answer
        }
        for try await byte in bytes {
            answer.data.append(byte)
            if answer.data.count >= most { bytes.task.cancel(); break }
        }
        return answer
    }

    private static func root(_ url: URL, _ path: String) -> URL { URL(string: path, relativeTo: url)?.absoluteURL ?? url }

    /// The site's own list of its pages, if it has one.
    private func list() async -> [URL] {
        guard let start else { return [] }
        var waiting = crawl?.rules.lists ?? [], pages: [URL] = [], turns = 0
        if waiting.isEmpty { waiting = [Self.root(start, "/sitemap.xml")] }
        while !waiting.isEmpty, turns < 6, pages.count < 5000, !Task.isCancelled {
            let one = waiting.removeFirst()
            // Packed ones are not read.
            guard one.pathExtension.lowercased() != "gz", SiteCrawl.isSameHost(one, start) else { continue }
            turns += 1
            guard let answer = try? await fetch(one, most: 3_000_000), answer.status == 200, !answer.type.contains("html") else { continue }
            let found = SiteCrawl.listed(in: String(decoding: answer.data, as: UTF8.self))
            pages += found.pages
            waiting += found.lists
        }
        return pages
    }

    // MARK: From bytes to text

    private func ask(_ view: WKWebView, _ code: String) async -> Any? {
        await withCheckedContinuation { done in
            view.evaluateJavaScript(code, in: nil, in: .kami) { done.resume(returning: try? $0.get()) }
        }
    }

    /// An empty page takes the text apart. Nothing in it is run or loaded.
    private func parse(_ answer: Answer) async -> Any? {
        for _ in 0..<2 {
            let view = parser ?? {
                let configuration = WKWebViewConfiguration()
                configuration.websiteDataStore = .nonPersistent()
                let view = WKWebView(frame: .zero, configuration: configuration)
                view.loadHTMLString("", baseURL: nil)
                return view
            }()
            parser = view
            while view.isLoading, !Task.isCancelled { try? await Task.sleep(nanoseconds: 20_000_000) }
            let found: Any? = await withCheckedContinuation { done in
                view.callAsyncJavaScript(PageScript.read + "\nreturn __kamiRead.parse(data, charset, address);",
                                         arguments: ["data": answer.data.base64EncodedString(), "charset": answer.charset, "address": answer.url.absoluteString],
                                         in: nil, in: .kami) { done.resume(returning: try? $0.get()) }
            }
            if let found { return found }
            // iOS may have ended it to free memory.
            if parser === view { parser = nil }
        }
        return nil
    }

    private func run(_ url: URL) async -> ReadPage? {
        // One at a time: whole pages take memory.
        while isRunning, !Task.isCancelled { try? await Task.sleep(nanoseconds: 100_000_000) }
        guard !Task.isCancelled else { return nil }
        isRunning = true
        defer { isRunning = false }
        let tab = makePage()
        tab.downloadFolder = Browser.passingFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            tab.webView.stopLoading()
            try? FileManager.default.removeItem(at: tab.downloadFolder)
        }
        tab.load(url)
        guard await WholePage.ready(tab, unless: { Task.isCancelled }) else { return nil }
        var last = -1, page: ReadPage?
        // Until its text no longer grows.
        for _ in 0..<8 where !Task.isCancelled {
            guard let place = tab.webView.url, let start, SiteCrawl.isSameHost(place, start) else { return nil }
            let found = await ask(tab.webView, PageScript.read + "\n__kamiRead.read(document, location.href)")
            let size = (found as? [String: Any])?["size"] as? Int ?? 0
            page = Self.page(found, at: url)
            if size > 200, size == last { break }
            last = size
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return page
    }

    private static func page(_ found: Any?, at url: URL) -> ReadPage? {
        guard let found = found as? [String: Any], let lines = found["lines"] as? [String] else { return nil }
        let links = (found["links"] as? [[String]] ?? []).compactMap { one -> ReadPage.Link? in
            guard one.count == 3, let url = URL(string: one[0]) else { return nil }
            return .init(url: url, text: one[1], nofollow: !one[2].isEmpty)
        }
        return ReadPage(url: url, title: found["title"] as? String ?? "", lines: lines, links: links)
    }

    nonisolated private static func pdf(_ data: Data, at url: URL) -> ReadPage? {
        guard let file = PDFDocument(data: data), !file.isLocked else { return nil }
        var lines: [String] = [], size = 0
        for i in 0..<min(file.pageCount, 300) where size < 400_000 {
            let text = file.page(at: i)?.string ?? ""
            size += text.count
            lines += text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let name = (file.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return ReadPage(url: url, title: name ?? url.lastPathComponent, lines: lines)
    }
}
