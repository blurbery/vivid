import SwiftUI

#if !os(tvOS)
/// A request to play one title, before choosing between the downloaded copy
/// and the server.
struct MobilePlayRequest: Equatable {
    let contentId: String
    let fileId: Int?
    let audioTrackIndex: Int?
    let startFromBeginning: Bool
    let resumePosition: Double?
    /// The cut the page shows, for a title with more than one.
    var edition: String? = nil
}

/// A downloaded copy the viewer can play instead of streaming.
struct MobileOfflineChoice: Equatable {
    let downloadId: String
    let leafContentId: String
    let label: String
    let request: MobilePlayRequest
    /// Where the copy starts, which can be past the request's position.
    let resumePosition: Double?
    /// The cut that position is known to be of.
    var resumeEdition: String? = nil
}

/// What a detail page remembers while it's open: the viewer's version and
/// audio choices, the next episode's playback options on series and season
/// pages, and the play request waiting on an alert.
@MainActor @Observable
final class MobileDetailSession {
    let model: ItemDetailViewModel
    /// The downloaded copies Play can use. Tests replace them.
    @ObservationIgnored var copies = DownloadedCopies.live
    /// The cuts picked before. Tests replace it.
    @ObservationIgnored var editionMemory = EditionMemory.shared
    /// The cut the viewer picked on this page. It's kept in `editionMemory`
    /// too, which every other page reads. This one is for what that can't
    /// say: that it was picked here, so the page doesn't move off it for a
    /// download, and the pick itself when there's no saved profile to keep it.
    private var pickedEdition: String?
    // A series may still be fetching its seasons before episode loading begins.
    private var pageLoad: UUID?
    /// The title changed while the page was still loading.
    var refreshesOnceLoaded = false
    var waitingForEpisodes: Bool { pageLoad != nil || model.isLoadingEpisodes || waitsForDates }
    /// The dates could still name another episode, so Play has none yet. One
    /// the viewer chose, or a season, doesn't wait.
    var waitsForDates: Bool { selectedEpisodeId == nil && chosenSeasonNumber == nil && model.isChoosingEpisode }

    /// The movie or episode page's choices. Nil follows the defaults.
    var movieVersionId: Int?
    var movieAudioIndex: Int?
    private(set) var movieAudioFileID: Int?

    /// The series and season pages' choices for the next episode.
    var nextUpVersionId: Int?
    var nextUpAudioIndex: Int?
    private(set) var nextUpAudioFileID: Int?
    var nextUpDetail: WatchDetail?
    var isLoadingNextUp = false

    /// The episode the series page remembers for Play: the one Continue
    /// Watching opened, the viewer's own choice, or the one after the last
    /// episode finished. Nil follows the season's default.
    private(set) var selectedEpisodeId: String?
    var refreshesWhenPlayerCloses = false
    var pendingOffline: MobileOfflineChoice?
    var pendingUnreachable: MobilePlayRequest?

    /// What Play offered when a series' player opened.
    struct SeriesStart {
        let offeredEpisodeId: String?
        let choiceCount: Int
        let isShuffle: Bool
    }

    @ObservationIgnored private var loadedContentId: String?
    /// The season Continue Watching opened, of the viewer's last choice, or
    /// of the episode Play moved on to. Reloads stay on it.
    @ObservationIgnored private var chosenSeasonNumber: Int?
    @ObservationIgnored private var seriesStart: SeriesStart?
    /// Counts the viewer's own episode and season choices. One made after
    /// Play was pressed is kept when playback ends.
    @ObservationIgnored private var episodeChoiceCount = 0

    /// Counts the viewer's next-episode choices, so a refresh never replaces
    /// one made while it ran.
    @ObservationIgnored private var nextUpChoiceCount = 0
    /// Only the latest next-episode refresh may change the page.
    @ObservationIgnored private var nextUpGeneration = 0

    /// The app makes its own model; tests give it one with a stand-in server.
    init(model: ItemDetailViewModel? = nil) {
        self.model = model ?? ItemDetailViewModel()
    }

    // MARK: Loading

    /// Loads the page. It runs again when the viewer comes back from a person
    /// or another title, and then keeps the season, episode, version and
    /// audio they left it with.
    func load(
        contentId: String,
        resumeContext: AppRouter.ItemDetailResumeContext?,
        scrollState: PhoneDetailScrollState
    ) async {
        let load = UUID()
        pageLoad = load
        defer { if pageLoad == load { pageLoad = nil } }
        refreshesOnceLoaded = false
        let isReturning = loadedContentId == contentId
        if !isReturning {
            loadedContentId = contentId
            movieVersionId = nil
            movieAudioIndex = nil
            nextUpVersionId = nil
            nextUpAudioIndex = nil
            nextUpDetail = nil
            isLoadingNextUp = false
            pickedEdition = nil
            seriesStart = nil
            selectedEpisodeId = resumeContext?.episodeContentId
            chosenSeasonNumber = resumeContext?.seasonNumber
            model.initialResumeSeasonNumber = chosenSeasonNumber
        }
        if let selectedEpisodeId, MediaServerProvider.active == .jellyfin {
            model.jellyfinResumeEpisode = (selectedEpisodeId, chosenSeasonNumber)
        } else {
            model.jellyfinResumeEpisode = nil
        }
        refreshesWhenPlayerCloses = false
        scrollState.prepare(for: contentId)
        if isReturning {
            await readAgain(contentId: contentId)
        } else {
            await model.loadDetail(contentId: contentId)
        }
        await refreshAfterReturn(contentId: contentId, evenIfUnchanged: false)
    }

