import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The rules Emby and Jellyfin theme songs share (`ServerThemeSongFormat`)
/// and the two servers' song URLs, without a request. The lookups and the
/// download through a connection are in `EmbyAdapterTests` and
/// `JellyfinAdapterTests`; whether a live server answers these routes this
/// way is still unchecked.
final class ServerThemeSongFormatTests: XCTestCase {
    private let jellyfinSong = "33333333333333333333333333333333"

    // MARK: - Containers

    func testAContainerListGivesTheFirstNameApplesPlayerOpens() {
        XCTAssertEqual(ServerThemeSongFormat.container("MP3"), "mp3")
        XCTAssertEqual(ServerThemeSongFormat.container("mov,mp4,m4a"), "mov")
        XCTAssertEqual(ServerThemeSongFormat.container("ogg,mp3"), "mp3")
        XCTAssertEqual(ServerThemeSongFormat.container("matroska,webm , FLAC"), "flac")
        XCTAssertEqual(ServerThemeSongFormat.container("ogg,opus"), "ogg", "With none playable, the first name")
        XCTAssertEqual(ServerThemeSongFormat.container(" webm "), "webm")
        XCTAssertNil(ServerThemeSongFormat.container(nil))
        XCTAssertNil(ServerThemeSongFormat.container(""))
        XCTAssertNil(ServerThemeSongFormat.container(" , ,"))
    }

    /// The container goes into the song's path, so only plain ASCII letters
    /// and digits count as a name.
    func testAContainerNameThatCouldNotGoInAPathIsIgnored() {
        XCTAssertNil(ServerThemeSongFormat.container("../mp3"))
        XCTAssertNil(ServerThemeSongFormat.container("mp3?x=1"))
        XCTAssertNil(ServerThemeSongFormat.container("m4a;codecs"))
        XCTAssertNil(ServerThemeSongFormat.container("mp\u{E9}"), "A letter outside ASCII")
        XCTAssertEqual(ServerThemeSongFormat.container("a/b,mp3"), "mp3", "The usable name in a list still counts")
        XCTAssertEqual(ServerThemeSongFormat.container("x.y,ogg"), "ogg")
    }

    func testASongsOwnContainerComesBeforeItsFirstMediaSources() {
        XCTAssertEqual(ServerThemeSongFormat.container(of: ["Container": "flac", "MediaSources": [["Container": "mp3"]]]), "flac")
        XCTAssertEqual(ServerThemeSongFormat.container(of: ["MediaSources": [["Container": "M4A"], ["Container": "mp3"]]]), "m4a")
        XCTAssertEqual(ServerThemeSongFormat.container(of: ["Container": "", "MediaSources": [["Container": "ogg,mp3"]]]), "mp3")
        XCTAssertEqual(ServerThemeSongFormat.container(of: ["Container": 3, "MediaSources": [["Container": "wav"]]]), "wav")
        XCTAssertNil(ServerThemeSongFormat.container(of: ["MediaSources": [[:] as [String: Any], ["Container": "mp3"]]]),
                     "Only the first media source is read")
        XCTAssertNil(ServerThemeSongFormat.container(of: ["MediaSources": "mp3"]))
        XCTAssertNil(ServerThemeSongFormat.container(of: [:]))
    }

    // MARK: - Requests

    func testAPlayableContainerAsksForTheOriginalAndAnyOtherForMP3() {
        for container in ServerThemeSongFormat.playable {
            XCTAssertEqual(ServerThemeSongFormat.request(for: container), .original(extension: container), container)
            XCTAssertEqual(ServerThemeSongFormat.attempts(for: container), [.original(extension: container)], container)
        }
        for container in ["ogg", "opus", "webm", "mka", "wma", "dsf"] {
            XCTAssertEqual(ServerThemeSongFormat.request(for: container), .mp3, container)
            XCTAssertEqual(ServerThemeSongFormat.attempts(for: container), [.mp3], container)
        }
        // Unnamed: the original first, the conversion only as a second try.
        for container in [nil, ""] as [String?] {
            XCTAssertEqual(ServerThemeSongFormat.request(for: container), .original(extension: nil))
            XCTAssertEqual(ServerThemeSongFormat.attempts(for: container), [.original(extension: nil), .mp3])
        }
        XCTAssertEqual(ServerThemeSongFormat.container(of: .original(extension: "flac")), "flac")
        XCTAssertNil(ServerThemeSongFormat.container(of: .original(extension: nil)))
        XCTAssertEqual(ServerThemeSongFormat.container(of: .mp3), "mp3")
    }

