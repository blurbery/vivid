import Synchronization
import XCTest
@testable import Vivid

/// Offline viewings sent to a stand-in Silo v2 server that follows Silo's own
/// rules for progress: the newer event keeps its position, a finish that
/// arrives late still counts, and a watched mark on a completed title with a
/// position counts as a rewatch being finished.
@MainActor
final class SiloOfflineProgressTests: XCTestCase {
    private let film = "film-1"
    private let length = 6_000.0

    override func tearDown() {
        SiloProgressStub.reset()
        super.tearDown()
    }

    // MARK: A finish and another device's viewing

    /// Finish offline, start it again elsewhere, then reconnect: the title
    /// stays watched, the newer position stays, and nothing is played twice.
    func testAFinishSyncedAfterANewerViewingKeepsThatPosition() async throws {
        let device = try await device()
        device.watch(film, to: 6_000, of: length, finished: true)
        SiloProgressStub.stream(film, position: 1_800, duration: length, at: Date().addingTimeInterval(3_600))

        await device.flush()

        let row = try XCTUnwrap(SiloProgressStub.row(film))
        XCTAssertTrue(row.completed)
        XCTAssertEqual(row.position, 1_800, "The other device's place")
        XCTAssertEqual(SiloProgressStub.plays, 0, "No rewatch was finished")
        XCTAssertEqual(device.marked, [])
        XCTAssertEqual(device.noted, [film], "Trackers still hear about the watch")
        XCTAssertTrue(device.queue.isEmpty)
        XCTAssertEqual(SiloProgressStub.reads, 1)

        // The mark that used to follow, on the same state.
        SiloProgressStub.mark(film)
        XCTAssertEqual(SiloProgressStub.row(film)?.position, 0)
        XCTAssertEqual(SiloProgressStub.plays, 1)
    }

    /// The other way round: the finish is the newer event, so it wins.
    func testAFinishNewerThanTheOtherViewingClearsItsPosition() async throws {
        let device = try await device()
        SiloProgressStub.stream(film, position: 1_800, duration: length, at: Date().addingTimeInterval(-3_600))
        device.watch(film, to: 6_000, of: length, finished: true)

        await device.flush()

        let row = try XCTUnwrap(SiloProgressStub.row(film))
        XCTAssertTrue(row.completed)
        XCTAssertEqual(row.position, 0)
        XCTAssertEqual(device.noted, [film])
        XCTAssertTrue(device.queue.isEmpty)
    }

    /// Finished offline and started again offline, while the server had the
    /// title watched and another device further on in it.
    func testARestartedViewingDoesNotClearANewerPosition() async throws {
        let device = try await device()
        SiloProgressStub.stream(film, position: 6_000, duration: length, at: Date().addingTimeInterval(-7_200))
        device.watch(film, to: 6_000, of: length, finished: true)
        device.watch(film, to: 600, of: length, finished: false)
        SiloProgressStub.stream(film, position: 1_800, duration: length, at: Date().addingTimeInterval(3_600))

        await device.flush()

        XCTAssertEqual(SiloProgressStub.row(film)?.position, 1_800)
        XCTAssertEqual(SiloProgressStub.plays, 0)
        XCTAssertEqual(device.marked, [])
        XCTAssertEqual(device.noted, [film])
        XCTAssertTrue(device.queue.isEmpty)
    }

    /// The same restart with nothing newer on the server: its own place is
    /// what the server ends up with.
    func testARestartedViewingOfAWatchedTitleKeepsItsOwnPosition() async throws {
        let device = try await device()
        SiloProgressStub.stream(film, position: 6_000, duration: length, at: Date().addingTimeInterval(-7_200))
        device.watch(film, to: 6_000, of: length, finished: true)
        device.watch(film, to: 600, of: length, finished: false)

        await device.flush()

        XCTAssertEqual(SiloProgressStub.row(film)?.completed, true)
        XCTAssertEqual(SiloProgressStub.row(film)?.position, 600)
        XCTAssertTrue(device.queue.isEmpty)
    }

