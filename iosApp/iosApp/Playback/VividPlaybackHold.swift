import AVFoundation
import Combine
import Foundation

/// When a playback request was made. Only a viewer's own press can end a
/// hold. A Play link carries its arrival time through the same presentation.
struct ViewerStartStamp: Equatable, Sendable {
    let holdGeneration: UInt64
    var pendingPlayer: PendingPlayer?
    var isExternalLink = false

    var presentationOrigin: PlaybackStartOrigin {
        isExternalLink ? .automaticLoad(holdGeneration: holdGeneration) : .viewer(self)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.holdGeneration == rhs.holdGeneration && lhs.isExternalLink == rhs.isExternalLink
    }
}

/// The stamp owns this registration across sign-in, navigation and presentation.
/// The hold keeps only a weak reference, so dropping the request cancels its wait.
@MainActor
final class PendingPlayer: VividPlaybackHoldMember {
    init() { VividPlaybackHold.shared.add(self) }
    func playerArrived() { VividPlaybackHold.shared.remove(self) }
    let hasPlaybackToHold = false
    let wantsPlayback = false
    func pauseForHold() {}
    func mediaServicesWereReset() {}
}

/// Why playback is being started.
enum PlaybackStartOrigin: Equatable, Sendable {
    /// An explicit action by the viewer on this device, stamped when it happened.
    case viewer(ViewerStartStamp)
    /// Anything else: autoplay, Next Up, queues, intros, recovery, Prism, server commands.
    case automatic
    /// An automatic start already in flight. A later hold invalidates it
    /// even if the interruption ends before the engine opens.
    case automaticLoad(holdGeneration: UInt64)

    var isAutomatic: Bool {
        if case .viewer = self { return false }
        return true
    }

    var holdGeneration: UInt64? {
        switch self {
        case .automatic: return nil
        case .automaticLoad(let generation): return generation
        case .viewer(let stamp): return stamp.holdGeneration
        }
    }
}

/// What the hold asks of a playback controller when an interruption begins,
/// headphones go away or the system's media services restart.
@MainActor
protocol VividPlaybackHoldMember: AnyObject {
    /// A committed load, which is what an interruption or a lost output can
    /// pause. A load still opening has nothing to pause, and the hold a call
    /// or lost headphones begin over it keeps what it opens paused.
    var hasPlaybackToHold: Bool { get }
    /// The viewer wanted it playing.
    var wantsPlayback: Bool { get }
    /// Pauses through the member's ordinary pause, so the controls, Now
    /// Playing and the play intent agree.
    func pauseForHold()
    /// The system's media services restarted, so the member's engine and
    /// everything it built on AVFoundation is dead. Called once the hold is
    /// in place and the member is paused.
    func mediaServicesWereReset()
}

/// The app's one playback hold, shared by every playback controller, so a
/// player or controller that replaces another is held like the one before.
///
/// A hold is in place while playback is paused for a call, Siri, an alarm,
/// lost headphones or a restart of the system's media services. Meanwhile
/// nothing starts playback except the viewer's own action on this device.
/// The hold reads the audio session's notifications once for the app and
/// pauses every controller that was playing.
@MainActor
final class VividPlaybackHold {
    typealias AudioSessionChange = VividPlaybackController.AudioSessionChange

    static let shared = VividPlaybackHold()

    /// Posted on the main thread when a hold begins.
    static let holdBeganNotification = Notification.Name("VividPlaybackHoldBegan")

    /// How long a route-disconnected interruption waits for its end. iOS
    /// ends one straight after the route has gone, and an end isn't promised
    /// at all, so after this it stops waiting by itself.
    static let lostRouteInterruptionWindow: TimeInterval = 5

    /// True while a hold is in place.
    var isHeld: Bool { heldUntilPlay || audioInterrupted }

    /// Increases each time a hold begins, and each time an interruption,
    /// lost headphones or a pause adds to one, so a viewer's action stamped
    /// before any of them doesn't start playback after it.
    private(set) var generation: UInt64 = 0

