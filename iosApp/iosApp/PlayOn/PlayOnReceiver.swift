#if os(tvOS)
import Foundation

/// Lets a phone on the same Silo profile start a title on this Apple TV.
/// While Vivid is open here it tells Silo so, and plays what it's asked to
/// when nothing else is playing. It never interrupts a video.
@MainActor
final class PlayOnReceiver {
    static let shared = PlayOnReceiver(service: SiloRemoteClient())

    /// What the receiver needs from the app. Tests supply their own.
    struct Screen {
        var name = PlayOnDevice.name
        var isFree: @MainActor @Sendable () -> Bool
        var playing: @MainActor @Sendable () -> SiloRemote.Playing?
        /// Starts the title and returns its session once it shows, or nil
        /// once its player has let go of the stream.
        var start: @MainActor @Sendable (_ command: SiloRemote.Command, _ limit: Duration) async -> SiloRemote.Playing?
        /// Closes the player and waits until Silo has its last position.
        var stop: @MainActor @Sendable (_ sessionID: String) async -> Bool
        var control: @MainActor @Sendable (_ command: SiloRemote.Command) -> Bool
    }

    private let service: any SiloRemoteService
    /// The player on screen, for the phone's list and its controls.
    weak var player: PlayerViewModel?
    /// A title a phone chose is opening, at the place the phone gave.
    private(set) var isStarting = false
    /// Commands being carried out, and the answers to those that are done.
    /// Silo sends a command until it has the answer, which is then repeated,
    /// also after Vivid was away for a moment.
    private var underway: Set<String> = []
    private var answers: [String: SiloRemote.Response] = [:]
    /// The commands in Silo's latest reply.
    private var open: Set<String> = []
    /// The starts this Apple TV said it was ready for.
    private var accepted: Set<String> = []
    /// True once no other Apple TV is seen to use this one's sign-in: a reply
    /// that waited shows it under its own name, or nothing in Silo's list has
    /// changed for longer than another would take to report.
    private var isAlone = false

    init(service: any SiloRemoteService) {
        self.service = service
    }

    /// Runs while Vivid is in front with a profile chosen. Cancelling it takes
    /// this Apple TV off the list within 45 seconds.
    func run(screen: Screen, startsAfter delay: Duration = .seconds(5), pace: Pace = .live) async {
        // Home's own requests go first.
        do { try await Task.sleep(for: delay) } catch { return }
        isAlone = false
        var pause = pace.retry
        var isAvailable = false
        var revision: Int64?
        var unchangedSince = ContinuousClock.now
        var refusedSession: String?
        await withTaskGroup(of: Void.self) { work in
            while !Task.isCancelled {
                let asked = ContinuousClock.now
                do {
                    if !isAvailable {
                        guard try await service.isAvailable() else { break }
                        isAvailable = true
                    }
                    let playing = screen.playing()
                    let reported = playing?.sessionId == refusedSession ? nil : playing
                    let snapshot: SiloRemote.Snapshot
                    do {
                        guard let answer = try await service.sync(playing: reported, revision: revision) else { break }
                        snapshot = answer
                    } catch HTTPError.http(409, _) where reported != nil {
                        // Silo doesn't list this kind of playback, such as an extra.
                        refusedSession = reported?.sessionId
                        continue
                    }
                    pause = pace.retry
                    if revision != snapshot.revision { unchangedSince = .now }
                    revision = snapshot.revision
                    let waited = asked.duration(to: .now) >= pace.waited
                    // iCloud can give two Apple TVs one sign-in, which Silo
                    // takes for one device and sends each command to both. A
                    // reply carries this one's own name unless the other
                    // reported while it waited. The first name in order stays,
                    // and until a wait has passed undisturbed neither plays.
                    if let listed = snapshot.devices.first(where: { $0.id == snapshot.selfId })?.name, listed != screen.name {
                        isAlone = false
                        if listed < screen.name {
                            try await Task.sleep(for: pace.standDown)
                            continue
                        }
                    } else if waited || unchangedSince.duration(to: .now) >= pace.quiet {
                        // With a command open no reply waits, so an offer that
                        // comes just after Vivid opened settles it this way.
                        isAlone = true
                    }
                    open = Set(snapshot.commands.map(\.id))
                    answers = answers.filter { open.contains($0.key) }
                    for command in snapshot.commands where underway.insert(command.id).inserted {
                        work.addTask { @MainActor @Sendable in
                            await self.carryOut(command, serverMs: snapshot.serverMs, screen: screen)
                            self.underway.remove(command.id)
                        }
                    }
                    // Silo answers at once while a command is open, or while
                    // the other Apple TV reports. Uneven gaps let one of them
                    // get a wait in and see the other's name.
                    if !waited { try await Task.sleep(for: pace.gap * Double.random(in: 0.5...1.5)) }
                } catch HTTPError.http(let status, _) where status == 403 || status == 404 {
                    // It was there before, so it's asked again, but seldom.
                    guard isAvailable else { break }
                    isAvailable = false
                    try? await Task.sleep(for: pace.refused)
                } catch {
                    if Task.isCancelled { break }
                    try? await Task.sleep(for: pause)
                    pause = min(pause * 2, pace.refused)
                }
            }
            if Task.isCancelled { work.cancelAll() }
        }
    }

