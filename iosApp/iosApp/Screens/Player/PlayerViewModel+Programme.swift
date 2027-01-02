import Foundation

/// Playing through a programme: Live's channels.
///
/// A player with a programme is Live's own, from its first title to its last,
/// so the rule below is the player's and not each load's: no recovery,
/// quality change or Retry can lose it.
extension PlayerViewModel {
    /// Nothing that plays here changes where the viewer left a title: no
    /// resume point, Continue Watching, tracker, remembered cut, detail page,
    /// other device or Prism group hears of it. The server session is kept
    /// alive and ended without a position, as a cinema intro's is. A title
    /// that has really been watched is the one exception
    /// (`hasWatchedHalfAtFullScreen`).
    var leavesNoTrace: Bool { programme != nil }

    /// A recording from the viewer's own live TV server. The media server and
    /// a Prism group have never heard of it, and aren't told.
    var isPlayingRecording: Bool { RecordingPlayback.Token(lastLoadRequest?.offlineDownloadId) != nil }

    /// Whether at least half of this title has played at full screen. With
    /// that, reaching its normal completion point marks it watched as any
    /// other. Counted in the seconds of the title that played, so neither a
    /// jump along the timeline nor the same scene twice adds up to it.
    var hasWatchedHalfAtFullScreen: Bool {
        duration.isFinite && duration > 0 && Double(programmeWatched.count) >= duration / 2
    }

    /// Counts what plays at full screen, as `countCutPlay` does for a cut.
    /// Picture in Picture and sound that plays on in the background leave
    /// Live at full screen, but nobody is watching it there, and Next Up
    /// makes the picture a small one.
    func countProgrammePlay(until time: Double) {
        guard let programme, !programme.isPreview, currentTime.isFinite, currentTime >= 0,
              !showNextUpScreen, !vividEngine.pictureInPictureActive, !isInBackground() else { return }
        let step = time - currentTime
        guard step > 0, step < 5 else { return }
        programmeWatched.insert(integersIn: Int(currentTime)..<max(Int(currentTime) + 1, Int(time)))
    }

    /// Starts `entry` in place of whatever is loaded, `position` seconds in.
    ///
    /// Always a viewing of its own, even of the title that's playing. One
    /// `followingOn` from the title before keeps the viewer's quality,
    /// subtitle and audio picks, as a next episode does. Any other start is
    /// as fresh as Play on a page.
    func playProgramme(_ entry: ProgrammeEntry, at position: Double, followingOn: Bool,
                       origin: LoadOrigin = .userInitiated, startOrigin: PlaybackStartOrigin) {
        guard !isDisposed else { return }
        // The outgoing title falls silent now, not once its session has
        // closed on the server.
        if hasActiveVividSession {
            vividPlaybackController.pause()
            // Nor can Play bring it back under the new title's picture.
            vividPlaybackController.retireLoad()
        }
        VividPlaybackHold.shared.acceptViewerStart(startOrigin)
        seriesProfileID = viewingProfile()
        let staysInSeries = entry.episode.seriesId != nil && entry.episode.seriesId == currentWatchDetail?.seriesId
        if !followingOn || !staysInSeries {
            viewingSubtitlePrefs = nil
            viewingAudioLanguage = nil
        }
        if !followingOn { clearSubtitleDelay() }
        viewingAudioSeedOrdinal = nil
        let request = programmeLoadRequest(for: entry, at: position, followingOn: followingOn)
        let outgoing = lastLoadRequest == nil ? nil : completionProgressPositionForCurrentItem()
        programmeEntry = entry
        beginsProgrammeTitle = true
        applyArtworkURLHints(posterURL: entry.posterURL, backdropURL: entry.artwork.backdropUrl)
        beginFreshLoad(
            request: request,
            progressPosition: outgoing,
            finalizeCurrentSession: true,
            resumePositionOverride: position > 0 ? position : nil,
            // A channel can be joined in a title's last seconds. The start
            // of one is asked for as `prepareStart` prepared it.
            allowNearEndResume: position > 0,
            origin: origin,
            startOrigin: startOrigin
        )
    }

