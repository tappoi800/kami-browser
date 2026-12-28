import Foundation

struct Visit: Codable, Identifiable, Equatable {
    var id = UUID()
    var url: URL
    var title: String
    var at: Date
}

/// Pages seen, newest first.
struct History: Codable, Equatable {
    static let limit = 5000
    private(set) var visits: [Visit] = []

    mutating func add(url: URL, title: String, at date: Date = Date()) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        // Reloads and title changes of the page on top are one visit.
        if visits.first?.url == url {
            if !title.isEmpty { visits[0].title = title }
            visits[0].at = date
            return
        }
        visits.insert(Visit(url: url, title: title, at: date), at: 0)
        if visits.count > Self.limit { visits.removeLast(visits.count - Self.limit) }
    }

    mutating func remove(_ id: UUID) { visits.removeAll { $0.id == id } }
    mutating func clear() { visits = [] }

    /// Pages whose title or address holds the words, each address once.
    func matching(_ words: String, limit: Int) -> [Visit] {
        let words = words.trimmingCharacters(in: .whitespaces)
        var seen = Set<URL>(), result: [Visit] = []
        for visit in visits where result.count < limit {
            let hit = words.isEmpty || visit.title.localizedCaseInsensitiveContains(words)
                || visit.url.absoluteString.localizedCaseInsensitiveContains(words)
            if hit, seen.insert(visit.url).inserted { result.append(visit) }
        }
        return result
    }
}
