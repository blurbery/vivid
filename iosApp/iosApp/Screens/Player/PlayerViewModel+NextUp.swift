import Foundation

/// Next Up: the following episode and the On Deck items, the prompt before
/// the end, the postroll after it, and the countdown that plays on.
///
/// Both lookups start at the current item's first picture. The prompt shows
/// within the Next Up prompt window only while the item is genuinely
/// playing: loading, buffering, scrubbing, seeking, quality changes, replans
/// and errors all hold it back.
extension PlayerViewModel {
    // MARK: - Lookups

    func loadNextUpCandidate(for detail: WatchDetail, refreshingQueue: Bool = false) {
        nextUpLookupTask?.cancel()
        nextUpLookupTask = nil
        nextUpEpisode = nil
        nextUpLookupError = nil
        isLoadingNextUpEpisode = false
        queuedNextUpEntry = nil
        nextProgramme = nil
        if !refreshingQueue {
            nextUpAutoplayCancelled = false
            nextUpPromptDismissed = false
        }
        cancelNextUpCountdown()

        // A download plays on to the next downloaded episode, found on the
        // device with no request, so it needs no lookup task, no catalogue
        // artwork and no network.
        if offlinePlaybackContext != nil {
            nextUpArtworkTask?.cancel()
            nextUpArtworkTask = nil
            nextUpTitleArtwork = nil
            nextUpEpisode = offlineNextUpCandidate(for: detail)
            if showNextUpScreen {
                startNextUpCountdownIfNeeded()
            } else {
                updateNextUpPresentation(for: currentTime)
            }
            return
        }

        // A channel knows what follows, so there's nothing to look up.
        if let programme {
            nextUpArtworkTask?.cancel()
            nextUpArtworkTask = nil
            offerProgramme(programme.following)
            if showNextUpScreen {
                startNextUpCountdownIfNeeded()
            } else {
                updateNextUpPresentation(for: currentTime)
            }
            return
        }

        if let queued = queuedSuccessor {
            queuedNextUpEntry = queued
            nextUpEpisode = PlayerNextUpEpisode(queued: queued)
            loadNextUpTitleArtwork(for: detail, queued: queued)
            if showNextUpScreen {
                startNextUpCountdownIfNeeded()
            } else {
                updateNextUpPresentation(for: currentTime)
            }
            return
        }
        loadNextUpTitleArtwork(for: detail)

        // Shuffle already knows what plays next, so there's nothing to look
        // up, and it doesn't need the episode's own numbers.
        if shuffleQueue != nil {
            nextUpEpisode = shuffleSuccessor(of: detail.contentId) ?? shuffleSuccessor(of: lastLoadRequest?.contentId)
            if showNextUpScreen {
                startNextUpCountdownIfNeeded()
            } else {
                updateNextUpPresentation(for: currentTime)
            }
            return
        }

        guard detail.type == "episode",
              let seriesId = detail.seriesId,
              let seasonNumber = detail.seasonNumber,
              let episodeNumber = detail.episodeNumber else {
            return
        }

        isLoadingNextUpEpisode = true
        let requests = nextUpRequests
        nextUpLookupTask = Task { @MainActor [weak self] in
            guard let self, !self.isDisposed else { return }
            defer {
                if !Task.isCancelled { self.nextUpLookupTask = nil }
            }
            do {
                let episode = try await Self.resolveNextUpEpisode(
                    contentId: detail.contentId,
                    seriesId: seriesId,
                    seriesTitle: detail.seriesTitle,
                    seasonNumber: seasonNumber,
                    episodeNumber: episodeNumber,
                    fetchSeasons: requests.seasons,
                    fetchEpisodes: requests.episodes,
                    openMissingList: requests.missingList
                )
                guard !Task.isCancelled, !self.isDisposed else { return }
                self.nextUpEpisode = episode
                self.isLoadingNextUpEpisode = false
                self.nextUpLookupError = nil
                if self.showNextUpScreen {
                    self.startNextUpCountdownIfNeeded()
                } else {
                    self.updateNextUpPresentation(for: self.currentTime)
                }
            } catch {
                guard !Task.isCancelled, !self.isDisposed else { return }
                self.isLoadingNextUpEpisode = false
                self.nextUpLookupError = (error as? LocalizedError)?.errorDescription
                    ?? String(describing: error)
                if self.showNextUpScreen {
                    self.cancelNextUpCountdown()
                }
            }
        }
    }

    /// Fetches the logo and background of the episode's series, or of the
    /// movie. The next episode of the same series keeps what is already
    /// loaded. A failure (offline playback, for one) leaves the title as text
    /// over the fallback artwork.
    func loadNextUpTitleArtwork(for detail: WatchDetail, queued: PlaybackQueueEntry? = nil) {
        #if DEBUG
        if testRecorder != nil { return }
        #endif
        let currentId = detail.type == "episode" ? detail.seriesId : detail.contentId
        let titleId = Self.nonEmpty(queued?.seriesId ?? queued?.contentId ?? currentId)
        guard nextUpTitleArtwork == nil || nextUpTitleArtwork?.titleId != titleId else { return }
        nextUpArtworkTask?.cancel()
        nextUpArtworkTask = nil
        nextUpTitleArtwork = nil
        guard let titleId else { return }

        nextUpArtworkTask = Task { @MainActor [weak self] in
            // Through the pool, so a request already in flight for the same
            // title is shared.
            guard let item = try? await MetadataRequestPool.shared.itemDetail(contentId: titleId) else { return }
            guard let self, !Task.isCancelled, !self.isDisposed else { return }
            self.nextUpTitleArtwork = PlayerNextUpTitleArtwork(
                titleId: titleId,
                title: item.title,
                logoUrl: Self.nonEmpty(item.logoUrl),
                backdropUrl: Self.nonEmpty(item.backdropUrl),
                backdropThumbhash: item.backdropThumbhash
            )
            self.nextUpArtworkTask = nil
        }
    }

