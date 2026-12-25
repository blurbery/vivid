import Foundation
import OSLog

/// Watch progress: the ten-second report while playing, the immediate flush
/// when the app leaves the foreground or playback fails, and a download's
/// offline queue.
extension PlayerViewModel {
    /// Reports the position every ten seconds until cancelled. Started at the
    /// load's startup milestone (and, for Silo, once its plan has committed).
    /// A download records into its offline queue instead. A lost session is
    /// renewed, one Silo ended for good leaves playback, and a successful
    /// report gives a changed bearer to the engine.
    func startProgressReporting() {
        progressTask?.cancel()
        guard !suppressHandoffProgress else { return }
        progressTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled, let self else { return }
                // The player's one slow timer, so it also checks the
                // device's heat. A transcode it asks for starts a new load,
                // which cancels this task.
                self.respondToDeviceHeat()
                guard !Task.isCancelled else { return }
                if let offline = self.offlinePlaybackContext {
                    self.recordOfflineProgress(context: offline)
                    continue
                }
                guard !self.suppressHandoffProgress else { continue }
                let reportedSessionId = self.activePlaybackSessionId
                let (position, play, sentAt) = (self.currentTime, self.editionPlay, ContinuousClock.now)
                let result = await self.sessionBridge.reportProgress(
                    position: position,
                    isPaused: !self.isPlaying,
                    eligible: self.progressIsEligible(at: position),
                    completedContentId: self.completedPlaybackContentId,
                    skipsConfirmedCompletion: true
                )
                if result == .success {
                    if let play { self.editionMemory.notePlace(position, for: play, sentAt: sentAt) }
                    self.notePlaceSaved(position)
                }
                if result == .missingSession {
                    _ = self.attemptStaleSessionRenewal(reason: "progress", observedPosition: self.currentTime)
                } else if case .sessionEnded(let end) = result {
                    // Silo ended it for good: leave instead of reporting into
                    // a session that takes nothing more. An answer about a
                    // session already replaced leaves the reports running.
                    guard !Task.isCancelled else { return }
                    if self.leaveServerEndedSession(end, source: "progress", expectedSessionId: reportedSessionId) {
                        return
                    }
                } else {
                    await self.updateProtocolV3AuthenticationAfterProgress(result)
                }
            }
        }
    }

    /// Best-effort write of the current resume point outside the ten-second
    /// cadence, for when the app leaves the foreground or playback fails and
    /// the next tick may never run. Doesn't stop the session: Picture in
    /// Picture and background audio carry on.
    func flushPlaybackProgressNow(reason: String) {
        guard !isDisposed, !suppressHandoffProgress else { return }
        if let offline = offlinePlaybackContext {
            recordOfflineProgress(context: offline)
            return
        }
        guard activePlaybackSessionId != nil else { return }
        let position = currentTime
        guard position.isFinite, position >= 0 else { return }
        let isPaused = !isPlaying
        let eligible = progressIsEligible(at: position)
        let completedContentId = completedPlaybackContentId
        Self.logger.debug("Flushing playback progress (\(reason, privacy: .public))")
        let sentAt = ContinuousClock.now
        Task { [weak self, sessionBridge, editionMemory, editionPlay] in
            let result = await sessionBridge.reportProgress(
                position: position, isPaused: isPaused, eligible: eligible, completedContentId: completedContentId
            )
            guard result == .success else { return }
            if let editionPlay { editionMemory.notePlace(position, for: editionPlay, sentAt: sentAt) }
            self?.notePlaceSaved(position)
        }
    }

    // MARK: Left paused

    /// Whether `position` is where the title was left paused when Vivid went
    /// off screen, and is already saved. Another device may have carried on
    /// since, so it isn't saved again, by the timer or on closing, until the
    /// viewer plays or seeks here. The session is still kept alive.
    func isLeftPaused(at position: Double) -> Bool {
        guard leftScreenSinceMoving, !isPlaying, let savedPausedPlace else { return false }
        // Coming back redraws the paused frame, which can shift the clock a
        // little. A real seek clears the place instead (`commitSeek`).
        return abs(position - savedPausedPlace) < 1
    }

    /// Notes a position that was saved, if the player is paused there.
    private func notePlaceSaved(_ position: Double) {
        guard !isPlaying, abs(position - currentTime) < 1 else { return }
        savedPausedPlace = position
    }

    /// The viewer played or seeked, or another item is loading: whatever the
    /// position is from here, it's this device's to save.
    func forgetPausedPlace() {
        savedPausedPlace = nil
        leftScreenSinceMoving = isInBackground()
    }

    /// Queues one progress sample for a download's next sync. `position`
    /// lets the final writes (natural end, closing the player) save the end
    /// state rather than the last tick, and `markCompleted` marks it watched
    /// on a natural end even when the file's duration never resolved.
    /// Nothing is saved before the item's first picture unless it's watched,
    /// nor a position that would only cost another cut its own, nor one left
    /// paused again: its new date would beat a later place from elsewhere.
    func recordOfflineProgress(
        context: OfflinePlaybackContext,
        position: Double? = nil,
        markCompleted: Bool = false
    ) {
        let watched = markCompleted || completedPlaybackContentId != nil
        let position = position ?? currentTime
        guard (hasStartedPlayback && mayReplaceSavedPlace(at: position) && !isLeftPaused(at: position))
                || watched else { return }
        guard position.isFinite, position >= 0 else { return }
        notePlaceSaved(position)
        if let editionPlay { editionMemory.notePlace(position, for: editionPlay, isFinished: watched) }
        let duration = duration.isFinite && duration > 0 ? duration : 0
        #if DEBUG
        if let testRecorder {
            testRecorder.record(.offlineProgress(position: position, completed: watched))
            return
        }
        #endif
        DownloadManager.shared.recordOfflineProgress(
            mediaItemId: context.mediaItemId,
            position: position,
            duration: duration,
            completed: watched,
            scope: context.scope
        )
    }

    /// Tells the downloads store which download this player has open, so a
    /// monitoring rule that deletes watched episodes leaves it alone until
    /// the player moves on or closes.
    func holdOfflinePlayback(downloadId: String) {
        DownloadManager.shared.holdForPlayback(downloadId: downloadId, owner: ObjectIdentifier(self))
    }

    func releaseOfflinePlaybackHold() {
        DownloadManager.shared.releasePlaybackHold(owner: ObjectIdentifier(self))
    }
}
