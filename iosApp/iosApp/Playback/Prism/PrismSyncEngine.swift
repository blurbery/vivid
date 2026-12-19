import Foundation

/// What the local player looks like to Prism at one moment.
struct PrismPlayerSnapshot: Equatable, Sendable {
    /// The title the player is showing for the group, or nil when nothing
    /// is loaded.
    var title: PrismTitle?
    /// The playback position, in seconds of the title.
    var position: Double
    var isPlaying: Bool
    /// True once the loaded title can take seeks, play and pause.
    var isReady: Bool
    var isBuffering: Bool
    /// The speed the player was last asked to play at.
    var rate: Double
    /// False where a small speed change would be heard or isn't available,
    /// such as while an AirPlay receiver has the title. Drift is then only
    /// corrected by seeking.
    var canNudgeRate: Bool
    /// True when the player has stopped on an error it can recover from by
    /// loading the title again, such as a server session that ended while
    /// the group was paused (Silo ends one after its paused timeout).
    var needsRenewal: Bool = false
    /// True while the player is held paused for a call, Siri, an alarm or
    /// lost headphones. The group wasn't told, and its Play is never applied
    /// here meanwhile, nor kept for later.
    var isLocallyHeld: Bool = false

    static let idle = PrismPlayerSnapshot(
        title: nil, position: 0, isPlaying: false, isReady: false,
        isBuffering: false, rate: 1, canNudgeRate: false
    )
}

/// Something the viewer did on this device that the group should follow.
enum PrismLocalIntent: Equatable, Sendable {
    case play
    case pause
    case seek(to: Double)
    case rate(Double)
    /// The player moved on to another title, such as the next episode.
    case titleChanged(PrismTitle, position: Double, permitsPlay: Bool)
}

/// A change Prism asks the local player to make. Applying one must never
/// be reported back as a `PrismLocalIntent`.
enum PrismPlayerCommand: Equatable, Sendable {
    case play
    case pause
    case seek(to: Double)
    case setRate(Double)
    /// Load the title again with a fresh server session, at this position.
    case renew(at: Double)
}

/// What the engine asks its host to do.
enum PrismEffect: Equatable, Sendable {
    case broadcast(PrismWireMessage)
    case send(PrismWireMessage, to: PrismPeerID)
    case apply(PrismPlayerCommand)
    /// Find this title on the local server and load it in the player.
    case loadTitle(PrismTitle)
}

/// The deterministic heart of Prism's playback sync.
///
/// The engine holds the group's playback state and turns three kinds of
/// input (the local viewer's actions, messages from peers, and a regular
/// tick) into effects. It does no I/O and reads no clock of its own, so
/// every rule can be tested exactly.
///
/// Its rules:
/// - **One shared state, no leader.** Every change carries a revision; the
///   highest revision wins everywhere, with the origin breaking ties, so
///   peers that act at the same moment still agree.
/// - **No echoes.** Only the viewer's own actions are broadcast. Commands
///   applied from the group are never reported back, and an action that
///   wouldn't change the group's state (Play while the group plays, a seek
///   to where the group already is) is dropped instead of broadcast, so a
///   stray report can't start a seek or pause loop either.
/// - **Clock aware.** States are anchored to the sender's clock and read
///   through `PrismClockSync`, so network delay doesn't put a receiver
///   behind.
/// - **Gentle drift correction.** Drift under `ignoredDrift` is jitter and
///   left alone; up to `seekThreshold` the player speeds up or slows down
///   slightly until it's back in step; beyond that it seeks.
/// - **Late joiners** ask for the state and go straight to the live
///   position. A peer that leaves takes nothing with it, because everyone
///   holds the whole state.
struct PrismSyncEngine: Sendable {
    struct Configuration: Equatable, Sendable {
        /// Drift below this is jitter and ignored.
        var ignoredDrift: Double = 0.4
        /// A speed nudge ends once drift is back under this.
        var nudgeSettledDrift: Double = 0.15
        /// Drift above this is corrected with a seek rather than a nudge.
        var seekThreshold: Double = 2.5
        /// How much a nudge changes the speed: 0.05 is 5%.
        var nudgeFactor: Double = 0.05
        /// How long after applying a state or seeking drift is left alone
        /// while the player settles.
        var settleInterval: Double = 1.5
        /// How long a peer that didn't start the session waits for the
        /// group's state before offering its own.
        var seedTimeout: Double = 4
        /// How often each peer's clock is probed once it has an estimate.
        var pingInterval: Double = 10
        /// How often it is probed until then.
        var initialPingInterval: Double = 1
        /// Samples gathered at `initialPingInterval`.
        var initialPingCount = 3
        /// How far a better clock estimate must move a relayed state's
        /// anchor, in seconds, before the corrected state is passed on.
        var relayCorrectionThreshold: Double = 0.25
        /// The first wait before renewing a player stopped on an error, in
        /// seconds; each further try waits twice as long.
        var renewalBackoff: Double = 5
        /// Tries at renewing a player before it's left to the viewer's Retry.
        var renewalAttempts = 3
        /// A seek within this of the group's position is no change. It
        /// matches `ignoredDrift`, so any seek a receiver would act on is sent.
        var seekNoChangeTolerance: Double = 0.4
    }