    /// Finished and started again offline, with the server knowing nothing of
    /// either: it ends up with the title watched and the new place in it.
    func testAFinishAndARestartOfflineKeepTheNewPosition() async throws {
        for finish in [6_000.0, 4_800] {
            let device = try await device()
            device.watch(film, to: finish, of: length, finished: true)
            device.watch(film, to: 600, of: length, finished: false)

            await device.flush()

            XCTAssertEqual(SiloProgressStub.row(film)?.completed, true)
            XCTAssertEqual(SiloProgressStub.row(film)?.position, 600)
            XCTAssertEqual(device.marked, [], "A mark would be newer than the stop")
            XCTAssertEqual(device.noted, [film])
            XCTAssertTrue(device.queue.isEmpty)
        }
    }

    /// A queue saved by Vivid 1.0.3, which kept only the later stop and the
    /// watched title.
    func testAQueueFromAnOlderVersionKeepsARestartsPosition() async throws {
        for (position, kept, marked) in [(600.0, 600.0, [String]()), (4_800, 0, [film])] {
            let device = try await device()
            device.state.localProgress[film] = SavedProgress(position: position, duration: length, completed: true, updatedAt: Date())
            device.state.progressQueue = [DownloadEngine.QueuedProgress(
                id: UUID(), mediaItemId: film, position: position, duration: length, updatedAt: Date(), attempts: 0,
                positionSent: nil
            )]

            await device.flush()

            XCTAssertEqual(SiloProgressStub.row(film)?.completed, true)
            XCTAssertEqual(SiloProgressStub.row(film)?.position, kept)
            XCTAssertEqual(device.marked, marked, "Near the credits it may be the finish itself")
            XCTAssertTrue(device.queue.isEmpty)
        }
    }

    /// The same, with another device part way through an unwatched title.
    func testAFinishAndARestartOfflineLeaveANewerPositionAlone() async throws {
        let device = try await device()
        device.watch(film, to: 6_000, of: length, finished: true)
        device.watch(film, to: 600, of: length, finished: false)
        SiloProgressStub.stream(film, position: 1_800, duration: length, at: Date().addingTimeInterval(3_600))

        await device.flush()

        XCTAssertEqual(SiloProgressStub.row(film)?.completed, true)
        XCTAssertEqual(SiloProgressStub.row(film)?.position, 1_800)
        XCTAssertEqual(device.marked, [])
        XCTAssertEqual(device.noted, [film])
        XCTAssertTrue(device.queue.isEmpty)
    }

    /// The server can't save the finish, then takes it but its watched list
    /// can't be read. Neither loses the new place.
    func testARestartWaitsUntilItsFinishIsTaken() async throws {
        let device = try await device()
        device.watch(film, to: 6_000, of: length, finished: true)
        device.watch(film, to: 600, of: length, finished: false)
        SiloProgressStub.setFailures([film: 500])
        for _ in 0..<6 { await device.flush() }
        XCTAssertNil(SiloProgressStub.row(film))
        XCTAssertEqual(device.queue.map(\.position), [600])

        SiloProgressStub.setFailures([:])
        SiloProgressStub.setListStatus(500)
        await device.flush()
        XCTAssertEqual(device.queue.map(\.position), [600])

        SiloProgressStub.setListStatus(200)
        await device.flush()
        XCTAssertEqual(SiloProgressStub.row(film)?.position, 600)
        XCTAssertEqual(SiloProgressStub.row(film)?.completed, true)
        XCTAssertEqual(device.marked, [])
        XCTAssertEqual(device.noted, [film])
        XCTAssertTrue(device.queue.isEmpty)
    }

    // MARK: Marks the server still needs

    /// Vivid counts the credits as the end and Silo's threshold doesn't, so
    /// only the mark can finish the title.
    func testAFinishAtTheCreditsStillSendsItsMark() async throws {
        let device = try await device()
        device.watch(film, to: 4_800, of: length, finished: true)

        await device.flush()

        XCTAssertEqual(device.marked, [film])
        XCTAssertEqual(SiloProgressStub.row(film)?.completed, true)
        XCTAssertEqual(SiloProgressStub.row(film)?.position, 0)
        XCTAssertEqual(SiloProgressStub.plays, 1)
        XCTAssertTrue(device.queue.isEmpty)
    }

