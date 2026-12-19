// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

// MARK: - Fixtures

private let coordinatorTestMovie = PrismTitle(
    mediaType: .movie, tmdbId: "949", imdbId: "tt0113277",
    title: "Heat", year: 1995, durationSeconds: 10_200
)

private func playerSnapshot(
    title: PrismTitle? = coordinatorTestMovie,
    position: Double = 0,
    playing: Bool = true,
    ready: Bool = true,
    rate: Double = 1
) -> PrismPlayerSnapshot {
    PrismPlayerSnapshot(
        title: title, position: position, isPlaying: playing, isReady: ready,
        isBuffering: false, rate: rate, canNudgeRate: true
    )
}

private func groupState(
    counter: UInt64, origin: PrismPeerID, title: PrismTitle = coordinatorTestMovie,
    playing: Bool = true, position: Double, anchor: Double, rate: Double = 1
) -> PrismPlaybackState {
    PrismPlaybackState(
        revision: PrismRevision(counter: counter, origin: origin),
        title: title, isPlaying: playing, position: position, anchorTime: anchor, rate: rate
    )
}

private extension PrismPlayerCommand {
    /// What a player that reported its own programmatic changes would tell
    /// Prism the viewer had done.
    var reportedIntent: PrismLocalIntent {
        switch self {
        case .play: .play
        case .pause: .pause
        case .seek(let target): .seek(to: target)
        case .setRate(let rate): .rate(rate)
        // A renewal is a fresh load; a player that echoed it would report
        // its new position.
        case .renew(let position): .seek(to: position)
        }
    }
}

/// A clock the test moves by hand.
@MainActor
private final class PrismTestClock {
    var now: Double

    init(_ now: Double = 1_000) {
        self.now = now
    }
}

/// Records everything the coordinator sends.
@MainActor
private final class PrismFakeTransport: PrismTransport {
    struct Sent: Equatable {
        var message: PrismWireMessage
        var peer: PrismPeerID?
    }

    let localPeerID: PrismPeerID
    private(set) var sent: [Sent] = []

    init(localPeerID: PrismPeerID) {
        self.localPeerID = localPeerID
    }

    func send(_ message: PrismWireMessage, to peer: PrismPeerID?) {
        sent.append(Sent(message: message, peer: peer))
    }

    func clear() {
        sent.removeAll()
    }

    /// Every state sent, to everyone or to one peer.
    var states: [PrismPlaybackState] {
        sent.compactMap { entry -> PrismPlaybackState? in
            guard case .state(let state) = entry.message.body else { return nil }
            return state
        }
    }

    /// The peers sent a clock probe, in order.
    var pingedPeers: [PrismPeerID] {
        sent.compactMap { entry -> PrismPeerID? in
            guard case .ping = entry.message.body else { return nil }
            return entry.peer
        }
    }
}

/// A player that does what it is told and remembers it.
@MainActor
private final class PrismFakeTarget: PrismPlaybackTarget {
    var snapshot: PrismPlayerSnapshot
    private(set) var applied: [PrismPlayerCommand] = []
    private(set) var snapshotReads = 0
    /// Runs inside `prismApply`, after the command has taken effect.
    var onApply: ((PrismPlayerCommand) -> Void)?

    init(_ snapshot: PrismPlayerSnapshot = .idle) {
        self.snapshot = snapshot
    }

    var prismSnapshot: PrismPlayerSnapshot {
        snapshotReads += 1
        return snapshot
    }

    func prismApply(_ command: PrismPlayerCommand) {
        applied.append(command)
        switch command {
        case .play: snapshot.isPlaying = true
        case .pause: snapshot.isPlaying = false
        case .seek(let target): snapshot.position = target
        case .setRate(let rate): snapshot.rate = rate
        case .renew(let position):
            snapshot.position = position
            snapshot.needsRenewal = false
        }
        onApply?(command)
    }
}

/// One coordinator with a recording transport, a fake player and a clock.
@MainActor
private final class PrismCoordinatorRig {
    let clock: PrismTestClock
    let transport: PrismFakeTransport
    let target: PrismFakeTarget
    let coordinator: PrismSyncCoordinator

    init(
        id: PrismPeerID = "A", mayStartGroup: Bool = true,
        snapshot: PrismPlayerSnapshot = .idle, now: Double = 1_000
    ) {
        let clock = PrismTestClock(now)
        self.clock = clock
        transport = PrismFakeTransport(localPeerID: id)
        target = PrismFakeTarget(snapshot)
        coordinator = PrismSyncCoordinator(transport: transport, mayStartGroup: mayStartGroup, clock: { clock.now })
        coordinator.target = target
    }

    /// Starts the coordinator and lets it offer its playback to the group.
    func startAndSeed() {
        coordinator.start(tickInterval: nil)
        coordinator.tick()
    }
}

// MARK: - Loopback

/// Carries messages between coordinators in memory. Nothing is delivered
/// until `pump()`, so a test decides what crosses on the wire.
@MainActor
private final class PrismLoopbackNetwork {
    struct Envelope {
        var from: PrismPeerID
        var to: PrismPeerID?
        var message: PrismWireMessage
    }

    let clock: PrismTestClock
    private(set) var peers: [PrismLoopbackPeer] = []
    /// Every message ever sent, delivered or not.
    private(set) var log: [Envelope] = []
    private var queue: [Envelope] = []

    init(clock: PrismTestClock) {
        self.clock = clock
    }

    func enqueue(_ message: PrismWireMessage, from: PrismPeerID, to: PrismPeerID?) {
        let envelope = Envelope(from: from, to: to, message: message)
        queue.append(envelope)
        log.append(envelope)
    }

    /// Adds a device to the session: it starts, and everyone hears of it.
    @discardableResult
    func join(
        _ id: PrismPeerID, mayStartGroup: Bool, snapshot: PrismPlayerSnapshot,
        echo: PrismLoopbackPeer.Echo = .duringApply
    ) -> PrismLoopbackPeer {
        let transport = PrismLoopbackTransport(localPeerID: id, network: self)
        let peer = PrismLoopbackPeer(
            id: id, transport: transport, mayStartGroup: mayStartGroup,
            snapshot: snapshot, clock: clock, echo: echo
        )
        peers.append(peer)
        peer.coordinator.start(tickInterval: nil)
        announceParticipants()
        return peer
    }

    func leave(_ id: PrismPeerID) {
        guard let index = peers.firstIndex(where: { $0.id == id }) else { return }
        peers.remove(at: index).coordinator.stop()
        announceParticipants()
    }

    private func announceParticipants() {
        let everyone = Set(peers.map(\.id))
        for peer in peers {
            peer.coordinator.participantsChanged(everyone)
        }
    }

    func tickAll() {
        for peer in peers {
            peer.coordinator.tick()
        }
    }

    /// Moves time on: the clock, and every player that is playing.
    func advance(by seconds: Double) {
        clock.now += seconds
        for peer in peers where peer.target.snapshot.isReady && peer.target.snapshot.isPlaying {
            peer.target.snapshot.position += seconds * peer.target.snapshot.rate
        }
    }

    /// Delivers messages, each through a JSON round trip as on the wire,
    /// until none are left, then lets players report what they applied.
    /// Fails if `limit` deliveries aren't enough: the peers are answering
    /// each other without end.
    @discardableResult
    func pump(limit: Int = 400, file: StaticString = #filePath, line: UInt = #line) throws -> Int {
        var delivered = 0
        while delivered <= limit {
            if queue.isEmpty {
                guard flushReports() else { return delivered }
                continue
            }
            let envelope = queue.removeFirst()
            let data = try JSONEncoder().encode(envelope.message)
            let message = try JSONDecoder().decode(PrismWireMessage.self, from: data)
            for peer in peers where peer.id != envelope.from && (envelope.to == nil || envelope.to == peer.id) {
                peer.coordinator.receive(message, from: envelope.from)
                delivered += 1
            }
        }
        XCTFail("The peers kept answering each other: \(delivered) deliveries", file: file, line: line)
        return delivered
    }

