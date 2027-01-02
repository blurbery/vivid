import CoreGraphics
import Foundation
import Observation

/// Up to four of the playlists' channels at once: one large, and up to three
/// small beside it.
///
/// Every channel has a `LiveBroadcastPlayer` of its own, and a swap only
/// changes which place each one is drawn in, so nothing is opened again.
/// Every picture is always live: there is no pausing here (blurbery's
/// decision, 1 January 2027). `LiveBroadcastPlayback` owns it, and has none
/// until the viewer asks for it.
///
/// What's here is what's on. `LiveMultiviewWork.swift` is what the screens ask
/// of it, and `LiveMultiviewCare.swift` how it looks after the streams.
@MainActor
@Observable
final class LiveMultiview {
    enum Stage: Equatable, Sendable {
        /// The pictures, with the channels that can be added under them.
        case choosing
        /// The pictures, as large as the screen takes them.
        case watching
        /// The large one fills the screen with the ordinary player's controls.
        /// The others play on, unseen and unheard.
        case fullScreen
    }

    /// Why nothing more can be added, or not this channel.
    enum Limit: Equatable, Sendable {
        /// Four are on.
        case four
        /// The playlist's account allows this many streams.
        case playlist(Int)
        /// The service refused one, though it should have had room.
        case inUse
        /// This device shows this many.
        case device(Int)
        /// A 4K channel takes the room of more than one.
        case fourK
    }

    // The screens only read these.

    var stage = Stage.choosing
    /// The large one first, and then the small ones in the order of their
    /// places. Where they're even the first is the one that's heard, which is
    /// what the page goes by all the same, and `order` says where each is.
    var tiles: [LiveMultiviewTile] = []
    /// One large, or all the same size.
    var style: LiveMultiviewLayout.Style
    /// The spot each channel keeps while they're even, whichever is heard: the
    /// order they were added in.
    var order: [String] = []
    /// The one that's heard. The large one, unless the viewer asked to hear a
    /// small one.
    var heardID: String?
    /// A call, Siri or headphones coming out stopped every picture. Play
    /// starts them all at live.
    var isStoppedFromOutside = false
    /// The pictures come back from nothing after they change places at once,
    /// with Reduce Motion.
    var isFading = false

    /// A small picture under a finger on iPhone or iPad, and how far it has
    /// been carried from its place. The host draws it that far off, in front
    /// of the others. The touch screen sets it, and takes it away once the
    /// picture has settled.
    struct Carried: Equatable, Sendable {
        var id: String
        var by: CGSize
    }
    var carried: Carried?

    var large: LiveMultiviewTile? { tiles.first }

    @ObservationIgnored weak var playback: LiveBroadcastPlayback?
    @ObservationIgnored let memory: LiveMultiviewMemory
    /// The small ones in the order they were added, the last one last. It's the
    /// first to go when there's too much on.
    @ObservationIgnored var added: [String] = []
    @ObservationIgnored var care = Care()

    init(playback: LiveBroadcastPlayback? = nil, memory: LiveMultiviewMemory? = nil) {
        self.playback = playback
        let memory = memory ?? LiveMultiviewMemory()
        self.memory = memory
        style = memory.style
    }

    func tile(_ channelID: String) -> LiveMultiviewTile? { tiles.first { $0.id == channelID } }
    /// The pictures from the first place on the screen to the last.
    var shown: [LiveMultiviewTile] {
        guard isEven else { return tiles }
        func spot(_ tile: LiveMultiviewTile) -> Int { order.firstIndex(of: tile.id) ?? order.count }
        return tiles.enumerated().sorted { (spot($0.element), $0.offset) < (spot($1.element), $1.offset) }.map(\.element)
    }

    /// One by itself has the large one's place.
    var isEven: Bool { style == .even && tiles.count > 1 }
    /// Which of the places is the one's the page goes by.
    var largePlace: Int { isEven ? shown.firstIndex { $0 === tiles[0] } ?? 0 : 0 }

    /// A place for each of `shown`.
    func places(in room: LiveMultiviewLayout.Room) -> [LiveMultiviewLayout.Place] {
        LiveMultiviewLayout.places(tiles.count, stage, style, filling: largePlace, in: room)
    }

    func tile(of player: LiveBroadcastPlayer) -> LiveMultiviewTile? { tiles.first { $0.player === player } }

    /// Two playlists can be one account. One that can't be told is its
    /// playlist's own.
    static func account(of channel: LiveBroadcast, in feed: LiveBroadcastFeed) -> LiveStreamLedger.Account {
        feed.account(channel) ?? [channel.playlistID]
    }
}

/// One of the pictures.
@MainActor
@Observable
final class LiveMultiviewTile: Identifiable {
    enum State: Equatable, Sendable {
        /// No picture yet.
        case opening
        case playing
        /// It dropped out and is coming back by itself. Its last picture stays.
        case reconnecting
        /// It has given up, or was closed. Its place stays, and says why.
        case closed(Reason)
    }

    enum Reason: Equatable, Sendable {
        case wontLoad
        /// The service wouldn't give the account another stream.
        case refused
        /// Closed so that the others play smoothly.
        case eased
    }

    /// The channel's.
    nonisolated let id: String
    var channel: LiveBroadcast
    var programme: LiveProgramme?
    /// Nil once Vivid has closed it, and until it's opened again. One that gave
    /// up by itself keeps its player, which can be asked to try again.
    var player: LiveBroadcastPlayer?
    /// Why Vivid closed it.
    var closed: Reason?
    /// Whose its channel was when it was chosen, as `LiveBroadcastFeed.account`
    /// says. Not to be logged or shown.
    @ObservationIgnored var login: [String]?
    /// The account its stream counts on.
    var account: LiveStreamLedger.Account { login ?? [channel.playlistID] }

    init(channel: LiveBroadcast, player: LiveBroadcastPlayer?, login: [String]? = nil) {
        id = channel.id
        self.channel = channel
        self.player = player
        self.login = login
    }

    var state: State {
        if let closed { return .closed(closed) }
        guard let player else { return .opening }
        return switch player.stage {
        case .opening: .opening
        case .playing: .playing
        case .reconnecting: .reconnecting
        case .failed: .closed(player.lastLoss?.isBusy == true ? .refused : .wontLoad)
        }
    }

    var isClosed: Bool { if case .closed = state { true } else { false } }
    var is4K: Bool {
        guard let player else { return false }
        // Until it has opened there's only its name to go by.
        let reading = player.reading
        guard reading.width > 0 else { return LiveMultiviewGuard.saysFourK(channel.name) }
        return LiveMultiviewGuard.isFourK(width: reading.width, height: reading.height)
    }
}

// MARK: - What the screens ask

/// The screens call these and nothing else. `LiveMultiviewWork.swift` has what
/// they do.
extension LiveMultiview {
    /// How many pictures this device shows. Nil where there's no multiview,
    /// and then there's no button for it either.
    static var deviceLimit: Int? { LiveMultiviewDevice.limit }
    nonisolated static let most = 4
}
