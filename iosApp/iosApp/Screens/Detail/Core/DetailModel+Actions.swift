import Foundation

/// The detail page's actions: Favourite, Watchlist and Watched, completed
/// playback, and dropping cached responses a change made stale.
extension ItemDetailViewModel {
    // MARK: - Favourite and Watchlist

    func toggleFavorite() async {
        guard let detail else { return }
        let contentId = detail.contentId
        localChangeTurn += 1
        isFavorite.toggle()
        storeUserState(for: contentId)
        do {
            if isFavorite {
                try await VividAPI.shared.putVoid("/api/v1/favorites/\(contentId)")
            } else {
                try await VividAPI.shared.delete("/api/v1/favorites/\(contentId)")
            }
            dropStaleCacheEntries(contentId: contentId)
        } catch {
            isFavorite.toggle()
            storeUserState(for: contentId)
        }
    }

    func toggleWatchlist() async {
        guard let detail else { return }
        let contentId = detail.contentId
        localChangeTurn += 1
        inWatchlist.toggle()
        storeUserState(for: contentId)
        do {
            if inWatchlist {
                try await VividAPI.shared.putVoid("/api/v1/watchlist/\(contentId)")
            } else {
                try await VividAPI.shared.delete("/api/v1/watchlist/\(contentId)")
            }
            dropStaleCacheEntries(contentId: contentId)
        } catch {
            inWatchlist.toggle()
            storeUserState(for: contentId)
        }
    }

    /// Keeps the shown pair where cards read it.
    func storeUserState(for contentId: String) {
        ResponseCache.shared.set(UserItemState(isFavorite: isFavorite, inWatchlist: inWatchlist),
                                 for: CacheKey.itemUserState(contentId))
    }

    // MARK: - Watched

    func toggleWatched() async {
        guard let detail else { return }
        _ = await writeWatched(contentId: detail.contentId, played: !isWatched)
    }

    func toggleSelectedSeasonWatched() async {
        guard let season = selectedSeason else { return }
        _ = await writeWatched(contentId: season.contentId, played: season.userData?.played != true)
    }

    /// Marks the series watched, or unwatched when every season already is.
    func toggleSeriesWatched() async {
        guard let seriesId = detail?.seriesId ?? seriesIdInUse else { return }
        let everySeasonPlayed = !seasons.isEmpty && seasons.allSatisfy { $0.userData?.played == true }
        _ = await writeWatched(contentId: seriesId, played: !everySeasonPlayed)
    }

    func setSeasonWatched(contentId: String, played: Bool) async -> Bool {
        guard seasons.contains(where: { $0.contentId == contentId }) else { return false }
        return await writeWatched(contentId: contentId, played: played)
    }

    func setEpisodeWatched(contentId: String, played: Bool) async -> Bool {
        await writeWatched(contentId: contentId, played: played)
    }

