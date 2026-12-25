import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Silo's advisory age on movie and series pages: what is read from the
/// server and when a page shows it. Nothing here reaches a server.
@MainActor
final class SiloAdvisoryAgeTests: XCTestCase {

    // MARK: - Reading it from the server

    private func detail(_ json: String, path: String = "/api/v1/catalog/items/movie:heat-1995") throws -> ItemDetail {
        // As a reply from a v2 Silo server arrives: mapped back to the v1
        // shape, then through the shared client's decoder.
        let mapped = try SiloAPICompatibility.response(Data(json.utf8), path: path)
        return try HTTPClient.makeJSONDecoder().decode(ItemDetail.self, from: mapped)
    }

    func testAV2DetailCarriesTheAgeAndItsSource() throws {
        let movie = try detail("""
            {"content_id":"movie:heat-1995","type":"movie","title":"Heat","genres":[],"status":"matched",
             "content_rating":"R","advisory_age":15,"advisory_source":"commonsense"}
            """)
        XCTAssertEqual(movie.advisoryAge, 15)
        XCTAssertEqual(movie.advisorySource, "commonsense")
        XCTAssertEqual(movie.contentRating, "R", "The certification is still its own field")

        let series = try detail("""
            {"content_id":"series:bluey","type":"series","title":"Bluey","genres":[],"status":"matched",
             "advisory_age":3,"advisory_source":"mdblist"}
            """, path: "/api/v1/catalog/items/series:bluey")
        XCTAssertEqual(series.advisoryAge, 3)
        XCTAssertEqual(series.advisorySource, "mdblist")
    }

    /// Silo's v1 detail never sends the advisory, and a v2 title that hasn't
    /// been looked up yet leaves both members out.
    func testADetailWithoutAnAdvisoryDecodesAsBefore() throws {
        let json = """
            {"content_id":"movie:heat-1995","type":"movie","title":"Heat","genres":[],"content_rating":"R"}
            """
        let v1 = try HTTPClient.makeJSONDecoder().decode(ItemDetail.self, from: Data(json.utf8))
        XCTAssertNil(v1.advisoryAge)
        XCTAssertNil(v1.advisorySource)
        let v2 = try detail(json)
        XCTAssertNil(v2.advisoryAge)
        XCTAssertNil(v2.advisorySource)
        XCTAssertNil(label(age: v2.advisoryAge, source: v2.advisorySource))
    }

    /// A movie's page shows the catalogue detail with its playback fields
    /// merged in, and the advisory has to come through that.
    func testMergingPlaybackFieldsKeepsTheAdvisory() throws {
        let item = try detail("""
            {"content_id":"movie:heat-1995","type":"movie","title":"Heat","genres":[],
             "advisory_age":15,"advisory_source":"commonsense"}
            """)
        let watch = try HTTPClient.makeJSONDecoder().decode(WatchDetail.self, from: Data("""
            {"content_id":"movie:heat-1995","type":"movie","title":"Heat"}
            """.utf8))
        let merged = ItemDetailViewModel.merging(watch, into: item)
        XCTAssertEqual(merged.advisoryAge, 15)
        XCTAssertEqual(merged.advisorySource, "commonsense")
    }

    // MARK: - What a page shows

    private func label(age: Int? = 13, source: String? = "commonsense", type: String = "movie",
                       provider: MediaServerProvider = .silo) -> SiloAdvisoryAge.Label? {
        SiloAdvisoryAge.label(age: age, source: source, type: type, provider: provider)
    }

    func testTheLabelIsTheAgeAndVoiceOverNamesWhoSuggestedIt() {
        XCTAssertEqual(label()?.text, "13+")
        XCTAssertEqual(label(age: 7, source: "mdblist", type: "series")?.text, "7+")
        // VoiceOver hears a sentence, through the same catalog as the app.
        let name = "Common Sense"
        let age = 13
        XCTAssertEqual(label()?.accessibilityLabel, String(localized: "\(name) suggests age \(age) and up"))
    }

    /// A bare age would read as a certification, so a source Vivid can't
    /// name shows nothing. Neither does half an advisory.
    func testAnUnknownSourceOrHalfAnAdvisoryShowsNothing() {
        for source in ["kijkwijzer", "", "CommonSense", " commonsense"] {
            XCTAssertNil(label(source: source), source)
        }
        XCTAssertNil(label(source: nil))
        XCTAssertNil(label(age: nil))
        for age in [0, -3, 22, 130] {
            XCTAssertNil(label(age: age), "\(age)")
        }
        XCTAssertNotNil(label(age: 1))
        XCTAssertNotNil(label(age: 21))
    }

    func testOnlyMoviesAndSeriesShowIt() {
        for type in ["episode", "season", "audiobook", ""] {
            XCTAssertNil(label(type: type), type)
        }
        XCTAssertNotNil(label(type: "movie"))
        XCTAssertNotNil(label(type: "series"))
    }

    /// Emby and Jellyfin have no advisory. Whatever a detail carries, their
    /// pages show nothing.
    func testEmbyAndJellyfinNeverShowIt() {
        XCTAssertNil(label(provider: .emby))
        XCTAssertNil(label(provider: .jellyfin))
        XCTAssertNotNil(label(provider: .silo))
    }
}
