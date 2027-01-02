#if os(tvOS)
import SwiftUI

/// Live on Apple TV: the preview and the focused title over the guide.
///
/// The page reads left to right, as time does. On the left is what's
/// playing and what's on; on the right, whatever is in focus and the rest of
/// the evening. Choosing and setting up a channel happen where the guide is,
/// so there is no other page to go to and come back from.
struct TVLivePage: View {
    let focusRequest: Int
    let isTopMenuFocused: Bool
    let onTopMenuFocusRequest: () -> Void

    /// Everything on the page that can take focus. The guide is one target.
    enum Target: Hashable {
        case guide
        case menu(TVLiveModel.MenuAction)
        case search
        case clearSearch
        case retry
        case kind(LiveSource.Kind)
        case tile(String)
        case option(TVLiveSetup.Row)
        /// A row of the VoiceOver list, by channel, or "add".
        case list(String)
        /// The sidebar and a playlist's guide: nothing has it without a
        /// playlist.
        case playlists(TVLivePlaylists.Target)
    }

    @State private var model: TVLiveModel
    @State private var playback = LivePlayback.shared
    @State private var store = LiveStore.shared
    @State private var lastAppliedFocusRequest = 0
    @FocusState private var target: Target?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `model` is the page's own unless a test brings one to drive.
    init(focusRequest: Int, isTopMenuFocused: Bool, onTopMenuFocusRequest: @escaping () -> Void,
         model: TVLiveModel = TVLiveModel()) {
        self.focusRequest = focusRequest
        self.isTopMenuFocused = isTopMenuFocused
        self.onTopMenuFocusRequest = onTopMenuFocusRequest
        _model = State(initialValue: model)
    }

    private static let screen = CGSize(width: 1920, height: 1080)
    static let previewRadius: CGFloat = 21.75

    var body: some View {
        // A playlist's channels play in a player of their own, in the same
        // preview. Without a playlist this host draws nothing, but it's always
        // here: Vivid's own channels play inside it, and have to play on when
        // the first playlist arrives or the last one goes.
        LiveBroadcastHost {
            LivePlayerHost {
                page
            }
        }
    }

