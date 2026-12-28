import NaturalLanguage
import SwiftUI
import Translation
import UIKit
import WebKit

/// Puts a page into Japanese with the translation built into iOS. The words stay on the iPhone.
@MainActor
enum PageTranslation {
    /// Shows the page as it was written.
    static func undo(_ page: WebTab) {
        page.webView.evaluateJavaScript(PageScript.originalWords, in: nil, in: .kami) { _ in }
        page.isTranslated = false
    }

    static func start(_ page: WebTab, in home: UIViewController, tell: @escaping (String) -> Void) {
        guard #available(iOS 18.0, *) else { return tell("翻訳にはiOS 18以降が必要です") }
        page.webView.evaluateJavaScript(PageScript.words, in: nil, in: .kami) { result in
            MainActor.assumeIsolated {
                guard let found = (try? result.get()) as? [String: Any], let words = found["words"] as? [String], !words.isEmpty else {
                    return tell("訳せる文字がありません")
                }
                let finder = NLLanguageRecognizer()
                finder.processString(String(words.sorted { $0.count > $1.count }.prefix(40).joined(separator: "\n").prefix(6000)))
                let code = finder.dominantLanguage?.rawValue ?? String((found["lang"] as? String ?? "").prefix(2))
                guard code != "ja" else { return tell("日本語のページです") }
                guard !code.isEmpty, code != "und" else { return tell("何語のページか分かりませんでした") }
                show(words, from: code, on: page, in: home, tell: tell)
            }
        }
    }

    @available(iOS 18.0, *)
    private static func show(_ words: [String], from code: String, on page: WebTab, in home: UIViewController, tell: @escaping (String) -> Void) {
        tell("訳しています")
        let url = page.webView.url
        var host: UIViewController?
        let view = TranslatorView(words: words, from: code) { at, new in
            guard page.webView.url == url else { return false }
            page.isTranslated = true
            page.webView.callAsyncJavaScript(PageScript.putWords, arguments: ["at": at, "words": new], in: nil, in: .kami) { _ in }
            return true
        } done: { worked in
            tell(worked ? "日本語にしました" : "訳せませんでした。この言語はまだ使えないか、言語のデータが入っていません")
            host?.willMove(toParent: nil)
            host?.view.removeFromSuperview()
            host?.removeFromParent()
            host = nil
        }
        // iOS may ask here to fetch a language, so this must be on screen.
        let new = UIHostingController(rootView: view)
        host = new
        new.view.backgroundColor = .clear
        new.view.isUserInteractionEnabled = false
        home.addChild(new)
        new.view.frame = CGRect(x: 0, y: 0, width: 2, height: 2)
        home.view.addSubview(new.view)
        new.didMove(toParent: home)
    }
}

@available(iOS 18.0, *)
private struct TranslatorView: View {
    var words: [String]
    var from: String
    /// Where a run of words starts, and the words. False: the page is gone.
    var put: @MainActor (Int, [String]) -> Bool
    var done: @MainActor (Bool) -> Void

    var body: some View {
        Color.clear.translationTask(source: Locale.Language(identifier: from), target: Locale.Language(identifier: "ja")) { session in
            var worked = false
            do {
                // In runs, so that the top of the page is there first.
                for start in stride(from: 0, to: words.count, by: 40) {
                    let run = Array(words[start..<min(words.count, start + 40)])
                    let answers = try await session.translations(from: run.map { TranslationSession.Request(sourceText: $0) })
                    guard answers.count == run.count, await put(start, answers.map(\.targetText)) else { break }
                    worked = true
                }
            } catch {}
            await done(worked)
        }
    }
}
