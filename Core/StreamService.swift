import Foundation

/// Signed CDN URLs live only for this playback. Never store them in watch history.
struct PlayableStream: Sendable {
    let url: URL
    let requestedQualityLabel: String?
    let qualityLabel: String
    let canRetryHTML5: Bool
    fileprivate let backups: [URL]

    var backupCount: Int { backups.count }

    /// Consumes the current address, so a failed CDN cannot cause a retry loop.
    var fallback: PlayableStream? {
        guard let next = backups.first else { return nil }
        return PlayableStream(url: next, requestedQualityLabel: requestedQualityLabel,
                              qualityLabel: qualityLabel, canRetryHTML5: canRetryHTML5,
                              backups: Array(backups.dropFirst()))
    }

    fileprivate var candidates: [URL] { [url] + backups }

    fileprivate func preferring(_ winner: URL) -> PlayableStream {
        PlayableStream(url: winner, requestedQualityLabel: requestedQualityLabel,
                       qualityLabel: qualityLabel, canRetryHTML5: canRetryHTML5,
                       backups: candidates.filter { $0 != winner })
    }
}

enum StreamError: LocalizedError, Equatable {
    case unavailable
    case rateLimited
    case unsupported
    case connection
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .unavailable: return "该视频已下架、仅支持试看或当前账号没有播放权限。"
        case .rateLimited: return "哔哩哔哩暂时限制了访问，请稍后再试。"
        case .unsupported: return "该视频没有适用于 Apple TV 的 MP4 播放源。"
        case .connection: return "无法连接播放服务，请检查网络后重试。"
        case .invalidResponse: return "播放服务返回了异常数据，请稍后重试。"
        }
    }
}