    func loadNextUpOnDeckItems(for detail: WatchDetail) {
        nextUpOnDeckTask?.cancel()
        nextUpOnDeckTask = nil
        nextUpOnDeckItems = []
        // On Deck is the server's Home, which a download never reads and a
        // channel, with a title of its own to follow, never needs.
        guard offlinePlaybackContext == nil, programme == nil else {
            isLoadingNextUpOnDeck = false
            return
        }
        isLoadingNextUpOnDeck = true

        nextUpOnDeckTask = Task { @MainActor [weak self] in
            guard let self, !self.isDisposed else { return }
            defer {
                if !Task.isCancelled { self.nextUpOnDeckTask = nil }
            }
            do {
                let response: SectionsResponse
                if let cached = ResponseCache.shared.get(CacheKey.homeSections, as: SectionsResponse.self) {
                    response = cached
                } else {
                    response = try await VividAPI.shared.homeSections()
                }
                guard !Task.isCancelled, !self.isDisposed else { return }
                self.nextUpOnDeckItems = Self.onDeckItems(from: response, excluding: detail)
                self.isLoadingNextUpOnDeck = false
                self.updateNextUpPresentation(for: self.currentTime)
            } catch {
                guard !Task.isCancelled, !self.isDisposed else { return }
                self.nextUpOnDeckItems = []
                self.isLoadingNextUpOnDeck = false
            }
        }
    }

    // MARK: - Offline

    /// The download about to play next was finished on this device. Tests
    /// replace `offlineWatchedLookup` so no download store is read.
    func offlineNextEpisodeWasWatched(_ contentId: String) -> Bool {
        offlineWatchedLookup(contentId)
    }

    /// The downloaded episode after the current one, or nil when it's the
    /// last one on the device or the manifest lacks its numbers. Carries the
    /// first episode it passed over when one certainly isn't downloaded.
    func offlineNextUpCandidate(for detail: WatchDetail) -> PlayerNextUpEpisode? {
        guard let offline = offlinePlaybackContext,
              detail.type == "episode",
              let seriesId = detail.seriesId,
              let seasonNumber = detail.seasonNumber,
              let episodeNumber = detail.episodeNumber else { return nil }
        let current = OfflineNextUp.Current(
            leafId: offline.mediaItemId, seriesId: seriesId,
            seasonNumber: seasonNumber, episodeNumber: episodeNumber
        )
        guard let record = offlineNextUpLookup(current) else { return nil }
        var missing: PlayerNextUpMissingEpisode?
        if let number = OfflineNextUp.missingEpisodeNumber(
            after: current, lastNumber: offline.lastEpisodeNumber, before: record
        ), !offlineUnnumberedLookup(current) {
            missing = PlayerNextUpMissingEpisode(
                seasonNumber: seasonNumber, episodeNumber: number, isInAnotherSeason: false, isNotDownloaded: true
            )
        }
        return PlayerNextUpEpisode(download: record, seriesId: seriesId, seriesTitle: detail.seriesTitle,
                                   missingEpisode: missing)
    }

    /// The episode that follows the last download, when the season's list as
    /// this session last read it says there is one. Offline, "no next
    /// episode" would be wrong then. Nil when that isn't certain.
    var nextEpisodeNotDownloaded: PlayerNextUpMissingEpisode? {
        guard nextUpEpisode == nil, let offline = offlinePlaybackContext, let last = offline.lastEpisodeNumber,
              let detail = currentWatchDetail, detail.type == "episode",
              let seriesId = detail.seriesId,
              let seasonNumber = detail.seasonNumber, seasonNumber > 0,
              let episodeNumber = detail.episodeNumber, last >= episodeNumber,
              let season = ResponseCache.shared.get(
                  CacheKey.itemEpisodes(seriesId: seriesId, seasonNumber: seasonNumber), as: EpisodesResponse.self
              ) else { return nil }
        let later = season.episodes.filter {
            $0.seasonNumber == seasonNumber && $0.episodeNumber > last && EpisodeShuffleQueue.canPlay($0)
        }
        guard let next = later.map(\.episodeNumber).min(),
              !offlineUnnumberedLookup(.init(leafId: offline.mediaItemId, seriesId: seriesId,
                                             seasonNumber: seasonNumber, episodeNumber: episodeNumber)) else { return nil }
        return PlayerNextUpMissingEpisode(
            seasonNumber: seasonNumber, episodeNumber: next, isInAnotherSeason: false, isNotDownloaded: true
        )
    }

    /// Looks for the next download again, because the one found at the first
    /// picture may have been deleted, or its file lost, since. Changes Next
    /// Up only when the answer differs, and stops a countdown with nothing
    /// left to play.
    func revalidateOfflineNextUp() {
        guard offlinePlaybackContext != nil, !isNextUpTransitioning,
              let detail = currentWatchDetail else { return }
        let fresh = offlineNextUpCandidate(for: detail)
        guard fresh != nextUpEpisode else { return }
        nextUpEpisode = fresh
        if fresh == nil {
            cancelNextUpCountdown()
        }
    }

