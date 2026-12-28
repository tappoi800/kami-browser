import UIKit

/// The page on screen: block, address, bookmark, share, page menu.
final class TopBar: UIView {
    static let height: CGFloat = 50
    static let slimHeight: CGFloat = 20

    var onShield = {}, onAddress = {}, onBookmark = {}, onShare = {}, onMenu = {}, onStopped = {}

    private let field = UIView()
    private lazy var shield = UIButton.symbol("shield", label: "移動ブロック", size: 17) { [weak self] in self?.onShield() }
    private lazy var bookmark = UIButton.symbol("bookmark", label: "ブックマークに追加", size: 17) { [weak self] in self?.onBookmark() }
    private lazy var share = UIButton.symbol("square.and.arrow.up", label: "共有", size: 17) { [weak self] in self?.onShare() }
    private lazy var menu = UIButton.symbol("ellipsis", label: "このページの操作") { [weak self] in self?.onMenu() }
    private let address = UIButton(type: .system)
    private let small = UILabel()
    private let count = UILabel()
    private let progress = UIView()
    private var progressWidth: NSLayoutConstraint!
    private(set) var isSlim = false
    var anchorForShare: UIView { share }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Style.bar
        clipsToBounds = true
        field.backgroundColor = Style.page
        field.layer.cornerRadius = 19

        address.titleLabel?.font = .systemFont(ofSize: 15)
        address.titleLabel?.lineBreakMode = .byTruncatingTail
        address.tintColor = Style.ink
        address.accessibilityIdentifier = "address"
        address.addAction(UIAction { [weak self] _ in self?.onAddress() }, for: .touchUpInside)
        shield.accessibilityHint = "長押しで、止めたものを見る"
        shield.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(held)))

        count.font = .systemFont(ofSize: 10, weight: .bold)
        count.textColor = Style.page
        count.backgroundColor = Style.ink
        count.textAlignment = .center
        count.layer.cornerRadius = 7.5
        count.clipsToBounds = true
        count.isUserInteractionEnabled = false

        small.font = .systemFont(ofSize: 12)
        small.textColor = .secondaryLabel
        small.textAlignment = .center
        small.alpha = 0
        progress.backgroundColor = Style.accent

        let row = UIStackView(arrangedSubviews: [shield, address, bookmark, share])
        field.pin(row)
        for view in [field, menu, small, progress] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        count.translatesAutoresizingMaskIntoConstraints = false
        field.addSubview(count)
        progressWidth = progress.widthAnchor.constraint(equalToConstant: 0)
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)
        address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Laid out from the safe area's top, so nothing moves while the bar shrinks around it.
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 6),
            field.heightAnchor.constraint(equalToConstant: 38),
            field.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 8),
            menu.leadingAnchor.constraint(equalTo: field.trailingAnchor),
            menu.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -2),
            menu.centerYAnchor.constraint(equalTo: field.centerYAnchor),
            menu.widthAnchor.constraint(equalToConstant: 44), menu.heightAnchor.constraint(equalToConstant: 44),
            shield.widthAnchor.constraint(equalToConstant: 42),
            bookmark.widthAnchor.constraint(equalToConstant: 40),
            share.widthAnchor.constraint(equalToConstant: 42),
            small.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            small.heightAnchor.constraint(equalToConstant: Self.slimHeight - 3),
            small.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 40),
            small.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -40),
            count.topAnchor.constraint(equalTo: field.topAnchor, constant: 2),
            count.centerXAnchor.constraint(equalTo: shield.centerXAnchor, constant: 11),
            count.heightAnchor.constraint(equalToConstant: 15),
            count.widthAnchor.constraint(greaterThanOrEqualToConstant: 15),
            progress.leadingAnchor.constraint(equalTo: leadingAnchor),
            progress.bottomAnchor.constraint(equalTo: bottomAnchor),
            progress.heightAnchor.constraint(equalToConstant: 2),
            progressWidth,
        ])
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Pressing the slim bar brings the bars back.
    var onExpand = {}
    @objc private func tapped() { if isSlim { onExpand() } }
    @objc private func held(_ press: UILongPressGestureRecognizer) { if press.state == .began { onStopped() } }

    func setSlim(_ slim: Bool) {
        isSlim = slim
        field.alpha = slim ? 0 : 1
        menu.alpha = slim ? 0 : 1
        small.alpha = slim ? 1 : 0
    }

    func show(address text: String, isEmpty: Bool, strong: Bool, stopped: Int, bookmarked: Bool, progress part: Double?) {
        UIView.performWithoutAnimation {
            address.setTitle(text, for: .normal)
            address.layoutIfNeeded()
        }
        address.tintColor = isEmpty ? .secondaryLabel : Style.ink
        small.text = text
        shield.setImage(UIImage(systemName: strong ? "shield.fill" : "shield",
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)), for: .normal)
        shield.tintColor = strong ? Style.accent : Style.ink
        shield.accessibilityValue = strong ? "強い" : "普段"
        count.isHidden = stopped == 0
        count.text = stopped > 99 ? "99+" : "\(stopped)"
        bookmark.setImage(UIImage(systemName: bookmarked ? "bookmark.fill" : "bookmark",
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)), for: .normal)
        bookmark.tintColor = bookmarked ? Style.accent : Style.ink
        for button in [bookmark, share, shield, menu] { button.isEnabled = !isEmpty }
        progress.isHidden = part == nil
        progressWidth.constant = bounds.width * CGFloat(part ?? 0)
    }
}

