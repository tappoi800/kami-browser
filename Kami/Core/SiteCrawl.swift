import Foundation

/// A page of a site as text: what the search inside a site looks through.
struct ReadPage {
    struct Link {
        var url: URL
        var text: String
        var nofollow = false
    }

    var url: URL
    var title: String
    /// The parts of the title come first: the site's own name in it counts like any line that is on every page.
    var lines: [String]
    var titleLines: Int
    var links: [Link]
    /// One for each line, to look for words in.
    let plain: [String]

    init(url: URL, title: String, lines: [String], links: [Link] = []) {
        let title = title.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = [title]
        for mark in [" | ", " - ", " – ", " — ", " : ", " » ", "|", "—"] { parts = parts.flatMap { $0.components(separatedBy: mark) } }
        parts = parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        self.url = url
        self.title = title
        titleLines = parts.count
        self.lines = parts + lines.map { $0.precomposedStringWithCompatibilityMapping }
        self.links = links
        plain = self.lines.map { $0.lowercased() }
    }
}

/// Which pages of one site to read, and in what order: those near the page on screen first.
struct SiteCrawl {
    static let mostKnown = 20_000

    let start: URL
    private(set) var isWide = false
    private var words: [String]
    private var known: Set<String>
    /// `twins`: pages of which one with another ending was found before. They often say the same, so they come last.
    private var hot: [ReadPage.Link] = [], cold: [ReadPage.Link] = [], twins: [ReadPage.Link] = [], later: [ReadPage.Link] = []
    private var paths: Set<String> = []
    private var found: [ReadPage.Link] = []
    /// Links that have all of the words in their own text: known before their pages are read.
    private(set) var named: [ReadPage.Link] = []
    var rules = RobotRules()

    init(start: URL, words: [String]) {
        self.start = start
        self.words = words
        known = [Self.key(start)]
    }

    var left: Int { hot.count + cold.count + twins.count }
    var hasMore: Bool { !isWide || left > 0 }

    /// `fromStart`: found on the page the search began on.
    mutating func add(_ links: [ReadPage.Link], fromStart: Bool) {
        for link in links where known.count < Self.mostKnown && Self.isSafe(link) && Self.isSameHost(link.url, start) && rules.allow(link.url) {
            let key = Self.key(link.url)
            guard known.insert(key).inserted else { continue }
            found.append(link)
            if hasAll(link) { named.append(link) }
            if isWide || fromStart { put(link) } else { later.append(link) }
        }
    }

    private func hasAll(_ link: ReadPage.Link) -> Bool {
        let text = link.text.precomposedStringWithCompatibilityMapping.lowercased()
        return !words.isEmpty && words.allSatisfy(text.contains)
    }

    private mutating func put(_ link: ReadPage.Link) {
        let text = (link.text + " " + (link.url.absoluteString.removingPercentEncoding ?? "")).precomposedStringWithCompatibilityMapping.lowercased()
        if words.contains(where: text.contains) { return hot.append(link) }
        let path = String(Self.key(link.url).prefix { $0 != "?" })
        if paths.insert(path).inserted { cold.append(link) } else { twins.append(link) }
    }

    /// Links that speak of the words themselves are read before the others.
    mutating func next() -> URL? {
        if !hot.isEmpty { return hot.removeFirst().url }
        if !cold.isEmpty { return cold.removeFirst().url }
        return twins.isEmpty ? nil : twins.removeFirst().url
    }

    mutating func putBack(_ url: URL) { if Self.isSameHost(url, start) { hot.insert(.init(url: url, text: ""), at: 0) } }

    /// It turned out to be this address: not to be read again.
    mutating func note(_ url: URL) { known.insert(Self.key(url)) }

    mutating func look(for words: [String]) {
        self.words = words
        named = found.filter(hasAll)
        let all = hot + cold + twins
        (hot, cold, twins, paths) = ([], [], [], [])
        all.forEach { put($0) }
    }

    /// From the links of one page on to the whole site.
    mutating func widen(with listed: [URL]) {
        guard !isWide else { return }
        isWide = true
        if let root = URL(string: "/", relativeTo: start)?.absoluteURL { add([.init(url: root, text: "")], fromStart: false) }
        later.forEach { put($0) }
        later = []
        add(listed.map { .init(url: $0, text: "") }, fromStart: false)
    }

    // MARK: Addresses

    static func host(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        return (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host) + (url.port.map { ":\($0)" } ?? "")
    }

    static func isSameHost(_ a: URL, _ b: URL) -> Bool { !host(a).isEmpty && host(a) == host(b) }

