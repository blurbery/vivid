// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

// MARK: - A fake server library

/// A viewer's library, answering Prism's lookups the way a server core
/// would. The resolver is shared by Silo, Emby and Jellyfin, so the fake
/// can be set up like each of them:
///
/// - **Silo**: the saved index knows TMDb IDs, and name-search results come
///   back with the IDs their item details hold, which here is none: a Silo
///   item its server never matched to TMDb, IMDb or TVDb. (Silo's search
///   rows themselves carry no IDs; `PrismServerLookup` reads each result's
///   details for them.)
/// - **Emby**: the saved index knows TMDb IDs, and name-search results
///   carry every ID the server holds.
/// - **Jellyfin**: no index has been built, so everything goes through the
///   name search, whose results carry every ID.
///
/// The name search is deliberately generous: it returns every movie and
/// series it has, whatever was asked, so the resolver's own rules decide.
private final class PrismFakeLibrary: PrismLibraryLookup, @unchecked Sendable {
    struct Failure: Error {}

    enum Call: Equatable {
        case providerID(PrismCandidate.Kind, PrismProviderID)
        case named(PrismCandidate.Kind, String)
        case episode(seriesItemID: String, season: Int, episode: Int)
        case versions(itemID: String)
    }

    /// How the provider-ID fast path answers.
    enum Index {
        /// Nothing: there is no index.
        case empty
        /// Exact matches for TMDb IDs only, like Vivid's saved index.
        case tmdbOnly
        /// Exact matches for any provider ID.
        case everyID
        /// Everything in the library, whatever ID was asked for.
        case loose
    }

    enum Fault {
        case index
        case search
        case episode
        case versions
    }

    private let library: [PrismCandidate]
    private let episodesBySeries: [String: [PrismCandidate]]
    private let versionsByItem: [String: [PrismVersion]]
    private let index: Index
    private let searchCarriesIDs: Bool
    private let faults: Set<Fault>

    private let lock = NSLock()
    private var recorded: [Call] = []

    init(
        titles: [PrismCandidate] = [],
        episodes: [String: [PrismCandidate]] = [:],
        versions: [String: [PrismVersion]] = [:],
        index: Index,
        searchCarriesIDs: Bool,
        faults: Set<Fault> = []
    ) {
        library = titles
        episodesBySeries = episodes
        versionsByItem = versions
        self.index = index
        self.searchCarriesIDs = searchCarriesIDs
        self.faults = faults
    }

    static func silo(
        _ titles: [PrismCandidate] = [], episodes: [String: [PrismCandidate]] = [:],
        versions: [String: [PrismVersion]] = [:], faults: Set<Fault> = []
    ) -> PrismFakeLibrary {
        PrismFakeLibrary(
            titles: titles, episodes: episodes, versions: versions,
            index: .tmdbOnly, searchCarriesIDs: false, faults: faults
        )
    }

    static func emby(
        _ titles: [PrismCandidate] = [], episodes: [String: [PrismCandidate]] = [:],
        versions: [String: [PrismVersion]] = [:], faults: Set<Fault> = []
    ) -> PrismFakeLibrary {
        PrismFakeLibrary(
            titles: titles, episodes: episodes, versions: versions,
            index: .tmdbOnly, searchCarriesIDs: true, faults: faults
        )
    }

    static func jellyfin(
        _ titles: [PrismCandidate] = [], episodes: [String: [PrismCandidate]] = [:],
        versions: [String: [PrismVersion]] = [:], faults: Set<Fault> = []
    ) -> PrismFakeLibrary {
        PrismFakeLibrary(
            titles: titles, episodes: episodes, versions: versions,
            index: .empty, searchCarriesIDs: true, faults: faults
        )
    }

    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    /// The names the search was asked for.
    var searchedNames: [String] {
        calls.compactMap { call -> String? in
            guard case .named(_, let name) = call else { return nil }
            return name
        }
    }

    /// The provider IDs the fast path was asked for.
    var lookedUpIDs: [PrismProviderID] {
        calls.compactMap { call -> PrismProviderID? in
            guard case .providerID(_, let id) = call else { return nil }
            return id
        }
    }

    private func record(_ call: Call) {
        lock.lock()
        defer { lock.unlock() }
        recorded.append(call)
    }

    func titles(kind: PrismCandidate.Kind, providerID: PrismProviderID) async throws -> [PrismCandidate] {
        record(.providerID(kind, providerID))
        if faults.contains(.index) { throw Failure() }
        switch index {
        case .empty:
            return []
        case .tmdbOnly:
            guard case .tmdb = providerID else { return [] }
            return library.filter { $0.kind == kind && providerID.matches($0) }
        case .everyID:
            return library.filter { $0.kind == kind && providerID.matches($0) }
        case .loose:
            return library
        }
    }

    func titles(kind: PrismCandidate.Kind, named name: String) async throws -> [PrismCandidate] {
        record(.named(kind, name))
        if faults.contains(.search) { throw Failure() }
        guard !searchCarriesIDs else { return library }
        return library.map { title in
            var stripped = title
            stripped.tmdbId = nil
            stripped.imdbId = nil
            stripped.tvdbId = nil
            return stripped
        }
    }

    func episode(seriesItemID: String, season: Int, episode: Int) async throws -> PrismCandidate? {
        record(.episode(seriesItemID: seriesItemID, season: season, episode: episode))
        if faults.contains(.episode) { throw Failure() }
        return episodesBySeries[seriesItemID]?.first { $0.seasonNumber == season && $0.episodeNumber == episode }
    }

    func versions(of item: PrismCandidate) async throws -> [PrismVersion] {
        record(.versions(itemID: item.itemID))
        if faults.contains(.versions) { throw Failure() }
        return versionsByItem[item.itemID] ?? []
    }
}

// MARK: - Tests

/// Finding the group's title on the viewer's own server. Each test says
/// which server the fake library stands in for; the rules are the same for
/// Silo, Emby and Jellyfin.
final class PrismContentResolverTests: XCTestCase {
    // MARK: Fixtures

    /// Heat (1995) as the sharer's server knows it.
    private let sharedHeat = PrismTitle(
        mediaType: .movie, tmdbId: "949", imdbId: "tt0113277", tvdbId: "5001",
        title: "Heat", year: 1995, durationSeconds: 10_200
    )

    /// Heat (1995) in the viewer's library.
    private let heat = PrismCandidate(
        itemID: "local-heat", kind: .movie, title: "Heat", year: 1995,
        tmdbId: "949", imdbId: "tt0113277", tvdbId: "5001", durationSeconds: 10_200
    )

