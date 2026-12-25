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

/// An ordinary pause (at the player, an AirPlay receiver or by leaving the
/// app), a scrub or a hold to seek puts off the automatic skips,
/// and a pause over the credits keeps Next Up's count where it is. Playback
/// holds (a call, lost headphones) are covered by `NextUpHoldTests`.
///
/// The fixture opens no media, so `isPlaying` stays as each test sets it and
/// only the play intent follows Play and Pause.
@MainActor
final class AutomaticSkipPauseTests: XCTestCase {
    private let intro = TimeRange(start: 60, end: 120)

    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    // MARK: Fixtures

    private func fixture(position: Double) throws -> PlayerPolishFixture.Fixture {
        let fixture = try PlayerPolishFixture.make(in: self, position: position)
        // A Play in these tests never asks the simulator for its audio session,
        // and Next Up never reaches a server.
        fixture.model.vividPlaybackController.activateAudioSession = { true }
        fixture.model.debugFreshLoadInterceptor = { _, _ in true }
        return fixture
    }

    /// A player inside the intro with its countdown running.
    private func playerCountingDownToSkipIntro() throws -> PlayerViewModel {
        let model = try fixture(position: 90).model
        model.settings.autoSkipIntro = true
        model.introRange = intro
        model.autoSkipIntroIfNeeded(at: 90)
        XCTAssertNotNil(model.pendingAutoSkipIntroKey)
        return model
    }

    /// A player over credits that opened Next Up, with its count running.
    private func playerCountingDownOverCredits() throws -> PlayerViewModel {
        let model = try fixture(position: 3_400).model
        model.creditsRange = TimeRange(start: 3_390, end: 3_598)
        model.updateNextUpPresentation(for: 3_400)
        XCTAssertEqual(model.nextUpPresentationSource, .credits)
        XCTAssertEqual(model.nextUpCountdownSeconds, PlayerViewModel.nextUpCountdownDefaultSeconds)
        return model
    }

    private func wait(
        _ what: String, seconds: Double = 8, file: StaticString = #filePath, line: UInt = #line,
        until condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }

    /// The count stays put across more than two of its seconds, then moves
    /// on after `play`.
    private func assertCountWaits(
        _ model: PlayerViewModel, _ label: String, pause: () -> Void, play: () -> Void
    ) async throws {
        pause()
        let paused = try XCTUnwrap(model.nextUpCountdownSeconds, label)
        try await Task.sleep(for: .milliseconds(2_300))
        XCTAssertEqual(model.nextUpCountdownSeconds, paused, label)
        XCTAssertNotNil(model.nextUpCountdownTask, label)
        XCTAssertFalse(model.nextUpAutoplayCancelled, label)

        play()
        try await wait("\(label): the count to carry on") { (model.nextUpCountdownSeconds ?? paused) < paused }
    }

    // MARK: Next Up over the credits

    func testPausingTheCreditsKeepsTheCountUntilPlay() async throws {
        let model = try playerCountingDownOverCredits()
        let controller: VividPlaybackController = model.vividPlaybackController
        try await assertCountWaits(
            model, "player, Lock Screen", pause: { controller.pause() }, play: { controller.play() }
        )
        try await assertCountWaits(
            model, "Prism group", pause: { model.prismApply(.pause) }, play: { model.prismApply(.play) }
        )
        model.cancelNextUpAutoPlay()
    }

    /// The Picture in Picture window, the Lock Screen and a remote can seek
    /// while Next Up is up.
    func testASeekBackOutOfTheCreditsStopsTheCountAndClosesNextUp() throws {
        let model = try playerCountingDownOverCredits()
        // A report just short of the marker isn't a seek.
        model.updateNextUpPresentation(for: 3_389.5)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertNotNil(model.nextUpCountdownTask)

        model.currentTime = 3_380
        model.updateNextUpPresentation(for: 3_380)
        XCTAssertFalse(model.showNextUpScreen)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertNil(model.nextUpCountdownSeconds)
        XCTAssertEqual(model.lastLoadRequest?.contentId, PlayerPolishFixture.contentId)

        // The credits open it again, with a count of its own.
        model.updateNextUpPresentation(for: 3_391)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertEqual(model.nextUpCountdownSeconds, PlayerViewModel.nextUpCountdownDefaultSeconds)
        model.cancelNextUpAutoPlay()
    }

