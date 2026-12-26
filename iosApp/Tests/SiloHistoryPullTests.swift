import Synchronization
import XCTest
@testable import Vivid

/// Silo's full history read into a profile's downloads file, from a stand-in
/// server that follows Silo's own rules: a snapshot never changes, a repeated
/// request ID gets the same one from its first page, and a cursor can be used
/// again.
///
/// Every test has its own manager, files, sign-in and server ID. Nothing reads
/// the active server or profile, and nothing goes to a server.
@MainActor
final class SiloHistoryPullTests: XCTestCase {
    private typealias Disk = DownloadEngine.Disk

    /// Saves to the device's files that are counted and can fail.
    private final class Saves: Sendable {
        private let state = Mutex((count: 0, isFull: false))
        var count: Int { state.withLock { $0.count } }
        func setFull(_ full: Bool) { state.withLock { $0.isFull = full } }

        func write(_ data: Data, to url: URL) throws {
            let isFull = state.withLock { state -> Bool in
                state.count += 1
                return state.isFull
            }
            if isFull { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
        }
    }

    /// What a hook leaves for the test to read.
    @MainActor private final class Box<Value> {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    private let saves = Saves()
    private let server = UUID().uuidString
    private var viewer = DownloadScope(serverId: "", profileId: "")
    private var http: HTTPClient!
    private var tokens: TokenStore!
    private var auth: CapturedOrdinaryRequestAuth!
    private var a: DownloadScope { DownloadScope(serverId: server, profileId: "a") }
    private var b: DownloadScope { DownloadScope(serverId: server, profileId: "b") }
    /// Longer than any test, so only a pull that ends saves its pages.
    private let never = Duration.seconds(3_600)

    override func setUp() async throws {
        try await super.setUp()
        SiloHistoryStub.reset()
        let name = "SiloHistoryPullTests." + UUID().uuidString
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        let tokens = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                                defaults: SharedDefaults(suite: suite, standard: suite))
        await tokens.switchActiveServer(serverId: server)
        await tokens.setServerUrl("http://silo-history-test.invalid")
        await tokens.setProfileId("a")
        await tokens.saveTokens(accessToken: "fake", refreshToken: "dummy")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SiloHistoryStub.self]
        let session = URLSession(configuration: configuration)
        addTeardownBlock {
            session.invalidateAndCancel()
            await tokens.clearTokens()
            UserDefaults().removePersistentDomain(forName: name)
        }
        self.tokens = tokens
        http = HTTPClient(apiDiscovery: SiloAPIDiscovery(), session: session, tokenStore: tokens)
        let captured = await tokens.captureOrdinaryRequestAuth()
        auth = try XCTUnwrap(captured)
        viewer = a
    }

    override func tearDown() async throws {
        SiloHistoryStub.reset()
        try? FileManager.default.removeItem(at: Disk.scopeDirectory(a).deletingLastPathComponent())
        try await super.tearDown()
    }

    // MARK: Fixtures

    private func record(_ id: String) -> DownloadRecord {
        DownloadRecord(
            id: id, contentId: id, episodeId: nil, mediaFileId: 1, format: "original", serverStatus: "completed",
            localStatus: .paused, fileSize: 1, bytesDownloaded: 0, registeredAt: Date(timeIntervalSinceReferenceDate: 1_000)
        )
    }

    private func place(_ position: Double) -> SavedProgress {
        SavedProgress(position: position, duration: 5_400, completed: false, updatedAt: Date(timeIntervalSinceReferenceDate: 5))
    }

    /// A profile with one download and a history from last time.
    private func open(_ scope: DownloadScope) async throws -> DownloadManager {
        var state = DownloadStoreFile.empty
        state.records["film"] = record("film")
        state.localProgress = ["film": place(100), "gone-from-server": place(200)]
        try JSONEncoder().encode(state).write(to: Disk.storeFile(scope))
        return await relaunched()
    }

    /// A new launch: only what's in the files is known.
    private func relaunched() async -> DownloadManager {
        let manager = DownloadManager(
            store: DownloadEngine.Store(writeData: { [saves] in try saves.write($0, to: $1) }),
            transfers: DownloadEngine.Transfers(configuration: .ephemeral), activeScope: { [unowned self] in viewer }
        )
        let loaded = await manager.activateScopeIfNeeded()
        XCTAssertTrue(loaded)
        return manager
    }

