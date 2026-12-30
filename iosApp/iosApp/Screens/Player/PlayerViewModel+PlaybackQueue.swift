import Combine
import Foundation
import Observation

extension PlayerViewModel {
    /// Only a start explicitly issued by the queue owns an entry. An ordinary
    /// Play of the same title must not consume a later, deliberate repeat.
    func attachPlaybackQueue(to contentId: String, offline: Bool, presentationID: UUID? = nil) {
        detachPlaybackQueue()
        guard !offline else { return }
        playbackQueue.sessionChanged()
        watchQueueAvailability()
        playbackQueueScope = playbackQueue.scopeID
        playbackQueueChanges = playbackQueue.changes.sink { [weak self] _ in
            self?.queueChanged()
        }
        if let id = playbackQueue.takePresented(for: contentId, presentationID: presentationID) {
            pendingQueueEntry = playbackQueue.entries.first { $0.id == id }
        }
    }

    /// A removed edition may fall back to a file with different stream indexes.
    func validateQueuedEdition(fileID: Int) {
        guard startedFromQueue, let entry = pendingQueueEntry ?? failedQueueEntry,
              let requested = entry.preferredFileId, requested != fileID else { return }
        pendingAudioFfIndex = nil
        pendingSubtitleFfIndex = nil
        hasExplicitSubtitleChoice = false
        viewingAudioSeedOrdinal = nil
    }

    func detachPlaybackQueue() {
        playbackQueueChanges = nil
        finishQueuedStart(started: false)
        failedQueueEntry = nil
        startedFromQueue = false
        playbackQueueScope = nil
    }

    /// First picture (or audio-only startup) and, on Silo, plan commit are
    /// both required. A cinema intro is never evidence the movie opened.
    func finishQueuedStart(started: Bool) {
        // A removed selection still owns its retry position until a load
        // actually starts, but it has no reservation left to release.
        if started, !isPlayingCinemaIntro { failedQueueEntry = nil }
        guard let entry = pendingQueueEntry else { return }
        if started {
            guard !isPlayingCinemaIntro, lastLoadRequest?.contentId == entry.contentId else { return }
        }
        defer { pendingQueueEntry = nil }
        failedQueueEntry = started ? nil : entry
        guard playbackQueueScope == playbackQueue.scopeID else { return }
        playbackQueue.finish(entry.id, started: started)
    }
}

extension PlayerViewModel {
    private var allowsPlaybackQueue: Bool {
        !isDisposed && playbackQueueScope == playbackQueue.scopeID
            && offlinePlaybackContext == nil && shuffleQueue == nil && !isPlayingCinemaIntro
            && !PrismCenter.shared.isActive && !PrismCenter.shared.isBusy
    }

    var canPlayQueuedItem: Bool {
        allowsPlaybackQueue && !isNextUpTransitioning && pendingQueueEntry == nil
            && playbackQueue.reservedID == nil && !isLoading && error == nil
            && activeVividLoadEpoch != nil && startedVividLoadEpoch == activeVividLoadEpoch
    }

    var queuedSuccessor: PlaybackQueueEntry? {
        guard allowsPlaybackQueue else { return nil }
        // A first frame may arrive before Silo commits the plan. The entry
        // awaiting that commit is still in the list, but is not up next.
        return playbackQueue.entries.first { $0.id != pendingQueueEntry?.id }
    }

