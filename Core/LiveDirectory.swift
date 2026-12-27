import Foundation

enum LiveCategory: String, CaseIterable, Sendable, Identifiable {
    case popular = "热门", outdoor = "户外", knowledge = "知识", events = "赛事"
    case online = "网游", singlePlayer = "单机游戏"

    var id: String { rawValue }

    fileprivate var parent: Int {
        switch self {
        case .popular: return 0
        case .outdoor: return 10
        case .knowledge: return 11
        case .events: return 13
        case .online: return 2
        case .singlePlayer: return 6
        }
    }

    fileprivate var area: Int { self == .outdoor ? 368 : 0 }

    fileprivate func accepts(_ card: LiveCard) -> Bool {
        if self == .popular {
            // Video-oriented sections, including mobile games. Skip radio and voice chat.
            return [2, 3, 6, 10, 11, 13].contains(card.parent)
        }
        return card.parent == parent && (area == 0 || card.area == area)
    }
}

enum LiveDirectoryError: LocalizedError, Equatable {
    case connection, rateLimited, invalidResponse

    var errorDescription: String? {
        switch self {
        case .connection: return "暂时无法连接哔哩哔哩直播，请检查网络后重试。"
        case .rateLimited: return "哔哩哔哩暂时限制了直播列表的访问，请稍后重试。"
        case .invalidResponse: return "暂时无法读取直播列表，请稍后重试。"
        }
    }
}

actor LiveDirectory {
    static let shared = LiveDirectory()
    private let session: URLSession
    private let pageSize = 20
    private var featured: [LiveCard]?

    init(session: URLSession = BiliHTTP.session()) {
        self.session = session
    }

    func rooms(category: LiveCategory, page: Int) async throws -> [LiveRoom] {
        guard page > 0 else { return [] }
        if category == .popular {
            // One homepage request supplies all sections. Keep a consistent ranking while
            // paging through this snapshot. Returning to page one explicitly refreshes it.
            if page == 1 || featured == nil {
                do {
                    featured = try await homepage()
                } catch let error as LiveDirectoryError where error != .rateLimited {
                    featured = [] // The independent all-areas feed also accepts popularity order.
                }
            }
            if let featured, !featured.isEmpty {
                guard page - 1 <= featured.count / pageSize else { return [] }
                return featured.dropFirst((page - 1) * pageSize).prefix(pageSize).map(\.room)
            }
        }
        do {
            let size = category == .popular ? 50 : pageSize
            let data = try await get("room/v3/area/getRoomList", [
                ("platform", "web"), ("parent_area_id", String(category.parent)),
                ("area_id", String(category.area)), ("page", String(page)),
                ("page_size", String(size)), ("sort_type", "online")
            ])
            guard let rows = data.list else {
                if data.count == 0 { return [] }
                throw LiveDirectoryError.invalidResponse
            }
            return Self.ranked(rows, category: category).prefix(pageSize).map(\.room)
        } catch let error as LiveDirectoryError where error != .rateLimited && category != .popular && page == 1 {
            let backup = try await homepage().filter(category.accepts)
            guard !backup.isEmpty else { throw error }
            return backup.prefix(pageSize).map(\.room)
        }
    }

    private func homepage() async throws -> [LiveCard] {
        let data = try await get("xlive/web-interface/v1/index/getList", [("platform", "web")])
        let rows = data.room_list?.flatMap { $0.list ?? [] } ?? []
        let cards = Self.ranked(rows, category: .popular)
        guard !cards.isEmpty else { throw LiveDirectoryError.invalidResponse }
        return cards
    }

    private static func ranked(_ rows: [DirectoryResponse.Row], category: LiveCategory) -> [LiveCard] {
        var seen = Set<Int>()
        return rows.compactMap(\.card)
            .filter(category.accepts)
            .sorted { ($0.room.viewers ?? -1) > ($1.room.viewers ?? -1) }
            .filter { seen.insert($0.room.id).inserted }
    }

    private func get(_ path: String, _ query: [(String, String)]) async throws -> DirectoryResponse.Payload {
        try Task.checkCancellation()
        let url = URL(string: "https://api.live.bilibili.com")!.appendingPathComponent(path)
            .appending(queryItems: query.map { URLQueryItem(name: $0.0, value: $0.1) })
        var request = BiliHTTP.request(url)
        request.setValue("https://live.bilibili.com/", forHTTPHeaderField: "Referer")
        let response: URLResponse
        let data: Data
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            try Task.checkCancellation()
            throw LiveDirectoryError.connection
        }
        try Task.checkCancellation()
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 401, 403, 412, 429: throw LiveDirectoryError.rateLimited
        default: throw LiveDirectoryError.connection
        }
        guard let result = try? JSONDecoder().decode(DirectoryResponse.self, from: data) else {
            throw LiveDirectoryError.invalidResponse
        }
        if [-101, -352, -403, -412, -509, -799].contains(result.code) { throw LiveDirectoryError.rateLimited }
        guard result.code == 0, let payload = result.data else { throw LiveDirectoryError.invalidResponse }
        return payload
    }
}

private struct LiveCard {
    let room: LiveRoom
    let parent: Int
    let area: Int
}

private struct DirectoryResponse: Decodable {
    let code: Int
    let data: Payload?
    private enum CodingKeys: CodingKey { case code, data }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        code = try values.decode(Int.self, forKey: .code)
        data = code == 0 ? try values.decode(Payload.self, forKey: .data) : nil
    }

    struct Payload: Decodable {
        let count: Int?
        let list: [Row]?
        let room_list: [Section]?
    }
    struct Section: Decodable { let list: [Row]? }
    struct Row: Decodable {
        let card: LiveCard?
        init(from decoder: Decoder) throws {
            card = (try? Room(from: decoder))?.card
        }
    }

    struct Room: Decodable {
        let roomid: Int
        let uid, online, live_status, area_v2_id, area_v2_parent_id, area_id, parent_id: Int?
        let title, uname: String
        let area_v2_name, area_name, area_v2_parent_name, cover, user_cover, system_cover, keyframe: String?
        let status, is_ad, is_hidden, is_locked, encrypted, is_pay: Flag?

        var card: LiveCard? {
            // Both endpoints list on-air rooms. V3 omits status. Playback rechecks the room.
            guard roomid > 0, let parent = area_v2_parent_id ?? parent_id,
                  (live_status ?? 1) == 1, status?.value != false,
                  ![is_ad, is_hidden, is_locked, encrypted, is_pay].contains(where: { $0?.value == true }),
                  let title = clean(title), let host = clean(uname) else { return nil }
            let category = clean(area_v2_name) ?? clean(area_name) ?? clean(area_v2_parent_name) ?? "直播"
            let image = [cover, user_cover, system_cover, keyframe].lazy.compactMap(BiliHTTP.imageURL).first
            // online is Bilibili's popularity metric. watched_show is cumulative and is not interchangeable.
            // Only this room's explicit uid identifies the broadcaster. Never substitute roomid.
            let room = LiveRoom(id: roomid, title: title, host: host, cover: image, category: category,
                                viewers: online.flatMap { $0 >= 0 ? $0 : nil }, isLive: true, hostID: uid)
            return LiveCard(room: room, parent: parent, area: area_v2_id ?? area_id ?? 0)
        }

        private func clean(_ value: String?) -> String? {
            guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
    }

    struct Flag: Decodable {
        let value: Bool
        init(from decoder: Decoder) throws {
            let field = try decoder.singleValueContainer()
            if let flag = try? field.decode(Bool.self) { value = flag }
            else { value = try field.decode(Int.self) != 0 }
        }
    }
}
