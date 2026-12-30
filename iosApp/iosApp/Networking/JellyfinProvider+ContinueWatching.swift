import Foundation

/// What Jellyfin holds for one item: its place, and whether it's watched.
struct JellyfinSavedState: Sendable, Equatable {
    let itemID: String
    let positionTicks: Int64
    let played: Bool
    let playCount: Int?
    /// As the server wrote it, so it goes back exactly.
    let lastPlayedDate: String?
}

/// Remove from Continue Watching on Jellyfin, and the way back. Jellyfin
/// can't hide a title, so the title's saved place is cleared, which is what
/// puts it in the row. Nothing about what's hidden is kept in Vivid.
///
/// From Jellyfin 12 each version of a title has its own place, and any of
/// them would bring the title back, so they're all read before anything is
/// changed. If one can't be read, nothing changes.
extension JellyfinAdapter {
    /// The saved state of a title and, where versions keep their own, of each
    /// version, the title itself first.
    func savedStates(of rawID: String) async throws -> [JellyfinSavedState] {
        let id = try JellyfinConnection.id(rawID)
        var states = [try await savedState(of: id)]
        // `keepsVersionsApart` takes a server it can't ask for an older one.
        // Here that would miss a version's place, so it has to know.
        let version = await JellyfinPlayback.hlsServerVersion(connection)
        guard let major = version.split(separator: ".").first.flatMap({ Int($0) }) else { throw JellyfinError.invalidResponse }
        guard major >= 12 else { return states }
        let item = try await connection.object("GET", "/Items/\(id)", query: ["Fields": "MediaSources"])
        guard let sources = item["MediaSources"] as? [[String: Any]] else { throw JellyfinError.invalidResponse }
        // A media source's ID is its version's item ID.
        let versions = try sources.map { source in
            guard let id = source["Id"] as? String else { throw JellyfinError.invalidResponse }
            return try JellyfinConnection.id(id)
        }
        var seen: Set<String> = [id]
        for version in versions where seen.insert(version).inserted {
            do {
                states.append(try await savedState(of: version))
            } catch let error as HTTPError where error.statusCode == 404 {
                // Not an item of its own, so it can't hold a place.
                continue
            }
        }
        return states
    }

    /// Clears the title's place in every version, and returns what was
    /// cleared. A failure part-way puts back what it had cleared.
    func clearPlaces(of id: String) async throws -> [JellyfinSavedState] {
        // Still on their way back from an earlier try: Undo needs them too.
        let owed = await JellyfinPutBacks.shared.take(id, for: connection)
        var placed: [JellyfinSavedState] = []
        do {
            placed = try await savedStates(of: id).filter { $0.positionTicks > 0 }
        } catch {
            await JellyfinPutBacks.shared.putBack(owed, of: id, for: connection)
            throw error
        }
        placed += owed.filter { state in !placed.contains { $0.itemID == state.itemID } }
        for (index, state) in placed.enumerated() {
            do {
                try await writeUserData(["PlaybackPositionTicks": 0], to: state.itemID)
            } catch {
                // The failed one too: its answer may be all that was lost.
                // Those still owed from before are among the rest.
                let rest = placed[(index + 1)...].filter(owed.contains)
                await JellyfinPutBacks.shared.putBack(placed[...index] + rest, of: id, for: connection)
                throw error
            }
        }
        return placed
    }

    /// Puts cleared places back. A version that has been played or marked
    /// since keeps what it has now.
    func restorePlaces(_ states: [JellyfinSavedState]) async throws {
        for state in states {
            let current = try await savedState(of: state.itemID)
            guard current.positionTicks == 0, current.played == state.played else { continue }
            try await writeUserData(["PlaybackPositionTicks": state.positionTicks], to: state.itemID)
        }
    }

    /// Takes back a watched mark: each version gets its own watched state,
    /// place, play count and last played date in one request, so a title is
    /// never left unwatched without its place. A version played again since
    /// keeps what it has now. Returns whether the title itself is watched
    /// afterwards.
    func restoreBeforeWatched(_ states: [JellyfinSavedState]) async throws -> Bool {
        var isWatched = false
        for (index, state) in states.enumerated() {
            let current = try await savedState(of: state.itemID)
            // The mark adds one play at most, so more means it was watched again.
            let isUntouched = current.played && current.positionTicks == 0
                && (current.playCount ?? 0) <= (state.playCount ?? 0) + 1
            if index == 0 { isWatched = isUntouched ? state.played : current.played }
            guard isUntouched else { continue }
            var body: [String: Any] = ["Played": state.played, "PlaybackPositionTicks": state.positionTicks]
            body["PlayCount"] = state.playCount
            body["LastPlayedDate"] = state.lastPlayedDate
            try await writeUserData(body, to: state.itemID)
        }
        return isWatched
    }