    // MARK: - Song URLs

    func testEmbySongRoutesAskForTheStaticFileOrAnMP3Conversion() {
        let original = EmbyThemeMusic.streamRoute(songID: "200", request: .original(extension: "flac"))
        XCTAssertEqual(original.path, "/Audio/200/stream.flac")
        XCTAssertEqual(original.query, ["Static": "true"])
        let unnamed = EmbyThemeMusic.streamRoute(songID: "200", request: .original(extension: nil))
        XCTAssertEqual(unnamed.path, "/Audio/200/stream")
        XCTAssertEqual(unnamed.query, ["Static": "true"])
        let converted = EmbyThemeMusic.streamRoute(songID: "200", request: .mp3)
        XCTAssertEqual(converted.path, "/Audio/200/stream.mp3")
        XCTAssertEqual(converted.query, ["AudioCodec": "mp3"], "A conversion isn't also asked for as the static file")
    }

    /// Jellyfin's query names start in lower case.
    func testJellyfinSongRoutesAskForTheStaticFileOrAnMP3Conversion() {
        let original = JellyfinThemeMusic.streamRoute(songID: jellyfinSong, request: .original(extension: "m4a"))
        XCTAssertEqual(original.path, "/Audio/\(jellyfinSong)/stream.m4a")
        XCTAssertEqual(original.query, ["static": "true"])
        let unnamed = JellyfinThemeMusic.streamRoute(songID: jellyfinSong, request: .original(extension: nil))
        XCTAssertEqual(unnamed.path, "/Audio/\(jellyfinSong)/stream")
        XCTAssertEqual(unnamed.query, ["static": "true"])
        let converted = JellyfinThemeMusic.streamRoute(songID: jellyfinSong, request: .mp3)
        XCTAssertEqual(converted.path, "/Audio/\(jellyfinSong)/stream.mp3")
        XCTAssertEqual(converted.query, ["audioCodec": "mp3"])
    }

    func testSongURLsKeepTheServersBasePathAndCarryNoCredential() throws {
        let emby: [(server: String, container: String?, url: String)] = [
            ("https://media.example.test", "mp3", "https://media.example.test/emby/Audio/200/stream.mp3?Static=true"),
            ("https://media.example.test/", nil, "https://media.example.test/emby/Audio/200/stream?Static=true"),
            ("https://media.example.test/proxy", "m4a", "https://media.example.test/proxy/emby/Audio/200/stream.m4a?Static=true"),
            ("https://media.example.test/emby", "ogg", "https://media.example.test/emby/Audio/200/stream.mp3?AudioCodec=mp3"),
        ]
        for (server, container, url) in emby {
            XCTAssertEqual(try EmbyThemeMusic.streamURL(serverURL: server, songID: "200", container: container).absoluteString,
                           url, server)
        }
        let jellyfin: [(server: String, container: String?, url: String)] = [
            ("https://media.example.test", "flac", "https://media.example.test/Audio/\(jellyfinSong)/stream.flac?static=true"),
            ("https://media.example.test/jellyfin/", nil, "https://media.example.test/jellyfin/Audio/\(jellyfinSong)/stream?static=true"),
            ("https://media.example.test/jellyfin", "webm", "https://media.example.test/jellyfin/Audio/\(jellyfinSong)/stream.mp3?audioCodec=mp3"),
        ]
        for (server, container, url) in jellyfin {
            XCTAssertEqual(try JellyfinThemeMusic.streamURL(serverURL: server, songID: jellyfinSong, container: container).absoluteString,
                           url, server)
        }
    }

