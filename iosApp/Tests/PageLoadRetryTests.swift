import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A season list, a season or a later page of a collection that couldn't be
/// read says so and can be asked for again, without passing for an empty one.
///
/// Every read goes to a stand-in server, with content IDs of its own in the
/// shared response cache, which are removed again when each test ends.
@MainActor
final class PageLoadRetryTests: XCTestCase {
    private static let idPrefix = "page-load-retry-test-"

    private let id = PageLoadRetryTests.idPrefix + UUID().uuidString

    override func tearDown() async throws {
        ResponseCache.shared.removeAll(withPrefix: "item:" + Self.idPrefix)
        ResponseCache.shared.remove(CacheKey.collectionItems(id))
        try await super.tearDown()
    }

    // MARK: Seasons

    func testASeasonThatFailedIsNotEmptyAndLoadsAgain() async throws {
        let server = await makeServer()
        await server.fail("episodes:\(id):1", with: URLError(.timedOut))
        let model = ItemDetailViewModel(requests: server.requests)

        await model.loadDetail(contentId: id)

        XCTAssertEqual(model.selectedSeason?.seasonNumber, 1)
        XCTAssertTrue(model.couldNotLoadEpisodes)
        XCTAssertFalse(model.isLoadingEpisodes)
        XCTAssertNil(model.episodesBySeason[1], "no page, so Apple TV doesn't take it for an empty season")

        await model.retryEpisodes()
        XCTAssertTrue(model.couldNotLoadEpisodes, "it can fail again")

        await server.set("episodes:\(id):1", episodes(season: 1))
        await model.retryEpisodes()
        XCTAssertFalse(model.couldNotLoadEpisodes)
        XCTAssertEqual(model.episodes.map(\.episodeNumber), [1, 2])
        XCTAssertEqual(model.episodesBySeason[1]?.count, 2)
    }

    func testAnEmptySeasonAndACancelledReadAreNotFailures() async throws {
        let server = await makeServer()
        await server.set("episodes:\(id):1", #"{"episodes":[]}"#)
        let empty = ItemDetailViewModel(requests: server.requests)
        await empty.loadDetail(contentId: id)
        XCTAssertFalse(empty.couldNotLoadEpisodes)
        XCTAssertEqual(empty.episodesBySeason[1], [])

        ResponseCache.shared.removeAll(withPrefix: "item:" + Self.idPrefix)
        for key in ["episodes:\(id):1", "seasons:\(id)"] {
            await server.fail(key, with: HTTPError.network(underlying: URLError(.cancelled)))
            let cancelled = ItemDetailViewModel(requests: server.requests)
            await cancelled.loadDetail(contentId: id)
            XCTAssertFalse(cancelled.couldNotLoadEpisodes, key)
            XCTAssertFalse(cancelled.isLoadingEpisodes, key)
            ResponseCache.shared.removeAll(withPrefix: "item:" + Self.idPrefix)
        }
    }

    func testEpisodesOnScreenStayWhenARefreshFails() async throws {
        let server = await makeServer()
        let model = ItemDetailViewModel(requests: server.requests)
        await model.loadDetail(contentId: id)
        await server.fail("seasons:\(id)", with: URLError(.timedOut))
        await server.fail("episodes:\(id):1", with: URLError(.timedOut))

        await model.reloadKeepingSeason(contentId: id)

        XCTAssertEqual(model.episodes.map(\.episodeNumber), [1, 2])
        XCTAssertEqual(model.seasons.count, 2)
        XCTAssertFalse(model.couldNotLoadEpisodes)
    }

    func testASeasonChosenDuringARetryWins() async throws {
        let server = await makeServer()
        let first = "episodes:\(id):1"
        await server.hold(first)
        await server.fail(first, request: 0, with: URLError(.timedOut))
        let model = ItemDetailViewModel(requests: server.requests)
        await model.loadDetail(contentId: id)
        XCTAssertTrue(model.couldNotLoadEpisodes)

        let retry = Task { await model.retryEpisodes() }
        await server.waitForRequests(first, count: 2)
        await model.retryEpisodes()
        let requests = await server.count(first)
        XCTAssertEqual(requests, 2, "a second press asks for nothing more")

        await model.selectSeason(try season(2, in: model))
        await server.answer(first, request: 1, episodes(season: 1))
        await retry.value
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 2)
        XCTAssertEqual(model.episodes.map(\.seasonNumber), [2, 2])
        XCTAssertFalse(model.isLoadingEpisodes)
        XCTAssertFalse(model.couldNotLoadEpisodes)

        await server.answer(first, request: 2, episodes(season: 1))
        await model.selectSeason(try season(1, in: model))
        XCTAssertEqual(model.episodes.map(\.seasonNumber), [1, 1])
    }

