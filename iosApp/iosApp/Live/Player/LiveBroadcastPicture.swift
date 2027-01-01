import AVFoundation
import SwiftUI

/// Live TV's picture, moved between its place on the page and the whole
/// screen, with the controls over it once it fills the screen.
///
/// Apple TV lays it out once, at the size of the screen, and scales it: both
/// places are 16:9, so growing costs the engine nothing. iPhone and iPad change
/// its frame, as their screens have other shapes. Nothing in it may ignore the
/// safe area, or SwiftUI stretches it as it touches an edge.
struct LiveBroadcastPicture: View {
    let playback: LiveBroadcastPlayback
    /// Held here, so it outlives the playback letting go of it.
    let player: LiveBroadcastPlayer
    let slot: CGRect
    let cornerRadius: CGFloat
    let screen: CGSize
    let insets: EdgeInsets
    /// The app's own direction. The picture's place never mirrors.
    let direction: LayoutDirection
    @Environment(\.scenePhase) private var scenePhase
    @State private var isOpen = false
    #if os(iOS)
    @State private var tabletop: DuoTabletop?
    @State private var brightness = MobilePlayerBrightness()
    #endif

    /// Apple TV has the controls, unseen, from the moment the picture grows,
    /// so the remote always has somewhere to go.
    private var hasControls: Bool {
        #if os(tvOS)
        playback.fillsScreen
        #else
        playback.phase == .fullScreen
        #endif
    }

    private var isOpening: Bool { playback.phase == .expanding || playback.phase == .fullScreen }

    var body: some View {
        picture
            .overlay(alignment: .top) { if hasControls { controls } }
            .accessibilityHidden(true, isEnabled: !hasControls)
            #if os(iOS)
            .statusBarHidden(playback.phase == .fullScreen)
            .onDuoTabletopChange { tabletop in
                self.tabletop = tabletop
                if isOpening { PlayerOrientationCoordinator.shared.setDuoTabletop(tabletop != nil) }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                if isOpening { PlayerOrientationCoordinator.shared.refreshInterfaceOrientation() }
            }
            .onAppear { offerWindow() }
            #else
            .onChange(of: scenePhase) { _, _ in keepAwake() }
            .onChange(of: player.allowsSleep) { _, _ in keepAwake() }
            #endif
            .onChange(of: isOpening) { _, opening in
                if opening { didOpen() } else { didClose() }
            }
            .onDisappear {
                didClose()
                #if os(iOS)
                withdrawWindow()
                #endif
            }
    }

    // MARK: The picture

