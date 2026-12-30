import Combine
import ImageIO
import Photos
import QuickLook
import UniformTypeIdentifiers
import UIKit
import WebKit

/// A kept page or a whole-page picture on the whole screen, read like any page: the bars leave while reading on.
final class FullViewer: UIViewController {
    enum Content { case page(KeptPage), shot(WholeShot) }

    private let content: Content
    private let browser: Browser
    private let top = UIView(), bottom = UIView(), stage = UIView()
    private let heading = UILabel(), detail = UILabel()
    private lazy var close = UIButton.symbol("xmark", label: "閉じる", size: 18) { [weak self] in self?.dismiss(animated: true) }
    private let more = UIButton.symbol("ellipsis", label: "保存ページの操作") {}
    private var topHeight: NSLayoutConstraint!, bottomEdge: NSLayoutConstraint!, bottomHeight: NSLayoutConstraint!
    private var scrolling: NSKeyValueObservation?
    private var lastY: CGFloat = 0
    private var quietUntil = Date.distantPast
    private var slim = false
    /// The kept pages gone through by links, the one on screen last.
    private var trail: [Leaf] = []
    private var bag: Set<AnyCancellable> = []
    private let progress = UIProgressView(progressViewStyle: .bar)
    /// While links are chosen to be kept: all there are on the page, and the addresses of the chosen.
    private var choice: (panel: ChoicePanel, all: [KeptLink], chosen: Set<String>)?

    /// One kept page or file on the screen.
    @MainActor
    private final class Leaf {
        var page: KeptPage
        var view = UIView()
        var web: WKWebView? { view as? WKWebView }
        var files: FileShower?
        /// The open copy of a Word file and the like.
        var file: URL?
        init(_ page: KeptPage) { self.page = page }
    }

    /// Files that WebKit cannot read, the way iOS shows them.
    private final class FileShower: QLPreviewController, QLPreviewControllerDataSource {
        let file: URL
        init(_ file: URL) {
            self.file = file
            super.init(nibName: nil, bundle: nil)
            dataSource = self
        }
        required init?(coder: NSCoder) { fatalError() }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { file as NSURL }
    }

    /// How much of the bottom its bar takes, when a viewer is up.
    static var roomBelow: CGFloat? {
        guard let viewer = front as? FullViewer else { return nil }
        if let panel = viewer.choice?.panel { return panel.bounds.height }
        return viewer.slim ? max(viewer.view.safeAreaInsets.bottom, 8) : viewer.bottomHeight.constant
    }