    let localID: PrismPeerID
    /// True on the device that started the session: it may offer its own
    /// playback as the group's state as soon as it is ready. Others wait
    /// for the group, so a late joiner never drags everyone to its own
    /// position.
    let mayStartGroup: Bool
    let configuration: Configuration

    /// The group's state, with `anchorTime` on this device's clock.
    private(set) var groupState: PrismPlaybackState?
    private(set) var clock = PrismClockSync()
    /// The speed asked for while drift is being nudged away, or nil.
    private(set) var nudgeRate: Double?
    /// True while the speed is nudged for drift.
    var isNudging: Bool { nudgeRate != nil }
    /// True while the group's state still has to reach the player, for
    /// example while it loads the group's title.
    private(set) var hasPendingApply = false
    /// True while the player is behind the group's position: it was held
    /// while the group played, or a pause or a speed change from it while
    /// held was sent at the group's position, and the player itself stayed
    /// where the call or the lost headphones left it. Its next Play then
    /// starts from the group's position and asks the player to seek there.
    /// That seek may not take effect (a stream that is reloading, a hold),
    /// so the Play doesn't end this, and nor does applying the group's state
    /// here, which only asks for another seek: it lasts until a tick sees
    /// the player settled at the group's position, or the viewer seeks or
    /// the title changes.
    private(set) var positionIsBehindGroup = false
    /// The group was playing while this device was held: on the group's
    /// title, while loading it (asked for before or during the hold), or
    /// stopped on an error. That state's Play, position and renewal stay
    /// unapplied even after the hold ends by itself (a call that ends before
    /// the title's first picture, a reload that reaches its own, a tick that
    /// finds the player on Retry), as the group's Play from before or during
    /// a hold isn't kept for later. The viewer's Play here, an action of
    /// theirs that changes the group's state, or a new state from the group
    /// ends it.
    private(set) var groupPlayHeld = false
    /// The title most recently asked of the host, so a load isn't asked
    /// for twice.
    private(set) var requestedTitle: PrismTitle?

    /// Where the group's state came from when another peer sent it: that
    /// peer and its anchor time on its own clock. A better clock estimate
    /// for that peer re-anchors the state, so a state that arrived before
    /// the first clock probe answered isn't read with no offset for good.
    private var stateSource: (peer: PrismPeerID, anchorTime: Double)?
    /// Corrective seeks in a row that didn't bring the player into step.
    /// Each waits twice as long as the last before another, so a stream
    /// that takes seconds to seek (a transcode, a slow server) isn't sought
    /// over and over.
    private var correctiveSeeks = 0
    private var renewalsTried = 0
    private var nextRenewalAt: Double = -.infinity
    private var lastTick: Double?
    private var highestCounter: UInt64 = 0
    private var settleUntil: Double = -.infinity
    private var helloSentAt: Double?
    private var peers: Set<PrismPeerID> = []
    private var lastPingAt: [PrismPeerID: Double] = [:]
    private var pingsSent: [PrismPeerID: Int] = [:]

