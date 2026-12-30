#if os(tvOS)
import SwiftUI

/// A series on the native page, with the continuous episode shelf. Play
/// targets one pinned episode; browsing the shelf never moves it.
struct TVSeriesDetailPage: View {
    let viewModel: ItemDetailViewModel
    let detail: ItemDetail
    let contentId: String
    let playTarget: EpisodeListItem?
    let activeEpisodeId: String?
    let nextUp: TVDetailNextUp
    let picks: TVDetailNextUpPicks
    let trailerEntries: [TrailerRailEntry]
    let actions: TVDetailPageActions
    let selectSeason: (Season) -> Void
    /// Asks again for a season list that failed.
    let retrySeasons: () -> Void
    let waitingForPlay: Bool
    let waitForPlay: () -> Void
    /// The entry page resolves the file and audio when Play is pressed.
    let playEpisode: (String, Bool) -> Void
    /// Plays the series' episodes in a random order.
    let shuffle: () -> Void

    @ObservedObject private var profilePrefs = ProfilePrefsStore.shared
    @FocusState private var heroFocus: TVDetailHeroFocus?
    @Namespace private var scope
    @AppStorage(TVDetailPageStyle.storageKey) private var pageStyle = TVDetailPageStyle.defaultValue
    @AppStorage(TVDetailExtrasStyle.storageKey) private var extrasStyle = TVDetailExtrasStyle.defaultValue
    @State private var playHadFocus = false
    /// The opening screen's button last focused.
    @State private var lastAction: TVDetailHeroFocus = .play
    @State private var actionHadFocusWithoutTarget = false
    @State private var shelfRetryHadFocus = false
    /// The viewer moved off Play while it waited for the server's dates, so
    /// naming its episode doesn't pull focus back.
    @State private var leftWaitingPlay = false
    @State private var tmdbRating: TMDbRatingResult?
    @State private var offersMoreSeasons = false
    @Environment(AppRouter.self) private var router
    @Environment(EpisodeReveals.self) private var reveals: EpisodeReveals?

    var body: some View {
        let playback = playbackInputs
        TVDetailNativeShell(
            backdropUrl: detail.backdropUrl,
            backdropThumbhash: detail.backdropThumbhash,
            logoUrl: detail.logoUrl,
            title: detail.title,
            pinsLogo: pageStyle == .original,
            isCentred: pageStyle == .centreStage,
            isList: extrasStyle == .list
        ) { showcase in
            switch pageStyle {
            case .centreStage: centredHero(showcase: showcase, playback: playback)
            case .original: originalHero(showcase: showcase, playback: playback)
            }
        } shelves: {
            switch extrasStyle {
            case .shelves: shelves(playback: playback)
            case .list: listPage(playback: playback)
            }
        }
        .focusScope(scope)
        .defaultFocus($heroFocus, pageStyle == .centreStage || extrasStyle == .list ? lastAction : .play, priority: .userInitiated)
        // Centre Stage's own row does this. Original's tabs sit to the right,
        // so the nearest button would be More.
        .modifier(TVDetailLastButton(isEnabled: pageStyle == .original && extrasStyle == .list,
                                     target: returnAction, focus: $heroFocus, lastAction: $lastAction))
        .onChange(of: heroFocus) { old, focus in
            if old == .play, focus != .play, viewModel.isChoosingEpisode { leftWaitingPlay = true }
            guard let focus, focus.isActionRow else { return }
            if focus == .play {
                playHadFocus = true
            } else if playTarget == nil, old?.isActionRow != true {
                // Only focus entering the row counts, not a move along it.
                actionHadFocusWithoutTarget = true
            }
        }
        .task(id: "\(contentId)|\(TVTMDbStore.shared.contextKey)", priority: .utility) {
            await loadRating()
        }
        .checksForMoreSeasons(
            tmdbId: detail.tmdbId.flatMap(Int.init),
            isPageLoaded: !viewModel.episodes.isEmpty || viewModel.isEpisodePageConfirmed,
            offers: $offersMoreSeasons
        )
    }

    // MARK: Playback inputs

    private struct PlaybackInputs {
        /// The Play target's playback detail, if loaded or cached.
        let matching: ItemDetail?
        /// The detail `versions` came from, for choosing an edition.
        let listed: ItemDetail?
        let versions: [FileVersion]
        let current: FileVersion?
    }

