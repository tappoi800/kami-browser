import Foundation

/// A web archive that can be added to. WebKit puts in only what it still holds of a page and leaves out the
/// rest without a word; what is left out would later come from the site, or, without a connection, not at all.
struct KeptArchive {
    private var root: [String: Any]

    init?(_ data: Data) {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any], root["WebMainResource"] != nil else { return nil }
        self.root = root
    }

    private var parts: [[String: Any]] {
        get { root["WebSubresources"] as? [[String: Any]] ?? [] }
        set { root["WebSubresources"] = newValue }
    }

    private static func isFull(_ part: [String: Any]) -> Bool { (part["WebResourceData"] as? Data)?.isEmpty == false }

    /// The addresses whose contents are in here.
    var addresses: Set<String> { Set(parts.filter(Self.isFull).compactMap { $0["WebResourceURL"] as? String }) }

    /// Those of the page, of the pages within it and of all their parts.
    var allAddresses: [String] { Self.allAddresses(in: root) }

    private static func allAddresses(in archive: [String: Any]) -> [String] {
        let main = (archive["WebMainResource"] as? [String: Any]).map { [$0] } ?? []
        let parts = archive["WebSubresources"] as? [[String: Any]] ?? [], inner = archive["WebSubframeArchives"] as? [[String: Any]] ?? []
        return (main + parts).filter(isFull).compactMap { $0["WebResourceURL"] as? String } + inner.flatMap(allAddresses)
    }

    mutating func add(_ found: [FoundPart]) {
        let new = Set(found.map(\.address))
        parts = parts.filter { !new.contains($0["WebResourceURL"] as? String ?? "") } + found.map {
            ["WebResourceURL": $0.address, "WebResourceData": $0.data, "WebResourceMIMEType": $0.type]
        }
    }

    func data() throws -> Data { try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0) }
}

/// A picture or style sheet of a page.
struct FoundPart: Sendable {
    var address: String
    var data: Data
    var type: String
}

/// Gets what an archive lacks.
enum PartFetcher {
    private static let mostEach = 15_000_000, mostTogether = 200_000_000

    /// `cookies` go only to the page's own site: pictures of members' pages need them, others have no business with them.
    static func fetch(_ addresses: [String], page: URL, agent: String, cookies: [HTTPCookie]) async -> [FoundPart] {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 15
        settings.timeoutIntervalForResource = 60
        settings.httpAdditionalHeaders = ["User-Agent": agent, "Accept": "image/webp,image/avif,image/heic,image/png,image/svg+xml,image/*;q=0.8,text/css,*/*;q=0.5"]
        let host = page.host?.lowercased() ?? ""
        for cookie in cookies {
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if host == domain || host.hasSuffix("." + domain) { settings.httpCookieStorage?.setCookie(cookie) }
        }
        let session = URLSession(configuration: settings)
        defer { session.finishTasksAndInvalidate() }
        return await withTaskGroup(of: FoundPart?.self) { group in
            var waiting = addresses.makeIterator(), found: [FoundPart] = [], size = 0
            func next() {
                guard let address = waiting.next() else { return }
                group.addTask { await get(address, from: session, page: page) }
            }
            for _ in 0..<6 { next() }
            while let part = await group.next() {
                if let part { found.append(part); size += part.data.count }
                if size > mostTogether || Task.isCancelled { group.cancelAll(); break }
                next()
            }
            return found
        }
    }

    private static func get(_ address: String, from session: URLSession, page: URL) async -> FoundPart? {
        guard let url = URL(string: address) else { return nil }
        var request = URLRequest(url: url)
        // What browsers tell: the whole address to the same site, only its name to others, nothing on the way down to http.
        if let scheme = page.scheme, let host = page.host, !(scheme == "https" && url.scheme == "http") {
            let same = scheme == url.scheme && host == url.host && page.port == url.port
            let place = page.absoluteString.components(separatedBy: "#")[0]
            request.setValue(same ? place : "\(scheme)://\(host)\(page.port.map { ":\($0)" } ?? "")/", forHTTPHeaderField: "Referer")
        }
        guard let (data, response) = try? await session.data(for: request), let answer = response as? HTTPURLResponse, answer.statusCode == 200,
              !data.isEmpty, data.count <= mostEach else { return nil }
        let type = answer.mimeType?.lowercased() ?? "application/octet-stream"
        // A page in place of a picture is a way of saying no.
        guard type != "text/html" else { return nil }
        return FoundPart(address: address, data: data, type: type)
    }
}
