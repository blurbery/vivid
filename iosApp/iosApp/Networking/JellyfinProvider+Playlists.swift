import Foundation

/// Library's Playlists on a Jellyfin account. `/api/v1/playlists` answers
/// with the user's video playlists as collection cards, and
/// `/api/v1/playlists/{id}/items` with a playlist's titles in its own
/// order. Episodes already show their series' poster (`poster(_:)`).
extension JellyfinAdapter {
    /// Every playlist the user can see, A to Z. Audio, photo and book
    /// playlists are left out.
    func playlists() async throws -> [String: Any] {
        let raw = try await connection.object("GET", "/Items", query: Self.playlistListQuery(userID: userID))
        return ["collections": (raw["Items"] as? [[String: Any]] ?? []).compactMap(playlist)]
    }

    /// A page of a playlist's titles, in the playlist's order.
    func playlistItems(_ playlist: String, offset: String, limit: String) async throws -> [String: Any] {
        EpisodeContext.adding(to: try await items(
            "/Playlists/\(JellyfinConnection.id(playlist))/Items",
            query: Self.playlistItemsQuery(offset: offset, limit: limit)
        ))
    }

    nonisolated static func playlistListQuery(userID: String) -> [String: String] {
        [
            "UserId": userID, "Recursive": "true", "IncludeItemTypes": "Playlist",
            "Fields": "ChildCount,RecursiveItemCount", "SortBy": "SortName", "SortOrder": "Ascending",
            "EnableUserData": "false", "EnableImageTypes": "Primary", "ImageTypeLimit": "1",
        ]
    }

    /// No sort, so the titles keep the playlist's own order.
    nonisolated static func playlistItemsQuery(offset: String, limit: String) -> [String: String] {
        ["StartIndex": offset, "Limit": limit, "Fields": browseFields]
    }

    /// A video playlist, or one whose media type the server doesn't say.
    /// A mixed playlist (Unknown) is left out, since its music or photos
    /// couldn't open.
    nonisolated static func isVideoPlaylist(_ raw: [String: Any]) -> Bool {
        guard raw["Type"] as? String == "Playlist" else { return false }
        let mediaType = (raw["MediaType"] as? String ?? "").lowercased()
        return ["", "video"].contains(mediaType)
    }

    /// A playlist as a collection card, which opens the playlist's page.
    func playlist(_ raw: [String: Any]) -> [String: Any]? {
        guard Self.isVideoPlaylist(raw),
              let id = raw["Id"] as? String, (try? JellyfinConnection.id(id)) != nil,
              let name = raw["Name"] as? String
        else { return nil }
        var result: [String: Any] = ["id": id, "name": name, "title": name, "collectionType": "playlist", "kind": "playlist"]
        result["itemCount"] = raw["ChildCount"] ?? raw["RecursiveItemCount"]
        result["posterUrl"] = image(raw, kind: "Primary")
        return result
    }
}
