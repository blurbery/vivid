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
        addTeardownBlock { @MainActor in model.cleanup() }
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

        model.showNextUpScreen = false
        model.error = "Failed"
        XCTAssertFalse(model.needsVoiceOverReveal(isHalfFolded: false))
    }

    // MARK: Escape

    func testEscapeClosesThePlayerUnlessSomethingIsOpenOverIt() {
        let model = makeModel(voiceOver: true)
        var closes = 0
        XCTAssertTrue(model.voiceOverEscaped { closes += 1 })
        XCTAssertEqual(closes, 1)

        model.pinControlsVisible()
        XCTAssertFalse(model.voiceOverEscaped { closes += 1 })
        XCTAssertEqual(closes, 1)
    }

    func testEscapeDoesNothingWithVoiceOverOff() {
        let model = makeModel(voiceOver: false)
        XCTAssertFalse(model.voiceOverEscaped { XCTFail("Closed the player") })
    }
}
#endif
