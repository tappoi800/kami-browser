import UIKit
import WebKit

@MainActor
protocol WebTabDelegate: AnyObject {
    func webTabChanged(_ tab: WebTab)
    func webTab(_ tab: WebTab, blocked reason: MoveBlock.Reason, url: URL, notify: Bool)
    /// The page opens a tab. Give back a tab made with this configuration to let the page keep hold of it.
    func webTab(_ tab: WebTab, opens url: URL?, with configuration: WKWebViewConfiguration) -> WebTab?
    func webTabClosesItself(_ tab: WebTab)
    func webTab(_ tab: WebTab, linkMenuFor url: URL) -> [UIMenuElement]
    func webTab(_ tab: WebTab, saved file: URL)
    func webTab(_ tab: WebTab, shows alert: UIViewController) -> Bool
    func webTabFinished(_ tab: WebTab)
    /// The person chose words on the page and wants to search for them.
    func webTab(_ tab: WebTab, searches words: String)
}

/// Adds the browser's own search to the menu of chosen text.
final class PageView: WKWebView {
    var onSearch = {}

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context else { return }
        let search = UIAction(title: "タブで検索", image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in self?.onSearch() }
        builder.insertSibling(UIMenu(options: .displayInline, children: [search]), afterMenu: .standardEdit)
    }
}

/// The live page of one tab.
@MainActor
final class WebTab: NSObject {
    let id: UUID
    let webView: PageView
    weak var delegate: WebTabDelegate?

    var strongBlock = false
    var allowsApps = false
    var wantsDesktop = false
    /// Moves stopped since this page appeared, newest first.
    private(set) var stopped: [(url: URL, reason: MoveBlock.Reason)] = []
    private(set) var failure: String?
    private(set) var failedURL: URL?
    var lastShown = Date()
    /// Being saved or photographed: must not go to sleep.
    var isBusy = false
    var downloadFolder = Browser.openDownloads
    /// How often iOS ended the page to free memory.
    private(set) var deaths = 0
    /// iOS ended it while nobody saw it: it loads again when it is next shown.
    private(set) var isGone = false
    /// It had its time behind the others: not again before it was shown.
    var hadItsTime = false
    /// It was on the screen once.
    var wasSeen = false
    /// Set while it loads behind the others, for when iOS ends it there.
    var onEnd = {}
    /// The page shows its translation.
    var isTranslated = false

    /// A file in the place of a page (a PDF, for one) is taken in to be kept, not shown and not put with the downloads.
    var catchesFiles = false
    struct Caught {
        var file: URL
        var type: String
        var name: String
        var url: URL?
    }
    private(set) var caught: Caught?
    private(set) var isCatching = false
    private var coming: (download: WKDownload, type: String, url: URL?)?
    /// What the site answered for the page, such as 404.
    private(set) var status = 0

    fileprivate var tap: Tap?
    private var watching: [NSKeyValueObservation] = []
    /// The person's own navigation is on its way: what follows until the page shows is its redirects.
    private var onTheWay = false
    private var pageShownAt: Date?
    private var allowedOnce: URL?
    private var downloads: [ObjectIdentifier: URL] = [:]

    init(id: UUID, configuration: WKWebViewConfiguration) {
        self.id = id
        webView = PageView(frame: CGRect(x: 0, y: 0, width: 390, height: 700), configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = true
        webView.isFindInteractionEnabled = true
        webView.scrollView.keyboardDismissMode = .interactive
        webView.accessibilityIdentifier = "page"
        TapRouter.shared.add(self)
        webView.onSearch = { [weak self] in
            guard let self else { return }
            webView.evaluateJavaScript(PageScript.selection, in: nil, in: .kami) { [weak self] result in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.delegate?.webTab(self, searches: (try? result.get()) as? String ?? "")
                }
            }
        }
        #if DEBUG
        webView.isInspectable = true
        #endif
        watching = [
            webView.observe(\.title) { [weak self] _, _ in MainActor.assumeIsolated { self?.changed() } },
            webView.observe(\.url) { [weak self] _, _ in MainActor.assumeIsolated { self?.changed() } },
            webView.observe(\.estimatedProgress) { [weak self] _, _ in MainActor.assumeIsolated { self?.changed() } },
            webView.observe(\.isLoading) { [weak self] _, _ in MainActor.assumeIsolated { self?.changed() } },
            webView.observe(\.canGoBack) { [weak self] _, _ in MainActor.assumeIsolated { self?.changed() } },
            webView.observe(\.canGoForward) { [weak self] _, _ in MainActor.assumeIsolated { self?.changed() } },
        ]
    }

    private func changed() { delegate?.webTabChanged(self) }

    /// Loads an address the person asked for.
    func load(_ url: URL) {
        onTheWay = true
        allowedOnce = url
        failure = nil
        webView.load(URLRequest(url: url))
    }

