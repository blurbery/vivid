#if os(tvOS)
import SwiftUI
import UIKit

/// Live's sidebar on Apple TV: a slim grabber at the page's leading edge,
/// and the glass panel that opens out of it and closes back into it.
///
/// It goes over the page, which stays where it is and isn't dimmed. What's
/// in the panel are ordinary buttons, a native focus zone as the channel's
/// menu is, and the guide under it is disabled while it's open.
struct TVLiveSidebar: View {
    let side: TVLivePlaylists
    var focus: FocusState<TVLivePage.Target?>.Binding
    /// A Left press would open it now: the grabber says so.
    let isNear: Bool
    /// Nothing to open it from, as while a channel is being chosen.
    let isHidden: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    /// The page's top edge on the screen.
    @State private var pageTop: CGFloat = 0

    var body: some View {
        let isOpen = side.isSidebarOpen
        // With Reduce Motion nothing grows: the panel fades at its full size.
        let glass = TVLiveSidebarGlass(progress: reduceMotion || isOpen ? 1 : 0, presence: reduceMotion && !isOpen ? 0 : 1,
                           grabberTone: isHidden ? 0 : isNear ? TVLiveSidebarLayout.grabberNear : TVLiveSidebarLayout.grabberRest,
                           pageTop: pageTop, isStill: reduceMotion, isMirrored: direction == .rightToLeft) {
            if side.isSidebarMounted {
                ZStack(alignment: .topLeading) {
                    if let editing = side.editing {
                        TVLiveSidebarEditPanel(side: side, editing: editing, focus: focus)
                            .disabled(!isOpen)
                            .transition(.opacity)
                    } else {
                        TVLiveSidebarList(side: side, focus: focus)
                            // Under its own menu too, so that owns focus.
                            .disabled(!isOpen || side.sidebarMenu != nil)
                            .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: side.editing != nil)
            }
        }
        return ZStack(alignment: .topLeading) {
            glass
            if let menu = side.sidebarMenu {
                let view = TVLiveSidebarMenu(side: side, menu: menu, focus: focus)
                view
                    .padding(.leading, TVLiveSidebarMenu.leading)
                    .padding(.top, TVLiveSidebarMenu.top(row: menu.rowTop, height: view.height) - pageTop)
            }
        }
        .animation(Self.motion(opening: isOpen, reduced: reduceMotion), value: isOpen)
        .animation(.easeInOut(duration: 0.25), value: isNear)
        .animation(.easeInOut(duration: 0.25), value: isHidden)
        // The panel keeps its margins from the screen's own edges, wherever
        // the shell has put the page.
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { top in
            pageTop = top
        }
    }

    /// The design's springs: a little life on the way open, none on the way
    /// back, so it closes into the grabber and stops.
    static func motion(opening: Bool, reduced: Bool) -> Animation {
        if reduced { return .easeOut(duration: 0.2) }
        return .spring(response: 0.5, dampingFraction: opening ? 0.86 : 1)
    }
}

/// The glass at one moment of opening, drawn from `TVLiveSidebarLayout`.
private struct TVLiveSidebarGlass<Content: View>: View, Animatable {
    var progress: CGFloat
    /// The whole panel's opacity, which is all that moves with Reduce Motion.
    var presence: CGFloat
    var grabberTone: Double
    let pageTop: CGFloat
    /// Reduce Motion: the grabber keeps its place and only fades.
    let isStill: Bool
    let isMirrored: Bool
    @ViewBuilder let content: Content

    nonisolated var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, Double>> {
        get { AnimatablePair(progress, AnimatablePair(presence, grabberTone)) }
        set {
            progress = newValue.first
            presence = newValue.second.first
            grabberTone = newValue.second.second
        }
    }

