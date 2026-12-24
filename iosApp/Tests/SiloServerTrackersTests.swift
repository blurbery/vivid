import Security
import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A Silo server's own tracker sync, as Vivid reads and sets it up, and the
/// watchlist reads tracker sync compares against.
@MainActor
final class SiloServerTrackersTests: XCTestCase {
    private var tokenStore: TokenStore?

    func testIdleTrackerWakesOnConnectionAndStopsOnCancellation() async {
        let wakeup = TrackerSyncWakeup()
        let scene = Task { @MainActor in
            // This actor cannot deliver the connection until wait suspends.
            Task { @MainActor in wakeup.wake() }
            await wakeup.wait(connected: false)
            return !Task.isCancelled
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            scene.cancel()
        }
        let resumed = await scene.value
        timeout.cancel()
        XCTAssertTrue(resumed)

        let cancelled = Task { @MainActor in await wakeup.wait(connected: false) }
        cancelled.cancel()
        await cancelled.value
    }

    // MARK: - Reading the server

    func testReadsWhichTrackersTheProfileHasConnectedOnTheServer() async throws {
        let http = await makeClient(serverID: "server-a")
        TrackerWireStub.configure { request in
            switch request.url!.path {
            case "/api/v2/system/info": return (200, [:], #"{"api_major":2}"#)
            case "/api/v2/watch-providers":
                return (200, [:], #"{"items":[{"key":"mdblist","display_name":"MDBList"},{"key":"simkl","display_name":"Simkl"},{"key":"letterboxd","display_name":"Letterboxd"}]}"#)
            case "/api/v2/watch-providers/mdblist/connection": return (200, [:], #"{"provider":"mdblist","connected":true}"#)
            case "/api/v2/watch-providers/simkl/connection": return (200, [:], #"{"provider":"simkl","connected":false}"#)
            default: return (500, [:], "{}")
            }
        }
        let trackers = SiloServerTrackers(http: http)
        let auth = try await capturedAuth()

        try await trackers.refresh(scope: "scope", auth: auth)

        XCTAssertTrue(trackers.offers(.mdblist, scope: "scope"))
        XCTAssertTrue(trackers.isConnected(.mdblist, scope: "scope"))
        XCTAssertTrue(trackers.offers(.simkl, scope: "scope"))
        XCTAssertFalse(trackers.isConnected(.simkl, scope: "scope"))
        XCTAssertFalse(trackers.offers(.trakt, scope: "scope"))
        XCTAssertFalse(trackers.isConnected(.mdblist, scope: "another scope"))
        let reads = TrackerWireStub.requests().filter { $0.request.url!.path.hasPrefix("/api/v2/watch-providers") }
        XCTAssertEqual(reads.count, 3, "Only the offered trackers Vivid syncs are read")
        XCTAssertTrue(reads.allSatisfy { $0.request.value(forHTTPHeaderField: "X-Profile-Id") == "profile-a" })
    }

    /// An older Silo server has no tracker routes, so Vivid's own sync carries on.
    func testServerWithoutTrackerRoutesLeavesVividsOwnSync() async throws {
        let http = await makeClient(serverID: "server-a")
        TrackerWireStub.configure { request in
            request.url!.path == "/api/v2/system/info" ? (200, [:], #"{"api_major":2}"#) : (404, [:], "{}")
        }
        let trackers = SiloServerTrackers(http: http)

        let snapshot = try await trackers.refresh(scope: "scope", auth: try await capturedAuth())

        XCTAssertTrue(snapshot.offered.isEmpty)
        XCTAssertFalse(trackers.isConnected(.mdblist, scope: "scope"))
    }

    /// A server that doesn't answer may own the sync, so the caller is told
    /// rather than left to sync alongside it.
    func testUnansweredCheckThrows() async throws {
        let http = await makeClient(serverID: "server-a")
        TrackerWireStub.configure { request in
            request.url!.path == "/api/v2/system/info" ? (200, [:], #"{"api_major":2}"#) : (503, [:], "{}")
        }
        let trackers = SiloServerTrackers(http: http)
        let auth = try await capturedAuth()

        do {
            try await trackers.refresh(scope: "scope", auth: auth)
            XCTFail("A server that didn't answer must not read as offering nothing")
        } catch ServerTrackerFailure.unavailable {
        }
    }

    /// An expired session says nothing about what the server syncs, so it
    /// must not read as a server without trackers.
    func testExpiredSessionIsNotReadAsNoTrackers() async throws {
        let http = await makeClient(serverID: "server-a")
        TrackerWireStub.configure { request in
            request.url!.path == "/api/v2/system/info" ? (200, [:], #"{"api_major":2}"#) : (401, [:], "{}")
        }
        let trackers = SiloServerTrackers(http: http)

        do {
            try await trackers.refresh(scope: "scope", auth: try await capturedAuth())
            XCTFail("A 401 must not read as a server that offers nothing")
        } catch ServerTrackerFailure.unavailable {
        }
        XCTAssertNil(trackers.snapshots["scope"])
    }

    /// An answer asked for one sign-in is never kept once the account has
    /// moved to another server.
    func testAnswerForAnEarlierSignInIsNotKept() async throws {
        let http = await makeClient(serverID: "server-a")
        TrackerWireStub.configure { request in
            switch request.url!.path {
            case "/api/v2/system/info": return (200, [:], #"{"api_major":2}"#)
            case "/api/v2/watch-providers": return (200, [:], #"{"items":[{"key":"mdblist"}]}"#)
            default: return (200, [:], #"{"connected":true}"#)
            }
        }
        let trackers = SiloServerTrackers(http: http)
        let silo = try await capturedAuth()
        await tokenStore?.switchActiveServer(serverId: "emby:server-b")

        do {
            try await trackers.refresh(scope: "silo scope", auth: silo)
            XCTFail("An answer for an earlier sign-in must not be kept")
        } catch is CancellationError {
        }
        XCTAssertNil(trackers.snapshots["silo scope"])
    }

    // MARK: - Connecting on the server

    func testExpiredSessionIsNotBlamedOnTheKey() async throws {
        let http = await makeClient(serverID: "server-a")
        TrackerWireStub.configure { request in
            request.url!.path == "/api/v2/system/info" ? (200, [:], #"{"api_major":2}"#) : (401, [:], "{}")
        }
        let trackers = SiloServerTrackers(http: http)

        do {
            try await trackers.connect(.mdblist, apiKey: "key-a", scope: "scope", auth: try await capturedAuth())
            XCTFail("An expired session must not read as connected")
        } catch ServerTrackerFailure.unavailable {
        }
    }

    /// The server took the key, so the connection shows even when the
    /// requests after it get no answer.
    func testConnectionShowsWhenTheRequestsAfterItFail() async throws {
        let http = await makeClient(serverID: "server-a")
        TrackerWireStub.configure { request in
            switch (request.httpMethod!, request.url!.path) {
            case (_, "/api/v2/system/info"): return (200, [:], #"{"api_major":2}"#)
            case ("POST", "/api/v2/watch-providers/mdblist/auth/api-key"): return (200, [:], #"{"connected":true}"#)
            default: throw URLError(.timedOut)
            }
        }
        let trackers = SiloServerTrackers(http: http)

        do {
            try await trackers.connect(.mdblist, apiKey: "key-a", scope: "scope", auth: try await capturedAuth())
            XCTFail("Choices the server never got must be reported")
        } catch ServerTrackerFailure.settingsNotApplied {
        }
        XCTAssertTrue(trackers.isConnected(.mdblist, scope: "scope"))
    }

    func testServerSignInPollingReadsEachAnswer() async throws {
        let http = await makeClient(serverID: "server-a")
        let replies = LockedValue([409, 429, 410, 403])
        TrackerWireStub.configure { request in
            switch (request.httpMethod!, request.url!.path) {
            case (_, "/api/v2/system/info"): return (200, [:], #"{"api_major":2}"#)
            case ("POST", "/api/v2/watch-providers/simkl/auth/device-code"):
                return (200, [:], #"{"id":"11111111-1111-4111-8111-111111111111","provider":"simkl","user_code":"ABCD","verification_url":"HTTPS://simkl.com/pin","interval_seconds":5,"expires_at":"2026-12-21T01:00:00.000Z"}"#)
            case ("POST", "/api/v2/watch-providers/simkl/auth/poll"):
                return (replies.update { $0.removeFirst() }, [:], "{}")
            default: return (500, [:], "{}")
            }
        }
        let trackers = SiloServerTrackers(http: http)
        let auth = try await capturedAuth()

        let code = try await trackers.startSignIn(.simkl, auth: auth)
        XCTAssertEqual(code.userCode, "ABCD")
        XCTAssertEqual(code.interval, 5)
        var results: [SiloServerTrackers.PollResult] = []
        for _ in 0..<4 { results.append(try await trackers.poll(.simkl, signIn: code, scope: "scope", auth: auth)) }
        XCTAssertEqual(results, [.pending, .slowDown, .expired, .declined])
        let poll = try XCTUnwrap(TrackerWireStub.requests().first { $0.request.url!.path.hasSuffix("/auth/poll") })
        XCTAssertEqual(try json(poll.body)["auth_session_id"] as? String, "11111111-1111-4111-8111-111111111111")
    }

    /// The server confirmed the removal, so the page shows it gone even if
    /// the check after it gets no answer.
    func testDisconnectShowsEvenWhenTheCheckAfterFails() async throws {
        let http = await makeClient(serverID: "server-a")
        let removed = LockedValue(false)
        TrackerWireStub.configure { request in
            switch (request.httpMethod!, request.url!.path) {
            case (_, "/api/v2/system/info"): return (200, [:], #"{"api_major":2}"#)
            case ("DELETE", "/api/v2/watch-providers/mdblist/connection"):
                removed.update { $0 = true }
                return (204, [:], "")
            case ("GET", "/api/v2/watch-providers"):
                return removed.update { $0 } ? (503, [:], "{}") : (200, [:], #"{"items":[{"key":"mdblist"}]}"#)
            case ("GET", "/api/v2/watch-providers/mdblist/connection"): return (200, [:], #"{"connected":true}"#)
            default: return (500, [:], "{}")
            }
        }
        let trackers = SiloServerTrackers(http: http)
        let auth = try await capturedAuth()
        try await trackers.refresh(scope: "scope", auth: auth)
        XCTAssertTrue(trackers.isConnected(.mdblist, scope: "scope"))

        try await trackers.disconnect(.mdblist, scope: "scope", auth: auth)

        XCTAssertFalse(trackers.isConnected(.mdblist, scope: "scope"))
    }

    /// The server keeps its own schedule, so a connection it keeps says
    /// when it last synced, or that its last sync failed.
    func testStatusSaysWhenTheServerLastSynced() async throws {
        let http = await makeClient(serverID: "server-a")
        TrackerWireStub.configure { request in
            switch request.url!.path {
            case "/api/v2/system/info": return (200, [:], #"{"api_major":2}"#)
            case "/api/v2/watch-providers": return (200, [:], #"{"items":[{"key":"mdblist"},{"key":"simkl"},{"key":"trakt"}]}"#)
            case "/api/v2/watch-providers/mdblist/connection":
                return (200, [:], #"{"connected":true,"last_inbound_sync_at":"2026-12-21T01:00:00.000Z","last_watchlist_sync_at":"2026-12-21T01:50:00.000Z"}"#)
            case "/api/v2/watch-providers/simkl/connection":
                return (200, [:], #"{"connected":true,"last_watchlist_sync_at":"2026-12-21T01:50:00.000Z","last_error":"rate limited"}"#)
            default: return (200, [:], #"{"connected":true}"#)
            }
        }
        let trackers = SiloServerTrackers(http: http)
        try await trackers.refresh(scope: "scope", auth: try await capturedAuth())
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-21T02:00:00Z"))

        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        let when = formatter.localizedString(
            for: try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-21T01:50:00Z")), relativeTo: now)
        XCTAssertEqual(when, formatter.localizedString(fromTimeInterval: -600), "Ten minutes before now")
        XCTAssertEqual(trackers.status(.mdblist, scope: "scope", now: now), String(localized: "Last synced \(when)"),
                       "The newest of the server's sync times")
        XCTAssertEqual(trackers.status(.simkl, scope: "scope", now: now),
                       String(localized: "Your server couldn’t finish its last sync. It will try again."))
        XCTAssertEqual(trackers.status(.trakt, scope: "scope", now: now),
                       String(localized: "Your server syncs this for the profile."), "No sync yet")
    }

    /// Silo dates resume points and favourites apart from history and the
    /// watchlist, and a sync of any of them counts.
    func testStatusCountsProgressAndFavouritesSyncs() async throws {
        let http = await makeClient(serverID: "server-a")
        TrackerWireStub.configure { request in
            switch request.url!.path {
            case "/api/v2/system/info": return (200, [:], #"{"api_major":2}"#)
            case "/api/v2/watch-providers": return (200, [:], #"{"items":[{"key":"mdblist"},{"key":"simkl"},{"key":"trakt"}]}"#)
            case "/api/v2/watch-providers/mdblist/connection":
                return (200, [:], #"{"connected":true,"last_inbound_sync_at":"2026-12-20T01:00:00.000Z","last_progress_sync_at":"2026-12-21T01:50:00.000Z"}"#)
            case "/api/v2/watch-providers/simkl/connection":
                return (200, [:], #"{"connected":true,"last_favorites_sync_at":"2026-12-21T01:50:00.000Z","last_scrobble_error_at":"2026-12-21T01:59:00.000Z"}"#)
            default:
                return (200, [:], #"{"connected":true,"last_progress_sync_at":"2026-12-21T01:50:00.000Z","last_error":"rate limited"}"#)
            }
        }
        let trackers = SiloServerTrackers(http: http)
        try await trackers.refresh(scope: "scope", auth: try await capturedAuth())
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-21T02:00:00Z"))
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        let when = formatter.localizedString(fromTimeInterval: -600)

        XCTAssertEqual(trackers.status(.mdblist, scope: "scope", now: now), String(localized: "Last synced \(when)"))
        XCTAssertEqual(trackers.status(.simkl, scope: "scope", now: now), String(localized: "Last synced \(when)"),
                       "A scrobble error's date isn't a sync")
        XCTAssertEqual(trackers.status(.trakt, scope: "scope", now: now),
                       String(localized: "Your server couldn’t finish its last sync. It will try again."))
    }

    func testConnectingOnTheServerSetsVividsSyncChoices() async throws {
        let http = await makeClient(serverID: "server-a")
        TrackerWireStub.configure { request in
            switch (request.httpMethod!, request.url!.path) {
            case (_, "/api/v2/system/info"): return (200, [:], #"{"api_major":2}"#)
            case ("POST", "/api/v2/watch-providers/mdblist/auth/api-key"): return (200, [:], #"{"connected":true}"#)
            case ("GET", "/api/v2/watch-providers/mdblist/connection/settings"): return (200, ["ETag": #""v1""#], "{}")
            case ("PATCH", "/api/v2/watch-providers/mdblist/connection"): return (200, ["ETag": #""v2""#], "{}")
            case ("GET", "/api/v2/watch-providers"): return (200, [:], #"{"items":[{"key":"mdblist"}]}"#)
            case ("GET", "/api/v2/watch-providers/mdblist/connection"): return (200, [:], #"{"connected":true}"#)
            default: return (500, [:], "{}")
            }
        }
        let trackers = SiloServerTrackers(http: http)

        try await trackers.connect(.mdblist, apiKey: "key-a", scope: "scope", auth: try await capturedAuth())

        let sent = TrackerWireStub.requests()
        let connect = try XCTUnwrap(sent.first { $0.request.url!.path.hasSuffix("/auth/api-key") })
        XCTAssertEqual(try json(connect.body)["api_key"] as? String, "key-a")
        let patch = try XCTUnwrap(sent.first { $0.request.httpMethod == "PATCH" })
        XCTAssertEqual(patch.request.value(forHTTPHeaderField: "If-Match"), #""v1""#)
        let choices = try json(patch.body)
        XCTAssertEqual(choices["import_watchlist_enabled"] as? Bool, true)
        XCTAssertEqual(choices["export_watchlist_enabled"] as? Bool, true)
        XCTAssertEqual(choices["sync_watchlist_removals_enabled"] as? Bool, true)
        XCTAssertEqual(choices["export_watched_enabled"] as? Bool, true)
        XCTAssertEqual(choices["import_watched_enabled"] as? Bool, false)
        XCTAssertEqual(choices["import_progress_enabled"] as? Bool, false)
        XCTAssertTrue(trackers.isConnected(.mdblist, scope: "scope"))
    }

    /// The connection stands even when the server keeps its own defaults.
    func testConnectionStaysWhenTheServerRefusesTheChoices() async throws {
        let http = await makeClient(serverID: "server-a")
        TrackerWireStub.configure { request in
            switch (request.httpMethod!, request.url!.path) {
            case (_, "/api/v2/system/info"): return (200, [:], #"{"api_major":2}"#)
            case ("POST", "/api/v2/watch-providers/mdblist/auth/api-key"): return (200, [:], #"{"connected":true}"#)
            case ("GET", "/api/v2/watch-providers/mdblist/connection/settings"): return (200, ["ETag": #""v1""#], "{}")
            case ("PATCH", _): return (412, [:], "{}")
            case ("GET", "/api/v2/watch-providers"): return (200, [:], #"{"items":[{"key":"mdblist"}]}"#)
            case ("GET", "/api/v2/watch-providers/mdblist/connection"): return (200, [:], #"{"connected":true}"#)
            default: return (500, [:], "{}")
            }
        }
        let trackers = SiloServerTrackers(http: http)

        do {
            try await trackers.connect(.mdblist, apiKey: "key-a", scope: "scope", auth: try await capturedAuth())
            XCTFail("Choices the server refused must be reported")
        } catch ServerTrackerFailure.settingsNotApplied {
        }
        XCTAssertTrue(trackers.isConnected(.mdblist, scope: "scope"))
    }

    func testRefusedKeyIsReportedAsRefused() async throws {
        let http = await makeClient(serverID: "server-a")
        TrackerWireStub.configure { request in
            request.url!.path == "/api/v2/system/info" ? (200, [:], #"{"api_major":2}"#) : (422, [:], "{}")
        }
        let trackers = SiloServerTrackers(http: http)

        do {
            try await trackers.connect(.mdblist, apiKey: "bad", scope: "scope", auth: try await capturedAuth())
            XCTFail("A refused key must not read as connected")
        } catch ServerTrackerFailure.refused {
        }
        XCTAssertFalse(TrackerWireStub.requests().contains { $0.request.httpMethod == "PATCH" })
    }

    // MARK: - The whole watchlist

    /// A fully watched series stays on Silo's watchlist but out of its
    /// listing, so sync asks about it rather than adding it again.
    func testHiddenSiloWatchlistEntriesAreFound() async throws {
        let http = await makeClient(serverID: "server-a")
        TrackerWireStub.configure { request in
            switch request.url!.path {
            case "/api/v2/system/info": return (200, [:], #"{"api_major":2}"#)
            case "/api/v2/watchlist/series-b": return (200, [:], #"{"item_id":"series-b","added_at":"2026-12-01T00:00:00.000Z"}"#)
            default: return (404, [:], #"{"type":"not_found","status":404}"#)
            }
        }
        let auth = try await capturedAuth()

        let entries = try await SyncWatchlistEntries.complete(
            listed: ["movie-a"], alsoCheck: ["movie-a", "series-b", "movie-c"],
            auth: auth, identity: identity(auth), http: http, validate: {})

        XCTAssertEqual(entries, ["movie-a", "series-b"])
        let asked = TrackerWireStub.requests().map { $0.request.url!.path }.filter { $0.contains("/watchlist/") }
        XCTAssertEqual(Set(asked), ["/api/v2/watchlist/series-b", "/api/v2/watchlist/movie-c"])
    }

    /// On Emby and Jellyfin the list is Vivid's own, so a title the read
    /// missed is removed only once it's off that list. Nothing is asked.
    func testOtherServersMissingTitlesAreCheckedAgainstVividsOwnList() async throws {
        let suite = "SiloServerTrackersTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for (provider, server) in [(MediaServerProvider.emby, "emby:server-a"), (.jellyfin, "jellyfin:server-a")] {
            let http = await makeClient(serverID: server)
            TrackerWireStub.configure { _ in (500, [:], "{}") }
            let auth = try await capturedAuth()
            let tokens = try XCTUnwrap(tokenStore)
            // The list belongs to the server's user, not Vivid's profile.
            let prefix = try XCTUnwrap(ProviderWatchlistStore.storagePrefix(
                provider: provider, serverID: server, userID: "server-user"))
            for id in ["a", "skipped", "never-synced", "taken-off"] {
                ProviderWatchlistStore.set(id, present: true, prefix: prefix, defaults: defaults)
            }
            // Taken off after its page was read.
            ProviderWatchlistStore.set("taken-off", present: false, prefix: prefix, defaults: defaults)

            let entries = try await SyncWatchlistEntries.complete(
                listed: ["a", "taken-off", "listed-under-another-id"], alsoCheck: ["a", "skipped", "removed"], auth: auth, identity: identity(auth),
                http: http, tokenStore: tokens, defaults: defaults, validate: {})

            XCTAssertEqual(entries, ["a", "skipped", "listed-under-another-id"])
            XCTAssertTrue(TrackerWireStub.requests().isEmpty)

            // Without the user the list can't be read, so the pass stops.
            await tokens.switchActiveServer(serverId: "another-server")
            do {
                _ = try await SyncWatchlistEntries.complete(
                    listed: ["a"], alsoCheck: ["skipped"], auth: auth, identity: identity(auth),
                    http: http, tokenStore: tokens, defaults: defaults, validate: {})
                XCTFail("A list that can't be checked must not report removals")
            } catch is CancellationError {}
        }
    }

    // MARK: - Helpers

    private func capturedAuth() async throws -> CapturedOrdinaryRequestAuth {
        let tokens = try XCTUnwrap(tokenStore)
        let auth = await tokens.captureOrdinaryRequestAuth()
        return try XCTUnwrap(auth)
    }

    private func identity(_ auth: CapturedOrdinaryRequestAuth) -> HTTPRequestIdentity {
        HTTPRequestIdentity(serverId: auth.account.serverId, serverURL: auth.account.serverURL,
                            profileId: auth.profileId ?? "", clientFamily: "apple",
                            credentialGenerationID: auth.account.credentialGenerationID)
    }

    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func makeClient(serverID: String) async -> HTTPClient {
        let name = "SiloServerTrackersTests." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        let tokens = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                                defaults: SharedDefaults(suite: suite, standard: suite))
        await tokens.switchActiveServer(serverId: serverID)
        await tokens.setServerUrl("http://silo-trackers-test.invalid")
        await tokens.setProfileId("profile-a")
        await tokens.saveTokens(accessToken: "fake", refreshToken: "dummy", nativeUserID: "server-user")
        tokenStore = tokens
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TrackerWireStub.self]
        let session = URLSession(configuration: config)
        addTeardownBlock {
            session.invalidateAndCancel()
            UserDefaults().removePersistentDomain(forName: name)
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: name,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            ]
            SecItemDelete(query as CFDictionary)
        }
        return HTTPClient(apiDiscovery: SiloAPIDiscovery(), session: session, tokenStore: tokens)
    }
}

/// A value the stub's closure and the test share.
private final class LockedValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func update<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

/// Answers every request from a closure and keeps what was sent, bodies
/// included (a session hands a protocol the body as a stream).
private final class TrackerWireStub: URLProtocol {
    typealias Reply = (Int, [String: String], String)
    private struct State {
        var handler: (@Sendable (URLRequest) throws -> Reply)?
        var recorded: [(request: URLRequest, body: Data)] = []
    }

    private static let state = Mutex(State())

    static func configure(_ body: @escaping @Sendable (URLRequest) throws -> Reply) {
        state.withLock {
            $0.handler = body
            $0.recorded = []
        }
    }

    static func requests() -> [(request: URLRequest, body: Data)] {
        state.withLock { $0.recorded }
    }

    private static func body(of request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = request
        let handler = Self.state.withLock { state -> (@Sendable (URLRequest) throws -> Reply)? in
            state.recorded.append((request, Self.body(of: request)))
            return state.handler
        }
        do {
            guard let handler else { throw URLError(.badServerResponse) }
            let (status, headers, body) = try handler(request)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: nil,
                headerFields: headers.merging(["Content-Type": "application/json"]) { existing, _ in existing })!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
