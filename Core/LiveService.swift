import Foundation

enum LiveServiceError: LocalizedError, Equatable {
    case notFound, offline, restricted, unsupported, limited, invalidResponse, connection

    var errorDescription: String? {
        switch self {
        case .notFound: return "没有找到这个直播间，请检查房间号。"
        case .offline: return "主播暂未开播，轮播内容暂不支持。"
        case .restricted: return "该直播间有访问限制，可能需要登录或在指定地区观看。"
        case .unsupported: return "这个直播间暂未提供 Apple TV 可用的直播线路。"
        case .limited: return "哔哩哔哩暂时限制了访问，请稍后再试。"
        case .invalidResponse: return "直播服务返回了异常数据，请稍后再试。"
        case .connection: return "无法连接直播服务，请检查网络后重试。"
        }
    }
}

/// Public live endpoints only. Never attach account credentials or persist a signed playlist.
actor LiveService {
    static let shared = LiveService()
    private let session: URLSession

    init(session: URLSession = BiliHTTP.session()) {
        self.session = session
    }

    func room(id: Int) async throws -> LiveRoom {
        guard id > 0 else { throw LiveServiceError.notFound }
        let info: RoomInfo = try await get("room/v1/Room/get_info", [("room_id", String(id))])
        guard info.room_id > 0, info.room_id == id || info.short_id == id else {
            throw LiveServiceError.invalidResponse
        }
        let uid = info.uid.flatMap { $0 > 0 ? $0 : nil }
        var host: String?
        if let uid {
            // Looking up a display name is optional. An unavailable profile must not block playback.
            let profile: MasterProfile? = try? await get("live_user/v1/Master/info", [("uid", String(uid))],
                                                        timeout: 4)
            try Task.checkCancellation()
            if let profile, profile.info.uid == uid, profile.room_id == info.room_id {
                host = clean(profile.info.uname)
            }
        }
        return LiveRoom(id: info.room_id, title: clean(info.title) ?? "直播间 \(info.room_id)",
                        host: host ?? "主播信息暂不可用",
                        cover: BiliHTTP.imageURL(info.user_cover) ?? BiliHTTP.imageURL(info.keyframe),
                        category: clean(info.area_name) ?? clean(info.parent_area_name) ?? "直播",
                        viewers: info.online.flatMap { $0 >= 0 ? $0 : nil },
                        isLive: info.live_status == 1, hostID: uid, shortID: info.short_id)
    }

    func source(id: Int) async throws -> LiveSource {
        guard id > 0 else { throw LiveServiceError.notFound }
        let info: PlayInfo = try await get("xlive/web-room/v2/index/getRoomPlayInfo", [
            ("room_id", String(id)), ("protocol", "1"), ("format", "1,2"),
            ("codec", "0,1"), ("qn", "400"), ("platform", "web"), ("ptype", "8")
        ])
        guard info.room_id > 0, info.room_id == id || info.short_id == id else {
            throw LiveServiceError.invalidResponse
        }
        guard info.is_hidden != true, info.is_locked != true, info.encrypted != true else {
            throw LiveServiceError.restricted
        }
        guard info.live_status == 1 else { throw LiveServiceError.offline }
        guard let play = info.playurl_info?.playurl else { throw LiveServiceError.restricted }

        // Keep the server-selected regional endpoints and quality. Prefer fragmented MP4
        // over MPEG-TS, which may be served by a different, less reachable CDN.
        let formats = (play.stream ?? []).filter { $0.protocol_name == "http_hls" }.flatMap { $0.format ?? [] }
        let preference = [("fmp4", "avc"), ("ts", "avc"), ("fmp4", "hevc")]
        var selected: Int?
        var urls: [URL] = []
        for (container, codec) in preference {
            for format in formats where format.format_name == container {
                for item in format.codec ?? [] where item.codec_name == codec {
                    guard item.drm != true, item.is_pushing != false, let base = item.base_url,
                          let quality = item.current_qn, selected == nil || selected == quality else { continue }
                    for route in item.url_info ?? [] {
                        guard urls.count < 4, let url = route.playlist(base: base), !urls.contains(url) else { continue }
                        selected = quality
                        urls.append(url)
                    }
                }
            }
        }
        guard let selected, !urls.isEmpty else { throw LiveServiceError.unsupported }
        let label = play.g_qn_desc?.first { $0.qn == selected }?.desc
        return LiveSource(urls: urls, quality: clean(label) ?? "直播")
    }

    private func clean(_ string: String?) -> String? {
        guard let value = string?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private func get<T: Decodable>(_ path: String, _ query: [(String, String)],
                                   timeout: TimeInterval = 10) async throws -> T {
        try Task.checkCancellation()
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.live.bilibili.com"
        parts.path = "/" + path
        parts.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = parts.url else { throw LiveServiceError.invalidResponse }
        var request = BiliHTTP.request(url)
        request.timeoutInterval = timeout
        request.setValue("https://live.bilibili.com/", forHTTPHeaderField: "Referer")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            try Task.checkCancellation()
            throw LiveServiceError.connection
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url == url else { throw LiveServiceError.invalidResponse }
        switch http.statusCode {
        case 200: break
        case 401, 403, 451: throw LiveServiceError.restricted
        case 404: throw LiveServiceError.notFound
        case 412, 429: throw LiveServiceError.limited
        default: throw LiveServiceError.connection
        }
        guard let envelope = try? JSONDecoder().decode(LiveResponse<T>.self, from: data) else {
            throw LiveServiceError.invalidResponse
        }
        switch envelope.code {
        case 0:
            guard let payload = envelope.data else { throw LiveServiceError.invalidResponse }
            return payload
        case -352, -412, -509, -799: throw LiveServiceError.limited
        case 1, -404: throw LiveServiceError.notFound
        default: throw LiveServiceError.restricted
        }
    }
}

private struct LiveResponse<T: Decodable>: Decodable {
    let code: Int
    let data: T?

    private enum CodingKeys: CodingKey { case code, data }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        code = try values.decode(Int.self, forKey: .code)
        data = code == 0 ? try values.decodeIfPresent(T.self, forKey: .data) : nil
    }
}

