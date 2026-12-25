// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// When Apple TV may sleep with the player open: once the sleep timer has
/// stopped playback, or it has ended with nothing coming next. The rule is
/// shared code; only Apple TV acts on it.
@MainActor
final class PlayerDeviceSleepTests: XCTestCase {
    private struct ServerDown: Error {}

    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    func testPlayingAndAnOrdinaryPauseKeepTheScreenAwake() throws {
        let (model, epoch) = try player()
        XCTAssertFalse(model.allowsDeviceSleep)
        pause(model, epoch)
        XCTAssertFalse(model.allowsDeviceSleep)
    }

    // MARK: The sleep timer

    func testATimedSleepTimerAllowsSleepUntilTheViewerPlays() throws {
        let (model, epoch) = try player()
        stopWithTimer(model, epoch)
        XCTAssertTrue(model.allowsDeviceSleep)

        // A report from before the pause isn't the viewer's Play.
        model.handleVividEvent(.init(epoch: epoch, event: .state(.playing)))
        model.handleVividEvent(.init(epoch: epoch, event: .state(.paused)))
        XCTAssertTrue(model.allowsDeviceSleep)

        // From the press, as playback can take a while to come back.
        model.togglePlayPause()
        XCTAssertFalse(model.allowsDeviceSleep)
        model.handleVividEvent(.init(epoch: epoch, event: .state(.playing)))
        XCTAssertFalse(model.allowsDeviceSleep)

        // What follows is an ordinary pause again.
        pause(model, epoch)
        XCTAssertFalse(model.allowsDeviceSleep)
    }

    func testTheRemotesPlayCommandKeepsTheScreenAwakeFromThePress() throws {
        let (model, epoch) = try player()
        stopWithTimer(model, epoch)
        model.handleNowPlayingPlay()
        XCTAssertFalse(model.allowsDeviceSleep)
    }

    func testASeekAfterTheTimerKeepsTheScreenAwake() throws {
        let (model, epoch) = try player()
        stopWithTimer(model, epoch)
        model.seekTo(seconds: 600)
        XCTAssertFalse(model.allowsDeviceSleep)

        // Sent again once a replan is done, it is still the viewer's.
        model.pendingProtocolV3SeekReanchorPosition = 600
        model.drainQueuedProtocolV3Work(seekSource: "queuedReanchor")
        XCTAssertFalse(model.allowsDeviceSleep)
    }

    func testASeekQueuedBeforeTheTimerStillLandsAndAllowsSleep() throws {
        let (model, epoch) = try player()
        model.pendingProtocolV3SeekReanchorPosition = 600
        stopWithTimer(model, epoch)
        model.drainQueuedProtocolV3Work(seekSource: "queuedReanchor")
        XCTAssertEqual(model.currentTime, 600)
        XCTAssertTrue(model.allowsDeviceSleep)
    }

    /// A recovery that reopens the paused title looks up its next episode
    /// again, which can't play.
    func testALookupAfterTheTimerAllowsSleep() throws {
        let (model, epoch) = try player()
        stopWithTimer(model, epoch)
        model.nextUpAutoplayCancelled = false
        model.isLoadingNextUpEpisode = true
        XCTAssertTrue(model.allowsDeviceSleep)
    }

    func testOnlyAStartSomebodyAskedForEndsTheTimersStop() async throws {
        let (model, epoch) = try player()
        stopWithTimer(model, epoch)

        // Renewing a lost session reopens the paused title by itself.
        // `PlayerLoadHoldTests` covers one that opens; this one fails.
        load(PlayerPolishFixture.contentId, in: model, origin: .recovery, startOrigin: .automatic)
        XCTAssertTrue(model.allowsDeviceSleep)
        await model.freshLoadTask?.value
        XCTAssertNotNil(model.error)
        XCTAssertTrue(model.allowsDeviceSleep)

        load(PlayerPolishFixture.contentId, in: model, origin: .userInitiated,
             startOrigin: .viewer(VividPlaybackHold.shared.viewerStamp()))
        XCTAssertFalse(model.allowsDeviceSleep)

        model.sleepTimerFired()
        XCTAssertTrue(model.allowsDeviceSleep)
        load(PlayerPolishFixture.nextContentId, in: model, origin: .autoplay, startOrigin: .automatic)
        XCTAssertFalse(model.allowsDeviceSleep, "Another title is starting")
    }

