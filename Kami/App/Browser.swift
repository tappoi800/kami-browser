import Combine
import SwiftUI
import UIKit
import WebKit

struct Settings: Codable, Equatable {
    var engine = SearchEngine.google
    var bookmarkCards = true
    var strongByDefault = false
    /// Text size of pages, in percent.
    var zoom = 100
}

/// Everything one profile holds: tabs, bookmarks, history, settings, what was kept. Saved as files in its
/// own folder. What sites keep is in the profile's own store.
@MainActor
final class Browser: ObservableObject {
    @Published private(set) var session: TabSession
    @Published private(set) var library: BookmarkLibrary
    @Published private(set) var history: History
    @Published private(set) var rules: SiteRules
    @Published var settings: Settings { didSet { save("settings.json", settings) } }
    /// Two pages at once. The current tab is always one of them.
    @Published private(set) var split: Split?

    struct Split: Equatable {
        var first: UUID
        var second: UUID
        var both: [UUID] { [first, second] }
        func other(_ id: UUID) -> UUID { id == first ? second : first }
    }

    let pool: WebPool
    let pictures: Pictures
    let shots: Shelf<WholeShot>
    let kept: Shelf<KeptPage>
    let downloads: Shelf<KeptFile>
    /// Opens only with a password: nothing of it may lie open outside its folder.
    let isLocked: Bool
    /// Called after something was written.
    var onSave = {}
    /// Tells the screen to show the current tab again.
    let shown = PassthroughSubject<Void, Never>()
    let notices = PassthroughSubject<Notice, Never>()

    /// Work behind the page, set by the screen that has the place for it.
    var keepLinks: ([KeptLink], UUID) -> Void = { _, _ in }
    var keepAgain: (KeptPage) -> Void = { _ in }
    /// How far that work is, from 0 to 1, or nothing.
    let working = CurrentValueSubject<Double?, Never>(nil)

    struct Notice {
        var text: String
        var action: String?
        var run: (() -> Void)?
    }

    /// Words on the pages of the site on screen.
    private(set) lazy var siteSearch = {
        let pool = self.pool
        return SiteSearch(sites: sites) { pool.loosePage() }
    }()
    /// What to go to on a page once it is there.
    private var goals: [UUID: (words: [String], line: String)] = [:]

    let vault: Vault
    private let sites: WKWebsiteDataStore
    private var pending: [String: DispatchWorkItem] = [:]
    private var writes: [String: () -> Void] = [:]

    init(vault: Vault, sites: WKWebsiteDataStore, isLocked: Bool = false) {
        self.vault = vault
        self.sites = sites
        self.isLocked = isLocked
        session = Self.load("session.json", in: vault) ?? TabSession()
        library = Self.load("bookmarks.json", in: vault) ?? BookmarkLibrary()
        history = Self.load("history.json", in: vault) ?? History()
        settings = Self.load("settings.json", in: vault) ?? Settings()
        rules = Self.load("rules.json", in: vault) ?? SiteRules()
        pool = WebPool(vault: vault.inside("pages"), sites: sites, downloads: isLocked ? Self.passingFolder : Self.openDownloads)
        pictures = Pictures(vault: vault.inside("pictures"))
        shots = Shelf(vault.inside("shots"))
        kept = Shelf(vault.inside("kept"))
        downloads = Shelf(vault.inside("downloads"))
        pool.rules = rules
        sweep()
    }

