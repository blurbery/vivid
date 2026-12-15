import Foundation
import GroupActivities
import Observation
import OSLog
#if os(iOS)
import UIKit
#endif

/// A message Prism shows outside the player: the title isn't on this
/// server, or the library can't be reached right now.
struct PrismAlert: Identifiable, Equatable {
    enum Kind: Equatable {
        case notInLibrary(String)
        case signedOut
        case locked
        case serverError
    }

    let id = UUID()
    let kind: Kind

    var canRetry: Bool {
        switch kind {
        case .locked, .serverError: true
        case .notInLibrary, .signedOut: false
        }
    }

    var title: LocalizedStringResource {
        switch kind {
        case .notInLibrary: LocalizedStringResource("Not on Your Server", comment: "Prism alert title")
        case .signedOut: LocalizedStringResource("Sign In to Watch with Prism", comment: "Prism alert title")
        case .locked: LocalizedStringResource("Unlock Vivid to Join", comment: "Prism alert title")
        case .serverError: LocalizedStringResource("Couldn't Reach Your Server", comment: "Prism alert title")
        }
    }

    var message: LocalizedStringResource {
        switch kind {
        case .notInLibrary(let name):
            LocalizedStringResource(
                "\(name) isn't on the server you're signed in to, so Prism can't play it here.",
                comment: "Prism alert message; the argument is a movie or episode name"
            )
        case .signedOut:
            LocalizedStringResource(
                "Prism plays from your own Silo, Emby or Jellyfin server. Sign in to one, then join again.",
                comment: "Prism alert message"
            )
        case .locked:
            LocalizedStringResource(
                "Choose your profile or enter its PIN, then try again.",
                comment: "Prism alert message"
            )
        case .serverError:
            LocalizedStringResource(
                "Prism couldn't look the title up on your server. Check the connection and try again.",
                comment: "Prism alert message"
            )
        }
    }
}

/// Runs Prism on this device: listens for SharePlay sessions, finds the
/// group's title on the viewer's own server, opens the player and keeps it
/// in step through a `PrismSyncCoordinator`.
///
/// When no session is active it does nothing at all: the player's hooks
/// return straight away and its speed, Sleep Timer, AirPlay, Picture in
/// Picture, skip markers, delays and progress reporting are untouched.
@MainActor
@Observable
final class PrismCenter {
    static let shared = PrismCenter()

    enum Phase: Equatable {
        case idle
        /// The viewer pressed Watch with Prism; SharePlay is starting.
        case starting
        /// A session arrived and its title is being found.
        case joining
        case active
    }

    private(set) var phase: Phase = .idle
    /// People in the session, this device included.
    private(set) var participantCount = 0
    /// The title as found on this server, with its versions.
    private(set) var resolution: PrismResolution?
    var alert: PrismAlert?

    var isActive: Bool { phase == .active }
    var isBusy: Bool { phase == .starting || phase == .joining }

    @ObservationIgnored private static let logger = Logger(subsystem: "com.blurbery.vivid", category: "Prism")
    @ObservationIgnored private weak var router: AppRouter?
    @ObservationIgnored private var listenTask: Task<Void, Never>?
    @ObservationIgnored private var resolveTask: Task<Void, Never>?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var session: GroupSession<PrismActivity>?
    @ObservationIgnored private var link: PrismGroupSessionLink?
    @ObservationIgnored private(set) var coordinator: PrismSyncCoordinator?
    @ObservationIgnored private weak var player: PlayerViewModel?
    /// The session this device started, so it joins at once when it
    /// arrives instead of looking its own title up.
    @ObservationIgnored private var locallyStartedSessionID: UUID?
    /// The item the player shows for the group, by server content ID.
    @ObservationIgnored private var playerItem: (contentId: String, title: PrismTitle)?
    /// A content ID Prism asked the player to load for the group.
    @ObservationIgnored private var expectedContentId: String?
    @ObservationIgnored private var expectedTitle: PrismTitle?
    /// Shown once the player has the title.
    @ObservationIgnored private var pendingMismatchNotice = false
    @ObservationIgnored private var pendingRetry: (() -> Void)?
    /// The content ID of an item the viewer moved to here whose canonical
    /// title is still being built. A group state arriving meanwhile still
    /// names the old title, and mustn't take the player back to it.
    @ObservationIgnored private var localTitlePendingContentId: String?
    /// A group title that arrived while `localTitlePendingContentId` was set.
    @ObservationIgnored private var deferredGroupTitle = false
    /// Kept for the app's life: a new observer reads false until it has
    /// heard from the system, even during a FaceTime call.
    @ObservationIgnored private let groupStateObserver = GroupStateObserver()

