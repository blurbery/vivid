import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

@MainActor
final class PlayerPlaybackQueueTests: XCTestCase {
    private func player(offline: Bool = false) throws -> PlayerViewModel {
        let model = try PlayerPolishFixture.make(in: self, offline: offline).model
        model.playbackQueue = PlaybackQueue { .init(server: "s", profile: "p", account: nil) }
        model.attachPlaybackQueue(to: PlayerPolishFixture.contentId, offline: offline)
        return model
    }

    func testWithdrawnPresentationCannotFallThroughToOrdinaryPlay() throws {
        let model = try player()
        defer { model.cleanup() }
        var available = true
        let queue = PlaybackQueue(canStart: { available }) {
            .init(server: "s", profile: "p", account: nil)
        }
        model.playbackQueue = queue
        let router = AppRouter()
        router.authState = .authenticated
        let item = PlaybackQueueEntry(contentId: "queued", title: "Film")
        queue.add(item, next: false)
        queue.present(item, router: router)
        let presentation = try XCTUnwrap(router.presentedPlayer)
        XCTAssertEqual(presentation.queueEntryID, item.id)
        available = false
        var rejected = false
        model.loadAndPlay(contentId: item.contentId, presentationID: presentation.id,
                          queueEntryID: presentation.queueEntryID, onQueueStartRejected: { rejected = true },
                          startFromBeginning: false)
        XCTAssertTrue(rejected)
        XCTAssertNotEqual(model.lastLoadRequest?.contentId, item.contentId)
        XCTAssertNil(queue.reservedID)
        XCTAssertEqual(queue.entries, [item])
    }

    func testQueueOverridesEpisodeAndKeepsEditionUntilConfirmedStart() throws {
        let model = try player()
        defer { model.cleanup() }
        let queue = model.playbackQueue
        let movie = PlaybackQueueEntry(contentId: "movie", title: "Film", preferredFileId: 73,
                                       audioTrackIndex: 2, subtitleTrackIndex: 4)
        queue.add(movie, next: false)
        XCTAssertEqual(model.nextUpEpisode?.contentId, movie.contentId)
        model.showNextUpNow()
        model.playNextEpisodeNow()
        model.playNextEpisodeNow()
        XCTAssertEqual(model.lastLoadRequest?.preferredFileId, 73)
        XCTAssertEqual(model.lastLoadRequest?.preferredAudioTrackIndex, 2)
        XCTAssertEqual(model.lastLoadRequest?.preferredSubtitleTrackIndex, 4)
        XCTAssertEqual(queue.reservedID, movie.id)
        XCTAssertEqual(queue.entries, [movie])
        model.finishQueuedStart(started: true)
        XCTAssertTrue(queue.entries.isEmpty)
        XCTAssertNil(queue.reservedID)
    }

    func testRepeatIsASeparateViewingAndFailureKeepsItsPlace() throws {
        let model = try player()
        defer { model.cleanup() }
        let queue = model.playbackQueue
        let repeatItem = PlaybackQueueEntry(contentId: PlayerPolishFixture.contentId, title: "Pilot")
        queue.add(repeatItem, next: false)
        model.showNextUpNow()
        model.playNextEpisodeNow()
        XCTAssertEqual(queue.reservedID, repeatItem.id)
        XCTAssertEqual(model.lastLoadRequest?.startFromBeginning, true)
        model.finishQueuedStart(started: false)
        XCTAssertNil(queue.reservedID)
        XCTAssertEqual(queue.entries, [repeatItem])
    }

    func testManualSkipKeepsOtherItemsAndDoesNotMarkCurrentItemWatched() throws {
        let model = try player()
        defer { model.cleanup() }
        let queue = model.playbackQueue
        let first = PlaybackQueueEntry(contentId: "one", title: "First")
        let second = PlaybackQueueEntry(contentId: "two", title: "Second")
        queue.add(first, next: false)
        queue.add(second, next: false)
        model.playQueuedItem(second)
        XCTAssertEqual(model.lastLoadRequest?.contentId, second.contentId)
        XCTAssertTrue(model.completedContentIdsNeedingDetailAdvance.isEmpty)
        model.finishQueuedStart(started: true)
        XCTAssertEqual(queue.entries, [first])
    }

