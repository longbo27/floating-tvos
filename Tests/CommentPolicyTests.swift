import XCTest
@testable import BiliCore

final class CommentPolicyTests: XCTestCase {
    func testProjectionIsTheFreshInstallDefaultAndStandardMatchesPreviousDefaults() {
        var policy = CommentPolicy()
        XCTAssertTrue(policy.projectorEnabled)
        XCTAssertFalse(policy.hasDisplayAdjustments)
        XCTAssertEqual([policy.opacity, policy.area, policy.size, policy.speed, policy.density],
                       [100, 50, 42, 75, 12])
        XCTAssertTrue(policy.bold && policy.outline)

        policy.applyDisplayPreset(projector: false)
        XCTAssertFalse(policy.projectorEnabled)
        XCTAssertFalse(policy.hasDisplayAdjustments)
        XCTAssertEqual([policy.opacity, policy.area, policy.size, policy.speed, policy.density],
                       [85, 50, 36, 100, 24])
        XCTAssertTrue(policy.bold && policy.outline)
        policy.applyDisplayPreset(projector: true)
        XCTAssertEqual(policy, CommentPolicy())
    }

    func testLegacyPreferencesKeepTheirOriginalColorsAndCustomValues() throws {
        let saved = #"""
            {"enabled":false,"scrolling":true,"top":false,"bottom":true,"reversed":false,
             "colored":true,"special":true,"collapse":false,"protectSubtitles":false,"avoidFaces":true,
             "bold":false,"outline":false,"level":4,"opacity":70,"area":25,"size":56,
             "speed":125,"density":6,"keywords":["剧透"],"expressions":["[0-9]"],"senders":["abc"]}
            """#
        let policy = try JSONDecoder().decode(CommentPolicy.self, from: Data(saved.utf8))
        XCTAssertNil(policy.projector)
        XCTAssertFalse(policy.projectorEnabled)
        XCTAssertTrue(policy.hasDisplayAdjustments)
        XCTAssertEqual([policy.opacity, policy.area, policy.size, policy.speed, policy.density],
                       [70, 25, 56, 125, 6])
        XCTAssertFalse(policy.bold || policy.outline)
        XCTAssertEqual(try JSONDecoder().decode(CommentPolicy.self, from: JSONEncoder().encode(policy)), policy)
    }

    func testPresetsLeaveVisibilityFiltersAndBlocklistsUntouched() {
        var expected = CommentPolicy()
        expected.enabled = false
        expected.scrolling = false
        expected.top = false
        expected.bottom = false
        expected.reversed = false
        expected.colored = false
        expected.special = true
        expected.collapse = false
        expected.protectSubtitles = false
        expected.avoidFaces = true
        expected.level = 8
        expected.keywords = ["屏蔽"]
        expected.expressions = ["[0-9]"]
        expected.senders = ["abc"]
        var policy = expected
        policy.applyDisplayPreset(projector: false)
        XCTAssertFalse(policy.hasDisplayAdjustments)
        policy.bold = false
        policy.outline = false
        policy.area = 25
        policy.applyDisplayPreset(projector: true)
        XCTAssertEqual(policy, expected)
    }

    func testFineTuningPersistsWithoutReapplyingPresetOrFilteringOutColoredText() throws {
        var policy = CommentPolicy()
        policy.speed = 50
        policy.size = 48
        policy.outline = false
        let saved = try JSONDecoder().decode(CommentPolicy.self, from: JSONEncoder().encode(policy))
        XCTAssertEqual(saved, policy)
        XCTAssertTrue(saved.projectorEnabled)
        XCTAssertTrue(saved.hasDisplayAdjustments)
        XCTAssertEqual(saved.filtered([item(1, 1, "红", color: 0xFF0000)]).count, 1)
    }

    func item(_ id: Int64, _ mode: Int, _ text: String, weight: Int = 5, color: Int = 0xFFFFFF) -> Danmaku {
        Danmaku(id: id, time: Double(id), mode: mode, size: 25, color: color, text: text, weight: weight, sender: "s" + String(id))
    }

    func testFiltersCombine() {
        let comments = [item(1, 1, "前方高能"), item(2, 4, "底部"), item(3, 5, "顶部"), item(4, 6, "逆向"),
                        item(5, 1, "前 方高能"), item(6, 1, "用户"), item(7, 1, "剧透"), item(8, 1, "数字123"),
                        item(9, 1, "低权重", weight: 1), item(10, 1, "红色", color: 0xFF0000), item(11, 1, "前方高能")]
        var filter = CommentPolicy()
        filter.reversed = false
        filter.bottom = false
        filter.colored = false
        filter.level = 3
        filter.senders = ["s6"]
        filter.keywords = ["剧透"]
        filter.expressions = ["[0-9]+"]
        XCTAssertEqual(filter.filtered(comments).map(\.id), [1, 3, 11])
        filter.enabled = false
        XCTAssertTrue(filter.filtered(comments).isEmpty)
    }

    func testHighStrengthAndZeroWeight() {
        var filter = CommentPolicy()
        let samples = [item(1, 1, "未赋权重", weight: 0), item(2, 1, "普通", weight: 10), item(3, 5, "优先", weight: 11)]
        XCTAssertEqual(filter.filtered(samples).count, 3)
        filter.level = 10
        XCTAssertEqual(filter.filtered(samples).map(\.id), [3])
    }

    func testDenseTimelineIsBoundedAndMonotonic() {
        var lanes = CommentLanes()
        var lastAt = [Int: Double]()
        var emitted = 0
        for i in 0..<8192 {
            let now = Double(i) * 0.003
            if let row = lanes.reserve(mode: 1, time: now, count: 10, width: 358, speed: 200, duration: 11) {
                XCTAssertTrue((0..<10).contains(row))
                XCTAssertGreaterThanOrEqual(now - (lastAt[row] ?? -2), 2 - 1e-9)
                lastAt[row] = now
                emitted += 1
            }
        }
        XCTAssertGreaterThan(emitted, 100)
        XCTAssertLessThanOrEqual(emitted, 130)
    }

    func testAdvancedOnlyDisplaysText() {
        var policy = CommentPolicy()
        policy.special = true
        let input = [item(1, 7, #"[0,0,"1",5,"你好"]"#), item(2, 8, "script"), item(3, 7, "bad")]
        XCTAssertEqual(policy.filtered(input).map(\.text), ["你好"])
    }

    func testLanesProtectFixedAndOpposingCaptions() {
        var lanes = CommentLanes()
        func slot(_ mode: Int, _ time: Double) -> Int? {
            lanes.reserve(mode: mode, time: time, count: 2, width: 150, speed: 200, duration: 9)
        }
        XCTAssertEqual(slot(1, 1), 0)
        XCTAssertEqual(slot(4, 1.1), 1)
        XCTAssertNil(slot(1, 1.3))
        XCTAssertEqual(slot(1, 2), 0)
        XCTAssertNil(slot(6, 4))
        XCTAssertEqual(slot(6, 10.2), 1)
    }
}