    private var page: some View {
        let zone = model.zone
        let onDesk = zone == .picker || zone == .setup
        return ZStack(alignment: .topLeading) {
            // Always black, whatever Theme Mode shows behind the other tabs.
            Color.black
            TVLivePoster(model: model)
                .padding(.leading, 90)
                .padding(.top, 80)
            TVLiveInfoPanel(model: model)
                .padding(.leading, 90 + TVLivePoster.size.width + 50)
                .padding(.top, 80)
            preview
                .padding(.leading, Self.screen.width - 90 - 720)
                .padding(.top, 80)
            guide
                .frame(width: TVLiveModel.canvasFrame.width, height: TVLiveModel.canvasFrame.height)
                .overlay(alignment: .bottom) { TVLiveLoopHint(isShown: model.isAtEnd && !voiceOver) }
                .padding(.leading, TVLiveModel.canvasFrame.minX)
                .padding(.top, TVLiveModel.canvasFrame.minY)
                .opacity(onDesk ? 0 : 1)
                .accessibilityHidden(onDesk)
            if onDesk {
                desk
                    .frame(width: Self.screen.width - 90, height: Self.screen.height - 512, alignment: .topLeading)
                    .padding(.leading, 90)
                    .padding(.top, 512)
                    .transition(.opacity)
            }
            if let menu = model.menu {
                if menu.groups != nil {
                    // As they are now: another device can change them while
                    // this is open.
                    let groups = TVLiveGroupMenu.actions(for: menu.channel.id, in: .shared)
                    TVLiveGroupMenu(actions: groups, focus: $target) { model.perform($0, on: menu.channel) } close: { model.closeMenu() }
                        .padding(.leading, TVLivePlaylistMenu.leading)
                        .padding(.top, max(40, min(menu.rowTop, Self.screen.height - 40 - TVLiveGroupMenu.height(groups))))
                } else {
                    let view = TVLiveChannelMenu(model: model, menu: menu, focus: $target)
                    view
                        // A little inside the row's words, as a playlist's is.
                        .padding(.leading, TVLivePlaylistMenu.leading)
                        .padding(.top, max(0, min(menu.rowTop, Self.screen.height - 40 - view.height)))
                }
            }
            // The sidebar and the playlists' sections. Without a playlist
            // there is nothing here, and the page is as it was.
            if TVLivePlaylists.isOffered {
                TVLivePlaylistLayer(page: model, focus: $target, isTopMenuFocused: isTopMenuFocused, onTopBar: onTopMenuFocusRequest)
            }
        }
        .frame(width: Self.screen.width, height: Self.screen.height, alignment: .topLeading)
        .animation(reduceMotion ? nil : .easeInOut(duration: VividTheme.slowDuration), value: onDesk)
        .ignoresSafeArea()
        .onAppear {
            // Live doesn't scroll, so it never tucks the notch itself.
            TVTopMenuTuck.shared.report(scrolledDown: false)
            model.onTopBar = onTopMenuFocusRequest
            model.appeared()
            applyFocusRequest()
        }
        .onDisappear { model.disappeared() }
        .onChange(of: focusRequest) { applyFocusRequest() }
        .onChange(of: isTopMenuFocused) { _, inBar in
            if inBar { model.leftForTopBar() }
        }
        .onChange(of: target) { old, new in
            if (old == .guide) != (new == .guide) { model.guideFocusChanged(new == .guide) }
            if case .list(let id)? = new { model.listed(id) }
        }
        .onChange(of: model.focusClaim) { claimFocus() }
        .onChange(of: playback.channelID) { model.playbackChanged() }
        .onChange(of: playback.isFullScreen) { _, isFullScreen in
            // Back from full screen: the guide has the remote again.
            if !isFullScreen { claimFocus() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.becameActive() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            model.clockStyleChanged()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in
            model.clockStyleChanged()
        }
        .onChange(of: voiceOver) { claimFocus() }
    }

    /// The preview's place. The player grows out of it and shrinks back.
    private var preview: some View {
        Color.clear
            .frame(width: 720, height: 405)
            .livePreviewSlot(cornerRadius: Self.previewRadius)
            .overlay {
                RoundedRectangle(cornerRadius: Self.previewRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.17), lineWidth: 1.5)
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var guide: some View {
        if voiceOver {
            TVLiveAccessibleList(model: model, focus: $target, onTopBar: onTopMenuFocusRequest)
                .disabled(model.zone != .guide || model.isStoodDown)
        } else {
            TVLiveGuide(model: model, isFocused: target == .guide)
                .focused($target, equals: .guide)
                // Disabled under the menu and the picker, so they own focus,
                // and under the playlists' sidebar and sections.
                .disabled(model.zone != .guide || model.isStoodDown)
        }
    }

    @ViewBuilder
    private var desk: some View {
        if let setup = model.setup, model.zone == .setup {
            TVLiveSetup(model: model, setup: setup, focus: $target)
        } else {
            TVLiveAddTray(model: model, focus: $target)
        }
    }

    // MARK: Focus

    /// Each request from the shell lands once.
    private func applyFocusRequest() {
        guard focusRequest > 0, focusRequest != lastAppliedFocusRequest, !isTopMenuFocused else { return }
        lastAppliedFocusRequest = focusRequest
        claimFocus()
    }

    /// Hands focus to what the page's current zone owns. It goes on the
    /// next turn of the run loop, when a zone that has just appeared or
    /// been enabled can take it.
    private func claimFocus() {
        DispatchQueue.main.async {
            guard !playback.isFullScreen else { return }
            target = defaultTarget()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                if target == nil, !isTopMenuFocused, !playback.isFullScreen { target = defaultTarget() }
            }
        }
    }

    private func defaultTarget() -> Target {
        // The sidebar or a playlist's section has the remote.
        if model.isStoodDown, let theirs = model.playlistSide?.defaultTarget(voiceOver: voiceOver) { return .playlists(theirs) }
        switch model.zone {
        case .guide:
            guard voiceOver else { return .guide }
            if let id = model.rememberedChannel, store.channel(id) != nil { return .list(id) }
            return .list(store.channels.first?.id ?? "add")
        case .menu:
            if let first = model.menu?.groups?.first?.first { return .playlists(.menu(first)) }
            return .menu(.startOver)
        case .setup:
            return .option(.commit)
        case .picker:
            let candidates = model.catalogue.candidates
            if let start = model.pickerStart, candidates.contains(where: { $0.id == start }) { return .tile(start) }
            if let fresh = candidates.first(where: { !store.contains($0.source) }) ?? candidates.first {
                return .tile(fresh.id)
            }
            return model.query.isEmpty ? .kind(model.kind) : .clearSearch
        }
    }
}
#endif
