// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// During a playback hold (a call, Siri, an alarm, lost headphones) nothing
/// automatic plays on: Next Up's counts and its end-of-episode shortcut, the
/// credits prompt, cinema intros, the automatic skips and a server's or an
/// administrator's Play. The viewer's own Play Now, Keep Watching and Skip
/// still do, and the Sleep Timer goes its own way.
///
/// The hold is put in place the way the controller does it: paused until
/// Play (`holdUntilPlay` and the ordinary pause) for a player that was
/// playing, or `interruptionBegan` over one already paused.
@MainActor
final class NextUpHoldTests: XCTestCase {
    private var hold: VividPlaybackHold { .shared }

    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    // MARK: Fixtures

    /// The fresh loads a player asked for, each with who asked. They stop
    /// there, so no test reaches a server.
    @MainActor
    private final class Starts {
        struct Start: Equatable {
            let contentId: String
            let origin: PlaybackStartOrigin
        }

        private(set) var all: [Start] = []

        func record(_ contentId: String, _ origin: PlaybackStartOrigin) {
            all.append(Start(contentId: contentId, origin: origin))
        }
    }

    private func recordStarts(of model: PlayerViewModel) -> Starts {
        let starts = Starts()
        model.debugFreshLoadInterceptor = { request, origin in
            starts.record(request.contentId, origin)
            return true
        }
        return starts
    }

    private func player(position: Double) throws -> (model: PlayerViewModel, epoch: VividPlaybackController.LoadEpoch, starts: Starts) {
        let fixture = try PlayerPolishFixture.make(in: self, position: position)
        // A Play in these tests never asks the simulator for its audio session.
        fixture.model.vividPlaybackController.activateAudioSession = { true }
        return (fixture.model, fixture.epoch, recordStarts(of: fixture.model))
    }

    /// A call or lost headphones over a player that was playing.
    private func holdPlayback(of model: PlayerViewModel) {
        hold.holdUntilPlay()
        model.vividPlaybackController.pause()
        model.isPlaying = false
    }

    private func loadSpec() throws -> VividLoadSpec {
        try VividLoadSpec(
            directURL: try XCTUnwrap(URL(string: "https://media.example.invalid/next.mp4")),
            headers: [:], startPosition: 0, audioOnly: false, panelIsInHDRMode: false
        )
    }

    private func wait(
        _ what: String, seconds: Double = 5, file: StaticString = #filePath, line: UInt = #line,
        until condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }

    private func command(_ name: String, admin: Bool = false) throws -> PlaybackRealtimeCommandEnvelope {
        let issuer = admin ? #","issued_by":{"kind":"admin"}"# : ""
        let message = #"{"type":"command","command_id":"c-\#(name)","session_id":"fixture-session","name":"\#(name)"\#(issuer),"payload":{"position":30}}"#
        // A fixture the parser refuses is a failure, never a skip: the hold
        // assertions after it would otherwise go unrun.
        guard case .command(let parsed)? = parsePlaybackRealtimeInboundMessage(Data(message.utf8)) else {
            XCTFail("The \(name) command fixture should parse as a command")
            throw CommandFixtureError.notACommand(name)
        }
        return parsed
    }

    private enum CommandFixtureError: Error {
        case notACommand(String)
    }

    // MARK: The count before the end

    func testTheLastMomentsOfThePromptDoNotPlayOnDuringAHold() throws {
        let (model, _, starts) = try player(position: 3_599.9)
        // The hold's pause has been issued, and the player still reads as
        // playing for one more time report.
        hold.holdUntilPlay()
        model.vividPlaybackController.pause()

        model.updateNextUpPresentation(for: 3_599.9)
        model.updateNextUpPresentation(for: 3_599.9)

        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertEqual(starts.all, [])
        XCTAssertEqual(model.lastLoadRequest?.contentId, PlayerPolishFixture.contentId)
        XCTAssertFalse(model.nextUpAutoplayCancelled)
        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)
        XCTAssertTrue(hold.isHeld)

