#if os(tvOS)
import os
import SwiftUI
import UIKit

/// The Apple TV detail page for one content id. It keeps the title's view
/// model and the Play target state while it stays in the stack, and shows
/// the movie, series or season page for the loaded type. Episodes open
/// their series instead.
struct TVItemDetailView: View {
    let contentId: String
    let seed: TVItemDetailRouteSeed?

    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase

    @State private var viewModel: ItemDetailViewModel
    @State private var nextUp = TVDetailNextUp()
    @State private var reveals = EpisodeReveals()
    @State private var showsQueue = false
    @State private var queueSelection: PlaybackQueueSelection?
    /// The series page's Play target, pinned apart from browsing.
    @State private var activeEpisodeId: String?
    /// Counts the episodes the viewer has played from here, so an answer that
    /// was on its way doesn't move Play off a newer choice.
    @State private var episodesPlayed = 0
    /// The target pinned from a kept or cached page before the first load
    /// ended, unless the viewer has played one since.
    @State private var earlyPin: String?
    /// What that target went by, when the server's dates chose it.
    @State private var earlyCarryOn: SeriesCarryOn?
    /// Gathering a shuffle order. A second Shuffle press is ignored until it
    /// finishes; leaving the page or pressing Play cancels it.
    @State private var shuffleTask: (task: Task<Void, Never>, start: ViewerStartStamp)?
    @State private var shuffleProblem: EpisodeShuffleProblem?
    @State private var pendingCompletion: TVPlaybackStateRefreshEvent?
    @State private var pendingContext: TVSeriesDetailNavigationContextStore.Context?
    @State private var loadingDetail = false
    @State private var pendingPlay: (start: ViewerStartStamp, path: NavigationPath, season: String?, episode: String?)?
    @State private var hasLoadedOnce = false
    /// False for the first frame, when a kept page's Play may still have to
    /// wait for the server's dates.
    @State private var hasStartedLoad = false
    /// False while another page or the player covers this one.
    @State private var isShowing = false
    @State private var returnRefresh: Task<Void, Never>?
    /// Vivid came back from the background and the episodes haven't been
    /// read since.
    @State private var needsReturnRefresh = false
    @State private var parentSeries: ItemDetail?
    @State private var failedRedirectId: String?
    @State private var seasonSelectionTask: Task<Void, Never>?
    @State private var selectionGeneration = 0
    /// Warms stills of the seasons near the shown one, for this page only.
    @State private var seasonStills = VividImagePrefetcher(
        pipeline: VividImagePipeline.shared, destination: .memoryCache, maxConcurrentRequestCount: 2
    )
    @State private var allowsRemoteTrailers = false
    @State private var tmdbVideos: [ItemVideo] = []
    @State private var tmdbVideosContext: String?

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.vivid.app", category: "TVFocus")

    init(contentId: String, seed: TVItemDetailRouteSeed? = nil) {
        self.contentId = contentId
        self.seed = seed
        // Looked up on every construction so the cached model is refreshed
        // from the response cache and the first frame paints it.
        _viewModel = State(initialValue: ItemDetailCache.shared.viewModel(for: contentId))
    }

    var body: some View {
        content
            // Episodes, cast and trailers ring in the colour the page was
            // opened in.
            .tvTitleFocusRing()
            .environment(reveals)
            .environment(\.tvQueueActions, TVQueueActions(add: enqueue, show: { showsQueue = true }))
            .sheet(isPresented: $showsQueue, onDismiss: {
                guard let selection = queueSelection else { return }
                queueSelection = nil
                PlaybackQueue.shared.present(selection.entry, router: router, viewerStart: selection.pickedAt)
            }) {
                VStack(spacing: 24) {
                    Text("Queue").font(.title)
                    TVPlaybackQueueList { entry in
                        queueSelection = PlaybackQueueSelection(entry)
                        showsQueue = false
                    }
                    Button("Done") { showsQueue = false }
                }
                .padding(60)
            }
            .environment(\.seasonWatchedAction, { [viewModel] id, played in
                await viewModel.setSeasonWatched(contentId: id, played: played)
            })
            .task(id: tmdbVideosKey) {
                await loadTMDbVideos()
            }
            .toolbar(.hidden, for: .navigationBar)
            .vividBackground()
            .vividNavigationTitleDisplayMode(.inline)
            .task(id: contentId) {
                loadingDetail = true
                await load()
                guard !Task.isCancelled else { return }
                loadingDetail = false
                settleEarlyPin()
                if needsReturnRefresh { await refreshAfterReturn(readsTitle: false) }
            }
            .loadsUpcomingEpisodes(viewModel)
            // An episode that's about to open its series holds the music instead.
            .themeMusicClaim(viewModel.detail.flatMap { redirectTarget(for: $0) == nil ? ThemeMusicItem($0) : nil })
            .onAppear {
                isShowing = true
                Self.log.debug("itemDetail.appear contentId=\(contentId, privacy: .public) pathDepth=\(router.path.count, privacy: .public)")
                probeRemoteTrailers()
            }
            .onDisappear {
                isShowing = false
                pendingPlay = nil
                returnRefresh?.cancel()
                seasonSelectionTask?.cancel()
                Self.log.debug("itemDetail.disappear contentId=\(contentId, privacy: .public) pathDepth=\(router.path.count, privacy: .public)")
                viewModel.cancelDeferredEpisodeFavoriteStateRefresh()
                // A page that pops proves the YouTube hand-off didn't take over.
                TVTrailerReturnStore.shared.clear()
            }
            .onChange(of: scenePhase) { _, phase in
                // A waiting Play press doesn't outlast leaving the app.
                if phase != .active { pendingPlay = nil }
                guard phase == .active else { return }
                probeRemoteTrailers()
                TVTrailerReturnStore.shared.clear()
            }
            .onReceive(NotificationCenter.default.publisher(for: .titlePagesShouldRefresh)) { _ in
                vividDidReturn()
            }
            .onReceive(NotificationCenter.default.publisher(for: .tvPlaybackStateDidRefresh)) { notification in
                guard let event = notification.object as? TVPlaybackStateRefreshEvent else { return }
                applyCompletedPlayback(event)
            }
            .onChange(of: viewModel.episodesBySeason.keys.sorted()) { _, _ in
                guard let pendingCompletion else { return }
                applyCompletedPlayback(pendingCompletion)
            }
    }