    func testSleepTimerCancellationSurvivesReorderAndLockInvalidatesPlayer() throws {
        let model = try player()
        defer { model.cleanup() }
        let queue = model.playbackQueue
        queue.add(.init(contentId: "one", title: "First"), next: false)
        model.showNextUpNow()
        model.sleepTimerFired()
        queue.add(.init(contentId: "two", title: "Second"), next: true)
        XCTAssertEqual(model.nextUpEpisode?.contentId, "two")
        XCTAssertTrue(model.nextUpAutoplayCancelled)
        XCTAssertNil(model.nextUpCountdownTask)
        queue.sessionChanged(locked: true)
        XCTAssertNil(model.nextUpEpisode)
        XCTAssertFalse(model.canPlayQueuedItem)
    }

    func testUnavailableEditionRetriesTheSameSelectionAndClosingReleasesIt() throws {
        let model = try player()
        defer { model.cleanup() }
        let queue = model.playbackQueue
        let movie = PlaybackQueueEntry(contentId: "movie", title: "Film", preferredFileId: 91)
        queue.add(movie, next: false)
        model.playQueuedItem(movie)
        model.finalizeTerminalPlaybackError("Unavailable")
        XCTAssertNil(queue.reservedID)
        XCTAssertEqual(queue.entries, [movie])
        model.retry()
        XCTAssertEqual(queue.reservedID, movie.id)
        XCTAssertEqual(model.lastLoadRequest?.preferredFileId, 91)
        model.cleanup()
        XCTAssertNil(queue.reservedID)
        XCTAssertEqual(queue.entries, [movie])
    }

    func testEndOfEpisodeAndDisabledAutoplayHoldQueuedFilm() throws {
        let model = try player()
        defer { model.cleanup() }
        let queue = model.playbackQueue
        let movie = PlaybackQueueEntry(contentId: "movie", title: "Film")
        queue.add(movie, next: false)
        model.setSleepTimer(.endOfEpisode)
        model.beginNextUpPostroll(videoEnded: false)
        model.beginNextUpPostroll(videoEnded: true)
        XCTAssertNil(queue.reservedID)
        XCTAssertNil(model.nextUpCountdownTask)
        model.setNextUpAutoPlayEnabled(false)
        model.setSleepTimer(.off)
        model.startNextUpCountdownIfNeeded()
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertEqual(queue.entries, [movie])
    }

    func testShuffleKeepsItsOrderAndLeavesTheQueueAlone() throws {
        let model = try player()
        defer { model.cleanup() }
        model.shuffleQueue = EpisodeShuffleQueue(seriesId: "show", seriesTitle: nil, episodes: [])
        let film = PlaybackQueueEntry(contentId: "film", title: "Film")
        model.playbackQueue.add(film, next: true)
        XCTAssertNil(model.queuedSuccessor)
        XCTAssertFalse(model.canPlayQueuedItem)
        XCTAssertEqual(model.playbackQueue.entries, [film])
    }

    func testOrdinaryPlayOfSameTitleDoesNotTakeQueuedRepeat() throws {
        let model = try player()
        defer { model.cleanup() }
        let item = PlaybackQueueEntry(contentId: PlayerPolishFixture.contentId, title: "Repeat")
        model.playbackQueue.add(item, next: false)
        model.attachPlaybackQueue(to: item.contentId, offline: false)
        model.finishQueuedStart(started: true)
        XCTAssertNil(model.pendingQueueEntry)
        XCTAssertEqual(model.queuedSuccessor, item)
        XCTAssertEqual(model.playbackQueue.entries, [item])
    }