    private static var ground: UIViewController? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.ownWindow?.rootViewController
    }

    /// Whatever lies on top.
    private static var front: UIViewController? {
        guard var top = ground else { return nil }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    static func show(_ content: Content, browser: Browser) {
        guard let top = front else { return }
        let viewer = FullViewer(content, browser: browser)
        viewer.modalPresentationStyle = .fullScreen
        top.present(viewer, animated: true)
    }

    private init(_ content: Content, browser: Browser) {
        self.content = content
        self.browser = browser
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Style.page
        view.accessibilityViewIsModal = true
        stage.clipsToBounds = true
        for part in [stage, top, bottom] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        top.backgroundColor = Style.bar
        bottom.backgroundColor = Style.bar
        top.clipsToBounds = true
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        heading.accessibilityIdentifier = "viewer-title"
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabel
        let words = UIStackView(arrangedSubviews: [heading, detail])
        words.axis = .vertical
        words.alignment = .center
        words.spacing = 1
        words.translatesAutoresizingMaskIntoConstraints = false
        top.addSubview(words)
        // Closes the viewer in one go, however many links were followed. "戻る" goes one step.
        close.accessibilityIdentifier = "viewer-close"
        close.translatesAutoresizingMaskIntoConstraints = false
        top.addSubview(close)

        more.accessibilityIdentifier = "viewer-more"
        more.translatesAutoresizingMaskIntoConstraints = false
        more.showsMenuAsPrimaryAction = true
        more.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] in $0(self?.pageMenu() ?? []) }])
        if case .shot = content { more.isHidden = true }
        top.addSubview(more)
        progress.isHidden = true
        progress.translatesAutoresizingMaskIntoConstraints = false
        bottom.addSubview(progress)

        let row = UIStackView(arrangedSubviews: buttons())
        row.distribution = .fillEqually
        row.translatesAutoresizingMaskIntoConstraints = false
        bottom.addSubview(row)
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
            words.bottomAnchor.constraint(equalTo: top.bottomAnchor, constant: -7),
            words.centerXAnchor.constraint(equalTo: top.centerXAnchor),
            words.widthAnchor.constraint(lessThanOrEqualTo: top.widthAnchor, constant: -112),
            close.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 6),
            close.centerYAnchor.constraint(equalTo: words.centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 46), close.heightAnchor.constraint(equalToConstant: 46),
            more.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -6),
            more.centerYAnchor.constraint(equalTo: words.centerYAnchor),
            more.widthAnchor.constraint(equalToConstant: 46), more.heightAnchor.constraint(equalToConstant: 46),
            progress.topAnchor.constraint(equalTo: bottom.topAnchor),
            progress.leadingAnchor.constraint(equalTo: bottom.leadingAnchor), progress.trailingAnchor.constraint(equalTo: bottom.trailingAnchor),
            row.topAnchor.constraint(equalTo: bottom.topAnchor), row.heightAnchor.constraint(equalToConstant: 50),
            row.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -6),
        ])
        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeBack))
        edge.edges = .left
        view.addGestureRecognizer(edge)

        browser.working.receive(on: RunLoop.main).sink { [weak self] part in
            self?.progress.isHidden = part == nil
            self?.progress.setProgress(Float(part ?? 0), animated: part != nil)
        }.store(in: &bag)
        browser.kept.$items.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in self?.keptChanged() }.store(in: &bag)

        switch content {
        case .page(let page): open(page)
        case .shot(let shot):
            tell(shot.title, shot.url, shot.at, missing: 0)
            let picture = LongPicture(names: (0..<shot.parts).map(shot.name), vault: browser.shots.vault)
            picture.accessibilityIdentifier = "whole-shot"
            stage.pin(picture)
            follow(picture)
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        placeBars()
    }

    private func placeBars() {
        let safe = view.safeAreaInsets
        topHeight.constant = safe.top + (slim ? 0 : 46)
        bottomHeight.constant = BottomBar.height(over: safe.bottom)
        bottomEdge.constant = slim ? 0 : -bottomHeight.constant
        heading.alpha = slim ? 0 : 1
        detail.alpha = slim ? 0 : 1
        close.alpha = slim ? 0 : 1
        more.alpha = slim ? 0 : 1
    }

    private func buttons() -> [UIView] {
        let back = UIButton.symbol("chevron.left", label: "戻る", size: 21) { [weak self] in self?.goBack() }
        back.accessibilityIdentifier = "viewer-back"
        let site = UIButton.symbol("safari", label: "今のサイトを開く") { [weak self] in
            guard let self else { return }
            Self.leave(for: address, browser: browser)
        }
        let copy = UIButton.symbol("doc.on.doc", label: "URLをコピー", size: 18) { [weak self] in
            guard let self else { return }
            UIPasteboard.general.url = address
            browser.notices.send(.init(text: "URLをコピーしました"))
        }
        switch content {
        case .page:
            let find = UIButton.symbol("magnifyingglass", label: "ページ内検索") { [weak self] in
                self?.trail.last?.web?.findInteraction?.presentFindNavigator(showingReplace: false)
            }
            return [back, find, copy, site]
        case .shot(let shot):
            let send = UIButton.symbol("photo.badge.plus", label: "写真アプリに送る") { [browser] in Self.askToSend(shot, browser: browser) }
            return [back, send, copy, site]
        }
    }

    private var address: URL {
        switch content {
        case .page(let page): return trail.last?.page.url ?? page.url
        case .shot(let shot): return shot.url
        }
    }

    private func tell(_ title: String, _ url: URL, _ at: Date, missing: Int) {
        heading.text = title.isEmpty ? Address.shown(url) : title
        detail.text = "\(Address.shown(url))、\(at.formatted(date: .abbreviated, time: .shortened))に保存" + (missing > 0 ? "、画像\(missing)枚なし" : "")
    }

    private func goBack() {
        if choice != nil { return endChoosing() }
        guard trail.count > 1 else { return dismiss(animated: true) }
        let last = trail.removeLast()
        last.files?.willMove(toParent: nil)
        last.view.removeFromSuperview()
        last.files?.removeFromParent()
        showLast()
    }

    @objc private func edgeBack(_ pan: UIScreenEdgePanGestureRecognizer) {
        if pan.state == .ended, pan.translation(in: view).x > 60 { goBack() }
    }

    /// Closes everything that is up and opens the address as it is today.
    static func leave(for url: URL, browser: Browser) {
        ground?.dismiss(animated: true) { browser.open(url) }
    }

    // MARK: The bars leave while reading on

    private func follow(_ scroll: UIScrollView) {
        lastY = scroll.contentOffset.y
        setSlim(false)
        scrolling = scroll.observe(\.contentOffset) { [weak self] scroll, _ in MainActor.assumeIsolated { self?.scrolled(scroll) } }
    }

    private func scrolled(_ scroll: UIScrollView) {
        let y = scroll.contentOffset.y, end = scroll.contentSize.height - scroll.bounds.height
        if y <= 4 { lastY = y; setSlim(false); return }
        guard Date() > quietUntil, scroll.isTracking || scroll.isDecelerating, y < end - 4, !scroll.isZooming else { lastY = y; return }
        let moved = y - lastY
        guard abs(moved) > 10 else { return }
        lastY = y
        if moved > 0, y > 60, end > 200 { setSlim(true) } else if moved < 0 { setSlim(false) }
    }

    private func setSlim(_ value: Bool) {
        guard slim != value, !value || choice == nil else { return }
        slim = value
        quietUntil = Date().addingTimeInterval(0.3)
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.22) {
            self.placeBars()
            self.view.layoutIfNeeded()
        }
    }

    // MARK: Pictures

    static func askToSend(_ shot: WholeShot, browser: Browser) {
        guard browser.isLocked else { return send(shot, browser: browser) }
        let alert = UIAlertController(title: "アプリの外に出ます", message: "送ったあとは、このプロフィールの鍵では守られません。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "やめる", style: .cancel))
        alert.addAction(UIAlertAction(title: "送る", style: .default) { _ in send(shot, browser: browser) })
        front?.present(alert, animated: true)
    }

    private static func send(_ shot: WholeShot, browser: Browser) {
        let pictures = (0..<shot.parts).compactMap { browser.shots.vault.read(shot.name($0)) }, notices = browser.notices
        Task {
            guard [.authorized, .limited].contains(await PHPhotoLibrary.requestAuthorization(for: .addOnly)) else {
                return notices.send(.init(text: "写真への追加が許可されていません。iPhoneの設定で変えられます"))
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    for data in pictures { PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil) }
                }
                notices.send(.init(text: pictures.count > 1 ? "\(pictures.count)枚に分けて送りました" : "写真アプリに送りました"))
            } catch { notices.send(.init(text: "送れませんでした")) }
        }
    }
}

