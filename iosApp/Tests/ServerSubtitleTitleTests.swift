import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Emby can name two tracks "English (ASS)" when the file itself calls them
/// Signs & Songs and Full Subtitles. The file's title travels with the
/// subtitle rows of a transcode and a smaller download, so the player picks
/// the dialogue there as the detail page's preview says it will.
@MainActor
final class ServerSubtitleTitleTests: XCTestCase {
    private let item = "22222222222222222222222222222222"
    private let source = "33333333333333333333333333333333"
    private let signsIndex = 2
    private let fullIndex = 3

    private var streams: [[String: Any]] {
        [["Type": "Video", "Index": 0, "Codec": "h264", "Width": 1920, "Height": 1080],
         ["Type": "Audio", "Index": 1, "Codec": "aac", "Language": "jpn"],
         ["Type": "Subtitle", "Index": signsIndex, "Codec": "ass", "Language": "eng", "IsExternal": false,
          "DisplayTitle": "English (ASS)", "Title": "Signs & Songs"],
         ["Type": "Subtitle", "Index": fullIndex, "Codec": "ass", "Language": "eng", "IsExternal": false,
          "DisplayTitle": "English (ASS)", "Title": "Full Subtitles"]]
    }

    private var media: [String: Any] {
        ["Id": source, "Container": "mkv", "RunTimeTicks": 6_000_000_000, "SupportsDirectPlay": false,
         "SupportsTranscoding": true, "MediaStreams": streams]
    }

    private var raw: [String: Any] { ["Id": item, "Name": "Example", "Type": "Movie", "MediaSources": [media]] }

