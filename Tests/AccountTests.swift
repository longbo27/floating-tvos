import Foundation
import XCTest
@testable import BiliCore

final class AccountTests: XCTestCase {
    private func makeAccount(_ fixture: AccountFixture.Type = AccountFixture.self,
                             store: MemoryStore = MemoryStore()) -> BiliAccount {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.protocolClasses = [fixture]
        return BiliAccount(session: URLSession(configuration: configuration), store: store)
    }

    func testScanStatusesAndCancellationNeverSaveASession() async throws {
        let cases: [(AccountFixture.Type, LoginStatus)] = [
            (Waiting.self, .waiting), (Scanned.self, .scanned), (Expired.self, .expired)
        ]
        for (fixture, expected) in cases {
            let account = makeAccount(fixture)
            let ticket = try await account.beginLogin()
            XCTAssertFalse(String(reflecting: ticket).contains("fixture"))
            let status = try await account.poll(ticket)
            XCTAssertEqual(status, expected)
            await account.cancelLogin(ticket)
            let cancelled = try await account.poll(ticket)
            XCTAssertEqual(cancelled, .expired)
            let signedIn = await account.hasSession()
            XCTAssertFalse(signedIn)
        }
    }

    func testSessionPersistenceScopeProfileAndLocalLogout() async throws {
        let store = MemoryStore()
        let account = makeAccount(store: store)
        let ticket = try await account.beginLogin()
        let result = try await account.poll(ticket)
        XCTAssertEqual(result, .confirmed)
        let restored = makeAccount(store: store)
        let profile = try await restored.profile()
        XCTAssertEqual(profile?.name, "测试用户")
        XCTAssertEqual(profile?.avatar?.scheme, "https")
        let disallowed = [
            "http://api.bilibili.com/", "https://api.bilibili.com.example.org/",
            "https://api.bilibili.com:8443/", "https://example.org@api.bilibili.com/",
            "https://passport.bilibili.com/", "https://i0.hdslb.com/", "https://example.org/"
        ]
        for address in disallowed {
            let received = await restored.cookieHeader(for: URL(string: address)!) != nil
            XCTAssertFalse(received)
        }
        let api = URL(string: "https://api.bilibili.com/x/player/playurl")!
        let ready = await restored.cookieHeader(for: api) != nil
        XCTAssertTrue(ready)
        let pending = try await restored.beginLogin()
        try await restored.signOut()
        let staleResult = try await restored.poll(pending)
        XCTAssertEqual(staleResult, .expired)
        let signedIn = await restored.hasSession()
        XCTAssertFalse(signedIn)
        let signedOutProfile = try await restored.profile()
        XCTAssertNil(signedOutProfile)
    }

    func testRemoteExpiryClearsLocalSession() async throws {
        let account = makeAccount(LoggedOut.self)
        let ticket = try await account.beginLogin()
        _ = try await account.poll(ticket)
        let profile = try await account.profile()
        XCTAssertNil(profile)
        let signedIn = await account.hasSession()
        XCTAssertFalse(signedIn)
    }

    func testRejectsForeignQRCodeAndMissingSessionCookie() async throws {
        do {
            _ = try await makeAccount(ForeignCode.self).beginLogin()
            XCTFail("Unexpected QR host was accepted")
        } catch AccountError.invalidResponse {}
        let account = makeAccount(NoCookie.self)
        let ticket = try await account.beginLogin()
        do {
            _ = try await account.poll(ticket)
            XCTFail("Confirmation without session should fail")
        } catch AccountError.missingSession {}
        let signedIn = await account.hasSession()
        XCTAssertFalse(signedIn)
    }

    func testAuthenticatedTransportDeclinesRedirectsAndDoesNotCache() throws {
        let session = BiliHTTP.session()
        defer { session.invalidateAndCancel() }
        XCTAssertNil(session.configuration.httpCookieStorage)
        XCTAssertFalse(session.configuration.httpShouldSetCookies)
        XCTAssertNil(session.configuration.urlCache)
        let origin = URL(string: "https://api.bilibili.com/")!
        let redirect = URLRequest(url: URL(string: "https://example.org/")!)
        let http = HTTPURLResponse(url: origin, statusCode: 302, httpVersion: nil, headerFields: nil)!
        let delegate = try XCTUnwrap(session.delegate as? URLSessionTaskDelegate)
        let rejected = expectation(description: "Redirect refused")
        delegate.urlSession?(session, task: session.dataTask(with: origin),
                             willPerformHTTPRedirection: http, newRequest: redirect) { request in
            XCTAssertNil(request)
            rejected.fulfill()
        }
        wait(for: [rejected], timeout: 1)
    }
}

// All tests use synthetic responses and an isolated store. No real QR or credentials are used.
private final class MemoryStore: AccountStore, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    func read() -> Data? { lock.withLock { data } }
    func save(_ newData: Data) { lock.withLock { data = newData } }
    func remove() { lock.withLock { data = nil } }
}

private final class Waiting: AccountFixture { override var code: Int { 86101 } }
private final class Scanned: AccountFixture { override var code: Int { 86090 } }
private final class Expired: AccountFixture { override var code: Int { 86038 } }
private final class NoCookie: AccountFixture { override var setCookie: Bool { false } }
private final class LoggedOut: AccountFixture { override var loggedOut: Bool { true } }
private final class ForeignCode: AccountFixture { override var host: String { "example.org" } }

private class AccountFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    var code: Int { 0 }
    var setCookie: Bool { true }
    var loggedOut: Bool { false }
    var host: String { "account.bilibili.com" }

    override func startLoading() {
        let url = request.url!
        var fields = ["Content-Type": "application/json"]
        let body: String
        if url.host == "passport.bilibili.com" {
            XCTAssertTrue(request.value(forHTTPHeaderField: "Cookie") == nil)
        }
        switch url.path {
        case "/x/passport-login/web/qrcode/generate":
            XCTAssertEqual(url.host, "passport.bilibili.com")
            body = #"{"code":0,"data":{"url":"https://\#(host)/auth/scan-web?key=fixture","qrcode_key":"fixture"}}"#
        case "/x/passport-login/web/qrcode/poll":
            XCTAssertEqual(url.host, "passport.bilibili.com")
            if setCookie {
                fields["Set-Cookie"] = "ignored=discard; Domain=.bilibili.com; Path=/, " +
                    "SESSDATA=fixture; Domain=.bilibili.com; Path=/; Secure; HttpOnly"
            }
            body = #"{"code":0,"data":{"code":\#(code),"url":"https://example.org/"}}"#
        case "/x/web-interface/nav":
            XCTAssertEqual(url.host, "api.bilibili.com")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Cookie") == "SESSDATA=fixture")
            body = loggedOut
                ? #"{"code":-101,"data":{"isLogin":false}}"#
                : #"{"code":0,"data":{"isLogin":true,"uname":"测试用户","face":"//i0.hdslb.com/a.jpg"}}"#
        default:
            XCTFail("Unexpected API path")
            body = "{}"
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: fields)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
