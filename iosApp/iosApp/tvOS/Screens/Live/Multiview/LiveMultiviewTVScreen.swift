#if os(tvOS)
import SwiftUI

/// Apple TV's side of multiview: see `LiveMultiviewScreen`.
///
/// Three layers, none of which the pictures are in. At the bottom are the
/// things that take focus over the pictures, which are real buttons that never
/// animate, so the focus engine always finds them where they'll be. Over those
/// is what's drawn on each picture, which goes with its picture on the same
/// curve. On top are the channels, the words under the pictures and the hold
/// menu. docs/apple-tv-focus.md has the whole of it.
struct LiveMultiviewTVScreen: View {
    let playback: LiveBroadcastPlayback
    let multiview: LiveMultiview
    let room: LiveMultiviewLayout.Room
    let places: [LiveMultiviewLayout.Place]

    typealias Stop = TVLiveMultiviewNavigation.Stop

    @State private var model: TVLiveMultiviewModel
    /// The large picture's ring and marks start where the picture does, at full
    /// screen, when that's where multiview was opened from.
    @State private var hasOpened = false
    /// Opened from the Live page, the picture comes from the preview, which
    /// isn't known here, so nothing is drawn on it until it's in its place.
    @State private var hasLanded: Bool
    @State private var claiming: Task<Void, Never>?
    @FocusState private var focus: Stop?
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    init(playback: LiveBroadcastPlayback, multiview: LiveMultiview, room: LiveMultiviewLayout.Room, places: [LiveMultiviewLayout.Place]) {
        self.playback = playback
        self.multiview = multiview
        self.room = room
        self.places = places
        _model = State(initialValue: TVLiveMultiviewModel(playback: playback, multiview: multiview))
        _hasLanded = State(initialValue: playback.phase == .fullScreen)
    }

    /// Live's own curve and time, which the pictures move on as well.
    static let motion = Animation.timingCurve(0.22, 0.8, 0.24, 1, duration: 0.56)
    static let fade = Animation.easeOut(duration: 0.18)

    private var isFullScreen: Bool { multiview.stage == .fullScreen }

