import XCTest
@testable import BiliCore

final class StreamTests: XCTestCase {
    func testSignedCDNURLPreservesQueryAndReportsActualQuality() throws {
        let response = #"""
            {"code":0,"data":{"quality":16,"format":"mp4","accept_quality":[64,16],
              "durl":[{"url":"http://test.bilivideo.com/v.mp4?token=a%2Fb+z%3D&order=2"}]}}
            """#
        let stream = try StreamService.parse(Data(response.utf8))
        XCTAssertEqual(stream.qualityLabel, "360P")
        XCTAssertEqual(stream.url.absoluteString, "https://test.bilivideo.com/v.mp4?token=a%2Fb+z%3D&order=2")
    }

    func testBackupWhenPrimaryIsMissingOrInvalid() throws {
        let response = #"""
            {"code":0,"data":{"quality":64,"format":"mp4720",
              "durl":[{"url":"file:///invalid","backup_url":["https://test.bilivideo.com/b.mp4"]}]}}
            """#
        let stream = try StreamService.parse(Data(response.utf8))
        XCTAssertEqual(stream.qualityLabel, "720P")
        XCTAssertEqual(stream.url.absoluteString, "https://test.bilivideo.com/b.mp4")
    }

    func testDoesNotPlayIncompleteOrUnsupportedSources() {
        let unsupported = [
            #"{"code":0,"data":{"format":"mp4","durl":[]}}"#,
            #"{"code":0,"data":{"format":"dash","dash":{"video":[]}}}"#,
            #"{"code":0,"data":{"format":"mp4","durl":[{"url":"file:///a.mp4"}]}}"#,
            #"{"code":0,"data":{"format":"mp4","durl":[{"url":"https://test.bilivideo.com/a.mp4"},{"url":"https://test.bilivideo.com/b.mp4"}]}}"#
        ]
        for response in unsupported {
            XCTAssertThrowsError(try StreamService.parse(Data(response.utf8))) {
                XCTAssertEqual($0 as? StreamError, .unsupported)
            }
        }
    }

    func testDistinguishesRestrictedAndMalformedResponses() {
        let cases: [(String, StreamError)] = [
            (#"{"code":-352,"data":null}"#, .rateLimited),
            (#"{"code":-412,"data":[]}"#, .rateLimited),
            (#"{"code":-404}"#, .unavailable),
            (#"{"code":0,"data":null}"#, .unavailable),
            ("<html></html>", .invalidResponse)
        ]
        for (response, expected) in cases {
            XCTAssertThrowsError(try StreamService.parse(Data(response.utf8))) {
                XCTAssertEqual($0 as? StreamError, expected)
            }
        }
    }
}

extension StreamTests {
    func testGuestAndSignedInPreferencesOnlyAffectAPI() throws {
        let guest = try StreamService.request(bvid: "BV1234567890", cid: 1, cookie: nil, html5: false)
        XCTAssertEqual(guest.url?.host, "api.bilibili.com")
        XCTAssertTrue(guest.url?.query?.contains("qn=64") == true)
        XCTAssertNil(guest.value(forHTTPHeaderField: "Cookie"))

        let cookie = "SESSDATA=test-session"
        let normal = try StreamService.request(bvid: "BV1234567890", cid: 1, cookie: cookie, html5: false)
        XCTAssertTrue(normal.url?.query?.contains("qn=80") == true)
        XCTAssertFalse(normal.httpShouldHandleCookies)
        XCTAssertEqual(normal.value(forHTTPHeaderField: "Cookie"), cookie)
        XCTAssertFalse(normal.url?.absoluteString.contains("test-session") == true)

        let fallback = try StreamService.request(bvid: "BV1234567890", cid: 1, cookie: cookie, html5: true)
        XCTAssertTrue(fallback.url?.query?.contains("qn=64") == true)
        XCTAssertTrue(fallback.url?.query?.contains("platform=html5") == true)
        XCTAssertEqual(fallback.value(forHTTPHeaderField: "Cookie"), cookie)
        XCTAssertThrowsError(try StreamService.request(bvid: "//bad/path", cid: 1, cookie: cookie, html5: false))
    }

    func testIgnoresDuplicatesAndAddressesOutsideMediaCDNs() throws {
        let response = #"""
            {"code":0,"data":{"quality":80,"format":"mp41080","durl":[{
              "url":"https://test.bilivideo.com/v.mp4",
              "backup_url":["https://test.bilivideo.com/v.mp4","https://127.0.0.1/v.mp4",
                "https://test.bilivideo.com.example.org/v.mp4","https://unrelated.akamaized.net/v.mp4",
                "https://user@a.bilivideo.com/v.mp4","https://a.bilivideo.com:80/v.mp4",
                "https://a.bilivideo.com/not-video","https://backup.bilivideo.cn/v.mp4"]}]}}
            """#
        let stream = try StreamService.parse(Data(response.utf8))
        XCTAssertEqual(stream.qualityLabel, "1080P")
        XCTAssertEqual(stream.backupCount, 1)
        XCTAssertTrue(stream.canRetryHTML5)
        XCTAssertEqual(stream.fallback?.url.host, "backup.bilivideo.cn")
        XCTAssertNil(stream.fallback?.fallback)
        let html5 = try StreamService.parse(Data(response.utf8), html5: true)
        XCTAssertFalse(html5.canRetryHTML5)
        XCTAssertEqual(html5.fallback?.canRetryHTML5, false)
    }

    func testPreviewFlagsRejectOtherwisePlayableResponse() {
        for flag in [#""is_preview":1"#, #""isPreview":true"#, #""is_ugc_pay_preview":true"#,
                     #""is_upower_preview":true"#, #""is_drm":1"#] {
            let response = """
            {"code":0,"data":{\(flag),"format":"mp4","durl":[{"url":"https://test.bilivideo.com/v.mp4"}]}}
            """
            XCTAssertThrowsError(try StreamService.parse(Data(response.utf8))) {
                XCTAssertEqual($0 as? StreamError, .unavailable)
            }
        }
    }

    func testHeadRequestsChooseAvailableCDNWithoutSendingCookies() async throws {
        let response = #"""
            {"code":0,"data":{"quality":64,"format":"mp4720","durl":[{
              "url":"https://primary.bilivideo.com/v.mp4",
              "backup_url":["https://backup.bilivideo.com/v.mp4"]}]}}
            """#
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockStreamCDN.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let stream = try StreamService.parse(Data(response.utf8), requestedQuality: 80)
        let selected = await StreamService.select(stream, session: session)
        XCTAssertEqual(selected?.url.host, "backup.bilivideo.com")
        XCTAssertEqual(selected?.requestedQualityLabel, "1080P")
        XCTAssertEqual(selected?.qualityLabel, "720P")
        XCTAssertEqual(selected?.fallback?.url.host, "primary.bilivideo.com")
        XCTAssertEqual(selected?.fallback?.requestedQualityLabel, "1080P")
        XCTAssertNil(selected?.fallback?.fallback)

        let blocked = response.replacingOccurrences(of: "backup.", with: "blocked.")
        let allFailed = try StreamService.parse(Data(blocked.utf8))
        let unavailable = await StreamService.select(allFailed, session: session)
        XCTAssertNil(unavailable)
    }

    func testFailedProbesPreserveEveryStandardCandidateBeforeHTML5() async throws {
        let service = resolverWithRejectedProbes()
        let standard = try await service.resolve(bvid: "BV1234567890", cid: 1)
        let second = try XCTUnwrap(standard.fallback)
        let third = try XCTUnwrap(second.fallback)
        let candidates = [standard, second, third]
        XCTAssertEqual(candidates.map(\.url.host), [
            "first.bilivideo.com", "second.bilivideo.com", "third.bilivideo.com"
        ])
        XCTAssertTrue(candidates.allSatisfy {
            $0.requestedQualityLabel == "1080P" && $0.qualityLabel == "1080P" && $0.canRetryHTML5
        })
        XCTAssertNil(third.fallback)

        // PlaybackView requests HTML5 explicitly after real playback fails on every candidate.
        let fallback = try await service.resolve(bvid: "BV1234567890", cid: 1, html5Only: true)
        XCTAssertEqual(fallback.requestedQualityLabel, "720P")
        XCTAssertEqual(fallback.qualityLabel, "480P")
        XCTAssertFalse(fallback.canRetryHTML5)
        XCTAssertEqual(fallback.fallback?.canRetryHTML5, false)
    }

    func testUnsupportedFormatStillFallsBackButRestrictedContentDoesNot() async throws {
        let service = resolverWithRejectedProbes()
        let html5 = try await service.resolve(bvid: "BV1234567890", cid: 2)
        XCTAssertFalse(html5.canRetryHTML5)
        XCTAssertEqual(html5.url.host, "html5.bilivideo.com")
        do {
            _ = try await service.resolve(bvid: "BV1234567890", cid: 3)
            XCTFail("A restricted response must not trigger another playback request")
        } catch StreamError.unavailable {}
    }

    private func resolverWithRejectedProbes() -> StreamService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockStreamResolver.self]
        let session = URLSession(configuration: config)
        let account = BiliAccount(session: session, store: SyntheticStreamAccount())
        return StreamService(session: session, account: account)
    }
}

private struct SyntheticStreamAccount: AccountStore {
    func read() -> Data? { Data(#"{"value":"fixture"}"#.utf8) }
    func save(_ data: Data) { XCTFail("Playback must never update credentials") }
    func remove() { XCTFail("Playback must never remove credentials") }
}

private final class MockStreamResolver: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let status: Int
        let body: String
        if url.host == "api.bilibili.com" {
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(url.path, "/x/player/playurl")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Cookie") == "SESSDATA=fixture")
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            func value(_ key: String) -> String? { items?.first { $0.name == key }?.value }
            status = 200
            if value("platform") == "html5" {
                XCTAssertEqual(value("qn"), "64")
                body = #"""
                {"code":0,"data":{"quality":32,"format":"mp4","durl":[
                  {"url":"https://html5.bilivideo.com/v.mp4","backup_url":["https://other.bilivideo.com/v.mp4"]}]}}
                """#
            } else if value("cid") == "2" {
                body = #"{"code":0,"data":{"format":"dash"}}"#
            } else if value("cid") == "3" {
                body = #"{"code":0,"data":{"is_preview":1}}"#
            } else {
                XCTAssertEqual(value("qn"), "80")
                body = #"""
                {"code":0,"data":{"quality":80,"format":"mp41080","durl":[
                  {"url":"https://first.bilivideo.com/v.mp4","backup_url":[
                    "https://second.bilivideo.com/v.mp4","https://third.bilivideo.com/v.mp4"]}]}}
                """#
            }
        } else {
            XCTAssertEqual(request.httpMethod, "HEAD")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            if url.host == "first.bilivideo.com" {
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                return
            }
            status = url.host == "second.bilivideo.com" ? 405 : 403
            body = ""
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class MockStreamCDN: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        XCTAssertEqual(request.httpMethod, "HEAD")
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertFalse(request.httpShouldHandleCookies)
        let url = request.url!
        let response = HTTPURLResponse(url: url, statusCode: url.host == "backup.bilivideo.com" ? 200 : 403,
                                       httpVersion: nil, headerFields: ["Content-Type": "video/mp4"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
