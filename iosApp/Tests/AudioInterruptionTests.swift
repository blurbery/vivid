// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import AVFoundation
import Foundation
import XCTest
@testable import Vivid

/// A call, Siri, an alarm or lost headphones pause the player through its
/// ordinary pause, and only the viewer's Play starts it again or ends the
/// hold that pause left.
@MainActor
final class AudioInterruptionTests: XCTestCase {
    // MARK: Fixtures

    /// How often a controller asked for the audio session.
    @MainActor
    private final class ActivationCount {
        var value = 0
        /// The engine's state each time the session was asked for, to show
        /// that it was asked for before the engine played.
        var engineStates: [PlaybackState] = []
        /// How many of the next requests the session refuses.
        var refusals = 0
    }

    private func interruption(
        _ type: AVAudioSession.InterruptionType, shouldResume: Bool = false,
        reason: AVAudioSession.InterruptionReason? = nil
    ) -> Notification {
        var info: [AnyHashable: Any] = [AVAudioSessionInterruptionTypeKey: type.rawValue]
        if shouldResume {
            info[AVAudioSessionInterruptionOptionKey] = AVAudioSession.InterruptionOptions.shouldResume.rawValue
        }
        if let reason { info[AVAudioSessionInterruptionReasonKey] = reason.rawValue }
        return Notification(name: AVAudioSession.interruptionNotification, object: nil, userInfo: info)
    }

    private func wait(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }

