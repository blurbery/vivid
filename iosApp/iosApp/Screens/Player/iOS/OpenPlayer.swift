#if os(iOS)
import Observation
import SwiftUI

/// The video found when Vivid comes back from the background, for deciding
/// whether Who's watching waits for it.
struct ReturningVideo: Equatable, Sendable {
    /// The full-screen player is up, or on its way back from Picture in
    /// Picture. False for a video playing only in the window.
    let isOnScreen: Bool
    /// Certainly playing right now. Anything in doubt counts as not playing.
    let isStillPlaying: Bool
}

/// Which full-screen player is on screen on iPhone and iPad, whichever
/// router presented it, so Who's watching can wait for the video in it (see
/// `TVSavedAccountStore.selectorWaitsForVideo`) and takes its place the
/// moment it closes.
@MainActor
@Observable
final class OpenPlayer {
    static let shared = OpenPlayer(accounts: { TVSavedAccountStore.shared })

    /// What a profile with a PIN was let back in to: this title, in this
    /// player, until it ends or fails.
    struct HeldVideo: Equatable {
        let player: ObjectIdentifier
        let contentID: String?
        let hasStopped: Bool
    }

    @ObservationIgnored private let accounts: @MainActor () -> TVSavedAccountStore
    @ObservationIgnored private weak var player: PlayerViewModel?
    /// Goes up as `player` changes, which observation can't see for a weak
    /// reference.
    private var changes = 0

    init(accounts: @escaping @MainActor () -> TVSavedAccountStore) {
        self.accounts = accounts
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
            && PictureInPictureCoordinator.shared.ownsEngagedSession(model))
    }

    private func videoClosed(continuingInWindow: Bool) {
        withoutAnimation { accounts().waitedForVideoClosed(continuingInWindow: continuingInWindow) }
    }

    /// The video open as Vivid comes back: the one on screen, otherwise one
    /// playing in the Picture in Picture window with its player closed.
    var returningVideo: ReturningVideo? {
        if let player, !player.isDisposed {
            return ReturningVideo(isOnScreen: true, isStillPlaying: player.isCertainlyPlaying)
        }
        guard let windowed = PictureInPictureCoordinator.shared.engagedOwner as? PlayerViewModel,
              !windowed.isDisposed else { return nil }
        return ReturningVideo(isOnScreen: false, isStillPlaying: windowed.isCertainlyPlaying)
    }

    // MARK: Links

    /// Links, Siri, widgets and notifications wait for Who's watching while
    /// it shows or waits for a video. One that arrives on the way back, before
    /// the time away is looked at, waits too when a video is open: it could
    /// otherwise take that video's place and be waited for itself.
    var linksWait: Bool {
        let accounts = accounts()
        return accounts.selectionIsPending || (accounts.timeAwayAsksAgain && returningVideo != nil)
    }

    // MARK: A profile with a PIN

    /// Nil unless Who's watching waits for the player on screen, or is behind
    /// a player brought back from Picture in Picture.
    var heldVideo: HeldVideo? {
        let accounts = accounts()
        guard accounts.selectorWaitsForVideo || accounts.selectorKeepsVideo else { return nil }
        _ = changes
        guard let player else { return nil }
        return HeldVideo(player: ObjectIdentifier(player), contentID: player.lastLoadRequest?.contentId,
                         hasStopped: player.hasReachedEndOfFile || player.error != nil)
    }

    /// The video a PIN waits for ended, failed or gave way to another. The
    /// viewer pausing it changes nothing here: they are already watching, and
    /// the next return from the background asks again.
    func heldVideoChanged(from old: HeldVideo?, to new: HeldVideo?) {
        guard let new, new.hasStopped || (old != nil && old != new) else { return }
        lockForPIN()
    }

    /// A call, Siri, an alarm or lost headphones stopped playback, rather
    /// than the viewer.
    func playbackHoldBegan() {
        guard heldVideo != nil else { return }
        lockForPIN()
    }

    private func lockForPIN() {
        let accounts = accounts()
        guard accounts.activeProfileMayHavePIN else { return }
        withoutAnimation { accounts.stopWaitingForVideo() }
    }

    /// The cover goes at once: sliding away, it would show the page under it.
    private func withoutAnimation(_ change: () -> Void) {
        var still = Transaction(animation: nil)
        still.disablesAnimations = true
        withTransaction(still, change)
    }
}

extension PlayerViewModel {
    /// Playing beyond doubt. False while loading, buffering or seeking, after
    /// an end or a failure, and while a call or lost headphones hold playback.
    var isCertainlyPlaying: Bool {
        !isDisposed && isPlaying && !vividPlaybackController.isPaused && isVividLoadEstablished
            && !isLoading && !isBuffering && !isNextUpTransitioning
            && !hasReachedEndOfFile && error == nil && !VividPlaybackHold.shared.isHeld
    }
}

/// The root's watch on Who's watching while it shows or is due: availability
/// checks pause, and a profile with a PIN stops waiting once its video ends,
/// fails, changes or is interrupted.
struct PendingSelectionModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .onChange(of: TVSavedAccountStore.shared.selectionIsPending) { _, pending in
                if pending { AvailabilityNotifications.shared.pause() }
            }
            .onChange(of: OpenPlayer.shared.heldVideo) { old, new in
                OpenPlayer.shared.heldVideoChanged(from: old, to: new)
            }
            .onReceive(NotificationCenter.default.publisher(for: VividPlaybackHold.holdBeganNotification)) { _ in
                OpenPlayer.shared.playbackHoldBegan()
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
