import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Which seasons' synopses Hide Episode Spoilers holds back on Apple TV's
/// series page: the numbered ones the viewer hasn't reached.
final class LaterSeasonSpoilerTests: XCTestCase {
    private static let watchedAll = #"{"played":true,"watchedCount":2,"unplayedCount":0}"#
    private static let watchedNone = #"{"played":false,"watchedCount":0,"unplayedCount":2}"#
    /// An empty season as Jellyfin reports it: played, with zero counts.
    private static let empty = #"{"played":true,"watchedCount":0,"unplayedCount":0}"#

    private func season(_ number: Int, episodes: Int = 2, userData: String? = nil, isSpecials: Bool = false) throws -> Season {
        var json = #"{"contentId":"season-\#(number)","seasonNumber":\#(number),"episodeCount":\#(episodes),"isSpecials":\#(isSpecials)"#
        if let userData { json += #","userData":\#(userData)"# }
        return try JSONDecoder().decode(Season.self, from: Data((json + "}").utf8))
    }

    private func episode(
        _ season: Int, _ number: Int, played: Bool = false, inProgress: Bool = false, upcoming: Bool = false
    ) throws -> EpisodeListItem {
        let json = """
        {"contentId":"s\(season)e\(number)","seasonNumber":\(season),"episodeNumber":\(number),
         "userData":{"played":\(played),"isInProgress":\(inProgress)}}
        """
        var episode = try JSONDecoder().decode(EpisodeListItem.self, from: Data(json.utf8))
        episode.isUpcoming = upcoming
        return episode
    }

    private func watched(_ season: Int) throws -> [EpisodeListItem] {
        [try episode(season, 1, played: true), try episode(season, 2, played: true)]
    }

    private func held(
        _ seasons: [Season], pages: [Int: [EpisodeListItem]] = [:], upcoming: [Int: [EpisodeListItem]] = [:]
    ) -> Set<String> {
        EpisodeSpoilerPolicy.futureSeasonIDs(seasons: seasons, pages: pages, upcoming: upcoming)
    }

    // MARK: - Caught up

    func testACaughtUpViewerDoesNotSeeLaterEmptySeasons() throws {
        let seasons = [
            try season(1, userData: Self.watchedAll), try season(2, userData: Self.watchedAll),
            try season(3, episodes: 0, userData: Self.empty), try season(4, episodes: 0, userData: Self.empty),
        ]
        XCTAssertEqual(held(seasons), ["season-3", "season-4"], "Before any page loads")
        XCTAssertEqual(held(seasons, pages: [1: try watched(1), 2: try watched(2), 3: [], 4: []]), ["season-3", "season-4"])
    }

    func testAnEmptySeasonWithoutCountsIsHeldBackBeforeAndAfterItsPageLoads() throws {
        // Emby leaves the counts out when nothing in a season is watched.
        for played in [true, false] {
            let seasons = [
                try season(1, userData: Self.watchedAll),
                try season(2, episodes: 0, userData: #"{"played":\#(played)}"#),
                try season(3, episodes: 0, userData: #"{"played":\#(played)}"#),
            ]
            XCTAssertEqual(held(seasons), ["season-2", "season-3"], "played \(played)")
            XCTAssertEqual(held(seasons, pages: [1: try watched(1)]), ["season-2", "season-3"], "played \(played)")
            XCTAssertEqual(held(seasons, pages: [1: try watched(1), 2: []]), ["season-2", "season-3"], "played \(played)")
            XCTAssertEqual(held(seasons, pages: [1: try watched(1), 2: [], 3: []]), ["season-2", "season-3"], "played \(played)")
        }
    }

    func testAnUnwatchedSeasonWithoutCountsShowsOnceItsEpisodesLoad() throws {
        let seasons = [
            try season(1, userData: Self.watchedAll), try season(2, episodes: 0, userData: #"{"played":false}"#),
            try season(3, episodes: 0, userData: #"{"played":false}"#),
        ]
        XCTAssertEqual(held(seasons), ["season-2", "season-3"])
        XCTAssertEqual(held(seasons, pages: [2: [try episode(2, 1), try episode(2, 2)]]), ["season-3"])
    }

    func testTheNextUpcomingEpisodeIsWhereACaughtUpViewerIsUpTo() throws {
        let seasons = [
            try season(1, userData: Self.watchedAll), try season(2, userData: Self.watchedAll),
            try season(3, episodes: 0, userData: Self.empty), try season(4, episodes: 0, userData: Self.empty),
        ]
        let pages = [1: try watched(1), 2: try watched(2), 3: [], 4: []]
        XCTAssertEqual(held(seasons, pages: pages, upcoming: [2: [try episode(2, 3, upcoming: true)]]), ["season-3", "season-4"])
        XCTAssertEqual(held(seasons, pages: pages, upcoming: [3: [try episode(3, 1, upcoming: true)]]), ["season-4"],
                       "The season about to start shows its own, as a new one in the library does")
    }

    // MARK: - Watched seasons

    func testAFinishedSeriesShowsEverySeason() throws {
        let seasons = [try season(1, userData: Self.watchedAll), try season(2, userData: Self.watchedAll)]
        XCTAssertEqual(held(seasons), [])
        XCTAssertEqual(held(seasons, pages: [1: try watched(1), 2: try watched(2)]), [])
    }

    func testAFinishedSeriesWithoutCountsShowsEverySeasonOnceLoaded() throws {
        for userData in [#"{"played":true}"#, nil] {
            let seasons = [
                try season(1, episodes: 0, userData: userData), try season(2, episodes: 0, userData: userData),
                try season(3, episodes: 0, userData: userData),
            ]
            XCTAssertEqual(held(seasons), ["season-2", "season-3"], "Not known to be watched yet")
            XCTAssertEqual(held(seasons, pages: [1: try watched(1), 2: try watched(2)]), ["season-3"])
            XCTAssertEqual(held(seasons, pages: [1: try watched(1), 2: try watched(2), 3: try watched(3)]), [])
        }
    }

    func testARewatchHoldsBackEveryLaterSeason() throws {
        let rewatching = [1: [try episode(1, 1, inProgress: true), try episode(1, 2, played: true)]]
        for second in [Self.watchedAll, #"{"played":false,"watchedCount":1,"unplayedCount":1}"#] {
            let seasons = [try season(1), try season(2, userData: second), try season(3, userData: Self.watchedNone)]
            XCTAssertEqual(held(seasons, pages: rewatching), ["season-2", "season-3"])
        }
    }

    func testAnUpcomingEpisodeInAnEarlierSeasonHidesNothingWatched() throws {
        let seasons = [
            try season(1, userData: Self.watchedAll), try season(2, episodes: 0, userData: Self.empty),
            try season(3, userData: Self.watchedAll),
        ]
        XCTAssertEqual(held(seasons, pages: [1: try watched(1), 2: [], 3: try watched(3)],
                            upcoming: [1: [try episode(1, 3, upcoming: true)]]), [])
    }

    func testAnEmptySeasonBetweenWatchedOnesStays() throws {
        let seasons = [
            try season(1, userData: Self.watchedAll), try season(2, episodes: 0, userData: Self.empty),
            try season(3, userData: Self.watchedAll),
        ]
        XCTAssertEqual(held(seasons), [])
    }

    // MARK: - Not finished, not started and specials

    func testLaterSeasonsAreHeldBackPartWayThrough() throws {
        let seasons = [
            try season(1, userData: Self.watchedAll), try season(2, userData: Self.watchedNone), try season(3, userData: Self.watchedNone),
        ]
        XCTAssertEqual(held(seasons), ["season-3"])
    }

    func testAnUnstartedSeriesShowsOnlyItsFirstSeason() throws {
        let seasons = [
            try season(0, userData: Self.watchedNone), try season(1, userData: Self.watchedNone), try season(2, userData: Self.watchedNone),
        ]
        XCTAssertEqual(held(seasons), ["season-2"])
        XCTAssertEqual(held(seasons, pages: [1: [try episode(1, 1), try episode(1, 2)]]), ["season-2"])
    }

    func testSpecialsAreNeverHeldBack() throws {
        let seasons = [
            try season(0, userData: Self.watchedNone), try season(1, userData: Self.watchedAll),
            try season(99, userData: Self.watchedNone, isSpecials: true),
        ]
        XCTAssertEqual(held(seasons, pages: [0: [try episode(0, 1)], 1: try watched(1)]), [])
    }
}
