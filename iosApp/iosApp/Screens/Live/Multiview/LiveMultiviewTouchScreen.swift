#if os(iOS)
import SwiftUI
import UIKit

/// Multiview on iPhone, iPad and iPhone Duo: what lies over the pictures, and
/// the channels beside or under them.
///
/// The host draws the pictures. What belongs to one here, its corners, speaker,
/// controls and the reason it isn't there, moves with it: both change in the
/// same turn and on the same curve (`LiveMultiviewTouchPlace`). At full screen
/// nothing here shows or takes a touch, and it waits for the way back.
///
/// It's several layers in the host's own stack, and not one over all of it.
/// Each picture there has a depth of its own (`LiveMultiviewLayout.depth`), and
/// what belongs to it is just over that.
struct LiveMultiviewTouchScreen: View {
    let playback: LiveBroadcastPlayback
    let multiview: LiveMultiview
    let room: LiveMultiviewLayout.Room
    let places: [LiveMultiviewLayout.Place]

    @State private var controls = LiveBroadcastControlsState()
    @State private var desk = LiveMultiviewTouchDesk()
    @State private var hasAppeared = false
    /// A small picture is held over the large one.
    @State private var isOverLarge = false
    /// The channels were only up because the list always is, and go again when
    /// the screen has room at the side.
    @State private var listIsWhyChoosing = false
    /// Where this is in the window, which is where fingers are told of.
    @State private var origin = CGPoint.zero
    @State private var connection = ConnectionMonitor.shared
    @AppStorage("vivid.live.multiviewSaidMobileData") private var hasSaidMobileData = false
    @Environment(\.layoutDirection) private var direction
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var hasVoiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var hasSwitchControl

    private typealias Rules = LiveMultiviewTouchRules

    /// What changes when pictures move.
    private struct Arrangement: Equatable {
        let ids: [String]
        let stage: LiveMultiview.Stage
    }

    private struct Standing: Equatable {
        let hasList: Bool
        let stage: LiveMultiview.Stage
    }

    private var layout: LiveMultiviewLayout.Touch { LiveMultiviewLayout.Touch(room, isDuo: PhoneDuo.isDuo) }
    private var motion: Animation? { Rules.motion(reduceMotion: reduceMotion) }
    private var count: Int { multiview.tiles.count }
    private var isFullScreen: Bool { multiview.stage == .fullScreen }
    private var isChoosing: Bool { multiview.stage == .choosing }
    /// On the way back to the Live page. The pictures wait for the page to
    /// stand still, and all this fades meanwhile.
    private var isLeaving: Bool { playback.phase == .returning }
    private var staysAwake: Bool {
        Rules.controlsStay(multiview.large?.state, isStopped: multiview.isStoppedFromOutside, isAssisted: hasVoiceOver || hasSwitchControl)
    }

    var body: some View {
        let layout = layout, arrangement = Arrangement(ids: multiview.tiles.map(\.id), stage: multiview.stage)
        keeper(layout, arrangement)
            .zIndex(-0.5)
        layer(channels(layout), arrangement)
            .zIndex(-0.5)
        pictures(layout, arrangement)
        if let ghost = desk.ghost {
            layer(tile(ghost), arrangement)
                .zIndex(3)
        }
    }

    /// What every layer shares. Places are the screen's own, which never
    /// mirror.
    private func layer(_ content: some View, _ arrangement: Arrangement) -> some View {
        content
            .frame(width: room.size.width, height: room.size.height, alignment: .topLeading)
            .environment(\.layoutDirection, .leftToRight)
            .animation(motion, value: arrangement)
            .allowsHitTesting(!isFullScreen && !isLeaving)
            .accessibilityHidden(isFullScreen || isLeaving)
            .opacity(isLeaving ? 0 : 1)
            .animation(.easeOut(duration: 0.1), value: isLeaving)
            .accessibilityAction(.escape, leave)
    }