    private func onDisk(_ scope: DownloadScope) throws -> DownloadStoreFile {
        try JSONDecoder().decode(DownloadStoreFile.self, from: Data(contentsOf: Disk.storeFile(scope)))
    }

    private func pull(_ manager: DownloadManager, saveInterval: Duration) async throws {
        try await manager.pullSiloSnapshot(auth, http: http, tokens: tokens, saveInterval: saveInterval)
    }

    private func finishSaves(of manager: DownloadManager) async {
        await withCheckedContinuation { continuation in manager.enqueueStoreChange { continuation.resume() } }
    }

    /// The pull ends early. The profile keeps the history it had, in memory
    /// and in its file, and `rows` staged rows.
    private func assertCutShort(_ manager: DownloadManager, saveInterval: Duration, rows: Int?, line: UInt = #line) async throws {
        do {
            try await pull(manager, saveInterval: saveInterval)
            XCTFail("The pull should have ended early", line: line)
        } catch {}
        await finishSaves(of: manager)
        for state in [manager.file, try onDisk(a)] {
            // A stage only: no row shows before the whole history does.
            XCTAssertEqual(state.localProgress.keys.sorted(), ["film", "gone-from-server"], line: line)
            XCTAssertEqual(state.progressBootstrap?.items.count, rows, line: line)
        }
    }

    /// The profile has the server's history, all of it and nothing else.
    private func assertWhole(_ manager: DownloadManager, except: Set<String> = [], line: UInt = #line) async throws {
        await finishSaves(of: manager)
        let rows = SiloHistoryStub.rows
        for state in [manager.file, try onDisk(a)] {
            XCTAssertNil(state.progressBootstrap, line: line)
            XCTAssertEqual(Set(state.localProgress.keys), Set(rows.map(\.id)).union(except), line: line)
            for row in rows where !except.contains(row.id) {
                let saved = try XCTUnwrap(state.localProgress[row.id], line: line)
                XCTAssertEqual(saved.position, row.position, line: line)
                XCTAssertEqual(saved.duration, row.duration, line: line)
                XCTAssertEqual(saved.completed, row.completed, line: line)
                XCTAssertEqual(saved.updatedAt.timeIntervalSince1970, Double(row.changed ?? 1_766_000_000), accuracy: 0.001, line: line)
            }
        }
    }

    // MARK: A pull that finishes

    /// The same history whether pages are saved one at a time or not, with
    /// odd titles and with none at all.
    func testTheWholeHistoryReplacesTheSavedOne() async throws {
        for (count, interval) in [(0, never), (1, never), (31, never), (30, never), (31, .zero)] {
            SiloHistoryStub.reset(rows: count)
            let manager = try await open(a)
            try await pull(manager, saveInterval: interval)
            try await assertWhole(manager)
            XCTAssertEqual(SiloHistoryStub.snapshots, 1)
        }
    }

    /// Saving every page wrote every earlier row again each time.
    func testPagesAreNotSavedOneByOne() async throws {
        SiloHistoryStub.reset(rows: 60)
        let manager = try await open(a)
        let before = saves.count
        try await pull(manager, saveInterval: never)
        try await assertWhole(manager)
        XCTAssertEqual(SiloHistoryStub.pages.count, 20)
        XCTAssertLessThanOrEqual(saves.count - before, 3, "The request ID, the whole history, and what changed while it was saved")
    }

    /// Stops watched offline and changes to downloads while pages are only
    /// in memory are saved at once, and the history leaves them alone.
    func testWhatChangesDuringThePullIsKept() async throws {
        for interval in [never, .zero] {
            SiloHistoryStub.reset(rows: 31)
            let manager = try await open(a)
            let seen = Box<[DownloadStoreFile]>([])
            SiloHistoryStub.beforePage { page in
                switch page {
                case 2:
                    manager.recordOfflineProgress(mediaItemId: "film", position: 900, duration: 5_400, completed: false)
                case 5:
                    manager.recordOfflineProgress(mediaItemId: "row-4", position: 5_300, duration: 5_400, completed: true)
                    manager.file.records["added"] = self.record("added")
                    manager.file.records["film"] = nil
                    manager.persist()
                default:
                    break
                }
                if let saved = try? self.onDisk(self.a) { seen.value.append(saved) }
                return .serve
            }
            try await pull(manager, saveInterval: interval)
            try await assertWhole(manager, except: ["film", "row-4"])

            for state in [manager.file, try onDisk(a)] {
                XCTAssertEqual(Array(state.records.keys), ["added"])
                XCTAssertEqual(state.progressQueue.map(\.mediaItemId), ["film", "row-4"])
                XCTAssertEqual(state.localProgress["film"]?.position, 900)
                XCTAssertEqual(state.localProgress["row-4"]?.position, 5_300)
                XCTAssertEqual(state.localProgress["row-4"]?.completed, true)
            }
            XCTAssertEqual(seen.value.count, 11)
            for state in seen.value {
                XCTAssertNotNil(state.localProgress["gone-from-server"], "No page may show before the whole history does")
                XCTAssertNotNil(state.progressBootstrap, "The request ID is saved before anything is asked for")
            }
            XCTAssertEqual(Set(seen.value.map(\.progressBootstrap?.requestId)).count, 1)
        }
    }

