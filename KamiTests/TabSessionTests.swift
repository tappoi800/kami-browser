import XCTest
@testable import Kami

final class TabSessionTests: XCTestCase {
    private func url(_ name: String) -> URL { URL(string: "https://\(name).example/")! }

    /// A session whose current tab is "now", then other tabs at the right end.
    private func session(_ others: String...) -> TabSession {
        var session = TabSession()
        session.update(session.currentID) { $0.url = url("now"); $0.title = "now" }
        for name in others { session.openAtEnd(url(name), title: name) }
        return session
    }

    /// "now 1 2 | other": groups in order.
    private func order(_ session: TabSession) -> String {
        session.groups.map { $0.tabs.map(\.title).joined(separator: " ") }.joined(separator: " | ")
    }

    private func id(_ title: String, _ session: TabSession) -> UUID { session.allTabs.first { $0.title == title }!.id }

    func testLinksOpenInOrderAfterTheCurrentTab() {
        var s = session("other")
        for name in ["1", "2", "3"] { s.openFromCurrent(url(name), title: name) }
        XCTAssertEqual(order(s), "now 1 2 3 | other")
    }

    func testComingBackStartsAgainRightAfterTheCurrentTab() {
        var s = session("other")
        for name in ["1", "2"] { s.openFromCurrent(url(name), title: name) }
        let now = s.currentID
        s.select(id("1", s))
        s.select(now)
        s.openFromCurrent(url("3"), title: "3")
        XCTAssertEqual(order(s), "now 3 1 2 | other")
    }

    func testTabsBornFromBornTabsStayInTheSameGroup() {
        var s = session()
        s.openFromCurrent(url("1"), title: "1")
        s.openFromCurrent(url("2"), title: "2")
        s.select(id("1", s))
        s.openFromCurrent(url("1a"), title: "1a")
        XCTAssertEqual(order(s), "now 1 1a 2")
        XCTAssertEqual(s.tab(id("1a", s))?.opener, id("1", s))
    }

    func testSearchesOpenAloneAtTheRightEndAndRememberWhereFrom() {
        var s = session("other")
        let now = s.currentID
        let new = s.openAtEnd(url("found"), title: "found")
        XCTAssertEqual(order(s), "now | other | found")
        XCTAssertEqual(s.tab(new)?.opener, now)
    }

    func testClosingTheParentKeepsTheGroup() {
        var s = session("other")
        for name in ["1", "2"] { s.openFromCurrent(url(name), title: name) }
        let closed = s.close(tab: id("now", s))
        XCTAssertEqual(order(s), "1 2 | other")
        XCTAssertEqual(s.current.title, "1")
        s.restore(closed!)
        XCTAssertEqual(order(s), "now 1 2 | other")
        XCTAssertEqual(s.current.title, "now")
    }

    func testClosedGroupComesBackWithOrderAndAddresses() {
        var s = session("other")
        for name in ["1", "2"] { s.openFromCurrent(url(name), title: name) }
        let entry = s.close(group: s.currentGroup.id)!
        XCTAssertEqual(order(s), "other")
        XCTAssertEqual(s.closed.first?.pages.map(\.url), [url("now"), url("1"), url("2")])
        s.reopen(closed: entry)
        XCTAssertEqual(order(s), "other | now 1 2")
        XCTAssertTrue(s.closed.isEmpty)
    }

    func testClosingAChildAloneGoesBackToItsOpener() {
        var s = session("other")
        let now = s.currentID
        let new = s.openAtEnd(url("found"), title: "found")
        s.select(new)
        s.close(group: s.currentGroup.id)
        XCTAssertEqual(s.currentID, now)
    }

    func testClosingEverythingLeavesOneEmptyTab() {
        var s = session()
        s.close(group: s.currentGroup.id)
        XCTAssertEqual(s.allTabs.count, 1)
        XCTAssertNil(s.current.url)
        // It goes away once another tab is in use.
        let new = s.openAtEnd(url("a"), title: "a")
        s.select(new)
        XCTAssertEqual(order(s), "a")
    }

    func testReordering() {
        var s = session("a", "b")
        let a = s.group(of: id("a", s))!.id, b = s.group(of: id("b", s))!.id
        s.move(.group(b), .before, .group(a))
        XCTAssertEqual(order(s), "now | b | a")
        for name in ["1", "2"] { s.openFromCurrent(url(name), title: name) }
        s.move(.tab(id("2", s)), .before, .tab(id("now", s)))
        XCTAssertEqual(order(s), "2 now 1 | b | a")
    }

