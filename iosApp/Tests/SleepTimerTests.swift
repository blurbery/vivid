// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The sleep timer on its own, and what the player does with it: a timed
/// choice pauses and stops Next Up's countdown, and End of Episode lets the
/// episode finish without playing the next one.
@MainActor
final class SleepTimerTests: XCTestCase {
    // MARK: The timer

    func testTimedChoiceCountsDownThenFiresOnce() async {
        let timer = SleepTimer(tick: .milliseconds(1))
        var fired = 0
        timer.configure { fired += 1 }

        timer.start(minutes: 1)
        XCTAssertEqual(timer.choice, .minutes(1))
        XCTAssertTrue(timer.isActive)
        XCTAssertFalse(timer.stopsAtEndOfItem)
        XCTAssertEqual(timer.remainingSeconds, 60)

        await waitUntil { fired > 0 }
        XCTAssertEqual(fired, 1)
        XCTAssertEqual(timer.choice, .off)
        XCTAssertFalse(timer.isActive)
        XCTAssertEqual(timer.remainingSeconds, 0)

        // Nothing is left running to fire again.
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(fired, 1)
    }

    func testCancelStopsTheCountdownWithoutFiring() async {
        let timer = SleepTimer(tick: .milliseconds(1))
        var fired = 0
        timer.configure { fired += 1 }

        timer.start(minutes: 1)
        timer.cancel()
        XCTAssertEqual(timer.choice, .off)
        XCTAssertEqual(timer.remainingSeconds, 0)

        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(fired, 0)
    }

    func testANewChoiceReplacesTheRunningOne() async {
        let timer = SleepTimer(tick: .milliseconds(1))
        var fired = 0
        timer.configure { fired += 1 }

        timer.start(minutes: 60)
        timer.set(.minutes(1))
        XCTAssertEqual(timer.choice, .minutes(1))
        XCTAssertEqual(timer.remainingSeconds, 60)

        await waitUntil { fired > 0 }
        // Only the replacement fires; the hour that was replaced never does.
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(fired, 1)
        XCTAssertEqual(timer.choice, .off)
    }

    func testZeroOrNegativeMinutesOnlyCancel() {
        let timer = SleepTimer()
        timer.start(minutes: 30)
        timer.start(minutes: 0)
        XCTAssertEqual(timer.choice, .off)
        timer.start(minutes: -5)
        XCTAssertEqual(timer.choice, .off)
        XCTAssertEqual(timer.remainingSeconds, 0)
    }

    func testEndOfEpisodeHasNoClockAndEndsWithTheItem() async {
        let timer = SleepTimer(tick: .milliseconds(1))
        var fired = 0
        timer.configure { fired += 1 }

        timer.start(minutes: 1)
        timer.set(.endOfEpisode)
        XCTAssertEqual(timer.choice, .endOfEpisode)
        XCTAssertTrue(timer.isActive)
        XCTAssertTrue(timer.stopsAtEndOfItem)
        XCTAssertEqual(timer.remainingSeconds, 0)

        // The countdown it replaced never fires.
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(fired, 0)
        XCTAssertEqual(timer.choice, .endOfEpisode)

        XCTAssertTrue(timer.itemEnded())
        XCTAssertEqual(timer.choice, .off)
        XCTAssertFalse(timer.itemEnded())
    }

    func testATimedChoiceCarriesOnPastTheEndOfAnItem() {
        let timer = SleepTimer()
        timer.start(minutes: 30)
        XCTAssertFalse(timer.itemEnded())
        XCTAssertEqual(timer.choice, .minutes(30))
        XCTAssertEqual(timer.remainingSeconds, 1_800)
        timer.cancel()
    }

    func testChoiceIDsRoundTrip() {
        let choices: [SleepTimer.Choice] = [.off, .minutes(15), .minutes(60), .endOfEpisode]
        for choice in choices {
            XCTAssertEqual(SleepTimerText.choice(id: SleepTimerText.id(choice)), choice)
        }
        XCTAssertNil(SleepTimerText.choice(id: "0"))
        XCTAssertNil(SleepTimerText.choice(id: "-15"))
        XCTAssertNil(SleepTimerText.choice(id: "soon"))
        XCTAssertEqual(SleepTimerText.label(.minutes(45)), "45 min")
        XCTAssertEqual(SleepTimerText.label(.endOfEpisode), "End of Episode")
    }

    // MARK: The player's choices

    func testChoicesOfferEndOfEpisodeOnlyForAnEpisode() throws {
        let timed: [SleepTimer.Choice] = [.off, .minutes(15), .minutes(30), .minutes(45), .minutes(60)]

        let episode = try PlayerPolishFixture.make(in: self).model
        XCTAssertEqual(episode.sleepTimerChoices, timed + [.endOfEpisode, .episodes(2), .episodes(3)])

        let movie = try PlayerPolishFixture.make(in: self).model
        movie.currentWatchDetail = try PlayerPolishFixture.watchDetail(type: "movie")
        XCTAssertEqual(movie.sleepTimerChoices, timed)

        // A downloaded episode plays on to the next download, so it offers
        // End of Episode and the episode counts too.
        let download = try PlayerPolishFixture.make(in: self, offline: true).model
        XCTAssertEqual(download.sleepTimerChoices, timed + [.endOfEpisode, .episodes(2), .episodes(3)])
    }

