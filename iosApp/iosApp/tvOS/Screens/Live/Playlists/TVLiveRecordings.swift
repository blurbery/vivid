#if os(tvOS)
import Observation
import SwiftUI

/// Recordings on Apple TV, as far as the remote goes: the row it's on, and
/// that row's own menu.
@MainActor
@Observable
final class TVLiveRecordings {
    typealias Row = LiveRecordingList.Row

    /// What a row's menu offers. Play from Start leaves the place it was left
    /// at out of it.
    enum MenuRow: Hashable {
        case fromStart
        case act(LiveRecordingList.Action)

        var title: String {
            switch self {
            case .fromStart: LiveRecordingText.fromStart
            case .act(let action): action.title
            }
        }

        var symbol: String {
            switch self {
            case .fromStart: "backward.end"
            case .act(let action): action.symbol
            }
        }
    }

    /// The row with the box, kept while the sidebar or the player has the
    /// remote.
    var box: Row.ID?
    fileprivate(set) var menu: (row: Row, top: CGFloat)?
    /// Asked about before it goes.
    var asksAbout: Row? { didSet { if let asksAbout { returnsTo = asksAbout.id } } }
    /// The row the remote comes back to from the question, which the system
    /// gives back to the first row it finds.
    @ObservationIgnored private var returnsTo: Row.ID?

    /// None for one that's still to come, for a user who may only watch.
    static func rows(for row: Row) -> [[MenuRow]] { (row.recording.state.canBeWatched ? [[.fromStart]] : []) + (row.action.map { [[.act($0)]] } ?? []) }

    /// The box stays on what it was on, or goes to what took its place.
    func settled(in rows: [Row], from old: [Row]) -> Row.ID? {
        if let box, rows.contains(where: { $0.id == box }) { return box }
        guard !rows.isEmpty else { return nil }
        let place = old.firstIndex { $0.id == box } ?? 0
        return rows[min(place, rows.count - 1)].id
    }

    /// The remote has landed on a row. While its menu or the question is up
    /// that's only the system looking for somewhere to be.
    func listed(_ id: Row.ID) {
        guard menu == nil, asksAbout == nil, returnsTo == nil || returnsTo == id else { return }
        returnsTo = nil
        box = id
    }

    /// It has been answered. `claim` takes the remote back to the row, and a
    /// moment later the rows are anybody's again.
    func answered(claim: () -> Void) {
        claim()
        Task {
            try? await Task.sleep(for: .seconds(0.6))
            if asksAbout == nil { returnsTo = nil }
        }
    }

    func hold(_ row: Row, top: CGFloat) { menu = (row, top) }
    func closeMenu() { menu = nil }
}

/// The list where the guide is, with the preview still above it, and what the
/// box is on in words beside that. Ordinary buttons: a server has dozens of
/// recordings and not the tens of thousands a playlist has channels.
struct TVLiveRecordingsView: View {
    let side: TVLivePlaylists
    let model: TVLiveRecordings
    var focus: FocusState<TVLivePage.Target?>.Binding
    /// The sidebar has the remote.
    let isAway: Bool

    @State private var recordings = LiveRecordings.shared
    @State private var tops: [LiveRecordingList.Row.ID: CGFloat] = [:]
    @State private var logos = LiveChannelLogos()
    @Environment(AppRouter.self) private var router
    @Environment(\.layoutDirection) private var direction

    static let rowHeight: CGFloat = 84
    private static let canvas = TVLiveModel.canvasFrame
    private static let headingWidth: CGFloat = 320

