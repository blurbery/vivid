import Combine
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// What a series page does once an episode has played or an edit was saved:
/// it stays on the viewer's season, shows the new position, and moves Play
/// on from a finished episode.
///
/// Every series here has a partly watched season 1, the one a fresh open
/// would pick, while the viewer is in season 2.
@MainActor
final class SeriesPageAfterPlaybackTests: XCTestCase {
    private let id = "series-after-playback-test-" + UUID().uuidString

    override func tearDown() async throws {
        ResponseCache.shared.removeAll(withPrefix: "item:" + id)
        try await super.tearDown()
    }

    #if os(tvOS)
    // MARK: After playback (Apple TV)

    func testPlaybackRefreshesThePlayedSeasonWithoutLeavingIt() async throws {
        let server = await makeServer()
        let cache = ItemDetailCache { ItemDetailViewModel(requests: server.requests) }
        let model = await openSecondSeason(cache.viewModel(for: id))
        XCTAssertEqual(position(of: 1, in: model), 600)

        await server.set("episodes:\(id):2", episodes(season: 2, count: 2, position: 2_100))
        await cache.refreshAfterPlayback(contentIds: [episodeID(2, 1), id, "\(id)-S2"])

        XCTAssertEqual(model.selectedSeason?.seasonNumber, 2)
        XCTAssertEqual(position(of: 1, in: model), 2_100, "Resume starts from the new position")
        XCTAssertEqual(model.episodesBySeason[2], model.episodes)
        let firstSeasonReads = await server.count("episodes:\(id):1")
        XCTAssertEqual(firstSeasonReads, 0)
    }

    func testPlaybackAlsoRefreshesASeasonTheViewerIsNotOn() async throws {
        let server = await makeServer()
        let cache = ItemDetailCache { ItemDetailViewModel(requests: server.requests) }
        let model = await openSecondSeason(cache.viewModel(for: id))

        await cache.refreshAfterPlayback(contentIds: [id, "\(id)-S1", "\(id)-S2"])

        XCTAssertEqual(model.selectedSeason?.seasonNumber, 2)
        XCTAssertEqual(model.episodes.map(\.seasonNumber), [2, 2])
        XCTAssertEqual(model.episodesBySeason[1]?.map(\.contentId), [episodeID(1, 1), episodeID(1, 2)])
    }

    func testAnEditRefreshKeepsTheSeason() async throws {
        let server = await makeServer()
        let cache = ItemDetailCache { ItemDetailViewModel(requests: server.requests) }
        let model = await openSecondSeason(cache.viewModel(for: id))

        cache.markStaleFamily(contentId: id)
        await server.waitForRequests("episodes:\(id):2", count: 2)

        XCTAssertEqual(model.selectedSeason?.seasonNumber, 2)
        let firstSeasonReads = await server.count("episodes:\(id):1")
        XCTAssertEqual(firstSeasonReads, 0)
    }