    var body: some View {
        ZStack(alignment: .topLeading) {
            targets
            looks
            TVLiveMultiviewCaption(words: words, isShown: multiview.stage == .watching && model.isAwake, isLit: focus == .channels)
            if multiview.stage == .choosing {
                TVLiveMultiviewRow(model: model, focus: $focus, canTake: canTake)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.2))))
            }
            if let place = model.navigation.menu, places.indices.contains(place) {
                menu(on: place)
            }
        }
        .frame(width: room.size.width, height: room.size.height, alignment: .topLeading)
        .background { TVLiveMultiviewArrows(isActive: !isFullScreen) { model.wake() } }
        .onExitCommand(perform: isFullScreen ? nil : { model.back() })
        .onPlayPauseCommand(perform: isFullScreen ? nil : { model.playPause() })
        .onAppear {
            model.voiceOver = voiceOver
            model.appeared()
            hasOpened = true
        }
        .onDisappear {
            claiming?.cancel()
            model.disappeared()
        }
        .onChange(of: multiview.stage) { _, stage in model.stageChanged(to: stage) }
        .onChange(of: multiview.tiles.map(\.id)) { model.tilesChanged() }
        .onChange(of: voiceOver) { _, isOn in model.voiceOver = isOn }
        .onChange(of: model.claims, initial: true) { claimFocus() }
        .onChange(of: focus) { _, stop in
            if stop == model.navigation.current {
                claiming?.cancel()
                claiming = nil
            } else if claiming == nil {
                // While it's being put somewhere, where the focus engine leaves
                // it meanwhile isn't where the viewer went.
                if let stop { model.focused(stop) } else { model.lostFocus() }
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(560))
            if !Task.isCancelled { hasLanded = true }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { model.tick() }
            }
        }
    }

    // MARK: Focus

    /// VoiceOver goes through everything by itself, and says of a button that's
    /// turned off that it can't be pressed.
    private func canTake(_ stop: Stop) -> Bool {
        if voiceOver, model.navigation.menu == nil { return !isFullScreen }
        return model.navigation.canTake(stop, firstCard: multiview.stage == .choosing ? model.channels.cards.first?.id : nil)
    }

    /// Puts the remote where the model has it. What takes it has often only
    /// just been made or turned on, so it's offered again for a moment.
    private func claimFocus() {
        claiming?.cancel()
        claiming = Task {
            for wait in [0, 30, 60, 100, 160, 240] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled else { return }
                guard !isFullScreen, focus != model.navigation.current else { break }
                focus = model.navigation.current
            }
            claiming = nil
        }
    }

    /// A button over each place, and the one under them. They stay put while
    /// the pictures move.
    private var targets: some View {
        ZStack(alignment: .topLeading) {
            if !places.isEmpty, !isFullScreen {
                let area = places.map(\.frame).reduce(places[0].frame) { $0.union($1) }
                ZStack(alignment: .topLeading) {
                    ForEach(Array(multiview.tiles.prefix(places.count).enumerated()), id: \.offset) { place, tile in
                        let frame = places[place].frame
                        target(place, tile)
                            .frame(width: frame.width, height: frame.height)
                            .padding(.leading, frame.minX - area.minX)
                            .padding(.top, frame.minY - area.minY)
                    }
                }
                .frame(width: area.width, height: area.height, alignment: .topLeading)
                .focusSection()
                .padding(.leading, area.minX)
                .padding(.top, area.minY)
                .environment(\.layoutDirection, .leftToRight)
            }
            if multiview.stage == .watching, multiview.tiles.count > 1 {
                HStack {
                    Spacer(minLength: 0)
                    Button { model.pressChannels() } label: { Self.clear }
                        .buttonStyle(Bare())
                        .frame(width: 52, height: 52)
                        .focused($focus, equals: .channels)
                        .disabled(!canTake(.channels))
                        .accessibilityLabel(Text(verbatim: LiveMultiviewText.channels))
                }
                .frame(width: room.size.width - 160)
                .focusSection()
                .padding(.leading, 80)
                .padding(.top, TVLiveMultiviewCaption.top + 10)
            }
        }
        .transaction { $0.animation = nil }
    }

    /// Nothing that's fully clear can take focus.
    private static var clear: some View { Color.white.opacity(0.001).contentShape(Rectangle()) }

    /// The ring is drawn with the picture.
    struct Bare: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label.focusEffectDisabled() }
    }

    private func target(_ place: Int, _ tile: LiveMultiviewTile) -> some View {
        Button { model.press(place) } label: { Self.clear }
            .buttonStyle(Bare())
            .highPriorityGesture(LongPressGesture(minimumDuration: TVLiveGuide.holdDuration).onEnded { _ in model.hold(place) })
            .focused($focus, equals: .place(place))
            .disabled(!canTake(.place(place)))
            .accessibilityLabel(Text(verbatim: label(of: tile, at: place)))
            .accessibilityHint(Text(verbatim: hint(of: tile, at: place)))
            .accessibilityActions {
                ForEach(model.actions(on: place)) { action in
                    Button { model.perform(action, on: place) } label: { Text(verbatim: action.title) }
                }
            }
    }

    private func label(of tile: LiveMultiviewTile, at place: Int) -> String {
        if case .closed(let reason) = tile.state { return LiveMultiviewText.closed(tile.name, reason) }
        return tile.words.spoken + ". " + LiveMultiviewText.place(place, of: multiview.tiles.count, isHeard: multiview.heardID == tile.id)
    }

    /// What a press does.
    private func hint(of tile: LiveMultiviewTile, at place: Int) -> String {
        if multiview.isStoppedFromOutside { return String(localized: "Play") }
        if case .closed(let reason) = tile.state { return LiveMultiviewText.words(reason).action }
        if place > 0 { return LiveMultiviewText.makeLarge }
        return multiview.stage == .watching ? String(localized: "Full Screen") : ""
    }

    // MARK: On the pictures

    private var looks: some View {
        let frames = Dictionary(multiview.tiles.enumerated().map { ($1.id, frame(of: $1, at: $0)) }) { first, _ in first }
        return ZStack(alignment: .topLeading) {
            ForEach(multiview.tiles) { tile in
                let place = multiview.tiles.firstIndex { $0.id == tile.id } ?? 0
                let frame = frames[tile.id] ?? .zero, others = others(than: tile, at: frame, frames)
                TVLiveMultiviewLook(
                    tile: tile, isLarge: place == 0, size: frame.size, cornerRadius: cornerRadius(at: place),
                    isLit: model.litPlace == place && !isFullScreen && hasLanded, showsSound: model.showsSound(tile.id, at: place) && hasLanded,
                    showsPlay: place == 0 && multiview.isStoppedFromOutside, isHidden: isFullScreen && place > 0, direction: direction,
                    onClosed: { model.closed(tile, $0) })
                    .clipShape(TVLiveMultiviewCut(isInFront: place == 0, others: others))
                    .position(x: frame.midX, y: frame.midY)
                    .animation(reduceMotion ? nil : Self.motion, value: frame)
                    .animation(reduceMotion ? nil : Self.motion, value: others)
                    .zIndex(place == 0 ? 1 : 0)
                    .onAppear {
                        guard model.arrivals[tile.id] != nil else { return }
                        // Drawn where its card is first, and then it's off.
                        DispatchQueue.main.async { model.arrived(tile.id) }
                    }
                    .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.2))))
            }
        }
        .frame(width: room.size.width, height: room.size.height, alignment: .topLeading)
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func frame(of tile: LiveMultiviewTile, at place: Int) -> CGRect {
        if place == 0, !hasOpened { return CGRect(origin: .zero, size: room.size) }
        if let card = model.arrivals[tile.id], !reduceMotion { return card }
        return places.indices.contains(place) ? places[place].frame : .zero
    }

    private func cornerRadius(at place: Int) -> CGFloat {
        if place == 0, !hasOpened { return 0 }
        return places.indices.contains(place) ? places[place].cornerRadius : 0
    }

    /// Where the other pictures are, from this one's corner.
    private func others(than tile: LiveMultiviewTile, at frame: CGRect, _ frames: [String: CGRect]) -> TVLiveMultiviewCut.Rects {
        var others = TVLiveMultiviewCut.Rects.away
        for other in multiview.tiles where other.id != tile.id {
            guard let rect = frames[other.id] else { continue }
            others.set(model.slot(of: other.id), to: rect.offsetBy(dx: -frame.minX, dy: -frame.minY))
        }
        return others
    }

    private var words: LiveMultiviewText.Words? {
        multiview.tiles.indices.contains(model.namedPlace) ? multiview.tiles[model.namedPlace].words : nil
    }

    // MARK: The hold menu

    private func menu(on place: Int) -> some View {
        let actions = model.actions(on: place), height = TVLiveChannelMenu.height(rows: actions.count, groups: 1)
        let corner = Self.menuCorner(beside: places[place].frame, height: height, in: room)
        return VStack(spacing: 0) {
            ForEach(actions) { action in
                Button { model.perform(action, on: place) } label: {
                    HStack {
                        Text(verbatim: action.title)
                        Spacer(minLength: 12)
                        TVLivePlaylistMenu.Symbol(name: action.symbol)
                    }
                }
                .buttonStyle(TVLivePlaylistMenu.RowStyle())
                .focused($focus, equals: .menu(action))
            }
        }
        .modifier(TVLivePlaylistMenu.Panel { model.closeMenu() })
        .padding(.leading, corner.x)
        .padding(.top, corner.y)
    }

    /// Beside a small picture, on the large one's side of it, and in the far
    /// corner of the large one. From the leading edge, which is the right
    /// where the app reads that way.
    static func menuCorner(beside place: CGRect, height: CGFloat, in room: LiveMultiviewLayout.Room) -> CGPoint {
        let leading = room.isRightToLeft ? room.size.width - place.maxX : place.minX
        let isSmall = leading > room.size.width * 0.47
        let x = (isSmall ? leading : leading + place.width) - TVLivePlaylistMenu.width - 24
        return CGPoint(x: x, y: isSmall ? min(place.minY, room.size.height - 40 - height) : place.maxY - height - 24)
    }
}

