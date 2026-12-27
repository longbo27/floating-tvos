import Foundation
import XCTest
@testable import BiliCore

final class LiveServiceTests: XCTestCase {
    private func service() -> LiveService {
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [LiveFixture.self]
        return LiveService(session: URLSession(configuration: settings))
    }

    func testShortNumberResolvesCanonicalRoomAndCorrespondingHost() async throws {
        let room = try await service().room(id: 7)
        XCTAssertEqual(room.id, 10887)
        XCTAssertEqual(room.shortID, 7)
        XCTAssertEqual(LiveSupport.gift.destination(for: room)?.absoluteString, "https://live.bilibili.com/10887")
        XCTAssertEqual(LiveSupport.message.destination(for: room)?.absoluteString, "https://live.bilibili.com/10887")
        XCTAssertEqual(LiveSupport.guardPlan.destination(for: room)?.query, "uid=77889")
        XCTAssertEqual(room.title, "大屏直播")
        XCTAssertEqual(room.host, "主播甲")
        XCTAssertEqual(room.hostID, 77889)
        XCTAssertEqual(room.category, "旅行")
        XCTAssertEqual(room.cover?.absoluteString, "https://i1.hdslb.com/live.jpg")
        XCTAssertEqual(room.viewers, 123)
        XCTAssertTrue(room.isLive)
    }

    func testCanonicalLookupRetainsShortNumberAndRejectsInvalidAliases() async throws {
        let room = try await service().room(id: 10887)
        XCTAssertEqual(room.id, 10887)
        XCTAssertEqual(room.shortID, 7)
        for invalid in [-1, 0, room.id] {
            let normalized = LiveRoom(id: room.id, title: room.title, host: room.host, cover: nil,
                                      category: room.category, viewers: nil, isLive: true, shortID: invalid)
            XCTAssertNil(normalized.shortID)
            XCTAssertEqual(normalized.id, room.id)
        }
    }

    func testReplayAndMissingOrMismatchedHostInformation() async throws {
        let api = service()
        let room = try await api.room(id: 8)
        XCTAssertFalse(room.isLive)
        XCTAssertNil(room.shortID)
        XCTAssertNil(room.hostID)
        XCTAssertNil(room.cover)
        XCTAssertNil(room.viewers)
        let mismatch = try await api.room(id: 10)
        XCTAssertEqual(mismatch.hostID, 77889)
        XCTAssertNotEqual(mismatch.host, "主播甲")
        do {
            _ = try await api.room(id: 11)
            XCTFail("A different room cannot supply the host ID")
        } catch LiveServiceError.invalidResponse {}
    }

    func testSignedHLSUsesNativeFormatAndActualQualityWithBackups() async throws {
        let stream = try await service().source(id: 7)
        XCTAssertEqual(stream.quality, "超清")
        XCTAssertEqual(stream.urls.map(\.absoluteString), [
            "https://a.bilivideo.com/live/index.m3u8?q=aa%2Fb+z&order=one",
            "https://b.bilivideo.cn/live/index.m3u8?q=aa%2Fb+z&order=two",
            "https://c.bilivideo.com/stream.m3u8"
        ])
    }

    func testOfflineHiddenEncryptedAndRestrictedStreamsStayUnavailable() async {
        let api = service()
        let expected: [(Int, LiveServiceError)] = [
            (0, .notFound), (8, .offline), (9, .offline), (10, .restricted), (11, .restricted),
            (12, .restricted), (13, .unsupported), (14, .limited), (15, .notFound),
            (16, .invalidResponse), (17, .limited), (18, .restricted), (19, .connection),
            (20, .invalidResponse), (21, .restricted)
        ]
        for (id, errorCode) in expected {
            do {
                _ = try await api.source(id: id)
                XCTFail("Unexpected access for \(id)")
            } catch {
                XCTAssertEqual(error as? LiveServiceError, errorCode, "room \(id)")
            }
        }
    }
}