    var body: some View {
        let layout = TVLiveSidebarLayout(progress: progress, pageTop: pageTop)
        let panel = TVLiveSidebarLayout.panel.offsetBy(dx: 0, dy: -pageTop)
        let shape = RoundedRectangle(cornerRadius: layout.radius, style: .continuous)
        // What's inside stays where it will rest on screen while the glass
        // grows over it.
        let hold = panel.minX - layout.glass.minX + layout.contentShift
        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: layout.glass.width, height: layout.glass.height)
                .glassEffect(.regular, in: shape)
                .overlay { shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1) }
                .shadow(color: .black.opacity(0.55 * layout.shadowOpacity), radius: 35, y: 24)
                .opacity(layout.glassOpacity * presence)
                .padding(.leading, layout.glass.minX)
                .padding(.top, layout.glass.minY)
                .accessibilityHidden(true)
            // Revealed through a mask, not faded: a row that is fully clear
            // can't take focus, and the panel has the remote from the moment
            // it starts to open.
            content
                .frame(width: panel.width, height: panel.height, alignment: .topLeading)
                .offset(x: isMirrored ? -hold : hold, y: panel.minY - layout.glass.minY)
                .frame(width: layout.glass.width, height: layout.glass.height, alignment: .topLeading)
                .mask { shape.fill(Color.black.opacity(layout.contentOpacity * presence)) }
                .padding(.leading, layout.glass.minX)
                .padding(.top, layout.glass.minY)
            let grabber = isStill ? TVLiveSidebarLayout.grabber : layout.grabberFrame
            Capsule()
                .fill(Color.white)
                .frame(width: grabber.width, height: grabber.height)
                .opacity(grabberTone * (isStill ? 1 - presence : layout.grabberOpacity))
                .padding(.leading, grabber.minX)
                .padding(.top, grabber.minY)
                .accessibilityHidden(true)
        }
        .frame(width: TVLiveSidebarLayout.screen.width, height: TVLiveSidebarLayout.screen.height, alignment: .topLeading)
    }
}

/// What the panel holds: Sort, then My Channels, Favourites, each playlist
/// with its categories exactly as it names them, Add Playlist and Edit
/// Sidebar.
private struct TVLiveSidebarList: View {
    let side: TVLivePlaylists
    var focus: FocusState<TVLivePage.Target?>.Binding

    @State private var isScrolled = false
    /// How many whole turns the refresh symbol has made.
    @State private var turns = 0.0
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private static let rowHeight: CGFloat = 68

