import SwiftUI

/// Where Live's player is: its place on the page, and the whole screen.
struct LiveStage {
    let playback: LivePlayback
    /// The one player, held here so it outlives Live letting go of it.
    let player: PlayerViewModel
    /// The preview's place, in the same space as `screen`.
    let slot: CGRect
    let cornerRadius: CGFloat
    let screen: CGSize
    /// The window's own safe area. The page's has the tab bar in it.
    let insets: EdgeInsets
    /// The app's own direction. Where the picture goes is measured from the
    /// left whichever way that runs, so its place never mirrors.
    let direction: LayoutDirection
}

/// The player as Live shows it: the same layers as everywhere else, whose
/// picture can also be a small one in a page. At full screen it's exactly the
/// normal player. In the page it's only a picture, with no controls, focus,
/// gestures or keys, and it changes nothing outside itself.
extension PlayerView {
    /// The controls are over the picture. Apple TV has them, unseen, from the
    /// moment the picture grows, so the remote always has somewhere to go.
    private func showsControlLayer(_ playback: LivePlayback) -> Bool {
        #if os(tvOS)
        playback.fillsScreen
        #else
        playback.phase == .fullScreen
        #endif
    }

    /// Opening or open, and so what the rest of the app has to know about.
    private func isOpen(_ playback: LivePlayback) -> Bool {
        playback.phase == .expanding || playback.phase == .fullScreen
    }

    func liveBody(_ stage: LiveStage) -> some View {
        let playback = stage.playback
        return liveScreen(stage)
            .onChange(of: player.settings.introDBEnabled) { _, _ in
                player.refreshIntroDBPreference()
            }
            // The server stopped it, or a PIN did: Live is over, not only
            // full screen.
            .onChange(of: player.remoteDismissToken) { _, token in
                if token != nil { playback.stop() }
            }
            .onChange(of: player.isDisposed) { _, disposed in
                if disposed, playback.player === player { playback.stop() }
            }
            .onChange(of: isOpen(playback)) { _, open in
                if open { liveDidOpen() } else { liveDidClose() }
            }
            .onAppear { setLivePresentationVisible(true) }
            .onDisappear {
                liveDidClose()
                setLivePresentationVisible(false)
            }
    }

    private func liveLayers(_ stage: LiveStage) -> some View {
        let hasControls = showsControlLayer(stage.playback)
        return livePicture(stage)
            .overlay(alignment: .top) {
                if hasControls {
                    liveControls(stage)
                }
            }
            .allowsHitTesting(hasControls)
            // Never "not hidden", which would show VoiceOver the system volume
            // slider the controls keep out of sight.
            .accessibilityHidden(true, isEnabled: !hasControls)
    }

    #if os(tvOS)
    private func liveScreen(_ stage: LiveStage) -> some View {
        let hasControls = showsControlLayer(stage.playback)
        let playPause: (() -> Void)? = hasControls ? { handlePlayPausePress() } : nil
        let menu: (() -> Void)? = hasControls ? { handleMenuPress() } : nil
        return liveLayers(stage)
            .onPlayPauseCommand(perform: playPause)
            .onExitCommand(perform: menu)
            .onChange(of: scenePhase) { _, phase in
                if isOnScreen { updateIdleTimer(for: phase) }
            }
            .onChange(of: player.allowsDeviceSleep) { _, _ in
                if isOnScreen { updateIdleTimer(for: scenePhase) }
            }
            .onChange(of: player.showControls) { _, shown in
                controlsVisibilityChanged(shown)
            }
    }

    private func setLivePresentationVisible(_ visible: Bool) {}
    #else
    private func liveScreen(_ stage: LiveStage) -> some View {
        let playback = stage.playback
        return liveOrientation(playback, liveLayers(stage))
            // Only while the page can't be seen. Hiding it moves the page's
            // safe area on iPad, which would make the page jump under the
            // growing picture and the picture jump as it shrinks.
            .statusBarHidden(playback.phase == .fullScreen)
            .onChange(of: player.pictureInPictureMinimiseToken) { _, token in
                if token != nil { minimiseLiveForPictureInPicture(playback) }
            }
            .onChange(of: PictureInPictureCoordinator.shared.isEngaged) { _, engaged in
                // The preview itself never goes into a window.
                if !engaged, !isOpen(playback) { PictureInPictureCoordinator.shared.endSession(owner: player) }
            }
    }

