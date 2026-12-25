// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import AVFoundation
import Foundation
import UIKit
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// After the system's media services restart, every player's engine is dead.
/// The app's hold pauses and holds first, and the player then opens what was
/// open again on a new engine, where it was and paused. Only the viewer's
/// Play resumes. With no reset, and with no player open, nothing changes.
///
/// The loads are real: `PlayerViewModel.loadVivid` opens a silent file
/// written for the test, as a download so that no server is asked for
/// anything. The simulator's media services don't really restart, so the
/// engine a test calls dead still works; what is tested is what the player
/// does about the notification. Where a test needs to hold a rebuild open or
/// make it fail, `debugMediaServicesRebuildLoader` stands in for the load.
@MainActor
final class MediaServicesResetTests: XCTestCase {
    private var hold: VividPlaybackHold { .shared }

    private struct Player {
        let model: PlayerViewModel
        let controller: VividPlaybackController
        let recorder: PlayerTestRecorder
        let file: URL
    }

    /// Lets a stand-in rebuild wait until the test releases it.
    @MainActor
    private final class Gate {
        var isOpen = false
        var opened: [Double] = []
    }

    /// Suspend startup or the readiness check until the test releases it.
    @MainActor
    private final class StartupGate {
        private var continuation: CheckedContinuation<Void, Never>?
        var isWaiting: Bool { continuation != nil }

        func wait() async {
            await withCheckedContinuation { continuation = $0 }
        }

        func release() {
            continuation?.resume()
            continuation = nil
        }
    }

    private struct RebuildFailed: Error {}

    private let sessionId = "offline-download-reset"
    private let siloSessionId = "silo-session-reset"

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

    // MARK: Playing and paused

    func testAResetWhilePlayingPausesHoldsAndRebuildsOnceWhereItWas() async throws {
        let player = try await openPlayer()
        let model = player.model
        let controller = player.controller
        try await seek(model, to: 12)

        await postReset()

        XCTAssertTrue(hold.heldUntilPlay, "held until the viewer's Play")
        XCTAssertTrue(hold.needsAudioSessionActivation)
        XCTAssertFalse(controller.shouldPlayWhenReady, "paused through the ordinary pause")
        XCTAssertNotNil(model.protocolV3ReplanTask, "the rebuild owns the load")
        XCTAssertEqual(model.authenticationReloadGeneration, model.streamLoadGeneration)
        XCTAssertTrue(model.isLoading)
        let heldAt = model.currentTime
        XCTAssertGreaterThanOrEqual(heldAt, 12 - 0.01)
        await settleRebuild(model)

        let positions = rebuildPositions(player.recorder)
        XCTAssertEqual(positions.count, 1, "one rebuild for one reset")
        XCTAssertEqual(positions.first ?? 0, heldAt, accuracy: 0.001, "at the player's own position")
        XCTAssertFalse(controller.activeLoadPredatesMediaServicesReset, "the engine is new")
        XCTAssertTrue(controller.hasCommittedActiveLoad)
        XCTAssertNil(model.error)
        XCTAssertNil(model.protocolV3ReplanTask)
        XCTAssertNil(model.authenticationReloadGeneration)
        XCTAssertFalse(model.mediaServicesRebuildPending)

        try await settle()
        try await assertStaysPaused(controller, "the rebuilt load opens paused")
        XCTAssertFalse(model.isPlaying)
        XCTAssertFalse(controller.shouldPlayWhenReady)
        XCTAssertTrue(hold.isHeld, "rebuilding ends nothing")
        XCTAssertEqual(controller.engine.clock.currentTime, heldAt, accuracy: 1.5, "the new engine opened there")
        XCTAssertEqual(model.currentTime, heldAt, accuracy: 1.5)

        // The Play button, a gesture, the keyboard and the Siri Remote.
        model.togglePlayPause()
        try await wait("the viewer's Play starts it") { controller.engine.state == .playing }
        XCTAssertFalse(hold.isHeld)
        XCTAssertFalse(hold.needsAudioSessionActivation, "that Play asked for the audio session")
        try await wait("it plays on from where it was") { controller.engine.clock.currentTime > heldAt + 0.3 }
        XCTAssertLessThan(controller.engine.clock.currentTime, heldAt + 6)
        XCTAssertEqual(rebuildPositions(player.recorder).count, 1, "and nothing rebuilds again")
    }

    func testAResetWhilePausedRebuildsPausedAndHoldsUntilPlay() async throws {
        let player = try await openPlayer(playing: false)
        let model = player.model
        let controller = player.controller

        await postReset()
        XCTAssertTrue(hold.heldUntilPlay, "a paused player is held too")
        await settleRebuild(model)

        XCTAssertEqual(rebuildPositions(player.recorder).count, 1)
        XCTAssertFalse(controller.activeLoadPredatesMediaServicesReset)
        try await settle()
        try await assertStaysPaused(controller)
        XCTAssertTrue(hold.isHeld)

        model.togglePlayPause()
        try await wait("the viewer's Play starts it") { controller.engine.state == .playing }
        XCTAssertFalse(hold.isHeld)
    }

    func testWithNoResetNothingIsRebuiltOrHeld() async throws {
        let player = try await openPlayer()
        let model = player.model

        // Everything that asks the question, with no reset to answer.
        XCTAssertFalse(model.rebuildAfterMediaServicesResetIfNeeded())
        model.recoverPendingUnexpectedEnd()
        try await seek(model, to: 5)

        XCTAssertFalse(player.controller.activeLoadPredatesMediaServicesReset)
        XCTAssertNil(model.protocolV3ReplanTask)
        XCTAssertEqual(rebuildPositions(player.recorder), [])
        XCTAssertFalse(hold.isHeld)
        XCTAssertEqual(player.controller.engine.state, .playing)
        if PlaybackSessionRecorder.isEnabled {
            let totals = try XCTUnwrap(PlaybackSessionRecorder.shared.latest()?.totals)
            XCTAssertNil(totals.mediaServicesResets)
            XCTAssertNil(totals.mediaServicesRebuilds)
            XCTAssertNil(totals.recentMediaServicesRebuilds)
        }
    }

    // MARK: Nothing to rebuild

    func testAResetWithNoPlayerOpenDoesNothing() async throws {
        // A call holds nothing only when no player is open at all, which is
        // how this test knows that none of another test's players is.
        hold.audioSessionChanged(.interruptionBegan)
        let anotherPlayerIsOpen = hold.isHeld
        hold.resetForTesting()
        try XCTSkipIf(anotherPlayerIsOpen, "another test's player is still open")
        let generation = hold.generation

        await postReset()

        XCTAssertFalse(hold.isHeld)
        XCTAssertFalse(hold.needsAudioSessionActivation)
        XCTAssertEqual(hold.generation, generation)
    }

