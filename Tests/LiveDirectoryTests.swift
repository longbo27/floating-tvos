import Foundation
import XCTest
@testable import BiliCore

final class LiveDirectoryTests: XCTestCase {
    private func directory(_ fixture: DirectoryFixture.Type = DirectoryFixture.self) -> LiveDirectory {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [fixture]
        config.httpCookieStorage = nil
        return LiveDirectory(session: URLSession(configuration: config))
    }

    func testPopularIsRankedDeduplicatedAndPagedAcrossSections() async throws {
        let service = directory()
        let first = try await service.rooms(category: .popular, page: 1)
        let second = try await service.rooms(category: .popular, page: 2)
        let end = try await service.rooms(category: .popular, page: 3)
        XCTAssertEqual(first.count, 20)
        XCTAssertEqual(second.count, 3)
        XCTAssertTrue(end.isEmpty)
        XCTAssertEqual((first + second).map(\.id), Array((1...23).reversed()))
        let top = try XCTUnwrap(first.first)
        XCTAssertEqual(top.hostID, 1023)
        XCTAssertEqual(top.viewers, 230)
        XCTAssertEqual(top.cover?.absoluteString, "https://i1.hdslb.com/a.jpg")
        XCTAssertEqual(top.category, "科技")
        XCTAssertTrue(top.isLive)
    }

    func testOutdoorVerifiesSubareaAndDoesNotGuessBroadcasterOrAudience() async throws {
        let rooms = try await directory().rooms(category: .outdoor, page: 1)
        XCTAssertEqual(rooms.count, 1)
        let room = try XCTUnwrap(rooms.first)
        XCTAssertEqual(room.id, 8_000_000_001)
        XCTAssertEqual(room.title, "山里走走")
        XCTAssertEqual(room.host, "小舟")
        XCTAssertNil(room.hostID)
        XCTAssertNil(room.viewers)
        XCTAssertEqual(room.cover?.absoluteString, "https://i0.hdslb.com/cover.jpg")
    }

    func testAreaUsesServerPaginationAndStopsOnEmptyPage() async throws {
        let service = directory()
        let second = try await service.rooms(category: .events, page: 2)
        XCTAssertEqual(second.map(\.id), [42])
        XCTAssertEqual(second.first?.hostID, 4_000_000_080)
        let end = try await service.rooms(category: .events, page: 3)
        XCTAssertTrue(end.isEmpty)
    }

    func testAlternativePublicListingsOnUnavailableEndpoint() async throws {
        let popular = try await directory(IndexUnavailable.self).rooms(category: .popular, page: 1)
        XCTAssertEqual(popular.map(\.id), [42])
        let knowledge = try await directory().rooms(category: .knowledge, page: 1)
        XCTAssertEqual(knowledge.count, 20)
        XCTAssertTrue(knowledge.allSatisfy { $0.category == "科技" })
    }

    func testAccessLimitDoesNotTriggerOtherEndpoints() async throws {
        do {
            _ = try await directory().rooms(category: .online, page: 1)
            XCTFail("Expected an access limit")
        } catch LiveDirectoryError.rateLimited {}
    }
}

private final class IndexUnavailable: DirectoryFixture {
    override var indexAvailable: Bool { false }
}

private class DirectoryFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    var indexAvailable: Bool { true }

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "api.live.bilibili.com")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertFalse(request.httpShouldHandleCookies)
        let (status, json) = response(for: url)
        let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func response(for url: URL) -> (Int, String) {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        func value(_ name: String) -> String? { query?.first { $0.name == name }?.value }
        XCTAssertEqual(value("platform"), "web")
        switch url.path {
        case "/xlive/web-interface/v1/index/getList":
            guard indexAvailable else { return (503, "") }
            let cards = (1...23).map { i in
                #"""
                {"roomid":\#(i),"uid":\#(1000+i),"title":"课堂","uname":"小东","online":\#(i*10),
                 "area_v2_parent_id":11,"area_v2_name":"科技","cover":"//i1.hdslb.com/a.jpg",
                 "status":true,"is_ad":false,"watched_show":{"num":999999}}
                """#
            }.joined(separator: ",")
            return (200, #"""
            {"code":0,"data":{"room_list":[{"list":[\#(cards)]},{"list":[
                null,{"roomid":23,"title":"重复","uname":"小东","online":1,"area_v2_parent_id":11},
                {"roomid":0,"title":"空号","uname":"小东","area_v2_parent_id":11},
                {"roomid":71,"title":"广告","uname":"小东","area_v2_parent_id":2,"is_ad":1},
                {"roomid":72,"title":"下播","uname":"小东","area_v2_parent_id":6,"status":false},
                {"roomid":73,"title":"语音","uname":"小东","area_v2_parent_id":14},
                {"roomid":74,"title":"电台","uname":"小东","area_v2_parent_id":5}
            ]}]}}
            """#)
        case "/room/v3/area/getRoomList":
            XCTAssertEqual(value("sort_type"), "online")
            switch value("parent_area_id") {
            case "10":
                XCTAssertEqual(value("area_id"), "368")
                return (200, #"""
                {"code":0,"data":{"list":[
                  {"roomid":8000000001,"title":" 山里走走 ","uname":" 小舟 ","parent_id":10,"area_id":368,
                   "mid":800,"up_id":999,"watched_show":{"num":300},"cover":"https://example.org/no.png",
                   "system_cover":"http://i0.hdslb.com/cover.jpg"},
                  {"roomid":82,"title":"其他","uname":"小舟","parent_id":10,"area_id":646},
                  {"roomid":83,"title":"锁定","uname":"小舟","parent_id":10,"area_id":368,"is_locked":true},
                  {"roomid":84,"title":"加密","uname":"小舟","parent_id":10,"area_id":368,"encrypted":1},
                  {"roomid":85,"title":"轮播","uname":"小舟","parent_id":10,"area_id":368,"live_status":2}
                ]}}
                """#)
            case "2": return (200, #"{"code":-352,"data":[]}"#)
            case "11": return (404, "")
            case "13", "0":
                XCTAssertEqual(value("area_id"), "0")
                if value("parent_area_id") == "13" {
                    XCTAssertEqual(value("page_size"), "20")
                    if value("page") == "3" { return (200, #"{"code":0,"data":{"count":21,"list":[]}}"#) }
                    XCTAssertEqual(value("page"), "2")
                }
                return (200, #"""
                {"code":0,"data":{"list":[{"roomid":42,"uid":4000000080,"title":"决赛","uname":"小东",
                 "area_v2_parent_id":13,"area_v2_id":561,"live_status":1,"online":17825}]}}
                """#)
            default: break
            }
        default: break
        }
        XCTFail("Unexpected directory request")
        return (500, "")
    }
}
