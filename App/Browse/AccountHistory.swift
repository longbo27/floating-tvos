import Foundation

/// Cloud history lives in memory for one login session. LocalLibrary is the only persisted library.
struct AccountHistory {
    var session: UUID?
    var records: [WatchRecord] = []
    var next: HistoryCursor?
    var loading = false
    var error: String?
    var loadingMoreFailed = false
    var signedIn: Bool { session != nil }

    mutating func accept(_ page: HistoryPage, more: Bool) {
        if !more { records.removeAll(keepingCapacity: true) }
        var seen = Set(records.map(\.id))
        records.append(contentsOf: page.records.filter { seen.insert($0.id).inserted })
        next = more && page.next == next ? nil : page.next
        loading = false
        loadingMoreFailed = false
        error = nil
    }
}

extension AppState {
    func clearAccountHistory() {
        historyRequest?.cancel()
        historyRequest = nil
        accountHistory = AccountHistory()
    }

    func refreshHistory(more: Bool = false) {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITesting") {
            if ProcessInfo.processInfo.arguments.contains("-HistoryFixture") {
                installHistoryFixture()
            }
            return
        }
        #endif
        let cursor = more ? accountHistory.next : nil
        if more && (cursor == nil || accountHistory.loading) { return }
        historyRequest?.cancel()
        historyRequest = Task { [weak self] in
            let revision = await BiliAccount.shared.sessionRevision()
            guard let self, !Task.isCancelled else { return }
            guard let revision else {
                accountHistory = AccountHistory()
                return
            }
            let sameSession = revision == accountHistory.session
            if !sameSession { accountHistory = AccountHistory(session: revision) }
            accountHistory.loading = true
            accountHistory.error = nil
            let page: HistoryPage
            do {
                page = try await HistoryService.shared.fetch(cursor: sameSession ? cursor : nil)
            } catch {
                let current = await BiliAccount.shared.sessionRevision()
                guard !Task.isCancelled else { return }
                guard current == revision else {
                    accountHistory = AccountHistory()
                    return
                }
                if case HistoryError.signedOut = error {
                    // Check the profile before treating an isolated history endpoint failure
                    // as an expired login. Only profile() may expire the saved credential.
                    accountHistory.records.removeAll()
                    accountHistory.next = nil
                    let profile = try? await BiliAccount.shared.profile()
                    let confirmed = await BiliAccount.shared.sessionRevision()
                    guard !Task.isCancelled, confirmed == nil || confirmed == revision else { return }
                    if profile != nil {
                        accountHistory = AccountHistory(session: revision, error: HistoryError.unavailable.localizedDescription)
                    } else {
                        accountHistory = AccountHistory(error: "无法验证登录状态，请用手机重新扫码。")
                    }
                } else {
                    accountHistory.loading = false
                    accountHistory.loadingMoreFailed = sameSession && more
                    accountHistory.error = error.localizedDescription
                }
                return
            }
            let current = await BiliAccount.shared.sessionRevision()
            guard !Task.isCancelled else { return }
            guard current == revision else {
                accountHistory = AccountHistory()
                return
            }
            accountHistory.accept(page, more: sameSession && more)
        }
    }

    func latestRecord(for video: Video, cid: Int? = nil) -> WatchRecord? {
        WatchRecord.latest(local: library.record(video),
                           account: accountHistory.records.first { $0.id == video.id }, cid: cid)
    }

    /// An explicit history selection always opens the exact part and time printed on that card.
    func resume(_ record: WatchRecord) {
        playback = PlaybackRequest(video: record.video, page: record.page, position: record.resumeAt)
    }

    var continueOnTV: WatchRecord? {
        guard accountHistory.signedIn else { return nil }
        return accountHistory.records.compactMap { entry in
            WatchRecord.latest(local: library.record(entry.video), account: entry)
        }
        .filter { $0.resumeAt > 0 && $0.page.duration >= minimumMinutes * 60 }
        .max { ($0.watchedAt ?? .distantPast) < ($1.watchedAt ?? .distantPast) }
    }

    #if DEBUG
    // This mode is available only in the UI test process. It uses a public video and synthetic positions.
    private func installHistoryFixture() {
        guard accountHistory.session == nil else { return }
        let timestamp = Int(Date().timeIntervalSince1970) - 600
        let data = Data(#"""
        {"code":0,"data":{"list":[
          {"title":"和Links徒步三天，拍出了影视飓风最长的一期","author_name":"影视飓风",
           "cover":"https://i0.hdslb.com/bfs/archive/0e65bddf00c7cfac4b441f7b126741138f8387e6.jpg",
           "duration":3877,"progress":522,"view_at":\#(timestamp),
           "history":{"dt":3,"business":"archive","bvid":"BV1knSMzvEic","cid":44759060288,"page":1}},
          {"title":"赶海看看能抓到啥好东西","author_name":"辉老板赶海",
           "cover":"https://i2.hdslb.com/bfs/archive/4e64eba951c64d409b7b3e287f6b27b516b83ca6.jpg",
           "duration":137,"progress":55,"view_at":\#(timestamp - 1000),
           "history":{"dt":3,"business":"archive","bvid":"BV19uStzCEC2","cid":44757945812,"page":1}}
        ]}}
        """#.utf8)
        guard let page = try? HistoryService.parse(data) else { return }
        accountHistory = AccountHistory(session: UUID(), records: page.records)
    }
    #endif
}