    /// "Ozymandias", Breaking Bad season 5 episode 14, as shared. The IDs
    /// and year are the series'.
    private let sharedEpisode = PrismTitle(
        mediaType: .episode, tmdbId: "1396", imdbId: "tt0903747", tvdbId: "81189",
        seasonNumber: 5, episodeNumber: 14, title: "Ozymandias", seriesTitle: "Breaking Bad",
        year: 2008, durationSeconds: 2_850
    )

    private let breakingBad = PrismCandidate(
        itemID: "local-bb", kind: .series, title: "Breaking Bad", year: 2008,
        tmdbId: "1396", imdbId: "tt0903747", tvdbId: "81189"
    )

    private let ozymandias = PrismCandidate(
        itemID: "local-bb-s05e14", kind: .episode, title: "Ozymandias", seriesTitle: "Breaking Bad",
        seasonNumber: 5, episodeNumber: 14, durationSeconds: 2_850
    )

    private var breakingBadEpisodes: [String: [PrismCandidate]] {
        [
            "local-bb": [
                PrismCandidate(
                    itemID: "local-bb-s05e13", kind: .episode, title: "To'hajiilee",
                    seasonNumber: 5, episodeNumber: 13, durationSeconds: 2_820
                ),
                ozymandias,
                PrismCandidate(
                    itemID: "local-bb-s01e14", kind: .episode, title: "Not this one",
                    seasonNumber: 1, episodeNumber: 14
                ),
            ],
        ]
    }

    private func movie(
        _ itemID: String, _ title: String = "Heat", year: Int? = 1995,
        tmdbId: String? = nil, imdbId: String? = nil, tvdbId: String? = nil, durationSeconds: Double? = nil
    ) -> PrismCandidate {
        PrismCandidate(
            itemID: itemID, kind: .movie, title: title, year: year,
            tmdbId: tmdbId, imdbId: imdbId, tvdbId: tvdbId, durationSeconds: durationSeconds
        )
    }

    private func series(
        _ itemID: String, _ title: String, year: Int? = nil,
        tmdbId: String? = nil, imdbId: String? = nil, tvdbId: String? = nil
    ) -> PrismCandidate {
        PrismCandidate(
            itemID: itemID, kind: .series, title: title, year: year,
            tmdbId: tmdbId, imdbId: imdbId, tvdbId: tvdbId
        )
    }

    private func resolve(_ title: PrismTitle, in library: PrismFakeLibrary) async -> PrismResolveOutcome {
        await PrismContentResolver(lookup: library).resolve(title)
    }

    /// The match in `outcome`, failing the test when there is none.
    private func found(
        _ outcome: PrismResolveOutcome, file: StaticString = #filePath, line: UInt = #line
    ) throws -> PrismResolution {
        guard case .found(let resolution) = outcome else {
            XCTFail("Expected a match, got \(outcome)", file: file, line: line)
            throw PrismFakeLibrary.Failure()
        }
        return resolution
    }

    // MARK: Movies by provider ID

    func testEmbyMovieIsFoundByTMDbOnTheFastPath() async throws {
        let library = PrismFakeLibrary.emby([movie("other", "Ronin", year: 1998, tmdbId: "8195"), heat])

        let resolution = try found(await resolve(sharedHeat, in: library))

        XCTAssertEqual(resolution.item, heat)
        XCTAssertNil(resolution.series)
        XCTAssertEqual(resolution.matchedBy, .tmdb)
        // One lookup and no search at all.
        XCTAssertEqual(library.calls, [.providerID(.movie, .tmdb("949")), .versions(itemID: "local-heat")])
    }

    func testSiloMovieIsFoundByTMDbOnTheFastPath() async throws {
        // Silo's search results carry no IDs, but the saved index does.
        let library = PrismFakeLibrary.silo([heat])

        let resolution = try found(await resolve(sharedHeat, in: library))

        XCTAssertEqual(resolution.item, heat)
        XCTAssertEqual(resolution.matchedBy, .tmdb)
        XCTAssertEqual(library.searchedNames, [])
    }

    func testTheTMDbMatchWinsOverIMDbAndTVDbMatches() async throws {
        // Three different titles each hold one of the shared IDs.
        let byTMDb = movie("by-tmdb", "A", tmdbId: "949")
        let byIMDb = movie("by-imdb", "B", imdbId: "tt0113277")
        let byTVDb = movie("by-tvdb", "C", tvdbId: "5001")
        let library = PrismFakeLibrary(titles: [byTVDb, byIMDb, byTMDb], index: .everyID, searchCarriesIDs: true)

        let resolution = try found(await resolve(sharedHeat, in: library))

        XCTAssertEqual(resolution.item, byTMDb)
        XCTAssertEqual(resolution.matchedBy, .tmdb)
        XCTAssertEqual(library.lookedUpIDs, [.tmdb("949")])
    }

    func testIMDbIsTriedWhenTMDbFindsNothing() async throws {
        let byIMDb = movie("by-imdb", "B", imdbId: "tt0113277")
        let byTVDb = movie("by-tvdb", "C", tvdbId: "5001")
        let library = PrismFakeLibrary(titles: [byTVDb, byIMDb], index: .everyID, searchCarriesIDs: true)

        let resolution = try found(await resolve(sharedHeat, in: library))

        XCTAssertEqual(resolution.item, byIMDb)
        XCTAssertEqual(resolution.matchedBy, .imdb)
        XCTAssertEqual(library.lookedUpIDs, [.tmdb("949"), .imdb("tt0113277")])
        XCTAssertEqual(library.searchedNames, [])
    }

    func testTVDbIsTriedLast() async throws {
        let byTVDb = movie("by-tvdb", "C", tvdbId: "5001")
        let library = PrismFakeLibrary(titles: [byTVDb], index: .everyID, searchCarriesIDs: true)

        let resolution = try found(await resolve(sharedHeat, in: library))

        XCTAssertEqual(resolution.item, byTVDb)
        XCTAssertEqual(resolution.matchedBy, .tvdb)
        XCTAssertEqual(library.lookedUpIDs, [.tmdb("949"), .imdb("tt0113277"), .tvdb("5001")])
        XCTAssertEqual(library.searchedNames, [])
    }

    func testOnlyTheIDsTheSharedTitleHasAreLookedUp() async throws {
        let shared = PrismTitle(mediaType: .movie, imdbId: "tt0113277", title: "Heat", year: 1995)
        let library = PrismFakeLibrary(titles: [heat], index: .everyID, searchCarriesIDs: true)

        let resolution = try found(await resolve(shared, in: library))

        XCTAssertEqual(resolution.matchedBy, .imdb)
        XCTAssertEqual(library.lookedUpIDs, [.imdb("tt0113277")])
    }

