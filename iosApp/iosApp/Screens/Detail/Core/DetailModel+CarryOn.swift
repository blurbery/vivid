import Foundation

/// The dates asked for one series, and their answer once it's here.
@MainActor
final class WatchDatesRequest {
    let seriesId: String
    let scope: String?
    let writeTurn: Int
    private(set) var answer: [SeriesCarryOn.Watch]?
    private var reading: Task<Void, Never>?

    init(seriesId: String, writeTurn: Int, read: @escaping @Sendable (String) async -> [SeriesCarryOn.Watch]?) {
        self.seriesId = seriesId
        self.scope = VividCacheScope.current
        self.writeTurn = writeTurn
        reading = Task { [weak self] in
            let answer = await read(seriesId)
            self?.answer = answer
        }
    }

    func value() async -> [SeriesCarryOn.Watch]? {
        await reading?.value
        return answer
    }
}

/// Which episode a series page's Play offers, once the dates count.
///
/// The page never waits for them: the seasons and episodes show as they
/// arrive, by the usual rule. Only Play does, for `SeriesWatchDates.longest`
/// at most, and only when a rewatch or a skipped episode means they could
/// name another episode. It looks as it does while its episode loads, and a
/// press then plays the episode it settles on.
extension ItemDetailViewModel {
    // MARK: - What Play offers

    /// The season Play's episode is in, for a page opened without a resume
    /// season.
    func playSeason(of seasons: [Season]) -> Season? {
        if let carryOn, SeriesCarryOn.isWorthAsking(seasons), let page = episodesBySeason[carryOn.season],
           carryOn.stands(in: page), let season = seasons.first(where: { $0.seasonNumber == carryOn.season }) { return season }
        return Self.openingSeason(of: seasons)
    }

    /// The episode Play offers from one season's list.
    func playEpisode(in episodes: [EpisodeListItem]) -> EpisodeListItem? {
        if let carryOn, SeriesCarryOn.isWorthAsking(seasons), carryOn.stands(in: episodes) {
            return episodes.first { $0.contentId == carryOn.episodeId }
        }
        return EpisodeShuffleQueue.defaultEpisode(episodes)
    }

    /// The carry-on's episode, whichever season the page shows.
    var carriedEpisode: EpisodeListItem? {
        guard let carryOn, SeriesCarryOn.isWorthAsking(seasons), let page = episodesBySeason[carryOn.season],
              carryOn.stands(in: page) else { return nil }
        return page.first { $0.contentId == carryOn.episodeId }
    }

    /// An episode of any season kept here, the shown list first.
    func listedEpisode(_ id: String) -> EpisodeListItem? {
        episodes.first { $0.contentId == id }
            ?? episodesBySeason.values.lazy.compactMap { $0.first { $0.contentId == id } }.first
    }

    /// The carry-on while the newest list of its season still bears it out,
    /// for Hide Episode Spoilers.
    var standingCarryOn: SeriesCarryOn? {
        guard let carryOn, SeriesCarryOn.isWorthAsking(seasons), let page = loadedEpisodePages[carryOn.season],
              carryOn.stands(in: page) else { return nil }
        return carryOn
    }

    /// Whether the dates could still name another episode than the lists here
    /// do. False in plain progress, once they have, and when they can't be
    /// had, so nothing waits then.
    var datesCouldChoose: Bool {
        guard detail?.type == "series", initialResumeSeasonNumber == nil, requests.mayAskForDates(),
              SeriesCarryOn.isWorthAsking(seasons), standingCarryOn == nil,
              let opening = Self.openingSeason(of: seasons) else { return false }
        // The season they point at is on its way, to bear them out.
        if carriedSeason != nil { return true }
        return !SeriesCarryOn.isPlain(seasons, page: episodesBySeason[opening.seasonNumber])
    }

    /// Play waits for the dates.
    var isChoosingEpisode: Bool { isSettlingPlay && datesCouldChoose }

    // MARK: - Asking

