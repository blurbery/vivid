import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

@MainActor
final class CalendarTrendingFilterTests: XCTestCase {
    private func title(
        _ kind: TrendingTitle.Kind = .movie, genres: [Int]? = nil, language: String? = nil, countries: [String]? = nil
    ) -> TrendingTitle {
        TrendingTitle(
            tmdbId: 1, kind: kind, title: "Title", overview: nil, posterURL: nil, day: Date(timeIntervalSince1970: 0),
            genreIds: genres, originalLanguage: language, countries: countries
        )
    }

    func testNoFilterKeepsEverything() {
        let filter = CalendarTrendingFilter()
        XCTAssertFalse(filter.isActive)
        XCTAssertEqual(filter.key, "")
        XCTAssertTrue(filter.matches(title(language: "ja", countries: ["JP"])))
    }

    func testHiddenCountryMatchesCountriesOrASoleLanguage() {
        var filter = CalendarTrendingFilter()
        filter.countries = ["JP", "IN"]
        XCTAssertFalse(filter.matches(title(.series, countries: ["JP"])))
        // A Japanese and American co-production is from Japan too.
        XCTAssertFalse(filter.matches(title(.series, countries: ["US", "JP"])))
        // A movie with no countries is placed by a language only India uses.
        XCTAssertFalse(filter.matches(title(language: "te")))
        XCTAssertTrue(filter.matches(title(language: "en", countries: ["US"])))
        // A shared language says nothing about the country.
        filter.countries = ["ES"]
        XCTAssertTrue(filter.matches(title(language: "es", countries: ["MX"])))
    }

    func testAKnownCountryBeatsTheLanguage() {
        var filter = CalendarTrendingFilter()
        filter.countries = ["JP"]
        // An American series in Japanese isn't from Japan.
        XCTAssertTrue(filter.matches(title(.series, language: "ja", countries: ["US"])))
        XCTAssertFalse(filter.matches(title(.series, language: "ja")))
        // Bengali and Punjabi are shared with Bangladesh and Pakistan.
        filter.countries = ["IN"]
        XCTAssertTrue(filter.matches(title(language: "bn")))
        XCTAssertTrue(filter.matches(title(language: "pa")))
    }

    func testOnlyCountriesKeepsTheirTitles() {
        var filter = CalendarTrendingFilter()
        filter.countryMode = .only
        filter.countries = ["KR"]
        XCTAssertTrue(filter.matches(title(.series, countries: ["KR"])))
        XCTAssertFalse(filter.matches(title(.series, countries: ["US"])))
        XCTAssertFalse(filter.matches(title(language: "en")))
    }

    func testGenresMapToEachKind() {
        var filter = CalendarTrendingFilter()
        filter.genres = [.scienceFiction]
        XCTAssertFalse(filter.matches(title(.movie, genres: [878])))
        XCTAssertFalse(filter.matches(title(.series, genres: [10765])))
        XCTAssertTrue(filter.matches(title(.series, genres: [18])))

        filter.genreMode = .only
        filter.genres = [.comedy, .drama]
        XCTAssertTrue(filter.matches(title(genres: [18, 53])))
        XCTAssertFalse(filter.matches(title(genres: [27])))
    }

    func testHideAnimeKeepsJapaneseLiveAction() {
        var filter = CalendarTrendingFilter()
        filter.hidesAnime = true
        XCTAssertFalse(filter.matches(title(.series, genres: [16], language: "ja")))
        XCTAssertFalse(filter.matches(title(.series, genres: [16], language: "en", countries: ["JP"])))
        XCTAssertTrue(filter.matches(title(.series, genres: [18], language: "ja", countries: ["JP"])))
        XCTAssertTrue(filter.matches(title(genres: [16], language: "en", countries: ["US"])))
    }

    func testGroupsCombine() {
        var filter = CalendarTrendingFilter()
        filter.countries = ["JP"]
        filter.genreMode = .only
        filter.genres = [.comedy]
        XCTAssertTrue(filter.matches(title(genres: [35], countries: ["US"])))
        XCTAssertFalse(filter.matches(title(genres: [35], countries: ["JP"])))
        XCTAssertFalse(filter.matches(title(genres: [18], countries: ["US"])))
        XCTAssertEqual(filter.activeCount, 2)
    }

    func testRequestSendsOnlyChoicesAndTagsHiddenCountriesForMovies() {
        var filter = CalendarTrendingFilter()
        filter.genreMode = .only
        filter.genres = [.horror, .comedy]
        filter.countries = ["JP", "IN"]
        let movies = filter.request(for: .movie)
        XCTAssertEqual(movies.genres, "27|35")
        XCTAssertEqual(movies.onlyCountries, [])
        XCTAssertEqual(movies.tagCountries, ["IN", "JP"])
        // Series carry their countries, and have no Horror.
        let series = filter.request(for: .series)
        XCTAssertEqual(series.genres, "35")
        XCTAssertEqual(series.tagCountries, [])

        filter.genres = [.horror]
        XCTAssertTrue(filter.request(for: .series).isEmpty)
        XCTAssertNil(filter.request(for: .series).genres)

        filter.countryMode = .only
        XCTAssertEqual(filter.request(for: .series).onlyCountries, ["IN", "JP"])
        XCTAssertEqual(filter.request(for: .movie).tagCountries, [])
    }

