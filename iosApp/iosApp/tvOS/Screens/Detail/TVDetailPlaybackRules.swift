#if os(tvOS)
import Foundation

/// The episode or item playback starts from on each page, the selector
/// picks that stay valid for it, and the cache warming around it.
@MainActor
enum TVDetailPlaybackRules {
    // MARK: Positions and versions

    /// A saved position worth resuming: past 30 seconds and not within the
    /// last 5 seconds of a known duration.
    static func resumePosition(_ position: Double?, duration: Double?) -> Double? {
        guard let position, position.isFinite, position > 30 else { return nil }
        if let duration, duration.isFinite, duration > 0, position >= duration - 5 { return nil }
        return position
    }

    /// The version a detail would play for a file pick. `listed` is the
    /// episode's progress in a series or season page's list.
    static func effectiveVersion(of detail: ItemDetail?, filePick: Int?, listed: LeafItemUserData? = nil,
                                 memory: EditionMemory = .shared) -> FileVersion? {
        guard let detail else { return nil }
        return memory.state(contentId: detail.contentId, seriesId: detail.type == "episode" ? detail.seriesId : nil,
                            versions: detail.versions ?? [], userData: detail.userData, listed: listed)
            .version(picked: filePick, preferredQualityId: PlayerSettings.shared.preferredQuality)
    }

    /// Whether the saved position in `userData` was made on another cut than
    /// `shown`, so Play starts it at its beginning. On series and season
    /// pages `userData` is the episode list's, which is the newer.
    static func startsOver(_ shown: FileVersion?, contentId: String, seriesId: String?, versions: [FileVersion]?,
                           userData: LeafItemUserData?, memory: EditionMemory = .shared) -> Bool {
        !memory.state(contentId: contentId, seriesId: seriesId, versions: versions ?? [], userData: userData)
            .holdsPosition(shown?.fileId)
    }

    /// Keeps the cut of a file picked on `detail`'s selectors.
    static func rememberEdition(of filePick: Int?, on detail: ItemDetail?, memory: EditionMemory = .shared) {
        guard let detail else { return }
        memory.pick(filePick, contentId: detail.contentId, seriesId: detail.type == "episode" ? detail.seriesId : nil,
                    in: memory.state(of: detail))
    }

    /// Picks a cut on `detail`'s Edition button: keeps it, then hands `pick`
    /// the file pick that shows it. That's none, which leaves the file inside
    /// the cut to Auto, as on iPhone. With no saved profile to keep the cut
    /// for, it's the file Auto plays inside it, so the page still changes.
    static func chooseEdition(_ edition: String, on detail: ItemDetail?, memory: EditionMemory = .shared,
                              pick: (Int?) -> Void) {
        guard let detail else { return }
        var state = memory.state(of: detail)
        guard let file = state.file(of: edition) else { return }
        rememberEdition(of: file, on: detail, memory: memory)
        guard !memory.keepsPicks else { return pick(nil) }
        state.opening = edition
        pick(state.version(picked: nil, preferredQualityId: PlayerSettings.shared.preferredQuality)?.fileId)
    }

    /// The file Play asks for on a series or season page: the picked one,
    /// else the one the page shows. The player would otherwise choose by the
    /// quality setting, which can differ from the file being resumed.
    static func playFileID(_ pick: QueueEditionSelection, shown: FileVersion?) -> Int? {
        pick.fileID ?? shown?.fileId
    }

    /// The player page Play opens. A named file is played whatever `edition`
    /// says. If it has gone by the time it starts, another file of that cut
    /// takes its place, not the cut that was last played.
    static func playerRoute(contentId: String, fileId: Int?, audio: Int?, subtitle: Int?, fromBeginning: Bool,
                            resume: Double?, edition: String?) -> Route {
        guard let fileId else {
            return .player(contentId: contentId, startFromBeginning: fromBeginning, resumePosition: resume, edition: edition)
        }
        return .playerWithFile(contentId: contentId, fileId: fileId, audioTrackIndex: audio, subtitleTrackIndex: subtitle,
                               startFromBeginning: fromBeginning, resumePosition: resume, edition: edition)
    }

