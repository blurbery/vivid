// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The player's side of Prism: without a session nothing changes, the
/// seeks Prism applies are never reported back, and the group's speed wins
/// over the saved one only while a session runs.
@MainActor
final class PrismPlayerIntegrationTests: XCTestCase {
    func testPrismAndQueuedSeeksAreNotReported() {
        XCTAssertFalse(PlayerViewModel.prismReportsSeek(source: PlayerViewModel.prismSeekSource))
        XCTAssertFalse(PlayerViewModel.prismReportsSeek(source: "queuedReanchor"))
        XCTAssertFalse(PlayerViewModel.prismReportsSeek(source: "queuedAuthReloadReanchor"))
        for source in ["skipDebounce", "holdSeek", "fraction", "absolute", "scrub", "remoteCommand", "nextUpBack"] {
            XCTAssertTrue(PlayerViewModel.prismReportsSeek(source: source), source)
        }
    }

    func testWithoutASessionTheSavedSpeedApplies() throws {
        let fixture = try PlayerPolishFixture.make(in: self)
        let model = fixture.model
        XCTAssertNil(PrismCenter.shared.coordinator)
        XCTAssertNil(model.prismGroupRate)

        model.setPlaybackSpeed(1.5)

        XCTAssertEqual(model.settings.playbackSpeed, 1.5)
        XCTAssertEqual(model.prismEffectivePlaybackSpeed, 1.5)
        XCTAssertEqual(model.vividPlaybackController.requestedRate, 1.5)
        XCTAssertNil(model.prismGroupRate, "No session: the speed stays the viewer's own")
    }

    func testTheGroupSpeedWinsWithoutReplacingTheSavedOne() throws {
        let fixture = try PlayerPolishFixture.make(in: self)
        let model = fixture.model
        model.setPlaybackSpeed(1.0)

        model.prismGroupRate = 1.25
        model.applySettingsToPlayer()
        XCTAssertEqual(model.vividPlaybackController.requestedRate, 1.25)
        XCTAssertEqual(model.settings.playbackSpeed, 1.0)

        model.prismSessionEnded()
        XCTAssertNil(model.prismGroupRate)
        XCTAssertEqual(model.vividPlaybackController.requestedRate, 1.0)
    }

    func testHoldFastForwardIsOffDuringASession() throws {
        let fixture = try PlayerPolishFixture.make(in: self)
        let model = fixture.model
        model.prismGroupRate = 1.0
        model.beginHoldFastForward()
        XCTAssertFalse(model.isHoldFastForwarding)

        model.prismGroupRate = nil
        model.beginHoldFastForward()
        XCTAssertTrue(model.isHoldFastForwarding)
        model.endHoldFastForward()
    }

    func testAppliedCommandsDriveThePlayer() throws {
        let fixture = try PlayerPolishFixture.make(in: self)
        let model = fixture.model

        let savedSpeed = model.settings.playbackSpeed
        model.prismApply(.setRate(1.05))
        XCTAssertEqual(model.vividPlaybackController.requestedRate, 1.05, accuracy: 0.0001)
        XCTAssertEqual(model.settings.playbackSpeed, savedSpeed, "A nudge is never saved")

        model.prismApply(.seek(to: 1_500))
        XCTAssertEqual(model.currentTime, 1_500)

        model.prismApply(.pause)
        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)
        model.prismApply(.play)
        XCTAssertTrue(model.vividPlaybackController.shouldPlayWhenReady)
    }

    func testTheSnapshotHasNoGroupTitleWithoutASession() throws {
        let fixture = try PlayerPolishFixture.make(in: self)
        let snapshot = fixture.model.prismSnapshot
        XCTAssertNil(snapshot.title)
        XCTAssertEqual(snapshot.position, fixture.model.currentTime)
    }

    func testIntentsWithoutASessionDoNothing() throws {
        let fixture = try PlayerPolishFixture.make(in: self)
        let model = fixture.model
        // Each of these would broadcast during a session; without one they
        // must leave Prism idle and the player untouched.
        model.togglePlayPause()
        model.seekTo(seconds: 600)
        XCTAssertEqual(PrismCenter.shared.phase, .idle)
        XCTAssertNil(PrismCenter.shared.coordinator)
        XCTAssertEqual(model.currentTime, 600)
    }
}