    func testAFavouriteOrOwnWatchedChangeDoesNotReadTheSeasonAgain() async throws {
        let server = await makeServer()
        let cache = ItemDetailCache { ItemDetailViewModel(requests: server.requests) }
        let model = await openSecondSeason(cache.viewModel(for: id))

        cache.markStaleFamily(contentId: id, editedOn: model, changesWatched: false)
        await server.waitForRequests("seasons:\(id)", count: 2)
        cache.markStaleFamily(contentId: id, editedOn: model, changesWatched: true)
        await server.waitForRequests("seasons:\(id)", count: 3)
        try await Task.sleep(for: .milliseconds(200))

        let reads = await server.count("episodes:\(id):2")
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 2)
    }

    func testClosingThePlayerShowsItsPositionBeforeAnyRequest() async throws {
        let server = await makeServer()
        let model = await openSecondSeason(ItemDetailViewModel(requests: server.requests))

        model.playbackDidClose(positions: [episodeID(2, 1): 2_100, "another-title": 900])
        XCTAssertEqual(position(of: 1, in: model), 2_100)
        XCTAssertEqual(model.episodesBySeason[2], model.episodes)
        XCTAssertEqual(position(of: 2, in: model), 0)

        // The server's answer replaces it.
        await server.set("episodes:\(id):2", episodes(season: 2, count: 2, position: 2_090))
        await model.refreshPlayedSeasons(seriesId: id, seasonNumbers: [2])
        XCTAssertEqual(position(of: 1, in: model), 2_090)
    }

    func testAnUnfinishedRewatchMovesThePositionAndStaysWatched() async throws {
        let server = await makeServer()
        await server.set("episodes:\(id):2", episodes(season: 2, count: 2, position: 600, played: [1]))
        let model = await openSecondSeason(ItemDetailViewModel(requests: server.requests))

        model.playbackDidClose(positions: [episodeID(2, 1): 2_100])
        XCTAssertEqual(position(of: 1, in: model), 2_100)
        XCTAssertEqual(model.episodes.first?.userData?.played, true)
    }

    func testARefreshFromAnEarlierPlaybackCannotReplaceALaterOne() async throws {
        let server = await makeServer()
        let model = await openSecondSeason(ItemDetailViewModel(requests: server.requests))
        let (key, series) = ("episodes:\(id):2", id)
        await server.hold(key)

        // Closed at 10 minutes, resumed at once and closed at 35.
        model.playbackDidClose(positions: [episodeID(2, 1): 600])
        let first = Task { await model.refreshPlayedSeasons(seriesId: series, seasonNumbers: [2]) }
        await server.waitForRequests(key, count: 2)
        model.playbackDidClose(positions: [episodeID(2, 1): 2_100])
        let second = Task { await model.refreshPlayedSeasons(seriesId: series, seasonNumbers: [2]) }
        await server.waitForRequests(key, count: 3)

        await server.answer(key, request: 2, episodes(season: 2, count: 2, position: 2_100))
        _ = await second.value
        await server.answer(key, request: 1, episodes(season: 2, count: 2, position: 600))
        _ = await first.value

        XCTAssertEqual(position(of: 1, in: model), 2_100)
        let cached = ResponseCache.shared.get(CacheKey.itemEpisodes(seriesId: id, seasonNumber: 2), as: EpisodesResponse.self)
        XCTAssertEqual(cached?.episodes.first?.userData?.positionSeconds, 2_100)
    }

    func testASavedWatchedChangeIsSentToTheGridUnderThePage() async throws {
        let server = await makeServer()
        var requests = server.requests
        requests.setWatched = { _, _ in }
        let model = await openSecondSeason(ItemDetailViewModel(requests: requests))
        let series = id
        var sent: [Bool?] = []
        let watch = ItemDetailCache.shared.titleChanges.filter { $0.contentId == series }.sink { sent.append($0.played) }
        defer { watch.cancel() }

        await model.toggleSeriesWatched()
        XCTAssertEqual(sent, [true])
        _ = await model.setEpisodeWatched(contentId: episodeID(2, 1), played: false)
        XCTAssertEqual(sent, [true, false], "An unwatched episode leaves the series unwatched")
    }

    func testARefusedWatchedChangeIsNotSent() async throws {
        let server = await makeServer()
        var requests = server.requests
        requests.setWatched = { _, _ in throw URLError(.timedOut) }
        let model = await openSecondSeason(ItemDetailViewModel(requests: requests))
        let series = id
        var sent = 0
        let watch = ItemDetailCache.shared.titleChanges.filter { $0.contentId == series }.sink { _ in sent += 1 }
        defer { watch.cancel() }

        await model.toggleSeriesWatched()
        XCTAssertEqual(sent, 0)
    }

    func testAnOldWatchedChangeIsNotReappliedByAFavourite() async throws {
        let server = await makeServer()
        var requests = server.requests
        requests.setWatched = { _, _ in }
        let live = requests
        let cache = ItemDetailCache { ItemDetailViewModel(requests: live) }
        let model = await openSecondSeason(cache.viewModel(for: id))
        let episode = episodeID(2, 2)

        // Marked unwatched, then finished, then its kept season is shown again.
        _ = await model.setEpisodeWatched(contentId: episode, played: false)
        model.applyCompletedPlayback(contentIds: [episode])
        await server.set("episodes:\(id):2", episodes(season: 2, count: 2, position: 600, played: [2]))
        let season = try XCTUnwrap(model.selectedSeason)
        await model.selectSeason(season)
        cache.markStaleFamily(contentId: id, editedOn: model, changesWatched: false)
        await server.waitForRequests("episodes:\(id):2", count: 2)
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertEqual(model.episodes.last?.userData?.played, true)
    }

    func testAReadOvertakenByAWatchedChangeKeepsItAndTakesTheRest() async throws {
        let server = await makeServer()
        var requests = server.requests
        requests.setWatched = { _, _ in }
        let model = await openSecondSeason(ItemDetailViewModel(requests: requests))
        let (key, series) = ("episodes:\(id):2", id)
        await server.hold(key)

        let refresh = Task { await model.refreshPlayedSeasons(seriesId: series, seasonNumbers: [2]) }
        await server.waitForRequests(key, count: 2)
        let saved = await model.setEpisodeWatched(contentId: episodeID(2, 2), played: true)
        XCTAssertTrue(saved)
        await server.answer(key, request: 1, episodes(season: 2, count: 2, position: 2_100))
        let refreshed = await refresh.value

        XCTAssertEqual(refreshed, [2])
        XCTAssertEqual(model.episodes.last?.userData?.played, true, "the older answer can't undo the change")
        XCTAssertEqual(position(of: 1, in: model), 2_100)
    }

    func testARefusedWatchedChangeStillGetsThePlayedSeason() async throws {
        let server = await makeServer()
        await server.hold("write")
        var requests = server.requests
        requests.setWatched = { _, _ in try await server.write() }
        let model = await openSecondSeason(ItemDetailViewModel(requests: requests))
        let edited = episodeID(2, 2)

        let write = Task { await model.setEpisodeWatched(contentId: edited, played: true) }
        await server.waitForRequests("write", count: 1)
        await server.set("episodes:\(id):2", episodes(season: 2, count: 2, position: 2_100))
        let refreshed = await model.refreshPlayedSeasons(seriesId: id, seasonNumbers: [2])
        XCTAssertEqual(refreshed, [2])
        XCTAssertEqual(model.episodes.last?.userData?.played, true, "the change is still being sent")
        await server.fail("write", request: 0, with: URLError(.badServerResponse))

        let saved = await write.value
        XCTAssertFalse(saved)
        XCTAssertEqual(model.episodes.last?.userData?.played, false)
        XCTAssertEqual(position(of: 1, in: model), 2_100, "the rollback doesn't bring the old position back")
        let cached = ResponseCache.shared.get(CacheKey.itemEpisodes(seriesId: id, seasonNumber: 2), as: EpisodesResponse.self)
        XCTAssertEqual(cached?.episodes.last?.userData?.played, false, "a refused change isn't kept for the next visit")
    }

    func testARefusedWatchedChangeKeepsThePositionPlayedMeanwhile() async throws {
        let server = await makeServer()
        await server.hold("write")
        var requests = server.requests
        requests.setWatched = { _, _ in try await server.write() }
        let model = await openSecondSeason(ItemDetailViewModel(requests: requests))
        let edited = episodeID(2, 1)

        let write = Task { await model.setEpisodeWatched(contentId: edited, played: true) }
        await server.waitForRequests("write", count: 1)
        model.playbackDidClose(positions: [edited: 2_100])
        await server.fail("write", request: 0, with: URLError(.badServerResponse))

        let saved = await write.value
        XCTAssertFalse(saved)
        XCTAssertEqual(model.episodes.first?.userData?.played, false)
        XCTAssertEqual(position(of: 1, in: model), 2_100)
        XCTAssertEqual(model.episodesBySeason[2], model.episodes)
    }

    func testAClosingPositionDoesNotPutAnUnsentWatchedChangeInTheCache() async throws {
        let server = await makeServer()
        await server.hold("write")
        var requests = server.requests
        requests.setWatched = { _, _ in try await server.write() }
        let model = await openSecondSeason(ItemDetailViewModel(requests: requests))
        let (key, series, edited) = ("episodes:\(id):2", id, episodeID(2, 1))
        await server.hold(key)

        let write = Task { await model.setEpisodeWatched(contentId: edited, played: true) }
        await server.waitForRequests("write", count: 1)
        let refresh = Task { await model.refreshPlayedSeasons(seriesId: series, seasonNumbers: [2]) }
        await server.waitForRequests(key, count: 2)
        model.playbackDidClose(positions: [edited: 2_100])
        await server.answer(key, request: 1, episodes(season: 2, count: 2, position: 600))
        _ = await refresh.value
        await server.fail("write", request: 0, with: URLError(.badServerResponse))
        _ = await write.value

        let cached = ResponseCache.shared.get(CacheKey.itemEpisodes(seriesId: id, seasonNumber: 2), as: EpisodesResponse.self)
        XCTAssertEqual(cached?.episodes.first?.userData?.played, false)
        XCTAssertEqual(model.episodes.first?.userData?.played, false)
        XCTAssertEqual(position(of: 1, in: model), 2_100)
    }

    func testAPlayedSeasonReadFromBeforeAWatchedChangeIsNotUsed() async throws {
        let server = await makeServer()
        var requests = server.requests
        requests.setWatched = { _, _ in }
        let model = await openSecondSeason(ItemDetailViewModel(requests: requests))
        let (key, series) = ("episodes:\(id):1", id)
        XCTAssertNil(model.episodesBySeason[1])
        await server.hold(key)

        let refresh = Task { await model.refreshPlayedSeasons(seriesId: series, seasonNumbers: [1]) }
        await server.waitForRequests(key, count: 1)
        await model.toggleSeriesWatched()
        await server.answer(key, request: 0, episodes(season: 1, count: 2))
        let refreshed = await refresh.value

        XCTAssertEqual(refreshed, [])
        XCTAssertNil(model.episodesBySeason[1], "it would show the episodes as unwatched")
    }

    // MARK: Watched on another device (Apple TV)

    func testTheFirstLoadMovesPlayOffAnEpisodeWatchedElsewhere() async throws {
        let server = await makeServer()
        await server.set("episodes:\(id):1", episodes(season: 1, count: 3))
        await ItemDetailViewModel(requests: server.requests).loadDetail(contentId: id)

        // Opened again from the cached pages, with episode 1 watched since.
        let model = ItemDetailViewModel(requests: server.requests)
        model.hydrateFromCache(contentId: id)
        let pinned = try XCTUnwrap(TVDetailPlaybackRules.openingEpisode(of: model)?.contentId)
        XCTAssertEqual(pinned, episodeID(1, 1))
        await server.set("episodes:\(id):1", episodes(season: 1, count: 3, played: [1]))
        await model.loadDetail(contentId: id)
        XCTAssertEqual(TVDetailPlaybackRules.targetAfterFirstLoad(pinned: pinned, of: model), episodeID(1, 2))

        // Without the opening season it stays, whichever season is browsed.
        model.episodesBySeason[1] = nil
        model.episodes = model.episodesBySeason[2] ?? []
        XCTAssertEqual(TVDetailPlaybackRules.targetAfterFirstLoad(pinned: pinned, of: model), pinned)
    }

    func testComingBackToVividReadsTheOpenPageInPlace() async throws {
        let server = await makeServer()
        let model = await openSecondSeason(ItemDetailViewModel(requests: server.requests))
        await server.set("episodes:\(id):2", episodes(season: 2, count: 2, position: 2_100))

        var finished = await model.refreshAfterReturn(contentId: id, playTarget: episodeID(2, 1))
        XCTAssertNil(finished)
        XCTAssertEqual(position(of: 1, in: model), 2_100)
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 2)
        let reads = await server.count("episodes:\(id):2")
        XCTAssertEqual(reads, 2, "the season is read once more, not twice")

        await server.set("episodes:\(id):2", episodes(season: 2, count: 2, played: [1]))
        finished = await model.refreshAfterReturn(contentId: id, playTarget: episodeID(2, 1))
        XCTAssertEqual(finished, episodeID(2, 1))
        finished = await model.refreshAfterReturn(contentId: id, playTarget: episodeID(2, 1))
        XCTAssertNil(finished, "it was watched already")
    }

    // MARK: Mark Season Watched (Apple TV)

    func testMarkSeasonWatchedFollowsThePlayTargetNotTheBrowsedSeason() async throws {
        let server = await makeServer()
        let model = await openSecondSeason(ItemDetailViewModel(requests: server.requests))
        let first = try XCTUnwrap(model.seasons.first { $0.seasonNumber == 1 })
        let target = try XCTUnwrap(model.episodes.first)

        func season(_ target: EpisodeListItem?, selected: Season?) -> Int? {
            TVDetailPlaybackRules.watchedMenuSeason(playTarget: target, seasons: model.seasons, selected: selected)?.seasonNumber
        }
        XCTAssertEqual(season(target, selected: first), 2)
        XCTAssertEqual(season(nil, selected: first), 1, "with nothing to play it's the selected season")
        XCTAssertNil(season(nil, selected: nil))
    }
    #endif

    #if os(iOS)
    // MARK: Moving Play on (iPhone and iPad)

    func testPlayMovesToTheNextEpisodeAndTheReloadStaysOnItsSeason() async throws {
        let server = await makeServer(secondSeasonCount: 4)
        let session = await openSession(server)
        session.chooseEpisode(episodeID(2, 3), seasonNumber: 2)

        await finish([episodeID(2, 3)], seasons: [2], in: session)
        XCTAssertEqual(session.playbackEpisode(isSeries: true)?.contentId, episodeID(2, 4))

        await session.reload(contentId: id, coalescesMetadataRequests: false)
        XCTAssertEqual(session.model.selectedSeason?.seasonNumber, 2)
        XCTAssertEqual(session.playbackEpisode(isSeries: true)?.contentId, episodeID(2, 4),
                       "not the unwatched episodes 1 and 2, or season 1")
    }

    func testPlayMovesPastEverythingAutoplayFinished() async throws {
        let server = await makeServer(secondSeasonCount: 3)
        await server.set("seasons:\(id)", seasons([1, 2, 3]))
        await server.set("episodes:\(id):3", episodes(season: 3, count: 2))
        let session = await openSession(server)
        session.chooseEpisode(episodeID(2, 2), seasonNumber: 2)

        // Into a season the page hasn't loaded.
        await finish([episodeID(2, 2), episodeID(2, 3), episodeID(3, 1)], seasons: [2, 3], in: session)
        XCTAssertEqual(session.playbackEpisode(isSeries: true)?.contentId, episodeID(3, 2))
        XCTAssertEqual(session.model.selectedSeason?.seasonNumber, 3)
    }

    func testAFinaleRetiresTheEpisodeAndAFailedReadDoesNot() async throws {
        let server = await makeServer()
        let session = await openSession(server)
        session.chooseEpisode(episodeID(2, 2), seasonNumber: 2)
        await finish([episodeID(2, 2)], seasons: [2], in: session)
        XCTAssertNil(session.selectedEpisodeId)
        await session.reload(contentId: id)
        XCTAssertNil(session.selectedEpisodeId)
        XCTAssertEqual(session.model.selectedSeason?.seasonNumber, 2, "not the partly watched season 1")

        // The same again, with a third season that can't be read.
        await server.set("seasons:\(id)", seasons([1, 2, 3]))
        let offline = await openSession(server)
        offline.chooseEpisode(episodeID(2, 2), seasonNumber: 2)
        await finish([episodeID(2, 2)], seasons: [2], in: offline)
        XCTAssertEqual(offline.selectedEpisodeId, episodeID(2, 2))
    }

    func testALaterChoiceAndAnUnfinishedEpisodeStay() async throws {
        let server = await makeServer(secondSeasonCount: 4)
        let session = await openSession(server)
        session.chooseEpisode(episodeID(2, 2), seasonNumber: 2)
        play(in: session)
        // Chosen to watch again while the player closed.
        session.chooseEpisode(episodeID(2, 1), seasonNumber: 2)
        await session.moveOn(afterFinishing: [episodeID(2, 1), episodeID(2, 2)], played: [id, "\(id)-S2"])
        XCTAssertEqual(session.selectedEpisodeId, episodeID(2, 1))

        await finish([episodeID(2, 3)], seasons: [2], in: session)
        XCTAssertEqual(session.selectedEpisodeId, episodeID(2, 1), "Play didn't offer the one that finished")
    }

    func testASeasonChosenWhileThePlayerClosesSurvivesBothReloads() async throws {
        let server = await makeServer()
        await server.set("seasons:\(id)", seasons([1, 2, 5]))
        await server.set("episodes:\(id):5", episodes(season: 5, count: 2))
        let session = await openSession(server)
        session.chooseEpisode(episodeID(2, 1), seasonNumber: 2)
        play(in: session)

        let fifth = try XCTUnwrap(session.model.seasons.first { $0.seasonNumber == 5 })
        session.chooseEpisode(nil, seasonNumber: 5)
        await session.model.selectSeason(fifth)
        await session.reload(contentId: id)
        await session.moveOn(afterFinishing: [episodeID(2, 1)], played: [id, "\(id)-S2"])
        await session.reload(contentId: id, coalescesMetadataRequests: false)

        XCTAssertEqual(session.model.selectedSeason?.seasonNumber, 5)
        XCTAssertEqual(session.playbackEpisode(isSeries: true)?.contentId, episodeID(5, 1))
    }

    func testAnEpisodeChosenWhileThePageReloadsKeepsItsSeason() async throws {
        let server = await makeServer()
        let session = await openSession(server)
        let (key, series) = ("seasons:\(id)", id)
        await server.hold(key)
        let reload = Task { await session.reload(contentId: series) }
        await server.waitForRequests(key, count: 2)
        session.chooseEpisode(episodeID(2, 2), seasonNumber: 2)
        await server.answer(key, request: 1, seasons([1, 2]))
        await reload.value

        XCTAssertEqual(session.model.selectedSeason?.seasonNumber, 2)
        XCTAssertEqual(session.playbackEpisode(isSeries: true)?.contentId, episodeID(2, 2))
    }

    func testAnEpisodeMarkedUnwatchedBeforeTheProgressEventStaysUnwatched() async throws {
        let server = await makeServer(secondSeasonCount: 4)
        var requests = server.requests
        requests.setWatched = { _, _ in }
        let session = MobileDetailSession(model: await openSecondSeason(ItemDetailViewModel(requests: requests)))
        let (finished, other) = (episodeID(2, 3), episodeID(2, 2))
        // Marked unwatched before it was played, so finishing it still counts.
        _ = await session.model.setEpisodeWatched(contentId: other, played: false)
        session.chooseEpisode(finished, seasonNumber: 2)
        play(in: session)

        // Both finished, autoplay went on to episode 4, and the player closed.
        let finishedAt = ContinuousClock.now
        _ = await session.model.setEpisodeWatched(contentId: finished, played: false)
        let event = PlaybackProgressCommittedEvent(
            contentIds: [id, "\(id)-S2", finished, other], completions: [finished: finishedAt, other: finishedAt])
        await session.playbackDidCommit(event, contentId: id)

        XCTAssertEqual(session.model.episodes.map { $0.userData?.played }, [false, true, false, false])
        XCTAssertEqual(session.selectedEpisodeId, finished, "Play stays on it")
    }

    func testEqualEpisodeNumbersFollowAutoplaysOrder() async throws {
        let server = await makeServer()
        let row = { (name: String) in
            #"{"contentId":"\#(name)","seasonNumber":2,"episodeNumber":1,"userData":{"played":false}}"#
        }
        await server.set("episodes:\(id):2", #"{"episodes":[\#(row("b")),\#(row("a")),\#(row("c"))]}"#)
        let session = await openSession(server)
        session.chooseEpisode("b", seasonNumber: 2)
        await finish(["b"], seasons: [2], in: session)
        XCTAssertEqual(session.selectedEpisodeId, "c")

        session.chooseEpisode("a", seasonNumber: 2)
        await finish(["a"], seasons: [2], in: session)
        XCTAssertEqual(session.selectedEpisodeId, "b")
    }

    func testAShuffleMovesOnOnlyFromTheEpisodePlayOffered() async throws {
        let server = await makeServer(secondSeasonCount: 5)
        let session = await openSession(server)
        session.chooseEpisode(episodeID(2, 1), seasonNumber: 2)
        play(in: session, isShuffle: true)
        await session.moveOn(afterFinishing: [episodeID(2, 4), episodeID(2, 1)], played: [id, "\(id)-S2"])
        XCTAssertEqual(session.selectedEpisodeId, episodeID(2, 2))
    }

    /// Gathering a shuffle takes a while, and the viewer can choose meanwhile.
    func testAnEpisodeChosenWhileAShuffleGathersStays() async throws {
        let server = await makeServer(secondSeasonCount: 5)
        let session = await openSession(server)
        session.chooseEpisode(episodeID(2, 1), seasonNumber: 2)
        let offer = session.currentOffer(isShuffle: true)
        session.chooseEpisode(episodeID(2, 3), seasonNumber: 2)
        session.stream(
            MobilePlayRequest(contentId: episodeID(2, 4), fileId: nil, audioTrackIndex: nil,
                              startFromBeginning: true, resumePosition: nil),
            router: AppRouter(), offer: offer
        )
        await session.moveOn(afterFinishing: [episodeID(2, 4), episodeID(2, 1), episodeID(2, 3)], played: [id, "\(id)-S2"])
        XCTAssertEqual(session.selectedEpisodeId, episodeID(2, 3))
    }

    func testAnEarlierPlaybacksLateReportLeavesTheNewStart() async throws {
        let server = await makeServer(secondSeasonCount: 5)
        let session = await openSession(server)
        session.chooseEpisode(episodeID(2, 3), seasonNumber: 2)
        play(in: session, isShuffle: true)
        // The player closed before this one reports only now.
        await session.moveOn(afterFinishing: [episodeID(2, 1)], played: [id, "\(id)-S2"])
        XCTAssertEqual(session.selectedEpisodeId, episodeID(2, 3))
        // After a shuffle, Play goes past its own episode, not the last one.
        await session.moveOn(afterFinishing: [episodeID(2, 3), episodeID(2, 4)], played: [id, "\(id)-S2"])
        XCTAssertEqual(session.selectedEpisodeId, episodeID(2, 4))
    }

    func testJellyfinOffersAnotherEpisodeOnlyOnceTheServerHasAnswered() async throws {
        let server = await makeServer()
        let session = await openSession(server)
        session.chooseEpisode("gone", seasonNumber: 2)
        XCTAssertEqual(session.playbackEpisode(isSeries: true, provider: .jellyfin)?.contentId, episodeID(2, 1))

        await server.fail("episodes:\(id):2", with: URLError(.cannotConnectToHost))
        let season = try XCTUnwrap(session.model.selectedSeason)
        await session.model.selectSeason(season, forceRefresh: true)
        XCTAssertFalse(session.waitingForEpisodes)
        XCTAssertNil(session.playbackEpisode(isSeries: true, provider: .jellyfin), "a failed read says nothing about it")
    }

    func testAWaitingPressStartsOnlyTheEpisodeItWasFor() {
        XCTAssertTrue(MobileDetailSession.answersPress(chosenAtPress: "a", chosenNow: "a", arrived: "a"))
        XCTAssertTrue(MobileDetailSession.answersPress(chosenAtPress: nil, chosenNow: nil, arrived: "a"))
        XCTAssertFalse(MobileDetailSession.answersPress(chosenAtPress: "a", chosenNow: "a", arrived: "b"))
        XCTAssertFalse(MobileDetailSession.answersPress(chosenAtPress: "a", chosenNow: "b", arrived: "b"))
        XCTAssertFalse(MobileDetailSession.answersPress(chosenAtPress: nil, chosenNow: "b", arrived: "b"))
    }

    // MARK: Coming back to a page (iPhone and iPad)

    func testAPageFromContinueWatchingStaysOnItsSeasonAfterAnUnfinishedEpisode() async throws {
        let session = MobileDetailSession(model: ItemDetailViewModel(requests: await makeServer().requests))
        try await openFromContinueWatching(session, episode: 2)

        // Played part-way, without choosing a card or a season first.
        play(in: session)
        await session.reload(contentId: id)

        XCTAssertEqual(session.model.selectedSeason?.seasonNumber, 2, "not the partly watched season 1")
        XCTAssertEqual(session.playbackEpisode(isSeries: true)?.contentId, episodeID(2, 2))
    }

    func testComingBackFromAnotherPageKeepsTheChosenEpisode() async throws {
        let server = await makeServer()
        await server.set("seasons:\(id)", seasons([1, 2, 5]))
        await server.set("episodes:\(id):5", episodes(season: 5, count: 3))
        let session = MobileDetailSession(model: ItemDetailViewModel(requests: server.requests))
        try await openFromContinueWatching(session, episode: 2)
        let fifth = try XCTUnwrap(session.model.seasons.first { $0.seasonNumber == 5 })
        await session.model.selectSeason(fifth)
        session.chooseEpisode(episodeID(5, 3), seasonNumber: 5)

        try await openFromContinueWatching(session, episode: 2)
        XCTAssertEqual(session.model.selectedSeason?.seasonNumber, 5)
        XCTAssertEqual(session.playbackEpisode(isSeries: true)?.contentId, episodeID(5, 3))
    }

    func testComingBackFromAnotherPageKeepsTheVersionAndAudio() async throws {
        let versions = #"[{"fileId":1,"audioTracks":[{"language":"en"}]},"#
            + #"{"fileId":2,"audioTracks":[{"language":"en"},{"language":"fr"}]}]"#
        let server = DetailTestServer()
        await server.set("detail:\(id)", #"{"contentId":"\#(id)","type":"movie","title":"Film","versions":\#(versions)}"#)
        let session = MobileDetailSession(model: ItemDetailViewModel(requests: server.requests))
        let scroll = PhoneDetailScrollState()
        await session.load(contentId: id, resumeContext: nil, scrollState: scroll)
        let film = try XCTUnwrap(session.model.detail)
        session.chooseMovieVersion(2, detail: film)
        session.chooseMovieAudio(1, detail: film)

        await session.load(contentId: id, resumeContext: nil, scrollState: scroll)
        let pick = session.movieSelection(try XCTUnwrap(session.model.detail))
        XCTAssertEqual(pick.fileID, 2)
        XCTAssertEqual(pick.audio, 1)
    }

    /// The task behind the selectors runs again when the page is back.
    func testTheNextEpisodesPicksStayUntilPlayIsOnAnother() async throws {
        let session = await openSession(await makeServer())
        func refresh() async {
            // Cancelled, so nothing is asked for.
            let task = Task { await session.refreshNextUp(isSeries: true) }
            task.cancel()
            await task.value
        }
        func show(_ episode: Int) throws {
            session.nextUpDetail = try JSONDecoder().decode(WatchDetail.self, from: Data(#"""
            {"contentId":"\#(episodeID(2, episode))","type":"episode","title":"Pilot","versions":[{"fileId":1},{"fileId":2}]}
            """#.utf8))
        }
        session.chooseEpisode(episodeID(2, 1), seasonNumber: 2)
        try show(1)
        session.nextUpVersionId = 2
        await refresh()
        XCTAssertEqual(session.nextUpVersionId, 2)

        try show(1)
        session.chooseEpisode(episodeID(2, 2), seasonNumber: 2)
        await refresh()
        XCTAssertNil(session.nextUpVersionId)
    }

    func testComingBackToVividShowsWhatWasWatchedElsewhere() async throws {
        let server = await makeServer(secondSeasonCount: 4)
        let session = MobileDetailSession(model: ItemDetailViewModel(requests: server.requests))
        try await openFromContinueWatching(session, episode: 1)

        await server.set("episodes:\(id):2", episodes(season: 2, count: 4, position: 2_100))
        await session.refreshAfterReturn(contentId: id)
        XCTAssertEqual(session.playbackEpisode(isSeries: true)?.userData?.positionSeconds, 2_100)
        let reads = await server.count("episodes:\(id):2")
        XCTAssertEqual(reads, 2)

        // Episodes 1 and 2 finished on another device.
        await server.set("episodes:\(id):2", episodes(season: 2, count: 4, played: [1, 2]))
        await session.refreshAfterReturn(contentId: id)
        XCTAssertEqual(session.playbackEpisode(isSeries: true)?.contentId, episodeID(2, 3))

        // A watched episode the viewer picks to see again stays.
        session.chooseEpisode(episodeID(2, 1), seasonNumber: 2)
        await session.refreshAfterReturn(contentId: id)
        XCTAssertEqual(session.playbackEpisode(isSeries: true)?.contentId, episodeID(2, 1))
    }

    func testASeasonKeptFromAnEarlierVisitIsReadOnceChosen() async throws {
        let server = await makeServer()
        let model = await openSecondSeason(ItemDetailViewModel(requests: server.requests))
        let old = try JSONDecoder().decode(EpisodesResponse.self, from: Data(episodes(season: 1, count: 2).utf8))
        ResponseCache.shared.set(old, for: CacheKey.itemEpisodes(seriesId: id, seasonNumber: 1))
        model.prefetchSeasonsAfterPlaybackSelectors()
        XCTAssertEqual(model.episodesBySeason[1]?.count, 2)
        await server.set("episodes:\(id):1", episodes(season: 1, count: 2, played: [1, 2]))
        let first = try XCTUnwrap(model.seasons.first { $0.seasonNumber == 1 })
        let second = try XCTUnwrap(model.seasons.first { $0.seasonNumber == 2 })

        await model.selectSeason(first)
        XCTAssertEqual(model.episodes.map { $0.userData?.played }, [true, true])
        await model.selectSeason(second)
        await model.selectSeason(first)
        let reads = await server.count("episodes:\(id):1")
        XCTAssertEqual(reads, 1, "once a visit")
    }

    func testAnEpisodePageReadAgainKeepsTheBrowsedSeason() async throws {
        let server = await makeServer()
        let episode = episodeID(1, 1)
        await server.set("detail:\(episode)", #"{"contentId":"\#(episode)","type":"episode","title":"Pilot","#
            + #""seriesId":"\#(id)","seasonNumber":1,"episodeNumber":1}"#)
        let model = ItemDetailViewModel(requests: server.requests)
        await model.loadDetail(contentId: episode)
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 1)
        await model.selectSeason(try XCTUnwrap(model.seasons.first { $0.seasonNumber == 2 }))

        await model.loadDetail(contentId: episode)
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 2)
        XCTAssertEqual(model.episodes.map(\.seasonNumber), [2, 2])
    }

    private func openFromContinueWatching(_ session: MobileDetailSession, episode: Int) async throws {
        let card = try JSONDecoder().decode(SectionItem.self, from: Data(#"""
        {"contentId":"\#(episodeID(2, episode))","type":"episode","title":"Pilot","seriesId":"\#(id)","seasonNumber":2,"episodeNumber":\#(episode)}
        """#.utf8))
        await session.load(contentId: id, resumeContext: AppRouter.ItemDetailResumeContext(continueWatching: card),
                           scrollState: PhoneDetailScrollState())
    }

    private func openSession(_ server: DetailTestServer) async -> MobileDetailSession {
        MobileDetailSession(model: await openSecondSeason(ItemDetailViewModel(requests: server.requests)))
    }

    private func play(in session: MobileDetailSession, isShuffle: Bool = false) {
        session.stream(
            MobilePlayRequest(contentId: session.selectedEpisodeId ?? "", fileId: nil, audioTrackIndex: nil,
                              startFromBeginning: true, resumePosition: nil),
            router: AppRouter(), offer: session.currentOffer(isShuffle: isShuffle)
        )
    }

    /// Plays what the page offers, then reports the episodes as finished.
    private func finish(_ finished: Set<String>, seasons: Set<Int>, in session: MobileDetailSession) async {
        play(in: session)
        session.model.applyCompletedPlayback(contentIds: finished)
        await session.moveOn(afterFinishing: finished, played: finished.union([id]).union(seasons.map { "\(id)-S\($0)" }))
    }
    #endif

    // MARK: Helpers

    private func makeServer(secondSeasonCount: Int = 2) async -> DetailTestServer {
        let server = DetailTestServer()
        await server.set("detail:\(id)", #"{"contentId":"\#(id)","type":"series","title":"Show"}"#)
        await server.set("seasons:\(id)", seasons([1, 2]))
        await server.set("episodes:\(id):1", episodes(season: 1, count: 2))
        await server.set("episodes:\(id):2", episodes(season: 2, count: secondSeasonCount, position: 600))
        return server
    }

    /// Opens the series on season 2, as its Continue Watching card does.
    private func openSecondSeason(_ model: ItemDetailViewModel) async -> ItemDetailViewModel {
        model.initialResumeSeasonNumber = 2
        await model.loadDetail(contentId: id)
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 2)
        XCTAssertNil(model.initialResumeSeasonNumber)
        return model
    }

    private func episodeID(_ season: Int, _ episode: Int) -> String {
        "\(id)-s\(season)e\(episode)"
    }

    private func position(of episode: Int, in model: ItemDetailViewModel) -> Double? {
        model.episodes.first { $0.episodeNumber == episode }?.userData?.positionSeconds
    }

    /// Season 1 is partly watched, the rest not started.
    private func seasons(_ numbers: [Int]) -> String {
        let rows = numbers.map { number in
            #"{"contentId":"\#(id)-season-\#(number)","seasonNumber":\#(number),"episodeCount":2,"#
                + #""userData":{"played":false,"watchedCount":\#(number == 1 ? 1 : 0)}}"#
        }
        return #"{"seasons":[\#(rows.joined(separator: ","))]}"#
    }

    /// One season's episodes. `position` is episode 1's saved position.
    private func episodes(season: Int, count: Int, position: Double = 0, played: Set<Int> = []) -> String {
        let rows = (1...count).map { number in
            #"{"contentId":"\#(episodeID(season, number))","seasonNumber":\#(season),"episodeNumber":\#(number),"#
                + #""userData":{"played":\#(played.contains(number)),"positionSeconds":\#(number == 1 ? position : 0),"#
                + #""durationSeconds":2700}}"#
        }
        return #"{"episodes":[\#(rows.joined(separator: ","))]}"#
    }
}
