import Foundation
import Observation

/// A title's favourite and watchlist flags, kept in the response cache so
/// cards and detail pages show the same pair.
struct UserItemState {
    let isFavorite: Bool
    let inWatchlist: Bool
    /// When the server or a change here last said so.
    let readAt = Date()
}

/// Detail page requests. The app uses `live`; tests supply their own
/// so loading and watched changes can be checked without a server.
///
/// `pooled` picks `MetadataRequestPool` over a request of the page's own.
struct ItemDetailRequests: Sendable {
    typealias DetailRead = @Sendable (_ contentId: String, _ extras: Bool, _ pooled: Bool) async throws -> ItemDetail

    var itemDetail: DetailRead
    /// Emby and Jellyfin answer `itemDetail`, `watchDetail` and `isFavorite`
    /// from the same item, so there a page asks once, for the item with its
    /// `pageDetails`. Nil on Silo, which answers each separately.
    var pageDetail: @Sendable () -> DetailRead? = { nil }
    var watchDetail: @Sendable (_ contentId: String, _ pooled: Bool) async throws -> WatchDetail
    var seasons: @Sendable (_ seriesId: String, _ pooled: Bool) async throws -> SeasonsResponse
    /// With a Jellyfin resume episode the request is always the page's own.
    var episodes: @Sendable (_ seriesId: String, _ seasonNumber: Int, _ jellyfinResumeEpisodeId: String?,
                             _ pooled: Bool) async throws -> EpisodesResponse
    var isFavorite: @Sendable (_ contentId: String) async throws -> Bool
    var isInWatchlist: @Sendable (_ contentId: String) async throws -> Bool
    /// A season's episodes no library has a file for, aired or not. Empty
    /// on servers that don't list them and when the read fails.
    var unavailableEpisodes: @Sendable (_ seasonId: String) async -> [EpisodeListItem] = { _ in [] }
    /// When a series' episodes were last watched, for `SeriesCarryOn`. Nil
    /// without an answer.
    var watchDates: @Sendable (_ seriesId: String) async -> [SeriesCarryOn.Watch]? = { _ in nil }
    /// Silo's season lists leave out an episode with no file.
    var listsLeaveEpisodesOut: @MainActor @Sendable () -> Bool = { false }
    /// False while there's no use asking for those: offline, or left alone.
    var mayAskForDates: @MainActor @Sendable () -> Bool = { true }
    /// The episodes a season's list leaves out, for `SeriesCarryOn`.
    var missingEpisodes: @MainActor @Sendable (_ scope: String?) -> SeriesCarryOn.Unavailable = { _ in { _ in [] } }
    /// Warms Silo's direct connection when a page opens.
    var noteIntentToPlay: @Sendable () -> Void

    struct WatchedTarget: Sendable {
        let contentId: String
        /// Set only for a whole series or season.
        let seriesId: String?
        let seasonNumber: Int?
    }

    var setWatched: @Sendable (WatchedTarget, Bool) async throws -> Void = { target, played in
        #if os(iOS)
        guard let auth = await TokenStore.shared.captureOrdinaryRequestAuth(), auth.profileId != nil else {
            throw HTTPError.requestIdentityChanged
        }
        // In turn with a card's marks, so an Undo still being sent can't put
        // the old place back over this one.
        try await CardWatchedMark.ordered(contentId: target.contentId) {
            try await VividAPI.shared.setWatched(contentId: target.contentId, played: played, expectedAuth: auth)
            if !played, let show = target.seriesId { NextUpReturns.shared.viewerUnwatched(show: show, auth: auth) }
            await CardWatchedMark.updateDownload(target, played: played, auth: auth)
        }
        #else
        let auth = await TokenStore.shared.captureOrdinaryRequestAuth()
        try await VividAPI.shared.setWatched(contentId: target.contentId, played: played, expectedAuth: auth)
        if !played, let show = target.seriesId { NextUpReturns.shared.viewerUnwatched(show: show, auth: auth) }
        #endif
    }