    // MARK: A pull that's cut short

    /// The server fails partway. What arrived is saved, and the next pull, in
    /// this launch or a later one, asks only for the rest.
    func testAFailedPullCarriesOnFromItsLastPage() async throws {
        for relaunches in [false, true] {
            for page in [2, 5, 11] {
                SiloHistoryStub.reset(rows: 31)
                var manager = try await open(a)
                SiloHistoryStub.beforePage { $0 == page ? .status(500) : .serve }
                try await assertCutShort(manager, saveInterval: never, rows: (page - 1) * 3)

                SiloHistoryStub.forgetPages()
                SiloHistoryStub.beforePage { _ in .serve }
                if relaunches { manager = await relaunched() }
                try await pull(manager, saveInterval: never)
                try await assertWhole(manager)
                XCTAssertEqual(SiloHistoryStub.pages, Array(page...11))
                XCTAssertEqual(SiloHistoryStub.snapshots, 1)
            }
        }
    }

    /// Vivid is killed while pages are only in memory. The file still has the
    /// request ID, or an earlier page, and the next launch asks from there.
    func testAKilledPullAsksAgainFromWhatWasSaved() async throws {
        for (interval, firstAskedAgain) in [(never, 1), (.zero, 6)] {
            SiloHistoryStub.reset(rows: 31)
            let first = try await open(a)
            let left = Box<Data?>(nil)
            SiloHistoryStub.beforePage { page in
                if page == 6 { left.value = try? Data(contentsOf: Disk.storeFile(self.a)) }
                return .serve
            }
            try await pull(first, saveInterval: interval)
            await finishSaves(of: first)
            // The file as it was then. A pull that saved every page has more.
            try XCTUnwrap(left.value).write(to: Disk.storeFile(a))
            SiloHistoryStub.forgetPages()

            let second = await relaunched()
            try await pull(second, saveInterval: never)
            try await assertWhole(second)
            XCTAssertEqual(SiloHistoryStub.pages.last, 11)
            XCTAssertTrue([firstAskedAgain, 6].contains(SiloHistoryStub.pages.first))
            XCTAssertEqual(SiloHistoryStub.snapshots, 1, "Silo allows only two at once")
        }
    }

    func testACancelledPullKeepsItsPages() async throws {
        SiloHistoryStub.reset(rows: 31)
        let manager = try await open(a)
        let task = Box<Task<Void, Error>?>(nil)
        SiloHistoryStub.beforePage { page in
            if page == 4 { task.value?.cancel() }
            return .serve
        }
        task.value = Task { try await self.assertCutShort(manager, saveInterval: self.never, rows: 9) }
        try await task.value?.value
        SiloHistoryStub.beforePage { _ in .serve }
        try await pull(manager, saveInterval: never)
        try await assertWhole(manager)
        XCTAssertEqual(SiloHistoryStub.snapshots, 1)
    }

    /// A page that repeats a title adds none of its rows. They would make the
    /// good page look like a repeat.
    func testARefusedPageLeavesNothingBehind() async throws {
        for answer in [SiloHistoryStub.Answer.repeatedRow, .repeatedInPage] {
            SiloHistoryStub.reset(rows: 31)
            let manager = try await open(a)
            SiloHistoryStub.beforePage { $0 == 4 ? answer : .serve }
            try await assertCutShort(manager, saveInterval: never, rows: 9)
            SiloHistoryStub.beforePage { _ in .serve }
            try await pull(manager, saveInterval: never)
            try await assertWhole(manager)
        }
    }

