import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A detail page's load: which answer is published when loads overlap, what
/// a failure or a cancellation shows, how a change made while loading keeps
/// its flag, the playback details that follow the title, and the season and
/// Continue Watching paths.
///
/// Every read goes to a stand-in server, so nothing reaches the network, and
/// each test uses content IDs of its own in the shared response cache, which
/// are removed again when it ends.
@MainActor
final class DetailLoadTests: XCTestCase {
    private static let idPrefix = "detail-load-test-"

    override func tearDown() async throws {
        ResponseCache.shared.removeAll(withPrefix: "item:" + Self.idPrefix)
        try await super.tearDown()
    }

    // MARK: Publishing

    func testALoadPublishesTheTitleThenItsPlaybackDetailsAndCachesBoth() async throws {
        let id = makeID("movie")
        let server = DetailTestServer()
        await server.hold("detail:\(id)")
        await server.hold("watch:\(id)")
        await server.set("favorite:\(id)", "true")
        await server.set("watchlist:\(id)", "false")
        let model = ItemDetailViewModel(requests: server.requests)

        let load = Task { await model.loadDetail(contentId: id) }
        await server.waitForRequests("detail:\(id)", count: 1)
        XCTAssertNil(model.detail)
        await server.answer("detail:\(id)", Self.movie(id, title: "Film", played: true))
        await load.value

        XCTAssertEqual(model.detail?.title, "Film")
        XCTAssertNil(model.detail?.versions?.first, "the playback details are still on their way")
        XCTAssertNil(model.error)
        XCTAssertTrue(model.isWatched)
        XCTAssertTrue(model.isFavorite)
        XCTAssertFalse(model.inWatchlist)
        let cache = ResponseCache.shared
        XCTAssertEqual(cache.get(CacheKey.itemDetail(id), as: ItemDetail.self)?.title, "Film")
        XCTAssertEqual(cache.get(CacheKey.itemUserState(id), as: UserItemState.self)?.isFavorite, true)

        await server.waitForRequests("watch:\(id)", count: 1)
        await server.answer("watch:\(id)", Self.watch(id, fileID: 7))
        await waitUntil { model.detail?.versions?.first?.fileId == 7 }

        XCTAssertEqual(model.detail?.versions?.map(\.fileId), [7])
        XCTAssertEqual(model.detail?.title, "Film", "the catalogue's own fields stay")
        XCTAssertEqual(cache.get(CacheKey.itemWatchDetail(id), as: WatchDetail.self)?.versions.map(\.fileId), [7])
        XCTAssertEqual(cache.get(CacheKey.itemDetail(id), as: ItemDetail.self)?.versions?.map(\.fileId), [7])
        let log = await server.log
        XCTAssertTrue(log.contains("detail:\(id) extras=\(ItemDetailViewModel.showsExtras) pooled=true"), "\(log)")
        XCTAssertTrue(log.contains("watch:\(id) pooled=true"), "\(log)")
        XCTAssertEqual(server.intentsToPlay, 1, "opening a page warms the direct connection once")
    }

    func testALoadToldNotToShareAsksForItsOwnRequests() async throws {
        let id = makeID("movie")
        let server = DetailTestServer()
        await server.set("detail:\(id)", Self.movie(id, title: "Film"))
        await server.set("watch:\(id)", Self.watch(id, fileID: 7))
        let model = ItemDetailViewModel(requests: server.requests)

        await model.loadDetail(contentId: id, coalescesMetadataRequests: false)
        await waitUntil { model.detail?.versions?.first?.fileId == 7 }

        let log = await server.log
        XCTAssertTrue(log.contains("detail:\(id) extras=\(ItemDetailViewModel.showsExtras) pooled=false"), "\(log)")
        XCTAssertTrue(log.contains("watch:\(id) pooled=false"), "\(log)")
    }

    func testAnOlderLoadsAnswerArrivingFirstIsNotPublishedOnceANewerLoadHasStarted() async throws {
        let id = makeID("movie")
        let server = DetailTestServer()
        await server.hold("detail:\(id)")
        let model = ItemDetailViewModel(requests: server.requests)

        let older = Task { await model.loadDetail(contentId: id) }
        await server.waitForRequests("detail:\(id)", count: 1)
        let newer = Task { await model.loadDetail(contentId: id) }
        await server.waitForRequests("detail:\(id)", count: 2)

        await server.answer("detail:\(id)", request: 0, Self.movie(id, title: "Older"))
        await older.value
        XCTAssertNil(model.detail, "the older load no longer has the turn")
        XCTAssertNil(ResponseCache.shared.get(CacheKey.itemDetail(id), as: ItemDetail.self))

        await server.answer("detail:\(id)", request: 1, Self.movie(id, title: "Newer"))
        await newer.value
        XCTAssertEqual(model.detail?.title, "Newer")
    }

    func testAnOlderLoadsAnswerArrivingLastCannotReplaceTheNewerOne() async throws {
        let id = makeID("movie")
        let server = DetailTestServer()
        await server.hold("detail:\(id)")
        let model = ItemDetailViewModel(requests: server.requests)

        let older = Task { await model.loadDetail(contentId: id) }
        await server.waitForRequests("detail:\(id)", count: 1)
        let newer = Task { await model.loadDetail(contentId: id) }
        await server.waitForRequests("detail:\(id)", count: 2)

        await server.answer("detail:\(id)", request: 1, Self.movie(id, title: "Newer", played: true))
        await newer.value
        await server.answer("detail:\(id)", request: 0, Self.movie(id, title: "Older", played: false))
        await older.value

        XCTAssertEqual(model.detail?.title, "Newer")
        XCTAssertTrue(model.isWatched, "the older payload's watched flag is dropped with it")
        XCTAssertEqual(ResponseCache.shared.get(CacheKey.itemDetail(id), as: ItemDetail.self)?.title, "Newer")
    }

    // MARK: Failures and cancellation

    func testAFailedLoadShowsItsErrorOnlyWhileNothingIsOnScreen() async throws {
        let id = makeID("movie")
        let server = DetailTestServer()
        await server.fail("detail:\(id)", with: URLError(.notConnectedToInternet))
        let model = ItemDetailViewModel(requests: server.requests)

        await model.loadDetail(contentId: id)
        XCTAssertNotNil(model.error)
        XCTAssertNil(model.detail)

        await server.set("detail:\(id)", Self.movie(id, title: "Film"))
        await model.loadDetail(contentId: id)
        XCTAssertNil(model.error, "a load that works clears the last error")
        XCTAssertEqual(model.detail?.title, "Film")

        await server.fail("detail:\(id)", with: URLError(.notConnectedToInternet))
        await model.loadDetail(contentId: id)
        XCTAssertNil(model.error, "a failed refresh leaves the page that is showing")
        XCTAssertEqual(model.detail?.title, "Film")
    }

    func testAFailedLoadOverACachedTitleShowsTheCachedTitle() async throws {
        let id = makeID("movie")
        let server = DetailTestServer()
        await server.fail("detail:\(id)", with: URLError(.timedOut))
        ResponseCache.shared.set(try Self.decode(ItemDetail.self, Self.movie(id, title: "Cached", played: true)),
                                 for: CacheKey.itemDetail(id))
        ResponseCache.shared.set(UserItemState(isFavorite: true, inWatchlist: true), for: CacheKey.itemUserState(id))
        let model = ItemDetailViewModel(requests: server.requests)

        await model.loadDetail(contentId: id)

        XCTAssertNil(model.error)
        XCTAssertEqual(model.detail?.title, "Cached")
        XCTAssertTrue(model.isWatched)
        XCTAssertTrue(model.isFavorite)
        XCTAssertTrue(model.inWatchlist)
    }

    func testAnOlderLoadsFailureShowsNoErrorOnceANewerLoadHasStarted() async throws {
        let id = makeID("movie")
        let server = DetailTestServer()
        await server.hold("detail:\(id)")
        let model = ItemDetailViewModel(requests: server.requests)

        let older = Task { await model.loadDetail(contentId: id) }
        await server.waitForRequests("detail:\(id)", count: 1)
        let newer = Task { await model.loadDetail(contentId: id) }
        await server.waitForRequests("detail:\(id)", count: 2)

        await server.fail("detail:\(id)", request: 0, with: URLError(.notConnectedToInternet))
        await older.value
        XCTAssertNil(model.error, "the newer load may still work")

        await server.fail("detail:\(id)", request: 1, with: URLError(.notConnectedToInternet))
        await newer.value
        XCTAssertNotNil(model.error, "the newest load's failure is the one shown")
    }

