import AVFoundation
import SwiftUI

/// Live TV's picture, moved between its place on the page and the whole
/// screen, with the controls over it once it fills the screen. In multiview
/// it's one of several, each at a place of its own.
///
/// Apple TV lays it out once, at the size of the screen, and scales it: both
/// places are 16:9, so growing costs the engine nothing. iPhone and iPad change
/// its frame, as their screens have other shapes, and scale it only in
/// multiview, where every place is 16:9. Nothing in it may ignore the
/// safe area, or SwiftUI stretches it as it touches an edge.
struct LiveBroadcastPicture: View {
    let playback: LiveBroadcastPlayback
    /// Held here, so it outlives the playback letting go of it.
    let player: LiveBroadcastPlayer
    /// The one the page and the controls go by.
    let isLarge: Bool
    /// Where it is in multiview. Nil in the preview and at full screen.
    let place: LiveMultiviewLayout.Place?
    #if os(iOS)
    /// What `place` is in, which the screen has the shape of or will have again.
    let room: CGSize
    #endif
    let slot: CGRect
    let cornerRadius: CGFloat
    let screen: CGSize
    let insets: EdgeInsets
    /// The app's own direction. The picture's place never mirrors.
    let direction: LayoutDirection
    #if os(iOS)
    let tabletop: DuoTabletop?
    let brightness: MobilePlayerBrightness
    #endif

    /// Apple TV has the controls, unseen, from the moment the picture grows,
    /// so the remote always has somewhere to go.
    private var hasControls: Bool {
        guard isLarge, playback.multiview == nil || playback.multiview?.stage == .fullScreen else { return false }
        #if os(tvOS)
        return playback.fillsScreen
        #else
        return playback.phase == .fullScreen
        #endif
    }

    var body: some View {
        picture
            .overlay(alignment: .top) { if hasControls { controls } }
            .accessibilityHidden(true, isEnabled: !hasControls)
            #if os(iOS)
            .statusBarHidden(playback.phase == .fullScreen)
            #endif
    }

    // MARK: The picture

    private var surface: some View {
        VividPlayerSurface(engine: player.controller.engine)
            .background(Color.black)
            .overlay { if let still = player.still { LiveBroadcastStillView(still: still, gravity: player.settings.videoGravity.avGravity) } }
            .opacity(player.hasPicture || (player.role != .alone && player.still != nil) ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(backdrop)
    }

    /// Clear in the preview until there's a picture, so what the page has
    /// there shows. Black behind anything bigger.
    private var backdrop: Color { player.hasPicture || place != nil || playback.phase != .preview ? .black : .clear }

    private var picture: some View {
        let fills = playback.fillsScreen
        #if os(tvOS)
        let isSmaller = !fills || place != nil
        let frame = place?.frame ?? slot
        let scale: CGFloat = !isSmaller || screen.width <= 0 ? 1 : max(0.001, frame.width / screen.width)
        let shape = RoundedRectangle(cornerRadius: isSmaller ? (place?.cornerRadius ?? cornerRadius) / scale : 0, style: .continuous)
        let edge: Double = fills ? 0 : LivePreviewEdge.opacity
        return surface
            .frame(width: screen.width, height: screen.height)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.white.opacity(edge), lineWidth: LivePreviewEdge.width / scale) }
            .scaleEffect(scale, anchor: .topLeading)
            .offset(x: isSmaller ? frame.minX : 0, y: isSmaller ? frame.minY : 0)
            .allowsHitTesting(false)
        #else
        // On its side in an upright screen, the picture is as wide as the
        // screen is tall. Once the screen has turned too it's the same picture
        // in the same place, so that change can't be seen.
        let turn = fills ? quarterTurn : 0
        let whole = turn == 0 ? screen : CGSize(width: screen.height, height: screen.width)
        var size = fills ? whole : slot.size
        var centre = fills ? CGPoint(x: screen.width / 2, y: screen.height / 2) : CGPoint(x: slot.midX, y: slot.midY)
        var laidOut = LivePictureFrame.LaidOut.itsOwnSize
        if let place {
            size = place.frame.size
            centre = turned(CGPoint(x: place.frame.midX, y: place.frame.midY), by: turn)
            laidOut = .scaled(from: whole.width)
        }
        return surface
            .frame(height: fills && place == nil ? tabletop?.crease.minY : nil)
            .modifier(LivePictureFrame(size: size, centre: centre, cornerRadius: place?.cornerRadius ?? (fills ? 0 : cornerRadius),
                                       edge: fills || cornerRadius == 0 ? 0 : LivePreviewEdge.opacity, turn: turn,
                                       laidOut: laidOut, backdrop: backdrop, takesTouches: playback.phase != .preview && place == nil))
        #endif
    }

    #if os(iOS)
    /// How far the picture turns for a screen that hasn't turned with it.
    private var quarterTurn: Double {
        guard let side = playback.turnsTo, screen.height > screen.width else { return 0 }
        return side == .landscapeLeft ? -90 : 90
    }

    /// Where a point of multiview is on a screen that hasn't turned with it.
    private func turned(_ point: CGPoint, by turn: Double) -> CGPoint {
        guard turn != 0 else { return point }
        let x = point.x - room.width / 2, y = point.y - room.height / 2
        return turn > 0 ? CGPoint(x: screen.width / 2 - y, y: screen.height / 2 + x) : CGPoint(x: screen.width / 2 + y, y: screen.height / 2 - x)
    }
    #endif

    private var controls: some View {
        #if os(tvOS)
        LiveBroadcastTVControls(playback: playback, player: player, onBack: { playback.leaveFullScreen() },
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
                                   isTall: PhoneDuo.isDuo && screen.width < screen.height,
                                   isNarrow: screen.width < min(screen.height, 600), onBack: { playback.leaveFullScreen() })
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .safeAreaPadding(safe)
            .environment(\.layoutDirection, direction)
        #endif
    }
}

