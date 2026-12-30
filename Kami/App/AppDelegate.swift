import Combine
import SwiftUI
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // What a locked profile showed or handed on the last time.
        try? FileManager.default.removeItem(at: Browser.passingFolder)
        // Up to 0.8.1 the icons of bookmarks passed through it, open on the disk.
        URLCache.shared.removeAllCachedResponses()
        return true
    }
}

/// Notices every touch: the time until a locked profile closes starts again.
private final class WatchedWindow: UIWindow {
    var onTouch = {}
    override func sendEvent(_ event: UIEvent) {
        if event.type == .touches { onTouch() }
        super.sendEvent(event)
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var profiles: Profiles?
    private var bag = Set<AnyCancellable>()
    private var cover: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var folder = support.appendingPathComponent("Profiles", isDirectory: true)
        // Tests start from nothing, in a folder of their own.
        let arguments = ProcessInfo.processInfo.arguments
        let testing = arguments.contains("-fresh") || arguments.contains("-keep")
        if testing {
            folder = support.appendingPathComponent("Test", isDirectory: true)
            if arguments.contains("-fresh") { try? FileManager.default.removeItem(at: folder) }
        }
        let profiles = Profiles(root: folder, testing: testing)
        self.profiles = profiles
        let window = WatchedWindow(windowScene: scene)
        window.onTouch = { [weak profiles] in profiles?.touched() }
        window.tintColor = UIColor(named: "Accent")
        window.overrideUserInterfaceStyle = profiles.theme.style
        window.rootViewController = RootViewController(profiles: profiles)
        window.makeKeyAndVisible()
        self.window = window
        profiles.$state.map(\.theme).removeDuplicates().sink { [weak scene] theme in
            scene?.windows.forEach { $0.overrideUserInterfaceStyle = theme.style }
        }.store(in: &bag)
        NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification).sink { [weak profiles] _ in
            guard let profiles, profiles.current.locked else { return }
            profiles.browser.notices.send(.init(text: "このスクショは写真アプリに入りました"))
        }.store(in: &bag)
        NotificationCenter.default.publisher(for: UITextField.textDidChangeNotification).sink { [weak profiles] _ in profiles?.touched() }.store(in: &bag)
        open(options.urlContexts)
        if let page = ProcessInfo.processInfo.environment["KAMI_OPEN"], let url = URL(string: page) { profiles.browser.open(url) }
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) { open(contexts) }

    private func open(_ contexts: Set<UIOpenURLContext>) {
        for url in contexts.map(\.url) where ["http", "https"].contains(url.scheme?.lowercased() ?? "") { profiles?.browser.open(url) }
    }

    func sceneDidEnterBackground(_ scene: UIScene) { profiles?.saveNow() }

    func sceneWillResignActive(_ scene: UIScene) {
        guard let profiles, profiles.current.locked, cover == nil, let scene = scene as? UIWindowScene else { return }
        // The app switcher shows this in place of the page.
        let cover = UIWindow(windowScene: scene)
        cover.windowLevel = .alert + 1
        cover.overrideUserInterfaceStyle = profiles.theme.style
        let screen = UIViewController()
        screen.view.backgroundColor = Style.bar
        let lock = UIImageView(image: UIImage(systemName: "lock.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 44)))
        lock.tintColor = .secondaryLabel
        lock.translatesAutoresizingMaskIntoConstraints = false
        screen.view.addSubview(lock)
        lock.centerXAnchor.constraint(equalTo: screen.view.centerXAnchor).isActive = true
        lock.centerYAnchor.constraint(equalTo: screen.view.centerYAnchor).isActive = true
        cover.rootViewController = screen
        cover.isHidden = false
        self.cover = cover
    }

    func sceneWillEnterForeground(_ scene: UIScene) { profiles?.returned() }

    func sceneDidBecomeActive(_ scene: UIScene) {
        profiles?.returned()
        cover?.isHidden = true
        cover = nil
    }
}

/// Holds the screen of the profile in use, and puts up another when it changes.
final class RootViewController: UIViewController {
    private let profiles: Profiles
    private var screen: BrowserViewController?
    private var bag = Set<AnyCancellable>()
    private var askedCloud = false

    init(profiles: Profiles) {
        self.profiles = profiles
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        show()
        profiles.switched.sink { [weak self] in self?.show() }.store(in: &bag)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !askedCloud, profiles.isFresh else { return }
        askedCloud = true
        // A new phone, or a new installation: something may be waiting in iCloud.
        Task {
            guard await !profiles.cloud.copies().isEmpty else { return }
            profiles.browser.notices.send(.init(text: "iCloudに前の保存があります", action: "見る") { [weak self] in self?.screen?.showRestore() })
        }
    }

    private func show() {
        if let old = screen {
            old.leave()
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        let new = BrowserViewController(browser: profiles.browser, profiles: profiles)
        screen = new
        addChild(new)
        view.pin(new.view)
        new.didMove(toParent: self)
        setNeedsStatusBarAppearanceUpdate()
        // The menu or the password box it came from is still up: an empty profile asks for words after that.
        if presentedViewController != nil { dismiss(animated: false) { [weak new] in new?.askForWords() } }
    }

    override var childForStatusBarHidden: UIViewController? { screen }
    override var childForHomeIndicatorAutoHidden: UIViewController? { screen }
}
