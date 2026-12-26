#if os(tvOS)
import SwiftUI

/// A movie on the native page, or any other single item (an episode that
/// couldn't open its series, for one) on the older scrolling layout.
struct TVMovieDetailPage: View {
    let viewModel: ItemDetailViewModel
    let detail: ItemDetail
    let contentId: String
    /// An episode's series, for its logo, title and cast.
    let supportingDetail: ItemDetail?
    let trailerEntries: [TrailerRailEntry]
    let actions: TVDetailPageActions
    /// Plays the item, from the beginning when true.
    let play: (Bool) -> Void
    let pickVersion: (Int?) -> Void
    /// Takes the ID of the edition chosen.
    let pickEdition: (String) -> Void
    let pickAudio: (Int?) -> Void
    let pickSubtitle: (Int?) -> Void
    let selectEpisode: (String) -> Void
    let playEpisodeShortcut: (String) -> Void

    @ObservedObject private var profilePrefs = ProfilePrefsStore.shared
    @FocusState private var heroFocus: TVDetailHeroFocus?
    @Namespace private var scope
    @AppStorage(TVDetailPageStyle.storageKey) private var pageStyle = TVDetailPageStyle.defaultValue
    @AppStorage(TVDetailExtrasStyle.storageKey) private var extrasStyle = TVDetailExtrasStyle.defaultValue
    @State private var playHadFocus = false
    /// The opening screen's button last focused.
    @State private var lastAction: TVDetailHeroFocus = .play
    @State private var collectionRow: MovieCollectionRowStore.Row?
    @State private var tmdbRating: TMDbRatingResult?
    @State private var focusedEpisodeId: String?
    @State private var moreLikeThisFocused = false
    @State private var retryHadFocus = false

    var body: some View {
        Group {
            if detail.type == "movie" {
                nativeLayout
            } else {
                olderLayout
            }
        }
        .task(id: collectionKey, priority: .utility) {
            await loadCollection()
        }
        .onChange(of: heroFocus) { _, focus in
            if focus == .play { playHadFocus = true }
        }
    }

    // MARK: Playback inputs

    private var versions: [FileVersion] { detail.versions ?? [] }

    private var currentVersion: FileVersion? {
        TVDetailPlaybackRules.effectiveVersion(of: detail, filePick: viewModel.preferredVersionFileId)
    }

    /// The shown version's runtime when the title's cuts differ in length.
    private var shownRuntime: Int? {
        PlaybackEditions.runtimeMinutes(version: currentVersion, versions: versions, fallback: detail.runtime)
    }

    /// The shown version's edition, after the runtime, when the title has
    /// more than one (Theatrical and Extended, say).
    private var shownEdition: [String] {
        PlaybackEditions.shownLabel(versions: versions, current: currentVersion)
    }

    private var selectorInputs: TVDetailSelectorInputs {
        TVDetailSelectorInputs(
            seriesID: detail.type == "episode" ? detail.seriesId : nil,
            version: currentVersion,
            subtitleContext: TVDetailPlaybackRules.subtitleContext(for: detail),
            audioPick: QueueEditionSelection(
                selected: viewModel.preferredVersionFileId, version: currentVersion,
                audio: viewModel.preferredAudioTrackIndex, audioFileID: viewModel.preferredAudioFileID
            ).audio,
            subtitlePick: viewModel.preferredSubtitleTrackIndex,
            onAudio: pickAudio,
            onSubtitle: pickSubtitle
        )
    }

    /// The saved position behind Play's title, its progress label and
    /// whether it offers Start Over, when it belongs to the cut shown. Play
    /// itself resumes from `TVDetailPlaybackRules.resumePosition`.
    private var resumePosition: Double? {
        guard !TVDetailPlaybackRules.startsOver(
            currentVersion, contentId: detail.contentId, seriesId: detail.type == "episode" ? detail.seriesId : nil,
            versions: versions, userData: detail.userData
        ) else { return nil }
        guard let position = detail.userData?.positionSeconds, position > 30 else { return nil }
        if let duration = detail.userData?.durationSeconds, duration > 0, position >= duration - 5 { return nil }
        return position
    }

