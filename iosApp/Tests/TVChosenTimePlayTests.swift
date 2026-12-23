// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
#if os(tvOS)
import Foundation
import XCTest
@testable import VividTV

/// Play/Pause on the Siri Remote while a time is being chosen, on the
/// timeline or in a hold-to-seek session: it lands there and plays, by
/// either route the button takes. And one click of Left or Right moves a
/// selection one step.
@MainActor
final class TVChosenTimePlayTests: XCTestCase {
    private var hold: VividPlaybackHold { .shared }

    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        PrismCenter.shared.attachForTesting(nil, player: nil, title: nil)
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    /// An hour-long title at 20 minutes, paused with a selection open.
    private func selectingPlayer(movedTo target: Double? = 1_800) throws -> PlayerViewModel {
        let model = try PlayerPolishFixture.make(in: self).model
        model.vividPlaybackController.pause()
        model.isPlaying = false
        model.beginScrub(fraction: model.currentTime / model.duration)
        if let target { model.updateScrub(fraction: target / model.duration) }
        return model
    }

    /// The same title in a hold-to-seek session with 30 minutes chosen. No
    /// test awaits before its press, so the session's own steps never run.
    private func holdSeekingPlayer(playing: Bool) throws -> PlayerViewModel {
        let model = try PlayerPolishFixture.make(in: self).model
        if !playing {
            model.vividPlaybackController.pause()
            model.isPlaying = false
        }
        model.beginHoldSeek(forward: true)
        model.scrubPreviewTime = 1_800
        return model
    }

    private func assertPlaysFromChosenTime(
        _ model: PlayerViewModel, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertFalse(model.isScrubbing, "The scrub is over", file: file, line: line)
        XCTAssertFalse(model.isHoldSeeking, file: file, line: line)
        XCTAssertEqual(model.currentTime, 1_800, accuracy: 0.001, file: file, line: line)
        XCTAssertTrue(model.vividPlaybackController.shouldPlayWhenReady, file: file, line: line)
    }

    // MARK: The remote's Play/Pause

    func testPlayPauseLandsOnTheSelectedTimeAndPlays() throws {
        let model = try selectingPlayer()
        model.togglePlayPause()
        assertPlaysFromChosenTime(model)
    }

    func testPlayPauseWithNothingMovedPlaysWithoutSeeking() throws {
        let model = try selectingPlayer(movedTo: nil)
        model.togglePlayPause()
        XCTAssertFalse(model.isScrubbing)
        XCTAssertNil(model.seekTargetTime)
        XCTAssertEqual(model.currentTime, 1_200)
        XCTAssertTrue(model.vividPlaybackController.shouldPlayWhenReady)
    }

    func testPlayPauseEndsAHoldSeekAndPlaysWhetherOrNotTheFilmWasPlaying() throws {
        for playing in [true, false] {
            let model = try holdSeekingPlayer(playing: playing)
            model.togglePlayPause()
            assertPlaysFromChosenTime(model)
        }
    }

