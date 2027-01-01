import Combine
import SwiftUI
import UIKit

/// All tabs. Groups show as stacks; the group in use, and one that was pressed, lie open.
final class TabGridViewController: UIViewController, UIGestureRecognizerDelegate {
    private enum Key: Hashable { case stack(UUID), tab(UUID), open(UUID) }
    private struct Place { var key: Key; var frame: CGRect; var parent: UUID?; var order: Int }

    private let browser: Browser
    private let scroll = UIScrollView(), heading = UILabel()
    private var cards: [Key: TabCard] = [:]
    private var panels: [UUID: OpenGroupPanel] = [:]
    private var places: [Place] = []
    private var bag = Set<AnyCancellable>()
    /// A group opened by pressing it, and whether the group in use was folded.
    private var opened: UUID?
    private var foldedCurrent = false
    private var width: CGFloat = 0
    private var drag: Drag?

    private struct Drag {
        var place: Place
        var picture: UIView
        var grip: CGPoint
        var start: CGPoint
        var moved = false
        var result: DropAim.Result?
        var link: CADisplayLink?
    }

    private let onNew: () -> Void, onNewInGroup: () -> Void

    init(browser: Browser, onNew: @escaping () -> Void, onNewInGroup: @escaping () -> Void) {
        self.browser = browser
        self.onNew = onNew
        self.onNewInGroup = onNewInGroup
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Style.page
        heading.font = .systemFont(ofSize: 20, weight: .bold)
        heading.accessibilityIdentifier = "tab-count"
        let more = UIButton.symbol("clock.arrow.circlepath", label: "最近閉じたタブ") { [weak self] in self?.showClosed() }
        let done = UIButton(configuration: .filled(), primaryAction: UIAction(title: "完了") { [weak self] _ in self?.dismiss(animated: true) })
        done.configuration?.cornerStyle = .capsule
        // Held: closing many at once. Made anew each time, for the numbers in it.
        done.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self, weak done] give in give(self?.closing(from: done) ?? []) }])
        let row = UIStackView(arrangedSubviews: [heading, UIView(), more, done])
        row.spacing = 10
        row.alignment = .center
        for part in [row, scroll] as [UIView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        scroll.alwaysBounceVertical = true
        scroll.accessibilityIdentifier = "tab-grid"
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            row.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),
            row.heightAnchor.constraint(equalToConstant: 40),
            more.widthAnchor.constraint(equalToConstant: 44),
            scroll.topAnchor.constraint(equalTo: row.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        let new = UIButton.symbol("plus", label: "新しいタブ", size: 23) { [weak self] in self?.onNew() }
        new.menu = UIMenu(children: [
            UIAction(title: "今のグループに追加して検索", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in self?.onNewInGroup() },
            UIAction(title: "新しいタブで検索", image: UIImage(systemName: "plus")) { [weak self] _ in self?.onNew() },
        ])
        new.backgroundColor = Style.bar
        new.layer.cornerRadius = 28
        new.layer.shadowColor = UIColor.black.cgColor
        new.layer.shadowOpacity = 0.22
        new.layer.shadowRadius = 8
        new.layer.shadowOffset = CGSize(width: 0, height: 3)
        new.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(new)
        NSLayoutConstraint.activate([
            new.widthAnchor.constraint(equalToConstant: 56), new.heightAnchor.constraint(equalToConstant: 56),
            new.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            new.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -10),
        ])
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        hold.minimumPressDuration = 0.35
        hold.delegate = self
        scroll.addGestureRecognizer(hold)
        browser.$session.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in self?.rebuild(animated: true) }.store(in: &bag)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard width != view.bounds.width else { return }
        let first = width == 0
        width = view.bounds.width
        rebuild(animated: false)
        if first, let place = places.first(where: { $0.key == .tab(browser.session.currentID) || $0.key == .stack(browser.session.currentGroup.id) }) {
            scroll.layoutIfNeeded()
            let most = max(0, scroll.contentSize.height - scroll.bounds.height)
            scroll.contentOffset.y = min(most, max(0, place.frame.minY - scroll.bounds.height / 3))
        }
    }

    private func closing(from button: UIView?) -> [UIMenuElement] {
        func item(_ title: String, _ symbol: String, _ which: Browser.Many, _ run: @escaping (Int) -> Void) -> UIAction {
            let count = browser.tabs(toClose: which).count
            return UIAction(title: title, subtitle: count == 0 ? "消すタブはありません" : "\(count)枚を消す", image: UIImage(systemName: symbol),
                            attributes: count == 0 ? .disabled : .destructive) { _ in run(count) }
        }
        return [
            item("直近\(Browser.recentTabs)件を残して消す", "clock", .older) { [weak self] _ in self?.browser.close(.older) },
            item("今のグループ以外を消す", "square.stack", .others) { [weak self] _ in self?.browser.close(.others) },
            item("全部消す", "trash", .all) { [weak self, weak button] count in self?.askToCloseAll(count, from: button) },
        ]
    }

    private func askToCloseAll(_ count: Int, from button: UIView?) {
        let alert = UIAlertController(title: "\(count)枚のタブを全部消しますか？", message: "「最近閉じたタブ」から、まとめて戻せます。", preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "全部消す", style: .destructive) { [weak self] _ in self?.browser.close(.all) })
        alert.addAction(UIAlertAction(title: "やめる", style: .cancel))
        alert.popoverPresentationController?.sourceView = button ?? view
        present(alert, animated: true)
    }

    // MARK: Layout

    private func isOpen(_ group: TabGroup) -> Bool {
        guard group.tabs.count > 1 else { return false }
        return group.id == browser.session.currentGroup.id ? !foldedCurrent : group.id == opened
    }

    private func rebuild(animated: Bool) {
        guard width > 0, drag == nil else { return }
        let session = browser.session
        heading.text = "タブ \(session.allTabs.count)"
        let side: CGFloat = 16, gap: CGFloat = 16, line: CGFloat = 20
        let columns = max(2, Int((width - side) / 190))
        let cardWidth = floor((width - side * 2 - gap * CGFloat(columns - 1)) / CGFloat(columns))
        var y: CGFloat = 8, column = 0, order = 0
        var next: [Place] = [], seenCards = Set<Key>(), seenPanels = Set<UUID>()
        func x(_ column: Int) -> CGFloat { side + CGFloat(column) * (cardWidth + gap) }
        func endRow(_ height: CGFloat) { if column > 0 { y += height + line; column = 0 } }

        for group in session.groups {
            if isOpen(group) {
                endRow(TabCard.stackHeight)
                let rows = CGFloat((group.tabs.count + columns - 1) / columns)
                let height = OpenGroupPanel.head + rows * TabCard.height + (rows - 1) * line + OpenGroupPanel.foot
                let frame = CGRect(x: 0, y: y, width: width, height: height)
                next.append(Place(key: .open(group.id), frame: frame, parent: nil, order: order))
                seenPanels.insert(group.id)
                let panel = panels[group.id] ?? makePanel(group.id)
                panel.show(title: group.displayName)
                place(panel, frame, animated: animated && panel.placed)
                panel.placed = true
                for (i, tab) in group.tabs.enumerated() {
                    let frame = CGRect(x: x(i % columns), y: y + OpenGroupPanel.head + CGFloat(i / columns) * (TabCard.height + line),
                                       width: cardWidth, height: TabCard.height)
                    next.append(Place(key: .tab(tab.id), frame: frame, parent: group.id, order: i))
                    seenCards.insert(.tab(tab.id))
                    show(tab, as: .tab(tab.id), frame: frame, count: 1, current: tab.id == session.currentID, animated: animated)
                }
                y += height + line
            } else {
                let frame = CGRect(x: x(column), y: y, width: cardWidth, height: TabCard.stackHeight)
                next.append(Place(key: .stack(group.id), frame: frame, parent: nil, order: order))
                seenCards.insert(.stack(group.id))
                show(group.tabs[0], as: .stack(group.id), frame: frame, count: group.tabs.count,
                     current: group.id == session.currentGroup.id, animated: animated)
                column += 1
                if column == columns { endRow(TabCard.stackHeight) }
            }
            order += 1
        }
        endRow(TabCard.stackHeight)
        places = next
        for key in cards.keys where !seenCards.contains(key) { cards.removeValue(forKey: key)?.leave(animated: animated) }
        for id in panels.keys where !seenPanels.contains(id) { panels.removeValue(forKey: id)?.removeFromSuperview() }
        scroll.contentSize = CGSize(width: width, height: y + view.safeAreaInsets.bottom + 90)
    }

    private func place(_ item: UIView, _ frame: CGRect, animated: Bool) {
        guard animated, !UIAccessibility.isReduceMotionEnabled else { item.frame = frame; item.layoutIfNeeded(); return }
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            item.frame = frame
            item.layoutIfNeeded()
        }
    }

    private func makePanel(_ id: UUID) -> OpenGroupPanel {
        let panel = OpenGroupPanel()
        panel.onFold = { [weak self] in self?.fold(id) }
        panel.onSave = { [weak self] in self?.save(id) }
        panel.onClose = { [weak self] in self?.browser.close(group: id) }
        panels[id] = panel
        scroll.insertSubview(panel, at: 0)
        return panel
    }

    private func show(_ tab: Tab, as key: Key, frame: CGRect, count: Int, current: Bool, animated: Bool) {
        let known = cards[key]
        let card = known ?? TabCard()
        if known == nil {
            cards[key] = card
            scroll.addSubview(card)
            card.onPress = { [weak self] in self?.pressed(key) }
            card.onClose = { [weak self] in
                switch key {
                case .tab(let id): self?.browser.close(tab: id)
                case .stack(let id), .open(let id): self?.browser.close(group: id)
                }
            }
        }
        card.show(title: tab.displayTitle, picture: browser.pictures.image(Pictures.tab(tab.id)), count: count, current: current)
        place(card, frame, animated: animated && known != nil)
    }

    // MARK: Pressing

    private func pressed(_ key: Key) {
        switch key {
        case .tab(let id): choose(id)
        case .stack(let id):
            guard let group = browser.session.group(id) else { return }
            if group.tabs.count == 1 { return choose(group.tabs[0].id) }
            if id == browser.session.currentGroup.id { foldedCurrent = false } else { opened = id }
            rebuild(animated: true)
        case .open: break
        }
    }

    private func choose(_ id: UUID) {
        browser.select(id)
        dismiss(animated: true)
    }

    private func fold(_ id: UUID) {
        if id == browser.session.currentGroup.id { foldedCurrent = true }
        if opened == id { opened = nil }
        rebuild(animated: true)
        if let place = places.first(where: { $0.key == .stack(id) }) { scroll.scrollRectToVisible(place.frame, animated: true) }
    }

    private func save(_ id: UUID) {
        guard let group = browser.session.group(id) else { return }
        CentreDialog.show(GroupSaver(group: id, count: group.tabs.count, name: group.displayName), browser: browser)
    }

    private func showClosed() {
        let host = UIHostingController(rootView: NavigationStack { ClosedView() }.environmentObject(browser))
        host.sheetPresentationController?.prefersGrabberVisible = true
        present(host, animated: true)
    }

    // MARK: Holding: move without letting go to rearrange; let go at once for the menu

    @objc private func held(_ press: UILongPressGestureRecognizer) {
        switch press.state {
        case .began: lift(at: press.location(in: scroll))
        case .changed: carry(press)
        case .ended: drop(true)
        default: drop(false)
        }
    }

    private func lift(at point: CGPoint) {
        guard let place = places.last(where: { if case .open = $0.key { return false }; return $0.frame.contains(point) }),
              let card = cards[place.key], let picture = card.snapshotView(afterScreenUpdates: false) else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        isModalInPresentation = true
        picture.frame = scroll.convert(place.frame, to: view)
        view.addSubview(picture)
        card.alpha = 0.25
        UIView.animate(withDuration: 0.12) { picture.transform = CGAffineTransform(scaleX: 1.04, y: 1.04) }
        let start = scroll.convert(point, to: view)
        drag = Drag(place: place, picture: picture, grip: CGPoint(x: start.x - picture.center.x, y: start.y - picture.center.y), start: start)
    }

    private func carry(_ press: UILongPressGestureRecognizer) {
        guard drag != nil else { return }
        let point = press.location(in: view)
        if !drag!.moved {
            guard hypot(point.x - drag!.start.x, point.y - drag!.start.y) > 8 else { return }
            drag!.moved = true
            let link = CADisplayLink(target: self, selector: #selector(autoscroll))
            link.add(to: .main, forMode: .common)
            drag!.link = link
        }
        drag!.picture.center = CGPoint(x: point.x - drag!.grip.x, y: point.y - drag!.grip.y)
        aim()
    }

    @objc private func autoscroll() {
        guard let drag else { return }
        let y = drag.picture.center.y, area = scroll.frame
        var step: CGFloat = 0
        if y < area.minY + 70 { step = -8 } else if y > area.maxY - 90 { step = 8 }
        let most = max(0, scroll.contentSize.height - scroll.bounds.height)
        let next = min(most, max(0, scroll.contentOffset.y + step))
        guard step != 0, next != scroll.contentOffset.y else { return }
        scroll.contentOffset.y = next
        aim()
    }

    /// The card itself, without the edges of the stack above it.
    private func cardFrame(_ place: Place) -> CGRect? {
        switch place.key {
        case .open: return nil
        case .tab: return place.frame
        case .stack: return place.frame.inset(by: UIEdgeInsets(top: TabCard.edges, left: 0, bottom: 0, right: 0))
        }
    }

    private func aim() {
        guard var drag else { return }
        let size = drag.place.frame.size
        let centre = view.convert(drag.picture.center, to: scroll)
        var card = CGRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2, width: size.width, height: size.height)
        if case .stack = drag.place.key { card = card.inset(by: UIEdgeInsets(top: TabCard.edges, left: 0, bottom: 0, right: 0)) }
        let targets = places.map { place -> DropAim.Target in
            let spot: TabSession.Spot
            switch place.key {
            case .tab(let id): spot = .tab(id)
            case .stack(let id), .open(let id): spot = .group(id)
            }
            return DropAim.Target(spot: spot, frame: place.frame, card: cardFrame(place), parent: place.parent,
                                  order: place.order, isDragged: place.key == drag.place.key)
        }
        let result = DropAim.aim(card: card, draggedParent: drag.place.parent, draggedOrder: drag.place.order, targets: targets)
        if result != drag.result {
            if result?.side == .join { UISelectionFeedbackGenerator().selectionChanged() }
            clearMarks()
            if let result { mark(result) }
        }
        drag.result = result
        self.drag = drag
    }

    private func clearMarks() {
        cards.values.forEach { $0.mark(nil) }
        panels.values.forEach { $0.mark(nil) }
    }

    private func mark(_ result: DropAim.Result) {
        switch result.spot {
        case .tab(let id): cards[.tab(id)]?.mark(result.side)
        case .group(let id):
            cards[.stack(id)]?.mark(result.side)
            panels[id]?.mark(result.side)
        }
    }

    private func drop(_ done: Bool) {
        guard let drag else { return }
        self.drag = nil
        drag.link?.invalidate()
        isModalInPresentation = false
        clearMarks()
        UIView.animate(withDuration: 0.15, animations: { drag.picture.alpha = 0 }) { _ in drag.picture.removeFromSuperview() }
        cards[drag.place.key]?.alpha = 1
        guard done else { return }
        guard drag.moved else { return showMenu(for: drag.place) }
        guard let result = drag.result else { return }
        switch drag.place.key {
        case .tab(let id): browser.move(.tab(id), result.side, result.spot)
        case .stack(let id), .open(let id): browser.move(.group(id), result.side, result.spot)
        }
    }

    private func showMenu(for place: Place) {
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        func add(_ title: String, _ style: UIAlertAction.Style = .default, _ run: @escaping () -> Void) {
            sheet.addAction(UIAlertAction(title: title, style: style) { _ in run() })
        }
        switch place.key {
        case .tab(let id):
            add("このタブを見る") { [weak self] in self?.choose(id) }
            add("グループから外す") { [weak self] in self?.browser.detach(id) }
            add("タブを閉じる", .destructive) { [weak self] in self?.browser.close(tab: id) }
        case .stack(let id), .open(let id):
            let many = (browser.session.group(id)?.tabs.count ?? 0) > 1
            add("フォルダに保存") { [weak self] in self?.save(id) }
            if many { add("グループの名前を変える") { [weak self] in self?.rename(id) } }
            add(many ? "グループを閉じる" : "タブを閉じる", .destructive) { [weak self] in self?.browser.close(group: id) }
        }
        add("やめる", .cancel) {}
        sheet.popoverPresentationController?.sourceView = cards[place.key]
        present(sheet, animated: true)
    }

    private func rename(_ id: UUID) {
        let alert = UIAlertController(title: "グループの名前", message: nil, preferredStyle: .alert)
        alert.addTextField { [weak self] in $0.text = self?.browser.session.group(id)?.displayName; $0.clearButtonMode = .always }
        alert.addAction(UIAlertAction(title: "やめる", style: .cancel))
        alert.addAction(UIAlertAction(title: "変更", style: .default) { [weak self, weak alert] _ in
            self?.browser.rename(group: id, to: alert?.textFields?.first?.text ?? "")
        })
        present(alert, animated: true)
    }
}