    func testACancelledLoadShowsNoError() async throws {
        let id = makeID("movie")
        let server = DetailTestServer()
        // The request fails for a reason of its own after the page has
        // gone, so only the cancelled load keeps its error off screen.
        await server.hold("detail:\(id)", answersAfterCancellation: true)
        let model = ItemDetailViewModel(requests: server.requests)

        let load = Task { await model.loadDetail(contentId: id) }
        await server.waitForRequests("detail:\(id)", count: 1)
        load.cancel()
        await server.fail("detail:\(id)", request: 0, with: URLError(.timedOut))
        await load.value

        XCTAssertNil(model.error)
        XCTAssertNil(model.detail)
    }

    func testACancelledRequestIsNotAnErrorHoweverItIsWrapped() async throws {
        let cancellations: [any Error] = [
            CancellationError(),
            URLError(.cancelled),
            HTTPError.network(underlying: URLError(.cancelled)),
            HTTPError.network(underlying: CancellationError()),
        ]
        for cancellation in cancellations {
            let id = makeID("movie")
            let server = DetailTestServer()
            await server.fail("detail:\(id)", with: cancellation)
            let model = ItemDetailViewModel(requests: server.requests)

            await model.loadDetail(contentId: id)

            XCTAssertNil(model.error, "\(cancellation)")
        }
    }

    // MARK: Changes made while loading

    func testAWatchedChangeMadeWhileLoadingKeepsItsFlag() async throws {
        // The write itself isn't sent here: the test takes the turn a
        // watched write takes, which is what a load checks.
        for change in ["none", "written", "pending"] {
            let id = makeID("movie")
            let server = DetailTestServer()
            await server.hold("detail:\(id)")
            let model = ItemDetailViewModel(requests: server.requests)

            let load = Task { await model.loadDetail(contentId: id) }
            await server.waitForRequests("detail:\(id)", count: 1)
            // The person marks the title unwatched while the load is out.
            switch change {
            case "written":
                model.isWatched = false
                model.watchedWriteTurn += 1
                model.successfulWatchedTurn = model.watchedWriteTurn
            case "pending":
                model.isWatched = false
                model.isWatchedWritePending = true
            default:
                break
            }
            await server.answer("detail:\(id)", Self.movie(id, title: "Film", played: true))
            await load.value

            XCTAssertEqual(model.detail?.title, "Film", change)
            XCTAssertEqual(model.isWatched, change == "none", "a payload from before the change can't undo it: \(change)")
        }
    }