    /// Only look up later seasons when the current one has nothing left to play.
    /// The answer carries the first missing episode it passed over, if any,
    /// unless a special is playing.
    ///
    /// Emby and Jellyfin list missing episodes among the others.
    /// `openMissingList` is for a server that keeps them in a list of their
    /// own (Silo), and gives nil when there isn't one. It's read only once the
    /// next episode is chosen and isn't simply the next number, never changes
    /// that choice, and holds the answer back for `missingListLimit` at most:
    /// a late or failed list means no gap.
    static func resolveNextUpEpisode(
        contentId: String,
        seriesId: String,
        seriesTitle: String?,
        seasonNumber: Int,
        episodeNumber: Int,
        fetchSeasons: @escaping @MainActor (String) async throws -> [Season],
        fetchEpisodes: @MainActor (String, Int) async throws -> [EpisodeListItem],
        openMissingList: @escaping @MainActor () async -> SiloMissingEpisodes.SeasonList? = { nil },
        missingListLimit: Duration = .seconds(3)
    ) async throws -> PlayerNextUpEpisode? {
        let current = ordered(try await fetchEpisodes(seriesId, seasonNumber))
        guard let index = current.firstIndex(where: { $0.contentId == contentId })
            ?? current.firstIndex(where: { $0.seasonNumber == seasonNumber && $0.episodeNumber == episodeNumber })
        else { return nil }
        let playing = current[index]
        var missing: EpisodeListItem?
        func firstPlayable(in episodes: some Sequence<EpisodeListItem>) -> EpisodeListItem? {
            // The time now: the season requests can cross an air date.
            let now = Date()
            for episode in episodes {
                if EpisodeShuffleQueue.canPlay(episode, now: now) { return episode }
                if missing == nil, playing.seasonNumber > 0, EpisodeShuffleQueue.isMissing(episode, now: now),
                   number(episode) > number(playing) {
                    missing = episode
                }
            }
            return nil
        }
        /// `seasons` when they are already loaded, in order.
        func offer(_ next: EpisodeListItem, seasons: [Season]? = nil) async -> PlayerNextUpEpisode {
            var gap = missing.flatMap { number($0) == number(next) ? nil : $0 }
            // A server can send any number, so the addition may not fit.
            let (nextNumber, overflows) = playing.episodeNumber.addingReportingOverflow(1)
            let isNextNumber = next.seasonNumber == playing.seasonNumber && (overflows || next.episodeNumber <= nextNumber)
            if gap == nil, playing.seasonNumber > 0, !isNextNumber {
                gap = await answer(within: missingListLimit) {
                    guard let list = await openMissingList() else { return nil }
                    var listed = seasons
                    if listed == nil { listed = try? await fetchSeasons(seriesId).sortedForDisplay() }
                    return await firstMissing(after: playing, before: next, seasons: listed ?? [], list: list)
                }
            }
            return PlayerNextUpEpisode(
                episode: next, seriesId: seriesId, seriesTitle: seriesTitle,
                missingEpisode: gap.map {
                    PlayerNextUpMissingEpisode(
                        seasonNumber: $0.seasonNumber, episodeNumber: $0.episodeNumber,
                        isInAnotherSeason: $0.seasonNumber != playing.seasonNumber
                    )
                }
            )
        }
        if let next = firstPlayable(in: current.dropFirst(index + 1)) { return await offer(next) }

        try Task.checkCancellation()
        let seasons = try await fetchSeasons(seriesId).sortedForDisplay()
        for season in seasons where season.isSpecials != true && season.seasonNumber > seasonNumber {
            try Task.checkCancellation()
            let episodes = ordered(try await fetchEpisodes(seriesId, season.seasonNumber))
            if let next = firstPlayable(in: episodes) { return await offer(next, seasons: seasons) }
        }
        return nil
    }

    static func ordered(_ episodes: [EpisodeListItem]) -> [EpisodeListItem] {
        episodes.sorted { lhs, rhs in
            if number(lhs) != number(rhs) { return number(lhs) < number(rhs) }
            return lhs.contentId < rhs.contentId
        }
    }

    /// Gaps compare by number, so a second listing of the playing or the next
    /// episode, or a special listed inside a season, is never one.
    private static func number(_ episode: EpisodeListItem) -> (Int, Int) {
        (episode.seasonNumber, episode.episodeNumber)
    }

    /// The first aired episode between the two in the seasons' missing lists,
    /// read one season at a time and only until one is found.
    private static func firstMissing(
        after playing: EpisodeListItem, before next: EpisodeListItem,
        seasons: [Season], list: SiloMissingEpisodes.SeasonList
    ) async -> EpisodeListItem? {
        for season in seasons where season.isSpecials != true
            && season.seasonNumber >= playing.seasonNumber && season.seasonNumber <= next.seasonNumber {
            // Nothing in a later season comes before its first episode.
            if season.seasonNumber == next.seasonNumber, season.seasonNumber > playing.seasonNumber,
               next.episodeNumber <= 1 { continue }
            guard !Task.isCancelled else { return nil }
            let rows = ordered(await list(season.contentId))
            let now = Date()
            if let first = rows.first(where: {
                EpisodeShuffleQueue.isMissing($0, now: now) && number($0) > number(playing) && number($0) < number(next)
            }) { return first }
        }
        return nil
    }

    /// The operation's answer, or nil once `limit` passes or the caller is
    /// cancelled. The operation is cancelled then, but not waited for, so
    /// work that is slow to stop can't hold Next Up back.
    private static func answer(
        within limit: Duration, _ operation: @escaping @MainActor () async -> EpisodeListItem?
    ) async -> EpisodeListItem? {
        let (answers, feed) = AsyncStream.makeStream(of: EpisodeListItem?.self, bufferingPolicy: .bufferingOldest(1))
        let work = Task { @MainActor in _ = feed.yield(await operation()) }
        let timer = Task {
            try? await Task.sleep(for: limit)
            feed.yield(nil)
        }
        defer {
            work.cancel()
            timer.cancel()
        }
        for await answer in answers { return answer }
        return nil
    }

    // MARK: - On Deck

    private static let onDeckSectionTypes: Set<String> = ["continue_watching", "in_progress", "next_up"]
    private static let onDeckItemLimit = 12

    /// Up to a dozen Home items in progress or up next, leaving out the
    /// current item and its series. Only items with horizontal artwork are
    /// kept, in Home's order.
    private static func onDeckItems(from response: SectionsResponse, excluding current: WatchDetail) -> [PlayerOnDeckItem] {
        var seenContentIds: Set<String> = []
        var sourceItems: [SectionItem] = []
        sections: for section in response.sections where onDeckSectionTypes.contains(section.sectionType) {
            for item in section.items {
                guard item.contentId != current.contentId else { continue }
                if let currentSeriesId = current.seriesId, item.seriesId == currentSeriesId { continue }
                guard seenContentIds.insert(item.contentId).inserted else { continue }
                sourceItems.append(item)
                if sourceItems.count >= onDeckItemLimit { break sections }
            }
        }

        return sourceItems.compactMap { item in
            guard let artwork = horizontalArtwork(for: item) else { return nil }
            return PlayerOnDeckItem(item: item, artworkUrl: artwork.url, artworkThumbhash: artwork.thumbhash)
        }
    }

