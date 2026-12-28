import UIKit
import WebKit

/// Keeps a few pages live and puts the others to sleep. A sleeping page remembers its history and place.
@MainActor
final class WebPool {
    /// How many pages stay live besides the one on screen.
    static let limit = 6

    weak var delegate: WebTabDelegate? { didSet { live.values.forEach { $0.delegate = delegate } } }
    private var live: [UUID: WebTab] = [:]
    private let folder: URL

    private let sites: WKWebsiteDataStore

    init(folder: URL, sites: WKWebsiteDataStore) {
        self.folder = folder
        self.sites = sites
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func configuration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.websiteDataStore = sites
        // Sites give a browser with this name the pages they give Safari.
        let version = UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")
        configuration.applicationNameForUserAgent = "Version/\(version) Mobile/15E148 Safari/604.1"
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = true
        let scripts = configuration.userContentController
        scripts.addUserScript(WKUserScript(source: PageScript.tapWatch, injectionTime: .atDocumentStart,
                                           forMainFrameOnly: false, in: .kami))
        scripts.add(TapRouter.shared, contentWorld: .kami, name: PageScript.handler)
        return configuration
    }

    func existing(_ id: UUID) -> WebTab? { live[id] }

    /// The page of a tab, woken if it was asleep.
    func page(for tab: Tab) -> WebTab {
        if let page = live[tab.id] { page.lastShown = Date(); return page }
        let page = WebTab(id: tab.id, configuration: configuration())
        page.delegate = delegate
        page.strongBlock = tab.strongBlock
        page.allowsApps = tab.allowsApps
        live[tab.id] = page
        let file = stateFile(tab.id)
        if tab.url != nil, let state = try? Data(contentsOf: file) {
            page.webView.interactionState = state
            // An old or foreign state restores nothing: load the address instead.
            if page.webView.backForwardList.currentItem == nil, let url = tab.url { page.load(url) }
        } else if let url = tab.url {
            page.load(url)
        }
        return page
    }

    func adopt(_ page: WebTab) {
        page.delegate = delegate
        live[page.id] = page
    }

    func trim(keeping id: UUID) {
        let spare = live.values.filter { $0.id != id }.sorted { $0.lastShown > $1.lastShown }
        for page in spare.dropFirst(Self.limit) {
            saveState(page)
            page.webView.removeFromSuperview()
            live[page.id] = nil
        }
    }

    func saveStates() { live.values.forEach(saveState) }

    private func saveState(_ page: WebTab) {
        guard page.webView.url != nil, let state = page.webView.interactionState as? Data else { return }
        try? state.write(to: stateFile(page.id), options: .atomic)
    }

    func forget(_ id: UUID) {
        if let page = live.removeValue(forKey: id) {
            page.delegate = nil
            page.webView.stopLoading()
            page.webView.removeFromSuperview()
        }
        try? FileManager.default.removeItem(at: stateFile(id))
    }

    /// Removes what closed tabs left behind.
    func sweep(keeping ids: Set<UUID>) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where UUID(uuidString: file.deletingPathExtension().lastPathComponent).map({ !ids.contains($0) }) ?? true {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func stateFile(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".state") }
}
