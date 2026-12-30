import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The Calendar's daily look at shows finished long ago.
final class CalendarFinishedShowsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    func testFinishedShowsAreCheckedAFewADayLongestWaitFirst() {
        let finished = (0..<25).map { "s\($0)" }
        let first = CalendarStore.finishedToCheck(finished, checked: [:], following: ["s0"])
        XCTAssertEqual(first, (1...10).map { "s\($0)" })
        var checked = Dictionary(uniqueKeysWithValues: first.map { ($0, now) })
        let second = CalendarStore.finishedToCheck(finished, checked: checked, following: ["s0"])
        XCTAssertEqual(second, (11...20).map { "s\($0)" })
        for id in second { checked[id] = now.addingTimeInterval(86_400) }
        let third = CalendarStore.finishedToCheck(finished, checked: checked, following: ["s0"])
        XCTAssertEqual(third, (21...24).map { "s\($0)" } + (1...6).map { "s\($0)" })

        XCTAssertTrue(CalendarStore.finishedCheckIsDue(last: nil, now: now))
        XCTAssertFalse(CalendarStore.finishedCheckIsDue(last: daysAgo(0.9), now: now))
        XCTAssertTrue(CalendarStore.finishedCheckIsDue(last: daysAgo(1), now: now))
        XCTAssertTrue(CalendarStore.finishedCheckIsDue(last: daysAgo(-3), now: now), "a clock set back never stops it")
        let failed = CalendarStore.finishedRetryDate(after: now)
        XCTAssertFalse(CalendarStore.finishedCheckIsDue(last: failed, now: now.addingTimeInterval(3_000)))
        XCTAssertTrue(CalendarStore.finishedCheckIsDue(last: failed, now: now.addingTimeInterval(3_600)))
    }

    func testOnlyAFinishedShowWithADateJoinsTheList() {
        let window = CalendarStore.upcomingWindow()
        func series(_ id: String, day: Date?) -> CalendarStore.SavedSeries {
            CalendarStore.SavedSeries(
                show: id, seriesContentId: id, title: id, posterUrl: nil, posterThumbhash: nil,
                episodes: day.map { [.init(season: 2, number: 1, name: nil, day: $0, airsAt: nil)] } ?? [], refreshAfter: .distantFuture
            )
        }
        let saved = ["back": series("back", day: window.start.addingTimeInterval(86_400)), "quiet": series("quiet", day: nil)]
        let following = [CalendarStore.Candidate(contentId: "now", source: .continueWatching),
                         CalendarStore.Candidate(contentId: "listed", source: .watchlist)]
        let finished = ["back": now, "quiet": now, "never-read": now]
        let list = CalendarStore.adding(finished: finished, saved: saved, window: window, to: following)
        XCTAssertEqual(list.map(\.contentId), ["now", "back", "listed"])
        XCTAssertEqual(CalendarStore.adding(finished: nil, saved: saved, window: window, to: following), following)
        XCTAssertEqual(CalendarStore.upcoming(for: list, saved: saved, window: window).map(\.seriesContentId), ["back"])
    }

    func testAFullListStillMakesRoomForAShowComingBack() {
        let window = CalendarStore.upcomingWindow()
        let full = (0..<40).map { CalendarStore.Candidate(contentId: "w\($0)", source: .continueWatching) }
            + (0..<20).map { CalendarStore.Candidate(contentId: "l\($0)", source: .watchlist) }
        let back = CalendarStore.SavedSeries(
            show: "back", seriesContentId: "back", title: "Back", posterUrl: nil, posterThumbhash: nil,
            episodes: [.init(season: 2, number: 1, name: nil, day: window.start, airsAt: nil)], refreshAfter: .distantFuture
        )
        let list = CalendarStore.adding(finished: ["back": now], saved: ["back": back], window: window, to: full)
        XCTAssertEqual(list.count, 61)
        XCTAssertEqual(list[40].contentId, "back")
    }

    func testAFileFromBeforeTheCheckStillReads() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(CalendarStore.Saved())) as? [String: Any])
        object["finished"] = nil
        object["finishedCheckedAt"] = nil
        object["upcomingLoadedAt"] = 1
        let saved = CalendarStore.decodeSaved(try JSONSerialization.data(withJSONObject: object))
        XCTAssertNotNil(saved.upcomingLoadedAt)
        XCTAssertNil(saved.finished)
    }
}
