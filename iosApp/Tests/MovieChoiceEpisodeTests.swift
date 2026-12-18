import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

final class MovieChoiceEpisodeTests: XCTestCase {
    private func row(_ number: Int, season: Int = 1, played: Bool = false,
                     started: Bool = false) throws -> EpisodeListItem {
        let data = try JSONSerialization.data(withJSONObject: [
            "contentId": "episode-\(number)", "seasonNumber": season, "episodeNumber": number,
            "userData": ["played": played, "isInProgress": started],
        ])
        return try JSONDecoder().decode(EpisodeListItem.self, from: data)
    }

    @MainActor
    func testSpecialsAndStaleResumePositionsDoNotBlockProgress() throws {
        let special = try row(0)
        let finished = try row(1, played: true, started: true)
        XCTAssertFalse(MovieChoiceEpisode.isComplete([special], season: 1))
        XCTAssertTrue(MovieChoiceEpisode.isComplete([special, finished], season: 1))
        let third = try row(3, played: true)
        XCTAssertFalse(MovieChoiceEpisode.isComplete([finished, third], season: 1))
        let rows = [special, finished, try row(2)]
        XCTAssertFalse(MovieChoiceEpisode.isComplete(rows, season: 1))
        XCTAssertEqual(MovieChoiceEpisode.candidate(in: rows, season: 1)?.episodeNumber, 2)
    }

    @MainActor
    func testResumeThenFirstUnplayedInSeasonOrder() throws {
        let episodes = try [row(3, started: true), row(1), row(2)]
        XCTAssertEqual(MovieChoiceEpisode.candidate(in: episodes, season: 1)?.episodeNumber, 3)
        let regular = try [row(3), row(1, played: true), row(2), row(1, season: 0, started: true)]
        XCTAssertEqual(MovieChoiceEpisode.candidate(in: regular, season: 1)?.episodeNumber, 2)
    }

    @MainActor
    func testEarlierSeasonGaps() {
        XCTAssertTrue(MovieChoiceEpisode.hasEarlierSeasons(before: 1, completed: []))
        XCTAssertTrue(MovieChoiceEpisode.hasEarlierSeasons(before: 3, completed: [1, 2, 4]))
        XCTAssertFalse(MovieChoiceEpisode.hasEarlierSeasons(before: 3, completed: [0, 2, 4]))
    }

    @MainActor
    func testDoesNotRestartSkipGapsOrSelectSpecials() throws {
        XCTAssertNil(MovieChoiceEpisode.candidate(in: [try row(2, played: true), try row(3)], season: 1))
        XCTAssertNil(MovieChoiceEpisode.candidate(in: [try row(1, played: true)], season: 1))
        XCTAssertNil(MovieChoiceEpisode.candidate(in: [try row(1, played: true), try row(3)], season: 1))
        XCTAssertNil(MovieChoiceEpisode.candidate(in: [try row(1, season: 0)], season: 0))
        XCTAssertNil(MovieChoiceEpisode.candidate(in: [try row(1, season: 2)], season: 1))
    }
}
