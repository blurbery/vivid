// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The speed and subtitle delay controls the iPhone and iPad player shares
/// with Apple TV: the choices and wording, a saved speed that survives the
/// hold-for-2x gesture, and delay steps that stay on the grid and in range.
@MainActor
final class MobilePlayerControlParityTests: XCTestCase {
    #if os(tvOS)
    func testCountdownFollowsTheActiveOpeningSegment() throws {
        let version = PlayerPolishFixture.version(intro: TimeRange(start: 60, end: 90),
                                                  credits: nil, recap: TimeRange(start: 0, end: 40))
        let model = try PlayerPolishFixture.make(in: self, position: 10, offline: true, version: version).model
        model.loadVividMarkers(for: try XCTUnwrap(model.currentWatchDetail))
        XCTAssertEqual(model.tvCountdownLabel, "Skip Recap")
        model.currentTime = 70
        XCTAssertEqual(model.tvCountdownLabel, "Intro")
    }
    #endif

    // MARK: Speed

    func testSpeedChoicesMatchAppleTV() {
        XCTAssertEqual(PlaybackSpeedOptions.speeds, [0.75, 1.0, 1.25, 1.5, 2.0])
        XCTAssertEqual(PlaybackSpeedOptions.speeds.map(PlaybackSpeedOptions.label),
                       ["0.75×", "1.0×", "1.25×", "1.50×", "2.00×"])
        XCTAssertEqual(PlaybackSpeedOptions.id(1.5), "1.50")
    }

    func testASavedSpeedOutsideTheChoicesIsStillListed() {
        XCTAssertEqual(PlaybackSpeedOptions.speeds(including: 1.25), PlaybackSpeedOptions.speeds)
        XCTAssertEqual(PlaybackSpeedOptions.speeds(including: 1.75), [0.75, 1.0, 1.25, 1.5, 1.75, 2.0])
        XCTAssertEqual(PlaybackSpeedOptions.speeds(including: 0.5), [0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
        XCTAssertTrue(PlaybackSpeedOptions.isSame(1.25, 1.2500001))
        XCTAssertFalse(PlaybackSpeedOptions.isSame(1.25, 1.5))
    }

    func testChoosingASpeedSavesItAndReachesTheEngine() throws {
        let model = try PlayerPolishFixture.make(in: self).model

        model.setPlaybackSpeed(1.5)

        XCTAssertEqual(model.settings.playbackSpeed, 1.5)
        XCTAssertEqual(model.vividPlaybackController.requestedRate, 1.5)
    }

    func testHoldForDoubleSpeedIsTemporaryAndRestoresTheChosenSpeed() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        model.setPlaybackSpeed(1.25)

        model.beginHoldFastForward()
        XCTAssertTrue(model.isHoldFastForwarding)
        XCTAssertEqual(model.vividPlaybackController.requestedRate, 2.0)
        // The hold never becomes the saved speed.
        XCTAssertEqual(model.settings.playbackSpeed, 1.25)

        model.endHoldFastForward()
        XCTAssertFalse(model.isHoldFastForwarding)
        XCTAssertEqual(model.vividPlaybackController.requestedRate, 1.25)
        XCTAssertEqual(model.settings.playbackSpeed, 1.25)
    }

    func testHoldDoesNothingWhilePaused() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        model.setPlaybackSpeed(1.5)
        model.isPlaying = false

        model.beginHoldFastForward()

        XCTAssertFalse(model.isHoldFastForwarding)
        XCTAssertEqual(model.vividPlaybackController.requestedRate, 1.5)
    }

    // MARK: Subtitle delay

    func testDelayStepsStayOnTheGridAndInRange() {
        XCTAssertEqual(SubtitleDelayText.stepped(0, later: true), 100)
        XCTAssertEqual(SubtitleDelayText.stepped(0, later: false), -100)
        XCTAssertEqual(SubtitleDelayText.stepped(-100, later: true), 0)
        // A value off the grid (Apple TV's 500 ms steps never are, but an
        // older saved one may be) snaps to the next step in that direction.
        XCTAssertEqual(SubtitleDelayText.stepped(250, later: true), 300)
        XCTAssertEqual(SubtitleDelayText.stepped(250, later: false), 200)
        XCTAssertEqual(SubtitleDelayText.stepped(-250, later: true), -200)
        XCTAssertEqual(SubtitleDelayText.stepped(-250, later: false), -300)
        XCTAssertEqual(SubtitleDelayText.stepped(10_000, later: true), 10_000)
        XCTAssertEqual(SubtitleDelayText.stepped(-10_000, later: false), -10_000)
        XCTAssertEqual(SubtitleDelayText.stepped(9_950, later: true), 10_000)
    }

    func testDelayLabels() {
        XCTAssertEqual(SubtitleDelayText.label(0), "0 ms")
        XCTAssertEqual(SubtitleDelayText.label(300), "+300 ms")
        XCTAssertEqual(SubtitleDelayText.label(-300), "-300 ms")
    }

    func testSteppingTheDelaySavesTheNormalSubtitleDelay() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        model.settings.setSubtitleSyncMs(0)
        XCTAssertEqual(model.subtitleDelayMs, 0)

        model.setSubtitleSyncMilliseconds(SubtitleDelayText.stepped(model.subtitleDelayMs, later: true))
        model.setSubtitleSyncMilliseconds(SubtitleDelayText.stepped(model.subtitleDelayMs, later: true))
        XCTAssertEqual(model.subtitleDelayMs, 200)
        XCTAssertEqual(model.settings.subtitleSyncMs, 200)

        model.setSubtitleSyncMilliseconds(SubtitleDelayText.stepped(model.subtitleDelayMs, later: false))
        XCTAssertEqual(model.settings.subtitleSyncMs, 100)

        // Out-of-range values are clamped by the settings, as before.
        model.setSubtitleSyncMilliseconds(25_000)
        XCTAssertEqual(model.settings.subtitleSyncMs, 10_000)
    }

    func testSteppingTheDelayOfAnOpenSubtitlesFileMovesOnlyThatFile() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        model.settings.setSubtitleSyncMs(400)
        let fileID = PlayerViewModel.openSubtitleTrackIDBase + 1
        _ = model.openSubtitleFiles.register(.init(
            id: fileID,
            url: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fixture.srt"),
            name: "fixture.srt", language: "en", hearingImpaired: false
        ))
        model.openSubtitleFiles.selectedID = fileID
        model.selectedSubtitleId = fileID
        // The file starts at its own offset, not the normal delay.
        XCTAssertEqual(model.subtitleDelayMs, 0)

        model.setSubtitleSyncMilliseconds(SubtitleDelayText.stepped(model.subtitleDelayMs, later: false))

        XCTAssertEqual(model.subtitleDelayMs, -100)
        XCTAssertEqual(model.openSubtitleFiles.entries[fileID]?.offsetMs, -100)
        XCTAssertEqual(model.settings.subtitleSyncMs, 400)

        // Turning the file off shows the normal delay again, untouched.
        model.selectedSubtitleId = nil
        XCTAssertEqual(model.subtitleDelayMs, 400)
    }
}
