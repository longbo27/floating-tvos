import XCTest

@MainActor
final class LiveRoomUITests: XCTestCase {
    private let app = XCUIApplication()
    private let remote = XCUIRemote.shared

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func openDirectory(preview: Bool) {
        continueAfterFailure = false
        app.launchArguments = ["-UITesting"] + (preview ? ["-LiveFixture"] : [])
        app.launch()
        XCTAssertTrue(app.buttons["hero.play"].waitForExistence(timeout: 10))
        remote.press(.up)
        remote.press(.right)
        XCTAssertTrue(app.buttons["nav.直播"].hasFocus)
        remote.press(.select)
        XCTAssertTrue(app.buttons["live.refresh"].waitForExistence(timeout: 6))
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'live.room.'"))
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 22))
        remote.press(.down)
        XCTAssertTrue(cards.firstMatch.hasFocus)
        if preview { XCTAssertTrue(app.buttons["live.room.760727"].hasFocus) }
    }

    func testLiveRoomSupport() {
        openDirectory(preview: true)
        remote.press(.select)
        XCTAssertTrue(app.buttons["live.pause"].waitForExistence(timeout: 6))
        capture("直播间操作")
        XCTAssertTrue(app.buttons["live.pause"].hasFocus)
        remote.press(.playPause)
        XCTAssertTrue(app.buttons["live.pause"].label.contains("继续"))
        remote.press(.playPause)
        remote.press(.right)
        remote.press(.right)
        XCTAssertTrue(app.buttons["live.gift"].hasFocus)
        remote.press(.select)
        XCTAssertTrue(app.buttons["support.gift"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["support.gift"].hasFocus)
        XCTAssertEqual(app.buttons["support.gift"].value as? String, "已选")
        capture("直播送礼")
        remote.press(.right)
        remote.press(.select)
        XCTAssertEqual(app.buttons["support.guard"].value as? String, "已选")
        XCTAssertTrue(app.buttons["support.alternate"].waitForExistence(timeout: 3))
        capture("直播上舰")
        remote.press(.right)
        remote.press(.select)
        XCTAssertEqual(app.buttons["support.message"].value as? String, "已选")
        capture("直播醒目留言")
        remote.press(.menu)
        XCTAssertTrue(app.buttons["live.message"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["live.message"].hasFocus)
        remote.press(.menu)
        XCTAssertTrue(app.buttons["live.room.760727"].waitForExistence(timeout: 5))
    }

    func testHiddenControlsAndGuardFallback() {
        openDirectory(preview: true)
        remote.press(.select)
        XCTAssertTrue(app.buttons["live.canvas"].waitForExistence(timeout: 13))
        remote.press(.select)
        XCTAssertTrue(app.buttons["live.pause"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["live.pause"].hasFocus)
        for _ in 0..<3 { remote.press(.right) }
        XCTAssertTrue(app.buttons["live.guard"].hasFocus)
        remote.press(.select)
        let alternate = app.buttons["support.alternate"]
        XCTAssertTrue(alternate.waitForExistence(timeout: 4))
        XCTAssertEqual(alternate.label, "直播间码")
        remote.press(.down)
        if app.buttons["support.close"].hasFocus { remote.press(.left) }
        XCTAssertTrue(alternate.hasFocus)
        remote.press(.select)
        XCTAssertEqual(alternate.label, "大航海码")
        XCTAssertTrue(app.staticTexts["扫码进入直播间"].exists)
        capture("上舰备用")
        remote.press(.select)
        XCTAssertEqual(alternate.label, "直播间码")
        remote.press(.right)
        remote.press(.select)
        XCTAssertTrue(app.buttons["live.guard"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["live.guard"].hasFocus)
        remote.press(.menu)
    }

    func testPublicStream() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RUN_LIVE_TEST"] == "1")
        openDirectory(preview: false)
        Thread.sleep(forTimeInterval: 1.8)
        capture("直播列表")
        remote.press(.select)
        XCTAssertTrue(app.buttons["live.pause"].waitForExistence(timeout: 46))
        capture("直播实播")
        Thread.sleep(forTimeInterval: 8)
        remote.press(.up)
        XCTAssertTrue(app.buttons["live.pause"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["live.pause"].hasFocus)
        remote.press(.right)
        remote.press(.right)
        XCTAssertTrue(app.buttons["live.gift"].hasFocus)
        remote.press(.select)
        XCTAssertTrue(app.buttons["support.gift"].waitForExistence(timeout: 4))
        Thread.sleep(forTimeInterval: 4)
        capture("房间礼物")
        remote.press(.right)
        remote.press(.select)
        XCTAssertEqual(app.buttons["support.guard"].value as? String, "已选")
        capture("房间上舰")
        remote.press(.menu)
        remote.press(.menu)
        XCTAssertTrue(app.buttons["live.refresh"].waitForExistence(timeout: 6))
    }
}
