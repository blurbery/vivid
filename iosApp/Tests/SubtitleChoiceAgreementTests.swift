import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A subtitle file keeps its default and hearing-impaired flags once the
/// engine holds it, so the choices that read them come out the same before
/// and after it loads, and the detail page's preview names the track the
/// player picks.
@MainActor
final class SubtitleChoiceAgreementTests: XCTestCase {
    private func makeModel() -> PlayerViewModel {
        let model = PlayerViewModel()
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

    private func subtitleFile() throws -> URL {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("vivid-subtitle-flags-test-\(UUID().uuidString).srt")
        try Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8).write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return file
    }

    private func sidecarID(_ index: Int) -> Int64 { SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: index) }

    /// Two files both called "English": a plain one, and the default SDH one.
    private func englishPair() throws -> [Int64: ExternalSubtitleTrack] {
        [sidecarID(0): ExternalSubtitleTrack(url: try subtitleFile(), name: "English", language: "eng", formatHint: "srt"),
         sidecarID(1): ExternalSubtitleTrack(url: try subtitleFile(), name: "English", language: "eng",
                                             isHearingImpaired: true, isDefault: true, formatHint: "srt")]
    }

    /// The rows the player lists for `files` once the engine holds them.
    private func mountedRows(_ files: [Int64: ExternalSubtitleTrack]) throws -> [PlayerTrack] {
        let model = makeModel()
        for (id, file) in files.sorted(by: { $0.key < $1.key }) {
            model.vividPlaybackController.addExternalSubtitleTrack(file, appTrackID: id)
        }
        model.adoptVividInventory()
        XCTAssertEqual(model.subtitleTracks.map(\.trackId), files.keys.sorted())
        return model.subtitleTracks
    }

    private func pick(_ tracks: [PlayerTrack], _ prefs: PlayerViewModel.PrefsSnapshot, audio: String = "jpn") -> Int64? {
        let result = SubtitleAutoResolver.resolve(.init(
            preferredLanguage: prefs.preferredLanguage, additionalPreferredLanguages: prefs.additionalPreferredLanguages,
            mode: prefs.mode, showForced: prefs.showForced, forcedOnly: prefs.forcedOnly,
            preferAccessibilityTracks: prefs.preferAccessibilityTracks,
            disableWhenNoLanguageMatch: prefs.disableWhenNoLanguageMatch, trackSignature: prefs.trackSignature,
            fallbackLanguages: prefs.fallbackLanguages, availableSubtitles: tracks, currentAudioLanguage: audio))
        guard case .select(let track) = result else { return nil }
        return track.trackId
    }

    private func prefs(language: String?, accessibility: Bool = false) -> PlayerViewModel.PrefsSnapshot {
        .init(preferredLanguage: language, additionalPreferredLanguages: [], mode: .always, showForced: false,
              forcedOnly: false, preferAccessibilityTracks: accessibility,
              disableWhenNoLanguageMatch: language != nil, trackSignature: nil)
    }

    // MARK: - Flags

    func testALoadedFileKeepsItsFlags() throws {
        let engine = VividEngine()
        defer { engine.stop() }
        let plain = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: try subtitleFile(), name: "English", language: "eng"))
        let sdh = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(
            url: try subtitleFile(), name: "English", language: "eng", isHearingImpaired: true, isDefault: true))
        XCTAssertFalse(plain.isHearingImpaired)
        XCTAssertFalse(plain.isDefault)
        XCTAssertTrue(sdh.isHearingImpaired)
        XCTAssertTrue(sdh.isDefault)
        XCTAssertFalse(sdh.isForced)
        XCTAssertEqual(engine.subtitleTracks.map(\.isHearingImpaired), [false, true])
        XCTAssertEqual(engine.subtitleTracks.map(\.isDefault), [false, true])
    }

    /// Silo's rows before a file is fetched, and every server's after.
    func testTheChoiceIsTheSameBeforeAndAfterTheFilesLoad() throws {
        let files = try englishPair()
        let mounted = try mountedRows(files)
        for rows in [PlayerViewModel.siloSidecarRows(files), mounted] {
            for tracks in [rows, rows.reversed()] {
                XCTAssertEqual(pick(tracks, prefs(language: "en", accessibility: true)), sidecarID(1), "SDH asked for")
                XCTAssertEqual(pick(tracks, prefs(language: "en")), sidecarID(0), "the plain file otherwise")
                XCTAssertEqual(pick(tracks, prefs(language: nil)), sidecarID(1), "Always with no language: the default")
            }
        }
    }

    /// Remember for this series, and a pick carried to the next episode.
    func testAnSDHFileIsRememberedAsSDH() throws {
        let files = try englishPair()
        let mounted = try mountedRows(files)
        let sdh = PlayerViewModel.viewingSubtitlePrefs(for: mounted.first { $0.trackId == sidecarID(1) })
        XCTAssertTrue(sdh.preferAccessibilityTracks)
        XCTAssertEqual(sdh.trackSignature?.hearingImpaired, true)
        let plain = PlayerViewModel.viewingSubtitlePrefs(for: mounted.first { $0.trackId == sidecarID(0) })
        XCTAssertFalse(plain.preferAccessibilityTracks)
        for rows in [PlayerViewModel.siloSidecarRows(files), mounted] {
            for tracks in [rows, rows.reversed()] {
                XCTAssertEqual(pick(tracks, sdh), sidecarID(1))
                XCTAssertEqual(pick(tracks, plain), sidecarID(0))
            }
        }
    }

    /// A choice saved by an earlier version, which lost the flag, still finds
    /// the file by its name.
    func testAnOlderSavedChoiceStillFindsItsNamedSDHFile() throws {
        var files = try englishPair()
        files[sidecarID(1)]?.name = "English SDH"
        let mounted = try mountedRows(files)
        let saved = PlayerViewModel.PrefsSnapshot(
            preferredLanguage: "eng", additionalPreferredLanguages: [], mode: .always, showForced: false,
            forcedOnly: false, preferAccessibilityTracks: false, disableWhenNoLanguageMatch: true,
            trackSignature: SubtitleTrackSignature(source: "external", language: "eng", codec: "", label: "English SDH"))
        for tracks in [mounted, mounted.reversed()] { XCTAssertEqual(pick(tracks, saved), sidecarID(1)) }
    }

    func testAnOpenSubtitlesFileKeepsItsSDHFlag() throws {
        let model = makeModel()
        let url = try subtitleFile()
        let id = PlayerViewModel.openSubtitleTrackIDBase + 7
        _ = model.openSubtitleFiles.register(.init(id: id, url: url, name: "Film", language: "en",
                                                   hearingImpaired: true, offsetMs: 0))
        model.vividPlaybackController.addExternalSubtitleTrack(
            ExternalSubtitleTrack(url: url, name: "OpenSubtitles · Film", language: "en",
                                  isHearingImpaired: true, formatHint: "srt"), appTrackID: id)
        model.adoptVividInventory()
        XCTAssertEqual(model.subtitleTracks.map(\.trackId), [id])
        XCTAssertEqual(model.subtitleTracks.first?.isHearingImpaired, true)
        XCTAssertEqual(model.subtitleTracks.first?.isDefault, false)
    }

    // MARK: - The detail page and the player

    private func version(_ subtitles: String) throws -> FileVersion {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(FileVersion.self, from: Data(#"{"file_id":1,"subtitle_tracks":[\#(subtitles)]}"#.utf8))
    }

    /// Signs & Songs and a full track, as Silo, Jellyfin and Emby title them.
    /// The engine reads the file's own titles.
    func testThePreviewNamesTheDialogueTrackThePlayerPicks() throws {
        func engineRow(_ index: Int64, _ title: String) -> PlayerTrack {
            LucidSubtitleInventory.playerTrack(VividMPVPlayer.trackInfo(
                ["type": "sub", "id": index, "ff-index": index, "title": title, "codec": "ass", "lang": "eng"]))
        }
        for (signs, full) in [("Signs & Songs", "Full Subtitles"),
                              ("Signs & Songs - English - ASS", "Full Subtitles - English - ASS"),
                              ("English (ASS)", "English (ASS)")] {
            for signsIndex in [2, 3] {
                let fullIndex = 5 - signsIndex
                let rows = [(signsIndex, signs, "Signs & Songs"), (fullIndex, full, "Full Subtitles")].sorted { $0.0 < $1.0 }
                let file = try version(rows.map {
                    #"{"index":\#($0.0),"codec":"ass","language":"eng","title":"\#($0.1)","embedded_title":"\#($0.2)"}"#
                }.joined(separator: ","))
                let preview = DetailPlaybackFormatting.automaticSubtitle(version: file, context: .init(
                    preferredLanguage: "en", mode: "auto", signature: nil, audioLanguage: "jpn"))
                XCTAssertEqual(preview?.track.index, fullIndex, signs)
                XCTAssertEqual(pick(rows.map { engineRow(Int64($0.0), $0.2) }, prefs(language: "en")), Int64(fullIndex), signs)
                let intent = PlaybackSessionBridge.initialProtocolV3SubtitleIntent(
                    version: file, explicitFFmpegIndex: nil, explicitCombinedIndex: nil, preferredLanguage: "en",
                    mode: .auto, showForced: false, trackSignature: nil, currentAudioLanguage: "jpn")
                XCTAssertEqual(intent.ffmpegStreamIndex, fullIndex, "Silo's start plan, \(signs)")
            }
        }
    }

    /// The display title still decides forced and still matches a remembered
    /// pick; the file's own title doesn't replace it.
    func testThePreviewMatchesByTheDisplayTitle() throws {
        let forced = try version(#"{"index":2,"codec":"ass","language":"eng","title":"English Forced","embedded_title":"Signs & Songs"}"#)
        XCTAssertNil(DetailPlaybackFormatting.automaticSubtitle(version: forced, context: .init(
            preferredLanguage: "en", mode: "always", signature: nil, audioLanguage: "jpn", showForced: false)))
        let file = try version("""
            {"index":2,"codec":"ass","language":"eng","title":"Full - English - ASS","embedded_title":"Full"},
            {"index":3,"codec":"ass","language":"eng","title":"Signs & Songs - English - ASS","embedded_title":"Signs & Songs"}
            """)
        let remembered = SubtitleTrackSignature(source: "embedded", language: "eng", codec: "ass",
                                                label: "Signs & Songs - English - ASS")
        let preview = DetailPlaybackFormatting.automaticSubtitle(version: file, context: .init(
            preferredLanguage: "eng", mode: "always", signature: remembered, audioLanguage: "jpn"))
        XCTAssertEqual(preview?.track.index, 3)
    }

    func testThePreviewKeepsALoneSignsTrack() throws {
        let file = try version(#"{"index":2,"codec":"ass","language":"eng","title":"English (ASS)","embedded_title":"Signs"}"#)
        let preview = DetailPlaybackFormatting.automaticSubtitle(version: file, context: .init(
            preferredLanguage: "en", mode: "auto", signature: nil, audioLanguage: "jpn"))
        XCTAssertEqual(preview?.track.index, 2)
        XCTAssertEqual(preview?.track.title, "English (ASS)", "the page still shows the server's title")
    }
}
