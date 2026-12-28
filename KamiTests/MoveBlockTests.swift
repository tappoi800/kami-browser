import XCTest
@testable import Kami

final class MoveBlockTests: XCTestCase {
    private let now = Date()
    private let here = URL(string: "https://news.example.co.jp/article")!
    private let sameSite = URL(string: "https://www.example.co.jp/next")!
    private let other = URL(string: "https://ads.test/win")!
    private let app = URL(string: "someapp://open")!

    private func move(_ to: URL, _ cause: MoveRequest.Cause, tap: Tap.Kind? = nil, ago: TimeInterval = 0.1,
                      _ change: (inout MoveRequest) -> Void = { _ in }) -> MoveBlock.Decision {
        var move = MoveRequest(to: to, from: here, cause: cause)
        move.now = now
        move.pageShownAt = now.addingTimeInterval(-60)
        move.tap = tap.map { Tap(kind: $0, at: now.addingTimeInterval(-ago)) }
        change(&move)
        return MoveBlock.decide(move)
    }

    func testMeantMovesGoThrough() {
        XCTAssertEqual(move(other, .link, tap: .link), .allow)
        XCTAssertEqual(move(other, .form, tap: .control), .allow)
        XCTAssertEqual(move(other, .history), .allow)
        XCTAssertEqual(move(other, .script, tap: .control), .allow)
        XCTAssertEqual(move(sameSite, .script), .allow)
        XCTAssertEqual(move(other, .script) { $0.isRedirect = true }, .allow)
    }

    func testAPageCannotLeaveByItself() {
        XCTAssertEqual(move(other, .script), .block(.unasked, notify: false))
        XCTAssertEqual(move(other, .script, tap: .link, ago: 5), .block(.unasked, notify: false))
    }

    func testAPageThatOnlyPassesOnMay() {
        XCTAssertEqual(move(other, .script) { $0.pageShownAt = self.now.addingTimeInterval(-1) }, .allow)
    }

    func testVeilsAreStoppedAndSaidSo() {
        XCTAssertEqual(move(other, .link, tap: .veil), .block(.veil, notify: true))
        XCTAssertEqual(move(other, .script, tap: .veil) { $0.opensTab = true }, .block(.veil, notify: true))
        XCTAssertEqual(move(sameSite, .link, tap: .veil), .allow)
    }

    func testPressingPlainTextDoesNotLeave() {
        XCTAssertEqual(move(other, .script, tap: .plain), .block(.advert, notify: true))
    }

    func testExtraTabsAreStopped() {
        // Beside a link that works: quietly.
        XCTAssertEqual(move(other, .script, tap: .link) { $0.opensTab = true }, .block(.popup, notify: false))
        XCTAssertEqual(move(other, .script, tap: .control) { $0.opensTab = true }, .block(.popup, notify: true))
        XCTAssertEqual(move(other, .link, tap: .link) { $0.opensTab = true }, .allow)
        let signIn = URL(string: "https://accounts.google.com/o/oauth2")!
        XCTAssertEqual(move(signIn, .script, tap: .control) { $0.opensTab = true }, .allow)
    }

    func testAdvertFrames() {
        XCTAssertEqual(move(other, .script) { $0.fromMainFrame = false }, .block(.advert, notify: false))
        XCTAssertEqual(move(other, .link, tap: .link) { $0.fromMainFrame = false }, .block(.advert, notify: true))
    }

    func testStrongBlockStaysOnTheSite() {
        XCTAssertEqual(move(other, .link, tap: .link) { $0.strong = true }, .block(.strong, notify: true))
        XCTAssertEqual(move(sameSite, .link, tap: .link) { $0.strong = true }, .allow)
    }

    func testOtherAppsOpenOnlyWhereAllowedAndPressed() {
        XCTAssertEqual(move(app, .script), .block(.app, notify: false))
        XCTAssertEqual(move(app, .link, tap: .link), .block(.app, notify: true))
        XCTAssertEqual(move(app, .script) { $0.allowsApps = true }, .block(.app, notify: false))
        XCTAssertEqual(move(app, .link, tap: .link) { $0.allowsApps = true }, .openApp)
    }

    func testSites() {
        func site(_ text: String) -> String? { Address.site(of: URL(string: text)) }
        XCTAssertEqual(site("https://a.b.example.com/x"), "example.com")
        XCTAssertEqual(site("https://news.example.co.jp"), "example.co.jp")
        XCTAssertEqual(site("https://me.github.io"), "me.github.io")
        XCTAssertEqual(site("http://192.168.0.1"), "192.168.0.1")
        XCTAssertEqual(site("http://localhost:8000"), "localhost")
        XCTAssertNil(site("about:blank"))
    }