    var body: some View {
        let list = LiveRecordingList(), rows = list.rows
        let current = rows.first { $0.id == model.box }
        ZStack(alignment: .topLeading) {
            top(current)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: LiveRecordingText.recordings)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(Color.white.opacity(LiveGuideTone.primary))
                    .frame(height: 58)
                    .padding(.leading, 30)
                    .accessibilityAddTraits(.isHeader)
                if rows.isEmpty { empty(canRecord: list.canRecord) } else { self.list(list) }
            }
            .frame(width: Self.canvas.width, height: Self.canvas.height, alignment: .topLeading)
            .background(Color.black)
            .padding(.leading, Self.canvas.minX)
            .padding(.top, Self.canvas.minY)
            .disabled(isAway || model.menu != nil)
            if let menu = model.menu { self.menu(menu.row, top: menu.top) }
        }
        .frame(width: TVLiveSidebarLayout.screen.width, height: TVLiveSidebarLayout.screen.height, alignment: .topLeading)
        .onChange(of: rows, initial: true) { old, new in
            let box = model.settled(in: new, from: old), isMoved = box != model.box
            model.box = box
            let isStale = model.menu.map { !new.contains($0.row) } ?? false
            if isStale { model.closeMenu() }
            if isMoved || isStale || (old.isEmpty != new.isEmpty) { side.recordingsChanged() }
        }
        .onChange(of: recordings.isOffered) { _, isOffered in if !isOffered { side.recordingsGone() } }
        .onChange(of: model.asksAbout == nil) { _, isOver in if isOver { model.answered { side.recordingsChanged() } } }
        .tvSystemAlert(verbatim: model.asksAbout.map { LiveRecordingList.deleteQuestion($0.title) } ?? "",
                       isPresented: Binding(get: { model.asksAbout != nil }, set: { if !$0 { model.asksAbout = nil } }),
                       message: LiveRecordingList.deleteWarning,
                       buttons: [.destructive("Delete Recording") { [row = model.asksAbout] in if let row { LiveRecordingList.perform(row) } }, .cancel("Cancel")])
    }

    // MARK: Above the list

    private func top(_ row: LiveRecordingList.Row?) -> some View {
        HStack(alignment: .center, spacing: 50) {
            ZStack {
                Color.black
                TVLiveChannelLogo(address: row?.channel?.logoURL, logos: logos, room: CGSize(width: 170, height: 170), isLoadingEnabled: true)
                    .id(row?.channel?.id)
            }
            .frame(width: TVLivePoster.size.width, height: TVLivePoster.size.height)
            .overlay { RoundedRectangle(cornerRadius: 21.75, style: .continuous).strokeBorder(Color.white.opacity(0.17), lineWidth: 1.5) }
            VStack(alignment: .leading, spacing: 8) {
                if let row {
                    Text(verbatim: row.channelName).font(.system(size: 26, weight: .semibold)).foregroundStyle(Color.vividTextBody).lineLimit(1)
                    Text(verbatim: row.title).font(.system(size: 60, weight: .bold)).foregroundStyle(Color.vividTextPrimary).lineLimit(2).minimumScaleFactor(0.7)
                    Text(verbatim: "\(LiveRecordingList.when(row)) · \(LiveRecordingList.tail(row))").font(.system(size: 26, weight: .medium)).foregroundStyle(Color.vividTextBody)
                    if let overview = row.recording.programme?.overview {
                        Text(verbatim: overview).font(.system(size: 26)).foregroundStyle(Color.vividTextBody).lineLimit(3)
                    }
                }
            }
            .frame(width: TVLiveInfoPanel.size.width, height: TVLiveInfoPanel.size.height, alignment: .leading)
            .background(Color.black)
            .accessibilityElement(children: .combine)
        }
        .padding(.leading, 90)
        .padding(.top, 80)
    }

    // MARK: The list

    private func list(_ list: LiveRecordingList) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 26) {
                    ForEach(list.sections) { section in
                        HStack(alignment: .top, spacing: 0) {
                            Text(verbatim: section.id.title)
                                .font(.system(size: 23, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(section.rows.contains { $0.id == model.box } ? LiveGuideTone.strong : LiveGuideTone.tertiary))
                                .frame(width: Self.headingWidth - 30, height: Self.rowHeight, alignment: .leading)
                                .padding(.leading, 30)
                                .accessibilityAddTraits(.isHeader)
                            VStack(alignment: .leading, spacing: 0) { ForEach(section.rows) { row in self.row(row).id(row.id) } }
                        }
                    }
                }
                .padding(.top, 9)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 28)
                }
            }
            .onAppear { if let box = model.box { proxy.scrollTo(box, anchor: .center) } }
        }
        .onExitCommand { side.closeRecordings() }
    }

    private func row(_ row: LiveRecordingList.Row) -> some View {
        HStack(spacing: 0) {
            // The box goes round what was recorded, as the guide's goes round
            // a channel and what's on it, and never along the row.
            Button { press(row) } label: {
                HStack(spacing: 26) {
                    TVLiveChannelLogo(address: row.channel?.logoURL, logos: logos, room: CGSize(width: 84, height: 42), isLoadingEnabled: true)
                        .frame(width: 112, height: 62)
                        .background(Color.white.opacity(0.085), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    HStack(spacing: 14) {
                        Text(verbatim: row.title).font(.system(size: 28, weight: .semibold)).lineLimit(1)
                        if let mark = row.mark {
                            Image(systemName: LiveRecordingText.symbol)
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(Color(uiColor: mark.colour(beside: LiveGuideTone.white(LiveGuideTone.tertiary))))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(Box(isHeld: model.menu?.row.id == row.id || model.asksAbout?.id == row.id))
            .focused(focus, equals: .playlists(.recording(row.id)))
            .highPriorityGesture(LongPressGesture(minimumDuration: TVLiveGuide.holdDuration).onEnded { _ in hold(row) })
            .onMoveCommand { if $0 == (direction == .rightToLeft ? .right : .left) { side.openSidebar() } }
            .onPlayPauseCommand { side.playPause() }
            .accessibilityLabel(Text(verbatim: [row.title, row.mark?.spoken, row.channelName, LiveRecordingList.when(row), LiveRecordingList.tail(row)].compactMap { $0 }.joined(separator: ", ")))
            .accessibilityActions {
                ForEach(TVLiveRecordings.rows(for: row).flatMap { $0 }, id: \.self) { action in Button(action.title) { perform(action, on: row) } }
            }
            Spacer(minLength: 24)
            Group {
                Text(verbatim: row.playlist.map { "\(row.channelName) · \($0)" } ?? row.channelName).padding(.trailing, 20).frame(width: 250, alignment: .leading)
                Text(verbatim: LiveRecordingList.when(row)).frame(width: 290, alignment: .leading)
                Text(verbatim: LiveRecordingList.tail(row)).frame(width: 220, alignment: .trailing)
            }
            .font(.system(size: 23, weight: .medium).monospacedDigit())
            .foregroundStyle(Color.white.opacity(LiveGuideTone.tertiary))
            .lineLimit(1)
            .accessibilityHidden(true)
        }
        .frame(width: TVLivePastCanvas.rowWidth - 30, height: Self.rowHeight)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { tops[row.id] = $0 }
    }

    private func empty(canRecord: Bool) -> some View {
        VStack(spacing: 10) {
            Image(systemName: LiveRecordingText.symbol).font(.system(size: 60, weight: .medium)).foregroundStyle(Color.vividTextBody).padding(.bottom, 10)
            Text(verbatim: recordings.reading.isEmpty ? LiveRecordingList.emptyTitle : String(localized: "Loading…"))
                .font(.system(size: 34, weight: .semibold)).foregroundStyle(Color.vividTextPrimary)
            if recordings.reading.isEmpty {
                if let help = problem ?? (canRecord ? LiveRecordingList.emptyHelp : nil) {
                    Text(verbatim: help).font(.system(size: 26)).foregroundStyle(Color.vividTextBody)
                }
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The remote is never without somewhere to be.
        .contentShape(Rectangle())
        .focusable(!isAway)
        .focused(focus, equals: .playlists(.recordingsEmpty))
        .onMoveCommand { if $0 == (direction == .rightToLeft ? .right : .left) { side.openSidebar() } }
        .onExitCommand { side.closeRecordings() }
        .accessibilityElement(children: .combine)
    }

    private var problem: String? { recordings.playlists.lazy.compactMap { recordings.problems[$0.id] }.first.map(LiveRecordingText.failure) }

    /// The guide's own box: its size, its fill and its ring.
    private struct Box: ButtonStyle {
        /// Its menu is open, so the box stays round it.
        let isHeld: Bool

        func makeBody(configuration: Configuration) -> some View { Look(label: configuration.label, isHeld: isHeld) }

        private struct Look<Content: View>: View {
            let label: Content
            let isHeld: Bool
            @Environment(\.isFocused) private var isFocused
            private var isLit: Bool { isFocused || isHeld }

            var body: some View {
                label
                    .foregroundStyle(Color.white.opacity(isLit ? LiveGuideTone.focused : LiveGuideTone.secondary))
                    .padding(.leading, 12)
                    .padding(.trailing, 24)
                    .frame(width: LivePlaylistGuideMetrics.television.channelFocusBox.width, height: LivePlaylistGuideMetrics.television.channelFocusBox.height)
                    .background {
                        RoundedRectangle(cornerRadius: 30, style: .continuous)
                            .fill(Color(uiColor: LiveGuideTone.box))
                            .strokeBorder(Color.white, lineWidth: 4)
                            .opacity(isLit ? 1 : 0)
                    }
            }
        }
    }

    // MARK: A row's menu

    private func menu(_ row: LiveRecordingList.Row, top: CGFloat) -> some View {
        let groups = TVLiveRecordings.rows(for: row), height = TVLiveChannelMenu.height(rows: groups.joined().count, groups: groups.count)
        return VStack(spacing: 0) {
            ForEach(groups.indices, id: \.self) { index in
                if index > 0 { TVLivePlaylistMenu.Line() }
                ForEach(groups[index], id: \.self) { action in
                    Button { perform(action, on: row) } label: {
                        HStack {
                            Text(verbatim: action.title)
                            Spacer(minLength: 12)
                            TVLivePlaylistMenu.Symbol(name: action.symbol)
                        }
                    }
                    .buttonStyle(TVLivePlaylistMenu.RowStyle())
                    .focused(focus, equals: .playlists(.recordingAction(action)))
                }
            }
        }
        .modifier(TVLivePlaylistMenu.Panel { closeMenu() })
        .padding(.leading, Self.canvas.minX + Self.headingWidth + 200)
        .padding(.top, max(40, min(top, TVLiveSidebarLayout.screen.height - 40 - height)))
    }

    private func hold(_ row: LiveRecordingList.Row) {
        guard !TVLiveRecordings.rows(for: row).isEmpty else { return }
        model.hold(row, top: tops[row.id] ?? Self.canvas.midY)
        side.recordingsChanged()
    }

    private func closeMenu() {
        model.closeMenu()
        side.recordingsChanged()
    }

    private func perform(_ action: TVLiveRecordings.MenuRow, on row: LiveRecordingList.Row) {
        // Only a delete is asked about: the file goes for everyone.
        if action == .act(.delete) { model.asksAbout = row }
        if model.menu != nil { closeMenu() }
        switch action {
        case .fromStart: RecordingPlayback.play(row.recording, in: row.playlistID, fromStart: true, router: router)
        case .act(.delete): break
        case .act: LiveRecordingList.perform(row)
        }
    }

    private func press(_ row: LiveRecordingList.Row) {
        switch LiveRecordingList.press(row) {
        case .play: RecordingPlayback.play(row.recording, in: row.playlistID, fromStart: false, router: router)
        case .channel(let channel): side.broadcasts.press(channel)
        case .menu: hold(row)
        }
    }
}
#endif
