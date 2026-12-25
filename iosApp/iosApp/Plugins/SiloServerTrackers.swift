#if os(iOS) || os(tvOS)
import Foundation
import Observation

/// The trackers Vivid syncs that a Silo server can also sync itself, for
/// each viewing profile. The raw values are Silo's provider keys.
enum ServerTracker: String, CaseIterable, Sendable {
    case mdblist, simkl, trakt
}

/// One tracker connection a Silo server holds for the active profile.
struct ServerTrackerConnection: Decodable, Equatable, Sendable {
    let connected: Bool
    let lastError: String?
    let lastInboundSyncAt: Date?
    let lastProgressSyncAt: Date?
    let lastOutboundSyncAt: Date?
    let lastFavoritesSyncAt: Date?
    let lastWatchlistSyncAt: Date?

    init(connected: Bool, lastError: String? = nil) {
        self.connected = connected
        self.lastError = lastError
        lastInboundSyncAt = nil
        lastProgressSyncAt = nil
        lastOutboundSyncAt = nil
        lastFavoritesSyncAt = nil
        lastWatchlistSyncAt = nil
    }

    /// When the server last synced any part of this connection, either way.
    /// It dates each part on its own.
    var lastSynced: Date? {
        [lastInboundSyncAt, lastProgressSyncAt, lastOutboundSyncAt, lastFavoritesSyncAt, lastWatchlistSyncAt]
            .compactMap { $0 }.max()
    }
}

/// What can go wrong asking a Silo server to connect, sync or disconnect a
/// tracker.
enum ServerTrackerFailure: LocalizedError, Equatable {
    /// The server didn't answer, or answered with an error.
    case unavailable
    /// The server refused the key or code it was given.
    case refused
    /// The connection was made, but the server didn't take Vivid's sync
    /// choices, so it syncs what its own defaults say.
    case settingsNotApplied

    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "Your server didn’t answer. Try again later.")
        case .refused: String(localized: "Your server couldn’t connect with that. Check it and try again.")
        case .settingsNotApplied: String(localized: "Connected. Check what your server syncs in its own settings.")
        }
    }
}

/// A Silo server's own tracker sync, per account and viewing profile.
///
/// When a Silo server syncs a tracker for the active profile, the server owns
/// that sync: Vivid shows the connection as the server's, sends Connect, Sync
/// now and Disconnect to the server, and removes any connection of its own for
/// that profile, so the two never work on the same watchlist. On a Silo server
/// that offers a tracker nobody has connected yet, Connect sets it up on the
/// server. Emby, Jellyfin and Silo servers without these routes keep Vivid's
/// own sync.
@Observable @MainActor
final class SiloServerTrackers {
    static let shared = SiloServerTrackers()

    private let http: HTTPClient

    init(http: HTTPClient = .shared) {
        self.http = http
    }

    /// What a server said for one account and profile.
    struct Snapshot: Equatable {
        var offered: Set<ServerTracker>
        var connections: [ServerTracker: ServerTrackerConnection]
        var checkedAt: Date
    }

    /// A device code the server got from the tracker.
    struct DeviceSignIn: Equatable, Sendable {
        let id: String
        let userCode: String
        let verificationURL: URL
        let interval: TimeInterval
        let expiresAt: Date
    }

    enum PollResult: Equatable {
        /// Not approved yet. `slowDown` asks for a longer wait first.
        case pending, slowDown, connected, expired, declined
    }

    /// Keyed by plugin scope (server, user and profile).
    private(set) var snapshots: [String: Snapshot] = [:]

    private static let freshFor: TimeInterval = 60

    func offers(_ tracker: ServerTracker, scope: String?) -> Bool {
        guard let scope else { return false }
        return snapshots[scope]?.offered.contains(tracker) == true
    }

    func isConnected(_ tracker: ServerTracker, scope: String?) -> Bool {
        guard let scope else { return false }
        return snapshots[scope]?.connections[tracker]?.connected == true
    }

    /// The status line for a tracker the server syncs. The server keeps
    /// its own schedule, so the page says when it last synced rather than
    /// offering Sync now.
    func status(_ tracker: ServerTracker, scope: String?, now: Date = Date()) -> String {
        guard let scope else { return String(localized: "Not connected") }
        let connection = snapshots[scope]?.connections[tracker]
        if let error = connection?.lastError, !error.isEmpty {
            return String(localized: "Your server couldn’t finish its last sync. It will try again.")
        }
        if let synced = connection?.lastSynced {
            let formatter = RelativeDateTimeFormatter()
            formatter.dateTimeStyle = .named
            let when = formatter.localizedString(for: min(synced, now), relativeTo: now)
            return String(localized: "Last synced \(when)")
        }
        return String(localized: "Your server syncs this for the profile.")
    }

