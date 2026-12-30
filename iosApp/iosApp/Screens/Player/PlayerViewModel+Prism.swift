import Foundation

/// Prism, Vivid's SharePlay watch-together: the player as Prism's target.
///
/// The hooks below report only what the viewer does (play, pause, a seek,
/// a speed) and only while a Prism session is active; otherwise
/// `PrismCenter` returns at once and the player behaves exactly as before.
/// Commands from the group are applied through `prismApply`, which goes
/// straight to the controller and to `commitSeek` with the Prism source,
/// so they are never reported back to the group.
extension PlayerViewModel: PrismPlaybackTarget {
    /// The seek source for seeks Prism applies. Seeks with this source, or
    /// a queued replay of an earlier seek, aren't reported to the group.
    nonisolated static let prismSeekSource = "prism"

    /// True for seeks the viewer made, which the group follows.
    nonisolated static func prismReportsSeek(source: String) -> Bool {
        source != prismSeekSource && source != adminRemoteSeekSource && !source.hasPrefix("queued")
    }

    /// The seek source for an administrator's remote seek, which concerns
    /// this server's session and isn't the group's.
    nonisolated static let adminRemoteSeekSource = "adminRemoteCommand"

    var prismSnapshot: PrismPlayerSnapshot {
        PrismPlayerSnapshot(
            title: PrismCenter.shared.groupTitle(forContentId: currentWatchDetail?.contentId),
            position: currentTime,
            isPlaying: isPlaying,
            isReady: prismIsReady,
            // A seek still landing, or a quality change reloading, counts as
            // busy: the frozen position would otherwise read as drift and
            // send another seek over the one in flight. Lucid's own seek
            // counts as long as it runs, after the model stops waiting on it.
            isBuffering: isBuffering || isLoading || seekTargetTime != nil || isQualitySwitching
                || vividPlaybackController.isSeeking,
            // A held 2x is temporary and never the group's speed.
            rate: isHoldFastForwarding ? prismEffectivePlaybackSpeed : Double(vividPlaybackController.requestedRate),
            canNudgeRate: prismCanNudgeRate,
            needsRenewal: prismNeedsRenewal,
            isLocallyHeld: vividPlaybackController.isLocallyHeld
        )
    }

    /// Stopped on the Retry screen with something to load again: an error
    /// such as a server session that ended while the group was paused.
    var prismNeedsRenewal: Bool {
        !isDisposed && error != nil && !isLoading && lastLoadRequest != nil
    }

    /// The loaded item has started and can take seeks, play and pause.
    private var prismIsReady: Bool {
        // The end of the file still counts: a group seek back from there
        // has to reach this player.
        !isDisposed && activeVividLoadEpoch != nil
            && startedVividLoadEpoch == activeVividLoadEpoch
            && error == nil && !isNextUpTransitioning
    }

    /// A small speed change is only made where it can't be heard as a
    /// dropout: not over an AirPlay hand-off, and not while compressed
    /// audio passes through, which a speed change would interrupt.
    private var prismCanNudgeRate: Bool {
        !vividPlaybackController.isAirPlayHandOffEngaged
            && !prismAudioMayPassThrough
            && !isHoldFastForwarding
    }

    /// AC-3 and E-AC-3 are the tracks Lucid can pass through compressed at
    /// 1x; leaving 1x swaps the audio output, which is heard. Read from the
    /// engine's published tracks, as the adapter's own check isn't public.
    private var prismAudioMayPassThrough: Bool {
        let engine = vividPlaybackController.engine
        let codec = engine.audioTracks.first { $0.id == engine.activeAudioTrackIndex }?.codec ?? ""
        return ["ac3", "eac3"].contains(codec)
    }

    func prismApply(_ command: PrismPlayerCommand) {
        // The group's state is for its title, which loads over an intro.
        guard !isDisposed, !isPlayingCinemaIntro else { return }
        switch command {
        case .play:
            noteViewer()
            guard !hasReachedEndOfFile else { return }
            // The group's Play is never the viewer's: refused while playback
            // is held for a call or lost headphones, and the hold stays.
            vividPlaybackController.play(origin: .automatic)
        case .pause:
            noteViewer()
            vividPlaybackController.pause()
        case .seek(let target):
            // `commitSeek` also clears the end of the file.
            commitSeek(to: target, source: Self.prismSeekSource)
        case .setRate(let rate):
            guard rate.isFinite, rate > 0, !isHoldFastForwarding else { return }
            vividPlaybackController.setSpeed(rate)
        case .renew(let position):
            prismRenew(at: position)
        }
    }

    /// Loads the title again as a fresh session at the group's position, as
    /// Retry would, so a player the server stopped (Silo ending a session
    /// after its paused timeout, say) catches up when the group plays. While
    /// playback is held it opens paused, like every load the group causes.
    func prismRenew(at position: Double) {
        guard prismNeedsRenewal, let last = lastLoadRequest, position.isFinite else { return }
        var request = last
        if hasStartedPlayback {
            request = last.resumingInPlace()
            request.preferredAudioTrackIndex = resolvedAudioTrackIndexForResume()
        }
        // The group's position is the start now.
        request.startIntent = nil
        // A group's title never moves to a downloaded copy.
        request.downloadStandIn = nil
        beginFreshLoad(
            request: request,
            progressPosition: currentTime,
            resumePositionOverride: max(0, position),
            allowNearEndResume: true,
            startOrigin: .automatic
        )
    }

