import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Remove from Continue Watching on Jellyfin clears a title's saved place in
/// every version, and Undo puts each one back exactly.
final class JellyfinContinueWatchingTests: XCTestCase {
    private let film = "aaaa1111"
    private let cut = "bbbb2222"

    override func tearDown() {
        JellyfinPlacesStub.server.withLock { $0 = .init() }
        super.tearDown()
    }

    private func adapter(host: String = #function) -> JellyfinAdapter {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [JellyfinPlacesStub.self]
        // Each test its own address: the server's version is remembered.
        let name = host.lowercased().filter(\.isLetter).prefix(40)
        return JellyfinAdapter(connection: JellyfinConnection(
            serverURL: "https://\(name).example.test", token: "token", userID: "user", identity: nil,
            sessionOverride: URLSession(configuration: configuration)
        ))
    }

    private func serve(_ items: [String: JellyfinPlacesStub.Item], version: String = "12.0.0", refusing: Set<String> = []) {
        JellyfinPlacesStub.server.withLock {
            $0 = .init(version: version, items: items, refusedWrites: refusing)
        }
    }

    private func item(_ id: String) -> JellyfinPlacesStub.Item? {
        JellyfinPlacesStub.server.withLock { $0.items[id] }
    }

    private var writes: [String] { JellyfinPlacesStub.server.withLock { $0.writes } }

    func testEveryVersionsPlaceIsClearedAndPutBack() async throws {
        serve([film: .init(ticks: 6_000_000_001), cut: .init(ticks: 42)])
        let adapter = adapter()
        let cleared = try await adapter.clearPlaces(of: film)
        XCTAssertEqual(cleared.map(\.itemID), [film, cut])
        XCTAssertEqual([item(film)?.ticks, item(cut)?.ticks], [0, 0])

        try await adapter.restorePlaces(cleared)
        XCTAssertEqual([item(film)?.ticks, item(cut)?.ticks], [6_000_000_001, 42], "To the tick")
    }

    /// An older server keeps one place for the whole title, so its other
    /// files are never asked about.
    func testAnOlderServerOnlyClearsTheTitle() async throws {
        serve([film: .init(ticks: 100), cut: .init(ticks: 42)], version: "10.11.6")
        let cleared = try await adapter().clearPlaces(of: film)
        XCTAssertEqual(cleared.map(\.itemID), [film])
        XCTAssertEqual(item(cut)?.ticks, 42)
    }

    func testARefusedVersionPutsBackWhatWasCleared() async throws {
        serve([film: .init(ticks: 100), cut: .init(ticks: 42)], refusing: [cut])
        do {
            _ = try await adapter().clearPlaces(of: film)
            XCTFail("The title would come straight back through its other version")
        } catch {}
        XCTAssertEqual([item(film)?.ticks, item(cut)?.ticks], [100, 42])
    }

    func testAnUnreadableAnswerChangesNothing() async throws {
        serve([film: .init(ticks: 100, isReadable: false)])
        do {
            _ = try await adapter().clearPlaces(of: film)
            XCTFail("A place that can't be read can't be put back")
        } catch {}
        XCTAssertEqual(writes, [])
    }

    /// The write reached the server and only its answer was lost.
    func testALostAnswerPutsBackThatPlaceToo() async throws {
        serve([film: .init(ticks: 100), cut: .init(ticks: 42)])
        JellyfinPlacesStub.server.withLock { $0.losesAnswerTo = "bbbb2222" }
        _ = try? await adapter().clearPlaces(of: film)
        XCTAssertEqual([item(film)?.ticks, item(cut)?.ticks], [100, 42])
    }

