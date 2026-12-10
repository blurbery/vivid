import Foundation

/// Everything the connection reaches outside itself, so tests can stand in
/// for the server, the engine, the Keychain and the clock.
struct SiloDirectEnvironment: Sendable {
    struct Timing: Sendable {
        /// The whole of bring-up, from the capability read to a confirmed
        /// direct path. It bounds work in the background only: playback never
        /// waits for it.
        var startBudget: TimeInterval = 20
        /// The engine's own limit for its first registration and netmap.
        var engineStartTimeout: TimeInterval = 15
        var statusInterval: TimeInterval = 5
        /// How long a ready engine may report no direct path before it is
        /// stopped and started again.
        var pathLossLimit: TimeInterval = 30
        /// The wait before an engine whose gateway closed, or whose path
        /// stayed gone, is started again. A second such restart within
        /// `restartWindow` counts as a failure of the path instead.
        var restartDelay: TimeInterval = 5
        var restartWindow: TimeInterval = 600
        /// With no player open and no new intent to play.
        var idleLimit: TimeInterval = 600
        /// The pause after the first, second and every later path failure.
        /// Nothing here lasts until the app is relaunched: an Apple TV can
        /// run for weeks.
        var cooldowns: [TimeInterval] = [60, 600, 3_600]
        /// With no further failure for this long after a pause has ended,
        /// the count starts again from nothing.
        var strikeDecay: TimeInterval = 1_800
        /// A direct plan that has played this long clears the count.
        var successReset: TimeInterval = 180
        /// How long a server-side "no" is trusted before it is asked again.
        var refusalLifetime: TimeInterval = 300
        /// The first wait after something that isn't the path's fault (no
        /// network, a server error, an expired token). It doubles each time,
        /// up to `softBackoffLimit`, and never counts as a failure.
        var softBackoff: TimeInterval = 30
        var softBackoffLimit: TimeInterval = 300
        /// The limit for a coordination service that keeps failing. Each try
        /// costs an enrollment and an engine start, not one small read, so
        /// the wait keeps doubling past five minutes, up to this.
        var coordinationBackoffLimit: TimeInterval = 3_600
        /// The wait after a 401: long enough for an ordinary request to have
        /// renewed the session, since these requests never do.
        var authRetry: TimeInterval = 15
        var renewalRetry: TimeInterval = 10
        /// The longest a withdrawal may hold up sign-out or the switch.
        var withdrawLimit: TimeInterval = 4
        /// How often a running engine's server is asked whether it still
        /// offers direct connections. The read is conditional, so an
        /// unchanged document costs one small request a minute, and only
        /// while the engine runs.
        var capabilityInterval: TimeInterval = 60
        /// How long network changes are gathered before the engine is told.
        var networkDebounce: TimeInterval = 1
        /// The wait after `409 direct_device_limit`. A lease lasts ten
        /// minutes and a lapsed one frees its slot, so the limit clears by
        /// itself.
        var deviceLimitRetry: TimeInterval = 600
        /// How many times within `ticketRejectionWindow` a refused ticket is
        /// answered with a new enrollment for one account, whether the
        /// refusal came at a start or while running and whatever the path
        /// did in between. After that direct connections wait
        /// `ticketRejectionBackoff`, doubling each time it happens again, up
        /// to `ticketRejectionBackoffLimit`.
        var ticketRejectionLimit = 3
        var ticketRejectionWindow: TimeInterval = 600
        var ticketRejectionBackoff: TimeInterval = 600
        var ticketRejectionBackoffLimit: TimeInterval = 3_600
        /// The longest the engine is given to confirm a path it already
        /// reports as direct, when something needs to know right now.
        var readinessCheck: TimeInterval = 2
    }

    /// Whether the active server is Silo at all.
    var isSiloActive: @Sendable () -> Bool = { MediaServerProvider.active == .silo }
    /// The signed-in Silo account, viewing profile and address in use, or
    /// why there isn't one.
    var currentContext: @Sendable () async -> Result<SiloDirectContext, SiloDirectRefusal>
    /// The signed-in Silo account and address with no viewing profile
    /// required, for finding the account's node keys at sign-out from
    /// profile selection. Nil when no Silo account is signed in.
    var accountContext: @Sendable () async -> SiloDirectContext? = { nil }
    /// The owner a node key is stored under: the server's own identity and
    /// the account. Nil when either can't be told.
    var keyOwner: @Sendable (SiloDirectContext) async -> SiloDirectKeyOwner?
    /// Every tag the signed-in account's keys could have been recorded
    /// under: its Silo user, and its sign-in.
    var accountTags: @Sendable (SiloDirectContext) async -> Set<String>
    /// The servers and accounts that still exist on this device.
    var liveAccounts: @Sendable () async -> SiloDirectKeyIndex.LiveAccounts?
    var keyIndex: SiloDirectKeyIndex.Store = .defaults
    /// Nil from a call means the server isn't a Silo v2 server.
    var capability: @Sendable (_ etag: String?, _ context: SiloDirectContext) async throws -> HTTPRawResponse?
    var enroll: @Sendable (_ nodeKey: String, _ context: SiloDirectContext) async throws -> HTTPRawResponse?
    var withdraw: @Sendable (_ context: SiloDirectContext) async throws -> HTTPRawResponse?
    var engine: SiloDirectEngineProvider
    var keys: SiloDirectNodeKeyStore
    var now: @Sendable () -> Date = { Date() }
    var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    /// Whether the connection watches the network itself. Off in tests.
    var watchesNetwork = true
    var timing = Timing()
}