/// One tab, or a stack standing for a group.
final class TabCard: UIView {
    static let height: CGFloat = 156
    /// Room above the card for the edges of the cards behind it.
    static let edges: CGFloat = 12
    static let stackHeight = height + edges

    var onPress = {}, onClose = {}
    private let back1 = UIView(), back2 = UIView(), body = UIView(), picture = UIImageView(), pictureBox = UIView()
    private let letter = UILabel(), title = UILabel(), badge = UILabel(), marker = UIView()
    private let face = UIButton(type: .custom)
    private lazy var close = UIButton.symbol("xmark", label: "閉じる", size: 11) { [weak self] in self?.onClose() }
    private var current = false, joining = false, side: TabSession.Side?

    override init(frame: CGRect) {
        super.init(frame: frame)
        for card in [back2, back1, body] {
            card.backgroundColor = UIColor(named: "Card")
            card.layer.cornerRadius = 12
            card.layer.cornerCurve = .continuous
            card.isUserInteractionEnabled = false
            addSubview(card)
        }
        // Darker than the card, so that the stack shows.
        back1.backgroundColor = .systemGray5
        back2.backgroundColor = .systemGray4
        pictureBox.clipsToBounds = true
        pictureBox.backgroundColor = Style.bar
        pictureBox.layer.cornerRadius = 12
        pictureBox.layer.cornerCurve = .continuous
        pictureBox.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        letter.font = .systemFont(ofSize: 34, weight: .bold)
        letter.textColor = .secondaryLabel
        letter.textAlignment = .center
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.numberOfLines = 2
        badge.font = .systemFont(ofSize: 12, weight: .bold)
        badge.textAlignment = .center
        badge.textColor = Style.page
        badge.backgroundColor = Style.ink
        badge.layer.cornerRadius = 11
        badge.clipsToBounds = true
        marker.backgroundColor = Style.accent
        marker.layer.cornerRadius = 2.5
        marker.isHidden = true
        body.addSubview(pictureBox)
        pictureBox.addSubview(letter)
        pictureBox.addSubview(picture)
        body.addSubview(title)
        body.addSubview(badge)
        face.addAction(UIAction { [weak self] _ in self?.onPress() }, for: .touchUpInside)
        addSubview(face)
        close.tintColor = .white
        let disc = UIView()
        disc.backgroundColor = UIColor(white: 0.09, alpha: 0.8)
        disc.layer.cornerRadius = 12
        disc.isUserInteractionEnabled = false
        disc.frame = CGRect(x: 10, y: 10, width: 24, height: 24)
        close.insertSubview(disc, at: 0)
        close.contentEdgeInsetsCompat()
        addSubview(close)
        addSubview(marker)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (card: TabCard, _) in card.colour() }
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(title text: String, picture image: UIImage?, count: Int, current: Bool) {
        title.text = text
        letter.text = String(text.prefix(1))
        picture.image = image
        badge.text = "\(count)"
        badge.isHidden = count < 2
        back1.isHidden = count < 2
        back2.isHidden = count < 2
        self.current = current
        face.accessibilityLabel = count > 1 ? "\(text)、\(count)個のグループ" : text
        face.accessibilityIdentifier = count > 1 ? "stack" : "tab"
        face.accessibilityTraits = current ? [.button, .selected] : .button
        colour()
        setNeedsLayout()
    }

