#if os(iOS)
import SwiftUI

/// What the touch screen decides from plain values: what a tap does, what a
/// held picture offers, what shows, and what VoiceOver says.
enum LiveMultiviewTouchRules {
    /// Live's own curve and time, which the pictures move with as well. Nil
    /// with Reduce Motion, when everything changes place at once.
    static func motion(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .timingCurve(0.22, 0.8, 0.24, 1, duration: 0.46)
    }

    // MARK: A picture

    enum Tap: Equatable, Sendable {
        /// Something outside Vivid stopped them all.
        case startAgain
        case tryAgain
        case makeLarge
        case showControls
    }

    static func tap(onLarge isLarge: Bool, _ state: LiveMultiviewTile.State, isStopped: Bool) -> Tap {
        if isStopped { return .startAgain }
        if case .closed = state { return .tryAgain }
        return isLarge ? .showControls : .makeLarge
    }

    enum Offer: Equatable, Sendable { case hear, fullScreen, remove }

    /// What holding a picture offers. The only one on has nothing to give way
    /// to, so it can't be removed.
    static func offers(_ state: LiveMultiviewTile.State, isHeard: Bool, count: Int) -> [Offer] {
        let remove: [Offer] = count > 1 ? [.remove] : []
        if case .closed = state { return remove }
        return (isHeard ? [] : [.hear]) + [.fullScreen] + remove
    }

    /// The speaker is on the picture that's heard, and goes with the controls.
    /// It stays while that's a small one, as nothing else would say so, and
    /// while channels are being chosen.
    static func showsSpeaker(isHeard: Bool, isLarge: Bool, count: Int, isAwake: Bool, isChoosing: Bool) -> Bool {
        isHeard && count > 1 && (isAwake || isChoosing || !isLarge)
    }

    /// The controls don't go by themselves while they're the way out of a
    /// picture that isn't there, or for someone who can't look for them.
    static func controlsStay(_ large: LiveMultiviewTile.State?, isStopped: Bool, isAssisted: Bool) -> Bool {
        if case .closed = large { return true }
        return isStopped || isAssisted
    }

    // MARK: The channels

    enum Press: Equatable, Sendable {
        case add, remove
        /// Nothing more can be added, and the line that says why lights up.
        case sayWhy(LiveMultiview.Limit)
        case nothing
    }

    static func press(isOn: Bool, count: Int, limit: LiveMultiview.Limit?) -> Press {
        if isOn { return count > 1 ? .remove : .nothing }
        return limit.map(Press.sayWhy) ?? .add
    }

    enum StageChange: Equatable, Sendable { case show, putAway, nothing }

    /// A list of channels is always up, so pictures over one are always being
    /// chosen: taking the last small one off leaves the large one with its
    /// list, and not at full screen. Turned on its side, the row isn't up
    /// unless the viewer brought it.
    static func stageChange(hasList: Bool, stage: LiveMultiview.Stage, count: Int, listIsWhyChoosing: Bool) -> StageChange {
        if hasList { return stage == .watching ? .show : .nothing }
        return listIsWhyChoosing && stage == .choosing && count > 1 ? .putAway : .nothing
    }

    /// The line beside the categories: why nothing more can be added. A
    /// service that refused one says more than a number does.
    static func limit(_ all: LiveMultiview.Limit?, channel: LiveMultiview.Limit?, wasRefused: Bool) -> LiveMultiview.Limit? {
        wasRefused ? .inUse : all ?? channel
    }

    /// Said once, before the second channel on a mobile connection.
    static func saysMobileData(count: Int, isOnMobileData: Bool, wasSaid: Bool) -> Bool {
        count < 2 && isOnMobileData && !wasSaid
    }

    static var mobileData: String {
        String(localized: "Each channel uses its own mobile data.", comment: "Multiview: said once beside the channels that can be added, on a mobile connection")
    }

    /// In place of the channels where a category has none.
    static func nothing(in kind: LiveMultiviewChannels.Category.Kind) -> String {
        switch kind {
        case .liveNow: String(localized: "Nothing Live Now", comment: "Multiview: in place of the channels, when no match or other event is on")
        case .section(.favourites): String(localized: "No favourites yet", comment: "Live: the Favourites section with no channels in it")
        case .section: LiveGuideText.message(for: .empty) ?? ""
        }
    }

    static var fullScreen: String { String(localized: "Full Screen") }
    static var remove: String { String(localized: "Remove") }
    static var hideChannels: String {
        String(localized: "Hide Channels", comment: "Multiview with VoiceOver: the down arrow that puts the row of channels away")
    }

    // MARK: VoiceOver

    /// A picture as it stood, to tell what changed.
    struct Heard: Equatable, Sendable {
        var id: String
        var name: String
        var state: LiveMultiviewTile.State
        var isHeard = false
    }

