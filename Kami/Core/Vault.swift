import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// The files of one profile. With a key everything is sealed before it is written, so that a copy of
/// the files (in iCloud, in a backup) says nothing to anybody else.
struct Vault {
    let folder: URL
    let key: SymmetricKey?

    init(folder: URL, key: SymmetricKey? = nil) {
        self.folder = folder
        self.key = key
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func inside(_ name: String) -> Vault { Vault(folder: folder.appendingPathComponent(name, isDirectory: true), key: key) }
    func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
    func holds(_ name: String) -> Bool { FileManager.default.fileExists(atPath: file(name).path) }

    func read(_ name: String) -> Data? {
        guard let data = try? Data(contentsOf: file(name)) else { return nil }
        guard let key else { return data }
        return try? Self.open(data, with: key)
    }

    func write(_ data: Data, as name: String) throws {
        try (key.map { try Self.seal(data, with: $0) } ?? data).write(to: file(name), options: .atomic)
    }

    func remove(_ name: String) { try? FileManager.default.removeItem(at: file(name)) }
    var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }

    /// Leaves this folder out of the iPhone's own backup.
    func leaveOutOfBackup() {
        var url = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    static func seal(_ data: Data, with key: SymmetricKey, knowing more: Data = Data()) throws -> Data {
        try AES.GCM.seal(data, using: key, authenticating: more).combined!
    }

    static func open(_ data: Data, with key: SymmetricKey, knowing more: Data = Data()) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: more)
    }
}

/// Things kept one by one in a profile: whole-page pictures, saved pages, downloads. Not in iCloud, not in the backup.
@MainActor
final class Shelf<Item: Codable & Identifiable>: ObservableObject where Item.ID == UUID {
    @Published private(set) var items: [Item] = []
    let vault: Vault
    /// Taken out of the list, with the files still there: it can come back. Written down, so that the files go
    /// at the next start at the latest.
    private var leaving: [Item] = []

    init(_ vault: Vault) {
        self.vault = vault
        vault.leaveOutOfBackup()
        if let data = vault.read("list.json"), let list = try? JSONDecoder().decode([Item].self, from: data) { items = list }
        if let data = vault.read("leaving.json"), let list = try? JSONDecoder().decode([Item].self, from: data) {
            list.filter { old in !items.contains { $0.id == old.id } }.forEach(erase)
            vault.remove("leaving.json")
        }
    }

    /// Newest first. The files must be written before.
    func add(_ item: Item) throws {
        items.insert(item, at: 0)
        do { try save() } catch { items.removeFirst(); throw error }
    }

    /// Takes them out. The files stay until `forget`, or until the next start.
    /// What comes back puts them where they were.
    func remove(_ gone: [Item]) -> () -> Void {
        // Counted from the end, because new ones come in at the front.
        let places = gone.compactMap { item in items.firstIndex { $0.id == item.id }.map { (item, items.count - $0) } }
        guard !places.isEmpty else { return {} }
        let ids = Set(places.map { $0.0.id })
        items.removeAll { ids.contains($0.id) }
        leaving += places.map { $0.0 }
        try? save()
        return { [weak self] in
            guard let self else { return }
            for (item, place) in places.sorted(by: { $0.1 < $1.1 }) where leaving.contains(where: { $0.id == item.id }) {
                leaving.removeAll { $0.id == item.id }
                items.insert(item, at: max(0, items.count + 1 - place))
            }
            try? save()
        }
    }

    /// Deletes the files of those that did not come back.
    func forget(_ gone: [Item]) {
        let ids = Set(gone.map(\.id))
        leaving.filter { ids.contains($0.id) }.forEach(erase)
        leaving.removeAll { ids.contains($0.id) }
        try? save()
    }