    /// Nothing to see: it keeps time, listens for what changes and has the
    /// keyboard's keys.
    private func keeper(_ layout: LiveMultiviewLayout.Touch, _ arrangement: Arrangement) -> some View {
        Color.clear
            .frame(width: room.size.width, height: room.size.height)
            .allowsHitTesting(false)
            .overlay { if !isFullScreen, !isLeaving { keys } }
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { origin = $0 }
            .onAppear {
                desk.prepare()
                hasAppeared = true
                controls.show(staying: staysAwake)
            }
            .task(id: layout.hasList ? !isFullScreen : isChoosing) {
                if layout.hasList ? !isFullScreen : isChoosing { await desk.keepTime() }
            }
            .onChange(of: Standing(hasList: layout.hasList, stage: multiview.stage), initial: true) { _, now in
                switch Rules.stageChange(hasList: now.hasList, stage: now.stage, count: count, listIsWhyChoosing: listIsWhyChoosing) {
                case .show:
                    listIsWhyChoosing = true
                    multiview.showChannels()
                case .putAway:
                    listIsWhyChoosing = false
                    moving { multiview.putChannelsAway() }
                case .nothing:
                    if !now.hasList { listIsWhyChoosing = false }
                }
            }
            .onChange(of: staysAwake) { _, stays in controls.show(staying: stays) }
            .onChange(of: layout.hasList) { controls.show(staying: staysAwake) }
            .onChange(of: arrangement) { old, new in
                // A new large one says what it is, and so do pictures that are
                // back from full screen.
                if !new.ids.isEmpty, old.ids.first != new.ids.first || old.stage != new.stage { controls.show(staying: staysAwake) }
                // It was there to read as the second one was added.
                if old.ids.count == 1, new.ids.count > 1, connection.isOnMobileData, layout.hasList || old.stage == .choosing { hasSaidMobileData = true }
                // One that closed under the finger.
                if let carried = multiview.carried, !new.ids.contains(carried.id) { multiview.carried = nil }
                desk.origins = desk.origins.filter { new.ids.contains($0.key) }
            }
            .onChange(of: heard) { old, new in
                guard !isFullScreen else { return }
                let said = Rules.announcements(from: old, to: new, most: LiveMultiview.deviceLimit ?? LiveMultiview.most)
                if !said.isEmpty { UIAccessibility.post(notification: .announcement, argument: said.joined(separator: ". ")) }
            }
            .onDisappear { multiview.carried = nil }
    }

    private var heard: [Rules.Heard] {
        multiview.tiles.map { tile in
            let words = LiveMultiviewText.Words(tile.channel, tile.programme)
            return Rules.Heard(id: tile.id, name: words.name ?? words.title, state: tile.state)
        }
    }

    // MARK: The pictures

    private func pictures(_ layout: LiveMultiviewLayout.Touch, _ arrangement: Arrangement) -> some View {
        ForEach(Array(multiview.tiles.enumerated()), id: \.element.id) { place, tile in
            if places.indices.contains(place) {
                let from = reduceMotion ? nil : start(of: tile.id, at: place, layout)
                let isCarried = multiview.carried?.id == tile.id
                layer(
                    LiveMultiviewTouchStand(places[place], from: from, carried: isCarried ? multiview.carried?.by ?? .zero : .zero, motion: motion) { size, radius in
                        picture(tile, at: place, layout, size: size, radius: radius)
                    }
                    .opacity(isFullScreen ? 0 : 1)
                    .accessibilityElement(children: .contain)
                    .accessibilitySortPriority(Double(20 - place)),
                    arrangement
                )
                .zIndex(LiveMultiviewLayout.depth(place, isCarried: isCarried || desk.arriving.contains(tile.id)) + LiveMultiviewLayout.overPicture)
                .transition(.asymmetric(insertion: from == nil ? .opacity : .identity, removal: .opacity))
            }
        }
    }

    /// A new channel starts at its card. The large one starts from the whole
    /// screen as all this opens, as its picture does. One that grows from the
    /// Live page's preview has its controls fade in where it's going.
    private func start(of id: String, at place: Int, _ layout: LiveMultiviewLayout.Touch) -> LiveMultiviewLayout.Place? {
        if let origin = desk.origins[id] { return origin }
        return !hasAppeared && place == 0 && playback.phase != .expanding ? layout.places(1, .fullScreen).first : nil
    }

    private func picture(_ tile: LiveMultiviewTile, at place: Int, _ layout: LiveMultiviewLayout.Touch, size: CGSize, radius: CGFloat) -> some View {
        let isLarge = place == 0, isHeard = multiview.heardID == tile.id, isStopped = multiview.isStoppedFromOutside
        let isAwake = controls.isShown || staysAwake, camera = layout.camera
        let look = LiveMultiviewTouchPicture.Look(
            isLarge: isLarge, isStopped: isStopped, showsControls: isLarge && isAwake && !isFullScreen,
            showsSpeaker: Rules.showsSpeaker(isHeard: isHeard, isLarge: isLarge, count: count, isAwake: isAwake,
                                             isChoosing: isChoosing && !layout.hasList),
            isTarget: isLarge && isOverLarge, isCarried: multiview.carried?.id == tile.id,
            offersChannels: !layout.hasList && !isChoosing, cameraLeft: camera.left, cameraRight: camera.right)
        return LiveMultiviewTouchPicture(tile: tile, look: look, size: size, radius: radius, logos: desk.logos, hand: hand(for: tile, at: place), act: act)
            .environment(\.layoutDirection, direction)
            .environment(\.mobilePlayerControlPressChanged) { pressed in
                controls.isPressed = pressed
                if !pressed { controls.show(staying: staysAwake) }
            }
            .background { voice(tile, at: place, isHeard: isHeard) }
    }

