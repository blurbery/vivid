import XCTest
@testable import Vivid

@MainActor
final class StudiosNetworksStoreTests: XCTestCase {
    private func item(_ id: String, _ title: String, year: Int, type: String = "movie", poster: String? = nil) throws -> BrowseItem {
        let posterField = poster.map { #","posterUrl":"\#($0)""# } ?? ""
        let json = #"{"contentId":"\#(id)","type":"\#(type)","title":"\#(title)","year":\#(year)\#(posterField)}"#
        return try JSONDecoder().decode(BrowseItem.self, from: Data(json.utf8))
    }

    private let siloPoster = "https://silo.example.com/api/v2/artwork/posters/a.webp?exp=1791000000&sig=0f1e2d"
    private let s3Poster = "https://bucket.s3.example.com/posters/a.jpg?X-Amz-Algorithm=AWS4-HMAC-SHA256"
        + "&X-Amz-Credential=key%2F20261007%2Fus-east-1%2Fs3%2Faws4_request&X-Amz-Date=20261007T120000Z"
        + "&X-Amz-Expires=14400&X-Amz-SignedHeaders=host&X-Amz-Signature=abc123"
    private let embyPoster = "https://emby.example.com/Items/42/Images/Primary?tag=abc&maxWidth=780&quality=90"

    private func discover(id: Int, title: String? = nil, name: String? = nil, date: String) throws -> TVTMDbStore.DiscoverPage.Result {
        var fields = [#""id":\#(id)"#]
        if let title { fields.append(#""title":"\#(title)","release_date":"\#(date)""#) }
        if let name { fields.append(#""name":"\#(name)","first_air_date":"\#(date)""#) }
        let json = "{\(fields.joined(separator: ","))}"
        return try JSONDecoder().decode(TVTMDbStore.DiscoverPage.Result.self, from: Data(json.utf8))
    }

    func testTitleKeyIgnoresCaseAccentsAndPunctuation() {
        XCTAssertEqual(
            StudiosNetworksStore.titleKey("Amélie", year: 2001),
            StudiosNetworksStore.titleKey("AMELIE", year: 2001)
        )
        XCTAssertEqual(
            StudiosNetworksStore.titleKey("Spider-Man: No Way Home", year: 2021),
            StudiosNetworksStore.titleKey("Spider Man No Way Home", year: 2021)
        )
        XCTAssertNotEqual(
            StudiosNetworksStore.titleKey("Dune", year: 1984),
            StudiosNetworksStore.titleKey("Dune", year: 2021)
        )
    }

    func testLookupPrefersTMDbIDThenExactTitleAndYear() throws {
        let byID = try item("a", "Something Else", year: 1999)
        let byTitle = try item("b", "Inside Out", year: 2015)
        let index = [
            "550": byID,
            StudiosNetworksStore.titleKey("Inside Out", year: 2015): byTitle,
        ]
        XCTAssertEqual(StudiosNetworksStore.lookup(try discover(id: 550, title: "Fight Club", date: "1999-10-15"), in: index)?.contentId, "a")
        XCTAssertEqual(StudiosNetworksStore.lookup(try discover(id: 1, title: "Inside Out", date: "2015-06-19"), in: index)?.contentId, "b")
        XCTAssertEqual(StudiosNetworksStore.lookup(try discover(id: 2, name: "Inside Out", date: "2015-01-01"), in: index)?.contentId, "b")
    }

    func testLookupRejectsAYearEitherSide() throws {
        let index = [StudiosNetworksStore.titleKey("The Scandal", year: 2026): try item("s", "The Scandal", year: 2026)]
        XCTAssertNil(StudiosNetworksStore.lookup(try discover(id: 9, name: "The Scandal", date: "2025-03-01"), in: index))
        XCTAssertNil(StudiosNetworksStore.lookup(try discover(id: 9, name: "The Scandal", date: "2027-03-01"), in: index))
    }

    func testNetworkPagesUseRecentTitlesSeriesFirst() throws {
        let brand = StudiosNetworksStore.catalogue.first { $0.id == "netflix" }
        var result = StudioNetworkResult()
        result.series = try (0..<8).map { try item("old\($0)", "Old \($0)", year: 2010, type: "series") }
        result.recentSeries = try (0..<7).map { try item("new\($0)", "New \($0)", year: 2026, type: "series") }
        result.recentMovies = try (0..<6).map { try item("m\($0)", "Movie \($0)", year: 2026) }
        let rows = StudiosNetworksStore.pageRows(for: brand, result: result)
        XCTAssertEqual(rows.map(\.title), ["Popular TV Shows", "Popular Movies"])
        XCTAssertEqual(rows.first?.items.first?.contentId, "new0")
    }

    func testStudioPagesUseAllTimeTitlesMoviesFirst() throws {
        let brand = StudiosNetworksStore.catalogue.first { $0.id == "pixar" }
        var result = StudioNetworkResult()
        result.movies = try (0..<25).map { try item("m\($0)", "Movie \($0)", year: 2000 + $0) }
        result.recentMovies = try (0..<2).map { try item("r\($0)", "Recent \($0)", year: 2026) }
        let rows = StudiosNetworksStore.pageRows(for: brand, result: result)
        XCTAssertEqual(rows.map(\.title), ["Popular Movies"])
        XCTAssertEqual(rows.first?.items.count, StudiosNetworksStore.rowLimit)
        XCTAssertEqual(rows.first?.items.first?.contentId, "m0")
    }

    func testNetworkRowsFallBackToAllTimeWhenTheYearIsThin() throws {
        let brand = StudiosNetworksStore.catalogue.first { $0.id == "appletv" }
        var result = StudioNetworkResult()
        result.recentMovies = try (0..<5).map { try item("r\($0)", "Recent \($0)", year: 2026) }
        result.movies = try (0..<12).map { try item("a\($0)", "All \($0)", year: 2020) }
        let rows = StudiosNetworksStore.pageRows(for: brand, result: result)
        XCTAssertEqual(rows.map(\.title), ["Popular Movies"])
        XCTAssertEqual(rows.first?.items.first?.contentId, "a0")
    }

    func testRowsBelowTheMinimumAreHidden() throws {
        let brand = StudiosNetworksStore.catalogue.first { $0.id == "hbo" }
        var result = StudioNetworkResult()
        result.recentSeries = try (0..<(StudiosNetworksStore.minimumCount - 1)).map {
            try item("s\($0)", "Show \($0)", year: 2026, type: "series")
        }
        XCTAssertTrue(StudiosNetworksStore.pageRows(for: brand, result: result).isEmpty)
    }

    func testTrendingTitlesLeadTheRowAndPopularFillsIt() throws {
        let brand = StudiosNetworksStore.catalogue.first { $0.id == "netflix" }
        var result = StudioNetworkResult()
        result.recentSeries = try (0..<7).map { try item("new\($0)", "New \($0)", year: 2026, type: "series") }
        result.trendingSeries = [try item("new3", "New 3", year: 2026, type: "series"), try item("t0", "Trending", year: 2026, type: "series")]
        result.leftOutOfRows = ["new1"]
        let ids = StudiosNetworksStore.pageRows(for: brand, result: result).first?.items.map(\.contentId)
        XCTAssertEqual(ids, ["new3", "t0", "new0", "new2", "new4", "new5", "new6"])
    }

    func testTrendingTitlesAreTheBrandsOwnInTrendingOrder() throws {
        func match(_ id: String, genres: String = "[18]", language: String = "en") throws -> StudiosNetworksStore.TrendingMatch {
            let json = #"{"id":1,"genre_ids":\#(genres),"original_language":"\#(language)"}"#
            let result = try JSONDecoder().decode(TVTMDbStore.DiscoverPage.Result.self, from: Data(json.utf8))
            return StudiosNetworksStore.TrendingMatch(item: try item(id, id, year: 2026, type: "series"), result: result)
        }
        let matches = try [match("other"), match("talk", genres: "[10767]"), match("mine1"),
                           match("anime", genres: "[16]", language: "ja"), match("mine2")]
        let mine: Set<String> = ["talk", "mine1", "anime", "mine2"]
        XCTAssertEqual(StudiosNetworksStore.trendingTitles(matches, brandTitles: mine, keepsAnime: false).map(\.contentId),
                       ["mine1", "mine2"])
        XCTAssertEqual(StudiosNetworksStore.trendingTitles(matches, brandTitles: mine, keepsAnime: true).map(\.contentId),
                       ["mine1", "anime", "mine2"])
        let many = try (0..<30).map { try match("m\($0)") }
        let first = StudiosNetworksStore.trendingTitles(many, brandTitles: Set(many.map(\.item.contentId)), keepsAnime: false)
        XCTAssertEqual(first.map(\.contentId), (0..<StudiosNetworksStore.rowLimit).map { "m\($0)" })
    }

    func testPopularRowsLeaveOutTalkShowsAndAnimeUnlessTheBrandKeepsIt() throws {
        func result(_ fields: String) throws -> TVTMDbStore.DiscoverPage.Result {
            try JSONDecoder().decode(TVTMDbStore.DiscoverPage.Result.self, from: Data(#"{"id":1,\#(fields)}"#.utf8))
        }
        let talk = try result(#""genre_ids":[10767,35],"original_language":"en""#)
        let anime = try result(#""genre_ids":[16,18],"original_language":"ja""#)
        let madeInJapan = try result(#""genre_ids":[16,10759],"original_language":"en","origin_country":["JP","US"]"#)
        let cartoon = try result(#""genre_ids":[16,35],"original_language":"en","origin_country":["US"]"#)
        let drama = try result(#""genre_ids":[18],"original_language":"ja""#)
        XCTAssertFalse(StudiosNetworksStore.showsInPopularRows(talk, keepsAnime: false))
        XCTAssertFalse(StudiosNetworksStore.showsInPopularRows(talk, keepsAnime: true))
        XCTAssertFalse(StudiosNetworksStore.showsInPopularRows(anime, keepsAnime: false))
        XCTAssertTrue(StudiosNetworksStore.showsInPopularRows(anime, keepsAnime: true))
        XCTAssertFalse(StudiosNetworksStore.showsInPopularRows(madeInJapan, keepsAnime: false))
        XCTAssertTrue(StudiosNetworksStore.showsInPopularRows(cartoon, keepsAnime: false))
        XCTAssertTrue(StudiosNetworksStore.showsInPopularRows(drama, keepsAnime: false))
        XCTAssertEqual(StudiosNetworksStore.catalogue.filter(\.keepsAnime).map(\.id), ["crunchyroll", "ghibli"])
    }

    func testAutomaticPicksRankByUncappedMatchCount() {
        let picks = StudiosNetworksStore.automaticPicks(counts: [
            "netflix": 163, "hbo": 165, "disneyplus": 164, "marvel": 115, "appletv": 150, "pixar": 68, "ghibli": 20,
        ])
        XCTAssertEqual(picks, ["hbo", "disneyplus", "netflix", "appletv", "marvel", "pixar", "ghibli"])
    }

    func testAutomaticPicksStopAtTwenty() {
        let counts = Dictionary(uniqueKeysWithValues: StudiosNetworksStore.catalogue.enumerated().map { ($1.id, 100 + $0) })
        XCTAssertGreaterThan(StudiosNetworksStore.catalogue.count, StudiosNetworksStore.maxPicks)
        let picks = StudiosNetworksStore.automaticPicks(counts: counts)
        XCTAssertEqual(picks.count, 20)
        XCTAssertEqual(picks.first, StudiosNetworksStore.catalogue.last?.id, "Most matches first")
    }

    func testAutomaticPicksKeepCatalogueOrderForTiesAndSkipSmallBrands() {
        let picks = StudiosNetworksStore.automaticPicks(counts: ["pixar": 40, "netflix": 40, "a24": 40, "hulu": 3])
        XCTAssertEqual(picks, ["netflix", "pixar", "a24"])
    }

    func testFilledTopsUpOlderChoicesToSixKeepingTheirOrder() {
        let counts = ["netflix": 163, "hbo": 165, "disneyplus": 164, "marvel": 115, "appletv": 150, "pixar": 68, "ghibli": 20]
        XCTAssertEqual(StudiosNetworksStore.filled(["marvel", "netflix", "ghibli"], counts: counts),
                       ["marvel", "netflix", "ghibli", "hbo", "disneyplus", "appletv"])
        // Ineligible brands drop out before topping up.
        XCTAssertEqual(StudiosNetworksStore.filled(["hulu", "pixar"], counts: counts),
                       ["pixar", "hbo", "disneyplus", "netflix", "appletv", "marvel"])
    }

    func testFilledKeepsSixToTwentyChoicesExactly() {
        let ids = StudiosNetworksStore.catalogue.map(\.id)
        let counts = Dictionary(uniqueKeysWithValues: ids.map { ($0, 50) })
        let eight = Array(ids.suffix(8).reversed())
        XCTAssertEqual(StudiosNetworksStore.filled(eight, counts: counts), eight, "No top-up past six")
        XCTAssertEqual(StudiosNetworksStore.filled(Array(ids.prefix(6)), counts: counts), Array(ids.prefix(6)))
        XCTAssertEqual(StudiosNetworksStore.filled(ids, counts: counts), Array(ids.prefix(20)), "At most 20")
    }

    func testResultCountIsTheUncappedMatchCount() {
        var result = StudioNetworkResult()
        result.matchCount = 150
        XCTAssertEqual(result.count, 150)
    }

    func testArtworkExpiryReadsEverySignedSiloArtworkURL() {
        XCTAssertEqual(SiloAPICompatibility.artworkExpiry(siloPoster), Date(timeIntervalSince1970: 1_791_000_000))
        XCTAssertEqual(
            SiloAPICompatibility.artworkExpiry("/api/v2/artwork/posters/a.webp?exp=1791000000&sig=0f1e2d"),
            Date(timeIntervalSince1970: 1_791_000_000)
        )
        // Signed at 12:00 UTC for four hours.
        XCTAssertEqual(SiloAPICompatibility.artworkExpiry(s3Poster), Date(timeIntervalSince1970: 1_791_388_800))
        // Issued at 12:00 UTC, with Silo's default three-hour token.
        XCTAssertEqual(
            SiloAPICompatibility.artworkExpiry("https://cdn.example.com/posters/a.webp?verify=1791374400-q1w2e3%2Br4%3D"),
            Date(timeIntervalSince1970: 1_791_385_200)
        )
    }

    func testArtworkExpiryIgnoresUnsignedURLs() {
        XCTAssertNil(SiloAPICompatibility.artworkExpiry(embyPoster))
        XCTAssertNil(SiloAPICompatibility.artworkExpiry("https://cdn.example.com/posters/a.webp"))
        XCTAssertNil(SiloAPICompatibility.artworkExpiry("https://cdn.example.com/a.webp?exp=1791000000"))
        XCTAssertNil(SiloAPICompatibility.artworkExpiry("https://cdn.example.com/a.jpg?X-Amz-Date=20261007T120000Z&X-Amz-Expires=14400"))
        XCTAssertNil(SiloAPICompatibility.artworkExpiry("https://silo.example.com/a.webp?exp=soon&sig=0f1e2d"))
        XCTAssertNil(SiloAPICompatibility.artworkExpiry("https://silo.example.com/a.webp?exp=nan&sig=0f1e2d"))
        XCTAssertNil(SiloAPICompatibility.artworkExpiry("https://silo.example.com/a.webp?exp=inf&sig=0f1e2d"))
        XCTAssertNil(SiloAPICompatibility.artworkExpiry(s3Poster.replacingOccurrences(of: "X-Amz-Expires=14400", with: "X-Amz-Expires=nan")))
        XCTAssertNil(SiloAPICompatibility.artworkExpiry("https://cdn.example.com/a.webp?verify=nan-q1w2e3"))
        XCTAssertNil(SiloAPICompatibility.artworkExpiry("https://cdn.example.com/a.webp?verify=1791374400"))
        XCTAssertNil(SiloAPICompatibility.artworkExpiry("https://cdn.example.com/a.webp?verify=1791374400-"))
        XCTAssertNil(SiloAPICompatibility.artworkExpiry(""))
    }

    func testRootRelativeSiloArtworkKeepsItsExpiry() throws {
        let server = try XCTUnwrap(URL(string: "https://silo.example.com"))
        let url = try XCTUnwrap(SiloAPICompatibility.artworkURL("/api/v2/artwork/posters/a.webp?exp=1791000000&sig=0f1e2d", relativeTo: server))
        XCTAssertEqual(SiloAPICompatibility.artworkExpiry(url.absoluteString), Date(timeIntervalSince1970: 1_791_000_000))
    }

    func testOnlyPostersAboutToExpireTakeFreshLinks() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        XCTAssertFalse(StudiosNetworksStore.artworkHasLapsed(expiresAt: nil, now: now), "Unsigned, Emby and Jellyfin posters")
        XCTAssertFalse(StudiosNetworksStore.artworkHasLapsed(expiresAt: now.addingTimeInterval(2 * 60 * 60), now: now))
        XCTAssertTrue(StudiosNetworksStore.artworkHasLapsed(expiresAt: now.addingTimeInterval(5 * 60), now: now))
        XCTAssertTrue(StudiosNetworksStore.artworkHasLapsed(expiresAt: now.addingTimeInterval(-60), now: now))
    }

    func testResultsArtworkExpiryIsTheEarliestSignedPoster() throws {
        let items = [
            try item("a", "A", year: 2020, poster: siloPoster),
            try item("b", "B", year: 2020, poster: s3Poster),
            try item("c", "C", year: 2020, poster: embyPoster),
            try item("d", "D", year: 2020),
        ]
        XCTAssertEqual(StudiosNetworksStore.artworkExpiry(of: items), Date(timeIntervalSince1970: 1_791_000_000))
        XCTAssertNil(StudiosNetworksStore.artworkExpiry(of: Array(items.suffix(2))))
    }

    func testReplacingArtworkSwapsTitlesByIDAndDropsRemovedOnesFromTheCount() throws {
        var result = StudioNetworkResult()
        result.movies = [try item("a", "A", year: 2020, poster: siloPoster), try item("gone", "Gone", year: 2020, poster: siloPoster)]
        result.allIDs = result.movies.map(\.contentId)
        result.series = [try item("s", "S", year: 2021, type: "series", poster: siloPoster)]
        result.matchCount = 3
        let fresh = [
            try item("a", "A", year: 2020, poster: "https://silo.example.com/api/v2/artwork/a.webp?exp=1791100000&sig=1"),
            try item("s", "S", year: 2021, type: "series", poster: "https://silo.example.com/api/v2/artwork/s.webp?exp=1791100000&sig=2"),
        ]
        let current = Dictionary(uniqueKeysWithValues: fresh.map { ($0.contentId, $0) })
        let refreshed = try XCTUnwrap(StudiosNetworksStore.replacingArtwork(in: ["pixar": result], with: current, tagged: [:])["pixar"])
        XCTAssertEqual(refreshed.movies.map(\.contentId), ["a"])
        XCTAssertEqual(refreshed.allIDs, ["a", "s"])
        XCTAssertEqual(refreshed.movies.first?.posterUrl, fresh[0].posterUrl)
        XCTAssertEqual(refreshed.series.first?.posterUrl, fresh[1].posterUrl)
        XCTAssertEqual(refreshed.matchCount, 2)
        XCTAssertEqual(StudiosNetworksStore.artworkExpiry(of: refreshed.items), Date(timeIntervalSince1970: 1_791_100_000))
    }

    func testReplacingArtworkAddsTitlesTheServerNowTags() throws {
        var result = StudioNetworkResult()
        result.series = [try item("s", "S", year: 2021, type: "series")]
        result.allIDs = result.series.map(\.contentId)
        result.matchCount = 1
        let current = Dictionary(uniqueKeysWithValues: result.series.map { ($0.contentId, $0) })
        let refreshed = try XCTUnwrap(StudiosNetworksStore.replacingArtwork(
            in: ["netflix": result], with: current, tagged: ["netflix": ["new"]]
        )["netflix"])
        XCTAssertEqual(refreshed.allIDs, ["new", "s"])
        XCTAssertEqual(refreshed.matchCount, 2)
    }

    func testArtworkLinksKeepEveryTitleReadAndTheEarliestExpiry() throws {
        let fresher = "https://silo.example.com/api/v2/artwork/b.webp?exp=1791200000&sig=2"
        var movies = StudioArtworkLinks()
        movies.note(try item("a", "A", year: 2020, poster: siloPoster))
        movies.note(try item("e", "E", year: 2020, poster: embyPoster))
        movies.note(try item("u", "U", year: 2020))
        var series = StudioArtworkLinks()
        series.note(try item("s", "S", year: 2021, type: "series", poster: fresher))
        movies.merge(series)
        XCTAssertEqual(Set(movies.links.keys), ["a", "e", "u", "s"])
        XCTAssertEqual(movies.earliestExpiry, Date(timeIntervalSince1970: 1_791_000_000), "only signed posters have an expiry")
        XCTAssertEqual(movies.applied(to: try item("s", "S", year: 2021, type: "series", poster: siloPoster)).posterUrl, fresher)
        let unsigned = try item("e", "E", year: 2020, poster: embyPoster)
        XCTAssertEqual(movies.applied(to: unsigned), unsigned)
        // A title that never had signed artwork keeps the links it was saved
        // with, whatever the read brought.
        let otherUnsigned = try item("e", "E", year: 2020, poster: embyPoster + "&v=2")
        XCTAssertEqual(movies.applied(to: otherUnsigned), otherUnsigned)
        let neverHad = try item("u", "U", year: 2020, poster: embyPoster)
        XCTAssertEqual(movies.applied(to: neverHad), neverHad)
        // Saved for a relaunch and read back unchanged.
        movies.librarySavedAt = "1790000000.0"
        let decoded = try JSONDecoder().decode(StudioArtworkLinks.self, from: JSONEncoder().encode(movies))
        XCTAssertEqual(decoded, movies)
    }

    /// A saved title whose signed link has lapsed takes whatever the server
    /// has for it now, signed or not, or nothing when the artwork is gone.
    /// Its expired link is never left in place, which would leave the poster
    /// broken and the refresh counted as stalled.
    func testALapsedSignedLinkIsReplacedByAnUnsignedOrRemovedOne() throws {
        var links = StudioArtworkLinks()
        links.note(try item("now-unsigned", "A", year: 2020, poster: embyPoster))
        links.note(try item("now-gone", "B", year: 2020))
        links.settleExpiry()
        XCTAssertNil(links.earliestExpiry)
        let savedUnsigned = try item("now-unsigned", "A", year: 2020, poster: siloPoster)
        let savedGone = try item("now-gone", "B", year: 2020, poster: siloPoster)
        XCTAssertEqual(links.applied(to: savedUnsigned).posterUrl, embyPoster)
        XCTAssertNil(links.applied(to: savedGone).posterUrl)
        // A title the read didn't reach keeps its link.
        let unseen = try item("unseen", "C", year: 2020, poster: siloPoster)
        XCTAssertEqual(links.applied(to: unseen), unseen)

        var result = StudioNetworkResult()
        result.movies = [savedUnsigned, savedGone, unseen]
        result.allIDs = ["now-unsigned", "now-gone", "unseen"]
        result.matchCount = 3
        let refreshed = try XCTUnwrap(StudiosNetworksStore.withArtwork(links, in: ["pixar": result])["pixar"])
        XCTAssertEqual(refreshed.movies.map(\.posterUrl), [embyPoster, nil, siloPoster])
        // Saved for a relaunch and read back unchanged.
        let decoded = try JSONDecoder().decode(StudioArtworkLinks.self, from: JSONEncoder().encode(links))
        XCTAssertEqual(decoded, links)
    }

    func testFormerlySignedRowsFollowLaterUnsignedChangesAndRemovals() throws {
        let signed = try item("a", "A", year: 2020, poster: siloPoster)
        let other = try item("b", "B", year: 2020, poster: s3Poster)
        let unsigned = try item("c", "C", year: 2020, poster: embyPoster)
        var result = StudioNetworkResult()
        result.movies = [signed, other, unsigned]
        result.trendingMovies = [signed]
        var rows = ["pixar": result]
        for poster in [embyPoster, embyPoster + "&v=2", nil, embyPoster] {
            var links = StudioArtworkLinks()
            links.note(try item("a", "A", year: 2020, poster: poster))
            links.note(other)
            links.note(try item("c", "C", year: 2020))
            rows = StudiosNetworksStore.withArtwork(links, in: rows)
            let refreshed = try XCTUnwrap(rows["pixar"])
            XCTAssertEqual(refreshed.movies.map(\.posterUrl), [poster, s3Poster, embyPoster])
            XCTAssertEqual(refreshed.trendingMovies?.first?.posterUrl, links.applied(to: signed).posterUrl)
            if poster == embyPoster {
                // A failed rematch leaves these interim rows on screen until
                // the next poster refresh, still using the same library.
                let current = Dictionary(uniqueKeysWithValues: refreshed.movies.map { ($0.contentId, $0) })
                rows = StudiosNetworksStore.replacingArtwork(in: rows, with: current, tagged: [:], reusingLibrary: true)
                let replaced = StudiosNetworksStore.replacingArtwork(in: rows, with: current, tagged: [:])
                XCTAssertNil(replaced["pixar"]?.formerlySignedArtwork)
            }
            // Saved rows can outlive the in-memory links of a large library.
            rows = try JSONDecoder().decode([String: StudioNetworkResult].self, from: JSONEncoder().encode(rows))
        }
    }

    func testFailedTrendingReadKeepsArtworkHistoryOnlyForRetainedTitles() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let library = try StudioLibraryDatabase(url: url, writable: true)
        defer { library.close() }
        let movie = try item("a", "A", year: 2020, poster: siloPoster)
        let series = try item("b", "B", year: 2020, type: "series", poster: s3Poster)
        let unsigned = try item("c", "C", year: 2020, poster: embyPoster)
        var result = StudioNetworkResult()
        result.trendingMovies = [movie, unsigned]
        result.trendingSeries = [series]
        var links = StudioArtworkLinks()
        for id in ["a", "b"] { links.note(try item(id, id, year: 2020, poster: embyPoster)) }
        let previous = StudiosNetworksStore.withArtwork(links, in: ["pixar": result])
        for moviesFailed in [true, false] {
            let trending = StudiosNetworksStore.TrendingLists(series: moviesFailed ? [] : nil, movies: moviesFailed ? nil : [])
            let rows = await StudiosNetworksStore.matched(["pixar": .init()], trending: trending,
                                                          previous: previous, library: library)
            let retained = try XCTUnwrap(rows["pixar"])
            XCTAssertEqual(retained.formerlySignedArtwork, [moviesFailed ? "a" : "b"])
            var removed = StudioArtworkLinks()
            for id in ["a", "b", "c"] { removed.note(try item(id, id, year: 2020)) }
            let refreshed = try XCTUnwrap(StudiosNetworksStore.withArtwork(removed, in: rows)["pixar"])
            XCTAssertEqual(refreshed.trendingMovies?.map(\.posterUrl), moviesFailed ? [nil, embyPoster] : [])
            XCTAssertEqual(refreshed.trendingSeries?.map(\.posterUrl), moviesFailed ? [] : [nil])
        }
    }

    func testRefreshKeepsMissedLinksAndTheirExpiryOnlyForTheSameLibrary() throws {
        let saved = try item("a", "A", year: 2020, poster: siloPoster)
        var previous = StudioArtworkLinks()
        previous.librarySavedAt = "1"
        previous.note(try item("a", "A", year: 2020, poster: s3Poster))
        previous.note(try item("b", "B", year: 2020, poster: siloPoster))
        previous.note(try item("c", "C", year: 2020, poster: siloPoster))
        var incoming = StudioArtworkLinks()
        incoming.librarySavedAt = "1"
        incoming.note(try item("b", "B", year: 2020))
        incoming.note(try item("c", "C", year: 2020, poster: embyPoster))
        var newerLibrary = incoming
        newerLibrary.librarySavedAt = "2"
        newerLibrary.retainMissing(from: previous)
        XCTAssertNil(newerLibrary.links["a"])
        XCTAssertNil(newerLibrary.earliestExpiry)

        incoming.retainMissing(from: previous)
        XCTAssertEqual(incoming.applied(to: saved).posterUrl, s3Poster)
        XCTAssertEqual(incoming.earliestExpiry, SiloAPICompatibility.artworkExpiry(s3Poster))
        XCTAssertNil(incoming.applied(to: try item("b", "B", year: 2020, poster: siloPoster)).posterUrl)
        XCTAssertEqual(incoming.links["c"]?.poster, embyPoster)
    }

    func testMissedPosterInsideRefreshLeadDoesNotStallFreshLinks() throws {
        let now = Date(timeIntervalSince1970: 1_790_999_700)
        let saved = try item("a", "A", year: 2020, poster: s3Poster)
        var previous = StudioArtworkLinks()
        previous.librarySavedAt = "1"
        previous.note(try item("a", "A", year: 2020, poster: siloPoster))
        var incoming = StudioArtworkLinks()
        incoming.librarySavedAt = "1"
        incoming.note(try item("b", "B", year: 2020, poster: s3Poster))
        incoming.retainMissing(from: previous)

        XCTAssertEqual(incoming.applied(to: saved).posterUrl, siloPoster)
        XCTAssertTrue(StudiosNetworksStore.artworkHasLapsed(expiresAt: incoming.earliestExpiry, now: now))
        XCTAssertEqual(incoming.refreshExpiry, SiloAPICompatibility.artworkExpiry(s3Poster))
        let stalled = StudiosNetworksStore.artworkHasLapsed(expiresAt: incoming.refreshExpiry, now: now)
        XCTAssertFalse(stalled)
        XCTAssertFalse(StudiosNetworksStore.artworkCooldownPersists(
            stalled: stalled, linkCount: StudiosNetworksStore.maxSavedArtworkLinks + 1, saved: false
        ))
        let restored = try JSONDecoder().decode(StudioArtworkLinks.self, from: JSONEncoder().encode(incoming))
        XCTAssertEqual(restored.refreshExpiry, incoming.refreshExpiry)
    }

    func testProfileRemovalBetweenEncodingAndPublicationDiscardsPosterRefresh() async throws {
        let scope = StudiosNetworksStore.Scope(server: UUID().uuidString, profile: "test")
        let url = try XCTUnwrap(scope.cacheURL("artwork"))
        defer { try? FileManager.default.removeItem(at: url) }
        var links = StudioArtworkLinks()
        links.note(try item("a", "A", year: 2020, poster: siloPoster))
        let write = StudiosNetworksStore.CacheWrite(scope)
        let first = await StudiosNetworksStore.saveArtwork(links, write)
        XCTAssertTrue(first)
        let saved = await StudiosNetworksStore.saveArtwork(links, write) {
            StudiosNetworksStore.removeCache(server: scope.server, profile: scope.profile)
        }
        XCTAssertFalse(saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let results = try XCTUnwrap(scope.cacheURL("results"))
        XCTAssertThrowsError(try JSONPieceWriter.write(to: results, protecting: write) { _ in
            XCTFail("An invalidated refresh should not start another results file")
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: results.path))
        let next = await StudiosNetworksStore.saveArtwork(links, .init(scope))
        XCTAssertTrue(next)
        await StudiosNetworksStore.saveArtwork(nil, write)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testLargeLibrariesRefreshPostersStraightAfterARelaunch() {
        let most = StudiosNetworksStore.maxSavedArtworkLinks
        XCTAssertEqual(most, 5_000)
        XCTAssertTrue(StudiosNetworksStore.savesArtworkLinks(count: most))
        XCTAssertFalse(StudiosNetworksStore.savesArtworkLinks(count: most + 1), "Too many to be a small write")
        XCTAssertFalse(StudiosNetworksStore.savesArtworkLinks(count: 0))
        // Saved links serve the next launch, so its cooldown still holds.
        XCTAssertTrue(StudiosNetworksStore.artworkCooldownPersists(stalled: false, linkCount: most, saved: true))
        // Links the next launch can't restore, too many to save or a save
        // that failed, would leave it waiting out the cooldown on the
        // library file's expired ones.
        XCTAssertFalse(StudiosNetworksStore.artworkCooldownPersists(stalled: false, linkCount: most + 1, saved: false))
        XCTAssertFalse(StudiosNetworksStore.artworkCooldownPersists(stalled: false, linkCount: 10, saved: false))
        // A refresh that brought no signed links wouldn't bring any on the
        // next launch either.
        XCTAssertTrue(StudiosNetworksStore.artworkCooldownPersists(stalled: false, linkCount: 0, saved: false))
        // A stalled refresh waits its three hours whatever it brought.
        XCTAssertTrue(StudiosNetworksStore.artworkCooldownPersists(stalled: true, linkCount: most + 1, saved: false))
        XCTAssertTrue(StudiosNetworksStore.artworkCooldownPersists(stalled: true, linkCount: 0, saved: false))
    }

    func testATitleReadTwiceKeepsOnlyItsLaterLinksExpiry() throws {
        let soon = "https://silo.example.com/api/v2/artwork/a.webp?exp=1790000600&sig=1"
        let later = "https://silo.example.com/api/v2/artwork/a.webp?exp=1790007200&sig=2"
        var links = StudioArtworkLinks()
        links.note(try item("a", "A", year: 2020, poster: soon))
        links.note(try item("a", "A", year: 2020, poster: later))
        links.settleExpiry()
        XCTAssertEqual(links.refreshExpiry, Date(timeIntervalSince1970: 1_790_007_200))
        XCTAssertEqual(links.links["a"]?.poster, later)
        XCTAssertEqual(links.earliestExpiry, Date(timeIntervalSince1970: 1_790_007_200),
                       "The link it no longer holds doesn't count")
    }

    func testWithArtworkSwapsLinksAndKeepsEveryTitle() throws {
        let fresher = "https://silo.example.com/api/v2/artwork/a.webp?exp=1791100000&sig=1"
        var result = StudioNetworkResult()
        result.movies = [try item("a", "A", year: 2020, poster: siloPoster), try item("unseen", "Unseen", year: 2020, poster: siloPoster)]
        result.series = [try item("s", "S", year: 2021, type: "series", poster: embyPoster)]
        result.trendingMovies = [try item("a", "A", year: 2020, poster: siloPoster)]
        result.allIDs = ["a", "unseen", "s", "grid"]
        result.matchCount = 4
        var links = StudioArtworkLinks()
        links.note(try item("a", "A", year: 2020, poster: fresher))
        let refreshed = try XCTUnwrap(StudiosNetworksStore.withArtwork(links, in: ["pixar": result])["pixar"])
        XCTAssertEqual(refreshed.movies.map(\.posterUrl), [fresher, siloPoster])
        XCTAssertEqual(refreshed.trendingMovies?.first?.posterUrl, fresher)
        XCTAssertEqual(refreshed.series.first?.posterUrl, embyPoster)
        // Which titles a brand holds is left to the daily refresh.
        XCTAssertEqual(refreshed.allIDs, result.allIDs)
        XCTAssertEqual(refreshed.matchCount, 4)
    }

    private func tagged(_ id: String, type: String = "series", networks: [String]? = nil, studios: [String]? = nil,
                        genres: [String]? = nil, addedAt: String? = nil, releaseDate: String? = nil,
                        title: String? = nil) throws -> BrowseItem {
        var fields: [String: Any] = ["contentId": id, "type": type, "title": title ?? id]
        fields["networks"] = networks
        fields["studios"] = studios
        fields["genres"] = genres
        fields["addedAt"] = addedAt
        fields["releaseDate"] = releaseDate
        return try JSONDecoder().decode(BrowseItem.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    func testServerTagsMatchWholeNamesIgnoringCaseAndSpaces() throws {
        let matcher = StudiosNetworksStore.tagMatcher
        XCTAssertEqual(matcher.brandIDs(for: try tagged("a", networks: [" netflix "])), ["netflix"])
        XCTAssertEqual(matcher.brandIDs(for: try tagged("b", networks: ["Disney Channel", "Disney XD"])), [])
        XCTAssertEqual(matcher.brandIDs(for: try tagged("c", networks: ["Apple TV+"])), ["appletv"])
        XCTAssertEqual(matcher.brandIDs(for: try tagged("d", networks: ["Paramount+ with Showtime"])), ["paramountplus"])
        XCTAssertEqual(matcher.brandIDs(for: try tagged("e", networks: ["Stanley"])), [])
    }

    func testBritBoxCountsBBCAndITVSeries() throws {
        let matcher = StudiosNetworksStore.tagMatcher
        XCTAssertEqual(matcher.brandIDs(for: try tagged("a", networks: ["BBC One"])), ["britbox"])
        XCTAssertEqual(matcher.brandIDs(for: try tagged("b", networks: ["ITV1"])), ["britbox"])
        XCTAssertEqual(matcher.brandIDs(for: try tagged("c", networks: ["BBC America"])), [], "A US channel, not BritBox")
    }

    func testNetworksReadStudiosTooAsEmbyKeepsThemThere() throws {
        let matcher = StudiosNetworksStore.tagMatcher
        XCTAssertEqual(matcher.brandIDs(for: try tagged("a", studios: ["Netflix"])), ["netflix"])
        XCTAssertEqual(Set(matcher.brandIDs(for: try tagged("b", type: "movie", studios: ["Columbia Pictures", "Marvel Studios"]))),
                       ["sony", "marvel"])
        XCTAssertEqual(matcher.brandIDs(for: try tagged("c", type: "movie", networks: ["Pixar"])), [],
                       "Studios only count a title's studios")
    }

    func testLibraryTitlesPutTaggedFirstAndCountEachOnce() throws {
        XCTAssertEqual(StudiosNetworksStore.libraryTitles(tagged: ["a", "b"], matched: ["c", "a"]), ["a", "b", "c"])
    }

    func testOnlyNetworksReadTenPagesOfFilms() throws {
        let netflix = try XCTUnwrap(StudiosNetworksStore.catalogue.first { $0.id == "netflix" })
        let pixar = try XCTUnwrap(StudiosNetworksStore.catalogue.first { $0.id == "pixar" })
        XCTAssertEqual(StudiosNetworksStore.moviePages(for: netflix), 10)
        XCTAssertEqual(StudiosNetworksStore.moviePages(for: pixar), StudiosNetworksStore.pagesPerList)
        XCTAssertTrue(StudiosNetworksStore.catalogue.allSatisfy { !($0.libraryNames + $0.libraryNamePrefixes).isEmpty })
    }

    func testBrandsCountTheirOtherNamesAndArms() throws {
        let matcher = StudiosNetworksStore.tagMatcher
        XCTAssertEqual(matcher.brandIDs(for: try tagged("a", networks: ["HBO Max"])), ["hbo"])
        XCTAssertEqual(matcher.brandIDs(for: try tagged("b", networks: ["Max"])), ["hbo"])
        XCTAssertEqual(matcher.brandIDs(for: try tagged("c", networks: ["Cinemax"])), [])
        XCTAssertEqual(matcher.brandIDs(for: try tagged("d", networks: ["FXX"])), ["fx"])
        XCTAssertEqual(matcher.brandIDs(for: try tagged("e", type: "movie", studios: ["DreamWorks Pictures"])), ["dreamworks"])
        for name in ["Warner Bros. Pictures", "Warner Bros. Animation", "Warner Bros. Television", "Warner Bros. Japan"] {
            XCTAssertEqual(matcher.brandIDs(for: try tagged(name, type: "movie", studios: [name])), ["warnerbros"], name)
        }
        XCTAssertEqual(matcher.brandIDs(for: try tagged("f", type: "movie", networks: ["Warner Bros. Television"])), [],
                       "Studios only count a title's studios")
    }

    func testLibraryFilterSortsNewestAddedFirstWithUndatedLast() throws {
        let items = [
            try tagged("old", addedAt: "2024-01-01T00:00:00Z"),
            try tagged("none"),
            try tagged("new", addedAt: "2026-10-01T00:00:00Z"),
        ]
        XCTAssertEqual(StudioNetworkLibraryFilter().apply(to: items).map(\.contentId), ["new", "old", "none"])
    }

    func testLibraryFilterSortsByReleaseDateAcrossServerFormats() throws {
        let items = [
            try tagged("emby", releaseDate: "2010-07-15T00:00:00.0000000Z"),
            try tagged("silo", releaseDate: "2012-05-04"),
            try tagged("zebra", title: "Zebra"),
            try tagged("apple", title: "Apple"),
        ]
        var filter = StudioNetworkLibraryFilter()
        filter.choose(.releaseDate)
        XCTAssertEqual(filter.apply(to: items).map(\.contentId), ["silo", "emby", "apple", "zebra"])
        filter.choose(.title)
        XCTAssertEqual(filter.apply(to: items).map(\.contentId), ["apple", "emby", "silo", "zebra"])
    }

    func testChoosingTheSortAgainFlipsItsOrderKeepingBlanksLast() throws {
        let items = [
            try tagged("old", releaseDate: "2001-01-01"),
            try tagged("none"),
            try tagged("new", releaseDate: "2020-01-01"),
        ]
        var filter = StudioNetworkLibraryFilter()
        filter.choose(.releaseDate)
        XCTAssertEqual(filter.order, .desc)
        filter.choose(.releaseDate)
        XCTAssertEqual(filter.order, .asc)
        XCTAssertEqual(filter.apply(to: items).map(\.contentId), ["old", "new", "none"])
        filter.choose(.title)
        XCTAssertEqual(filter.order, .asc, "A new key starts in its natural order")
        filter.choose(.title)
        XCTAssertEqual(filter.apply(to: items).map(\.contentId), ["old", "none", "new"])
    }

    func testResolutionBadgesSortAsHeights() {
        XCTAssertEqual(StudioNetworkLibraryFilter.resolutionHeight("2160p"), 2160)
        XCTAssertEqual(StudioNetworkLibraryFilter.resolutionHeight("4K"), 2160)
        XCTAssertEqual(StudioNetworkLibraryFilter.resolutionHeight("1080p"), 1080)
        XCTAssertEqual(StudioNetworkLibraryFilter.resolutionHeight("SD"), 480)
        XCTAssertNil(StudioNetworkLibraryFilter.resolutionHeight(nil))
    }

    func testLibraryFilterNarrowsByTypeAndGenre() throws {
        let items = [
            try tagged("drama", type: "series", genres: ["Drama"]),
            try tagged("comedy", type: "series", genres: ["Comedy"]),
            try tagged("film", type: "movie", genres: ["Comedy"]),
        ]
        var filter = StudioNetworkLibraryFilter()
        XCTAssertTrue(StudioNetworkLibraryFilter.offersShow(in: items))
        XCTAssertFalse(StudioNetworkLibraryFilter.offersShow(in: Array(items.prefix(2))))
        filter.choose(.title)
        filter.setShow(.series, in: items)
        XCTAssertEqual(filter.apply(to: items).map(\.contentId), ["comedy", "drama"])
        XCTAssertEqual(filter.genres(in: items), ["Comedy", "Drama"])
        filter.genre = "Drama"
        XCTAssertEqual(filter.apply(to: items).map(\.contentId), ["drama"])
        XCTAssertTrue(filter.isNarrowed)
        // Movies have no Drama, so the genre is dropped rather than emptying the grid.
        filter.setShow(.movies, in: items)
        XCTAssertNil(filter.genre)
        XCTAssertEqual(filter.apply(to: items).map(\.contentId), ["film"])
    }

    func testCatalogueIDsAreUniqueAndAppleTVUsesAWordmark() {
        let ids = StudiosNetworksStore.catalogue.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count)
        XCTAssertEqual(StudiosNetworksStore.catalogue.first { $0.id == "appletv" }?.usesWordmark, true)
        XCTAssertTrue(StudiosNetworksStore.catalogue.filter { $0.kind == .network }.allSatisfy { !$0.watchProviderIds.isEmpty })
        XCTAssertEqual(StudiosNetworksStore.catalogue.first { $0.id == "stan" }?.watchRegion, "AU")
    }

    func testBritBoxReadsItsSeriesFromItsStreamingList() throws {
        let britbox = try XCTUnwrap(StudiosNetworksStore.catalogue.first { $0.id == "britbox" })
        let (series, movies) = StudiosNetworksStore.discoverQueries(for: britbox)
        XCTAssertNil(series["with_networks"], "TMDb credits BritBox with only a handful of its own series")
        XCTAssertEqual(series["with_watch_providers"], "151|197|1852")
        XCTAssertEqual(series["watch_region"], "US")
        XCTAssertEqual(movies, series)

        let netflix = try XCTUnwrap(StudiosNetworksStore.catalogue.first { $0.id == "netflix" })
        XCTAssertEqual(StudiosNetworksStore.discoverQueries(for: netflix).series, ["with_networks": "213"])

        let fox = try XCTUnwrap(StudiosNetworksStore.catalogue.first { $0.id == "20thcentury" })
        let studio = StudiosNetworksStore.discoverQueries(for: fox)
        XCTAssertEqual(studio.series, ["with_companies": "127928|25"], "20th Century Fox's films count too")
        XCTAssertEqual(studio.movies, studio.series)
    }

    func testMatchesKeepTMDbOrderAndCountEachTitleOnce() throws {
        let fight = try item("a", "Fight Club", year: 1999)
        let index = ["550": fight, StudiosNetworksStore.titleKey("Fight Club", year: 1999): fight]
        let results = [
            try discover(id: 1, title: "Not In Library", date: "2001-01-01"),
            try discover(id: 550, title: "Fight Club", date: "1999-10-15"),
            // The same title again, found by title and year this time.
            try discover(id: 9, title: "Fight Club", date: "1999-10-15"),
        ]
        let found = StudiosNetworksStore.matches(results, index)
        XCTAssertEqual(found.map(\.item.contentId), ["a"])
        XCTAssertTrue(StudiosNetworksStore.matches([], index).isEmpty)
    }

    func testRequestGateNeverRunsMoreThanItsLimit() async throws {
        actor Counter {
            var running = 0, peak = 0, done = 0
            func start() { running += 1; peak = max(peak, running) }
            func finish() { running -= 1; done += 1 }
        }
        let gate = RequestGate(limit: 3)
        let counter = Counter()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    try await gate.run {
                        await counter.start()
                        try await Task.sleep(for: .milliseconds(5))
                        await counter.finish()
                    }
                }
            }
            try await group.waitForAll()
        }
        let peak = await counter.peak
        let done = await counter.done
        XCTAssertEqual(done, 20)
        XCTAssertLessThanOrEqual(peak, 3)
        XCTAssertGreaterThan(peak, 1, "requests should still overlap")
    }

    func testRequestGateFreesItsSlotWhenARequestFails() async throws {
        struct Failed: Error {}
        let gate = RequestGate(limit: 1)
        do {
            _ = try await gate.run { () async throws -> Int in throw Failed() }
            XCTFail("The failure should come through")
        } catch is Failed {}
        // With the only slot leaked, this would wait forever.
        let value = try await gate.run { 7 }
        XCTAssertEqual(value, 7)
    }
}