    /// A rewatch that reached the credits: the server has the title watched
    /// already, but the position it holds is this viewing's own.
    func testARewatchFinishedAtTheCreditsStillCounts() async throws {
        let device = try await device()
        SiloProgressStub.stream(film, position: 6_000, duration: length, at: Date().addingTimeInterval(-7_200))
        device.watch(film, to: 4_800, of: length, finished: true)

        await device.flush()

        XCTAssertEqual(device.marked, [film])
        XCTAssertEqual(SiloProgressStub.row(film)?.position, 0, "Not left in Continue Watching at the credits")
        XCTAssertEqual(SiloProgressStub.plays, 1)
        XCTAssertTrue(device.queue.isEmpty)
    }

    // MARK: Retries

    /// The mark reached the server and its reply was lost. By the retry the
    /// title has been started again elsewhere.
    func testARetryAfterALostReplySendsNoSecondMark() async throws {
        let device = try await device()
        device.watch(film, to: 4_800, of: length, finished: true)
        device.losesMarkReply = true
        await device.flush()
        XCTAssertEqual(device.queue.first?.positionSent, true)
        XCTAssertEqual(SiloProgressStub.plays, 1)
        SiloProgressStub.stream(film, position: 1_800, duration: length, at: Date().addingTimeInterval(3_600))
        device.losesMarkReply = false

        await device.flush()

        XCTAssertEqual(SiloProgressStub.row(film)?.position, 1_800)
        XCTAssertEqual(SiloProgressStub.plays, 1)
        XCTAssertEqual(device.marked, [film], "Only the first one")
        XCTAssertEqual(device.noted, [film], "The lost one never reached the trackers")
        XCTAssertTrue(device.queue.isEmpty)
    }

    /// With no answer about what the server has, the mark waits: nothing is
    /// cleared there and nothing is forgotten here.
    func testAFailedCheckKeepsTheMarkForLater() async throws {
        let device = try await device()
        let other = "film-2"
        device.watch(film, to: 6_000, of: length, finished: true)
        device.watch(other, to: 6_000, of: length, finished: true)
        device.watch(other, to: 600, of: length, finished: false)
        SiloProgressStub.stream(film, position: 1_800, duration: length, at: Date().addingTimeInterval(3_600))
        SiloProgressStub.setListStatus(500)

        for _ in 0..<6 { await device.flush() }

        XCTAssertEqual(device.marked, [])
        XCTAssertEqual(SiloProgressStub.row(film)?.position, 1_800)
        XCTAssertNil(SiloProgressStub.row(other), "Its stop waits for the earlier finish")
        XCTAssertEqual(Set(device.queue.map(\.mediaItemId)), [film, other])
        XCTAssertEqual(device.queue.first { $0.mediaItemId == film }?.positionSent, true)
        XCTAssertNil(device.queue.first { $0.mediaItemId == other }?.positionSent)

        SiloProgressStub.setListStatus(200)
        await device.flush()
        XCTAssertEqual(SiloProgressStub.row(film)?.position, 1_800)
        XCTAssertEqual(SiloProgressStub.row(other)?.completed, true)
        XCTAssertEqual(SiloProgressStub.row(other)?.position, 600)
        XCTAssertEqual(device.marked, [])
        XCTAssertTrue(device.queue.isEmpty)
    }

    // MARK: How much is read

    /// No mark owed, no read.
    func testAPartWatchedStopReadsNothing() async throws {
        let device = try await device()
        device.watch(film, to: 1_200, of: length, finished: false)
        await device.flush()
        XCTAssertEqual(SiloProgressStub.row(film)?.position, 1_200)
        XCTAssertEqual(SiloProgressStub.reads, 0)
        XCTAssertTrue(device.queue.isEmpty)
    }

