// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Prism while playback is held for a call, Siri, an alarm or lost
/// headphones: nothing the group does starts the player, a Play that was
/// refused is never sent to the group, and the viewer's own Play joins the
/// group where it is now.
///
/// A real `PrismSyncCoordinator` drives a real `PlayerViewModel` through
/// `PrismCenter`, with a recording transport in place of SharePlay, so the
/// player's own hooks (`prismNote`, `prismApply`, its snapshot) are the
/// ones under test. `PrismSyncEngineTests` and `PrismSyncCoordinatorTests`
/// cover the same rules with a stand-in player.
@MainActor
final class PrismHoldTests: XCTestCase {
    private static let groupTitle = PrismTitle(
        mediaType: .movie, tmdbId: "949", imdbId: "tt0113277",
        title: "Heat", year: 1995, durationSeconds: 10_200
    )
    private let peer: PrismPeerID = "peer-device"

    /// Records everything the coordinator sends.
    @MainActor
    private final class RecordingTransport: PrismTransport {
        let localPeerID: PrismPeerID = "this-device"
        private(set) var sent: [PrismWireMessage] = []

        func send(_ message: PrismWireMessage, to peer: PrismPeerID?) {
            sent.append(message)
        }

        func clear() {
            sent.removeAll()
        }

        var states: [PrismPlaybackState] {
            sent.compactMap { message -> PrismPlaybackState? in
                guard case .state(let state) = message.body else { return nil }
                return state
            }
        }
    }

    private struct Session {
        let coordinator: PrismSyncCoordinator
        let transport: RecordingTransport
    }

    private struct LoadedPlayer {
        let model: PlayerViewModel
        let controller: VividPlaybackController
    }

    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        PrismCenter.shared.attachForTesting(nil, player: nil, title: nil)
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    // MARK: Fixtures

    private func wait(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }

