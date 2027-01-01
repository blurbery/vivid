import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Holds the Live page and live TV's one player. Goes round `LivePlayerHost`,
/// which does the same for Vivid's own channels, and puts its picture in the
/// same preview slot (`livePreviewSlot(cornerRadius:)`).
///
/// It's always there, because Vivid's own channels play inside it and the first
/// playlist can arrive, or the last one go, while they do. Without a playlist
/// it draws nothing and changes nothing. Live TV plays only while its page is
/// what the viewer has open: another page, a title, a video starting anywhere,
/// and a change of account all stop it.
struct LiveBroadcastHost<Page: View>: View {
    private let page: Page
    @State private var playback: LiveBroadcastPlayback
    @State private var insets = EdgeInsets()
    /// The page's size while the screen is turned on its side for full
    /// screen, so it doesn't lay itself out for a shape it's never seen in.
    @State private var heldSize: CGSize?
    #if os(iOS)
    @State private var heldScreen = CGSize.zero
    #endif
    @State private var pageSize = CGSize.zero
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.layoutDirection) private var direction

    /// Tests give it a playback of their own.
    init(playback: LiveBroadcastPlayback? = nil, @ViewBuilder page: () -> Page) {
        self.page = page()
        _playback = State(initialValue: playback ?? .shared)
    }

    /// Whether anything of live TV is drawn. A channel at full screen plays on
    /// when its playlist goes, until the viewer comes back from it.
    private var isDrawn: Bool { playback.isOffered || playback.phase != .idle }

    var body: some View {
        // The modifiers on the page itself never come and go. Whichever of
        // them did would give the page, and the player in it, a new life.
        page
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                if heldSize == nil { pageSize = size }
            }
            .frame(width: heldSize?.width, height: heldSize?.height)
            .opacity(playback.phase == .fullScreen ? 0 : 1)
            .allowsHitTesting(!playback.fillsScreen)
            .disabled(isPageOutOfReach)
            .accessibilityHidden(true, isEnabled: playback.fillsScreen)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .overlayPreferenceValue(LivePreviewSlotKey.self) { slot in
                if isDrawn {
                    GeometryReader { proxy in
                        LiveBroadcastStage(playback: playback, slot: slot.map { proxy[$0.bounds] },
                                           cornerRadius: slot?.cornerRadius ?? 0, screen: proxy.size, insets: insets,
                                           direction: direction)
                    }
                    .ignoresSafeArea()
                    .environment(\.layoutDirection, .leftToRight)
                }
            }
            .background { if isDrawn { WindowInsetsReader(insets: $insets).accessibilityHidden(true) } }
            #if os(tvOS)
            // While the picture grows, focus is between the page and the
            // controls, and Back would go past both to the shell.
            .onExitCommand(perform: playback.phase == .expanding ? { playback.returnToPreview() } : nil)
            #else
            .onChange(of: playback.phase) { _, phase in holdPage(during: phase) }
            #endif
            .onChange(of: playback.fillsScreen) { _, fills in router.isLiveFullScreen = fills }
            .onChange(of: isCovered) { _, covered in
                if covered { playback.stop() }
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .background: playback.leftApp()
                case .active: playback.returnedToApp()
                default: break
                }
            }
            .onChange(of: playback.hasLostItsPlaylist) { _, lost in
                if lost { playback.stop() }
            }
            .onDisappear {
                let wasPlaying = playback.phase != .idle
                // Why the last channel failed isn't news when the page is back.
                playback.stop()
                if wasPlaying { router.isLiveFullScreen = false }
            }
    }

    /// Apple TV's focus has to leave the page as the picture grows. A touch
    /// page is only blocked then, as disabling it dims its buttons in sight.
    private var isPageOutOfReach: Bool {
        #if os(tvOS)
        playback.fillsScreen
        #else
        playback.phase == .fullScreen
        #endif
    }

    /// Something else has the viewer's attention, and may have sound.
    private var isCovered: Bool {
        if !router.path.isEmpty || router.presentedPlayer != nil { return true }
        #if os(iOS)
        return router.presentedItemDetail != nil || router.handoffOverlayPresented
        #else
        return false
        #endif
    }

    #if os(iOS)
    private func holdPage(during phase: LiveBroadcastPlayback.Phase) {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        switch phase {
        case .expanding:
            heldSize = pageSize
            heldScreen = playback.screen
        case .returning:
            // iPhone Duo was folded or unfolded meanwhile: this is another
            // screen, and the page needs its own layout for it.
            let now = playback.screen
            let isSameScreen = now == heldScreen || now == CGSize(width: heldScreen.height, height: heldScreen.width)
            let staysTurned = PhoneDuo.isDuo && now != heldScreen && min(now.width, now.height) > 600
            if !isSameScreen || staysTurned { heldSize = nil }
        case .idle, .preview: heldSize = nil
        case .fullScreen: break
        }
    }
    #endif
}

