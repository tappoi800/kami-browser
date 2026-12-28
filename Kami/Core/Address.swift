import Foundation

enum SearchEngine: String, Codable, CaseIterable, Identifiable {
    case google, duckduckgo, bing, yahooJapan, youtube, wikipedia
    var id: String { rawValue }

    var name: String {
        switch self {
        case .google: return "Google"
        case .duckduckgo: return "DuckDuckGo"
        case .bing: return "Bing"
        case .yahooJapan: return "Yahoo! JAPAN"
        case .youtube: return "YouTube"
        case .wikipedia: return "Wikipedia"
        }
    }

    private var base: (String, String) {
        switch self {
        case .google: return ("https://www.google.com/search", "q")
        case .duckduckgo: return ("https://duckduckgo.com/", "q")
        case .bing: return ("https://www.bing.com/search", "q")
        case .yahooJapan: return ("https://search.yahoo.co.jp/search", "p")
        case .youtube: return ("https://www.youtube.com/results", "search_query")
        case .wikipedia: return ("https://ja.wikipedia.org/w/index.php", "search")
        }
    }

    func url(for words: String) -> URL {
        var parts = URLComponents(string: base.0)!
        parts.queryItems = [URLQueryItem(name: base.1, value: words)]
        // "+" would be read as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url!
    }
}

enum Address {
    /// What was typed: an address to open, or words to search for.
    static func url(from typed: String, engine: SearchEngine) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return direct(text) ?? engine.url(for: text)
    }

    private static func direct(_ text: String) -> URL? {
        guard !text.contains(where: \.isWhitespace) else { return nil }
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            guard let url = URL(string: text), url.host?.isEmpty == false else { return nil }
            return url
        }
        guard !lower.contains("@") else { return nil }
        let host = lower.prefix { $0 != "/" && $0 != "?" && $0 != "#" && $0 != ":" }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = labels.count == 4 && labels.allSatisfy { UInt8($0) != nil }
        let named = labels.count >= 2 && !labels.contains { $0.isEmpty }
            && host.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }
            && labels.last!.count >= 2 && labels.last!.allSatisfy { ("a"..."z").contains($0) }
        if host == "localhost" || numbers { return URL(string: "http://" + text) }
        return named ? URL(string: "https://" + text) : nil
    }

    /// The part of a host that one owner holds: "news.example.co.jp" → "example.co.jp".
    static func site(of url: URL?) -> String? {
        guard let host = url?.host?.lowercased(), !host.isEmpty else { return nil }
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count > 2, !labels.allSatisfy({ UInt8($0) != nil }) else { return host }
        let shared: Set<String> = ["co", "com", "ne", "or", "ac", "go", "ed", "gr", "lg", "ad", "net", "org", "gov", "edu", "gob", "mil"]
        let last = labels[labels.count - 1], second = labels[labels.count - 2]
        let owned: Set<String> = ["github.io", "pages.dev", "web.app", "vercel.app", "netlify.app", "blogspot.com", "workers.dev"]
        let deep = (last.count == 2 && shared.contains(second)) || owned.contains(second + "." + last)
        return labels.suffix(deep ? 3 : 2).joined(separator: ".")
    }

    static func sameSite(_ a: URL?, _ b: URL?) -> Bool {
        guard let a = site(of: a), let b = site(of: b) else { return false }
        return a == b
    }

    /// The host as the bar shows it.
    static func shown(_ url: URL?) -> String {
        guard let url else { return "検索、またはURLを入力" }
        guard let host = url.host else { return url.absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
