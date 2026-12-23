// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import UIKit
import OSLog

/// Getting the player back after the system's media services restart.
///
/// `AVAudioSession.mediaServicesWereResetNotification` means every
/// AVFoundation object is dead, Lucid's audio output and its passthrough
/// `AVPlayer` among them. `VividPlaybackHold` holds playback and pauses
/// first. This then opens what was open again on a new engine, where the
/// player was and with the viewer's tracks, as the reopens in `+Recovery` and
/// `+StreamReopen` do. The load is nobody's Play, so the hold opens it
/// paused, and only the viewer's own Play resumes.
///
/// Every source is rebuilt: a Silo plan (the committed plan again, with the
/// credential the account holds now), an Emby, Jellyfin or other URL stream
/// (the same URL, headers and server session) and a download. Silo starts
/// a progressive remux at the playback position. A seek outside the
/// current stream needs a new plan even for server HLS.
///
/// It defers rather than fights. While a fresh load, replan or reopen is in
/// flight the question waits for it to end (`recoverPendingUnexpectedEnd`),
/// and its load is rebuilt only if its engine began before the reset. A
/// newer load cancels a rebuild through the stream generation and owns the
/// outcome. A title at its end is left showing its end, and gets its new
/// engine when the viewer seeks back into it (`commitSeek`). An engaged
/// AirPlay hand-off ends as a failed receiver does, so Lucid takes the title
/// back. A rebuild that fails takes the ordinary failure path
/// (`handlePlaybackError`), with the position kept for Retry.
extension PlayerViewModel {
    /// What a load was opened with, kept so the same source can be opened
    /// again on a new engine.
    struct OpenedSource {
        let epoch: VividPlaybackController.LoadEpoch
        let prepared: PreparedPlayback
        let streamRequest: StreamRequest
        // Stored subtitles announced after the plan arrived. Keep the
        // inventory entries, never the headers that were used to fetch them.
        var addedSubtitles: [PlaybackV3SubtitleInventoryItem] = []
        var restoringSubtitles = false
        var waitingForResetTranslation = false
        var deferredSeek: (position: Double, requiresReplan: Bool)?

        /// Whether `other` is the same file of the same item, which is what
        /// makes a track id kept from this source name the same track there.
        func isSameFile(as other: PreparedPlayback) -> Bool {
            prepared.watchDetail.contentId == other.watchDetail.contentId
                && prepared.selectedVersion.fileId == other.selectedVersion.fileId
        }
    }

    /// The seek a reset rebuild owns while its task runs.
    struct ResetRebuildSeek {
        /// The stream generation of the rebuild it belongs to.
        let generation: UInt64
        /// The latest seek target accepted, nil when no seek was made.
        var target: Double?
        /// A plan in flight owns even seeks local to the outgoing window.
        var awaitingReplan = false
    }

    private enum MediaServicesRebuildError: Error {
        /// The title reached its end while the rebuild waited.
        case titleEnded
    }

    /// The controller's news of a reset. The app's hold is already in place
    /// and this player paused.
    func mediaServicesWereReset() {
        guard !isDisposed else { return }
        mediaServicesRebuildPending = true
        mediaServicesResetSessionID = PlaybackSessionRecorder.shared.sessionID
        if !rebuildAfterMediaServicesResetIfNeeded(), mediaServicesRebuildPending {
            PlaybackSessionRecorder.shared.mediaServicesRebuild("deferred", sessionID: mediaServicesResetSessionID)
        }
    }

