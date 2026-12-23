// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Emby and Jellyfin: changing quality can open another file of the title,
/// where the old file's audio position and subtitle stream number name other
/// tracks. iOS and Apple TV.
///
/// Loads run up to opening the stream, which the prepared session doesn't
/// name, so no media is opened.
@MainActor
final class QualityChangeTrackTests: XCTestCase {
    private typealias Bridge = PlaybackSessionBridge
    private typealias LoadRequest = PlayerViewModel.LoadRequest

    private let contentId = PlayerPolishFixture.contentId
    private let fullHD = PlaybackFallbackMode.fullHD.rawValue

    // MARK: - Fixtures

    private func version(_ fileId: Int, _ resolution: String, audio: [String]) -> FileVersion {
        FileVersion(
            fileId: fileId, fileName: "film-\(fileId).mkv", resolution: resolution, codecVideo: "hevc",
            codecAudio: "eac3", hdr: false, container: "mkv", fileSize: 1_000, duration: 3_600,
            bitrate: 8_000_000, videoTracks: nil,
            audioTracks: audio.map {
                AudioTrack(index: nil, codec: "eac3", channels: 6, channelLayout: nil, bitrate: nil, sampleRate: nil,
                           language: $0, title: nil, embeddedTitle: nil, isDefault: nil)
            },
            subtitleTracks: nil, chapters: nil
        )
    }

    /// The 4K file, and a 1080p one with its tracks in another order.
    private var ultraHD: FileVersion { version(1, "3840x2160", audio: ["eng", "jpn"]) }
    private var reordered: FileVersion { version(2, "1920x1080", audio: ["fre", "jpn", "eng"]) }

    private func subtitle(_ id: Int64, _ language: String, ffIndex: Int?, external: Bool = false) -> PlayerTrack {
        PlayerTrack(trackId: id, kind: .sub, title: nil, lang: language, codec: "subrip", audioChannelCount: nil,
                    bitrate: nil, isDefault: false, isForced: false, isHearingImpaired: false, isExternal: external,
                    isSelected: false, ffIndex: ffIndex, srcId: nil)
    }

    private func request(fileId: Int? = nil, audio: Int? = nil, subtitle: Int? = nil, sidecar: Int64? = nil,
                         source: Int? = nil) -> LoadRequest {
        var request = LoadRequest(
            contentId: contentId, preferredFileId: fileId, preferredAudioTrackIndex: audio,
            preferredSubtitleTrackIndex: subtitle, preferredSidecarSubtitleTrackId: sidecar, startFromBeginning: false
        )
        request.trackSourceFileId = source
        return request
    }

    /// A player part-way through `file`, started without choosing a version.
    private func player(on file: FileVersion, audio ordinal: Int) throws -> PlayerViewModel {
        let model = try PlayerPolishFixture.make(in: self, version: file).model
        model.lastLoadRequest = request()
        model.adoptTrackSource(fileID: file.fileId)
        model.audioTracks = (file.audioTracks ?? []).enumerated().map { index, track in
            PlayerTrack(trackId: Int64(index + 1), kind: .audio, title: nil, lang: track.language, codec: track.codec,
                        audioChannelCount: 6, bitrate: nil, isDefault: false, isForced: false,
                        isHearingImpaired: false, isExternal: false, isSelected: false, ffIndex: index + 1, srcId: index)
        }
        model.selectedAudioId = Int64(ordinal + 1)
        return model
    }

    /// What `action` asks to load, without loading it.
    private func asked(of model: PlayerViewModel, _ action: (PlayerViewModel) -> Void) throws -> LoadRequest {
        var asked: LoadRequest?
        model.debugFreshLoadInterceptor = { request, _ in
            asked = request
            return true
        }
        action(model)
        model.debugFreshLoadInterceptor = nil
        return try XCTUnwrap(asked)
    }

    /// The audio the bridge starts `file` with for `request`.
    private func startingAudio(
        _ request: LoadRequest, in model: PlayerViewModel, file: FileVersion, settings: String = "en",
        isSilo: Bool = false
    ) -> Int? {
        let sent = model.sessionStartRequest(for: request, resumePosition: nil, allowNearEndResume: true)
        return Bridge.startingAudioOrdinal(
            for: sent, version: file, seriesId: nil, settingsLanguage: settings,
            indexesApply: Bridge.trackIndexesApply(sent, to: file.fileId, isSilo: isSilo)
        )
    }

    /// Runs `request` through a real load that the server answers with
    /// `file`. It ends at opening the stream.
    private func load(_ request: LoadRequest, in model: PlayerViewModel, answeredWith file: FileVersion) async throws {
        let prepared = PreparedPlayback(
            watchDetail: try PlayerPolishFixture.watchDetail(type: "movie"), selectedVersion: file,
            session: PlaybackSessionResponse(
                sessionId: "native-session", userId: nil, profileId: nil, mediaFileId: file.fileId,
                playMethod: "DirectPlay", position: 0, isPaused: false, streamUrl: "", audioTrackIndex: nil,
                durationSeconds: 3_600, subtitleUrls: nil, playbackInfo: nil
            )
        )
        model.testRecorder?.prepareFreshPlayback = { _ in prepared }
        var request = request
        // Marked as an intro only so the load fetches no artwork or markers
        // for the fixture's title.
        request.cinemaIntro = CinemaIntro(contentId: contentId, kind: .preRoll)
        model.beginFreshLoad(request: request, progressPosition: nil)
        await model.freshLoadTask?.value
        XCTAssertNotNil(model.error, "the stream has nothing to open")
        XCTAssertEqual(model.currentSelectedVersion?.fileId, file.fileId)
    }