    func testACancelledRetryKeepsTheEarlierFailure() async throws {
        let server = await makeServer()
        let first = "episodes:\(id):1"
        await server.hold(first)
        await server.fail(first, request: 0, with: URLError(.timedOut))
        let model = ItemDetailViewModel(requests: server.requests)
        await model.loadDetail(contentId: id)

        let retry = Task { await model.retryEpisodes() }
        await server.waitForRequests(first, count: 2)
        XCTAssertFalse(model.couldNotLoadEpisodes, "it's loading")
        XCTAssertEqual(model.missingSeasonNumber, 1, "Apple TV's button stays under focus")
        await server.fail(first, request: 1, with: URLError(.cancelled))
        await retry.value
        XCTAssertTrue(model.couldNotLoadEpisodes, "it isn't an empty season")

        await server.answer(first, request: 2, episodes(season: 1))
        await model.retryEpisodes()
        XCTAssertEqual(model.episodes.map(\.episodeNumber), [1, 2])
        XCTAssertNil(model.failedSeasonNumber)
        XCTAssertNil(model.missingSeasonNumber)
    }

    func testAFailureStaysWithItsSeasonUntilItAnswers() async throws {
        let server = await makeServer()
        await server.fail("episodes:\(id):1", with: URLError(.timedOut))
        let model = ItemDetailViewModel(requests: server.requests)
        await model.loadDetail(contentId: id)
        XCTAssertEqual(model.failedSeasonNumber, 1)

        await model.selectSeason(try season(2, in: model))
        XCTAssertFalse(model.couldNotLoadEpisodes)
        XCTAssertNil(model.missingSeasonNumber)
        XCTAssertEqual(model.failedSeasonNumber, 1, "Apple TV's row still says season 1 failed")

        await server.set("episodes:\(id):1", episodes(season: 1))
        await model.selectSeason(try season(1, in: model))
        XCTAssertNil(model.failedSeasonNumber)
        XCTAssertEqual(model.episodes.map(\.seasonNumber), [1, 1])
    }