    /// How often Silo is asked.
    struct Pace {
        /// After a reply that didn't wait.
        var gap: Duration
        /// How long a reply takes when it did.
        var waited: Duration
        /// Longer than the longest gap between another Apple TV's reports
        /// while a command is open, and shorter than an offer lasts.
        var quiet: Duration
        /// After a failure, doubling up to `refused`.
        var retry: Duration
        var refused: Duration
        /// How long the other Apple TV with this sign-in has it to itself.
        var standDown: Duration

        static let live = Pace(gap: .seconds(2), waited: .seconds(1), quiet: .seconds(4), retry: .seconds(5),
                               refused: .seconds(300), standDown: .seconds(120))
    }

    private func carryOut(_ command: SiloRemote.Command, serverMs: Int64, screen: Screen) async {
        if let answer = answers[command.id] {
            await send(answer)
            return
        }
        let limit = Duration.milliseconds(command.expiresAtMs - serverMs)
        guard limit > .zero else { return }
        let deadline = ContinuousClock.now.advanced(by: limit)
        var response = SiloRemote.Response(commandId: command.id, result: .failed)
        switch command.action {
        case "offer":
            // Only a title of its own. Playing in step with other screens, or
            // taking over a video, isn't something Vivid does through Silo.
            guard isAlone else { return }
            if command.operationAction == "launch", screen.isFree() {
                if let operation = command.operationId { accepted.insert(operation) }
                response = .init(commandId: command.id, result: .ready)
            }
        case "start", "restore":
            // The other Apple TV with this sign-in accepted this one.
            guard let operation = command.operationId, accepted.contains(operation) else { return }
            if !Task.isCancelled, screen.isFree(), let playing = await screen.start(command, limit) {
                response = .init(commandId: command.id, result: .started, sessionId: playing.sessionId, position: playing.position)
            }
        case "stop", "yield":
            guard !Task.isCancelled else { return }
            if let session = command.sessionId, await screen.stop(session) {
                response = .init(commandId: command.id, result: .ended, sessionId: session)
            }
        case "play", "pause", "seek":
            if let at = command.executeAtMs, at > serverMs {
                do { try await Task.sleep(for: .milliseconds(at - serverMs)) } catch { return }
            }
            // Silo may have taken it back meanwhile.
            guard !Task.isCancelled, open.contains(command.id), ContinuousClock.now < deadline else { return }
            if screen.control(command) {
                response = .init(commandId: command.id, result: .applied, sessionId: command.sessionId)
            }
        default:
            return
        }
        answers[command.id] = response
        await send(response)
    }

    /// One try. An answer that doesn't arrive goes again with the command.
    private func send(_ response: SiloRemote.Response) async {
        do {
            try await service.respond(response)
        } catch HTTPError.http(409, _) where response.result == .started {
            // The session ended between its first picture and this answer.
            answers[response.commandId] = .init(commandId: response.commandId, result: .failed)
        } catch {}
    }
}

// MARK: - The app's own screen

extension PlayOnReceiver {
    func screen(router: AppRouter) -> Screen {
        Screen(
            isFree: { [weak self] in
                self?.player == nil && !router.isPlayerOpen && router.authState == .authenticated
                    && !TVSavedAccountStore.shared.linksWait
                    && !PrismCenter.shared.isActive && !PrismCenter.shared.isBusy
            },
            playing: { [weak self] in self?.player?.remotePlaying },
            start: { [weak self] command, limit in await self?.start(command, within: limit, router: router) },
            stop: { [weak self] session in
                guard let player = self?.player, player.activePlaybackSessionId == session else { return false }
                player.remoteDismissToken = UUID()
                await Self.finish(player)
                return true
            },
            control: { [weak self] command in
                guard let player = self?.player, let session = command.sessionId,
                      player.activePlaybackSessionId == session else { return false }
                return player.carryOutRemote(command)
            }
        )
    }

