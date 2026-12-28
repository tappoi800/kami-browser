import UIKit
import WebKit

/// Pages opened a second time where nobody sees them, to be saved or photographed while the person reads on.
/// They lie in a window behind the app's own: WebKit only draws and loads fully what is in a window.
@MainActor
final class Backstage {
    struct Page {
        var url: URL
        var title: String
        var desktop = false
    }

    struct Job {
        /// What is being done, for the notice when it is asked for twice.
        var name: String
        var pages: [Page]
        var each: (WebTab, WholePage, Page) async throws -> Void
        /// Pages that failed, and whether the person ended it.
        var done: ([(page: Page, error: Error)], Bool) -> Void
    }

    enum Trouble: LocalizedError {
        /// It led somewhere else: a login, or an address that only works once.
        case elsewhere
        case unreachable
        var errorDescription: String? { self == .elsewhere ? "裏で開くと、別のページになりました" : "裏でページを開けませんでした" }
    }

    private let makePage: () -> WebTab
    private let size: () -> CGSize
    private var window: UIWindow?
    private var waiting: [Job] = []
    private var worker: Task<Void, Never>?
    private var current: (job: Job, at: Int, work: WholePage?)?
    private var stopped = false
    /// From 0 to 1, or nothing when there is no work.
    var progress: (Double?) -> Void = { _ in }

    init(makePage: @escaping () -> WebTab, size: @escaping () -> CGSize) {
        self.makePage = makePage
        self.size = size
    }

    var isWorking: Bool { current != nil || !waiting.isEmpty }

    /// False: the same is being done already.
    func add(_ job: Job) -> Bool {
        let same: (Job) -> Bool = { $0.name == job.name && $0.pages.map(\.url) == job.pages.map(\.url) }
        guard !waiting.contains(where: same), current.map({ same($0.job) }) != true else { return false }
        waiting.append(job)
        if worker == nil { worker = Task { [weak self] in await self?.run() } }
        return true
    }

    func stop() {
        stopped = true
        waiting = []
        current?.work?.stop()
    }

    private func run() async {
        // Goes on for a moment when the person leaves the app; after that iOS halts it until they are back.
        let time = UIApplication.shared.beginBackgroundTask()
        defer { UIApplication.shared.endBackgroundTask(time) }
        while !waiting.isEmpty {
            let job = waiting.removeFirst()
            stopped = false
            var failed: [(page: Page, error: Error)] = []
            for (i, page) in job.pages.enumerated() where !stopped {
                current = (job, i, nil)
                progress(Double(i) / Double(job.pages.count))
                do { try await work(on: page) } catch { if !stopped { failed.append((page, error)) } }
            }
            current = nil
            job.done(failed, stopped)
        }
        progress(nil)
        window?.isHidden = true
        window = nil
        worker = nil
    }

    private func work(on page: Page) async throws {
        for attempt in 0..<2 {
            let tab = makePage()
            defer {
                tab.webView.stopLoading()
                tab.webView.removeFromSuperview()
            }
            guard let place = stagePlace() else { throw Trouble.unreachable }
            tab.wantsDesktop = page.desktop
            tab.webView.frame = CGRect(origin: .zero, size: size())
            place.addSubview(tab.webView)
            tab.load(page.url)
            guard await WholePage.ready(tab, unless: { [weak self] in self?.stopped != false }) else { throw stopped ? WholePage.Trouble.stopped : Trouble.unreachable }
            guard let url = tab.webView.url, Self.isSame(url, page.url) else { throw Trouble.elsewhere }
            let work = WholePage(tab)
            current?.work = work
            work.progress = { [weak self] part in
                guard let self, let current = self.current else { return }
                progress((Double(current.at) + part) / Double(max(1, current.job.pages.count)))
            }
            let deaths = tab.deaths
            do {
                if let job = current?.job { try await job.each(tab, work, page) }
                return
            } catch {
                // iOS ends pages when memory is short. Once more from the start.
                if attempt == 0, !stopped, tab.deaths != deaths { continue }
                throw error
            }
        }
    }

    /// The same page, apart from what sites add to their addresses.
    nonisolated static func isSame(_ a: URL, _ b: URL) -> Bool {
        func plain(_ url: URL) -> String {
            var host = url.host?.lowercased() ?? ""
            for start in ["www.", "m."] where host.hasPrefix(start) { host = String(host.dropFirst(start.count)) }
            var path = url.path
            while path.hasSuffix("/") { path.removeLast() }
            return host + path
        }
        return plain(a) == plain(b)
    }

    private func stagePlace() -> UIView? {
        if let window { return window.rootViewController?.view }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return nil }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .normal - 1
        window.isUserInteractionEnabled = false
        window.accessibilityElementsHidden = true
        window.overrideUserInterfaceStyle = scene.windows.first?.overrideUserInterfaceStyle ?? .unspecified
        let root = UIViewController()
        root.view.backgroundColor = Style.page
        root.view.accessibilityElementsHidden = true
        window.rootViewController = root
        window.isHidden = false
        self.window = window
        return root.view
    }
}
