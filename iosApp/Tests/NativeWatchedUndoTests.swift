import Synchronization
import XCTest
@testable import Vivid

/// Undo after Mark as Watched on Jellyfin and Emby puts back exactly what
/// the mark changed, and leaves a title played since alone.
final class NativeWatchedUndoTests: XCTestCase {
    private let film = "aaaa1111"
    private let cut = "bbbb2222"
    private typealias Item = UserDataStub.Item

    override func tearDown() {
        UserDataStub.server.withLock { $0 = .init() }
        super.tearDown()
    }

    private func adapter(host: String = #function) -> JellyfinAdapter {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UserDataStub.self]
        // Each test its own address: the server's version is remembered.
        let name = host.lowercased().filter(\.isLetter).prefix(40)
        return JellyfinAdapter(connection: JellyfinConnection(
            serverURL: "https://\(name).example.test", token: "token", userID: "user", identity: nil,
            sessionOverride: URLSession(configuration: configuration)
        ))
    }

    private func serve(_ items: [String: Item], version: String = "12.0.0") {
        UserDataStub.server.withLock { $0 = .init(version: version, items: items) }
    }

    private func item(_ id: String) -> Item? { UserDataStub.server.withLock { $0.items[id] } }
    private var writes: [String] { UserDataStub.server.withLock { $0.writes } }

    /// What a mark does on the server, to every version.
    private func mark() {
        UserDataStub.server.withLock { server in
            for id in server.items.keys {
                server.items[id]?.ticks = 0
                server.items[id]?.played = true
                server.items[id]?.playCount += 1
                server.items[id]?.lastPlayed = "2026-12-30T10:00:00.1234567Z"
            }
        }
    }

    private func marked(_ adapter: JellyfinAdapter) async throws -> WatchedUndo {
        let before = try await adapter.savedStates(of: film)
        mark()
        let after = try await adapter.savedStates(of: film)
        let auth = CapturedOrdinaryRequestAuth(
            account: RefreshAccountIdentity(serverId: "s", serverURL: "https://s.example.test", credentialGenerationID: UUID()),
            credentialOwner: .persistentServer(serverId: "s"), accessToken: nil, profileId: "me", profileToken: nil
        )
        return try XCTUnwrap(WatchedUndo(contentId: film, auth: auth, before: before, marked: after))
    }

    /// Everything goes back in one request for each version, so a title is
    /// never left unwatched without its place.
    func testEveryVersionGetsBackWhatTheMarkChanged() async throws {
        let items: [String: Item] = [
            film: .init(ticks: 6_000_000_001, playCount: 2, lastPlayed: "2026-12-01T10:00:00.1234567Z"),
            cut: .init(ticks: 42, lastPlayed: "2025-01-01T10:00:00Z"),
        ]
        serve(items)
        let adapter = adapter()
        let now = try await adapter.restore(marked(adapter))
        XCTAssertFalse(now.played)
        XCTAssertEqual([item(film), item(cut)], [items[film], items[cut]], "To the tick")
        XCTAssertEqual(writes, [film, cut])
    }

    /// An older server keeps one place for the whole title.
    func testAnOlderServerIsAskedOnlyAboutTheTitle() async throws {
        serve([film: .init(ticks: 100), cut: .init(ticks: 42)], version: "10.11.6")
        let states = try await adapter().savedStates(of: film)
        XCTAssertEqual(states.map(\.itemID), [film])
    }

    /// Watched to the end somewhere else since, once with the count the mark
    /// gave it, which the old check took for the mark itself.
    func testANewerWatchStays() async throws {
        for newer in [Item(ticks: 0, played: true, playCount: 2, lastPlayed: "2026-12-30T10:00:00.1234567Z"),
                      Item(ticks: 0, played: true, playCount: 1, lastPlayed: "2026-12-30T10:00:09Z"),
                      Item(ticks: 9, played: true, playCount: 1, lastPlayed: "2026-12-30T10:00:00.1234567Z"),
                      // Marked unwatched there, which isn't this Undo's work.
                      Item(ticks: 0)] {
            serve([film: .init(ticks: 100)], version: "10.11.6")
            let adapter = adapter()
            let undo = try await marked(adapter)
            UserDataStub.server.withLock { $0.items[self.film] = newer }
            let now = try await adapter.restore(undo)
            XCTAssertEqual(now.played, newer.played, "Cards are told what it is now")
            XCTAssertEqual(item(film), newer)
            XCTAssertEqual(writes, [])
        }
    }

    /// The first version was put back before the connection went.
    func testASecondTryFinishesTheRest() async throws {
        serve([film: .init(ticks: 100), cut: .init(ticks: 42)])
        let adapter = adapter()
        let undo = try await marked(adapter)
        UserDataStub.server.withLock { $0.refusedWrites = ["bbbb2222"] }
        do {
            _ = try await adapter.restore(undo)
            XCTFail("One version isn't back")
        } catch {
            XCTAssertEqual((error as? PartlyUndone)?.state.played, false, "The title itself is")
        }
        UserDataStub.server.withLock { $0.refusedWrites = [] }
        let now = try await adapter.restore(undo)
        XCTAssertFalse(now.played)
        XCTAssertEqual([item(film)?.ticks, item(cut)?.ticks], [100, 42])
    }

