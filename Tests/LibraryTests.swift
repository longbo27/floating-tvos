import XCTest
@testable import BiliCore

final class LibraryTests: XCTestCase {
    let video = Video(bvid: "BV1knSMzvEic", title: "旅程", author: "作者", cover: nil, duration: 3800,
                      views: 2315001, category: "旅行", summary: "一段旅程", cid: 10)
    let second = VideoPage(cid: 11, title: "第二天", duration: 132)

    func testSavingAndPlaybackAcrossRestarts() throws {
        var library = LocalLibrary()
        library.toggle(video)
        library.record(video, page: try XCTUnwrap(video.firstPage), seconds: 105.5)
        library.record(video, page: second, seconds: 47.8)
        let data = try JSONEncoder().encode(library)
        var restored = try JSONDecoder().decode(LocalLibrary.self, from: data)
        XCTAssertEqual(restored.history.count, 1)
        XCTAssertEqual(restored.record(video)?.page.cid, 11)
        XCTAssertEqual(restored.record(video)?.resumeAt, 47)
        restored.clearHistory()
        XCTAssertTrue(restored.contains(video))
        restored.toggle(video)
        XCTAssertTrue(restored.saved.isEmpty)
    }

    func testInvalidPositionDoesNotDestroyProgressOrResumeFinishedVideo() {
        var library = LocalLibrary()
        library.record(video, page: second, seconds: 33)
        library.record(video, page: second, seconds: .nan)
        library.record(video, page: second, seconds: 0)
        XCTAssertEqual(library.record(video)?.progress, 0.25)
        library.record(video, page: second, seconds: 131)
        XCTAssertEqual(library.record(video)?.resumeAt, 0)
        XCTAssertEqual(library.record(video)?.progress, 1)
    }

    func testLabels() {
        XCTAssertEqual(video.viewCount, "231.5万")
        XCTAssertEqual(65.clockText, "01:05")
        XCTAssertEqual(3765.clockText, "1:02:45")
    }
}

extension LibraryTests {
    func testSelectedPartTakesPriorityOverRecentActivityInOtherParts() throws {
        let first = try XCTUnwrap(video.firstPage)
        let tv = WatchRecord(video: video, page: first, seconds: 10, completed: false, watchedAt: Date())
        let phone = WatchRecord(video: video, page: second, seconds: 110, completed: false, watchedAt: .distantPast)
        XCTAssertEqual(WatchRecord.latest(local: tv, account: phone), tv)
        XCTAssertEqual(WatchRecord.latest(local: tv, account: phone, cid: second.cid), phone)
        XCTAssertEqual(WatchRecord.latest(local: tv, account: phone, cid: first.cid), tv)
        XCTAssertNil(WatchRecord.latest(local: tv, account: phone, cid: 99))
    }

    func testResumeAfterRewindAndTrimmedUploads() {
        XCTAssertEqual(PlaybackPosition.start(requested: 522, lastPlayed: 0), 522)
        XCTAssertEqual(PlaybackPosition.start(requested: 522, lastPlayed: 101.7), 101.7)
        XCTAssertEqual(PlaybackPosition.start(requested: 522, lastPlayed: 0, duration: 500), 0)
        XCTAssertEqual(PlaybackPosition.start(requested: 522, lastPlayed: 0, duration: 522), 0)
        XCTAssertEqual(PlaybackPosition.start(requested: 522, lastPlayed: 110, duration: 500), 110)
    }

    func testNewerPhonePartBeatsLargerTVTimestampAndViceVersa() throws {
        var library = LocalLibrary()
        let first = try XCTUnwrap(video.firstPage)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        library.record(video, page: first, seconds: 700, now: now)
        let phone = WatchRecord(video: video, page: second, seconds: 43, completed: false, watchedAt: now.addingTimeInterval(60))
        XCTAssertEqual(WatchRecord.latest(local: library.record(video), account: phone), phone)
        library.record(video, page: second, seconds: 2, now: now.addingTimeInterval(100))
        XCTAssertEqual(WatchRecord.latest(local: library.record(video), account: phone)?.resumeAt, 2)
        library.record(video, page: second, seconds: 132, ended: true, now: now.addingTimeInterval(120))
        XCTAssertEqual(WatchRecord.latest(local: library.record(video), account: phone)?.resumeAt, 0)
        XCTAssertEqual(WatchRecord.latest(local: nil, account: phone)?.page.cid, 11)
    }

    func testLegacySavedProgressAndInvalidPositions() throws {
        let legacy = WatchRecord(video: video, page: second, seconds: 45, completed: false, watchedAt: nil)
        let data = try JSONEncoder().encode(legacy)
        let decoded = try JSONDecoder().decode(WatchRecord.self, from: data)
        XCTAssertEqual(WatchRecord.latest(local: decoded, account: nil)?.resumeAt, 45)
        let end = WatchRecord(video: video, page: second, seconds: 140, completed: false, watchedAt: Date())
        XCTAssertEqual(end.resumeAt, 0)
        XCTAssertEqual(WatchRecord.latest(local: decoded, account: end), end)
    }
}
