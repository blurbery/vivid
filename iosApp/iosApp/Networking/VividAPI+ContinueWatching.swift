import Foundation

/// The ways back from a card's Remove from Continue Watching and Mark as
/// Watched. Each is sent only for the sign-in and profile that made the
/// change, while they're still the ones in use.
extension VividAPI {
    // MARK: Remove from Continue Watching

    func clearJellyfinPlaces(contentId: String, expectedAuth: CapturedOrdinaryRequestAuth) async throws {
        let connection = try await JellyfinConnection.current(matching: expectedAuth)
        let cleared = try await JellyfinAdapter(connection: connection).clearPlaces(of: contentId)
        await JellyfinClearedPlaces.shared.keep(cleared, of: contentId, auth: expectedAuth)
        await dropPages(of: cleared)
    }

    /// Another version's page can be the one that's kept.
    private func dropPages(of states: [JellyfinSavedState]) async {
        let ids = states.map(\.itemID)
        await MainActor.run {
            for id in ids { CardWatchedMark.dropPagesShowingPlace(contentId: id, seriesId: nil) }
        }
    }

    /// Shows a removed card again. `nextUp` is for a card that left through
    /// `dismissNextUpItem`. On Silo and Emby an episode brings its show back,
    /// as removing it took the show off. Asking twice changes nothing more.
    func undoDismissal(contentId: String, nextUp: Bool, expectedAuth: CapturedOrdinaryRequestAuth) async throws {
        let auth = try await current(expectedAuth)
        guard MediaServerProvider.forServerID(auth.account.serverId) == .jellyfin else {
            let surface = nextUp ? "next_up" : "continue_watching"
            return try await http.delete("/api/v1/home/dismissals/\(surface)/\(contentId)", expectedAuth: auth)
        }
        guard let states = await JellyfinClearedPlaces.shared.states(of: contentId, auth: auth) else {
            throw HTTPError.invalidResponse
        }
        let connection = try await JellyfinConnection.current(matching: auth)
        try await JellyfinAdapter(connection: connection).restorePlaces(states)
        await dropPages(of: states)
        await JellyfinClearedPlaces.shared.forget(contentId, auth: auth)
    }

    // MARK: Mark as Watched

    /// What the server holds for a film or episode about to be marked
    /// watched, for `undoWatched`. Nil when any of it can't be read: the mark
    /// can still go ahead, without an Undo that might put back a wrong place.
    func stateBeforeWatched(contentId: String, expectedAuth: CapturedOrdinaryRequestAuth) async -> StateBeforeWatched? {
        do {
            switch MediaServerProvider.forServerID(expectedAuth.account.serverId) {
            case .jellyfin:
                let connection = try await JellyfinConnection.current(matching: expectedAuth)
                let states = try await JellyfinAdapter(connection: connection).savedStates(of: contentId)
                return StateBeforeWatched(contentId: contentId, auth: expectedAuth, saved: .jellyfin(states))
            case .emby:
                let place = try await place(of: contentId, expectedAuth: expectedAuth)
                return StateBeforeWatched(contentId: contentId, auth: expectedAuth, saved: .place(place))
            case .silo:
                // Silo can take a watched film off the Watchlist by itself.
                async let onWatchlist = isInWatchlist(contentId: contentId, expectedAuth: expectedAuth)
                var place = try await place(of: contentId, expectedAuth: expectedAuth)
                place.wasOnWatchlist = try await onWatchlist
                return StateBeforeWatched(contentId: contentId, auth: expectedAuth, saved: .place(place))
            }
        } catch {
            return nil
        }
    }

