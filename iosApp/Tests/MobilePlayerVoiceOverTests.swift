#if os(iOS)
import XCTest
@testable import Vivid

/// The iPhone and iPad player with VoiceOver: controls that stay up, a way
/// to bring them back, and the escape gesture. The same calls with VoiceOver
/// off keep the auto-hide.
@MainActor
final class MobilePlayerVoiceOverTests: XCTestCase {
    private func makeModel(voiceOver: Bool) -> PlayerViewModel {
        let model = PlayerViewModel()
        model.isVoiceOverRunning = { voiceOver }
        model.isLoading = false
        let retained = TeardownBox(model)
        addTeardownBlock { @MainActor in
            retained.object?.cleanup()
            retained.object = nil
        }
        return model
    }

    // MARK: Auto-hide

    func testControlsOnlyStartTheAutoHideWithVoiceOverOff() {
        let spoken = makeModel(voiceOver: true)
        spoken.scheduleHideControls()
        XCTAssertTrue(spoken.showControls)
        XCTAssertNil(spoken.hideControlsTask)

        let touch = makeModel(voiceOver: false)
        touch.scheduleHideControls()
        XCTAssertTrue(touch.showControls)
        XCTAssertNotNil(touch.hideControlsTask)
    }

    func testControlsShownWhileATitleOpensStayUpOnlyWithVoiceOver() throws {
        for voiceOver in [true, false] {
            let model = try PlayerPolishFixture.make(in: self).model
            model.isVoiceOverRunning = { voiceOver }
            model.isLoading = true
            model.revealControlsForVoiceOver()
            XCTAssertTrue(model.showControls)
            model.handleFileLoaded()
            XCTAssertEqual(model.showControls, voiceOver)
        }
    }

    func testTurningVoiceOverOnHoldsControlsThatAreShowing() throws {
        let model = makeModel(voiceOver: false)
        model.scheduleHideControls()
        let timer = try XCTUnwrap(model.hideControlsTask)

        model.isVoiceOverRunning = { true }
        model.voiceOverStatusChanged()

        XCTAssertTrue(timer.isCancelled)
        XCTAssertNil(model.hideControlsTask)
        XCTAssertTrue(model.showControls)
    }

    func testTurningVoiceOverOffResumesTheAutoHide() {
        let model = makeModel(voiceOver: true)
        model.scheduleHideControls()

        model.isVoiceOverRunning = { false }
        model.voiceOverStatusChanged()

        XCTAssertTrue(model.showControls)
        XCTAssertNotNil(model.hideControlsTask)
    }

    func testTurningVoiceOverOffKeepsAnOpenPopoversControlsUp() {
        let model = makeModel(voiceOver: true)
        model.pinControlsVisible()

        model.isVoiceOverRunning = { false }
        model.voiceOverStatusChanged()

        XCTAssertTrue(model.showControls)
        XCTAssertNil(model.hideControlsTask)
    }

    /// A restored Picture in Picture cover always asks, and VoiceOver may
    /// never have been on.
    func testCheckingVoiceOverLeavesControlsItNeverHeldAlone() throws {
        let model = makeModel(voiceOver: false)
        model.scheduleHideControls()
        let timer = try XCTUnwrap(model.hideControlsTask)
        model.voiceOverStatusChanged()
        XCTAssertEqual(model.hideControlsTask, timer)
        XCTAssertFalse(timer.isCancelled)

        let shown = makeModel(voiceOver: false)
        shown.setControlsVisible(true, cause: .other)
        shown.voiceOverStatusChanged()
        XCTAssertNil(shown.hideControlsTask)
    }

    func testATimerThatEndsAfterVoiceOverTurnedOnKeepsTheControls() async throws {
        let model = makeModel(voiceOver: false)
        model.isPlaying = true
        model.scheduleHideControls()
        let timer = try XCTUnwrap(model.hideControlsTask)

        // Turned on with no cover up to say so.
        model.isVoiceOverRunning = { true }
        await timer.value
        XCTAssertTrue(model.showControls)

        model.isVoiceOverRunning = { false }
        model.voiceOverStatusChanged()
        XCTAssertNotEqual(model.hideControlsTask, timer)
    }

    func testAChangeInVoiceOverNeverShowsHiddenControls() {
        for running in [true, false] {
            let model = makeModel(voiceOver: running)
            model.voiceOverStatusChanged()
            XCTAssertFalse(model.showControls)
            XCTAssertNil(model.hideControlsTask)
        }
    }

    // MARK: Showing the controls

    func testTheVideoElementShowsTheControlsThenGoesAway() {
        let model = makeModel(voiceOver: true)
        XCTAssertTrue(model.needsVoiceOverReveal(isHalfFolded: false))

        model.revealControlsForVoiceOver()

        XCTAssertTrue(model.showControls)
        XCTAssertFalse(model.needsVoiceOverReveal(isHalfFolded: false))
        // A second activation before the element has gone doesn't hide them.
        model.revealControlsForVoiceOver()
        XCTAssertTrue(model.showControls)
    }

    func testTheVideoElementIsThereWhileLoading() {
        let model = makeModel(voiceOver: true)
        model.isLoading = true
        XCTAssertTrue(model.needsVoiceOverReveal(isHalfFolded: false))
    }

    func testTheVideoElementStaysOutOfScreensWithTheirOwnButtons() {
        let model = makeModel(voiceOver: true)
        XCTAssertFalse(model.needsVoiceOverReveal(isHalfFolded: true))

        model.showNextUpScreen = true
        XCTAssertFalse(model.needsVoiceOverReveal(isHalfFolded: false))
        XCTAssertFalse(model.needsVoiceOverReveal(isHalfFolded: true))

        // Waiting for the next episode's first picture, before and after the
        // engine clears `isLoading`.
        model.isNextUpTransitioning = true
        for loading in [true, false] {
            for halfFolded in [true, false] {
                model.isLoading = loading
                XCTAssertTrue(model.needsVoiceOverReveal(isHalfFolded: halfFolded))
            }
        }

        model.isNextUpTransitioning = false
        model.showNextUpScreen = false
        model.error = "Failed"
        XCTAssertFalse(model.needsVoiceOverReveal(isHalfFolded: false))
    }

    // MARK: Next Up over an open popover

    /// Next Up removes the controls, popover and all, so nothing else would
    /// end the pin: the controls never hid again and the keyboard was dead.
    func testNextUpEndsAPopoversPin() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 3_580).model
        model.isVoiceOverRunning = { false }
        model.pinControlsVisible()
        model.touchControlPressed = true

        model.updateNextUpPresentation(for: 3_580)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertFalse(model.touchControlsPinned)
        XCTAssertFalse(model.touchControlPressed)

        XCTAssertTrue(model.keepWatchingCurrentEpisode())
        XCTAssertFalse(model.touchControlsPinned)
        XCTAssertNotNil(model.hideControlsTask, "the auto-hide runs again")
        XCTAssertEqual(model.hideControlsTask?.isCancelled, false)
    }

    // MARK: Escape

    func testEscapeClosesThePlayerEvenWithAStalePin() {
        let model = makeModel(voiceOver: true)
        var closes = 0
        XCTAssertTrue(model.voiceOverEscaped { closes += 1 })
        XCTAssertEqual(closes, 1)

        model.pinControlsVisible()
        XCTAssertTrue(model.voiceOverEscaped { closes += 1 })
        XCTAssertEqual(closes, 2)
    }

    func testEscapeDoesNothingWithVoiceOverOff() {
        let model = makeModel(voiceOver: false)
        XCTAssertFalse(model.voiceOverEscaped { XCTFail("Closed the player") })
    }
}
#endif