// MARK: - Kept pages: without their scripts and without a connection, so that they stay what they were

extension FullViewer: WKNavigationDelegate {
    static func reader(selectors: [String: [String]]) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // Its scripts would bring back what was left out, such as questions about cookies.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        // Parts taken away stay away here too.
        configuration.userContentController.addUserScript(WKUserScript(source: PageScript.hide(selectors), injectionTime: .atDocumentStart,
                                                                       forMainFrameOnly: false, in: .kami))
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700), configuration: configuration)
        view.isFindInteractionEnabled = true
        // The bars never lie over it.
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.accessibilityIdentifier = "kept-page"
        return view
    }

    private func open(_ page: KeptPage) {
        let leaf = Leaf(page)
        trail.append(leaf)
        fill(leaf)
        showLast()
    }

    /// Shows what is kept now. Again after it was replaced.
    private func fill(_ leaf: Leaf) {
        let page = leaf.page
        leaf.files?.willMove(toParent: nil)
        leaf.view.removeFromSuperview()
        leaf.files?.removeFromParent()
        leaf.files = nil
        leaf.file = nil
        let data = browser.kept.vault.read(page.page), type = page.form.flatMap { UTType(filenameExtension: $0) }
        if data == nil { browser.notices.send(.init(text: "このページのファイルが見つかりません")) }
        let isOpenedAsData = page.form == nil || type?.conforms(to: .pdf) == true || type?.conforms(to: .image) == true
        if !isOpenedAsData, let form = page.form {
            let name = page.title.replacingOccurrences(of: "/", with: " ").prefix(60)
            guard let file = browser.openCopy(data, name: name.lowercased().hasSuffix("." + form) ? String(name) : "\(name).\(form)") else { return }
            leaf.file = file
            guard Self.isReadByWebKit(form) else { return showByItself(leaf) }
        }
        let view = Self.reader(selectors: browser.rules.selectors)
        view.navigationDelegate = self
        view.uiDelegate = self
        if page.form == nil {
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            view.addGestureRecognizer(tap)
        }
        view.pageZoom = CGFloat(browser.settings.zoom) / 100
        leaf.view = view
        stage.pin(view)
        if let file = leaf.file {
            view.pageZoom = 1
            view.loadFileURL(file, allowingReadAccessTo: file)
            return
        }
        guard let data else { return }
        if page.form != nil {
            view.pageZoom = 1
            view.load(data, mimeType: type?.preferredMIMEType ?? "application/pdf", characterEncodingName: "", baseURL: page.url)
            return
        }
        Task {
            // Pages from before 0.3.0 lack pictures and still get them from the site.
            if page.missing != nil { await KeptSeal.close(view, archive: data, page: page.url) }
            view.load(data, mimeType: "application/x-webarchive", characterEncodingName: "utf-8", baseURL: page.url)
        }
    }

    /// WebKit turns these into pages: they are read, searched and zoomed like any other.
    /// Plain text is not among them: it guesses the letters wrongly.
    static func isReadByWebKit(_ form: String) -> Bool {
        ["doc", "docx", "xls", "xlsx", "ppt", "pptx", "rtf"].contains(form.lowercased())
    }

    private func showByItself(_ leaf: Leaf) {
        guard let file = leaf.file else { return }
        leaf.view.removeFromSuperview()
        let shower = FileShower(file)
        addChild(shower)
        leaf.files = shower
        leaf.view = shower.view
        stage.pin(shower.view)
        shower.didMove(toParent: self)
    }

    /// Something was kept, replaced or deleted.
    private func keptChanged() {
        for leaf in trail {
            guard let now = browser.kept.items.first(where: { $0.id == leaf.page.id }), now.at != leaf.page.at else { continue }
            leaf.page = now
            fill(leaf)
            if leaf === trail.last { showLast() }
        }
        markLinks()
    }

    private func showLast() {
        guard let last = trail.last else { return }
        for item in trail { item.view.isHidden = item.view !== last.view }
        tell(last.page.title, last.page.url, last.page.at, missing: last.page.missing ?? 0)
        if let web = last.web { follow(web.scrollView) } else {
            scrolling = nil
            setSlim(false)
        }
        markLinks()
    }

    // MARK: Parts that open and close, without the page's own scripts

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard let web = trail.last?.web, tap.view === web, web.bounds.width > 0 else { return }
        let at = tap.location(in: web)
        web.evaluateJavaScript(PageScript.folds + "\n__kamiFolds.tap(\(at.x / web.bounds.width), \(at.y / web.bounds.width))", in: nil, in: .kami) { _ in }
    }

    /// A note at the end of an article may lie in a part that is closed.
    private func reveal(_ place: String, in web: WKWebView) {
        guard let data = try? JSONEncoder().encode([place]), let words = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript(PageScript.folds + "\n__kamiFolds.reveal(\(words)[0])", in: nil, in: .kami) { _ in }
    }

    // MARK: Links that are kept too

    private func markLinks() {
        guard let leaf = trail.last, leaf.page.form == nil, let web = leaf.web else { return }
        let kept = browser.kept.items.flatMap { [KeptPage.plain($0.url)] + ($0.links ?? []) }
        web.evaluateJavaScript(PageScript.links + "\n" + PageScript.showLinks(kept: kept, chosen: Array(choice?.chosen ?? []), choosing: choice != nil), in: nil, in: .kami) { _ in }
    }

    private func links(on web: WKWebView, seen: Bool, _ then: @escaping ([KeptLink]) -> Void) {
        web.evaluateJavaScript(PageScript.links + "\n__kamiLinks.list(\(seen))", in: nil, in: .kami) { result in
            let found = (try? result.get()) as? [[String: String]] ?? []
            then(found.compactMap { entry in entry["url"].flatMap(URL.init(string:)).map { KeptLink(url: $0, title: entry["title"] ?? "") } })
        }
    }

    /// Where what is kept from the page on screen belongs.
    private var root: UUID? { trail.last.map { browser.kept.items.root(of: $0.page) } }

    private func pageMenu() -> [UIMenuElement] {
        guard let page = trail.last?.page, let root else { return [] }
        var items: [UIMenuElement] = []
        if page.form == nil {
            items.append(UIAction(title: "リンクを選んで保存", image: UIImage(systemName: "checklist")) { [weak self] _ in self?.beginChoosing() })
        }
        items.append(UIAction(title: "このページを保存し直す", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in self?.browser.keepAgain(page) })
        let inside = browser.kept.items.inside(root)
        if !inside.isEmpty {
            items.append(UIMenu(title: "中に保存した\(inside.count)件", image: UIImage(systemName: "link"), children: inside.map { kept in
                UIAction(title: kept.title.isEmpty ? Address.shown(kept.url) : kept.title) { [weak self] _ in self?.open(kept) }
            }))
        }
        return items
    }

    private func beginChoosing() {
        guard choice == nil, let web = trail.last?.web else { return }
        links(on: web, seen: false) { [weak self] all in
            guard let self, self.choice == nil, self.trail.last?.web === web else { return }
            let left = all.filter { self.browser.kept.items.leading(to: $0.url, from: nil) == nil }
            guard !left.isEmpty else {
                return browser.notices.send(.init(text: all.isEmpty ? "このページにリンクはありません" : "リンク先は全部保存してあります"))
            }
            let panel = ChoicePanel("")
            panel.fill([("やめる", { [weak self] in self?.endChoosing() }), ("画面の分", { [weak self] in self?.chooseSeen() }),
                        ("全部", { [weak self] in self?.chooseAll() }), ("保存", { [weak self] in self?.keepChosen() })])
            panel.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(panel)
            NSLayoutConstraint.activate([
                panel.leadingAnchor.constraint(equalTo: view.leadingAnchor), panel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                panel.bottomAnchor.constraint(equalTo: view.bottomAnchor), panel.topAnchor.constraint(equalTo: bottom.topAnchor, constant: -44),
            ])
            web.scrollView.contentInset.bottom = 44
            choice = (panel, left, [])
            setSlim(false)
            showChoice()
        }
    }

    private func showChoice() {
        guard let choice else { return }
        let count = choice.chosen.count
        choice.panel.words.text = count == 0 ? "保存したいリンクを押してください" : "\(count)件を選びました"
        choice.panel.buttons.last?.isEnabled = count > 0
        choice.panel.buttons[2].configuration?.title = count == choice.all.count ? "全部外す" : "全部"
        markLinks()
    }

    private func toggle(_ url: URL) {
        let address = KeptPage.plain(url)
        guard choice?.all.contains(where: { KeptPage.plain($0.url) == address }) == true else {
            return browser.notices.send(.init(text: "このリンクは保存してあるか、保存できないものです"))
        }
        if choice?.chosen.remove(address) == nil { choice?.chosen.insert(address) }
        showChoice()
    }

    private func chooseSeen() {
        guard let web = trail.last?.web else { return }
        links(on: web, seen: true) { [weak self] seen in
            guard let self, let choice = self.choice else { return }
            let all = Set(choice.all.map { KeptPage.plain($0.url) })
            self.choice?.chosen.formUnion(seen.map { KeptPage.plain($0.url) }.filter(all.contains))
            showChoice()
        }
    }

    private func chooseAll() {
        guard let now = choice else { return }
        choice?.chosen = now.chosen.count == now.all.count ? [] : Set(now.all.map { KeptPage.plain($0.url) })
        showChoice()
    }

    private func keepChosen() {
        guard let choice, let root else { return }
        let links = choice.all.filter { choice.chosen.contains(KeptPage.plain($0.url)) }
        guard links.count > 50 else {
            endChoosing()
            return browser.keepLinks(links, root)
        }
        let alert = UIAlertController(title: "\(links.count)件を保存しますか？", message: "1件ずつ順番に保存するので、時間と容量がかかります。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "戻る", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self] _ in
            self?.endChoosing()
            self?.browser.keepLinks(links, root)
        })
        present(alert, animated: true)
    }

    private func endChoosing() {
        choice?.panel.removeFromSuperview()
        choice = nil
        trail.last?.web?.scrollView.contentInset.bottom = 0
        markLinks()
    }

    private func linkMenu(for url: URL) -> [UIMenuElement] {
        guard let page = trail.last?.page, let root else { return [] }
        var items: [UIMenuElement] = []
        if let kept = browser.kept.items.leading(to: url, from: page) {
            items.append(UIAction(title: "保存したページを開く", image: UIImage(systemName: "archivebox")) { [weak self] _ in self?.open(kept) })
            items.append(UIAction(title: "保存し直す", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in self?.browser.keepAgain(kept) })
        } else {
            items.append(UIAction(title: "リンク先を保存", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
                guard let self, let web = self.trail.last?.web else { return }
                links(on: web, seen: false) { [weak self] all in
                    let link = all.first { KeptPage.plain($0.url) == KeptPage.plain(url) }
                    self?.browser.keepLinks([KeptLink(url: url, title: link?.title ?? "")], root)
                }
            })
        }
        items.append(UIAction(title: "今のサイトを開く", image: UIImage(systemName: "safari")) { [browser] _ in Self.leave(for: url, browser: browser) })
        items.append(UIAction(title: "URLをコピー", image: UIImage(systemName: "doc.on.doc")) { [browser] _ in
            UIPasteboard.general.url = url
            browser.notices.send(.init(text: "URLをコピーしました"))
        })
        if let kept = browser.kept.items.leading(to: url, from: page), kept.parent == root {
            items.append(UIMenu(options: .displayInline, children: [
                UIAction(title: "保存を消す", image: UIImage(systemName: "trash"), attributes: .destructive) { [browser] _ in browser.discard(kept: [kept]) },
            ]))
        }
        return items
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { markLinks() }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        guard response.isForMainFrame, !response.canShowMIMEType, let leaf = trail.first(where: { $0.view === webView }), leaf.file != nil else {
            return decisionHandler(.allow)
        }
        decisionHandler(.cancel)
        showByItself(leaf)
        showLast()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        // What WebKit makes of a spreadsheet has scripts of its own, for its sheets.
        preferences.allowsContentJavaScript = trail.contains { $0.view === webView && $0.file != nil }
        guard action.navigationType == .linkActivated, let url = action.request.url else { return decisionHandler(.allow, preferences) }
        // A place on the same page.
        if let place = url.fragment, KeptPage.plain(url) == webView.url.map(KeptPage.plain) {
            decisionHandler(.allow, preferences)
            return reveal(place, in: webView)
        }
        decisionHandler(.cancel, preferences)
        if choice != nil { return toggle(url) }
        if let kept = browser.kept.items.leading(to: url, from: trail.last?.page) {
            open(kept)
        } else if ["http", "https"].contains(url.scheme ?? "") { Self.leave(for: url, browser: browser) }
    }
}