    @ViewBuilder
    private var content: some View {
        if let detail = viewModel.detail {
            page(for: detail)
        } else if let error = viewModel.error {
            ErrorView(state: error) {
                Task { await viewModel.loadDetail(contentId: contentId) }
            }
        } else {
            TVDetailLoadingPage(seed: seed)
        }
    }

    @ViewBuilder
    private func page(for detail: ItemDetail) -> some View {
        if detail.type == "season" {
            seasonPage(detail)
        } else if let redirect = redirectTarget(for: detail) {
            Color.clear
                .task(id: redirect) {
                    await runRedirect(redirect)
                }
        } else if detail.type == "series" {
            seriesPage(detail)
        } else {
            moviePage(detail)
        }
    }

    // MARK: - Pages

    private var pageActions: TVDetailPageActions {
        TVDetailPageActions(
            selectPerson: { personId in
                guard let id = Int(personId) else { return }
                router.navigate(to: .personDetail(personId: id))
            },
            selectItem: { id in
                router.navigate(to: .itemDetail(contentId: id))
            },
            toggleFavorite: { Task { await viewModel.toggleFavorite() } },
            toggleWatchlist: { Task { await viewModel.toggleWatchlist() } },
            toggleWatched: { Task { await viewModel.toggleWatched() } },
            setEpisodeWatched: { [viewModel] id, played in
                await viewModel.setEpisodeWatched(contentId: id, played: played)
            },
            setEpisodeFavorite: { [viewModel] id, favorite in
                await viewModel.setEpisodeFavorite(contentId: id, isFavorite: favorite)
            },
            selectTrailer: { selectTrailer($0) }
        )
    }

    private func nextUpPicks(for episode: EpisodeListItem?) -> TVDetailNextUpPicks {
        let matches = episode != nil && nextUp.detail?.contentId == episode?.contentId
        let pick = playbackSelection(version: matches ? nextUpVersion : nil, current: false)
        return TVDetailNextUpPicks(
            fileId: matches ? viewModel.preferredNextUpFileId : nil,
            audio: pick.audio,
            subtitle: pick.subtitle,
            pickVersion: { pickNextUpVersion($0) },
            pickEdition: { pickNextUpEdition($0, on: $1) },
            pickAudio: { pickNextUpAudio($0) },
            pickSubtitle: { pickNextUpSubtitle($0) }
        )
    }

    private func moviePage(_ detail: ItemDetail) -> some View {
        TVMovieDetailPage(
            viewModel: viewModel,
            detail: detail,
            contentId: contentId,
            supportingDetail: supportingDetail(for: detail),
            trailerEntries: trailerEntries,
            actions: pageActions,
            play: { playMovie(fromBeginning: $0) },
            pickVersion: { pickMovieVersion($0) },
            pickEdition: { pickMovieEdition($0) },
            pickAudio: { pickMovieAudio($0) },
            pickSubtitle: { pickMovieSubtitle($0) },
            selectEpisode: { id in
                guard id != contentId else { return }
                router.replaceCurrent(with: .itemDetail(contentId: id))
            },
            playEpisodeShortcut: { presentEpisodeShortcut($0) }
        )
        .task(id: detail.type == "episode" ? detail.seriesId : nil) {
            await loadParentSeries(for: detail)
        }
    }

