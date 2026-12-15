import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The credential an AirPlay receiver URL carries: `ApiKey` on Jellyfin and
/// `api_key` on Emby, present exactly once, whatever the server's own
/// transcode URL already held. Which Jellyfin versions accept `ApiKey` is a
/// live-server question; these pin what Vivid sends.
final class JellyfinAirPlayQueryTests: XCTestCase {
    private let item = "22222222222222222222222222222222"
    private let source = "33333333333333333333333333333333"
    private let jellyfinServer = "https://media.example.test/jellyfin"
    private let embyServer = "https://media.example.test"

    /// Written out here rather than read from `StreamRequest`, so a name
    /// dropped from the app's list shows up as a failure.
    private static let credentialNames: Set<String> = [
        "api_key", "apikey", "x-emby-token", "x-mediabrowser-token", "token", "access_token",
    ]

    // MARK: - The name

    func testJellyfinSendsApiKeyAndEmbySendsApiUnderscoreKey() {
        XCTAssertEqual(JellyfinPlayback.receiverCredentialName, "ApiKey")
        XCTAssertEqual(EmbyPlayback.receiverCredentialName, "api_key")
        XCTAssertNotEqual(JellyfinPlayback.receiverCredentialName, EmbyPlayback.receiverCredentialName)
        // Each is a name the stripping knows, so a receiver URL that goes
        // through it again can't end up with two.
        XCTAssertTrue(Self.credentialNames.isSubset(of: StreamRequest.credentialQueryNames))
        XCTAssertTrue(Self.credentialNames.contains(JellyfinPlayback.receiverCredentialName.lowercased()))
        XCTAssertTrue(Self.credentialNames.contains(EmbyPlayback.receiverCredentialName.lowercased()))
    }

    // MARK: - Exactly one credential

    func testEverySpellingOfAServerCredentialIsReplacedByTheOneCredential() throws {
        let spellings = [
            "api_key", "API_KEY", "Api_Key", "apikey", "APIKEY", "apiKey", "ApiKey",
            "X-Emby-Token", "x-mediabrowser-token", "Token", "access_token", "ACCESS_TOKEN",
        ]
        for spelling in spellings {
            let raw = "/videos/\(item)/master.m3u8?MediaSourceId=\(source)&\(spelling)=server-secret&PlaySessionId=play"
            let jellyfin = try JellyfinPlayback.receiverURL(
                JellyfinPlayback.airPlayStreamURL(serverURL: jellyfinServer, itemPathID: item, sourceID: source,
                                                  playSessionID: "play", transcodingURL: raw),
                token: "test-token")
            XCTAssertEqual(credentials(jellyfin), ["ApiKey=test-token"], spelling)
            XCTAssertFalse(jellyfin.absoluteString.contains("server-secret"), spelling)
            XCTAssertEqual(names(jellyfin), ["MediaSourceId", "PlaySessionId", "ApiKey"], spelling)

            let emby = try EmbyPlayback.receiverURL(
                EmbyPlayback.airPlayStreamURL(serverURL: embyServer, itemPathID: item, sourceID: source,
                                              playSessionID: "play", transcodingURL: raw),
                token: "test-token")
            XCTAssertEqual(credentials(emby), ["api_key=test-token"], spelling)
            XCTAssertFalse(emby.absoluteString.contains("server-secret"), spelling)
            XCTAssertEqual(names(emby), ["MediaSourceId", "PlaySessionId", "api_key"], spelling)
        }
    }