    private var playbackInputs: PlaybackInputs {
        let matching = matchingDetail
        let listed = Self.listedDetail(matching: matching, target: playTarget)
        let versions = listed?.versions ?? []
        let current = EditionMemory.shared.state(
            contentId: playTarget?.contentId ?? "", seriesId: detail.contentId,
            versions: versions, userData: matching?.userData ?? listed?.userData, listed: playTarget?.userData
        ).version(picked: picks.fileId, preferredQualityId: PlayerSettings.shared.preferredQuality)
        return PlaybackInputs(matching: matching, listed: listed, versions: versions, current: current)
    }

    private var matchingDetail: ItemDetail? {
        guard let playTarget else { return nil }
        if let detail = nextUp.detail, detail.contentId == playTarget.contentId { return detail }
        return ResponseCache.shared.get(CacheKey.itemDetail(playTarget.contentId))
    }

    private static func listedDetail(matching: ItemDetail?, target: EpisodeListItem?) -> ItemDetail? {
        if let matching, matching.versions?.isEmpty == false { return matching }
        return target.flatMap { TVDetailPlaybackRules.cachedWatchEpisode($0.contentId) }
    }

    /// The position Play resumes `episode` from, when it belongs to the cut
    /// shown.
    private func resumePosition(_ episode: EpisodeListItem) -> Double? {
        let inputs = playbackInputs
        guard episode.contentId != playTarget?.contentId || !TVDetailPlaybackRules.startsOver(
            inputs.current, contentId: episode.contentId, seriesId: detail.contentId, versions: inputs.versions,
            userData: episode.userData ?? inputs.matching?.userData
        ) else { return nil }
        return TVDetailPlaybackRules.resumePosition(episode.userData?.positionSeconds, duration: episode.userData?.durationSeconds)
    }

    private var playAction: TVDetailPlayAction {
        guard let target = playTarget else {
            return TVDetailPlayAction(title: nil, subtitle: nil, progress: nil, offersStartOver: false, play: waitForPlay, startOver: {},
                                      shuffle: shuffle, waiting: waitingForPlay)
        }
        let season = String(target.seasonNumber)
        let episode = String(target.episodeNumber)
        let resume = resumePosition(target)
        let title = resume != nil
            ? String(localized: "Resume S\(season):E\(episode)")
            : String(localized: "Play S\(season):E\(episode)")
        let progress = ResumePresentation(
            position: resume,
            duration: target.userData?.durationSeconds,
            episodeLabel: TVDetailEpisodeCode.spaced(season: target.seasonNumber, episode: target.episodeNumber)
        )
        return TVDetailPlayAction(
            title: title,
            subtitle: nil,
            progress: progress,
            offersStartOver: resume != nil,
            play: { playEpisode(target.contentId, false) },
            startOver: { playEpisode(target.contentId, true) },
            shuffle: shuffle
        )
    }

    // MARK: Hero

    private func selectorInputs(_ playback: PlaybackInputs) -> TVDetailSelectorInputs {
        TVDetailSelectorInputs(
            seriesID: detail.contentId,
            version: playback.current,
            subtitleContext: TVDetailPlaybackRules.subtitleContext(for: playback.matching),
            audioPick: picks.audio,
            subtitlePick: picks.subtitle,
            onAudio: picks.pickAudio,
            onSubtitle: picks.pickSubtitle
        )
    }

