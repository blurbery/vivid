import Foundation

/// Seasons and episode pages: which season opens first, season selection,
/// episode requests, the Continue Watching entry, iPhone and iPad warming of
/// the other seasons, and Apple TV's episode favourites.
extension ItemDetailViewModel {
    // MARK: - Initial season

    /// The season a page opens on: the resume season, else the one Play
    /// carries on in (`carryOn`), else `openingSeason`: one in progress, else
    /// one partly watched, else the first unwatched (regular seasons before
    /// specials), else the first regular season.
    func preferredInitialSeason(seasons: [Season]) -> Season? {
        if let resume = initialResumeSeasonNumber, let season = seasons.first(where: { $0.seasonNumber == resume }) {
            return season
        }
        return playSeason(of: seasons)
    }

    /// `preferredInitialSeason` without a resume season or a carry-on.
    nonisolated static func openingSeason(of seasons: [Season]) -> Season? {
        if let season = seasons.first(where: { ($0.userData?.inProgressCount ?? 0) > 0 }) {
            return season
        }
        let isSpecials: (Season) -> Bool = { $0.isSpecials == true || $0.seasonNumber == 0 }
        let partlyWatched: (Season) -> Bool = { season in
            guard let userData = season.userData else { return false }
            let watched = userData.watchedCount ?? 0
            return watched > 0 && watched < season.episodeCount
        }
        if let season = seasons.first(where: { !isSpecials($0) && partlyWatched($0) })
            ?? seasons.first(where: partlyWatched) {
            return season
        }
        if let season = seasons.first(where: { !isSpecials($0) && $0.userData?.played != true })
            ?? seasons.first(where: { $0.userData?.played != true }) {
            return season
        }
        return seasons.first(where: { !isSpecials($0) }) ?? seasons.first
    }

    // MARK: - Selecting a season

    /// Selects a season and shows its episodes: the kept page at once when
    /// there is one (unless forced), otherwise from a request. iPhone and
    /// iPad then read a kept page the server hasn't sent lately in place.
    func selectSeason(_ season: Season, forceRefresh: Bool = false, coalescesMetadataRequest: Bool = true) async {
        #if os(iOS)
        // A tap on a chip or page replaces the Continue Watching intent.
        if !forceRefresh { initialResumeSeasonNumber = nil }
        #endif
        #if os(iOS)
        // A season the viewer picked stays picked when its episodes fail,
        // with a retry in their place. Only a reload goes back to the
        // episodes that were on screen.
        let fallbackSeasonNumber = forceRefresh && !episodes.isEmpty
            ? shownSeasonNumber ?? selectedSeason?.seasonNumber : nil
        #else
        let fallbackSeasonNumber = shownSeasonNumber ?? selectedSeason?.seasonNumber
        #endif
        selectedSeason = season
        guard let seriesId = seriesIdInUse else { return }

        if !forceRefresh, let page = episodesBySeason[season.seasonNumber] {
            episodeTurn += 1
            episodes = page
            shownSeasonNumber = season.seasonNumber
            isLoadingEpisodes = false
            isEpisodePageConfirmed = false
            #if os(tvOS)
            scheduleEpisodeFavoriteRefresh(page: page, isFresh: false, turn: episodeTurn)
            return
            #elseif os(iOS)
            if currentSeasonPages.contains(season.seasonNumber) {
                isEpisodePageConfirmed = true
                return
            }
            #endif
        }
        await loadEpisodes(seriesId: seriesId, seasonNumber: season.seasonNumber,
                           fallbackSeasonNumber: fallbackSeasonNumber, pooled: coalescesMetadataRequest)
    }

    // MARK: - Episode pages

