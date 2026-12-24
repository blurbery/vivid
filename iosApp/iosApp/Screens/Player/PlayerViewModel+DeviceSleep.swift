import Foundation

/// When Apple TV may go to sleep with the player open.
extension PlayerViewModel {
    /// The one rule behind the idle timer (`PlayerView.updateIdleTimer`).
    ///
    /// The player keeps the screen awake, through an ordinary pause too,
    /// until nobody is expected back: the sleep timer has stopped playback,
    /// or playback has ended (`nextUpScreenVideoEnded` also covers a next
    /// episode that failed to start). Anything playing, a Next Up count, or a
    /// next episode still being looked up that could start one, keeps it
    /// awake.
    var allowsDeviceSleep: Bool {
        guard !isPlaying, nextUpCountdownTask == nil,
              !isLoadingNextUpEpisode || nextUpAutoplayCancelled else { return false }
        return sleepTimerStoppedPlayback || hasReachedEndOfFile || nextUpScreenVideoEnded
    }
}