    func testIMDbIDsMatchWhateverTheirCase() async throws {
        // The viewer's server stores the ID in capitals.
        let local = movie("local", "Heat", imdbId: "TT0113277")
        let shared = PrismTitle(mediaType: .movie, imdbId: "tt0113277", title: "Something Else")
        let library = PrismFakeLibrary(titles: [local], index: .everyID, searchCarriesIDs: true)

        let resolution = try found(await resolve(shared, in: library))

        XCTAssertEqual(resolution.item, local)
        XCTAssertEqual(resolution.matchedBy, .imdb)
    }

    func testFastPathResultsWithOtherIDsAreIgnored() async throws {
        // The index answers with everything it has: a movie whose TMDb ID
        // only starts the same, one without an ID, and the right one.
        let near = movie("near", "Heat 2", year: 2029, tmdbId: "9490")
        let unlabelled = movie("unlabelled", "Heat", year: 1995)
        let library = PrismFakeLibrary(titles: [near, unlabelled, heat], index: .loose, searchCarriesIDs: true)

        let resolution = try found(await resolve(sharedHeat, in: library))

        XCTAssertEqual(resolution.item, heat)
        XCTAssertEqual(resolution.matchedBy, .tmdb)
    }

    func testFastPathResultsOfTheWrongKindAreIgnored() async {
        // TMDb numbers movies and series separately, so a series can hold
        // the movie's number. It is not the movie.
        let sameNumber = series("series-949", "Some Series", year: 1995, tmdbId: "949")
        let shared = PrismTitle(mediaType: .movie, tmdbId: "949", title: "Heat", year: 1995)
        let library = PrismFakeLibrary(titles: [sameNumber], index: .loose, searchCarriesIDs: true)

        let outcome = await resolve(shared, in: library)

        XCTAssertEqual(outcome, .notInLibrary)
    }

    func testAnIDFilteredLookupThatMatchesNothingExactlyFindsNothing() async {
        // Every answer has an ID that differs from the shared one, and no
        // name matches either.
        let library = PrismFakeLibrary(
            titles: [
                movie("a", "Ronin", year: 1998, tmdbId: "9490", imdbId: "tt01132770", tvdbId: "50010"),
                movie("b", "Collateral", year: 2004, tmdbId: "94", imdbId: "tt011327", tvdbId: "500"),
            ],
            index: .loose, searchCarriesIDs: true
        )

        let outcome = await resolve(sharedHeat, in: library)

        XCTAssertEqual(outcome, .notInLibrary)
        XCTAssertEqual(library.lookedUpIDs, [.tmdb("949"), .imdb("tt0113277"), .tvdb("5001")])
    }

    func testAmongTitlesWithTheSameIDTheSharedYearIsPreferred() async throws {
        // A server with the same TMDb ID on two entries.
        let wrongYear = movie("wrong-year", "Heat", year: 2010, tmdbId: "949")
        let rightYear = movie("right-year", "Heat", year: 1995, tmdbId: "949")
        let library = PrismFakeLibrary.emby([wrongYear, rightYear])

        let withYear = try found(await resolve(sharedHeat, in: library))
        XCTAssertEqual(withYear.item, rightYear)

        // Without a shared year the server's first stands.
        let noYear = PrismTitle(mediaType: .movie, tmdbId: "949", title: "Heat")
        let withoutYear = try found(await resolve(noYear, in: library))
        XCTAssertEqual(withoutYear.item, wrongYear)
    }

    // MARK: Movies by name search

    func testJellyfinSearchResultIsMatchedByIDBeforeName() async throws {
        // No index, so the search decides. The viewer's server calls the
        // movie something else, and also has an unlabelled title with the
        // exact shared name and year. The ID wins.
        let renamed = movie("renamed", "Heat - Director's Definitive Edition", year: 1995, tmdbId: "949")
        let sameName = movie("same-name", "Heat", year: 1995)
        let library = PrismFakeLibrary.jellyfin([sameName, renamed])

        let resolution = try found(await resolve(sharedHeat, in: library))

        XCTAssertEqual(resolution.item, renamed)
        XCTAssertEqual(resolution.matchedBy, .tmdb)
        XCTAssertEqual(library.searchedNames, ["Heat"])
    }

    func testEmbySearchResultIsMatchedByIMDbWhenTheIndexHasNoTMDbMatch() async throws {
        // Vivid's index only knows TMDb IDs; this entry has no TMDb ID but
        // the search result carries its IMDb ID.
        let local = movie("local", "Heat (Remastered)", year: 1995, imdbId: "tt0113277")
        let library = PrismFakeLibrary.emby([local])

        let resolution = try found(await resolve(sharedHeat, in: library))

        XCTAssertEqual(resolution.item, local)
        XCTAssertEqual(resolution.matchedBy, .imdb)
    }

    func testSearchResultsAreMatchedByIDInPriorityOrder() async throws {
        let byTVDb = movie("by-tvdb", "C", tvdbId: "5001")
        let byIMDb = movie("by-imdb", "B", imdbId: "tt0113277")
        let byTMDb = movie("by-tmdb", "A", tmdbId: "949")

        let all = PrismFakeLibrary.jellyfin([byTVDb, byIMDb, byTMDb])
        let first = try found(await resolve(sharedHeat, in: all))
        XCTAssertEqual(first.item, byTMDb)
        XCTAssertEqual(first.matchedBy, .tmdb)

        let withoutTMDb = PrismFakeLibrary.jellyfin([byTVDb, byIMDb])
        let second = try found(await resolve(sharedHeat, in: withoutTMDb))
        XCTAssertEqual(second.item, byIMDb)
        XCTAssertEqual(second.matchedBy, .imdb)

        let onlyTVDb = PrismFakeLibrary.jellyfin([byTVDb])
        let third = try found(await resolve(sharedHeat, in: onlyTVDb))
        XCTAssertEqual(third.item, byTVDb)
        XCTAssertEqual(third.matchedBy, .tvdb)
    }

    func testSearchResultsOfTheWrongKindAreIgnored() async {
        let seriesNamedHeat = series("series-heat", "Heat", year: 1995, tmdbId: "949")
        let library = PrismFakeLibrary.jellyfin([seriesNamedHeat])

        let outcome = await resolve(sharedHeat, in: library)

        XCTAssertEqual(outcome, .notInLibrary)
    }

    // MARK: Movies by title and year

