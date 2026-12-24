import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Automatic audio starts with the main soundtrack: a labelled audio
/// description or commentary starts by itself only when its language has
/// nothing else, and a viewer's own pick always wins.
@MainActor
final class MainSoundtrackFirstTests: XCTestCase {
    private typealias Rule = VividInitialAudioPreference

    private func audio(_ language: String?, _ codec: String, _ title: String? = nil, embedded: String? = nil,
                       channels: Int? = 6, isDefault: Bool = false) -> AudioTrack {
        AudioTrack(index: nil, codec: codec, channels: channels, channelLayout: nil, bitrate: nil, sampleRate: nil,
                   language: language, title: title, embeddedTitle: embedded, isDefault: isDefault)
    }

    private func version(_ tracks: [AudioTrack]) -> FileVersion {
        FileVersion(fileId: 42, fileName: nil, resolution: nil, codecVideo: "hevc", codecAudio: nil, hdr: false,
                    container: "mkv", fileSize: nil, duration: nil, bitrate: nil, videoTracks: nil,
                    audioTracks: tracks, subtitleTracks: nil, chapters: nil)
    }

    private func start(_ tracks: [AudioTrack], _ language: String = "en", manual: Int? = nil) -> Int? {
        Rule.selectedOrdinal(manual: manual, tracks: tracks, preferredLanguage: language)
    }

    // MARK: - The rule

    func testADescriptionOrCommentaryNeverReplacesTheMainSoundtrack() {
        for title in ["Audio Description", "English Descriptive", "English AD", "Director's Commentary"] {
            let compatibleSecond = [audio("eng", "dts", isDefault: true), audio("eng", "ac3", title, channels: 2)]
            let listedFirst = [audio("eng", "ac3", title), audio("eng", "ac3")]
            let markedDefault = [audio("eng", "aac", title, isDefault: true), audio("eng", "ac3")]
            let onlyMainIsDTS = [audio("eng", "ac3", title, isDefault: true), audio("eng", "dts")]
            for language in ["en", "", PlaybackPrefSentinel.originalLanguage] {
                XCTAssertEqual(start(compatibleSecond, language), 0, "\(title), \(language)")
                XCTAssertEqual(start(listedFirst, language), 1, "\(title), \(language)")
                XCTAssertEqual(start(markedDefault, language), 1, "\(title), \(language)")
                XCTAssertEqual(start(onlyMainIsDTS, language), 1, "\(title), \(language)")
            }
        }
        // The label can be in the file's own title alone.
        XCTAssertEqual(start([audio("eng", "ac3", "English", embedded: "Audio Description"), audio("eng", "dts")]), 1)
    }

    func testTheOnlyTrackInTheLanguageStartsWhateverItIs() {
        let described = [audio("jpn", "ac3", isDefault: true), audio("eng", "ac3", "Audio Description")]
        XCTAssertEqual(start(described), 1, "The chosen language is kept")
        XCTAssertEqual(start(described, "de"), 1, "So is the English fallback")
        XCTAssertEqual(start([audio("eng", "ac3", "Audio Description", isDefault: true), audio("jpn", "ac3")], ""), 0,
                       "The file's default sets the language")
        XCTAssertEqual(start([audio("eng", "ac3", "Commentary")]), 0)
        // A commentary isn't a substitute for a description, or for another commentary.
        XCTAssertEqual(start([audio("eng", "dts", "Audio Description", isDefault: true), audio("eng", "ac3", "Commentary")]), 0)
        XCTAssertEqual(start([audio("eng", "dts", "Cast Commentary"), audio("eng", "ac3", "Crew Commentary")]), 0)
        // With no language to go by, the first normal track starts.
        for language in ["", PlaybackPrefSentinel.originalLanguage] {
            XCTAssertEqual(start([audio("eng", "ac3", "Commentary"), audio("jpn", "ac3")], language), 1, language)
        }
    }

