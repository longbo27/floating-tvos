import XCTest
@testable import BiliCore

final class LiveModelsTests: XCTestCase {
    func testRoomInputAndCanonicalization() {
        for value in [" 006 \n", "https://live.bilibili.com/6?from=search",
                      "http://live.bilibili.com/blanc/6", "https://m.live.bilibili.com/h5/6/#anchor"] {
            XCTAssertEqual(LiveRoom.parseID(value), 6, value)
        }
        for bad in ["0", "-3", "https://live.bilibili.com.evil.invalid/6", "https://example.com@live.bilibili.com/6",
                    "https://live.bilibili.com:8443/6", "https://live.bilibili.com/6/7", "file:///6",
                    "https://live.bilibili.com/x/6", "https://live.bilibili.com/%2F6",
                    "bilibili://live/6", "1?uid=111", "99999999999999999999999999", "+4"] {
            XCTAssertNil(LiveRoom.parseID(bad), bad)
        }
    }

    func testPhoneDestinationsContainOnlyTheRoomOrConfirmedHost() {
        let room = LiveRoom(id: 760727, title: "https://invalid.site", host: "?uid=123", cover:nil,
                            category:"", viewers:nil, isLive:true, hostID:397672)
        XCTAssertEqual(LiveSupport.gift.destination(for: room)?.absoluteString, "https://live.bilibili.com/760727")
        XCTAssertEqual(LiveSupport.message.destination(for: room), LiveSupport.gift.destination(for: room))
        XCTAssertEqual(LiveSupport.guardPlan.destination(for: room)?.absoluteString,
                       "https://live.bilibili.com/p/html/live-app-guard-info/index.html?uid=397672")
    }

    func testMissingHostUsesOfficialRoomAndInvalidRoomCannotCreateCode() {
        for value: Int? in [nil, 0, -1] {
            let room = LiveRoom(id: 27, title:"", host:"", cover:nil, category:"", viewers:nil, isLive:true, hostID:value)
            XCTAssertEqual(LiveSupport.guardPlan.destination(for: room)?.absoluteString,"https://live.bilibili.com/27")
        }
        let invalid = LiveRoom(id:0, title:"", host:"", cover:nil, category:"", viewers:nil, isLive:true, hostID:1)
        for kind in LiveSupport.allCases { XCTAssertNil(kind.destination(for: invalid)) }
    }
}