    func mark(_ side: TabSession.Side?) {
        self.side = side
        joining = side == .join
        marker.isHidden = side == nil || side == .join
        colour()
        setNeedsLayout()
    }

    private func colour() {
        let line = Style.line.resolvedColor(with: traitCollection).cgColor
        for card in [back1, back2] { card.layer.borderWidth = 1; card.layer.borderColor = line }
        let strong = current || joining
        body.layer.borderWidth = joining ? 4 : current ? 3 : 0.5
        body.layer.borderColor = strong ? Style.accent.resolvedColor(with: traitCollection).cgColor : line
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let top = max(0, bounds.height - Self.height), width = bounds.width
        body.frame = CGRect(x: 0, y: top, width: width, height: Self.height)
        back1.frame = CGRect(x: 8, y: top - 6, width: width - 16, height: 40)
        back2.frame = CGRect(x: 16, y: top - 12, width: width - 32, height: 40)
        pictureBox.frame = CGRect(x: 0, y: 0, width: width, height: 98)
        letter.frame = pictureBox.bounds
        // The top of the page, at the card's width.
        if let size = picture.image?.size, size.width > 0 {
            picture.frame = CGRect(x: 0, y: 0, width: width, height: width * size.height / size.width)
        }
        let wanted = title.sizeThatFits(CGSize(width: width - 20, height: 100)).height
        title.frame = CGRect(x: 10, y: 106, width: width - 20, height: min(wanted, Self.height - 112))
        let wide = max(22, badge.sizeThatFits(.zero).width + 14)
        badge.frame = CGRect(x: 8, y: 8, width: wide, height: 22)
        face.frame = bounds
        close.frame = CGRect(x: width - 44, y: top, width: 44, height: 44)
        marker.frame = CGRect(x: side == .before ? -10.5 : width + 5.5, y: top, width: 5, height: Self.height)
    }

