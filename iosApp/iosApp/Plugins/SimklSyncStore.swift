#if os(iOS) || os(tvOS)
import Foundation
import Observation

/// Simkl sign-in and sync for the active server account and profile.
///
/// Each device signs in on its own. Refreshing a Simkl sign-in ends the
/// previous access token, so one sign-in shared through the iCloud vault
/// would keep cutting the other devices off. The tokens stay in this
/// device's Keychain and never join the vault.
@Observable @MainActor
final class SimklSyncStore {
    static let shared = SimklSyncStore()

    struct SignInPrompt: Equatable {
        let userCode: String
        let verificationURL: URL
        let completeURL: URL?
        let expiresAt: Date
        var approvalURL: URL { completeURL ?? verificationURL }
    }

    /// Vivid's own sign-in for this profile, in this device's Keychain.
    private(set) var hasLocalConnection = false {
        didSet { wakeup.wake() }
    }
    private let wakeup = TrackerSyncWakeup()
    private(set) var isSyncing = false
    private(set) var signIn: SignInPrompt?
    private(set) var signInMessage: String?
    private(set) var syncProgress: SimklSyncProgress?
    private(set) var localStatus = String(localized: "Not connected")
    private(set) var watchlistRevision = 0

    /// Connected here or on the profile's Silo server.
    var isConnected: Bool { hasLocalConnection || isServerManaged }
    /// The profile's Silo server syncs Simkl itself, so Vivid doesn't.
    var isServerManaged: Bool { SiloServerTrackers.shared.isConnected(.simkl, scope: loadedScope) }
    /// Sign-in sets Simkl up on the profile's Silo server.
    var connectsOnServer: Bool { !hasLocalConnection && SiloServerTrackers.shared.offers(.simkl, scope: loadedScope) }
    var status: String {
        isServerManaged ? SiloServerTrackers.shared.status(.simkl, scope: loadedScope) : localStatus
    }

    private let keychain = SharedKeychain(audience: .currentUser)
    private let client: SimklClient
    private var loadedScope: String?
    private var tokens: SimklTokens?
    private var revision = UUID()
    private var nextSync = Date.distantPast
    private var state = Checkpoint()
    private var cache: LibraryCache?
    private var signInTask: Task<Void, Never>?
    private var signInID: UUID?
    private var moreWatchlistWork = false

    // Simkl asks apps to sync on launch and after changes, a few times an
    // hour at most. Its daily allowance is shared with the person's other apps.
    private static let foregroundInterval: TimeInterval = 15 * 60
    private static let routineInterval: TimeInterval = 60 * 60
    private static let changeDelay: TimeInterval = 90
    /// How many watches wait for an ended sign-in. The oldest go first.
    private static let endedQueueLimit = 500
    private static let quotaFloor = 20

    struct Checkpoint: Codable {
        var accountID = 0
        var watchlist: [String: WatchlistEntry] = [:]
        var pendingCompletions: [String: PendingCompletion] = [:]
        var exported: [String: Date] = [:]
        /// Simkl Plan to Watch titles not found on the server, and when.
        var unmatched: [Int: Date] = [:]
        /// Watchlist entries that aren't a movie or series, or can't be read.
        var skipped: Set<String> = []
        /// Watchlist titles not matched to a Simkl title yet.
        var unmapped: Set<String> = []
        /// The last watchlist pass left work for the next check: a failed or
        /// deferred lookup, or more changes than one pass makes.
        var watchlistWorkPending = false
        var retryAfter: Date?
        var lastAttempt: Date?
        var lastSync: Date?
        var lastFullWatchlistCheck: Date?
        var failures = 0
        /// Only Sync now runs before a failed sync's backoff ends, even
        /// after Vivid is opened again.
        var backoffUntil: Date?
        /// Simkl ended the sign-in to `accountID`. Watches finished until the
        /// person signs in again wait here, for that account only.
        var signInEnded: Bool?

        /// Watches Vivid may send. One whose account isn't known never is.
        var sendable: [String: PendingCompletion] { pendingCompletions.filter { $0.value.ownerUnknown != true } }