    /// Vivid is back from the background with this page on screen. One that
    /// is still loading or couldn't load is left to its own request or retry.
    func refreshAfterReturn(contentId: String, evenIfUnchanged: Bool = true) async {
        guard evenIfUnchanged || refreshesOnceLoaded, loadedContentId == contentId, model.detail != nil else { return }
        refreshesOnceLoaded = false
        await readAgain(contentId: contentId)
    }

    /// Reads the page again in place. When the episode Play was left on has
    /// been finished elsewhere since, Play moves on as if it finished here.
    private func readAgain(contentId: String) async {
        let kept = model.episodesBySeason.values.joined()
        let unwatched = Set(kept.filter { $0.userData?.played != true }.map(\.contentId))
        let (offered, choices, writeTurn) = (selectedEpisodeId, episodeChoiceCount, model.watchedWriteTurn)
        await reload(contentId: contentId, coalescesMetadataRequests: false)
        guard let offered, offered == selectedEpisodeId, choices == episodeChoiceCount,
              model.watchedWriteTurn == writeTurn, !Task.isCancelled else { return }
        let finished = Set(model.episodesBySeason.values.joined()
            .filter { $0.userData?.played == true && unwatched.contains($0.contentId) }.map(\.contentId))
        guard finished.contains(offered) else { return }
        // The viewer has chosen another episode since that start.
        if seriesStart?.choiceCount != episodeChoiceCount { seriesStart = nil }
        await moveOn(afterFinishing: finished, played: [])
    }

    /// Playback on this page saved its progress. Finished episodes are marked
    /// and Play moves on, except from one the viewer has changed since it
    /// finished, which can be well before this arrives.
    func playbackDidCommit(_ event: PlaybackProgressCommittedEvent, contentId: String) async {
        let completed = model.completionsStillStanding(event.completions)
        model.applyCompletedPlayback(contentIds: completed)
        await moveOn(afterFinishing: completed, played: event.contentIds)
        await reload(contentId: contentId, coalescesMetadataRequests: false)
        // Some servers briefly return the old episode list.
        model.applyCompletedPlayback(contentIds: model.completionsStillStanding(event.completions))
        movieAudioIndex = nil
    }

    /// Reloads the open page. It stays on the season Continue Watching
    /// opened or the viewer chose, even while it reloads, or that Play moved
    /// on to.
    func reload(contentId: String, coalescesMetadataRequests: Bool = true) async {
        if chosenSeasonNumber != nil {
            await showChosenSeason()
            await model.reloadKeepingSeason(contentId: contentId)
        } else {
            await model.loadDetail(contentId: contentId, coalescesMetadataRequests: coalescesMetadataRequests)
            await showChosenSeason()
        }
    }

    private func showChosenSeason() async {
        guard let number = chosenSeasonNumber, model.selectedSeason?.seasonNumber != number,
              let season = model.seasons.first(where: { $0.seasonNumber == number }) else { return }
        await model.selectSeason(season)
    }

    // MARK: The series page's episode

    /// The viewer chose an episode, or with nil its whole season.
    func chooseEpisode(_ episodeId: String?, seasonNumber: Int) {
        model.stopSettlingPlay()
        selectedEpisodeId = episodeId
        chosenSeasonNumber = seasonNumber
        episodeChoiceCount += 1
    }

    /// Moves Play on once the episode it offered has finished: to the one
    /// after the last episode that finished, or after a shuffle to the one
    /// after its own. An earlier unwatched episode is never next. A choice
    /// made since Play was pressed stays, and so does everything when a
    /// season it depends on can't be read.
    func moveOn(afterFinishing completed: Set<String>, played: Set<String>) async {
        guard model.detail?.type == "series", let seriesId = model.seriesIdInUse else { return }
        let start = seriesStart
        // Another playback's late report leaves this start for its own.
        guard let offered = start?.offeredEpisodeId ?? selectedEpisodeId, completed.contains(offered) else { return }
        seriesStart = nil
        guard start == nil || start?.choiceCount == episodeChoiceCount else { return }
        let (page, choices) = (loadedContentId, episodeChoiceCount)
        let isShuffle = start?.isShuffle == true
        let seasons = isShuffle ? [] : ItemDetailViewModel.playedSeasons(of: seriesId, in: played)
        let following = await model.episode(
            afterLastOf: isShuffle ? [offered] : completed,
            playedSeasons: seasons
        )
        guard choices == episodeChoiceCount, page == loadedContentId, !Task.isCancelled else { return }
        switch following {
        case .unknown:
            return
        case .end:
            selectedEpisodeId = nil
            // Stays on the season that ended: the reload would otherwise
            // open an earlier one with something left to watch.
            chosenSeasonNumber = seasons.max() ?? model.selectedSeason?.seasonNumber
        case .episode(let next):
            selectedEpisodeId = next.contentId
            chosenSeasonNumber = next.seasonNumber
            // Its page is kept already, so both change together.
            if let season = model.seasons.first(where: { $0.seasonNumber == next.seasonNumber }) {
                await model.selectSeason(season)
            }
        }
    }

