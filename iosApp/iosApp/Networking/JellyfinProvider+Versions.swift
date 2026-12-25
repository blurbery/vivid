import Foundation

/// Takes watchlist changes one at a time, in the order they were asked for.
actor JellyfinWatchlistEdits {
    static let shared = JellyfinWatchlistEdits()
    private var last: Task<Void, Never>?

    func inTurn(_ edit: @escaping @Sendable () async throws -> Void) async throws {
        let previous = last
        let task = Task { () -> Result<Void, Error> in
            await previous?.value
            do { try await edit(); return .success(()) } catch { return .failure(error) }
        }
        last = Task { _ = await task.value }
        try await task.value.get()
    }
}

/// Titles with several versions on Jellyfin 12 and later. Each version is an
/// item of its own there, with its own place and favourite flag, and every
/// list but Continue Watching holds only the title's primary version. Older
/// servers keep one state for the whole title, so nothing here asks them.
///
/// Every lookup is optional: one that fails, or is late, leaves the item as
/// the server sent it.
extension JellyfinAdapter {
    /// On an item's reply, the version a place taken from another version
    /// was made on, for `LeafItemUserData.lastFileId`.
    static let resumeSourceKey = "VividResumeSourceId"

    /// The item a title's lists hold, when it isn't the one asked about.
    struct ListedVersion: Sendable {
        let id: String
        let isFavorite: Bool
    }

    private struct VersionPlace: Sendable {
        let sourceID: String
        let ticks: Double
        let playedAt: Date?
    }

    private struct VersionState: Sendable {
        let place: VersionPlace?
        let listed: ListedVersion?
    }

    static func keepsVersionsApart(_ connection: JellyfinConnection) async -> Bool {
        let version = await JellyfinPlayback.hlsServerVersion(connection)
        return version.split(separator: ".").first.flatMap { Int($0) }.map { $0 >= 12 } ?? false
    }

    /// Whether a title with no place of its own could have one on another
    /// version.
    static func mayResumeAnotherVersion(type: String?, sources: Int, positionTicks: Double?) -> Bool {
        ["Movie", "Episode"].contains(type ?? "Movie") && sources > 1 && seconds(ticks: positionTicks) <= 0
    }

    /// An item's reply with what its other versions hold: the last played
    /// one's place when the item has none and, with `includesFavorite`, the
    /// flag Favourites goes by.
    func addingVersionState(to raw: [String: Any], includesFavorite: Bool = false) async -> [String: Any] {
        guard let id = raw["Id"] as? String else { return raw }
        let sources = Self.versionIDs(raw)
        var user = raw["UserData"] as? [String: Any] ?? [:]
        let findsPlace = Self.mayResumeAnotherVersion(
            type: raw["Type"] as? String, sources: sources.count,
            positionTicks: (user["PlaybackPositionTicks"] as? NSNumber)?.doubleValue
        )
        guard findsPlace || (includesFavorite && sources.count > 1) else { return raw }
        let connection = connection
        let found = await ThemeSongFiles.withDeadline(seconds: JellyfinExtras.lookupSeconds) { () -> VersionState? in
            guard await Self.keepsVersionsApart(connection) else { return nil }
            async let place = findsPlace ? Self.lastPlace(on: sources.filter { $0 != id }, connection: connection) : nil
            async let listed = includesFavorite ? Self.listedVersion(of: id, among: sources, connection: connection) : nil
            return VersionState(place: await place, listed: await listed)
        }
        guard let found else { return raw }
        var value = raw
        if let place = found.place {
            user["PlaybackPositionTicks"] = place.ticks
            value[Self.resumeSourceKey] = place.sourceID
        }
        if let listed = found.listed { user["IsFavorite"] = listed.isFavorite }
        value["UserData"] = user
        return value
    }

    /// The version of a title that Favourites and the Watchlist list, when
    /// `id` is another one, as Continue Watching's cards can be. Nil when the
    /// lists hold `id` itself, and when that can't be read.
    func listedVersion(of id: String) async -> ListedVersion? {
        let connection = connection
        guard let itemID = try? JellyfinConnection.id(id) else { return nil }
        return await ThemeSongFiles.withDeadline(seconds: JellyfinExtras.lookupSeconds) { () -> ListedVersion? in
            guard await Self.keepsVersionsApart(connection),
                  let own = await connection.optionalData("/Items", query: Self.listedQuery([itemID])),
                  JellyfinExtras.rows(own).isEmpty,
                  let item = await connection.optionalData("/Items/\(itemID)", query: ["Fields": "MediaSources"]),
                  let raw = try? JSONSerialization.jsonObject(with: item) as? [String: Any]
            else { return nil }
            return await Self.listedVersion(of: itemID, among: Self.versionIDs(raw), connection: connection)
        }
    }

    /// Asked for all its versions by ID, the server answers with the listed one.
    private static func listedVersion(of id: String, among versions: [String],
                                      connection: JellyfinConnection) async -> ListedVersion? {
        guard versions.count > 1 else { return nil }
        let rows = JellyfinExtras.rows(await connection.optionalData("/Items", query: listedQuery(versions)))
        guard !rows.contains(where: { $0["Id"] as? String == id }), let row = rows.first,
              let listed = (row["Id"] as? String).flatMap({ try? JellyfinConnection.id($0) }) else { return nil }
        return ListedVersion(id: listed, isFavorite: (row["UserData"] as? [String: Any])?["IsFavorite"] as? Bool ?? false)
    }

    private static func listedQuery(_ ids: [String]) -> [String: String] {
        ["Ids": ids.joined(separator: ","), "Recursive": "true", "EnableUserData": "true", "EnableImages": "false"]
    }

    /// A media source's ID is its version's item ID.
    private static func versionIDs(_ raw: [String: Any]) -> [String] {
        (raw["MediaSources"] as? [[String: Any]] ?? []).compactMap {
            ($0["Id"] as? String).flatMap { try? JellyfinConnection.id($0) }
        }
    }

    /// The place of the version played last, among those part-watched.
    private static func lastPlace(on versions: [String], connection: JellyfinConnection) async -> VersionPlace? {
        await withTaskGroup(of: VersionPlace?.self) { group in
            for version in versions {
                group.addTask {
                    guard let data = await connection.optionalData("/UserItems/\(version)/UserData"),
                          let user = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let ticks = (user["PlaybackPositionTicks"] as? NSNumber)?.doubleValue, ticks > 0
                    else { return nil }
                    return VersionPlace(
                        sourceID: version, ticks: ticks,
                        playedAt: (user["LastPlayedDate"] as? String).flatMap(CalendarStore.serverDate)
                    )
                }
            }
            var last: VersionPlace?
            for await place in group {
                guard let place else { continue }
                if let last, (last.playedAt ?? .distantPast) >= (place.playedAt ?? .distantPast) { continue }
                last = place
            }
            return last
        }
    }
}
