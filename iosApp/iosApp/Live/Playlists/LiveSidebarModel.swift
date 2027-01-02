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
            /// What the viewer's own server has recorded, which opens over the
            /// guide and isn't a list of channels.
            case recordings
        }

        let id: ID
        /// A playlist's and a category's are exactly as they're named, by the
        /// viewer if they've renamed it.
        let title: String
        /// Nil for a category, whose name starts where the symbols do: playlists
        /// give them long ones.
        let symbol: String?
        var isCategory = false
        /// A playlist and Add Playlist have a little room above them.
        var hasGapAbove = false
        /// A category with nothing in it that plays: some playlists use them
        /// as headings. It can still be chosen.
        var isEmpty = false
        /// A category under Favourites, out of its playlist's list.
        var isPinned = false
        /// A pinned one's playlist, when another that's pinned has its name.
        var playlist: String?
        /// A playlist, which a press opens and closes: whether its categories
        /// are put away. Nil for every other row.
        var isClosed: Bool?
        /// What the playlist calls a category the viewer has renamed.
        var ownTitle: String?
        /// What tells a category from another with its number: see `isStill`.
        var unchangingTitle: String { ownTitle ?? title }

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

    /// What the guide lists: Vivid's own channels at every launch, or the
    /// first playlist while there are none, and Vivid's own again when what
    /// was chosen goes. The store never saves it.
    var section: LiveSection { isAvailable ? store.section : .library }

    /// My Channels, Favourites, the viewer's groups, what's pinned, each playlist with its categories
    /// unless it's closed, then Add Playlist. Empty when there's no sidebar.
    var rows: [Row] { rows(withClosed: false) }

    /// The row that's lit: the section that's showing, or its playlist while
    /// that's closed over it.
    var currentRow: Row.ID {
        let section = section
        guard case .group(let playlistID, _) = section, store.isClosed(playlistID), !isPinned(section) else { return .section(section) }
        return .section(.playlist(id: playlistID))
    }

    /// The same with the closed playlists' categories.
    var everyRow: [Row] { rows(withClosed: true) }

    private func rows(withClosed: Bool) -> [Row] {
        let playlists = store.playlists
        guard !playlists.isEmpty else { return [] }
        var rows = [
            Row(id: .section(.library),
                title: String(localized: "My Channels", comment: "Live's sidebar: the channels made from the viewer's own library"),
                symbol: Self.librarySymbol),
            Row(id: .section(.favourites), title: String(localized: "Favourites"), symbol: "heart")
        ]
        // Only once a playlist can show some. A test's own store has none.
        if givenStore == nil, LiveRecordings.shared.isOffered { rows.append(Row(id: .recordings, title: LiveRecordingText.recordings, symbol: LiveRecordingText.symbol)) }
        rows += store.channelGroups.map { Row(id: .section(.channelGroup(id: $0.id)), title: $0.name, symbol: Self.groupSymbol) }
        let pins = store.pins.map { (pin: $0, name: store.name(of: $0.group, in: $0.playlistID)) }, names = Dictionary(pins.map { ($0.name, 1) }, uniquingKeysWith: +)
        for (pin, name) in pins {
            rows.append(Row(id: .section(.group(playlistID: pin.playlistID, groupID: pin.group.id)), title: name, symbol: Self.pinSymbol,
                            isEmpty: pin.group.count == 0, isPinned: true, playlist: names[name] == 1 ? nil : store.playlist(pin.playlistID)?.name,
                            ownTitle: name == pin.group.name ? nil : pin.group.name))
        }
        for playlist in playlists {
            rows.append(Row(id: .section(.playlist(id: playlist.id)), title: playlist.name, symbol: "tv", hasGapAbove: true, isClosed: store.isClosed(playlist.id)))
            guard withClosed || !store.isClosed(playlist.id) else { continue }
            for group in store.groups(in: playlist.id) {
                let name = store.name(of: group, in: playlist.id)
                rows.append(Row(id: .section(.group(playlistID: playlist.id, groupID: group.id)), title: name, symbol: nil,
                                isCategory: true, isEmpty: group.count == 0, ownTitle: name == group.name ? nil : group.name))
            }
        }
        rows.append(Row(id: .addPlaylist, title: String(localized: "Add Playlist"), symbol: "plus", hasGapAbove: true))
        return rows
    }

    static let librarySymbol = "dot.radiowaves.left.and.right"
    nonisolated static let pinSymbol = "pin"
    nonisolated static let groupSymbol = "folder"

    /// What a section is called, for a heading or VoiceOver.
    func title(of section: LiveSection) -> String {
        everyRow.first { $0.section == section }?.title ?? ""
    }

    // MARK: Opening and closing a playlist

    /// A press on its name. Its channels are in its categories, so there's
    /// nothing else for the name to do.
    func toggle(_ playlistID: String) { store.setClosed(!store.isClosed(playlistID), playlistID) }

    /// What VoiceOver says of one.
    static func state(isClosed: Bool) -> String { isClosed ? String(localized: "Collapsed") : String(localized: "Expanded") }

    // MARK: Sort

    /// The order of the categories, one setting for every playlist. The store
    /// keeps one for each, so the first playlist's stands for them all.
    var sort: LiveSidebarSort { store.playlists.first.map { store.sort(of: $0.id) } ?? .playlist }

    /// The ones to choose from. The viewer's own is there once there is one,
    /// and choosing another never loses it.
    var sorts: [LiveSidebarSort] { store.hasCustomOrder ? [.playlist, .name, .custom] : [.playlist, .name] }

    func setSort(_ sort: LiveSidebarSort) {
        for playlist in store.playlists { store.setSort(sort, of: playlist.id) }
    }

    /// Apple TV's Sort changes in place, one press at a time.
    func stepSort() {
        let all = sorts, place = all.firstIndex(of: sort) ?? 0
        setSort(all[(place + 1) % all.count])
    }

    // MARK: Hiding and moving

    /// A category from its row's menu, or a playlist among the playlists. A
    /// section that isn't either does nothing in any of these.
    @discardableResult
    func hide(_ section: LiveSection) -> LiveSidebarUndo? {
        guard case .group(let playlistID, let groupID) = section else { return nil }
        return store.hideCategory(groupID, in: playlistID)
    }

    func undo(_ undo: LiveSidebarUndo) { store.undo(undo) }

    func isPinned(_ section: LiveSection) -> Bool {
        guard case .group(let playlistID, let groupID) = section else { return false }
        return store.isPinned(groupID, in: playlistID)
    }

    /// Whether a category can be pinned. Someone with a hundred can't.
    func canPin(_ section: LiveSection) -> Bool {
        guard case .group = section else { return false }
        return !isPinned(section) && store.canPin
    }

    /// Under Favourites, after the ones that are there.
    func pin(_ section: LiveSection) {
        guard case .group(let playlistID, let groupID) = section else { return }
        store.pinCategory(groupID, in: playlistID)
    }

    /// Back in its playlist's list.
    func unpin(_ section: LiveSection) {
        guard case .group(let playlistID, let groupID) = section else { return }
        store.unpinCategory(groupID, in: playlistID)
    }

    func moveToTop(_ section: LiveSection) {
        guard case .group(let playlistID, let groupID) = section else { return }
        store.moveCategoryToTop(groupID, in: playlistID)
    }

    /// Whether a row can go up or down by a step. False for a category that's
    /// first, which Move to Top is left out for too.
    func canMove(_ section: LiveSection, by offset: Int) -> Bool {
        let ids: [String], id: String
        switch section {
        case .library, .favourites: return false
        case .channelGroup(let groupID): (ids, id) = (store.channelGroups.map(\.id), groupID)
        case .playlist(let playlistID): (ids, id) = (store.playlists.map(\.id), playlistID)
        case .group(let playlistID, let groupID) where isPinned(section):
            (ids, id) = (store.pins.map { Self.pinID($0.playlistID, $0.group.id) }, Self.pinID(playlistID, groupID))
        case .group(let playlistID, let groupID): (ids, id) = (store.groups(in: playlistID).map(\.id), groupID)
        }
        return ids.firstIndex(of: id).map { ids.indices.contains($0 + offset) } ?? false
    }

    func move(_ section: LiveSection, by offset: Int) {
        switch section {
        case .library, .favourites: break
        case .channelGroup(let id): store.moveGroup(id, by: offset)
        case .playlist(let id): store.movePlaylist(id, by: offset)
        case .group(let playlistID, let groupID) where isPinned(section): store.movePin(groupID, in: playlistID, by: offset)
        case .group(let playlistID, let groupID): store.moveCategory(groupID, in: playlistID, by: offset)
        }
    }

    /// A playlist as Edit Sidebar lists it. The pinned categories are the first
    /// of these, under `pinsID`, and go by `pinID`.
    struct Editing: Identifiable, Equatable, Sendable {
        /// The playlist's.
        let id: String
        let name: String
        let categories: [LiveSidebarCategory]
        /// Categories the service adds later stay hidden, which the panel
        /// says.
        let hidesNew: Bool
        /// The button shows everything rather than hiding it.
        var hasHidden: Bool { hidesNew || categories.contains(where: \.isHidden) }
        /// The pinned categories, which have nothing to hide.
        var isPins: Bool { id == LiveSidebarModel.pinsID }
    }

    nonisolated static let pinsID = "pins"

    private nonisolated static func pinID(_ playlistID: String, _ groupID: String) -> String { playlistID + "/" + groupID }

    /// The section a category in Edit Sidebar is.
    nonisolated static func section(_ categoryID: String, in playlistID: String) -> LiveSection {
        guard playlistID == pinsID else { return .group(playlistID: playlistID, groupID: categoryID) }
        // A playlist's own ID never has a slash. A category's can.
        let parts = categoryID.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        return .group(playlistID: parts[0], groupID: parts.count > 1 ? parts[1] : "")
    }

    /// Where a category's row is in Edit Sidebar. Nil for any other section.
    func editingPlace(of section: LiveSection) -> (categoryID: String, playlistID: String)? {
        guard case .group(let playlistID, let groupID) = section else { return nil }
        return isPinned(section) ? (Self.pinID(playlistID, groupID), Self.pinsID) : (groupID, playlistID)
    }

    /// Edit Sidebar's playlists and every category on them. What's changed
    /// there is saved at once.
    var editing: [Editing] {
        let pinned = rows.filter(\.isPinned).compactMap { row -> LiveSidebarCategory? in
            guard case .group(let playlistID, let groupID)? = row.section else { return nil }
            return LiveSidebarCategory(id: Self.pinID(playlistID, groupID), name: row.title, isHidden: false, isPinned: true, playlist: row.playlist)
        }
        let pins = pinned.isEmpty ? [] : [Editing(id: Self.pinsID, name: Self.pinnedTitle, categories: pinned, hidesNew: false)]
        return pins + store.playlists.map {
            Editing(id: $0.id, name: $0.name, categories: store.categories(in: $0.id), hidesNew: store.hidesNewCategories(in: $0.id))
        }
    }

    static var pinnedTitle: String {
        String(localized: "Pinned", comment: "Live, Edit Sidebar: above the categories pinned under Favourites")
    }

    /// What VoiceOver says of one.
    static var pinnedState: String {
        String(localized: "live.category.pinned", defaultValue: "Pinned", comment: "Live with VoiceOver: one category that's pinned under Favourites")
    }

    /// Said when a change couldn't be made, as Vivid only keeps so many.
    static var noRoom: String {
        String(localized: "No room for more sidebar changes. Use Hide All, or Reset Sidebar in Settings.",
               comment: "Live: a short note when a category can't be hidden or moved because the viewer has changed as many as Vivid keeps")
    }

    /// The same for channels.
    static var tooManyHidden: String {
        String(localized: "Too many channels are hidden one by one. Hide their category instead.",
               comment: "Live: a short note when a channel can't be hidden because the viewer has hidden as many as Vivid keeps")
    }

    /// Whether a section is still the one a menu opened on, by the playlist's
    /// own name for it. On another account its number can be another
    /// category's.
    func isStill(_ section: LiveSection, _ title: String) -> Bool {
        if case .group = section { everyRow.first { $0.section == section }?.unchangingTitle == title } else { true }
    }

    /// What's needed to rename a category. Nil for any other section.
    func renaming(_ section: LiveSection) -> LiveRenaming? { store.renaming(section) }

    /// Whether the sidebar has a row for a section, so a change that wasn't
    /// made to it was one too many.
    func isListed(_ section: LiveSection) -> Bool { rows.contains { $0.section == section } }

    /// Edit Sidebar's eye. False when there's no room for another choice. A
    /// pinned category has a pin in its place, which takes it out.
    @discardableResult
    func setHidden(_ isHidden: Bool, _ categoryID: String, in playlistID: String) -> Bool {
        guard playlistID != Self.pinsID else {
            guard case .group(let playlistID, let groupID) = Self.section(categoryID, in: playlistID) else { return false }
            return store.unpinCategory(groupID, in: playlistID)
        }
        return store.setCategory(categoryID, in: playlistID, isHidden: isHidden)
    }

    /// Hide All, or Show All once anything is hidden.
    ///
    /// `showsAll` is which of the two was pressed: another device can have
    /// changed it since.
    func toggleAll(in playlistID: String, showsAll: Bool? = nil) {
        guard let playlist = editing.first(where: { $0.id == playlistID }), !playlist.isPins, showsAll ?? playlist.hasHidden == playlist.hasHidden else { return }
        store.setAllCategories(in: playlistID, areHidden: !playlist.hasHidden)
    }

    /// Puts a category at another place in Edit Sidebar's list, counted
    /// without it. Call it once, as it's let go. `listed` is the order the
    /// place was chosen in: once another device or a refresh has changed that,
    /// the place says nothing. False when it can't be kept, or isn't.
    @discardableResult
    func place(_ categoryID: String, in playlistID: String, at place: Int, of listed: [String]) -> Bool {
        if playlistID == Self.pinsID, case .group(let playlistID, let groupID) = Self.section(categoryID, in: playlistID) {
            guard store.pins.map({ Self.pinID($0.playlistID, $0.group.id) }) == listed else { return false }
            return store.placePin(groupID, in: playlistID, at: place)
        }
        guard store.categories(in: playlistID).map(\.id) == listed else { return false }
        return store.placeCategory(categoryID, in: playlistID, at: place)
    }

    // MARK: Coming, going and choosing

    /// The Live page is showing. Something chosen before the last playlist
    /// went isn't still chosen when another is added.
    func pageAppeared() {
        if !isAvailable { store.forgetChoice() }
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

extension LiveSidebarSort {
    /// As the sidebar's Sort names it.
    var title: String {
        switch self {
        case .playlist: String(localized: "Playlist Order", comment: "Sorts a playlist's categories as the playlist lists them")
        case .name: String(localized: "A to Z")
        case .custom: LiveFavouriteSort.custom.title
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