    func testFirstPictureOfIntroDoesNotConsumeQueuedFeature() throws {
        let model = try player()
        defer { model.cleanup() }
        let item = PlaybackQueueEntry(contentId: PlayerPolishFixture.contentId, title: "Film")
        model.playbackQueue.add(item, next: false)
        XCTAssertTrue(model.playbackQueue.reserve(item.id))
        model.pendingQueueEntry = item
        model.lastLoadRequest?.cinemaIntro = CinemaIntro(contentId: "intro", kind: .preRoll)
        model.finishQueuedStart(started: true)
        XCTAssertEqual(model.playbackQueue.reservedID, item.id)
        model.lastLoadRequest?.cinemaIntro = nil
        model.finishQueuedStart(started: true)
        XCTAssertTrue(model.playbackQueue.entries.isEmpty)
    }

    func testServerEndDuringStartReleasesOnlyMatchingReservation() throws {
        let model = try player()
        defer { model.cleanup() }
        let item = PlaybackQueueEntry(contentId: PlayerPolishFixture.contentId, title: "Pilot")
        model.playbackQueue.add(item, next: false)
        XCTAssertTrue(model.playbackQueue.reserve(item.id))
        model.pendingQueueEntry = item
        XCTAssertNil(model.queuedSuccessor)
        let end = SiloPlaybackSessionEnd(reason: .ended, serverMessage: nil)
        XCTAssertFalse(model.leaveServerEndedSession(end, source: "replan", expectedSessionId: "old"))
        XCTAssertEqual(model.playbackQueue.reservedID, item.id)
        XCTAssertTrue(model.leaveServerEndedSession(end, source: "replan", expectedSessionId: model.activePlaybackSessionId))
        XCTAssertNil(model.playbackQueue.reservedID)
        XCTAssertEqual(model.failedQueueEntry, item)
        XCTAssertEqual(model.playbackQueue.entries, [item])
    }

    func testGroupTakingOverSameTitleDoesNotConsumeLocalSelection() throws {
        let model = try player()
        defer { model.cleanup() }
        let item = PlaybackQueueEntry(contentId: "film", title: "Film")
        model.playbackQueue.add(item, next: false)
        model.playQueuedItem(item)
        XCTAssertTrue(model.startedFromQueue)
        model.prismLoad(contentId: item.contentId, fileId: nil, position: 0)
        model.finishQueuedStart(started: true)
        XCTAssertFalse(model.startedFromQueue)
        XCTAssertNil(model.playbackQueue.reservedID)
        XCTAssertNil(model.failedQueueEntry)
        XCTAssertEqual(model.playbackQueue.entries, [item])
    }

    func testRetryAfterRemovalStillUsesTheSelectionsOwnResumePoint() throws {
        let model = try player()
        defer { model.cleanup() }
        let item = PlaybackQueueEntry(contentId: "film", title: "Film")
        model.playbackQueue.add(item, next: true)
        model.playQueuedItem(item)
        model.finalizeTerminalPlaybackError("Unavailable")
        model.playbackQueue.remove(item.id)
        model.retry()
        model.finalizeTerminalPlaybackError("Still unavailable")
        model.retry()
        XCTAssertEqual(model.failedQueueEntry, item)
        XCTAssertNil(model.playbackQueue.reservedID)
        model.finishQueuedStart(started: true)
        XCTAssertNil(model.failedQueueEntry)
    }

    func testQueueCarriesTheSameQualityAndCapAsNextUp() throws {
        let model = try player()
        defer { model.cleanup() }
        model.activeQualityId = PlaybackFallbackMode.fullHD.rawValue
        model.activeBandwidthCap = .inEffect(10_000)
        let item = PlaybackQueueEntry(contentId: "film", title: "Film")
        model.playbackQueue.add(item, next: true)
        model.playQueuedItem(item)
        XCTAssertEqual(model.lastLoadRequest?.preferredQualityOverride, PlaybackFallbackMode.fullHD.rawValue)
        XCTAssertEqual(model.lastLoadRequest?.carriedBandwidthCap, .inEffect(10_000))
    }

    // MARK: Playback holds

