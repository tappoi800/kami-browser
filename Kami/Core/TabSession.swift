import Foundation

/// One tab. It keeps only what is needed to bring the page back; the web view lives in `WebPool`.
struct Tab: Codable, Identifiable, Equatable {
    var id = UUID()
    /// nil: an empty tab (only when nothing else is open).
    var url: URL?
    var title = ""
    /// The tab that "back" on the first page returns to.
    var opener: UUID?
    /// Strong block: this tab stays on the same site.
    var strongBlock = false
    /// Links may leave for other apps from this tab.
    var allowsApps = false
    /// When it was last looked at, or opened if nobody has yet. Nothing: from before 0.9.0.
    var seen: Date?

    var displayTitle: String {
        if !title.isEmpty { return title }
        return url?.host ?? url?.absoluteString ?? "新しいタブ"
    }
}

/// Tabs that belong together. A single tab is a group of one. The first tab is the parent.
struct TabGroup: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String?
    var tabs: [Tab]

    var displayName: String { name ?? tabs.first?.displayTitle ?? "" }
}

struct SavedPage: Codable, Equatable {
    var url: URL
    var title: String
}

/// A closed tab or group: its order and addresses only.
struct ClosedGroup: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var pages: [SavedPage]
    var closedAt: Date
    /// Many closed at once: where each stood, so that all come back as they were.
    var parts: [Part]?
    /// The tab that was in use, if it was among them.
    var current: UUID?

    struct Part: Codable, Equatable {
        var group: UUID
        var name: String?
        var index: Int
        var tabs: [Tab]
        var places: [Int]
    }
}

/// Every open tab, in order, with the rules for where tabs go. No UI and no web views in here.
struct TabSession: Codable, Equatable {
    private(set) var groups: [TabGroup]
    private(set) var currentID: UUID
    private(set) var closed: [ClosedGroup] = []
    /// The last tab opened from the current one while staying on it: the next goes after it.
    private var lastOpened: UUID?

    static let closedLimit = 50

    private enum CodingKeys: String, CodingKey { case groups, currentID, closed }

    init() {
        let tab = Tab()
        groups = [TabGroup(tabs: [tab])]
        currentID = tab.id
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        groups = try box.decode([TabGroup].self, forKey: .groups)
        currentID = try box.decode(UUID.self, forKey: .currentID)
        closed = try box.decodeIfPresent([ClosedGroup].self, forKey: .closed) ?? []
        tidy()
    }

    // MARK: Looking things up

    var allTabs: [Tab] { groups.flatMap(\.tabs) }
    var current: Tab { tab(currentID) ?? groups[0].tabs[0] }
    var currentGroup: TabGroup { group(of: currentID) ?? groups[0] }

    func tab(_ id: UUID?) -> Tab? {
        guard let id else { return nil }
        for group in groups { if let tab = group.tabs.first(where: { $0.id == id }) { return tab } }
        return nil
    }

    func group(of tab: UUID) -> TabGroup? { groups.first { $0.tabs.contains { $0.id == tab } } }
    func group(_ id: UUID) -> TabGroup? { groups.first { $0.id == id } }

    private func place(of tab: UUID) -> (group: Int, tab: Int)? {
        for (g, group) in groups.enumerated() {
            if let t = group.tabs.firstIndex(where: { $0.id == tab }) { return (g, t) }
        }
        return nil
    }

    mutating func update(_ id: UUID, _ change: (inout Tab) -> Void) {
        guard let at = place(of: id) else { return }
        change(&groups[at.group].tabs[at.tab])
    }

    // MARK: Opening

    mutating func select(_ id: UUID) {
        guard id != currentID, tab(id) != nil else { return }
        let now = Date()
        update(currentID) { $0.seen = now }
        update(id) { $0.seen = now }
        currentID = id
        lastOpened = nil
        dropEmptyTabs()
    }

    /// A tab born from the current page: right after it in its group, and after those opened just before.
    @discardableResult
    mutating func openFromCurrent(_ url: URL?, title: String = "") -> UUID {
        openFrom(currentID, url, title: title)
    }

    /// The same for the page of any tab (a page behind may open one).
    @discardableResult
    mutating func openFrom(_ parent: UUID, _ url: URL?, title: String = "") -> UUID {
        guard let at = place(of: parent) else { return openAtEnd(url, title: title) }
        let tab = Tab(url: url, title: title, opener: parent, seen: Date())
        var index = at.tab
        if parent == currentID, let last = lastOpened, let after = place(of: last),
           after.group == at.group, after.tab > index { index = after.tab }
        groups[at.group].tabs.insert(tab, at: index + 1)
        if parent == currentID { lastOpened = tab.id }
        return tab.id
    }

