import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

@MainActor
final class DeviceHandoffPlayerTests: XCTestCase {
    func testDelayedCommitAtTripleSpeedStillNeedsTwoAdvancingSamples() {
        var preroll = HandoffPlaybackClock(startedAt: 100)
        XCTAssertFalse(preroll.observe(position: 28.5, target: 30, speed: 1, now: 101))
        XCTAssertFalse(preroll.observe(position: 29, target: 30, speed: 1, now: 102))
        XCTAssertTrue(preroll.observe(position: 30, target: 30, speed: 1, now: 103))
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
        XCTAssertEqual(model.recoveryReportPosition(90), 90)
        model.activeVividLoadEpoch = .init(rawValue: 1)
        model.beginHandoffDrain()
        XCTAssertFalse(model.progressIsEligible)
        XCTAssertNil(model.recoveryReportPosition(90))
        model.updatePlaybackCompletion(at: 90, endedNaturally: true)
        XCTAssertNil(model.naturalEndProgressTask)
        model.endHandoffDrain(transferred: true)
        XCTAssertNil(model.naturalEndProgressTask)
        model.acceptHandoff(.init(contentId: "episode", fileId: 2, sourceID: nil, position: 90,
                                   speed: 1.5, audioTrackIndex: nil, subtitleTrackIndex: -1), requestID: UUID())
        XCTAssertFalse(model.progressIsEligible)
        XCTAssertNil(model.recoveryReportPosition(90))
        model.updatePlaybackCompletion(at: 90, endedNaturally: true)
        XCTAssertNil(model.naturalEndProgressTask)
        model.cleanup()
        await model.waitForCleanupCompletion()
    }

    func testReceiverUsesItsLocalQueueOnlyAfterAcceptance() async {
        let model = PlayerViewModel()
        let queue = PlaybackQueue { .init(server: "s", profile: "p", account: "a") }
        model.playbackQueue = queue
        queue.add(.init(contentId: "local", title: "Local"), next: false)
        model.acceptHandoff(.init(contentId: "episode", fileId: 2, sourceID: nil, position: 90,
                                  speed: 1, audioTrackIndex: nil, subtitleTrackIndex: -1), requestID: UUID())
        XCTAssertNil(model.queuedSuccessor)
        model.completeHandoff()
        XCTAssertEqual(model.queuedSuccessor?.contentId, "local")
        model.cleanup()
        await model.waitForCleanupCompletion()
    }

    private func startedPlayer() throws -> PlayerViewModel {
        let model = PlayerViewModel()
        model.currentWatchDetail = try JSONDecoder().decode(
            WatchDetail.self, from: Data(#"{"contentId":"episode","title":"Pilot","type":"episode"}"#.utf8)
        )
        model.duration = 100
        model.hasStartedPlayback = true
        model.activeVividLoadEpoch = .init(rawValue: 1)
        model.startedVividLoadEpoch = model.activeVividLoadEpoch
        model.startProgressReporting()
        return model
    }

    func testCancelledDrainRecoversNaturalEndWithoutAnotherTick() async throws {
        let model = try startedPlayer()
        model.beginHandoffDrain()
        XCTAssertNil(model.progressTask)
        model.updatePlaybackCompletion(at: 80, endedNaturally: true)
        model.currentTime = 0
        XCTAssertEqual(model.completionProgressPositionForCurrentItem(), 80)
        XCTAssertNil(model.completedPlaybackContentId)
        model.endHandoffDrain(transferred: false)
        XCTAssertEqual(model.completedPlaybackContentId, "episode")
        XCTAssertNotNil(model.naturalEndProgressTask)
        XCTAssertEqual(model.progressTask?.isCancelled, false)
        model.cleanup()
        await model.waitForCleanupCompletion()
    }

    func testCancellationOnCloseRestoresFinalWriteWithoutRestartingTimer() async throws {
        let model = try startedPlayer()
        model.beginHandoffDrain()
        model.currentTime = 95
        model.isDisposed = true
        model.endHandoffDrain(transferred: false)
        XCTAssertTrue(model.progressIsEligible)
        XCTAssertEqual(model.completedPlaybackContentId, "episode")
        XCTAssertNil(model.progressTask)
        model.isDisposed = false
        model.cleanup()
        await model.waitForCleanupCompletion()
    }

    func testLateTransferRestartsMissingTimerOnlyAfterReplacementStarts() async throws {
        for started in [false, true] {
            let model = try startedPlayer()
            model.beginHandoffDrain()
            model.activeVividLoadEpoch = .init(rawValue: 2)
            if started { model.startedVividLoadEpoch = model.activeVividLoadEpoch }
            model.endHandoffDrain(transferred: true)
            XCTAssertEqual(model.progressTask?.isCancelled == false, started)
            model.cleanup()
            await model.waitForCleanupCompletion()
        }
    }

    func testLateTransferOnlySuppressesTheOriginalEpoch() async throws {
        let model = try startedPlayer()
        model.beginHandoffDrain()
        model.updatePlaybackCompletion(at: 100, endedNaturally: true)
        model.activeVividLoadEpoch = .init(rawValue: 2)
        model.startedVividLoadEpoch = model.activeVividLoadEpoch
        XCTAssertTrue(model.progressIsEligible)
        model.startProgressReporting()
        let replacement = model.progressTask
        XCTAssertEqual(replacement?.isCancelled, false)
        model.endHandoffDrain(transferred: true)
        XCTAssertEqual(replacement?.isCancelled, false)
        XCTAssertNil(model.completedPlaybackContentId)
        model.cleanup()
        await model.waitForCleanupCompletion()
    }
}
