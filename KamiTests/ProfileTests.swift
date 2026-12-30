import CryptoKit
import WebKit
import XCTest
@testable import Kami

@MainActor
final class ProfileTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    func testPasswords() {
        let hash = PasswordHash("ひみつ123", rounds: 1000)
        XCTAssertTrue(hash.matches("ひみつ123"))
        XCTAssertFalse(hash.matches("ひみつ124"))
        XCTAssertFalse(hash.matches(""))
        XCTAssertNotEqual(hash.hash, PasswordHash("ひみつ123", rounds: 1000).hash, "the salt is not used")
        // PBKDF2-HMAC-SHA256, the known answer for one round.
        XCTAssertEqual(PasswordHash.derive("password", salt: Data("salt".utf8), rounds: 1).map { String(format: "%02x", $0) }.joined(),
                       "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b")
        XCTAssertEqual(ProfileSecret.tidy(code: " abcde-fgh23 "), "ABCDEFGH23")
    }

    func testALockedProfileLeavesNothingReadable() throws {
        let vault = Vault(folder: folder.appendingPathComponent("p"), key: SymmetricKey(size: .bits256))
        let browser = Browser(vault: vault, sites: .nonPersistent(), isLocked: true)
        _ = browser.bookmark(url: URL(string: "https://secret.example/page")!, title: "ないしょ", page: nil)
        browser.saveNow()
        for case let file as URL in FileManager.default.enumerator(at: vault.folder, includingPropertiesForKeys: nil)! {
            guard let data = try? Data(contentsOf: file) else { continue }
            XCTAssertNil(data.range(of: Data("secret.example".utf8)), file.lastPathComponent)
        }
        let again = Browser(vault: vault, sites: .nonPersistent(), isLocked: true)
        XCTAssertEqual(again.library.bookmarks.map(\.title), ["ないしょ"])
        XCTAssertNil(Vault(folder: vault.folder, key: SymmetricKey(size: .bits256)).read("bookmarks.json"))
    }

    func testUnlockingAndLocking() async throws {
        let profiles = Profiles(root: folder, testing: true)
        let made = await profiles.add(name: "Secret", tone: .violet, password: "right")
        let new = try XCTUnwrap(made, "the keychain did not take the key")
        defer { profiles.delete(new.id) }
        profiles.enter(new.id)
        _ = profiles.browser.bookmark(url: URL(string: "https://a.example")!, title: "A", page: nil)
        profiles.lock(new.id)
        XCTAssertEqual(profiles.currentID, Profile.mainID)
        XCTAssertTrue(profiles.browser.library.bookmarks.isEmpty)
        XCTAssertFalse(profiles.enter(new.id))
        guard case .wrong = await profiles.unlock(new.id, password: "left") else { return XCTFail("a wrong password") }
        guard case .done = await profiles.unlock(new.id, password: "right") else { return XCTFail("the right password") }
        XCTAssertEqual(profiles.browser.library.bookmarks.map(\.title), ["A"])
        let changed = await profiles.changePassword(new.id, to: "other")
        XCTAssertTrue(changed)
        profiles.lock(new.id)
        guard case .done = await profiles.unlock(new.id, password: "other") else { return XCTFail("the new password") }
        XCTAssertEqual(profiles.browser.library.bookmarks.map(\.title), ["A"])
        profiles.lock(new.id)
        for _ in 0..<5 { _ = await profiles.unlock(new.id, password: "no") }
        guard case .waiting = await profiles.unlock(new.id, password: "other") else { return XCTFail("no wait after many mistakes") }
    }

    func testAWholeProfileInOneFile() async throws {
        let profiles = Profiles(root: folder, testing: true)
        let mark = profiles.browser.bookmark(url: URL(string: "https://a.example")!, title: "A", page: nil)
        profiles.browser.pictures.keep(Data([1, 2, 3]), as: Pictures.bookmark(mark))
        try profiles.browser.kept.vault.write(Data("page".utf8), as: "x.webarchive")
        let file = try await profiles.export(password: "file")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertNil(try Data(contentsOf: file).range(of: Data("a.example".utf8)))
        do { _ = try await profiles.importProfile(file, password: "wrong"); XCTFail("opened with a wrong password") }
        catch { XCTAssertEqual(error as? ProfileFile.Trouble, .password) }
        let new = try await profiles.importProfile(file, password: "file")
        profiles.enter(new.id)
        XCTAssertEqual(profiles.browser.library.bookmarks.map(\.title), ["A"])
        XCTAssertEqual(profiles.browser.kept.vault.read("x.webarchive"), Data("page".utf8))
        // Cut short: refused.
        let short = folder.appendingPathComponent("short")
        try Data(contentsOf: file).dropLast(60).write(to: short)
        do { _ = try await profiles.importProfile(short, password: "file"); XCTFail("took a broken file") }
        catch { XCTAssertEqual(error as? ProfileFile.Trouble, .broken) }
        XCTAssertEqual(profiles.list.count, 2)
    }

    func testTakingInAFileCanBeUndone() throws {
        for key in [nil, SymmetricKey(size: .bits256)] {
            let vault = Vault(folder: folder.appendingPathComponent(UUID().uuidString), key: key)
            let browser = Browser(vault: vault, sites: .nonPersistent(), isLocked: key != nil)
            _ = browser.bookmark(url: URL(string: "https://old.example")!, title: "Old", page: nil)
            let plan = try BookmarkPlan(Data(#"[{"folder":"New","items":[{"title":"New","url":"https://new.example"}]}]"#.utf8))
            XCTAssertEqual(try browser.follow(plan, anew: true), 1)
            XCTAssertEqual(browser.library.bookmarks.map(\.title), ["Old", "New"])
            browser.saveNow()

            let again = Browser(vault: vault, sites: .nonPersistent(), isLocked: key != nil)
            XCTAssertEqual(again.library.folders.map(\.name), ["あとで整理", "New"])
            try again.restore(XCTUnwrap(again.backups.first))
            XCTAssertEqual(again.library.bookmarks.map(\.title), ["Old"])
            XCTAssertEqual(again.backups.count, 2)
            for name in vault.inside("bookmark-backups").names {
                let raw = try Data(contentsOf: vault.inside("bookmark-backups").file(name))
                XCTAssertEqual(raw.range(of: Data("old.example".utf8)) == nil, key != nil)
            }
            for _ in 0..<7 { _ = try again.follow(plan, anew: false); Thread.sleep(forTimeInterval: 0.005) }
            XCTAssertEqual(again.backups.count, 5)
        }
    }

    func testTheOneBackupOfBeforeIsKept() throws {
        let vault = Vault(folder: folder.appendingPathComponent("before"))
        var library = BookmarkLibrary()
        library.settle(library.add(url: URL(string: "https://a.example")!, title: "A"))
        try vault.write(JSONEncoder().encode(library), as: "bookmarks-before.json")
        XCTAssertEqual(Browser(vault: vault, sites: .nonPersistent()).backups.map(\.library), [library])
    }

    func testTwoPages() {
        let browser = Browser(vault: Vault(folder: folder), sites: .nonPersistent())
        browser.open(URL(string: "about:blank#1")!)
        let first = browser.session.currentID
        browser.openBeside(URL(string: "about:blank#2")!, from: first)
        let second = browser.session.currentID
        XCTAssertEqual(browser.split, .init(first: first, second: second))
        browser.focus(first)
        XCTAssertEqual(browser.session.currentID, first)
        browser.swapSides()
        XCTAssertEqual(browser.split, .init(first: second, second: first))
        // Another tab takes the side in use.
        browser.open(URL(string: "about:blank#3")!)
        XCTAssertEqual(browser.split, .init(first: second, second: browser.session.currentID))
        browser.close(tab: browser.session.currentID)
        XCTAssertNil(browser.split)
        XCTAssertEqual(browser.session.currentID, second)
    }

    func testSitesOfOwnScripts() {
        XCTAssertEqual(OwnScript.host(from: " https://www.Example.com/a?b "), "example.com")
        XCTAssertEqual(OwnScript.host(from: "*"), "*")
        let script = OwnScript(site: "example.com", code: "1")
        XCTAssertTrue(script.runs(on: "news.example.com"))
        XCTAssertFalse(script.runs(on: "badexample.com"))
    }

    func testGoogleAnswers() {
        func token(_ claims: [String: Any]) -> String {
            let body = try! JSONSerialization.data(withJSONObject: claims).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            return "e30.\(body).x"
        }
        var claims: [String: Any] = ["iss": "https://accounts.google.com", "aud": "me", "nonce": "n", "sub": "42", "exp": 2000.0]
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(GoogleIdentity.subject(in: token(claims), client: "me", nonce: "n", now: now), "42")
        XCTAssertNil(GoogleIdentity.subject(in: token(claims), client: "me", nonce: "other", now: now))
        XCTAssertNil(GoogleIdentity.subject(in: token(claims), client: "someone", nonce: "n", now: now))
        claims["exp"] = 900.0
        XCTAssertNil(GoogleIdentity.subject(in: token(claims), client: "me", nonce: "n", now: now))
        XCTAssertNotNil(GoogleIdentity.clientID)
    }
}

/// The scripts, in a real page.
@MainActor
final class PageWorkTests: XCTestCase {
    private var browser: Browser!
    private var page: WebTab!
    private var window: UIWindow!
    private var folder: URL!

    private func open(_ html: String) async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        browser = Browser(vault: Vault(folder: folder), sites: .nonPersistent())
        page = browser.pool.page(for: browser.session.current)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
        page.webView.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        window.rootViewController!.view.addSubview(page.webView)
        page.webView.loadHTMLString("<!doctype html><meta name=viewport content='width=device-width'><title>T</title><style>body{margin:0}</style>" + html,
                                    baseURL: URL(string: "https://test.example/a"))
        try await Task.sleep(nanoseconds: 300_000_000)
        let ready = await WholePage.ready(page)
        XCTAssertTrue(ready)
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func js(_ code: String) async -> Any? {
        await withCheckedContinuation { done in
            page.webView.evaluateJavaScript(code, in: nil, in: .kami) { done.resume(returning: try? $0.get()) }
        }
    }

    func testPartsGoAndComeBack() async throws {
        try await open("<div class=a><p>one</p><p>two</p></div>")
        browser.hide("div.a > p:nth-child(2)", words: "two", on: page)
        try await Task.sleep(nanoseconds: 200_000_000)
        var height = await js("document.querySelectorAll('p')[1].offsetHeight") as? Int
        XCTAssertEqual(height, 0)
        browser.unhide(Set(browser.rules.hidden.map(\.id)))
        try await Task.sleep(nanoseconds: 200_000_000)
        height = await js("document.querySelectorAll('p')[1].offsetHeight") as? Int
        XCTAssertGreaterThan(height ?? 0, 0)
    }

    func testChoosingAPart() async throws {
        try await open("<div class=ad style='height:200px;width:300px'><b style='display:block;height:50px'>Buy</b></div><div class=ad style='height:200px'>Other</div>")
        _ = await js(PageScript.pick)
        _ = await js("document.elementFromPoint(20, 20).dispatchEvent(new MouseEvent('click', { clientX: 20, clientY: 20, bubbles: true, cancelable: true }))")
        let small = await js("__kamiPick.chosen()") as? [String: String]
        XCTAssertEqual(small?["words"], "Buy")
        _ = await js("__kamiPick.wider()")
        let wide = await js("__kamiPick.chosen()") as? [String: String]
        let selector = try XCTUnwrap(wide?["selector"])
        _ = await js("__kamiPick.stop()")
        let hit = await js("[...document.querySelectorAll(\(String(reflecting: selector)))].map(e => e.offsetWidth).join()") as? String
        XCTAssertEqual(hit, "300", "chose \(selector)")
    }

    func testAWholePageIsPhotographed() async throws {
        try await open("<header style='position:fixed;top:0;width:100%;height:40px;background:#00f'></header><div style='height:3000px;background:#f00'></div><div style='height:3000px;background:#0a0'></div>")
        var parts: [UIImage] = []
        let made = try await WholePage(page).photograph { _, data in parts.append(try XCTUnwrap(UIImage(data: data))) }
        XCTAssertGreaterThanOrEqual(made.parts, 2)
        let fine = page.webView.traitCollection.displayScale
        XCTAssertEqual(parts[0].size.width, 390 * fine, accuracy: 1, "coarser than the screen")
        XCTAssertFalse(made.cut)
        XCTAssertEqual(parts.reduce(0) { $0 + $1.size.height } / fine, 6000, accuracy: 6)
        // The bar that stays while scrolling is not part of the page.
        XCTAssertEqual(colour(parts[0], y: 20), "red")
        XCTAssertEqual(colour(parts[0], y: 620), "red")
        XCTAssertEqual(colour(parts[parts.count - 1], y: 100), "green")
        let bar = await js("getComputedStyle(document.querySelector('header')).display") as? String
        XCTAssertEqual(bar, "block")
    }

    /// Some sites have everything in one part that is fixed.
    func testAPageInAFixedPartStays() async throws {
        try await open("<div style='position:fixed;inset:0;overflow:auto;background:#f00'><p>All the words of this page</p></div>")
        var parts: [UIImage] = []
        _ = try await WholePage(page).photograph { _, data in parts.append(try XCTUnwrap(UIImage(data: data))) }
        XCTAssertEqual(colour(parts[0], y: 300), "red")
    }

    func testSlowPicturesAreWaitedForAndFixedBarsLeftOut() async throws {
        try await open("<p>first</p>")
        page.load(URL(string: "http://localhost:8123/slow.html")!)
        await came("slow.html")
        let (data, missing) = try await WholePage(page).archive()
        XCTAssertEqual(missing, 0)
        let kept = try XCTUnwrap(KeptArchive(data)).addresses.compactMap { URL(string: $0)?.lastPathComponent }
        for name in ["wide.png", "late.png", "other.png"] { XCTAssertTrue(kept.contains(name), "\(name) is not in \(kept)") }
        // The page being read has its bars again.
        let there = await js("['menu', 'app', 'ask'].map(n => getComputedStyle(document.getElementById(n)).display).join()") as? String
        XCTAssertEqual(there, "block,block,block")

        let reader = FullViewer.reader(selectors: [:]), address = page.webView.url!
        window.rootViewController!.view.addSubview(reader)
        await KeptSeal.close(reader, archive: data, page: address)
        reader.load(data, mimeType: "application/x-webarchive", characterEncodingName: "utf-8", baseURL: address)
        await opened(reader)
        let shown = await pictures(in: reader)
        XCTAssertEqual(Set(shown.keys), ["stand", "slow", "after"])
        for (name, width) in shown { XCTAssertGreaterThan(width, 1, "\(name) does not show") }
        let bars: String? = await withCheckedContinuation { done in
            reader.evaluateJavaScript("['menu', 'app', 'ask'].map(n => getComputedStyle(document.getElementById(n)).display).join()", in: nil, in: .kami) {
                done.resume(returning: (try? $0.get()) as? String)
            }
        }
        XCTAssertEqual(bars, "none,none,none")
    }

    func testWhatIsTakenOffAShelfCanComeBack() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let vault = Vault(folder: folder), shelf = Shelf<KeptFile>(vault)
        let files = ["c", "b", "a"].map { KeptFile(name: $0) }
        for file in files { try vault.write(Data("x".utf8), as: file.file); try shelf.add(file) }
        XCTAssertEqual(shelf.items.map(\.name), ["a", "b", "c"])
        let back = shelf.remove([files[2], files[1]])
        XCTAssertEqual(shelf.items.map(\.name), ["c"])
        XCTAssertEqual(Shelf<KeptFile>(Vault(folder: folder.appendingPathComponent("none"))).items.count, 0)
        try shelf.add(KeptFile(name: "new"))
        back()
        XCTAssertEqual(shelf.items.map(\.name), ["new", "a", "b", "c"])
        shelf.forget([files[1]])
        XCTAssertTrue(vault.holds(files[1].file), "what came back must keep its file")
        _ = shelf.remove([files[1]])
        shelf.forget([files[1]])
        XCTAssertFalse(vault.holds(files[1].file))
        // Closed before the time was up: gone at the next start, and nothing else with it.
        _ = shelf.remove([files[0]])
        XCTAssertTrue(vault.holds(files[0].file))
        let next = Shelf<KeptFile>(vault)
        XCTAssertFalse(vault.holds(files[0].file))
        XCTAssertTrue(vault.holds(files[2].file))
        XCTAssertEqual(next.items.map(\.name), ["new", "a"])
    }

    /// The colour in the middle, `y` points down, of a picture of a page 390 points wide.
    private func colour(_ image: UIImage, y: Int) -> String {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let whole = image.cgImage!
        context.draw(whole.cropping(to: CGRect(x: whole.width / 2, y: y * whole.width / 390, width: 1, height: 1))!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel[2] > 150 ? "blue" : pixel[0] > 150 ? "red" : pixel[1] > 100 ? "green" : "other \(pixel)"
    }

    func testAPageIsArchivedAndItsWordsReplaced() async throws {
        try await open("<p> Hello there </p><p>Second line</p><script>var x = 'not me'</script>")
        let (data, missing) = try await WholePage(page).archive()
        XCTAssertEqual(missing, 0)
        XCTAssertNotNil(data.range(of: Data("Second line".utf8)))
        let found = await js(PageScript.words) as? [String: Any]
        XCTAssertEqual(found?["words"] as? [String], ["Hello there", "Second line"])
        _ = await withCheckedContinuation { done in
            page.webView.callAsyncJavaScript(PageScript.putWords, arguments: ["at": 0, "words": ["やあ"]], in: nil, in: .kami) { done.resume(returning: (try? $0.get()) == nil) }
        }
        var text = await js("document.querySelector('p').textContent") as? String
        XCTAssertEqual(text, " やあ ")
        _ = await js(PageScript.originalWords)
        text = await js("document.querySelector('p').textContent") as? String
        XCTAssertEqual(text, " Hello there ")
    }

    private func pictures(in view: WKWebView) async -> [String: Int] {
        let found: [String: Int]? = await withCheckedContinuation { done in
            view.evaluateJavaScript("Object.fromEntries([...document.images].map(i => [i.id, i.complete ? i.naturalWidth : 0]))", in: nil, in: .kami) {
                done.resume(returning: (try? $0.get()) as? [String: Int])
            }
        }
        return found ?? [:]
    }

    /// Longer than the app itself waits: a busy Mac may leave a page lying for half a minute.
    private func came(_ name: String, line: UInt = #line) async {
        for _ in 0..<300 {
            if !page.webView.isLoading, page.webView.url?.lastPathComponent == name { return }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        XCTFail("\(name) did not come: \(String(describing: page.webView.url)), \(page.failure ?? "no failure")", line: line)
    }

    /// A busy Mac needs many seconds for a page out of an archive.
    private func opened(_ reader: WKWebView, line: UInt = #line) async {
        for _ in 0..<100 {
            if !reader.isLoading, await pictures(in: reader).isEmpty == false { return }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        XCTFail("the kept page did not open: \(String(describing: reader.url)), loading \(reader.isLoading), \(reader.estimatedProgress)", line: line)
    }

    func testTheRoomForTheClockIsNotPhotographed() async throws {
        try await open("<div style='height:30px;background:#00f'></div><div style='height:900px;background:#f00'></div>")
        XCTAssertGreaterThan(page.webView.safeAreaInsets.top, 0, "nothing to test here")
        var parts: [UIImage] = []
        _ = try await WholePage(page).photograph { _, data in parts.append(try XCTUnwrap(UIImage(data: data))) }
        XCTAssertEqual(colour(parts[0], y: 15), "blue")
        XCTAssertEqual(colour(parts[0], y: 45), "red")
        XCTAssertEqual(colour(parts[0], y: 920), "red")
    }

    private func addPicture(_ address: String, to view: WKWebView) {
        view.evaluateJavaScript("{ const i = new Image(); i.id = 'new'; i.src = '\(address)'; document.body.append(i) } 0", in: nil, in: .kami) { _ in }
    }

    /// The pages come from the server that CI starts.
    func testAKeptPageShowsItsPicturesWithoutAConnection() async throws {
        let site = "http://localhost:8123/"
        try await open("<p>first</p>")
        page.load(URL(string: site + "pictures.html")!)
        await came("pictures.html")
        let (data, missing) = try await WholePage(page).archive()
        XCTAssertEqual(missing, 0)
        let kept = try XCTUnwrap(KeptArchive(data)).addresses.compactMap { URL(string: $0)?.lastPathComponent }
        for name in ["plain.png", "choice.png", "late.png", "back.png"] { XCTAssertTrue(kept.contains(name), "\(name) is not in \(kept)") }

        // The same page from a site where nobody answers: whatever shows comes out of the archive.
        var gone = data
        while let place = gone.range(of: Data("localhost:8123".utf8)) { gone.replaceSubrange(place, with: Data("localhost:8124".utf8)) }
        let address = URL(string: "http://localhost:8124/pictures.html")!
        let reader = FullViewer.reader(selectors: [:])
        window.rootViewController!.view.addSubview(reader)
        await KeptSeal.close(reader, archive: gone, page: address)
        reader.load(gone, mimeType: "application/x-webarchive", characterEncodingName: "utf-8", baseURL: address)
        await opened(reader)
        let shown = await pictures(in: reader)
        XCTAssertEqual(Set(shown.keys), ["plain", "choices", "picture", "lazy", "script"])
        for (name, width) in shown { XCTAssertGreaterThan(width, 0, "\(name) does not show") }
        // The view hears of the length after the page has it.
        for _ in 0..<50 where reader.scrollView.contentSize.height <= 2600 { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertGreaterThan(reader.scrollView.contentSize.height, 2600, "the page has no length to scroll")
        // And nothing comes from a site that does answer.
        addPicture(site + "other.png", to: reader)
        addPicture(site + "other.png", to: page.webView)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let later = await pictures(in: reader), visited = await pictures(in: page.webView)
        XCTAssertGreaterThan(visited["new"] ?? 0, 0, "the site is not there, so this proves nothing")
        XCTAssertEqual(later["new"], 0, "a kept page reached the site")
    }

    func testTheSealKnowsAddressesByTheLetter() throws {
        XCTAssertEqual(KeptSeal.exact("https://a.jp/x.png?a=(1)|b#c"), #"https://a\.jp/x\.png\?a=\(1\)\|b"#)
        let rules = try KeptSeal.rules(allowing: ["https://a.jp/x.png", "data:image/png;base64,AA", "https://a.jp/絵.png"])
        XCTAssertEqual(try XCTUnwrap(JSONSerialization.jsonObject(with: Data(rules.utf8)) as? [Any]).count, 3)
    }

    /// Pictures that WebKit left out are fetched and put in.
    func testAnArchiveIsCompleted() async throws {
        try await open("<p>x</p>")
        let (data, _) = try await WholePage(page).archive()
        var archive = try XCTUnwrap(KeptArchive(data))
        let address = "http://localhost:8123/other.png", site = URL(string: "http://localhost:8123/pictures.html")!
        XCTAssertFalse(archive.addresses.contains(address))
        let found = await PartFetcher.fetch([address, "http://localhost:8123/none.png", "http://localhost:8123/one.html"], page: site, agent: "test", cookies: [])
        XCTAssertEqual(found.map(\.address), [address])
        archive.add(found)
        let again = try XCTUnwrap(KeptArchive(archive.data()))
        XCTAssertTrue(again.addresses.contains(address))
    }

    /// What links lead to is taken as it comes: files as files, pages as pages, and no error pages.
    func testLinksAreKeptAsWhatTheyAre() async throws {
        try await open("<p>reading</p>")
        let backstage = Backstage(makePage: { [browser] in browser!.pool.loosePage() }, size: { CGSize(width: 390, height: 600) })
        let site = URL(string: "http://localhost:8123/")!
        var forms: [String: String] = [:], sizes: [Int] = [], failed: [String] = [], isDone = false
        let names = ["lecture1.pdf", "lecture2.docx", "week3", "none.html"]
        let job = Backstage.Job(name: "links", pages: names.map { .init(url: site.appendingPathComponent($0), title: $0, mayMove: true) }, takesFiles: true, each: { tab, work, from in
            if let caught = tab.caught {
                forms[from.title] = KeptPage.form(name: caught.name, type: caught.type)
                sizes.append(try Data(contentsOf: caught.file).count)
            } else {
                _ = try await work.archive()
                // `path` leaves the last slash out.
                forms[from.title] = tab.webView.url?.absoluteString
            }
        }, done: { list, _ in failed = list.map(\.page.title); isDone = true })
        XCTAssertTrue(backstage.add(job))
        for _ in 0..<600 where !isDone { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertEqual(forms, ["lecture1.pdf": "pdf", "lecture2.docx": "docx", "week3": site.absoluteString + "week3/"])
        XCTAssertEqual(sizes.count, 2)
        XCTAssertTrue(sizes.allSatisfy { $0 > 300 })
        XCTAssertEqual(failed, ["none.html"])
        let left = (try? FileManager.default.contentsOfDirectory(atPath: Browser.openDownloads.path)) ?? []
        XCTAssertFalse(left.contains { $0.hasPrefix("lecture") }, "it went to the downloads")
    }

    /// A Word file is read like a page.
    func testAWordFileIsRead() async throws {
        try await open("<p>reading</p>")
        let (data, _) = try await URLSession.shared.data(from: URL(string: "http://localhost:8123/lecture2.docx")!)
        let file = try XCTUnwrap(browser.openCopy(data, name: "第2回.docx"))
        XCTAssertTrue(FullViewer.isReadByWebKit("docx"))
        let reader = FullViewer.reader(selectors: [:])
        window.rootViewController!.view.addSubview(reader)
        reader.loadFileURL(file, allowingReadAccessTo: file)
        var words = ""
        for _ in 0..<200 where !words.contains("Lecture 2 line 12") {
            try await Task.sleep(nanoseconds: 300_000_000)
            words = await withCheckedContinuation { done in
                reader.evaluateJavaScript("document.body ? document.body.innerText : ''", in: nil, in: .kami) { done.resume(returning: (try? $0.get()) as? String ?? "") }
            }
        }
        XCTAssertTrue(words.contains("Lecture 2 line 12"), "it shows: \(words)")
    }

    func testAFamilyOfKeptPages() throws {
        func page(_ address: String, _ parent: KeptPage? = nil) -> KeptPage { KeptPage(url: URL(string: "https://a.jp/" + address)!, title: address, parent: parent?.id) }
        let home = page("course"), other = page("other")
        var first = page("1.pdf", home), second = page("2/", home)
        let twin = page("1.pdf", other)
        first.form = "pdf"
        second.links = ["https://a.jp/2"]
        let all = [second, twin, first, other, home]
        XCTAssertEqual(all.roots.map(\.title), ["other", "course"])
        XCTAssertEqual(all.inside(home.id).map(\.title), ["1.pdf", "2/"])
        XCTAssertEqual(all.leading(to: first.url, from: home)?.id, first.id)
        XCTAssertEqual(all.leading(to: first.url, from: second)?.id, first.id, "from one to the next of the same family")
        XCTAssertEqual(all.leading(to: first.url, from: other)?.id, twin.id)
        XCTAssertEqual(all.leading(to: URL(string: "https://a.jp/2#top")!, from: home)?.id, second.id)
        XCTAssertNil(all.leading(to: URL(string: "https://a.jp/3")!, from: home))
        XCTAssertEqual([first].roots.count, 1, "without its parent it must not be lost")
        XCTAssertEqual(KeptPage.form(name: "a.PDF", type: "x/y"), "pdf")
        XCTAssertEqual(KeptPage.form(name: "download", type: "application/pdf"), "pdf")
        // Lists from before still open.
        let old = #"{"id":"\#(UUID().uuidString)","url":"https://a.jp","title":"t","at":0,"missing":1}"#
        XCTAssertNil(try JSONDecoder().decode(KeptPage.self, from: Data(old.utf8)).parent)
    }

    func testAScriptOutOfAFile() throws {
        let text = "// ==UserScript==\n// @name  夜の色\n// @match  *://*.example.com/*\n// @grant GM_addStyle\n// ==/UserScript==\nGM_addStyle('x')"
        let read = try XCTUnwrap(OwnScript.read(Data(text.utf8), name: "dark.user.js"))
        XCTAssertEqual(read.script.name, "夜の色")
        XCTAssertEqual(read.script.site, "example.com")
        XCTAssertEqual(read.script.code, text)
        XCTAssertEqual(read.notes.count, 1)
        let plain = try XCTUnwrap(OwnScript.read(Data("document.title = 'x'".utf8), name: "title.js"))
        XCTAssertEqual(plain.script.name, "title")
        XCTAssertEqual(plain.script.site, "")
        XCTAssertEqual(plain.notes, [])
        let many = "// ==UserScript==\n// @match https://a.jp/*\n// @match https://b.jp/*\n// ==/UserScript==\n1"
        XCTAssertEqual(OwnScript.read(Data(many.utf8), name: "m.js")?.script.site, "")
        XCTAssertNil(OwnScript.read(Data([0, 1, 2, 0]), name: "x.js"))
    }

    func testWorkBehindThePage() async throws {
        try await open("<p>reading</p>")
        let backstage = Backstage(makePage: { [browser] in browser!.pool.loosePage() }, size: { CGSize(width: 390, height: 600) })
        var titles: [String] = [], failures = -1
        let site = URL(string: "http://localhost:8123/")!
        let job = Backstage.Job(name: "test", pages: ["one.html", "two.html"].map { .init(url: site.appendingPathComponent($0), title: "") }, each: { tab, work, _ in
            let (data, missing) = try await work.archive()
            XCTAssertFalse(data.isEmpty)
            XCTAssertEqual(missing, 0)
            titles.append(tab.webView.title ?? "")
        }, done: { failed, _ in failures = failed.count })
        XCTAssertTrue(backstage.add(job))
        XCTAssertFalse(backstage.add(job), "the same twice")
        for _ in 0..<600 where failures < 0 { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(titles, ["一番目のページ", "二番目のページ"])
        XCTAssertEqual(page.webView.url?.host, "test.example", "the page being read moved")
        XCTAssertTrue(Backstage.isSame(URL(string: "https://www.a.jp/x/?s=1#2")!, URL(string: "https://a.jp/x")!))
        XCTAssertFalse(Backstage.isSame(URL(string: "https://a.jp/login")!, URL(string: "https://a.jp/x")!))
    }

    func testTheLineBetweenTwoPagesStaysWhenTheBarsLeave() {
        let stage = Stage(frame: CGRect(x: 0, y: 100, width: 390, height: 640))
        stage.show([WKWebView(), WKWebView()], active: 0)
        func line() -> CGFloat? { stage.subviews.first { $0.accessibilityIdentifier == "split-grip" }.map { $0.frame.minY + stage.frame.minY } }
        let before = line()
        XCTAssertEqual(before ?? 0, 412, accuracy: 1)
        stage.frame = CGRect(x: 0, y: 60, width: 390, height: 780)
        stage.layoutIfNeeded()
        XCTAssertEqual(line(), before)
    }

    func testOwnScriptsRunOnTheirSiteOnly() async throws {
        try await open("<p>x</p>")
        browser.keep(OwnScript(name: "broken", site: "*", code: "this is not code"))
        browser.keep(OwnScript(name: "here", site: "test.example", code: "document.title = 'mine'"))
        browser.keep(OwnScript(name: "elsewhere", site: "other.example", code: "document.title = 'wrong'"))
        page.webView.loadHTMLString("<title>T</title><p>y</p>", baseURL: URL(string: "https://test.example/b"))
        try await Task.sleep(nanoseconds: 800_000_000)
        let title = await js("document.title") as? String
        XCTAssertEqual(title, "mine")
    }
}