    /// A seek can take longer to land than the count has left.
    func testTheCountWaitsWhileASeekBackLands() async throws {
        let model = try playerCountingDownOverCredits()
        try await assertCountWaits(
            model, "seek back", pause: { model.currentTime = 3_380 }, play: { model.currentTime = 3_400 }
        )
        model.cancelNextUpAutoPlay()
    }

    func testPausingTheCreditsInThePictureInPictureWindowKeepsTheCount() async throws {
        let model = try playerCountingDownOverCredits()
        let engine = model.vividPlaybackController.engine
        try await assertCountWaits(
            model, "Picture in Picture",
            pause: { engine.windowTransportRequested(playing: false) },
            play: { engine.windowTransportRequested(playing: true) }
        )
        model.cancelNextUpAutoPlay()
    }

    #if os(iOS)
    /// The receiver's own remote pauses and plays without changing the play
    /// intent.
    func testPausingAtTheAirPlayReceiverKeepsTheCountUntilItPlays() async throws {
        let model = try playerCountingDownOverCredits()
        let controller: VividPlaybackController = model.vividPlaybackController
        controller.debugCommitAirPlayReceiver(at: 3_400)
        controller.debugSetAirPlayReceiverStatus(.playing)
        try await assertCountWaits(
            model, "receiver",
            pause: { controller.debugSetAirPlayReceiverStatus(.paused) },
            play: { controller.debugSetAirPlayReceiverStatus(.playing) }
        )
        XCTAssertTrue(controller.shouldPlayWhenReady)
        model.cancelNextUpAutoPlay()
    }

    func testAReceiverStartingOrBufferingDoesNotStopTheCount() async throws {
        let model = try playerCountingDownOverCredits()
        let controller: VividPlaybackController = model.vividPlaybackController
        controller.debugCommitAirPlayReceiver(at: 3_400)
        // Not started yet: the receiver has no player to be paused.
        XCTAssertTrue(controller.isPaused)
        XCTAssertTrue(controller.isPlaybackWanted)
        try await wait("the count to carry on while the receiver starts") {
            (model.nextUpCountdownSeconds ?? .max) < PlayerViewModel.nextUpCountdownDefaultSeconds
        }

        controller.debugSetAirPlayReceiverStatus(.waitingToPlayAtSpecifiedRate)
        let buffering = try XCTUnwrap(model.nextUpCountdownSeconds)
        try await wait("the count to carry on while it buffers") {
            (model.nextUpCountdownSeconds ?? .max) < buffering
        }
        model.cancelNextUpAutoPlay()
    }

    func testPausingAtTheAirPlayReceiverStopsTheIntroCountdown() async throws {
        let model = try playerCountingDownToSkipIntro()
        let controller: VividPlaybackController = model.vividPlaybackController
        controller.debugCommitAirPlayReceiver(at: 90)
        controller.debugSetAirPlayReceiverStatus(.paused)
        try await wait("the countdown to stop") { model.pendingAutoSkipIntroKey == nil }
        XCTAssertNil(model.autoSkippedIntroKey)

        controller.debugSetAirPlayReceiverStatus(.playing)
        model.autoSkipIntroIfNeeded(at: 90)
        XCTAssertNotNil(model.pendingAutoSkipIntroKey)
        model.cancelIntroAutoSkip()
    }

    func testLeavingTheAppWithBackgroundPlaybackOffKeepsTheCountUntilPlay() async throws {
        let model = try playerCountingDownOverCredits()
        let controller: VividPlaybackController = model.vividPlaybackController
        controller.engine.backgroundPlaybackEnabled = false
        controller.engine.debugMarkSessionReady()
        try await assertCountWaits(
            model, "left the app", pause: { controller.engine.pauseForBackground() }, play: { controller.play() }
        )
        model.cancelNextUpAutoPlay()
    }