    /// What's said of a change, in order. A channel that closes says why.
    @MainActor
    static func announcements(from old: [Heard], to new: [Heard], most: Int, isEven: Bool = false, isStopped: Bool = false) -> [String] {
        let was = Dictionary(old.map { ($0.id, $0) }) { first, _ in first }, here = Set(new.map(\.id))
        var said = old.filter { !here.contains($0.id) }.map { LiveMultiviewText.removed($0.name) }
        for (place, tile) in new.enumerated() {
            guard let before = was[tile.id] else {
                if !old.isEmpty { said.append(LiveMultiviewText.added(tile.name, place + 1, of: most)) }
                continue
            }
            if isEven {
                // Nothing is heard while something outside Vivid has stopped them.
                if tile.isHeard, !before.isHeard, !isStopped { said.append(LiveMultiviewText.isNowHeard(tile.name)) }
            } else if place == 0, let first = old.first, first.id != tile.id {
                said.append(LiveMultiviewText.isNowLarge(tile.name))
            }
            if tile.state != before.state, case .closed(let reason) = tile.state { said.append(LiveMultiviewText.closed(tile.name, reason)) }
        }
        return said
    }

    // MARK: Larger text

    /// The row of channels at a text size. It grows upwards as far as the
    /// pictures let it, and past that the text stops growing, as the pictures
    /// never shrink for it.
    struct Tray: Equatable {
        var base: LiveMultiviewLayout.Touch.Tray
        /// Of the text in it, which can be smaller than the viewer's.
        var typeSize: DynamicTypeSize
        var top: CGFloat
        var barHeight: CGFloat
        var cards: CGFloat
        /// An event has two lines.
        var titleLines: Int
        /// The line that says why is under the categories, and not beside
        /// them.
        var lineIsUnder: Bool

        static let underTile: CGFloat = 7

        private static func heights(_ base: LiveMultiviewLayout.Touch.Tray, _ size: DynamicTypeSize) -> (bar: CGFloat, line: CGFloat, words: CGFloat) {
            func line(_ points: CGFloat) -> CGFloat { VividTextStyle(size: points, weight: .semibold).lineHeight(for: size) }
            let bar = max(base.barHeight, (line(base.nameSize + 2) + 16).rounded(.up))
            return (bar, size.isAccessibilitySize ? line(base.nameSize + 1) + 6 : 0, line(base.nameSize) + line(base.titleSize) * (size > .xLarge ? 2 : 1))
        }

        /// `floor` is how far down the pictures reach.
        init(_ base: LiveMultiviewLayout.Touch.Tray, typeSize wanted: DynamicTypeSize, floor: CGFloat) {
            self.base = base
            let usual = Self.heights(base, .large)
            let sizes = DynamicTypeSize.allCases.filter { $0 <= wanted }.reversed()
            func growth(_ size: DynamicTypeSize) -> (words: CGFloat, whole: CGFloat) {
                let here = Self.heights(base, size), words = max(0, here.words - usual.words)
                return (words, words + here.line + here.bar - usual.bar)
            }
            // It may stand as close to the pictures as it does at the usual size.
            let room = max(0, base.top - floor - 8)
            let size = sizes.first { $0 <= .large || growth($0).whole <= room } ?? min(wanted, .large)
            let grown = growth(size), here = Self.heights(base, size)
            typeSize = size
            barHeight = here.bar
            cards = base.cards - grown.words
            top = base.top - max(0, grown.whole)
            titleLines = size > .xLarge ? 2 : 1
            lineIsUnder = size.isAccessibilitySize
        }
    }
}

extension LiveTouchChannels {
    /// Add to Multiview stands in a playlist channel's menu while another
    /// channel plays and there's room for this one beside it.
    ///
    /// - Parameters:
    ///   - deviceLimit: how many pictures the device shows, nil for no
    ///     multiview.
    ///   - allowance: how many streams the channel's account may have, nil
    ///     when it doesn't say.
    ///   - isSameAccount: the channel that's playing is on that account too.
    static func offersMultiview(_ id: String, kind: LivePlaylistGuideItem.Kind, playing: String?, deviceLimit: Int?, allowance: Int?,
                                isSameAccount: Bool) -> Bool {
        guard kind == .broadcast, let playing, playing != id, let deviceLimit, deviceLimit > 1 else { return false }
        guard isSameAccount, let allowance, allowance > 0 else { return true }
        return allowance > 1
    }

    static func offersMultiview(_ item: LivePlaylistGuideItem) -> Bool {
        let playback = LiveBroadcastPlayback.shared, store = LivePlaylistStore.shared
        guard playback.offersMultiview, let playing = playback.channel, let channel = store.broadcast(item.id) else { return false }
        func account(_ channel: LiveBroadcast) -> [String]? { store.playlist(channel.playlistID).map { [$0.server.absoluteString, $0.username] } }
        return offersMultiview(item.id, kind: item.kind, playing: playing.id, deviceLimit: LiveMultiview.deviceLimit,
                               allowance: store.maxConnections(of: channel.playlistID), isSameAccount: account(channel) == account(playing))
    }

    static func addToMultiview(_ item: LivePlaylistGuideItem) {
        guard offersMultiview(item), let channel = LivePlaylistStore.shared.broadcast(item.id) else { return }
        LiveBroadcastPlayback.shared.openMultiview(adding: channel)
    }
}
#endif
