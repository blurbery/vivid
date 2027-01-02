#if os(tvOS)
import Observation
import SwiftUI

/// What Apple TV's multiview does with the remote, beside where its rules say
/// it goes: waking and resting, the hold menu, adding from a card, and where
/// focus is put when what had it has gone.
///
/// It owns no picture. Everything it asks for is a call on `LiveMultiview`,
/// which moves the pictures, and the screen follows that.
@MainActor
@Observable
final class TVLiveMultiviewModel {
    typealias Navigation = TVLiveMultiviewNavigation
    typealias Stop = TVLiveMultiviewNavigation.Stop

    private(set) var navigation: Navigation
    /// The ring, the name and the button show. While choosing they always do.
    private(set) var isAwake = true
    /// A press on a channel that can't be added brightens the line that says
    /// why, for a moment.
    private(set) var isLineLit = false
    /// Goes up each time focus has to be put where `navigation.current` is.
    private(set) var claims = 0
    /// Goes up as the row opens or shows another category, and its cards rise.
    private(set) var deals = 0
    /// Where a channel that was just added flies from: its card.
    private(set) var arrivals: [String: CGRect] = [:]
    /// Made as the row first opens: someone who only watches needs none.
    @ObservationIgnored private(set) lazy var channels: LiveMultiviewChannels = {
        hasChannels = true
        return makeChannels()
    }()

    @ObservationIgnored private var hasChannels = false
    @ObservationIgnored private let makeChannels: () -> LiveMultiviewChannels
    @ObservationIgnored let playback: LiveBroadcastPlayback
    @ObservationIgnored let multiview: LiveMultiview
    @ObservationIgnored var voiceOver = false { didSet { if voiceOver != oldValue { wake() } } }
    /// Where each card is on the screen.
    @ObservationIgnored var cardFrames: [String: CGRect] = [:]
    /// Which of four a picture is, for as long as it's here (`slot(of:)`).
    @ObservationIgnored private var slots: [String: Int] = [:]
    /// Whose hold menu is open.
    @ObservationIgnored private var menuID: String?
    @ObservationIgnored private var resting: Task<Void, Never>?
    @ObservationIgnored private var dimming: Task<Void, Never>?
    @ObservationIgnored private var browsing: Task<Void, Never>?
    /// The row opened with nothing in it yet, so the remote goes to its first
    /// card once there is one.
    @ObservationIgnored private var isWaitingForCards = false
    @ObservationIgnored var say: (String) -> Void = { UIAccessibility.post(notification: .announcement, argument: $0) }

    /// Cheap, as SwiftUI can make one it doesn't keep.
    init(playback: LiveBroadcastPlayback, multiview: LiveMultiview, channels: @escaping () -> LiveMultiviewChannels = { LiveMultiviewChannels() }) {
        self.playback = playback
        self.multiview = multiview
        makeChannels = channels
        navigation = Navigation(stage: multiview.stage, count: multiview.tiles.count, chosen: .liveNow, style: multiview.style)
    }

    // MARK: Coming and going

    func appeared() {
        if multiview.stage == .choosing { openRow() } else { claim(.place(multiview.largePlace)) }
        wake()
    }

    func disappeared() {
        for task in [resting, dimming, browsing] { task?.cancel() }
        if hasChannels { channels.stop() }
    }

    /// The channels came up or went, or full screen did.
    func stageChanged(to stage: LiveMultiview.Stage) {
        let was = navigation.stage
        navigation.stage = stage
        _ = navigation.closeMenu()
        _ = navigation.stayHere()
        switch stage {
        case .choosing:
            // In the order they're in now.
            if hasChannels { channels.choose(channels.chosen) }
            openRow()
        case .watching:
            if was == .choosing { closeRow() }
            claim(.place(multiview.largePlace))
        case .fullScreen:
            if was == .choosing { closeRow() }
        }
        wake()
    }

    private func openRow() {
        deals += 1
        navigation.choose(channels.chosen)
        isWaitingForCards = channels.cards.isEmpty
        land()
    }

    private func closeRow() {
        browsing?.cancel()
        channels.stop()
        cardFrames = [:]
    }

