import ImageIO
import UIKit

/// Gets the pictures of bookmarks that came from a file and were never opened, when the person asks for it.
/// Only the sites themselves are asked. Nothing is kept outside the profile's folder, and no cookies go along.
@MainActor
final class BookmarkLooks: ObservableObject {
    struct Progress: Equatable { var done = 0, all = 0 }

    @Published private(set) var progress: Progress?
    /// Something new to show, or the end with what to tell.
    var changed: () -> Void = {}
    var ended: (String) -> Void = { _ in }

    private static let lanes = 8
    private static let perSite = 2

    private let pictures: Pictures
    private var worker: Task<Void, Never>?
    private var line = PageLook.Line<Bookmark>([], each: 1) { _ in "" }
    private var session: URLSession?
    private var got = 0, missed = 0
    private var isOffline = false
    private var again: Set<UUID> = []
    private var lastShown = Date.distantPast

    init(pictures: Pictures) { self.pictures = pictures }

    var isWorking: Bool { worker != nil }

    func lacking(_ marks: [Bookmark]) -> [Bookmark] {
        marks.filter { !pictures.holds(Pictures.icon($0.id)) }
    }

    func fetch(_ marks: [Bookmark]) {
        guard worker == nil, !marks.isEmpty else { return }
        line = .init(marks, each: Self.perSite) { $0.url.host?.lowercased() ?? "" }
        (got, missed, isOffline, again) = (0, 0, false, [])
        progress = Progress(all: marks.count)
        let session = Self.newSession()
        self.session = session
        worker = Task { [weak self] in
            let spare = SpareTime()
            defer { spare.end() }
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<Self.lanes { group.addTask { [weak self] in await self?.lane(session) } }
            }
            guard !Task.isCancelled, let self else { return }
            finish()
            if isOffline { return ended("通信がつながらないので止めました。取れたのは\(got)件です") }
            ended(missed == 0 ? "アイコンを\(got)件取りました" : "アイコンを\(got)件取りました。\(missed)件は取れませんでした")
        }
    }

    /// The person ends it. What is there stays.
    func stop() {
        guard isWorking else { return }
        finish()
        ended("アイコンを取るのをやめました。取れたのは\(got)件です")
    }

    /// The profile closes.
    func close() {
        changed = {}
        ended = { _ in }
        finish()
    }

    private func finish() {
        worker?.cancel()
        worker = nil
        session?.invalidateAndCancel()
        session = nil
        progress = nil
        changed()
    }

    private func lane(_ session: URLSession) async {
        while !Task.isCancelled, !isOffline {
            if UIApplication.shared.applicationState == .background {
                try? await Task.sleep(nanoseconds: 500_000_000)
                continue
            }
            guard let (host, mark) = line.next() else {
                if line.left == 0, !line.isBusy { return }
                try? await Task.sleep(nanoseconds: 100_000_000)
                continue
            }
            await take(mark, of: host, session)
            // The same site gets a moment before the next.
            if !Task.isCancelled { try? await Task.sleep(nanoseconds: 250_000_000) }
            guard !Task.isCancelled else { return }
            line.done(host)
        }
    }

    private func take(_ mark: Bookmark, of host: String, _ session: URLSession) async {
        // An address that does something, or a file, is not touched.
        guard SiteCrawl.isSafe(.init(url: mark.url, text: "", nofollow: false)) else { return count(false) }
        do {
            let found = try await Self.look(at: mark.url, session)
            guard !Task.isCancelled else { return }
            // A picture that is there stays as it is.
            if let image = found.picture, !pictures.holds(Pictures.bookmark(mark.id)) { pictures.save(image, as: Pictures.bookmark(mark.id)) }
            if let icon = found.icon { pictures.save(icon, as: Pictures.icon(mark.id)) }
            count(found.icon != nil)
        } catch {
            guard !Task.isCancelled else { return }
            if case Trouble.busy = error { return count(false, 1 + line.drop(host)) }
            let code = (error as? URLError)?.code
            // Cut off while the app was away.
            if code == .networkConnectionLost || UIApplication.shared.applicationState == .background, again.insert(mark.id).inserted {
                return line.putBack(mark, of: host)
            }
            if code == .notConnectedToInternet || code == .dataNotAllowed { isOffline = true; return }
            count(false)
        }
    }

    private func count(_ good: Bool, _ number: Int = 1) {
        if good { got += number } else { missed += number }
        // Not for every single one: the list is drawn anew each time.
        guard Date().timeIntervalSince(lastShown) > 0.7 else { return }
        lastShown = Date()
        progress?.done = got + missed
        changed()
    }

    // MARK: Asking the sites

    private enum Trouble: Error { case busy, no }

    /// Keeps nothing on disk.
    static func newSession() -> URLSession {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 15
        settings.timeoutIntervalForResource = 40
        settings.httpCookieAcceptPolicy = .never
        settings.httpShouldSetCookies = false
        let version = UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")
        let agent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(version) Mobile/15E148 Safari/604.1"
        settings.httpAdditionalHeaders = ["User-Agent": agent, "Accept-Language": "ja,en;q=0.7"]
        return URLSession(configuration: settings)
    }

    nonisolated private static func look(at url: URL, _ session: URLSession) async throws -> (picture: UIImage?, icon: UIImage?) {
        var request = URLRequest(url: url)
        request.setValue("text/html,application/xhtml+xml,*/*;q=0.5", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw Trouble.no }
        guard response.statusCode == 200, response.mimeType?.lowercased().contains("html") == true else {
            bytes.task.cancel()
            throw response.statusCode == 429 || response.statusCode == 503 ? Trouble.busy : Trouble.no
        }
        // The pictures are named in the head; the rest is not loaded.
        var data = Data()
        let ends = [Data("</head>".utf8), Data("</HEAD>".utf8)]
        for try await byte in bytes {
            data.append(byte)
            if byte == 0x3E, ends.contains(data.suffix(7)) { break }
            if data.count >= 1_500_000 { break }
        }
        bytes.task.cancel()
        let page = response.url ?? url
        let look = PageLook(html: String(decoding: data, as: UTF8.self), at: page)
        async let picture = first(of: look.pictures.prefix(3), from: page, least: 60, most: 600, session)
        async let icon = first(of: look.icons.prefix(5), from: page, least: 16, most: 180, session)
        return await (picture, icon)
    }

    nonisolated private static func first(of places: ArraySlice<URL>, from page: URL, least: Int, most: Int, _ session: URLSession) async -> UIImage? {
        for place in places where !Task.isCancelled {
            if let image = await image(place, from: page, least: least, most: most, session) { return image }
        }
        return nil
    }

    /// Made small while it is read: covers can be huge.
    nonisolated static func image(_ place: URL, from page: URL, least: Int, most: Int, _ session: URLSession) async -> UIImage? {
        guard ["http", "https"].contains(place.scheme?.lowercased() ?? "") else { return nil }
        var request = URLRequest(url: place)
        request.setValue("image/*,*/*;q=0.5", forHTTPHeaderField: "Accept")
        // Some sites give their pictures only to their own pages. The site is enough for that.
        if let scheme = page.scheme, let host = page.host { request.setValue("\(scheme)://\(host)/", forHTTPHeaderField: "Referer") }
        guard let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200, data.count < 15_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
              min(width, height) >= least,
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                                                         kCGImageSourceThumbnailMaxPixelSize: most] as CFDictionary) else { return nil }
        return UIImage(cgImage: small)
    }
}
