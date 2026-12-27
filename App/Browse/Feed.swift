import Foundation
import Combine

// An editorial selection. The live feed replaces its metadata when available.
extension Video {
    static let spotlight = Video(
        bvid: "BV1knSMzvEic", title: "和Links徒步三天，拍出了影视飓风最长的一期", author: "影视飓风",
        cover: URL(string: "https://i0.hdslb.com/bfs/archive/0e65bddf00c7cfac4b441f7b126741138f8387e6.jpg"),
        duration: 3877, views: 0, category: "旅行",
        summary: "影视飓风和 Links 再次出发，用三天时间穿过新西兰的森林、山脊和风雨。", cid: 44759060288
    )
}

enum ContentSource: Equatable {
    case popular
    case topic(Int, String)
    case keyword(String)

    func fetch(page: Int) async throws -> [Video] {
        switch self {
        case .popular: return try await Catalog.shared.popular(page: page)
        case let .topic(id, _): return try await Catalog.shared.region(id: id, page: page)
        case let .keyword(word): return try await Catalog.shared.search(word, page: page)
        }
    }

    var terms: [String] {
        switch self {
        case .popular: return []
        case let .keyword(word): return [word]
        case let .topic(_, name):
            let related = ["动画": ["番剧", "二创"], "美食": ["吃", "干饭", "烹饪"],
                           "动物": ["猫", "狗", "喵", "宠物"], "旅行": ["徒步", "出行", "旅行"],
                           "科技": ["数码", "AI"], "运动": ["体育", "跑步", "健身"],
                           "知识": ["科普", "历史"], "影视": ["电影", "剧版"]]
            return [name] + (related[name] ?? [])
        }
    }
}

@MainActor
final class Feed: ObservableObject {
    @Published private(set) var videos: [Video] = []
    @Published private(set) var loading = false
    @Published private(set) var message: String?
    @Published private(set) var hasMore = false
    private(set) var source: ContentSource?
    private(set) var minimumMinutes: Int?
    private var page = 0
    private var request: Task<Void, Never>?

    deinit { request?.cancel() }

    func load(_ next: ContentSource, more: Bool = false, local: [Video] = [], minimumMinutes: Int? = nil) {
        let continuing = more && next == source
        if continuing && loading { return }

        let cutoff: Int?
        switch next {
        case .keyword: cutoff = nil
        case .popular, .topic:
            let requested = continuing ? self.minimumMinutes : (minimumMinutes ?? self.minimumMinutes)
            cutoff = LongForm.normalized(requested)
        }

        request?.cancel()
        if !continuing {
            // Keep the last successful list visible on refresh, but never after a filter change.
            if source != next || self.minimumMinutes != cutoff { videos = [] }
            page = 0
            hasMore = false
        }
        source = next
        self.minimumMinutes = cutoff
        loading = true
        message = nil

        let existing = continuing ? videos : []
        let start = page
        request = Task { [weak self] in
            var batch = LongForm.Batch(after: start, existing: existing, minimumMinutes: cutoff)
            var rows = existing
            do {
                while let target = batch.nextPage {
                    try Task.checkCancellation()
                    let items = try await next.fetch(page: target)
                    try Task.checkCancellation()
                    let additions = batch.accept(items)
                    self?.page = batch.page
                    self?.hasMore = batch.hasMore
                    if !additions.isEmpty {
                        rows += additions
                        self?.videos = rows
                    }
                }
                if rows.isEmpty { self?.videos = [] }
            } catch {
                guard !Task.isCancelled, let self else { return }
                var hint = ""
                if batch.page == 0 && next != .popular && self.videos.isEmpty {
                    let terms = next.terms
                    let matches = local.filter { item in
                        let text = item.title + " " + item.author + " " + item.category + " " + item.bvid
                        return terms.contains { text.localizedCaseInsensitiveContains($0) }
                    }
                    var fallback = LongForm.Batch(minimumMinutes: cutoff)
                    self.videos = fallback.accept(matches)
                    if !self.videos.isEmpty { hint = " 当前仅显示本机匹配的内容。" }
                }
                self.message = error.localizedDescription + hint
            }
            self?.loading = false
        }
    }

    func retry(local: [Video]) {
        if let source {
            load(source, more: page > 0, local: local, minimumMinutes: minimumMinutes)
        }
    }
}
