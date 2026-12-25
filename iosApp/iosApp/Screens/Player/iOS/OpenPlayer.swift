#if os(iOS)
import Observation
import SwiftUI

/// The video found when Vivid comes back from the background, for deciding
/// whether Who's watching waits for it.
struct ReturningVideo: Equatable, Sendable {
    /// The full-screen player is up, or on its way back from Picture in
    /// Picture. False for a video playing only in the window.
    let isOnScreen: Bool
    /// Playing right now. Anything in doubt counts as not playing.
    let isStillPlaying: Bool
}

/// What coming back made of the open video.
enum ReturnOutcome: Equatable, Sendable {
    /// Nothing is due, or there is no video.
    case unchanged
    /// It carries on while Who's watching is due or shows.
    case carriesOn
    /// A PIN doesn't let it.
    case refused
}

/// Which full-screen player is on screen on iPhone and iPad, whichever
/// router presented it, so Who's watching can wait for the video in it (see
/// `TVSavedAccountStore.selectorWaitsForVideo`) and takes its place the
/// moment it closes.
@MainActor
@Observable
final class OpenPlayer {
    static let shared = OpenPlayer(
        accounts: { TVSavedAccountStore.shared },
        window: { PictureInPictureCoordinator.shared.engagedOwner as? PlayerViewModel }
    )

    @ObservationIgnored private let accounts: @MainActor () -> TVSavedAccountStore
    /// The player whose video is in the Picture in Picture window.
    @ObservationIgnored private let window: @MainActor () -> PlayerViewModel?
    @ObservationIgnored private weak var player: PlayerViewModel?
    /// Goes up as `player` changes, which observation can't see for a weak
    /// reference.
    private var changes = 0
    /// Goes up when sheets and popovers over the player have to close.
    private(set) var panelCloses = 0

    init(accounts: @escaping @MainActor () -> TVSavedAccountStore,
         window: @escaping @MainActor () -> PlayerViewModel? = { nil }) {
        self.accounts = accounts
        self.window = window
    }

    // MARK: The player on screen

    /// A player's cover mounted, or is being brought back for Picture in
    /// Picture. One replacing the player Who's watching waits for is another
    /// video, so the wait is over.
    func arrived(_ model: PlayerViewModel) {
        guard player !== model else { return }
        let replaced = player
        player = model
        changes &+= 1
        if replaced != nil { videoClosed(continuingInWindow: false) }
    }

    /// The player closed, or left the screen for Picture in Picture. Runs
    /// before its cover goes, so Who's watching is what the cover uncovers.
    func left(_ model: PlayerViewModel) {
        guard player === model else { return }
        player = nil
        changes &+= 1
        videoClosed(continuingInWindow: !model.isDisposed
            && window() === model)
    }

    private func videoClosed(continuingInWindow: Bool) {
        Self.withoutAnimation { accounts().waitedForVideoClosed(continuingInWindow: continuingInWindow) }
    }

    /// A full-screen player is up, whichever router presented it.
    var isOnScreen: Bool {
        _ = changes
        return player.map { !$0.isDisposed } ?? false
    }

    /// The video open as Vivid comes back: the one on screen, otherwise one
    /// playing in the Picture in Picture window with its player closed.
    var returningVideo: ReturningVideo? {
        if let player, !player.isDisposed {
            return ReturningVideo(isOnScreen: true, isStillPlaying: player.isStillPlaying)
        }
        guard let windowed = window(), !windowed.isDisposed else { return nil }
        return ReturningVideo(isOnScreen: false, isStillPlaying: windowed.isStillPlaying)
    }

    /// Vivid came back to the front. A video a PIN doesn't let carry on ends
    /// here, with its progress saved, so nothing is left to press Play on.
    func cameToForeground() {
        let video = player ?? window()
        switch accounts().enteredForeground(video: returningVideo) {
        case .unchanged: break
        case .carriesOn: if let video, accounts().activeProfileMayHavePIN { leaveOnlyTheTitle(in: video) }
        case .refused: video?.cleanup()
        }
    }

    // MARK: Links

    /// Links, Siri, widgets and notifications wait for Who's watching while
    /// it shows or waits for a video. One that arrives on the way back, before
    /// the time away is looked at, waits too: choosing a profile would close
    /// what it opened, and it could take an open video's place and be waited
    /// for itself.
    var linksWait: Bool { accounts().linksWait }

    // MARK: A profile with a PIN

    // Only a PIN has something to protect. Without one, Who's watching just
    // waits, and the open player keeps everything it does.

    /// The video that carries on while Who's watching is due or showing, on
    /// screen or only in the window.
    private var heldVideo: PlayerViewModel? {
        let accounts = accounts()
        guard accounts.selectorWaitsForVideo || accounts.selectorKeepsVideo else { return nil }
        _ = changes
        return player ?? (accounts.selectorKeepsVideo ? window() : nil)
    }

    /// Whether a PIN let only this player's title carry on.
    func pinGuards(_ model: PlayerViewModel) -> Bool {
        heldVideo === model && accounts().activeProfileMayHavePIN
    }

