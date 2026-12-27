import XCTest

@MainActor
final class FloatingUITests: XCTestCase {
    private let app = XCUIApplication()
    private let remote = XCUIRemote.shared

    override func setUp() async throws {
        continueAfterFailure = false
        app.launchArguments += ["-UITesting"]
        app.launch()
        XCTAssertTrue(app.buttons["hero.play"].waitForExistence(timeout: 10))
    }

    private func press(_ button: XCUIRemote.Button, times: Int = 1) {
        for _ in 0..<times { remote.press(button) }
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testDetailsAndFiltering() {
        XCTAssertTrue(app.buttons["hero.play"].hasFocus)
        press(.right)
        XCTAssertTrue(app.buttons["hero.detail"].hasFocus)
        press(.select)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 6))
        press(.right)
        press(.select)
        XCTAssertTrue(app.buttons["bookmark"].label.contains("已添加"))
        press(.right)
        capture("详情")
        press(.select)
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 6))
        capture("弹幕设置")
        press(.down)
        press(.right, times: 2)
        press(.select)
        capture("显示设置")
        press(.menu)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 5))
        press(.menu)
        XCTAssertTrue(app.buttons["hero.detail"].waitForExistence(timeout: 5))
    }

    func testNavigationAndLocalLists() {
        press(.up)
        capture("焦点")
        XCTAssertTrue(app.buttons["nav.首页"].hasFocus)
        press(.right)
        XCTAssertTrue(app.buttons["nav.直播"].hasFocus)
        press(.right)
        press(.select)
        XCTAssertTrue(app.staticTexts["主题频道"].waitForExistence(timeout: 4))
        capture("频道")
        press(.right)
        press(.select)
        XCTAssertTrue(app.textFields["query"].waitForExistence(timeout: 4))
        capture("搜索")
        press(.right)
        press(.select)
        XCTAssertTrue(app.staticTexts["还没有添加视频"].waitForExistence(timeout: 3))
        press(.right)
        press(.select)
        XCTAssertTrue(app.staticTexts["还没有观看记录"].waitForExistence(timeout: 3))
        press(.right)
        press(.select)
        XCTAssertTrue(app.buttons["account.danmaku"].waitForExistence(timeout: 3))
        capture("我的")
        let enhancement = app.buttons["account.upscale"]
        XCTAssertEqual(enhancement.value as? String, "已开启")
        press(.down)
        XCTAssertTrue(app.buttons["account.login"].hasFocus)
        press(.down)
        XCTAssertTrue(enhancement.hasFocus)
        press(.select)
        XCTAssertEqual(enhancement.value as? String, "已关闭")
        press(.select)
        XCTAssertEqual(enhancement.value as? String, "已开启")
        capture("AI超分开关")
        press(.left)
        XCTAssertTrue(app.buttons["account.danmaku"].hasFocus)
        press(.right)
        XCTAssertTrue(enhancement.hasFocus)
        press(.up)
        XCTAssertTrue(app.buttons["account.login"].hasFocus)
    }

    func testLiveGrid() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RUN_LIVE_TEST"] == "1", "需要热门列表")
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'card.'"))
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 12))
        press(.down)
        capture("网格焦点")
        press(.down, times: 3)
        press(.right)
        capture("网格滚动")
        press(.select)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 5))
        press(.menu)
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 5))
    }

    func testLiveLongFormSelection() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RUN_LIVE_TEST"] == "1", "需要热门列表")
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'card.'"))
        func checkMinimum(_ minutes: Int) throws {
            XCTAssertEqual(app.buttons["duration.\(minutes)"].value as? String, "已选")
            XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 15))
            let visible = cards.allElementsBoundByIndex
            XCTAssertFalse(visible.isEmpty)
            for card in visible {
                let text = try XCTUnwrap(card.value as? String)
                let duration = text.split(separator: ":").compactMap { Int($0) }.reduce(0) { 60 * $0 + $1 }
                XCTAssertGreaterThanOrEqual(duration, minutes * 60, text)
            }
        }
        try checkMinimum(15)
        press(.down)
        press(.right, times: 3)
        press(.up)
        capture("选取时长")
        let hour = app.buttons["duration.60"]
        if !hour.hasFocus { press(.left) }
        XCTAssertTrue(hour.hasFocus)
        press(.select)
        try checkMinimum(60)
        capture("一小时以上")
    }

    func testLivePlayerUpscaleToggle() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RUN_LIVE_TEST"] == "1", "需要可播放的 B 站视频")
        press(.select)
        Thread.sleep(forTimeInterval: 14)
        press(.playPause)
        press(.up)
        press(.right, times: 2)
        capture("播放中切换超分")
        press(.select)
        let disabled = app.cells["AI 超分 · 已关闭 · 按下开启"]
        XCTAssertTrue(disabled.waitForExistence(timeout: 4))
        XCTAssertTrue(disabled.hasFocus)
        press(.select)
        let automatic = app.cells.matching(NSPredicate(format: "label ENDSWITH %@", "按下关闭")).firstMatch
        XCTAssertTrue(automatic.waitForExistence(timeout: 4))
        XCTAssertTrue(automatic.hasFocus)
    }

    func testLivePlayback() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RUN_LIVE_TEST"] == "1", "联网播放测试需要 B 站接口")
        press(.select)
        Thread.sleep(forTimeInterval: 14)
        capture("播放与弹幕")
        press(.playPause)
        Thread.sleep(forTimeInterval: 1)
        capture("暂停与控制栏")
        press(.up)
        capture("操作栏")
        press(.right)
        capture("弹幕按钮")
        press(.select)
        Thread.sleep(forTimeInterval: 0.8)
        capture("操作菜单")
        press(.down)
        press(.select)
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 5))
        press(.right)
        press(.select)
        capture("类型过滤")
        press(.left)
        press(.select)
        press(.down)
        let projector = app.buttons["settings.preset.projector"]
        XCTAssertTrue(projector.hasFocus)
        XCTAssertEqual(projector.value as? String, "已选")
        press(.right)
        press(.select)
        XCTAssertEqual(app.buttons["settings.preset.standard"].value as? String, "已选")
        press(.left)
        press(.select)
        XCTAssertEqual(projector.value as? String, "已选")
        capture("投影设置")
        press(.down)
        press(.right, times: 2)
        press(.select)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(app.buttons["filter.人脸防挡"].value as? String, "已开启")
        capture("防挡开关")
        press(.menu)
        Thread.sleep(forTimeInterval: 1)
        capture("返回播放器")
        press(.playPause)
        Thread.sleep(forTimeInterval: 4)
        capture("继续观看")
        for _ in 0..<3 {
            press(.menu)
            if app.buttons["hero.play"].waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(app.buttons["hero.play"].waitForExistence(timeout: 6))
        capture("播放进度")
        XCTAssertTrue(app.buttons["hero.play"].label.contains("继续播放"), app.buttons["hero.play"].label)
    }
}