    /// The same page under addresses that differ only in what does not matter.
    static func key(_ url: URL) -> String {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url.absoluteString }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        let noise = ["fbclid", "gclid", "yclid", "_ga"]
        let query = (parts.percentEncodedQueryItems ?? []).filter { !$0.name.lowercased().hasPrefix("utm_") && !noise.contains($0.name.lowercased()) }
            .map { $0.name + "=" + ($0.value ?? "") }.joined(separator: "&")
        return host(url) + path + (query.isEmpty ? "" : "?" + query)
    }

    /// Nothing that ends a login, deletes, buys, or is no text. Following a link must never do something for the person.
    static func isSafe(_ link: ReadPage.Link) -> Bool {
        let url = link.url
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.user == nil,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return false }
        let path = parts.path.lowercased()
        let files = ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "svg", "ico", "bmp", "mp4", "m4v", "mov", "webm", "mp3", "m4a", "wav", "ogg",
                     "zip", "gz", "7z", "rar", "tar", "dmg", "exe", "msi", "apk", "ipa", "pkg", "iso", "css", "js", "json", "xml", "rss", "atom", "ics",
                     "csv", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "epub", "woff", "woff2", "ttf"]
        if files.contains((path as NSString).pathExtension) { return false }
        let squeezed = (path + "?" + (parts.query ?? "").lowercased()).filter { $0 != "-" && $0 != "_" }
        if ["logout", "signout", "logoff", "signoff", "unsubscribe", "withdrawal"].contains(where: squeezed.contains) { return false }
        let deeds: Set<String> = ["delete", "remove", "destroy", "cancel", "cart", "addtocart", "checkout", "buy", "purchase", "order", "vote", "like", "report",
                                  "edit", "purge", "rollback", "undo", "reset", "revoke", "disable", "approve", "reject", "send", "submit", "follow", "unfollow"]
        for piece in path.split(separator: "/") {
            let name = String(piece.split(separator: ".").first ?? "").filter { $0 != "-" && $0 != "_" }
            if deeds.contains(name) { return false }
        }
        let items = parts.queryItems ?? []
        // A link that carries a secret of the moment is there to do something.
        let secrets = ["sesskey", "token", "nonce", "csrf", "authenticity"]
        for item in items {
            let name = item.name.lowercased(), value = (item.value ?? "").lowercased().filter { $0 != "-" && $0 != "_" }
            if secrets.contains(where: name.contains) || deeds.contains(name) || deeds.contains(value) { return false }
            if ["action", "do", "cmd", "op"].contains(name), !["view", "show", "read", "list", "index", "detail", ""].contains(value) { return false }
        }
        if link.nofollow, !items.isEmpty { return false }
        let text = link.text.lowercased().filter { !$0.isWhitespace }
        let says = ["ログアウト", "サインアウト", "ログオフ", "退会", "解約", "削除", "購入", "注文する", "カートに", "キャンセルする", "logout", "signout", "delete", "unsubscribe"]
        return text.count > 16 || !says.contains(where: text.contains)
    }

    /// The addresses in a site's own list of its pages (sitemaps.org).
    static func listed(in text: String) -> (pages: [URL], lists: [URL]) {
        var found: [URL] = []
        var rest = text[...]
        while found.count < 5000, let open = rest.range(of: "<loc>"), let close = rest.range(of: "</loc>", range: open.upperBound..<rest.endIndex) {
            let one = rest[open.upperBound..<close.lowerBound].replacingOccurrences(of: "<![CDATA[", with: "").replacingOccurrences(of: "]]>", with: "")
                .replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)
            if let url = URL(string: one) { found.append(url) }
            rest = rest[close.upperBound...]
        }
        return text.contains("<sitemapindex") ? ([], found) : (found, [])
    }
}

/// What a site asks of programs that read page after page (robots.txt, RFC 9309).
struct RobotRules {
    private var rules: [(allow: Bool, path: String)] = []
    private(set) var pause: Double = 0
    private(set) var lists: [URL] = []

    init() {}

