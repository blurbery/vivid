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
}

/// A downloaded copy the viewer can play instead of streaming.
struct MobileOfflineChoice: Equatable {
    let downloadId: String
    let leafContentId: String
    let label: String
    let request: MobilePlayRequest
}

/// What a detail page remembers while it's open: the viewer's version and
/// audio choices, the next episode's playback options on series and season
/// pages, and the play request waiting on an alert.
@MainActor @Observable
final class MobileDetailSession {
    let model = ItemDetailViewModel()
    // A series may still be fetching its seasons before episode loading begins.
    private var pageLoad: UUID?
    var waitingForEpisodes: Bool { pageLoad != nil || model.isLoadingEpisodes }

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

    /// The episode chosen on the series page.
    var selectedEpisodeId: String?
    var refreshesWhenPlayerCloses = false
    var pendingOffline: MobileOfflineChoice?
    var pendingUnreachable: MobilePlayRequest?

    /// Counts the viewer's next-episode choices, so a refresh never replaces
    /// one made while it ran.
    @ObservationIgnored private var nextUpChoiceCount = 0
    /// Only the latest next-episode refresh may change the page.
    @ObservationIgnored private var nextUpGeneration = 0

    // MARK: Loading

    func load(
        contentId: String,
        resumeContext: AppRouter.ItemDetailResumeContext?,
        scrollState: PhoneDetailScrollState
    ) async {
        let load = UUID()
        pageLoad = load
        defer { if pageLoad == load { pageLoad = nil } }
        movieVersionId = nil
        movieAudioIndex = nil
        nextUpVersionId = nil
        nextUpAudioIndex = nil
        nextUpDetail = nil
        isLoadingNextUp = false

        selectedEpisodeId = resumeContext?.episodeContentId
        model.initialResumeSeasonNumber = resumeContext?.seasonNumber
        if let resumeContext, MediaServerProvider.active == .jellyfin {
            model.jellyfinResumeEpisode = (resumeContext.episodeContentId, resumeContext.seasonNumber)
        } else {
            model.jellyfinResumeEpisode = nil
        }
        refreshesWhenPlayerCloses = false
        scrollState.prepare(for: contentId)
        await model.loadDetail(contentId: contentId)
    }

    // MARK: Versions and audio

    func effectiveMovieVersion(_ detail: ItemDetail) -> FileVersion? {
        DetailVersionSelection.displayVersion(
            versions: detail.versions ?? [],
            selectedFileId: movieVersionId,
            lastFileId: detail.userData?.resumeFileId,
            preferredQualityId: PlayerSettings.shared.preferredQuality
        )
    }

    var effectiveNextUpVersion: FileVersion? {
        guard let nextUpDetail else { return nil }
        return DetailVersionSelection.displayVersion(
            versions: nextUpDetail.versions,
            selectedFileId: nextUpVersionId,
            lastFileId: nextUpDetail.userData?.resumeFileId,
            preferredQualityId: PlayerSettings.shared.preferredQuality
        )
    }