    private func seriesPage(_ detail: ItemDetail) -> some View {
        let target = seriesPlayTarget
        return TVSeriesDetailPage(
            viewModel: viewModel,
            detail: detail,
            contentId: contentId,
            playTarget: target,
            activeEpisodeId: activeEpisodeId,
            nextUp: nextUp,
            picks: nextUpPicks(for: target),
            trailerEntries: trailerEntries,
            actions: pageActions,
            selectSeason: { selectSeriesSeason($0) },
            retrySeasons: retrySeriesSeasons,
            waitingForPlay: pendingPlay != nil,
            waitForPlay: waitForPlay,
            playEpisode: { id, fromBeginning in
                pendingPlay = nil
                shuffleTask?.task.cancel()
                shuffleTask = nil
                activateEpisode(id)
                playSeriesEpisode(id, fromBeginning: fromBeginning)
            },
            shuffle: { shuffleSeries(detail) }
        )
        .alert(
            shuffleProblem?.title ?? "",
            isPresented: Binding(get: { shuffleProblem != nil }, set: { if !$0 { shuffleProblem = nil } }),
            presenting: shuffleProblem
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { problem in
            Text(verbatim: problem.message)
        }
        .onDisappear {
            shuffleTask?.task.cancel()
            shuffleTask = nil
            seasonStills.stopPrefetching()
        }
        .onChange(of: target?.contentId) { resolvePlay($1, series: true) }
        .onChange(of: nextUpListed) { previous, _ in nextUpListedDidChange(from: previous) }
        .onChange(of: waitingForEpisodes) { _, _ in resolvePlay(target?.contentId, series: true) }
        .task(id: target?.contentId) {
            await loadSeriesNextUp(target?.contentId)
        }
        .task(id: viewModel.selectedSeason?.contentId, priority: .background) {
            await TVDetailPlaybackRules.warmNeighbourSeasons(of: viewModel, stills: seasonStills)
        }
    }

    private func seasonPage(_ detail: ItemDetail) -> some View {
        let next = TVDetailPlaybackRules.nextUpEpisode(in: viewModel.episodes)
        return TVSeasonDetailPage(
            viewModel: viewModel,
            detail: detail,
            nextUpEpisode: next,
            nextUp: nextUp,
            picks: nextUpPicks(for: next),
            actions: pageActions,
            selectEpisode: { router.navigate(to: .itemDetail(contentId: $0)) },
            selectSeason: { season in
                guard season.contentId != detail.contentId else { return }
                router.navigate(to: .itemDetail(contentId: season.contentId))
            },
            waitingForPlay: pendingPlay != nil,
            waitForPlay: waitForPlay,
            playEpisode: { id, fromBeginning in
                pendingPlay = nil
                playSeasonEpisode(id, fromBeginning: fromBeginning)
            }
        )
        .onChange(of: next?.contentId) { resolvePlay($1, series: false) }
        .onChange(of: nextUpListed) { previous, _ in nextUpListedDidChange(from: previous) }
        .onChange(of: waitingForEpisodes) { _, _ in resolvePlay(next?.contentId, series: false) }
        .task(id: next?.contentId) {
            await loadSeasonNextUp(next?.contentId)
        }
    }

    private var waitingForEpisodes: Bool {
        (loadingDetail || viewModel.isLoadingEpisodes || viewModel.isChoosingEpisode) && viewModel.error == nil
    }

    private func waitForPlay() {
        guard pendingPlay == nil, waitingForEpisodes else { return }
        shuffleTask?.task.cancel()
        shuffleTask = nil
        // A page that's opening can settle on another season's episode.
        let season = viewModel.isSettlingPlay ? nil : viewModel.selectedSeason?.contentId
        pendingPlay = (VividPlaybackHold.shared.waitingStart(), router.path, season, activeEpisodeId)
    }

    private func resolvePlay(_ id: String?, series: Bool) {
        guard let press = pendingPlay else { return }
        guard id != nil || !waitingForEpisodes else { return }
        pendingPlay = nil
        guard let id, viewModel.error == nil, router.path == press.path,
              press.season == nil || press.season == viewModel.selectedSeason?.contentId,
              press.episode == activeEpisodeId || (press.episode == nil && activeEpisodeId == id),
              VividPlaybackHold.shared.permitsPlay(.viewer(press.start)) else { return }
        if series {
            activateEpisode(id)
            playSeriesEpisode(id, fromBeginning: false, pressedAt: press.start)
        } else {
            playSeasonEpisode(id, fromBeginning: false, pressedAt: press.start)
        }
    }

    // MARK: - Main load

    private func load() async {
        seasonSelectionTask?.cancel()
        selectionGeneration += 1
        let generation = selectionGeneration

        if let staged = TVSeriesDetailNavigationContextStore.take(for: contentId) {
            pendingContext = staged
            activeEpisodeId = staged.episodeContentId
        }
        // The pending context outlives a cancelled run until it resolves.
        let context = pendingContext
        viewModel.initialResumeSeasonNumber = context?.seasonNumber
        if let context {
            viewModel.jellyfinResumeEpisode = MediaServerProvider.active == .jellyfin
                ? (contentId: context.episodeContentId, seasonNumber: Optional(context.seasonNumber))
                : nil
        } else if !hasLoadedOnce {
            viewModel.jellyfinResumeEpisode = nil
        }

        // The season's task can already have painted its selectors.
        if viewModel.detail?.type != "season"
            || nextUp.detail?.contentId != TVDetailPlaybackRules.nextUpEpisode(in: viewModel.episodes)?.contentId {
            nextUp = TVDetailNextUp()
        }
        // A new page can inherit a cached model from a previous visit.
        let scope = VividCacheScope.current
        if !hasLoadedOnce {
            viewModel.cancelDeferredEpisodeFavoriteStateRefresh()
            viewModel.episodeFavoriteStates.removeAll()
        }
        parentSeries = nil
        failedRedirectId = nil

        hasStartedLoad = true
        await viewModel.loadDetail(contentId: contentId, preserveSeasonSelection: hasLoadedOnce && context == nil)
        guard !Task.isCancelled, generation == selectionGeneration else { return }

        if let context, viewModel.detail?.type == "series", !isResolved(context),
           let season = viewModel.seasons.first(where: { $0.seasonNumber == context.seasonNumber }) {
            await viewModel.selectSeason(season, forceRefresh: true)
        }
        guard !Task.isCancelled, generation == selectionGeneration else { return }

        // Recheck after the episode load, which cancels any earlier refresh.
        if hasLoadedOnce, scope == VividCacheScope.current {
            viewModel.recheckShownEpisodeFavorites()
        }
        hasLoadedOnce = viewModel.detail?.contentId == contentId
        if let context, isResolved(context) {
            pendingContext = nil
            viewModel.initialResumeSeasonNumber = nil
        }
    }

    /// A target pinned before the first load follows what the load brought.
    private func settleEarlyPin() {
        if let earlyPin, activeEpisodeId == earlyPin {
            activeEpisodeId = TVDetailPlaybackRules.targetAfterFirstLoad(pinned: earlyPin, earlier: earlyCarryOn, of: viewModel)
        }
        earlyPin = nil
        earlyCarryOn = nil
    }

    // MARK: - Back from the background

    /// The title can have been watched on another device meanwhile, so
    /// Resume needs its new position. A page under another one waits until
    /// it's back, and closing the player refreshes what it played.
    private func vividDidReturn() {
        guard !router.isPlayerOpen, viewModel.detail != nil else { return }
        needsReturnRefresh = true
        guard isShowing else { return }
        returnRefresh?.cancel()
        returnRefresh = Task { await refreshAfterReturn(readsTitle: true) }
    }

    private func refreshAfterReturn(readsTitle: Bool) async {
        let finished = await viewModel.refreshAfterReturn(
            contentId: contentId, playTarget: activeEpisodeId, readsTitle: readsTitle
        )
        guard !Task.isCancelled else { return }
        needsReturnRefresh = false
        guard let finished, finished == activeEpisodeId else { return }
        applyCompletedPlayback(TVPlaybackStateRefreshEvent(
            refreshedContentIds: [contentId], completions: [finished: .now]
        ))
    }

    /// The context's season is selected and holds its episode.
    private func isResolved(_ context: TVSeriesDetailNavigationContextStore.Context) -> Bool {
        viewModel.selectedSeason?.seasonNumber == context.seasonNumber
            && viewModel.episodes.contains { $0.contentId == context.episodeContentId }
    }

    // MARK: - Episode redirect

    private struct RedirectTarget: Hashable {
        let seriesId: String
        let seasonNumber: Int
        let episodeId: String
    }

    private func redirectTarget(for detail: ItemDetail) -> RedirectTarget? {
        guard detail.type == "episode" else { return nil }
        let seriesId = detail.seriesId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !seriesId.isEmpty, seriesId != detail.contentId,
              let seasonNumber = detail.seasonNumber,
              detail.contentId != failedRedirectId else { return nil }
        return RedirectTarget(seriesId: seriesId, seasonNumber: seasonNumber, episodeId: detail.contentId)
    }

    private func runRedirect(_ target: RedirectTarget) async {
        let key = CacheKey.itemDetail(target.seriesId)
        if let cached: ItemDetail = ResponseCache.shared.get(key), cached.type == "series" {
            route(to: target)
            return
        }
        do {
            let series = try await MetadataRequestPool.shared.itemDetail(contentId: target.seriesId)
            guard !Task.isCancelled, contentId == target.episodeId else { return }
            guard series.type == "series" else {
                failedRedirectId = target.episodeId
                return
            }
            ResponseCache.shared.set(series, for: key)
            route(to: target)
        } catch {
            guard !Task.isCancelled, contentId == target.episodeId else { return }
            failedRedirectId = target.episodeId
        }
    }

    /// Replaces the episode with its series, so Back returns to wherever the
    /// episode was opened from.
    private func route(to target: RedirectTarget) {
        guard contentId == target.episodeId else { return }
        TVSeriesDetailNavigationContextStore.stage(
            seriesContentId: target.seriesId,
            seasonNumber: target.seasonNumber,
            episodeContentId: target.episodeId
        )
        router.replaceCurrent(with: .itemDetail(contentId: target.seriesId))
    }

    // MARK: - Older layout's parent series

    private func loadParentSeries(for detail: ItemDetail) async {
        guard detail.type == "episode", let seriesId = detail.seriesId, !seriesId.isEmpty else {
            parentSeries = nil
            return
        }
        let key = CacheKey.itemDetail(seriesId)
        if let cached: ItemDetail = ResponseCache.shared.get(key) {
            parentSeries = cached
        }
        do {
            let series = try await MetadataRequestPool.shared.itemDetail(contentId: seriesId)
            guard !Task.isCancelled else { return }
            ResponseCache.shared.set(series, for: key)
            parentSeries = series
        } catch {
            // Keep what is shown.
        }
    }

    /// The series an episode belongs to, for its logo, title and cast. A
    /// series page that launched the episode has cached it already.
    private func supportingDetail(for detail: ItemDetail) -> ItemDetail? {
        if let parentSeries { return parentSeries }
        guard detail.type == "episode", let seriesId = detail.seriesId, !seriesId.isEmpty else { return nil }
        return ResponseCache.shared.get(CacheKey.itemDetail(seriesId))
    }

    // MARK: - Trailers

    private var tmdbVideosKey: String {
        "\(viewModel.detail?.contentId ?? "")|\(TVTMDbStore.shared.contextKey)"
    }

    private func loadTMDbVideos() async {
        tmdbVideos = []
        let store = TVTMDbStore.shared
        guard let detail = viewModel.detail, store.isConfigured else { return }
        let context = store.contextKey
        do {
            let videos = try await store.videos(contentId: detail.contentId)
            guard !Task.isCancelled, store.contextKey == context else { return }
            tmdbVideos = videos
            tmdbVideosContext = context
        } catch {
            // No trailers.
        }
    }

    private var trailerEntries: [TrailerRailEntry] {
        let store = TVTMDbStore.shared
        let videos = store.isConfigured && tmdbVideosContext == store.contextKey ? tmdbVideos : nil
        return TrailerRail.entries(videos: videos, extras: viewModel.detail?.extras, allowRemote: allowsRemoteTrailers)
    }

    /// The simulator always shows remote trailers so the full layout can be
    /// built; a device needs the YouTube app.
    private func probeRemoteTrailers() {
        #if targetEnvironment(simulator)
        allowsRemoteTrailers = true
        #else
        allowsRemoteTrailers = URL(string: "youtube://").map { UIApplication.shared.canOpenURL($0) } ?? false
        #endif
    }

    private func selectTrailer(_ entry: TrailerRailEntry) {
        switch entry {
        case .remote(let video):
            let store = TVTrailerReturnStore.shared
            store.saveHandoff(contentId: contentId)
            guard let url = TrailerRail.youtubeDeepLinkURL(siteKey: video.siteKey) else {
                store.clear()
                return
            }
            UIApplication.shared.open(url, options: [:]) { opened in
                if !opened { store.clear() }
            }
        case .local(let extra):
            router.navigate(
                to: .player(contentId: extra.contentId, startFromBeginning: true, resumePosition: nil),
                viewerStart: VividPlaybackHold.shared.viewerStamp())
        }
    }

    // MARK: - Completed playback

    private func applyCompletedPlayback(_ event: TVPlaybackStateRefreshEvent) {
        guard event.refreshedContentIds.contains(contentId),
              viewModel.detail?.type == "series",
              !event.completions.isEmpty else { return }
        // An episode marked unwatched since it finished stays that way.
        let completed = viewModel.completionsStillStanding(event.completions)
        guard !completed.isEmpty else {
            pendingCompletion = nil
            return
        }
        pendingPlay = nil
        let carriedOn = viewModel.carryOn
        viewModel.applyCompletedPlayback(contentIds: completed)
        if let next = TVDetailPlaybackRules.carriedOn(from: activeEpisodeId, completed: completed, to: viewModel.carryOn,
                                                      pages: viewModel.episodesBySeason) {
            activeEpisodeId = next
            pendingCompletion = nil
            return
        }
        guard let outcome = TVDetailPlaybackRules.completionOutcome(
            completed: completed,
            activeEpisodeId: activeEpisodeId,
            seasons: viewModel.seasons,
            pages: viewModel.episodesBySeason
        ) else { return }
        if let id = outcome.activeEpisodeId {
            activeEpisodeId = id
        }
        if let carriedOn, completed.contains(carriedOn.episodeId), viewModel.carryOn == nil {
            settleSeasonEnd(after: carriedOn, completed: completed)
        }
        pendingCompletion = outcome.staysPending ? event : nil
    }
}

extension TVItemDetailView {
    /// Carrying on brought the viewer to the end of a season, which Silo can
    /// list without its finale. When that's so, Play goes back to the usual
    /// episode rather than on. When the season has ended, a rewatch goes on
    /// too, which the rule for unwatched episodes doesn't do.
    private func settleSeasonEnd(after carriedOn: SeriesCarryOn, completed: Set<String>) {
        let (target, played) = (activeEpisodeId, episodesPlayed)
        let hasMovedOn = viewModel.episodesBySeason.contains { page in
            page.key > carriedOn.season && page.value.contains { $0.contentId == target }
        }
        guard hasMovedOn || target.map(completed.contains) == true else { return }
        Task {
            guard let isMissing = await viewModel.isMissingAFinale(season: carriedOn.season),
                  activeEpisodeId == target, episodesPlayed == played, viewModel.carryOn == nil else { return }
            if isMissing {
                if let usual = TVDetailPlaybackRules.openingEpisode(of: viewModel) { activeEpisodeId = usual.contentId }
            } else if !hasMovedOn, let next = viewModel.carryOnIntoNextSeason(from: carriedOn, finished: completed) {
                viewModel.carryOn = next
                activeEpisodeId = next.episodeId
            }
        }
    }
}

// MARK: - Playback actions

extension TVItemDetailView {
    private func playbackSelection(version: FileVersion?, current: Bool) -> QueueEditionSelection {
        QueueEditionSelection(
            selected: current ? viewModel.preferredVersionFileId : viewModel.preferredNextUpFileId,
            version: version,
            audio: current ? viewModel.preferredAudioTrackIndex : viewModel.preferredNextUpAudioTrackIndex,
            audioFileID: current ? viewModel.preferredAudioFileID : viewModel.preferredNextUpAudioFileID,
            subtitle: TVDetailPlaybackRules.sanitisedSubtitle(
                current ? viewModel.preferredSubtitleTrackIndex : viewModel.preferredNextUpSubtitleTrackIndex,
                version: version
            )
        )
    }