    /// 16:9 artwork for an On Deck item. Nil drops the item rather than
    /// stretching a poster. Only use artwork already held on the device.
    private static func horizontalArtwork(for item: SectionItem) -> (url: String, thumbhash: String?)? {
        // An episode's own still is real 16:9 scene art; its backdrop is
        // usually the show's key art.
        if let seriesId = nonEmpty(item.seriesId), let seasonNumber = item.seasonNumber,
           let response = ResponseCache.shared.get(CacheKey.itemEpisodes(seriesId: seriesId, seasonNumber: seasonNumber),
                                                   as: EpisodesResponse.self),
           let episode = response.episodes.first(where: {
               $0.contentId == item.contentId || $0.episodeNumber == item.episodeNumber
           }),
           let stillUrl = nonEmpty(episode.stillUrl) {
            return (stillUrl, episode.stillThumbhash)
        }
        if let backdropUrl = nonEmpty(item.backdropUrl) {
            return (backdropUrl, item.backdropThumbhash)
        }
        if let detail = ResponseCache.shared.get(CacheKey.itemDetail(item.contentId), as: ItemDetail.self),
           let backdropUrl = nonEmpty(detail.backdropUrl) {
            return (backdropUrl, detail.backdropThumbhash)
        }
        return nil
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    // MARK: - Presentation

    /// Called on each time tick and when a lookup finishes. Opens the prompt
    /// on entering the prompt window, and drives the countdown while it
    /// shows.
    func updateNextUpPresentation(for movieTime: Double) {
        guard !suppressHandoffProgress else { return }
        guard programme?.isPreview != true else {
            prepareProgrammeStartIfDue(at: movieTime)
            return
        }
        // A kept native host must not reopen the outgoing episode's postroll
        // before the next episode has shown its own first frame.
        guard !hasReachedEndOfFile, error == nil, !isLoading, !isBuffering,
              isPlaying, !isScrubbing, seekTargetTime == nil,
              !vividPlaybackController.isSeeking, !isQualitySwitching,
              protocolV3ReplanTask == nil,
              let epoch = activeVividLoadEpoch,
              startedVividLoadEpoch == epoch else { return }
        if showNextUpScreen {
            if hasLeftNextUpCredits(at: movieTime) {
                // Back in the episode, so it plays on by itself again. The
                // credits open Next Up once more when they're reached.
                cancelNextUpCountdown()
                showNextUpScreen = false
                return
            }
            updateNextUpCountdownForActivePlayback(at: movieTime)
            return
        }
        let inPromptWindow = canShowNextUpScreen && PlayerNextUpCompletionPolicy.isInPromptWindow(
            currentTime: movieTime,
            duration: duration,
            promptSeconds: settings.nextUpPromptSeconds
        )
        if let credits = creditsNextUpRange {
            if movieTime >= credits.start {
                // Watching the credits full screen keeps Next Up away until
                // the episode ends.
                guard !nextUpCreditsDismissed else { return }
                // Past the marker's end (it may stop a few seconds short of
                // the file's), the prompt before the end takes over.
                if movieTime < credits.end {
                    openNextUpByItself(source: .credits)
                    return
                }
            } else {
                // A seek back before the credits lets them open Next Up again.
                nextUpCreditsDismissed = false
                // They open it however short they are, so inside the prompt
                // window it stays away until they begin.
                if inPromptWindow { return }
            }
        }
        guard inPromptWindow else {
            // Leaving the window (a seek back) lets Keep Watching's prompt
            // come back naturally.
            nextUpPromptDismissed = false
            return
        }
        guard !nextUpPromptDismissed else { return }
        openNextUpByItself(source: .automatic)
    }

    /// Whether a seek from outside the player (Picture in Picture, the Lock
    /// Screen, a remote, a Prism group) has gone back before the credits that
    /// opened Next Up, with its count still to stop. With no count wanted
    /// there's nothing to stop, and Next Up stays up. The second's allowance
    /// is for a time report just short of the marker as the credits begin.
    private func hasLeftNextUpCredits(at movieTime: Double) -> Bool {
        guard showNextUpScreen, !isNextUpTransitioning, !nextUpScreenVideoEnded,
              nextUpPresentationSource == .credits, nextUpCountdownTask != nil,
              let credits = creditsNextUpRange else { return false }
        return movieTime < credits.start - 1
    }

    /// Opens Next Up before the end with nobody asking for it. A title a PIN
    /// let carry on plays to its end instead, which locks; asking for Next Up
    /// before then locks at once. Asked only here, not on every time tick,
    /// because the answer can come from the Keychain.
    private func openNextUpByItself(source: NextUpPresentationSource) {
        #if os(iOS)
        if openPlayer.pinGuards(self) {
            keepNextUpAwayUntilTheEnd()
            return
        }
        #endif
        beginNextUpPostroll(videoEnded: false, source: source)
    }

    #if os(iOS)
    /// Takes away a prompt open before the end, with its countdown, and keeps
    /// it away as Keep Watching does. Playback isn't touched.
    func keepNextUpAwayUntilTheEnd() {
        guard !nextUpScreenVideoEnded else { return }
        nextUpPromptDismissed = true
        if let credits = creditsNextUpRange, currentTime >= credits.start {
            nextUpCreditsDismissed = true
        }
        guard showNextUpScreen else { return }
        cancelNextUpAutoPlay()
        showNextUpScreen = false
    }
    #endif

    /// The credits that open Next Up when playback reaches them: those of an
    /// episode with another one after it, running to the end of the file.
    /// Nil without a marker, where the prompt before the end still applies.
    var creditsNextUpRange: TimeRange? {
        CreditsNextUpPolicy.range(
            credits: creditsRange,
            duration: duration,
            hasNextEpisode: nextUpEpisode != nil
        )
    }

    /// Whether the viewer went back to the current item to watch its credits.
    var nextUpCreditsDismissed: Bool {
        get {
            guard let dismissed = nextUpCreditsDismissedContentId else { return false }
            return dismissed == currentWatchDetail?.contentId
        }
        set { nextUpCreditsDismissedContentId = newValue ? currentWatchDetail?.contentId : nil }
    }

    /// Whether Next Up was left to watch the credits and can come back.
    var canReopenNextUpForCredits: Bool {
        nextUpCreditsDismissed && canOpenNextUpForCredits
    }

    private var canOpenNextUpForCredits: Bool {
        guard !showNextUpScreen, !isNextUpTransitioning, error == nil, !isLoading,
              !hasReachedEndOfFile,
              let credits = creditsNextUpRange else { return false }
        return currentTime >= credits.start
    }

    /// Brings Next Up back after the viewer returned to the episode to watch
    /// the credits. Returns false when there's nothing to bring back.
    @discardableResult
    func reopenNextUpForCredits() -> Bool {
        guard canReopenNextUpForCredits else { return false }
        return openNextUpForCredits()
    }

    /// Opens Next Up over the playing credits. Returns false when these
    /// credits don't open Next Up.
    @discardableResult
    func openNextUpForCredits() -> Bool {
        guard canOpenNextUpForCredits else { return false }
        nextUpCreditsDismissed = false
        // The count runs on a timer, so it mustn't run over a paused frame.
        // Skip Credits and Menu aren't the viewer's Play, so during a
        // playback hold the credits stay paused, and no count starts.
        if !isPlaying {
            vividPlaybackController.play(origin: .automatic)
        }
        beginNextUpPostroll(videoEnded: false, source: .credits)
        return true
    }

    func showNextUpNow() {
        guard canShowNextUpScreen else { return }
        noteViewer()
        beginNextUpPostroll(videoEnded: false, source: .hud)
    }

    /// Shows Next Up: the prompt before the end (`videoEnded` false) or the
    /// postroll after it. A prompt that was already counting down when the
    /// episode ended plays on straight away.
    func beginNextUpPostroll(videoEnded: Bool, source: NextUpPresentationSource = .automatic) {
        revalidateOfflineNextUp()
        // The next download went since the first picture: before the end
        // there's nothing left to show, so the episode plays on.
        if offlinePlaybackContext != nil, !videoEnded, !showNextUpScreen, !canShowNextUpScreen { return }
        if locksInsteadOfAnotherTitle() { return }
        #if DEBUG
        testRecorder?.record(.postroll(videoEnded: videoEnded))
        #endif
        let wasShowing = showNextUpScreen
        let wasShowingBeforeEnd = showNextUpScreen && !nextUpScreenVideoEnded
        if !wasShowing {
            nextUpPresentationSource = source
        }
        if videoEnded, !wasShowing || wasShowingBeforeEnd {
            armPostrollAutoplayIfUnheld()
        }
        showNextUpScreen = true
        nextUpScreenVideoEnded = videoEnded
        setControlsVisible(false, cause: .nextUp)
        #if os(iOS)
        // Next Up takes the controls away with any popover that pinned them,
        // so nothing is left to end the pin.
        touchControlsPinned = false
        touchControlPressed = false
        #endif
        activeNotice = nil
        isHUDPresented = false
        if !wasShowingBeforeEnd && !videoEnded {
            nextUpAutoplayCancelled = false
        }
        // Decided as Next Up opens, so it stays put until the viewer picks.
        if stillWatchingStopsAutoplay { nextUpAutoplayCancelled = true }
        // Not during a playback hold: the postroll then shows without a
        // count, as `startNextUpCountdownIfNeeded` leaves it.
        if videoEnded, wasShowingBeforeEnd, settings.autoPlayNextEpisode,
           nextUpEpisode != nil, !missingEpisodeStopsNextUpAutoplay,
           !nextUpAutoplayCancelled, !sleepTimerStopsAtEndOfItem,
           !playbackHoldDefersNextUpAutoplay {
            playNextEpisode(startOrigin: .automatic)
            return
        }
        startNextUpCountdownIfNeeded()
    }

    /// Asked before the player shows or starts another title. On iPhone and
    /// iPad, a PIN that let only this title carry on after time away ends the
    /// session here instead (see `OpenPlayer`). Never on Apple TV.
    func locksInsteadOfAnotherTitle() -> Bool {
        #if os(iOS)
        openPlayer.locksInsteadOfAnotherTitle(in: self)
        #else
        false
        #endif
    }

    // MARK: - Countdown

    /// True during a playback hold (a call, Siri, an alarm, lost
    /// headphones), when nothing automatic may start playback. Next Up then
    /// plays nothing on by itself: a count stops, or doesn't start, and the
    /// screen stays up until the viewer picks. Asked again wherever a count
    /// would play on, as a hold can begin while one runs.
    private var playbackHoldDefersNextUpAutoplay: Bool {
        !VividPlaybackHold.shared.permitsPlay(.automatic)
    }

    /// True when Next Up passed over a missing episode to reach the one it
    /// offers. Playing on would skip it unnoticed, so only Play Now does.
    private var missingEpisodeStopsNextUpAutoplay: Bool {
        nextUpEpisode?.missingEpisode != nil
    }

    /// Before the end the countdown follows the time left in the episode.
    /// After it, or over credits that opened Next Up, a ten-second countdown
    /// runs, waiting while the credits are paused. None runs while the sleep timer
    /// is waiting for the end of the episode, during a playback hold, or when
    /// an episode in between is missing.
    func startNextUpCountdownIfNeeded() {
        cancelNextUpCountdown()
        prepareNextEpisodeStart()
        guard showNextUpScreen,
              !isNextUpTransitioning,
              settings.autoPlayNextEpisode,
              !sleepTimerStopsAtEndOfItem,
              nextUpEpisode != nil,
              !missingEpisodeStopsNextUpAutoplay,
              !nextUpAutoplayCancelled else {
            return
        }
        // Opened by the credits, the count runs on a timer while they play,
        // as it does once the video has ended.
        guard nextUpScreenVideoEnded || nextUpPresentationSource == .credits else {
            updateNextUpCountdownForActivePlayback(at: currentTime)
            return
        }
        // No timed count starts during a playback hold. Nothing brings it
        // back when the hold ends: the viewer plays on with Play Now, or
        // their Play lets the credits run to the end.
        guard !playbackHoldDefersNextUpAutoplay,
              !nextUpScreenVideoEnded || nextUpPostrollGeneration == VividPlaybackHold.shared.generation else { return }

        nextUpCountdownTotalSeconds = Self.nextUpCountdownDefaultSeconds
        nextUpCountdownSeconds = Self.nextUpCountdownDefaultSeconds
        // A hold that begins and ends between two seconds of the count
        // still stops it: any hold since the count began moves this on.
        let holdGeneration = VividPlaybackHold.shared.generation
        nextUpCountdownTask = Task { @MainActor [weak self] in
            // The model is only held between sleeps, so the count can't keep
            // a closed player alive now that it also runs during credits.
            var remaining = PlayerViewModel.nextUpCountdownDefaultSeconds
            while remaining > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled, !self.isDisposed else { return }
                // A hold that began during the count stops it for good.
                guard !self.playbackHoldDefersNextUpAutoplay,
                      VividPlaybackHold.shared.generation == holdGeneration else {
                    self.cancelNextUpCountdown()
                    return
                }
                // Over the credits, a pause from any control keeps the
                // count where it is until playback is asked for again, and so
                // does a seek back into the episode until it lands and closes
                // Next Up. Once the video has ended nothing is playing, so it
                // runs on.
                guard self.nextUpScreenVideoEnded
                    || (self.vividPlaybackController.isPlaybackWanted
                        && !self.hasLeftNextUpCredits(at: self.currentTime)) else { continue }
                remaining -= 1
                self.nextUpCountdownSeconds = remaining
            }
            guard let self, !Task.isCancelled, !self.isDisposed,
                  VividPlaybackHold.shared.generation == holdGeneration else { return }
            self.playNextEpisode(startOrigin: .automatic)
        }
    }