    /// The connection went after the first version was cleared, and stayed
    /// away past the first try at putting it back.
    func testAPlaceClearedBeforeAnOutageComesBackAfterIt() async throws {
        serve([film: .init(ticks: 100), cut: .init(ticks: 42)], refusing: [cut])
        JellyfinPlacesStub.server.withLock { server in server.onRefusal = { $0.isDown = true } }
        _ = try? await adapter().clearPlaces(of: film)
        XCTAssertEqual(item(film)?.ticks, 0)
        JellyfinPlacesStub.server.withLock { $0.isDown = false }
        for _ in 0..<60 where item(film)?.ticks != 100 { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual([item(film)?.ticks, item(cut)?.ticks], [100, 42])
    }

    /// Removed again before that: Undo has the first version's place as well,
    /// and the late put-back doesn't bring the title back by itself.
    func testRemovingAgainTakesOverThePlacesStillOwed() async throws {
        serve([film: .init(ticks: 100), cut: .init(ticks: 42)], refusing: [cut])
        JellyfinPlacesStub.server.withLock { server in server.onRefusal = { $0.isDown = true } }
        let adapter = adapter()
        _ = try? await adapter.clearPlaces(of: film)
        JellyfinPlacesStub.server.withLock {
            $0.isDown = false
            $0.refusedWrites = []
        }
        let cleared = try await adapter.clearPlaces(of: film)
        XCTAssertEqual(Set(cleared.map(\.positionTicks)), [100, 42])
        try await Task.sleep(for: .milliseconds(2_500))
        XCTAssertEqual([item(film)?.ticks, item(cut)?.ticks], [0, 0])
        try await adapter.restorePlaces(cleared)
        XCTAssertEqual([item(film)?.ticks, item(cut)?.ticks], [100, 42])
    }

    /// Another version was played on while the removal failed.
    func testPuttingBackAfterAFailureLeavesANewerPlace() async throws {
        serve([film: .init(ticks: 100), cut: .init(ticks: 42)], refusing: [cut])
        JellyfinPlacesStub.server.withLock { server in
            server.onRefusal = { $0.items["aaaa1111"]?.ticks = 900 }
        }
        _ = try? await adapter().clearPlaces(of: film)
        XCTAssertEqual([item(film)?.ticks, item(cut)?.ticks], [900, 42])
    }

    /// Without its version, a new server would look like an old one and a
    /// second version's place would be missed.
    func testAServerThatWontSayItsVersionIsLeftAlone() async throws {
        serve([film: .init(ticks: 100), cut: .init(ticks: 42)], version: "")
        do {
            _ = try await adapter().clearPlaces(of: film)
            XCTFail("There could be another version's place")
        } catch {}
        XCTAssertEqual(writes, [])
    }

    func testUndoLeavesAPlaceMadeSince() async throws {
        serve([film: .init(ticks: 100), cut: .init(ticks: 42)])
        let adapter = adapter()
        let cleared = try await adapter.clearPlaces(of: film)
        JellyfinPlacesStub.server.withLock { $0.items[self.film]?.ticks = 7 }
        try await adapter.restorePlaces(cleared)
        XCTAssertEqual([item(film)?.ticks, item(cut)?.ticks], [7, 42])
    }

    /// Everything the mark changed goes back in one request, so a title is
    /// never left unwatched without its place.
    func testUndoingAWatchedMarkPutsBackEverythingItChanged() async throws {
        serve([
            film: .init(ticks: 100, playCount: 2, lastPlayed: "2026-12-01T10:00:00.1234567Z"),
            cut: .init(ticks: 0, played: true, playCount: 1, lastPlayed: "2025-01-01T10:00:00Z"),
        ])
        let adapter = adapter()
        let before = try await adapter.savedStates(of: film)
        JellyfinPlacesStub.server.withLock { server in
            for id in server.items.keys {
                server.items[id]?.ticks = 0
                server.items[id]?.played = true
                server.items[id]?.playCount += 1
                server.items[id]?.lastPlayed = "2026-12-30T10:00:00Z"
            }
        }
        let isWatched = try await adapter.restoreBeforeWatched(before)
        XCTAssertFalse(isWatched)
        XCTAssertEqual(item(film), .init(ticks: 100, playCount: 2, lastPlayed: "2026-12-01T10:00:00.1234567Z"))
        XCTAssertEqual(item(cut), .init(ticks: 0, played: true, playCount: 1, lastPlayed: "2025-01-01T10:00:00Z"))
        XCTAssertEqual(writes, [film, cut])
    }

    /// Watched to the end somewhere else since, which leaves no place either.
    func testUndoingAWatchedMarkLeavesANewerWatch() async throws {
        serve([film: .init(ticks: 100)], version: "10.11.6")
        let adapter = adapter()
        let before = try await adapter.savedStates(of: film)
        JellyfinPlacesStub.server.withLock { $0.items["aaaa1111"] = .init(ticks: 0, played: true, playCount: 2) }
        let isWatched = try await adapter.restoreBeforeWatched(before)
        XCTAssertTrue(isWatched)
        XCTAssertEqual(writes, [])
    }

    func testUndoingAWatchedMarkLeavesATitleBeingPlayedAgain() async throws {
        serve([film: .init(ticks: 100)], version: "10.11.6")
        let adapter = adapter()
        let before = try await adapter.savedStates(of: film)
        JellyfinPlacesStub.server.withLock { $0.items[self.film] = .init(ticks: 9, played: true, playCount: 1) }
        let isWatched = try await adapter.restoreBeforeWatched(before)
        XCTAssertTrue(isWatched, "Cards are told what it is now")
        XCTAssertEqual(item(film)?.ticks, 9)
        XCTAssertEqual(writes, [])
    }
}

/// A small Jellyfin that keeps user data per item and changes only the
/// fields it's sent.
private final class JellyfinPlacesStub: URLProtocol {
    struct Item: Equatable {
        var ticks: Int64
        var played = false
        var playCount = 0
        var lastPlayed: String?
        var isReadable = true
    }

