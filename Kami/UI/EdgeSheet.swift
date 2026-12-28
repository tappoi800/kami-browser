import UIKit

/// A sheet that reaches from edge to edge at any height. Since iOS 26 the system's own sheets float with a gap on
/// both sides unless they are fully up, and there is no setting against it.
/// Pulled up it takes the whole height, pulled down it closes.
final class EdgeSheet: UIPresentationController, UIGestureRecognizerDelegate {
    /// How high it stands at first.
    private let height: (CGFloat) -> CGFloat
    private let shade = UIView(), grabber = UIView()
    private var isUp = false
    private var pulled: CGFloat = 0
    private weak var inner: UIScrollView?
    private var moves = false
    private var last: CGFloat = 0

    init(_ screen: UIViewController, over presenting: UIViewController?, height: @escaping (CGFloat) -> CGFloat) {
        self.height = height
        super.init(presentedViewController: screen, presenting: presenting)
    }

    /// Keeps the sheet's maker alive: UIKit does not.
    final class Maker: NSObject, UIViewControllerTransitioningDelegate {
        let height: (CGFloat) -> CGFloat
        init(height: @escaping (CGFloat) -> CGFloat) { self.height = height }

        func presentationController(forPresented presented: UIViewController, presenting: UIViewController?, source: UIViewController) -> UIPresentationController? {
            EdgeSheet(presented, over: presenting, height: height)
        }
    }

    private var full: CGFloat {
        guard let containerView else { return 0 }
        return containerView.bounds.height - containerView.safeAreaInsets.top - 8
    }

    override var frameOfPresentedViewInContainerView: CGRect {
        guard let containerView else { return .zero }
        let bounds = containerView.bounds, tall = isUp ? full : min(full, height(bounds.height))
        return CGRect(x: 0, y: bounds.height - tall + pulled, width: bounds.width, height: max(0, tall - min(0, pulled)))
    }

    override func containerViewWillLayoutSubviews() {
        super.containerViewWillLayoutSubviews()
        shade.frame = containerView?.bounds ?? .zero
        place()
    }

    private func place() {
        let frame = frameOfPresentedViewInContainerView
        presentedView?.frame = frame
        grabber.frame = CGRect(x: frame.midX - 18, y: frame.minY + 6, width: 36, height: 5)
    }

    override func presentationTransitionWillBegin() {
        guard let containerView, let presentedView else { return }
        shade.backgroundColor = UIColor.black.withAlphaComponent(0.38)
        shade.alpha = 0
        shade.isAccessibilityElement = true
        shade.accessibilityLabel = "閉じる"
        shade.accessibilityTraits = .button
        shade.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(close)))
        containerView.insertSubview(shade, at: 0)
        presentedView.layer.cornerRadius = 20
        presentedView.layer.cornerCurve = .continuous
        presentedView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        presentedView.clipsToBounds = true
        grabber.backgroundColor = .tertiaryLabel
        grabber.layer.cornerRadius = 2.5
        grabber.isUserInteractionEnabled = false
        grabber.alpha = 0
        grabber.layer.zPosition = 1
        containerView.addSubview(grabber)
        presentedViewController.additionalSafeAreaInsets.top = 10
        let pan = UIPanGestureRecognizer(target: self, action: #selector(moved))
        pan.delegate = self
        presentedView.addGestureRecognizer(pan)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboard), name: UIResponder.keyboardWillShowNotification, object: nil)
        presentedViewController.transitionCoordinator?.animate { _ in self.shade.alpha = 1 }
    }

    override func presentationTransitionDidEnd(_ completed: Bool) { UIView.animate(withDuration: 0.12) { self.grabber.alpha = 1 } }

    override func dismissalTransitionWillBegin() {
        grabber.alpha = 0
        presentedViewController.transitionCoordinator?.animate { _ in self.shade.alpha = 0 }
    }

    @objc private func close() { presentedViewController.dismiss(animated: true) }

    /// Fields must not lie under the keyboard.
    @objc private func keyboard() { if presentedViewController.presentedViewController == nil { settle(up: true) } }

    private func settle(up: Bool) {
        isUp = up
        pulled = 0
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.28, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.place()
            self.presentedView?.layoutIfNeeded()
        }
    }

    // MARK: Pulling. The list inside scrolls too: the sheet moves only where the list cannot.

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { other.view is UIScrollView }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        inner = nil
        while let now = view, now !== presentedView {
            // Switches and sliders move sideways under the finger.
            if now is UISlider { return false }
            if let scroll = now as? UIScrollView, scroll.isScrollEnabled, scroll.contentSize.height > 0 { inner = scroll; break }
            view = now.superview
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer else { return true }
        let speed = pan.velocity(in: presentedView)
        return abs(speed.y) > abs(speed.x)
    }

    @objc private func moved(_ pan: UIPanGestureRecognizer) {
        let y = pan.translation(in: containerView).y
        switch pan.state {
        case .began:
            moves = false
            last = y
        case .changed:
            let step = y - last
            last = y
            let top = inner.map { $0.contentOffset.y <= -$0.adjustedContentInset.top + 0.5 } ?? true
            if !moves { moves = step > 0 ? top : !isUp }
            guard moves else { return }
            if let inner { inner.contentOffset.y = -inner.adjustedContentInset.top }
            let room = isUp ? 0 : full - (containerView.map { min(full, height($0.bounds.height)) } ?? 0)
            pulled = max(-room, pulled + step)
            // Fully up under the finger: from here on the list scrolls.
            if isUp, pulled <= 0 { pulled = 0; moves = false }
            place()
        case .ended, .cancelled:
            guard moves else { return }
            moves = false
            let speed = pan.velocity(in: containerView).y, tall = presentedView?.bounds.height ?? 1
            if pulled > 0, pan.state == .ended, speed > 900 || pulled > tall * 0.35 {
                if isUp, speed < 900, pulled < tall * 0.6 { settle(up: false) } else { close() }
            } else { settle(up: isUp || pulled < -40 || (pulled < 0 && speed < -500)) }
        default: break
        }
    }
}