    func testResetBeforeAcceptedHandoffPlayerArrivesRefusesItsEarlierStart() async throws {
        let stamp = hold.viewerStamp()
        let token = hold.awaitPlayer()
        await postReset()
        XCTAssertTrue(hold.heldUntilPlay)
        XCTAssertNotEqual(stamp, hold.viewerStamp())
        let model = makeModel()
        hold.stopAwaitingPlayer(token)
        try await open(makeFile(), in: model, origin: .viewer(stamp))
        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)
        try await assertStaysPaused(model.vividPlaybackController)
        XCTAssertTrue(hold.isHeld)
    }

    func testARetryScreenOrAClosedPlayerIsNotRebuilt() async throws {
        let player = try await openPlayer()
        let model = player.model
        model.finalizeTerminalPlaybackError("The source could not be opened.")
        XCTAssertNil(model.openedSource)
        XCTAssertNotNil(model.error)

        await postReset()

        XCTAssertNil(model.protocolV3ReplanTask)
        XCTAssertFalse(model.mediaServicesRebuildPending, "answered: nothing is open to rebuild")
        XCTAssertEqual(rebuildPositions(player.recorder), [])
        XCTAssertNotNil(model.error, "the Retry screen stays")

        // A closed player has left the hold and hears nothing.
        hold.resetForTesting()
        let closed = try await openPlayer()
        closed.model.cleanup()
        await postReset()
        XCTAssertNil(closed.model.openedSource)
        XCTAssertNil(closed.model.protocolV3ReplanTask)
        XCTAssertFalse(closed.model.mediaServicesRebuildPending)
        XCTAssertEqual(rebuildPositions(closed.recorder), [])
    }

    func testATitleAtItsEndKeepsItsEndUntilTheViewerSeeksBack() async throws {
        let player = try await openPlayer()
        let model = player.model
        let gate = standInRebuild(for: model, open: true)
        // As the end of the item leaves it.
        player.controller.pause()
        model.hasReachedEndOfFile = true
        let entries = player.recorder.entries

        await postReset()

        XCTAssertTrue(hold.isHeld)
        XCTAssertNil(model.protocolV3ReplanTask)
        XCTAssertTrue(model.mediaServicesRebuildPending, "put off, not forgotten")
        XCTAssertEqual(gate.opened, [])
        XCTAssertEqual(player.recorder.entries, entries, "the end of the item doesn't run again")
        XCTAssertTrue(model.hasReachedEndOfFile)

        // Keep Watching, a scrub back or Replay all seek.
        model.commitSeek(to: 5, source: "test")
        XCTAssertNotNil(model.protocolV3ReplanTask)
        await settleRebuild(model)
        XCTAssertEqual(gate.opened, [5], "rebuilt at the seek's target")
        XCTAssertFalse(model.mediaServicesRebuildPending)
        XCTAssertNil(model.seekTargetTime, "the seek has nothing left to land")
    }

    func testKeepWatchingAfterResetRebuildsAndPlaysTheLastTenSeconds() async throws {
        let player = try await openPlayer(playing: false)
        let model = player.model
        model.currentTime = model.duration
        model.hasReachedEndOfFile = true
        model.showNextUpScreen = true
        model.nextUpScreenVideoEnded = true
        await postReset()
        XCTAssertTrue(model.keepWatchingCurrentEpisode())
        await settleRebuild(model)
        XCTAssertFalse(hold.isHeld)
        XCTAssertTrue(player.controller.shouldPlayWhenReady)
        XCTAssertEqual(rebuildPositions(player.recorder), [20])
        try await wait("Keep Watching starts the replacement engine") {
            player.controller.engine.state == .playing && model.isPlaying
        }
    }

    func testRewindAfterResetDropsPlayLeftAtTheEnd() async throws {
        let player = try await playerWithPlayLeftAtEndAfterReset()
        XCTAssertTrue(player.model.commitSeek(to: 5, source: "prism"))
        await settleRebuild(player.model)
        XCTAssertEqual(rebuildPositions(player.recorder), [5])
        XCTAssertFalse(player.controller.shouldPlayWhenReady)
        try await assertStaysPaused(player.controller)
    }

    func testKeepWatchingAfterResetReplacesPlayLeftAtTheEnd() async throws {
        let player = try await playerWithPlayLeftAtEndAfterReset()
        XCTAssertTrue(player.model.keepWatchingCurrentEpisode())
        await settleRebuild(player.model)
        XCTAssertEqual(rebuildPositions(player.recorder), [20])
        try await wait("Keep Watching plays the replacement") { player.controller.engine.state == .playing }
    }

    private func playerWithPlayLeftAtEndAfterReset() async throws -> Player {
        let player = try await openPlayer()
        let model = player.model
        model.commitSeek(to: 29)
        try await wait("the title ends") { model.hasReachedEndOfFile && player.controller.engine.state == .ended }
        await postReset()
        XCTAssertTrue(model.mediaServicesRebuildPending)
        XCTAssertTrue(hold.isHeld)
        player.controller.play()
        try await wait("Play reaches the ended engine") { player.controller.engine.holdsPlayPressedAtEnd }
        XCTAssertFalse(hold.isHeld)
        XCTAssertTrue(player.controller.shouldPlayWhenReady)
        return player
    }

    func testPlainSeekAfterResetAtEndRebuildsPaused() async throws {
        let player = try await openPlayer(playing: false)
        let model = player.model
        model.hasReachedEndOfFile = true
        await postReset()
        XCTAssertTrue(model.commitSeek(to: 5))
        await settleRebuild(model)
        XCTAssertEqual(rebuildPositions(player.recorder), [5])
        XCTAssertTrue(hold.isHeld)
        XCTAssertFalse(player.controller.shouldPlayWhenReady)
        try await assertStaysPaused(player.controller)
    }

    // MARK: Ownership of the load

    func testAcceptedPublicationRetiresTheSenderWithoutRebuilding() async throws {
        try await checkPublication(accepted: true)
    }

    func testCancelledPublicationRebuildsTheSenderOnce() async throws {
        try await checkPublication(accepted: false)
    }

    private func checkPublication(accepted: Bool) async throws {
        let player = try await openPlayer()
        let model = player.model
        #if os(iOS)
        model.playerPresentationDidAppear()
        #endif
        let epoch = model.activeVividLoadEpoch
        let gate = Gate()
        model.beginHandoffDrain()
        let publication = Task<Void, Error> { @MainActor in
            while !gate.isOpen { try await Task.sleep(for: .milliseconds(10)) }
            model.debugResetPublication = nil
            model.endHandoffDrain(transferred: accepted)
            if accepted { model.finishHandoff() }
        }
        model.debugResetPublication = publication
        await postReset()
        let outgoing = try XCTUnwrap(epoch)
        model.handleVividEvent(.init(epoch: outgoing, event: .ended))
        model.handleVividEvent(.init(epoch: outgoing, event: .failure(
            PlaybackErrorInfo(kind: .softwarePipelineFailed, message: "The audio output stopped."))))
        XCTAssertNil(model.error)
        XCTAssertTrue(model.handoffDraining)
        XCTAssertTrue(model.suppressHandoffProgress)
        XCTAssertTrue(model.mediaServicesRebuildPending)
        XCTAssertNil(model.protocolV3ReplanTask)
        XCTAssertEqual(epoch, model.activeVividLoadEpoch)
        gate.isOpen = true
        try await publication.value
        if accepted {
            await Task.yield()
            XCTAssertTrue(model.handoffRetired)
            XCTAssertTrue(model.suppressHandoffProgress)
            XCTAssertEqual(epoch, model.activeVividLoadEpoch)
            XCTAssertTrue(rebuildPositions(player.recorder).isEmpty)
        } else {
            try await wait("the cancelled transfer leaves the title here") { model.activeVividLoadEpoch != epoch }
            await settleRebuild(model)
            XCTAssertFalse(model.suppressHandoffProgress)
            XCTAssertEqual(rebuildPositions(player.recorder).count, 1)
            XCTAssertTrue(player.controller.hasCommittedActiveLoad)
            XCTAssertFalse(player.controller.shouldPlayWhenReady)
        }
    }

    #if os(iOS)
    func testPictureInPictureWaitsForTheCoverToReturn() async throws {
        let player = try await openPlayer()
        let model = player.model
        let surface = player.controller.engine.surface
        let host = try XCTUnwrap(surface.superview)
        model.playerPresentationDidAppear()
        model.pictureInPictureCoverWillClose()
        surface.removeFromSuperview()
        await postReset()
        XCTAssertTrue(model.mediaServicesRebuildPending)
        XCTAssertNil(model.protocolV3ReplanTask)
        XCTAssertTrue(hold.isHeld)
        host.addSubview(surface)
        model.playerPresentationDidAppear()
        await settleRebuild(model)
        XCTAssertNil(model.error)
        XCTAssertEqual(rebuildPositions(player.recorder).count, 1)
        XCTAssertTrue(player.controller.hasCommittedActiveLoad)
        XCTAssertTrue(hold.isHeld)
        try await assertStaysPaused(player.controller)
    }

    func testPictureInPictureSkipsSetTheDeferredRebuildPosition() async throws {
        let file = try VividPlaybackBoundaryTests().embeddedMediaFixture(secondAudio: true, durationSeconds: 30)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let model = makeModel()
        try await open(file, in: model, playing: false)
        let engine = model.vividPlaybackController.engine
        let source = try XCTUnwrap(engine.softwarePiPSource)
        let host = try XCTUnwrap(engine.surface.superview)
        model.playerPresentationDidAppear()
        model.pictureInPictureCoverWillClose()
        engine.surface.removeFromSuperview()
        await postReset()

        let start = model.currentTime
        source.skip(by: 10)
        source.skip(by: -3)
        XCTAssertEqual(model.openedSource?.deferredSeek?.position, start + 7)
        XCTAssertNil(model.seekReplanTask)
        XCTAssertNil(model.protocolV3ReplanTask)
        host.addSubview(engine.surface)
        model.playerPresentationDidAppear()
        await settleRebuild(model)

        XCTAssertEqual(rebuildPositions(try XCTUnwrap(model.testRecorder)), [start + 7])
        XCTAssertNil(model.error)
        XCTAssertTrue(hold.isHeld)
        try await assertStaysPaused(model.vividPlaybackController)
    }

    func testSeekBeforeHLSOriginWaitsForPictureInPictureCoverAfterReset() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true, hlsOffset: 600)
        let model = player.model
        let epoch = try XCTUnwrap(model.activeVividLoadEpoch)
        let surface = player.controller.engine.surface
        let host = try XCTUnwrap(surface.superview)
        model.duration = 630
        model.currentTime = 610
        model.playerPresentationDidAppear()
        model.pictureInPictureCoverWillClose()
        surface.removeFromSuperview()
        await postReset()
        XCTAssertTrue(model.commitSeek(to: 620))
        XCTAssertTrue(model.commitSeek(to: 30, source: "remote"))
        model.handleVividEvent(.init(epoch: epoch, event: .playerTime(12)))
        XCTAssertEqual(model.currentTime, 30)
        XCTAssertNil(model.seekReplanTask)
        XCTAssertNil(model.seekTargetTime)
        XCTAssertNil(model.protocolV3ReplanTask)
        XCTAssertNil(model.freshLoadTask)
        XCTAssertTrue(model.mediaServicesRebuildPending)
        host.addSubview(surface)
        model.playerPresentationDidAppear()
        await settleRebuild(model)
        XCTAssertEqual(replanClassifications(player.recorder), ["seek_reanchor"])
        XCTAssertEqual(player.recorder.replanPosition, 30)
        XCTAssertEqual(rebuildPositions(player.recorder), [])
        XCTAssertTrue(hold.isHeld)
    }

    func testResetDuringFreshLoadLeavesOutgoingReceiverToTheReplacement() async throws {
        let player = try await openPlayer()
        let model = player.model
        model.offlinePlaybackContext = nil
        player.controller.debugCommitAirPlayReceiver(at: 12)
        model.currentTime = 12
        model.beginFreshLoad(request: .init(
            contentId: "next", preferredFileId: nil, preferredAudioTrackIndex: nil,
            preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: true
        ), progressPosition: nil)
        let replacement = try XCTUnwrap(model.freshLoadTask)
        defer { replacement.cancel() }
        XCTAssertNil(model.activeVividLoadEpoch)
        XCTAssertNil(model.openedSource)
        let generation = model.freshLoadGeneration
        hold.mediaServicesWereReset()
        XCTAssertTrue(player.controller.isAirPlayHandOffEngaged)
        XCTAssertFalse(replacement.isCancelled)
        XCTAssertEqual(model.freshLoadGeneration, generation)
        XCTAssertEqual(model.lastLoadRequest?.contentId, "next")
        XCTAssertNil(player.recorder.freshResumePosition)
        XCTAssertTrue(model.mediaServicesRebuildPending)
    }

    func testResetHandBackRestoresSecondarySubtitleForTheSameFile() async throws {
        let file = try VividPlaybackBoundaryTests().embeddedMediaFixture(secondAudio: true, durationSeconds: 30)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let model = makeModel()
        try await open(file, in: model, playing: false)
        let secondary = try XCTUnwrap(model.subtitleTracks.last)
        model.selectSecondarySubtitle(secondary)
        XCTAssertEqual(model.selectedSecondarySubtitleId, secondary.trackId)
        model.offlinePlaybackContext = nil
        model.testRecorder?.resetPlayback = try XCTUnwrap(model.openedSource?.prepared)
        model.vividPlaybackController.debugCommitAirPlayReceiver(at: 0)
        hold.mediaServicesWereReset()
        let load = try XCTUnwrap(model.freshLoadTask)
        await load.value
        XCTAssertNil(model.error)
        XCTAssertEqual(model.selectedSecondarySubtitleId, secondary.trackId)
        XCTAssertTrue(model.vividPlaybackController.engine.isSecondarySubtitleActive)
        try await assertStaysPaused(model.vividPlaybackController)
    }

    // MARK: An ordinary Silo replan

    /// An audio, quality or output change opens a new engine, which starts
    /// with no second subtitle.
    func testAReplanKeepsTheSecondSubtitleOnlyInTheSameFile() async throws {
        for sameFile in [true, false] {
            let file = try VividPlaybackBoundaryTests().embeddedMediaFixture(secondAudio: true, durationSeconds: 30)
            addTeardownBlock { try? FileManager.default.removeItem(at: file) }
            let model = makeModel()
            try await open(file, in: model, playing: false)
            model.offlinePlaybackContext = nil
            let secondary = try XCTUnwrap(model.subtitleTracks.last)
            model.selectSecondarySubtitle(secondary)
            XCTAssertTrue(model.vividPlaybackController.engine.isSecondarySubtitleActive)
            let playing = try XCTUnwrap(model.openedSource?.prepared)
            if !sameFile {
                // Another version was playing until now.
                model.currentSelectedVersion = FileVersion(
                    fileId: 43, fileName: "other.mkv", resolution: nil, codecVideo: nil, codecAudio: "pcm", hdr: false,
                    container: "mkv", fileSize: 1_000, duration: 30, bitrate: 768_000, videoTracks: nil,
                    audioTracks: nil, subtitleTracks: nil, chapters: nil)
            }
            model.testRecorder?.replanAnswer = { playing }

            XCTAssertTrue(model.attemptProtocolV3Replan(
                position: 0, classification: "audio_track_changed", message: "test"))
            await settleRebuild(model)

            XCTAssertNil(model.error)
            XCTAssertEqual(model.selectedSecondarySubtitleId, sameFile ? secondary.trackId : nil)
            XCTAssertEqual(model.vividPlaybackController.engine.isSecondarySubtitleActive, sameFile)
        }
    }

    /// The old stream plays on while Silo answers, and can be skipped.
    func testASeekMadeDuringAReplanIsRepeatedOnTheReplacement() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true)
        let model = player.model
        let answer = try XCTUnwrap(model.openedSource?.prepared)
        player.recorder.replanAnswer = { [weak model] in
            model?.commitSeek(to: 15)
            model?.commitSeek(to: 20)
            return answer
        }
        XCTAssertTrue(model.attemptProtocolV3Replan(
            position: 10, classification: "audio_track_changed", message: "test"))
        await settleRebuild(model)
        await model.seekReplanTask?.value

        XCTAssertNil(model.error)
        XCTAssertNil(model.pendingProtocolV3SeekReanchorPosition)
        XCTAssertEqual(replanClassifications(player.recorder), ["audio_track_changed"])
        XCTAssertEqual(model.currentTime, 20, accuracy: 0.5)
        XCTAssertEqual(player.controller.engine.clock.currentTime, 20, accuracy: 0.5)
    }

    /// Silo refuses the change, so the old stream carries on from the seek
    /// it already made.
    func testASeekMadeDuringARefusedChangeIsNotRepeated() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true)
        let model = player.model
        model.startedVividLoadEpoch = model.activeVividLoadEpoch
        let plan = try XCTUnwrap(model.activePreparedProtocolV3)
        player.recorder.replanAnswer = { [weak model, siloSessionId] in
            model?.commitSeek(to: 20)
            // Making the seek again would clear this.
            model?.savedPausedPlace = 20
            throw PlaybackSessionBridge.RefusedPickerChange(
                sessionID: siloSessionId,
                stamp: .init(playback: plan.playbackAttemptId, plan: plan.planAttemptId, key: plan.planAttemptKey),
                limit: nil)
        }
        XCTAssertTrue(model.attemptProtocolV3Replan(
            position: 10, classification: "quality_changed", message: "test", completesQualitySwitch: true))
        await model.protocolV3ReplanTask?.value

        XCTAssertNil(model.error)
        XCTAssertNil(model.pendingProtocolV3SeekReanchorPosition)
        XCTAssertEqual(model.savedPausedPlace, 20, "the seek isn't made twice")
        XCTAssertEqual(model.currentTime, 20, accuracy: 0.5)
    }

    /// The replacement is playing, with only its last report on the way, so a
    /// skip made then is the replacement's own.
    func testASeekMadeOnTheReplacementIsNotRepeated() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true)
        let model = player.model
        let answer = try XCTUnwrap(model.openedSource?.prepared)
        player.recorder.replanAnswer = { answer }
        player.recorder.afterReplanBridgeCommit = { [weak model] in
            model?.commitSeek(to: 20)
            // Making the seek again would clear this.
            model?.savedPausedPlace = 20
        }
        XCTAssertTrue(model.attemptProtocolV3Replan(
            position: 10, classification: "audio_track_changed", message: "test"))
        await settleRebuild(model)
        await model.seekReplanTask?.value

        XCTAssertNil(model.error)
        XCTAssertNil(model.pendingProtocolV3SeekReanchorPosition)
        XCTAssertEqual(model.savedPausedPlace, 20, "the seek isn't made twice")
        XCTAssertEqual(player.controller.engine.clock.currentTime, 20, accuracy: 0.5)
    }

    /// No answer came: Retry opens at the seek, not where the change was
    /// asked for.
    func testASeekMadeDuringAFailedReplanIsKeptForRetry() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true)
        let model = player.model
        player.recorder.replanAnswer = { [weak model] in
            model?.commitSeek(to: 20)
            throw RebuildFailed()
        }
        XCTAssertTrue(model.attemptProtocolV3Replan(
            position: 10, classification: "audio_track_changed", message: "test"))
        await settleRebuild(model)

        XCTAssertNotNil(model.error)
        XCTAssertEqual(model.currentTime, 20, accuracy: 0.01)
    }

    func testFailedResetHandBackOffersRetryAtTheReceiversPosition() async throws {
        let player = try await openPlayer(playing: false)
        let model = player.model
        model.offlinePlaybackContext = nil
        player.recorder.resetPlayback = try XCTUnwrap(model.openedSource?.prepared)
        player.controller.debugCommitAirPlayReceiver(at: 12)
        model.currentTime = 12
        player.controller.debugBeforeLoadCommit = { throw RebuildFailed() }
        defer { player.controller.debugBeforeLoadCommit = nil }
        hold.mediaServicesWereReset()
        let load = try XCTUnwrap(model.freshLoadTask)
        await load.value
        XCTAssertNotNil(model.error)
        XCTAssertEqual(model.currentTime, 12)
        XCTAssertTrue(hold.isHeld)
        model.debugFreshLoadInterceptor = { _, _ in true }
        player.recorder.freshResumePosition = nil
        model.retry()
        XCTAssertEqual(player.recorder.freshResumePosition, 12)
    }

    func testCommittedReceiverKeepsNextUpAtEndUntilSeekBack() async throws {
        let player = try await openPlayer()
        let model = player.model
        model.offlinePlaybackContext = nil
        player.controller.debugCommitAirPlayReceiver(at: 12)
        model.currentTime = model.duration
        model.hasReachedEndOfFile = true
        model.showNextUpScreen = true
        model.nextUpScreenVideoEnded = true
        let entries = player.recorder.entries
        await postReset()
        player.controller.debugAirPlayVideoSignal(.receiverFailed)
        player.controller.debugAirPlayVideoSignal(.externalLost)
        player.controller.airPlayRouteChanged(routeID: nil, canHandOff: false)
        player.controller.debugAirPlayVideoSignal(.externalLostDebounced)
        XCTAssertTrue(player.controller.isAirPlayHandOffEngaged)
        XCTAssertTrue(model.mediaServicesRebuildPending)
        XCTAssertTrue(model.hasReachedEndOfFile)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertTrue(model.nextUpScreenVideoEnded)
        XCTAssertEqual(player.recorder.entries, entries)
        XCTAssertNil(model.freshLoadTask)
        XCTAssertTrue(model.commitSeek(to: 8, source: "test"))
        XCTAssertFalse(player.controller.isAirPlayHandOffEngaged)
        XCTAssertEqual(player.recorder.freshResumePosition, 8)
        XCTAssertNil(model.seekReplanTask)
        XCTAssertNotNil(model.freshLoadTask)
        XCTAssertTrue(hold.isHeld)
        model.cleanup()
    }
    #endif

    func testMaterialRouteChangeWaitsForResetAtEndThenChecksTheNewRoute() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true, oldOutput: true)
        let model = player.model
        let epoch = model.activeVividLoadEpoch
        model.hasReachedEndOfFile = true
        hold.mediaServicesWereReset()
        model.replanForOutputRouteIfNeeded()
        XCTAssertTrue(model.resetRouteCheckPending)
        XCTAssertNil(model.protocolV3ReplanTask)
        XCTAssertEqual(model.activeVividLoadEpoch, epoch)
        XCTAssertTrue(model.commitSeek(to: 8))
        await settleRebuild(model)
        try await wait("the deferred route change is checked") {
            self.replanClassifications(player.recorder) == ["output_route_changed"]
        }
        XCTAssertEqual(rebuildPositions(player.recorder), [8])
        XCTAssertFalse(model.resetRouteCheckPending)
    }

    func testRouteNotificationDuringImmediateRebuildChecksOutputOnceItFinishes() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true, oldOutput: true)
        let model = player.model
        let gate = standInRebuild(for: model)
        await postReset()
        try await wait("the immediate rebuild is opening") { !gate.opened.isEmpty }
        XCTAssertFalse(model.mediaServicesRebuildPending)
        XCTAssertTrue(model.isLoading)
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil)
        try await wait("the route notification is queued") { model.resetRouteCheckPending }
        XCTAssertEqual(replanClassifications(player.recorder), [])
        // The stand-in has no engine to publish the end of loading.
        model.isLoading = false
        gate.isOpen = true
        await settleRebuild(model)
        XCTAssertEqual(replanClassifications(player.recorder), ["output_route_changed"])
        XCTAssertFalse(model.resetRouteCheckPending)
        XCTAssertFalse(model.resetRebuildInFlight)
    }

    #if os(tvOS)
    // MARK: Apple TV sleep

    func testOutputLostAsTheTVSleepsIsComparedOnlyOnceVividIsBack() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true)
        let model = player.model
        let epoch = model.activeVividLoadEpoch
        let connected = ApplePlaybackV3Capabilities.snapshot()
        var active = false
        model.isAppActive = { active }
        model.directStreamNetworkIsAvailable = { true }
        model.readOutputSnapshot = { Self.output(connected, sinkType: nil, contextId: "asleep") }

        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil)
        try await settle()
        XCTAssertTrue(model.outputRouteCheckPending)
        XCTAssertEqual(replanClassifications(player.recorder), [], "nothing is asked for on the way to sleep")
        XCTAssertFalse(model.isLoading)

        // Awake again, with the same TV.
        model.readOutputSnapshot = { connected }
        active = true
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await wait("the output is compared") { !model.outputRouteCheckPending }
        XCTAssertEqual(replanClassifications(player.recorder), [])
        XCTAssertEqual(model.activeVividLoadEpoch, epoch)
        XCTAssertNil(model.error)
        XCTAssertFalse(player.controller.shouldPlayWhenReady, "and nothing plays by itself")
    }

    func testAnotherOutputFoundOnReturnReplansOnce() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true, oldOutput: true)
        let model = player.model
        let connected = ApplePlaybackV3Capabilities.snapshot()
        var active = false
        model.isAppActive = { active }
        model.directStreamNetworkIsAvailable = { true }
        model.readOutputSnapshot = { Self.output(connected, sinkType: "HDMIOutput", contextId: "another") }

        for _ in 0..<2 {
            NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil)
        }
        try await settle()
        XCTAssertEqual(replanClassifications(player.recorder), [])

        active = true
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await wait("the new output is planned for") { !self.replanClassifications(player.recorder).isEmpty }
        await settleRebuild(model)
        try await settle()
        XCTAssertEqual(replanClassifications(player.recorder), ["output_route_changed"])
        XCTAssertEqual(try XCTUnwrap(player.recorder.replanPosition), 10, accuracy: 0.01)
    }

    func testHavingNoOutputIsNotANewOutput() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true)
        let model = player.model
        let connected = ApplePlaybackV3Capabilities.snapshot()
        model.isAppActive = { true }
        model.directStreamNetworkIsAvailable = { true }
        // The output can go before Vivid hears that it's leaving the screen.
        model.readOutputSnapshot = { Self.output(connected, sinkType: nil, contextId: "none") }
        model.replanForOutputRouteIfNeeded()
        XCTAssertNil(model.protocolV3ReplanTask)
        XCTAssertFalse(model.isLoading)
        XCTAssertTrue(model.outputRouteCheckPending, "still waiting for an output to compare")
        // After a media services reset, the replan still to come follows it.
        model.resetRouteCheckPending = true
        model.checkDeferredOutputRoute()
        XCTAssertTrue(model.resetRouteCheckPending)
        model.resetRouteCheckPending = false

        model.readOutputSnapshot = { Self.output(connected, sinkType: "AirPlay", contextId: "speaker") }
        model.checkDeferredOutputRoute(titleEnded: true)
        XCTAssertNil(model.protocolV3ReplanTask, "a title that has ended needs no new plan")
        model.replanForOutputRouteIfNeeded()
        XCTAssertNotNil(model.protocolV3ReplanTask, "a real output still replans")
        await settleRebuild(model)
        XCTAssertEqual(replanClassifications(player.recorder), ["output_route_changed"])
    }

    func testAnOutputFoundWithoutANetworkIsPlannedForOnceThereIsOne() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true, oldOutput: true)
        let model = player.model
        var active = false
        var online = false
        model.isAppActive = { active }
        model.directStreamNetworkIsAvailable = { online }
        useOutput("another", in: model)
        await postRouteChange()

        active = true
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await settle()
        XCTAssertEqual(replanClassifications(player.recorder), [], "a request now could only fail")
        XCTAssertFalse(model.isLoading, "the old stream plays on meanwhile")
        XCTAssertNil(model.error)
        XCTAssertTrue(model.outputRouteCheckPending)

        online = true
        try await wait("the output is planned for") { !self.replanClassifications(player.recorder).isEmpty }
        await settleRebuild(model)
        XCTAssertEqual(replanClassifications(player.recorder), ["output_route_changed"])
    }

    func testGoingBackToSleepWhileWaitingForANetworkAsksNothing() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true, oldOutput: true)
        let model = player.model
        var active = true
        var online = false
        model.isAppActive = { active }
        model.directStreamNetworkIsAvailable = { online }
        useOutput("another", in: model)
        await postRouteChange()
        XCTAssertEqual(replanClassifications(player.recorder), [])

        active = false
        online = true
        try await settle()
        XCTAssertEqual(replanClassifications(player.recorder), [], "asleep again before the network came back")
        XCTAssertTrue(model.outputRouteCheckPending)

        active = true
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await wait("the output is planned for") { !self.replanClassifications(player.recorder).isEmpty }
        await settleRebuild(model)
        XCTAssertEqual(replanClassifications(player.recorder), ["output_route_changed"])
    }

    func testClosingThePlayerWhileWaitingForANetworkAsksNothing() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true, oldOutput: true)
        let model = player.model
        var online = false
        model.isAppActive = { true }
        model.directStreamNetworkIsAvailable = { online }
        useOutput("another", in: model)
        await postRouteChange()

        model.cleanup()
        online = true
        try await settle()
        XCTAssertEqual(replanClassifications(player.recorder), [])
    }

    func testAnOutputThatArrivesDuringALoadIsComparedWhenItEnds() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true, oldOutput: true)
        let model = player.model
        model.isAppActive = { true }
        model.directStreamNetworkIsAvailable = { true }
        // Back on screen with no output yet.
        useOutput(nil, in: model)
        await postRouteChange()
        XCTAssertTrue(model.outputRouteCheckPending)

        // The TV answers while a load is busy, and again during a replan.
        useOutput("another", in: model)
        model.isLoading = true
        await postRouteChange()
        model.isLoading = false
        model.protocolV3ReplanTask = Task {}
        await postRouteChange()
        XCTAssertEqual(replanClassifications(player.recorder), [])
        model.protocolV3ReplanTask = nil

        // As every load, replan and reopen does when it ends.
        model.recoverPendingUnexpectedEnd()
        await settleRebuild(model)
        model.recoverPendingUnexpectedEnd()
        try await settle()
        XCTAssertEqual(replanClassifications(player.recorder), ["output_route_changed"], "once for that output")
        XCTAssertFalse(model.outputRouteCheckPending)
    }

    func testAReplanCutOffBySleepIsSentAgainUnchanged() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true)
        let model = player.model
        var active = true
        var online = true
        model.isAppActive = { active }
        model.directStreamNetworkIsAvailable = { online }
        let server = ReplanServer()
        try await install(server, in: model)
        server.answer = { [weak model] count in
            if count == 1 {
                active = false
                online = false
                throw HTTPError.network(underlying: URLError(.timedOut))
            }
            await model?.sessionBridge.removeResendSession()
            throw HTTPError.http(
                statusCode: 410, body: #"{"error":"playback_session_ended","message":"Playback ended."}"#)
        }
        XCTAssertTrue(model.attemptProtocolV3Replan(position: 10, classification: "audio_track_changed", message: "test"))
        try await wait("the first request goes out") { server.requests.count == 1 }
        try await settle()
        // Awake without a network, then asleep again as it comes back.
        active = true
        try await settle()
        active = false
        online = true
        try await settle()
        XCTAssertEqual(server.requests.count, 1, "nothing more is sent until Vivid is active and online")
        XCTAssertNil(model.error)

        active = true
        await settleRebuild(model)
        XCTAssertEqual(server.requests.count, 2)
        XCTAssertEqual(server.requests.first?.replanRequestId, server.requests.last?.replanRequestId)
        XCTAssertEqual(server.requests.first, server.requests.last, "Silo knows it as the same request")
        XCTAssertEqual(server.events, ["plan_invalidated"], "and hears of the replan once")
        XCTAssertTrue(player.recorder.entries.contains(.serverEndedSession("playback_session_ended")))
        XCTAssertFalse(player.recorder.entries.contains { if case .terminalError = $0 { true } else { false } },
                       "the timeout is never shown")
        XCTAssertEqual(model.currentTime, 10, accuracy: 0.01, "Retry resumes there")
    }

    func testClosingThePlayerWhileAReplanWaitsSendsNothingMore() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true)
        let model = player.model
        var active = true
        model.isAppActive = { active }
        model.directStreamNetworkIsAvailable = { true }
        let server = ReplanServer()
        try await install(server, in: model)
        server.answer = { _ in
            active = false
            throw HTTPError.network(underlying: URLError(.timedOut))
        }
        XCTAssertTrue(model.attemptProtocolV3Replan(position: 10, classification: "audio_track_changed", message: "test"))
        try await wait("the first request goes out") { server.requests.count == 1 }
        let replan = try XCTUnwrap(model.protocolV3ReplanTask)
        model.cleanup()
        // Before the clean-up's own last reports, which mustn't be sent.
        await model.sessionBridge.removeResendSession()
        await replan.value
        active = true
        try await settle()
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertNil(model.error)
    }

    func testATimeoutWithVividOnScreenIsSentOnlyOnce() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true)
        let model = player.model
        model.isAppActive = { true }
        model.directStreamNetworkIsAvailable = { true }
        let server = ReplanServer()
        try await install(server, in: model)
        server.answer = { [weak model] _ in
            await model?.sessionBridge.removeResendSession()
            throw HTTPError.network(underlying: URLError(.timedOut))
        }
        XCTAssertTrue(model.attemptProtocolV3Replan(position: 10, classification: "audio_track_changed", message: "test"))
        await settleRebuild(model)
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertNotNil(model.error)
    }

    /// Takes the replans and route events the player's bridge sends.
    @MainActor
    private final class ReplanServer {
        var requests: [PlaybackV3ReplanRequest] = []
        var events: [String] = []
        /// Given how many requests have arrived, this one included.
        var answer: (Int) async throws -> PlaybackV3DecisionResponse = { _ in throw HTTPError.invalidResponse }
    }

    /// Gives the player's bridge the session and plan the player has open.
    private func install(_ server: ReplanServer, in model: PlayerViewModel) async throws {
        let prepared = try XCTUnwrap(model.openedSource?.prepared)
        let plan = try XCTUnwrap(prepared.protocolV3)
        await model.sessionBridge.installResendSession(
            prepared.session,
            attempt: .init(
                playbackAttemptId: plan.playbackAttemptId, planAttemptId: plan.planAttemptId,
                planAttemptKey: plan.planAttemptKey, triedPlanKeys: [plan.planAttemptKey], attemptCount: 1,
                clientQualityId: "auto", qualityIsServerOwned: false, bandwidthCapKbps: nil,
                snapshot: ApplePlaybackV3Capabilities.snapshot(), serverFeatures: plan.serverFeatures,
                negotiatedAuthorizedMediaOrigins: false, plan: plan.plan
            ),
            server: (
                replan: { request in
                    server.requests.append(request)
                    return try await server.answer(server.requests.count)
                },
                event: { server.events.append($0) }
            )
        )
    }

    private func useOutput(_ name: String?, in model: PlayerViewModel) {
        let connected = ApplePlaybackV3Capabilities.snapshot()
        model.readOutputSnapshot = { Self.output(connected, sinkType: name, contextId: name ?? "none") }
    }

    private func postRouteChange() async {
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(100))
    }

    private static func output(
        _ snapshot: ApplePlaybackV3CapabilitySnapshot, sinkType: String?, contextId: String
    ) -> ApplePlaybackV3CapabilitySnapshot {
        let context = snapshot.context
        return ApplePlaybackV3CapabilitySnapshot(
            capabilities: snapshot.capabilities,
            context: PlaybackV3ClientContext(
                protocolVersion: context.protocolVersion, formFactor: context.formFactor,
                appVersion: context.appVersion, appBuild: context.appBuild, appChannel: context.appChannel,
                device: context.device,
                output: PlaybackV3OutputContext(
                    hdrDetails: context.output.hdrDetails, audioPassthrough: nil,
                    currentSink: sinkType, sinkType: sinkType, outputContextId: contextId
                ),
                deliveries: context.deliveries
            ),
            hdrAvailability: snapshot.hdrAvailability
        )
    }
    #endif

    private func supplyResetReanchor(_ player: Player) throws {
        let model = player.model
        let old = try XCTUnwrap(model.openedSource)
        let plan = PlaybackEndFixtures.plan(sessionId: siloSessionId, durationSeconds: 40, timelineOffset: 10)
        var session = old.prepared.session
        session.timelineOffsetSeconds = 10
        player.recorder.resetPlayback = PreparedPlayback(
            watchDetail: old.prepared.watchDetail, selectedVersion: old.prepared.selectedVersion, session: session,
            protocolV3: .init(playbackAttemptId: "apple:fixture-attempt", planAttemptId: "apple-plan:second",
                              planAttemptKey: plan.planAttemptKey,
                              outputContextId: ApplePlaybackV3Capabilities.snapshot().outputContextId,
                              serverFeatures: [PlaybackProtocolV3.planFeature, PlaybackProtocolV3.seekReanchorFeature],
                              plan: plan))
    }

    func testMissingSessionDuringResetReanchorRenewsAtTheLaterSeek() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: false, reanchors: true)
        let model = player.model
        let original = try XCTUnwrap(model.openedSource?.prepared)
        player.recorder.resetReplanError = .http(statusCode: 404, body: "Playback session not found")
        player.recorder.prepareFreshPlayback = { position in
            var session = original.session
            session.position = try XCTUnwrap(position)
            return PreparedPlayback(watchDetail: original.watchDetail, selectedVersion: original.selectedVersion,
                                    session: session)
        }
        hold.mediaServicesWereReset()
        XCTAssertTrue(model.resetRebuildSeek?.awaitingReplan == true)
        XCTAssertTrue(model.commitSeek(to: 5))
        await settleRebuild(model)
        await model.staleSessionRecoveryTask?.value
        await model.freshLoadTask?.value

        XCTAssertEqual(replanClassifications(player.recorder), ["seek_reanchor"])
        XCTAssertEqual(player.recorder.replanPosition, 10)
        XCTAssertEqual(player.recorder.freshResumePosition, 5)
        XCTAssertEqual(model.openedSource?.prepared.session.position, 5)
        XCTAssertNil(model.pendingProtocolV3SeekReanchorPosition)
        XCTAssertNil(model.error)
        try await assertStaysPaused(player.controller)
    }

    func testPrismTitleSupersedesResetRenewalWhileProgressSyncs() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: false, reanchors: true)
        let model = player.model
        model.hasStartedPlayback = true
        player.recorder.resetReplanError = .http(statusCode: 404, body: "Playback session not found")
        let sync = StartupGate()
        defer { sync.release() }
        player.recorder.syncRenewalProgress = { await sync.wait() }

        hold.mediaServicesWereReset()
        try await wait("the missing session's progress sync starts") { sync.isWaiting }
        let renewal = try XCTUnwrap(model.staleSessionRecoveryTask)
        model.prismLoad(contentId: "replacement", fileId: nil, position: 4)
        // Keep the real load transition but stop before contacting a server.
        model.freshLoadTask?.cancel()
        let generation = model.freshLoadGeneration
        model.debugFreshLoadInterceptor = { _, _ in
            XCTFail("The previous title tried to start another load")
            return true
        }
        XCTAssertTrue(renewal.isCancelled)
        sync.release()
        await renewal.value

        XCTAssertNil(model.staleSessionRecoveryTask)
        XCTAssertEqual(model.freshLoadGeneration, generation)
        XCTAssertEqual(model.lastLoadRequest?.contentId, "replacement")
        XCTAssertEqual(player.recorder.freshResumePosition, 4)
    }

    func testRenewalStopsWhenTheSessionChangesDuringProgressSync() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: false, reanchors: true)
        let model = player.model
        model.hasStartedPlayback = true
        let sync = StartupGate()
        defer { sync.release() }
        player.recorder.syncRenewalProgress = { await sync.wait() }
        model.debugFreshLoadInterceptor = { _, _ in
            XCTFail("The missing session no longer belongs to this load")
            return true
        }

        XCTAssertTrue(model.attemptStaleSessionRenewal(reason: "progress", observedPosition: 10))
        try await wait("progress sync starts") { sync.isWaiting }
        let renewal = try XCTUnwrap(model.staleSessionRecoveryTask)
        model.activePlaybackSessionId = "new-session"
        sync.release()
        await renewal.value

        XCTAssertNil(model.staleSessionRecoveryTask)
        XCTAssertEqual(model.activePlaybackSessionId, "new-session")
    }

    func testResetReanchorOpensAtTheLaterSeekInsideTheOldWindow() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true, hlsOffset: 12)
        let model = player.model
        try supplyResetReanchor(player)
        model.hasReachedEndOfFile = true
        await postReset()
        XCTAssertTrue(model.commitSeek(to: 4))
        // Before the replan task runs, the old stream still covers 15.
        model.commitSeek(to: 15)
        await settleRebuild(model)

        XCTAssertEqual(player.recorder.replanPosition, 4)
        XCTAssertEqual(replanClassifications(player.recorder), ["seek_reanchor"])
        XCTAssertEqual(player.controller.activeSpec?.vividStartPosition, 5)
        XCTAssertEqual(model.currentTime, 15, accuracy: 0.5)
        XCTAssertNil(model.pendingProtocolV3SeekReanchorPosition)
        XCTAssertNil(model.resetRebuildSeek)
        XCTAssertNil(model.error)
    }

    func testNextRouteKeepsTheSeekConsumedByAFailedResetReanchor() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: false, reanchors: true)
        let model = player.model
        try supplyResetReanchor(player)
        player.recorder.promoteResetCandidate = true
        var opens = 0
        player.controller.debugBeforeLoadCommit = { [weak model] in
            opens += 1
            if opens == 1 {
                XCTAssertNil(model?.pendingProtocolV3SeekReanchorPosition)
                throw RebuildFailed()
            }
        }
        defer { player.controller.debugBeforeLoadCommit = nil }
        hold.mediaServicesWereReset()
        XCTAssertTrue(model.commitSeek(to: 15))
        await settleRebuild(model)

        XCTAssertEqual(opens, 2)
        XCTAssertEqual(replanClassifications(player.recorder).count, 2)
        XCTAssertEqual(player.recorder.replanPosition, 15)
        XCTAssertEqual(player.controller.activeSpec?.vividStartPosition, 5)
        XCTAssertNil(model.pendingProtocolV3SeekReanchorPosition)
        XCTAssertNil(model.resetRebuildSeek)
        XCTAssertNil(model.error)
    }

    func testResetReanchorAsksAgainForASeekOutsideTheReplacementWindow() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: false, reanchors: true)
        let model = player.model
        try supplyResetReanchor(player)
        hold.mediaServicesWereReset()
        model.commitSeek(to: 5)
        let first = try XCTUnwrap(model.protocolV3ReplanTask)
        await first.value
        await model.seekReplanTask?.value
        await settleRebuild(model)
        XCTAssertEqual(replanClassifications(player.recorder), ["seek_reanchor", "seek_reanchor"])
        XCTAssertEqual(player.recorder.replanPosition, 5)
        XCTAssertNil(model.resetRebuildSeek)
    }

    func testSupersededBridgeCommitCannotReleaseTheNewLoadsFirstFrame() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: false, reanchors: true)
        let model = player.model
        try supplyResetReanchor(player)
        let next = try XCTUnwrap(player.controller.activeSpec)
        var successor: VividPlaybackController.LoadEpoch?
        player.recorder.afterReplanBridgeCommit = { [weak model] in
            guard let model else { return }
            model.showRecoveryLoading()
            successor = model.vividPlaybackController.beginLoad(next, shouldPlayWhenReady: false)
            model.activeVividLoadEpoch = successor
            model.committedProtocolV3LoadEpoch = nil
            model.pendingProtocolV3FirstFrameEpoch = successor
            model.protocolV3ReplanTask = nil
        }
        defer { player.recorder.afterReplanBridgeCommit = nil }
        hold.mediaServicesWereReset()
        let task = try XCTUnwrap(model.protocolV3ReplanTask)
        await task.value
        XCTAssertNotNil(successor)
        XCTAssertEqual(model.activeVividLoadEpoch, successor)
        XCTAssertNil(model.committedProtocolV3LoadEpoch)
        XCTAssertEqual(model.pendingProtocolV3FirstFrameEpoch, successor)
        XCTAssertNil(model.error)
    }

    func testSuccessfulReanchorBecomesTheSourceForTheNextReset() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: false, reanchors: true)
        let model = player.model
        let old = try XCTUnwrap(model.openedSource)
        try supplyResetReanchor(player)
        await postReset()
        await settleRebuild(model)
        player.recorder.resetPlayback = nil
        let replacement = try XCTUnwrap(model.committedProtocolV3LoadEpoch)
        XCTAssertNotEqual(replacement, old.epoch)
        XCTAssertEqual(model.openedSource?.epoch, replacement)
        XCTAssertEqual(model.currentTime, 10, accuracy: 0.5)
        await postReset()
        await settleRebuild(model)
        XCTAssertEqual(replanClassifications(player.recorder), ["seek_reanchor"])
        XCTAssertEqual(rebuildPositions(player.recorder), [10])
        XCTAssertNotEqual(model.committedProtocolV3LoadEpoch, replacement)
        XCTAssertEqual(model.openedSource?.prepared.protocolV3?.planAttemptId, "apple-plan:second")
        XCTAssertNil(model.error)
        try await assertStaysPaused(player.controller)
    }

    func testSeekBeforeHLSOriginAfterResetRequestsANewPlanAtTheTarget() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true, hlsOffset: 600)
        let model = player.model
        XCTAssertTrue(player.controller.activeSpec?.options.nativeRemoteHLS == true)
        XCTAssertEqual(player.controller.activeSpec?.timeline.timelineOffsetSeconds, 600)
        model.duration = 630
        model.currentTime = 630
        model.hasReachedEndOfFile = true
        await postReset()
        XCTAssertTrue(model.commitSeek(to: 30))
        await settleRebuild(model)
        XCTAssertEqual(replanClassifications(player.recorder), ["seek_reanchor"])
        XCTAssertEqual(player.recorder.replanPosition, 30)
        XCTAssertEqual(rebuildPositions(player.recorder), [])
        XCTAssertNil(model.seekReplanTask)
        XCTAssertTrue(hold.isHeld)
    }

    func testSeekBeforeHLSOriginWithoutReanchorReloadsAtTheTarget() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: false, hlsOffset: 600)
        let model = player.model
        model.duration = 630
        model.currentTime = 630
        model.hasReachedEndOfFile = true
        await postReset()
        XCTAssertTrue(model.commitSeek(to: 30))
        defer { model.freshLoadTask?.cancel() }
        XCTAssertNotNil(model.freshLoadTask)
        XCTAssertEqual(player.recorder.freshResumePosition, 30)
        XCTAssertEqual(replanClassifications(player.recorder), [])
        XCTAssertEqual(rebuildPositions(player.recorder), [])
        XCTAssertNil(model.seekReplanTask)
        XCTAssertTrue(hold.isHeld)
    }

    func testSeekBackIntoProgressiveRemuxRequestsOnlyOneReanchor() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: false, reanchors: true)
        let model = player.model
        model.hasReachedEndOfFile = true
        await postReset()
        XCTAssertTrue(model.commitSeek(to: 7, source: "test"))
        XCTAssertNil(model.seekReplanTask)
        XCTAssertNil(model.seekOriginTime)
        XCTAssertNil(model.seekTargetTime)
        XCTAssertNil(model.seekFilterTimeoutTask)
        if PlaybackSessionRecorder.isEnabled {
            XCTAssertEqual(PlaybackSessionRecorder.shared.latest()?.totals.mediaServicesRebuilds?["reanchor_requested"], 1)
        }
        await settleRebuild(model)
        XCTAssertNil(model.pendingProtocolV3SeekReanchorPosition)
        XCTAssertEqual(replanClassifications(player.recorder), ["seek_reanchor"])
        // This bridge refuses the replan. A request isn't a commit.
        if PlaybackSessionRecorder.isEnabled {
            // A refusal ends the record and saves it on a background queue.
            try await wait("the refused request is saved") {
                PlaybackSessionRecorder.shared.latest()?.totals.mediaServicesRebuilds?["reanchor_requested"] == 1
            }
            XCTAssertNil(PlaybackSessionRecorder.shared.latest()?.totals.mediaServicesRebuilds?["reanchored"])
        }
    }

    func testAnEarlyEndOfTheReplacementIsRecovered() async throws {
        let player = try await openPlayer()
        let model = player.model
        let spec = try XCTUnwrap(player.controller.activeSpec)
        model.debugMediaServicesRebuildLoader = { [weak model] _ in
            guard let model else { return }
            let epoch = model.vividPlaybackController.beginLoad(spec, shouldPlayWhenReady: false)
            model.activeVividLoadEpoch = epoch
            model.handleVividEvent(.init(epoch: epoch, event: .ended))
            XCTAssertEqual(model.pendingUnexpectedEndEpoch, epoch)
        }
        await postReset()
        await settleRebuild(model)
        XCTAssertNil(model.pendingUnexpectedEndEpoch)
        XCTAssertEqual(terminalErrors(player.recorder), [PlayerViewModel.prematureSourceEndMessage])
    }

    func testLateOutcomeCannotWriteToAnotherTitlesReport() async throws {
        try XCTSkipUnless(PlaybackSessionRecorder.isEnabled)
        let player = try await openPlayer()
        let gate = standInRebuild(for: player.model)
        await postReset()
        try await wait("the rebuild opens") { !gate.opened.isEmpty }
        let recorder = PlaybackSessionRecorder.shared
        recorder.begin(matchContentEnabled: false)
        gate.isOpen = true
        await settleRebuild(player.model)
        XCTAssertNil(recorder.latest()?.totals.mediaServicesRebuilds)
    }

    func testNextUpReplacesARebuild() async throws {
        try await replaceRebuild { model, entry in
            model.nextUpEpisode = PlayerNextUpEpisode(queued: entry)
            model.playNextEpisodeNow()
        }
    }

    func testQueueSelectionReplacesARebuild() async throws {
        try await replaceRebuild { model, entry in
            model.playbackQueue = PlaybackQueue { .init(server: "s", profile: "p", account: nil) }
            model.attachPlaybackQueue(to: "reset-fixture", offline: false)
            model.playbackQueue.add(entry, next: false)
            // The engine has reported paused, but the load hasn't returned.
            model.handleVividEvent(.init(epoch: try XCTUnwrap(model.activeVividLoadEpoch), event: .phase(.paused)))
            XCTAssertTrue(model.canPlayQueuedItem)
            model.playQueuedItem(entry)
        }
    }

    func testPrismTitleReplacesARebuild() async throws {
        try await replaceRebuild { model, entry in
            model.prismLoad(contentId: entry.contentId, fileId: nil, position: 4)
        }
    }

    private func replaceRebuild(_ replace: (PlayerViewModel, PlaybackQueueEntry) throws -> Void) async throws {
        let player = try await openPlayer()
        let model = player.model
        model.offlinePlaybackContext = nil
        let gate = standInRebuild(for: model)
        await postReset()
        try await wait("the rebuild opens") { !gate.opened.isEmpty }
        let task = try XCTUnwrap(model.protocolV3ReplanTask)
        let entry = PlaybackQueueEntry(contentId: "replacement", title: "Replacement")
        try replace(model, entry)
        XCTAssertTrue(task.isCancelled)
        XCTAssertEqual(model.lastLoadRequest?.contentId, entry.contentId)
        XCTAssertNil(model.activeVividLoadEpoch)
        // Keep the real cancellation and request, stop before any server work.
        model.freshLoadTask?.cancel()
        model.currentTime = 4
        gate.isOpen = true
        await task.value
        XCTAssertEqual(model.currentTime, 4)
        XCTAssertTrue(terminalErrors(player.recorder).isEmpty)
        XCTAssertEqual(model.lastLoadRequest?.contentId, entry.contentId)
    }

    func testClosingWhileTheNewEngineOpensKeepsFinalProgress() async throws {
        let player = try await openPlayer()
        let model = player.model
        try await seek(model, to: 12)
        let epoch = model.activeVividLoadEpoch
        let gate = StartupGate()
        player.controller.debugBeforeEngineLoad = { await gate.wait() }
        defer {
            player.controller.debugBeforeEngineLoad = nil
            gate.release()
        }
        await postReset()
        let task = try XCTUnwrap(model.protocolV3ReplanTask)
        try await wait("the rebuild reaches the startup barrier") {
            gate.isWaiting || model.protocolV3ReplanTask == nil
        }
        XCTAssertTrue(gate.isWaiting)
        XCTAssertNotNil(model.activeVividLoadEpoch)
        XCTAssertNotNil(model.protocolV3ReplanTask, "the rebuild is still running")
        XCTAssertNotEqual(model.activeVividLoadEpoch, epoch)
        XCTAssertNil(model.establishedVividLoadEpoch)
        let position = try XCTUnwrap(rebuildPositions(player.recorder).first)
        model.cleanup()
        gate.release()
        await task.value
        await model.waitForCleanupCompletion()
        XCTAssertTrue(task.isCancelled)
        XCTAssertTrue(player.recorder.entries.contains(.offlineProgress(position: position, completed: false)))
        XCTAssertTrue(terminalErrors(player.recorder).isEmpty)
    }

    // MARK: Loads in flight

    func testAResetWhileALoadIsOpeningWaitsForItAndThenRebuildsItsDeadEngine() async throws {
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        let recorder = try XCTUnwrap(model.testRecorder)
        let file = try makeFile()
        // As a fresh load does for as long as its task runs.
        model.freshLoadOwnsFailureHandling = true
        controller.debugBeforeLoadCommit = { [weak model] in
            let model = try XCTUnwrap(model)
            XCTAssertNotNil(model.activeVividLoadEpoch)
            XCTAssertNil(model.establishedVividLoadEpoch, "the load is still opening")
            VividPlaybackHold.shared.mediaServicesWereReset()
            XCTAssertTrue(model.mediaServicesRebuildPending)
            XCTAssertNil(model.protocolV3ReplanTask, "the load in flight isn't fought")
        }
        defer { controller.debugBeforeLoadCommit = nil }
        try await open(file, in: model)
        controller.debugBeforeLoadCommit = nil
        XCTAssertTrue(hold.isHeld)
        try await settle()
        try await assertStaysPaused(controller, "the hold keeps what the load opened paused")
        XCTAssertEqual(rebuildPositions(recorder), [])
        XCTAssertTrue(controller.activeLoadPredatesMediaServicesReset, "its engine began before the reset")

        // The fresh load's task ends.
        model.freshLoadOwnsFailureHandling = false
        model.recoverPendingUnexpectedEnd()
        XCTAssertNotNil(model.protocolV3ReplanTask)
        await settleRebuild(model)

        XCTAssertEqual(rebuildPositions(recorder).count, 1)
        XCTAssertFalse(controller.activeLoadPredatesMediaServicesReset)
        XCTAssertFalse(model.mediaServicesRebuildPending)
        try await settle()
        try await assertStaysPaused(controller)
        XCTAssertTrue(hold.isHeld)
    }

    func testResetDuringAudioActivationRetryPrecedesTheNewCore() async throws {
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        let file = try makeFile()
        model.freshLoadOwnsFailureHandling = true
        var attempts = 0
        controller.engine.debugBeforeAudioActivation = {
            attempts += 1
            if attempts == 1 { throw RebuildFailed() }
            VividPlaybackHold.shared.mediaServicesWereReset()
        }
        defer { controller.engine.debugBeforeAudioActivation = nil }
        try await open(file, in: model)
        XCTAssertEqual(attempts, 2)
        XCTAssertTrue(model.mediaServicesRebuildPending)
        XCTAssertNil(controller.invalidatedEngineEpoch)
        XCTAssertFalse(controller.activeLoadPredatesMediaServicesReset)
        model.freshLoadOwnsFailureHandling = false
        model.recoverPendingUnexpectedEnd()
        XCTAssertFalse(model.mediaServicesRebuildPending)
        XCTAssertNil(model.protocolV3ReplanTask)
        try await assertStaysPaused(controller)
    }

    func testALoadWhoseEngineStartsAfterTheResetNeedsNoRebuild() async throws {
        let player = try await openPlayer()
        let model = player.model
        let controller = player.controller
        // A fresh load (the next title, a renewal) is preparing its session.
        model.freshLoadOwnsFailureHandling = true

        await postReset()

        XCTAssertTrue(hold.isHeld)
        XCTAssertTrue(model.mediaServicesRebuildPending)
        XCTAssertNil(model.protocolV3ReplanTask)
        try await wait("the hold pauses what was playing") { controller.engine.state == .paused }

        // That load opens its source, on an engine built after the reset.
        try await open(player.file, in: model)
        XCTAssertFalse(controller.activeLoadPredatesMediaServicesReset)
        model.freshLoadOwnsFailureHandling = false
        model.recoverPendingUnexpectedEnd()

        XCTAssertNil(model.protocolV3ReplanTask)
        XCTAssertFalse(model.mediaServicesRebuildPending, "answered: not needed")
        XCTAssertEqual(rebuildPositions(player.recorder), [])
        try await settle()
        try await assertStaysPaused(controller, "an automatic load opens paused under the hold")
    }

    func testResetKillingOrdinaryStartupRetriesAtTheRequestedPosition() async throws {
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        model.freshLoadOwnsFailureHandling = true
        var epochs: [VividPlaybackController.LoadEpoch] = []
        controller.debugBeforeLoadCommit = { [weak model] in
            let model = try XCTUnwrap(model)
            epochs.append(try XCTUnwrap(model.activeVividLoadEpoch))
            if epochs.count == 1 {
                VividPlaybackHold.shared.mediaServicesWereReset()
                model.currentTime = 0
                throw RebuildFailed()
            }
        }
        defer { controller.debugBeforeLoadCommit = nil }
        try await open(makeFile(), in: model, origin: .viewer(hold.viewerStamp()), position: 9)
        model.freshLoadOwnsFailureHandling = false
        model.recoverPendingUnexpectedEnd()
        XCTAssertEqual(epochs.count, 2)
        XCTAssertNotEqual(epochs.first, epochs.last)
        XCTAssertEqual(model.openedSource?.epoch, epochs.last)
        XCTAssertEqual(model.establishedVividLoadEpoch, epochs.last)
        XCTAssertEqual(controller.activeSpec?.vividStartPosition, 9)
        XCTAssertFalse(model.mediaServicesRebuildPending)
        XCTAssertNil(model.protocolV3ReplanTask)
        XCTAssertTrue(hold.isHeld)
        try await assertStaysPaused(controller)
    }

    func testPlayAfterResetDuringStartupSurvivesTheRetry() async throws {
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        model.freshLoadOwnsFailureHandling = true
        var attempts = 0
        controller.debugBeforeLoadCommit = { [weak controller] in
            attempts += 1
            if attempts == 1 {
                VividPlaybackHold.shared.mediaServicesWereReset()
                XCTAssertTrue(VividPlaybackHold.shared.isHeld)
                try XCTUnwrap(controller).play()
                throw RebuildFailed()
            }
        }
        defer { controller.debugBeforeLoadCommit = nil }
        try await open(makeFile(), in: model, origin: .viewer(hold.viewerStamp()))
        model.freshLoadOwnsFailureHandling = false
        model.recoverPendingUnexpectedEnd()

        XCTAssertEqual(attempts, 2)
        XCTAssertFalse(hold.isHeld)
        XCTAssertFalse(model.mediaServicesRebuildPending)
        try await wait("the retry honours the viewer's Play") { controller.engine.state == .playing }
    }

    func testPlayThenPauseDuringRebuildStartupLeavesReplacementPaused() async throws {
        let player = try await openPlayer(playing: false)
        player.controller.debugBeforeLoadCommit = { [weak controller = player.controller] in
            let controller = try XCTUnwrap(controller)
            controller.play()
            XCTAssertTrue(controller.shouldPlayWhenReady)
            controller.pause()
        }
        defer { player.controller.debugBeforeLoadCommit = nil }
        await postReset()
        await settleRebuild(player.model)
        XCTAssertFalse(hold.isHeld)
        XCTAssertFalse(player.controller.shouldPlayWhenReady)
        XCTAssertTrue(player.controller.hasCommittedActiveLoad)
        try await assertStaysPaused(player.controller)
    }

    func testResetDuringDirectStreamReadinessWaitRebuildsOnce() async throws {
        let player = try await openPlayer(playing: false)
        let model = player.model
        let source = try XCTUnwrap(model.openedSource)
        model.offlinePlaybackContext = nil
        model.directStreamServerAddress = { nil }
        model.directStreamNetworkIsAvailable = { true }
        model.openedSource = .init(
            epoch: source.epoch, prepared: source.prepared,
            streamRequest: .init(url: try XCTUnwrap(URL(string: "https://media.example.test/file")),
                                 headers: [:], serverUrl: "https://media.example.test"))
        let waiting = StartupGate()
        player.recorder.beforeRecoveryReadinessCheck = { await waiting.wait() }
        defer {
            player.recorder.beforeRecoveryReadinessCheck = nil
            waiting.release()
        }
        model.debugDirectStreamReopenLoader = { [weak model] position in
            let model = try XCTUnwrap(model)
            let generation = model.streamLoadGeneration
            // Open a real local engine instead of making the network request.
            try await model.loadVivid(prepared: source.prepared, streamRequest: source.streamRequest,
                                      expectedStreamLoadGeneration: generation,
                                      resumeSourcePosition: position, shouldPlayWhenReady: true)
            try await model.waitForRecoveredPlayback(generation: generation, afterConnectionDrop: true)
        }
        XCTAssertTrue(model.beginDirectStreamReopen(.prematureEnd))
        try await wait("the reopened engine is waiting for playback to advance") { waiting.isWaiting }
        let reopened = try XCTUnwrap(model.activeVividLoadEpoch)
        XCTAssertNotNil(model.protocolV3ReplanTask)
        hold.mediaServicesWereReset()
        XCTAssertTrue(model.mediaServicesRebuildPending)
        XCTAssertEqual(model.activeVividLoadEpoch, reopened)
        player.recorder.beforeRecoveryReadinessCheck = nil
        waiting.release()
        await settleRebuild(model)
        XCTAssertNotEqual(model.activeVividLoadEpoch, reopened)
        XCTAssertEqual(rebuildPositions(player.recorder).count, 1)
        XCTAssertFalse(model.mediaServicesRebuildPending)
        XCTAssertNil(model.error)
        try await assertStaysPaused(player.controller)
    }

    func testAReplanInFlightIsLeftToFinishFirst() async throws {
        let player = try await openPlayer()
        let model = player.model
        let gate = standInRebuild(for: model, open: true)
        let inFlight = Task { @MainActor in _ = try? await Task.sleep(for: .seconds(60)) }
        model.protocolV3ReplanTask = inFlight

        await postReset()
        XCTAssertTrue(model.mediaServicesRebuildPending)
        XCTAssertEqual(gate.opened, [])

        // The replan or reopen ends, leaving the load it found.
        inFlight.cancel()
        model.protocolV3ReplanTask = nil
        model.recoverPendingUnexpectedEnd()
        await settleRebuild(model)
        XCTAssertEqual(gate.opened.count, 1)
    }

    // MARK: Races with the rebuild

    func testASecondResetDuringARebuildRebuildsAgainOnce() async throws {
        let player = try await openPlayer()
        let model = player.model
        let gate = standInRebuild(for: model)

        await postReset()
        try await wait("the first rebuild opens") { gate.opened.count == 1 }

        await postReset()
        XCTAssertTrue(model.mediaServicesRebuildPending, "the second waits for the first")
        XCTAssertEqual(gate.opened.count, 1)

        gate.isOpen = true
        await settleRebuild(model)
        XCTAssertEqual(gate.opened.count, 2, "the engine the first built is dead too")
        let first = try XCTUnwrap(gate.opened.first)
        let second = try XCTUnwrap(gate.opened.dropFirst().first, "the second rebuild opens")
        XCTAssertEqual(first, second, accuracy: 0.001)
        XCTAssertFalse(model.mediaServicesRebuildPending)

        // Nothing loops without a new reset.
        model.recoverPendingUnexpectedEnd()
        await settleRebuild(model)
        XCTAssertEqual(gate.opened.count, 2)
        XCTAssertNil(model.error)
        XCTAssertTrue(hold.isHeld)
    }

    func testResetKillingReplacementStartupOpensAnotherEngineAtTheSamePosition() async throws {
        let player = try await openPlayer(playing: false)
        let model = player.model
        try await seek(model, to: 12)
        let oldEpoch = model.activeVividLoadEpoch
        var epochs: [VividPlaybackController.LoadEpoch] = []
        player.controller.debugBeforeLoadCommit = { [weak model] in
            let model = try XCTUnwrap(model)
            let epoch = try XCTUnwrap(model.activeVividLoadEpoch)
            XCTAssertEqual(model.vividPlaybackController.activeLoadEpoch, epoch)
            XCTAssertNotEqual(epoch, oldEpoch)
            epochs.append(epoch)
            if epochs.count == 1 {
                VividPlaybackHold.shared.mediaServicesWereReset()
                model.currentTime = 0
                throw RebuildFailed()
            }
        }
        defer { player.controller.debugBeforeLoadCommit = nil }
        await postReset()
        await settleRebuild(model)
        XCTAssertEqual(epochs.count, 2)
        XCTAssertNotEqual(epochs.first, epochs.last)
        XCTAssertEqual(model.openedSource?.epoch, epochs.last)
        XCTAssertEqual(model.establishedVividLoadEpoch, epochs.last)
        XCTAssertEqual(player.controller.activeSpec?.vividStartPosition ?? 0, 12, accuracy: 0.5)
        XCTAssertEqual(player.controller.engine.clock.currentTime, 12, accuracy: 1)
        XCTAssertFalse(model.mediaServicesRebuildPending)
        XCTAssertNil(model.error)
        XCTAssertTrue(terminalErrors(player.recorder).isEmpty)
        try await assertStaysPaused(player.controller)
    }

    func testFailedEngineStartupRetiresOpenedSourceWithoutAnotherReset() async throws {
        let player = try await openPlayer(playing: false)
        player.controller.debugBeforeLoadCommit = { throw RebuildFailed() }
        defer { player.controller.debugBeforeLoadCommit = nil }
        await postReset()
        await settleRebuild(player.model)
        XCTAssertNotNil(player.model.error)
        XCTAssertNil(player.model.activeVividLoadEpoch)
        XCTAssertNil(player.model.openedSource)
        XCTAssertEqual(rebuildPositions(player.recorder).count, 1)
    }

    func testANewerLoadCancelsTheRebuildAndOwnsTheOutcome() async throws {
        let player = try await openPlayer()
        let model = player.model
        let gate = standInRebuild(for: model)

        await postReset()
        try await wait("the rebuild opens") { gate.opened.count == 1 }
        let position = model.currentTime
        let rebuild = try XCTUnwrap(model.protocolV3ReplanTask)

        // What a new load does to the stream generation before it starts.
        model.streamLoadGeneration &+= 1
        gate.isOpen = true
        await rebuild.value

        XCTAssertNil(model.error)
        XCTAssertEqual(terminalErrors(player.recorder), [])
        XCTAssertEqual(gate.opened.count, 1)
        XCTAssertEqual(model.currentTime, position, "the position is the newer load's to keep or move")
        XCTAssertFalse(model.mediaServicesRebuildPending)
        // The newer load owns the handle; this test has none to clear it.
        model.protocolV3ReplanTask = nil
        if PlaybackSessionRecorder.isEnabled {
            XCTAssertEqual(PlaybackSessionRecorder.shared.latest()?.totals.mediaServicesRebuilds?["cancelled"], 1)
        }
    }

    func testAFailedRebuildEndsAtRetryWithThePositionKept() async throws {
        let player = try await openPlayer()
        let model = player.model
        try await seek(model, to: 12)
        model.lastLoadRequest?.startFromBeginning = true
        var openedAt: [Double] = []
        let message = "Audio output isn't available right now. Try again in a moment."
        model.debugMediaServicesRebuildLoader = { [weak model] position in
            openedAt.append(position)
            // What a load that tore the old engine down and then failed
            // could leave on the clock.
            model?.currentTime = 0
            throw PlaybackErrorInfo(kind: .audioSessionUnavailable, message: message)
        }

        await postReset()
        await settleRebuild(model)

        let position = try XCTUnwrap(openedAt.first)
        XCTAssertGreaterThanOrEqual(position, 12 - 0.01)
        XCTAssertEqual(model.error, message, "the ordinary failure path: Retry")
        XCTAssertEqual(terminalErrors(player.recorder), [message])
        XCTAssertEqual(model.currentTime, position, "Retry resumes where playback was")
        XCTAssertTrue(player.recorder.entries.contains(.offlineProgress(position: position, completed: false)),
                      "and the resume point saved on the way out is that position")
        XCTAssertNil(model.protocolV3ReplanTask)
        XCTAssertFalse(model.mediaServicesRebuildPending)
        XCTAssertTrue(hold.isHeld)

        // Retry is the viewer's own start, and resumes in place.
        var retried: [(request: PlayerViewModel.LoadRequest, origin: PlaybackStartOrigin)] = []
        model.debugFreshLoadInterceptor = { request, origin in
            retried.append((request, origin))
            return true
        }
        model.retry()
        XCTAssertEqual(model.lastLoadRequest?.startFromBeginning, false)
        XCTAssertEqual(player.recorder.freshResumePosition, position)
        XCTAssertEqual(retried.count, 1)
        XCTAssertEqual(retried.first?.request.startFromBeginning, false)
        XCTAssertEqual(retried.first?.origin, .viewer(hold.viewerStamp()))
        XCTAssertEqual(model.currentTime, position)
        let beforeClose = player.recorder.entries.count
        model.cleanup()
        await model.waitForCleanupCompletion()
        XCTAssertTrue(player.recorder.entries.dropFirst(beforeClose).contains(
            .offlineProgress(position: position, completed: false)))
    }

    func testCancelledOpenWithoutAReplacementKeepsRetryAndFinalProgress() async throws {
        let player = try await openPlayer()
        let model = player.model
        try await seek(model, to: 12)
        model.lastLoadRequest?.startFromBeginning = true
        model.debugMediaServicesRebuildLoader = { [weak model] _ in
            model?.currentTime = 0
            throw CancellationError()
        }
        await postReset()
        await settleRebuild(model)
        let position = try XCTUnwrap(rebuildPositions(player.recorder).first)
        XCTAssertGreaterThanOrEqual(position, 12 - 0.01)
        XCTAssertNotNil(model.error)
        XCTAssertEqual(model.lastLoadRequest?.startFromBeginning, false)
        model.debugFreshLoadInterceptor = { request, _ in
            XCTAssertFalse(request.startFromBeginning)
            return true
        }
        model.retry()
        XCTAssertEqual(player.recorder.freshResumePosition, position)
        let beforeClose = player.recorder.entries.count
        model.cleanup()
        await model.waitForCleanupCompletion()
        XCTAssertTrue(player.recorder.entries.dropFirst(beforeClose).contains(
            .offlineProgress(position: position, completed: false)))
    }

    func testAFailureFromTheDeadEngineDuringTheRebuildIsTheRebuildsToAnswer() async throws {
        let player = try await openPlayer()
        let model = player.model
        let gate = standInRebuild(for: model)

        await postReset()
        try await wait("the rebuild opens") { gate.opened.count == 1 }

        // The dead engine reports a failure and an early end meanwhile.
        model.handleVividFailure(PlaybackErrorInfo(kind: .softwarePipelineFailed, message: "The audio output stopped."))
        model.handlePlaybackError("The transport could not be restored.")
        let epoch = try XCTUnwrap(model.activeVividLoadEpoch)
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
        XCTAssertNil(model.error)
        XCTAssertEqual(terminalErrors(player.recorder), [])
        XCTAssertEqual(gate.opened.count, 1, "no second recovery starts beside the rebuild")

        gate.isOpen = true
        await settleRebuild(model)
        XCTAssertNil(model.error)
        XCTAssertEqual(terminalErrors(player.recorder), [])
        XCTAssertFalse(model.hasReachedEndOfFile)
        XCTAssertFalse(player.controller.shouldPlayWhenReady, "and nothing plays")
    }

    // MARK: Seeks during a rebuild

    /// The dead engine's clock can still report where it was after the
    /// rebuild has taken a seek. That sample doesn't move the player off the
    /// seek's target, so the new engine opens at the target.
    func testALateSampleFromTheDeadEngineDoesNotMoveTheSeekARebuildTook() async throws {
        let player = try await openPlayer(playing: false)
        let model = player.model
        try await seek(model, to: 24)
        let gate = standInRebuild(for: model, open: true)
        let epoch = try XCTUnwrap(model.activeVividLoadEpoch)
        // Put off (the title is at its end), so the seek starts the rebuild.
        model.hasReachedEndOfFile = true
        await postReset()
        XCTAssertTrue(model.mediaServicesRebuildPending)

        XCTAssertTrue(model.commitSeek(to: 12, source: "test"))
        XCTAssertEqual(model.resetRebuildSeek?.target, 12)
        // Before the rebuild's task has run: the old engine's sample.
        model.handleVividEvent(.init(epoch: epoch, event: .playerTime(24)))
        XCTAssertEqual(model.currentTime, 12, "the dead engine's clock doesn't move the player")
        await settleRebuild(model)

        XCTAssertEqual(gate.opened, [12], "the new engine opens at the seek's target")
        XCTAssertNil(model.resetRebuildSeek, "the rebuild gives the seek up when it ends")
    }

    /// A seek outside the stream, made while the rebuild runs, is queued as
    /// a reanchor behind it. A later seek the stream can reach takes its
    /// place, instead of being overtaken by it once the new engine is open.
    func testALaterSeekReplacesAReanchorQueuedBehindTheRebuild() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true, hlsOffset: 600)
        let model = player.model
        model.duration = 630
        model.currentTime = 610
        let gate = standInRebuild(for: model)
        await postReset()
        try await wait("the rebuild opens") { gate.opened.count == 1 }

        // Before the stream's origin: needs a new plan, and the rebuild is
        // busy, so it waits its turn.
        model.commitSeek(to: 30, source: "test")
        try await wait("the seek is queued behind the rebuild") {
            model.pendingProtocolV3SeekReanchorPosition == 30
        }
        // Then one inside the stream.
        model.commitSeek(to: 615, source: "test")
        XCTAssertEqual(model.pendingProtocolV3SeekReanchorPosition, 615, "the latest seek takes the queued one's place")

        gate.isOpen = true
        await settleRebuild(model)
        XCTAssertNil(model.pendingProtocolV3SeekReanchorPosition)
        XCTAssertEqual(replanClassifications(player.recorder), [], "no plan is asked for at the earlier target")
        XCTAssertEqual(model.currentTime, 615)
    }

    /// The rebuild queued a seek outside the stream as a reanchor, and its
    /// load then failed after disposing the engine, which clears that queue.
    /// Retry and the saved position still get the seek's target.
    func testAFailedRebuildKeepsTheSeekItQueuedForRetry() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true, hlsOffset: 600)
        let model = player.model
        model.duration = 630
        model.currentTime = 610
        let message = "The selected subtitle is missing from this file."
        var openedAt: [Double] = []
        model.debugMediaServicesRebuildLoader = { [weak model] position in
            openedAt.append(position)
            // As a load does that finds its selected subtitle missing: the
            // engine is disposed, which clears the queued reanchor, and then
            // the load fails.
            XCTAssertEqual(model?.pendingProtocolV3SeekReanchorPosition, 30, "the seek was queued as a reanchor")
            _ = model?.disposeVividPlayback()
            XCTAssertNil(model?.pendingProtocolV3SeekReanchorPosition)
            model?.currentTime = 0
            throw PlaybackErrorInfo(kind: .softwarePipelineFailed, message: message)
        }

        // The reset and, before its rebuild has run, the viewer's seek.
        hold.mediaServicesWereReset()
        XCTAssertNotNil(model.protocolV3ReplanTask)
        model.commitSeek(to: 30, source: "test")
        await settleRebuild(model)

        XCTAssertEqual(openedAt, [610], "the stream can't reach the target, so it opens where it was")
        XCTAssertEqual(model.error, message)
        XCTAssertEqual(model.currentTime, 30, "Retry resumes at the seek's target")
        model.debugFreshLoadInterceptor = { _, _ in true }
        player.recorder.freshResumePosition = nil
        model.retry()
        XCTAssertEqual(player.recorder.freshResumePosition, 30)
    }

    func testSeekBeforeReplacementCoreExistsLandsAfterItOpens() async throws {
        let player = try await openPlayer(playing: false)
        let model = player.model
        try await seek(model, to: 24)
        var attempts = 0
        player.controller.engine.debugBeforeAudioActivation = { [weak model] in
            attempts += 1
            guard attempts == 1 else { return }
            let model = try XCTUnwrap(model)
            model.commitSeek(to: 18)
            model.commitSeek(to: 12)
            throw RebuildFailed()
        }
        defer { player.controller.engine.debugBeforeAudioActivation = nil }
        await postReset()
        await settleRebuild(model)
        await model.seekReplanTask?.value

        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(player.controller.engine.clock.currentTime, 12, accuracy: 0.5)
        XCTAssertEqual(model.currentTime, 12, accuracy: 0.5)
        XCTAssertNil(model.pendingProtocolV3SeekReanchorPosition)
        XCTAssertNil(model.resetRebuildSeek)
        XCTAssertNil(model.error)
        try await assertStaysPaused(player.controller)
    }

    /// A seek committed while the replacement engine starts reaches no
    /// engine when a second reset kills that start. The retry opens at the
    /// seek's target, and its outcome reaches the latest-playback record.
    func testASeekDuringReplacementStartupSurvivesASecondReset() async throws {
        let player = try await openPlayer(playing: false)
        let model = player.model
        try await seek(model, to: 6)
        var starts = 0
        player.controller.debugBeforeLoadCommit = { [weak model] in
            let model = try XCTUnwrap(model)
            starts += 1
            if starts == 1 {
                model.commitSeek(to: 20, source: "test")
                VividPlaybackHold.shared.mediaServicesWereReset()
                throw RebuildFailed()
            }
        }
        defer { player.controller.debugBeforeLoadCommit = nil }
        await postReset()
        await settleRebuild(model)

        XCTAssertEqual(starts, 2)
        XCTAssertEqual(player.controller.activeSpec?.vividStartPosition ?? 0, 20, accuracy: 0.5)
        XCTAssertEqual(player.controller.engine.clock.currentTime, 20, accuracy: 1)
        XCTAssertNil(model.error)
        XCTAssertFalse(model.mediaServicesRebuildPending)
        try await assertStaysPaused(player.controller)
        if PlaybackSessionRecorder.isEnabled {
            let rebuilds = PlaybackSessionRecorder.shared.latest()?.totals.mediaServicesRebuilds
            XCTAssertEqual(rebuilds?["rebuilt"], 1, "the retry's record has the outcome")
            XCTAssertNotNil(rebuilds?["started"])
        }
    }

    // MARK: The dead engine

    func testDeadEngineCannotPublishStartup() async throws {
        let model = makeModel()
        let file = try makeFile()
        // Hold back the fixture's own start. Deliver each milestone
        // explicitly, first for the dead engine and then its replacement.
        model.vividPlaybackController.onEvent = nil
        try await open(file, in: model, playing: false)
        let epoch = try XCTUnwrap(model.activeVividLoadEpoch)
        XCTAssertNil(model.startedVividLoadEpoch)
        model.freshLoadOwnsFailureHandling = true
        hold.mediaServicesWereReset()
        let event: VividPlaybackController.Event = .firstFrame
        model.handleVividEvent(.init(epoch: epoch, event: event))
        XCTAssertNil(model.startedVividLoadEpoch)
        XCTAssertFalse(model.hasStartedPlayback)
        XCTAssertNil(model.progressTask)

        model.freshLoadOwnsFailureHandling = false
        model.recoverPendingUnexpectedEnd()
        await settleRebuild(model)
        let replacement = try XCTUnwrap(model.activeVividLoadEpoch)
        XCTAssertNotEqual(replacement, epoch)
        model.handleVividEvent(.init(epoch: replacement, event: event))
        XCTAssertEqual(model.startedVividLoadEpoch, replacement)
        XCTAssertTrue(model.hasStartedPlayback)
        XCTAssertNotNil(model.progressTask)
        model.cleanup()
        await model.waitForCleanupCompletion()
    }

    /// Only a Silo plan loads sound only, and it starts when its audio plays.
    /// A dead engine can't start it; the engine that replaces it can.
    func testSoundOnlySiloPlanStartsOnlyOnTheEngineThatReplacesADeadOne() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true, soundOnly: true)
        let model = player.model
        player.controller.onEvent = nil
        let epoch = try XCTUnwrap(model.activeVividLoadEpoch)
        XCTAssertTrue(model.isAudioOnlyVividLoad)
        XCTAssertNil(model.startedVividLoadEpoch)
        model.freshLoadOwnsFailureHandling = true
        hold.mediaServicesWereReset()
        model.handleVividEvent(.init(epoch: epoch, event: .state(.playing)))
        XCTAssertNil(model.startedVividLoadEpoch)
        XCTAssertFalse(model.hasStartedPlayback)
        XCTAssertNil(model.progressTask)

        model.freshLoadOwnsFailureHandling = false
        model.recoverPendingUnexpectedEnd()
        await settleRebuild(model)
        let replacement = try XCTUnwrap(model.activeVividLoadEpoch)
        XCTAssertNotEqual(replacement, epoch)
        XCTAssertTrue(model.isAudioOnlyVividLoad)
        XCTAssertNil(model.startedVividLoadEpoch)
        model.handleVividEvent(.init(epoch: replacement, event: .state(.playing)))
        XCTAssertEqual(model.startedVividLoadEpoch, replacement)
        XCTAssertTrue(model.hasStartedPlayback)
        XCTAssertNotNil(model.progressTask)
    }

    /// While a reset waits (here for a load in flight), the engine it killed
    /// can't newly end the title, however near the end the playhead is.
    func testAnEndFromTheDeadEngineNearTheEndDoesNotCompleteTheTitle() async throws {
        let player = try await openPlayer()
        let model = player.model
        let epoch = try XCTUnwrap(model.activeVividLoadEpoch)
        model.freshLoadOwnsFailureHandling = true
        await postReset()
        XCTAssertTrue(model.mediaServicesRebuildPending)
        XCTAssertTrue(player.controller.activeLoadPredatesMediaServicesReset)
        model.currentTime = 28
        let entries = player.recorder.entries

        model.handleVividEvent(.init(epoch: epoch, event: .ended))

        XCTAssertFalse(model.hasReachedEndOfFile, "the dead engine's end isn't the title's")
        XCTAssertEqual(model.currentTime, 28)
        XCTAssertFalse(model.showNextUpScreen)
        XCTAssertEqual(player.recorder.entries, entries, "nothing is completed or reported for it")
        model.freshLoadOwnsFailureHandling = false
    }

    func testDeadEngineCannotAdvanceOrEndTheTitleOnceItsRebuildStarts() async throws {
        let player = try await openPlayer(playing: false)
        let model = player.model
        let epoch = try XCTUnwrap(model.activeVividLoadEpoch)
        model.duration = 30
        model.currentTime = 27
        hold.mediaServicesWereReset()
        XCTAssertFalse(model.mediaServicesRebuildPending)
        XCTAssertNotNil(model.protocolV3ReplanTask)
        let entries = player.recorder.entries
        model.handleVividEvent(.init(epoch: epoch, event: .playerTime(29)))
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
        XCTAssertEqual(model.currentTime, 27)
        XCTAssertFalse(model.hasReachedEndOfFile)
        XCTAssertFalse(model.showNextUpScreen)
        XCTAssertEqual(player.recorder.entries, entries)

        await settleRebuild(model)
        let replacement = try XCTUnwrap(model.activeVividLoadEpoch)
        XCTAssertNotEqual(replacement, epoch)
        model.currentTime = 29
        model.handleVividEvent(.init(epoch: replacement, event: .ended))
        XCTAssertTrue(model.hasReachedEndOfFile)
    }

    /// A readiness wait that runs out isn't a timeout when a reset killed
    /// the engine during its last sleep: it is given up as cancelled, so the
    /// pending rebuild answers.
    func testAReadinessWaitThatRunsOutUnderAResetIsCancelledNotTimedOut() async throws {
        let player = try await openPlayer()
        let model = player.model
        let generation = model.streamLoadGeneration
        // With no reset, running out of time is the timeout it always was.
        do {
            try await model.waitForRecoveredPlayback(generation: generation, afterConnectionDrop: true, timeout: 0)
            XCTFail("a wait with no time left should throw")
        } catch let failure as PlaybackErrorInfo {
            XCTAssertEqual(failure.kind, .vodSourceFailed)
        }

        model.freshLoadOwnsFailureHandling = true
        await postReset()
        XCTAssertTrue(model.mediaServicesRebuildPending)
        do {
            try await model.waitForRecoveredPlayback(generation: generation, afterConnectionDrop: true, timeout: 0)
            XCTFail("a wait with no time left should throw")
        } catch is CancellationError {
        }
        model.freshLoadOwnsFailureHandling = false
    }

    /// A replan made for a reset has no working engine to go back to. One
    /// that is abandoned with nothing taking its place ends at Retry.
    func testAResetReanchorAbandonedWithNoSuccessorEndsAtRetry() async throws {
        try await checkAbandonedResetReanchor(laterSeek: nil)
    }

    func testAbandonedResetReanchorKeepsTheQueuedSeekForRetry() async throws {
        try await checkAbandonedResetReanchor(laterSeek: 5)
    }

    private func checkAbandonedResetReanchor(laterSeek: Double?) async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: false, reanchors: true)
        let model = player.model
        try supplyResetReanchor(player)
        // The replacement opens, and its transition then can't be committed
        // (this bridge holds none), with nothing else taking over: the test
        // stops standing in for the commit once the new engine is loading.
        let originalPosition = model.currentTime
        player.controller.debugBeforeLoadCommit = { [weak model, recorder = player.recorder] in
            if let laterSeek {
                model?.commitSeek(to: laterSeek)
                XCTAssertEqual(model?.pendingProtocolV3SeekReanchorPosition, laterSeek)
            }
            recorder.resetPlayback = nil
        }
        defer { player.controller.debugBeforeLoadCommit = nil }

        await postReset()
        await settleRebuild(model)
        player.recorder.resetPlayback = nil

        XCTAssertEqual(replanClassifications(player.recorder), ["seek_reanchor"])
        XCTAssertNotNil(model.error, "the viewer is offered Retry")
        XCTAssertEqual(model.currentTime, laterSeek ?? originalPosition)
        XCTAssertFalse(terminalErrors(player.recorder).isEmpty)
        XCTAssertFalse(model.mediaServicesRebuildPending)
    }

    func testATrackIdIsOnlyKeptForTheSameFileOfTheSameItem() async throws {
        let player = try await openPlayer(playing: false)
        let source = try XCTUnwrap(player.model.openedSource)
        let prepared = source.prepared
        XCTAssertTrue(source.isSameFile(as: prepared))

        let otherVersion = FileVersion(fileId: 43, fileName: "reset-fixture-4k.mkv", resolution: nil,
                                       codecVideo: nil, codecAudio: "pcm", hdr: false, container: "mkv",
                                       fileSize: 1_000, duration: 30, bitrate: 768_000, videoTracks: nil,
                                       audioTracks: nil, subtitleTracks: nil, chapters: nil)
        XCTAssertFalse(source.isSameFile(as: PreparedPlayback(
            watchDetail: prepared.watchDetail, selectedVersion: otherVersion, session: prepared.session)))

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let otherItem = try decoder.decode(WatchDetail.self, from: Data("""
            {"content_id":"another-item","type":"movie","title":"Another item"}
            """.utf8))
        XCTAssertFalse(source.isSameFile(as: PreparedPlayback(
            watchDetail: otherItem, selectedVersion: prepared.selectedVersion, session: prepared.session)))
    }

    // MARK: Silo plans

    func testMissingCommittedSessionNeverReusesStoredRequest() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true, freshHeaders: true)
        await postReset()
        await settleRebuild(player.model)
        XCTAssertEqual(rebuildPositions(player.recorder), [])
        XCTAssertNotNil(player.model.error)
        XCTAssertNil(player.model.openedSource)
        XCTAssertTrue(hold.isHeld)
    }

    func testStoppedGatewayNeverReusesStoredRequest() async throws {
        let gateway = SiloDirectGateway(baseURL: "http://127.0.0.1:1", generation: .max)
        XCTAssertFalse(SiloDirectConnection.shared.isLive(gateway))
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true,
                                              freshHeaders: true, gateway: gateway)
        player.model.debugResetCommittedSession = try XCTUnwrap(player.model.openedSource?.prepared.session)
        await postReset()
        await settleRebuild(player.model)
        XCTAssertEqual(rebuildPositions(player.recorder), [])
        XCTAssertEqual(replanClassifications(player.recorder).count, 1)
        XCTAssertNotNil(player.model.error)
        XCTAssertTrue(hold.isHeld)
    }

    /// A real load, with no stand-in: the committed plan opens again on a
    /// new engine, and Silo is asked for nothing.
    func testASiloPlanThatResumesInPlaceReopensWithoutAskingTheServer() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true)
        let model = player.model
        let controller = player.controller
        let opened = try XCTUnwrap(model.activeVividLoadEpoch)

        await postReset()
        XCTAssertNotNil(model.protocolV3ReplanTask)
        XCTAssertEqual(model.authenticationReloadGeneration, model.streamLoadGeneration, "a reopen, not a replan")
        await settleRebuild(model)

        let positions = rebuildPositions(player.recorder)
        XCTAssertEqual(positions.count, 1)
        XCTAssertEqual(positions.first ?? 0, 10, accuracy: 1)
        XCTAssertEqual(replanClassifications(player.recorder), [], "no server is asked")
        XCTAssertNil(model.error)
        XCTAssertFalse(controller.activeLoadPredatesMediaServicesReset)
        let rebuilt = try XCTUnwrap(model.activeVividLoadEpoch)
        XCTAssertNotEqual(rebuilt, opened, "a new load")
        XCTAssertEqual(model.committedProtocolV3LoadEpoch, rebuilt, "of the plan that was committed")
        XCTAssertEqual(controller.activeSpec?.planID, model.activePreparedProtocolV3?.plan.planId)
        XCTAssertEqual(controller.activeSpec?.sessionID, siloSessionId)
        try await settle()
        try await assertStaysPaused(controller)
        XCTAssertEqual(controller.engine.clock.currentTime, 10, accuracy: 1.5)
        XCTAssertTrue(hold.isHeld)
    }

    /// Silo's progressive remux starts again at its origin when its URL is
    /// opened, so Silo starts the same route at the position instead.
    func testASiloStreamThatReopensAtItsOriginIsStartedAtThePositionBySilo() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: false, reanchors: true)
        let model = player.model
        let gate = standInRebuild(for: model, open: true)

        await postReset()

        XCTAssertEqual(replanClassifications(player.recorder), ["seek_reanchor"])
        XCTAssertFalse(model.mediaServicesRebuildPending)
        // This test's bridge has no session and refuses the replan.
        await settleRebuild(model)
        XCTAssertEqual(gate.opened, [], "the same URL isn't opened again")
        XCTAssertEqual(rebuildPositions(player.recorder), [])
        XCTAssertFalse(player.controller.shouldPlayWhenReady)
    }

    func testProgressiveRemuxWithoutReanchorStartsFreshRecoveryAtSavedPosition() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: false, reanchors: false)
        let model = player.model
        model.lastLoadRequest?.startFromBeginning = true
        model.lastLoadRequest?.preferredAudioTrackIndex = 99
        model.loadAudioOrdinal = 2
        let audio = model.resolvedAudioTrackIndexForResume()
        let sidecar = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 6)
        model.selectedSubtitleId = sidecar
        model.hasExplicitSubtitleChoice = true
        var starts: [PlaybackStartOrigin] = []
        model.debugFreshLoadInterceptor = { _, origin in
            starts.append(origin)
            return false
        }
        hold.mediaServicesWereReset()
        defer { model.freshLoadTask?.cancel() }
        XCTAssertNotNil(model.freshLoadTask)
        XCTAssertEqual(starts, [.automatic])
        XCTAssertEqual(player.recorder.freshResumePosition, 10)
        let request = try XCTUnwrap(model.lastLoadRequest)
        XCTAssertFalse(request.startFromBeginning)
        XCTAssertEqual(request.preferredFileId, 42)
        XCTAssertEqual(request.preferredAudioTrackIndex, audio)
        XCTAssertEqual(request.preferredSidecarSubtitleTrackId, sidecar)
        XCTAssertFalse(player.controller.shouldPlayWhenReady)
        XCTAssertTrue(hold.isHeld)
        XCTAssertNil(model.protocolV3ReplanTask)
        XCTAssertEqual(rebuildPositions(player.recorder), [])
        XCTAssertEqual(replanClassifications(player.recorder), [])
    }

    func testASiloPlanThatHasNotCommittedIsNotRebuilt() async throws {
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true)
        let model = player.model
        let gate = standInRebuild(for: model, open: true)
        // A candidate the bridge hasn't committed belongs to its own load.
        model.committedProtocolV3LoadEpoch = nil

        await postReset()

        XCTAssertNil(model.protocolV3ReplanTask)
        XCTAssertFalse(model.mediaServicesRebuildPending)
        XCTAssertEqual(gate.opened, [])
    }

    // MARK: After the rebuild

    func testAutomaticPathsStayRefusedAfterTheRebuild() async throws {
        let player = try await openPlayer()
        let model = player.model
        let controller = player.controller

        await postReset()
        await settleRebuild(model)
        try await settle()
        try await assertStaysPaused(controller)

        // A Prism group's Play.
        XCTAssertFalse(controller.permitsAutomaticPlay)
        model.prismApply(.play)
        XCTAssertFalse(controller.shouldPlayWhenReady)
        // A Silo server's or administrator's unpause.
        for admin in [true, false] {
            do {
                try await model.handleRealtimeCommand(try command("unpause", admin: admin))
                XCTFail("an unpause should be refused during the hold")
            } catch PlaybackRealtimeCommandExecutionError.playerNotReady {
            }
        }
        XCTAssertFalse(controller.shouldPlayWhenReady)
        // Next Up's countdown or the end of the episode loads nothing, and
        // an automatic load (a recovery, a renewal) opens paused.
        var starts: [PlaybackStartOrigin] = []
        model.debugFreshLoadInterceptor = { _, origin in
            starts.append(origin)
            return true
        }
        // With a next episode to go to, so it is the hold that stops the
        // load and not a missing successor
        // (`testNextUpLoadsItsSuccessorOnceTheHoldAfterARebuildHasEnded`
        // shows the same fixture loading it).
        let offline = model.offlinePlaybackContext
        try giveNextEpisode(to: model)
        model.playNextEpisode(startOrigin: .automatic)
        XCTAssertEqual(starts, [], "the hold refuses Next Up's own start")
        model.nextUpEpisode = nil
        model.offlinePlaybackContext = offline
        model.debugFreshLoadInterceptor = nil
        try await open(player.file, in: model)
        try await settle()
        try await assertStaysPaused(controller, "an automatic load after the rebuild")
        XCTAssertTrue(hold.isHeld, "none of them is the viewer's Play")

        model.togglePlayPause()
        try await wait("the viewer's Play starts it") { controller.engine.state == .playing }
        XCTAssertFalse(hold.isHeld)
    }

    #if os(iOS)
    /// The file with two audio tracks and two subtitles is the iOS suite's.
    func testTheRebuildKeepsTheViewersTracksSpeedAndVolume() async throws {
        let settings = PlayerSettings.shared
        let savedSpeed = settings.playbackSpeed
        addTeardownBlock { @MainActor in settings.setPlaybackSpeed(savedSpeed) }
        let file = try VividPlaybackBoundaryTests().embeddedMediaFixture(secondAudio: true, durationSeconds: 30)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        try await open(file, in: model)
        try await wait("the title plays") { controller.engine.state == .playing }

        // The viewer's picks, none of which the load started with.
        XCTAssertEqual(model.audioTracks.count, 2)
        let audio = try XCTUnwrap(model.audioTracks.last)
        model.selectAudio(audio)
        XCTAssertGreaterThanOrEqual(model.subtitleTracks.count, 2)
        let second = try XCTUnwrap(model.subtitleTracks.first)
        let subtitle = try XCTUnwrap(model.subtitleTracks.dropFirst().first, "the fixture has two subtitle rows")
        model.selectSubtitle(subtitle)
        model.selectSecondarySubtitle(second)
        model.userVolume = 0.4
        controller.setVolume(0.4)
        settings.setPlaybackSpeed(1.25)
        model.applySettingsToPlayer()
        try await wait("the picks are playing") {
            controller.engine.activeAudioTrackIndex == Int(audio.trackId)
                && model.selectedAudioId == audio.trackId
                && model.selectedSubtitleId == subtitle.trackId
                && controller.engine.state == .playing
        }
        XCTAssertEqual(model.selectedSecondarySubtitleId, second.trackId)

        await postReset()
        await settleRebuild(model)

        XCTAssertFalse(controller.activeLoadPredatesMediaServicesReset)
        try await wait("the audio track comes back") {
            controller.engine.activeAudioTrackIndex == Int(audio.trackId) && model.selectedAudioId == audio.trackId
        }
        try await wait("the subtitle comes back") {
            model.selectedSubtitleId == subtitle.trackId
                && controller.engine.activeSubtitleTrackIndex == Int(subtitle.trackId)
        }
        XCTAssertEqual(model.selectedSecondarySubtitleId, second.trackId)
        XCTAssertTrue(controller.engine.isSecondarySubtitleActive)
        XCTAssertEqual(controller.volume, 0.4)
        XCTAssertTrue(controller.isMuted)
        XCTAssertEqual(controller.requestedRate, 1.25)
        try await settle()
        try await assertStaysPaused(controller)
    }
    #endif

    /// The other half of the automatic Next Up check above: the same
    /// fixture does load its next episode once nothing holds it, so there
    /// it was the hold that stopped the load.
    func testNextUpLoadsItsSuccessorOnceTheHoldAfterARebuildHasEnded() async throws {
        let player = try await openPlayer()
        let model = player.model
        await postReset()
        await settleRebuild(model)
        var starts: [String] = []
        model.debugFreshLoadInterceptor = { request, _ in
            starts.append(request.contentId)
            return true
        }
        try giveNextEpisode(to: model)

        model.playNextEpisode(startOrigin: .automatic)
        XCTAssertEqual(starts, [], "held: nothing loads")

        hold.end()
        try giveNextEpisode(to: model)
        model.playNextEpisode(startOrigin: .automatic)
        XCTAssertEqual(starts, ["reset-fixture-2"], "not held: the next episode loads")
    }

    func testRebuiltEngineAppliesAudioSettings() async throws {
        let settings = PlayerSettings.shared
        let boost = settings.volumeBoostEnabled
        let level = settings.volumeBoostPercent
        let dialogue = settings.enhancedDialogueEnabled
        let night = settings.nightModeEnabled
        let delay = settings.audioDelayMs
        let background = settings.backgroundPlaybackEnabled
        addTeardownBlock { @MainActor in
            settings.setVolumeBoostEnabled(boost)
            settings.setVolumeBoostPercent(level)
            settings.setEnhancedDialogueEnabled(dialogue)
            settings.setNightModeEnabled(night)
            settings.setAudioDelayMs(delay)
            settings.setBackgroundPlaybackEnabled(background)
        }
        let player = try await openPlayer()
        settings.setVolumeBoostEnabled(true)
        settings.setVolumeBoostPercent(175)
        settings.setEnhancedDialogueEnabled(true)
        settings.setNightModeEnabled(true)
        settings.setAudioDelayMs(250)
        settings.setBackgroundPlaybackEnabled(!background)
        await postReset()
        await settleRebuild(player.model)
        let engine = player.controller.engine
        XCTAssertFalse(player.controller.activeLoadPredatesMediaServicesReset)
        XCTAssertTrue(player.controller.hasCommittedActiveLoad)
        let applied = engine.debugAppliedSettings
        XCTAssertEqual(applied.audio.boostPercent, 175)
        XCTAssertTrue(applied.audio.enhancedDialogue)
        XCTAssertEqual(applied.audio.nightMode, settings.nightModeAvailable)
        XCTAssertEqual(applied.audioDelayMs, 250)
        XCTAssertEqual(engine.backgroundPlaybackEnabled, !background)
    }

    func testSiloTranslationAndReadySubtitleSurviveRepeatedResets() async throws {
        try await checkTranslation(completesDuringLoad: false)
    }

    func testTranslationCompletesAndReadySubtitleArrivesDuringResetStartup() async throws {
        try await checkTranslation(completesDuringLoad: true)
    }

    func testTranslationTimeoutAfterResetRestorationWaitsForStoredFile() async throws {
        try await checkTranslation(completesDuringLoad: true, expireDuringFetch: true)
    }

    private func checkTranslation(completesDuringLoad: Bool, expireDuringFetch: Bool = false) async throws {
        _ = URLProtocol.registerClass(ResetSubtitleProtocol.self)
        defer { URLProtocol.unregisterClass(ResetSubtitleProtocol.self) }
        let player = try await openSiloPlayer(canSeekAnywhere: true, reanchors: true)
        let model = player.model
        let source = try XCTUnwrap(model.openedSource)
        let origin = "https://reset-subtitles.example.test"
        model.siloTranslationEnabled = true
        model.lazySubtitleSidecarRequest = StreamRequest(
            url: player.file, headers: ["X-Test": "old"], serverUrl: origin)
        model.openedSource = .init(epoch: source.epoch, prepared: source.prepared, streamRequest: StreamRequest(
            url: player.file, headers: [:], serverUrl: origin, apiOriginHeaders: ["X-Test": "current"]))
        var translation = SiloSubtitleTranslation.Session(fileID: 42, targetLanguage: "en", previousSubtitleID: nil)
        _ = translation.begin(try SiloRequestsCoding.decoder.decode(
            SiloSubtitleTranslation.Job.self, from: Data(#"{"id":"7","status":"pending"}"#.utf8)))
        model.siloTranslation = translation
        model.restoreSiloTranslationAfterLoad(prepared: source.prepared)
        func payload(_ index: Int) throws -> PlaybackRealtimePayload {
            let json = """
            {"file_id":42,"job_id":7,"subtitle_id":\(index),
             "track":{"track_id":"file:42:subtitle:\(index)","combined_index":\(index),"source":"downloaded",
                      "codec":"vtt","language":"en","label":"AI","forced":false,"default":false,
                      "hearing_impaired":false,"delivery":"sidecar",
                      "url":"/stream/s/subtitles/\(index).vtt?file_id=42&downloaded_subtitle_id=\(index)"}}
            """
            return try JSONDecoder().decode(PlaybackRealtimePayload.self, from: Data(json.utf8))
        }
        let ready = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 6)
        let translated = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 7)
        if completesDuringLoad {
            let readyEvent = try payload(6)
            let completedEvent = try payload(7)
            player.controller.debugBeforeLoadCommit = { [weak model] in
                let model = try XCTUnwrap(model)
                XCTAssertNil(model.establishedVividLoadEpoch)
                model.offerReadySiloSubtitle(readyEvent)
                model.handleSiloTranslationEvent(.subtitleTranslationCompleted, payload: completedEvent)
                XCTAssertTrue(model.siloTranslation?.isFinishing == true)
            }
        }
        await postReset()
        await settleRebuild(model)
        player.controller.debugBeforeLoadCommit = nil
        if !completesDuringLoad {
            XCTAssertEqual(model.selectedSubtitleId, SiloSubtitleTranslation.liveTrackID)
            XCTAssertTrue(player.controller.containsSubtitle(appTrackID: SiloSubtitleTranslation.liveTrackID))
            // The active intent keeps fresh API headers, even if the old
            // subtitle rows still have the ones from before a renewal.
            model.lazySubtitleSidecarRequest = StreamRequest(
                url: player.file, headers: ["X-Test": "old"], serverUrl: origin)
            model.offerReadySiloSubtitle(try payload(6))
            model.handleSiloTranslationEvent(.subtitleTranslationCompleted, payload: try payload(7))
        }
        if expireDuringFetch {
            XCTAssertEqual(model.openedSource?.restoringSubtitles, false)
            XCTAssertNotNil(model.siloTranslationHandoffTask)
            XCTAssertTrue(model.siloTranslation?.cues.isEmpty == true)
            await model.siloTranslationResultTimedOut(generation: model.siloTranslationGeneration)
            XCTAssertNil(model.siloTranslationHandoffTask)
            XCTAssertEqual(model.openedSource?.waitingForResetTranslation, false)
            XCTAssertEqual(model.selectedSubtitleId, translated)
            return
        }
        try await wait("the stored translation replaces the live track") {
            model.siloTranslation == nil && model.selectedSubtitleId == translated
        }
        for pick in [translated, ready] {
            if pick == ready {
                model.selectSubtitle(try XCTUnwrap(model.subtitleTracks.first { $0.trackId == ready }))
            }
            await postReset()
            await settleRebuild(model)
            XCTAssertNil(model.error)
            XCTAssertEqual(model.lazySubtitleSidecars[ready]?.httpHeaders?["X-Test"], "current")
            XCTAssertEqual(model.lazySubtitleSidecars[translated]?.httpHeaders?["X-Test"], "current")
            XCTAssertEqual(model.selectedSubtitleId, pick)
            try await wait("the selected file loads again") {
                player.controller.hasLoadedExternalSubtitle(appTrackID: pick)
            }
        }
    }

    #if os(iOS)
    func testDownloadedSidecarAndOpenSubtitlesOffsetSurviveReset() async throws {
        let file = try VividPlaybackBoundaryTests().embeddedMediaFixture(secondAudio: true, durationSeconds: 30)
        let sidecar = DownloadFilePaths.rootDirectory().appendingPathComponent(UUID().uuidString + ".srt")
        addTeardownBlock {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: sidecar)
        }
        let text = Data("1\n00:00:01,000 --> 00:00:05,000\nSubtitle\n\n".utf8)
        try text.write(to: sidecar)
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        let external = SubtitleUrl(index: 3, language: "en", codec: "srt", label: "English", source: nil,
                                   forced: false, url: sidecar.absoluteString)
        try await open(file, in: model, subtitles: [external])
        let id = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 3)
        model.selectSubtitle(try XCTUnwrap(model.subtitleTracks.first { $0.trackId == id }))
        await postReset()
        await settleRebuild(model)
        XCTAssertEqual(model.selectedSubtitleId, id)
        try await wait("the download's sidecar loads again") { controller.hasLoadedExternalSubtitle(appTrackID: id) }

        // A quality reload carried the sidecar, then the viewer switched
        // to an embedded track without making another request.
        model.lastLoadRequest = model.lastLoadRequest?.copyForRecovery(
            preferredFileId: 42, preferredAudioTrackIndex: nil, preferredSubtitleTrackIndex: 3,
            preferredSidecarSubtitleTrackId: id, offlineDownloadId: nil)
        let embedded = try XCTUnwrap(model.subtitleTracks.first { !$0.isExternal })
        model.selectSubtitle(embedded)
        await postReset()
        await settleRebuild(model)
        XCTAssertEqual(model.selectedSubtitleId, embedded.trackId)
        XCTAssertEqual(controller.engine.activeSubtitleTrackIndex, Int(embedded.trackId))
        XCTAssertNil(model.pendingSidecarSubtitleTrackId)

        let context = try XCTUnwrap(model.openSubtitleContext)
        defer { OpenSubtitlesStore.shared.forgetSelection(contentID: context.contentID, fileID: 42) }
        try model.useOpenSubtitle(.init(id: 37, name: "Test", language: "en", hearingImpaired: false),
                                  data: text, expected: context)
        model.setOpenSubtitleOffset(650, save: false)
        let openID = try XCTUnwrap(model.selectedOpenSubtitle?.id)
        let appearance = controller.engine.debugAppliedSettings.appearance
        await postReset()
        await settleRebuild(model)
        XCTAssertEqual(model.selectedOpenSubtitle?.id, openID)
        XCTAssertEqual(model.subtitleDelayMs, 650)
        XCTAssertEqual(controller.engine.debugAppliedSettings.subtitleDelay, 0.65, accuracy: 0.001)
        XCTAssertEqual(controller.engine.debugAppliedSettings.appearance, appearance)
        try await wait("the OpenSubtitles file loads again") { controller.hasLoadedExternalSubtitle(appTrackID: openID) }
    }
    #endif

    // MARK: The latest-playback record

    func testTheResetAndItsRebuildReachTheLatestPlaybackRecord() async throws {
        try XCTSkipUnless(PlaybackSessionRecorder.isEnabled)
        let player = try await openPlayer()
        let model = player.model
        let recorder = PlaybackSessionRecorder.shared
        XCTAssertTrue(recorder.isRecording)

        await postReset()
        await settleRebuild(model)

        var totals = try XCTUnwrap(recorder.latest()?.totals)
        XCTAssertEqual(totals.mediaServicesResets, 1)
        XCTAssertEqual(totals.localHolds, ["media_services_reset": 1])
        XCTAssertEqual(totals.mediaServicesRebuilds, ["started": 1, "rebuilt": 1])
        XCTAssertEqual(totals.recentMediaServicesRebuilds?.count, 2)
        XCTAssertTrue(totals.recentMediaServicesRebuilds?.first?.hasPrefix("started at ") == true)
        XCTAssertTrue(totals.recentMediaServicesRebuilds?.last?.hasPrefix("rebuilt at ") == true)
        XCTAssertEqual(totals.reloads, 1, "the same record carries on through the rebuild")
        XCTAssertNil(totals.localHoldEnds, "the rebuild ends no hold")

        model.togglePlayPause()
        totals = try XCTUnwrap(recorder.latest()?.totals)
        XCTAssertEqual(totals.localHoldEnds, ["play": 1])
        XCTAssertTrue(totals.recentLocalHolds?.first?.hasPrefix("media_services_reset>play ") == true)

        // Over a paused player the hold is told apart, as an interruption's is.
        try await wait("the viewer's Play starts it") { model.isPlaying }
        model.togglePlayPause()
        XCTAssertFalse(player.controller.shouldPlayWhenReady)
        try await wait("the viewer's Pause lands") { player.controller.engine.state == .paused }
        await postReset()
        await settleRebuild(model)
        totals = try XCTUnwrap(recorder.latest()?.totals)
        XCTAssertEqual(totals.mediaServicesResets, 2)
        XCTAssertEqual(totals.localHolds, ["media_services_reset": 1, "media_services_reset_while_paused": 1])
        XCTAssertEqual(totals.mediaServicesRebuilds, ["started": 2, "rebuilt": 2])
    }

    func testNewRecordReplaysOnlyTheLatestResetInTheSameSession() throws {
        try XCTSkipUnless(PlaybackSessionRecorder.isEnabled)
        let recorder = PlaybackSessionRecorder.shared
        recorder.begin(matchContentEnabled: false)
        defer { recorder.end(reason: "stopped") }
        let original = recorder.sessionID
        recorder.mediaServicesReset()
        recorder.mediaServicesRebuild("started", sessionID: original)
        recorder.mediaServicesRebuild("rebuilt", sessionID: original)
        recorder.mediaServicesReset()
        recorder.mediaServicesRebuild("reanchor_requested", sessionID: original)
        XCTAssertEqual(recorder.latest()?.totals.mediaServicesRebuilds,
                       ["started": 1, "rebuilt": 1, "reanchor_requested": 1])

        recorder.end(reason: "replaced")
        recorder.begin(matchContentEnabled: false)
        recorder.continueMediaServicesRebuild(from: original)
        recorder.mediaServicesRebuild("reanchored", sessionID: original)
        XCTAssertEqual(recorder.latest()?.totals.mediaServicesRebuilds, ["reanchor_requested": 1, "reanchored": 1])
    }

    /// A reanchor's stream has another address, so its load begins a new
    /// record that replaces the one that saw the reset. The reset's outcomes
    /// go on in it, and another title's record still takes none.
    func testARebuildThatBeginsANewRecordTakesItsOutcomesAlong() throws {
        try XCTSkipUnless(PlaybackSessionRecorder.isEnabled)
        let recorder = PlaybackSessionRecorder.shared
        recorder.begin(matchContentEnabled: false)
        defer { recorder.end(reason: "stopped") }
        let sawTheReset = recorder.sessionID
        recorder.mediaServicesReset()
        recorder.mediaServicesRebuild("reanchor_requested", sessionID: sawTheReset)

        // The replacement opens: a new record.
        recorder.end(reason: "replaced")
        recorder.begin(matchContentEnabled: false)
        recorder.mediaServicesRebuild("reanchored", sessionID: sawTheReset)
        XCTAssertNil(recorder.latest()?.totals.mediaServicesRebuilds, "not until the rebuild is known to go on here")
        recorder.continueMediaServicesRebuild(from: sawTheReset)
        recorder.mediaServicesRebuild("reanchored", sessionID: sawTheReset)
        XCTAssertEqual(recorder.latest()?.totals.mediaServicesRebuilds, ["reanchor_requested": 1, "reanchored": 1])
        // Asked again for the same record: nothing is counted twice.
        recorder.continueMediaServicesRebuild(from: sawTheReset)
        XCTAssertEqual(recorder.latest()?.totals.mediaServicesRebuilds, ["reanchor_requested": 1, "reanchored": 1])

        // Another attempt for this reset begins a third record, and
        // the same reset's outcomes follow it again.
        recorder.end(reason: "failed_software_pipeline_failed")
        recorder.mediaServicesRebuild("started", sessionID: sawTheReset)
        recorder.begin(matchContentEnabled: false)
        recorder.continueMediaServicesRebuild(from: sawTheReset)
        recorder.mediaServicesRebuild("rebuilt", sessionID: sawTheReset)
        XCTAssertEqual(
            recorder.latest()?.totals.mediaServicesRebuilds,
            ["reanchor_requested": 1, "reanchored": 1, "started": 1, "rebuilt": 1])

        // Another title's record.
        recorder.end(reason: "replaced")
        recorder.begin(matchContentEnabled: false)
        recorder.mediaServicesRebuild("rebuilt", sessionID: sawTheReset)
        XCTAssertNil(recorder.latest()?.totals.mediaServicesRebuilds)
    }

    // MARK: Fixtures

    /// A player view model with its surface on screen. A recorder is
    /// installed, so progress is recorded instead of being saved or sent.
    private func makeModel() -> PlayerViewModel {
        let model = PlayerViewModel()
        model.testRecorder = PlayerTestRecorder()
        // Every load applies the viewer's volume and mute again.
        model.userMuted = true
        model.vividPlaybackController.setMuted(true)
        model.vividPlaybackController.activateAudioSession = { true }
        let window = TeardownBox(PlaybackHoldFixture.window(for: model.vividPlaybackController.engine))
        let retained = TeardownBox(model)
        addTeardownBlock { @MainActor in
            if let model = retained.object {
                model.debugMediaServicesRebuildLoader = nil
                model.cleanup()
                await model.waitForCleanupCompletion()
            }
            retained.object = nil
            window.object?.isHidden = true
            window.object?.rootViewController = nil
            window.object = nil
        }
        return model
    }

    /// Thirty seconds of silence, removed after the test.
    private func makeFile() throws -> URL {
        let file = try PlaybackHoldFixture.audioFile(seconds: 30)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return file
    }

    /// A player with the silent file open, playing or paused.
    private func openPlayer(playing: Bool = true) async throws -> Player {
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        let file = try makeFile()
        try await open(file, in: model, playing: playing)
        try await wait(playing ? "the title plays" : "the title is paused") {
            controller.engine.state == (playing ? .playing : .paused)
        }
        // The engine is paused as soon as the file is open, and its first
        // frame comes after that. The player clears `hasReachedEndOfFile` for
        // it, so a test that ends the title waits until it has been handled.
        try await wait("the player has taken the first frame") {
            model.startedVividLoadEpoch != nil && model.startedVividLoadEpoch == model.activeVividLoadEpoch
        }
        return Player(model: model, controller: controller, recorder: try XCTUnwrap(model.testRecorder), file: file)
    }

    /// Opens `file` through `PlayerViewModel.loadVivid` as a download, as an
    /// automatic load.
    private func open(
        _ file: URL, in model: PlayerViewModel, playing: Bool = true,
        subtitles: [SubtitleUrl]? = nil, origin: PlaybackStartOrigin = .automatic, position: Double = 0
    ) async throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let detail = try decoder.decode(WatchDetail.self, from: Data("""
            {"content_id":"reset-fixture","type":"movie","title":"Reset fixture"}
            """.utf8))
        let version = FileVersion(fileId: 42, fileName: "reset-fixture.mkv", resolution: nil,
                                  codecVideo: nil, codecAudio: "pcm", hdr: false, container: "mkv", fileSize: 1_000,
                                  duration: 30, bitrate: 768_000, videoTracks: nil, audioTracks: nil,
                                  subtitleTracks: nil, chapters: nil)
        let session = PlaybackSessionResponse(
            sessionId: sessionId, userId: nil, profileId: nil, mediaFileId: 42,
            playMethod: "DirectPlay", position: position, isPaused: false,
            streamUrl: file.absoluteString, audioTrackIndex: nil, durationSeconds: 30,
            subtitleUrls: subtitles, playbackInfo: nil
        )
        let prepared = PreparedPlayback(watchDetail: detail, selectedVersion: version, session: session)
        model.offlinePlaybackContext = .init(downloadId: "download-reset", mediaItemId: "reset-fixture")
        model.activePlaybackSessionId = session.sessionId
        model.currentWatchDetail = detail
        model.currentSelectedVersion = version
        model.duration = 30
        model.currentTime = 0
        model.hasReachedEndOfFile = false
        model.lastLoadRequest = PlayerViewModel.LoadRequest(
            contentId: "reset-fixture", preferredFileId: 42, preferredAudioTrackIndex: nil,
            preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: false
        )
        try await model.loadVivid(
            prepared: prepared, streamRequest: StreamRequest(url: file, headers: [:], serverUrl: ""),
            expectedStreamLoadGeneration: model.streamLoadGeneration,
            shouldPlayWhenReady: playing, startOrigin: origin
        )
    }

    /// A Silo plan opened from the silent file on a real engine, paused at
    /// ten seconds, and installed in the player as its committed load. The
    /// bridge has no session, so it refuses every replan and nothing reaches
    /// a server.
    private func openSiloPlayer(
        canSeekAnywhere: Bool, reanchors: Bool, freshHeaders: Bool = false,
        gateway: SiloDirectGateway? = nil, hlsOffset: Double? = nil, oldOutput: Bool = false, soundOnly: Bool = false
    ) async throws -> Player {
        let model = makeModel()
        let controller: VividPlaybackController = model.vividPlaybackController
        let file = try makeFile()
        let plan = PlaybackEndFixtures.plan(
            sessionId: siloSessionId, durationSeconds: (hlsOffset ?? 0) + 30, canSeekAnywhere: canSeekAnywhere,
            delivery: hlsOffset == nil ? PlaybackProtocolV3.PlanDelivery.originalHTTP : PlaybackProtocolV3.PlanDelivery.remuxHLS,
            timelineOffset: hlsOffset ?? 0, soundOnly: soundOnly
        )
        // The file fixture needs no credentials. Only reconstruction
        // failures opt in to the header-authenticated path.
        var features = [PlaybackProtocolV3.planFeature]
        if freshHeaders { features.append(PlaybackProtocolV3.headerAuthenticatedMediaFeature) }
        if reanchors { features.append(PlaybackProtocolV3.seekReanchorFeature) }
        let prepared = PreparedPlaybackV3(
            playbackAttemptId: "apple:fixture-attempt",
            planAttemptId: "apple-plan:fixture-attempt",
            planAttemptKey: plan.planAttemptKey,
            // The current route, so a route notification during a test is
            // not mistaken for an output change.
            outputContextId: oldOutput ? "previous" : ApplePlaybackV3Capabilities.snapshot().outputContextId,
            serverFeatures: features,
            plan: plan, directGateway: gateway
        )
        let spec = try VividLoadSpec(validating: plan, sessionID: siloSessionId, matchContentEnabled: false,
                                     sourceURLOverride: file, panelIsInHDRMode: false)
        let epoch = controller.beginLoad(spec, shouldPlayWhenReady: false)
        try await controller.finishLoad(epoch)
        controller.pause()
        try await wait("the plan is open and paused") { controller.engine.state == .paused }
        // The first frame comes after that. The player hasn't been given this
        // load yet, so it must be over before it is: arriving later, it would
        // clear `hasReachedEndOfFile` and let the clock move `currentTime`.
        try await wait("the first frame is ready") { controller.engine.hasFirstFrameReadyForDisplay }
        if canSeekAnywhere, hlsOffset == nil {
            _ = await controller.seek(toSourceTime: 10)
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let detail = try decoder.decode(WatchDetail.self, from: Data("""
            {"content_id":"reset-fixture","type":"movie","title":"Reset fixture"}
            """.utf8))
        let version = FileVersion(fileId: 42, fileName: "reset-fixture.mkv", resolution: "1920x1080",
                                  codecVideo: "h264", codecAudio: "aac", hdr: false, container: "mkv",
                                  fileSize: 1_000, duration: 30, bitrate: 768_000, videoTracks: nil,
                                  audioTracks: nil, subtitleTracks: nil, chapters: nil)
        let session = PlaybackSessionResponse(
            sessionId: siloSessionId, userId: nil, profileId: nil, mediaFileId: 42,
            playMethod: "DirectPlay", position: 0, isPaused: false,
            streamUrl: file.absoluteString, audioTrackIndex: nil, durationSeconds: 30,
            subtitleUrls: nil, playbackInfo: nil
        )
        model.activeVividLoadEpoch = epoch
        model.establishedVividLoadEpoch = epoch
        model.committedProtocolV3LoadEpoch = epoch
        model.activePreparedProtocolV3 = prepared
        model.activePlaybackSessionId = siloSessionId
        model.currentWatchDetail = detail
        model.currentSelectedVersion = version
        model.lastLoadRequest = PlayerViewModel.LoadRequest(
            contentId: "reset-fixture", preferredFileId: 42, preferredAudioTrackIndex: nil,
            preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: false
        )
        // What `loadVivid` keeps for the load it opened.
        model.openedSource = .init(
            epoch: epoch,
            prepared: PreparedPlayback(watchDetail: detail, selectedVersion: version, session: session,
                                       protocolV3: prepared),
            streamRequest: StreamRequest(url: file, headers: [:], serverUrl: "")
        )
        model.duration = 30
        model.currentTime = 10
        model.isLoading = false
        model.isPlaying = false
        return Player(model: model, controller: controller, recorder: try XCTUnwrap(model.testRecorder), file: file)
    }

    /// Stands in for the rebuild's load: it records where it would open and,
    /// unless `open`, waits for the test to open the gate. The engine isn't
    /// replaced, so it stays the one the reset killed.
    private func standInRebuild(for model: PlayerViewModel, open: Bool = false) -> Gate {
        let gate = Gate()
        gate.isOpen = open
        model.debugMediaServicesRebuildLoader = { position in
            gate.opened.append(position)
            while !gate.isOpen { try await Task.sleep(for: .milliseconds(10)) }
        }
        return gate
    }

    // MARK: Helpers

    /// Posts the system's notification and returns once the app's hold has
    /// read it. The hold reads it on the main queue, so a block queued there
    /// after the post runs after the hold has.
    private func postReset() async {
        NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    /// Seeks through the player and waits for the engine to be there.
    private func seek(_ model: PlayerViewModel, to target: Double) async throws {
        let controller: VividPlaybackController = model.vividPlaybackController
        model.commitSeek(to: target, source: "test")
        // The engine can rest a rounding error short, as at 5.999999999999993.
        let landed = target - 0.01
        try await wait("the seek lands") {
            model.seekTargetTime == nil && !controller.isSeeking
                && controller.engine.clock.currentTime >= landed && model.currentTime >= landed
        }
    }

    /// Waits for the rebuild, and for one that follows it, to end.
    private func settleRebuild(_ model: PlayerViewModel) async {
        for _ in 0..<8 {
            guard let task = model.protocolV3ReplanTask else { return }
            await task.value
            await Task.yield()
        }
    }

    private func rebuildPositions(_ recorder: PlayerTestRecorder) -> [Double] {
        recorder.entries.compactMap { entry -> Double? in
            guard case .mediaServicesRebuild(let position) = entry else { return nil }
            return position
        }
    }

    private func replanClassifications(_ recorder: PlayerTestRecorder) -> [String] {
        recorder.entries.compactMap { entry -> String? in
            guard case .serverReplan(let classification, _) = entry else { return nil }
            return classification
        }
    }

    private func terminalErrors(_ recorder: PlayerTestRecorder) -> [String] {
        recorder.entries.compactMap { entry -> String? in
            guard case .terminalError(let message) = entry else { return nil }
            return message
        }
    }

    private func command(_ name: String, admin: Bool) throws -> PlaybackRealtimeCommandEnvelope {
        let issuer = admin ? #","issued_by":{"kind":"admin"}"# : ""
        let message = #"{"type":"command","command_id":"c-\#(name)","session_id":"\#(sessionId)","name":"\#(name)"\#(issuer)}"#
        // A fixture the parser refuses is a failure, never a skip: the
        // assertions after it would otherwise go unrun.
        guard case .command(let parsed)? = parsePlaybackRealtimeInboundMessage(Data(message.utf8)) else {
            XCTFail("The \(name) command fixture should parse as a command")
            throw RebuildFailed()
        }
        return parsed
    }

    /// Gives the player a next episode on the server, as a stream's Next Up
    /// has, so `playNextEpisode` has somewhere to go.
    private func giveNextEpisode(to model: PlayerViewModel) throws {
        let next = try JSONDecoder().decode(EpisodeListItem.self, from: Data(
            #"{"contentId":"reset-fixture-2","seasonNumber":1,"episodeNumber":2,"title":"The next one"}"#.utf8
        ))
        model.offlinePlaybackContext = nil
        model.nextUpEpisode = PlayerNextUpEpisode(episode: next, seriesId: "reset-series", seriesTitle: "Reset series")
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

/// Only the two synthetic Silo subtitle requests use this fixture.
private final class ResetSubtitleProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "reset-subtitles.example.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("WEBVTT\n\n00:00:01.000 --> 00:00:05.000\nSubtitle\n\n".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

#if os(tvOS)
private extension PlaybackSessionBridge {
    typealias ResendServer = (
        replan: @MainActor @Sendable (PlaybackV3ReplanRequest) async throws -> PlaybackV3DecisionResponse,
        event: @MainActor @Sendable (String) -> Void
    )

    func installResendSession(_ session: PlaybackSessionResponse, attempt: SiloAttempt, server: ResendServer) {
        sessionId = session.sessionId
        currentSession = session
        activeProtocolV3 = attempt
        debugReplanServer = server
    }

    /// The bridge has no session again, so nothing after the replan reaches
    /// a server.
    func removeResendSession() {
        sessionId = nil
        currentSession = nil
        activeProtocolV3 = nil
    }
}
#endif
