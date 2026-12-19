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

    func testEmptyTrendingUsesOnlyTheSelectedCategorysFailures() {
        XCTAssertFalse(TrendingFilter.series.failed(series: false, movies: true))
        XCTAssertFalse(TrendingFilter.movies.failed(series: true, movies: false))
        XCTAssertTrue(TrendingFilter.movies.failed(series: false, movies: true))
        XCTAssertTrue(TrendingFilter.series.failed(series: true, movies: false))
        XCTAssertTrue(TrendingFilter.all.failed(series: false, movies: true))
        XCTAssertTrue(TrendingFilter.all.failed(series: true, movies: false))
        XCTAssertFalse(TrendingFilter.all.failed(series: false, movies: false))
    }

    #if os(iOS)
    func testEmptySeriesOffersClearFiltersWhenOnlyMoviesFailed() {
        var filter = CalendarTrendingFilter()
        filter.genreMode = .only
        filter.genres = [.horror]
        XCTAssertTrue(filter.request(for: .series).isEmpty)
        XCTAssertEqual(CalendarView.trendingEmptyState(for: .series, filter: filter, seriesFailed: false, moviesFailed: true),
                       .clearFilters)
        XCTAssertEqual(CalendarView.trendingEmptyState(for: .movies, filter: filter, seriesFailed: false, moviesFailed: true),
                       .failed)
    }
    #endif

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

    // MARK: Reading "Only show" countries

    /// Stands in for the relay: each country's films, most popular first,
    /// in TMDb's pages of 20, and the requests made for them.
    private final class Relay: @unchecked Sendable {
        private let lock = NSLock()
        private let lists: [String: [TVTMDbStore.DiscoverPage.Result]]
        private let failing: Set<String>
        private var failOnce: Set<String>
        private var made: [String] = []

        init(_ lists: [String: [TVTMDbStore.DiscoverPage.Result]], failing: Set<String> = [], failOnce: Set<String> = []) {
            self.lists = lists
            self.failing = failing
            self.failOnce = failOnce
        }

        /// Each request as "US#2", sorted.
        var requests: [String] { lock.withLock { made.sorted() } }

        var fetch: CalendarStore.DiscoverFetch {
            { [self] _, query, page, _ in
                let country = query["with_origin_country"] ?? ""
                let failed = lock.withLock {
                    made.append("\(country)#\(page)")
                    return failOnce.remove(country) != nil || failing.contains(country)
                }
                guard !failed else { return nil }
                let list = lists[country] ?? []
                let start = (page - 1) * 20
                return TVTMDbStore.DiscoverPage(
                    results: start < list.count ? Array(list[start..<min(start + 20, list.count)]) : [],
                    totalPages: max(1, (list.count + 19) / 20)
                )
            }
        }
    }

    private func film(
        _ id: Int, popularity: Double, genres: [Int] = [18], language: String = "en"
    ) -> TVTMDbStore.DiscoverPage.Result {
        TVTMDbStore.DiscoverPage.Result(
            id: id, popularity: popularity, title: "Film \(id)", name: nil, releaseDate: "2031-01-15",
            firstAirDate: nil, posterPath: "/poster.jpg", overview: nil, genreIds: genres,
            originalLanguage: language, originCountry: nil
        )
    }

    /// `count` films numbered from `first`, each one less popular than the last.
    private func films(from first: Int, count: Int, top: Double) -> [TVTMDbStore.DiscoverPage.Result] {
        (0..<count).map { film(first + $0, popularity: top - Double($0)) }
    }

    private func onlyShow(_ countries: Set<String>, hidesAnime: Bool = false) -> CalendarTrendingFilter {
        var filter = CalendarTrendingFilter()
        filter.countryMode = .only
        filter.countries = countries
        filter.hidesAnime = hidesAnime
        return filter
    }

    private func read(_ filter: CalendarTrendingFilter, from relay: Relay) async -> CalendarStore.ListRead? {
        await CalendarStore.onlyCountryList(
            filter.request(for: .movie), media: "movie", kind: .movie, query: [:], filter: filter, fetch: relay.fetch)
    }

    /// What the rail shows: the first 40 titles the filter keeps.
    private func shown(_ list: CalendarStore.ListRead?, _ filter: CalendarTrendingFilter) -> [Int] {
        (list?.titles ?? []).filter(filter.matches).prefix(CalendarStore.trendingListSize).map(\.tmdbId)
    }

    func testThreeOnlyCountriesReadOnForTitlesOnASecondPage() async {
        // Every American film is more popular than any British or French one.
        let relay = Relay([
            "US": films(from: 1, count: 60, top: 999),
            "GB": films(from: 101, count: 40, top: 499),
            "FR": films(from: 201, count: 40, top: 299),
        ])
        let filter = onlyShow(["US", "GB", "FR"])
        let list = await read(filter, from: relay)
        XCTAssertEqual(shown(list, filter), Array(1...40))
        XCTAssertEqual(list?.isComplete, true)
        // Only the country still reading above the 40th title reads on.
        XCTAssertEqual(relay.requests, ["FR#1", "GB#1", "US#1", "US#2"])
    }

    func testCoProductionsSharedByEveryCountryDontLeaveTheListShort() async {
        let shared = films(from: 1, count: 20, top: 999)
        let relay = Relay([
            "CA": shared + films(from: 301, count: 40, top: 700),
            "GB": shared + films(from: 201, count: 40, top: 800),
            "US": shared + films(from: 101, count: 40, top: 900),
        ])
        let filter = onlyShow(["CA", "GB", "US"])
        let list = await read(filter, from: relay)
        XCTAssertEqual(shown(list, filter), Array(1...20) + Array(101...120))
        XCTAssertEqual(list?.titles.first { $0.tmdbId == 1 }?.countries, ["CA", "GB", "US"])
        XCTAssertEqual(list?.isComplete, true)
        XCTAssertEqual(relay.requests, ["CA#1", "CA#2", "GB#1", "GB#2", "US#1", "US#2"])
    }

    func testAnAnimeCoProductionIsNotCountedTowardsAFullList() async {
        // Film 5 is animated, in English, and on Japan's list too.
        var american = films(from: 1, count: 60, top: 999)
        american[4] = film(5, popularity: 995, genres: [16])
        let relay = Relay(["US": american, "JP": [film(5, popularity: 995, genres: [16])] + films(from: 501, count: 19, top: 400)])
        let filter = onlyShow(["US"], hidesAnime: true)
        let list = await read(filter, from: relay)
        let ids = shown(list, filter)
        XCTAssertEqual(ids.count, CalendarStore.trendingListSize)
        XCTAssertFalse(ids.contains(5))
        XCTAssertEqual(ids.last, 41)
        XCTAssertEqual(list?.isComplete, true)
        XCTAssertEqual(list?.exclusionsChecked, true)
        XCTAssertEqual(relay.requests, ["JP#1", "US#1", "US#2", "US#3"])
    }

    func testACountryTiedWithTheFortiethTitleReadsOnAndTagsItsCoProduction() async {
        // Every title on both first pages is as popular as the others, so the
        // 40th kept title ties with the last one each country read. Film 7 is
        // animated, in English, and on Japan's second page.
        var american = (1...20).map { film($0, popularity: 100) }
        american[6] = film(7, popularity: 100, genres: [16])
        let japanese = (501...520).map { film($0, popularity: 100, language: "ja") }
            + [film(7, popularity: 100, genres: [16])]
            + (521...539).map { film($0, popularity: 90, language: "ja") }
        let relay = Relay(["US": american, "JP": japanese])
        let filter = onlyShow(["US", "JP"], hidesAnime: true)
        let list = await read(filter, from: relay)
        XCTAssertFalse(shown(list, filter).contains(7), "the tie stopped Japan before the page that tags film 7")
        XCTAssertEqual(list?.titles.first { $0.tmdbId == 7 }?.countries, ["JP", "US"])
        XCTAssertEqual(relay.requests, ["JP#1", "JP#2", "US#1"])
    }

    func testJapanReadsPastALowerScoreForAnAnimatedCoProduction() async {
        var american = films(from: 1, count: 40, top: 500)
        american[0] = film(1, popularity: 500, genres: [16])
        let japan = films(from: 101, count: 20, top: 100) + [film(1, popularity: 50, genres: [16])]
        let relay = Relay(["US": american, "JP": japan])
        let filter = onlyShow(["US", "JP"], hidesAnime: true)
        let list = await read(filter, from: relay)
        XCTAssertFalse(shown(list, filter).contains(1))
        XCTAssertEqual(list?.exclusionsChecked, true)
        XCTAssertEqual(relay.requests, ["JP#1", "JP#2", "US#1", "US#2"])
    }

    func testHiddenFilmCanRankLowerInAnOlderCountryList() async {
        var filter = CalendarTrendingFilter()
        filter.countries = ["GB"]
        let world = films(from: 1, count: 41, top: 500)
        let country = films(from: 101, count: 20, top: 100) + [film(1, popularity: 50)]
        let relay = Relay(["": world, "GB": country])
        let list = await CalendarStore.pagedList(
            filter.request(for: .movie), media: "movie", kind: .movie, query: [:], filter: filter, fetch: relay.fetch)
        XCTAssertEqual(shown(list, filter), Array(2...41))
        XCTAssertEqual(list?.exclusionsChecked, true)
        XCTAssertEqual(list?.isComplete, true)
        XCTAssertEqual(relay.requests, ["#1", "#2", "#3", "GB#1", "GB#2"])
    }

    func testFailedCountryCheckDoesNotStopPagingAtFortyUncheckedFilms() async {
        let films = films(from: 1, count: 41, top: 200)
        let relay = Relay(["": films, "US": [films[0]]], failOnce: ["US"])
        var filter = CalendarTrendingFilter()
        filter.countries = ["US"]
        let list = await CalendarStore.pagedList(
            filter.request(for: .movie), media: "movie", kind: .movie, query: [:], filter: filter, fetch: relay.fetch)
        XCTAssertEqual(shown(list, filter), Array(2...41))
        XCTAssertEqual(list?.isComplete, false, "The failed request still warrants a retry next visit")
        XCTAssertEqual(list?.exclusionsChecked, true)
        XCTAssertEqual(relay.requests, ["#1", "#2", "#3", "US#1", "US#1"])
    }

    func testJapanMustReachDisplayedAnimationBeforeThePageCap() async {
        let shared = film(1, popularity: 100, genres: [16])
        let anime = (1...100).map { film(1000 + $0, popularity: 300 - Double($0), genres: [16], language: "ja") }
        for countries: Set<String> in [["US"], ["JP", "US"]] {
            let filter = onlyShow(countries, hidesAnime: true)
            let short = Relay(["US": [shared], "JP": anime + [shared]])
            let unchecked = await read(filter, from: short)
            XCTAssertEqual(shown(unchecked, filter), [1])
            XCTAssertEqual(unchecked?.exclusionsChecked, false)
            XCTAssertEqual(unchecked?.isComplete, false)
            XCTAssertEqual(short.requests, ["JP#1", "JP#2", "JP#3", "JP#4", "JP#5", "US#1"])

            // A lower score on page five still leaves page six unchecked.
            // Only exhausting the list establishes coverage.
            let tail = (1...2).map { film(2000 + $0, popularity: 90 - Double($0), genres: [16], language: "ja") }
            let capped = Relay(["US": [shared], "JP": Array(anime.prefix(99)) + tail])
            let uncertain = await read(filter, from: capped)
            XCTAssertEqual(shown(uncertain, filter), [1])
            XCTAssertEqual(uncertain?.exclusionsChecked, false)
            XCTAssertEqual(uncertain?.isComplete, false)
            XCTAssertEqual(capped.requests, short.requests)
            let covered = Relay(["US": [shared], "JP": Array(anime.prefix(98)) + tail])
            let checked = await read(filter, from: covered)
            XCTAssertEqual(shown(checked, filter), [1])
            XCTAssertEqual(checked?.exclusionsChecked, true)
            XCTAssertEqual(checked?.isComplete, true)
            XCTAssertEqual(covered.requests, short.requests)
        }
    }

    func testAHiddenCountryWithNoTitlesLooksNothingUp() async {
        var filter = CalendarTrendingFilter()
        filter.countryMode = .hide
        filter.countries = ["FR", "GB"]
        // TMDb has nothing for the window, and the country lookups would fail.
        let relay = Relay([:], failing: ["FR", "GB"])
        let list = await CalendarStore.pagedList(
            filter.request(for: .movie), media: "movie", kind: .movie, query: [:], filter: filter, fetch: relay.fetch)
        XCTAssertEqual(list?.titles.count, 0)
        XCTAssertEqual(list?.isComplete, true, "an empty list was read as failed")
        XCTAssertEqual(list?.exclusionsChecked, true)
        XCTAssertEqual(relay.requests, ["#1"], "the hidden countries were looked up with no titles to check")
    }

    func testJapanAmongSeveralCountriesIsReadFarEnoughToMarkItsCoProductions() async {
        // Three quarters of each Japanese page is anime, so Japan alone
        // never fills the list, and film 11 is on its third page.
        func japanese(from first: Int, top: Double) -> [TVTMDbStore.DiscoverPage.Result] {
            (0..<20).map { film(first + $0, popularity: top - Double($0), genres: $0 < 15 ? [16] : [18], language: "ja") }
        }
        var american = films(from: 1, count: 40, top: 160)
        american[10] = film(11, popularity: 150, genres: [16])
        let relay = Relay([
            "JP": japanese(from: 1001, top: 200) + japanese(from: 1021, top: 180)
                + [film(11, popularity: 150, genres: [16])] + films(from: 1041, count: 19, top: 149),
            "US": american,
        ])
        let filter = onlyShow(["JP", "US"], hidesAnime: true)
        XCTAssertEqual(filter.request(for: .movie).tagCountries, [])
        let list = await read(filter, from: relay)
        XCTAssertEqual(list?.titles.first { $0.tmdbId == 11 }?.countries, ["JP", "US"])
        let ids = shown(list, filter)
        XCTAssertEqual(ids.count, CalendarStore.trendingListSize)
        XCTAssertFalse(ids.contains(11))
        XCTAssertEqual(relay.requests, ["JP#1", "JP#2", "JP#3", "US#1", "US#2"])
    }

    func testAFailedReadIsIncompleteAndSaysWhenAnExclusionWentUnchecked() async {
        var american = films(from: 1, count: 20, top: 999)
        american[4] = film(5, popularity: 995, genres: [16])
        // One of two countries doesn't answer: the other's titles still show.
        var filter = onlyShow(["GB", "US"])
        var list = await read(filter, from: Relay(["US": american], failing: ["GB"]))
        XCTAssertEqual(shown(list, filter).count, 20)
        XCTAssertEqual(list?.isComplete, false)
        XCTAssertEqual(list?.exclusionsChecked, true)
        // Japan's lookup doesn't answer: the co-production stays, unchecked.
        filter = onlyShow(["US"], hidesAnime: true)
        list = await read(filter, from: Relay(["US": american], failing: ["JP"]))
        XCTAssertTrue(shown(list, filter).contains(5))
        XCTAssertEqual(list?.isComplete, false)
        XCTAssertEqual(list?.exclusionsChecked, false)
        // The same when Japan's own read is the lookup.
        filter = onlyShow(["JP", "US"], hidesAnime: true)
        list = await read(filter, from: Relay(["US": american], failing: ["JP"]))
        XCTAssertEqual(list?.exclusionsChecked, false)
        // Nothing answers: there's no list.
        list = await read(filter, from: Relay([:], failing: ["JP", "US"]))
        XCTAssertNil(list)
    }
}