    /// Shows the kept or cached page straight away (or an empty, loading
    /// rail), then the server's page. A request that a newer one has
    /// replaced writes nothing.
    func loadEpisodes(seriesId: String, seasonNumber: Int, fallbackSeasonNumber: Int?, pooled: Bool) async {
        #if os(tvOS)
        cancelDeferredEpisodeFavoriteStateRefresh()
        #endif
        episodeTurn += 1
        let turn = episodeTurn

        var found = episodesBySeason[seasonNumber]
        #if os(tvOS)
        var isFresh = false
        #endif
        if found == nil,
           let cached = ResponseCache.shared.get(CacheKey.itemEpisodes(seriesId: seriesId, seasonNumber: seasonNumber),
                                                 as: EpisodesResponse.self) {
            let page = Self.sortedEpisodes(cached.episodes)
            episodesBySeason[seasonNumber] = page
            found = page
        }

        if mayShowEpisodes(of: seasonNumber) {
            isEpisodePageConfirmed = false
            if let found {
                chooseBeforeShowing()
                episodes = found
                shownSeasonNumber = seasonNumber
            } else {
                episodes = []
                isLoadingEpisodes = true
            }
        }

        let startedAt = ContinuousClock.now
        do {
            let response = try await requestEpisodes(seriesId: seriesId, seasonNumber: seasonNumber, pooled: pooled)
            guard turn == episodeTurn else { return }
            if failedSeasonNumber == seasonNumber { failedSeasonNumber = nil }
            let page = keepPage(response, seriesId: seriesId, seasonNumber: seasonNumber, startedAt: startedAt)
            #if os(tvOS)
            isFresh = true
            #endif
            if mayShowEpisodes(of: seasonNumber) {
                chooseBeforeShowing()
                episodes = page
                shownSeasonNumber = seasonNumber
                isLoadingEpisodes = false
                isEpisodePageConfirmed = true
            }
        } catch {
            guard turn == episodeTurn else { return }
            if mayShowEpisodes(of: seasonNumber) {
                if episodesBySeason[seasonNumber] == nil, !Task.isCancelled, !Self.isCancellation(error) {
                    failedSeasonNumber = seasonNumber
                }
                if found == nil, let page = episodesBySeason[seasonNumber] {
                    // Another read brought the page meanwhile.
                    episodes = page
                    shownSeasonNumber = seasonNumber
                } else if found == nil, let fallbackSeasonNumber, let page = episodesBySeason[fallbackSeasonNumber],
                          let fallback = seasons.first(where: { $0.seasonNumber == fallbackSeasonNumber }) {
                    // With nothing to show for the new season, go back to
                    // the season that was on screen.
                    selectedSeason = fallback
                    episodes = page
                    shownSeasonNumber = fallbackSeasonNumber
                } else if found == nil {
                    shownSeasonNumber = nil
                }
                isLoadingEpisodes = false
            }
        }

        #if os(tvOS)
        if turn == episodeTurn, mayShowEpisodes(of: seasonNumber) {
            scheduleEpisodeFavoriteRefresh(page: episodesBySeason[seasonNumber] ?? episodes, isFresh: isFresh, turn: turn)
        }
        #endif
    }

    /// Keeps a season the server sent, here and in the response cache, and
    /// returns the page to show. A read publishes only over what is older
    /// than its start: once a later read has landed it changes nothing, and
    /// an episode changed here since it started keeps its own state.
    /// `keepingFrom` moves that point back, for a read that follows a watched
    /// change so closely that the server may not include it yet.
    func keepPage(_ answer: EpisodesResponse, seriesId: String, seasonNumber: Int, startedAt: ContinuousClock.Instant,
                  keepingFrom: ContinuousClock.Instant? = nil) -> [EpisodeListItem] {
        let kept = episodesBySeason[seasonNumber]
        if let landed = pageReadStarts[seasonNumber], landed > startedAt, let kept { return kept }
        pageReadStarts[seasonNumber] = startedAt
        #if os(iOS)
        currentSeasonPages.insert(seasonNumber)
        #endif
        var response = answer
        // A change still being sent shows here but isn't cached: the server
        // can refuse it.
        var cached = answer
        response.episodes = answer.episodes.map { episode in
            guard let change = localChanges[episode.contentId],
                  change.savedAt.map({ $0 >= keepingFrom ?? startedAt }) ?? true,
                  let own = kept?.first(where: { $0.contentId == episode.contentId }) else { return episode }
            var merged = episode
            merged.userData = own.userData
            return merged
        }
        cached.episodes = zip(answer.episodes, response.episodes).map { sent, shown in
            localChanges[sent.contentId]?.awaitsServer == true ? sent : shown
        }
        ResponseCache.shared.set(cached, for: CacheKey.itemEpisodes(seriesId: seriesId, seasonNumber: seasonNumber))
        let page = Self.sortedEpisodes(response.episodes)
        if kept != page { episodesBySeason[seasonNumber] = page }
        return page
    }

    /// A season's episodes may be shown when no season is selected or that
    /// season is.
    private func mayShowEpisodes(of seasonNumber: Int) -> Bool {
        selectedSeason == nil || selectedSeason?.seasonNumber == seasonNumber
    }

    /// One season's episode page: an injected request when given, else on
    /// Jellyfin centred on the resume episode for its season, else pooled or
    /// direct.
    func requestEpisodes(seriesId: String, seasonNumber: Int, pooled: Bool,
                         injected: (@Sendable (String, Int) async throws -> EpisodesResponse)? = nil) async throws -> EpisodesResponse {
        if let injected {
            return try await injected(seriesId, seasonNumber)
        }
        if MediaServerProvider.active == .jellyfin, let resume = jellyfinResumeEpisode, resume.seasonNumber == seasonNumber {
            return try await requests.episodes(seriesId, seasonNumber, resume.contentId, false)
        }
        return try await requests.episodes(seriesId, seasonNumber, nil, pooled)
    }

    // MARK: - After a failed read

    /// There are no episodes to show because the season list or the selected
    /// season couldn't be read. False for a season the server says is empty,
    /// and while kept or cached episodes are on screen.
    var couldNotLoadEpisodes: Bool {
        guard !isLoadingEpisodes, episodes.isEmpty else { return false }
        guard (selectedSeason?.seasonNumber ?? detail?.seasonNumber) != nil else { return seasonListFailed }
        return missingSeasonNumber != nil
    }

