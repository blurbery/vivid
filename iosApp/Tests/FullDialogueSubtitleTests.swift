import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A subtitle named only for its signs and songs gives way to an otherwise
/// equal one with the dialogue, whichever comes first in the file. Nothing
/// else about the automatic choice moves: forced tracks, SDH, regions, title
/// matches and the file's default behave as they did.
final class FullDialogueSubtitleTests: XCTestCase {
    private func track(_ id: Int64, _ title: String?, lang: String? = "eng", forced: Bool = false, sdh: Bool = false,
                       isDefault: Bool = false, codec: String = "ass", external: Bool = false,
                       embeddedTitle: String? = nil) -> PlayerTrack {
        PlayerTrack(trackId: id, kind: .sub, title: title, lang: lang, codec: codec, audioChannelCount: nil,
                    bitrate: nil, isDefault: isDefault, isForced: forced, isHearingImpaired: sdh,
                    isExternal: external, isSelected: false, ffIndex: Int(id), srcId: nil, embeddedTitle: embeddedTitle)
    }

    private func pick(_ tracks: [PlayerTrack], language: String? = "en", mode: SubtitleMode = .auto,
                      showForced: Bool = true, forcedOnly: Bool = false, accessibility: Bool = false,
                      signature: SubtitleTrackSignature? = nil, more: [String] = [], fallback: [String] = [],
                      audio: String? = "jpn") -> Int64? {
        let result = SubtitleAutoResolver.resolve(.init(
            preferredLanguage: language, additionalPreferredLanguages: more, mode: mode, showForced: showForced,
            forcedOnly: forcedOnly, preferAccessibilityTracks: accessibility, disableWhenNoLanguageMatch: language != nil,
            trackSignature: signature, fallbackLanguages: fallback, availableSubtitles: tracks,
            currentAudioLanguage: audio))
        guard case .select(let track) = result else { return nil }
        return track.trackId
    }

    /// The same answer whichever order the file lists the tracks in.
    private func assertPick(_ expected: Int64?, _ tracks: [PlayerTrack], _ message: String = "",
                            file: StaticString = #filePath, line: UInt = #line,
                            _ resolve: ([PlayerTrack]) -> Int64?) {
        XCTAssertEqual(resolve(tracks), expected, message, file: file, line: line)
        XCTAssertEqual(resolve(tracks.reversed()), expected, message + " (reversed)", file: file, line: line)
    }

    // MARK: - Automatic choice

    /// The reported case: Japanese audio, an English viewer.
    func testTheDialogueTrackIsChosenOverSignsAndSongs() {
        for signs in ["Signs & Songs", "Signs/Songs", "English Signs", "[Group] Signs and Songs", "Songs",
                      "Signs - English - ASS", "English (Signs & Songs ASS)"] {
            for full in ["Full Subtitles", "Dialogue + Signs", "Full + Karaoke", nil] {
                assertPick(2, [track(1, signs), track(2, full)], "\(signs), \(full ?? "untitled")") { self.pick($0) }
                assertPick(2, [track(1, signs), track(2, full)], "Always") { self.pick($0, mode: .always) }
            }
        }
        // The spelling of the language doesn't make them different.
        assertPick(2, [track(1, "Signs & Songs", lang: "en"), track(2, "Dialogue")]) { self.pick($0) }
    }

    func testASignsTrackAloneIsStillChosen() {
        assertPick(1, [track(1, "Signs & Songs"), track(2, "Dialogue", lang: "fra")]) { self.pick($0) }
        XCTAssertEqual(pick([track(1, "Signs"), track(2, "Songs")]), 1, "all signs: list order, as before")
        // Not forced, so Show Forced Subtitles has no say in it.
        XCTAssertEqual(pick([track(1, "Signs & Songs")], showForced: false), 1)
        XCTAssertEqual(pick([track(1, "Signs & Songs"), track(2, "Director's Commentary")]), 1)
    }

    /// Only a signs track gives way. The file's default doesn't decide
    /// between two full tracks, so a text track isn't lost to a default
    /// bitmap that the server might have to draw in.
    func testTheFilesDefaultStillDoesNotBreakTies() {
        XCTAssertEqual(pick([track(1, "English"), track(2, "English", isDefault: true, codec: "hdmv_pgs_subtitle")]), 1)
        XCTAssertEqual(pick([track(1, "Full + Karaoke"), track(2, "Dialogue", isDefault: true)]), 1)
        XCTAssertEqual(pick([track(1, "Dialogue + Signs"), track(2, "Dialogue", isDefault: true)]), 1)
        assertPick(2, [track(1, "Signs & Songs", isDefault: true), track(2, "Dialogue")]) { self.pick($0) }
    }