    /// The active saved account's plugin scope and its sign-in, read
    /// together. Nil while they don't name the same server and profile, as
    /// they can briefly during a switch, so an answer for one profile is
    /// never kept or acted on under another's scope.
    static func activeContext() async -> (scope: String, auth: CapturedOrdinaryRequestAuth)? {
        guard let account = VividCloudPreferences.matchingActiveAccount, let profile = account.profile?.id else { return nil }
        guard let auth = await TokenStore.shared.captureOrdinaryRequestAuth(), auth.accessToken != nil,
              auth.account.serverId == account.serverID, auth.profileId == profile,
              let current = VividCloudPreferences.matchingActiveAccount,
              current.serverID == account.serverID, current.userID == account.userID, current.profile?.id == profile
        else { return nil }
        return (VividCloudPreferences.pluginScope(server: account.serverID, user: account.userID, profile: profile), auth)
    }

    func forget(scope: String) {
        snapshots.removeValue(forKey: scope)
    }

    /// Asks the server which trackers it offers and which the profile has
    /// connected. A server that isn't Silo, doesn't speak v2 or doesn't have
    /// these routes offers nothing, so Vivid's own sync applies. Throws when
    /// the server didn't answer, so the caller can wait rather than sync
    /// alongside a server that may own it. An answer less than a minute old
    /// is used again unless `force` is set.
    @discardableResult
    func refresh(scope: String, auth: CapturedOrdinaryRequestAuth, force: Bool = false) async throws -> Snapshot {
        if !force, let current = snapshots[scope], Date().timeIntervalSince(current.checkedAt) < Self.freshFor {
            return current
        }
        guard MediaServerProvider.forServerID(auth.account.serverId) == .silo, let profile = auth.profileId else {
            return store(Snapshot(offered: [], connections: [:], checkedAt: Date()), scope: scope)
        }
        let expected = (account: auth.account, profileId: profile)
        guard let list = try await exchange("GET", "/api/v2/watch-providers", expected: expected) else {
            return store(Snapshot(offered: [], connections: [:], checkedAt: Date()), scope: scope)
        }
        switch list.statusCode {
        case 200..<300: break
        // An older server, or one that keeps these routes from this account.
        // A 401 is an expired session, which this request doesn't renew, so
        // it says nothing about what the server syncs.
        case 403, 404, 405, 501: return store(Snapshot(offered: [], connections: [:], checkedAt: Date()), scope: scope)
        default: throw ServerTrackerFailure.unavailable
        }
        let offered = Set(try Self.decode(ProviderList.self, list.data).items.compactMap { ServerTracker(rawValue: $0.key) })
        var connections: [ServerTracker: ServerTrackerConnection] = [:]
        for tracker in ServerTracker.allCases where offered.contains(tracker) {
            guard let raw = try await exchange("GET", "/api/v2/watch-providers/\(tracker.rawValue)/connection", expected: expected)
            else { throw ServerTrackerFailure.unavailable }
            switch raw.statusCode {
            case 200..<300: connections[tracker] = try Self.decode(ServerTrackerConnection.self, raw.data)
            case 404: connections[tracker] = ServerTrackerConnection(connected: false)
            default: throw ServerTrackerFailure.unavailable
            }
        }
        return store(Snapshot(offered: offered, connections: connections, checkedAt: Date()), scope: scope)
    }

    // MARK: Connecting on the server

    func connect(_ tracker: ServerTracker, apiKey: String, scope: String, auth: CapturedOrdinaryRequestAuth) async throws {
        let expected = try Self.expected(auth)
        let body = try JSONSerialization.data(withJSONObject: ["api_key": apiKey], options: [.sortedKeys])
        guard let raw = try await exchange("POST", "/api/v2/watch-providers/\(tracker.rawValue)/auth/api-key",
                                           body: body, expected: expected)
        else { throw ServerTrackerFailure.unavailable }
        switch raw.statusCode {
        case 200..<300: break
        // 401 is the Silo session, not the key. A proxy in front of some
        // servers turns a refused key into a 404 by asking again with GET.
        case 400, 403, 404, 422: throw ServerTrackerFailure.refused
        default: throw ServerTrackerFailure.unavailable
        }
        try await finishConnecting(tracker, scope: scope, auth: auth)
    }

