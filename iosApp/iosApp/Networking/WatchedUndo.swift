#if os(iOS)
import Foundation

/// What a server holds about one title, or one version of it, for Undo after
/// Mark as Watched.
struct SavedWatchState: Sendable, Equatable {
    let itemID: String
    /// In seconds.
    var position: Double = 0
    var duration: Double = 0
    var played = false
    var playCount: Int?
    /// When it last changed, as the server wrote it.
    var changedAt: String?

    /// How a mark leaves a title: watched, with no place.
    var isFinished: Bool { played && position <= 0 }
    /// Neither watched nor started.
    var isUntouched: Bool { !played && position <= 0 }

    /// Whether nothing has happened to it since `earlier` was read. Servers
    /// can round the date they store, so a second either way is the same.
    func isSame(as earlier: Self) -> Bool {
        guard played == earlier.played, (position > 0) == (earlier.position > 0), abs(position - earlier.position) < 1,
              playCount == earlier.playCount else { return false }
        guard changedAt != earlier.changedAt else { return true }
        guard let now = changedAt.flatMap(CalendarStore.serverDate),
              let then = earlier.changedAt.flatMap(CalendarStore.serverDate) else { return false }
        return abs(now.timeIntervalSince(then)) <= 1
    }
}

/// A film or episode just marked watched: how it was before, for Undo to put
/// back, and how the mark left it, to tell whether it has been played since.
/// The title itself comes first in both, then any versions Jellyfin keeps apart.
struct WatchedUndo: Sendable {
    let contentId: String
    let auth: CapturedOrdinaryRequestAuth
    let before: [SavedWatchState]
    let marked: [SavedWatchState]

    /// Nil when Undo couldn't put the title back as it was. `before` was read
    /// while the mark was on its way, so one that already says watched can
    /// have been read after it, and the old place isn't known.
    init?(contentId: String, auth: CapturedOrdinaryRequestAuth, before: [SavedWatchState], marked: [SavedWatchState]) {
        guard !before.isEmpty, before.allSatisfy({ !$0.isFinished }), marked.first?.isFinished == true,
              before.map(\.itemID) == marked.map(\.itemID) else { return nil }
        self.contentId = contentId
        self.auth = auth
        self.before = before
        self.marked = marked
    }
}

extension VividAPI {
    // MARK: Mark as Watched

    /// The title's saved state now, or nil when any of it can't be read.
    /// `justChanged` is for a read that follows a mark or its Undo.
    func watchState(of contentId: String, justChanged: Bool, expectedAuth: CapturedOrdinaryRequestAuth) async -> [SavedWatchState]? {
        do {
            switch MediaServerProvider.forServerID(expectedAuth.account.serverId) {
            case .jellyfin:
                let connection = try await JellyfinConnection.current(matching: expectedAuth)
                return try await JellyfinAdapter(connection: connection).savedStates(of: contentId)
            case .emby:
                let connection = try await EmbyConnection.current(matching: expectedAuth)
                return [try await EmbyAdapter(connection: connection).savedState(of: contentId)]
            case .silo:
                return [try await siloState(of: contentId, justChanged: justChanged, expectedAuth: expectedAuth)]
            }
        } catch {
            return nil
        }
    }

    /// Takes back a watched mark and puts back the place it cleared. A title
    /// played or marked again since, on any device, keeps what it has.
    /// Safe to ask again after a failure. Returns whether the title is
    /// watched afterwards. A tracker that already has the watch keeps it.
    func undoWatched(_ undo: WatchedUndo) async throws -> Bool {
        let auth = try await current(undo.auth)
        if MediaServerProvider.forServerID(auth.account.serverId) == .jellyfin {
            let connection = try await JellyfinConnection.current(matching: auth)
            let isWatched = try await JellyfinAdapter(connection: connection).restore(undo)
            WatchedMarkChange.post(contentId: undo.contentId, played: isWatched, auth: auth)
            #if os(iOS)
            await DownloadManager.shared.noteWatchedStateChanged()
            #endif
            return isWatched
        }
        guard let before = undo.before.first, let marked = undo.marked.first else { throw HTTPError.invalidResponse }
        let now = try await readState(of: undo.contentId, expectedAuth: auth)
        // Unwatched with no place is this Undo's own earlier try.
        guard now.isSame(as: marked) || now.isUntouched else {
            WatchedMarkChange.post(contentId: undo.contentId, played: now.played, auth: auth)
            return now.played
        }
        if now.played, !before.played {
            try await setWatched(contentId: undo.contentId, played: false, expectedAuth: auth)
        }
        if before.position > 0 { try await putBack(before, expectedAuth: auth) }
        return before.played
    }

