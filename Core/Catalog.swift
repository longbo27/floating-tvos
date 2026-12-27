import Foundation

struct Video: Codable, Hashable, Identifiable, Sendable {
    let bvid: String
    let title: String
    let author: String
    let cover: URL?
    let duration: Int
    let views: Int
    let category: String
    let summary: String
    let cid: Int?
    var id: String { bvid }
}

struct VideoPage: Codable, Hashable, Identifiable, Sendable {
    let cid: Int
    let title: String
    let duration: Int
    var id: Int { cid }
}

struct VideoDetail: Sendable {
    let video: Video
    let pages: [VideoPage]
}

enum CatalogError: LocalizedError, Equatable {
    case unavailable, rateLimited, invalidResponse, connection, unknownRegion

    var errorDescription: String? {
        switch self {
        case .unavailable: return "找不到可查看的视频，请检查 BV 号或尝试其他视频。"
        case .rateLimited: return "哔哩哔哩暂时限制了访问，请稍后再试。"
        case .invalidResponse: return "视频服务返回的数据异常，请稍后重试。"
        case .connection: return "无法连接哔哩哔哩，请检查网络后重试。"
        case .unknownRegion: return "这个频道暂时不可用。"
        }
    }
}

actor Catalog {
    static let shared = Catalog(session: BiliHTTP.session(), account: .shared)
    private let session: URLSession
    private let account: BiliAccount?
    private var recent: [String: Video] = [:]

    init(session: URLSession = BiliHTTP.session(), account: BiliAccount? = nil) {
        self.session = session
        self.account = account
    }

    func popular(page: Int) async throws -> [Video] {
        try await videos("web-interface/popular", [("pn", String(max(1, page))), ("ps", "50")])
    }

    // The old dynamic/region endpoint is no longer available. These are topic searches.
    func region(id: Int, page: Int) async throws -> [Video] {
        let topics = [36: "知识", 188: "科技", 4: "游戏", 3: "音乐", 1: "动画",
                      211: "美食", 217: "动物", 250: "旅行", 234: "运动", 181: "影视"]
        guard let topic = topics[id] else { throw CatalogError.unknownRegion }
        return try await search(topic, page: page)
    }

    func search(_ keyword: String, page: Int) async throws -> [Video] {
        let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        // Extract the identifier locally. Never send the pasted link or its tracking parameters.
        if let bvid = Self.bvid(in: query) {
            guard page <= 1 else { return [] }
            return [try await detail(bvid: bvid).video]
        }
        var items = [("search_type", "video"), ("keyword", query)]
        if page > 1 { items.append(("page", String(page))) }
        return try await videos("web-interface/search/type", items)
    }

    static func bvid(in query: String) -> String? {
        let pattern = #"(?i)(?<![a-z0-9])BV[a-z0-9]{10}(?![a-z0-9])"#
        guard let match = query.range(of: pattern, options: .regularExpression) else { return nil }
        return "BV" + query[match].dropFirst(2)
    }

    func detail(bvid: String) async throws -> VideoDetail {
        try await detail(bvid: bvid, metadata: recent[bvid])
    }

    func detail(for video: Video) async throws -> VideoDetail {
        try await detail(bvid: video.bvid, metadata: video)
    }

    private func detail(bvid: String, metadata: Video?) async throws -> VideoDetail {
        guard Self.bvid(in: bvid) == bvid else { throw CatalogError.unavailable }
        let records: [PageRecord] = try await fetch("player/pagelist", [("bvid", bvid)])
        var seen = Set<Int>()
        let pages = records.compactMap { record -> VideoPage? in
            guard let cid = record.cid, cid > 0, seen.insert(cid).inserted else { return nil }
            return VideoPage(cid: cid, title: clean(record.part) ?? "第 \(seen.count) 集",
                             duration: max(0, record.duration ?? 0))
        }
        guard let first = pages.first else { throw CatalogError.unavailable }

        let totalDuration = try pages.reduce(0) { seconds, page in
            let (sum, overflow) = seconds.addingReportingOverflow(page.duration)
            guard !overflow else { throw CatalogError.invalidResponse }
            return sum
        }
        // A pasted BV number can be opened independently of any previous search.
        let video = Video(
            bvid: bvid, title: metadata?.title ?? first.title, author: metadata?.author ?? "",
            cover: metadata?.cover ?? BiliHTTP.imageURL(records.first?.first_frame),
            duration: metadata.flatMap { $0.duration > 0 ? $0.duration : nil } ?? totalDuration,
            views: metadata?.views ?? 0, category: metadata?.category ?? "视频",
            summary: metadata?.summary ?? "", cid: first.cid
        )
        return VideoDetail(video: video, pages: pages)
    }

    private func videos(_ path: String, _ query: [(String, String)]) async throws -> [Video] {
        let payload: Listing = try await fetch(path, query)
        guard let records = payload.list ?? payload.result else {
            if payload.numResults == 0 { return [] }
            throw CatalogError.invalidResponse
        }
        var seen = Set<String>()
        let videos = records.compactMap { $0.video }.filter { seen.insert($0.id).inserted }
        if recent.count + videos.count > 300 { recent.removeAll() }
        for video in videos { recent[video.id] = video }
        return videos
    }

    private func fetch<T: Decodable>(_ path: String, _ query: [(String, String)]) async throws -> T {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.bilibili.com"
        components.path = "/x/" + path
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw CatalogError.invalidResponse }

        var request = BiliHTTP.request(url)
        if let cookie = await account?.cookieHeader(for: url) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            try Task.checkCancellation()
            throw CatalogError.connection
        }
        try Task.checkCancellation()
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 412, 429: throw CatalogError.rateLimited
        case 401, 403, 404: throw CatalogError.unavailable
        default: throw CatalogError.connection
        }
        guard let result = try? JSONDecoder().decode(Envelope<T>.self, from: data) else {
            throw CatalogError.invalidResponse
        }
        switch result.code {
        case 0:
            guard let payload = result.data else { throw CatalogError.invalidResponse }
            return payload
        case -352, -412, -509, -799: throw CatalogError.rateLimited
        default: throw CatalogError.unavailable
        }
    }
}

