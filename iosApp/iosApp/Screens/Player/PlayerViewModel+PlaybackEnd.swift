import Foundation
import OSLog

/// The end of an item. An end of stream completes the item and opens Next Up
/// only when its timing confirms it; any other end is recovered as a failure
/// of the current item.
extension PlayerViewModel {
    static let prematureSourceEndMessage = "The media stream ended before playback completion could be confirmed."

    /// Hides Next Up for a failure, without changing the viewer's autoplay
    /// choice.
    func suppressNextUpForPlaybackFailure() {
        cancelNextUpCountdown()
        showNextUpScreen = false
        nextUpScreenVideoEnded = false
    }

    /// Handles the engine's end of stream.
    ///
    /// A confirmed end (finite source timing within eight seconds of the
    /// duration, `PlayerNextUpCompletionPolicy`) runs once per load: pause on
    /// the last frame, show the controls, complete the item and start the
    /// Next Up postroll. Anything earlier never completes the item or writes
    /// watched state. It first tries reopening the same route, and otherwise
    /// takes the current item's failure path, which ends at Retry. While a
    /// load or replan owns failures, the end is held for it instead.
    func handleEndOfFile() {
        guard !hasReachedEndOfFile else { return }
        // An intro's end, wherever its timing puts it, only moves on: it
        // completes nothing, opens no Next Up and isn't the item the Sleep
        // Timer waits for. Nobody asked for what follows, so it loads paused
        // during a playback hold.
        if isPlayingCinemaIntro, cinemaIntroQueue != nil {
            hasReachedEndOfFile = true
            leaveCinemaIntro(startOrigin: .automatic)
            return
        }
        let observedPosition = currentTime
        let safeDuration = duration
        guard PlayerNextUpCompletionPolicy.isConfirmedEnd(currentTime: observedPosition, duration: safeDuration) else {
            Self.logger.warning(
                "Unexpected source end at \(observedPosition, privacy: .public)/\(safeDuration, privacy: .public); recovering current item"
            )
            #if os(iOS) || os(tvOS)
            DiagTrace.breadcrumb(
                .essential, level: .warning, category: .playback, tag: "Player",
                message: "unexpected end of stream",
                attrs: [
                    "reason": .string("premature_source_end"),
                    "position_ms": .int(PlaybackSessionBridge.diagnosticsPositionMilliseconds(observedPosition)),
                ]
            )
            #endif
            suppressNextUpForPlaybackFailure()
            if freshLoadOwnsFailureHandling || protocolV3ReplanTask != nil
                || (activePreparedProtocolV3 != nil && committedProtocolV3LoadEpoch == nil) {
                // An end doesn't throw from the load, so hold it until the
                // owning load settles rather than dropping it.
                pendingUnexpectedEndEpoch = activeVividLoadEpoch
                return
            }
            if attemptPrematureEndReload() { return }
            handleVividFailure(PlaybackErrorInfo(kind: .softwarePipelineFailed, message: Self.prematureSourceEndMessage))
            return
        }
        // No more time reports arrive to end a replay near the end.
        endReplaySubtitles(restoringSelection: true, reason: "ended")
        hasReachedEndOfFile = true

        #if os(iOS) || os(tvOS)
        DiagTrace.breadcrumb(
            .essential,
            level: .info,
            category: .playback,
            tag: "Player",
            message: "playback reached end of stream",
            attrs: [
                "reason": .string("natural_end"),
                "play_method": .string(activeRouteLabel),
                "position_ms": .int(PlaybackSessionBridge.diagnosticsPositionMilliseconds(observedPosition)),
            ]
        )
        #endif

        hideControlsTask?.cancel()
        hideControlsTask = nil
        vividPlaybackController.pause()
        if duration.isFinite, duration > 0 {
            currentTime = duration
        }
        isLoading = false
        isBuffering = false
        isLoadingSubtitles = false
        bufferingProgress = nil
        isPlaying = false
        setControlsVisible(true, cause: .playbackEnded)
        #if os(tvOS)
        withdrawNowPlayingAtEnd()
        #else
        nowPlaying.update(
            title: title,
            duration: duration,
            position: currentTime,
            isPlaying: false,
            playbackRate: prismEffectivePlaybackSpeed
        )
        #endif

        updatePlaybackCompletion(at: currentTime, endedNaturally: true)
        // The sleep timer was waiting for this end, so Next Up shows without
        // counting down to the next episode.
        let sleepTimerStopped = sleepTimerItemEnded()
        if sleepTimerStopped {
            nextUpAutoplayCancelled = true
            // End of Episode, or the last of a count, stops here, and the
            // group's next episode mustn't load on this device either.
            PrismCenter.shared.sleepTimerStopped(self)
        }
        // In the preview the channel's next title simply follows.
        if let programme, programme.isPreview {
            programme.playerReachedEnd(sleepTimerStopped: sleepTimerStopped)
            return
        }
        beginNextUpPostroll(videoEnded: true)
    }

    /// Recovers an early end held while a load or replan owned failures, once
    /// that owner has settled. Dropped when another load has replaced the one
    /// it belonged to. Every load, replan and reopen calls this as it ends,
    /// so it is also where a media services reset that arrived during one is
    /// answered (`+MediaServicesReset`).
    func recoverPendingUnexpectedEnd() {
        defer { checkDeferredOutputRoute() }
        // The owner that has just settled may have left its load on an
        // engine a media services reset killed. That load's new engine comes
        // first, and an early end held meanwhile was the dead engine's.
        let previousEpoch = activeVividLoadEpoch
        if rebuildAfterMediaServicesResetIfNeeded()
            || (mediaServicesRebuildPending && vividPlaybackController.activeLoadPredatesMediaServicesReset) {
            if pendingUnexpectedEndEpoch == previousEpoch { pendingUnexpectedEndEpoch = nil }
            return
        }
        guard let epoch = pendingUnexpectedEndEpoch else { return }
        guard !isDisposed, epoch == activeVividLoadEpoch else {
            pendingUnexpectedEndEpoch = nil
            return
        }
        guard !freshLoadOwnsFailureHandling, protocolV3ReplanTask == nil else { return }
        pendingUnexpectedEndEpoch = nil
        if attemptPrematureEndReload() { return }
        handlePlaybackError(Self.prematureSourceEndMessage)
    }

    /// A stream that ends early has usually lost its connection, and the
    /// engine's own reconnect is refused once the bearer it opened with has
    /// expired (it can't swap headers on a live reader). Reopen the same route
    /// at the current position with current credentials before asking the
    /// server to adapt, which can fail outright when no remux route exists.
    ///
    /// Server HLS reopens too: Lucid reads it itself, so a stream that
    /// stopped on a lost segment reaches the position again segment by
    /// segment. Emby, Jellyfin and other streams opened straight from a URL
    /// have no route to adapt, so they reopen the same stream
    /// (`beginDirectStreamReopen`).
    private func attemptPrematureEndReload() -> Bool {
        guard vividPlaybackController.activeSpec != nil else { return false }
        // On Silo's direct path an early end is a lost path: the caller's
        // replan moves the title to the regular one instead of reopening.
        guard activePreparedProtocolV3?.directGateway == nil else { return false }
        #if DEBUG
        testRecorder?.record(.sameRouteReopenRequest)
        #endif
        guard activePreparedProtocolV3 != nil else {
            return beginDirectStreamReopen(.prematureEnd)
        }
        return beginProtocolV3SameRouteReload(
            fallbackClassification: PlaybackErrorKind.softwarePipelineFailed.rawValue,
            fallbackMessage: Self.prematureSourceEndMessage,
            prematureSourceEnd: true
        )
    }
}