    private init() {}

    // MARK: - Listening

    /// Starts listening for SharePlay sessions. Called once at launch.
    func startListening(router: AppRouter) {
        self.router = router
        guard listenTask == nil else { return }
        #if DEBUG
        // `-VividPrismPreviewParticipants 3` shows the session interface
        // without a FaceTime call, for checking layouts in the simulator.
        let previewCount = UserDefaults.standard.integer(forKey: "VividPrismPreviewParticipants")
        if previewCount > 0 {
            phase = .active
            participantCount = previewCount
        }
        #endif
        listenTask = Task { @MainActor [weak self] in
            for await session in PrismActivity.sessions() {
                guard let self else { return }
                self.receive(session)
            }
        }
    }

    private func receive(_ incoming: GroupSession<PrismActivity>) {
        if let current = session, current !== incoming {
            endSession(leaving: true)
        }
        session = incoming
        if let local = locallyStartedSessionID, incoming.activity.sessionID == local {
            locallyStartedSessionID = nil
            startCoordinator(on: incoming, mayStartGroup: true)
            return
        }
        joinIncoming(incoming)
    }

    // MARK: - Joining a session

    private func joinIncoming(_ incoming: GroupSession<PrismActivity>) {
        let title = incoming.activity.title.sanitised()
        if let reason = libraryUnavailableReason() {
            phase = .idle
            report(PrismAlert(kind: reason == .locked ? .locked : .signedOut)) { [weak self] in
                guard let self, self.session === incoming else { return }
                self.joinIncoming(incoming)
            }
            return
        }
        phase = .joining
        resolveTask?.cancel()
        resolveTask = Task { @MainActor [weak self] in
            let outcome = await PrismContentResolver(lookup: PrismServerLookup()).resolve(title)
            guard let self, !Task.isCancelled, self.session === incoming else { return }
            if case .invalidated = incoming.state {
                self.endSession(leaving: false)
                return
            }
            switch outcome {
            case .found(let resolution):
                self.resolution = resolution
                self.startCoordinator(on: incoming, mayStartGroup: false)
                self.open(resolution, as: title, at: nil)
            case .notInLibrary:
                self.endSession(leaving: true)
                self.report(PrismAlert(kind: .notInLibrary(title.displayName)))
            case .unavailable(let reason):
                let kind: PrismAlert.Kind = switch reason {
                case .signedOut: .signedOut
                case .locked: .locked
                case .serverError: .serverError
                }
                self.phase = .idle
                self.report(PrismAlert(kind: kind)) { [weak self] in
                    guard let self, self.session === incoming else { return }
                    self.joinIncoming(incoming)
                }
            }
        }
    }

    /// Why the library can't be used now, if it can't: nobody signed in,
    /// or Who's Watching (with or without a PIN) is in front of it.
    private func libraryUnavailableReason() -> PrismUnavailableReason? {
        let accounts = TVSavedAccountStore.shared
        if accounts.showsSelector || ProfileLaunchPreferences.shared.requiresSelectionAfterBackground() {
            return .locked
        }
        guard AuthService.shared.isLoggedIn else { return .signedOut }
        guard AuthService.shared.hasProfile else { return .locked }
        if let router, router.authState != .authenticated {
            return router.authState == .needsProfile ? .locked : .signedOut
        }
        return nil
    }