    /// Silo has dropped the snapshot, so its pages are no use.
    func testAResetStartsAgain() async throws {
        for status in [404, 409, 413] {
            SiloHistoryStub.reset(rows: 31)
            let manager = try await open(a)
            SiloHistoryStub.beforePage { $0 == 4 ? .status(status) : .serve }
            try await assertCutShort(manager, saveInterval: never, rows: nil)
            SiloHistoryStub.beforePage { _ in .serve }
            try await pull(manager, saveInterval: never)
            try await assertWhole(manager)
            XCTAssertEqual(SiloHistoryStub.snapshots, 2)
        }
    }

    /// Nothing can be saved from the fourth page on. The profile keeps its
    /// old history until there's space for the new one.
    func testAFullDeviceKeepsTheOldHistory() async throws {
        for interval in [never, .zero] {
            SiloHistoryStub.reset(rows: 31)
            let manager = try await open(a)
            SiloHistoryStub.beforePage { page in
                if page == 4 { self.saves.setFull(true) }
                return .serve
            }
            do {
                try await pull(manager, saveInterval: interval)
                XCTFail("Nothing could be saved")
            } catch {}
            await finishSaves(of: manager)
            for state in [manager.file, try onDisk(a)] {
                XCTAssertEqual(state.localProgress.keys.sorted(), ["film", "gone-from-server"])
                XCTAssertNotNil(state.progressBootstrap)
            }
            saves.setFull(false)
            try await pull(manager, saveInterval: interval)
            try await assertWhole(manager)
            XCTAssertEqual(SiloHistoryStub.snapshots, 1)
        }
    }

    /// The other profile opens mid-pull, or everyone signs out. The history
    /// reaches neither the other profile nor half of its own file.
    func testLeavingTheProfileEndsThePull() async throws {
        for signsOut in [false, true] {
            SiloHistoryStub.reset(rows: 31)
            viewer = a
            await tokens.setProfileId("a")
            var other = DownloadStoreFile.empty
            other.records["other"] = record("other")
            other.localProgress = ["other": place(300)]
            try JSONEncoder().encode(other).write(to: Disk.storeFile(b))
            let manager = try await open(a)
            let leaving = Box<Task<Void, Never>?>(nil)
            SiloHistoryStub.beforePage { page in
                if page == 4 {
                    if signsOut {
                        leaving.value = Task { await manager.clearForSignOut(scope: self.a) }
                    } else {
                        self.viewer = self.b
                        leaving.value = Task { _ = await manager.activateScopeIfNeeded() }
                    }
                }
                return .serve
            }
            do {
                try await pull(manager, saveInterval: never)
                XCTFail("The profile was left")
            } catch {}
            await leaving.value?.value
            await finishSaves(of: manager)

            XCTAssertEqual(manager.file.localProgress.keys.sorted(), signsOut ? [] : ["other"])
            XCTAssertNil(manager.file.progressBootstrap)
            XCTAssertEqual(try onDisk(b).localProgress.keys.sorted(), ["other"])
            XCTAssertNil(try onDisk(b).progressBootstrap)
            XCTAssertEqual(try onDisk(a).localProgress.keys.sorted(), ["film", "gone-from-server"])
            XCTAssertNotNil(try onDisk(a).progressBootstrap)

            // Back again: the same snapshot finishes.
            viewer = a
            SiloHistoryStub.beforePage { _ in .serve }
            let back = await relaunched()
            try await pull(back, saveInterval: never)
            try await assertWhole(back)
            XCTAssertEqual(SiloHistoryStub.snapshots, 1)
        }
    }
}

/// Silo v2's history snapshots for one profile, three rows a page.
private final class SiloHistoryStub: URLProtocol {
    struct Row: Sendable {
        let id: String
        let position: Double
        let duration: Double
        let completed: Bool
        /// Seconds since 1970. Nil when the server leaves the time out.
        let changed: Int?
    }

    enum Answer: Sendable {
        case serve, repeatedRow, repeatedInPage
        case status(Int)
    }

    private struct Server {
        var rows: [Row] = []
        var snapshots: [String: String] = [:]
        var pages: [Int] = []
        var hook: (@MainActor @Sendable (Int) -> Answer)?
    }

    private static let server = Mutex(Server())
    private static let pageSize = 3

