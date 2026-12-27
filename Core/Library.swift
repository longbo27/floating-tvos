import Foundation

struct WatchRecord: Codable, Identifiable, Equatable, Sendable {
    let video: Video
    let page: VideoPage
    let seconds: Int
    let completed: Bool
    // Optional so libraries saved before account history support remain decodable.
    let watchedAt: Date?
    var id: String { video.id }

    var resumeAt: Int {
        guard !completed, seconds > 0, page.duration <= 0 || seconds < page.duration else { return 0 }
        return seconds
    }

    var positionLabel: String {
        if completed { return "已看完" }
        return resumeAt > 0 ? "看到 " + resumeAt.clockText : "从头播放"
    }

    // A newer observation can be a rewind, a completed video or a different part.
    // The larger number of elapsed seconds does not necessarily represent the latest position.
    static func latest(local: Self?, account: Self?, cid: Int? = nil) -> Self? {
        let local = cid == nil || local?.page.cid == cid ? local : nil
        let account = cid == nil || account?.page.cid == cid ? account : nil
        guard let local else { return account }
        guard let account else { return local }
        if let localDate = local.watchedAt, localDate >= (account.watchedAt ?? .distantPast) { return local }
        return account
    }

    var progress: Double {
        if completed { return 1 }
        guard page.duration > 0 else { return 0 }
        return min(1, Double(seconds) / Double(page.duration))
    }
}

enum PlaybackPosition {
    // A retry after a rewind must use the playback clock, even when the phone was further ahead.
    static func start(requested: Double, lastPlayed: Double, duration: Double = .nan) -> Double {
        let target = lastPlayed.isFinite && lastPlayed > 0 ? lastPlayed : requested
        guard target.isFinite, target > 0 else { return 0 }
        return duration.isFinite && duration > 0 && target >= duration ? 0 : target
    }
}

struct LocalLibrary: Codable, Equatable {
    private(set) var saved: [Video] = []
    private(set) var history: [WatchRecord] = []

    func contains(_ video: Video) -> Bool { saved.contains { $0.id == video.id } }
    func record(_ video: Video) -> WatchRecord? { history.first { $0.id == video.id } }

    mutating func toggle(_ video: Video) {
        if contains(video) {
            saved.removeAll { $0.id == video.id }
        } else {
            saved.insert(video.compactCopy, at: 0)
        }
    }

    mutating func record(_ video: Video, page: VideoPage, seconds: Double, ended: Bool = false, now: Date = Date()) {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max), ended || seconds >= 1 else { return }
        let finished = ended || (page.duration > 10 && seconds >= Double(page.duration - 3))
        let item = WatchRecord(video: video.compactCopy, page: page, seconds: Int(seconds), completed: finished, watchedAt: now)
        if let first = history.first, first.id == item.id, first.page == item.page,
           first.seconds == item.seconds, first.completed == item.completed,
           let date = first.watchedAt, abs(now.timeIntervalSince(date)) < 1 { return }
        history.removeAll { $0.id == video.id }
        history.insert(item, at: 0)
        history = Array(history.prefix(80))
    }

    mutating func clearHistory() { history.removeAll() }
}

extension Video {
    // Keep the on-device library small. Playback URLs are never persisted.
    fileprivate var compactCopy: Video {
        Video(bvid: bvid, title: title, author: author, cover: cover, duration: duration,
              views: views, category: category, summary: String(summary.prefix(180)), cid: cid)
    }

    var firstPage: VideoPage? {
        guard let cid else { return nil }
        return VideoPage(cid: cid, title: title, duration: duration)
    }

    var viewCount: String {
        let divisor = views >= 100_000_000 ? 100_000_000 : 10_000
        guard views >= divisor else { return String(views) }
        let units = (Double(views) / Double(divisor) * 10).rounded() / 10
        return units.formatted(.number.locale(Locale(identifier: "zh_CN")).precision(.fractionLength(0...1))) +
            (divisor == 10_000 ? "万" : "亿")
    }
}

extension Int {
    var clockText: String {
        let time = Swift.max(0, self)
        return time >= 3600
            ? String(format: "%d:%02d:%02d", time / 3600, time / 60 % 60, time % 60)
            : String(format: "%02d:%02d", time / 60, time % 60)
    }
}
