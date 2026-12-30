import Combine
import CryptoKit
import SwiftUI
import UIKit
import WebKit

enum Theme: String, Codable, CaseIterable, Identifiable {
    case light, dark, system
    var id: String { rawValue }
    var name: String {
        switch self {
        case .light: return "ライト"
        case .dark: return "ダーク"
        case .system: return "OSに合わせる"
        }
    }
    var style: UIUserInterfaceStyle {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .system: return .unspecified
        }
    }
}

struct Profile: Codable, Identifiable, Equatable {
    static let mainID = "main"
    var id: String
    var name: String
    var tone = Tone.plain
    var locked = false
    /// What sites keep for this profile. The everyday profile uses the app's ordinary store.
    var store: UUID?
    var inCloud = true

    static let main = Profile(id: mainID, name: "普段")
    var isMain: Bool { id == Self.mainID }
}

/// What all profiles share: nothing in here says what was looked at.
struct AppState: Codable, Equatable {
    var theme = Theme.light
    var install = UUID()
    var profiles = [Profile.main]
}

/// The profiles, which of them are open, and when a locked one closes again.
@MainActor
final class Profiles: ObservableObject {
    static let lockAfter: TimeInterval = 30 * 60

    @Published private(set) var state: AppState { didSet { saveState() } }
    @Published private(set) var currentID = Profile.mainID
    /// The screen shows another browser now.
    let switched = PassthroughSubject<Void, Never>()
    let cloud: CloudCopy

    private let root: URL
    private let testing: Bool
    private var open: [String: Browser] = [:]
    /// When each open profile was used last.
    private var used: [String: Date] = [:]
    private var timer: Timer?