    static var rows: [Row] { server.withLock { $0.rows } }
    /// The pages asked for, in order, from 1.
    static var pages: [Int] { server.withLock { $0.pages } }
    static var snapshots: Int { server.withLock { $0.snapshots.count } }
    static func forgetPages() { server.withLock { $0.pages = [] } }

    /// Runs on the main actor before a page is answered, while the pull waits.
    static func beforePage(_ hook: @escaping @MainActor @Sendable (Int) -> Answer) {
        server.withLock { $0.hook = hook }
    }

    /// Titles with odd IDs, no length, no time or a place in a watched title
    /// come up among ordinary ones.
    static func reset(rows count: Int = 0) {
        let odd = ["ünï-ço-dé", "with space/and slash", "\u{1F37F}", "UPPER", "upper"]
        let rows = (0..<count).map { index in
            Row(id: index % 6 == 5 && index / 6 < odd.count ? odd[index / 6] : "row-\(index)",
                position: index % 3 == 0 ? 0 : 1_234.5 + Double(index), duration: index % 7 == 6 ? 0 : 2_640.25,
                completed: index % 4 == 0 || index % 5 == 1, changed: index % 8 == 7 ? nil : 1_760_000_000 + index)
        }
        server.withLock {
            $0 = Server()
            $0.rows = rows
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        switch url.path {
        case "/api/v2/system/info":
            reply(200, ["api_major": 2])
        case "/api/v2/account/me":
            reply(200, ["id": "1", "username": "u", "email": "u@example.invalid", "role": "user", "download_allowed": true])
        case "/api/v2/sync/progress/capabilities":
            reply(200, ["state": "available", "allowed": true, "mode": "full_replace", "incremental": false,
                        "installation_id": "inst", "generation": "gen"])
        case "/api/v2/sync/progress/snapshots":
            guard let id = Self.requestID(of: request) else { return reply(400, [:]) }
            let snapshot = Self.server.withLock { server in
                let known = server.snapshots[id] ?? UUID().uuidString
                server.snapshots[id] = known
                return known
            }
            page(1, of: snapshot)
        default:
            let cursor = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "cursor" }?.value
            guard url.path.hasPrefix("/api/v2/sync/progress/snapshots/"), let page = cursor.flatMap(Int.init) else {
                return reply(404, [:])
            }
            self.page(page, of: url.lastPathComponent)
        }
    }

    private func page(_ number: Int, of snapshot: String) {
        let (rows, hook) = Self.server.withLock { server in
            server.pages.append(number)
            return (server.rows, server.hook)
        }
        // The pull is waiting for this answer, so the main actor is free.
        let answer = hook.map { hook in DispatchQueue.main.sync { MainActor.assumeIsolated { hook(number) } } } ?? .serve
        let start = (number - 1) * Self.pageSize
        let end = min(start + Self.pageSize, rows.count)
        var served = Array(rows[start..<end])
        switch answer {
        case .serve: break
        case .status(let status):
            reply(status, [:])
            return
        case .repeatedRow: served[served.count - 1] = rows[0]
        case .repeatedInPage: served[served.count - 1] = served[0]
        }
        let more = end < rows.count
        let items = served.map { row -> [String: Any] in
            var item: [String: Any] = ["media_item_id": row.id, "position_seconds": row.position,
                                       "duration_seconds": row.duration, "completed": row.completed]
            if let changed = row.changed { item["updated_at"] = Self.date(changed) }
            return item
        }
        var paging: [String: Any] = ["has_more": more]
        if more { paging["next_cursor"] = "\(number + 1)" }
        var body: [String: Any] = [
            "snapshot_id": snapshot, "installation_id": "inst", "account_id": "1", "profile_id": "a", "generation": "gen",
            "mode": "full_replace", "captured_at": Self.date(1_766_000_000),
            "expires_at": Self.date(Int(Date().timeIntervalSince1970) + 900), "item_count": rows.count,
            "items": items, "page": paging, "complete": !more
        ]
        if !more { body["completion_token"] = "token" }
        reply(number == 1 ? 201 : 200, body)
    }

    private func reply(_ status: Int, _ body: [String: Any]) {
        guard let url = request.url, let data = try? JSONSerialization.data(withJSONObject: body),
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func date(_ seconds: Int) -> String {
        ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: Double(seconds)))
    }

    private static func requestID(of request: URLRequest) -> String? {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer[0..<count])
            }
        }
        return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["request_id"] as? String
    }
}
