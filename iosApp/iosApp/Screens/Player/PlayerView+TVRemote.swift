#if os(tvOS)
import SwiftUI

/// The Siri Remote on Apple TV: when the press-capture view owns it, and
/// what the arrows, Select, Play/Pause and Menu do.
extension PlayerView {
    // MARK: Apple TV remote

    /// Whether the press-capture view owns the Siri Remote. It needs the
    /// item to have loaded and the HUD to be closed, and then either the
    /// transport bar hidden with no intro or credits skip button showing, or
    /// a hold-to-seek session in progress (whatever those show).
    ///
    /// Outside seek mode, tapping left or right skips, down opens the player
    /// menu, up shows the transport bar, Select pauses into the timeline, and
    /// holding left or right starts seeking. In seek mode, left and right
    /// step the rate along its ladder, Select commits and Menu cancels; up,
    /// down and holds do nothing.
    ///
    /// Never while the HUD is up: the capture view and the HUD's focus graph
    /// would both own the same presses (docs/apple-tv-focus.md), and the
    /// capture view's Down would switch the HUD tab under the viewer.
    var remoteCaptureIsActive: Bool {
        let seeking = player.isHoldSeeking
        let skipButtonShowing = player.showIntroSkip || player.showCreditsSkip || player.showCinemaIntroSkip
        return !player.isLoading
            && !player.isHUDPresented
            && (!skipButtonShowing || seeking)
            && (!player.showControls || seeking)
    }

    /// `isLoading` is also true during a Protocol V3 replan, including track
    /// or quality changes made from the HUD itself. Unmounting then would
    /// throw away the HUD's @State and @FocusState mid-press and put focus
    /// back on a reset tab, so the HUD stays mounted through a replan. A
    /// replacement load closes the HUD in `resetPublishedLoadState`, so cold
    /// starts and item changes still unmount it.
    var mountsTransportControls: Bool {
        (!player.isLoading || player.isHUDPresented) && !player.isHoldSeeking
    }

    /// Live's picture is on its way back to its page, which has the remote
    /// again once it has moved. A press until then does nothing.
    private var isLeavingFullScreen: Bool { live?.playback.phase == .returning }

    func handleArrowTap(_ direction: TVPressCaptureView.ArrowDirection) {
        if isLeavingFullScreen { return }
        if player.isHoldSeeking {
            switch direction {
            case .left: player.adjustHoldSeekRate(delta: -1)
            case .right: player.adjustHoldSeekRate(delta: +1)
            case .up, .down: break
            }
            return
        }
        switch direction {
        case .left: player.skipBackward()
        case .right: player.skipForward()
        case .down: player.openSettingsHUD()
        case .up: player.revealControls()
        }
    }

    /// Only left and right start seeking. Holding up or down is ignored, so
    /// a hold can't begin by accident in the middle of skipping.
    func handleArrowHold(_ direction: TVPressCaptureView.ArrowDirection) {
        if isLeavingFullScreen { return }
        switch direction {
        case .left: player.beginHoldSeek(forward: false)
        case .right: player.beginHoldSeek(forward: true)
        case .up, .down: break
        }
    }

    func handleSelectPress() {
        if isLeavingFullScreen { return }
        if player.isHoldSeeking {
            player.commitHoldSeek()
        } else if player.isPlaying {
            touchMayToggleReadout = false
            hidePeek(immediately: true)
            let request = TVTimelineSelectionRequest(holdGeneration: VividPlaybackHold.shared.generation)
            player.pauseForTimelineSelection()
            timelineFocusRequest = request
        } else {
            player.revealControls()
        }
    }

    func handlePlayPausePress() {
        if player.showNextUpScreen {
            player.playNextEpisodeNow()
        } else {
            player.togglePlayPause()
        }
    }

    /// Menu steps back one layer per press: a seek session, then the HUD,
    /// then Next Up again if it was left to watch the credits, then the
    /// transport bar, then out of the player, the way Infuse and the
    /// Apple TV app behave. On Next Up it leaves the player straight away;
    /// going back to the episode is the mini player's job.
    func handleMenuPress() {
        if player.isNextUpTransitioning || player.showNextUpScreen {
            closePlayer()
            return
        }
        if player.isHoldSeeking {
            player.cancelHoldSeek()
            return
        }
        if player.isHUDPresented {
            // Checked before `isLoading`: a replan started from the HUD keeps
            // it mounted while loading, and Menu then has to close the HUD
            // rather than leave the player. A load that really is stuck can
            // still be left: the first Menu closes the HUD, the next exits.
            player.closeHUD()
            return
        }
        // After going back to the episode to watch the credits, Menu brings
        // Next Up back; Menu there leaves the player.
        if player.reopenNextUpForCredits() {
            return
        }
        // Loading, or paused (Menu leaves instead of hiding the controls over
        // a still frame), or nothing on screen to hide: leave the player.
        if !player.isLoading, player.isPlaying, player.showControls {
            player.dismissControls()
        } else {
            closePlayer()
        }
    }

    func controlsVisibilityChanged(_ shown: Bool) {
        if shown {
            hidePeek()
        } else {
            timeReadout = .elapsedRemaining
        }
    }
}
#endif
