// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Forced tracks named in another language, regions written another way, and
/// the subtitle an Emby or Jellyfin quality change asks for.
@MainActor
final class SubtitleChoiceLeftoverTests: XCTestCase {
    private func track(_ id: Int64, _ title: String?, lang: String?, forced: Bool = false,
                       external: Bool = false, ffIndex: Int? = nil) -> PlayerTrack {
        PlayerTrack(trackId: id, kind: .sub, title: title, lang: lang, codec: "subrip", audioChannelCount: nil,
                    bitrate: nil, isDefault: false, isForced: forced, isHearingImpaired: false,
                    isExternal: external, isSelected: false, ffIndex: ffIndex, srcId: nil)
    }

    private func pick(_ tracks: [PlayerTrack], language: String, more: [String] = [], mode: SubtitleMode = .always,
                      showForced: Bool = false, signature: SubtitleTrackSignature? = nil, audio: String = "eng") -> Int64? {
        let result = SubtitleAutoResolver.resolve(.init(
            preferredLanguage: language, additionalPreferredLanguages: more, mode: mode, showForced: showForced,
            disableWhenNoLanguageMatch: true, trackSignature: signature, availableSubtitles: tracks,
            currentAudioLanguage: audio))
        guard case .select(let track) = result else { return nil }
        return track.trackId
    }

    // MARK: - Forced in other languages

    func testForcedIsReadInTheTracksLanguage() {
        for (title, language) in [
            ("Français (Forcés)", "fre"), ("FRANÇAIS (FORCÉS)", "fra"), ("Français forcés", "fr"), ("French Forcés", "fre"),
            ("Sous-titres forcés", "fre"), ("VFF Forcés", "fre"), ("Forcés - French - Default - SUBRIP", "fre"),
            ("Franc\u{327}ais (Force\u{301}s)", "fre"), ("Español (Forzados)", "spa"), ("Subtítulos forzados", "spa"),
            ("Castellano [Forzado]", "spa"), ("Português (Forçado)", "por"), ("Legendas forçadas", "pt-BR"),
            ("Italiano (Forzati)", "ita"), ("Deutsch (Erzwungen)", "ger"), ("Erzwungene Untertitel", "deu"),
            ("Nederlands (Geforceerd)", "dut"), ("Polski (Wymuszone)", "pol"), ("Türkçe (Zorunlu)", "tur"),
            ("Русские (Форсированные)", "rus"), ("Форсовані", "ukr"), ("中文（强制）", "chi"), ("強制字幕", "jpn"),
            ("한국어 (강제)", "kor"),
        ] {
            XCTAssertTrue(SubtitleAutoResolver.titleIndicatesForced(title, language: language), title)
        }
        // In brackets the word stands alone, so the language needn't be known.
        XCTAssertTrue(SubtitleAutoResolver.titleIndicatesForced("Français (Forcés)"))
    }

    func testAnOrdinaryTitleHoldingTheWordIsNotForced() {
        for (title, language) in [
            ("Le Mariage forcé", "fre"), ("Marche forcée", "fre"), ("Trabajos forzados", "spa"),
            ("Trabalhos Forçados", "por"), ("Lavori forzati", "ita"), ("Zorunlu Hizmet", "tur"),
            ("Forces spéciales", "fre"), ("Forces", "fre"), ("Trabajos.Forzados.2019.es.srt", "spa"), ("Forzado.es.srt", "spa"),
            ("OpenSubtitles · Trabajos Forzados", "spa"),
            ("Français (non forcés)", "fre"), ("Français (sans les forcés)", "fre"), ("Non (forcés)", "fre"),
            ("Complets + Forcés", "fre"), ("Français complet (Forcés inclus)", "fre"), ("Completo (forzados)", "spa"),
            ("Français", "fre"), ("", "fre"), (nil, "fre"),
        ] as [(String?, String)] {
            XCTAssertFalse(SubtitleAutoResolver.titleIndicatesForced(title, language: language), title ?? "nil")
        }
    }

    func testAForcedTrackNamedInFrenchBehavesLikeAnEnglishOne() {
        let forced = track(1, "Français (Forcés)", lang: "fre"), full = track(2, "Français", lang: "fre")
        for tracks in [[forced, full], [full, forced]] {
            XCTAssertEqual(pick(tracks, language: "fr", showForced: true), 2, "Always plays the dialogue")
            XCTAssertEqual(pick(tracks, language: "fr", mode: .auto, showForced: true, audio: "fre"), 1)
            XCTAssertNil(pick(tracks, language: "fr", mode: .auto, audio: "fre"))
        }
        XCTAssertNil(pick([forced], language: "fr"), "Show Forced Subtitles is off")
    }

    /// A choice remembered before the word was read says "not forced". It
    /// still finds its track, with Show Forced Subtitles off.
    func testAnEarlierRememberedForcedChoiceIsKept() {
        let forced = track(1, "Français (Forcés)", lang: "fre"), full = track(2, "Français", lang: "fre")
        let saved = SubtitleTrackSignature(source: "embedded", language: "fre", codec: "subrip",
                                           label: "Français (Forcés)", forced: false, signsOnly: false)
        XCTAssertEqual(pick([forced], language: "fre", signature: saved), 1)
        XCTAssertEqual(pick([full, forced], language: "fre", signature: saved), 1)
        let dialogue = SubtitleTrackSignature(source: "embedded", language: "fre", codec: "subrip", label: "Français")
        XCTAssertEqual(pick([forced, full], language: "fre", signature: dialogue), 2)
    }