    /// Takes back a watched mark and puts back the place it cleared. A title
    /// that has been played again since, on any device, keeps its new place.
    /// Safe to ask again after a failure. A tracker that already has the watch keeps it.
    func undoWatched(_ before: StateBeforeWatched) async throws {
        let auth = try await current(before.auth)
        switch before.saved {
        case .jellyfin(let states):
            let connection = try await JellyfinConnection.current(matching: auth)
            let isWatched = try await JellyfinAdapter(connection: connection).restoreBeforeWatched(states)
            await dropPages(of: states)
            WatchedMarkChange.post(contentId: before.contentId, played: isWatched, auth: auth)
            #if os(iOS)
            await DownloadManager.shared.noteWatchedStateChanged()
            #endif
        case .place(let place):
            let now = try await self.place(of: before.contentId, expectedAuth: auth)
            // A place there now was made since, or is this one back already.
            if now.position <= 0 {
                if now.played, !place.played {
                    try await setWatched(contentId: before.contentId, played: false, expectedAuth: auth)
                }
                if place.position > 0 {
                    try await putBack(place, contentId: before.contentId, expectedAuth: auth)
                }
            }
            if place.wasOnWatchlist, try await !isInWatchlist(contentId: before.contentId, expectedAuth: auth) {
                try await toggleWatchlist(contentId: before.contentId, isInWatchlist: true, expectedAuth: auth)
            }
        }
    }

    private func place(of contentId: String, expectedAuth: CapturedOrdinaryRequestAuth) async throws -> StateBeforeWatched.Place {
        let detail = try await itemDetail(contentId: contentId, expectedAuth: expectedAuth)
        // Taking back a whole series' mark would unwatch episodes seen before it.
        guard VividMediaType.isDirectlyPlayable(detail.type) else { throw HTTPError.invalidResponse }
        guard let state = detail.userData else {
            // Silo sends nothing for a title that has never been started.
            guard MediaServerProvider.forServerID(expectedAuth.account.serverId) == .silo else { throw HTTPError.invalidResponse }
            return StateBeforeWatched.Place(position: 0, duration: 0, played: false)
        }
        return StateBeforeWatched.Place(
            position: state.positionSeconds ?? 0, duration: state.durationSeconds ?? 0, played: state.played
        )
    }

    /// Marking the title unwatched has cleared its place by now, so a
    /// failure is asked again, twice, before it counts. The title is read
    /// first: the lost answer can be all that failed, and by then it may have
    /// been played further.
    private func putBack(_ place: StateBeforeWatched.Place, contentId: String,
                         expectedAuth: CapturedOrdinaryRequestAuth) async throws {
        var waits = [Duration.milliseconds(500), .milliseconds(1_500)]
        var hasTried = false
        while true {
            do {
                if hasTried, try await self.place(of: contentId, expectedAuth: expectedAuth).position > 0 { return }
                hasTried = true
                return try await write(place, contentId: contentId, expectedAuth: expectedAuth)
            } catch {
                guard !waits.isEmpty,
                      await tokenStore.currentOrdinaryRequestAuth(matchingIdentityOf: expectedAuth) != nil else { throw error }
                try await Task.sleep(for: waits.removeFirst())
            }
        }
    }

    private func write(_ place: StateBeforeWatched.Place, contentId: String,
                       expectedAuth: CapturedOrdinaryRequestAuth) async throws {
        let item = SyncProgressItem(mediaItemId: contentId, position: place.position, duration: place.duration,
                                    forceOverwrite: true)
        // Each title is answered for itself, so a refused one still replies 200.
        let reply: SyncProgressResultsResponse = try await http.post(
            "/api/v1/sync/progress", body: SyncProgressRequest(items: [item]), expectedAuth: expectedAuth
        )
        guard reply.results.first?.status == "ok" else { throw HTTPError.invalidResponse }
    }

    /// The sign-in as it is now, with any newer access token.
    private func current(_ expected: CapturedOrdinaryRequestAuth) async throws -> CapturedOrdinaryRequestAuth {
        guard let auth = await tokenStore.currentOrdinaryRequestAuth(matchingIdentityOf: expected) else {
            throw HTTPError.requestIdentityChanged
        }
        return auth
    }
}

/// A film's or episode's saved state from just before it was marked watched.
struct StateBeforeWatched: Sendable {
    struct Place: Sendable, Equatable {
        let position: Double
        let duration: Double
        let played: Bool
        /// Only read on Silo.
        var wasOnWatchlist = false
    }

    enum Saved: Sendable {
        /// Silo's and Emby's one place for the title.
        case place(Place)
        case jellyfin([JellyfinSavedState])
    }

    let contentId: String
    let auth: CapturedOrdinaryRequestAuth
    let saved: Saved
}
