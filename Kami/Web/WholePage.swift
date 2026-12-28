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
    private static let screensPerPart = 8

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

    private func pause(_ seconds: Double) async throws {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        if stopped { throw Trouble.stopped }
    }

    private var height: CGFloat { min(scroll.contentSize.height, view.bounds.height * CGFloat(Self.mostScreens)) }

    private func go(to y: CGFloat) { scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y - scroll.adjustedContentInset.top), animated: false) }

    /// Walks down once, so that pictures that load on the way are there.
    private func wakePictures(_ share: Double) async throws {
        let step = view.bounds.height * 0.9
        var y: CGFloat = 0
        while y < height {
            go(to: y)
            progress(share * Double(y / max(height, 1)))
            try await pause(0.18)
            y += step
        }
        for _ in 0..<20 where view.isLoading { try await pause(0.15) }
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
        try await working {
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
                var pieces: [(CGFloat, UIImage)] = []
                for i in start..<min(count, start + Self.screensPerPart) {
                    // The last screen lies against the end of the page.
                    let y = max(0, min(CGFloat(i) * screen.height, total - screen.height))
                    go(to: y)
                    try await pause(0.22)
                    pieces.append((y, try await shot()))
                    if first {
                        first = false
                        await js(PageScript.holdBars)
                    }
                    progress(0.4 + 0.6 * Double(i + 1) / Double(count))
                }
                let format = UIGraphicsImageRendererFormat()
                format.scale = 2
                format.opaque = true
                let size = CGSize(width: screen.width, height: max(1, bottom - top))
                let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.82) { context in
                    UIColor.white.setFill()
                    context.fill(CGRect(origin: .zero, size: size))
                    for (y, image) in pieces { image.draw(in: CGRect(x: 0, y: y - top, width: screen.width, height: screen.height)) }
                }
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

    /// The page as it is now, with its pictures and styles, in one piece.
    func archive() async throws -> Data {
        try await working {
            try await wakePictures(0.9)
            go(to: 0)
            return try await withCheckedThrowingContinuation { done in
                view.createWebArchiveData { done.resume(with: $0) }
            }
        }
    }

    /// Waits until a page that was just started has come, or gives up.
    static func ready(_ page: WebTab) async -> Bool {
        for _ in 0..<100 {
            if page.failure != nil { return false }
            if !page.webView.isLoading, page.webView.url != nil { return true }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return page.webView.url != nil && page.webView.estimatedProgress > 0.6
    }
}