    init(localID: PrismPeerID, mayStartGroup: Bool, configuration: Configuration = Configuration()) {
        self.localID = localID
        self.mayStartGroup = mayStartGroup
        self.configuration = configuration
    }

    var peerCount: Int { peers.count }

    /// Where the group's playback stands at `now` on this device's clock.
    func expectedPosition(at now: Double) -> Double? {
        groupState?.position(atSenderTime: now)
    }

    // MARK: - Lifecycle

    /// Called once on joining: asks the group for its state.
    mutating func start(now: Double) -> [PrismEffect] {
        helloSentAt = now
        return [.broadcast(PrismWireMessage(.hello))]
    }

    /// Peers that appeared in the session get the state at once (so a late
    /// joiner doesn't wait for its hello to be answered) and a clock probe.
    mutating func peersJoined(_ joined: [PrismPeerID], now: Double) -> [PrismEffect] {
        var effects: [PrismEffect] = []
        for peer in joined where peer != localID && !peers.contains(peer) {
            peers.insert(peer)
            if let groupState {
                effects.append(.send(PrismWireMessage(.state(groupState)), to: peer))
            } else if helloSentAt != nil, !mayStartGroup {
                // Still waiting for the group: ask the peer that just
                // appeared, in case the first hello reached nobody.
                effects.append(.send(PrismWireMessage(.hello), to: peer))
            }
            effects.append(contentsOf: ping(peer, now: now))
        }
        return effects
    }

    /// The session's other participants as SharePlay lists them now: new
    /// ones are greeted and ones that left are forgotten.
    mutating func updatePeers(_ current: Set<PrismPeerID>, now: Double) -> [PrismEffect] {
        let others = current.subtracting([localID])
        for peer in peers.subtracting(others) { peerLeft(peer) }
        let joined = others.subtracting(peers)
        guard !joined.isEmpty else { return [] }
        return peersJoined(joined.sorted(), now: now)
    }

    /// Asks for the group's state to be applied to the player again once
    /// it is ready, as after it reloads the title in another version.
    mutating func markPendingApply() {
        guard groupState != nil else { return }
        hasPendingApply = true
    }

    /// Forgets the title last asked of the host, so the group's title is
    /// asked for again: the host couldn't load it yet.
    mutating func forgetRequestedTitle() {
        requestedTitle = nil
    }

    /// A hold just began on this device (a call, Siri, an alarm or lost
    /// headphones). Notes at once what the next tick would: the group plays
    /// on while the player stays where it stopped. A hold that ends before
    /// that tick (a call declined straight away, say) would otherwise leave
    /// the viewer's next Play starting from the old position. Nothing is
    /// applied or sent.
    mutating func holdBegan(snapshot: PrismPlayerSnapshot) {
        noteHeldBehindGroup(snapshot: snapshot)
        noteGroupPlayHeld(snapshot: snapshot)
        // A group Play still waiting to be applied (the player wasn't
        // ready) is dropped, as the held branch of `reconcile` drops it: a
        // hold that ends before the next tick must not leave it to play.
        // While the group's title is still on its way here the load stays
        // pending so it can finish, and `groupPlayHeld` keeps it paused.
        if snapshot.isLocallyHeld, let group = groupState, group.isPlaying,
           let title = snapshot.title, title.isSameContent(as: group.title) {
            hasPendingApply = false
        }
    }

    /// A held player, whatever it shows, doesn't take the Play of a group
    /// that is playing, now or once the hold has ended by itself.
    private mutating func noteGroupPlayHeld(snapshot: PrismPlayerSnapshot) {
        guard snapshot.isLocallyHeld, groupState?.isPlaying == true else { return }
        groupPlayHeld = true
    }

    /// A held player on the group's title falls behind a group that plays.
    private mutating func noteHeldBehindGroup(snapshot: PrismPlayerSnapshot) {
        guard snapshot.isLocallyHeld, let group = groupState, group.isPlaying,
              let title = snapshot.title, title.isSameContent(as: group.title) else { return }
        positionIsBehindGroup = true
    }