    func testJoiningAndLeavingGroups() {
        var s = session("a", "b")
        s.move(.group(s.group(of: id("a", s))!.id), .join, .group(s.group(of: id("b", s))!.id))
        XCTAssertEqual(order(s), "now | b a")
        s.detach(id("a", s))
        XCTAssertEqual(order(s), "now | b | a")
        s.move(.tab(id("a", s)), .after, .tab(id("now", s)))
        XCTAssertEqual(order(s), "now a | b")
        // A tab dropped on itself, or alone beside its own group, stays.
        s.move(.tab(id("b", s)), .join, .group(s.group(of: id("b", s))!.id))
        XCTAssertEqual(order(s), "now a | b")
    }

    func testOpeningAFolderMakesOneGroup() {
        var s = session("other")
        let first = s.openTogether([SavedPage(url: url("x"), title: "x"), SavedPage(url: url("y"), title: "y")], name: "朝")
        XCTAssertEqual(order(s), "now | other | x y")
        XCTAssertEqual(s.group(of: first!)?.displayName, "朝")
    }

    func testSavingAndReading() throws {
        var s = session("a")
        s.openFromCurrent(url("1"), title: "1")
        s.close(group: s.group(of: id("a", s))!.id)
        let read = try JSONDecoder().decode(TabSession.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(order(read), "now 1")
        XCTAssertEqual(read.currentID, s.currentID)
        XCTAssertEqual(read.closed.count, 1)
    }
}

final class DropAimTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID(), t1 = UUID(), t2 = UUID()
    private func cell(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(x: x, y: y, width: 100, height: 100) }

    /// a and b side by side, then the open group c with t1 and t2.
    private func targets(dragging: TabSession.Spot) -> [DropAim.Target] {
        func one(_ spot: TabSession.Spot, _ frame: CGRect, _ card: CGRect?, _ parent: UUID?, _ order: Int) -> DropAim.Target {
            .init(spot: spot, frame: frame, card: card, parent: parent, order: order, isDragged: spot == dragging)
        }
        return [
            one(.group(a), cell(0, 0), cell(0, 0), nil, 0), one(.group(b), cell(120, 0), cell(120, 0), nil, 1),
            one(.group(c), CGRect(x: 0, y: 120, width: 220, height: 200), nil, nil, 2),
            one(.tab(t1), cell(0, 160), cell(0, 160), c, 0), one(.tab(t2), cell(120, 160), cell(120, 160), c, 1),
        ]
    }

    private func aimA(_ x: CGFloat, _ y: CGFloat) -> DropAim.Result? {
        DropAim.aim(card: cell(x, y), draggedParent: nil, draggedOrder: 0, targets: targets(dragging: .group(a)))
    }

    func testPartlyOverAnotherCardReorders() {
        XCTAssertEqual(aimA(80, 0), .init(spot: .group(b), side: .after))
        XCTAssertEqual(aimA(150, 10), .init(spot: .group(b), side: .after))
    }

    func testAlmostExactlyOverAnotherCardJoins() {
        XCTAssertEqual(aimA(125, 5), .init(spot: .group(b), side: .join))
    }

    func testNearItsOwnPlaceNothingHappens() { XCTAssertNil(aimA(10, 10)) }

    func testOverAnOpenGroupItTakesAPlaceAmongItsTabs() {
        XCTAssertEqual(aimA(-40, 150), .init(spot: .tab(t1), side: .before))
        XCTAssertEqual(aimA(160, 150), .init(spot: .tab(t2), side: .after))
    }

    func testATabInItsOwnGroupOnlyReorders() {
        let result = DropAim.aim(card: cell(120, 160), draggedParent: c, draggedOrder: 0, targets: targets(dragging: .tab(t1)))
        XCTAssertEqual(result, .init(spot: .tab(t2), side: .after))
    }

    func testATabPulledOutOfItsGroupLandsAmongTheGroups() {
        let result = DropAim.aim(card: cell(150, 10), draggedParent: c, draggedOrder: 0, targets: targets(dragging: .tab(t1)))
        XCTAssertEqual(result, .init(spot: .group(b), side: .after))
    }

    func testClosingManyComesBackAsItWas() throws {
        var s = TabSession()
        s.select(s.openAtEnd(url("a")))
        for name in ["b", "c"] { s.openFromCurrent(url(name)) }
        for name in ["d", "e"] { s.openAtEnd(url(name)) }
        let before = s.groups, current = s.currentID
        for ids in [s.allPages, s.others(than: [s.currentID]), s.older(than: 2, keeping: [s.currentID])] {
            var t = s
            let entry = try XCTUnwrap(t.close(tabs: ids))
            XCTAssertEqual(t.closed.count, 1)
            var read = try JSONDecoder().decode(TabSession.self, from: JSONEncoder().encode(t))
            let first = try XCTUnwrap(read.reopen(closed: entry))
            if read.current.url == nil { read.select(first) }
            XCTAssertEqual(read.groups.map { $0.tabs.map(\.id) }, before.map { $0.tabs.map(\.id) })
            XCTAssertEqual(read.groups.map(\.id), before.map(\.id))
            XCTAssertEqual(read.currentID, current)
        }
    }
}
