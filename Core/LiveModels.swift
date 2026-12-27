import Foundation

struct LiveRoom: Identifiable, Hashable, Sendable {
    let id: Int
    let title: String
    let host: String
    let cover: URL?
    let category: String
    let viewers: Int?
    let isLive: Bool
    let hostID: Int?
    let shortID: Int?

    init(id: Int, title: String, host: String, cover: URL?, category: String, viewers: Int?,
         isLive: Bool, hostID: Int? = nil, shortID: Int? = nil) {
        self.id = id
        self.title = title
        self.host = host
        self.cover = cover
        self.category = category
        self.viewers = viewers
        self.isLive = isLive
        self.hostID = hostID.flatMap { $0 > 0 ? $0 : nil }
        self.shortID = shortID.flatMap { $0 > 0 && $0 != id ? $0 : nil }
    }

    static func parseID(_ text: String) -> Int? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func digits(_ s: String) -> Int? {
            guard !s.isEmpty, s.utf8.allSatisfy({ (48...57).contains($0) }),
                  let id = Int(s), id > 0 else { return nil }
            return id
        }
        if let id = digits(value) { return id }
        guard value.utf8.count < 4096, let url = URLComponents(string: value),
              ["https", "http"].contains(url.scheme?.lowercased()),
              ["live.bilibili.com", "m.live.bilibili.com"].contains(url.host?.lowercased()),
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        let path = url.percentEncodedPath.split(separator: "/")
        if path.count == 1 { return digits(String(path[0])) }
        if path.count == 2, ["blanc", "h5"].contains(String(path[0])) { return digits(String(path[1])) }
        return nil
    }

    #if DEBUG
    static var previewRooms: [LiveRoom] {
        [
            LiveRoom(id: 760727, title: "直播间演示", host: "席亚洲", cover: nil, category: "知识",
                     viewers: nil, isLive: true, hostID: 397672),
            LiveRoom(id: 70401, title: "直播间演示", host: "手冢文轩", cover: nil, category: "互动",
                     viewers: nil, isLive: false, hostID: 170338)
        ]
    }
    #endif
}

struct LiveSource: Sendable {
    let urls: [URL]
    let quality: String
}

enum LiveSupport: String, CaseIterable, Identifiable, Sendable {
    case gift = "送礼打赏"
    case guardPlan = "上舰"
    case message = "醒目留言"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .gift: return "gift.fill"
        case .guardPlan: return "ferry.fill"
        case .message: return "text.bubble.fill"
        }
    }

    // Never forward a typed URL, session cookie, CDN signature or payment token to the phone.
    func destination(for room: LiveRoom) -> URL? {
        guard room.id > 0 else { return nil }
        if self == .guardPlan, let uid = room.hostID {
            return URL(string: "https://live.bilibili.com/p/html/live-app-guard-info/index.html?uid=\(uid)")
        }
        return URL(string: "https://live.bilibili.com/\(room.id)")
    }
}
