import CryptoKit
import Foundation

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
    var page: String { id.uuidString + ".webarchive" }
    var picture: String { id.uuidString + ".jpg" }
}

struct KeptFile: Codable, Identifiable {
    var id = UUID()
    var name: String
    var at = Date()
    var file: String { id.uuidString + ".file" }
}
