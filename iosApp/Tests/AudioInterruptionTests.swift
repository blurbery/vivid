// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import AVFoundation
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A call, Siri, an alarm or lost headphones pause the player through its
/// ordinary pause, and only the viewer's Play starts it again or ends the
/// hold that pause left.
@MainActor
final class AudioInterruptionTests: XCTestCase {
    // MARK: Fixtures

    // The hold is the app's, so one a test left behind would hold every
    // test after it.
    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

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
        _ type: AVAudioSession.InterruptionType, shouldResume: Bool = false
    ) -> Notification {
        PlaybackHoldFixture.interruption(type, shouldResume: shouldResume)
    }

    #if os(iOS)
    /// An interruption's reason is only read on iPhone and iPad.
    private func interruption(
        _ type: AVAudioSession.InterruptionType, reason: AVAudioSession.InterruptionReason
    ) -> Notification {
        PlaybackHoldFixture.interruption(type, reason: reason)
    }
    #endif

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
        let file = try PlaybackHoldFixture.audioFile(seconds: 30)
        defer { try? FileManager.default.removeItem(at: file) }
        let controller = try VividPlaybackController()
        let window = PlaybackHoldFixture.window(for: controller.engine)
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

    /// A pause a few milliseconds after a Play, as these tests make, can read
    /// `playing` again for a moment, when the engine's word on the Play comes
    /// in behind it.
    private func letThePauseSettle(_ controller: VividPlaybackController) async throws {
        try await settle()
        try await wait("The pause settles") { controller.engine.state == .paused }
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
        #if os(iOS)
        XCTAssertEqual(
            VividPlaybackController.audioSessionChange(for: interruption(.began, reason: .default)),
            .interruptionBegan
        )
        #endif
        XCTAssertEqual(VividPlaybackController.audioSessionChange(for: interruption(.ended)), .interruptionEnded)
        XCTAssertEqual(
            VividPlaybackController.audioSessionChange(for: interruption(.ended, shouldResume: true)),
            .interruptionEnded
        )
        XCTAssertNil(VividPlaybackController.interruptionChange(type: nil, routeDisconnected: false))
        XCTAssertNil(VividPlaybackController.interruptionChange(type: 99, routeDisconnected: false))
    }

    func testARouteDisconnectedInterruptionIsReadAsItsOwnChange() {
        #if os(iOS)
        XCTAssertEqual(
            VividPlaybackController.audioSessionChange(for: interruption(.began, reason: .routeDisconnected)),
            .interruptionBeganForLostRoute
        )
        #endif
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
                // The end has been handled once the hold no longer counts
                // the interruption; time alone wouldn't show that.
                try await self.wait("The end of the interruption reaches the hold") {
                    !VividPlaybackHold.shared.audioInterrupted
                }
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

    /// The latest-playback record hears of the interruption from the system's
    /// notification and of the hold from the controller.
    func testAnInterruptionAndItsHoldReachTheLatestPlaybackRecord() async throws {
        try XCTSkipUnless(PlaybackSessionRecorder.isEnabled)
        try await withLoadedController { controller, _ in
            let recorder = PlaybackSessionRecorder.shared
            XCTAssertTrue(recorder.isRecording)
            #if os(iOS)
            NotificationCenter.default.post(self.interruption(.began, reason: .default))
            #else
            NotificationCenter.default.post(self.interruption(.began))
            #endif
            try await self.wait("The interruption pauses") { controller.engine.state == .paused }
            NotificationCenter.default.post(self.interruption(.ended, shouldResume: true))
            try await self.wait("The record has the interruption") { recorder.latest()?.totals.interruptionsEnded == 1 }
            var totals = try XCTUnwrap(recorder.latest()?.totals)
            XCTAssertEqual(totals.interruptionsBegan, 1)
            XCTAssertEqual(totals.interruptionsEndedShouldResume, 1)
            #if os(iOS)
            XCTAssertEqual(totals.interruptionReasons, ["default": 1])
            #endif
            XCTAssertEqual(totals.localHolds, ["interruption": 1])
            XCTAssertNil(totals.localHoldEnds, "The end of the interruption doesn't end a hold that paused")

            controller.play()
            totals = try XCTUnwrap(recorder.latest()?.totals)
            XCTAssertEqual(totals.localHoldEnds, ["play": 1])
            XCTAssertEqual(totals.recentLocalHolds?.count, 1)
            XCTAssertTrue(totals.recentLocalHolds?.first?.hasPrefix("interruption>play ") == true)

            // Over a paused player the hold lasts only as long as the interruption.
            controller.pause()
            controller.audioSessionChanged(.interruptionBegan)
            controller.audioSessionChanged(.interruptionEnded)
            controller.play()
            totals = try XCTUnwrap(recorder.latest()?.totals)
            XCTAssertEqual(totals.localHolds, ["interruption": 1, "interruption_while_paused": 1])
            XCTAssertEqual(totals.localHoldEnds, ["play": 1, "interruption_ended": 1])

            // Headphones lost during a call are part of the call's hold: it
            // is counted once, and only Play ends it.
            controller.audioSessionChanged(.interruptionBegan)
            controller.audioSessionChanged(.personalOutputLost)
            controller.audioSessionChanged(.interruptionEnded)
            totals = try XCTUnwrap(recorder.latest()?.totals)
            XCTAssertEqual(totals.localHolds, ["interruption": 2, "interruption_while_paused": 1])
            XCTAssertEqual(totals.localHoldEnds, ["play": 1, "interruption_ended": 1])
            controller.play()
            totals = try XCTUnwrap(recorder.latest()?.totals)
            XCTAssertEqual(totals.localHoldEnds, ["play": 2, "interruption_ended": 1])

            // The same over a paused player keeps the hold the call began.
            controller.pause()
            controller.audioSessionChanged(.interruptionBegan)
            controller.audioSessionChanged(.personalOutputLost)
            controller.audioSessionChanged(.interruptionEnded)
            totals = try XCTUnwrap(recorder.latest()?.totals)
            XCTAssertEqual(totals.localHolds, ["interruption": 2, "interruption_while_paused": 2])
            XCTAssertEqual(totals.localHoldEnds, ["play": 2, "interruption_ended": 1])
            controller.play()
            totals = try XCTUnwrap(recorder.latest()?.totals)
            XCTAssertEqual(totals.localHoldEnds, ["play": 3, "interruption_ended": 1])
            XCTAssertTrue(totals.recentLocalHolds?.last?.hasPrefix("interruption_while_paused>play ") == true)

            // Headphones lost over a paused player hold nothing.
            controller.pause()
            controller.audioSessionChanged(.personalOutputLost)
            totals = try XCTUnwrap(recorder.latest()?.totals)
            XCTAssertEqual(totals.localHolds, ["interruption": 2, "interruption_while_paused": 2])
            XCTAssertEqual(totals.recentLocalHolds?.count, 4)
        }
    }

    /// A hold can outlast the record it began in: a load of a different
    /// source starts a new record while the controller still holds the
    /// player. The new record doesn't begin that hold again.
    func testAHoldCarriedIntoANewRecordIsNotBegunAgain() async throws {
        try XCTSkipUnless(PlaybackSessionRecorder.isEnabled)
        try await withLoadedController { controller, _ in
            let recorder = PlaybackSessionRecorder.shared
            controller.audioSessionChanged(.interruptionBegan)
            XCTAssertTrue(controller.isLocallyHeld)
            XCTAssertEqual(recorder.latest()?.totals.localHolds, ["interruption": 1])

            // What the engine does when it loads a different source.
            recorder.end(reason: "replaced")
            recorder.begin(matchContentEnabled: false)
            XCTAssertTrue(recorder.isRecording)
            XCTAssertTrue(controller.isLocallyHeld)
            XCTAssertNil(recorder.latest()?.totals.localHolds)

            // Lost headphones and a second interruption find the player held.
            controller.audioSessionChanged(.personalOutputLost)
            controller.audioSessionChanged(.interruptionBegan)
            XCTAssertNil(recorder.latest()?.totals.localHolds, "The carried hold isn't begun in the new record")
            controller.audioSessionChanged(.interruptionEnded)
            controller.play()
            XCTAssertFalse(controller.isLocallyHeld)
            var totals = try XCTUnwrap(recorder.latest()?.totals)
            XCTAssertNil(totals.localHolds)
            XCTAssertNil(totals.localHoldEnds, "Its end isn't in the new record either")
            XCTAssertNil(totals.recentLocalHolds)

            // A hold that begins in the new record is counted as usual.
            controller.audioSessionChanged(.personalOutputLost)
            totals = try XCTUnwrap(recorder.latest()?.totals)
            XCTAssertEqual(totals.localHolds, ["output_lost": 1])
            controller.play()
            totals = try XCTUnwrap(recorder.latest()?.totals)
            XCTAssertEqual(totals.localHoldEnds, ["play": 1])
        }
    }

    /// The other side of a carried hold: a replacement load that would
    /// have played opens with the play intent off, as the hold is still in
    /// place. Another interruption then pauses nothing, so the new record
    /// counts no hold, and Play there ends the one it never saw begin.
    func testAnAutomaticLoadUnderACarriedHoldStaysPausedAndIsNotCountedAgain() async throws {
        try XCTSkipUnless(PlaybackSessionRecorder.isEnabled)
        let next = try PlaybackHoldFixture.audioFile(seconds: 30)
        defer { try? FileManager.default.removeItem(at: next) }
        try await withLoadedController { controller, _ in
            let recorder = PlaybackSessionRecorder.shared
            controller.audioSessionChanged(.interruptionBegan)
            XCTAssertTrue(controller.isLocallyHeld)
            XCTAssertFalse(controller.shouldPlayWhenReady)
            XCTAssertEqual(recorder.latest()?.totals.localHolds, ["interruption": 1])

            // A different source: the engine ends the record and begins another.
            let epoch = controller.beginLoad(
                try VividLoadSpec(offlineURL: next, startPosition: 0, audioOnly: true), shouldPlayWhenReady: true)
            try await controller.finishLoad(epoch)
            XCTAssertTrue(recorder.isRecording)
            XCTAssertTrue(controller.isLocallyHeld, "The load doesn't end the hold")
            XCTAssertFalse(controller.shouldPlayWhenReady, "A load nobody asked for stays paused under a hold")
            XCTAssertNil(recorder.latest()?.totals.localHolds)

            controller.audioSessionChanged(.interruptionBegan)
            XCTAssertNil(recorder.latest()?.totals.localHolds, "Nothing was playing, and the hold isn't new")

            controller.play()
            XCTAssertFalse(controller.isLocallyHeld)
            XCTAssertNil(recorder.latest()?.totals.localHoldEnds, "Its end isn't in the new record either")
            try await self.wait("Play starts the new load") { controller.engine.state == .playing }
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

    #if os(iOS)
    func testARouteDisconnectedInterruptionSetsUpTheSessionRequestWithoutPausing() async throws {
        try await withLoadedController { controller, activations in
            // iOS posts this with the route change that follows.
            NotificationCenter.default.post(self.interruption(.began, reason: .routeDisconnected))
            // Handled once the hold has set up the session request: still
            // playing is also how things stood before it arrived.
            try await self.wait("The interruption reaches the hold") {
                VividPlaybackHold.shared.needsAudioSessionActivation
            }
            XCTAssertTrue(VividPlaybackHold.shared.awaitsLostRouteInterruptionEnd)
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
    #endif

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

    #if os(iOS)
    /// The window's Play and Pause, which reach the controller's `play()`
    /// and `pause()` through the picture source.
    private func pictureSource(of controller: VividPlaybackController) throws -> SampleBufferPiPSource {
        try XCTUnwrap(controller.engine.softwarePiPSource, "A video load offers its picture to Picture in Picture")
    }

    func testAPlayFromPictureInPictureClearsTheHold() async throws {
        try await withLoadedController(video: true) { controller, activations in
            let source = try self.pictureSource(of: controller)
            controller.audioSessionChanged(.personalOutputLost)
            try await self.wait("Losing the headphones pauses") { controller.engine.state == .paused }
            try await self.letThePauseSettle(controller)
            XCTAssertTrue(controller.isLocallyHeld)
            XCTAssertEqual(activations.value, 0)

            source.setPlaying(true)
            XCTAssertFalse(controller.isLocallyHeld, "The window's Play is the viewer's")
            XCTAssertTrue(controller.shouldPlayWhenReady, "And the play intent follows it")
            try await self.wait("The window's Play starts the engine") { controller.engine.state == .playing }
            XCTAssertEqual(activations.value, 1)
            XCTAssertEqual(activations.engineStates, [.paused], "Asked for before the engine plays")
        }
    }

    func testAPlayFromPictureInPictureAsksForTheSessionAfterAnInterruption() async throws {
        try await withLoadedController(video: true) { controller, activations in
            let source = try self.pictureSource(of: controller)
            controller.audioSessionChanged(.interruptionBegan)
            controller.audioSessionChanged(.personalOutputLost)
            try await self.wait("The interruption pauses") { controller.engine.state == .paused }
            try await self.letThePauseSettle(controller)
            controller.audioSessionChanged(.interruptionEnded)
            XCTAssertTrue(controller.isLocallyHeld)
            XCTAssertEqual(activations.value, 0)

            source.setPlaying(true)
            XCTAssertFalse(controller.isLocallyHeld)
            try await self.wait("The window's Play starts the engine") { controller.engine.state == .playing }
            XCTAssertEqual(activations.value, 1)
            XCTAssertEqual(activations.engineStates, [.paused], "Asked for before the engine plays")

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
            XCTAssertTrue(controller.shouldPlayWhenReady, "The window's Play sets the play intent")
            try await self.wait("The window's Play starts the engine") { controller.engine.state == .playing }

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
            try await self.wait("The window's Play starts the engine") { controller.engine.state == .playing }
            XCTAssertEqual(activations.value, 1)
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

    /// The window's Pause is the viewer's, like the player's own: the play
    /// intent goes off with it, so an interruption over it holds only until
    /// it ends, and lost headphones hold nothing.
    func testAPauseFromPictureInPictureClearsThePlayIntent() async throws {
        try await withLoadedController(video: true) { controller, _ in
            let source = try self.pictureSource(of: controller)
            source.setPlaying(false)
            XCTAssertFalse(controller.shouldPlayWhenReady, "The window's Pause is a Pause")
            try await self.wait("The window's Pause reaches the engine") { controller.engine.state == .paused }
            XCTAssertFalse(controller.isLocallyHeld)

            controller.audioSessionChanged(.interruptionBegan)
            XCTAssertTrue(controller.isLocallyHeld)
            controller.audioSessionChanged(.interruptionEnded)
            XCTAssertFalse(controller.isLocallyHeld, "It paused nothing, so nothing is held once it ends")

            // After the window's Play and Pause nothing is playing either.
            source.setPlaying(true)
            try await self.wait("The window's Play starts the engine") { controller.engine.state == .playing }
            source.setPlaying(false)
            try await self.wait("The window's Pause reaches the engine") { controller.engine.state == .paused }
            XCTAssertFalse(controller.shouldPlayWhenReady)
            controller.audioSessionChanged(.personalOutputLost)
            XCTAssertFalse(controller.isLocallyHeld)
        }
    }
    #endif

    // MARK: What the engine reports

    /// Only the viewer's Play ends a hold: the controller's, which the
    /// window's goes through too. The engine is started and paused here
    /// directly, past the controller, to show that the states it then
    /// reports leave the hold as it is. This does not reproduce a report
    /// arriving late for an earlier Play.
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

    func testAPlayerWithNothingCommittedIsHeldForACallAndForLostHeadphones() throws {
        let controller = try VividPlaybackController()
        defer { controller.stop() }
        // Headphones lost while an open player still prepares its title
        // hold it until the viewer's Play, so it doesn't start on the
        // speaker.
        controller.audioSessionChanged(.personalOutputLost)
        XCTAssertTrue(controller.isLocallyHeld)
        XCTAssertFalse(controller.permitsAutomaticPlay)
        VividPlaybackHold.shared.end()

        // A call holds an open player even between loads, until it ends.
        controller.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(controller.isLocallyHeld)
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(controller.isLocallyHeld)

        // Begun but not yet opened: what it opens waits for the call.
        let spec = try VividLoadSpec(directURL: URL(string: "https://example.invalid/video.mp4")!,
                                     headers: [:], startPosition: 0, audioOnly: false)
        _ = controller.beginLoad(spec, shouldPlayWhenReady: true)
        controller.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(controller.isLocallyHeld)
        XCTAssertFalse(controller.permitsAutomaticPlay)
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(controller.isLocallyHeld, "Nothing was paused for it, so it ends with the call")

        // Headphones lost over the load still opening: it was armed to play,
        // and stays paused until the viewer's Play.
        XCTAssertTrue(controller.shouldPlayWhenReady)
        controller.audioSessionChanged(.personalOutputLost)
        XCTAssertTrue(controller.isLocallyHeld)
        XCTAssertFalse(controller.play(origin: .automatic), "What the load opens doesn't start by itself")
        controller.audioSessionChanged(.interruptionBegan)
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertTrue(controller.isLocallyHeld, "Unlike a call's, this hold doesn't end by itself")
    }


    /// The hold is the app's, not one player's: a player that is stopped,
    /// for a reload or for the player that replaces it, leaves it in place.
    func testStoppingKeepsTheHold() async throws {
        try await withLoadedController { controller, _ in
            controller.audioSessionChanged(.interruptionBegan)
            controller.stop()
            XCTAssertTrue(controller.isLocallyHeld)
            XCTAssertFalse(controller.shouldPlayWhenReady)
            XCTAssertFalse(controller.permitsAutomaticPlay)
        }
    }

    // MARK: Prism

    func testThePlayerShowsThePauseAndTellsPrismItIsHeld() async throws {
        let file = try PlaybackHoldFixture.audioFile(seconds: 30)
        defer { try? FileManager.default.removeItem(at: file) }
        let model = try PlayerPolishFixture.make(in: self).model
        let controller: VividPlaybackController = model.vividPlaybackController
        let window = PlaybackHoldFixture.window(for: controller.engine)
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
