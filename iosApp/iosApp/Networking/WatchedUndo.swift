#if os(iOS)
import Foundation
import Synchronization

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

    /// Whether nothing has happened to it since `earlier` was read, from the
    /// same place.
    func isSame(as earlier: Self) -> Bool {
        played == earlier.played && position == earlier.position && playCount == earlier.playCount
            && changedAt == earlier.changedAt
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
    /// around the time of the mark, so one that already says watched can have
    /// been read after it, and the old place isn't known. A mark finishes
    /// every version and adds one play at most: anything else in `marked` has
    /// been played since. `markedAt` is the server's time as it took the mark.
    /// A title that last changed well before that was finished on another
    /// device first, and Silo left it as it was. One that changed well after
    /// it was finished there since. The time comes in whole seconds.
    init?(contentId: String, auth: CapturedOrdinaryRequestAuth, before: [SavedWatchState], marked: [SavedWatchState],
          markedAt: Date? = nil) {
        guard !before.isEmpty, before.allSatisfy({ !$0.isFinished }), marked.allSatisfy(\.isFinished),
              before.map(\.itemID) == marked.map(\.itemID),
              zip(before, marked).allSatisfy({ ($1.playCount ?? 0) <= (($0.playCount ?? 0).addingReportingOverflow(1)).partialValue }),
              // Nothing plays for thirty years, and a server's ticks couldn't
              // say more.
              before.allSatisfy({ $0.position < 1_000_000_000 }) else { return nil }
        if let markedAt, let changed = marked.first?.changedAt.flatMap(CalendarStore.serverDate),
           !(-2...1).contains(markedAt.timeIntervalSince(changed)) { return nil }
        self.contentId = contentId
        self.auth = auth
        self.before = before
        self.marked = marked
    }
}

/// An Undo that failed after it had changed the title, which is left as
/// `state` says.
struct PartlyUndone: Error {
    let state: SavedWatchState
}

/// What an Undo on Silo or Emby has sent, over all its tries. Only then can a
/// title found unwatched with no place be its own work: the mark goes first
/// and the place after. Jellyfin takes both at once.
final class WatchedUndoTries: Sendable {
    private let written = Mutex(Set<String>())
    func hasWritten(_ itemID: String) -> Bool { written.withLock { $0.contains(itemID) } }

    /// Sends a change. One the server refused outright hasn't been made; one
    /// with no answer may have been.
    func send(_ itemID: String, isolation: isolated (any Actor)? = #isolation, _ change: () async throws -> Void) async throws {
        let isFirst = written.withLock { $0.insert(itemID).inserted }
        do {
            try await change()
        } catch {
            if isFirst, let status = (error as? HTTPError)?.statusCode, (400..<500).contains(status) {
                written.withLock { _ = $0.remove(itemID) }
            }
            throw error
        }
    }
}

extension VividAPI {
    // MARK: Mark as Watched

    /// When a title is read, which says what its absence from a list means.
    enum WatchStateMoment: Sendable {
        case beforeMark
        /// The read and the mark are both on their way.
        case besideMark
        /// After a mark or its Undo.
        case afterChange
    }

    /// The title's saved state now, or nil when any of it can't be read.
    func watchState(of contentId: String, _ moment: WatchStateMoment, expectedAuth: CapturedOrdinaryRequestAuth) async -> [SavedWatchState]? {
        do {
            switch MediaServerProvider.forServerID(expectedAuth.account.serverId) {
            case .jellyfin:
                let connection = try await JellyfinConnection.current(matching: expectedAuth)
                return try await JellyfinAdapter(connection: connection).savedStates(of: contentId)
            case .emby:
                let connection = try await EmbyConnection.current(matching: expectedAuth)
                return [try await EmbyAdapter(connection: connection).savedState(of: contentId)]
            case .silo:
                return [try await siloState(of: contentId, moment, expectedAuth: expectedAuth)]
            }
        } catch {
            return nil
        }
    }

    /// Takes back a watched mark and puts back the place it cleared. A title
    /// played or marked again since, on any device, keeps what it has.
    /// `tries` is the same for another go after one that failed. Returns the
    /// title's state afterwards. A tracker that already has the watch keeps it.
    ///
    /// No server takes a change only while a title is still as it was read,
    /// so a play that lands between a read and the write after it is lost.
    func undoWatched(_ undo: WatchedUndo, tries: WatchedUndoTries) async throws -> SavedWatchState {
        let auth = try await current(undo.auth)
        if MediaServerProvider.forServerID(auth.account.serverId) == .jellyfin {
            let connection = try await JellyfinConnection.current(matching: auth)
            do {
                let now = try await JellyfinAdapter(connection: connection).restore(undo)
                await noteUndone(now, contentId: undo.contentId, auth: auth)
                return now
            } catch let partly as PartlyUndone {
                await noteUndone(partly.state, contentId: undo.contentId, auth: auth)
                throw partly
            }
        }
        guard let before = undo.before.first, let marked = undo.marked.first else { throw HTTPError.invalidResponse }
        let now = try await readState(of: undo.contentId, expectedAuth: auth)
        guard now.isSame(as: marked) || (tries.hasWritten(undo.contentId) && now.isUntouched) else {
            WatchedMarkChange.post(contentId: undo.contentId, played: now.played, auth: auth)
            return now
        }
        if now.played, !before.played {
            try await tries.send(undo.contentId) { try await setWatched(contentId: undo.contentId, played: false, expectedAuth: auth) }
        } else {
            // An earlier try's answer can have been lost, so nobody has heard.
            WatchedMarkChange.post(contentId: undo.contentId, played: before.played, auth: auth)
        }
        guard before.position > 0 else { return before }
        do {
            let now = try await putBack(before, expectedAuth: auth)
            // Finished on another device meanwhile, which the cards have to hear.
            if now.played != before.played { WatchedMarkChange.post(contentId: undo.contentId, played: now.played, auth: auth) }
            return now
        } catch {
            throw PartlyUndone(state: SavedWatchState(itemID: undo.contentId, played: before.played))
        }
    }

