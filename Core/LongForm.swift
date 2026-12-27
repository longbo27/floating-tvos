enum LongForm {
    static let thresholds = [10, 15, 30, 60]
    static let defaultMinutes = 15

    static func normalized(_ minutes: Int?) -> Int {
        guard let minutes, thresholds.contains(minutes) else { return defaultMinutes }
        return minutes
    }

    /// Duration is in seconds. Preserve the service's ranking among eligible videos.
    static func qualifies(_ video: Video, minimumMinutes: Int) -> Bool {
        video.duration >= normalized(minimumMinutes) * 60
    }

    /// Each user action can fill three TV rows. The request budget applies even when
    /// every result is short. Explicit searches pass nil and load one unfiltered page.
    struct Batch {
        private let minimumMinutes: Int?
        private var remainingPages: Int
        private var seen: Set<String>
        private var added = 0
        private var previousIDs: Set<String>?
        private(set) var page: Int
        private(set) var hasMore = true

        init(after page: Int = 0, existing: [Video] = [], minimumMinutes: Int?) {
            self.page = page
            self.minimumMinutes = minimumMinutes.map { normalized($0) }
            remainingPages = minimumMinutes == nil ? 1 : 3
            seen = Set(existing.map(\.id))
        }

        var nextPage: Int? {
            hasMore && added < 12 && remainingPages > 0 ? page + 1 : nil
        }

        /// Advance only on a successful response, leaving failed pages available for retry.
        mutating func accept(_ items: [Video]) -> [Video] {
            guard let nextPage else { return [] }
            page = nextPage
            remainingPages -= 1
            let results = items.filter { video in
                if let minimumMinutes, !qualifies(video, minimumMinutes: minimumMinutes) { return false }
                return seen.insert(video.id).inserted
            }
            added += results.count
            if minimumMinutes != nil {
                let ids = Set(items.map(\.id))
                hasMore = !ids.isEmpty && (ids != previousIDs || !results.isEmpty)
                previousIDs = ids
            } else {
                hasMore = !results.isEmpty && items.count > 1
            }
            return results
        }
    }
}