private struct Envelope<Payload: Decodable>: Decodable {
    let code: Int
    let data: Payload?

    private enum CodingKeys: CodingKey { case code, data }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        code = try values.decode(Int.self, forKey: .code)
        data = code == 0 ? try values.decodeIfPresent(Payload.self, forKey: .data) : nil
    }
}

private struct PageRecord: Decodable {
    let cid, duration: Int?
    let part, first_frame: String?
}

private struct Listing: Decodable {
    let list, result: [Entry]?
    let numResults: Int?

    // Search cards sometimes include non-video content with a different schema.
    struct Entry: Decodable {
        let video: Video?

        init(from decoder: Decoder) throws {
            video = (try? VideoRecord(from: decoder))?.video
        }
    }
}

private struct VideoRecord: Decodable {
    struct Owner: Decodable { let name: String? }
    struct Statistics: Decodable { let view: Int? }
    struct Rights: Decodable { let pay, ugc_pay, ugc_pay_preview, arc_pay: Int? }

    let bvid, title: String
    let owner: Owner?
    let stat: Statistics?
    let rights: Rights?
    let cid, play, state, season_type, is_pay, is_charge_video: Int?
    let author, pic, pid_name_v2, tname, typename, desc, description, redirect_url: String?
    let badgepay, is_ogv: Bool?
    let duration: DurationField?

    var video: Video? {
        let restricted = [state, season_type, is_pay, is_charge_video, rights?.pay, rights?.ugc_pay,
                          rights?.ugc_pay_preview, rights?.arc_pay]
        guard !restricted.contains(where: { ($0 ?? 0) != 0 }),
              badgepay != true, is_ogv != true, clean(redirect_url) == nil,
              Catalog.bvid(in: bvid) == bvid, let title = clean(title) else { return nil }
        let category = clean(pid_name_v2 == "其他" ? nil : pid_name_v2)
            ?? clean(tname) ?? clean(typename) ?? "视频"
        return Video(bvid: bvid, title: title, author: clean(owner?.name) ?? clean(author) ?? "",
                     cover: BiliHTTP.imageURL(pic), duration: duration?.seconds ?? 0,
                     views: max(0, stat?.view ?? play ?? 0), category: category,
                     summary: clean(description) ?? clean(desc) ?? "",
                     cid: cid.flatMap { $0 > 0 ? $0 : nil })
    }
}

// Popular uses seconds; search uses m:ss (including values above 59 minutes) or h:mm:ss.
private struct DurationField: Decodable {
    let seconds: Int

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let number = try? value.decode(Int.self) {
            seconds = max(0, number)
            return
        }
        let fields = try value.decode(String.self).split(separator: ":", omittingEmptySubsequences: false)
        var total = 0
        for field in fields {
            guard let number = Int(field), number >= 0, total <= (Int.max - number) / 60 else {
                seconds = 0
                return
            }
            total = total * 60 + number
        }
        seconds = total
    }
}

private func clean(_ raw: String?) -> String? {
    guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    if text.contains("<") {
        text = text.replacingOccurrences(of: #"(?i)</?em\b[^>]*>"#, with: "", options: .regularExpression)
    }
    if text.contains("&") {
        for (entity, symbol) in [("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"),
                                 ("&nbsp;", " "), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: symbol)
        }
    }
    return text.isEmpty ? nil : text
}

