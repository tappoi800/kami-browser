import Combine
import SwiftUI
import UIKit
import WebKit

/// The main screen: one page with a bar above and a bar below.
final class BrowserViewController: UIViewController {
    private let browser: Browser
    private let top = TopBar(), bottom = BottomBar(), toast = Toast()
    /// Holds the web view. Its extra safe area is what the bars cover, so pages lay out between them.
    private let stage = UIViewController()
    private let failure = UIHostingController(rootView: FailureView(message: "", retry: {}))
    private let empty = UILabel()
    private var topHeight: NSLayoutConstraint!, bottomEdge: NSLayoutConstraint!, bottomHeight: NSLayoutConstraint!
    private var bag = Set<AnyCancellable>()
    private weak var shownPage: WebTab?
    private var scrolling: NSKeyValueObservation?
    private var lastY: CGFloat = 0
    private var quietUntil = Date.distantPast
    private var slim = false
    /// Neither bar nor the status bar shows; the small button at the bottom left ends it.
    private var full = false
    private lazy var leaveFull = UIButton.symbol("arrow.down.right.and.arrow.up.left", label: "全画面を終わる", size: 14) { [weak self] in self?.setFull(false) }
    private var askedForWords = false

    init(browser: Browser) {
        self.browser = browser
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Style.page
        browser.pool.delegate = self

        addChild(stage)
        view.pin(stage.view)
        stage.view.backgroundColor = Style.page
        stage.didMove(toParent: self)
        empty.text = "＋を押して検索"
        empty.textColor = .tertiaryLabel
        empty.translatesAutoresizingMaskIntoConstraints = false
        stage.view.addSubview(empty)
        addChild(failure)
        failure.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(failure.view)
        failure.didMove(toParent: self)

        for bar in [top, bottom] as [UIView] {
            bar.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(bar)
        }
        topHeight = top.heightAnchor.constraint(equalToConstant: 100)
        bottomHeight = bottom.heightAnchor.constraint(equalToConstant: 84)
        bottomEdge = bottom.topAnchor.constraint(equalTo: view.bottomAnchor)
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: view.topAnchor),
            top.leadingAnchor.constraint(equalTo: view.leadingAnchor), top.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottom.leadingAnchor.constraint(equalTo: view.leadingAnchor), bottom.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topHeight, bottomHeight, bottomEdge,
            empty.centerXAnchor.constraint(equalTo: stage.view.centerXAnchor), empty.centerYAnchor.constraint(equalTo: stage.view.centerYAnchor),
            failure.view.topAnchor.constraint(equalTo: top.bottomAnchor), failure.view.bottomAnchor.constraint(equalTo: bottom.topAnchor),
            failure.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), failure.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        leaveFull.backgroundColor = Style.bar.withAlphaComponent(0.85)
        leaveFull.layer.cornerRadius = 19
        leaveFull.isHidden = true
        leaveFull.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(leaveFull)
        NSLayoutConstraint.activate([
            leaveFull.widthAnchor.constraint(equalToConstant: 38), leaveFull.heightAnchor.constraint(equalToConstant: 38),
            leaveFull.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            leaveFull.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -6),
        ])
        bottom.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(strokeBar)))
        connect()

        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeBack))
        edge.edges = .left
        edge.delegate = self
        view.addGestureRecognizer(edge)

        toast.bottomInset = { [weak self] in
            guard let self else { return 0 }
            let safe = view.safeAreaInsets.bottom
            return presentedViewController != nil || slim || full ? max(safe, 8) : safe + BottomBar.height
        }
        browser.shown.sink { [weak self] in self?.showCurrent() }.store(in: &bag)
        browser.notices.sink { [weak self] in self?.toast.show($0, in: self?.view.window?.windowScene) }.store(in: &bag)
        browser.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in self?.refreshBars() }.store(in: &bag)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if shownPage == nil { showCurrent() }
        // The first time there is nothing to show: ask for words at once.
        if !askedForWords, browser.session.current.url == nil, presentedViewController == nil { showSearch(.newTab) }
        askedForWords = true
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        placeBars()
    }

    // MARK: The bars

    private func placeBars() {
        let safe = view.safeAreaInsets
        topHeight.constant = full ? 0 : safe.top + (slim ? TopBar.slimHeight : TopBar.height)
        bottomHeight.constant = safe.bottom + BottomBar.height
        bottomEdge.constant = slim || full ? 0 : -bottomHeight.constant
        stage.additionalSafeAreaInsets = UIEdgeInsets(top: full ? 0 : slim ? TopBar.slimHeight : TopBar.height, left: 0,
                                                      bottom: slim || full ? 0 : BottomBar.height, right: 0)
    }

    override var prefersStatusBarHidden: Bool { full }
    override var prefersHomeIndicatorAutoHidden: Bool { full }

    private func setFull(_ value: Bool) {
        guard full != value else { return }
        full = value
        quietUntil = Date().addingTimeInterval(0.4)
        slim = false
        top.setSlim(false)
        leaveFull.isHidden = !value
        setNeedsStatusBarAppearanceUpdate()
        toast.hidesStatusBar = value
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        placeBars()
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.22) { self.view.layoutIfNeeded() }
        toast.follow()
    }

    /// Strokes along the bottom bar: sideways to the next tab, up to all tabs, down to full screen.
    @objc private func strokeBar(_ pan: UIPanGestureRecognizer) {
        guard pan.state == .ended else { return }
        let way = pan.translation(in: view)
        if abs(way.x) > abs(way.y) {
            if abs(way.x) > 50 { browser.selectNeighbour(way.x < 0 ? 1 : -1) }
        } else if way.y < -25 {
            showTabs()
        } else if way.y > 18 {
            setFull(true)
        }
    }

    private func setSlim(_ value: Bool) {
        guard !full, slim != value else { return }
        slim = value
        quietUntil = Date().addingTimeInterval(0.3)
        placeBars()
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.22) {
            self.top.setSlim(value)
            self.view.layoutIfNeeded()
        }
        toast.follow()
    }

    private func followScroll(of page: WebTab?) {
        lastY = page?.webView.scrollView.contentOffset.y ?? 0
        scrolling = page?.webView.scrollView.observe(\.contentOffset) { [weak self] scroll, _ in
            MainActor.assumeIsolated { self?.scrolled(scroll) }
        }
    }

    private func scrolled(_ scroll: UIScrollView) {
        let y = scroll.contentOffset.y + scroll.adjustedContentInset.top
        let end = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.top + scroll.adjustedContentInset.bottom
        if y <= 4 { lastY = y; if scroll.isTracking || slim { setSlim(false) }; return }
        guard Date() > quietUntil, scroll.isTracking || scroll.isDecelerating, y < end - 4 else { lastY = y; return }
        let moved = y - lastY
        guard abs(moved) > 10 else { return }
        lastY = y
        if moved > 0, y > 60, end > 200 { setSlim(true) } else if moved < 0 { setSlim(false) }
    }

    private func refreshBars() {
        let tab = browser.session.current, page = shownPage
        let url = page?.webView.url ?? tab.url
        let loading = page?.webView.isLoading == true && page?.failure == nil
        top.show(address: Address.shown(url), isEmpty: url == nil, strong: tab.strongBlock, stopped: page?.stopped.count ?? 0,
                 bookmarked: url != nil && browser.library.bookmark(for: url) != nil,
                 progress: loading ? page?.webView.estimatedProgress : nil)
        bottom.show(tabs: browser.session.allTabs.count, canGoBack: browser.canGoBack)
        failure.view.isHidden = page?.failure == nil
        if let message = page?.failure { failure.rootView = FailureView(message: message) { [weak page] in page?.retry() } }
        empty.isHidden = page != nil
    }

    private func connect() {
        top.onShield = { [weak self] in self?.browser.toggleStrongBlock() }
        top.onStopped = { [weak self] in self?.showStopped() }
        top.onAddress = { [weak self] in self?.showSearch(self?.browser.session.current.url == nil ? .newTab : .here) }
        top.onBookmark = { [weak self] in self?.bookmarkPage() }
        top.onShare = { [weak self] in self?.share() }
        top.onMenu = { [weak self] in self?.showPageMenu() }
        top.onExpand = { [weak self] in self?.setSlim(false) }
        bottom.onBack = { [weak self] in self?.browser.goBack() }
        bottom.onMenu = { [weak self] in self?.showMenu() }
        bottom.onTabs = { [weak self] in self?.showTabs() }
        bottom.onBookmarks = { [weak self] in self?.showBookmarks() }
        bottom.onNew = { [weak self] in self?.showSearch(.newTab) }
        bottom.onNewInGroup = { [weak self] in self?.showSearch(.inGroup) }
        let press = UILongPressGestureRecognizer(target: self, action: #selector(showBackList))
        bottom.back.addGestureRecognizer(press)
    }

    // MARK: The page

    private func showCurrent() {
        let page = browser.page
        if page !== shownPage || page?.webView.superview !== stage.view {
            if let old = shownPage, old.webView.superview === stage.view {
                browser.takePicture(of: old)
                old.webView.removeFromSuperview()
            }
            shownPage = page
            if let page {
                stage.view.insertSubview(page.webView, at: 0)
                page.webView.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    page.webView.topAnchor.constraint(equalTo: stage.view.topAnchor),
                    page.webView.bottomAnchor.constraint(equalTo: stage.view.bottomAnchor),
                    page.webView.leadingAnchor.constraint(equalTo: stage.view.leadingAnchor),
                    page.webView.trailingAnchor.constraint(equalTo: stage.view.trailingAnchor),
                ])
                stage.view.bringSubviewToFront(page.webView)
                addRefresh(to: page)
                page.webView.pageZoom = CGFloat(browser.settings.zoom) / 100
            }
            followScroll(of: page)
            setSlim(false)
            browser.pool.trim(keeping: browser.session.currentID)
        }
        refreshBars()
    }

    private func addRefresh(to page: WebTab) {
        guard page.webView.scrollView.refreshControl == nil else { return }
        let control = UIRefreshControl()
        control.addAction(UIAction { [weak page, weak control] _ in
            page?.webView.reload()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { control?.endRefreshing() }
        }, for: .valueChanged)
        page.webView.scrollView.refreshControl = control
    }

    /// The left edge of a tab's first page: back to the tab it came from.
    @objc private func edgeBack(_ pan: UIScreenEdgePanGestureRecognizer) {
        if pan.state == .ended, pan.translation(in: view).x > 60 { browser.goBack() }
    }

    @objc private func showBackList(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began, let page = shownPage else { return }
        let list = page.webView.backForwardList
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        for item in list.backList.suffix(8).reversed() {
            sheet.addAction(UIAlertAction(title: item.title.flatMap { $0.isEmpty ? nil : $0 } ?? item.url.absoluteString, style: .default) { _ in
                page.webView.go(to: item)
            })
        }
        if let opener = browser.session.tab(browser.session.current.opener) {
            sheet.addAction(UIAlertAction(title: "元のタブ: \(opener.displayTitle)", style: .default) { [weak self] _ in self?.browser.select(opener.id) })
        }
        guard !sheet.actions.isEmpty else { return }
        sheet.addAction(UIAlertAction(title: "閉じる", style: .cancel))
        sheet.popoverPresentationController?.sourceView = bottom.back
        present(sheet, animated: true)
    }

    // MARK: Screens. All of them are sheets: pulling down past their top closes them.

    private func present<Content: View>(_ content: Content, detents: [UISheetPresentationController.Detent] = [.large()]) {
        let host = UIHostingController(rootView: content.environmentObject(browser))
        presentSheet(host, detents: detents)
    }

    private func presentSheet(_ screen: UIViewController, detents: [UISheetPresentationController.Detent] = [.large()]) {
        setFull(false)
        setSlim(false)
        toast.hide()
        screen.modalPresentationStyle = .pageSheet
        screen.sheetPresentationController?.detents = detents
        screen.sheetPresentationController?.prefersGrabberVisible = true
        screen.sheetPresentationController?.preferredCornerRadius = 20
        let show = { self.present(screen, animated: true) }
        if presentedViewController != nil { dismiss(animated: true, completion: show) } else { show() }
    }

    private func showTabs() {
        let open = { [weak self] in
            guard let self else { return }
            presentSheet(TabGridViewController(browser: browser))
        }
        if let page = shownPage { browser.takePicture(of: page, then: open) } else { open() }
    }

    private func showBookmarks() { present(BookmarksView()) }
    private func showSearch(_ mode: SearchView.Mode) { present(SearchView(mode: mode)) }

    private func showMenu() { present(MainMenu(), detents: [.medium(), .large()]) }

    private func showStopped() {
        guard let page = shownPage else { return }
        present(StoppedView(items: page.stopped.map { .init(url: $0.url, reason: $0.reason) }) { [weak self] in self?.openStopped($0, $1) },
                detents: [.medium(), .large()])
    }

    private func openStopped(_ url: URL, _ reason: MoveBlock.Reason) {
        guard let page = shownPage else { return }
        switch reason {
        case .app: UIApplication.shared.open(url)
        case .popup: browser.openAndGo(url, from: page.id)
        default: page.load(url)
        }
    }

    private func showPageMenu() {
        guard let page = shownPage else { return }
        var actions = PageMenu.Actions()
        actions.find = { page.webView.findInteraction?.presentFindNavigator(showingReplace: false) }
        actions.reload = { page.webView.reload() }
        actions.forward = { page.webView.goForward() }
        actions.copy = { [weak self] in
            UIPasteboard.general.url = page.webView.url
            self?.browser.notices.send(.init(text: "URLをコピーしました"))
        }
        actions.app = { [weak self] in
            guard let url = page.webView.url else { return }
            UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { opened in
                if !opened { self?.browser.notices.send(.init(text: "このページを開けるアプリがありません")) }
            }
        }
        actions.desktop = {
            page.wantsDesktop.toggle()
            page.webView.reload()
        }
        actions.zoom = { page.webView.pageZoom = CGFloat($0) / 100 }
        actions.stopped = { [weak self] in self?.showStopped() }
        present(PageMenu(title: page.webView.title ?? "", canGoForward: page.webView.canGoForward,
                         stopped: page.stopped.count, actions: actions), detents: [.medium(), .large()])
    }

    private func bookmarkPage() {
        guard let page = shownPage, let url = page.webView.url else { return }
        let id = browser.bookmark(url: url, title: page.webView.title ?? "", page: page)
        CentreDialog.show(FolderPicker(bookmark: id), browser: browser) { [weak self] in self?.settle(id) }
    }

    private func settle(_ id: UUID) {
        guard browser.library.bookmark(id) != nil else { return }
        browser.settle(id)
        let names = browser.library.folders(of: id).map(\.name).joined(separator: "、")
        browser.notices.send(.init(text: "\(names) に入れました"))
    }

    private func share() {
        guard let url = shownPage?.webView.url else { return }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = top.anchorForShare
        present(sheet, animated: true)
    }
}