    /// The prompt's countdown is the time left in the episode, and plays on
    /// in the last 0.35 seconds. Opened from the HUD with 100 seconds or more
    /// left, it shows no count until the time left drops below that.
    private func updateNextUpCountdownForActivePlayback(at movieTime: Double) {
        guard error == nil, !isLoading, !isBuffering, isPlaying,
              !isScrubbing, seekTargetTime == nil, !isQualitySwitching,
              !vividPlaybackController.isSeeking, protocolV3ReplanTask == nil,
              showNextUpScreen,
              !isNextUpTransitioning,
              !nextUpScreenVideoEnded,
              nextUpPresentationSource != .credits,
              settings.autoPlayNextEpisode,
              !sleepTimerStopsAtEndOfItem,
              nextUpEpisode != nil,
              !missingEpisodeStopsNextUpAutoplay,
              !nextUpAutoplayCancelled,
              duration.isFinite,
              duration > 0,
              movieTime.isFinite else {
            return
        }

        let remaining = max(0, duration - movieTime)
        let openedFromHUD = nextUpPresentationSource == .hud
        let hudThreshold = Self.nextUpHUDCountdownThresholdSeconds
        // This runs on every time report. Each value is only written when it
        // changes, so the Next Up screen isn't redrawn on every report.
        if openedFromHUD, remaining >= hudThreshold {
            setNextUpCountdown(seconds: nil, total: Int(hudThreshold))
            return
        }
        setNextUpCountdown(
            seconds: max(0, Int(ceil(remaining))),
            total: openedFromHUD ? Int(hudThreshold) : max(1, settings.nextUpPromptSeconds)
        )
        // The play intent can lag a hold's pause by a time report, so the
        // hold is asked here too. The count stays where it stopped, and
        // plays on once the viewer's Play has ended the hold.
        if remaining <= 0.35, !playbackHoldDefersNextUpAutoplay {
            playNextEpisode(startOrigin: .automatic)
        }
    }

