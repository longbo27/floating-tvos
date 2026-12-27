import Foundation

struct HistoryCursor: Decodable, Hashable, Sendable {
    let max: Int
    let viewAt: Int
    let business: String

    private enum CodingKeys: String, CodingKey { case max, viewAt = "view_at", business }

    fileprivate var usable: Bool {
        max > 0 && viewAt > 0 && TimeInterval(viewAt) < Date.distantFuture.timeIntervalSince1970
            && ["archive", "pgc", "live", "article", "article-list"].contains(business)
    }
}

struct HistoryPage: Sendable {
    let records: [WatchRecord]
    let next: HistoryCursor?
}

enum HistoryError: LocalizedError, Equatable {
    case signedOut, rateLimited, connection, invalidResponse, unavailable

    var errorDescription: String? {
        switch self {
        case .signedOut: return "请登录哔哩哔哩后再查看账号历史。"
        case .rateLimited: return "哔哩哔哩暂时限制了访问，请稍后再试。"
        case .connection: return "无法连接哔哩哔哩，请检查网络后重试。"
        case .invalidResponse: return "无法解析观看历史，请稍后重试。"
        case .unavailable: return "暂时无法读取账号历史，请稍后再试。"
        }
    }
}

/// Read-only account history. Records and pagination state belong to the currently signed-in UI.
actor HistoryService {
    static let shared = HistoryService(session: BiliHTTP.session(), account: .shared)
    private static let endpoint = URL(string: "https://api.bilibili.com/x/web-interface/history/cursor")!
    private let session: URLSession
    private let account: BiliAccount

    init(session: URLSession, account: BiliAccount) {
        self.session = session
        self.account = account
    }

    func fetch(cursor: HistoryCursor? = nil) async throws -> HistoryPage {
        guard let cookie = await account.cookieHeader(for: Self.endpoint) else { throw HistoryError.signedOut }
        var position = cursor
        var visited = Set<HistoryCursor>()
        // The video filter can include whole pages of licensed series. Bound automatic look-ahead.
        for attempt in 1...3 {
            try Task.checkCancellation()
            if let position {
                guard position.usable else { throw HistoryError.invalidResponse }
                visited.insert(position)
            }
            let page = try await load(cursor: position, cookie: cookie)
            try Task.checkCancellation()
            guard let next = page.next, !visited.contains(next) else {
                return HistoryPage(records: page.records, next: nil)
            }
            if !page.records.isEmpty || attempt == 3 { return page }
            position = next
        }
        throw HistoryError.invalidResponse
    }

    private func load(cursor: HistoryCursor?, cookie: String) async throws -> HistoryPage {
        var query = [URLQueryItem(name: "type", value: "archive"), URLQueryItem(name: "ps", value: "20")]
        if let cursor {
            query += [URLQueryItem(name: "max", value: String(cursor.max)),
                      URLQueryItem(name: "view_at", value: String(cursor.viewAt)),
                      URLQueryItem(name: "business", value: cursor.business)]
        }
        let url = Self.endpoint.appending(queryItems: query)
        var request = BiliHTTP.request(url)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            try Task.checkCancellation()
            throw HistoryError.connection
        }
        // A logout or account switch must discard both records and stale sign-in errors.
        guard await account.cookieHeader(for: Self.endpoint) == cookie else { throw CancellationError() }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url == url else { throw HistoryError.invalidResponse }
        switch http.statusCode {
        case 200: return try Self.parse(data, cursor: cursor)
        case 401: throw HistoryError.signedOut
        case 412, 429: throw HistoryError.rateLimited
        default: throw HistoryError.unavailable
        }
    }

    static func parse(_ data: Data, cursor: HistoryCursor? = nil) throws -> HistoryPage {
        guard let result = try? JSONDecoder().decode(HistoryResponse.self, from: data) else {
            throw HistoryError.invalidResponse
        }
        switch result.code {
        case 0: break
        case -101: throw HistoryError.signedOut
        case -352, -412, -509, -799: throw HistoryError.rateLimited
        default: throw HistoryError.unavailable
        }
        guard let page = result.data else { throw HistoryError.invalidResponse }
        var seen = Set<String>()
        let records = page.list.compactMap(\.record)
            .sorted { ($0.watchedAt ?? .distantPast) > ($1.watchedAt ?? .distantPast) }
            .filter { seen.insert($0.id).inserted }
        let next = page.cursor.flatMap { marker -> HistoryCursor? in
            guard !page.list.isEmpty, marker.usable, marker != cursor,
                  marker.viewAt <= (cursor?.viewAt ?? Int.max) else { return nil }
            return marker
        }
        return HistoryPage(records: records, next: next)
    }
}

private struct HistoryResponse: Decodable {
    let code: Int
    let data: Page?
    private enum CodingKeys: CodingKey { case code, data }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        code = try values.decode(Int.self, forKey: .code)
        data = code == 0 ? try values.decode(Page.self, forKey: .data) : nil
    }

    struct Page: Decodable {
        let list: [Entry]
        let cursor: HistoryCursor?
        private enum CodingKeys: CodingKey { case list, cursor }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            guard values.contains(.list) else { throw HistoryError.invalidResponse }
            list = try values.decodeIfPresent([Entry].self, forKey: .list) ?? []
            cursor = try? values.decode(HistoryCursor.self, forKey: .cursor)
        }
    }

    struct Entry: Decodable {
        let record: WatchRecord?
        init(from decoder: Decoder) throws {
            // Deleted uploads and other content types should not invalidate the whole page.
            record = (try? Upload(from: decoder))?.record
        }
    }
}

private struct Upload: Decodable {
    struct Part: Decodable {
        let business, bvid: String
        let cid: Int
        let page, epid: Int?
        let part: String?
    }

    let history: Part
    let title: String
    let cover, author_name, tag_name, show_title, uri: String?
    let duration, progress, view_at, state: Int?

    var record: WatchRecord? {
        // A PGC episode has separate playback rights. Never reinterpret its CID as a user upload.
        guard history.business == "archive", (history.epid ?? 0) == 0, (state ?? 0) == 0,
              uri?.contains("/bangumi/") != true, history.cid > 0,
              Catalog.bvid(in: history.bvid) == history.bvid,
              let title = trimmed(title), !["已失效视频", "视频已失效", "稿件已失效"].contains(title)
        else { return nil }
        let length = max(0, duration ?? 0)
        let elapsed = progress ?? 0
        guard elapsed >= -1, elapsed <= Int32.max, length <= Int32.max else { return nil }
        // -1 marks a completed video. is_finish refers to a show's release status.
        let completed = elapsed == -1 || (length > 0 && elapsed >= length)
        let seconds = completed ? length : elapsed
        let number = history.page ?? 1
        let fallback = number > 1 ? "第 \(number) 集" : title
        let part = trimmed(history.part) ?? trimmed(show_title) ?? fallback
        let video = Video(bvid: history.bvid, title: title, author: trimmed(author_name) ?? "",
                          cover: BiliHTTP.imageURL(cover), duration: length, views: 0,
                          category: trimmed(tag_name) ?? "视频", summary: "", cid: history.cid)
        let page = VideoPage(cid: history.cid, title: part, duration: length)
        let date = view_at.flatMap { timestamp -> Date? in
            guard timestamp > 0, TimeInterval(timestamp) < Date.distantFuture.timeIntervalSince1970 else { return nil }
            return Date(timeIntervalSince1970: TimeInterval(timestamp))
        }
        return WatchRecord(video: video, page: page, seconds: seconds, completed: completed, watchedAt: date)
    }

    private func trimmed(_ text: String?) -> String? {
        let value = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }
}