#if os(iOS)
/// A picture's size and place on iPhone and iPad, and every step between two of
/// them: one rectangle that moves, whatever it's made of.
private struct LivePictureFrame: ViewModifier, Animatable {
    enum LaidOut: Equatable {
        /// As big as it's seen, which the engine fits its picture to.
        case itsOwnSize
        /// As wide as this and scaled, which costs the engine nothing as it
        /// moves.
        case scaled(from: CGFloat)
    }

    var size: CGSize
    var centre: CGPoint
    var cornerRadius: CGFloat
    var edge: Double
    var turn: Double
    let laidOut: LaidOut
    let backdrop: Color
    /// A tap on the preview is the page's. Its Full Screen button and a second
    /// press on the channel are what open it. In multiview they're for what's
    /// over the pictures.
    let takesTouches: Bool

    typealias Numbers = AnimatablePair<CGSize.AnimatableData, AnimatablePair<CGPoint.AnimatableData, AnimatablePair<CGFloat, AnimatablePair<Double, Double>>>>
    nonisolated var animatableData: Numbers {
        get {
            AnimatablePair(size.animatableData, AnimatablePair(centre.animatableData, AnimatablePair(cornerRadius, AnimatablePair(edge, turn))))
        }
        set {
            size.animatableData = newValue.first
            centre.animatableData = newValue.second.first
            cornerRadius = newValue.second.second.first
            edge = newValue.second.second.second.first
            turn = newValue.second.second.second.second
        }
    }

    func body(content: Content) -> some View {
        var scale: CGFloat = 1
        if case .scaled(let width) = laidOut, width > 0 { scale = max(0.001, size.width / width) }
        let shape = RoundedRectangle(cornerRadius: max(0, cornerRadius / scale), style: .continuous)
        return content
            .frame(width: max(0, size.width / scale), height: max(0, size.height / scale), alignment: .top)
            .background(backdrop)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.white.opacity(edge), lineWidth: LivePreviewEdge.width / scale) }
            .allowsHitTesting(takesTouches)
            .scaleEffect(scale)
            .rotationEffect(.degrees(turn))
            .position(centre)
    }
}
#endif

/// What live TV at full screen tells the rest of the app, as every player does:
/// theme music stops, Apple TV stays awake, the iPhone turns with the device
/// and the large picture is the one a window would show.
///
/// There's one for as long as anything's on, whichever picture is the large
/// one, so changing places in multiview says nothing twice and takes nothing
/// away.
struct LiveBroadcastPresence: View {
    let playback: LiveBroadcastPlayback
    /// The large one.
    let player: LiveBroadcastPlayer
    #if os(iOS)
    @Binding var tabletop: DuoTabletop?
    let brightness: MobilePlayerBrightness
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @State private var isOpen = false

    private var isOpening: Bool { playback.phase == .expanding || playback.phase == .fullScreen }

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            #if os(iOS)
            .onDuoTabletopChange { tabletop in
                self.tabletop = tabletop
                if isOpening { PlayerOrientationCoordinator.shared.setDuoTabletop(tabletop != nil) }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                if isOpening { PlayerOrientationCoordinator.shared.refreshInterfaceOrientation() }
            }
            .onAppear { offerWindow() }
            // Once the pictures of multiview stand still, and not on the way.
            .onChange(of: player.isSmall ? nil : ObjectIdentifier(player)) { _, large in
                if large != nil { offerWindow() }
            }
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