    /// A peer that left takes nothing with it: everyone holds the state.
    mutating func peerLeft(_ peer: PrismPeerID) {
        peers.remove(peer)
        if stateSource?.peer == peer {
            // Keep the state as last read; it can no longer be re-anchored.
            stateSource = nil
        }
        lastPingAt[peer] = nil
        pingsSent[peer] = nil
        clock.forget(peer)
    }

    // MARK: - Local actions

    /// The viewer did something on this device. Returns nothing when the
    /// action wouldn't change the group's state.
    mutating func handleLocalIntent(
        _ intent: PrismLocalIntent, snapshot: PrismPlayerSnapshot, now: Double
    ) -> [PrismEffect] {
        guard let base = baseState(snapshot: snapshot, now: now) else { return [] }
        var next = base
        let expected = base.position(atSenderTime: now)
        // The player's own position only counts while it shows the group's
        // title. While it is still loading the group's next title, a pause
        // or a speed change keeps the group's position, and a seek in the
        // old title means nothing to the group.
        let showsGroupTitle = snapshot.title.map { $0.isSameContent(as: base.title) } ?? false
        // Something else in the player (an extra, say, or an episode the
        // group left that this server lacks the next of) isn't the group's:
        // only while the group's title is on its way do actions still count.
        if !showsGroupTitle, requestedTitle == nil, groupState != nil {
            if case .titleChanged = intent {} else { return [] }
        }
        let localPosition = showsGroupTitle && snapshot.isReady ? snapshot.position : expected
        // A held player stays where the call or the lost headphones left it,
        // even after the group moves on or pauses elsewhere, so its position
        // is out of date: a pause or a speed change made there keeps the
        // group's position.
        let behind = snapshot.isLocallyHeld || positionIsBehindGroup
        let pauseOrRatePosition = behind ? expected : localPosition
        var resumesBehindGroup = false
        switch intent {
        case .play:
            // The viewer's Play is theirs whether or not it changes the
            // group's state. Any other action only ends the kept Play when
            // it does change it, below: a seek in the old title while the
            // group's loads, say, changes nothing and plays nothing.
            groupPlayHeld = false
            // Still behind after this: the seek below hasn't landed yet, and
            // a pause before it does must not send the old position.
            resumesBehindGroup = positionIsBehindGroup && showsGroupTitle
            guard !base.isPlaying else {
                // The group plays on: the player joins it where it is now,
                // so a pause straight after can't send its old position.
                guard resumesBehindGroup else { return [] }
                correctiveSeeks = 0
                settleUntil = now + configuration.settleInterval
                return [.apply(.seek(to: expected))]
            }
            next.isPlaying = true
            next.position = resumesBehindGroup ? expected : localPosition
        case .pause:
            guard base.isPlaying else { return [] }
            next.isPlaying = false
            next.position = pauseOrRatePosition
            positionIsBehindGroup = behind
        case .seek(let target):
            guard showsGroupTitle, target.isFinite,
                  abs(target - expected) > configuration.seekNoChangeTolerance else { return [] }
            next.position = max(0, target)
            positionIsBehindGroup = false
        case .rate(let rate):
            guard rate.isFinite, rate > 0, abs(rate - base.rate) >= 0.01 else { return [] }
            next.position = pauseOrRatePosition
            next.rate = rate
            positionIsBehindGroup = behind
        case .titleChanged(let title, let position, let permitsPlay):
            let shared = title.sanitised()
            guard !shared.isSameContent(as: base.title) else { return [] }
            next.title = shared
            next.position = max(0, position)
            // A held player opens its next title paused (an intro moving on
            // to the film, Next Up, a queue), so the group isn't told it
            // plays: every other device would start it. The viewer's Play
            // here is sent as usual once it ends the hold.
            next.isPlaying = permitsPlay && !snapshot.isLocallyHeld
            requestedTitle = shared
            hasPendingApply = false
            positionIsBehindGroup = false
        }
        guard let revision = nextRevision() else { return [] }
        next.anchorTime = now
        next.revision = revision
        groupState = next
        groupPlayHeld = false
        stateSource = nil
        correctiveSeeks = 0
        settleUntil = now + configuration.settleInterval
        var effects: [PrismEffect] = []
        if isNudging {
            nudgeRate = nil
            effects.append(.apply(.setRate(next.rate)))
        }
        effects.append(.broadcast(PrismWireMessage(.state(next))))
        if case .play = intent, resumesBehindGroup {
            effects.append(.apply(.seek(to: next.position)))
        }
        return effects
    }

