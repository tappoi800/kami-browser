import Foundation

/// Bookmarks in folders as they stand in a file that people arrange by hand:
/// `[{"folder": "数学", "items": [{"title": "…", "url": "https://…"}, {"folder": "解析", "items": []}]}]`
struct BookmarkPlan {
    indirect enum Item: Equatable {
        case folder(String, [Item])
        case mark(title: String, url: URL, note: String)
    }

    enum Trouble: LocalizedError {
        case noJSON(String), noBookmarks
        var errorDescription: String? {
            switch self {
            case .noJSON(let why): return "JSONとして読めませんでした。かっこやカンマが抜けていないか確かめてください。\(why)"
            case .noBookmarks: return "ブックマークもフォルダも見つかりませんでした。"
            }
        }
    }

    var items: [Item]
    /// Entries that are neither a folder nor a page on the web.
    var skipped = 0
    /// A file of the first form (one step of folders) also has dates, notes and the like.
    var origin: BookmarkLibrary?

    init(items: [Item]) { self.items = items }

    /// Each address once, however often it is written.
    var addresses: Set<String> {
        var found: Set<String> = []
        each { if case .mark(_, let url, _) = $0 { found.insert(url.absoluteString) } }
        return found
    }

    var folderCount: Int {
        var count = 0
        each { if case .folder = $0 { count += 1 } }
        return count
    }

    private func each(_ body: (Item) -> Void) {
        var waiting = items
        while let item = waiting.popLast() {
            body(item)
            if case .folder(_, let inside) = item { waiting += inside }
        }
    }

    // MARK: JSON

    init(_ data: Data) throws {
        let first = JSONDecoder()
        first.dateDecodingStrategy = .iso8601
        if let library = try? first.decode(BookmarkLibrary.self, from: data) {
            self = library.plan()
            origin = library
            return
        }
        let found: Any
        do { found = try JSONSerialization.jsonObject(with: data) } catch {
            // Copied out of a chat, there may be words or marks around it.
            guard let text = String(data: data, encoding: .utf8), let from = text.firstIndex(where: { $0 == "[" || $0 == "{" }),
                  let to = text.lastIndex(where: { $0 == "]" || $0 == "}" }), from < to,
                  let inner = try? JSONSerialization.jsonObject(with: Data(text[from...to].utf8)) else {
                let why = (error as NSError).userInfo["NSDebugDescription"] as? String
                throw Trouble.noJSON(why.map { "（\($0)）" } ?? "")
            }
            found = inner
        }
        items = []
        var skipped = 0
        func item(_ one: Any) -> [Item] {
            guard let one = one as? [String: Any] else { skipped += 1; return [] }
            func text(_ names: String...) -> String? { names.lazy.compactMap { one[$0] as? String }.first?.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let address = text("url") {
                guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false else { skipped += 1; return [] }
                return [.mark(title: text("title", "name") ?? "", url: url, note: text("note") ?? "")]
            }
            let inside = one["items"] as? [Any]
            guard inside != nil || one["folder"] is String else { skipped += 1; return [] }
            let items = (inside ?? []).flatMap(item)
            // A wrapping without a name is no folder.
            return text("folder", "name").map { [.folder($0, items)] } ?? items
        }
        items = (found as? [Any] ?? [found]).flatMap(item)
        self.skipped = skipped
        // An empty list would only take the folders away.
        guard !items.isEmpty else { throw Trouble.noBookmarks }
    }

    func json() throws -> Data {
        func value(_ item: Item) -> [String: Any] {
            switch item {
            case .folder(let name, let inside): return ["folder": name, "items": inside.map(value)]
            case .mark(let title, let url, let note):
                var one = ["title": title, "url": url.absoluteString]
                if !note.isEmpty { one["note"] = note }
                return one
            }
        }
        return try JSONSerialization.data(withJSONObject: items.map(value), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}