    func chooseMovieVersion(_ fileId: Int?, detail: ItemDetail) {
        movieVersionId = fileId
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

    func chooseNextUpVersion(_ fileId: Int?) {
        nextUpVersionId = fileId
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
    /// follows the episode the viewer chose; Jellyfin waits for it to load.
    func playbackEpisode(isSeries: Bool) -> EpisodeListItem? {
        let episodes = model.episodes
        guard isSeries, let selectedEpisodeId else { return Self.defaultEpisode(episodes) }
        if let chosen = episodes.first(where: { $0.contentId == selectedEpisodeId }) {
            return EpisodeShuffleQueue.canPlay(chosen) ? chosen : Self.defaultEpisode(episodes)
        }
        return MediaServerProvider.active == .jellyfin ? nil : Self.defaultEpisode(episodes)
    }

    private enum NextUpResult {
        case playback(WatchDetail?)
        case catalogue(ItemDetail?)
    }

    /// Loads the next episode's playback options: from the cache at once,
    /// then from the server, then warms its neighbours.
    func refreshNextUp(isSeries: Bool) async {
        nextUpGeneration += 1
        let generation = nextUpGeneration
        defer {
            if generation == nextUpGeneration { isLoadingNextUp = false }
        }

        model.stopEpisodePagePrefetch()
        nextUpVersionId = nil
        nextUpAudioIndex = nil
        guard let episode = playbackEpisode(isSeries: isSeries) else {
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
        let episodes = model.episodes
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
    func queueAction(for episode: EpisodeListItem?, in detail: ItemDetail) -> (() -> PlaybackQueueEntry)? {
        guard let episode, EpisodeShuffleQueue.canQueue(episode) else { return nil }
        return { self.queueEntry(for: episode, in: detail) }
    }

    /// A card inherits selectors only if they belong to this exact episode.
    func queueEntry(for episode: EpisodeListItem, in detail: ItemDetail) -> PlaybackQueueEntry {
        let isSeries = detail.type == "series"
        let pick: QueueEditionSelection?
        let version: FileVersion?
        if detail.type == "episode", episode.contentId == detail.contentId {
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
            editionName: fileId == nil ? nil : version.map { PlaybackEditions.displayLabel(for: $0) }
        )
    }

    // MARK: Playing

    func playMovie(contentId: String, detail: ItemDetail, fromBeginning: Bool, router: AppRouter) {
        let pick = movieSelection(detail)
        play(
            MobilePlayRequest(
                contentId: contentId,
                fileId: pick.fileID,
                audioTrackIndex: pick.audio,
                startFromBeginning: fromBeginning,
                resumePosition: fromBeginning ? nil : Self.playerResumePosition(detail.userData)
            ),
            router: router
        )
    }

    /// Plays an episode from a series or season page. Only the episode whose
    /// options are showing takes the chosen version and audio track.
    /// `viewerStart` is when the viewer pressed Play, for a press that had
    /// to wait for the episode to load; nil is a press happening now.
    func playEpisode(
        _ episodeId: String, fromBeginning: Bool, isSeries: Bool, router: AppRouter,
        viewerStart: ViewerStartStamp? = nil
    ) {
        let live = model.episodes.first { $0.contentId == episodeId }
        let pick = episodeSelection(live, isSeries: isSeries)
        play(
            MobilePlayRequest(
                contentId: episodeId,
                fileId: pick?.fileID,
                audioTrackIndex: pick?.audio,
                startFromBeginning: fromBeginning,
                resumePosition: fromBeginning ? nil : Self.playerResumePosition(live?.userData)
            ),
            router: router,
            viewerStart: viewerStart
        )
    }

    /// Plays a downloaded copy directly when the server can't be reached,
    /// asks when it can, and otherwise streams. `viewerStart` is as in
    /// `stream`. The answer to either question is a press of its own, and
    /// is stamped when it is given.
    private func play(_ request: MobilePlayRequest, router: AppRouter, viewerStart: ViewerStartStamp? = nil) {
        if let record = DownloadManager.shared.record(forContentId: request.contentId), record.isPlayableOffline {
            if !ConnectionMonitor.shared.isServerReachable {
                refreshesWhenPlayerCloses = true
                router.presentOfflinePlayer(
                    downloadId: record.id,
                    contentId: record.leafMediaItemId,
                    audioTrackIndex: offlineAudioIndex(request, record: record),
                    startFromBeginning: request.startFromBeginning,
                    resumePosition: request.resumePosition,
                    viewerStart: viewerStart ?? VividPlaybackHold.shared.viewerStamp()
                )
            } else {
                pendingOffline = MobileOfflineChoice(
                    downloadId: record.id,
                    leafContentId: record.leafMediaItemId,
                    label: Self.offlineLabel(record),
                    request: request
                )
            }
            return
        }
        guard ConnectionMonitor.shared.isServerReachable else {
            pendingUnreachable = request
            return
        }
        stream(request, router: router, viewerStart: viewerStart)
    }

    /// Opens the player on the server's copy. `viewerStart` is when the
    /// viewer asked for it. Without one the request is stamped here, which
    /// suits a press that calls straight in; a caller that got here after
    /// waiting (Shuffle gathering its episodes, Play pressed before the next
    /// episode was known) passes the stamp it took at the press, so a
    /// playback hold that began in between keeps the title paused.
    func stream(_ request: MobilePlayRequest, router: AppRouter, viewerStart: ViewerStartStamp? = nil) {
        refreshesWhenPlayerCloses = true
        let ownItem = model.detail?.contentId == request.contentId ? model.detail : nil
        router.presentPlayer(
            contentId: request.contentId,
            fileId: request.fileId,
            audioTrackIndex: request.audioTrackIndex,
            subtitleTrackIndex: nil,
            startFromBeginning: request.startFromBeginning,
            resumePosition: request.resumePosition,
            posterURL: ownItem?.posterUrl,
            backdropURL: ownItem?.backdropUrl,
            viewerStart: viewerStart ?? VividPlaybackHold.shared.viewerStamp()
        )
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
        router.presentOfflinePlayer(
            downloadId: choice.downloadId,
            contentId: choice.leafContentId,
            audioTrackIndex: offlineAudioIndex(
                choice.request, record: DownloadManager.shared.record(withId: choice.downloadId)
            ),
            startFromBeginning: choice.request.startFromBeginning,
            resumePosition: choice.request.resumePosition,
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