    private func startCoordinator(on session: GroupSession<PrismActivity>, mayStartGroup: Bool) {
        let link = PrismGroupSessionLink(session: session)
        let coordinator = PrismSyncCoordinator(transport: link, mayStartGroup: mayStartGroup)
        link.coordinator = coordinator
        link.onParticipantCountChange = { [weak self] count in self?.participantCount = count }
        link.onInvalidated = { [weak self] in self?.endSession(leaving: false) }
        coordinator.onLoadTitle = { [weak self] title in self?.loadGroupTitle(title) }
        coordinator.onStateChange = { [weak self] state in
            guard let self, let state else { return }
            self.player?.prismGroupRate = state.rate
            self.updateSessionActivity(for: state, localPeer: link.localPeerID)
        }
        coordinator.target = player
        self.link = link
        self.coordinator = coordinator
        phase = .active
        participantCount = max(1, session.activeParticipants.count)
        // Listening starts before the join, so nothing sent as this device
        // joins is missed; the coordinator asks for the state once joined.
        link.start()
        session.join()
        coordinator.start()
        Self.logger.info("Prism session joined (started here: \(mayStartGroup, privacy: .public))")
    }

    /// Keeps the session's activity on the group's title, so someone who
    /// joins after the group moved to the next episode is offered that
    /// episode. Only the device that made the change updates it.
    private func updateSessionActivity(for state: PrismPlaybackState, localPeer: PrismPeerID) {
        guard let session, state.revision.origin == localPeer,
              !session.activity.title.isSameContent(as: state.title) else { return }
        session.activity = PrismActivity(title: state.title, sessionID: session.activity.sessionID)
    }

    /// Plays the found title: in the open player when there is one, so
    /// Prism never closes the viewer's player to open another, otherwise
    /// in a new one.
    private func open(_ resolution: PrismResolution, as title: PrismTitle, at position: Double?) {
        expectedContentId = resolution.item.itemID
        expectedTitle = title
        pendingMismatchNotice = resolution.hasRuntimeMismatch
        let fileId = resolution.version.flatMap { Int($0.id) }
        // Without the group's position yet, the title opens from its start
        // rather than this viewer's own resume point, and moves to the
        // group's position as soon as the state arrives.
        if let player, !player.isDisposed {
            player.prismLoad(contentId: resolution.item.itemID, fileId: fileId, position: position)
        } else {
            router?.presentPlayer(
                contentId: resolution.item.itemID, fileId: fileId,
                startFromBeginning: position == nil, resumePosition: position
            )
        }
    }

    /// The group moved to another title, such as the next episode.
    private func loadGroupTitle(_ title: PrismTitle) {
        guard session != nil else { return }
        // Already on its way to the player, as when joining.
        if let expectedTitle, expectedTitle.isSameContent(as: title) { return }
        // The viewer just moved on here and that title is still being
        // worked out; the group's title is asked for again afterwards.
        if localTitlePendingContentId != nil {
            deferredGroupTitle = true
            return
        }
        resolveTask?.cancel()
        resolveTask = Task { @MainActor [weak self] in
            let outcome = await PrismContentResolver(lookup: PrismServerLookup()).resolve(title)
            guard let self, !Task.isCancelled, self.session != nil else { return }
            switch outcome {
            case .found(let resolution):
                self.resolution = resolution
                self.open(resolution, as: title, at: self.coordinator?.groupState?.position(atSenderTime: PrismSyncCoordinator.systemClock()))
            case .notInLibrary:
                self.player?.showNotice(
                    title: String(localized: "Not on Your Server", comment: "Prism notice title"),
                    message: String(localized: "\(title.displayName) isn't on your server, so it can't play here.",
                                    comment: "Prism notice; the argument is a movie or episode name"),
                    tone: .warning, duration: 6
                )
            case .unavailable:
                self.player?.showNotice(
                    title: String(localized: "Couldn't Reach Your Server", comment: "Prism notice title"),
                    message: String(localized: "Prism couldn't find the group's next title on your server.",
                                    comment: "Prism notice"),
                    tone: .warning, duration: 6
                )
            }
        }
    }