    // MARK: - Audio

    func testAnotherFileIsStartedByLanguageNotByTheOldPosition() throws {
        let model = try player(on: ultraHD, audio: 0)
        let request = try asked(of: model) { $0.switchQuality(fullHD) }
        XCTAssertNil(request.preferredFileId, "the quality still picks the file")
        let chosen = Bridge.selectVersion(from: [ultraHD, reordered], lastFileId: nil, preferredQuality: fullHD)
        XCTAssertEqual(chosen.fileId, 2)
        XCTAssertEqual(request.preferredAudioTrackIndex, 0)
        XCTAssertEqual(startingAudio(request, in: model, file: chosen), 2, "English, not the French at position 0")
    }

    func testAnExplicitLanguageIsKeptWhereTheNewFileHasIt() throws {
        let model = try player(on: version(1, "3840x2160", audio: ["eng", "fre", "jpn"]), audio: 2)
        model.viewingAudioLanguage = "jpn"
        let request = try asked(of: model) { $0.switchQuality(fullHD) }
        XCTAssertEqual(startingAudio(request, in: model, file: reordered), 1)
        let withoutJapanese = version(3, "1920x1080", audio: ["fre", "ger", "eng"])
        XCTAssertEqual(startingAudio(request, in: model, file: withoutJapanese), 2,
                       "without the language, Settings decides")
        XCTAssertEqual(startingAudio(request, in: model, file: withoutJapanese, settings: "de"), 1)
    }

    func testTheSameFileKeepsItsExactTrack() throws {
        let commentary = version(1, "1920x1080", audio: ["eng", "eng"])
        let model = try player(on: commentary, audio: 1)
        let request = try asked(of: model) { $0.switchQuality(fullHD) }
        XCTAssertEqual(startingAudio(request, in: model, file: commentary), 1)
    }

    func testRetryAlsoSaysWhichFileItsTrackCameFrom() throws {
        let model = try player(on: ultraHD, audio: 0)
        model.hasStartedPlayback = true
        let request = try asked(of: model) { $0.retry() }
        XCTAssertEqual(startingAudio(request, in: model, file: ultraHD), 0)
        XCTAssertEqual(startingAudio(request, in: model, file: reordered), 2)
    }

    func testAnotherVersionForAPrismGroupIsStartedByLanguage() throws {
        let model = try player(on: ultraHD, audio: 0)
        let request = try asked(of: model) { $0.prismLoad(contentId: contentId, fileId: 2, position: 30) }
        XCTAssertEqual(request.preferredFileId, 2)
        XCTAssertEqual(startingAudio(request, in: model, file: reordered), 2)
    }

    func testSiloIgnoresWhereTheTracksCameFrom() throws {
        let model = try player(on: ultraHD, audio: 0)
        for (asked, chosen, expected) in [(nil, 2, true), (2, 2, true), (1, 2, false)] as [(Int?, Int, Bool)] {
            var sent = model.sessionStartRequest(
                for: request(fileId: asked, audio: 0, source: 1), resumePosition: nil, allowNearEndResume: true)
            XCTAssertEqual(Bridge.trackIndexesApply(sent, to: chosen, isSilo: true), expected)
            sent.trackSourceFileId = nil
            XCTAssertEqual(Bridge.trackIndexesApply(sent, to: chosen, isSilo: true), expected)
        }
    }

    // MARK: - The player's held picks

    func testAnotherFileDropsTheHeldNumbersAndKeepsTheSubtitleLanguage() async throws {
        let model = try player(on: ultraHD, audio: 1)
        model.viewingSubtitlePrefs = PlayerViewModel.viewingSubtitlePrefs(for: subtitle(4, "ger", ffIndex: 4))
        try await load(request(audio: 1, subtitle: 4, source: 1), in: model, answeredWith: reordered)

        XCTAssertNil(model.pendingAudioFfIndex)
        XCTAssertNil(model.pendingSubtitleFfIndex)
        XCTAssertFalse(model.hasExplicitSubtitleChoice, "the subtitle is chosen again, by language")
        let prefs = try XCTUnwrap(model.prefsForCurrentItem)
        XCTAssertEqual(prefs.preferredLanguage, "ger")
        XCTAssertEqual(prefs.mode, .always)
        XCTAssertTrue(prefs.disableWhenNoLanguageMatch, "a file without the language plays without subtitles")

        // A Retry or another change from here reads the new file's tracks.
        let last = try XCTUnwrap(model.lastLoadRequest)
        XCTAssertNil(last.preferredAudioTrackIndex)
        XCTAssertNil(last.preferredSubtitleTrackIndex)
        XCTAssertEqual(last.trackSourceFileId, 2)
    }