    /// The state an action builds on: the group's, or before there is one
    /// the local player's, when it has a title.
    private func baseState(snapshot: PrismPlayerSnapshot, now: Double) -> PrismPlaybackState? {
        if let groupState { return groupState }
        // A joiner that hasn't heard the group's state yet doesn't make one
        // up while others are there: it would pull everyone to its own
        // position. The device that started, or one alone, may.
        guard mayStartGroup || peers.isEmpty else { return nil }
        guard let title = snapshot.title else { return nil }
        return PrismPlaybackState(
            revision: .zero, title: title, isPlaying: snapshot.isPlaying,
            position: snapshot.position, anchorTime: now, rate: snapshot.rate
        )
    }

    /// The highest counter a revision may carry. A peer sending more is
    /// ignored rather than allowed to exhaust the counter.
    static let maximumCounter: UInt64 = 1 << 52

    private mutating func nextRevision() -> PrismRevision? {
        guard highestCounter < Self.maximumCounter else { return nil }
        highestCounter += 1
        return PrismRevision(counter: highestCounter, origin: localID)
    }

    // MARK: - Messages

    mutating func handle(
        _ message: PrismWireMessage, from peer: PrismPeerID, snapshot: PrismPlayerSnapshot, now: Double
    ) -> [PrismEffect] {
        guard message.version == PrismWireMessage.currentVersion, peer != localID else { return [] }
        var effects: [PrismEffect] = []
        if !peers.contains(peer) {
            effects.append(contentsOf: peersJoined([peer], now: now))
        }
        switch message.body {
        case .hello:
            // `peersJoined` may already have sent the state to a peer that
            // was new to this device; send it again only when it wasn't.
            if let groupState, !effects.contains(.send(PrismWireMessage(.state(groupState)), to: peer)) {
                effects.append(.send(PrismWireMessage(.state(groupState)), to: peer))
            }
        case .state(let incoming):
            effects.append(contentsOf: receiveState(incoming, from: peer, snapshot: snapshot, now: now))
        case .ping(let sentAt):
            effects.append(.send(PrismWireMessage(.pong(pingSentAt: sentAt, receivedAt: now, repliedAt: now)), to: peer))
        case .pong(let pingSentAt, let receivedAt, let repliedAt):
            let sample = clock.record(
                peer: peer, pingSentAt: pingSentAt, receivedAt: receivedAt, repliedAt: repliedAt, arrivedAt: now
            )
            if sample != nil, let source = stateSource, source.peer == peer, let previous = groupState {
                let corrected = clock.localTime(fromPeer: peer, time: source.anchorTime)
                groupState?.anchorTime = corrected
                // A noticeable correction is passed on: anyone who took this
                // state from this device, before its clock estimate was good,
                // would otherwise keep the old anchor if the writer leaves.
                if abs(corrected - previous.anchorTime) > configuration.relayCorrectionThreshold,
                   let updated = groupState {
                    effects.append(.broadcast(PrismWireMessage(.state(updated))))
                }
            }
        }
        return effects
    }

