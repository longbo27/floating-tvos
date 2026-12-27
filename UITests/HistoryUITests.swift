import XCTest

@MainActor
final class HistoryUITests: XCTestCase {
    private let app = XCUIApplication()
    private let remote = XCUIRemote.shared

    private func capture(_ name: String) {
        let snapshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        snapshot.name = name
        snapshot.lifetime = .keepAlways
        add(snapshot)
    }

    private func openHistory() {
        continueAfterFailure = false
        app.launchArguments += ["-UITesting", "-HistoryFixture"]
        app.launch()
        XCTAssertTrue(app.buttons["home.resume"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons["home.resume"].value as? String, "看到 08:42")
        capture("测试继续观看")
        remote.press(.up)
        for _ in 0..<5 { remote.press(.right) }
        XCTAssertTrue(app.buttons["nav.历史"].hasFocus)
        remote.press(.select)
        XCTAssertTrue(app.buttons["history.refresh"].waitForExistence(timeout: 4))
        let first = app.buttons["history.play.BV1knSMzvEic"]
        XCTAssertTrue(first.waitForExistence(timeout: 4))
        XCTAssertEqual(first.value as? String, "看到 08:42")
        XCTAssertEqual(app.buttons["history.play.BV19uStzCEC2"].value as? String, "看到 00:55")
        XCTAssertFalse(app.buttons["清空本机历史"].exists)
        capture("测试账号历史")
    }

    func testAccountHistoryIncludesAllLengthsAndKeepsLocalSeparate() {
        openHistory()
        remote.press(.down)
        let local = app.buttons["history.local"]
        if app.buttons["history.account"].hasFocus { remote.press(.right) }
        if app.buttons["history.refresh"].hasFocus { remote.press(.left) }
        XCTAssertTrue(local.hasFocus)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["还没有观看记录"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["history.play.BV1knSMzvEic"].exists)
    }

    func testLiveResumeFromPhonePosition() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RUN_LIVE_TEST"] == "1", "需要实际视频播放服务")
        openHistory()
        remote.press(.down)
        remote.press(.down)
        let first = app.buttons["history.play.BV1knSMzvEic"]
        if !first.hasFocus { remote.press(.left) }
        XCTAssertTrue(first.hasFocus)
        remote.press(.select)
        Thread.sleep(forTimeInterval: 12)
        remote.press(.playPause)
        Thread.sleep(forTimeInterval: 1)
        capture("模拟进度续播")
        // AVKit consumes the first Menu press to hide its controls. The underlying
        // SwiftUI buttons can still exist in the accessibility tree behind the movie.
        for _ in 0..<3 {
            remote.press(.menu)
            Thread.sleep(forTimeInterval: 0.8)
            if first.exists && first.hasFocus { break }
            if app.buttons["nav.历史"].exists && app.buttons["nav.历史"].hasFocus { break }
        }
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        capture("返回历史")
        let navigation = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'nav.'"))
        for _ in 0..<4 {
            if navigation.allElementsBoundByIndex.contains(where: { $0.hasFocus }) { break }
            remote.press(.up)
        }
        for _ in 0..<5 {
            if app.buttons["nav.首页"].hasFocus { break }
            remote.press(.left)
        }
        XCTAssertTrue(app.buttons["nav.首页"].hasFocus)
        remote.press(.select)
        let resume = app.buttons["home.resume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 4))
        let label = try XCTUnwrap(resume.value as? String)
        capture("电视接着看")
        let seconds = label.split(separator: " ").last?.split(separator: ":").compactMap { Int($0) }.reduce(0) { 60 * $0 + $1 }
        XCTAssertTrue((523...550).contains(seconds ?? 0), label)
    }
}