extension TVLiveMultiviewNavigation.Action {
    var title: String {
        switch self {
        case .hear: LiveMultiviewText.hear
        case .fullScreen: String(localized: "Full Screen")
        case .remove: String(localized: "Remove")
        }
    }

    var symbol: String {
        switch self {
        case .hear: "speaker.wave.2"
        case .fullScreen: "arrow.down.left.and.arrow.up.right"
        case .remove: "minus.circle"
        }
    }
}

/// Hears an arrow go down, whether or not focus has anywhere to go, so the ring
/// shows for any of them. It takes nothing from the focused button.
private struct TVLiveMultiviewArrows: UIViewRepresentable {
    var isActive: Bool
    var onPress: () -> Void

    func makeUIView(context: Context) -> Watcher {
        let view = Watcher()
        view.settings = self
        return view
    }

    func updateUIView(_ view: Watcher, context: Context) { view.settings = self }

    final class Watcher: TVWindowRemoteObserverView {
        var settings = TVLiveMultiviewArrows(isActive: false) {}
        override var isActive: Bool { settings.isActive }

        override func buildRecognizers() -> [UIGestureRecognizer] {
            let presses = TVArrowPressLifecycleRecognizer()
            let arrows: [UIPress.PressType] = [.upArrow, .downArrow, .leftArrow, .rightArrow]
            presses.allowedPressTypes = arrows.map { NSNumber(value: $0.rawValue) }
            // No touches: see `TVLiveArrowPressView`.
            presses.allowedTouchTypes = []
            presses.cancelsTouchesInView = false
            presses.delegate = self
            presses.onBegan = { [weak self] _, _ in
                guard let self, self.isActive else { return }
                self.settings.onPress()
            }
            return [presses]
        }
    }
}
#endif
