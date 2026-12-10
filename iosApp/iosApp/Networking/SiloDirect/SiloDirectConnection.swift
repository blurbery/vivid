import Foundation
import Network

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
    struct Live: Sendable {
        var context: SiloDirectContext
        var gateway: SiloDirectGateway
        var isReady: Bool
        var pathIsDirect: Bool
    }

    struct Running {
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
    struct Refusal {
        var context: SiloDirectContext?
        var until: Date
        /// True for a wait that has its own length for a reason (the device
        /// limit, tickets that keep being refused): a return from the
        /// background doesn't end it early.
        var isHeld = false
    }

    struct CachedCapability {
        let serverID: String
        let route: String
        let etag: String?
        let document: SiloDirectCapability
    }

    let environment: SiloDirectEnvironment
    let diagnostics: SiloDirectDiagnostics
    nonisolated let live = SiloDirectLocked<Live?>(nil)
    /// True while anything is starting or running, so the hooks called from
    /// hot paths cost one lock when it isn't.
    nonisolated let active = SiloDirectLocked(false)
    nonisolated static let generations = SiloDirectLocked<UInt64>(0)

    var state: State = .off
    var running: Running?
    /// Bumped by every start and stop. Work that suspended checks it before
    /// it touches anything.
    var epoch: UInt64 = 0
    var startingContext: SiloDirectContext?
    var startTask: Task<Void, Never>?
    var renewalTask: Task<Void, Never>?
    var statusTask: Task<Void, Never>?
    var idleTask: Task<Void, Never>?
    var pathMonitor: NWPathMonitor?
    var failures = 0
    /// When the last path failure was counted and how long its pause was, so
    /// the count can fade.
    var lastStrike: (at: Date, pause: TimeInterval)?
    /// Waits in a row for things that aren't the path's fault.
    var softFailures = 0
    /// The account the strikes were counted against. A different account
    /// starts with a clean count; a ban for the run stays.
    var strikeContext: SiloDirectContext?
    private var prunedKeys = false
    var recentRestarts: [Date] = []
    var restartTask: Task<Void, Never>?
    var networkChangeTask: Task<Void, Never>?
    var lastNetworkSignature: String?
    var recordedEngineLoad = false
    /// The account this process enrolled and hasn't withdrawn, so a
    /// withdrawal is only ever sent for an enrollment that exists.
    var enrolledContext: SiloDirectContext?
    var capabilityCache: CachedCapability?
    /// A server or address "no", with the context it was for and when to
    /// ask again.
    var refusal: Refusal?
    /// The renewal request in flight, so that the renewal loop, a return to
    /// the foreground and a refused ticket share one request.
    var renewing: Task<Bool, Never>?
    /// Enrollments made because a ticket was refused, for one account, with
    /// the times they were made.
    var ticketRejections: (context: SiloDirectContext, at: [Date])?
    /// How many times in a row those reached their limit, and when and for
    /// how long direct connections last waited because of it.
    var ticketRejectionHolds: (context: SiloDirectContext, count: Int, at: Date, pause: TimeInterval)?
    var cooldownTask: Task<Void, Never>?
    private nonisolated let openPlayerIDs = SiloDirectLocked<Set<ObjectIdentifier>>([])
    var lastIntentAt: Date?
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

    nonisolated var isInBackground: Bool { scene.withLock { $0.inBackground } }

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

    var openPlayers: Int { openPlayerIDs.withLock { $0.count } }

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
    func isOverdue(_ began: Date?, now: Date) -> Bool {
        guard let began else { return false }
        return now.timeIntervalSince(began) > environment.timing.statusInterval * 3
    }

    /// Tells the engine to rebind its sockets and probe again. The path is
    /// unconfirmed from here until a status read made afterwards says
    /// otherwise, so nothing is handed the gateway in between.
    func rebind(_ session: any SiloDirectEngineSession) async {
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
    func record(_ status: SiloDirectEngineStatus, _ page: SiloDirectEngineEventPage) -> [SiloDirectEngineEvent] {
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

    func scheduleIdleCheck() {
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

    var renewalRetryDelay: TimeInterval?

    /// Stops in progress. A start waits for them, so a stop and its
    /// withdrawal can't land on an engine started while they ran.
    var teardownsInFlight = 0
    var teardownWaiters: [CheckedContinuation<Void, Never>] = []

    // MARK: - Helpers

    /// Runs engine calls, which block, off the actor and off Swift's
    /// cooperative threads.
    private static let engineQueue = DispatchQueue(label: "com.blurbery.vivid.silodirect.engine", qos: .utility, attributes: .concurrent)

    static func blocking<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            engineQueue.async { continuation.resume(returning: work()) }
        }
    }

    static func milliseconds(from start: Date, to end: Date) -> Int {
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