    private func act(_ act: LiveMultiviewTouchPicture.Act) {
        switch act {
        case .close: playback.leaveMultiview()
        case .channels: moving { multiview.showChannels() }
        case .fullScreen: if let large = multiview.large { moving { multiview.openFullScreen(large.id) } }
        case .startAgain: multiview.startAgain()
        }
    }

    /// Everything that moves a picture, whoever asks, is one motion.
    private func moving(_ change: () -> Void) { withAnimation(motion, change) }

    private func tap(_ tile: LiveMultiviewTile) {
        switch Rules.tap(onLarge: multiview.large?.id == tile.id, tile.state, isStopped: multiview.isStoppedFromOutside) {
        case .startAgain: multiview.startAgain()
        case .tryAgain: multiview.tryAgain(tile.id)
        case .makeLarge: moving { multiview.makeLarge(tile.id) }
        case .showControls: controls.toggle(staying: staysAwake)
        }
    }

    // MARK: Fingers on a picture

    private func hand(for tile: LiveMultiviewTile, at place: Int) -> LiveMultiviewTouchHand {
        var hand = LiveMultiviewTouchHand()
        hand.onTap = { _ in tap(tile) }
        hand.menu = { menu(for: tile) }
        if place > 0 || multiview.carried?.id == tile.id {
            hand.drag = .free
            hand.onDrag = { move in
                multiview.carried = .init(id: tile.id, by: move.by)
                let isOver = isOnLarge(move.finger)
                if isOver != isOverLarge { isOverLarge = isOver }
            }
            hand.onDrop = { move, isCancelled in drop(tile, swaps: !isCancelled && isOnLarge(move.finger)) }
        }
        return hand
    }

    private func isOnLarge(_ finger: CGPoint) -> Bool {
        places.first?.frame.contains(CGPoint(x: finger.x - origin.x, y: finger.y - origin.y)) == true
    }

    /// Its place changes and what it was carried goes back to nothing in the
    /// same motion, so it grows, or goes home, from where it was let go.
    private func drop(_ tile: LiveMultiviewTile, swaps: Bool) {
        isOverLarge = false
        let settled = LiveMultiview.Carried(id: tile.id, by: .zero)
        settle {
            multiview.carried = settled
            if swaps, multiview.tile(tile.id) != nil { multiview.makeLarge(tile.id) }
        } then: {
            // Not if it has been picked up again on its way.
            if multiview.carried == settled { multiview.carried = nil }
        }
    }

    /// `next` can come twice, as SwiftUI may drop a completion when the page
    /// goes at the same moment.
    private func settle(_ change: () -> Void, then next: @escaping @MainActor () -> Void) {
        guard let motion else {
            change()
            return next()
        }
        withAnimation(motion, change, completion: { next() })
        Task {
            try? await Task.sleep(for: .seconds(1))
            next()
        }
    }

    private func menu(for tile: LiveMultiviewTile) -> UIMenu? {
        let offers = Rules.offers(tile.state, isHeard: multiview.heardID == tile.id, count: count)
        guard !offers.isEmpty else { return nil }
        return UIMenu(children: offers.map { offer in
            UIAction(title: title(offer), image: UIImage(systemName: symbol(offer))) { _ in perform(offer, tile.id) }
        })
    }

    private func title(_ offer: Rules.Offer) -> String {
        switch offer {
        case .hear: LiveMultiviewText.hear
        case .fullScreen: Rules.fullScreen
        case .remove: Rules.remove
        }
    }

    private func symbol(_ offer: Rules.Offer) -> String {
        switch offer {
        case .hear: "speaker.wave.2"
        case .fullScreen: "arrow.down.left.and.arrow.up.right"
        case .remove: "minus.circle"
        }
    }