    // Only the episode whose selectors are on screen owns their picks.
    private func enqueue(_ episode: EpisodeListItem?, next: Bool) {
        guard let detail = viewModel.detail else { return }
        let isSeries = detail.type == "series"
        let id = episode?.contentId ?? detail.contentId
        let current = id == detail.contentId
        let matching = current ? detail : nextUp.detail
        let selected = current ? viewModel.preferredVersionFileId : viewModel.preferredNextUpFileId
        let version = matching?.contentId == id
            ? TVDetailPlaybackRules.effectiveVersion(of: matching, filePick: selected, listed: current ? nil : episode?.userData)
            : nil
        let pick = playbackSelection(version: version, current: current)
        var file = pick.fileID
        let choice = LucidSubtitleInventory.shared.queueChoice(contentID: id, fileID: version?.fileId)
        let download = choice == nil ? OpenSubtitlesStore.shared.queueSelection(
            contentID: id, fileID: file ?? version?.fileId
        ) : nil
        if file == nil, choice != nil || download != nil { file = version?.fileId }
        let entry = PlaybackQueueEntry(
            contentId: id,
            title: episode.map { EpisodeCardCaption.ownTitle($0.title) ?? String(localized: "Episode \(String($0.episodeNumber))") } ?? detail.title,
            seriesId: isSeries ? detail.contentId : detail.seriesId,
            seriesTitle: isSeries ? detail.title : detail.seriesTitle,
            seasonNumber: episode?.seasonNumber ?? detail.seasonNumber,
            episodeNumber: episode?.episodeNumber ?? detail.episodeNumber,
            preferredFileId: file,
            audioTrackIndex: pick.audio,
            subtitleTrackIndex: pick.subtitle,
            subtitleChoice: choice, downloadedSubtitle: download,
            editionName: file == nil ? PlaybackEditions.name(ofFile: version?.fileId, in: matching?.versions ?? [])
                : version.map { PlaybackEditions.displayLabel(for: $0) },
            edition: PlaybackEditions.editionId(of: version, in: matching?.versions ?? []),
            hidesTitle: episode?.hidesTitle ?? false
        )
        PlaybackQueue.shared.add(entry, next: next)
    }

