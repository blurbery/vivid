#if os(iOS)
import SwiftUI

/// What the sidebar holds: Sort, then the sections, or Edit Sidebar in their
/// place. It's laid out once at the open panel's size, and the glass is opened
/// over it.
struct LiveTouchSidebarList: View {
    /// From the panel's top to Sort, which clears the status bar.
    let contentTop: CGFloat
    /// Where its rows are, for the menu a held one opens.
    let places: LiveTouchSidebarPlaces
    let onChoose: (LiveSidebarModel.Row) -> Void
    let onEdit: () -> Void

    /// From the panel's side to its rows.
    static let margin: CGFloat = 14
    private static let space = "live.sidebar"

    @State private var stage = LiveTouchSidebarStage.shared
    @State private var isScrolled = false
    @State private var isEditorScrolled = false
    @AccessibilityFocusState private var spoken: LiveSidebarModel.Row.ID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let model = stage.model
        let isEditing = stage.isEditing
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                HStack(spacing: 8) {
                    LiveTouchSidebarSort(model: model, onEdit: onEdit)
                    Spacer(minLength: 0)
                    LiveTouchSidebarRefresh()
                }
                .modifier(LiveTouchSidebarOutOfReach(isOut: isEditing))
                if isEditing {
                    LiveTouchSidebarEditHeader { stage.stopEditing() }
                        .transition(.opacity)
                }
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 2)
            .padding(.bottom, 6)
            ZStack {
                sections(model)
                    .modifier(LiveTouchSidebarOutOfReach(isOut: isEditing))
                if isEditing {
                    LiveTouchSidebarEditor(model: model, start: stage.editStart, isScrolled: $isEditorScrolled)
                        .mask { LiveTouchSidebarFade(fadesTop: isEditorScrolled) }
                        .transition(.opacity)
                        .onDisappear { isEditorScrolled = false }
                }
            }
        }
        .animation(.easeOut(duration: 0.22), value: isEditing)
        .padding(.horizontal, Self.margin)
        .padding(.bottom, 10)
        .padding(.top, contentTop)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(.named(Self.space))
        .environment(\.colorScheme, .dark)
    }

    private func sections(_ model: LiveSidebarModel) -> some View {
        let rows = model.rows
        let current = model.currentRow
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        LiveTouchSidebarRowView(title: row.title, symbol: row.symbol, isQuiet: row.id == .addPlaylist,
                                                isCurrent: row.id == current, note: row.playlist, isPinned: row.isPinned, isClosed: row.isClosed) { onChoose(row) }
                            .accessibilityActions { actions(row, in: model) }
                            .accessibilityFocused($spoken, equals: row.id)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { places.set($0, for: row.id) }
                            .onAppear { places.appeared(row.id) }
                            .onDisappear { places.disappeared(row.id) }
                            .padding(.top, row.hasGapAbove ? 10 : 0)
                            .id(row.id)
                    }
                    // How hidden things are found again by someone who was
                    // never told about the menus.
                    LiveTouchSidebarRowView(title: LiveTouchSidebarWords.edit, symbol: LiveTouchSidebarWords.editSymbol, isQuiet: true,
                                            isCurrent: false, action: onEdit)
                }
                .padding(.bottom, 20)
                .animation(reduceMotion ? nil : .timingCurve(0.22, 0.8, 0.24, 1, duration: 0.3), value: stage.glides)
            }
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 0.5 } action: { _, scrolled in
                isScrolled = scrolled
            }
            .mask { LiveTouchSidebarFade(fadesTop: isScrolled) }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { places.list = $0 }
            // It opens with the current section in sight, in the middle
            // of a long list, next to where the viewer was.
            .onChange(of: stage.opens) { _, _ in
                proxy.scrollTo(current, anchor: .center)
            }
            // A renamed one has glided to its new place, under A to Z.
            .onChange(of: stage.followed?.time) {
                guard let id = stage.followed?.id else { return }
                withAnimation(reduceMotion ? nil : .timingCurve(0.22, 0.8, 0.24, 1, duration: 0.3)) { proxy.scrollTo(id) }
            }
            // Edit Sidebar can have moved it.
            .onChange(of: stage.isEditing) { _, isEditing in
                guard !isEditing else { return }
                proxy.scrollTo(current, anchor: .center)
            }
        }
    }

    /// The row's menu for VoiceOver, which stays where it was in the list when
    /// the row has gone.
    @ViewBuilder
    private func actions(_ row: LiveSidebarModel.Row, in model: LiveSidebarModel) -> some View {
        if let section = row.section {
            ForEach(LiveTouchSidebarMenu.actions(for: section, in: model), id: \.self) { action in
                Button(action.title) {
                    let place = model.rows.firstIndex { $0.id == row.id }
                    LiveTouchSidebarMenu.perform(action, on: section, titled: row.unchangingTitle, stage: stage, y: places.y(of: row.id))
                    guard action == .hide, let place, let next = model.rows.dropFirst(place).first ?? model.rows.last else { return }
                    Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        spoken = next.id
                    }
                }
            }
        }
    }
}

/// What gives way to Edit Sidebar: it keeps its place, unseen and out of
/// reach of a touch, a keyboard and VoiceOver.
private struct LiveTouchSidebarOutOfReach: ViewModifier {
    let isOut: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isOut ? 0 : 1)
            .allowsHitTesting(!isOut)
            .disabled(isOut)
            .accessibilityHidden(isOut)
    }
}

