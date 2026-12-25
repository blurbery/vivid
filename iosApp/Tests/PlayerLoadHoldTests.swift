// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import SwiftUI
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// While playback is held for a call or lost headphones, a load starts
/// playing only when the viewer asked for it on this device after the hold
/// began. Every other load (a title asked for earlier, a recovery, a reopen,
/// a renewal, a quality or track reload) opens paused and leaves the hold in
/// place. With no hold, loads play or stay paused exactly as they were asked.
///
/// The loads are real: `PlayerViewModel.loadVivid`, the one path every load
/// takes, opens a silent file written for the test, as a download so that no
/// server is asked for anything.
@MainActor
final class PlayerLoadHoldTests: XCTestCase {
    private var hold: VividPlaybackHold { .shared }

    // The hold is the app's and outlives every player, so each test starts
    // and ends without one.
    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    // MARK: A missing video codec

    /// A server can leave the video codec out of a movie's details. The movie
    /// still has to show its picture and offer Picture in Picture from the
    /// start, without leaving the app and coming back.
    func testVideoWithNoCodecInItsDetailsShowsItsPicture() async throws {
        let movie = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "v3_h264_aac", withExtension: "mp4"))
        let model = makeModel()
        let engine = model.vividPlaybackController.engine
        try await open(movie, in: model, playing: false)
        let layer = try XCTUnwrap(engine.surface.core?.sampleBufferDisplayLayer)
        try await wait("The picture is on screen") { layer.isReadyForDisplay }
        XCTAssertEqual(engine.videoRoute, .sampleBuffer)
        #if os(iOS)
        XCTAssertNotNil(engine.softwarePiPSource)
        #endif
        if PlaybackSessionRecorder.isEnabled {
            let record = try XCTUnwrap(PlaybackSessionRecorder.shared.latest())
            XCTAssertEqual(record.setup.audioOnly, false)
            XCTAssertNotNil(record.media.width)
        }
    }

    // MARK: The router

    func testAPresentedPlayerIsNotTheViewersUnlessStamped() {
        let router = AppRouter()
        router.presentPlayer(contentId: "movie")
        XCTAssertNil(router.presentedPlayer?.viewerStart, "the default is nobody's action")
        router.presentOfflinePlayer(downloadId: "download", contentId: "movie")
        XCTAssertNil(router.presentedPlayer?.viewerStart)

        let stamp = hold.viewerStamp()
        router.presentPlayer(contentId: "movie", viewerStart: stamp)
        XCTAssertEqual(router.presentedPlayer?.viewerStart, stamp)
        router.presentOfflinePlayer(downloadId: "download", contentId: "movie", viewerStart: stamp)
        XCTAssertEqual(router.presentedPlayer?.viewerStart, stamp)
    }

    func testAPlayerPageCarriesAStampOnlyWhenItWasPushedWithOne() {
        let router = AppRouter()
        let page = Route.player(contentId: "movie", startFromBeginning: false, resumePosition: nil)
        XCTAssertFalse(router.isPlayerOpen)
        router.navigate(to: page)
        XCTAssertNil(router.viewerStart(forPlayerRoute: page))
        XCTAssertTrue(router.isPlayerOpen)
        router.goBack()
        XCTAssertFalse(router.isPlayerOpen)
        router.navigate(to: page)

        let stamp = hold.viewerStamp()
        router.navigate(to: page, viewerStart: stamp)
        XCTAssertEqual(router.viewerStart(forPlayerRoute: page), stamp)

        // The same page pushed again by something else isn't the viewer's.
        router.navigate(to: page)
        XCTAssertNil(router.viewerStart(forPlayerRoute: page))
        router.navigate(to: page, viewerStart: stamp)
        router.replaceCurrent(with: page)
        XCTAssertNil(router.viewerStart(forPlayerRoute: page))
    }

    func testAPlayerPagesStampGoesWithThePage() {
        let router = AppRouter()
        let page = Route.player(contentId: "movie", startFromBeginning: false, resumePosition: nil)
        let stamp = hold.viewerStamp()

        // Back, then the same page pushed by something that didn't stamp it.
        router.navigate(to: page, viewerStart: stamp)
        router.goBack()
        XCTAssertNil(router.viewerStart(forPlayerRoute: page), "the page has gone")
        router.path.append(page)
        XCTAssertNil(router.viewerStart(forPlayerRoute: page), "an equal page pushed later isn't the viewer's")
        router.popToRoot()

        // The navigation stack pops by writing the path itself.
        router.navigate(to: page, viewerStart: stamp)
        router.path.removeLast()
        XCTAssertNil(router.viewerStart(forPlayerRoute: page))

        // A page pushed over the player and popped leaves the player its stamp.
        router.navigate(to: page, viewerStart: stamp)
        router.navigate(to: .settings)
        XCTAssertEqual(router.viewerStart(forPlayerRoute: page), stamp)
        router.goBack()
        XCTAssertEqual(router.viewerStart(forPlayerRoute: page), stamp)

        // An equal page pushed over it without a stamp doesn't share it.
        router.navigate(to: page)
        XCTAssertNil(router.viewerStart(forPlayerRoute: page))
        router.goBack()
        XCTAssertEqual(router.viewerStart(forPlayerRoute: page), stamp, "the first page keeps its own")

        // Replaced, reset, or the stack swapped whole.
        router.replaceCurrent(with: .settings)
        XCTAssertNil(router.viewerStart(forPlayerRoute: page))
        router.navigate(to: page, viewerStart: stamp)
        router.resetToHome()
        XCTAssertNil(router.viewerStart(forPlayerRoute: page))
        router.navigate(to: page, viewerStart: stamp)
        router.path = NavigationPath([Route.settings])
        XCTAssertNil(router.viewerStart(forPlayerRoute: page))
    }

    func testAPlayerPagePushedAfterAHoldBeganKeepsTheStampOfItsPress() throws {
        let router = AppRouter()
        let page = Route.player(contentId: "movie", startFromBeginning: false, resumePosition: nil)

        // Pressed, then the call came in before the page was pushed.
        let pressedAt = hold.viewerStamp()
        hold.holdUntilPlay()
        router.navigate(to: page, viewerStart: pressedAt)
        let carried = try XCTUnwrap(router.viewerStart(forPlayerRoute: page))
        XCTAssertEqual(carried, pressedAt)
        XCTAssertFalse(hold.permitsPlay(.viewer(carried)))

        // Back, and pressed again during the hold.
        router.goBack()
        router.navigate(to: page, viewerStart: hold.viewerStamp())
        let fresh = try XCTUnwrap(router.viewerStart(forPlayerRoute: page))
        XCTAssertTrue(hold.permitsPlay(.viewer(fresh)), "the earlier page's stamp went with it")
    }

    func testAStampIsJudgedAgainstTheHoldThatIsInPlaceWhenItPlays() {
        let before = hold.viewerStamp()
        XCTAssertTrue(hold.permitsPlay(.viewer(before)))
        XCTAssertTrue(hold.permitsPlay(.automatic))

        hold.holdUntilPlay()
        XCTAssertFalse(hold.permitsPlay(.viewer(before)), "asked for before the hold began")
        XCTAssertFalse(hold.permitsPlay(.automatic))
        XCTAssertTrue(hold.permitsPlay(.viewer(hold.viewerStamp())), "asked for during the hold")
    }

    // MARK: Which start a load is given

    func testAPresentationsFirstLoadTakesItsStamp() async {
        let unstamped = makeModel(hosted: false)
        let seen = interceptFreshLoads(of: unstamped)
        unstamped.loadAndPlay(contentId: "movie", startFromBeginning: false, offlineDownloadId: "download")
        XCTAssertEqual(seen.origins, [.automatic], "appearing isn't the viewer's action")

        let stamp = hold.viewerStamp()
        let stamped = makeModel(hosted: false)
        let seenStamped = interceptFreshLoads(of: stamped)
        stamped.presentationViewerStart = stamp
        stamped.loadAndPlay(contentId: "movie", startFromBeginning: false, offlineDownloadId: "download")
        XCTAssertEqual(seenStamped.origins, [.viewer(stamp)])
        XCTAssertEqual(seenStamped.requests.map(\.offlineDownloadId), ["download"])

        // A hold that begins before the delayed player loads outranks it.
        hold.holdUntilPlay()
        XCTAssertFalse(hold.permitsPlay(seenStamped.origins[0]))
    }

    func testATransferFromAnotherDeviceIsOnlyTheViewersFromItsAcceptance() {
        let transfer = DeviceHandoffSnapshot(
            contentId: "episode", fileId: 2, sourceID: nil, position: 90,
            speed: 1, audioTrackIndex: nil, subtitleTrackIndex: -1)

        let unstamped = makeModel(hosted: false)
        let seen = interceptFreshLoads(of: unstamped)
        unstamped.acceptHandoff(transfer, requestID: UUID())
        unstamped.loadAndPlay(contentId: "episode", startFromBeginning: false)
        XCTAssertEqual(seen.origins, [.automatic], "a transfer alone isn't consent to play")

        // Accepted, then held before the other device answered.
        let acceptedAt = hold.viewerStamp()
        hold.holdUntilPlay()
        let accepted = makeModel(hosted: false)
        let seenAccepted = interceptFreshLoads(of: accepted)
        accepted.acceptHandoff(transfer, requestID: UUID())
        accepted.presentationViewerStart = acceptedAt
        accepted.loadAndPlay(contentId: "episode", startFromBeginning: false)
        XCTAssertEqual(seenAccepted.origins, [.viewer(acceptedAt)])
        XCTAssertFalse(hold.permitsPlay(seenAccepted.origins[0]))

        // Accepted during the hold.
        let during = hold.viewerStamp()
        let late = makeModel(hosted: false)
        let seenLate = interceptFreshLoads(of: late)
        late.acceptHandoff(transfer, requestID: UUID())
        late.presentationViewerStart = during
        late.loadAndPlay(contentId: "episode", startFromBeginning: false)
        XCTAssertEqual(seenLate.origins, [.viewer(during)])
        XCTAssertTrue(hold.permitsPlay(seenLate.origins[0]))
    }

    func testRetryIsTheViewersStartAndOtherReloadsAreNot() async throws {
        let model = makeModel(hosted: false)
        let seen = interceptFreshLoads(of: model)
        model.lastLoadRequest = request()
        hold.holdUntilPlay()

        model.retry()
        XCTAssertEqual(seen.origins, [.viewer(hold.viewerStamp())], "Retry is a button the viewer pressed")
        XCTAssertTrue(hold.permitsPlay(seen.origins[0]))

        // A quality pick reloads the stream but isn't a Play.
        model.switchQuality(ApplePlaybackQuality.originalId)
        XCTAssertEqual(seen.origins.count, 2)
        XCTAssertEqual(seen.origins.last, .automatic)

        // A session the server lost is renewed without anybody asking.
        model.currentTime = 0
        XCTAssertTrue(model.attemptStaleSessionRenewal(reason: "test", observedPosition: 0))
        try await wait("the renewal reaches its load") { seen.origins.count == 3 }
        XCTAssertEqual(seen.origins.last, .automatic)
        XCTAssertTrue(hold.isHeld, "asking for a load ends nothing")
    }

    // MARK: Loads with no hold

    func testWithNoHoldLoadsPlayOrStayPausedAsAsked() async throws {
        let file = try makeFile()
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController

        try await open(file, in: model)
        try await wait("an automatic load plays") { controller.engine.state == .playing }
        XCTAssertTrue(controller.shouldPlayWhenReady)

        try await open(file, in: model, playing: false)
        try await settle()
        try await assertStaysPaused(controller, "a load asked to stay paused does")
        XCTAssertFalse(controller.shouldPlayWhenReady)

        try await open(file, in: model, startOrigin: .viewer(hold.viewerStamp()))
        try await wait("the viewer's load plays") { controller.engine.state == .playing }
        XCTAssertFalse(hold.isHeld)
    }

    /// Renewing a lost session after the sleep timer has stopped playback.
    func testARecoveryAfterTheSleepTimerOpensPausedAndAllowsSleep() async throws {
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        let reopened = try preparedFile(makeFile())
        try await open(makeFile(), in: model)
        try await wait("the title plays") { controller.engine.state == .playing && model.isPlaying }
        model.sleepTimerFired()
        try await wait("the timer pauses it") { controller.engine.state == .paused && !model.isPlaying }
        XCTAssertTrue(model.allowsDeviceSleep)

        model.testRecorder?.prepareFreshPlayback = { _ in reopened }
        model.beginFreshLoad(request: request(), progressPosition: nil, origin: .recovery)
        await model.freshLoadTask?.value
        XCTAssertNotNil(model.establishedVividLoadEpoch)
        XCTAssertFalse(controller.shouldPlayWhenReady)
        try await settle()
        try await assertStaysPaused(controller)
        XCTAssertTrue(model.allowsDeviceSleep)

        model.togglePlayPause()
        XCTAssertFalse(model.allowsDeviceSleep)
    }

    func testHeadphoneLossWhileStoppingThePreviousEpisodeHoldsTheNextLoad() async throws {
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        try await open(makeFile(), in: model, playing: false)
        try await assertStaysPaused(controller)
        let next = try preparedFile(makeFile(), contentId: "next-episode")
        let request = model.nextEpisodeLoadRequest(contentId: next.watchDetail.contentId, offlineDownloadId: nil)
        model.testRecorder?.prepareFreshPlayback = { _ in next }

        // A stop takes its token before waiting for an in-flight transition.
        let bridge = model.sessionBridge
        let previous = await bridge.suspendStopForHoldTest()
        model.beginFreshLoad(request: request, progressPosition: 30, finalizeCurrentSession: true, origin: .autoplay)
        let deadline = Date().addingTimeInterval(5)
        while await bridge.jellyfinStartAttempt == previous, Date() < deadline {
            await Task.yield()
        }
        let stopping = await bridge.jellyfinStartAttempt
        XCTAssertNotEqual(stopping, previous)
        XCTAssertTrue(controller.hasCommittedActiveLoad)
        XCTAssertFalse(controller.shouldPlayWhenReady)
        hold.audioSessionChanged(.personalOutputLost)
        XCTAssertTrue(hold.heldUntilPlay)
        await bridge.finishJellyfinTransition()
        await model.freshLoadTask?.value
        XCTAssertNotNil(model.establishedVividLoadEpoch)
        XCTAssertFalse(controller.shouldPlayWhenReady)
        try await assertStaysPaused(controller)

        hold.end()
        hold.audioSessionChanged(.personalOutputLost)
        XCTAssertFalse(hold.isHeld, "The replacement has stopped waiting")
    }

    func testCallDuringFreshPreparationKeepsAutomaticLoadPaused() async throws {
        let model = makeModel()
        let prepared = try preparedFile(makeFile())
        model.testRecorder?.prepareFreshPlayback = { [weak model] _ in
            await Task.yield()
            XCTAssertNil(model?.activeVividLoadEpoch)
            let hold = VividPlaybackHold.shared
            hold.audioSessionChanged(.interruptionBegan)
            XCTAssertTrue(hold.isHeld)
            hold.audioSessionChanged(.interruptionEnded)
            XCTAssertFalse(hold.isHeld)
            return prepared
        }
        model.beginFreshLoad(request: request(), progressPosition: nil)
        await model.freshLoadTask?.value
        XCTAssertNotNil(model.establishedVividLoadEpoch)
        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)
        try await settle()
        try await assertStaysPaused(model.vividPlaybackController)
    }

    func testPlayAfterHoldDuringFreshPreparationReplacesEarlierPress() async throws {
        let model = makeModel()
        let prepared = try preparedFile(makeFile())
        let original = hold.viewerStamp()
        model.testRecorder?.prepareFreshPlayback = { [weak model] _ in
            await Task.yield()
            let model = try XCTUnwrap(model)
            XCTAssertNil(model.activeVividLoadEpoch)
            let hold = VividPlaybackHold.shared
            hold.audioSessionChanged(.interruptionBegan)
            XCTAssertFalse(hold.permitsPlay(.viewer(original)))
            model.togglePlayPause()
            XCTAssertFalse(hold.isHeld)
            return prepared
        }
        model.beginFreshLoad(request: request(), progressPosition: nil, startOrigin: .viewer(original))
        await model.freshLoadTask?.value
        XCTAssertEqual(model.vividPlaybackController.playOrigin, .viewer(hold.viewerStamp()))
        try await wait("the newer Play starts the title") { model.vividPlaybackController.engine.state == .playing }
    }

    // MARK: Loads while held

    func testFirstFrameOfAHeldReplacementPublishesPaused() throws {
        let model = makeModel(hosted: false)
        hold.holdUntilPlay()
        let spec = try VividLoadSpec(offlineURL: makeFile(), startPosition: 0, audioOnly: false)
        let epoch = model.vividPlaybackController.beginLoad(spec)
        model.activeVividLoadEpoch = epoch
        model.isPlaying = true
        model.handleVividEvent(.init(epoch: epoch, event: .firstFrame))
        XCTAssertTrue(model.hasStartedPlayback)
        XCTAssertFalse(model.isPlaying)
    }

    func testFailedIntroHonoursOnlyAPlayAfterTheLastCall() async throws {
        enum StartupFailure: Error { case failed }
        for play in [false, true] {
            for anotherCall in [false, true] {
                let file = try makeFile()
                let model = makeModel()
                let seen = interceptFreshLoads(of: model)
                let intro = CinemaIntro(contentId: "trailer", kind: .trailer)
                model.cinemaIntroQueue = .init(
                    feature: request(), featureResumePositionOverride: nil, featureTitle: nil,
                    intros: [intro], startGeneration: hold.generation)
                let controller: VividPlaybackController = model.vividPlaybackController
                controller.debugBeforeLoadCommit = { [weak controller] in
                    let hold = VividPlaybackHold.shared
                    hold.interruptionBegan()
                    hold.interruptionEnded()
                    if play { controller?.play() }
                    if anotherCall {
                        hold.interruptionBegan()
                        hold.interruptionEnded()
                    }
                    throw StartupFailure.failed
                }
                defer { controller.debugBeforeLoadCommit = nil }
                do {
                    try await open(file, in: model, intro: intro)
                    XCTFail("The intro should fail before commit")
                } catch StartupFailure.failed {}
                XCTAssertNil(model.activeVividLoadEpoch)
                XCTAssertTrue(model.skipFailedCinemaIntro("Startup failed"))
                XCTAssertEqual(seen.requests.map(\.contentId), ["hold-fixture"])
                let origin = try XCTUnwrap(seen.origins.first)
                XCTAssertEqual(hold.permitsPlay(origin), play && !anotherCall)
            }
        }
    }

    func testAnAutomaticLoadOpensPausedWhileHeld() async throws {
        let file = try makeFile()
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        hold.holdUntilPlay()

        // A play intent read before the hold (a recovery's `resumePlaying`,
        // a fresh load's default) is asked for again when the load opens.
        try await open(file, in: model, playing: true)
        try await settle()
        try await assertStaysPaused(controller)
        XCTAssertFalse(controller.shouldPlayWhenReady)
        XCTAssertFalse(model.isPlaying)
        XCTAssertTrue(hold.isHeld, "loading ends nothing")
        XCTAssertNil(model.error)
    }

    func testATitleAskedForBeforeTheHoldOpensPaused() async throws {
        let file = try makeFile()
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        // Tapped, then the call came in before the player had loaded.
        model.presentationViewerStart = hold.viewerStamp()
        hold.holdUntilPlay()

        try await open(file, in: model, startOrigin: model.presentationStartOrigin)
        try await settle()
        try await assertStaysPaused(controller)
        XCTAssertFalse(controller.shouldPlayWhenReady)
        XCTAssertTrue(hold.isHeld)
    }

    func testATitleAskedForDuringTheHoldPlaysAndEndsIt() async throws {
        let file = try makeFile()
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        hold.holdUntilPlay()
        model.presentationViewerStart = hold.viewerStamp()

        try await open(file, in: model, startOrigin: model.presentationStartOrigin)
        try await wait("the title the viewer picked plays") { controller.engine.state == .playing }
        XCTAssertTrue(controller.shouldPlayWhenReady)
        XCTAssertFalse(hold.isHeld, "the viewer's own start ends the hold")
    }

    func testAHoldThatBeginsWhileALoadOpensKeepsItPaused() async throws {
        let file = try makeFile()
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController

        controller.debugBeforeLoadCommit = { [weak model] in
            let model = try XCTUnwrap(model)
            XCTAssertNotNil(model.activeVividLoadEpoch)
            XCTAssertNil(model.establishedVividLoadEpoch)
            VividPlaybackHold.shared.holdUntilPlay()
        }
        defer { controller.debugBeforeLoadCommit = nil }
        try await open(file, in: model)

        try await settle()
        try await assertStaysPaused(controller)
        XCTAssertFalse(controller.shouldPlayWhenReady, "the intent kept from before the hold is dropped")
        XCTAssertTrue(hold.isHeld)
    }

    /// Headphones that go away while the title the viewer picked is still
    /// opening: it was armed to play, and opens paused instead of starting
    /// on the speaker.
    func testHeadphonesLostWhileALoadOpensKeepItPaused() async throws {
        let file = try makeFile()
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        model.presentationViewerStart = hold.viewerStamp()

        controller.debugBeforeLoadCommit = { [weak model] in
            let model = try XCTUnwrap(model)
            XCTAssertNotNil(model.activeVividLoadEpoch)
            XCTAssertNil(model.establishedVividLoadEpoch)
            XCTAssertTrue(model.vividPlaybackController.shouldPlayWhenReady)
            VividPlaybackHold.shared.audioSessionChanged(.personalOutputLost)
            XCTAssertTrue(VividPlaybackHold.shared.isHeld)
        }
        defer { controller.debugBeforeLoadCommit = nil }
        try await open(file, in: model, startOrigin: model.presentationStartOrigin)

        try await settle()
        try await assertStaysPaused(controller)
        XCTAssertFalse(controller.shouldPlayWhenReady)
        XCTAssertTrue(hold.isHeld, "until the viewer's Play")

        model.togglePlayPause()
        try await wait("the viewer's Play starts it") { controller.engine.state == .playing }
        XCTAssertFalse(hold.isHeld)
    }

    /// A call that begins and ends while the title the viewer picked is
    /// still opening leaves no hold, and the title still doesn't start
    /// after the call by itself.
    func testACallThatComesAndGoesWhileALoadOpensKeepsItPaused() async throws {
        try await checkCallDuringLoad(origin: .viewer(hold.viewerStamp()))
    }

    func testACallThatComesAndGoesWhileAnAutomaticLoadOpensKeepsItPaused() async throws {
        try await checkCallDuringLoad(origin: .automatic)
    }

    private func checkCallDuringLoad(origin: PlaybackStartOrigin) async throws {
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        controller.debugBeforeLoadCommit = { [weak model] in
            let model = try XCTUnwrap(model)
            XCTAssertNotNil(model.activeVividLoadEpoch, "the load starts opening")
            XCTAssertNil(model.establishedVividLoadEpoch, "the load is still opening")
            XCTAssertTrue(model.vividPlaybackController.shouldPlayWhenReady)
            let hold = VividPlaybackHold.shared
            hold.audioSessionChanged(.interruptionBegan)
            XCTAssertTrue(hold.isHeld)
            hold.audioSessionChanged(.interruptionEnded)
            XCTAssertFalse(hold.isHeld, "nothing was paused for the call, so the hold ends with it")
        }
        defer { controller.debugBeforeLoadCommit = nil }
        try await open(makeFile(), in: model, startOrigin: origin)

        try await settle()
        try await assertStaysPaused(controller)
        XCTAssertFalse(controller.shouldPlayWhenReady, "the play request from before the call is dropped")

        model.togglePlayPause()
        try await wait("the viewer's Play starts it") { controller.engine.state == .playing }
    }

    func testPlayDuringAViewerLoadReplacesThePressFromBeforeTheHold() async throws {
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        let original = hold.viewerStamp()
        controller.debugBeforeLoadCommit = { [weak model] in
            let model = try XCTUnwrap(model)
            XCTAssertNil(model.establishedVividLoadEpoch)
            let hold = VividPlaybackHold.shared
            hold.audioSessionChanged(.personalOutputLost)
            XCTAssertTrue(hold.isHeld)
            XCTAssertFalse(hold.permitsPlay(.viewer(original)))
            model.togglePlayPause()
            XCTAssertFalse(hold.isHeld)
        }
        defer { controller.debugBeforeLoadCommit = nil }
        try await open(makeFile(), in: model, startOrigin: .viewer(original))

        try await wait("the viewer's later Play starts the load") { controller.engine.state == .playing }
        XCTAssertTrue(controller.shouldPlayWhenReady)
        XCTAssertFalse(hold.isHeld)
    }

    func testTheViewersPlayWhileAHeldLoadOpensPlays() async throws {
        let file = try makeFile()
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        hold.holdUntilPlay()

        controller.debugBeforeLoadCommit = { [weak model] in
            let model = try XCTUnwrap(model)
            XCTAssertNotNil(model.activeVividLoadEpoch)
            XCTAssertNil(model.establishedVividLoadEpoch)
            XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)
            model.togglePlayPause()
        }
        defer { controller.debugBeforeLoadCommit = nil }
        try await open(file, in: model)

        try await wait("the viewer's Play starts the load") { controller.engine.state == .playing }
        XCTAssertFalse(hold.isHeld)
    }

    func testReloadsOfATitlePausedForACallStayPausedUntilTheViewersPlay() async throws {
        let file = try makeFile()
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        try await open(file, in: model)
        try await wait("the title plays") { controller.engine.state == .playing }

        controller.audioSessionChanged(.interruptionBegan)
        try await wait("the call pauses it") { controller.engine.state == .paused }
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertTrue(hold.isHeld)

        // A recovery, a reopen or a replan carries the play intent as it is.
        try await open(file, in: model, playing: controller.shouldPlayWhenReady)
        try await settle()
        try await assertStaysPaused(controller, "a reload that keeps the intent")
        // A fresh load (a renewal, a quality or burn-in reload) asks to play.
        try await open(file, in: model, playing: true)
        try await settle()
        try await assertStaysPaused(controller, "a reload that asks to play")
        XCTAssertTrue(hold.isHeld)

        model.togglePlayPause()
        try await wait("the viewer's Play starts it") { controller.engine.state == .playing }
        XCTAssertFalse(hold.isHeld)

        // With the hold over, the same reloads play again.
        try await open(file, in: model, playing: controller.shouldPlayWhenReady)
        try await wait("a reload plays once the hold is over") { controller.engine.state == .playing }
    }

    func testAReplacementPlayerIsHeldLikeTheOneItReplaced() async throws {
        let file = try makeFile()
        let first = makeModel()
        try await open(file, in: first)
        try await wait("the first player plays") { first.vividPlaybackController.engine.state == .playing }
        first.vividPlaybackController.audioSessionChanged(.personalOutputLost)
        try await wait("lost headphones pause it") { first.vividPlaybackController.engine.state == .paused }

        // A new player for the same or another title, that nobody asked for.
        let replacement = makeModel()
        try await open(file, in: replacement, startOrigin: replacement.presentationStartOrigin)
        try await settle()
        try await assertStaysPaused(replacement.vividPlaybackController)
        XCTAssertTrue(hold.isHeld)
    }

    // MARK: Actions delivered after a wait

    func testQueueDismissalCountsAsAWaitingPlayerUntilTransfer() {
        let pick = PlaybackQueueSelection(PlaybackQueueEntry(contentId: "movie", title: "Film"))
        hold.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(hold.audioInterrupted)
        hold.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(hold.permitsPlay(pick.pickedAt.presentationOrigin))
        pick.pickedAt.pendingPlayer?.playerArrived()
        hold.audioSessionChanged(.interruptionBegan)
        XCTAssertFalse(hold.audioInterrupted)
    }

    func testAbandoningOneWaitLeavesTheOtherRegistered() {
        var first: ViewerStartStamp? = hold.waitingStart()
        XCTAssertNotNil(first?.pendingPlayer)
        let second = hold.waitingStart()
        first = nil
        hold.audioSessionChanged(.personalOutputLost)
        XCTAssertTrue(hold.heldUntilPlay)
        XCTAssertFalse(hold.permitsPlay(second.presentationOrigin))
        second.pendingPlayer?.playerArrived()
        hold.end()
        hold.audioSessionChanged(.personalOutputLost)
        XCTAssertFalse(hold.isHeld)
    }

    // The phone pages are iPhone and iPad only.
    #if os(iOS)
    func testAQueuePickMadeBeforeAHoldOpensPausedOnceItsSheetHasClosed() async throws {
        let queue = PlaybackQueue { .init(server: "s", profile: "p", account: nil) }
        let item = PlaybackQueueEntry(contentId: "hold-fixture", title: "Film")
        queue.add(item, next: false)
        let file = try makeFile()
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController

        // Picked in the queue sheet, then the call came in while it closed.
        let picked = PlaybackQueueSelection(item)
        XCTAssertEqual(picked.pickedAt, hold.viewerStamp(), "stamped at the pick")
        hold.holdUntilPlay()
        let router = AppRouter()
        router.authState = .authenticated
        queue.present(picked.entry, router: router, viewerStart: picked.pickedAt)
        let presentation = try XCTUnwrap(router.presentedPlayer)
        XCTAssertEqual(presentation.viewerStart, picked.pickedAt)

        model.presentationViewerStart = presentation.viewerStart
        try await open(file, in: model, startOrigin: model.presentationStartOrigin)
        try await settle()
        try await assertStaysPaused(controller)
        XCTAssertFalse(controller.shouldPlayWhenReady)
        XCTAssertTrue(hold.isHeld)
        queue.finish(item.id, started: false)

        // Picked again during the hold.
        let again = PlaybackQueueSelection(item)
        let second = AppRouter()
        second.authState = .authenticated
        queue.present(again.entry, router: second, viewerStart: again.pickedAt)
        model.presentationViewerStart = try XCTUnwrap(second.presentedPlayer?.viewerStart)
        try await open(file, in: model, startOrigin: model.presentationStartOrigin)
        try await wait("the entry the viewer picked plays") { controller.engine.state == .playing }
        XCTAssertFalse(hold.isHeld)
    }

    func testAPhonePagesDelayedStartKeepsTheStampOfItsPress() throws {
        let session = MobileDetailSession()
        let episode = MobilePlayRequest(
            contentId: "episode", fileId: nil, audioTrackIndex: nil, startFromBeginning: true, resumePosition: nil)

        // A press that streams straight away is stamped as it happens.
        let direct = AppRouter()
        session.stream(episode, router: direct)
        XCTAssertEqual(direct.presentedPlayer?.viewerStart, hold.viewerStamp())

        // Shuffle pressed, then headphones lost before the episodes were gathered.
        let pressedAt = hold.waitingStart()
        hold.audioSessionChanged(.personalOutputLost)
        XCTAssertTrue(hold.heldUntilPlay)
        let late = AppRouter()
        session.stream(episode, router: late, viewerStart: pressedAt)
        let carried = try XCTUnwrap(late.presentedPlayer?.viewerStart)
        XCTAssertEqual(carried, pressedAt)
        XCTAssertFalse(hold.permitsPlay(.viewer(carried)), "pressed before the hold began")

        // Pressed during the hold, whether it waits or not.
        let during = hold.viewerStamp()
        let waited = AppRouter()
        session.stream(episode, router: waited, viewerStart: during)
        XCTAssertTrue(hold.permitsPlay(.viewer(try XCTUnwrap(waited.presentedPlayer?.viewerStart))))
        let straight = AppRouter()
        session.stream(episode, router: straight)
        XCTAssertTrue(hold.permitsPlay(.viewer(try XCTUnwrap(straight.presentedPlayer?.viewerStart))))
    }

    func testAPlayPressThatWaitedForItsEpisodeKeepsItsStamp() throws {
        // `playEpisode` asks about a downloaded copy or an unreachable server
        // before it streams, and neither is the case here.
        try XCTSkipUnless(ConnectionMonitor.shared.isServerReachable, "the server is marked unreachable")
        let session = MobileDetailSession()

        // Play pressed before the next episode was known, then a call.
        let pressedAt = hold.waitingStart()
        hold.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(hold.audioInterrupted)
        let late = AppRouter()
        session.playEpisode("episode", fromBeginning: false, isSeries: true, router: late,
                            viewerStart: pressedAt)
        let carried = try XCTUnwrap(late.presentedPlayer?.viewerStart)
        XCTAssertEqual(carried, pressedAt)
        XCTAssertFalse(hold.permitsPlay(.viewer(carried)))

        // Start Over, or a press once the episode is known, is a press of its
        // own.
        let now = AppRouter()
        session.playEpisode("episode", fromBeginning: true, isSeries: true, router: now)
        XCTAssertTrue(hold.permitsPlay(.viewer(try XCTUnwrap(now.presentedPlayer?.viewerStart))))
    }
    #endif

    func testChooseForMeKeepsTheStampOfThePlayPress() async throws {
        let detail = try JSONDecoder().decode(ItemDetail.self, from: Data("""
            {"contentId":"choice","type":"movie","title":"Movie","versions":[],"userData":{}}
            """.utf8))
        let version = FileVersion(fileId: 42, fileName: "choice.mkv", resolution: nil, codecVideo: nil,
                                  codecAudio: "pcm", hdr: false, container: "mkv", fileSize: 1_000,
                                  duration: 30, bitrate: 768_000, videoTracks: nil, audioTracks: nil,
                                  subtitleTracks: nil, chapters: nil)
        let model = MovieChoiceModel()
        model.debugShow(detail, version: version)

        // Play pressed, then a call before the page's task ran its checks.
        let pressedAt = hold.viewerStamp()
        hold.holdUntilPlay()
        let late = AppRouter()
        await model.play(router: late, viewerStart: pressedAt)
        let presentation = try XCTUnwrap(late.presentedPlayer)
        XCTAssertEqual(presentation.contentId, "choice")
        XCTAssertEqual(presentation.fileId, 42)
        XCTAssertEqual(presentation.viewerStart, pressedAt)
        XCTAssertFalse(hold.permitsPlay(.viewer(pressedAt)), "pressed before the hold began")

        // Pressed during the hold.
        let during = AppRouter()
        await model.play(router: during, viewerStart: hold.viewerStamp())
        XCTAssertTrue(hold.permitsPlay(.viewer(try XCTUnwrap(during.presentedPlayer?.viewerStart))))
    }

    // MARK: Links

    func testAnExternalPlayLinkNeverEndsAHold() async throws {
        let root = AppRootModel()
        #if os(iOS)
        root.returnLocked = { false }
        root.selectingAccount = { false }
        #endif
        let url = try XCTUnwrap(URL(string: "vivid://play/movie"))
        hold.holdUntilPlay()
        root.handleDeepLink(url)
        let player = makeModel()
        player.presentationViewerStart = try XCTUnwrap(root.pendingLinkStart)
        let seen = interceptFreshLoads(of: player)
        player.loadAndPlay(contentId: "movie", startFromBeginning: false, offlineDownloadId: "download")
        XCTAssertTrue(hold.isHeld)
        let origin = try XCTUnwrap(seen.origins.first)
        XCTAssertTrue(origin.isAutomatic)
        try await open(makeFile(), in: player, startOrigin: origin)
        try await assertStaysPaused(player.vividPlaybackController)
        XCTAssertTrue(hold.isHeld)
    }

    func testReplacingOrRejectingAPlayLinkStopsWaitingForItsPlayer() throws {
        let model = AppRootModel()
        #if os(iOS)
        model.returnLocked = { false }
        model.selectingAccount = { false }
        model.selectedAccount = { "owner" }
        #endif
        let url = try XCTUnwrap(URL(string: "vivid://play/movie"))
        model.handleDeepLink(url)
        XCTAssertEqual(model.pendingDeepLink, url)
        hold.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(hold.isHeld)
        hold.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(hold.isHeld)
        XCTAssertFalse(hold.permitsPlay(try XCTUnwrap(model.pendingLinkStart).presentationOrigin))
        model.handleDeepLink(try XCTUnwrap(URL(string: "vivid://item/movie")))
        hold.audioSessionChanged(.interruptionBegan)
        XCTAssertFalse(hold.isHeld)

        model.handleDeepLink(url)
        model.pendingDeepLinkAccountID = "another"
        model.openPendingDeepLink()
        hold.audioSessionChanged(.interruptionBegan)
        XCTAssertFalse(hold.isHeld)
    }

    #if os(iOS)
    func testALinkThatWaitedForSignInKeepsTheStampOfItsArrival() async throws {
        let model = AppRootModel()
        model.returnLocked = { false }
        model.selectingAccount = { false }
        model.selectedAccount = { "owner" }
        let url = try XCTUnwrap(URL(string: "vivid://play/movie"))

        let arrival = hold.generation
        model.handleDeepLink(url)
        XCTAssertEqual(model.pendingDeepLink, url, "nobody is signed in yet")
        hold.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(hold.isHeld)

        model.router.authState = .authenticated
        model.openPendingDeepLink()
        try await wait("the link opens the player") { model.router.presentedPlayer != nil }
        let waited = try XCTUnwrap(model.router.presentedPlayer?.viewerStart)
        XCTAssertEqual(waited.holdGeneration, arrival)
        XCTAssertFalse(hold.permitsPlay(waited.presentationOrigin), "it arrived before the hold began")

        // A new link during the call still cannot end it.
        model.router.presentedPlayer = nil
        model.handleDeepLink(url)
        try await wait("the link opens the player") { model.router.presentedPlayer != nil }
        let fresh = try XCTUnwrap(model.router.presentedPlayer?.viewerStart)
        XCTAssertFalse(hold.acceptViewerStart(fresh.presentationOrigin))
        XCTAssertTrue(hold.audioInterrupted)
        hold.audioSessionChanged(.interruptionEnded)
        XCTAssertTrue(hold.permitsPlay(fresh.presentationOrigin))
        XCTAssertFalse(hold.permitsPlay(waited.presentationOrigin))
    }
    #endif

    // MARK: Fixtures

    /// The starts and requests a model's fresh loads were given. The loads
    /// end there, so nothing is prepared or sent.
    @MainActor
    private final class FreshLoads {
        var origins: [PlaybackStartOrigin] = []
        var requests: [PlayerViewModel.LoadRequest] = []
    }

    private func interceptFreshLoads(of model: PlayerViewModel) -> FreshLoads {
        let seen = FreshLoads()
        model.debugFreshLoadInterceptor = { request, origin in
            seen.requests.append(request)
            seen.origins.append(origin)
            return true
        }
        return seen
    }

    /// A player view model, with its surface on screen when it opens media.
    /// A recorder is installed, so progress is recorded instead of being
    /// sent.
    private func makeModel(hosted: Bool = true) -> PlayerViewModel {
        let model = PlayerViewModel()
        model.testRecorder = PlayerTestRecorder()
        model.vividPlaybackController.setMuted(true)
        model.vividPlaybackController.activateAudioSession = { true }
        let window = hosted ? PlaybackHoldFixture.window(for: model.vividPlaybackController.engine) : nil
        let retainedWindow = window.map { TeardownBox($0) }
        let retained = TeardownBox(model)
        addTeardownBlock { @MainActor in
            if let model = retained.object {
                model.cleanup()
                await model.waitForCleanupCompletion()
            }
            retained.object = nil
            retainedWindow?.object?.isHidden = true
            retainedWindow?.object?.rootViewController = nil
            retainedWindow?.object = nil
        }
        return model
    }

    /// Thirty seconds of silence, removed after the test.
    private func makeFile() throws -> URL {
        let file = try PlaybackHoldFixture.audioFile(seconds: 30)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return file
    }

    private func request() -> PlayerViewModel.LoadRequest {
        PlayerViewModel.LoadRequest(
            contentId: "hold-fixture", preferredFileId: 42, preferredAudioTrackIndex: nil,
            preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: false
        )
    }

    private func preparedFile(_ file: URL, contentId: String = "hold-fixture") throws -> PreparedPlayback {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let detail = try decoder.decode(WatchDetail.self, from: Data("""
            {"content_id":"\(contentId)","type":"movie","title":"Hold fixture"}
            """.utf8))
        // No video codec, as a server can leave it out. Most of these tests
        // open a silent file, which has no video either.
        let version = FileVersion(fileId: 42, fileName: "hold-fixture.mkv", resolution: nil, codecVideo: nil,
                                  codecAudio: "pcm", hdr: false, container: "mkv", fileSize: 1_000,
                                  duration: 30, bitrate: 768_000, videoTracks: nil, audioTracks: nil,
                                  subtitleTracks: nil, chapters: nil)
        let session = PlaybackSessionResponse(
            sessionId: "offline-download-hold", userId: nil, profileId: nil, mediaFileId: 42,
            playMethod: "DirectPlay", position: 0, isPaused: false,
            streamUrl: file.absoluteString, audioTrackIndex: nil, durationSeconds: 30,
            subtitleUrls: nil, playbackInfo: nil
        )
        return PreparedPlayback(watchDetail: detail, selectedVersion: version, session: session)
    }

    /// Opens `file` through `PlayerViewModel.loadVivid` as a download.
    /// `startOrigin` nil leaves the load its default, as every reload does.
    private func open(
        _ file: URL, in model: PlayerViewModel, playing: Bool = true, startOrigin: PlaybackStartOrigin? = nil,
        intro: CinemaIntro? = nil
    ) async throws {
        let prepared = try preparedFile(file)
        let session = prepared.session
        let detail = prepared.watchDetail
        let version = prepared.selectedVersion
        model.offlinePlaybackContext = .init(downloadId: "download-hold", mediaItemId: "hold-fixture")
        model.activePlaybackSessionId = session.sessionId
        model.currentWatchDetail = detail
        model.currentSelectedVersion = version
        model.currentTime = 0
        model.hasReachedEndOfFile = false
        model.lastLoadRequest = intro.map { .cinemaIntro($0) } ?? request()
        let stream = StreamRequest(url: file, headers: [:], serverUrl: "")
        if let startOrigin {
            try await model.loadVivid(
                prepared: prepared, streamRequest: stream,
                expectedStreamLoadGeneration: model.streamLoadGeneration,
                shouldPlayWhenReady: playing, startOrigin: startOrigin
            )
        } else {
            try await model.loadVivid(
                prepared: prepared, streamRequest: stream,
                expectedStreamLoadGeneration: model.streamLoadGeneration,
                shouldPlayWhenReady: playing
            )
        }
    }

    private func wait(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }

    /// Long enough for a Play that shouldn't happen to have shown.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(400))
    }

    /// After `settle()`: the engine hasn't started, and it comes to rest
    /// paused.
    private func assertStaysPaused(
        _ controller: VividPlaybackController, _ message: String = "",
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        XCTAssertNotEqual(controller.engine.state, .playing, message, file: file, line: line)
        try await wait("Comes to rest paused. \(message)", file: file, line: line) {
            controller.engine.state == .paused
        }
    }
}

private extension PlaybackSessionBridge {
    func suspendStopForHoldTest() -> UUID {
        jellyfinTransitionInProgress = true
        return jellyfinStartAttempt
    }
}