    func testASongIDThatCouldLeaveThePathIsRefused() {
        for id in ["../200", "200/stream", "200?x", "", "2 00", "200%2F"] {
            XCTAssertThrowsError(try EmbyThemeMusic.streamURL(serverURL: "https://media.example.test", songID: id, container: "mp3"), id)
            XCTAssertThrowsError(try JellyfinThemeMusic.streamURL(serverURL: "https://media.example.test", songID: id, container: "mp3"), id)
        }
    }

    // MARK: - Lookup queries

    func testEmbyLookupNamesTheUserAndInheritsOnlyForSeasonsAndEpisodes() {
        func query(_ type: String) -> [String: String] {
            EmbyThemeMusic.lookupQuery(for: ThemeMusicItem(contentID: "100", type: type, seriesID: nil), userID: "user-1")
        }
        for type in ["movie", "series", "collection", ""] {
            XCTAssertEqual(query(type), ["UserId": "user-1", "InheritFromParent": "false", "Fields": "MediaSources"], type)
        }
        for type in ["season", "episode", "Season", " EPISODE "] {
            XCTAssertEqual(query(type), ["UserId": "user-1", "InheritFromParent": "true", "Fields": "MediaSources"], type)
        }
    }

    /// The Jellyfin connection adds the account's `UserId` itself when the
    /// request goes out.
    func testJellyfinLookupInheritsOnlyForSeasonsAndEpisodes() {
        func query(_ type: String) -> [String: String] {
            JellyfinThemeMusic.lookupQuery(for: ThemeMusicItem(contentID: jellyfinSong, type: type, seriesID: nil))
        }
        for type in ["movie", "series", "collection", ""] {
            XCTAssertEqual(query(type), ["inheritFromParent": "false"], type)
        }
        for type in ["season", "episode", "Season", " EPISODE "] {
            XCTAssertEqual(query(type), ["inheritFromParent": "true"], type)
        }
    }

    // MARK: - Owners