    func testAPickedSeasonThatFails() async throws {
        let server = await makeServer()
        await server.fail("episodes:\(id):2", with: URLError(.timedOut))
        let model = ItemDetailViewModel(requests: server.requests)
        await model.loadDetail(contentId: id)

        await model.selectSeason(try season(2, in: model))

        XCTAssertNil(model.episodesBySeason[2])
        XCTAssertEqual(model.failedSeasonNumber, 2)
        #if os(iOS)
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 2, "it stays picked, with a retry in its place")
        XCTAssertTrue(model.couldNotLoadEpisodes)
        let session = MobileDetailSession(model: model)
        XCTAssertFalse(session.canPlayEpisode(session.playbackEpisode(isSeries: true)))
        await server.set("episodes:\(id):2", episodes(season: 2))
        await model.retryEpisodes()
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 2)
        XCTAssertEqual(session.playbackEpisode(isSeries: true)?.contentId, "\(id)-s2e1", "Play works again")
        #else
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 1, "the row keeps its episodes and says season 2 failed")
        XCTAssertEqual(model.episodes.map(\.seasonNumber), [1, 1])
        #endif
    }

    // MARK: The season list

    func testAFailedSeasonListLoadsAgainOnce() async throws {
        let server = await makeServer()
        let list = "seasons:\(id)"
        await server.hold(list)
        await server.fail(list, request: 0, with: URLError(.timedOut))
        let model = ItemDetailViewModel(requests: server.requests)
        await model.loadDetail(contentId: id)
        XCTAssertTrue(model.seasonListFailed)
        XCTAssertTrue(model.couldNotLoadEpisodes)

        let retry = Task { await model.retryEpisodes() }
        await server.waitForRequests(list, count: 2)
        XCTAssertTrue(model.isLoadingEpisodes, "a Play press waits for the episodes")
        await model.retryEpisodes()
        await server.answer(list, request: 1, seasons())
        await retry.value

        XCTAssertEqual(model.selectedSeason?.seasonNumber, 1)
        XCTAssertEqual(model.episodes.map(\.episodeNumber), [1, 2])
        XCTAssertFalse(model.isLoadingEpisodes)
        XCTAssertFalse(model.seasonListFailed)
        XCTAssertFalse(model.couldNotLoadEpisodes)
        let requests = [await server.count(list), await server.count("episodes:\(id):1")]
        XCTAssertEqual(requests, [2, 1], "nothing is asked for twice")
    }

    func testAListThatRecoversKeepsTheRetryUntilItsEpisodesAnswer() async throws {
        let seasonId = id + "-season-1"
        for page in [id, seasonId] {
            let server = await makeServer()
            await server.set("detail:\(seasonId)", #"""
            {"contentId":"\#(seasonId)","type":"season","title":"Season 1","seriesId":"\#(id)","seasonNumber":1}
            """#)
            await server.fail("seasons:\(id)", with: URLError(.timedOut))
            await server.fail("episodes:\(id):1", with: URLError(.cancelled))
            let model = ItemDetailViewModel(requests: server.requests)
            await model.loadDetail(contentId: page)
            XCTAssertTrue(model.couldNotLoadEpisodes, page)

            await server.set("seasons:\(id)", seasons())
            await model.retryEpisodes()
            XCTAssertFalse(model.seasonListFailed, page)
            XCTAssertEqual(model.selectedSeason?.seasonNumber, 1, page)
            XCTAssertTrue(model.couldNotLoadEpisodes, "the episodes haven't answered yet: \(page)")

            await server.set("episodes:\(id):1", episodes(season: 1))
            await model.retryEpisodes()
            XCTAssertEqual(model.episodes.map(\.episodeNumber), [1, 2], page)
            XCTAssertFalse(model.couldNotLoadEpisodes, page)
            ResponseCache.shared.removeAll(withPrefix: "item:" + Self.idPrefix)
        }
    }

    func testARetriedListOpensOnTheContinueWatchingSeason() async throws {
        let server = await makeServer()
        await server.fail("seasons:\(id)", with: URLError(.timedOut))
        let model = ItemDetailViewModel(requests: server.requests)
        model.initialResumeSeasonNumber = 2
        await model.loadDetail(contentId: id)
        XCTAssertTrue(model.couldNotLoadEpisodes)

        await server.set("seasons:\(id)", seasons())
        await model.retryEpisodes()
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 2)
        XCTAssertEqual(model.episodes.map(\.seasonNumber), [2, 2])
    }

    func testAFailedListOverCachedSeasonsIsNotAnEmptySeason() async throws {
        let server = await makeServer()
        await server.fail("seasons:\(id)", with: URLError(.timedOut))
        let model = ItemDetailViewModel(requests: server.requests)
        model.seasons = try JSONDecoder().decode(SeasonsResponse.self, from: Data(seasons().utf8)).seasons
        await model.loadDetail(contentId: id)
        XCTAssertEqual(model.seasons.count, 2)
        XCTAssertTrue(model.couldNotLoadEpisodes)

        await server.set("seasons:\(id)", seasons())
        await model.retryEpisodes()
        XCTAssertEqual(model.episodes.map(\.seasonNumber), [1, 1])
    }

    func testASeasonPageLoadsItsEpisodesAndItsSeasonListAgain() async throws {
        let server = await makeServer()
        let seasonId = id + "-season-2"
        await server.set("detail:\(seasonId)", #"""
        {"contentId":"\#(seasonId)","type":"season","title":"Season 2","seriesId":"\#(id)","seasonNumber":2}
        """#)
        // With its episodes only cancelled, it still asks for its own season.
        for code in [URLError.Code.timedOut, .cancelled] {
            await server.fail("seasons:\(id)", with: URLError(.timedOut))
            await server.fail("episodes:\(id):2", with: URLError(code))
            let model = ItemDetailViewModel(requests: server.requests)
            await model.loadDetail(contentId: seasonId)
            XCTAssertTrue(model.couldNotLoadEpisodes)
            XCTAssertEqual(model.missingSeasonNumber, 2)

            await server.set("seasons:\(id)", seasons())
            await server.set("episodes:\(id):2", episodes(season: 2))
            await model.retryEpisodes()
            XCTAssertEqual(model.episodes.map(\.seasonNumber), [2, 2])
            XCTAssertEqual(model.selectedSeason?.seasonNumber, 2)
            XCTAssertFalse(model.couldNotLoadEpisodes)
            ResponseCache.shared.removeAll(withPrefix: "item:" + Self.idPrefix)
        }
    }

    func testASeasonStillLoadingWithoutItsListHasNotFailed() async throws {
        let server = await makeServer()
        let model = ItemDetailViewModel(requests: server.requests)
        await model.loadDetail(contentId: id)
        await server.fail("seasons:\(id)", with: URLError(.timedOut))
        await model.reloadKeepingSeason(contentId: id)
        XCTAssertTrue(model.seasonListFailed)
        let second = "episodes:\(id):2"
        let before = await server.count(second)
        await server.hold(second)

        let season = try season(2, in: model)
        let pick = Task { await model.selectSeason(season) }
        await server.waitForRequests(second, count: before + 1)
        XCTAssertTrue(model.isLoadingEpisodes)
        XCTAssertNil(model.missingSeasonNumber)
        await server.answer(second, request: before, episodes(season: 2))
        await pick.value
        XCTAssertEqual(model.episodes.map(\.seasonNumber), [2, 2])
        XCTAssertNil(model.missingSeasonNumber)
    }

    /// Apple TV's Try Again stays under focus while the list is read again.
    func testTheRetryStaysWhileTheSeasonListIsReadAgain() async throws {
        let server = await makeServer()
        let list = "seasons:\(id)"
        await server.fail(list, with: URLError(.timedOut))
        await server.fail("episodes:\(id):1", with: URLError(.cancelled))
        let model = ItemDetailViewModel(requests: server.requests)
        await model.loadDetail(contentId: id)
        model.seasons = try JSONDecoder().decode(SeasonsResponse.self, from: Data(seasons().utf8)).seasons
        model.selectedSeason = model.seasons.first
        XCTAssertEqual(model.missingSeasonNumber, 1)

        // The server is still away: the next press asks for the list again.
        let first = await server.count(list)
        await model.retryEpisodes()
        XCTAssertEqual(model.missingSeasonNumber, 1)
        XCTAssertNil(model.failedSeasonNumber)

        let before = await server.count(list)
        XCTAssertEqual(before, first + 1)
        await server.hold(list)
        await server.set("episodes:\(id):1", episodes(season: 1))
        let retry = Task { await model.retryEpisodes() }
        await server.waitForRequests(list, count: before + 1)
        XCTAssertTrue(model.isLoadingEpisodes)
        XCTAssertEqual(model.missingSeasonNumber, 1)
        await server.answer(list, request: before, seasons())
        await retry.value
        XCTAssertEqual(model.episodes.map(\.seasonNumber), [1, 1])
        XCTAssertNil(model.missingSeasonNumber)
        XCTAssertNil(model.failedSeasonNumber)
    }

    /// A season chosen while the list is read again wins, and the one left
    /// behind isn't taken for a failure.
    func testASeasonChosenDuringAListRetryLeavesNoFailureBehind() async throws {
        let server = await makeServer()
        let list = "seasons:\(id)", first = "episodes:\(id):1"
        await server.fail(list, with: URLError(.timedOut))
        await server.fail(first, with: URLError(.cancelled))
        let model = ItemDetailViewModel(requests: server.requests)
        await model.loadDetail(contentId: id)
        model.seasons = try JSONDecoder().decode(SeasonsResponse.self, from: Data(seasons().utf8)).seasons
        model.selectedSeason = model.seasons.first

        let lists = await server.count(list)
        await server.hold(list)
        let retry = Task { await model.retryEpisodes() }
        await server.waitForRequests(list, count: lists + 1)
        XCTAssertEqual(model.missingSeasonNumber, 1)
        await model.selectSeason(try season(2, in: model))
        XCTAssertNil(model.missingSeasonNumber)
        await server.answer(list, request: lists, seasons())
        await retry.value
        XCTAssertEqual(model.episodes.map(\.seasonNumber), [2, 2])
        XCTAssertNil(model.failedSeasonNumber)

        let reads = await server.count(first)
        await server.hold(first)
        let season = try season(1, in: model)
        let pick = Task { await model.selectSeason(season) }
        await server.waitForRequests(first, count: reads + 1)
        XCTAssertTrue(model.isLoadingEpisodes)
        XCTAssertNil(model.missingSeasonNumber, "it's only loading")
        await server.answer(first, request: reads, episodes(season: 1))
        await pick.value
        XCTAssertEqual(model.episodes.map(\.seasonNumber), [1, 1])
    }

    // MARK: Later pages of a collection

    /// Answers a collection's pages in order.
    @MainActor
    private final class Pages {
        var next: [Result<CatalogResponse, Error>] = []

        func take() async throws -> CatalogResponse { try next.removeFirst().get() }
    }

    func testALaterCollectionPageThatFailsWaitsForTryAgain() async throws {
        let pages = Pages()
        let model = LibraryCollectionDetailView.Model(
            account: { MainTabLibraryAuthority(serverId: "server", profileId: "one") },
            cachedPage: { _ in nil },
            fetchPage: { _, _, _, _ in try await pages.take() }
        )
        let source = LibraryCollectionDetailView.Source(libraryId: 1, collectionId: id, kind: .regular)
        pages.next = [
            .success(try page("a")), .failure(URLError(.cancelled)), .failure(URLError(.timedOut)),
            .success(try page("b")), .failure(URLError(.timedOut)),
            // The refresh reads both pages again.
            .success(try page("a")), .success(try page("b"))
        ]
        await model.refresh(source)
        await model.loadMore()
        XCTAssertFalse(model.loadMoreFailed, "a cancelled page didn't fail")
        await model.loadMore()
        XCTAssertTrue(model.loadMoreFailed)
        XCTAssertEqual(model.items.map(\.contentId), ["a"])
        XCTAssertNil(model.error)

        await model.loadMore()
        XCTAssertFalse(model.loadMoreFailed)
        XCTAssertEqual(model.items.map(\.contentId), ["a", "b"])

        await model.loadMore()
        XCTAssertTrue(model.loadMoreFailed)
        await model.refresh(source)
        XCTAssertFalse(model.loadMoreFailed, "a refresh starts paging afresh")
        XCTAssertEqual(model.items.map(\.contentId), ["a", "b"], "and keeps the place scrolled to")
        XCTAssertTrue(pages.next.isEmpty)
    }

    // MARK: Helpers

    /// A series with two seasons of two episodes, all of it answering.
    private func makeServer() async -> DetailTestServer {
        let server = DetailTestServer()
        await server.set("detail:\(id)", #"{"contentId":"\#(id)","type":"series","title":"Show"}"#)
        await server.set("seasons:\(id)", seasons())
        await server.set("episodes:\(id):1", episodes(season: 1))
        await server.set("episodes:\(id):2", episodes(season: 2))
        return server
    }

    private func season(_ number: Int, in model: ItemDetailViewModel) throws -> Season {
        try XCTUnwrap(model.seasons.first { $0.seasonNumber == number })
    }

    private func seasons() -> String {
        let list = [1, 2].map { #"{"contentId":"\#(id)-season-\#($0)","seasonNumber":\#($0),"episodeCount":2}"# }
        return #"{"seasons":[\#(list.joined(separator: ","))]}"#
    }

    private func episodes(season: Int) -> String {
        let list = [1, 2].map {
            #"{"contentId":"\#(id)-s\#(season)e\#($0)","seasonNumber":\#(season),"episodeNumber":\#($0)}"#
        }
        return #"{"episodes":[\#(list.joined(separator: ","))]}"#
    }

    private func page(_ id: String) throws -> CatalogResponse {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(CatalogResponse.self, from: Data(
            #"{"items":[{"content_id":"\#(id)","type":"movie","title":"\#(id)"}],"has_more":true}"#.utf8
        ))
    }
}
