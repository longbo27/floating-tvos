import Foundation

struct Danmaku: Identifiable, Sendable {
    let id: Int64
    let time: Double       // Seconds relative to the start of this video part.
    let mode: Int
    let size: Int
    let color: Int
    let text: String
    let weight: Int
    let sender: String     // Opaque sender identifier supplied by the server.
}

enum DanmakuError: LocalizedError, Equatable {
    case unavailable, rateLimited, invalidResponse, connection

    var errorDescription: String? {
        switch self {
        case .unavailable: return "该视频的弹幕暂不可用。"
        case .rateLimited: return "弹幕请求过于频繁，请稍后再试。"
        case .invalidResponse: return "无法解析弹幕数据，请稍后刷新。"
        case .connection: return "弹幕加载失败，请检查网络后刷新。"
        }
    }
}

actor DanmakuService {
    static let shared = DanmakuService()
    private struct Key: Equatable { let cid, index: Int }
    private var cache: [(key: Key, expiry: ContinuousClock.Instant, items: [Danmaku])] = []
    private var pending: [(key: Key, task: Task<[Danmaku], Error>)] = []
    private let session: URLSession

    init(session: URLSession = BiliHTTP.session()) {
        self.session = session
    }

    /// Each request covers one six-minute window. Never fetch all windows for long videos.
    func segment(cid: Int, index: Int, refresh: Bool = false) async throws -> [Danmaku] {
        try Task.checkCancellation()
        guard cid > 0, index > 0 else { throw DanmakuError.unavailable }
        let key = Key(cid: cid, index: index)
        cache.removeAll { $0.expiry <= .now }
        if !refresh, let entry = cache.first(where: { $0.key == key }) {
            return entry.items
        }

        // A seek and a prefetch can target the same segment. Share that request and
        // bound outstanding work if the viewer scrubs rapidly through a long video.
        if let active = pending.first(where: { $0.key == key }) {
            let items = try await active.task.value
            try Task.checkCancellation()
            return items
        }
        if pending.count == 3 { pending.removeFirst().task.cancel() }
        let task = Task { [session] in
            try await Self.fetch(session: session, cid: cid, index: index)
        }
        pending.append((key, task))
        defer { pending.removeAll { $0.task == task } }
        let items = try await task.value
        guard !task.isCancelled else { throw CancellationError() }
        cache.removeAll { $0.key == key }
        if cache.count == 5 { cache.removeFirst() }
        cache.append((key, .now.advanced(by: .seconds(120)), items))
        try Task.checkCancellation()
        return items
    }

    private static func fetch(session: URLSession, cid: Int, index: Int) async throws -> [Danmaku] {
        let path = "https://api.bilibili.com/x/v2/dm/web/seg.so?type=1&oid=\(cid)&segment_index=\(index)"
        guard let url = URL(string: path) else { throw DanmakuError.unavailable }
        var request = BiliHTTP.request(url)
        request.timeoutInterval = 10
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")

        for attempt in 0...1 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(600)) }
            try Task.checkCancellation()
            do {
                let (data, response) = try await session.data(for: request)
                try Task.checkCancellation()
                switch (response as? HTTPURLResponse)?.statusCode {
                case 200: return try decode(data)
                case 401, 403, 404: throw DanmakuError.unavailable
                case 412, 429: throw DanmakuError.rateLimited
                case 502, 503, 504: continue
                default: throw DanmakuError.connection
                }
            } catch let error as URLError {
                try Task.checkCancellation()
                guard [.timedOut, .networkConnectionLost].contains(error.code) else {
                    throw DanmakuError.connection
                }
            }
        }
        throw DanmakuError.connection
    }

    static func decode(_ data: Data) throws -> [Danmaku] {
        guard data.count <= 2 * 1024 * 1024 else { throw DanmakuError.invalidResponse }
        if data.first == 0x7B {
            struct Failure: Decodable { let code: Int }
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            if let code = failure?.code, [-352, -412, -509, -799].contains(code) {
                throw DanmakuError.rateLimited
            }
            throw DanmakuError.unavailable
        }
        var reply = WireReader(bytes: Array(data)[...])
        var items = [Danmaku]()
        var seen = Set<Int64>()
        var count = 0
        while let tag = try reply.nextTag() {
            guard tag == 10 else {
                try reply.skip(tag)
                continue
            }
            count += 1
            if count > 8192 { throw DanmakuError.invalidResponse }
            if count.isMultiple(of: 128) { try Task.checkCancellation() }
            var element = WireReader(bytes: try reply.block())
            if let item = try element.comment(), seen.insert(item.id).inserted {
                items.append(item)
            }
        }
        items.sort { $0.time < $1.time }
        return items
    }
}

// DmSegMobileReply contains repeated DanmakuElem messages in field 1.
// Keep nested messages as slices of one buffer and ignore unrelated protobuf fields.
private struct WireReader {
    var bytes: ArraySlice<UInt8>

    mutating func comment() throws -> Danmaku? {
        var id: Int64 = 0
        var milliseconds = 0, mode = 1, size = 25, color = 0, weight = 0
        var sender = "", text = ""
        while let tag = try nextTag() {
            switch tag {
            case 8: id = Int64(bitPattern: try varint())
            case 16: milliseconds = try integer()
            case 24: mode = try integer()
            case 32: size = try integer()
            case 40: color = try integer()
            case 50:
                let raw = try block()
                guard raw.count <= 128 else { return nil }
                sender = String(decoding: raw, as: UTF8.self)
            case 58:
                let raw = try block()
                guard raw.count <= 1024, let body = String(bytes: raw, encoding: .utf8) else { return nil }
                text = body.trimmingCharacters(in: .whitespacesAndNewlines)
            case 72: weight = try integer()
            default: try skip(tag)
            }
        }
        guard id > 0, !text.isEmpty, milliseconds >= 0, (1...128).contains(size) else { return nil }
        return Danmaku(id: id, time: Double(milliseconds) / 1000, mode: mode, size: size,
                       color: color & 0xFFFFFF, text: text, weight: weight, sender: sender)
    }

    mutating func nextTag() throws -> UInt32? {
        guard !bytes.isEmpty else { return nil }
        guard let tag = UInt32(exactly: try varint()), tag >= 8 else { throw DanmakuError.invalidResponse }
        return tag
    }

    mutating func block() throws -> ArraySlice<UInt8> {
        guard let length = Int(exactly: try varint()), length <= bytes.count else {
            throw DanmakuError.invalidResponse
        }
        let result = bytes.prefix(length)
        bytes.removeFirst(length)
        return result
    }

    mutating func skip(_ tag: UInt32) throws {
        switch tag & 7 {
        case 0: _ = try varint()
        case 1, 5:
            let width = tag & 7 == 1 ? 8 : 4
            guard bytes.count >= width else { throw DanmakuError.invalidResponse }
            bytes.removeFirst(width)
        case 2: _ = try block()
        default: throw DanmakuError.invalidResponse
        }
    }

    private mutating func integer() throws -> Int {
        Int(Int32(truncatingIfNeeded: try varint()))
    }

    private mutating func varint() throws -> UInt64 {
        var value: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard let byte = bytes.popFirst(), shift < 63 || byte <= 1 else {
                throw DanmakuError.invalidResponse
            }
            value |= UInt64(byte & 0x7F) << shift
            if byte < 0x80 { return value }
        }
        throw DanmakuError.invalidResponse
    }
}
