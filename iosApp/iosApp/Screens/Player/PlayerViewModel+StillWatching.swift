import Foundation

/// Still Watching (Settings > Playback): after the chosen number of titles
/// has started by itself with nobody touching anything, Next Up opens as it
/// does when the sleep timer's episode count ends: Play Now and no count.
/// Apple TV can then sleep.
///
/// Any press or touch starts the count again: the remote, the screen, a
/// keyboard, the Lock Screen, headphones, the Picture in Picture window, an
/// AirPlay receiver's own remote or another device controlling this one.
/// Live and a Prism group are never stopped, and while the sleep timer runs
/// it alone decides when to stop.
extension PlayerViewModel {
    /// Somebody pressed or touched something.
    func noteViewer() {
        guard !playerActsAlone else { return }
        unattendedStarts = 0
    }

    /// Runs something the player does by itself through the viewer's own
    /// calls, which would otherwise count as a press.
    func withoutNotingViewer(_ action: () -> Void) {
        let outer = playerActsAlone
        playerActsAlone = true
        defer { playerActsAlone = outer }
        action()
    }

    /// Next Up is starting the next title.
    func noteNextTitle(_ origin: PlaybackStartOrigin) {
        guard origin.isAutomatic, programme == nil, PrismCenter.shared.coordinator == nil else {
            noteViewer()
            return
        }
        // Nothing is counted while it's off, so turning it on starts afresh.
        unattendedStarts = settings.stillWatchingEpisodes > 0 ? unattendedStarts + 1 : 0
    }

    /// Whether Next Up waits for the viewer instead of playing on.
    var stillWatchingStopsAutoplay: Bool {
        let limit = settings.stillWatchingEpisodes
        guard limit > 0, unattendedStarts >= limit, !sleepTimer.isActive else { return false }
        return programme == nil && PrismCenter.shared.coordinator == nil
    }

    /// A pause from an AirPlay receiver's own remote, which nothing else
    /// reports. The pauses around a load, a seek or the end of the title
    /// aren't one.
    func noteReceiverPause(epoch: VividPlaybackController.LoadEpoch) {
        #if os(iOS)
        guard isAirPlayVideoHandedOff, isPlaying, !isLoading, !hasReachedEndOfFile, startedVividLoadEpoch == epoch,
              seekTargetTime == nil, !vividPlaybackController.isSeeking,
              // An administrator's pause reaches the receiver from here.
              vividPlaybackController.shouldPlayWhenReady,
              duration <= 0 || currentTime < duration - 10 else { return }
        noteViewer()
        #endif
    }
}
