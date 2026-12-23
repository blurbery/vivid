import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Episodes still to air: which of Silo's rows count, and that they reach
/// the cards without ever joining the page's own episode lists.
@MainActor
final class UpcomingEpisodesTests: XCTestCase {
    func testOnlyEpisodesAiringTodayOrLaterCountByTheViewersOwnDay() {
        var sydney = Calendar(identifier: .gregorian)
        sydney.timeZone = TimeZone(identifier: "Australia/Sydney")!
        // 24 December, 07:00 in Sydney and still the 23rd in GMT.
        let now = ISO8601DateFormatter().date(from: "2026-12-23T20:00:00Z")!
        let rows = [
            episode(1, airs: "2026-12-23"), episode(2, airs: "2026-12-24"), episode(3, airs: "2027-01-05"),
            episode(4, airs: nil), episode(5, airs: "soon"),
        ]
        let upcoming = UpcomingEpisodes.upcoming(in: rows, now: now, calendar: sydney)
        XCTAssertEqual(upcoming.map(\.episodeNumber), [2, 3])
        XCTAssertTrue(upcoming.allSatisfy(\.isUpcoming))

        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = sydney.timeZone
        XCTAssertEqual(UpcomingEpisodes.upcoming(in: rows, now: now, calendar: buddhist), upcoming)
    }

    func testTheLibrarysOwnEpisodeReplacesTheUpcomingOne() {
        let page = [episode(1, airs: "2026-12-01"), episode(2, airs: "2026-12-24", id: "arrived")]
        var second = episode(2, airs: "2026-12-24")
        var third = episode(3, airs: "2027-01-05")
        second.isUpcoming = true
        third.isUpcoming = true
        let joined = UpcomingEpisodes.joined(page, with: [third, second])
        XCTAssertEqual(joined.map(\.contentId), ["e1", "arrived", "e3"])
        XCTAssertEqual(joined.map(\.isUpcoming), [false, false, true])
        // A season that hasn't loaded gets no page from its upcoming list.
        XCTAssertNil(UpcomingEpisodes.joined([1: page], with: [2: [third]])[2])
    }