/// Edit Sidebar's title and Done, in Sort's place.
private struct LiveTouchSidebarEditHeader: View {
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: LiveTouchSidebarWords.edit)
                .vividFont(size: 17, weight: .semibold)
                .foregroundStyle(Color.vividTextPrimary)
                .lineLimit(1)
                .padding(.leading, 10)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button(action: onDone) {
                Text("Done")
                    .vividFont(size: 15, weight: .semibold)
                    .lineLimit(1)
                    .foregroundStyle(Color.vividTextPrimary)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 34)
                    .background(Color.white.opacity(0.08), in: Capsule())
                    .overlay { Capsule().strokeBorder(Color.white.opacity(0.09), lineWidth: 1) }
                    // A finger's worth to press, though it's drawn as tall as Sort.
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(LivePhonePressStyle())
            .hoverEffect(.highlight)
            .layoutPriority(1)
        }
    }
}

/// The list fades out over its last 28 points, and over its first 14 once
/// it's been scrolled.
private struct LiveTouchSidebarFade: View {
    let fadesTop: Bool

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(fadesTop ? 0 : 1), .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 14)
            Color.black
            LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 28)
        }
    }
}

private struct LiveTouchSidebarRowView: View {
    let title: String
    /// Nil for a category, whose name starts where the symbols do.
    let symbol: String?
    /// Add Playlist and Edit Sidebar, which aren't sections.
    let isQuiet: Bool
    let isCurrent: Bool
    /// A pinned category's playlist, beside another with its name.
    var note: String?
    var isPinned = false
    /// A playlist's: its categories are put away, or show under it.
    var isClosed: Bool?
    let action: () -> Void
    @Environment(\.layoutDirection) private var direction

    private var state: String {
        if let isClosed { return LiveSidebarModel.state(isClosed: isClosed) }
        return isPinned ? LiveSidebarModel.pinnedState : ""
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 17))
                        .frame(width: 20)
                        .accessibilityHidden(true)
                }
                // A name too long for the row is cut at its end.
                Text(verbatim: title)
                    .vividFont(size: 17)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let note {
                    Text(verbatim: note).vividFont(size: 13).lineLimit(1).foregroundStyle(Color.vividSecondaryText)
                }
                if let isClosed {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.5))
                        .rotationEffect(.degrees(isClosed ? (direction == .rightToLeft ? 90 : -90) : 0))
                        .frame(width: 20)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(isQuiet ? Color.vividSecondaryText : Color.vividTextPrimary)
            .padding(.leading, 12)
            .padding(.trailing, 14)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(LiveTouchSidebarRowStyle(isCurrent: isCurrent))
        .hoverEffect(.highlight)
        .accessibilityValue(Text(verbatim: state))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

private struct LiveTouchSidebarRowStyle: ButtonStyle {
    let isCurrent: Bool

    func makeBody(configuration: Configuration) -> some View {
        let fill: Double = isCurrent ? 0.13 : configuration.isPressed ? 0.09 : 0
        configuration.label
            .background(Color.white.opacity(fill), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}

/// The quick refresh at the other end of Sort's row: every playlist and its
/// guide again. It's as tall as Sort and drawn in the same fill, because it
/// sits on glass too. Its symbol turns while it works and finishes its turn
/// before stopping; with Reduce Motion it dims instead.
private struct LiveTouchSidebarRefresh: View {
    @State private var refresh = LiveQuickRefresh.shared
    @State private var angle = 0.0
    @State private var isTurning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let turn = 0.8

    var body: some View {
        let working = refresh.isWorking
        Button {
            refresh.start()
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.vividTextPrimary)
                .rotationEffect(.degrees(angle))
                .opacity(reduceMotion && working ? 0.4 : 1)
                .frame(width: 34, height: 34)
                .background(Color.white.opacity(0.08), in: Circle())
                .overlay { Circle().strokeBorder(Color.white.opacity(0.09), lineWidth: 1) }
                // A finger's worth to press, though it's drawn as tall as Sort.
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(LivePhonePressStyle())
        .hoverEffect(.highlight)
        .accessibilityLabel(Text("Refresh"))
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : nil, value: working)
        .onChange(of: working, initial: true) { _, working in
            if working { startTurning() }
        }
    }

    /// One whole turn at a time, for as long as there's work, so it always
    /// stops upright.
    private func startTurning() {
        guard !isTurning, !reduceMotion else { return }
        isTurning = true
        Task {
            repeat {
                withAnimation(.linear(duration: Self.turn)) { angle += 360 }
                try? await Task.sleep(for: .seconds(Self.turn))
            } while refresh.isWorking
            isTurning = false
        }
    }
}

/// Sort, in the shape of the Sort control on library pages. It's a plain
/// fill, not glass, because it sits on glass. The order is one setting for
/// every playlist.
private struct LiveTouchSidebarSort: View {
    let model: LiveSidebarModel
    let onEdit: () -> Void

    var body: some View {
        let sort = model.sort
        Menu {
            Picker(selection: Binding(get: { sort }, set: { model.setSort($0) })) {
                ForEach(model.sorts, id: \.self) { sort in
                    Text(verbatim: sort.title).tag(sort)
                }
            } label: {
                Text("Sort By")
            }
            .pickerStyle(.inline)
            Section {
                Button(action: onEdit) {
                    Label { Text(verbatim: LiveTouchSidebarWords.edit) } icon: { Image(systemName: LiveTouchSidebarWords.editSymbol) }
                }
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityHidden(true)
                Text("Sort", comment: "Live's sidebar: opens the choice of order for a playlist's categories")
                    .vividFont(size: 15, weight: .semibold)
                Text(verbatim: sort.title)
                    .vividFont(size: 15, weight: .medium)
                    .foregroundStyle(Color.vividSecondaryText)
            }
            .lineLimit(1)
            .foregroundStyle(Color.vividTextPrimary)
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .background(Color.white.opacity(0.08), in: Capsule())
            .overlay { Capsule().strokeBorder(Color.white.opacity(0.09), lineWidth: 1) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}
#endif
