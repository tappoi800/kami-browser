import ImageIO
import Photos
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
    private var topHeight: NSLayoutConstraint!, bottomEdge: NSLayoutConstraint!, bottomHeight: NSLayoutConstraint!
    private var scrolling: NSKeyValueObservation?
    private var lastY: CGFloat = 0
    private var quietUntil = Date.distantPast
    private var slim = false
    /// The kept pages gone through by links, the one on screen last.
    private var trail: [(page: KeptPage, view: WKWebView)] = []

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
            row.topAnchor.constraint(equalTo: bottom.topAnchor), row.heightAnchor.constraint(equalToConstant: 50),
            row.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -6),
        ])
        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeBack))
        edge.edges = .left
        view.addGestureRecognizer(edge)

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
                self?.trail.last?.view.findInteraction?.presentFindNavigator(showingReplace: false)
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
        guard trail.count > 1 else { return dismiss(animated: true) }
        trail.removeLast().view.removeFromSuperview()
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
        guard slim != value else { return }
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
        let view = Self.reader(selectors: browser.rules.selectors)
        view.navigationDelegate = self
        view.pageZoom = CGFloat(browser.settings.zoom) / 100
        trail.append((page, view))
        stage.pin(view)
        showLast()
        guard let data = browser.kept.vault.read(page.page) else { return browser.notices.send(.init(text: "このページのファイルが見つかりません")) }
        Task {
            // Pages from before 0.3.0 lack pictures and still get them from the site.
            if page.missing != nil { await KeptSeal.close(view, archive: data, page: page.url) }
            view.load(data, mimeType: "application/x-webarchive", characterEncodingName: "utf-8", baseURL: page.url)
        }
    }

    private func showLast() {
        guard let last = trail.last else { return }
        for item in trail { item.view.isHidden = item.view !== last.view }
        tell(last.page.title, last.page.url, last.page.at, missing: last.page.missing ?? 0)
        follow(last.view.scrollView)
    }

    private static func plain(_ url: URL) -> String { url.absoluteString.components(separatedBy: "#")[0] }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.allowsContentJavaScript = false
        guard action.navigationType == .linkActivated, let url = action.request.url else { return decisionHandler(.allow, preferences) }
        // A place on the same page.
        if url.fragment != nil, Self.plain(url) == webView.url.map(Self.plain) { return decisionHandler(.allow, preferences) }
        decisionHandler(.cancel, preferences)
        let all = browser.kept.items.filter { Self.plain($0.url) == Self.plain(url) }, set = trail.last?.page.set
        if let kept = all.first(where: { $0.set != nil && $0.set == set }) ?? all.first {
            open(kept)
        } else if ["http", "https"].contains(url.scheme ?? "") { Self.leave(for: url, browser: browser) }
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