    /// Jellyfin 10.11 writes its own token into the transcode URL under both
    /// spellings. Neither survives, and the receiver URL never shows the
    /// other server's spelling in any letter case.
    func testTheOtherServersSpellingNeverReachesAReceiverURL() throws {
        let raw = "/videos/\(item)/master.m3u8?DeviceId=device&ApiKey=secret-a&api_key=secret-b&apikey=secret-c"
            + "&PlaySessionId=play"
        let transcodes: [(String, URL)] = try [
            ("Jellyfin", JellyfinPlayback.receiverURL(
                JellyfinPlayback.airPlayStreamURL(serverURL: jellyfinServer, itemPathID: item, sourceID: source,
                                                  playSessionID: "play", transcodingURL: raw),
                token: "test-token")),
            ("Emby", EmbyPlayback.receiverURL(
                EmbyPlayback.airPlayStreamURL(serverURL: embyServer, itemPathID: item, sourceID: source,
                                              playSessionID: "play", transcodingURL: raw),
                token: "test-token")),
        ]
        let directs: [(String, URL)] = try [
            ("Jellyfin", JellyfinPlayback.receiverURL(
                JellyfinPlayback.airPlayStreamURL(serverURL: jellyfinServer, itemPathID: item, sourceID: source,
                                                  playSessionID: "play", transcodingURL: nil),
                token: "test-token")),
            ("Emby", EmbyPlayback.receiverURL(
                EmbyPlayback.airPlayStreamURL(serverURL: embyServer, itemPathID: item, sourceID: source,
                                              playSessionID: "play", transcodingURL: nil),
                token: "test-token")),
        ]
        for (core, url) in transcodes + directs {
            let query = try XCTUnwrap(url.query, core)
            XCTAssertFalse(query.contains("secret"), core)
            if core == "Jellyfin" {
                XCTAssertEqual(query.components(separatedBy: "ApiKey=").count, 2, "ApiKey appears once, \(core)")
                XCTAssertNil(query.range(of: "api_key", options: .caseInsensitive), core)
                XCTAssertNil(query.range(of: "apikey="), "No lower-case ApiKey, \(core)")
            } else {
                XCTAssertEqual(query.components(separatedBy: "api_key=").count, 2, "api_key appears once, \(core)")
                XCTAssertNil(query.range(of: "apikey", options: .caseInsensitive), core)
            }
        }
    }

    /// A receiver URL put through the builder again, with a newer token or by
    /// the other server's builder, still holds one credential.
    func testAddingTheCredentialAgainStillLeavesOne() throws {
        let stream = try XCTUnwrap(URL(string: "https://media.example.test/videos/\(item)/master.m3u8?PlaySessionId=play"))
        let once = try JellyfinPlayback.receiverURL(stream, token: "old-token")
        let twice = try JellyfinPlayback.receiverURL(once, token: "new-token")
        XCTAssertEqual(credentials(twice), ["ApiKey=new-token"])
        XCTAssertFalse(twice.absoluteString.contains("old-token"))

        let fromEmby = try JellyfinPlayback.receiverURL(EmbyPlayback.receiverURL(stream, token: "old-token"), token: "new-token")
        XCTAssertEqual(credentials(fromEmby), ["ApiKey=new-token"])
        let fromJellyfin = try EmbyPlayback.receiverURL(once, token: "new-token")
        XCTAssertEqual(credentials(fromJellyfin), ["api_key=new-token"])
        XCTAssertEqual(names(fromJellyfin), ["PlaySessionId", "api_key"])
    }

    // MARK: - The rest of the query

