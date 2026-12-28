import UIKit
import UIKit.UIGestureRecognizerSubclass
import WebKit

/// Reports that a finger came down, and leaves the touch to everything else.
private final class TouchDown: UIGestureRecognizer {
    var run = {}
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        run()
        state = .failed
    }
}

/// One page, or two: above each other, and side by side when the iPhone lies on its side.
final class Stage: UIView, UIGestureRecognizerDelegate {
    private final class Pane: UIView {
        let frameLine = UIView()
        weak var page: WKWebView?

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            frameLine.isUserInteractionEnabled = false
            frameLine.layer.borderWidth = 2
            addSubview(frameLine)
        }

        required init?(coder: NSCoder) { fatalError() }

        func show(_ view: WKWebView?) {
            guard page !== view || view?.superview !== self else { return }
            if page?.superview === self { page?.removeFromSuperview() }
            page = view
            if let view {
                view.translatesAutoresizingMaskIntoConstraints = true
                view.autoresizingMask = []
                view.frame = bounds
                insertSubview(view, at: 0)
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if let page, page.superview === self, page.frame != bounds { page.frame = bounds }
            frameLine.frame = bounds
        }
    }

    private let panes = [Pane(), Pane()]
    private let grip = UIView(), bead = UIView()
    /// Where the line between the pages stands on the screen. Nothing: in the middle.
    private var line: CGFloat?
    private var wasWide = false
    private var isSplit = false
    private var active = 0
    /// Lie over the side in use.
    var overlays: [UIView] = [] { didSet { overlays.forEach { insertSubview($0, belowSubview: grip) } } }

    var onFocus: (Int) -> Void = { _ in }
    /// The grip was moved to an end: only this side stays.
    var onEnd: (Int) -> Void = { _ in }
    var onSwap = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        for (i, pane) in panes.enumerated() {
            addSubview(pane)
            let touch = TouchDown()
            touch.run = { [weak self] in if self?.isSplit == true { self?.onFocus(i) } }
            touch.cancelsTouchesInView = false
            touch.delaysTouchesEnded = false
            touch.delegate = self
            pane.addGestureRecognizer(touch)
        }
        grip.backgroundColor = Style.bar
        grip.isAccessibilityElement = true
        grip.accessibilityLabel = "2画面の境目"
        grip.accessibilityIdentifier = "split-grip"
        grip.accessibilityHint = "動かすと大きさが変わります。端まで動かすと1画面に戻ります。"
        bead.backgroundColor = .tertiaryLabel
        bead.layer.cornerRadius = 2.5
        bead.isUserInteractionEnabled = false
        grip.addSubview(bead)
        addSubview(grip)
        grip.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(moved)))
        let twice = UITapGestureRecognizer(target: self, action: #selector(halves))
        twice.numberOfTapsRequired = 2
        grip.addGestureRecognizer(twice)
        grip.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(held)))
    }

    required init?(coder: NSCoder) { fatalError() }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    func show(_ pages: [WKWebView?], active: Int) {
        if pages.count == 1 { line = nil }
        isSplit = pages.count > 1
        self.active = active
        // A web view may change sides: take away first.
        for (i, pane) in panes.enumerated() where pane.page != nil && pane.page !== pages[safe: i].flatMap({ $0 }) { pane.show(nil) }
        for (i, pane) in panes.enumerated() { pane.show(pages[safe: i].flatMap { $0 }) }
        setNeedsLayout()
        layoutIfNeeded()
    }

    private var isWide: Bool { bounds.width > bounds.height }
    private var length: CGFloat { isWide ? bounds.width : bounds.height }
    /// Where this view begins on the screen, along the way it is split.
    private var start: CGFloat { isWide ? frame.minX : frame.minY }
    private static let gripSize: CGFloat = 16

    override func layoutSubviews() {
        super.layoutSubviews()
        grip.isHidden = !isSplit
        panes[1].isHidden = !isSplit
        if isSplit {
            let room = max(0, length - Self.gripSize)
            if wasWide != isWide { wasWide = isWide; line = nil }
            // Measured on the screen, not in here: the line stays where it is when the bars come and go.
            if line == nil, room > 0 { line = start + room / 2 }
            let first = min(room, max(0, (line ?? 0) - start)).rounded()
            func part(_ at: CGFloat, _ size: CGFloat) -> CGRect {
                isWide ? CGRect(x: at, y: 0, width: size, height: bounds.height) : CGRect(x: 0, y: at, width: bounds.width, height: size)
            }
            panes[0].frame = part(0, first)
            grip.frame = part(first, Self.gripSize)
            panes[1].frame = part(first + Self.gripSize, room - first)
            bead.frame = isWide ? CGRect(x: 5.5, y: bounds.midY - 22, width: 5, height: 44) : CGRect(x: bounds.midX - 22, y: 5.5, width: 44, height: 5)
        } else {
            panes[0].frame = bounds
        }
        for (i, pane) in panes.enumerated() {
            pane.frameLine.isHidden = !isSplit || i != active
            pane.frameLine.layer.borderColor = Style.accent.resolvedColor(with: traitCollection).cgColor
        }
        for view in overlays { view.frame = panes[active].frame }
    }

    /// The grip is thin: a finger beside it counts too.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if isSplit, grip.frame.insetBy(dx: isWide ? -10 : 0, dy: isWide ? 0 : -10).contains(point) { return grip }
        return super.hitTest(point, with: event)
    }

    @objc private func moved(_ pan: UIPanGestureRecognizer) {
        let at = pan.location(in: self)
        let share = min(1, max(0, (isWide ? at.x : at.y) / max(1, length)))
        line = start + share * max(0, length - Self.gripSize)
        setNeedsLayout()
        guard pan.state == .ended || pan.state == .cancelled else { return }
        if share < 0.13 { onEnd(1) } else if share > 0.87 { onEnd(0) } else { line = start + min(0.8, max(0.2, share)) * max(0, length - Self.gripSize) }
    }

    @objc private func halves() {
        line = nil
        setNeedsLayout()
        UIView.animate(withDuration: 0.2) { self.layoutIfNeeded() }
    }

    @objc private func held(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onSwap()
    }
}
