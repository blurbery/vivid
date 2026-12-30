import Foundation

/// When Apple TV may go to sleep with the player open.
extension PlayerViewModel {
    /// The one rule behind the idle timer (`PlayerView.updateIdleTimer`).
    ///
    /// The player keeps the screen awake, through an ordinary pause too,
    /// until nobody is expected back: the sleep timer has stopped playback,
    /// or playback has ended (`nextUpScreenVideoEnded` also covers a next
    /// episode that failed to start from Next Up), or Silo has ended a
    /// session paused for too long. Anything playing or a Next
    /// Up count keeps it awake. So does a lookup at the end that could start
    /// a count, but not one after the timer's stop.
    var allowsDeviceSleep: Bool {
        guard !isPlaying, nextUpCountdownTask == nil else { return false }
        if sleepTimerStoppedPlayback || endedByLongPause { return true }
        guard !isLoadingNextUpEpisode || nextUpAutoplayCancelled else { return false }
        return hasReachedEndOfFile || nextUpScreenVideoEnded
    }
}
