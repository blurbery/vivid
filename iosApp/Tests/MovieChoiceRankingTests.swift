import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

final class MovieChoiceRankingTests: XCTestCase {
    private func item(_ id: String, genres: [String] = [], studios: [String] = [],
                      networks: [String] = [], rating: Double? = nil) throws -> BrowseItem {
        var row: [String: Any] = [
            "contentId": id, "type": networks.isEmpty ? "movie" : "series", "title": id,
            "genres": genres, "studios": studios, "networks": networks,
        ]
        row["ratingTmdb"] = rating
        return try JSONDecoder().decode(BrowseItem.self, from: JSONSerialization.data(withJSONObject: row))
    }

    func testActualGenreCombinationOutranksSeparateGenreMatches() throws {
        let interests = try MovieChoice.Interests(
            saved: [item("Orbit", genres: ["Action", "Drama"])],
            favourites: [item("Moon", genres: ["Comedy"])],
            watched: [item("Sun", genres: ["History"])]
        )
        let combined = try item("Arrival", genres: [" drama ", "ACTION"])
        let separate = try item("Heat", genres: ["Drama", "Comedy"])
        let watchedGenre = try item("Earth", genres: ["History"])
        XCTAssertGreaterThan(interests.score(combined), interests.score(separate))
        XCTAssertGreaterThan(interests.score(separate), interests.score(watchedGenre))
        XCTAssertEqual(interests.evidence(for: watchedGenre), .watchedGenre("History"))
        XCTAssertEqual(interests.evidence(for: try item("Star", genres: ["Drama"])), .savedGenre("Drama"))
    }

    func testWatchedSamplePenalisesExactTitleWithoutRowState() throws {
        let watched = try item("Orbit", genres: ["Drama"], rating: 9)
        let new = try item("Sunrise")
        var choice = MovieChoice()
        choice.interests = .init(saved: [watched], watched: [watched])
        XCTAssertEqual(choice.take(from: [watched, new])?.contentId, new.contentId)
        XCTAssertEqual(choice.take(from: [watched])?.contentId, watched.contentId)
    }

    func testOnlyRecognisedBrandAliasesProvideEvidence() throws {
        let interests = try MovieChoice.Interests(
            saved: [item("Orbit", studios: ["Pixar Animation Studios", "Unknown Studio"])],
            watched: [item("Moon", networks: ["HBO Max"])]
        )
        XCTAssertEqual(interests.evidence(for: try item("Sun", studios: ["Pixar"])), .studio("Pixar"))
        XCTAssertEqual(interests.evidence(for: try item("Earth", networks: ["HBO"])), .network("HBO"))
        XCTAssertNil(interests.evidence(for: try item("Star", studios: ["Unknown Studio"])))
    }

    func testAfterSavedPickDiscoveryGetsPriorityOverAnotherSavedTitle() throws {
        let first = try item("Sunrise", genres: ["Drama"])
        let second = try item("Moon", genres: ["Drama"])
        let discovery = try item("Arrival", genres: ["Drama"])
        var choice = MovieChoice()
        choice.interests = .init(saved: [first, second])
        choice.didShow(first)
        XCTAssertEqual(choice.take(from: [second, discovery])?.contentId, discovery.contentId)
    }

    func testListsInspireDiscoveriesEvenOnTheFirstPick() throws {
        let saved = try item("Saved", genres: ["Drama"], rating: 9)
        let favourite = try item("Favourite", genres: ["Drama"], rating: 10)
        let other = try item("Discovery", genres: ["Drama"])
        var choice = MovieChoice()
        choice.interests = .init(saved: [saved], favourites: [favourite])
        XCTAssertEqual(choice.take(from: [saved, favourite, other])?.contentId, other.contentId)
        XCTAssertNotNil(choice.take(from: [saved, favourite]))
    }

    func testMixedPairSurvivesListPreferenceAndRejectedCandidate() throws {
        var choice = MovieChoice()
        choice.didShow(try item("First"))
        let movie = try item("Another")
        let shows = try [item("Orbit", networks: ["HBO"]), item("Moon", networks: ["HBO"])]
        choice.interests = .init(saved: shows)
        let batch = [movie] + shows
        let rejected = try XCTUnwrap(choice.take(from: batch))
        XCTAssertEqual(rejected.type, "series")
        let accepted = try XCTUnwrap(choice.take(from: batch))
        XCTAssertEqual(accepted.type, "series")
        XCTAssertNotEqual(accepted.contentId, rejected.contentId)
        choice.didShow(accepted)
        XCTAssertEqual(choice.take(from: batch)?.contentId, movie.contentId)
    }

    func testColdStartUsesRatingsOnlyWhenAvailableAndValid() throws {
        let interests = MovieChoice.Interests()
        let rated = try item("Arrival", rating: 8)
        XCTAssertEqual(interests.evidence(for: rated), .highlyRated)
        XCTAssertGreaterThan(interests.score(rated), interests.score(try item("Other")))
        XCTAssertNil(interests.evidence(for: try item("Unknown", rating: 99)))
        XCTAssertNil(interests.evidence(for: try item("Missing")))
    }
}
