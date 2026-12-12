import Foundation

// Local trailers and special features on Emby:
// `GET /Users/{userId}/Items/{id}/LocalTrailers` and
// `GET /Users/{userId}/Items/{id}/SpecialFeatures` list a movie's or series'
// own trailer and extras files. Each is an item with its own ID, so it plays
// through the normal watch route. Both lists are optional: a refusal (even a
// 401), an error or a slow answer leaves the title without that list, and
// never fails the detail or signs anyone out.

enum EmbyExtras {
    /// How long each list may take. The detail page waits for them, so the
    /// bound is the short one playback uses for its optional requests.
    static let lookupSeconds: Double = 2

    /// The item fields that say whether there is anything to ask for.
    static let countFields = "LocalTrailerCount,SpecialFeatureCount"

    /// Which lists to ask for. Only movies and series have a trailer rail.
    /// A count of zero skips its list; a count the server didn't send
    /// doesn't.
    static func wanted(_ raw: [String: Any]) -> (trailers: Bool, features: Bool) {
        guard ["Movie", "Series"].contains(raw["Type"] as? String ?? "") else { return (false, false) }
        func has(_ field: String) -> Bool {
            guard let count = raw[field] as? NSNumber, CFGetTypeID(count) != CFBooleanGetTypeID() else { return true }
            return count.intValue > 0
        }
        return (has("LocalTrailerCount"), has("SpecialFeatureCount"))
    }

    /// Vivid's kind for an Emby `ExtraType`, or nil for theme songs and
    /// theme videos, which aren't extras to watch. A missing or unknown
    /// type takes `fallback`; a type Vivid has no name for keeps its own
    /// lowercased name and reads "Extra".
    static func kind(extraType: String?, fallback: String) -> String? {
        let name = (extraType ?? "").lowercased().filter(\.isLetter)
        switch name {
        case "", "unknown": return fallback
        case "trailer", "featurette", "clip": return name
        case "behindthescenes": return "behind_the_scenes"
        case "deletedscene": return "deleted_scene"
        case "themesong", "themevideo": return nil
        default: return name
        }
    }

    /// The extra's still: its own Primary, Thumb or Backdrop image, as a
    /// path and query under the server's base. Never a parent's image.
    static func thumbnail(_ raw: [String: Any]) -> (path: String, query: [String: String])? {
        guard let id = (raw["Id"] as? String).flatMap({ try? EmbyConnection.id($0) }) else { return nil }
        let tags = raw["ImageTags"] as? [String: Any] ?? [:]
        let choices = [
            ("Primary", tags["Primary"] as? String),
            ("Thumb", tags["Thumb"] as? String),
            ("Backdrop", (raw["BackdropImageTags"] as? [String])?.first),
        ]
        guard let choice = choices.first(where: { !($0.1 ?? "").isEmpty }), let tag = choice.1 else { return nil }
        return ("/Items/\(id)/Images/\(choice.0)", ["tag": tag, "maxWidth": "780", "quality": "90"])
    }

    /// One list entry as an `ItemExtra` row, or nil when it has no usable
    /// ID, isn't a video or is a theme.
    static func extra(_ raw: [String: Any], fallbackKind: String, serverURL: String) -> [String: Any]? {
        guard let id = (raw["Id"] as? String).flatMap({ try? EmbyConnection.id($0) }),
              let kind = kind(extraType: raw["ExtraType"] as? String, fallback: fallbackKind),
              (raw["MediaType"] as? String ?? "Video") == "Video"
        else { return nil }
        var value: [String: Any] = ["contentId": id, "kind": kind]
        if let name = raw["Name"] as? String, !name.isEmpty { value["title"] = name }
        if let seconds = Int(exactly: EmbyAdapter.seconds(raw["RunTimeTicks"]).rounded()), seconds > 0 {
            value["durationSeconds"] = seconds
        }
        if let image = thumbnail(raw) {
            value["thumbnailUrl"] = try? EmbyConnection.url(serverURL: serverURL, path: image.path, query: image.query).absoluteString
        }
        return value
    }

    /// A list reply's rows: Emby answers with a bare array. Anything
    /// missing or unreadable is no rows.
    static func rows(_ data: Data?) -> [[String: Any]] {
        guard let data, let reply = try? JSONSerialization.jsonObject(with: data) else { return [] }
        if let rows = reply as? [[String: Any]] { return rows }
        return (reply as? [String: Any])?["Items"] as? [[String: Any]] ?? []
    }

    /// Both replies as `ItemExtra` rows: trailers first, then special
    /// features, each in server order, with an item in both lists kept once.
    /// A list that failed (nil) simply adds nothing.
    static func extras(trailers: Data?, features: Data?, serverURL: String) -> [[String: Any]] {
        var seen = Set<String>()
        let all = rows(trailers).compactMap { extra($0, fallbackKind: "trailer", serverURL: serverURL) }
            + rows(features).compactMap { extra($0, fallbackKind: "other", serverURL: serverURL) }
        return all.filter { seen.insert($0["contentId"] as? String ?? "").inserted }
    }

    /// The converted item with its extras, or unchanged when there are none.
    static func merging(_ extras: [[String: Any]], into item: [String: Any]) -> [String: Any] {
        guard !extras.isEmpty else { return item }
        var value = item
        value["extras"] = extras
        return value
    }
}

extension EmbyAdapter {
    /// What a detail asks for: the usual fields and the two extras counts.
    static let detailFields = fields + "," + EmbyExtras.countFields

    /// The converted detail with the title's local trailers and special
    /// features. The two lists are asked for together, each under
    /// ``EmbyExtras/lookupSeconds``, through the connection's optional GET,
    /// which drops a reply for a sign-in that is no longer the active one.
    func addingExtras(to item: [String: Any], raw: [String: Any]) async -> [String: Any] {
        let wanted = EmbyExtras.wanted(raw)
        guard wanted.trailers || wanted.features,
              let id = (raw["Id"] as? String).flatMap({ try? EmbyConnection.id($0) }),
              let userID = connection.userID.flatMap({ try? EmbyConnection.id($0) })
        else { return item }
        let connection = connection
        let base = "/Users/\(userID)/Items/\(id)"
        @Sendable func list(_ name: String, _ isWanted: Bool) async -> Data? {
            guard isWanted else { return nil }
            return await ThemeSongFiles.withDeadline(seconds: EmbyExtras.lookupSeconds) {
                await connection.optionalData("\(base)/\(name)")
            }
        }
        async let trailers = list("LocalTrailers", wanted.trailers)
        async let features = list("SpecialFeatures", wanted.features)
        let extras = EmbyExtras.extras(trailers: await trailers, features: await features, serverURL: connection.serverURL)
        return EmbyExtras.merging(extras, into: item)
    }
}
