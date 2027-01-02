import Foundation

/// An Xtream account the viewer added to Live. Only its live channels are
/// ever read: the films and series on it are never asked for.
///
/// It's kept apart from `LiveChannel` and the synced channel list, so a
/// version of Vivid without playlists still reads that list whole.
struct LivePlaylist: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    /// Scheme, host and port, with any path the service sits under.
    var server: URL
    var username: String
}

/// What the viewer typed or pasted. The password goes to the Keychain and
/// is never in a `LivePlaylist`, a log or an error.
struct LivePlaylistLogin: Hashable, Sendable {
    var server: URL
    var username: String
    var password: String
}

/// A category on a playlist, such as "Sport".
struct LivePlaylistGroup: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    /// How many live channels are in it.
    var count: Int

    /// Where the channels go that the playlist has in no category. Only
    /// categories are listed, so without it nobody could get to them.
    static let otherID = "vivid.other"
    static var otherName: String { String(localized: "Other") }
    /// What the viewer's choices know it by, which for that one isn't a name
    /// that changes with the language.
    var lastingName: String { id == Self.otherID ? id : name }
}

/// A real channel on a playlist, broadcasting whether anyone watches or not.
struct LiveBroadcast: Codable, Identifiable, Hashable, Sendable {
    let playlistID: String
    let streamID: Int
    let name: String
    var groupID: String?
    var logoURL: String?
    /// How many days back the service says it keeps, when it keeps any. 0
    /// when it doesn't say how many. See `LivePast.reach`.
    var catchUpDays: Int?

    static let prefix = "broadcast."
    /// Never the same as one of Vivid's own channels (`LiveSource.channelID`).
    var id: String { "\(Self.prefix)\(playlistID).\(streamID)" }
}

/// What the guide lists, chosen in the sidebar.
enum LiveSection: Codable, Hashable, Sendable {
    /// The channels made from the viewer's own library: Live as it was.
    case library
    /// Channels of either kind marked as favourites.
    case favourites
    /// A group the viewer has made, with channels of either kind.
    case channelGroup(id: String)
    case playlist(id: String)
    case group(playlistID: String, groupID: String)
}

/// What a login turned out to hold, shown before it's added.
struct LivePlaylistSummary: Hashable, Sendable {
    var channelCount: Int
    var groupCount: Int
    var expires: Date?
    /// How many streams the account may have open at once.
    var maxConnections: Int?
    /// There's no telling when it ends, as opposed to it never ending.
    var isEndUnknown = false
}

enum LivePlaylistError: Error, Equatable, Sendable {
    /// Not an address, or a link with no username and password in it.
    case notALogin
    case wrongLogin
    case expired
    /// The address didn't answer, or isn't an Xtream service.
    case unreachable
    case noLiveChannels
}
