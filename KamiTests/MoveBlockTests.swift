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

    /// Written by 0.7.1 and before, when folders lay in one row.
    private let old = #"{"version":1,"folders":[{"id":"00000000-0000-0000-0000-000000000001","name":"あとで整理","items":["11111111-1111-1111-1111-111111111111"]},{"id":"22222222-2222-2222-2222-222222222222","name":"朝","items":["33333333-3333-3333-3333-333333333333"]}],"bookmarks":[{"id":"11111111-1111-1111-1111-111111111111","url":"https://a.example/","title":"A","summary":"s","note":"n","created":700000000},{"id":"33333333-3333-3333-3333-333333333333","url":"https://b.example/","title":"B","summary":"","note":"","created":700000001}]}"#

    func testWhatWasStoredBeforeStillOpens() throws {
        let library = try JSONDecoder().decode(BookmarkLibrary.self, from: Data(old.utf8))
        XCTAssertEqual(library.folders(in: nil).map(\.name), ["あとで整理", "朝"])
        XCTAssertEqual(library.bookmarks(in: library.folders[1].id).map(\.title), ["B"])
        XCTAssertEqual(library.bookmarks.first?.note, "n")
        XCTAssertEqual(try JSONDecoder().decode(BookmarkLibrary.self, from: JSONEncoder().encode(library)), library)
        // An exported file of that time says its dates in words.
        let file = old.replacingOccurrences(of: "700000000", with: #""2023-01-01T00:00:00Z""#).replacingOccurrences(of: "700000001", with: #""2023-01-02T00:00:00Z""#)
        var fresh = BookmarkLibrary()
        XCTAssertEqual(fresh.follow(try BookmarkPlan(Data(file.utf8)), anew: true), 2)
        XCTAssertEqual(fresh.bookmark(for: URL(string: "https://a.example/"))?.summary, "s")
    }

    func testAFileArrangedElsewhere() throws {
        var library = try JSONDecoder().decode(BookmarkLibrary.self, from: Data(old.utf8))
        let known = library.bookmark(for: URL(string: "https://b.example/"))?.id
        let plan = try BookmarkPlan(Data(#"[{"folder":"数学","items":[{"folder":"解析","items":[{"title":"新しい名前","url":"https://b.example/"},{"title":"C","url":"https://c.example/"}]}]},{"folder":"朝","items":[{"title":"別","url":"https://b.example/"}]}]"#.utf8))
        XCTAssertEqual([plan.addresses.count, plan.folderCount, library.missing(in: plan)], [2, 3, 1])
        XCTAssertEqual(library.follow(plan, anew: true), 1)
        XCTAssertEqual(library.outline.map(\.folder.name), ["あとで整理", "数学", "解析", "朝"])
        XCTAssertEqual(library.outline.map(\.depth), [0, 0, 1, 0])
        XCTAssertEqual(library.bookmark(for: URL(string: "https://b.example/"))?.id, known)
        XCTAssertEqual(library.bookmark(for: URL(string: "https://b.example/"))?.title, "新しい名前")
        XCTAssertEqual(library.bookmarks(in: BookmarkLibrary.inboxID).map(\.title), ["A"])
        let again = library
        library.follow(try BookmarkPlan(library.plan().json()), anew: true)
        XCTAssertEqual(library.bookmarks, again.bookmarks)
        XCTAssertEqual(library.plan().items, again.plan().items)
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
