import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

@MainActor
final class MoreSeasonsLookupTests: XCTestCase {
    private func season(
        _ number: Int, _ availability: RequestSeasonAvailability, requested: Bool = false, requestable: Bool? = nil
    ) -> RequestMediaSeason {
        RequestMediaSeason(
            seasonNumber: number, name: nil, episodeCount: 8, airDate: nil,
            availability: availability, requested: requested, requestable: requestable)
    }

    private func detail(
        _ type: RequestMediaType = .series, availability: RequestAvailability = .available, requestable: Bool = true,
        status: RequestStatus? = nil, seasons: [RequestMediaSeason]?
    ) -> RequestMediaDetail {
        RequestMediaDetail(
            mediaType: type, tmdbId: 7, imdbId: nil, tvdbId: nil, title: "Title", tagline: nil, overview: nil,
            posterPath: nil, backdropPath: nil, releaseDate: nil, year: nil, runtime: nil, genres: nil,
            voteAverage: nil, voteCount: nil, contentRating: nil, numberOfSeasons: seasons?.count,
            numberOfEpisodes: nil, networks: nil, cast: nil, director: nil, writers: nil, creators: nil,
            recommendations: nil, availability: availability, libraryContentId: nil,
            request: RequestState(status: status, requestable: requestable, reason: nil, requestId: nil),
            seasons: seasons)
    }

    // MARK: The rule

    /// Silo sends `available` for a series it has any part of.
    func testAPartlyOwnedSiloSeriesKeepsItsRequestButton() {
        let partly = detail(seasons: [season(1, .available), season(2, .partial), season(3, .missing)])
        XCTAssertNil(partly.requestBadge)
        XCTAssertEqual(partly.requestableSeasons, [2, 3])
        XCTAssertTrue(partly.offersMoreSeasons)
    }

    func testNothingLeftToRequestStaysInTheLibrary() {
        let whole = detail(requestable: false, seasons: [season(1, .available)])
        // The server doesn't take requests for the missing season.
        let refused = detail(requestable: false, seasons: [season(1, .available), season(2, .missing)])
        // Someone's request already covers it.
        let requested = detail(
            requestable: false, status: .pending, seasons: [season(1, .available), season(2, .missing, requested: true)])
        for title in [whole, refused, requested, detail(.movie, requestable: false, seasons: nil)] {
            XCTAssertEqual(title.requestBadge, .inLibrary)
            XCTAssertFalse(title.offersMoreSeasons)
        }
    }

    func testTitlesOutsideTheLibraryKeepTheirState() {
        let missing = detail(availability: .missing, seasons: [season(1, .missing)])
        XCTAssertNil(missing.requestBadge)
        XCTAssertTrue(missing.offersMoreSeasons)
        // Seerr takes nothing for a season it has part of.
        let ruledOut = detail(availability: .missing, seasons: [season(1, .partial, requestable: false)])
        XCTAssertNil(ruledOut.requestBadge)
        XCTAssertFalse(ruledOut.offersMoreSeasons)
        let pending = detail(availability: .missing, requestable: false, status: .pending, seasons: [season(1, .missing)])
        XCTAssertEqual(pending.requestBadge, .pending)
        XCTAssertFalse(pending.offersMoreSeasons)
    }

    /// Unnamed, Silo looks for aired seasons only and refuses the request
    /// when just later ones are missing.
    func testAPartlyOwnedSeriesNamesItsSeasons() {
        let owned = detail(seasons: [season(1, .available), season(2, .missing), season(3, .missing)])
        XCTAssertEqual(owned.seasonsToName(selected: [2, 3]), [2, 3])
        XCTAssertEqual(owned.seasonsToName(selected: [3]), [3])
        let new = detail(availability: .missing, seasons: [season(1, .missing), season(2, .missing)])
        XCTAssertNil(new.seasonsToName(selected: [1, 2]), "The whole series, as before")
        XCTAssertEqual(new.seasonsToName(selected: [2]), [2])
        let rest = detail(availability: .missing, seasons: [season(1, .missing, requested: true), season(2, .missing)])
        XCTAssertEqual(rest.seasonsToName(selected: [2]), [2])
    }

