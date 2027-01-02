import Foundation
import Observation

/// The channels that can be added, by category, for every device's screen.
///
/// A page makes one as multiview opens, says which cards are on screen with
/// `show`, calls `tick` about once a second while they are, and `stop` when
/// they've gone. Only the cards on screen ask what's on: an event is read from
/// its channel's name, and any other channel has its name until it's seen.
@MainActor
@Observable
final class LiveMultiviewChannels {
    struct Category: Identifiable, Equatable, Sendable {
        enum Kind: Hashable, Sendable {
            /// Everything that's live in any playlist.
            case liveNow
            /// Never the viewer's own channels (`.library`).
            case section(LiveSection)
        }
        var kind: Kind
        var title: String
        var id: Kind { kind }
    }

    struct Card: Identifiable, Equatable, Sendable {
        var channel: LiveBroadcast
        /// The channel's short name.
        var name: String
        /// The event or programme, nil when nothing is known.
        var title: String?
        /// An event that's on now.
        var isLive: Bool
        /// A start time for one to come, or that it has ended.
        var note: String?
        /// Over, or with nothing on.
        var isDim: Bool
        var id: String { channel.id }
    }

    /// The most cards one category has. What's live is always among them, and
    /// a playlist longer than this has categories to look in.
    static let most = 1_000
    /// How many at the start of a row are given their words before any are
    /// said to be on screen.
    private static let atOnce = 8
    /// How long the main actor is kept at a time by a long playlist's names.
    private static let slice = Duration.milliseconds(6)

    /// Live Now first, then Favourites, pinned categories and the rest in the
    /// sidebar's order, without hidden ones.
    private(set) var categories: [Category] = []
    private(set) var chosen: Category.Kind
    /// Live ones first, then programmes, events to come, and the rest. The
    /// order is set as a category is chosen and doesn't move after that.
    private(set) var cards: [Card] = []
    /// A long playlist's names are still being read, so there are no cards
    /// yet.
    private(set) var isReading = false

    @ObservationIgnored private let store: LivePlaylistStore
    @ObservationIgnored private let sidebar: LiveSidebarModel
    /// What a channel's name said, until it has another.
    @ObservationIgnored private var events: [String: (name: String, event: LiveEvent?)] = [:]
    @ObservationIgnored private var shown: Set<String> = []
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// The lists the cards were made from, by playlist.
    @ObservationIgnored private var versions: [String] = []
    /// What could be live, while Live Now is shown, and the minute it was last
    /// looked through.
    @ObservationIgnored private var timed: [LiveBroadcast] = []
    @ObservationIgnored private var minute = 0

    /// Opens on the category the viewer is in, or on Live Now when that isn't
    /// one that can be here.
    init(store: LivePlaylistStore = .shared, at now: Date = .now) {
        self.store = store
        sidebar = LiveSidebarModel(store: store)
        chosen = .section(store.section)
        // Live Now is every playlist's.
        store.sidebarOpened()
        readCategories()
        choose(chosen, at: now)
    }

    /// Shows a category, in the order its channels are in now. Choosing the
    /// one that's shown puts it in order again, as when the row opens.
    func choose(_ kind: Category.Kind, at now: Date = .now) {
        chosen = categories.contains { $0.kind == kind } ? kind : .liveNow
        // The cards before stop asking what's on.
        if !shown.isEmpty { store.guide.show([]) }
        shown = []
        versions = currentVersions
        reading?.cancel()
        reading = nil
        isReading = false
        let listed = listed(chosen)
        var unread = listed.filter { events[$0.id]?.name != $0.name }[...]
        read(&unread)
        guard !unread.isEmpty else { return deal(listed, at: now) }
        cards = []
        isReading = true
        reading = Task { [weak self] in
            while !unread.isEmpty {
                await Task.yield()
                guard !Task.isCancelled, let self else { return }
                self.read(&unread)
            }
            guard !Task.isCancelled, let self else { return }
            self.isReading = false
            self.deal(listed, at: now)
        }
    }