    func testSDHAndForcedTracksKeepTheirPlaces() {
        // Plain before SDH, and SDH first when asked for, as before.
        assertPick(1, [track(1, "Signs & Songs"), track(2, "English", sdh: true)]) { self.pick($0) }
        assertPick(2, [track(1, "Signs & Songs"), track(2, "English", sdh: true)]) { self.pick($0, accessibility: true) }
        assertPick(3, [track(1, "Signs & Songs"), track(2, "English SDH"), track(3, "English")]) { self.pick($0) }
        // Forced tracks aren't reordered by their names.
        let forced = [track(1, "Signs & Songs", forced: true), track(2, "Forced"), track(3, "Dialogue")]
        XCTAssertEqual(pick(forced, audio: "eng"), 1)
        XCTAssertEqual(pick(forced.reversed(), audio: "eng"), 2)
        assertPick(3, forced) { self.pick($0) }
        XCTAssertEqual(pick(forced, forcedOnly: true), 1)
        XCTAssertNil(pick([track(1, "Signs & Songs"), track(2, "Dialogue")], audio: "eng"),
                     "an unflagged signs track doesn't start counting as forced")
        XCTAssertNil(pick([track(1, "Signs & Songs")], forcedOnly: true))
    }

    func testLanguageOrderAndRegionStillComeFirst() {
        assertPick(1, [track(1, "Signs & Songs", lang: "pt-BR"), track(2, "Dialogue", lang: "pt-PT")]) {
            self.pick($0, language: "pt-BR")
        }
        assertPick(3, [track(1, "Signs & Songs", lang: "pt-BR"), track(2, "Dialogue", lang: "pt-PT"),
                       track(3, "Dialogue", lang: "pt-BR")]) { self.pick($0, language: "pt-BR") }
        assertPick(1, [track(1, "Signs & Songs"), track(2, "Dialogue", lang: "spa")]) { self.pick($0, more: ["es"]) }
        assertPick(1, [track(1, "Signs & Songs"), track(2, "Dialogue", lang: "spa")]) { self.pick($0, fallback: ["es"]) }
    }

    func testAlwaysWithoutALanguage() {
        func always(_ tracks: [PlayerTrack], fallback: [String] = []) -> Int64? {
            pick(tracks, language: nil, mode: .always, fallback: fallback)
        }
        assertPick(2, [track(1, "Signs & Songs"), track(2, "Dialogue")]) { always($0) }
        assertPick(2, [track(1, "Signs & Songs"), track(2, "Dialogue")]) { always($0, fallback: ["en"]) }
        assertPick(2, [track(1, "Signs & Songs", isDefault: true), track(2, "Dialogue", isDefault: true)]) { always($0) }
        // The file's only default, and its first language, still decide.
        assertPick(1, [track(1, "Signs & Songs", isDefault: true), track(2, "Dialogue")]) { always($0) }
        XCTAssertEqual(always([track(1, "Signs & Songs"), track(2, "Dialogue", lang: "fra")]), 1)
    }

    func testInclusionWordingAndSDHSuffixes() {
        XCTAssertEqual(pick([track(1, "English (Signs & Songs included)"), track(2, "English")]), 1)
        assertPick(2, [track(1, "Signs Only (SDH)"), track(2, "Dialogue (SDH)")]) { self.pick($0) }
        assertPick(2, [track(1, "Signs Only (SDH)", sdh: true), track(2, "Dialogue (SDH)", sdh: true)]) {
            self.pick($0, accessibility: true)
        }
    }

    // MARK: - Carried picks

    private func carried(_ label: String?, language: String? = "eng", forced: Bool = false) -> SubtitleTrackSignature {
        SubtitleTrackSignature(source: "embedded", language: language, codec: "ass", label: label, forced: forced)
    }

    /// "Dialogue" in one episode, "Full Subtitles" in the next.
    func testACarriedDialoguePickDoesNotBecomeSigns() {
        for label in ["Dialogue", "English", nil] {
            assertPick(2, [track(1, "Signs & Songs"), track(2, "Full Subtitles")]) {
                self.pick($0, mode: .always, signature: self.carried(label))
            }
        }
    }

    func testACarriedSignsPickStaysSigns() {
        let tracks = [track(1, "Signs & Songs"), track(2, "Full Subtitles")]
        assertPick(1, tracks) { self.pick($0, mode: .always, signature: self.carried("Signs & Songs")) }
        // Named another way in this episode: list order, as before.
        XCTAssertEqual(pick([track(1, "Signs/Songs"), track(2, "Full Subtitles")], mode: .always,
                            signature: carried("Signs & Songs")), 1)
    }

    func testACarriedPicksTitleAndRegionStillDecide() {
        assertPick(1, [track(1, "English Signs"), track(2, "Dialogue")]) {
            self.pick($0, mode: .always, signature: self.carried("English"))
        }
        XCTAssertEqual(pick([track(1, "Signs & Songs", lang: "pt-BR"), track(2, "Dialogue", lang: "pt-PT")],
                            language: "pt-BR", mode: .always, signature: carried("Completo", language: "pt-BR")), 1)
        XCTAssertEqual(pick([track(1, "English"), track(2, "English", isDefault: true)], mode: .always,
                            signature: carried("English")), 1)
    }