    /// Opens the active load again on a new engine when a media services
    /// reset killed the one it has. Called when a reset arrives, when a
    /// load, replan or reopen ends, when an AirPlay hand-off ends and when
    /// the viewer seeks.
    ///
    /// False when nothing started: no reset is waiting for an answer,
    /// something else owns the load for now, the title is at its end, or
    /// the load doesn't need it. True once a rebuild has taken charge of the
    /// outcome. Each reset starts at most one rebuild; one that arrives
    /// during a rebuild is answered when that rebuild ends.
    @discardableResult
    func rebuildAfterMediaServicesResetIfNeeded(seekRequiresReplan: Bool? = nil) -> Bool {
        guard mediaServicesRebuildPending, !isDisposed else { return false }
        let controller: VividPlaybackController = vividPlaybackController
        let sessionID = mediaServicesResetSessionID
        let recorder = PlaybackSessionRecorder.shared
        // Keep the sender's epoch and progress suppression intact until the
        // receiver accepts or cancels the transfer.
        var publication = DeviceHandoff.shared.pendingPublication(for: self)
        #if DEBUG
        publication = debugResetPublication ?? publication
        #endif
        if let publication, let epoch = activeVividLoadEpoch {
            Task { @MainActor [weak self] in
                _ = await publication.result
                guard let self, !self.isDisposed, !self.handoffRetired,
                      self.activeVividLoadEpoch == epoch, self.mediaServicesRebuildPending else { return }
                self.rebuildAfterMediaServicesResetIfNeeded()
            }
            return false
        }
        // A fresh load retires its outgoing epoch before it disposes the
        // receiver. Recovery must never start the new item at the old time.
        guard !freshLoadOwnsFailureHandling, protocolV3ReplanTask == nil,
              staleSessionRecoveryTask == nil else { return false }
        #if os(iOS)
        if controller.isAirPlayHandOffEngaged, let epoch = activeVividLoadEpoch,
           controller.activeLoadEpoch == epoch, openedSource?.epoch == epoch {
            // Ending a committed receiver requests a fresh local load.
            // Leave Next Up alone until a seek supplies the new position.
            guard !hasReachedEndOfFile else { return false }
            controller.airPlayReceiverLostToMediaServicesReset(
                at: currentTime.isFinite ? max(0, currentTime) : 0
            )
            // The hand-off's own callbacks may already have taken over.
            if freshLoadOwnsFailureHandling || !mediaServicesRebuildPending { return true }
        }
        #endif
        // Nothing to rebuild: no load (the Retry screen, a player between
        // titles), an engine built since the reset, a session torn down in
        // the background (Play restores that one), or a player on its way out.
        guard !controller.isAirPlayHandOffEngaged, controller.activeLoadPredatesMediaServicesReset,
              error == nil, !handoffRetired,
              let epoch = activeVividLoadEpoch, controller.activeLoadEpoch == epoch,
              let source = openedSource, source.epoch == epoch,
              source.prepared.protocolV3 == nil || committedProtocolV3LoadEpoch == epoch else {
            mediaServicesRebuildPending = false
            recorder.mediaServicesRebuild("not_needed", sessionID: sessionID)
            return false
        }
        // The end of the item stays as it is: a load there would end again
        // at once and run the end of the item twice.
        guard !hasReachedEndOfFile else { return false }
        #if os(iOS)
        // SwiftUI can mount the restored cover just before attaching its
        // surface. Once visible, the engine's normal attachment wait applies.
        guard !closedForPictureInPictureStart,
              isPlayerPresentationVisible || controller.engine.surface.window != nil else {
            // Take ownership of the seek now. Only the latest one belongs
            // to the rebuild, and only while this epoch is still active.
            guard let seekRequiresReplan else { return false }
            openedSource?.deferredSeek = (currentTime, seekRequiresReplan)
            return true
        }
        #endif
        mediaServicesRebuildPending = false
        resetRebuildInFlight = true

        if let seek = source.deferredSeek, seekRequiresReplan == nil { currentTime = seek.position }
        let carriesSeek = seekRequiresReplan != nil || source.deferredSeek != nil
        let needsReplan = seekRequiresReplan ?? source.deferredSeek?.requiresReplan ?? false
        openedSource?.deferredSeek = nil
        let startPosition = currentTime.isFinite ? max(0, currentTime) : 0
        if hasStartedPlayback || startPosition > 0 {
            lastLoadRequest?.startFromBeginning = false
            lastLoadRequest?.resumePosition = startPosition
            lastLoadRequest?.allowsNearEndResume = true
        }
        // A progressive remux reopens at its origin. An explicit seek
        // outside the timeline needs a new plan even for server HLS.
        // The replacement load inherits the viewer's play or pause.
        if let plan = source.prepared.protocolV3, let opened = controller.activeSpec,
           needsReplan || !Self.sameRouteReopenResumesInPlace(
               opened.timeline, at: startPosition, serverHLS: opened.options.nativeRemoteHLS
           ) {
            guard plan.serverFeatures.contains(PlaybackProtocolV3.seekReanchorFeature),
                  attemptProtocolV3Replan(
                      position: startPosition,
                      classification: "seek_reanchor",
                      message: "Reanchor the active stream at the playback position.",
                      operation: PlaybackProtocolV3.ReplanOperation.seekReanchor,
                      resetSource: source,
                      onCommitted: { [weak self] in
                          guard let self, !self.isDisposed else { return }
                          recorder.mediaServicesRebuild("reanchored", sessionID: sessionID)
                      }
                  ) else {
                // Reopening this URL would restart at the stream origin.
                // Ask for a fresh session with the current file and picks.
                guard let lastLoadRequest else {
                    resetRebuildInFlight = false
                    finalizeTerminalPlaybackError(Self.prematureSourceEndMessage)
                    return true
                }
                var request = lastLoadRequest.copyForRecovery(
                    preferredFileId: source.prepared.selectedVersion.fileId,
                    preferredAudioTrackIndex: resolvedAudioTrackIndexForResume(),
                    preferredSubtitleTrackIndex: resolvedSubtitleTrackIndexForResume(),
                    preferredSidecarSubtitleTrackId: resolvedSidecarSubtitleTrackIdForResume(),
                    offlineDownloadId: nil,
                    serverSubtitlesDisabled: hasDisabledServerSubtitlesForResume
                )
                request.keepsAutomaticSubtitles = !hasExplicitSubtitleChoice
                beginFreshLoad(
                    request: request, progressPosition: nil, resumePositionOverride: startPosition,
                    allowNearEndResume: true, origin: .recovery, startOrigin: .automatic, resetSource: source
                )
                return true
            }
            Self.logger.warning(
                "Media services reset position=\(startPosition, privacy: .public) outcome=reanchor reason=source_restarts_at_origin"
            )
            recorder.mediaServicesRebuild("reanchor_requested", sessionID: sessionID)
            return true
        }

        if needsReplan {
            resetRebuildInFlight = false
            replanOrReloadForSeek(to: startPosition)
            return true
        }

        progressTask?.cancel()
        progressTask = nil
        showRecoveryLoading()
        let generation = streamLoadGeneration
        // From here the seek this rebuild was given, and any made while it
        // runs, is kept apart from the dead engine's clock.
        resetRebuildSeek = ResetRebuildSeek(generation: generation, target: carriesSeek ? startPosition : nil)
        // Failures of the rebuilt load belong to this task, as with the
        // reopens (`handleVividFailure` checks this). The dead engine's own
        // are dropped with it.
        authenticationReloadGeneration = generation
        Self.logger.warning("Media services reset position=\(startPosition, privacy: .public) outcome=rebuild")
        recorder.mediaServicesRebuild("started", sessionID: sessionID)

        protocolV3ReplanTask = Task { @MainActor [weak self] in
            guard let self, !self.isDisposed else { return }
            var position = startPosition
            // Where the rebuild goes if it doesn't open: nil means it did,
            // was cancelled or was put off.
            var failure: PlaybackErrorInfo?
            defer {
                defer { self.recoverPendingUnexpectedEnd() }
                // Read before it is given up below: the latest seek accepted
                // while this rebuild ran. The queued reanchor alone isn't
                // enough, as a load that fails after disposing its engine
                // has already cleared it.
                let latestSeekTarget = self.resetRebuildSeek?.generation == generation
                    ? self.resetRebuildSeek?.target : nil
                if self.resetRebuildSeek?.generation == generation { self.resetRebuildSeek = nil }
                if self.authenticationReloadGeneration == generation {
                    self.authenticationReloadGeneration = nil
                }
                // Once the generation has moved on, a newer load owns the
                // task handle, the queues and the position.
                if !self.isDisposed, generation == self.streamLoadGeneration {
                    self.protocolV3ReplanTask = nil
                    if let failure {
                        // The failed load reported no position worth
                        // keeping, so Retry, the final progress report and
                        // a hand-off all see where playback was, or the
                        // latest seek target the rebuild was given or queued.
                        if self.seekTargetTime == nil {
                            self.currentTime = latestSeekTarget
                                ?? self.pendingProtocolV3SeekReanchorPosition ?? position
                        }
                        self.handlePlaybackError(failure.message, failure: failure)
                    } else {
                        self.drainQueuedProtocolV3Work(
                            seekSource: "queuedMediaServicesRebuildSeek",
                            canIssue: self.isVividLoadEstablished
                        )
                    }
                }
            }

            do {
                try await self.reopenAfterMediaServicesReset(source, at: &position, generation: generation)
                // An early end the dead engine reported meanwhile went with it.
                if self.pendingUnexpectedEndEpoch == source.epoch {
                    self.pendingUnexpectedEndEpoch = nil
                }
                Self.logger.info("Media services reset outcome=rebuilt")
                recorder.mediaServicesRebuild("rebuilt", sessionID: sessionID)
            } catch MediaServicesRebuildError.titleEnded {
                // The end of the item cleared the spinner and paused. The
                // question waits for the viewer to seek back.
                self.mediaServicesRebuildPending = true
                if self.startedVividLoadEpoch == source.epoch, self.activeVividLoadEpoch == source.epoch {
                    self.startProgressReporting()
                }
                Self.logger.info("Media services reset outcome=deferred reason=title_ended")
                recorder.mediaServicesRebuild("deferred", sessionID: sessionID)
            } catch is CancellationError {
                // An abandoned open with no successor still needs Retry.
                if !self.isDisposed, self.streamLoadGeneration == generation {
                    failure = VividAuthenticationRecoveryPolicy.finalFailure(CancellationError())
                }
                Self.logger.info("Media services reset outcome=cancelled")
                recorder.mediaServicesRebuild("cancelled", sessionID: sessionID)
            } catch {
                failure = VividAuthenticationRecoveryPolicy.finalFailure(error)
                Self.logger.error(
                    "Media services reset outcome=failed kind=\(failure?.kind.rawValue ?? "", privacy: .public) code=\(failure?.underlyingCode ?? 0, privacy: .public)"
                )
                recorder.mediaServicesRebuild("failed", sessionID: sessionID)
            }
        }
        return true
    }

