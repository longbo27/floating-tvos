import Foundation
import XCTest
@testable import BiliCore

final class HistoryServiceTests: XCTestCase {
    func testLatestPartOfEachUploadWinsEvenAfterARewind() throws {
        let page = try parse(#"""
        {"code":0,"data":{"cursor":{"max":114002003004,"view_at":1700100200,"business":"archive"},"list":[
          {"title":"旅行","duration":600,"progress":510,"view_at":1700100200,
           "history":{"business":"archive","bvid":"BV1AbCdEfG23","cid":31,"page":1}},
          {"title":"风景","progress":-1,"duration":52,"view_at":1700100300,
           "history":{"business":"archive","bvid":"BV1AbCdEfG24","cid":32}},
          {"title":"旅行","author_name":"小王","tag_name":"摄影","cover":"//i0.hdslb.com/a.jpg",
           "duration":420,"progress":13,"view_at":1700100400,"is_finish":1,"videos":3,
           "history":{"business":"archive","dt":3,"bvid":"BV1AbCdEfG23","cid":44756894759,"page":2,"part":"清晨"}}
        ]}}
        """#)
        XCTAssertEqual(page.records.map(\.id), ["BV1AbCdEfG23", "BV1AbCdEfG24"])
        let first = try XCTUnwrap(page.records.first)
        XCTAssertEqual(first.video.author, "小王")
        XCTAssertEqual(first.video.cover?.scheme, "https")
        XCTAssertEqual(first.video.category, "摄影")
        XCTAssertEqual(first.video.cid, 44_756_894_759)
        XCTAssertEqual(first.page, VideoPage(cid: 44_756_894_759, title: "清晨", duration: 420))
        XCTAssertEqual(first.resumeAt, 13)
        XCTAssertEqual(first.watchedAt, Date(timeIntervalSince1970: 1_700_100_400))
        let finished = try XCTUnwrap(page.records.last)
        XCTAssertTrue(finished.completed)
        XCTAssertEqual(finished.resumeAt, 0)
        XCTAssertEqual(finished.progress, 1)
        XCTAssertEqual(page.next, HistoryCursor(max: 114_002_003_004, viewAt: 1_700_100_200, business: "archive"))
    }

    func testNonUploadsAndInvalidEntriesDoNotBecomePlayable() throws {
        let page = try parse(#"""
        {"code":0,"data":{"list":[
          null,{"title":false},{"title":"直播","history":{"business":"live","bvid":"BV1AbCdEfG20","cid":21}},
          {"title":"剧集","history":{"business":"pgc","bvid":"BV1AbCdEfG21","cid":22}},
          {"title":"番剧","history":{"business":"archive","bvid":"BV1AbCdEfG22","cid":23,"epid":55}},
          {"title":"视频已失效","history":{"business":"archive","bvid":"BV1AbCdEfG23","cid":24}},
          {"title":"缺少分P","history":{"business":"archive","bvid":"BV1AbCdEfG24","cid":0}},
          {"title":"编号错误","history":{"business":"archive","bvid":"bad","cid":2}},
          {"title":"原片","progress":240,"duration":200,"cover":"https://example.org/a",
           "history":{"business":"archive","bvid":"BV1AbCdEfG25","cid":123,"page":3}},
          {"title":"分集","progress":12,"show_title":"开场","history":{"business":"archive","bvid":"BV1AbCdEfG26","cid":124}}
        ]}}
        """#)
        XCTAssertEqual(page.records.map(\.page.title), ["第 3 集", "开场"])
        XCTAssertNil(page.records.first?.video.cover)
        XCTAssertEqual(page.records.first?.seconds, 200)
        XCTAssertEqual(page.records.first?.completed, true)
        XCTAssertEqual(page.records.last?.resumeAt, 12)
        XCTAssertNil(page.next)
    }

    func testEmptyPageAndRepeatedCursorEndPagination() throws {
        let cursor = HistoryCursor(max: 100, viewAt: 42, business: "archive")
        let data = Data(#"""
        {"code":0,"data":{"cursor":{"max":100,"view_at":42,"business":"archive"},
        "list":[{"title":"原片","history":{"business":"archive","bvid":"BV1AbCdEfG25","cid":123}}]}}
        """#.utf8)
        let page = try HistoryService.parse(data, cursor: cursor)
        XCTAssertEqual(page.records.count, 1)
        XCTAssertNil(page.next)
        let empty = try parse(#"{"code":0,"data":{"cursor":{"max":1,"view_at":1,"business":"pgc"},"list":null}}"#)
        XCTAssertTrue(empty.records.isEmpty)
        XCTAssertNil(empty.next)
    }

    func testErrorsAndMissingCredential() async throws {
        for (json, expected) in [(#"{"code":-101}"#, HistoryError.signedOut),
                                 (#"{"code":-352}"#, .rateLimited),
                                 (#"{"code":0,"data":{}}"#, .invalidResponse)] {
            XCTAssertThrowsError(try parse(json)) { XCTAssertEqual($0 as? HistoryError, expected) }
        }
        do {
            _ = try await makeService(reads: 0).fetch()
            XCTFail("Anonymous requests should stop before transport")
        } catch HistoryError.signedOut {}
    }

    func testReadOnlyCursorRequestsStopAfterThreeUnsupportedPages() async throws {
        let service = makeService()
        let first = try await service.fetch()
        XCTAssertTrue(first.records.isEmpty)
        XCTAssertEqual(first.next, HistoryCursor(max: 3, viewAt: 97, business: "pgc"))
        let next = try await service.fetch(cursor: first.next)
        XCTAssertEqual(next.records.first?.resumeAt, 25)
        XCTAssertNil(next.next)
    }

    func testLogoutWhileRequestIsInFlightDiscardsReturnedHistory() async throws {
        do {
            _ = try await makeService(reads: 1).fetch(cursor: HistoryCursor(max: 3, viewAt: 97, business: "pgc"))
            XCTFail("A signed-out account's rows must not be delivered")
        } catch is CancellationError {}
    }

    private func parse(_ string: String) throws -> HistoryPage {
        try HistoryService.parse(Data(string.utf8))
    }

    private func makeService(reads: Int = 100) -> HistoryService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HistoryFixture.self]
        let session = URLSession(configuration: config)
        let account = BiliAccount(session: session, store: FixtureSession(remaining: reads))
        return HistoryService(session: session, account: account)
    }
}

private final class FixtureSession: AccountStore, @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Int
    init(remaining: Int) { self.remaining = remaining }

    func read() -> Data? {
        lock.withLock {
            guard remaining > 0 else { return nil }
            remaining -= 1
            return Data(#"{"value":"synthetic"}"#.utf8)
        }
    }
    func save(_ data: Data) { XCTFail("History should only read the session") }
    func remove() { XCTFail("History should only read the session") }
}

private final class HistoryFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "api.bilibili.com")
        XCTAssertEqual(url.path, "/x/web-interface/history/cursor")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Cookie") == "SESSDATA=synthetic")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        func value(_ key: String) -> String? { query.first { $0.name == key }?.value }
        XCTAssertEqual(value("type"), "archive")
        XCTAssertEqual(value("ps"), "20")
        let index = Int(value("max") ?? "0")!
        if index > 0 {
            XCTAssertEqual(value("view_at"), String(100 - index))
            XCTAssertEqual(value("business"), "pgc")
        }
        let body = index < 3
            ? #"{"code":0,"data":{"cursor":{"max":\#(index + 1),"view_at":\#(99 - index),"business":"pgc"},"list":[{"title":"剧集","history":{"business":"pgc"}}]}}"#
            : #"{"code":0,"data":{"list":[{"title":"旅行","progress":25,"duration":200,"history":{"business":"archive","bvid":"BV1AbCdEfG24","cid":7}}]}}"#
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