    /// Marks a title, season or series watched or unwatched. The page
    /// updates at once and rolls back if the server refuses. One write runs
    /// at a time; another started meanwhile returns false and changes
    /// nothing.
    private func writeWatched(contentId target: String, played: Bool) async -> Bool {
        guard !isWatchedWritePending else { return false }
        let refreshHome = StartupContentPrefetcher.homeRefreshAfterPlaybackWrite()
        // The write drops any episode request still out, so a page from
        // before it can't undo it. A rail that was empty and waiting for
        // that request is reloaded once the write ends.
        let waitingSeasonNumber = isLoadingEpisodes ? (selectedSeason?.seasonNumber ?? detail?.seasonNumber) : nil
        let interruptedList = initialSeasonList
        initialSeasonList = nil
        localChangeTurn += 1
        watchedWriteTurn += 1
        episodeTurn += 1
        let writeEpisodeTurn = episodeTurn
        isLoadingEpisodes = false
        #if os(tvOS)
        cancelDeferredEpisodeFavoriteStateRefresh()
        #elseif os(iOS)
        stopEpisodePagePrefetch()
        #endif
        isWatchedWritePending = true

        let snapshotDetailId = detail?.contentId
        let snapshotUserData = detail?.userData
        let snapshotEpisodes = episodes
        let snapshotPages = episodesBySeason
        let snapshotSeasons = seasons
        let snapshotSelectedSeason = selectedSeason
        let snapshotIsWatched = isWatched

        let seriesWide = target == seriesIdInUse || target == detail?.seriesId
            || (detail?.type == "series" && detail?.contentId == target)
        let targetSeasonNumber: Int?
        if let season = seasons.first(where: { $0.contentId == target }) {
            targetSeasonNumber = season.seasonNumber
        } else if detail?.type == "season", detail?.contentId == target {
            targetSeasonNumber = detail?.seasonNumber
        } else {
            targetSeasonNumber = nil
        }

        // Episodes first, so other seasons can be recounted from them.
        let isInScope: (EpisodeListItem) -> Bool = { episode in
            seriesWide || episode.seasonNumber == targetSeasonNumber || episode.contentId == target
        }
        let markEpisodes: ([EpisodeListItem]) -> [EpisodeListItem] = { list in
            list.map { isInScope($0) ? Self.markedEpisode($0, played: played) : $0 }
        }
        let snapshotEdits = watchedEdits
        for episode in episodesBySeason.values.joined() where isInScope(episode) {
            watchedEdits[episode.contentId] = (watchedWriteTurn, played)
        }
        episodes = markEpisodes(episodes)
        episodesBySeason = episodesBySeason.mapValues(markEpisodes)

        let selectedId = selectedSeason?.contentId
        seasons = seasons.map { season in
            var updated = season
            if seriesWide || season.seasonNumber == targetSeasonNumber {
                updated.userData = SeasonUserData(played: played, episodeCount: season.episodeCount)
            } else {
                let rows = season.contentId == selectedId ? episodes : episodesBySeason[season.seasonNumber]
                if let rows, !rows.isEmpty, rows.count >= season.episodeCount {
                    let playedRows = rows.filter { $0.userData?.played == true }.count
                    var userData = SeasonUserData(played: playedRows == rows.count, episodeCount: rows.count)
                    userData.watchedCount = playedRows
                    userData.unplayedCount = rows.count - playedRows
                    updated.userData = userData
                }
            }
            return updated
        }
        if let selectedId, let updated = seasons.first(where: { $0.contentId == selectedId }) {
            selectedSeason = updated
        }

        let coversEpisode = detail?.type == "episode" && targetSeasonNumber != nil
            && detail?.seasonNumber == targetSeasonNumber
        pendingWriteCoversLeaf = false
        if target == detail?.contentId || seriesWide || coversEpisode {
            isWatched = played
            if let item = detail, Self.isLeaf(item) {
                detail?.userData = Self.markedUserData(item.userData, played: played)
                pendingWriteCoversLeaf = true
            }
        } else if detail?.type == "season", let season = selectedSeason,
                  season.seasonNumber == detail?.seasonNumber, !episodes.isEmpty,
                  episodes.count >= season.episodeCount {
            isWatched = season.userData?.played == true
        } else if detail?.type == "series", !seasons.isEmpty {
            isWatched = seasons.allSatisfy { $0.userData?.played == true }
        }

        // Read before the await: a later write can change it.
        let coversLeaf = pendingWriteCoversLeaf
        let succeeded: Bool
        do {
            let seriesId = seriesWide ? target : (targetSeasonNumber == nil ? nil : seriesIdInUse ?? detail?.seriesId)
            let change = ItemDetailRequests.WatchedTarget(
                contentId: target, seriesId: seriesId, seasonNumber: targetSeasonNumber
            )
            try await requests.setWatched(change, played)
            successfulWatchedTurn = watchedWriteTurn
            if coversLeaf { successfulLeafWatchedTurn = watchedWriteTurn }
            dropStaleCacheEntries(contentId: target, seriesId: seriesIdInUse, seasonNumber: targetSeasonNumber,
                                  changesWatched: true)
            refreshHome()
            succeeded = true
        } catch {
            watchedEdits = snapshotEdits
            if detail?.contentId == snapshotDetailId {
                if selectedSeason?.contentId == snapshotSelectedSeason?.contentId {
                    episodes = snapshotEpisodes
                    selectedSeason = snapshotSelectedSeason
                }
                episodesBySeason = snapshotPages
                seasons = snapshotSeasons
                isWatched = snapshotIsWatched
                // Only a write that changed the shown item restores it; a
                // failed write to another episode leaves its fresh progress.
                if coversLeaf, let item = detail, Self.isLeaf(item) {
                    if let fresh = catalogueDuringWrite, fresh.contentId == item.contentId {
                        detail?.userData = fresh.userData
                        isWatched = fresh.userData?.played ?? false
                    } else {
                        detail?.userData = snapshotUserData
                    }
                    // A metadata refresh may have cached the optimistic position.
                    ResponseCache.shared.remove(CacheKey.itemDetail(item.contentId))
                }
            }
            succeeded = false
        }
        catalogueDuringWrite = nil
        pendingWriteCoversLeaf = false
        isWatchedWritePending = false
        let reload = initialSeasonList ?? interruptedList
        initialSeasonList = nil

        if let reload, seasons.isEmpty || (reload.autoSelect && selectedSeason == nil),
           detail?.contentId == snapshotDetailId, let seriesId = seriesIdInUse {
            let autoSelect = reload.autoSelect && episodeTurn == writeEpisodeTurn
            await loadSeasonList(seriesId: seriesId, autoSelect: autoSelect, pooled: false)
            if !reload.autoSelect, detail?.contentId == snapshotDetailId, let number = detail?.seasonNumber {
                selectedSeason = seasons.first { $0.seasonNumber == number }
            }
        }
        if let waitingSeasonNumber, let seriesId = seriesIdInUse, episodeTurn == writeEpisodeTurn,
           detail?.contentId == snapshotDetailId, episodes.isEmpty,
           selectedSeason == nil || selectedSeason?.seasonNumber == waitingSeasonNumber {
            // Direct, so it can't join the dropped request if that is still
            // out and get the page from before the write.
            await loadEpisodes(seriesId: seriesId, seasonNumber: waitingSeasonNumber, fallbackSeasonNumber: nil, pooled: false)
        }
        #if os(tvOS)
        if !seasonsAwaitingWrite.isEmpty, detail?.contentId == snapshotDetailId, let seriesId = seriesIdInUse {
            let played = seasonsAwaitingWrite
            seasonsAwaitingWrite = []
            await refreshPlayedSeasons(seriesId: seriesId, seasonNumbers: played)
        }
        #endif
        return succeeded
    }

