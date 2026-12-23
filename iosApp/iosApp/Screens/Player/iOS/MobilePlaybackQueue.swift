#if os(iOS)
import SwiftUI

extension EnvironmentValues {
    @Entry var showMobileQueue: Binding<Bool>? = nil
}

/// The detail page owns the sheet, so leaving a context menu or recycling
/// an episode card doesn't take its presentation away.
struct MobileQueueActions: View {
    let makeEntry: () -> PlaybackQueueEntry
    @Environment(\.showMobileQueue) private var showQueue

    var body: some View {
        Button {
            PlaybackQueue.shared.add(makeEntry(), next: true)
        } label: {
            Label("Play Next", systemImage: "text.insert")
        }
        Button {
            PlaybackQueue.shared.add(makeEntry(), next: false)
        } label: {
            Label("Add to Queue", systemImage: "text.append")
        }
        if let showQueue {
            Button { showQueue.wrappedValue = true } label: {
                Label("View Queue", systemImage: "list.bullet")
            }
        }
    }
}

extension View {
    /// `play` is given the entry and the stamp of the viewer's pick, once
    /// the sheet has closed.
    func mobileQueueSheet(
        player: PlayerViewModel? = nil, play: @escaping (PlaybackQueueEntry, ViewerStartStamp) -> Void
    ) -> some View {
        modifier(MobileQueuePresentation(player: player, play: play))
    }
}

private struct MobileQueuePresentation: ViewModifier {
    let player: PlayerViewModel?
    let play: (PlaybackQueueEntry, ViewerStartStamp) -> Void
    @State private var showsQueue = false
    @State private var selection: PlaybackQueueSelection?

    func body(content: Content) -> some View {
        content
            .environment(\.showMobileQueue, Binding(get: { showsQueue }, set: { shows in
                // The queue names other titles.
                if shows, player?.locksInsteadOfAnotherTitle() == true { return }
                showsQueue = shows
            }))
            .onChange(of: OpenPlayer.shared.panelCloses) {
                guard player != nil else { return }
                selection = nil
                OpenPlayer.withoutAnimation { showsQueue = false }
            }
            .sheet(isPresented: $showsQueue, onDismiss: {
                // Wait for the sheet to leave before presenting the player.
                guard let selection else { return }
                self.selection = nil
                play(selection.entry, selection.pickedAt)
            }) {
                MobilePlaybackQueue(player: player) { entry in
                    selection = PlaybackQueueSelection(entry)
                    showsQueue = false
                }
            }
    }
}

private struct MobilePlaybackQueue: View {
    let player: PlayerViewModel?
    let play: (PlaybackQueueEntry) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editMode: EditMode = .inactive
    private let queue = PlaybackQueue.shared

    var body: some View {
        let entries = queue.entries
        NavigationStack {
            List {
                ForEach(entries) { entry in
                    HStack {
                        Text(verbatim: queue.displayTitle(for: entry))
                        Spacer()
                        Button {
                            play(entry)
                        } label: {
                            Label("Play Now", systemImage: "play.fill")
                                .labelStyle(.iconOnly)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityValue(Text(verbatim: queue.displayTitle(for: entry)))
                        .disabled(queue.reservedID != nil || !(player?.canPlayQueuedItem ?? queue.canPresent))
                    }
                    .deleteDisabled(entry.id == queue.reservedID)
                    .moveDisabled(entry.id == queue.reservedID)
                }
                .onMove { offsets, destination in
                    guard queue.entries == entries else { return }
                    queue.move(fromOffsets: offsets, toOffset: destination)
                }
                .onDelete { offsets in
                    for index in offsets where entries[index].id != queue.reservedID {
                        queue.remove(entries[index].id)
                    }
                }
            }
            .overlay {
                if entries.isEmpty {
                    ContentUnavailableView("Queue is empty", systemImage: "list.bullet")
                }
            }
            .navigationTitle("Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    if !entries.isEmpty { EditButton() }
                }
            }
        }
        .environment(\.editMode, $editMode)
        .onChange(of: entries.isEmpty) { _, empty in
            if empty { editMode = .inactive }
        }
    }
}
#endif