    /// An audio pick survives only as a valid track index of the version.
    static func sanitisedAudio(_ pick: Int?, version: FileVersion?) -> Int? {
        guard let pick, let version else { return nil }
        return (version.audioTracks ?? []).indices.contains(pick) ? pick : nil
    }

    /// A negative pick (subtitles off) always survives; any other pick must
    /// name one of the version's subtitle tracks.
    static func sanitisedSubtitle(_ pick: Int?, version: FileVersion?) -> Int? {
        guard let pick else { return nil }
        if pick < 0 { return pick }
        guard let version else { return nil }
        return (version.subtitleTracks ?? []).contains { $0.selectionIndex == pick } ? pick : nil
    }

    /// The OpenSubtitles context for an item, before the file is set.
    static func subtitleContext(for item: ItemDetail?) -> OpenSubtitlePlaybackContext? {
        guard let item else { return nil }
        let title = item.type == "episode" ? (item.seriesTitle ?? item.title) : item.title
        return OpenSubtitlePlaybackContext(
            contentID: item.contentId,
            generation: 0,
            query: OpenSubtitleQuery(
                title: title,
                type: item.type,
                season: item.seasonNumber,
                episode: item.episodeNumber
            )
        )
    }

    /// The episode in progress, else the first unwatched, else the first.
    static func nextUpEpisode(in episodes: [EpisodeListItem]) -> EpisodeListItem? {
        EpisodeShuffleQueue.defaultEpisode(episodes)
    }

    /// The episode Play starts on a series the viewer hasn't chosen one in:
    /// the next one of the season the page opens on, whichever season a kept
    /// model was left browsing, else of the season it shows.
    static func openingEpisode(of model: ItemDetailViewModel) -> EpisodeListItem? {
        if let season = model.playSeason(of: model.seasons),
           let page = model.episodesBySeason[season.seasonNumber],
           let episode = model.playEpisode(in: page) {
            return episode
        }
        return nextUpEpisode(in: model.episodes)
    }

    /// The episode the list opens on: Play's, or while Play waits for the
    /// dates, the one it would offer without them.
    static func listTarget(playTarget: EpisodeListItem?, activeEpisodeId: String?, of model: ItemDetailViewModel) -> EpisodeListItem? {
        if playTarget != nil || activeEpisodeId != nil || model.episodes.isEmpty { return playTarget }
        return openingEpisode(of: model)
    }

    /// The Play target once a page's first load has ended. `pinned` came from
    /// a kept or cached page, whose episode can have been watched elsewhere
    /// since. It stays when the opening season couldn't be read, rather than
    /// follow a season the viewer browsed to meanwhile. Dates that came after
    /// it was shown don't move it either: `earlier` is what it went by, and
    /// the next visit goes by the new ones.
    static func targetAfterFirstLoad(pinned: String, earlier: SeriesCarryOn? = nil, of model: ItemDetailViewModel) -> String {
        // Something started elsewhere since comes first, also on the servers
        // whose seasons don't count what's in progress.
        if let started = model.carryOn, started.after == nil, let page = model.episodesBySeason[started.season],
           started.stands(in: page) { return started.episodeId }
        if let earlier, earlier.episodeId == pinned, SeriesCarryOn.isWorthAsking(model.seasons),
           let page = model.episodesBySeason[earlier.season], earlier.stands(in: page) { return pinned }
        guard let season = ItemDetailViewModel.openingSeason(of: model.seasons),
              let page = model.episodesBySeason[season.seasonNumber],
              let usual = nextUpEpisode(in: page) else { return pinned }
        if usual.contentId == pinned { return pinned }
        return openingEpisode(of: model)?.contentId ?? usual.contentId
    }

    /// What Play hands the player for one of a series' episodes.
    struct EpisodeStart: Equatable {
        let contentId: String
        var fileId: Int?
        var audio: Int?
        var subtitle: Int?
        var fromBeginning = false
        var resume: Double?
        /// The cut that file is of, for a title with more than one.
        var edition: String?
    }