    func testSiloMovieFallsBackToTitleAndYearWhenItsDetailsCarryNoIDs() async throws {
        // Not in the saved index, and the item's details hold no IDs (the
        // server never matched it), so the name and year decide.
        let local = movie("local", "Heat", year: 1995)
        let library = PrismFakeLibrary.silo([movie("ronin", "Ronin", year: 1998), local])

        let resolution = try found(await resolve(sharedHeat, in: library))

        XCTAssertEqual(resolution.item.itemID, "local")
        XCTAssertEqual(resolution.matchedBy, .title)
        XCTAssertEqual(library.searchedNames, ["Heat"])
    }

    func testTitleFallbackAllowsTheYearToBeOffByOne() async throws {
        for year in [1994, 1995, 1996] {
            let library = PrismFakeLibrary.silo([movie("local", "Heat", year: year)])
            let resolution = try found(await resolve(sharedHeat, in: library))
            XCTAssertEqual(resolution.item.itemID, "local", "Year \(year)")
            XCTAssertEqual(resolution.matchedBy, .title)
        }
        for year in [1972, 1993, 1997, 2022] {
            let library = PrismFakeLibrary.silo([movie("local", "Heat", year: year)])
            let outcome = await resolve(sharedHeat, in: library)
            XCTAssertEqual(outcome, .notInLibrary, "Year \(year)")
        }
    }

    func testTitleFallbackPrefersTheExactYear() async throws {
        let library = PrismFakeLibrary.silo([
            movie("year-before", "Heat", year: 1994),
            movie("exact", "Heat", year: 1995),
            movie("year-after", "Heat", year: 1996),
        ])

        let resolution = try found(await resolve(sharedHeat, in: library))

        XCTAssertEqual(resolution.item.itemID, "exact")
    }

    func testTitleFallbackIgnoresCaseAccentsPunctuationAndAmpersands() async throws {
        let pairs: [(shared: String, local: String)] = [
            ("Fast & Furious", "Fast and Furious"),
            ("Amélie", "AMELIE"),
            ("Spider-Man: No Way Home", "Spider Man No Way Home"),
            ("WALL·E", "Wall-E"),
        ]
        for pair in pairs {
            let shared = PrismTitle(mediaType: .movie, title: pair.shared, year: 2009)
            let library = PrismFakeLibrary.silo([movie("local", pair.local, year: 2009)])
            let resolution = try found(await resolve(shared, in: library))
            XCTAssertEqual(resolution.item.itemID, "local", pair.shared)
            XCTAssertEqual(resolution.matchedBy, .title)
        }
    }

    func testTitleFallbackNeedsTheWholeName() async {
        let library = PrismFakeLibrary.silo([
            movie("sequel", "Heat 2", year: 1995),
            movie("longer", "The Heat", year: 1995),
            movie("prefix", "Heatwave", year: 1995),
        ])

        let outcome = await resolve(sharedHeat, in: library)

        XCTAssertEqual(outcome, .notInLibrary)
    }

    func testAnAmbiguousNameWithoutAYearIsNotInLibrary() async {
        // Two movies called Heat, no IDs anywhere and no shared year:
        // picking one would be a guess.
        let shared = PrismTitle(mediaType: .movie, title: "Heat")
        let library = PrismFakeLibrary.silo([
            movie("heat-1995", "Heat", year: 1995),
            movie("heat-1972", "Heat", year: 1972),
        ])

        let outcome = await resolve(shared, in: library)

        XCTAssertEqual(outcome, .notInLibrary)
    }

    func testAUniqueNameWithoutAYearIsFound() async throws {
        let shared = PrismTitle(mediaType: .movie, title: "Heat")
        let library = PrismFakeLibrary.silo([
            movie("heat-1995", "Heat", year: 1995),
            movie("ronin", "Ronin", year: 1998),
        ])

        let resolution = try found(await resolve(shared, in: library))

        XCTAssertEqual(resolution.item.itemID, "heat-1995")
        XCTAssertEqual(resolution.matchedBy, .title)
    }

    func testAnAmbiguousNameWithAYearPicksTheRightOne() async throws {
        let shared = PrismTitle(mediaType: .movie, title: "Heat", year: 1972)
        let library = PrismFakeLibrary.silo([
            movie("heat-1995", "Heat", year: 1995),
            movie("heat-1972", "Heat", year: 1972),
        ])

        let resolution = try found(await resolve(shared, in: library))

        XCTAssertEqual(resolution.item.itemID, "heat-1972")
    }

    func testEmbyRemakeWithTheSameNameButAConflictingIDIsRejected() async {
        // The group watches The Thing (1982). The viewer only has the 2011
        // film of the same name, and the server says so through its ID.
        let shared = PrismTitle(mediaType: .movie, tmdbId: "1091", title: "The Thing")
        let remake = movie("remake", "The Thing", year: 2011, tmdbId: "60935")
        let library = PrismFakeLibrary.emby([remake])

        let outcome = await resolve(shared, in: library)

        XCTAssertEqual(outcome, .notInLibrary)
        XCTAssertEqual(library.searchedNames, ["The Thing"])
    }

    func testJellyfinRemakeWithAConflictingIMDbIDIsRejectedEvenInTheSameYearRange() async {
        let shared = PrismTitle(
            mediaType: .movie, tmdbId: "1091", imdbId: "tt0084787", title: "The Thing", year: 2010
        )
        let remake = movie("remake", "The Thing", year: 2011, imdbId: "TT0905372")
        let library = PrismFakeLibrary.jellyfin([remake])

        let outcome = await resolve(shared, in: library)

        XCTAssertEqual(outcome, .notInLibrary)
    }

    func testAConflictingRemakeDoesNotHideTheRightTitleBesideIt() async throws {
        let shared = PrismTitle(mediaType: .movie, tmdbId: "1091", title: "The Thing", year: 1982)
        let remake = movie("remake", "The Thing", year: 1982, tmdbId: "60935")
        // The original is on the server without any ID.
        let original = movie("original", "The Thing", year: 1982)
        let library = PrismFakeLibrary.jellyfin([remake, original])

        let resolution = try found(await resolve(shared, in: library))

        XCTAssertEqual(resolution.item, original)
        XCTAssertEqual(resolution.matchedBy, .title)
    }

    func testIDsOfDifferentKindsDoNotConflict() async throws {
        // The sharer's server knows the TMDb ID, the viewer's only the
        // IMDb ID: nothing contradicts, so the name and year decide.
        let shared = PrismTitle(mediaType: .movie, tmdbId: "949", title: "Heat", year: 1995)
        let local = movie("local", "Heat", year: 1995, imdbId: "tt0113277")
        let library = PrismFakeLibrary.jellyfin([local])

        let resolution = try found(await resolve(shared, in: library))

        XCTAssertEqual(resolution.item, local)
        XCTAssertEqual(resolution.matchedBy, .title)
    }