    /// Searches and bookmarks: a group of its own at the right end.
    @discardableResult
    mutating func openAtEnd(_ url: URL?, title: String = "") -> UUID {
        let tab = Tab(url: url, title: title, opener: current.url == nil ? nil : currentID, seen: Date())
        groups.append(TabGroup(tabs: [tab]))
        return tab.id
    }

    /// A whole folder, or a closed group: one group at the right end. Returns its first tab.
    @discardableResult
    mutating func openTogether(_ pages: [SavedPage], name: String?) -> UUID? {
        guard !pages.isEmpty else { return nil }
        var tabs = pages.map { Tab(url: $0.url, title: $0.title, seen: Date()) }
        tabs[0].opener = current.url == nil ? nil : currentID
        for i in tabs.indices.dropFirst() { tabs[i].opener = tabs[0].id }
        groups.append(TabGroup(name: tabs.count > 1 ? name : nil, tabs: tabs))
        return tabs[0].id
    }

    // MARK: Closing

    /// What undoing a closed tab needs.
    struct ClosedTab { var tab: Tab; var groupID: UUID; var index: Int; var wasCurrent: Bool }

    /// Closes one tab of a larger group. A tab alone in its group closes as a group.
    mutating func close(tab id: UUID) -> ClosedTab? {
        guard let at = place(of: id), groups[at.group].tabs.count > 1 else { return nil }
        let result = ClosedTab(tab: groups[at.group].tabs[at.tab], groupID: groups[at.group].id,
                               index: at.tab, wasCurrent: id == currentID)
        groups[at.group].tabs.remove(at: at.tab)
        if id == currentID {
            let left = groups[at.group].tabs
            currentID = left[min(at.tab, left.count - 1)].id
            lastOpened = nil
        }
        return result
    }

    mutating func restore(_ closed: ClosedTab) {
        if let g = groups.firstIndex(where: { $0.id == closed.groupID }) {
            groups[g].tabs.insert(closed.tab, at: min(closed.index, groups[g].tabs.count))
        } else {
            groups.append(TabGroup(tabs: [closed.tab]))
        }
        if closed.wasCurrent { currentID = closed.tab.id; lastOpened = nil }
    }

    /// Returns the entry kept in the recently closed list (nil when there was nothing to keep).
    @discardableResult
    mutating func close(group id: UUID, at date: Date = Date()) -> UUID? {
        guard let g = groups.firstIndex(where: { $0.id == id }) else { return nil }
        let group = groups.remove(at: g)
        let pages = group.tabs.compactMap { tab in tab.url.map { SavedPage(url: $0, title: tab.title) } }
        var entry: UUID?
        if !pages.isEmpty {
            let kept = ClosedGroup(name: group.displayName, pages: pages, closedAt: date)
            closed.insert(kept, at: 0)
            if closed.count > Self.closedLimit { closed.removeLast(closed.count - Self.closedLimit) }
            entry = kept.id
        }
        if group.tabs.contains(where: { $0.id == currentID }) {
            let opener = group.tabs.compactMap(\.opener).first { tab($0) != nil }
            currentID = opener ?? groups[safe: min(g, groups.count - 1)]?.tabs.first?.id ?? currentID
            lastOpened = nil
        }
        tidy()
        return entry
    }

    @discardableResult
    mutating func reopen(closed id: UUID) -> UUID? {
        guard let i = closed.firstIndex(where: { $0.id == id }) else { return nil }
        let entry = closed.remove(at: i)
        if let parts = entry.parts { 
            let first = putBack(parts)
            return entry.current ?? first
        }
        return openTogether(entry.pages, name: entry.name)
    }

    mutating func forgetClosed() { closed = [] }

    // MARK: Closing many

    /// All but those looked at last. `kept` are on the screen and count as the newest.
    func older(than count: Int, keeping kept: Set<UUID>) -> Set<UUID> {
        // Of two that nobody looked at since 0.9.0 the one further on in the list counts as newer.
        let order = allTabs.enumerated().filter { $0.element.url != nil }.sorted { a, b in
            let (x, y) = (kept.contains(a.element.id), kept.contains(b.element.id))
            if x != y { return x }
            let (s, t) = (a.element.seen ?? .distantPast, b.element.seen ?? .distantPast)
            return s != t ? s > t : a.offset > b.offset
        }
        return Set(order.dropFirst(max(count, kept.count)).map(\.element.id))
    }

    /// All but the groups these are in.
    func others(than kept: Set<UUID>) -> Set<UUID> {
        Set(groups.filter { group in !group.tabs.contains { kept.contains($0.id) } }.flatMap(\.tabs).filter { $0.url != nil }.map(\.id))
    }

