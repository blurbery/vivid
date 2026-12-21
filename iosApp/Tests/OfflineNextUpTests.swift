// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Offline Next Up: the order downloaded episodes chain in, and how the
/// player hands over from one download to the next with no server.
@MainActor
final class OfflineNextUpTests: XCTestCase {
    // MARK: Fixtures

    private func record(_ season: Int?, _ episode: Int?, id: String? = nil, series: String? = "show",
                        status: LocalDownloadStatus = .completed, leaf: String? = nil,
                        title: String? = nil) -> DownloadRecord {
        let name = id ?? "s\(season.map(String.init) ?? "x")e\(episode.map(String.init) ?? "x")"
        return DownloadRecord(
            id: "download-\(name)", contentId: series ?? name, episodeId: leaf ?? "leaf-\(name)", mediaFileId: 1,
            format: "original", serverStatus: "ready", localStatus: status, fileSize: 100, bytesDownloaded: 100,
            mediaFilename: "media.mp4", manifestFilename: "manifest.json", title: title, type: "episode",
            seriesId: series, seriesTitle: "Show", seasonNumber: season, episodeNumber: episode,
            registeredAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func current(_ season: Int, _ episode: Int, leaf: String? = nil) -> OfflineNextUp.Current {
        OfflineNextUp.Current(leafId: leaf ?? "leaf-s\(season)e\(episode)", seriesId: "show",
                              seasonNumber: season, episodeNumber: episode)
    }

    private func next(after current: OfflineNextUp.Current, in records: [DownloadRecord],
                      missing: Set<String> = []) -> String? {
        OfflineNextUp.next(after: current, in: records) { !missing.contains($0.id) }?.id
    }

    // MARK: Order

    func testTheNextEpisodeOfTheSeasonFollows() {
        let records = [record(1, 3), record(1, 1), record(1, 2)]
        XCTAssertEqual(next(after: current(1, 1), in: records), "download-s1e2")
        XCTAssertEqual(next(after: current(1, 2), in: records), "download-s1e3")
    }

    func testAGapGoesOnToTheNextDownloadedEpisode() {
        // S01E02 isn't on the device.
        let records = [record(1, 1), record(1, 3)]
        XCTAssertEqual(next(after: current(1, 1), in: records), "download-s1e3")
    }

    func testTheEndOfASeasonRollsIntoTheNextDownloadedSeason() {
        let records = [record(1, 10), record(2, 2), record(2, 1), record(3, 1)]
        XCTAssertEqual(next(after: current(1, 10), in: records), "download-s2e1")
        // A season with nothing downloaded is passed over.
        XCTAssertEqual(next(after: current(2, 2), in: [record(2, 2), record(4, 1)]), "download-s4e1")
    }

    func testTheLastDownloadedEpisodeHasNoNextUp() {
        let records = [record(1, 1), record(1, 2)]
        XCTAssertNil(next(after: current(1, 2), in: records))
        // Nothing else of the series on the device.
        XCTAssertNil(next(after: current(1, 1), in: [record(1, 1)]))
        // An earlier episode never comes next.
        XCTAssertNil(next(after: current(2, 1), in: [record(1, 5), record(2, 1)]))
    }

    func testSpecialsNeverFollowARegularEpisode() {
        let records = [record(1, 1), record(0, 1), record(0, 2)]
        XCTAssertNil(next(after: current(1, 1), in: records))
        XCTAssertEqual(next(after: current(1, 1), in: records + [record(1, 2)]), "download-s1e2")
    }

    func testASpecialPlaysTheNextSpecialThenTheFirstRegularSeason() {
        let records = [record(0, 1), record(0, 2), record(2, 1), record(1, 4)]
        XCTAssertEqual(next(after: current(0, 1), in: records), "download-s0e2")
        XCTAssertEqual(next(after: current(0, 2), in: records), "download-s1e4")
    }

    func testAMissingOrDamagedFileIsPassedOver() {
        let records = [record(1, 1), record(1, 2), record(1, 3)]
        XCTAssertEqual(next(after: current(1, 1), in: records, missing: ["download-s1e2"]), "download-s1e3")
        XCTAssertNil(next(after: current(1, 1), in: records, missing: ["download-s1e2", "download-s1e3"]))
    }

    func testOnlyFinishedDownloadsOfTheSameSeriesCount() {
        let records = [
            record(1, 2, status: .downloading),
            record(1, 3, status: .failed),
            record(1, 4, id: "other", series: "other-show"),
            record(1, 5, status: .revoked),
        ]
        // A revoked download still plays offline; the others don't.
        XCTAssertEqual(next(after: current(1, 1), in: records), "download-s1e5")
    }

    func testDownloadsWithoutNumbersOrTheSameEpisodeAreLeftOut() {
        let records = [
            record(nil, 2, id: "no-season"),
            record(1, nil, id: "no-episode"),
            // Another copy of the episode playing.
            record(1, 1, id: "copy", leaf: "leaf-s1e1"),
            record(1, 2),
        ]
        XCTAssertEqual(next(after: current(1, 1), in: records), "download-s1e2")
    }

    func testAnotherDownloadOfTheSameEpisodeNeverComesNext() {
        // The same S01E01 from another library, with an id that sorts after
        // the one playing.
        let records = [record(1, 1, id: "zz-copy", leaf: "zz-leaf"), record(1, 2)]
        XCTAssertEqual(next(after: current(1, 1, leaf: "aa-leaf"), in: records), "download-s1e2")
        XCTAssertNil(next(after: current(1, 1, leaf: "aa-leaf"), in: [record(1, 1, id: "zz-copy", leaf: "zz-leaf")]))
    }

    func testARowAddedByReconcileFindsItsSeriesThroughItsContentId() {
        var row = record(1, 2)
        row.seriesId = nil
        XCTAssertEqual(next(after: current(1, 1), in: [row]), "download-s1e2")
    }

    func testTwoCopiesOfTheNextEpisodePickTheSameOneEveryTime() {
        let records = [record(1, 2, id: "b", leaf: "leaf-s1e2"), record(1, 2, id: "a", leaf: "leaf-s1e2")]
        XCTAssertEqual(next(after: current(1, 1), in: records), "download-a")
        XCTAssertEqual(next(after: current(1, 1), in: records.reversed()), "download-a")
    }

    func testTheNextUpEpisodeCarriesItsDownload() {
        let episode = PlayerNextUpEpisode(download: record(2, 4, title: "  The One  "), seriesId: "show",
                                          seriesTitle: nil)
        XCTAssertEqual(episode.contentId, "leaf-s2e4")
        XCTAssertEqual(episode.offlineDownloadId, "download-s2e4")
        XCTAssertEqual(episode.title, "The One")
        XCTAssertEqual(episode.seriesTitle, "Show")
        XCTAssertEqual(episode.episodeLabel, "S2:E4")
        XCTAssertNil(episode.stillUrl)

        let untitled = PlayerNextUpEpisode(download: record(1, 7), seriesId: "show", seriesTitle: "Series")
        XCTAssertEqual(untitled.title, "Episode 7")
        XCTAssertEqual(untitled.seriesTitle, "Series")
    }

    // MARK: Audio carried into the next episode

    private func offlineLoad(_ record: DownloadRecord, manual: Int, changes: [String: Any] = [:],
                             viewing: String? = nil) throws -> OfflinePreparedPlayback {
        let tracks: [[String: Any]] = [["index": 0, "language": "eng"], ["index": 1, "language": "jpn"]]
        var fields: [String: Any] = [
            "downloadId": record.id, "contentId": record.leafMediaItemId, "type": "episode", "title": "Pilot",
            "quality": "original", "mediaFileId": 1,
            "audioTracks": tracks,
        ]
        fields.merge(changes) { _, new in new }
        let manifest = try JSONDecoder().decode(OfflineManifest.self, from: JSONSerialization.data(withJSONObject: fields))
        return OfflinePlaybackBuilder.loadPreparedPlayback(
            record: record, manifest: manifest, mediaURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("episode.mp4"),
            sidecars: [], resumePosition: nil, preferredAudioTrackIndex: manual, viewingAudioLanguage: viewing,
            audioLanguage: "en"
        )
    }

    func testRejectedDownloadPickCannotOverridePlaybackOrSeedNextUp() throws {
        let model = try PlayerPolishFixture.make(in: self, offline: true).model
        let mismatches: [[String: Any]] = [["mediaFileId": 2], ["audioTracks": NSNull()]]
        for changes in mismatches {
            let load = try offlineLoad(record(1, 1), manual: 1, changes: changes)
            XCTAssertNil(load.acceptedAudioTrackIndex)
            XCTAssertNotEqual(load.prepared.session.audioTrackIndex, 1)
            model.pendingAudioFfIndex = 1
            model.viewingAudioSeedOrdinal = 1
            model.lastLoadRequest?.preferredAudioTrackIndex = 1
            model.reconcileOfflineAudio(acceptedIndex: load.acceptedAudioTrackIndex)
            XCTAssertNil(model.pendingAudioFfIndex)
            XCTAssertNil(model.viewingAudioSeedOrdinal)
            XCTAssertNil(model.lastLoadRequest?.preferredAudioTrackIndex)
        }
    }

    /// Retry on an older download (no saved audio list) keeps the track that
    /// was playing, read back from the same file, without seeding a language.
    func testRetryKeepsTheTrackReadBackFromTheSameFile() throws {
        let load = try offlineLoad(record(1, 1), manual: 1, changes: ["audioTracks": NSNull()])
        XCTAssertNil(load.acceptedAudioTrackIndex)
        let model = try PlayerPolishFixture.make(in: self, offline: true).model
        model.pendingAudioFfIndex = 1
        model.viewingAudioSeedOrdinal = nil
        model.lastLoadRequest?.preferredAudioTrackIndex = 1
        model.reconcileOfflineAudio(acceptedIndex: load.acceptedAudioTrackIndex, keepsRestoredIndex: true)
        XCTAssertEqual(model.pendingAudioFfIndex, 1)
        XCTAssertEqual(model.lastLoadRequest?.preferredAudioTrackIndex, 1)
        XCTAssertNil(model.viewingAudioSeedOrdinal)
    }

    /// The same through the Retry button, which has to mark the track as read
    /// back from playback for it to survive.
    func testRetryMarksThePlayingTrackAsRestoredSoItSurvives() throws {
        let load = try offlineLoad(record(1, 1), manual: 1, changes: ["audioTracks": NSNull()])
        let model = try PlayerPolishFixture.make(in: self, offline: true).model
        var retried: PlayerViewModel.LoadRequest?
        model.debugFreshLoadInterceptor = { request, _ in
            retried = request
            return true
        }
        model.hasStartedPlayback = true
        model.lastLoadRequest?.preferredAudioTrackIndex = 1
        model.lastLoadRequest?.audioRestoredFromPlayback = false

        model.retry()
        let request = try XCTUnwrap(retried)
        XCTAssertEqual(request.preferredAudioTrackIndex, 1)
        XCTAssertTrue(request.audioRestoredFromPlayback)

        // As the load does with that request once the download is prepared.
        model.lastLoadRequest = request
        model.pendingAudioFfIndex = request.preferredAudioTrackIndex
        model.reconcileOfflineAudio(
            acceptedIndex: load.acceptedAudioTrackIndex, keepsRestoredIndex: request.audioRestoredFromPlayback
        )
        XCTAssertEqual(model.pendingAudioFfIndex, 1)
        XCTAssertEqual(model.lastLoadRequest?.preferredAudioTrackIndex, 1)
    }

    func testAcceptedOriginalPickReachesPlaybackAndSeedsNextUp() throws {
        let load = try offlineLoad(record(1, 1), manual: 1)
        XCTAssertEqual(load.acceptedAudioTrackIndex, 1)
        XCTAssertEqual(load.prepared.session.audioTrackIndex, 1)
        let model = try PlayerPolishFixture.make(in: self, offline: true).model
        model.viewingAudioSeedOrdinal = 1
        model.reconcileOfflineAudio(acceptedIndex: load.acceptedAudioTrackIndex)
        XCTAssertEqual(model.pendingAudioFfIndex, 1)
        XCTAssertEqual(model.viewingAudioSeedOrdinal, 1)
        XCTAssertEqual(model.lastLoadRequest?.preferredAudioTrackIndex, 1)

        model.viewingAudioSeedOrdinal = nil
        model.reconcileOfflineAudio(acceptedIndex: 1)
        XCTAssertNil(model.viewingAudioSeedOrdinal, "Restoring a track on Retry doesn't start a new viewing")
    }

    func testInvalidManualPickFallsBackToANonzeroLanguageMatch() throws {
        let load = try offlineLoad(record(1, 1), manual: 2, viewing: "jpn")
        XCTAssertNil(load.acceptedAudioTrackIndex)
        XCTAssertEqual(load.prepared.session.audioTrackIndex, 1)
    }

    func testTranscodedTrackZeroDoesNotSeedTheOriginalFilesAudioChoice() throws {
        let original = record(1, 1)
        let source = try offlineLoad(original, manual: 0)
        XCTAssertEqual(source.prepared.selectedVersion.audioTracks?.first?.language, "eng")
        var smaller = original
        smaller.format = "2mbps"
        let tracks: [[String: Any]] = [["index": 0, "language": "jpn"]]
        let load = try offlineLoad(smaller, manual: 0, changes: ["quality": "2mbps", "audioTracks": tracks])
        XCTAssertEqual(load.prepared.selectedVersion.audioTracks?.first?.language, "jpn")
        XCTAssertEqual(load.prepared.session.audioTrackIndex, 0)
        XCTAssertNil(load.acceptedAudioTrackIndex, "The file has a track zero, but it was the source's second track")
        // Either side can tell us this is a smaller copy.
        XCTAssertNil(try offlineLoad(original, manual: 0, changes: ["effectiveQuality": "2mbps"]).acceptedAudioTrackIndex)
        XCTAssertNil(try offlineLoad(smaller, manual: 0).acceptedAudioTrackIndex)
    }

    // MARK: The player

    /// An offline fixture whose next download is `next`, looked up by the
    /// stub rather than the downloads store.
    private func makeOfflineModel(position: Double = 1_200, next: DownloadRecord?,
                                  credits: TimeRange? = nil) throws -> (PlayerViewModel, VividPlaybackController.LoadEpoch) {
        let fixture = try PlayerPolishFixture.make(
            in: self, position: position, offline: true,
            version: PlayerPolishFixture.version(credits: credits)
        )
        let model = fixture.model
        var answer = next
        model.offlineNextUpLookup = { _ in answer }
        model.offlineWatchedLookup = { _ in false }
        lookupAnswer = { answer = $0 }
        model.loadNextUpCandidate(for: try XCTUnwrap(model.currentWatchDetail))
        return (model, fixture.epoch)
    }

    /// Changes what the stub finds from now on.
    private var lookupAnswer: @MainActor (DownloadRecord?) -> Void = { _ in }

    private func offlineWrites(_ model: PlayerViewModel) -> [(position: Double, completed: Bool)] {
        (model.testRecorder?.entries ?? []).compactMap { entry -> (position: Double, completed: Bool)? in
            guard case .offlineProgress(let position, let completed) = entry else { return nil }
            return (position, completed)
        }
    }

    func testOfflinePlaybackFindsTheNextDownloadOnTheDevice() throws {
        var asked: OfflineNextUp.Current?
        let fixture = try PlayerPolishFixture.make(in: self, offline: true)
        let model = fixture.model
        model.offlineNextUpLookup = { current in
            asked = current
            return self.record(1, 2, leaf: PlayerPolishFixture.nextContentId)
        }

        model.loadNextUpCandidate(for: try XCTUnwrap(model.currentWatchDetail))
        model.loadNextUpOnDeckItems(for: try XCTUnwrap(model.currentWatchDetail))

        XCTAssertEqual(asked, OfflineNextUp.Current(leafId: PlayerPolishFixture.contentId, seriesId: "fixture-series",
                                                    seasonNumber: 1, episodeNumber: 1))
        XCTAssertEqual(model.nextUpEpisode?.contentId, PlayerPolishFixture.nextContentId)
        XCTAssertEqual(model.nextUpEpisode?.offlineDownloadId, "download-s1e2")
        // Nothing is fetched: no lookup task, no catalogue artwork, no On Deck.
        XCTAssertNil(model.nextUpLookupTask)
        XCTAssertNil(model.nextUpArtworkTask)
        XCTAssertNil(model.nextUpOnDeckTask)
        XCTAssertFalse(model.isLoadingNextUpEpisode)
        XCTAssertFalse(model.isLoadingNextUpOnDeck)
        XCTAssertNil(model.nextUpLookupError)
        XCTAssertTrue(model.canShowNextUpScreen)
    }

    func testTheLastDownloadOpensNoNextUpPrompt() throws {
        let (model, epoch) = try makeOfflineModel(position: 3_590, next: nil)
        XCTAssertNil(model.nextUpEpisode)
        XCTAssertFalse(model.canShowNextUpScreen)

        model.updateNextUpPresentation(for: 3_590)
        XCTAssertFalse(model.showNextUpScreen)

        // The end shows the finished state, with nothing to count down to.
        model.currentTime = 3_597
        let loads = model.freshLoadGeneration
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertNil(model.nextUpEpisode)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertEqual(model.freshLoadGeneration, loads)
    }

    func testAutoplayMovesToTheNextDownloadAndSavesTheEpisodeLeft() throws {
        let next = record(1, 2, leaf: PlayerPolishFixture.nextContentId)
        let (model, epoch) = try makeOfflineModel(position: 3_590, next: next)
        model.updateNextUpPresentation(for: 3_590)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertNotNil(model.nextUpCountdownSeconds)

        model.currentTime = 3_597
        let loads = model.freshLoadGeneration
        model.handleVividEvent(.init(epoch: epoch, event: .ended))

        XCTAssertEqual(model.freshLoadGeneration, loads + 1)
        let request = try XCTUnwrap(model.lastLoadRequest)
        XCTAssertEqual(request.contentId, PlayerPolishFixture.nextContentId)
        XCTAssertEqual(request.offlineDownloadId, "download-s1e2")
        // A download plays its own file: no quality carries over, and it
        // resumes from its own saved position.
        XCTAssertNil(request.preferredQualityOverride)
        XCTAssertNil(request.carriedBandwidthCap)
        XCTAssertFalse(request.startFromBeginning)
        // The episode left is saved watched at its end to the offline queue.
        let last = try XCTUnwrap(offlineWrites(model).last)
        XCTAssertTrue(last.completed)
        XCTAssertEqual(last.position, 3_600, accuracy: 0.001)
    }

    func testPlayNowSavesThePositionOfTheEpisodeLeft() throws {
        let next = record(1, 2, leaf: PlayerPolishFixture.nextContentId)
        let (model, _) = try makeOfflineModel(position: 1_500, next: next)
        model.hasStartedPlayback = true
        model.showNextUpNow()

        model.playNextEpisodeNow()

        XCTAssertEqual(model.lastLoadRequest?.offlineDownloadId, "download-s1e2")
        let write = try XCTUnwrap(offlineWrites(model).last)
        XCTAssertEqual(write.position, 1_500, accuracy: 0.001)
        XCTAssertFalse(write.completed)
    }

    func testANextDownloadAlreadyWatchedHereStartsFromTheBeginning() throws {
        let next = record(1, 2, leaf: PlayerPolishFixture.nextContentId)
        let (model, _) = try makeOfflineModel(position: 1_500, next: next)
        model.offlineWatchedLookup = { $0 == PlayerPolishFixture.nextContentId }
        model.showNextUpNow()

        model.playNextEpisodeNow()

        // Resuming would land in its credits and open Next Up again.
        XCTAssertEqual(model.lastLoadRequest?.offlineDownloadId, "download-s1e2")
        XCTAssertEqual(model.lastLoadRequest?.startFromBeginning, true)
    }

    func testANextDownloadDeletedMidPlaybackIsNotPlayed() throws {
        let next = record(1, 2, leaf: PlayerPolishFixture.nextContentId)
        let (model, _) = try makeOfflineModel(position: 1_500, next: next)
        XCTAssertNotNil(model.nextUpEpisode)
        model.showNextUpNow()
        let loads = model.freshLoadGeneration

        // Deleted from Downloads (in Picture in Picture), or its file lost.
        lookupAnswer(nil)
        model.playNextEpisodeNow()

        XCTAssertEqual(model.freshLoadGeneration, loads)
        XCTAssertNil(model.nextUpEpisode)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertEqual(model.lastLoadRequest?.contentId, PlayerPolishFixture.contentId)
    }

    func testANextDownloadReplacedMidPlaybackPlaysTheOneAfter() throws {
        let (model, _) = try makeOfflineModel(position: 1_500, next: record(1, 2))
        model.showNextUpNow()
        lookupAnswer(record(1, 3))

        model.playNextEpisodeNow()

        XCTAssertEqual(model.lastLoadRequest?.contentId, "leaf-s1e3")
        XCTAssertEqual(model.lastLoadRequest?.offlineDownloadId, "download-s1e3")
    }

    func testTheNextUpPromptLooksAgainBeforeCountingDown() throws {
        let (model, _) = try makeOfflineModel(position: 1_200, next: record(1, 2))
        XCTAssertNotNil(model.nextUpEpisode)
        // The next download goes while the episode plays.
        lookupAnswer(nil)

        model.currentTime = 3_590
        model.updateNextUpPresentation(for: 3_590)

        XCTAssertNil(model.nextUpEpisode)
        XCTAssertNil(model.nextUpCountdownSeconds)
        XCTAssertNil(model.nextUpCountdownTask)
        // Nothing opens over the playing episode.
        XCTAssertFalse(model.showNextUpScreen)
    }

    func testCreditsOpenNextUpOfflineWhenAnotherDownloadFollows() throws {
        let credits = TimeRange(start: 3_400, end: 3_600)
        let (model, _) = try makeOfflineModel(position: 3_450, next: record(1, 2), credits: credits)
        model.loadVividMarkers(for: try XCTUnwrap(model.currentWatchDetail))
        XCTAssertNotNil(model.creditsNextUpRange)

        model.updateNextUpPresentation(for: 3_450)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertEqual(model.nextUpPresentationSource, .credits)

        let last = try makeOfflineModel(position: 3_450, next: nil, credits: credits).0
        last.loadVividMarkers(for: try XCTUnwrap(last.currentWatchDetail))
        XCTAssertNil(last.creditsNextUpRange)
    }

    func testEndOfEpisodeIsOfferedOfflineAndHoldsTheNextDownload() throws {
        let (model, epoch) = try makeOfflineModel(position: 3_590, next: record(1, 2))
        XCTAssertTrue(model.sleepTimerChoices.contains(.endOfEpisode))
        model.setSleepTimer(.endOfEpisode)
        model.updateNextUpPresentation(for: 3_590)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertNil(model.nextUpCountdownSeconds)

        model.currentTime = 3_597
        let loads = model.freshLoadGeneration
        model.handleVividEvent(.init(epoch: epoch, event: .ended))

        XCTAssertTrue(model.hasReachedEndOfFile)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertEqual(model.freshLoadGeneration, loads)
        XCTAssertEqual(model.lastLoadRequest?.contentId, PlayerPolishFixture.contentId)
        XCTAssertEqual(model.sleepTimer.choice, .off)
        // The end still saves the episode watched.
        XCTAssertTrue(offlineWrites(model).contains { $0.completed })
    }

    func testAStreamedEpisodeNeverAsksTheDownloadsForItsNextUp() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        var asked = false
        model.offlineNextUpLookup = { _ in
            asked = true
            return nil
        }
        XCTAssertNil(model.offlineNextUpCandidate(for: try XCTUnwrap(model.currentWatchDetail)))
        model.revalidateOfflineNextUp()
        XCTAssertFalse(asked)
        // The streamed fixture's own next episode is untouched.
        XCTAssertEqual(model.nextUpEpisode?.contentId, PlayerPolishFixture.nextContentId)
        XCTAssertNil(model.nextUpEpisode?.offlineDownloadId)
    }
}