    func testCompatibleAudioStillReplacesACodecThatMayNotPlay() {
        XCTAssertEqual(start([audio("eng", "truehd", channels: 8, isDefault: true), audio("eng", "eac3")]), 1)
        // An untitled stereo track is no sign of a commentary.
        XCTAssertEqual(start([audio("eng", "dts", isDefault: true), audio("eng", "aac", channels: 2)]), 1)
        XCTAssertEqual(start([audio("eng", "dts", channels: nil, isDefault: true), audio("eng", "aac", channels: nil)]), 1)
        XCTAssertEqual(start([audio("eng", "truehd", isDefault: true), audio("eng", "aac", "Audio Description", channels: 2),
                              audio("eng", "eac3")]), 2)
    }

    func testLabelsAreReadConservatively() {
        let descriptions = ["AD", "English (AD)", "AD 5.1", "English AD", "AD English 2.0", "Deutsch AD", "GER AD", "Anglais AD",
                            "British English AD", "AD - English - AAC", "AC3-AD", "AAC-LC AD", "E-AC-3 AD", "English_AD", "DVS Stereo", "Audio-Description",
                            "For the Visually Impaired", "Audiodeskription", "Hörfilmfassung", "Audiodescripción",
                            "Français (audiodescription)", "日本語音声ガイド", "口述影像"]
        for title in descriptions { XCTAssertEqual(AudioTrackPurpose(titles: [title]), .description, title) }
        for title in ["Commentary", "Audio Commentary 2", "DIRECTOR'S COMMENTARY", "Cast_Commentary",
                      "Audiokommentar des Regisseurs", "Kommentar", "Deutsch (Kommentar)", "Commentaire audio",
                      "Commentaires du réalisateur", "Comentarios del director", "Audiocomentario",
                      "オーディオコメンタリー", "导演评论音轨"] {
            XCTAssertEqual(AudioTrackPurpose(titles: [nil, title]), .commentary, title)
        }
        let main = ["", "English", "Stereo", "AAC", "English (AD Vision Dub)", "AD-Vision", "Pompeii 79 AD", "ad", "ADR Mix",
                    "Loaded", "No Commentary", "Without Audio Description", "Ohne Audiodeskription", "音声ガイドなし",
                    "Main Audio", "Original", "Kids", "No AD", "No_AD", "without AD", "Ohne_Kommentar", "Babylon AD", "Babylon A.D.", "NO AD 5.1",
                    "Ohne Kommentar", "Sans commentaire audio", "Sin comentarios", "コメンタリーなし", "无导演评论",
                    "Kommentar zur Lage der Nation"]
        for title in main { XCTAssertEqual(AudioTrackPurpose(titles: [title]), .main, title) }
        XCTAssertEqual(AudioTrackPurpose(titles: []), .main)
    }

    // MARK: - The viewer's pick

    func testAPickByHandWins() {
        let tracks = [audio("eng", "dts", isDefault: true), audio("eng", "ac3", "Audio Description"),
                      audio("eng", "ac3", "Commentary")]
        for pick in tracks.indices { XCTAssertEqual(start(tracks, manual: pick), pick) }
    }