    /// Whether the episode that has just loaded is the one a waiting Play
    /// press was for. A press never starts another episode in its place.
    nonisolated static func answersPress(chosenAtPress: String?, chosenNow: String?, arrived: String) -> Bool {
        chosenAtPress == chosenNow && (chosenAtPress == nil || chosenAtPress == arrived)
    }

    // MARK: Versions and audio

    func effectiveMovieVersion(_ detail: ItemDetail) -> FileVersion? {
        editions(of: detail)
            .version(picked: movieVersionId, preferredQualityId: PlayerSettings.shared.preferredQuality)
    }

    var effectiveNextUpVersion: FileVersion? {
        guard let nextUpDetail else { return nil }
        return nextUpEditions(of: nextUpDetail)
            .version(picked: nextUpVersionId, preferredQualityId: PlayerSettings.shared.preferredQuality)
    }

    /// The title's cuts, opening on the one to show.
    private func editions(of detail: ItemDetail) -> EditionState {
        opening(editionMemory.state(of: detail), contentId: detail.contentId)
    }

    /// The same for the next episode, whose progress in the list is the newer.
    private func nextUpEditions(of detail: WatchDetail) -> EditionState {
        let listed = model.listedEpisode(detail.contentId)?.userData
        let state = editionMemory.state(
            contentId: detail.contentId, seriesId: detail.type == "episode" ? detail.seriesId : nil,
            versions: detail.versions, userData: detail.userData, listed: listed
        )
        return opening(state, contentId: detail.contentId)
    }

    /// With the server away the page opens on a cut that has a copy on the
    /// device, keeping the usual one if that does. One picked here stays.
    private func opening(_ state: EditionState, contentId: String) -> EditionState {
        var state = state
        if let pickedEdition, !editionMemory.keepsPicks, state.editions.contains(where: { $0.id == pickedEdition }) {
            state.opening = pickedEdition
        }
        let isPickedHere = pickedEdition != nil && state.opening == pickedEdition
        guard !state.editions.isEmpty, !isPickedHere, !copies.isServerReachable() else { return state }
        let order = state.editions.filter { $0.id == state.opening } + state.editions
        let held = order.first { edition in
            edition.versions.first.map {
                copies.copy(of: contentId, wanted: WantedVersion(fileId: $0.fileId, versions: state.versions)) != nil
            } == true
        }
        if let held { state.opening = held.id }
        return state
    }

    /// Where the shown cut resumes. The server's position counts unless it's
    /// known to be another cut's. A download of this cut watched since, which
    /// the server hasn't heard of, has its own place: that counts on its own
    /// unless the server's is known to be this cut's too, and then the
    /// further one does.
    private func resumePosition(in state: EditionState, contentId: String, fileId: Int?,
                                userData: LeafItemUserData?) -> Double? {
        let server = state.holdsPosition(fileId) ? Self.displayResumePosition(userData) : nil
        guard let shown = state.edition(of: fileId), copies.hasUnsentPosition(contentId),
              let saved = copies.savedProgress(contentId),
              editionMemory.edition(at: saved.position, contentId: contentId) == shown,
              let unsent = LeafItemUserData.resumePosition(saved.position, duration: saved.duration) else { return server }
        return state.positionEdition == shown ? max(unsent, server ?? 0) : unsent
    }

    /// The page's position for a downloaded copy, which `titlePageResumePosition`
    /// weighs against the viewing the server hasn't heard of. `resume` can be
    /// that viewing already, before it's known to be of this copy.
    private func copyPosition(resume: Double?, in state: EditionState, fileId: Int?,
                              userData: LeafItemUserData?) -> Double? {
        guard let resume, state.holdsPosition(fileId),
              let server = Self.displayResumePosition(userData) else { return resume }
        return min(server, resume)
    }

    /// Where Play on a movie or episode page resumes, for the cut shown.
    func resumePosition(_ detail: ItemDetail) -> Double? {
        resumePosition(in: editions(of: detail), contentId: detail.contentId,
                       fileId: effectiveMovieVersion(detail)?.fileId, userData: detail.userData)
    }

    /// The same for the episode on a series or season page's Play. The
    /// episode list's progress is newer than the episode's own details.
    func resumePosition(_ episode: EpisodeListItem?) -> Double? {
        guard let episode else { return nil }
        guard let nextUpDetail, nextUpDetail.contentId == episode.contentId else {
            return Self.displayResumePosition(episode.userData)
        }
        let state = editionMemory.state(contentId: episode.contentId, seriesId: nextUpDetail.seriesId,
                                        versions: nextUpDetail.versions,
                                        userData: episode.userData ?? nextUpDetail.userData)
        return resumePosition(in: state, contentId: episode.contentId, fileId: effectiveNextUpVersion?.fileId,
                              userData: episode.userData)
    }

