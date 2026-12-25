#if os(iOS) || os(tvOS)
import Foundation
import Observation

/// Where Trakt sign-ins are kept: this device's Keychain, one item for each
/// server account and profile. Nothing here joins the iCloud vault.
struct TraktTokenVault {
    let keychain: SharedKeychain
    private let pendingDeletions: PendingCredentialDeletions

    init(keychain: SharedKeychain = SharedKeychain(audience: .currentUser), defaults: SharedDefaults = .shared) {
        self.keychain = keychain
        pendingDeletions = PendingCredentialDeletions(defaults: defaults, keychain: keychain)
    }

    static func key(_ scope: String) -> String { "vivid.trakt.tokens.v1." + scope }

    func read(scope: String) -> TraktTokens? {
        pendingDeletions.usable(Self.key(scope))
            .flatMap { try? JSONDecoder().decode(TraktTokens.self, from: Data($0.utf8)) }
    }

    func write(_ tokens: TraktTokens, scope: String) -> Bool {
        guard let data = try? JSONEncoder().encode(tokens), let text = String(data: data, encoding: .utf8) else { return false }
        let key = Self.key(scope)
        return pendingDeletions.save(text, for: key)
    }

    func delete(scope: String) -> Bool { keychain.delete(Self.key(scope)) }
}

/// One signed-in Trakt grant for one scope. Runs requests with a fresh
/// access token, refreshing before it expires or once after a 401, and saves
/// each new pair straight away because Trakt replaces the refresh token
/// every time.
@MainActor
final class TraktSession {
    let scope: String
    private(set) var tokens: TraktTokens
    private(set) var isClosed = false
    private let vault: TraktTokenVault
    private let client: TraktClient
    private var refreshTask: Task<TraktTokens, Error>?
    /// The pair in memory is newer than the one Keychain holds, because
    /// Keychain refused it.
    private var needsSave = false

    /// Trakt's access tokens last a day, so this leaves room for a long sync.
    static let refreshMargin: TimeInterval = 60 * 60

    init(scope: String, tokens: TraktTokens, vault: TraktTokenVault, client: TraktClient) {
        self.scope = scope
        self.tokens = tokens
        self.vault = vault
        self.client = client
    }

    func authorised<T>(_ call: (String) async throws -> T) async throws -> T {
        guard !isClosed else { throw CancellationError() }
        // Keychain refused the last pair: try saving it again, but the pair
        // in memory works, so the request goes ahead either way.
        if needsSave, vault.write(tokens, scope: scope) { needsSave = false }
        var current = tokens
        if current.expiresAt.timeIntervalSinceNow < Self.refreshMargin { current = try await refresh() }
        do { return try await call(current.accessToken) }
        catch TraktFailure.unauthorised {
            // Another request may have renewed the token in the meantime.
            let renewed = tokens.accessToken != current.accessToken ? tokens : try await refresh()
            return try await call(renewed.accessToken)
        }
    }

    /// One refresh at a time: a second one would send a refresh token Trakt
    /// has already replaced and end the sign-in.
    func refresh() async throws -> TraktTokens {
        if let refreshTask { return try await refreshTask.value }
        guard !isClosed else { throw CancellationError() }
        // A session this one replaced, closed by a profile switch and back,
        // may have renewed the pair already: use the one it saved.
        if !needsSave, let saved = vault.read(scope: scope), saved.refreshToken != tokens.refreshToken {
            tokens = saved
            if saved.expiresAt.timeIntervalSinceNow >= Self.refreshMargin { return saved }
        }
        let used = tokens
        let client = client
        let task = Task { try await client.refresh(refreshToken: used.refreshToken) }
        refreshTask = task
        defer { refreshTask = nil }
        var renewed: TraktTokens
        do {
            renewed = try await task.value
            renewed.accountID = used.accountID
        } catch TraktFailure.signInExpired {
            // Turned down because that other session renewed it first.
            if !isClosed, !needsSave, let saved = vault.read(scope: scope), saved.refreshToken != used.refreshToken {
                tokens = saved
                return saved
            }
            throw TraktFailure.signInExpired
        }
        guard !isClosed else {
            // Closed while renewing. Trakt has already replaced the old pair,
            // so a profile or server switch keeps the new one for when this
            // profile comes back. Only a sign-in that was removed meanwhile
            // (Disconnect, or the account deleted) is ended with Trakt.
            if vault.read(scope: scope)?.refreshToken == used.refreshToken {
                _ = vault.write(renewed, scope: scope)
            } else if vault.read(scope: scope) == nil {
                await client.revoke(token: renewed.accessToken)
            }
            throw CancellationError()
        }
        // The old pair has stopped working, so keep the new one even if
        // Keychain refuses it, and save it again before the next request.
        tokens = renewed
        guard vault.write(renewed, scope: scope) else {
            needsSave = true
            throw TraktFailure.storage
        }
        needsSave = false
        return renewed
    }

    /// Stops new requests. A refresh already on its way finishes, so the
    /// pair Trakt issues isn't lost: see `refresh()`.
    func close() {
        isClosed = true
    }
}

/// Trakt sign-in and sync for the active server account and profile.
///
/// Each device signs in on its own. Trakt replaces the refresh token every
/// time it's used, so one sign-in shared through the iCloud vault would
/// keep cutting the other devices off. The tokens stay in this device's
/// Keychain and never join the vault.
@Observable @MainActor
final class TraktSyncStore {
    static let shared = TraktSyncStore()

    struct SignInPrompt: Equatable {
        let userCode: String
        let verificationURL: URL
        let expiresAt: Date
    }

    /// Vivid's own sign-in for this profile, in this device's Keychain.
    private(set) var hasLocalConnection = false {
        didSet { wakeup.wake() }
    }
    private let wakeup = TrackerSyncWakeup()
    private(set) var isSyncing = false
    private(set) var signIn: SignInPrompt?
    private(set) var signInMessage: String?
    private(set) var syncProgress: TraktSyncProgress?
    private(set) var localStatus = String(localized: "Not connected")
    private(set) var watchlistRevision = 0

    /// Connected here or on the profile's Silo server.
    var isConnected: Bool { hasLocalConnection || isServerManaged }
    /// The profile's Silo server syncs Trakt itself, so Vivid doesn't.
    var isServerManaged: Bool { SiloServerTrackers.shared.isConnected(.trakt, scope: loadedScope) }
    /// Sign-in sets Trakt up on the profile's Silo server.
    var connectsOnServer: Bool { !hasLocalConnection && SiloServerTrackers.shared.offers(.trakt, scope: loadedScope) }
    var status: String {
        isServerManaged ? SiloServerTrackers.shared.status(.trakt, scope: loadedScope) : localStatus
    }

    private let vault: TraktTokenVault
    private let client: TraktClient
    private var loadedScope: String?
    private var session: TraktSession?
    private var revision = UUID()
    private var nextSync = Date.distantPast
    private var state = Checkpoint()
    private var cache: WatchlistCache?
    private var signInTask: Task<Void, Never>?
    private var signInID: UUID?
    private var moreWatchlistWork = false
    private var watchlistFull = false
    /// More completed watches wait than one batch sends.
    private var moreHistoryWork = false
    /// Watchlist changes made in Vivid, so a pass planned before one doesn't
    /// undo it.
    private var localEdits = 0
    /// A pair Trakt turned down that Keychain wouldn't delete.
    private var rejectedRefreshToken: String?

    // Trakt asks apps to check `/sync/last_activities` rather than read
    // everything, so these match Simkl's cadence.
    private static let foregroundInterval: TimeInterval = 15 * 60
    private static let routineInterval: TimeInterval = 60 * 60
    private static let changeDelay: TimeInterval = 90
    /// How many watches wait for an ended sign-in. The oldest go first.
    private static let endedQueueLimit = 500