    /// The next episode and a series' saved choice start the same kind of
    /// track, wherever it is in that file, and otherwise the main one.
    func testAPickedDescriptionCarriesToTheNextEpisodeAndTheSeries() throws {
        let first = [audio("eng", "dts", isDefault: true), audio("eng", "ac3", "Audio Description"), audio("eng", "ac3", "Commentary")]
        let next = version([audio("eng", "ac3", "Commentary"), audio("eng", "ac3", "English AD"), audio("eng", "eac3", isDefault: true)])
        let plain = version([audio("jpn", "ac3", isDefault: true), audio("eng", "eac3")])
        func starts(_ carried: String?, _ file: FileVersion, asSeriesChoice: Bool) -> Int? {
            var request = PlaybackSessionBridge.StartRequest(contentId: "next", startFromBeginning: false)
            if asSeriesChoice {
                request.seriesAudio = ["show": carried].compactMapValues { $0 }
            } else {
                request.viewingAudioLanguage = carried
                request.viewingAudioSource = "show"
            }
            return PlaybackSessionBridge.startingAudioOrdinal(
                for: request, version: file, seriesId: "show", settingsLanguage: "de", indexesApply: true
            )
        }
        for (ordinal, expected) in [(0, 2), (1, 1), (2, 0)] {
            // A detail page pick, read from the catalogue, and one in the player.
            let picked = PlayerViewModel.viewingAudioLanguage(stream: nil, catalog: first, ordinal: ordinal)
            XCTAssertEqual(PlayerViewModel.viewingAudioLanguage(stream: "eng", catalog: [], ordinal: nil,
                                                                streamTitle: first[ordinal].title), picked)
            for saved in [false, true] {
                XCTAssertEqual(starts(picked, next, asSeriesChoice: saved), expected, "\(picked ?? "")")
                XCTAssertEqual(starts(picked, plain, asSeriesChoice: saved), 1, "\(picked ?? "")")
            }
            // The engine and older versions of Vivid still read a language.
            XCTAssertEqual(Rule.languages(selectedOrdinal: nil, tracks: [], fallbackLanguage: try XCTUnwrap(picked)), ["eng"])
            XCTAssertTrue(SubtitleAutoResolver.languagesMatch(try XCTUnwrap(picked), "en"))
        }
        XCTAssertEqual(PlayerViewModel.viewingAudioLanguage(stream: nil, catalog: first, ordinal: 0), "eng")
    }

    /// However the player gets to another title, only the language goes
    /// with the viewer. The same film in another version keeps the kind.
    func testAPickedCommentaryStaysWithItsSeriesOrFilm() {
        let film = version([audio("jpn", "ac3", isDefault: true), audio("eng", "ac3", "Commentary"), audio("eng", "ac3")])
        func starts(from source: String?, contentId: String, seriesId: String?) -> Int? {
            var request = PlaybackSessionBridge.StartRequest(contentId: contentId, startFromBeginning: false)
            request.viewingAudioLanguage = Rule.carriedLanguage("eng", purpose: .commentary)
            request.viewingAudioSource = source
            return PlaybackSessionBridge.startingAudioOrdinal(
                for: request, version: film, seriesId: seriesId, settingsLanguage: "ja", indexesApply: true
            )
        }
        XCTAssertEqual(starts(from: "show", contentId: "episode-2", seriesId: "show"), 1)
        XCTAssertEqual(starts(from: "film", contentId: "film", seriesId: nil), 1)
        XCTAssertEqual(starts(from: "show", contentId: "film", seriesId: nil), 2)
        XCTAssertEqual(starts(from: "show", contentId: "other-1", seriesId: "other"), 2)
        XCTAssertEqual(starts(from: "film", contentId: "other-1", seriesId: "other"), 2)
        XCTAssertEqual(starts(from: nil, contentId: "film", seriesId: nil), 2)
    }

    // MARK: - Pages that say what will play

    func testDetailPagesNameTheTrackThatStarts() {
        let file = version([audio("eng", "aac", "Audio Description", channels: 2, isDefault: true), audio("eng", "eac3")])
        XCTAssertEqual(DetailPlaybackFormatting.resolvedAudioOrdinal(version: file, selectedAudioTrackIndex: nil,
                                                                     preferredLanguage: "en"), 1)
        XCTAssertEqual(DetailPlaybackFormatting.audioOptions(version: file, selectedAudioTrackIndex: nil, preferredLanguage: "en")
                        .map(\.isSelected), [false, true])
    }

    // MARK: - In the player

