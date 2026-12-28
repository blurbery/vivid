import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Holds Live's page and its one player. The page marks where the preview
/// goes with `livePreviewSlot(cornerRadius:)`, and the player grows out of
/// that slot to full screen and shrinks back into it.
///
/// The player is over the page and outside whatever the page shows, so it
/// plays on while the page swaps one layout for another. At full screen the
/// page stays where it is, unseen and out of reach.
///
/// Live plays only while its page is what the viewer has open: leaving the
/// tab, another page or a title's details over it, another player, and a
/// change of account or profile all stop it.
struct LivePlayerHost<Page: View>: View {
    private let page: Page
    @State private var playback: LivePlayback
    @State private var insets = EdgeInsets()
    /// The page's size while the screen is turned on its side for full
    /// screen, so it doesn't lay itself out for a shape it's never seen in.
    @State private var heldSize: CGSize?
    #if os(iOS)
    /// The screen that was measured in.
    @State private var heldScreen = CGSize.zero
    #endif
    @State private var pageSize = CGSize.zero
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.layoutDirection) private var direction

    /// Tests give it a player of their own.
    init(playback: LivePlayback? = nil, @ViewBuilder page: () -> Page) {
        self.page = page()
        _playback = State(initialValue: playback ?? .shared)
    }

    var body: some View {
        page
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                if heldSize == nil { pageSize = size }
            }
            .frame(width: heldSize?.width, height: heldSize?.height)
            .opacity(playback.phase == .fullScreen ? 0 : 1)
            .allowsHitTesting(!playback.fillsScreen)
            .disabled(isPageOutOfReach)
            // Never "not hidden", which would show VoiceOver the UIKit views
            // a page keeps from it.
            .accessibilityHidden(true, isEnabled: playback.fillsScreen)
            // Only the page is held. This is always the size of the window,
            // turned or not, and so is the player over it.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .overlayPreferenceValue(LivePreviewSlotKey.self) { slot in
                GeometryReader { proxy in
                    LivePictureLayer(
                        playback: playback,
                        slot: slot.map { proxy[$0.bounds] },
                        cornerRadius: slot?.cornerRadius ?? 0,
                        controls: slot?.controls,
                        screen: proxy.size,
                        insets: insets,
                        direction: direction
                    )
                }
                .ignoresSafeArea()
                .environment(\.layoutDirection, .leftToRight)
            }
            .background { WindowInsetsReader(insets: $insets).accessibilityHidden(true) }
            #if os(tvOS)
            // While the picture grows, focus is between the page and the
            // player, and Back would go past both to the shell.
            .onExitCommand(perform: playback.phase == .expanding ? { playback.returnToPreview() } : nil)
            #endif
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: playback.phase) { _, phase in holdPage(during: phase) }
            #endif
            .onChange(of: playback.fillsScreen) { _, fills in
                router.isLiveFullScreen = fills
            }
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
            .onChange(of: playback.hasLostItsChannel) { _, lost in
                if lost { playback.stop() }
            }
            .onDisappear {
                playback.stop()
                router.isLiveFullScreen = false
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
    private func holdPage(during phase: LivePlayback.Phase) {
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
            // Its inner screen stays the way it was turned, too.
            let staysTurned = PhoneDuo.isDuo && now != heldScreen && min(now.width, now.height) > 600
            if !isSameScreen || staysTurned { heldSize = nil }
        case .idle, .preview: heldSize = nil
        case .fullScreen: break
        }
    }
    #endif
}