        /// What a sign-in to `account` carries on from. Another account's
        /// checkpoint goes. Watches saved without an account could be
        /// anyone's, so they're kept, but never sent.
        func carriedOver(to account: Int) -> Checkpoint {
            guard accountID != account else { return self }
            var next = Checkpoint(accountID: account)
            next.pendingCompletions = pendingCompletions.filter { accountID == 0 || $0.value.ownerUnknown == true }.mapValues {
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
        /// It was saved without the Simkl account it belongs to.
        var ownerUnknown: Bool?
    }
    /// What the last sync confirmed. `remote` only ever comes from reading
    /// the Simkl library, never from Vivid's own writes.
    struct WatchlistEntry: Codable {
        var kind: SimklKind
        var ids: SimklIDs
        var local: Bool
        var remote: Bool
        var lookedUpAt: Date?
        /// The library type Simkl listed it under. Nil in a baseline saved
        /// before this was kept.
        var type: String?
        /// What Vivid last asked Simkl for: true after an addition Simkl took,
        /// false after a removal. The next read that shows it is Vivid's own
        /// change, not one made on Simkl, so a change in Vivid since then
        /// still goes through.
        var sent: Bool?
    }
    /// The library and the activities snapshot it reflects, kept together
    /// in Caches. If the system clears it, the next sync reads it again.
    struct LibraryCache: Codable {
        var accountID: Int
        var activities: SimklActivities
        var items: [Int: SimklLibraryItem]
        /// Most of the library was missing, twice, and the removals aren't
        /// all made yet, so the next check reads it again before making more.
        var unsettled: Bool?
        /// Titles the ID list still had but a full read left out. What's kept
        /// of them may be old, such as whether they've been watched.
        var unconfirmed: Set<Int>?
        /// Reading the whole library again left out a title the ID list still
        /// has, so it isn't read just for that title before this.
        var rereadAfter: Date?
        /// Nil in one from App Store 1.0.3 and earlier, which could save a library
        /// Vivid now reads twice before believing. Such a cache isn't used.
        var isChecked: Bool? = true
    }
    private struct Target {
        let kind: SimklKind
        let ids: SimklIDs
    }

    /// The simulation in `scripts/ci/check-simkl-sync.sh` passes a client
    /// pointed at a fake Simkl.
    init(client: SimklClient = SimklClient()) {
        self.client = client
    }

    var contextKey: String { scope ?? "signed-out" }
    private var scope: String? {
        guard let account = VividCloudPreferences.matchingActiveAccount,
              let profile = account.profile?.id else { return nil }
        return VividCloudPreferences.pluginScope(server: account.serverID, user: account.userID, profile: profile)
    }
    private static func tokenKey(_ scope: String) -> String { "vivid.simkl.tokens.v1." + scope }
    private static func checkpointKey(_ scope: String) -> String { "vivid.simkl.state.v1." + scope }
    private static func cacheURL(_ scope: String) -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = caches.appendingPathComponent("Simkl", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("library-v1-\(scope).json")
    }

    func reload() {
        let current = scope
        let storedTokens = current.flatMap { Self.readTokens(Self.tokenKey($0), keychain) }
        guard loadedScope != current || tokens != storedTokens else { return }
        if loadedScope != current {
            cancelSignIn()
            signInMessage = nil
        }
        revision = UUID()
        syncProgress = nil
        loadedScope = current
        tokens = storedTokens
        cache = nil
        state = current.flatMap { UserDefaults.standard.data(forKey: Self.checkpointKey($0)) }
            .flatMap { try? JSONDecoder().decode(Checkpoint.self, from: $0) } ?? Checkpoint()
        // A power cut can lose settings saved just before it, but not what's
        // in Keychain: the sign-in says whose checkpoint this has to be.
        if let account = storedTokens?.accountID { state = state.carriedOver(to: account) }
        hasLocalConnection = tokens != nil
        localStatus = hasLocalConnection ? String(localized: "Connected") : String(localized: "Not connected")
        if waitsForSignIn, signInTask == nil { signInMessage = SimklFailure.signInExpired.localizedDescription }
        nextSync = state.sendable.isEmpty
            ? (state.lastAttempt ?? .distantPast).addingTimeInterval(Self.foregroundInterval) : .distantPast
    }

    /// Simkl ended this profile's sign-in and the person hasn't signed in
    /// again or disconnected.
    var waitsForSignIn: Bool { !hasLocalConnection && state.signInEnded == true }

    // MARK: Sign-in

    /// Asks the profile's Silo server whether it syncs Simkl itself. When it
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
        guard let captured = scope else { signInMessage = SimklFailure.noProfile.localizedDescription; return }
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
                return end(SimklFailure.noProfile.localizedDescription)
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
            if SiloServerTrackers.shared.offers(.simkl, scope: captured) {
                await runServerSignIn(id: id, scope: captured, auth: context.auth)
                if isServerManaged { dropEndedSignIn(scope: captured) }
                return
            }
        }
        guard SimklApp.isAvailable else { return end(SimklFailure.notConfigured.localizedDescription) }
        await runSignIn(id: id, scope: captured)
    }

