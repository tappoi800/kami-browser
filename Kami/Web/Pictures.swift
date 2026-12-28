import UIKit

/// Page pictures and site icons, on disk and briefly in memory.
final class Pictures {
    private let vault: Vault
    private let memory = NSCache<NSString, UIImage>()

    init(vault: Vault) {
        self.vault = vault
        memory.countLimit = 150
    }

    func holds(_ name: String) -> Bool { memory.object(forKey: name as NSString) != nil || vault.holds(name) }

    func image(_ name: String) -> UIImage? {
        if let image = memory.object(forKey: name as NSString) { return image }
        guard let image = vault.read(name).flatMap({ UIImage(data: $0) })?.preparingForDisplay() else { return nil }
        memory.setObject(image, forKey: name as NSString)
        return image
    }

    func save(_ image: UIImage, as name: String) {
        memory.setObject(image, forKey: name as NSString)
        let vault = vault
        DispatchQueue.global(qos: .utility).async {
            if let data = name.hasPrefix("icon") ? image.pngData() : image.jpegData(compressionQuality: 0.75) { try? vault.write(data, as: name) }
        }
    }

    /// A picture that is already in its file form.
    func keep(_ data: Data, as name: String) { try? vault.write(data, as: name) }

    func copy(_ from: String, to: String) { if let image = image(from) { save(image, as: to) } }

    func remove(_ name: String) {
        memory.removeObject(forKey: name as NSString)
        vault.remove(name)
    }

    /// Removes pictures nobody uses any more.
    func sweep(keeping names: Set<String>) { for name in vault.names where !names.contains(name) { vault.remove(name) } }

    static func tab(_ id: UUID) -> String { "tab-\(id.uuidString).jpg" }
    static func bookmark(_ id: UUID) -> String { "mark-\(id.uuidString).jpg" }
    static func icon(_ id: UUID) -> String { "icon-\(id.uuidString).png" }
}