    /// The selected season when its episodes couldn't be read, and still
    /// while they're asked for again, so Apple TV's button keeps its focus.
    /// Without its season list, a season being read for the first time is
    /// only loading.
    var missingSeasonNumber: Int? {
        guard episodes.isEmpty, let number = selectedSeason?.seasonNumber ?? detail?.seasonNumber,
              episodesBySeason[number] == nil, failedSeasonNumber == number
                || (seasonListFailed && (!isLoadingEpisodes || seasonListRetryTurn == episodeTurn)) else { return nil }
        return number
    }

    /// Asks again for what `couldNotLoadEpisodes` is missing. Does nothing
    /// while it's already being asked for, and a season chosen meanwhile
    /// wins, as with any load.
    func retryEpisodes() async {
        guard let seriesId = seriesIdInUse, !isLoadingEpisodes else { return }
        // A season or episode page always asks for its own season.
        if let number = selectedSeason?.seasonNumber ?? detail?.seasonNumber,
           failedSeasonNumber == number || detail?.type != "series" {
            if failedSeasonNumber != number { failedSeasonNumber = number }
            await loadEpisodes(seriesId: seriesId, seasonNumber: number, fallbackSeasonNumber: nil, pooled: false)
            // It can be missing its season list too.
            guard detail?.type != "series", seasonListFailed, initialSeasonList == nil else { return }
            await loadSeasonList(seriesId: seriesId, autoSelect: false, pooled: false)
            if selectedSeason == nil { selectedSeason = seasons.first { $0.seasonNumber == number } }
            return
        }
        guard seasonListFailed, initialSeasonList == nil else { return }
        // Shown as loading from here, so a Play press waits for the episodes.
        let turn = episodeTurn
        seasonListRetryTurn = turn
        isLoadingEpisodes = true
        if initialResumeSeasonNumber == nil { isSettlingPlay = true }
        dates = nil
        await loadSeasonList(seriesId: seriesId, autoSelect: true, pooled: false)
        seasonListRetryTurn = nil
        if episodeTurn == turn { isLoadingEpisodes = false }
        await finishSettlingPlay()
        isSettlingPlay = false
    }

    // MARK: - Upcoming episodes

    /// The upcoming episodes cards may show: only for a season whose own
    /// episodes have loaded, so a failed read never leaves a season of
    /// nothing but upcoming ones.
    var shownUpcoming: [Int: [EpisodeListItem]] {
        upcomingBySeason.filter { episodesBySeason[$0.key] != nil }
    }

    /// Reads the chosen season's episodes still to air, then again those of
    /// any other season already showing some.
    func loadUpcomingEpisodes() async {
        guard let selected = selectedSeason else { return }
        await loadUpcomingEpisodes(of: selected)
        for season in seasons where season.seasonNumber != selected.seasonNumber
            && upcomingBySeason[season.seasonNumber] != nil {
            guard !Task.isCancelled else { return }
            await loadUpcomingEpisodes(of: season)
        }
    }

    /// A series that has ended has none, so it isn't asked about. A cancelled
    /// one can still have episodes left to air.
    private func loadUpcomingEpisodes(of season: Season) async {
        if detail?.showStatus?.lowercased() == "ended" { return }
        let number = season.seasonNumber
        let scope = VividCacheScope.current
        let rows = await requests.unavailableEpisodes(season.contentId)
        guard !Task.isCancelled, scope == VividCacheScope.current else { return }

        let listed = Set(rows.map(\.contentId))
        if let kept = upcomingBySeason[number], kept.contains(where: { !listed.contains($0.contentId) }) {
            // One may have reached a library, so the season's own page is
            // read before its card goes. When that fails the cards stay,
            // apart from any that have now aired.
            guard await rereadPage(seasonNumber: number) else {
                if !Task.isCancelled, scope == VividCacheScope.current {
                    showUpcoming(UpcomingEpisodes.upcoming(in: kept), seasonNumber: number)
                }
                return
            }
        }

        var upcoming = UpcomingEpisodes.upcoming(in: rows)
        if !upcoming.isEmpty {
            let series = await upcomingArtworkSource()
            for index in upcoming.indices {
                upcoming[index].stillUrl = series?.backdropUrl
                upcoming[index].stillThumbhash = series?.backdropThumbhash
            }
        }
        guard !Task.isCancelled, scope == VividCacheScope.current else { return }
        showUpcoming(upcoming, seasonNumber: number)
    }

    private func showUpcoming(_ upcoming: [EpisodeListItem], seasonNumber: Int) {
        guard upcoming != upcomingBySeason[seasonNumber] ?? [] else { return }
        upcomingBySeason[seasonNumber] = upcoming.isEmpty ? nil : upcoming
    }

    /// Reads a season's own episodes again in place. False when the read
    /// failed or a watched change was made meanwhile.
    private func rereadPage(seasonNumber: Int) async -> Bool {
        guard let seriesId = seriesIdInUse, !isWatchedWritePending else { return false }
        let scope = VividCacheScope.current
        let (startedAt, writeTurn) = (ContinuousClock.now, watchedWriteTurn)
        guard let response = try? await requestEpisodes(seriesId: seriesId, seasonNumber: seasonNumber, pooled: false),
              !Task.isCancelled, scope == VividCacheScope.current, seriesIdInUse == seriesId,
              watchedWriteTurn == writeTurn else { return false }
        let page = keepPage(response, seriesId: seriesId, seasonNumber: seasonNumber, startedAt: startedAt)
        if shownSeasonNumber == seasonNumber, episodes != page { episodes = page }
        return true
    }