extension SiloDirectEnvironment {
    static let capabilityPath = "/api/v2/capabilities/direct-connections"
    static let enrollmentPath = "/api/v2/direct-connections/enrollment"

    static let live = SiloDirectEnvironment(
        currentContext: {
            guard MediaServerProvider.active == .silo else { return .failure(.init(.notSilo)) }
            guard let auth = await TokenStore.shared.captureOrdinaryRequestAuth(), auth.accessToken != nil,
                  MediaServerProvider.forServerID(auth.account.serverId) == .silo else {
                return .failure(.init(.signedOut))
            }
            guard let profile = auth.profileId?.trimmingCharacters(in: .whitespacesAndNewlines), !profile.isEmpty else {
                return .failure(.init(.noProfile))
            }
            return .success(SiloDirectContext(identity: auth.account, profileId: profile, route: auth.account.serverURL))
        },
        accountContext: {
            guard MediaServerProvider.active == .silo,
                  let auth = await TokenStore.shared.captureOrdinaryRequestAuth(),
                  MediaServerProvider.forServerID(auth.account.serverId) == .silo else { return nil }
            return SiloDirectContext(identity: auth.account, profileId: "", route: auth.account.serverURL)
        },
        keyOwner: { context in
            let serverID = context.identity.serverId
            let known = await MainActor.run { () -> (server: String?, user: String?) in
                let server = ServerRegistry.shared.entry(with: serverID)?.remoteServerID
                let account = TVSavedAccountStore.shared.activeAccount
                return (server, account?.serverID == serverID ? account?.userID : nil)
            }
            // A saved profile names its Silo user. Without one, the sign-in's
            // own epoch stands in: it changes with the account, never between
            // accounts.
            var kind = "user"
            var account = known.user?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if account.isEmpty {
                kind = "epoch"
                account = await TokenStore.shared.getOrCreateAccountEpoch(for: serverID) ?? ""
            }
            guard !account.isEmpty else { return nil }
            return SiloDirectKeyOwner(
                owner: SiloDirectNodeKeyStore.owner(server: known.server ?? serverID, account: account),
                serverTag: SiloDirectKeyIndex.serverTag(serverID),
                accountTag: SiloDirectKeyIndex.accountTag(serverID: serverID, kind: kind, account: account))
        },
        accountTags: { context in
            let serverID = context.identity.serverId
            let user = await MainActor.run { () -> String? in
                let account = TVSavedAccountStore.shared.activeAccount
                return account?.serverID == serverID ? account?.userID : nil
            }
            var tags: Set<String> = []
            if let user = user?.trimmingCharacters(in: .whitespacesAndNewlines), !user.isEmpty {
                tags.insert(SiloDirectKeyIndex.accountTag(serverID: serverID, kind: "user", account: user))
            }
            if let epoch = SiloDirectEnvironment.storedAccountEpoch(serverID: serverID) {
                tags.insert(SiloDirectKeyIndex.accountTag(serverID: serverID, kind: "epoch", account: epoch))
            }
            return tags
        },
        liveAccounts: {
            let known = await MainActor.run { () -> (servers: [String], users: [(String, String)])? in
                // An empty registry right after launch proves nothing.
                let servers = ServerRegistry.shared.entries.map(\.id)
                guard !servers.isEmpty else { return nil }
                return (servers, TVSavedAccountStore.shared.accounts.map { ($0.serverID, $0.userID) })
            }
            guard let known else { return nil }
            var live = SiloDirectKeyIndex.LiveAccounts(
                serverTags: Set(known.servers.map(SiloDirectKeyIndex.serverTag)), accountTags: [])
            for (serverID, user) in known.users where !user.isEmpty {
                live.accountTags.insert(SiloDirectKeyIndex.accountTag(serverID: serverID, kind: "user", account: user))
            }
            for serverID in known.servers {
                if let epoch = SiloDirectEnvironment.storedAccountEpoch(serverID: serverID) {
                    live.accountTags.insert(SiloDirectKeyIndex.accountTag(serverID: serverID, kind: "epoch", account: epoch))
                }
            }
            return live
        },
        capability: { etag, context in
            try await HTTPClient.shared.optionalSiloV2Exchange(
                method: "GET", path: capabilityPath,
                headers: etag.map { ["If-None-Match": $0] } ?? [:],
                expected: (context.identity, context.profileId)
            )
        },
        enroll: { nodeKey, context in
            let body = try JSONSerialization.data(
                withJSONObject: ["node_key": nodeKey, "connection_path": "automatic"], options: [.sortedKeys])
            return try await HTTPClient.shared.optionalSiloV2Exchange(
                method: "POST", path: enrollmentPath, body: body, expected: (context.identity, context.profileId)
            )
        },
        withdraw: { context in
            try await HTTPClient.shared.optionalSiloV2Exchange(
                method: "DELETE", path: enrollmentPath, expected: (context.identity, context.profileId)
            )
        },
        engine: .bundled,
        keys: .keychain
    )

    /// A server's sign-in epoch as stored, without making one.
    static func storedAccountEpoch(serverID: String) -> String? {
        let epoch = SharedKeychain(audience: SharedStorage.accountCredentialAudience)
            .get(SharedStorage.accountEpochAccount(for: serverID))
        return epoch?.isEmpty == false ? epoch : nil
    }
}
