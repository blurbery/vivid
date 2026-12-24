// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The sleep timer's After 2 Episodes and After 3 Episodes: each episode
/// counts once however it is left, films and episodes that never played
/// don't count, and the last one stops as End of Episode does.
@MainActor
final class SleepAfterEpisodesTests: XCTestCase {
    private struct ServerDown: Error {}

    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    // MARK: The timer

    func testAnItemCountsOnceUntilAnotherTakesThePlayer() {
        let timer = SleepTimer()
        timer.set(.episodes(3))
        XCTAssertEqual(timer.remainingEpisodes, 3)
        XCTAssertFalse(timer.stopsAtEndOfItem)

        XCTAssertFalse(timer.itemEnded(countsAsEpisode: true))
        XCTAssertFalse(timer.itemEnded(countsAsEpisode: true), "Its own end after Play Now")
        XCTAssertEqual(timer.remainingEpisodes, 2)

        timer.itemChanged()
        XCTAssertFalse(timer.itemEnded(countsAsEpisode: false), "A film")
        XCTAssertEqual(timer.remainingEpisodes, 2)
        XCTAssertFalse(timer.itemEnded(countsAsEpisode: true))
        XCTAssertFalse(timer.isOnLastEpisode, "The counted episode isn't the last one")

        timer.itemChanged()
        XCTAssertTrue(timer.isOnLastEpisode)
        XCTAssertEqual(timer.choice, .episodes(3), "The picker keeps the viewer's choice ticked")
        XCTAssertTrue(timer.itemEnded(countsAsEpisode: true))
        XCTAssertEqual(timer.choice, .off)
        XCTAssertEqual(timer.remainingEpisodes, 0)
        XCTAssertFalse(timer.itemEnded(countsAsEpisode: true))
    }

    func testWordingAndIDs() {
        XCTAssertEqual(SleepTimerText.label(.episodes(2)), "After 2 Episodes")
        XCTAssertEqual(SleepTimerText.label(.episodes(3)), "After 3 Episodes")
        XCTAssertEqual(SleepTimerText.episodesLeft(2), "2 episodes left")
        XCTAssertEqual(SleepTimerText.episodesLeft(1), "1 episode left")
        for choice in [SleepTimer.Choice.episodes(2), .episodes(3)] {
            XCTAssertEqual(SleepTimerText.choice(id: SleepTimerText.id(choice)), choice)
        }
        XCTAssertNil(SleepTimerText.choice(id: "episodes-0"))
        XCTAssertNil(SleepTimerText.choice(id: "episodes-"))
    }

    // MARK: Each way an episode ends

    func testNaturalEndsPlayOnUntilTheLastEpisodeStops() throws {
        let (model, first) = try player()
        model.setSleepTimer(.episodes(2))
        XCTAssertEqual(model.sleepTimerChipText, "2 episodes left")

        end(model, first)
        XCTAssertNotNil(model.nextUpCountdownTask, "The first of two plays on")
        XCTAssertEqual(model.sleepTimerChipText, "1 episode left")

        model.playNextEpisode(startOrigin: .automatic)
        XCTAssertEqual(model.lastLoadRequest?.contentId, PlayerPolishFixture.nextContentId)
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 1, "Playing on doesn't count it again")

