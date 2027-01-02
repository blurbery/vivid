#if os(tvOS)
import Foundation

/// How the remote moves through multiview, as plain values in and out.
///
/// Every stop is a real button and the focus engine makes every move. What
/// these rules decide is which stops can take focus from where it is
/// (`canTake`), so that there's one place for it to land where more than one
/// could be meant: Right from the large picture finds only the small one used
/// last, and Up from the categories only the large one. The screen moves focus
/// itself only when what had it goes, or the page changes under it.
struct TVLiveMultiviewNavigation: Equatable {
    typealias Kind = LiveMultiviewChannels.Category.Kind

    enum Stop: Hashable {
        /// The place a picture is in: 0 for the large one, or the first of them
        /// where they're even. After a swap the remote is still at the place
        /// that was pressed.
        case place(Int)
        /// The button under the pictures, while they're being watched.
        case channels
        /// One of the two layouts, between the pictures and the categories.
        case style(Style)
        case category(Kind)
        case card(String)
        case menu(Action)
        case leave(Leave)
    }

    typealias Style = LiveMultiviewLayout.Style

    /// What Back asks from the pictures.
    enum Leave: CaseIterable, Identifiable {
        /// To the Live page, where the large one plays on, and the same
        /// channels come back after.
        case guide
        /// To the Live page with nothing on.
        case close
        var id: Self { self }
    }

    /// The hold menu's rows.
    enum Action: Hashable, Identifiable {
        case hear, fullScreen, remove
        var id: Self { self }
    }

    var stage: LiveMultiview.Stage
    /// How many pictures there are.
    var count: Int
    var chosen: Kind
    var style: Style
    private(set) var current = Stop.place(0)
    /// The picture the button or the categories were reached from, and the
    /// small one that had the remote last.
    private(set) var lastPlace = 0
    private(set) var lastSmall = 1
    /// The card Up left from.
    private(set) var lastCard: String?
    /// The place whose hold menu is open.
    private(set) var menu: Int?
    /// Back has asked how to leave, and nothing else has the remote.
    private(set) var isAskingToLeave = false
    /// Where the remote was as it asked.
    private var askedFrom = Stop.place(0)

    init(stage: LiveMultiview.Stage, count: Int, chosen: Kind, style: Style = .large) {
        self.stage = stage
        self.count = count
        self.chosen = chosen
        self.style = style
        // The remote goes to the channels as they open, and the large picture
        // has no ring on the way.
        if stage == .choosing { current = .category(chosen) }
    }

    // MARK: Moving

    /// Whether a stop can take focus now.
    func canTake(_ stop: Stop, firstCard: String? = nil) -> Bool {
        if stop == current { return stage != .fullScreen }
        if case .leave = stop { return isAskingToLeave }
        if case .menu = stop { return menu != nil }
        guard menu == nil, !isAskingToLeave, stage != .fullScreen else { return false }
        // What's under the pictures, and the only way down to it.
        let under: Stop = stage != .choosing ? .channels : hasStyles ? .style(style) : .category(chosen)
        switch current {
        case .place(let place) where isEven:
            // They're a grid, and the focus engine finds its way in it. What's
            // under them is under the lowest.
            if case .place = stop { return true }
            return stop == under && place >= (count > 2 ? 2 : 0)
        case .place(0): return stop == .place(small) || stop == under
        case .place:
            if case .place = stop { return true }
            return stop == under
        case .channels: return stop == .place(min(lastPlace, count - 1))
        case .style:
            if case .style = stop { return true }
            return stop == .place(0) || stop == .category(chosen)
        case .category:
            if case .category = stop { return true }
            return stop == (hasStyles ? .style(style) : .place(0)) || stop == (lastCard ?? firstCard).map(Stop.card)
        case .card:
            if case .card = stop { return true }
            return stop == .category(chosen)
        case .menu, .leave: return false
        }
    }

    /// There's nothing to lay out with one.
    var hasStyles: Bool { stage == .choosing && count > 1 }
    var isEven: Bool { style == .even && count > 1 }

    private var small: Int { min(max(1, lastSmall), max(1, count - 1)) }

    /// Focus has moved, or is about to be put somewhere.
    mutating func moved(to stop: Stop) {
        current = stop
        switch stop {
        case .place(let place):
            lastPlace = place
            if place > 0 { lastSmall = place }
        case .card(let id): lastCard = id
        case .style(let chosen): style = chosen
        case .channels, .category, .menu, .leave: break
        }
    }

    /// Up from the layouts to the pictures, or from the categories with one on,
    /// puts the channels away (blurbery's decisions, 1 and 2 January 2027).
    /// VoiceOver goes through everything on the screen, so there it only moves.
    func putsChannelsAway(from old: Stop, to new: Stop, voiceOver: Bool) -> Bool {
        guard stage == .choosing, menu == nil, !isAskingToLeave, !voiceOver, case .place = new else { return false }
        switch old {
        case .style, .category: return true
        default: return false
        }
    }

