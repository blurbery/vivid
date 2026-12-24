import XCTest
@testable import Vivid

/// Download Options names the audio language of a smaller Emby or Jellyfin
/// download: the one its registration then asks the server for.
@MainActor
final class DownloadLanguageNameTests: XCTestCase {
    private typealias Preference = StreamedTranscodeDownload.AudioPreference

    private let prepared = String(localized: "Prepared by the server")

    private func audio(_ index: Int?, _ language: String?, title: String? = nil, isDefault: Bool = false) -> [String: Any] {
        var stream: [String: Any] = ["Type": "Audio", "Codec": "aac", "IsDefault": isDefault]
        stream["Index"] = index
        stream["Language"] = language
        stream["Title"] = title
        return stream
    }

    private func source(_ id: String, _ streams: [[String: Any]], defaultAudio: Int?) -> [String: Any] {
        var source: [String: Any] = ["Id": id, "RunTimeTicks": 18_000_000_000,
                                     "MediaStreams": [["Type": "Video", "Index": 0, "Codec": "hevc"]] + streams]
        source["DefaultAudioStreamIndex"] = defaultAudio
        return source
    }

    private func row(_ language: String?) -> String {
        guard let language else { return prepared }
        return "\(SubtitleDisplayOrder.displayLanguageName(language)) · \(prepared)"
    }

    /// The row for the page's versions, and the language in the manifest the
    /// same preference registers, on both servers.
    private func check(_ streams: [[String: Any]], defaultAudio: Int?, _ preference: Preference, shows language: String?,
                       registers: String?, _ message: String = "", line: UInt = #line) throws {
        let raw = source("source-1", streams, defaultAudio: defaultAudio)
        let data = try JSONSerialization.data(withJSONObject: raw)
        let episode: [String: Any] = ["Id": "one", "Name": "one", "Type": "Episode", "SeriesId": "series-1", "MediaSources": [raw]]
        let body: [String: Any] = ["content_id": "series-1", "season_number": 1]
        let emby = EmbyAdapter(connection: EmbyConnection(serverURL: "https://media.example.test", token: nil, userID: "user-1", identity: nil))
        let jellyfin = JellyfinAdapter(connection: JellyfinConnection(serverURL: "https://media.example.test", token: nil,
                                                                      userID: "user-1", identity: nil))
        // An account language must not hide the server's default.
        let settings = ["playback.audio_language": "en"]
        let item = try JSONDecoder().decode(ItemDetail.self, from: Data(#"{"contentId":"one","type":"episode","title":"one"}"#.utf8))
        func merged(_ watch: WatchDetail) -> [FileVersion] { ItemDetailViewModel.merging(watch, into: item).versions ?? [] }
        let results = [
            (try emby.typedVersion(JSONDecoder().decode(EmbyMediaSourceDTO.self, from: data)),
             merged(try EmbyAdapter.decode(emby.watch(episode, preferences: settings))),
             try EmbyDownloads.batchEpisodes([episode], body: body, format: .fiveMbps, audio: preference, adapter: emby).first?.entry),
            (try jellyfin.typedVersion(JSONDecoder().decode(JellyfinMediaSourceDTO.self, from: data)),
             merged(try JellyfinAdapter.decode(jellyfin.watch(episode, preferences: settings))),
             try JellyfinDownloads.batchEpisodes([episode], body: body, format: .fiveMbps, audio: preference, adapter: jellyfin).first?.entry),
        ]
        for (version, merged, entry) in results {
            // The page opens with the first, then takes the watch detail's.
            for versions in [[version], merged] {
                for chosen in [nil, version.fileId] {
                    XCTAssertEqual(DownloadScreens.smallerDownloadAudio(versions: versions, chosenFileId: chosen, seriesId: "series-1",
                                                                        audio: preference), row(language), message, line: line)
                }
            }
            let manifest = try XCTUnwrap(entry?["manifest"] as? [String: Any], line: line)
            let track = (manifest["audioTracks"] as? [[String: Any]])?.first
            XCTAssertEqual(track?["language"] as? String, registers, message, line: line)
        }
    }

    func testTheRowNamesTheLanguageTheDownloadAsksFor() throws {
        let streams = [audio(1, "jpn", isDefault: true), audio(4, "eng"), audio(6, "fre")]
        try check(streams, defaultAudio: 1, Preference(settings: "en"), shows: "en", registers: "eng")
        try check(streams, defaultAudio: 1, Preference(settings: "en", series: ["series-1": "fr"]), shows: "fr", registers: "fre",
                  "The series' choice")
        try check(streams, defaultAudio: 1, Preference(settings: "de"), shows: "en", registers: "eng", "The English fallback")
        try check(streams, defaultAudio: 6, Preference(), shows: "fr", registers: "fre", "The server's default")
        try check(streams, defaultAudio: 6, Preference(settings: PlaybackPrefSentinel.originalLanguage), shows: "ja", registers: "jpn")
    }

    func testAnUnknownLanguageKeepsTheOldText() throws {
        try check([audio(1, nil, isDefault: true)], defaultAudio: 1, Preference(settings: "en"), shows: nil, registers: nil)
        for code in ["und", "mis", "mul", "zxx", "MUL"] {
            try check([audio(1, code, isDefault: true)], defaultAudio: 1, Preference(settings: "en"), shows: nil, registers: code, code)
        }
        try check([], defaultAudio: nil, Preference(settings: "en"), shows: nil, registers: nil)
    }

    /// A track without a stream index can't be asked for, so the download
    /// takes the server's default and the row mustn't promise the other.
    func testATrackTheServerCannotBeAskedForIsNotPromised() throws {
        let streams = [audio(1, "jpn", isDefault: true), audio(nil, "eng")]
        try check(streams, defaultAudio: 1, Preference(settings: "en"), shows: "ja", registers: "jpn")
        try check(streams, defaultAudio: nil, Preference(settings: "en"), shows: nil, registers: "jpn", "No default to ask for")
    }

    func testAServerThatChoosesTheTrackKeepsTheOldText() throws {
        let versions = try JSONDecoder().decode([FileVersion].self, from: Data(
            #"[{"fileId":1,"audioTracks":[{"index":0,"language":"eng"}]},{"fileId":2,"audioTracks":[{"index":0,"language":"jpn"}]}]"#.utf8
        ))
        func text(_ chosen: Int?, _ audio: Preference?) -> String {
            DownloadScreens.smallerDownloadAudio(versions: versions, chosenFileId: chosen, seriesId: nil, audio: audio)
        }
        XCTAssertEqual(text(nil, nil), prepared)
        XCTAssertEqual(text(1, nil), prepared)
        // Auto registers the first file, whichever one the page highlights.
        XCTAssertEqual(text(nil, Preference(settings: "ja")), row("en"))
        XCTAssertEqual(text(2, Preference(settings: "en")), row("ja"))
        XCTAssertEqual(text(9, Preference(settings: "en")), prepared, "A file the page no longer lists")
    }
}