    /// Several titles share one read, and the list is followed only until
    /// every title is found or its rows are older than the viewings.
    func testTheReadCoversEveryTitleAndStopsAtOlderRows() async throws {
        let device = try await device()
        for id in ["a", "b", "c"] { device.watch(id, to: 6_000, of: length, finished: true) }
        await device.flush()
        XCTAssertEqual(SiloProgressStub.reads, 1)
        XCTAssertEqual(device.noted, ["a", "b", "c"])

        SiloProgressStub.reset(pageSize: 2)
        for index in 0..<3 {
            SiloProgressStub.stream("newer-\(index)", position: 6_000, duration: length, at: Date().addingTimeInterval(7_200))
        }
        for index in 0..<10 {
            SiloProgressStub.stream("older-\(index)", position: 6_000, duration: length, at: Date().addingTimeInterval(-7_200))
        }
        let event = DownloadEngine.QueuedProgress(
            id: UUID(), mediaItemId: film, position: 4_800, duration: length, updatedAt: Date(), attempts: 0,
            positionSent: true
        )
        let settled = try await device.api.watchedOnServer([event], auth: device.auth)
        XCTAssertTrue(settled.isEmpty)
        XCTAssertEqual(SiloProgressStub.reads, 2, "The second page already reaches older rows")
    }

    /// Emby, Jellyfin and a v1 Silo server get their marks as before, with no
    /// progress read.
    func testOtherServersAreNotAsked() async throws {
        let event = DownloadEngine.QueuedProgress(
            id: UUID(), mediaItemId: film, position: 6_000, duration: length, updatedAt: Date(), attempts: 0,
            positionSent: nil
        )
        for (server, speaksV2) in [("emby:one", true), ("jellyfin:one", true), ("server-a", false)] {
            let device = try await device(server: server)
            SiloProgressStub.setSpeaksV2(speaksV2)
            let settled = try await device.api.watchedOnServer([event], auth: device.auth)
            XCTAssertTrue(settled.isEmpty, server)
            XCTAssertEqual(SiloProgressStub.reads, 0, server)
        }
    }

    /// A watch the server already had is passed on only for the sign-in and
    /// profile that owed it.
    func testAWatchIsNotPassedOnForAnotherProfile() async throws {
        let device = try await device()
        await device.tokens.setProfileId("profile-b")
        do {
            try await device.api.noteServerHasWatch(contentId: film, expectedAuth: device.auth)
            XCTFail("Passed on for another profile")
        } catch HTTPError.requestIdentityChanged {
        }
    }

    // MARK: Failures inside a 200 reply

    /// Silo answers 200 with one title saved, one it doesn't have and one it
    /// couldn't save. Only the missing one uses up its retries.
    func testATitleTheServerCouldNotSaveStaysQueuedUntilItCan() async throws {
        let device = try await device()
        device.watch("saved", to: 1_200, of: length, finished: false)
        device.watch("gone", to: 1_200, of: length, finished: false)
        device.watch(film, to: 1_200, of: length, finished: false)
        SiloProgressStub.setFailures(["gone": 404, film: 500])

        for flush in 1...8 {
            await device.flush()
            XCTAssertEqual(SiloProgressStub.syncs, flush, "One request for each flush")
            XCTAssertEqual(device.queue.map(\.mediaItemId), flush < 5 ? ["gone", film] : [film], "Flush \(flush)")
        }
        XCTAssertNotNil(SiloProgressStub.row("saved"))

        // A later stop replaces the waiting one rather than joining it.
        device.watch(film, to: 2_400, of: length, finished: false)
        XCTAssertEqual(device.queue.count, 1)
        SiloProgressStub.setFailures([:])
        await device.flush()
        XCTAssertEqual(SiloProgressStub.row(film)?.position, 2_400)
        XCTAssertTrue(device.queue.isEmpty)
    }

    func testOnlyATemporaryStatusKeepsAStopPastItsRetries() {
        func survives(_ failure: SyncProgressResult.Failure?) -> Bool {
            let event = DownloadEngine.QueuedProgress(
                id: UUID(), mediaItemId: film, position: 600, duration: length, updatedAt: Date(), attempts: 4,
                positionSent: nil
            )
            let result = SyncProgressResult(mediaItemId: film, status: "error", error: nil, failure: failure)
            return !DownloadEngine.ProgressRules.queueAfterFlush(
                [event], sent: [event], results: [film: result], watchedFailed: [], completed: [], retryLimit: 4
            ).isEmpty
        }
        for status in [408, 429, 500, 502, 503] { XCTAssertTrue(survives(SyncProgressResult.Failure(status: status)), "\(status)") }
        for status in [400, 403, 404, 422] { XCTAssertFalse(survives(SyncProgressResult.Failure(status: status)), "\(status)") }
        XCTAssertFalse(survives(SyncProgressResult.Failure(status: nil)), "An older reply without a status")
        XCTAssertFalse(survives(nil), "v1, Emby and Jellyfin")
    }

