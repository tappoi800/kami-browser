import Foundation
import UIKit

/// Copies of bookmarks, their pictures and the open tabs in the person's own iCloud. Every installation
/// writes its own copy, so a new phone can never write over the copy it is about to bring back.
final class CloudCopy {
    struct Copy: Codable, Identifiable {
        var id: UUID
        var device: String
        var at: Date
        var profiles: [Profile]
    }

    enum Trouble: LocalizedError {
        case away
        var errorDescription: String? { "iCloudからまだ届いていません。Wi-Fiにつないで、少し待ってからもう一度試してください。" }
    }

    var install: UUID
    private let on: Bool
    private let queue = DispatchQueue(label: "cloud-copy", qos: .utility)
    private lazy var home: URL? = on ? FileManager.default.url(forUbiquityContainerIdentifier: nil)?.appendingPathComponent("Copies", isDirectory: true) : nil
    private let files = FileManager.default

    init(install: UUID, on: Bool) {
        self.install = install
        self.on = on
    }

    private var mine: URL? { home?.appendingPathComponent(install.uuidString, isDirectory: true) }

    /// Is iCloud there for this app?
    func isThere() async -> Bool { await withCheckedContinuation { done in queue.async { done.resume(returning: self.home != nil) } } }

    /// Makes the copy of a profile's folder like the folder. Sealed files stay sealed.
    @MainActor
    func mirror(_ folder: URL, as id: String) {
        guard on else { return }
        let task = UIApplication.shared.beginBackgroundTask()
        queue.async { [self] in
            defer { DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(task) } }
            guard let target = mine?.appendingPathComponent(id, isDirectory: true) else { return }
            try? files.createDirectory(at: target.appendingPathComponent("pictures"), withIntermediateDirectories: true)
            let pictures = ((try? files.contentsOfDirectory(atPath: folder.appendingPathComponent("pictures").path)) ?? [])
                .filter { $0.hasPrefix("mark-") || $0.hasPrefix("icon-") }
            for name in ["bookmarks.json", "session.json"] + pictures.map({ "pictures/" + $0 }) {
                let from = folder.appendingPathComponent(name), to = target.appendingPathComponent(name)
                guard let changed = date(from), changed > (date(to) ?? .distantPast), let data = try? Data(contentsOf: from) else { continue }
                write(data, to: to)
            }
            let known = Set(pictures)
            for name in names(in: target.appendingPathComponent("pictures")) where !known.contains(name) {
                remove(target.appendingPathComponent("pictures").appendingPathComponent(name))
            }
        }
    }

    /// Writes down which profiles the copy holds.
    @MainActor
    func note(_ profiles: [Profile]) {
        guard on else { return }
        let device = UIDevice.current.name
        queue.async { [self] in
            guard let mine else { return }
            try? files.createDirectory(at: mine, withIntermediateDirectories: true)
            let copy = Copy(id: install, device: device, at: Date(), profiles: profiles.filter(\.inCloud))
            if let data = try? JSONEncoder().encode(copy) { write(data, to: mine.appendingPathComponent("copy.json")) }
        }
    }

    func forget(_ profile: String, everywhere: Bool) {
        guard on else { return }
        queue.async { [self] in
            guard let home, let mine else { return }
            for copy in everywhere ? names(in: home).map({ home.appendingPathComponent($0) }) : [mine] { remove(copy.appendingPathComponent(profile)) }
        }
    }

    func forget(_ copy: Copy) {
        queue.async { [self] in if let home { remove(home.appendingPathComponent(copy.id.uuidString)) } }
    }

    /// Copies of other installations, newest first.
    func copies() async -> [Copy] {
        await withCheckedContinuation { done in
            queue.async { [self] in
                guard let home else { return done.resume(returning: []) }
                let found = names(in: home).filter { $0 != install.uuidString }.compactMap { name -> Copy? in
                    read(home.appendingPathComponent(name).appendingPathComponent("copy.json")).flatMap { try? JSONDecoder().decode(Copy.self, from: $0) }
                }
                done.resume(returning: found.sorted { $0.at > $1.at })
            }
        }
    }

    /// Brings a copy to a folder on this device. The caller removes it.
    func fetch(_ copy: Copy) async throws -> URL {
        let place = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        return try await withCheckedThrowingContinuation { done in
            queue.async { [self] in
                do {
                    guard let from = home?.appendingPathComponent(copy.id.uuidString) else { throw Trouble.away }
                    for profile in copy.profiles {
                        let source = from.appendingPathComponent(profile.id), target = place.appendingPathComponent(profile.id)
                        try files.createDirectory(at: target.appendingPathComponent("pictures"), withIntermediateDirectories: true)
                        for name in ["bookmarks.json", "session.json"] {
                            guard names(in: source).contains(name) else { continue }
                            guard let data = read(source.appendingPathComponent(name)) else { throw Trouble.away }
                            try data.write(to: target.appendingPathComponent(name))
                        }
                        for name in names(in: source.appendingPathComponent("pictures")) {
                            // A missing picture is no reason to go without the bookmarks.
                            if let data = read(source.appendingPathComponent("pictures").appendingPathComponent(name)) {
                                try data.write(to: target.appendingPathComponent("pictures").appendingPathComponent(name))
                            }
                        }
                    }
                    done.resume(returning: place)
                } catch {
                    try? files.removeItem(at: place)
                    done.resume(throwing: error)
                }
            }
        }
    }

    // MARK: Files that iCloud also touches

    private func date(_ url: URL) -> Date? { (try? files.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }

    /// Files that are not on this device yet appear as ".name.icloud".
    private func names(in folder: URL) -> [String] {
        ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap { name in
            if name.hasPrefix("."), name.hasSuffix(".icloud") { return String(name.dropFirst().dropLast(7)) }
            return name.hasPrefix(".") ? nil : name
        }
    }

    /// Waits for iCloud to bring the file if it is not here.
    private func read(_ url: URL) -> Data? {
        try? files.startDownloadingUbiquitousItem(at: url)
        var data: Data?, trouble: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &trouble) { data = try? Data(contentsOf: $0) }
        return data
    }

    private func write(_ data: Data, to url: URL) {
        var trouble: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &trouble) { try? data.write(to: $0, options: .atomic) }
    }

    private func remove(_ url: URL) {
        var trouble: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &trouble) { try? files.removeItem(at: $0) }
    }
}