    /// Whether a PIN guards the held video. Nil with none held.
    var heldVideoHasPIN: Bool? {
        heldVideo == nil ? nil : accounts().activeProfileMayHavePIN
    }

    /// iCloud can bring a PIN while the video is open, and it's judged again.
    func heldVideoPINChanged(from old: Bool?, to new: Bool?) {
        guard old == false, new == true, let video = heldVideo else { return }
        if video.isStillPlaying { leaveOnlyTheTitle(in: video) } else { lock(video) }
    }

    /// Closes what was open over a title a PIN lets carry on: popovers,
    /// sheets, and a Next Up prompt with its countdown.
    private func leaveOnlyTheTitle(in model: PlayerViewModel) {
        panelCloses &+= 1
        Self.withoutAnimation { model.keepNextUpAwayUntilTheEnd() }
    }

    /// The held video failed or reached its end.
    var heldVideoStopped: Bool {
        heldVideo.map { $0.error != nil || $0.hasReachedEndOfFile } ?? false
    }

    /// Something other than the viewer stopped it: a failure, a call, Siri,
    /// an alarm or lost headphones. The viewer's own pause changes nothing:
    /// they are already watching, and the next return judges it.
    func heldVideoWasStopped() {
        guard let video = heldVideo, pinGuards(video) else { return }
        lock(video)
    }

    /// Asked before anything in the player shows or starts another title.
    /// True when a PIN let only this one carry on: the session has then ended
    /// and Who's watching has its place.
    func locksInsteadOfAnotherTitle(in model: PlayerViewModel) -> Bool {
        guard pinGuards(model) else { return false }
        lock(model)
        return true
    }

    /// Who's watching first, so the cover uncovers it. The cleanup saves
    /// progress, closes the window and leaves the player unable to start
    /// anything.
    private func lock(_ model: PlayerViewModel) {
        Self.withoutAnimation { accounts().stopWaitingForVideo() }
        model.cleanup()
    }

    /// Covers and sheets go at once: sliding away, they would show the page
    /// or the titles under or in them.
    static func withoutAnimation(_ change: () -> Void) {
        var still = Transaction(animation: nil)
        still.disablesAnimations = true
        withTransaction(still, change)
    }
}

extension PlayerViewModel {
    /// Playing for a PIN: the load that started is the one open, with play
    /// asked for and nothing holding, ending, failing or replacing it. A
    /// rebuffer or a seek landing is still playing, and so is an episode with
    /// Next Up open over it before its end. Anything in doubt isn't.
    var isStillPlaying: Bool {
        let controller = vividPlaybackController!
        guard !isDisposed, isVividLoadEstablished, startedVividLoadEpoch == activeVividLoadEpoch,
              !freshLoadOwnsFailureHandling, protocolV3ReplanTask == nil, !mediaServicesRebuildPending,
              !hasReachedEndOfFile, error == nil, !nextUpScreenVideoEnded, !isNextUpTransitioning,
              !VividPlaybackHold.shared.isHeld else { return false }
        // An AirPlay receiver's own remote plays and pauses without changing
        // the intent. Leaving with Background Playback off can pause the
        // engine alone, so the intent isn't enough either.
        return (controller.isAirPlayHandOffEngaged || controller.shouldPlayWhenReady)
            && (!controller.isPaused || controller.isSeeking
                // A seek that lands while buffering leaves the engine's state
                // at seeking. Its phase says rebuffering only for an opened
                // file asked to play.
                || controller.engine.playbackPhase == .rebuffering)
    }
}

/// The root's watch on Who's watching while it shows or is due: availability
/// checks pause, and a video a PIN let carry on is judged again when it stops
/// or the PIN itself changes.
struct PendingSelectionModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .onChange(of: TVSavedAccountStore.shared.selectionIsPending) { _, pending in
                if pending { AvailabilityNotifications.shared.pause() }
            }
            .onChange(of: OpenPlayer.shared.heldVideoStopped) { _, stopped in
                if stopped { OpenPlayer.shared.heldVideoWasStopped() }
            }
            .onChange(of: OpenPlayer.shared.heldVideoHasPIN) { old, new in
                OpenPlayer.shared.heldVideoPINChanged(from: old, to: new)
            }
            .onReceive(NotificationCenter.default.publisher(for: VividPlaybackHold.holdBeganNotification)) { _ in
                OpenPlayer.shared.heldVideoWasStopped()
            }
    }
}

/// Lets Picture in Picture bring its player back over Who's watching, when
/// the video was allowed to carry on past it. Closing that player shows
/// Who's watching again. Only a restored player opens here.
struct PlayerOverSelectorModifier: ViewModifier {
    let router: AppRouter

    func body(content: Content) -> some View {
        content.background {
            if TVSavedAccountStore.shared.selectorKeepsVideo {
                Color.clear.modifier(PlayerPresentationModifier(router: router, isOverSelector: true))
            }
        }
    }
}
#endif