    private func start(_ command: SiloRemote.Command, within limit: Duration, router: AppRouter) async -> SiloRemote.Playing? {
        guard let contentID = command.contentId, let fileID = command.fileId.flatMap(Int.init),
              let attempt = command.playbackAttemptId else { return nil }
        let position = max(0, command.position ?? 0)
        isStarting = true
        defer { isStarting = false }
        SiloReservedStart.shared.reserve(attemptID: attempt, contentID: contentID, fileID: fileID)
        defer { SiloReservedStart.shared.clear() }
        // Nobody pressed Play here, so a call or lost headphones still hold it.
        let stamp = VividPlaybackHold.shared.waitingStart(isExternalLink: true)
        router.presentPlayer(
            contentId: contentID, fileId: fileID, startFromBeginning: position == 0,
            resumePosition: position == 0 ? nil : position, viewerStart: stamp
        )
        guard let presentation = router.presentedPlayer?.id else { return nil }
        let deadline = ContinuousClock.now.advanced(by: limit)
        var own: PlayerViewModel?
        while ContinuousClock.now < deadline, !Task.isCancelled, router.presentedPlayer?.id == presentation {
            if own == nil, let player {
                own = player
                player.showPlayOnNotice(from: command.requestedByName)
            }
            if let own {
                if own.error != nil { break }
                if own.showsRemoteStart(of: contentID, fileID: fileID) { return own.remotePlaying }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        // Silo gives the stream back only once this player has let go of it,
        // also when someone here pressed Back.
        if router.presentedPlayer?.id == presentation { router.presentedPlayer = nil }
        if let own { await Self.finish(own) }
        return nil
    }

    /// Waits until the closing player has written its position and let go of
    /// its stream. One whose screen is slow to go is cleaned up here, which
    /// does nothing to one that already has been.
    private static func finish(_ player: PlayerViewModel) async {
        await player.waitForCleanupCompletion()
        player.cleanup()
        await player.waitForCleanupCompletion()
    }
}

extension PlayerViewModel {
    /// Nil while nothing plays that Silo's list can name.
    var remotePlaying: SiloRemote.Playing? {
        guard !isDisposed, !leavesNoTrace, offlinePlaybackContext == nil, let session = activePlaybackSessionId,
              let contentID = currentWatchDetail?.contentId, currentTime.isFinite else { return nil }
        return SiloRemote.Playing(
            sessionId: session, contentId: contentID, position: max(0, currentTime), isPaused: !isPlaying)
    }

    /// The asked file's first picture is up and Silo has committed the plan.
    /// It can be paused by a call that holds playback.
    fileprivate func showsRemoteStart(of contentID: String, fileID: Int) -> Bool {
        guard !isDisposed, !isLoading, error == nil, !isPlayingCinemaIntro, activePlaybackSessionId != nil,
              currentWatchDetail?.contentId == contentID, currentSelectedVersion?.fileId == fileID,
              let epoch = activeVividLoadEpoch, startedVividLoadEpoch == epoch, establishedVividLoadEpoch == epoch
        else { return false }
        return activePreparedProtocolV3 == nil || committedProtocolV3LoadEpoch == epoch
    }

    fileprivate func carryOutRemote(_ command: SiloRemote.Command) -> Bool {
        noteViewer()
        switch command.action {
        case "pause":
            vividPlaybackController.pause()
            return true
        case "play":
            return vividPlaybackController.play(origin: .automatic)
        case "seek":
            guard !isLoading, !hasReachedEndOfFile, let position = command.position, position.isFinite else { return false }
            seekTo(seconds: position, revealingControls: false)
            return true
        default:
            return false
        }
    }

    fileprivate func showPlayOnNotice(from name: String?) {
        let title = name.flatMap { PrismTitle.cleanedText($0) }
            .map { String(localized: "From your \($0)", comment: "Apple TV notice when a phone starts a title there; the argument is a device, such as iPhone") }
            ?? String(localized: "From your iPhone", comment: "Apple TV notice when a phone starts a title there")
        showNotice(title: title, message: "", tone: .info, duration: 6)
    }
}
#endif