    private func centredHero(showcase: CGFloat, playback: PlaybackInputs) -> some View {
        let selectors = selectorInputs(playback)
        return TVDetailCentredHero(
            height: showcase,
            facts: TVHeroMetadata.genreTokens(detail)
                + TVHeroMetadata.releaseFacts(year: detail.year, runtime: nil)
                + TVHeroMetadata.seriesHeadingFacts(
                    detail: detail,
                    seasons: viewModel.seasons,
                    selectedSeason: viewModel.selectedSeason,
                    selectedEpisodes: viewModel.episodes,
                    isLoadingEpisodes: viewModel.isLoadingEpisodes || viewModel.episodes.isEmpty,
                    pages: viewModel.episodesBySeason
                ),
            contentRating: TVHeroMetadata.contentRating(detail),
            advisory: SiloAdvisoryAge.label(for: detail),
            overview: detail.overview,
            synopsisEnabled: playHadFocus || actionHadFocusWithoutTarget,
            credits: TVDetailCentredCredits(
                credit: TVHeroMetadata.openingCredit(detail),
                quality: TVHeroMetadata.openingQuality(
                    playback.current,
                    summary: picks.fileId == nil ? (playback.matching?.overlaySummary ?? detail.overlaySummary) : nil,
                    sound: selectors.soundLabel
                ),
                tmdbScore: tmdbRating?.value(for: contentId)
            ),
            play: playAction,
            edition: TVDetailEditionInputs(versions: playback.versions, current: playback.current,
                                           onChoose: { picks.pickEdition($0, playback.listed) }),
            shuffle: TVDetailShuffleInputs(
                episodeCount: shuffleCount,
                action: shuffle
            ),
            selectors: selectors,
            inWatchlist: viewModel.inWatchlist,
            onToggleWatchlist: actions.toggleWatchlist,
            versionLabel: TVDetailVersionMenu.pickedLabel(versions: playback.versions, pick: picks.fileId),
            focus: $heroFocus,
            scope: scope,
            claimKey: TVDetailFocusClaimKey(pageKey: contentId, isReleased: shelfRetryHadFocus || leftWaitingPlay),
            lastAction: $lastAction
        ) {
            moreMenu(playback)
        }
    }

    private var seriesTypeLabel: String {
        String(localized: "series.typeLabel", defaultValue: "Series", comment: "Media type label for a single series")
    }

    private func originalHero(showcase: CGFloat, playback: PlaybackInputs) -> some View {
        let advisory = SiloAdvisoryAge.label(for: detail)
        return TVDetailHeroPanel(
            layout: .showcase(height: showcase),
            poster: TVDetailHeroPoster(url: detail.posterUrl, thumbhash: detail.posterThumbhash),
            // The shell pins the logo over the page.
            logo: nil,
            headingRoom: advisory == nil ? 0 : TVDetailCompactHeading.advisoryRoom,
            creditLine: TVHeroMetadata.creditLine(detail)
        ) {
            TVDetailCompactPrimary(
                headingTokens: [seriesTypeLabel] + TVHeroMetadata.seriesHeadingFacts(
                    detail: detail,
                    seasons: viewModel.seasons,
                    selectedSeason: viewModel.selectedSeason,
                    selectedEpisodes: viewModel.episodes,
                    isLoadingEpisodes: viewModel.isLoadingEpisodes || viewModel.episodes.isEmpty,
                    pages: viewModel.episodesBySeason
                ),
                genres: TVHeroMetadata.genreTokens(detail),
                contentRating: TVHeroMetadata.contentRating(detail),
                advisory: advisory,
                overview: detail.overview,
                synopsisEnabled: playHadFocus || actionHadFocusWithoutTarget,
                focus: $heroFocus
            )
        } summary: {
            TVDetailTechnicalRow(
                releaseFacts: TVHeroMetadata.releaseFacts(
                    year: detail.year,
                    runtime: PlaybackEditions.runtimeMinutes(
                        version: playback.current, versions: playback.versions,
                        fallback: playTarget?.runtime ?? detail.runtime
                    )
                ) + PlaybackEditions.shownLabel(versions: playback.versions, current: playback.current),
                badges: TVHeroMetadata.sourceBadges(
                    playback.current,
                    summary: picks.fileId == nil ? (playback.matching?.overlaySummary ?? detail.overlaySummary) : nil
                ),
                tmdbScore: tmdbRating?.value(for: contentId)
            )
        } actions: {
            TVDetailActionRow(
                play: playAction,
                edition: TVDetailEditionInputs(versions: playback.versions, current: playback.current,
                                               onChoose: { picks.pickEdition($0, playback.listed) }),
                selectors: selectorInputs(playback),
                inWatchlist: viewModel.inWatchlist,
                onToggleWatchlist: actions.toggleWatchlist,
                focus: $heroFocus,
                scope: scope,
                claimKey: TVDetailFocusClaimKey(pageKey: contentId, isReleased: shelfRetryHadFocus || leftWaitingPlay)
            ) {
                moreMenu(playback)
            }
        }
    }

    /// How many episodes Shuffle has to pick from, once every regular season
    /// has loaded. Zero, which shows no number, until then.
    private var shuffleCount: Int {
        let regular = viewModel.seasons.map(\.seasonNumber).filter { $0 > 0 }
        let pages = loadedPages
        guard !regular.isEmpty, regular.allSatisfy({ pages[$0] != nil }) else { return 0 }
        return EpisodeShuffleQueue.playable(regular.flatMap { pages[$0] ?? [] }).count
    }