    /// Puts a newer one in the same place. Its files must be written before.
    func replace(_ item: Item) throws {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return try add(item) }
        let old = items[i]
        items[i] = item
        do { try save() } catch { items[i] = old; throw error }
    }

    private func erase(_ item: Item) {
        for name in vault.names where name.hasPrefix(item.id.uuidString) { vault.remove(name) }
    }

    private func save() throws {
        try vault.write(JSONEncoder().encode(items), as: "list.json")
        if leaving.isEmpty { vault.remove("leaving.json") } else { try vault.write(JSONEncoder().encode(leaving), as: "leaving.json") }
    }
}

struct WholeShot: Codable, Identifiable {
    var id = UUID()
    var url: URL
    var title: String
    var at = Date()
    /// Long pages are cut into several pictures.
    var parts: Int
    func name(_ part: Int) -> String { "\(id.uuidString)-\(part).jpg" }
}

struct KeptPage: Codable, Identifiable {
    var id = UUID()
    var url: URL
    var title: String
    var at = Date()
    /// Pages saved together as a group.
    var set: UUID?
    var setName: String?
    /// Pictures that could not be kept. Nothing here: saved before 0.3.0, when nobody counted.
    var missing: Int?
    /// The page whose links lead here. Only that one stands in the list.
    var parent: UUID?
    /// The addresses of the links that lead here, where the site passed them on to another one.
    var links: [String]?
    /// A file such as a PDF, kept as it came: its ending.
    var form: String?
    var page: String { id.uuidString + (form.map { "-file." + $0 } ?? ".webarchive") }
    var picture: String { id.uuidString + ".jpg" }

    static func plain(_ url: URL) -> String { url.absoluteString.components(separatedBy: "#")[0] }
    func leads(to address: String) -> Bool { Self.plain(url) == address || links?.contains(address) == true }

    /// The ending a file is kept with, from its name or else from what the site said about it.
    static func form(name: String, type: String) -> String {
        let ending = (name as NSString).pathExtension.lowercased()
        if (1...8).contains(ending.count), ending.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) { return ending }
        return UTType(mimeType: type)?.preferredFilenameExtension ?? "dat"
    }
}

/// A link on a page.
struct KeptLink: Codable, Equatable {
    var url: URL
    var title: String
}

/// Links that are being kept, written down: iOS may end the app before all are done.
struct Unfinished: Codable, Equatable, Identifiable {
    var id = UUID()
    var root: UUID
    var links: [KeptLink]

    private static let file = "unfinished.json"

    static func all(in vault: Vault) -> [Unfinished] {
        vault.read(file).flatMap { try? JSONDecoder().decode([Unfinished].self, from: $0) } ?? []
    }

    static func change(in vault: Vault, _ body: (inout [Unfinished]) -> Void) {
        var all = all(in: vault)
        body(&all)
        all.removeAll { $0.links.isEmpty }
        if all.isEmpty { vault.remove(file) } else if let data = try? JSONEncoder().encode(all) { try? vault.write(data, as: file) }
    }
}

extension Array where Element == KeptPage {
    /// Those that stand in the list by themselves.
    var roots: [KeptPage] {
        let ids = Set(map(\.id))
        return filter { page in page.parent.map { !ids.contains($0) } ?? true }
    }
    func root(of page: KeptPage) -> UUID { page.parent.flatMap { id in contains { $0.id == id } ? id : nil } ?? page.id }
    /// Those kept from the links of a page, in the order they came in.
    func inside(_ id: UUID) -> [KeptPage] { filter { $0.parent == id }.reversed() }

    /// What a link leads to: something of the same family first, then of the same group.
    func leading(to url: URL, from page: KeptPage?) -> KeptPage? {
        let address = KeptPage.plain(url), all = filter { $0.leads(to: address) }
        guard let page else { return all.first }
        let home = root(of: page)
        return all.first { root(of: $0) == home } ?? all.first { $0.set != nil && $0.set == page.set } ?? all.first
    }
}

struct KeptFile: Codable, Identifiable {
    var id = UUID()
    var name: String
    var at = Date()
    var file: String { id.uuidString + ".file" }
}