    /// Where the everyday profile's downloads go: the Files app shows them.
    nonisolated static var openDownloads: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("ダウンロード", isDirectory: true)
    }

    /// Files of a locked profile pass through here on their way in or out.
    nonisolated static var passingFolder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("passing", isDirectory: true) }

    /// A name in the folder that no file has yet.
    nonisolated static func freeFile(_ name: String, in folder: URL) -> URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = (name as NSString).lastPathComponent as NSString
        var file = folder.appendingPathComponent(name as String), n = 2
        while FileManager.default.fileExists(atPath: file.path) {
            let ext = name.pathExtension
            file = folder.appendingPathComponent("\(name.deletingPathExtension) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
            n += 1
        }
        return file
    }

    /// The profile closes: everything written, no page left alive.
    func shutDown() {
        saveNow()
        siteSearch.close()
        pool.closeAll()
        onSave = {}
        if isLocked { try? FileManager.default.removeItem(at: Self.passingFolder) }
    }

    func isPlaying() async -> Bool { await pool.isPlaying() }

    private func sweep() {
        let tabs = Set(session.allTabs.map(\.id))
        pool.sweep(keeping: tabs)
        var names = Set(tabs.map { Pictures.tab($0) })
        let before = vault.read(Self.replaced).flatMap { try? JSONDecoder().decode(BookmarkLibrary.self, from: $0) }
        for mark in library.bookmarks + (before?.bookmarks ?? []) { names.insert(Pictures.bookmark(mark.id)); names.insert(Pictures.icon(mark.id)) }
        pictures.sweep(keeping: names)
    }

    // MARK: Files

    private static func load<T: Decodable>(_ name: String, in vault: Vault) -> T? {
        guard vault.holds(name) else { return nil }
        if let data = vault.read(name), let value = try? JSONDecoder().decode(T.self, from: data) { return value }
        // Unreadable: keep it beside, so that nothing is lost by starting fresh.
        try? FileManager.default.moveItem(at: vault.file(name), to: vault.file("unreadable-\(Int(Date().timeIntervalSince1970))-\(name)"))
        return nil
    }

    private func save<T: Encodable>(_ name: String, _ value: T) {
        let vault = vault
        let write = { if let data = try? JSONEncoder().encode(value) { try? vault.write(data, as: name) } }
        pending[name]?.cancel()
        writes[name] = write
        let item = DispatchWorkItem { [weak self] in
            write()
            self?.writes[name] = nil
            self?.onSave()
        }
        pending[name] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
    }

    /// Writes everything now: the app may be ended at any time after it leaves the screen.
    func saveNow() {
        pending.values.forEach { $0.cancel() }
        writes.values.forEach { $0() }
        pending = [:]
        writes = [:]
        pool.saveStates()
    }

    private func change(_ body: (inout TabSession) -> Void) {
        let before = Set(session.allTabs.map(\.id))
        body(&session)
        let after = Set(session.allTabs.map(\.id))
        for gone in before.subtracting(after) {
            pool.forget(gone)
        }
        if let old = split, session.tab(old.first) == nil || session.tab(old.second) == nil {
            // One side was closed: the other fills the screen.
            split = nil
            if let left = old.both.first(where: { session.tab($0) != nil }) { session.select(left) }
        }
        save("session.json", session)
    }

    private func changeLibrary(_ body: (inout BookmarkLibrary) -> Void) {
        let before = Set(library.bookmarks.map(\.id))
        body(&library)
        for gone in before.subtracting(library.bookmarks.map(\.id)) {
            pictures.remove(Pictures.bookmark(gone))
            pictures.remove(Pictures.icon(gone))
        }
        save("bookmarks.json", library)
    }

    private func changeHistory(_ body: (inout History) -> Void) {
        body(&history)
        save("history.json", history)
    }

    // MARK: Pages

    var page: WebTab? { session.current.url == nil && pool.existing(session.currentID) == nil ? nil : pool.page(for: session.current) }

    func select(_ id: UUID) {
        if let now = split, !now.both.contains(id) {
            // The side in use shows the other tab.
            split = now.first == session.currentID ? Split(first: id, second: now.second) : Split(first: now.first, second: id)
        }
        change { $0.select(id) }
        shown.send()
    }

    /// The tab to the right (1) or left (-1) in the order of the tab list.
    func selectNeighbour(_ step: Int) {
        let tabs = session.allTabs
        guard let i = tabs.firstIndex(where: { $0.id == session.currentID }), let next = tabs[safe: i + step] else { return }
        select(next.id)
        notices.send(Notice(text: next.displayTitle))
    }

    // MARK: Two pages

    /// Puts a tab below the current one.
    func openBeside(_ id: UUID) {
        guard id != session.currentID, session.tab(id) != nil else { return }
        split = Split(first: split?.other(session.currentID) ?? session.currentID, second: id)
        change { $0.select(id) }
        shown.send()
    }

    func openBeside(_ url: URL, from parent: UUID) {
        var id: UUID?
        change { id = $0.openFrom(parent, url) }
        prepare(id)
        if let id { openBeside(id) }
    }

    /// The side that was touched last is the one the bars work on.
    func focus(_ id: UUID) {
        guard id != session.currentID, split?.both.contains(id) == true else { return }
        change { $0.select(id) }
        shown.send()
    }

    func swapSides() {
        guard let now = split else { return }
        split = Split(first: now.second, second: now.first)
        shown.send()
    }

    /// Back to one page. The tab of the side that goes stays open.
    func endSplit(keeping id: UUID? = nil) {
        guard split != nil else { return }
        split = nil
        if let id { change { $0.select(id) } }
        shown.send()
    }

    /// The live page tells where it is now.
    func pageMoved(_ page: WebTab) {
        guard let tab = session.tab(page.id), let url = page.webView.url, url.scheme != "about" else { return }
        let title = page.webView.title ?? ""
        guard tab.url != url || (!title.isEmpty && tab.title != title) else { return }
        change { $0.update(page.id) { $0.url = url; $0.title = title.isEmpty && tab.url == url ? tab.title : title } }
        if !page.webView.isLoading { changeHistory { $0.add(url: url, title: title) } }
    }

    func pageFinished(_ page: WebTab) {
        guard let url = page.webView.url else { return }
        changeHistory { $0.add(url: url, title: page.webView.title ?? "") }
        if let goal = goals.removeValue(forKey: page.id) {
            page.webView.evaluateJavaScript(PageScript.show(goal.words, line: goal.line), in: nil, in: .kami) { _ in }
        }
    }

    /// What is seen of the page: without the parts under the bars.
    private static func look(at view: WKWebView) -> WKSnapshotConfiguration {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = view.bounds.inset(by: view.safeAreaInsets)
        configuration.snapshotWidth = 400
        return configuration
    }

    /// What is on screen of the page now.
    func look(of page: WebTab) async -> UIImage? {
        await withCheckedContinuation { done in
            page.webView.takeSnapshot(with: Self.look(at: page.webView)) { image, _ in done.resume(returning: image) }
        }
    }

    func takePicture(of page: WebTab, then done: (() -> Void)? = nil) {
        guard page.webView.window != nil, page.webView.url != nil else { done?(); return }
        let configuration = Self.look(at: page.webView)
        configuration.afterScreenUpdates = false
        page.webView.takeSnapshot(with: configuration) { [weak self] image, _ in
            MainActor.assumeIsolated {
                if let image { self?.pictures.save(image, as: Pictures.tab(page.id)) }
                done?()
            }
        }
    }

    // MARK: Opening

    /// Words chosen on a page: born from it, so right after it.
    func search(selected text: String, from parent: UUID) {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !words.isEmpty else { return notices.send(Notice(text: "文字が選ばれていません")) }
        openAndGo(settings.engine.url(for: String(words.prefix(300))), from: parent)
    }

    /// Searches, bookmarks, links from other apps: a tab at the right end, or in this group when asked.
    func open(_ url: URL, title: String = "", inGroup: Bool = false) {
        if session.current.url == nil {
            // An empty tab is used up first.
            let id = session.currentID
            change { $0.update(id) { $0.url = url; $0.title = title } }
            prepare(id)
            if let live = pool.existing(id) { live.load(url) }
            shown.send()
            return
        }
        var id: UUID?
        change { id = inGroup ? $0.openFromCurrent(url, title: title) : $0.openAtEnd(url, title: title) }
        prepare(id)
        if let id { select(id) }
    }

    /// The top item of the link menu: behind this page, right after it.
    func openBehind(_ url: URL, from parent: UUID) {
        var id: UUID?
        change { id = $0.openFrom(parent, url) }
        prepare(id)
        guard let id, let tab = session.tab(id) else { return }
        _ = pool.page(for: tab)
        trim()
        notices.send(Notice(text: "裏で開きました", action: "見る") { [weak self] in self?.select(id) })
    }

    func openAndGo(_ url: URL, from parent: UUID) {
        var id: UUID?
        change { id = $0.openFrom(parent, url) }
        prepare(id)
        if let id { select(id) }
    }

    /// A tab opened by a page itself. Its web view is made with the page's configuration.
    func adoptTab(from parent: UUID, url: URL?, configuration: WKWebViewConfiguration) -> WebTab? {
        guard session.tab(parent) != nil else { return nil }
        var id: UUID?
        change { id = $0.openFrom(parent, url ?? URL(string: "about:blank")) }
        prepare(id)
        guard let id else { return nil }
        let page = WebTab(id: id, configuration: configuration)
        pool.adopt(page)
        return page
    }

    /// A page that the search inside the site found: born from the page on screen, with the words coloured.
    func open(_ hit: SiteText.Hit, words: [String]) {
        let line = hit.lines.first ?? ""
        if let page = pool.existing(session.currentID), let url = page.webView.url, SiteCrawl.key(url) == hit.id {
            page.webView.evaluateJavaScript(PageScript.show(words, line: line), in: nil, in: .kami) { _ in }
            return
        }
        var id: UUID?
        change { id = $0.openFrom($0.currentID, hit.url) }
        prepare(id)
        guard let id else { return }
        goals[id] = (words, line)
        select(id)
    }

    func trim() { pool.trim(keeping: Set([session.currentID] + (split?.both ?? []))) }

    private func prepare(_ id: UUID?) {
        guard let id, settings.strongByDefault else { return }
        change { $0.update(id) { $0.strongBlock = true } }
    }

    func openFolder(_ id: UUID) {
        guard let folder = library.folder(id) else { return }
        let marks = library.bookmarks(in: id)
        var first: UUID?
        change { first = $0.openTogether(marks.map { SavedPage(url: $0.url, title: $0.title) }, name: folder.name) }
        guard let first, let group = session.group(of: first) else { return }
        for (tab, mark) in zip(group.tabs, marks) { pictures.copy(Pictures.bookmark(mark.id), to: Pictures.tab(tab.id)) }
        select(first)
        if marks.count > 1 { notices.send(Notice(text: "\(marks.count)個を1つのグループで開きました")) }
    }

    // MARK: Going back

    var canGoBack: Bool {
        if pool.existing(session.currentID)?.webView.canGoBack == true { return true }
        return session.tab(session.current.opener) != nil
    }

    func goBack() {
        if let view = pool.existing(session.currentID)?.webView, view.canGoBack { view.goBack(); return }
        if let opener = session.tab(session.current.opener) { select(opener.id) }
    }

    // MARK: Closing

    func close(tab id: UUID) {
        guard let group = session.group(of: id) else { return }
        guard group.tabs.count > 1 else { return close(group: group.id) }
        var closed: TabSession.ClosedTab?
        change { closed = $0.close(tab: id) }
        shown.send()
        guard let closed else { return }
        notices.send(Notice(text: "タブを閉じました", action: "元に戻す") { [weak self] in
            self?.change { $0.restore(closed) }
            self?.shown.send()
        })
    }

    func close(group id: UUID) {
        guard let group = session.group(id) else { return }
        var entry: UUID?
        change { entry = $0.close(group: id) }
        shown.send()
        guard let entry else { return }
        let text = group.tabs.count > 1 ? "グループを閉じました" : "タブを閉じました"
        notices.send(Notice(text: text, action: "元に戻す") { [weak self] in self?.reopen(entry, go: false) })
    }

    func reopen(_ closed: UUID, go: Bool) {
        var first: UUID?
        change { first = $0.reopen(closed: closed) }
        if go, let first { select(first) } else { shown.send() }
    }

    func forgetClosed() { change { $0.forgetClosed() } }

    // MARK: Arranging

    func move(_ item: TabSession.Dragged, _ side: TabSession.Side, _ spot: TabSession.Spot) { change { $0.move(item, side, spot) } }
    func detach(_ id: UUID) { change { $0.detach(id) } }
    func rename(group id: UUID, to name: String) { change { $0.rename(group: id, to: name) } }

    func toggleStrongBlock() {
        let id = session.currentID
        change { $0.update(id) { $0.strongBlock.toggle() } }
        let on = session.current.strongBlock
        pool.existing(id)?.strongBlock = on
        notices.send(Notice(text: on ? "強いブロック: 同じサイトの中だけ動けます" : "普段のブロックに戻しました"))
    }

    func toggleApps() {
        let id = session.currentID
        change { $0.update(id) { $0.allowsApps.toggle() } }
        let on = session.current.allowsApps
        pool.existing(id)?.allowsApps = on
        notices.send(Notice(text: on ? "このタブからアプリへの移動を許可しました" : "このタブからアプリへ移動しません"))
    }

    // MARK: Bookmarks

    /// Bookmarks a page. It goes to no folder yet; `settle` follows when the folder dialog closes.
    func bookmark(url: URL, title: String, page: WebTab?) -> UUID {
        let known = library.bookmark(for: url) != nil
        var id = UUID()
        changeLibrary { id = $0.add(url: url, title: title) }
        if !known, let page { keepLook(of: page, for: id) }
        return id
    }

    /// Picture, icon and description as they are now. They are never fetched again.
    private func keepLook(of page: WebTab, for id: UUID) {
        page.webView.takeSnapshot(with: Self.look(at: page.webView)) { [weak self] image, _ in
            MainActor.assumeIsolated {
                if let image { self?.pictures.save(image, as: Pictures.bookmark(id)); self?.objectWillChange.send() }
            }
        }
        page.webView.evaluateJavaScript(PageScript.details, in: nil, in: .kami) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, case .success(let value) = result, let found = value as? [String: String] else { return }
                if let summary = found["summary"], !summary.isEmpty { self.changeLibrary { $0.update(id) { $0.summary = summary } } }
                let fallback = page.webView.url.flatMap { URL(string: "/apple-touch-icon.png", relativeTo: $0)?.absoluteString }
                let places = [found["icon"], fallback, found["small"]].compactMap { $0 }.filter { !$0.isEmpty }.compactMap(URL.init(string:))
                Task { await self.fetchIcon(from: places, for: id) }
            }
        }
    }

    private func fetchIcon(from places: [URL], for id: UUID) async {
        for place in places where ["http", "https"].contains(place.scheme ?? "") {
            guard let (data, response) = try? await URLSession.shared.data(from: place),
                  (response as? HTTPURLResponse)?.statusCode == 200, data.count < 2_000_000,
                  let image = UIImage(data: data), image.size.width >= 16 else { continue }
            pictures.save(image, as: Pictures.icon(id))
            objectWillChange.send()
            return
        }
    }

    func settle(_ id: UUID) { changeLibrary { $0.settle(id) } }
    func put(_ id: UUID, in folder: UUID) { changeLibrary { $0.put(id, in: folder) } }
    func take(_ id: UUID, outOf folder: UUID) { changeLibrary { $0.take(id, outOf: folder) } }
    func delete(bookmark id: UUID) { changeLibrary { $0.delete(bookmark: id) } }
    func update(bookmark id: UUID, _ change: (inout Bookmark) -> Void) { changeLibrary { $0.update(id, change) } }
    func delete(folder id: UUID) { changeLibrary { $0.delete(folder: id) } }
    func rename(folder id: UUID, to name: String) { changeLibrary { $0.rename(folder: id, to: name) } }
    func moveFolders(from: IndexSet, to: Int) { changeLibrary { $0.moveFolders(from: from, to: to) } }
    func moveItems(in folder: UUID, from: IndexSet, to: Int) { changeLibrary { $0.moveItems(in: folder, from: from, to: to) } }

    @discardableResult
    func addFolder(_ name: String) -> UUID {
        var id = UUID()
        changeLibrary { id = $0.addFolder(name) }
        return id
    }

    /// Saves a group's tabs, in order, after what the folder holds.
    func save(group id: UUID, in folder: UUID) {
        guard let group = session.group(id) else { return }
        let tabs = group.tabs.filter { $0.url != nil && $0.url?.scheme != "about" }
        let known = Set(library.bookmarks.map(\.url))
        changeLibrary { $0.save(tabs.map { SavedPage(url: $0.url!, title: $0.title) }, in: folder) }
        for tab in tabs where !known.contains(tab.url!) {
            guard let mark = library.bookmark(for: tab.url) else { continue }
            pictures.copy(Pictures.tab(tab.id), to: Pictures.bookmark(mark.id))
        }
        let name = library.folder(folder)?.name ?? ""
        notices.send(Notice(text: "「\(name)」に保存しました", action: "タブも閉じる") { [weak self] in self?.close(group: id) })
    }

    func importBookmarks(_ other: BookmarkLibrary) -> Int {
        var new = 0
        changeLibrary { new = $0.merge(other) }
        return new
    }

    /// Puts other bookmarks in the place of all there are. What was here is kept for `undoReplace`.
    func replaceBookmarks(with other: BookmarkLibrary) {
        if let data = try? JSONEncoder().encode(library) { try? vault.write(data, as: Self.replaced) }
        var clean = BookmarkLibrary()
        clean.merge(other)
        library = clean
        save("bookmarks.json", library)
        objectWillChange.send()
    }

    private static let replaced = "bookmarks-before.json"
    var canUndoReplace: Bool { vault.holds(Self.replaced) }

    func undoReplace() {
        guard let data = vault.read(Self.replaced), let old = try? JSONDecoder().decode(BookmarkLibrary.self, from: data) else { return }
        vault.remove(Self.replaced)
        library = old
        save("bookmarks.json", library)
    }

    /// Adds what a copy from iCloud holds. An unused profile takes over its tabs too.
    func takeIn(_ folder: URL) {
        let from = Vault(folder: folder)
        let fresh = library.bookmarks.isEmpty && session.allTabs.allSatisfy { $0.url == nil }
        if let data = from.read("bookmarks.json"), let other = try? JSONDecoder().decode(BookmarkLibrary.self, from: data) {
            changeLibrary { $0.merge(other) }
            let old = from.inside("pictures")
            for mark in other.bookmarks {
                guard let here = library.bookmark(for: mark.url)?.id else { continue }
                for (a, b) in [(Pictures.bookmark(mark.id), Pictures.bookmark(here)), (Pictures.icon(mark.id), Pictures.icon(here))]
                where !pictures.holds(b) { if let data = old.read(a) { pictures.keep(data, as: b) } }
            }
        }
        if fresh, let data = from.read("session.json"), let other = try? JSONDecoder().decode(TabSession.self, from: data) {
            pool.closeAll()
            session = other
            save("session.json", session)
        }
        shown.send()
    }

    // MARK: Parts taken away, own scripts

    private func changeRules(_ body: (inout SiteRules) -> Void) {
        body(&rules)
        save("rules.json", rules)
        pool.rules = rules
    }

    func hide(_ selector: String, words: String, on page: WebTab) {
        guard let host = page.webView.url?.host?.lowercased() else { return }
        let part = HiddenPart(host: host, selector: selector, words: words)
        changeRules { $0.hidden.append(part) }
        notices.send(Notice(text: "消しました", action: "元に戻す") { [weak self] in self?.unhide([part.id]) })
    }

    func unhide(_ ids: Set<UUID>) { changeRules { $0.hidden.removeAll { ids.contains($0.id) } } }
    func keep(_ script: OwnScript) {
        changeRules { rules in
            if let i = rules.scripts.firstIndex(where: { $0.id == script.id }) { rules.scripts[i] = script } else { rules.scripts.append(script) }
        }
    }
    func delete(script id: UUID) { changeRules { $0.scripts.removeAll { $0.id == id } } }

    // MARK: Whole-page pictures, saved pages, files

    /// A finished download. In a locked profile it moves inside; nil: it could not be kept.
    func takeDownload(_ file: URL) -> KeptFile? {
        defer { try? FileManager.default.removeItem(at: file) }
        let kept = KeptFile(name: file.lastPathComponent)
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), (try? downloads.vault.write(data, as: kept.file)) != nil,
              (try? downloads.add(kept)) != nil else { return nil }
        return kept
    }

    /// An open copy to show or hand on. It goes away when the profile locks, or at the next start.
    func openCopy(_ data: Data?, name: String) -> URL? {
        guard let data else { return nil }
        let folder = Self.passingFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent((name as NSString).lastPathComponent)
        return (try? data.write(to: file, options: [.atomic, .completeFileProtection])) == nil ? nil : file
    }

    // MARK: History

    func remove(visit id: UUID) { changeHistory { $0.remove(id) } }
    func clearHistory() { changeHistory { $0.clear() } }

    func clearSiteData() async {
        await sites.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}