    init(root: URL, testing: Bool) {
        self.root = root
        self.testing = testing
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("app.json")
        let loaded = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(AppState.self, from: $0) }
        state = loaded ?? AppState()
        cloud = CloudCopy(install: (loaded ?? AppState()).install, on: !testing)
        if loaded == nil {
            // An unreadable list must not hide the profiles for good.
            if FileManager.default.fileExists(atPath: file.path) {
                try? FileManager.default.moveItem(at: file, to: root.appendingPathComponent("unreadable-\(Int(Date().timeIntervalSince1970))-app.json"))
            }
            cloud.install = state.install
            saveState()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkLock() } }
        if !testing { removeForgottenStores() }
    }

    private func saveState() {
        if let data = try? JSONEncoder().encode(state) { try? data.write(to: root.appendingPathComponent("app.json"), options: .atomic) }
    }

    // MARK: Looking things up

    var theme: Theme {
        get { state.theme }
        set { state.theme = newValue }
    }
    var list: [Profile] { state.profiles }
    func profile(_ id: String) -> Profile? { state.profiles.first { $0.id == id } }
    var current: Profile { profile(currentID) ?? .main }
    /// Neither locked nor waiting for its password.
    func isOpen(_ id: String) -> Bool { profile(id)?.locked == false || open[id] != nil }

    var browser: Browser { browser(for: current, key: nil)! }

    private func folder(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    private func browser(for profile: Profile, key: SymmetricKey?) -> Browser? {
        if let known = open[profile.id] { return known }
        guard !profile.locked || key != nil else { return nil }
        let new = Browser(vault: Vault(folder: folder(profile.id), key: key), sites: sites(of: profile), isLocked: profile.locked)
        new.onSave = { [weak self] in self?.cloudSoon(profile.id) }
        open[profile.id] = new
        used[profile.id] = Date()
        if profile.locked { leaveSitesOutOfBackup(profile) }
        return new
    }

    private func sites(of profile: Profile) -> WKWebsiteDataStore { profile.store.map { WKWebsiteDataStore(forIdentifier: $0) } ?? .default() }

    // MARK: Going in and out

    /// Shows a profile that is open or has no password. False: its password is needed first.
    @discardableResult
    func enter(_ id: String) -> Bool {
        guard let profile = profile(id), browser(for: profile, key: nil) != nil else { return false }
        used[id] = Date()
        guard id != currentID else { return true }
        open[currentID]?.saveNow()
        // A locked one keeps its place until it locks, and is then gone with it.
        if let left = open[currentID], !left.isLocked { left.forgetPlace() }
        currentID = id
        switched.send()
        return true
    }

    /// How long to wait after wrong passwords, in seconds.
    func wait(_ id: String) -> Int {
        max(0, Int(UserDefaults.standard.double(forKey: "wait-" + id) - Date().timeIntervalSince1970))
    }

    private func count(_ id: String, right: Bool) {
        let defaults = UserDefaults.standard, key = "wrong-" + id
        guard !right else { defaults.removeObject(forKey: key); defaults.removeObject(forKey: "wait-" + id); return }
        let wrong = defaults.integer(forKey: key) + 1
        defaults.set(wrong, forKey: key)
        if wrong >= 5 { defaults.set(Date().timeIntervalSince1970 + min(3600, 30 * pow(2, Double(wrong - 5))), forKey: "wait-" + id) }
    }

    enum Entry { case done, wrong, waiting(Int), noKey }

    func unlock(_ id: String, password: String) async -> Entry {
        guard let profile = profile(id) else { return .noKey }
        if wait(id) > 0 { return .waiting(wait(id)) }
        guard let secret = Keychain.secret(id) else { return .noKey }
        let right = await Task.detached(priority: .userInitiated) { secret.password.matches(password) }.value
        count(id, right: right)
        guard right else { return wait(id) > 0 ? .waiting(wait(id)) : .wrong }
        _ = browser(for: profile, key: secret.sealing)
        enter(id)
        return .done
    }

    func lock(_ id: String) {
        guard profile(id)?.locked == true, let browser = open[id] else { return }
        browser.shutDown()
        open[id] = nil
        if currentID == id {
            currentID = Profile.mainID
            switched.send()
        }
    }

    /// The person touched the screen.
    func touched() { used[currentID] = Date() }

    private func idle(_ id: String) -> TimeInterval { Date().timeIntervalSince(used[id] ?? .distantPast) }
    private var openLocked: [String] { open.keys.filter { profile($0)?.locked == true } }

    /// The clock may have run while the app slept.
    func checkLock() {
        for id in openLocked where idle(id) >= 60 {
            Task {
                // Watching or listening counts as using.
                if await open[id]?.isPlaying() == true { used[id] = Date() }
                if idle(id) >= Self.lockAfter { lock(id) }
            }
        }
    }

    /// Back on screen: what is too old must be gone before it can be seen.
    func returned() {
        for id in openLocked where idle(id) >= Self.lockAfter { lock(id) }
    }

    func saveNow() {
        open.values.forEach { $0.saveNow() }
        for id in open.keys { mirror(id) }
    }

    // MARK: Making and changing

    /// nil password: a profile without a lock.
    func add(name: String, tone: Tone, password: String?, google: String? = nil) async -> Profile? {
        var new = Profile(id: UUID().uuidString, name: name, tone: tone, locked: password != nil, store: UUID())
        if new.name.trimmingCharacters(in: .whitespaces).isEmpty { new.name = "プロフィール \(list.count + 1)" }
        if let password {
            var secret = await Task.detached { ProfileSecret(password: password) }.value
            secret.google = google
            guard Keychain.keep(secret, new.id) else { return nil }
            state.profiles.append(new)
            _ = browser(for: new, key: secret.sealing)
        } else {
            state.profiles.append(new)
        }
        return new
    }

    func update(_ id: String, _ change: (inout Profile) -> Void) {
        guard let i = state.profiles.firstIndex(where: { $0.id == id }) else { return }
        let before = state.profiles[i]
        change(&state.profiles[i])
        let after = state.profiles[i]
        if before.inCloud != after.inCloud { if after.inCloud { mirror(id) } else { cloud.forget(id, everywhere: false) } }
        cloud.note(state.profiles)
    }

    func delete(_ id: String) {
        guard id != Profile.mainID, let profile = profile(id) else { return }
        if currentID == id { enter(Profile.mainID) }
        open[id]?.shutDown()
        open[id] = nil
        state.profiles.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: folder(id))
        Keychain.forget(id)
        count(id, right: true)
        cloud.forget(id, everywhere: true)
        cloud.note(state.profiles)
        if let store = profile.store {
            // Its web views must be gone first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                Self.wakeWebKit()
                WKWebsiteDataStore.remove(forIdentifier: store) { _ in }
            }
        }
    }

    /// The calls about all stores crash now and then if they are the first use of WebKit: they do not set it up
    /// themselves (https://developer.apple.com/forums/thread/822262). Making any store does.
    private static func wakeWebKit() { _ = WKWebsiteDataStore.default() }

    /// Stores whose removal did not finish the last time.
    private func removeForgottenStores() {
        Self.wakeWebKit()
        WKWebsiteDataStore.fetchAllDataStoreIdentifiers { [weak self] found in
            MainActor.assumeIsolated {
                guard let self else { return }
                let used = Set(self.list.compactMap(\.store))
                for store in found where !used.contains(store) { WKWebsiteDataStore.remove(forIdentifier: store) { _ in } }
            }
        }
    }

    /// Sites' own data cannot be sealed by the app, so a locked profile's stays out of the backup.
    private func leaveSitesOutOfBackup(_ profile: Profile) {
        guard let store = profile.store else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            let web = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("WebKit")
            guard let all = FileManager.default.enumerator(at: web, includingPropertiesForKeys: nil) else { return }
            for case var url as URL in all where url.lastPathComponent.caseInsensitiveCompare(store.uuidString) == .orderedSame {
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? url.setResourceValues(values)
                all.skipDescendants()
            }
        }
    }

    // MARK: Passwords

    func changePassword(_ id: String, to password: String) async -> Bool {
        guard var secret = Keychain.secret(id) else { return false }
        secret.password = await Task.detached { PasswordHash(password) }.value
        count(id, right: true)
        return Keychain.keep(secret, id)
    }

    func isRight(_ password: String, for id: String) async -> Bool {
        guard let secret = Keychain.secret(id) else { return false }
        return await Task.detached { secret.password.matches(password) }.value
    }

    func hasGoogle(_ id: String) -> Bool { Keychain.secret(id)?.google != nil }
    func hasCode(_ id: String) -> Bool { Keychain.secret(id)?.code != nil }

    func setGoogle(_ id: String, _ subject: String?) -> Bool {
        guard var secret = Keychain.secret(id) else { return false }
        secret.google = subject
        return Keychain.keep(secret, id)
    }

    func isGoogle(_ subject: String, of id: String) -> Bool { Keychain.secret(id)?.google == subject }

    /// Makes a recovery code. It is shown once; only something to compare with is kept.
    func makeCode(_ id: String) async -> String? {
        guard var secret = Keychain.secret(id) else { return nil }
        let code = ProfileSecret.newCode()
        secret.code = await Task.detached { PasswordHash(ProfileSecret.tidy(code: code)) }.value
        return Keychain.keep(secret, id) ? code : nil
    }

    func isCode(_ code: String, of id: String) async -> Bool {
        guard wait(id) == 0, let hash = Keychain.secret(id)?.code else { return false }
        let right = await Task.detached { hash.matches(ProfileSecret.tidy(code: code)) }.value
        count(id, right: right)
        return right
    }

    // MARK: iCloud

    private var mirroring: [String: DispatchWorkItem] = [:]

    private func cloudSoon(_ id: String) {
        guard profile(id)?.inCloud == true, mirroring[id] == nil else { return }
        let item = DispatchWorkItem { [weak self] in self?.mirror(id) }
        mirroring[id] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: item)
    }

    private func mirror(_ id: String) {
        mirroring.removeValue(forKey: id)?.cancel()
        guard profile(id)?.inCloud == true else { return }
        cloud.mirror(folder(id), as: id)
        cloud.note(state.profiles)
    }

    /// Nothing in the everyday profile yet: a new phone, or a new installation.
    var isFresh: Bool { list.count == 1 && browser.library.bookmarks.isEmpty && browser.session.allTabs.allSatisfy { $0.url == nil } }

    /// Brings profiles back from a copy. What is here stays: bookmarks are added, profiles that are missing are put beside.
    func bringBack(_ copy: CloudCopy.Copy) async throws -> Int {
        let place = try await cloud.fetch(copy)
        defer { try? FileManager.default.removeItem(at: place) }
        var brought = 0
        for profile in copy.profiles {
            let from = place.appendingPathComponent(profile.id, isDirectory: true)
            guard FileManager.default.fileExists(atPath: from.path) else { continue }
            if profile.isMain {
                browser(for: self.profile(Profile.mainID) ?? .main, key: nil)?.takeIn(from)
                brought += 1
            } else if self.profile(profile.id) == nil {
                try? FileManager.default.removeItem(at: folder(profile.id))
                try FileManager.default.moveItem(at: from, to: folder(profile.id))
                state.profiles.append(profile)
                brought += 1
            }
        }
        cloud.note(state.profiles)
        return brought
    }

    // MARK: One file for a whole profile

    /// Everything of the profile on screen, except what sites keep (logins) and the history.
    func export(password: String) async throws -> URL {
        let browser = browser, profile = current
        browser.saveNow()
        let day = Date().formatted(.iso8601.year().month().day())
        let safe = profile.name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe) \(day).kamiprofile")
        let vault = browser.vault, list = try JSONEncoder().encode(profile)
        try await Task.detached(priority: .userInitiated) {
            // The files on their way to disk get there first.
            try await Task.sleep(nanoseconds: 700_000_000)
            let out = try ProfileFile.Writer(to: url, password: password)
            try out.add("profile.json", list)
            for name in Self.papers { if let data = vault.read(name) { try out.add(name, data) } }
            for part in Self.shelves {
                let vault = vault.inside(part)
                for name in vault.names where name.hasPrefix("tab-") == false { if let data = vault.read(name) { try out.add(part + "/" + name, data) } }
            }
            if profile.isMain {
                let folder = Browser.openDownloads
                for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !name.hasPrefix(".") {
                    let file = folder.appendingPathComponent(name)
                    if (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { try out.add("files/" + name, from: file) }
                }
            }
            try out.finish()
        }.value
        return url
    }

    nonisolated private static let papers = ["bookmarks.json", "session.json", "settings.json", "rules.json"]
    nonisolated private static let shelves = ["pictures", "shots", "kept", "downloads"]

    /// Puts an exported profile beside the others. A locked one opens with the password of the file.
    func importProfile(_ url: URL, password: String) async throws -> Profile {
        var new = Profile(id: UUID().uuidString, name: "", store: UUID())
        let home = folder(new.id)
        do {
            let (old, secret) = try await Task.detached(priority: .userInitiated) { () -> (Profile, ProfileSecret?) in
                var old: Profile?, secret: ProfileSecret?, vault: Vault?
                var name = "", data = Data()
                func put() throws {
                    defer { data = Data() }
                    guard !name.isEmpty else { return }
                    if name == "profile.json" {
                        let found = try JSONDecoder().decode(Profile.self, from: data)
                        old = found
                        if found.locked { secret = ProfileSecret(password: password) }
                        vault = Vault(folder: home, key: secret?.sealing)
                        return
                    }
                    guard let vault else { throw ProfileFile.Trouble.broken }
                    let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                    if parts.count == 1, Self.papers.contains(name) {
                        try vault.write(data, as: name)
                    } else if parts.count == 2, Self.shelves.contains(parts[0]) || parts[0] == "files", !parts[1].isEmpty, !parts[1].hasPrefix(".") {
                        if parts[0] == "files" {
                            try data.write(to: Browser.freeFile(parts[1], in: Browser.openDownloads))
                        } else {
                            try vault.inside(parts[0]).write(data, as: parts[1])
                        }
                    }
                }
                try ProfileFile.read(url, password: password) { next, piece in
                    if next != name { try put(); name = next }
                    data.append(piece)
                }
                try put()
                guard let old else { throw ProfileFile.Trouble.broken }
                return (old, secret)
            }.value
            new.name = old.isMain ? "普段（読み込み）" : old.name
            new.tone = old.tone
            new.locked = old.locked
            if let secret, !Keychain.keep(secret, new.id) { throw ProfileFile.Trouble.broken }
            state.profiles.append(new)
            return new
        } catch {
            try? FileManager.default.removeItem(at: home)
            throw error
        }
    }
}