    private var playAction: TVDetailPlayAction {
        let resume = resumePosition
        return TVDetailPlayAction(
            title: resume.map { String(localized: "Resume \(PlayerTimeFormatter.formatHMS($0))") } ?? String(localized: "Play"),
            subtitle: nil,
            progress: resume.flatMap { ResumePresentation(position: $0, duration: detail.userData?.durationSeconds) },
            offersStartOver: resume != nil,
            play: { play(false) },
            startOver: { play(true) }
        )
    }

    private var actionRow: some View {
        TVDetailActionRow(
            play: playAction,
            edition: editionInputs,
            selectors: selectorInputs,
            inWatchlist: viewModel.inWatchlist,
            onToggleWatchlist: actions.toggleWatchlist,
            focus: $heroFocus,
            scope: scope,
            claimKey: TVDetailFocusClaimKey(pageKey: contentId)
        ) {
            moreMenu
        }
    }

    @ViewBuilder
    private var moreMenu: some View {
        TVDetailVersionMenu(versions: versions, current: currentVersion, pick: viewModel.preferredVersionFileId,
                            onPick: pickVersion)
        if resumePosition != nil {
            TVDetailMoreMenuRows.startOver { play(true) }
        }
        if EpisodeShuffleQueue.canQueueDetail(type: detail.type, airDate: detail.airDate ?? detail.releaseDate,
                                              hasFiles: detail.versions.map { !$0.isEmpty }) {
            TVQueueMenuRows(episode: nil)
        }
        TVDetailMoreMenuRows.favorite(isFavorite: viewModel.isFavorite, action: actions.toggleFavorite)
        if detail.type == "episode" {
            TVDetailMoreMenuRows.episodeWatched(isWatched: viewModel.isWatched, action: actions.toggleWatched)
        } else if !hasWatchedButton {
            TVDetailMoreMenuRows.titleWatched(isWatched: viewModel.isWatched, action: actions.toggleWatched)
        }
        if let seriesId = detail.seriesId {
            if let season = detail.seasonNumber, season > 0 {
                TVDetailMoreMenuRows.goToSeason { actions.selectItem("\(seriesId)-S\(season)") }
            }
            TVDetailMoreMenuRows.goToSeries { actions.selectItem(seriesId) }
        }
    }

    private var editionInputs: TVDetailEditionInputs? {
        TVDetailEditionInputs(versions: versions, current: currentVersion, onChoose: pickEdition)
    }

    /// A movie with one edition has Watched beside Watchlist, not in More.
    private var hasWatchedButton: Bool { detail.type == "movie" && pageStyle == .centreStage && editionInputs == nil }

    // MARK: Native layout