    static let live = ItemDetailRequests(
        itemDetail: { contentId, extras, pooled in
            pooled
                ? try await MetadataRequestPool.shared.itemDetail(contentId: contentId, extras: extras)
                : try await VividAPI.shared.itemDetail(contentId: contentId, extras: extras)
        },
        pageDetail: {
            guard MediaServerProvider.active.usesNativeUser else { return nil }
            return { contentId, extras, pooled in
                pooled
                    ? try await MetadataRequestPool.shared.itemDetail(contentId: contentId, extras: extras, pageDetails: true)
                    : try await VividAPI.shared.itemDetail(contentId: contentId, extras: extras, pageDetails: true)
            }
        },
        watchDetail: { contentId, pooled in
            pooled
                ? try await MetadataRequestPool.shared.watchDetail(contentId: contentId)
                : try await VividAPI.shared.watchDetail(contentId: contentId)
        },
        seasons: { seriesId, pooled in
            pooled
                ? try await MetadataRequestPool.shared.seasons(seriesId: seriesId)
                : try await VividAPI.shared.seasons(seriesId: seriesId)
        },
        episodes: { seriesId, seasonNumber, jellyfinResumeEpisodeId, pooled in
            if let jellyfinResumeEpisodeId {
                return try await VividAPI.shared.episodes(seriesId: seriesId, seasonNumber: seasonNumber,
                                                          jellyfinResumeEpisodeId: jellyfinResumeEpisodeId)
            }
            if pooled {
                return try await MetadataRequestPool.shared.episodes(seriesId: seriesId, seasonNumber: seasonNumber)
            }
            return try await VividAPI.shared.episodes(seriesId: seriesId, seasonNumber: seasonNumber)
        },
        isFavorite: { try await VividAPI.shared.isFavorite(contentId: $0) },
        isInWatchlist: { try await VividAPI.shared.isInWatchlist(contentId: $0) },
        unavailableEpisodes: { seasonId in
            guard let list = await SiloMissingEpisodes.shared.seasonList() else { return [] }
            return await list(seasonId)
        },
        watchDates: { await SeriesWatchDates.recent(seriesId: $0) },
        listsLeaveEpisodesOut: { MediaServerProvider.active == .silo },
        mayAskForDates: { ConnectionMonitor.shared.isServerReachable && SeriesWatchDates.mayAnswer() },
        missingEpisodes: { SeriesCarryOn.siloUnavailable(in: $0) },
        noteIntentToPlay: { SiloDirectConnection.shared.noteIntentToPlay() }
    )
}

extension DetailVersionSelection {
    /// Audio indexes belong to a file. Only an unambiguous language and
    /// title match can carry a manual choice to another file.
    static func audioIndex(_ index: Int?, fileID: Int?, versions: [FileVersion]?, switchingTo version: FileVersion?) -> Int? {
        guard let index, let fileID, let version, let tracks = version.audioTracks else { return nil }
        if fileID == version.fileId { return tracks.indices.contains(index) ? index : nil }
        guard let old = versions?.first(where: { $0.fileId == fileID })?.audioTracks,
              old.indices.contains(index) else { return nil }
        let pick = old[index]
        guard let language = pick.language, !language.isEmpty else { return nil }
        let matches = tracks.indices.filter { index in
            guard let candidate = tracks[index].language,
                  SubtitleAutoResolver.languagesMatch(language, candidate) else { return false }
            return (tracks[index].title ?? "").caseInsensitiveCompare(pick.title ?? "") == .orderedSame
        }
        return matches.count == 1 ? matches.first : nil
    }
}

extension QueueEditionSelection {
    /// Both Play and Queue validate the pick against the file shown now.
    /// Ignoring stale audio must not pin playback to a replacement file.
    init(selected: Int?, version: FileVersion?, audio: Int?, audioFileID: Int?, subtitle: Int? = nil) {
        let validAudio: Int? = audio.flatMap { index in
            audioFileID == version?.fileId && version?.audioTracks?.indices.contains(index) == true ? index : nil
        }
        self.init(selected: selected, displayed: version?.fileId, audio: validAudio, subtitle: subtitle)
    }
}

extension LeafItemUserData {
    static func resumePosition(_ position: Double?, duration: Double?) -> Double? {
        guard let position, position.isFinite, position > 30 else { return nil }
        if let duration, duration.isFinite, duration > 0, position >= duration - 5 { return nil }
        return position
    }
}

/// The data behind one detail page: the catalogue item with its playback
/// metadata, the season list and episode pages, and the person's flags.
/// iPhone and iPad make one per page view; Apple TV keeps one per title in
/// `ItemDetailCache`, so its state outlives a trip into the player.
///
/// Loading, seasons and episodes live in this file and
/// `DetailModel+Episodes.swift`; favourites, watched writes and cache
/// clean-up in `DetailModel+Actions.swift`.
@Observable @MainActor
class ItemDetailViewModel {
    // MARK: Page state