    private mutating func receiveState(
        _ incoming: PrismPlaybackState, from peer: PrismPeerID, snapshot: PrismPlayerSnapshot, now: Double
    ) -> [PrismEffect] {
        guard incoming.revision.counter <= Self.maximumCounter,
              incoming.position.isFinite, incoming.rate.isFinite, incoming.rate > 0,
              incoming.anchorTime.isFinite else { return [] }
        highestCounter = max(highestCounter, incoming.revision.counter)
        if let groupState, incoming.revision == groupState.revision,
           peer == incoming.revision.origin, peer != localID, stateSource?.peer != peer {
            // The same state from the device that wrote it, after a copy
            // passed on by someone else: the writer's anchor is read with
            // its own clock, so a relay's estimate can't leave this device
            // off by the relay's error for good.
            self.groupState?.anchorTime = clock.localTime(fromPeer: peer, time: incoming.anchorTime)
            stateSource = (peer, incoming.anchorTime)
            return []
        }
        if let groupState, incoming.revision == groupState.revision,
           let source = stateSource, source.peer == peer, peer != incoming.revision.origin,
           abs(incoming.anchorTime - source.anchorTime) > configuration.relayCorrectionThreshold / 2 {
            // The device this state came from has corrected its anchor (it
            // now knows the writer's clock better): take the correction.
            self.groupState?.anchorTime = clock.localTime(fromPeer: peer, time: incoming.anchorTime)
            stateSource = (peer, incoming.anchorTime)
            return []
        }
        if let groupState, incoming.revision <= groupState.revision {
            // Our own state coming back or a duplicate needs nothing. An
            // older state means the sender missed a newer one (a reply lost
            // as it joined, say), so it gets ours, or it would play on alone.
            guard incoming.revision < groupState.revision else { return [] }
            return [.send(PrismWireMessage(.state(groupState)), to: peer)]
        }
        var adopted = incoming
        adopted.title = incoming.title.sanitised()
        adopted.position = max(0, incoming.position)
        // Store the anchor on this device's clock, so the state reads
        // correctly here and can be passed on to a later joiner as ours.
        adopted.anchorTime = clock.localTime(fromPeer: peer, time: incoming.anchorTime)
        groupState = adopted
        stateSource = (peer, incoming.anchorTime)
        correctiveSeeks = 0
        // A new group action, after the hold or not, is applied as it comes.
        groupPlayHeld = false
        return reconcile(snapshot: snapshot, now: now)
    }

    // MARK: - Applying the group's state

    /// Brings the player to the group's state: its title, speed, position
    /// and play or pause.
    private mutating func reconcile(snapshot: PrismPlayerSnapshot, now: Double) -> [PrismEffect] {
        guard let group = groupState else { return [] }
        guard let localTitle = snapshot.title, localTitle.isSameContent(as: group.title) else {
            hasPendingApply = true
            // Another title is another position. No title at all is the
            // same one reloading, still behind until it's seen in step.
            if snapshot.title != nil { positionIsBehindGroup = false }
            noteGroupPlayHeld(snapshot: snapshot)
            if let requestedTitle, requestedTitle.isSameContent(as: group.title) { return [] }
            requestedTitle = group.title
            return [.loadTitle(group.title)]
        }
        // The player shows the group's title, so a later move away from it
        // (and back) may ask for a load again.
        requestedTitle = nil
        noteGroupPlayHeld(snapshot: snapshot)
        if snapshot.isLocallyHeld || groupPlayHeld, group.isPlaying {
            // Held paused: the group's Play and position aren't applied, now
            // or when the hold clears, and a player stopped on an error isn't
            // renewed. The viewer's Play starts the player and drift
            // correction brings it into step. The group's speed is kept, and
            // a group that pauses is still followed, below.
            hasPendingApply = false
            positionIsBehindGroup = true
            guard isNudging || abs(snapshot.rate - group.rate) >= 0.01 else { return [] }
            nudgeRate = nil
            return [.apply(.setRate(group.rate))]
        }
        if snapshot.needsRenewal {
            // Stopped on an error (a server session that ended during a long
            // pause, say): when the group plays, the player gets a fresh
            // session at the group's position instead of waiting on Retry.
            hasPendingApply = true
            guard group.isPlaying, renewalsTried < configuration.renewalAttempts, now >= nextRenewalAt else { return [] }
            nextRenewalAt = now + configuration.renewalBackoff * pow(2, Double(renewalsTried))
            renewalsTried += 1
            return [.apply(.renew(at: group.position(atSenderTime: now)))]
        }
        guard snapshot.isReady else {
            hasPendingApply = true
            return []
        }
        hasPendingApply = false
        // The seek below may not land (a stream that is reloading, say), so
        // a player that is behind stays so until a tick sees it in step.
        // Playing again: a later error gets its full set of tries.
        renewalsTried = 0
        nextRenewalAt = -.infinity
        var effects: [PrismEffect] = []
        if isNudging || abs(snapshot.rate - group.rate) >= 0.01 {
            nudgeRate = nil
            effects.append(.apply(.setRate(group.rate)))
        }
        let expected = group.position(atSenderTime: now)
        if abs(snapshot.position - expected) > configuration.ignoredDrift {
            effects.append(.apply(.seek(to: expected)))
        }
        if group.isPlaying != snapshot.isPlaying {
            effects.append(.apply(group.isPlaying ? .play : .pause))
        }
        settleUntil = now + configuration.settleInterval
        return effects
    }