    func testCatalogueProgressSurvivesOnlyARefusedWatchedChange() async throws {
        for succeeds in [false, true] {
            for catalogueFirst in [false, true] {
                let id = makeID("movie")
                let server = DetailTestServer()
                await server.hold("detail:\(id)")
                await server.hold("write")
                var requests = server.requests
                requests.setWatched = { _, _ in try await server.write() }
                let model = ItemDetailViewModel(requests: requests)
                model.detail = try Self.decode(ItemDetail.self, Self.movie(id, title: "Cached", played: false))
                model.detail?.userData?.positionSeconds = 60
                let load = Task { await model.loadDetail(contentId: id) }
                await server.waitForRequests("detail:\(id)", count: 1)
                let write = Task { await model.toggleWatched() }
                await server.waitForRequests("write", count: 1)
                let fresh = #"""
                {"contentId":"\#(id)","type":"movie","title":"Fresh",
                 "userData":{"played":false,"isInProgress":true,"positionSeconds":600}}
                """#
                if catalogueFirst {
                    await server.answer("detail:\(id)", fresh)
                    await load.value
                    XCTAssertTrue(model.isWatched)
                    XCTAssertEqual(model.detail?.userData?.positionSeconds, 0)
                }
                if succeeds {
                    await server.answer("write", "true")
                } else {
                    await server.fail("write", request: 0, with: URLError(.timedOut))
                }
                await write.value
                if !catalogueFirst {
                    await server.answer("detail:\(id)", fresh)
                    await load.value
                }
                XCTAssertEqual(model.detail?.title, "Fresh")
                XCTAssertEqual(model.isWatched, succeeds)
                XCTAssertEqual(model.detail?.userData?.played, succeeds)
                XCTAssertEqual(model.detail?.userData?.positionSeconds, succeeds ? 0 : 600)
            }
        }
    }

    /// Another episode's watched change that finishes during the load doesn't
    /// stop the fresh progress being restored when this title's change fails.
    func testFreshProgressIsRestoredAfterAnUnrelatedWatchedChange() async throws {
        let id = makeID("movie")
        let server = DetailTestServer()
        await server.hold("detail:\(id)")
        await server.hold("write")
        var requests = server.requests
        requests.setWatched = { _, _ in try await server.write() }
        let model = ItemDetailViewModel(requests: requests)
        model.detail = try Self.decode(ItemDetail.self, Self.movie(id, title: "Cached", played: false))
        model.detail?.userData?.positionSeconds = 60
        let load = Task { await model.loadDetail(contentId: id) }
        await server.waitForRequests("detail:\(id)", count: 1)
        // The other change: accepted, and not covering the shown title.
        model.watchedWriteTurn += 1
        model.successfulWatchedTurn = model.watchedWriteTurn
        let write = Task { await model.toggleWatched() }
        await server.waitForRequests("write", count: 1)
        await server.answer("detail:\(id)", #"""
        {"contentId":"\#(id)","type":"movie","title":"Fresh",
         "userData":{"played":false,"isInProgress":true,"positionSeconds":600}}
        """#)
        await load.value
        await server.fail("write", request: 0, with: URLError(.timedOut))
        await write.value
        XCTAssertEqual(model.detail?.userData?.positionSeconds, 600)
    }

    #if os(tvOS)
    /// Play on a series or season page opens the file the page shows, not
    /// the best one for the quality setting.
    func testAppleTVPlayAsksForTheShownFileWithoutAPick() throws {
        let item = try Self.decode(ItemDetail.self, #"""
        {"contentId":"pilot","type":"episode","title":"Pilot",
         "userData":{"positionSeconds":600,"isInProgress":true,"lastFileId":1},"versions":[
          {"fileId":1,"resolution":"720p","editionRaw":"Extended"},{"fileId":2,"resolution":"2160p"}
        ]}
        """#)
        let shown = try XCTUnwrap(TVDetailPlaybackRules.effectiveVersion(of: item, filePick: nil))
        XCTAssertEqual(shown.fileId, 1)
        let noPick = QueueEditionSelection(selected: nil, version: shown, audio: nil, audioFileID: nil)
        XCTAssertEqual(TVDetailPlaybackRules.playFileID(noPick, shown: shown), 1)

        let picked = try XCTUnwrap(TVDetailPlaybackRules.effectiveVersion(of: item, filePick: 2))
        let pick = QueueEditionSelection(selected: 2, version: picked, audio: nil, audioFileID: nil)
        XCTAssertEqual(TVDetailPlaybackRules.playFileID(pick, shown: picked), 2)
        XCTAssertNil(TVDetailPlaybackRules.playFileID(
            QueueEditionSelection(selected: nil, version: nil, audio: nil, audioFileID: nil), shown: nil
        ))
    }
    #endif

    func testAFavouriteChangeMadeWhileLoadingIsNotUndoneByTheLoadsAnswers() async throws {
        let id = makeID("movie")
        let server = DetailTestServer()
        await server.set("detail:\(id)", Self.movie(id, title: "Film"))
        await server.hold("favorite:\(id)")
        await server.hold("watchlist:\(id)")
        let model = ItemDetailViewModel(requests: server.requests)

        let load = Task { await model.loadDetail(contentId: id) }
        await server.waitForRequests("favorite:\(id)", count: 1)
        await server.waitForRequests("watchlist:\(id)", count: 1)
        await waitUntil { model.detail != nil }
        // What a tap on Favourite does before its write is sent.
        model.localChangeTurn += 1
        model.isFavorite = true
        await server.answer("favorite:\(id)", "false")
        await server.answer("watchlist:\(id)", "true")
        await load.value

        XCTAssertTrue(model.isFavorite, "the answer from before the tap is dropped")
        XCTAssertFalse(model.inWatchlist, "and so is its other half")
        XCTAssertNil(ResponseCache.shared.get(CacheKey.itemUserState(id), as: UserItemState.self))
    }

    func testFavouriteAndWatchlistAreSetOnlyWhenBothAnswer() async throws {
        let id = makeID("movie")
        let server = DetailTestServer()
        await server.set("detail:\(id)", Self.movie(id, title: "Film"))
        await server.set("favorite:\(id)", "true")
        await server.fail("watchlist:\(id)", with: URLError(.timedOut))
        let model = ItemDetailViewModel(requests: server.requests)

        await model.loadDetail(contentId: id)
        XCTAssertFalse(model.isFavorite, "half an answer changes nothing")
        XCTAssertNil(ResponseCache.shared.get(CacheKey.itemUserState(id), as: UserItemState.self))

        await server.set("watchlist:\(id)", "true")
        await model.loadDetail(contentId: id)
        XCTAssertTrue(model.isFavorite)
        XCTAssertTrue(model.inWatchlist)
        let cached = ResponseCache.shared.get(CacheKey.itemUserState(id), as: UserItemState.self)
        XCTAssertEqual(cached?.isFavorite, true)
        XCTAssertEqual(cached?.inWatchlist, true)
    }

    func testAnotherTitlesLateAnswersNeverSetThisTitlesFlags() async throws {
        let (first, second) = (makeID("first"), makeID("second"))
        let server = DetailTestServer()
        await server.set("detail:\(first)", Self.movie(first, title: "First"))
        await server.hold("favorite:\(first)")
        await server.set("watchlist:\(first)", "true")
        await server.set("detail:\(second)", Self.movie(second, title: "Second"))
        await server.set("favorite:\(second)", "false")
        await server.set("watchlist:\(second)", "false")
        let model = ItemDetailViewModel(requests: server.requests)

        let firstLoad = Task { await model.loadDetail(contentId: first) }
        await server.waitForRequests("favorite:\(first)", count: 1)
        await waitUntil { model.detail?.contentId == first }
        await model.loadDetail(contentId: second)
        XCTAssertEqual(model.detail?.title, "Second")

        await server.answer("favorite:\(first)", "true")
        await firstLoad.value

        XCTAssertFalse(model.isFavorite)
        XCTAssertFalse(model.inWatchlist)
        XCTAssertNil(ResponseCache.shared.get(CacheKey.itemUserState(first), as: UserItemState.self))
    }

    // MARK: Playback details

    func testCachedPlaybackDetailsArePublishedWithTheTitle() async throws {
        let id = makeID("movie")
        let server = DetailTestServer()
        await server.set("detail:\(id)", Self.movie(id, title: "Film"))
        await server.hold("watch:\(id)")
        ResponseCache.shared.set(try Self.decode(WatchDetail.self, Self.watch(id, fileID: 5)),
                                 for: CacheKey.itemWatchDetail(id))
        let model = ItemDetailViewModel(requests: server.requests)

        await model.loadDetail(contentId: id)
        XCTAssertEqual(model.detail?.versions?.map(\.fileId), [5], "the selectors fill in before the request answers")

        await server.waitForRequests("watch:\(id)", count: 1)
        await server.answer("watch:\(id)", Self.watch(id, fileID: 6))
        await waitUntil { model.detail?.versions?.first?.fileId == 6 }
        XCTAssertEqual(model.detail?.versions?.map(\.fileId), [6])
    }

    func testANewerLoadStopsTheOlderLoadsPlaybackDetailsFromBeingPublished() async throws {
        let id = makeID("movie")
        let server = DetailTestServer()
        await server.set("detail:\(id)", Self.movie(id, title: "Film"))
        // A stopped request that had already been answered still returns
        // its answer, which is the case the turn check is for.
        await server.hold("watch:\(id)", answersAfterCancellation: true)
        let model = ItemDetailViewModel(requests: server.requests)

        await model.loadDetail(contentId: id)
        await server.waitForRequests("watch:\(id)", count: 1)
        await server.set("detail:\(id)", Self.movie(id, title: "Refreshed"))
        let refresh = Task { await model.loadDetail(contentId: id) }
        // Apple TV also asks for a painted title's playback details beside
        // the catalogue request, before the request that follows it.
        #if os(tvOS)
        let requests = 3
        #else
        let requests = 2
        #endif
        await server.waitForRequests("watch:\(id)", count: requests)

        await server.answer("watch:\(id)", request: 0, Self.watch(id, fileID: 1))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.detail?.title, "Refreshed")
        XCTAssertNil(model.detail?.versions?.first, "the older load's playback details aren't merged in")

        for request in 1..<requests {
            await server.answer("watch:\(id)", request: request, Self.watch(id, fileID: 2))
        }
        await refresh.value
        await waitUntil { model.detail?.versions?.first?.fileId == 2 }
        XCTAssertEqual(model.detail?.title, "Refreshed")
        XCTAssertEqual(model.detail?.versions?.map(\.fileId), [2])
    }

    func testMovieWatchedWriteClearsResumeEvenWhenWatchDetailsArriveLate() async throws {
        let id = makeID("movie")
        let server = DetailTestServer()
        await server.set("detail:\(id)", Self.movie(id, title: "Film"))
        await server.hold("watch:\(id)")
        var requests = server.requests
        requests.setWatched = { _, _ in }
        let model = ItemDetailViewModel(requests: requests)
        await model.loadDetail(contentId: id)
        model.detail?.userData = try Self.decode(LeafItemUserData.self,
            #"{"isInProgress":true,"positionSeconds":1800,"durationSeconds":3600,"lastFileId":7}"#)
        await model.toggleWatched()
        await server.answer("watch:\(id)", Self.watch(id, fileID: 7))
        await waitUntil { model.detail?.versions?.first?.fileId == 7 }
        XCTAssertTrue(model.isWatched)
        XCTAssertEqual(model.detail?.userData?.played, true)
        XCTAssertEqual(model.detail?.userData?.positionSeconds, 0)
        XCTAssertEqual(model.detail?.userData?.durationSeconds, 3600)
        XCTAssertNil(model.detail?.userData?.resumeFileId)
    }

    func testParentWatchedWritesCoverTheEpisodeAndRestoreItsProgressOnFailure() async throws {
        let id = makeID("show")
        for target in [id, "\(id)-season-1", "\(id)-season-2"] {
            let server = DetailTestServer()
            await server.hold("write")
            var requests = server.requests
            requests.setWatched = { _, _ in try await server.write() }
            let model = ItemDetailViewModel(requests: requests)
            model.detail = try Self.decode(ItemDetail.self, #"""
            {"contentId":"\#(id)-s1e1","type":"episode","title":"Pilot","seriesId":"\#(id)","seasonNumber":1,
             "userData":{"played":false,"isInProgress":true,"positionSeconds":1800}}
            """#)
            model.seriesIdInUse = id
            model.seasons = try Self.decode(SeasonsResponse.self, Self.seasons(id, playedSeasons: [])).seasons
            let before = model.detail?.userData
            let write = Task { await model.setEpisodeWatched(contentId: target, played: true) }
            await waitUntil { model.isWatchedWritePending }
            let covered = target != "\(id)-season-2"
            XCTAssertEqual(model.isWatched, covered)
            XCTAssertEqual(model.detail?.userData?.positionSeconds, covered ? 0 : 1800)
            XCTAssertEqual(model.detail?.userData?.isInProgress, !covered)
            await server.fail("write", request: 0, with: URLError(.timedOut))
            let succeeded = await write.value
            XCTAssertFalse(succeeded)
            XCTAssertFalse(model.isWatched)
            XCTAssertEqual(model.detail?.userData, before)
        }
    }

    /// A failed write to another season leaves the shown episode's fresh
    /// progress from a refresh that arrived during it.
    func testAFailedWriteToAnotherSeasonKeepsTheEpisodesFreshProgress() async throws {
        let id = makeID("show")
        let server = DetailTestServer()
        await server.hold("write")
        var requests = server.requests
        requests.setWatched = { _, _ in try await server.write() }
        let model = ItemDetailViewModel(requests: requests)
        model.detail = try Self.decode(ItemDetail.self, #"""
        {"contentId":"\#(id)-s1e1","type":"episode","title":"Pilot","seriesId":"\#(id)","seasonNumber":1,
         "userData":{"played":false,"isInProgress":true,"positionSeconds":60}}
        """#)
        model.seriesIdInUse = id
        model.seasons = try Self.decode(SeasonsResponse.self, Self.seasons(id, playedSeasons: [])).seasons
        let write = Task { await model.setEpisodeWatched(contentId: "\(id)-season-2", played: true) }
        await waitUntil { model.isWatchedWritePending }
        XCTAssertFalse(model.pendingWriteCoversLeaf)
        // What a refresh publishes for the shown episode during the write.
        model.detail?.userData?.positionSeconds = 600
        await server.fail("write", request: 0, with: URLError(.timedOut))
        let succeeded = await write.value
        XCTAssertFalse(succeeded)
        XCTAssertEqual(model.detail?.userData?.positionSeconds, 600)
    }

    func testSeasonWatchedFlagFollowsCompletePagesAndRollsBack() async throws {
        let id = makeID("show")
        var requests = DetailTestServer().requests
        requests.setWatched = { _, played in if !played { throw URLError(.timedOut) } }
        let model = ItemDetailViewModel(requests: requests)
        model.detail = try Self.decode(ItemDetail.self, #"""
        {"contentId":"\#(id)-season-1","type":"season","title":"Season 1","seriesId":"\#(id)","seasonNumber":1}
        """#)
        model.seasons = try Self.decode(SeasonsResponse.self, Self.seasons(id, playedSeasons: [])).seasons
        model.selectedSeason = model.seasons.first { $0.seasonNumber == 1 }
        let page = try Self.decode(EpisodesResponse.self, Self.episodes(id, season: 1)).episodes
        model.episodes = [page[0]]
        _ = await model.setEpisodeWatched(contentId: page[0].contentId, played: true)
        XCTAssertFalse(model.isWatched)
        model.episodes.append(page[1])
        _ = await model.setEpisodeWatched(contentId: page[1].contentId, played: true)
        XCTAssertTrue(model.isWatched)
        XCTAssertEqual(model.selectedSeason?.userData?.played, true)
        let succeeded = await model.setEpisodeWatched(contentId: page[1].contentId, played: false)
        XCTAssertFalse(succeeded)
        XCTAssertTrue(model.isWatched)
        XCTAssertEqual(model.selectedSeason?.userData?.played, true)
    }

    func testNewSeasonSelectionWinsOverInitialAndPreservedSelections() async throws {
        for preserve in [false, true] {
            let id = makeID("show")
            let server = DetailTestServer()
            await server.hold("seasons:\(id)")
            let model = ItemDetailViewModel(requests: server.requests)
            let item = try Self.decode(ItemDetail.self, Self.series(id))
            let list = Self.seasons(id, playedSeasons: [])
            model.seasons = try Self.decode(SeasonsResponse.self, list).seasons.sortedForDisplay()
            model.selectedSeason = model.seasons[0]
            model.episodesBySeason[2] = try Self.decode(EpisodesResponse.self, Self.episodes(id, season: 2)).episodes
            let load = Task { await model.runFollowUp(for: item, contentId: id, preserveSeasonSelection: preserve, pooled: true) }
            await server.waitForRequests("seasons:\(id)", count: 1)
            await model.selectSeason(model.seasons[1])
            await server.answer("seasons:\(id)", list)
            await load.value
            XCTAssertEqual(model.selectedSeason?.seasonNumber, 2)
            XCTAssertEqual(model.episodes.map(\.seasonNumber), [2, 2])
        }
    }

    func testWatchedWriteReplacesTheFirstSeasonListBeforeTheOldOneAnswers() async throws {
        try await checkInterruptedSeasonList(cached: false)
    }

    #if os(iOS)
    func testWatchedWriteReplacesARefreshWithCachedSeasonsButNoSelection() async throws {
        try await checkInterruptedSeasonList(cached: true)
    }
    #endif

    private func checkInterruptedSeasonList(cached: Bool) async throws {
        let id = makeID("show")
        let server = DetailTestServer()
        await server.hold("seasons:\(id)")
        await server.set("episodes:\(id):1", Self.episodes(id, season: 1))
        var requests = server.requests
        requests.setWatched = { _, _ in }
        let model = ItemDetailViewModel(requests: requests)
        model.detail = try Self.decode(ItemDetail.self, Self.series(id))
        model.seriesIdInUse = id
        if cached {
            let list = try Self.decode(SeasonsResponse.self, Self.seasons(id, playedSeasons: []))
            ResponseCache.shared.set(list, for: CacheKey.itemSeasons(id))
            model.hydrateFromCache(contentId: id)
            XCTAssertFalse(model.seasons.isEmpty)
            XCTAssertNil(model.selectedSeason)
        }
        let original = Task { await model.loadSeasonList(seriesId: id, autoSelect: true, pooled: true) }
        await server.waitForRequests("seasons:\(id)", count: 1)
        let write = Task { await model.toggleWatched() }
        await server.waitForRequests("seasons:\(id)", count: 2)
        await server.answer("seasons:\(id)", request: 1, Self.seasons(id, playedSeasons: [1, 2, 3]))
        await write.value
        await server.answer("seasons:\(id)", request: 0, Self.seasons(id, playedSeasons: []))
        await original.value
        XCTAssertEqual(model.selectedSeason?.userData?.played, true)
        XCTAssertEqual(model.episodes.count, 2)
        let log = await server.log
        XCTAssertTrue(log.contains("seasons:\(id) pooled=false"))
    }

    func testSeasonAndEpisodeKeepTheirOwnSeasonWhenAWriteInterruptsTheFirstList() async throws {
        for type in ["season", "episode"] {
            for writeFirst in [false, true] {
                let id = makeID("show")
                let server = DetailTestServer()
                await server.hold("write")
                let list = Self.seasons(id, playedSeasons: [2])
                if writeFirst {
                    await server.set("seasons:\(id)", list)
                } else {
                    await server.hold("seasons:\(id)")
                    await server.answer("seasons:\(id)", request: 1, list)
                }
                await server.set("episodes:\(id):2", Self.episodes(id, season: 2))
                var requests = server.requests
                requests.setWatched = { _, _ in try await server.write() }
                let model = ItemDetailViewModel(requests: requests)
                let item = try Self.decode(ItemDetail.self, #"""
                {"contentId":"\#(id)-item","type":"\#(type)","title":"Title","seriesId":"\#(id)","seasonNumber":2}
                """#)
                model.detail = item
                model.seriesIdInUse = id
                func followUp() async {
                    await model.runFollowUp(for: item, contentId: item.contentId, preserveSeasonSelection: false, pooled: true)
                }
                let original = Task {
                    if !writeFirst { await followUp() }
                }
                if !writeFirst { await server.waitForRequests("seasons:\(id)", count: 1) }
                let write = Task { await model.toggleWatched() }
                await server.waitForRequests("write", count: 1)
                if writeFirst { await followUp() }
                await server.answer("write", "true")
                await write.value
                if !writeFirst {
                    await server.answer("seasons:\(id)", Self.seasons(id, playedSeasons: []))
                }
                await original.value
                XCTAssertNil(model.initialSeasonList)
                XCTAssertEqual(model.seasons.count, 3)
                XCTAssertEqual(model.selectedSeason?.seasonNumber, 2)
                XCTAssertEqual(model.selectedSeason?.userData?.played, true)
                XCTAssertEqual(model.episodes.map(\.seasonNumber), [2, 2])
                let log = await server.log
                XCTAssertTrue(log.contains("seasons:\(id) pooled=false"))
                XCTAssertFalse(log.contains { $0.hasPrefix("episodes:\(id):1 ") })
            }
        }
    }

    func testVersionChangeRequiresOneMatchingAudioLanguageAndTitle() throws {
        let item = try Self.decode(ItemDetail.self, #"""
        {"contentId":"pilot","type":"episode","title":"Pilot","versions":[
          {"fileId":1,"audioTracks":[{"language":"fr","title":"Main"}]},
          {"fileId":2,"audioTracks":[{"language":"en","title":"Main"},{"language":"fra","title":"MAIN"}]},
          {"fileId":3,"audioTracks":[{"language":"fr","title":"Main"},{"language":"fr","title":"Main"}]},
          {"fileId":4,"audioTracks":[{"language":"fr","title":"Commentary"}]}
        ]}
        """#)
        let versions = try XCTUnwrap(item.versions)
        func pick(_ target: FileVersion) -> Int? {
            DetailVersionSelection.audioIndex(0, fileID: 1, versions: versions, switchingTo: target)
        }
        XCTAssertEqual(pick(versions[0]), 0)
        XCTAssertEqual(pick(versions[1]), 1)
        XCTAssertNil(pick(versions[2]))
        XCTAssertNil(pick(versions[3]))
        #if os(iOS)
        let session = MobileDetailSession()
        session.chooseMovieVersion(1, detail: item)
        session.chooseMovieAudio(0, detail: item)
        session.chooseMovieVersion(2, detail: item)
        XCTAssertEqual(session.movieAudioIndex, 1)
        XCTAssertEqual(session.movieAudioFileID, 2)
        session.nextUpDetail = WatchDetail(catalogItem: item)
        session.chooseNextUpVersion(1)
        session.chooseNextUpAudio(0)
        session.chooseNextUpVersion(2)
        XCTAssertEqual(session.nextUpAudioIndex, 1)
        XCTAssertEqual(session.nextUpAudioFileID, 2)
        session.chooseNextUpVersion(3)
        XCTAssertNil(session.nextUpAudioIndex)
        XCTAssertNil(session.nextUpAudioFileID)
        #endif
    }

    func testReplacedResumeFileDropsAudioWithoutPinningTheNewFile() throws {
        let item = try Self.decode(ItemDetail.self, #"""
        {"contentId":"pilot","type":"episode","title":"Pilot",
         "userData":{"positionSeconds":600,"lastFileId":1},"versions":[
          {"fileId":1,"audioTracks":[{"language":"fr"}]},
          {"fileId":2,"audioTracks":[{"language":"en"}]}
        ]}
        """#)
        let versions = try XCTUnwrap(item.versions)
        let unchanged = QueueEditionSelection(selected: nil, version: versions[0], audio: 0, audioFileID: 1)
        XCTAssertEqual(unchanged.fileID, 1)
        XCTAssertEqual(unchanged.audio, 0)
        let replaced = QueueEditionSelection(selected: nil, version: versions[1], audio: 0, audioFileID: 1)
        XCTAssertNil(replaced.fileID)
        XCTAssertNil(replaced.audio)
        let explicit = QueueEditionSelection(selected: 1, version: versions[1], audio: 0, audioFileID: 1)
        XCTAssertEqual(explicit.fileID, 2)
        XCTAssertNil(explicit.audio)
        #if os(iOS)
        let session = MobileDetailSession()
        let episode = try Self.decode(EpisodeListItem.self, #"{"contentId":"pilot","seasonNumber":1,"episodeNumber":1}"#)
        let season = try Self.decode(ItemDetail.self, #"{"contentId":"s1","type":"season","title":"Season 1"}"#)
        session.model.episodes = [episode]
        session.nextUpDetail = WatchDetail(catalogItem: item)
        session.chooseNextUpAudio(0)
        XCTAssertEqual(session.nextUpAudioFileID, 1)
        session.nextUpDetail = try Self.decode(WatchDetail.self, #"""
        {"contentId":"pilot","type":"episode","title":"Pilot","versions":[{"fileId":2,"audioTracks":[{"language":"en"}]}]}
        """#)
        let play = try XCTUnwrap(session.episodeSelection(episode, isSeries: false))
        let queue = session.queueEntry(for: episode, in: season)
        XCTAssertNil(play.fileID)
        XCTAssertNil(play.audio)
        XCTAssertEqual(queue.preferredFileId, play.fileID)
        XCTAssertEqual(queue.audioTrackIndex, play.audio)
        session.nextUpDetail = try Self.decode(WatchDetail.self, Self.watch("another", fileID: 1))
        XCTAssertNil(session.episodeSelection(episode, isSeries: false))
        #endif
    }

    #if os(iOS)
    func testMobileResumeIgnoresAnInProgressFlagOutsideTheResumeWindow() throws {
        var data = try Self.decode(LeafItemUserData.self, #"{"isInProgress":true,"durationSeconds":100}"#)
        for position in [1.0, 30, 31, 94, 95, 100] {
            data.positionSeconds = position
            let expected = position > 30 && position < 95 ? position : nil
            XCTAssertEqual(MobileDetailSession.displayResumePosition(data), expected)
            XCTAssertEqual(MobileDetailSession.playerResumePosition(data), expected)
        }
    }
    #endif

    // MARK: Series, seasons and episodes

    func testPartlyWatchedRegularSeasonOpensBeforePartlyWatchedSpecials() throws {
        let seasons = try JSONDecoder().decode([Season].self, from: Data(#"""
        [
          {"contentId":"specials","seasonNumber":0,"episodeCount":2,"userData":{"played":false,"watchedCount":1}},
          {"contentId":"one","seasonNumber":1,"episodeCount":8},
          {"contentId":"two","seasonNumber":2,"episodeCount":8,"userData":{"played":false,"watchedCount":3}}
        ]
        """#.utf8))
        let model = ItemDetailViewModel()
        XCTAssertEqual(model.preferredInitialSeason(seasons: seasons)?.seasonNumber, 2)
        XCTAssertEqual(model.preferredInitialSeason(seasons: Array(seasons.prefix(2)))?.seasonNumber, 0)
        model.initialResumeSeasonNumber = 0
        XCTAssertEqual(model.preferredInitialSeason(seasons: seasons)?.seasonNumber, 0)
    }

    func testASeriesLoadsItsSeasonsAndOpensTheFirstUnwatchedOne() async throws {
        let id = makeID("series")
        let server = DetailTestServer()
        await server.set("detail:\(id)", Self.series(id))
        await server.set("seasons:\(id)", Self.seasons(id, playedSeasons: [1]))
        await server.set("episodes:\(id):2", Self.episodes(id, season: 2))
        let model = ItemDetailViewModel(requests: server.requests)

        await model.loadDetail(contentId: id)

        XCTAssertEqual(model.seriesIdInUse, id)
        XCTAssertEqual(model.seasons.map(\.seasonNumber), [1, 2, 3])
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 2)
        XCTAssertEqual(model.shownSeasonNumber, 2)
        XCTAssertEqual(model.episodes.map(\.episodeNumber), [1, 2], "sorted, whatever order the server sent")
        XCTAssertFalse(model.isLoadingEpisodes)
        XCTAssertNotNil(ResponseCache.shared.get(CacheKey.itemSeasons(id), as: SeasonsResponse.self))
        let otherSeasons = await server.count("episodes:\(id):1")
        XCTAssertEqual(otherSeasons, 0)
        let watchRequests = await server.count("watch:\(id)")
        XCTAssertEqual(watchRequests, 0, "a series has no playback details of its own")
    }

    func testARefreshKeepsTheSeasonThePersonChose() async throws {
        let id = makeID("series")
        let server = DetailTestServer()
        await server.set("detail:\(id)", Self.series(id))
        await server.set("seasons:\(id)", Self.seasons(id, playedSeasons: [1]))
        await server.set("episodes:\(id):1", Self.episodes(id, season: 1))
        await server.set("episodes:\(id):2", Self.episodes(id, season: 2))
        let model = ItemDetailViewModel(requests: server.requests)
        await model.loadDetail(contentId: id)
        let firstSeason = try XCTUnwrap(model.seasons.first { $0.seasonNumber == 1 })
        await model.selectSeason(firstSeason)
        XCTAssertEqual(model.episodes.map(\.seasonNumber), [1, 1])

        await model.loadDetail(contentId: id, preserveSeasonSelection: true)
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 1, "coming back from the player keeps the season")
        XCTAssertEqual(model.episodes.map(\.seasonNumber), [1, 1])

        await model.loadDetail(contentId: id)
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 2, "a fresh open goes back to the usual season")
        XCTAssertEqual(model.episodes.map(\.seasonNumber), [2, 2])
    }

    func testAnEpisodeLoadsItsSeasonAndSeriesArtworkWhichAnotherTitleClears() async throws {
        let (episode, seriesID, movie) = (makeID("episode"), makeID("series"), makeID("movie"))
        let server = DetailTestServer()
        await server.set("detail:\(episode)", #"""
        {"contentId":"\#(episode)","type":"episode","title":"Pilot","seriesId":"\#(seriesID)","seasonNumber":2,"episodeNumber":1}
        """#)
        await server.set("detail:\(seriesID)", #"""
        {"contentId":"\#(seriesID)","type":"series","title":"Show","posterUrl":"https://img.invalid/poster.jpg","posterThumbhash":"hash"}
        """#)
        await server.set("seasons:\(seriesID)", Self.seasons(seriesID, playedSeasons: []))
        await server.set("episodes:\(seriesID):2", Self.episodes(seriesID, season: 2))
        await server.set("detail:\(movie)", Self.movie(movie, title: "Film"))
        let model = ItemDetailViewModel(requests: server.requests)

        await model.loadDetail(contentId: episode)

        XCTAssertEqual(model.seriesIdInUse, seriesID)
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 2)
        XCTAssertEqual(model.episodes.map(\.episodeNumber), [1, 2])
        XCTAssertEqual(model.episodeSeriesPosterUrl, "https://img.invalid/poster.jpg")
        XCTAssertEqual(model.episodeSeriesPosterThumbhash, "hash")
        let log = await server.log
        XCTAssertTrue(log.contains("detail:\(seriesID) extras=false pooled=true"), "\(log)")

        await model.loadDetail(contentId: movie)
        XCTAssertEqual(model.detail?.title, "Film")
        XCTAssertNil(model.episodeSeriesPosterUrl, "the last episode's series artwork doesn't stay under another title")
        XCTAssertNil(model.episodeSeriesPosterThumbhash)
    }

    // MARK: Continue Watching

    func testAContinueWatchingLoadShowsItsSeasonBesideTheTitleAndKeepsTheIntentUntilTheTitleLoads() async throws {
        let id = makeID("series")
        let server = DetailTestServer()
        await server.hold("detail:\(id)")
        await server.set("seasons:\(id)", Self.seasons(id, playedSeasons: []))
        await server.set("episodes:\(id):3", Self.episodes(id, season: 3))
        let model = ItemDetailViewModel(requests: server.requests)
        model.initialResumeSeasonNumber = 3

        let load = Task { await model.loadDetail(contentId: id) }
        await waitUntil { model.selectedSeason?.seasonNumber == 3 && !model.episodes.isEmpty }
        XCTAssertNil(model.detail, "the season is shown before the title answers")
        XCTAssertEqual(model.episodes.map(\.seasonNumber), [3, 3])
        XCTAssertEqual(model.initialResumeSeasonNumber, 3, "kept while the title can still fail")

        await server.answer("detail:\(id)", Self.series(id))
        await load.value

        XCTAssertEqual(model.detail?.contentId, id)
        XCTAssertNil(model.initialResumeSeasonNumber)
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 3)
        let seasonRequests = await server.count("seasons:\(id)")
        let pageRequests = await server.count("episodes:\(id):3")
        XCTAssertEqual([seasonRequests, pageRequests], [1, 1], "nothing is asked for twice")
    }

    func testAContinueWatchingLoadKeepsItsSeasonForARetryWhenTheTitleFails() async throws {
        let id = makeID("series")
        let server = DetailTestServer()
        await server.fail("detail:\(id)", with: URLError(.notConnectedToInternet))
        await server.set("seasons:\(id)", Self.seasons(id, playedSeasons: []))
        await server.set("episodes:\(id):3", Self.episodes(id, season: 3))
        let model = ItemDetailViewModel(requests: server.requests)
        model.initialResumeSeasonNumber = 3

        await model.loadDetail(contentId: id)

        XCTAssertNotNil(model.error)
        XCTAssertEqual(model.initialResumeSeasonNumber, 3)
    }

    func testAContinueWatchingLoadFallsBackToTheUsualLoadWhenItsSeasonPageFails() async throws {
        let id = makeID("series")
        let server = DetailTestServer()
        await server.set("detail:\(id)", Self.series(id))
        await server.set("seasons:\(id)", Self.seasons(id, playedSeasons: []))
        await server.hold("episodes:\(id):3")
        let model = ItemDetailViewModel(requests: server.requests)
        model.initialResumeSeasonNumber = 3

        let load = Task { await model.loadDetail(contentId: id) }
        await server.waitForRequests("episodes:\(id):3", count: 1)
        await server.fail("episodes:\(id):3", request: 0, with: URLError(.timedOut))
        // The usual load asks for the season list and the page again.
        await server.waitForRequests("episodes:\(id):3", count: 2)
        await server.answer("episodes:\(id):3", request: 1, Self.episodes(id, season: 3))
        await load.value

        XCTAssertEqual(model.detail?.contentId, id)
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 3, "still the season the card opened")
        XCTAssertEqual(model.episodes.map(\.episodeNumber), [1, 2])
        XCTAssertFalse(model.isLoadingEpisodes)
        let seasonRequests = await server.count("seasons:\(id)")
        XCTAssertEqual(seasonRequests, 2)
    }

    #if os(tvOS)
    func testFailedSeasonLoadRestoresSelectorsAfterParentReset() async throws {
        for watchOnly in [false, true] {
            let id = makeID("season-start")
            let json = #"{"contentId":"\#(id)","type":"episode","title":"Pilot","versions":[{"fileId":42}]}"#
            if watchOnly {
                ResponseCache.shared.set(try Self.decode(WatchDetail.self, json), for: CacheKey.itemWatchDetail(id))
            } else {
                ResponseCache.shared.set(try Self.decode(ItemDetail.self, json), for: CacheKey.itemDetail(id))
            }
            let server = DetailTestServer()
            await server.hold("detail:\(id)")
            var nextUp = TVDetailNextUp()
            let load = Task {
                await TVDetailPlaybackRules.loadSeasonNextUp(id, requests: server.requests) { nextUp = $0 }
            }
            await server.waitForRequests("detail:\(id)", count: 1)
            XCTAssertEqual(nextUp.detail?.versions?.first?.fileId, 42)
            nextUp = TVDetailNextUp()
            await server.fail("detail:\(id)", request: 0, with: URLError(.timedOut))
            await load.value
            XCTAssertEqual(nextUp.detail?.contentId, id)
            XCTAssertEqual(nextUp.detail?.versions?.first?.fileId, 42)
            XCTAssertTrue(nextUp.isLoaded)
            XCTAssertFalse(nextUp.isLoading)
            if watchOnly {
                XCTAssertNil(ResponseCache.shared.get(CacheKey.itemDetail(id), as: ItemDetail.self))
            }
        }
    }

    /// Theatrical (2) was watched on another device. The season's list says so
    /// while the episode's own details, cached from before, are being read
    /// again and after that fails.
    func testTheListsNewerProgressChoosesTheCutWhileTheDetailsAreOld() async throws {
        let id = makeID("cuts")
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = EditionMemory(defaults: defaults) { "one" }
        ResponseCache.shared.set(try Self.decode(ItemDetail.self, #"""
            {"contentId":"\#(id)","type":"episode","title":"Pilot","seriesId":"show",
             "versions":[{"fileId":1,"editionKey":"extended"},{"fileId":2,"editionKey":"theatrical"}],
             "userData":{"positionSeconds":600,"durationSeconds":7200,"lastFileId":1}}
            """#), for: CacheKey.itemDetail(id))
        let listed = try Self.decode(LeafItemUserData.self, #"{"positionSeconds":3600,"durationSeconds":7200,"lastFileId":2}"#)
        let unnamed = try Self.decode(LeafItemUserData.self, #"{"positionSeconds":3600,"durationSeconds":7200}"#)
        let server = DetailTestServer()
        await server.hold("detail:\(id)")
        var nextUp = TVDetailNextUp()
        func check(line: UInt = #line) {
            func shown(_ pick: Int?, _ progress: LeafItemUserData) -> (file: Int?, startsOver: Bool) {
                let version = TVDetailPlaybackRules.effectiveVersion(of: nextUp.detail, filePick: pick, listed: progress,
                                                                     memory: memory)
                return (version?.fileId, TVDetailPlaybackRules.startsOver(
                    version, contentId: id, seriesId: "show", versions: nextUp.detail?.versions, userData: progress,
                    memory: memory
                ))
            }
            XCTAssertEqual(shown(nil, listed).file, 2, line: line)
            XCTAssertFalse(shown(nil, listed).startsOver, line: line)
            XCTAssertEqual(shown(1, listed).file, 1, "a pick", line: line)
            XCTAssertTrue(shown(1, listed).startsOver, line: line)
            XCTAssertEqual(shown(nil, unnamed).file, 1, "a list that names no file", line: line)
        }
        let load = Task {
            await TVDetailPlaybackRules.loadSeasonNextUp(id, requests: server.requests) { nextUp = $0 }
        }
        await server.waitForRequests("detail:\(id)", count: 1)
        XCTAssertTrue(nextUp.isLoading)
        check()
        await server.fail("detail:\(id)", request: 0, with: URLError(.timedOut))
        await load.value
        XCTAssertFalse(nextUp.isLoading)
        check()
    }

    func testSeasonIgnoresAnotherEpisodesCachedWatchResponse() async throws {
        let id = makeID("requested")
        let other = try Self.decode(WatchDetail.self, Self.watch(makeID("other"), fileID: 9))
        ResponseCache.shared.set(other, for: CacheKey.itemWatchDetail(id))
        await TVDetailPlaybackRules.loadSeasonNextUp(id, requests: DetailTestServer().requests) { state in
            XCTAssertNil(state.detail)
        }
    }

    func testSeasonSelectorsKeepVersionsOnlyForTheRequestedEpisode() throws {
        let id = makeID("episode")
        func detail(_ contentId: String, files: String) throws -> ItemDetail {
            try Self.decode(ItemDetail.self, #"{"contentId":"\#(contentId)","type":"episode","title":"Episode","versions":[\#(files)]}"#)
        }
        let catalogue = try detail(id, files: #"{"fileId":7},{"fileId":8}"#)
        let cached = try detail(id, files: #"{"fileId":9}"#)
        let empty = try detail(id, files: "")
        let other = try detail(makeID("other"), files: #"{"fileId":10}"#)

        let fallback = TVDetailPlaybackRules.seasonPlaybackDetail(for: id, cached: other, catalogue: catalogue)
        XCTAssertEqual(fallback?.versions?.map(\.fileId), [7, 8])
        let kept = TVDetailPlaybackRules.seasonPlaybackDetail(for: id, enriched: empty, cached: cached, catalogue: catalogue)
        XCTAssertEqual(kept?.versions?.map(\.fileId), [9])
        XCTAssertNil(TVDetailPlaybackRules.seasonPlaybackDetail(for: id, cached: other))
        let fresh = TVDetailPlaybackRules.seasonPlaybackDetail(for: id, enriched: catalogue, cached: cached)
        XCTAssertEqual(fresh?.versions?.map(\.fileId), [7, 8])
    }

    func testOnlyAFreshEpisodeListAnswersForItsFavourites() async throws {
        let id = makeID("listed")
        let server = DetailTestServer()
        await server.set("episodes:\(id):2", """
            {"episodes":[{"contentId":"\(id)-1","seasonNumber":2,"episodeNumber":1,"isFavorite":false},
             {"contentId":"\(id)-2","seasonNumber":2,"episodeNumber":2,"isFavorite":true},
             {"contentId":"\(id)-3","seasonNumber":2,"episodeNumber":3}]}
            """)
        for episode in 1...3 { await server.set("favorite:\(id)-\(episode)", "true") }
        let model = ItemDetailViewModel(requests: server.requests)
        model.seriesIdInUse = id
        let seasons = try Self.decode(SeasonsResponse.self, Self.seasons(id, playedSeasons: []))
        let season = try XCTUnwrap(seasons.seasons.first { $0.seasonNumber == 2 })

        await model.selectSeason(season, forceRefresh: true)
        await model.favoriteRefresh?.value
        XCTAssertEqual(model.episodeFavoriteStates, ["\(id)-1": false, "\(id)-2": true, "\(id)-3": true])
        let asked = await server.count("favorite:\(id)-1")
        XCTAssertEqual(asked, 0, "the list had just answered")

        // A later visit keeps the page but not the flags. Episode 1 was made
        // a favourite in between, so the kept list's "false" is out of date.
        model.episodeFavoriteStates = [:]
        await model.selectSeason(season)
        await model.favoriteRefresh?.value
        XCTAssertEqual(model.episodeFavoriteStates["\(id)-1"], true)
    }

    func testSelectingAPrefetchedSeasonRefreshesItsEpisodeFavouritesWithoutReloadingIt() async throws {
        let id = makeID("prefetched")
        let server = DetailTestServer()
        await server.set("favorite:\(id)-s2e1", "true")
        let model = ItemDetailViewModel(requests: server.requests)
        model.seriesIdInUse = id
        let seasons = try Self.decode(SeasonsResponse.self, Self.seasons(id, playedSeasons: []))
        let season = try XCTUnwrap(seasons.seasons.first { $0.seasonNumber == 2 })
        model.episodesBySeason[2] = try Self.decode(EpisodesResponse.self, Self.episodes(id, season: 2)).episodes

        await model.selectSeason(season)
        await model.favoriteRefresh?.value
        XCTAssertEqual(model.episodeFavoriteStates["\(id)-s2e1"], true)
        let loads = await server.count("episodes:\(id):2")
        XCTAssertEqual(loads, 0)
    }

    func testContinueWatchingRefreshesThePublishedEpisodesFavourites() async {
        let id = makeID("resume")
        let server = DetailTestServer()
        await server.set("seasons:\(id)", Self.seasons(id, playedSeasons: []))
        await server.set("episodes:\(id):3", Self.episodes(id, season: 3))
        await server.set("favorite:\(id)-s3e2", "true")
        let model = ItemDetailViewModel(requests: server.requests)

        let loaded = await model.loadContinueWatchingStructure(contentId: id, seasonNumber: 3)
        XCTAssertTrue(loaded)
        await model.favoriteRefresh?.value
        XCTAssertEqual(model.episodeFavoriteStates["\(id)-s3e2"], true)
    }

    func testReturningPageRechecksShownFavouritesWithoutClearingTheOldFlags() async throws {
        let id = makeID("return")
        let server = DetailTestServer()
        let model = ItemDetailViewModel(requests: server.requests)
        model.episodes = try Self.decode(EpisodesResponse.self, Self.episodes(id, season: 1)).episodes
        let changed = "\(id)-s1e1"
        let unavailable = "\(id)-s1e2"
        let otherSeason = "\(id)-s2e1"
        let original = [changed: true, unavailable: true, otherSeason: false]
        model.episodeFavoriteStates = original
        await server.hold("favorite:\(changed)")

        model.recheckShownEpisodeFavorites()
        await server.waitForRequests("favorite:\(changed)", count: 1)
        XCTAssertEqual(model.episodeFavoriteStates, original)
        await server.answer("favorite:\(changed)", "false")
        await model.favoriteRefresh?.value

        XCTAssertEqual(model.episodeFavoriteStates, [changed: false, unavailable: true, otherSeason: false])
        let otherReads = await server.count("favorite:\(otherSeason)")
        XCTAssertEqual(otherReads, 0)
    }

    func testAnEditDuringTheReturnCheckWinsOverTheOlderAnswer() async throws {
        let id = makeID("return-edit")
        let server = DetailTestServer()
        let model = ItemDetailViewModel(requests: server.requests)
        model.episodes = try Self.decode(EpisodesResponse.self, Self.episodes(id, season: 1)).episodes
        let edited = "\(id)-s1e1"
        model.episodeFavoriteStates[edited] = false
        await server.hold("favorite:\(edited)")

        model.recheckShownEpisodeFavorites()
        await server.waitForRequests("favorite:\(edited)", count: 1)
        let saved = await model.setEpisodeFavorite(contentId: edited, isFavorite: true) { _, _ in }
        XCTAssertTrue(saved)
        await server.answer("favorite:\(edited)", "false")
        await model.favoriteRefresh?.value
        XCTAssertEqual(model.episodeFavoriteStates[edited], true)
    }

    func testProfileSwitchDuringFavouriteLookupDropsTheBatch() async throws {
        let id = makeID("switch")
        let server = DetailTestServer()
        let model = ItemDetailViewModel(requests: server.requests)
        model.episodes = try Self.decode(EpisodesResponse.self, Self.episodes(id, season: 1)).episodes
        let held = "favorite:\(id)-s1e1"
        await server.hold(held)
        await server.set("favorite:\(id)-s1e2", "false")
        var profile = "first"

        model.recheckShownEpisodeFavorites { profile }
        await server.waitForRequests(held, count: 1)
        profile = "second"
        await server.answer(held, "true")
        await model.favoriteRefresh?.value
        XCTAssertTrue(model.episodeFavoriteStates.isEmpty)
    }

    func testLeavingMidLookupKeepsCompletedBatchesAndOnlyRetriesMissingEpisodes() async throws {
        let id = makeID("partial")
        let server = DetailTestServer()
        let model = ItemDetailViewModel(requests: server.requests)
        model.seriesIdInUse = id
        let seasons = try Self.decode(SeasonsResponse.self, Self.seasons(id, playedSeasons: [])).seasons
        let first = try XCTUnwrap(seasons.first { $0.seasonNumber == 1 })
        let second = try XCTUnwrap(seasons.first { $0.seasonNumber == 2 })
        let page = try Self.decode(EpisodesResponse.self, Self.episodes(id, season: 1, count: 13))
        model.episodesBySeason[1] = page.episodes
        model.episodesBySeason[2] = try Self.decode(EpisodesResponse.self, Self.episodes(id, season: 2)).episodes
        let completed = page.episodes.prefix(12).map(\.contentId)
        for episode in completed { await server.set("favorite:\(episode)", "true") }
        let last = try XCTUnwrap(page.episodes.last?.contentId)
        let held = "favorite:\(last)"
        await server.hold(held, answersAfterCancellation: true)

        await model.selectSeason(first)
        let interrupted = try XCTUnwrap(model.favoriteRefresh)
        await server.waitForRequests(held, count: 1)
        XCTAssertEqual(Set(model.episodeFavoriteStates.keys), Set(completed))
        await model.selectSeason(second)
        await server.answer(held, "false")
        await interrupted.value
        XCTAssertNil(model.episodeFavoriteStates[last])

        await model.selectSeason(first)
        await server.answer(held, request: 1, "true")
        await model.favoriteRefresh?.value
        XCTAssertEqual(model.episodeFavoriteStates[last], true)
        let reads = await server.log.filter { $0.hasPrefix("favorite:\(id)-s1") }
        XCTAssertEqual(reads.sorted(), (completed.map { "favorite:\($0)" } + [held, held]).sorted())
    }

    func testCrossingSeasonsRetainsFavouritesAndAcceptedEditsWithoutRepeatingLookups() async throws {
        let id = makeID("crossing")
        let server = DetailTestServer()
        let model = ItemDetailViewModel(requests: server.requests)
        model.seriesIdInUse = id
        let seasons = try Self.decode(SeasonsResponse.self, Self.seasons(id, playedSeasons: [])).seasons
        let first = try XCTUnwrap(seasons.first { $0.seasonNumber == 1 })
        let second = try XCTUnwrap(seasons.first { $0.seasonNumber == 2 })
        for number in [1, 2] {
            model.episodesBySeason[number] = try Self.decode(EpisodesResponse.self, Self.episodes(id, season: number)).episodes
            await server.set("favorite:\(id)-s\(number)e1", "true")
            await server.set("favorite:\(id)-s\(number)e2", "false")
        }

        await model.selectSeason(first)
        await model.favoriteRefresh?.value
        let edited = "\(id)-s1e2"
        XCTAssertEqual(model.episodeFavoriteStates[edited], false)
        let saved = await model.setEpisodeFavorite(contentId: edited, isFavorite: true) { target, value in
            XCTAssertEqual(target, edited)
            XCTAssertTrue(value)
        }
        XCTAssertTrue(saved)
        await model.selectSeason(second)
        await model.favoriteRefresh?.value
        XCTAssertEqual(model.episodeFavoriteStates["\(id)-s1e1"], true)
        XCTAssertEqual(model.episodeFavoriteStates[edited], true)
        XCTAssertEqual(model.episodeFavoriteStates["\(id)-s2e2"], false)

        await model.selectSeason(first)
        XCTAssertNil(model.favoriteRefresh)
        await model.favoriteRefresh?.value
        XCTAssertEqual(model.episodeFavoriteStates[edited], true)
        XCTAssertEqual(model.episodeFavoriteStates["\(id)-s2e1"], true)
        let reads = await server.log.filter { $0.hasPrefix("favorite:") }
        XCTAssertEqual(reads.count, 4)
    }
    #endif

    // MARK: Helpers

    private func makeID(_ name: String) -> String {
        Self.idPrefix + name + "-" + UUID().uuidString
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting", file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func decode<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private static func movie(_ id: String, title: String, played: Bool? = nil) -> String {
        let userData = played.map { #","userData":{"played":\#($0)}"# } ?? ""
        return #"{"contentId":"\#(id)","type":"movie","title":"\#(title)"\#(userData)}"#
    }

    private static func watch(_ id: String, fileID: Int) -> String {
        #"{"contentId":"\#(id)","type":"movie","title":"Film","versions":[{"fileId":\#(fileID)}]}"#
    }

    private static func series(_ id: String) -> String {
        #"{"contentId":"\#(id)","type":"series","title":"Show"}"#
    }

    /// Seasons 3, 1 and 2, out of order, each with two episodes.
    private static func seasons(_ seriesID: String, playedSeasons: Set<Int>) -> String {
        let seasons = [3, 1, 2].map { number -> String in
            let userData = playedSeasons.contains(number) ? #","userData":{"played":true,"watchedCount":2}"# : ""
            return #"{"contentId":"\#(seriesID)-season-\#(number)","seasonNumber":\#(number),"episodeCount":2\#(userData)}"#
        }
        return #"{"seasons":[\#(seasons.joined(separator: ","))]}"#
    }

    /// Episodes of one season, in reverse order.
    private static func episodes(_ seriesID: String, season: Int, count: Int = 2) -> String {
        let episodes = (1...count).reversed().map {
            #"{"contentId":"\#(seriesID)-s\#(season)e\#($0)","seasonNumber":\#(season),"episodeNumber":\#($0)}"#
        }
        return #"{"episodes":[\#(episodes.joined(separator: ","))]}"#
    }
}

/// Answers a detail page's reads from JSON the test sets. A key the test
/// holds keeps each of its requests open until that request is answered or
/// failed, or, unless the key answers after cancellation, until its caller
/// is cancelled. An answer given before its request arrives is kept for it,
/// so a slow run can't leave a load waiting for ever. A key with nothing set
/// fails like an unreachable server.
actor DetailTestServer {
    private var payloads: [String: String] = [:]
    private var failures: [String: any Error] = [:]
    private var heldKeys: Set<String> = []
    private var keysAnsweringAfterCancellation: Set<String> = []
    private var arrivals: [String: Int] = [:]
    private var waiting: [String: [Int: CheckedContinuation<Result<String, any Error>, Never>]] = [:]
    private var early: [String: [Int: Result<String, any Error>]] = [:]
    private(set) var log: [String] = []
    private let intents = Mutex(0)

    nonisolated var intentsToPlay: Int { intents.withLock { $0 } }

    nonisolated var requests: ItemDetailRequests {
        ItemDetailRequests(
            itemDetail: { id, extras, pooled in
                try await self.reply("detail:\(id)", note: "extras=\(extras) pooled=\(pooled)")
            },
            watchDetail: { id, pooled in
                try await self.reply("watch:\(id)", note: "pooled=\(pooled)")
            },
            seasons: { id, pooled in
                try await self.reply("seasons:\(id)", note: "pooled=\(pooled)")
            },
            episodes: { id, season, _, pooled in
                try await self.reply("episodes:\(id):\(season)", note: "pooled=\(pooled)")
            },
            isFavorite: { try await self.reply("favorite:\($0)", note: "") },
            isInWatchlist: { try await self.reply("watchlist:\($0)", note: "") },
            noteIntentToPlay: { self.intents.withLock { $0 += 1 } }
        )
    }

    func write() async throws {
        let _: Bool = try await reply("write", note: "")
    }

    func set(_ key: String, _ json: String) {
        payloads[key] = json
        failures[key] = nil
    }

    func fail(_ key: String, with error: any Error) {
        failures[key] = error
        payloads[key] = nil
    }

    func hold(_ key: String, answersAfterCancellation: Bool = false) {
        heldKeys.insert(key)
        if answersAfterCancellation { keysAnsweringAfterCancellation.insert(key) }
    }

    /// Answers one held request, counted from the first sent for its key.
    func answer(_ key: String, request: Int = 0, _ json: String) {
        reply(key, request: request, with: .success(json))
    }

    func fail(_ key: String, request: Int, with error: any Error) {
        reply(key, request: request, with: .failure(error))
    }

    /// A caller that was cancelled while its request was held.
    private func cancel(_ key: String, request: Int) {
        waiting[key]?.removeValue(forKey: request)?.resume(returning: .failure(CancellationError()))
    }

    private func reply(_ key: String, request: Int, with result: Result<String, any Error>) {
        if let continuation = waiting[key]?.removeValue(forKey: request) {
            continuation.resume(returning: result)
        } else if request >= arrivals[key, default: 0] {
            early[key, default: [:]][request] = result
        }
    }

    private func held(_ key: String, request: Int) async -> Result<String, any Error> {
        if let reply = early[key]?.removeValue(forKey: request) { return reply }
        return await withCheckedContinuation { waiting[key, default: [:]][request] = $0 }
    }

    func count(_ key: String) -> Int { arrivals[key, default: 0] }

    nonisolated func waitForRequests(_ key: String, count: Int, file: StaticString = #filePath,
                                     line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while await self.count(key) < count {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for request \(count) of \(key)", file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func reply<Value: Decodable>(_ key: String, note: String) async throws -> Value {
        let request = arrivals[key, default: 0]
        arrivals[key] = request + 1
        log.append(note.isEmpty ? key : "\(key) \(note)")
        let json: String
        if keysAnsweringAfterCancellation.contains(key) {
            json = try await held(key, request: request).get()
        } else if heldKeys.contains(key) {
            json = try await withTaskCancellationHandler {
                await held(key, request: request)
            } onCancel: {
                Task { await self.cancel(key, request: request) }
            }.get()
        } else if let failure = failures[key] {
            throw failure
        } else if let payload = payloads[key] {
            json = payload
        } else {
            throw URLError(.cannotConnectToHost)
        }
        return try JSONDecoder().decode(Value.self, from: Data(json.utf8))
    }
}
