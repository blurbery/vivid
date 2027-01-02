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
        case serverError
    }

    let id = UUID()
    let kind: Kind

    var canRetry: Bool {
        switch kind {
        case .serverError: true
        case .notInLibrary: false
        }
    }

    var title: LocalizedStringResource {
        switch kind {
        case .notInLibrary: LocalizedStringResource("Not on Your Server", comment: "Prism alert title")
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
    /// A join waiting for the library, for the banner over Who's Watching
    /// or sign-in. Nil otherwise.
    private(set) var pendingJoin: PrismPendingJoin?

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
    /// Tries left at finding the group's next title after the server failed.
    @ObservationIgnored private var titleRetriesLeft = PrismCenter.titleRetryLimit
    @ObservationIgnored private var startWatchdog: Task<Void, Never>?
    /// The session is an invitation being looked up or waiting for the library,
    /// not one the open player is in.
    @ObservationIgnored private var invitationWaits = false
    /// Changes whenever a session starts or ends, so work begun for one
    /// session (a title being worked out, say) can't touch the next.
    @ObservationIgnored private var sessionGeneration = 0
    /// The session an alert waits on, so closing it can't leave another.
    @ObservationIgnored private var alertGeneration = 0
    /// Each Watch with Prism press, so a slow activation or sheet from an
    /// earlier press can't act after the player closed or a newer press.
    @ObservationIgnored private var startAttempt = UUID()
    @ObservationIgnored private var sharingTask: Task<Void, Never>?
    @ObservationIgnored private var lockWaitTask: Task<Void, Never>?
    #if os(iOS)
    @ObservationIgnored private weak var presentedAlert: UIAlertController?
    #endif

    /// How often a group title the server couldn't be asked about is tried
    /// again, and how long apart.
    static let titleRetryLimit = 3
    static let titleRetryDelay: Duration = .seconds(15)
    /// How long a started activation waits for its session before Watch
    /// with Prism can be pressed again.
    static let startTimeout: Duration = .seconds(20)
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
        // Not ready yet (still starting, Who's Watching or a PIN in front of
        // the library, or nobody signed in): the join waits, and carries on
        // by itself once the library can be used.
        guard libraryReadiness(toJoin: true) == .ready else {
            waitForLibrary(then: incoming)
            return
        }
        phase = .joining
        // Not the open player's while its title is looked up either: coming
        // back to Vivid can close that player before the answer.
        invitationWaits = true
        let viewer = LibraryOwner.now
        resolveTask?.cancel()
        resolveTask = Task { @MainActor [weak self] in
            let outcome = await PrismContentResolver(lookup: PrismServerLookup()).resolve(title)
            guard let self, !Task.isCancelled, self.session === incoming else { return }
            if case .invalidated = incoming.state {
                self.endSession(leaving: false)
                return
            }
            // Who's Watching or a PIN may have come up while looking: the
            // join waits for it, then looks again.
            if self.libraryReadiness(toJoin: true) != .ready {
                self.waitForLibrary(then: incoming)
                return
            }
            // Or someone else has been chosen since, and what was found is in
            // the library of whoever was watching before.
            if LibraryOwner.now != viewer {
                self.joinIncoming(incoming)
                return
            }
            self.invitationWaits = false
            switch outcome {
            case .found(let resolution):
                self.resolution = resolution
                self.startCoordinator(on: incoming, mayStartGroup: false)
                self.open(resolution, as: title, at: nil)
            case .notInLibrary:
                self.endSession(leaving: true)
                self.report(PrismAlert(kind: .notInLibrary(title.displayName)))
            case .unavailable(.serverError):
                self.phase = .idle
                self.report(PrismAlert(kind: .serverError)) { [weak self] in
                    guard let self, self.session === incoming else { return }
                    self.joinIncoming(incoming)
                }
            case .unavailable:
                self.waitForLibrary(then: incoming)
            }
        }
    }

    /// Whose library a title is looked up in.
    private struct LibraryOwner: Equatable {
        let account: String?
        let server: String?
        let profile: String?

        @MainActor static var now: Self {
            .init(account: TVSavedAccountStore.shared.activeID, server: ServerRegistry.shared.activeServerId, profile: AuthService.shared.profileId)
        }
    }

    /// How long a join waits for the library before giving up.
    static let libraryWaitLimit: Duration = .seconds(15 * 60)

    /// Keeps a join pending until the library can be used, showing the
    /// banner that says what's needed (choosing a profile, or signing in),
    /// then joins. Nothing covers Who's Watching or sign-in meanwhile.
    private func waitForLibrary(then incoming: GroupSession<PrismActivity>) {
        phase = .joining
        invitationWaits = true
        pendingJoin = PrismPendingJoin(readiness: libraryReadiness(toJoin: true))
        resolveTask?.cancel()
        resolveTask = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            var deadline = clock.now + Self.libraryWaitLimit
            while clock.now < deadline {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled, self.session === incoming else { return }
                if case .invalidated = incoming.state {
                    self.endSession(leaving: false)
                    return
                }
                let readiness = self.libraryReadiness(toJoin: true)
                self.pendingJoin = PrismPendingJoin(readiness: readiness)
                let accounts = TVSavedAccountStore.shared
                if accounts.selectionIsPending, !accounts.showsSelector {
                    // Nobody can choose until the open video closes.
                    deadline = clock.now + Self.libraryWaitLimit
                }
                if readiness == .ready {
                    self.invitationWaits = false
                    self.pendingJoin = nil
                    self.joinIncoming(incoming)
                    return
                }
            }
            guard let self, !Task.isCancelled, self.session === incoming else { return }
            // Nobody unlocked or signed in for a long while: leave quietly.
            self.endSession(leaving: true)
        }
    }

    /// Whether the library can be used now, from the app's current state. A
    /// new join also waits while Who's watching is due, after the open video or
    /// on the way back to Vivid.
    /// A group already in that player can still move to its next title there.
    private func libraryReadiness(toJoin: Bool = false) -> PrismLibraryReadiness {
        let accounts = TVSavedAccountStore.shared
        return PrismLibraryReadiness.evaluate(
            authState: router?.authState,
            accountsBusy: TVSavedAccountStore.shared.busy,
            showsSelector: toJoin ? accounts.linksWait : accounts.showsSelector,
            requiresSelectionAfterBackground: ProfileLaunchPreferences.shared.requiresSelectionAfterBackground(),
            isLoggedIn: AuthService.shared.isLoggedIn,
            hasProfile: AuthService.shared.hasProfile
        )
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
        sessionGeneration += 1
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
        // A file is asked for only when the versions are different cuts;
        // otherwise the viewer's quality choice picks among them as usual.
        let fileId = resolution.pinsVersion ? resolution.version.flatMap { Int($0.id) } : nil
        if let player, !player.isDisposed,
           !player.acceptsPrismFile(contentId: resolution.item.itemID, fileId: fileId) {
            // Leave the incompatible group without replacing the local stream.
            leave()
            return
        }
        expectedContentId = resolution.item.itemID
        expectedTitle = title
        pendingMismatchNotice = resolution.hasRuntimeMismatch
        if let player, !player.isDisposed, player.currentWatchDetail?.contentId == resolution.item.itemID,
           fileId == nil || player.currentSelectedVersion?.fileId == fileId,
           // An intro can't be synchronised, so the group's title loads over it.
           !player.isPlayingCinemaIntro {
            // Already playing it (rejoining, say): no reload, the group's
            // state just applies.
            playerItem = (resolution.item.itemID, title)
            expectedContentId = nil
            expectedTitle = nil
            if pendingMismatchNotice {
                pendingMismatchNotice = false
                showMismatchNotice(on: player)
            }
            coordinator?.target = player
            coordinator?.requestReapply()
            return
        }
        // Without the group's position yet, the title opens from its start
        // rather than this viewer's own resume point, and moves to the
        // group's position as soon as the state arrives.
        if let player, !player.isDisposed {
            player.prismLoad(contentId: resolution.item.itemID, fileId: fileId, position: position)
        } else {
            router?.presentPlayer(
                contentId: resolution.item.itemID, fileId: fileId,
                startFromBeginning: position == nil, resumePosition: position,
                // The group's title, not a start the viewer made here, so it
                // opens paused while playback is held.
                viewerStart: nil
            )
        }
    }

    /// Whether a PIN that let only the open title carry on locks instead of
    /// following the group to `title`. The open title itself, reloading for
    /// a version change, isn't another one.
    private func locksInstead(of title: PrismTitle) -> Bool {
        guard let player else { return false }
        if groupTitle(forContentId: player.lastLoadRequest?.contentId)?.isSameContent(as: title) == true { return false }
        return player.locksInsteadOfAnotherTitle()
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
        // A locked library looks nothing up and changes nothing; once it is
        // unlocked the group's title is asked for again.
        guard libraryReadiness() == .ready else {
            retryGroupTitleWhenReady()
            return
        }
        let generation = sessionGeneration
        resolveTask?.cancel()
        resolveTask = Task { @MainActor [weak self] in
            // A title a PIN won't let follow the open one isn't looked up,
            // since a notice could name it.
            if self?.locksInstead(of: title) == true { return }
            let outcome = await PrismContentResolver(lookup: PrismServerLookup()).resolve(title)
            guard let self, !Task.isCancelled, self.session != nil, self.sessionGeneration == generation else { return }
            // The group may have moved on (or back) while this looked, or the
            // library been locked: only a title still wanted is opened.
            guard let group = self.coordinator?.groupState, group.title.isSameContent(as: title),
                  self.localTitlePendingContentId == nil else { return }
            guard self.libraryReadiness() == .ready else {
                self.retryGroupTitleWhenReady()
                return
            }
            // Coming back to Vivid can have made it due while this looked.
            if self.locksInstead(of: title) { return }
            switch outcome {
            case .found(let resolution):
                self.titleRetriesLeft = Self.titleRetryLimit
                self.resolution = resolution
                self.open(resolution, as: title, at: group.position(atSenderTime: PrismSyncCoordinator.systemClock()))
            case .notInLibrary:
                self.player?.showNotice(
                    title: String(localized: "Not on Your Server", comment: "Prism notice title"),
                    message: String(localized: "\(title.displayName) isn't on your server, so it can't play here.",
                                    comment: "Prism notice; the argument is a movie or episode name"),
                    tone: .warning, duration: 6
                )
            case .unavailable:
                // The server failing is usually brief: the title is asked
                // for again a few times, with the notice shown only once.
                if self.titleRetriesLeft == Self.titleRetryLimit {
                    self.player?.showNotice(
                        title: String(localized: "Couldn't Reach Your Server", comment: "Prism notice title"),
                        message: String(localized: "Prism couldn't find the group's next title on your server.",
                                        comment: "Prism notice"),
                        tone: .warning, duration: 6
                    )
                }
                guard self.titleRetriesLeft > 0 else { return }
                self.titleRetriesLeft -= 1
                try? await Task.sleep(for: Self.titleRetryDelay)
                guard !Task.isCancelled, self.session != nil else { return }
                self.coordinator?.titleLoadDeferred()
                self.coordinator?.tick()
            }
        }
    }

    /// After the library is unlocked again, asks the engine for the group's
    /// title once more, so an episode change made while locked still lands.
    private func retryGroupTitleWhenReady() {
        guard lockWaitTask == nil else { return }
        let generation = sessionGeneration
        lockWaitTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.sessionGeneration == generation, self.session != nil else { return }
                if self.libraryReadiness() == .ready {
                    self.lockWaitTask = nil
                    self.coordinator?.titleLoadDeferred()
                    self.coordinator?.tick()
                    return
                }
            }
        }
    }

    // MARK: - Starting a session

    /// Watch with Prism: shares the playing title over SharePlay.
    func startWatching(from player: PlayerViewModel) {
        // Nobody else's server has a recording from this one.
        guard phase == .idle, !player.isDisposed, !player.isPlayingRecording, let watch = player.currentWatchDetail else { return }
        // A cinema intro isn't the title: there is nothing to share yet.
        guard !player.isPlayingCinemaIntro else {
            player.showNotice(
                title: String(localized: "Not Yet", comment: "Prism notice title: Watch with Prism pressed while a cinema intro plays before a movie"),
                message: String(localized: "You can start Prism once the movie begins.",
                                comment: "Prism notice: Watch with Prism pressed while a trailer or pre-roll plays before a movie"),
                tone: .info, duration: 5
            )
            return
        }
        phase = .starting
        let attempt = UUID()
        startAttempt = attempt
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
            self.resolution = Self.localResolution(for: watch, selected: player.currentSelectedVersion)
            await self.activate(PrismActivity(title: title), from: player, attempt: attempt)
        }
    }

    /// True while this press is still the one in charge.
    private func isCurrent(_ attempt: UUID) -> Bool {
        !Task.isCancelled && startAttempt == attempt && phase == .starting
    }

    private func activate(_ activity: PrismActivity, from player: PlayerViewModel, attempt: UUID) async {
        locallyStartedSessionID = activity.sessionID
        let eligible = groupStateObserver.isEligibleForGroupSession
        if !eligible {
            #if os(iOS)
            presentSharingController(for: activity, attempt: attempt)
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
        let preparation = await activity.prepareForActivation()
        guard isCurrent(attempt) else { return }
        switch preparation {
        case .activationPreferred:
            do {
                let activated = try await activity.activate()
                guard startAttempt == attempt else { return }
                if activated {
                    armStartWatchdog()
                } else {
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

    /// A started activation that never brings its session (the people
    /// asked never answer, say) mustn't leave Watch with Prism disabled.
    private func armStartWatchdog() {
        startWatchdog?.cancel()
        startWatchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.startTimeout)
            guard let self, !Task.isCancelled, self.phase == .starting, self.session == nil else { return }
            self.locallyStartedSessionID = nil
            self.phase = .idle
        }
    }

    #if os(iOS)
    /// Without a FaceTime call, Apple's sheet lets the viewer pick people
    /// to watch with.
    private func presentSharingController(for activity: PrismActivity, attempt: UUID) {
        guard let controller = try? GroupActivitySharingController(activity) else {
            locallyStartedSessionID = nil
            phase = .idle
            return
        }
        sharingTask?.cancel()
        sharingTask = Task { @MainActor [weak self] in
            // The More popover that started this may still be closing, and
            // UIKit won't present over a dismissal in progress.
            var presenter = Self.topViewController()
            for _ in 0..<20 where presenter?.presentedViewController != nil {
                try? await Task.sleep(for: .milliseconds(50))
                presenter = Self.topViewController()
            }
            guard let self, self.isCurrent(attempt) else { return }
            guard let presenter, presenter.presentedViewController == nil else {
                self.locallyStartedSessionID = nil
                if self.phase == .starting { self.phase = .idle }
                return
            }
            presenter.present(controller, animated: true)
            let result = await controller.result
            guard self.startAttempt == attempt else { return }
            if case .success = result {
                self.armStartWatchdog()
                return
            }
            self.locallyStartedSessionID = nil
            if self.phase == .starting { self.phase = .idle }
        }
    }

    static func topViewController() -> UIViewController? {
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
        startWatchdog?.cancel()
        startWatchdog = nil
        sharingTask?.cancel()
        sharingTask = nil
        lockWaitTask?.cancel()
        lockWaitTask = nil
        pendingJoin = nil
        invitationWaits = false
        #if DEBUG
        debugHasSession = false
        #endif
        startAttempt = UUID()
        titleRetriesLeft = Self.titleRetryLimit
        sessionGeneration += 1
        // An alert still waiting on this session goes with it.
        alert = nil
        pendingRetry = nil
        #if os(iOS)
        presentedAlert?.dismiss(animated: true)
        presentedAlert = nil
        #endif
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

    /// A call can end while the group title is being prepared, before the
    /// engine even sees the load. Only the current group's Play is held.
    func holdsAutoplay(for player: PlayerViewModel, contentId: String?) -> Bool {
        guard self.player === player, let coordinator, coordinator.groupPlayHeld,
              let group = coordinator.groupState, group.isPlaying,
              let title = groupTitle(forContentId: contentId) else { return false }
        return group.title.isSameContent(as: title)
    }

    /// A player published a new item.
    func playerPrepared(_ player: PlayerViewModel, start: VividPlaybackController.PendingStart) {
        guard let coordinator, let watch = player.currentWatchDetail else {
            // Remember the open player so a session that arrives later
            // can use it instead of opening another.
            self.player = player
            self.coordinator?.target = player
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
        let generation = sessionGeneration
        Task { @MainActor [weak self, weak player] in
            let title = await PrismTitleBuilder.title(for: watch, durationSeconds: duration)
            // Only the session and player that started this may use it.
            guard let self, self.sessionGeneration == generation, player === self.player else { return }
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
            self.resolution = Self.localResolution(for: watch, selected: player.currentSelectedVersion)
            // A call may have come and gone during preparation or the title
            // lookup. Only a later Play can replace the load's original start.
            let origin = player.vividPlaybackController.resolvedStart(start)
            self.coordinator?.localIntent(.titleChanged(
                title, position: player.currentTime, permitsPlay: VividPlaybackHold.shared.permitsPlay(origin)
            ))
        }
    }

    /// The player reached its first picture: a pending state applies now.
    /// Every new load starts playing, and a reload (a seek outside the
    /// loaded stream, a quality or track change) may come back playing while
    /// the group is paused, so the group's state is applied again. A load
    /// that opened paused because playback is held stays paused: the group's
    /// Play isn't applied to a held player.
    func playerStarted(_ player: PlayerViewModel) {
        guard player === self.player else { return }
        coordinator?.requestReapply()
    }

    #if DEBUG
    /// For XCTest, which can't hold a SharePlay session: runs `coordinator`
    /// against `player` as a session would, with `title` as the group title
    /// the player shows. Passing nil ends it.
    func attachForTesting(_ coordinator: PrismSyncCoordinator?, player: PlayerViewModel?, title: PrismTitle?) {
        self.coordinator = coordinator
        self.player = player
        coordinator?.target = player
        if let contentId = player?.currentWatchDetail?.contentId, let title {
            playerItem = (contentId, title)
        } else {
            playerItem = nil
        }
    }
    #endif

    #if DEBUG
    /// For XCTest: a session is joining while `player` is open, as an
    /// invitation waiting for the library or as the player's own. No player
    /// ends it.
    func debugJoining(waitsForLibrary: Bool, player: PlayerViewModel?) {
        self.player = player
        phase = player == nil ? .idle : .joining
        invitationWaits = waitsForLibrary
        debugHasSession = player != nil
    }
    @ObservationIgnored private var debugHasSession = false
    #endif

    private var hasSession: Bool {
        #if DEBUG
        if debugHasSession { return true }
        #endif
        return session != nil
    }

    /// An invitation still waiting to join isn't the open player's, so it goes
    /// on waiting whatever that player does. Who's watching closes the player
    /// on Apple TV.
    private var sessionIsThePlayers: Bool { !invitationWaits }

    /// Closing the player leaves its session.
    func playerClosed(_ player: PlayerViewModel) {
        guard player === self.player else { return }
        if sessionIsThePlayers, session != nil || phase != .idle {
            endSession(leaving: true)
        }
        self.player = nil
    }

    /// The Sleep Timer paused this device for the night (or at the end of
    /// the episode): it leaves the session, so the group's next action or
    /// episode can't start it playing again. Everyone else watches on.
    func sleepTimerStopped(_ player: PlayerViewModel) {
        guard player === self.player, sessionIsThePlayers, hasSession else { return }
        endSession(leaving: true)
    }

    /// The viewer did something in the player that the group follows.
    func localIntent(_ intent: PrismLocalIntent, from player: PlayerViewModel) {
        guard let coordinator, player === self.player else { return }
        coordinator.localIntent(intent)
    }

    #if os(iOS)
    /// The window reports Play and Pause here. Its skips go through
    /// commitSeek, which reports the accepted source position to Prism.
    func pictureInPictureSetPlaying(_ playing: Bool) {
        guard let player else { return }
        localIntent(playing ? .play : .pause, from: player)
    }
    #endif

    // MARK: - Versions

    /// The versions of a title this device chose itself (it started the
    /// session, or moved on to the next episode), so its Version row works
    /// like everyone else's.
    static func localResolution(for watch: WatchDetail, selected: FileVersion?) -> PrismResolution {
        let kind: PrismCandidate.Kind = watch.type.lowercased() == "episode" ? .episode : .movie
        let item = PrismCandidate(
            itemID: watch.contentId, kind: kind, title: watch.title, seriesTitle: watch.seriesTitle,
            year: watch.year, seasonNumber: watch.seasonNumber, episodeNumber: watch.episodeNumber,
            durationSeconds: selected?.duration
        )
        let versions = watch.versions.map(PrismServerLookup.version(from:))
        let chosen = selected.map(PrismServerLookup.version(from:)) ?? versions.first
        return PrismResolution(
            item: item, series: nil, matchedBy: .title, version: chosen, versions: versions, runtimeDifference: nil
        )
    }

    /// Versions to offer during a session, when there is a choice.
    var switchableVersions: [PrismVersion] {
        // Only for the title the player shows: while another loads, the
        // versions listed would belong to a different item.
        guard isActive, let resolution, resolution.versions.count > 1,
              let player, player.canSwitchPrismVersion(for: resolution.item.itemID),
              player.currentWatchDetail?.contentId == resolution.item.itemID
        else { return [] }
        return resolution.versions
    }

    /// Plays another version of the group's title, at the group's position.
    @discardableResult
    func switchVersion(to version: PrismVersion) -> Bool {
        guard let player, var resolution, let fileId = Int(version.id),
              player.canSwitchPrismVersion(for: resolution.item.itemID),
              resolution.versions.contains(version),
              player.currentWatchDetail?.contentId == resolution.item.itemID else { return false }
        let contentId = resolution.item.itemID
        resolution.version = version
        resolution.runtimeDifference = PrismContentResolver.runtimeDifference(
            local: version.durationSeconds, shared: playerItem?.title.durationSeconds ?? expectedTitle?.durationSeconds
        )
        self.resolution = resolution
        let groupPosition = coordinator?.groupState?.position(atSenderTime: PrismSyncCoordinator.systemClock())
        player.prismLoad(contentId: contentId, fileId: fileId, position: groupPosition ?? player.currentTime)
        // The reload starts playing, unless playback is held; the group's
        // play or pause, speed and position apply again once it's ready.
        coordinator?.requestReapply()
        return true
    }

    private func showMismatchNotice(on player: PlayerViewModel) {
        guard let difference = resolution?.runtimeDifference else { return }
        guard difference.isFinite, difference < 86_400 else { return }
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
        alertGeneration = sessionGeneration
        if alert.canRetry, let retry {
            pendingRetry = retry
        } else {
            // Nothing to try again: a session waiting on this is left now.
            pendingRetry = nil
            if phase != .active, session != nil { endSession(leaving: true) }
        }
        #if os(iOS)
        // A detail page's sheet would hide an alert on the app's root view,
        // so it is shown over whatever is on top.
        if presentOverTop(alert) { return }
        #endif
        self.alert = alert
    }

    #if os(iOS)
    private func presentOverTop(_ alert: PrismAlert) -> Bool {
        guard let presenter = Self.topViewController(), presenter.presentedViewController == nil else { return false }
        let controller = UIAlertController(
            title: String(localized: alert.title), message: String(localized: alert.message), preferredStyle: .alert
        )
        if alert.canRetry, pendingRetry != nil {
            controller.addAction(UIAlertAction(title: String(localized: "Try Again"), style: .default) { [weak self] _ in
                MainActor.assumeIsolated { self?.retryAlert() }
            })
        }
        controller.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissAlert() }
        })
        presenter.present(controller, animated: true)
        presentedAlert = controller
        return true
    }
    #endif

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
        // Only the session the alert was about is left.
        if wasWaiting, phase != .active, alertGeneration == sessionGeneration {
            endSession(leaving: true)
        }
    }

    /// The alert went off screen. Its button (Try Again or OK) decides what
    /// happens next; Apple TV's alert closes before running it.
    func alertClosed() {
        alert = nil
    }
}