    // MARK: End of Episode and Next Up

    func testEndOfEpisodeHoldsThePromptCountdownAndDoesNotPlayOn() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 3_599.9).model
        model.setSleepTimer(.endOfEpisode)
        let loads = model.freshLoadGeneration

        // The prompt opens in the last 30 seconds, with no count, and the
        // last 0.35 seconds don't play the next episode.
        model.updateNextUpPresentation(for: 3_599.9)
        model.updateNextUpPresentation(for: 3_599.9)

        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertNil(model.nextUpCountdownSeconds)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertEqual(model.freshLoadGeneration, loads)
        XCTAssertEqual(model.lastLoadRequest?.contentId, PlayerPolishFixture.contentId)
    }

    func testEndOfEpisodeStopsAtTheEndAndTurnsItselfOff() throws {
        let fixture = try PlayerPolishFixture.make(in: self, position: 3_599.9)
        let model = fixture.model
        model.setSleepTimer(.endOfEpisode)
        // The prompt was up before the end, which normally plays straight on.
        model.updateNextUpPresentation(for: 3_599.9)
        let loads = model.freshLoadGeneration

        model.handleVividEvent(.init(epoch: fixture.epoch, event: .ended))

        XCTAssertTrue(model.hasReachedEndOfFile)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertTrue(model.nextUpScreenVideoEnded)
        XCTAssertNil(model.nextUpCountdownSeconds)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertEqual(model.freshLoadGeneration, loads)
        XCTAssertEqual(model.lastLoadRequest?.contentId, PlayerPolishFixture.contentId)
        XCTAssertEqual(model.sleepTimer.choice, .off)
        // Autoplay itself is still the viewer's setting.
        XCTAssertTrue(model.settings.autoPlayNextEpisode)
    }

    func testWithoutASleepTimerTheSameEndPlaysOn() throws {
        let fixture = try PlayerPolishFixture.make(in: self, position: 3_590)
        let model = fixture.model
        model.updateNextUpPresentation(for: 3_590)
        XCTAssertNotNil(model.nextUpCountdownSeconds)
        // Inside the window that confirms a natural end.
        model.currentTime = 3_597
        let loads = model.freshLoadGeneration

        model.handleVividEvent(.init(epoch: fixture.epoch, event: .ended))

        XCTAssertEqual(model.freshLoadGeneration, loads + 1)
        XCTAssertEqual(model.lastLoadRequest?.contentId, PlayerPolishFixture.nextContentId)
    }

    func testChoosingEndOfEpisodeCancelsAVisibleCountdownAndOffBringsItBack() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 3_590).model
        model.updateNextUpPresentation(for: 3_590)
        XCTAssertEqual(model.nextUpCountdownSeconds, 10)

        model.setSleepTimer(.endOfEpisode)
        XCTAssertNil(model.nextUpCountdownSeconds)

        model.setSleepTimer(.off)
        XCTAssertEqual(model.nextUpCountdownSeconds, 10)
        XCTAssertFalse(model.sleepTimer.isActive)
    }

    func testATimedTimerLeavesNextUpAloneUntilItFires() throws {
        let fixture = try PlayerPolishFixture.make(in: self, position: 3_590)
        let model = fixture.model
        model.setSleepTimer(.minutes(30))
        model.updateNextUpPresentation(for: 3_590)
        XCTAssertEqual(model.nextUpCountdownSeconds, 10)

        // The episode ends with the timer still running, and the ended-video
        // countdown is on its way to the next episode when the timer fires.
        model.nextUpAutoplayCancelled = true
        model.currentTime = 3_597
        model.handleVividEvent(.init(epoch: fixture.epoch, event: .ended))
        XCTAssertTrue(model.hasReachedEndOfFile)
        model.setNextUpAutoPlayEnabled(true)
        XCTAssertNotNil(model.nextUpCountdownTask)
        XCTAssertEqual(model.sleepTimer.choice, .minutes(30))
        let loads = model.freshLoadGeneration

        model.sleepTimerFired()

        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertNil(model.nextUpCountdownSeconds)
        XCTAssertTrue(model.nextUpAutoplayCancelled)
        XCTAssertEqual(model.freshLoadGeneration, loads)
        XCTAssertTrue(model.settings.autoPlayNextEpisode)
    }

    func testATimedTimerPausesOrdinaryPlayback() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 1_200).model
        XCTAssertTrue(model.vividPlaybackController.shouldPlayWhenReady)

        model.sleepTimerFired()

        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)
        XCTAssertFalse(model.showNextUpScreen)
        XCTAssertTrue(model.settings.autoPlayNextEpisode)
    }

    func testATimerRunningOutWhileTheNextEpisodeLoadsHoldsThatLoadPaused() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 3_400).model
        model.updateNextUpPresentation(for: 3_590)
        // Play Now starts preparing the next episode.
        model.playNextEpisodeNow()
        XCTAssertNotNil(model.freshLoadTask)
        XCTAssertFalse(model.sleepTimerHoldsPendingLoad)

        model.sleepTimerFired()

        // The load being prepared comes up paused, once.
        XCTAssertTrue(model.sleepTimerHoldsPendingLoad)
        XCTAssertFalse(model.consumeSleepTimerHoldForLoad())
        XCTAssertTrue(model.consumeSleepTimerHoldForLoad())
    }

    func testPlayPressedAfterTheTimerRanOutStillPlaysTheLoadingEpisode() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 3_400).model
        model.updateNextUpPresentation(for: 3_590)
        model.playNextEpisodeNow()
        model.sleepTimerFired()
        XCTAssertTrue(model.sleepTimerHoldsPendingLoad)

        // The lock screen's Play, or the play button, before the load starts.
        model.vividPlaybackController.play()

        XCTAssertTrue(model.consumeSleepTimerHoldForLoad())
        XCTAssertFalse(model.sleepTimerHoldsPendingLoad)
    }

    func testAHoldDoesNotOutliveTheLoadItWasFor() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 3_400).model
        // With nothing loading, a timer that runs out only pauses.
        model.sleepTimerFired()
        XCTAssertFalse(model.sleepTimerHoldsPendingLoad)

        model.updateNextUpPresentation(for: 3_590)
        model.playNextEpisodeNow()
        model.sleepTimerFired()
        XCTAssertTrue(model.sleepTimerHoldsPendingLoad)

        // Asking for something else to play is a new request.
        model.beginFreshLoad(
            request: PlayerViewModel.LoadRequest(
                contentId: PlayerPolishFixture.contentId, preferredFileId: nil, preferredAudioTrackIndex: nil,
                preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: false
            ),
            progressPosition: nil, finalizeCurrentSession: false, origin: .autoplay
        )
        XCTAssertFalse(model.sleepTimerHoldsPendingLoad)
    }

    func testEndOfEpisodeHoldsTheCountdownWhenCreditsOpenNextUp() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 3_400).model
        // Credits that run to the end of the file open Next Up as they begin,
        // with a ten-second timer to the next episode.
        model.creditsRange = TimeRange(start: 3_390, end: 3_598)
        XCTAssertNotNil(model.creditsNextUpRange)
        model.setSleepTimer(.endOfEpisode)
        let loads = model.freshLoadGeneration

        model.updateNextUpPresentation(for: 3_400)

        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertEqual(model.nextUpPresentationSource, .credits)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertNil(model.nextUpCountdownSeconds)
        XCTAssertEqual(model.freshLoadGeneration, loads)

        // Without the timer the same credits start the count.
        model.setSleepTimer(.off)
        XCTAssertNotNil(model.nextUpCountdownTask)
        XCTAssertEqual(model.nextUpCountdownSeconds, PlayerViewModel.nextUpCountdownDefaultSeconds)
        model.cancelNextUpAutoPlay()
    }

    func testPlayNowWithEndOfEpisodeOnPlaysTheNextEpisodeAndClearsTheTimer() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 3_400).model
        model.creditsRange = TimeRange(start: 3_390, end: 3_598)
        model.setSleepTimer(.endOfEpisode)
        model.updateNextUpPresentation(for: 3_400)
        XCTAssertTrue(model.showNextUpScreen)
        let loads = model.freshLoadGeneration

        model.playNextEpisodeNow()

        // Play Now still works, and the timer doesn't follow to the next
        // episode. A timed choice would carry on.
        XCTAssertEqual(model.freshLoadGeneration, loads + 1)
        XCTAssertEqual(model.lastLoadRequest?.contentId, PlayerPolishFixture.nextContentId)
        XCTAssertEqual(model.sleepTimer.choice, .off)
    }

    func testTheCountdownFollowsTheClockNotTheNumberOfWakes() {
        let second = Duration.seconds(1)
        XCTAssertEqual(SleepTimer.remainingSeconds(total: 1_800, elapsed: .zero, tick: second), 1_800)
        XCTAssertEqual(SleepTimer.remainingSeconds(total: 1_800, elapsed: .milliseconds(1_500), tick: second), 1_799)
        // One late wake after ten minutes still lands on the right time.
        XCTAssertEqual(SleepTimer.remainingSeconds(total: 1_800, elapsed: .seconds(600), tick: second), 1_200)
        XCTAssertEqual(SleepTimer.remainingSeconds(total: 1_800, elapsed: .seconds(1_800), tick: second), 0)
        XCTAssertEqual(SleepTimer.remainingSeconds(total: 1_800, elapsed: .seconds(5_000), tick: second), 0)
        XCTAssertEqual(SleepTimer.remainingSeconds(total: 60, elapsed: .milliseconds(30), tick: .milliseconds(1)), 30)
        XCTAssertEqual(SleepTimer.remainingSeconds(total: 60, elapsed: .seconds(1), tick: .zero), 0)
    }

    // MARK: - Helpers

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<2_000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("The condition never became true.")
    }
}