    /// The version Download Options starts on: the one picked, else, for a
    /// title with more than one cut, the one the page shows, so the copy is
    /// of the cut Play offers.
    func downloadVersionId(_ detail: ItemDetail) -> Int? {
        if let movieVersionId { return movieVersionId }
        return editionMemory.state(of: detail).editions.isEmpty ? nil : effectiveMovieVersion(detail)?.fileId
    }

    private func pick(_ fileId: Int?, contentId: String, seriesId: String?, in state: EditionState) {
        if let edition = state.edition(of: fileId) { pickedEdition = edition }
        editionMemory.pick(fileId, contentId: contentId, seriesId: seriesId, in: state)
    }

    private func pickMovieFile(_ fileId: Int?, detail: ItemDetail) {
        pick(fileId, contentId: detail.contentId, seriesId: detail.type == "episode" ? detail.seriesId : nil,
             in: editionMemory.state(of: detail))
    }

    /// Picks a cut, and leaves the file in it to Auto. A file of that cut
    /// only says which one it is.
    func chooseMovieEdition(_ edition: String, detail: ItemDetail) {
        guard let file = editionMemory.state(of: detail).file(of: edition) else { return }
        pickMovieFile(file, detail: detail)
        chooseMovieVersion(nil, detail: detail)
    }

    func chooseMovieVersion(_ fileId: Int?, detail: ItemDetail) {
        movieVersionId = fileId
        pickMovieFile(fileId, detail: detail)
        let version = effectiveMovieVersion(detail)
        movieAudioIndex = DetailVersionSelection.audioIndex(
            movieAudioIndex, fileID: movieAudioFileID, versions: detail.versions, switchingTo: version
        )
        movieAudioFileID = movieAudioIndex == nil ? nil : version?.fileId
    }

    func chooseMovieAudio(_ index: Int?, detail: ItemDetail) {
        movieAudioFileID = effectiveMovieVersion(detail)?.fileId
        movieAudioIndex = Self.checkedAudioIndex(index, in: effectiveMovieVersion(detail))
    }

    private func pickNextUpFile(_ fileId: Int?) {
        guard let nextUpDetail else { return }
        pick(fileId, contentId: nextUpDetail.contentId, seriesId: nextUpDetail.seriesId,
             in: editionMemory.state(of: nextUpDetail))
    }

    /// The same as `chooseMovieEdition`, for the whole series.
    func chooseNextUpEdition(_ edition: String) {
        guard let nextUpDetail, let file = editionMemory.state(of: nextUpDetail).file(of: edition) else { return }
        pickNextUpFile(file)
        chooseNextUpVersion(nil)
    }

    func chooseNextUpVersion(_ fileId: Int?) {
        nextUpVersionId = fileId
        pickNextUpFile(fileId)
        let version = effectiveNextUpVersion
        nextUpAudioIndex = DetailVersionSelection.audioIndex(
            nextUpAudioIndex, fileID: nextUpAudioFileID, versions: nextUpDetail?.versions, switchingTo: version
        )
        nextUpAudioFileID = nextUpAudioIndex == nil ? nil : version?.fileId
        nextUpChoiceCount += 1
    }

    func chooseNextUpAudio(_ index: Int?) {
        nextUpAudioFileID = effectiveNextUpVersion?.fileId
        nextUpAudioIndex = Self.checkedAudioIndex(index, in: effectiveNextUpVersion)
        nextUpChoiceCount += 1
    }

    /// An audio track index the version actually has, or nil.
    nonisolated static func checkedAudioIndex(_ index: Int?, in version: FileVersion?) -> Int? {
        guard let index, let version else { return nil }
        return (version.audioTracks ?? []).indices.contains(index) ? index : nil
    }

    // MARK: Resume positions

    /// The position pages show and offer to resume from: past the first 30
    /// seconds and not in the last 5.
    nonisolated static func displayResumePosition(_ userData: LeafItemUserData?) -> Double? {
        LeafItemUserData.resumePosition(userData?.positionSeconds, duration: userData?.durationSeconds)
    }

    nonisolated static func playerResumePosition(_ userData: LeafItemUserData?) -> Double? {
        displayResumePosition(userData)
    }

    // MARK: The next episode

    /// The first episode in progress, else the first unwatched one, else
    /// the first.
    nonisolated static func defaultEpisode(_ episodes: [EpisodeListItem]) -> EpisodeListItem? {
        EpisodeShuffleQueue.defaultEpisode(episodes)
    }

    /// A press while loading is remembered until the episode arrives.
    func canPlayEpisode(_ episode: EpisodeListItem?) -> Bool {
        episode != nil || waitingForEpisodes
    }

    /// The episode whose playback options the page loads. The series page
    /// follows the episode the viewer chose. Jellyfin waits for it to load,
    /// and falls back to the season's default only once the server has
    /// answered without it: after a failed read it may still be there. With
    /// none chosen it's the one the series carries on with, which can be in
    /// another season than the page shows until the viewer picks a season.
    func playbackEpisode(isSeries: Bool, provider: MediaServerProvider = .active) -> EpisodeListItem? {
        let episodes = model.episodes
        guard isSeries else { return Self.defaultEpisode(episodes) }
        guard let selectedEpisodeId else {
            if waitsForDates { return nil }
            if chosenSeasonNumber == nil, let carried = model.carriedEpisode { return carried }
            return model.playEpisode(in: episodes)
        }
        if let chosen = episodes.first(where: { $0.contentId == selectedEpisodeId }) {
            return EpisodeShuffleQueue.canPlay(chosen) ? chosen : model.playEpisode(in: episodes)
        }
        if provider == .jellyfin, waitingForEpisodes || !model.isEpisodePageConfirmed { return nil }
        return model.playEpisode(in: episodes)
    }