    /// A call or lost headphones over a player that was playing. The hold is
    /// the app's, so it is taken down again after the test.
    private func holdPlayback(of model: PlayerViewModel) {
        addTeardownBlock { @MainActor in VividPlaybackHold.shared.resetForTesting() }
        VividPlaybackHold.shared.resetForTesting()
        VividPlaybackHold.shared.holdUntilPlay()
        model.vividPlaybackController.pause()
    }

    func testNextUpDoesNotAdvanceTheQueueDuringAHold() throws {
        let model = try player()
        defer { model.cleanup() }
        let queue = model.playbackQueue
        let film = PlaybackQueueEntry(contentId: "film", title: "Film")
        queue.add(film, next: false)
        model.showNextUpNow()
        holdPlayback(of: model)
        let loads = model.freshLoadGeneration

        // The end of Next Up's count, and the last moments of the title.
        model.playNextEpisode(startOrigin: .automatic)
        model.currentTime = PlayerPolishFixture.duration - 0.1
        model.updateNextUpPresentation(for: model.currentTime)

        // The entry stays in the queue, unreserved, and nothing loads.
        XCTAssertNil(queue.reservedID)
        XCTAssertNil(model.pendingQueueEntry)
        XCTAssertEqual(queue.entries, [film])
        XCTAssertEqual(model.freshLoadGeneration, loads)
        XCTAssertEqual(model.lastLoadRequest?.contentId, PlayerPolishFixture.contentId)
        XCTAssertEqual(model.queuedNextUpEntry, film)
        XCTAssertTrue(VividPlaybackHold.shared.isHeld)

        // An automatic start of the entry itself is refused the same way.
        model.playQueuedItem(film, startOrigin: .automatic)
        XCTAssertNil(queue.reservedID)
        XCTAssertEqual(model.freshLoadGeneration, loads)
    }

    func testTheViewersPickStartsAQueuedItemDuringAHold() throws {
        let model = try player()
        defer { model.cleanup() }
        let queue = model.playbackQueue
        let first = PlaybackQueueEntry(contentId: "one", title: "First")
        let second = PlaybackQueueEntry(contentId: "two", title: "Second")
        queue.add(first, next: false)
        queue.add(second, next: false)
        holdPlayback(of: model)
        var origins: [PlaybackStartOrigin] = []
        model.debugFreshLoadInterceptor = { _, origin in
            origins.append(origin)
            return false
        }

        // Picked from the queue list in the player.
        model.playQueuedItem(second)

        // The pick itself ends the hold, before the controller opens the
        // title (which would end it too).
        XCTAssertFalse(VividPlaybackHold.shared.isHeld, "The pick ends the hold at the press")
        XCTAssertEqual(queue.reservedID, second.id)
        XCTAssertEqual(model.lastLoadRequest?.contentId, second.contentId)
        // The load carries the viewer's action, stamped during the hold, so
        // it plays and ends the hold when it reaches the controller.
        XCTAssertEqual(origins, [.viewer(VividPlaybackHold.shared.viewerStamp())])
        XCTAssertTrue(VividPlaybackHold.shared.permitsPlay(try XCTUnwrap(origins.first)))
    }

    func testPlayNowStartsTheQueuedItemDuringAHold() throws {
        let model = try player()
        defer { model.cleanup() }
        let queue = model.playbackQueue
        let film = PlaybackQueueEntry(contentId: "film", title: "Film")
        queue.add(film, next: false)
        model.showNextUpNow()
        holdPlayback(of: model)

        model.playNextEpisodeNow()

        XCTAssertFalse(VividPlaybackHold.shared.isHeld, "Play Now ends the hold at the press")
        XCTAssertEqual(queue.reservedID, film.id)
        XCTAssertEqual(model.lastLoadRequest?.contentId, film.contentId)
    }