    func testLeavingTheAppKeepsThePlayIntentOfALoadStillOpening() throws {
        let controller: VividPlaybackController = try fixture(position: 1_200).model.vividPlaybackController
        controller.engine.backgroundPlaybackEnabled = false
        XCTAssertFalse(controller.engine.isSessionReady)
        controller.engine.pauseForBackground()
        XCTAssertTrue(controller.shouldPlayWhenReady)
        XCTAssertFalse(controller.engine.debugWantsPlay)
    }

    /// Choosing a receiver and leaving straight away still plays there.
    func testLeavingTheAppWhileAReceiverIsTriedKeepsThePlayIntent() throws {
        let controller: VividPlaybackController = try fixture(position: 1_200).model.vividPlaybackController
        controller.engine.backgroundPlaybackEnabled = false
        controller.engine.debugMarkSessionReady()
        controller.debugTryAirPlayReceiver()
        XCTAssertTrue(controller.airPlayHandOffOwnsOutputRoute)
        XCTAssertFalse(controller.isAirPlayHandOffEngaged)
        controller.engine.pauseForBackground()
        XCTAssertTrue(controller.shouldPlayWhenReady)
        XCTAssertFalse(controller.isPlaybackWanted, "no count or skip runs meanwhile")
        XCTAssertFalse(controller.engine.debugWantsPlay)

        // No receiver took it, so it's a pause like any other on leaving.
        controller.debugEndAirPlayReceiverTry()
        XCTAssertFalse(controller.airPlayHandOffOwnsOutputRoute)
        XCTAssertFalse(controller.shouldPlayWhenReady)
    }

    func testAReceiverStreamTheServerRefusesLeavesTheTitlePaused() throws {
        for leaves in [true, false] {
            let controller: VividPlaybackController = try fixture(position: 1_200).model.vividPlaybackController
            controller.engine.backgroundPlaybackEnabled = false
            controller.engine.debugMarkSessionReady()
            controller.debugTryAirPlayReceiver()
            if leaves { controller.engine.pauseForBackground() }
            controller.debugRefuseAirPlayReceiverStream(at: 1_200)
            XCTAssertFalse(controller.isAirPlayHandOffEngaged)
            XCTAssertEqual(controller.shouldPlayWhenReady, !leaves)
        }
    }

    func testAReceiverTryThatEndsLeavesAPlayingTitleAlone() throws {
        let controller: VividPlaybackController = try fixture(position: 1_200).model.vividPlaybackController
        controller.debugTryAirPlayReceiver()
        controller.debugEndAirPlayReceiverTry()
        XCTAssertTrue(controller.shouldPlayWhenReady)
    }
    #endif

    func testBufferingDoesNotStopTheCreditsCount() async throws {
        let model = try playerCountingDownOverCredits()
        model.isBuffering = true
        model.isPlaying = false
        try await wait("the count to carry on") {
            (model.nextUpCountdownSeconds ?? .max) < PlayerViewModel.nextUpCountdownDefaultSeconds
        }
        model.cancelNextUpAutoPlay()
    }