    // MARK: - Starting a session

    /// Watch with Prism: shares the playing title over SharePlay.
    func startWatching(from player: PlayerViewModel) {
        guard phase == .idle, !player.isDisposed, let watch = player.currentWatchDetail else { return }
        phase = .starting
        let duration = player.currentSelectedVersion?.duration ?? (player.duration > 0 ? player.duration : nil)
        startTask = Task { @MainActor [weak self, weak player] in
            guard let self else { return }
            let title = await PrismTitleBuilder.title(for: watch, durationSeconds: duration)
            // A session that arrived meanwhile, or the player moving on,
            // takes precedence over this start.
            guard !Task.isCancelled, self.phase == .starting else { return }
            guard let title, let player, !player.isDisposed,
                  player.currentWatchDetail?.contentId == watch.contentId else {
                self.phase = .idle
                player?.showNotice(
                    title: String(localized: "Can't Share This", comment: "Prism notice title"),
                    message: String(localized: "Prism can only share movies and episodes from your library.",
                                    comment: "Prism notice"),
                    tone: .warning, duration: 5
                )
                return
            }
            self.player = player
            self.playerItem = (watch.contentId, title)
            await self.activate(PrismActivity(title: title), from: player)
        }
    }

    private func activate(_ activity: PrismActivity, from player: PlayerViewModel) async {
        locallyStartedSessionID = activity.sessionID
        let eligible = groupStateObserver.isEligibleForGroupSession
        if !eligible {
            #if os(iOS)
            presentSharingController(for: activity)
            #else
            locallyStartedSessionID = nil
            phase = .idle
            player.showNotice(
                title: String(localized: "Start a FaceTime Call", comment: "Prism notice title"),
                message: String(localized: "Start a FaceTime call to watch with Prism.", comment: "Prism notice"),
                tone: .info, duration: 6
            )
            #endif
            return
        }
        switch await activity.prepareForActivation() {
        case .activationPreferred:
            do {
                let activated = try await activity.activate()
                if !activated {
                    locallyStartedSessionID = nil
                    if phase == .starting { phase = .idle }
                }
            } catch {
                Self.logger.error("Prism activation failed: \(error.localizedDescription, privacy: .public)")
                locallyStartedSessionID = nil
                if phase == .starting { phase = .idle }
            }
        case .activationDisabled, .cancelled:
            locallyStartedSessionID = nil
            if phase == .starting { phase = .idle }
        @unknown default:
            locallyStartedSessionID = nil
            if phase == .starting { phase = .idle }
        }
    }