    /// Joining or leaving SharePlay while this title is playing changes
    /// whether its next item may come from the local queue.
    private func watchQueueAvailability() {
        // Observation is one-shot. Reattaching the same player before the
        // next phase change should keep the existing callback.
        guard !observingQueueAvailability else { return }
        observingQueueAvailability = true
        withObservationTracking {
            _ = PrismCenter.shared.phase
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observingQueueAvailability = false
                guard !self.isDisposed, self.playbackQueueScope != nil else { return }
                self.watchQueueAvailability()
                self.queueChanged()
            }
        }
    }

    private func queueChanged() {
        guard !isDisposed else { return }
        guard playbackQueueScope == playbackQueue.scopeID else {
            cancelNextUpAutoPlay()
            cancelNextUpFlow()
            nextUpEpisode = nil
            // Nor can a failed one be tried again on another server or profile.
            nextUpStartError = nil
            queuedNextUpEntry = nil
            if pendingQueueEntry != nil || failedQueueEntry != nil { cleanup() }
            return
        }
        guard !isNextUpTransitioning, !nextUpPrefetchPending,
              activeVividLoadEpoch != nil, activeVividLoadEpoch == startedVividLoadEpoch,
              error == nil, let detail = currentWatchDetail,
              queuedSuccessor?.id != queuedNextUpEntry?.id else { return }
        loadNextUpCandidate(for: detail, refreshingQueue: true)
    }

    /// The viewer picked `entry` from the queue in the player: an explicit
    /// action, which plays through a playback hold and ends it.
    /// `viewerStart` is when they picked it. Without one the pick is stamped
    /// here, which suits a press that calls straight in; a caller that
    /// starts it later (iPhone and iPad, once the queue sheet has closed)
    /// passes the stamp it took at the pick, so a hold that began in between
    /// refuses it.
    func playQueuedItem(_ entry: PlaybackQueueEntry, viewerStart: ViewerStartStamp? = nil) {
        viewerStart?.pendingPlayer?.playerArrived()
        playQueuedItem(entry, startOrigin: .viewer(viewerStart ?? VividPlaybackHold.shared.viewerStamp()),
                       stepsBack: viewerResumeStepsBack)
    }

    /// Starts `entry` in place of the current item. `startOrigin` is the
    /// viewer's pick, or `.automatic` for Next Up playing on. An origin a
    /// playback hold refuses leaves the entry in the queue, unreserved.
    /// `stepsBack` is for a pick from the queue itself (`ResumeStepBack`).
    func playQueuedItem(_ entry: PlaybackQueueEntry, startOrigin: PlaybackStartOrigin, stepsBack: Bool = false) {
        if locksInsteadOfAnotherTitle() { return }
        guard VividPlaybackHold.shared.permitsPlay(startOrigin),
              canPlayQueuedItem, playbackQueue.entries.contains(where: { $0.id == entry.id }),
              playbackQueue.reserve(entry.id) else { return }
        // The viewer's pick ends a hold at the press, so the title is
        // announced to a Prism group as playing.
        VividPlaybackHold.shared.acceptViewerStart(startOrigin)
        noteNextTitle(startOrigin)
        pendingQueueEntry = entry
        failedQueueEntry = nil
        sleepTimerItemEnded()
        if entry.seriesId == nil || entry.seriesId != currentWatchDetail?.seriesId {
            viewingSubtitlePrefs = nil
            viewingAudioLanguage = nil
        }
        viewingAudioSeedOrdinal = entry.audioTrackIndex
        var request = LoadRequest(
            contentId: entry.contentId, preferredFileId: entry.preferredFileId,
            preferredAudioTrackIndex: entry.audioTrackIndex,
            preferredSubtitleTrackIndex: entry.subtitleTrackIndex,
            preferredSidecarSubtitleTrackId: nil,
            startFromBeginning: entry.contentId == lastLoadRequest?.contentId
        )
        request.edition = entry.edition
        carryQualityToNextItem(&request)
        applyArtworkURLHints(posterURL: nil, backdropURL: nil)
        beginFreshLoad(
            request: request,
            progressPosition: completionProgressPositionForCurrentItem(),
            finalizeCurrentSession: true,
            stepsBack: stepsBack,
            origin: showNextUpScreen ? .autoplay : .userInitiated,
            startOrigin: startOrigin
        )
    }
}

extension PlayerNextUpEpisode {
    init(queued entry: PlaybackQueueEntry) {
        self.init(
            contentId: entry.contentId, seriesId: entry.seriesId, seriesTitle: entry.seriesTitle,
            seasonNumber: entry.seasonNumber ?? 0, episodeNumber: entry.episodeNumber ?? 0,
            title: entry.title, overview: nil, runtime: nil, stillUrl: nil, stillThumbhash: nil,
            airDate: nil, offlineDownloadId: nil
        )
    }
}
