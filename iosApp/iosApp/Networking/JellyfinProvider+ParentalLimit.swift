import Foundation

extension JellyfinConnection {
    /// Whether the signed-in account has a parental rating limit or blocks
    /// unrated titles, from its own user record. Nil while that isn't known:
    /// the request failed, or the reply has no policy. A refusal here never
    /// ends the session.
    func hasParentalLimit() async -> Bool? {
        guard let userID, let id = try? Self.id(userID),
              let data = await optionalData("/Users/\(id)"),
              let user = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let policy = user["Policy"] as? [String: Any] else { return nil }
        if let rating = policy["MaxParentalRating"], !(rating is NSNull) { return true }
        guard let blocked = policy["BlockUnratedItems"], !(blocked is NSNull) else { return false }
        // A list of the kinds it blocks. Anything else counts as a limit.
        return (blocked as? [Any])?.isEmpty != true
    }
}