    private func setNextUpCountdown(seconds: Int?, total: Int) {
        if nextUpCountdownTotalSeconds != total { nextUpCountdownTotalSeconds = total }
        if nextUpCountdownSeconds != seconds { nextUpCountdownSeconds = seconds }
    }

    func cancelNextUpCountdown() {
        nextUpCountdownTask?.cancel()
        nextUpCountdownTask = nil
        nextUpCountdownSeconds = nil
        nextUpCountdownTotalSeconds = Self.nextUpCountdownDefaultSeconds
    }

    func cancelNextUpFlow() {
        nextUpLookupTask?.cancel()
        nextUpLookupTask = nil
        nextUpOnDeckTask?.cancel()
        nextUpOnDeckTask = nil
        nextUpArtworkTask?.cancel()
        nextUpArtworkTask = nil
        cancelNextUpCountdown()
    }

    func cancelNextUpAutoPlay() {
        nextUpAutoplayCancelled = true
        cancelNextUpCountdown()
    }

    /// Only opening the postroll or explicitly enabling autoplay can arm
    /// its count. A lookup finishing late cannot renew that permission.
    private func armPostrollAutoplayIfUnheld() {
        let hold = VividPlaybackHold.shared
        nextUpPostrollGeneration = hold.isHeld ? nil : hold.generation
    }

