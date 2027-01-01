#if os(tvOS)
import SwiftUI

/// Live's guide for VoiceOver: a plain list of ordinary buttons in the
/// guide's place. Each channel is one button that says what's on and how
/// long is left, with its menu as named actions, followed by the next few
/// titles on it. The drawn guide is one focus target with two axes, which
/// VoiceOver can't describe, so this stands in for it whenever VoiceOver is
/// running.
struct TVLiveAccessibleList: View {
    let model: TVLiveModel
    var focus: FocusState<TVLivePage.Target?>.Binding
    let onTopBar: () -> Void

    @State private var store = LiveStore.shared
    @State private var playback = LivePlayback.shared

    private static let laterTitles = 3

    var body: some View {
        // Read so the list follows the clock, and changes as a title ends
        // rather than at the next minute.
        let _ = (model.minute, model.handovers)
        let now = Date()
        let rows = LiveGuideRow.all(from: store, at: now)
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    channel(row, isFirst: index == 0, now: now)
                    ForEach(later(row, now: now)) { programme in
                        Button {
                            // As in the drawn guide: a Back before it was for
                            // what was playing then.
                            model.dropFirstBack()
                            playback.play(programme)
                        } label: {
                            Text(verbatim: "\(LiveGuideText.time(programme.start)) · \(TVLiveWords.title(programme))")
                                .font(.system(size: 26, weight: .medium))
                                .padding(.leading, 60)
                        }
                        .buttonStyle(RowStyle())
                        .focused(focus, equals: .list(programme.id))
                        .accessibilityLabel(Text(verbatim: "\(row.name), \(TVLiveWords.title(programme)), \(LiveGuideText.time(programme.start))"))
                    }
                }
                if !store.isFull {
                    Button { model.openPicker() } label: {
                        Label(String(localized: "Add Channel", comment: "Adds a channel to Live"), systemImage: "plus")
                            .font(.system(size: 28, weight: .semibold))
                    }
                    .buttonStyle(RowStyle())
                    .focused(focus, equals: .list("add"))
                    .onMoveCommand { direction in
                        if rows.isEmpty, direction == .up { onTopBar() }
                    }
                }
            }
            .padding(.horizontal, 30)
            .padding(.vertical, 20)
        }
        .scrollIndicators(.hidden)
        // The drawn guide's own rule: a playlist's channel in the preview
        // opens full screen again, then one of Vivid's own, then the top bar.
        .onExitCommand { model.back() }
    }

    private func later(_ row: LiveGuideRow, now: Date) -> [LiveProgramme] {
        Array(row.programmes.filter { $0.start > now }.prefix(Self.laterTitles))
    }

    @ViewBuilder
    private func channel(_ row: LiveGuideRow, isFirst: Bool, now: Date) -> some View {
        let current = row.current(at: now)
        let words = current.map(TVLiveWords.title) ?? LiveGuideText.message(for: row.status) ?? ""
        let left = current.map { LiveGuideText.left(minutes: LiveGuideText.minutesLeft($0, at: now)) }
        Button {
            model.dropFirstBack()
            if row.status == .failed { store.retry(row.id) } else if current != nil { playback.press(channel: row.id) }
        } label: {
            HStack(spacing: 24) {
                Text(verbatim: row.name).font(.system(size: 28, weight: .semibold)).opacity(0.7)
                Text(verbatim: words).font(.system(size: 28, weight: .semibold))
                Spacer(minLength: 12)
                if let left { Text(verbatim: left).font(.system(size: 24, weight: .medium).monospacedDigit()).opacity(0.7) }
            }
        }
        .buttonStyle(RowStyle())
        .focused(focus, equals: .list(row.id))
        .onMoveCommand { direction in
            if isFirst, direction == .up { onTopBar() }
        }
        .accessibilityLabel(Text(verbatim: [row.name, words, left ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")))
        .accessibilityActions {
            if let channel = store.channel(row.id) {
                let sections = LiveChannelMenu.sections(for: channel)
                ForEach(sections.indices, id: \.self) { index in
                    ForEach(sections[index]) { action in
                        Button(action.title) { model.perform(action, on: channel) }
                    }
                    // Where the drawn menu has it, and only while there's a
                    // playlist, as there.
                    if sections[index].contains(.edit), TVLivePlaylists.isOffered {
                        Button(TVLivePlaylistMenu.mark(for: channel.id).title) { model.markFavourite(channel) }
                        ForEach(Array(TVLiveGroupMenu.actions(for: channel.id, in: .shared).joined())) { action in
                            Button(action.spoken) { model.perform(action, on: channel) }
                        }
                    }
                }
            }
        }
    }

    private struct RowStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            Row(label: configuration.label)
        }

        private struct Row<Content: View>: View {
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
