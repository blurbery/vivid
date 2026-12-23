import XCTest
@testable import Vivid

/// The one audio track a smaller Emby or Jellyfin download carries: chosen
/// as streaming chooses it when the download is registered, and kept from
/// then on.
@MainActor
final class DownloadAudioLanguageTests: XCTestCase {
    private typealias Preference = StreamedTranscodeDownload.AudioPreference
    private typealias Registered = (itemID: String, id: String, entry: [String: Any], row: [String: Any])

    // MARK: Fixtures

    /// One server's batch registration, stored-copy rule and file address.
    private struct Server {
        let name: String
        let register: ([[String: Any]], DownloadFormat, StreamedTranscodeDownload.AudioPreference) throws -> [Registered]
        let batch: ([Registered], [String: [String: Any]]) -> (fresh: [Registered], rows: [[String: Any]])
        let fileURL: ([String: Any]) throws -> URL
    }

    private let servers: [Server] = {
        let emby = EmbyConnection(serverURL: "https://media.example.test", token: nil, userID: "user-1", identity: nil)
        let jellyfin = JellyfinConnection(serverURL: "https://media.example.test", token: nil, userID: "user-1", identity: nil)
        let body: [String: Any] = ["content_id": "series-1", "season_number": 1]
        return [
            Server(name: "Emby",
                   register: { try EmbyDownloads.batchEpisodes($0, body: body, format: $1, audio: $2,
                                                               adapter: EmbyAdapter(connection: emby)) },
                   batch: { EmbyDownloads.batchResult(built: $0, stored: $1) },
                   fileURL: { try EmbyDownloads.fileURL(of: $0, connection: emby) }),
            Server(name: "Jellyfin",
                   register: { try JellyfinDownloads.batchEpisodes($0, body: body, format: $1, audio: $2,
                                                                   adapter: JellyfinAdapter(connection: jellyfin)) },
                   batch: { JellyfinDownloads.batchResult(built: $0, stored: $1) },
                   fileURL: { try JellyfinDownloads.fileURL(of: $0, connection: jellyfin) }),
        ]
    }()

    private func audio(_ index: Int, _ language: String, codec: String = "aac", isDefault: Bool = false,
                       title: String? = nil) -> [String: Any] {
        var stream: [String: Any] = ["Type": "Audio", "Index": index, "Codec": codec, "Language": language,
                                     "Channels": 6, "IsDefault": isDefault]
        stream["Title"] = title
        return stream
    }

    /// Japanese by default at stream 1, English at 4 and French at 6, with
    /// a video stream and subtitles between them.
    private var japaneseDefault: [[String: Any]] {
        [["Type": "Video", "Index": 0, "Codec": "hevc", "Width": 1920, "Height": 1080],
         audio(1, "jpn", isDefault: true),
         ["Type": "Subtitle", "Index": 2, "Codec": "PGSSUB", "Language": "eng"],
         audio(4, "eng"), audio(6, "fre")]
    }

    private func episode(_ id: String, streams: [[String: Any]], defaultAudio: Int? = 1) -> [String: Any] {
        var source: [String: Any] = ["Id": "source-\(id)", "Size": 1234, "RunTimeTicks": 18_000_000_000,
                                     "MediaStreams": streams]
        source["DefaultAudioStreamIndex"] = defaultAudio
        return ["Id": id, "Name": id, "Type": "Episode", "SeriesId": "series-1", "MediaSources": [source]]
    }

    /// The language the manifest lists and the stream the server is asked
    /// for, which must be the same track.
    private func check(_ entry: [String: Any], on server: Server, language: String, stream: Int?,
                       _ message: String = "", line: UInt = #line) throws {
        let manifest = try XCTUnwrap(entry["manifest"] as? [String: Any], line: line)
        let tracks = try XCTUnwrap(manifest["audioTracks"] as? [[String: Any]], line: line)
        XCTAssertEqual(tracks.map { $0["language"] as? String }, [language], "\(server.name) manifest. \(message)", line: line)
        XCTAssertEqual(manifest["selectedAudioTrackIndex"] as? Int, 0, server.name, line: line)
        XCTAssertEqual(try requestedStream(entry, on: server), stream.map { String($0) }, "\(server.name) request. \(message)", line: line)
    }

    private func requestedStream(_ entry: [String: Any], on server: Server) throws -> String? {
        URLComponents(url: try server.fileURL(entry), resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "AudioStreamIndex" }?.value
    }

    private func registerOne(_ item: [String: Any], on server: Server, format: DownloadFormat = .fiveMbps,
                             _ preference: Preference) throws -> Registered {
        try XCTUnwrap(server.register([item], format, preference).first)
    }

