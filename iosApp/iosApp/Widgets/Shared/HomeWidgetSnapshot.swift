#if os(iOS)
import CryptoKit
import Foundation

/// What the Home Screen and Lock Screen widgets may show, written by the app
/// into the App Group container and read by the widget extension.
///
/// It holds only what the cards draw: titles, episode numbers, progress, air
/// dates, item IDs for `vivid://` links and the names of artwork files the
/// app saved beside it. Never a token, a server address, an image link or a
/// user name, so a copy of the file says nothing about how to reach the
/// server. The app and the extension both compile this file.
struct HomeWidgetSnapshot: Codable, Equatable, Sendable {
    /// Bumped when the format changes; a file from another version is ignored.
    static let currentVersion = 1

    /// The viewer the rows belong to, as hashes. The widget compares it with
    /// who Vivid would open as now, and hides the rows when they differ.
    /// Hashes because an Emby or Jellyfin server ID carries the server's
    /// address, which the snapshot must not hold.
    struct Owner: Codable, Equatable, Sendable {
        let serverKey: String
        let savedAccountKey: String
        let profileKey: String
        /// The sign-in the rows were read under.
        let accountEpochKey: String

        init(serverID: String, savedAccountID: String, profileID: String, accountEpoch: String) {
            serverKey = Self.key("server", serverID)
            savedAccountKey = Self.key("account", savedAccountID)
            profileKey = Self.key("profile", profileID)
            accountEpochKey = Self.key("epoch", accountEpoch)
        }

        /// Whether these IDs, read from the App Group defaults, are the owner.
        func matches(serverID: String?, savedAccountID: String?, profileID: String?) -> Bool {
            guard let serverID, let savedAccountID, let profileID else { return false }
            return serverKey == Self.key("server", serverID)
                && savedAccountKey == Self.key("account", savedAccountID)
                && profileKey == Self.key("profile", profileID)
        }

        func matches(accountEpoch: String?) -> Bool {
            accountEpoch.map { accountEpochKey == Self.key("epoch", $0) } ?? false
        }

        /// A SHA-256 of the kind and value, in lowercase hex.
        static func key(_ kind: String, _ value: String) -> String {
            SHA256.hash(data: Data("vivid.widget.\(kind)|\(value)".utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    /// A Continue Watching or Next Up card.
    struct Title: Codable, Equatable, Sendable, Identifiable {
        let contentID: String
        /// The series name for an episode, otherwise the title.
        let name: String
        let episodeName: String?
        let season: Int?
        let episode: Int?
        let year: Int?
        /// How much has been watched, from 0 to 1, or nil when nothing has.
        let progress: Double?
        /// A movie or an episode, which a tap resumes. Anything else opens
        /// its details.
        let isPlayable: Bool
        /// The artwork file's name in the snapshot's artwork folder.
        let artwork: String?

        var id: String { contentID }
    }

    /// An Upcoming card: a series' next episode.
    struct Airing: Codable, Equatable, Sendable, Identifiable {
        let seriesContentID: String
        let seriesName: String
        let episodeName: String?
        let season: Int?
        let episode: Int?
        /// The local day it airs.
        let day: Date
        /// The exact time, when it's known.
        let airsAt: Date?
        let artwork: String?

        var id: String { "\(seriesContentID):\(season ?? -1):\(episode ?? -1):\(day.timeIntervalSince1970)" }
    }

    var version: Int = currentVersion
    let owner: Owner
    let savedAt: Date
    var continueWatching: [Title]
    var upcoming: [Airing]
    /// Whether `upcoming` comes from the Calendar, rather than standing empty
    /// because the Calendar has never loaded for this profile.
    var upcomingKnown: Bool

    /// Every artwork file the snapshot names.
    var artworkFiles: Set<String> {
        Set(continueWatching.compactMap(\.artwork) + upcoming.compactMap(\.artwork))
    }
}

/// The two widget kinds. The raw values are WidgetKit's `kind` strings, which
/// installed widgets are saved under, so they never change.
enum HomeWidgetKind: String, CaseIterable, Sendable {
    case continueWatching = "com.blurbery.vivid.widget.continueWatching"
    case upcoming = "com.blurbery.vivid.widget.upcoming"
}

/// The `vivid://` links a card opens. They carry only an item ID, and the app
/// checks who's watching before it acts on one.
enum HomeWidgetLink {
    /// `vivid://play/<id>` for something a tap resumes, `vivid://item/<id>`
    /// otherwise.
    static func url(for title: HomeWidgetSnapshot.Title) -> URL? {
        link(title.isPlayable ? "play" : "item", title.contentID)
    }

    static func url(for airing: HomeWidgetSnapshot.Airing) -> URL? {
        link("item", airing.seriesContentID)
    }

    /// Opens Vivid without asking it to do anything.
    static let app = URL(string: "vivid://open")!

    /// `vivid://<action>/<id>`, with the ID escaped to stay one path segment,
    /// as Top Shelf does.
    static func link(_ action: String, _ id: String) -> URL? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let segment = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) else {
            return nil
        }
        return URL(string: "vivid://\(action)/\(segment)")
    }
}
#endif