    func startSignIn(_ tracker: ServerTracker, auth: CapturedOrdinaryRequestAuth) async throws -> DeviceSignIn {
        let expected = try Self.expected(auth)
        guard let raw = try await exchange("POST", "/api/v2/watch-providers/\(tracker.rawValue)/auth/device-code",
                                           expected: expected),
              (200..<300).contains(raw.statusCode)
        else { throw ServerTrackerFailure.unavailable }
        let answer = try Self.decode(DeviceCode.self, raw.data)
        guard let url = URL(string: answer.verificationUrl), url.scheme?.lowercased() == "https" else { throw ServerTrackerFailure.unavailable }
        return DeviceSignIn(id: answer.id, userCode: answer.userCode, verificationURL: url,
                            interval: TimeInterval(max(answer.intervalSeconds, 1)), expiresAt: answer.expiresAt)
    }

    /// Polling a session that already finished answers the connection again,
    /// so a retry after a lost answer is safe.
    func poll(_ tracker: ServerTracker, signIn: DeviceSignIn, scope: String,
              auth: CapturedOrdinaryRequestAuth) async throws -> PollResult {
        let expected = try Self.expected(auth)
        let body = try JSONSerialization.data(withJSONObject: ["auth_session_id": signIn.id], options: [.sortedKeys])
        guard let raw = try await exchange("POST", "/api/v2/watch-providers/\(tracker.rawValue)/auth/poll",
                                           body: body, expected: expected)
        else { throw ServerTrackerFailure.unavailable }
        switch raw.statusCode {
        case 200..<300:
            try await finishConnecting(tracker, scope: scope, auth: auth)
            return .connected
        case 409: return .pending
        case 429: return .slowDown
        case 410: return .expired
        case 403: return .declined
        default: throw ServerTrackerFailure.unavailable
        }
    }

    func disconnect(_ tracker: ServerTracker, scope: String, auth: CapturedOrdinaryRequestAuth) async throws {
        let expected = try Self.expected(auth)
        guard let raw = try await exchange("DELETE", "/api/v2/watch-providers/\(tracker.rawValue)/connection",
                                           expected: expected),
              (200..<300).contains(raw.statusCode) || raw.statusCode == 404
        else { throw ServerTrackerFailure.unavailable }
        // The server confirmed it, so the page shows it gone even if the
        // check that follows doesn't get an answer.
        mark(tracker, connected: false, scope: scope)
        _ = try? await refresh(scope: scope, auth: auth, force: true)
    }

    // MARK: Private

    /// A connection made from Vivid syncs what Vivid's own sync did: the
    /// watchlist both ways, including removals, and completed watches out.
    /// Like Vivid's own sync, it doesn't bring the tracker's watched history
    /// or resume points into the server.
    /// The connection exists once the server has said so, so it shows as
    /// connected even when the choices or the check that follow get no
    /// answer.
    private func finishConnecting(_ tracker: ServerTracker, scope: String, auth: CapturedOrdinaryRequestAuth) async throws {
        mark(tracker, connected: true, scope: scope)
        let expected = try Self.expected(auth)
        var applied = false
        do {
            applied = try await applyChoices(tracker, expected: expected)
        } catch is CancellationError {
            throw CancellationError()
        } catch {}
        _ = try? await refresh(scope: scope, auth: auth, force: true)
        if !applied { throw ServerTrackerFailure.settingsNotApplied }
    }

    private func applyChoices(_ tracker: ServerTracker,
                              expected: (account: RefreshAccountIdentity, profileId: String)) async throws -> Bool {
        let settingsPath = "/api/v2/watch-providers/\(tracker.rawValue)/connection/settings"
        guard let current = try await exchange("GET", settingsPath, expected: expected),
              (200..<300).contains(current.statusCode), let etag = current.headers["etag"] else { return false }
        let choices: [String: Bool] = [
            "import_watchlist_enabled": true,
            "export_watchlist_enabled": true,
            "sync_watchlist_removals_enabled": true,
            "export_watched_enabled": true,
            "import_watched_enabled": false,
            "import_progress_enabled": false,
        ]
        let body = try JSONSerialization.data(withJSONObject: choices, options: [.sortedKeys])
        guard let saved = try await exchange("PATCH", "/api/v2/watch-providers/\(tracker.rawValue)/connection",
                                             body: body, headers: ["If-Match": etag], expected: expected)
        else { return false }
        return (200..<300).contains(saved.statusCode)
    }

    private func mark(_ tracker: ServerTracker, connected: Bool, scope: String) {
        var snapshot = snapshots[scope] ?? Snapshot(offered: [tracker], connections: [:], checkedAt: Date())
        snapshot.offered.insert(tracker)
        snapshot.connections[tracker] = ServerTrackerConnection(connected: connected)
        snapshots[scope] = snapshot
    }