    private func liveOrientation(_ playback: LivePlayback, _ layers: some View) -> some View {
        layers
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                if isOpen(playback) { orientation.refreshInterfaceOrientation() }
            }
            .onChange(of: hasFailure) { _, failed in
                if failed, isOpen(playback), !player.hasShownPicture { orientation.playbackFailedBeforePicture() }
            }
            .onChange(of: player.hasShownPicture) { _, shown in
                if shown, isOpen(playback) { orientation.firstPictureArrived() }
            }
            .onDuoTabletopChange { tabletop in
                duoTabletop = tabletop
                if isOpen(playback) { orientation.setDuoTabletop(tabletop != nil) }
            }
    }

    /// The page is the player's screen, so the end of Picture in Picture or
    /// a media services reset finds it there.
    private func setLivePresentationVisible(_ visible: Bool) {
        player.isPlayerPresentationVisible = visible
    }
    #endif

    private func liveControls(_ stage: LiveStage) -> some View {
        foregroundLayer
            #if os(iOS)
            .overlay(alignment: .topTrailing) { rotationButtons }
            .mobilePlayerKeyboardShortcuts(player, onClose: closePlayer)
            .modifier(MobilePlayerVoiceOver(viewModel: player, onClose: closePlayer))
            #endif
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .safeAreaPadding(stage.insets)
            .environment(\.layoutDirection, stage.direction)
    }

    // MARK: The picture

    /// The picture, moved between its place on the page and the whole screen.
    ///
    /// Apple TV lays it out once, at the size of the screen, and scales it:
    /// both places are 16:9, so growing costs the engine and SwiftUI nothing.
    /// iPhone and iPad change its frame, as their screens have other shapes.
    ///
    /// The frames are the whole of it. Nothing in the picture may ignore the
    /// safe area: SwiftUI stretches a view that does as soon as one of its
    /// edges touches the safe area's, which a preview under the status bar
    /// does, and so does the picture on its way to full screen.
    private func livePicture(_ stage: LiveStage) -> some View {
        let fills = stage.playback.fillsScreen
        let screen = stage.screen
        let slot = stage.slot
        #if os(tvOS)
        let scale: CGFloat = fills || screen.width <= 0 ? 1 : max(0.001, slot.width / screen.width)
        let shape = RoundedRectangle(cornerRadius: fills ? 0 : stage.cornerRadius / scale, style: .continuous)
        let edge: Double = fills ? 0 : LivePreviewEdge.opacity
        return livePictureLayers(stage)
            .environment(\.layoutDirection, stage.direction)
            .frame(width: screen.width, height: screen.height)
            .overlay { liveArtwork(stage) }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(Color.white.opacity(edge), lineWidth: LivePreviewEdge.width / scale)
            }
            .scaleEffect(scale, anchor: .topLeading)
            .offset(x: fills ? 0 : slot.minX, y: fills ? 0 : slot.minY)
        #else
        // On its side in an upright screen, the picture is as wide as the
        // screen is tall. Once the screen has turned too it's the same picture
        // in the same place, so that change can't be seen.
        let turn = fills ? quarterTurn(stage) : 0
        let whole = turn == 0 ? screen : CGSize(width: screen.height, height: screen.width)
        let size = fills ? whole : slot.size
        let centre = fills ? CGPoint(x: screen.width / 2, y: screen.height / 2) : CGPoint(x: slot.midX, y: slot.midY)
        let shape = RoundedRectangle(cornerRadius: fills ? 0 : stage.cornerRadius, style: .continuous)
        let edge: Double = fills || stage.cornerRadius == 0 ? 0 : LivePreviewEdge.opacity
        return livePictureLayers(stage)
            .environment(\.layoutDirection, stage.direction)
            .frame(width: max(0, size.width), height: max(0, size.height))
            .overlay { liveArtwork(stage) }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(Color.white.opacity(edge), lineWidth: LivePreviewEdge.width)
            }
            .rotationEffect(.degrees(turn))
            .position(centre)
        #endif
    }

    #if os(iOS)
    /// How far the picture turns for a screen that hasn't turned with it.
    private func quarterTurn(_ stage: LiveStage) -> Double {
        guard let side = stage.playback.turnsTo, stage.screen.height > stage.screen.width else { return 0 }
        return side == .landscapeLeft ? -90 : 90
    }
    #endif

    private func livePictureLayers(_ stage: LiveStage) -> some View {
        PlayerSurfaceLayout(isPreview: player.showNextUpScreen,
                            isTransitioning: player.isNextUpTransitioning,
                            topRegionHeight: stage.playback.fillsScreen ? tabletopVideoHeight : nil,
                            fillsSafeArea: false) {
            videoLayer
        } content: {
            backdropLayer
        }
    }

    /// The title's own picture until its video has one. Its main image, never
    /// an episode's still, which can give away what happens.
    private func liveArtwork(_ stage: LiveStage) -> some View {
        let playback = stage.playback
        let title = playback.programme?.title
        let isShown = playback.artworkStandsIn && !hasFailure
        return ZStack {
            // A channel changed by the viewer cuts to black first. One title
            // following another fades in over its last frame.
            if isShown, !playback.followsOn { Color.black }
            if isShown, let title, title.backdropURL != nil {
                LiveArtworkImage(title: title, fade: playback.followsOn ? LivePlayback.followingFade : 0.26)
                    .id(playback.programme?.id)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.linear(duration: 0.26))))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Opening and closing

    /// What the full-screen player tells the rest of the app as it opens.
    private func liveDidOpen() {
        guard !liveIsOpen else { return }
        liveIsOpen = true
        ThemeMusicCenter.shared.videoPlayerDidAppear()
        #if os(tvOS)
        isOnScreen = true
        updateIdleTimer(for: scenePhase)
        #else
        orientation.setDuoTabletop(duoTabletop != nil)
        // Who's watching waits for a full-screen player, not for a page.
        OpenPlayer.shared.arrived(player)
        hookUpPictureInPicture(to: player)
        #endif
    }

    private func liveDidClose() {
        guard liveIsOpen else { return }
        liveIsOpen = false
        ThemeMusicCenter.shared.videoPlayerDidDisappear()
        #if os(tvOS)
        isOnScreen = false
        UIApplication.shared.isIdleTimerDisabled = false
        peekHideTask?.cancel()
        peekHideTask = nil
        #else
        brightness.restore()
        OpenPlayer.shared.left(player)
        orientation.setDuoTabletop(false)
        orientation.deactivatePlayer()
        // A window that's up plays on over the page. Otherwise the preview
        // mustn't turn into one when Vivid leaves the screen.
        if !PictureInPictureCoordinator.shared.ownsEngagedSession(player) {
            PictureInPictureCoordinator.shared.endSession(owner: player)
        }
        #endif
    }

    #if os(iOS)
    /// The Picture in Picture button: full screen closes and the page shows
    /// while the window flies out. The page keeps the player, so nothing is
    /// put off or cleaned up.
    private func minimiseLiveForPictureInPicture(_ playback: LivePlayback) {
        guard player.pictureInPictureMinimisePending else { return }
        player.pictureInPictureMinimisePending = false
        guard PictureInPictureCoordinator.shared.ownsEngagedSession(player) else { return }
        playback.returnToPreview()
    }
    #endif
}

/// The hairline around the preview.
enum LivePreviewEdge {
    #if os(tvOS)
    static let opacity = 0.17
    static let width: CGFloat = 1.5
    #else
    static let opacity = 0.14
    static let width: CGFloat = 1
    #endif
}

/// Fades in as it appears, whenever its image arrives.
private struct LiveArtworkImage: View {
    let title: LiveTitle
    let fade: Double
    @State private var url: String?
    @State private var isShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            AsyncImageView(url: url ?? "", thumbhash: title.backdropThumbhash, targetSize: proxy.size, placeholderStyle: .clear)
                .scaledToFill()
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()
        }
        .opacity(isShown ? 1 : 0)
        .onAppear {
            withAnimation(reduceMotion ? nil : .linear(duration: fade)) { isShown = true }
        }
        .task(id: title.id) { url = await LiveStore.shared.artwork(of: title).backdrop }
    }
}