    /// Lets go of what was caught.
    func endCatching() {
        coming?.download.cancel { _ in }
        coming = nil
        isCatching = false
        if let caught { try? FileManager.default.removeItem(at: caught.file) }
        caught = nil
    }

    func retry() {
        if let url = failedURL { load(url) } else { webView.reload() }
    }

    fileprivate func stop(_ reason: MoveBlock.Reason, _ url: URL, notify: Bool) {
        stopped.insert((url, reason), at: 0)
        if stopped.count > 50 { stopped.removeLast() }
        if reason == .veil { webView.evaluateJavaScript(PageScript.lift, in: nil, in: .kami) { _ in } }
        delegate?.webTab(self, blocked: reason, url: url, notify: notify)
        changed()
    }

    fileprivate func decide(_ action: WKNavigationAction, opensTab: Bool) -> MoveBlock.Decision {
        guard let url = action.request.url else { return .allow }
        if let once = allowedOnce, once == url { allowedOnce = nil; return .allow }
        let cause: MoveRequest.Cause
        switch action.navigationType {
        case .linkActivated: cause = .link
        case .formSubmitted, .formResubmitted: cause = .form
        case .backForward, .reload: cause = .history
        default: cause = .script
        }
        var move = MoveRequest(to: url, from: webView.url, cause: cause)
        move.opensTab = opensTab
        move.fromMainFrame = action.sourceFrame.isMainFrame
        move.tap = tap
        move.isRedirect = onTheWay && cause == .script && !opensTab
        move.pageShownAt = pageShownAt
        move.strong = strongBlock
        move.allowsApps = allowsApps
        return MoveBlock.decide(move)
    }
}

extension WKContentWorld {
    static let kami = WKContentWorld.world(name: "kami")
}

/// Tabs opened by pages share one content controller, so taps are handed out by web view.
@MainActor
final class TapRouter: NSObject, WKScriptMessageHandler {
    static let shared = TapRouter()
    private let tabs = NSMapTable<WKWebView, WebTab>.weakToWeakObjects()

    func add(_ tab: WebTab) { tabs.setObject(tab, forKey: tab.webView) }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let view = message.webView, let tab = tabs.object(forKey: view),
              let text = message.body as? String, let kind = Tap.Kind(rawValue: text) else { return }
        tab.tap = Tap(kind: kind, at: Date(), inMainFrame: message.frameInfo.isMainFrame)
    }
}

// MARK: - Moving between pages

extension WebTab: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.preferredContentMode = wantsDesktop ? .desktop : .recommended
        judge(action) { decisionHandler($0, preferences) }
    }

    private func judge(_ action: WKNavigationAction, decisionHandler: (WKNavigationActionPolicy) -> Void) {
        if action.shouldPerformDownload { return decisionHandler(.download) }
        // No target frame: a new tab. `createWebViewWith` decides about it.
        guard let target = action.targetFrame, let url = action.request.url else { return decisionHandler(.allow) }
        guard target.isMainFrame else {
            // Frames load what they like, but never another app.
            let web = ["http", "https", "about", "blob", "data"].contains(url.scheme?.lowercased() ?? "")
            if web { return decisionHandler(.allow) }
            decisionHandler(.cancel)
            stop(.app, url, notify: false)
            return
        }
        switch decide(action, opensTab: false) {
        case .allow:
            // The person set this off, so the redirects that follow are part of it.
            let pressed = tap.map { Date().timeIntervalSince($0.at) < MoveBlock.tapMemory && ($0.kind == .link || $0.kind == .control) } ?? false
            if action.navigationType != .other || pressed { onTheWay = true }
            decisionHandler(Self.stayInBrowser)
        case .openApp:
            decisionHandler(.cancel)
            UIApplication.shared.open(url)
        case .block(let reason, let notify):
            decisionHandler(.cancel)
            stop(reason, url, notify: notify)
        }
    }

    /// `.allow` lets iOS hand a link to another app that claims it. This value (WebKit's
    /// "allow without trying app link", also used by Firefox and Chromium) keeps it here.
    private static let stayInBrowser =
        WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let attached = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?
            .lowercased().hasPrefix("attachment") ?? false
        if response.isForMainFrame {
            status = (response.response as? HTTPURLResponse)?.statusCode ?? 0
            let type = response.response.mimeType?.lowercased() ?? ""
            if catchesFiles, status < 400, attached || !(type.contains("html") || type.contains("xml")) || type.contains("openxml") {
                isCatching = true
                return decisionHandler(.download)
            }
        }
        decisionHandler(response.isForMainFrame && (attached || !response.canShowMIMEType) ? .download : .allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        failure = nil
        changed()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        onTheWay = false
        pageShownAt = Date()
        stopped = []
        isTranslated = false
        tap = nil
        changed()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { delegate?.webTabFinished(self) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    private func failed(_ error: Error) {
        onTheWay = false
        let error = error as NSError
        // Stopped by the person, replaced by another load, or turned into a download: not a failure.
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return changed() }
        if error.domain == "WebKitErrorDomain", error.code == 102 || error.code == 204 { return changed() }
        failure = error.localizedDescription
        failedURL = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL
        changed()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        deaths += 1
        // Out of sight a page is not brought back at once: memory is short, and the next would have to go for it.
        let end = onEnd
        end()
        if webView.window == nil { isGone = true } else { webView.reload() }
    }

    func comeBack() {
        guard isGone else { return }
        isGone = false
        webView.reload()
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let method = challenge.protectionSpace.authenticationMethod
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest].contains(method),
              challenge.previousFailureCount < 3 else { return completionHandler(.performDefaultHandling, nil) }
        let alert = UIAlertController(title: "ログイン", message: challenge.protectionSpace.host, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "ユーザー名"; $0.textContentType = .username }
        alert.addTextField { $0.placeholder = "パスワード"; $0.isSecureTextEntry = true; $0.textContentType = .password }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel) { _ in completionHandler(.cancelAuthenticationChallenge, nil) })
        alert.addAction(UIAlertAction(title: "ログイン", style: .default) { [weak alert] _ in
            let fields = alert?.textFields ?? []
            completionHandler(.useCredential, URLCredential(user: fields.first?.text ?? "", password: fields.last?.text ?? "",
                                                            persistence: .forSession))
        })
        if delegate?.webTab(self, shows: alert) != true { completionHandler(.cancelAuthenticationChallenge, nil) }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }
}