    /// The same code sign-in, but the server asks Simkl for the code and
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
            let code = try await SiloServerTrackers.shared.startSignIn(.simkl, auth: auth)
            guard current() else { return }
            signIn = SignInPrompt(userCode: code.userCode, verificationURL: code.verificationURL,
                                  completeURL: nil, expiresAt: code.expiresAt)
            var interval = code.interval
            while Date().addingTimeInterval(interval) < code.expiresAt {
                try await Task.sleep(for: .seconds(interval))
                guard current() else { return }
                let result: SiloServerTrackers.PollResult
                // Leaving Vivid to approve can drop a request. Keep waiting.
                do { result = try await SiloServerTrackers.shared.poll(.simkl, signIn: code, scope: captured, auth: auth) }
                catch ServerTrackerFailure.unavailable { continue }
                switch result {
                case .pending: continue
                case .slowDown: interval += 5
                case .connected: return
                case .expired, .declined: throw SimklFailure.signInTimedOut
                }
            }
            throw SimklFailure.signInTimedOut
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
                                  completeURL: authorization.completeURL, expiresAt: authorization.expiresAt)
            var interval = authorization.interval
            // Simkl sends no signal for a declined request, so the code's
            // own expiry ends the wait.
            while Date().addingTimeInterval(interval) < authorization.expiresAt {
                try await Task.sleep(for: .seconds(interval))
                guard current() else { return }
                let poll: SimklTokenPoll
                // Leaving Vivid to approve can drop a request. Keep waiting.
                do { poll = try await client.pollToken(deviceCode: authorization.deviceCode) }
                catch SimklFailure.unavailable { continue }
                guard current() else {
                    if case .approved(let tokens) = poll { await client.revoke(token: tokens.refreshToken) }
                    return
                }
                switch poll {
                case .pending: continue
                case .slowDown: interval += 5
                case .expired: throw SimklFailure.signInTimedOut
                case .approved(let tokens):
                    try await finishSignIn(tokens, id: id, scope: captured)
                    return
                }
            }
            throw SimklFailure.signInTimedOut
        } catch is CancellationError {
        } catch {
            if signInID == id {
                signInMessage = (error as? SimklFailure ?? .unavailable).localizedDescription
            }
        }
    }

    private func finishSignIn(_ tokens: SimklTokens, id: UUID, scope captured: String) async throws {
        // Simkl quietly grants read-only access when write isn't allowed.
        guard tokens.canWrite else {
            await client.revoke(token: tokens.refreshToken)
            throw SimklFailure.missingWriteAccess
        }
        let accountID: Int
        do { accountID = try await client.accountID(token: tokens.accessToken) }
        catch {
            await client.revoke(token: tokens.refreshToken)
            throw error
        }
        guard signInID == id, scope == captured, loadedScope == captured else {
            await client.revoke(token: tokens.refreshToken)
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
                await client.revoke(token: tokens.refreshToken)
                throw error
            }
        }
        var tokens = tokens
        tokens.accountID = accountID
        guard Self.writeTokens(tokens, key: Self.tokenKey(captured), keychain) else {
            state = previous
            try? save()
            await client.revoke(token: tokens.refreshToken)
            throw SimklFailure.storage
        }
        if previous.accountID != accountID {
            cache = nil
            Self.removeCache(captured)
        }
        state.signInEnded = nil
        self.tokens = tokens
        revision = UUID()
        hasLocalConnection = true
        localStatus = String(localized: "Connected")
        nextSync = .distantPast
        try save()
        syncNow()
    }

    /// Removes the server's connection when the server syncs Simkl, and
    /// Vivid's own sign-in otherwise.
    func disconnect() async throws {
        reload()
        guard let scope else { throw SimklFailure.noProfile }
        cancelSignIn()
        if isServerManaged {
            guard let context = await SiloServerTrackers.activeContext(), context.scope == scope else { throw CancellationError() }
            try await SiloServerTrackers.shared.disconnect(.simkl, scope: scope, auth: context.auth)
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

    /// Deletes this device's sign-in and ends it on Simkl.
    private func endLocalSignIn(scope: String) throws {
        let previous = tokens
        guard keychain.delete(Self.tokenKey(scope)) else { throw SimklFailure.storage }
        tokens = nil
        revision = UUID()
        hasLocalConnection = false
        signInMessage = nil
        localStatus = String(localized: "Not connected")
        syncProgress = nil
        if let previous {
            let client = client
            Task { await client.revoke(token: previous.refreshToken) }
        }
    }

    /// Removing a saved account removes its Simkl sign-in and sync state
    /// from this device. Simkl keeps the person's history and lists.
    ///
    /// False when Keychain refused to delete the sign-in, so the caller can
    /// have the deletion tried again.
    @discardableResult
    static func forget(scope: String) -> Bool {
        let keychain = SharedKeychain(audience: .currentUser)
        if let tokens = readTokens(tokenKey(scope), keychain) {
            let client = SimklClient()
            Task { await client.revoke(token: tokens.refreshToken) }
        }
        let deleted = keychain.delete(tokenKey(scope))
        UserDefaults.standard.removeObject(forKey: checkpointKey(scope))
        removeCache(scope)
        if shared.loadedScope == scope {
            shared.loadedScope = nil
            shared.reload()
        }
        return deleted
    }

    /// The Keychain account holding a scope's sign-in.
    static func tokenKeychainAccount(_ scope: String) -> String { tokenKey(scope) }

    // MARK: Changes from Vivid

    /// The server owns Simkl for this profile: Vivid's sign-in on this
    /// device is ended and its sync state goes. Simkl keeps the person's
    /// history and lists, and the server carries on syncing them.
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

    /// The server syncs Simkl for this profile now and sends its watches
    /// itself, so what waited for Vivid's own ended sign-in goes unsent.
    private func dropEndedSignIn(scope: String) {
        guard loadedScope == scope, waitsForSignIn else { return }
        UserDefaults.standard.removeObject(forKey: Self.checkpointKey(scope))
        Self.removeCache(scope)
        state = Checkpoint()
        cache = nil
        // A message about the server's own connection stays.
        if signInMessage == SimklFailure.signInExpired.localizedDescription { signInMessage = nil }
    }

    /// A connection the server keeps follows the server's own schedule.
    func syncNow() {
        guard !isServerManaged else { return }
        Task { await sync(force: true) }
    }

    // Only called after the originating server confirms a completed watch.
    // `watchedAt` is when it finished, which for a download can be days ago.
    func completedWatch(contentID: String, watchedAt: Date = Date(), expected: CapturedOrdinaryRequestAuth?) async {
        guard let expected, let current = await TokenStore.shared.captureOrdinaryRequestAuth(),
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
        } catch { localStatus = String(localized: "Your server progress is saved. Simkl will try again later.") }
    }

    func watchlistChanged(expected: CapturedOrdinaryRequestAuth?) async {
        guard let expected, let current = await TokenStore.shared.captureOrdinaryRequestAuth(),
              current.account == expected.account, current.profileId == expected.profileId else { return }
        reload()
        guard hasLocalConnection else { return }
        nextSync = min(nextSync, Date().addingTimeInterval(Self.changeDelay))
    }

    func run() async {
        reload()
        // Coming back to Vivid checks again once 15 minutes have passed. A
        // failed sync's backoff still holds in `sync()`.
        nextSync = min(nextSync, (state.lastAttempt ?? .distantPast).addingTimeInterval(Self.foregroundInterval))
        // `sync()` asks the server who syncs Simkl, but only while signed in.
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
        guard SimklApp.isAvailable, hasLocalConnection, !isSyncing, let scope, now >= (state.retryAfter ?? .distantPast) else { return }
        // Sync now still waits a minute between runs. Every other check also
        // waits out a failure's backoff.
        if force {
            guard now >= (state.lastAttempt ?? .distantPast).addingTimeInterval(60) else { return }
        } else {
            guard now >= nextSync, now >= (state.backoffUntil ?? .distantPast) else { return }
        }
        let generation = revision
        let lastAttempt = state.lastAttempt
        guard let auth = await TokenStore.shared.captureOrdinaryRequestAuth(),
              let profile = auth.profileId, auth.accessToken != nil,
              self.scope == scope, revision == generation, !isSyncing else { return }
        // A Silo server that syncs Simkl for this profile owns it, so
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
        state.lastAttempt = now
        nextSync = now.addingTimeInterval(Self.routineInterval)
        do {
            try save()
            syncProgress = SimklSyncProgress(step: 1, label: String(localized: "Reading your Simkl library"))
            let (library, libraryChanged) = try await refreshLibrary(scope: scope, generation: generation, auth: auth)
            // Watchlist first: a title is only taken off Plan to Watch while
            // Simkl still shows no history for it.
            try await syncWatchlist(library: library, changed: libraryChanged, scope: scope,
                                    generation: generation, auth: auth, identity: identity)
            syncProgress = SimklSyncProgress(step: 3, label: String(localized: "Sending completed watches"))
            let (unresolved, mismatched) = try await exportCompletions(scope: scope, generation: generation,
                                                                       auth: auth, identity: identity)
            try await validate(scope: scope, revision: generation, auth: auth)
            state.lastSync = Date()
            state.failures = 0
            state.backoffUntil = nil
            state.signInEnded = nil
            try save()
            if mismatched > 0 {
                localStatus = String(localized: "Sync finished. Simkl filed \(mismatched) watched items under a different kind of title. Check them on Simkl.")
            } else if unresolved > 0 {
                localStatus = String(localized: "Sync finished. \(unresolved) watched items could not be matched or confirmed and will be retried.")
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
        let failure = error as? SimklFailure
        let now = Date()
        switch failure {
        case .quota(let retryAfter)?:
            state.retryAfter = now.addingTimeInterval(retryAfter ?? SimklClient.secondsUntilQuotaReset(from: now))
        case .suspended?:
            state.retryAfter = now.addingTimeInterval(6 * 3600)
        case .rateLimited?, .writeLocked?:
            nextSync = now.addingTimeInterval(5 * 60)
            state.backoffUntil = nextSync
        case .unauthorised?, .signInExpired?, .missingWriteAccess?:
            endSession(scope: scope, reason: failure == .missingWriteAccess ? .missingWriteAccess : .signInExpired)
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
    /// in to the same Simkl account carries on from it, and watches finished
    /// until then keep joining its queue.
    private func endSession(scope: String, reason: SimklFailure) {
        guard self.scope == scope else { return }
        // Without a known account there's no telling whose watches they'd be.
        if state.accountID != 0 {
            state.signInEnded = true
            trimEndedQueue()
        }
        try? save()
        _ = keychain.delete(Self.tokenKey(scope))
        tokens = nil
        revision = UUID()
        hasLocalConnection = false
        syncProgress = nil
        localStatus = String(localized: "Not connected")
        signInMessage = reason.localizedDescription
    }

    private func refreshLibrary(scope: String, generation: UUID,
                                auth: CapturedOrdinaryRequestAuth) async throws -> ([Int: SimklLibraryItem], Bool) {
        func validateContext() async throws {
            try await validate(scope: scope, revision: generation, auth: auth)
        }
        if cache == nil { cache = Self.readCache(scope) }
        if let cached = cache, cached.accountID != state.accountID { cache = nil }
        let current = try await authorised(scope) { try await self.client.activities(token: $0) }
        try await validateContext()
        guard let saved = cache, saved.unsettled != true else {
            // The first read takes the whole library, one type at a time.
            func readAll() async throws -> [Int: SimklLibraryItem] {
                var items: [Int: SimklLibraryItem] = [:]
                for type in ["movies", "shows", "anime"] {
                    let page = try await authorised(scope) { try await self.client.library(type, dateFrom: nil, token: $0) }
                    try await validateContext()
                    for item in page { items[item.simkl] = item }
                }
                return items
            }
            // The system can clear the cache, but the baseline still knows
            // which titles were in the library. A missing timestamp only
            // means an empty library when there were none. A reply missing
            // most of one type is read once more, and only a title missing
            // from both counts as gone.
            let expected = state.watchlist.values.filter { $0.remote && $0.ids.simkl != nil }
            func isSuspicious(_ items: [Int: SimklLibraryItem]) -> Bool {
                Dictionary(grouping: expected) { $0.type ?? ($0.kind == .movie ? "movies" : "shows") }.contains { type, entries in
                    let ids = entries.compactMap(\.ids.simkl)
                    let present = Set(items.values.filter { $0.type == type }.map(\.simkl)).union(ids.filter { items[$0] != nil })
                    return SimklRemovalCheck.removals(cached: ids, present: present) == nil
                }
            }
            var items: [Int: SimklLibraryItem] = [:]
            var unsettled = false
            if current.all != nil || !expected.isEmpty {
                items = try await readAll()
                // One saved before its type was kept may be anime counted with
                // the shows, so it can be missing without a whole type looking empty.
                let missesUntyped = expected.contains { $0.type == nil && $0.ids.simkl.map { items[$0] == nil } == true }
                if missesUntyped || isSuspicious(items) {
                    items.merge(try await readAll()) { _, again in again }
                    unsettled = isSuspicious(items)
                }
            }
            // A title the last read knew may only have been left out, even
            // several times in a row. It counts as gone once the ID list
            // doesn't have it either.
            var known = Array((cache?.items ?? [:]).values)
            // Without a cache, the baseline still knows what was planned, but
            // not its name. One saved before its type was kept may be anime.
            for entry in expected {
                guard let simkl = entry.ids.simkl, cache?.items[simkl] == nil else { continue }
                for type in entry.type.map({ [$0] }) ?? [entry.kind == .movie ? "movies" : "shows", "anime"] {
                    known.append(SimklLibraryItem(simkl: simkl, kind: entry.kind, type: type, status: .plantowatch, ids: entry.ids,
                                                  title: "", year: nil, watchedEpisodes: 0, lastWatchedAt: nil))
                }
            }
            var unconfirmed = Set<Int>()
            for type in ["movies", "shows", "anime"] {
                let missing = known.filter { $0.type == type && items[$0.simkl] == nil }
                guard !missing.isEmpty else { continue }
                let present = try await authorised(scope) { try await self.client.libraryIDs(type, token: $0) }
                try await validateContext()
                for item in missing where present.contains(item.simkl) {
                    items[item.simkl] = item
                    unconfirmed.insert(item.simkl)
                }
            }
            // Without a cache it only puts back what was planned, not what
            // was watched, so a library that looked wrong is read once more.
            if unsettled, cache != nil, !unconfirmed.isEmpty { unsettled = isSuspicious(items) }
            // A first read without a cache may be followed by one more. Only
            // a title that one leaves out as well waits a day for the next.
            let waits = cache != nil && !unconfirmed.isEmpty
            storeCache(LibraryCache(accountID: state.accountID, activities: current, items: items,
                                    unsettled: unsettled ? true : nil,
                                    unconfirmed: unconfirmed.isEmpty ? nil : unconfirmed,
                                    rereadAfter: waits ? Date().addingTimeInterval(24 * 3600) : nil), scope: scope)
            return (items, true)
        }
        guard current.all != saved.activities.all else { return (saved.items, false) }
        var items = saved.items
        var unsettled = false
        var unconfirmed = saved.unconfirmed ?? []
        for (domain, type) in SimklActivities.domains.sorted(by: { $0.key < $1.key }) {
            if current.statusesMoved(domain, since: saved.activities) {
                let delta = try await authorised(scope) {
                    try await self.client.library(type, dateFrom: saved.activities.all, token: $0)
                }
                try await validateContext()
                for item in delta { items[item.simkl] = item }
                unconfirmed.subtract(delta.map(\.simkl))
            }
            // Removals never show up in a delta. Compare the full ID list.
            if current.removalsMoved(domain, since: saved.activities) {
                let present = try await authorised(scope) { try await self.client.libraryIDs(type, token: $0) }
                try await validateContext()
                let cached = items.values.filter { $0.type == type }.map(\.simkl)
                if let gone = SimklRemovalCheck.removals(cached: cached, present: present) {
                    for simkl in gone { items.removeValue(forKey: simkl) }
                } else {
                    let full = try await authorised(scope) { try await self.client.library(type, dateFrom: nil, token: $0) }
                    try await validateContext()
                    // Only a title missing from both replies counts as gone.
                    for simkl in cached where !present.contains(simkl) { items.removeValue(forKey: simkl) }
                    for item in full { items[item.simkl] = item }
                    let read = Set(full.map(\.simkl))
                    unconfirmed.subtract(read)
                    unconfirmed.formUnion(present.intersection(cached).subtracting(read))
                    if SimklRemovalCheck.removals(cached: cached, present: present.union(read)) == nil { unsettled = true }
                }
            }
        }
        unconfirmed.formIntersection(items.keys)
        storeCache(LibraryCache(accountID: state.accountID, activities: current, items: items,
                                unsettled: unsettled ? true : nil,
                                unconfirmed: unconfirmed.isEmpty ? nil : unconfirmed,
                                rereadAfter: unconfirmed.isEmpty ? nil : saved.rereadAfter), scope: scope)
        return (items, true)
    }

    private func syncWatchlist(library: [Int: SimklLibraryItem], changed: Bool, scope: String, generation: UUID,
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
                    guard seen.insert(item.contentId).inserted else { throw SimklFailure.incomplete }
                    items.append(item)
                    if listingsIdentify, let kind = Self.kind(item.type) {
                        let ids = SimklIDs(tmdb: item.tmdbId, imdb: item.imdbId, tvdb: item.tvdbId)
                        if ids.hasExternal { details[item.contentId] = Target(kind: kind, ids: ids) }
                    }
                }
                if let limit, items.count > limit { return items }
                offset += response.items.count
                let more = response.hasMore ?? (response.total.map { offset < $0 } ?? (response.items.count == 100))
                if !more { return items }
                guard !response.items.isEmpty, page < 99 else { throw SimklFailure.incomplete }
            }
            throw SimklFailure.incomplete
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
                let resolved = Target(kind: kind, ids: SimklIDs(tmdb: item.tmdbId, imdb: item.imdbId, tvdb: item.tvdbId))
                details[contentID] = resolved
                return resolved
            } catch HTTPError.http(statusCode: 404, body: _) {
                // A late 404 is about the profile that asked, too.
                try await validateContext()
                missingDetails.insert(contentID)
                return nil
            }
        }

        // The library just read is already saved, so the next check won't see
        // what moved. If this pass stops part-way, that check does it again.
        if changed {
            state.watchlistWorkPending = true
            try save()
        }

        // On Emby and Jellyfin the watchlist is Vivid's own, shared through
        // iCloud. Take in other devices' changes first, so a title removed
        // elsewhere isn't read as still wanted here and sent back.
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
        guard changed || local.subtracting(state.skipped).subtracting(state.unmapped) != confirmedLocal || fullCheckDue
                || state.watchlistWorkPending else { return }
        syncProgress = SimklSyncProgress(step: 2, label: String(localized: "Checking watchlist matches"))

        // Match each watchlist title with its Simkl ID. A title found more
        // than once, or not at all, is left alone.
        var mapped: [String: Int] = [:]
        var targets: [String: Target] = [:]
        var lookedUp: [String: Date] = [:]
        var skipped = Set<String>()
        var lookups = 0
        var lookupsPending = false
        var lookupFailed = false
        let tracked = local.union(state.watchlist.filter { $0.value.local || $0.value.remote }.keys).sorted()
        for (index, id) in tracked.enumerated() {
            syncProgress = SimklSyncProgress(step: 2, label: String(localized: "Checking watchlist matches"),
                                             completed: index, total: tracked.count)
            guard let found = try await target(id) else { skipped.insert(id); continue }
            targets[id] = found
            if let known = state.watchlist[id]?.ids.simkl, state.watchlist[id]?.kind == found.kind {
                mapped[id] = known
                continue
            }
            let matches = library.values.filter { $0.kind == found.kind && $0.ids.matches(found.ids) }
            if matches.count == 1 { mapped[id] = matches[0].simkl; continue }
            guard matches.isEmpty, found.ids.hasExternal else { continue }
            if let looked = state.watchlist[id]?.lookedUpAt, now.timeIntervalSince(looked) < 7 * 24 * 3600 { continue }
            // The rest wait for the next check rather than the daily one, and
            // after a failed lookup they don't meet the same failure.
            guard lookups < 40, !lookupFailed else { lookupsPending = true; continue }
            lookups += 1
            // Not in the library under these IDs. Simkl's own lookup tells a
            // title it doesn't track apart from one it lists under other IDs.
            let resolved: Int?
            do { resolved = try await client.resolve(found.ids, kind: found.kind) }
            catch is CancellationError { throw CancellationError() }
            catch {
                // Simkl asked Vivid to wait, so the whole check waits.
                switch error as? SimklFailure {
                case .quota?, .rateLimited?, .suspended?: throw error
                default: break
                }
                try await validateContext()
                // A lookup that failed isn't recorded, so a later check tries it again.
                lookupsPending = true
                lookupFailed = true
                continue
            }
            try await validateContext()
            lookedUp[id] = now
            if let resolved { mapped[id] = resolved }
        }
        state.skipped = skipped.intersection(local)

        // Plan to Watch titles Vivid hasn't matched yet are searched for on
        // the server by title, and kept only on an exact ID match.
        let known = Set(mapped.values).union(state.watchlist.values.compactMap(\.ids.simkl))
        let unmatched = library.values.filter { $0.isPlanToWatch && !known.contains($0.simkl) && $0.ids.hasExternal }
            .sorted { $0.simkl < $1.simkl }
        var searches = 0
        for row in unmatched {
            if let searched = state.unmatched[row.simkl], now.timeIntervalSince(searched) < 24 * 3600 { continue }
            let title = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            guard searches < 20 else { moreWatchlistWork = true; break }
            searches += 1
            syncProgress = SimklSyncProgress(step: 2, label: String(localized: "Matching \(title)"))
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
            if matches.count == 1, let match = matches.first, mapped[match.key] == nil {
                targets[match.key] = match.value
                mapped[match.key] = row.simkl
                state.unmatched.removeValue(forKey: row.simkl)
            } else {
                state.unmatched[row.simkl] = now
            }
        }
        state.unmatched = state.unmatched.filter { library[$0.key]?.isPlanToWatch == true }

        // Each title's new baseline. A title with a pending write keeps its
        // old one until the write is confirmed, so a failed write is tried
        // again on the next sync.
        var remoteAdds: [(String, SimklListItem, WatchlistEntry)] = []
        var remoteRemoves: [(String, SimklLibraryItem, WatchlistEntry)] = []
        var localWrites: [(String, Bool, WatchlistEntry)] = []
        var mutations = 0
        var localRemovals = 0
        var removalsWait = false
        var rereadsLibrary = false
        var goneFromBoth: [String: WatchlistEntry] = [:]
        let mappedCounts = Dictionary(mapped.values.map { ($0, 1) }, uniquingKeysWith: +)
        var unmapped = Set<String>()
        for (index, entry) in targets.sorted(by: { $0.key < $1.key }).enumerated() {
            let (id, found) = entry
            syncProgress = SimklSyncProgress(step: 2, label: String(localized: "Syncing watchlist changes"),
                                             completed: index, total: targets.count)
            let simkl = mapped[id]
            // Two server titles matched to one Simkl title are left alone.
            if let simkl, mappedCounts[simkl, default: 0] > 1 { continue }
            let remote = simkl.flatMap { library[$0] }
            let previous = state.watchlist[id]
            let isLocal = local.contains(id)
            // Not matched to Simkl yet. The old baseline stays, so the title
            // is offered once a later check matches it.
            guard simkl != nil else {
                if isLocal { unmapped.insert(id) }
                if let looked = lookedUp[id] {
                    state.watchlist[id] = WatchlistEntry(kind: found.kind, ids: found.ids, local: previous?.local ?? false,
                                                         remote: previous?.remote ?? false, lookedUpAt: looked)
                }
                continue
            }
            // With no record of this title yet, Simkl still planning it
            // would read as a title to add. It was removed in Vivid, perhaps
            // on another device, so it is left alone on both sides: adding
            // it back would undo that removal everywhere.
            if previous == nil, !isLocal, remote?.isPlanToWatch == true, removedElsewhere.contains(id) { continue }
            let planned = remote?.isPlanToWatch == true
            let previousRemote = previous.map { $0.sent == planned ? planned : $0.remote }
            let action = SimklWatchlistPolicy.action(local: isLocal, remote: remote, mapped: simkl != nil,
                previousLocal: previous?.local, previousRemote: previousRemote)
            // Taking a title off Simkl deletes its watch history too, so one
            // whose details may be old waits for the next check, which reads
            // the whole library again, or a day if that has just left it out.
            if action == .removeRemote, let simkl, cache?.unconfirmed?.contains(simkl) == true {
                moreWatchlistWork = true
                rereadsLibrary = true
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
            ids.simkl = simkl
            var updated = WatchlistEntry(kind: found.kind, ids: ids, local: isLocal,
                                         remote: remote?.isPlanToWatch == true,
                                         lookedUpAt: lookedUp[id] ?? previous?.lookedUpAt,
                                         type: remote?.type ?? previous?.type)
            switch action {
            case .none:
                if previous?.local == true, previous?.remote == true, !isLocal, remote == nil {
                    goneFromBoth[id] = updated
                } else {
                    state.watchlist[id] = updated
                }
            case .addRemote:
                remoteAdds.append((id, SimklListItem(kind: found.kind, ids: ids), updated))
            case .removeRemote:
                if let remote {
                    updated.local = false
                    updated.sent = false
                    remoteRemoves.append((id, remote, updated))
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
        // While the rest of a big drop waits, Simkl's library may still turn
        // out wrong. A title also taken off in Vivid keeps its baseline until
        // then, so one that comes back is removed rather than restored.
        if !removalsWait { state.watchlist.merge(goneFromBoth) { _, updated in updated } }
        try save()

        // Simkl writes, one batch each. `remote` in each baseline is what
        // Simkl showed before the write; the next library read confirms it.
        if !remoteAdds.isEmpty {
            // A title Simkl can't find comes back in not_found. It isn't
            // offered again until it leaves and rejoins the watchlist.
            //
            // A read can leave out a title Simkl tracks without a sign, and
            // adding that one would move it to Plan to Watch. The ID list
            // says which those are, and they're left as they are.
            var tracked = Set<Int>()
            for type in ["movies", "shows", "anime"] {
                tracked.formUnion(try await authorised(scope) { try await self.client.libraryIDs(type, token: $0) })
                try await validateContext()
            }
            let additions = remoteAdds.map(\.1).filter { item in item.ids.simkl.map { !tracked.contains($0) } ?? true }
            let accepted = try await authorised(scope) { try await self.client.addToPlanToWatch(additions, token: $0) }
            try await validateContext()
            // One left as it was, or that Simkl didn't take, isn't Vivid's to
            // take off again if it turns up on Plan to Watch later.
            let added = Set(accepted.compactMap { additions[$0].ids.simkl })
            for (id, item, updated) in remoteAdds {
                var updated = updated
                if let simkl = item.ids.simkl, added.contains(simkl) { updated.sent = true }
                state.watchlist[id] = updated
            }
            try save()
        }
        if !remoteRemoves.isEmpty {
            // The saved library can be behind, and a removal deletes watch
            // history, so each title must still be only planned in a fresh
            // read of its type. Any other waits for the whole library.
            var planned = Set<Int>()
            for type in Set(remoteRemoves.map(\.1.type)).sorted() {
                let fresh = try await authorised(scope) { try await self.client.library(type, dateFrom: nil, token: $0) }
                try await validateContext()
                // A large library is read one list at a time, so a title
                // finished meanwhile can be in two.
                let tracked = Set(fresh.filter { !$0.isPlanToWatch || $0.hasHistory }.map(\.simkl))
                planned.formUnion(Set(fresh.map(\.simkl)).subtracting(tracked))
            }
            if remoteRemoves.contains(where: { !planned.contains($0.1.simkl) }) {
                remoteRemoves.removeAll { !planned.contains($0.1.simkl) }
                moreWatchlistWork = true
                rereadsLibrary = true
            }
        }
        if !remoteRemoves.isEmpty {
            _ = try await authorised(scope) { try await self.client.removeFromLibrary(remoteRemoves.map(\.1), token: $0) }
            try await validateContext()
            for (id, _, updated) in remoteRemoves { state.watchlist[id] = updated }
            try save()
        }
        if !localWrites.isEmpty {
            for (id, present, _) in localWrites {
                _ = try await HTTPClient.shared.requestData(method: present ? "PUT" : "DELETE",
                    path: "/api/v1/watchlist/\(id)", requestIdentity: identity)
                try await validateContext()
            }
            ResponseCache.shared.remove(CacheKey.watchlist)
            ResponseCache.shared.invalidateAllItemMetadata()
            watchlistRevision += 1
            // Read the server back. A failed write never moves the baseline.
            syncProgress = SimklSyncProgress(step: 2, label: String(localized: "Verifying watchlist changes"))
            // An added title Silo's listing hides still counts as added.
            let confirmed = try await SyncWatchlistEntries.complete(
                listed: Set(try await catalog(path: "/api/v1/watchlist").map(\.contentId)),
                alsoCheck: localWrites.filter { $0.1 }.map { $0.0 },
                auth: auth, identity: identity, validate: validateContext)
            for (id, present, updated) in localWrites where confirmed.contains(id) == present {
                state.watchlist[id] = updated
            }
        }
        // Keep when an unmatched title was last looked up while it's still on the watchlist.
        state.watchlist = state.watchlist.filter { id, entry in
            entry.local || entry.remote || (entry.lookedUpAt != nil && local.contains(id))
        }
        state.unmapped = unmapped
        if !moreWatchlistWork { state.lastFullWatchlistCheck = now }
        state.watchlistWorkPending = moreWatchlistWork || lookupsPending
        try save()
        if rereadsLibrary, var stale = cache {
            if now >= (stale.rereadAfter ?? .distantPast) {
                stale.unsettled = true
                storeCache(stale, scope: scope)
            }
        } else if !moreWatchlistWork, var settled = cache, settled.unsettled == true,
                  settled.unconfirmed == nil || settled.rereadAfter != nil {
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
        func retryLater(_ contentID: String) {
            state.pendingCompletions[contentID]?.attempts += 1
            // A title Simkl or the server never matches isn't retried forever.
            if (state.pendingCompletions[contentID]?.attempts ?? 0) >= 5 {
                state.pendingCompletions.removeValue(forKey: contentID)
            }
        }
        let pending = state.sendable.sorted { $0.value.watchedAt < $1.value.watchedAt }.prefix(50)
        guard !pending.isEmpty else { return (0, 0) }
        var entries: [SimklHistoryEntry] = []
        var owners: [String] = []
        var series: [String: SimklIDs] = [:]
        var unresolved = 0
        for (index, (contentID, completion)) in pending.enumerated() {
            syncProgress = SimklSyncProgress(step: 3, label: String(localized: "Sending completed watches"),
                                             completed: index, total: pending.count)
            try await validateContext()
            guard let item = try await detail(contentID) else { unresolved += 1; retryLater(contentID); continue }
            guard item.type == "movie" || item.type == "episode" else {
                state.pendingCompletions.removeValue(forKey: contentID)
                continue
            }
            guard item.userData?.played == true else {
                if item.userData?.played == false { state.pendingCompletions.removeValue(forKey: contentID) }
                else { unresolved += 1; retryLater(contentID) }
                continue
            }
            let entry: SimklHistoryEntry?
            if item.type == "movie" {
                let ids = SimklIDs(tmdb: item.tmdbId, imdb: item.imdbId, tvdb: item.tvdbId)
                entry = ids.hasExternal ? SimklHistoryEntry(ids: ids, season: nil, episode: nil, watchedAt: completion.watchedAt) : nil
            } else if let seriesID = item.seriesId, let season = item.seasonNumber, let episode = item.episodeNumber,
                      season >= 0, episode > 0 {
                if series[seriesID] == nil, let show = try await detail(seriesID) {
                    series[seriesID] = SimklIDs(tmdb: show.tmdbId, imdb: show.imdbId, tvdb: show.tvdbId)
                }
                let ids = series[seriesID] ?? SimklIDs()
                entry = ids.hasExternal ? SimklHistoryEntry(ids: ids, season: season, episode: episode, watchedAt: completion.watchedAt) : nil
            } else { entry = nil }
            guard let entry else { unresolved += 1; retryLater(contentID); continue }
            entries.append(entry)
            owners.append(contentID)
        }
        try save()
        guard !entries.isEmpty else { return (unresolved, 0) }
        // Reading the titles took time, and these are this account's watches.
        try await validateContext()
        let result = try await authorised(scope) { try await self.client.addHistory(entries, token: $0) }
        try await validateContext()
        for (index, contentID) in owners.enumerated() {
            if result.accepted.contains(index) {
                state.pendingCompletions.removeValue(forKey: contentID)
                state.exported[contentID] = Date()
            } else {
                unresolved += 1
                retryLater(contentID)
            }
        }
        if state.exported.count > 2000 {
            let keep = state.exported.sorted { $0.value > $1.value }.prefix(2000)
            state.exported = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        try save()
        return (unresolved, result.mismatched.count)
    }

    // MARK: Tokens and requests

    /// Runs one Simkl request with a fresh token, refreshing once if Simkl
    /// turns the token down. Stops before the daily allowance runs out.
    private func authorised<T>(_ scope: String, _ call: (String) async throws -> T) async throws -> T {
        if let remaining = client.requestsRemaining, remaining < Self.quotaFloor {
            throw SimklFailure.quota(retryAfter: SimklClient.secondsUntilQuotaReset(from: Date()))
        }
        guard var current = tokens else { throw SimklFailure.signInRequired }
        if current.expiresAt.timeIntervalSinceNow < 12 * 3600 { current = try await refreshTokens(scope: scope) }
        let signIn = revision
        do { return try await call(current.accessToken) }
        catch SimklFailure.unauthorised {
            // Someone may have signed in to another account meanwhile, and
            // this request mustn't go out again under theirs.
            guard revision == signIn else { throw CancellationError() }
            return try await call(try await refreshTokens(scope: scope).accessToken)
        }
    }

    private func refreshTokens(scope: String) async throws -> SimklTokens {
        guard let current = tokens else { throw SimklFailure.signInRequired }
        var renewed = try await client.refresh(refreshToken: current.refreshToken)
        renewed.accountID = current.accountID
        guard self.scope == scope, tokens == current else { throw CancellationError() }
        // The old access token has stopped working, so keep the new one
        // even if Keychain refuses it. The refresh token itself is unchanged.
        tokens = renewed
        guard Self.writeTokens(renewed, key: Self.tokenKey(scope), keychain) else { throw SimklFailure.storage }
        return renewed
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

    private func save() throws {
        guard let scope = loadedScope, scope == self.scope else { throw CancellationError() }
        UserDefaults.standard.set(try JSONEncoder().encode(state), forKey: Self.checkpointKey(scope))
    }

    private func storeCache(_ value: LibraryCache, scope: String) {
        cache = value
        guard let url = Self.cacheURL(scope), let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: [.atomic])
    }

    private static func readCache(_ scope: String) -> LibraryCache? {
        guard let url = cacheURL(scope), let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONDecoder().decode(LibraryCache.self, from: data)).flatMap { $0.isChecked == true ? $0 : nil }
    }

    private static func removeCache(_ scope: String) {
        guard let url = cacheURL(scope) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static func readTokens(_ key: String, _ keychain: SharedKeychain, defaults: SharedDefaults = .shared) -> SimklTokens? {
        PendingCredentialDeletions(defaults: defaults, keychain: keychain).usable(key)
            .flatMap { try? JSONDecoder().decode(SimklTokens.self, from: Data($0.utf8)) }
    }

    static func writeTokens(_ tokens: SimklTokens, key: String, _ keychain: SharedKeychain,
                            defaults: SharedDefaults = .shared) -> Bool {
        guard let data = try? JSONEncoder().encode(tokens), let text = String(data: data, encoding: .utf8) else { return false }
        return PendingCredentialDeletions(defaults: defaults, keychain: keychain).save(text, for: key)
    }

    private static func kind(_ type: String) -> SimklKind? {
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