    // MARK: Set-up

    /// The device's queue and its sends, through Vivid's own API client.
    @MainActor
    private final class Device {
        let api: VividAPI
        let auth: CapturedOrdinaryRequestAuth
        let tokens: TokenStore
        var state = DownloadStoreFile.empty
        var marked: [String] = []
        var noted: [String] = []
        var losesMarkReply = false
        var queue: [DownloadEngine.QueuedProgress] { state.progressQueue }

        init(api: VividAPI, auth: CapturedOrdinaryRequestAuth, tokens: TokenStore) {
            self.api = api
            self.auth = auth
            self.tokens = tokens
        }

        func watch(_ id: String, to position: Double, of duration: Double, finished: Bool) {
            state.recordOfflineProgress(mediaItemId: id, position: position, duration: duration, completed: finished)
        }

        func flush() async {
            let batch = state.progressQueue
            await DownloadManager.sendProgressQueue(
                batch, completed: DownloadEngine.ProgressRules.watchedWrites(batch, local: state.localProgress),
                isCurrent: { true },
                readQueue: { self.state.progressQueue }, saveQueue: { self.state.progressQueue = $0 },
                watchedOnServer: { try await self.api.watchedOnServer($0, auth: self.auth) },
                finishEarlier: { try await self.api.finishEarlier($0, auth: self.auth) },
                noteWatched: { id, _ in self.noted.append(id) },
                markWatched: { id, _ in
                    self.marked.append(id)
                    SiloProgressStub.mark(id)
                    if self.losesMarkReply { throw URLError(.networkConnectionLost) }
                },
                sendPositions: { try await self.api.syncProgressBatch(items: $0, auth: self.auth) }
            )
        }
    }

    private func device(server: String = "server-a") async throws -> Device {
        SiloProgressStub.reset()
        let name = "SiloOfflineProgressTests." + UUID().uuidString
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        let tokens = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                                defaults: SharedDefaults(suite: suite, standard: suite))
        await tokens.switchActiveServer(serverId: server)
        await tokens.setServerUrl("http://silo-offline-test.invalid")
        await tokens.setProfileId("profile-a")
        await tokens.saveTokens(accessToken: "fake", refreshToken: "dummy")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SiloProgressStub.self]
        let session = URLSession(configuration: configuration)
        addTeardownBlock {
            session.invalidateAndCancel()
            await tokens.clearTokens()
            UserDefaults().removePersistentDomain(forName: name)
        }
        let http = HTTPClient(apiDiscovery: SiloAPIDiscovery(), session: session, tokenStore: tokens)
        let captured = await tokens.captureOrdinaryRequestAuth()
        return Device(api: VividAPI(http: http, tokenStore: tokens), auth: try XCTUnwrap(captured), tokens: tokens)
    }
}

/// Silo v2's progress for one profile. The rules are Silo's own:
/// `SyncProgress` and `ResolveProgressState` (past 90% is completed, with no
/// position), `SetProgressIfNewer`, `LatchCompletion`, and `markWatched`, which
/// skips a completed title unless it has a position.
private final class SiloProgressStub: URLProtocol {
    struct Row {
        var position: Double
        var duration: Double
        var completed: Bool
        /// When the title last changed. Silo compares and lists by it.
        var changed: Date
    }

    private struct Server {
        var rows: [String: Row] = [:]
        var plays = 0
        var reads = 0
        var syncs = 0
        var failures: [String: Int] = [:]
        var listStatus = 200
        var speaksV2 = true
        var pageSize = 200

        mutating func save(_ id: String, position: Double, duration: Double, at date: Date) {
            let finished = duration > 0 && position / duration > 0.9
            if let row = rows[id], date <= row.changed {
                // Another device is newer: its position stays, and a finish
                // still counts.
                if finished { rows[id]?.completed = true }
                return
            }
            rows[id] = Row(position: finished ? 0 : position, duration: duration,
                           completed: finished || rows[id]?.completed == true, changed: date)
        }

