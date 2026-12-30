import Foundation

/// The pictures a page names for itself, read from its text without opening it.
struct PageLook: Equatable {
    /// Made to be shown for the page: a cover, a photo.
    var pictures: [URL] = []
    /// Of the site, the best first.
    var icons: [URL] = []

    private static let tag = try! NSRegularExpression(pattern: #"<(meta|link)\b((?:[^>"']|"[^"]*"|'[^']*')*+)>"#, options: .caseInsensitive)
    private static let attribute = try! NSRegularExpression(pattern: #"([a-z:_-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#, options: .caseInsensitive)

    init(html: String, at page: URL) {
        var found: [String: [URL]] = [:], touch: [(size: Int, url: URL)] = [], small: [(size: Int, url: URL)] = []
        let all = html as NSString
        for match in Self.tag.matches(in: html, range: NSRange(location: 0, length: all.length)) {
            let inside = all.substring(with: match.range(at: 2)), text = inside as NSString
            var have: [String: String] = [:]
            for one in Self.attribute.matches(in: inside, range: NSRange(location: 0, length: text.length)) {
                guard let value = (2...4).map({ one.range(at: $0) }).first(where: { $0.location != NSNotFound }) else { continue }
                let name = text.substring(with: one.range(at: 1)).lowercased()
                if have[name] == nil { have[name] = text.substring(with: value) }
            }
            if all.substring(with: match.range(at: 1)).lowercased() == "meta" {
                guard let name = (have["property"] ?? have["name"] ?? have["itemprop"])?.lowercased(), let url = Self.url(have["content"], page) else { continue }
                found[name, default: []].append(url)
            } else {
                let kinds = Set((have["rel"] ?? "").lowercased().split(whereSeparator: \.isWhitespace).map(String.init))
                guard !kinds.isEmpty, let url = Self.url(have["href"], page) else { continue }
                if kinds.contains("image_src") { found["image_src", default: []].append(url) }
                let size = Int((have["sizes"] ?? "").lowercased().prefix { $0.isNumber }) ?? 0
                if kinds.contains("apple-touch-icon") || kinds.contains("apple-touch-icon-precomposed") {
                    touch.append((size, url))
                } else if kinds.contains("icon"), url.pathExtension.lowercased() != "svg", have["type"]?.lowercased().contains("svg") != true {
                    small.append((size, url))
                }
            }
        }
        pictures = Self.once(["og:image:secure_url", "og:image", "og:image:url", "twitter:image", "twitter:image:src", "image_src", "image"].flatMap { found[$0] ?? [] })
        let usual = ["/apple-touch-icon.png", "/favicon.ico"].compactMap { URL(string: $0, relativeTo: page)?.absoluteURL }
        icons = Self.once(touch.sorted { $0.size > $1.size }.map(\.url) + small.filter { $0.size >= 48 }.sorted { $0.size > $1.size }.map(\.url)
            + usual.prefix(1) + small.filter { $0.size < 48 }.sorted { $0.size > $1.size }.map(\.url) + usual.suffix(1))
        // Sent on to a gate: its picture says nothing about the page that was kept.
        let gates: Set<String> = ["login", "signin", "auth", "agecheck", "ageauth", "ageverification"]
        let steps = page.path.lowercased().split(separator: "/").map { String($0.split(separator: ".").first ?? "").filter { $0 != "-" && $0 != "_" } }
        if steps.contains(where: gates.contains) { pictures = [] }
    }

    private static func once(_ urls: [URL]) -> [URL] {
        var seen: Set<String> = []
        return urls.filter { seen.insert($0.absoluteString).inserted }
    }

    private static func url(_ text: String?, _ page: URL) -> URL? {
        guard var text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        for (sign, plain) in ["&#x2f;": "/", "&#47;": "/", "&#x3a;": ":", "&#58;": ":", "&#x3d;": "=", "&#61;": "=", "&#38;": "&", "&#038;": "&", "&#x26;": "&", "&amp;": "&"] {
            text = text.replacingOccurrences(of: sign, with: plain, options: .caseInsensitive)
        }
        guard let url = URL(string: text, relativeTo: page)?.absoluteURL, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    /// Whose turn it is: many sites side by side, each of them only a little at a time.
    struct Line<Item> {
        private var waiting: [(host: String, items: [Item])] = []
        private var active: [String: Int] = [:]
        private let each: Int
        private(set) var left = 0

        init(_ items: [Item], each: Int, host: (Item) -> String) {
            self.each = each
            var at: [String: Int] = [:]
            for item in items {
                let host = host(item)
                if let i = at[host] { waiting[i].items.append(item) } else { at[host] = waiting.count; waiting.append((host, [item])) }
            }
            for i in waiting.indices { waiting[i].items.reverse() }
            left = items.count
        }

        var isBusy: Bool { active.values.contains { $0 > 0 } }

        /// Nil: nothing now. `isBusy` or `left` tell if there will be.
        mutating func next() -> (host: String, item: Item)? {
            guard let i = waiting.firstIndex(where: { active[$0.host, default: 0] < each }) else { return nil }
            var one = waiting.remove(at: i)
            let item = one.items.removeLast()
            left -= 1
            active[one.host, default: 0] += 1
            // To the end: the others come first.
            if !one.items.isEmpty { waiting.append(one) }
            return (one.host, item)
        }

        mutating func done(_ host: String) { active[host, default: 1] -= 1 }

        mutating func putBack(_ item: Item, of host: String) {
            if let i = waiting.firstIndex(where: { $0.host == host }) { waiting[i].items.append(item) } else { waiting.append((host, [item])) }
            left += 1
        }

        /// The site wants to be left alone. How many are dropped by that.
        mutating func drop(_ host: String) -> Int {
            guard let i = waiting.firstIndex(where: { $0.host == host }) else { return 0 }
            let count = waiting.remove(at: i).items.count
            left -= count
            return count
        }
    }
}
