import XCTest
@testable import Vivid

/// Upcoming is rebuilt on every visit from the profile's series as they are
/// now and the air dates saved for them, so Watchlist changes show at once.
final class CalendarListTests: XCTestCase {
    private let calendar = Calendar.current
    private var today: Date { calendar.startOfDay(for: Date()) }
    private var window: DateInterval {
        DateInterval(start: today, end: day(CalendarStore.upcomingDays))
    }

    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: today)!
    }

    private func saved(
        _ contentId: String, show: String? = nil, days: [Int], refreshAfter: Date = .distantFuture
    ) -> CalendarStore.SavedSeries {
        CalendarStore.SavedSeries(
            show: show ?? "tvdb:\(contentId)", seriesContentId: contentId, title: contentId,
            posterUrl: nil, posterThumbhash: nil,
            episodes: days.enumerated().map {
                .init(season: 1, number: $0.offset + 1, name: nil, day: day($0.element), airsAt: nil)
            },
            refreshAfter: refreshAfter
        )
    }

    private func candidate(_ contentId: String, _ source: UpcomingEpisode.Source) -> CalendarStore.Candidate {
        CalendarStore.Candidate(contentId: contentId, source: source)
    }

    func testSeriesTakenOffTheWatchlistDropsOutAtOnce() {
        let series = ["a": saved("a", days: [1]), "b": saved("b", days: [2])]
        let before = CalendarStore.upcoming(
            for: [candidate("a", .watchlist), candidate("b", .watchlist)], saved: series, window: window
        )
        XCTAssertEqual(Set(before.map(\.seriesContentId)), ["a", "b"])

        let after = CalendarStore.upcoming(for: [candidate("b", .watchlist)], saved: series, window: window)
        XCTAssertEqual(after.map(\.seriesContentId), ["b"])
    }

    /// With every source read, the list is the profile's as it is now.
    func testSeriesTakenOffTheWatchlistIsNotCarriedOverWhenEverySourceLoaded() {
        let previous = [candidate("a", .watchlist), candidate("b", .watchlist)]
        let merged = CalendarStore.candidates([candidate("b", .watchlist)], carryingOver: previous, from: [])
        XCTAssertEqual(merged.map(\.contentId), ["b"])
    }

    /// A Watchlist read that fails keeps the Watchlist's series from the
    /// last list rather than dropping them.
    func testFailedSourceKeepsItsSeriesFromTheLastList() {
        let previous = [candidate("cw", .continueWatching), candidate("w", .watchlist), candidate("h", .history)]
        let merged = CalendarStore.candidates(
            [candidate("cw", .continueWatching), candidate("h", .history)], carryingOver: previous, from: [.watchlist]
        )
        XCTAssertEqual(merged.map(\.contentId), ["cw", "w", "h"])
        XCTAssertEqual(merged.map(\.source), [.continueWatching, .watchlist, .history])
    }

    /// A series in a failed source that's also in one that loaded keeps the
    /// more personal source, and only the failed source's series come over.
    func testCarriedOverSeriesKeepsTheMorePersonalSource() {
        let previous = [candidate("a", .watchlist), candidate("gone", .history)]
        let merged = CalendarStore.candidates([candidate("a", .history)], carryingOver: previous, from: [.watchlist])
        XCTAssertEqual(merged.map(\.contentId), ["a"])
        XCTAssertEqual(merged.first?.source, .watchlist)
    }

    /// A series shown from Continue Watching last time that's also in
    /// history stays when history fails, even after it leaves Continue
    /// Watching.
    func testFailedSourceKeepsSeriesShownFromAnotherList() {
        let previous = [CalendarStore.Candidate(contentId: "a", sources: [.continueWatching, .history])]
        let merged = CalendarStore.candidates([], carryingOver: previous, from: [.history])
        XCTAssertEqual(merged.map(\.contentId), ["a"])
        XCTAssertEqual(merged.first?.source, .history)
    }

    private func entry(_ id: String, series: String, added: String?) -> CalendarStore.WatchingEntry {
        CalendarStore.WatchingEntry(contentId: id, type: "episode", seriesId: series, addedAt: added)
    }

    /// On Emby and Jellyfin, a finished show whose new season just arrived
    /// comes before shows waiting on an old episode, however far down Next
    /// Up the server lists it. Shows in progress come first, each once.
    func testNewSeasonComesFirstInNextUp() {
        let resume = [entry("e1", series: "watching", added: "2026-01-01T00:00:00.0000000Z")]
        let nextUp = [
            entry("e2", series: "old", added: "2024-03-01T00:00:00.0000000Z"),
            entry("e3", series: "unknown", added: nil),
            entry("e4", series: "watching", added: "2026-12-01T00:00:00.0000000Z"),
            entry("e5", series: "new-season", added: "2026-12-08T00:00:00.0000000Z"),
        ]
        XCTAssertEqual(
            CalendarStore.watchingSeries(resume: resume, nextUp: nextUp),
            ["watching", "new-season", "old", "unknown"]
        )
    }

    /// Added dates are compared as times: Jellyfin trims trailing zeros
    /// from the fraction, and Emby writes seven digits, so the text alone
    /// doesn't sort. Equal times keep the server's order.
    func testNextUpComparesAddedTimesNotText() {
        let nextUp = [
            entry("e1", series: "tenth", added: "2026-12-08T00:00:00.1Z"),
            entry("e2", series: "later", added: "2026-12-08T00:00:00.12Z"),
            entry("e3", series: "whole", added: "2026-12-08T00:00:01Z"),
            entry("e4", series: "seven-digits", added: "2026-12-08T00:00:00.5000000Z"),
            entry("e5", series: "same-as-tenth", added: "2026-12-08T00:00:00.100Z"),
        ]
        XCTAssertEqual(
            CalendarStore.watchingSeries(resume: [], nextUp: nextUp),
            ["whole", "seven-digits", "later", "tenth", "same-as-tenth"]
        )
    }

    /// A series listed itself, rather than one of its episodes, counts too,
    /// and an entry with no series is skipped.
    func testNextUpSeriesAndMissingSeriesID() {
        let nextUp = [
            CalendarStore.WatchingEntry(contentId: "show", type: "series", seriesId: nil, addedAt: nil),
            CalendarStore.WatchingEntry(contentId: "movie", type: "movie", seriesId: nil, addedAt: nil),
        ]
        XCTAssertEqual(CalendarStore.watchingSeries(resume: [], nextUp: nextUp), ["show"])
    }

    /// A long Next Up keeps only the newest shows, so the Watchlist still
    /// has places within `maxSeries`.
    func testLongNextUpLeavesRoomForTheWatchlist() {
        let nextUp = (0..<200).map {
            entry("e\($0)", series: "next-\($0)", added: String(format: "2026-01-01T00:00:%02d.0000000Z", $0 % 60))
        }
        let watching = CalendarStore.watchingSeries(resume: [], nextUp: nextUp)
        XCTAssertEqual(watching.count, CalendarStore.maxWatchingSeries)
        XCTAssertEqual(watching.first, "next-59")

        let candidates = watching.map { candidate($0, .continueWatching) }
            + (0..<30).map { candidate("watchlist-\($0)", .watchlist) }
        let merged = CalendarStore.candidates(candidates, carryingOver: [], from: [.watchlist])
        XCTAssertEqual(merged.count, CalendarStore.maxSeries)
        XCTAssertEqual(merged.filter { $0.source == .watchlist }.count, CalendarStore.maxSeries - CalendarStore.maxWatchingSeries)
    }

    func testNewAndDueSeriesAreLookedUpAndOthersAreNot() {
        let now = Date()
        let series = [
            "fresh": saved("fresh", days: [1], refreshAfter: now.addingTimeInterval(60)),
            "due": saved("due", days: [1], refreshAfter: now.addingTimeInterval(-60)),
        ]
        let candidates = [candidate("fresh", .history), candidate("due", .history), candidate("new", .watchlist)]

        let due = CalendarStore.seriesToLookUp(candidates, saved: series, now: now, force: false)
        XCTAssertEqual(due.map(\.contentId), ["due", "new"])
        let forced = CalendarStore.seriesToLookUp(candidates, saved: series, now: now, force: true)
        XCTAssertEqual(forced.map(\.contentId), ["fresh", "due", "new"])
    }

    /// A series still shows from what's saved while it's looked up again.
    func testDueSeriesStillShows() {
        let series = ["a": saved("a", days: [3], refreshAfter: .distantPast)]
        let list = CalendarStore.upcoming(for: [candidate("a", .history)], saved: series, window: window)
        XCTAssertEqual(list.count, 1)
    }

    /// A series added to the Watchlist from history shows as Watchlist.
    func testSourceFollowsTheCurrentList() {
        let series = ["a": saved("a", days: [1])]
        let list = CalendarStore.upcoming(for: [candidate("a", .watchlist)], saved: series, window: window)
        XCTAssertEqual(list.first?.source, .watchlist)
    }

    /// Saved episodes that have aired drop off, and the next ones take
    /// their place up to the cap.
    func testAiredEpisodesDropAndEachSeriesShowsAtMostSix() {
        let series = ["a": saved("a", days: [-2, -1, 0, 1, 2, 3, 4, 5, 6, 7])]
        let list = CalendarStore.upcoming(for: [candidate("a", .continueWatching)], saved: series, window: window)
        XCTAssertEqual(list.count, CalendarStore.maxEpisodesPerSeries)
        XCTAssertEqual(list.first?.day, today)
        XCTAssertEqual(list.last?.day, day(5))
    }

    func testShowInTwoLibrariesIsListedOnceFromTheMostPersonalSource() {
        let series = [
            "movies-library": saved("movies-library", show: "tvdb:1", days: [1]),
            "tv-library": saved("tv-library", show: "tvdb:1", days: [1]),
        ]
        let list = CalendarStore.upcoming(
            for: [candidate("tv-library", .continueWatching), candidate("movies-library", .history)],
            saved: series, window: window
        )
        XCTAssertEqual(list.map(\.seriesContentId), ["tv-library"])
        XCTAssertEqual(list.first?.source, .continueWatching)
    }
}