    func testPlayPauseOutsideAChosenTimeIsUnchanged() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        model.togglePlayPause()
        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)

        // Skip presses still being gathered aren't a chosen time.
        let skipping = try PlayerPolishFixture.make(in: self).model
        skipping.skipForward()
        skipping.togglePlayPause()
        XCTAssertFalse(skipping.vividPlaybackController.shouldPlayWhenReady)
        XCTAssertTrue(skipping.isScrubbing, "The skip still lands by itself")
        XCTAssertNil(skipping.seekTargetTime)
    }

    // MARK: Now Playing

    func testNowPlayingCommandsFollowTheSameRule() throws {
        let selecting = try selectingPlayer()
        selecting.handleNowPlayingPlay()
        assertPlaysFromChosenTime(selecting)

        let toggled = try selectingPlayer()
        toggled.handleNowPlayingToggle()
        assertPlaysFromChosenTime(toggled)

        let holdSeeking = try holdSeekingPlayer(playing: true)
        holdSeeking.handleNowPlayingToggle()
        assertPlaysFromChosenTime(holdSeeking)
    }

    // MARK: Playback holds

    /// The press is the viewer's own Play, unlike the resume after Select.
    func testPlayPauseEndsAPlaybackHoldThatBeganDuringTheSelection() throws {
        let model = try selectingPlayer()
        hold.holdUntilPlay()
        model.togglePlayPause()
        assertPlaysFromChosenTime(model)
        XCTAssertFalse(hold.isHeld)
    }

    /// Nothing is loaded, so the seek has to reload.
    func testAReloadingSeekOpensPlayingAndTheGroupGetsOneSeekAndOnePlay() async throws {
        let model = try playerWithNothingLoaded()
        let transport = joinGroup(model)
        model.lastLoadRequest = model.nextEpisodeLoadRequest(contentId: "scrub", offlineDownloadId: nil)
        var reload: PlaybackStartOrigin?
        model.debugFreshLoadInterceptor = { _, origin in
            reload = origin
            return true
        }
        model.beginScrub(fraction: 0.25)
        model.updateScrub(fraction: 0.5)
        hold.holdUntilPlay()

        model.togglePlayPause()

        XCTAssertEqual(model.currentTime, 300)
        XCTAssertFalse(hold.isHeld)
        XCTAssertTrue(model.vividPlaybackController.shouldPlayWhenReady, "A reanchor reads this")
        XCTAssertEqual(transport.states.map(\.isPlaying), [false, true], "The seek, then one Play")
        XCTAssertEqual(try XCTUnwrap(transport.states.last).position, 300, accuracy: 1)
        await model.seekReplanTask?.value
        guard case .viewer = try XCTUnwrap(reload) else {
            return XCTFail("The reload is the viewer's own start")
        }
        XCTAssertTrue(hold.permitsPlay(try XCTUnwrap(reload)))
    }

    // MARK: Fixtures

    @MainActor
    private final class RecordingTransport: PrismTransport {
        let localPeerID: PrismPeerID = "this-device"
        private(set) var states: [PrismPlaybackState] = []

        func send(_ message: PrismWireMessage, to peer: PrismPeerID?) {
            if case .state(let state) = message.body { states.append(state) }
        }
    }

    private func playerWithNothingLoaded() throws -> PlayerViewModel {
        let model = PlayerViewModel()
        model.testRecorder = PlayerTestRecorder()
        model.currentWatchDetail = try PlayerPolishFixture.watchDetail(type: "movie")
        model.duration = 600
        model.currentTime = 100
        let retained = TeardownBox(model)
        addTeardownBlock { @MainActor in
            if let model = retained.object {
                model.cleanup()
                await model.waitForCleanupCompletion()
            }
            retained.object = nil
        }
        return model
    }

    private func joinGroup(_ model: PlayerViewModel) -> RecordingTransport {
        let transport = RecordingTransport()
        let coordinator = PrismSyncCoordinator(transport: transport, mayStartGroup: true)
        let title = PrismTitle(
            mediaType: .movie, tmdbId: "949", imdbId: "tt0113277",
            title: "Heat", year: 1995, durationSeconds: 10_200
        )
        PrismCenter.shared.attachForTesting(coordinator, player: model, title: title)
        coordinator.start(tickInterval: nil)
        addTeardownBlock { @MainActor in
            PrismCenter.shared.attachForTesting(nil, player: nil, title: nil)
            coordinator.stop()
        }
        return transport
    }

    // MARK: Left and Right clicks

    /// `scripts/ci/check-tv-remote-wheel.sh` has more orders and timings.
    func testAClickReportedTwiceCountsOnceHoweverFarApartTheReports() {
        var filter = TVArrowClickFilter()
        filter.pressBegan(sign: 1, at: 10)
        XCTAssertTrue(filter.counts(.move, sign: 1, at: 10))
        filter.pressEnded(sign: 1, at: 10.5)
        XCTAssertFalse(filter.counts(.tap, sign: 1, at: 10.5))

        filter.pressBegan(sign: 1, at: 11)
        filter.pressEnded(sign: 1, at: 11.1)
        XCTAssertTrue(filter.counts(.tap, sign: 1, at: 11.1))
        XCTAssertFalse(filter.counts(.move, sign: 1, at: 11.6), "A late move")
    }

    func testQuickClicksThroughDifferentHandlersAllCount() {
        var filter = TVArrowClickFilter()
        filter.pressBegan(sign: 1, at: 10)
        XCTAssertTrue(filter.counts(.move, sign: 1, at: 10))
        filter.pressEnded(sign: 1, at: 10.1)
        filter.pressBegan(sign: 1, at: 10.25)
        filter.pressEnded(sign: 1, at: 10.35)
        XCTAssertTrue(filter.counts(.tap, sign: 1, at: 10.35))
    }

    func testMovesWithNoPressAllCount() {
        var filter = TVArrowClickFilter()
        for move in 0..<5 {
            XCTAssertTrue(filter.counts(.move, sign: 1, at: 10 + Double(move) * 0.1))
        }
    }
}
#endif
