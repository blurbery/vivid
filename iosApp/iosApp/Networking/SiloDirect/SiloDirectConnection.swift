import Foundation
import Network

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

/// What the engine says about its path when a playback failure has to be
/// told apart from a path failure.
enum SiloDirectPathEvidence: Equatable, Sendable {
    /// The gateway isn't the running engine's any more.
    case gone
    /// The engine is up but has no direct path.
    case pathDown
    /// The path is direct, but requests through the gateway have failed for
    /// transport reasons (a 421, or a response cut off) since the path was
    /// last known good.
    case transportFailed
    /// The path is direct and the engine has nothing new to report.
    case healthy
}

/// Silo's direct path for the signed-in account: the capability read, the
/// device's enrollment and its renewal, and the engine with its loopback
/// gateway.
///
/// Three rules shape everything here:
///
/// - **Nothing happens unless it may.** With the switch off, a server that
///   isn't Silo, a build without the engine or an address that can't use the
///   direct path, no request is sent and the engine isn't loaded.
/// - **Playback never waits.** `readyGateway` answers from a snapshot without
///   suspending. A start that finds no ready gateway goes out exactly as it
///   always did, and a title never moves onto the direct path mid-playback.
/// - **A path failure costs the direct path, not the title.** The engine
///   stops, the title replans on the regular path, and the engine is tried
///   again after a pause that grows to an hour at most. The count of failures
///   fades with time and clears once a direct plan has played for a few
///   minutes. Only the path and the engine can add to it: a server that
///   can't be reached, an expired token and a lapsed lease wait and try again
///   without counting.
actor SiloDirectConnection {
    static let shared = SiloDirectConnection(environment: .live)

    enum State: Equatable, Sendable {
        case off
        case ineligible(SiloDirectReason)
        case starting
        case ready
        case coolingDown(until: Date, reason: SiloDirectReason)
        case disabledForRun(SiloDirectReason)

        var token: String {
            switch self {
            case .off: "off"
            case .ineligible: "ineligible"
            case .starting: "starting"
            case .ready: "ready"
            case .coolingDown: "cooling_down"
            case .disabledForRun: "disabled_for_run"
            }
        }
    }

    /// What `readyGateway` and `isLive` read without entering the actor.
    private struct Live: Sendable {
        var context: SiloDirectContext
        var gateway: SiloDirectGateway
        var isReady: Bool
        var pathIsDirect: Bool
    }

    private struct Running {
        let context: SiloDirectContext
        let plan: SiloDirectPlan
        let session: any SiloDirectEngineSession
        let gateway: SiloDirectGateway
        let keyOwner: String
        let publicKey: String
        let keyStored: Bool
        var expiresAt: Date
        var lastEventSequence: UInt64 = 0
        var pathLostSince: Date?
        var lastTicketRenewalForRejection: Date?
        /// When the status poll last began its wait for the next read, and
        /// nil while a read is under way or before polling begins. A wait
        /// that lasted far longer than it asked for means the process was
        /// suspended. Only the wait is timed, so a slow request made during
        /// a read never looks like one.
        var pollSleepBegan: Date?
        /// A poll found that the process had been suspended, and the engine's
        /// sockets may not have survived it. Cleared by the return to the
        /// foreground, which rebinds them, or by a later read that still
        /// finds the path direct.
        var suspectedSuspension = false
        /// Counts the times the engine was told to rebind, so a status read
        /// from before a rebind can't mark the path direct after it.
        var rebinds = 0
        /// The gateway's count of transport failures when the path was last
        /// known good, so new ones can be told from old ones.
        var healthyTransportFailures = 0
        /// When a direct plan last reached its first frame on this engine.
        var playingSince: Date?
        var lastCapabilityCheck: Date
    }

    /// A "no" that is trusted for a while.
    private struct Refusal {
        var context: SiloDirectContext?
        var until: Date
        /// True for a wait that has its own length for a reason (the device
        /// limit, tickets that keep being refused): a return from the
        /// background doesn't end it early.
        var isHeld = false
    }

    private struct CachedCapability {
        let serverID: String
        let route: String
        let etag: String?
        let document: SiloDirectCapability
    }

    private let environment: SiloDirectEnvironment
    private let diagnostics: SiloDirectDiagnostics
    private nonisolated let live = SiloDirectLocked<Live?>(nil)
    /// True while anything is starting or running, so the hooks called from
    /// hot paths cost one lock when it isn't.
    private nonisolated let active = SiloDirectLocked(false)
    private nonisolated static let generations = SiloDirectLocked<UInt64>(0)

    private(set) var state: State = .off
    private var running: Running?
    /// Bumped by every start and stop. Work that suspended checks it before
    /// it touches anything.
    private var epoch: UInt64 = 0
    private var startingContext: SiloDirectContext?
    private var startTask: Task<Void, Never>?
    private var renewalTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private var failures = 0
    /// When the last path failure was counted and how long its pause was, so
    /// the count can fade.
    private var lastStrike: (at: Date, pause: TimeInterval)?
    /// Waits in a row for things that aren't the path's fault.
    private var softFailures = 0
    /// The account the strikes were counted against. A different account
    /// starts with a clean count; a ban for the run stays.
    private var strikeContext: SiloDirectContext?
    private var prunedKeys = false
    private var recentRestarts: [Date] = []
    private var restartTask: Task<Void, Never>?
    private var networkChangeTask: Task<Void, Never>?
    private var lastNetworkSignature: String?
    private var recordedEngineLoad = false
    /// The account this process enrolled and hasn't withdrawn, so a
    /// withdrawal is only ever sent for an enrollment that exists.
    private var enrolledContext: SiloDirectContext?
    private var capabilityCache: CachedCapability?
    /// A server or address "no", with the context it was for and when to
    /// ask again.
    private var refusal: Refusal?
    /// The renewal request in flight, so that the renewal loop, a return to
    /// the foreground and a refused ticket share one request.
    private var renewing: Task<Bool, Never>?
    /// Enrollments made because a ticket was refused, for one account, with
    /// the times they were made.
    private var ticketRejections: (context: SiloDirectContext, at: [Date])?
    /// How many times in a row those reached their limit, and when and for
    /// how long direct connections last waited because of it.
    private var ticketRejectionHolds: (context: SiloDirectContext, count: Int, at: Date, pause: TimeInterval)?
    private var cooldownTask: Task<Void, Never>?
    private nonisolated let openPlayerIDs = SiloDirectLocked<Set<ObjectIdentifier>>([])
    private var lastIntentAt: Date?
    /// Whether the app is in the background, and whether it has come back
    /// since the connection last looked. Both change in the caller's order,
    /// before any task runs, so the tasks the scene's changes and an intent
    /// start can run in any order and still agree on where the app is.
    private nonisolated let scene = SiloDirectLocked((inBackground: false, returned: false))

    init(environment: SiloDirectEnvironment, diagnostics: SiloDirectDiagnostics = .shared) {
        self.environment = environment
        self.diagnostics = diagnostics
    }

    // MARK: - For playback (never suspends)

    /// The gateway to ask Silo for the direct path with, only when the
    /// switch is on, the engine is ready with a confirmed direct path, and it
    /// was started for exactly this account, profile and address.
    nonisolated func readyGateway(for context: SiloDirectContext) -> SiloDirectGateway? {
        guard SiloDirectFeature.isEnabled else { return nil }
        return live.withLock { live in
            guard let live, live.isReady, live.pathIsDirect, live.context == context else { return nil }
            return live.gateway
        }
    }

    /// Whether a plan already on the direct path may keep asking for it.
    nonisolated func canContinue(on gateway: SiloDirectGateway) -> Bool {
        guard SiloDirectFeature.isEnabled else { return false }
        return live.withLock { $0?.gateway == gateway && $0?.isReady == true && $0?.pathIsDirect == true }
    }

    /// Whether `gateway` is still the running engine's, so its URLs still
    /// lead somewhere.
    nonisolated func isLive(_ gateway: SiloDirectGateway) -> Bool {
        guard SiloDirectFeature.isEnabled else { return false }
        return live.withLock { $0?.gateway == gateway }
    }

    /// True while a gateway might be handed out, so a start can skip
    /// gathering its context when there is nothing to compare it with.
    nonisolated var hasReadyGateway: Bool {
        SiloDirectFeature.isEnabled && live.withLock { $0?.isReady == true }
    }

    // MARK: - Hooks (cheap when there is nothing to do)

    /// A detail page appeared or playback is starting: bring the engine up
    /// in the background if this server may use it.
    nonisolated func noteIntentToPlay() {
        guard MediaServerProvider.active == .silo else { return }
        Task { await self.intent() }
    }

    /// A player started loading something. Called for every load, so a
    /// player that moves on to the next episode counts once and renews the
    /// intent each time.
    nonisolated func playerOpened(_ player: ObjectIdentifier) {
        guard MediaServerProvider.active == .silo || active.withLock({ $0 }) else { return }
        // The set changes here, in the caller's order, so an open and a
        // close that follow each other closely can't be applied backwards.
        openPlayerIDs.withLock { _ = $0.insert(player) }
        Task { await self.playersChanged(opened: true) }
    }

    nonisolated func playerClosed(_ player: ObjectIdentifier) {
        guard openPlayerIDs.withLock({ $0.remove(player) != nil }) else { return }
        Task { await self.playersChanged(opened: false) }
    }

    nonisolated func featureChanged() {
        Task { await self.applyFeatureChange() }
    }

    /// The scene became active. That also follows Control Centre,
    /// Notification Centre, the app switcher and system alerts, none of
    /// which took the app away: only a return from the background does
    /// anything, so a title playing over the direct path is never disturbed
    /// by a glance at something else.
    nonisolated func sceneBecameActive() {
        guard noteSceneActive() else { return }
        Task { await self.foregrounded() }
    }

    nonisolated func sceneEnteredBackground() {
        scene.withLock { $0.inBackground = true }
        Task { await self.backgrounded() }
    }

    /// The part of becoming active that happens at once, in the caller's
    /// order. True when the app was in the background.
    @discardableResult
    nonisolated func noteSceneActive() -> Bool {
        scene.withLock { scene in
            guard scene.inBackground else { return false }
            scene = (inBackground: false, returned: true)
            return true
        }
    }

    private nonisolated var isInBackground: Bool { scene.withLock { $0.inBackground } }

    /// A server, account, profile or address switch has finished.
    nonisolated func identityTransitionEnded() {
        let isActive = active.withLock { $0 }
        // A deleted profile or a removed server may have left a key behind.
        let holdsKeys = !environment.keyIndex.read().isEmpty
        guard isActive || holdsKeys else { return }
        Task {
            if isActive { await self.revalidate() }
            if holdsKeys { await self.pruneOrphanedKeys() }
        }
    }

    /// What the engine says about `gateway`'s path right now.
    func pathEvidence(for gateway: SiloDirectGateway) async -> SiloDirectPathEvidence {
        guard let current = running, current.gateway == gateway else { return .gone }
        let session = current.session
        let rebinds = current.rebinds
        var status = await Self.blocking { session.status() }
        guard running?.gateway == gateway else { return .gone }
        if status.needsReadiness {
            // The path is direct. The engine withdrew its "ready" at the last
            // change of path and gives it back only when asked, which the
            // status poll does every few seconds. Ask now, briefly; a path
            // the engine still calls direct is not down either way.
            let timeout = Int32(environment.timing.readinessCheck * 1000)
            if await Self.blocking({ session.waitUntilReady(timeoutMs: timeout) }) {
                status = await Self.blocking { session.status() }
            }
            guard running?.gateway == gateway else { return .gone }
        }
        diagnostics.engineStatus(status)
        guard status.isDirect || status.needsReadiness else { return .pathDown }
        if status.isDirect, running?.rebinds == rebinds, running?.suspectedSuspension == false {
            live.withLock { $0?.pathIsDirect = true }
        }
        return status.transportFailures > (running?.healthyTransportFailures ?? 0) ? .transportFailed : .healthy
    }

    /// Playback on `gateway` failed, stalled or never started.
    nonisolated func noteDirectFailure(_ gateway: SiloDirectGateway, reason: SiloDirectReason) {
        Task { await self.directFailed(gateway, reason: reason) }
    }

    /// A direct plan reached its first frame, which clears earlier strikes.
    nonisolated func noteDirectSuccess(_ gateway: SiloDirectGateway) {
        Task { await self.directSucceeded(gateway) }
    }

    // MARK: - Intent and lifetime

    func intent() async {
        noteReturn()
        lastIntentAt = environment.now()
        await ensureStarted()
        scheduleIdleCheck()
        if !prunedKeys, environment.isSiloActive() {
            prunedKeys = true
            await pruneOrphanedKeys()
        }
    }

    private func playersChanged(opened: Bool) async {
        noteReturn()
        lastIntentAt = environment.now()
        if opened {
            await ensureStarted()
        } else if openPlayers == 0, isInBackground, running != nil || startTask != nil {
            await stop(reason: .background, withdraw: false)
        }
        scheduleIdleCheck()
    }

    private var openPlayers: Int { openPlayerIDs.withLock { $0.count } }

    private func applyFeatureChange() async {
        // A build without the engine has nothing to stop and records nothing.
        guard environment.engine.isAvailable() else { return }
        if SiloDirectFeature.isEnabled {
            // Back on: a "row off" answer no longer holds.
            if case .ineligible(.rowOff) = state { setState(.off, reason: nil) }
            if openPlayers > 0 { await ensureStarted() }
        } else {
            await stop(reason: .rowOff, withdraw: true)
            // Turned back on while the engine was stopping: the enable that
            // ran meanwhile saw the old engine and started nothing, so start
            // now rather than record "row off" over a switch that is on.
            if SiloDirectFeature.isEnabled {
                if case .ineligible(.rowOff) = state { setState(.off, reason: nil) }
                if openPlayers > 0 { await ensureStarted() }
                return
            }
            setState(.ineligible(.rowOff), reason: .rowOff)
        }
    }

    /// What a return from the background changes at once. It runs before
    /// whatever reaches the connection first after the return (an intent, a
    /// player, the return's own check of the engine), so the first intent
    /// after a return is never turned away by a "no" from before it.
    ///
    /// Contract rule 1: read the capability again after foregrounding. A
    /// server's earlier "no" is asked again at the next intent, and a
    /// running engine's server is asked by `foregrounded`. A wait that has
    /// its own length (the device limit, tickets that keep being refused)
    /// runs its course.
    private func noteReturn() {
        let returned = scene.withLock { scene -> Bool in
            defer { scene.returned = false }
            return scene.returned
        }
        if returned, refusal?.isHeld != true { refusal = nil }
    }

    /// The app is back from the background with an engine that kept running:
    /// what the engine says, the ticket and the lease, the sockets, then
    /// whether the server still offers direct connections.
    private func foregrounded() async {
        noteReturn()
        // An engine still waiting for its first path is left to it: a rebind
        // now would throw away the probes it is waiting on.
        guard let current = running, startTask == nil else { return }
        let resumeEpoch = epoch
        let session = current.session
        let now = environment.now()
        // Either the poll that was due during the suspension has run and
        // said so, or it hasn't run yet and its wait is long overdue.
        let wasSuspended = current.suspectedSuspension || isOverdue(current.pollSleepBegan, now: now)
        running?.suspectedSuspension = false
        if running?.pollSleepBegan != nil { running?.pollSleepBegan = now }
        if wasSuspended || now >= current.expiresAt {
            // Nothing new is handed the gateway until it has been checked.
            live.withLock { $0?.pathIsDirect = false }
        }

        // 1. What the engine says. A gateway the system closed while the app
        // was away is replaced at once rather than found at the next poll.
        let since = current.lastEventSequence
        // A network change can rebind the sockets while this read is out;
        // what the read says about the path is then older than the rebind.
        let rebindsBefore = current.rebinds
        let (status, page) = await Self.blocking { (session.status(), session.events(since: since)) }
        guard epoch == resumeEpoch, running != nil else { return }
        let events = record(status, page)
        if status.isGatewayClosed || status.state != "running" || events.contains(where: \.isGatewayClosed) {
            await restartEngine(reason: .gatewayClosed)
            return
        }
        let rebinds = wasSuspended || status.path != "direct"
        let reboundMeanwhile = running?.rebinds != rebindsBefore
        var leaseLapsed = environment.now() >= (running?.expiresAt ?? .distantPast)
        live.withLock { $0?.pathIsDirect = status.isDirect && !rebinds && !reboundMeanwhile && !leaseLapsed }

        // 2. The ticket and the lease, before anything uses the ticket again.
        if events.contains(where: \.isTicketRejection), ticketRejectionIsDue(now) {
            guard await renewAfterTicketRejection(epoch: resumeEpoch) else { return }
            leaseLapsed = environment.now() >= (running?.expiresAt ?? .distantPast)
        }
        if leaseLapsed {
            // The renewal loop's own timer was overdue too and may already
            // be asking: `renew` joins that request rather than sending a
            // second one.
            guard await renew(epoch: resumeEpoch), epoch == resumeEpoch, running != nil else { return }
            startRenewal(epoch: resumeEpoch)
        }

        // 3. The sockets, only when they need it: a rebind drops the path's
        // evidence, so a path that kept working through the background (a
        // title still playing there) is left alone. A change of network is
        // seen by the path monitor either way.
        // After a lease that lapsed the gateway stays withheld until the next
        // status read: what the engine said about its path came before the
        // new ticket.
        if rebinds {
            await rebind(session)
            guard epoch == resumeEpoch, running != nil else { return }
        }

        // 4. Whether the server still offers it.
        _ = await recheckCapability(epoch: resumeEpoch)
    }

    /// Whether a wait that began at `began` has lasted so much longer than
    /// one status interval that the process can't have been running.
    private func isOverdue(_ began: Date?, now: Date) -> Bool {
        guard let began else { return false }
        return now.timeIntervalSince(began) > environment.timing.statusInterval * 3
    }

    /// Tells the engine to rebind its sockets and probe again. The path is
    /// unconfirmed from here until a status read made afterwards says
    /// otherwise, so nothing is handed the gateway in between.
    private func rebind(_ session: any SiloDirectEngineSession) async {
        running?.rebinds &+= 1
        live.withLock { $0?.pathIsDirect = false }
        diagnostics.networkChanged()
        await Self.blocking { session.networkChanged() }
        // A read that began while the engine was rebinding is as stale as
        // one from before it.
        if running?.session === session { running?.rebinds &+= 1 }
    }

    /// Records one read of the engine and returns the events no earlier
    /// read has seen. The poll and a return to the foreground can read the
    /// same events at the same time: each is recorded, and acted on, once.
    private func record(_ status: SiloDirectEngineStatus, _ page: SiloDirectEngineEventPage) -> [SiloDirectEngineEvent] {
        diagnostics.engineStatus(status)
        let seen = running?.lastEventSequence ?? 0
        let events = page.events.filter { $0.sequence > seen }
        diagnostics.engineEvents(events)
        running?.lastEventSequence = max(seen, page.lastSequence)
        return events
    }

    private func backgrounded() async {
        // The app may be back already: the tasks these calls start can run
        // in either order.
        guard isInBackground else { return }
        // With nothing starting or running there is nothing to stop, and the
        // state (a switch that is off, a build without the engine) stays as
        // it is rather than being written out again on every trip.
        guard openPlayers == 0, running != nil || startTask != nil else { return }
        await stop(reason: .background, withdraw: false)
    }

    private func scheduleIdleCheck() {
        idleTask?.cancel()
        idleTask = nil
        guard running != nil || startTask != nil, openPlayers == 0 else { return }
        let limit = environment.timing.idleLimit
        let sleep = environment.sleep
        idleTask = Task { [weak self] in
            do { try await sleep(limit) } catch { return }
            await self?.idleCheck()
        }
    }

    private func idleCheck() async {
        idleTask = nil
        guard openPlayers == 0, running != nil || startTask != nil else { return }
        let idleFor = lastIntentAt.map { environment.now().timeIntervalSince($0) } ?? .infinity
        if idleFor >= environment.timing.idleLimit - 0.5 {
            await stop(reason: .idle, withdraw: false)
        } else {
            scheduleIdleCheck()
        }
    }

    private func revalidate() async {
        guard running != nil || startTask != nil else { return }
        let expected = running?.context ?? startingContext
        if case .success(let current) = await environment.currentContext(), current == expected { return }
        // The state may have moved while the context was read.
        guard (running?.context ?? startingContext) == expected, running != nil || startTask != nil else { return }
        await stop(reason: .identityChanged, withdraw: false)
        if openPlayers > 0 { await ensureStarted() }
    }

    // MARK: - Starting

    /// Brings the engine up if everything allows it. Returns at once when it
    /// is already starting or ready for the current account, cooling down,
    /// or refused; the work itself runs in its own task.
    func ensureStarted() async {
        guard environment.isSiloActive() else {
            if state != .off { await stop(reason: .notSilo, withdraw: false) }
            return
        }
        guard environment.engine.isAvailable() else {
            // A build without the engine asks the server nothing and keeps
            // no record: not a line, not a section in a report.
            state = .ineligible(.noEngine)
            return
        }
        guard SiloDirectFeature.isEnabled else {
            // Off means off: no capability read, no engine.
            if state != .ineligible(.rowOff) {
                if running != nil || startTask != nil { await stop(reason: .rowOff, withdraw: true) }
                setState(.ineligible(.rowOff), reason: .rowOff)
            }
            return
        }
        if case .disabledForRun = state { return }
        // Nothing starts for an app that is in the background with nothing
        // playing: a restart that was waiting when it left is dropped.
        if isInBackground, openPlayers == 0, running == nil, startTask == nil { return }

        let context: SiloDirectContext
        switch await environment.currentContext() {
        case .success(let current):
            context = current
        case .failure(let failure):
            if running != nil || startTask != nil { await stop(reason: .identityChanged, withdraw: false) }
            // A signed-out or profile-less moment isn't worth recording on a
            // device that has never used the direct path.
            state = .ineligible(failure.reason)
            return
        }
        // A stop still under way (the switch turned off, sign-out) finishes
        // first, so its withdrawal can't hit an engine started now.
        await waitForTeardowns()
        // Another call may have started or stopped things while the context
        // was read, so everything is looked at afresh from here.
        if running != nil || startTask != nil {
            if (running?.context ?? startingContext) == context { return }
            await stop(reason: .identityChanged, withdraw: false)
            // A stop or withdrawal that began while the old engine stopped
            // (the switch turned off and on) finishes first too.
            await waitForTeardowns()
            // Another intent may have started an engine while the old one
            // stopped: that start owns things now.
            if running != nil || startTask != nil { return }
        }
        if case .disabledForRun = state { return }
        // The switch or the scene may have changed while the context was
        // read: a start the row no longer wants, or that would run in the
        // background with nothing playing, is not begun.
        guard SiloDirectFeature.isEnabled else { return }
        if isInBackground, openPlayers == 0 { return }
        if let counted = strikeContext, counted != context {
            // Those failures belonged to another account or address, and so
            // did any pause they left.
            failures = 0
            lastStrike = nil
            strikeContext = nil
        } else if case .coolingDown(let until, _) = state, environment.now() < until {
            return
        }
        fadeStrikes()
        if let refusal, refusal.context == context, environment.now() < refusal.until { return }

        if let reason = SiloDirectEligibility.addressRefusal(route: context.route) {
            refuse(reason, context: context, lifetime: .infinity)
            return
        }
        diagnostics.engineAvailability(embedded: true)

        epoch &+= 1
        let startEpoch = epoch
        startingContext = context
        strikeContext = context
        active.withLock { $0 = true }
        // The state stays as it is until the server has said yes: a server
        // that keeps saying no then changes nothing, and writes nothing, each
        // time it is asked again.
        startTask = Task { [weak self] in
            await self?.runStart(context: context, epoch: startEpoch)
        }
    }

    private func runStart(context: SiloDirectContext, epoch startEpoch: UInt64) async {
        let began = environment.now()
        let deadline = began.addingTimeInterval(environment.timing.startBudget)
        func remaining() -> TimeInterval { deadline.timeIntervalSince(environment.now()) }
        func isCurrent() -> Bool { epoch == startEpoch && !Task.isCancelled }

        // 1. What the server offers.
        let plan: SiloDirectPlan
        switch await readCapability(context: context, remaining: remaining) {
        case .success(let value): plan = value
        case .failure(let outcome):
            guard isCurrent() else { return }
            finishStart(outcome, context: context)
            return
        }
        guard isCurrent() else { return }
        setState(.starting, reason: nil)

        // 2. The engine. Loading is the one step that can't be undone, so it
        // comes only after the server said yes.
        let engine: any SiloDirectEngine
        let provider = environment.engine
        switch await Self.blocking({ provider.load() }) {
        case .success(let loaded):
            engine = loaded
            if !recordedEngineLoad {
                recordedEngineLoad = true
                diagnostics.engineLoaded(version: loaded.version, loadMs: SiloDirectEngineLoader.loadDurationMs)
            }
        case .failure(let failure):
            guard isCurrent() else { return }
            diagnostics.engineLoadFailed(reason: failure.reason, detail: failure.detail)
            // The library is opened once per process, so a refusal to open
            // stands for this run. Asking too early is the one that doesn't.
            finishStart(failure.reason == .engineLoadTooEarly
                ? .retryLater(failure.reason, after: nil) : .disabled(failure.reason), context: context)
            return
        }
        guard isCurrent() else { return }
        if let problem = engine.version.incompatibility {
            // An engine whose API or status Vivid can't read is never used.
            diagnostics.engineLoadFailed(reason: .engineAPIMismatch, detail: problem)
            finishStart(.disabled(.engineAPIMismatch), context: context)
            return
        }
        guard engine.version.protocolRevisions.contains(plan.protocolRevision) else {
            finishStart(.refused(.unknownRevision), context: context)
            return
        }

        // 3. The node key for this server and account.
        guard let keyOwner = await environment.keyOwner(context), isCurrent() else {
            if isCurrent() { finishStart(.retryLater(.keyUnavailable, after: nil), context: context) }
            return
        }
        let owner = keyOwner.owner
        if environment.keyIndex.read()[owner]?.pendingRemoval == true {
            // Signing out couldn't delete this account's old key: it goes
            // before a new one is made, or nothing starts.
            guard environment.keys.remove(owner) else {
                finishStart(.retryLater(.keyUnavailable, after: nil), context: context)
                return
            }
            var index = environment.keyIndex.read()
            index[owner] = nil
            environment.keyIndex.write(index)
        }
        guard var key = environment.keys.key(owner), var publicKey = engine.publicNodeKey(privateKey: key.privateKey) else {
            finishStart(.retryLater(.keyUnavailable, after: nil), context: context)
            return
        }
        recordKey(keyOwner)

        // 4. Enrollment, with one new key if another device holds this one.
        var replacedKey = false
        func enrollForStart() async -> SiloDirectEnrollment? {
            var tries = 0
            while true {
                tries += 1
                let answer = await enroll(publicKey: publicKey, context: context, renewal: false, timeLimit: remaining())
                guard isCurrent() else { return nil }
                switch answer {
                case .enrolled(let value):
                    enrolledContext = context
                    diagnostics.enrolled(
                        renewal: false,
                        leaseSeconds: max(0, Int(value.expiresAt.timeIntervalSince(environment.now()))),
                        publicNodeKey: publicKey, keyStored: key.stored)
                    return value
                case .nodeKeyConflict where !replacedKey:
                    replacedKey = true
                    guard let fresh = environment.keys.replace(owner),
                          let freshPublic = engine.publicNodeKey(privateKey: fresh.privateKey) else {
                        finishStart(.retryLater(.keyUnavailable, after: nil), context: context)
                        return nil
                    }
                    key = fresh
                    publicKey = freshPublic
                case .nodeKeyConflict:
                    finishStart(.retryLater(.nodeKeyConflict, after: nil), context: context)
                    return nil
                case .retry(let after, let named) where named && tries < 3 && after < remaining():
                    // The server said when to ask again, and it is soon.
                    do { try await environment.sleep(after) } catch { return nil }
                    guard isCurrent() else { return nil }
                case .retry(let after, let named):
                    finishStart(.retryLater(.enrollFailed, after: named ? after : nil), context: context)
                    return nil
                case .stop(let outcome):
                    finishStart(outcome, context: context)
                    return nil
                }
            }
        }

        // 5. The engine itself. A start the server refuses the ticket for
        // (another session of the account enrolled this device meanwhile)
        // enrolls again, once.
        var started: (session: any SiloDirectEngineSession, plan: SiloDirectPlan, expiresAt: Date)?
        var enrolledAgain = false
        while started == nil {
            guard let enrollment = await enrollForStart() else { return }
            // The enrollment's own coordination URL wins when it gives a
            // usable one.
            var enginePlan = plan
            if let named = SiloDirectEligibility.coordinationURL(enrollment.coordinationURL, route: context.route) {
                enginePlan = SiloDirectPlan(
                    protocolRevision: plan.protocolRevision, coordinationURL: named, apiNodeKey: plan.apiNodeKey,
                    tlsPin: plan.tlsPin, stunServers: plan.stunServers, ackDecimation: plan.ackDecimation,
                    receiveWindowMiB: plan.receiveWindowMiB, upstreamHost: plan.upstreamHost, basePath: plan.basePath)
            }
            let startTimeout = min(environment.timing.engineStartTimeout, max(1, remaining()))
            let config = SiloDirectEngineConfig(
                plan: enginePlan, ticket: enrollment.ticket, privateKey: key.privateKey,
                startTimeoutMs: Int(startTimeout * 1000))
            diagnostics.engineStarting(receiveWindowMiB: enginePlan.receiveWindowMiB)
            let result: Result<any SiloDirectEngineSession, SiloDirectEngineError> = await Self.blocking {
                do {
                    return .success(try engine.start(config))
                } catch let error as SiloDirectEngineError {
                    return .failure(error)
                } catch {
                    return .failure(SiloDirectEngineError(code: "internal", message: ""))
                }
            }
            switch result {
            case .success(let value):
                started = (value, enginePlan, enrollment.expiresAt)
            case .failure(let error):
                diagnostics.engineStartFailed(error)
                guard isCurrent() else { return }
                if error.isTicketRejection {
                    if !enrolledAgain, remaining() > 1, mayEnrollAfterTicketRejection(context: context) {
                        enrolledAgain = true
                        continue
                    }
                    finishStart(ticketRejectedOutcome(context: context), context: context)
                    return
                }
                finishStart(startFailureOutcome(error), context: context)
                return
            }
        }
        guard let started else { return }
        let session = started.session
        let enginePlan = started.plan
        guard isCurrent() else {
            // Stopped while the engine was starting: this one is nobody's.
            await stopSession(session, since: 0)
            return
        }

        let generation = Self.generations.withLock { value -> UInt64 in
            value &+= 1
            return value
        }
        let gateway = SiloDirectGateway(baseURL: session.baseURL, generation: generation)
        running = Running(
            context: context, plan: enginePlan, session: session, gateway: gateway, keyOwner: owner,
            publicKey: publicKey, keyStored: key.stored, expiresAt: started.expiresAt,
            lastCapabilityCheck: environment.now())
        live.withLock { $0 = Live(context: context, gateway: gateway, isReady: false, pathIsDirect: false) }
        diagnostics.engineGatewayUp(afterMs: Self.milliseconds(from: began, to: environment.now()))
        // The lease runs from now whether or not the path comes up.
        startRenewal(epoch: startEpoch)
        startNetworkWatch()

        // 6. A confirmed direct path, within what is left of the budget.
        let readyTimeout = Int32(max(1, remaining()) * 1000)
        let waitBegan = environment.now()
        let isReady = await Self.blocking { session.waitUntilReady(timeoutMs: readyTimeout) }
        guard isCurrent() else { return }
        // A wait that lasted far longer than it was given means the process
        // was suspended in the middle of it.
        let sleptThroughWait = environment.now().timeIntervalSince(waitBegan)
            > Double(readyTimeout) / 1000 + environment.timing.statusInterval * 3
        let status = await Self.blocking { session.status() }
        guard isCurrent() else { return }
        diagnostics.engineStatus(status)
        guard isReady, status.isDirect else {
            // Why not is in the session's events and counts, not in its last
            // error: a wait for the path that ran out is always the last
            // thing that went wrong, whatever caused it.
            let page = await Self.blocking { session.events(since: 0) }
            guard isCurrent() else { return }
            diagnostics.engineEvents(page.events)
            running?.lastEventSequence = page.lastSequence
            if status.isGatewayClosed {
                await restartEngine(reason: .gatewayClosed)
                return
            }
            switch Self.unreadyStartReason(status: status, events: page.events) {
            case _ where sleptThroughWait:
                // The probes ran out while the app was suspended, which says
                // nothing about the path. The next intent starts afresh.
                guard await stopEngine() else { return }
                finishStart(.hold(.startInterrupted, for: environment.timing.restartDelay), context: context)
            case .notReady:
                // Coordination worked and no direct path came up: the
                // networks between this device and the server don't allow it.
                await fail(.notReady)
            case .ticketRejected:
                guard await stopEngine() else { return }
                finishStart(ticketRejectedOutcome(context: context), context: context)
            case let reason:
                // The engine couldn't keep up with the coordination service,
                // so no path was ever tried. Not the path's failure.
                guard await stopEngine() else { return }
                finishStart(.retryLater(reason, after: nil), context: context)
            }
            return
        }
        startTask = nil
        startingContext = nil
        softFailures = 0
        running?.healthyTransportFailures = status.transportFailures
        running?.lastEventSequence = 0
        live.withLock { $0?.isReady = true; $0?.pathIsDirect = true }
        diagnostics.engineReady(afterMs: Self.milliseconds(from: began, to: environment.now()))
        setState(.ready, reason: nil)
        startStatusPolling(epoch: startEpoch)
        scheduleIdleCheck()
    }

    /// Why an engine that started never confirmed a direct path, from what
    /// its coordination did after the start: `.ticketRejected` when the
    /// server refused the ticket, `.coordinationFailed` when the engine
    /// names a coordination or signalling failure as the cause or its
    /// signalling never opened (a reverse proxy that doesn't upgrade
    /// WebSockets, say), and `.notReady` when coordination worked and the
    /// path still didn't come. Only the last is the path's fault.
    ///
    /// The engine's `cause` is believed first: it is the failure behind the
    /// missing path, cleared when what failed works again. Its last `error`
    /// can't be used alone, since a wait that ran out replaces it. The
    /// counts and events decide for an engine that reports no cause.
    static func unreadyStartReason(status: SiloDirectEngineStatus, events: [SiloDirectEngineEvent]) -> SiloDirectReason {
        func isCoordination(_ code: Int) -> Bool {
            code != SiloDirectEngineCode.stopped && SiloDirectEngineCode.coordination.contains(code)
        }
        if let cause = status.cause?.code ?? events.last(where: { $0.causeCode != nil })?.causeCode {
            if cause == SiloDirectEngineCode.ticketRejected { return .ticketRejected }
            if isCoordination(cause) { return .coordinationFailed }
        } else {
            if (status.counters["coordination.ticket_rejections"] ?? 0) > 0
                || status.error?.code == SiloDirectEngineCode.ticketRejected
                || events.contains(where: \.isTicketRejection) {
                return .ticketRejected
            }
            if let code = status.error?.code, isCoordination(code) { return .coordinationFailed }
        }
        // Peers find each other over the signalling stream. One that never
        // opened means no path was ever tried.
        if status.counters["coordination.signal.opens"] == 0 { return .coordinationFailed }
        return .notReady
    }

    private enum StartOutcome: Error {
        /// The server or the address says no for now.
        case refused(SiloDirectReason)
        /// The engine or the path failed: a strike, then a pause.
        case failed(SiloDirectReason)
        /// Something that isn't the path's fault: wait and ask again, without
        /// a strike. `after` is the server's own wait when it named one.
        case retryLater(SiloDirectReason, after: TimeInterval?)
        /// A wait with its own length and its own cause (the device limit,
        /// tickets that keep being refused): no strike, nothing added to the
        /// soft back-off, and a return from the background doesn't end it.
        case hold(SiloDirectReason, for: TimeInterval)
        /// No more attempts this run.
        case disabled(SiloDirectReason)
        /// The account changed under the request.
        case identityChanged
    }

    /// Whether a failed engine start counts against the engine or the path,
    /// by the engine's own code for it. A start that couldn't reach or was
    /// turned away by the coordination service says nothing about either, so
    /// it waits instead.
    private func startFailureOutcome(_ error: SiloDirectEngineError) -> StartOutcome {
        if SiloDirectEngineCode.coordination.contains(error.number) { return .retryLater(.coordinationFailed, after: nil) }
        return .failed(.engineFailed)
    }

    private func finishStart(_ outcome: StartOutcome, context: SiloDirectContext) {
        startTask = nil
        startingContext = nil
        if running == nil { active.withLock { $0 = false } }
        switch outcome {
        case .refused(let reason):
            let lifetime = reason == .serverUnsupported ? environment.timing.refusalLifetime * 6 : environment.timing.refusalLifetime
            refuse(reason, context: context, lifetime: lifetime)
        case .failed(let reason):
            strike(reason)
        case .retryLater(let reason, let after):
            softFailures += 1
            let timing = environment.timing
            // A coordination service that keeps failing costs an enrollment
            // and an engine start each time, so its wait grows further.
            let limit = reason == .coordinationFailed ? timing.coordinationBackoffLimit : timing.softBackoffLimit
            let backoff = min(timing.softBackoff * pow(2, Double(min(softFailures, 8) - 1)), limit)
            refuse(reason, context: context, lifetime: after ?? backoff)
        case .hold(let reason, let pause):
            refuse(reason, context: context, lifetime: pause, isHeld: true)
        case .disabled(let reason):
            setState(.disabledForRun(reason), reason: reason, isFailure: true)
        case .identityChanged:
            setState(.off, reason: .identityChanged)
        }
    }

    private func refuse(_ reason: SiloDirectReason, context: SiloDirectContext, lifetime: TimeInterval, isHeld: Bool = false) {
        refusal = Refusal(
            context: context,
            until: lifetime.isFinite ? environment.now().addingTimeInterval(lifetime) : .distantFuture,
            isHeld: isHeld)
        setState(.ineligible(reason), reason: reason)
    }

    // MARK: - Refused tickets

    /// Whether one more enrollment may answer a refused ticket for this
    /// account, and if so counts it. A refused ticket means another session
    /// of the account enrolled this device, or the enrollment was withdrawn,
    /// and a new enrollment is the answer (contract rule 2). When each new
    /// enrollment is accepted and its ticket refused again (two devices that
    /// share a device ID, or a server fault), enrolling yet again only takes
    /// the path from whoever holds it, so the answers are counted in a
    /// window of time: at a start or while running, and whatever the path
    /// did in between.
    private func mayEnrollAfterTicketRejection(context: SiloDirectContext) -> Bool {
        let now = environment.now()
        var times = ticketRejections?.context == context ? ticketRejections?.at ?? [] : []
        times.removeAll { now.timeIntervalSince($0) >= environment.timing.ticketRejectionWindow }
        defer { ticketRejections = (context, times) }
        guard times.count < environment.timing.ticketRejectionLimit else { return false }
        times.append(now)
        return true
    }

    /// What follows a start whose ticket was refused: a short wait and
    /// another enrollment, or the long wait once that has been tried too
    /// often.
    private func ticketRejectedOutcome(context: SiloDirectContext) -> StartOutcome {
        mayEnrollAfterTicketRejection(context: context)
            ? .retryLater(.ticketRejected, after: environment.timing.authRetry)
            : ticketRejectionHold(context: context)
    }

    /// The wait after too many refused tickets. It doubles each time the
    /// limit is reached again soon after the last wait ended, up to an hour.
    /// Nothing was learnt about the path, so nothing is counted against it.
    private func ticketRejectionHold(context: SiloDirectContext) -> StartOutcome {
        let now = environment.now()
        let timing = environment.timing
        var count = 1
        if let last = ticketRejectionHolds, last.context == context,
           now.timeIntervalSince(last.at) < last.pause + timing.ticketRejectionWindow {
            count = last.count + 1
        }
        let pause = min(timing.ticketRejectionBackoff * pow(2, Double(min(count, 8) - 1)), timing.ticketRejectionBackoffLimit)
        ticketRejectionHolds = (context, count, now, pause)
        return .hold(.ticketRejectedRepeatedly, for: pause)
    }

    private func ticketRejectionIsDue(_ now: Date) -> Bool {
        running?.lastTicketRenewalForRejection.map { now.timeIntervalSince($0) >= 10 } ?? true
    }

    /// Answers a ticket the engine says was refused while it runs. False
    /// means the engine was stopped.
    private func renewAfterTicketRejection(epoch renewalEpoch: UInt64) async -> Bool {
        guard epoch == renewalEpoch, let current = running else { return false }
        guard mayEnrollAfterTicketRejection(context: current.context) else {
            guard await stopEngine() else { return false }
            finishStart(ticketRejectionHold(context: current.context), context: current.context)
            return false
        }
        running?.lastTicketRenewalForRejection = environment.now()
        running?.pathLostSince = nil
        if await renew(epoch: renewalEpoch) { startRenewal(epoch: renewalEpoch) }
        return epoch == renewalEpoch && running != nil
    }

    // MARK: - Capability

    private func readCapability(
        context: SiloDirectContext, remaining: () -> TimeInterval
    ) async -> Result<SiloDirectPlan, StartOutcome> {
        let cached = capabilityCache.flatMap {
            $0.serverID == context.identity.serverId && $0.route == context.route ? $0 : nil
        }
        var tries = 0
        while true {
            tries += 1
            let answer: HTTPRawResponse?
            do {
                // Bounded by what is left of the start's budget in total,
                // not only by the client's quiet-gap timeout.
                let capability = environment.capability
                let etag = cached?.etag
                answer = try await Self.withinTimeLimit(max(1, remaining())) { try await capability(etag, context) }
            } catch HTTPError.requestIdentityChanged {
                return .failure(.identityChanged)
            } catch {
                // No network, or no answer: nothing about the path.
                diagnostics.capabilityRead(nil, httpStatus: nil)
                return .failure(.retryLater(.capabilityFailed, after: nil))
            }
            guard let answer else { return .failure(.refused(.v1Server)) }
            switch answer.statusCode {
            case 200:
                guard let document = try? JSONDecoder().decode(SiloDirectCapability.self, from: answer.data) else {
                    diagnostics.capabilityRead(nil, httpStatus: 200)
                    return .failure(.refused(.invalidCapability))
                }
                capabilityCache = CachedCapability(
                    serverID: context.identity.serverId, route: context.route,
                    etag: answer.header("ETag"), document: document)
                diagnostics.capabilityRead(document, httpStatus: 200)
                return evaluate(document, context: context)
            case 304:
                guard let cached else { return .failure(.retryLater(.capabilityFailed, after: nil)) }
                diagnostics.capabilityRead(cached.document, httpStatus: 304)
                return evaluate(cached.document, context: context)
            case 404, 405, 501:
                diagnostics.capabilityRead(nil, httpStatus: answer.statusCode)
                return .failure(.refused(.serverUnsupported))
            case 403:
                diagnostics.capabilityRead(nil, httpStatus: 403)
                return .failure(.refused(.notAllowed))
            case 401:
                // The access token has expired and this request never renews
                // it. An ordinary request will have by the next intent.
                diagnostics.capabilityRead(nil, httpStatus: 401)
                return .failure(.retryLater(.capabilityFailed, after: environment.timing.authRetry))
            case 429, 503:
                diagnostics.capabilityRead(nil, httpStatus: answer.statusCode)
                let named = SiloDirectEligibility.retryAfter(answer.header("Retry-After"))
                guard tries < 2, let wait = named, wait < remaining() else {
                    return .failure(.retryLater(.capabilityFailed, after: named))
                }
                do { try await environment.sleep(wait) } catch { return .failure(.identityChanged) }
            default:
                diagnostics.capabilityRead(nil, httpStatus: answer.statusCode)
                return .failure(.retryLater(.capabilityFailed, after: nil))
            }
        }
    }

    private func evaluate(_ document: SiloDirectCapability, context: SiloDirectContext) -> Result<SiloDirectPlan, StartOutcome> {
        switch SiloDirectEligibility.evaluate(document, route: context.route) {
        case .success(let plan): return .success(plan)
        case .failure(let refusal): return .failure(.refused(refusal.reason))
        }
    }

    // MARK: - Enrollment

    private enum EnrollAnswer {
        case enrolled(SiloDirectEnrollment)
        case nodeKeyConflict
        /// Ask again after this many seconds. `named` is true when the wait
        /// is the server's own `Retry-After`.
        case retry(after: TimeInterval, named: Bool)
        case stop(StartOutcome)
    }

    /// `timeLimit` bounds the whole request; a start passes what is left of
    /// its budget, a renewal nothing.
    /// Runs `operation`, and gives up with `SiloDirectTimeLimit` (cancelling
    /// it) once `seconds` have passed in real time.
    static func withinTimeLimit<T: Sendable>(
        _ seconds: TimeInterval, _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw SiloDirectTimeLimit()
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw SiloDirectTimeLimit() }
            return first
        }
    }

    private func enroll(
        publicKey: String, context: SiloDirectContext, renewal: Bool, timeLimit: TimeInterval? = nil
    ) async -> EnrollAnswer {
        let answer: HTTPRawResponse?
        do {
            let request = environment.enroll
            if let timeLimit {
                answer = try await Self.withinTimeLimit(max(1, timeLimit)) { try await request(publicKey, context) }
            } else {
                answer = try await request(publicKey, context)
            }
        } catch HTTPError.requestIdentityChanged {
            return .stop(.identityChanged)
        } catch {
            diagnostics.enrollmentFailed(renewal: renewal, status: nil, code: nil)
            return .retry(after: environment.timing.renewalRetry, named: false)
        }
        guard let answer else { return .stop(.refused(.v1Server)) }
        if answer.statusCode == 200 {
            guard let enrollment = try? JSONDecoder().decode(SiloDirectEnrollment.self, from: answer.data),
                  !enrollment.ticket.isEmpty else {
                diagnostics.enrollmentFailed(renewal: renewal, status: 200, code: "invalid_response")
                return .stop(.retryLater(.enrollFailed, after: nil))
            }
            return .enrolled(enrollment)
        }
        let code = HTTPError.http(statusCode: answer.statusCode, body: String(data: answer.data, encoding: .utf8)).serverErrorCode
        diagnostics.enrollmentFailed(renewal: renewal, status: answer.statusCode, code: code)
        let retryAfter = SiloDirectEligibility.retryAfter(answer.header("Retry-After"))
        switch answer.statusCode {
        case 401:
            // The login session ended, or its token was rotated while the
            // request was out. Ordinary requests renew it; this one never does.
            return renewal
                ? .retry(after: environment.timing.renewalRetry, named: false)
                : .stop(.retryLater(.sessionExpired, after: environment.timing.authRetry))
        case 403:
            return .stop(.refused(.notAllowed))
        case 404:
            // The capability route exists, so this is the contract's other
            // 404: the profile was deleted while the request ran.
            return .stop(.retryLater(.enrollFailed, after: nil))
        case 405, 501:
            return .stop(.refused(.serverUnsupported))
        case 409:
            switch code {
            case "direct_node_key_conflict": return .nodeKeyConflict
            // Contract: show the limit. Vivid has no place to show it, so it
            // stays on the regular path and asks again once a lease could
            // have lapsed and freed a slot. Like every refusal it holds for
            // this account on this server only.
            case "direct_device_limit":
                return .stop(.hold(.deviceLimit, for: environment.timing.deviceLimitRetry))
            default:
                capabilityCache = nil
                return .stop(.refused(.serverDisabled))
            }
        case 422:
            // The server found the request wrong. Asking again soon won't
            // help, and it says nothing about the path.
            return .stop(.retryLater(.enrollRefused, after: environment.timing.softBackoffLimit))
        case 408, 429, 500...599:
            return .retry(after: retryAfter ?? environment.timing.renewalRetry, named: retryAfter != nil)
        default:
            return .stop(.retryLater(.enrollFailed, after: nil))
        }
    }

    /// Renews at half of what is left of the lease and hands each new ticket
    /// to the engine, for as long as this engine runs.
    private func startRenewal(epoch renewalEpoch: UInt64) {
        renewalTask?.cancel()
        let sleep = environment.sleep
        renewalTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = await self?.nextRenewalDelay(epoch: renewalEpoch) else { return }
                do { try await sleep(delay) } catch { return }
                guard await self?.renew(epoch: renewalEpoch) == true else { return }
            }
        }
    }

    private var renewalRetryDelay: TimeInterval?

    private func nextRenewalDelay(epoch renewalEpoch: UInt64) -> TimeInterval? {
        guard epoch == renewalEpoch, let running else { return nil }
        if let retry = renewalRetryDelay {
            renewalRetryDelay = nil
            return retry
        }
        return SiloDirectEligibility.renewalDelay(expiresAt: running.expiresAt, now: environment.now())
    }

    /// One renewal. False ends the loop.
    ///
    /// The renewal loop, a return to the foreground and a refused ticket can
    /// all want one at the same moment: a process that was suspended runs
    /// its overdue timers as it resumes, just before the scene becomes
    /// active. They share one request. It runs in a task of its own, so
    /// replacing the loop doesn't cancel a request that is already out;
    /// only stopping the engine does.
    private func renew(epoch renewalEpoch: UInt64) async -> Bool {
        guard epoch == renewalEpoch, running != nil else { return false }
        if let renewing { return await renewing.value && epoch == renewalEpoch && running != nil }
        let task = Task { await self.performRenewal(epoch: renewalEpoch) }
        renewing = task
        let result = await task.value
        if renewing == task { renewing = nil }
        return result
    }

    private func performRenewal(epoch renewalEpoch: UInt64) async -> Bool {
        guard epoch == renewalEpoch, let current = running else { return false }
        // The renewal is pinned to the account it was started for, here and
        // again where the request is signed.
        guard case .success(let context) = await environment.currentContext(), context == current.context else {
            if epoch == renewalEpoch { await stop(reason: .identityChanged, withdraw: false) }
            return false
        }
        let answer = await enroll(publicKey: current.publicKey, context: current.context, renewal: true)
        // A request that was cancelled says nothing about the server or the
        // lease, and must not stop the engine as if it had.
        guard epoch == renewalEpoch, running != nil, !Task.isCancelled else { return false }
        switch answer {
        case .enrolled(let enrollment):
            let leaseAlreadyOver = enrollment.expiresAt.timeIntervalSince(environment.now()) <= 1
            if leaseAlreadyOver {
                // The server's lease is already over by this device's clock,
                // which runs ahead of the server's. The ticket is still good
                // to the server, so the engine takes it, and the next renewal
                // waits two minutes instead of going at once.
                // Two minutes keeps the ten-minute lease alive without a
                // request every few seconds.
                running?.expiresAt = environment.now().addingTimeInterval(240)
                renewalRetryDelay = 120
            } else {
                running?.expiresAt = enrollment.expiresAt
            }
            let session = current.session
            let ticket = enrollment.ticket
            _ = await Self.blocking { session.setTicket(ticket) }
            diagnostics.enrolled(
                renewal: true,
                leaseSeconds: max(0, Int(enrollment.expiresAt.timeIntervalSince(environment.now()))),
                publicNodeKey: current.publicKey, keyStored: current.keyStored)
            // After the renewal is recorded, so the record keeps the code.
            if leaseAlreadyOver { diagnostics.renewalLeaseAlreadyOver() }
            return epoch == renewalEpoch
        case .nodeKeyConflict:
            // Another device took this key. The engine can't change keys
            // while it runs, so it starts again with a new one.
            _ = environment.keys.replace(current.keyOwner)
            await stop(reason: .nodeKeyConflict, withdraw: false)
            if openPlayers > 0 { await ensureStarted() }
            return false
        case .retry(let after, _):
            guard environment.now().addingTimeInterval(after) < (running?.expiresAt ?? current.expiresAt) else {
                // The server couldn't be reached for the whole lease. That
                // is the network or the server, not the path: stop, and ask
                // again later without counting it.
                guard await stopEngine() else { return false }
                finishStart(.retryLater(.leaseExpired, after: nil), context: current.context)
                return false
            }
            renewalRetryDelay = after
            return true
        case .stop(let outcome):
            guard await stopEngine() else { return false }
            finishStart(outcome, context: current.context)
            return false
        }
    }

    // MARK: - While running

    private func startStatusPolling(epoch pollEpoch: UInt64) {
        statusTask?.cancel()
        let interval = environment.timing.statusInterval
        let sleep = environment.sleep
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollWillWait(epoch: pollEpoch)
                do { try await sleep(interval) } catch { return }
                guard await self?.pollStatus(epoch: pollEpoch) == true else { return }
            }
        }
    }

    /// Reads the engine's status and new events into diagnostics, keeps the
    /// snapshot's path flag current, renews at once when the engine says its
    /// ticket was refused, and gives up on an engine whose path stays gone.
    private func pollWillWait(epoch pollEpoch: UInt64) {
        guard epoch == pollEpoch else { return }
        running?.pollSleepBegan = environment.now()
    }

    private func pollStatus(epoch pollEpoch: UInt64) async -> Bool {
        guard epoch == pollEpoch, let current = running else { return false }
        // The wait took far longer than it asked for: the process was
        // suspended, and its timers ran as it resumed. The engine hasn't
        // had time to notice a path that died meanwhile, so what it says in
        // this read isn't believed, and the return to the foreground
        // rebinds its sockets.
        let wasSuspended = isOverdue(current.pollSleepBegan, now: environment.now())
        running?.pollSleepBegan = nil
        if wasSuspended {
            running?.suspectedSuspension = true
            live.withLock { $0?.pathIsDirect = false }
        }
        let rebinds = current.rebinds
        let session = current.session
        let since = current.lastEventSequence
        var (status, page) = await Self.blocking { (session.status(), session.events(since: since)) }
        guard epoch == pollEpoch, running != nil else { return false }
        if status.needsReadiness {
            // The engine withdraws its "ready" whenever the path drops (a
            // rebind after a network change, a refused ticket) and gives it
            // back only when asked. The path is direct again, so ask: the
            // answer comes at once when both directions still work.
            let timeout = Int32(min(environment.timing.statusInterval, 2) * 1000)
            if await Self.blocking({ session.waitUntilReady(timeoutMs: timeout) }) {
                status = await Self.blocking { session.status() }
            }
            guard epoch == pollEpoch, running != nil else { return false }
        }
        let events = record(status, page)

        // The gateway stopped listening, which the system can do to a
        // suspended app's sockets. Its URLs are dead: nothing is handed it
        // again, and the engine is started afresh.
        if status.isGatewayClosed || status.state != "running" || events.contains(where: \.isGatewayClosed) {
            await restartEngine(reason: .gatewayClosed)
            return false
        }

        let isDirect = status.isDirect
        if wasSuspended || running?.rebinds != rebinds {
            // Read too soon after a suspension, or from before a rebind:
            // the next read decides.
            live.withLock { $0?.pathIsDirect = false }
        } else {
            live.withLock { $0?.pathIsDirect = isDirect }
            // The process has run for a whole interval since any suspension
            // and the engine still has its path: the sockets survived.
            if isDirect { running?.suspectedSuspension = false }
        }
        let now = environment.now()
        if isDirect, failures > 0, let since = running?.playingSince,
           now.timeIntervalSince(since) >= environment.timing.successReset {
            // A direct plan has played for a while: the path is good.
            failures = 0
            lastStrike = nil
        }
        if now.timeIntervalSince(current.lastCapabilityCheck) >= environment.timing.capabilityInterval {
            guard await recheckCapability(epoch: pollEpoch) else { return false }
        }

        // A refused ticket means another session of the account enrolled this
        // device, or the enrollment was withdrawn: enroll again (contract
        // rule 2). Only events no read has seen before are looked at, so one
        // rejection is acted on once however long the engine keeps its last
        // error.
        if events.contains(where: \.isTicketRejection), ticketRejectionIsDue(now) {
            return await renewAfterTicketRejection(epoch: pollEpoch)
        }

        if isDirect {
            running?.pathLostSince = nil
        } else if let since = running?.pathLostSince {
            if now.timeIntervalSince(since) >= environment.timing.pathLossLimit {
                await restartEngine(reason: .pathLost)
                return false
            }
        } else {
            running?.pathLostSince = now
        }
        return true
    }

    /// Stops an engine whose gateway has closed or whose path has stayed
    /// gone, and starts another after a short wait. The first time costs
    /// nothing. A second within `restartWindow` means the restart didn't
    /// help, and counts as a failure of the path.
    private func restartEngine(reason: SiloDirectReason) async {
        let now = environment.now()
        recentRestarts.removeAll { now.timeIntervalSince($0) > environment.timing.restartWindow }
        guard recentRestarts.isEmpty else {
            recentRestarts = []
            await fail(reason)
            return
        }
        recentRestarts.append(now)
        guard let context = running?.context ?? startingContext else { return }
        live.withLock { $0 = nil }
        guard await stopEngine() else { return }
        let delay = environment.timing.restartDelay
        refuse(reason, context: context, lifetime: delay)
        // Something is playing or was about to: don't wait for the next
        // detail page.
        let recentIntent = lastIntentAt.map { now.timeIntervalSince($0) < 120 } ?? false
        guard openPlayers > 0 || recentIntent else { return }
        let sleep = environment.sleep
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            await self?.ensureStarted()
        }
    }

    /// `static_network` is on, so the engine learns about network changes
    /// from here: it rebinds its sockets and probes again.
    private func startNetworkWatch() {
        guard environment.watchesNetwork, pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        let first = SiloDirectLocked(true)
        monitor.pathUpdateHandler = { [weak self] path in
            // What matters to the engine: whether there is a network, and
            // which interfaces carry it.
            let signature = "\(path.status)|" + path.availableInterfaces.map { "\($0.name):\($0.type)" }.joined(separator: ",")
            // The first update only reports the path as it already is.
            let isFirst = first.withLock { value -> Bool in
                defer { value = false }
                return value
            }
            Task { await self?.networkPathUpdated(signature, isFirst: isFirst) }
        }
        monitor.start(queue: DispatchQueue(label: "com.blurbery.vivid.silodirect.path", qos: .utility))
        pathMonitor = monitor
    }

    /// The monitor reports several updates for one change, and some that
    /// change nothing the engine uses. Each rebind drops the path for a
    /// moment, so the engine is told once, after the updates have settled,
    /// and only when the interfaces really differ.
    private func networkPathUpdated(_ signature: String, isFirst: Bool) {
        if isFirst || lastNetworkSignature == nil {
            lastNetworkSignature = signature
            return
        }
        networkChangeTask?.cancel()
        let sleep = environment.sleep
        let wait = environment.timing.networkDebounce
        networkChangeTask = Task { [weak self] in
            do { try await sleep(wait) } catch { return }
            await self?.networkPathSettled(signature)
        }
    }

    private func networkPathSettled(_ signature: String) async {
        networkChangeTask = nil
        guard signature != lastNetworkSignature else { return }
        lastNetworkSignature = signature
        guard let session = running?.session else { return }
        await rebind(session)
    }

    /// Asks a running engine's server whether it still offers direct
    /// connections (contract rule 1), with the validator from the last read.
    /// A server that has turned them off, or whose host is draining, stops
    /// the engine at once and without a strike; a title playing over it then
    /// fails over through the player's own recovery. A read that fails
    /// changes nothing. False means the engine was stopped.
    private func recheckCapability(epoch checkEpoch: UInt64) async -> Bool {
        guard epoch == checkEpoch, let current = running else { return false }
        running?.lastCapabilityCheck = environment.now()
        let cached = capabilityCache.flatMap {
            $0.serverID == current.context.identity.serverId && $0.route == current.context.route ? $0 : nil
        }
        guard let answer = try? await environment.capability(cached?.etag, current.context),
              epoch == checkEpoch, running != nil else { return epoch == checkEpoch && running != nil }
        let refused: SiloDirectReason?
        let document: SiloDirectCapability?
        switch answer.statusCode {
        case 200:
            guard let decoded = try? JSONDecoder().decode(SiloDirectCapability.self, from: answer.data) else { return true }
            capabilityCache = CachedCapability(
                serverID: current.context.identity.serverId, route: current.context.route,
                etag: answer.header("ETag"), document: decoded)
            diagnostics.capabilityRead(decoded, httpStatus: 200)
            document = decoded
        case 304:
            // Unchanged since the last read, which may have come while a
            // title was playing and so not been acted on yet.
            guard let cached else { return true }
            document = cached.document
        case 403:
            document = nil
        case 404, 405, 501:
            document = nil
        default:
            // An answer that says nothing about the capability.
            return true
        }
        if let document {
            switch SiloDirectEligibility.evaluate(document, route: current.context.route) {
            case .failure(let refusal):
                refused = refusal.reason
            case .success(let plan):
                // The values the engine was started with can't be changed
                // while it runs. New ones take effect at the next start,
                // which is now when nothing is playing.
                let unchanged = plan.apiNodeKey == current.plan.apiNodeKey && plan.tlsPin == current.plan.tlsPin
                    && plan.protocolRevision == current.plan.protocolRevision
                    && plan.stunServers == current.plan.stunServers
                    && plan.ackDecimation == current.plan.ackDecimation
                    && plan.receiveWindowMiB == current.plan.receiveWindowMiB
                guard !unchanged, openPlayers == 0 else { return true }
                await stop(reason: .capabilityChanged, withdraw: false)
                await ensureStarted()
                return false
            }
        } else {
            refused = answer.statusCode == 403 ? .notAllowed : .serverUnsupported
        }
        guard let refused else { return true }
        guard await stopEngine() else { return false }
        refuse(refused, context: current.context, lifetime: environment.timing.refusalLifetime)
        return false
    }

    private func directFailed(_ gateway: SiloDirectGateway, reason: SiloDirectReason) async {
        guard running?.gateway == gateway else { return }
        await fail(reason)
    }

    /// A direct plan reached its first frame. The count of failures clears
    /// once it has kept playing for `successReset`, not at once: a path that
    /// starts and then dies every time must still add up.
    private func directSucceeded(_ gateway: SiloDirectGateway) async {
        guard let current = running, current.gateway == gateway else { return }
        running?.playingSince = environment.now()
        let session = current.session
        let status = await Self.blocking { session.status() }
        guard running?.gateway == gateway else { return }
        if status.isDirect { running?.healthyTransportFailures = status.transportFailures }
    }

    /// The count starts again when no path failure has followed the last
    /// pause for `strikeDecay`.
    private func fadeStrikes() {
        guard failures > 0, let last = lastStrike,
              environment.now().timeIntervalSince(last.at) >= last.pause + environment.timing.strikeDecay else { return }
        failures = 0
        lastStrike = nil
    }

    // MARK: - Stopping

    /// A failure of the path or the engine: the engine stops and direct
    /// connections pause, for longer each time, up to an hour.
    private func fail(_ reason: SiloDirectReason) async {
        // The pause is in place before anything suspends, so an intent that
        // arrives while the engine is stopping finds it and starts nothing.
        live.withLock { $0 = nil }
        strike(reason)
        await stopEngine()
    }

    /// Counts one failure of the path or the engine and pauses: a minute,
    /// ten minutes, then an hour each time. Nothing here lasts until the app
    /// is relaunched.
    private func strike(_ reason: SiloDirectReason) {
        fadeStrikes()
        failures += 1
        let cooldowns = environment.timing.cooldowns
        let pause = cooldowns[min(failures, cooldowns.count) - 1]
        let now = environment.now()
        lastStrike = (now, pause)
        let until = now.addingTimeInterval(pause)
        setState(.coolingDown(until: until, reason: reason), reason: reason, cooldown: Int(pause), isFailure: true)
        // The record says "cooling down" only while that is true.
        cooldownTask?.cancel()
        let sleep = environment.sleep
        cooldownTask = Task { [weak self] in
            do { try await sleep(pause) } catch { return }
            await self?.cooldownEnded(until: until)
        }
    }

    /// The pause is over and nothing has happened since: direct connections
    /// are simply off until the next intent to play.
    private func cooldownEnded(until: Date) {
        guard case .coolingDown(let end, let reason) = state, end == until else { return }
        cooldownTask = nil
        setState(.off, reason: reason)
    }

    /// Stops everything and, with `withdraw`, tells the server this device
    /// has left. Sign-out calls this without `withdraw`: Silo withdraws a
    /// login session's enrollments itself when the session ends, so signing
    /// out never waits on a second request.
    ///
    /// The withdrawal is sent when this run enrolled the device, and also
    /// when a node key for the signed-in account exists from an earlier run,
    /// since that enrollment may still be live. A device that never enrolled
    /// sends nothing.
    func stop(reason: SiloDirectReason, withdraw: Bool, signingOut: RefreshAccountIdentity? = nil) async {
        beginTeardown()
        defer { endTeardown() }
        restartTask?.cancel()
        restartTask = nil
        let hadActivity = running != nil || startTask != nil
        var withdrawContext = withdraw ? enrolledContext : nil
        var signedOutOwners: Set<String> = []
        var currentKeyOwner: SiloDirectKeyOwner?
        var cleanupContext: SiloDirectContext?
        if reason == .signOut, let account = signingOut {
            // The account sign-out authorised, whatever is current by now:
            // its keys go, and no other account's.
            cleanupContext = SiloDirectContext(identity: account, profileId: "", route: account.serverURL)
        } else if withdraw || reason == .signOut, environment.isSiloActive() {
            switch await environment.currentContext() {
            case .success(let context):
                cleanupContext = context
            case .failure:
                // Signing out from profile selection has no viewing profile,
                // but the account's keys still go.
                cleanupContext = reason == .signOut ? await environment.accountContext() : nil
            }
        }
        if let context = cleanupContext {
            if let enrolled = enrolledContext, enrolled != context {
                // That enrollment was another account's or address's. Its
                // withdrawal would be refused before it was sent, and it
                // lapses by itself; what counts now is the account in use.
                enrolledContext = nil
                withdrawContext = nil
            }
            // Worked out now, while the account is still signed in. The index
            // finds the account's keys however their owner was named when
            // they were made.
            let tags = await environment.accountTags(context)
            var owners = Set(SiloDirectKeyIndex.owners(in: environment.keyIndex.read(), accountTags: tags))
            currentKeyOwner = await environment.keyOwner(context)
            if let current = currentKeyOwner?.owner, environment.keys.has(current) {
                owners.insert(current)
            }
            if let running, running.context == context { owners.insert(running.keyOwner) }
            if withdraw, withdrawContext == nil, !owners.isEmpty,
               SiloDirectEligibility.addressRefusal(route: context.route) == nil {
                withdrawContext = context
            }
            if reason == .signOut {
                // The keys found must be the signed-out account's: if another
                // account took over on this server while they were looked up,
                // none are removed now (they stay indexed for the prune).
                if let account = signingOut, await environment.accountContext()?.identity != account {
                    signedOutOwners = []
                } else {
                    signedOutOwners = owners
                    // The current owner's key is deleted even when the
                    // Keychain couldn't confirm it exists: a key it can't
                    // read now may be readable at the next sign-in. Deleting
                    // a key that isn't there succeeds.
                    if let current = currentKeyOwner?.owner { signedOutOwners.insert(current) }
                }
            }
        }
        let stillOwner = await stopEngine()
        if !signedOutOwners.isEmpty {
            // Signing out removes the account's node keys from this device.
            var index = environment.keyIndex.read()
            for owner in signedOutOwners {
                if environment.keys.remove(owner) {
                    index[owner] = nil
                } else if index[owner] != nil {
                    // The Keychain wouldn't delete it: the entry stays,
                    // marked, so every prune and the next start try again,
                    // even while the signed-out account's card is listed.
                    index[owner]?.pendingRemoval = true
                } else if let tagged = currentKeyOwner, tagged.owner == owner {
                    // A key that never made it into the index gets an entry
                    // now, so it can be found and tried again.
                    index[owner] = .init(serverTag: tagged.serverTag, accountTag: tagged.accountTag, pendingRemoval: true)
                }
            }
            environment.keyIndex.write(index)
        }
        if reason == .signOut {
            // Ending the login session withdraws every enrollment it made or
            // renewed, on the server's side.
            enrolledContext = nil
        }
        if let context = withdrawContext {
            enrolledContext = nil
            // Best effort and bounded, so turning the switch off never waits
            // long on a server that doesn't answer. The lease lapses by
            // itself within ten minutes either way.
            let send = environment.withdraw
            let sleep = environment.sleep
            let limit = environment.timing.withdrawLimit
            let status = await withTaskGroup(of: Int?.self) { group -> Int? in
                group.addTask { (try? await send(context))?.statusCode }
                group.addTask {
                    try? await sleep(limit)
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            diagnostics.withdrawn(status: status)
        }
        // With nothing starting or running there was nothing to stop: a
        // state that says why direct isn't in use (the switch, the address,
        // a build without the engine) stays, and so does a pause.
        // The switch's own state is set by whoever turned it off.
        guard hadActivity, reason != .rowOff else { return }
        // A start that began while this stopped (or withdrew) owns the
        // state now: it is left as that start set it.
        guard stillOwner, running == nil, startTask == nil else { return }
        switch state {
        case .coolingDown, .disabledForRun:
            break
        default:
            setState(.off, reason: reason)
        }
    }

    /// Remembers whose key this is, so it can be found again.
    private func recordKey(_ owner: SiloDirectKeyOwner) {
        var index = environment.keyIndex.read()
        let entry = SiloDirectKeyIndex.Entry(serverTag: owner.serverTag, accountTag: owner.accountTag)
        guard index[owner.owner] != entry else { return }
        index[owner.owner] = entry
        environment.keyIndex.write(index)
    }

    /// Removes the keys of accounts and servers that no longer exist on this
    /// device, such as a saved profile deleted without signing out.
    private func pruneOrphanedKeys() async {
        let index = environment.keyIndex.read()
        guard !index.isEmpty else { return }
        let inUse = running?.keyOwner
        // A key signing out couldn't delete is tried again whatever the
        // registry says; the rest wait for a registry that can be trusted.
        let pending = index.filter { $0.value.pendingRemoval == true }.keys
        let live = await environment.liveAccounts()
        let candidates = live.map { SiloDirectKeyIndex.orphans(in: index, live: $0) } ?? Array(pending)
        let orphans = Set(candidates).filter { $0 != inUse }.sorted()
        guard !orphans.isEmpty else { return }
        var remaining = environment.keyIndex.read()
        for owner in orphans where environment.keys.remove(owner) {
            remaining[owner] = nil
        }
        environment.keyIndex.write(remaining)
    }

    /// Stops in progress. A start waits for them, so a stop and its
    /// withdrawal can't land on an engine started while they ran.
    private var teardownsInFlight = 0
    private var teardownWaiters: [CheckedContinuation<Void, Never>] = []

    private func beginTeardown() { teardownsInFlight += 1 }

    private func endTeardown() {
        teardownsInFlight -= 1
        guard teardownsInFlight == 0 else { return }
        let waiters = teardownWaiters
        teardownWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private func waitForTeardowns() async {
        while teardownsInFlight > 0 {
            await withCheckedContinuation { teardownWaiters.append($0) }
        }
    }

    /// Returns whether nothing newer took over while the native stop ran: a
    /// caller only records its own outcome then, so a start that began
    /// meanwhile (a profile switch and a new intent) keeps its state.
    @discardableResult
    private func stopEngine() async -> Bool {
        epoch &+= 1
        let stoppingEpoch = epoch
        startTask?.cancel()
        startTask = nil
        startingContext = nil
        renewalTask?.cancel()
        renewalTask = nil
        renewalRetryDelay = nil
        renewing?.cancel()
        renewing = nil
        statusTask?.cancel()
        statusTask = nil
        idleTask?.cancel()
        idleTask = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        networkChangeTask?.cancel()
        networkChangeTask = nil
        lastNetworkSignature = nil
        live.withLock { $0 = nil }
        active.withLock { $0 = false }
        guard let stopping = running else { return true }
        running = nil
        await stopSession(stopping.session, since: stopping.lastEventSequence)
        return epoch == stoppingEpoch && running == nil && startTask == nil
    }

    /// Stops one engine session. Stopping discards the session's events and
    /// counts, and they are what says why it is being stopped (a path that
    /// never came, a stream cut off, a refused ticket), so its status and
    /// unread events are read into diagnostics first, in the same hop.
    private func stopSession(_ session: any SiloDirectEngineSession, since: UInt64) async {
        let (status, page) = await Self.blocking { () -> (SiloDirectEngineStatus, SiloDirectEngineEventPage) in
            let last = (session.status(), session.events(since: since))
            // Closes the gateway, so anything still reading through it fails
            // at once and the player's own recovery takes over.
            session.stop()
            return last
        }
        // Its events always go to the record. Its status and "stopped" only
        // when no newer engine has started meanwhile, so they never describe
        // that one.
        diagnostics.engineEvents(page.events)
        if let current = running, current.session !== session { return }
        diagnostics.engineStatus(status)
        diagnostics.engineStopped()
    }

    private func setState(_ next: State, reason: SiloDirectReason?, cooldown: Int? = nil, isFailure: Bool = false) {
        state = next
        diagnostics.transition(to: next.token, reason: reason, failures: failures, cooldownSeconds: cooldown, isFailure: isFailure)
    }

    // MARK: - Helpers

    /// Runs engine calls, which block, off the actor and off Swift's
    /// cooperative threads.
    private static let engineQueue = DispatchQueue(label: "com.blurbery.vivid.silodirect.engine", qos: .utility, attributes: .concurrent)

    private static func blocking<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            engineQueue.async { continuation.resume(returning: work()) }
        }
    }

    private static func milliseconds(from start: Date, to end: Date) -> Int {
        max(0, Int(end.timeIntervalSince(start) * 1000))
    }

    // MARK: - For tests

    var failureCountForTesting: Int { failures }
    var gatewayForTesting: SiloDirectGateway? { running?.gateway }
    func waitForStartForTesting() async { await startTask?.value }
    /// `noteIntentToPlay` without its check of the active server.
    nonisolated func noteIntentForTesting() { Task { await self.intent() } }
}

/// A request that ran past the time it was given.
struct SiloDirectTimeLimit: Error {}
