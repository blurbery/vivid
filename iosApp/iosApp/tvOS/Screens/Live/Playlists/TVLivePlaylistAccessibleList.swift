#if os(tvOS)
import SwiftUI

/// A playlist's or Favourites' guide for VoiceOver: a plain list of ordinary
/// buttons in the guide's place, as `TVLiveAccessibleList` is for Vivid's own
/// channels. Each channel is one button that says what's on and how long is
/// left, with its menu as named actions.
///
/// Only the rows on screen exist, and only they ask what's on.
struct TVLivePlaylistAccessibleList: View {
    let side: TVLivePlaylists
    var focus: FocusState<TVLivePage.Target?>.Binding
    let onTopBar: () -> Void

    var body: some View {
        // Read so the list follows the channels as they change.
        let _ = side.changes
        let list = side.feed.list
        let first = list.playable(from: 0)
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 10) {
                if side.canRetry {
                    // The drawn guide reads a playlist that couldn't be read
                    // again on a press. With no channel to press, this is it.
                    Button { side.select() } label: {
                        Text("Try Again").font(.system(size: 28, weight: .semibold))
                    }
                    .buttonStyle(RowStyle())
                    .focused(focus, equals: .playlists(.list(TVLivePlaylists.retryRow)))
                    .onMoveCommand { direction in
                        if direction == .up { onTopBar() }
                    }
                }
                ForEach(Array(list.indices), id: \.self) { index in
                    let item = list[index]
                    if item.kind == .heading {
                        Text(verbatim: item.name)
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(Color.vividTextBody)
                            .padding(.horizontal, 30)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Row(side: side, item: item, focus: focus)
                            .onMoveCommand { direction in
                                if index == first, direction == .up { onTopBar() }
                            }
                            // By the channel it shows as well as its place: a
                            // list that changes under a row on screen makes it
                            // another row, so the channel that left stops
                            // being asked about and the one that came starts.
                            // A playlist can list a channel twice, so the
                            // place stays part of it.
                            .id(Place(index: index, id: item.id))
                    }
                }
            }
            .padding(.horizontal, 30)
            .padding(.vertical, 20)
        }
        .scrollIndicators(.hidden)
        .onExitCommand { side.back() }
    }

    private struct Place: Hashable {
        let index: Int
        let id: String
    }

    private struct Row: View {
        let side: TVLivePlaylists
        let item: LivePlaylistGuideItem
        var focus: FocusState<TVLivePage.Target?>.Binding

        @State private var store = LivePlaylistStore.shared
        @State private var library = LiveStore.shared
        @State private var playback = LivePlayback.shared

        var body: some View {
            let _ = (side.minute, side.handovers)
            let now = Date()
            let programme = current(at: now)
            // The event in the channel's name stands in for a guide: its
            // short name, the event, and when that is.
            let event = item.kind == .broadcast ? store.guide.event(item.id) : nil
            let isLive = event?.stage(at: now) == .live
            let name = [event?.channel ?? item.name, isLive ? LiveEventText.live : nil].compactMap { $0 }.joined(separator: ", ")
            let words = event.map { $0.title ?? LiveEventText.none } ?? programme.map { TVLiveWords.title($0) } ?? ""
            let left = event.map { $0.title == nil ? nil : LiveEventText.line($0, at: now) }
                ?? programme.map { LiveGuideText.left(minutes: LiveGuideText.minutesLeft($0, at: now)) }
            let hasPast = item.kind == .broadcast && store.broadcast(item.id).flatMap { store.reach(of: $0) } != nil
            Button { side.press(listed: item.id) } label: {
                HStack(spacing: 24) {
                    Text(verbatim: name).font(.system(size: 28, weight: .semibold)).opacity(0.7)
                    Text(verbatim: words).font(.system(size: 28, weight: .semibold))
                    Spacer(minLength: 12)
                    if let left { Text(verbatim: left).font(.system(size: 24, weight: .medium).monospacedDigit()).opacity(0.7) }
                }
            }
            .buttonStyle(RowStyle())
            .focused(focus, equals: .playlists(.list(item.id)))
            .accessibilityLabel(Text(verbatim: [name, words, left ?? "", hasPast ? TVLivePastText.catchUp : ""].filter { !$0.isEmpty }.joined(separator: ", ")))
            .accessibilityActions {
                ForEach(side.actions(for: item).flatMap { $0 }) { action in
                    if action != .editOrder {
                        Button(action.title) { side.perform(listed: action, on: item) }
                    }
                }
                // The order by a step each way, in place of picking a row up.
                if side.section == .favourites, store.favouriteSort == .custom {
                    Button(String(localized: "Move Up")) { side.moveListed(item.id, by: -1) }
                    Button(String(localized: "Move Down")) { side.moveListed(item.id, by: 1) }
                }
            }
            .onAppear { side.listRow(item.id, isShown: true) }
            .onDisappear { side.listRow(item.id, isShown: false) }
        }

        /// What's on now. Reading it here means only this row is drawn again
        /// when its guide arrives.
        private func current(at now: Date) -> LiveProgramme? {
            if item.kind == .own {
                guard library.status(item.id) == .ready else { return nil }
                // As the drawn guide reads it (`LivePlaylistGuideFeed`): what
                // plays here leads, however far it has been paused or started
                // over, so this says what a press would show.
                let listed = library.programmes(item.id, from: now, to: now.addingTimeInterval(Double(LiveStore.hoursAhead) * 3600))
                return LivePlaylistGuideRow(state: .listed, programmes: playback.asItAirs(listed, on: item.id), isContinuous: true).current(at: now)
            }
            _ = store.guide.revision(item.id)
            let found = store.guide.programme(item.id, at: now)
            return found?.isFiller == true ? nil : found
        }
    }

    struct RowStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            Label(label: configuration.label)
        }

        private struct Label<Content: View>: View {
            let label: Content
            @Environment(\.isFocused) private var isFocused

            var body: some View {
                label
                    .foregroundStyle(Color.vividTextPrimary)
                    .lineLimit(1)
                    .padding(.horizontal, 30)
                    .frame(height: 64)
                    .frame(maxWidth: 1200, alignment: .leading)
                    .background {
                        Capsule().fill(Color(red: 24 / 255, green: 24 / 255, blue: 26 / 255)).opacity(isFocused ? 1 : 0)
                        Capsule().strokeBorder(Color.white, lineWidth: 4).opacity(isFocused ? 1 : 0)
                    }
            }
        }
    }
}
#endif