    /// Works out a series episode's file and where it starts. `detail` is the
    /// episode's playback detail, when there is one. Without one, or when it
    /// has no files, the cached watch detail says which file is shown.
    /// The progress in the page's list, `episode`, is the newer, so a cut it
    /// names is the one that opens.
    /// `selection` checks the page's track picks against that file.
    static func seriesStart(
        of episodeId: String, seriesId: String, episode: EpisodeListItem?, detail: ItemDetail?,
        filePick: Int? = nil, fromBeginning: Bool = false, memory: EditionMemory = .shared,
        selection: (FileVersion?) -> QueueEditionSelection = {
            QueueEditionSelection(selected: nil, version: $0, audio: nil, audioFileID: nil)
        }
    ) -> EpisodeStart {
        var version = detail?.contentId == episodeId
            ? effectiveVersion(of: detail, filePick: filePick, listed: episode?.userData, memory: memory) : nil
        var versions = detail?.versions
        // When the catalogue has no files, Play uses the file shown from the
        // watch cache, and track picks are checked against it.
        if version == nil, detail == nil || detail?.contentId == episodeId,
           let watch: WatchDetail = ResponseCache.shared.get(CacheKey.itemWatchDetail(episodeId)),
           watch.contentId == episodeId, !watch.versions.isEmpty {
            versions = watch.versions
            version = memory.state(
                contentId: episodeId, seriesId: seriesId, versions: watch.versions,
                userData: detail?.userData ?? watch.userData, listed: episode?.userData
            ).version(picked: filePick, preferredQualityId: PlayerSettings.shared.preferredQuality)
        }
        let fromBeginning = fromBeginning || (version != nil && startsOver(
            version, contentId: episodeId, seriesId: seriesId, versions: versions,
            userData: episode?.userData ?? detail?.userData, memory: memory
        ))
        let pick = selection(version)
        return EpisodeStart(
            contentId: episodeId,
            fileId: playFileID(pick, shown: version),
            audio: pick.audio,
            subtitle: pick.subtitle,
            fromBeginning: fromBeginning,
            resume: fromBeginning ? nil
                : resumePosition(episode?.userData?.positionSeconds, duration: episode?.userData?.durationSeconds),
            edition: PlaybackEditions.editionId(of: version, in: versions ?? [])
        )
    }

    /// The season More's Mark Season Watched changes: the Play target's,
    /// whatever season is being browsed, or the selected one while there is
    /// no Play target. Nil when that season isn't in the list.
    static func watchedMenuSeason(playTarget: EpisodeListItem?, seasons: [Season], selected: Season?) -> Season? {
        guard let playTarget else { return seasons.first { $0.contentId == selected?.contentId } }
        return seasons.first { $0.seasonNumber == playTarget.seasonNumber }
    }

    // MARK: Enrichment and warming

    /// Publish a complete state on every exit, even when the parent load
    /// reset the selectors while the catalogue request was in flight.
    static func loadSeasonNextUp(_ episodeId: String, requests: ItemDetailRequests,
                                 publish: (TVDetailNextUp) -> Void) async {
        let scope = VividCacheScope.current
        let key = CacheKey.itemDetail(episodeId)
        let cached = seasonPlaybackDetail(for: episodeId, cached: ResponseCache.shared.get(key))
            ?? cachedWatchEpisode(episodeId)
        publish(TVDetailNextUp(detail: cached, isLoading: true, isLoaded: cached != nil))

        let item = try? await requests.itemDetail(episodeId, false, true)
        guard !Task.isCancelled, scope == VividCacheScope.current else { return }
        guard let item, item.contentId == episodeId else {
            publish(TVDetailNextUp(detail: cached, isLoaded: true))
            return
        }
        if cached == nil, item.versions?.isEmpty == false {
            publish(TVDetailNextUp(detail: item, isLoaded: true))
        }
        let watch = try? await requests.watchDetail(episodeId, true)
        guard !Task.isCancelled, scope == VividCacheScope.current else { return }
        var enriched: ItemDetail?
        if let watch, watch.contentId == episodeId, !watch.versions.isEmpty {
            ResponseCache.shared.set(watch, for: CacheKey.itemWatchDetail(episodeId))
            let merged = ItemDetailViewModel.merging(watch, into: item)
            ResponseCache.shared.set(merged, for: key)
            enriched = merged
        }
        let detail = seasonPlaybackDetail(for: episodeId, enriched: enriched, cached: cached, catalogue: item)
        publish(TVDetailNextUp(detail: detail, isLoaded: true))
    }

