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
    @State private var opening = LiveOpening.shared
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
            // One chosen in Search plays as Search gets out of the way.
            .task(id: opening.channel?.id != nil && !isCovered) {
                if opening.channel != nil, !isCovered, let channel = opening.take() { playback.press(channel) }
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
            .onChange(of: playback.hasPicturesWithoutPlaylist) { _, lost in
                // Not at once: this can come part-way through another change to
                // the pictures, which would then take the wrong one.
                if lost { Task { playback.removePicturesWithoutPlaylist() } }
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
///
/// In multiview it draws every picture, each where `LiveMultiviewLayout` says,
/// with the screen that goes over them. A picture keeps its view for as long as
/// its player lives. A swap, full screen and the page only change where that
/// view is, all in one animation, so nothing is built, loaded or faded.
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
    /// What multiview was last laid out in. The screen can turn under it on the
    /// way back to the page, and it stays as it was until it has gone.
    @State private var lastRoom: LiveMultiviewLayout.Room?
    #if os(iOS)
    @State private var tabletop: DuoTabletop?
    @State private var brightness = MobilePlayerBrightness()
    @Environment(\.duoSideStrip) private var duoSideStrip
    #endif

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let player = playback.player, let place = slot ?? lastSlot {
                let room = room, places = places(in: room)
                presence(of: player)
                if let multiview = playback.multiview {
                    Color.black
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.asymmetric(insertion: playback.phase == .fullScreen ? .identity : .opacity, removal: .opacity))
                        .zIndex(-1)
                    // It stays at full screen, unseen and out of reach: what it
                    // has over the pictures leaves with them and comes back with
                    // them. It stays on the way back to the page as well, where
                    // it fades on iPhone and iPad, and where focus has somewhere
                    // to be on Apple TV.
                    #if os(tvOS)
                    LiveMultiviewScreen(playback: playback, multiview: multiview, room: room, places: places, direction: direction)
                        .frame(width: screen.width, height: screen.height)
                        .allowsHitTesting(multiview.stage != .fullScreen && playback.phase != .returning)
                        .transition(.asymmetric(insertion: playback.phase == .fullScreen ? .identity : .opacity, removal: .opacity))
                        .zIndex(3)
                    #else
                    // Several layers, each just over what it belongs to, so
                    // nothing of a picture that's behind another is drawn over
                    // that one.
                    LiveMultiviewScreen(playback: playback, multiview: multiview, room: room, places: places, direction: direction)
                    #endif
                }
                if playback.showsGuide {
                    Color.black
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                        .zIndex(-1)
                    #if os(tvOS)
                    TVLivePlayerGuide(playback: playback, player: player)
                        .environment(\.layoutDirection, direction)
                        .frame(width: screen.width, height: screen.height)
                        .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.2))))
                        .zIndex(3)
                    #else
                    LivePlayerGuide(playback: playback, player: player, layout: LivePlayerGuideLayout(room, isDuo: PhoneDuo.isDuo), direction: direction)
                        .frame(width: screen.width, height: screen.height)
                        .transition(.opacity.animation(.easeOut(duration: 0.2)))
                        .zIndex(3)
                    #endif
                }
                ForEach(pictures) { picture in
                    self.picture(picture, slot: place, places: places, in: room)
                        .frame(width: screen.width, height: screen.height)
                        .opacity(slot == nil && !playback.fillsScreen ? 0 : 1)
                        // One that's still opening is black, and under the
                        // others while they make room for it.
                        .zIndex(picture.seat == 0 || picture.id == carriedID || picture.player.hasPicture
                            ? LiveMultiviewLayout.depth(picture.seat, isCarried: picture.id == carriedID) : -0.4)
                        .transition(.opacity)
                }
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
        .onChange(of: playback.multiview == nil ? nil : room) { _, room in
            if let room, playback.phase != .returning { lastRoom = room }
        }
        #if os(iOS)
        .onChange(of: screen, initial: true) { _, screen in playback.screen = screen }
        #endif
    }

    // MARK: The pictures

    private struct Picture: Identifiable {
        let player: LiveBroadcastPlayer
        /// Its place in multiview, from the large one on.
        let seat: Int
        /// Which of the places is its own.
        var place = 0
        let channelID: String?
        var id: ObjectIdentifier { ObjectIdentifier(player) }
    }

    /// Always in the order they were made, so a swap moves nothing in the list.
    private var pictures: [Picture] {
        _ = playback.afterwards
        guard let multiview = playback.multiview else {
            return playback.player.map { [Picture(player: $0, seat: 0, channelID: nil)] } ?? []
        }
        let shown = multiview.shown
        return multiview.tiles.enumerated().compactMap { seat, tile in
            tile.player.map { Picture(player: $0, seat: seat, place: shown.firstIndex { $0 === tile } ?? seat, channelID: tile.id) }
        }.sorted { $0.player.number < $1.player.number }
    }

    private var carriedID: ObjectIdentifier? {
        guard let multiview = playback.multiview, let carried = multiview.carried else { return nil }
        return multiview.tile(carried.id)?.player.map(ObjectIdentifier.init)
    }

    private func picture(_ picture: Picture, slot: CGRect, places: [LiveMultiviewLayout.Place], in room: LiveMultiviewLayout.Room) -> some View {
        let multiview = playback.multiview
        // At full screen the large one is the ordinary player's picture.
        let isOrdinary = multiview == nil || (picture.seat == 0 && (multiview?.stage == .fullScreen || places.isEmpty))
        let place = multiview == nil && playback.showsGuide ? guidePlace(in: room)
            : isOrdinary || !places.indices.contains(picture.place) ? nil : places[picture.place]
        let carried = multiview?.carried.flatMap { $0.id == picture.channelID ? $0.by : nil } ?? .zero
        #if os(iOS)
        let view = LiveBroadcastPicture(playback: playback, player: picture.player, isLarge: picture.seat == 0, place: place, room: room.size,
                                        slot: slot, cornerRadius: cornerRadius, screen: screen, insets: insets, direction: direction,
                                        tabletop: tabletop, brightness: brightness)
        #else
        let view = LiveBroadcastPicture(playback: playback, player: picture.player, isLarge: picture.seat == 0, place: place,
                                        slot: slot, cornerRadius: cornerRadius, screen: screen, insets: insets, direction: direction)
        #endif
        // One with no place to go to isn't seen.
        return view
            .offset(carried)
            .opacity((isOrdinary || place != nil) && multiview?.isFading != true ? 1 : 0)
    }

    /// Where the picture is over the guide.
    private func guidePlace(in room: LiveMultiviewLayout.Room) -> LiveMultiviewLayout.Place {
        #if os(tvOS)
        TVLivePlayerGuide.place(in: screen)
        #else
        LivePlayerGuideLayout(room, isDuo: PhoneDuo.isDuo).place
        #endif
    }

    private func presence(of player: LiveBroadcastPlayer) -> some View {
        #if os(iOS)
        LiveBroadcastPresence(playback: playback, player: player, tabletop: $tabletop, brightness: brightness)
            .id(playback.sitting)
            .frame(width: screen.width, height: screen.height)
        #else
        LiveBroadcastPresence(playback: playback, player: player)
            .id(playback.sitting)
        #endif
    }

    // MARK: Multiview

    private var room: LiveMultiviewLayout.Room {
        if playback.phase == .returning, let lastRoom { return lastRoom }
        let isRightToLeft = direction == .rightToLeft
        var room = LiveMultiviewLayout.Room(size: screen)
        room.top = insets.top
        room.bottom = insets.bottom
        room.left = isRightToLeft ? insets.trailing : insets.leading
        room.right = isRightToLeft ? insets.leading : insets.trailing
        room.isRightToLeft = isRightToLeft
        #if os(iOS)
        room.crease = tabletop?.crease
        #endif
        return room
    }

    private func places(in room: LiveMultiviewLayout.Room) -> [LiveMultiviewLayout.Place] {
        playback.multiview?.places(in: room) ?? []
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
