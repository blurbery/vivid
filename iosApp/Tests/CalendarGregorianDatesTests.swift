import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// TMDb's and TVmaze's dates are Gregorian whatever calendar the device is
/// set to.
final class CalendarGregorianDatesTests: XCTestCase {
    private static let identifiers: [Calendar.Identifier] = [.gregorian, .buddhist, .persian, .islamicUmmAlQura]
    /// Clocks in Chile go forward at midnight, so 6 September 2026 there
    /// starts at 1 am.
    private static let zones = ["Australia/Sydney", "America/Santiago"]
    private let now = Date(timeIntervalSince1970: 1_798_113_600) // 24 December 2026, 12:00 UTC

    private func calendars() throws -> [Calendar] {
        try Self.zones.flatMap { zone in
            try Self.identifiers.map { identifier in
                var calendar = Calendar(identifier: identifier)
                calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
                return calendar
            }
        }
    }

    private func instant(_ text: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: text))
    }

    private func saved(_ episodes: [CalendarStore.SavedSeries.Episode]) -> CalendarStore.SavedSeries {
        CalendarStore.SavedSeries(
            show: "tvdb:1", seriesContentId: "a", title: "Show", posterUrl: nil, posterThumbhash: nil,
            episodes: episodes, refreshAfter: .distantFuture
        )
    }

    func testADayRoundTripsInEveryCalendar() throws {
        let starts = [
            "2026-12-25": ["Australia/Sydney": "2026-12-24T13:00:00Z", "America/Santiago": "2026-12-25T03:00:00Z"],
            "2026-09-06": ["Australia/Sydney": "2026-09-05T14:00:00Z", "America/Santiago": "2026-09-06T04:00:00Z"],
        ]
        for calendar in try calendars() {
            for (text, zones) in starts {
                let label = "\(text) \(calendar.identifier) \(calendar.timeZone.identifier)"
                let day = try XCTUnwrap(CalendarStore.localDay(text, calendar: calendar))
                XCTAssertEqual(day, try instant(XCTUnwrap(zones[calendar.timeZone.identifier])), label)
                XCTAssertEqual(CalendarStore.dayString(day, calendar: calendar), text, label)
                // The month grid finds a day's episodes by its start.
                XCTAssertEqual(day, calendar.startOfDay(for: day.addingTimeInterval(12 * 60 * 60)), label)
            }
        }
    }

    func testTrendingAsksForGregorianDates() throws {
        for calendar in try calendars() {
            let label = "\(calendar.identifier) \(calendar.timeZone.identifier)"
            let dates = CalendarStore.trendingDates(now: now, calendar: calendar)
            XCTAssertEqual(dates.from, "2026-12-24", label)
            XCTAssertEqual(dates.to, "2027-02-22", label)
            XCTAssertEqual(dates.popularFrom, "2025-12-24", label)
            XCTAssertEqual(dates.popularTo, "2026-12-23", label)
        }
    }

    func testDayOnlyEpisodeInASeasonWithAnEndDateIsListed() throws {
        for calendar in try calendars() {
            let label = "\(calendar.identifier) \(calendar.timeZone.identifier)"
            let window = CalendarStore.upcomingWindow(now: now, calendar: calendar)
            XCTAssertTrue(CalendarStore.seasonOverlaps(
                premiereDate: "2026-12-01", endDate: "2027-01-20", window: window, calendar: calendar), label)
            XCTAssertFalse(CalendarStore.seasonOverlaps(
                premiereDate: "2025-12-01", endDate: "2026-01-20", window: window, calendar: calendar), label)
            XCTAssertFalse(CalendarStore.seasonOverlaps(
                premiereDate: "2027-12-01", endDate: nil, window: window, calendar: calendar), label)

            let airing = try XCTUnwrap(CalendarStore.airing(
                airdate: "2026-12-25", airtime: "", airstamp: "2026-12-25T12:00:00+00:00", calendar: calendar))
            XCTAssertNil(airing.time, label)
            let series = saved([.init(season: 1, number: 4, name: nil, day: airing.day, airsAt: airing.time)])
            let listed = CalendarStore.upcoming(
                for: [.init(contentId: "a", source: .watchlist)], saved: ["a": series], window: window)
            XCTAssertEqual(listed.map(\.number), [4], label)
        }
    }

    // MARK: Saved by an earlier build

    /// `datesAreGregorian` is nil in a file from an earlier build.
    private func file(datesAreGregorian: Bool?, timedEpisode: Bool = true) throws -> Data {
        let title = TrendingTitle(tmdbId: 1, kind: .movie, title: "Film", overview: nil, posterURL: nil, day: now)
        var saved = CalendarStore.Saved()
        saved.candidates = [.init(contentId: "a", source: .watchlist)]
        saved.series = ["a": self.saved([
            .init(season: 1, number: 1, name: nil, day: now, airsAt: timedEpisode ? now : nil),
            .init(season: 1, number: 2, name: nil, day: now, airsAt: nil),
        ])]
        saved.trendingSeries = [title]
        saved.trendingMovies = [title]
        saved.popularSeries = [title]
        saved.popularMovies = [title]
        saved.trendingSavedAt = now
        saved.filteredTrendingSavedAt = now
        saved.upcomingLoadedAt = now
        saved.datesAreGregorian = datesAreGregorian
        return try JSONEncoder().encode(saved)
    }

    func testEarlierFileKeepsOnlyTimedEpisodesOnAnotherCalendar() throws {
        for identifier in Self.identifiers where identifier != .gregorian {
            let saved = CalendarStore.decodeSaved(try file(datesAreGregorian: nil), calendar: Calendar(identifier: identifier))
            let series = try XCTUnwrap(saved.series["a"])
            XCTAssertEqual(series.episodes.map(\.number), [1])
            XCTAssertEqual(CalendarStore.seriesToLookUp(saved.candidates, saved: saved.series, now: now, force: false).count, 1)
            XCTAssertTrue(saved.trendingSeries.isEmpty)
            XCTAssertTrue(saved.trendingMovies.isEmpty)
            XCTAssertNil(saved.popularSeries)
            XCTAssertNil(saved.popularMovies)
            XCTAssertNil(saved.trendingSavedAt)
            XCTAssertNil(saved.filteredTrendingSavedAt)
            XCTAssertEqual(saved.upcomingLoadedAt, now)
            XCTAssertEqual(saved.datesAreGregorian, true, "Only dropped once")
            let emptied = CalendarStore.decodeSaved(
                try file(datesAreGregorian: nil, timedEpisode: false), calendar: Calendar(identifier: identifier))
            XCTAssertNil(emptied.upcomingLoadedAt, "the widget doesn't take the emptied list as nothing coming")
        }
    }

    func testRightDatesAreKept() throws {
        let kept = [
            CalendarStore.decodeSaved(try file(datesAreGregorian: nil), calendar: Calendar(identifier: .gregorian)),
            CalendarStore.decodeSaved(try file(datesAreGregorian: true), calendar: Calendar(identifier: .buddhist)),
        ]
        for saved in kept {
            XCTAssertEqual(saved.series["a"]?.episodes.map(\.number), [1, 2])
            XCTAssertEqual(saved.series["a"]?.refreshAfter, .distantFuture)
            XCTAssertEqual(saved.trendingMovies.count, 1)
            XCTAssertEqual(saved.popularSeries?.count, 1)
            XCTAssertEqual(saved.trendingSavedAt, now)
            // So the device moving to another calendar later keeps it too.
            XCTAssertEqual(saved.datesAreGregorian, true)
        }
        XCTAssertEqual(CalendarStore.Saved().datesAreGregorian, true)
    }
}