    init(_ text: String) {
        var isOurs = false, inNames = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch name {
            case "user-agent":
                if !inNames { isOurs = false }
                inNames = true
                if value == "*" { isOurs = true }
            case "sitemap":
                if let url = URL(string: value) { lists.append(url) }
            case "allow", "disallow":
                inNames = false
                if isOurs, !value.isEmpty { rules.append((name == "allow", value)) }
            case "crawl-delay":
                inNames = false
                if isOurs, let seconds = Double(value) { pause = min(max(seconds, 0), 10) }
            default: break
            }
        }
    }

    /// The longest rule that fits decides.
    func allow(_ url: URL) -> Bool {
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
        let path = (parts?.percentEncodedPath.isEmpty == false ? parts!.percentEncodedPath : "/") + (parts?.percentEncodedQuery.map { "?" + $0 } ?? "")
        var best = (length: -1, allow: true)
        for rule in rules where rule.path.utf8.count >= best.length && Self.fits(path, rule.path) {
            if rule.path.utf8.count > best.length || rule.allow { best = (rule.path.utf8.count, rule.allow) }
        }
        return best.allow
    }

    private static func fits(_ path: String, _ rule: String) -> Bool {
        let ends = rule.hasSuffix("$")
        let pieces = (ends ? String(rule.dropLast()) : rule).components(separatedBy: "*")
        guard path.hasPrefix(pieces[0]) else { return false }
        var rest = path.dropFirst(pieces[0].count)
        for (i, piece) in pieces.enumerated().dropFirst() where !piece.isEmpty {
            if ends, i == pieces.count - 1 { return rest.hasSuffix(piece) }
            guard let found = rest.range(of: piece) else { return false }
            rest = rest[found.upperBound...]
        }
        return !ends || rest.isEmpty || pieces.count > 1 && pieces.last == ""
    }
}

/// All pages of a site read so far, and where words stand in them.
struct SiteText {
    struct Hit: Identifiable {
        var id: String
        var url: URL
        var title: String
        /// The lines with the words, cut to what fits.
        var lines: [String]
        var count: Int
    }

    private var pages: [(key: String, page: ReadPage)] = []
    private var have: [String: Int] = [:]
    private var seen: [String: (count: Int, first: String)] = [:]

    var count: Int { pages.count }
    func has(_ key: String) -> Bool { have[key] != nil }
    func page(_ key: String) -> ReadPage? { have[key].map { pages[$0].page } }

    static func words(_ typed: String) -> [String] {
        typed.precomposedStringWithCompatibilityMapping.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// False: this very page was there already.
    @discardableResult
    mutating func add(_ page: ReadPage) -> Bool {
        let key = SiteCrawl.key(page.url)
        guard have[key] == nil else { return false }
        have[key] = pages.count
        pages.append((key, page))
        for line in Set(page.plain) { seen[line] = ((seen[line]?.count ?? 0) + 1, seen[line]?.first ?? key) }
        return true
    }

    /// Menus and the like stand on page after page: they count only on the first of them.
    private func isFrame(_ line: String, on key: String) -> Bool {
        guard let seen = seen[line], seen.first != key else { return false }
        return seen.count >= 4 && seen.count * 4 >= pages.count
    }

    /// Pages with all of the words, menus included, as far as the pages were looked through for them.
    private var candidates: (words: [String], upTo: Int, at: [Int]) = ([], 0, [])

    mutating func hits(for words: [String]) -> [Hit] {
        guard !words.isEmpty else { return [] }
        if candidates.words != words { candidates = (words, 0, []) }
        for i in candidates.upTo..<pages.count where words.allSatisfy({ word in pages[i].page.plain.contains { $0.contains(word) } }) { candidates.at.append(i) }
        candidates.upTo = pages.count
        return candidates.at.compactMap { hit(words, pages[$0].page, pages[$0].key) }
    }

    /// Where the words stand on a page, without the frame. Nil: not on it.
    private func hit(_ words: [String], _ page: ReadPage, _ key: String) -> Hit? {
        var missing = Set(words), found: [(line: Int, words: Int)] = []
        for (i, line) in page.plain.enumerated() {
            let here = words.filter { line.contains($0) }
            guard !here.isEmpty, !isFrame(line, on: key) else { continue }
            missing.subtract(here)
            found.append((i, here.count))
        }
        guard missing.isEmpty else { return nil }
        let inText = found.filter { $0.line >= page.titleLines }
        let best = inText.enumerated().sorted { ($1.element.words, $0.offset) < ($0.element.words, $1.offset) }.prefix(2).map(\.element.line).sorted()
        return Hit(id: key, url: page.url, title: page.title, lines: best.map { Self.cut(page.lines[$0], words) }, count: max(1, inText.count))
    }

    /// The part of a long line around the first word.
    static func cut(_ line: String, _ words: [String]) -> String {
        let first = words.compactMap { line.range(of: $0, options: .caseInsensitive)?.lowerBound }.min() ?? line.startIndex
        let from = line.index(first, offsetBy: -24, limitedBy: line.startIndex) ?? line.startIndex
        let to = line.index(first, offsetBy: 90, limitedBy: line.endIndex) ?? line.endIndex
        return (from > line.startIndex ? "…" : "") + line[from..<to] + (to < line.endIndex ? "…" : "")
    }
}
