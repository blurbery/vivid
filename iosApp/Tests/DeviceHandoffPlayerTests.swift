import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

@MainActor
final class DeviceHandoffPlayerTests: XCTestCase {
    func testDelayedCommitAtTripleSpeedStillNeedsTwoAdvancingSamples() {
        var clock = HandoffPlaybackClock(startedAt: 100)
        XCTAssertFalse(clock.observe(position: 39, target: 30, speed: 3, now: 103))
        XCTAssertFalse(clock.observe(position: 39, target: 30, speed: 3, now: 103.1))
        XCTAssertTrue(clock.observe(position: 39.6, target: 30, speed: 3, now: 103.2))
    }

    func testPrerollAndInterruptionsCannotConfirmPlayback() {
        var clock = HandoffPlaybackClock(startedAt: 10)
        XCTAssertFalse(clock.observe(position: 22, target: 30, speed: 1, now: 10))
        XCTAssertFalse(clock.observe(position: 23, target: 30, speed: 1, now: 11))
        XCTAssertFalse(clock.observe(position: 30, target: 30, speed: 1, now: 18))
        clock.interrupted()
        XCTAssertFalse(clock.observe(position: 30.2, target: 30, speed: 1, now: 18.2))
        XCTAssertFalse(clock.observe(position: 99, target: 30, speed: 1, now: 18.4))
        XCTAssertFalse(clock.observe(position: 30.6, target: 30, speed: 1, now: 18.6))
        XCTAssertTrue(clock.observe(position: 30.8, target: 30, speed: 1, now: 18.8))
    }

    func testUnavailableOrPendingSubtitleIsNotOff() async {
        let model = PlayerViewModel()
        XCTAssertEqual(model.handoffSubtitleIndex, -1)
        model.pendingSubtitleFfIndex = 0
        XCTAssertNil(model.handoffSubtitleIndex)
        model.pendingSubtitleFfIndex = -1
        model.selectedSecondarySubtitleId = 2
        XCTAssertNil(model.handoffSubtitleIndex)
        model.selectedSecondarySubtitleId = nil
        model.selectedSubtitleId = SiloSubtitleTranslation.liveTrackID
        XCTAssertNil(model.handoffSubtitleIndex)
        model.selectedSubtitleId = 3
        XCTAssertNil(model.handoffSubtitleIndex)
        model.cleanup()
        await model.waitForCleanupCompletion()
    }

    func testDrainingAndIncomingPlayersCannotWriteCompletion() async {
        let model = PlayerViewModel()
        model.hasStartedPlayback = true
        XCTAssertTrue(model.progressIsEligible)
        model.handoffDraining = true
        XCTAssertFalse(model.progressIsEligible)
        model.updatePlaybackCompletion(at: 90, endedNaturally: true)
        XCTAssertNil(model.naturalEndProgressTask)
        model.handoffDraining = false
        model.acceptHandoff(.init(contentId: "episode", fileId: 2, sourceID: nil, position: 90,
                                   speed: 1.5, audioTrackIndex: nil, subtitleTrackIndex: -1), requestID: UUID())
        XCTAssertFalse(model.progressIsEligible)
        model.updatePlaybackCompletion(at: 90, endedNaturally: true)
        XCTAssertNil(model.naturalEndProgressTask)
        model.cleanup()
        await model.waitForCleanupCompletion()
    }
}