/// The player's picture and controls, once there is one, or why there isn't.
private struct LiveBroadcastStage: View {
    let playback: LiveBroadcastPlayback
    let slot: CGRect?
    let cornerRadius: CGFloat
    let screen: CGSize
    let insets: EdgeInsets
    let direction: LayoutDirection
    /// Where the preview last was. A page can take its slot away for a
    /// moment, and full screen still has to know where it came from.
    @State private var lastSlot: CGRect?
    #if os(iOS)
    @Environment(\.duoSideStrip) private var duoSideStrip
    #endif

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let player = playback.player, let place = slot ?? lastSlot {
                LiveBroadcastPicture(playback: playback, player: player, slot: place, cornerRadius: cornerRadius,
                                     screen: screen, insets: insets, direction: direction)
                    .id(ObjectIdentifier(player))
                    .frame(width: screen.width, height: screen.height)
                    .opacity(slot == nil && !playback.fillsScreen ? 0 : 1)
            } else if let slot, let failure = playback.failure {
                Text(verbatim: failure)
                    .vividFont(size: Self.failureSize, weight: .medium)
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .padding(failureInsets(in: slot))
                    .environment(\.layoutDirection, direction)
                    .frame(width: slot.width, height: slot.height)
                    .offset(x: slot.minX, y: slot.minY)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: slot, initial: true) { _, slot in
            if let slot { lastSlot = slot }
        }
        #if os(iOS)
        .onChange(of: screen, initial: true) { _, screen in playback.screen = screen }
        #endif
    }

    /// On the closed iPhone Duo the preview runs under the strip with the clock,
    /// and the words keep beside it.
    private func failureInsets(in slot: CGRect) -> EdgeInsets {
        let inset = Self.failureInset
        #if os(iOS)
        if let strip = duoSideStrip {
            let isOnRight = (strip.edge == .trailing) == (direction == .leftToRight)
            let room = max(inset, strip.width + 8 - (isOnRight ? screen.width - slot.maxX : slot.minX))
            return EdgeInsets(top: inset, leading: strip.edge == .leading ? room : inset, bottom: inset, trailing: strip.edge == .trailing ? room : inset)
        }
        #endif
        return EdgeInsets(top: inset, leading: inset, bottom: inset, trailing: inset)
    }

    #if os(tvOS)
    private static let failureSize: CGFloat = 24
    private static let failureInset: CGFloat = 40
    #else
    private static let failureSize: CGFloat = 15
    private static let failureInset: CGFloat = 24
    #endif
}

/// The window's own safe area. The page's has the tab bar in it.
private struct WindowInsetsReader: UIViewRepresentable {
    @Binding var insets: EdgeInsets

    func makeUIView(context: Context) -> Reader {
        let reader = Reader()
        reader.isUserInteractionEnabled = false
        return reader
    }

    func updateUIView(_ reader: Reader, context: Context) {
        reader.changed = { if insets != $0 { insets = $0 } }
    }

    final class Reader: UIView {
        var changed: ((EdgeInsets) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            report()
        }

        private func report() {
            guard let safe = window?.safeAreaInsets else { return }
            let isRightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
            let insets = EdgeInsets(top: safe.top, leading: isRightToLeft ? safe.right : safe.left,
                                    bottom: safe.bottom, trailing: isRightToLeft ? safe.left : safe.right)
            DispatchQueue.main.async { [weak self] in self?.changed?(insets) }
        }
    }
}
