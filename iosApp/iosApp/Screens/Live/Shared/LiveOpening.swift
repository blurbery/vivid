import Foundation
import Observation

/// A channel that was chosen outside Live, in Search. Live opens on its
/// category with the channel in sight, and plays it once the page is what the
/// viewer has open: until then anything that plays is stopped. One chosen for
/// something that's still to come is only shown.
@MainActor
@Observable
final class LiveOpening {
    static let shared = LiveOpening()

    private(set) var channel: LiveBroadcast?
    /// Goes up with each, which has a guide that's already on the section look
    /// for where to go.
    private(set) var count = 0

    func open(_ channel: LiveBroadcast, plays: Bool = true, router: AppRouter, store: LivePlaylistStore = .shared) {
        guard let groupID = channel.groupID else { return }
        let section = LiveSection.group(playlistID: channel.playlistID, groupID: groupID)
        store.choose(section)
        guard store.section == section else { return }
        #if os(tvOS)
        // Where the guide's box goes as Live comes back, whatever it was on.
        store.wantedChannel = (section, channel.id)
        #else
        if let row = store.places(in: section)?.place(of: channel.id) { LiveTouchGuidePlace.shared.bring(row, in: section) }
        #endif
        self.channel = plays ? channel : nil
        count += 1
        router.switchTab(to: .live)
    }

    /// Once, as its page takes over.
    func take() -> LiveBroadcast? {
        defer { channel = nil }
        // Its playlist can have gone meanwhile.
        return channel.flatMap { LivePlaylistStore.shared.listed($0.id) }
    }
}
