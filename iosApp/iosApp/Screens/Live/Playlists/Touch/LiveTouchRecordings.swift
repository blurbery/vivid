#if os(iOS)
import Observation
import SwiftUI

/// Recordings on the page: whether the list is open. It belongs to neither
/// layout, so a fold leaves it as it is.
@MainActor
@Observable
final class LiveTouchRecordings {
    static let shared = LiveTouchRecordings()

    var isOpen = false
    /// What to do once it has gone: the player can't be shown from under a
    /// sheet, nor the screen turned.
    @ObservationIgnored private var afterwards: (() -> Void)?

    func open() {
        afterwards = nil
        isOpen = true
        let recordings = LiveRecordings.shared
        for playlist in recordings.playlists { Task { await recordings.read(playlist.id) } }
    }

    func close(then next: (() -> Void)? = nil) {
        afterwards = next
        isOpen = false
    }

    func closed() {
        let next = afterwards
        afterwards = nil
        next?()
    }
}

/// Opens Recordings: beside the sidebar's edge on iPad and the open Duo, and a
/// sheet on iPhone and the closed Duo. The system turns one into the other as
/// the page changes.
struct LiveTouchRecordingsPresenter: View {
    @State private var model = LiveTouchRecordings.shared
    @State private var recordings = LiveRecordings.shared
    @Environment(\.layoutDirection) private var direction
    @Environment(AppRouter.self) private var router
    // The page's own: inside a popover the width always counts as compact.
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        GeometryReader { page in
            Color.clear
                .frame(width: 1, height: 1)
                .popover(isPresented: $model.isOpen, arrowEdge: .leading) {
                    LiveTouchRecordingsList(model: model, isPopover: width == .regular && height == .regular, height: page.size.height < 760 ? 480 : 620) { play($0, fromStart: $1) }
                        .environment(\.layoutDirection, direction)
                        .presentationDetents([.medium, .vividGlassTall])
                        .presentationDragIndicator(.visible)
                        .presentationCompactAdaptation(.sheet)
                        .onDisappear { model.closed() }
                }
                .position(x: 12, y: page.size.height * 0.6)
        }
        .onChange(of: recordings.isOffered) { _, isOffered in if !isOffered { model.close() } }
        .onChange(of: model.isOpen) { _, isOpen in
            // The shell closes an open tab bar under a tab's own sheet.
            if isOpen { router.tabSheetDidPresent() }
        }
        .onDisappear { model.close() }
    }

    private func play(_ row: LiveRecordingList.Row, fromStart: Bool) {
        model.close { RecordingPlayback.play(row.recording, in: row.playlistID, fromStart: fromStart, router: router) }
    }
}

private struct LiveTouchRecordingsList: View {
    let model: LiveTouchRecordings
    let isPopover: Bool
    let height: CGFloat
    let onPlay: (_ row: LiveRecordingList.Row, _ fromStart: Bool) -> Void

    @State private var recordings = LiveRecordings.shared
    @State private var asksAbout: LiveRecordingList.Row?

    private static let inset: CGFloat = 24