    /// The first try never reached the server, and the title was marked
    /// unwatched on another device before the second.
    func testASecondTryLeavesAChangeMadeSinceTheFirstFailed() async throws {
        serve([film: .init(ticks: 100)], version: "10.11.6")
        let adapter = adapter()
        let undo = try await marked(adapter)
        UserDataStub.server.withLock { $0.refusedWrites = [self.film] }
        do {
            _ = try await adapter.restore(undo)
            XCTFail("The server refused it")
        } catch {}
        UserDataStub.server.withLock {
            $0.refusedWrites = []
            $0.items[self.film] = .init(ticks: 0, playCount: 1)
        }
        let now = try await adapter.restore(undo)
        XCTAssertFalse(now.played)
        XCTAssertEqual(item(film), .init(ticks: 0, playCount: 1))
    }

    /// Its place was cleared on another device after the first try had put it
    /// back.
    func testASecondTryLeavesAVersionAlreadyPutBack() async throws {
        serve([film: .init(ticks: 100), cut: .init(ticks: 42)])
        let adapter = adapter()
        let undo = try await marked(adapter)
        UserDataStub.server.withLock { $0.refusedWrites = ["bbbb2222"] }
        _ = try? await adapter.restore(undo)
        XCTAssertEqual(item(film)?.ticks, 100)
        UserDataStub.server.withLock {
            $0.refusedWrites = []
            $0.items[self.film] = .init(ticks: 0)
        }
        _ = try await adapter.restore(undo)
        XCTAssertEqual([item(film)?.ticks, item(cut)?.ticks], [0, 42])
    }

    /// Another version was marked unwatched elsewhere since: putting the
    /// first one back says nothing about it.
    func testAnotherVersionsNewerChangeStays() async throws {
        serve([film: .init(ticks: 100), cut: .init(ticks: 42)])
        let adapter = adapter()
        let undo = try await marked(adapter)
        UserDataStub.server.withLock { $0.items["bbbb2222"] = .init(ticks: 0, playCount: 5) }
        _ = try await adapter.restore(undo)
        XCTAssertEqual(item(film)?.ticks, 100)
        XCTAssertEqual(item(cut), .init(ticks: 0, playCount: 5))
        XCTAssertEqual(writes, [film])
    }

    func testAServerThatWontSayItsVersionGetsNoUndo() async throws {
        serve([film: .init(ticks: 100), cut: .init(ticks: 42)], version: "")
        do {
            _ = try await adapter().savedStates(of: film)
            XCTFail("There could be another version's place")
        } catch {}
    }

    func testEmbysStateIsReadFromTheTitle() async throws {
        serve([film: .init(ticks: 600_000_000, playCount: 3, lastPlayed: "2026-12-01T10:00:00Z")])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UserDataStub.self]
        let emby = EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://emby.example.test", token: nil, userID: "user", identity: nil,
            sessionOverride: URLSession(configuration: configuration)
        ))
        let state = try await emby.savedState(of: film)
        XCTAssertEqual(state, SavedWatchState(itemID: film, position: 60, duration: 7_200, played: false, playCount: 3,
                                              changedAt: "2026-12-01T10:00:00Z"))
    }
}

/// A small server that keeps user data per item and changes only the fields
/// it's sent.
private final class UserDataStub: URLProtocol {
    struct Item: Equatable {
        var ticks: Int64
        var played = false
        var playCount = 0
        var lastPlayed: String?
    }

    struct Server {
        var version = "12.0.0"
        var items: [String: Item] = [:]
        var refusedWrites: Set<String> = []
        var writes: [String] = []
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

    private static func state(_ item: Item) -> [String: Any] {
        var state: [String: Any] = ["PlaybackPositionTicks": item.ticks, "Played": item.played, "PlayCount": item.playCount]
        state["LastPlayedDate"] = item.lastPlayed
        return state
    }

    private static func answer(_ request: URLRequest) -> (Int, [String: Any]) {
        let parts = request.url!.path.split(separator: "/").map(String.init)
        return server.withLock { server in
            if parts.first == "System" { return (200, ["Version": server.version]) }
            if parts.first == "emby" || parts.contains("Users"), let item = server.items[parts.last ?? ""] {
                return (200, ["Id": parts.last ?? "", "RunTimeTicks": 72_000_000_000, "UserData": state(item)])
            }
            if parts.count == 2, parts[0] == "Items", server.items[parts[1]] != nil {
                let others = server.items.keys.filter { $0 != parts[1] }.sorted()
                return (200, ["Id": parts[1], "MediaSources": ([parts[1]] + others).map { ["Id": $0] }])
            }
            guard parts.count == 3, parts[0] == "UserItems", parts[2] == "UserData", var item = server.items[parts[1]] else {
                return (404, [:])
            }
            if request.httpMethod == "POST" {
                guard !server.refusedWrites.contains(parts[1]) else { return (500, [:]) }
                let body = (try? JSONSerialization.jsonObject(with: Self.body(of: request))) as? [String: Any] ?? [:]
                if let ticks = body["PlaybackPositionTicks"] as? NSNumber { item.ticks = ticks.int64Value }
                if let played = body["Played"] as? Bool { item.played = played }
                if let count = body["PlayCount"] as? Int { item.playCount = count }
                if let date = body["LastPlayedDate"] as? String { item.lastPlayed = date }
                server.items[parts[1]] = item
                server.writes.append(parts[1])
            }
            return (200, state(item))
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