extension BrowserViewController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        // With pages to go back to, the web view's own swipe does it.
        shownPage?.webView.canGoBack != true && browser.canGoBack
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

extension BrowserViewController: WebTabDelegate {
    func webTabChanged(_ tab: WebTab) {
        browser.pageMoved(tab)
        if tab === shownPage { refreshBars() }
    }

    func webTabFinished(_ tab: WebTab) { browser.pageFinished(tab) }

    func webTab(_ tab: WebTab, blocked reason: MoveBlock.Reason, url: URL, notify: Bool) {
        guard notify, tab === shownPage else { return }
        browser.notices.send(.init(text: reason.notice, action: "開く") { [weak self] in self?.openStopped(url, reason) })
    }

    func webTab(_ tab: WebTab, opens url: URL?, with configuration: WKWebViewConfiguration) -> WebTab? {
        guard let new = browser.adoptTab(from: tab.id, url: url, configuration: configuration) else { return nil }
        // Shown on the next turn: WebKit must get its web view back first.
        DispatchQueue.main.async { [weak self] in if tab === self?.shownPage { self?.browser.select(new.id) } }
        return new
    }

    func webTabClosesItself(_ tab: WebTab) { browser.close(tab: tab.id) }

    func webTab(_ tab: WebTab, linkMenuFor url: URL) -> [UIMenuElement] {
        func item(_ title: String, _ symbol: String, _ run: @escaping () -> Void) -> UIAction {
            UIAction(title: title, image: UIImage(systemName: symbol)) { _ in run() }
        }
        return [
            item("新規タブで開く", "plus.square.on.square") { [weak self] in self?.browser.openBehind(url, from: tab.id) },
            item("開いてすぐ移動", "arrow.right") { [weak self] in self?.browser.openAndGo(url, from: tab.id) },
            item("ブックマークに追加", "bookmark") { [weak self] in
                guard let self else { return }
                let id = browser.bookmark(url: url, title: "", page: nil)
                CentreDialog.show(FolderPicker(bookmark: id), browser: browser) { [weak self] in self?.settle(id) }
            },
            item("URLをコピー", "doc.on.doc") { [weak self] in
                UIPasteboard.general.url = url
                self?.browser.notices.send(.init(text: "URLをコピーしました"))
            },
            item("共有", "square.and.arrow.up") { [weak self] in
                guard let self else { return }
                let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                sheet.popoverPresentationController?.sourceView = top.anchorForShare
                present(sheet, animated: true)
            },
        ]
    }

    func webTab(_ tab: WebTab, saved file: URL) {
        browser.notices.send(.init(text: "「\(file.lastPathComponent)」を保存しました", action: "開く") { [weak self] in
            guard let self else { return }
            let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = top.anchorForShare
            present(sheet, animated: true)
        })
    }

    func webTab(_ tab: WebTab, shows alert: UIViewController) -> Bool {
        // Only the page on screen may put up a dialog.
        guard tab === shownPage, presentedViewController == nil, view.window != nil else { return false }
        present(alert, animated: true)
        return true
    }
}

struct FailureView: View {
    var message: String
    var retry: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Text("ページを開けませんでした").font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("もう一度開く", action: retry).buttonStyle(.borderedProminent)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.page)
    }
}