    private func savedState(of id: String) async throws -> JellyfinSavedState {
        let raw = try await connection.object("GET", "/UserItems/\(id)/UserData")
        // An answer without a place isn't one to clear or restore from.
        guard let ticks = raw["PlaybackPositionTicks"] as? NSNumber, let played = raw["Played"] as? Bool else {
            throw JellyfinError.invalidResponse
        }
        return JellyfinSavedState(
            itemID: id, positionTicks: ticks.int64Value, played: played,
            playCount: (raw["PlayCount"] as? NSNumber)?.intValue, lastPlayedDate: raw["LastPlayedDate"] as? String
        )
    }

    /// Jellyfin changes only the fields it's sent.
    private func writeUserData(_ body: [String: Any], to id: String) async throws {
        MetadataRequestPool.shared.noteUserDataWrite()
        defer { MetadataRequestPool.shared.noteUserDataWrite() }
        _ = try await connection.data("POST", "/UserItems/\(id)/UserData", body: body)
    }
}

/// The places the last few removals cleared, for Undo. In memory only, and
/// only ever put back for the sign-in that cleared them.
actor JellyfinClearedPlaces {
    static let shared = JellyfinClearedPlaces()

    private struct Removal {
        let contentID: String
        let auth: CapturedOrdinaryRequestAuth
        let states: [JellyfinSavedState]
    }

    private static let limit = 8
    private var removals: [Removal] = []

    func keep(_ states: [JellyfinSavedState], of contentID: String, auth: CapturedOrdinaryRequestAuth) {
        forget(contentID, auth: auth)
        removals.append(Removal(contentID: contentID, auth: auth, states: states))
        if removals.count > Self.limit { removals.removeFirst() }
    }

    func states(of contentID: String, auth: CapturedOrdinaryRequestAuth) -> [JellyfinSavedState]? {
        removals.first { $0.contentID == contentID && $0.auth.isSameSignIn(as: auth) }?.states
    }

    func forget(_ contentID: String, auth: CapturedOrdinaryRequestAuth) {
        removals.removeAll { $0.contentID == contentID && $0.auth.isSameSignIn(as: auth) }
    }
}

/// Puts places back after a removal that failed part-way. It tries at once,
/// then for a few minutes more, as the outage that stopped the removal can
/// stop this too. In memory only.
actor JellyfinPutBacks {
    static let shared = JellyfinPutBacks()

    private struct Job {
        let id = UUID()
        var states: [JellyfinSavedState]
        var later: Task<Void, Never>?
    }

    private let waits: [Duration]
    private var jobs: [String: Job] = [:]

    init(waits: [Duration] = [.seconds(2), .seconds(10), .seconds(30), .seconds(60), .seconds(120)]) {
        self.waits = waits
    }

    /// The places belong to the user they were cleared for, whoever Vivid is
    /// showing by now, so they go out with that sign-in's own token even
    /// after a switch, and aren't cut short with the request that failed.
    func putBack(_ states: [JellyfinSavedState], of title: String, for connection: JellyfinConnection) async {
        guard !states.isEmpty else { return }
        let adapter = JellyfinAdapter(connection: JellyfinConnection(
            serverURL: connection.serverURL, token: connection.token, userID: connection.userID,
            identity: nil, sessionOverride: connection.sessionOverride
        ))
        let key = Self.key(title, connection)
        let job = Job(states: states)
        jobs[key] = job
        await Task { await self.tryOnce(key, job.id, adapter) }.value
        guard jobs[key]?.id == job.id else { return }
        let waits = waits
        jobs[key]?.later = Task {
            for wait in waits {
                guard (try? await Task.sleep(for: wait)) != nil else { return }
                await self.tryOnce(key, job.id, adapter)
            }
            self.end(key, job.id)
        }
    }

    /// Stops putting a title's places back and hands over those still owed.
    func take(_ title: String, for connection: JellyfinConnection) -> [JellyfinSavedState] {
        guard let job = jobs.removeValue(forKey: Self.key(title, connection)) else { return [] }
        job.later?.cancel()
        return job.states
    }

    private func tryOnce(_ key: String, _ id: UUID, _ adapter: JellyfinAdapter) async {
        for state in jobs[key]?.states ?? [] {
            guard jobs[key]?.id == id else { return }
            guard (try? await adapter.restorePlaces([state])) != nil, jobs[key]?.id == id else { continue }
            jobs[key]?.states.removeAll { $0 == state }
        }
        if jobs[key]?.states.isEmpty == true { end(key, id) }
    }

    private func end(_ key: String, _ id: UUID) {
        if jobs[key]?.id == id { jobs[key] = nil }
    }

    private static func key(_ title: String, _ connection: JellyfinConnection) -> String {
        [connection.serverURL, connection.userID ?? "", title].joined(separator: "|")
    }
}
