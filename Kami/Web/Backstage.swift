import Combine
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
        /// Links may lead on to another address.
        var mayMove = false
        /// What the person had open of its folded parts.
        var open: [String] = []
    }

    struct Job {
        /// What is being done, for the notice when it is asked for twice.
        var name: String
        var pages: [Page]
        /// PDFs and the like are taken as files.
        var takesFiles = false
        var each: (WebTab, WholePage, Page) async throws -> Void
        /// Pages that failed, and whether the person ended it.
        var done: ([(page: Page, error: Error)], Bool) -> Void
    }

    enum Trouble: LocalizedError {
        /// It led somewhere else: a login, or an address that only works once.
        case elsewhere
        case unreachable
        case login
        var errorDescription: String? {
            switch self {
            case .elsewhere: return "裏で開くと、別のページになりました"
            case .unreachable: return "裏でページを開けませんでした"
            case .login: return "ログインが必要です"
            }
        }
    }

    private let makePage: () -> WebTab
    private let size: () -> CGSize
    private var window: UIWindow?
    private var waiting: [Job] = []
    private var worker: Task<Void, Never>?
    private var current: (job: Job, at: Int, work: WholePage?)?
    private var stopped = false
    /// The time after the person left the app was over: everything waits until they are back.
    private var halted = false
    private var halts = 0
    /// The person left the app since the page being worked on was begun.
    private var wasAway = false
    private var spare: SpareTime?
    private var long: LongWork?
    private var bag: Set<AnyCancellable> = []
    /// From 0 to 1, or nothing when there is no work.
    var progress: (Double?) -> Void = { _ in }

    init(makePage: @escaping () -> WebTab, size: @escaping () -> CGSize) {
        self.makePage = makePage
        self.size = size
        let center = NotificationCenter.default
        center.publisher(for: UIApplication.didEnterBackgroundNotification).sink { [weak self] _ in self?.wasAway = true }.store(in: &bag)
        center.publisher(for: UIApplication.willEnterForegroundNotification).sink { [weak self] _ in self?.back() }.store(in: &bag)
    }

    var isWorking: Bool { current != nil || !waiting.isEmpty }

    /// False: the same is being done already.
    func add(_ job: Job) -> Bool {
        let same: (Job) -> Bool = { $0.name == job.name && $0.pages.map(\.url) == job.pages.map(\.url) }
        guard !waiting.contains(where: same), current.map({ same($0.job) }) != true else { return false }
        waiting.append(job)
        if long?.isRunning != true { long = LongWork(title: job.name) { [weak self] in self?.timeIsOver() } }
        if worker == nil { worker = Task { [weak self] in await self?.run() } }
        return true
    }

    func stop() {
        stopped = true
        waiting = []
        current?.work?.stop()
    }

    private var isAway: Bool { UIApplication.shared.applicationState == .background }

    /// One of the two that let the work go on behind has ended.
    private func timeIsOver() {
        guard isAway, spare == nil, long?.isRunning != true, current != nil else { return }
        halted = true
        halts += 1
        current?.work?.stop()
    }

    private func holdOn() {
        guard spare == nil else { return }
        spare = SpareTime { [weak self] in
            self?.spare = nil
            self?.timeIsOver()
        }
    }

    private func back() {
        guard worker != nil else { return }
        halted = false
        holdOn()
    }

    /// Lets go of the time behind, until the person is back.
    private func rest() async {
        long?.finish(true)
        long = nil
        spare?.end()
        spare = nil
        while !stopped, isAway || halted { try? await Task.sleep(nanoseconds: 300_000_000) }
        if !stopped { holdOn() }
    }

    private func run() async {
        holdOn()
        while !waiting.isEmpty {
            let job = waiting.removeFirst()
            stopped = false
            var failed: [(page: Page, error: Error)] = []
            // Later: those that only come whole while the app is open.
            var left = job.pages, later: [Page] = [], ready = 0
            while !stopped, !(left.isEmpty && later.isEmpty) {
                if left.isEmpty || halted {
                    await rest()
                    if left.isEmpty { (left, later) = (later, []) }
                    continue
                }
                let page = left.removeFirst()
                current = (job, ready, nil)
                tell(Double(ready) / Double(job.pages.count))
                // One after the other and not in a rush: the site should not take it for an attack.
                if ready > 0 { try? await Task.sleep(nanoseconds: 600_000_000) }
                let before = halts
                wasAway = isAway
                do {
                    try await work(on: page)
                    ready += 1
                } catch {
                    if stopped { break }
                    if halts != before { left.insert(page, at: 0) } else if case WholePage.Trouble.away = error { later.append(page) } else {
                        failed.append((page, error))
                        ready += 1
                    }
                }
            }
            current = nil
            job.done(failed, stopped)
        }
        progress(nil)
        long?.finish(!stopped)
        long = nil
        spare?.end()
        spare = nil
        window?.isHidden = true
        window = nil
        worker = nil
    }

    private func tell(_ part: Double) {
        progress(part)
        long?.tell(part)
    }

    private func work(on page: Page) async throws {
        for attempt in 0..<2 {
            let tab = makePage()
            tab.catchesFiles = current?.job.takesFiles ?? false
            tab.downloadFolder = Browser.passingFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer {
                tab.endCatching()
                try? FileManager.default.removeItem(at: tab.downloadFolder)
                tab.webView.stopLoading()
                tab.webView.removeFromSuperview()
            }
            guard let place = stagePlace() else { throw Trouble.unreachable }
            tab.wantsDesktop = page.desktop
            tab.webView.frame = CGRect(origin: .zero, size: size())
            place.addSubview(tab.webView)
            tab.load(page.url)
            guard await WholePage.ready(tab, unless: { [weak self] in self?.stopped != false || self?.halted == true }) else { throw stopped ? WholePage.Trouble.stopped : Trouble.unreachable }
            if tab.caught == nil {
                guard let url = tab.webView.url else { throw Trouble.unreachable }
                if page.mayMove, tab.status >= 400 { throw Trouble.unreachable }
                if !Self.isSame(url, page.url) {
                    if await asksForPassword(tab) { throw Trouble.login }
                    if !page.mayMove { throw Trouble.elsewhere }
                }
            }
            let work = WholePage(tab)
            work.open = page.open
            work.wasAway = { [weak self] in self?.wasAway == true }
            current?.work = work
            work.progress = { [weak self] part in
                guard let self, let current = self.current else { return }
                tell((Double(current.at) + part) / Double(max(1, current.job.pages.count)))
            }
            let deaths = tab.deaths
            do {
                if let job = current?.job { try await job.each(tab, work, page) }
                return
            } catch {
                // iOS ends pages when memory is short. Once more from the start.
                if attempt == 0, !stopped, !halted, tab.deaths != deaths { continue }
                throw error
            }
        }
    }

    private func asksForPassword(_ tab: WebTab) async -> Bool {
        await withCheckedContinuation { done in
            tab.webView.evaluateJavaScript("[...document.querySelectorAll('input[type=password]')].some(i => i.getClientRects().length > 0)", in: nil, in: .kami) {
                done.resume(returning: (try? $0.get()) as? Bool ?? false)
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