    private func row(_ ordinal: Int, _ language: String?, _ title: String?) -> PlayerTrack {
        PlayerTrack(trackId: Int64(ordinal + 1), kind: .audio, title: title, lang: language, codec: "aac",
                    audioChannelCount: 2, bitrate: nil, isDefault: false, isForced: false, isHearingImpaired: false,
                    isExternal: false, isSelected: false, ffIndex: ordinal + 1, srcId: ordinal)
    }

    /// A group's title from another series takes the picked language, not
    /// the picked commentary.
    func testJoiningAnotherTitleThroughPrismLeavesTheCommentaryBehind() throws {
        let file = version([audio("eng", "ac3", isDefault: true), audio("eng", "ac3", "Commentary")])
        let model = try PlayerPolishFixture.make(in: self, version: file).model
        model.audioTracks = [row(0, "eng", nil), row(1, "eng", "Commentary")]
        model.selectedAudioId = 1
        model.selectAudio(model.audioTracks[1])
        var asked: PlayerViewModel.LoadRequest?
        model.debugFreshLoadInterceptor = { request, _ in
            asked = request
            return true
        }
        model.prismLoad(contentId: "group-title", fileId: nil, position: 0)
        model.debugFreshLoadInterceptor = nil
        let sent = model.sessionStartRequest(for: try XCTUnwrap(asked), resumePosition: nil, allowNearEndResume: true)
        func starts(inSeries series: String?) -> Int? {
            PlaybackSessionBridge.startingAudioOrdinal(for: sent, version: file, seriesId: series, settingsLanguage: "en",
                                                       indexesApply: true)
        }
        XCTAssertEqual(starts(inSeries: nil), 0)
        XCTAssertEqual(starts(inSeries: "another-series"), 0)
        XCTAssertEqual(starts(inSeries: "fixture-series"), 1, "The next episode still starts the commentary")
    }

    /// A transcode's one track often has no title, so what it is comes from
    /// the track the load asked for.
    func testATranscodesOnlyTrackIsRememberedAsWhatItIs() throws {
        let file = version([audio("eng", "dts", isDefault: true), audio("eng", "ac3", "Audio Description")])
        let model = try PlayerPolishFixture.make(in: self, version: file).model
        model.audioTracks = [row(0, "eng", nil)]
        model.selectedAudioId = 1
        model.loadAudioOrdinal = 1
        XCTAssertEqual(model.viewingAudioLanguage(for: model.audioTracks[0]), Rule.carriedLanguage("eng", purpose: .description))
        model.loadAudioOrdinal = 0
        XCTAssertEqual(model.viewingAudioLanguage(for: model.audioTracks[0]), "eng")
        model.loadAudioOrdinal = nil
        XCTAssertEqual(model.viewingAudioLanguage(for: model.audioTracks[0]), "eng")
    }