    // MARK: Movie page

    private func playMovie(fromBeginning: Bool) {
        guard let detail = viewModel.detail else { return }
        let version = TVDetailPlaybackRules.effectiveVersion(of: detail, filePick: viewModel.preferredVersionFileId)
        let fromBeginning = fromBeginning || TVDetailPlaybackRules.startsOver(
            version, contentId: contentId, seriesId: detail.type == "episode" ? detail.seriesId : nil,
            versions: detail.versions, userData: detail.userData
        )
        let resume = fromBeginning
            ? nil
            : TVDetailPlaybackRules.resumePosition(detail.userData?.positionSeconds, duration: detail.userData?.durationSeconds)
        let pick = playbackSelection(version: version, current: true)
        navigateToPlayer(contentId: contentId, fileId: pick.fileID, audio: pick.audio, subtitle: pick.subtitle,
                         fromBeginning: fromBeginning, resume: resume,
                         edition: PlaybackEditions.editionId(of: version, in: detail.versions ?? []))
    }

    private func pickMovieVersion(_ fileId: Int?) {
        viewModel.preferredVersionFileId = fileId
        TVDetailPlaybackRules.rememberEdition(of: fileId, on: viewModel.detail)
        let version = TVDetailPlaybackRules.effectiveVersion(of: viewModel.detail, filePick: fileId)
        viewModel.preferredAudioTrackIndex = DetailVersionSelection.audioIndex(
            viewModel.preferredAudioTrackIndex, fileID: viewModel.preferredAudioFileID,
            versions: viewModel.detail?.versions, switchingTo: version
        )
        viewModel.preferredAudioFileID = viewModel.preferredAudioTrackIndex == nil ? nil : version?.fileId
        viewModel.preferredSubtitleTrackIndex = TVDetailPlaybackRules.sanitisedSubtitle(viewModel.preferredSubtitleTrackIndex, version: version)
    }