    private func land() {
        let channel = { [channels] (id: String) in channels.cards.first { $0.id == id }?.channel }
        claim(Navigation.landing(
            in: channels.cards.map(\.id), chosen: channels.chosen,
            canAdd: { [multiview] id in !multiview.isOn(id) && channel(id).map { multiview.limit(adding: $0) == nil } == true },
            canRemove: { [multiview] id in multiview.tiles.count > 1 && multiview.isOn(id) }))
    }

    /// A picture came, went or changed places.
    func tilesChanged() {
        navigation.count = multiview.tiles.count
        let here = Set(multiview.tiles.map(\.id))
        slots = slots.filter { here.contains($0.key) }
        arrivals = arrivals.filter { here.contains($0.key) }
        keepMenuToItsChannel()
        settle()
    }

    /// The hold menu is over a place. Once another channel has that, what the
    /// viewer chose in it would be done to the wrong one, so it closes.
    private func keepMenuToItsChannel() {
        let shown = multiview.shown
        guard let menu = navigation.menu, !shown.indices.contains(menu) || shown[menu].id != menuID else { return }
        _ = navigation.closeMenu()
        claim(.place(shown.firstIndex { $0.id == menuID } ?? min(menu, max(0, shown.count - 1))))
    }

    /// Other cards, or other categories.
    func cardsChanged() {
        navigation.chosen = channels.chosen
        if isWaitingForCards, !channels.cards.isEmpty {
            isWaitingForCards = false
            if case .category = navigation.current { return land() }
        }
        settle()
    }

    /// Once a second.
    func tick() {
        guard multiview.stage == .choosing else { return }
        channels.tick()
    }

    /// Puts the remote on what's left when what had it has gone.
    private func settle() {
        if let stop = navigation.settle(cards: hasChannels ? channels.cards.map(\.id) : [], categories: hasChannels ? channels.categories.map(\.kind) : nil) { claim(stop) }
    }

    private func claim(_ stop: Stop) {
        navigation.moved(to: stop)
        claims += 1
    }

    /// Focus has nowhere to be: it goes back where it was.
    func lostFocus() {
        guard multiview.stage != .fullScreen else { return }
        claims += 1
    }

