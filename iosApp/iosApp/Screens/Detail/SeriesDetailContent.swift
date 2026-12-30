import SwiftUI

#if !os(tvOS)
/// The series page: the hero plays the next episode, then the season's
/// episodes, trailers, cast, similar titles and the next episode's media
/// information.
struct MobileSeriesPage: View {
    let contentId: String
    let detail: ItemDetail
    let session: MobileDetailSession
    let scrollState: PhoneDetailScrollState
    let navigation: MobileDetailNavigation

    /// Play was tapped before the next episode was known. `pressedAt` is
    /// the tap, which the start is judged by when the episode arrives.
    private struct PendingPlay: Equatable {
        let seasonNumber: Int?
        let chosenEpisodeId: String?
        let pressedAt: ViewerStartStamp
    }

    private struct FavoriteKey: Equatable {
        let episodeId: String?
        let isConfirmed: Bool
    }

    private struct ScoreKey: Equatable {
        let contentId: String
        let context: String
    }

    @State private var pendingPlay: PendingPlay?
    /// Gathering a shuffle order. A second Shuffle press is ignored until it
    /// finishes; leaving the page or pressing Play cancels it.
    @State private var shuffleTask: (task: Task<Void, Never>, start: ViewerStartStamp)?
    @State private var shuffleProblem: EpisodeShuffleProblem?
    @State private var tmdbScore: TMDbRatingResult?
    @State private var similarTitles = MobileSimilarTitles()
    @State private var offersMoreSeasons = false
    @State private var listScroller = MobileDetailListScroller()
    @AppStorage(TVDetailExtrasStyle.storageKey) private var extrasStyle = TVDetailExtrasStyle.defaultValue
    @Environment(AppRouter.self) private var router
    @Environment(EpisodeReveals.self) private var reveals: EpisodeReveals?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var model: ItemDetailViewModel { session.model }

    /// The episode the page offers to play next.
    private var nextUpEpisode: EpisodeListItem? {
        session.playbackEpisode(isSeries: true)
    }

