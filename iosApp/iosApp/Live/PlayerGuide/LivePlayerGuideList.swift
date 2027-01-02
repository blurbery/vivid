import Foundation
import Observation

/// What the guide in the live player lists, on every device: the categories and
/// cards multiview's own channels have (`LiveMultiviewChannels`), with when
/// what's on ends and what's next.
///
/// Nothing else of multiview is here. The list is only read, and a press asks
/// `LiveBroadcastPlayback` for the channel, as one on the Live page does.
@MainActor
@Observable
final class LivePlayerGuideList {
    typealias Kind = LiveMultiviewChannels.Category.Kind

    /// When what's on a channel began and ends, and what's after it. An event
    /// has none: nothing says when one ends.
    struct Times: Equatable {
        var start: Date
        var end: Date
        var next: String?

        /// How much of it has gone, from 0 to 1.
        func part(at now: Date) -> Double {
            let length = end.timeIntervalSince(start)
            return length > 0 ? min(1, max(0, now.timeIntervalSince(start) / length)) : 0
        }

        /// "28m left".
        func left(at now: Date) -> String {
            LiveGuideText.left(minutes: max(0, Int((end.timeIntervalSince(now) / 60).rounded(.up))))
        }
    }

    /// For the cards on screen.
    private(set) var times: [String: Times] = [:]
    /// Moves on with the minute, as what's drawn of the time does.
    private(set) var now: Date
    /// Made as it's first read: SwiftUI can make one of these it doesn't keep.
    @ObservationIgnored private(set) lazy var channels = LiveMultiviewChannels(store: store, at: clock())
    /// The row's. The channel that's on is always among them, and comes first
    /// where its category has more than the row takes.
    var cards: [LiveMultiviewChannels.Card] {
        guard let onTop, onTop.kind == channels.chosen, !channels.cards.isEmpty, !channels.cards.contains(where: { $0.id == onTop.card.id }) else { return channels.cards }
        return [onTop.card] + channels.cards
    }

    /// The channel that's on, in a category that has or may have too many for
    /// the row.
    private var onTop: (kind: Kind, card: LiveMultiviewChannels.Card)?
    @ObservationIgnored private let playback: LiveBroadcastPlayback
    @ObservationIgnored private let store: LivePlaylistStore
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var shown: [String] = []
    /// The category has been found, or the viewer has gone to one.
    @ObservationIgnored private var isPlaced = false
    @ObservationIgnored private var ticks = 0

    /// Where the channel that's on was chosen in the guide, so it opens there
    /// again.
    private static var last: (kind: Kind, channelID: String)?

    init(playback: LiveBroadcastPlayback, store: LivePlaylistStore = .shared, clock: @escaping () -> Date = { .now }) {
        self.playback = playback
        self.store = store
        self.clock = clock
        now = clock()
    }

    /// Goes to the category the channel that's on is in: where it was last
    /// chosen here, then the one the Live page is on, then its own, then its
    /// playlist. One the row has room for comes before any that it hasn't.
    func open() {
        guard let channel = playback.channel else { return }
        var wanted = [channels.chosen]
        if let last = Self.last, last.channelID == channel.id { wanted.insert(last.kind, at: 0) }
        if let group = channel.groupID { wanted.append(.section(.group(playlistID: channel.playlistID, groupID: group))) }
        wanted.append(.section(.playlist(id: channel.playlistID)))
        let kinds = Set(channels.categories.map(\.kind))
        let home = wanted.filter { kind in
            guard kinds.contains(kind) else { return false }
            return switch kind {
            case .liveNow: store.guide.named(channel)?.stage(at: clock()) == .live
            case .section(let section): store.broadcasts(in: section).contains { $0.id == channel.id }
            }
        }
        // Its list may still be on its way.
        guard let first = home.first else { return }
        let found = home.first(where: hasRoom) ?? first
        show(found)
        isPlaced = true
        // How many are live is only known once they've been sorted.
        if found == .liveNow || !hasRoom(found) { onTop = (found, card(channel)) }
    }

    /// The viewer went to another.
    func choose(_ kind: Kind) {
        isPlaced = true
        show(kind)
    }

    private func show(_ kind: Kind) {
        if kind != channels.chosen { channels.choose(kind, at: clock()) }
    }