    /// The focus engine moved.
    func focused(_ stop: Stop) {
        guard stop != navigation.current else { return }
        let old = navigation.current
        navigation.moved(to: stop)
        wake()
        browsing?.cancel()
        if navigation.putsChannelsAway(from: old, to: stop, voiceOver: voiceOver), !isLeaving { return putChannelsAway() }
        switch (old, stop) {
        case (_, .style(let style)):
            // VoiceOver only goes past them.
            if voiceOver { navigation.style = multiview.style } else { multiview.setStyle(style) }
        case (.category(let kind), .card) where kind != channels.chosen:
            // Down before the cards had followed: they do now, and the remote
            // is on the first of them.
            show(kind)
            isWaitingForCards = channels.cards.isEmpty
            if let first = channels.cards.first { claim(.card(first.id)) } else { claim(.category(kind)) }
        case (_, .category(let kind)) where kind != channels.chosen:
            browsing = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                if !Task.isCancelled { self?.show(kind) }
            }
        default: break
        }
    }

    private func show(_ kind: Navigation.Kind) {
        guard kind != channels.chosen else { return }
        channels.choose(kind)
        navigation.choose(channels.chosen)
        cardFrames = [:]
        deals += 1
    }

    // MARK: Waking and resting

    /// A press of any kind. What shows by itself waits again.
    func wake() {
        if !isAwake { isAwake = true }
        resting?.cancel()
        guard let patience = navigation.patience(voiceOver: voiceOver) else { return }
        resting = Task { [weak self] in
            try? await Task.sleep(for: patience)
            if !Task.isCancelled { self?.leftAlone() }
        }
    }

    private func leftAlone() {
        switch navigation.stage {
        case .choosing: putChannelsAway()
        case .watching: rest()
        case .fullScreen: break
        }
    }

    private func rest() {
        resting?.cancel()
        isAwake = false
        // The button goes with the rest.
        if navigation.current == .channels { claim(.place(navigation.lastPlace)) }
    }

    private func putChannelsAway() {
        if multiview.tiles.count == 1 { TVLiveMultiviewReturn.mark() }
        multiview.putChannelsAway()
    }

    /// The pictures are on their way back to the Live page.
    private var isLeaving: Bool { playback.phase == .returning || playback.phase == .idle }

    // MARK: The remote

    func back() {
        guard !isLeaving else { return }
        switch navigation.back {
        case .closeMenu: closeMenu()
        case .stayHere: stayHere()
        case .putChannelsAway: putChannelsAway()
        case .askToLeave:
            claim(navigation.askToLeave())
            wake()
        }
    }

    func stayHere() {
        guard let stop = navigation.stayHere() else { return }
        claim(stop)
        wake()
    }

    /// Either goes to the Live page.
    func leave(_ way: Navigation.Leave) {
        guard !isLeaving, navigation.isAskingToLeave else { return }
        _ = navigation.stayHere()
        switch way {
        case .guide: playback.leaveMultiview()
        case .close: playback.closeMultiview()
        }
    }

    func press(_ style: Navigation.Style) {
        multiview.setStyle(style)
        navigation.style = multiview.style
        wake()
    }

    /// There's nothing to pause here. It only starts them all again.
    func playPause() {
        if multiview.isStoppedFromOutside { multiview.startAgain() }
        wake()
    }

    func press(_ place: Int) {
        let shown = multiview.shown
        guard !isLeaving, navigation.menu == nil, shown.indices.contains(place) else { return }
        let tile = shown[place]
        switch navigation.press(place, isLarge: tile === multiview.large, isAwake: isAwake, isStopped: multiview.isStoppedFromOutside, isClosed: tile.isClosed) {
        case .wake: break
        case .startAgain: multiview.startAgain()
        case .tryAgain: multiview.tryAgain(tile.id)
        case .makeLarge:
            multiview.makeLarge(tile.id)
            // One that has yet to be opened stays as it is.
            if tile === multiview.large { say(multiview.isEven ? LiveMultiviewText.isNowHeard(tile.name) : LiveMultiviewText.isNowLarge(tile.name)) }
        case .fullScreen: openFullScreen(tile)
        case .putChannelsAway: putChannelsAway()
        }
        wake()
    }

    func hold(_ place: Int) {
        guard !isLeaving, navigation.menu == nil, multiview.tiles.indices.contains(place) else { return }
        guard isAwake else { return wake() }
        let actions = actions(on: place)
        guard let first = actions.first else { return wake() }
        menuID = multiview.shown[place].id
        navigation.openMenu(on: place)
        claim(.menu(first))
        wake()
    }

    func closeMenu() {
        guard let stop = navigation.closeMenu() else { return }
        claim(stop)
        wake()
    }

    func actions(on place: Int) -> [Navigation.Action] {
        let shown = multiview.shown
        guard shown.indices.contains(place) else { return [] }
        let tile = shown[place]
        return Navigation.actions(isHeard: multiview.heardID == tile.id, isClosed: tile.isClosed, count: multiview.tiles.count)
    }

    func perform(_ action: Navigation.Action, on place: Int) {
        let shown = multiview.shown
        guard !isLeaving, shown.indices.contains(place) else { return }
        let tile = shown[place]
        // Another channel can have just taken the place the menu was opened on.
        let isAnothers = navigation.menu != nil && tile.id != menuID
        closeMenu()
        guard !isAnothers else { return }
        switch action {
        case .hear: multiview.hear(tile.id)
        case .fullScreen: openFullScreen(tile)
        case .remove: remove(tile)
        }
    }

    func pressChannels() {
        guard !isLeaving else { return }
        multiview.showChannels()
    }

    /// To the cards, whichever category's are in the row by now.
    func press(_ kind: Navigation.Kind) {
        browsing?.cancel()
        show(kind)
        isWaitingForCards = channels.cards.isEmpty
        if let card = navigation.lastCard ?? channels.cards.first?.id { claim(.card(card)) }
        wake()
    }

    /// Adds the channel, or removes it when it's on. The only one on stays.
    func press(_ card: LiveMultiviewChannels.Card) {
        guard !isLeaving else { return }
        wake()
        if let tile = multiview.tile(card.id) {
            if multiview.tiles.count > 1 { remove(tile) }
            return
        }
        arrivals[card.id] = cardFrames[card.id]
        guard multiview.add(card.channel) else {
            arrivals[card.id] = nil
            return lightLine()
        }
        say(LiveMultiviewText.added(card.name, multiview.tiles.count, of: LiveMultiview.deviceLimit ?? LiveMultiview.most))
    }

    /// The new picture has been drawn where its card is, and can go.
    func arrived(_ id: String) { arrivals[id] = nil }

    private func openFullScreen(_ tile: LiveMultiviewTile) {
        TVLiveMultiviewReturn.mark()
        multiview.openFullScreen(tile.id)
    }

    private func remove(_ tile: LiveMultiviewTile) {
        let name = tile.name
        // One by itself fills the screen, once the channels aren't up.
        if multiview.stage == .watching, multiview.tiles.count == 2 { TVLiveMultiviewReturn.mark() }
        multiview.remove(tile.id)
        say(LiveMultiviewText.removed(name))
    }

    private func lightLine() {
        isLineLit = true
        if let limit { say(LiveMultiviewText.line(limit)) }
        dimming?.cancel()
        dimming = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { self?.isLineLit = false }
        }
    }

    /// A picture closed by itself.
    func closed(_ tile: LiveMultiviewTile, _ reason: LiveMultiviewTile.Reason) {
        // Its menu may have nothing left in it, or not what the remote was on.
        if let menu = navigation.menu {
            let left = actions(on: menu)
            if left.isEmpty { closeMenu() } else if case .menu(let action) = navigation.current, !left.contains(action) { claim(.menu(left[0])) }
        }
        say(LiveMultiviewText.closed(tile.name, reason))
    }

    // MARK: What the screen shows

    /// Why nothing more can be added, or not the channels that are dim: an
    /// account that's full says nothing of another's.
    var limit: LiveMultiview.Limit? {
        if multiview.tiles.contains(where: { $0.state == .closed(.refused) }) { return .inUse }
        if let limit = multiview.limit { return limit }
        if case .card(let id) = navigation.current, let card = channels.cards.first(where: { $0.id == id }) { return multiview.limit(adding: card.channel) }
        // The start of the row is what can be seen of it as it opens.
        return channels.cards.prefix(8).lazy.compactMap { [multiview] in multiview.limit(adding: $0.channel) }.first
    }

    /// The place with the ring: where the remote is, or whose menu is open.
    var litPlace: Int? {
        if let menu = navigation.menu { return menu }
        guard navigation.stage == .choosing || isAwake, case .place(let place) = navigation.current else { return nil }
        return place
    }

    /// The picture the words under them are about.
    var namedPlace: Int {
        switch navigation.current {
        case .place(let place): min(place, max(0, multiview.tiles.count - 1))
        default: navigation.menu ?? multiview.largePlace
        }
    }

    /// The speaker is with the ring, and stays for as long as what's heard
    /// isn't the one in the first place, as nothing else would say so.
    func showsSound(_ id: String, at place: Int) -> Bool {
        multiview.heardID == id && multiview.tiles.count > 1 && multiview.stage != .fullScreen && (multiview.stage == .choosing || isAwake || place > 0)
    }

    /// Which of the four a picture is, from when it comes until it goes.
    func slot(of id: String) -> Int {
        if let slot = slots[id] { return slot }
        let taken = Set(slots.values), free = (0...).first { !taken.contains($0) } ?? 0
        slots[id] = free
        return free
    }
}

extension LiveMultiviewTile {
    /// As it's spoken of.
    var name: String { channel.shownName(programme?.eventChannel) }
    var words: LiveMultiviewText.Words { .init(channel, programme) }
}

/// Multiview has just given way to full screen, so its controls open on the
/// button that goes back to it. They can be made before or after that's known.
@MainActor
enum TVLiveMultiviewReturn {
    private static var at: ContinuousClock.Instant?

    static func mark() { at = .now }

    /// Once, and only for a moment after.
    static func take() -> Bool {
        defer { at = nil }
        return at.map { ContinuousClock.now - $0 < .seconds(3) } ?? false
    }
}
#endif