    private var nativeLayout: some View {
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
            case .centreStage: centredHero(showcase: showcase)
            case .original: originalHero(showcase: showcase)
            }
        } shelves: {
            switch extrasStyle {
            case .shelves:
                VStack(alignment: .leading, spacing: TVDetailHeroLayout.sectionSpacing) {
                    TVDetailTrailersRail(entries: trailerEntries, onSelect: actions.selectTrailer)
                    castSection(cast: detail.cast ?? [], crew: detail.crew ?? [])
                    TVMoreLikeThisSection(sourceId: contentId, sourceDetail: detail, onSelect: actions.selectItem)
                    collectionSection
                    mediaSection
                }
            case .list:
                TVDetailListPage<EmptyView>(
                    detail: detail,
                    contentId: contentId,
                    isCentred: pageStyle == .centreStage,
                    isHeroFocused: heroFocus != nil,
                    trailerEntries: trailerEntries,
                    collection: collectionRow,
                    version: currentVersion,
                    runtime: shownRuntime,
                    tmdbScore: tmdbRating?.value(for: contentId),
                    actions: actions,
                    onLeave: { heroFocus = returnAction },
                    episodes: nil
                )
            }
        }
        .focusScope(scope)
        .defaultFocus($heroFocus, pageStyle == .centreStage || extrasStyle == .list ? lastAction : .play, priority: .userInitiated)
        // Centre Stage's own row does this. Original's tabs sit to the right,
        // so the nearest button would be More.
        .modifier(TVDetailLastButton(isEnabled: pageStyle == .original && extrasStyle == .list,
                                     target: returnAction, focus: $heroFocus, lastAction: $lastAction))
        .onPlayPauseCommand {
            play(false)
        }
        .task(id: "\(contentId)|\(TVTMDbStore.shared.contextKey)", priority: .utility) {
            await loadRating()
        }
    }

    private func centredHero(showcase: CGFloat) -> some View {
        let selectors = selectorInputs
        return TVDetailCentredHero(
            height: showcase,
            facts: TVHeroMetadata.movieFacts(detail, runtime: shownRuntime, versions: versions, current: currentVersion),
            contentRating: TVHeroMetadata.contentRating(detail),
            advisory: SiloAdvisoryAge.label(for: detail),
            overview: detail.overview,
            synopsisEnabled: playHadFocus,
            credits: TVDetailCentredCredits(
                credit: TVHeroMetadata.openingCredit(detail),
                quality: TVHeroMetadata.openingQuality(
                    currentVersion,
                    summary: viewModel.preferredVersionFileId == nil ? detail.overlaySummary : nil,
                    sound: selectors.soundLabel
                ),
                tmdbScore: tmdbRating?.value(for: contentId)
            ),
            play: playAction,
            edition: editionInputs,
            shuffle: nil,
            watched: TVDetailWatchedInputs(isWatched: viewModel.isWatched, action: actions.toggleWatched),
            selectors: selectors,
            inWatchlist: viewModel.inWatchlist,
            onToggleWatchlist: actions.toggleWatchlist,
            versionLabel: TVDetailVersionMenu.pickedLabel(versions: versions, pick: viewModel.preferredVersionFileId),
            focus: $heroFocus,
            scope: scope,
            claimKey: TVDetailFocusClaimKey(pageKey: contentId),
            lastAction: $lastAction
        ) {
            moreMenu
        }
    }

    private func originalHero(showcase: CGFloat) -> some View {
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
                headingTokens: [String(localized: "Movie")],
                genres: TVHeroMetadata.genreTokens(detail),
                contentRating: TVHeroMetadata.contentRating(detail),
                advisory: advisory,
                overview: detail.overview,
                synopsisEnabled: playHadFocus,
                focus: $heroFocus
            )
        } summary: {
            TVDetailTechnicalRow(
                releaseFacts: TVHeroMetadata.releaseFacts(year: detail.year, runtime: shownRuntime) + shownEdition,
                badges: TVHeroMetadata.sourceBadges(
                    currentVersion,
                    summary: viewModel.preferredVersionFileId == nil ? detail.overlaySummary : nil
                ),
                tmdbScore: tmdbRating?.value(for: contentId)
            )
        } actions: {
            actionRow
        }
    }

    /// Where the list hands focus back to: the button last used, or Play when
    /// that has gone or can't be used.
    private var returnAction: TVDetailHeroFocus {
        switch lastAction {
        case .edition: editionInputs == nil ? .play : .edition
        case .tracks, .audio, .subtitles: currentVersion == nil ? .play : lastAction
        default: lastAction
        }
    }

    // MARK: Older layout

    private var olderLayout: some View {
        TVDetailStandardSurface(backdropUrl: detail.backdropUrl) {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        olderHero
                            .id(TVDetailScrollAnchor.hero)
                        VStack(alignment: .leading, spacing: TVDetailHeroLayout.sectionSpacing) {
                            episodesSection
                            TVDetailTrailersRail(entries: trailerEntries, onSelect: actions.selectTrailer)
                            castSection(cast: olderCast, crew: detail.crew ?? [])
                            TVMoreLikeThisSection(
                                sourceId: moreLikeThisSourceId,
                                sourceDetail: detail,
                                onSelect: actions.selectItem,
                                onFocusChange: { moreLikeThisFocused = $0 }
                            )
                            .id(TVDetailScrollAnchor.moreLikeThis)
                            collectionSection
                            mediaSection
                        }
                        .padding(.horizontal, TVDetailHeroLayout.horizontalInset)
                        .padding(.bottom, TVDetailHeroLayout.pageBottomPadding)
                        .background(alignment: .top) {
                            TVDetailLowerBackground()
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .ignoresSafeArea()
                .focusScope(scope)
                .defaultFocus($heroFocus, .play, priority: .userInitiated)
                .modifier(TVDetailFocusChoreography(
                    proxy: proxy,
                    region: TVDetailFocusRegion.current(
                        actionRow: heroFocus?.isActionRow == true,
                        moreLikeThis: moreLikeThisFocused,
                        seasonRow: false
                    )
                ))
            }
        }
        .modifier(TVEpisodePlayPause(isEnabled: detail.type == "episode") {
            if let focusedEpisodeId, focusedEpisodeId != contentId {
                // Never an upcoming episode, which only the row shows.
                guard viewModel.episodes.contains(where: { $0.contentId == focusedEpisodeId }) else { return }
                playEpisodeShortcut(focusedEpisodeId)
            } else {
                play(false)
            }
        })
    }

    /// An episode's series title, for the hierarchy title and metadata rows.
    private var olderSeriesTitle: String? {
        guard detail.type == "episode" else { return nil }
        let title = (supportingDetail?.title ?? detail.seriesTitle)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? nil : title
    }

    private var olderLogoUrl: String? {
        detail.type == "episode" ? (supportingDetail?.logoUrl ?? detail.logoUrl) : detail.logoUrl
    }

    private var olderCast: [CastMember] {
        if detail.type == "episode", let seriesCast = supportingDetail?.cast, !seriesCast.isEmpty {
            return seriesCast
        }
        return detail.cast ?? []
    }

    private var moreLikeThisSourceId: String {
        detail.type == "episode" ? (detail.seriesId ?? contentId) : contentId
    }

    private var olderHero: some View {
        let seriesTitle = olderSeriesTitle
        let treatment: TVDetailTitleTreatment = seriesTitle.map {
            .hierarchy(seriesTitle: $0, seriesLogoUrl: olderLogoUrl, episodeTitle: detail.title)
        } ?? .logo(url: olderLogoUrl, title: detail.title)
        return TVDetailHeroPanel(
            // An episode under its series title has a source row and a
            // facts row.
            layout: .standard(clipsToHeight: false, metadataRows: seriesTitle != nil ? 2 : 1),
            backdropUrl: detail.backdropUrl,
            backdropThumbhash: detail.backdropThumbhash,
            creditLine: TVHeroMetadata.creditLine(detail)
        ) {
            TVDetailStandardPrimary(
                treatment: treatment,
                metadata: TVDetailMetadataSlots(
                    separatesSourceRow: seriesTitle != nil,
                    sourceTokens: TVHeroMetadata.olderSourceTokens(detail),
                    facts: TVHeroMetadata.olderFacts(detail, runtime: shownRuntime) + shownEdition,
                    contentRating: TVHeroMetadata.contentRating(detail)
                ),
                overview: detail.overview,
                synopsisEnabled: true,
                focus: $heroFocus
            )
        } summary: {
            TVDetailPlaybackSummary(values: TVDetailPlaybackSummaryValues(version: currentVersion))
        } actions: {
            actionRow
        }
    }

    /// The season's episodes, then the ones still to air.
    private var shownEpisodes: [EpisodeListItem] {
        guard let season = viewModel.selectedSeason else { return viewModel.episodes }
        return UpcomingEpisodes.joined(viewModel.episodes, with: viewModel.shownUpcoming[season.seasonNumber])
    }

    @ViewBuilder
    private var episodesSection: some View {
        let couldNotLoad = viewModel.missingSeasonNumber != nil
        if detail.type == "episode", !viewModel.episodes.isEmpty || couldNotLoad {
            VStack(alignment: .leading, spacing: TVDetailHeroLayout.sectionHeaderSpacing) {
                HStack(alignment: .firstTextBaseline) {
                    episodesHeader
                    Spacer()
                    Text("Current season")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Color.vividSecondaryText)
                }
                if couldNotLoad {
                    TVEpisodesRetry(viewModel: viewModel, hadFocus: $retryHadFocus)
                } else if viewModel.isLoadingEpisodes {
                    ProgressView()
                        .tint(Color.vividOnSurface)
                        .padding()
                        .frame(maxWidth: .infinity)
                } else {
                    TVEpisodeRail(
                        episodes: shownEpisodes,
                        onSelect: selectEpisode,
                        spoilerSeasons: viewModel.seasons,
                        onFocusedEpisodeChange: { focusedEpisodeId = $0 },
                        onSetWatched: actions.setEpisodeWatched,
                        onSetFavorite: actions.setEpisodeFavorite,
                        currentContentId: contentId,
                        currentContentIsFavorite: viewModel.isFavorite,
                        favoriteStates: viewModel.episodeFavoriteStates,
                        prefersCurrentContentFocus: true,
                        claimsFocus: $retryHadFocus
                    )
                }
            }
        }
    }

    private var episodesHeader: TVDetailSectionHeader {
        if let season = viewModel.selectedSeason {
            if season.seasonNumber > 0 {
                return TVDetailSectionHeader("Season \(String(season.seasonNumber)) Episodes")
            }
            if let title = season.title {
                return TVDetailSectionHeader("\(title) Episodes")
            }
            return TVDetailSectionHeader("Specials Episodes")
        }
        if let number = detail.seasonNumber, number > 0 {
            return TVDetailSectionHeader("Season \(String(number)) Episodes")
        }
        return TVDetailSectionHeader("Episodes")
    }

    // MARK: Shared shelves

    @ViewBuilder
    private func castSection(cast: [CastMember], crew: [CrewMember]) -> some View {
        if CastCrewGrouping.hasPeople(cast: cast, crew: crew) {
            TVDetailSection(title: "Cast & Crew") {
                TVCastAndCrewRail(cast: cast, crew: crew, onSelectPerson: actions.selectPerson)
            }
        }
    }

    @ViewBuilder
    private var collectionSection: some View {
        if let collectionRow {
            TVCollectionRailSection(row: collectionRow, currentContentId: detail.contentId, onSelect: actions.selectItem)
        }
    }

    private var mediaSection: some View {
        TVDetailSection(title: "Media Information") {
            DetailMediaSection(version: currentVersion)
        }
    }

    // MARK: Loads

    private var collectionKey: String {
        "\(contentId)|\(TVTMDbStore.shared.contextKey)|\(StudiosNetworksStore.shared.movieLookupRevision)"
    }

    private func loadCollection() async {
        let store = MovieCollectionRowStore.shared
        if !store.canKeep(collectionRow, for: detail) {
            collectionRow = nil
        }
        let row = await store.loadRow(for: detail)
        guard !Task.isCancelled else { return }
        collectionRow = row
    }

    private func loadRating() async {
        let store = TVTMDbStore.shared
        let context = store.contextKey
        let rating = try? await store.rating(for: detail)
        guard !Task.isCancelled else { return }
        tmdbRating = rating.map { TMDbRatingResult(contentId: contentId, context: context, value: $0) }
    }
}

/// Play/Pause on the older layout, for episodes only.
private struct TVEpisodePlayPause: ViewModifier {
    let isEnabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if isEnabled {
            content.onPlayPauseCommand(perform: action)
        } else {
            content
        }
    }
}
#endif
