import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

final class MovieChoiceTests: XCTestCase {
    private func item(_ id: String = "a", _ fields: [String: Any] = [:]) throws -> BrowseItem {
        var row = fields
        row["contentId"] = id
        row["title"] = "Movie"
        if row["type"] == nil { row["type"] = "movie" }
        return try JSONDecoder().decode(BrowseItem.self, from: JSONSerialization.data(withJSONObject: row))
    }

    private func detail(_ versions: [[String: Any]], user: [String: Any] = [:]) throws -> ItemDetail {
        let row: [String: Any] = [
            "contentId": "a", "type": "movie", "title": "Movie", "versions": versions, "userData": user,
        ]
        return try JSONDecoder().decode(ItemDetail.self, from: JSONSerialization.data(withJSONObject: row))
    }

    func testLimitIncludesBoundaryAndExcludesUnknownRuntime() throws {
        let choice = MovieChoice(maxMinutes: 90)
        XCTAssertTrue(choice.matches(try item("a", ["runtime": 90])))
        for minutes in [0, -1, 91] {
            XCTAssertFalse(choice.matches(try item("a", ["runtime": minutes])))
        }
        XCTAssertFalse(choice.matches(try item()))
        XCTAssertTrue(MovieChoice().matches(try item()))
    }

    func testSourceAndGenreCannotOverrideEligibility() throws {
        let choice = MovieChoice(genre: "Comedy", unwatched: true)
        let played = ["played": true, "isFavorite": true, "inWatchlist": true]
        XCTAssertTrue(choice.matches(try item("a", ["genres": ["Drama", "Comedy"]])))
        XCTAssertFalse(choice.matches(try item("a", ["genres": ["Comedy"], "userState": played])))
        XCTAssertFalse(choice.matches(try item("a", ["genres": ["Dark Comedy"]])))
        XCTAssertFalse(choice.matches(try item("a", ["genres": ["Comedy"], "type": "series"])))
        XCTAssertFalse(choice.matches(try item("a", ["genres": ["Comedy"], "status": "missing"])))
    }

    func testAnotherSkipsDuplicateIDsAcrossPagesAndStops() throws {
        var choice = MovieChoice()
        XCTAssertNil(choice.take(from: []))
        XCTAssertEqual(choice.take(from: [try item()])?.contentId, "a")
        let page = try [item("a", ["runtime": 95]), item("b"), item("b")]
        XCTAssertEqual(choice.take(from: page)?.contentId, "b")
        XCTAssertNil(choice.take(from: page))
    }

    func testSelectedEditionMustFitDownToTheSecond() throws {
        let choice = MovieChoice(maxMinutes: 90)
        let versions = [["fileId": 1, "duration": 5400], ["fileId": 2, "duration": 5401]]
        let short = try detail(versions, user: ["lastFileId": 1, "positionSeconds": 100])
        let long = try detail(versions, user: ["lastFileId": 2, "positionSeconds": 100])
        XCTAssertEqual(choice.version(in: short)?.fileId, 1)
        XCTAssertNil(choice.version(in: long))
        XCTAssertEqual(MovieChoice().version(in: long)?.fileId, 2)
        XCTAssertNil(choice.version(in: try detail([["fileId": 1]])))
        XCTAssertNil(MovieChoice().version(in: try detail([])))
        XCTAssertNil(MovieChoice(unwatched: true).version(in: try detail(versions, user: ["played": true])))
    }

    func testWatchRequestCannotSubstituteAnotherFileOrExtendTheLimit() throws {
        let limit = MoviePlaybackLimit(contentId: "a", fileId: 1, minutes: 90)
        let versions = try XCTUnwrap(detail([
            ["fileId": 1, "duration": 5400], ["fileId": 2, "duration": 5300],
            ["fileId": 1, "duration": 5401], ["fileId": 1],
        ]).versions)
        XCTAssertTrue(limit.allows(contentId: "a", version: versions[0]))
        XCTAssertFalse(limit.allows(contentId: "b", version: versions[0]))
        for file in versions.dropFirst() {
            XCTAssertFalse(limit.allows(contentId: "a", version: file))
        }
    }
}
