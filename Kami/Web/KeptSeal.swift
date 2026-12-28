import WebKit

/// Shuts the way out for a kept page: what shows is what was kept, today and when the site is gone.
/// A proxy that leads nowhere does not do it; WebKit was seen to go around it.
enum KeptSeal {
    /// Only addresses whose contents are in the archive pass. WebKit takes those from the archive.
    static func rules(allowing addresses: [String]) throws -> String {
        var rules: [[String: Any]] = ["^https?://", "^wss?://"].map { ["trigger": ["url-filter": $0], "action": ["type": "block"]] as [String: Any] }
        for address in addresses where address.hasPrefix("http") && address.allSatisfy(\.isASCII) {
            let trigger: [String: Any] = ["url-filter": "^" + exact(address) + "$", "url-filter-is-case-sensitive": true]
            rules.append(["trigger": trigger, "action": ["type": "ignore-previous-rules"]])
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: rules), as: UTF8.self)
    }

    /// The letters themselves, not what they mean in a pattern.
    static func exact(_ address: String) -> String {
        var pattern = ""
        for letter in address.components(separatedBy: "#")[0] {
            if #"\.?*+[](){}|^$"#.contains(letter) { pattern.append("\\") }
            pattern.append(letter)
        }
        return pattern
    }

    @MainActor
    static func close(_ view: WKWebView, archive data: Data, page: URL) async {
        // In a folder of its own that goes at once: the addresses of kept pages do not belong on the disk in the open.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("seal-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        guard let archive = KeptArchive(data), let store = WKContentRuleListStore(url: folder),
              let encoded = try? rules(allowing: [page.absoluteString] + archive.allAddresses),
              let list = try? await store.compileContentRuleList(forIdentifier: "seal", encodedContentRuleList: encoded) else { return }
        view.configuration.userContentController.add(list)
    }
}