    func testHideAnimeLooksJapanUpForMovies() {
        var filter = CalendarTrendingFilter()
        filter.hidesAnime = true
        XCTAssertEqual(filter.request(for: .movie).tagCountries, ["JP"])
        XCTAssertEqual(filter.request(for: .series).tagCountries, [])
        filter.countries = ["JP", "IN"]
        XCTAssertEqual(filter.request(for: .movie).tagCountries, ["IN", "JP"])
        // Only show the US: co-productions read for the US are checked
        // against Japan's list too.
        filter.countryMode = .only
        filter.countries = ["US"]
        XCTAssertEqual(filter.request(for: .movie).tagCountries, ["JP"])
        // Only show Japan already tags every film it reads.
        filter.countries = ["JP", "US"]
        XCTAssertEqual(filter.request(for: .movie).tagCountries, [])
        // An American and Japanese animated co-production in English is anime.
        filter.countries = ["US"]
        XCTAssertFalse(filter.matches(title(genres: [16], language: "en", countries: ["JP", "US"])))
    }

    func testKeyIgnoresTickOrderAndUnusedModes() {
        var first = CalendarTrendingFilter()
        first.countries = ["JP", "IN"]
        var second = CalendarTrendingFilter()
        second.countries = ["IN", "JP"]
        second.genreMode = .only
        XCTAssertEqual(first.key, second.key)
        second.countryMode = .only
        XCTAssertNotEqual(first.key, second.key)
    }

    func testTickedChoicesComeFirstAndChinaIsNamedPlainly() {
        let countries = CalendarTrendingFilter.countriesByName(ticked: ["JP", "IN"]).map(\.code)
        XCTAssertEqual(Array(countries.prefix(2)), ["IN", "JP"])
        XCTAssertEqual(Set(countries).count, CalendarTrendingFilter.countryCodes.count)
        XCTAssertEqual(CalendarTrendingFilter.countryName("CN"), String(localized: "China"))
        XCTAssertEqual(CalendarTrendingFilter.genresByName(ticked: [.western]).first, .western)
    }

    func testSavedFilterReadsLeniently() throws {
        var filter = CalendarTrendingFilter()
        filter.countries = ["JP"]
        filter.genres = [.horror]
        filter.hidesAnime = true
        let raw = try XCTUnwrap(CalendarTrendingFilterStore.encode(filter))
        XCTAssertEqual(CalendarTrendingFilterStore.decode(raw), filter)
        // A genre from a later version, and a malformed country, are dropped.
        let later = #"{"countries":["JP","japan"],"genres":["horror","telenovela"],"genreMode":"only"}"#
        let read = try XCTUnwrap(CalendarTrendingFilterStore.decode(later))
        XCTAssertEqual(read.countries, ["JP"])
        XCTAssertEqual(read.genres, [.horror])
        XCTAssertEqual(read.genreMode, .only)
        XCTAssertFalse(read.hidesAnime)
    }

    func testSavedFilterIgnoresUnknownModesAndCodesThatArentLetters() throws {
        let raw = #"{"countryMode":"exclude-region","countries":["12","!!","ÉÜ","JP"],"hidesAnime":true}"#
        let read = try XCTUnwrap(CalendarTrendingFilterStore.decode(raw))
        XCTAssertEqual(read.countryMode, .hide)
        XCTAssertEqual(read.countries, ["JP"])
        XCTAssertTrue(read.hidesAnime)
    }

    func testAModeChosenBeforeAnyTickIsKept() throws {
        var filter = CalendarTrendingFilter()
        filter.countryMode = .only
        XCTAssertFalse(filter.isActive)
        XCTAssertNotEqual(filter, CalendarTrendingFilter())
        let raw = try XCTUnwrap(CalendarTrendingFilterStore.encode(filter))
        XCTAssertEqual(CalendarTrendingFilterStore.decode(raw)?.countryMode, .only)
    }

    func testTheSameFilterAlwaysSavesTheSameText() throws {
        var first = CalendarTrendingFilter()
        first.countries = ["US", "JP", "IN", "KR", "GB"]
        first.genres = [.horror, .comedy, .drama, .western]
        var second = CalendarTrendingFilter()
        second.genres = [.western, .drama, .comedy, .horror]
        second.countries = ["GB", "KR", "IN", "JP", "US"]
        let raw = try XCTUnwrap(CalendarTrendingFilterStore.encode(first))
        XCTAssertEqual(raw, CalendarTrendingFilterStore.encode(second))
        XCTAssertTrue(raw.contains(#""countries":["GB","IN","JP","KR","US"]"#))
    }

    func testSummaryNamesFewChoicesAndCountsMany() {
        var filter = CalendarTrendingFilter()
        XCTAssertEqual(filter.summary, "")
        filter.countries = ["JP", "IN"]
        XCTAssertTrue(filter.summary.contains(CalendarTrendingFilter.countryName("IN")))
        XCTAssertTrue(filter.summary.contains(CalendarTrendingFilter.countryName("JP")))
        filter.countries = ["JP", "IN", "KR", "CN"]
        filter.genreMode = .only
        filter.genres = [.comedy]
        filter.hidesAnime = true
        XCTAssertEqual(filter.summary.components(separatedBy: " · ").count, 3)
        XCTAssertTrue(filter.summary.contains("4"))
        XCTAssertTrue(filter.summary.contains(CalendarTrendingFilter.Genre.comedy.title))
        XCTAssertNil(CalendarTrendingFilter.menuDetail(mode: .hide, count: 0))
        XCTAssertNotNil(CalendarTrendingFilter.menuDetail(mode: .only, count: 2))
    }

    func testTitlesSavedBeforeTheFilterStillRead() throws {
        let old = #"{"tmdbId":7,"kind":"movie","title":"Old","day":0}"#
        let title = try JSONDecoder().decode(TrendingTitle.self, from: Data(old.utf8))
        XCTAssertNil(title.genreIds)
        XCTAssertNil(title.countries)
    }
}
