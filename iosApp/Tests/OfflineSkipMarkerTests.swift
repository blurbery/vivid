// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A download plays with the intro, credits and recap markers saved in its
/// manifest, and never asks the public marker services.
@MainActor
final class OfflineSkipMarkerTests: XCTestCase {
    private let intro = TimeRange(start: 60, end: 150)
    private let credits = TimeRange(start: 3_300, end: 3_450)

    func testOfflinePlaybackPublishesTheSavedMarkersWithoutAPublicLookup() throws {
        let model = try makeOfflineModel(position: 0)
        let detail = try XCTUnwrap(model.currentWatchDetail)
        // The skipper is on, so only the download itself holds the lookup back.
        model.settings.introDBEnabled = true
        XCTAssertTrue(VividSkipSource.isEnabled)

        model.loadVividMarkers(for: detail)

        XCTAssertEqual(model.introRange?.start, 60)
        XCTAssertEqual(model.introRange?.end, 150)
        XCTAssertEqual(model.creditsRange?.start, 3_300)
        XCTAssertEqual(model.creditsRange?.end, 3_450)
        // This file carries no recap.
        XCTAssertNil(model.recapRange)
        // The episode has a series and numbers and the skipper may be on,
        // but a download still starts no public lookup.
        XCTAssertNil(model.introDBLookupTask)
    }

    func testTheSameEpisodeStreamedStartsThePublicLookup() throws {
        let model = try PlayerPolishFixture.make(
            in: self, position: 0, version: PlayerPolishFixture.version(intro: intro, credits: credits)
        ).model
        model.settings.introDBEnabled = true

        model.loadVividMarkers(for: try XCTUnwrap(model.currentWatchDetail))

        // The file's markers are up at once, and the lookup is under way.
        XCTAssertEqual(model.introRange?.start, 60)
        XCTAssertNotNil(model.introDBLookupTask)
        model.introDBLookupTask?.cancel()
    }

    func testOfflinePlaybackPublishesASavedRecap() throws {
        let model = try PlayerPolishFixture.make(
            in: self, position: 10, offline: true,
            version: PlayerPolishFixture.version(intro: intro, credits: credits, recap: TimeRange(start: 0, end: 45))
        ).model
        model.settings.autoSkipIntro = false

        model.loadVividMarkers(for: try XCTUnwrap(model.currentWatchDetail))

        XCTAssertEqual(model.recapRange?.start, 0)
        XCTAssertEqual(model.recapRange?.end, 45)
        XCTAssertTrue(model.showIntroSkip)
        XCTAssertNil(model.introDBLookupTask)
    }

    func testOfflineManualPromptsFollowThePlayhead() throws {
        let model = try makeOfflineModel(position: 0)
        model.settings.autoSkipIntro = false
        model.settings.autoSkipCredits = false
        model.loadVividMarkers(for: try XCTUnwrap(model.currentWatchDetail))

        XCTAssertFalse(model.showIntroSkip)
        model.currentTime = 90
        XCTAssertTrue(model.showIntroSkip)
        XCTAssertFalse(model.showCreditsSkip)
        model.currentTime = 150
        XCTAssertFalse(model.showIntroSkip)
        model.currentTime = 3_350
        XCTAssertTrue(model.showCreditsSkip)
        model.currentTime = 3_450
        XCTAssertFalse(model.showCreditsSkip)
    }

    func testOfflineAutomaticIntroSkipStartsItsCountdown() throws {
        let model = try makeOfflineModel(position: 90)
        model.settings.autoSkipIntro = true
        model.settings.autoSkipCredits = false

        model.loadVividMarkers(for: try XCTUnwrap(model.currentWatchDetail))

        XCTAssertEqual(model.introAutoSkipCountdownSeconds, PlayerViewModel.introAutoSkipCountdownDefaultSeconds)
        XCTAssertNotNil(model.pendingAutoSkipIntroKey)
        model.cancelIntroAutoSkip()
        XCTAssertNil(model.introAutoSkipCountdownSeconds)
    }

    func testOfflineAutomaticCreditsSkipActsOncePerMarker() throws {
        let model = try makeOfflineModel(position: 3_350)
        model.settings.autoSkipIntro = false
        model.settings.autoSkipCredits = true

        model.loadVividMarkers(for: try XCTUnwrap(model.currentWatchDetail))

        let key = try XCTUnwrap(model.currentCreditsSkipKey(for: credits))
        XCTAssertEqual(model.autoSkippedCreditsKey, key)
    }

    func testAManifestWithoutMarkersPublishesNone() throws {
        let fixture = try PlayerPolishFixture.make(in: self, position: 90, offline: true)
        let model = fixture.model

        model.loadVividMarkers(for: try XCTUnwrap(model.currentWatchDetail))

        XCTAssertNil(model.introRange)
        XCTAssertNil(model.creditsRange)
        XCTAssertNil(model.recapRange)
        XCTAssertFalse(model.showIntroSkip)
        XCTAssertNil(model.introDBLookupTask)
    }

    func testTheOfflineBuilderCarriesTheManifestMarkersToTheSelectedFile() throws {
        let fields: [String: Any] = [
            "download_id": "fixture-download", "content_id": PlayerPolishFixture.contentId, "type": "episode",
            "title": "Pilot", "quality": "original", "media_file_id": 42, "container": "mkv",
            "codec_video": "hevc", "codec_audio": "eac3", "file_size": 1_000_000_000, "duration_seconds": 3_600,
            "intro": ["start": 60, "end": 150], "credits": ["start": 3_300, "end": 3_450],
            "recap": ["start": 0, "end": 45],
        ]
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let manifest = try decoder.decode(OfflineManifest.self, from: JSONSerialization.data(withJSONObject: fields))
        let record = DownloadRecord(
            id: manifest.downloadId, contentId: PlayerPolishFixture.contentId, episodeId: nil,
            mediaFileId: 42, format: "original", serverStatus: "ready", localStatus: .completed,
            fileSize: 100, bytesDownloaded: 100, registeredAt: .distantPast
        )
        let prepared = OfflinePlaybackBuilder.loadPreparedPlayback(
            record: record, manifest: manifest,
            mediaURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fixture-episode.mp4"),
            sidecars: [], resumePosition: nil, preferredAudioTrackIndex: nil, viewingAudioLanguage: nil,
            audioLanguage: nil
        ).prepared

        XCTAssertEqual(prepared.selectedVersion.intro?.start, 60)
        XCTAssertEqual(prepared.selectedVersion.intro?.end, 150)
        XCTAssertEqual(prepared.selectedVersion.credits?.start, 3_300)
        XCTAssertEqual(prepared.selectedVersion.credits?.end, 3_450)
        XCTAssertEqual(prepared.selectedVersion.recap?.start, 0)
        XCTAssertEqual(prepared.selectedVersion.recap?.end, 45)
    }

    private func makeOfflineModel(position: Double) throws -> PlayerViewModel {
        try PlayerPolishFixture.make(
            in: self, position: position, offline: true,
            version: PlayerPolishFixture.version(intro: intro, credits: credits)
        ).model
    }
}