    /// Focus prefetch can leave just the watch response for this episode.
    /// This is only for the selectors and never replaces the catalogue entry.
    static func cachedWatchEpisode(_ episodeId: String) -> ItemDetail? {
        guard let watch: WatchDetail = ResponseCache.shared.get(CacheKey.itemWatchDetail(episodeId)),
              watch.contentId == episodeId, !watch.versions.isEmpty else { return nil }
        return ItemDetail(
            contentId: episodeId, type: watch.type, status: nil, title: watch.title, sortTitle: nil,
            originalTitle: nil, originalLanguage: nil, showStatus: nil, year: watch.year, overview: watch.overview,
            tagline: nil, runtime: nil, contentRating: nil, genres: nil, ratingTmdb: nil, ratingRtCritic: nil,
            ratingRtAudience: nil, imdbId: nil, tmdbId: nil, tvdbId: nil, cast: nil, crew: nil, studios: nil,
            networks: nil, countries: nil, releaseDate: nil, firstAirDate: nil, lastAirDate: nil,
            posterUrl: nil, posterThumbhash: nil, backdropUrl: nil, backdropThumbhash: nil, logoUrl: nil,
            seasonCount: nil, seriesId: watch.seriesId, seriesTitle: watch.seriesTitle,
            seasonNumber: watch.seasonNumber, episodeNumber: watch.episodeNumber, episodeCount: nil,
            airDate: nil, isSpecials: nil, userData: watch.userData, versions: watch.versions,
            subtitles: watch.subtitles, intro: watch.intro, credits: watch.credits,
            effectiveSubtitleMode: watch.effectiveSubtitleMode,
            effectiveShowForcedSubtitles: watch.effectiveShowForcedSubtitles,
            effectiveSubtitleTrackSignature: watch.effectiveSubtitleTrackSignature, overlaySummary: nil
        )
    }

    /// A missing or empty watch response must not clear the season's selectors.
    static func seasonPlaybackDetail(for episodeId: String, enriched: ItemDetail? = nil,
                                     cached: ItemDetail?, catalogue: ItemDetail? = nil) -> ItemDetail? {
        for case let detail? in [enriched, cached, catalogue] where detail.contentId == episodeId {
            if detail.versions?.isEmpty == false { return detail }
        }
        return catalogue?.contentId == episodeId ? catalogue : nil
    }

    /// The item with its playback fields (versions, subtitles, intro,
    /// credits and the effective subtitle settings) from its watch detail.
    /// A series comes back unchanged; any failure gives nil.
    static func enrich(_ item: ItemDetail, watch: WatchDetail? = nil) async -> ItemDetail? {
        guard item.type != "series" else { return item }
        do {
            let watchDetail: WatchDetail
            if let watch {
                watchDetail = watch
            } else {
                watchDetail = try await MetadataRequestPool.shared.watchDetail(contentId: item.contentId)
            }
            ResponseCache.shared.set(watchDetail, for: CacheKey.itemWatchDetail(item.contentId))
            return ItemDetail(
                contentId: item.contentId,
                type: item.type,
                status: item.status,
                title: item.title,
                sortTitle: item.sortTitle,
                originalTitle: item.originalTitle,
                originalLanguage: item.originalLanguage,
                showStatus: item.showStatus,
                year: item.year,
                overview: item.overview,
                tagline: item.tagline,
                runtime: item.runtime,
                contentRating: item.contentRating,
                genres: item.genres,
                ratingTmdb: item.ratingTmdb,
                ratingRtCritic: item.ratingRtCritic,
                ratingRtAudience: item.ratingRtAudience,
                imdbId: item.imdbId,
                tmdbId: item.tmdbId,
                tvdbId: item.tvdbId,
                cast: item.cast,
                crew: item.crew,
                studios: item.studios,
                networks: item.networks,
                countries: item.countries,
                releaseDate: item.releaseDate,
                firstAirDate: item.firstAirDate,
                lastAirDate: item.lastAirDate,
                posterUrl: item.posterUrl,
                posterThumbhash: item.posterThumbhash,
                backdropUrl: item.backdropUrl,
                backdropThumbhash: item.backdropThumbhash,
                logoUrl: item.logoUrl,
                seasonCount: item.seasonCount,
                seriesId: item.seriesId,
                seriesTitle: item.seriesTitle,
                seasonNumber: item.seasonNumber,
                episodeNumber: item.episodeNumber,
                episodeCount: item.episodeCount,
                airDate: item.airDate,
                isSpecials: item.isSpecials,
                userData: item.userData,
                versions: watchDetail.versions,
                subtitles: watchDetail.subtitles,
                intro: watchDetail.intro,
                credits: watchDetail.credits,
                effectiveSubtitleMode: watchDetail.effectiveSubtitleMode,
                effectiveShowForcedSubtitles: watchDetail.effectiveShowForcedSubtitles,
                effectiveSubtitleTrackSignature: watchDetail.effectiveSubtitleTrackSignature,
                overlaySummary: item.overlaySummary,
                videos: item.videos,
                extras: item.extras,
                advisoryAge: item.advisoryAge,
                advisorySource: item.advisorySource
            )
        } catch {
            return nil
        }
    }

