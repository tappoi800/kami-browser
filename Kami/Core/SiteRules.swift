import Foundation

/// A part of a page that the person removed. It stays away on that site until it is put back.
struct HiddenPart: Codable, Identifiable, Equatable {
    var id = UUID()
    var host: String
    var selector: String
    var words: String
    var at = Date()
}

/// The person's own JavaScript for a site.
struct OwnScript: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    /// "example.com" (with everything under it), or "*" for every site.
    var site = ""
    var code = ""
    var on = true

    /// What was typed as the site, brought to a host: addresses work too.
    static func host(from typed: String) -> String {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text == "*" { return text }
        let host = URL(string: text.contains("://") ? text : "https://" + text)?.host ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    func runs(on host: String) -> Bool { on && !site.isEmpty && (site == "*" || host == site || host.hasSuffix("." + site)) }
}

struct SiteRules: Codable, Equatable {
    var hidden: [HiddenPart] = []
    var scripts: [OwnScript] = []

    /// Selectors by host.
    var selectors: [String: [String]] { Dictionary(grouping: hidden, by: \.host).mapValues { $0.map(\.selector) } }
    func hidden(on url: URL?) -> [HiddenPart] { hidden.filter { $0.host == url?.host?.lowercased() } }
}