    /// The series, whose background every upcoming card shows. A season or
    /// episode page reads it from the cache when it's there.
    private func upcomingArtworkSource() async -> ItemDetail? {
        guard let seriesId = seriesIdInUse else { return detail }
        if let detail, detail.contentId == seriesId { return detail }
        if let cached = ResponseCache.shared.get(CacheKey.itemDetail(seriesId), as: ItemDetail.self) { return cached }
        return try? await requests.itemDetail(seriesId, false, true)
    }

    // MARK: - Reloading an open page

    /// Reloads a page the viewer already has open without moving it to
    /// another season: the title and season list, then the chosen season's
    /// episodes unless `freshSeasons` already has them. A season chosen or a
    /// watched change made meanwhile wins. An entry from Continue Watching
    /// that hasn't finished keeps its own season the usual way.
    func reloadKeepingSeason(contentId: String, freshSeasons: Set<Int> = []) async {
        guard initialResumeSeasonNumber == nil else {
            await loadDetail(contentId: contentId, coalescesMetadataRequests: false)
            return
        }
        let turn = episodeTurn
        await loadDetail(contentId: contentId, preserveSeasonSelection: true, coalescesMetadataRequests: false)
        guard detail?.type == "series", seriesIdInUse == contentId, !Task.isCancelled,
              episodeTurn == turn, !isWatchedWritePending, let selected = selectedSeason,
              let season = seasons.first(where: { $0.seasonNumber == selected.seasonNumber })
                ?? preferredInitialSeason(seasons: seasons),
              !freshSeasons.contains(season.seasonNumber) else { return }
        await selectSeason(season, forceRefresh: true, coalescesMetadataRequest: false)
    }

    /// The seasons of a series named by the ids a playback session touched,
    /// which the player writes as "series-S5".
    nonisolated static func playedSeasons(of seriesId: String, in contentIds: Set<String>) -> Set<Int> {
        let prefix = "\(seriesId)-S"
        return Set(contentIds.compactMap { $0.hasPrefix(prefix) ? Int($0.dropFirst(prefix.count)) : nil })
    }

    #if os(tvOS)
    /// Reads seasons that were just played again, in place: the season on
    /// screen and the Play target stay, and only the rows change. Returns the
    /// seasons that are now fresh. `keepingFrom` is as in `keepPage`.
    @discardableResult
    func refreshPlayedSeasons(seriesId: String, seasonNumbers: Set<Int>,
                              keepingFrom: ContinuousClock.Instant? = nil) async -> Set<Int> {
        let scope = VividCacheScope.current
        var refreshed: Set<Int> = []
        for number in seasonNumbers.sorted() {
            let startedAt = ContinuousClock.now
            let writeTurn = watchedWriteTurn
            let answer = try? await requestEpisodes(seriesId: seriesId, seasonNumber: number, pooled: false)
            guard !Task.isCancelled, scope == VividCacheScope.current else { return refreshed }
            guard let response = answer else { continue }
            // A season not kept yet has no rows to carry a watched change
            // made meanwhile, so this older answer isn't used.
            guard writeTurn == watchedWriteTurn || episodesBySeason[number] != nil else { continue }
            let page = keepPage(response, seriesId: seriesId, seasonNumber: number, startedAt: startedAt,
                                keepingFrom: keepingFrom)
            refreshed.insert(number)
            guard selectedSeason?.seasonNumber == number else { continue }
            if episodes != page { episodes = page }
            shownSeasonNumber = number
            isEpisodePageConfirmed = true
            if isLoadingEpisodes {
                // Retires the slower request the empty rail waits for.
                episodeTurn += 1
                isLoadingEpisodes = false
                scheduleEpisodeFavoriteRefresh(page: page, isFresh: true, turn: episodeTurn)
            }
        }
        return refreshed
    }

    /// Reads an open page again after Vivid comes back from the background,
    /// in place: the season on screen stays. The season `playTarget` is in
    /// comes first, so Resume has its new position as soon as possible.
    /// Returns the target when it was finished elsewhere meanwhile.
    /// `readsTitle` is false when the title has just been loaded.
    func refreshAfterReturn(contentId: String, playTarget: String?, readsTitle: Bool = true) async -> String? {
        func target() -> EpisodeListItem? {
            episodesBySeason.values.lazy.joined().first { $0.contentId == playTarget }
        }
        let before = target()
        let writeTurn = watchedWriteTurn
        var numbers: Set<Int> = []
        if detail?.type == "series" {
            if let before { numbers.insert(before.seasonNumber) }
            if !readsTitle, let selectedSeason { numbers.insert(selectedSeason.seasonNumber) }
        }
        let fresh = await refreshPlayedSeasons(seriesId: contentId, seasonNumbers: numbers)
        guard !Task.isCancelled else { return nil }
        if readsTitle { await reloadKeepingSeason(contentId: contentId, freshSeasons: fresh) }
        guard !Task.isCancelled, watchedWriteTurn == writeTurn, let before, before.userData?.played != true,
              target()?.userData?.played == true else { return nil }
        return playTarget
    }
    #endif

