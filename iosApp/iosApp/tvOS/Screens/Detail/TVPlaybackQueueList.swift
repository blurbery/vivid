#if os(tvOS)
import SwiftUI

struct TVQueueActions {
    let add: @MainActor (EpisodeListItem?, Bool) -> Void
    let show: @MainActor () -> Void
}

extension EnvironmentValues {
    @Entry var tvQueueActions: TVQueueActions? = nil
}

/// The same actions in the native More menu and the episode card context menu.
struct TVQueueMenuRows: View {
    let episode: EpisodeListItem?
    @Environment(\.tvQueueActions) private var actions

    var body: some View {
        if let actions, episode.map({ EpisodeShuffleQueue.canQueue($0) }) ?? true {
            Button { actions.add(episode, true) } label: {
                Label("Play Next", systemImage: "text.insert")
            }
            Button { actions.add(episode, false) } label: {
                Label("Add to Queue", systemImage: "text.append")
            }
            Button(action: actions.show) {
                Label("View Queue", systemImage: "list.bullet")
            }
        }
    }
}

/// Each row owns a native menu. The remote moves focus normally, and only
/// selecting a menu command changes the order.
struct TVPlaybackQueueList: View {
    var inPlayer = false
    let play: (PlaybackQueueEntry) -> Void
    private let queue = PlaybackQueue.shared

    var body: some View {
        if queue.entries.isEmpty {
            Text("Queue is empty")
        } else {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(queue.entries) { entry in
                        Menu {
                            Button("Play Now") { play(entry) }
                                .disabled(queue.reservedID != nil || (!inPlayer && !queue.canPresent))
                            if entry.id != queue.reservedID {
                                if queue.entries.first?.id != entry.id {
                                    Button("Move Up") { move(entry, up: true) }
                                }
                                if queue.entries.last?.id != entry.id {
                                    Button("Move Down") { move(entry, up: false) }
                                }
                                Button("Remove", role: .destructive) { queue.remove(entry.id) }
                            }
                        } label: {
                            Text(verbatim: queue.displayTitle(for: entry))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .menuStyle(.button)
                    }
                }
                .padding(.horizontal, 32)
                .padding(.vertical, 14)
            }
            .focusSection()
        }
    }

    private func move(_ entry: PlaybackQueueEntry, up: Bool) {
        // Menus can outlive the order they opened on.
        guard queue.reservedID != entry.id, let index = queue.entries.firstIndex(where: { $0.id == entry.id }),
              up ? index > 0 : index + 1 < queue.entries.count else { return }
        queue.move(fromOffsets: IndexSet(integer: index), toOffset: up ? index - 1 : index + 2)
    }
}
#endif
