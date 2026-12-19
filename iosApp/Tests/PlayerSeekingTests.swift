import XCTest
@testable import Vivid

/// Scrubbing on iPhone and iPad.
@MainActor
final class PlayerSeekingTests: XCTestCase {
    private func finish(_ model: PlayerViewModel) async {
        model.cleanup()
        await model.waitForCleanupCompletion()
    }

    /// The item ending while a finger is still on the timeline used to leave
    /// the scrub running until the next load, with its preview reader open.
    func testTheItemEndingMidScrubStillEndsTheScrub() async {
        let model = PlayerViewModel()
        model.duration = 600
        model.currentTime = 595
        model.beginScrub(fraction: 0.5)
        XCTAssertTrue(model.isScrubbing)

        model.hasReachedEndOfFile = true
        model.endScrub()
        XCTAssertFalse(model.isScrubbing)
        XCTAssertEqual(model.scrubPreviewTime, 595)
        await finish(model)
    }

    /// A scrub that ends normally seeks to where it was let go.
    func testEndingAScrubSeeksToThePreview() async {
        let model = PlayerViewModel()
        model.duration = 600
        model.beginScrub(fraction: 0.25)
        model.endScrub()
        XCTAssertFalse(model.isScrubbing)
        XCTAssertEqual(model.currentTime, 150)
        XCTAssertEqual(model.seekTargetTime, 150)
        await finish(model)
    }

    // MARK: Resuming after a scrub

    /// A scrub that paused playback when it began (Select on the Apple TV
    /// timeline) resumes when it is committed.
    func testEndingAScrubThatBeganWhilePlayingResumes() throws {
        VividPlaybackHold.shared.resetForTesting()
        let model = try PlayerPolishFixture.make(in: self).model
        model.vividPlaybackController.pause()
        model.beginScrub(fraction: 0.25)

        model.endScrub(resumePlayback: true)

        XCTAssertEqual(model.currentTime, 900)
        XCTAssertTrue(model.vividPlaybackController.shouldPlayWhenReady)
    }

    /// That resume was decided when the scrub began and isn't the viewer's
    /// Play, so it waits while playback is held for a call or lost
    /// headphones. The seek itself still lands, and the hold stays.
    func testEndingAScrubThatBeganWhilePlayingStaysPausedWhilePlaybackIsHeld() throws {
        VividPlaybackHold.shared.resetForTesting()
        addTeardownBlock { @MainActor in VividPlaybackHold.shared.resetForTesting() }
        let model = try PlayerPolishFixture.make(in: self).model
        model.vividPlaybackController.pause()
        model.beginScrub(fraction: 0.25)
        VividPlaybackHold.shared.holdUntilPlay()

        model.endScrub(resumePlayback: true)

        XCTAssertEqual(model.currentTime, 900)
        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)
        XCTAssertTrue(VividPlaybackHold.shared.isHeld)

        // The viewer's own Play still starts it.
        model.isPlaying = false
        model.togglePlayPause()
        XCTAssertTrue(model.vividPlaybackController.shouldPlayWhenReady)
        XCTAssertFalse(VividPlaybackHold.shared.isHeld)
    }
}