    private func flushReports() -> Bool {
        var reported = false
        for peer in peers {
            for intent in peer.takeReports() {
                reported = true
                peer.coordinator.localIntent(intent)
            }
        }
        return reported
    }

    func states(from id: PrismPeerID, broadcastOnly: Bool = false) -> [PrismPlaybackState] {
        log.compactMap { envelope -> PrismPlaybackState? in
            guard envelope.from == id, !broadcastOnly || envelope.to == nil,
                  case .state(let state) = envelope.message.body else { return nil }
            return state
        }
    }
}

@MainActor
private final class PrismLoopbackTransport: PrismTransport {
    let localPeerID: PrismPeerID
    private weak var network: PrismLoopbackNetwork?

    init(localPeerID: PrismPeerID, network: PrismLoopbackNetwork) {
        self.localPeerID = localPeerID
        self.network = network
    }

    func send(_ message: PrismWireMessage, to peer: PrismPeerID?) {
        network?.enqueue(message, from: localPeerID, to: peer)
    }
}

/// A device in the loopback session: a coordinator and its fake player.
@MainActor
private final class PrismLoopbackPeer {
    /// How the player reports the changes Prism itself applied.
    enum Echo {
        /// It doesn't, as `PrismPlaybackTarget` asks.
        case none
        /// From inside `prismApply`, like an observer on the player.
        case duringApply
        /// Just after `prismApply` returned, at the same moment in time.
        case afterApply
    }

    let id: PrismPeerID
    let target: PrismFakeTarget
    let coordinator: PrismSyncCoordinator
    private(set) var loadRequests: [PrismTitle] = []
    private var reports: [PrismLocalIntent] = []

    init(
        id: PrismPeerID, transport: PrismLoopbackTransport, mayStartGroup: Bool,
        snapshot: PrismPlayerSnapshot, clock: PrismTestClock, echo: Echo
    ) {
        self.id = id
        target = PrismFakeTarget(snapshot)
        coordinator = PrismSyncCoordinator(transport: transport, mayStartGroup: mayStartGroup, clock: { clock.now })
        coordinator.target = target
        coordinator.onLoadTitle = { [weak self] title in
            self?.load(title)
        }
        switch echo {
        case .none:
            break
        case .duringApply:
            target.onApply = { [weak self] command in
                self?.coordinator.localIntent(command.reportedIntent)
            }
        case .afterApply:
            target.onApply = { [weak self] command in
                self?.reports.append(command.reportedIntent)
            }
        }
    }

    /// The host found the group's title on this device's server: it is in
    /// the player, paused at the start, ready for commands.
    private func load(_ title: PrismTitle) {
        loadRequests.append(title)
        target.snapshot = playerSnapshot(title: title, position: 0, playing: false)
    }

    func takeReports() -> [PrismLocalIntent] {
        defer { reports.removeAll() }
        return reports
    }
}

// MARK: - Tests

/// The coordinator between a real player and a real transport: here both
/// are fakes and time is a number the test sets, with `tickInterval: nil`
/// so the test ticks too.
@MainActor
final class PrismSyncCoordinatorTests: XCTestCase {
    private var movie: PrismTitle { coordinatorTestMovie }

    private func hello(to peer: PrismPeerID? = nil) -> PrismFakeTransport.Sent {
        PrismFakeTransport.Sent(message: PrismWireMessage(.hello), peer: peer)
    }

    private func sent(_ state: PrismPlaybackState, to peer: PrismPeerID? = nil) -> PrismFakeTransport.Sent {
        PrismFakeTransport.Sent(message: PrismWireMessage(.state(state)), peer: peer)
    }

    private func ping(_ sentAt: Double, to peer: PrismPeerID) -> PrismFakeTransport.Sent {
        PrismFakeTransport.Sent(message: PrismWireMessage(.ping(sentAt: sentAt)), peer: peer)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<2_000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("The condition never became true.")
    }

    // MARK: Starting

    func testStartBroadcastsHelloOnce() {
        let rig = PrismCoordinatorRig()
        XCTAssertFalse(rig.coordinator.isRunning)

        rig.coordinator.start(tickInterval: nil)
        XCTAssertTrue(rig.coordinator.isRunning)
        XCTAssertEqual(rig.transport.sent, [hello()])

        // Starting again while running does nothing.
        rig.coordinator.start(tickInterval: nil)
        XCTAssertEqual(rig.transport.sent, [hello()])
        XCTAssertNil(rig.coordinator.groupState)
        XCTAssertEqual(rig.coordinator.peerCount, 0)
    }