    /// Caches playable details for the episodes either side of the Play
    /// target, so moving Play along the season starts without a wait.
    static func warmNeighbours(of episodeId: String, in episodes: [EpisodeListItem]) async {
        guard let index = episodes.firstIndex(where: { $0.contentId == episodeId }) else { return }
        for position in [index - 1, index + 1] where episodes.indices.contains(position) {
            guard !Task.isCancelled else { return }
            let id = episodes[position].contentId
            let key = CacheKey.itemDetail(id)
            if let cached: ItemDetail = ResponseCache.shared.get(key), !(cached.versions ?? []).isEmpty { continue }
            guard let item = try? await MetadataRequestPool.shared.itemDetail(contentId: id) else {
                if Task.isCancelled { return }
                continue
            }
            guard !Task.isCancelled else { return }
            let enriched = await enrich(item)
            guard !Task.isCancelled else { return }
            if let enriched, !(enriched.versions ?? []).isEmpty {
                ResponseCache.shared.set(enriched, for: key)
            }
        }
    }

    /// How many seasons either side of the shown one have stills warmed.
    private static let seasonsWithWarmStills = 2

    /// Loads every other season's episodes, nearest first, so the series
    /// shelf can show them before the viewer gets there. Only the nearest
    /// seasons' first stills are warmed too, behind artwork on screen.
    ///
    /// `stills` belongs to the page, which stops it when it goes. Stills
    /// still waiting from the season shown before make way for this one's.
    static func warmNeighbourSeasons(of viewModel: ItemDetailViewModel, stills: VividImagePrefetcher) async {
        guard !Task.isCancelled else { return }
        stills.replacePendingPrefetching(with: [])
        guard let detail = viewModel.detail, detail.type == "series",
              let selected = viewModel.selectedSeason,
              let selectedIndex = viewModel.seasons.firstIndex(where: { $0.contentId == selected.contentId }) else { return }
        let seriesId = detail.contentId
        let seasons = viewModel.seasons
        let order = seasons.indices
            .filter { $0 != selectedIndex }
            .sorted { (abs($0 - selectedIndex), $0) < (abs($1 - selectedIndex), $1) }
        for index in order {
            guard !Task.isCancelled else { return }
            let number = seasons[index].seasonNumber
            let key = CacheKey.itemEpisodes(seriesId: seriesId, seasonNumber: number)
            let response: EpisodesResponse
            if let cached: EpisodesResponse = ResponseCache.shared.get(key) {
                response = cached
            } else {
                guard let fetched = try? await MetadataRequestPool.shared.episodes(seriesId: seriesId, seasonNumber: number),
                      !Task.isCancelled else {
                    if Task.isCancelled { return }
                    continue
                }
                ResponseCache.shared.set(fetched, for: key)
                response = fetched
            }
            if abs(index - selectedIndex) <= seasonsWithWarmStills {
                let urls = response.episodes.prefix(6).compactMap { $0.stillUrl.flatMap { URL(string: $0) } }
                stills.startPrefetching(with: urls.map { url -> VividImageRequest in
                    var request = PosterImageCache.cardWarmRequest(for: url)
                    request.priority = .low
                    return request
                })
            }
            if viewModel.episodesBySeason[number] == nil {
                viewModel.episodesBySeason[number] = response.episodes.sorted { $0.episodeNumber < $1.episodeNumber }
            }
        }
    }