    /// 1.36.0 saved every subtitle file as not hearing impaired. Its "English"
    /// file, really SDH, still finds the file of that name in either order.
    func testAChoiceSavedBy1_36FindsItsSDHFileByName() throws {
        let saved = try JSONDecoder().decode(SubtitleTrackSignature.self, from: Data(
            #"{"source":"external","language":"eng","codec":"","label":"English","forced":false,"hearingImpaired":false}"#.utf8))
        func file(_ id: Int64, _ title: String, sdh: Bool = false) -> PlayerTrack {
            track(id, title, sdh: sdh, codec: "", external: true)
        }
        for other in ["English (Signs & Songs)", "English Commentary"] {
            assertPick(1, [file(1, "English", sdh: true), file(2, other)], other) {
                self.pick($0, mode: .always, signature: saved)
            }
        }
        // Two files of the same name: the one whose flag agrees, as before.
        assertPick(2, [file(1, "English", sdh: true), file(2, "English")]) {
            self.pick($0, mode: .always, signature: saved)
        }
        // A choice saved now knows better, so its flag counts.
        let current = SubtitleTrackSignature(source: "external", language: "eng", codec: "", label: "English", signsOnly: false)
        assertPick(2, [file(1, "English", sdh: true), file(2, "English (US)")]) {
            self.pick($0, mode: .always, signature: current)
        }
        let decoded = try JSONDecoder().decode(SubtitleTrackSignature.self, from: JSONEncoder().encode(current))
        XCTAssertEqual(decoded, current)
    }

    // MARK: - The file's own title

    /// A server's display title can leave the file's title out. That one says
    /// only what the track holds: the display title still says whether it's
    /// forced, and still matches a remembered pick.
    func testTheFilesOwnTitleOnlyTellsSignsFromDialogue() {
        assertPick(2, [track(1, "English (ASS)", embeddedTitle: "Signs & Songs"), track(2, "English (ASS)")]) { self.pick($0) }
        let forced = track(1, "English Forced", embeddedTitle: "Signs & Songs")
        XCTAssertNil(pick([forced], showForced: false))
        XCTAssertEqual(pick([forced], showForced: true, audio: "eng"), 1)
        assertPick(1, [track(1, "Signs & Songs - English - ASS", embeddedTitle: "Signs & Songs"),
                       track(2, "Full - English - ASS", embeddedTitle: "Full")]) {
            self.pick($0, mode: .always, signature: self.carried("Signs & Songs - English - ASS"))
        }
        // Signs picked under a display title that hides it stay picked, in
        // either order.
        let hidden = SubtitleTrackSignature(source: "embedded", language: "eng", codec: "ass", label: "English (ASS)", signsOnly: true)
        XCTAssertEqual(pick([track(1, "English (ASS)", embeddedTitle: "Signs"), track(2, "English (ASS)")],
                            mode: .always, signature: hidden), 1)
        XCTAssertEqual(pick([track(1, "English (ASS)"), track(2, "English (ASS)", embeddedTitle: "Signs")],
                            mode: .always, signature: hidden), 2)
    }

    // MARK: - Labels

    func testOnlyClearSignsLabelsCount() {
        for title in ["Signs", "SIGNS & SONGS", "Signs/Songs", "Signs + Songs", "Signs and Songs", "Signs n Songs",
                      "Song/Sign", "Songs", "Signs Only", "Signs & Songs [Group]", "English - Signs & Songs",
                      "Signs - English - Default - ASS", "ENG Signs", "Signs & Karaoke", "Signs subtitles",
                      "Signs Only (SDH)", "Signs (CC)", "Signs & Songs (SDH)"] {
            XCTAssertTrue(SubtitleAutoResolver.titleIndicatesSignsOnly(title, language: "eng"), title)
        }
        for title in ["Dialogue + Signs", "Full + Karaoke", "Full (Signs & Songs)", "Signs, Songs & Dialogue",
                      "Subtitles & Signs", "English + Signs & Songs", "English with Signs & Songs", "Complete Signs/Songs",
                      "English (Signs & Songs included)", "Includes Signs & Songs", "English incl. Signs/Songs",
                      "Contains Signs & Songs", "No Signs", "Non-Signs", "Karaoke", "Lyrics", "Song of the Sea", "Signs.2002.1080p.BluRay",
                      "Designs", "English", "ASS", "", nil] as [String?] {
            XCTAssertFalse(SubtitleAutoResolver.titleIndicatesSignsOnly(title, language: "eng"), title ?? "nil")
        }
        XCTAssertTrue(SubtitleAutoResolver.titleIndicatesSignsOnly("French Signs", language: "fre"))
        XCTAssertFalse(SubtitleAutoResolver.titleIndicatesSignsOnly("French Signs", language: "eng"))
    }

    // MARK: - Skip-back replays

    func testAReplayShowsTheDialogue() {
        for language in ["eng", nil] {
            assertPick(2, [track(1, "Signs & Songs", lang: language), track(2, "Dialogue", lang: language)]) {
                ReplaySubtitles.track(in: $0, languages: ["en"], preferAccessibility: false)?.trackId
            }
        }
        XCTAssertEqual(ReplaySubtitles.track(in: [track(1, "Signs")], languages: ["en"], preferAccessibility: false)?.trackId, 1)
    }
}