    /// Marking the title unwatched has cleared its place by now, so a failure
    /// is asked again, twice, before it counts. The title is read before each
    /// try: it can have been played meanwhile, or the answer can be all that
    /// was lost.
    private func putBack(_ place: SavedWatchState, expectedAuth: CapturedOrdinaryRequestAuth) async throws {
        var waits = [Duration.milliseconds(500), .milliseconds(1_500)]
        while true {
            do {
                let now = try await readState(of: place.itemID, expectedAuth: expectedAuth)
                guard now.position <= 0, now.played == place.played else { return }
                let item = SyncProgressItem(mediaItemId: place.itemID, position: place.position, duration: place.duration,
                                            forceOverwrite: true)
                // Each title is answered for itself, so a refused one still replies 200.
                let reply: SyncProgressResultsResponse = try await http.post(
                    "/api/v1/sync/progress", body: SyncProgressRequest(items: [item]), expectedAuth: expectedAuth
                )
                guard reply.results.first?.status == "ok" else { throw HTTPError.invalidResponse }
                return
            } catch {
                guard !waits.isEmpty,
                      await tokenStore.currentOrdinaryRequestAuth(matchingIdentityOf: expectedAuth) != nil else { throw error }
                try await Task.sleep(for: waits.removeFirst())
            }
        }
    }

    private func readState(of contentId: String, expectedAuth: CapturedOrdinaryRequestAuth) async throws -> SavedWatchState {
        guard let state = await watchState(of: contentId, justChanged: true, expectedAuth: expectedAuth)?.first else {
            throw HTTPError.invalidResponse
        }
        return state
    }

    // MARK: Silo

    private struct SiloProgressPage: Decodable, Sendable {
        struct Entry: Decodable, Sendable {
            let mediaItemId: String
            let positionSeconds: Double?
            let durationSeconds: Double?
            let completed: Bool?
            let updatedAt: String?
        }

        struct Page: Decodable, Sendable {
            let hasMore: Bool?
        }

        let items: [Entry]?
        /// The same list from a v1 server.
        let progress: [Entry]?
        let page: Page?

        var entries: [Entry] { items ?? progress ?? [] }
        func endsList(at limit: Int) -> Bool { !(page?.hasMore ?? (entries.count >= limit)) }
    }

    private static let siloPageLimit = 200

    /// Silo has no light read for one title, so its lists of what changed
    /// last are read: every title, and only those part-watched, which reach
    /// further back. A title in neither has no place. It's taken as unwatched,
    /// and if that's wrong, the mark changed nothing and gets no Undo, as the
    /// title won't be among the last changes after it either. A title that
    /// just changed is among them, or was cleared.
    private func siloState(of contentId: String, justChanged: Bool,
                           expectedAuth: CapturedOrdinaryRequestAuth) async throws -> SavedWatchState {
        async let latest: SiloProgressPage = siloProgress([:], expectedAuth)
        async let started: SiloProgressPage = siloProgress(["status": "in_progress"], expectedAuth)
        let (all, inProgress) = try await (latest, started)
        let entry = all.entries.first { $0.mediaItemId == contentId }
            ?? inProgress.entries.first { $0.mediaItemId == contentId }
        guard let entry else {
            let isKnown = justChanged || all.endsList(at: Self.siloPageLimit) || inProgress.endsList(at: Self.siloPageLimit)
            guard isKnown else { throw HTTPError.invalidResponse }
            return SavedWatchState(itemID: contentId)
        }
        return SavedWatchState(itemID: contentId, position: entry.positionSeconds ?? 0, duration: entry.durationSeconds ?? 0,
                               played: entry.completed ?? false, changedAt: entry.updatedAt)
    }

    private func siloProgress(_ query: [String: String], _ auth: CapturedOrdinaryRequestAuth) async throws -> SiloProgressPage {
        try await http.get(
            "/api/v1/progress", query: query.merging(["limit": String(Self.siloPageLimit)]) { old, _ in old }, expectedAuth: auth
        )
    }

    // MARK: Remove from Continue Watching

    /// Shows a removed card again. `nextUp` is for a card that left through
    /// `dismissNextUpItem`. An episode brings its show back, as removing it
    /// took the show off. Asking twice changes nothing more.
    func undoDismissal(contentId: String, nextUp: Bool, expectedAuth: CapturedOrdinaryRequestAuth) async throws {
        let surface = nextUp ? "next_up" : "continue_watching"
        try await http.delete("/api/v1/home/dismissals/\(surface)/\(contentId)", expectedAuth: try await current(expectedAuth))
    }