    /// Played, not in progress, back at the start.
    private nonisolated static func markedEpisode(_ episode: EpisodeListItem, played: Bool) -> EpisodeListItem {
        var marked = episode
        marked.userData = markedUserData(episode.userData, played: played)
        return marked
    }

    private nonisolated static func markedUserData(_ original: LeafItemUserData?, played: Bool) -> LeafItemUserData {
        var userData = original ?? LeafItemUserData(played: played)
        userData.played = played
        userData.isInProgress = false
        userData.positionSeconds = 0
        return userData
    }

    // MARK: - Completed playback

    /// Marks episodes the player finished as watched in every copy the page
    /// holds. Seasons and caches are left to the reload that follows.
    func applyCompletedPlayback(contentIds: Set<String>) {
        guard !contentIds.isEmpty else { return }
        let markCompleted: ([EpisodeListItem]) -> [EpisodeListItem] = { list in
            list.map { contentIds.contains($0.contentId) ? Self.markedEpisode($0, played: true) : $0 }
        }
        let updatedEpisodes = markCompleted(episodes)
        if updatedEpisodes != episodes { episodes = updatedEpisodes }
        let updatedPages = episodesBySeason.mapValues(markCompleted)
        if updatedPages != episodesBySeason { episodesBySeason = updatedPages }
    }

    /// The finished episodes the viewer hasn't marked unwatched since `turn`.
    func completionsStillStanding(_ contentIds: Set<String>, since turn: Int) -> Set<String> {
        contentIds.filter { id in
            guard let edit = watchedEdits[id] else { return true }
            return edit.played || edit.turn <= turn
        }
    }

    #if os(tvOS)
    /// Shows where the player got to as it closes, before the server is asked,
    /// so Resume pressed straight away doesn't start from the old position.
    /// Watched episodes are left alone. The server's page replaces this.
    func playbackDidClose(positions: [String: Double]) {
        playbackClosedTurn = watchedWriteTurn
        guard !positions.isEmpty else { return }
        let place: ([EpisodeListItem]) -> [EpisodeListItem] = { list in
            list.map { episode in
                guard let position = positions[episode.contentId], episode.userData?.played != true else { return episode }
                var placed = episode
                var userData = episode.userData ?? LeafItemUserData(played: false)
                userData.positionSeconds = position
                userData.isInProgress = LeafItemUserData.resumePosition(position, duration: userData.durationSeconds) != nil
                placed.userData = userData
                return placed
            }
        }
        let placedEpisodes = place(episodes)
        if placedEpisodes != episodes { episodes = placedEpisodes }
        let placedPages = episodesBySeason.mapValues(place)
        if placedPages != episodesBySeason { episodesBySeason = placedPages }
    }

    /// A page the server just sent, with the watched changes made after
    /// `turn`, which a slow server may not include yet.
    func keepingWatchedEdits(in page: [EpisodeListItem], since turn: Int) -> [EpisodeListItem] {
        page.map { episode in
            guard let edit = watchedEdits[episode.contentId], edit.turn > turn,
                  (episode.userData?.played ?? false) != edit.played else { return episode }
            return Self.markedEpisode(episode, played: edit.played)
        }
    }
    #endif

    // MARK: - Stale cache entries

    /// Drops the cached responses a change to a title made stale: the title,
    /// its series and season, and the lists that show it. What is on screen
    /// stays; the next visit fetches fresh.
    func dropStaleCacheEntries(contentId: String, seriesId: String? = nil, seasonNumber: Int? = nil,
                               changesWatched: Bool = false) {
        let cache = ResponseCache.shared
        cache.remove(CacheKey.itemDetail(contentId))
        if let series = seriesId ?? detail?.seriesId {
            cache.remove(CacheKey.itemDetail(series))
            cache.remove(CacheKey.itemSeasons(series))
            if let season = seasonNumber ?? detail?.seasonNumber {
                cache.remove(CacheKey.itemEpisodes(seriesId: series, seasonNumber: season))
            }
        }
        for key in [CacheKey.homeSections, CacheKey.recommendations, CacheKey.favorites, CacheKey.watchlist] {
            cache.remove(key)
        }
        #if os(tvOS)
        ItemDetailCache.shared.markStaleFamily(contentId: contentId, editedOn: self, changesWatched: changesWatched)
        #endif
    }
}
