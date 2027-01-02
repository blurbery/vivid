import UIKit

/// Marking a channel as a favourite, the same from every menu on every
/// device. Favourites exists for playlists, so without one there's nothing
/// here to offer and the store is never asked.
@MainActor
enum LiveFavouriteMark {
    nonisolated static var addTitle: String { String(localized: "Add to Favourites", comment: "Live: marks a channel as a favourite") }
    nonisolated static var removeTitle: String { String(localized: "Remove from Favourites", comment: "Live: takes a channel out of the favourites") }

    #if os(iOS)
    /// What one of Vivid's own channels gains in its menu while there's a
    /// playlist. Nil with none, so the menu is exactly as it was.
    static func menu(for channel: LiveChannel) -> UIMenu? {
        let store = LivePlaylistStore.shared
        guard !store.playlists.isEmpty else { return nil }
        let isFavourite = store.isFavourite(channel.id)
        let mark = UIAction(title: isFavourite ? removeTitle : addTitle, image: UIImage(systemName: isFavourite ? "heart.slash" : "heart")) { _ in
            set(channel.id, name: channel.name, !isFavourite)
        }
        return UIMenu(options: .displayInline, children: [mark, LiveGroups.menu(for: channel.id, name: channel.name)])
    }

    /// The same for VoiceOver, among a channel's other actions and after
    /// Shuffle Again, as in the menu. Without a playlist the actions come
    /// back exactly as they were given.
    static func adding(to actions: [UIAccessibilityCustomAction], for channel: LiveChannel) -> [UIAccessibilityCustomAction] {
        let store = LivePlaylistStore.shared
        guard !store.playlists.isEmpty else { return actions }
        let isFavourite = store.isFavourite(channel.id)
        let mark = UIAccessibilityCustomAction(name: isFavourite ? removeTitle : addTitle) { _ in
            MainActor.assumeIsolated { set(channel.id, name: channel.name, !isFavourite) }
            return true
        }
        let sections = LiveChannelMenu.sections(for: channel)
        let through = sections.firstIndex { $0.contains(.edit) }.map { sections[...$0].joined().count } ?? actions.count
        var all = actions
        all.insert(contentsOf: [mark] + LiveTouchChannels.actions(of: LiveGroups.menu(for: channel.id, name: channel.name)), at: min(through, all.count))
        return all
    }
    #endif

    /// Marks a channel of either kind or takes the mark off, and says so in
    /// the short note Add to Live shows.
    static func set(_ id: String, name: String, _ isFavourite: Bool) {
        let store = LivePlaylistStore.shared
        guard store.isFavourite(id) != isFavourite else { return }
        store.setFavourite(id, isFavourite)
        guard store.isFavourite(id) == isFavourite else { return }
        let name = store.noteName(ofChannel: id, or: name)
        LiveToast.show(isFavourite
            ? String(localized: "\(name) added to Favourites",
                     comment: "Live: a short note after a channel is marked as a favourite. The placeholder is the channel's name")
            : String(localized: "\(name) removed from Favourites",
                     comment: "Live: a short note after a channel is taken out of the favourites. The placeholder is the channel's name"))
    }
}
