import SwiftUI

#if !os(tvOS)
/// The season page: the hero plays the season's next episode, then its
/// episodes, cast and the season's details.
struct MobileSeasonPage: View {
    let contentId: String
    let detail: ItemDetail
    let session: MobileDetailSession
    let navigation: MobileDetailNavigation

    /// Play was tapped before the next episode was known: when it was
    /// tapped, which the start is judged by when the episode arrives.
    @State private var pendingPlay: ViewerStartStamp?
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var model: ItemDetailViewModel { session.model }

    private var nextUpEpisode: EpisodeListItem? {
        MobileDetailSession.defaultEpisode(model.episodes)
    }

    /// The selected season, or else the one this page is for.
    private var shownSeason: Season? {
        model.selectedSeason ?? model.seasons.first { $0.seasonNumber == detail.seasonNumber }
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: PhoneDuo.usesPhoneDetailLayout(horizontalSizeClass) ? 32 : 16) {
                MobileDetailHero(content: heroContent) {
                    actions
                } underOverview: {
                    // A zero-size view rather than nothing, so the hero still puts its
                    // own spacing around this slot.
                    Color.clear.frame(width: 0, height: 0)
                }
                belowFold
            }
            .padding(.bottom, 40)
        }
        .ignoresSafeArea(edges: .top)
        .detailScrollDismissal()
        .task(id: session.playbackEpisode(isSeries: false)?.contentId) {
            await session.refreshNextUp(isSeries: false)
        }
        .onChange(of: nextUpEpisode?.contentId) { _, id in
            guard let pressedAt = pendingPlay, id != nil, let episode = nextUpEpisode else { return }
            pendingPlay = nil
            play(episode, fromBeginning: false, viewerStart: pressedAt)
        }
        .onChange(of: session.waitingForEpisodes) { _, waiting in
            if !waiting, nextUpEpisode == nil { pendingPlay = nil }
        }
        .onDisappear { pendingPlay = nil }
    }

    // MARK: Hero

    private var heroContent: MobileHeroContent {
        var content = MobileHeroContent(title: detail.title)
        content.posterUrl = detail.posterUrl
        content.posterThumbhash = detail.posterThumbhash
        content.backdropUrl = detail.backdropUrl
        content.backdropThumbhash = detail.backdropThumbhash
        content.eyebrow = detail.seriesTitle
        content.sourceTokens = MobileHeroRules.seasonSourceTokens(detail, liveEpisodeCount: model.episodes.count)
        content.overview = detail.overview
        content.qualityBadges = MobileHeroRules.qualityBadges(version: session.effectiveNextUpVersion, summary: nil)
        // The next-up episode's edition when it has more than one.
        let nextUpEdition = PlaybackEditions.shownLabel(
            versions: session.nextUpDetail?.versions ?? [], current: session.effectiveNextUpVersion
        )
        content.factsTokens = nextUpEdition
        content.releaseFacts = nextUpEdition
        return content
    }

    // MARK: Actions

    private var playTitle: String {
        guard let episode = nextUpEpisode else { return String(localized: "Play") }
        if MobileDetailSession.displayResumePosition(episode.userData) != nil {
            return String(localized: "Resume E\(String(episode.episodeNumber))")
        }
        return String(localized: "Play E\(String(episode.episodeNumber))")
    }

    private var actions: some View {
        VStack(spacing: 12) {
            PhoneDetailPrimaryActions(stackedSpacing: 12) {
                PhonePrimaryPillButton(
                    icon: "play.fill",
                    title: playTitle,
                    action: playTapped,
                    fullWidth: true,
                    resumeProgress: MobileDetailControls.resumeProgress(for: nextUpEpisode),
                    startOver: startOverAction,
                    queueEntry: session.queueAction(for: nextUpEpisode, in: detail)
                )
                .disabled(!session.canPlayEpisode(nextUpEpisode))
            } selectors: {
                MobileSelectorsPlacement {
                    nextUpSelectors
                }
            } actions: {
                // Five actions while More shows, in equal columns as on a
                // movie page.
                PhoneLabeledActionRow(evenlySpaceFive: usesEqualActionColumns && startOverAction != nil) {
                    actionRow
                }
            }
            MobileSelectorsPlacement {
                nextUpSelectors
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var nextUpSelectors: some View {
        if nextUpEpisode != nil, let version = session.effectiveNextUpVersion {
            MobilePlaybackSelectors(
                seriesID: detail.seriesId,
                versions: session.nextUpDetail?.versions ?? [],
                currentVersion: version,
                chosenVersionId: session.nextUpVersionId,
                chosenAudioIndex: session.episodeSelection(nextUpEpisode, isSeries: false)?.audio,
                onChooseVersion: { session.chooseNextUpVersion($0) },
                onChooseAudio: { session.chooseNextUpAudio($0) }
            )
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
            spokenLabel: model.isFavorite ? "Remove from favorites" : "Add to favorites"
        ) {
            Task { await model.toggleFavorite() }
        }
        .mobileMovesToMore()
        MobileNamedAction(
            icon: "bookmark",
            activeIcon: "bookmark.fill",
            isActive: model.inWatchlist,
            caption: "Watchlist",
            spokenLabel: model.inWatchlist ? "Remove from watchlist" : "Add to watchlist"
        ) {
            Task { await model.toggleWatchlist() }
        }
        MobileNamedMenu(icon: "checkmark.circle", caption: "Watched") {
            seasonWatchedButtons
        }
        .mobileMovesToMore()
        if !usesEqualActionColumns { moreButton }
        SeriesDownloadMenuButton(
            detail: detail,
            seasons: model.seasons,
            selectedSeason: shownSeason,
            episodes: model.episodes,
            episodesBySeason: model.episodesBySeason,
            style: .labeled
        )
        if usesEqualActionColumns { moreButton }
        MobileMoreMenu {
            MobileStartOverMenuButton(action: startOverAction)
            if let makeEntry = session.queueAction(for: nextUpEpisode, in: detail) {
                MobileQueueActions(makeEntry: makeEntry)
            }
            MobileFavoriteMenuButton(isFavorite: model.isFavorite) {
                Task { await model.toggleFavorite() }
            }
            seasonWatchedButtons
        }
    }

    /// This season, then the whole series when the season belongs to one.
    @ViewBuilder
    private var seasonWatchedButtons: some View {
        if model.isWatched {
            Button("Mark Season as Unwatched") { Task { await model.toggleWatched() } }
        } else {
            Button("Mark Season as Watched") { Task { await model.toggleWatched() } }
        }
        if detail.seriesId != nil {
            if !model.seasons.isEmpty, model.seasons.allSatisfy({ $0.userData?.played == true }) {
                Button("Mark Series as Unwatched") { Task { await model.toggleSeriesWatched() } }
            } else {
                Button("Mark Series as Watched") { Task { await model.toggleSeriesWatched() } }
            }
        }
    }

    /// Start Over in Play's long-press menu and in More, when the next
    /// episode is part-way.
    private var startOverAction: (() -> Void)? {
        guard let episode = nextUpEpisode, MobileDetailSession.displayResumePosition(episode.userData) != nil else { return nil }
        return { play(episode, fromBeginning: true) }
    }

    private func playTapped() {
        guard let episode = nextUpEpisode else {
            guard session.waitingForEpisodes else { return }
            let pressedAt = VividPlaybackHold.shared.waitingStart()
            pendingPlay = pressedAt
            return
        }
        play(episode, fromBeginning: false)
    }

    /// Resumes from the saved position when there is one, unless
    /// `fromBeginning`. `viewerStart` is the Play press that had to wait for
    /// the episode, and nil is a press happening now.
    private func play(_ episode: EpisodeListItem, fromBeginning: Bool, viewerStart: ViewerStartStamp? = nil) {
        session.playEpisode(
            episode.contentId,
            fromBeginning: fromBeginning,
            isSeries: false,
            router: router,
            viewerStart: viewerStart
        )
    }

    // MARK: Below the fold

    private var belowFold: some View {
        VStack(alignment: .leading, spacing: 36) {
            episodesSection
            if CastCrewGrouping.hasPeople(cast: detail.cast, crew: detail.crew) {
                MobileCastCrewSection(
                    cast: detail.cast ?? [],
                    crew: detail.crew ?? [],
                    onSelectPerson: navigation.openPerson
                )
            }
            VStack(alignment: .leading, spacing: 14) {
                MobileSectionHeader(title: Text("Details"))
                MobileSeasonFacts(detail: detail)
            }
            .padding(.horizontal, 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var episodesSection: some View {
        let title = shownSeason.map { String(localized: "\($0.downloadDisplayName) Episodes") }
            ?? String(localized: "Episodes")
        return VStack(alignment: .leading, spacing: 14) {
            if !model.seasons.isEmpty {
                MobileSeasonChips(seasons: model.seasons, selectedSeason: model.selectedSeason, onSelect: openSeason)
            }
            MobileSectionHeader(title: Text(verbatim: title))
                .padding(.horizontal, 16)
            MobileEpisodeBrowser(
                seasons: model.seasons,
                selectedSeason: model.selectedSeason,
                episodes: model.episodes,
                episodesBySeason: model.episodesBySeason,
                upcomingBySeason: model.shownUpcoming,
                isLoading: model.isLoadingEpisodes,
                onSelectSeason: openSeason,
                onSelectEpisode: { episode in
                    navigation.openItem(episode.contentId)
                },
                allowsSeasonPaging: false
            )
        }
    }

    /// Another season opens its own page.
    private func openSeason(_ season: Season) {
        guard season.id != detail.contentId else { return }
        navigation.openItem(season.contentId)
    }
}
#endif
