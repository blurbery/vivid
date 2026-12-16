import Foundation

/// Library's Playlists and History on an Emby account. `/api/v1/playlists`
/// answers with the user's video playlists as collection cards, and
/// `/api/v1/playlists/{id}/items` with a playlist's titles in its own
/// order. History's episodes and a playlist's episodes show their series'
/// poster in the poster grid rather than their own still.
extension EmbyAdapter {
    /// Every playlist the user can see, A to Z. Audio, photo and book
    /// playlists are left out.
    func playlists() async throws -> [String: Any] {
        let raw = try await connection.object("GET", "/Users/\(userID)/Items", query: Self.playlistListQuery)
        return ["collections": (raw["Items"] as? [[String: Any]] ?? []).compactMap(playlist)]
    }

    /// A page of a playlist's titles, in the playlist's order.
    func playlistItems(_ playlist: String, offset: String, limit: String) async throws -> [String: Any] {
        EpisodeContext.adding(to: try await seriesPosterItems(
            "/Playlists/\(EmbyConnection.id(playlist))/Items",
            query: Self.playlistItemsQuery(offset: offset, limit: limit)
        ))
    }

    /// Playlists are few, so unlike collections their title counts come
    /// with the list.
    nonisolated static let playlistListQuery: [String: String] = [
        "Recursive": "true", "IncludeItemTypes": "Playlist", "Fields": "ChildCount",
        "SortBy": "SortName", "SortOrder": "Ascending",
        "EnableUserData": "false", "EnableImageTypes": "Primary", "ImageTypeLimit": "1",
    ]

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
              let id = raw["Id"] as? String, (try? EmbyConnection.id(id)) != nil,
              let name = raw["Name"] as? String
        else { return nil }
        var result: [String: Any] = ["id": id, "name": name, "title": name, "collectionType": "playlist", "kind": "playlist"]
        result["itemCount"] = raw["ChildCount"]
        result["posterUrl"] = image(raw, kind: "Primary")
        return result
    }

    /// An episode's series poster, tagged when Emby sends the tag, as
    /// Jellyfin's `poster(_:)` does. Nil for anything but an episode.
    func seriesPoster(_ raw: [String: Any]) -> String? {
        guard raw["Type"] as? String == "Episode",
              let seriesID = raw["SeriesId"] as? String,
              (try? EmbyConnection.id(seriesID)) != nil
        else { return nil }
        var query = ["maxWidth": "780", "quality": "90"]
        if let tag = raw["SeriesPrimaryImageTag"] as? String, !tag.isEmpty { query["tag"] = tag }
        return try? EmbyConnection.url(serverURL: connection.serverURL, path: "/Items/\(seriesID)/Images/Primary", query: query).absoluteString
    }

    /// Library's History: played movies and episodes, most recently watched
    /// first. Emby keeps a watched date per episode, so the Series choice
    /// lists the episodes watched, each with its series' poster.
    func history(_ input: [String: String]) async throws -> [String: Any] {
        var query = Self.historyQuery(input)
        if let library = input["library_id"] { query["ParentId"] = try await libraryID(library) }
        return EpisodeContext.adding(to: try await seriesPosterItems(query: query))
    }

    nonisolated static func historyQuery(_ input: [String: String]) -> [String: String] {
        let types = switch input["type"] {
        case "movie": "Movie"
        case "episode", "series": "Episode"
        default: "Movie,Episode"
        }
        return [
            "Fields": browseFields,
            "StartIndex": input["offset"] ?? "0",
            "Limit": input["limit"] ?? "60",
            "Filters": "IsPlayed",
            "SortBy": "DatePlayed",
            "SortOrder": "Descending",
            "IncludeItemTypes": types,
        ]
    }

    /// `items(_:query:)` for the poster grids that list episodes (History
    /// and playlists): each episode's poster is its series' poster.
    func seriesPosterItems(_ path: String? = nil, query: [String: String]) async throws -> [String: Any] {
        var defaults = ["UserId": userID, "Fields": Self.fields, "EnableUserData": "true"]
        if path == nil { defaults["Recursive"] = "true" }
        let merged = defaults.merging(query) { _, new in new }
        let raw = try await connection.object("GET", path ?? "/Users/\(userID)/Items", query: merged)
        let watchlist = Set(watchlistIDs)
        let converted = try (raw["Items"] as? [[String: Any]] ?? []).map { row in
            var value = try item(row, watchlist: watchlist)
            if let poster = seriesPoster(row) { value["posterUrl"] = poster }
            return value
        }
        let total = raw["TotalRecordCount"] as? Int ?? converted.count
        let start = Int(merged["StartIndex"] ?? "0") ?? 0
        return ["items": converted, "total": total, "totalExact": true, "hasMore": start + converted.count < total]
    }
}