    var detail: ItemDetail? = nil
    var error: ErrorState? = nil
    /// In display order (specials first).
    var seasons: [Season] = []
    var selectedSeason: Season? = nil
    /// The season a Continue Watching card opened on, until the page has
    /// loaded it or the person picks another.
    @ObservationIgnored var initialResumeSeasonNumber: Int?
    /// The episode a series' Play carries on with, by when its episodes were
    /// watched. Nil leaves the first in progress, else the first unwatched.
    var carryOn: SeriesCarryOn?
    /// The page is opening and Play may still wait for the dates
    /// (`isChoosingEpisode`).
    var isSettlingPlay = false
    @ObservationIgnored var settling: Task<Void, Never>?
    @ObservationIgnored var dates: WatchDatesRequest?
    /// The season the page opened on because of the dates.
    @ObservationIgnored var carriedSeason: Int?
    /// Set once Shuffle has started from the page: the episodes it plays say
    /// nothing about where the viewer is up to, so Play stays as it was.
    @ObservationIgnored var keepsCarryOn = false
    /// Set by the page on Jellyfin with a resume context, so that season's
    /// episode page is centred on the resume episode.
    @ObservationIgnored var jellyfinResumeEpisode: (contentId: String, seasonNumber: Int?)?
    /// The shown season's episodes, sorted by episode number.
    var episodes: [EpisodeListItem] = []
    var episodeSeriesPosterUrl: String? = nil
    var episodeSeriesPosterThumbhash: String? = nil
    #if os(iOS)
    var episodeSeriesLogoUrl: String? = nil
    #endif
    /// Sorted episode pages kept for each season number.
    var episodesBySeason: [Int: [EpisodeListItem]] = [:]
    /// Each season's episodes still to air, kept out of the lists above. The
    /// episode cards join `shownUpcoming` on with `UpcomingEpisodes.joined`.
    var upcomingBySeason: [Int: [EpisodeListItem]] = [:]
    var episodeFavoriteStates: [String: Bool] = [:]
    var isLoadingEpisodes = false
    /// The server has answered for the season on screen. False while only a
    /// kept or cached page shows, and after a read that failed, so an episode
    /// missing from the page may still exist.
    var isEpisodePageConfirmed = false
    /// The last read of the season list failed.
    var seasonListFailed = false
    /// The season that last failed with no episodes kept to show, whether or
    /// not it's still selected, until it answers or another season fails.
    var failedSeasonNumber: Int?
    /// The episode turn a retry of the season list started in, until it
    /// answers. Choosing a season meanwhile starts a new turn.
    var seasonListRetryTurn: Int?
    var isFavorite = false
    var inWatchlist = false
    var isWatched = false

    // MARK: Apple TV playback choices
    // Stored here so they survive a trip into the player; the page reads
    // and writes them, the model never does.

    var preferredVersionFileId: Int? = nil
    var preferredAudioFileID: Int?
    var preferredNextUpAudioFileID: Int?
    var preferredAudioTrackIndex: Int? = nil
    var preferredSubtitleTrackIndex: Int? = nil
    var preferredSubtitleTrackWasManuallySelected = false
    var preferredNextUpFileId: Int? = nil
    var preferredNextUpAudioTrackIndex: Int? = nil
    var preferredNextUpSubtitleTrackIndex: Int? = nil

    // MARK: Bookkeeping
    // Model only: pages must not write these.

    /// The series whose seasons and episodes the page requests.
    @ObservationIgnored var seriesIdInUse: String?
    /// The season whose episodes `episodes` holds; it can differ from the
    /// selected chip while that season's page is requested.
    @ObservationIgnored var shownSeasonNumber: Int?
    /// Taken by every write to `detail` that waits on the network. A write
    /// publishes only while its turn is the newest.
    @ObservationIgnored var publishTurn = 0
    /// Taken by every episode load, stored-page switch and watched write.
    @ObservationIgnored var episodeTurn = 0
    /// Taken by favourite, watchlist and watched changes made here, so a
    /// load's favourite and watchlist answers that started earlier can't
    /// undo them.
    @ObservationIgnored var localChangeTurn = 0
    /// Taken only by watched writes, so a season list or watched flag that
    /// started loading earlier can't undo one. Favourite and watchlist
    /// changes don't touch either.
    @ObservationIgnored var watchedWriteTurn = 0
    /// A watched change or closing position this page put on an episode.
    struct LocalChange {
        /// Nil while a watched change is still being sent.
        var savedAt: ContinuousClock.Instant?
        let marksWatched: Bool
        /// A closing position put over a watched change still being sent.
        var coversPendingWrite = false

        /// The server can still refuse something in it.
        var awaitsServer: Bool { savedAt == nil || coversPendingWrite }
    }