    func testTypedText() {
        func opened(_ text: String) -> String? { Address.url(from: text, engine: .google)?.absoluteString }
        XCTAssertEqual(opened("example.com/a?b=1"), "https://example.com/a?b=1")
        XCTAssertEqual(opened(" https://example.com "), "https://example.com")
        XCTAssertEqual(opened("localhost:8123/x"), "http://localhost:8123/x")
        XCTAssertEqual(opened("3.14"), "https://www.google.com/search?q=3.14")
        XCTAssertEqual(opened("C++ 入門"), "https://www.google.com/search?q=C%2B%2B%20%E5%85%A5%E9%96%80")
        XCTAssertNil(opened("   "))
    }
}

final class BookmarkTests: XCTestCase {
    private func url(_ name: String) -> URL { URL(string: "https://\(name).example/")! }

    func testNoFolderChosenGoesToSortLater() {
        var library = BookmarkLibrary()
        let mark = library.add(url: url("a"), title: "a")
        library.settle(mark)
        XCTAssertEqual(library.folders(of: mark).map(\.name), ["あとで整理"])
    }

    func testOneBookmarkInSeveralFolders() {
        var library = BookmarkLibrary()
        let mark = library.add(url: url("a"), title: "a")
        let one = library.addFolder("朝"), two = library.addFolder("朝")
        XCTAssertEqual(library.folder(two)?.name, "朝 2")
        library.put(mark, in: one)
        library.put(mark, in: two)
        library.settle(mark)
        XCTAssertEqual(library.folders(of: mark).count, 2)
        library.delete(folder: one)
        XCTAssertEqual(library.folders(of: mark).map(\.id), [two])
        library.delete(folder: two)
        XCTAssertEqual(library.folders(of: mark).map(\.id), [BookmarkLibrary.inboxID])
        XCTAssertEqual(library.add(url: url("a"), title: "again"), mark)
        XCTAssertEqual(library.bookmark(mark)?.title, "a")
    }

    func testSavingAGroupKeepsOrderAndWhatWasThere() {
        var library = BookmarkLibrary()
        let folder = library.addFolder("道具")
        library.save([SavedPage(url: url("a"), title: "a")], in: folder)
        library.save([SavedPage(url: url("b"), title: "b"), SavedPage(url: url("a"), title: "a"), SavedPage(url: url("c"), title: "c")], in: folder)
        XCTAssertEqual(library.bookmarks(in: folder).map(\.title), ["a", "b", "c"])
    }

    func testExportAndImport() throws {
        var library = BookmarkLibrary()
        let folder = library.addFolder("朝")
        library.save([SavedPage(url: url("a"), title: "a"), SavedPage(url: url("b"), title: "b")], in: folder)
        let read = try BookmarkLibrary.read(library.exported())
        XCTAssertEqual(read.folders, library.folders)
        XCTAssertEqual(read.bookmarks.map(\.url), library.bookmarks.map(\.url))

        var target = BookmarkLibrary()
        let own = target.addFolder("朝")
        target.save([SavedPage(url: url("b"), title: "mine")], in: own)
        XCTAssertEqual(target.merge(read), 1)
        XCTAssertEqual(target.folders.count, 2)
        XCTAssertEqual(target.bookmarks(in: own).map(\.title), ["mine", "a"])
        XCTAssertEqual(target.merge(read), 0)
    }

    func testMovingItems() {
        var list = ["a", "b", "c", "d"]
        list.shift(from: IndexSet(integer: 0), to: 3)
        XCTAssertEqual(list, ["b", "c", "a", "d"])
        list.shift(from: IndexSet(integer: 3), to: 0)
        XCTAssertEqual(list, ["d", "b", "c", "a"])
    }

    func testHistory() {
        var history = History()
        history.add(url: url("a"), title: "")
        history.add(url: url("a"), title: "Apple")
        history.add(url: url("b"), title: "Banana")
        history.add(url: url("a"), title: "Apple")
        XCTAssertEqual(history.visits.count, 3)
        XCTAssertEqual(history.matching("app", limit: 9).count, 1)
        history.add(url: URL(string: "about:blank")!, title: "")
        XCTAssertEqual(history.visits.count, 3)
    }
}
