import Foundation

/// The player Prism keeps in step with the group.
@MainActor
protocol PrismPlaybackTarget: AnyObject {
    /// The player's state right now, with the group title it is showing.
    var prismSnapshot: PrismPlayerSnapshot { get }
    /// Applies a change from the group. It must not be reported back as a
    /// local intent.
    func prismApply(_ command: PrismPlayerCommand)
}

/// Carries Prism's messages to the other participants.
@MainActor
protocol PrismTransport: AnyObject {
    var localPeerID: PrismPeerID { get }
    /// Sends to one peer, or to everyone when `peer` is nil.
    func send(_ message: PrismWireMessage, to peer: PrismPeerID?)
}

/// Runs a `PrismSyncEngine` against a real player and transport: feeds it
/// the viewer's actions, the group's messages and a tick, and carries out
/// its effects.
///
/// Echo suppression has two layers. Here, any intent that arrives while a
/// group command is being applied is dropped, so a player that reports its
/// own programmatic changes still can't send them back. In the engine, an
/// intent that wouldn't change the group's state is dropped as well.
@MainActor
final class PrismSyncCoordinator {
    typealias Clock = @MainActor () -> Double

    /// Wall-clock seconds. Devices keep network time, so this starts close
    /// to every peer's and `PrismClockSync` refines the rest.
    static let systemClock: Clock = { Date().timeIntervalSince1970 }

    weak var target: (any PrismPlaybackTarget)?
    /// Called when the group moved to a title the player doesn't show,
    /// such as the next episode, so the host can find it and load it.
    var onLoadTitle: ((PrismTitle) -> Void)?
    /// Called whenever the group's state changes, for the interface.
    var onStateChange: ((PrismPlaybackState?) -> Void)?

    private let transport: any PrismTransport
    private let clock: Clock
    private var engine: PrismSyncEngine
    private(set) var isApplyingGroupCommand = false
    private(set) var isRunning = false
    private var tickTask: Task<Void, Never>?
    private var holdObservation: HoldObservation?

    init(
        transport: any PrismTransport,
        mayStartGroup: Bool,
        configuration: PrismSyncEngine.Configuration = PrismSyncEngine.Configuration(),
        clock: @escaping Clock = PrismSyncCoordinator.systemClock
    ) {
        self.transport = transport
        self.clock = clock
        self.engine = PrismSyncEngine(
            localID: transport.localPeerID, mayStartGroup: mayStartGroup, configuration: configuration
        )
    }

    var groupState: PrismPlaybackState? { engine.groupState }
    var groupPlayHeld: Bool { engine.groupPlayHeld }
    var peerCount: Int { engine.peerCount }
    var isNudging: Bool { engine.isNudging }

    // MARK: - Lifecycle

    /// Asks the group for its state. `tickInterval` nil leaves ticking to
    /// the caller, which tests use to drive time themselves.
    func start(tickInterval: Duration? = .seconds(1)) {
        guard !isRunning else { return }
        isRunning = true
        observeHolds()
        let now = clock()
        step { $0.start(now: now) }
        guard let tickInterval else { return }
        tickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: tickInterval) } catch { return }
                self?.tick()
            }
        }
    }

    /// Stops ticking and forgets the player. Nothing is sent: leaving the
    /// session is SharePlay's to announce.
    func stop() {
        isRunning = false
        tickTask?.cancel()
        tickTask = nil
        holdObservation = nil
        target = nil
        onLoadTitle = nil
        onStateChange = nil
    }

    // MARK: - Inputs

    /// The viewer did something on this device.
    func localIntent(_ intent: PrismLocalIntent) {
        guard isRunning, !isApplyingGroupCommand else { return }
        let snapshot = target?.prismSnapshot ?? .idle
        // Only the viewer's own Play ends a hold, and it has by the time it
        // is reported. A Play reported by a player that is still held was
        // refused (the resume after a scrub, a server's command), so it
        // didn't happen and isn't the group's.
        if intent == .play, snapshot.isLocallyHeld { return }
        let now = clock()
        step { $0.handleLocalIntent(intent, snapshot: snapshot, now: now) }
    }

    func receive(_ message: PrismWireMessage, from peer: PrismPeerID) {
        guard isRunning else { return }
        let snapshot = target?.prismSnapshot ?? .idle
        let now = clock()
        step { $0.handle(message, from: peer, snapshot: snapshot, now: now) }
    }

    /// The session's participants, this device included or not.
    func participantsChanged(_ participants: Set<PrismPeerID>) {
        guard isRunning else { return }
        let now = clock()
        step { $0.updatePeers(participants, now: now) }
    }

    /// Applies the group's state again once the player is ready, as after
    /// it reloads the title in another version.
    func requestReapply() {
        engine.markPendingApply()
        tick()
    }

    /// The host couldn't load the group's title yet; ask for it again on
    /// the next tick.
    func titleLoadDeferred() {
        engine.forgetRequestedTitle()
    }

    /// Runs the engine's regular work. Called by the tick task, and when
    /// the player becomes ready so a pending state applies at once.
    func tick() {
        guard isRunning else { return }
        let snapshot = target?.prismSnapshot ?? .idle
        let now = clock()
        step { $0.tick(snapshot: snapshot, now: now) }
    }

    // MARK: - Holds

    /// Removes its observer when released, so a coordinator that is dropped
    /// without `stop()` leaves nothing behind.
    private final class HoldObservation {
        private let token: any NSObjectProtocol

        init(_ token: any NSObjectProtocol) {
            self.token = token
        }

        deinit {
            NotificationCenter.default.removeObserver(token)
        }
    }

    /// A hold shorter than a tick would never be seen, so each one is
    /// sampled the moment it begins.
    private func observeHolds() {
        let token = NotificationCenter.default.addObserver(
            forName: VividPlaybackHold.holdBeganNotification, object: nil, queue: nil
        ) { [weak self] _ in
            // Posted on the main thread, by the hold itself.
            MainActor.assumeIsolated { self?.holdBegan() }
        }
        holdObservation = HoldObservation(token)
    }

    /// The player was just held for a call, Siri, an alarm or lost
    /// headphones. Reads the player as `tick()` does, so the engine knows of
    /// the hold now instead of up to a tick later. Unlike a tick it sends and
    /// applies nothing: no clock probe, no offer of this device's playback
    /// and no pending state.
    func holdBegan() {
        guard isRunning, let snapshot = target?.prismSnapshot else { return }
        engine.holdBegan(snapshot: snapshot)
    }

    // MARK: - Effects

    /// Runs one engine step and carries out its effects. The state is read
    /// before the step, so a change it makes is reported.
    private func step(_ work: (inout PrismSyncEngine) -> [PrismEffect]) {
        let before = engine.groupState
        let effects = work(&engine)
        perform(effects)
        if engine.groupState != before {
            onStateChange?(engine.groupState)
        }
    }

    private func perform(_ effects: [PrismEffect]) {
        for effect in effects {
            switch effect {
            case .broadcast(let message):
                transport.send(message, to: nil)
            case .send(let message, let peer):
                transport.send(message, to: peer)
            case .apply(let command):
                // Asked again as each Play is carried out: the engine decided
                // on a snapshot read before these effects began, and only
                // the viewer's own Play starts a held player.
                if command == .play, target?.prismSnapshot.isLocallyHeld == true { continue }
                isApplyingGroupCommand = true
                target?.prismApply(command)
                isApplyingGroupCommand = false
            case .loadTitle(let title):
                onLoadTitle?(title)
            }
        }
    }
}