    /// Each episode's last local change. It wins over reads that started
    /// before it was saved and over playback that finished before it, and
    /// over nothing newer.
    @ObservationIgnored var localChanges: [String: LocalChange] = [:]
    /// When the last watched change was saved.
    @ObservationIgnored var watchedSavedAt: ContinuousClock.Instant?
    /// When the read behind each season's page started.
    @ObservationIgnored var pageReadStarts: [Int: ContinuousClock.Instant] = [:]
    /// A refused write must not mask newer catalogue data.
    @ObservationIgnored var successfulWatchedTurn = 0
    /// Like `successfulWatchedTurn`, but only for writes that covered the
    /// shown movie or episode, so a write to another episode or season never
    /// hides that item's fresh progress.
    @ObservationIgnored var successfulLeafWatchedTurn = 0
    /// Whether the write in flight covers the shown movie or episode.
    @ObservationIgnored var pendingWriteCoversLeaf = false
    @ObservationIgnored var catalogueDuringWrite: ItemDetail?
    /// A list needed for the initial selection and interrupted by a write must reload with its original selection policy.
    @ObservationIgnored var initialSeasonList: (turn: Int, autoSelect: Bool)?
    @ObservationIgnored var isWatchedWritePending = false
    @ObservationIgnored var watchDetailFollowUp: Task<Void, Never>?
    #if os(iOS)
    @ObservationIgnored var seasonWarming: Task<Void, Never>?
    /// The seasons the server has sent since the page opened or Vivid last
    /// came back from the background. Any other page kept here came from the
    /// response cache or can be behind, so choosing its season asks again.
    @ObservationIgnored var currentSeasonPages: Set<Int> = []
    #endif
    @ObservationIgnored var episodeFavoriteEdits: [String: Int] = [:]
    #if os(iOS)
    /// When each episode's favourite was last read or saved here. Only a
    /// season list or an answer asked for later can replace it.
    @ObservationIgnored var episodeFavoriteCheckedAt: [String: ContinuousClock.Instant] = [:]
    #endif
    #if os(tvOS)
    @ObservationIgnored var favoriteRefreshTurn = 0
    @ObservationIgnored var favoriteRefresh: Task<Void, Never>?
    #endif
    /// Detail requests, including watched writes.
    let requests: ItemDetailRequests

    init(requests: ItemDetailRequests = .live) {
        self.requests = requests
    }

    // MARK: - Cache paint

    /// Paints what the response cache already holds, without waiting. Also
    /// the first step of every load.
    func hydrateFromCache(contentId: String) {
        let cache = ResponseCache.shared
        if detail == nil, let cached = cache.get(CacheKey.itemDetail(contentId), as: ItemDetail.self) {
            #if os(tvOS)
            PosterImageCache.prefetchVisibleMovieCast(for: cached)
            if Self.isLeaf(cached), let watch = cache.get(CacheKey.itemWatchDetail(contentId), as: WatchDetail.self) {
                detail = Self.merging(watch, into: cached)
            } else {
                detail = cached
            }
            #elseif os(iOS)
            detail = cached
            #endif
            isWatched = cached.userData?.played ?? false
            if cached.type == "series" {
                seriesIdInUse = contentId
            } else if cached.type == "season" || cached.type == "episode", let seriesId = cached.seriesId {
                seriesIdInUse = seriesId
            }
        }

        if let state = cache.get(CacheKey.itemUserState(contentId), as: UserItemState.self) {
            isFavorite = state.isFavorite
            inWatchlist = state.inWatchlist
        }

        if let seriesId = seriesIdInUse, seasons.isEmpty,
           let cachedSeasons = cache.get(CacheKey.itemSeasons(seriesId), as: SeasonsResponse.self) {
            seasons = cachedSeasons.seasons.sortedForDisplay()
        }

        #if os(tvOS)
        if let resume = initialResumeSeasonNumber, selectedSeason?.seasonNumber != resume {
            selectedSeason = nil
            episodes = []
        }
        #endif

        if let detail, let seriesId = seriesIdInUse, selectedSeason == nil {
            #if os(tvOS)
            if detail.type == "series" {
                selectedSeason = preferredInitialSeason(seasons: seasons)
            } else if let number = detail.seasonNumber {
                selectedSeason = seasons.first { $0.seasonNumber == number }
            }
            let paintsSelectedPage = true
            #elseif os(iOS)
            if detail.type == "series" {
                if let resume = initialResumeSeasonNumber {
                    selectedSeason = seasons.first { $0.seasonNumber == resume }
                }
            } else if let number = detail.seasonNumber {
                selectedSeason = seasons.first { $0.seasonNumber == number }
            }
            let paintsSelectedPage = detail.type == "series" && initialResumeSeasonNumber != nil
            #endif
            if paintsSelectedPage, let season = selectedSeason, episodes.isEmpty {
                showCachedPage(seriesId: seriesId, seasonNumber: season.seasonNumber)
            }
        }

        if let seriesId = seriesIdInUse, let detail, detail.type != "series",
           let number = detail.seasonNumber, episodes.isEmpty {
            showCachedPage(seriesId: seriesId, seasonNumber: number)
        }
    }

