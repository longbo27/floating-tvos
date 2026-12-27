import Foundation
import XCTest
@testable import BiliCore

final class DanmakuTests: XCTestCase {
    func testParsesLargeIdentifiersUnicodeAndMissingZeroTimestamp() throws {
        // Unsorted items. Include unrelated fixed32, fixed64, integer and message fields.
        let later: [UInt8] = [
            8, 0x80, 0xFE, 0xB3, 0x98, 0x8B, 0xC7, 0xD6, 0xC7, 0x1F,
            16, 0xDC, 0x0B, 24, 5, 32, 18, 40, 0xFF, 0xFF, 0xFF, 7,
            50, 3, 97, 98, 99, 58, 6
        ] + Array("好看".utf8) + [72, 11, 80, 1, 98, 1, 65]
        let first: [UInt8] = [8, 3, 58, 1, 65]
        let unknown: [UInt8] = [29, 1, 2, 3, 4, 33, 1, 2, 3, 4, 5, 6, 7, 8]
        let payload = block(later) + unknown + block(first) + block(later)
        let items = try DanmakuService.decode(Data(payload))
        XCTAssertEqual(items.map(\.id), [3, 2_274_135_536_414_031_616])
        XCTAssertEqual(items.map(\.time), [0, 1.5])
        let item = try XCTUnwrap(items.last)
        XCTAssertEqual(item.text, "好看")
        XCTAssertEqual(item.mode, 5)
        XCTAssertEqual(item.size, 18)
        XCTAssertEqual(item.color, 0xFFFFFF)
        XCTAssertEqual(item.weight, 11)
        XCTAssertEqual(item.sender, "abc")
    }

    func testSkipsBadTextAndEmptyItems() throws {
        let valid: [UInt8] = [8, 1, 58, 3, 32, 66, 32]
        let payload = block([]) + block([8, 2, 58, 1, 0xFF]) + block([8, 3, 58, 1, 32]) + block(valid)
        XCTAssertEqual(try DanmakuService.decode(Data(payload)).map(\.text), ["B"])
        XCTAssertTrue(try DanmakuService.decode(Data()).isEmpty)
    }

    func testRejectsTruncationOverflowInvalidTagsAndOversizedPackets() {
        let bad: [[UInt8]] = [
            [0], [10, 2, 8], [10, 1, 8], [10, 2, 58, 4], [13, 1, 2], [9, 1], [15],
            [10] + Array(repeating: 255, count: 9) + [2],
            [10] + Array(repeating: 255, count: 9) + [1],
            Array("<html>".utf8)
        ]
        for bytes in bad {
            XCTAssertThrowsError(try DanmakuService.decode(Data(bytes))) {
                XCTAssertEqual($0 as? DanmakuError, .invalidResponse)
            }
        }
        XCTAssertThrowsError(try DanmakuService.decode(Data(count: 2 * 1024 * 1024 + 1)))
        XCTAssertThrowsError(try DanmakuService.decode(Data(#"{"code":-352}"#.utf8))) {
            XCTAssertEqual($0 as? DanmakuError, .rateLimited)
        }
    }

    func testCoalescesAndRefreshesOnlyTheRequestedSegment() async throws {
        let api = service()
        async let a = api.segment(cid: 11, index: 1)
        async let b = api.segment(cid: 11, index: 1)
        let (first, simultaneous) = try await (a, b)
        XCTAssertEqual(first.first?.id, 1)
        XCTAssertEqual(simultaneous.first?.id, 1)
        let next = try await api.segment(cid: 11, index: 2)
        let refreshed = try await api.segment(cid: 11, index: 1, refresh: true)
        let cached = try await api.segment(cid: 11, index: 1)
        let nextCached = try await api.segment(cid: 11, index: 2)
        XCTAssertEqual(next.first?.id, 1)
        XCTAssertEqual(refreshed.first?.id, 2)
        XCTAssertEqual(cached.first?.id, 2)
        XCTAssertEqual(nextCached.first?.id, 1)
    }

    func testRetriesOnlyTransientResponsesAndDoesNotCacheFailures() async throws {
        let api = service()
        let recovered = try await api.segment(cid: 12, index: 1)
        XCTAssertEqual(recovered.first?.id, 2)
        do {
            _ = try await api.segment(cid: 13, index: 1)
            XCTFail("Expected a rate limit error")
        } catch {
            XCTAssertEqual(error as? DanmakuError, .rateLimited)
        }
        let retried = try await api.segment(cid: 13, index: 1)
        XCTAssertEqual(retried.first?.id, 2)
    }

    func testEvictionAndInvalidIndex() async throws {
        let api = service()
        for index in 1...6 { _ = try await api.segment(cid: 14, index: index) }
        let reloaded = try await api.segment(cid: 14, index: 1)
        XCTAssertEqual(reloaded.first?.id, 2)
        do {
            _ = try await api.segment(cid: 14, index: 0)
            XCTFail("Segment numbering begins at 1")
        } catch {
            XCTAssertEqual(error as? DanmakuError, .unavailable)
        }
    }

    private func block(_ payload: [UInt8]) -> [UInt8] {
        [10, UInt8(payload.count)] + payload
    }

    private func service() -> DanmakuService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DanmakuFixture.self]
        config.httpAdditionalHeaders = ["X-Run": UUID().uuidString]
        return DanmakuService(session: URLSession(configuration: config))
    }
}

private final class DanmakuFixture: URLProtocol {
    private static let counts = NSCountedSet()
    private static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "api.bilibili.com")
        XCTAssertEqual(url.path, "/x/v2/dm/web/seg.so")
        XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        let query = url.query ?? ""
        let key = (request.value(forHTTPHeaderField: "X-Run") ?? "") + query
        let number = Self.lock.withLock {
            Self.counts.add(key)
            return Self.counts.count(for: key)
        }
        var status = 200
        if number == 1, query == "type=1&oid=12&segment_index=1" { status = 503 }
        if number == 1, query == "type=1&oid=13&segment_index=1" { status = 429 }
        let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data([10, 5, 8, UInt8(number), 58, 1, 65]))
        client?.urlProtocolDidFinishLoading(self)
    }
}