    func testACaughtUpViewerSeesTheNextUpcomingEpisodeAndNotTheOnesAfter() {
        var watched = episode(1, airs: "2026-12-01")
        watched.userData = try? JSONDecoder().decode(LeafItemUserData.self, from: Data(#"{"played":true}"#.utf8))
        var second = episode(2, airs: "2027-01-05")
        var third = episode(3, airs: "2027-01-12")
        second.isUpcoming = true
        third.isUpcoming = true
        let upcoming = [1: [second, third]]
        let position = EpisodeSpoilerPolicy.currentPosition(seasons: [], pages: [1: [watched]], upcoming: upcoming)
        let shown = EpisodeSpoilerPolicy.cover(UpcomingEpisodes.joined([watched], with: upcoming[1]), after: position)
        XCTAssertEqual(shown.map(\.hidesSpoilers), [false, false, true])
        XCTAssertEqual(shown.map(\.isUpcoming), [false, true, true])
    }

    func testAPageKeepsUpcomingEpisodesOutOfItsOwnLists() async throws {
        var requests = DetailTestServer().requests
        requests.unavailableEpisodes = { seasonId in
            seasonId == "season-1" ? [Self.row(7, airs: "2999-01-05"), Self.row(3, airs: "2020-01-01")] : []
        }
        let model = ItemDetailViewModel(requests: requests)
        let season = try JSONDecoder().decode(
            Season.self, from: Data(#"{"contentId":"season-1","seasonNumber":1,"episodeCount":1}"#.utf8)
        )
        model.selectedSeason = season
        model.episodes = [episode(1, airs: "2020-01-01")]
        model.episodesBySeason = [1: model.episodes]
        await model.loadUpcomingEpisodes()
        XCTAssertEqual(model.upcomingBySeason[1]?.map(\.episodeNumber), [7])
        XCTAssertEqual(model.episodes.map(\.episodeNumber), [1])
        XCTAssertEqual(model.episodesBySeason[1]?.map(\.episodeNumber), [1])

        // Every card has the series' background, not a still of its own.
        let server = DetailTestServer()
        await server.set("detail:upcoming-show", #"{"contentId":"upcoming-show","type":"series","title":"Show","backdropUrl":"https://example.invalid/show.jpg"}"#)
        requests.itemDetail = server.requests.itemDetail
        requests.unavailableEpisodes = { _ in
            var own = Self.row(8, airs: "2999-01-12")
            own.stillUrl = "https://example.invalid/still.jpg"
            return [Self.row(7, airs: "2999-01-05"), own]
        }
        let illustrated = ItemDetailViewModel(requests: requests)
        illustrated.seriesIdInUse = "upcoming-show"
        illustrated.selectedSeason = season
        await illustrated.loadUpcomingEpisodes()
        XCTAssertEqual(illustrated.upcomingBySeason[1]?.map(\.stillUrl),
                       Array(repeating: "https://example.invalid/show.jpg", count: 2))

        requests.unavailableEpisodes = { _ in [] }
        let elsewhere = ItemDetailViewModel(requests: requests)
        elsewhere.selectedSeason = season
        await elsewhere.loadUpcomingEpisodes()
        XCTAssertTrue(elsewhere.upcomingBySeason.isEmpty)
    }

    func testAnEpisodeThatArrivedReplacesItsCardOnASeasonAlreadyLoaded() async throws {
        let server = DetailTestServer()
        var requests = server.requests
        requests.unavailableEpisodes = { _ in [Self.row(3, airs: "2999-01-03")] }
        let model = ItemDetailViewModel(requests: requests)
        model.seriesIdInUse = "arrival-show"
        model.selectedSeason = try JSONDecoder().decode(
            Season.self, from: Data(#"{"contentId":"season-1","seasonNumber":1,"episodeCount":1}"#.utf8)
        )
        model.shownSeasonNumber = 1
        model.episodes = [episode(1, airs: "2020-01-01")]
        model.episodesBySeason = [1: model.episodes]
        model.upcomingBySeason = [1: [Self.upcomingRow(3), Self.upcomingRow(4)]]

        // Episode 4 has left Silo's list and the season can't be read, so
        // its card stays rather than leaving a gap.
        await model.loadUpcomingEpisodes()
        XCTAssertEqual(model.upcomingBySeason[1]?.map(\.episodeNumber), [3, 4])

        await server.set("episodes:arrival-show:1", #"{"episodes":[{"contentId":"e1","seasonNumber":1,"episodeNumber":1},{"contentId":"e4","seasonNumber":1,"episodeNumber":4}]}"#)
        await model.loadUpcomingEpisodes()
        XCTAssertEqual(model.episodes.map(\.episodeNumber), [1, 4])
        XCTAssertEqual(model.shownUpcoming[1]?.map(\.episodeNumber), [3])
    }

    func testASeasonThatFailedToLoadShowsNoUpcomingEpisodes() {
        let model = ItemDetailViewModel(requests: DetailTestServer().requests)
        model.upcomingBySeason = [1: [Self.upcomingRow(3)]]
        XCTAssertTrue(model.shownUpcoming.isEmpty)
        model.episodesBySeason = [1: []]
        XCTAssertEqual(model.shownUpcoming[1]?.count, 1)
    }

    func testAnEpisodeInsideAnotherOnesFileIsNotUpcoming() throws {
        let page = [try HTTPClient.makeJSONDecoder().decode(EpisodeListItem.self, from: Data(
            #"{"content_id":"e2","season_number":1,"episode_number":2,"episode_number_end":3,"spanned_episodes":[{"content_id":"e3","episode_number":3,"title":"Part 3"}]}"#.utf8
        ))]
        let joined = UpcomingEpisodes.joined(page, with: [Self.upcomingRow(3), Self.upcomingRow(4)])
        XCTAssertEqual(joined.map(\.episodeNumber), [2, 4])
    }

    func testAnUpcomingEpisodeNeverCoversOneTheViewerCanWatch() {
        var watched = episode(1, airs: "2026-12-01")
        watched.userData = try? JSONDecoder().decode(LeafItemUserData.self, from: Data(#"{"played":true}"#.utf8))
        let position = EpisodeSpoilerPolicy.currentPosition(
            seasons: [], pages: [1: [watched, episode(3, airs: "2026-12-02")]], upcoming: [1: [Self.upcomingRow(2)]]
        )
        XCTAssertEqual(position, .init(season: 1, episode: 3))
    }

    private nonisolated static func upcomingRow(_ number: Int) -> EpisodeListItem {
        var row = row(number, airs: "2999-01-0\(number)")
        row.isUpcoming = true
        return row
    }

    private func episode(_ number: Int, airs: String?, id: String? = nil) -> EpisodeListItem {
        Self.row(number, airs: airs, id: id)
    }

    private nonisolated static func row(_ number: Int, airs: String?, id: String? = nil) -> EpisodeListItem {
        EpisodeListItem(contentId: id ?? "e\(number)", seasonNumber: 1, episodeNumber: number, title: nil, overview: nil,
                        airDate: airs, runtime: nil, imdbId: nil, tmdbId: nil, tvdbId: nil, stillUrl: nil,
                        stillThumbhash: nil, userData: nil, files: [])
    }
}