    /// Shows a season's cached episode page, if there is one, and keeps it
    /// as that season's page.
    private func showCachedPage(seriesId: String, seasonNumber: Int) {
        guard let cached = ResponseCache.shared.get(CacheKey.itemEpisodes(seriesId: seriesId, seasonNumber: seasonNumber),
                                                    as: EpisodesResponse.self) else { return }
        let page = Self.sortedEpisodes(cached.episodes)
        episodes = page
        episodesBySeason[seasonNumber] = page
        shownSeasonNumber = seasonNumber
        isEpisodePageConfirmed = false
    }

    // MARK: - Loading

    /// Loads the title: the cache paint, then the catalogue item (published
    /// at once), then whatever its type needs. With a resume season the
    /// season list and that season's episodes are requested alongside the
    /// catalogue item. Errors land in `error`, and only while nothing is on
    /// screen.
    func loadDetail(contentId: String, preserveSeasonSelection: Bool = false, coalescesMetadataRequests: Bool = true) async {
        // A detail page is where playback starts from, so Silo's direct
        // connection warms up here and a first Play usually finds it ready.
        // It never holds this page up, and does nothing unless the active
        // server is Silo and may use the direct path.
        requests.noteIntentToPlay()
        let pooled = coalescesMetadataRequests
        let resumeSeason = preserveSeasonSelection ? nil : initialResumeSeasonNumber

        if detail?.contentId != contentId {
            #if os(iOS)
            stopEpisodePagePrefetch()
            #endif
            episodeSeriesPosterUrl = nil
            episodeSeriesPosterThumbhash = nil
            #if os(iOS)
            episodeSeriesLogoUrl = nil
            #endif
        }

        hydrateFromCache(contentId: contentId)
        let turn = takePublishTurn()

        // The dates are asked for as soon as this is known to be a series,
        // so Play seldom has to wait for them.
        let goesByDates = resumeSeason == nil && !preserveSeasonSelection
        #if os(iOS)
        // A page that reloads has named its episode.
        let isOpening = goesByDates && episodes.isEmpty
        #else
        let isOpening = goesByDates
        #endif
        if isOpening {
            isSettlingPlay = true
            carriedSeason = nil
        }
        if goesByDates {
            dates = nil
            if detail?.type == "series", detail?.contentId == contentId { askForDates(seriesId: contentId) }
        }
        #if os(tvOS)
        // A page painted from kept data had Play ready, so it's never held up
        // longer than the dates may take, whatever else is slow.
        let holdLimit = isOpening && datesCouldChoose ? Task {
            guard (try? await Task.sleep(for: SeriesWatchDates.longest)) != nil else { return }
            isSettlingPlay = false
        } : nil
        #endif
        defer {
            #if os(tvOS)
            holdLimit?.cancel()
            #endif
            if publishTurn == turn { isSettlingPlay = false }
        }

        // Work that runs alongside the catalogue request. Leaving this scope
        // for any reason cancels whatever is still running and waits for it.
        async let structureLoaded = continueWatchingPiece(contentId: contentId, seasonNumber: resumeSeason, turn: turn)
        #if os(tvOS)
        let paintedThisTitle = detail?.contentId == contentId ? detail : nil
        let cachedFollowUpPayload = resumeSeason == nil ? paintedThisTitle : nil
        async let cachedFollowUp: Void = followUpPiece(cachedFollowUpPayload, contentId: contentId,
                                                       preserveSeasonSelection: preserveSeasonSelection, pooled: pooled)
        async let _: Void = earlyWatchDetailPiece(
            contentId: contentId, turn: turn, runs: paintedThisTitle.map { Self.isLeaf($0) } ?? false)
        #endif

        error = nil
        let changeTurnAtStart = localChangeTurn
        let watchedTurnAtStart = successfulWatchedTurn
        let leafTurnAtStart = successfulLeafWatchedTurn
        let reads = requests
        let pageDetail = requests.pageDetail()
        let asksFavorite = pageDetail == nil
        async let favoriteAnswer = asksFavorite ? Self.answer { try await reads.isFavorite(contentId) } : nil
        async let watchlistAnswer = Self.answer { try await reads.isInWatchlist(contentId) }

        var fetched: ItemDetail
        do {
            fetched = try await (pageDetail ?? requests.itemDetail)(contentId, Self.showsExtras, pooled)
        } catch {
            if Task.isCancelled || publishTurn != turn || Self.isCancellation(error) { return }
            if detail == nil { self.error = ErrorState(error) }
            return
        }

        let pageDetails = fetched.pageDetails
        fetched.pageDetails = nil

        let keepWatched = successfulWatchedTurn != watchedTurnAtStart || isWatchedWritePending
        let keepsLeafProgress = successfulLeafWatchedTurn != leafTurnAtStart
            || (isWatchedWritePending && pendingWriteCoversLeaf)
        if keepsLeafProgress, publishTurn == turn, detail?.contentId == contentId, Self.isLeaf(fetched) {
            if isWatchedWritePending, successfulLeafWatchedTurn == leafTurnAtStart {
                catalogueDuringWrite = fetched
            }
            fetched.userData = detail?.userData
        }
        // Playback details from before a watched change made here aren't
        // cached; they're asked for again.
        guard let published = publishCatalogue(fetched, watch: keepsLeafProgress ? nil : pageDetails?.watch,
                                               contentId: contentId, turn: turn, pooled: pooled) else { return }
        // A watched change made here since the request went out (or still
        // being sent) is newer than this payload's flag.
        if !keepWatched {
            isWatched = published.userData?.played ?? false
        }

        if let resumeSeason {
            let loaded = await structureLoaded
            let resumeStillWanted = !Task.isCancelled && publishTurn == turn && initialResumeSeasonNumber == resumeSeason
            if loaded, resumeStillWanted {
                initialResumeSeasonNumber = nil
            } else if !loaded, resumeStillWanted {
                // The season list or the resume season's page didn't load:
                // load the title the usual way. The resume season is still
                // set, so the season list opens on it.
                await runFollowUp(for: published, contentId: contentId,
                                  preserveSeasonSelection: preserveSeasonSelection, pooled: pooled)
            }
        } else {
            #if os(tvOS)
            if cachedFollowUpPayload != nil {
                await cachedFollowUp
            } else {
                await runFollowUp(for: published, contentId: contentId,
                                  preserveSeasonSelection: preserveSeasonSelection, pooled: pooled)
            }
            #elseif os(iOS)
            await runFollowUp(for: published, contentId: contentId,
                              preserveSeasonSelection: preserveSeasonSelection, pooled: pooled)
            #endif
        }

        let favorite = await favoriteAnswer ?? pageDetails?.isFavorite
        let watchlist = await watchlistAnswer
        if let favorite, let watchlist, detail?.contentId == contentId, localChangeTurn == changeTurnAtStart {
            isFavorite = favorite
            inWatchlist = watchlist
            ResponseCache.shared.set(UserItemState(isFavorite: favorite, inWatchlist: watchlist),
                                     for: CacheKey.itemUserState(contentId))
        }
        await finishSettlingPlay()
    }