    private func perform(_ offer: Rules.Offer, _ id: String) {
        switch offer {
        case .hear:
            multiview.hear(id)
            controls.show(staying: staysAwake)
        case .fullScreen: moving { multiview.openFullScreen(id) }
        case .remove: moving { multiview.remove(id) }
        }
    }

    // MARK: VoiceOver

    /// One thing for each picture: what it is, where it stands, and what's
    /// done with it. The buttons over the large one come after it.
    private func voice(_ tile: LiveMultiviewTile, at place: Int, isHeard: Bool) -> some View {
        let words = LiveMultiviewText.Words(tile.channel, tile.programme)
        var label = words.spoken, press = place == 0 ? Rules.fullScreen : LiveMultiviewText.makeLarge
        if case .closed(let reason) = tile.state {
            label = LiveMultiviewText.closed(words.name ?? words.title, reason)
            press = LiveMultiviewText.words(reason).action
        }
        if multiview.isStoppedFromOutside { press = String(localized: "Play") }
        let offers = Rules.offers(tile.state, isHeard: isHeard, count: count).filter { place > 0 || $0 != .fullScreen }
        return Color.clear
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityValue(Text(verbatim: LiveMultiviewText.place(place, of: count, isHeard: isHeard)))
            .accessibilityHint(Text(verbatim: press))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                let tap = Rules.tap(onLarge: place == 0, tile.state, isStopped: multiview.isStoppedFromOutside)
                if tap == .showControls { act(.fullScreen) } else { self.tap(tile) }
            }
            .accessibilityActions {
                ForEach(offers, id: \.self) { offer in
                    Button { perform(offer, tile.id) } label: { Text(verbatim: title(offer)) }
                }
            }
    }

    // MARK: The channels

    @ViewBuilder
    private func channels(_ layout: LiveMultiviewLayout.Touch) -> some View {
        if let channels = desk.channels {
            let line = line(channels)
            if layout.hasList {
                let top = layout.listTop(count)
                LiveMultiviewTouchList(desk: desk, channels: channels, width: room.size.width, line: line, mark: mark,
                                       hand: { card, mark in hand(for: card, mark, layout) }, press: { press($0, from: nil) }, motion: motion)
                    .environment(\.layoutDirection, direction)
                    .frame(width: room.size.width, height: max(0, room.size.height - top))
                    .offset(y: top)
                    .opacity(isFullScreen ? 0 : 1)
                    .transition(.opacity)
            } else if isChoosing {
                LiveMultiviewTouchTray(desk: desk, channels: channels, tray: tray(layout), line: line, cameraRoom: layout.rowRoom, mark: mark,
                                       hand: { card, mark in hand(for: card, mark, layout) }, press: { press($0, from: nil) }, hide: hide)
                    .environment(\.layoutDirection, direction)
                    .frame(width: room.size.width, height: room.size.height)
                    .transition(reduceMotion ? .opacity.animation(.easeOut(duration: 0.2)) : .opacity.combined(with: .offset(y: 24)))
            }
        }
    }

    private func tray(_ layout: LiveMultiviewLayout.Touch) -> Rules.Tray {
        Rules.Tray(layout.tray, typeSize: typeSize, floor: layout.lowest(count))
    }

    private func mark(_ card: LiveMultiviewChannels.Card) -> LiveMultiviewTouchMark {
        let isOn = multiview.isOn(card.id)
        return LiveMultiviewTouchMark(isOn: isOn, isOnly: isOn && count < 2, limit: isOn ? nil : multiview.limit ?? multiview.limit(adding: card.channel))
    }

    private func line(_ channels: LiveMultiviewChannels) -> String? {
        if let flash = desk.flash { return LiveMultiviewText.line(flash) }
        let wasRefused = multiview.tiles.contains { $0.state == .closed(.refused) }
        if let limit = Rules.limit(multiview.limit, channel: accountLimit(channels), wasRefused: wasRefused) { return LiveMultiviewText.line(limit) }
        return Rules.saysMobileData(count: count, isOnMobileData: connection.isOnMobileData, wasSaid: hasSaidMobileData) ? Rules.mobileData : nil
    }

    /// Limits go by account, so one channel of each playlist listed is asked
    /// about, and another where that one is only too much by being 4K. Nothing
    /// is said while any of them has room.
    private func accountLimit(_ channels: LiveMultiviewChannels) -> LiveMultiview.Limit? {
        var asked = Set<String>(), found: LiveMultiview.Limit?
        let all = LivePlaylistStore.shared.playlists.count
        for card in channels.cards {
            guard asked.count < all else { break }
            guard !multiview.isOn(card.id), !asked.contains(card.channel.playlistID) else { continue }
            guard let limit = multiview.limit(adding: card.channel) else { return nil }
            if limit != .fourK { asked.insert(card.channel.playlistID) }
            if found == nil { found = limit }
        }
        return found
    }

    /// `from` is where its tile is, in the window.
    private func press(_ card: LiveMultiviewChannels.Card, from tile: CGRect?, radius: CGFloat = 0) {
        let isOn = multiview.isOn(card.id), limit = isOn ? nil : multiview.limit ?? multiview.limit(adding: card.channel)
        switch Rules.press(isOn: isOn, count: count, limit: limit) {
        case .remove: moving { multiview.remove(card.id) }
        case .sayWhy(let limit): desk.say(limit)
        case .nothing: break
        case .add:
            if let tile {
                desk.sends(card.id, from: LiveMultiviewLayout.Place(frame: tile.offsetBy(dx: -origin.x, dy: -origin.y), cornerRadius: radius))
            } else {
                desk.origins[card.id] = nil
            }
            moving {
                if !multiview.add(card.channel) { desk.origins[card.id] = nil }
            }
        }
    }

    private func hide() { moving { multiview.putChannelsAway() } }

    // MARK: Fingers on a channel

    private func hand(for card: LiveMultiviewChannels.Card, _ mark: LiveMultiviewTouchMark, _ layout: LiveMultiviewLayout.Touch) -> LiveMultiviewTouchHand {
        var hand = LiveMultiviewTouchHand()
        let tray = layout.tray
        if layout.hasList {
            hand.onTap = { row in press(card, from: rowTile(in: row), radius: LiveTouchPhoneMetrics.tileRadius) }
            return hand
        }
        hand.onTap = { press(card, from: CGRect(origin: $0.origin, size: tray.tile), radius: tray.tileRadius) }
        // There's nothing to drag at a limit, or of one that's on. One that's
        // under way as that changes still ends.
        if !mark.isOn, mark.limit == nil { hand.drag = .up }
        hand.onDrag = { move in
            let frame = CGRect(origin: move.from.origin, size: tray.tile).offsetBy(dx: move.by.width - origin.x, dy: move.by.height - origin.y)
            desk.ghost = .init(card: card, frame: frame, radius: tray.tileRadius)
        }
        hand.onDrop = { move, isCancelled in
            guard let ghost = desk.ghost else { return }
            if !isCancelled, !multiview.isOn(card.id), move.finger.y - origin.y < self.tray(layout).top {
                desk.ghost = nil
                return press(card, from: ghost.frame.offsetBy(dx: origin.x, dy: origin.y), radius: ghost.radius)
            }
            // Back to its card.
            let home = CGRect(origin: move.from.origin, size: tray.tile).offsetBy(dx: -origin.x, dy: -origin.y)
            let waiting = LiveMultiviewTouchDesk.Ghost(card: card, frame: home, radius: tray.tileRadius)
            settle { desk.ghost = waiting } then: {
                if desk.ghost == waiting { desk.ghost = nil }
            }
        }
        return hand
    }

    private func rowTile(in row: CGRect) -> CGRect {
        let size = LiveTouchPhoneMetrics.tileSize, inset = LiveTouchPhoneMetrics.tileInset
        return CGRect(x: direction == .rightToLeft ? row.maxX - inset - size.width : row.minX + inset, y: row.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    private func tile(_ ghost: LiveMultiviewTouchDesk.Ghost) -> some View {
        LiveMultiviewTouchTile(card: ghost.card, size: ghost.frame.size, radius: ghost.radius, tone: 0.17, logos: desk.logos)
            .background(.black, in: RoundedRectangle(cornerRadius: ghost.radius, style: .continuous))
            .shadow(color: .black.opacity(0.6), radius: 17, y: 14)
            .position(x: ghost.frame.midX, y: ghost.frame.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    // MARK: Leaving

    /// Escape on a keyboard, and VoiceOver's scrub: the channels go first
    /// where they can.
    private func leave() {
        if isChoosing, !layout.hasList { hide() } else { playback.leaveMultiview() }
    }

    /// A hardware keyboard's Escape, and Space once something outside Vivid
    /// has stopped the pictures. There's no pausing them here.
    private var keys: some View {
        Group {
            Button("Close", action: leave).keyboardShortcut(.escape, modifiers: [])
            if multiview.isStoppedFromOutside {
                Button("Play") { multiview.startAgain() }.keyboardShortcut(.space, modifiers: [])
            }
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}
#endif