    // MARK: Choosing the track

    func testASmallerDownloadCarriesTheAudioLanguageFromSettings() throws {
        for server in servers {
            let built = try registerOne(episode("one", streams: japaneseDefault), on: server, Preference(settings: "en"))
            try check(built.entry, on: server, language: "eng", stream: 4)
        }
    }

    func testTheSeriesChoiceComesBeforeSettingsWhenTheFileHasIt() throws {
        for server in servers {
            let item = episode("one", streams: japaneseDefault)
            let chosen = try registerOne(item, on: server, Preference(settings: "en", series: ["series-1": "fr"]))
            try check(chosen.entry, on: server, language: "fre", stream: 6)
            let missing = try registerOne(item, on: server, Preference(settings: "en", series: ["series-1": "de"]))
            try check(missing.entry, on: server, language: "eng", stream: 4, "The file has no German")
            let other = try registerOne(item, on: server, Preference(settings: "en", series: ["series-2": "fr"]))
            try check(other.entry, on: server, language: "eng", stream: 4, "Another series' choice")
        }
    }

    func testTheServerDefaultStaysWhenNothingMatches() throws {
        // The server's default is Korean, though the file marks Japanese.
        let streams = [audio(1, "jpn", isDefault: true), audio(3, "kor", codec: "truehd")]
        for server in servers {
            for settings in ["", "de"] {
                let built = try registerOne(episode("one", streams: streams, defaultAudio: 3), on: server,
                                            Preference(settings: settings))
                try check(built.entry, on: server, language: "kor", stream: 3, "Settings \(settings)")
            }
            let original = try registerOne(episode("one", streams: streams, defaultAudio: 3), on: server,
                                           Preference(settings: PlaybackPrefSentinel.originalLanguage))
            try check(original.entry, on: server, language: "jpn", stream: 1, "Original Language is the file's own default")
        }
    }

    func testAMissingServerDefaultStillNamesTheTrackTheManifestLists() throws {
        for server in servers {
            let streams = [audio(2, "kor"), audio(5, "jpn", isDefault: true)]
            let built = try registerOne(episode("one", streams: streams, defaultAudio: nil), on: server, Preference())
            try check(built.entry, on: server, language: "jpn", stream: 5)
        }
    }

    /// The server converts any track to AAC, so a second track in the same
    /// language mustn't win for having a codec Apple devices play.
    func testTheMainSoundtrackBeatsAnotherTrackInItsLanguage() throws {
        let described = [audio(1, "eng", codec: "truehd", isDefault: true), audio(7, "eng", title: "Audio Description")]
        let commentaryFirst = [audio(1, "eng", title: "Director's Commentary"), audio(7, "eng", codec: "truehd")]
        let japaneseDefault = [audio(1, "jpn", isDefault: true), audio(3, "eng", codec: "truehd"),
                               audio(5, "eng", title: "Director's Commentary")]
        // The server's own default can be the commentary.
        let commentaryDefault = [audio(1, "eng", title: "Director's Commentary"), audio(7, "eng", codec: "truehd", isDefault: true)]
        let onlyCommentary = [audio(1, "eng", title: "Commentary 1"), audio(7, "eng", title: "Commentary 2")]
        for server in servers {
            for (streams, serverDefault, wanted) in [(described, 1, 1), (commentaryFirst, 7, 7), (japaneseDefault, 1, 3),
                                                     (commentaryDefault, 1, 7), (onlyCommentary, 7, 7)] {
                let built = try registerOne(episode("one", streams: streams, defaultAudio: serverDefault), on: server,
                                            Preference(settings: "en"))
                try check(built.entry, on: server, language: "eng", stream: wanted)
            }
        }
    }

    func testEachEpisodeOfASeasonUsesItsOwnTrackOrder() throws {
        let reordered = [audio(2, "fre"), audio(3, "eng"), audio(7, "jpn", isDefault: true)]
        let onlyJapanese = [audio(1, "jpn", isDefault: true)]
        let items = [episode("one", streams: japaneseDefault), episode("two", streams: reordered, defaultAudio: 7),
                     episode("three", streams: onlyJapanese)]
        for server in servers {
            let built = try server.register(items, .twoMbps, Preference(settings: "en"))
            XCTAssertEqual(built.map(\.itemID), ["one", "two", "three"])
            try check(built[0].entry, on: server, language: "eng", stream: 4)
            try check(built[1].entry, on: server, language: "eng", stream: 3)
            try check(built[2].entry, on: server, language: "jpn", stream: 1)
        }
    }

