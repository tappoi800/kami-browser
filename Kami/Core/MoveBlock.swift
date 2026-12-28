import Foundation

/// What the page script saw under the finger.
struct Tap: Equatable {
    enum Kind: String {
        /// A link that can be seen.
        case link
        /// A button or something else that shows it can be pressed.
        case control
        /// Ordinary page: text, pictures, empty space.
        case plain
        /// Something unseen lying over what the person meant to press.
        case veil
    }
    var kind: Kind
    var at: Date
    var inMainFrame = true
}

/// One attempt to leave the page, with what is known about it.
struct MoveRequest {
    enum Cause { case link, script, form, history }
    var to: URL
    var from: URL?
    var cause: Cause
    var opensTab = false
    var fromMainFrame = true
    var tap: Tap?
    /// The person's own navigation has not shown a page yet: this is a redirect on its way.
    var isRedirect = false
    /// When the page now shown appeared.
    var pageShownAt: Date?
    var strong = false
    var allowsApps = false
    var now = Date()
}

/// Decides which moves go through. The aim: never stop a move the person meant, never let a page
/// move them, and speak up only when something they pressed was stopped.
enum MoveBlock {
    enum Reason: String {
        case veil, advert, popup, unasked, strong, app

        var notice: String {
            switch self {
            case .veil: return "透明な広告を止めました。もう一度押してください"
            case .advert: return "広告からの移動を止めました"
            case .popup: return "別サイトのタブを止めました"
            case .unasked: return "勝手な移動を止めました"
            case .strong: return "別サイトへの移動を止めました"
            case .app: return "アプリへの移動を止めました"
            }
        }
    }

    enum Decision: Equatable {
        case allow
        case openApp
        case block(Reason, notify: Bool)
    }

    /// A press counts as the cause of what follows for this long.
    static let tapMemory: TimeInterval = 1.2
    /// Pages that only pass on to the real one do so within this long.
    static let passingPage: TimeInterval = 3

    /// Sign-in windows that sites open by script and need a real pop-up for.
    static let signInHosts: Set<String> = [
        "accounts.google.com", "appleid.apple.com", "login.microsoftonline.com", "login.live.com",
        "www.facebook.com", "m.facebook.com", "github.com", "access.line.me", "auth.login.yahoo.co.jp",
    ]

    static func decide(_ move: MoveRequest) -> Decision {
        let tapped = move.tap.map { move.now.timeIntervalSince($0.at) <= tapMemory } ?? false
        let kind = tapped ? move.tap?.kind : nil

        let scheme = move.to.scheme?.lowercased() ?? ""
        if !["http", "https", "about", "blob", "data"].contains(scheme) {
            if move.allowsApps, tapped, kind != .veil { return .openApp }
            return .block(kind == .veil ? .veil : .app, notify: tapped)
        }
        if move.cause == .history || move.isRedirect { return .allow }
        guard scheme == "http" || scheme == "https", move.from?.host != nil else { return .allow }
        if Address.sameSite(move.from, move.to) { return .allow }

        // From here on: to another site.
        if kind == .veil { return .block(.veil, notify: true) }
        if move.strong { return .block(.strong, notify: tapped || move.cause == .link) }
        if !move.fromMainFrame { return .block(.advert, notify: tapped) }

        switch move.cause {
        case .link, .form, .history:
            return .allow
        case .script where move.opensTab:
            if tapped, move.to.scheme == "https", signInHosts.contains(move.to.host ?? "") { return .allow }
            // A real link was pressed and goes where it should; the extra tab is the advert.
            return .block(.popup, notify: tapped && kind != .link)
        case .script:
            if kind == .link || kind == .control { return .allow }
            if tapped { return .block(.advert, notify: true) }
            if let shown = move.pageShownAt, move.now.timeIntervalSince(shown) <= passingPage { return .allow }
            return .block(.unasked, notify: false)
        }
    }
}
