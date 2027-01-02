#if os(tvOS)
import SwiftUI

/// Everything Live gains with a playlist, drawn over the page: the grabber
/// and the sidebar, and a playlist's or Favourites' own top half and guide in
/// the place of the page's.
///
/// The page only makes this once there is a playlist. With My Channels
/// showing and the sidebar closed, all it adds is the grabber.
struct TVLivePlaylistLayer: View {
    let page: TVLiveModel
    var focus: FocusState<TVLivePage.Target?>.Binding
    let isTopMenuFocused: Bool
    let onTopBar: () -> Void

    @State private var side: TVLivePlaylists
    @State private var broadcasts = LiveBroadcastPlayback.shared
    @State private var own = LivePlayback.shared
    @State private var isAddingPlaylist = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    init(page: TVLiveModel, focus: FocusState<TVLivePage.Target?>.Binding, isTopMenuFocused: Bool, onTopBar: @escaping () -> Void) {
        self.page = page
        self.focus = focus
        self.isTopMenuFocused = isTopMenuFocused
        self.onTopBar = onTopBar
        _side = State(initialValue: TVLivePlaylists(page: page))
    }

    private static let screen = TVLiveSidebarLayout.screen

    /// As the groups are now: another device can change them while this is
    /// open.
    private func groupMenu(_ menu: TVLivePlaylists.Menu) -> some View {
        let groups = side.groupActions(for: menu.item)
        let top = max(40, min(menu.rowTop, Self.screen.height - 40 - TVLiveGroupMenu.height(groups)))
        return TVLiveGroupMenu(actions: groups, focus: focus) { side.perform($0, on: menu.item) } close: { side.closeMenu() }
            .padding(.leading, TVLivePlaylistMenu.leading)
            .padding(.top, top)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if side.section != .library {
                section
            }
            if let recordings = side.recordings {
                TVLiveRecordingsView(side: side, model: recordings, focus: focus, isAway: side.zone != .recordings)
            }
            if voiceOver {
                sidebarButton
            }
            TVLiveSidebar(side: side, focus: focus, isNear: isNear, isHidden: isGrabberHidden)
            if let menu = side.menu {
                if menu.isGroups {
                    groupMenu(menu)
                } else {
                    let view = TVLivePlaylistMenu(side: side, menu: menu, focus: focus)
                    view
                        .padding(.leading, TVLivePlaylistMenu.leading)
                        .padding(.top, max(40, min(menu.rowTop, Self.screen.height - 40 - view.height)))
                }
            }
        }
        .frame(width: Self.screen.width, height: Self.screen.height, alignment: .topLeading)
        // Add Playlist, the sidebar's last row, opens the form Settings > Live
        // opens, over the page.
        .liveAddPlaylist(isPresented: $isAddingPlaylist) { side.added($0) }
        .onChange(of: isAddingPlaylist) { _, isOpen in
            if !isOpen { side.formClosed() }
        }
        .onAppear {
            side.onTopBar = onTopBar
            side.onAddPlaylist = { isAddingPlaylist = true }
            side.appeared()
        }
        .onDisappear { side.disappeared() }
        .onChange(of: side.section) { side.sectionChanged() }
        .onChange(of: voiceOver) { _, isOn in side.voiceOverChanged(isOn) }
        .onChange(of: focus.wrappedValue) { _, target in side.focusChanged(to: target) }
        .onChange(of: isTopMenuFocused) { _, inBar in
            if inBar { side.leftForTopBar() }
        }
        .onChange(of: broadcasts.channelID) { side.playbackChanged() }
        .onChange(of: broadcasts.programme) { side.playbackChanged() }
        .onChange(of: own.channelID) { side.playbackChanged() }
        .onChange(of: broadcasts.isFullScreen) { _, isFullScreen in
            // Back from full screen: the guide has the remote again.
            guard !isFullScreen else { return }
            page.claimFocusForPlaylists()
            side.returnedFromFullScreen()
            // Full screen's own list of them may have stopped this one's.
            if side.past?.past.state == .empty { side.past?.refresh() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { side.becameActive() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            side.clockStyleChanged()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in
            side.clockStyleChanged()
        }
    }

    /// A playlist's or Favourites' top half and guide, over the page's own,
    /// which stay where they are underneath. The preview is the page's.
    @ViewBuilder
    private var section: some View {
        TVLivePlaylistPoster(side: side)
            .padding(.leading, 90)
            .padding(.top, 80)
        TVLivePlaylistInfo(side: side)
            .background(Color.black)
            .padding(.leading, 90 + TVLivePoster.size.width + 50)
            .padding(.top, 80)
        ZStack(alignment: .topLeading) {
            // It stays where it is under Past Programmes, for the way back.
            guide
                .overlay(alignment: .bottom) { TVLiveLoopHint(isShown: side.isAtEnd && !voiceOver) }
                .opacity(side.zone == .past ? 0 : 1)
                .accessibilityHidden(side.zone == .past)
            if side.zone == .past, let past = side.past {
                TVLivePastView(side: side, list: past, focus: focus)
            }
        }
        .frame(width: TVLiveModel.canvasFrame.width, height: TVLiveModel.canvasFrame.height, alignment: .topLeading)
        .background(Color.black)
        .padding(.leading, TVLiveModel.canvasFrame.minX)
        .padding(.top, TVLiveModel.canvasFrame.minY)
    }

    @ViewBuilder
    private var guide: some View {
        if voiceOver {
            TVLivePlaylistAccessibleList(side: side, focus: focus, onTopBar: onTopBar)
                .disabled(side.zone != .guide)
        } else {
            TVLivePlaylistGuide(side: side, isFocused: focus.wrappedValue == .playlists(.guide))
                .focused(focus, equals: .playlists(.guide))
                // Disabled under the sidebar and the menu, so they own focus.
                .disabled(side.zone != .guide)
        }
    }

    /// With VoiceOver the guides are lists of ordinary buttons, so the way
    /// into the sidebar is one too, where the grabber is.
    private var sidebarButton: some View {
        VStack {
            Button { side.openSidebar() } label: {
                Image(systemName: "sidebar.leading")
                    .font(.system(size: 26, weight: .medium))
                    .frame(width: 44, height: 120)
            }
            .buttonStyle(.plain)
            .focused(focus, equals: .playlists(.sidebarButton))
            .accessibilityLabel(Text("Sidebar", comment: "Live with VoiceOver: opens the list of sections, favourites and playlists"))
        }
        .frame(width: 52, height: TVLiveModel.canvasFrame.height)
        .focusSection()
        // As Back does in the list beside it, so it isn't left to the app.
        .onExitCommand { side.zone == .own ? page.back() : side.back() }
        .padding(.leading, 4)
        .padding(.top, TVLiveModel.canvasFrame.minY)
        .disabled(side.zone == .sidebar || side.zone == .menu || isGrabberHidden || page.zone == .menu)
    }

    /// Left opens the sidebar from the guide's first column, a channel and
    /// what's on it, and from Add Channel.
    private var isNear: Bool {
        guard !isTopMenuFocused else { return false }
        if side.zone == .recordings { return true }
        if side.zone == .guide { return side.isOnFirstStop && !side.isEditingOrder }
        guard side.zone == .own, page.zone == .guide else { return false }
        // The box isn't observed, but the words above the guide change with
        // every stop it makes.
        _ = page.subject
        guard let box = page.focus else { return false }
        if case .programme = box { return false }
        return true
    }

    /// Choosing and setting up a channel take the guide's place, and so does
    /// Past Programmes, so there's nothing to open the sidebar from.
    private var isGrabberHidden: Bool {
        page.zone == .picker || page.zone == .setup || side.zone == .past
    }
}
#endif