    /// An interruption or lost headphones paused playback, headphones went
    /// away during an interruption, or the system's media services
    /// restarted. Only the viewer's Play ends it: the end of an interruption
    /// doesn't, and neither does stopping a player.
    private(set) var heldUntilPlay = false

    /// A call, Siri or an alarm has the audio session, which also holds a
    /// player that was already paused until the interruption ends.
    private(set) var audioInterrupted = false

    /// An interruption began, headphones went away or the media services
    /// restarted, so the next Play asks for the audio session before the
    /// engine starts. A refusal keeps the request for the Play after.
    private(set) var needsAudioSessionActivation = false

    /// The clock the route-disconnected window is measured on.
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    /// An interruption that has begun and whose end hasn't arrived.
    private enum PendingInterruption: Equatable {
        /// A call, Siri or an alarm.
        case ordinary
        /// iOS's interruption for a route that went away, and when it began.
        case lostRoute(beganAt: TimeInterval)
    }

    /// The interruptions still waiting for an end, in the order they began.
    /// An end carries no reason, so it is taken as the end of the one that
    /// began last, and each ordinary interruption needs its own end. Only
    /// one that holds is kept: a call with no player open leaves nothing.
    /// If iOS ever sent a second begin for one interruption, the hold would
    /// stay until the viewer's Play, which clears them all.
    private var pendingInterruptions: [PendingInterruption] = []

    /// True while a route-disconnected interruption still waits for its end.
    var awaitsLostRouteInterruptionEnd: Bool {
        pendingInterruptions.contains { isWaiting($0) && $0 != .ordinary }
    }

    private var members: [() -> VividPlaybackHoldMember?] = []
    /// Players the viewer has asked for that don't exist yet (a hand-off
    /// accepted while the other device answers). A call meanwhile holds
    /// them as it would an open player.
    private var awaitedPlayers: Set<UUID> = []
    private var observers: Set<AnyCancellable> = []

    private init() {
        observeAudioSession()
    }

    // MARK: - Viewer actions

    /// Captures the viewer's action now.
    func viewerStamp() -> ViewerStartStamp {
        ViewerStartStamp(holdGeneration: generation)
    }

    /// Register before waiting for episodes, sheet dismissal or sign-in.
    /// The stamp keeps the registration alive until the player takes over.
    func waitingStart(isExternalLink: Bool = false) -> ViewerStartStamp {
        ViewerStartStamp(holdGeneration: generation, pendingPlayer: PendingPlayer(), isExternalLink: isExternalLink)
    }

    /// Whether `origin` may start playback now: `.automatic` only when not
    /// held; `.viewer(stamp)` when no hold has begun, or been added to,
    /// since the stamp was captured. That refuses a stamp from before a hold
    /// even after the hold ended by itself (a call over a title still
    /// loading, say), so an action delivered late doesn't start playback
    /// after a call that came and went meanwhile.
    func permitsPlay(_ origin: PlaybackStartOrigin) -> Bool {
        switch origin {
        case .automatic: return !isHeld
        case .automaticLoad(let startedAt): return !isHeld && startedAt == generation
        case .viewer(let stamp): return stamp.holdGeneration == generation
        }
    }

    // MARK: - Controllers

    /// Each controller joins as it is made. It is held weakly, and only
    /// asked to pause while it has a committed load.
    func add(_ member: VividPlaybackHoldMember) {
        members.removeAll { $0() == nil }
        members.append { [weak member] in member }
    }

    /// A player the viewer asked for is on its way (a hand-off waiting for
    /// the other device). Until `stopAwaitingPlayer`, a call holds it.
    func awaitPlayer() -> UUID {
        let token = UUID()
        awaitedPlayers.insert(token)
        return token
    }

    func stopAwaitingPlayer(_ token: UUID) {
        awaitedPlayers.remove(token)
    }