    /// Long enough for a Play that shouldn't happen to have shown.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(400))
    }

    /// After `settle()`: the engine hasn't started, and it comes to rest
    /// paused. A seek still landing reads `seeking` for a moment.
    private func assertStaysPaused(
        _ player: LoadedPlayer, _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        XCTAssertFalse(player.controller.shouldPlayWhenReady, message, file: file, line: line)
        XCTAssertNotEqual(player.controller.engine.state, .playing, message, file: file, line: line)
        try await wait("Comes to rest paused. \(message)", file: file, line: line) {
            player.controller.engine.state == .paused
        }
        XCTAssertFalse(player.model.isPlaying, message, file: file, line: line)
    }

    /// The fixture's player with thirty seconds of real, muted sound loaded
    /// and playing, so its load is committed and a hold can pause it.
    private func openPlayer() async throws -> LoadedPlayer {
        let file = try PlaybackHoldFixture.audioFile(seconds: 30)
        let model = try PlayerPolishFixture.make(in: self).model
        let controller: VividPlaybackController = model.vividPlaybackController
        let window = PlaybackHoldFixture.window(for: controller.engine)
        addTeardownBlock { @MainActor in
            window.isHidden = true
            window.rootViewController = nil
            try? FileManager.default.removeItem(at: file)
        }
        controller.setMuted(true)
        // The fixture's made-up position and length give way to the real
        // file's, which the model then follows.
        model.duration = 0
        model.currentTime = 0
        let epoch = controller.beginLoad(try VividLoadSpec(offlineURL: file, startPosition: 0, audioOnly: true))
        model.activeVividLoadEpoch = epoch
        model.establishedVividLoadEpoch = epoch
        model.startedVividLoadEpoch = epoch
        try await controller.finishLoad(epoch)
        controller.play()
        try await wait("The player plays") {
            model.isPlaying && controller.engine.state == .playing && model.duration > 0
        }
        return LoadedPlayer(model: model, controller: controller)
    }

    /// A player with a title named and nothing loaded, so no seek can be
    /// reached without a reload. It has no load request, so that reload
    /// asks no server for anything.
    private func makePlayerWithNothingLoaded() throws -> PlayerViewModel {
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

    /// Runs a coordinator against `model` as a session would. The test
    /// ticks by hand, so a tick never stands in for what is being tested.
    private func joinGroup(_ model: PlayerViewModel, mayStartGroup: Bool) -> Session {
        let transport = RecordingTransport()
        let coordinator = PrismSyncCoordinator(transport: transport, mayStartGroup: mayStartGroup)
        PrismCenter.shared.attachForTesting(coordinator, player: model, title: Self.groupTitle)
        coordinator.start(tickInterval: nil)
        // Registered after the player's own teardown, so it runs before it.
        addTeardownBlock { @MainActor in
            PrismCenter.shared.attachForTesting(nil, player: nil, title: nil)
            coordinator.stop()
        }
        return Session(coordinator: coordinator, transport: transport)
    }

    private func groupState(_ counter: UInt64, playing: Bool, position: Double) -> PrismWireMessage {
        PrismWireMessage(.state(PrismPlaybackState(
            revision: PrismRevision(counter: counter, origin: peer), title: Self.groupTitle,
            isPlaying: playing, position: position, anchorTime: PrismSyncCoordinator.systemClock(), rate: 1
        )))
    }

    // MARK: The group's Play

    func testAGroupPlayNeverStartsAHeldPlayer() async throws {
        let player = try await openPlayer()
        let model = player.model
        let session = joinGroup(model, mayStartGroup: false)
        session.coordinator.receive(groupState(1, playing: true, position: model.currentTime), from: peer)
        XCTAssertNotNil(model.prismSnapshot.title, "The player shows the group's title")

        player.controller.audioSessionChanged(.interruptionBegan)
        try await wait("The hold pauses the player") {
            !model.isPlaying && player.controller.engine.state == .paused
        }
        XCTAssertTrue(model.prismSnapshot.isLocallyHeld)
        let heldAt = model.currentTime

        // The group pauses, then plays again from well ahead.
        session.coordinator.receive(groupState(2, playing: false, position: heldAt), from: peer)
        session.coordinator.receive(groupState(3, playing: true, position: heldAt + 12), from: peer)
        session.coordinator.tick()
        // The player's first picture after a reload asks for the state again.
        PrismCenter.shared.playerStarted(model)
        session.coordinator.tick()
        // And the command itself, however it reached the player.
        model.prismApply(.play)

        try await settle()
        try await assertStaysPaused(player, "The group's Play is never the viewer's")
        XCTAssertTrue(player.controller.isLocallyHeld, "And it doesn't end the hold")
        XCTAssertNil(model.seekTargetTime, "The group's position isn't applied either")
        XCTAssertEqual(model.currentTime, heldAt, accuracy: 0.5)
        XCTAssertEqual(session.transport.states, [], "Nothing is sent to the group about it")

        // The viewer's own Play ends the hold and joins the group where it
        // is now, sending nothing to a group that played all along.
        model.togglePlayPause()
        XCTAssertFalse(player.controller.isLocallyHeld)
        XCTAssertTrue(player.controller.shouldPlayWhenReady)
        XCTAssertGreaterThan(model.currentTime, heldAt + 10, "Moved to the group's position")
        try await wait("Play starts it again") { model.isPlaying }
        XCTAssertEqual(session.transport.states, [])
    }

    func testAGroupPlayStartsAPausedPlayerAsBeforeWithoutAHold() async throws {
        let player = try await openPlayer()
        let model = player.model
        let session = joinGroup(model, mayStartGroup: false)
        session.coordinator.receive(groupState(1, playing: true, position: model.currentTime), from: peer)

        session.coordinator.receive(groupState(2, playing: false, position: model.currentTime), from: peer)
        try await wait("The group's pause") { !model.isPlaying && player.controller.engine.state == .paused }
        XCTAssertFalse(player.controller.isLocallyHeld)

        session.coordinator.receive(groupState(3, playing: true, position: model.currentTime), from: peer)
        XCTAssertTrue(player.controller.shouldPlayWhenReady)
        try await wait("The group's play") { model.isPlaying && player.controller.engine.state == .playing }
        XCTAssertEqual(session.transport.states, [], "Applied changes are never sent back")
    }

    // MARK: A hold shorter than a tick

    func testAHoldShorterThanATickStillPutsThePlayerBehindTheGroup() async throws {
        let player = try await openPlayer()
        let model = player.model
        let session = joinGroup(model, mayStartGroup: false)
        session.coordinator.receive(groupState(1, playing: true, position: model.currentTime), from: peer)
        XCTAssertNil(model.seekTargetTime, "In step: joining moved nothing")

        // A call comes and is declined, and the viewer plays again, with no
        // tick in between: only the hold's own announcement tells Prism.
        player.controller.audioSessionChanged(.interruptionBegan)
        try await wait("The hold pauses the player") { !model.isPlaying }
        let heldAt = model.currentTime
        model.togglePlayPause()

        XCTAssertFalse(player.controller.isLocallyHeld)
        let target = try XCTUnwrap(model.seekTargetTime, "The Play joins the group where it is now")
        XCTAssertEqual(target, heldAt, accuracy: 3, "The group is only moments ahead")
        XCTAssertEqual(session.transport.states, [], "Nothing is sent: the group played all along")
        try await wait("Play starts it again") { model.isPlaying }
    }

    // MARK: Committing a scrub

    /// Select on the Apple TV timeline pauses and starts a selection, as
    /// `pauseForTimelineSelection` and the scrubber do. The pause is the
    /// viewer's, so the group pauses with it.
    private func beginTimelineSelection(_ player: LoadedPlayer) async throws {
        player.controller.pause()
        player.model.prismNote(.pause)
        try await wait("The selection pauses") { !player.model.isPlaying }
        player.model.beginScrub(fraction: player.model.currentTime / player.model.duration)
    }

    func testCommittingAScrubThatBeganWhilePlayingDoesNotResumeWhileHeld() async throws {
        let player = try await openPlayer()
        let model = player.model
        let session = joinGroup(model, mayStartGroup: true)
        session.coordinator.tick()
        XCTAssertEqual(session.transport.states.map(\.isPlaying), [true], "This device's playback is the group's")
        try await beginTimelineSelection(player)

        // A call comes while the viewer is choosing a time.
        player.controller.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(player.controller.isLocallyHeld)
        model.updateScrub(fraction: 12 / model.duration)
        session.transport.clear()
        model.endScrub(resumePlayback: true)

        XCTAssertEqual(model.currentTime, 12, accuracy: 0.001, "The seek itself is the viewer's and lands")
        XCTAssertEqual(session.transport.states.map(\.isPlaying), [false], "The seek is sent, and no Play")
        try await settle()
        try await assertStaysPaused(player, "The resume chosen before the call isn't a Play")
        XCTAssertTrue(player.controller.isLocallyHeld)
        XCTAssertEqual(session.coordinator.groupState?.isPlaying, false)
    }

    func testCallEndingDuringSelectionPreventsResumeWithOrWithoutMovement() async throws {
        let player = try await openPlayer()
        let model = player.model
        let session = joinGroup(model, mayStartGroup: true)
        session.coordinator.tick()
        for moved in [true, false] {
            try await beginTimelineSelection(player)
            player.controller.audioSessionChanged(.interruptionBegan)
            player.controller.audioSessionChanged(.interruptionEnded)
            XCTAssertFalse(player.controller.isLocallyHeld)
            if moved { model.updateScrub(fraction: 12 / model.duration) }
            session.transport.clear()
            model.endScrub(resumePlayback: true, shouldSeek: moved)
            XCTAssertEqual(session.transport.states.map(\.isPlaying), moved ? [false] : [])
            try await settle()
            try await assertStaysPaused(player, "Select isn't a new Play")
            model.togglePlayPause()
            try await wait("A new Play still works") { model.isPlaying }
        }
    }

    func testScrubReloadKeepsTheGenerationFromSelect() async throws {
        let model = try makePlayerWithNothingLoaded()
        let session = joinGroup(model, mayStartGroup: true)
        model.lastLoadRequest = model.nextEpisodeLoadRequest(contentId: "scrub", offlineDownloadId: nil)
        let hold = VividPlaybackHold.shared
        let generation = hold.generation
        hold.audioSessionChanged(.interruptionBegan)
        hold.audioSessionChanged(.interruptionEnded)
        // The controls may receive the request after Select paused the player.
        model.beginScrub(fraction: 0.5, holdGeneration: generation)
        var reload: PlaybackStartOrigin?
        model.debugFreshLoadInterceptor = { _, origin in
            reload = origin
            return true
        }
        model.endScrub(resumePlayback: true)
        await model.seekReplanTask?.value
        XCTAssertFalse(hold.permitsPlay(try XCTUnwrap(reload)))
        XCTAssertEqual(session.transport.states.map(\.isPlaying), [false])
    }

    func testCommittingAScrubThatBeganWhilePlayingResumesAsBeforeWithoutAHold() async throws {
        let player = try await openPlayer()
        let model = player.model
        let session = joinGroup(model, mayStartGroup: true)
        session.coordinator.tick()
        try await beginTimelineSelection(player)

        model.updateScrub(fraction: 12 / model.duration)
        session.transport.clear()
        model.endScrub(resumePlayback: true)

        XCTAssertTrue(player.controller.shouldPlayWhenReady)
        XCTAssertEqual(session.transport.states.map(\.isPlaying), [false, true], "The seek, then the Play")
        try await wait("The scrub resumes") { model.isPlaying }
    }

    // MARK: A scrub that reloads

    /// A scrub outside what is loaded reloads instead of playing, and its
    /// resume used to be reported to the group whatever became of it.
    func testAReloadingScrubCommitWhileHeldSendsNoPlay() throws {
        let model = try makePlayerWithNothingLoaded()
        let session = joinGroup(model, mayStartGroup: true)
        VividPlaybackHold.shared.holdUntilPlay()
        XCTAssertTrue(model.prismSnapshot.isLocallyHeld, "The hold is the app's, whichever player it began on")

        model.beginScrub(fraction: 0.5)
        model.endScrub(resumePlayback: true)

        XCTAssertEqual(model.currentTime, 300)
        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)
        XCTAssertEqual(session.transport.states.map(\.isPlaying), [false], "The seek is sent, and no Play")
        XCTAssertTrue(VividPlaybackHold.shared.isHeld)
    }

    func testAReloadingScrubCommitSendsItsPlayAsBeforeWithoutAHold() throws {
        let model = try makePlayerWithNothingLoaded()
        let session = joinGroup(model, mayStartGroup: true)

        model.beginScrub(fraction: 0.5)
        model.endScrub(resumePlayback: true)

        XCTAssertEqual(model.currentTime, 300)
        XCTAssertEqual(session.transport.states.map(\.isPlaying), [false, true], "The seek, then the Play")
    }

    // MARK: The group's title, loaded during a hold

    func testOutgoingPlaybackCannotReleaseGroupPlayWhileTheNextTitleLoads() async throws {
        let player = try await openPlayer()
        let model = player.model
        let session = joinGroup(model, mayStartGroup: false)
        let coordinator = session.coordinator
        coordinator.receive(groupState(1, playing: true, position: model.currentTime), from: peer)
        let detail = try nextEpisode()
        let title = await PrismTitleBuilder.title(for: detail, durationSeconds: 2)
        coordinator.receive(PrismWireMessage(.state(PrismPlaybackState(
            revision: PrismRevision(counter: 2, origin: peer), title: try XCTUnwrap(title),
            isPlaying: true, position: 0, anchorTime: PrismSyncCoordinator.systemClock(), rate: 1
        ))), from: peer)
        let prepared = try preparedVideo(detail)
        model.testRecorder?.prepareFreshPlayback = { [weak model] _ in
            let model = try XCTUnwrap(model)
            XCTAssertFalse(model.prismSnapshot.isReady)
            XCTAssertFalse(model.isPlaying)
            let hold = VividPlaybackHold.shared
            hold.audioSessionChanged(.interruptionBegan)
            hold.audioSessionChanged(.interruptionEnded)
            XCTAssertFalse(hold.isHeld)
            coordinator.tick()
            XCTAssertTrue(coordinator.groupPlayHeld)
            return prepared
        }
        model.prismLoad(contentId: detail.contentId, fileId: nil, position: 0)
        XCTAssertFalse(model.isPlaying)
        await model.freshLoadTask?.value
        try await wait("The group's new title is ready") { model.prismSnapshot.isReady }
        XCTAssertEqual(model.prismSnapshot.title?.episodeNumber, 2)
        coordinator.requestReapply()
        try await settle()
        try await assertStaysPaused(player, "The old title's Play expired during the call")
        XCTAssertTrue(coordinator.groupPlayHeld)
        XCTAssertEqual(session.transport.states, [])
    }

    /// `prismLoad`, a renewal and a seek's reload all end in a fresh load
    /// that isn't the viewer's (`startOrigin: .automatic`). A fresh load
    /// needs a server, so this opens the title through `loadVivid`, the
    /// step a fresh load ends in, with that same origin.
    func testAGroupsTitleLoadedWhileHeldOpensPausedAndTheGroupDoesNotStartIt() async throws {
        try await checkGroupTitleLoad(callEnded: false)
    }

    func testGroupPlayStaysHeldWhenTheCallEndsBeforeEngineStartup() async throws {
        try await checkGroupTitleLoad(callEnded: true)
    }

    private func preparedVideo(_ detail: WatchDetail) throws -> PreparedPlayback {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "v3_h264_aac", withExtension: "mp4"))
        let version = FileVersion(
            fileId: 42, fileName: "v3_h264_aac.mp4", resolution: "160x90", codecVideo: "h264",
            codecAudio: "aac", hdr: false, container: "mp4", fileSize: 1_000, duration: 2,
            bitrate: 40_000, videoTracks: nil, audioTracks: nil, subtitleTracks: nil, chapters: nil,
            intro: nil, credits: nil, recap: nil
        )
        return PreparedPlayback(
            watchDetail: detail, selectedVersion: version,
            session: PlaybackSessionResponse(
                sessionId: "prism-hold-session", userId: nil, profileId: nil, mediaFileId: 42,
                playMethod: "DirectPlay", position: 0, isPaused: false, streamUrl: url.absoluteString,
                audioTrackIndex: nil, durationSeconds: 2, subtitleUrls: nil, playbackInfo: nil
            )
        )
    }

    private func checkGroupTitleLoad(callEnded: Bool) async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "v3_h264_aac", withExtension: "mp4"))
        let model = try makePlayerWithNothingLoaded()
        let controller: VividPlaybackController = model.vividPlaybackController
        let player = LoadedPlayer(model: model, controller: controller)
        let window = PlaybackHoldFixture.window(for: controller.engine)
        addTeardownBlock { @MainActor in
            window.isHidden = true
            window.rootViewController = nil
        }
        controller.setMuted(true)
        let detail = try XCTUnwrap(model.currentWatchDetail)
        let prepared = try preparedVideo(detail)
        // A downloaded file, so no server is asked for anything.
        model.offlinePlaybackContext = .init(downloadId: "prism-hold-download", mediaItemId: detail.contentId)
        model.activePlaybackSessionId = "offline-prism-hold-download"
        model.currentSelectedVersion = prepared.selectedVersion
        model.duration = 0
        model.currentTime = 0

        // Held (headphones lost on the title before, say) with the group
        // already playing its next title.
        let hold = VividPlaybackHold.shared
        if !callEnded { hold.holdUntilPlay() }
        let session = joinGroup(model, mayStartGroup: false)
        session.coordinator.receive(groupState(1, playing: true, position: 0), from: peer)
        if callEnded {
            hold.audioSessionChanged(.interruptionBegan)
            hold.audioSessionChanged(.interruptionEnded)
            XCTAssertFalse(hold.isHeld)
            XCTAssertTrue(session.coordinator.groupPlayHeld)
        }

        try await model.loadVivid(
            prepared: prepared,
            streamRequest: StreamRequest(url: url, headers: [:], serverUrl: ""),
            expectedStreamLoadGeneration: model.streamLoadGeneration,
            shouldPlayWhenReady: true,
            startOrigin: .automatic
        )
        XCTAssertFalse(controller.shouldPlayWhenReady, "A load that isn't the viewer's opens paused")

        // The first picture asks for the group's state again, and ticks follow.
        PrismCenter.shared.playerStarted(model)
        session.coordinator.tick()
        session.coordinator.tick()
        try await settle()
        try await assertStaysPaused(player, "Neither the load nor the group's state plays it")
        XCTAssertEqual(controller.isLocallyHeld, !callEnded)
        XCTAssertEqual(session.transport.states, [])

        // The viewer's own Play starts it. Out of the session first, as
        // the group is by now past the end of this two-second picture.
        PrismCenter.shared.attachForTesting(nil, player: nil, title: nil)
        model.togglePlayPause()
        XCTAssertFalse(controller.isLocallyHeld)
        try await wait("Play starts it") { controller.engine.state == .playing }
    }

    // MARK: This device's next title, announced during a hold

    /// The episode the player moves on to. It names its series itself, so
    /// working out what to call it for the group asks no server anything.
    private func nextEpisode() throws -> WatchDetail {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(WatchDetail.self, from: Data("""
            {"content_id":"prism-hold-next","type":"episode","title":"Second",
             "series_title":"Fixture series","season_number":1,"episode_number":2}
            """.utf8))
    }

    /// The player publishes its next title, as Next Up, a queue or an intro
    /// moving on to the film does, through `PrismCenter.playerPrepared`.
    /// The group hears of it a moment later, once the title has been worked
    /// out, so `betweenPreparingAndAnnouncing` runs with it still unsent.
    private func announcedNextTitle(
        betweenPreparingAndAnnouncing: (PlayerViewModel) -> Void = { _ in }
    ) async throws -> (announced: PrismPlaybackState, session: Session) {
        let model = try makePlayerWithNothingLoaded()
        let session = joinGroup(model, mayStartGroup: false)
        session.coordinator.receive(groupState(1, playing: true, position: 100), from: peer)
        session.transport.clear()

        model.currentWatchDetail = try nextEpisode()
        let start = model.vividPlaybackController.pendingStart(.automatic)
        PrismCenter.shared.playerPrepared(model, start: start)
        XCTAssertEqual(session.transport.states, [], "Not announced yet")
        betweenPreparingAndAnnouncing(model)

        try await wait("The title is announced") { !session.transport.states.isEmpty }
        XCTAssertEqual(session.transport.states.count, 1)
        return (try XCTUnwrap(session.transport.states.first), session)
    }

    func testATitlePreparedBeforeAHoldBeganIsAnnouncedToTheGroupPaused() async throws {
        // A Next Up countdown ran out with nothing held, and a call began
        // while the next episode was on its way: it opens paused here, so
        // the group mustn't be told it plays.
        let (announced, session) = try await announcedNextTitle { _ in
            XCTAssertFalse(VividPlaybackHold.shared.isHeld)
            VividPlaybackHold.shared.holdUntilPlay()
        }
        XCTAssertEqual(announced.title.episodeNumber, 2)
        XCTAssertFalse(announced.isPlaying, "Or every other device would start it")
        XCTAssertEqual(session.coordinator.groupState?.isPlaying, false)
        XCTAssertTrue(VividPlaybackHold.shared.isHeld, "Announcing it doesn't end the hold")
    }

    func testCallEndingBeforeTheTitleAnnouncementStillAnnouncesPaused() async throws {
        let (announced, session) = try await announcedNextTitle { model in
            model.vividPlaybackController.audioSessionChanged(.interruptionBegan)
            model.vividPlaybackController.audioSessionChanged(.interruptionEnded)
            XCTAssertFalse(VividPlaybackHold.shared.isHeld)
        }
        XCTAssertEqual(announced.title.episodeNumber, 2)
        XCTAssertFalse(announced.isPlaying)
        session.coordinator.requestReapply()
        XCTAssertEqual(session.coordinator.groupState?.isPlaying, false)
    }

    func testPlayAfterACallSupersedesTheStartWaitingForItsTitle() async throws {
        let (announced, _) = try await announcedNextTitle { model in
            model.vividPlaybackController.audioSessionChanged(.interruptionBegan)
            model.vividPlaybackController.audioSessionChanged(.interruptionEnded)
            model.togglePlayPause()
        }
        XCTAssertTrue(announced.isPlaying)
    }

    func testATitlePreparedDuringAHoldIsAnnouncedToTheGroupPaused() async throws {
        VividPlaybackHold.shared.holdUntilPlay()
        let (announced, session) = try await announcedNextTitle()
        XCTAssertEqual(announced.title.episodeNumber, 2)
        XCTAssertFalse(announced.isPlaying)
        XCTAssertEqual(session.coordinator.groupState?.isPlaying, false)
    }

    func testATitleChangeIsAnnouncedPlayingAsBeforeWithoutAHold() async throws {
        let (announced, session) = try await announcedNextTitle()
        XCTAssertEqual(announced.title.episodeNumber, 2)
        XCTAssertTrue(announced.isPlaying)
        XCTAssertEqual(session.coordinator.groupState?.isPlaying, true)
    }
}