    /// Asks for the dates, unless this load already has. A Shuffle's episodes
    /// say nothing about where the viewer is up to, so none are asked for
    /// after one.
    func askForDates(seriesId: String) {
        if let dates, isCurrent(dates), dates.seriesId == seriesId { return }
        dates = nil
        guard !keepsCarryOn, requests.mayAskForDates() else { return }
        dates = WatchDatesRequest(seriesId: seriesId, writeTurn: watchedWriteTurn, read: requests.watchDates)
    }

    /// The same viewer, with no watched change made here since.
    private func isCurrent(_ dates: WatchDatesRequest) -> Bool {
        dates.scope == VividCacheScope.current && dates.writeTurn == watchedWriteTurn
    }

    enum CarryOnReply {
        /// No dates, or not in time.
        case unanswered
        /// The usual rule stands.
        case nothing
        case found(SeriesCarryOn)
    }

    /// What the dates asked for say, within `SeriesWatchDates.longest`.
    func readCarryOn(kept: Bool = false, page: @escaping SeriesCarryOn.Page) async -> CarryOnReply {
        let seasons = seasons
        guard SeriesCarryOn.isWorthAsking(seasons) else { return .nothing }
        guard let dates else { return .unanswered }
        let unavailable = requests.missingEpisodes(dates.scope)
        let search = Task { () -> CarryOnReply in
            guard let watches = await dates.value() else { return .unanswered }
            let found = await SeriesCarryOn.find(watches, seasons: seasons, kept: { number in
                kept ? self.keptEpisodes(seriesId: dates.seriesId, season: number) : nil
            }, unavailable: unavailable, page: page)
            if let found { return .found(found) }
            return .nothing
        }
        defer { search.cancel() }
        let reply = await SeriesWatchDates.first(search) { try? await Task.sleep(for: SeriesWatchDates.longest) }
        // Newer dates have been asked for when they aren't these.
        guard let reply, !Task.isCancelled, isCurrent(dates), self.dates === dates else { return .unanswered }
        return reply
    }

    /// Without an answer Play stays as it was.
    func adopt(_ reply: CarryOnReply, seriesId: String) {
        switch reply {
        case .unanswered: return
        case .nothing:
            if carryOn != nil { carryOn = nil }
        case .found(let found):
            // A list only the response cache had is one the page needs too.
            if episodesBySeason[found.season] == nil, let page = keptEpisodes(seriesId: seriesId, season: found.season) {
                episodesBySeason[found.season] = Self.sortedEpisodes(page)
            }
            if carryOn != found { carryOn = found }
        }
    }

    // MARK: - Settling Play

    /// Works out Play's episode while the page loads its `opened` season's
    /// list, which is read once: `arrived` ends when that load does.
    func startSettlingPlay(seriesId: String, opened: Int, arrived: AsyncStream<Void>, pooled: Bool) {
        settling?.cancel()
        let isOpening = isSettlingPlay
        settling = Task { [weak self] in
            await self?.settlePlay(seriesId: seriesId, opened: opened, arrived: arrived, pooled: pooled, isOpening: isOpening)
        }
    }

    private func settlePlay(seriesId: String, opened: Int, arrived: AsyncStream<Void>, pooled: Bool, isOpening: Bool) async {
        let page: SeriesCarryOn.Page = { [weak self] number in
            guard number == opened else {
                let read = await self?.readPage(seriesId: seriesId, season: number, pooled: pooled)
                return read ?? self?.episodesBySeason[number]
            }
            for await _ in arrived {}
            return self?.episodesBySeason[number]
        }
        // A list kept from before can show a gap already, and then Play waits.
        if isOpening, SeriesCarryOn.isPlain(seasons, page: episodesBySeason[opened]) {
            for await _ in arrived {}
            guard !Task.isCancelled else { return }
            if SeriesCarryOn.isPlain(seasons, page: episodesBySeason[opened]) {
                // Play has its episode already and keeps it.
                isSettlingPlay = false
                #if os(tvOS)
                // Its poster and the next visit go by the answer.
                Task { adopt(await readCarryOn(kept: true, page: page), seriesId: seriesId) }
                #endif
                return
            }
        }
        // A page that reloads reads the list again, for its new position.
        let reply = await readCarryOn(kept: isOpening, page: page)
        guard !Task.isCancelled else { return }
        #if os(iOS)
        // Play has named its episode meanwhile, or the viewer has chosen one.
        guard !isOpening || isSettlingPlay else { return }
        #endif
        adopt(reply, seriesId: seriesId)
        if isOpening { isSettlingPlay = false }
    }

