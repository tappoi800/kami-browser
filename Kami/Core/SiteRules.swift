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
struct OwnScript: Codable, Identifiable, Hashable {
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

    /// A script out of a file. Files made for extensions such as Tampermonkey say in their first lines what they are for.
    /// `notes`: what the person should know before it is kept.
    static func read(_ data: Data, name: String) -> (script: OwnScript, notes: [String])? {
        guard data.count < 3_000_000, var code = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .shiftJIS) else { return nil }
        if code.hasPrefix("\u{FEFF}") { code.removeFirst() }
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !code.contains("\0") else { return nil }
        var script = OwnScript(name: (name as NSString).deletingPathExtension, code: code), notes: [String] = [], places: [String] = []
        if let start = code.range(of: "==UserScript=="), let end = code.range(of: "==/UserScript=="), start.upperBound < end.lowerBound {
            for line in code[start.upperBound..<end.lowerBound].split(whereSeparator: \.isNewline) {
                let words = line.trimmingCharacters(in: CharacterSet(charactersIn: "/ \t")).split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
                guard words.count == 2 else { continue }
                let value = words[1].trimmingCharacters(in: .whitespaces)
                switch words[0] {
                case "@name": script.name = value
                case "@match", "@include": places.append(place(value))
                case "@require": notes.append("ほかのファイルも必要な作りなので、これだけでは動かないかもしれません。")
                default: break
                }
            }
        }
        let sites = Set(places)
        if sites.count == 1, let only = sites.first { script.site = only }
        if sites.count > 1 || sites == [""] { notes.append("対象のサイトを1つに決められませんでした。動かすサイトを入れてください。") }
        if code.range(of: #"\bGM[_.][a-zA-Z]"#, options: .regularExpression) != nil { notes.append("拡張機能アプリ専用の命令（GM_）を使っています。その部分は動きません。") }
        return (script, Array(NSOrderedSet(array: notes)) as? [String] ?? notes)
    }

    /// "*://*.example.com/*" is for example.com. Empty: cannot be told.
    private static func place(_ pattern: String) -> String {
        if pattern == "<all_urls>" || pattern == "*" { return "*" }
        guard let start = pattern.range(of: "://") else { return "" }
        var host = String(pattern[start.upperBound...].prefix { $0 != "/" })
        if host == "*" { return "*" }
        if host.hasPrefix("*.") { host.removeFirst(2) }
        return host.isEmpty || host.contains("*") ? "" : self.host(from: host)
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
