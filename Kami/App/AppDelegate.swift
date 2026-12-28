import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        true
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var browser: Browser?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var folder = support.appendingPathComponent("Profiles/main", isDirectory: true)
        // Tests start from nothing, in a folder of their own.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-fresh") || arguments.contains("-keep") {
            folder = support.appendingPathComponent("Test", isDirectory: true)
            if arguments.contains("-fresh") { try? FileManager.default.removeItem(at: folder) }
        }
        let browser = Browser(folder: folder, sites: .default())
        self.browser = browser
        let window = UIWindow(windowScene: scene)
        window.tintColor = UIColor(named: "Accent")
        window.rootViewController = BrowserViewController(browser: browser)
        window.makeKeyAndVisible()
        self.window = window
        open(options.urlContexts)
        if let page = ProcessInfo.processInfo.environment["KAMI_OPEN"], let url = URL(string: page) { browser.open(url) }
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) { open(contexts) }

    private func open(_ contexts: Set<UIOpenURLContext>) {
        for url in contexts.map(\.url) where ["http", "https"].contains(url.scheme?.lowercased() ?? "") { browser?.open(url) }
    }

    func sceneDidEnterBackground(_ scene: UIScene) { browser?.saveNow() }
    func sceneWillResignActive(_ scene: UIScene) { browser?.saveNow() }
}