    func testAMovieKnownOnlyByAnIDThatFindsNothingIsNotSearchedByAnEmptyName() async {
        let shared = PrismTitle(mediaType: .movie, tmdbId: "949", title: "")
        let library = PrismFakeLibrary.emby([movie("other", "", year: 1995, tmdbId: "1")])

        let outcome = await resolve(shared, in: library)

        XCTAssertEqual(outcome, .notInLibrary)
        XCTAssertEqual(library.searchedNames, [])
    }

    // MARK: Episodes

    func testEmbyEpisodeIsFoundThroughItsSeriesThenSeasonAndEpisode() async throws {
        let library = PrismFakeLibrary.emby([heat, breakingBad], episodes: breakingBadEpisodes)

        let resolution = try found(await resolve(sharedEpisode, in: library))

        XCTAssertEqual(resolution.item, ozymandias)
        XCTAssertEqual(resolution.series, breakingBad)
        XCTAssertEqual(resolution.matchedBy, .tmdb)
        XCTAssertEqual(library.calls, [
            .providerID(.series, .tmdb("1396")),
            .episode(seriesItemID: "local-bb", season: 5, episode: 14),
            .versions(itemID: "local-bb-s05e14"),
        ])
    }

    func testJellyfinEpisodeSeriesIsMatchedByIDInTheSearchResults() async throws {
        // The viewer's server lists the series under another name.
        let renamed = series("local-bb", "Breaking Bad (2008)", year: 2008, tvdbId: "81189")
        let library = PrismFakeLibrary.jellyfin([renamed], episodes: breakingBadEpisodes)

        let resolution = try found(await resolve(sharedEpisode, in: library))

        XCTAssertEqual(resolution.item, ozymandias)
        XCTAssertEqual(resolution.series, renamed)
        XCTAssertEqual(resolution.matchedBy, .tvdb)
        XCTAssertEqual(library.searchedNames, ["Breaking Bad"], "The series is searched by its own title")
    }

    func testSiloEpisodeSeriesFallsBackToTitleAndYear() async throws {
        // Not in the index and no IDs in Silo's search results.
        let local = series("local-bb", "Breaking Bad", year: 2008)
        let library = PrismFakeLibrary.silo(
            [series("other", "Better Call Saul", year: 2015), local], episodes: breakingBadEpisodes
        )

        let resolution = try found(await resolve(sharedEpisode, in: library))

        XCTAssertEqual(resolution.item, ozymandias)
        XCTAssertEqual(resolution.series?.itemID, "local-bb")
        XCTAssertEqual(resolution.matchedBy, .title)
        XCTAssertEqual(library.searchedNames, ["Breaking Bad"])
    }

    func testAnEpisodeSeriesFromAnotherYearIsNotTaken() async {
        // The Office (US, 2005) is shared; the viewer has the UK original.
        let shared = PrismTitle(
            mediaType: .episode, seasonNumber: 1, episodeNumber: 1,
            title: "Pilot", seriesTitle: "The Office", year: 2005
        )
        let uk = series("office-uk", "The Office", year: 2001)
        let library = PrismFakeLibrary.silo([uk], episodes: [
            "office-uk": [PrismCandidate(
                itemID: "office-uk-s01e01", kind: .episode, title: "Downsize", seasonNumber: 1, episodeNumber: 1
            )],
        ])

        let outcome = await resolve(shared, in: library)

        XCTAssertEqual(outcome, .notInLibrary)
        XCTAssertFalse(library.calls.contains(.episode(seriesItemID: "office-uk", season: 1, episode: 1)))
    }

    func testAMissingEpisodeIsNotInLibrary() async {
        // The series is there; this episode isn't.
        var shared = sharedEpisode
        shared.seasonNumber = 5
        shared.episodeNumber = 16
        let library = PrismFakeLibrary.emby([breakingBad], episodes: breakingBadEpisodes)

        let outcome = await resolve(shared, in: library)

        XCTAssertEqual(outcome, .notInLibrary)
        XCTAssertEqual(library.calls, [
            .providerID(.series, .tmdb("1396")),
            .episode(seriesItemID: "local-bb", season: 5, episode: 16),
        ])
    }

    func testTheSameEpisodeNumberInAnotherSeasonIsNotTaken() async {
        var shared = sharedEpisode
        shared.seasonNumber = 2
        shared.episodeNumber = 14
        let library = PrismFakeLibrary.emby([breakingBad], episodes: breakingBadEpisodes)

        let outcome = await resolve(shared, in: library)

        XCTAssertEqual(outcome, .notInLibrary)
    }

    func testAMissingSeriesIsNotInLibraryAndNoEpisodeIsLookedUp() async {
        let library = PrismFakeLibrary.emby([heat], episodes: breakingBadEpisodes)

        let outcome = await resolve(sharedEpisode, in: library)

        XCTAssertEqual(outcome, .notInLibrary)
        XCTAssertFalse(library.calls.contains { call in
            if case .episode = call { return true }
            return false
        })
    }

    func testAMovieHoldingTheSeriesIDIsNotTakenForTheSeries() async {
        // TMDb numbers movies and series separately: movie 1396 is not
        // series 1396.
        let sameNumber = movie("movie-1396", "Breaking Bad", year: 2008, tmdbId: "1396")
        let library = PrismFakeLibrary(
            titles: [sameNumber], episodes: ["movie-1396": [ozymandias]], index: .loose, searchCarriesIDs: true
        )

        let outcome = await resolve(sharedEpisode, in: library)

        XCTAssertEqual(outcome, .notInLibrary)
    }

    func testAnEpisodeWithoutItsNumbersIsNotLookedUp() async {
        var noSeason = sharedEpisode
        noSeason.seasonNumber = nil
        var noEpisode = sharedEpisode
        noEpisode.episodeNumber = nil
        var badNumbers = sharedEpisode
        badNumbers.seasonNumber = -1

        for shared in [noSeason, noEpisode, badNumbers] {
            let library = PrismFakeLibrary.emby([breakingBad], episodes: breakingBadEpisodes)
            let outcome = await resolve(shared, in: library)
            XCTAssertEqual(outcome, .notInLibrary)
            XCTAssertEqual(library.calls, [])
        }
    }