    /// Words, times and LIVE follow the clock, in the same order. Channels a
    /// refresh has added go last, and ones it has taken away go.
    func tick(at now: Date = .now) {
        readCategories()
        guard categories.contains(where: { $0.kind == chosen }) else { return choose(.liveNow, at: now) }
        guard !isReading else { return }
        if versions != currentVersions { return follow(at: now) }
        let new = cards.map { card in
            if shown.contains(card.id) { return self.card(card.channel, at: now, asks: true) }
            // One that hasn't an event says the same at any time.
            return events[card.id]?.event == nil ? card : self.card(card.channel, at: now, asks: false)
        }
        if new != cards { cards = new }
        addWhatHasBegun(at: now)
    }

    /// An event that has begun since Live Now was shown goes last. They begin
    /// as a minute does.
    private func addWhatHasBegun(at now: Date) {
        guard chosen == .liveNow, Self.minute(now) != minute else { return }
        minute = Self.minute(now)
        let here = Set(cards.map(\.id)), begun = timed.filter { !here.contains($0.id) && rank($0, at: now) == 0 }
        if !begun.isEmpty { cards += begun.prefix(max(0, Self.most - cards.count)).map { card($0, at: now, asks: false) } }
    }

    private static func minute(_ date: Date) -> Int { Int(date.timeIntervalSince1970 / 60) }

    /// The cards on screen, which are the ones that ask what's on.
    func show(_ ids: [String], at now: Date = .now) {
        guard Set(ids) != shown else { return }
        let arrived = Set(ids).subtracting(shown)
        shown = Set(ids)
        store.guide.show(ids)
        let new = cards.map { arrived.contains($0.id) ? card($0.channel, at: now, asks: true) : $0 }
        if new != cards { cards = new }
    }

    /// The cards have gone. What the names said is kept for when they're back.
    func stop() {
        reading?.cancel()
        reading = nil
        isReading = false
        shown = []
        store.guide.stop()
    }

    // MARK: What's listed

    private func readCategories() {
        let sections = sidebar.everyRow.compactMap { row -> Category? in
            // A category with nothing that plays is only a heading.
            guard let section = row.section, section != .library, !row.isEmpty else { return nil }
            return Category(kind: .section(section), title: row.title)
        }
        let new = [Category(kind: .liveNow, title: LiveMultiviewText.liveNow)] + sections
        if new != categories { categories = new }
    }

    private func listed(_ kind: Category.Kind) -> [LiveBroadcast] {
        let channels: [LiveBroadcast]
        switch kind {
        case .liveNow: channels = store.playlists.flatMap { store.broadcasts(in: .playlist(id: $0.id)) }.filter { Self.maySayATime($0.name) }
        case .section(let section): channels = store.broadcasts(in: section)
        }
        return channels.filter { !$0.isHeading }
    }

    /// Goes up with every list there is, and with a favourite that's marked or
    /// taken off.
    private var currentVersions: [String] {
        let lists = store.playlists.map { "\($0.id) \(store.listVersion(of: $0.id))" }
        guard case .section(let section) = chosen, section.isPicked else { return lists }
        return lists + store.channels(in: section).map(\.id)
    }

    private func follow(at now: Date) {
        let listed = listed(chosen)
        var unread = listed.filter { events[$0.id]?.name != $0.name }[...]
        read(&unread)
        // A long list takes a few of these, with the cards as they were.
        guard unread.isEmpty else { return }
        versions = currentVersions
        keep(listed, at: now)
        let known = Dictionary(listed.map { ($0.id, $0) }) { first, _ in first }, here = Set(cards.map(\.id))
        let kept = cards.compactMap { known[$0.id] }
        let added = listed.filter { !here.contains($0.id) && (chosen != .liveNow || rank($0, at: now) == 0) }
        // What's live always has room.
        let live = min(Self.most, added.count { rank($0, at: now) == 0 })
        cards = (kept.prefix(Self.most - live) + inOrder(added, at: now)).prefix(Self.most).map { card($0, at: now, asks: shown.contains($0.id)) }
    }

    /// Lays the row out, in its order.
    private func deal(_ listed: [LiveBroadcast], at now: Date) {
        keep(listed, at: now)
        let wanted = chosen == .liveNow ? listed.filter { rank($0, at: now) == 0 } : listed
        cards = inOrder(wanted, at: now).prefix(Self.most).enumerated().map { card($1, at: now, asks: $0 < Self.atOnce) }
    }