    func testOriginalQualityKeepsEveryTrackAndTheServerSelection() throws {
        for server in servers {
            let built = try registerOne(episode("one", streams: japaneseDefault), on: server, format: .original,
                                        Preference(settings: "en"))
            let manifest = try XCTUnwrap(built.entry["manifest"] as? [String: Any])
            XCTAssertEqual((manifest["audioTracks"] as? [[String: Any]])?.count, 3, server.name)
            XCTAssertEqual(manifest["selectedAudioTrackIndex"] as? Int, 0, server.name)
            XCTAssertNil(built.entry["audioStreamIndex"], server.name)
            XCTAssertNil(try requestedStream(built.entry, on: server), server.name)
        }
    }

    // MARK: Keeping the track

    /// The registration is saved as JSON, and each request after a relaunch,
    /// a pause or a failure is built from the saved copy.
    func testASavedDownloadAsksForTheSameTrackAfterARelaunch() throws {
        for server in servers {
            let built = try registerOne(episode("one", streams: japaneseDefault), on: server, Preference(settings: "en"))
            let data = try JSONSerialization.data(withJSONObject: [built.id: built.entry])
            let stored = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
            let entry = try XCTUnwrap(stored[built.id])
            for _ in 0..<2 { try check(entry, on: server, language: "eng", stream: 4) }
        }
    }

    func testAChangedSettingLeavesAnUnfinishedDownloadOnItsTrack() throws {
        let items = [episode("one", streams: japaneseDefault), episode("two", streams: japaneseDefault)]
        for server in servers {
            let first = try registerOne(items[0], on: server, Preference(settings: "en"))
            var entry = first.entry
            var row = first.row
            row["status"] = "downloading"
            entry["row"] = row

            // The season is asked for again with French set.
            let built = try server.register(items, .fiveMbps, Preference(settings: "fr"))
            let batch = server.batch(built, [first.id: entry])
            XCTAssertEqual(batch.rows.first?["id"] as? String, first.id, "\(server.name) carries on with the stored copy")
            XCTAssertEqual(batch.fresh.map(\.itemID), ["two"], server.name)
            try check(entry, on: server, language: "eng", stream: 4)
            try check(XCTUnwrap(batch.fresh.first).entry, on: server, language: "fre", stream: 6)
        }
    }

    /// One registered before Vivid chose the track: the server's default is
    /// already in its file.
    func testADownloadFromAnEarlierVersionKeepsTheServerDefault() throws {
        for server in servers {
            let entry: [String: Any] = [
                "itemID": "one", "sourceID": "source-one", "transcode": "5mbps", "audioStreamIndex": 1,
                "row": ["status": "downloading"],
                "manifest": ["audioTracks": [["index": 0, "language": "jpn"]], "selectedAudioTrackIndex": 0],
            ]
            try check(entry, on: server, language: "jpn", stream: 1)
        }
    }

    // MARK: Whose preference

    func testThePreferenceIsTheOwningProfilesOnAnyOfTheServersAddresses() throws {
        let suite = "download-audio." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let main = "https://main.example.test"
        let owner = "0123456789abcdef0123456789abcdef", other = "fedcba9876543210fedcba9876543210"
        for (profile, language) in [(owner, "en"), (other, "fr")] {
            let scope = try XCTUnwrap(PlayerSettings.scopeIdentifier(serverURL: main, profileID: profile, deviceID: "device"))
            PlayerSettings(defaults: defaults, activeScope: { scope }).setAudioLanguage(language)
        }
        for (server, number) in [("emby:one", EmbyAdapter.numberID), ("jellyfin:one", JellyfinAdapter.numberID)] {
            // Saved profiles hold the server user as a number, not its own ID.
            let accounts = [("card-other", other), ("card-owner", owner)].map { id, user in
                TVSavedAccount(id: id, serverID: server, userID: String(number(user)), username: id, profile: nil,
                               requiresLogin: false)
            }
            let tracks = SeriesTrackPreferences(defaults: defaults)
            tracks.update(profile: "card-owner", series: "series-1") { $0.audio = "ja" }
            tracks.update(profile: "card-other", series: "series-1") { $0.audio = "de" }
            // Signed in at another of the server's addresses.
            let identity = CapturedOrdinaryRequestAuth(
                account: RefreshAccountIdentity(serverId: server, serverURL: "http://192.0.2.10:8096", credentialGenerationID: UUID()),
                credentialOwner: .persistentServer(serverId: server), accessToken: nil, profileId: owner, profileToken: nil
            )
            let preference = Preference.saved(
                for: identity, accountID: String(number(owner)), mainAddress: main, deviceID: "device",
                accounts: accounts, seriesTracks: tracks, defaults: defaults
            )
            XCTAssertEqual(preference, Preference(settings: "en", series: ["series-1": "ja"]), server)
        }
    }
}