    /// Silo ends a session paused for too long, often before Apple TV sleeps.
    func testASessionTheServerEndsAfterTheTimerStillAllowsSleep() throws {
        let (model, epoch) = try player()
        stopWithTimer(model, epoch)
        XCTAssertTrue(model.leaveServerEndedSession(
            SiloPlaybackSessionEnd(reason: .pausedTimeout, serverMessage: nil),
            source: "progress", expectedSessionId: model.activePlaybackSessionId
        ))
        XCTAssertNotNil(model.error, "Waking finds the Retry screen")
        XCTAssertTrue(model.allowsDeviceSleep)
    }

    func testEndOfEpisodeAndTheLastOfACountAllowSleep() throws {
        for choice in [SleepTimer.Choice.endOfEpisode, .episodes(1)] {
            let (model, epoch) = try player()
            model.setSleepTimer(choice)
            // Even while the next episode is still being looked up.
            model.isLoadingNextUpEpisode = true
            XCTAssertFalse(model.allowsDeviceSleep)
            end(model, epoch)
            XCTAssertNil(model.nextUpCountdownTask)
            XCTAssertTrue(model.allowsDeviceSleep)
        }
    }

    // MARK: The end of a title

    func testTheLastTitleAllowsSleepOnceTheNextIsRuledOut() throws {
        let (model, epoch) = try player()
        model.nextUpEpisode = nil
        model.isLoadingNextUpEpisode = true
        end(model, epoch)
        XCTAssertFalse(model.allowsDeviceSleep, "The next episode may still turn up and play")
        model.isLoadingNextUpEpisode = false
        XCTAssertTrue(model.allowsDeviceSleep)
    }

    func testANextUpCountKeepsTheScreenAwakeUntilItIsTurnedOff() throws {
        let (model, epoch) = try player()
        end(model, epoch)
        XCTAssertNotNil(model.nextUpCountdownTask)
        XCTAssertFalse(model.allowsDeviceSleep)

        model.setNextUpAutoPlayEnabled(false)
        XCTAssertTrue(model.allowsDeviceSleep)
        model.setNextUpAutoPlayEnabled(true)
        XCTAssertFalse(model.allowsDeviceSleep)

        model.playNextEpisode(startOrigin: .automatic)
        XCTAssertEqual(model.lastLoadRequest?.contentId, PlayerPolishFixture.nextContentId)
        XCTAssertFalse(model.allowsDeviceSleep, "The next episode is loading")
    }

    func testKeepWatchingAfterTheEndKeepsTheScreenAwake() throws {
        let (model, epoch) = try player()
        model.setSleepTimer(.endOfEpisode)
        end(model, epoch)
        XCTAssertTrue(model.allowsDeviceSleep)
        XCTAssertTrue(model.keepWatchingCurrentEpisode())
        XCTAssertFalse(model.allowsDeviceSleep)
    }

    func testANextEpisodeThatFailsToStartAllowsSleep() async throws {
        let (model, epoch) = try player()
        end(model, epoch)
        model.playNextEpisode(startOrigin: .automatic)
        XCTAssertFalse(model.allowsDeviceSleep)
        await model.freshLoadTask?.value
        XCTAssertNotNil(model.nextUpStartError)
        XCTAssertTrue(model.allowsDeviceSleep)
    }

    // MARK: Helpers

    /// An episode part-way through, with another after it. Every load it goes
    /// on to start fails before reaching a server.
    private func player() throws -> (model: PlayerViewModel, epoch: VividPlaybackController.LoadEpoch) {
        let fixture = try PlayerPolishFixture.make(in: self)
        fixture.model.hasStartedPlayback = true
        try XCTUnwrap(fixture.model.testRecorder).prepareFreshPlayback = { _ in throw ServerDown() }
        return (fixture.model, fixture.epoch)
    }

    private func pause(_ model: PlayerViewModel, _ epoch: VividPlaybackController.LoadEpoch) {
        model.vividPlaybackController.pause()
        model.handleVividEvent(.init(epoch: epoch, event: .state(.paused)))
    }

    private func stopWithTimer(_ model: PlayerViewModel, _ epoch: VividPlaybackController.LoadEpoch) {
        model.sleepTimerFired()
        model.handleVividEvent(.init(epoch: epoch, event: .state(.paused)))
    }

    private func end(_ model: PlayerViewModel, _ epoch: VividPlaybackController.LoadEpoch) {
        model.currentTime = PlayerPolishFixture.duration - 3
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
    }

    private func load(
        _ contentId: String, in model: PlayerViewModel,
        origin: PlayerViewModel.LoadOrigin, startOrigin: PlaybackStartOrigin
    ) {
        model.beginFreshLoad(
            request: PlayerViewModel.LoadRequest(
                contentId: contentId, preferredFileId: nil, preferredAudioTrackIndex: nil,
                preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: false
            ),
            progressPosition: nil, resumePositionOverride: 1_200, origin: origin, startOrigin: startOrigin
        )
    }
}
