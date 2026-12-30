import UIKit
import WebKit

/// Work on a page from its top to its end: one long picture, or a copy to keep.
@MainActor
final class WholePage {
    enum Trouble: LocalizedError {
        case stopped, empty
        /// The app was left, and iOS then draws and loads only in part.
        case away
        var errorDescription: String? {
            switch self {
            case .stopped: return "やめました"
            case .empty: return "このページは保存できませんでした"
            case .away: return "アプリを開いている間に、もう一度試してください"
            }
        }
    }

    /// Longer pages end here: about this many screens.
    static let mostScreens = 80
    private static let screensPerPart = 4

    private let page: WebTab
    private var view: WKWebView { page.webView }
    private var scroll: UIScrollView { page.webView.scrollView }
    private var stopped = false
    /// From 0 to 1.
    var progress: (Double) -> Void = { _ in }
    /// Whether the person left the app since this began.
    var wasAway: () -> Bool = { false }
    /// The parts that the person had open in the same page, by the words of their headings.
    var open: [String] = []

    init(_ page: WebTab) { self.page = page }

    func stop() { stopped = true }

    private func js(_ code: String) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            view.evaluateJavaScript(code, in: nil, in: .kami) { _ in done.resume() }
        }
    }

    private func number(_ code: String) async -> Int {
        await withCheckedContinuation { done in
            view.evaluateJavaScript(code, in: nil, in: .kami) { done.resume(returning: (try? $0.get()) as? Int ?? 0) }
        }
    }

    /// The headings of what is open on a page, of those that open and close.
    static func openParts(of page: WebTab) async -> [String] {
        await withCheckedContinuation { done in
            page.webView.evaluateJavaScript(PageScript.folds + "\n__kamiFolds.open()", in: nil, in: .kami) { done.resume(returning: (try? $0.get()) as? [String] ?? []) }
        }
    }

    /// Everything on the page came, and the view knows its length: neither is sure while nobody looks at the app.
    private func isWhole() async -> Bool {
        guard await number("__kamiPictures.left()") == 0 else { return false }
        let long = await number("Math.round(document.documentElement.scrollHeight / innerWidth * 1000)")
        let known = scroll.contentSize.height / max(1, view.bounds.width) * 1000
        return long > 0 && abs(known - CGFloat(long)) < CGFloat(long) * 0.15
    }

    private func pause(_ seconds: Double) async throws {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        if stopped { throw Trouble.stopped }
    }

    private var height: CGFloat { min(scroll.contentSize.height, view.bounds.height * CGFloat(Self.mostScreens)) }

    private func go(to y: CGFloat) { scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y - scroll.adjustedContentInset.top), animated: false) }

    /// Walks down at least twice, and waits on each screen until its pictures are there. The second round finds what
    /// came up behind the first.
    private func wakePictures(_ share: Double) async throws {
        await js(PageScript.pictures)
        let step = view.bounds.height * 0.9, end = Date().addingTimeInterval(100)
        var before = -1
        for round in 0..<3 {
            var y: CGFloat = 0
            while y < height {
                go(to: y)
                progress(share * (round == 0 ? 0.7 * Double(y / max(height, 1)) : 0.7 + 0.1 * Double(round)))
                try await pause(round == 0 ? 0.25 : 0.12)
                try await waitForPictures("here()", seconds: 1.5, end: end)
                // What the page's own script has not put in by now, it hardly will.
                _ = await number("__kamiPictures.fill(true)")
                try await waitForPictures("here()", seconds: 4, end: end)
                y += step
            }
            // A moment for what the last screen brings along.
            try await pause(0.5)
            let sign = await number("__kamiPictures.sign()"), left = await number("__kamiPictures.left()")
            if round > 0, sign == before, left == 0 { break }
            before = sign
        }
        _ = await number("__kamiPictures.fill(false)")
        // Some come long after the page says that it is there.
        try await waitForPictures("left()", seconds: 15, end: .distantFuture)
        try await pause(0.3)
    }

    private func waitForPictures(_ which: String, seconds: Double, end: Date) async throws {
        let until = min(end, Date().addingTimeInterval(seconds))
        while Date() < until, await number("__kamiPictures." + which) > 0 { try await pause(0.15) }
    }

    private func working<T>(_ body: () async throws -> T) async throws -> T {
        let place = scroll.contentOffset
        page.isBusy = true
        defer {
            page.isBusy = false
            scroll.setContentOffset(place, animated: false)
        }
        if scroll.zoomScale != scroll.minimumZoomScale { scroll.setZoomScale(scroll.minimumZoomScale, animated: false) }
        return try await body()
    }

    /// Takes the page in parts. Each is handed over at once, so that only one is in memory.
    /// Returns how many there were, and whether the page was longer than what fits.
    func photograph(_ part: (Int, Data) throws -> Void) async throws -> (parts: Int, cut: Bool) {
        // Room for the clock and the bars is not part of the page.
        let room = scroll.contentInsetAdjustmentBehavior
        scroll.contentInsetAdjustmentBehavior = .never
        defer { scroll.contentInsetAdjustmentBehavior = room }
        return try await working {
            try await wakePictures(0.4)
            go(to: 0)
            try await pause(0.2)
            defer { view.evaluateJavaScript(PageScript.releaseBars, in: nil, in: .kami) { _ in } }
            await js(PageScript.holdBars(first: true))
            try await pause(0.2)
            let screen = view.bounds.size
            guard screen.height > 0, scroll.contentSize.height > 0 else { throw Trouble.empty }
            let total = height, cut = scroll.contentSize.height > total + 1
            let count = Int(ceil(total / screen.height))
            var parts = 0
            for start in stride(from: 0, to: count, by: Self.screensPerPart) {
                let top = CGFloat(start) * screen.height
                let bottom = min(total, CGFloat(start + Self.screensPerPart) * screen.height)
                // As fine as the screen, and drawn piece by piece: only one piece is in memory beside the picture.
                let fine = max(1, view.traitCollection.displayScale)
                let wide = Int((screen.width * fine).rounded()), tall = max(1, Int(((bottom - top) * fine).rounded()))
                guard let canvas = CGContext(data: nil, width: wide, height: tall, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Trouble.empty }
                canvas.setFillColor(UIColor.white.cgColor)
                canvas.fill(CGRect(x: 0, y: 0, width: wide, height: tall))
                for i in start..<min(count, start + Self.screensPerPart) {
                    // The last screen lies against the end of the page.
                    let y = max(0, min(CGFloat(i) * screen.height, total - screen.height))
                    go(to: y)
                    try await pause(0.15)
                    await js(PageScript.holdBars(first: false))
                    try await pause(0.12)
                    if wasAway() { throw Trouble.away }
                    if let piece = try await shot().cgImage {
                        // A canvas counts from its bottom.
                        let height = screen.height * fine
                        canvas.draw(piece, in: CGRect(x: 0, y: CGFloat(tall) - (y - top) * fine - height, width: CGFloat(wide), height: height))
                    }
                    progress(0.4 + 0.6 * Double(i + 1) / Double(count))
                }
                guard let whole = canvas.makeImage() else { throw Trouble.empty }
                // Beside the main thread: the person reads on meanwhile.
                let picture = await Task.detached(priority: .utility) { UIImage(cgImage: whole).jpegData(compressionQuality: 0.9) }.value
                guard let data = picture else { throw Trouble.empty }
                try part(parts, data)
                parts += 1
            }
            return (parts, cut)
        }
    }

    private func shot() async throws -> UIImage {
        try await withCheckedThrowingContinuation { done in
            view.takeSnapshot(with: nil) { image, error in
                if let image { done.resume(returning: image) } else { done.resume(throwing: error ?? Trouble.empty) }
            }
        }
    }

    /// The page as it is now, with its pictures and styles, in one piece, and how many pictures could not be had.
    func archive() async throws -> (data: Data, missing: Int) {
        try await working {
            // What is folded away is part of the page: open, its pictures come like all others.
            await js(PageScript.folds + "\n__kamiFolds.openAll()")
            defer { view.evaluateJavaScript("__kamiFolds.back([])", in: nil, in: .kami) { _ in } }
            try await wakePictures(0.9)
            var hasAll = true
            if wasAway() { hasAll = await isWhole() }
            go(to: 0)
            try await pause(0.2)
            defer { view.evaluateJavaScript(PageScript.releaseBars, in: nil, in: .kami) { _ in } }
            await js(PageScript.holdBars(first: true))
            let found = await settled()
            await js("__kamiFolds.back(\(PageScript.list(open)))")
            let raw: Data = try await withCheckedThrowingContinuation { done in
                view.createWebArchiveData { done.resume(with: $0) }
            }
            guard var archive = KeptArchive(raw) else { return (raw, found.seen.count) }
            // Twice: some servers do not answer the first time.
            for _ in 0..<2 {
                let lacking = found.all.filter { !archive.addresses.contains($0) }
                guard !lacking.isEmpty, let url = view.url else { break }
                let cookies = await view.configuration.websiteDataStore.httpCookieStore.allCookies()
                archive.add(await PartFetcher.fetch(lacking, page: url, agent: await agent(), cookies: cookies))
                if stopped { throw Trouble.stopped }
            }
            let there = archive.addresses, missing = found.seen.filter { !there.contains($0) }.count
            if wasAway(), !hasAll || missing > 0 { throw Trouble.away }
            progress(1)
            return (try archive.data(), missing)
        }
    }

    private func settled() async -> (all: [String], seen: [String]) {
        let answer: [String: Any]? = await withCheckedContinuation { done in
            view.callAsyncJavaScript(PageScript.settlePictures, arguments: [:], in: nil, in: .kami) { done.resume(returning: (try? $0.get()) as? [String: Any]) }
        }
        return (answer?["all"] as? [String] ?? [], answer?["seen"] as? [String] ?? [])
    }

    private func agent() async -> String {
        await withCheckedContinuation { done in
            view.evaluateJavaScript("navigator.userAgent", in: nil, in: .kami) { done.resume(returning: (try? $0.get()) as? String ?? "") }
        }
    }

    /// Waits until a page that was just started has come, or gives up.
    static func ready(_ page: WebTab, unless stopped: () -> Bool = { false }) async -> Bool {
        var turns = 0
        // A file may be large.
        while turns < (page.isCatching ? 1200 : 100) {
            turns += 1
            if stopped() { return false }
            if page.failure != nil { return false }
            if page.caught != nil { return true }
            if !page.isCatching, !page.webView.isLoading, page.webView.url != nil { return true }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return !page.isCatching && page.webView.url != nil && page.webView.estimatedProgress > 0.6
    }
}