    /// Answers PlaybackInfo with a transcode and everything else with nothing.
    private func transcodingSession() throws -> URLSession {
        var playable = media
        playable["TranscodingUrl"] = "/videos/\(item)/master.m3u8?MediaSourceId=\(source)&TranscodeReasons=ContainerBitrateExceedsLimit"
        SubtitleTitleRequestStub.playbackInfo = try JSONSerialization.data(withJSONObject: [
            "MediaSources": [playable], "PlaySessionId": "session"
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SubtitleTitleRequestStub.self]
        let session = URLSession(configuration: configuration)
        addTeardownBlock { session.invalidateAndCancel() }
        return session
    }

    /// The rows the player lists for `sidecars`, read from a local file so
    /// nothing is fetched.
    private func rows(_ sidecars: [SubtitleUrl]) throws -> [PlayerTrack] {
        let model = PlayerViewModel()
        let retained = TeardownBox(model)
        addTeardownBlock { @MainActor in
            if let model = retained.object {
                model.cleanup()
                await model.waitForCleanupCompletion()
            }
            retained.object = nil
        }
        for sidecar in sidecars {
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("vivid-subtitle-title-test-\(UUID().uuidString).srt")
            try Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8).write(to: file)
            addTeardownBlock { try? FileManager.default.removeItem(at: file) }
            model.vividPlaybackController.addExternalSubtitleTrack(
                PlayerViewModel.externalSubtitleTrack(sidecar, url: file, headers: nil),
                appTrackID: SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: sidecar.index))
        }
        model.adoptVividInventory()
        return model.subtitleTracks
    }

    /// The stream index of the automatic pick for Japanese audio.
    private func pick(_ tracks: [PlayerTrack], signature: SubtitleTrackSignature? = nil) -> Int? {
        let result = SubtitleAutoResolver.resolve(.init(
            preferredLanguage: "en", mode: .always, showForced: false, disableWhenNoLanguageMatch: true,
            trackSignature: signature, availableSubtitles: tracks, currentAudioLanguage: "jpn"))
        guard case .select(let track) = result else { return nil }
        return track.srcId
    }

    private func assertAgrees(_ sidecars: [SubtitleUrl]?, version: FileVersion, _ server: String) throws {
        let tracks = try rows(try XCTUnwrap(sidecars))
        XCTAssertEqual(tracks.map(\.srcId), [signsIndex, fullIndex], server)
        XCTAssertEqual(tracks.map(\.title), ["English (ASS)", "English (ASS)"], "\(server): the picker's names stay the server's")
        XCTAssertEqual(pick(tracks), fullIndex, server)
        XCTAssertEqual(pick(tracks.reversed()), fullIndex, server)
        let preview = DetailPlaybackFormatting.automaticSubtitle(version: version, context: .init(
            preferredLanguage: "en", mode: "always", signature: nil, audioLanguage: "jpn"))
        XCTAssertEqual(preview?.track.index, fullIndex, "\(server) preview")
        // Signs picked by hand aren't swapped for the dialogue next time.
        let signs = PlayerViewModel.viewingSubtitlePrefs(for: tracks.first)
        XCTAssertEqual(signs.trackSignature?.signsOnly, true)
        XCTAssertEqual(pick(tracks, signature: signs.trackSignature), signsIndex, server)
    }

    func testAnEmbyTranscodePicksTheDialogueThePreviewNames() async throws {
        let adapter = EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://media.example.test", token: nil, userID: "user-1", identity: nil,
            sessionOverride: try transcodingSession()))
        let detail: WatchDetail = try EmbyAdapter.decode(adapter.watch(raw, preferences: [:]))
        let version = try XCTUnwrap(detail.versions.first)
        let (prepared, _) = try await EmbyPlayback.prepare(
            metadata: .init(connection: adapter.connection, raw: raw, detail: detail), detail: detail, version: version,
            start: 0, audioOrdinal: 0, subtitleIndex: nil, bitrateKbps: 4_000, quality: "720p")
        XCTAssertEqual(prepared.session.playMethod, "Transcode")
        try assertAgrees(prepared.session.subtitleUrls, version: version, "Emby")
    }

    func testAJellyfinTranscodePicksTheDialogueThePreviewNames() async throws {
        let adapter = JellyfinAdapter(connection: JellyfinConnection(
            serverURL: "https://media.example.test/jellyfin", token: "test-token",
            userID: "11111111111111111111111111111111", identity: nil, sessionOverride: try transcodingSession()))
        let detail: WatchDetail = try JellyfinAdapter.decode(adapter.watch(raw, preferences: [:]))
        let version = try XCTUnwrap(detail.versions.first)
        let (prepared, _) = try await JellyfinPlayback.prepare(
            metadata: .init(connection: adapter.connection, raw: raw, detail: detail), detail: detail, version: version,
            start: 0, audioOrdinal: 0, subtitleIndex: nil, bitrateKbps: 4_000, quality: "720p")
        XCTAssertEqual(prepared.session.playMethod, "Transcode")
        try assertAgrees(prepared.session.subtitleUrls, version: version, "Jellyfin")
    }

    #if os(iOS)
    /// A smaller download saves the file's own tracks beside the video.
    func testASmallerDownloadKeepsTheFilesTitles() throws {
        let items: [[String: Any]] = [["Id": item, "Name": "One", "Type": "Episode", "MediaSources": [media]]]
        let body: [String: Any] = ["content_id": item, "season_number": 1]
        let emby = EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://media.example.test", token: nil, userID: "user-1", identity: nil))
        let jellyfin = JellyfinAdapter(connection: JellyfinConnection(
            serverURL: "https://media.example.test", token: nil, userID: "user-1", identity: nil))
        let entries = [
            ("Emby", try XCTUnwrap(EmbyDownloads.batchEpisodes(items, body: body, format: .twoMbps, adapter: emby).first).entry),
            ("Jellyfin", try XCTUnwrap(JellyfinDownloads.batchEpisodes(items, body: body, format: .twoMbps, adapter: jellyfin).first).entry),
        ]
        for (server, entry) in entries {
            let saved = try JSONSerialization.data(withJSONObject: try XCTUnwrap(entry["manifest"] as? [String: Any]))
            // As stored and read back.
            let manifest = try JSONDecoder().decode(
                OfflineManifest.self, from: JSONEncoder().encode(JSONDecoder().decode(OfflineManifest.self, from: saved)))
            XCTAssertEqual(manifest.subtitles?.map(\.embeddedTitle), ["Signs & Songs", "Full Subtitles"], server)

            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("vivid-subtitle-title-test-\(UUID().uuidString).ass")
            try Data("fixture".utf8).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            let names = Dictionary(uniqueKeysWithValues: (manifest.subtitles ?? []).map { ($0.fetchUrl, "saved") })
            let tracks = try rows(OfflinePlaybackBuilder.sidecars(for: manifest, savedFiles: names) { _ in file })
            XCTAssertEqual(tracks.map(\.srcId), [signsIndex, fullIndex], server)
            XCTAssertEqual(pick(tracks), fullIndex, server)
        }
    }

    /// Downloads saved before the title was kept still read, and play as they did.
    func testADownloadSavedWithoutTheTitleStillReads() throws {
        let entry = try JSONDecoder().decode(OfflineManifest.SubtitleEntry.self, from: Data(
            #"{"language":"eng","title":"English (ASS)","index":2,"format":"ass","external":false,"fetchUrl":"https://media.example.test/2.ass"}"#.utf8))
        XCTAssertNil(entry.embeddedTitle)
        XCTAssertEqual(entry.title, "English (ASS)")
    }
    #endif
}

/// Serves the PlaybackInfo answer, and an empty object for anything else.
private final class SubtitleTitleRequestStub: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored = Data("{}".utf8)
    static var playbackInfo: Data {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: url.path.hasSuffix("/PlaybackInfo") ? Self.playbackInfo : Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