    /// Whether Silo knows of an episode after the last one it lists in a
    /// season, one with no file. The season hasn't ended then. Nil when it
    /// can't say.
    func isMissingAFinale(season number: Int) async -> Bool? {
        guard requests.listsLeaveEpisodesOut(), let season = seasons.first(where: { $0.seasonNumber == number }),
              let last = episodesBySeason[number]?.map(\.episodeNumber).max() else { return nil }
        let missing = await requests.missingEpisodes(VividCacheScope.current)(season.contentId)
        return missing?.contains { $0.season == number && $0.episode > last }
    }

    /// Carries on into the next season, watched before or not, once Silo has
    /// said that `carryOn`'s has ended.
    func carryOnIntoNextSeason(from carryOn: SeriesCarryOn, finished: Set<String>) -> SeriesCarryOn? {
        var next: SeriesCarryOn? = carryOn
        while let last = next, finished.contains(last.episodeId) { next = last.next(in: episodesBySeason, seasons: seasons) }
        return next
    }

    /// Waits until Play has settled, which ends with the load that waits.
    func finishSettlingPlay() async {
        guard isSettlingPlay, let settling else { return }
        await withTaskCancellationHandler {
            await settling.value
        } onCancel: {
            settling.cancel()
        }
    }

    /// The viewer has chosen an episode or a season, so Play follows that.
    func stopSettlingPlay() {
        settling?.cancel()
        isSettlingPlay = false
    }

    /// With the dates here before a season's list shows, Play has its episode
    /// from the start.
    func chooseBeforeShowing() {
        guard isSettlingPlay, let dates, isCurrent(dates), let watches = dates.answer,
              let lead = SeriesCarryOn.lead(watches, seasons: seasons),
              let page = keptEpisodes(seriesId: dates.seriesId, season: lead.watch.season),
              case .found(let found) = SeriesCarryOn.answer(lead, in: page) else { return }
        adopt(.found(found), seriesId: dates.seriesId)
    }

    // MARK: - The season the page opens on

    enum Opening {
        case opened(Int)
        /// The usual season is still to be opened.
        case usual
        /// Something newer took over.
        case superseded
    }

    /// Opens on the season the viewer is in by the dates, when they're here
    /// before the season list and nothing shows yet. Its list takes one read,
    /// as the usual season's does. That one is read beside it, and shows
    /// instead when the next episode turns out to be missing or still to air.
    func openCarriedSeason(insteadOf usual: Season, seriesId: String, pooled: Bool) async -> Opening {
        guard isSettlingPlay, episodes.isEmpty, let dates, isCurrent(dates), let watches = dates.answer,
              let lead = SeriesCarryOn.lead(watches, seasons: seasons),
              let number = SeriesCarryOn.expectedSeason(lead, in: seasons),
              // Whether a season has ended takes more than one list to say.
              number == lead.watch.season, number != usual.seasonNumber,
              let season = seasons.first(where: { $0.seasonNumber == number }) else { return .usual }
        func confirms(_ page: [EpisodeListItem]?) -> Bool {
            guard let page, case .found = SeriesCarryOn.answer(lead, in: page) else { return false }
            return true
        }
        if confirms(keptEpisodes(seriesId: seriesId, season: number)) {
            carriedSeason = number
            await selectSeason(season, forceRefresh: true, coalescesMetadataRequest: pooled)
            guard selectedSeason?.seasonNumber == number else { return .superseded }
            if confirms(episodesBySeason[number]) { return .opened(number) }
            // The list has changed since it was kept.
            carriedSeason = nil
            return .usual
        }
        // The usual season's kept list shows at once.
        guard keptEpisodes(seriesId: seriesId, season: usual.seasonNumber) == nil else { return .usual }

        episodeTurn += 1
        let turn = episodeTurn
        selectedSeason = season
        carriedSeason = number
        isEpisodePageConfirmed = false
        isLoadingEpisodes = true
        let spare = Task { await readPage(seriesId: seriesId, season: usual.seasonNumber, pooled: pooled) }
        let carried = Task { await readPage(seriesId: seriesId, season: number, pooled: pooled) }
        // A slow one doesn't hold up the usual list, only its season's turn
        // to open: Play settles on it all the same.
        let page = await SeriesWatchDates.first(carried) {
            if await spare.value == nil {
                // The only list left, but not for longer than Play waits.
                _ = await SeriesWatchDates.first(carried) { try? await Task.sleep(for: SeriesWatchDates.longest) }
            }
            try? await Task.sleep(for: .milliseconds(250))
        } ?? nil
        guard turn == episodeTurn else { return .superseded }
        guard !Task.isCancelled else {
            isLoadingEpisodes = false
            return .superseded
        }
        if let page, confirms(page) {
            show(page, of: season)
            return .opened(number)
        }
        carriedSeason = nil
        selectedSeason = usual
        let other = await spare.value
        guard turn == episodeTurn else { return .superseded }
        // Read again the usual way, which shows what went wrong.
        guard let other else { return .usual }
        show(other, of: usual)
        return .opened(usual.seasonNumber)
    }

