import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Whose titles Live's picker puts first.
final class LiveTasteTests: XCTestCase {
    private static func series(_ id: String, genres: [String] = [], poster: Bool = true) -> LiveTitle {
        LiveTitle(id: id, kind: .series, title: id, genres: genres, posterURL: poster ? "p-\(id)" : nil)
    }

    private static func film(_ id: String) -> LiveTitle { LiveTitle(id: id, kind: .movie, title: id, posterURL: "p-\(id)") }

    func testSeriesGoByHowStronglyTheViewerShowedIt() {
        let taste = LiveTaste(
            own: .init(watching: [Self.series("watching"), Self.film("a film")], watched: [Self.series("watched"), Self.series("watching")],
                       favourites: [Self.series("favourite"), Self.series("watched")], watchlist: [Self.series("later")]),
            known: [Self.series("later"), Self.series("famous")]
        )
        XCTAssertEqual(taste.series.map(\.id), ["watching", "watched", "favourite", "later", "famous"])
    }

    /// Nobody picks a host for a channel, unless it's a show they watch.
    func testUnscriptedTelevisionIsOnlyTheViewersOwn() {
        let taste = LiveTaste(
            own: .init(watched: [Self.series("own", genres: ["Reality"])]),
            known: [Self.series("sisters", genres: ["Reality"]), Self.series("raw", genres: ["Action", "Talk"]), Self.series("drama", genres: ["Drama"])]
        )
        XCTAssertEqual(taste.series.map(\.id), ["own", "drama"])
        XCTAssertEqual(taste.picks().map(\.title.id), ["own", "drama"])
    }

    func testASeriesWithoutAPosterWaitsForItsPlaceInTheList() {
        var taste = LiveTaste(own: .init(watching: [Self.series("a", poster: false), Self.series("b")]), known: [])
        XCTAssertEqual(taste.series.map(\.id), ["b"])
        // The library on the device usually has it.
        var full = Self.series("a")
        full.overview = "About it."
        taste.fill(from: ["a": full])
        XCTAssertEqual(taste.series.map(\.id), ["a", "b"])
        XCTAssertEqual(taste.series[0].overview, "About it.")
    }

    /// A long history doesn't crowd out the other lists, and a few well-known
    /// titles are always there.
    func testCastsAreReadFromEachListInTurn() {
        let taste = LiveTaste(
            own: .init(watching: [Self.film("w1")], watched: (0..<80).map { Self.film("h\($0)") }, favourites: [Self.film("f1"), Self.film("f2")]),
            known: (0..<30).map { Self.film("k\($0)") }
        )
        let picks = taste.picks()
        XCTAssertEqual(picks.count, LiveTaste.castTitles)
        XCTAssertEqual(picks.prefix(6).map(\.title.id), ["w1", "h0", "f1", "h1", "f2", "h2"])
        XCTAssertEqual(picks.filter { !$0.isOwn }.map(\.title.id), (0..<6).map { "k\($0)" })
        // With nothing of their own, it's all well-known titles.
        let new = LiveTaste(own: .init(), known: (0..<30).map { Self.film("k\($0)") })
        XCTAssertEqual(new.picks().count, LiveTaste.castTitles)
        XCTAssertTrue(LiveTaste(own: .init(), known: []).isEmpty)
    }

    /// Trending first, with the brands taking turns.
    func testWellKnownTitlesComeFromEveryBrand() throws {
        func item(_ id: String, _ type: String = "series") throws -> BrowseItem {
            try JSONDecoder().decode(BrowseItem.self, from: Data(#"{"contentId":"\#(id)","type":"\#(type)","title":"\#(id)"}"#.utf8))
        }
        var first = StudioNetworkResult(), second = StudioNetworkResult()
        first.series = try [item("a1"), item("a2"), item("host")]
        first.leftOutOfRows = ["host"]
        first.trendingSeries = try [item("a-hot")]
        second.series = try [item("b1")]
        second.movies = try [item("b-film", "movie")]
        XCTAssertEqual(LiveTaste.wellKnown([first, second]).map(\.id), ["a-hot", "a1", "b1", "b-film", "a2"])
    }
}
