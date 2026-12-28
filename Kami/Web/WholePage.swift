import UIKit
import WebKit

/// Work on a page from its top to its end: one long picture, or a copy to keep.
@MainActor
final class WholePage {
    enum Trouble: LocalizedError {
        case stopped, empty
        var errorDescription: String? { self == .stopped ? "やめました" : "このページは保存できませんでした" }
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

    private func pause(_ seconds: Double) async throws {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        if stopped { throw Trouble.stopped }
    }

    private var height: CGFloat { min(scroll.contentSize.height, view.bounds.height * CGFloat(Self.mostScreens)) }

    private func go(to y: CGFloat) { scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y - scroll.adjustedContentInset.top), animated: false) }

    /// Walks down once, so that pictures that load on the way are there.
    private func wakePictures(_ share: Double) async throws {
        await js(PageScript.wakePictures)
        let step = view.bounds.height * 0.9
        var y: CGFloat = 0
        while y < height {
            go(to: y)
            progress(share * Double(y / max(height, 1)))
            try await pause(0.18)
            y += step
        }
        // Some come long after the page says that it is there.
        let until = Date().addingTimeInterval(12)
        while Date() < until {
            let loading = view.isLoading, waiting = await number(PageScript.picturesOnTheWay)
            guard loading || waiting > 0 else { break }
            try await pause(0.2)
        }
        try await pause(0.3)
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
            let screen = view.bounds.size
            guard screen.height > 0, scroll.contentSize.height > 0 else { throw Trouble.empty }
            let total = height, cut = scroll.contentSize.height > total + 1
            let count = Int(ceil(total / screen.height))
            var parts = 0, first = true
            defer { if !first { view.evaluateJavaScript(PageScript.releaseBars, in: nil, in: .kami) { _ in } } }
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
                    try await pause(0.22)
                    if let piece = try await shot().cgImage {
                        // A canvas counts from its bottom.
                        let height = screen.height * fine
                        canvas.draw(piece, in: CGRect(x: 0, y: CGFloat(tall) - (y - top) * fine - height, width: CGFloat(wide), height: height))
                    }
                    if first {
                        first = false
                        await js(PageScript.holdBars)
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
            try await wakePictures(0.9)
            go(to: 0)
            let found = await settled()
            let raw: Data = try await withCheckedThrowingContinuation { done in
                view.createWebArchiveData { done.resume(with: $0) }
            }
            guard var archive = KeptArchive(raw) else { return (raw, found.seen.count) }
            let lacking = found.all.filter { !archive.addresses.contains($0) }
            if !lacking.isEmpty, let url = view.url {
                let cookies = await view.configuration.websiteDataStore.httpCookieStore.allCookies()
                archive.add(await PartFetcher.fetch(lacking, page: url, agent: await agent(), cookies: cookies))
                if stopped { throw Trouble.stopped }
            }
            progress(1)
            let there = archive.addresses
            return (try archive.data(), found.seen.filter { !there.contains($0) }.count)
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
        for _ in 0..<100 {
            if stopped() { return false }
            if page.failure != nil { return false }
            if !page.webView.isLoading, page.webView.url != nil { return true }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return page.webView.url != nil && page.webView.estimatedProgress > 0.6
    }
}
