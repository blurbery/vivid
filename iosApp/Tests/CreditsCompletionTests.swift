import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Closing an Emby or Jellyfin title during credits that start before the
/// server's own 90% mark. The stand-in server keeps such a position as a
/// resume point and leaves the title watched, as both servers do.
@MainActor
final class CreditsCompletionTests: XCTestCase {
    private var session: URLSession?

    override func setUp() async throws {
        try await super.setUp()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WatchStateStub.self]
        session = URLSession(configuration: configuration)
        WatchStateStub.state.reset()
    }

    override func tearDown() async throws {
        session?.invalidateAndCancel()
        session = nil
        try await super.tearDown()
    }

    private let address = "https://media.example.test"

    private func response() -> PlaybackSessionResponse {
        PlaybackSessionResponse(sessionId: "live", userId: nil, profileId: nil, mediaFileId: 1, playMethod: "DirectPlay",
                                position: 0, isPaused: false, streamUrl: "", audioTrackIndex: nil, durationSeconds: 7_200,
                                subtitleUrls: nil, playbackInfo: nil)
    }

    private func emby() throws -> EmbyPlayback {
        let url = try XCTUnwrap(URL(string: address))
        return EmbyPlayback(
            connection: EmbyConnection(serverURL: address, token: "test-token", userID: "user-1", identity: nil,
                                       sessionOverride: session),
            itemID: "film", sourceID: "file", playSessionID: "live",
            stream: StreamRequest(url: url, headers: [:], serverUrl: address),
            method: "DirectPlay", audioIndex: nil, subtitleIndex: nil, position: 0)
    }

    private func jellyfin() throws -> JellyfinPlayback {
        let url = try XCTUnwrap(URL(string: address))
        return JellyfinPlayback(
            connection: JellyfinConnection(serverURL: address, token: "test-token",
                                           userID: "11111111111111111111111111111111", identity: nil,
                                           sessionOverride: session),
            itemID: "film", sourceID: "file", playSessionID: "live",
            stream: StreamRequest(url: url, headers: [:], serverUrl: address),
            method: "DirectPlay", audioIndex: nil, subtitleIndex: nil, position: 0)
    }

    /// Credits start at 88%, and the player closes a little later.
    private func closeDuringCredits(_ bridge: PlaybackSessionBridge) async {
        _ = await bridge.reportProgress(position: 6_336, isPaused: false, eligible: true, completedContentId: "film")
        XCTAssertEqual(WatchStateStub.state.resumeTicks, 0)
        _ = await bridge.stopSession(position: 6_400, isPaused: true, eligible: true, completedContentId: "film")
    }

    func testClosingEmbyDuringEarlyCreditsLeavesNoResumePoint() async throws {
        let bridge = PlaybackSessionBridge()
        await bridge.start(emby: try emby(), session: response())
        await closeDuringCredits(bridge)
        XCTAssertTrue(WatchStateStub.state.played)
        XCTAssertEqual(WatchStateStub.state.resumeTicks, 0)
        XCTAssertEqual(WatchStateStub.state.playedWrites, 2)
    }

    func testClosingJellyfinDuringEarlyCreditsLeavesNoResumePoint() async throws {
        let bridge = PlaybackSessionBridge()
        await bridge.start(jellyfin: try jellyfin(), session: response())
        await closeDuringCredits(bridge)
        XCTAssertTrue(WatchStateStub.state.played)
        XCTAssertEqual(WatchStateStub.state.resumeTicks, 0)
        XCTAssertEqual(WatchStateStub.state.playedWrites, 2)
    }

    /// Past the server's own mark it finishes the title itself, so the played
    /// action, which can raise play counts, isn't sent.
    func testATitleTheServerFinishedIsNotMarkedAgain() async throws {
        let bridge = PlaybackSessionBridge()
        await bridge.start(emby: try emby(), session: response())
        _ = await bridge.stopSession(position: 7_100, isPaused: true, eligible: true, completedContentId: "film")
        XCTAssertTrue(WatchStateStub.state.played)
        XCTAssertEqual(WatchStateStub.state.playedWrites, 0)
    }

    /// Stopping partway through a title that isn't finished keeps its place.
    func testAnUnfinishedTitleKeepsItsResumePoint() async throws {
        let bridge = PlaybackSessionBridge()
        await bridge.start(jellyfin: try jellyfin(), session: response())
        _ = await bridge.stopSession(position: 3_600, isPaused: true, eligible: true)
        XCTAssertFalse(WatchStateStub.state.played)
        XCTAssertEqual(WatchStateStub.state.resumeTicks, 36_000_000_000)
        XCTAssertEqual(WatchStateStub.state.playedWrites, 0)
    }
}

private extension PlaybackSessionBridge {
    func start(emby playback: EmbyPlayback, session: PlaybackSessionResponse) {
        embyPlayback = playback
        adoptSession(session)
    }

    func start(jellyfin playback: JellyfinPlayback, session: PlaybackSessionResponse) {
        jellyfinPlayback = playback
        adoptSession(session)
    }
}

/// One two-hour film's watch state, with the servers' 5% and 90% rules.
private final class WatchState: @unchecked Sendable {
    private let lock = NSLock()
    private var storedTicks: Int64 = 0
    private var storedPlayed = false
    private var storedWrites = 0
    private let runtime: Int64 = 72_000_000_000

    var resumeTicks: Int64 { lock.withLock { storedTicks } }
    var played: Bool { lock.withLock { storedPlayed } }
    var playedWrites: Int { lock.withLock { storedWrites } }

    func reset() {
        lock.withLock {
            storedTicks = 0
            storedPlayed = false
            storedWrites = 0
        }
    }

    func report(ticks: Int64) {
        lock.withLock {
            if ticks * 100 > runtime * 90 {
                storedPlayed = true
                storedTicks = 0
            } else {
                storedTicks = ticks * 100 < runtime * 5 ? 0 : ticks
            }
        }
    }

    func markPlayed() {
        lock.withLock {
            storedPlayed = true
            storedTicks = 0
            storedWrites += 1
        }
    }

    var item: Data {
        lock.withLock {
            Data(#"{"Id":"film","UserData":{"Played":\#(storedPlayed),"PlaybackPositionTicks":\#(storedTicks)}}"#.utf8)
        }
    }
}

private final class WatchStateStub: URLProtocol {
    static let state = WatchState()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        var reply = Data()
        if url.path.contains("PlayedItems/") {
            Self.state.markPlayed()
        } else if url.path.contains("/Sessions/Playing") {
            if let ticks = (body()?["PositionTicks"] as? NSNumber)?.int64Value { Self.state.report(ticks: ticks) }
        } else {
            reply = Self.state.item
        }
        if let response = HTTPURLResponse(url: url, statusCode: reply.isEmpty ? 204 : 200, httpVersion: nil,
                                          headerFields: ["Content-Type": "application/json"]) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    /// A URLProtocol sees a sent body as a stream.
    private func body() -> [String: Any]? {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