    private func exchange(_ method: String, _ path: String, body: Data? = nil, headers: [String: String] = [:],
                          expected: (account: RefreshAccountIdentity, profileId: String)) async throws -> HTTPRawResponse? {
        let answer: HTTPRawResponse?
        do {
            answer = try await http.optionalSiloV2Exchange(
                method: method, path: path, body: body, headers: headers, expected: expected)
        } catch HTTPError.requestIdentityChanged {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Leaving Vivid cancels the request; that isn't the server.
            if Task.isCancelled { throw CancellationError() }
            if case HTTPError.network(let underlying) = error, (underlying as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw ServerTrackerFailure.unavailable
        }
        if answer == nil {
            // Nil means "not a Silo v2 server" only while the sign-in is
            // still the one asked about. After a switch to another server, or
            // a sign-out, it says nothing about this one.
            let current = await http.tokenStore.captureOrdinaryRequestAuth()
            guard let current, current.accessToken != nil, current.account == expected.account,
                  current.profileId == expected.profileId else { throw CancellationError() }
        }
        return answer
    }

    @discardableResult
    private func store(_ snapshot: Snapshot, scope: String) -> Snapshot {
        snapshots[scope] = snapshot
        return snapshot
    }

    private static func expected(_ auth: CapturedOrdinaryRequestAuth) throws -> (account: RefreshAccountIdentity, profileId: String) {
        guard let profile = auth.profileId else { throw ServerTrackerFailure.unavailable }
        return (auth.account, profile)
    }

    private static let decoder = HTTPClient.makeJSONDecoder()

    /// An answer Vivid can't read counts as no answer.
    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try decoder.decode(type, from: data) }
        catch { throw ServerTrackerFailure.unavailable }
    }

    private struct ProviderList: Decodable {
        struct Item: Decodable { let key: String }
        let items: [Item]
    }

    private struct DeviceCode: Decodable {
        let id: String
        let userCode: String
        let verificationUrl: String
        let intervalSeconds: Int
        let expiresAt: Date
    }
}

/// Each foreground scene waits for the next local tracker change. Only
/// connected trackers need a timer. Cancelling the scene ends its wait.
@MainActor
final class TrackerSyncWakeup {
    private var waiters: [UUID: AsyncStream<Void>.Continuation] = [:]

    func wake() {
        for waiter in waiters.values { waiter.finish() }
    }

    func wait(connected: Bool) async {
        let id = UUID()
        let (events, continuation) = AsyncStream.makeStream(of: Void.self)
        waiters[id] = continuation
        var timer: Task<Void, Never>?
        if connected {
            timer = Task {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                continuation.finish()
            }
        }
        defer {
            timer?.cancel()
            waiters[id] = nil
        }
        for await _ in events { break }
    }
}

/// Silo's watchlist listing is for display: it leaves out fully watched
/// series, which stay on the watchlist, and titles the profile can't see.
/// Tracker sync has to compare against the whole list, or a hidden title reads
/// as missing and is added again on every pass, or is taken off the tracker as
/// if it had been removed. So the titles in `alsoCheck` that the listing
/// doesn't show are asked about one at a time.
///
/// Emby and Jellyfin only say what the titles on Vivid's own list are. One
/// can be missing from what was read because the list changed between pages or
/// the server left it out, so Vivid's list decides whether it was removed.
@MainActor
enum SyncWatchlistEntries {
    static func complete(listed: Set<String>, alsoCheck candidates: some Sequence<String>,
                         auth: CapturedOrdinaryRequestAuth, identity: HTTPRequestIdentity,
                         http: HTTPClient = .shared, tokenStore: TokenStore = .shared,
                         defaults: UserDefaults = .standard,
                         validate: () async throws -> Void) async throws -> Set<String> {
        let provider = MediaServerProvider.forServerID(auth.account.serverId)
        guard provider == .silo else {
            // Without the user there's no list to check, so nothing may count
            // as removed.
            guard let prefix = ProviderWatchlistStore.storagePrefix(
                provider: provider, serverID: auth.account.serverId,
                userID: await tokenStore.nativeUserID(expected: auth.account) ?? ""
            ) else { throw CancellationError() }
            try await validate()
            // A title taken off while the pages were read, here or on another
            // device, mustn't go to a tracker as a new one.
            let removed = ProviderWatchlistPolicy.removals(ProviderWatchlistStore.document(prefix: prefix, defaults: defaults) ?? [:])
            return listed.subtracting(removed).union(Set(candidates).intersection(ProviderWatchlistStore.ids(prefix: prefix, defaults: defaults)))
        }
        var entries = listed
        for id in Set(candidates).subtracting(listed).sorted() {
            try await validate()
            do {
                _ = try await http.requestData(method: "GET", path: "/api/v1/watchlist/\(id)",
                                                            quietStatuses: [404], requestIdentity: identity)
                entries.insert(id)
            } catch HTTPError.http(statusCode: 404, body: _) {}
        }
        try await validate()
        return entries
    }
}
#endif
