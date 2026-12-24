import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The normal subtitle delay lasts for the title being played and the next
/// episodes of its series, then goes back to 0, and is never saved.
///
/// The loads are real up to opening the stream. Each prepared session names
/// none, so it stops there, after the player has learnt what it is opening.
@MainActor
final class SubtitleDelayPerTitleTests: XCTestCase {
    private struct Title {
        let contentId: String
        var seriesId: String?
    }

    private let episode = Title(contentId: "episode-1", seriesId: "series")
    private let nextEpisode = Title(contentId: "episode-2", seriesId: "series")
    private let film = Title(contentId: "film")

    func testReloadsAndRetriesOfTheTitleKeepTheDelay() async throws {
        for title in [episode, film] {
            let model = try await player(on: title, delay: 3_000)
            model.retry()
            await model.freshLoadTask?.value
            XCTAssertEqual(model.subtitleDelayMs, 3_000, "\(title) after Retry")
            // As a quality change, another version, a return from AirPlay and
            // a recovery load it again.
            try await load(title, in: model)
            XCTAssertEqual(model.subtitleDelayMs, 3_000, "\(title) after a reload")
        }
    }

    func testTheDelayFollowsTheSeriesAndNothingElse() async throws {
        let model = try await player(on: episode, delay: -1_500)
        try await load(nextEpisode, in: model)
        XCTAssertEqual(model.subtitleDelayMs, -1_500)

        try await load(film, in: model)
        XCTAssertEqual(model.subtitleDelayMs, 0)
        // Going back to the series starts at 0 too.
        try await load(episode, in: model)
        XCTAssertEqual(model.subtitleDelayMs, 0)

        model.setSubtitleSyncMilliseconds(500)
        try await load(Title(contentId: "other-episode", seriesId: "other-series"), in: model)
        XCTAssertEqual(model.subtitleDelayMs, 0)
    }

    /// Offline Next Up goes by the download's record, so its next episode can
    /// have a manifest that names no series.
    func testADownloadWithNoSeriesInItsManifestGoesByItsRecord() async throws {
        let model = try await player(on: episode, delay: 700)
        for (series, expected) in [("series", 700), ("other-series", 0)] {
            let record = DownloadRecord(
                id: "download", contentId: series, episodeId: "episode-2", mediaFileId: 1,
                format: "original", serverStatus: "ready", localStatus: .completed, fileSize: 100, bytesDownloaded: 100,
                mediaFilename: "media.mp4", manifestFilename: "manifest.json", title: "Title", type: "episode",
                seriesId: series, seriesTitle: "Series", seasonNumber: 1, episodeNumber: 2,
                registeredAt: Date(timeIntervalSince1970: 0)
            )
            let manifest = try JSONDecoder().decode(OfflineManifest.self, from: Data("""
                {"downloadId":"download","contentId":"episode-2","type":"episode","title":"Title",
                 "quality":"original","mediaFileId":1}
                """.utf8))
            let offline = OfflinePlaybackBuilder.loadPreparedPlayback(
                record: record, manifest: manifest, mediaURL: URL(fileURLWithPath: NSTemporaryDirectory()),
                sidecars: [], resumePosition: nil, preferredAudioTrackIndex: nil, viewingAudioLanguage: nil,
                audioLanguage: "en"
            )
            XCTAssertNil(offline.prepared.watchDetail.seriesId)
            // As a load does once it has prepared the download.
            model.offlinePlaybackContext = .init(downloadId: offline.downloadId, mediaItemId: offline.mediaItemId,
                                                 seriesKey: offline.seriesKey)
            model.carrySubtitleDelay(to: offline.prepared.watchDetail)
            XCTAssertEqual(model.subtitleDelayMs, expected, series)
        }
    }

    func testTheQueueKeepsTheDelayOnlyForTheSameSeriesOrTitle() async throws {
        for (queued, expected) in [(film, 0), (Title(contentId: "other", seriesId: "other-series"), 0),
                                   (nextEpisode, 800), (episode, 800)] {
            let model = try await player(on: episode, delay: 800)
            try revive(model)
            model.playbackQueue = PlaybackQueue { .init(server: "s", profile: "p", account: nil) }
            model.attachPlaybackQueue(to: episode.contentId, offline: false)
            let entry = PlaybackQueueEntry(contentId: queued.contentId, title: "Queued", seriesId: queued.seriesId)
            model.playbackQueue.add(entry, next: true)
            let prepared = try playback(of: queued)
            model.testRecorder?.prepareFreshPlayback = { _ in prepared }
            model.playQueuedItem(entry)
            await model.freshLoadTask?.value
            XCTAssertEqual(model.lastLoadRequest?.contentId, queued.contentId)
            XCTAssertEqual(model.subtitleDelayMs, expected, "\(queued)")
        }
    }

    func testAPrismGroupsOtherTitleStartsWithNoDelay() async throws {
        let model = try await player(on: episode, delay: 3_000)
        let prepared = try playback(of: film)
        model.testRecorder?.prepareFreshPlayback = { _ in prepared }
        model.prismLoad(contentId: film.contentId, fileId: nil, position: 0)
        await model.freshLoadTask?.value
        XCTAssertEqual(model.subtitleDelayMs, 0)
    }