    func setNextUpAutoPlayEnabled(_ enabled: Bool) {
        noteViewer()
        settings.setAutoPlayNextEpisode(enabled)
        if enabled {
            if nextUpScreenVideoEnded { armPostrollAutoplayIfUnheld() }
            nextUpAutoplayCancelled = false
            startNextUpCountdownIfNeeded()
        } else {
            cancelNextUpAutoPlay()
        }
    }

    // MARK: - Actions

    /// Keep Watching. Returns false when there's no episode to go back to,
    /// so the player closes instead.
    @discardableResult
    func keepWatchingCurrentEpisode() -> Bool {
        // An autoplay load failure can restore the postroll after disposing
        // the old playback, leaving nothing to resume.
        guard hasActiveVividSession, !isNextUpTransitioning else { return false }
        // The viewer's own action, stamped as it happens: its Play ends a
        // playback hold.
        let viewerStart = PlaybackStartOrigin.viewer(VividPlaybackHold.shared.viewerStamp())

        let shouldResumeAfterEnd = nextUpScreenVideoEnded || hasReachedEndOfFile
        // Only a return during the credits counts: leaving a prompt opened
        // before them still lets the credits open Next Up.
        if let credits = creditsNextUpRange, currentTime >= credits.start {
            nextUpCreditsDismissed = true
        }
        nextUpAutoplayCancelled = true
        nextUpPromptDismissed = true
        showNextUpScreen = false
        nextUpScreenVideoEnded = false
        cancelNextUpCountdown()

        if shouldResumeAfterEnd, duration.isFinite, duration > 0 {
            // Resuming at the exact end would show the postroll again, so
            // replay the last ten seconds.
            hasReachedEndOfFile = false
            // The viewer's own press ends a hold now, so what follows is
            // exactly as with no hold: a seek in range plays here, and a
            // seek that reloads or reanchors opens playing, as the hold's
            // pause had dropped the play intent the title ended with.
            let permitted = VividPlaybackHold.shared.acceptViewerStart(viewerStart)
            if permitted, mediaServicesRebuildPending {
                vividPlaybackController.playAfterMediaServicesRebuild(origin: viewerStart)
            }
            let reloadsPlaybackPipeline = commitSeek(to: max(0, duration - 10), source: "nextUpBack")
            if !reloadsPlaybackPipeline {
                vividPlaybackController.play(origin: viewerStart)
            } else {
                vividPlaybackController.playWhenSeekReloads(origin: viewerStart)
            }
            // A group isn't told of a Play a hold refused.
            if permitted { prismNote(.play) }
        } else if !isPlaying {
            vividPlaybackController.play(origin: viewerStart)
            if VividPlaybackHold.shared.permitsPlay(viewerStart) { prismNote(.play) }
        }
        scheduleHideControls()
        return true
    }

    /// The shuffle's episode after `contentId`, as Next Up shows it. Nil
    /// without a shuffle or at its end.
    func shuffleSuccessor(of contentId: String?) -> PlayerNextUpEpisode? {
        guard let queue = shuffleQueue, let contentId,
              let episode = queue.episode(after: contentId) else { return nil }
        return PlayerNextUpEpisode(episode: episode, seriesId: queue.seriesId, seriesTitle: queue.seriesTitle)
    }

    /// The viewer's Play Now (the Next Up button, or Play/Pause on the Siri
    /// Remote while Next Up shows). An explicit action, stamped here as it
    /// happens, so it plays on through a playback hold and ends it. After a
    /// failed start, with nothing else to offer, it is Try Again.
    func playNextEpisodeNow() {
        if canTryNextEpisodeAgain {
            retry()
            return
        }
        playNextEpisode(startOrigin: .viewer(VividPlaybackHold.shared.viewerStamp()))
    }

    /// The next episode failed to start and Next Up has no other to offer (a
    /// shuffle offers the one after it). That episode is already the last
    /// load, and never played, so `retry()` repeats it as it was asked for:
    /// from its own saved place, not the clock of the episode before it.
    var canTryNextEpisodeAgain: Bool {
        showNextUpScreen && !isNextUpTransitioning && nextUpStartError != nil
            && nextUpEpisode == nil && lastLoadRequest != nil && loadScope == playbackQueue.scopeID
    }

    /// Leaves the current item for the one Next Up shows. `startOrigin` is
    /// the viewer's Play Now, or `.automatic` for the countdowns and the end
    /// of the episode. An origin a playback hold refuses only stops the
    /// count: no next title is loaded, reserved in the queue or sent to a
    /// Prism group, and Next Up stays up. So does an automatic one when an
    /// episode in between is missing.
    func playNextEpisode(startOrigin: PlaybackStartOrigin) {
        guard VividPlaybackHold.shared.permitsPlay(startOrigin),
              !(startOrigin.isAutomatic && missingEpisodeStopsNextUpAutoplay) else {
            cancelNextUpCountdown()
            return
        }
        if programme != nil {
            playNextProgramme(startOrigin: startOrigin)
            return
        }
        if let entry = queuedNextUpEntry {
            guard queuedSuccessor?.id == entry.id else {
                cancelNextUpAutoPlay()
                return
            }
            playQueuedItem(entry, startOrigin: startOrigin)
            return
        }
        revalidateOfflineNextUp()
        // The next download may have gone during the count, leaving a gap.
        guard !(startOrigin.isAutomatic && missingEpisodeStopsNextUpAutoplay) else {
            cancelNextUpCountdown()
            return
        }
        let contentId: String
        switch PlayerNextUpPlaybackAction.resolve(
            candidateId: nextUpEpisode?.contentId,
            currentId: lastLoadRequest?.contentId,
            awaitingPicture: isNextUpTransitioning
        ) {
        case .unavailable, .waitForPicture:
            return
        case .expand:
            // The next episode is already loaded in the preview, so this only
            // changes presentation: no prepare, load, seek or play. A preview
            // that is playing, paused or buffering stays as it is.
            cancelNextUpCountdown()
            nextUpAutoplayCancelled = true
            nextUpPromptDismissed = true
            nextUpScreenVideoEnded = false
            showNextUpScreen = false
            return
        case .load(let id):
            contentId = id
        }
        // Offline, the next episode is another download and never a stream:
        // a candidate without one is left alone.
        let offlineDownloadId: String?
        if offlinePlaybackContext != nil {
            guard let downloadId = nextUpEpisode?.offlineDownloadId else { return }
            offlineDownloadId = downloadId
        } else {
            offlineDownloadId = nil
        }
        // End of Episode was about the episode being left. Autoplay can't
        // get here while it's on, so this is the viewer pressing Play Now.
        // An episode count goes down here unless the episode's own end
        // already did it.
        sleepTimerItemEnded()
        // The viewer's Play Now that does load the next title ends a hold
        // now, so the title is announced to a Prism group as playing.
        VividPlaybackHold.shared.acceptViewerStart(startOrigin)
        noteNextTitle(startOrigin)
        let request = nextEpisodeLoadRequest(contentId: contentId, offlineDownloadId: offlineDownloadId)
        // The presenter's artwork hints describe the item it opened, so the
        // next episode fetches its own.
        applyArtworkURLHints(posterURL: nil, backdropURL: nil)
        beginFreshLoad(
            request: request,
            progressPosition: completionProgressPositionForCurrentItem(),
            finalizeCurrentSession: true,
            origin: .autoplay,
            startOrigin: startOrigin
        )
    }