    @ViewBuilder
    private func moreMenu(_ playback: PlaybackInputs) -> some View {
        TVDetailVersionMenu(versions: playback.versions, current: playback.current, pick: picks.fileId,
                            onPick: picks.pickVersion)
        if let target = playTarget, resumePosition(target) != nil {
            TVDetailMoreMenuRows.startOver { playEpisode(target.contentId, true) }
        }
        if let playTarget {
            TVQueueMenuRows(episode: viewModel.playTitleHiddenIfNeeded(playTarget, reveals: reveals))
        }
        // Centre Stage has a Shuffle button instead.
        if pageStyle == .original {
            TVDetailMoreMenuRows.shuffle(action: shuffle)
        }
        TVDetailMoreMenuRows.favorite(isFavorite: viewModel.isFavorite, action: actions.toggleFavorite)
        TVDetailMoreMenuRows.addToLive(seriesID: detail.contentId, title: detail.title, posterURL: detail.posterUrl,
                                       posterThumbhash: detail.posterThumbhash)
        if let target = playTarget {
            let played = target.userData?.played ?? false
            TVDetailMoreMenuRows.episodeWatched(isWatched: played) {
                Task { _ = await actions.setEpisodeWatched(target.contentId, !played) }
            }
        }
        if let season = TVDetailPlaybackRules.watchedMenuSeason(
            playTarget: playTarget, seasons: viewModel.seasons, selected: viewModel.selectedSeason
        ) {
            // The season and its new state are fixed here, so a reload while
            // the menu is open can't aim the press at another season.
            let played = season.userData?.played ?? false
            TVDetailMoreMenuRows.seasonWatched(isWatched: played) {
                Task { _ = await viewModel.setSeasonWatched(contentId: season.contentId, played: !played) }
            }
        }
        TVDetailMoreMenuRows.seriesWatched(isWatched: viewModel.isWatched, action: actions.toggleWatched)
        if offersMoreSeasons, let tmdbId = detail.tmdbId.flatMap(Int.init) {
            TVDetailMoreMenuRows.requestMoreSeasons {
                router.navigate(to: .requestDetail(mediaType: .series, tmdbId: tmdbId))
            }
        }
    }

    // MARK: Shelves

    /// The loaded pages with the selected season's current list in its slot
    /// and its upcoming episodes, with spoilers covered.
    private var shelfPages: [Int: [EpisodeListItem]] {
        let upcoming = viewModel.shownUpcoming
        var pages = UpcomingEpisodes.joined(loadedPages, with: upcoming)
        let settings = PlayerSettings.shared
        let scope = settings.episodeSpoilerScope
        if scope != .off {
            let position = EpisodeSpoilerPolicy.position(EpisodeSpoilerPolicy.position(
                for: scope, seasons: viewModel.seasons, pages: loadedPages, upcoming: upcoming
            ), offering: viewModel.standingCarryOn)
            pages = EpisodeSpoilerPolicy.cover(
                pages, after: position, hiding: settings.episodeSpoilerContent, hidingTitles: settings.hidesEpisodeTitles,
                revealed: reveals?.episodeIds ?? []
            )
        }
        return pages
    }

    private var loadedPages: [Int: [EpisodeListItem]] { viewModel.loadedEpisodePages }

    /// With descriptions hidden, the seasons the viewer hasn't reached, which
    /// show the series synopsis instead of their own.
    private var futureSeasonIDs: Set<String> {
        let settings = PlayerSettings.shared
        guard settings.hideFutureEpisodeSpoilers, settings.episodeSpoilerContent.hidesDescriptions else { return [] }
        let future = EpisodeSpoilerPolicy.futureSeasonIDs(
            seasons: viewModel.seasons, pages: loadedPages, upcoming: viewModel.shownUpcoming
        )
        guard let reached = viewModel.standingCarryOn?.season else { return future }
        return future.subtracting(viewModel.seasons.filter { $0.seasonNumber <= reached }.map(\.contentId))
    }

    /// Where the list opens, which Play can still be waiting to name.
    private var listTarget: EpisodeListItem? {
        TVDetailPlaybackRules.listTarget(playTarget: playTarget, activeEpisodeId: activeEpisodeId, of: viewModel)
    }