    // MARK: - After the last finished episode (iPhone and iPad)

    #if os(iOS)
    enum FollowingEpisode: Equatable {
        case episode(EpisodeListItem)
        /// Nothing playable comes after it.
        case end
        /// A season it depends on couldn't be read.
        case unknown
    }

    /// The first playable episode after the last of `finished`, watched or
    /// not, in the order autoplay follows. The next season is read when this
    /// one has ended; specials lead nowhere.
    func episode(afterLastOf finished: Set<String>, playedSeasons: Set<Int>) async -> FollowingEpisode {
        let order = seasons
        // Autoplay can have run into a season the page hasn't loaded.
        for season in order where playedSeasons.contains(season.seasonNumber) {
            guard await keptOrFetchedPage(seasonNumber: season.seasonNumber) != nil else { return .unknown }
        }
        guard let index = order.lastIndex(where: { season in
            episodesBySeason[season.seasonNumber]?.contains { finished.contains($0.contentId) } == true
        }), let page = episodesBySeason[order[index].seasonNumber].map({ PlayerViewModel.ordered($0) }),
              let last = page.lastIndex(where: { finished.contains($0.contentId) }) else { return .unknown }
        if let next = page[(last + 1)...].first(where: { EpisodeShuffleQueue.canPlay($0) }) { return .episode(next) }
        guard order[index].isSpecials != true, order[index].seasonNumber != 0 else { return .end }
        for season in order[(index + 1)...] where season.seasonNumber > order[index].seasonNumber {
            guard let page = await keptOrFetchedPage(seasonNumber: season.seasonNumber) else { return .unknown }
            if let next = PlayerViewModel.ordered(page).first(where: { EpisodeShuffleQueue.canPlay($0) }) {
                return .episode(next)
            }
        }
        return .end
    }

    /// A season's kept page, else the server's, which is then kept. Nil when
    /// the read failed or the page moved on meanwhile.
    private func keptOrFetchedPage(seasonNumber: Int) async -> [EpisodeListItem]? {
        if let page = episodesBySeason[seasonNumber] { return page }
        guard let seriesId = seriesIdInUse else { return nil }
        let scope = VividCacheScope.current
        let (startedAt, writeTurn) = (ContinuousClock.now, watchedWriteTurn)
        guard let response = try? await requestEpisodes(seriesId: seriesId, seasonNumber: seasonNumber, pooled: false),
              !Task.isCancelled, scope == VividCacheScope.current, seriesIdInUse == seriesId,
              watchedWriteTurn == writeTurn else { return nil }
        return keepPage(response, seriesId: seriesId, seasonNumber: seasonNumber, startedAt: startedAt)
    }
    #endif

    // MARK: - Season list

    /// Loads the season list. A watched change made while it loads drops
    /// the response, which may not include it yet; a favourite or watchlist
    /// change doesn't touch seasons, so it keeps the response.
    func loadSeasonList(seriesId: String, autoSelect: Bool, pooled: Bool) async {
        let writeTurn = watchedWriteTurn
        let selectionTurn = episodeTurn
        let needsList = seasons.isEmpty || (autoSelect && selectedSeason == nil)
        if needsList { initialSeasonList = (writeTurn, autoSelect) }
        // A write already in flight will start a fresh request when it finishes.
        guard !needsList || !isWatchedWritePending else { return }
        defer {
            if needsList, initialSeasonList?.turn == writeTurn { initialSeasonList = nil }
        }
        // A page opened from Continue Watching has its own episode, and so do
        // season and episode pages, which select no season here.
        let goesByDates = autoSelect && initialResumeSeasonNumber == nil
        if goesByDates { askForDates(seriesId: seriesId) }
        let response: SeasonsResponse
        do {
            response = try await requests.seasons(seriesId, pooled)
        } catch {
            if watchedWriteTurn == writeTurn, !Task.isCancelled, !Self.isCancellation(error) { seasonListFailed = true }
            return
        }
        guard watchedWriteTurn == writeTurn else { return }
        let isRecovering = seasonListFailed
        if isRecovering { seasonListFailed = false }
        ResponseCache.shared.set(response, for: CacheKey.itemSeasons(seriesId))
        seasons = response.seasons.sortedForDisplay()
        guard autoSelect, episodeTurn == selectionTurn, let initial = seasonToOpen() else { return }
        #if os(iOS)
        initialResumeSeasonNumber = nil
        #endif
        // The page still has no answer until this season's episodes arrive,
        // so a cancelled read leaves the retry.
        if isRecovering { failedSeasonNumber = initial.seasonNumber }
        let (arrived, arrival) = AsyncStream<Void>.makeStream()
        defer { arrival.finish() }
        if goesByDates {
            switch await openCarriedSeason(insteadOf: initial, seriesId: seriesId, pooled: pooled) {
            case .opened(let number):
                startSettlingPlay(seriesId: seriesId, opened: number, arrived: arrived, pooled: pooled)
                return
            case .superseded: return
            case .usual: startSettlingPlay(seriesId: seriesId, opened: initial.seasonNumber, arrived: arrived, pooled: pooled)
            }
        }
        await selectSeason(initial, forceRefresh: true, coalescesMetadataRequest: pooled)
    }