    private func noteUndone(_ now: SavedWatchState, contentId: String, auth: CapturedOrdinaryRequestAuth) async {
        WatchedMarkChange.post(contentId: contentId, played: now.played, auth: auth)
        await DownloadManager.shared.noteWatchedStateChanged()
    }

    /// Marking the title unwatched has cleared its place by now, so a failure
    /// is asked again, twice, before it counts. The title is read before each
    /// try: it can have been played meanwhile, or the answer can be all that
    /// was lost.
    private func putBack(_ place: SavedWatchState, expectedAuth: CapturedOrdinaryRequestAuth) async throws -> SavedWatchState {
        var waits = [Duration.milliseconds(500), .milliseconds(1_500)]
        while true {
            do {
                let now = try await readState(of: place.itemID, expectedAuth: expectedAuth)
                guard now.position <= 0, now.played == place.played else { return now }
                let item = SyncProgressItem(mediaItemId: place.itemID, position: place.position, duration: place.duration,
                                            forceOverwrite: true)
                // Each title is answered for itself, so a refused one still replies 200.
                let reply: SyncProgressResultsResponse = try await http.post(
                    "/api/v1/sync/progress", body: SyncProgressRequest(items: [item]), expectedAuth: expectedAuth
                )
                guard reply.results.first?.status == "ok" else { throw HTTPError.invalidResponse }
                return place
            } catch {
                guard !waits.isEmpty,
                      await tokenStore.currentOrdinaryRequestAuth(matchingIdentityOf: expectedAuth) != nil else { throw error }
                try await Task.sleep(for: waits.removeFirst())
            }
        }
    }

    private func readState(of contentId: String, expectedAuth: CapturedOrdinaryRequestAuth) async throws -> SavedWatchState {
        guard let state = await watchState(of: contentId, .afterChange, expectedAuth: expectedAuth)?.first else {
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

        /// Anything else isn't a list, so it doesn't say a title isn't in it.
        func entries() throws -> [Entry] {
            guard let list = items ?? progress else { throw HTTPError.invalidResponse }
            return list
        }
        func endsList(at limit: Int) throws -> Bool {
            let list = try entries()
            return !(page?.hasMore ?? (list.count >= limit))
        }
    }

    private static let siloPageLimit = 200

    /// Silo has no light read for one title, so its lists of what changed
    /// last are read: every title, and only those part-watched, which reach
    /// further back. A title that just changed is among them, or was cleared.
    ///
    /// Before a mark, a title missing from a whole list has no place. If it
    /// was watched long ago after all, the mark changes nothing and gets no
    /// Undo, as the title won't be among the last changes after it either.
    /// Only the first list settles that beside a mark, which takes the title
    /// off the second one.
    private func siloState(of contentId: String, _ moment: WatchStateMoment,
                           expectedAuth: CapturedOrdinaryRequestAuth) async throws -> SavedWatchState {
        async let latest: SiloProgressPage = siloProgress([:], expectedAuth)
        async let started: SiloProgressPage = siloProgress(["status": "in_progress"], expectedAuth)
        let (all, inProgress) = try await (latest, started)
        let entry = try all.entries().first { $0.mediaItemId == contentId }
            ?? inProgress.entries().first { $0.mediaItemId == contentId }
        guard let entry else {
            let isKnown = switch moment {
            case .beforeMark: try all.endsList(at: Self.siloPageLimit) || inProgress.endsList(at: Self.siloPageLimit)
            case .besideMark: try all.endsList(at: Self.siloPageLimit)
            case .afterChange: true
            }
            guard isKnown else { throw HTTPError.invalidResponse }
            return SavedWatchState(itemID: contentId)
        }
        // One that isn't finished has a place, and this doesn't say where.
        guard entry.positionSeconds != nil || entry.completed == true else { throw HTTPError.invalidResponse }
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
    /// without its place. One played again since keeps what it has. Returns
    /// the title's own state afterwards.
    func restore(_ undo: WatchedUndo) async throws -> SavedWatchState {
        guard var title = undo.before.first else { throw JellyfinError.invalidResponse }
        for (index, (before, marked)) in zip(undo.before, undo.marked).enumerated() {
            do {
                let now = try await savedState(of: before.itemID)
                // Each goes back whole or not at all, so one that isn't as the
                // mark left it is already back, or has changed since.
                guard now.isSame(as: marked) else {
                    if index == 0 { title = now }
                    continue
                }
                var body: [String: Any] = [
                    "Played": before.played, "PlaybackPositionTicks": Int64((before.position * 10_000_000).rounded()),
                ]
                body["PlayCount"] = before.playCount
                body["LastPlayedDate"] = before.changedAt
                MetadataRequestPool.shared.noteUserDataWrite()
                defer { MetadataRequestPool.shared.noteUserDataWrite() }
                // Jellyfin changes only the fields it's sent.
                _ = try await connection.data("POST", "/UserItems/\(before.itemID)/UserData", body: body)
            } catch {
                // The title's own state is known by now, so it's heard about.
                throw index > 0 ? PartlyUndone(state: title) : error
            }
        }
        return title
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