    private func pickMovieEdition(_ edition: String) {
        TVDetailPlaybackRules.chooseEdition(edition, on: viewModel.detail) { pickMovieVersion($0) }
    }

    private func pickMovieAudio(_ index: Int?) {
        let version = TVDetailPlaybackRules.effectiveVersion(of: viewModel.detail, filePick: viewModel.preferredVersionFileId)
        viewModel.preferredAudioFileID = version?.fileId
        viewModel.preferredAudioTrackIndex = TVDetailPlaybackRules.sanitisedAudio(index, version: version)
    }

    private func pickMovieSubtitle(_ index: Int?) {
        viewModel.preferredSubtitleTrackWasManuallySelected = true
        let version = TVDetailPlaybackRules.effectiveVersion(of: viewModel.detail, filePick: viewModel.preferredVersionFileId)
        viewModel.preferredSubtitleTrackIndex = TVDetailPlaybackRules.sanitisedSubtitle(index, version: version)
    }

    /// Play/Pause on another episode in the older layout's rail presents the
    /// player for it, returning to that episode's page.
    private func presentEpisodeShortcut(_ episodeId: String) {
        let episode = viewModel.episodes.first { $0.contentId == episodeId }
        let resume = TVDetailPlaybackRules.resumePosition(
            episode?.userData?.positionSeconds,
            duration: episode?.userData?.durationSeconds
        )
        router.presentPlayer(contentId: episodeId, resumePosition: resume, returnToContentId: episodeId,
                             viewerStart: VividPlaybackHold.shared.viewerStamp())
    }

    // MARK: Next-up picks (season and series pages)

    private var nextUpVersion: FileVersion? {
        TVDetailPlaybackRules.effectiveVersion(of: nextUp.detail, filePick: viewModel.preferredNextUpFileId,
                                               listed: nextUpListed)
    }

    /// The next-up episode's progress in the page's episode list.
    private var nextUpListed: LeafItemUserData? {
        nextUp.detail.flatMap { listedEpisode($0.contentId) }?.userData
    }

    private func listedEpisode(_ episodeId: String) -> EpisodeListItem? {
        viewModel.episodes.first { $0.contentId == episodeId }
            ?? viewModel.episodesBySeason.values.lazy.compactMap { $0.first { $0.contentId == episodeId } }.first
    }

    /// A list read again can name another cut, so another file is shown.
    /// Track picks made on the one before go with it.
    private func nextUpListedDidChange(from previous: LeafItemUserData?) {
        // Details without files say nothing about a pick from the watch cache.
        guard nextUp.detail?.versions?.isEmpty == false else { return }
        reconcileNextUpPicks(previousFile: TVDetailPlaybackRules.effectiveVersion(
            of: nextUp.detail, filePick: viewModel.preferredNextUpFileId, listed: previous
        )?.fileId)
    }

    private func pickNextUpVersion(_ fileId: Int?) {
        viewModel.preferredNextUpFileId = fileId
        TVDetailPlaybackRules.rememberEdition(of: fileId, on: nextUp.detail)
        let version = nextUpVersion
        viewModel.preferredNextUpAudioTrackIndex = DetailVersionSelection.audioIndex(
            viewModel.preferredNextUpAudioTrackIndex, fileID: viewModel.preferredNextUpAudioFileID,
            versions: nextUp.detail?.versions, switchingTo: version
        )
        viewModel.preferredNextUpAudioFileID = viewModel.preferredNextUpAudioTrackIndex == nil ? nil : version?.fileId
        viewModel.preferredNextUpSubtitleTrackIndex = sanitisedNextUpSubtitle(viewModel.preferredNextUpSubtitleTrackIndex, version: version)
    }

    /// The same as `pickMovieEdition`, for the whole series. `episode` is what
    /// the page built its menu from, which can be a cached detail while
    /// `nextUp` has none.
    private func pickNextUpEdition(_ edition: String, on episode: ItemDetail?) {
        TVDetailPlaybackRules.chooseEdition(edition, on: episode) { pickNextUpVersion($0) }
    }

    private func pickNextUpAudio(_ index: Int?) {
        viewModel.preferredNextUpAudioFileID = nextUpVersion?.fileId
        viewModel.preferredNextUpAudioTrackIndex = sanitisedNextUpAudio(index, version: nextUpVersion)
    }

    private func pickNextUpSubtitle(_ index: Int?) {
        viewModel.preferredNextUpSubtitleTrackIndex = sanitisedNextUpSubtitle(index, version: nextUpVersion)
    }

    /// Without a next-up detail every pick is cleared.
    private func sanitisedNextUpAudio(_ pick: Int?, version: FileVersion?) -> Int? {
        guard nextUp.detail != nil else { return nil }
        return TVDetailPlaybackRules.sanitisedAudio(pick, version: version)
    }

    private func sanitisedNextUpSubtitle(_ pick: Int?, version: FileVersion?) -> Int? {
        guard nextUp.detail != nil else { return nil }
        return TVDetailPlaybackRules.sanitisedSubtitle(pick, version: version)
    }

