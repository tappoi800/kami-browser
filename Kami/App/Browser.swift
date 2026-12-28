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

/// Everything one profile holds: tabs, bookmarks, history, settings. Saved as files in its own folder,
/// on this device only. What sites keep is in the profile's own store.
@MainActor
final class Browser: ObservableObject {
    @Published private(set) var session: TabSession
    @Published private(set) var library: BookmarkLibrary
    @Published private(set) var history: History
    @Published var settings: Settings { didSet { save("settings.json", settings) } }

    let pool: WebPool
    let pictures: Pictures
    /// Tells the screen to show the current tab again.
    let shown = PassthroughSubject<Void, Never>()
    let notices = PassthroughSubject<Notice, Never>()

    struct Notice {
        var text: String
        var action: String?
        var run: (() -> Void)?
    }

    private let folder: URL
    private let sites: WKWebsiteDataStore
    private var pending: [String: DispatchWorkItem] = [:]
    private var writes: [String: () -> Void] = [:]

    init(folder: URL, sites: WKWebsiteDataStore) {
        self.folder = folder
        self.sites = sites
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        session = Self.load("session.json", in: folder) ?? TabSession()
        library = Self.load("bookmarks.json", in: folder) ?? BookmarkLibrary()
        history = Self.load("history.json", in: folder) ?? History()
        settings = Self.load("settings.json", in: folder) ?? Settings()
        pool = WebPool(folder: folder.appendingPathComponent("pages", isDirectory: true), sites: sites)
        pictures = Pictures(folder: folder.appendingPathComponent("pictures", isDirectory: true))
        sweep()
    }

    private func sweep() {
        let tabs = Set(session.allTabs.map(\.id))
        pool.sweep(keeping: tabs)
        var names = Set(tabs.map { Pictures.tab($0) })
        for mark in library.bookmarks { names.insert(Pictures.bookmark(mark.id)); names.insert(Pictures.icon(mark.id)) }
        pictures.sweep(keeping: names)
    }

    // MARK: Files

    private static func load<T: Decodable>(_ name: String, in folder: URL) -> T? {
        let file = folder.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: file) else { return nil }
        if let value = try? JSONDecoder().decode(T.self, from: data) { return value }
        // Unreadable: keep it beside, so that nothing is lost by starting fresh.
        let aside = folder.appendingPathComponent("unreadable-\(Int(Date().timeIntervalSince1970))-\(name)")
        try? FileManager.default.moveItem(at: file, to: aside)
        return nil
    }

    private func save<T: Encodable>(_ name: String, _ value: T) {
        let file = folder.appendingPathComponent(name)
        let write = { if let data = try? JSONEncoder().encode(value) { try? data.write(to: file, options: .atomic) } }
        pending[name]?.cancel()
        writes[name] = write
        let item = DispatchWorkItem { [weak self] in
            write()
            self?.writes[name] = nil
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
    }

    /// What is seen of the page: without the parts under the bars.
    private static func look(at view: WKWebView) -> WKSnapshotConfiguration {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = view.bounds.inset(by: view.safeAreaInsets)
        configuration.snapshotWidth = 400
        return configuration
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

    /// The words or address typed in the search screen.
    func open(typed text: String, inGroup: Bool) {
        guard let url = Address.url(from: text, engine: settings.engine) else { return }
        open(url, inGroup: inGroup)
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
        pool.trim(keeping: session.currentID)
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

    func importBookmarks(_ data: Data) throws -> Int {
        let other = try BookmarkLibrary.read(data)
        var new = 0
        changeLibrary { new = $0.merge(other) }
        return new
    }

    // MARK: History

    func remove(visit id: UUID) { changeHistory { $0.remove(id) } }
    func clearHistory() { changeHistory { $0.clear() } }

    func clearSiteData() async {
        await sites.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}
