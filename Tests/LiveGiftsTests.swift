import Foundation
import XCTest
@testable import BiliCore

final class LiveGiftsTests: XCTestCase {
    private func service() -> LiveGifts {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftFixture.self]
        return LiveGifts(session: URLSession(configuration: config))
    }

    func testOnlyOrdinaryEntriesInRoomOrder() async throws {
        let gifts = try await service().list(roomID: 1)
        XCTAssertEqual(gifts.map(\.id), [3, 1])
        XCTAssertEqual(gifts.map(\.name), ["花束", "雪人"])
        XCTAssertEqual(gifts.first?.imageURL?.absoluteString, "https://s1.hdslb.com/bfs/live/flower.png")
        XCTAssertNil(gifts.last?.imageURL)
    }

    func testDiscardsUnsafeAndActiveImageURLs() async throws {
        let gifts = try await service().list(roomID: 2)
        XCTAssertEqual(gifts.count, 8)
        XCTAssertTrue(gifts.allSatisfy { $0.imageURL == nil })
    }

    func testLimitsPreviewsAfterFilteringAndDeduplication() async throws {
        let gifts = try await service().list(roomID: 3)
        XCTAssertEqual(gifts.map(\.id), Array(1...12))
    }

    func testEmptyRoomListRetriesWithVerifiedRoomAndArea() async throws {
        let gifts = try await service().list(roomID: 4)
        XCTAssertEqual(gifts.map(\.id), [8])
        let mismatched = try await service().list(roomID: 5)
        XCTAssertTrue(mismatched.isEmpty)
    }

    func testErrorsDoNotTriggerOtherRequests() async {
        let cases: [(Int, LiveServiceError)] = [(0, .notFound), (-1, .notFound), (6, .limited),
                                                (7, .limited), (8, .invalidResponse), (9, .restricted)]
        for (room, expected) in cases {
            do {
                _ = try await service().list(roomID: room)
                XCTFail("Expected failure for room \(room)")
            } catch {
                XCTAssertEqual(error as? LiveServiceError, expected)
            }
        }
    }
}

private final class GiftFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "api.live.bilibili.com")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let (status, json) = fixture(url)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func fixture(_ url: URL) -> (Int, String) {
        if url.path == "/room/v1/Room/get_info" {
            XCTAssertTrue(["room_id=4", "room_id=5"].contains(url.query))
            return (200, #"{"code":0,"data":{"room_id":44,"short_id":4,"parent_area_id":2,"area_id":3}}"#)
        }
        XCTAssertEqual(url.path, "/xlive/web-room/v1/giftPanel/roomGiftList")
        let suffix = "&platform=pc&source=live"
        switch url.query {
        case "room_id=1" + suffix:
            return panel("""
                {"gift_id":3},{"gift_id":2},{"gift_id":3},{"gift_id":-1},{"gift_id":0},{"gift_id":1},
                {"gift_id":true},{"gift_id":"bad"},{"gift_id":4},{"gift_id":5},{"gift_id":6},
                {"gift_id":7,"special":{"special_type":3}},{"gift_id":8,"special":{"is_use":0}},
                {"gift_id":9,"gift_scene":{"scene":"traffic_gift"}},{"gift_id":10},{"gift_id":11},{"gift_id":12},
                {"gift_id":13},{"gift_id":14},{"gift_id":15},{"gift_id":16},{"gift_id":17}
                """, """
                {"id":99,"name":"不在房间面板"},{"id":1,"name":"雪人"},{"id":-1,"name":"无效"},
                {"id":2,"name":"冰雪盲盒"},{"id":3,"name":" 花束 ","img_basic":"//s1.hdslb.com/bfs/live/flower.png"},
                {"id":3,"name":"不应覆盖"},{"id":4,"name":"测 试礼物"},{"id":5,"name":"抽奖券"},
                {"id":6,"name":"甲","gift_type":6},{"id":7,"name":"乙"},{"id":8,"name":"丙"},{"id":9,"name":"丁"},
                {"id":10,"name":"戊","corner_mark":"互动"},{"id":11,"name":"己","draw":1},
                {"id":12,"name":null},{"id":13,"name":"庚","gift_attrs":[6]},
                {"id":14,"name":"人气票"},{"id":15,"name":"ＴＥＳＴ"},{"id":16,"name":"  "}
                """)
        case "room_id=2" + suffix:
            let images = ["file:///bfs/a.png", "https://s1.hdslb.com.example.org/bfs/x.png",
                          "https://s1.hdslb.com:444/bfs/a.png", "https://other.hdslb.com/bfs/a.jpg",
                          "https://s1.hdslb.com/bfs/x.svg", "https://s1.hdslb.com/bfs/x.png?query=1",
                          "https://foo@s1.hdslb.com/bfs/a.png", "https://s1.hdslb.com/other/x.png"]
            let definitions = images.enumerated().map { index, image in
                #"{"id":\#(index + 1),"name":"星星","img_basic":"\#(image)"}"#
            }.joined(separator: ",")
            return panel(entries(images.count), definitions)
        case "room_id=3" + suffix:
            return panel(#"{"gift_id":1},"# + entries(20),
                         (1...20).reversed().map { #"{"id":\#($0),"name":"礼物\#($0)"}"# }.joined(separator: ","))
        case "room_id=4" + suffix, "room_id=5" + suffix:
            return panel("", #"{"id":99,"name":"未授权的全局条目"}"#)
        case "room_id=44" + suffix + "&area_parent_id=2&area_id=3":
            return panel(#"{"gift_id":8}"#, #"{"id":8,"name":"花束"}"#)
        case "room_id=6" + suffix: return (429, "")
        case "room_id=7" + suffix: return (200, #"{"code":-352,"data":"wait"}"#)
        case "room_id=8" + suffix: return (200, "<html>")
        case "room_id=9" + suffix: return (403, "")
        default:
            XCTFail("Unexpected request")
            return (500, "")
        }
    }

    private func entries(_ count: Int) -> String {
        (1...count).map { #"{"gift_id":\#($0)}"# }.joined(separator: ",")
    }

    private func panel(_ rows: String, _ definitions: String) -> (Int, String) {
        (200, """
        {"code":0,"data":{"gift_data":{"room_gift_list":{"gold_list":[\(rows)]}},
        "gift_config":{"base_config":{"list":[\(definitions)]}}}}
        """)
    }
}