    /// Reports something the viewer did. Does nothing without a session. A
    /// Play that was refused because playback is held isn't sent: the
    /// coordinator drops a Play from a player that is still held.
    func prismNote(_ intent: PrismLocalIntent) {
        guard PrismCenter.shared.coordinator != nil, !isPlayingCinemaIntro else { return }
        PrismCenter.shared.localIntent(intent, from: self)
    }

    /// The picker pins a specific cut. Decline a version change before
    /// Prism publishes the choice or tears down the current stream.
    func canSwitchPrismVersion(for id: String) -> Bool {
        !isDisposed && lastLoadRequest?.movieLimit?.contentId != id
    }

    /// A group join can pin a cut without going through the version menu.
    func acceptsPrismFile(contentId: String, fileId: Int?) -> Bool {
        guard let limit = cinemaIntroQueue?.feature.movieLimit ?? lastLoadRequest?.movieLimit, limit.contentId == contentId else { return true }
        return fileId == nil || fileId == limit.fileId
    }

    /// Loads an item for the group: the group's title found on this server,
    /// or another version of it. `position` nil resumes as Play would. The
    /// load is the group's, not a start the viewer made here, so it opens
    /// paused while playback is held.
    func prismLoad(contentId: String, fileId: Int?, position: Double?) {
        guard !isDisposed, acceptsPrismFile(contentId: contentId, fileId: fileId) else { return }
        // The group owns this start even if it chose the same title as
        // a local queue entry that has yet to reach its first picture.
        finishQueuedStart(started: false)
        failedQueueEntry = nil
        startedFromQueue = false
        let sameItem = lastLoadRequest?.contentId == contentId
        let limit = cinemaIntroQueue?.feature.movieLimit ?? lastLoadRequest?.movieLimit
        let featureLimit = limit?.contentId == contentId ? limit : nil
        var request = LoadRequest(
            contentId: contentId,
            preferredFileId: fileId ?? featureLimit?.fileId,
            preferredAudioTrackIndex: sameItem ? resolvedAudioTrackIndexForResume() : nil,
            preferredSubtitleTrackIndex: sameItem ? resolvedSubtitleTrackIndexForResume() : nil,
            preferredSidecarSubtitleTrackId: sameItem ? resolvedSidecarSubtitleTrackIdForResume() : nil,
            // Without the group's position a new title starts from the
            // beginning, never from this viewer's own resume point.
            startFromBeginning: position == nil && !sameItem
        )
        request.movieLimit = featureLimit
        if sameItem {
            // The tracks above are the playing file's, not the one asked for.
            request.trackSourceFileId = lastLoadRequest?.trackSourceFileId ?? lastLoadRequest?.preferredFileId
            request.cardPosition = lastLoadRequest?.cardPosition
            request.edition = lastLoadRequest?.edition
            // Another version of the same title keeps this viewing's quality
            // and cap, and an automatic subtitle stays automatic, as a
            // quality change does.
            request.preferredQualityOverride = activeQualityId
            request.carriedBandwidthCap = activeBandwidthCap
            request.keepsAutomaticSubtitles = !hasExplicitSubtitleChoice
        }
        if !sameItem {
            applyArtworkURLHints(posterURL: nil, backdropURL: nil)
            // The group moving on finishes one of the sleep timer's episodes.
            // On its last one the group's move leaves the timer alone, as it
            // does End of Episode.
            if sleepTimer.remainingEpisodes > 1 { sleepTimerItemEnded() }
        }
        beginFreshLoad(
            request: request,
            progressPosition: sameItem ? currentTime : completionProgressPositionForCurrentItem(),
            finalizeCurrentSession: true,
            resumePositionOverride: position,
            allowNearEndResume: true,
            startOrigin: .automatic
        )
    }

    /// True while the player is on screen, so a Prism message can be a
    /// notice in it instead of an alert over the app.
    var prismShowsNotices: Bool {
        #if os(iOS)
        isPlayerPresentationVisible
        #else
        !isDisposed
        #endif
    }

    /// The session ended: the viewer's own speed comes back, and Still
    /// Watching starts its count again, as people were watching together.
    func prismSessionEnded() {
        noteViewer()
        guard prismGroupRate != nil else { return }
        prismGroupRate = nil
        guard !isDisposed, !isHoldFastForwarding else { return }
        vividPlaybackController.setSpeed(prismEffectivePlaybackSpeed)
    }

    /// The speed playback runs at: the group's during a session, otherwise
    /// the transferred speed if present, then one picked while the title
    /// loads, then the series' own, then the viewer's saved speed.
    var prismEffectivePlaybackSpeed: Double {
        prismGroupRate ?? handoffSpeed ?? speedPickedWhileLoading ?? seriesSpeed?.rate ?? settings.playbackSpeed
    }
}
