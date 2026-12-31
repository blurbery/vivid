import Foundation
import Observation

/// What Live's sidebar lists, and what's chosen in it.
///
/// It's a thin reading of `LivePlaylistStore`, shared by every device, so the
/// order and the words are the same everywhere. Someone with no playlist has
/// no sidebar: `isAvailable` is false, `section` is always Vivid's own
/// channels, and nothing is read from disk or the network.
@MainActor
@Observable
final class LiveSidebarModel {
    /// One row under Sort, top to bottom as `rows` has them.
    struct Row: Identifiable, Hashable, Sendable {
        enum ID: Hashable, Sendable {
            case section(LiveSection)
            case addPlaylist
        }

        let id: ID
        /// A playlist's and a category's are exactly as they're named.
        let title: String
        /// Nil for a category, which lines up under its playlist's name.
        let symbol: String?
        var isCategory = false
        /// A playlist and Add Playlist have a little room above them.
        var hasGapAbove = false
        /// A category with nothing in it that plays: some playlists use them
        /// as headings. It can still be chosen.
        var isEmpty = false

        /// Nil for Add Playlist.
        var section: LiveSection? {
            if case .section(let section) = id { section } else { nil }
        }
    }

    @ObservationIgnored private let givenStore: LivePlaylistStore?
    @ObservationIgnored private var store: LivePlaylistStore { givenStore ?? .shared }

    /// The app's own store unless a test brings one. Nothing is asked of it
    /// until something here is read.
    init(store: LivePlaylistStore? = nil) {
        givenStore = store
    }

    /// Whether there's a sidebar at all. It comes with the first playlist and
    /// goes with the last.
    var isAvailable: Bool { !store.playlists.isEmpty }

    /// What the guide lists. Vivid's own channels at every launch, and again
    /// when what was chosen goes. The store never saves it.
    var section: LiveSection { isAvailable ? store.section : .library }

    /// My Channels, Favourites, each playlist with its categories, then Add
    /// Playlist. Empty when there's no sidebar.
    var rows: [Row] {
        let playlists = store.playlists
        guard !playlists.isEmpty else { return [] }
        var rows = [
            Row(id: .section(.library),
                title: String(localized: "My Channels", comment: "Live's sidebar: the channels made from the viewer's own library"),
                symbol: Self.librarySymbol),
            Row(id: .section(.favourites), title: String(localized: "Favourites"), symbol: "heart")
        ]
        for playlist in playlists {
            rows.append(Row(id: .section(.playlist(id: playlist.id)), title: playlist.name, symbol: "tv", hasGapAbove: true))
            for group in store.groups(in: playlist.id) {
                rows.append(Row(id: .section(.group(playlistID: playlist.id, groupID: group.id)), title: group.name, symbol: nil,
                                isCategory: true, isEmpty: group.count == 0))
            }
        }
        rows.append(Row(id: .addPlaylist, title: String(localized: "Add Playlist"), symbol: "plus", hasGapAbove: true))
        return rows
    }

    static let librarySymbol = "dot.radiowaves.left.and.right"

    /// What a section is called, for a heading or VoiceOver.
    func title(of section: LiveSection) -> String {
        rows.first { $0.section == section }?.title ?? ""
    }

    // MARK: Sort

    /// The order of the categories, one setting for every playlist. The store
    /// keeps one for each, so the first playlist's stands for them all.
    var sort: LiveGroupSort { store.playlists.first.map { store.sort(of: $0.id) } ?? .playlist }

    func setSort(_ sort: LiveGroupSort) {
        for playlist in store.playlists { store.setSort(sort, of: playlist.id) }
    }

    /// Apple TV's Sort changes in place, one press at a time.
    func stepSort() {
        let all = LiveGroupSort.allCases, place = all.firstIndex(of: sort) ?? 0
        setSort(all[(place + 1) % all.count])
    }

    // MARK: Coming, going and choosing

    /// The Live page is showing. Something chosen before the last playlist
    /// went isn't still chosen when another is added.
    func pageAppeared() {
        if !isAvailable, store.section != .library { store.choose(.library) }
    }

    /// The panel is about to open: every playlist's categories are read, and
    /// one added since takes the others' order.
    func opened() {
        guard isAvailable else { return }
        setSort(sort)
        store.sidebarOpened()
    }

    /// Shows a section. Does nothing for one that has gone.
    func choose(_ section: LiveSection) {
        guard isAvailable else { return }
        store.choose(section)
    }
}

extension LiveGroupSort {
    /// As the sidebar's Sort names it.
    var title: String {
        switch self {
        case .playlist: String(localized: "Playlist Order", comment: "Sorts a playlist's categories as the playlist lists them")
        case .name: String(localized: "A to Z")
        }
    }
}

extension LiveFavouriteSort {
    /// As Favourites' Sort By names it.
    var title: String {
        switch self {
        case .custom: String(localized: "Custom Order", comment: "Sorts favourite channels in the order the viewer put them in")
        case .name: String(localized: "A to Z")
        case .added: String(localized: "Recently Added")
        }
    }

    /// The one Apple TV's Sort By steps to.
    var next: LiveFavouriteSort {
        let all = Self.allCases, place = all.firstIndex(of: self) ?? 0
        return all[(place + 1) % all.count]
    }
}