    private func clearNextUpPicks() {
        viewModel.preferredNextUpFileId = nil
        viewModel.preferredNextUpAudioTrackIndex = nil
        viewModel.preferredNextUpSubtitleTrackIndex = nil
    }

    // MARK: Season page

    private func playSeasonEpisode(_ episodeId: String, fromBeginning: Bool, pressedAt: ViewerStartStamp? = nil) {
        pendingCompletion = nil
        let episode = viewModel.episodes.first { $0.contentId == episodeId }
        let version = nextUp.detail?.contentId == episodeId ? nextUpVersion : nil
        let fromBeginning = fromBeginning || (version != nil && TVDetailPlaybackRules.startsOver(
            version, contentId: episodeId, seriesId: nextUp.detail?.seriesId, versions: nextUp.detail?.versions,
            userData: episode?.userData ?? nextUp.detail?.userData
        ))
        let resume = fromBeginning
            ? nil
            : TVDetailPlaybackRules.resumePosition(episode?.userData?.positionSeconds, duration: episode?.userData?.durationSeconds)
        let pick = playbackSelection(version: version, current: false)
        navigateToPlayer(
            contentId: episodeId,
            fileId: TVDetailPlaybackRules.playFileID(pick, shown: version),
            audio: pick.audio,
            subtitle: pick.subtitle,
            fromBeginning: fromBeginning,
            resume: resume,
            edition: PlaybackEditions.editionId(of: version, in: nextUp.detail?.versions ?? []),
            pressedAt: pressedAt
        )
    }

    private func loadSeasonNextUp(_ episodeId: String?) async {
        guard let episodeId else {
            nextUp = TVDetailNextUp()
            clearNextUpPicks()
            return
        }
        clearNextUpPicks()
        await TVDetailPlaybackRules.loadSeasonNextUp(episodeId, requests: viewModel.requests) {
            let previousFile = nextUpVersion?.fileId
            nextUp = $0
            reconcileNextUpPicks(previousFile: previousFile)
        }
    }

    /// Fresh details can replace the cached ones the viewer picked from.
    /// A file pick the new details don't have is dropped with its tracks,
    /// so Play never asks for a file the page no longer shows. Track picks
    /// are numbers within one file, so they're dropped whenever the file
    /// that would play changes.
    private func reconcileNextUpPicks(previousFile: Int?) {
        let versions = nextUp.detail?.versions ?? []
        if let file = viewModel.preferredNextUpFileId, !versions.contains(where: { $0.fileId == file }) {
            clearNextUpPicks()
            return
        }
        if nextUpVersion?.fileId != previousFile {
            viewModel.preferredNextUpAudioTrackIndex = nil
            viewModel.preferredNextUpSubtitleTrackIndex = nil
            return
        }
        viewModel.preferredNextUpAudioTrackIndex = sanitisedNextUpAudio(
            viewModel.preferredNextUpAudioTrackIndex, version: nextUpVersion
        )
        viewModel.preferredNextUpSubtitleTrackIndex = sanitisedNextUpSubtitle(
            viewModel.preferredNextUpSubtitleTrackIndex, version: nextUpVersion
        )
    }

    // MARK: Series page

    /// The episode Play starts: the pinned episode once there is one,
    /// otherwise the opening season's next-up episode.
    private var seriesPlayTarget: EpisodeListItem? {
        if let activeEpisodeId {
            if let match = viewModel.episodes.first(where: { $0.contentId == activeEpisodeId }) {
                return EpisodeShuffleQueue.canPlay(match) ? match : TVDetailPlaybackRules.nextUpEpisode(in: viewModel.episodes)
            }
            for page in viewModel.episodesBySeason.values {
                if let match = page.first(where: { $0.contentId == activeEpisodeId }) {
                    return EpisodeShuffleQueue.canPlay(match) ? match : TVDetailPlaybackRules.nextUpEpisode(in: page)
                }
            }
            return nil
        }
        // The server's dates could still name another one.
        if viewModel.datesCouldChoose, viewModel.isSettlingPlay || !hasStartedLoad { return nil }
        return TVDetailPlaybackRules.openingEpisode(of: viewModel)
    }

    private func activateEpisode(_ episodeId: String) {
        episodesPlayed += 1
        activeEpisodeId = episodeId
        earlyPin = nil
        pendingCompletion = nil
    }

    private func playSeriesEpisode(_ episodeId: String, fromBeginning: Bool, pressedAt: ViewerStartStamp? = nil) {
        pendingCompletion = nil
        let start = TVDetailPlaybackRules.seriesStart(
            of: episodeId, seriesId: contentId, episode: listedEpisode(episodeId), detail: nextUp.detail,
            filePick: viewModel.preferredNextUpFileId, fromBeginning: fromBeginning
        ) { playbackSelection(version: $0, current: false) }
        navigateToPlayer(
            contentId: episodeId,
            fileId: start.fileId,
            audio: start.audio,
            subtitle: start.subtitle,
            fromBeginning: start.fromBeginning,
            resume: start.resume,
            edition: start.edition,
            pressedAt: pressedAt
        )
    }

    /// Gathers every regular episode in a random order and plays the first,
    /// from its start. The player follows the order through Next Up. The
    /// page's Play target doesn't move, since the order isn't the series'.
    private func shuffleSeries(_ series: ItemDetail) {
        pendingPlay = nil
        guard shuffleTask == nil else { return }
        // Shuffle was pressed now; gathering the episodes can take a while.
        let start = VividPlaybackHold.shared.waitingStart()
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
            pendingCompletion = nil
            EpisodeShuffleHandoff.shared.stage(queue)
            navigateToPlayer(contentId: first.contentId, fileId: nil, audio: nil, subtitle: nil,
                             fromBeginning: true, resume: nil, pressedAt: pressedAt)
        }
        shuffleTask = (task, start)
    }