        /// `changed` moves to now, as Silo's does.
        mutating func mark(_ id: String) {
            if let row = rows[id], row.completed, row.position <= 0 { return }
            rows[id] = Row(position: 0, duration: rows[id]?.duration ?? 0, completed: true, changed: Date())
            plays += 1
        }
    }

    private static let server = Mutex(Server())

    static var plays: Int { server.withLock { $0.plays } }
    static var reads: Int { server.withLock { $0.reads } }
    static var syncs: Int { server.withLock { $0.syncs } }

    static func row(_ id: String) -> Row? { server.withLock { $0.rows[id] } }
    static func reset(pageSize: Int = 200) {
        server.withLock {
            $0 = Server()
            $0.pageSize = pageSize
        }
    }
    static func setFailures(_ failures: [String: Int]) { server.withLock { $0.failures = failures } }
    static func setListStatus(_ status: Int) { server.withLock { $0.listStatus = status } }
    static func setSpeaksV2(_ speaksV2: Bool) { server.withLock { $0.speaksV2 = speaksV2 } }
    static func mark(_ id: String) { server.withLock { $0.mark(id) } }

    /// A viewing on another device, stopped there at `position`.
    static func stream(_ id: String, position: Double, duration: Double, at date: Date) {
        server.withLock { $0.save(id, position: position, duration: duration, at: date) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let body = Self.body(of: request)
        let (status, reply) = Self.server.withLock { Self.answer(url, body: body, server: &$0) }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func answer(_ url: URL, body: Data, server: inout Server) -> (Int, String) {
        switch url.path {
        case "/api/v2/system/info":
            return server.speaksV2 ? (200, #"{"api_major":2}"#) : (404, "{}")
        case "/api/v2/sync/progress":
            return (200, sync(body, server: &server))
        case "/api/v2/progress":
            server.reads += 1
            guard server.listStatus == 200 else { return (server.listStatus, "{}") }
            return (200, list(url, server: server))
        default:
            return (404, "{}")
        }
    }

    private static func sync(_ body: Data, server: inout Server) -> String {
        server.syncs += 1
        let sent = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let items = sent?["items"] as? [[String: Any]] ?? []
        let results = items.enumerated().map { index, item -> String in
            let id = item["media_item_id"] as? String ?? ""
            if let status = server.failures[id] {
                return """
                {"index":\(index),"media_item_id":"\(id)","status":"failure",
                 "failure":{"type":"about:blank","title":"Failed","status":\(status),"detail":"Failed"}}
                """
            }
            let date = (item["updated_at"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date()
            server.save(id, position: Double(item["position_ms"] as? Int ?? 0) / 1_000,
                        duration: Double(item["duration_ms"] as? Int ?? 0) / 1_000, at: date)
            return #"{"index":\#(index),"media_item_id":"\#(id)","status":"success"}"#
        }
        return #"{"items":[\#(results.joined(separator: ","))],"summary":{}}"#
    }

    /// Completed titles only, newest change first, a page at a time.
    private static func list(_ url: URL, server: Server) -> String {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let rows = server.rows.filter { value("status") != "completed" || $0.value.completed }
            .sorted { ($0.value.changed, $0.key) > ($1.value.changed, $1.key) }
        let start = value("cursor").flatMap(Int.init) ?? 0
        let end = min(start + min(server.pageSize, value("limit").flatMap(Int.init) ?? 50), rows.count)
        let items = rows[start..<end].map { id, row in
            """
            {"media_item_id":"\(id)","position_seconds":\(row.position),"duration_seconds":\(row.duration),
             "completed":\(row.completed),"updated_at":"\(ISO8601DateFormatter().string(from: row.changed))"}
            """
        }
        let more = end < rows.count
        let page = more ? #"{"has_more":true,"next_cursor":"\#(end)"}"# : #"{"has_more":false}"#
        return #"{"items":[\#(items.joined(separator: ","))],"page":\#(page)}"#
    }

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(contentsOf: buffer[0..<count])
        }
        return data
    }
}
