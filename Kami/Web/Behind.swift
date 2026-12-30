import UIKit
import WebKit

/// Lets pages nobody looks at load to their end. iOS slows down or stops a page that is on no screen, so they lie
/// in a window under the real one until they are done.
@MainActor
final class Behind {
    private struct Guest {
        var page: WebTab
        var spare: SpareTime
        var watch: Task<Void, Never>
    }

    /// Not longer than this: some pages never stop loading.
    private static let longest: TimeInterval = 45
    /// Quiet for this long: what a page fetches after its first text has come too.
    private static let quiet: TimeInterval = 2.5

    private var window: UIWindow?
    private var place: UIView?
    private var guests: [UUID: Guest] = [:]
    /// A page is done and still on its place: the last moment for a picture of it.
    var done: (WebTab, @escaping () -> Void) -> Void = { $1() }

    func holds(_ id: UUID) -> Bool { guests[id] != nil }

    func take(_ page: WebTab) {
        guard guests[page.id] == nil, page.webView.window == nil, let place = open() else { return }
        page.hadItsTime = true
        let view = page.webView
        view.translatesAutoresizingMaskIntoConstraints = true
        view.autoresizingMask = []
        // One that was read already keeps its size, and with it its place.
        if !page.wasSeen { view.frame = place.bounds } else { view.frame.origin = .zero }
        place.addSubview(view)
        let id = page.id
        guests[id] = Guest(page: page, spare: SpareTime(), watch: Task { [weak self, weak page] in
            let end = Date().addingTimeInterval(Self.longest)
            var calm = Date()
            while Date() < end, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let page, page.webView.superview === place else { break }
                if page.webView.isLoading { calm = Date() } else if Date().timeIntervalSince(calm) >= Self.quiet { break }
            }
            guard !Task.isCancelled, let self else { return }
            guard let page, page.webView.superview === place else { return close(id) }
            done(page) { [weak self] in self?.close(id) }
        })
        page.onEnd = { [weak self] in self?.close(id) }
    }

    /// Lets go of a page, done or not. One that was brought to the screen meanwhile stays there.
    func close(_ id: UUID) {
        if let guest = guests.removeValue(forKey: id) {
            guest.watch.cancel()
            guest.spare.end()
            guest.page.onEnd = {}
            if guest.page.webView.superview === place { guest.page.webView.removeFromSuperview() }
        }
        guard guests.isEmpty else { return }
        window?.isHidden = true
        window = nil
        place = nil
    }

    func closeAll() { guests.keys.forEach { close($0) } }

    private func open() -> UIView? {
        if let place { return place }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first, let front = scene.ownWindow else { return nil }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .normal - 2
        window.isUserInteractionEnabled = false
        window.overrideUserInterfaceStyle = front.overrideUserInterfaceStyle
        let root = UIViewController(), place = UIView()
        root.view.backgroundColor = Style.page
        root.view.accessibilityElementsHidden = true
        window.rootViewController = root
        window.isHidden = false
        // Away from the edges of the screen, like the real place of a page.
        place.frame = front.bounds.inset(by: front.safeAreaInsets)
        root.view.addSubview(place)
        self.window = window
        self.place = place
        return place
    }
}
