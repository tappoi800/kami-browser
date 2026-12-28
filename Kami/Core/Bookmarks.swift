import Foundation

/// A saved page. It does not change when the site does: title, words and picture stay as they were.
struct Bookmark: Codable, Identifiable, Equatable {
    var id = UUID()
    var url: URL
    var title: String
    var summary = ""
    var note = ""
    var created = Date()
}

/// A folder keeps the order of its bookmarks. A bookmark may be in several folders.
struct Folder: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var items: [UUID] = []
}

struct BookmarkLibrary: Codable, Equatable {
    /// 「あとで整理」: where a bookmark goes when no folder is chosen. It is always there.
    static let inboxID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    var version = 1
    private(set) var folders: [Folder]
    private(set) var bookmarks: [Bookmark]

    init() {
        folders = [Folder(id: Self.inboxID, name: "あとで整理")]
        bookmarks = []
    }

    func bookmark(_ id: UUID) -> Bookmark? { bookmarks.first { $0.id == id } }
    func bookmark(for url: URL?) -> Bookmark? { bookmarks.first { $0.url == url } }
    func folder(_ id: UUID) -> Folder? { folders.first { $0.id == id } }
    func folders(of bookmark: UUID) -> [Folder] { folders.filter { $0.items.contains(bookmark) } }

    func bookmarks(in folder: UUID) -> [Bookmark] {
        guard let folder = self.folder(folder) else { return [] }
        let byID = Dictionary(bookmarks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return folder.items.compactMap { byID[$0] }
    }

    /// Adds the page, or finds the bookmark it already has. It is in no folder yet: `settle` it after.
    mutating func add(url: URL, title: String, summary: String = "") -> UUID {
        if let known = bookmark(for: url) { return known.id }
        let new = Bookmark(url: url, title: title.isEmpty ? Address.shown(url) : title, summary: summary)
        bookmarks.append(new)
        return new.id
    }

    mutating func update(_ id: UUID, _ change: (inout Bookmark) -> Void) {
        guard let i = bookmarks.firstIndex(where: { $0.id == id }) else { return }
        change(&bookmarks[i])
    }

    mutating func put(_ bookmark: UUID, in folder: UUID) {
        guard self.bookmark(bookmark) != nil, let f = folders.firstIndex(where: { $0.id == folder }),
              !folders[f].items.contains(bookmark) else { return }
        folders[f].items.append(bookmark)
    }

    mutating func take(_ bookmark: UUID, outOf folder: UUID) {
        guard let f = folders.firstIndex(where: { $0.id == folder }) else { return }
        folders[f].items.removeAll { $0 == bookmark }
    }

    /// A bookmark in no folder goes to 「あとで整理」.
    mutating func settle(_ bookmark: UUID) {
        if folders(of: bookmark).isEmpty { put(bookmark, in: Self.inboxID) }
    }

    mutating func delete(bookmark id: UUID) {
        bookmarks.removeAll { $0.id == id }
        for f in folders.indices { folders[f].items.removeAll { $0 == id } }
    }

    /// Makes a folder. A name in use gets a number.
    mutating func addFolder(_ name: String) -> UUID {
        let folder = Folder(name: freeName(name))
        folders.append(folder)
        return folder.id
    }

    func freeName(_ name: String) -> String {
        let base = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let wanted = base.isEmpty ? "新しいフォルダ" : base
        var result = wanted, n = 2
        while folders.contains(where: { $0.name == result }) { result = "\(wanted) \(n)"; n += 1 }
        return result
    }

    mutating func rename(folder id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id != Self.inboxID, !name.isEmpty, let f = folders.firstIndex(where: { $0.id == id }),
              folders[f].name != name else { return }
        folders[f].name = freeName(name)
    }

    /// Deletes a folder. Bookmarks that were only in it move to 「あとで整理」.
    mutating func delete(folder id: UUID) {
        guard id != Self.inboxID, let f = folders.firstIndex(where: { $0.id == id }) else { return }
        let items = folders.remove(at: f).items
        items.forEach { settle($0) }
    }

    mutating func moveFolders(from: IndexSet, to: Int) { folders.shift(from: from, to: to) }

    mutating func moveItems(in folder: UUID, from: IndexSet, to: Int) {
        guard let f = folders.firstIndex(where: { $0.id == folder }) else { return }
        folders[f].items.shift(from: from, to: to)
    }

    /// Saves pages into a folder, after what it holds, in their order.
    mutating func save(_ pages: [SavedPage], in folder: UUID) {
        for page in pages { put(add(url: page.url, title: page.title), in: folder) }
    }

    // MARK: JSON

    func exported() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    static func read(_ data: Data) throws -> BookmarkLibrary {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(BookmarkLibrary.self, from: data)
    }

    /// Adds what an exported file holds. Nothing here is removed; same address and same folder name are merged.
    /// Returns how many bookmarks were new.
    @discardableResult
    mutating func merge(_ other: BookmarkLibrary) -> Int {
        var ids: [UUID: UUID] = [:], new = 0
        for item in other.bookmarks where ["http", "https"].contains(item.url.scheme?.lowercased() ?? "") {
            if let known = bookmark(for: item.url) { ids[item.id] = known.id; continue }
            var copy = item
            if bookmark(copy.id) != nil { copy.id = UUID() }
            bookmarks.append(copy)
            ids[item.id] = copy.id
            new += 1
        }
        for folder in other.folders {
            let home = folder.id == Self.inboxID ? Self.inboxID
                : folders.first { $0.name == folder.name }?.id ?? addFolder(folder.name)
            folder.items.compactMap { ids[$0] }.forEach { put($0, in: home) }
        }
        ids.values.forEach { settle($0) }
        return new
    }
}

extension Array {
    /// Same meaning as SwiftUI's `move(fromOffsets:toOffset:)`.
    mutating func shift(from: IndexSet, to: Int) {
        let moving = from.map { self[$0] }
        let before = from.filter { $0 < to }.count
        for i in from.reversed() { remove(at: i) }
        insert(contentsOf: moving, at: Swift.max(0, Swift.min(count, to - before)))
    }
}
