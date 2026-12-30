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
/// Folders lie in folders, as deep as wanted: each knows the one it is in. Files from before that have no parent.
struct Folder: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var parent: UUID?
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
    /// The folders right inside another, or the outermost ones. One whose parent is gone counts as outermost.
    func folders(in parent: UUID?) -> [Folder] {
        guard let parent else {
            let ids = Set(folders.map(\.id))
            return folders.filter { $0.parent.map { !ids.contains($0) } ?? true }
        }
        return folders.filter { $0.parent == parent }
    }

    /// Every folder with how deep it lies, each before what is in it.
    var outline: [(folder: Folder, depth: Int)] { outline(of: nil) }

    func outline(of top: UUID?) -> [(folder: Folder, depth: Int)] {
        let inside = Dictionary(grouping: folders.filter { $0.parent != nil }, by: { $0.parent! })
        var result: [(Folder, Int)] = []
        var waiting = (top.flatMap { folder($0) }.map { [$0] } ?? folders(in: nil)).reversed().map { ($0, 0) }
        while let (folder, depth) = waiting.popLast(), result.count <= folders.count {
            result.append((folder, depth))
            waiting += (inside[folder.id] ?? []).reversed().map { ($0, depth + 1) }
        }
        return result
    }

    /// 「数学 › 解析」
    func path(of id: UUID) -> String {
        var names: [String] = [], next = folder(id)
        while let now = next, names.count < 100 {
            names.insert(now.name, at: 0)
            next = now.parent.flatMap { folder($0) }
        }
        return names.joined(separator: " › ")
    }

    /// Every bookmark in a folder and all it holds, or everywhere.
    func everything(in top: UUID?) -> [Bookmark] {
        guard top != nil else { return bookmarks }
        let there = Set(outline(of: top).flatMap(\.folder.items))
        return bookmarks.filter { there.contains($0.id) }
    }

    /// All that lies in a folder and the folders in it, as one list: folder after folder from the top, each once, and what lies
    /// in the folder itself last, as on its own page. With the way to the folder where it stands, seen from the first one.
    func gathered(in top: UUID) -> [(mark: Bookmark, place: String)] {
        let inside = Dictionary(grouping: folders.filter { $0.parent != nil }, by: { $0.parent! })
        let byID = Dictionary(bookmarks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var result: [(Bookmark, String)] = [], had: Set<UUID> = [], been: Set<UUID> = []
        func take(_ folder: Folder, _ way: [String]) {
            guard been.insert(folder.id).inserted else { return }
            for one in inside[folder.id] ?? [] { take(one, way + [one.name]) }
            for id in folder.items { if let mark = byID[id], had.insert(id).inserted { result.append((mark, way.joined(separator: " › "))) } }
        }
        if let folder = folder(top) { take(folder, []) }
        return result
    }

    /// Bookmarks with all of the words in their title, address, note or folders, in a folder and all it holds, or everywhere.
    func find(_ typed: String, in top: UUID? = nil) -> [Bookmark] {
        func plain(_ text: String) -> String { text.precomposedStringWithCompatibilityMapping.lowercased() }
        let words = plain(typed).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        var names: [UUID: String] = [:]
        let there = outline(of: top).map(\.folder)
        for folder in there { folder.items.forEach { names[$0, default: ""] += " " + folder.name } }
        return bookmarks.filter { mark in
            guard let name = names[mark.id] else { return false }
            let text = plain([mark.title, mark.url.absoluteString.removingPercentEncoding ?? mark.url.absoluteString, mark.note, mark.summary, name].joined(separator: "\n"))
            return words.allSatisfy(text.contains)
        }
    }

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

    mutating func delete(bookmarks ids: Set<UUID>) {
        bookmarks.removeAll { ids.contains($0.id) }
        for f in folders.indices { folders[f].items.removeAll(where: ids.contains) }
    }

    /// Out of a folder and all it holds, or out of all folders, and into another.
    mutating func move(_ ids: [UUID], outOf top: UUID?, to folder: UUID) {
        let moving = Set(ids), from = Set(outline(of: top).map(\.folder.id))
        guard self.folder(folder) != nil else { return }
        for f in folders.indices where from.contains(folders[f].id) && folders[f].id != folder { folders[f].items.removeAll(where: moving.contains) }
        ids.forEach { put($0, in: folder) }
    }

    /// Makes a folder. A name in use beside it gets a number.
    mutating func addFolder(_ name: String, in parent: UUID? = nil) -> UUID {
        let folder = Folder(name: freeName(name, in: parent), parent: parent)
        folders.append(folder)
        return folder.id
    }

    /// Where a folder may go: not into itself or what it holds.
    func canMove(folder id: UUID, into parent: UUID?) -> Bool {
        id != Self.inboxID && folder(id) != nil && !outline(of: id).contains { $0.folder.id == parent }
    }

    mutating func move(folder id: UUID, into parent: UUID?) {
        guard canMove(folder: id, into: parent), let f = folders.firstIndex(where: { $0.id == id }), folders[f].parent != parent else { return }
        var moving = folders.remove(at: f)
        moving.name = freeName(moving.name, in: parent)
        moving.parent = parent
        folders.append(moving)
    }

    func freeName(_ name: String, in parent: UUID? = nil) -> String {
        let base = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let wanted = base.isEmpty ? "新しいフォルダ" : base
        var result = wanted, n = 2
        let beside = Set(folders(in: parent).map(\.name))
        while beside.contains(result) { result = "\(wanted) \(n)"; n += 1 }
        return result
    }

    mutating func rename(folder id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id != Self.inboxID, !name.isEmpty, let f = folders.firstIndex(where: { $0.id == id }),
              folders[f].name != name else { return }
        folders[f].name = freeName(name, in: folders[f].parent)
    }

    /// Deletes a folder. Bookmarks that were only in it move to 「あとで整理」, folders in it one step out.
    mutating func delete(folder id: UUID) {
        guard id != Self.inboxID, let f = folders.firstIndex(where: { $0.id == id }) else { return }
        let gone = folders.remove(at: f), items = gone.items
        for i in folders.indices where folders[i].parent == id {
            folders[i].parent = nil
            let name = folders[i].name, own = folders[i].id
            // Free of its own name while it looks for one.
            folders[i].name = ""
            let free = freeName(name, in: gone.parent)
            if let i = folders.firstIndex(where: { $0.id == own }) { folders[i].name = free; folders[i].parent = gone.parent }
        }
        items.forEach { settle($0) }
    }

    /// Among the folders of one place.
    mutating func moveFolders(in parent: UUID? = nil, from: IndexSet, to: Int) {
        var moved = folders(in: parent)
        let ids = Set(moved.map(\.id))
        moved.shift(from: from, to: to)
        var next = moved.makeIterator()
        for i in folders.indices where ids.contains(folders[i].id) { if let folder = next.next() { folders[i] = folder } }
    }

    mutating func moveItems(in folder: UUID, from: IndexSet, to: Int) {
        guard let f = folders.firstIndex(where: { $0.id == folder }) else { return }
        folders[f].items.shift(from: from, to: to)
    }

    /// Saves pages into a folder, after what it holds, in their order.
    mutating func save(_ pages: [SavedPage], in folder: UUID) {
        for page in pages { put(add(url: page.url, title: page.title), in: folder) }
    }

    // MARK: Another library, from iCloud or a file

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
        var homes: [UUID: UUID] = [:]
        for (folder, _) in other.outline {
            let parent = folder.parent.flatMap { homes[$0] }
            let home = folder.id == Self.inboxID ? Self.inboxID : place(folder.name, in: parent)
            homes[folder.id] = home
            folder.items.compactMap { ids[$0] }.forEach { put($0, in: home) }
        }
        ids.values.forEach { settle($0) }
        return new
    }

    /// The folder of this name there, made if there is none.
    private mutating func place(_ name: String, in parent: UUID?) -> UUID {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let there = folders(in: parent).first(where: { $0.name == name }) { return there.id }
        return addFolder(name, in: parent)
    }

    // MARK: Files to arrange elsewhere

    /// As the file has it: folders in folders, and the bookmarks in each.
    func plan(of top: UUID? = nil) -> BookmarkPlan {
        let marks = Dictionary(bookmarks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let inside = Dictionary(grouping: folders.filter { $0.parent != nil }, by: { $0.parent! })
        func item(_ folder: Folder, _ depth: Int) -> BookmarkPlan.Item {
            .folder(folder.name, (depth < 400 ? inside[folder.id] ?? [] : []).map { item($0, depth + 1) }
                + folder.items.compactMap { marks[$0] }.map { .mark(title: $0.title, url: $0.url, note: $0.note) })
        }
        return BookmarkPlan(items: (top.flatMap { folder($0) }.map { [$0] } ?? folders(in: nil)).map { item($0, 0) })
    }

    /// How many bookmarks here the plan does not name.
    func missing(in plan: BookmarkPlan) -> Int {
        let named = plan.addresses
        return bookmarks.filter { !named.contains($0.url.absoluteString) }.count
    }

    /// `anew`: the folders become those of the plan, and nothing else; a bookmark that the plan does not name goes to
    /// 「あとで整理」. Otherwise the folders here stay, and what the plan has is added; it leaves 「あとで整理」 for its folder.
    /// No bookmark is ever lost. Known ones keep their picture, note and date, and take the title that the plan gives them.
    /// Returns how many bookmarks were new.
    @discardableResult
    mutating func follow(_ plan: BookmarkPlan, anew: Bool) -> Int {
        var known = Dictionary(bookmarks.map { ($0.url.absoluteString, $0.id) }, uniquingKeysWith: { a, _ in a })
        var places = Dictionary(bookmarks.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        let origin = Dictionary((plan.origin?.bookmarks ?? []).map { ($0.url.absoluteString, $0) }, uniquingKeysWith: { a, _ in a })
        var named: Set<UUID> = [], filed: Set<UUID> = [], new = 0
        if anew {
            var inbox = folder(Self.inboxID) ?? Folder(id: Self.inboxID, name: "あとで整理")
            inbox.items = []
            inbox.parent = nil
            folders = [inbox]
        }
        var at = Dictionary(folders.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        var held = folders.map { Set($0.items) }
        var byName: [String: UUID] = [:]
        func key(_ name: String, _ parent: UUID?) -> String { (parent?.uuidString ?? "") + "/" + name }
        for (folder, _) in outline.reversed() { byName[key(folder.name, folder.parent)] = folder.id }

        func file(_ items: [BookmarkPlan.Item], _ home: UUID?) {
            for item in items {
                switch item {
                case .folder(let name, let inside):
                    let name = name.isEmpty ? "名前なし" : name
                    var id = home == nil && name == "あとで整理" ? Self.inboxID : byName[key(name, home)]
                    if id == nil {
                        let made = Folder(name: name, parent: home)
                        at[made.id] = folders.count
                        folders.append(made)
                        held.append([])
                        byName[key(name, home)] = made.id
                        id = made.id
                    }
                    file(inside, id)
                case .mark(let title, let url, let note):
                    let address = url.absoluteString
                    let id: UUID
                    if let there = known[address] { id = there } else {
                        var mark = origin[address] ?? Bookmark(url: url, title: title)
                        if places[mark.id] != nil { mark.id = UUID() }
                        if mark.title.isEmpty { mark.title = Address.shown(url) }
                        id = mark.id
                        known[address] = id
                        places[id] = bookmarks.count
                        bookmarks.append(mark)
                        new += 1
                    }
                    // Written down in several places: the first title counts.
                    if named.insert(id).inserted, let i = places[id] {
                        if !title.isEmpty { bookmarks[i].title = title }
                        if !note.isEmpty { bookmarks[i].note = note }
                    }
                    let folder = home ?? Self.inboxID
                    if folder != Self.inboxID { filed.insert(id) }
                    if let f = at[folder], held[f].insert(id).inserted { folders[f].items.append(id) }
                }
            }
        }
        file(plan.items, nil)

        // 「あとで整理」 holds what is in no other folder, or what the plan itself puts there.
        guard let inbox = at[Self.inboxID] else { return new }
        if !anew { folders[inbox].items.removeAll(where: filed.contains) }
        let housed = folders.reduce(into: Set<UUID>()) { $0.formUnion($1.items) }
        folders[inbox].items += bookmarks.map(\.id).filter { !housed.contains($0) }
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
