#if os(iOS)
import XCTest
@testable import Vivid

/// Library's Collections on iPhone and iPad: which libraries it reads, and
/// that opening it doesn't ask the server for the library list again.
@MainActor
final class ForYouCollectionsGridTests: XCTestCase {
    private static let movies = Library(id: 1, name: "Movies", type: "movies", sortOrder: 1, posterUrl: "https://media.example.test/1.png?sig=a")
    private static let series = Library(id: 2, name: "TV Shows", type: "series", sortOrder: 2, posterUrl: "https://media.example.test/2.png?sig=a")
    private static let mixed = Library(id: 3, name: "Mixed", type: "mixed", sortOrder: 3, posterUrl: nil)
    private static let music = Library(id: 4, name: "Music", type: "music", sortOrder: 4, posterUrl: nil)

    /// Silo signs each library's artwork link afresh in every library list,
    /// so a list fetched on every visit made the library row above load its
    /// artwork again each time Collections opened.
    func testCollectionsReadsTheLibrariesAlreadyShownWithoutAskingTheServer() async throws {
        var fetches = 0
        let libraries = try await ForYouCollectionsGrid.collectionLibraries(
            shown: [Self.movies, Self.series, Self.mixed]
        ) {
            fetches += 1
            return []
        }
        XCTAssertEqual(fetches, 0, "Opening Collections must not fetch the library list the page already has")
        XCTAssertEqual(libraries.map(\.id), [1, 2, 3])
        XCTAssertEqual(libraries.map(\.posterUrl), [Self.movies.posterUrl, Self.series.posterUrl, nil],
                       "The libraries are the row's own, artwork links included")
    }

    func testCollectionsAsksTheServerOnlyWhenThePageHasNoLibrariesYet() async throws {
        var fetches = 0
        let libraries = try await ForYouCollectionsGrid.collectionLibraries(shown: []) {
            fetches += 1
            return [Self.movies, Self.music, Self.mixed]
        }
        XCTAssertEqual(fetches, 1)
        XCTAssertEqual(libraries.map(\.id), [1, 3], "Only movie, series and mixed libraries have collections to read")
    }

    func testCollectionsLeavesOutLibrariesWithoutCollections() async throws {
        let libraries = try await ForYouCollectionsGrid.collectionLibraries(shown: [Self.music, Self.series]) {
            XCTFail("The page already has libraries")
            return []
        }
        XCTAssertEqual(libraries.map(\.id), [2])
    }

    func testPullToRefreshLooksForNewLibraries() async throws {
        var fetches = 0
        let libraries = try await ForYouCollectionsGrid.collectionLibraries(
            shown: [Self.movies], refreshing: true
        ) {
            fetches += 1
            return [Self.movies, Self.series]
        }
        XCTAssertEqual(fetches, 1)
        XCTAssertEqual(libraries.map(\.id), [1, 2], "A library added on the server is read after a pull to refresh")
    }

    func testAFailedPullToRefreshKeepsTheLibrariesShown() async throws {
        let libraries = try await ForYouCollectionsGrid.collectionLibraries(
            shown: [Self.movies, Self.series], refreshing: true
        ) { throw URLError(.notConnectedToInternet) }
        XCTAssertEqual(libraries.map(\.id), [1, 2])
    }

    func testAnOpenPageReloadsWhenALibraryIsAddedButNotForReSignedArtwork() {
        let key = ForYouCollectionsGrid.reloadKey(libraries: [Self.movies, Self.series], readsLibraries: true)
        let resigned = [
            Library(id: 1, name: "Movies", type: "movies", sortOrder: 1, posterUrl: "https://media.example.test/1.png?sig=b"),
            Library(id: 2, name: "TV Shows", type: "series", sortOrder: 2, posterUrl: "https://media.example.test/2.png?sig=b"),
        ]
        XCTAssertEqual(ForYouCollectionsGrid.reloadKey(libraries: resigned, readsLibraries: true), key,
                       "New signatures on the same libraries must not reload the page")
        XCTAssertNotEqual(
            ForYouCollectionsGrid.reloadKey(libraries: [Self.movies, Self.series, Self.mixed], readsLibraries: true), key
        )
        XCTAssertEqual(ForYouCollectionsGrid.reloadKey(libraries: [Self.movies], readsLibraries: false), [],
                       "Playlists, and Emby and Jellyfin collections, don't read the libraries")
    }

    func testAFailedLibraryListStillReportsItsError() async {
        do {
            _ = try await ForYouCollectionsGrid.collectionLibraries(shown: []) { throw URLError(.notConnectedToInternet) }
            XCTFail("The failure must reach the page, which shows it when nothing else loaded")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
        }
    }
}
#endif
