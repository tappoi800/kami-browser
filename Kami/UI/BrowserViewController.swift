import PDFKit
import Combine
import SwiftUI
import UIKit
import WebKit

/// The main screen: one page with a bar above and a bar below.
final class BrowserViewController: UIViewController {
    private let browser: Browser
    private let profiles: Profiles
    private let top = TopBar(), bottom = BottomBar(), toast = Toast()
    /// Holds the pages. It lies between the bars, never under them.
    private let stage = Stage()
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
    private var backAfter = Date.distantPast
    private var picker: PickPanel?
    private var work: (task: WholePage, cover: WorkCover)?
    private lazy var backstage: Backstage = {
        let backstage = Backstage(makePage: { [browser] in
            let page = browser.pool.loosePage()
            page.webView.pageZoom = CGFloat(browser.settings.zoom) / 100
            return page
        }, size: { [weak self] in
            // As between the bars. One height for all, whatever the bars do meanwhile.
            guard let self else { return CGSize(width: 390, height: 700) }
            let safe = view.safeAreaInsets
            return CGSize(width: view.bounds.width, height: max(300, view.bounds.height - safe.top - TopBar.height - BottomBar.height(over: safe.bottom)))
        })
        backstage.progress = { [weak self] in
            self?.bottom.show(work: $0)
            self?.browser.working.send($0)
        }
        return backstage
    }()
    private var hasLeft = false, hasLookedForRest = false
    /// UIKit does not hold on to it.
    private var sheetMaker: EdgeSheet.Maker?

    init(browser: Browser, profiles: Profiles) {
        self.browser = browser
        self.profiles = profiles
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Style.page
        browser.pool.delegate = self
        browser.keepLinks = { [weak self] in self?.keepLinks($0, under: $1) }
        browser.keepAgain = { [weak self] in self?.keepAgain($0) }

        stage.backgroundColor = Style.page
        stage.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stage)
        empty.text = "＋を押して検索"
        empty.textColor = .tertiaryLabel
        empty.textAlignment = .center
        addChild(failure)
        stage.overlays = [empty, failure.view]
        failure.didMove(toParent: self)