    struct Checkpoint: Codable {
        var accountID = ""
        var watchlist: [String: WatchlistEntry] = [:]
        var pendingCompletions: [String: PendingCompletion] = [:]
        var exported: [String: Date] = [:]
        /// Trakt watchlist titles not found on the server, by item key, and when.
        var unmatched: [String: Date] = [:]
        /// Watchlist entries that aren't a movie or series, or can't be read.
        var skipped: Set<String> = []
        /// Watchlist titles with no TMDb, IMDb or TVDB ID to send.
        var unmapped: Set<String> = []
        /// The last watchlist pass left work for the next check.
        var watchlistWorkPending = false
        var retryAfter: Date?
        var lastAttempt: Date?
        var lastSync: Date?
        var lastFullWatchlistCheck: Date?
        var failures = 0
        /// Only Sync now runs before a failed sync's backoff ends, even
        /// after Vivid is opened again.
        var backoffUntil: Date?
        /// Series with an episode Vivid sent to Trakt, and when. Trakt takes a
        /// show off its watchlist once it's started, and a series' own
        /// watched flags don't show that on every server.
        var startedSeries: [String: Date]?
        /// Trakt turned additions down for the account's list limit (a 420),
        /// so none are sent before this. They stay queued meanwhile.
        var watchlistAddsHeldUntil: Date?
        /// The additions waiting on that hold, left out of the check for
        /// changes so the hold doesn't make every pass compare everything.
        var heldAdds: Set<String>?
        /// Trakt ended the sign-in to `accountID`. Watches finished until the
        /// person signs in again wait here, for that account only.
        var signInEnded: Bool?

        /// Watches Vivid may send. One whose account isn't known never is.
        var sendable: [String: PendingCompletion] { pendingCompletions.filter { $0.value.ownerUnknown != true } }

        /// What a sign-in to `account` carries on from. Another account's
        /// checkpoint goes. Watches saved without an account could be
        /// anyone's, so they're kept, but never sent.
        func carriedOver(to account: String) -> Checkpoint {
            guard accountID != account else { return self }
            var next = Checkpoint(accountID: account)
            next.pendingCompletions = pendingCompletions.filter { accountID.isEmpty || $0.value.ownerUnknown == true }.mapValues {
                var kept = $0
                kept.ownerUnknown = true
                return kept
            }
            return next
        }
    }
    struct PendingCompletion: Codable {
        var watchedAt: String
        var attempts = 0
        /// It was saved without the Trakt account it belongs to.
        var ownerUnknown: Bool?
    }
    /// What the last sync confirmed. `remote` only ever comes from reading
    /// the Trakt watchlist, never from Vivid's own writes.
    struct WatchlistEntry: Codable {
        var kind: TraktKind
        var ids: TraktIDs
        var local: Bool
        var remote: Bool
        /// What Vivid last asked Trakt for: true after an addition, false
        /// after a removal. The next read that shows it is Vivid's own
        /// change, not one made on Trakt, so a change in Vivid since then
        /// still goes through.
        var sent: Bool?
    }
    /// The watchlist and the activities snapshot it reflects, kept together
    /// in Caches. If the system clears it, the next sync reads it again.
    struct WatchlistCache: Codable {
        var accountID: String
        var activities: TraktActivities
        var items: [String: TraktWatchlistItem]
        /// Most of the watchlist was missing, twice, and the removals aren't
        /// all made yet, so the next check reads it again before making more.
        var unsettled: Bool?
        /// Nil in one from App Store 1.0.3 and earlier, which could save a list
        /// Vivid now reads twice before believing. Such a cache isn't used.
        var isChecked: Bool? = true
    }
    private struct Target {
        let kind: TraktKind
        let ids: TraktIDs
        /// The server shows some of it watched or in progress.
        let started: Bool
    }

    init(client: TraktClient = TraktClient(), vault: TraktTokenVault = TraktTokenVault()) {
        self.client = client
        self.vault = vault
    }

    var contextKey: String { scope ?? "signed-out" }
    private var scope: String? {
        guard let account = VividCloudPreferences.matchingActiveAccount,
              let profile = account.profile?.id else { return nil }
        return VividCloudPreferences.pluginScope(server: account.serverID, user: account.userID, profile: profile)
    }
    private static func checkpointKey(_ scope: String) -> String { "vivid.trakt.state.v1." + scope }
    private static func cacheURL(_ scope: String) -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = caches.appendingPathComponent("Trakt", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("watchlist-v1-\(scope).json")
    }

    /// Only this store writes the tokens, so a scope change or a sign-in
    /// appearing or going is all that needs a reload. A renewed pair already
    /// in memory is kept even if Keychain couldn't save it.
    func reload() {
        let current = scope
        let stored = current.flatMap { vault.read(scope: $0) }.flatMap { $0.refreshToken == rejectedRefreshToken ? nil : $0 }
        guard loadedScope != current || (session != nil) != (stored != nil) else { return }
        if loadedScope != current {
            cancelSignIn()
            signInMessage = nil
        }
        revision = UUID()
        syncProgress = nil
        loadedScope = current
        session?.close()
        session = nil
        if let current, let stored {
            session = TraktSession(scope: current, tokens: stored, vault: vault, client: client)
        }
        cache = nil
        state = current.flatMap { UserDefaults.standard.data(forKey: Self.checkpointKey($0)) }
            .flatMap { try? JSONDecoder().decode(Checkpoint.self, from: $0) } ?? Checkpoint()
        // A power cut can lose settings saved just before it, but not what's
        // in Keychain: the sign-in says whose checkpoint this has to be.
        if let account = stored?.accountID { state = state.carriedOver(to: account) }
        hasLocalConnection = session != nil
        localStatus = hasLocalConnection ? String(localized: "Connected") : String(localized: "Not connected")
        if waitsForSignIn, signInTask == nil { signInMessage = TraktFailure.signInExpired.localizedDescription }
        nextSync = state.sendable.isEmpty
            ? (state.lastAttempt ?? .distantPast).addingTimeInterval(Self.foregroundInterval) : .distantPast
    }

    /// Trakt ended this profile's sign-in and the person hasn't signed in
    /// again or disconnected.
    var waitsForSignIn: Bool { !hasLocalConnection && state.signInEnded == true }

    // MARK: Sign-in

    /// Asks the profile's Silo server whether it syncs Trakt itself. When it
    /// does, the server wins and Vivid's own sign-in for the profile goes.
    func refreshServer() async {
        reload()
        guard let captured = scope, let context = await SiloServerTrackers.activeContext(),
              context.scope == captured,
              MediaServerProvider.forServerID(context.auth.account.serverId) == .silo else { return }
        guard (try? await SiloServerTrackers.shared.refresh(scope: captured, auth: context.auth)) != nil,
              scope == captured, isServerManaged else { return }
        if hasLocalConnection { retireLocalConnection(scope: captured) } else { dropEndedSignIn(scope: captured) }
    }

    func beginSignIn() {
        reload()
        guard signInTask == nil, !isConnected else { return }
        signInMessage = nil
        guard let captured = scope else { signInMessage = TraktFailure.noProfile.localizedDescription; return }
        let id = UUID()
        signInID = id
        signInTask = Task { [weak self] in await self?.routeSignIn(id: id, scope: captured) }
    }

