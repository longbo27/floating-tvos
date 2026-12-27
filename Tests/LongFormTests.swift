import XCTest
@testable import BiliCore

final class LongFormTests: XCTestCase {
    private func video(_ id: Int, _ duration: Int) -> Video {
        Video(bvid: "video-\(id)", title: "Title \(id)", author: "Author", cover: nil,
              duration: duration, views: 1000 - id, category: "旅行", summary: "", cid: id)
    }

    func testDefaultsAndInclusiveDurationCutoffs() {
        XCTAssertEqual(LongForm.thresholds, [10, 15, 30, 60])
        XCTAssertEqual(LongForm.defaultMinutes, 15)
        XCTAssertEqual(LongForm.normalized(nil), 15)
        XCTAssertEqual(LongForm.normalized(0), 15)
        XCTAssertEqual(LongForm.normalized(.max), 15)
        for minutes in LongForm.thresholds {
            var batch = LongForm.Batch(minimumMinutes: minutes)
            let seconds = minutes * 60
            let items = [-1, 0, seconds - 1, seconds, seconds + 1].enumerated().map { video($0.offset, $0.element) }
            XCTAssertEqual(batch.accept(items), Array(items.suffix(2)))
        }
    }

    func testRanksSurviveFilteringAndDuplicateRemovalAcrossPages() {
        let first = video(1, 905)
        let second = video(2, 5800)
        let third = video(3, 1620)
        var batch = LongForm.Batch(minimumMinutes: 15)
        XCTAssertEqual(batch.accept([video(0, 20), first, first, second]), [first, second])
        XCTAssertEqual(batch.nextPage, 2)
        XCTAssertEqual(batch.accept([second, third]), [third])
        XCTAssertEqual(batch.nextPage, 3)
        XCTAssertEqual(batch.accept([]), [])
        XCTAssertFalse(batch.hasMore)
        XCTAssertNil(batch.nextPage)
    }

    func testSparsePagesHaveFiniteBudgetAndNeverFillWithShortVideos() {
        var batch = LongForm.Batch(minimumMinutes: 60)
        for number in 1...3 {
            XCTAssertEqual(batch.nextPage, number)
            XCTAssertEqual(batch.accept([video(number, 3599)]), [])
        }
        XCTAssertNil(batch.nextPage)
        XCTAssertTrue(batch.hasMore)

        var more = LongForm.Batch(after: batch.page, minimumMinutes: 60)
        XCTAssertEqual(more.nextPage, 4)
        XCTAssertEqual(more.accept([video(10, 899), video(11, 3600)]), [video(11, 3600)])
    }

    func testEnoughVideosStopRequestsWithoutDiscardingPageRemainder() {
        let items = (1...16).map { video($0, 3600) }
        var batch = LongForm.Batch(minimumMinutes: 30)
        XCTAssertEqual(batch.accept(items), items)
        XCTAssertNil(batch.nextPage)
        XCTAssertTrue(batch.hasMore)
        XCTAssertEqual(batch.page, 1)
    }

    func testRetryContinuesFromLastSuccessfulPageWithoutRepeatingRows() {
        var batch = LongForm.Batch(minimumMinutes: 30)
        let retained = batch.accept([video(1, 2200), video(2, 1799)])
        XCTAssertEqual(batch.nextPage, 2)
        // No call to accept() for a failed request.
        var retry = LongForm.Batch(after: batch.page, existing: retained, minimumMinutes: 30)
        XCTAssertEqual(retry.nextPage, 2)
        XCTAssertEqual(retry.accept([video(1, 2200), video(3, 1680), video(4, 1800)]), [video(4, 1800)])
    }

    func testRepeatedPagesEndTheFeed() {
        var batch = LongForm.Batch(minimumMinutes: 15)
        let items = [video(1, 300), video(2, 2800)]
        XCTAssertEqual(batch.accept(items), [video(2, 2800)])
        XCTAssertEqual(batch.accept(items.reversed()), [])
        XCTAssertFalse(batch.hasMore)
        XCTAssertNil(batch.nextPage)
    }

    func testExplicitSearchRetainsShortAndUnknownDurationsAndFetchesOnePage() {
        var batch = LongForm.Batch(minimumMinutes: nil)
        let items = [video(0, 0), video(1, 30), video(2, 7200)]
        XCTAssertEqual(batch.accept(items), items)
        XCTAssertNil(batch.nextPage)
        XCTAssertTrue(batch.hasMore)
        var directLink = LongForm.Batch(minimumMinutes: nil)
        XCTAssertEqual(directLink.accept([items[1]]), [items[1]])
        XCTAssertFalse(directLink.hasMore)
    }
}