    // MARK: - Continue Watching entry

    /// Requests the season list and the resume season's episodes together,
    /// alongside the catalogue request, when a Continue Watching card opens
    /// a series. Returns true only when both answered or, when the list no
    /// longer has the resume season, when the list answered and the season
    /// that replaced it is now selected and shown (its page is then loaded
    /// the usual way and the resume season's page is not used). A season
    /// tap made meanwhile wins, and unchanged data is not assigned again, so
    /// an open page doesn't redraw. The resume intent is left for the caller.
    @discardableResult
    func loadContinueWatchingStructure(
        contentId: String,
        seasonNumber: Int?,
        detailGeneration expectedDetailGeneration: Int? = nil,
        fetchSeasons: (@Sendable (String) async throws -> SeasonsResponse)? = nil,
        fetchEpisodes: (@Sendable (String, Int) async throws -> EpisodesResponse)? = nil
    ) async -> Bool {
        guard let requested = seasonNumber else { return false }
        // Before any suspension, so a season tap made while these requests
        // are out finds the series and takes a newer turn.
        seriesIdInUse = contentId
        let turn = episodeTurn
        defer {
            if episodeTurn == turn && isLoadingEpisodes { isLoadingEpisodes = false }
        }
        func isCurrent() -> Bool {
            !Task.isCancelled
                && (expectedDetailGeneration == nil || expectedDetailGeneration == publishTurn)
                && episodeTurn == turn
        }

        let startedAt = ContinuousClock.now
        async let pageAnswer = structureEpisodes(contentId: contentId, seasonNumber: requested, injected: fetchEpisodes)
        let reads = requests
        async let listAnswer = Self.structureSeasons(contentId: contentId,
                                                     fetch: fetchSeasons ?? { try await reads.seasons($0, true) })

        let list = await listAnswer
        guard isCurrent() else { return false }
        if let list {
            ResponseCache.shared.set(list, for: CacheKey.itemSeasons(contentId))
            let ordered = list.seasons.sortedForDisplay()
            if ordered != seasons { seasons = ordered }
        }

        guard let target = seasons.first(where: { $0.seasonNumber == requested })
                ?? preferredInitialSeason(seasons: seasons) else { return false }
        #if os(tvOS)
        if selectedSeason?.seasonNumber != target.seasonNumber || shownSeasonNumber != target.seasonNumber {
            episodes = episodesBySeason[target.seasonNumber] ?? []
        }
        #endif
        if selectedSeason != target { selectedSeason = target }

        if target.seasonNumber != requested {
            // The requested season is gone: load the one that replaced it.
            await selectSeason(target, forceRefresh: true)
            return list != nil
                && !Task.isCancelled
                && (expectedDetailGeneration == nil || expectedDetailGeneration == publishTurn)
                && selectedSeason?.seasonNumber == target.seasonNumber
                && shownSeasonNumber == target.seasonNumber
        }

        let waitsForEpisodes = episodes.isEmpty
        if isLoadingEpisodes != waitsForEpisodes { isLoadingEpisodes = waitsForEpisodes }
        let page = await pageAnswer
        guard isCurrent() else { return false }
        if let page {
            if list != nil, seasonListFailed { seasonListFailed = false }
            let sorted = keepPage(page, seriesId: contentId, seasonNumber: requested, startedAt: startedAt)
            if episodes != sorted { episodes = sorted }
            shownSeasonNumber = requested
            isEpisodePageConfirmed = true
            #if os(tvOS)
            scheduleEpisodeFavoriteRefresh(page: sorted, isFresh: true, turn: turn)
            #endif
        }
        if isLoadingEpisodes { isLoadingEpisodes = false }
        return list != nil && page != nil
    }

    /// The resume season's page, or nil when the request failed.
    private func structureEpisodes(contentId: String, seasonNumber: Int,
                                   injected: (@Sendable (String, Int) async throws -> EpisodesResponse)?) async -> EpisodesResponse? {
        try? await requestEpisodes(seriesId: contentId, seasonNumber: seasonNumber, pooled: true, injected: injected)
    }

    /// The season list, or nil when the request failed.
    private nonisolated static func structureSeasons(contentId: String,
                                                     fetch: @Sendable (String) async throws -> SeasonsResponse) async -> SeasonsResponse? {
        try? await fetch(contentId)
    }

    // MARK: - Warming other seasons (iPhone and iPad)