/// The browser: back, menu, tabs, bookmarks, new tab.
final class BottomBar: UIView {
    /// The buttons reach down into the room that iOS keeps free for its own stroke.
    static func height(over safe: CGFloat) -> CGFloat { max(50, safe + 37) }

    var onBack = {}, onMenu = {}, onTabs = {}, onBookmarks = {}, onNew = {}, onNewInGroup = {}
    /// The profiles, for a long press on the tab button.
    var profiles: () -> [UIMenuElement] = { [] }

    lazy var back = UIButton.symbol("chevron.left", label: "戻る", size: 21) { [weak self] in self?.onBack() }
    private lazy var menu = UIButton.symbol("line.3.horizontal", label: "メニュー", size: 20) { [weak self] in self?.onMenu() }
    private let progress = UIProgressView(progressViewStyle: .bar)
    private let tabs = UIButton(type: .system)
    private let number = UILabel()
    private lazy var bookmarks = UIButton.symbol("book", label: "ブックマーク一覧", size: 19) { [weak self] in self?.onBookmarks() }
    private lazy var new = UIButton.symbol("plus", label: "新しいタブで検索", size: 22) { [weak self] in self?.onNew() }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Style.bar
        number.font = .monospacedDigitSystemFont(ofSize: 13, weight: .bold)
        number.textAlignment = .center
        number.layer.borderWidth = 2
        number.layer.cornerRadius = 7
        number.isUserInteractionEnabled = false
        number.translatesAutoresizingMaskIntoConstraints = false
        tabs.addSubview(number)
        tabs.accessibilityLabel = "タブ一覧"
        tabs.accessibilityIdentifier = "タブ一覧"
        tabs.addAction(UIAction { [weak self] _ in self?.onTabs() }, for: .touchUpInside)
        tabs.menu = UIMenu(title: "プロフィール", children: [UIDeferredMenuElement.uncached { [weak self] show in show(self?.profiles() ?? []) }])
        new.menu = UIMenu(children: [
            UIAction(title: "今のグループに追加して検索", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in self?.onNewInGroup() },
            UIAction(title: "新しいタブで検索", image: UIImage(systemName: "plus")) { [weak self] _ in self?.onNew() },
        ])
        let row = UIStackView(arrangedSubviews: [back, menu, tabs, bookmarks, new])
        row.distribution = .fillEqually
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        let line = UIView()
        line.backgroundColor = Style.line
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.heightAnchor.constraint(equalToConstant: 50),
            row.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -6),
            number.centerXAnchor.constraint(equalTo: tabs.centerXAnchor),
            number.centerYAnchor.constraint(equalTo: tabs.centerYAnchor),
            number.heightAnchor.constraint(equalToConstant: 26),
            number.widthAnchor.constraint(greaterThanOrEqualToConstant: 28),
            line.topAnchor.constraint(equalTo: topAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor), line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 0.5),
        ])
        progress.isHidden = true
        progress.accessibilityLabel = "裏の保存"
        progress.translatesAutoresizingMaskIntoConstraints = false
        addSubview(progress)
        NSLayoutConstraint.activate([
            progress.topAnchor.constraint(equalTo: topAnchor),
            progress.leadingAnchor.constraint(equalTo: leadingAnchor), progress.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        colour()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (bar: BottomBar, _) in bar.colour() }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func colour() { number.layer.borderColor = Style.ink.resolvedColor(with: traitCollection).cgColor }

    /// A thin line along the top edge while something is saved in the background.
    func show(work part: Double?) {
        progress.isHidden = part == nil
        progress.setProgress(Float(part ?? 0), animated: part != nil)
    }

    func show(tabs count: Int, canGoBack: Bool) {
        number.text = count > 99 ? " 99+ " : "\(count)"
        tabs.accessibilityValue = "\(count)"
        back.isEnabled = canGoBack
    }
}