    /// The load that plays `contentId` after the current item.
    func nextEpisodeLoadRequest(contentId: String, offlineDownloadId: String?) -> LoadRequest {
        var request = LoadRequest(
            contentId: contentId,
            preferredFileId: nil,
            preferredAudioTrackIndex: nil,
            preferredSubtitleTrackIndex: nil,
            preferredSidecarSubtitleTrackId: nil,
            // A shuffled episode plays from its start, wherever it was left,
            // and so does a download already watched here, which would
            // otherwise resume in its credits and open Next Up again.
            startFromBeginning: offlineDownloadId == nil
                ? shuffleQueue != nil
                : offlineNextEpisodeWasWatched(contentId),
            offlineDownloadId: offlineDownloadId
        )
        // A download plays its own file, so no quality carries over to it.
        if offlineDownloadId == nil {
            carryQualityToNextItem(&request)
            // The series' cut, even over the one this episode was left on.
            request.edition = seriesEdition(nextUpEpisode?.seriesId ?? currentWatchDetail?.seriesId)
            request.isShuffled = shuffleQueue != nil
        }
        return request
    }

    /// The cut this viewing's profile picked for a series.
    func seriesEdition(_ seriesId: String?) -> String? {
        seriesId.flatMap { editionMemory.choices(for: seriesProfileID).series[$0] }
    }

    func carryQualityToNextItem(_ request: inout LoadRequest) {
        // The next item is a new start, so a Mobile Data choice decides it
        // whatever played before. Nor does one playing now reach a next item
        // on Wi-Fi, unless the viewer has picked a quality since.
        let playing = lastLoadRequest?.startQuality ?? StartQuality()
        request.startQuality = startQuality(for: request)
        guard request.startQuality.mobileData == nil,
              playing.mobileData == nil || playing.isViewersPick else { return }
        // A transcode a hot device asked for isn't the viewer's choice,
        // so what played before it is what carries.
        let carried = PlaybackHeatPolicy.qualityCarriedToNextItem(
            asked: heatTranscode, contentId: currentWatchDetail?.contentId,
            activeQualityId: activeQualityId, activeBandwidthCap: activeBandwidthCap
        )
        request.preferredQualityOverride = ApplePlaybackQuality.nextEpisodeQualityOverride(
            activeQualityId: carried.qualityId
        )
        // Keep the cap this episode actually ran with instead of reading
        // one from the tier table. Ignored when nothing carries over.
        request.carriedBandwidthCap = carried.bandwidthCap
        request.startQuality.isViewersPick = playing.isViewersPick && request.preferredQualityOverride != nil
    }

    // MARK: - Preparing the next start

    /// Works out the next episode's start while Next Up shows, so Play Now
    /// and the end of the countdown don't wait for it. The request is the
    /// one `playNextEpisodeNow` then sends; the bridge keeps the answer and
    /// drops it if the episode, a choice, the sign-in or the network has
    /// changed by then. Asking again for the same start does nothing.
    ///
    /// Nothing is started on the server (see `PlaybackStartPreparation`). A
    /// download plays from the device and has nothing to prepare.
    func prepareNextEpisodeStart() {
        if let nextProgramme {
            guard showNextUpScreen, !isNextUpTransitioning else { return }
            prepareStart(of: programmeLoadRequest(for: nextProgramme, at: 0, followingOn: true))
            return
        }
        // A queued title can carry its own edition and track selections.
        guard queuedNextUpEntry == nil, showNextUpScreen, !isNextUpTransitioning, offlinePlaybackContext == nil,
              case .load(let contentId) = PlayerNextUpPlaybackAction.resolve(
                  candidateId: nextUpEpisode?.contentId,
                  currentId: lastLoadRequest?.contentId
              ) else { return }
        prepareStart(of: nextEpisodeLoadRequest(contentId: contentId, offlineDownloadId: nil))
    }

    func prepareStart(of request: LoadRequest) {
        let start = sessionStartRequest(
            for: request,
            // As `playNextEpisodeNow` starts it: at the episode's own resume
            // point.
            resumePosition: nil,
            allowNearEndResume: false
        )
        #if DEBUG
        if let testRecorder {
            testRecorder.recordPreparedNextStart(start)
            return
        }
        #endif
        // With the server out of reach the start would only fail quietly.
        guard ConnectionMonitor.shared.isServerReachable else { return }
        Task { [sessionBridge] in
            await sessionBridge.prepareStart(start)
        }
    }
}
