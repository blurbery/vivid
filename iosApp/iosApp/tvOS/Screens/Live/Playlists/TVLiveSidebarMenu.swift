#if os(tvOS)
import SwiftUI

/// What pressing and holding a category or a playlist in the sidebar shows:
/// the channel menu's own dark panel, standing beside the glass. Ordinary
/// buttons, with the sidebar's list disabled while it's open.
struct TVLiveSidebarMenu: View {
    enum Action: Hashable, Identifiable {
        case pin, unpin, moveToTop, rename, hide, moveUp, moveDown, edit
        case renameGroup, deleteGroup

        var id: Self { self }

        var title: String {
            switch self {
            case .pin: String(localized: "Pin Category", comment: "Live's sidebar: puts a playlist's category under Favourites, where it stays")
            case .unpin: String(localized: "Unpin Category", comment: "Live's sidebar: puts a pinned category back in its playlist")
            case .moveToTop: String(localized: "Move to Top", comment: "Live: puts a category first in the sidebar")
            case .rename: LiveRename.category
            case .hide: String(localized: "Hide Category", comment: "Live: leaves a playlist's category out of the sidebar and its channels out of the playlist's list")
            case .moveUp: String(localized: "Move Up")
            case .moveDown: String(localized: "Move Down")
            case .edit: String(localized: "Edit Sidebar", comment: "Live: hide, show and order the categories in the sidebar")
            case .renameGroup: LiveGroups.renameTitle
            case .deleteGroup: LiveGroups.deleteTitle
            }
        }

        var symbol: String {
            switch self {
            case .pin: LiveSidebarModel.pinSymbol
            case .unpin: "pin.slash"
            case .moveToTop: "arrow.up.to.line"
            case .rename: LiveRename.symbol
            case .hide: "eye.slash"
            case .moveUp: "arrow.up"
            case .moveDown: "arrow.down"
            case .edit: "slider.horizontal.3"
            case .renameGroup: LiveRename.symbol
            case .deleteGroup: LiveGroups.deleteSymbol
            }
        }
    }

    /// A row's own, a section at a time. My Channels, Favourites and Add
    /// Playlist have none: the first two always stay on top.
    @MainActor
    static func actions(for row: LiveSidebarModel.Row, in sidebar: LiveSidebarModel) -> [[Action]] {
        guard let section = row.section else { return [] }
        let canRise = sidebar.canMove(section, by: -1)
        switch section {
        case .library, .favourites: return []
        case .channelGroup:
            return [[.renameGroup] + (canRise ? [.moveUp] : []) + (sidebar.canMove(section, by: 1) ? [.moveDown] : []), [.deleteGroup]]
        case .group where row.isPinned: return [[.unpin, .rename], [.edit]]
        case .group: return [(sidebar.canPin(section) ? [.pin] : []) + (canRise ? [.moveToTop] : []) + [.rename, .hide], [.edit]]
        case .playlist:
            let moves: [Action] = (canRise ? [.moveUp] : []) + (sidebar.canMove(section, by: 1) ? [.moveDown] : [])
            return moves.isEmpty ? [[.edit]] : [moves, [.edit]]
        }
    }

    /// The same for VoiceOver, where a category also moves by a step.
    @MainActor
    static func spokenActions(for row: LiveSidebarModel.Row, in sidebar: LiveSidebarModel) -> [Action] {
        var actions = actions(for: row, in: sidebar).flatMap { $0 }
        guard row.isCategory || row.isPinned, let section = row.section else { return actions }
        let steps: [Action] = (sidebar.canMove(section, by: -1) ? [.moveUp] : []) + (sidebar.canMove(section, by: 1) ? [.moveDown] : [])
        actions.insert(contentsOf: steps, at: actions.count - 1)
        return actions
    }

    /// Said once a category is hidden. The note can't take focus, so it says
    /// where to go instead of offering to undo.
    static func hiddenWords(category name: String) -> String {
        String(localized: "\(name) hidden. Show it again in Edit Sidebar.",
               comment: "Live on Apple TV: a short note after a category is hidden. The placeholder is the category's name")
    }

    static func hiddenWords(channel name: String) -> String {
        String(localized: "\(name) hidden. Show it again in Settings, under Live.",
               comment: "Live on Apple TV: a short note after a channel is hidden. The placeholder is the channel's name")
    }

    let side: TVLivePlaylists
    let menu: TVLivePlaylists.SidebarMenu
    var focus: FocusState<TVLivePage.Target?>.Binding

    /// Just clear of the glass.
    static let leading: CGFloat = TVLiveSidebarLayout.panel.maxX + 16

    /// The menu's top on the screen: level with its row, and kept on screen.
    static func top(row: CGFloat, height: CGFloat) -> CGFloat {
        max(40, min(row - 12, TVLiveSidebarLayout.screen.height - 40 - height))
    }

    var height: CGFloat {
        TVLiveChannelMenu.height(rows: menu.actions.reduce(0) { $0 + $1.count }, groups: menu.actions.count)
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(menu.actions.indices, id: \.self) { index in
                if index > 0 { TVLivePlaylistMenu.Line() }
                ForEach(menu.actions[index]) { action in
                    Button { side.perform(action, on: menu.row) } label: {
                        HStack {
                            Text(verbatim: action.title)
                            Spacer(minLength: 12)
                            TVLivePlaylistMenu.Symbol(name: action.symbol)
                        }
                    }
                    .buttonStyle(TVLivePlaylistMenu.RowStyle())
                    .focused(focus, equals: .playlists(.sidebarMenu(action)))
                }
            }
        }
        .modifier(TVLivePlaylistMenu.Panel { side.closeSidebarMenu() })
    }
}
#endif