    /// The sign-in as it is now, with any newer access token.
    private func current(_ expected: CapturedOrdinaryRequestAuth) async throws -> CapturedOrdinaryRequestAuth {
        guard let auth = await tokenStore.currentOrdinaryRequestAuth(matchingIdentityOf: expected) else {
            throw HTTPError.requestIdentityChanged
        }
        return auth
    }
}

extension EmbyAdapter {
    func savedState(of rawID: String) async throws -> SavedWatchState {
        let raw = try await connection.object("GET", "/Users/\(userID)/Items/\(EmbyConnection.id(rawID))")
        // An answer without a place isn't one to put back from.
        guard let user = raw["UserData"] as? [String: Any], let played = user["Played"] as? Bool else { throw EmbyError.invalidResponse }
        let ticks = (user["PlaybackPositionTicks"] as? NSNumber)?.doubleValue ?? 0
        return SavedWatchState(
            itemID: rawID, position: ticks / 10_000_000,
            duration: ((raw["RunTimeTicks"] as? NSNumber)?.doubleValue ?? 0) / 10_000_000,
            played: played, playCount: (user["PlayCount"] as? NSNumber)?.intValue, changedAt: user["LastPlayedDate"] as? String
        )
    }
}

extension JellyfinAdapter {
    /// The saved state of a title, then of each other version where versions
    /// keep their own, which Jellyfin does from 12. A mark covers them all.
    func savedStates(of rawID: String) async throws -> [SavedWatchState] {
        let id = try JellyfinConnection.id(rawID)
        async let title = savedState(of: id)
        // A server that won't say which it is could have versions to miss.
        let version = await JellyfinPlayback.hlsServerVersion(connection)
        guard let major = version.split(separator: ".").first.flatMap({ Int($0) }) else { throw JellyfinError.invalidResponse }
        guard major >= 12 else { return [try await title] }
        let item = try await connection.object("GET", "/Items/\(id)", query: ["Fields": "MediaSources"])
        guard let sources = item["MediaSources"] as? [[String: Any]] else { throw JellyfinError.invalidResponse }
        var states = [try await title]
        var seen: Set<String> = [id]
        for source in sources {
            // A media source's ID is its version's item ID.
            guard let raw = source["Id"] as? String else { throw JellyfinError.invalidResponse }
            let version = try JellyfinConnection.id(raw)
            guard seen.insert(version).inserted else { continue }
            do {
                states.append(try await savedState(of: version))
            } catch let error as HTTPError where error.statusCode == 404 {
                // Not an item of its own, so it can't hold a place.
                continue
            }
        }
        return states
    }

    /// Each version gets its own watched state, place, play count and last
    /// played date back in one request, so a title is never left unwatched
    /// without its place. They're all read before anything is changed, and
    /// one played again since keeps what it has. Returns whether the title
    /// itself is watched afterwards.
    func restore(_ undo: WatchedUndo) async throws -> Bool {
        var untouched: [SavedWatchState] = []
        var isWatched = false
        for (before, marked) in zip(undo.before, undo.marked) {
            let now = try await savedState(of: before.itemID)
            // Unwatched with no place is this Undo's own earlier try.
            let isUnchanged = now.isSame(as: marked) || (now.isUntouched && !before.played)
            if isUnchanged { untouched.append(before) }
            if before.itemID == undo.before.first?.itemID { isWatched = isUnchanged ? before.played : now.played }
        }
        for state in untouched {
            var body: [String: Any] = [
                "Played": state.played, "PlaybackPositionTicks": Int64((state.position * 10_000_000).rounded()),
            ]
            body["PlayCount"] = state.playCount
            body["LastPlayedDate"] = state.changedAt
            MetadataRequestPool.shared.noteUserDataWrite()
            defer { MetadataRequestPool.shared.noteUserDataWrite() }
            // Jellyfin changes only the fields it's sent.
            _ = try await connection.data("POST", "/UserItems/\(state.itemID)/UserData", body: body)
        }
        return isWatched
    }

    private func savedState(of id: String) async throws -> SavedWatchState {
        let raw = try await connection.object("GET", "/UserItems/\(id)/UserData")
        guard let ticks = raw["PlaybackPositionTicks"] as? NSNumber, let played = raw["Played"] as? Bool else {
            throw JellyfinError.invalidResponse
        }
        return SavedWatchState(
            itemID: id, position: ticks.doubleValue / 10_000_000, played: played,
            playCount: (raw["PlayCount"] as? NSNumber)?.intValue, changedAt: raw["LastPlayedDate"] as? String
        )
    }
}
#endif
