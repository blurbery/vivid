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

    private struct ScoreKey: Equatable {
        let contentId: String
        let context: String
    }

    @State private var pendingPlay: PendingPlay?
    @State private var resumeEpisode: EpisodeListItem?
    /// Gathering a shuffle order. A second Shuffle press is ignored until it
    /// finishes; leaving the page or pressing Play cancels it.
    @State private var shuffleTask: (task: Task<Void, Never>, start: ViewerStartStamp)?
    @State private var shuffleProblem: EpisodeShuffleProblem?
    @State private var tmdbScore: TMDbRatingResult?
    @State private var similarTitles = MobileSimilarTitles()
    @State private var offersMoreSeasons = false
    @Environment(AppRouter.self) private var router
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
                    belowFold
                }
                .padding(.bottom, 40)
            }
            .ignoresSafeArea(edges: .top)
            .coordinateSpace(.named("phone-detail-scroll"))
            .detailScrollDismissal()
            .reportsDetailScroll(to: scrollState)
        }
        .vividResumePlaybackAlert(
            isPresented: Binding(
                get: { resumeEpisode != nil },
                set: { if !$0 { resumeEpisode = nil } }
            ),
            stoppedAt: MobileDetailControls.stoppedAt(
                MobileDetailSession.displayResumePosition(resumeEpisode?.userData)
            ),
            onResume: {
                if let resumeEpisode { play(resumeEpisode, fromBeginning: false) }
            },
            onRestart: {
                if let resumeEpisode { play(resumeEpisode, fromBeginning: true) }
            }
        )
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
            playOrAskToResume(episode, pressedAt: pending.pressedAt)
        }
        .onChange(of: session.waitingForEpisodes) { _, isLoading in
            if !isLoading, nextUpEpisode == nil {
                pendingPlay = nil
            }
        }
        .environment(\.mobileMoreAction, requestMoreSeasons.map {
            MobileMoreAction(title: "Request More Seasons", icon: "plus", action: $0)
        })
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
            if nextUpEpisode != nil {
                MobileSelectorsPlacement {
                    selectorSlot
                }
            }
        }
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
                    onChooseAudio: { session.chooseNextUpAudio($0) }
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
        if MobileDetailSession.displayResumePosition(episode.userData) != nil {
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
                    resumeProgress: MobileDetailControls.resumeProgress(for: nextUpEpisode),
                    startOver: startOverAction,
                    shuffle: shuffleSeries,
                    queueEntry: session.queueAction(for: nextUpEpisode, in: detail)
                )
                .disabled(!session.canPlayEpisode(nextUpEpisode))
            } selectors: {
                if nextUpEpisode != nil {
                    MobileSelectorsPlacement {
                        selectorSlot
                    }
                }
            } actions: {
                // Five actions, as on a movie page: one row of equal columns
                // on iPhone, so Download stays at the end as the text grows.
                PhoneLabeledActionRow(evenlySpaceFive: usesEqualActionColumns) {
                    actionRow
                }
            }
        }
        .frame(maxWidth: .infinity)
        // On the buttons rather than the page, so it never competes with the
        // page's Continue Watching alert.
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

    private var usesEqualActionColumns: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && !PhoneDuo.usesWideDetailLayout(horizontalSizeClass)
    }

    /// After Download under Play on iPhone and before it beside Play on the
    /// Duo's inner screen, as on a movie page.
    private var moreButton: some View {
        MobilePageMoreButton(startOver: startOverAction)
    }

    @ViewBuilder
    private var actionRow: some View {
        MobileNamedAction(
            icon: "heart",
            activeIcon: "heart.fill",
            isActive: model.isFavorite,
            caption: "Favorite",
            spokenLabel: model.isFavorite ? "Remove from Favorites" : "Add to Favorites"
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
        if !usesEqualActionColumns { moreButton }
        SeriesDownloadMenuButton(
            detail: detail,
            seasons: model.seasons,
            selectedSeason: model.selectedSeason,
            episodes: model.episodes,
            episodesBySeason: model.episodesBySeason,
            style: .labeled
        )
        if usesEqualActionColumns { moreButton }
        MobileMoreMenu {
            if let makeEntry = session.queueAction(for: nextUpEpisode, in: detail) {
                MobileQueueActions(makeEntry: makeEntry)
            }
            MobileShuffleMenuButton(action: shuffleSeries)
            MobileFavoriteMenuButton(isFavorite: model.isFavorite) {
                Task { await model.toggleFavorite() }
            }
            seriesWatchedButtons
            if let requestMoreSeasons {
                Button(action: requestMoreSeasons) {
                    Label("Request More Seasons", systemImage: "plus")
                }
            }
        }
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

    /// Start Over in Play's long-press menu, when the next episode is part-way.
    private var startOverAction: (() -> Void)? {
        guard let episode = nextUpEpisode, MobileDetailSession.displayResumePosition(episode.userData) != nil else { return nil }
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
            pendingPlay = PendingPlay(seasonNumber: model.selectedSeason?.seasonNumber,
                                      chosenEpisodeId: session.selectedEpisodeId, pressedAt: pressedAt)
            return
        }
        playOrAskToResume(episode, pressedAt: VividPlaybackHold.shared.viewerStamp())
    }

    /// `pressedAt` is the Play press that led here. Resume or Start Over in
    /// the alert is a press of its own.
    private func playOrAskToResume(_ episode: EpisodeListItem, pressedAt: ViewerStartStamp) {
        if MobileDetailSession.displayResumePosition(episode.userData) != nil {
            resumeEpisode = episode
        } else {
            play(episode, fromBeginning: false, viewerStart: pressedAt)
        }
    }

    /// `viewerStart` nil is a press happening now.
    private func play(_ episode: EpisodeListItem, fromBeginning: Bool, viewerStart: ViewerStartStamp? = nil) {
        // Any play, including Start Over from Play's menu, ends a gather.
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
                isLoading: model.isLoadingEpisodes,
                onSelectSeason: chooseSeason,
                onSelectEpisode: chooseEpisode,
                onPlayEpisode: { card in
                    if let episode = model.episodes.first(where: { $0.contentId == card.contentId }) {
                        playOrAskToResume(episode, pressedAt: VividPlaybackHold.shared.viewerStamp())
                    }
                },
                currentEpisodeId: nextUpEpisode?.contentId,
                selectsCentredCard: true,
                forcesCarousel: true,
                captionOverride: .titleMetadata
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
                Text(verbatim: Self.episodeCaption(episode))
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