    private func continueWatchingPiece(contentId: String, seasonNumber: Int?, turn: Int) async -> Bool {
        guard let seasonNumber else { return false }
        return await loadContinueWatchingStructure(contentId: contentId, seasonNumber: seasonNumber, detailGeneration: turn)
    }

    #if os(tvOS)
    /// The follow-up for a payload the cache paint already showed, started
    /// without waiting for the catalogue request.
    private func followUpPiece(_ payload: ItemDetail?, contentId: String, preserveSeasonSelection: Bool, pooled: Bool) async {
        guard let payload else { return }
        await runFollowUp(for: payload, contentId: contentId, preserveSeasonSelection: preserveSeasonSelection, pooled: pooled)
    }

    /// Requests the painted title's playback metadata beside the catalogue
    /// request, so the selectors fill in sooner.
    private func earlyWatchDetailPiece(contentId: String, turn: Int, runs: Bool) async {
        guard runs else { return }
        guard let watch = try? await requests.watchDetail(contentId, true),
              publishTurn == turn, !Task.isCancelled else { return }
        ResponseCache.shared.set(watch, for: CacheKey.itemWatchDetail(contentId))
        if let current = detail, current.contentId == contentId {
            detail = Self.merging(watch, into: current)
        }
    }
    #endif

    // MARK: - Publishing

