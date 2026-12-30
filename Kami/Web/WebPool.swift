import Combine
import UIKit
import WebKit

/// Keeps a few pages live and puts the others to sleep. A sleeping page remembers its history and place.
@MainActor
final class WebPool {
    /// How many pages stay live besides the one on screen. Fewer once memory was short.
    private var limit = 12
    private var kept: Set<UUID> = []
    private var warning: AnyCancellable?
    /// Where pages load on that nobody looks at.
    let behind = Behind()

    weak var delegate: WebTabDelegate? { didSet { live.values.forEach { $0.delegate = delegate } } }
    private var live: [UUID: WebTab] = [:]
    private let vault: Vault
    private let sites: WKWebsiteDataStore
    private let downloads: URL
    /// Parts taken away and own scripts, for every page.
    var rules = SiteRules() { didSet { if rules != oldValue { live.values.forEach(refreshScripts) } } }

    init(vault: Vault, sites: WKWebsiteDataStore, downloads: URL) {
        self.vault = vault
        self.sites = sites
        self.downloads = downloads
        warning = NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.memoryIsShort() }
        }
    }

    private func addScripts(to controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(source: PageScript.tapWatch, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .kami))
        controller.addUserScript(WKUserScript(source: PageScript.hide(rules.selectors), injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false, in: .kami))
        for script in rules.scripts where script.on && !script.site.isEmpty {
            controller.addUserScript(WKUserScript(source: PageScript.own(script), injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .page))
        }
    }

    private func refreshScripts(_ page: WebTab) {
        let controller = page.webView.configuration.userContentController
        controller.removeAllUserScripts()
        addScripts(to: controller)
        // Parts go and come back at once; own scripts start with the next page.
        page.webView.evaluateJavaScript(PageScript.hide(rules.selectors), in: nil, in: .kami) { _ in }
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
        addScripts(to: scripts)
        scripts.add(TapRouter.shared, contentWorld: .kami, name: PageScript.handler)
        return configuration
    }

    func existing(_ id: UUID) -> WebTab? { live[id] }

    /// The page of a tab, woken if it was asleep.
    func page(for tab: Tab) -> WebTab {
        if let page = live[tab.id] {
            page.lastShown = Date()
            page.hadItsTime = false
            page.comeBack()
            return page
        }
        let page = WebTab(id: tab.id, configuration: configuration())
        page.delegate = delegate
        page.downloadFolder = downloads
        page.strongBlock = tab.strongBlock
        page.allowsApps = tab.allowsApps
        live[tab.id] = page
        if tab.url != nil, let state = vault.read(stateFile(tab.id)) {
            page.webView.interactionState = state
            // An old or foreign state restores nothing: load the address instead.
            if page.webView.backForwardList.currentItem == nil, let url = tab.url { page.load(url) }
        } else if let url = tab.url {
            page.load(url)
        }
        return page
    }

    /// A page of its own that belongs to no tab: it is saved while the person reads on.
    func loosePage() -> WebTab {
        let configuration = configuration()
        // Nobody sees it, so nobody should hear it.
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        return WebTab(id: UUID(), configuration: configuration)
    }

    func adopt(_ page: WebTab) {
        page.delegate = delegate
        page.downloadFolder = downloads
        live[page.id] = page
    }

    func trim(keeping ids: Set<UUID>, loading: Bool = true) {
        kept = ids
        // Left before it was there: it loads on out of sight.
        for page in live.values where loading && !ids.contains(page.id) && !page.isGone && !page.hadItsTime && page.webView.isLoading { behind.take(page) }
        let spare = live.values.filter { !ids.contains($0.id) && !$0.isBusy && !behind.holds($0.id) }.sorted { $0.lastShown > $1.lastShown }
        for page in spare.dropFirst(limit) {
            saveState(page)
            page.webView.removeFromSuperview()
            live[page.id] = nil
        }
    }

    private func memoryIsShort() {
        limit = max(2, limit / 2)
        behind.closeAll()
        trim(keeping: kept, loading: false)
    }

    func saveStates() { live.values.forEach(saveState) }

    private func saveState(_ page: WebTab) {
        guard page.webView.url != nil, let state = page.webView.interactionState as? Data else { return }
        try? vault.write(state, as: stateFile(page.id))
    }

    /// Ends every live page. Their tabs stay.
    func closeAll() {
        behind.closeAll()
        for page in live.values {
            page.delegate = nil
            page.webView.stopLoading()
            page.webView.pauseAllMediaPlayback(completionHandler: nil)
            page.webView.removeFromSuperview()
        }
        live = [:]
    }

    func isPlaying() async -> Bool {
        for page in live.values {
            if await page.webView.requestMediaPlaybackState() == .playing { return true }
        }
        return false
    }

    func forget(_ id: UUID) {
        behind.close(id)
        if let page = live.removeValue(forKey: id) {
            page.delegate = nil
            page.webView.stopLoading()
            page.webView.removeFromSuperview()
        }
        vault.remove(stateFile(id))
    }

    /// Removes what closed tabs left behind.
    func sweep(keeping ids: Set<UUID>) {
        let used = Set(ids.map(stateFile))
        for name in vault.names where !used.contains(name) { vault.remove(name) }
    }

    private func stateFile(_ id: UUID) -> String { id.uuidString + ".state" }
}