    #if os(iOS)
    /// Without a FaceTime call, Apple's sheet lets the viewer pick people
    /// to watch with.
    private func presentSharingController(for activity: PrismActivity) {
        guard let controller = try? GroupActivitySharingController(activity) else {
            locallyStartedSessionID = nil
            phase = .idle
            return
        }
        Task { @MainActor [weak self] in
            // The More popover that started this may still be closing, and
            // UIKit won't present over a dismissal in progress.
            var presenter = Self.topViewController()
            for _ in 0..<20 where presenter?.presentedViewController != nil {
                try? await Task.sleep(for: .milliseconds(50))
                presenter = Self.topViewController()
            }
            guard let self else { return }
            guard let presenter, presenter.presentedViewController == nil else {
                self.locallyStartedSessionID = nil
                if self.phase == .starting { self.phase = .idle }
                return
            }
            presenter.present(controller, animated: true)
            let result = await controller.result
            if case .success = result { return }
            self.locallyStartedSessionID = nil
            if self.phase == .starting { self.phase = .idle }
        }
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
    #endif

    // MARK: - Leaving

    /// Leave Prism: this device leaves; everyone else keeps watching.
    func leave() {
        guard session != nil || phase != .idle else { return }
        endSession(leaving: true)
    }

    private func endSession(leaving: Bool) {
        resolveTask?.cancel()
        resolveTask = nil
        startTask?.cancel()
        startTask = nil
        link?.stop()
        link = nil
        coordinator?.stop()
        coordinator = nil
        if leaving { session?.leave() }
        session = nil
        locallyStartedSessionID = nil
        playerItem = nil
        expectedContentId = nil
        expectedTitle = nil
        localTitlePendingContentId = nil
        deferredGroupTitle = false
        pendingMismatchNotice = false
        resolution = nil
        participantCount = 0
        phase = .idle
        player?.prismSessionEnded()
        Self.logger.info("Prism session ended")
    }

    // MARK: - Player events

    /// The title the player shows for the group, when it shows one.
    func groupTitle(forContentId contentId: String?) -> PrismTitle? {
        guard let contentId, let playerItem, playerItem.contentId == contentId else { return nil }
        return playerItem.title
    }

    /// A player published a new item.
    func playerPrepared(_ player: PlayerViewModel) {
        guard let coordinator, let watch = player.currentWatchDetail else {
            // Remember the open player so a session that arrives later
            // can use it instead of opening another.
            self.player = player
            return
        }
        self.player = player
        coordinator.target = player
        if let rate = coordinator.groupState?.rate { player.prismGroupRate = rate }
        if watch.contentId == expectedContentId, let title = expectedTitle {
            playerItem = (watch.contentId, title)
            expectedContentId = nil
            expectedTitle = nil
            if pendingMismatchNotice {
                pendingMismatchNotice = false
                showMismatchNotice(on: player)
            }
            return
        }
        if playerItem?.contentId == watch.contentId { return }
        // The viewer moved on here (Next Up, Play Now): the group follows.
        let duration = player.currentSelectedVersion?.duration
        let contentId = watch.contentId
        localTitlePendingContentId = contentId
        Task { @MainActor [weak self, weak player] in
            let title = await PrismTitleBuilder.title(for: watch, durationSeconds: duration)
            guard let self else { return }
            if self.localTitlePendingContentId == contentId { self.localTitlePendingContentId = nil }
            let deferred = self.deferredGroupTitle
            self.deferredGroupTitle = false
            guard let title, let player, self.coordinator != nil,
                  player.currentWatchDetail?.contentId == contentId else {
                // Nothing to share: follow the group's title after all.
                if deferred { self.coordinator?.titleLoadDeferred() }
                return
            }
            self.playerItem = (contentId, title)
            self.resolution = nil
            self.coordinator?.localIntent(.titleChanged(title, position: player.currentTime))
        }
    }

    /// The player reached its first picture: a pending state applies now.
    func playerStarted(_ player: PlayerViewModel) {
        guard player === self.player else { return }
        coordinator?.tick()
    }

    /// Closing the player leaves the session.
    func playerClosed(_ player: PlayerViewModel) {
        guard player === self.player else { return }
        if session != nil || phase != .idle {
            endSession(leaving: true)
        }
        self.player = nil
    }

    /// The viewer did something in the player that the group follows.
    func localIntent(_ intent: PrismLocalIntent, from player: PlayerViewModel) {
        guard let coordinator, player === self.player else { return }
        coordinator.localIntent(intent)
    }

    #if os(iOS)
    /// Picture in Picture's own play, pause and skip buttons drive the
    /// engine directly, so they're reported here.
    func pictureInPictureSetPlaying(_ playing: Bool) {
        guard let player else { return }
        localIntent(playing ? .play : .pause, from: player)
    }

    func pictureInPictureSkipped(by seconds: Double) {
        guard let player else { return }
        let end = player.duration > 0 ? player.duration : .greatestFiniteMagnitude
        localIntent(.seek(to: min(max(0, player.currentTime + seconds), end)), from: player)
    }
    #endif

    // MARK: - Versions

    /// Versions to offer during a session, when there is a choice.
    var switchableVersions: [PrismVersion] {
        guard isActive, let resolution, resolution.versions.count > 1 else { return [] }
        return resolution.versions
    }

    /// Plays another version of the group's title, at the group's position.
    func switchVersion(to version: PrismVersion) {
        guard let player, var resolution, let fileId = Int(version.id),
              let contentId = player.currentWatchDetail?.contentId else { return }
        resolution.version = version
        resolution.runtimeDifference = PrismContentResolver.runtimeDifference(
            local: version.durationSeconds, shared: playerItem?.title.durationSeconds ?? expectedTitle?.durationSeconds
        )
        self.resolution = resolution
        let groupPosition = coordinator?.groupState?.position(atSenderTime: PrismSyncCoordinator.systemClock())
        player.prismLoad(contentId: contentId, fileId: fileId, position: groupPosition ?? player.currentTime)
        // The reload starts playing; the group's play or pause, speed and
        // position apply again once it's ready.
        coordinator?.requestReapply()
    }

    private func showMismatchNotice(on player: PlayerViewModel) {
        guard let difference = resolution?.runtimeDifference else { return }
        let minutes = max(1, Int((difference / 60).rounded()))
        let message: String
        if switchableVersions.isEmpty {
            message = String(
                localized: "Your copy runs about \(minutes) min different from the group's, so it may be another cut.",
                comment: "Prism runtime mismatch notice; the argument is a number of minutes"
            )
        } else {
            #if os(tvOS)
            message = String(
                localized: "Your copy runs about \(minutes) min different from the group's. Change it in Video > Version.",
                comment: "Prism runtime mismatch notice on Apple TV; the argument is a number of minutes"
            )
            #else
            message = String(
                localized: "Your copy runs about \(minutes) min different from the group's. Change it in More > Version.",
                comment: "Prism runtime mismatch notice on iPhone and iPad; the argument is a number of minutes"
            )
            #endif
        }
        player.showNotice(
            title: String(localized: "Different Running Time", comment: "Prism notice title"),
            message: message, tone: .warning, duration: 8
        )
    }

    // MARK: - Alerts

    /// Shows a message: as a notice in the open player, so playback isn't
    /// interrupted, or as an alert when no player is open.
    private func report(_ alert: PrismAlert, retry: (() -> Void)? = nil) {
        if let player, !player.isDisposed, player.prismShowsNotices {
            // A notice offers no Try Again, so a session still waiting on
            // this is left rather than kept hanging.
            pendingRetry = nil
            if phase != .active { endSession(leaving: true) }
            player.showNotice(
                title: String(localized: alert.title), message: String(localized: alert.message),
                tone: .warning, duration: 6
            )
            return
        }
        if alert.canRetry, let retry {
            pendingRetry = retry
        } else {
            // Nothing to try again: a session waiting on this is left now.
            pendingRetry = nil
            if phase != .active, session != nil { endSession(leaving: true) }
        }
        self.alert = alert
    }

    /// Try Again on an alert.
    func retryAlert() {
        alert = nil
        let retry = pendingRetry
        pendingRetry = nil
        // After the alert has closed, so a new alert the retry raises isn't
        // taken for this one's dismissal.
        Task { @MainActor in retry?() }
    }

    /// OK on an alert. A session still waiting on it is left.
    func dismissAlert() {
        alert = nil
        let wasWaiting = pendingRetry != nil
        pendingRetry = nil
        if wasWaiting, phase != .active {
            endSession(leaving: true)
        }
    }
}
