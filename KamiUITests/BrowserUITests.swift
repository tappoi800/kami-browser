import XCTest

/// Uses the pages in `site`, served on port 8123 by CI. "localhost" and "127.0.0.1" stand for two different sites.
final class BrowserUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-fresh"]
        app.launchEnvironment["KAMI_OPEN"] = "http://localhost:8123/index.html"
        if name.contains("testTakingAPartAway") || name.contains("testLinksOfAKeptPage") { app.launchEnvironment["KAMI_NOTICE_SECONDS"] = "90" }
        app.launch()
        XCTAssertTrue(app.webViews.staticTexts["テストの入口"].waitForExistence(timeout: 40), "the first page did not open")
    }

    private func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.7)
        let folder = URL(fileURLWithPath: "/tmp/kami-shots")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent(name + ".png"))
    }

    private func link(_ name: String) -> XCUIElement { app.webViews.links[name].firstMatch }
    private func see(_ text: String, _ timeout: TimeInterval = 10) -> Bool { app.webViews.staticTexts[text].waitForExistence(timeout: timeout) }

    private func notice(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let label = app.staticTexts.matching(NSPredicate(format: "identifier == 'notice' AND label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 6), "no notice: \(text)", file: file, line: line)
    }

    private func openBehind(_ name: String) {
        link(name).press(forDuration: 1)
        let item = app.buttons["新規タブで開く"]
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.tap()
        notice("裏で開きました")
    }

    func testTabsAndGroups() {
        shot("1-page")
        link("一番目").press(forDuration: 1)
        XCTAssertTrue(app.buttons["新規タブで開く"].waitForExistence(timeout: 5))
        shot("2-link-menu")
        app.buttons["新規タブで開く"].tap()
        notice("裏で開きました")
        openBehind("二番目")
        openBehind("三番目")
        Thread.sleep(forTimeInterval: 2)
        app.buttons["タブ一覧"].tap()
        XCTAssertTrue(app.staticTexts["タブ 4"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "tab").allElementsBoundByIndex.map(\.label),
                       ["テストの入口", "一番目のページ", "二番目のページ", "三番目のページ"])
        shot("3-tabs")

        // Drag the last tab onto the first one's place.
        let tabs = app.buttons.matching(identifier: "tab")
        let first = tabs.element(boundBy: 0).coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.4))
        tabs.element(boundBy: 3).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.8, thenDragTo: first)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(tabs.allElementsBoundByIndex.map(\.label), ["三番目のページ", "テストの入口", "一番目のページ", "二番目のページ"])

        app.buttons["たたむ"].tap()
        XCTAssertTrue(app.buttons["stack"].waitForExistence(timeout: 4))
        shot("4-folded")
        app.buttons["stack"].tap()
        XCTAssertTrue(app.buttons["たたむ"].waitForExistence(timeout: 4))

        app.buttons["グループをフォルダに保存"].tap()
        XCTAssertTrue(app.staticTexts["グループの保存先"].waitForExistence(timeout: 4))
        shot("5-save-group")
        app.buttons["新規作成"].tap()
        notice("に保存しました")

        // Pull the list down to close it.
        app.staticTexts["tab-count"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        XCTAssertTrue(app.staticTexts["tab-count"].waitForNonExistence(timeout: 5))

        app.buttons["ブックマーク一覧"].tap()
        XCTAssertTrue(app.navigationBars["ブックマーク"].waitForExistence(timeout: 5))
        shot("6-bookmarks")
        app.staticTexts["三番目のページ"].firstMatch.tap()
        XCTAssertTrue(app.buttons["全部開く（4）"].waitForExistence(timeout: 5))
        shot("7-folder")
        app.buttons["全部開く（4）"].tap()
        XCTAssertTrue(see("三番目のページ"))
        XCTAssertEqual(app.buttons["タブ一覧"].value as? String, "8")
    }

    func testBackReturnsToTheOpener() {
        link("一番目").press(forDuration: 1)
        app.buttons["開いてすぐ移動"].tap()
        XCTAssertTrue(see("一番目のページ"))
        app.buttons["戻る"].tap()
        XCTAssertTrue(see("テストの入口"))
        link("二番目").tap()
        XCTAssertTrue(see("二番目のページ"))
        app.buttons["戻る"].tap()
        XCTAssertTrue(see("テストの入口"))
        XCTAssertEqual(app.buttons["タブ一覧"].value as? String, "2")
    }

    func testMovesThatWereNotMeantAreStopped() {
        // A transparent advert over a link.
        let hidden = app.webViews.links["隠された記事"].firstMatch
        hidden.tap()
        notice("透明な広告を止めました")
        shot("8-veil")
        XCTAssertTrue(app.webViews.staticTexts["テストの入口"].exists)
        app.webViews.links["隠された記事"].firstMatch.tap()
        XCTAssertTrue(see("一番目のページ"), "the second press did not reach the link")
        app.buttons["戻る"].tap()
        XCTAssertTrue(see("テストの入口"))

        app.webViews.buttons["別タブの広告"].tap()
        notice("別サイトのタブを止めました")
        XCTAssertEqual(app.buttons["タブ一覧"].value as? String, "1")

        link("アプリへ").tap()
        notice("アプリへの移動を止めました")

        app.webViews.buttons["あとで勝手に移動"].tap()
        Thread.sleep(forTimeInterval: 4)
        XCTAssertTrue(app.webViews.staticTexts["テストの入口"].exists, "the page moved by itself")

        // An ordinary link to another site works; with the strong block it does not.
        app.buttons["移動ブロック"].tap()
        notice("強いブロック")
        link("外のサイト").tap()
        notice("別サイトへの移動を止めました")
        app.buttons["移動ブロック"].tap()
        notice("普段のブロック")
        link("外のサイト").tap()
        XCTAssertTrue(see("外のページ"))
    }

    func testBookmarkAndSearchAndBars() {
        app.buttons["ブックマークに追加"].tap()
        XCTAssertTrue(app.staticTexts["ブックマークの追加先"].waitForExistence(timeout: 5))
        shot("9-bookmark")
        app.buttons["完了"].firstMatch.tap()
        notice("あとで整理 に入れました")

        app.webViews.firstMatch.swipeUp()
        shot("10-bars-hidden")
        XCTAssertFalse(app.buttons["タブ一覧"].isHittable)
        app.webViews.firstMatch.swipeDown()
        app.webViews.firstMatch.swipeDown()
        XCTAssertTrue(app.buttons["タブ一覧"].isHittable)

        app.buttons["新しいタブで検索"].tap()
        let field = app.textFields["search-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        shot("11-search")
        field.typeText("localhost:8123/two.html\n")
        XCTAssertTrue(see("二番目のページ"))
        XCTAssertEqual(app.buttons["タブ一覧"].value as? String, "2")

        app.buttons["このページの操作"].tap()
        XCTAssertTrue(app.buttons["再読み込み"].waitForExistence(timeout: 5))
        shot("12-page-menu")
    }

    func testStrokesOnTheBottomBar() {
        openBehind("一番目")
        let bar = app.buttons["タブ一覧"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        bar.press(forDuration: 0.05, thenDragTo: bar.withOffset(CGVector(dx: -130, dy: 0)))
        XCTAssertTrue(see("一番目のページ"))
        bar.press(forDuration: 0.05, thenDragTo: bar.withOffset(CGVector(dx: 130, dy: 0)))
        XCTAssertTrue(see("テストの入口"))
        bar.press(forDuration: 0.05, thenDragTo: bar.withOffset(CGVector(dx: 0, dy: 45)))
        XCTAssertTrue(app.buttons["全画面を終わる"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["タブ一覧"].isHittable)
        shot("13-full-screen")
        app.buttons["全画面を終わる"].tap()
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertTrue(app.buttons["タブ一覧"].isHittable)
        bar.press(forDuration: 0.05, thenDragTo: bar.withOffset(CGVector(dx: 0, dy: -160)))
        XCTAssertTrue(app.staticTexts["tab-count"].waitForExistence(timeout: 5))
    }

    func testTabsComeBackAfterRestart() {
        openBehind("一番目")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.terminate()
        app.launchArguments = ["-keep"]
        app.launchEnvironment = [:]
        app.launch()
        if !see("テストの入口", 30) {
            shot("98-second-start")
            XCTFail("nothing after the second start, state \(app.state.rawValue)")
        }
        XCTAssertEqual(app.buttons["タブ一覧"].value as? String, "2")
    }

    private func openMenu(_ entry: String) {
        app.buttons["メニュー"].tap()
        let row = app.buttons[entry].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no \(entry) in the menu")
        if !row.isHittable { app.swipeUp() }
        row.tap()
    }

    func testTwoPages() {
        link("一番目").press(forDuration: 1)
        XCTAssertTrue(app.buttons["もう1つの画面で開く"].waitForExistence(timeout: 5))
        app.buttons["もう1つの画面で開く"].tap()
        XCTAssertTrue(see("一番目のページ"))
        XCTAssertTrue(app.webViews.staticTexts["テストの入口"].exists, "the first page went away")
        let grip = app.otherElements["split-grip"]
        XCTAssertTrue(grip.waitForExistence(timeout: 4))
        shot("20-two-pages")
        // To the lower end: the upper page stays.
        let from = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.96)))
        XCTAssertTrue(grip.waitForNonExistence(timeout: 5))
        XCTAssertTrue(see("テストの入口"))
        XCTAssertEqual(app.buttons["タブ一覧"].value as? String, "2")
    }

    func testAProfileWithAPassword() {
        continueAfterFailure = true
        openMenu("プロフィール")
        XCTAssertTrue(app.buttons["新しいプロフィール"].waitForExistence(timeout: 5))
        app.buttons["新しいプロフィール"].tap()
        let name = app.textFields["profile-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Secret")
        app.secureTextFields["new-password"].tap()
        app.secureTextFields["new-password"].typeText("abcd12")
        app.secureTextFields["new-password-again"].tap()
        app.secureTextFields["new-password-again"].typeText("abcd12")
        shot("21-new-profile")
        let make = app.buttons["make-profile"]
        if !make.isHittable { app.swipeUp() }
        make.tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Secret'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        // Out to the page and in again by the chip.
        app.navigationBars.buttons.firstMatch.tap()
        let chip = app.buttons["Secret"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        shot("22-menu")
        chip.tap()
        // Empty profile: the search opens.
        XCTAssertTrue(app.textFields["search-field"].waitForExistence(timeout: 8))
        app.buttons["やめる"].tap()
        XCTAssertEqual(app.buttons["タブ一覧"].value as? String, "1")
        shot("23-secret")

        // After the app has ended it is locked, and the everyday profile shows.
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 1.5)
        app.terminate()
        app.launchArguments = ["-keep"]
        app.launchEnvironment = [:]
        app.launch()
        XCTAssertTrue(see("テストの入口", 30))
        app.buttons["メニュー"].tap()
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        chip.tap()
        let password = app.secureTextFields["unlock-password"]
        XCTAssertTrue(password.waitForExistence(timeout: 5))
        password.tap()
        password.typeText("wrong\n")
        XCTAssertTrue(app.staticTexts["パスワードが違います。"].waitForExistence(timeout: 8))
        shot("24-unlock")
        password.tap()
        password.typeText("abcd12\n")
        XCTAssertTrue(app.textFields["search-field"].waitForExistence(timeout: 10))
    }

    private func pageMenu(_ entry: String) {
        app.buttons["このページの操作"].tap()
        XCTAssertTrue(app.buttons[entry].waitForExistence(timeout: 5))
        if !app.buttons[entry].isHittable { app.swipeUp() }
        app.buttons[entry].tap()
    }

    func testTakingAPartAwayAndKeepingThePage() {
        continueAfterFailure = true
        let advert = app.webViews.staticTexts["じゃまな広告"]
        XCTAssertTrue(advert.waitForExistence(timeout: 5))
        let place = advert.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        pageMenu("項目を消す")
        XCTAssertTrue(app.buttons["消す"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.5)
        place.tap()
        shot("25-pick")
        app.buttons["消す"].tap()
        notice("消しました")
        XCTAssertTrue(advert.waitForNonExistence(timeout: 5))

        // In the background: the page can be used meanwhile.
        pageMenu("全体スクショ")
        notice("裏で撮影しています")
        link("一番目").tap()
        XCTAssertTrue(see("一番目のページ"), "the page cannot be used while it is photographed")
        shot("26-working")
        app.buttons["戻る"].tap()
        XCTAssertTrue(see("テストの入口"))
        openWhenDone("全体スクショを保存しました")
        XCTAssertTrue(app.buttons["写真アプリに送る"].waitForExistence(timeout: 6))
        Thread.sleep(forTimeInterval: 1)
        shot("27-whole-page")
        app.buttons["viewer-back"].tap()
        XCTAssertTrue(app.buttons["viewer-back"].waitForNonExistence(timeout: 5), "the viewer does not close")
        XCTAssertTrue(app.buttons["タブ一覧"].waitForExistence(timeout: 5))

        pageMenu("ページを保存")
        shot("28-keeping")
        openWhenDone("ページを保存しました")
        XCTAssertTrue(app.staticTexts["viewer-title"].waitForExistence(timeout: 6))
        XCTAssertTrue(see("テストの入口"), "the kept page shows nothing")
        XCTAssertFalse(advert.exists && advert.isHittable, "the part taken away is back on the kept page")
        shot("28-kept-page")
        // Reading on moves the page and takes the bars away.
        for _ in 0..<3 where app.buttons["viewer-back"].isHittable { app.webViews.firstMatch.swipeUp() }
        shot("29-kept-page-reading")
        XCTAssertFalse(app.buttons["viewer-back"].isHittable, "the kept page does not scroll")
        for _ in 0..<3 where !app.buttons["viewer-back"].isHittable { app.webViews.firstMatch.swipeDown() }
        app.buttons["viewer-back"].tap()
        XCTAssertTrue(app.buttons["viewer-back"].waitForNonExistence(timeout: 5), "the viewer does not close")

        // The list in the menu opens it too.
        openMenu("保存ページ")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'テストの入口'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        shot("30-kept-list")
        row.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["削除"].waitForExistence(timeout: 6))
        shot("31-kept-menu")
        app.buttons["削除"].tap()
        notice("削除しました")
        XCTAssertTrue(row.waitForNonExistence(timeout: 6))
        shot("32-kept-deleted")
        app.buttons["元に戻す"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 6), "what was deleted does not come back")
        row.press(forDuration: 1.2)
        app.buttons["開く"].tap()
        XCTAssertTrue(app.buttons["viewer-close"].waitForExistence(timeout: 6))
        shot("33-kept-from-menu")
        app.buttons["viewer-close"].tap()
        XCTAssertTrue(app.buttons["viewer-close"].waitForNonExistence(timeout: 5), "× does not close")
        row.tap()
        XCTAssertTrue(app.staticTexts["viewer-title"].waitForExistence(timeout: 6))
        app.buttons["今のサイトを開く"].tap()
        XCTAssertTrue(app.buttons["タブ一覧"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons["タブ一覧"].value as? String, "2")
    }

    /// The page with the lecture notes is kept, then what its links lead to, and all is read from there.
    func testLinksOfAKeptPage() {
        /// A mark may stand behind the words of a link.
        func begins(_ words: String) -> XCUIElement { app.webViews.links.matching(NSPredicate(format: "label BEGINSWITH %@", words)).firstMatch }
        app.terminate()
        app.launchEnvironment["KAMI_OPEN"] = "http://localhost:8123/course.html"
        app.launch()
        XCTAssertTrue(see("講義の配布ページ", 40))
        pageMenu("ページを保存")
        openWhenDone("ページを保存しました")
        XCTAssertTrue(app.buttons["viewer-more"].waitForExistence(timeout: 6))
        XCTAssertTrue(begins("第1回").waitForExistence(timeout: 10))

        app.buttons["viewer-more"].tap()
        XCTAssertTrue(app.buttons["リンクを選んで保存"].waitForExistence(timeout: 5))
        shot("40-viewer-menu")
        app.buttons["リンクを選んで保存"].tap()
        XCTAssertTrue(app.staticTexts["choice-words"].waitForExistence(timeout: 5))
        begins("第1回").tap()
        XCTAssertTrue(app.staticTexts["1件を選びました"].waitForExistence(timeout: 5))
        app.buttons["画面の分"].tap()
        XCTAssertTrue(app.staticTexts["4件を選びました"].waitForExistence(timeout: 5))
        shot("41-choosing")
        app.buttons["保存"].tap()
        let end = app.staticTexts.matching(NSPredicate(format: "identifier == 'notice' AND label CONTAINS '3件を保存'")).firstMatch
        XCTAssertTrue(end.waitForExistence(timeout: 90))
        XCTAssertTrue(end.label.contains("「第4回」は保存できませんでした"), end.label)
        shot("42-links-kept")

        begins("第1回").tap()
        XCTAssertTrue(app.staticTexts["viewer-title"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["viewer-title"].label, "第1回")
        shot("43-pdf")
        app.buttons["viewer-back"].tap()
        begins("第2回").tap()
        let words = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Lecture 2 line 3'")).firstMatch
        let isRead = words.waitForExistence(timeout: 30)
        shot("44-word")
        XCTAssertTrue(isRead, "the Word file does not show")
        app.buttons["viewer-back"].tap()
        begins("第3回").tap()
        XCTAssertTrue(see("第3回の資料"))
        begins("配布ページへ").tap()
        XCTAssertTrue(begins("第4回").waitForExistence(timeout: 10))

        // Scrolled first: the bars leave meanwhile and everything moves.
        app.webViews.firstMatch.swipeUp()
        Thread.sleep(forTimeInterval: 1.5)
        begins("参考").press(forDuration: 1.2)
        let keep = app.buttons["リンク先を保存"].waitForExistence(timeout: 6)
        shot("45-kept-link-menu")
        XCTAssertTrue(keep, "no menu for a link")
        app.buttons["リンク先を保存"].tap()
        let one = app.staticTexts.matching(NSPredicate(format: "identifier == 'notice' AND label CONTAINS '1件を保存しました'")).firstMatch
        XCTAssertTrue(one.waitForExistence(timeout: 60))
        // The bars left while reading on.
        app.webViews.firstMatch.swipeDown()
        XCTAssertTrue(app.buttons["viewer-close"].waitForExistence(timeout: 5))
        app.buttons["viewer-close"].tap()
        XCTAssertTrue(app.buttons["viewer-close"].waitForNonExistence(timeout: 5))

        openMenu("保存ページ")
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS 'localhost、'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 6))
        shot("46-family")
        XCTAssertEqual(rows.count, 1, "only the page itself stands in the list")
        XCTAssertTrue(rows.firstMatch.label.contains("中に4件"), rows.firstMatch.label)
        rows.firstMatch.press(forDuration: 1.2)
        app.buttons["削除"].tap()
        notice("中の4件も一緒に削除しました")
        app.buttons["元に戻す"].tap()
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 6))
        XCTAssertTrue(rows.firstMatch.label.contains("中に4件"), rows.firstMatch.label)
    }

    private func openWhenDone(_ text: String) {
        let label = app.staticTexts.matching(NSPredicate(format: "identifier == 'notice' AND label CONTAINS %@", text)).firstMatch
        guard label.waitForExistence(timeout: 60) else {
            shot("99-no-notice")
            return XCTFail("no notice: \(text)")
        }
        app.buttons["notice-action"].tap()
    }

    func testANewTabFromAllTabs() {
        app.buttons["タブ一覧"].tap()
        XCTAssertTrue(app.buttons["新しいタブ"].waitForExistence(timeout: 5))
        shot("31-tabs-plus")
        app.buttons["新しいタブ"].tap()
        XCTAssertTrue(app.textFields["search-field"].waitForExistence(timeout: 5))
        app.buttons["やめる"].tap()
        XCTAssertTrue(see("テストの入口"))
        // Pulled down, the menu closes.
        app.buttons["メニュー"].tap()
        let title = app.navigationBars["メニュー"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        shot("32-menu-edge")
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)))
        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "the menu did not close")
    }

    func testSettings() {
        openMenu("設定")
        XCTAssertTrue(app.staticTexts["テーマ"].waitForExistence(timeout: 5))
        shot("33-settings-half")
        app.swipeUp()
        shot("34-settings-end")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '自作JavaScript'")).firstMatch.waitForExistence(timeout: 5))
    }
}