    func testAPickFromTheQueueOutsideThePlayerCarriesWhenItWasMade() throws {
        addTeardownBlock { @MainActor in VividPlaybackHold.shared.resetForTesting() }
        VividPlaybackHold.shared.resetForTesting()
        let queue = PlaybackQueue { .init(server: "s", profile: "p", account: nil) }
        let item = PlaybackQueueEntry(contentId: "queued", title: "Film")
        queue.add(item, next: false)

        // A tap that presents straight away is stamped as it happens.
        let router = AppRouter()
        router.authState = .authenticated
        queue.present(item, router: router)
        XCTAssertEqual(router.presentedPlayer?.viewerStart, VividPlaybackHold.shared.viewerStamp())
        queue.finish(item.id, started: false)

        // A pick delivered later keeps the stamp it was made with, which a
        // hold that began in between then refuses.
        let picked = VividPlaybackHold.shared.viewerStamp()
        VividPlaybackHold.shared.holdUntilPlay()
        let later = AppRouter()
        later.authState = .authenticated
        queue.present(item, router: later, viewerStart: picked)
        XCTAssertEqual(later.presentedPlayer?.viewerStart, picked)
        XCTAssertFalse(VividPlaybackHold.shared.permitsPlay(.viewer(picked)))
    }

    func testAPickInThePlayerMadeBeforeAHoldDoesNotStartAfterIt() throws {
        let model = try player()
        defer { model.cleanup() }
        let queue = model.playbackQueue
        let film = PlaybackQueueEntry(contentId: "film", title: "Film")
        queue.add(film, next: false)
        VividPlaybackHold.shared.resetForTesting()

        // Picked in the queue sheet, then the call came in while it closed.
        let picked = VividPlaybackHold.shared.viewerStamp()
        holdPlayback(of: model)
        let loads = model.freshLoadGeneration
        model.playQueuedItem(film, viewerStart: picked)

        // The entry stays in the queue, unreserved, and nothing loads.
        XCTAssertNil(queue.reservedID)
        XCTAssertNil(model.pendingQueueEntry)
        XCTAssertEqual(queue.entries, [film])
        XCTAssertEqual(model.freshLoadGeneration, loads)
        XCTAssertEqual(model.lastLoadRequest?.contentId, PlayerPolishFixture.contentId)
        XCTAssertTrue(VividPlaybackHold.shared.isHeld)

        // Picked again during the hold.
        var origins: [PlaybackStartOrigin] = []
        model.debugFreshLoadInterceptor = { _, origin in
            origins.append(origin)
            return false
        }
        let again = VividPlaybackHold.shared.viewerStamp()
        model.playQueuedItem(film, viewerStart: again)
        XCTAssertFalse(VividPlaybackHold.shared.isHeld, "The pick made during the hold ends it at once")
        XCTAssertEqual(queue.reservedID, film.id)
        XCTAssertEqual(model.lastLoadRequest?.contentId, film.contentId)
        XCTAssertEqual(origins, [.viewer(again)])
        XCTAssertTrue(VividPlaybackHold.shared.permitsPlay(.viewer(again)))
    }

    func testWithNoHoldAPickInThePlayerDeliveredLateStillStarts() throws {
        addTeardownBlock { @MainActor in VividPlaybackHold.shared.resetForTesting() }
        VividPlaybackHold.shared.resetForTesting()
        let model = try player()
        defer { model.cleanup() }
        let film = PlaybackQueueEntry(contentId: "film", title: "Film")
        model.playbackQueue.add(film, next: false)

        let picked = VividPlaybackHold.shared.viewerStamp()
        model.playQueuedItem(film, viewerStart: picked)
        XCTAssertEqual(model.playbackQueue.reservedID, film.id)
        XCTAssertEqual(model.lastLoadRequest?.contentId, film.contentId)
    }

    func testDownloadNeverConsumesTheStreamingQueue() throws {
        let model = try player(offline: true)
        let item = PlaybackQueueEntry(contentId: "movie", title: "Film")
        model.playbackQueue.add(item, next: false)
        model.playQueuedItem(item)
        XCTAssertFalse(model.canPlayQueuedItem)
        XCTAssertNil(model.queuedSuccessor)
        XCTAssertNil(model.playbackQueue.reservedID)
        XCTAssertEqual(model.lastLoadRequest?.contentId, PlayerPolishFixture.contentId)
    }
}
