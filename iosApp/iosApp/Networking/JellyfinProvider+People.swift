import Foundation

/// Search's People row on a Jellyfin account: `/api/v1/people?q=` answered
/// from Jellyfin's own `/Persons`. Jellyfin's person IDs are GUIDs, so each
/// is remembered under the numeric route ID the person route (`people/*`)
/// and filmographies read back, as the Cast & Crew rail does.
extension JellyfinAdapter {
    func searchPeople(_ input: [String: String]) async throws -> [String: Any] {
        let text = (input["q"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return ["items": [[String: Any]]()] }
        let raw = try await connection.object("GET", "/Persons", query: Self.peopleSearchQuery(text, limit: input["limit"], userID: userID))
        return ["items": personSearchRows(raw["Items"] as? [[String: Any]] ?? [])]
    }

    /// `UserId` keeps to people in the libraries the user can see. Only the
    /// primary image is needed for the photo.
    nonisolated static func peopleSearchQuery(_ text: String, limit: String?, userID: String) -> [String: String] {
        let count = min(max(Int(limit ?? "") ?? 20, 1), 100)
        return [
            "SearchTerm": text, "UserId": userID, "Limit": String(count),
            "EnableImageTypes": "Primary", "ImageTypeLimit": "1", "EnableUserData": "false",
        ]
    }

    /// Jellyfin's people as the person shape: the numeric route ID, the name
    /// and a photo. Anyone without a usable ID or name is left out.
    func personSearchRows(_ items: [[String: Any]]) -> [[String: Any]] {
        items.compactMap { raw in
            guard let id = raw["Id"] as? String, (try? JellyfinConnection.id(id)) != nil,
                  let name = raw["Name"] as? String, !name.isEmpty,
                  let routeID = Int(rememberPerson(id))
            else { return nil }
            var person: [String: Any] = ["id": routeID, "name": name]
            if let tag = (raw["ImageTags"] as? [String: Any])?["Primary"] as? String, !tag.isEmpty {
                person["photoUrl"] = personPhoto(id: id, tag: tag)
            }
            return person
        }
    }
}