    /// Takes a publish turn, which also stops the playback metadata
    /// follow-up of any earlier publish.
    @discardableResult
    func takePublishTurn() -> Int {
        publishTurn += 1
        watchDetailFollowUp?.cancel()
        watchDetailFollowUp = nil
        return publishTurn
    }

    /// Publishes a fetched catalogue item, with cached playback metadata
    /// merged in for a playable item, and starts fetching fresh playback
    /// metadata unless it came with the item (`watch`). Returns nil when a
    /// newer write has started.
    private func publishCatalogue(_ item: ItemDetail, watch fetchedWatch: WatchDetail?, contentId: String, turn: Int,
                                  pooled: Bool) -> ItemDetail? {
        guard turn == publishTurn else { return nil }
        #if os(tvOS)
        PosterImageCache.prefetchVisibleMovieCast(for: item)
        #endif
        let cache = ResponseCache.shared
        let leaf = Self.isLeaf(item)
        if leaf, let fetchedWatch { cache.set(fetchedWatch, for: CacheKey.itemWatchDetail(contentId)) }
        let published: ItemDetail
        if leaf, let watch = cache.get(CacheKey.itemWatchDetail(contentId), as: WatchDetail.self) {
            published = Self.merging(watch, into: item)
        } else {
            published = item
        }
        detail = published
        cache.set(published, for: CacheKey.itemDetail(contentId))
        if leaf, fetchedWatch == nil {
            startWatchDetailFollowUp(for: item, contentId: contentId, turn: turn, pooled: pooled)
        }
        return published
    }

    /// Fetches the playback metadata and publishes it merged into the
    /// fetched catalogue item, unless a newer write has started.
    private func startWatchDetailFollowUp(for item: ItemDetail, contentId: String, turn: Int, pooled: Bool) {
        watchDetailFollowUp?.cancel()
        watchDetailFollowUp = Task { [weak self] in
            // Once started, the task keeps the model until it ends, so the
            // merged payload still reaches the cache after the page closes
            // and a reopened page paints its version, audio and subtitle
            // rows straight away.
            guard let self else { return }
            let watch: WatchDetail
            do {
                watch = try await self.requests.watchDetail(contentId, pooled)
            } catch {
                return
            }
            ResponseCache.shared.set(watch, for: CacheKey.itemWatchDetail(contentId))
            guard !Task.isCancelled, self.publishTurn == turn else { return }
            let merged = ItemDetailViewModel.merging(watch, into: self.detail ?? item)
            self.detail = merged
            ResponseCache.shared.set(merged, for: CacheKey.itemDetail(contentId))
        }
    }

    // MARK: - Follow-up by type

    /// Loads what the page needs beyond the catalogue item: the season list
    /// for a series, the episode page and season list for a season or an
    /// episode (plus the parent series artwork for an episode). A series
    /// uses the id the page asked for, as the cache paint does.
    func runFollowUp(for item: ItemDetail, contentId: String, preserveSeasonSelection: Bool, pooled: Bool) async {
        switch item.type {
        case "series":
            seriesIdInUse = contentId
            let selectionTurn = episodeTurn
            let rememberedSeason = preserveSeasonSelection ? selectedSeason?.seasonNumber : nil
            await loadSeasonList(seriesId: contentId, autoSelect: rememberedSeason == nil, pooled: pooled)
            if selectionTurn == episodeTurn, let rememberedSeason,
               let fresh = seasons.first(where: { $0.seasonNumber == rememberedSeason }) {
                selectedSeason = fresh
            }
        case "season":
            guard let seriesId = item.seriesId, let number = item.seasonNumber else { return }
            seriesIdInUse = seriesId
            await loadEpisodes(seriesId: seriesId, seasonNumber: number, fallbackSeasonNumber: nil, pooled: pooled)
            await loadSeasonList(seriesId: seriesId, autoSelect: false, pooled: pooled)
            selectedSeason = seasons.first { $0.seasonNumber == number }
        case "episode":
            guard let seriesId = item.seriesId, let number = item.seasonNumber else { return }
            seriesIdInUse = seriesId
            async let episodePage: Void = loadEpisodes(seriesId: seriesId, seasonNumber: number, fallbackSeasonNumber: nil, pooled: pooled)
            await loadSeasonList(seriesId: seriesId, autoSelect: false, pooled: pooled)
            #if os(iOS)
            // The cards stay on a season the viewer is browsing, so its chip
            // does too.
            let browsed = selectedSeason?.seasonNumber
            selectedSeason = seasons.first { $0.seasonNumber == browsed } ?? seasons.first { $0.seasonNumber == number }
            #else
            selectedSeason = seasons.first { $0.seasonNumber == number }
            #endif
            await loadParentSeriesArtwork(seriesId: seriesId, pooled: pooled)
            await episodePage
        default:
            return
        }
    }