extension FullViewer: UIGestureRecognizerDelegate {
    /// Beside the page's own: links and scrolling stay as they are.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { gesture is UITapGestureRecognizer }
}

extension FullViewer: WKUIDelegate {
    func webView(_ webView: WKWebView, contextMenuConfigurationForElement element: WKContextMenuElementInfo,
                 completionHandler: @escaping @MainActor (UIContextMenuConfiguration?) -> Void) {
        guard choice == nil else { return completionHandler(nil) }
        guard let url = element.linkURL, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            return completionHandler(UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { UIMenu(children: $0) })
        }
        completionHandler(UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(title: Address.shown(url), children: self?.linkMenu(for: url) ?? [])
        })
    }
}

/// One picture above the other, only those near the screen in memory. Two fingers make it larger.
final class LongPicture: UIScrollView, UIScrollViewDelegate {
    let holder = UIView()
    private var views: [UIImageView] = [], sizes: [CGSize] = []
    private let names: [String]
    private let vault: Vault
    private var width: CGFloat = 0

    init(names: [String], vault: Vault) {
        self.names = names
        self.vault = vault
        super.init(frame: .zero)
        sizes = names.map { name in
            guard let data = vault.read(name), let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = facts[kCGImagePropertyPixelWidth] as? Double, let height = facts[kCGImagePropertyPixelHeight] as? Double else { return .zero }
            return CGSize(width: width, height: height)
        }
        views = names.map { _ in UIImageView() }
        views.forEach(holder.addSubview)
        addSubview(holder)
        delegate = self
        maximumZoomScale = 4
        contentInsetAdjustmentBehavior = .never
        alwaysBounceVertical = true
        backgroundColor = Style.page
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if width != bounds.width, bounds.width > 0 {
            width = bounds.width
            zoomScale = 1
            var y: CGFloat = 0
            for (view, size) in zip(views, sizes) {
                let height = size.width > 0 ? size.height / size.width * width : 0
                view.frame = CGRect(x: 0, y: y, width: width, height: height)
                y += height
            }
            holder.frame = CGRect(x: 0, y: 0, width: width, height: y)
            contentSize = holder.frame.size
        }
        let near = CGRect(origin: contentOffset, size: bounds.size).insetBy(dx: 0, dy: -bounds.height)
        for (i, view) in views.enumerated() {
            let wanted = view.convert(view.bounds, to: self).intersects(near)
            if wanted, view.image == nil { view.image = vault.read(names[i]).flatMap(UIImage.init(data:)) }
            if !wanted { view.image = nil }
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { holder }
}
