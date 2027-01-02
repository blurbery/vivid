#if os(tvOS)
import Observation
import SwiftUI

/// What the guide in the player does with the remote: where focus may go,
/// which category's cards are in the row, and what a press means.
///
/// What it lists and plays is `LivePlayerGuideList`'s, as on every device.
@MainActor
@Observable
final class TVLivePlayerGuideModel {
    typealias Kind = LiveMultiviewChannels.Category.Kind

    enum Stop: Hashable {
        /// Up from the categories finds it, and the guide closes.
        case picture
        case category(Kind)
        case card(String)
    }

    private(set) var current: Stop
    /// The card Up left from.
    private(set) var lastCard: String?
    /// Goes up each time focus has to be put where `current` is.
    private(set) var claims = 0
    /// Goes up as another category's cards take the row, and they rise.
    private(set) var deals = 0
    let list: LivePlayerGuideList
    var channels: LiveMultiviewChannels { list.channels }

    /// Every stop can take focus with it on, so the screen follows it.
    var voiceOver = false { didSet { if voiceOver != oldValue { wake() } } }
    @ObservationIgnored var say: (String) -> Void = { UIAccessibility.post(notification: .announcement, argument: $0) }
    @ObservationIgnored private let playback: LiveBroadcastPlayback
    /// The row has nothing in it yet, so the remote goes to a card once there
    /// is one.
    @ObservationIgnored private var isWaitingForCards = false
    @ObservationIgnored private var browsing: Task<Void, Never>?
    @ObservationIgnored private var resting: Task<Void, Never>?
    static let patience: Duration = .seconds(15)

    init(playback: LiveBroadcastPlayback, store: LivePlaylistStore = .shared) {
        self.playback = playback
        list = LivePlayerGuideList(playback: playback, store: store)
        // Until it has appeared, which is when the lists are first read.
        current = .category(.liveNow)
    }

    // MARK: Coming and going

    func appeared() {
        list.open()
        deals += 1
        land()
        wake()
    }

    func disappeared() {
        browsing?.cancel()
        resting?.cancel()
        list.close()
    }

    /// Other cards, or other categories. What had the remote may have gone.
    func cardsChanged() {
        if isWaitingForCards, !list.cards.isEmpty {
            if case .category = current { return land() }
            isWaitingForCards = false
        }
        if let lastCard, !list.cards.contains(where: { $0.id == lastCard }) { self.lastCard = nil }
        switch current {
        case .card(let id) where !list.cards.contains { $0.id == id }: land()
        case .category(let kind) where !channels.categories.contains { $0.kind == kind }: claim(.category(channels.chosen))
        default: break
        }
    }

    // MARK: Focus

    /// The channel that's on, or the first. The category while there are none.
    private func land() {
        isWaitingForCards = list.cards.isEmpty
        let card = list.cards.first { $0.id == playback.channelID } ?? list.cards.first
        claim(card.map { .card($0.id) } ?? .category(channels.chosen))
    }

    private func claim(_ stop: Stop) {
        // Another category's cards, on their way, would take it again.
        browsing?.cancel()
        moved(to: stop)
        claims += 1
    }

    private func moved(to stop: Stop) {
        current = stop
        if case .card(let id) = stop { lastCard = id }
    }

    /// Whether a stop can take focus now. There's one place to land from the
    /// cards and from the categories, where the focus engine could find several.
    func canTake(_ stop: Stop) -> Bool {
        if voiceOver || stop == current { return true }
        switch current {
        case .picture: return stop == .category(channels.chosen)
        case .category:
            if case .card(let id) = stop { return id == lastCard ?? list.cards.first?.id }
            return true
        case .card:
            if case .card = stop { return true }
            return stop == .category(channels.chosen)
        }
    }

    /// Focus has nowhere to be: it goes back where it was.
    func lostFocus() {
        if playback.showsGuide { claims += 1 }
    }

    /// The focus engine moved.
    func focused(_ stop: Stop) {
        guard stop != current else { return }
        let old = current
        moved(to: stop)
        wake()
        browsing?.cancel()
        // The viewer has gone on, so cards that come now don't take the remote.
        isWaitingForCards = false
        switch (old, stop) {
        // VoiceOver goes through everything on the screen, so there it only
        // moves, and a press closes.
        case (_, .picture): if !voiceOver { playback.closeGuide() }
        case (.category(let kind), .card) where kind != channels.chosen:
            // Down before the cards had followed: they do now.
            show(kind)
            land()
        case (_, .category(let kind)) where kind != channels.chosen:
            browsing = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                if !Task.isCancelled { self?.show(kind) }
            }
        default: break
        }
    }

    private func show(_ kind: Kind) {
        guard kind != channels.chosen else { return }
        list.choose(kind)
        lastCard = nil
        deals += 1
    }

    // MARK: The remote

    /// With nothing pressed for a while it goes by itself, as multiview's
    /// channels do.
    func wake() {
        resting?.cancel()
        guard !voiceOver else { return }
        resting = Task { [weak self] in
            try? await Task.sleep(for: Self.patience)
            if !Task.isCancelled { self?.playback.closeGuide() }
        }
    }

    /// To the cards, whichever category's are in the row by now.
    func press(_ kind: Kind) {
        browsing?.cancel()
        show(kind)
        if let lastCard { claim(.card(lastCard)) } else { land() }
        wake()
    }

    /// Plays the channel in the picture above, or fills the screen with the one
    /// that's on.
    func press(_ card: LiveMultiviewChannels.Card) {
        wake()
        if list.press(card) { say([card.name, card.title].compactMap { $0 }.joined(separator: ", ")) }
    }

    func playPause() {
        playback.togglePause()
        wake()
    }
}

/// Whether a thumb moving on the clickpad means Down. One resting there moves a
/// little in any direction, and a whole swipe is about 1,000 points.
struct TVLivePlayerGuideSwipe {
    static let far: CGFloat = 300
    private var moved = CGPoint.zero
    private var isSpent = false

    /// True once for each swipe, as it becomes clear.
    mutating func move(by step: CGPoint) -> Bool {
        moved.x += step.x
        moved.y += step.y
        guard !isSpent, moved.y >= Self.far, moved.y >= abs(moved.x) * 2 else { return false }
        isSpent = true
        return true
    }
}
#endif