// MARK: - New tabs, dialogs, the link menu

extension WebTab: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let url = action.request.url
        // Scripts may open an empty tab first and fill it later: that is how adverts hide their address.
        let empty = url == nil || url?.absoluteString.isEmpty == true || url?.scheme == "about"
        if empty {
            let pressed = tap.map { Date().timeIntervalSince($0.at) < MoveBlock.tapMemory && $0.kind == .control } ?? false
            guard pressed else {
                stop(.popup, webView.url ?? URL(string: "about:blank")!, notify: false)
                return nil
            }
            return delegate?.webTab(self, opens: nil, with: configuration)?.webView
        }
        guard let url else { return nil }
        switch decide(action, opensTab: true) {
        case .allow:
            let new = delegate?.webTab(self, opens: url, with: configuration)
            new?.onTheWay = true
            return new?.webView
        case .openApp:
            UIApplication.shared.open(url)
        case .block(let reason, let notify):
            stop(reason, url, notify: notify)
        }
        return nil
    }

    func webViewDidClose(_ webView: WKWebView) { delegate?.webTabClosesItself(self) }

    func webView(_ webView: WKWebView, contextMenuConfigurationForElement element: WKContextMenuElementInfo,
                 completionHandler: @escaping @MainActor (UIContextMenuConfiguration?) -> Void) {
        guard let url = element.linkURL, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            // Pictures and the like: the system's own menu.
            return completionHandler(UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { suggested in
                UIMenu(children: suggested)
            })
        }
        let items = delegate?.webTab(self, linkMenuFor: url) ?? []
        completionHandler(UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(title: Address.shown(url), children: items)
        })
    }

    private var pageName: String { Address.shown(webView.url) }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor () -> Void) {
        let alert = UIAlertController(title: pageName, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        if delegate?.webTab(self, shows: alert) != true { completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor (Bool) -> Void) {
        let alert = UIAlertController(title: pageName, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        if delegate?.webTab(self, shows: alert) != true { completionHandler(false) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
        let alert = UIAlertController(title: pageName, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in
            completionHandler(alert?.textFields?.first?.text)
        })
        if delegate?.webTab(self, shows: alert) != true { completionHandler(nil) }
    }
}

// MARK: - Downloads

extension WebTab: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor (URL?) -> Void) {
        let file = Browser.freeFile(suggestedFilename, in: downloadFolder)
        downloads[ObjectIdentifier(download)] = file
        if catchesFiles { coming = (download, response.mimeType?.lowercased() ?? "", response.url) }
        completionHandler(file)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        if catchesFiles {
            // Let go of in the meantime: the file has nobody.
            guard let coming else {
                try? FileManager.default.removeItem(at: file)
                return
            }
            caught = Caught(file: file, type: coming.type, name: file.lastPathComponent, url: coming.url)
            self.coming = nil
            isCatching = false
        } else { delegate?.webTab(self, saved: file) }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if catchesFiles, isCatching {
            isCatching = false
            coming = nil
            failure = error.localizedDescription
        }
        downloads.removeValue(forKey: ObjectIdentifier(download))
    }
}
