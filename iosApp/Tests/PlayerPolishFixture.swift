// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A player view model on a healthy, playing episode with another one after
/// it, with no media opened and no server reached. Shared by the sleep
/// timer, offline skip marker and player control tests.
@MainActor
enum PlayerPolishFixture {
    static let contentId = "fixture-episode-1"
    static let nextContentId = "fixture-episode-2"
    static let duration: Double = 3_600

    struct Fixture {
        let model: PlayerViewModel
        let epoch: VividPlaybackController.LoadEpoch
    }

    /// Autoplay is on with a 30-second prompt for the test, and both are put
    /// back afterwards.
    static func make(
        in test: XCTestCase,
        position: Double = 1_200,
        offline: Bool = false,
        version: FileVersion? = nil
    ) throws -> Fixture {
        let settings = PlayerSettings.shared
        let savedAutoPlay = settings.autoPlayNextEpisode
        let savedPromptSeconds = settings.nextUpPromptSeconds
        let savedSpeed = settings.playbackSpeed
        let savedDelay = settings.subtitleSyncMs
        let savedAutoSkipIntro = settings.autoSkipIntro
        let savedAutoSkipCredits = settings.autoSkipCredits
        let savedSkipper = settings.introDBEnabled
        settings.setAutoPlayNextEpisode(true)
        settings.setNextUpPromptSeconds(30)

        let model = PlayerViewModel()
        // With a recorder installed, progress and watched writes are recorded
        // instead of reaching the server or the downloads queue.
        model.testRecorder = PlayerTestRecorder()
        let retained = TeardownBox(model)
        test.addTeardownBlock { @MainActor in
            if let model = retained.object {
                model.cleanup()
                await model.waitForCleanupCompletion()
            }
            retained.object = nil
            settings.setAutoPlayNextEpisode(savedAutoPlay)
            settings.setNextUpPromptSeconds(savedPromptSeconds)
            settings.setPlaybackSpeed(savedSpeed)
            settings.setSubtitleSyncMs(savedDelay)
            settings.autoSkipIntro = savedAutoSkipIntro
            settings.autoSkipCredits = savedAutoSkipCredits
            settings.introDBEnabled = savedSkipper
        }

        let spec: VividLoadSpec
        if offline {
            spec = try VividLoadSpec(
                offlineURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fixture-episode.mp4"),
                startPosition: 0, audioOnly: false, panelIsInHDRMode: false
            )
        } else {
            spec = try VividLoadSpec(
                directURL: try XCTUnwrap(URL(string: "https://media.example.invalid/fixture-episode.mp4")),
                headers: [:], startPosition: 0, audioOnly: false, panelIsInHDRMode: false
            )
        }
        let epoch = model.vividPlaybackController.beginLoad(spec, shouldPlayWhenReady: true)
        model.activeVividLoadEpoch = epoch
        model.establishedVividLoadEpoch = epoch
        model.startedVividLoadEpoch = epoch
        if offline {
            model.offlinePlaybackContext = .init(downloadId: "fixture-download", mediaItemId: contentId)
            // As a real offline load names its session.
            model.activePlaybackSessionId = "offline-fixture-download"
        } else {
            model.activePlaybackSessionId = "fixture-session"
        }

        model.currentWatchDetail = try watchDetail()
        model.currentSelectedVersion = version ?? Self.version()
        model.lastLoadRequest = PlayerViewModel.LoadRequest(
            contentId: contentId, preferredFileId: 42, preferredAudioTrackIndex: nil,
            preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil,
            startFromBeginning: false
        )
        if !offline {
            let next = try JSONDecoder().decode(EpisodeListItem.self, from: Data(
                #"{"contentId":"fixture-episode-2","seasonNumber":1,"episodeNumber":2,"title":"The next one"}"#.utf8
            ))
            model.nextUpEpisode = PlayerNextUpEpisode(episode: next, seriesId: "fixture-series",
                                                      seriesTitle: "Fixture series")
        }
        model.duration = duration
        model.currentTime = position
        model.isLoading = false
        model.isBuffering = false
        model.isPlaying = true
        return Fixture(model: model, epoch: epoch)
    }

    static func watchDetail(type: String = "episode") throws -> WatchDetail {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(WatchDetail.self, from: Data("""
            {"content_id":"\(contentId)","type":"\(type)","title":"Pilot","series_id":"fixture-series",
             "series_title":"Fixture series","season_number":1,"episode_number":1}
            """.utf8))
    }

    static func version(intro: TimeRange? = nil, credits: TimeRange? = nil, recap: TimeRange? = nil) -> FileVersion {
        FileVersion(fileId: 42, fileName: "fixture.mp4", resolution: "1920x1080", codecVideo: "h264",
                    codecAudio: "aac", hdr: false, container: "mp4", fileSize: 1_000,
                    duration: duration, bitrate: 8_000_000, videoTracks: nil, audioTracks: nil,
                    subtitleTracks: nil, chapters: nil, intro: intro, credits: credits, recap: recap)
    }
}