    func testNothingIsSentOrAppliedBeforeStart() {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30))

        rig.coordinator.tick()
        rig.coordinator.localIntent(.pause)
        rig.coordinator.receive(
            PrismWireMessage(.state(groupState(counter: 1, origin: "B", position: 600, anchor: 1_000))), from: "B"
        )
        rig.coordinator.participantsChanged(["A", "B"])

        XCTAssertEqual(rig.transport.sent, [])
        XCTAssertEqual(rig.target.applied, [])
        XCTAssertNil(rig.coordinator.groupState)
        XCTAssertEqual(rig.coordinator.peerCount, 0)
    }

    func testTheInitiatorOffersItsPlaybackOnTheFirstTick() {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30), now: 1_234.5)

        rig.coordinator.start(tickInterval: nil)
        rig.coordinator.tick()

        let seed = groupState(counter: 1, origin: "A", position: 30, anchor: 1_234.5)
        XCTAssertEqual(rig.transport.sent, [hello(), sent(seed)])
        XCTAssertEqual(rig.coordinator.groupState, seed)
        XCTAssertEqual(rig.target.applied, [], "Seeding changes nothing on the player")
    }

    func testAJoinerWithoutAGroupStateSendsNothingOnATick() {
        let rig = PrismCoordinatorRig(id: "B", mayStartGroup: false, snapshot: playerSnapshot(position: 30))

        rig.coordinator.start(tickInterval: nil)
        rig.coordinator.tick()
        rig.clock.now += 2
        rig.coordinator.tick()

        XCTAssertEqual(rig.transport.sent, [hello()])
        XCTAssertNil(rig.coordinator.groupState)
    }

    // MARK: Local intents

    func testALocalIntentIsBroadcastToEveryone() {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30))
        rig.startAndSeed()

        rig.clock.now = 1_010
        rig.target.snapshot.position = 40
        rig.target.snapshot.isPlaying = false
        rig.coordinator.localIntent(.pause)

        let paused = groupState(counter: 2, origin: "A", playing: false, position: 40, anchor: 1_010)
        XCTAssertEqual(rig.transport.sent.last, sent(paused))
        XCTAssertEqual(rig.coordinator.groupState, paused)
        XCTAssertEqual(rig.target.applied, [], "The viewer's own action isn't applied back to the player")
    }

    func testALocalIntentThatChangesNothingIsNotBroadcast() {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30))
        rig.startAndSeed()
        rig.transport.clear()

        rig.clock.now = 1_010
        rig.target.snapshot.position = 40
        rig.coordinator.localIntent(.play)
        rig.coordinator.localIntent(.seek(to: 40.2))
        rig.coordinator.localIntent(.rate(1))

        XCTAssertEqual(rig.transport.sent, [])
    }

    // MARK: A held player

    /// A coordinator that joined a group playing `coordinatorTestMovie`
    /// from 600 s at 1 000 s, with its player in step.
    private func rigInAPlayingGroup(playing: Bool = true) -> PrismCoordinatorRig {
        let rig = PrismCoordinatorRig(
            id: "B", mayStartGroup: false, snapshot: playerSnapshot(position: 600, playing: playing)
        )
        rig.coordinator.start(tickInterval: nil)
        rig.coordinator.receive(
            PrismWireMessage(.state(groupState(counter: 1, origin: "A", playing: playing, position: 600, anchor: 1_000))),
            from: "A"
        )
        rig.transport.clear()
        return rig
    }

    private func postHoldBegan() {
        NotificationCenter.default.post(name: VividPlaybackHold.holdBeganNotification, object: nil)
    }

    func testAPlayReportedByAPlayerThatIsStillHeldIsNotSent() {
        // The group is paused, and so is this player, held for a call. A
        // Play that was refused (the resume after a scrub, a server's
        // command) is still reported by its caller.
        let rig = rigInAPlayingGroup(playing: false)
        rig.target.snapshot.isLocallyHeld = true
        let before = rig.coordinator.groupState

        rig.clock.now = 1_010
        rig.coordinator.localIntent(.play)

        XCTAssertEqual(rig.transport.sent, [], "A Play that didn't happen isn't the group's")
        XCTAssertEqual(rig.coordinator.groupState, before)
        XCTAssertEqual(rig.target.applied, [])

        // The viewer's own Play ends the hold before it is reported.
        rig.target.snapshot.isLocallyHeld = false
        rig.target.snapshot.isPlaying = true
        rig.coordinator.localIntent(.play)
        XCTAssertEqual(rig.transport.states.map(\.isPlaying), [true])
    }

    func testAPauseSeekAndSpeedFromAHeldPlayerAreStillSent() {
        let rig = rigInAPlayingGroup()
        rig.target.snapshot.isLocallyHeld = true
        rig.target.snapshot.isPlaying = false

        rig.clock.now = 1_010
        rig.coordinator.localIntent(.pause)
        rig.coordinator.localIntent(.seek(to: 900))
        rig.coordinator.localIntent(.rate(1.5))

        XCTAssertEqual(rig.transport.states.map(\.isPlaying), [false, false, false])
        XCTAssertEqual(rig.transport.states.last?.position, 900)
        XCTAssertEqual(rig.transport.states.last?.rate, 1.5)
    }

    func testAGroupPlayIsNotAppliedToAHeldPlayer() {
        let rig = rigInAPlayingGroup(playing: false)
        rig.target.snapshot.isLocallyHeld = true

        // The group plays, from elsewhere, while this device is on a call.
        rig.clock.now = 1_010
        rig.coordinator.receive(
            PrismWireMessage(.state(groupState(counter: 2, origin: "A", position: 900, anchor: 1_010))), from: "A"
        )
        rig.coordinator.tick()
        // The player's first picture after a reload asks for the state again.
        rig.coordinator.requestReapply()
        rig.clock.now = 1_011
        rig.coordinator.tick()

        XCTAssertEqual(rig.target.applied, [], "No play and no position")
        XCTAssertFalse(rig.target.snapshot.isPlaying)
        XCTAssertEqual(rig.transport.states, [], "And nothing is sent about it")
    }

    func testAPlayQueuedBehindOtherCommandsIsDroppedOnceThePlayerIsHeld() {
        // The engine decides on a snapshot read before its commands are
        // carried out. A hold that begins while they are (during the seek
        // here) still stops the Play that follows.
        let rig = rigInAPlayingGroup(playing: false)
        rig.target.onApply = { [weak target = rig.target] command in
            if case .seek = command { target?.snapshot.isLocallyHeld = true }
        }

        rig.clock.now = 1_010
        rig.coordinator.receive(
            PrismWireMessage(.state(groupState(counter: 2, origin: "A", position: 900, anchor: 1_010))), from: "A"
        )

        XCTAssertEqual(rig.target.applied, [.seek(to: 900)], "The Play behind the seek is never applied")
        XCTAssertFalse(rig.target.snapshot.isPlaying)

        // A pause is still carried out on a held player.
        rig.target.snapshot.isPlaying = true
        rig.clock.now = 1_020
        rig.coordinator.receive(
            PrismWireMessage(.state(groupState(counter: 3, origin: "A", playing: false, position: 900, anchor: 1_020))),
            from: "A"
        )
        XCTAssertEqual(rig.target.applied.last, .pause)
    }

    func testAGroupPlayIsAppliedAsBeforeWhenNothingIsHeld() {
        let rig = rigInAPlayingGroup(playing: false)
        rig.clock.now = 1_010
        rig.coordinator.receive(
            PrismWireMessage(.state(groupState(counter: 2, origin: "A", position: 900, anchor: 1_010))), from: "A"
        )
        XCTAssertEqual(rig.target.applied, [.seek(to: 900), .play])
    }

    func testAHoldIsSeenTheMomentItBeginsAndNothingIsSent() {
        let rig = rigInAPlayingGroup()
        // Enough time for a tick to probe the peer's clock again.
        rig.clock.now = 1_030
        rig.target.snapshot.position = 630
        let readsBefore = rig.target.snapshotReads

        // The hold begins; the model still reads playing at that moment.
        rig.target.snapshot.isLocallyHeld = true
        postHoldBegan()

        XCTAssertEqual(rig.target.snapshotReads, readsBefore + 1, "The player is read at once, with no tick")
        XCTAssertEqual(rig.transport.sent, [], "Nothing is sent because of it, not even a clock probe")
        XCTAssertEqual(rig.target.applied, [])

        // The call is declined and the viewer presses Play, all within the
        // same second and before any tick: the player joins the group where
        // it is now, which only a player known to be behind does.
        rig.target.snapshot.isLocallyHeld = false
        rig.coordinator.localIntent(.play)
        XCTAssertEqual(rig.target.applied, [.seek(to: 630)])
        XCTAssertEqual(rig.transport.states, [], "The group played all along")
    }

    func testWithoutTheSampleAShortHoldWouldGoUnnoticed() {
        // The same moments with no hold announced: the Play is no change,
        // as it always was for a player that isn't behind.
        let rig = rigInAPlayingGroup()
        rig.clock.now = 1_030
        rig.target.snapshot.position = 630
        rig.coordinator.localIntent(.play)
        XCTAssertEqual(rig.target.applied, [])
        XCTAssertEqual(rig.transport.states, [])
    }

    func testAHoldBeforeTheGroupHasAStateOffersNothing() {
        // The device that started the session offers its playback on a
        // tick. A hold that begins first doesn't make that offer early.
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30))
        rig.coordinator.start(tickInterval: nil)
        rig.transport.clear()

        rig.target.snapshot.isLocallyHeld = true
        postHoldBegan()

        XCTAssertEqual(rig.transport.sent, [])
        XCTAssertNil(rig.coordinator.groupState)
    }

    func testHoldsAreIgnoredBeforeStartAndAfterStop() {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30))
        rig.target.snapshot.isLocallyHeld = true
        postHoldBegan()
        XCTAssertEqual(rig.target.snapshotReads, 0, "Not running yet")

        rig.startAndSeed()
        let readsWhileRunning = rig.target.snapshotReads
        postHoldBegan()
        XCTAssertEqual(rig.target.snapshotReads, readsWhileRunning + 1)

        let target = rig.target
        rig.coordinator.stop()
        postHoldBegan()
        XCTAssertEqual(target.snapshotReads, readsWhileRunning + 1, "The player is left alone after stop")
    }

    // MARK: Receiving

    func testAReceivedStateIsAppliedToTheTarget() {
        let rig = PrismCoordinatorRig(
            id: "B", mayStartGroup: false, snapshot: playerSnapshot(position: 0, playing: false)
        )
        rig.coordinator.start(tickInterval: nil)

        // Sent at 1000; it is 1004 now, at one and a half times speed.
        rig.clock.now = 1_004
        let state = groupState(counter: 1, origin: "A", position: 600, anchor: 1_000, rate: 1.5)
        rig.coordinator.receive(PrismWireMessage(.state(state)), from: "A")

        XCTAssertEqual(rig.target.applied, [.setRate(1.5), .seek(to: 606), .play])
        XCTAssertEqual(rig.target.snapshot.position, 606)
        XCTAssertTrue(rig.target.snapshot.isPlaying)
        XCTAssertEqual(rig.coordinator.groupState, state)
        // A sender not seen before is asked for the state and probed;
        // nothing more is broadcast.
        XCTAssertEqual(rig.transport.sent, [hello(), hello(to: "A"), ping(1_004, to: "A")])
        XCTAssertEqual(rig.coordinator.peerCount, 1)
    }

    func testAnOlderStateIsNotApplied() {
        let rig = PrismCoordinatorRig(
            id: "B", mayStartGroup: false, snapshot: playerSnapshot(position: 0, playing: false)
        )
        rig.coordinator.start(tickInterval: nil)
        let current = groupState(counter: 5, origin: "A", position: 600, anchor: 1_000)
        rig.coordinator.receive(PrismWireMessage(.state(current)), from: "A")
        let appliedSoFar = rig.target.applied

        let older = groupState(counter: 4, origin: "A", playing: false, position: 10, anchor: 1_000)
        rig.coordinator.receive(PrismWireMessage(.state(older)), from: "A")
        rig.coordinator.receive(PrismWireMessage(.state(current)), from: "A")

        XCTAssertEqual(rig.target.applied, appliedSoFar)
        XCTAssertEqual(rig.coordinator.groupState, current)
    }

    func testAPingIsAnsweredToItsSender() {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30))
        rig.startAndSeed()
        rig.coordinator.participantsChanged(["A", "B"])
        rig.transport.clear()

        rig.clock.now = 1_050
        rig.coordinator.receive(PrismWireMessage(.ping(sentAt: 42)), from: "B")

        XCTAssertEqual(rig.transport.sent, [
            PrismFakeTransport.Sent(
                message: PrismWireMessage(.pong(pingSentAt: 42, receivedAt: 1_050, repliedAt: 1_050)), peer: "B"
            ),
        ])
    }

    func testHelloIsAnsweredWithTheStateToItsSender() throws {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30))
        rig.startAndSeed()
        let state = try XCTUnwrap(rig.coordinator.groupState)
        rig.coordinator.participantsChanged(["A", "B"])
        rig.transport.clear()

        rig.coordinator.receive(PrismWireMessage(.hello), from: "B")

        XCTAssertEqual(rig.transport.sent, [sent(state, to: "B")])
    }

    // MARK: Loading the group's title

    func testTheHostIsAskedOnceToLoadATitleThePlayerDoesNotShow() {
        let rig = PrismCoordinatorRig(id: "B", mayStartGroup: false, snapshot: .idle)
        var loaded: [PrismTitle] = []
        rig.coordinator.onLoadTitle = { loaded.append($0) }
        rig.coordinator.start(tickInterval: nil)

        rig.coordinator.receive(
            PrismWireMessage(.state(groupState(counter: 1, origin: "A", position: 600, anchor: 1_000))), from: "A"
        )
        XCTAssertEqual(loaded, [movie])
        XCTAssertEqual(rig.target.applied, [])

        // A newer state for the same title, and ticks, while it loads.
        rig.clock.now = 1_001
        rig.coordinator.receive(
            PrismWireMessage(.state(groupState(counter: 2, origin: "A", position: 700, anchor: 1_001))), from: "A"
        )
        rig.coordinator.tick()
        rig.clock.now = 1_002
        rig.coordinator.tick()
        XCTAssertEqual(loaded, [movie])
        XCTAssertEqual(rig.target.applied, [])

        // The title is in the player: the tick takes it to the live position.
        rig.target.snapshot = playerSnapshot(position: 0, playing: false)
        rig.clock.now = 1_003
        rig.coordinator.tick()
        XCTAssertEqual(rig.target.applied, [.seek(to: 702), .play])
        XCTAssertEqual(loaded, [movie])
    }

    func testWithoutAPlayerTheHostIsStillAskedToLoadTheTitle() {
        let rig = PrismCoordinatorRig(id: "B", mayStartGroup: false)
        rig.coordinator.target = nil
        var loaded: [PrismTitle] = []
        rig.coordinator.onLoadTitle = { loaded.append($0) }
        rig.coordinator.start(tickInterval: nil)

        rig.coordinator.receive(
            PrismWireMessage(.state(groupState(counter: 1, origin: "A", position: 600, anchor: 1_000))), from: "A"
        )

        XCTAssertEqual(loaded, [movie])
        XCTAssertEqual(rig.target.applied, [])
    }

    func testTitleLoadDeferredAsksTheHostAgainOnTheNextTick() {
        let rig = PrismCoordinatorRig(id: "B", mayStartGroup: false, snapshot: .idle)
        var loaded: [PrismTitle] = []
        rig.coordinator.onLoadTitle = { loaded.append($0) }
        rig.coordinator.start(tickInterval: nil)
        rig.coordinator.receive(
            PrismWireMessage(.state(groupState(counter: 1, origin: "A", position: 600, anchor: 1_000))), from: "A"
        )
        rig.coordinator.tick()
        XCTAssertEqual(loaded, [movie])

        // The host couldn't load it yet.
        rig.coordinator.titleLoadDeferred()
        XCTAssertEqual(loaded, [movie], "Asked again on the next tick, not at once")

        rig.coordinator.tick()
        XCTAssertEqual(loaded, [movie, movie])
        rig.coordinator.tick()
        XCTAssertEqual(loaded, [movie, movie])
    }

    func testRequestReapplyBringsAReloadedPlayerBackToTheGroup() {
        let rig = PrismCoordinatorRig(
            id: "B", mayStartGroup: false, snapshot: playerSnapshot(position: 0, playing: false)
        )
        rig.coordinator.start(tickInterval: nil)
        rig.coordinator.receive(
            PrismWireMessage(.state(groupState(counter: 1, origin: "A", position: 600, anchor: 1_000))), from: "A"
        )
        XCTAssertEqual(rig.target.applied, [.seek(to: 600), .play])

        // The viewer switches version: the player reloads from the start.
        rig.clock.now = 1_010
        rig.target.snapshot = playerSnapshot(position: 0, playing: false, ready: false)
        rig.coordinator.requestReapply()
        XCTAssertEqual(rig.target.applied, [.seek(to: 600), .play], "Nothing can be applied while it reloads")

        rig.clock.now = 1_012
        rig.target.snapshot = playerSnapshot(position: 0, playing: false)
        rig.coordinator.tick()
        XCTAssertEqual(rig.target.applied, [.seek(to: 600), .play, .seek(to: 612), .play])
        XCTAssertEqual(rig.transport.states, [], "Reapplying is not the viewer's action")
    }

    func testRequestReapplyAppliesAtOnceWhenThePlayerIsReady() {
        let rig = PrismCoordinatorRig(
            id: "B", mayStartGroup: false, snapshot: playerSnapshot(position: 0, playing: false)
        )
        rig.coordinator.start(tickInterval: nil)
        rig.coordinator.receive(
            PrismWireMessage(.state(groupState(counter: 1, origin: "A", position: 600, anchor: 1_000))), from: "A"
        )

        rig.clock.now = 1_010
        rig.target.snapshot = playerSnapshot(position: 3, playing: false)
        rig.coordinator.requestReapply()

        XCTAssertEqual(rig.target.applied, [.seek(to: 600), .play, .seek(to: 610), .play])
    }

    func testRequestReapplyWithoutAGroupStateDoesNothing() {
        let rig = PrismCoordinatorRig(
            id: "B", mayStartGroup: false, snapshot: playerSnapshot(position: 40, playing: false)
        )
        rig.coordinator.start(tickInterval: nil)

        rig.coordinator.requestReapply()

        XCTAssertEqual(rig.target.applied, [])
        XCTAssertEqual(rig.transport.sent, [hello()])
    }

    func testTheTitleTheHostIsAskedForIsSanitised() {
        let rig = PrismCoordinatorRig(id: "B", mayStartGroup: false)
        var loaded: [PrismTitle] = []
        rig.coordinator.onLoadTitle = { loaded.append($0) }
        rig.coordinator.start(tickInterval: nil)
        let hostile = PrismTitle(
            mediaType: .movie, tmdbId: "../949", imdbId: "TT0113277",
            title: "Heat\u{0} ://evil.example/x?token=1", year: 1995
        )

        rig.coordinator.receive(
            PrismWireMessage(.state(groupState(counter: 1, origin: "A", title: hostile, position: 0, anchor: 1_000))),
            from: "A"
        )

        XCTAssertEqual(loaded, [PrismTitle(mediaType: .movie, imdbId: "tt0113277", title: "Heat", year: 1995)])
    }

    // MARK: onStateChange

    func testOnStateChangeIsCalledWhenTheGroupIsSeeded() {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30))
        var changes: [PrismPlaybackState] = []
        rig.coordinator.onStateChange = { state in
            if let state { changes.append(state) }
        }

        rig.coordinator.start(tickInterval: nil)
        XCTAssertEqual(changes, [], "Starting alone changes no state")

        rig.coordinator.tick()
        XCTAssertEqual(changes, [groupState(counter: 1, origin: "A", position: 30, anchor: 1_000)])
        XCTAssertEqual(changes.last, rig.coordinator.groupState)
    }

    func testOnStateChangeIsCalledForALocalIntent() {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30))
        rig.startAndSeed()
        var changes: [PrismPlaybackState] = []
        rig.coordinator.onStateChange = { state in
            if let state { changes.append(state) }
        }

        rig.clock.now = 1_010
        rig.target.snapshot.position = 40
        rig.target.snapshot.isPlaying = false
        rig.coordinator.localIntent(.pause)

        XCTAssertEqual(changes, [groupState(counter: 2, origin: "A", playing: false, position: 40, anchor: 1_010)])
    }

    func testOnStateChangeIsCalledForAReceivedState() {
        let rig = PrismCoordinatorRig(
            id: "B", mayStartGroup: false, snapshot: playerSnapshot(position: 0, playing: false)
        )
        var changes: [PrismPlaybackState] = []
        rig.coordinator.onStateChange = { state in
            if let state { changes.append(state) }
        }
        rig.coordinator.start(tickInterval: nil)

        let first = groupState(counter: 1, origin: "A", position: 600, anchor: 1_000)
        rig.coordinator.receive(PrismWireMessage(.state(first)), from: "A")
        XCTAssertEqual(changes, [first])

        let second = groupState(counter: 2, origin: "A", playing: false, position: 650, anchor: 1_000)
        rig.coordinator.receive(PrismWireMessage(.state(second)), from: "A")
        XCTAssertEqual(changes, [first, second])
    }

    func testOnStateChangeIsCalledWhenAPongCorrectsTheAnchor() {
        let rig = PrismCoordinatorRig(
            id: "B", mayStartGroup: false, snapshot: playerSnapshot(position: 600, playing: true)
        )
        rig.coordinator.start(tickInterval: nil)
        rig.coordinator.receive(
            PrismWireMessage(.state(groupState(counter: 1, origin: "A", position: 600, anchor: 1_000))), from: "A"
        )
        var changes: [PrismPlaybackState] = []
        rig.coordinator.onStateChange = { state in
            if let state { changes.append(state) }
        }

        // "A"'s clock turns out to run 10 s ahead.
        rig.clock.now = 1_000.75
        rig.coordinator.receive(
            PrismWireMessage(.pong(pingSentAt: 1_000, receivedAt: 1_010.25, repliedAt: 1_010.5)), from: "A"
        )

        XCTAssertEqual(changes, [groupState(counter: 1, origin: "A", position: 600, anchor: 990)])
    }

    func testOnStateChangeIsNotCalledWhenNothingChanged() {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30))
        rig.startAndSeed()
        rig.coordinator.participantsChanged(["A", "B"])
        var calls = 0
        rig.coordinator.onStateChange = { _ in calls += 1 }

        // A tick with nothing to do, a no-op intent, clock probes, a hello,
        // an older state, a new participant.
        rig.clock.now = 1_010
        rig.target.snapshot.position = 40
        rig.coordinator.tick()
        rig.coordinator.localIntent(.play)
        rig.coordinator.receive(PrismWireMessage(.ping(sentAt: 1_009)), from: "B")
        rig.coordinator.receive(PrismWireMessage(.pong(pingSentAt: 1_009, receivedAt: 1_009.5, repliedAt: 1_009.5)), from: "B")
        rig.coordinator.receive(PrismWireMessage(.hello), from: "B")
        rig.coordinator.receive(
            PrismWireMessage(.state(groupState(counter: 0, origin: "B", position: 1, anchor: 1))), from: "B"
        )
        rig.coordinator.participantsChanged(["A", "B", "C"])

        XCTAssertEqual(calls, 0)
    }

    // MARK: Echo suppression

    func testIntentsReportedWhileAGroupCommandIsAppliedAreNotBroadcast() {
        let rig = PrismCoordinatorRig(
            id: "B", mayStartGroup: false, snapshot: playerSnapshot(position: 0, playing: false)
        )
        let coordinator = rig.coordinator
        var applyingFlags: [Bool] = []
        rig.target.onApply = { command in
            applyingFlags.append(coordinator.isApplyingGroupCommand)
            // What a player that reports every change would send back...
            coordinator.localIntent(command.reportedIntent)
            // ...and reports that would change the group if they got through.
            coordinator.localIntent(.pause)
            coordinator.localIntent(.seek(to: 5))
            coordinator.localIntent(.rate(3))
            coordinator.localIntent(.titleChanged(
                PrismTitle(mediaType: .movie, tmdbId: "27205", title: "Inception"), position: 0, permitsPlay: true
            ))
        }
        coordinator.start(tickInterval: nil)

        let state = groupState(counter: 1, origin: "A", position: 600, anchor: 1_000, rate: 1.5)
        coordinator.receive(PrismWireMessage(.state(state)), from: "A")

        XCTAssertEqual(rig.target.applied, [.setRate(1.5), .seek(to: 600), .play])
        XCTAssertEqual(applyingFlags, [true, true, true])
        XCTAssertFalse(coordinator.isApplyingGroupCommand)
        // The hellos and the probe for the new peer; no state of our own.
        XCTAssertEqual(rig.transport.sent, [hello(), hello(to: "A"), ping(1_000, to: "A")])
        XCTAssertEqual(rig.transport.states, [])
        XCTAssertEqual(coordinator.groupState, state)
    }

    func testIntentsReportedDuringADriftCorrectionAreNotBroadcast() {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 0))
        rig.startAndSeed()
        let coordinator = rig.coordinator
        rig.target.onApply = { command in
            coordinator.localIntent(command.reportedIntent)
            coordinator.localIntent(.seek(to: 5_000))
            coordinator.localIntent(.pause)
        }

        // 100 s on the group is at 100 and the player has run off to 150.
        rig.clock.now = 1_100
        rig.target.snapshot.position = 150
        coordinator.tick()

        XCTAssertEqual(rig.target.applied, [.seek(to: 100)])
        XCTAssertEqual(rig.transport.states.count, 1, "Only the seed was ever sent")
        XCTAssertEqual(coordinator.groupState?.revision, PrismRevision(counter: 1, origin: "A"))
    }

    func testTheViewerCanActAgainOnceTheGroupCommandHasBeenApplied() {
        let rig = PrismCoordinatorRig(
            id: "B", mayStartGroup: false, snapshot: playerSnapshot(position: 0, playing: false)
        )
        rig.coordinator.start(tickInterval: nil)
        rig.coordinator.receive(
            PrismWireMessage(.state(groupState(counter: 1, origin: "A", position: 600, anchor: 1_000))), from: "A"
        )
        XCTAssertEqual(rig.transport.states, [])

        // Now the viewer really pauses.
        rig.clock.now = 1_010
        rig.target.snapshot.position = 610
        rig.target.snapshot.isPlaying = false
        rig.coordinator.localIntent(.pause)

        let paused = groupState(counter: 2, origin: "B", playing: false, position: 610, anchor: 1_010)
        XCTAssertEqual(rig.transport.sent.last, sent(paused))
    }

    // MARK: Participants

    func testParticipantsExcludeThisDeviceAndNewOnesGetTheStateAndAProbe() throws {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30))
        rig.startAndSeed()
        let state = try XCTUnwrap(rig.coordinator.groupState)
        rig.transport.clear()

        rig.clock.now = 1_005
        rig.coordinator.participantsChanged(["C", "A", "B"])

        XCTAssertEqual(rig.coordinator.peerCount, 2)
        XCTAssertEqual(rig.transport.sent, [
            sent(state, to: "B"), ping(1_005, to: "B"),
            sent(state, to: "C"), ping(1_005, to: "C"),
        ])
        XCTAssertFalse(rig.transport.sent.contains { $0.peer == "A" }, "Nothing is sent to ourselves")

        // The same participants again: nothing more.
        rig.transport.clear()
        rig.coordinator.participantsChanged(["A", "B", "C"])
        XCTAssertEqual(rig.transport.sent, [])
        XCTAssertEqual(rig.coordinator.peerCount, 2)
    }

    func testAParticipantListWithoutThisDeviceCountsTheSame() {
        let rig = PrismCoordinatorRig(snapshot: .idle)
        rig.coordinator.start(tickInterval: nil)
        rig.transport.clear()

        rig.coordinator.participantsChanged(["B"])

        XCTAssertEqual(rig.coordinator.peerCount, 1)
        // No state yet, so the new peer only gets a probe.
        XCTAssertEqual(rig.transport.sent, [ping(1_000, to: "B")])
    }

    func testAParticipantWhoLeavesAndComesBackGetsTheStateAgain() throws {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30))
        rig.startAndSeed()
        let state = try XCTUnwrap(rig.coordinator.groupState)
        rig.coordinator.participantsChanged(["A", "B", "C"])
        XCTAssertEqual(rig.coordinator.peerCount, 2)
        rig.transport.clear()

        // "B" leaves. Leaving is SharePlay's to announce: nothing is sent.
        rig.coordinator.participantsChanged(["A", "C"])
        XCTAssertEqual(rig.coordinator.peerCount, 1)
        XCTAssertEqual(rig.transport.sent, [])
        XCTAssertEqual(rig.coordinator.groupState, state, "The state stays when a peer leaves")

        // It is no longer probed.
        rig.clock.now = 1_002
        rig.target.snapshot.position = 32
        rig.coordinator.tick()
        XCTAssertEqual(rig.transport.pingedPeers, ["C"])
        rig.transport.clear()

        // "B" comes back and is treated as new.
        rig.clock.now = 1_010
        rig.coordinator.participantsChanged(["A", "B", "C"])
        XCTAssertEqual(rig.coordinator.peerCount, 2)
        XCTAssertEqual(rig.transport.sent, [sent(state, to: "B"), ping(1_010, to: "B")])
    }

    func testAPeerKnownOnlyFromAMessageIsDroppedByTheNextParticipantList() {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30))
        rig.startAndSeed()
        rig.coordinator.participantsChanged(["A", "B"])
        rig.coordinator.participantsChanged(["A"])
        XCTAssertEqual(rig.coordinator.peerCount, 0)

        // A message "B" sent just before leaving arrives late.
        rig.coordinator.receive(PrismWireMessage(.ping(sentAt: 999)), from: "B")
        rig.coordinator.participantsChanged(["A"])

        XCTAssertEqual(rig.coordinator.peerCount, 0)
    }

    func testEveryoneLeaving() {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30))
        rig.startAndSeed()
        rig.coordinator.participantsChanged(["A", "B", "C"])
        rig.transport.clear()

        rig.coordinator.participantsChanged(["A"])
        XCTAssertEqual(rig.coordinator.peerCount, 0)

        rig.coordinator.participantsChanged([])
        XCTAssertEqual(rig.coordinator.peerCount, 0)

        rig.clock.now = 1_020
        rig.target.snapshot.position = 50
        rig.coordinator.tick()
        XCTAssertEqual(rig.transport.sent, [], "Nobody is left to probe")
        XCTAssertNotNil(rig.coordinator.groupState)
    }

    // MARK: Stopping

    func testStopTearsEverythingDown() {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30))
        var loads = 0
        var changes = 0
        rig.coordinator.onLoadTitle = { _ in loads += 1 }
        rig.coordinator.onStateChange = { _ in changes += 1 }
        rig.startAndSeed()
        rig.coordinator.participantsChanged(["A", "B"])
        let changesBeforeStop = changes

        rig.coordinator.stop()

        XCTAssertFalse(rig.coordinator.isRunning)
        XCTAssertNil(rig.coordinator.target)
        XCTAssertTrue(rig.coordinator.onLoadTitle == nil)
        XCTAssertTrue(rig.coordinator.onStateChange == nil)

        // Whatever arrives afterwards goes nowhere.
        rig.transport.clear()
        let readsBefore = rig.target.snapshotReads
        rig.clock.now = 1_100
        rig.target.snapshot.position = 500
        rig.target.snapshot.isPlaying = false
        rig.coordinator.localIntent(.pause)
        rig.coordinator.localIntent(.seek(to: 5))
        rig.coordinator.tick()
        rig.coordinator.receive(
            PrismWireMessage(.state(groupState(
                counter: 9, origin: "B", title: PrismTitle(mediaType: .movie, tmdbId: "27205", title: "Inception"),
                playing: false, position: 5, anchor: 1_100
            ))),
            from: "B"
        )
        rig.coordinator.receive(PrismWireMessage(.ping(sentAt: 1_100)), from: "B")
        rig.coordinator.receive(PrismWireMessage(.hello), from: "B")
        rig.coordinator.participantsChanged(["A", "B", "C", "D"])

        XCTAssertEqual(rig.transport.sent, [], "Nothing is sent after stop, not even a goodbye")
        XCTAssertEqual(rig.target.applied, [])
        XCTAssertEqual(rig.target.snapshotReads, readsBefore, "The player is left alone after stop")
        XCTAssertEqual(loads, 0)
        XCTAssertEqual(changes, changesBeforeStop)
        XCTAssertEqual(rig.coordinator.groupState?.revision, PrismRevision(counter: 1, origin: "A"))
    }

    func testStopItselfSendsNothing() {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30))
        rig.startAndSeed()
        rig.coordinator.participantsChanged(["A", "B"])
        rig.transport.clear()

        rig.coordinator.stop()

        XCTAssertEqual(rig.transport.sent, [])
        XCTAssertEqual(rig.target.applied, [])
    }

    func testThePlayerIsReleasedOnStop() {
        let transport = PrismFakeTransport(localPeerID: "A")
        let coordinator = PrismSyncCoordinator(transport: transport, mayStartGroup: true, clock: { 1_000 })
        var target: PrismFakeTarget? = PrismFakeTarget(playerSnapshot(position: 30))
        weak var weakTarget: PrismFakeTarget?
        weakTarget = target
        coordinator.target = target
        coordinator.start(tickInterval: nil)
        coordinator.tick()
        XCTAssertNotNil(coordinator.target)

        coordinator.stop()
        target = nil

        XCTAssertNil(coordinator.target)
        XCTAssertNil(weakTarget, "The coordinator must not keep the player alive")
    }

    func testTheCoordinatorNeverKeepsThePlayerAlive() {
        let transport = PrismFakeTransport(localPeerID: "A")
        let coordinator = PrismSyncCoordinator(transport: transport, mayStartGroup: true, clock: { 1_000 })
        var target: PrismFakeTarget? = PrismFakeTarget(playerSnapshot(position: 30))
        coordinator.target = target
        coordinator.start(tickInterval: nil)
        coordinator.tick()

        // The player goes away mid-session, as when its screen closes.
        target = nil

        XCTAssertNil(coordinator.target)
        // The session carries on without it. With no player showing the
        // group's title, nothing done here is the group's.
        let before = coordinator.groupState
        coordinator.tick()
        coordinator.localIntent(.pause)
        XCTAssertTrue(coordinator.isRunning)
        XCTAssertEqual(coordinator.groupState, before)
    }

    func testTheTickTaskDrivesTheEngineUntilStop() async {
        let rig = PrismCoordinatorRig(snapshot: playerSnapshot(position: 30))

        rig.coordinator.start(tickInterval: .milliseconds(2))
        await waitUntil { !rig.transport.states.isEmpty }
        XCTAssertEqual(rig.transport.states.first?.revision, PrismRevision(counter: 1, origin: "A"))

        rig.coordinator.stop()
        let sentAtStop = rig.transport.sent.count
        let readsAtStop = rig.target.snapshotReads
        try? await Task.sleep(for: .milliseconds(80))

        XCTAssertEqual(rig.transport.sent.count, sentAtStop)
        XCTAssertEqual(rig.target.snapshotReads, readsAtStop, "No tick ran after stop")
        XCTAssertEqual(rig.transport.states.count, 1)
    }

    // MARK: Two coordinators

    /// "A" starts a session and "B" joins it two seconds in; then "A"
    /// pauses, seeks, plays and changes speed, and "B" seeks. Returns the
    /// network at the end, with both players playing.
    private func runFollowScenario(
        echo: PrismLoopbackPeer.Echo
    ) throws -> (network: PrismLoopbackNetwork, a: PrismLoopbackPeer, b: PrismLoopbackPeer) {
        let network = PrismLoopbackNetwork(clock: PrismTestClock(1_000))
        let a = network.join("A", mayStartGroup: true, snapshot: playerSnapshot(position: 100), echo: echo)
        try network.pump()
        network.tickAll()
        try network.pump()
        XCTAssertEqual(a.coordinator.groupState?.revision, PrismRevision(counter: 1, origin: "A"))

        // "B" joins with nothing loaded and is told what the group watches.
        network.advance(by: 2)
        let b = network.join("B", mayStartGroup: false, snapshot: .idle, echo: echo)
        try network.pump()
        XCTAssertEqual(b.loadRequests, [movie])
        XCTAssertEqual(b.target.applied, [])
        XCTAssertEqual(a.coordinator.peerCount, 1)
        XCTAssertEqual(b.coordinator.peerCount, 1)

        // Loaded: the next tick takes "B" to the live position.
        network.tickAll()
        try network.pump()
        XCTAssertEqual(b.target.applied, [.seek(to: 102), .play])
        XCTAssertEqual(b.target.snapshot.position, a.target.snapshot.position, accuracy: 0.001)
        XCTAssertTrue(b.target.snapshot.isPlaying)

        // "A" pauses five seconds later.
        network.advance(by: 5)
        a.target.snapshot.isPlaying = false
        a.coordinator.localIntent(.pause)
        try network.pump()
        XCTAssertFalse(b.target.snapshot.isPlaying)
        XCTAssertEqual(b.target.snapshot.position, 107, accuracy: 0.001)

        // "A" seeks while paused.
        a.target.snapshot.position = 500
        a.coordinator.localIntent(.seek(to: 500))
        try network.pump()
        XCTAssertEqual(b.target.snapshot.position, 500, accuracy: 0.001)
        XCTAssertFalse(b.target.snapshot.isPlaying)

        // "A" plays.
        a.target.snapshot.isPlaying = true
        a.coordinator.localIntent(.play)
        try network.pump()
        XCTAssertTrue(b.target.snapshot.isPlaying)

        // "A" speeds up.
        a.target.snapshot.rate = 1.5
        a.coordinator.localIntent(.rate(1.5))
        try network.pump()
        XCTAssertEqual(b.target.snapshot.rate, 1.5)

        // Four seconds later "B" seeks, and "A" follows.
        network.advance(by: 4)
        XCTAssertEqual(b.target.snapshot.position, 506, accuracy: 0.001)
        b.target.snapshot.position = 50
        b.coordinator.localIntent(.seek(to: 50))
        try network.pump()
        XCTAssertEqual(a.target.snapshot.position, 50, accuracy: 0.001)
        XCTAssertTrue(a.target.snapshot.isPlaying)

        XCTAssertEqual(b.target.applied, [.seek(to: 102), .play, .pause, .seek(to: 500), .play, .setRate(1.5)])
        XCTAssertEqual(a.target.applied, [.seek(to: 50)])
        XCTAssertEqual(a.coordinator.groupState, b.coordinator.groupState)
        XCTAssertEqual(a.coordinator.groupState?.revision, PrismRevision(counter: 6, origin: "B"))
        XCTAssertEqual(b.loadRequests, [movie])

        // One state per action, and never one in answer to another: "A"
        // seeded and acted four times, "B" acted once.
        XCTAssertEqual(network.states(from: "A", broadcastOnly: true).map(\.revision.counter), [1, 2, 3, 4, 5])
        XCTAssertEqual(network.states(from: "B").map(\.revision.counter), [6])
        return (network, a, b)
    }

    /// Two minutes of ticking with nobody touching anything: only clock
    /// probes may cross, and neither player may be touched.
    private func assertQuietSteadyState(
        _ network: PrismLoopbackNetwork, _ a: PrismLoopbackPeer, _ b: PrismLoopbackPeer,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let messagesBefore = network.log.count
        let appliedA = a.target.applied
        let appliedB = b.target.applied
        let startPosition = a.target.snapshot.position

        for _ in 0..<120 {
            network.advance(by: 1)
            network.tickAll()
            try network.pump(file: file, line: line)
        }

        let since = network.log[messagesBefore...]
        for envelope in since {
            switch envelope.message.body {
            case .ping, .pong:
                break
            case .hello, .state:
                XCTFail("Unexpected \(envelope.message.body) from \(envelope.from)", file: file, line: line)
            }
        }
        // Three quick probes each way, then one every ten seconds, each
        // answered once: far fewer than one a second.
        XCTAssertLessThanOrEqual(since.count, 80, "Too many messages for a quiet session", file: file, line: line)
        XCTAssertGreaterThan(since.count, 0, "Clock probes should keep going", file: file, line: line)
        XCTAssertEqual(a.target.applied, appliedA, file: file, line: line)
        XCTAssertEqual(b.target.applied, appliedB, file: file, line: line)
        XCTAssertEqual(a.target.snapshot.position, startPosition + 120 * 1.5, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(
            b.target.snapshot.position, a.target.snapshot.position, accuracy: 0.001, file: file, line: line
        )
        XCTAssertEqual(a.coordinator.groupState, b.coordinator.groupState, file: file, line: line)
    }

    func testAJoinerFollowsPlayPauseSeekAndSpeedWithPlayersThatEchoDuringApply() throws {
        let (network, a, b) = try runFollowScenario(echo: .duringApply)
        try assertQuietSteadyState(network, a, b)
    }

    func testAJoinerFollowsPlayPauseSeekAndSpeedWithPlayersThatEchoJustAfterApply() throws {
        // These reports get past the coordinator's guard, so the engine
        // has to see that they change nothing.
        let (network, a, b) = try runFollowScenario(echo: .afterApply)
        try assertQuietSteadyState(network, a, b)
    }

    func testAJoinerFollowsPlayPauseSeekAndSpeedWithPlayersThatDoNotEcho() throws {
        let (network, a, b) = try runFollowScenario(echo: .none)
        try assertQuietSteadyState(network, a, b)
    }

    func testTwoViewersActingAtOnceEndUpInTheSameState() throws {
        let network = PrismLoopbackNetwork(clock: PrismTestClock(1_000))
        let a = network.join("A", mayStartGroup: true, snapshot: playerSnapshot(position: 100))
        network.tickAll()
        let b = network.join("B", mayStartGroup: false, snapshot: playerSnapshot(position: 0, playing: false))
        try network.pump()
        XCTAssertEqual(b.target.applied, [.seek(to: 100), .play])

        // Before either hears the other, "A" pauses and "B" seeks.
        network.advance(by: 10)
        a.target.snapshot.isPlaying = false
        a.coordinator.localIntent(.pause)
        b.target.snapshot.position = 900
        b.coordinator.localIntent(.seek(to: 900))
        try network.pump()

        // "B" wins the tie, so both play from where "B" went.
        XCTAssertEqual(a.coordinator.groupState, b.coordinator.groupState)
        XCTAssertEqual(a.coordinator.groupState?.revision, PrismRevision(counter: 2, origin: "B"))
        XCTAssertEqual(a.target.applied, [.seek(to: 900), .play])
        XCTAssertEqual(b.target.applied, [.seek(to: 100), .play], "The winner isn't touched")
        XCTAssertTrue(a.target.snapshot.isPlaying)
        XCTAssertTrue(b.target.snapshot.isPlaying)
        XCTAssertEqual(a.target.snapshot.position, b.target.snapshot.position, accuracy: 0.001)

        // And it stays that way.
        for _ in 0..<30 {
            network.advance(by: 1)
            network.tickAll()
            try network.pump()
        }
        XCTAssertEqual(a.target.applied, [.seek(to: 900), .play])
        XCTAssertEqual(b.target.applied, [.seek(to: 100), .play])
        XCTAssertEqual(network.states(from: "A", broadcastOnly: true).count, 2)
        XCTAssertEqual(network.states(from: "B", broadcastOnly: true).count, 1)
    }

    func testAThirdViewerJoinsMidPlaybackWithoutDisturbingTheOthers() throws {
        let network = PrismLoopbackNetwork(clock: PrismTestClock(1_000))
        let a = network.join("A", mayStartGroup: true, snapshot: playerSnapshot(position: 100))
        network.tickAll()
        let b = network.join("B", mayStartGroup: false, snapshot: playerSnapshot(position: 0, playing: false))
        try network.pump()
        let appliedB = b.target.applied

        // Ten minutes in, "C" joins with nothing loaded.
        for _ in 0..<60 {
            network.advance(by: 10)
            network.tickAll()
            try network.pump()
        }
        let c = network.join("C", mayStartGroup: false, snapshot: .idle)
        try network.pump()
        XCTAssertEqual(c.loadRequests, [movie], "Told by two peers, asked to load once")
        XCTAssertEqual(a.coordinator.peerCount, 2)
        XCTAssertEqual(b.coordinator.peerCount, 2)
        XCTAssertEqual(c.coordinator.peerCount, 2)

        network.tickAll()
        try network.pump()
        XCTAssertEqual(c.target.applied, [.seek(to: 700), .play])
        XCTAssertEqual(c.target.snapshot.position, a.target.snapshot.position, accuracy: 0.001)

        // Long after "C"'s seed timeout, nobody has been moved and "C"
        // never offered a state of its own.
        for _ in 0..<20 {
            network.advance(by: 1)
            network.tickAll()
            try network.pump()
        }
        XCTAssertEqual(a.target.applied, [])
        XCTAssertEqual(b.target.applied, appliedB)
        XCTAssertEqual(c.target.applied, [.seek(to: 700), .play])
        XCTAssertEqual(network.states(from: "C"), [])
        XCTAssertEqual(c.coordinator.groupState?.revision, PrismRevision(counter: 1, origin: "A"))

        // "C" leaves and takes nothing with it.
        network.leave("C")
        try network.pump()
        XCTAssertEqual(a.coordinator.peerCount, 1)
        XCTAssertEqual(b.coordinator.peerCount, 1)
        XCTAssertEqual(a.coordinator.groupState, b.coordinator.groupState)
        XCTAssertNotNil(a.coordinator.groupState)
    }

    func testTheGroupCarriesOnWhenTheViewerWhoStartedItLeaves() throws {
        let network = PrismLoopbackNetwork(clock: PrismTestClock(1_000))
        network.join("A", mayStartGroup: true, snapshot: playerSnapshot(position: 100))
        network.tickAll()
        let b = network.join("B", mayStartGroup: false, snapshot: playerSnapshot(position: 0, playing: false))
        let c = network.join("C", mayStartGroup: false, snapshot: playerSnapshot(position: 0, playing: false))
        try network.pump()
        XCTAssertEqual(c.target.applied, [.seek(to: 100), .play])

        network.advance(by: 30)
        network.leave("A")
        try network.pump()
        XCTAssertEqual(b.coordinator.peerCount, 1)
        XCTAssertEqual(c.coordinator.peerCount, 1)

        // "B" pauses; "C" follows without "A".
        b.target.snapshot.isPlaying = false
        b.coordinator.localIntent(.pause)
        try network.pump()

        XCTAssertFalse(c.target.snapshot.isPlaying)
        XCTAssertEqual(c.target.snapshot.position, 130, accuracy: 0.001)
        XCTAssertEqual(c.coordinator.groupState, b.coordinator.groupState)
        XCTAssertEqual(c.coordinator.groupState?.revision, PrismRevision(counter: 2, origin: "B"))
    }
}