    /// Another category's cards are in the row, which starts from its first.
    mutating func choose(_ kind: Kind) {
        chosen = kind
        lastCard = nil
    }

    mutating func openMenu(on place: Int) { menu = place }

    /// Where the remote goes as the menu closes: where it was.
    mutating func closeMenu() -> Stop? {
        defer { menu = nil }
        return menu.map(Stop.place)
    }

    /// Where the remote goes: what Back did before there was anything to ask.
    mutating func askToLeave() -> Stop {
        if !isAskingToLeave { askedFrom = current }
        isAskingToLeave = true
        return .leave(.guide)
    }

    /// Where the remote goes as that closes: where it was, if that's still
    /// there.
    mutating func stayHere() -> Stop? {
        defer { isAskingToLeave = false }
        guard isAskingToLeave else { return nil }
        return askedFrom == .channels && stage == .watching ? .channels : .place(min(lastPlace, max(0, count - 1)))
    }

    /// The pictures or the page changed. Where the remote belongs now, or nil
    /// when that's where it is. A picture that went leaves it on the one that
    /// took its place, or the one above.
    /// `categories` are the ones there are, where that could have changed.
    mutating func settle(cards: [String], categories: [Kind]? = nil) -> Stop? {
        lastPlace = min(lastPlace, max(0, count - 1))
        lastSmall = small
        if let menu, menu >= count { self.menu = nil }
        let wanted: Stop
        switch current {
        case .place(let place): wanted = .place(min(place, max(0, count - 1)))
        case .channels: wanted = stage == .watching ? .channels : .place(0)
        case .style: wanted = stage != .choosing ? .place(0) : hasStyles ? current : .category(chosen)
        case .category(let kind):
            // One the ring has only just reached isn't shown yet.
            wanted = stage != .choosing ? .place(0) : categories?.contains(kind) == false ? .category(chosen) : current
        case .card(let id):
            wanted = stage != .choosing ? .place(0) : cards.contains(id) ? current : cards.first.map(Stop.card) ?? .category(chosen)
        case .menu: wanted = menu == nil ? .place(lastPlace) : current
        case .leave: wanted = isAskingToLeave ? current : .place(lastPlace)
        }
        if lastCard.map(cards.contains) == false { lastCard = nil }
        return wanted == current ? nil : wanted
    }

    // MARK: Landing

    /// Where the remote starts as the channels come up: the first that can be
    /// added, or at a limit the first that can be removed. The category while
    /// there are none.
    static func landing(in cards: [String], chosen: Kind, canAdd: (String) -> Bool, canRemove: (String) -> Bool) -> Stop {
        (cards.first(where: canAdd) ?? cards.first(where: canRemove) ?? cards.first).map(Stop.card) ?? .category(chosen)
    }

    // MARK: Pressing

    enum Press: Equatable {
        /// Only shows the ring.
        case wake
        /// Every picture again, after something outside Vivid stopped them.
        case startAgain
        case tryAgain
        /// Where they're even it's only heard.
        case makeLarge
        case fullScreen
        case putChannelsAway
    }

    /// Select on a picture. `isLarge` is the one the page goes by: the one in
    /// the first place, or the one that's heard where they're even.
    func press(_ place: Int, isLarge: Bool? = nil, isAwake: Bool, isStopped: Bool, isClosed: Bool) -> Press {
        if isStopped { return .startAgain }
        if stage == .watching, !isAwake { return .wake }
        if isClosed { return .tryAgain }
        if !(isLarge ?? (place == 0)) { return .makeLarge }
        return stage == .choosing ? .putChannelsAway : .fullScreen
    }

    enum Back: Equatable { case closeMenu, stayHere, putChannelsAway, askToLeave }

    /// Back goes one step: the menu, the channels, and then how to leave, which
    /// another Back takes away (blurbery's decision, 2 January 2027).
    var back: Back {
        if isAskingToLeave { return .stayHere }
        if menu != nil { return .closeMenu }
        return stage == .choosing ? .putChannelsAway : .askToLeave
    }

    /// What holding Select on a picture offers. One that's closed has nothing
    /// to hear or fill the screen with, and the only one on can't be removed.
    static func actions(isHeard: Bool, isClosed: Bool, count: Int) -> [Action] {
        (isClosed ? [] : (isHeard ? [] : [.hear]) + [.fullScreen]) + (count > 1 ? [.remove] : [])
    }

    /// How long the remote is left alone before the ring goes, or the
    /// channels do. Nil for never.
    func patience(voiceOver: Bool) -> Duration? {
        guard !voiceOver, menu == nil, !isAskingToLeave else { return nil }
        return switch stage {
        case .watching: .seconds(5)
        case .choosing: .seconds(15)
        case .fullScreen: nil
        }
    }
}
#endif