    func testTheCredentialIsAddedLastAndTheOtherItemsKeepTheirOrderAndValues() throws {
        let raw = "/videos/\(item)/master.m3u8?DeviceId=device"
            + "&TranscodeReasons=ContainerNotSupported,AudioCodecNotSupported&Tag=a%20b"
            + "&ApiKey=server-secret&SubtitleMethod=Hls&SubtitleStreamIndex=3&PlaySessionId=play"
        let url = try JellyfinPlayback.receiverURL(
            JellyfinPlayback.airPlayStreamURL(serverURL: jellyfinServer, itemPathID: item, sourceID: source,
                                              playSessionID: "play", transcodingURL: raw),
            token: "test-token")
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.map(\.name),
                       ["DeviceId", "TranscodeReasons", "Tag", "SubtitleMethod", "SubtitleStreamIndex", "PlaySessionId", "ApiKey"])
        XCTAssertEqual(items.map { $0.value ?? "" },
                       ["device", "ContainerNotSupported,AudioCodecNotSupported", "a b", "Hls", "3", "play", "test-token"])
    }

    func testAStreamURLWithoutAQueryGainsOnlyTheCredential() throws {
        let bare = try XCTUnwrap(URL(string: "https://media.example.test/jellyfin/videos/\(item)/main.m3u8"))
        XCTAssertEqual(try JellyfinPlayback.receiverURL(bare, token: "test-token").absoluteString,
                       "https://media.example.test/jellyfin/videos/\(item)/main.m3u8?ApiKey=test-token")
        XCTAssertEqual(try EmbyPlayback.receiverURL(bare, token: "test-token").absoluteString,
                       "https://media.example.test/jellyfin/videos/\(item)/main.m3u8?api_key=test-token")
    }

    /// The token goes in as one query value, not pasted onto the string, so
    /// one holding `&`, `=`, `#`, `%` or a space can't add or cut off items.
    func testATokenIsOneQueryValueWhateverItHolds() throws {
        let token = "a&b=c d#e%f"
        let stream = try XCTUnwrap(URL(string: "https://media.example.test/Videos/\(item)/stream?Static=true"))
        for (name, url) in try [("ApiKey", JellyfinPlayback.receiverURL(stream, token: token)),
                                ("api_key", EmbyPlayback.receiverURL(stream, token: token))] {
            let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, name)
            XCTAssertEqual(items.map(\.name), ["Static", name])
            XCTAssertEqual(items.last?.value, token, name)
            XCTAssertNil(url.fragment, name)
            XCTAssertEqual(url.path, "/Videos/\(item)/stream", name)
        }
    }

    // MARK: - Direct play

    func testADirectPlayURLKeepsTheServersBasePathWithOrWithoutATrailingSlash() throws {
        let cases = [
            ("https://media.example.test", "/Videos/\(item)/stream"),
            ("https://media.example.test/", "/Videos/\(item)/stream"),
            ("https://media.example.test/jellyfin", "/jellyfin/Videos/\(item)/stream"),
            ("https://media.example.test/jellyfin/", "/jellyfin/Videos/\(item)/stream"),
        ]
        for (server, path) in cases {
            let url = try JellyfinPlayback.receiverURL(
                JellyfinPlayback.airPlayStreamURL(serverURL: server, itemPathID: item, sourceID: source,
                                                  playSessionID: "play", transcodingURL: nil),
                token: "test-token")
            XCTAssertEqual(url.path, path, server)
            XCTAssertEqual(url.host, "media.example.test", server)
            XCTAssertEqual(names(url), ["MediaSourceId", "PlaySessionId", "Static", "ApiKey"], server)
            XCTAssertEqual(credentials(url), ["ApiKey=test-token"], server)
        }
    }

    // MARK: - Where the credential lives

    /// The stream URL kept for reporting and for the session never holds a
    /// credential; only `receiverURL` adds it.
    func testOnlyTheReceiverURLHoldsACredential() throws {
        let raw = "/videos/\(item)/master.m3u8?DeviceId=device&ApiKey=secret&api_key=secret&PlaySessionId=play"
        let streams: [(String, URL)] = try [
            ("Jellyfin direct", JellyfinPlayback.airPlayStreamURL(
                serverURL: jellyfinServer, itemPathID: item, sourceID: source, playSessionID: "play", transcodingURL: nil)),
            ("Jellyfin transcode", JellyfinPlayback.airPlayStreamURL(
                serverURL: jellyfinServer, itemPathID: item, sourceID: source, playSessionID: "play", transcodingURL: raw)),
            ("Emby direct", EmbyPlayback.airPlayStreamURL(
                serverURL: embyServer, itemPathID: item, sourceID: source, playSessionID: "play", transcodingURL: nil)),
            ("Emby transcode", EmbyPlayback.airPlayStreamURL(
                serverURL: embyServer, itemPathID: item, sourceID: source, playSessionID: "play", transcodingURL: raw)),
        ]
        for (name, url) in streams {
            XCTAssertEqual(credentials(url), [], name)
            XCTAssertFalse(url.absoluteString.contains("secret"), name)
        }
    }

    func testWithoutATokenThereIsNoReceiverURL() throws {
        let stream = try XCTUnwrap(URL(string: "https://media.example.test/Videos/\(item)/stream?Static=true"))
        for token in [nil, ""] as [String?] {
            XCTAssertNil(MediaServerAirPlayReceiver.addingCredential("ApiKey", token: token, to: stream))
            do {
                _ = try JellyfinPlayback.receiverURL(stream, token: token)
                XCTFail("A receiver can't fetch a Jellyfin stream without a credential")
            } catch JellyfinError.signInRequired {
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
            do {
                _ = try EmbyPlayback.receiverURL(stream, token: token)
                XCTFail("A receiver can't fetch an Emby stream without a credential")
            } catch EmbyError.signInRequired {
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
    }

    // MARK: - Helpers

    private func names(_ url: URL) -> [String] {
        (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map(\.name)
    }

    /// Every credential item on the URL, as `name=value` in order.
    private func credentials(_ url: URL) -> [String] {
        (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .filter { Self.credentialNames.contains($0.name.lowercased()) }
            .map { "\($0.name)=\($0.value ?? "")" }
    }
}
