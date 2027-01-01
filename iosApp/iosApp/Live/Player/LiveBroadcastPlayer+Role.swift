import Foundation

/// One of several pictures in multiview. Everything a player does differently
/// then is here, or asks `isSmall`.
///
/// A role changes on the stream that's open. Nothing is asked of the server and
/// nothing is loaded again, so the picture and its sound carry on.
extension LiveBroadcastPlayer {
    var isSmall: Bool { role == .beside }

    /// Lets go of what the last role held, then takes up the new one's. Where
    /// two change places, the large one goes first: there's one Now Playing.
    func take(_ new: Role) {
        guard new != role, !isClosed else { return }
        let wasSmall = isSmall
        role = new
        controller.engine.isBesideOthers = new != .alone
        if isSmall != wasSmall { isSmall ? becomeSmall() : becomeLarge() }
        publishNowPlaying()
    }

    private func becomeSmall() {
        nowPlaying.end()
        showsStats = false
        controller.engine.setDeinterlacing(false)
        if hasPicture { set(LiveBroadcastEngine.smallRoom) }
        chooseSubtitle()
        keepTime()
    }

    private func becomeLarge() {
        controller.engine.setDeinterlacing(true)
        if hasPicture {
            set(LiveBroadcastEngine.usualRoom)
            if hasPast { set([("demuxer-max-back-bytes", String(LiveBroadcastEngine.roomBehind(LiveBroadcastEngine.film())))]) }
            // At once, not at a small one's next look.
            readTheFormat()
        }
        chooseSubtitle()
        keepTime()
    }

    /// Whether it's the one that's heard. It changes at once, wherever it has
    /// got to, and goes on keeping its picture's time.
    func beHeard(_ heard: Bool) { controller.engine.setSilenced(!heard) }

    /// The sleep timer goes with the large picture, still counting.
    func takeSleepTimer(from other: LiveBroadcastPlayer) {
        (sleepTimer, other.sleepTimer) = (other.sleepTimer, sleepTimer)
        for player in [self, other] {
            player.sleepTimer.configure { [weak player] in MainActor.assumeIsolated { player?.sleepTimerFired() } }
        }
    }

    var nowPlayingOffers: LiveBroadcastNowPlaying.Offers {
        guard role == .large(canPause: false) else { return .playAndPause }
        return isPlaying ? .nothing : .play
    }
}