    func testTheCountAfterTheEndRunsWithNothingPlaying() async throws {
        let ended = try fixture(position: 3_597)
        let model = ended.model
        model.handleVividEvent(.init(epoch: ended.epoch, event: .ended))
        XCTAssertTrue(model.nextUpScreenVideoEnded)
        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)
        try await wait("the count to run") {
            (model.nextUpCountdownSeconds ?? .max) < PlayerViewModel.nextUpCountdownDefaultSeconds
        }
        model.cancelNextUpAutoPlay()
    }

    func testAHoldOverPausedCreditsStillEndsTheCount() async throws {
        let model = try playerCountingDownOverCredits()
        model.vividPlaybackController.pause()
        VividPlaybackHold.shared.interruptionBegan()
        VividPlaybackHold.shared.interruptionEnded()
        try await wait("the count to stop") { model.nextUpCountdownTask == nil }

        model.vividPlaybackController.play()
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertNil(model.nextUpCountdownSeconds)
    }

    // MARK: The automatic intro skip

    func testPausingStopsTheIntroCountdownUntilPlaybackCarriesOn() async throws {
        let model = try playerCountingDownToSkipIntro()
        model.vividPlaybackController.pause()
        try await wait("the countdown to stop") { model.pendingAutoSkipIntroKey == nil }
        XCTAssertNil(model.introAutoSkipCountdownSeconds)
        XCTAssertNil(model.autoSkippedIntroKey)
        XCTAssertEqual(model.currentTime, 90)

        // Still paused, so a late time report starts nothing.
        model.autoSkipIntroIfNeeded(at: 90)
        XCTAssertNil(model.pendingAutoSkipIntroKey)

        model.vividPlaybackController.play()
        model.autoSkipIntroIfNeeded(at: 90)
        XCTAssertEqual(model.introAutoSkipCountdownSeconds, PlayerViewModel.introAutoSkipCountdownDefaultSeconds)
        model.cancelIntroAutoSkip()
    }

    func testAScrubHeldAcrossTheIntroCountdownKeepsItsTime() async throws {
        let model = try playerCountingDownToSkipIntro()
        model.beginScrub(fraction: 0.5)
        // No time report arrives, so the countdown itself has to notice.
        try await wait("the countdown to stop") { model.pendingAutoSkipIntroKey == nil }
        XCTAssertNil(model.autoSkippedIntroKey)
        XCTAssertTrue(model.isScrubbing)

        model.endScrub()
        XCTAssertEqual(model.currentTime, PlayerPolishFixture.duration / 2)
    }

    func testHoldingToSeekStopsTheIntroCountdown() throws {
        let model = try playerCountingDownToSkipIntro()
        model.beginHoldSeek(forward: true)
        model.autoSkipIntroIfNeeded(at: 90)
        XCTAssertNil(model.pendingAutoSkipIntroKey)
        XCTAssertNil(model.introAutoSkipCountdownSeconds)
        XCTAssertTrue(model.isHoldSeeking)

        model.cancelHoldSeek()
        model.autoSkipIntroIfNeeded(at: 90)
        XCTAssertNotNil(model.pendingAutoSkipIntroKey)
        model.cancelIntroAutoSkip()
    }

    func testTheManualIntroSkipStillWorksWhilePaused() throws {
        let model = try playerCountingDownToSkipIntro()
        model.vividPlaybackController.pause()
        model.skipIntro()
        XCTAssertEqual(model.currentTime, intro.end)
        XCTAssertEqual(model.autoSkippedIntroKey, model.currentIntroSkipKey(for: intro))
    }

    // MARK: The automatic credits skip

    func testTheAutomaticCreditsSkipWaitsForAPauseAndAScrubToEnd() throws {
        let model = try fixture(position: 3_350).model
        model.settings.autoSkipCredits = true
        // Credits with nothing after them, so they skip rather than open Next Up.
        model.nextUpEpisode = nil
        let credits = TimeRange(start: 3_300, end: 3_400)
        model.creditsRange = credits

        model.vividPlaybackController.pause()
        model.autoSkipCreditsIfNeeded(at: 3_350)
        XCTAssertNil(model.autoSkippedCreditsKey)
        XCTAssertEqual(model.currentTime, 3_350)

        model.vividPlaybackController.play()
        model.beginScrub(fraction: 0.5)
        model.autoSkipCreditsIfNeeded(at: 3_350)
        XCTAssertNil(model.autoSkippedCreditsKey)
        XCTAssertTrue(model.isScrubbing)

        model.cancelScrub()
        model.autoSkipCreditsIfNeeded(at: 3_350)
        XCTAssertEqual(model.autoSkippedCreditsKey, model.currentCreditsSkipKey(for: credits))
        XCTAssertEqual(model.currentTime, credits.end)
    }
}
