import UIKit

/// Small notices at the bottom edge. They have a window of their own, so they show over sheets too.
@MainActor
final class Toast {
    /// Where the bottom edge is now, seen from the bottom of the screen.
    var bottomInset: () -> CGFloat = { 0 }

    private final class PassingWindow: UIWindow {
        weak var bubble: UIView?
        // A tap on a notice would make it the key window, and what opens next would open in here, out of reach.
        override var canBecomeKey: Bool { false }
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            guard let bubble, bubble.alpha > 0.1 else { return false }
            return bubble.convert(bubble.bounds, to: self).insetBy(dx: 0, dy: -5).contains(point)
        }
    }

    /// The topmost window decides about the status bar, so this one passes on what the main screen wants.
    private final class Root: UIViewController {
        var hidesStatusBar = false { didSet { setNeedsStatusBarAppearanceUpdate() } }
        override var prefersStatusBarHidden: Bool { hidesStatusBar }
    }

    var hidesStatusBar = false { didSet { root.hidesStatusBar = hidesStatusBar } }
    private let root = Root()
    private var window: PassingWindow?
    private let bubble = UIView()
    private let label = UILabel()
    private let button = UIButton(type: .system)
    private var bottom: NSLayoutConstraint?
    private var hiding: DispatchWorkItem?
    private var run: (() -> Void)?

    /// How long a notice with something to press stays. The UI tests ask for more: a slow Mac needs many seconds for one look at the screen.
    private static let actionStays = ProcessInfo.processInfo.environment["KAMI_NOTICE_SECONDS"].flatMap(Double.init) ?? 5.5

    func show(_ notice: Browser.Notice, in scene: UIWindowScene?) {
        guard let scene else { return }
        if window == nil { build(in: scene) }
        label.text = notice.text
        button.isHidden = notice.action == nil
        button.setTitle(notice.action, for: .normal)
        run = notice.run
        bottom?.constant = -bottomInset() - 7
        window?.layoutIfNeeded()
        hiding?.cancel()
        UIView.animate(withDuration: 0.15) { self.bubble.alpha = 1 }
        UIAccessibility.post(notification: .announcement, argument: notice.text)
        let item = DispatchWorkItem { [weak self] in self?.hide() }
        hiding = item
        DispatchQueue.main.asyncAfter(deadline: .now() + (notice.action == nil ? 2.4 : Self.actionStays), execute: item)
    }

    /// Follows the bottom bar as it hides and returns.
    func follow() {
        guard bubble.alpha > 0 else { return }
        bottom?.constant = -bottomInset() - 7
        UIView.animate(withDuration: 0.2) { self.window?.layoutIfNeeded() }
    }

    func hide() { UIView.animate(withDuration: 0.2) { self.bubble.alpha = 0 } }

    /// Takes the window away with its screen.
    func end() {
        hiding?.cancel()
        window?.isHidden = true
        window = nil
    }

    private func build(in scene: UIWindowScene) {
        let window = PassingWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        window.backgroundColor = .clear
        window.overrideUserInterfaceStyle = scene.windows.first?.overrideUserInterfaceStyle ?? .unspecified
        root.view.backgroundColor = .clear
        window.rootViewController = root
        window.bubble = bubble
        window.isHidden = false
        self.window = window

        bubble.alpha = 0
        bubble.backgroundColor = UIColor(red: 0.09, green: 0.094, blue: 0.106, alpha: 0.96)
        bubble.layer.cornerRadius = 16
        bubble.layer.borderWidth = 0.5
        bubble.layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
        label.font = .systemFont(ofSize: 13)
        label.textColor = .white
        label.numberOfLines = 2
        label.accessibilityIdentifier = "notice"
        button.titleLabel?.font = .systemFont(ofSize: 13, weight: .bold)
        button.tintColor = UIColor(red: 1, green: 0.62, blue: 0.53, alpha: 1)
        button.accessibilityIdentifier = "notice-action"
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.addAction(UIAction { [weak self] _ in
            let run = self?.run
            self?.run = nil
            self?.hide()
            run?()
        }, for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [label, button])
        row.spacing = 14
        row.alignment = .center
        bubble.pin(row, UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 14))
        bubble.translatesAutoresizingMaskIntoConstraints = false
        root.view.addSubview(bubble)
        let bottom = bubble.bottomAnchor.constraint(equalTo: root.view.bottomAnchor)
        self.bottom = bottom
        NSLayoutConstraint.activate([
            bottom,
            bubble.centerXAnchor.constraint(equalTo: root.view.centerXAnchor),
            bubble.widthAnchor.constraint(lessThanOrEqualTo: root.view.widthAnchor, constant: -20),
            bubble.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            label.topAnchor.constraint(greaterThanOrEqualTo: bubble.topAnchor, constant: 6),
        ])
    }
}