    func testAnEpisodeWhoseSeriesTitleIsUnknownIsNotSearchedByItsOwnTitle() async {
        // The sharer's server gave series IDs but no series title. The
        // viewer's server doesn't know those IDs, and happens to have a
        // series called "Pilot". The episode's own title must not be used
        // as the series' name.
        let shared = PrismTitle(
            mediaType: .episode, tmdbId: "1396", seasonNumber: 1, episodeNumber: 1, title: "Pilot"
        )
        let unrelated = series("series-pilot", "Pilot")
        let library = PrismFakeLibrary.silo([unrelated], episodes: [
            "series-pilot": [PrismCandidate(
                itemID: "series-pilot-s01e01", kind: .episode, title: "Something", seasonNumber: 1, episodeNumber: 1
            )],
        ])

        let outcome = await resolve(shared, in: library)

        XCTAssertEqual(outcome, .notInLibrary)
        XCTAssertFalse(library.searchedNames.contains("Pilot"), "Searched for a series by an episode title")
    }

    // MARK: Versions and running time

    func testVersionNamesIncludeTheEditionAndAnyAvailableQuality() throws {
        let data = Data(#"""
        [{"fileId":1,"editionRaw":"Extended","resolution":"4K","codecVideo":"hevc"},
         {"fileId":2,"editionRaw":"Extended","resolution":"1080p"},
         {"fileId":3,"editionRaw":" ","edition":" Extended "},
         {"fileId":4,"resolution":"1080p"}]
        """#.utf8)
        let files = try JSONDecoder().decode([FileVersion].self, from: data)
        XCTAssertEqual(files.map(PrismServerLookup.versionName), [
            "Extended · 4K · HEVC", "Extended · 1080p", "Extended", "1080p",
        ])
    }

    func testTheVersionClosestToTheSharedRunningTimeIsChosen() async throws {
        let theatrical = PrismVersion(id: "v-theatrical", name: "Theatrical", durationSeconds: 9_600)
        let extended = PrismVersion(id: "v-extended", name: "Extended", durationSeconds: 10_190)
        let unknown = PrismVersion(id: "v-unknown", name: "Unknown", durationSeconds: nil)
        let library = PrismFakeLibrary.emby([heat], versions: ["local-heat": [theatrical, unknown, extended]])

        let resolution = try found(await resolve(sharedHeat, in: library))

        XCTAssertEqual(resolution.version, extended)
        XCTAssertEqual(resolution.versions, [theatrical, unknown, extended])
        // 10 s apart is the same cut.
        XCTAssertNil(resolution.runtimeDifference)
        XCTAssertFalse(resolution.hasRuntimeMismatch)
    }

    func testTwoVersionsEquallyCloseKeepTheServerOrder() async throws {
        let shorter = PrismVersion(id: "v-short", name: "A", durationSeconds: 10_190)
        let longer = PrismVersion(id: "v-long", name: "B", durationSeconds: 10_210)
        let library = PrismFakeLibrary.emby([heat], versions: ["local-heat": [longer, shorter]])

        let resolution = try found(await resolve(sharedHeat, in: library))

        XCTAssertEqual(resolution.version, longer)
    }

    func testARunningTimeMismatchOverTwentySecondsIsReported() async throws {
        // The viewer only has the theatrical cut, ten minutes shorter.
        let theatrical = PrismVersion(id: "v-theatrical", name: "Theatrical", durationSeconds: 9_600)
        let library = PrismFakeLibrary.jellyfin([heat], versions: ["local-heat": [theatrical]])

        let resolution = try found(await resolve(sharedHeat, in: library))

        XCTAssertEqual(resolution.version, theatrical)
        XCTAssertEqual(resolution.runtimeDifference, 600)
        XCTAssertTrue(resolution.hasRuntimeMismatch)
    }

    func testARunningTimeDifferenceUpToTwentySecondsIsNotReported() async throws {
        XCTAssertEqual(PrismContentResolver.runtimeMismatchThreshold, 20)

        for duration in [10_200.0, 10_180, 10_220, 10_199.5] {
            let version = PrismVersion(id: "v", name: "Only", durationSeconds: duration)
            let library = PrismFakeLibrary.emby([heat], versions: ["local-heat": [version]])
            let resolution = try found(await resolve(sharedHeat, in: library))
            XCTAssertNil(resolution.runtimeDifference, "A copy of \(duration) s")
            XCTAssertFalse(resolution.hasRuntimeMismatch)
        }

        let differentCuts: [(duration: Double, difference: Double)] = [
            (10_179.5, 20.5), (10_221, 21), (12_000, 1_800),
        ]
        for (duration, difference) in differentCuts {
            let version = PrismVersion(id: "v", name: "Only", durationSeconds: duration)
            let library = PrismFakeLibrary.emby([heat], versions: ["local-heat": [version]])
            let resolution = try found(await resolve(sharedHeat, in: library))
            XCTAssertEqual(resolution.runtimeDifference, difference, "A copy of \(duration) s")
            XCTAssertTrue(resolution.hasRuntimeMismatch)
        }
    }

    func testTheClosestVersionIsStillReportedWhenItIsADifferentCut() async throws {
        let shortCut = PrismVersion(id: "v-short", name: "TV edit", durationSeconds: 8_000)
        let longCut = PrismVersion(id: "v-long", name: "Assembly", durationSeconds: 11_000)
        let library = PrismFakeLibrary.emby([heat], versions: ["local-heat": [shortCut, longCut]])

        let resolution = try found(await resolve(sharedHeat, in: library))

        XCTAssertEqual(resolution.version, longCut)
        XCTAssertEqual(resolution.runtimeDifference, 800)
    }

    func testWithoutVersionsTheTitleOwnRunningTimeIsCompared() async throws {
        var longer = heat
        longer.durationSeconds = 10_500
        let library = PrismFakeLibrary.silo([longer])

        let resolution = try found(await resolve(sharedHeat, in: library))

        XCTAssertNil(resolution.version)
        XCTAssertEqual(resolution.versions, [])
        XCTAssertEqual(resolution.runtimeDifference, 300)
    }

    func testWithoutASharedRunningTimeTheFirstVersionIsUsedAndNothingIsReported() async throws {
        var shared = sharedHeat
        shared.durationSeconds = nil
        let first = PrismVersion(id: "v-1", name: "First", durationSeconds: 9_600)
        let second = PrismVersion(id: "v-2", name: "Second", durationSeconds: 10_200)
        let library = PrismFakeLibrary.emby([heat], versions: ["local-heat": [first, second]])

        let resolution = try found(await resolve(shared, in: library))

        XCTAssertEqual(resolution.version, first)
        XCTAssertEqual(resolution.versions, [first, second])
        XCTAssertNil(resolution.runtimeDifference)
    }

    func testVersionsWithoutRunningTimesFallBackToTheFirstAndTheTitleRunningTime() async throws {
        let first = PrismVersion(id: "v-1", name: "First", durationSeconds: nil)
        let second = PrismVersion(id: "v-2", name: "Second", durationSeconds: 0)
        let library = PrismFakeLibrary.emby([heat], versions: ["local-heat": [first, second]])

        let resolution = try found(await resolve(sharedHeat, in: library))

        XCTAssertEqual(resolution.version, first)
        // The title itself runs as long as the shared copy.
        XCTAssertNil(resolution.runtimeDifference)
    }

    func testWhenVersionsCannotBeListedTheTitleStillResolvesWithNoVersion() async throws {
        let version = PrismVersion(id: "v", name: "Only", durationSeconds: 9_600)
        let library = PrismFakeLibrary.emby([heat], versions: ["local-heat": [version]], faults: [.versions])

        let resolution = try found(await resolve(sharedHeat, in: library))

        XCTAssertEqual(resolution.item, heat)
        XCTAssertEqual(resolution.matchedBy, .tmdb)
        XCTAssertNil(resolution.version)
        XCTAssertEqual(resolution.versions, [])
        XCTAssertNil(resolution.runtimeDifference, "Heat's own running time matches")
        XCTAssertTrue(library.calls.contains(.versions(itemID: "local-heat")))
    }

    func testAnEpisodeVersionIsChosenFromTheEpisodeNotTheSeries() async throws {
        let short = PrismVersion(id: "e-short", name: "Broadcast", durationSeconds: 2_600)
        let full = PrismVersion(id: "e-full", name: "Full", durationSeconds: 2_855)
        let library = PrismFakeLibrary.emby(
            [breakingBad], episodes: breakingBadEpisodes,
            versions: [
                "local-bb-s05e14": [short, full],
                "local-bb": [PrismVersion(id: "series", name: "Wrong", durationSeconds: 2_850)],
            ]
        )

        let resolution = try found(await resolve(sharedEpisode, in: library))

        XCTAssertEqual(resolution.version, full)
        XCTAssertEqual(resolution.versions, [short, full])
        XCTAssertNil(resolution.runtimeDifference)
        XCTAssertFalse(library.calls.contains(.versions(itemID: "local-bb")))
    }

    // MARK: Failures

    func testAFailingIDLookupIsAServerError() async {
        let library = PrismFakeLibrary.emby([heat], faults: [.index])

        let outcome = await resolve(sharedHeat, in: library)

        XCTAssertEqual(outcome, .unavailable(.serverError))
    }

    func testAFailingSearchIsAServerError() async {
        // Nothing in the index, so the search is needed, and it fails.
        let library = PrismFakeLibrary.jellyfin([heat], faults: [.search])

        let outcome = await resolve(sharedHeat, in: library)

        XCTAssertEqual(outcome, .unavailable(.serverError))
    }

    func testAFailingEpisodeLookupIsAServerError() async {
        let library = PrismFakeLibrary.emby([breakingBad], episodes: breakingBadEpisodes, faults: [.episode])

        let outcome = await resolve(sharedEpisode, in: library)

        XCTAssertEqual(outcome, .unavailable(.serverError))
    }

    func testAFailingSeriesSearchIsAServerError() async {
        let library = PrismFakeLibrary.silo(
            [series("local-bb", "Breaking Bad", year: 2008)], episodes: breakingBadEpisodes, faults: [.search]
        )

        let outcome = await resolve(sharedEpisode, in: library)

        XCTAssertEqual(outcome, .unavailable(.serverError))
    }

    func testAnEmptyLibraryIsNotInLibraryOnEveryServer() async {
        for library in [PrismFakeLibrary.silo(), PrismFakeLibrary.emby(), PrismFakeLibrary.jellyfin()] {
            let movieOutcome = await resolve(sharedHeat, in: library)
            let episodeOutcome = await resolve(sharedEpisode, in: library)
            XCTAssertEqual(movieOutcome, .notInLibrary)
            XCTAssertEqual(episodeOutcome, .notInLibrary)
        }
    }

    // MARK: Unresolvable and hostile titles

    func testAnUnresolvableTitleIsNotInLibraryAndNothingIsLookedUp() async {
        let unresolvable = [
            PrismTitle(mediaType: .movie, title: ""),
            PrismTitle(mediaType: .movie, title: " \u{0}\n "),
            // Only invalid IDs and no title.
            PrismTitle(mediaType: .movie, tmdbId: "abc", imdbId: "nm0000134", tvdbId: "0", title: ""),
            // An episode with nothing that names its series.
            PrismTitle(mediaType: .episode, seasonNumber: 1, episodeNumber: 1, title: "Pilot"),
        ]
        for shared in unresolvable {
            let library = PrismFakeLibrary.emby([heat, breakingBad], episodes: breakingBadEpisodes)
            let outcome = await resolve(shared, in: library)
            XCTAssertEqual(outcome, .notInLibrary)
            XCTAssertEqual(library.calls, [], "\(shared) should not reach the server")
        }
    }

    func testSharedValuesAreSanitisedBeforeTheyReachTheServer() async throws {
        // As a hostile or sloppy peer might send it.
        let shared = PrismTitle(
            mediaType: .movie, tmdbId: "949/../../admin", imdbId: " TT0113277 ", tvdbId: "5001?api_key=x",
            title: "Heat\u{0} ://evil.example/x?token=1", year: 1995
        )
        let library = PrismFakeLibrary(titles: [], index: .everyID, searchCarriesIDs: true)

        let outcome = await resolve(shared, in: library)

        XCTAssertEqual(outcome, .notInLibrary)
        XCTAssertEqual(library.calls, [
            .providerID(.movie, .imdb("tt0113277")),
            .named(.movie, "Heat"),
        ])
    }

    func testAnUnsanitisedIMDbIDStillFindsTheTitle() async throws {
        var shared = sharedHeat
        shared.tmdbId = nil
        shared.imdbId = "TT0113277"
        let library = PrismFakeLibrary(titles: [heat], index: .everyID, searchCarriesIDs: true)

        let resolution = try found(await resolve(shared, in: library))

        XCTAssertEqual(resolution.item, heat)
        XCTAssertEqual(resolution.matchedBy, .imdb)
    }

    // MARK: The rules on their own

    func testProviderIDValuesAndMatching() {
        XCTAssertEqual(PrismProviderID.tmdb("949").value, "949")
        XCTAssertEqual(PrismProviderID.imdb("tt0113277").value, "tt0113277")
        XCTAssertEqual(PrismProviderID.tvdb("5001").value, "5001")

        XCTAssertTrue(PrismProviderID.tmdb("949").matches(heat))
        XCTAssertFalse(PrismProviderID.tmdb("94").matches(heat))
        XCTAssertFalse(PrismProviderID.tmdb("9490").matches(heat))
        // A TMDb number is not a TVDb number.
        XCTAssertFalse(PrismProviderID.tvdb("949").matches(heat))
        XCTAssertFalse(PrismProviderID.tmdb("5001").matches(heat))
        XCTAssertTrue(PrismProviderID.imdb("TT0113277").matches(heat))
        XCTAssertTrue(PrismProviderID.tvdb("5001").matches(heat))
        XCTAssertFalse(PrismProviderID.tmdb("949").matches(movie("no-ids")))
        XCTAssertFalse(PrismProviderID.imdb("tt0113277").matches(movie("no-ids")))
    }

    func testConflicts() {
        let shared = PrismTitle(mediaType: .movie, tmdbId: "949", imdbId: "tt0113277", title: "Heat")

        XCTAssertFalse(PrismContentResolver.conflicts(heat, with: shared))
        XCTAssertFalse(PrismContentResolver.conflicts(movie("no-ids"), with: shared))
        XCTAssertFalse(PrismContentResolver.conflicts(movie("tvdb-only", tvdbId: "1"), with: shared))
        XCTAssertFalse(PrismContentResolver.conflicts(movie("caps", imdbId: "TT0113277"), with: shared))
        XCTAssertTrue(PrismContentResolver.conflicts(movie("other-tmdb", tmdbId: "950"), with: shared))
        XCTAssertTrue(PrismContentResolver.conflicts(movie("other-imdb", imdbId: "tt9999999"), with: shared))
        // One agreeing ID doesn't excuse another that disagrees.
        XCTAssertTrue(
            PrismContentResolver.conflicts(movie("mixed", tmdbId: "949", imdbId: "tt9999999"), with: shared)
        )
    }

    func testPreferred() {
        let early = movie("early", year: 1972)
        let late = movie("late", year: 1995)
        let undated = movie("undated", year: nil)

        XCTAssertNil(PrismContentResolver.preferred([], year: 1995))
        XCTAssertEqual(PrismContentResolver.preferred([early, late], year: nil), early)
        XCTAssertEqual(PrismContentResolver.preferred([early, late], year: 1995), late)
        XCTAssertEqual(PrismContentResolver.preferred([early, late], year: 1980), early)
        XCTAssertEqual(PrismContentResolver.preferred([undated, late], year: 2020), late)
        XCTAssertEqual(PrismContentResolver.preferred([undated], year: 2020), undated)
        // Equally near: the server's first.
        XCTAssertEqual(
            PrismContentResolver.preferred([movie("a", year: 1994), movie("b", year: 1996)], year: 1995)?.itemID,
            "a"
        )
    }

    func testBestNameMatch() {
        let heat1995 = movie("heat-1995", "Heat", year: 1995)
        let heat1972 = movie("heat-1972", "Heat", year: 1972)
        let heatSeries = series("heat-series", "Heat", year: 1995)

        XCTAssertEqual(
            PrismContentResolver.bestNameMatch([heat1972, heat1995], kind: .movie, name: "HEAT", year: 1995),
            heat1995
        )
        XCTAssertNil(PrismContentResolver.bestNameMatch([heat1972, heat1995], kind: .movie, name: "Heat", year: nil))
        XCTAssertEqual(
            PrismContentResolver.bestNameMatch([heat1995], kind: .movie, name: "Heat", year: nil), heat1995
        )
        XCTAssertNil(PrismContentResolver.bestNameMatch([heat1995], kind: .movie, name: "Heat", year: 2001))
        XCTAssertNil(PrismContentResolver.bestNameMatch([heat1995], kind: .movie, name: "Ronin", year: 1995))
        XCTAssertNil(PrismContentResolver.bestNameMatch([heatSeries], kind: .movie, name: "Heat", year: 1995))
        XCTAssertEqual(
            PrismContentResolver.bestNameMatch([heatSeries, heat1995], kind: .series, name: "Heat", year: 1995),
            heatSeries
        )
        // A name of punctuation only is no name.
        XCTAssertNil(PrismContentResolver.bestNameMatch([movie("x", "?!")], kind: .movie, name: "...", year: nil))
        XCTAssertNil(PrismContentResolver.bestNameMatch([], kind: .movie, name: "Heat", year: 1995))
    }

    func testClosestVersion() {
        let short = PrismVersion(id: "short", name: "Short", durationSeconds: 5_000)
        let long = PrismVersion(id: "long", name: "Long", durationSeconds: 7_000)
        let untimed = PrismVersion(id: "untimed", name: "Untimed", durationSeconds: nil)

        XCTAssertNil(PrismContentResolver.closestVersion([], to: 6_000))
        XCTAssertNil(PrismContentResolver.closestVersion([], to: nil))
        XCTAssertEqual(PrismContentResolver.closestVersion([short, long], to: 6_900), long)
        XCTAssertEqual(PrismContentResolver.closestVersion([short, long], to: 5_100), short)
        XCTAssertEqual(PrismContentResolver.closestVersion([long, short], to: 6_000), long, "A tie keeps the first")
        XCTAssertEqual(PrismContentResolver.closestVersion([untimed, long, short], to: 5_100), short)
        XCTAssertEqual(PrismContentResolver.closestVersion([untimed, long], to: nil), untimed)
        XCTAssertEqual(PrismContentResolver.closestVersion([long, short], to: 0), long)
        XCTAssertEqual(PrismContentResolver.closestVersion([untimed], to: 6_000), untimed)
    }

    func testRuntimeDifference() {
        XCTAssertNil(PrismContentResolver.runtimeDifference(local: 6_000, shared: 6_000))
        XCTAssertNil(PrismContentResolver.runtimeDifference(local: 6_020, shared: 6_000))
        XCTAssertNil(PrismContentResolver.runtimeDifference(local: 5_980, shared: 6_000))
        XCTAssertEqual(PrismContentResolver.runtimeDifference(local: 6_021, shared: 6_000), 21)
        XCTAssertEqual(PrismContentResolver.runtimeDifference(local: 5_000, shared: 6_000), 1_000)
        XCTAssertNil(PrismContentResolver.runtimeDifference(local: nil, shared: 6_000))
        XCTAssertNil(PrismContentResolver.runtimeDifference(local: 6_000, shared: nil))
        XCTAssertNil(PrismContentResolver.runtimeDifference(local: 0, shared: 6_000))
        XCTAssertNil(PrismContentResolver.runtimeDifference(local: 6_000, shared: 0))
    }
}