    /// Where a load that replaces a dead engine opens for a seek target
    /// accepted meanwhile. A target the stream can reach, or one for a
    /// source with no seek window to respect, is where it opens. A target
    /// outside the stream would clamp to the stream's origin if opened
    /// there, so nil is returned for the load to keep the position it had,
    /// and the target is queued as a reanchor, sent once the new engine has
    /// opened. That seek's own task is dropped: its answer would come from
    /// the dead engine for a load this one replaces.
    func positionForRebuild(seekTarget: Double, timeline: PlaybackTimelineMapper?, isProtocolV3: Bool) -> Double? {
        let latest = max(0, seekTarget)
        if let timeline, case .local = timeline.seekDisposition(forSourceTime: latest) {
            // The latest seek wins over a reanchor an earlier one queued.
            pendingProtocolV3SeekReanchorPosition = nil
            return latest
        }
        if timeline == nil || !isProtocolV3 { return latest }
        seekReplanTask?.cancel()
        seekReplanTask = nil
        pendingProtocolV3SeekReanchorPosition = latest
        return nil
    }

    /// The body of a rebuild, run inside its task. `position` ends as the
    /// source position the load was opened at. Throws `CancellationError`
    /// once a newer load has made it pointless.
    private func reopenAfterMediaServicesReset(
        _ source: OpenedSource,
        at position: inout Double,
        generation: UInt64
    ) async throws {
        var prepared = source.prepared
        var request = source.streamRequest
        // A Silo plan that takes refreshed headers opens with the credential
        // the account holds now, which may have been renewed since the load.
        // The bridge and the token store answer; no server is asked. Any
        // other source opens exactly as it did.
        if let plan = prepared.protocolV3, plan.reopensWithFreshHeaders {
            guard activePlaybackSessionId == prepared.session.sessionId,
                  activePreparedProtocolV3?.plan.planId == plan.plan.planId else { throw CancellationError() }
            var committed = await sessionBridge.committedProtocolV3Session(
                planId: plan.plan.planId, sessionId: prepared.session.sessionId
            )
            #if DEBUG
            committed = debugResetCommittedSession ?? committed
            #endif
            try requireCurrentStreamLoad(generation)
            guard let session = committed else { throw CancellationError() }
            guard let fresh = await refreshedStreamRequest(for: session, plan: plan) else {
                throw VividLoadSpec.ValidationError.invalidStreamURL(session.streamUrl)
            }
            prepared = PreparedPlayback(
                watchDetail: prepared.watchDetail,
                selectedVersion: prepared.selectedVersion,
                session: session,
                activeQualityId: activeQualityId,
                bandwidthCap: activeBandwidthCap,
                protocolV3: plan
            )
            request = fresh
        }
        try requireCurrentStreamLoad(generation)
        guard activeVividLoadEpoch == source.epoch else { throw CancellationError() }
        // The dead engine can still report the end of the item.
        guard !hasReachedEndOfFile else { throw MediaServicesRebuildError.titleEnded }

        // Read again at the last moment, from the player and never from the
        // dead engine: a seek made meanwhile has already moved it, and the
        // latest one accepted is kept apart from that engine's clock, whose
        // late samples could otherwise put the player back where it was.
        let latest = resetRebuildSeek?.target ?? currentTime
        if latest.isFinite, let opensAt = positionForRebuild(
            seekTarget: latest, timeline: vividPlaybackController.activeSpec?.timeline,
            isProtocolV3: prepared.protocolV3 != nil
        ) {
            position = opensAt
        }
        // The new engine opens at that seek's target, so the seek has
        // nothing left to land. Left in place, its filter would take the new
        // engine's first clock report, zero as it resets, for the position.
        seekOriginTime = nil
        seekTargetTime = nil
        seekFilterTimeoutTask?.cancel()
        seekFilterTimeoutTask = nil
        #if DEBUG
        testRecorder?.record(.mediaServicesRebuild(position: position))
        if let loader = debugMediaServicesRebuildLoader {
            try await loader(position)
            try requireCurrentStreamLoad(generation)
            return
        }
        #endif
        // Paused by the hold unless the viewer has pressed Play since.
        let resumePlaying = vividPlaybackController.shouldPlayWhenReady
        // The tracks playing now come back, as a reopen carries them.
        pendingAudioFfIndex = resolvedAudioTrackIndexForResume()
        pendingSubtitleFfIndex = resolvedSubtitleTrackIndexForResume()
        if let plan = prepared.protocolV3?.plan {
            if let subtitle = viewerSubtitleId, SubtitleTrackIdSpace.isSidecar(subtitle) {
                armSidecarRestore(Self.protocolV3SidecarRestoreIntent(
                    snapshot: subtitle,
                    selectedSubtitleIndex: plan.selectedTracks.subtitle?.index,
                    subtitleMode: plan.subtitle.mode,
                    isEmbedded: plan.subtitle.embedded != nil
                ))
            }
            resolvedServerUrl = request.serverUrl
        } else {
            // A quality change can leave an older sidecar in the request.
            // Restore just the current choice. Only an unknown selection
            // needs the request's fallback.
            if let pick = viewerSubtitleId {
                pendingSidecarSubtitleTrackId = SubtitleTrackIdSpace.isSidecar(pick) && !isServerBurnInRow(pick)
                    ? pick : nil
            } else {
                pendingSidecarSubtitleTrackId = resolvedSidecarSubtitleTrackIdForResume()
            }
            if pendingSidecarSubtitleTrackId != nil { pendingSubtitleFfIndex = nil }
        }
        try await loadVivid(
            prepared: prepared,
            streamRequest: request,
            expectedStreamLoadGeneration: generation,
            resumeSourcePosition: position,
            shouldPlayWhenReady: resumePlaying,
            resetSource: openedSource
        )
        try requireCurrentStreamLoad(generation)
        if let plan = prepared.protocolV3?.plan {
            guard activePlaybackSessionId == prepared.session.sessionId,
                  activePreparedProtocolV3?.plan.planId == plan.planId else {
                throw CancellationError()
            }
        }
        applySecondarySubtitleTrackSelection(selectedSecondarySubtitleId)
        markProtocolV3VividLoadCommitted()
    }
}