    var body: some View {
        let rows = side.sidebar.rows
        let current = side.sidebar.currentRow
        VStack(alignment: .leading, spacing: 0) {
            // Up from Sort stops here, and never reaches the top bar.
            TVLiveFocusWall().frame(height: 2)
            // Sort, and at the row's other end the quick refresh. Up from
            // the rows lands on Sort, and Right from Sort on the button.
            HStack(spacing: 12) {
                sort
                Spacer(minLength: 0)
                refresh
            }
            .frame(height: 60)
            .padding(.horizontal, 10)
            .focusSection()
            .defaultFocus(focus, .playlists(.sort), priority: .userInitiated)
            .padding(.top, 24)
            .padding(.bottom, 14)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in
                            Button { side.choose(row) } label: {
                                HStack(spacing: 18) {
                                    if let symbol = row.symbol {
                                        Image(systemName: symbol)
                                            .font(.system(size: 30, weight: .medium))
                                            .frame(width: 30)
                                            .accessibilityHidden(true)
                                    }
                                    Text(verbatim: row.title).frame(maxWidth: .infinity, alignment: .leading)
                                    // Beside another pinned one with its name.
                                    if let playlist = row.playlist {
                                        Text(verbatim: playlist).font(.system(size: 22, weight: .medium)).opacity(0.6)
                                    }
                                    if let isClosed = row.isClosed {
                                        Image(systemName: "chevron.down")
                                            .font(.system(size: 22, weight: .medium))
                                            .opacity(0.6)
                                            .rotationEffect(.degrees(isClosed ? (direction == .rightToLeft ? 90 : -90) : 0))
                                            .frame(width: 30)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .padding(.leading, 22)
                                .padding(.trailing, 24)
                            }
                            .buttonStyle(RowStyle(isCurrent: row.id == current, isQuiet: row.id == .addPlaylist,
                                                  isHeld: side.sidebarMenu?.row.id == row.id) { side.sidebarRowTop = $0 })
                            .focused(focus, equals: .playlists(.row(row.id)))
                            // Right is the way back to the guide, as Back is.
                            .onMoveCommand { if $0 == trailing { side.closeSidebar() } }
                            // A press chooses and a hold shows the row's
                            // menu, as a channel's does.
                            .highPriorityGesture(LongPressGesture(minimumDuration: TVLiveGuide.holdDuration).onEnded { _ in side.holdSidebar(row) })
                            .accessibilityActions {
                                if voiceOver {
                                    ForEach(TVLiveSidebarMenu.spokenActions(for: row, in: side.sidebar)) { action in
                                        Button(action.title) { side.perform(action, on: row) }
                                    }
                                }
                            }
                            .accessibilityValue(Text(verbatim: row.isClosed.map(LiveSidebarModel.state) ?? (row.isPinned ? LiveSidebarModel.pinnedState : "")))
                            .accessibilityAddTraits(row.id == current ? .isSelected : [])
                            .padding(.top, row.hasGapAbove ? 16 : 0)
                            .id(row.id)
                        }
                        editRow
                    }
                    // Room for the last row to clear the fade.
                    .padding(.bottom, 30)
                }
                .scrollIndicators(.hidden)
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 2 } action: { _, scrolled in
                    isScrolled = scrolled
                }
                .mask { TVLiveSidebarFade(isScrolled: isScrolled) }
                // The current section is in view as it opens, and in the
                // middle of a long list, next to where the viewer was.
                .onAppear { proxy.scrollTo(side.sidebarRow, anchor: .center) }
                // A row that was moved to the top may not even exist where it
                // is now, and focus is about to go to it.
                .onChange(of: side.reveals) { proxy.scrollTo(side.sidebarRow) }
            }
            TVLiveFocusWall().frame(height: 2)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .focusSection()
        .onExitCommand { side.closeSidebar() }
        // A row can go from another device, with focus on it.
        .onChange(of: rows) { old, new in side.sidebarChanged(from: old, to: new) }
        .accessibilityAddTraits(.isModal)
    }

    /// The last row, quiet as Add Playlist is: the way back to what's hidden
    /// for someone who hasn't found that a row can be held.
    private var editRow: some View {
        Button { side.startEditing() } label: {
            HStack(spacing: 18) {
                Image(systemName: TVLiveSidebarMenu.Action.edit.symbol)
                    .font(.system(size: 30, weight: .medium))
                    .frame(width: 30)
                    .accessibilityHidden(true)
                Text(verbatim: TVLiveSidebarMenu.Action.edit.title)
                Spacer(minLength: 0)
            }
            .padding(.leading, 22)
            .padding(.trailing, 24)
        }
        .buttonStyle(RowStyle(isCurrent: false, isQuiet: true))
        .focused(focus, equals: .playlists(.editSidebar))
        .onMoveCommand { if $0 == trailing { side.closeSidebar() } }
    }

    /// Towards the guide.
    private var trailing: MoveCommandDirection { direction == .rightToLeft ? .left : .right }

    /// The quick refresh: every playlist and its guide, with the one that's
    /// showing first. Its symbol turns while that runs and finishes its turn
    /// before it stops; with Reduce Motion it dims instead.
    private var refresh: some View {
        Button { side.refreshEverything() } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 24, weight: .semibold))
                .rotationEffect(.degrees(turns * 360))
                .opacity(reduceMotion && side.isRefreshing ? 0.4 : 1)
                .accessibilityHidden(true)
        }
        .buttonStyle(RoundStyle())
        .focused(focus, equals: .playlists(.refresh))
        // Right from the button closes the panel, as it does from the rows.
        .onMoveCommand { if $0 == trailing { side.closeSidebar() } }
        .accessibilityLabel(Text("Refresh", comment: "Live's sidebar: reads every playlist and its guide again"))
        .task(id: side.isRefreshing) { await turn() }
    }

    /// One whole turn, then another for as long as the refresh runs and the
    /// panel shows. The wait is a clock's and not the animation's own end: a
    /// view that has gone ends its animations at once, so a turn that asked
    /// for the next as it ended went round for ever and froze the app.
    private func turn() async {
        guard side.isRefreshing, !reduceMotion else { return }
        while !Task.isCancelled {
            withAnimation(.linear(duration: 0.8)) { turns += 1 }
            try? await Task.sleep(for: .milliseconds(800))
        }
    }

    /// Round glass, as tall as Sort. Light with dark ink in focus, as every
    /// row here is.
    private struct RoundStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            Label(label: configuration.label)
        }

        private struct Label<Content: View>: View {
            let label: Content
            @Environment(\.isFocused) private var isFocused

            var body: some View {
                label
                    .foregroundStyle(isFocused ? Color.black : Color.vividTextPrimary)
                    .frame(width: 56, height: 56)
                    .background { Circle().fill(Color(white: 236 / 255).opacity(isFocused ? 1 : 0)) }
                    .glassEffect(.regular, in: Circle())
            }
        }
    }

    /// The shape of the Sort control on library pages, as a plain fill: it
    /// sits on glass, so it isn't glass itself. A press changes the order in
    /// place, and focus stays on it.
    private var sort: some View {
        let order = side.sidebar.sort.title
        return Button { side.sidebar.stepSort() } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 24, weight: .semibold))
                    .accessibilityHidden(true)
                Text("Sort", comment: "Live's sidebar: the control that changes the order of a playlist's categories")
                SortValue(text: order)
            }
        }
        .buttonStyle(SortStyle())
        .focused(focus, equals: .playlists(.sort))
        .accessibilityLabel(Text("Sort By"))
        .accessibilityValue(Text(verbatim: order))
    }

    private struct SortValue: View {
        let text: String
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            Text(verbatim: text)
                .fontWeight(.medium)
                .foregroundStyle(isFocused ? Color.black.opacity(0.6) : Color.white.opacity(0.6))
        }
    }

    private struct SortStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            Label(label: configuration.label)
        }

        private struct Label<Content: View>: View {
            let label: Content
            @Environment(\.isFocused) private var isFocused

            var body: some View {
                label
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(isFocused ? Color.black : Color.vividTextPrimary)
                    .lineLimit(1)
                    .padding(.horizontal, 26)
                    .frame(height: 56)
                    .background {
                        Capsule().fill(isFocused ? Color(white: 236 / 255) : Color.white.opacity(0.08))
                        Capsule().strokeBorder(Color.white.opacity(isFocused ? 0 : 0.09), lineWidth: 1)
                    }
            }
        }
    }

    private struct RowStyle: ButtonStyle {
        let isCurrent: Bool
        let isQuiet: Bool
        /// Its menu is open.
        var isHeld = false
        /// Where the row that has focus is on the screen, for its menu.
        var onTop: (CGFloat) -> Void = { _ in }

        func makeBody(configuration: Configuration) -> some View {
            Label(label: configuration.label, isCurrent: isCurrent, isQuiet: isQuiet, isHeld: isHeld, onTop: onTop)
        }

        private struct Label<Content: View>: View {
            let label: Content
            let isCurrent: Bool
            let isQuiet: Bool
            let isHeld: Bool
            let onTop: (CGFloat) -> Void
            @Environment(\.isFocused) private var isFocused

            var body: some View {
                let isFocused = isFocused
                label
                    .font(.system(size: 28, weight: .medium))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(isFocused ? Color.black : isQuiet ? Color.white.opacity(0.6) : Color.vividTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: TVLiveSidebarList.rowHeight)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        // The current section keeps a quiet fill once focus
                        // has moved off it.
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(isFocused ? Color(white: 236 / 255) : Color.white.opacity(isHeld ? 0.2 : isCurrent ? 0.13 : 0))
                    }
                    .onGeometryChange(for: CGFloat?.self) { isFocused ? $0.frame(in: .global).minY : nil } action: { top in
                        if let top { onTop(top) }
                    }
            }
        }
    }
}

/// The list fades out over its last stretch, and over its first once it has
/// scrolled.
struct TVLiveSidebarFade: View {
    let isScrolled: Bool

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(isScrolled ? 0 : 1), .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 22)
            Color.black
            LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 44)
        }
    }
}

/// A line the focus engine can't cross. It can take focus, so a move
/// towards it finds it before anything further away, and it turns every
/// such move down, so focus stays where it was.
struct TVLiveFocusWall: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { Wall() }
    func updateUIView(_ view: UIView, context: Context) {}

    private final class Wall: UIView {
        override var canBecomeFocused: Bool { true }
        override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
            context.nextFocusedView !== self
        }
    }
}
#endif