    var body: some View {
        let list = LiveRecordingList()
        VStack(spacing: 0) {
            header
            if isPopover { Divider() }
            if list.sections.isEmpty { empty(canRecord: list.canRecord) } else { rows(list) }
        }
        .frame(width: isPopover ? 430 : nil, height: isPopover ? height : nil)
        .accessibilityAction(.escape) { model.close() }
        .alert(asksAbout.map { LiveRecordingList.deleteQuestion($0.title) } ?? "", isPresented: Binding(get: { asksAbout != nil }, set: { if !$0 { asksAbout = nil } }),
               presenting: asksAbout) { row in
            Button("Delete", role: .destructive) { LiveRecordingList.perform(row) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(verbatim: LiveRecordingList.deleteWarning)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: LiveRecordingText.recordings)
                    .vividFont(size: 17, weight: .semibold)
                    .foregroundStyle(Color.vividTextPrimary)
                Text(verbatim: problem ?? LiveRecordingText.onServer(recordings.playlists.map(\.name)))
                    .vividFont(size: 13)
                    .foregroundStyle(Color.vividSecondaryText)
                    .lineLimit(problem == nil ? 1 : 3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            if !isPopover {
                LivePhoneRoundButton(symbol: "xmark") { model.close() }
                    .accessibilityLabel(Text("Close"))
            }
        }
        .padding(.leading, Self.inset)
        .padding(.trailing, isPopover ? Self.inset : 14)
        .padding(.top, isPopover ? 16 : 20)
        .padding(.bottom, isPopover ? 10 : 8)
    }

    private var problem: String? { recordings.playlists.lazy.compactMap { recordings.problems[$0.id] }.first.map(LiveRecordingText.failure) }

    private func empty(canRecord: Bool) -> some View {
        VStack(spacing: 6) {
            Image(systemName: LiveRecordingText.symbol)
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(Color.vividSecondaryText)
                .padding(.bottom, 8)
                .accessibilityHidden(true)
            Text(verbatim: recordings.reading.isEmpty ? LiveRecordingList.emptyTitle : String(localized: "Loading…"))
                .vividFont(size: 17, weight: .semibold)
                .foregroundStyle(Color.vividTextPrimary)
            if recordings.reading.isEmpty {
                if canRecord {
                    Text(verbatim: LiveRecordingList.emptyHelp)
                        .vividFont(size: 14)
                        .foregroundStyle(Color.vividSecondaryText)
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func rows(_ list: LiveRecordingList) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(list.sections) { section in
                    Text(verbatim: section.id.title)
                        .vividFont(size: 13, weight: .semibold)
                        .foregroundStyle(Color.vividSecondaryText)
                        .padding(.horizontal, Self.inset)
                        .padding(.top, 14)
                        .padding(.bottom, 6)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(section.rows) { row in self.row(row) }
                }
            }
            .padding(.bottom, 14)
        }
    }

    private func row(_ row: LiveRecordingList.Row) -> some View {
        Button { press(row) } label: {
            HStack(spacing: 12) {
                LiveTouchChannelLogo(address: row.channel?.logoURL, room: CGSize(width: 46, height: 32), symbolSize: 15)
                    .frame(width: 66, height: 46)
                    .background(Color.white.opacity(0.085), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: row.title)
                        .vividFont(size: 16, weight: .semibold)
                        .foregroundStyle(Color.vividTextPrimary)
                    Text(verbatim: [LiveRecordingList.when(row), row.channelName, row.playlist].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · "))
                        .vividFont(size: 13)
                        .foregroundStyle(Color.vividSecondaryText)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 7) {
                    if let mark = row.mark {
                        Image(systemName: LiveRecordingText.symbol)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color(uiColor: mark.colour(beside: UIColor(Color.vividSecondaryText))))
                            .accessibilityLabel(Text(verbatim: mark.spoken))
                    }
                    Text(verbatim: LiveRecordingList.tail(row))
                        .vividFont(size: 13)
                        .monospacedDigit()
                        .foregroundStyle(Color.vividSecondaryText)
                }
                .lineLimit(1)
                .fixedSize()
            }
            .padding(.leading, 16)
            .padding(.trailing, 20)
            .frame(minHeight: 62)
            .contentShape(Rectangle())
        }
        .buttonStyle(LivePhonePressStyle())
        .contextMenu { menu(row) }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func menu(_ row: LiveRecordingList.Row) -> some View {
        if row.recording.state.canBeWatched {
            Button { onPlay(row, true) } label: { Label(LiveRecordingText.fromStart, systemImage: "backward.end") }
            Divider()
        }
        if let action = row.action {
            Button(role: action == .delete ? .destructive : nil) { act(row) } label: { Label(action.title, systemImage: action.symbol) }
        }
    }

    private func press(_ row: LiveRecordingList.Row) {
        switch LiveRecordingList.press(row) {
        case .play: onPlay(row, false)
        case .channel(let channel):
            // It can fill the screen at once, which waits for a sheet to go.
            if isPopover { LiveBroadcastPlayback.shared.press(channel) } else { model.close { LiveBroadcastPlayback.shared.press(channel) } }
        // Its menu is what there is to do with it.
        case .menu: break
        }
    }

    /// Only a delete is asked about: the file goes for everyone.
    private func act(_ row: LiveRecordingList.Row) {
        if row.action == .delete { asksAbout = row } else { LiveRecordingList.perform(row) }
    }
}
#endif