actor StreamService {
    static let shared = StreamService()
    private static let endpoint = URL(string: "https://api.bilibili.com/x/player/playurl")!
    private let session: URLSession
    private let account: BiliAccount
    private var preferredCDN: (host: String, expires: Date)?

    init(session: URLSession = BiliHTTP.session(), account: BiliAccount = .shared) {
        self.session = session
        self.account = account
    }

    func resolve(bvid: String, cid: Int, html5Only: Bool = false) async throws -> PlayableStream {
        if !html5Only {
            do {
                let stream = try await fetch(bvid: bvid, cid: cid, html5: false)
                guard stream.backupCount > 0 else { return stream }

                // Reuse a recent winner only if this response also offered the same CDN.
                if let hint = preferredCDN, hint.expires > Date(),
                   let match = stream.candidates.first(where: { $0.host == hint.host }) {
                    return stream.preferring(match)
                }
                let selected = await Self.select(stream, session: session)
                try Task.checkCancellation()
                // HEAD only ranks candidates. A CDN may reject HEAD but still serve AVPlayer's GET.
                guard let selected else { return stream }
                if let host = selected.url.host {
                    preferredCDN = (host, Date().addingTimeInterval(60))
                }
                return selected
            } catch StreamError.unsupported {
                // The standard response may only include DASH. Try the official HTML5 MP4 once.
            }
        }
        try Task.checkCancellation()
        preferredCDN = nil
        return try await fetch(bvid: bvid, cid: cid, html5: true)
    }

    private static func requestedQuality(cookie: String?, html5: Bool) -> Int {
        cookie?.isEmpty == false && !html5 ? 80 : 64
    }

    static func request(bvid: String, cid: Int, cookie: String?, html5: Bool) throws -> URLRequest {
        guard bvid.range(of: "^BV[A-Za-z0-9]{10}$", options: .regularExpression) != nil,
              cid > 0 else { throw StreamError.unavailable }

        // Bilibili may choose a lower quality. Always display the actual quality in its response.
        var parameters = [
            URLQueryItem(name: "bvid", value: bvid),
            URLQueryItem(name: "cid", value: String(cid)),
            URLQueryItem(name: "qn", value: String(requestedQuality(cookie: cookie, html5: html5))),
            URLQueryItem(name: "fnval", value: "1"),
            URLQueryItem(name: "fnver", value: "0")
        ]
        if html5 { parameters.append(URLQueryItem(name: "platform", value: "html5")) }
        var request = BiliHTTP.request(endpoint.appending(queryItems: parameters))
        if let cookie, !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        return request
    }

    private func fetch(bvid: String, cid: Int, html5: Bool) async throws -> PlayableStream {
        let cookie = await account.cookieHeader(for: Self.endpoint)
        let request = try Self.request(bvid: bvid, cid: cid, cookie: cookie, html5: html5)
        let response: URLResponse
        let data: Data
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            try Task.checkCancellation()
            throw StreamError.connection
        }
        try Task.checkCancellation()
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200:
            let requested = Self.requestedQuality(cookie: cookie, html5: html5)
            return try Self.parse(data, html5: html5, requestedQuality: requested)
        case 412, 429: throw StreamError.rateLimited
        case 401, 403, 404: throw StreamError.unavailable
        default: throw StreamError.connection
        }
    }

    /// Race only the validated addresses in the current play response. No media body is read.
    static func select(_ stream: PlayableStream, session: URLSession) async -> PlayableStream? {
        await withTaskGroup(of: URL?.self) { group in
            for url in stream.candidates {
                group.addTask {
                    var request = URLRequest(url: url, timeoutInterval: 0.65)
                    request.httpMethod = "HEAD"
                    request.httpShouldHandleCookies = false
                    guard let (_, result) = try? await session.data(for: request),
                          let http = result as? HTTPURLResponse,
                          http.statusCode == 200 || http.statusCode == 206,
                          http.mimeType?.hasPrefix("video/") == true || http.mimeType == "application/octet-stream",
                          http.expectedContentLength != 0 else { return nil }
                    return url
                }
            }
            for await result in group {
                if let winner = result {
                    group.cancelAll()
                    return stream.preferring(winner)
                }
            }
            return nil
        }
    }

    static func parse(_ data: Data, html5: Bool = false, requestedQuality: Int? = nil) throws -> PlayableStream {
        guard let response = try? JSONDecoder().decode(PlayResponse.self, from: data) else {
            throw StreamError.invalidResponse
        }
        switch response.code {
        case 0: break
        case -352, -412, -509, -799: throw StreamError.rateLimited
        default: throw StreamError.unavailable
        }
        guard let payload = response.data, !payload.restricted else { throw StreamError.unavailable }
        guard let parts = payload.durl, parts.count == 1,
              let part = parts.first, payload.format?.hasPrefix("mp4") == true else {
            throw StreamError.unsupported
        }

        // Keep the signed query intact and cap requests even if the server sends many backups.
        var candidates = [URL]()
        for raw in [part.url].compactMap({ $0 }) + (part.backup_url ?? []) {
            guard let url = httpsURL(raw), !candidates.contains(url) else { continue }
            candidates.append(url)
            if candidates.count == 3 { break }
        }
        guard let url = candidates.first else { throw StreamError.unsupported }

        return PlayableStream(url: url, requestedQualityLabel: requestedQuality.map(qualityLabel),
                              qualityLabel: payload.quality.map(qualityLabel) ?? "MP4",
                              canRetryHTML5: !html5, backups: Array(candidates.dropFirst()))
    }

    private static func qualityLabel(_ code: Int) -> String {
        switch code {
        case 16: return "360P"
        case 32: return "480P"
        case 64, 74: return "720P"
        case 80, 112, 116: return "1080P"
        default: return "MP4"
        }
    }

    private static func httpsURL(_ string: String) -> URL? {
        let address = string.hasPrefix("http://") ? "https://" + string.dropFirst(7) : string
        guard let url = URL(string: address), url.scheme == "https",
              let host = url.host?.lowercased(), url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, url.pathExtension.lowercased() == "mp4",
              host.hasSuffix(".bilivideo.com") || host.hasSuffix(".bilivideo.cn")
                || host == "upos-hz-mirrorakam.akamaized.net" else { return nil }
        return url
    }
}

private struct PlayResponse: Decodable {
    let code: Int
    let data: Payload?

    enum CodingKeys: CodingKey { case code, data }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        code = try values.decode(Int.self, forKey: .code)
        data = code == 0 ? try values.decodeIfPresent(Payload.self, forKey: .data) : nil
    }

    struct Payload: Decodable {
        let format: String?
        let quality: Int?
        let durl: [Part]?
        let is_preview, isPreview, is_upower_preview, is_ugc_pay_preview, is_drm: Flag?

        var restricted: Bool {
            [is_preview, isPreview, is_upower_preview, is_ugc_pay_preview, is_drm]
                .contains { $0?.enabled == true }
        }
    }

    struct Part: Decodable {
        let url: String?
        let backup_url: [String]?
    }

    struct Flag: Decodable {
        let enabled: Bool

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let flag = try? value.decode(Bool.self) {
                enabled = flag
            } else {
                enabled = try value.decode(Int.self) != 0
            }
        }
    }
}