/// The player, once there is one, and what the preview has over it.
private struct LivePictureLayer: View {
    let playback: LivePlayback
    let slot: CGRect?
    let cornerRadius: CGFloat
    let controls: AnyView?
    let screen: CGSize
    let insets: EdgeInsets
    let direction: LayoutDirection
    /// Where the preview last was. A page can take its slot away for a
    /// moment, and full screen still has to know where it came from.
    @State private var lastSlot: CGRect?

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let player = playback.player, let place = slot ?? lastSlot {
                PlayerView(live: LiveStage(playback: playback, player: player, slot: place,
                                           cornerRadius: cornerRadius, screen: screen, insets: insets,
                                           direction: direction))
                    .id(ObjectIdentifier(player))
                    .frame(width: screen.width, height: screen.height)
                    .opacity(slot == nil && !playback.fillsScreen ? 0 : 1)
            }
            if let slot, let controls {
                // The page's own buttons, over the picture. They leave as it
                // grows and come back once it's in its place.
                controls
                    // Kept apart from each other and from the preview's own
                    // frame, or a lone button would answer for all of it.
                    .accessibilityElement(children: .contain)
                    .environment(\.layoutDirection, direction)
                    .frame(width: slot.width, height: slot.height)
                    .offset(x: slot.minX, y: slot.minY)
                    .opacity(playback.isFullScreen ? 0 : 1)
                    .animation(.easeOut(duration: 0.15), value: playback.isFullScreen)
                    .allowsHitTesting(!playback.isFullScreen)
                    .accessibilityHidden(true, isEnabled: playback.isFullScreen)
            }
        }
        .onChange(of: slot, initial: true) { _, slot in
            if let slot { lastSlot = slot }
        }
        #if os(iOS)
        .onChange(of: screen, initial: true) { _, screen in playback.screen = screen }
        #endif
    }
}

// MARK: - The preview's place

/// Where the page wants the preview, and what it has over the picture.
struct LivePreviewSlotKey: PreferenceKey {
    struct Slot {
        let bounds: Anchor<CGRect>
        let cornerRadius: CGFloat
        var controls: AnyView?
    }

    static var defaultValue: Slot? { nil }

    static func reduce(value: inout Slot?, nextValue: () -> Slot?) {
        value = nextValue() ?? value
    }
}

extension View {
    /// The preview's place on the page. Black until something plays. The
    /// player's picture goes over it and takes no touches, so a tap on the
    /// place still reaches the page. Anything drawn in or over it is under
    /// the picture: give what has to show to `controls` instead.
    func livePreviewSlot(cornerRadius: CGFloat) -> some View {
        livePreviewSlot(cornerRadius: cornerRadius, controls: nil)
    }

    /// The same, with the page's buttons over the picture. The host draws
    /// `controls` at the preview's size, also while nothing plays, and takes
    /// them away while the picture is anywhere else.
    func livePreviewSlot<Controls: View>(cornerRadius: CGFloat, @ViewBuilder controls: () -> Controls) -> some View {
        livePreviewSlot(cornerRadius: cornerRadius, controls: AnyView(controls()))
    }

    private func livePreviewSlot(cornerRadius: CGFloat, controls: AnyView?) -> some View {
        background { LiveEmptyPreview(cornerRadius: cornerRadius) }
            .anchorPreference(key: LivePreviewSlotKey.self, value: .bounds) {
                .init(bounds: $0, cornerRadius: cornerRadius, controls: controls)
            }
    }
}

/// The preview with nothing on: black, or what went wrong.
private struct LiveEmptyPreview: View {
    let cornerRadius: CGFloat
    @State private var playback = LivePlayback.shared

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(.black)
            .overlay {
                if playback.phase == .idle, let failure = playback.failure {
                    Text(verbatim: failure)
                        .vividFont(size: Self.failureSize, weight: .medium)
                        .foregroundStyle(.white.opacity(0.6))
                        .multilineTextAlignment(.center)
                        .padding(Self.failureInset)
                        .transition(.opacity)
                }
            }
            .animation(.linear(duration: 0.26), value: playback.failure)
    }

    #if os(tvOS)
    private static let failureSize: CGFloat = 24
    private static let failureInset: CGFloat = 40
    #else
    private static let failureSize: CGFloat = 15
    private static let failureInset: CGFloat = 24
    #endif
}

// MARK: - The window

/// The window's own safe area. A page inside the app's shell has the tab bar
/// and more in its own, which the full-screen player mustn't make room for.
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
            guard let window else { return }
            let safe = window.safeAreaInsets
            let isRightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
            let insets = EdgeInsets(top: safe.top, leading: isRightToLeft ? safe.right : safe.left,
                                    bottom: safe.bottom, trailing: isRightToLeft ? safe.left : safe.right)
            DispatchQueue.main.async { [weak self] in self?.changed?(insets) }
        }
    }
}