    #if os(iOS)
    /// The label can be in the file's own title alone. Saved details from
    /// before Vivid kept it still open.
    func testADownloadKeepsTheFilesOwnTrackTitles() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func entry(_ json: String) throws -> OfflineManifest.AudioEntry {
            try decoder.decode(OfflineManifest.AudioEntry.self, from: Data(json.utf8))
        }
        let own = try entry(#"{"codec":"aac","language":"eng","title":"English","embedded_title":"Audio Description","default":true}"#)
        XCTAssertEqual(own.embeddedTitle, "Audio Description")
        XCTAssertEqual(try JSONDecoder().decode(OfflineManifest.AudioEntry.self, from: JSONEncoder().encode(own)), own)
        XCTAssertNil(try entry(#"{"codec":"aac","language":"eng","title":"English","default":true}"#).embeddedTitle)
    }

    func testADownloadStartsWithTheMainSoundtrack() throws {
        let fields: [String: Any] = [
            "download_id": "d1", "content_id": "c1", "type": "movie", "title": "Test", "quality": "original",
            "media_file_id": 42, "selected_audio_track_index": 0,
            "audio_tracks": [["codec": "aac", "language": "eng", "title": "English - AAC", "embedded_title": "Audio Description", "default": true],
                             ["codec": "dts", "language": "eng"]],
        ]
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let manifest = try decoder.decode(OfflineManifest.self, from: JSONSerialization.data(withJSONObject: fields))
        let record = DownloadRecord(id: "d1", contentId: "c1", episodeId: nil, mediaFileId: 42, format: "original",
                                    serverStatus: "ready", localStatus: .completed, fileSize: 100, bytesDownloaded: 100,
                                    mediaFilename: "media.mkv", registeredAt: .distantPast)
        func ordinal(manual: Int? = nil, viewing: String? = nil) -> Int? {
            OfflinePlaybackBuilder.loadPreparedPlayback(
                record: record, manifest: manifest, mediaURL: URL(fileURLWithPath: "/tmp/media.mkv"), sidecars: [],
                resumePosition: nil, preferredAudioTrackIndex: manual, viewingAudioLanguage: viewing, audioLanguage: "en"
            ).prepared.session.audioTrackIndex
        }
        XCTAssertEqual(ordinal(), 1)
        XCTAssertEqual(ordinal(manual: 0), 0)
        XCTAssertEqual(ordinal(viewing: Rule.carriedLanguage("eng", purpose: .description)), 0)
    }

    /// A smaller download carries one track for good, so the server's own
    /// default isn't kept when it's a description or a commentary.
    func testASmallerDownloadCarriesTheMainSoundtrack() throws {
        func stream(_ index: Int, _ language: String?, _ title: String? = nil, isDefault: Bool = false) -> [String: Any] {
            var stream: [String: Any] = ["Type": "Audio", "Index": index, "Codec": "aac", "IsDefault": isDefault]
            stream["Language"] = language
            stream["Title"] = title
            return stream
        }
        func requested(_ streams: [[String: Any]], serverDefault: Int, settings: String, series: String? = nil) throws -> Int? {
            let source: [String: Any] = ["Id": "s", "RunTimeTicks": 18_000_000_000, "MediaStreams": streams,
                                         "DefaultAudioStreamIndex": serverDefault]
            let item: [String: Any] = ["Id": "one", "Name": "one", "Type": "Episode", "SeriesId": "show", "MediaSources": [source]]
            let connection = EmbyConnection(serverURL: "https://media.example.test", token: nil, userID: "user-1", identity: nil)
            let built = try EmbyDownloads.batchEpisodes(
                [item], body: ["content_id": "show", "season_number": 1], format: .fiveMbps,
                audio: .init(settings: settings, series: ["show": series].compactMapValues { $0 }),
                adapter: EmbyAdapter(connection: connection)
            )
            return try XCTUnwrap(built.first).entry["audioStreamIndex"] as? Int
        }
        let described = [stream(1, "eng", "Audio Description", isDefault: true), stream(4, "eng")]
        for settings in ["en", "", "de", PlaybackPrefSentinel.originalLanguage] {
            XCTAssertEqual(try requested(described, serverDefault: 1, settings: settings), 4, settings)
        }
        XCTAssertEqual(try requested(described, serverDefault: 4, settings: "en",
                                     series: Rule.carriedLanguage("eng", purpose: .description)), 1)
        let onlyDescribed = [stream(1, "eng", "Audio Description", isDefault: true), stream(4, "jpn")]
        for settings in ["en", ""] {
            XCTAssertEqual(try requested(onlyDescribed, serverDefault: 1, settings: settings), 1, settings)
        }
        // No track is in the chosen language: the kept one's normal track, and
        // the file's default among several. Untagged tracks are one language.
        XCTAssertEqual(try requested([stream(1, nil, "Audio Description", isDefault: true), stream(4, nil)],
                                     serverDefault: 1, settings: "de"), 4)
        XCTAssertEqual(try requested([stream(1, "fre"), stream(4, "fre", "Audio Description"), stream(6, "fre", isDefault: true)],
                                     serverDefault: 4, settings: "de"), 6)
    }
    #endif
}