    // MARK: Completed playback

    /// What a finished playback session changes on the series page.
    struct CompletionOutcome {
        /// The new Play target, or nil to leave it.
        var activeEpisodeId: String?
        /// Whether the event waits for more pages to load.
        var staysPending: Bool
    }

    /// The episode after the ones that just finished, by the server's dates,
    /// watched before or not. Only when they ran on from the one on Play: a
    /// shuffle or the queue can finish others, and leaves Play where it was.
    static func carriedOn(from active: String?, completed: Set<String>, to carryOn: SeriesCarryOn?,
                          pages: [Int: [EpisodeListItem]]) -> String? {
        guard let active, let carryOn, let last = carryOn.after, completed.contains(last) else { return nil }
        let run = pages.keys.sorted().filter { $0 > 0 }.flatMap { pages[$0] ?? [] }
        guard let from = run.firstIndex(where: { $0.contentId == active }),
              let end = run.firstIndex(where: { $0.contentId == last }), from <= end,
              Set(run[from...end].map(\.contentId)) == completed,
              run.contains(where: { $0.contentId == carryOn.episodeId }) else { return nil }
        return carryOn.episodeId
    }

    /// Moves Play on to the next episode after one finished. Returns nil
    /// when the event changes nothing, and keeps it pending while a page it
    /// depends on hasn't loaded.
    static func completionOutcome(
        completed: Set<String>,
        activeEpisodeId: String?,
        seasons: [Season],
        pages: [Int: [EpisodeListItem]]
    ) -> CompletionOutcome? {
        let ordered = seasons.sorted { $0.seasonNumber < $1.seasonNumber }
        let slots: [[EpisodeListItem]?] = ordered.map { pages[$0.seasonNumber] }

        var startIndex = 0
        if let activeEpisodeId {
            guard let index = slots.firstIndex(where: { $0?.contains { $0.contentId == activeEpisodeId } == true }) else {
                return CompletionOutcome(activeEpisodeId: nil, staysPending: true)
            }
            startIndex = index
        }
        let remaining = Array(slots[startIndex...])
        let candidates = DetailEpisodeSequence.contiguousEpisodes(remaining)

        let concerned = activeEpisodeId == nil
            || completed.contains(activeEpisodeId ?? "")
            || candidates.contains { completed.contains($0.contentId) }
        guard concerned else { return nil }

        let hasGap = remaining.contains { $0 == nil }
        let now = Date()
        let isUnplayed: (EpisodeListItem) -> Bool = {
            $0.userData?.played != true && EpisodeShuffleQueue.canPlay($0, now: now)
        }

        // A shuffle or the queue can finish later episodes without the one
        // on Play, which is still next.
        if let activeEpisodeId, !completed.contains(activeEpisodeId),
           candidates.contains(where: { $0.contentId == activeEpisodeId && isUnplayed($0) }) {
            return CompletionOutcome(activeEpisodeId: nil, staysPending: false)
        }

        if let resuming = candidates.first(where: { $0.userData?.isInProgress == true && isUnplayed($0) }) {
            return CompletionOutcome(activeEpisodeId: resuming.contentId, staysPending: false)
        }
        if let activeEpisodeId, let activeIndex = candidates.firstIndex(where: { $0.contentId == activeEpisodeId }) {
            if let next = candidates[(activeIndex + 1)...].first(where: isUnplayed) {
                return CompletionOutcome(activeEpisodeId: next.contentId, staysPending: false)
            }
            return CompletionOutcome(activeEpisodeId: nil, staysPending: hasGap)
        }
        if activeEpisodeId == nil, let first = candidates.first(where: isUnplayed) {
            return CompletionOutcome(activeEpisodeId: first.contentId, staysPending: false)
        }
        return CompletionOutcome(activeEpisodeId: nil, staysPending: hasGap)
    }
}
#endif
