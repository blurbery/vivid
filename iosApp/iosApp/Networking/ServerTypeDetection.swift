import Foundation

/// Tells Emby and Jellyfin apart from their public `/System/Info/Public`
/// reply, which both answer without credentials. Jellyfin names itself in
/// `ProductName`; Emby sends no product name, and its versions are below
/// 10 (3.x and 4.x so far) while Jellyfin's started at 10. Only clear evidence counts, so a
/// reply that could be either gives nil.
enum ServerProduct {
    static func provider(forPublicInfo info: [String: Any]) -> MediaServerProvider? {
        guard info["Id"] is String, let version = info["Version"] as? String else { return nil }
        // `lowercased()` isn't locale-sensitive, unlike a localised compare.
        if let product = (info["ProductName"] as? String)?.lowercased() {
            if product.contains("jellyfin") { return .jellyfin }
            if product.contains("emby") { return .emby }
        }
        // A version of 10 or later without a product name could be an early
        // Jellyfin or a future Emby, so it says nothing.
        guard let major = version.split(separator: ".").first.flatMap({ Int($0) }), (1...9).contains(major) else { return nil }
        return .emby
    }

    /// The other types an address is asked about once it didn't answer as
    /// `chosen`, most likely first: Emby and Jellyfin are the easiest to mix
    /// up, and Jellyfin's unprefixed path also answers for Emby.
    static func otherTypes(than chosen: MediaServerProvider) -> [MediaServerProvider] {
        switch chosen {
        case .silo: [.jellyfin, .emby]
        case .emby: [.jellyfin, .silo]
        case .jellyfin: [.emby, .silo]
        }
    }
}

/// An address that answered, but as a different type of server than the
/// one chosen.
struct ServerTypeMismatch: LocalizedError, Equatable {
    let detected: MediaServerProvider

    var errorDescription: String? { Self.title(for: detected) }

    /// "This is an Emby server." Each type has its own sentence, as the
    /// article differs.
    static func title(for provider: MediaServerProvider) -> String {
        switch provider {
        case .silo: String(localized: "This is a Silo server.", comment: "The server at the typed address turned out to be Silo")
        case .emby: String(localized: "This is an Emby server.", comment: "The server at the typed address turned out to be Emby")
        case .jellyfin: String(localized: "This is a Jellyfin server.", comment: "The server at the typed address turned out to be Jellyfin")
        }
    }

    /// "It answered at this address, but not as Jellyfin."
    static func detail(chosen: MediaServerProvider) -> String {
        String(localized: "It answered at this address, but not as \(chosen.name).",
               comment: "Under 'This is an Emby server.': the server type that was picked, such as Jellyfin")
    }

    /// "Continue with Emby"
    static func continueTitle(for provider: MediaServerProvider) -> String {
        String(localized: "Continue with \(provider.name)",
               comment: "Button that carries on setting up the server as the type it turned out to be, such as Emby")
    }
}