    var body: some View {
        MobileDetailSurface(
            backdropUrl: detail.backdropUrl,
            backdropThumbhash: detail.backdropThumbhash,
            isArtworkGlassEnabled: true
        ) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: PhoneDuo.usesPhoneDetailLayout(horizontalSizeClass) ? 32 : 16) {
                    MobileDetailHero(content: heroContent) {
                        actions
                    } underOverview: {
                        underOverview
                    }
                    switch extrasStyle {
                    case .shelves: belowFold
                    case .list: listPage
                    }
                }
                .padding(.bottom, 40)
                .coordinateSpace(.named(MobileDetailListSpace.content))
            }
            .detailListScroll(extrasStyle == .list ? listScroller : nil)
            .ignoresSafeArea(edges: .top)
            .coordinateSpace(.named("phone-detail-scroll"))
            .detailScrollDismissal()
            .reportsDetailScroll(to: scrollState)
        }
        .onDisappear {
            pendingPlay = nil
            shuffleTask?.task.cancel()
            shuffleTask = nil
        }
        .task(id: session.playbackEpisode(isSeries: true)?.contentId) {
            await session.refreshNextUp(isSeries: true)
        }
        .task(id: ScoreKey(contentId: contentId, context: TVTMDbStore.shared.contextKey), priority: .utility) {
            await loadScore()
        }
        .onChange(of: nextUpEpisode?.contentId) { _, id in
            guard let pending = pendingPlay, id != nil, let episode = nextUpEpisode else { return }
            pendingPlay = nil
            // A play meant for another season is dropped.
            if let season = pending.seasonNumber, episode.seasonNumber != season { return }
            guard MobileDetailSession.answersPress(
                chosenAtPress: pending.chosenEpisodeId, chosenNow: session.selectedEpisodeId,
                arrived: episode.contentId
            ) else { return }
            play(episode, fromBeginning: false, viewerStart: pending.pressedAt)
        }
        .onChange(of: session.waitingForEpisodes) { _, isLoading in
            if !isLoading, nextUpEpisode == nil {
                pendingPlay = nil
            }
        }
        .environment(\.mobileMoreAction, requestMoreSeasons.map {
            MobileMoreAction(title: "Request More Seasons", icon: "plus", action: $0)
        })
        .environment(\.mobileMoreLive, liveCandidate())
        .checksForMoreSeasons(
            tmdbId: detail.tmdbId.flatMap(Int.init),
            isPageLoaded: !model.episodes.isEmpty || model.isEpisodePageConfirmed,
            isCovered: router.presentedPlayer != nil,
            offers: $offersMoreSeasons
        )
    }

    // MARK: Hero

    private var heroContent: MobileHeroContent {
        var content = MobileHeroContent(title: detail.title)
        content.logoUrl = detail.logoUrl
        content.posterUrl = detail.posterUrl
        content.posterThumbhash = detail.posterThumbhash
        content.backdropUrl = detail.backdropUrl
        content.backdropThumbhash = detail.backdropThumbhash
        content.eyebrow = MobileHeroRules.eyebrow(detail)
        content.sourceTokens = MobileHeroRules.seriesSourceTokens(detail)
        content.ageRating = MobileHeroRules.ageRating(detail)
        content.advisory = SiloAdvisoryAge.label(for: detail)
        content.overview = detail.overview
        content.credit = MobileHeroRules.credit(detail)
        // The next-up episode's edition when it has more than one, as a
        // movie page shows its own.
        let nextUpVersions = session.nextUpDetail?.versions ?? []
        let nextUpEdition = PlaybackEditions.shownLabel(versions: nextUpVersions, current: session.effectiveNextUpVersion)
        content.factsTokens = MobileHeroRules.seriesFacts(detail) + nextUpEdition
        content.parallax = true
        content.tmdbScore = tmdbScore?.value(for: contentId)
        var heading = [
            String(localized: "series.typeLabel", defaultValue: "Series", comment: "Media type label for a single series")
        ]
        if let seasons = detail.seasonCount, seasons > 0 {
            heading.append(String(localized: "\(seasons) Seasons"))
        }
        content.headingTokens = heading
        content.releaseFacts = MobileHeroRules.releaseFacts(
            year: detail.year,
            runtime: PlaybackEditions.runtimeMinutes(
                version: session.effectiveNextUpVersion, versions: nextUpVersions,
                fallback: nextUpEpisode?.runtime ?? detail.runtime
            )
        ) + nextUpEdition
        content.qualityBadges = MobileHeroRules.qualityBadges(
            version: session.effectiveNextUpVersion,
            summary: session.nextUpVersionId == nil ? detail.overlaySummary : nil
        )
        return content
    }

    private var underOverview: some View {
        VStack(alignment: .center, spacing: 14) {
            // A zero-size first child, so the stack puts its spacing above the
            // selectors: part of the gap between the synopsis and them.
            Color.clear.frame(width: 0, height: 0)
            if showsSelectors {
                MobileSelectorsPlacement {
                    selectorSlot
                }
            }
        }
    }

    /// They come with the episode list, also while Play waits for the dates,
    /// so nothing moves once its episode is known.
    private var showsSelectors: Bool {
        nextUpEpisode != nil || (session.waitsForDates && !model.episodes.isEmpty)
    }

    /// Holds its height while the next episode's options load, so nothing
    /// below it moves.
    private var selectorSlot: some View {
        let isLoading = session.isLoadingNextUp
        let version = session.effectiveNextUpVersion
        return ZStack(alignment: .top) {
            MobileSelectorSkeleton()
                .opacity(isLoading || version == nil ? 1 : 0)
            if version != nil {
                MobilePlaybackSelectors(
                    seriesID: detail.contentId,
                    versions: session.nextUpDetail?.versions ?? [],
                    currentVersion: version,
                    chosenVersionId: session.nextUpVersionId,
                    chosenAudioIndex: session.episodeSelection(nextUpEpisode, isSeries: true)?.audio,
                    onChooseVersion: { session.chooseNextUpVersion($0) },
                    onChooseAudio: { session.chooseNextUpAudio($0) },
                    onChooseEdition: { session.chooseNextUpEdition($0) },
                    isDownloaded: {
                        session.hasCopy(of: $0, contentId: session.nextUpDetail?.contentId, versions: session.nextUpDetail?.versions)
                    }
                )
                .opacity(isLoading ? 0 : 1)
                .allowsHitTesting(!isLoading)
            }
        }
        .frame(minHeight: 52, alignment: .top)
        .animation(.easeInOut(duration: 0.16), value: isLoading)
        .accessibilityElement(children: isLoading ? .ignore : .contain)
        .accessibilityLabel(isLoading ? Text("Loading playback options") : Text("Playback options"))
    }

    // MARK: Actions

    private var playTitle: String {
        guard let episode = nextUpEpisode else { return String(localized: "Play") }
        let season = String(episode.seasonNumber)
        let number = String(episode.episodeNumber)
        if session.resumePosition(episode) != nil {
            return String(localized: "Resume S\(season)·E\(number)")
        }
        return String(localized: "Play S\(season)·E\(number)")
    }

    private var actions: some View {
        VStack(spacing: 14) {
            PhoneDetailPrimaryActions {
                PhonePrimaryPillButton(
                    icon: "play.fill",
                    title: playTitle,
                    action: playTapped,
                    fullWidth: true,
                    resumeProgress: MobileDetailControls.resumeProgress(for: nextUpEpisode, position: session.resumePosition(nextUpEpisode)),
                    startOver: startOverAction,
                    shuffle: shuffleSeries,
                    queueEntry: session.queueAction(for: nextUpEpisode, in: detail, covered: titleHiddenIfNeeded)
                )
                .disabled(!session.canPlayEpisode(nextUpEpisode))
            } selectors: {
                if showsSelectors {
                    MobileSelectorsPlacement {
                        selectorSlot
                    }
                }
            } actions: {
                PhoneLabeledActionRow(showsCaptions: false) {
                    actionRow
                }
            }
        }
        .frame(maxWidth: .infinity)
        // On the buttons rather than the page, so it never competes with the
        // page's Downloaded on This Device alert.
        .alert(
            shuffleProblem?.title ?? "",
            isPresented: Binding(get: { shuffleProblem != nil }, set: { if !$0 { shuffleProblem = nil } }),
            presenting: shuffleProblem
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { problem in
            Text(verbatim: problem.message)
        }
    }

    @ViewBuilder
    private var actionRow: some View {
        MobileNamedAction(
            icon: "heart",
            activeIcon: "heart.fill",
            isActive: model.isFavorite,
            caption: "Favourite",
            spokenLabel: model.isFavorite ? "Remove from Favourites" : "Add to Favourites"
        ) {
            Task { await model.toggleFavorite() }
        }
        .mobileMovesToMore()
        MobileNamedAction(
            icon: "bookmark",
            activeIcon: "bookmark.fill",
            isActive: model.inWatchlist,
            caption: "Watchlist",
            spokenLabel: model.inWatchlist ? "Remove from Watchlist" : "Add to Watchlist"
        ) {
            Task { await model.toggleWatchlist() }
        }
        MobileNamedMenu(icon: "checkmark.circle", caption: "Watched") {
            seriesWatchedButtons
        }
        .mobileMovesToMore()
        MobileNamedAction(icon: "shuffle", caption: "Shuffle") {
            shuffleSeries()
        }
        .mobileMovesToMore()
        MobilePageMoreButton(startOver: startOverAction)
        MobileMoreMenu {
            MobileStartOverMenuButton(action: startOverAction)
            if let makeEntry = session.queueAction(for: nextUpEpisode, in: detail, covered: titleHiddenIfNeeded) {
                MobileQueueActions(makeEntry: makeEntry)
            }
            MobileShuffleMenuButton(action: shuffleSeries)
            MobileFavoriteMenuButton(isFavorite: model.isFavorite) {
                Task { await model.toggleFavorite() }
            }
            AddToLiveMenuRow(candidate: liveCandidate)
            seriesWatchedButtons
            if let requestMoreSeasons {
                Button(action: requestMoreSeasons) {
                    Label("Request More Seasons", systemImage: "plus")
                }
            }
        }
    }

    /// The series as a Live channel, for Add to Live in the More menus.
    private func liveCandidate() -> LiveCandidate? {
        LiveCandidate(seriesID: detail.contentId, title: detail.title, posterURL: detail.posterUrl,
                      posterThumbhash: detail.posterThumbhash)
    }

    /// Opens the series' request page, while it has a season to ask for.
    private var requestMoreSeasons: (() -> Void)? {
        guard offersMoreSeasons, let tmdbId = detail.tmdbId.flatMap(Int.init) else { return nil }
        return { router.navigate(to: .requestDetail(mediaType: .series, tmdbId: tmdbId)) }
    }

    /// The next episode, the season that's showing and the whole series.
    @ViewBuilder
    private var seriesWatchedButtons: some View {
        if let episode = nextUpEpisode {
            let episodeId = episode.contentId
            if episode.userData?.played == true {
                Button("Mark Episode as Unwatched") {
                    Task { _ = await model.setEpisodeWatched(contentId: episodeId, played: false) }
                }
            } else {
                Button("Mark Episode as Watched") {
                    Task { _ = await model.setEpisodeWatched(contentId: episodeId, played: true) }
                }
            }
        }
        if let season = model.selectedSeason {
            MobileSeasonWatchedButton(season: season) {
                Task { await model.toggleSelectedSeasonWatched() }
            }
        }
        if model.isWatched {
            Button("Mark Series as Unwatched") { Task { await model.toggleWatched() } }
        } else {
            Button("Mark Series as Watched") { Task { await model.toggleWatched() } }
        }
    }

    /// Start Over in Play's long-press menu and in More, when the next
    /// episode is part-way.
    private var startOverAction: (() -> Void)? {
        guard let episode = nextUpEpisode, session.resumePosition(episode) != nil else { return nil }
        return { play(episode, fromBeginning: true) }
    }

    /// Gathers every regular episode in a random order and streams the
    /// first from its start. The player follows the order through Next Up.
    /// Always streams: a downloaded copy plays offline, without Next Up.
    private func shuffleSeries() {
        guard shuffleTask == nil else { return }
        pendingPlay = nil
        // Shuffle was pressed now; gathering the episodes can take a while.
        let start = VividPlaybackHold.shared.waitingStart()
        let offer = session.currentOffer(isShuffle: true)
        let series = detail
        let task = Task { @MainActor in
            defer { if !Task.isCancelled { shuffleTask = nil } }
            guard let result = await EpisodeShuffleQueue.gather(seriesId: series.contentId, seriesTitle: series.title)
            else { return }
            let queue: EpisodeShuffleQueue
            switch result {
            case .success(let gathered): queue = gathered
            case .failure(let problem):
                shuffleProblem = problem
                return
            }
            guard !Task.isCancelled, let pressedAt = shuffleTask?.start, let first = queue.episodes.first else { return }
            EpisodeShuffleHandoff.shared.stage(queue)
            session.stream(
                MobilePlayRequest(contentId: first.contentId, fileId: nil, audioTrackIndex: nil,
                                  startFromBeginning: true, resumePosition: nil),
                router: router,
                viewerStart: pressedAt,
                offer: offer
            )
        }
        shuffleTask = (task, start)
    }

    private func playTapped() {
        shuffleTask?.task.cancel()
        shuffleTask = nil
        guard let episode = nextUpEpisode else {
            guard session.waitingForEpisodes else { return }
            let pressedAt = VividPlaybackHold.shared.waitingStart()
            // A page that's opening can settle on another season's episode.
            pendingPlay = PendingPlay(seasonNumber: model.isSettlingPlay ? nil : model.selectedSeason?.seasonNumber,
                                      chosenEpisodeId: session.selectedEpisodeId, pressedAt: pressedAt)
            return
        }
        play(episode, fromBeginning: false)
    }

    /// Resumes from the saved position when there is one, unless
    /// `fromBeginning`. `viewerStart` is the Play press that had to wait for
    /// the episode, and nil is a press happening now.
    private func play(_ episode: EpisodeListItem, fromBeginning: Bool, viewerStart: ViewerStartStamp? = nil) {
        // Any play, including Start Over from Play's menu, ends a gather, and
        // takes over from a press still waiting for its episode.
        pendingPlay = nil
        shuffleTask?.task.cancel()
        shuffleTask = nil
        session.playEpisode(
            episode.contentId,
            fromBeginning: fromBeginning,
            isSeries: true,
            router: router,
            viewerStart: viewerStart
        )
    }

    // MARK: Below the fold

    private var belowFold: some View {
        VStack(alignment: .leading, spacing: 36) {
            episodesSection
            MobileTrailersSection(contentId: contentId)
            if CastCrewGrouping.hasPeople(cast: detail.cast, crew: detail.crew) {
                MobileCastCrewSection(
                    cast: detail.cast ?? [],
                    crew: detail.crew ?? [],
                    onSelectPerson: navigation.openPerson
                )
            }
            MobileSimilarSection(titles: similarTitles) { item in
                navigation.openItem(item.contentId)
            }
            mediaInformation
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .loadsSimilarTitles(similarTitles, contentId: contentId, detail: detail)
    }

    /// How long the edition on Play runs, as the opening screen shows it.
    private var playRuntime: Int? {
        PlaybackEditions.runtimeMinutes(
            version: session.effectiveNextUpVersion, versions: session.nextUpDetail?.versions ?? [],
            fallback: nextUpEpisode?.runtime
        )
    }

    /// The same sections as tabs, with the episodes in a list.
    private var listPage: some View {
        let listed = session.listEpisode
        return MobileDetailList(
            detail: detail,
            contentId: contentId,
            scroller: listScroller,
            scrollState: scrollState,
            similarTitles: similarTitles,
            version: session.effectiveNextUpVersion,
            isLoadingVersion: session.isLoadingNextUp,
            runtime: nil,
            tmdbScore: tmdbScore?.value(for: contentId),
            navigation: navigation
        ) {
            MobileDetailListEpisodes(
                seasons: model.seasons,
                selectedSeason: model.selectedSeason,
                episodes: model.listedEpisodes(reveals: reveals),
                // The season list's own wait counts too, or a page still
                // opening would say it has no episodes.
                isLoading: session.waitingForEpisodes,
                currentEpisodeId: listed?.contentId,
                resumePosition: session.resumePosition(listed),
                runtime: listed != nil && listed?.contentId == nextUpEpisode?.contentId ? playRuntime : nil,
                favorites: model.episodeFavoriteStates,
                onSelectSeason: chooseSeason,
                onSelectEpisode: chooseEpisode,
                onPlay: { episode, fromBeginning in play(episode, fromBeginning: fromBeginning) },
                onSetFavorite: { model.queueEpisodeFavorite(contentId: $0, isFavorite: $1) },
                onRetry: model.couldNotLoadEpisodes ? { Task { await model.retryEpisodes() } } : nil
            )
            .task(id: FavoriteKey(episodeId: listed?.contentId, isConfirmed: model.isEpisodePageConfirmed),
                  priority: .utility) {
                if let id = listed?.contentId { await model.loadEpisodeFavorite(contentId: id) }
            }
        }
        .loadsSimilarTitles(similarTitles, contentId: contentId, detail: detail)
    }

    private var episodesSection: some View {
        let selected = model.selectedSeason
        let title = selected.map { String(localized: "\($0.downloadDisplayName) Episodes") }
            ?? String(localized: "Episodes")
        let count = selected?.episodeCount ?? 0
        return VStack(alignment: .leading, spacing: 14) {
            if !model.seasons.isEmpty {
                MobileSeasonChips(seasons: model.seasons, selectedSeason: selected, onSelect: chooseSeason)
            }
            MobileSectionHeader(
                title: Text(verbatim: title),
                trailing: count > 0 ? String(localized: "\(count) episodes") : nil
            )
            .padding(.horizontal, 16)
            MobileEpisodeBrowser(
                seasons: model.seasons,
                selectedSeason: selected,
                episodes: model.episodes,
                episodesBySeason: model.episodesBySeason,
                upcomingBySeason: model.shownUpcoming,
                carryOn: model.standingCarryOn,
                isLoading: model.isLoadingEpisodes,
                onSelectSeason: chooseSeason,
                onSelectEpisode: chooseEpisode,
                onPlayEpisode: { card in
                    if let episode = model.episodes.first(where: { $0.contentId == card.contentId }) {
                        play(episode, fromBeginning: false)
                    }
                },
                currentEpisodeId: session.listEpisode?.contentId,
                selectsCentredCard: true,
                forcesCarousel: true,
                captionOverride: .titleMetadata,
                onRetry: model.couldNotLoadEpisodes ? { Task { await model.retryEpisodes() } } : nil
            )
        }
    }

    private func chooseSeason(_ season: Season) {
        pendingPlay = nil
        session.chooseEpisode(nil, seasonNumber: season.seasonNumber)
        Task { await model.selectSeason(season) }
    }

    private func chooseEpisode(_ episode: EpisodeListItem) {
        pendingPlay = nil
        // A plain assignment: no animation wraps it, and the card border's
        // own ease-out still runs.
        session.chooseEpisode(episode.contentId, seasonNumber: episode.seasonNumber)
    }

    private var mediaInformation: some View {
        VStack(alignment: .leading, spacing: 14) {
            MobileSectionHeader(title: Text("Media Information"))
            if let episode = nextUpEpisode {
                Text(verbatim: Self.episodeCaption(titleHiddenIfNeeded(episode)))
                    .vividFont(size: 13, weight: .regular)
                    .foregroundStyle(Color.vividSecondaryText)
            }
            if session.isLoadingNextUp {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                DetailMediaSection(version: session.effectiveNextUpVersion)
            }
        }
        .padding(.horizontal, 16)
    }

    /// The card in the middle of the rail is named in Media Information and
    /// the queue too, so they hide the title whenever that card does.
    private func titleHiddenIfNeeded(_ episode: EpisodeListItem) -> EpisodeListItem {
        model.playTitleHiddenIfNeeded(episode, reveals: reveals)
    }

    /// "S1 · E2 [em dash] Title", without the title when the title is nil.
    /// An empty title still gets the dash.
    private static func episodeCaption(_ episode: EpisodeListItem) -> String {
        let season = String(episode.seasonNumber)
        let number = String(episode.episodeNumber)
        if let title = episode.title {
            return String(localized: "S\(season) · E\(number) \u{2014} \(title)")
        }
        return String(localized: "S\(season) · E\(number)")
    }

    // MARK: Loading

    private func loadScore() async {
        let store = TVTMDbStore.shared
        let context = store.contextKey
        let value = try? await store.rating(for: detail)
        guard !Task.isCancelled else { return }
        if let value {
            tmdbScore = TMDbRatingResult(contentId: contentId, context: context, value: value)
        } else {
            tmdbScore = nil
        }
    }
}
#endif