    var allPages: Set<UUID> { Set(allTabs.filter { $0.url != nil }.map(\.id)) }

    /// Closes them as one entry of the recently closed list.
    mutating func close(tabs ids: Set<UUID>, at date: Date = Date()) -> UUID? {
        var parts: [ClosedGroup.Part] = []
        for (g, group) in groups.enumerated() {
            let going = group.tabs.enumerated().filter { ids.contains($0.element.id) && $0.element.url != nil }
            guard !going.isEmpty else { continue }
            parts.append(.init(group: group.id, name: group.name, index: g, tabs: going.map(\.element), places: going.map(\.offset)))
        }
        guard !parts.isEmpty else { return nil }
        let pages = parts.flatMap(\.tabs).compactMap { tab in tab.url.map { SavedPage(url: $0, title: tab.title) } }
        let kept = ClosedGroup(name: "まとめて消したタブ", pages: pages, closedAt: date, parts: parts, current: ids.contains(currentID) ? currentID : nil)
        closed.insert(kept, at: 0)
        if closed.count > Self.closedLimit { closed.removeLast(closed.count - Self.closedLimit) }
        let gone = Set(parts.flatMap(\.tabs).map(\.id))
        for g in groups.indices { groups[g].tabs.removeAll { gone.contains($0.id) } }
        lastOpened = nil
        tidy()
        return kept.id
    }

    /// From the front to the back: so each finds the place it had. Returns the first tab.
    private mutating func putBack(_ parts: [ClosedGroup.Part]) -> UUID? {
        for part in parts {
            if let g = groups.firstIndex(where: { $0.id == part.group }) {
                for (tab, place) in zip(part.tabs, part.places) { groups[g].tabs.insert(tab, at: min(place, groups[g].tabs.count)) }
            } else {
                groups.insert(TabGroup(id: part.group, name: part.name, tabs: part.tabs), at: min(part.index, groups.count))
            }
        }
        lastOpened = nil
        return parts.first?.tabs.first?.id
    }

    // MARK: Moving

    enum Dragged: Equatable { case tab(UUID), group(UUID) }
    enum Spot: Equatable { case tab(UUID), group(UUID) }
    enum Side: Equatable { case before, after, join }

    /// Moves a tab or a whole group next to, or into, another.
    mutating func move(_ item: Dragged, _ side: Side, _ spot: Spot) {
        let target: UUID
        switch spot {
        case .tab(let id): guard let g = group(of: id) else { return }; target = g.id
        case .group(let id): guard group(id) != nil else { return }; target = id
        }
        if case .tab(let id) = item, spot == .tab(id) { return }
        if case .group(let id) = item, id == target { return }

        let moving: TabGroup
        switch item {
        case .group(let id):
            guard let g = groups.firstIndex(where: { $0.id == id }) else { return }
            moving = groups.remove(at: g)
        case .tab(let id):
            guard let at = place(of: id) else { return }
            // A tab alone in its group cannot be put beside or into that same group.
            if groups[at.group].id == target, groups[at.group].tabs.count == 1 { return }
            moving = TabGroup(tabs: [groups[at.group].tabs.remove(at: at.tab)])
        }
        guard let g = groups.firstIndex(where: { $0.id == target }) else { return }
        switch spot {
        case .tab(let id) where side != .join:
            let t = groups[g].tabs.firstIndex { $0.id == id } ?? groups[g].tabs.count - 1
            groups[g].tabs.insert(contentsOf: moving.tabs, at: side == .after ? t + 1 : t)
        case _ where side == .join:
            groups[g].tabs.append(contentsOf: moving.tabs)
        default:
            groups.insert(moving, at: side == .after ? g + 1 : g)
        }
        lastOpened = nil
        tidy()
    }

    /// Takes a tab out of its group: it becomes a group of one right after it.
    mutating func detach(_ id: UUID) {
        guard let group = group(of: id), group.tabs.count > 1 else { return }
        move(.tab(id), .after, .group(group.id))
    }

    mutating func rename(group id: UUID, to name: String) {
        guard let g = groups.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        groups[g].name = trimmed.isEmpty ? nil : trimmed
    }

    // MARK: Keeping it whole

    /// An empty tab left behind goes away by itself.
    private mutating func dropEmptyTabs() {
        for g in groups.indices { groups[g].tabs.removeAll { $0.url == nil && $0.id != currentID } }
        tidy()
    }

    private mutating func tidy() {
        groups.removeAll { $0.tabs.isEmpty }
        if groups.isEmpty { groups = [TabGroup(tabs: [Tab()])] }
        if tab(currentID) == nil { currentID = groups[groups.count - 1].tabs[0].id; lastOpened = nil }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