        // The viewer's Play ends the hold, and the same report then plays on
        // as it always has.
        model.vividPlaybackController.play()
        model.updateNextUpPresentation(for: 3_599.9)
        XCTAssertEqual(starts.all, [.init(contentId: PlayerPolishFixture.nextContentId, origin: .automatic)])
    }

    func testWithoutAHoldTheLastMomentsOfThePromptPlayOn() throws {
        let (model, _, starts) = try player(position: 3_599.9)
        model.updateNextUpPresentation(for: 3_599.9)
        XCTAssertEqual(starts.all, [.init(contentId: PlayerPolishFixture.nextContentId, origin: .automatic)])
    }

    // MARK: The end of the episode

    func testAnEndWithThePromptUpDoesNotPlayOnDuringAHold() throws {
        let (model, epoch, starts) = try player(position: 3_590)
        model.updateNextUpPresentation(for: 3_590)
        XCTAssertEqual(model.nextUpCountdownSeconds, 10)
        holdPlayback(of: model)
        // Inside the window that confirms a natural end.
        model.currentTime = 3_597

        model.handleVividEvent(.init(epoch: epoch, event: .ended))

        // The postroll shows, with no count and nothing loaded.
        XCTAssertTrue(model.hasReachedEndOfFile)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertTrue(model.nextUpScreenVideoEnded)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertNil(model.nextUpCountdownSeconds)
        XCTAssertEqual(starts.all, [])
        XCTAssertTrue(hold.isHeld)
        // Autoplay is still the viewer's setting and wasn't cancelled.
        XCTAssertTrue(model.settings.autoPlayNextEpisode)
        XCTAssertFalse(model.nextUpAutoplayCancelled)
    }

    func testWithoutAHoldAnEndWithThePromptUpPlaysOn() throws {
        let (model, epoch, starts) = try player(position: 3_590)
        model.updateNextUpPresentation(for: 3_590)
        model.currentTime = 3_597

        model.handleVividEvent(.init(epoch: epoch, event: .ended))

        XCTAssertEqual(starts.all, [.init(contentId: PlayerPolishFixture.nextContentId, origin: .automatic)])
    }

    // MARK: The timed count

    func testALateCandidateAfterACallWaitsForPlayNow() throws {
        let (model, epoch, starts) = try player(position: 3_597)
        let candidate = try XCTUnwrap(model.nextUpEpisode)
        model.nextUpEpisode = nil
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
        XCTAssertTrue(model.nextUpScreenVideoEnded)
        hold.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(hold.audioInterrupted)
        hold.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(hold.isHeld)

        model.nextUpEpisode = candidate
        model.startNextUpCountdownIfNeeded()
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertNil(model.nextUpCountdownSeconds)
        model.playNextEpisodeNow()
        XCTAssertEqual(starts.all.map(\.contentId), [PlayerPolishFixture.nextContentId])
    }

    func testALateCandidateWithoutACallStartsTheCount() throws {
        let (model, epoch, _) = try player(position: 3_597)
        let candidate = try XCTUnwrap(model.nextUpEpisode)
        model.nextUpEpisode = nil
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
        model.nextUpEpisode = candidate
        model.startNextUpCountdownIfNeeded()
        XCTAssertNotNil(model.nextUpCountdownTask)
    }

    func testATimedCountStopsWhenAHoldBeginsAndDoesNotComeBack() async throws {
        let (model, epoch, starts) = try player(position: 3_597)
        // The episode ends with no prompt up, so the ten-second count starts.
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
        XCTAssertTrue(model.nextUpScreenVideoEnded)
        XCTAssertNotNil(model.nextUpCountdownTask)
        XCTAssertEqual(model.nextUpCountdownSeconds, PlayerViewModel.nextUpCountdownDefaultSeconds)

        // A call over the ended, paused player.
        hold.interruptionBegan()
        try await wait("the count to stop at its next second") { model.nextUpCountdownTask == nil }

        XCTAssertNil(model.nextUpCountdownSeconds)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertEqual(starts.all, [])
        XCTAssertFalse(model.nextUpAutoplayCancelled)

        // The call ends, and nothing brings the count back by itself.
        hold.interruptionEnded()
        XCTAssertFalse(hold.isHeld)
        try await Task.sleep(for: .milliseconds(1_200))
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertEqual(starts.all, [])

        // The viewer's Play Now plays on.
        model.playNextEpisodeNow()
        XCTAssertEqual(starts.all.map(\.contentId), [PlayerPolishFixture.nextContentId])
    }

    /// A call that begins and ends between two seconds of the count still
    /// stops it for good.
    func testAHoldThatEndsBetweenTwoSecondsOfTheCountStillStopsIt() async throws {
        let (model, epoch, starts) = try player(position: 3_597)
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
        XCTAssertNotNil(model.nextUpCountdownTask)

        hold.interruptionBegan()
        hold.interruptionEnded()
        XCTAssertFalse(hold.isHeld)

        try await wait("the count to stop at its next second") { model.nextUpCountdownTask == nil }
        XCTAssertNil(model.nextUpCountdownSeconds)
        try await Task.sleep(for: .milliseconds(1_200))
        XCTAssertEqual(starts.all, [], "Nothing plays on")
        XCTAssertTrue(model.showNextUpScreen)
    }

    func testNoTimedCountStartsDuringAHold() throws {
        let (model, epoch, starts) = try player(position: 3_597)
        hold.interruptionBegan()

        model.handleVividEvent(.init(epoch: epoch, event: .ended))

        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertTrue(model.nextUpScreenVideoEnded)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertNil(model.nextUpCountdownSeconds)
        XCTAssertEqual(starts.all, [])
    }

    func testTheCreditsCountStopsWhenAHoldBegins() async throws {
        let (model, _, starts) = try player(position: 3_400)
        model.creditsRange = TimeRange(start: 3_390, end: 3_598)
        model.updateNextUpPresentation(for: 3_400)
        XCTAssertEqual(model.nextUpPresentationSource, .credits)
        XCTAssertNotNil(model.nextUpCountdownTask)

        holdPlayback(of: model)
        try await wait("the count to stop at its next second") { model.nextUpCountdownTask == nil }

        XCTAssertNil(model.nextUpCountdownSeconds)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertEqual(starts.all, [])
        XCTAssertTrue(hold.isHeld)
    }

    func testTurningAutoplayBackOnStartsNoCountDuringAHold() throws {
        let (model, epoch, starts) = try player(position: 3_597)
        model.nextUpAutoplayCancelled = true
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
        XCTAssertNil(model.nextUpCountdownTask)
        hold.interruptionBegan()

        model.setNextUpAutoPlayEnabled(true)

        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertNil(model.nextUpCountdownSeconds)
        XCTAssertEqual(starts.all, [])

        // With the call over, the same switch starts the count as before.
        hold.interruptionEnded()
        model.setNextUpAutoPlayEnabled(true)
        XCTAssertNotNil(model.nextUpCountdownTask)
        model.cancelNextUpAutoPlay()
    }

    // MARK: The viewer's own actions

    func testPlayNowDuringAHoldPlaysOnAndEndsTheHold() throws {
        let (model, epoch, starts) = try player(position: 3_590)
        model.updateNextUpPresentation(for: 3_590)
        let before = hold.viewerStamp()
        holdPlayback(of: model)
        model.currentTime = 3_597
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
        XCTAssertEqual(starts.all, [])

        // Something the viewer did before the hold began doesn't count.
        model.playNextEpisode(startOrigin: .viewer(before))
        XCTAssertEqual(starts.all, [])

        model.playNextEpisodeNow()
        // The press itself ends the hold, before any load reaches the
        // controller (which would end it too).
        XCTAssertFalse(hold.isHeld, "Play Now ends the hold at the press")

        let start = try XCTUnwrap(starts.all.first)
        XCTAssertEqual(starts.all.count, 1)
        XCTAssertEqual(start.contentId, PlayerPolishFixture.nextContentId)
        XCTAssertEqual(start.origin, .viewer(hold.viewerStamp()))
        XCTAssertTrue(hold.permitsPlay(start.origin))
        // The load that origin reaches the controller with plays.
        model.vividPlaybackController.beginLoad(try loadSpec(), shouldPlayWhenReady: true, origin: start.origin)
        XCTAssertTrue(model.vividPlaybackController.shouldPlayWhenReady)
    }

    func testKeepWatchingDuringAHoldPlaysAndEndsTheHold() throws {
        let (model, _, starts) = try player(position: 3_590)
        model.updateNextUpPresentation(for: 3_590)
        XCTAssertTrue(model.showNextUpScreen)
        holdPlayback(of: model)

        XCTAssertTrue(model.keepWatchingCurrentEpisode())

        XCTAssertFalse(model.showNextUpScreen)
        XCTAssertTrue(model.vividPlaybackController.shouldPlayWhenReady)
        XCTAssertFalse(hold.isHeld)
        XCTAssertEqual(starts.all, [])
    }

    /// The title ended under a hold, whose pause dropped the play intent,
    /// and the last ten seconds are outside what the stream can seek to. The
    /// reload that seek causes opens playing, as Keep Watching is a Play.
    func testKeepWatchingAfterTheEndDuringAHoldPlaysTheReloadItsSeekCauses() async throws {
        let (model, _, starts) = try player(position: 3_599)
        // A stream that can't seek, so the rewind needs another load.
        let stream = try VividLoadSpec(
            validating: PlaybackEndFixtures.plan(
                sessionId: "fixture-session", durationSeconds: PlayerPolishFixture.duration, canSeekAnywhere: false),
            sessionID: "fixture-session",
            matchContentEnabled: false,
            sourceURLOverride: URL(string: "https://media.example.invalid/stream/fixture-session"),
            panelIsInHDRMode: false
        )
        let epoch = model.vividPlaybackController.beginLoad(stream, shouldPlayWhenReady: true)
        model.activeVividLoadEpoch = epoch
        model.establishedVividLoadEpoch = epoch
        model.startedVividLoadEpoch = epoch
        holdPlayback(of: model)
        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady, "The hold's pause dropped the play intent")
        model.hasReachedEndOfFile = true
        model.showNextUpScreen = true
        model.nextUpScreenVideoEnded = true

        XCTAssertTrue(model.keepWatchingCurrentEpisode())

        XCTAssertFalse(hold.isHeld, "Keep Watching ends the hold at the press")
        XCTAssertTrue(
            model.vividPlaybackController.shouldPlayWhenReady, "The reload the seek causes takes the viewer's Play")
        try await wait("the seek to reload the title") { !starts.all.isEmpty }
        XCTAssertEqual(starts.all, [.init(contentId: PlayerPolishFixture.contentId, origin: .automatic)])
        XCTAssertTrue(hold.permitsPlay(.automatic), "Nothing holds the reload paused")
        XCTAssertTrue(model.vividPlaybackController.shouldPlayWhenReady)
    }

    /// A press from before the hold is refused, so it carries no Play into
    /// a reload either.
    func testASeekReloadTakesNoPlayFromAPressBeforeTheHold() throws {
        let (model, _, _) = try player(position: 3_590)
        let before = PlaybackStartOrigin.viewer(hold.viewerStamp())
        holdPlayback(of: model)
        model.vividPlaybackController.playWhenSeekReloads(origin: before)
        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)
        model.vividPlaybackController.playWhenSeekReloads(origin: .automatic)
        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)
        XCTAssertTrue(hold.isHeld)
    }

    // MARK: The credits prompt

    func testReopeningNextUpOverPausedCreditsDoesNotPlayDuringAHold() throws {
        let (model, _, starts) = try player(position: 3_400)
        model.creditsRange = TimeRange(start: 3_390, end: 3_598)
        // The viewer went back to watch the credits, and a hold paused them.
        model.nextUpCreditsDismissed = true
        holdPlayback(of: model)

        // Menu on the Siri Remote, or Skip Credits: not the viewer's Play.
        XCTAssertTrue(model.reopenNextUpForCredits())

        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertEqual(model.nextUpPresentationSource, .credits)
        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)
        XCTAssertTrue(hold.isHeld)
        // No count runs over the paused frame.
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertEqual(starts.all, [])
    }

    func testWithoutAHoldReopeningNextUpOverPausedCreditsPlaysAndCounts() throws {
        let (model, _, _) = try player(position: 3_400)
        model.creditsRange = TimeRange(start: 3_390, end: 3_598)
        model.nextUpCreditsDismissed = true
        model.vividPlaybackController.pause()
        model.isPlaying = false

        XCTAssertTrue(model.reopenNextUpForCredits())

        XCTAssertTrue(model.vividPlaybackController.shouldPlayWhenReady)
        XCTAssertNotNil(model.nextUpCountdownTask)
        model.cancelNextUpAutoPlay()
    }

    // MARK: Cinema intros

    private let intros = [
        CinemaIntro(contentId: "trailer1", kind: .trailer),
        CinemaIntro(contentId: "preroll1", kind: .preRoll),
    ]

    /// A player part-way through the first of two intros before a movie.
    private func playerOnFirstIntro() throws -> (model: PlayerViewModel, starts: Starts) {
        let (model, _, starts) = try player(position: 20)
        let feature = PlayerViewModel.LoadRequest(
            contentId: "movie1", preferredFileId: 7, preferredAudioTrackIndex: 1,
            preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: false
        )
        model.cinemaIntroQueue = PlayerViewModel.CinemaIntroQueue(
            feature: feature, featureResumePositionOverride: nil, featureTitle: "Arrival", intros: intros
        )
        model.lastLoadRequest = .cinemaIntro(intros[0])
        model.nextUpEpisode = nil
        model.hasStartedPlayback = true
        model.duration = 150
        return (model, starts)
    }

    func testAnIntroThatEndsDuringAHoldLoadsWhatFollowsPaused() throws {
        let (model, starts) = try playerOnFirstIntro()
        holdPlayback(of: model)
        model.currentTime = 149

        model.handleEndOfFile()

        // The chain moves on, but nobody asked for the next intro.
        XCTAssertEqual(starts.all, [.init(contentId: "preroll1", origin: .automatic)])
        XCTAssertEqual(model.cinemaIntroQueue?.index, 1)
        // So its load opens paused, and the hold stays.
        model.vividPlaybackController.beginLoad(try loadSpec(), shouldPlayWhenReady: true, origin: .automatic)
        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)
        XCTAssertTrue(hold.isHeld)
    }

    func testAnIntroThatFailsDuringAHoldLoadsTheMoviePaused() throws {
        let (model, starts) = try playerOnFirstIntro()
        holdPlayback(of: model)

        XCTAssertTrue(model.skipFailedCinemaIntro("The media could not be opened."))

        XCTAssertEqual(starts.all, [.init(contentId: "movie1", origin: .automatic)])
        XCTAssertTrue(hold.isHeld)
    }

    func testTheViewersSkipDuringAHoldStartsWhatFollows() throws {
        let (model, starts) = try playerOnFirstIntro()
        holdPlayback(of: model)

        model.skipCinemaIntro()
        XCTAssertFalse(hold.isHeld, "Skip ends the hold at the press")
        XCTAssertEqual(starts.all, [.init(contentId: "preroll1", origin: .viewer(hold.viewerStamp()))])
        XCTAssertTrue(hold.permitsPlay(try XCTUnwrap(starts.all.last).origin))

        // The interceptor stopped that load, so the first intro is still the
        // one loaded: Skip All goes to the movie, as the viewer's too.
        model.cinemaIntroQueue?.index = 0
        model.skipCinemaIntro(all: true)
        XCTAssertEqual(starts.all.last, .init(contentId: "movie1", origin: .viewer(hold.viewerStamp())))
    }

    /// The intro the viewer's Skip moved on to can't be prepared, so the
    /// film takes its place by itself. The Skip had already ended the hold,
    /// so the film isn't held back.
    func testAnIntroThatFailsAfterTheViewersSkipLoadsTheMovieUnheld() throws {
        let (model, starts) = try playerOnFirstIntro()
        holdPlayback(of: model)

        model.skipCinemaIntro()
        XCTAssertTrue(model.skipFailedCinemaIntro("The media could not be opened."))

        XCTAssertEqual(starts.all.last, .init(contentId: "movie1", origin: .automatic))
        XCTAssertFalse(hold.isHeld)
        XCTAssertTrue(hold.permitsPlay(.automatic), "The film opens playing, as Skip asked")
    }

    /// The failure stays automatic: a call that begins after the Skip still
    /// keeps the film that follows paused.
    func testAnIntroThatFailsDuringANewHoldAfterTheViewersSkipLoadsTheMoviePaused() throws {
        let (model, starts) = try playerOnFirstIntro()
        holdPlayback(of: model)

        model.skipCinemaIntro()
        XCTAssertFalse(hold.isHeld)
        hold.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(model.skipFailedCinemaIntro("The media could not be opened."))

        let movie = try XCTUnwrap(starts.all.last)
        XCTAssertEqual(movie.contentId, "movie1")
        XCTAssertFalse(hold.permitsPlay(movie.origin))
    }

    func testAPresentationsFirstIntroStartsAsThePresentationWasAskedFor() async throws {
        let settings = PlayerSettings.shared
        let savedIntros = settings.cinemaIntrosEnabled
        settings.cinemaIntrosEnabled = true
        addTeardownBlock { @MainActor in settings.cinemaIntrosEnabled = savedIntros }
        let plan = CinemaIntroPlan(featureTitle: "Arrival", intros: intros)
        func freshPlayer() -> (PlayerViewModel, Starts) {
            let model = PlayerViewModel()
            model.testRecorder = PlayerTestRecorder()
            model.cinemaIntroSource = PlayerViewModel.CinemaIntroSource(
                provider: { .emby }, plan: { _, _, _ in plan }
            )
            let retained = TeardownBox(model)
            addTeardownBlock { @MainActor in
                if let model = retained.object {
                    model.cleanup()
                    await model.waitForCleanupCompletion()
                }
                retained.object = nil
            }
            return (model, recordStarts(of: model))
        }
        let request = PlayerViewModel.LoadRequest(
            contentId: "movie1", preferredFileId: nil, preferredAudioTrackIndex: nil,
            preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: true
        )

        // The viewer asked for the movie: its first intro is theirs too.
        let (asked, askedStarts) = freshPlayer()
        let stamp = hold.viewerStamp()
        asked.presentationViewerStart = stamp
        XCTAssertTrue(asked.beginCinemaIntroLookup(for: request, resumePositionOverride: nil))
        try await wait("the first intro to be asked for") { !askedStarts.all.isEmpty }
        XCTAssertEqual(askedStarts.all, [.init(contentId: "trailer1", origin: .viewer(stamp))])

        // A call comes and goes before preparation of the first intro fails.
        asked.lastLoadRequest = .cinemaIntro(intros[0])
        hold.audioSessionChanged(.interruptionBegan)
        hold.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(hold.isHeld)
        XCTAssertTrue(asked.skipFailedCinemaIntro("Unavailable"))
        let movie = try XCTUnwrap(askedStarts.all.last)
        XCTAssertEqual(movie.contentId, "movie1")
        XCTAssertFalse(hold.permitsPlay(movie.origin))

        // Nobody at this device did: it's automatic, like the movie.
        let (unasked, unaskedStarts) = freshPlayer()
        let generation = hold.generation
        XCTAssertTrue(unasked.beginCinemaIntroLookup(for: request, resumePositionOverride: nil))
        hold.audioSessionChanged(.interruptionBegan)
        hold.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(hold.isHeld)
        try await wait("the first intro to be asked for") { !unaskedStarts.all.isEmpty }
        XCTAssertEqual(unaskedStarts.all, [.init(contentId: "trailer1", origin: .automaticLoad(holdGeneration: generation))])
        XCTAssertEqual(unasked.cinemaIntroQueue?.startGeneration, generation)
        XCTAssertFalse(hold.permitsPlay(try XCTUnwrap(unaskedStarts.all.first).origin))
    }

    // MARK: Automatic skips

    func testTheIntroCountdownWaitsForAHoldToEnd() async throws {
        let (model, _, _) = try player(position: 90)
        model.settings.autoSkipIntro = true
        model.introRange = TimeRange(start: 60, end: 120)

        // None starts during a hold.
        holdPlayback(of: model)
        model.autoSkipIntroIfNeeded(at: 90)
        XCTAssertNil(model.pendingAutoSkipIntroKey)
        XCTAssertNil(model.introAutoSkipCountdownSeconds)

        // Once the viewer has played, the next time report starts it.
        model.vividPlaybackController.play()
        model.autoSkipIntroIfNeeded(at: 90)
        XCTAssertNotNil(model.pendingAutoSkipIntroKey)
        XCTAssertEqual(model.introAutoSkipCountdownSeconds, PlayerViewModel.introAutoSkipCountdownDefaultSeconds)

        // A hold that begins during the countdown ends it without a skip.
        holdPlayback(of: model)
        try await wait("the countdown to stop") { model.pendingAutoSkipIntroKey == nil }
        XCTAssertNil(model.introAutoSkipCountdownSeconds)
        XCTAssertNil(model.autoSkippedIntroKey)
        XCTAssertEqual(model.currentTime, 90)
    }

    func testTheAutomaticCreditsSkipWaitsForAHoldToEnd() throws {
        let (model, _, _) = try player(position: 3_350)
        model.settings.autoSkipCredits = true
        // Credits with nothing after them, so they skip rather than open Next Up.
        model.nextUpEpisode = nil
        let credits = TimeRange(start: 3_300, end: 3_400)
        model.creditsRange = credits
        holdPlayback(of: model)

        model.autoSkipCreditsIfNeeded(at: 3_350)

        XCTAssertNil(model.autoSkippedCreditsKey)
        XCTAssertEqual(model.currentTime, 3_350)
        XCTAssertFalse(model.hasReachedEndOfFile)

        model.vividPlaybackController.play()
        model.autoSkipCreditsIfNeeded(at: 3_350)
        XCTAssertEqual(model.autoSkippedCreditsKey, model.currentCreditsSkipKey(for: credits))
    }

    // MARK: Server and administrator commands

    func testAServersPlayIsRefusedDuringAHold() async throws {
        let (model, _, _) = try player(position: 1_200)
        holdPlayback(of: model)

        for (name, admin) in [("unpause", true), ("unpause", false), ("play_pause", true), ("play_pause", false)] {
            do {
                try await model.handleRealtimeCommand(try command(name, admin: admin))
                XCTFail("\(name) should be refused during a hold")
            } catch PlaybackRealtimeCommandExecutionError.playerNotReady {
            }
            XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)
            XCTAssertTrue(hold.isHeld)
            // No "resumed by admin" notice for a Play that didn't happen.
            XCTAssertNil(model.activeNotice)
        }
    }

    func testPauseSeekAndStopStillWorkDuringAHold() async throws {
        let (model, _, _) = try player(position: 1_200)
        holdPlayback(of: model)

        try await model.handleRealtimeCommand(try command("pause", admin: true))
        XCTAssertNotNil(model.activeNotice)
        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)

        try await model.handleRealtimeCommand(try command("seek", admin: true))
        XCTAssertEqual(model.currentTime, 30)
        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)

        XCTAssertNil(model.remoteDismissToken)
        try await model.handleRealtimeCommand(try command("stop", admin: true))
        try await wait("the player to be asked to close") { model.remoteDismissToken != nil }
        // None of them is the viewer's Play.
        XCTAssertTrue(hold.isHeld)
    }

    func testWithoutAHoldAServersPlayPlays() async throws {
        let (model, _, _) = try player(position: 1_200)
        model.vividPlaybackController.pause()

        try await model.handleRealtimeCommand(try command("unpause", admin: true))

        XCTAssertTrue(model.vividPlaybackController.shouldPlayWhenReady)
        XCTAssertNotNil(model.activeNotice)
    }

    // MARK: Sleep Timer

    func testTheSleepTimerGoesItsOwnWayDuringAHold() throws {
        let (model, epoch, starts) = try player(position: 3_597)
        model.setSleepTimer(.minutes(30))
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
        hold.interruptionBegan()

        // The timer runs out during the call: it pauses and cancels autoplay
        // as ever, and isn't the viewer's Play.
        model.sleepTimerFired()

        XCTAssertTrue(model.nextUpAutoplayCancelled)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)
        XCTAssertTrue(hold.isHeld)
        XCTAssertEqual(starts.all, [])
        // With nothing loading there's no load for it to hold, and a later
        // load is still asked to play, which the hold then decides.
        XCTAssertFalse(model.sleepTimerHoldsPendingLoad)
        XCTAssertTrue(model.consumeSleepTimerHoldForLoad())
        model.vividPlaybackController.beginLoad(try loadSpec(), shouldPlayWhenReady: true, origin: .automatic)
        XCTAssertFalse(model.vividPlaybackController.shouldPlayWhenReady)
    }

    func testTurningEndOfEpisodeOffBringsNoCountBackDuringAHold() throws {
        let (model, _, starts) = try player(position: 3_400)
        model.creditsRange = TimeRange(start: 3_390, end: 3_598)
        model.setSleepTimer(.endOfEpisode)
        model.updateNextUpPresentation(for: 3_400)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertNil(model.nextUpCountdownTask)
        holdPlayback(of: model)

        model.setSleepTimer(.off)

        XCTAssertFalse(model.sleepTimer.isActive)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertNil(model.nextUpCountdownSeconds)
        XCTAssertEqual(starts.all, [])
        XCTAssertTrue(hold.isHeld)
    }

    func testPlayNowWithEndOfEpisodeOnStillPlaysOnDuringAHold() throws {
        let (model, _, starts) = try player(position: 3_400)
        model.creditsRange = TimeRange(start: 3_390, end: 3_598)
        model.setSleepTimer(.endOfEpisode)
        model.updateNextUpPresentation(for: 3_400)
        holdPlayback(of: model)

        model.playNextEpisodeNow()

        XCTAssertEqual(starts.all, [
            .init(contentId: PlayerPolishFixture.nextContentId, origin: .viewer(hold.viewerStamp())),
        ])
        XCTAssertEqual(model.sleepTimer.choice, .off)
    }
}