    func testAnOwnerIsReadAsANumberOrTextAndAnEmptyOneMeansTheTitleItself() throws {
        func owner(_ raw: Any?) -> String { ServerThemeSongFormat.ownerID(raw, fallback: "title") }
        XCTAssertEqual(owner(55), "55")
        XCTAssertEqual(owner("55"), "55")
        XCTAssertEqual(owner(" 44444444444444444444444444444444 "), "44444444444444444444444444444444")
        XCTAssertEqual(owner("0f8fad5b-d9cb-469f-a165-70867728950e"), "0f8fad5b-d9cb-469f-a165-70867728950e")
        for empty in [nil, 0, "0", "", "   ", "00000000-0000-0000-0000-000000000000",
                      "00000000000000000000000000000000", NSNull(), true, ["Id": "55"], [55]] as [Any?] {
            XCTAssertEqual(owner(empty), "title", String(describing: empty))
        }
        // As a server sends them: decoded JSON numbers, not Swift literals.
        let reply = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(#"{"number":55,"zero":0,"flag":false,"text":"77"}"#.utf8)) as? [String: Any])
        XCTAssertEqual(owner(reply["number"]), "55")
        XCTAssertEqual(owner(reply["zero"]), "title")
        XCTAssertEqual(owner(reply["flag"]), "title", "A JSON boolean isn't an ID")
        XCTAssertEqual(owner(reply["text"]), "77")
        XCTAssertEqual(owner(reply["missing"]), "title")
    }

    // MARK: - Reading a ThemeSongs reply

    func testAReplyGivesItsFirstSongWithItsOwnerAndContainer() {
        let item = ThemeMusicItem(contentID: "100", type: "episode", seriesID: "90")
        func lookup(_ json: String, validID: (String) -> String? = { $0 }) -> ThemeSongLookupResult {
            ServerThemeSongFormat.lookup(from: Data(json.utf8), item: item, validID: validID)
        }
        XCTAssertEqual(
            lookup(#"{"Items":[{"Id":"200","Container":"ogg"},{"Id":"201","Container":"mp3"}],"TotalRecordCount":2,"OwnerId":90}"#),
            .found(ThemeSongLookup(ownerID: "90", songID: "200", container: "ogg")),
            "Only the first song is used, even when a later one would play as it is")
        XCTAssertEqual(lookup(#"{"Items":[{"Id":"200"}]}"#),
                       .found(ThemeSongLookup(ownerID: "100", songID: "200", container: nil)),
                       "No owner means the title itself, and no container is left for the download to work out")
        XCTAssertEqual(lookup(#"{"Items":[{"Id":"200","MediaSources":[{"Container":"mov,mp4,m4a"}]}],"OwnerId":"0"}"#),
                       .found(ThemeSongLookup(ownerID: "100", songID: "200", container: "mov")))
        // `validID` decides what may go in a path, and what it returns is used.
        XCTAssertEqual(lookup(#"{"Items":[{"Id":"abc"}]}"#, validID: { $0.uppercased() }),
                       .found(ThemeSongLookup(ownerID: "100", songID: "ABC", container: nil)))
    }

    /// Only a readable reply with an empty `Items` list says there is no
    /// theme. Anything unreadable is a failure, which leaves a playing song
    /// alone.
    func testAnUnreadableReplyIsAFailureNotAMissingTheme() {
        let item = ThemeMusicItem(contentID: "100", type: "movie", seriesID: nil)
        func lookup(_ json: String, validID: (String) -> String? = { $0 }) -> ThemeSongLookupResult {
            ServerThemeSongFormat.lookup(from: Data(json.utf8), item: item, validID: validID)
        }
        XCTAssertEqual(lookup(#"{"Items":[],"TotalRecordCount":0}"#), ThemeSongLookupResult.none)
        XCTAssertEqual(lookup(#"{"Items":[],"OwnerId":55}"#), ThemeSongLookupResult.none)
        let unreadable = [
            "", "not json", "[]", "null", "{}", #"{"TotalRecordCount":0}"#, #"{"Items":null}"#,
            #"{"Items":{}}"#, #"{"Items":"none"}"#, #"{"Items":["200"]}"#, #"{"Items":[{}]}"#,
            #"{"Items":[{"Id":200}]}"#, #"{"Items":[{"Name":"Theme"}]}"#,
        ]
        for json in unreadable {
            XCTAssertEqual(lookup(json), .failed, json)
        }
        XCTAssertEqual(lookup(#"{"Items":[{"Id":"../200"}]}"#, validID: { _ in nil }), .failed,
                       "A song whose ID can't go in a path")
        XCTAssertEqual(lookup(#"{"Items":[{"Id":"../200"},{"Id":"201"}]}"#, validID: { $0 == "201" ? $0 : nil }), .failed,
                       "A bad first song isn't skipped for the next")
    }

    // MARK: - Downloading

    func testANamedContainerIsStoredUnderItsNameWithoutLookingAtTheBytes() async throws {
        let asked = AskedRequests()
        let stream = await ServerThemeSongFormat.download([.original(extension: "m4a")]) { request in
            asked.append(request)
            return ServerThemeSongDownload(data: Data("OggS".utf8), contentType: "audio/ogg")
        }
        let file = try XCTUnwrap(stream?.url)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(file.isFileURL)
        XCTAssertEqual(file.pathExtension, "m4a")
        XCTAssertEqual(stream?.headers, [:])
        XCTAssertEqual(try Data(contentsOf: file), Data("OggS".utf8))
        XCTAssertEqual(asked.all, [.original(extension: "m4a")])
    }

    func testAnUnnamedSongIsNamedFromItsTypeOrBytesAndConvertedOnlyWhenNeitherPlays() async throws {
        let unnamed = ServerThemeSongFormat.attempts(for: nil)

        // The reply's type names a playable format: no conversion is asked for.
        let typed = AskedRequests()
        let flac = await ServerThemeSongFormat.download(unnamed) { request in
            typed.append(request)
            return ServerThemeSongDownload(data: Data([1, 2, 3]), contentType: "audio/flac")
        }
        let flacFile = try XCTUnwrap(flac?.url)
        defer { try? FileManager.default.removeItem(at: flacFile) }
        XCTAssertEqual(flacFile.pathExtension, "flac")
        XCTAssertEqual(typed.all, [.original(extension: nil)])

        // A generic type: the file's first bytes decide.
        let sniffed = AskedRequests()
        let mp3 = await ServerThemeSongFormat.download(unnamed) { request in
            sniffed.append(request)
            return ServerThemeSongDownload(data: Data("ID3....".utf8), contentType: "application/octet-stream")
        }
        let mp3File = try XCTUnwrap(mp3?.url)
        defer { try? FileManager.default.removeItem(at: mp3File) }
        XCTAssertEqual(mp3File.pathExtension, "mp3")
        XCTAssertEqual(sniffed.all, [.original(extension: nil)])

        // Neither says a format Apple's player opens: the song is asked for
        // again as mp3 and that reply is stored as mp3.
        let converted = AskedRequests()
        let fallback = await ServerThemeSongFormat.download(unnamed) { request in
            converted.append(request)
            return request == .mp3
                ? ServerThemeSongDownload(data: Data([9, 9]), contentType: nil)
                : ServerThemeSongDownload(data: Data("OggS".utf8), contentType: "audio/ogg")
        }
        let fallbackFile = try XCTUnwrap(fallback?.url)
        defer { try? FileManager.default.removeItem(at: fallbackFile) }
        XCTAssertEqual(fallbackFile.pathExtension, "mp3")
        XCTAssertEqual(try Data(contentsOf: fallbackFile), Data([9, 9]))
        XCTAssertEqual(converted.all, [.original(extension: nil), .mp3])
    }

    /// The mp3 conversion is for a format that doesn't play, not for a
    /// download that failed: a refused or dropped original ends the attempt.
    func testAFailedDownloadIsNotAskedForAgainAsAConversion() async {
        let asked = AskedRequests()
        let stream = await ServerThemeSongFormat.download(ServerThemeSongFormat.attempts(for: nil)) { request in
            asked.append(request)
            return nil
        }
        XCTAssertNil(stream)
        XCTAssertEqual(asked.all, [.original(extension: nil)])

        let none = await ServerThemeSongFormat.download([]) { request in
            asked.append(request)
            return ServerThemeSongDownload(data: Data([1]), contentType: "audio/mpeg")
        }
        XCTAssertNil(none)
        XCTAssertEqual(asked.all.count, 1, "With nothing to try, nothing is asked")
    }

    /// An empty reply can't be stored, and that ends the attempt too.
    func testAnEmptySongIsNotStored() async {
        let asked = AskedRequests()
        let stream = await ServerThemeSongFormat.download([.original(extension: "mp3"), .mp3]) { request in
            asked.append(request)
            return ServerThemeSongDownload(data: Data(), contentType: "audio/mpeg")
        }
        XCTAssertNil(stream)
        XCTAssertEqual(asked.all, [.original(extension: "mp3")])
    }
}

/// The requests a download asked for, gathered from its own task.
private final class AskedRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [ServerThemeSongFormat.Request] = []

    func append(_ request: ServerThemeSongFormat.Request) {
        lock.lock(); defer { lock.unlock() }
        requests.append(request)
    }

    var all: [ServerThemeSongFormat.Request] {
        lock.lock(); defer { lock.unlock() }
        return requests
    }
}
