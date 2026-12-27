import Foundation

struct LiveGift: Identifiable, Sendable, Equatable {
    let id: Int
    let name: String
    let imageURL: URL?
}

/// Read-only, anonymous previews. Only the current room's ordinary panel entries are eligible.
actor LiveGifts {
    static let shared = LiveGifts()
    private let session: URLSession

    init(session: URLSession = BiliHTTP.session()) {
        self.session = session
    }

    func list(roomID: Int) async throws -> [LiveGift] {
        guard roomID > 0 else { throw LiveServiceError.notFound }
        let panel = try await panel(roomID: roomID)
        if !panel.entries.isEmpty { return panel.previews }

        // Some rooms need explicit area IDs. Never substitute the global gift catalogue.
        let room: GiftRoom = try await get("room/v1/Room/get_info?room_id=\(roomID)")
        guard room.room_id > 0, room.room_id == roomID || room.short_id == roomID,
              let parent = room.parent_area_id, let area = room.area_id, parent > 0, area > 0 else { return [] }
        return try await self.panel(roomID: room.room_id, area: "&area_parent_id=\(parent)&area_id=\(area)").previews
    }

    private func panel(roomID: Int, area: String = "") async throws -> GiftPanel {
        try await get("xlive/web-room/v1/giftPanel/roomGiftList?room_id=\(roomID)&platform=pc&source=live\(area)")
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        try Task.checkCancellation()
        guard let url = URL(string: "https://api.live.bilibili.com/" + path) else {
            throw LiveServiceError.invalidResponse
        }
        var request = BiliHTTP.request(url)
        request.timeoutInterval = 8
        request.setValue("https://live.bilibili.com/", forHTTPHeaderField: "Referer")
        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: request)
        } catch {
            try Task.checkCancellation()
            throw LiveServiceError.connection
        }
        try Task.checkCancellation()
        guard let http = result.1 as? HTTPURLResponse, http.url == url else {
            throw LiveServiceError.invalidResponse
        }
        switch http.statusCode {
        case 200: break
        case 412, 429: throw LiveServiceError.limited
        case 401, 403, 451: throw LiveServiceError.restricted
        case 404: throw LiveServiceError.notFound
        default: throw LiveServiceError.connection
        }
        guard let response = try? JSONDecoder().decode(GiftResponse<T>.self, from: result.0) else {
            throw LiveServiceError.invalidResponse
        }
        if [-352, -412, -509, -799].contains(response.code) { throw LiveServiceError.limited }
        guard response.code == 0 else { throw LiveServiceError.restricted }
        guard let value = response.data?.value else { throw LiveServiceError.invalidResponse }
        return value
    }
}

private struct GiftResponse<T: Decodable>: Decodable {
    let code: Int
    let data: GiftField<T>?
}

// Bad entries must not take down the rest of the room's panel.
private struct GiftField<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

private struct GiftRoom: Decodable {
    let room_id: Int
    let short_id, parent_area_id, area_id: Int?
}

private struct GiftPanel: Decodable {
    struct DataSection: Decodable { let room_gift_list: RoomList }
    struct RoomList: Decodable { let gold_list: [GiftField<Entry>]? }
    struct Config: Decodable { let base_config: Base }
    struct Base: Decodable { let list: [GiftField<Definition>]? }
    let gift_data: DataSection
    let gift_config: Config?

    var entries: [GiftField<Entry>] { gift_data.room_gift_list.gold_list ?? [] }

    var previews: [LiveGift] {
        var definitions: [Int: LiveGift] = [:]
        for field in gift_config?.base_config.list ?? [] {
            if let gift = field.value?.preview, definitions[gift.id] == nil { definitions[gift.id] = gift }
        }
        var items: [LiveGift] = []
        var seen = Set<Int>()
        for field in entries {
            guard let entry = field.value, entry.ordinary, let gift = definitions[entry.gift_id],
                  seen.insert(gift.id).inserted else { continue }
            items.append(gift)
            if items.count == 12 { break }
        }
        return items
    }

    struct Entry: Decodable {
        struct Special: Decodable { let special_type, is_use: Int? }
        struct Scene: Decodable { let scene: String? }
        let gift_id: Int
        let special: Special?
        let gift_scene: Scene?

        var ordinary: Bool {
            gift_id > 0 && (special?.special_type ?? 0) == 0 && special?.is_use != 0 &&
            (gift_scene?.scene ?? "default_gift") == "default_gift"
        }
    }

    struct Definition: Decodable {
        let id: Int
        let name: String
        let img_basic, corner_mark, left_corner_text: String?
        let type, gift_type, draw: Int?
        let gift_attrs: [Int]?

        var preview: LiveGift? {
            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard id > 0, !title.isEmpty, title.count <= 48,
                  (type ?? 0) == 0, (gift_type ?? 0) == 0, (draw ?? 0) == 0,
                  gift_attrs?.contains(where: { $0 != 0 }) != true else { return nil }
            let labels = [title, corner_mark, left_corner_text].compactMap { $0 }.joined(separator: "|")
                .precomposedStringWithCompatibilityMapping.lowercased().filter { !$0.isWhitespace }
            let excluded = ["盲盒", "测试", "test", "抽奖", "抽卡", "抽取", "扭蛋", "转盘", "宝箱", "福袋",
                            "红包", "互动", "人气票", "门票", "应援票", "粉丝团", "灯牌"]
            guard !excluded.contains(where: labels.contains) else { return nil }
            return LiveGift(id: id, name: title, imageURL: image)
        }

        private var image: URL? {
            guard let url = BiliHTTP.imageURL(img_basic), let host = url.host?.lowercased(),
                  ["s1", "s2", "i0", "i1", "i2"].contains(where: { host == $0 + ".hdslb.com" }),
                  url.port == nil, url.query == nil, url.fragment == nil,
                  url.path.hasPrefix("/bfs/"), !url.pathComponents.contains(".."),
                  ["png", "jpg", "jpeg", "webp"].contains(url.pathExtension.lowercased()) else { return nil }
            return url
        }
    }
}
