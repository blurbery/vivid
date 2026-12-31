import SwiftUI
import UIKit

/// What pressing and holding a channel offers, written once for every
/// guide: SwiftUI rows for `.contextMenu`, a `UIMenu` for a guide drawn in
/// UIKit, and the plain list for Apple TV's own menu.
///
/// The sections, in order: Start Over, and Back to Live once what's playing
/// has fallen behind the timetable; Edit Channel and Shuffle Again (not for a
/// series played in order); Move Up and Move Down; Remove.
@MainActor
enum LiveChannelMenu {
    enum Action: Hashable, Identifiable {
        case startOver, backToLive, edit, shuffleAgain, moveUp, moveDown, remove

        var id: Self { self }

        var title: String {
            switch self {
            case .startOver: String(localized: "Start Over")
            case .backToLive: String(localized: "Back to Live", comment: "Live: rejoins a channel at the point its timetable has reached")
            case .edit: String(localized: "Edit Channel")
            case .shuffleAgain: String(localized: "Shuffle Again", comment: "Live: puts a channel's titles in a new random order")
            case .moveUp: String(localized: "Move Up")
            case .moveDown: String(localized: "Move Down")
            case .remove: String(localized: "Remove")
            }
        }

        /// An SF Symbol.
        var symbol: String {
            switch self {
            case .startOver: "backward.end.fill"
            case .backToLive: AppTab.live.icon
            case .edit: "slider.horizontal.3"
            case .shuffleAgain: "shuffle"
            case .moveUp: "arrow.up"
            case .moveDown: "arrow.down"
            case .remove: "trash"
            }
        }

        var isDestructive: Bool { self == .remove }
    }

    /// The actions a channel has right now, a section at a time.
    static func sections(for channel: LiveChannel) -> [[Action]] {
        let store = LiveStore.shared
        let playback = LivePlayback.shared
        let index = store.channels.firstIndex { $0.id == channel.id }
        var playing: [Action] = [.startOver]
        if playback.channelID == channel.id, !playback.isWithTimetable { playing.append(.backToLive) }
        var changing: [Action] = [.edit]
        if !(channel.source.kind == .series && channel.options.playsInOrder) { changing.append(.shuffleAgain) }
        var moving: [Action] = []
        if let index, index > 0 { moving.append(.moveUp) }
        if let index, index < store.channels.count - 1 { moving.append(.moveDown) }
        return [playing, changing, moving, [.remove]].filter { !$0.isEmpty }
    }

    /// Does what a row says. `onEdit` opens the channel's set-up, which
    /// belongs to the page.
    static func perform(_ action: Action, on channel: LiveChannel, onEdit: () -> Void) {
        let store = LiveStore.shared
        let playback = LivePlayback.shared
        switch action {
        case .startOver:
            playback.startOver(channel: channel.id)
        case .backToLive:
            playback.backToLive(channel: channel.id)
        case .edit:
            onEdit()
        case .shuffleAgain:
            store.shuffleAgain(channel.id)
            playback.timetableChanged(channel: channel.id)
        case .moveUp:
            store.move(channel.id, by: -1)
        case .moveDown:
            store.move(channel.id, by: 1)
        case .remove:
            if playback.channelID == channel.id { playback.stop() }
            store.remove(channel.id)
        }
    }

    /// The rows for a SwiftUI `.contextMenu`.
    static func items(for channel: LiveChannel, onEdit: @escaping () -> Void) -> some View {
        LiveChannelMenuItems(channel: channel, onEdit: onEdit)
    }

    #if os(iOS)
    /// The same rows for a `UIContextMenuInteraction`. Build it in the
    /// interaction's action provider, so it shows the channel as it is when
    /// the menu opens.
    static func uiMenu(for channel: LiveChannel, onEdit: @escaping () -> Void) -> UIMenu {
        let current = LiveStore.shared.channel(channel.id) ?? channel
        var groups = sections(for: current).map { section in
            UIMenu(options: .displayInline, children: section.map { action in
                UIAction(title: action.title, image: UIImage(systemName: action.symbol),
                         attributes: action.isDestructive ? .destructive : []) { _ in
                    perform(action, on: current, onEdit: onEdit)
                }
            })
        }
        // Add to Favourites, after Shuffle Again. Nil without a playlist,
        // and then the menu is exactly as it was.
        if let favourite = LiveFavouriteMark.menu(for: current) {
            let place = sections(for: current).firstIndex { $0.contains(.edit) }.map { $0 + 1 } ?? groups.count
            groups.insert(favourite, at: min(place, groups.count))
        }
        return UIMenu(children: groups)
    }
    #endif
}

/// The menu as SwiftUI rows. It reads the channel's place and what's playing
/// itself, so only the open menu follows them, not the guide's row.
private struct LiveChannelMenuItems: View {
    let channel: LiveChannel
    let onEdit: () -> Void

    var body: some View {
        let current = LiveStore.shared.channel(channel.id) ?? channel
        ForEach(Array(LiveChannelMenu.sections(for: current).enumerated()), id: \.offset) { _, section in
            Section {
                ForEach(section) { action in
                    Button(role: action.isDestructive ? .destructive : nil) {
                        LiveChannelMenu.perform(action, on: current, onEdit: onEdit)
                    } label: {
                        Label(action.title, systemImage: action.symbol)
                    }
                }
            }
        }
    }
}
