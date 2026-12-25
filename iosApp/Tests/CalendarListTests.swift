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
        let previous = [candidate("cw", .continueWatching), candidate("w", .watchlist)]
        let merged = CalendarStore.candidates(
            [candidate("cw", .continueWatching)], carryingOver: previous, from: [.watchlist]
        )
        XCTAssertEqual(merged.map(\.contentId), ["cw", "w"])
        XCTAssertEqual(merged.map(\.source), [.continueWatching, .watchlist])
    }

    /// A series in a failed source that's also in one that loaded keeps the
    /// more personal source, and only the failed source's series come over.
    func testCarriedOverSeriesKeepsTheMorePersonalSource() {
        let previous = [candidate("a", .continueWatching), candidate("gone", .watchlist)]
        let merged = CalendarStore.candidates([candidate("a", .watchlist)], carryingOver: previous, from: [.continueWatching])
        XCTAssertEqual(merged.map(\.contentId), ["a"])
        XCTAssertEqual(merged.first?.source, .continueWatching)
    }

    /// A series shown from Continue Watching last time that's also on the
    /// Watchlist stays when the Watchlist fails, even after it leaves
    /// Continue Watching.
    func testFailedSourceKeepsSeriesShownFromAnotherList() {
        let previous = [CalendarStore.Candidate(contentId: "a", sources: [.continueWatching, .watchlist])]
        let merged = CalendarStore.candidates([], carryingOver: previous, from: [.watchlist])
        XCTAssertEqual(merged.map(\.contentId), ["a"])
        XCTAssertEqual(merged.first?.source, .watchlist)
    }

    /// Files saved by earlier builds also list history, which Upcoming no
    /// longer reads. They still load, without it, so a series that was only
    /// in history has no source left and isn't shown.
    func testSavedHistorySourceIsDropped() throws {
        let json = Data(#"[{"contentId":"both","sources":[1,2]},{"contentId":"history","sources":[2]}]"#.utf8)
        let decoded = try JSONDecoder().decode([CalendarStore.Candidate].self, from: json)
        XCTAssertEqual(decoded.map(\.contentId), ["both", "history"])
        XCTAssertEqual(decoded[0].sources, [.watchlist])
        XCTAssertTrue(decoded[1].sources.isEmpty)
    }

    /// History never makes a series a candidate, so an old candidate with no
    /// source isn't carried over when the Watchlist fails.
    func testCandidateWithNoSourceIsNotCarriedOver() {
        let previous = [CalendarStore.Candidate(contentId: "history", sources: [])]
        let merged = CalendarStore.candidates([], carryingOver: previous, from: [.watchlist])
        XCTAssertTrue(merged.isEmpty)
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
        let candidates = [candidate("fresh", .continueWatching), candidate("due", .continueWatching), candidate("new", .watchlist)]

        let due = CalendarStore.seriesToLookUp(candidates, saved: series, now: now, force: false)
        XCTAssertEqual(due.map(\.contentId), ["due", "new"])
        let forced = CalendarStore.seriesToLookUp(candidates, saved: series, now: now, force: true)
        XCTAssertEqual(forced.map(\.contentId), ["fresh", "due", "new"])
    }

    /// A series still shows from what's saved while it's looked up again.
    func testDueSeriesStillShows() {
        let series = ["a": saved("a", days: [3], refreshAfter: .distantPast)]
        let list = CalendarStore.upcoming(for: [candidate("a", .watchlist)], saved: series, window: window)
        XCTAssertEqual(list.count, 1)
    }

    /// A series that leaves Continue Watching but stays on the Watchlist
    /// shows as Watchlist.
    func testSourceFollowsTheCurrentList() {
        let series = ["a": saved("a", days: [1])]
        let before = CalendarStore.upcoming(
            for: [CalendarStore.Candidate(contentId: "a", sources: [.continueWatching, .watchlist])],
            saved: series, window: window
        )
        XCTAssertEqual(before.first?.source, .continueWatching)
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
            for: [candidate("tv-library", .continueWatching), candidate("movies-library", .watchlist)],
            saved: series, window: window
        )
        XCTAssertEqual(list.map(\.seriesContentId), ["tv-library"])
        XCTAssertEqual(list.first?.source, .continueWatching)
    }

    // MARK: Caught-up shows

    func testCaughtUpShowsAreTheSeriesWatchedRecentlyNewestFirstOnce() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let day: TimeInterval = 24 * 60 * 60
        let watches = [
            CalendarStore.RecentWatch(seriesId: "old", watchedAt: now - 61 * day),
            CalendarStore.RecentWatch(seriesId: "a", watchedAt: now - 2 * day),
            CalendarStore.RecentWatch(seriesId: "b", watchedAt: now - 1 * day),
            CalendarStore.RecentWatch(seriesId: "a", watchedAt: now - 10 * day),
            CalendarStore.RecentWatch(seriesId: "edge", watchedAt: now - 60 * day),
        ]
        XCTAssertEqual(CalendarStore.caughtUpSeries(watches, now: now), ["b", "a", "edge"],
                       "Watched in the last 60 days, newest first, each series once; older shows stay out")
    }

    func testCaughtUpShowsReadEmbyAndJellyfinPlayedEpisodes() throws {
        let json = """
        {"Items": [
          {"Id": "e1", "SeriesId": "show-1", "UserData": {"LastPlayedDate": "2026-12-10T08:30:00.1234567Z"}},
          {"Id": "e2", "SeriesId": "show-2", "UserData": {"LastPlayedDate": "2026-12-09T08:30:00Z"}},
          {"Id": "m1", "UserData": {"LastPlayedDate": "2026-12-08T08:30:00Z"}},
          {"Id": "e3", "SeriesId": "show-3", "UserData": {}}
        ]}
        """
        let watches = CalendarStore.nativeRecentWatches(Data(json.utf8))
        XCTAssertEqual(watches.map(\.seriesId), ["show-1", "show-2"], "A movie or an unplayed row is skipped")
        XCTAssertEqual(watches.first?.watchedAt, CalendarStore.serverDate("2026-12-10T08:30:00.123Z"),
                       "Jellyfin's seven fractional digits still parse")
    }

    /// Emby leaves `LastPlayedDate` out of a list that doesn't name it, and
    /// every row without one is skipped.
    func testEmbyWatchHistoryAsksForThePlayedDate() {
        let emby = CalendarStore.nativeHistoryQuery(.emby, page: 0)
        XCTAssertEqual(emby["Fields"], "UserDataLastPlayedDate")
        XCTAssertEqual(emby["StartIndex"], "0")
        XCTAssertEqual(CalendarStore.nativeHistoryQuery(.emby, page: 2)["StartIndex"], "400")
        let jellyfin = CalendarStore.nativeHistoryQuery(.jellyfin, page: 0)
        XCTAssertNil(jellyfin["Fields"], "Jellyfin sends the date unasked")
        XCTAssertEqual(emby.filter { $0.key != "Fields" }, jellyfin)
    }

    func testCaughtUpShowsReadSiloHistoryCards() {
        let json = """
        {"items": [
          {"content_id": "series:the-bear", "type": "series", "watch": {"watched_at": "2026-12-11T20:00:00.000Z"}},
          {"content_id": "movie:heat-1995", "type": "movie", "watch": {"watched_at": "2026-12-11T19:00:00.000Z"}},
          {"content_id": "series:severance", "type": "series", "watch": {}}
        ], "page": {"next_cursor": null}}
        """
        let watches = CalendarStore.siloRecentWatches(Data(json.utf8))
        XCTAssertEqual(watches.map(\.seriesId), ["series:the-bear"])
    }

    func testSiloShowMarkedUnwatchedIsNotCaughtUp() {
        // Silo keeps a play in history after the episode is marked
        // unwatched, so the card's own state decides.
        let json = """
        {"items": [
          {"content_id": "series:unwatched", "type": "series", "watch": {"watched_at": "2026-12-11T20:00:00.000Z"},
           "user_state": {"played": false, "watched_count": 0, "unplayed_count": 8}},
          {"content_id": "series:partway", "type": "series", "watch": {"watched_at": "2026-12-11T19:00:00.000Z"},
           "user_state": {"played": false, "watched_count": 3, "unplayed_count": 5}},
          {"content_id": "series:finished", "type": "series", "watch": {"watched_at": "2026-12-11T18:00:00.000Z"},
           "user_state": {"played": true}},
          {"content_id": "series:no-counts", "type": "series", "watch": {"watched_at": "2026-12-11T17:00:00.000Z"},
           "user_state": {"played": false}}
        ], "page": {"next_cursor": null}}
        """
        let watches = CalendarStore.siloRecentWatches(Data(json.utf8))
        XCTAssertEqual(watches.map(\.seriesId), ["series:unwatched", "series:partway", "series:finished", "series:no-counts"],
                       "Every watch is read; the card's state decides what counts")
        let now = CalendarStore.serverDate("2026-12-12T00:00:00Z")!
        XCTAssertEqual(CalendarStore.caughtUpSeries(watches, now: now), ["series:partway", "series:finished", "series:no-counts"],
                       "A show with nothing still watched isn't caught up; one without counts is kept")
    }

    func testCaughtUpShowsKeepTheirShareOfContinueWatching() {
        let watching = (1...60).map { "next-up-\($0)" }
        let shared = CalendarStore.watchingShare(watching: watching, caughtUp: ["next-up-2", "caught-1", "caught-2"])
        XCTAssertEqual(shared.caughtUp, ["caught-1", "caught-2"], "Already in Next Up counts once, as Continue Watching")
        XCTAssertEqual(shared.watching.count + shared.caughtUp.count, CalendarStore.maxWatchingSeries)
        XCTAssertEqual(shared.watching.first, "next-up-1")

        let many = (1...30).map { "caught-\($0)" }
        let busy = CalendarStore.watchingShare(watching: watching, caughtUp: many)
        XCTAssertEqual(busy.caughtUp.count, CalendarStore.caughtUpShare, "A long Next Up still leaves caught-up shows their share")
        XCTAssertEqual(busy.watching.count, CalendarStore.maxWatchingSeries - CalendarStore.caughtUpShare)

        let quiet = CalendarStore.watchingShare(watching: ["a"], caughtUp: many)
        XCTAssertEqual(quiet.caughtUp.count, many.count, "With room to spare, every caught-up show fits")
    }

    func testCarriedOverShowsNeverPushTheWatchlistOut() {
        typealias C = CalendarStore.Candidate
        let current = (1...40).map { C(contentId: "now-\($0)", source: .continueWatching) }
            + (1...30).map { C(contentId: "list-\($0)", source: .watchlist) }
        let previous = (1...25).map { C(contentId: "caught-\($0)", source: .caughtUp) }
        let merged = CalendarStore.candidates(current, carryingOver: previous, from: [.caughtUp])
        let watching = merged.filter { $0.source != .watchlist }
        XCTAssertEqual(watching.count, CalendarStore.maxWatchingSeries)
        XCTAssertEqual(merged.filter { $0.source == .watchlist }.count, CalendarStore.maxSeries - CalendarStore.maxWatchingSeries)
        XCTAssertEqual(UpcomingEpisode.Source.caughtUp.label, UpcomingEpisode.Source.continueWatching.label)
    }
}