    private func show(_ page: [EpisodeListItem], of season: Season) {
        failedSeasonNumber = nil
        chooseBeforeShowing()
        episodes = page
        shownSeasonNumber = season.seasonNumber
        isLoadingEpisodes = false
        isEpisodePageConfirmed = true
        #if os(tvOS)
        scheduleEpisodeFavoriteRefresh(page: page, isFresh: true, turn: episodeTurn)
        #endif
    }

    /// The season a season list that has just arrived opens the page on.
    func seasonToOpen() -> Season? {
        #if os(iOS)
        // A list on screen isn't swapped for the one Play is in.
        if initialResumeSeasonNumber == nil, !episodes.isEmpty {
            // One started since, elsewhere, is where Play is now.
            let carried = SeriesCarryOn.isWorthAsking(seasons) ? carriedSeason : nil
            return seasons.first { $0.seasonNumber == carried } ?? Self.openingSeason(of: seasons)
        }
        #endif
        return preferredInitialSeason(seasons: seasons)
    }

    // MARK: - Lists

    /// A season's list from the server, kept as any other. Nil when the read
    /// failed, or the viewer or a watched change overtook it.
    private func readPage(seriesId: String, season number: Int, pooled: Bool) async -> [EpisodeListItem]? {
        let (startedAt, writeTurn, scope) = (ContinuousClock.now, watchedWriteTurn, VividCacheScope.current)
        guard let answer = try? await requestEpisodes(seriesId: seriesId, seasonNumber: number, pooled: pooled),
              !Task.isCancelled, scope == VividCacheScope.current, seriesIdInUse == seriesId,
              watchedWriteTurn == writeTurn else { return nil }
        return keepPage(answer, seriesId: seriesId, seasonNumber: number, startedAt: startedAt)
    }

    private func keptEpisodes(seriesId: String, season: Int) -> [EpisodeListItem]? {
        episodesBySeason[season] ?? ResponseCache.shared.get(
            CacheKey.itemEpisodes(seriesId: seriesId, seasonNumber: season), as: EpisodesResponse.self
        )?.episodes
    }
}

extension ItemDetailViewModel {
    /// `titleHiddenIfNeeded` for a series page's Play, which may name an
    /// episode past one skipped long ago.
    func playTitleHiddenIfNeeded(_ episode: EpisodeListItem, reveals: EpisodeReveals?,
                                 scope: EpisodeSpoilerScope = PlayerSettings.shared.episodeSpoilerScope) -> EpisodeListItem {
        if scope != .allUnwatched, let carryOn = standingCarryOn,
           (episode.seasonNumber, episode.episodeNumber) <= (carryOn.season, carryOn.episode) { return episode }
        return titleHiddenIfNeeded(episode, reveals: reveals)
    }
}