        for bar in [top, bottom] as [UIView] {
            bar.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(bar)
        }
        paint()
        topHeight = top.heightAnchor.constraint(equalToConstant: 100)
        bottomHeight = bottom.heightAnchor.constraint(equalToConstant: 84)
        bottomEdge = bottom.topAnchor.constraint(equalTo: view.bottomAnchor)
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: view.topAnchor),
            top.leadingAnchor.constraint(equalTo: view.leadingAnchor), top.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottom.leadingAnchor.constraint(equalTo: view.leadingAnchor), bottom.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topHeight, bottomHeight, bottomEdge,
            stage.topAnchor.constraint(equalTo: top.bottomAnchor), stage.bottomAnchor.constraint(equalTo: bottom.topAnchor),
            stage.leadingAnchor.constraint(equalTo: view.leadingAnchor), stage.trailingAnchor.constraint(equalTo: view.trailingAnchor),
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
        leaveFull.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(strokeLeaveFull)))
        connect()

        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeBack))
        edge.edges = .left
        edge.delegate = self
        view.addGestureRecognizer(edge)

        toast.bottomInset = { [weak self] in
            guard let self else { return 0 }
            if let room = FullViewer.roomBelow { return room }
            let safe = view.safeAreaInsets.bottom
            // A menu on its way out still counts as presented, but the bar is about to show.
            let covered = presentedViewController.map { !$0.isBeingDismissed } ?? false
            return covered || slim || full ? max(safe, 8) : BottomBar.height(over: safe)
        }
        browser.shown.sink { [weak self] in self?.showCurrent() }.store(in: &bag)
        browser.notices.sink { [weak self] in self?.toast.show($0, in: UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first) }.store(in: &bag)
        browser.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in self?.refreshBars() }.store(in: &bag)
        profiles.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in self?.paint() }.store(in: &bag)
    }

    /// The bars in the colour of the profile.
    private func paint() {
        let colour = profiles.current.tone.bar
        top.backgroundColor = colour
        bottom.backgroundColor = colour
    }

    /// Another profile takes the screen.
    func leave() {
        picker?.removeFromSuperview()
        work?.task.stop()
        hasLeft = true
        backstage.stop()
        scrolling = nil
        bag = []
        if browser.pool.delegate === self { browser.pool.delegate = nil }
        stage.show([nil], active: 0)
        toast.end()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if shownPage == nil { showCurrent() }
        askForWords()
        finishKeeping()
    }

    /// The first time there is nothing to show: ask for words at once.
    func askForWords() {
        guard !askedForWords, view.window != nil, presentedViewController == nil else { return }
        askedForWords = true
        if browser.session.current.url == nil { showSearch(.newTab) }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        placeBars()
    }

    // MARK: The bars

    private func placeBars() {
        let safe = view.safeAreaInsets
        topHeight.constant = full ? 0 : safe.top + (slim ? TopBar.slimHeight : TopBar.height)
        bottomHeight.constant = BottomBar.height(over: safe.bottom)
        bottomEdge.constant = slim || full ? 0 : -bottomHeight.constant
    }

    override var prefersStatusBarHidden: Bool { full }
    override var prefersHomeIndicatorAutoHidden: Bool { full }

    private func setFull(_ value: Bool) {
        guard full != value else { return }
        full = value
        // "Back" comes up where this button was: a second press must not reach it.
        if !value { backAfter = Date().addingTimeInterval(0.6) }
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

    /// Full screen has no bar to stroke: the button takes its place.
    @objc private func strokeLeaveFull(_ pan: UIPanGestureRecognizer) {
        guard pan.state == .ended else { return }
        let x = pan.translation(in: view).x
        if abs(x) > 40 { browser.selectNeighbour(x < 0 ? 1 : -1) }
    }

    private func setSlim(_ value: Bool) {
        guard !full, slim != value, !value || (picker == nil && work == nil) else { return }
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
        bottom.onBack = { [weak self] in
            guard let self, Date() > backAfter else { return }
            browser.goBack()
        }
        bottom.onMenu = { [weak self] in self?.showMenu() }
        bottom.onTabs = { [weak self] in self?.showTabs() }
        bottom.onBookmarks = { [weak self] in self?.showBookmarks() }
        bottom.onNew = { [weak self] in self?.showSearch(.newTab) }
        bottom.onNewInGroup = { [weak self] in self?.showSearch(.inGroup) }
        bottom.profiles = { [weak self] in self?.profileItems() ?? [] }
        stage.onFocus = { [weak self] side in
            guard let self, let id = browser.split?.both[safe: side] else { return }
            browser.focus(id)
        }
        stage.onEnd = { [weak self] side in self?.browser.endSplit(keeping: self?.browser.split?.both[safe: side]) }
        stage.onSwap = { [weak self] in self?.browser.swapSides() }
        let press = UILongPressGestureRecognizer(target: self, action: #selector(showBackList))
        bottom.back.addGestureRecognizer(press)
    }

    // MARK: The page

    private func showCurrent() {
        let page = browser.page
        let ids = browser.split?.both ?? [browser.session.currentID]
        let pages = ids.map { id in id == browser.session.currentID ? page : browser.session.tab(id).flatMap { $0.url == nil ? nil : browser.pool.page(for: $0) } }
        if page !== shownPage {
            endPicking()
            if let old = shownPage { browser.takePicture(of: old) }
        }
        let same = page === shownPage && page?.webView.window != nil
        shownPage = page
        for page in pages.compactMap({ $0 }) {
            addRefresh(to: page)
            page.webView.pageZoom = CGFloat(browser.settings.zoom) / 100
            page.wasSeen = true
        }
        stage.show(pages.map { $0?.webView }, active: ids.firstIndex(of: browser.session.currentID) ?? 0)
        if !same {
            followScroll(of: page)
            setSlim(false)
            browser.trim()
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

    /// `height`: lower than the whole screen at first; pulling it up makes it whole.
    private func present<Content: View>(_ content: Content, height: ((CGFloat) -> CGFloat)? = nil) {
        let host = UIHostingController(rootView: content.environmentObject(browser).environmentObject(profiles))
        host.view.backgroundColor = Style.ground
        presentSheet(host, height: height)
    }

    private func presentSheet(_ screen: UIViewController, height: ((CGFloat) -> CGFloat)? = nil) {
        setFull(false)
        setSlim(false)
        toast.hide()
        if let height {
            let maker = EdgeSheet.Maker(height: height)
            sheetMaker = maker
            screen.modalPresentationStyle = .custom
            screen.transitioningDelegate = maker
        } else {
            screen.modalPresentationStyle = .pageSheet
            screen.sheetPresentationController?.prefersGrabberVisible = true
            screen.sheetPresentationController?.preferredCornerRadius = 20
        }
        let show = { self.present(screen, animated: true) }
        if presentedViewController != nil { dismiss(animated: true, completion: show) } else { show() }
    }

    private func showTabs() {
        let open = { [weak self] in
            guard let self else { return }
            presentSheet(TabGridViewController(browser: browser, onNew: { [weak self] in self?.showSearch(.newTab) },
                                                 onNewInGroup: { [weak self] in self?.showSearch(.inGroup) }))
        }
        if let page = shownPage { browser.takePicture(of: page, then: open) } else { open() }
    }

    private func showBookmarks() { present(BookmarksView()) }

    /// The search takes the whole screen, at once and without sliding in.
    private func showSearch(_ mode: SearchView.Mode) {
        setFull(false)
        setSlim(false)
        toast.hide()
        let leave = { [weak self] in self?.dismiss(animated: false) ?? () }
        let host = UIHostingController(rootView: SearchView(mode: mode, leave: leave).environmentObject(browser))
        host.view.backgroundColor = Style.page
        host.modalPresentationStyle = .fullScreen
        let show = { self.present(host, animated: false) }
        if presentedViewController != nil { dismiss(animated: false, completion: show) } else { show() }
    }

    private func showMenu() {
        // High enough for every row, so that nothing hides below the edge.
        present(MainMenu(enter: { [weak self] in self?.enter($0) }), height: { _ in 680 })
    }

    func showRestore() { present(NavigationStack { RestoreView() }) }

    // MARK: Profiles

    private func profileItems() -> [UIMenuElement] {
        profiles.list.map { profile in
            UIAction(title: profile.name, image: UIImage(systemName: profiles.isOpen(profile.id) ? "person.crop.circle" : "lock.fill"),
                     state: profile.id == profiles.currentID ? .on : .off) { [weak self] _ in self?.enter(profile.id) }
        }
    }

    private func enter(_ id: String) {
        guard !profiles.enter(id), let profile = profiles.profile(id) else { return }
        CentreDialog.show(UnlockView(profile: profile).environmentObject(profiles), browser: browser)
    }

    private func showStopped() {
        guard let page = shownPage else { return }
        present(StoppedView(items: page.stopped.map { .init(url: $0.url, reason: $0.reason) }) { [weak self] in self?.openStopped($0, $1) },
                height: { $0 * 0.55 })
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
        actions.findInSite = { [weak self] in self?.showSiteSearch(page) }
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
        actions.translate = { [weak self] in
            guard let self else { return }
            if page.isTranslated { return PageTranslation.undo(page) }
            PageTranslation.start(page, in: self) { [weak self] in self?.browser.notices.send(.init(text: $0)) }
        }
        actions.hide = { [weak self] in self?.startPicking(on: page) }
        actions.shoot = { [weak self] in self?.photograph(page) }
        actions.keep = { [weak self] in self?.keepPages(group: false) }
        actions.shootSeen = { [weak self] in self?.photographSeen(page) }
        actions.keepSeen = { [weak self] in self?.keepSeen(page) }
        actions.stopWork = { [weak self] in self?.stopWork() }
        actions.keepGroup = { [weak self] in self?.keepPages(group: true) }
        actions.zoom = { page.webView.pageZoom = CGFloat($0) / 100 }
        actions.stopped = { [weak self] in self?.showStopped() }
        present(PageMenu(title: page.webView.title ?? "", canGoForward: page.webView.canGoForward,
                         stopped: page.stopped.count, isTranslated: page.isTranslated, isWorking: backstage.isWorking,
                         url: page.webView.url, actions: actions), height: { max(500, $0 * 0.62) })
    }

    private func showSiteSearch(_ page: WebTab) {
        let search = browser.siteSearch
        search.ended = { [weak self, weak search, weak page] in
            guard let self, let search else { return }
            let count = search.hits.count
            browser.notices.send(.init(text: count == 0 ? "サイト内の検索: まだ見つかっていません" : "サイト内の検索: \(count)件見つかりました", action: "見る") { [weak self] in
                guard let self else { return }
                // From the page it began on, or from another one of the same site.
                if let now = shownPage, search.covers(now.webView.url) { return showSiteSearch(now) }
                if let page, page.webView.url != nil { showSiteSearch(page) }
            })
        }
        present(SiteSearchView(search: search, page: page))
    }

    private func bookmarkPage() {
        guard let page = shownPage, let url = page.webView.url else { return }
        let id = browser.bookmark(url: url, title: page.webView.title ?? "", page: page)
        CentreDialog.show(FolderPicker(bookmark: id), pulls: false, browser: browser) { [weak self] in self?.settle(id) }
    }

    private func settle(_ id: UUID) {
        guard browser.library.bookmark(id) != nil else { return }
        browser.settle(id)
        let names = browser.library.folders(of: id).map { browser.library.path(of: $0.id) }.joined(separator: "、")
        browser.notices.send(.init(text: "\(names) に入れました"))
    }

    private func share() {
        if let url = shownPage?.webView.url { share([url]) }
    }

    private func share(_ items: [Any]) {
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = top.anchorForShare
        present(sheet, animated: true)
    }
}

// MARK: - Taking parts away, whole-page pictures, saved pages

extension BrowserViewController {
    private func startPicking(on page: WebTab) {
        endPicking()
        setSlim(false)
        page.webView.evaluateJavaScript(PageScript.pick, in: nil, in: .kami) { _ in }
        func ask(_ code: String, _ then: @escaping (Any?) -> Void = { _ in }) {
            page.webView.evaluateJavaScript("globalThis.__kamiPick ? globalThis.__kamiPick.\(code) : null", in: nil, in: .kami) { result in
                MainActor.assumeIsolated { then(try? result.get()) }
            }
        }
        let panel = PickPanel()
        panel.onWider = { ask("wider()") }
        panel.onNarrower = { ask("narrower()") }
        panel.onCancel = { [weak self] in self?.endPicking() }
        panel.onRemove = { [weak self] in
            ask("chosen()") { found in
                guard let self else { return }
                guard let found = found as? [String: String], let selector = found["selector"] else {
                    return self.browser.notices.send(.init(text: "先に、消したいところを押してください"))
                }
                self.endPicking()
                self.browser.hide(selector, words: found["words"] ?? "", on: page)
            }
        }
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: view.leadingAnchor), panel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor), panel.topAnchor.constraint(equalTo: bottom.topAnchor, constant: -44),
        ])
        picker = panel
        // The panel is higher than the bar: the end of the page can still be brought above it.
        page.webView.scrollView.contentInset.bottom = 44
    }

    private func endPicking() {
        guard let picker else { return }
        picker.removeFromSuperview()
        self.picker = nil
        shownPage?.webView.scrollView.contentInset.bottom = 0
        shownPage?.webView.evaluateJavaScript("globalThis.__kamiPick && globalThis.__kamiPick.stop()", in: nil, in: .kami) { _ in }
    }

    /// Covers the screen while a page is worked on, and gives the way out.
    private func begin(_ title: String, on page: WebTab) -> WholePage {
        setSlim(false)
        let job = WholePage(page), cover = WorkCover(title: title)
        cover.onStop = { [weak job] in job?.stop() }
        job.progress = { [weak cover] in cover?.show($0) }
        work?.cover.removeFromSuperview()
        view.pin(cover)
        work = (job, cover)
        return job
    }

    private func endWork() {
        work?.cover.removeFromSuperview()
        work = nil
    }

    // MARK: Saving, in the background or as seen

    private func behind(_ name: String, _ pages: [Backstage.Page], files: Bool = false, each: @escaping (WebTab, WholePage, Backstage.Page) async throws -> Void,
                        done: @escaping ([(page: Backstage.Page, error: Error)], Bool) -> Void) {
        let new = backstage.add(.init(name: name, pages: pages, takesFiles: files, each: each, done: done))
        guard new else { return browser.notices.send(.init(text: "今やっているところです")) }
        browser.notices.send(.init(text: "裏で\(name)しています", action: "やめる") { [weak self] in self?.stopWork() })
    }

    private func photograph(_ page: WebTab) {
        guard let url = page.webView.url else { return }
        let browser = browser, title = page.webView.title ?? ""
        var shot: WholeShot?, cut = false
        behind("撮影", [.init(url: url, title: title, desktop: page.wantsDesktop)], each: { page, work, _ in
            (shot, cut) = try await Self.shoot(page, work, browser)
        }, done: { [weak self, weak page] failed, _ in
            if let shot { return Self.tell(shot, cut: cut, browser) }
            if let first = failed.first { self?.offerSeen("撮れませんでした", first.error, title) { if let page { self?.photographSeen(page) } } }
        })
    }

    /// The page on screen itself, with everything as it stands. Nothing else can be done meanwhile.
    private func photographSeen(_ page: WebTab) {
        guard work == nil, page === shownPage else { return }
        let job = begin("ページ全体を撮っています", on: page), browser = browser
        Task {
            defer { endWork() }
            try? await Task.sleep(nanoseconds: 350_000_000)
            do {
                let (shot, cut) = try await Self.shoot(page, job, browser)
                Self.tell(shot, cut: cut, browser)
            } catch { browser.notices.send(.init(text: error is WholePage.Trouble ? error.localizedDescription : "撮れませんでした")) }
        }
    }

    private static func shoot(_ page: WebTab, _ work: WholePage, _ browser: Browser) async throws -> (WholeShot, Bool) {
        guard let url = page.webView.url else { throw WholePage.Trouble.empty }
        let shelf = browser.shots
        var shot = WholeShot(url: url, title: page.webView.title ?? "", parts: 0)
        do {
            let made = try await work.photograph { part, data in try shelf.vault.write(data, as: shot.name(part)) }
            shot.parts = made.parts
            try shelf.add(shot)
            return (shot, made.cut)
        } catch {
            for file in shelf.vault.names where file.hasPrefix(shot.id.uuidString) { shelf.vault.remove(file) }
            throw error
        }
    }

    private static func tell(_ shot: WholeShot, cut: Bool, _ browser: Browser) {
        browser.notices.send(.init(text: cut ? "長いページなので、途中までを撮りました" : "全体スクショを保存しました", action: "見る") {
            FullViewer.show(.shot(shot), browser: browser)
        })
    }

    private func offerSeen(_ text: String, _ error: Error, _ title: String, _ run: @escaping () -> Void) {
        let why = error is Backstage.Trouble ? error.localizedDescription : text
        browser.notices.send(.init(text: why, action: "見たままで試す", run: run))
    }

    private func keepPages(group: Bool) {
        let browser = browser, home = browser.session.currentGroup
        let shown = shownPage
        var pages: [Backstage.Page] = []
        if group {
            pages = home.tabs.compactMap { tab in
                guard let url = tab.url, ["http", "https"].contains(url.scheme ?? "") else { return nil }
                return .init(url: url, title: tab.displayTitle, desktop: browser.pool.existing(tab.id)?.wantsDesktop ?? false)
            }
        } else if let shown, let url = shown.webView.url {
            pages = [.init(url: url, title: shown.webView.title ?? "", desktop: shown.wantsDesktop)]
        }
        guard !pages.isEmpty else { return }
        let set = group ? UUID() : nil, setName = group ? home.displayName : nil
        let begin = { [weak self, pages] (open: [String]) in
            var pages = pages
            if let url = shown?.webView.url, let i = pages.firstIndex(where: { $0.url == url }) { pages[i].open = open }
            self?.keepPages(pages, group: group, set: set, setName: setName, shown: shown)
        }
        guard let shown else { return begin([]) }
        Task { begin(await WholePage.openParts(of: shown)) }
    }

    private func keepPages(_ pages: [Backstage.Page], group: Bool, set: UUID?, setName: String?, shown: WebTab?) {
        let browser = browser
        var made: [KeptPage] = []
        behind(group ? "グループを保存" : "保存", pages, files: true, each: { page, work, from in
            made.append(try await Self.keep(page, work, browser, set: set, setName: setName, from: from))
        }, done: { [weak self, weak shown] failed, stopped in
            if made.isEmpty {
                if let first = failed.first {
                    if group { browser.notices.send(.init(text: "保存できませんでした")) } else {
                        self?.offerSeen("保存できませんでした", first.error, first.page.title) { if let shown { self?.keepSeen(shown) } }
                    }
                }
                return
            }
            let missing = made.reduce(0) { $0 + ($1.missing ?? 0) }
            let text = stopped ? "やめました（\(made.count)ページは保存済み）"
                : made.count < pages.count ? "\(pages.count)ページのうち\(made.count)ページを保存しました"
                : group ? "グループの\(made.count)ページを保存しました" : "ページを保存しました"
            Self.tell(made[0], missing > 0 ? text + "。画像\(missing)枚は入りませんでした" : text, browser)
        })
    }

    private func keepSeen(_ page: WebTab) {
        guard work == nil, page === shownPage else { return }
        let job = begin("保存しています", on: page), browser = browser
        Task {
            defer { endWork() }
            try? await Task.sleep(nanoseconds: 350_000_000)
            do {
                let kept = try await Self.keep(page, job, browser, set: nil, setName: nil), missing = kept.missing ?? 0
                Self.tell(kept, missing > 0 ? "ページを保存しました。画像\(missing)枚は入りませんでした" : "ページを保存しました", browser)
            } catch { browser.notices.send(.init(text: error is WholePage.Trouble ? error.localizedDescription : "保存できませんでした")) }
        }
    }

    /// Keeps what links of a kept page lead to. It opens from there and does not stand in the list.
    private func keepLinks(_ links: [KeptLink], under root: UUID) {
        guard !links.isEmpty else { return }
        let browser = browser, shelf = browser.kept
        var made: [KeptPage] = []
        let note = Unfinished(root: root, links: links)
        Unfinished.change(in: shelf.vault) { all in
            if !all.contains(where: { $0.root == root && $0.links == links }) { all.append(note) }
        }
        behind(links.count > 1 ? "\(links.count)件を保存" : "リンク先を保存", links.map { .init(url: $0.url, title: $0.title, mayMove: true) }, files: true, each: { page, work, from in
            let old = shelf.items.first { $0.parent == root && $0.leads(to: KeptPage.plain(from.url)) }
            made.append(try await Self.keep(page, work, browser, set: nil, setName: nil, from: from, parent: root, again: old))
            Unfinished.change(in: shelf.vault) { all in
                if let i = all.firstIndex(where: { $0.id == note.id }) { all[i].links.removeAll { $0.url == from.url } }
            }
        }, done: { [weak self] failed, stopped in
            // The profile closed: the rest is for the next time.
            guard self?.hasLeft == false else { return }
            Unfinished.change(in: shelf.vault) { $0.removeAll { $0.id == note.id } }
            // The page they belong to was deleted meanwhile.
            guard shelf.items.contains(where: { $0.id == root }) else { return }
            let missing = made.reduce(0) { $0 + ($1.missing ?? 0) }, lack = missing > 0 ? "。画像\(missing)枚は入りませんでした" : ""
            if stopped { return browser.notices.send(.init(text: "やめました（\(made.count)件は保存済み）")) }
            guard let first = failed.first else { return browser.notices.send(.init(text: "\(made.count)件を保存しました" + lack)) }
            let name = first.page.title.isEmpty ? Address.shown(first.page.url) : first.page.title
            let what = failed.count == 1 ? "「\(name.prefix(20))」" : "「\(name.prefix(14))」など\(failed.count)件"
            let login = failed.contains { ($0.error as? Backstage.Trouble) == .login } ? "（ログインが必要です）" : ""
            browser.notices.send(.init(text: (made.isEmpty ? "" : "\(made.count)件を保存。") + what + "は保存できませんでした" + login, action: "もう一度") {
                self?.keepLinks(failed.map { KeptLink(url: $0.page.url, title: $0.page.title) }, under: root)
            })
        })
    }

    /// Goes on with what was left when iOS ended the app.
    private func finishKeeping() {
        guard !hasLookedForRest else { return }
        hasLookedForRest = true
        let shelf = browser.kept, left = Unfinished.all(in: shelf.vault)
        guard !left.isEmpty else { return }
        Unfinished.change(in: shelf.vault) { $0 = [] }
        for old in left where shelf.items.contains(where: { $0.id == old.root }) { keepLinks(old.links, under: old.root) }
    }

    /// Ended by the person, with all that waits.
    private func stopWork() {
        Unfinished.change(in: browser.kept.vault) { $0 = [] }
        backstage.stop()
    }

    /// The page as it is today in the place of the one kept before. What was kept from its links stays.
    private func keepAgain(_ old: KeptPage) {
        let browser = browser, url = old.links?.first.flatMap(URL.init(string:)) ?? old.url
        var made: KeptPage?
        behind("保存し直", [.init(url: url, title: old.title, mayMove: old.parent != nil)], files: true, each: { page, work, from in
            made = try await Self.keep(page, work, browser, set: nil, setName: nil, from: from, again: old)
        }, done: { failed, stopped in
            if let made {
                let missing = made.missing ?? 0
                browser.notices.send(.init(text: "保存し直しました" + (missing > 0 ? "。画像\(missing)枚は入りませんでした" : "")))
            } else if !stopped {
                let why = (failed.first?.error as? Backstage.Trouble)?.localizedDescription
                browser.notices.send(.init(text: "保存し直せませんでした。前のものは残っています" + (why.map { "（\($0)）" } ?? "")))
            }
        })
    }

    /// `from`: where the work behind the page was sent to. `again`: takes the place of that one.
    private static func keep(_ page: WebTab, _ work: WholePage, _ browser: Browser, set: UUID?, setName: String?, from: Backstage.Page? = nil,
                             parent: UUID? = nil, again old: KeptPage? = nil) async throws -> KeptPage {
        let shelf = browser.kept, link = from?.url
        var item: KeptPage
        let data: Data
        if let caught = page.caught {
            data = try Data(contentsOf: caught.file, options: .mappedIfSafe)
            guard !data.isEmpty, let url = link ?? caught.url else { throw WholePage.Trouble.empty }
            let words = from?.title ?? ""
            item = KeptPage(url: url, title: words.isEmpty ? caught.name : words, set: set, setName: setName, missing: 0, form: KeptPage.form(name: caught.name, type: caught.type))
        } else {
            guard let url = page.webView.url else { throw WholePage.Trouble.empty }
            let made = try await work.archive(), title = page.webView.title ?? ""
            data = made.data
            item = KeptPage(url: url, title: title.isEmpty ? from?.title ?? "" : title, set: set, setName: setName, missing: made.missing)
        }
        item.parent = parent
        if let link, KeptPage.plain(link) != KeptPage.plain(item.url) { item.links = [KeptPage.plain(link)] }
        if let old {
            guard let now = shelf.items.first(where: { $0.id == old.id }) else { throw WholePage.Trouble.stopped }
            item.id = now.id
            item.parent = now.parent
            item.set = now.set
            item.setName = now.setName
            item.links = Array(Set((now.links ?? []) + (item.links ?? []) + [KeptPage.plain(now.url)])).sorted().filter { $0 != KeptPage.plain(item.url) }
        } else if let parent, !shelf.items.contains(where: { $0.id == parent }) { throw WholePage.Trouble.stopped }
        var picture: UIImage?
        if item.form == nil { picture = await browser.look(of: page) }
        if item.form == "pdf" { picture = PDFDocument(data: data)?.page(at: 0)?.thumbnail(of: CGSize(width: 400, height: 560), for: .cropBox) }
        do {
            try shelf.vault.write(data, as: item.page)
            if let picture = picture?.jpegData(compressionQuality: 0.75) { try? shelf.vault.write(picture, as: item.picture) }
            if let old {
                try shelf.replace(item)
                if old.page != item.page { shelf.vault.remove(old.page) }
            } else { try shelf.add(item) }
            return item
        } catch {
            // The old one keeps its files.
            guard old?.page != item.page else { throw error }
            shelf.vault.remove(item.page)
            shelf.vault.remove(item.picture)
            throw error
        }
    }

    private static func tell(_ page: KeptPage, _ text: String, _ browser: Browser) {
        browser.notices.send(.init(text: text, action: "見る") { FullViewer.show(.page(page), browser: browser) })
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
            item("もう1つの画面で開く", "rectangle.split.1x2") { [weak self] in self?.browser.openBeside(url, from: tab.id) },
            item("ブックマークに追加", "bookmark") { [weak self] in
                guard let self else { return }
                let id = browser.bookmark(url: url, title: "", page: nil)
                CentreDialog.show(FolderPicker(bookmark: id), pulls: false, browser: browser) { [weak self] in self?.settle(id) }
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

    func webTab(_ tab: WebTab, searches words: String) { browser.search(selected: words, from: tab.id) }

    func webTab(_ tab: WebTab, saved file: URL) {
        if browser.isLocked {
            // Into the profile; what is opened from here is a passing copy.
            guard let kept = browser.takeDownload(file) else { return browser.notices.send(.init(text: "保存できませんでした")) }
            browser.notices.send(.init(text: "「\(kept.name)」を保存しました", action: "開く") { [weak self] in
                guard let self, let copy = browser.openCopy(browser.downloads.vault.read(kept.file), name: kept.name) else { return }
                share([copy])
            })
            return
        }
        browser.notices.send(.init(text: "「\(file.lastPathComponent)」を保存しました", action: "開く") { [weak self] in
            self?.share([file])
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