    /// The episode the series page's list is at: the one on Play, or its
    /// season's usual one while Play has none yet or is in another season.
    var listEpisode: EpisodeListItem? {
        guard let next = playbackEpisode(isSeries: true) else {
            return waitsForDates ? Self.defaultEpisode(model.episodes) : nil
        }
        return model.episodes.contains { $0.contentId == next.contentId } ? next : Self.defaultEpisode(model.episodes)
    }

    private enum NextUpResult {
        case playback(WatchDetail?)
        case catalogue(ItemDetail?)
    }

    /// Loads the next episode's playback options: from the cache at once,
    /// then from the server, then warms its neighbours. The version and audio
    /// picked for an episode go once Play is on another.
    func refreshNextUp(isSeries: Bool) async {
        nextUpGeneration += 1
        let generation = nextUpGeneration
        defer {
            if generation == nextUpGeneration { isLoadingNextUp = false }
        }

        model.stopEpisodePagePrefetch()
        let next = playbackEpisode(isSeries: isSeries)
        if next == nil || nextUpDetail?.contentId != next?.contentId {
            nextUpVersionId = nil
            nextUpAudioIndex = nil
        }
        guard let episode = next else {
            nextUpDetail = nil
            return
        }

        let episodeId = episode.contentId
        let choicesAtStart = nextUpChoiceCount
        let cache = ResponseCache.shared
        let watchKey = CacheKey.itemWatchDetail(episodeId)
        let catalogueKey = CacheKey.itemDetail(episodeId)

        var isShowing = false
        if let cached = cache.get(watchKey, as: WatchDetail.self), cached.contentId == episodeId {
            nextUpDetail = cached
            isShowing = true
        } else if let item = cache.get(catalogueKey, as: ItemDetail.self), item.contentId == episodeId,
                  let preview = WatchDetail(catalogItem: item) {
            nextUpDetail = preview
            isShowing = true
        } else {
            nextUpDetail = nil
        }
        isLoadingNextUp = !isShowing
        let needsCatalogue = !isShowing

        guard let identity = await TokenStore.shared.captureOrdinaryRequestAuth() else { return }
        // A newer refresh or leaving the page while the sign-in was read
        // sends nothing.
        guard !Task.isCancelled, generation == nextUpGeneration else { return }

        var hasPlaybackDetail = false
        var abandoned = false
        await withTaskGroup(of: NextUpResult.self) { group in
            group.addTask {
                .playback(try? await MetadataRequestPool.shared.watchDetail(contentId: episodeId))
            }
            if needsCatalogue {
                group.addTask {
                    .catalogue(try? await MetadataRequestPool.shared.itemDetail(contentId: episodeId))
                }
            }
            for await result in group {
                guard await isCurrent(generation, identity: identity),
                      playbackEpisode(isSeries: isSeries)?.contentId == episodeId else {
                    abandoned = true
                    group.cancelAll()
                    return
                }
                switch result {
                case .playback(let detail):
                    guard let detail, detail.contentId == episodeId else { continue }
                    cache.set(detail, for: watchKey)
                    hasPlaybackDetail = true
                    if nextUpChoiceCount == choicesAtStart {
                        nextUpDetail = detail
                        isShowing = true
                    }
                    isLoadingNextUp = false
                    group.cancelAll()
                case .catalogue(let item):
                    guard let item, item.contentId == episodeId,
                          let preview = WatchDetail(catalogItem: item) else { continue }
                    cache.set(item, for: catalogueKey)
                    if !hasPlaybackDetail, !isShowing, nextUpChoiceCount == choicesAtStart {
                        nextUpDetail = preview
                        isShowing = true
                        isLoadingNextUp = false
                    }
                }
            }
        }

        guard !abandoned, hasPlaybackDetail else { return }
        let shown = model.episodes
        let episodes = shown.contains { $0.contentId == episodeId } ? shown : model.episodesBySeason[episode.seasonNumber] ?? []
        guard let index = episodes.firstIndex(where: { $0.contentId == episodeId }) else { return }
        let neighbours = [index + 1, index - 1]
            .filter { episodes.indices.contains($0) }
            .map { episodes[$0].contentId }
        for neighbourId in neighbours {
            guard await isCurrent(generation, identity: identity) else { return }
            let key = CacheKey.itemWatchDetail(neighbourId)
            if cache.get(key, as: WatchDetail.self) != nil { continue }
            let fetched = try? await MetadataRequestPool.shared.watchDetail(contentId: neighbourId)
            // A failed fetch is skipped before the sign-in is checked again.
            guard let fetched else { continue }
            guard await isCurrent(generation, identity: identity) else { return }
            guard fetched.contentId == neighbourId else { return }
            cache.set(fetched, for: key)
        }
        guard generation == nextUpGeneration, !Task.isCancelled else { return }
        model.prefetchSeasonsAfterPlaybackSelectors()
    }