    private func shelves(playback: PlaybackInputs) -> some View {
        VStack(alignment: .leading, spacing: TVDetailHeroLayout.sectionSpacing) {
            TVSeriesEpisodeShelf(
                seasons: viewModel.seasons,
                pages: shelfPages,
                failedSeasonNumber: viewModel.missingSeasonNumber ?? viewModel.failedSeasonNumber,
                selectedSeason: viewModel.selectedSeason,
                seriesPosterUrl: detail.posterUrl,
                seriesOverview: detail.overview,
                futureSeasonIDs: futureSeasonIDs,
                currentEpisodeId: activeEpisodeId,
                playTarget: listTarget,
                isActionRowFocused: heroFocus?.isActionRow == true,
                favoriteStates: viewModel.episodeFavoriteStates,
                onSelectSeason: selectSeason,
                onRetrySeasons: viewModel.seasonListFailed && viewModel.seasons.isEmpty ? retrySeasons : nil,
                onRetryFocused: { shelfRetryHadFocus = true },
                onPlayEpisode: { id in playEpisode(id, false) },
                onSetWatched: actions.setEpisodeWatched,
                onSetFavorite: actions.setEpisodeFavorite
            )
            TVDetailTrailersRail(entries: trailerEntries, onSelect: actions.selectTrailer)
            if CastCrewGrouping.hasPeople(cast: detail.cast, crew: detail.crew) {
                TVDetailSection(title: "Cast & Crew") {
                    TVCastAndCrewRail(cast: detail.cast ?? [], crew: detail.crew ?? [], onSelectPerson: actions.selectPerson)
                }
            }
            TVMoreLikeThisSection(sourceId: contentId, sourceDetail: detail, onSelect: actions.selectItem)
            TVDetailSection(title: "Media Information") {
                if nextUp.isLoading {
                    ProgressView()
                } else {
                    DetailMediaSection(version: playback.current)
                }
            }
        }
    }

    // MARK: List

    /// Where the list hands focus back to: the button last used, or Play when
    /// that has gone or can't be used, as when the next episode has only one
    /// edition or its file is still loading.
    private var returnAction: TVDetailHeroFocus {
        let playback = playbackInputs
        switch lastAction {
        case .edition where TVDetailEditionInputs(versions: playback.versions, current: playback.current, onChoose: { _ in }) == nil:
            return .play
        case .tracks, .audio, .subtitles:
            return playback.current == nil ? .play : lastAction
        default:
            return lastAction
        }
    }

    private func listPage(playback: PlaybackInputs) -> some View {
        TVDetailListPage(
            detail: detail,
            contentId: contentId,
            isCentred: pageStyle == .centreStage,
            isHeroFocused: heroFocus != nil,
            trailerEntries: trailerEntries,
            version: playback.current,
            isLoadingVersion: nextUp.isLoading,
            runtime: nil,
            tmdbScore: tmdbRating?.value(for: contentId),
            actions: actions,
            onFocused: { if !shelfRetryHadFocus { shelfRetryHadFocus = true } },
            onLeave: { heroFocus = returnAction }
        ) { focus in
            TVDetailListEpisodes(
                seasons: viewModel.seasons,
                pages: shelfPages,
                failedSeasonNumber: viewModel.missingSeasonNumber ?? viewModel.failedSeasonNumber,
                selectedSeason: viewModel.selectedSeason,
                seriesPosterUrl: detail.posterUrl,
                seriesOverview: detail.overview,
                futureSeasonIDs: futureSeasonIDs,
                currentEpisodeId: activeEpisodeId,
                playTarget: listTarget,
                favoriteStates: viewModel.episodeFavoriteStates,
                focus: focus,
                onSelectSeason: selectSeason,
                onRetrySeasons: viewModel.seasonListFailed && viewModel.seasons.isEmpty ? retrySeasons : nil,
                onPlayEpisode: playEpisode,
                onSetWatched: actions.setEpisodeWatched,
                onSetFavorite: actions.setEpisodeFavorite
            )
        }
    }

    // MARK: Loads

    private func loadRating() async {
        let store = TVTMDbStore.shared
        let context = store.contextKey
        let rating = try? await store.rating(for: detail)
        guard !Task.isCancelled else { return }
        tmdbRating = rating.map { TMDbRatingResult(contentId: contentId, context: context, value: $0) }
    }
}
#endif