    func testTheSameFileKeepsTheHeldNumbers() async throws {
        let model = try player(on: ultraHD, audio: 1)
        let sidecar = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 6)
        try await load(request(audio: 1, subtitle: 6, sidecar: sidecar, source: 1), in: model, answeredWith: ultraHD)

        XCTAssertEqual(model.pendingAudioFfIndex, 1)
        XCTAssertEqual(model.pendingSubtitleFfIndex, 6)
        XCTAssertEqual(model.pendingSidecarSubtitleTrackId, sidecar)
        XCTAssertTrue(model.hasExplicitSubtitleChoice)
        XCTAssertEqual(model.lastLoadRequest?.preferredAudioTrackIndex, 1)
        XCTAssertEqual(model.lastLoadRequest?.trackSourceFileId, 1)
    }

    func testSubtitlesTurnedOffStayOffInAnotherFile() async throws {
        let model = try player(on: ultraHD, audio: 0)
        model.disableSubtitles()
        let request = try asked(of: model) { $0.switchQuality(fullHD) }
        XCTAssertEqual(request.preferredSubtitleTrackIndex, -1)
        try await load(request, in: model, answeredWith: reordered)

        XCTAssertEqual(model.pendingSubtitleFfIndex, -1)
        XCTAssertTrue(model.hasExplicitSubtitleChoice, "Auto doesn't turn them back on")
        XCTAssertTrue(model.hasDisabledServerSubtitlesForResume)
        XCTAssertNil(model.pendingAudioFfIndex)
    }

    /// An OpenSubtitles file is put back by the load itself, and only when
    /// nothing has handed the choice to Auto first.
    func testAnOpenSubtitlesFileStillOwnsTheChoiceInAnotherFile() async throws {
        let model = try player(on: ultraHD, audio: 0)
        let file = subtitle(9_000_000_000, "eng", ffIndex: nil, external: true)
        XCTAssertFalse(SubtitleTrackIdSpace.isSidecar(file.trackId))
        model.subtitleTracks = [subtitle(3, "eng", ffIndex: 3), file]
        model.selectedSubtitleId = file.trackId
        model.hasExplicitSubtitleChoice = true
        let request = try asked(of: model) { $0.switchQuality(fullHD) }
        XCTAssertEqual(request.preferredSubtitleTrackIndex, -1)
        try await load(request, in: model, answeredWith: reordered)

        XCTAssertEqual(model.pendingSubtitleFfIndex, -1)
        XCTAssertTrue(model.hasExplicitSubtitleChoice)
    }

    /// A server subtitle file is numbered per version too.
    func testAServersSubtitleFileIsNotCarriedByNumberToAnotherFile() async throws {
        let model = try player(on: ultraHD, audio: 0)
        let sidecar = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 6)
        model.viewingSubtitlePrefs = PlayerViewModel.viewingSubtitlePrefs(
            for: subtitle(sidecar, "eng", ffIndex: nil, external: true))
        try await load(request(audio: 0, subtitle: 6, sidecar: sidecar, source: 1), in: model, answeredWith: reordered)

        XCTAssertNil(model.pendingSidecarSubtitleTrackId)
        XCTAssertNil(model.lastLoadRequest?.preferredSidecarSubtitleTrackId)
        XCTAssertNil(model.pendingSubtitleFfIndex)
        XCTAssertEqual(model.prefsForCurrentItem?.preferredLanguage, "eng")
    }

    /// The number mustn't come back with a later Retry, where it would stop
    /// the choice by language without naming a subtitle.
    func testRetryAfterAnotherFileOpensDoesNotBringBackAServerSubtitleFile() async throws {
        let model = try player(on: ultraHD, audio: 0)
        let file = subtitle(SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 6), "eng", ffIndex: nil, external: true)
        model.subtitleTracks = [file]
        model.selectedSubtitleId = file.trackId
        model.hasExplicitSubtitleChoice = true
        let change = try asked(of: model) { $0.switchQuality(fullHD) }
        XCTAssertEqual(change.preferredSidecarSubtitleTrackId, file.trackId)
        XCTAssertEqual(change.preferredProtocolV3SubtitleIndex, 6)
        try await load(change, in: model, answeredWith: reordered)

        let retry = try asked(of: model) { $0.retry() }
        XCTAssertNil(retry.preferredProtocolV3SubtitleIndex)
        XCTAssertNil(retry.preferredSidecarSubtitleTrackId)
        XCTAssertNil(retry.preferredSubtitleTrackIndex)
    }

    func testADownloadIsLeftAlone() throws {
        let model = try player(on: ultraHD, audio: 1)
        model.lastLoadRequest = request(fileId: 1, audio: 1)
        model.lastLoadRequest?.offlineDownloadId = "download"
        model.pendingAudioFfIndex = 1
        model.adoptTrackSource(fileID: 2)
        XCTAssertEqual(model.pendingAudioFfIndex, 1)
        XCTAssertNil(model.lastLoadRequest?.trackSourceFileId)
    }
}
