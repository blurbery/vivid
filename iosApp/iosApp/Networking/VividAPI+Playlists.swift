import Foundation

/// Library's Playlists. Only Emby and Jellyfin accounts have them
/// (`MediaServerProvider.supportsPlaylists`): their adapters answer
/// `/api/v1/playlists` with the server's video playlists as collection
/// cards, and `/api/v1/playlists/{id}/items` with a playlist's titles in
/// its own order.
extension VividAPI {
    func playlists(expectedAuth: CapturedOrdinaryRequestAuth? = nil) async throws -> [LibraryCollection] {
        let response: LibraryCollectionsWireResponse = try await http.get("/api/v1/playlists", expectedAuth: expectedAuth)
        return response.collections
    }

    func playlistItems(playlistId: String, offset: Int = 0, limit: Int = 60) async throws -> CatalogResponse {
        try await http.get(
            "/api/v1/playlists/\(playlistId)/items",
            query: ["offset": String(offset), "limit": String(limit)]
        )
    }

    /// The same page decoded into the caller's own shape, for fields
    /// `BrowseItem` doesn't keep.
    func playlistItems<Page: Decodable & Sendable>(
        playlistId: String, offset: Int, limit: Int, as _: Page.Type, expectedAuth: CapturedOrdinaryRequestAuth?
    ) async throws -> Page {
        try await http.get(
            "/api/v1/playlists/\(playlistId)/items",
            query: ["offset": String(offset), "limit": String(limit)], expectedAuth: expectedAuth
        )
    }
}