    struct Server {
        var version = "12.0.0"
        var items: [String: Item] = [:]
        var refusedWrites: Set<String> = []
        var writes: [String] = []
        var onRefusal: (@Sendable (inout Server) -> Void)?
        var losesAnswerTo: String?
        var isDown = false
    }

    static let server = Mutex(Server())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let (status, body) = Self.answer(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func answer(_ request: URLRequest) -> (Int, [String: Any]) {
        let parts = request.url!.path.split(separator: "/").map(String.init)
        return server.withLock { server in
            if server.isDown { return (503, [:]) }
            if parts.first == "System" { return (200, ["Version": server.version]) }
            if parts.count == 2, parts[0] == "Items", server.items[parts[1]] != nil {
                let others = server.items.keys.filter { $0 != parts[1] }.sorted()
                return (200, ["Id": parts[1], "MediaSources": ([parts[1]] + others).map { ["Id": $0] }])
            }
            guard parts.count == 3, parts[0] == "UserItems", parts[2] == "UserData", var item = server.items[parts[1]] else {
                return (404, [:])
            }
            if request.httpMethod == "POST" {
                guard !server.refusedWrites.contains(parts[1]) else {
                    server.onRefusal?(&server)
                    return (500, [:])
                }
                let body = (try? JSONSerialization.jsonObject(with: Self.body(of: request))) as? [String: Any] ?? [:]
                if let ticks = body["PlaybackPositionTicks"] as? NSNumber { item.ticks = ticks.int64Value }
                if let played = body["Played"] as? Bool { item.played = played }
                if let count = body["PlayCount"] as? Int { item.playCount = count }
                if let date = body["LastPlayedDate"] as? String { item.lastPlayed = date }
                server.items[parts[1]] = item
                server.writes.append(parts[1])
                if server.losesAnswerTo == parts[1] {
                    server.losesAnswerTo = nil
                    return (500, [:])
                }
            }
            guard item.isReadable else { return (200, [:]) }
            var state: [String: Any] = ["PlaybackPositionTicks": item.ticks, "Played": item.played, "PlayCount": item.playCount]
            state["LastPlayedDate"] = item.lastPlayed
            return (200, state)
        }
    }

    /// A body arrives as a stream once URLSession has taken the request.
    private static func body(of request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