    #if os(iOS)
    /// Keeps the other seasons' episode pages ready, nearest season first,
    /// once the visible selectors have what they need: cached pages at once,
    /// the rest two at a time from the server.
    func prefetchSeasonsAfterPlaybackSelectors() {
        guard let seriesId = seriesIdInUse, let selected = selectedSeason else { return }
        stopEpisodePagePrefetch()

        let anchor = seasons.firstIndex(where: { $0.id == selected.id }) ?? 0
        let others = seasons.enumerated()
            .filter { $0.element.seasonNumber != selected.seasonNumber }
            .sorted { (abs($0.offset - anchor), $0.offset) < (abs($1.offset - anchor), $1.offset) }
            .map(\.element)

        var missing: [Int] = []
        for season in others where episodesBySeason[season.seasonNumber] == nil {
            let number = season.seasonNumber
            if let cached = ResponseCache.shared.get(CacheKey.itemEpisodes(seriesId: seriesId, seasonNumber: number),
                                                     as: EpisodesResponse.self) {
                episodesBySeason[number] = Self.sortedEpisodes(cached.episodes)
            } else {
                missing.append(number)
            }
        }
        guard !missing.isEmpty else { return }

        let reads = requests
        seasonWarming = Task { [weak self] in
            for start in stride(from: 0, to: missing.count, by: 2) {
                if Task.isCancelled { return }
                let pair = Array(missing[start..<min(start + 2, missing.count)])
                let answers = await withTaskGroup(of: (Int, EpisodesResponse?).self) { group in
                    for number in pair {
                        group.addTask {
                            (number, try? await reads.episodes(seriesId, number, nil, false))
                        }
                    }
                    var collected: [Int: EpisodesResponse] = [:]
                    for await (number, response) in group {
                        if let response { collected[number] = response }
                    }
                    return collected
                }
                guard !Task.isCancelled, let self, self.seriesIdInUse == seriesId else { return }
                for number in pair {
                    guard let response = answers[number] else { continue }
                    ResponseCache.shared.set(response, for: CacheKey.itemEpisodes(seriesId: seriesId, seasonNumber: number))
                    if self.episodesBySeason[number] == nil {
                        self.episodesBySeason[number] = ItemDetailViewModel.sortedEpisodes(response.episodes)
                        self.currentSeasonPages.insert(number)
                    }
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.seasonWarming = nil
        }
    }

    func stopEpisodePagePrefetch() {
        seasonWarming?.cancel()
        seasonWarming = nil
    }
    #endif

    // MARK: - Episode favourites

    /// Favourites or unfavourites one episode (or the page's own title).
    /// Nothing changes on screen until the server accepts it.
    func setEpisodeFavorite(
        contentId: String, isFavorite: Bool,
        save: @MainActor (String, Bool) async throws -> Void = { try await VividAPI.shared.toggleFavorite(contentId: $0, isFavorite: $1) }
    ) async -> Bool {
        let scope = VividCacheScope.current
        do {
            try await save(contentId, isFavorite)
        } catch {
            return false
        }
        guard scope == VividCacheScope.current else { return false }
        if contentId == detail?.contentId {
            localChangeTurn += 1
            self.isFavorite = isFavorite
            storeUserState(for: contentId)
        } else {
            // Its watchlist half isn't known here.
            ResponseCache.shared.remove(CacheKey.itemUserState(contentId))
        }
        episodeFavoriteEdits[contentId, default: 0] += 1
        episodeFavoriteStates[contentId] = isFavorite
        dropStaleCacheEntries(contentId: contentId)
        #if os(tvOS)
        ItemDetailCache.shared.titleChanges.send(.init(contentId: contentId, isFavorite: isFavorite))
        #elseif os(iOS)
        episodeFavoriteCheckedAt[contentId] = .now
        #endif
        return true
    }

    #if os(iOS)
    /// Saves a change from the list page's More menu, after any earlier one to
    /// the same episode. It belongs to the profile that tapped: a switch
    /// before its turn drops it, and the request carries that sign-in only.
    @discardableResult
    func queueEpisodeFavorite(
        contentId: String, isFavorite: Bool,
        currentScope: @escaping @MainActor () -> String? = { VividCacheScope.current },
        save: @escaping @MainActor (String, Bool, CapturedOrdinaryRequestAuth?) async throws -> Void = {
            try await VividAPI.shared.toggleFavorite(contentId: $0, isFavorite: $1, expectedAuth: $2)
        }
    ) -> Task<Bool, Never> {
        let scope = currentScope()
        return Task {
            await PersonalListSync.inOrder(contentId: contentId, list: .favorites) {
                let auth = await TokenStore.shared.captureOrdinaryRequestAuth()
                guard scope == currentScope() else { return false }
                return await self.setEpisodeFavorite(contentId: contentId, isFavorite: isFavorite) {
                    try await save($0, $1, auth)
                }
            }
        }
    }

    /// Whether one episode is a favourite, for the chosen episode's More menu
    /// in the list page. A list's own flag counts only once the server has
    /// just sent that list, as a kept one can hold a favourite changed since.
    /// Without flags the server is asked, again after each new read of the
    /// season. Nothing older than a change made here replaces it.
    func loadEpisodeFavorite(contentId: String) async {
        guard let episode = episodes.first(where: { $0.contentId == contentId }) else { return }
        let readAt = pageReadStarts[episode.seasonNumber]
        if let checkedAt = episodeFavoriteCheckedAt[contentId], readAt.map({ $0 <= checkedAt }) ?? true { return }
        // Jellyfin can list the version Continue Watching opened in place of
        // the one its favourites hold, so that one is always asked about.
        if let flag = episode.isFavorite, jellyfinResumeEpisode?.contentId != contentId {
            guard isEpisodePageConfirmed else { return }
            episodeFavoriteStates[contentId] = flag
            episodeFavoriteCheckedAt[contentId] = readAt ?? .now
            return
        }
        let scope = VividCacheScope.current
        let edits = episodeFavoriteEdits[contentId, default: 0]
        let askedAt = ContinuousClock.now
        guard let answer = try? await requests.isFavorite(contentId), !Task.isCancelled,
              scope == VividCacheScope.current, edits == episodeFavoriteEdits[contentId, default: 0] else { return }
        episodeFavoriteStates[contentId] = answer
        episodeFavoriteCheckedAt[contentId] = askedAt
    }
    #endif

    #if os(tvOS)
    /// Stops a scheduled or running favourite refresh; a refresh already
    /// asking the server discards its answers.
    func cancelDeferredEpisodeFavoriteStateRefresh() {
        favoriteRefresh?.cancel()
        favoriteRefresh = nil
        favoriteRefreshTurn += 1
    }

    /// Another detail page may have changed a favourite while this one
    /// was covered. Keep showing the old flags until each answer arrives.
    func recheckShownEpisodeFavorites(currentScope: @escaping @MainActor () -> String? = { VividCacheScope.current }) {
        scheduleEpisodeFavoriteRefresh(ids: episodes.map(\.contentId), turn: episodeTurn, currentScope: currentScope)
    }

    /// Moving along the continuous shelf only needs the missing flags. A
    /// page kept from earlier can hold a favourite changed since, so only a
    /// list the server has just sent answers for its episodes.
    func scheduleEpisodeFavoriteRefresh(page: [EpisodeListItem], isFresh: Bool, turn: Int) {
        var states = episodeFavoriteStates
        var ids: [String] = []
        for episode in page where states[episode.contentId] == nil {
            if isFresh, let flag = episode.isFavorite {
                states[episode.contentId] = flag
            } else {
                ids.append(episode.contentId)
            }
        }
        if states.count != episodeFavoriteStates.count { episodeFavoriteStates = states }
        scheduleEpisodeFavoriteRefresh(ids: ids, turn: turn, currentScope: { VividCacheScope.current })
    }

    /// Keep each finished batch even if a season change cancels the rest.
    private func scheduleEpisodeFavoriteRefresh(ids: [String], turn: Int,
                                                currentScope: @escaping @MainActor () -> String?) {
        cancelDeferredEpisodeFavoriteStateRefresh()
        guard !ids.isEmpty else { return }
        let refreshTurn = favoriteRefreshTurn
        let edits = episodeFavoriteEdits
        let scope = currentScope()
        let isFavorite = requests.isFavorite
        favoriteRefresh = Task(priority: .utility) { [weak self] in
            defer {
                if self?.favoriteRefreshTurn == refreshTurn { self?.favoriteRefresh = nil }
            }
            try? await Task.sleep(for: .milliseconds(1_100))
            for batchStart in stride(from: 0, to: ids.count, by: 6) {
                guard !Task.isCancelled, self?.episodeTurn == turn,
                      self?.favoriteRefreshTurn == refreshTurn, scope == currentScope() else { return }
                let batch = Array(ids[batchStart..<min(batchStart + 6, ids.count)])
                let answers = await ItemDetailViewModel.favoriteAnswers(for: batch, isFavorite: isFavorite)
                guard !Task.isCancelled, self?.favoriteRefreshTurn == refreshTurn, scope == currentScope() else { return }
                self?.publishEpisodeFavoriteStates(answers, editsAtStart: edits)
            }
        }
    }

    /// One batch of favourite lookups, asked together; a failed lookup
    /// gives no answer.
    private nonisolated static func favoriteAnswers(
        for ids: [String], isFavorite: @escaping @Sendable (String) async throws -> Bool
    ) async -> [String: Bool] {
        await withTaskGroup(of: (String, Bool?).self) { group in
            for id in ids {
                group.addTask { (id, try? await isFavorite(id)) }
            }
            var collected: [String: Bool] = [:]
            for await (id, value) in group {
                if let value { collected[id] = value }
            }
            return collected
        }
    }

    /// An edit accepted after the refresh started wins over its answer.
    private func publishEpisodeFavoriteStates(_ answers: [String: Bool], editsAtStart: [String: Int]) {
        var states = episodeFavoriteStates
        for (id, value) in answers where episodeFavoriteEdits[id, default: 0] == editsAtStart[id, default: 0] {
            states[id] = value
        }
        episodeFavoriteStates = states
    }
    #endif
}