    // MARK: - Tick

    /// Called about once a second: finishes a pending apply, offers this
    /// device's playback when the group has none, probes clocks and
    /// corrects drift.
    mutating func tick(snapshot: PrismPlayerSnapshot, now: Double) -> [PrismEffect] {
        // The wall clock went back (a time zone or network time change):
        // waits measured on it would otherwise last as long as the jump.
        if let lastTick, now < lastTick - 1 {
            settleUntil = min(settleUntil, now)
            for peer in lastPingAt.keys { lastPingAt[peer] = min(lastPingAt[peer] ?? now, now) }
            if let helloSentAt { self.helloSentAt = min(helloSentAt, now) }
        }
        lastTick = now
        // Playing with no hold is the viewer's doing (their Play in the
        // Picture in Picture window or on the Lock Screen, say), so the
        // group's state applies to this player again.
        // A previous title can still be playing while this one loads.
        if !snapshot.isLocallyHeld, snapshot.isReady, snapshot.isPlaying,
           let group = groupState, snapshot.title?.isSameContent(as: group.title) == true {
            groupPlayHeld = false
        }
        var effects: [PrismEffect] = []
        for peer in peers.sorted() {
            effects.append(contentsOf: pingIfDue(peer, now: now))
        }
        if groupState == nil {
            effects.append(contentsOf: seedIfDue(snapshot: snapshot, now: now))
            return effects
        }
        // Pending, or stopped on an error while the group plays on: either
        // way the group's state is applied (renewing the player first).
        if hasPendingApply || snapshot.needsRenewal {
            effects.append(contentsOf: reconcile(snapshot: snapshot, now: now))
            return effects
        }
        effects.append(contentsOf: correctDrift(snapshot: snapshot, now: now))
        return effects
    }

    private mutating func seedIfDue(snapshot: PrismPlayerSnapshot, now: Double) -> [PrismEffect] {
        guard snapshot.isReady, let title = snapshot.title?.sanitised() else { return [] }
        let waitedLongEnough = helloSentAt.map { now - $0 >= configuration.seedTimeout } ?? false
        if !mayStartGroup, waitedLongEnough, !peers.isEmpty {
            // Others are there but haven't answered: ask again rather than
            // pulling the group to this device's own position.
            helloSentAt = now
            return [.broadcast(PrismWireMessage(.hello))]
        }
        guard mayStartGroup || waitedLongEnough, let revision = nextRevision() else { return [] }
        let seed = PrismPlaybackState(
            revision: revision, title: title, isPlaying: snapshot.isPlaying,
            position: snapshot.position, anchorTime: now, rate: snapshot.rate
        )
        groupState = seed
        stateSource = nil
        settleUntil = now + configuration.settleInterval
        return [.broadcast(PrismWireMessage(.state(seed)))]
    }

