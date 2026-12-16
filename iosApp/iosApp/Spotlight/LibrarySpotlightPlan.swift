#if os(iOS)
import CoreSpotlight
import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// One library title as Spotlight keeps it: its name, a short type and year
/// line, and an identifier scoped to the viewer. Never artwork, a link, a
/// server name or address, or a raw account or profile ID.
struct LibrarySpotlightEntry: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case movie, series, other

        /// Servers name the type in different cases ("Movie", "movie").
        init(libraryType: String) {
            switch libraryType.lowercased() {
            case "movie": self = .movie
            case "series", "tvshow", "show": self = .series
            default: self = .other
            }
        }
    }

    /// `<domain>|<content ID>`.
    let uniqueIdentifier: String
    /// The viewer's domain (see `LibrarySpotlightPlan.domain(for:)`).
    let domainIdentifier: String
    let title: String
    let description: String?
    let kind: Kind
}

/// The decisions behind Spotlight's library items, kept free of state so
/// they can be checked on their own.
enum LibrarySpotlightPlan {
    /// How many items go to Spotlight at once. Between batches a run checks
    /// it was cancelled and that the viewer hasn't changed.
    static let batchSize = 500

    /// Bump when the items change shape, so every device reindexes.
    static let markerVersion = "v1"

    /// The active profile's complete library file.
    struct LibraryFile: Equatable, Sendable {
        let server: String
        let profile: String
        let url: URL
        let modified: Date
    }

    /// What one indexing run adds, and the marker saved once it finishes.
    struct Target: Equatable, Sendable {
        let domain: String
        let viewerKey: String
        let marker: String
        let libraryURL: URL
    }

    enum Decision: Equatable, Sendable {
        /// Spotlight may not show this library: remove everything.
        case purge
        /// Spotlight may show this library, as `Target` describes.
        case index(Target)
    }

    /// Whether Spotlight may hold this viewer's library. The library must
    /// belong to the same server and profile as the viewer the Home Screen
    /// rules allow.
    /// The Home Screen rules, plus one of Spotlight's own. A widget hides its
    /// rows when the time-away lock would ask who's watching, but Spotlight
    /// items can't be taken away while Vivid isn't running, so Spotlight
    /// holds nothing while the launch setting asks again after time away.
    static func spotlightViewer(
        _ viewer: Result<HomeScreenViewer, TopShelfAccess.Refusal>,
        launchBehavior: ProfileLaunchBehavior
    ) -> Result<HomeScreenViewer, TopShelfAccess.Refusal> {
        if launchBehavior.awayTimeout != nil { return .failure(.awayLock) }
        return viewer
    }

    static func decide(
        isEnabled: Bool,
        viewer: Result<HomeScreenViewer, TopShelfAccess.Refusal>,
        library: LibraryFile?
    ) -> Decision {
        guard isEnabled, case .success(let viewer) = viewer, let library,
              library.server == viewer.serverID, library.profile == viewer.profileID
        else { return .purge }
        // The sign-in marker is part of the key, so signing in again
        // reindexes, as does a library read that replaces the file.
        let viewerKey = hash([viewer.serverID, viewer.savedAccountID, viewer.profileID, viewer.accountEpoch])
        let marker = "\(markerVersion)|\(viewerKey)|\(library.modified.timeIntervalSince1970)"
        return .index(Target(domain: domain(for: viewer), viewerKey: viewerKey, marker: marker, libraryURL: library.url))
    }

    /// The viewer's Spotlight domain: a SHA-256 of the server, saved profile
    /// and profile IDs, so no raw ID reaches Spotlight.
    static func domain(for viewer: HomeScreenViewer) -> String {
        hash([viewer.serverID, viewer.savedAccountID, viewer.profileID])
    }

    static func hash(_ parts: [String]) -> String {
        SHA256.hash(data: Data(parts.joined(separator: "|").utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// The entry for one library title, or nil for one without a name or ID.
    static func entry(for title: StudioLibraryDatabase.SearchTitle, domain: String) -> LibrarySpotlightEntry? {
        let name = title.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !title.contentId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let kind = LibrarySpotlightEntry.Kind(libraryType: title.type)
        return LibrarySpotlightEntry(uniqueIdentifier: "\(domain)|\(title.contentId)", domainIdentifier: domain,
                                     title: name, description: description(for: kind, year: title.year), kind: kind)
    }

    /// "Movie · 2024", "Series · 2019", or the type or year alone.
    static func description(for kind: LibrarySpotlightEntry.Kind, year: Int?) -> String? {
        switch (kind, year) {
        case (.movie, let year?):
            String(localized: "Movie · \(String(year))",
                   comment: "Spotlight description for a movie from the library, with its release year, e.g. Movie · 2024")
        case (.series, let year?):
            String(localized: "Series · \(String(year))",
                   comment: "Spotlight description for a series from the library, with the year it began, e.g. Series · 2019")
        case (.movie, nil):
            String(localized: "Movie")
        case (.series, nil):
            String(localized: "series.typeLabel", defaultValue: "Series", comment: "Media type label for a single series")
        case (.other, let year?):
            String(year)
        case (.other, nil):
            nil
        }
    }

    /// The Spotlight item for an entry: title, description and type only.
    static func searchableItem(for entry: LibrarySpotlightEntry) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: entry.kind == .movie ? .movie : .content)
        attributes.title = entry.title
        attributes.displayName = entry.title
        attributes.contentDescription = entry.description
        let item = CSSearchableItem(uniqueIdentifier: entry.uniqueIdentifier,
                                    domainIdentifier: entry.domainIdentifier,
                                    attributeSet: attributes)
        // Items otherwise expire after a month while the saved marker still
        // says they're there. Vivid removes them itself.
        item.expirationDate = .distantFuture
        return item
    }

    /// `vivid://item/<id>` for a Spotlight item of the current viewer's
    /// domain, and nil for any other, including one left by another viewer.
    static func deepLink(forSpotlightIdentifier identifier: String, currentDomain: String?) -> URL? {
        guard let currentDomain, !currentDomain.isEmpty,
              let separator = identifier.firstIndex(of: "|"),
              identifier[..<separator] == currentDomain
        else { return nil }
        return HomeWidgetLink.link("item", String(identifier[identifier.index(after: separator)...]))
    }
}
#endif