    func testTheDetailPageSaysForcedOnce() {
        func label(_ title: String, _ language: String?) -> String {
            DetailPlaybackFormatting.subtitleShortLabel(SubtitleTrack(
                index: 2, codec: "subrip", language: language, title: title, embeddedTitle: nil, forced: false,
                hearingImpaired: false, isDefault: false, external: false, externalPath: nil), ordinal: 0)
        }
        XCTAssertEqual(label("Français (Forcés)", nil), "Français (Forcés)")
        XCTAssertEqual(label("Français (Forcés)", "fre"), label("French Forced", "fre"))
    }

    // MARK: - Regions

    /// `por-BR` is `pt-BR` written another way, so it keeps its region as
    /// `pt-BR` does (`testLanguageOrderAndRegionStillComeFirst`).
    func testARegionCountsHoweverTheLanguageIsWritten() {
        for brazil in ["pt-BR", "por-BR", "por_br"] {
            for portugal in ["pt-PT", "por-PT"] {
                let signs = track(1, "Signs & Songs", lang: brazil), other = track(2, "Dialogue", lang: portugal)
                let full = track(3, "Dialogue", lang: brazil)
                XCTAssertEqual(pick([signs, other], language: "pt-BR"), 1, brazil)
                XCTAssertEqual(pick([other, signs], language: "pt-BR"), 1, brazil)
                XCTAssertEqual(pick([signs, other, full], language: "pt-BR"), 3, brazil)
                XCTAssertEqual(pick([other, full], language: "pt-BR"), 3, brazil)
                // With no region asked for, the dialogue wins from any.
                XCTAssertEqual(pick([signs, other], language: "pt"), 2, brazil)
            }
        }
    }

    /// Unchanged: between `eng` and `en`, the tag written as the setting is wins.
    func testLanguagesWithoutARegionKeepTheirOrder() {
        XCTAssertEqual(pick([track(1, nil, lang: "eng"), track(2, nil, lang: "en")], language: "en"), 2)
        XCTAssertEqual(pick([track(1, nil, lang: "eng"), track(2, nil, lang: "es")], language: "en", more: ["es"]), 2)
    }

    // MARK: - Emby and Jellyfin: the subtitle a quality change asks for

    private let serverFile = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 6)

    /// A player whose last quality change carried server subtitle file 6.
    private func playerStartedWithServerFile() throws -> PlayerViewModel {
        let model = try PlayerPolishFixture.make(in: self).model
        model.lastLoadRequest = .init(
            contentId: PlayerPolishFixture.contentId, preferredFileId: 42, preferredAudioTrackIndex: nil,
            preferredSubtitleTrackIndex: 6, preferredSidecarSubtitleTrackId: serverFile, startFromBeginning: false)
        model.subtitleTracks = [track(3, "English", lang: "eng", ffIndex: 3),
                                track(serverFile, "English", lang: "eng", external: true),
                                track(9_000_000_000, "OpenSubtitles", lang: "eng", external: true)]
        model.hasExplicitSubtitleChoice = true
        return model
    }

    private func qualityChange(in model: PlayerViewModel) throws -> PlayerViewModel.LoadRequest {
        var asked: PlayerViewModel.LoadRequest?
        model.debugFreshLoadInterceptor = { request, _ in
            asked = request
            return true
        }
        model.switchQuality(PlaybackFallbackMode.fullHD.rawValue)
        model.debugFreshLoadInterceptor = nil
        return try XCTUnwrap(asked)
    }

    func testAnEmbeddedPickIsNotReplacedByTheEarlierServerFile() throws {
        let model = try playerStartedWithServerFile()
        model.selectedSubtitleId = 3
        let request = try qualityChange(in: model)
        XCTAssertEqual(request.preferredSubtitleTrackIndex, 3)
        XCTAssertNil(request.preferredSidecarSubtitleTrackId, "it would be put back over the embedded track")
    }

    func testAnOpenSubtitlesPickIsNotReplacedByTheEarlierServerFile() throws {
        let model = try playerStartedWithServerFile()
        model.selectedSubtitleId = 9_000_000_000
        let request = try qualityChange(in: model)
        XCTAssertEqual(request.preferredSubtitleTrackIndex, -1)
        XCTAssertNil(request.preferredSidecarSubtitleTrackId)
    }

    func testTheServerFileStillComesBackWhileItIsTheChoice() throws {
        let model = try playerStartedWithServerFile()
        model.selectedSubtitleId = serverFile
        XCTAssertEqual(try qualityChange(in: model).preferredSidecarSubtitleTrackId, serverFile)

        // Still opening: the stream's own default is on, the file is waiting.
        let opening = try playerStartedWithServerFile()
        opening.selectedSubtitleId = 3
        opening.pendingSidecarSubtitleTrackId = serverFile
        XCTAssertEqual(opening.resolvedSidecarSubtitleTrackIdForResume(), serverFile)

        // Auto's pick, before anything is listed: only the request has it.
        let unlisted = try playerStartedWithServerFile()
        unlisted.subtitleTracks = []
        unlisted.hasExplicitSubtitleChoice = false
        XCTAssertEqual(unlisted.resolvedSidecarSubtitleTrackIdForResume(), serverFile)
    }
}