private final class LiveFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.host, "api.live.bilibili.com")
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let roomID = Int(parameters.first { $0.name == "room_id" }?.value ?? "") ?? 0
        let (status, json) = response(path: url.path, id: roomID, query: parameters)
        let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func response(path: String, id: Int, query: [URLQueryItem]) -> (Int, String) {
        switch path {
        case "/room/v1/Room/get_info":
            if id == 8 {
                return (200, #"{"code":0,"data":{"room_id":8,"live_status":2,"user_cover":"https://example.org/x.jpg"}}"#)
            }
            if id == 10 { return (200, #"{"code":0,"data":{"room_id":10,"live_status":1,"uid":77889}}"#) }
            return (200, #"""
                {"code":0,"data":{"room_id":10887,"short_id":7,"uid":77889,"title":" 大屏直播 ",
                  "live_status":1,"area_name":"旅行","online":123,"user_cover":"//i1.hdslb.com/live.jpg"}}
                """#)
        case "/live_user/v1/Master/info":
            XCTAssertEqual(query, [URLQueryItem(name: "uid", value: "77889")])
            return (200, #"{"code":0,"data":{"room_id":10887,"info":{"uid":77889,"uname":"主播甲"}}}"#)
        case "/xlive/web-room/v2/index/getRoomPlayInfo":
            XCTAssertEqual(query.first { $0.name == "protocol" }?.value, "1")
            switch id {
            case 7:
                return (200, #"""
                    {"code":0,"data":{"room_id":10887,"short_id":7,"live_status":1,"playurl_info":{"playurl":{
                      "g_qn_desc":[{"qn":400,"desc":"蓝光"},{"qn":250,"desc":"超清"}],
                      "stream":[{"protocol_name":"http_hls","format":[
                        {"format_name":"ts","codec":[{"codec_name":"avc","current_qn":250,
                          "base_url":"/stream.m3u8","url_info":[{"host":"https://c.bilivideo.com"}]}]},
                        {"format_name":"fmp4","codec":[{"codec_name":"avc","current_qn":250,"drm":false,
                          "base_url":"/live/index.m3u8?q=aa%2Fb+z","url_info":[
                            {"host":"http://unsafe.bilivideo.com"},
                            {"host":"https://untrusted.example"},
                            {"host":"https://127.0.0.1"},
                            {"host":"https://a.bilivideo.com.example.org"},
                            {"host":"https://a.bilivideo.com:8888"},
                            {"host":"https://user@b.bilivideo.cn"},
                            {"host":"https://a.bilivideo.com","extra":"&order=one"},
                            {"host":"https://a.bilivideo.com","extra":"&order=one"},
                            {"host":"https://b.bilivideo.cn/","extra":"&order=two"}]}]}]}]}}}}
                    """#)
            case 8: return (200, #"{"code":0,"data":{"room_id":8,"live_status":2}}"#)
            case 9: return (200, #"{"code":0,"data":{"room_id":9,"live_status":0}}"#)
            case 10: return (200, #"{"code":0,"data":{"room_id":10,"live_status":1,"encrypted":true}}"#)
            case 11: return (200, #"{"code":0,"data":{"room_id":11,"live_status":1,"is_hidden":true}}"#)
            case 12: return (200, #"{"code":0,"data":{"room_id":12,"live_status":1,"is_locked":true}}"#)
            case 13:
                return (200, #"""
                    {"code":0,"data":{"room_id":13,"live_status":1,"playurl_info":{"playurl":{
                      "stream":[{"protocol_name":"http_hls","format":[{"format_name":"fmp4","codec":[
                        {"codec_name":"avc","current_qn":250,"base_url":"/video.flv",
                         "url_info":[{"host":"https://a.bilivideo.com"}]},
                        {"codec_name":"avc","current_qn":250,"drm":true,"base_url":"/video.m3u8",
                         "url_info":[{"host":"https://a.bilivideo.com"}]}]}]}]}}}}
                    """#)
            case 14: return (200, #"{"code":-352,"data":"blocked"}"#)
            case 15: return (200, #"{"code":1,"data":[]}"#)
            case 16: return (200, "<html></html>")
            case 17: return (429, "")
            case 18: return (403, "")
            case 19: return (502, "")
            case 20: return (200, #"{"code":0,"data":{"room_id":9999,"live_status":1}}"#)
            case 21: return (200, #"{"code":0,"data":{"room_id":21,"live_status":1}}"#)
            default: break
            }
        default: break
        }
        XCTFail("Unexpected request")
        return (500, "")
    }
}