    /// Selects a season from the shelf. A newer request always wins, and a
    /// superseded one never starts after it.
    private func selectSeriesSeason(_ season: Season) {
        // Load Season pressed again while that season is still loading.
        if viewModel.isLoadingEpisodes, viewModel.selectedSeason?.contentId == season.contentId { return }
        // The list following Play to its season isn't the viewer's choice, so
        // a waiting press and the page's own load go on.
        let target = TVDetailPlaybackRules.listTarget(playTarget: seriesPlayTarget, activeEpisodeId: activeEpisodeId, of: viewModel)
        if pendingContext != nil || season.seasonNumber != target?.seasonNumber {
            pendingPlay = nil
            selectionGeneration += 1
        }
        pendingContext = nil
        viewModel.initialResumeSeasonNumber = nil
        seasonSelectionTask?.cancel()
        let generation = selectionGeneration
        seasonSelectionTask = Task { @MainActor in
            guard !Task.isCancelled, generation == selectionGeneration else { return }
            await viewModel.selectSeason(season)
            guard !Task.isCancelled, generation == selectionGeneration else { return }
            seasonSelectionTask = nil
        }
    }

    /// Asks again for a season list that failed. The page still opens on the
    /// episode it was opened at.
    private func retrySeriesSeasons() {
        guard !viewModel.isLoadingEpisodes else { return }
        seasonSelectionTask?.cancel()
        selectionGeneration += 1
        let generation = selectionGeneration
        seasonSelectionTask = Task { @MainActor in
            guard !Task.isCancelled, generation == selectionGeneration else { return }
            await viewModel.retryEpisodes()
            guard !Task.isCancelled, generation == selectionGeneration else { return }
            seasonSelectionTask = nil
            if let context = pendingContext, isResolved(context) {
                pendingContext = nil
                viewModel.initialResumeSeasonNumber = nil
            }
        }
    }

    private func loadSeriesNextUp(_ episodeId: String?) async {
        guard let episodeId else {
            nextUp = TVDetailNextUp()
            clearNextUpPicks()
            return
        }
        // Later browsing or episode focus never retargets Play.
        if activeEpisodeId == nil {
            activeEpisodeId = episodeId
            if !hasLoadedOnce {
                earlyPin = episodeId
                earlyCarryOn = viewModel.carryOn
            }
        }
        let key = CacheKey.itemDetail(episodeId)
        let cached: ItemDetail? = ResponseCache.shared.get(key)
        let usableCache = cached.flatMap { ($0.versions ?? []).isEmpty ? nil : $0 }
        nextUp = TVDetailNextUp(detail: usableCache, isLoading: true, isLoaded: usableCache != nil)
        clearNextUpPicks()

        let pool = MetadataRequestPool.shared
        async let watchRequest = try? pool.watchDetail(contentId: episodeId)
        do {
            let item = try await pool.itemDetail(contentId: episodeId)
            guard !Task.isCancelled else { return }
            if usableCache == nil, !(item.versions ?? []).isEmpty {
                // Fill the selectors without waiting for the watch detail.
                nextUp.detail = item
                nextUp.isLoaded = true
                nextUp.isLoading = false
            }
            let watch = await watchRequest
            guard !Task.isCancelled else { return }
            var enriched: ItemDetail?
            if let watch {
                enriched = await TVDetailPlaybackRules.enrich(item, watch: watch)
            }
            guard !Task.isCancelled else { return }
            if let enriched, !(enriched.versions ?? []).isEmpty {
                ResponseCache.shared.set(enriched, for: key)
                nextUp.detail = enriched
            } else {
                nextUp.detail = nextUp.detail ?? item
            }
            nextUp.isLoaded = true
        } catch {
            guard !Task.isCancelled else { return }
            nextUp.isLoaded = true
        }
        nextUp.isLoading = false

        do {
            try await Task.sleep(for: .seconds(1.2))
        } catch {
            return
        }
        await TVDetailPlaybackRules.warmNeighbours(of: episodeId, in: viewModel.episodes)
    }

    // MARK: Navigation

    private func navigateToPlayer(
        contentId: String,
        fileId: Int?,
        audio: Int?,
        subtitle: Int?,
        fromBeginning: Bool,
        resume: Double?,
        edition: String? = nil,
        pressedAt: ViewerStartStamp? = nil
    ) {
        // The viewer's press: this call, unless the caller took the stamp
        // earlier because it had to wait.
        let viewerStart = pressedAt ?? VividPlaybackHold.shared.viewerStamp()
        // What plays is read again once its last position is saved. A read
        // before that could bring the old one back.
        needsReturnRefresh = false
        router.navigate(
            to: TVDetailPlaybackRules.playerRoute(
                contentId: contentId, fileId: fileId, audio: audio, subtitle: subtitle,
                fromBeginning: fromBeginning, resume: resume, edition: edition
            ),
            viewerStart: viewerStart)
    }
}

// MARK: - Page inputs

/// The next-up episode's playback detail on the season and series pages.
struct TVDetailNextUp {
    var detail: ItemDetail?
    var isLoading = false
    var isLoaded = false
}

/// The next-up picks and how to change them.
struct TVDetailNextUpPicks {
    var fileId: Int?
    var audio: Int?
    var subtitle: Int?
    var pickVersion: (Int?) -> Void
    /// Takes the ID of the edition chosen and the episode it was listed for.
    var pickEdition: (String, ItemDetail?) -> Void
    var pickAudio: (Int?) -> Void
    var pickSubtitle: (Int?) -> Void
}

/// What every page can ask the entry page to do.
struct TVDetailPageActions {
    var selectPerson: (String) -> Void
    var selectItem: (String) -> Void
    var toggleFavorite: () -> Void
    var toggleWatchlist: () -> Void
    var toggleWatched: () -> Void
    var setEpisodeWatched: (String, Bool) async -> Bool
    var setEpisodeFavorite: (String, Bool) async -> Bool
    var selectTrailer: (TrailerRailEntry) -> Void
}
#endif
