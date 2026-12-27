import Foundation
import Security

struct QRLogin: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let url: URL
    fileprivate let key: String
    fileprivate let id: UUID
    fileprivate let expires: Date

    var description: String { "QRLogin(<private>)" }
    var debugDescription: String { description }
}

enum LoginStatus: Sendable, Equatable { case waiting, scanned, expired, confirmed }

struct AccountProfile: Sendable {
    let name: String
    let avatar: URL?
}

enum AccountError: LocalizedError {
    case connection, limited, invalidResponse, missingSession, storage

    var errorDescription: String? {
        switch self {
        case .connection: return "无法连接哔哩哔哩登录服务，请检查网络后重试。"
        case .limited: return "哔哩哔哩暂时限制了访问，请稍后再试。"
        case .invalidResponse: return "登录服务返回的数据异常，请稍后重试。"
        case .missingSession: return "没有收到有效的登录凭据，请重新扫码。"
        case .storage: return "无法访问这台 Apple TV 的钥匙串，请重试。"
        }
    }
}

/// API requests carry credentials explicitly, never through a shared cookie jar or on redirects.
enum BiliHTTP {
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue("BiliTV/1.0 (tvOS; Apple TV)", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func imageURL(_ raw: String?) -> URL? {
        guard var address = raw else { return nil }
        if address.hasPrefix("//") { address = "https:" + address }
        if address.hasPrefix("http://") { address = "https://" + address.dropFirst(7) }
        guard let url = URL(string: address), url.scheme == "https",
              url.host?.hasSuffix(".hdslb.com") == true, url.user == nil, url.password == nil else { return nil }
        return url
    }
}

actor BiliAccount {
    static let shared = BiliAccount(session: BiliHTTP.session(), store: KeychainStore())
    private let session: URLSession
    private let store: AccountStore
    private var pending: UUID?
    private var revision = UUID()

    init(session: URLSession, store: AccountStore) {
        self.session = session
        self.store = store
    }

    func hasSession() -> Bool { (try? currentSession()) != nil }

    // An in-memory generation token, never the account ID or a login credential.
    func sessionRevision() -> UUID? { hasSession() ? revision : nil }

    func cookieHeader(for url: URL) -> String? {
        guard url.scheme == "https", url.host == "api.bilibili.com",
              url.port == nil || url.port == 443, url.user == nil, url.password == nil else { return nil }
        return try? currentSession()?.header
    }

    func beginLogin() async throws -> QRLogin {
        let id = UUID()
        pending = id
        let url = URL(string: "https://passport.bilibili.com/x/passport-login/web/qrcode/generate")!
        let (result, _) = try await send(BiliHTTP.request(url), as: QRCode.self)
        guard pending == id else { throw CancellationError() }
        guard result.code == 0, let code = result.data,
              let link = URLComponents(url: code.url, resolvingAgainstBaseURL: false),
              link.scheme == "https", link.port == nil, link.user == nil, link.password == nil,
              let host = link.host, ["account.bilibili.com", "passport.bilibili.com"].contains(host),
              link.path.hasSuffix("/auth/scan-web") || link.path.hasSuffix("/login/scan"),
              !code.qrcode_key.isEmpty, link.queryItems?.contains(where: { $0.value == code.qrcode_key }) == true
        else { throw AccountError.invalidResponse }
        return QRLogin(url: code.url, key: code.qrcode_key, id: id, expires: Date().addingTimeInterval(180))
    }

    func poll(_ login: QRLogin) async throws -> LoginStatus {
        guard pending == login.id, login.expires > Date() else { return .expired }
        var parts = URLComponents(string: "https://passport.bilibili.com/x/passport-login/web/qrcode/poll")!
        parts.queryItems = [URLQueryItem(name: "qrcode_key", value: login.key)]
        guard let url = parts.url else { throw AccountError.invalidResponse }
        let (result, response) = try await send(BiliHTTP.request(url), as: Poll.self)
        guard pending == login.id else { return .expired }
        guard result.code == 0, let status = result.data?.code else { throw AccountError.invalidResponse }
        switch status {
        case 86101: return .waiting
        case 86090: return .scanned
        case 86038:
            pending = nil
            return .expired
        case 0:
            pending = nil
            // Keep only the cookie needed for API reads. Never follow a game-site login link
            // and never retain refresh tokens, CSRF cookies, or a copy of the server response.
            let credential = try SessionCookie(response: response)
            try store.save(JSONEncoder().encode(credential))
            revision = UUID()
            return .confirmed
        default: throw AccountError.invalidResponse
        }
    }

    func cancelLogin(_ login: QRLogin) {
        if pending == login.id { pending = nil }
    }

    func profile() async throws -> AccountProfile? {
        guard let cookie = try currentSession() else { return nil }
        let expected = revision
        var request = BiliHTTP.request(URL(string: "https://api.bilibili.com/x/web-interface/nav")!)
        request.setValue(cookie.header, forHTTPHeaderField: "Cookie")
        let (result, _) = try await send(request, as: Navigation.self)
        guard revision == expected else { throw CancellationError() }
        if result.code == -101 || (result.code == 0 && result.data?.isLogin == false) {
            try store.remove()
            revision = UUID()
            return nil
        }
        guard result.code == 0, let user = result.data, user.isLogin == true,
              let name = user.uname, !name.isEmpty else { throw AccountError.invalidResponse }
        return AccountProfile(name: name, avatar: BiliHTTP.imageURL(user.face))
    }

    /// Sign out of this Apple TV without changing other devices or contacting a logout endpoint.
    func signOut() async throws {
        pending = nil
        revision = UUID()
        try store.remove()
    }

    private func currentSession() throws -> SessionCookie? {
        guard let data = try store.read() else { return nil }
        guard let value = try? JSONDecoder().decode(SessionCookie.self, from: data), value.valid else {
            try store.remove()
            return nil
        }
        return value
    }

    private func send<T: Decodable>(_ request: URLRequest, as type: T.Type) async throws
        -> (AccountResult<T>, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            try Task.checkCancellation()
            // A transport error may contain a URL with a private QR challenge.
            throw AccountError.connection
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url == request.url else {
            throw AccountError.invalidResponse
        }
        if [412, 429].contains(http.statusCode) { throw AccountError.limited }
        guard http.statusCode == 200,
              let result = try? JSONDecoder().decode(AccountResult<T>.self, from: data)
        else { throw AccountError.invalidResponse }
        if [-352, -412, -509, -799].contains(result.code) { throw AccountError.limited }
        return (result, http)
    }

    private struct AccountResult<T: Decodable>: Decodable { let code: Int; let data: T? }
    private struct QRCode: Decodable { let url: URL; let qrcode_key: String }
    private struct Poll: Decodable { let code: Int }
    private struct Navigation: Decodable { let isLogin: Bool?; let uname: String?; let face: String? }
}

private struct SessionCookie: Codable {
    let value: String
    let expires: Date?
    var header: String { "SESSDATA=" + value }
    var valid: Bool {
        !value.isEmpty && value.utf8.allSatisfy { (33...126).contains($0) && $0 != 59 }
            && (expires.map { $0 > Date() } ?? true)
    }

    init(response: HTTPURLResponse) throws {
        guard let url = response.url, url.host == "passport.bilibili.com",
              let raw = response.value(forHTTPHeaderField: "Set-Cookie"),
              let cookie = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": raw], for: url)
                .first(where: { $0.name == "SESSDATA" && [".bilibili.com", "bilibili.com"].contains($0.domain) })
        else { throw AccountError.missingSession }
        value = cookie.value
        expires = cookie.expiresDate
        guard valid else { throw AccountError.missingSession }
    }
}

protocol AccountStore: Sendable {
    func read() throws -> Data?
    func save(_ data: Data) throws
    func remove() throws
}

private struct KeychainStore: AccountStore {
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Floating") + ".bili-session",
         kSecAttrAccount as String: "web"]
    }

    func read() throws -> Data? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw AccountError.storage }
        return data
    }

    func save(_ data: Data) throws {
        let fields: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw AccountError.storage }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AccountError.storage }
    }
}