    /// On Silo the server is asked first, so a sign-in never goes to the
    /// device while the server offers to keep it, or already has it.
    private func routeSignIn(id: UUID, scope captured: String) async {
        func end(_ message: String? = nil) {
            guard signInID == id else { return }
            if let message { signInMessage = message }
            signInID = nil
            signInTask = nil
            signIn = nil
        }
        if let auth = await TokenStore.shared.captureOrdinaryRequestAuth(),
           MediaServerProvider.forServerID(auth.account.serverId) == .silo {
            guard let context = await SiloServerTrackers.activeContext(), context.scope == captured else {
                return end(TraktFailure.noProfile.localizedDescription)
            }
            do {
                try await SiloServerTrackers.shared.refresh(scope: captured, auth: context.auth, force: true)
            } catch is CancellationError {
                return end()
            } catch {
                return end(error.localizedDescription)
            }
            guard signInID == id, scope == captured, !Task.isCancelled else { return end() }
            if isServerManaged {
                dropEndedSignIn(scope: captured)
                return end()
            }
            if SiloServerTrackers.shared.offers(.trakt, scope: captured) {
                await runServerSignIn(id: id, scope: captured, auth: context.auth)
                if isServerManaged { dropEndedSignIn(scope: captured) }
                return
            }
        }
        guard TraktApp.isAvailable else { return end(TraktFailure.notConfigured.localizedDescription) }
        await runSignIn(id: id, scope: captured)
    }