    func programmeLoadRequest(for entry: ProgrammeEntry, at position: Double, followingOn: Bool) -> LoadRequest {
        // Without a position of its own a load would resume at the server's,
        // so the start of a title is always asked for by name.
        let fromBeginning = position <= 0
        var request = LoadRequest(
            contentId: entry.contentId,
            preferredFileId: nil,
            preferredAudioTrackIndex: nil,
            preferredSubtitleTrackIndex: nil,
            preferredSidecarSubtitleTrackId: nil,
            startFromBeginning: fromBeginning
        )
        request.edition = seriesEdition(entry.episode.seriesId)
        request.isShuffled = fromBeginning
        if followingOn { carryQualityToNextItem(&request) }
        return request
    }

    /// Next Up's Play Now or its countdown, with a programme.
    func playNextProgramme(startOrigin: PlaybackStartOrigin) {
        guard let programme, let offered = nextProgramme, !isNextUpTransitioning else { return }
        // The channel can have been shuffled, edited or removed since this
        // was offered, on another device too. What loads and what Live says
        // is on both come from this one answer.
        let entry = programme.following
        if entry != offered { offerProgramme(entry) }
        guard let entry else {
            cancelNextUpCountdown()
            return
        }
        sleepTimerItemEnded()
        playProgramme(entry, at: 0, followingOn: true, origin: .autoplay, startOrigin: startOrigin)
        programme.playerMovedOn(to: entry)
    }

    /// Reads what follows again. The channel can be shuffled or edited while
    /// it plays in the preview.
    func refreshNextProgramme() {
        guard let programme, !isNextUpTransitioning, nextUpStartError == nil else { return }
        let next = programme.following
        guard next != nextProgramme else { return }
        offerProgramme(next)
        if next == nil { cancelNextUpCountdown() }
    }

    func offerProgramme(_ entry: ProgrammeEntry?) {
        nextProgramme = entry
        nextUpEpisode = entry?.episode
        nextUpTitleArtwork = entry?.artwork
    }

    /// Works out the next title's start shortly before this one ends in the
    /// preview, where no Next Up does it. Nothing starts on the server.
    func prepareProgrammeStartIfDue(at time: Double) {
        guard programme?.isPreview == true, !programmeStartPrepared, duration > 0,
              duration - time < 45, duration - time > 0 else { return }
        programmeStartPrepared = true
        refreshNextProgramme()
        guard let nextProgramme else { return }
        prepareStart(of: programmeLoadRequest(for: nextProgramme, at: 0, followingOn: true))
    }

    /// The picture filled the screen, so what only the controls use is
    /// fetched now rather than for every title that passes in the preview.
    func programmeOpenedFullScreen() {
        refreshNextProgramme()
        if startedVividLoadEpoch != nil, startedVividLoadEpoch == activeVividLoadEpoch {
            scrubPreviewProvider.playbackStarted()
        }
    }

    enum ProgrammeState { case playing, ended, failed }

    /// The picture is going back to its page. Whatever was open over it
    /// closes. Says whether there's still a title to go back to.
    func programmeLeftFullScreen() -> ProgrammeState {
        let ended = nextUpScreenVideoEnded || hasReachedEndOfFile
        let failed = error != nil || nextUpStartError != nil
        isHUDPresented = false
        if isHoldSeeking { cancelHoldSeek() }
        cancelPendingIntroAutoSkip()
        #if os(iOS)
        touchControlsPinned = false
        touchControlPressed = false
        #endif
        setControlsVisible(false, cause: .other)
        cancelNextUpCountdown()
        // A next title still opening opens in the preview.
        let isMovingOn = isNextUpTransitioning
        isNextUpTransitioning = false
        showNextUpScreen = false
        if failed { return .failed }
        return ended && !isMovingOn ? .ended : .playing
    }

    /// A title that was opening or playing in the preview has stopped for
    /// good. At full screen the player shows its own Retry instead.
    func reportProgrammeFailure(_ failure: ProgrammeFailure? = nil) {
        guard let programme, programme.isPreview, let error else { return }
        let reachable = ConnectionMonitor.shared.isServerReachable && ConnectionMonitor.shared.isDeviceOnline
        programme.playerFailed(failure ?? (reachable ? .title : .service), message: error)
    }
}