    private mutating func correctDrift(snapshot: PrismPlayerSnapshot, now: Double) -> [PrismEffect] {
        // A held player is left where it is: a skip made in the Picture in
        // Picture window can still be landing when the hold begins.
        guard !snapshot.isLocallyHeld else {
            noteHeldBehindGroup(snapshot: snapshot)
            noteGroupPlayHeld(snapshot: snapshot)
            // Still seen, so a held player the group's pause brought to its
            // position isn't moved there again by the viewer's Play.
            notePausedInStep(snapshot: snapshot, now: now)
            return []
        }
        guard let group = groupState,
              let title = snapshot.title, title.isSameContent(as: group.title),
              snapshot.isReady, !snapshot.isBuffering,
              now >= settleUntil else { return [] }
        if !group.isPlaying, snapshot.isPlaying {
            // Playing here while the group is paused only happens through a
            // path that isn't the viewer's (a retry or a recovery reload
            // resuming by itself), so the player goes back to the group.
            settleUntil = now + configuration.settleInterval
            var effects: [PrismEffect] = [.apply(.pause)]
            if abs(snapshot.position - group.position) > configuration.ignoredDrift {
                effects.append(.apply(.seek(to: group.position)))
            }
            return effects
        }
        // A viewer who paused only here is left paused; drift only matters
        // while both play.
        guard group.isPlaying, snapshot.isPlaying else {
            notePausedInStep(snapshot: snapshot, now: now)
            return []
        }
        let expected = group.position(atSenderTime: now)
        let drift = snapshot.position - expected
        let size = abs(drift)
        // Playing in step again (a Silo administrator resumed it, say), so
        // its own position counts once more.
        if size <= configuration.ignoredDrift { positionIsBehindGroup = false }
        // Ahead plays slower and behind plays faster.
        let wantedNudge = group.rate * (drift > 0 ? 1 - configuration.nudgeFactor : 1 + configuration.nudgeFactor)
        if let current = nudgeRate {
            if size <= configuration.nudgeSettledDrift {
                nudgeRate = nil
                return [.apply(.setRate(group.rate))]
            }
            if size > configuration.seekThreshold || !snapshot.canNudgeRate {
                // Too far for a nudge, or a nudge can no longer be made
                // (an AirPlay hand-off, say): back to the group's speed,
                // and a seek when the drift is worth one.
                nudgeRate = nil
                var effects: [PrismEffect] = [.apply(.setRate(group.rate))]
                if size >= configuration.ignoredDrift {
                    effects.append(correctiveSeek(to: expected, now: now))
                }
                return effects
            }
            // The drift changed sides, or something put the speed back
            // (a reload reapplies the group's): nudge the right way again.
            if abs(current - wantedNudge) >= 0.001 || abs(snapshot.rate - current) >= 0.01 {
                nudgeRate = wantedNudge
                return [.apply(.setRate(wantedNudge))]
            }
            return []
        }
        guard size >= configuration.ignoredDrift else {
            correctiveSeeks = 0
            return []
        }
        if size <= configuration.seekThreshold, snapshot.canNudgeRate {
            nudgeRate = wantedNudge
            return [.apply(.setRate(wantedNudge))]
        }
        return [correctiveSeek(to: expected, now: now)]
    }

    /// Paused where the group paused, and settled there, so the player's
    /// own position counts again.
    private mutating func notePausedInStep(snapshot: PrismPlayerSnapshot, now: Double) {
        guard positionIsBehindGroup, let group = groupState, !group.isPlaying, !snapshot.isPlaying,
              let title = snapshot.title, title.isSameContent(as: group.title),
              snapshot.isReady, !snapshot.isBuffering, now >= settleUntil,
              abs(snapshot.position - group.position) <= configuration.ignoredDrift else { return }
        positionIsBehindGroup = false
    }

    private mutating func correctiveSeek(to target: Double, now: Double) -> PrismEffect {
        let backoff = pow(2, Double(min(correctiveSeeks, 5)))
        settleUntil = now + configuration.settleInterval * backoff
        correctiveSeeks += 1
        return .apply(.seek(to: target))
    }

    // MARK: - Clock probes

    private mutating func ping(_ peer: PrismPeerID, now: Double) -> [PrismEffect] {
        lastPingAt[peer] = now
        pingsSent[peer, default: 0] += 1
        return [.send(PrismWireMessage(.ping(sentAt: now)), to: peer)]
    }

    private mutating func pingIfDue(_ peer: PrismPeerID, now: Double) -> [PrismEffect] {
        let interval = (pingsSent[peer] ?? 0) < configuration.initialPingCount
            ? configuration.initialPingInterval
            : configuration.pingInterval
        guard now - (lastPingAt[peer] ?? -.infinity) >= interval else { return [] }
        return ping(peer, now: now)
    }
}