    // MARK: The lookup

    @MainActor
    private final class Backend {
        var identity = "silo:1"
        var requests = 0
        var answer: Result<RequestMediaDetail, Error>
        var whileAsking: () -> Void = {}

        init(_ answer: RequestMediaDetail) { self.answer = .success(answer) }

        func lookup() -> MoreSeasonsLookup {
            MoreSeasonsLookup(identity: { self.identity }, detail: { _ in
                self.requests += 1
                self.whileAsking()
                return try self.answer.get()
            })
        }
    }

    private var partlyOwned: RequestMediaDetail {
        detail(seasons: [season(1, .available), season(2, .missing)])
    }

    func testASeriesIsAskedAboutOnceUntilTheAnswerIsOld() async {
        let backend = Backend(partlyOwned)
        let lookup = backend.lookup()
        let start = Date(timeIntervalSince1970: 1_000)
        for seconds in [0, 1, MoreSeasonsLookup.lifetime - 1] {
            let offers = await lookup.check(tmdbId: 7, now: start.addingTimeInterval(seconds))
            XCTAssertEqual(offers, true)
        }
        XCTAssertEqual(backend.requests, 1)
        _ = await lookup.check(tmdbId: 7, now: start.addingTimeInterval(MoreSeasonsLookup.lifetime))
        XCTAssertEqual(backend.requests, 2)
    }

    func testAnotherAccountOrProfileStartsAgain() async {
        let backend = Backend(partlyOwned)
        let lookup = backend.lookup()
        _ = await lookup.check(tmdbId: 7)
        XCTAssertTrue(lookup.lastAnswer(tmdbId: 7))
        backend.identity = "silo:2"
        XCTAssertFalse(lookup.lastAnswer(tmdbId: 7))
        _ = await lookup.check(tmdbId: 7)
        XCTAssertEqual(backend.requests, 2)
    }

    func testALateAnswerIsDropped() async {
        let backend = Backend(partlyOwned)
        let lookup = backend.lookup()
        backend.whileAsking = { backend.identity = "silo:2" }
        let switched = await lookup.check(tmdbId: 7)
        XCTAssertNil(switched)
        XCTAssertFalse(lookup.lastAnswer(tmdbId: 7))
        // The series was requested while the check ran.
        backend.whileAsking = { lookup.forget(tmdbId: 7) }
        let requested = await lookup.check(tmdbId: 7)
        XCTAssertNil(requested)
        XCTAssertFalse(lookup.lastAnswer(tmdbId: 7))
    }

    func testARequestForTheSeriesDropsItsAnswer() async {
        let backend = Backend(partlyOwned)
        let lookup = backend.lookup()
        _ = await lookup.check(tmdbId: 7)
        lookup.forget(tmdbId: 7)
        XCTAssertFalse(lookup.lastAnswer(tmdbId: 7))
        backend.answer = .success(detail(requestable: false, seasons: [season(1, .available)]))
        let offers = await lookup.check(tmdbId: 7)
        XCTAssertEqual(offers, false)
        XCTAssertEqual(backend.requests, 2)
    }

    func testAFailureIsSilentAndNotKept() async {
        let backend = Backend(partlyOwned)
        let lookup = backend.lookup()
        backend.answer = .failure(URLError(.timedOut))
        let failed = await lookup.check(tmdbId: 7)
        XCTAssertNil(failed)
        XCTAssertFalse(lookup.lastAnswer(tmdbId: 7))
        backend.answer = .success(partlyOwned)
        let offers = await lookup.check(tmdbId: 7)
        XCTAssertEqual(offers, true)
    }
}