    private func hasRoom(_ kind: Kind) -> Bool {
        guard case .section(let section) = kind else { return true }
        return store.broadcasts(in: section).count <= LiveMultiviewChannels.most
    }

    private func card(_ channel: LiveBroadcast) -> LiveMultiviewChannels.Card {
        let date = clock()
        guard let event = store.guide.event(channel.id) else {
            let programme = store.guide.programme(channel.id, at: date)
            return .init(channel: channel, name: channel.shownName(), title: programme.flatMap { $0.isFiller ? nil : $0.title.title }, isLive: false, note: nil, isDim: false)
        }
        // As the row's own cards have it.
        let stage = event.stage(at: date)
        let note: String? = switch stage {
        case .upcoming: event.start.map { LiveMultiviewText.start($0, at: date) }
        case .over: LiveEventText.ended
        case .live, .unplaced, .none: nil
        }
        return .init(channel: channel, name: channel.shownName(event.channel), title: event.title ?? LiveEventText.none, isLive: stage == .live, note: note,
                     isDim: stage == .over || stage == .none)
    }

    /// The cards on screen, which are the ones that ask what's on.
    func show(_ ids: [String]) {
        shown = ids
        channels.show(ids, at: clock())
        refresh()
    }

    /// Once a second.
    func tick() {
        // For a moment only: after that it would be moved under the viewer.
        if !isPlaced, ticks < 5 { open() }
        channels.tick(at: clock())
        // The Live page is still there behind the player, and a refresh has it
        // ask for its own rows in place of these.
        ticks += 1
        if ticks.isMultiple(of: 5), !shown.isEmpty { store.guide.show(shown) }
        refresh()
    }

    func close() { channels.stop() }

    private func refresh() {
        let date = clock()
        if Int(date.timeIntervalSince1970 / 60) != Int(now.timeIntervalSince1970 / 60) { now = date }
        if let onTop {
            let card = card(store.broadcast(onTop.card.id) ?? onTop.card.channel)
            if card != onTop.card { self.onTop = (onTop.kind, card) }
        }
        var new: [String: Times] = [:]
        for id in shown {
            guard let programme = store.guide.programme(id, at: date), !programme.isFiller, programme.eventChannel == nil else { continue }
            let next = store.guide.programme(id, at: programme.end)
            new[id] = Times(start: programme.start, end: programme.end, next: next.flatMap { $0.isFiller || $0.eventChannel != nil ? nil : $0.title.title })
        }
        if new != times { times = new }
    }

    /// Plays the channel in the picture. The one that's on fills the screen, or
    /// is tried again if it wouldn't play. True when another channel plays.
    @discardableResult
    func press(_ card: LiveMultiviewChannels.Card) -> Bool {
        guard playback.showsGuide, playback.phase == .fullScreen else { return false }
        if card.id == playback.channelID {
            if let player = playback.player, player.failure != nil { player.retry() } else { playback.closeGuide() }
            return false
        }
        // Its playlist may just have gone to another account, where the same
        // number is another channel.
        guard let channel = store.broadcast(card.id), channel.name == card.channel.name else {
            tick()
            return false
        }
        Self.last = (channels.chosen, card.id)
        playback.press(channel)
        return true
    }

    // MARK: Words

    static func nothing(in kind: Kind) -> String {
        switch kind {
        case .liveNow: String(localized: "Nothing Live Now", comment: "Multiview: in place of the channels, when no match or other event is on")
        case .section(.favourites): String(localized: "No favourites yet", comment: "Live: the Favourites section with no channels in it")
        case .section: LiveGuideText.message(for: .empty) ?? ""
        }
    }

    /// The channel, what's on, how long is left and what's next, as VoiceOver
    /// says it.
    func spoken(_ card: LiveMultiviewChannels.Card) -> String {
        let times = times[card.id]
        let words = card.title.map { LiveMultiviewText.Words(name: card.name, title: $0, isLive: card.isLive).spoken } ?? card.name
        let after = times.flatMap { times in times.next.map { "\(LiveGuideText.time(times.end)), \($0)" } }
        // Why it isn't playing, and what a press does.
        let failure = card.id == playback.channelID ? playback.player?.failure.map { [$0, String(localized: "Try Again")] } : nil
        return ([words, card.note ?? times?.left(at: now), after].compactMap { $0 } + (failure ?? [])).joined(separator: ". ")
    }
}
