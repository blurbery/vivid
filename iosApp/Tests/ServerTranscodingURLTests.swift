import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Emby and Jellyfin send a transcode's address (`TranscodingUrl`) as
/// `/videos/...`, relative to their API base and without any base path: the
/// server's own clients join it to the address they use, plus `/emby` for
/// Emby. Vivid must do the same, or a server behind a path such as
/// `/jellyfin` would be asked at `/videos/...`, which Jellyfin redirects to
/// its web page and a reverse proxy may not pass on at all.
final class ServerTranscodingURLTests: XCTestCase {
    private let raw = "/videos/abc/master.m3u8?MediaSourceId=src&PlaySessionId=play&StartTimeTicks=10&api_key=secret"

    private func jellyfin(_ server: String, _ transcodingURL: String) throws -> URL {
        try JellyfinPlayback.airPlayStreamURL(serverURL: server, itemPathID: "abc", sourceID: "src",
                                              playSessionID: "play", transcodingURL: transcodingURL)
    }

    private func emby(_ server: String, _ transcodingURL: String) throws -> URL {
        try EmbyPlayback.airPlayStreamURL(serverURL: server, itemPathID: "abc", sourceID: "src",
                                          playSessionID: "play", transcodingURL: transcodingURL)
    }

    func testJellyfinKeepsTheServersBasePath() throws {
        XCTAssertEqual(try jellyfin("https://media.example.test/jellyfin", raw).path, "/jellyfin/videos/abc/master.m3u8")
        XCTAssertEqual(try jellyfin("https://media.example.test/jellyfin/", raw).path, "/jellyfin/videos/abc/master.m3u8")
        XCTAssertEqual(try jellyfin("https://media.example.test/a/b", raw).path, "/a/b/videos/abc/master.m3u8")
        XCTAssertEqual(try jellyfin("https://media.example.test", raw).path, "/videos/abc/master.m3u8")
        XCTAssertEqual(try jellyfin("https://media.example.test:8920/", raw).absoluteString.components(separatedBy: "?")[0],
                       "https://media.example.test:8920/videos/abc/master.m3u8")
    }

    func testEmbyAddsItsEmbyBaseOnceAndKeepsTheServersBasePath() throws {
        XCTAssertEqual(try emby("https://media.example.test", raw).path, "/emby/videos/abc/master.m3u8")
        XCTAssertEqual(try emby("https://media.example.test/emby", raw).path, "/emby/videos/abc/master.m3u8")
        XCTAssertEqual(try emby("https://media.example.test/media", raw).path, "/media/emby/videos/abc/master.m3u8")
        XCTAssertEqual(try emby("https://media.example.test/media/emby/", raw).path, "/media/emby/videos/abc/master.m3u8")
    }

    func testTheQueryKeepsTheServersItemsWithoutCredentialsOrAStartTime() throws {
        for url in [try jellyfin("https://media.example.test/jellyfin", raw), try emby("https://media.example.test", raw)] {
            let names = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name)
            XCTAssertEqual(names, ["MediaSourceId", "PlaySessionId"], url.path)
        }
    }

    func testAnAbsoluteAddressOnTheServersOriginIsUsedAsSent() throws {
        let absolute = "https://media.example.test/jellyfin/videos/abc/master.m3u8?MediaSourceId=src"
        XCTAssertEqual(try jellyfin("https://media.example.test/jellyfin", absolute).path, "/jellyfin/videos/abc/master.m3u8")
    }

    func testAnAddressOffTheServersOriginIsRefused() {
        for foreign in ["https://elsewhere.example.test/videos/abc/master.m3u8",
                        "//elsewhere.example.test/videos/abc/master.m3u8",
                        "http://media.example.test/videos/abc/master.m3u8",
                        "https://user:pass@media.example.test/videos/abc/master.m3u8"] {
            XCTAssertThrowsError(try jellyfin("https://media.example.test/jellyfin", foreign), foreign)
            XCTAssertThrowsError(try emby("https://media.example.test", foreign), foreign)
        }
    }
}