    /// Opened again from outside the player, even the same title is a new
    /// viewing.
    func testOpeningATitleStartsWithNoDelay() async throws {
        for title in [episode, nextEpisode, film] {
            let model = try await player(on: episode, delay: 3_000)
            model.playbackQueue = PlaybackQueue { .init(server: "s", profile: "p", account: nil) }
            model.debugFreshLoadInterceptor = { _, _ in true }
            model.loadAndPlay(contentId: title.contentId, startFromBeginning: false)
            XCTAssertEqual(model.subtitleDelayMs, 0, "\(title)")
        }
    }

    /// What an earlier version saved is neither applied nor written over.
    func testADelaySavedByAnEarlierVersionIsIgnoredAndLeftAlone() async throws {
        let name = "vivid-subtitle-delay-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let key = "player.serverDeviceSettings.viewer.player.subtitleSyncMs"
        defaults.set(3_000, forKey: key)

        let settings = PlayerSettings(defaults: defaults, activeScope: { "viewer" })
        XCTAssertEqual(settings.subtitleSyncMs, 0)
        settings.setSubtitleSyncMs(1_500)
        XCTAssertEqual(defaults.integer(forKey: key), 3_000)
        // The player reads the settings again as it opens, which mustn't
        // bring the old value back or drop the one in use.
        await settings.reloadForCurrentProfile()
        XCTAssertEqual(settings.subtitleSyncMs, 1_500)

        // Reset Playback Settings names the delay, so it clears both.
        let live = SiloDirectFeature.defaults
        SiloDirectFeature.defaults = defaults
        defer { SiloDirectFeature.defaults = live }
        await settings.resetAllDeviceSettings()
        XCTAssertEqual(settings.subtitleSyncMs, 0)
        XCTAssertEqual(defaults.integer(forKey: key), 0)
    }

    // MARK: Helpers

    /// A player that has opened `title`, with the viewer's delay set on it.
    /// It asks no server for artwork and keeps nothing in the app's cache.
    private func player(on title: Title, delay: Int) async throws -> PlayerViewModel {
        let model = try PlayerPolishFixture.make(in: self).model
        // Withdrawn from Now Playing, a player looks up no artwork until
        // something plays, which nothing here does.
        model.nowPlayingWithdrawnAtEnd = true
        model.downloadedCopies.rememberVersion = { _, _, _ in }
        try await load(title, in: model)
        model.setSubtitleSyncMilliseconds(delay)
        XCTAssertEqual(model.subtitleDelayMs, delay)
        return model
    }

    private func load(_ title: Title, in model: PlayerViewModel) async throws {
        let prepared = try playback(of: title)
        model.testRecorder?.prepareFreshPlayback = { _ in prepared }
        model.beginFreshLoad(
            request: PlayerViewModel.LoadRequest(
                contentId: title.contentId, preferredFileId: nil, preferredAudioTrackIndex: nil,
                preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: false
            ),
            progressPosition: nil
        )
        await model.freshLoadTask?.value
        XCTAssertEqual(model.lastLoadRequest?.contentId, title.contentId)
    }

    /// Puts a player whose stream didn't open back to playing its title, as
    /// the queue only moves on from one that is.
    private func revive(_ model: PlayerViewModel) throws {
        let spec = try VividLoadSpec(
            directURL: try XCTUnwrap(URL(string: "https://media.example.invalid/episode.mp4")),
            headers: [:], startPosition: 0, audioOnly: false, panelIsInHDRMode: false
        )
        let epoch = model.vividPlaybackController.beginLoad(spec, shouldPlayWhenReady: true)
        model.activeVividLoadEpoch = epoch
        model.establishedVividLoadEpoch = epoch
        model.startedVividLoadEpoch = epoch
        model.error = nil
        model.isLoading = false
    }

    private func playback(of title: Title) throws -> PreparedPlayback {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let series = title.seriesId.map { #","series_id":"\#($0)""# } ?? ""
        let type = title.seriesId == nil ? "movie" : "episode"
        let detail = try decoder.decode(WatchDetail.self, from: Data(
            #"{"content_id":"\#(title.contentId)","type":"\#(type)","title":"Title"\#(series)}"#.utf8))
        let plan = PlaybackEndFixtures.plan(sessionId: "silo-session", durationSeconds: PlayerPolishFixture.duration)
        let session = PlaybackSessionResponse(
            sessionId: "silo-session", userId: nil, profileId: nil, mediaFileId: 42,
            playMethod: "DirectPlay", position: 900, isPaused: false,
            streamUrl: "", audioTrackIndex: nil, durationSeconds: PlayerPolishFixture.duration,
            subtitleUrls: nil, playbackInfo: nil
        )
        return PreparedPlayback(
            watchDetail: detail, selectedVersion: PlayerPolishFixture.version(), session: session,
            protocolV3: PreparedPlaybackV3(
                playbackAttemptId: "apple:fixture", planAttemptId: "apple-plan:fixture",
                planAttemptKey: plan.planAttemptKey,
                outputContextId: ApplePlaybackV3Capabilities.snapshot().outputContextId,
                serverFeatures: [PlaybackProtocolV3.planFeature], plan: plan
            )
        )
    }
}