    /// The same code sign-in, but the server asks Trakt for the code and
    /// keeps the connection.
    private func runServerSignIn(id: UUID, scope captured: String, auth: CapturedOrdinaryRequestAuth) async {
        defer {
            if signInID == id {
                signInID = nil
                signInTask = nil
                signIn = nil
            }
        }
        func current() -> Bool { signInID == id && scope == captured && !Task.isCancelled }
        do {
            let code = try await SiloServerTrackers.shared.startSignIn(.trakt, auth: auth)
            guard current() else { return }
            signIn = SignInPrompt(userCode: code.userCode, verificationURL: code.verificationURL, expiresAt: code.expiresAt)
            var interval = code.interval
            while Date().addingTimeInterval(interval) < code.expiresAt {
                try await Task.sleep(for: .seconds(interval))
                guard current() else { return }
                let result: SiloServerTrackers.PollResult
                // Leaving Vivid to approve can drop a request. Keep waiting.
                do { result = try await SiloServerTrackers.shared.poll(.trakt, signIn: code, scope: captured, auth: auth) }
                catch ServerTrackerFailure.unavailable { continue }
                switch result {
                case .pending: continue
                case .slowDown: interval += 5
                case .connected: return
                case .expired: throw TraktFailure.signInTimedOut
                case .declined: throw TraktFailure.signInDenied
                }
            }
            throw TraktFailure.signInTimedOut
        } catch is CancellationError {
        } catch {
            if signInID == id { signInMessage = error.localizedDescription }
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
        signInTask = nil
        signInID = nil
        signIn = nil
    }

    private func runSignIn(id: UUID, scope captured: String) async {
        defer {
            if signInID == id {
                signInID = nil
                signInTask = nil
                signIn = nil
            }
        }
        func current() -> Bool { signInID == id && scope == captured && !Task.isCancelled }
        do {
            let authorization = try await client.requestDeviceCode()
            guard current() else { return }
            signIn = SignInPrompt(userCode: authorization.userCode, verificationURL: authorization.verificationURL,
                                  expiresAt: authorization.expiresAt)
            var interval = authorization.interval
            while Date().addingTimeInterval(interval) < authorization.expiresAt {
                try await Task.sleep(for: .seconds(interval))
                guard current() else { return }
                let poll: TraktTokenPoll
                // Leaving Vivid to approve can drop a request. Keep waiting.
                do { poll = try await client.pollToken(deviceCode: authorization.deviceCode) }
                catch TraktFailure.unavailable { continue }
                guard current() else {
                    if case .approved(let tokens) = poll { await client.revoke(token: tokens.accessToken) }
                    return
                }
                switch poll {
                case .pending: continue
                case .slowDown: interval += 5
                case .expired, .invalidCode, .alreadyUsed: throw TraktFailure.signInTimedOut
                case .denied: throw TraktFailure.signInDenied
                case .approved(let tokens):
                    try await finishSignIn(tokens, id: id, scope: captured)
                    return
                }
            }
            throw TraktFailure.signInTimedOut
        } catch is CancellationError {
        } catch {
            if signInID == id {
                signInMessage = (error as? TraktFailure ?? .unavailable).localizedDescription
            }
        }
    }

    private func finishSignIn(_ tokens: TraktTokens, id: UUID, scope captured: String) async throws {
        let accountID: String
        do { accountID = try await client.accountID(token: tokens.accessToken) }
        catch {
            await client.revoke(token: tokens.accessToken)
            throw error
        }
        guard signInID == id, scope == captured, loadedScope == captured else {
            await client.revoke(token: tokens.accessToken)
            throw CancellationError()
        }
        // Another account's checkpoint replaces the old one before its sign-in
        // is saved. Vivid may be closed between the two, and must never open
        // with this sign-in beside another account's waiting watches.
        let previous = state
        if state.accountID != accountID {
            state = state.carriedOver(to: accountID)
            do { try save() }
            catch {
                state = previous
                await client.revoke(token: tokens.accessToken)
                throw error
            }
        }
        var tokens = tokens
        tokens.accountID = accountID
        guard vault.write(tokens, scope: captured) else {
            state = previous
            try? save()
            await client.revoke(token: tokens.accessToken)
            throw TraktFailure.storage
        }
        if previous.accountID != accountID {
            cache = nil
            Self.removeCache(captured)
        }
        state.signInEnded = nil
        session?.close()
        session = TraktSession(scope: captured, tokens: tokens, vault: vault, client: client)
        revision = UUID()
        hasLocalConnection = true
        localStatus = String(localized: "Connected")
        nextSync = .distantPast
        try save()
        syncNow()
    }

    /// Removes the server's connection when the server syncs Trakt, and
    /// Vivid's own sign-in otherwise.
    func disconnect() async throws {
        reload()
        guard let scope else { throw TraktFailure.noProfile }
        cancelSignIn()
        if isServerManaged {
            guard let context = await SiloServerTrackers.activeContext(), context.scope == scope else { throw CancellationError() }
            try await SiloServerTrackers.shared.disconnect(.trakt, scope: scope, auth: context.auth)
            dropEndedSignIn(scope: scope)
            signInMessage = nil
            return
        }
        let wasEnded = state.signInEnded == true
        try endLocalSignIn(scope: scope)
        // Watches that waited for an ended sign-in go with it. A working
        // connection's unsent ones stay for the same account, as before.
        guard wasEnded else { return }
        state.signInEnded = nil
        state.pendingCompletions = [:]
        try save()
    }

    /// Deletes this device's sign-in and ends it on Trakt.
    private func endLocalSignIn(scope: String) throws {
        let previous = session?.tokens
        guard vault.delete(scope: scope) else { throw TraktFailure.storage }
        session?.close()
        session = nil
        revision = UUID()
        hasLocalConnection = false
        signInMessage = nil
        localStatus = String(localized: "Not connected")
        syncProgress = nil
        if let previous {
            let client = client
            Task { await client.revoke(token: previous.accessToken) }
        }
    }

    /// Removing a saved account removes its Trakt sign-in and sync state
    /// from this device. Trakt keeps the person's history and watchlist.
    ///
    /// False when Keychain refused to delete the sign-in, so the caller can
    /// have the deletion tried again.
    @discardableResult
    static func forget(scope: String) -> Bool {
        let vault = TraktTokenVault()
        if let tokens = vault.read(scope: scope) {
            let client = TraktClient()
            Task { await client.revoke(token: tokens.accessToken) }
        }
        let deleted = vault.delete(scope: scope)
        UserDefaults.standard.removeObject(forKey: checkpointKey(scope))
        removeCache(scope)
        guard TraktApp.isAvailable, shared.loadedScope == scope else { return deleted }
        shared.session?.close()
        shared.session = nil
        shared.loadedScope = nil
        shared.reload()
        return deleted
    }

    // MARK: Changes from Vivid

    /// The server owns Trakt for this profile: Vivid's sign-in on this
    /// device is ended and its sync state goes. Trakt keeps the person's
    /// history and watchlist, and the server carries on syncing them.
    /// A sign-in Keychain won't delete is tried again on the next check.
    private func retireLocalConnection(scope: String) {
        cancelSignIn()
        // A pass already under way stops here, even if the cleanup fails.
        revision = UUID()
        guard (try? endLocalSignIn(scope: scope)) != nil else { return }
        UserDefaults.standard.removeObject(forKey: Self.checkpointKey(scope))
        Self.removeCache(scope)
        state = Checkpoint()
        cache = nil
    }

    /// The server syncs Trakt for this profile now and sends its watches
    /// itself, so what waited for Vivid's own ended sign-in goes unsent.
    private func dropEndedSignIn(scope: String) {
        guard loadedScope == scope, waitsForSignIn else { return }
        UserDefaults.standard.removeObject(forKey: Self.checkpointKey(scope))
        Self.removeCache(scope)
        state = Checkpoint()
        cache = nil
        // A message about the server's own connection stays.
        if signInMessage == TraktFailure.signInExpired.localizedDescription { signInMessage = nil }
    }

    /// A connection the server keeps follows the server's own schedule.
    func syncNow() {
        guard !isServerManaged else { return }
        Task { await sync(force: true) }
    }

    // Only called after the originating server confirms a completed watch.
    // `watchedAt` is when it finished, which for a download can be days ago.
    func completedWatch(contentID: String, watchedAt: Date = Date(), expected: CapturedOrdinaryRequestAuth?) async {
        guard TraktApp.isAvailable, let expected, let current = await TokenStore.shared.captureOrdinaryRequestAuth(),
              current.account == expected.account, current.profileId == expected.profileId else { return }
        reload()
        if isServerManaged { dropEndedSignIn(scope: loadedScope ?? "") }
        guard hasLocalConnection || waitsForSignIn, state.exported[contentID] == nil else { return }
        if state.sendable[contentID] == nil {
            state.pendingCompletions[contentID] = PendingCompletion(watchedAt: ISO8601DateFormatter().string(from: watchedAt))
        }
        if waitsForSignIn { trimEndedQueue() }
        do {
            try save()
            nextSync = min(nextSync, Date().addingTimeInterval(Self.changeDelay))
        } catch { localStatus = String(localized: "Your server progress is saved. Trakt will try again later.") }
    }

    func watchlistChanged(expected: CapturedOrdinaryRequestAuth?) async {
        guard TraktApp.isAvailable, let expected, let current = await TokenStore.shared.captureOrdinaryRequestAuth(),
              current.account == expected.account, current.profileId == expected.profileId else { return }
        reload()
        guard hasLocalConnection else { return }
        localEdits += 1
        nextSync = min(nextSync, Date().addingTimeInterval(Self.changeDelay))
    }

    func run() async {
        guard TraktApp.isAvailable else { return }
        reload()
        // Coming back to Vivid checks again once 15 minutes have passed. A
        // failed sync's backoff still holds in `sync()`.
        nextSync = min(nextSync, (state.lastAttempt ?? .distantPast).addingTimeInterval(Self.foregroundInterval))
        // `sync()` asks the server who syncs Trakt, but only while signed in.
        if waitsForSignIn { await refreshServer() }
        while !Task.isCancelled {
            if hasLocalConnection { await sync() }
            await wakeup.wait(connected: hasLocalConnection)
        }
    }

    // MARK: Sync

    func sync(force: Bool = false) async {
        reload()
        let now = Date()
        guard TraktApp.isAvailable, hasLocalConnection, !isSyncing, let scope, now >= (state.retryAfter ?? .distantPast) else { return }
        // Sync now still waits a minute between runs. Every other check also
        // waits out a failure's backoff.
        if force {
            guard now >= (state.lastAttempt ?? .distantPast).addingTimeInterval(60) else { return }
            // Sync now tries held additions again, for someone who just made
            // room on Trakt.
            state.watchlistAddsHeldUntil = nil
            state.heldAdds = nil
        } else {
            guard now >= nextSync, now >= (state.backoffUntil ?? .distantPast) else { return }
        }
        let generation = revision
        let lastAttempt = state.lastAttempt
        guard let auth = await TokenStore.shared.captureOrdinaryRequestAuth(),
              let profile = auth.profileId, auth.accessToken != nil,
              self.scope == scope, revision == generation, !isSyncing else { return }
        // A Silo server that syncs Trakt for this profile owns it, so
        // Vivid's own sign-in goes. One that didn't say holds this pass back
        // rather than risk both syncing.
        if MediaServerProvider.forServerID(auth.account.serverId) == .silo {
            guard let context = await SiloServerTrackers.activeContext(), context.scope == scope,
                  context.auth.account == auth.account, context.auth.profileId == auth.profileId else { return }
            do {
                try await SiloServerTrackers.shared.refresh(scope: scope, auth: auth)
            } catch is CancellationError {
                return
            } catch {
                // A late failure is about the profile that asked, too, and
                // says nothing once another check has got further.
                guard self.scope == scope, revision == generation, !isSyncing,
                      state.lastAttempt == lastAttempt else { return }
                nextSync = Date().addingTimeInterval(120)
                if force { localStatus = ServerTrackerFailure.unavailable.localizedDescription }
                return
            }
        }
        guard self.scope == scope, revision == generation, !isSyncing,
              state.lastAttempt == lastAttempt else { return }
        if isServerManaged {
            retireLocalConnection(scope: scope)
            return
        }
        let identity = HTTPRequestIdentity(serverId: auth.account.serverId, serverURL: auth.account.serverURL,
                                           profileId: profile, clientFamily: "apple",
                                           credentialGenerationID: auth.account.credentialGenerationID)
        isSyncing = true
        defer { isSyncing = false; syncProgress = nil }
        localStatus = String(localized: "Syncing…")
        moreWatchlistWork = false
        watchlistFull = false
        moreHistoryWork = false
        state.lastAttempt = now
        nextSync = now.addingTimeInterval(Self.routineInterval)
        do {
            try save()
            syncProgress = TraktSyncProgress(step: 1, label: String(localized: "Reading your Trakt watchlist"))
            let (watchlist, watchlistChanged) = try await refreshWatchlist(scope: scope, generation: generation, auth: auth)
            // Watchlist first, so the server's watched state decides a
            // removal before Trakt hears about the latest watches.
            try await syncWatchlist(library: watchlist, changed: watchlistChanged, scope: scope,
                                    generation: generation, auth: auth, identity: identity)
            syncProgress = TraktSyncProgress(step: 3, label: String(localized: "Sending completed watches"))
            let (unresolved, unconfirmed) = try await exportCompletions(scope: scope, generation: generation,
                                                                        auth: auth, identity: identity)
            try await validate(scope: scope, revision: generation, auth: auth)
            state.lastSync = Date()
            state.failures = 0
            state.backoffUntil = nil
            state.signInEnded = nil
            try save()
            // The rest of the waiting watches go soon, whatever the status.
            if moreHistoryWork { nextSync = min(nextSync, Date().addingTimeInterval(Self.changeDelay)) }
            if watchlistFull {
                localStatus = String(localized: "Sync finished. Your Trakt watchlist is full, so some titles weren’t added. Make room on Trakt or upgrade your Trakt account.")
            } else if unconfirmed > 0 {
                localStatus = String(localized: "Sync finished. Trakt didn’t confirm \(unconfirmed) watched items. Check them on Trakt.")
            } else if unresolved > 0 {
                localStatus = String(localized: "Sync finished. \(unresolved) watched items could not be matched or confirmed and will be retried.")
            } else if moreHistoryWork {
                localStatus = TraktFailure.incomplete.localizedDescription
            } else {
                localStatus = moreWatchlistWork ? String(localized: "This batch is synced. More watchlist changes remain for the next check.") : String(localized: "Watched history and watchlist are synced.")
            }
        } catch is CancellationError {
            if revision == generation {
                try? save()
                localStatus = String(localized: "Connected. Sync paused.")
                // Leaving Vivid stopped it part-way. The next check finishes it.
                if Task.isCancelled { nextSync = .distantPast }
            }
        } catch {
            guard revision == generation else { return }
            handle(error, scope: scope)
        }
    }

    private func handle(_ error: Error, scope: String) {
        let failure = error as? TraktFailure
        let now = Date()
        switch failure {
        case .rateLimited(let retryAfter)?:
            nextSync = now.addingTimeInterval(max(retryAfter ?? 0, 5 * 60))
            state.backoffUntil = nextSync
        case .locked?, .forbidden?:
            state.retryAfter = now.addingTimeInterval(6 * 3600)
        case .accountLimit?:
            // Trying again won't help until the person makes room.
            nextSync = now.addingTimeInterval(24 * 3600)
            state.backoffUntil = nextSync
        case .unauthorised?, .signInExpired?:
            endSession(scope: scope, reason: .signInExpired)
            return
        default:
            state.failures += 1
            let backoff = min(2 * 3600, 5 * 60 * pow(2, Double(min(state.failures - 1, 5))))
            nextSync = now.addingTimeInterval(backoff)
            state.backoffUntil = nextSync
        }
        try? save()
        localStatus = failure?.localizedDescription ?? String(localized: "Sync interrupted. It will try again later.")
    }

    /// Keeps the latest watches waiting for an ended sign-in.
    private func trimEndedQueue() {
        let latestFirst = state.sendable.sorted { $0.value.watchedAt > $1.value.watchedAt }
        for (contentID, _) in latestFirst.dropFirst(Self.endedQueueLimit) { state.pendingCompletions[contentID] = nil }
    }

    /// The grant can't be used any more. The checkpoint stays, so signing
    /// in to the same Trakt account carries on from it, and watches finished
    /// until then keep joining its queue.
    private func endSession(scope: String, reason: TraktFailure) {
        guard self.scope == scope else { return }
        // Without a known account there's no telling whose watches they'd be.
        if !state.accountID.isEmpty {
            state.signInEnded = true
            trimEndedQueue()
        }
        try? save()
        // If Keychain refuses the delete, the refused pair isn't loaded again.
        if !vault.delete(scope: scope) { rejectedRefreshToken = session?.tokens.refreshToken }
        session?.close()
        session = nil
        revision = UUID()
        hasLocalConnection = false
        syncProgress = nil
        localStatus = String(localized: "Not connected")
        signInMessage = reason.localizedDescription
    }

    private func refreshWatchlist(scope: String, generation: UUID,
                                  auth: CapturedOrdinaryRequestAuth) async throws -> ([String: TraktWatchlistItem], Bool) {
        func validateContext() async throws {
            try await validate(scope: scope, revision: generation, auth: auth)
        }
        func read() async throws -> [String: TraktWatchlistItem] {
            var items: [String: TraktWatchlistItem] = [:]
            for kind in [TraktKind.movie, .show] {
                let page = try await authorised { try await self.client.watchlist(kind, token: $0) }
                try await validateContext()
                for item in page { items[item.key] = item }
            }
            return items
        }
        if cache == nil { cache = Self.readCache(scope) }
        if let cached = cache, cached.accountID != state.accountID { cache = nil }
        let current = try await authorised { try await self.client.activities(token: $0) }
        try await validateContext()
        let saved = cache?.unsettled == true ? nil : cache
        if let saved, !current.watchlistMoved(since: saved.activities) { return (saved.items, false) }
        var items = try await read()
        // A reply missing most of the watchlist is more likely a bad answer
        // than a mass removal, and trusting it would take those titles off
        // Vivid's watchlist too. It's read once more, and only a title missing
        // from both replies counts as gone.
        // Without the cache, which the system can clear, the baseline knows
        // which titles were there. One Vivid took off itself isn't expected.
        // That read may be the only one until the list changes, so then any
        // missing title is worth a second.
        let expected = saved.map { Set($0.items.keys) } ?? Set(state.watchlist.values.compactMap { entry in
            guard entry.remote, entry.sent != false else { return nil }
            return entry.ids.trakt.map { TraktWatchlistItem.key(kind: entry.kind, trakt: $0) }
        })
        var unsettled = false
        if (cache == nil && !expected.isSubset(of: items.keys))
            || TraktRemovalCheck.isSuspicious(expected: expected, present: Set(items.keys)) {
            items.merge(try await read()) { _, again in again }
            unsettled = TraktRemovalCheck.isSuspicious(expected: expected, present: Set(items.keys))
        }
        storeCache(WatchlistCache(accountID: state.accountID, activities: current, items: items,
                                  unsettled: unsettled ? true : nil), scope: scope)
        return (items, true)
    }

    private func syncWatchlist(library: [String: TraktWatchlistItem], changed: Bool, scope: String, generation: UUID,
                               auth: CapturedOrdinaryRequestAuth, identity: HTTPRequestIdentity) async throws {
        func validateContext() async throws {
            try await validate(scope: scope, revision: generation, auth: auth)
        }
        // Titles already identified in this pass. Emby's and Jellyfin's listings
        // identify theirs; one listed without an ID Vivid can use isn't here,
        // so it's asked for by itself, as every title is on Silo.
        var details: [String: Target] = [:]
        let listingsIdentify = MediaServerProvider.forServerID(auth.account.serverId) != .silo
        /// Every page, or for a title search with a limit, only until it has
        /// more results than that. A watchlist is never read with one.
        func catalog(path: String, query: [String: String] = [:], limit: Int? = nil) async throws -> [SyncCatalogPage.Row] {
            var items: [SyncCatalogPage.Row] = []
            var seen = Set<String>()
            var offset = 0
            var snapshot: String?
            for page in 0..<100 {
                try await validateContext()
                var q = query.merging(["offset": String(offset), "limit": "100"]) { _, new in new }
                if let snapshot { q["snapshot"] = snapshot }
                let raw = try await HTTPClient.shared.requestData(method: "GET", path: path, query: q, requestIdentity: identity)
                let response = try Self.decoder().decode(SyncCatalogPage.self, from: raw.data)
                try await validateContext()
                if snapshot == nil { snapshot = response.snapshot }
                for item in response.items {
                    guard seen.insert(item.contentId).inserted else { throw TraktFailure.incomplete }
                    items.append(item)
                    if listingsIdentify, let kind = Self.kind(item.type), let started = item.started {
                        let ids = TraktIDs(tmdb: item.tmdbId, imdb: item.imdbId, tvdb: item.tvdbId)
                        if ids.hasExternal { details[item.contentId] = Target(kind: kind, ids: ids, started: started) }
                    }
                }
                if let limit, items.count > limit { return items }
                offset += response.items.count
                let more = response.hasMore ?? (response.total.map { offset < $0 } ?? (response.items.count == 100))
                if !more { return items }
                guard !response.items.isEmpty, page < 99 else { throw TraktFailure.incomplete }
            }
            throw TraktFailure.incomplete
        }
        var missingDetails = Set<String>()
        func target(_ contentID: String) async throws -> Target? {
            try await validateContext()
            if let cached = details[contentID] { return cached }
            if missingDetails.contains(contentID) { return nil }
            do {
                let raw = try await HTTPClient.shared.requestData(method: "GET", path: "/api/v1/catalog/items/\(contentID)",
                    requestIdentity: identity)
                let item = try Self.decoder().decode(ItemDetail.self, from: raw.data)
                try await validateContext()
                guard let kind = Self.kind(item.type) else { missingDetails.insert(contentID); return nil }
                let data = item.userData
                let started = data?.played == true || data?.isInProgress == true || (data?.positionSeconds ?? 0) > 0
                let resolved = Target(kind: kind, ids: TraktIDs(tmdb: item.tmdbId, imdb: item.imdbId, tvdb: item.tvdbId),
                                      started: started)
                details[contentID] = resolved
                return resolved
            } catch HTTPError.http(statusCode: 404, body: _) {
                // A late 404 is about the profile that asked, too.
                try await validateContext()
                missingDetails.insert(contentID)
                return nil
            }
        }
        /// A series' own watched flag means every episode is watched and its
        /// position is always 0, so whether any of it has been watched comes
        /// from its seasons. Nil when they can't be read, so the removal is
        /// left for the next check rather than decided on a guess.
        func seriesStarted(_ contentID: String) async throws -> Bool? {
            try await validateContext()
            do {
                let raw = try await HTTPClient.shared.requestData(method: "GET",
                    path: "/api/v1/catalog/series/\(contentID)/seasons", requestIdentity: identity)
                let seasons = try Self.decoder().decode(SeasonsResponse.self, from: raw.data).seasons
                try await validateContext()
                return TraktWatchlistPolicy.seriesStarted(seasons.map(\.userData))
            } catch let error as TraktFailure { throw error }
            catch is CancellationError { throw CancellationError() }
            catch {
                try await validateContext()
                return nil
            }
        }

        // The watchlist just read is already saved, so the next check won't see
        // what moved. If this pass stops part-way, that check does it again.
        if changed {
            state.watchlistWorkPending = true
            try save()
        }

        // On Emby and Jellyfin the watchlist is Vivid's own, shared through
        // iCloud. Take in other devices' changes first, so a title removed
        // elsewhere isn't read as still wanted here and sent back.
        let localEditsAtStart = localEdits
        await VividCloudPreferences.shared.refreshProviderWatchlists()
        try await validateContext()
        let removedElsewhere = VividCloudPreferences.shared.removedProviderWatchlistIDs()
        let confirmedLocal = Set(state.watchlist.filter { $0.value.local }.keys)
        // Silo's listing leaves fully watched series out, so a title the last
        // pass confirmed is asked about before it counts as removed.
        let local = try await SyncWatchlistEntries.complete(
            listed: Set(try await catalog(path: "/api/v1/watchlist").map(\.contentId)),
            alsoCheck: confirmedLocal, auth: auth, identity: identity, validate: validateContext)
        let now = Date()
        let fullCheckDue = now >= (state.lastFullWatchlistCheck ?? .distantPast).addingTimeInterval(24 * 3600)
        // Nothing moved on either side: no server lookups and no writes.
        let held = (state.watchlistAddsHeldUntil ?? .distantPast) > now ? state.heldAdds ?? [] : []
        guard changed || local.subtracting(state.skipped).subtracting(state.unmapped).subtracting(held) != confirmedLocal || fullCheckDue
                || state.watchlistWorkPending else { return }
        syncProgress = TraktSyncProgress(step: 2, label: String(localized: "Checking watchlist matches"))

        // Match each watchlist title with a Trakt watchlist entry by exact
        // ID. A title that matches more than one is left alone.
        var remoteKeys: [String: String] = [:]
        var targets: [String: Target] = [:]
        var skipped = Set<String>()
        var ambiguous = Set<String>()
        let tracked = local.union(state.watchlist.filter { $0.value.local || $0.value.remote }.keys).sorted()
        for (index, id) in tracked.enumerated() {
            syncProgress = TraktSyncProgress(step: 2, label: String(localized: "Checking watchlist matches"),
                                             completed: index, total: tracked.count)
            guard let found = try await target(id) else { skipped.insert(id); continue }
            targets[id] = found
            if let known = state.watchlist[id], known.kind == found.kind, let trakt = known.ids.trakt {
                let key = TraktWatchlistItem.key(kind: found.kind, trakt: trakt)
                if library[key] != nil { remoteKeys[id] = key }
                continue
            }
            let matches = library.values.filter { $0.kind == found.kind && $0.ids.matches(found.ids) }
            if matches.count == 1 { remoteKeys[id] = matches[0].key } else if matches.count > 1 { ambiguous.insert(id) }
        }
        state.skipped = skipped.intersection(local)

        // Trakt watchlist titles Vivid hasn't matched yet are searched for
        // on the server by title, and kept only on an exact ID match.
        let known = Set(remoteKeys.values).union(state.watchlist.values.compactMap { entry in
            entry.ids.trakt.map { TraktWatchlistItem.key(kind: entry.kind, trakt: $0) }
        })
        let unmatched = library.values.filter { !known.contains($0.key) && $0.ids.hasExternal }.sorted { $0.key < $1.key }
        var searches = 0
        for row in unmatched {
            if let searched = state.unmatched[row.key], now.timeIntervalSince(searched) < 24 * 3600 { continue }
            let title = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            guard searches < 20 else { moreWatchlistWork = true; break }
            searches += 1
            syncProgress = TraktSyncProgress(step: 2, label: String(localized: "Matching \(title)"))
            let candidates = try await catalog(path: "/api/v1/catalog",
                query: ["q": title, "type": row.kind == .movie ? "movie" : "series"], limit: 100)
            // Never choose from a truncated candidate set or a huge ambiguous title.
            var matches: [String: Target] = [:]
            if candidates.count <= 100 {
                for candidate in candidates {
                    if let found = try await target(candidate.contentId), found.kind == row.kind, found.ids.matches(row.ids) {
                        matches[candidate.contentId] = found
                    }
                }
            }
            if matches.count == 1, let match = matches.first, remoteKeys[match.key] == nil, !ambiguous.contains(match.key) {
                targets[match.key] = match.value
                remoteKeys[match.key] = row.key
                state.unmatched.removeValue(forKey: row.key)
            } else {
                state.unmatched[row.key] = now
            }
        }
        state.unmatched = state.unmatched.filter { library[$0.key] != nil }

        // Each title's new baseline. A title with a pending write keeps its
        // old one until the write is confirmed, so a failed write is tried
        // again on the next sync.
        var remoteAdds: [(String, TraktListItem, WatchlistEntry)] = []
        var remoteRemoves: [(String, TraktListItem, WatchlistEntry)] = []
        var localWrites: [(String, Bool, WatchlistEntry)] = []
        var mutations = 0
        var localRemovals = 0
        var removalsWait = false
        var goneFromBoth: [String: WatchlistEntry] = [:]
        let keyCounts = Dictionary(remoteKeys.values.map { ($0, 1) }, uniquingKeysWith: +)
        var unmapped = Set<String>()
        for (index, entry) in targets.sorted(by: { $0.key < $1.key }).enumerated() {
            let (id, found) = entry
            syncProgress = TraktSyncProgress(step: 2, label: String(localized: "Syncing watchlist changes"),
                                             completed: index, total: targets.count)
            guard !ambiguous.contains(id) else { continue }
            let key = remoteKeys[id]
            // Two server titles matched to one Trakt title are left alone.
            if let key, keyCounts[key, default: 0] > 1 { continue }
            let remote = key.flatMap { library[$0] }
            let previous = state.watchlist[id]
            let isLocal = local.contains(id)
            let sendable = remote != nil || found.ids.hasExternal
            // No ID Trakt could match. The old baseline stays, so the title
            // is offered once the server identifies it.
            guard sendable else {
                if isLocal { unmapped.insert(id) }
                continue
            }
            // With no record of this title yet, Trakt still listing it would
            // read as a title to add. It was removed in Vivid, perhaps on
            // another device, so it is left alone on both sides.
            if previous == nil, !isLocal, remote != nil, removedElsewhere.contains(id) { continue }
            let previousRemote = previous.map { $0.sent == (remote != nil) ? (remote != nil) : $0.remote }
            var action = TraktWatchlistPolicy.action(local: isLocal, remote: remote != nil, sendable: sendable,
                started: found.started, previousLocal: previous?.local, previousRemote: previousRemote)
            // Trakt takes a show off its watchlist once it's started, which
            // a series' own flags don't show, so its seasons decide.
            if action == .removeLocal, found.kind == .show, state.startedSeries?[id] == nil {
                switch try await seriesStarted(id) {
                case true?: action = .none
                case false?: break
                case nil:
                    // Unknown for now: the baseline stays, so the next check
                    // sees the removal again.
                    moreWatchlistWork = true
                    removalsWait = true
                    continue
                }
            } else if action == .removeLocal, found.kind == .show {
                action = .none
            }
            // Jellyfin 12 keeps a place on each version of a film, and its
            // listing shows only one, so the film's own answer decides.
            if action == .removeLocal, found.kind == .movie,
               MediaServerProvider.forServerID(auth.account.serverId) == .jellyfin {
                details[id] = nil
                switch try await target(id)?.started {
                case true?: action = .none
                case false?: break
                case nil:
                    // As for a series, the next check sees the removal again.
                    moreWatchlistWork = true
                    removalsWait = true
                    continue
                }
            }
            // While Trakt's list limit holds additions, they wait unrecorded,
            // so they're sent once the hold ends.
            if action == .addRemote, let held = state.watchlistAddsHeldUntil, held > Date() {
                watchlistFull = true
                state.heldAdds = (state.heldAdds ?? []).union([id])
                continue
            }
            if action != .none {
                // A limited batch bounds the effect of any one sync.
                guard mutations < 32, action != .removeLocal || localRemovals < 10 else {
                    moreWatchlistWork = true
                    if action == .removeLocal { removalsWait = true }
                    continue
                }
                mutations += 1
            }
            var ids = found.ids
            ids.trakt = remote?.trakt ?? (previous?.kind == found.kind ? previous?.ids.trakt : nil)
            var updated = WatchlistEntry(kind: found.kind, ids: ids, local: isLocal, remote: remote != nil)
            switch action {
            case .none:
                if previous?.local == true, previous?.remote == true, !isLocal, remote == nil {
                    goneFromBoth[id] = updated
                } else {
                    state.watchlist[id] = updated
                }
            case .addRemote:
                updated.sent = true
                remoteAdds.append((id, TraktListItem(kind: found.kind, ids: ids), updated))
            case .removeRemote:
                if let remote {
                    updated.local = false
                    updated.sent = false
                    remoteRemoves.append((id, TraktListItem(kind: remote.kind, ids: remote.ids), updated))
                }
            case .addLocal:
                updated.local = true
                localWrites.append((id, true, updated))
            case .removeLocal:
                localRemovals += 1
                updated.local = false
                localWrites.append((id, false, updated))
            }
        }
        // While the rest of a big drop waits, Trakt's list may still turn out
        // wrong. A title also taken off in Vivid keeps its baseline until
        // then, so a list that comes back has it removed rather than restored.
        if !removalsWait { state.watchlist.merge(goneFromBoth) { _, updated in updated } }
        try save()

        // Trakt writes, one batch each. `remote` in each baseline is what
        // Trakt showed before the write; the next watchlist read confirms it.
        if !remoteAdds.isEmpty {
            // A title Trakt can't find comes back in not_found and isn't
            // offered again until it leaves and rejoins the watchlist. Over
            // the account's list limit, Trakt turns the whole batch down with
            // a 420: nothing is recorded, and additions wait a day.
            do {
                _ = try await authorised { try await self.client.addToWatchlist(remoteAdds.map(\.1), token: $0) }
                try await validateContext()
                for (id, _, updated) in remoteAdds { state.watchlist[id] = updated }
                state.watchlistAddsHeldUntil = nil
                state.heldAdds = nil
            } catch TraktFailure.accountLimit {
                try await validateContext()
                watchlistFull = true
                state.watchlistAddsHeldUntil = Date().addingTimeInterval(24 * 60 * 60)
                state.heldAdds = Set(remoteAdds.map(\.0))
            }
            try save()
        }
        if !remoteRemoves.isEmpty {
            _ = try await authorised { try await self.client.removeFromWatchlist(remoteRemoves.map(\.1), token: $0) }
            try await validateContext()
            for (id, _, updated) in remoteRemoves { state.watchlist[id] = updated }
            try save()
        }
        // A watchlist change made in Vivid while this pass ran wins: these
        // writes were planned from the list before it, so they wait for the
        // next pass, which reads the list again.
        if !localWrites.isEmpty, localEdits != localEditsAtStart {
            moreWatchlistWork = true
        } else if !localWrites.isEmpty {
            var wrote = false
            // Readers reload even if a later write fails.
            defer {
                if wrote {
                    ResponseCache.shared.remove(CacheKey.watchlist)
                    ResponseCache.shared.invalidateAllItemMetadata()
                    watchlistRevision += 1
                }
            }
            for (id, present, _) in localWrites {
                guard localEdits == localEditsAtStart else { moreWatchlistWork = true; break }
                _ = try await HTTPClient.shared.requestData(method: present ? "PUT" : "DELETE",
                    path: "/api/v1/watchlist/\(id)", requestIdentity: identity)
                wrote = true
                try await validateContext()
            }
            // Read the server back. A failed write never moves the baseline,
            // and one the read-back doesn't show yet is checked again soon.
            syncProgress = TraktSyncProgress(step: 2, label: String(localized: "Verifying watchlist changes"))
            // An added title Silo's listing hides still counts as added.
            let confirmed = try await SyncWatchlistEntries.complete(
                listed: Set(try await catalog(path: "/api/v1/watchlist").map(\.contentId)),
                alsoCheck: localWrites.filter { $0.1 }.map { $0.0 },
                auth: auth, identity: identity, validate: validateContext)
            for (id, present, updated) in localWrites {
                if confirmed.contains(id) == present { state.watchlist[id] = updated } else { moreWatchlistWork = true }
            }
        }
        state.watchlist = state.watchlist.filter { $0.value.local || $0.value.remote }
        state.unmapped = unmapped
        if !moreWatchlistWork { state.lastFullWatchlistCheck = now }
        state.watchlistWorkPending = moreWatchlistWork
        try save()
        if !moreWatchlistWork, var settled = cache, settled.unsettled == true {
            settled.unsettled = nil
            storeCache(settled, scope: scope)
        }
    }

    private func exportCompletions(scope: String, generation: UUID, auth: CapturedOrdinaryRequestAuth,
                                   identity: HTTPRequestIdentity) async throws -> (Int, Int) {
        func validateContext() async throws {
            try await validate(scope: scope, revision: generation, auth: auth)
        }
        func detail(_ contentID: String) async throws -> ItemDetail? {
            do {
                let raw = try await HTTPClient.shared.requestData(method: "GET",
                    path: "/api/v1/catalog/items/\(contentID)", requestIdentity: identity)
                let item = try Self.decoder().decode(ItemDetail.self, from: raw.data)
                try await validateContext()
                return item
            } catch HTTPError.http(statusCode: 404, body: _) {
                // The caller counts this as a try, in the queue of the
                // profile that asked and no other.
                try await validateContext()
                return nil
            }
        }
        /// True while it's kept for another try.
        @discardableResult func retryLater(_ contentID: String) -> Bool {
            state.pendingCompletions[contentID]?.attempts += 1
            // A title Trakt or the server never matches isn't retried forever.
            if (state.pendingCompletions[contentID]?.attempts ?? 0) >= 5 {
                state.pendingCompletions.removeValue(forKey: contentID)
                return false
            }
            return true
        }
        let pending = state.sendable.sorted { $0.value.watchedAt < $1.value.watchedAt }.prefix(50)
        // More than one batch waiting: the rest go on the next check.
        moreHistoryWork = state.sendable.count > pending.count
        guard !pending.isEmpty else { return (0, 0) }
        var entries: [TraktHistoryEntry] = []
        var owners: [String] = []
        var ownerSeries: [String?] = []
        var series: [String: TraktIDs] = [:]
        var unresolved = 0
        for (index, (contentID, completion)) in pending.enumerated() {
            syncProgress = TraktSyncProgress(step: 3, label: String(localized: "Sending completed watches"),
                                             completed: index, total: pending.count)
            try await validateContext()
            guard let item = try await detail(contentID) else { if retryLater(contentID) { unresolved += 1 }; continue }
            guard item.type == "movie" || item.type == "episode" else {
                state.pendingCompletions.removeValue(forKey: contentID)
                continue
            }
            guard item.userData?.played == true else {
                if item.userData?.played == false { state.pendingCompletions.removeValue(forKey: contentID) }
                else if retryLater(contentID) { unresolved += 1 }
                continue
            }
            let entry: TraktHistoryEntry?
            if item.type == "movie" {
                let ids = TraktIDs(tmdb: item.tmdbId, imdb: item.imdbId, tvdb: item.tvdbId)
                entry = ids.hasExternal ? TraktHistoryEntry(ids: ids, season: nil, episode: nil, watchedAt: completion.watchedAt) : nil
            } else if let seriesID = item.seriesId, let season = item.seasonNumber, let episode = item.episodeNumber,
                      season >= 0, episode > 0 {
                if series[seriesID] == nil, let show = try await detail(seriesID) {
                    series[seriesID] = TraktIDs(tmdb: show.tmdbId, imdb: show.imdbId, tvdb: show.tvdbId)
                }
                let ids = series[seriesID] ?? TraktIDs()
                entry = ids.hasExternal ? TraktHistoryEntry(ids: ids, season: season, episode: episode, watchedAt: completion.watchedAt) : nil
            } else { entry = nil }
            guard let entry else { if retryLater(contentID) { unresolved += 1 }; continue }
            entries.append(entry)
            owners.append(contentID)
            ownerSeries.append(item.type == "episode" ? item.seriesId : nil)
        }
        // Reading the titles took time, and these are this account's watches:
        // another may have signed in on this profile since.
        try await validateContext()
        try save()
        guard !entries.isEmpty else { return (unresolved, 0) }
        // Trakt records every play it's sent, so an accepted batch is never
        // sent again; only entries Trakt couldn't find are retried. A batch
        // whose reply was lost after it may have arrived comes back as
        // accepted but unconfirmed, so it isn't sent twice either.
        // The send and its record run to the end even if this sync is
        // cancelled (Vivid going to the background) or the profile changes
        // meanwhile: once Trakt has the plays, forgetting that would send
        // them again.
        // This profile's own session, so a switch can't send these plays
        // with another profile's sign-in.
        guard let session, session.scope == scope else { throw CancellationError() }
        let client = client
        let sentAccount = state.accountID
        let result = try await Task { try await session.authorised { try await client.addHistory(entries, token: $0) } }.value
        var checkpoint = loadedScope == scope ? state : Self.readCheckpoint(scope)
        // Another Trakt account signed in on this profile meanwhile: this
        // reply is about the old one, so it changes nothing for the new one.
        guard checkpoint.accountID == sentAccount else { return (0, 0) }
        for (index, contentID) in owners.enumerated() {
            if result.accepted.contains(index) {
                checkpoint.pendingCompletions.removeValue(forKey: contentID)
                checkpoint.exported[contentID] = Date()
                if let seriesID = ownerSeries[index] { checkpoint.startedSeries = (checkpoint.startedSeries ?? [:]).merging([seriesID: Date()]) { _, new in new } }
            } else {
                checkpoint.pendingCompletions[contentID]?.attempts += 1
                // A title Trakt or the server never matches isn't retried forever.
                if (checkpoint.pendingCompletions[contentID]?.attempts ?? 0) >= 5 {
                    checkpoint.pendingCompletions.removeValue(forKey: contentID)
                } else {
                    unresolved += 1
                }
            }
        }
        if checkpoint.exported.count > 2000 {
            let keep = checkpoint.exported.sorted { $0.value > $1.value }.prefix(2000)
            checkpoint.exported = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        if let started = checkpoint.startedSeries, started.count > 2000 {
            checkpoint.startedSeries = Dictionary(uniqueKeysWithValues: started.sorted { $0.value > $1.value }.prefix(2000).map { ($0.key, $0.value) })
        }
        if loadedScope == scope { state = checkpoint }
        Self.writeCheckpoint(checkpoint, scope: scope)
        try await validateContext()
        return (unresolved, result.unconfirmed)
    }

    // MARK: Tokens and requests

    private func authorised<T>(_ call: (String) async throws -> T) async throws -> T {
        guard let session else { throw TraktFailure.signInRequired }
        return try await session.authorised(call)
    }

    private func validate(scope: String, revision: UUID, auth: CapturedOrdinaryRequestAuth) async throws {
        try Task.checkCancellation()
        guard self.scope == scope, self.revision == revision, hasLocalConnection,
              let current = await TokenStore.shared.captureOrdinaryRequestAuth(),
              current.account == auth.account, current.profileId == auth.profileId,
              current.accessToken != nil else { throw CancellationError() }
        try Task.checkCancellation()
        guard self.scope == scope, self.revision == revision else { throw CancellationError() }
    }

    private static func readCheckpoint(_ scope: String) -> Checkpoint {
        UserDefaults.standard.data(forKey: checkpointKey(scope))
            .flatMap { try? JSONDecoder().decode(Checkpoint.self, from: $0) } ?? Checkpoint()
    }

    /// A deleted account's checkpoint isn't brought back.
    private static func writeCheckpoint(_ checkpoint: Checkpoint, scope: String) {
        guard let data = try? JSONEncoder().encode(checkpoint),
              UserDefaults.standard.object(forKey: checkpointKey(scope)) != nil || TraktTokenVault().read(scope: scope) != nil
        else { return }
        UserDefaults.standard.set(data, forKey: checkpointKey(scope))
    }

    private func save() throws {
        guard let scope = loadedScope, scope == self.scope else { throw CancellationError() }
        UserDefaults.standard.set(try JSONEncoder().encode(state), forKey: Self.checkpointKey(scope))
    }

    private func storeCache(_ value: WatchlistCache, scope: String) {
        cache = value
        guard let url = Self.cacheURL(scope), let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: [.atomic])
    }

    private static func readCache(_ scope: String) -> WatchlistCache? {
        guard let url = cacheURL(scope), let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONDecoder().decode(WatchlistCache.self, from: data)).flatMap { $0.isChecked == true ? $0 : nil }
    }

    private static func removeCache(_ scope: String) {
        guard let url = cacheURL(scope) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func kind(_ type: String) -> TraktKind? {
        switch type {
        case "movie": .movie
        case "series": .show
        default: nil
        }
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}
#endif
