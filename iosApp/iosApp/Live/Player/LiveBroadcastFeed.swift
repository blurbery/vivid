import Foundation

/// What Live's player asks about a playlist's channels.
struct LiveBroadcastFeed {
    /// The channel's addresses in the order to try them. Each one holds the
    /// account's password: never logged, shown or kept.
    var streams: @MainActor (LiveBroadcast) async -> [URL]
    /// Whose channel it is: the account's server and username. The same number
    /// on another account is another channel. Not to be logged or shown.
    var account: @MainActor (LiveBroadcast) -> [String]? = { _ in nil }
    /// How many streams its account may have open, nil when it doesn't say.
    var allowance: @MainActor (LiveBroadcast) -> Int? = { _ in nil }
    /// What the channel has on at a moment, nil when that isn't known.
    var programme: @MainActor (LiveBroadcast, Date) -> LiveProgramme?
    /// The channel as its playlist has it now, nil when it isn't there. An
    /// event channel takes the event's name, and may have a new one.
    var current: @MainActor (LiveBroadcast) -> LiveBroadcast? = { _ in nil }
    /// Whether there's a playlist at all. Without one the page has no live TV
    /// on it, not even out of sight.
    var hasPlaylists: @MainActor () -> Bool = { true }
    /// How far back the channel's past can be played, nil when it has none.
    var reach: @MainActor (LiveBroadcast) -> TimeInterval? = { _ in nil }
    /// The addresses for a stretch of its past, in the order to try them. Each
    /// one holds the account's password: never logged, shown or kept.
    var archive: @MainActor (LiveBroadcast, LiveArchiveSpan) async -> [URL] = { _, _ in [] }
    /// Whose Live it is. Multiview's last set is theirs alone.
    var viewer: @MainActor () -> [String] = { [] }
    /// Its playlist is still the viewer's.
    var isListed: @MainActor (LiveBroadcast) -> Bool = { _ in true }

    /// The viewer's playlists. Nothing touches them until one's channel plays.
    @MainActor static let store = LiveBroadcastFeed(
        streams: { await LivePlaylistStore.shared.streams(for: $0) },
        account: { LivePlaylistStore.shared.playlist($0.playlistID).map { [$0.server.absoluteString, $0.username] } },
        allowance: { LivePlaylistStore.shared.maxConnections(of: $0.playlistID) },
        programme: { LivePlaylistStore.shared.guide.programme($0.id, at: $1) },
        current: { LivePlaylistStore.shared.broadcast($0.id) },
        hasPlaylists: { !LivePlaylistStore.shared.playlists.isEmpty },
        reach: { LivePlaylistStore.shared.reach(of: $0) },
        archive: { await LivePlaylistStore.shared.archive(for: $0, $1) },
        viewer: { LiveScope.current.map { [$0.server, $0.profile] } ?? [] },
        isListed: { LivePlaylistStore.shared.playlist($0.playlistID) != nil }
    )
}
