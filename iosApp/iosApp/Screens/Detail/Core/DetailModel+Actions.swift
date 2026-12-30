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
        let saved = isFavorite
        storeUserState(for: contentId)
        do {
            if saved {
                try await VividAPI.shared.putVoid("/api/v1/favorites/\(contentId)")
            } else {
                try await VividAPI.shared.delete("/api/v1/favorites/\(contentId)")
            }
            dropStaleCacheEntries(contentId: contentId)
            #if os(tvOS)
            ItemDetailCache.shared.titleChanges.send(.init(contentId: contentId, isFavorite: saved))
            #endif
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
        let saved = inWatchlist
        storeUserState(for: contentId)
        do {
            if saved {
                try await VividAPI.shared.putVoid("/api/v1/watchlist/\(contentId)")
            } else {
                try await VividAPI.shared.delete("/api/v1/watchlist/\(contentId)")
            }
            dropStaleCacheEntries(contentId: contentId)
            #if os(tvOS)
            ItemDetailCache.shared.titleChanges.send(.init(contentId: contentId, inWatchlist: saved))
            #endif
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

    /// Silo can take a film off the Watchlist once it's watched (see
    /// `CardWatchedMarks.checkWatchlist`), so the button follows.
    private func checkWatchlist(_ contentId: String) {
        guard MediaServerProvider.active == .silo else { return }
        let (turn, favorite, isListed) = (localChangeTurn, isFavorite, requests.isInWatchlist)
        Task { [weak self] in
            guard await CardWatchedMarks.shared.checkWatchlist(contentId: contentId, isFavorite: favorite, isListed: isListed),
                  let self, detail?.contentId == contentId, localChangeTurn == turn else { return }
            inWatchlist = false
        }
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
        #if os(iOS)
        // Newer than any mark made on a card, which a season's or a series'
        // can cover.
        let press = CardUndo.shared.press(target)
        #endif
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
        let snapshotSeasons = seasons
        let snapshotSelectedSeason = selectedSeason
        let snapshotIsWatched = isWatched
        let snapshotCarryOn = carryOn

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
        var before: [String: (episode: EpisodeListItem, change: LocalChange?)] = [:]
        for episode in Array(episodesBySeason.values.joined()) + episodes
        where isInScope(episode) && before[episode.contentId] == nil {
            before[episode.contentId] = (episode, localChanges[episode.contentId])
        }
        for id in before.keys { localChanges[id] = LocalChange(savedAt: nil, marksWatched: played) }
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
        let markedCarryOn = carryOn(marking: target, played: played, season: targetSeasonNumber, coversSeries: seriesWide)
        carryOn = markedCarryOn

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
            let savedAt = ContinuousClock.now
            watchedSavedAt = savedAt
            for id in before.keys {
                if localChanges[id]?.savedAt == nil { localChanges[id]?.savedAt = savedAt }
                localChanges[id]?.coversPendingWrite = false
            }
            dropStaleCacheEntries(contentId: target, seriesId: seriesIdInUse, seasonNumber: targetSeasonNumber,
                                  changesWatched: true)
            #if os(tvOS)
            ItemDetailCache.shared.titleChanges.send(.init(contentId: target, played: played))
            // Marking episodes or a season can finish the series, or undo that.
            if let detail, detail.type == "series", detail.contentId != target, !seasons.isEmpty {
                ItemDetailCache.shared.titleChanges.send(.init(contentId: detail.contentId, played: isWatched))
            }
            #endif
            refreshHome()
            if played, inWatchlist, detail?.type == "movie", target == detail?.contentId { checkWatchlist(target) }
            succeeded = true
        } catch {
            #if os(iOS)
            CardUndo.shared.failed(press)
            #endif
            // Only what this write changed goes back, so pages read meanwhile
            // and a player that closed meanwhile keep their newer state.
            let undone = before.filter { localChanges[$0.key]?.savedAt == nil }
            for (id, old) in undone { localChanges[id] = old.change }
            for id in before.keys { localChanges[id]?.coversPendingWrite = false }
            let restore: ([EpisodeListItem]) -> [EpisodeListItem] = { list in
                list.map { episode in
                    guard let old = before[episode.contentId] else { return episode }
                    var restored = episode
                    if undone[episode.contentId] != nil {
                        restored.userData = old.episode.userData
                    } else {
                        // It played meanwhile: its new position stays.
                        restored.userData?.played = old.episode.userData?.played ?? false
                    }
                    return restored
                }
            }
            if detail?.contentId == snapshotDetailId {
                if selectedSeason?.contentId == snapshotSelectedSeason?.contentId {
                    selectedSeason = snapshotSelectedSeason
                }
                episodes = restore(episodes)
                episodesBySeason = episodesBySeason.mapValues(restore)
                seasons = snapshotSeasons
                // Unless a player that closed meanwhile moved it on.
                if carryOn == markedCarryOn { carryOn = snapshotCarryOn }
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
        return succeeded
    }

    /// What Play carries on with after a watched change here. Marking the
    /// episode on offer moves to the next one. Marking its season or the whole
    /// series leaves nothing to go by, and neither does taking back the
    /// episode it follows.
    private func carryOn(marking target: String, played: Bool, season: Int?, coversSeries: Bool) -> SeriesCarryOn? {
        guard let carryOn, !coversSeries, season != carryOn.season else { return nil }
        if target == carryOn.episodeId {
            guard played else { return carryOn }
            return carryOn.next(in: episodesBySeason, seasons: seasons, intoNextSeason: !requests.listsLeaveEpisodesOut())
        }
        guard !played, let after = carryOn.after else { return carryOn }
        let isTakenBack = target == after || (season != nil && listedEpisode(after)?.seasonNumber == season)
        return isTakenBack ? nil : carryOn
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
        // From the lists as they are now, past every one that finished.
        while let finished = carryOn, contentIds.contains(finished.episodeId) {
            carryOn = finished.next(in: episodesBySeason, seasons: seasons,
                                    intoNextSeason: !requests.listsLeaveEpisodesOut())
        }
    }

    /// The finished episodes with no newer change here, other than being
    /// marked watched. Each comes with the time it finished.
    func completionsStillStanding(_ completions: [String: ContinuousClock.Instant]) -> Set<String> {
        Set(completions.filter { id, finishedAt in
            guard let change = localChanges[id], !change.marksWatched else { return true }
            return change.savedAt.map { $0 <= finishedAt } ?? false
        }.keys)
    }

    #if os(tvOS)
    /// Shows where the player got to as it closes, before the server is asked,
    /// so Resume pressed straight away doesn't start from the old position.
    /// An episode already watched stays watched, as in a rewatch. A read that
    /// starts later replaces this.
    func playbackDidClose(positions: [String: Double]) {
        guard !positions.isEmpty else { return }
        let closedAt = ContinuousClock.now
        for episode in episodesBySeason.values.joined() where positions[episode.contentId] != nil {
            localChanges[episode.contentId] = LocalChange(
                savedAt: closedAt, marksWatched: false,
                coversPendingWrite: localChanges[episode.contentId]?.awaitsServer == true
            )
        }
        let place: ([EpisodeListItem]) -> [EpisodeListItem] = { list in
            list.map { episode in
                guard let position = positions[episode.contentId] else { return episode }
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
    #endif

    // MARK: - Stale cache entries

    /// Drops the cached responses a change to a title made stale: the title,
    /// its series and season, and the lists that show it. What is on screen
    /// stays; the next visit fetches fresh.
    func dropStaleCacheEntries(contentId: String, seriesId: String? = nil, seasonNumber: Int? = nil,
                               changesWatched: Bool = false) {
        let cache = ResponseCache.shared
        cache.remove(CacheKey.itemDetail(contentId))
        if changesWatched { cache.remove(CacheKey.itemStartedVersion(contentId)) }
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