    /// The parent series' poster (and, on iPhone and iPad, its logo) for an
    /// episode page.
    private func loadParentSeriesArtwork(seriesId: String, pooled: Bool) async {
        let cache = ResponseCache.shared
        let series: ItemDetail
        if let cached = cache.get(CacheKey.itemDetail(seriesId), as: ItemDetail.self) {
            series = cached
        } else {
            do {
                series = try await requests.itemDetail(seriesId, false, pooled)
            } catch {
                return
            }
            cache.set(series, for: CacheKey.itemDetail(seriesId))
        }
        guard let detail, detail.type == "episode", detail.seriesId == seriesId else { return }
        episodeSeriesPosterUrl = series.posterUrl
        episodeSeriesPosterThumbhash = series.posterThumbhash
        #if os(iOS)
        episodeSeriesLogoUrl = series.logoUrl
        #endif
    }

    // MARK: - Helpers

    /// Whether this platform's detail page shows a title's own trailers
    /// and extras. Apple TV's trailer rail does; iPhone and iPad show
    /// YouTube trailers only, so they don't ask Emby or Jellyfin for them.
    nonisolated static var showsExtras: Bool {
        #if os(tvOS)
        true
        #else
        false
        #endif
    }

    /// Movies, episodes and anything else that isn't a series or a season.
    nonisolated static func isLeaf(_ item: ItemDetail) -> Bool {
        item.type != "series" && item.type != "season"
    }

    nonisolated static func sortedEpisodes(_ episodes: [EpisodeListItem]) -> [EpisodeListItem] {
        episodes.sorted { $0.episodeNumber < $1.episodeNumber }
    }

    /// The catalogue item with its playback fields taken from the watch
    /// detail. User data, overlays and trailers stay the catalogue's.
    nonisolated static func merging(_ watch: WatchDetail, into item: ItemDetail) -> ItemDetail {
        ItemDetail(
            contentId: item.contentId, type: item.type, status: item.status, title: item.title,
            sortTitle: item.sortTitle, originalTitle: item.originalTitle, originalLanguage: item.originalLanguage,
            showStatus: item.showStatus, year: item.year, overview: item.overview, tagline: item.tagline,
            runtime: item.runtime, contentRating: item.contentRating, genres: item.genres,
            ratingTmdb: item.ratingTmdb, ratingRtCritic: item.ratingRtCritic,
            ratingRtAudience: item.ratingRtAudience, imdbId: item.imdbId, tmdbId: item.tmdbId, tvdbId: item.tvdbId,
            cast: item.cast, crew: item.crew, studios: item.studios, networks: item.networks,
            countries: item.countries, releaseDate: item.releaseDate, firstAirDate: item.firstAirDate,
            lastAirDate: item.lastAirDate, posterUrl: item.posterUrl, posterThumbhash: item.posterThumbhash,
            backdropUrl: item.backdropUrl, backdropThumbhash: item.backdropThumbhash, logoUrl: item.logoUrl,
            seasonCount: item.seasonCount, seriesId: item.seriesId, seriesTitle: item.seriesTitle,
            seasonNumber: item.seasonNumber, episodeNumber: item.episodeNumber, episodeCount: item.episodeCount,
            airDate: item.airDate, isSpecials: item.isSpecials, userData: item.userData,
            versions: watch.versions, subtitles: watch.subtitles, intro: watch.intro, credits: watch.credits,
            effectiveSubtitleMode: watch.effectiveSubtitleMode,
            effectiveShowForcedSubtitles: watch.effectiveShowForcedSubtitles,
            effectiveSubtitleTrackSignature: watch.effectiveSubtitleTrackSignature,
            overlaySummary: item.overlaySummary,
            videos: item.videos, extras: item.extras,
            advisoryAge: item.advisoryAge, advisorySource: item.advisorySource)
    }

    /// A lookup's answer, or nil when it failed.
    nonisolated static func answer(_ request: @Sendable () async throws -> Bool) async -> Bool? {
        try? await request()
    }

    /// A cancelled request, however it was wrapped, isn't an error to show.
    nonisolated static func isCancellation(_ error: Error) -> Bool {
        func isCancelled(_ error: Error) -> Bool {
            error is CancellationError || (error as? URLError)?.code == .cancelled
        }
        if isCancelled(error) { return true }
        if let httpError = error as? HTTPError, case .network(let underlying) = httpError {
            return isCancelled(underlying)
        }
        return false
    }
}