    /// The two-second picture the other playback tests open.
    private func videoFixture() throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: "v3_h264_aac", withExtension: "mp4"))
    }

    /// Runs `body` with a controller playing a real, muted load, and a count
    /// of the times it asked for the audio session. The load is audio-only
    /// unless `video` asks for the bundled picture, which Picture in Picture
    /// needs for its picture source. That one plays at a quarter speed, on
    /// this controller only, so its two seconds outlast the test.
    private func withLoadedController(
        playing: Bool = true,
        video: Bool = false,
        _ body: @MainActor (VividPlaybackController, _ activations: ActivationCount) async throws -> Void
    ) async throws {
        let fixtures = VividPlaybackBoundaryTests()
        let file = try fixtures.embeddedMediaFixture(durationSeconds: 30)
        defer { try? FileManager.default.removeItem(at: file) }
        let controller = try VividPlaybackController()
        let window = fixtures.playbackWindow(for: controller.engine)
        defer { window.isHidden = true; window.rootViewController = nil }
        let activations = ActivationCount()
        controller.activateAudioSession = { [weak controller] in
            activations.value += 1
            if let state = controller?.engine.state { activations.engineStates.append(state) }
            guard activations.refusals == 0 else {
                activations.refusals -= 1
                return false
            }
            return true
        }
        controller.setMuted(true)
        defer { controller.stop() }
        let spec = try video
            ? VividLoadSpec(offlineURL: try videoFixture(), startPosition: 0, audioOnly: false)
            : VividLoadSpec(offlineURL: file, startPosition: 0, audioOnly: true)
        let epoch = controller.beginLoad(spec, shouldPlayWhenReady: playing)
        try await controller.finishLoad(epoch)
        if video { controller.setRate(0.25) }
        if playing {
            controller.play()
            try await wait("The load plays") { controller.engine.state == .playing }
        } else {
            controller.pause()
            try await wait("The load is paused") { controller.engine.state == .paused }
        }
        try await body(controller, activations)
    }

    /// Long enough for a Play that shouldn't happen to have shown.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(400))
    }

    /// After `settle()`: the engine hasn't started, and it comes to rest
    /// paused. A seek still landing (a busy simulator, say) reads `seeking`
    /// for a moment, which isn't playing.
    private func assertStaysPaused(
        _ controller: VividPlaybackController, _ message: String = "",
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        XCTAssertNotEqual(controller.engine.state, .playing, message, file: file, line: line)
        try await wait("Comes to rest paused. \(message)", file: file, line: line) {
            controller.engine.state == .paused
        }
    }

    // MARK: Reading the notifications

    func testInterruptionNotificationsAreRead() {
        XCTAssertEqual(VividPlaybackController.audioSessionChange(for: interruption(.began)), .interruptionBegan)
        XCTAssertEqual(
            VividPlaybackController.audioSessionChange(for: interruption(.began, reason: .default)),
            .interruptionBegan
        )
        XCTAssertEqual(VividPlaybackController.audioSessionChange(for: interruption(.ended)), .interruptionEnded)
        XCTAssertEqual(
            VividPlaybackController.audioSessionChange(for: interruption(.ended, shouldResume: true)),
            .interruptionEnded
        )
        XCTAssertNil(VividPlaybackController.interruptionChange(type: nil, routeDisconnected: false))
        XCTAssertNil(VividPlaybackController.interruptionChange(type: 99, routeDisconnected: false))
    }

    func testARouteDisconnectedInterruptionIsReadAsItsOwnChange() {
        XCTAssertEqual(
            VividPlaybackController.audioSessionChange(for: interruption(.began, reason: .routeDisconnected)),
            .interruptionBeganForLostRoute
        )
        let began = AVAudioSession.InterruptionType.began.rawValue
        let ended = AVAudioSession.InterruptionType.ended.rawValue
        XCTAssertEqual(
            VividPlaybackController.interruptionChange(type: began, routeDisconnected: true),
            .interruptionBeganForLostRoute
        )
        XCTAssertEqual(VividPlaybackController.interruptionChange(type: began, routeDisconnected: false), .interruptionBegan)
        XCTAssertEqual(VividPlaybackController.interruptionChange(type: ended, routeDisconnected: true), .interruptionEnded)
    }

    func testOnlyLosingAPersonalOutputCounts() {
        let lost = AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        let personal: [AVAudioSession.Port] = [
            .headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .usbAudio, .carAudio,
        ]
        for port in personal {
            XCTAssertTrue(
                VividPlaybackController.isPersonalOutputLoss(reason: lost, previousOutputs: [port]), port.rawValue
            )
        }
        for port in [AVAudioSession.Port.airPlay, .HDMI, .builtInSpeaker, .builtInReceiver, .lineOut] {
            XCTAssertFalse(
                VividPlaybackController.isPersonalOutputLoss(reason: lost, previousOutputs: [port]), port.rawValue
            )
        }
        XCTAssertFalse(VividPlaybackController.isPersonalOutputLoss(reason: lost, previousOutputs: []))
        // Headphones arriving, or any other change while they are the route.
        for reason in [AVAudioSession.RouteChangeReason.newDeviceAvailable, .categoryChange, .override,
                       .routeConfigurationChange, .unknown] {
            XCTAssertFalse(VividPlaybackController.isPersonalOutputLoss(
                reason: reason.rawValue, previousOutputs: [.headphones]
            ), "\(reason.rawValue)")
        }
        XCTAssertFalse(VividPlaybackController.isPersonalOutputLoss(reason: nil, previousOutputs: [.headphones]))
        // A route change that doesn't say what the route was.
        XCTAssertNil(VividPlaybackController.audioSessionChange(for: Notification(
            name: AVAudioSession.routeChangeNotification, object: nil,
            userInfo: [AVAudioSessionRouteChangeReasonKey: lost]
        )))
    }

    // MARK: Interruptions

    func testAnInterruptionPausesAndOnlyPlayEndsTheHold() async throws {
        try await withLoadedController { controller, activations in
            for (round, shouldResume) in [true, false].enumerated() {
                // Through the notification centre, as the system posts it.
                NotificationCenter.default.post(self.interruption(.began))
                try await self.wait("The interruption pauses") { controller.engine.state == .paused }
                XCTAssertFalse(controller.shouldPlayWhenReady)
                XCTAssertTrue(controller.isLocallyHeld)
                XCTAssertTrue(controller.isPaused)

                NotificationCenter.default.post(self.interruption(.ended, shouldResume: shouldResume))
                try await self.settle()
                XCTAssertTrue(controller.isLocallyHeld, "The end of the interruption doesn't end the hold")
                XCTAssertFalse(controller.shouldPlayWhenReady, "shouldResume=\(shouldResume)")
                try await self.assertStaysPaused(controller, "shouldResume=\(shouldResume)")
                XCTAssertEqual(activations.value, round, "Only Play asks for the session")
                // Nor does a pause.
                controller.pause()
                XCTAssertTrue(controller.isLocallyHeld)

                controller.play()
                XCTAssertFalse(controller.isLocallyHeld)
                try await self.wait("Play starts it again") { controller.engine.state == .playing }
                XCTAssertTrue(controller.shouldPlayWhenReady)
                XCTAssertEqual(activations.value, round + 1)
            }
            // A Play with no interruption before it leaves the session alone.
            controller.pause()
            controller.play()
            try await self.wait("An ordinary Play") { controller.engine.state == .playing }
            XCTAssertEqual(activations.value, 2)
        }
    }

    func testARefusedSessionIsAskedForAgainOnTheNextPlay() async throws {
        try await withLoadedController { controller, activations in
            controller.audioSessionChanged(.interruptionBegan)
            try await self.wait("The interruption pauses") { controller.engine.state == .paused }
            // Play before the call has let the session go.
            activations.refusals = 1
            controller.play()
            try await self.wait("Play starts it anyway") { controller.engine.state == .playing }
            XCTAssertEqual(activations.value, 1)

            controller.pause()
            controller.play()
            try await self.wait("The next Play") { controller.engine.state == .playing }
            XCTAssertEqual(activations.value, 2, "The refused request is made again")

            controller.pause()
            controller.play()
            try await self.wait("A Play after the session was granted") { controller.engine.state == .playing }
            XCTAssertEqual(activations.value, 2, "Once granted, it isn't asked for again")
        }
    }

    func testPlayDuringAnInterruptionClearsTheHold() async throws {
        try await withLoadedController { controller, activations in
            controller.audioSessionChanged(.interruptionBegan)
            XCTAssertTrue(controller.isLocallyHeld)
            controller.play()
            XCTAssertFalse(controller.isLocallyHeld)
            try await self.wait("Play starts it again") { controller.engine.state == .playing }
            XCTAssertEqual(activations.value, 1)
            // The interruption ending afterwards changes nothing.
            controller.audioSessionChanged(.interruptionEnded)
            XCTAssertFalse(controller.isLocallyHeld)
            XCTAssertEqual(controller.engine.state, .playing)
        }
    }

    func testAnInterruptionWhilePausedHoldsOnlyUntilItEnds() async throws {
        try await withLoadedController(playing: false) { controller, activations in
            controller.audioSessionChanged(.interruptionBegan)
            XCTAssertTrue(controller.isLocallyHeld, "A Prism group mustn't start it under a call")
            XCTAssertFalse(controller.shouldPlayWhenReady)
            controller.audioSessionChanged(.interruptionEnded)
            XCTAssertFalse(controller.isLocallyHeld, "It paused nothing, so nothing is held once it ends")
            try await self.settle()
            try await self.assertStaysPaused(controller)
            XCTAssertEqual(activations.value, 0)

            controller.audioSessionChanged(.personalOutputLost)
            XCTAssertFalse(controller.isLocallyHeld, "Nothing was playing, so nothing is held")

            // Headphones lost during a call over a paused player hold until Play.
            controller.audioSessionChanged(.interruptionBegan)
            controller.audioSessionChanged(.personalOutputLost)
            controller.audioSessionChanged(.interruptionEnded)
            XCTAssertTrue(controller.isLocallyHeld)
            controller.play()
            XCTAssertFalse(controller.isLocallyHeld)
            try await self.wait("Play starts it") { controller.engine.state == .playing }
            XCTAssertEqual(activations.value, 1)
        }
    }

    func testARouteDisconnectedInterruptionSetsUpTheSessionRequestWithoutPausing() async throws {
        try await withLoadedController { controller, activations in
            // iOS posts this with the route change that follows.
            NotificationCenter.default.post(self.interruption(.began, reason: .routeDisconnected))
            try await self.settle()
            XCTAssertFalse(controller.isLocallyHeld)
            XCTAssertTrue(controller.shouldPlayWhenReady)
            XCTAssertEqual(controller.engine.state, .playing, "The route change does the pausing")

            controller.audioSessionChanged(.personalOutputLost)
            try await self.wait("Losing the headphones pauses") { controller.engine.state == .paused }
            XCTAssertTrue(controller.isLocallyHeld)
            XCTAssertEqual(activations.value, 0)

            controller.play()
            try await self.wait("Play starts it again") { controller.engine.state == .playing }
            XCTAssertEqual(activations.value, 1)
            // Once only.
            controller.pause()
            controller.play()
            try await self.wait("An ordinary Play") { controller.engine.state == .playing }
            XCTAssertEqual(activations.value, 1)
        }
    }

    func testARouteDisconnectedInterruptionAloneAsksForTheSessionOnTheNextPlay() async throws {
        try await withLoadedController { controller, activations in
            controller.audioSessionChanged(.interruptionBeganForLostRoute)
            XCTAssertFalse(controller.isLocallyHeld)
            XCTAssertTrue(controller.shouldPlayWhenReady)
            controller.pause()
            controller.play()
            try await self.wait("Play starts it again") { controller.engine.state == .playing }
            XCTAssertEqual(activations.value, 1)
        }
    }

    // MARK: Lost headphones

    func testLostHeadphonesPauseAndHoldUntilPlay() async throws {
        try await withLoadedController { controller, activations in
            controller.audioSessionChanged(.personalOutputLost)
            try await self.wait("Losing the headphones pauses") { controller.engine.state == .paused }
            XCTAssertFalse(controller.shouldPlayWhenReady)
            XCTAssertTrue(controller.isLocallyHeld)

            // Only Play clears it: not the end of an interruption or a pause.
            controller.audioSessionChanged(.interruptionEnded)
            XCTAssertTrue(controller.isLocallyHeld)
            controller.pause()
            XCTAssertTrue(controller.isLocallyHeld)
            try await self.settle()
            try await self.assertStaysPaused(controller)
            XCTAssertEqual(activations.value, 0)

            controller.play()
            XCTAssertFalse(controller.isLocallyHeld)
            try await self.wait("Play starts it again") { controller.engine.state == .playing }
            XCTAssertEqual(activations.value, 1, "Play asks for the session after a lost output")
        }
    }

    func testHeadphonesLostAroundAnInterruptionHoldUntilPlay() async throws {
        try await withLoadedController { controller, activations in
            for (round, lossFirst) in [true, false].enumerated() {
                controller.audioSessionChanged(lossFirst ? .personalOutputLost : .interruptionBegan)
                controller.audioSessionChanged(lossFirst ? .interruptionBegan : .personalOutputLost)
                try await self.wait("It pauses") { controller.engine.state == .paused }
                XCTAssertFalse(controller.shouldPlayWhenReady, "lossFirst=\(lossFirst)")

                controller.audioSessionChanged(.interruptionEnded)
                XCTAssertTrue(controller.isLocallyHeld, "The call ending mustn't play on the speaker")
                try await self.settle()
                XCTAssertTrue(controller.isLocallyHeld, "lossFirst=\(lossFirst)")
                try await self.assertStaysPaused(controller, "lossFirst=\(lossFirst)")

                controller.play()
                XCTAssertFalse(controller.isLocallyHeld)
                try await self.wait("Play starts it again") { controller.engine.state == .playing }
                XCTAssertEqual(activations.value, round + 1, "Once for each hold")
            }
        }
    }

    // MARK: Picture in Picture

    /// The window's Play and Pause, which go to the engine through the
    /// picture source without passing the controller's `play()` or `pause()`.
    private func pictureSource(of controller: VividPlaybackController) throws -> SampleBufferPiPSource {
        try XCTUnwrap(controller.engine.softwarePiPSource, "A video load offers its picture to Picture in Picture")
    }

    func testAPlayFromPictureInPictureClearsTheHold() async throws {
        try await withLoadedController(video: true) { controller, activations in
            let source = try self.pictureSource(of: controller)
            controller.audioSessionChanged(.personalOutputLost)
            try await self.wait("Losing the headphones pauses") { controller.engine.state == .paused }
            XCTAssertTrue(controller.isLocallyHeld)
            XCTAssertEqual(activations.value, 0)

            source.setPlaying(true)
            XCTAssertFalse(controller.isLocallyHeld, "The window's Play is the viewer's")
            XCTAssertEqual(activations.value, 1, "Asked for before the engine plays")
            XCTAssertEqual(activations.engineStates, [.paused], "Asked for before the engine plays")
            try await self.wait("The window's Play starts the engine") { controller.engine.state == .playing }
        }
    }

    func testAPlayFromPictureInPictureAsksForTheSessionAfterAnInterruption() async throws {
        try await withLoadedController(video: true) { controller, activations in
            let source = try self.pictureSource(of: controller)
            controller.audioSessionChanged(.interruptionBegan)
            controller.audioSessionChanged(.personalOutputLost)
            try await self.wait("The interruption pauses") { controller.engine.state == .paused }
            controller.audioSessionChanged(.interruptionEnded)
            XCTAssertTrue(controller.isLocallyHeld)
            XCTAssertEqual(activations.value, 0)

            source.setPlaying(true)
            XCTAssertFalse(controller.isLocallyHeld)
            XCTAssertEqual(activations.value, 1, "Asked for before the engine plays")
            XCTAssertEqual(activations.engineStates, [.paused], "Asked for before the engine plays")
            try await self.wait("The window's Play starts the engine") { controller.engine.state == .playing }

            // Once only: the next Play, from either place, leaves it alone.
            source.setPlaying(false)
            source.setPlaying(true)
            controller.pause()
            controller.play()
            try await self.wait("Play starts it again") { controller.engine.state == .playing }
            XCTAssertEqual(activations.value, 1)
        }
    }

    func testAnInterruptionPausesAndHoldsAfterAPlayFromPictureInPicture() async throws {
        try await withLoadedController(video: true) { controller, activations in
            let source = try self.pictureSource(of: controller)
            // Paused by the viewer, so the play intent is off when the window plays.
            controller.pause()
            try await self.wait("The pause lands") { controller.engine.state == .paused }
            source.setPlaying(true)
            try await self.wait("The window's Play starts the engine") { controller.engine.state == .playing }
            XCTAssertFalse(controller.shouldPlayWhenReady, "The window doesn't record the play intent")

            controller.audioSessionChanged(.interruptionBegan)
            try await self.wait("The interruption pauses") { controller.engine.state == .paused }
            XCTAssertTrue(controller.isLocallyHeld)
            XCTAssertFalse(controller.shouldPlayWhenReady)

            controller.audioSessionChanged(.interruptionEnded)
            try await self.settle()
            try await self.assertStaysPaused(controller)
            XCTAssertTrue(controller.isLocallyHeld, "The end of the interruption doesn't end the hold")
            XCTAssertEqual(activations.value, 0)

            source.setPlaying(true)
            XCTAssertFalse(controller.isLocallyHeld)
            XCTAssertEqual(activations.value, 1)
            try await self.wait("The window's Play starts the engine") { controller.engine.state == .playing }
        }
    }

    func testLostHeadphonesPauseAndHoldDuringASeekAfterAPlayFromPictureInPicture() async throws {
        try await withLoadedController(video: true) { controller, _ in
            let source = try self.pictureSource(of: controller)
            controller.pause()
            try await self.wait("The pause lands") { controller.engine.state == .paused }
            source.setPlaying(true)
            try await self.wait("The window's Play starts the engine") { controller.engine.state == .playing }

            // An immediate task runs the seek on this actor up to its first
            // wait, so the engine reports the seek before the next line, and
            // the headphones go in the same turn, before the seek can land.
            guard #available(iOS 26.0, tvOS 26.0, *) else {
                throw XCTSkip("Starting the seek in the same main-actor turn needs Task.immediate")
            }
            let seek = Task.immediate { @MainActor in await controller.engine.seek(to: 1) }
            XCTAssertEqual(controller.engine.state, .seeking)

            controller.audioSessionChanged(.personalOutputLost)
            XCTAssertTrue(controller.isLocallyHeld, "A seek doesn't hide that the window is playing")
            await seek.value
            try await self.wait("The seek lands paused") { controller.engine.state == .paused }
            try await self.settle()
            try await self.assertStaysPaused(controller, "Nothing plays on the speaker after the seek")
            XCTAssertTrue(controller.isLocallyHeld)
        }
    }

    func testAPauseFromPictureInPictureLeavesThePlayIntentAlone() async throws {
        try await withLoadedController(video: true) { controller, _ in
            let source = try self.pictureSource(of: controller)
            source.setPlaying(false)
            try await self.wait("The window's Pause reaches the engine") { controller.engine.state == .paused }
            XCTAssertTrue(controller.shouldPlayWhenReady, "As before: the window doesn't change the play intent")
            XCTAssertFalse(controller.isLocallyHeld)

            // After the window's Play and Pause with the play intent off,
            // nothing is playing, so lost headphones hold nothing.
            controller.pause()
            source.setPlaying(true)
            try await self.wait("The window's Play starts the engine") { controller.engine.state == .playing }
            source.setPlaying(false)
            try await self.wait("The window's Pause reaches the engine") { controller.engine.state == .paused }
            XCTAssertFalse(controller.shouldPlayWhenReady)
            controller.audioSessionChanged(.personalOutputLost)
            XCTAssertFalse(controller.isLocallyHeld)
        }
    }

    // MARK: What the engine reports

    /// Only the controller's Play and the window's Play end a hold. The
    /// engine is started and paused here directly, past both, to show that
    /// the states it then reports leave the hold as it is. This does not
    /// reproduce a report arriving late for an earlier Play.
    func testEngineStateReportsNeverEndAHold() async throws {
        try await withLoadedController { controller, _ in
            var reported: [PlaybackState] = []
            let reports = controller.engine.$state.sink { reported.append($0) }
            defer { reports.cancel() }

            controller.audioSessionChanged(.personalOutputLost)
            try await self.wait("Losing the headphones pauses") { controller.engine.state == .paused }
            XCTAssertTrue(controller.isLocallyHeld)
            reported.removeAll()

            controller.engine.play()
            try await self.wait("The engine reports playing") { reported.contains(.playing) }
            XCTAssertTrue(controller.isLocallyHeld, "A report of playing doesn't end a hold")
            controller.engine.pause()
            try await self.wait("The engine reports the pause") { reported.last == .paused }
            XCTAssertTrue(controller.isLocallyHeld, "Nor does a report of a pause")

            controller.play()
            XCTAssertFalse(controller.isLocallyHeld)
            try await self.wait("Play starts it again") { controller.engine.state == .playing }
        }
    }

    // MARK: Who acts

    func testAControllerWithoutACommittedLoadDoesNothing() throws {
        let controller = try VividPlaybackController()
        defer { controller.stop() }
        controller.audioSessionChanged(.interruptionBegan)
        controller.audioSessionChanged(.personalOutputLost)
        XCTAssertFalse(controller.isLocallyHeld)

        // Begun but not yet opened: the load in flight owns the start.
        let spec = try VividLoadSpec(directURL: URL(string: "https://example.invalid/video.mp4")!,
                                     headers: [:], startPosition: 0, audioOnly: false)
        _ = controller.beginLoad(spec, shouldPlayWhenReady: true)
        controller.audioSessionChanged(.interruptionBegan)
        controller.audioSessionChanged(.personalOutputLost)
        XCTAssertFalse(controller.isLocallyHeld)
        XCTAssertTrue(controller.shouldPlayWhenReady)
    }

    func testStoppingClearsTheHold() async throws {
        try await withLoadedController { controller, _ in
            controller.audioSessionChanged(.interruptionBegan)
            controller.stop()
            XCTAssertFalse(controller.isLocallyHeld)
        }
    }

    // MARK: Prism

    func testThePlayerShowsThePauseAndTellsPrismItIsHeld() async throws {
        let fixtures = VividPlaybackBoundaryTests()
        let file = try fixtures.embeddedMediaFixture(durationSeconds: 30)
        defer { try? FileManager.default.removeItem(at: file) }
        let model = try PlayerPolishFixture.make(in: self).model
        let controller: VividPlaybackController = model.vividPlaybackController
        let window = fixtures.playbackWindow(for: controller.engine)
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.setMuted(true)
        // Real media in the fixture's player, so its load is committed.
        let epoch = controller.beginLoad(try VividLoadSpec(offlineURL: file, startPosition: 0, audioOnly: true))
        model.activeVividLoadEpoch = epoch
        model.establishedVividLoadEpoch = epoch
        model.startedVividLoadEpoch = epoch
        try await controller.finishLoad(epoch)
        controller.play()
        try await wait("The player plays") { model.isPlaying && controller.engine.state == .playing }
        XCTAssertFalse(model.prismSnapshot.isLocallyHeld)

        controller.audioSessionChanged(.interruptionBegan)
        try await wait("The controls show the pause") { !model.isPlaying }
        XCTAssertTrue(model.prismSnapshot.isLocallyHeld)
        XCTAssertFalse(model.prismSnapshot.isPlaying)

        // The end of the interruption leaves it held, until the viewer's Play.
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertTrue(model.prismSnapshot.isLocallyHeld)
        try await settle()
        XCTAssertFalse(model.isPlaying)
        XCTAssertTrue(model.prismSnapshot.isLocallyHeld)

        model.togglePlayPause()
        XCTAssertFalse(model.prismSnapshot.isLocallyHeld)
        try await wait("Play starts it again") { model.isPlaying }
        // Lost headphones hold the same way.
        controller.audioSessionChanged(.personalOutputLost)
        try await wait("The controls show the pause") { !model.isPlaying }
        XCTAssertTrue(model.prismSnapshot.isLocallyHeld)
        model.togglePlayPause()
        XCTAssertFalse(model.prismSnapshot.isLocallyHeld)
        try await wait("Play starts it again") { model.isPlaying }
        XCTAssertNil(PrismCenter.shared.coordinator)
    }
}