        let second = try arrive(PlayerPolishFixture.nextContentId, in: model, next: "fixture-episode-3")
        try assertStopsAtTheEnd(model, second)
    }

    func testThePromptsOwnCountdownCountsTheEpisodeItLeaves() throws {
        let (model, _) = try player(position: 3_599.9)
        model.setSleepTimer(.episodes(2))

        // The prompt plays on in the last moments, before the file ends.
        model.updateNextUpPresentation(for: 3_599.9)
        model.updateNextUpPresentation(for: 3_599.9)

        XCTAssertEqual(model.lastLoadRequest?.contentId, PlayerPolishFixture.nextContentId)
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 1)
    }

    func testPlayNowCountsOnceWhenTheOldEpisodeEndsLate() throws {
        let (model, first) = try player(position: 3_400)
        model.creditsRange = TimeRange(start: 3_390, end: 3_598)
        model.setSleepTimer(.episodes(3))
        model.updateNextUpPresentation(for: 3_400)
        XCTAssertNotNil(model.nextUpCountdownTask, "Credits still count down before the last episode")

        // A load can wait on Handoff before it replaces the old episode, so
        // the old one can still reach its end after Play Now.
        model.debugFreshLoadInterceptor = { _, _ in true }
        model.playNextEpisodeNow()
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 2)
        end(model, first)
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 2)

        // Once it has been replaced, its end is dropped.
        model.debugFreshLoadInterceptor = nil
        model.playNextEpisodeNow()
        end(model, first)
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 2)

        // The next episode counts in its own right.
        try arrive(PlayerPolishFixture.nextContentId, in: model, next: "fixture-episode-3")
        model.playNextEpisodeNow()
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 1)
    }

    func testTheLastEpisodeHoldsTheCreditsCountAndPlayNowClearsTheTimer() throws {
        let (model, _) = try player()
        model.setSleepTimer(.episodes(2))
        model.playNextEpisodeNow()
        try arrive(PlayerPolishFixture.nextContentId, in: model, next: "fixture-episode-3", position: 3_400)
        model.creditsRange = TimeRange(start: 3_390, end: 3_598)

        model.updateNextUpPresentation(for: 3_400)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertNil(model.nextUpCountdownSeconds)

        model.playNextEpisodeNow()
        XCTAssertEqual(model.lastLoadRequest?.contentId, "fixture-episode-3")
        XCTAssertEqual(model.sleepTimer.choice, .off)
    }

    func testAFailedNextEpisodeAndItsRetryAreNotCounted() async throws {
        let (model, _) = try player()
        let recorder = try XCTUnwrap(model.testRecorder)
        recorder.prepareFreshPlayback = { _ in throw ServerDown() }
        model.setSleepTimer(.episodes(3))

        model.showNextUpNow()
        model.playNextEpisodeNow()
        await model.freshLoadTask?.value
        XCTAssertNotNil(model.nextUpStartError)
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 2, "Only the episode that was left")

        model.retry()
        await model.freshLoadTask?.value
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 2)

        // Shuffle offers the one after an episode that failed.
        model.nextUpEpisode = try episode("fixture-episode-3", number: 3)
        model.playNextEpisodeNow()
        XCTAssertEqual(model.lastLoadRequest?.contentId, "fixture-episode-3")
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 2, "The failed episode never played")
        await model.freshLoadTask?.value
    }

    func testAReloadOfTheSameEpisodeNeverCounts() throws {
        let (model, first) = try player()
        model.setSleepTimer(.episodes(3))
        reload(model)
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 3)

        // Nor does it let an episode that has ended count again, as when
        // Keep Watching goes back into it.
        var epoch = try arrive(PlayerPolishFixture.contentId, in: model, next: PlayerPolishFixture.nextContentId)
        XCTAssertNotEqual(epoch, first)
        end(model, epoch)
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 2)
        reload(model)
        epoch = try arrive(PlayerPolishFixture.contentId, in: model, next: PlayerPolishFixture.nextContentId)
        end(model, epoch)
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 2)
    }

    /// A quality or Prism version change clears the title until its
    /// replacement is prepared, and the group can move on before then.
    func testMovingOnDuringAReloadStillCountsTheEpisode() throws {
        let (model, _) = try player()
        model.setSleepTimer(.episodes(3))
        reload(model)
        model.prismLoad(contentId: PlayerPolishFixture.contentId, fileId: 43, position: 1_200)
        XCTAssertNil(model.currentWatchDetail, "The replacement isn't prepared yet")
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 3)

        model.prismLoad(contentId: PlayerPolishFixture.nextContentId, fileId: nil, position: 0)
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 2)

        // The next episode hasn't played, so leaving it now counts nothing.
        model.prismLoad(contentId: "film", fileId: nil, position: 0)
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 2)

        // Nor does a film left during its own reload.
        try arrive("film", in: model, type: "movie", next: nil)
        model.prismLoad(contentId: "film", fileId: 43, position: 1_200)
        model.prismLoad(contentId: "fixture-episode-3", fileId: nil, position: 0)
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 2)
    }

    // MARK: The queue, downloads and the end of a series

    func testAFilmInTheQueueNeitherCountsNorStopsTheTimer() throws {
        let (model, _) = try player()
        model.playbackQueue = PlaybackQueue { .init(server: "s", profile: "p", account: nil) }
        model.attachPlaybackQueue(to: PlayerPolishFixture.contentId, offline: false)
        let film = PlaybackQueueEntry(contentId: "film", title: "Film")
        let next = PlaybackQueueEntry(contentId: PlayerPolishFixture.nextContentId, title: "The next one",
                                      seriesId: "fixture-series", seriesTitle: "Fixture series",
                                      seasonNumber: 1, episodeNumber: 2)
        model.playbackQueue.add(film, next: false)
        model.playbackQueue.add(next, next: false)
        model.setSleepTimer(.episodes(2))

        model.playQueuedItem(film)
        XCTAssertEqual(model.lastLoadRequest?.contentId, film.contentId)
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 1)
        model.finishQueuedStart(started: true)

        let filmEpoch = try arrive(film.contentId, in: model, type: "movie", next: nil)
        model.loadNextUpCandidate(for: try XCTUnwrap(model.currentWatchDetail))
        XCTAssertFalse(model.sleepTimerStopsAtEndOfItem)
        XCTAssertEqual(model.sleepTimerChipText, "1 episode left")
        XCTAssertTrue(model.sleepTimerChoices.contains(.episodes(2)), "The running choice stays listed")
        XCTAssertFalse(model.sleepTimerChoices.contains(.episodes(3)))

        end(model, filmEpoch)
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 1)
        XCTAssertNotNil(model.nextUpCountdownTask, "A film plays on to the queued episode")
        model.playNextEpisode(startOrigin: .automatic)
        XCTAssertEqual(model.lastLoadRequest?.contentId, next.contentId)
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 1)
        model.finishQueuedStart(started: true)

        let last = try arrive(next.contentId, in: model, next: "fixture-episode-3")
        try assertStopsAtTheEnd(model, last)
    }

    func testDownloadsCountTheSameWay() throws {
        let fixture = try PlayerPolishFixture.make(in: self, offline: true)
        let model = fixture.model
        model.hasStartedPlayback = true
        model.offlineWatchedLookup = { _ in false }
        model.offlineNextUpLookup = { _ in
            DownloadRecord(
                id: "download-2", contentId: "fixture-series", episodeId: PlayerPolishFixture.nextContentId,
                mediaFileId: 1, format: "original", serverStatus: "ready", localStatus: .completed, fileSize: 100,
                bytesDownloaded: 100, mediaFilename: "media.mp4", manifestFilename: "manifest.json", title: "Two",
                type: "episode", seriesId: "fixture-series", seriesTitle: "Fixture series", seasonNumber: 1,
                episodeNumber: 2, registeredAt: Date(timeIntervalSince1970: 0)
            )
        }
        model.loadNextUpCandidate(for: try XCTUnwrap(model.currentWatchDetail))
        XCTAssertTrue(model.sleepTimerChoices.contains(.episodes(3)))
        model.setSleepTimer(.episodes(2))

        end(model, fixture.epoch)
        XCTAssertNotNil(model.nextUpCountdownTask)
        model.playNextEpisode(startOrigin: .automatic)

        XCTAssertEqual(model.lastLoadRequest?.offlineDownloadId, "download-2")
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 1)
    }

    func testTheLastEpisodeOfTheSeriesEndsWithTheTimerStillWaiting() throws {
        let (model, epoch) = try player()
        model.nextUpEpisode = nil
        model.setSleepTimer(.episodes(3))
        let loads = model.freshLoadGeneration

        end(model, epoch)

        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertEqual(model.freshLoadGeneration, loads)
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 2)
    }

    // MARK: Changing it, and Prism

    func testTurningItOffOrChangingItPartWayStartsAgain() throws {
        let (model, _) = try player()
        model.setSleepTimer(.episodes(2))
        model.playNextEpisodeNow()
        let second = try arrive(PlayerPolishFixture.nextContentId, in: model, next: "fixture-episode-3")
        XCTAssertTrue(model.sleepTimerStopsAtEndOfItem)

        // The episode playing is the first of the new count.
        model.setSleepTimer(.episodes(3))
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 3)
        XCTAssertFalse(model.sleepTimerStopsAtEndOfItem)
        model.setSleepTimer(.minutes(30))
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 0)
        model.setSleepTimer(.off)
        XCTAssertFalse(model.sleepTimer.isActive)

        end(model, second)
        XCTAssertNotNil(model.nextUpCountdownTask, "Off plays on as usual")
        XCTAssertFalse(model.nextUpAutoplayCancelled)
    }

    func testTurningTheLastEpisodeOffBringsTheCountdownBack() throws {
        let (model, _) = try player()
        model.setSleepTimer(.episodes(2))
        model.playNextEpisodeNow()
        try arrive(PlayerPolishFixture.nextContentId, in: model, next: "fixture-episode-3", position: 3_590)
        model.updateNextUpPresentation(for: 3_590)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertNil(model.nextUpCountdownSeconds)

        model.setSleepTimer(.off)
        XCTAssertEqual(model.nextUpCountdownSeconds, 10)
    }

    func testAPrismGroupMovingOnCountsAnEpisodeButNeverTheLast() throws {
        let (model, _) = try player()
        model.setSleepTimer(.episodes(2))
        model.prismLoad(contentId: PlayerPolishFixture.nextContentId, fileId: nil, position: 0)
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 1)

        // As with End of Episode, the group's move doesn't end the timer.
        try arrive(PlayerPolishFixture.nextContentId, in: model, next: "fixture-episode-3")
        model.prismLoad(contentId: "fixture-episode-3", fileId: nil, position: 0)
        XCTAssertEqual(model.sleepTimer.remainingEpisodes, 1)
        XCTAssertEqual(model.sleepTimer.choice, .episodes(2))
    }

    // MARK: Helpers

    /// An episode that has shown its first picture, with another after it.
    private func player(
        position: Double = 1_200
    ) throws -> (model: PlayerViewModel, epoch: VividPlaybackController.LoadEpoch) {
        let fixture = try PlayerPolishFixture.make(in: self, position: position)
        fixture.model.hasStartedPlayback = true
        return (fixture.model, fixture.epoch)
    }

    /// The engine's end of stream for `epoch`, a few seconds from the end.
    private func end(_ model: PlayerViewModel, _ epoch: VividPlaybackController.LoadEpoch) {
        if model.activeVividLoadEpoch == epoch { model.currentTime = PlayerPolishFixture.duration - 3 }
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
    }

    private func reload(_ model: PlayerViewModel) {
        model.beginFreshLoad(
            request: PlayerViewModel.LoadRequest(
                contentId: PlayerPolishFixture.contentId, preferredFileId: nil, preferredAudioTrackIndex: nil,
                preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: false
            ),
            progressPosition: nil, resumePositionOverride: 1_200, allowNearEndResume: true
        )
    }

    /// Stands in for the load in flight reaching its first picture.
    @discardableResult
    private func arrive(
        _ contentId: String, in model: PlayerViewModel, type: String = "episode", next: String?,
        position: Double = 1_200
    ) throws -> VividPlaybackController.LoadEpoch {
        XCTAssertEqual(model.lastLoadRequest?.contentId, contentId, "Only the item being loaded can arrive")
        model.freshLoadTask?.cancel()
        model.freshLoadTask = nil
        model.freshLoadOwnsFailureHandling = false
        let spec = try VividLoadSpec(
            directURL: try XCTUnwrap(URL(string: "https://media.example.invalid/\(contentId).mp4")),
            headers: [:], startPosition: 0, audioOnly: false, panelIsInHDRMode: false
        )
        let epoch = model.vividPlaybackController.beginLoad(spec, shouldPlayWhenReady: true)
        model.activeVividLoadEpoch = epoch
        model.establishedVividLoadEpoch = epoch
        model.startedVividLoadEpoch = epoch
        model.activePlaybackSessionId = "fixture-session-\(contentId)"
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        model.currentWatchDetail = try decoder.decode(WatchDetail.self, from: Data(
            #"{"content_id":"\#(contentId)","type":"\#(type)","title":"\#(contentId)"}"#.utf8
        ))
        model.nextUpEpisode = try next.map { try episode($0, number: 3) }
        model.isNextUpTransitioning = false
        model.showNextUpScreen = false
        model.hasStartedPlayback = true
        model.hasReachedEndOfFile = false
        model.duration = PlayerPolishFixture.duration
        model.currentTime = position
        model.isLoading = false
        model.isBuffering = false
        model.isPlaying = true
        return epoch
    }

    private func episode(_ contentId: String, number: Int) throws -> PlayerNextUpEpisode {
        let item = try JSONDecoder().decode(EpisodeListItem.self, from: Data(
            #"{"contentId":"\#(contentId)","seasonNumber":1,"episodeNumber":\#(number),"title":"Another one"}"#.utf8
        ))
        return PlayerNextUpEpisode(episode: item, seriesId: "fixture-series", seriesTitle: "Fixture series")
    }

    /// The last episode's end: no countdown, nothing loaded, timer off and
    /// the viewer's own autoplay setting left on.
    private func assertStopsAtTheEnd(
        _ model: PlayerViewModel, _ epoch: VividPlaybackController.LoadEpoch,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        XCTAssertTrue(model.sleepTimerStopsAtEndOfItem, file: file, line: line)
        // The prompt opens without a count, and doesn't play on.
        model.updateNextUpPresentation(for: 3_599.9)
        XCTAssertTrue(model.showNextUpScreen, file: file, line: line)
        XCTAssertNil(model.nextUpCountdownSeconds, file: file, line: line)
        let loads = model.freshLoadGeneration
        end(model, epoch)
        XCTAssertTrue(model.nextUpScreenVideoEnded, file: file, line: line)
        XCTAssertNil(model.nextUpCountdownTask, file: file, line: line)
        XCTAssertTrue(model.nextUpAutoplayCancelled, file: file, line: line)
        XCTAssertEqual(model.freshLoadGeneration, loads, file: file, line: line)
        XCTAssertEqual(model.sleepTimer.choice, .off, file: file, line: line)
        XCTAssertTrue(model.settings.autoPlayNextEpisode, file: file, line: line)
    }
}