    /// Still the latest refresh, not cancelled, and the same sign-in.
    private func isCurrent(_ generation: Int, identity: CapturedOrdinaryRequestAuth) async -> Bool {
        guard !Task.isCancelled, generation == nextUpGeneration else { return false }
        guard await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: identity) != nil else { return false }
        return !Task.isCancelled && generation == nextUpGeneration
    }

    func movieSelection(_ detail: ItemDetail) -> QueueEditionSelection {
        QueueEditionSelection(selected: movieVersionId, version: effectiveMovieVersion(detail),
                              audio: movieAudioIndex, audioFileID: movieAudioFileID)
    }

    /// The same file and audio choice for the selectors, Play and Queue.
    func episodeSelection(_ episode: EpisodeListItem?, isSeries: Bool) -> QueueEditionSelection? {
        guard let episode, episode.contentId == playbackEpisode(isSeries: isSeries)?.contentId,
              nextUpDetail?.contentId == episode.contentId else { return nil }
        let version = effectiveNextUpVersion
        if version == nil, let chosen = nextUpVersionId, episode.files?.contains(where: { $0.fileId == chosen }) == true {
            return QueueEditionSelection(selected: chosen, displayed: chosen, audio: nil)
        }
        return QueueEditionSelection(selected: nextUpVersionId, version: version,
                                     audio: nextUpAudioIndex, audioFileID: nextUpAudioFileID)
    }

    /// The More and Play menus queue exactly the episode named by Play.
    /// `covered` hides its title there as its card does.
    func queueAction(for episode: EpisodeListItem?, in detail: ItemDetail,
                     covered: @escaping @MainActor (EpisodeListItem) -> EpisodeListItem) -> (() -> PlaybackQueueEntry)? {
        guard let episode, EpisodeShuffleQueue.canQueue(episode) else { return nil }
        return { self.queueEntry(for: covered(episode), in: detail) }
    }

    /// A card inherits selectors only if they belong to this exact episode.
    func queueEntry(for episode: EpisodeListItem, in detail: ItemDetail) -> PlaybackQueueEntry {
        let isSeries = detail.type == "series"
        let pick: QueueEditionSelection?
        let version: FileVersion?
        var versions = nextUpDetail?.versions ?? []
        if detail.type == "episode", episode.contentId == detail.contentId {
            versions = detail.versions ?? []
            version = effectiveMovieVersion(detail)
            pick = movieSelection(detail)
        } else if isSeries || detail.type == "season" {
            pick = episodeSelection(episode, isSeries: isSeries)
            version = pick == nil ? nil : effectiveNextUpVersion
        } else {
            pick = nil
            version = nil
        }
        var fileId = pick?.fileID
        let choice = LucidSubtitleInventory.shared.queueChoice(
            contentID: episode.contentId, fileID: fileId ?? version?.fileId
        )
        let download = choice == nil ? OpenSubtitlesStore.shared.queueSelection(
            contentID: episode.contentId, fileID: fileId ?? version?.fileId
        ) : nil
        if choice != nil || download != nil, fileId == nil { fileId = version?.fileId }
        return PlaybackQueueEntry(
            contentId: episode.contentId, title: MobileEpisodeText.title(episode),
            seriesId: isSeries ? detail.contentId : detail.seriesId,
            seriesTitle: isSeries ? detail.title : detail.seriesTitle,
            seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber,
            preferredFileId: fileId, audioTrackIndex: pick?.audio,
            subtitleChoice: choice, downloadedSubtitle: download,
            editionName: fileId == nil ? PlaybackEditions.name(ofFile: version?.fileId, in: versions)
                : version.map { PlaybackEditions.displayLabel(for: $0) },
            edition: PlaybackEditions.editionId(of: version, in: versions),
            hidesTitle: episode.hidesTitle
        )
    }

    // MARK: Playing

    func playMovie(contentId: String, detail: ItemDetail, fromBeginning: Bool, router: AppRouter) {
        let pick = movieSelection(detail)
        let shown = effectiveMovieVersion(detail)
        let resume = resumePosition(detail)
        let startsOver = keepPlaceOfAnotherCut(detail.userData, shownResume: resume, contentId: contentId,
                                               in: editionMemory.state(of: detail))
        play(
            MobilePlayRequest(
                contentId: contentId,
                fileId: pick.fileID,
                audioTrackIndex: pick.audio,
                startFromBeginning: fromBeginning || startsOver,
                resumePosition: fromBeginning ? nil : resume,
                edition: PlaybackEditions.editionId(of: shown, in: detail.versions ?? [])
            ),
            copyPosition: fromBeginning ? nil : copyPosition(
                resume: resume, in: editionMemory.state(of: detail), fileId: shown?.fileId, userData: detail.userData
            ),
            serverPlace: serverPlace(in: editionMemory.state(of: detail), userData: detail.userData),
            wanted: shown.map { WantedVersion(fileId: $0.fileId, versions: detail.versions ?? []) },
            router: router
        )
    }

    /// The server's position, with the cut it's known to be of.
    private func serverPlace(in state: EditionState, userData: LeafItemUserData?) -> EditionState.Place? {
        guard let holder = state.positionEdition, let position = Self.displayResumePosition(userData) else { return nil }
        return .init(edition: holder, position: position)
    }

    /// Whether Play starts the shown cut at its beginning because the saved
    /// position is another's. That cut is noted first, so it still has its
    /// place if this one is only looked at, from a download too.
    private func keepPlaceOfAnotherCut(_ userData: LeafItemUserData?, shownResume: Double?, contentId: String,
                                       in state: EditionState) -> Bool {
        guard shownResume == nil, let holder = state.positionEdition,
              let position = Self.playerResumePosition(userData) else { return false }
        editionMemory.keep(.init(edition: holder, position: position), contentId: contentId)
        return true
    }

    /// Plays an episode from a series or season page. Only the episode whose
    /// options are showing takes the chosen version and audio track.
    /// `viewerStart` is when the viewer pressed Play, for a press that had
    /// to wait for the episode to load; nil is a press happening now.
    func playEpisode(
        _ episodeId: String, fromBeginning: Bool, isSeries: Bool, router: AppRouter,
        viewerStart: ViewerStartStamp? = nil
    ) {
        let live = model.listedEpisode(episodeId)
        let pick = episodeSelection(live, isSeries: isSeries)
        let detail = pick == nil ? nil : nextUpDetail
        let shown = detail == nil ? nil : effectiveNextUpVersion
        let resume = resumePosition(live)
        let state = detail.map {
            editionMemory.state(contentId: episodeId, seriesId: $0.seriesId, versions: $0.versions, userData: live?.userData)
        }
        let startsOver = state.map {
            keepPlaceOfAnotherCut(live?.userData, shownResume: resume, contentId: episodeId, in: $0)
        } == true
        play(
            MobilePlayRequest(
                contentId: episodeId,
                fileId: pick?.fileID,
                audioTrackIndex: pick?.audio,
                startFromBeginning: fromBeginning || startsOver,
                resumePosition: fromBeginning ? nil : resume,
                edition: PlaybackEditions.editionId(of: shown, in: detail?.versions ?? [])
            ),
            copyPosition: fromBeginning ? nil : state.map {
                copyPosition(resume: resume, in: $0, fileId: shown?.fileId, userData: live?.userData)
            } ?? resume,
            serverPlace: state.flatMap { serverPlace(in: $0, userData: live?.userData) },
            wanted: shown.map { WantedVersion(fileId: $0.fileId, versions: detail?.versions ?? []) },
            router: router,
            viewerStart: viewerStart
        )
    }

    /// Whether this device has a copy of the cut that can play, for its mark
    /// in the Edition menu. One whose cut can't be told marks none.
    func hasCopy(of edition: PlaybackEditions.Edition, contentId: String?, versions: [FileVersion]?) -> Bool {
        guard let contentId, let file = edition.versions.first else { return false }
        return copies.copy(of: contentId, wanted: WantedVersion(fileId: file.fileId, versions: versions ?? [])) != nil
    }

    /// Plays a downloaded copy directly when the server can't be reached,
    /// asks when it can, and otherwise streams. A copy of another cut than
    /// `wanted` isn't used, and one that is starts from `copyPosition` or
    /// further. `serverPlace` tells the player whose position that is, unless
    /// a viewing the server hasn't heard of is waiting, which can be another
    /// cut's. `viewerStart` is as in `stream`. The answer to either question
    /// is a press of its own, and is stamped when it is given.
    private func play(_ request: MobilePlayRequest, copyPosition: Double?, serverPlace: EditionState.Place?,
                      wanted: WantedVersion?, router: AppRouter, viewerStart: ViewerStartStamp? = nil) {
        let isReachable = copies.isServerReachable()
        if let record = copies.titlePageCopy(of: request.contentId, wanted: wanted) {
            // The place saved with the title can be another cut's viewing.
            let savedElsewhere = request.edition.flatMap { shown in
                copies.savedProgress(record.leafMediaItemId)
                    .flatMap { editionMemory.edition(at: $0.position, contentId: record.leafMediaItemId) }
                    .map { $0 != shown }
            } == true
            let resumePosition = savedElsewhere && request.resumePosition != nil
                ? request.resumePosition
                : copies.titlePageResumePosition(of: record, page: copyPosition)
            let isServerPlace = serverPlace != nil && serverPlace?.edition == request.edition
                && serverPlace?.position == resumePosition && !copies.hasUnsentPosition(record.leafMediaItemId)
            let resumeEdition = isServerPlace ? request.edition : nil
            if !isReachable {
                refreshesWhenPlayerCloses = true
                seriesStart = nil
                router.presentOfflinePlayer(
                    downloadId: record.id,
                    contentId: record.leafMediaItemId,
                    audioTrackIndex: offlineAudioIndex(request, record: record),
                    startFromBeginning: request.startFromBeginning,
                    resumePosition: resumePosition,
                    edition: resumeEdition,
                    viewerStart: viewerStart ?? VividPlaybackHold.shared.viewerStamp()
                )
            } else {
                pendingOffline = MobileOfflineChoice(
                    downloadId: record.id,
                    leafContentId: record.leafMediaItemId,
                    label: Self.offlineLabel(record),
                    request: request,
                    resumePosition: resumePosition,
                    resumeEdition: resumeEdition
                )
            }
            return
        }
        guard isReachable else {
            pendingUnreachable = request
            return
        }
        stream(request, router: router, viewerStart: viewerStart)
    }

    /// The copy a page that couldn't load offers: this title's, or the
    /// episode's that Continue Watching opened the series at. Only a server
    /// that is away or failing (a 5xx) offers it, so a refusal, such as
    /// outside the account's allowed hours, stands. None while Who's watching
    /// is due.
    func copyForFailedPage(contentId: String, resumeContext: AppRouter.ItemDetailResumeContext?) -> DownloadRecord? {
        guard !copies.isLocked(), let error = model.error,
              error.gotNoReply ? !copies.isServerReachable() : (error.statusCode ?? 0) >= 500 else { return nil }
        return copies.copy(of: resumeContext?.episodeContentId ?? contentId)
    }

    /// Plays that copy from the position saved with it.
    func playCopy(_ copy: DownloadRecord, router: AppRouter) {
        // The time away can run out while the page still shows the button.
        guard !copies.isLocked() else { return }
        refreshesWhenPlayerCloses = true
        seriesStart = nil
        router.presentOfflinePlayer(
            downloadId: copy.id,
            contentId: copy.leafMediaItemId,
            viewerStart: VividPlaybackHold.shared.viewerStamp()
        )
    }

    /// Opens the player on the server's copy. `viewerStart` is when the
    /// viewer asked for it. Without one the request is stamped here, which
    /// suits a press that calls straight in; a caller that got here after
    /// waiting (Shuffle gathering its episodes, Play pressed before the next
    /// episode was known) passes the stamp it took at the press, so a
    /// playback hold that began in between keeps the title paused. Shuffle
    /// passes the offer it took at the press as well, so an episode chosen
    /// since stays chosen.
    func stream(_ request: MobilePlayRequest, router: AppRouter, viewerStart: ViewerStartStamp? = nil,
                offer: SeriesStart? = nil) {
        refreshesWhenPlayerCloses = true
        seriesStart = offer ?? currentOffer()
        model.keepsCarryOn = offer?.isShuffle == true
        let ownItem = model.detail?.contentId == request.contentId ? model.detail : nil
        router.presentPlayer(
            contentId: request.contentId,
            fileId: request.fileId,
            audioTrackIndex: request.audioTrackIndex,
            subtitleTrackIndex: nil,
            startFromBeginning: request.startFromBeginning,
            resumePosition: request.resumePosition,
            edition: request.edition,
            posterURL: ownItem?.posterUrl,
            backdropURL: ownItem?.backdropUrl,
            viewerStart: viewerStart ?? VividPlaybackHold.shared.viewerStamp()
        )
    }

    /// What Play on a series page offers now. Nil on any other page.
    func currentOffer(isShuffle: Bool = false) -> SeriesStart? {
        guard model.detail?.type == "series" else { return nil }
        return SeriesStart(offeredEpisodeId: playbackEpisode(isSeries: true)?.contentId,
                           choiceCount: episodeChoiceCount, isShuffle: isShuffle)
    }

    /// An ordinal belongs to the file the viewer picked it on. The offline
    /// builder checks it against the tracks the saved copy actually carries.
    func offlineAudioIndex(_ request: MobilePlayRequest, record: DownloadRecord?) -> Int? {
        guard let record, record.isOriginalQuality else { return nil }
        let pickedFileId = nextUpDetail?.contentId == request.contentId ? nextUpAudioFileID : movieAudioFileID
        guard let fileId = request.fileId, fileId == pickedFileId, fileId == record.mediaFileId else { return nil }
        return request.audioTrackIndex
    }

    func playOffline(_ choice: MobileOfflineChoice, router: AppRouter) {
        refreshesWhenPlayerCloses = true
        seriesStart = nil
        router.presentOfflinePlayer(
            downloadId: choice.downloadId,
            contentId: choice.leafContentId,
            audioTrackIndex: offlineAudioIndex(
                choice.request, record: DownloadManager.shared.record(withId: choice.downloadId)
            ),
            startFromBeginning: choice.request.startFromBeginning,
            resumePosition: choice.resumePosition,
            edition: choice.resumeEdition,
            viewerStart: VividPlaybackHold.shared.viewerStamp()
        )
    }

    /// "Play Downloaded (20 Mbps · 2.1 GB)".
    static func offlineLabel(_ record: DownloadRecord) -> String {
        var parts: [String] = []
        let quality = record.effectiveQuality ?? record.format
        if !quality.isEmpty {
            parts.append(DownloadFormat(rawValue: quality)?.displayName ?? quality.capitalized)
        }
        if record.fileSize > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: record.fileSize, countStyle: .file))
        }
        guard !parts.isEmpty else { return String(localized: "Play Downloaded") }
        let details = parts.joined(separator: " · ")
        return String(localized: "Play Downloaded (\(details))")
    }
}
#endif