private struct RoomInfo: Decodable {
    let room_id, live_status: Int
    let short_id, uid, online: Int?
    let title, user_cover, keyframe, area_name, parent_area_name: String?
}

private struct MasterProfile: Decodable {
    let info: Host
    let room_id: Int
    struct Host: Decodable { let uid: Int; let uname: String }
}

private struct PlayInfo: Decodable {
    let room_id, live_status: Int
    let short_id: Int?
    let is_hidden, is_locked, encrypted: Bool?
    let playurl_info: PlayURLInfo?

    struct PlayURLInfo: Decodable { let playurl: Playlist? }
    struct Playlist: Decodable { let stream: [Stream]?; let g_qn_desc: [Quality]? }
    struct Quality: Decodable { let qn: Int; let desc: String? }
    struct Stream: Decodable { let protocol_name: String?; let format: [Format]? }
    struct Format: Decodable { let format_name: String?; let codec: [Codec]? }
    struct Codec: Decodable {
        let codec_name, base_url: String?
        let current_qn: Int?
        let url_info: [Route]?
        let drm, is_pushing: Bool?
    }

    struct Route: Decodable {
        let host, extra: String?

        func playlist(base: String) -> URL? {
            guard let host, let origin = URL(string: host), origin.scheme == "https",
                  let domain = origin.host?.lowercased(),
                  domain.hasSuffix(".bilivideo.com") || domain.hasSuffix(".bilivideo.cn"),
                  origin.user == nil, origin.password == nil, origin.port == nil || origin.port == 443,
                  origin.path.isEmpty || origin.path == "/", origin.query == nil, origin.fragment == nil,
                  base.hasPrefix("/"), !base.hasPrefix("//") else { return nil }
            // base_url can already contain part of the signed query. Concatenate it verbatim.
            let prefix = host.hasSuffix("/") ? String(host.dropLast()) : host
            guard let url = URL(string: prefix + base + (extra ?? "")),
                  url.host == origin.host, url.port == origin.port, url.fragment == nil,
                  url.pathExtension.lowercased() == "m3u8" else { return nil }
            return url
        }
    }
}