    func leave(animated: Bool) {
        guard animated else { return removeFromSuperview() }
        UIView.animate(withDuration: 0.18, animations: {
            self.alpha = 0
            self.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        }) { _ in self.removeFromSuperview() }
    }
}

private extension UIButton {
    /// The symbol stays above the disc drawn behind it.
    func contentEdgeInsetsCompat() { if let imageView { bringSubviewToFront(imageView) } }
}

/// The ground of an open group: its name, saving, closing, and a wide button to fold it.
final class OpenGroupPanel: UIView {
    static let head: CGFloat = 58, foot: CGFloat = 70

    var onFold = {}, onSave = {}, onClose = {}
    var placed = false
    private let name = UIButton(type: .system), line = UIView()
    private let foldButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Style.bar
        var plain = UIButton.Configuration.plain()
        plain.imagePlacement = .trailing
        plain.imagePadding = 6
        plain.titleLineBreakMode = .byTruncatingTail
        plain.contentInsets = .init(top: 0, leading: 0, bottom: 0, trailing: 4)
        plain.image = UIImage(systemName: "chevron.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold))
        plain.baseForegroundColor = Style.ink
        name.configuration = plain
        name.contentHorizontalAlignment = .leading
        name.accessibilityHint = "押すと束に戻します"
        name.addAction(UIAction { [weak self] _ in self?.onFold() }, for: .touchUpInside)
        let save = UIButton.symbol("folder.badge.plus", label: "グループをフォルダに保存") { [weak self] in self?.onSave() }
        let close = UIButton.symbol("xmark", label: "グループを閉じる", size: 16) { [weak self] in self?.onClose() }
        let row = UIStackView(arrangedSubviews: [name, save, close])
        var fold = UIButton.Configuration.gray()
        fold.title = "たたむ"
        fold.image = plain.image
        fold.imagePadding = 6
        fold.cornerStyle = .capsule
        fold.baseForegroundColor = Style.ink
        fold.baseBackgroundColor = UIColor(named: "Card")
        foldButton.configuration = fold
        foldButton.accessibilityIdentifier = "たたむ"
        foldButton.addAction(UIAction { [weak self] _ in self?.onFold() }, for: .touchUpInside)
        line.backgroundColor = Style.accent
        line.isHidden = true
        for part in [row, foldButton, line] as [UIView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            addSubview(part)
        }
        lineTop = line.topAnchor.constraint(equalTo: topAnchor)
        lineBottom = line.bottomAnchor.constraint(equalTo: bottomAnchor)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 7), row.heightAnchor.constraint(equalToConstant: 44),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            save.widthAnchor.constraint(equalToConstant: 48), close.widthAnchor.constraint(equalToConstant: 48),
            foldButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12), foldButton.heightAnchor.constraint(equalToConstant: 44),
            foldButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), foldButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            line.leadingAnchor.constraint(equalTo: leadingAnchor), line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 5),
        ])
    }

    private var lineTop: NSLayoutConstraint!, lineBottom: NSLayoutConstraint!

    required init?(coder: NSCoder) { fatalError() }

    func show(title: String) {
        var text = AttributedString(title)
        text.font = .systemFont(ofSize: 16, weight: .semibold)
        name.configuration?.attributedTitle = text
    }

    func mark(_ side: TabSession.Side?) {
        line.isHidden = side == nil
        lineTop.isActive = false
        lineBottom.isActive = false
        (side == .after ? lineBottom : lineTop).isActive = true
    }
}
