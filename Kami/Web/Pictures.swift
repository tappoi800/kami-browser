import UIKit

/// Page pictures and site icons, on disk and briefly in memory.
final class Pictures {
    private let folder: URL
    private let memory = NSCache<NSString, UIImage>()

    init(folder: URL) {
        self.folder = folder
        memory.countLimit = 150
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func file(_ name: String) -> URL { folder.appendingPathComponent(name) }

    func image(_ name: String) -> UIImage? {
        if let image = memory.object(forKey: name as NSString) { return image }
        guard let image = UIImage(contentsOfFile: file(name).path)?.preparingForDisplay() else { return nil }
        memory.setObject(image, forKey: name as NSString)
        return image
    }

    func save(_ image: UIImage, as name: String) {
        memory.setObject(image, forKey: name as NSString)
        let file = file(name)
        DispatchQueue.global(qos: .utility).async {
            let data = name.hasPrefix("icon") ? image.pngData() : image.jpegData(compressionQuality: 0.75)
            try? data?.write(to: file, options: .atomic)
        }
    }

    func copy(_ from: String, to: String) { if let image = image(from) { save(image, as: to) } }

    func remove(_ name: String) {
        memory.removeObject(forKey: name as NSString)
        try? FileManager.default.removeItem(at: file(name))
    }

    /// Removes pictures nobody uses any more.
    func sweep(keeping names: Set<String>) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !names.contains(name) {
            try? FileManager.default.removeItem(at: file(name))
        }
    }

    static func tab(_ id: UUID) -> String { "tab-\(id.uuidString).jpg" }
    static func bookmark(_ id: UUID) -> String { "mark-\(id.uuidString).jpg" }
    static func icon(_ id: UUID) -> String { "icon-\(id.uuidString).png" }
}
