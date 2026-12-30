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
        // The requested season has arrived and Silo hasn't closed the request yet.
        let arrived = detail(
            requestable: false, status: .downloading, seasons: [season(1, .available), season(2, .available, requested: true)])
        for title in [whole, refused, arrived, detail(.movie, requestable: false, seasons: nil)] {
            XCTAssertEqual(title.requestBadge, .inLibrary)
            XCTAssertFalse(title.offersMoreSeasons)
        }
    }

    func testAPartlyOwnedSeriesFollowsItsRequest() {
        func requested(_ status: RequestStatus, season second: RequestSeasonAvailability = .missing) -> RequestMediaDetail {
            detail(requestable: false, status: status,
                   seasons: [season(1, .available), season(2, second, requested: true), season(3, .missing)])
        }
        XCTAssertEqual(requested(.pending).requestBadge, .pending)
        for status in [RequestStatus.approved, .queued, .downloading] {
            XCTAssertEqual(requested(status).requestBadge, .onTheWay)
        }
        XCTAssertEqual(requested(.downloading, season: .partial).requestBadge, .onTheWay)
        XCTAssertFalse(requested(.pending).offersMoreSeasons)
        // Declined or filled, Silo sends no request: another can be made
        // for what's still missing.
        let declined = detail(seasons: [season(1, .available), season(2, .missing), season(3, .missing)])
        let filled = detail(seasons: [season(1, .available), season(2, .available), season(3, .missing)])
        for title in [declined, filled] {
            XCTAssertNil(title.requestBadge)
            XCTAssertTrue(title.offersMoreSeasons)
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

    // MARK: Requesting

    /// The request was accepted and the reload after it failed: the page
    /// must not be ready to send the same seasons again.
    func testAFailedReloadNeverOffersTheSameSeasonsAgain() async {
        // Silo's own shape, then Seerr's, which rules on each season itself.
        let silo = detail(seasons: [season(1, .available), season(2, .missing), season(3, .missing)])
        let seerr = detail(availability: .missing, seasons: [
            season(1, .available, requestable: false), season(2, .missing, requestable: true),
            season(3, .missing, requestable: true),
        ])
        // Seerr takes a second request for the rest.
        for (title, offersRest) in [(silo, false), (seerr, true)] {
            var isReloadFailing = false
            var sent: [CreateRequestInput] = []
            let model = RequestDetailModel(mediaType: .series, tmdbId: 7, source: .init(
                identity: { "test" },
                detail: { _, _ in
                    if isReloadFailing { throw URLError(.timedOut) }
                    return title
                },
                create: { input in
                    sent.append(input)
                    isReloadFailing = true
                    return MediaRequest(
                        id: "r-1", mediaType: .series, tmdbId: 7, title: "Title", year: nil, overview: nil,
                        posterPath: nil, backdropPath: nil, status: .pending, outcome: .active, targets: nil,
                        libraryContentId: nil, lastError: nil, createdAt: Date(), updatedAt: Date(), completedAt: nil)
                },
                publish: { _ in },
                keepAnswer: { _, _ in },
                logo: { _, _ in nil }
            ))
            await model.load()
            XCTAssertEqual(model.primaryAction, .request)
            model.toggleSeason(3)
            await model.submit()
            XCTAssertEqual(sent.map(\.seasons), [[2]])
            XCTAssertEqual(model.primaryAction, offersRest ? .request : .status(.pending))
            XCTAssertEqual(model.detail?.requestableSeasons, [3])
            #if os(tvOS)
            // Its button keeps focus, so what was left out isn't chosen again.
            XCTAssertEqual(model.selectedSeasons, [])
            model.toggleSeason(3)
            XCTAssertEqual(model.selectedSeasons, offersRest ? [3] : [])
            #else
            XCTAssertEqual(model.selectedSeasons, [3])
            #endif
            await model.submit()
            XCTAssertEqual(sent.map(\.seasons), offersRest ? [[2], [3]] : [[2]], "No season is sent twice")
            // Fresh detail takes over.
            isReloadFailing = false
            await model.load()
            XCTAssertEqual(model.primaryAction, .request)
        }
    }

    /// With every season chosen the request names none, and covers them all.
    func testAnAcceptedWholeSeriesRequestCoversEverySeason() {
        let title = detail(availability: .missing, seasons: [season(1, .missing), season(2, .missing)])
        let record = MediaRequest(
            id: "r-1", mediaType: .series, tmdbId: 7, title: "Title", year: nil, overview: nil, posterPath: nil,
            backdropPath: nil, status: .approved, outcome: .active, targets: nil, libraryContentId: nil,
            lastError: nil, createdAt: Date(), updatedAt: Date(), completedAt: nil)
        let accepted = title.accepting(record, naming: nil)
        XCTAssertTrue(accepted.requestableSeasons.isEmpty)
        XCTAssertEqual(accepted.requestBadge, .onTheWay)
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

    /// An old yes isn't shown while, or after, asking again fails.
    func testAnOldAnswerIsNotUsedWhenAskingAgainFails() async {
        let backend = Backend(partlyOwned)
        let lookup = backend.lookup()
        let start = Date(timeIntervalSince1970: 1_000)
        _ = await lookup.check(tmdbId: 7, now: start)
        let later = start.addingTimeInterval(MoreSeasonsLookup.lifetime)
        XCTAssertNil(lookup.recentAnswer(tmdbId: 7, now: later))
        XCTAssertTrue(lookup.hasAnswer(tmdbId: 7))
        // An open page asks again exactly then.
        XCTAssertEqual(lookup.timeLeft(tmdbId: 7, now: start.addingTimeInterval(60)), MoreSeasonsLookup.lifetime - 60)
        XCTAssertEqual(lookup.timeLeft(tmdbId: 7, now: later), 0)
        backend.answer = .failure(URLError(.timedOut))
        let failed = await lookup.check(tmdbId: 7, now: later)
        XCTAssertNil(failed)
        XCTAssertNil(lookup.recentAnswer(tmdbId: 7, now: later))
    }

    func testAnotherAccountOrProfileStartsAgain() async {
        let backend = Backend(partlyOwned)
        let lookup = backend.lookup()
        _ = await lookup.check(tmdbId: 7)
        XCTAssertEqual(lookup.recentAnswer(tmdbId: 7), true)
        backend.identity = "silo:2"
        XCTAssertNil(lookup.recentAnswer(tmdbId: 7))
        _ = await lookup.check(tmdbId: 7)
        XCTAssertEqual(backend.requests, 2)
    }

    func testALateAnswerIsDropped() async {
        let backend = Backend(partlyOwned)
        let lookup = backend.lookup()
        backend.whileAsking = { backend.identity = "silo:2" }
        let switched = await lookup.check(tmdbId: 7)
        XCTAssertNil(switched)
        XCTAssertNil(lookup.recentAnswer(tmdbId: 7))
        // The series was requested while the check ran.
        backend.whileAsking = { lookup.forget(tmdbId: 7) }
        let requested = await lookup.check(tmdbId: 7)
        XCTAssertNil(requested)
        XCTAssertNil(lookup.recentAnswer(tmdbId: 7))
    }

    /// Another series' request can finish while this one's check runs.
    func testAnotherSeriesRequestLeavesTheAnswerAlone() async {
        let backend = Backend(partlyOwned)
        let lookup = backend.lookup()
        backend.whileAsking = {
            lookup.forget(tmdbId: 8)
            lookup.keep(self.partlyOwned, tmdbId: 8)
        }
        let offers = await lookup.check(tmdbId: 7)
        XCTAssertEqual(offers, true)
        XCTAssertEqual(lookup.recentAnswer(tmdbId: 7), true)
    }

    func testARequestForTheSeriesDropsItsAnswer() async {
        let backend = Backend(partlyOwned)
        let lookup = backend.lookup()
        _ = await lookup.check(tmdbId: 7)
        let before = (lookup.revision(of: 7), lookup.revision(of: 8))
        lookup.forget(tmdbId: 7)
        XCTAssertNotEqual(lookup.revision(of: 7), before.0, "an open series page looks again")
        XCTAssertEqual(lookup.revision(of: 8), before.1)
        XCTAssertNil(lookup.recentAnswer(tmdbId: 7))
        XCTAssertFalse(lookup.hasAnswer(tmdbId: 7), "Never shown again on the old answer")
        backend.answer = .success(detail(requestable: false, seasons: [season(1, .available)]))
        let offers = await lookup.check(tmdbId: 7)
        XCTAssertEqual(offers, false)
        XCTAssertEqual(backend.requests, 2)
    }

    /// Whatever the request page last showed, More says the same.
    func testTheRequestPagesAnswerReplacesTheMenus() async {
        let backend = Backend(partlyOwned)
        let lookup = backend.lookup()
        let requested = detail(
            requestable: false, status: .pending, seasons: [season(1, .available), season(2, .missing, requested: true)])
        lookup.keep(requested, tmdbId: 7)
        var offers = await lookup.check(tmdbId: 7)
        XCTAssertEqual(offers, false)
        // Declined since.
        lookup.keep(partlyOwned, tmdbId: 7)
        offers = await lookup.check(tmdbId: 7)
        XCTAssertEqual(offers, true)
        XCTAssertEqual(backend.requests, 0)
    }

    func testAFailureIsSilentAndNotKept() async {
        let backend = Backend(partlyOwned)
        let lookup = backend.lookup()
        backend.answer = .failure(URLError(.timedOut))
        let failed = await lookup.check(tmdbId: 7)
        XCTAssertNil(failed)
        XCTAssertNil(lookup.recentAnswer(tmdbId: 7))
        backend.answer = .success(partlyOwned)
        let offers = await lookup.check(tmdbId: 7)
        XCTAssertEqual(offers, true)
    }
}