    /// A closed player leaves: a call that comes during its clean-up isn't
    /// held for it.
    func remove(_ member: VividPlaybackHoldMember) {
        members.removeAll { $0() == nil || $0() === member }
    }

    // MARK: - Audio session

    private func observeAudioSession() {
        #if os(iOS) || os(tvOS)
        // The audio session posts both on a secondary thread.
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification] {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] notification in
                    self?.audioSessionChanged(VividPlaybackController.audioSessionChange(for: notification))
                }
                .store(in: &observers)
        }
        NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.mediaServicesWereReset() }
            .store(in: &observers)
        #endif
    }

    /// Pauses for an interruption or lost headphones, once for the app.
    /// Lucid's passthrough output doesn't restart its clock after the system
    /// parks it, and an ordinary pause and Play does. Nothing here ever
    /// plays: the viewer's next Play does that.
    func audioSessionChanged(_ change: AudioSessionChange?) {
        guard let change else { return }
        // A route-disconnected interruption that began too long ago takes
        // no end, whatever arrives now.
        pendingInterruptions.removeAll { !isWaiting($0) }
        switch change {
        case .interruptionEnded:
            // The end of a route-disconnected interruption isn't the call's.
            if case .lostRoute = pendingInterruptions.popLast() { return }
            // An alarm that began during a call ends with the call still on.
            if pendingInterruptions.contains(.ordinary) { return }
            // A hold that paused playback stays until the viewer's Play.
            if audioInterrupted, !heldUntilPlay { PlaybackSessionRecorder.shared.localHold(ended: "interruption_ended") }
            interruptionEnded()
            return
        case .interruptionBeganForLostRoute:
            pendingInterruptions.append(.lostRoute(beganAt: uptime()))
        case .interruptionBegan:
            break
        case .personalOutputLost:
            break
        }
        let players = members.compactMap { $0() }
        let active = players.filter(\.hasPlaybackToHold)
        // A hold already in place takes every interruption and every lost
        // output, even while nothing has a committed load: a title the
        // viewer asked for before it mustn't open playing after it. And
        // while a player is open, a call holds it even between loads (the
        // viewer's Play Now still preparing its title, say), so what that
        // load opens waits for the call to end. Headphones that go away
        // over a player with nothing committed yet (its title still being
        // prepared or opened) hold it too, until the viewer's Play, so the
        // title doesn't start on the speaker. With no player at all,
        // nothing is held.
        let wasHeld = isHeld
        let callOverAPlayer = change == .interruptionBegan && (!players.isEmpty || !awaitedPlayers.isEmpty)
        let outputLostOverALoad = change == .personalOutputLost
            && (players.contains { !$0.hasPlaybackToHold } || !awaitedPlayers.isEmpty)
        guard wasHeld || !active.isEmpty || callOverAPlayer || outputLostOverALoad else { return }
        needsAudioSessionActivation = true
        if change == .interruptionBeganForLostRoute {
            // The route change that comes with it does the pausing. A hold
            // in place still counts it.
            if wasHeld { generation &+= 1 }
            return
        }
        // Held even when already paused, so nothing starts the engine under
        // a call. A call and an alarm during it are two, each with its own
        // end; one that holds nothing isn't kept.
        if change == .interruptionBegan {
            pendingInterruptions.append(.ordinary)
            interruptionBegan()
        }
        // Headphones lost during a call, during a hold of any kind, or over
        // a title still loading stay held until the viewer's Play.
        if change == .personalOutputLost, wasHeld || outputLostOverALoad { holdUntilPlay() }
        let playing = active.filter(\.wantsPlayback)
        let pauses = !playing.isEmpty
        // For the latest-playback record only: a hold that begins, or one
        // that pauses. A paused hold a replacement load carried into a new
        // record isn't begun again there.
        if pauses || (!wasHeld && isHeld) {
            PlaybackSessionRecorder.shared.localHold(
                began: change == .personalOutputLost ? "output_lost" : "interruption", pausing: pauses)
        }
        guard pauses else { return }
        holdUntilPlay()
        for member in playing { member.pauseForHold() }
    }

    /// The system's media services restarted: every AVFoundation object is
    /// dead, each player's engine and audio output among them. While a
    /// player is open, playback is held until the viewer's Play and whatever
    /// was playing is paused before any player hears of the reset, so the
    /// engine each one rebuilds opens paused, and a Prism group or any other
    /// automatic path finds the hold already there. An accepted hand-off
    /// awaiting its player counts as open, as it does during a call. Nothing here ever plays.
    func mediaServicesWereReset() {
        let players = members.compactMap { $0() }
        guard !players.isEmpty || !awaitedPlayers.isEmpty else { return }
        let playing = players.filter { $0.hasPlaybackToHold && $0.wantsPlayback }
        let wasHeld = isHeld
        holdUntilPlay()
        // For the latest-playback record only: the reset, and as for an
        // interruption a hold that begins, or one that pauses.
        PlaybackSessionRecorder.shared.mediaServicesReset()
        if !playing.isEmpty || !wasHeld {
            PlaybackSessionRecorder.shared.localHold(began: "media_services_reset", pausing: !playing.isEmpty)
        }
        // The audio session comes back inactive, so the next Play asks for it.
        needsAudioSessionActivation = true
        for member in playing { member.pauseForHold() }
        for member in players { member.mediaServicesWereReset() }
    }

    /// Whether an interruption can still take an end. A call's waits as
    /// long as it takes; a route-disconnected one only for a moment.
    private func isWaiting(_ interruption: PendingInterruption) -> Bool {
        switch interruption {
        case .ordinary: true
        case .lostRoute(let beganAt): uptime() - beganAt <= Self.lostRouteInterruptionWindow
        }
    }

    /// A Play asked for the audio session and got it.
    func audioSessionActivated() {
        needsAudioSessionActivation = false
    }

    // MARK: - Transitions

    /// A call, Siri or an alarm took the audio session.
    func interruptionBegan() {
        strengthen { audioInterrupted = true }
    }

    /// The interruption is over. A hold that paused playback, or lost its
    /// headphones meanwhile, stays until the viewer's Play.
    func interruptionEnded() {
        audioInterrupted = false
    }

    /// Playback was paused for the hold, or headphones went away during an
    /// interruption.
    func holdUntilPlay() {
        strengthen { heldUntilPlay = true }
    }

    /// The viewer's own action that starts playback a little later (a
    /// title still to load, a reload a seek causes). When it's permitted the
    /// hold ends at the press, so everything after it, a Prism group's view
    /// of this device included, sees playback no longer held. Returns
    /// whether it's permitted.
    @discardableResult
    func acceptViewerStart(_ origin: PlaybackStartOrigin) -> Bool {
        guard permitsPlay(origin) else { return false }
        if case .viewer = origin, isHeld {
            // For the latest-playback record only.
            PlaybackSessionRecorder.shared.localHold(ended: "play")
            end()
        }
        return true
    }

    /// The viewer played.
    func end() {
        heldUntilPlay = false
        audioInterrupted = false
        // The viewer played: interruptions still pending have no hold left
        // to keep, and a later one starts afresh.
        pendingInterruptions.removeAll()
    }

    private func strengthen(_ apply: () -> Void) {
        let wasHeld = isHeld
        apply()
        generation &+= 1
        guard !wasHeld else { return }
        NotificationCenter.default.post(name: Self.holdBeganNotification, object: self)
    }

    /// For tests: no hold, no session request and no interruption
    /// outstanding. The generation keeps counting.
    func resetForTesting() {
        end()
        needsAudioSessionActivation = false
        pendingInterruptions.removeAll()
        awaitedPlayers.removeAll()
        uptime = { ProcessInfo.processInfo.systemUptime }
    }
}