    private func keep(_ listed: [LiveBroadcast], at now: Date) {
        timed = chosen == .liveNow ? listed : []
        minute = Self.minute(now)
    }

    private func inOrder(_ channels: [LiveBroadcast], at now: Date) -> [LiveBroadcast] {
        let ranked = channels.map { ($0, rank($0, at: now)) }
        return (0...4).flatMap { rank in ranked.lazy.filter { $0.1 == rank }.map(\.0) }
    }

    /// Live, then a channel with programmes or an event with no certain time,
    /// then to come, then over, then nothing on.
    private func rank(_ channel: LiveBroadcast, at now: Date) -> Int {
        guard let event = events[channel.id]?.event else { return 1 }
        return switch event.stage(at: now) {
        case .live: 0
        case .unplaced: 1
        case .upcoming: 2
        case .over: 3
        case .none: 4
        }
    }

    // MARK: Names

    /// Reads names until there are none left or it has been long enough.
    private func read(_ unread: inout ArraySlice<LiveBroadcast>) {
        let clock = ContinuousClock(), end = clock.now + Self.slice
        while let channel = unread.popFirst() {
            events[channel.id] = (channel.name, Self.mayBeEvent(channel.name) ? store.guide.named(channel) : nil)
            if clock.now >= end { return }
        }
    }

    /// Whether a name could have an event in it: a number with a colon, a bar
    /// or a dash close behind. Most are turned away here, in next to no time.
    nonisolated static func mayBeEvent(_ name: String) -> Bool {
        var since = Int.max
        for byte in name.utf8 {
            switch byte {
            case 0x30...0x39: since = 0
            case 0x3A, 0x7C, 0x2D: if since < 5 { return true }
            case 0x20, 0x09: break
            default: if since < 5 { since += 1 }
            }
        }
        return false
    }

    /// The same for an event that could be live, whose name has a time.
    nonisolated static func maySayATime(_ name: String) -> Bool {
        guard mayBeEvent(name) else { return false }
        let bytes = Array(name.utf8)
        func isDigit(_ place: Int) -> Bool { bytes.indices.contains(place) && (0x30...0x39).contains(bytes[place]) }
        return bytes.indices.contains { place in
            switch bytes[place] {
            // "7:30".
            case 0x3A: isDigit(place - 1) && isDigit(place + 1)
            // "8pm" and "8 PM", however that's spaced.
            case 0x61, 0x41, 0x70, 0x50:
                place > 0 && bytes.indices.contains(place + 1) && bytes[place + 1] | 0x20 == 0x6D && (isDigit(place - 1) || bytes[place - 1] <= 0x20 || bytes[place - 1] >= 0x80)
            default: false
            }
        }
    }

    // MARK: A card

    /// `asks` for a card on screen, which says what its guide has.
    private func card(_ channel: LiveBroadcast, at now: Date, asks: Bool) -> Card {
        let channel = asks ? store.broadcast(channel.id) ?? channel : channel
        // A guide is believed over a name with no time in it.
        let named = events[channel.id].flatMap { $0.name == channel.name ? $0.event : nil }
        let viewers = store.viewerName(ofChannel: channel.id)
        let event = asks ? store.guide.event(channel.id) ?? (store.guide.knowledge(channel.id) == .unread ? named : nil) : named
        guard let event else {
            let programme = asks ? store.guide.programme(channel.id, at: now) : nil
            return Card(channel: channel, name: viewers ?? channel.name, title: programme.flatMap { $0.isFiller ? nil : $0.title.title }, isLive: false, note: nil, isDim: false)
        }
        let stage = event.stage(at: now)
        let note: String? = switch stage {
        case .upcoming: event.start.map { LiveMultiviewText.start($0, at: now) }
        case .over: LiveEventText.ended
        case .live, .unplaced, .none: nil
        }
        return Card(channel: channel, name: viewers ?? event.channel, title: event.title ?? LiveEventText.none, isLive: stage == .live, note: note,
                    isDim: stage == .over || stage == .none)
    }
}
