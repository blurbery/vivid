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

    /// Who's watching closes the player on Apple TV, and the viewer can close it
    /// anywhere.
    func testAnInvitationThatsStillWaitingIsNotThePlayers() throws {
        let center = PrismCenter.shared
        defer { center.debugJoining(waitsForLibrary: false, player: nil) }
        for waits in [false, true] {
            let closed = try PlayerPolishFixture.make(in: self).model
            center.debugJoining(waitsForLibrary: waits, player: closed)
            center.playerClosed(closed)
            XCTAssertEqual(center.phase, waits ? .joining : .idle)

            let asleep = try PlayerPolishFixture.make(in: self).model
            center.debugJoining(waitsForLibrary: waits, player: asleep)
            center.sleepTimerStopped(asleep)
            XCTAssertEqual(center.phase, waits ? .joining : .idle)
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

    // MARK: Renewal after a server-ended session

    func testAPlayerStoppedOnAnErrorAsksForRenewal() throws {
        let fixture = try PlayerPolishFixture.make(in: self)
        let model = fixture.model
        XCTAssertFalse(model.prismNeedsRenewal)
        XCTAssertFalse(model.prismSnapshot.needsRenewal)

        model.isLoading = false
        model.error = "Playback session ended by the server."
        XCTAssertTrue(model.prismNeedsRenewal)
        XCTAssertTrue(model.prismSnapshot.needsRenewal)
        XCTAssertFalse(model.prismSnapshot.isReady, "An errored player never takes seeks")
    }

    // MARK: Joining waits for the library

    func testJoiningWaitsWhileVividStarts() {
        XCTAssertEqual(readiness(authState: .loading), .starting)
        XCTAssertEqual(readiness(accountsBusy: true), .starting)
        XCTAssertNil(PrismPendingJoin(readiness: .starting), "No banner while starting")
    }

    func testWhoIsWatchingOrAPinHoldsTheJoinWithAProfileBanner() {
        XCTAssertEqual(readiness(showsSelector: true), .locked)
        XCTAssertEqual(readiness(requiresSelectionAfterBackground: true), .locked)
        XCTAssertEqual(readiness(authState: .needsProfile), .locked)
        XCTAssertEqual(readiness(hasProfile: false), .locked)
        XCTAssertEqual(PrismPendingJoin(readiness: .locked), .chooseProfile)
    }

    func testSignedOutHoldsTheJoinWithASignInBanner() {
        XCTAssertEqual(readiness(authState: .needsLogin), .signedOut)
        XCTAssertEqual(readiness(authState: .needsServerSetup), .signedOut)
        XCTAssertEqual(readiness(isLoggedIn: false), .signedOut)
        XCTAssertEqual(PrismPendingJoin(readiness: .signedOut), .signIn)
    }

    func testAnUnlockedSignedInLibraryIsReady() {
        XCTAssertEqual(readiness(), .ready)
        XCTAssertNil(PrismPendingJoin(readiness: .ready))
    }

    private func readiness(
        authState: AppRouter.AuthState? = .authenticated, accountsBusy: Bool = false,
        showsSelector: Bool = false, requiresSelectionAfterBackground: Bool = false,
        isLoggedIn: Bool = true, hasProfile: Bool = true
    ) -> PrismLibraryReadiness {
        PrismLibraryReadiness.evaluate(
            authState: authState, accountsBusy: accountsBusy, showsSelector: showsSelector,
            requiresSelectionAfterBackground: requiresSelectionAfterBackground,
            isLoggedIn: isLoggedIn, hasProfile: hasProfile
        )
    }
}
