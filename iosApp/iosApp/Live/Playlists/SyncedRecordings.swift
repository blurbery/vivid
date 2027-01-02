import Foundation

/// How each playlist records on the viewer's own server, in an entry of its
/// own beside the playlists.
///
/// Vivid 1.53 and earlier would drop it from a playlist as they saved it. They
/// keep an entry of another format exactly as it came and never look in it.
///
/// It holds keys. Like the playlists' passwords, they only ever go into the
/// encrypted part of an iCloud record and each device's own Keychain.
struct SyncedRecordings: Equatable, Sendable {
    /// Who a playlist's server knows Vivid as, or that it was disconnected.
    struct Connection: Codable, Equatable, Sendable {
        struct Login: Codable, Equatable, Sendable {
            var server: String
            var user: String
            var access: LiveRecordingAccess
            var isAdmin: Bool
            var key: String
        }

        /// The playlist's account it was made on, as a playlist can be signed
        /// in to another, whose server may not be the same one.
        var account: UInt32
        /// Nil once it's disconnected.
        var login: Login?
    }

    typealias Dated = SyncedPlaylists.Dated<Connection>

    /// By the playlist's shared ID.
    var playlists: [String: Dated] = [:]

    /// The later one for each account. Disconnecting wins a tie, as anything
    /// taken away does.
    static func merged(_ lhs: [UInt32: Dated], _ rhs: [UInt32: Dated]) -> [UInt32: Dated] {
        lhs.merging(rhs) { left, right in
            if left.at == right.at, (left.value?.login == nil) != (right.value?.login == nil) { return left.value?.login == nil ? left : right }
            return SyncedPlaylists.later(left, right) ?? left
        }
    }
}

extension SyncedRecordings: Codable {
    private static let format = 5, kind = "recording"

    private enum CodingKeys: String, CodingKey { case format = "v", kind = "k", playlists = "p" }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(Int.self, forKey: .format) == Self.format, try values.decode(String.self, forKey: .kind) == Self.kind else {
            throw DecodingError.dataCorruptedError(forKey: .format, in: values, debugDescription: "Another version's recordings")
        }
        playlists = try values.decodeIfPresent([String: Dated].self, forKey: .playlists) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.format, forKey: .format)
        try values.encode(Self.kind, forKey: .kind)
        if !playlists.isEmpty { try values.encode(playlists, forKey: .playlists) }
    }
}

extension SyncedPlaylists {
    /// What a playlist's account is called in here.
    static func account(server: String, username: String) -> UInt32 { LiveSidebarChoices.hash(of: server + "\u{0}" + username) }

    /// Puts them with their playlists, so they're merged, joined and removed
    /// with them. A playlist that isn't here has none.
    mutating func join(_ recordings: SyncedRecordings) {
        for (id, connection) in recordings.playlists where playlists[home(of: id)] != nil {
            if let account = connection.value?.account { playlists[id, default: Playlist()].recordings = [account: connection] }
        }
    }

    /// Takes them out again, to be written apart. Nil when there are none.
    mutating func splitRecordings() -> SyncedRecordings? {
        var all = SyncedRecordings()
        for (id, playlist) in playlists where !playlist.recordings.isEmpty {
            // Once merged there's only the one for the account it's on.
            all.playlists[id] = playlist.recordings.values.max { $0.at < $1.at }
            var playlist = playlist
            playlist.recordings = [:]
            playlists[id] = playlist == Playlist() ? nil : playlist
        }
        return all == SyncedRecordings() ? nil : all
    }
}

/// Printed or logged by mistake, it says nothing.
extension SyncedRecordings: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "SyncedRecordings" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}

extension SyncedRecordings.Connection: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "Connection" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}

extension SyncedRecordings.Connection.Login: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "Login" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}