    private var surface: some View {
        VividPlayerSurface(engine: player.controller.engine)
            .background(Color.black)
            .overlay { if let still = player.still { LiveBroadcastStillView(still: still, gravity: player.settings.videoGravity.avGravity) } }
            .opacity(player.hasPicture ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(backdrop)
    }

    /// Clear in the preview until there's a picture, so what the page has
    /// there shows. Black behind anything bigger.
    private var backdrop: Color { player.hasPicture || playback.phase != .preview ? .black : .clear }

    private var picture: some View {
        let fills = playback.fillsScreen
        #if os(tvOS)
        let scale: CGFloat = fills || screen.width <= 0 ? 1 : max(0.001, slot.width / screen.width)
        let shape = RoundedRectangle(cornerRadius: fills ? 0 : cornerRadius / scale, style: .continuous)
        let edge: Double = fills ? 0 : LivePreviewEdge.opacity
        return surface
            .frame(width: screen.width, height: screen.height)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.white.opacity(edge), lineWidth: LivePreviewEdge.width / scale) }
            .scaleEffect(scale, anchor: .topLeading)
            .offset(x: fills ? 0 : slot.minX, y: fills ? 0 : slot.minY)
            .allowsHitTesting(false)
        #else
        // On its side in an upright screen, the picture is as wide as the
        // screen is tall. Once the screen has turned too it's the same picture
        // in the same place, so that change can't be seen.
        let turn = fills ? quarterTurn : 0
        let whole = turn == 0 ? screen : CGSize(width: screen.height, height: screen.width)
        let size = fills ? whole : slot.size
        let centre = fills ? CGPoint(x: screen.width / 2, y: screen.height / 2) : CGPoint(x: slot.midX, y: slot.midY)
        let shape = RoundedRectangle(cornerRadius: fills ? 0 : cornerRadius, style: .continuous)
        let edge: Double = fills || cornerRadius == 0 ? 0 : LivePreviewEdge.opacity
        return surface
            .frame(height: fills ? tabletop?.crease.minY : nil)
            .frame(width: max(0, size.width), height: max(0, size.height), alignment: .top)
            .background(backdrop)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.white.opacity(edge), lineWidth: LivePreviewEdge.width) }
            // A tap on the preview is the page's. Its Full Screen button and
            // a second press on the channel are what open it.
            .allowsHitTesting(playback.phase != .preview)
            .rotationEffect(.degrees(turn))
            .position(centre)
        #endif
    }

    #if os(iOS)
    /// How far the picture turns for a screen that hasn't turned with it.
    private var quarterTurn: Double {
        guard let side = playback.turnsTo, screen.height > screen.width else { return 0 }
        return side == .landscapeLeft ? -90 : 90
    }
    #endif

    private var controls: some View {
        #if os(tvOS)
        LiveBroadcastTVControls(playback: playback, player: player, onBack: { playback.returnToPreview() },
                                isLeaving: playback.phase == .returning)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaPadding(insets)
            .environment(\.layoutDirection, direction)
        #else
        // On the iPhone Duo they run under the side strip as the picture does,
        // as they do over a film, and only the rows beside the camera keep
        // clear of it.
        let camera = PlayerCameraInsets(safeArea: insets, isLandscape: screen.width > screen.height,
                                        isRightToLeft: direction == .rightToLeft, runsUnderStrip: PhoneDuo.isDuo)
        let safe = PhoneDuo.isDuo ? EdgeInsets(top: insets.top, leading: 0, bottom: insets.bottom, trailing: 0) : insets
        return LiveBroadcastTouchControls(playback: playback, player: player, brightness: brightness, tabletop: tabletop, camera: camera,
                                   isTall: PhoneDuo.isDuo && screen.width < screen.height, onBack: { playback.returnToPreview() })
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .safeAreaPadding(safe)
            .environment(\.layoutDirection, direction)
        #endif
    }

    // MARK: Opening and closing

    /// What full screen tells the rest of the app, as every player does.
    private func didOpen() {
        guard !isOpen else { return }
        isOpen = true
        ThemeMusicCenter.shared.videoPlayerDidAppear()
        #if os(iOS)
        PlayerOrientationCoordinator.shared.setDuoTabletop(tabletop != nil)
        offerWindow()
        #else
        keepAwake()
        #endif
    }

    private func didClose() {
        guard isOpen else { return }
        isOpen = false
        ThemeMusicCenter.shared.videoPlayerDidDisappear()
        #if os(iOS)
        brightness.restore()
        PlayerOrientationCoordinator.shared.setDuoTabletop(false)
        PlayerOrientationCoordinator.shared.deactivatePlayer()
        #else
        UIApplication.shared.isIdleTimerDisabled = false
        #endif
    }

    #if os(iOS)
    /// The channel goes into a Picture in Picture window when Vivid leaves the
    /// screen, from the preview as from full screen. AVKit starts it, and only
    /// if the viewer's own iOS setting for that is on.
    private func offerWindow() {
        PictureInPictureCoordinator.shared.bind(
            engine: player.controller.engine,
            owner: player,
            onEngagementEnded: { [weak playback] in
                playback?.windowClosed(inBackground: UIApplication.shared.applicationState == .background)
            },
            onRestoreUserInterface: { [weak playback] completion in completion(playback?.returnFromWindow() ?? false) },
            onStartedFromPlayer: { [weak playback] in playback?.leaveForWindow() }
        )
    }

    /// The page has gone. A window that's up plays on without it.
    private func withdrawWindow() {
        if !PictureInPictureCoordinator.shared.ownsEngagedSession(player) || player.isClosed {
            PictureInPictureCoordinator.shared.endSession(owner: player)
        }
    }
    #endif

    #if os(tvOS)
    /// Keeps the TV awake at full screen, paused or not, until nobody is
    /// expected back.
    private func keepAwake() {
        guard isOpen else { return }
        UIApplication.shared.isIdleTimerDisabled = scenePhase == .active && !player.allowsSleep
    }
    #endif
}

/// The last picture of a paused channel that has let go of its stream, in a
/// layer like the one it came from, so its colours and range are the same.
private struct LiveBroadcastStillView: UIViewRepresentable {
    let still: LiveBroadcastStill
    let gravity: AVLayerVideoGravity

    func makeUIView(context: Context) -> Screen {
        let screen = Screen()
        screen.isUserInteractionEnabled = false
        screen.show(still)
        return screen
    }

    func updateUIView(_ screen: Screen, context: Context) {
        screen.show(still)
        screen.picture.videoGravity = gravity
    }

    final class Screen: UIView {
        override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
        var picture: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
        private var shown: LiveBroadcastStill?

        func show(_ still: LiveBroadcastStill) {
            guard still !== shown else { return }
            shown = still
            var format: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: still.picture, formatDescriptionOut: &format)
            guard let format else { return }
            var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: still.picture, formatDescription: format,
                                                     sampleTiming: &timing, sampleBufferOut: &sample)
            guard let sample else { return }
            sample.sampleAttachments[0][.displayImmediately] = true
            picture.sampleBufferRenderer.enqueue(sample)
        }
    }
}
