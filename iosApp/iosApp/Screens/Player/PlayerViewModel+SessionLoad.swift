import Foundation
import OSLog

/// Starting an item: the server session (or a download's local record), the
/// published state the screens read, and the reload intent carried into
/// renewals, replans and retries.
extension PlayerViewModel {
    // MARK: Starting an item

    /// Plays an item picked from outside the player. A new viewing, so
    /// saved series preferences or Settings apply again. An audio track
    /// picked on the detail page carries its language to next episodes, as a
    /// pick in the player does.
    ///
    /// Whether the viewer asked for it is `presentationViewerStart`, set by
    /// the presenting view before this call: being called isn't the viewer's
    /// action. A transfer from another device is the same, and counts as
    /// asked for from the moment the viewer accepted it here.
    func loadAndPlay(
        contentId: String,
        presentationID: UUID? = nil,
        queueEntryID: UUID? = nil,
        onQueueStartRejected: (() -> Void)? = nil,
        preferredFileId: Int? = nil,
        preferredAudioTrackIndex: Int? = nil,
        preferredSubtitleTrackIndex: Int? = nil,
        startFromBeginning: Bool,
        resumePositionOverride: Double? = nil,
        cardPosition: Double? = nil,
        edition: String? = nil,
        prefersLastUsedVersion: Bool = false,
        movieLimit: MoviePlaybackLimit? = nil,
        offlineDownloadId: String? = nil,
        downloadStandIn: DownloadStandIn? = nil
    ) {
        let startOrigin = presentationStartOrigin
        if let transfer = incomingHandoff?.snapshot {
            guard transfer.contentId == contentId, offlineDownloadId == nil else {
                abandonHandoff()
                return
            }
            // A transfer the viewer accepted ends a hold now, before its
            // title is announced to a Prism group.
            VividPlaybackHold.shared.acceptViewerStart(startOrigin)
            seriesProfileID = viewingProfile()
            clearSubtitleDelay()
            viewingAudioSeedOrdinal = transfer.audioTrackIndex
            let request = LoadRequest(
                contentId: contentId, preferredFileId: transfer.fileId,
                preferredAudioTrackIndex: transfer.audioTrackIndex,
                preferredSubtitleTrackIndex: transfer.subtitleTrackIndex ?? -1,
                preferredSidecarSubtitleTrackId: nil, startFromBeginning: false
            )
            beginFreshLoad(request: request, progressPosition: nil,
                           resumePositionOverride: transfer.position, allowNearEndResume: true,
                           startOrigin: startOrigin)
            return
        }
        var request = LoadRequest(
            contentId: contentId,
            preferredFileId: preferredFileId,
            preferredAudioTrackIndex: preferredAudioTrackIndex,
            preferredSubtitleTrackIndex: preferredSubtitleTrackIndex,
            preferredSidecarSubtitleTrackId: nil,
            startFromBeginning: startFromBeginning,
            offlineDownloadId: offlineDownloadId
        )
        request.prefersLastUsedVersion = prefersLastUsedVersion
        request.movieLimit = movieLimit
        request.cardPosition = cardPosition
        if offlineDownloadId == nil { request.edition = edition } else { request.resumeEdition = edition }
        request.downloadStandIn = downloadStandIn
        attachPlaybackQueue(to: contentId, offline: offlineDownloadId != nil, presentationID: presentationID)
        // The presentation retains its origin even after a profile change
        // or a SharePlay join invalidates the reservation.
        if let queueEntryID, pendingQueueEntry?.id != queueEntryID {
            detachPlaybackQueue()
            onQueueStartRejected?()
            return
        }
        // A title the viewer started ends a hold now, before its title is
        // announced to a Prism group; a request from before the hold doesn't.
        VividPlaybackHold.shared.acceptViewerStart(startOrigin)
        // A shuffle staged for this episode starts here; any other start
        // ends one.
        shuffleQueue = EpisodeShuffleHandoff.shared.take(for: contentId)
        seriesProfileID = viewingProfile()
        if let shuffleQueue {
            request.edition = seriesEdition(shuffleQueue.seriesId)
            request.isShuffled = startFromBeginning
        }
        viewingSubtitlePrefs = nil
        clearSubtitleDelay()
        viewingAudioLanguage = nil
        viewingAudioSeedOrdinal = preferredAudioTrackIndex
        // With Cinema Intros on, a movie's first load waits for the server's
        // intros and plays them first.
        if beginCinemaIntroLookup(for: request, resumePositionOverride: resumePositionOverride) { return }
        beginFreshLoad(
            request: request,
            progressPosition: currentTime,
            resumePositionOverride: resumePositionOverride,
            stepsBack: viewerResumeStepsBack,
            startOrigin: startOrigin
        )
    }

    /// The start origin of the load a presentation asks for: the viewer's,
    /// stamped at their action, or automatic when nobody at this device
    /// asked for the title.
    var presentationStartOrigin: PlaybackStartOrigin {
        presentationViewerStart?.presentationOrigin ?? .automatic
    }

    /// Replaces whatever is loaded with `request`.
    ///
    /// Everything that belongs to the outgoing item is retired synchronously
    /// (its load epoch, queued replan work, Next Up flow and published state)
    /// before the load task starts, so nothing late from it can land on the
    /// new one. The task then reports the outgoing position (`progressPosition`,
    /// stopping the session when `finalizeCurrentSession` or the new item is
    /// a download), prepares the new session, opens it in the engine and, for
    /// Silo, commits the plan and binds realtime.
    ///
    /// Until the task exits it's the only handler of a failure of this load
    /// (`freshLoadOwnsFailureHandling`); `origin` decides how that failure is
    /// shown.
    ///
    /// `startOrigin` says whether the viewer asked for this load on this
    /// device. While playback is held (a call, lost headphones) only such a
    /// load, asked for after the hold began, starts playing; every other
    /// load opens paused. `origin` doesn't say this: `.userInitiated` is also
    /// the default of automatic callers.
    ///
    /// `stepsBack` is only for the viewer's own Play or Resume of a title
    /// (see `ResumeStepBack`). Every other load starts exactly where it says.
    func beginFreshLoad(
        request: LoadRequest,
        progressPosition: Double?,
        preservePlayIntent: Bool = false,
        finalizeCurrentSession: Bool = false,
        resumePositionOverride: Double? = nil,
        allowNearEndResume: Bool = false,
        stepsBack: Bool = false,
        origin: LoadOrigin = .userInitiated,
        startOrigin: PlaybackStartOrigin = .automatic,
        resetSource: OpenedSource? = nil
    ) {
        guard !isDisposed, !handoffRetired else { return }
        let request = leavingOutAutomaticForcedLines(request)
        if let lastLoadRequest, lastLoadRequest.contentId != request.contentId, locksInsteadOfAnotherTitle() { return }
        #if DEBUG
        testRecorder?.freshResumePosition = resumePositionOverride
        testRecorder?.freshStepsBack = stepsBack
        if debugFreshLoadInterceptor?(request, startOrigin) == true { return }
        #endif
        let start = vividPlaybackController.pendingStart(startOrigin)
        // The outgoing episode can be committed and paused while its final
        // report is in flight. Lost headphones must still hold the next one.
        pendingReplacement = PendingPlayer()
        // Keep the outgoing epoch and session intact until CloudKit decides.
        if let publication = DeviceHandoff.shared.pendingPublication(for: self) {
            let generation = freshLoadGeneration
            Task { @MainActor [weak self] in
                _ = await publication.result
                guard let self, !self.isDisposed, self.freshLoadGeneration == generation else { return }
                self.beginFreshLoad(request: request, progressPosition: progressPosition,
                                    preservePlayIntent: preservePlayIntent,
                                    finalizeCurrentSession: finalizeCurrentSession,
                                    resumePositionOverride: resumePositionOverride,
                                    allowNearEndResume: allowNearEndResume, stepsBack: stepsBack, origin: origin,
                                    startOrigin: self.vividPlaybackController.resolvedStart(start), resetSource: resetSource)
            }
            return
        }
        if incomingHandoff != nil, lastLoadRequest != nil {
            pendingReplacement = nil
            abandonHandoff()
            return
        }
        if lastLoadRequest != nil { DeviceHandoff.shared.cancelSender(self) }
        if lastLoadRequest?.contentId != request.contentId, incomingHandoff == nil { handoffSpeed = nil }
        expectSpeed(for: request)
        PlaybackTrialTrace.requestPlay()
        if let entry = pendingQueueEntry, request.cinemaIntro == nil, entry.contentId != request.contentId {
            finishQueuedStart(started: false)
        }
        if request.cinemaIntro == nil {
            if pendingQueueEntry != nil {
                startedFromQueue = true
            } else if lastLoadRequest?.contentId != request.contentId {
                startedFromQueue = false
                failedQueueEntry = nil
            }
        }
        // Playback is the clearest intent to play there is. This only starts
        // the engine in the background for a later title: this start goes out
        // now, with whatever is ready. A download plays from the device and
        // never uses the direct path, so it neither counts as an intent nor
        // keeps an earlier streaming title's registration.
        if request.offlineDownloadId == nil {
            SiloDirectConnection.shared.playerOpened(ObjectIdentifier(self))
        } else {
            SiloDirectConnection.shared.playerClosed(ObjectIdentifier(self))
            // Its report must not carry the previous streaming title's
            // direct-path record.
            SiloDirectDiagnostics.shared.playbackStarted(requested: false, plan: nil)
        }
        #if os(iOS) || os(tvOS)
        AppHealthMonitor.playerOpened()
        if refreshHomeAfterPlaybackWrite == nil {
            refreshHomeAfterPlaybackWrite = StartupContentPrefetcher.homeRefreshAfterPlaybackWrite()
        }
        #endif
        #if os(tvOS)
        PosterImageCache.trimDecodedMemory()
        #endif
        // A download being left (Next Up moving to the next downloaded
        // episode, or a reload) saves its position to the offline queue now,
        // as a stream reports it to its session below. A download has no
        // session, and its context is cleared before the task runs.
        if let outgoing = offlinePlaybackContext, let progressPosition, progressPosition.isFinite,
           progressPosition >= 0 {
            recordOfflineProgress(context: outgoing, position: progressPosition,
                                  markCompleted: completedPlaybackContentId != nil)
        }
        isNextUpTransitioning = origin == .autoplay && showNextUpScreen
        recordCurrentPlaybackMutation(markedCompleted: completedPlaybackContentId != nil)
        // Any load ends a pending intro lookup, and any load but an intro's
        // ends the intros.
        cinemaIntroLookupTask?.cancel()
        cinemaIntroLookupTask = nil
        if request.cinemaIntro == nil { cinemaIntroQueue = nil }
        // Handoff can suppress the final report even after the item played.
        let refreshOutgoingItem = !isPlayingCinemaIntro
            && ((hasStartedPlayback && !leavesNoTrace) || completedPlaybackContentId != nil)
        let priorProgressEligible = progressIsEligible(at: progressPosition ?? currentTime)
        // Read before a new title forgets where this one was resumed from.
        let outgoingPlace = progressPosition.map { placeToSave(at: $0) }
        let skipPriorProgress = suppressHandoffProgress
        let priorCompletedContentId = skipPriorProgress ? nil : completedPlaybackContentId
        let (priorPlay, priorSentAt) = (editionPlay, ContinuousClock.now)
        let isNewItem = lastLoadRequest?.contentId != request.contentId
            || (pendingQueueEntry != nil && request.startFromBeginning && request.cinemaIntro == nil)
            || beginsProgrammeTitle
        reloadsEpisode = !isNewItem && currentItemIsEpisode
        // Read while the outgoing title is still the active load.
        let followsAnotherTitle = isNewItem && lastLoadRequest != nil && hasActiveVividSession
        PlaybackSessionRecorder.shared.setFollowedPrevious(
            followsAnotherTitle ? (startOrigin.isAutomatic ? "automatic" : "viewer") : nil
        )
        let isNewViewing = beginsProgrammeTitle
        if beginsProgrammeTitle {
            beginsProgrammeTitle = false
            programmeWatched = []
            programmeStartPrepared = false
        }
        if isNewItem {
            hasStartedPlayback = false
            completedPlaybackContentId = nil
            sleepTimer.itemChanged()
        } else if request.startFromBeginning {
            // Play from Beginning of the same item restarts at 0, which isn't
            // a watched position until its first frame. Other reloads of an
            // item that has played resume in place and keep the latch.
            hasStartedPlayback = false
        }
        if !hasStartedPlayback { forgetPausedPlace() }
        // A reload before the first picture, such as one without a subtitle
        // the server couldn't draw in, is still short of the saved place.
        if isNewItem || request.startFromBeginning { resumeStepBack = nil }
        let pendingNaturalEndProgressTask = naturalEndProgressTask
        naturalEndProgressTask = nil
        qualityFallbackTask?.cancel()
        qualityFallbackTask = nil
        playbackFallbackGate.update(buffering: false, eligible: false, now: ProcessInfo.processInfo.systemUptime)
        // A title decides its quality once: a later load of it keeps the
        // decision, whatever the network is by then. So does a Retry of a
        // queued repeat that never played, which counts as a new item.
        let startQuality = !isNewItem ? (lastLoadRequest ?? request).startQuality
            : request.startIntent != nil ? request.startQuality : self.startQuality(for: request)
        if isNewItem {
            playbackFallbackMode = request.preferredQualityOverride.map {
                PlaybackFallbackMode(rawValue: $0)
            } ?? (startQuality.mobileData ?? settings.savedQuality).fallbackMode
            playbackFallbackGate = PlaybackFallbackGate()
            failedServerBurnIns = []
        }
        let resetRecovery = origin == .resetReceiver || resetSource != nil
        let resetSecondary = resetRecovery ? selectedSecondarySubtitleId : nil
        resetRebuildInFlight = resetRecovery
        if !resetRecovery { resetRouteCheckPending = false }
        var kept = request
        kept.startIntent = request.startIntent ?? .init(
            startFromBeginning: request.startFromBeginning, resumePosition: resumePositionOverride,
            allowsNearEndResume: allowNearEndResume, stepsBack: stepsBack
        )
        kept.startQuality = startQuality
        lastLoadRequest = kept
        let decidedRequest = kept
        loadScope = playbackQueue.scopeID
        offlinePlaybackContext = nil
        // The download about to open is held from now, not once it's
        // prepared, so monitoring can't delete it in between. A load that
        // fails keeps it held, as its Retry plays the same download.
        if let downloadId = request.offlineDownloadId {
            holdOfflinePlayback(downloadId: downloadId)
        } else {
            releaseOfflinePlaybackHold()
        }
        // An intro changes nothing a detail page shows.
        if request.cinemaIntro == nil, !leavesNoTrace, !isPlayingRecording { contentIdsNeedingDetailRefresh.insert(request.contentId) }
        hasReachedEndOfFile = false
        // Retire the outgoing epoch now. The engine is only disposed several
        // awaits later, and until this is nil a late end or failure from the
        // old item still passes `handleVividEvent`'s epoch filter and lands on
        // the item that's just starting.
        activeVividLoadEpoch = nil
        // The outgoing pause will be ignored along with its other events.
        isPlaying = false
        committedProtocolV3LoadEpoch = nil
        pendingProtocolV3FirstFrameEpoch = nil
        // The outgoing item's queued follow-ups don't apply to this one.
        pendingProtocolV3SeekReanchorPosition = nil
        pendingProtocolV3TrackChange = nil
        seekReplanTask?.cancel()
        seekReplanTask = nil
        cancelNextUpFlow()
        attachNowPlayingIfNeeded()
        resetPublishedLoadState(
            preferredAudioTrackIndex: request.preferredAudioTrackIndex,
            preferredSubtitleTrackIndex: request.preferredSubtitleTrackIndex,
            preferredSidecarSubtitleTrackId: request.preferredSidecarSubtitleTrackId,
            preferredProtocolV3SubtitleIndex: request.preferredProtocolV3SubtitleIndex
        )
        if request.keepsAutomaticSubtitles {
            // The carried subtitle is Auto's, so an audio switch after the
            // reload still runs Auto again.
            hasExplicitSubtitleChoice = false
        }

        // The outgoing item's timer reads bridge state on each tick. Stop it
        // before the new session becomes provisional, or it can report the
        // new item's reset position against an uncommitted candidate.
        progressTask?.cancel()
        progressTask = nil
        staleSessionRecoveryTask?.cancel()
        staleSessionRecoveryTask = nil
        freshLoadTask?.cancel()
        protocolV3ReplanTask?.cancel()
        protocolV3ReplanTask = nil
        freshLoadGeneration &+= 1
        // A new load is a new request to play; an earlier hold was for the
        // load this one replaces.
        sleepTimerHoldsPendingLoad = false
        if isNewItem || !startOrigin.isAutomatic { sleepTimerStoppedPlayback = false }
        transientRecoveryBudget.cancel()
        transientRecoveryBudget = VividTransientRecoveryBudget()
        prematureEndRecoveryGate = VividPrematureEndRecoveryGate()
        let freshGeneration = freshLoadGeneration
        streamLoadGeneration &+= 1
        let streamGeneration = streamLoadGeneration
        // A download never starts a server session of its own, so the current
        // one is stopped here. Otherwise the bridge keeps holding it and a
        // later teardown reports the download's position against it.
        let stopsCurrentSession = finalizeCurrentSession || request.offlineDownloadId != nil
        freshLoadOwnsFailureHandling = true
        freshLoadTask = Task { @MainActor [weak self] in
            guard let self, !self.isDisposed else { return }
            var uncommittedPrepared: PreparedPlayback?
            var burnedInLoad: ServerBurnInFailure?
            defer {
                defer { self.recoverPendingUnexpectedEnd() }
                if self.freshLoadGeneration == freshGeneration {
                    self.pendingReplacement = nil
                    self.freshLoadTask = nil
                    self.freshLoadOwnsFailureHandling = false
                }
            }
            @MainActor func isCurrentLoad() -> Bool {
                !Task.isCancelled && !self.isDisposed
                    && freshGeneration == self.freshLoadGeneration
                    && streamGeneration == self.streamLoadGeneration
            }
            @MainActor func requireCurrentLoad() throws {
                try self.requireCurrentStreamLoad(streamGeneration)
                guard freshGeneration == self.freshLoadGeneration else { throw CancellationError() }
            }

            await pendingNaturalEndProgressTask?.value
            if let outgoingPlace, outgoingPlace.isFinite, outgoingPlace >= 0 {
                var written = PlaybackProgressReportResult.deferred
                if stopsCurrentSession {
                    written = await self.sessionBridge.stopSession(
                        position: outgoingPlace, isPaused: true,
                        eligible: priorProgressEligible, completedContentId: priorCompletedContentId,
                        finalProgressAlreadyReported: skipPriorProgress
                    )
                } else if !skipPriorProgress {
                    written = await self.sessionBridge.reportProgress(
                        position: outgoingPlace, isPaused: true,
                        eligible: priorProgressEligible, completedContentId: priorCompletedContentId
                    )
                }
                if written == .success, priorProgressEligible, let priorPlay {
                    self.editionMemory.notePlace(outgoingPlace, for: priorPlay,
                                                 isFinished: priorCompletedContentId != nil, sentAt: priorSentAt)
                }
                #if os(iOS) || os(tvOS)
                if refreshOutgoingItem { self.refreshHomeAfterPlaybackWrite?() }
                #endif
                #if os(iOS)
                // Live goes from title to title without closing, which is
                // when an open page would otherwise hear of it.
                if self.leavesNoTrace, priorCompletedContentId != nil, written == .success {
                    NotificationCenter.default.post(name: .playbackProgressDidCommit, object: PlaybackProgressCommittedEvent(
                        contentIds: self.contentIdsNeedingDetailRefresh, completions: self.completedContentIdsNeedingDetailAdvance))
                }
                #endif
            }
            guard isCurrentLoad() else { return }
            PlaybackTrialTrace.previousWritesFinished()
            await self.realtimeClient.unbind()
            await self.programme?.lastPictureIsCovered()
            guard isCurrentLoad() else { return }

            do {
                if isNewViewing { await self.sessionBridge.startNewViewing() }
                self.disposeVividPlayback(forReplacement: true)
                // The controller itself now counts as a player still loading.
                self.pendingReplacement = nil
                guard !Task.isCancelled, !self.isDisposed else { return }
                // `init` started fetching the server's device settings. Wait
                // for that request rather than sending a second one; if it has
                // finished this returns at once.
                await self.settingsRefreshTask?.value
                try requireCurrentLoad()

                let preparation = try await self.prepareFreshPlayback(
                    request: decidedRequest,
                    resumePositionOverride: resumePositionOverride,
                    allowNearEndResume: allowNearEndResume,
                    stepsBack: stepsBack,
                    origin: origin
                )
                try requireCurrentLoad()
                let prepared = preparation.prepared
                if prepared.protocolV3 != nil {
                    uncommittedPrepared = prepared
                }
                let sourceID = await self.sessionBridge.handoffSourceID(for: prepared.session.sessionId)
                try requireCurrentLoad()
                if let transfer = self.incomingHandoff?.snapshot {
                    guard prepared.watchDetail.contentId == transfer.contentId,
                          prepared.selectedVersion.fileId == transfer.fileId,
                          prepared.session.mediaFileId == transfer.fileId,
                          sourceID == transfer.sourceID else { throw APIError.httpError(statusCode: 404) }
                }
                self.handoffSourceID = sourceID
                if let offlineContext = preparation.offlineContext {
                    self.offlinePlaybackContext = offlineContext
                    self.reconcileOfflineAudio(
                        acceptedIndex: preparation.acceptedOfflineAudioIndex,
                        keepsRestoredIndex: request.audioRestoredFromPlayback
                    )
                }
                if let artworkURL = preparation.offlineArtworkURL {
                    self.nowPlaying.setArtworkURL(artworkURL)
                }
                self.publishPreparedPlayback(prepared, request: request, start: start)
                burnedInLoad = prepared.transcodeSubtitles?.burnedIndex.map {
                    ServerBurnInFailure(
                        contentId: prepared.watchDetail.contentId,
                        fileId: prepared.selectedVersion.fileId,
                        index: $0
                    )
                }

                let session = prepared.session
                guard let streamRequest = await self.makeStreamRequest(for: prepared) else {
                    throw VividLoadSpec.ValidationError.invalidStreamURL(session.streamUrl)
                }
                try requireCurrentLoad()
                self.resolvedServerUrl = streamRequest.serverUrl

                Self.logger.info("Play method: \(session.playMethod, privacy: .public)")
                // A console breadcrumb without the signed stream URL or any
                // server identity.
                print("[CMP] streamPrepared engine=VividEngine playMethod=\(session.playMethod) startTime=\(session.position)")

                try await self.loadVivid(
                    prepared: prepared,
                    streamRequest: streamRequest,
                    expectedStreamLoadGeneration: streamGeneration,
                    // Recovery and rewinds from the end keep the play intent. Anything else
                    // starts playing, unless the sleep timer ran out while it
                    // was being prepared.
                    shouldPlayWhenReady: preservePlayIntent || origin == .recovery || origin == .resetReceiver
                        ? self.vividPlaybackController.shouldPlayWhenReady
                        : self.consumeSleepTimerHoldForLoad(),
                    startOrigin: self.vividPlaybackController.resolvedStart(start), resetSource: resetSource
                )
                if let resetSecondary, prepared.selectedVersion.fileId == request.preferredFileId,
                   prepared.watchDetail.contentId == request.contentId {
                    self.selectedSecondarySubtitleId = resetSecondary
                    self.applySecondarySubtitleTrackSelection(resetSecondary)
                }
                await self.sessionBridge.reportNativePlaybackStarted(prepared)
                if prepared.protocolV3 != nil {
                    guard await self.sessionBridge.commitPendingProtocolV3Transition(prepared) else {
                        throw CancellationError()
                    }
                    uncommittedPrepared = nil
                    try requireCurrentLoad()
                    self.markProtocolV3VividLoadCommitted()
                    // Realtime is keyed by the committed session. Binding
                    // before the engine accepts the candidate could leave
                    // commands attached to a session that's rolled back.
                    await self.realtimeClient.bind(sessionId: session.sessionId)
                    await self.sessionBridge.reportProtocolV3PlanExecutionStarted(prepared)
                    try self.requireCurrentStreamLoad(streamGeneration)
                }
            } catch is CancellationError {
                // Tear the abandoned load down before retiring its session, or
                // the engine keeps reading the stream after the DELETE and
                // spends minutes in 404 backoff. A newer load that already
                // took the controller has replaced this source itself.
                if freshGeneration == self.freshLoadGeneration, streamGeneration == self.streamLoadGeneration {
                    self.finishQueuedStart(started: false)
                    _ = self.disposeVividPlayback()
                }
                if let uncommittedPrepared {
                    await self.sessionBridge.rollbackPendingProtocolV3Transition(uncommittedPrepared)
                }
                if resetRecovery, isCurrentLoad(), let resumePositionOverride {
                    self.currentTime = resumePositionOverride
                    self.handleBeginFreshLoadFailure(error: CancellationError(), origin: .userInitiated)
                }
                return
            } catch let error {
                if resetRecovery, isCurrentLoad(), let resumePositionOverride {
                    self.currentTime = resumePositionOverride
                }
                let loadFailure = Self.protocolV3LoadFailureRecovery(error)
                if let uncommittedPrepared {
                    // The engine's failure may already be published for this
                    // epoch, but the committed-load gate keeps it from racing
                    // this. Promote only the failed plan's identity (not a
                    // success) and let Silo choose the next bounded route
                    // rather than ending at the first open failure.
                    if loadFailure.shouldAdvanceRoute,
                       await self.sessionBridge.promotePendingProtocolV3TransitionForRecovery(uncommittedPrepared) {
                        Self.logger.warning(
                            "Initial Protocol V3 route failed to open; requesting next route: \(PlaybackFailureText.logReason(error), privacy: .public)"
                        )
                        if self.attemptProtocolV3Replan(
                            position: self.currentTime,
                            classification: loadFailure.classification,
                            message: loadFailure.message,
                            // A reset's fresh session keeps what it restores
                            // on the next route too.
                            resetSource: resetSource,
                            onCommitted: resetSecondary.map { secondary in
                                { [weak self] in
                                    // Only for the file the pick was made
                                    // in: the next route may be another
                                    // version, with an unrelated track
                                    // under the same id.
                                    guard let self, let opened = self.openedSource?.prepared,
                                          opened.selectedVersion.fileId == request.preferredFileId,
                                          opened.watchDetail.contentId == request.contentId else { return }
                                    self.selectedSecondarySubtitleId = secondary
                                    self.applySecondarySubtitleTrackSelection(secondary)
                                }
                            }
                        ) {
                            return
                        }
                    }
                    await self.sessionBridge.rollbackPendingProtocolV3Transition(uncommittedPrepared)
                }
                guard !Task.isCancelled, !self.isDisposed else { return }
                let (stoppedAt, stoppedPlay) = (self.placeToSave(at: self.currentTime),
                                                self.progressIsEligible ? self.editionPlay : nil)
                let (isFinished, sentAt) = (self.completedPlaybackContentId != nil, ContinuousClock.now)
                let stopped = await self.sessionBridge.stopSession(
                    position: stoppedAt, isPaused: true,
                    eligible: self.progressIsEligible,
                    completedContentId: self.suppressHandoffProgress ? nil : self.completedPlaybackContentId,
                    finalProgressAlreadyReported: self.suppressHandoffProgress
                )
                if stopped == .success, let stoppedPlay {
                    self.editionMemory.notePlace(stoppedAt, for: stoppedPlay, isFinished: isFinished, sentAt: sentAt)
                }
                // A replacement made while stopping owns its own failure and reservation.
                guard isCurrentLoad() else { return }
                Self.logger.error("Load failed: \(PlaybackFailureText.logReason(error), privacy: .public)")
                if let burnedInLoad,
                   self.fallBackFromFailedServerBurnIn(burnedInLoad, error: error, request: request, origin: origin,
                                                       startOrigin: self.vividPlaybackController.resolvedStart(start),
                                                       preservePlayIntent: preservePlayIntent) {
                    return
                }
                let copy = await self.downloadedCopy(for: request, after: error)
                guard isCurrentLoad() else { return }
                if let copy {
                    self.playDownloadedCopy(copy, insteadOf: request, stepsBack: stepsBack,
                                            startOrigin: self.vividPlaybackController.resolvedStart(start))
                    return
                }
                self.handleBeginFreshLoadFailure(error: error, origin: resetRecovery ? .userInitiated : origin)
            }
        }
    }

    /// A prepared item, with a download's local context when it plays offline.
    private struct FreshPreparation {
        let prepared: PreparedPlayback
        var offlineContext: OfflinePlaybackContext?
        var offlineArtworkURL: URL?
        var acceptedOfflineAudioIndex: Int?
    }

    private func prepareFreshPlayback(
        request: LoadRequest,
        resumePositionOverride: Double?,
        allowNearEndResume: Bool,
        stepsBack: Bool,
        origin: LoadOrigin
    ) async throws -> FreshPreparation {
        #if DEBUG
        if origin == .resetReceiver, let fixture = testRecorder?.resetPlayback {
            return FreshPreparation(prepared: fixture)
        }
        if let prepare = testRecorder?.prepareFreshPlayback {
            return FreshPreparation(prepared: try await prepare(resumePositionOverride))
        }
        #endif
        guard let downloadId = request.offlineDownloadId else {
            // Autoplay and recovery loads have a time limit on starting the
            // session; a user's own pick doesn't. A slow manual pick is only
            // annoying, but a hung autoplay leaves the viewer stuck on a
            // half-faded Next Up screen with no obvious way out.
            let began = ProcessInfo.processInfo.systemUptime
            let prepared = try await runStartSession(
                request: request,
                resumePosition: resumePositionOverride,
                allowNearEndResume: allowNearEndResume,
                stepsBack: stepsBack,
                timeout: origin == .userInitiated ? nil : Self.autoplayStartSessionTimeout
            )
            // On the load's trace, so a start prepared while Next Up showed
            // can be compared with one made from cold.
            PlaybackTrialTrace.sessionResolved(
                milliseconds: Int((ProcessInfo.processInfo.systemUptime - began) * 1000),
                prepared: await sessionBridge.lastPreparedStartUse.token
            )
            return FreshPreparation(prepared: prepared)
        }
        // A download starts no server session, so none is traced for it.
        PlaybackTrialTrace.sessionResolved(milliseconds: nil, prepared: "")
        // Nor does a recording, which goes the same way from here on.
        if let token = RecordingPlayback.Token(downloadId) {
            let recording = try RecordingPlayback.prepare(token, startFromBeginning: request.startFromBeginning, override: resumePositionOverride,
                                                          keepsOverride: allowNearEndResume)
            return FreshPreparation(prepared: recording.prepared,
                                    offlineContext: OfflinePlaybackContext(downloadId: recording.downloadId, mediaItemId: recording.mediaItemId))
        }
        // The position it would resume from can be another cut's.
        let copy = DownloadManager.shared.record(withId: downloadId)
        let copyScope = DownloadManager.shared.loadedScope
        let startsOver = !allowNearEndResume && copyStartsOver(
            copy, from: resumePositionOverride
                ?? copy.flatMap { DownloadManager.shared.savedProgress(for: $0.leafMediaItemId)?.position },
            madeOn: resumePositionOverride == nil ? nil : request.resumeEdition
        )
        // Prepared entirely from the stored record and manifest. It has to
        // work in airplane mode, so nothing here (or anything later while
        // `offlinePlaybackContext` is set) may need the server.
        let offline = try await OfflinePlaybackBuilder.loadPreparedPlayback(
            downloadId: downloadId,
            startFromBeginning: request.startFromBeginning || startsOver,
            resumePositionOverride: resumePositionOverride,
            // Retry and other in-place reloads pass where playback was.
            keepsOverride: allowNearEndResume,
            preferredAudioTrackIndex: request.preferredAudioTrackIndex,
            viewingAudioLanguage: viewingAudioLanguage,
            viewingAudioSource: viewingAudioSource,
            seriesProfileID: seriesProfileID,
            audioLanguage: settings.audioLanguage
        )
        var prepared = offline.prepared
        if stepsBack, let early = ResumeStepBack(place: prepared.session.position, in: prepared.selectedVersion) {
            prepared.session.position = early.start
            prepared.resumeStepBack = early
        }
        var preparation = FreshPreparation(
            prepared: prepared,
            offlineContext: OfflinePlaybackContext(downloadId: offline.downloadId, mediaItemId: offline.mediaItemId,
                                                   seriesKey: offline.seriesKey,
                                                   lastEpisodeNumber: offline.lastEpisodeNumber),
            offlineArtworkURL: offline.posterFileURL,
            acceptedOfflineAudioIndex: offline.acceptedAudioTrackIndex
        )
        preparation.offlineContext?.scope = copyScope
        return preparation
    }

    /// A rejected pick must not override the local file's audio after probing,
    /// seed the next episode's language or return on Retry. A track Retry read
    /// back from the same file stays for the engine to check, even when the
    /// download's saved details can't confirm it.
    func reconcileOfflineAudio(acceptedIndex: Int?, keepsRestoredIndex: Bool = false) {
        let kept = acceptedIndex ?? (keepsRestoredIndex ? pendingAudioFfIndex : nil)
        pendingAudioFfIndex = kept
        lastLoadRequest?.preferredAudioTrackIndex = kept
        // Only a detail-page pick seeds a language. A retry may be restoring
        // an ordinal without starting a new viewing.
        if viewingAudioSeedOrdinal != nil { viewingAudioSeedOrdinal = acceptedIndex }
    }

    /// Publishes a prepared item: its session, title, metadata, tracks
    /// intent, quality choices, timeline and markers.
    private func publishPreparedPlayback(
        _ prepared: PreparedPlayback, request: LoadRequest, start: VividPlaybackController.PendingStart
    ) {
        let session = prepared.session
        followEdition(of: prepared, request: request)
        if request.offlineDownloadId == nil, request.cinemaIntro == nil, !leavesNoTrace { rememberStreamedVersion(prepared) }
        activePlaybackSessionId = session.sessionId
        autoSkippedIntroKey = nil
        autoSkippedCreditsKey = nil
        autoSkipIntroCancelledKey = nil
        cancelPendingIntroAutoSkip()
        staleSessionRecoverySessionId = nil
        // Use the device's caption settings as they are now, not as they were
        // when Vivid last noticed a change.
        if settings.subtitleMatchesSystemAppearance {
            settings.refreshSubtitleSystemAppearance()
        }
        // The preferred language orders the subtitle list, even when a track
        // was picked, so the viewer's language groups float to the top.
        subtitleOrderingLanguage = settings.subtitleMatchesSystemAppearance
            ? settings.subtitleSystemSelectionPreferences.preferredLanguages.first
            : settings.preferredSubtitleLanguage
        // Auto's inputs (Settings > Subtitles, the device's caption settings or
        // this viewing's pick), read once the engine lists its tracks. A pick
        // passed in with the request always wins, so none is taken then.
        validateQueuedEdition(fileID: prepared.selectedVersion.fileId)
        if prepared.protocolV3 == nil { adoptTrackSource(fileID: prepared.selectedVersion.fileId) }
        seriesSubtitlePrefsForCurrentItem = savedTracks(for: prepared.watchDetail)?.subtitles
        if !hasExplicitSubtitleChoice {
            prefsForCurrentItem = automaticSubtitlePrefsSnapshot()
        }

        title = prepared.displayTitle
        metadata = prepared.playerMetadata()
        currentWatchDetail = prepared.watchDetail
        carrySubtitleDelay(to: prepared.watchDetail)
        takeSeriesSpeed(for: prepared.watchDetail)
        currentSelectedVersion = prepared.selectedVersion
        let opened = PlaybackEditions.editionId(of: prepared.selectedVersion, in: prepared.watchDetail.versions)
        // The server could only play another cut. A Retry of it mustn't use
        // the position this start had for the one asked for. A shuffled
        // episode has none, and starts from the beginning again.
        if let asked = request.edition, let opened, asked != opened {
            lastLoadRequest?.startIntent = request.isShuffled ? .init(startFromBeginning: true) : nil
        }
        lastLoadRequest?.edition = opened
        activePreparedProtocolV3 = prepared.protocolV3
        // A Prism group never shares an intro: a session that arrives during
        // one loads the group's title over it. Nor does it share Live.
        if leavesNoTrace || isPlayingRecording {
            // Prism never hears of it.
        } else if !isPlayingCinemaIntro || PrismCenter.shared.coordinator == nil {
            PrismCenter.shared.playerPrepared(self, start: start)
        }
        // Known now, whoever's speed it is, so the first sound is already at it.
        vividPlaybackController.setOpeningSpeed(prismEffectivePlaybackSpeed)
        adoptProtocolV3RenewalIntent(from: prepared)
        adoptServerTranscodeSubtitles(prepared)
        // Artwork is a catalogue fetch. A download has already published its
        // own poster.
        if request.offlineDownloadId == nil, request.cinemaIntro == nil {
            pushNowPlayingArtwork(contentId: prepared.watchDetail.contentId)
        }
        // Next Up and On Deck wait for the first picture. During a Next Up
        // hand-off the panel still describes the item being loaded, and
        // fetching its successor now would move the Play Now target again;
        // an ordinary load waits too, because On Deck reads the whole Home
        // payload when none is cached, which competes with startup. A
        // download looks only on the device, for the next downloaded episode.
        // Nothing follows an intro but the next intro or the movie.
        nextUpPrefetchPending = !isNextUpTransitioning && request.cinemaIntro == nil
        qualityOptions = Self.playbackQualityOptions(for: prepared)
        activeQualityId = prepared.activeQualityId
        activeBandwidthCap = prepared.bandwidthCap
        isQualitySwitching = false
        qualitySwitchError = nil
        duration = session.durationSeconds ?? prepared.selectedVersion.duration ?? 0
        currentTime = movieTime(for: session)
        // Only where it did start there: Silo can answer with another cut.
        // A start that failed can have left one for the cut asked for.
        if prepared.isAtAnotherCutsPlace { resumeStepBack = nil }
        if let early = prepared.resumeStepBack, early.isCatchingUp(at: currentTime) { resumeStepBack = early }
        if request.cinemaIntro == nil { loadVividMarkers(for: prepared.watchDetail) }
    }

    /// Starts the server session, with an optional time limit. When the limit
    /// passes, the start is cancelled and reported as
    /// `BeginFreshLoadError.startSessionTimeout`; a cancellation of the load
    /// itself stays a cancellation.
    private func runStartSession(
        request: LoadRequest,
        resumePosition: Double?,
        allowNearEndResume: Bool,
        stepsBack: Bool,
        timeout: TimeInterval?
    ) async throws -> PreparedPlayback {
        var startRequest = sessionStartRequest(
            for: request, resumePosition: resumePosition, allowNearEndResume: allowNearEndResume)
        startRequest.stepsBack = stepsBack
        let start = { [sessionBridge, startRequest] () async throws -> PreparedPlayback in
            try await sessionBridge.startSession(startRequest)
        }
        guard let timeout else { return try await start() }

        let startTask = Task<PreparedPlayback, Error> { try await start() }
        let timeoutTask = Task<Void, Never> { [startTask] in
            try? await Task.sleep(for: .seconds(timeout))
            startTask.cancel()
        }
        defer { timeoutTask.cancel() }
        do {
            // A replaced load (a skipped intro, say) cancels the start too,
            // so it can't finish later and hand the bridge its session.
            return try await withTaskCancellationHandler {
                try await startTask.value
            } onCancel: {
                startTask.cancel()
            }
        } catch {
            // A request cut short by the time limit can also report it as its
            // own error: Emby and Jellyfin's transports throw a cancelled
            // `URLError`.
            guard startTask.isCancelled || error is CancellationError else { throw error }
            if Task.isCancelled { throw CancellationError() }
            throw BeginFreshLoadError.startSessionTimeout
        }
    }

    /// What the bridge is asked for when `request` starts. Next Up prepares
    /// the next episode's start from the same function, so what it prepares
    /// is what the start then asks for.
    func sessionStartRequest(
        for request: LoadRequest,
        resumePosition: Double?,
        allowNearEndResume: Bool
    ) -> PlaybackSessionBridge.StartRequest {
        let editions = editionMemory.choices(for: seriesProfileID)
        return PlaybackSessionBridge.StartRequest(
            contentId: request.contentId,
            preferredFileId: request.preferredFileId,
            edition: request.edition,
            rememberedEdition: editions.titles[request.contentId],
            seriesEditions: editions.series,
            preferredAudioTrackIndex: request.preferredAudioTrackIndex,
            trackSourceFileId: request.trackSourceFileId,
            viewingAudioLanguage: viewingAudioLanguage,
            viewingAudioSource: viewingAudioSource,
            seriesAudio: seriesTracks.choices(for: seriesProfileID, in: self).compactMapValues(\.audio),
            // Subtitles are never asked of the server at start: Vivid picks
            // and draws them itself once the engine lists its tracks.
            preferredSubtitleTrackIndex: -1,
            preferredProtocolV3SubtitleIndex: -1,
            initialSubtitlePreferences: nil,
            startFromBeginning: request.startFromBeginning,
            isShuffled: request.isShuffled,
            resumePosition: resumePosition,
            cardPosition: request.cardPosition,
            allowNearEndResume: allowNearEndResume,
            prefersLastUsedVersion: request.prefersLastUsedVersion,
            movieLimit: request.movieLimit,
            preferredQualityOverride: request.preferredQualityOverride,
            carriedBandwidthCap: request.carriedBandwidthCap,
            mobileDataQuality: request.startQuality.mobileData,
            // Emby and Jellyfin draw a bitmap pick into the video when they transcode.
            serverBurnInSubtitleIndex: serverBurnInCandidate(for: request),
            handoff: incomingHandoff?.snapshot,
            leavesNoTrace: leavesNoTrace
        )
    }

    /// Shows a failed load according to what started it. A viewer's own pick
    /// gets the full-screen Retry. Autoplay goes back to the Next Up postroll
    /// with `nextUpStartError`, so the viewer can try again or go back. A
    /// failed recovery ends at Retry too: its load has already disposed the
    /// old engine, so there's nothing left to play.
    private func handleBeginFreshLoadFailure(error: Error, origin: LoadOrigin) {
        isNextUpTransitioning = false
        let (message, shown) = PlaybackFailureText.describe(error)
        if skipFailedCinemaIntro(message) { return }
        // The preview has no Retry: Live moves on, or says what went wrong.
        if let programme, programme.isPreview {
            stopAfterRecoverableLoadFailure()
            programme.playerFailed(ProgrammeFailure(error), message: shown ?? PlaybackFailureText.localized(message))
            return
        }
        // A queue entry stays in place until playback starts. Retry the
        // same edition and picks rather than falling through to the series.
        if pendingQueueEntry != nil {
            finalizeTerminalPlaybackError(
                message, terminalReason: (error as? PlaybackV3TerminalFailure)?.reason, shown: shown
            )
            return
        }

        switch origin {
        case .userInitiated, .recovery, .resetReceiver:
            finalizeTerminalPlaybackError(
                message, terminalReason: (error as? PlaybackV3TerminalFailure)?.reason, shown: shown
            )
        case .autoplay:
            Self.logger.warning(
                "[CMP] beginFreshLoad recovered from autoplay failure: \(PlaybackFailureText.logReason(error), privacy: .public)"
            )
            // Only the engine dispose and the loading and playing flags are
            // shared with the Retry screen's teardown, and there's no
            // `error`: this surface stays recoverable.
            stopAfterRecoverableLoadFailure()
            // Drop the candidate episode so the panel shows its Finished state
            // with the start error, unless a shuffle offers the one after it.
            cancelNextUpFlow()
            // Neither is offered after a server or profile change, which
            // took Next Up away.
            let offersMore = loadScope == playbackQueue.scopeID
            nextUpStartError = offersMore ? shown ?? message : nil
            // A shuffle offers the episode after the one that failed, so one
            // unplayable episode doesn't end it. Autoplay stays off. So does
            // a channel, once it has left the failed one out.
            if let programme {
                programme.playerFailed(ProgrammeFailure(error), message: shown ?? PlaybackFailureText.localized(message))
                offerProgramme(offersMore ? programme.following : nil)
            } else {
                nextUpEpisode = offersMore ? shuffleSuccessor(of: lastLoadRequest?.contentId) : nil
            }
            nextUpAutoplayCancelled = true
            isLoadingNextUpEpisode = false
            showNextUpScreen = true
            nextUpScreenVideoEnded = true
            showNotice(
                title: String(localized: "Couldn't start the next episode"),
                message: shown ?? PlaybackFailureText.localized(message),
                tone: .warning,
                duration: 6
            )
        }
    }

    private func stopAfterRecoverableLoadFailure() {
        speedPickedWhileLoading = nil
        disposeVividPlayback()
        isLoading = false
        isPlaying = false
    }

    /// Ends the current item at the Retry screen and writes the "playback
    /// ended in failure" breadcrumb. A failed autoplay load goes back to
    /// Next Up instead and doesn't come through here. `terminalReason` is the
    /// reason code of a Silo start or re-plan that ended for good, from the
    /// server or from Vivid, recorded in place of one guessed from the
    /// message. `shown` is what the panel says when that isn't `message`
    /// itself (`PlaybackFailureText.describe`).
    func finalizeTerminalPlaybackError(_ message: String, terminalReason: String? = nil, shown: String? = nil) {
        if skipFailedCinemaIntro(message) { return }
        speedPickedWhileLoading = nil
        finishQueuedStart(started: false)
        #if DEBUG
        testRecorder?.record(.terminalError(message))
        #endif
        suppressNextUpForPlaybackFailure()
        #if os(iOS) || os(tvOS)
        // Recorded before teardown, while the position and plan still
        // describe the failed session.
        let failureToken = Self.playbackFailureToken(message: message, terminalReason: terminalReason)
        let failurePositionMs = PlaybackSessionBridge.diagnosticsPositionMilliseconds(currentTime)
        DiagTrace.breadcrumb(
            .essential,
            level: .error,
            category: .playback,
            tag: "Player",
            message: "playback ended in failure",
            attrs: [
                "reason": .string(failureToken),
                "play_method": .string(activeRouteLabel),
                // The same scale and rounding as the bridge's session
                // breadcrumbs, so a report's positions line up.
                "position_ms": .int(failurePositionMs),
            ]
        )
        AppHealthMonitor.playbackFailed(reason: failureToken, playMethod: activeRouteLabel, positionMs: failurePositionMs)
        #endif
        // Save the resume point before anything is torn down. The periodic
        // report runs every 10 seconds and is cancelled just below, so without
        // this the viewer resumes up to ten seconds before the failure. Sent
        // while `activePlaybackSessionId` is still set; best effort.
        flushPlaybackProgressNow(reason: "terminal_failure")
        progressTask?.cancel()
        progressTask = nil
        staleSessionRecoveryTask?.cancel()
        staleSessionRecoveryTask = nil
        disposeVividPlayback()
        activePlaybackSessionId = nil
        activePreparedProtocolV3 = nil
        error = shown ?? message
        isLoading = false
        isPlaying = false
        reportProgrammeFailure()
    }

    // MARK: Session renewal

    /// Starts a new session for the current item at `observedPosition` after
    /// the server lost the old one. Runs once per lost session; returns false
    /// only when there's nothing to renew.
    @discardableResult
    func attemptStaleSessionRenewal(reason: String, observedPosition: Double) -> Bool {
        guard !isDisposed, let lastLoadRequest else { return false }

        let generation = freshLoadGeneration
        let sessionID = activePlaybackSessionId
        let staleSessionId = sessionID ?? "unknown"
        if staleSessionRecoverySessionId == staleSessionId {
            return true
        }
        staleSessionRecoverySessionId = staleSessionId
        let resumePosition = observedPosition.isFinite ? max(0, observedPosition) : max(0, currentTime)
        let contentId = currentWatchDetail?.contentId ?? lastLoadRequest.contentId
        let durationHint = duration.isFinite && duration > 0
            ? duration
            : (currentSelectedVersion?.duration ?? 0)
        var renewal = lastLoadRequest.copyForRecovery(
            preferredFileId: currentSelectedVersion?.fileId ?? lastLoadRequest.preferredFileId,
            preferredAudioTrackIndex: resolvedAudioTrackIndexForResume(),
            preferredSubtitleTrackIndex: resolvedSubtitleTrackIndexForResume(),
            preferredSidecarSubtitleTrackId: resolvedSidecarSubtitleTrackIdForResume(),
            offlineDownloadId: nil,
            serverSubtitlesDisabled: hasDisabledServerSubtitlesForResume
        )
        renewal.keepsAutomaticSubtitles = !hasExplicitSubtitleChoice
        let renewalRequest = renewal

        Self.logger.warning(
            "Renewing stale playback session \(staleSessionId, privacy: .public) reason=\(reason, privacy: .public) position=\(resumePosition, privacy: .public)"
        )

        staleSessionRecoveryTask?.cancel()
        staleSessionRecoveryTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, !self.isDisposed else { return }
            // Silo ignores position 0 in session reports; a forced overwrite
            // would store it and clear the saved resume point.
            // Nothing on Live has one to save, even once it's been watched.
            if self.activePlaybackSessionId == sessionID, !self.leavesNoTrace, self.progressIsEligible(at: resumePosition),
               resumePosition > 0 {
                await self.syncRenewalProgress(contentId: contentId, position: self.placeToSave(at: resumePosition),
                                               duration: durationHint)
            }
            // A cancelled task no longer owns the handle. Release it before
            // beginFreshLoad cancels outstanding renewals.
            guard !Task.isCancelled else { return }
            self.staleSessionRecoveryTask = nil
            guard !self.isDisposed, self.freshLoadGeneration == generation,
                  self.activePlaybackSessionId == sessionID else { return }

            self.progressTask?.cancel()
            self.beginFreshLoad(
                request: renewalRequest,
                progressPosition: nil,
                resumePositionOverride: resumePosition,
                allowNearEndResume: true,
                origin: .recovery
            )
        }
        return true
    }

    private func syncRenewalProgress(contentId: String, position: Double, duration: Double) async {
        #if DEBUG
        if let sync = testRecorder?.syncRenewalProgress {
            await sync()
            return
        }
        #endif
        _ = await sessionBridge.syncProgress(
            contentId: contentId, position: position, duration: duration, forceOverwrite: true
        )
    }

    func isPlaybackSessionMissingMessage(_ message: String) -> Bool {
        let lowered = message.lowercased()
        return lowered.contains("playback_session_not_found")
            || lowered.contains("playback session not found")
    }

    /// A signed playback URL can come back as a bare 404 once its session has
    /// gone. That's renewed once at the current position before it counts as
    /// a missing file.
    ///
    /// Typed on purpose, not a search of the message for "404": only
    /// `sourceRefused` names the session's own source request, and only with
    /// no `underlyingDomain` is `underlyingCode` the origin's HTTP status. A
    /// text match tore down live sessions over a sidecar or segment 404, and
    /// never matched at all on a device in another language.
    func isExpiredPlaybackSessionSource(_ failure: PlaybackErrorInfo?) -> Bool {
        guard let failure,
              failure.kind == .sourceRefused,
              failure.underlyingDomain == nil,
              failure.underlyingCode == 404 else {
            return false
        }
        // Nothing to renew without a server session.
        return activePlaybackSessionId != nil
    }

    // MARK: Published state

    /// Resets everything the screens read about the current item, ready for
    /// a new load. A replan keeps this state (the HUD stays open through it);
    /// a new load closes the HUD and clears Next Up unless a Next Up hand-off
    /// is running.
    ///
    /// The `preferred*` indexes are the request's track picks, held until the
    /// engine lists its tracks. A subtitle index of -1 means Off.
    func resetPublishedLoadState(
        preferredAudioTrackIndex: Int?,
        preferredSubtitleTrackIndex: Int?,
        preferredSidecarSubtitleTrackId: Int64?,
        preferredProtocolV3SubtitleIndex: Int? = nil
    ) {
        isLoadingSubtitles = false
        isLoading = true
        error = nil
        noticeDismissTask?.cancel()
        noticeDismissTask = nil
        remoteDismissTask?.cancel()
        remoteDismissTask = nil
        activeNotice = nil
        remoteDismissToken = nil
        hideControlsTask?.cancel()
        nextUpPrefetchPending = false
        skipDebounceTask?.cancel()
        skipDebounceTask = nil
        seekFilterTimeoutTask?.cancel()
        seekFilterTimeoutTask = nil
        tearDownHoldSeek()
        isScrubbing = false
        scrubPreviewTime = currentTime
        scrubPreviewProvider.endInteraction()
        scrubPreviewImage = nil
        scrubPreviewImageSourceTime = nil
        seekOriginTime = nil
        seekTargetTime = nil
        setControlsVisible(false, cause: .newLoad)
        // The HUD describes the outgoing item, and on Apple TV the controls
        // host stays mounted through loading while this is set.
        isHUDPresented = false
        #if os(iOS)
        touchControlsPinned = false
        touchControlPressed = false
        #endif
        showNextUpScreen = isNextUpTransitioning
        if !isNextUpTransitioning {
            queuedNextUpEntry = nil
            nextProgramme = nil
            nextUpEpisode = nil
            nextUpOnDeckItems = []
        }
        isLoadingNextUpEpisode = false
        isLoadingNextUpOnDeck = false
        nextUpLookupError = nil
        nextUpStartError = nil
        nextUpCountdownSeconds = nil
        nextUpCountdownTotalSeconds = Self.nextUpCountdownDefaultSeconds
        nextUpScreenVideoEnded = false
        nextUpPresentationSource = .automatic
        nextUpAutoplayCancelled = false
        nextUpPromptDismissed = false
        audioTracks = []
        audioTracksAreCatalogueRows = false
        subtitleTracks = []
        remoteSubtitlesDidChange()
        chapters = []
        loadedIntroDBSegments = nil
        introRange = nil
        recapRange = nil
        creditsRange = nil
        introDBLookupTask?.cancel()
        introDBLookupTask = nil
        cancelPendingIntroAutoSkip()
        qualityOptions = [ApplePlaybackQuality.auto]
        activeQualityId = ApplePlaybackQuality.autoId
        activeBandwidthCap = .savedSetting
        isQualitySwitching = false
        qualitySwitchError = nil
        currentWatchDetail = nil
        currentSelectedVersion = nil
        activePreparedProtocolV3 = nil
        autoSkippedIntroKey = nil
        autoSkippedCreditsKey = nil
        autoSkipIntroCancelledKey = nil
        selectedAudioId = nil
        selectedSubtitleId = nil
        selectedSecondarySubtitleId = nil
        replaySubtitleSession = nil
        bufferedAheadSeconds = 0
        playbackReadAheadSeconds = nil
        cancelPlaybackStatsRefresh()
        playbackStatsCadence.reset()
        playbackStatsEpoch = nil
        playbackStats = .empty
        pendingServerRenderedSubtitleTrackId = nil
        serverTranscodeSubtitles = nil
        serverBurnInRows = []
        pendingAudioFfIndex = preferredAudioTrackIndex
        pendingSubtitleFfIndex = preferredSubtitleTrackIndex
        pendingSidecarSubtitleTrackId = preferredSidecarSubtitleTrackId
        hasExplicitSubtitleChoice = preferredSubtitleTrackIndex != nil
            || preferredSidecarSubtitleTrackId != nil
            || preferredProtocolV3SubtitleIndex != nil
        audioPickedForCurrentItem = false
        loadAudioOrdinal = nil
        prefsForCurrentItem = nil
        prefsResolvedForCurrentItem = false
    }

    // MARK: Reload intent

    /// Emby and Jellyfin: `fileID` is the file this load opens, so it's the
    /// one later reloads read their tracks from. When the carried picks came
    /// from another file (a quality change can choose one), their numbers
    /// name other tracks here and are dropped. The bridge has then chosen the
    /// audio by language, and the automatic subtitle pick runs again, with a
    /// track picked in this viewing still leading it. -1 names no track: it
    /// is Off, or an OpenSubtitles file restored after the load, and stays.
    func adoptTrackSource(fileID: Int) {
        guard let last = lastLoadRequest, last.offlineDownloadId == nil else { return }
        lastLoadRequest?.trackSourceFileId = fileID
        guard let source = last.trackSourceFileId ?? last.preferredFileId, source != fileID else { return }
        lastLoadRequest?.preferredAudioTrackIndex = nil
        pendingAudioFfIndex = nil
        viewingAudioSeedOrdinal = nil
        lastLoadRequest?.preferredSidecarSubtitleTrackId = nil
        // A copied request keeps the server file's number here too.
        lastLoadRequest?.preferredProtocolV3SubtitleIndex = nil
        pendingSidecarSubtitleTrackId = nil
        if let subtitle = last.preferredSubtitleTrackIndex, subtitle < 0 { return }
        lastLoadRequest?.preferredSubtitleTrackIndex = nil
        pendingSubtitleFfIndex = nil
        hasExplicitSubtitleChoice = false
    }

    /// The catalogue ordinal of the audio playing now, for a reload of the
    /// same item. A transcode can carry fewer audio tracks than the file, so
    /// its engine ordinal 0 isn't the file's first track; then the load's own
    /// audio is what's playing, as nothing else could be picked.
    func resolvedAudioTrackIndexForResume() -> Int? {
        if let ordinal = engineCatalogAudioOrdinal { return ordinal }
        // An older download's manifest lists no audio, so there's nothing for
        // the engine's tracks to line up with: its own ordinal stands.
        if (currentSelectedVersion?.audioTracks ?? []).isEmpty,
           let selected = audioTracks.first(where: { $0.trackId == selectedAudioId }),
           let ordinal = audioSelectionIndex(for: selected) {
            return ordinal
        }
        return activePreparedProtocolV3?.plan.selectedTracks.audio?.index
            ?? loadAudioOrdinal
            ?? lastLoadRequest?.preferredAudioTrackIndex
    }

    func subtitleUsesMovieTimeline(_ trackID: Int64?, slot: SubtitleSlot = .primary) -> Bool {
        vividPlaybackController.subtitleUsesMovieTimeline(appTrackID: trackID, slot: slot)
    }

    /// The embedded stream index of a subtitle a Silo plan renders from the
    /// file, when the selected picker row is that plan entry.
    static func selectedEmbeddedSubtitleIndexForResume(plan: PlaybackV3Plan?, selectedTrackID: Int64?) -> Int? {
        guard let plan,
              plan.subtitle.mode == PlaybackProtocolV3.SubtitleMode.render,
              let embedded = plan.subtitle.embedded,
              let selected = plan.selectedSubtitleInventoryItem,
              selectedTrackID == SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: selected.combinedIndex) else {
            return nil
        }
        return embedded.streamIndex
    }

    /// Whether the viewer turned subtitles off for this item. Before the
    /// engine lists its tracks, no selection can still mean a requested track
    /// that hasn't been found yet, so a pending pick isn't Off.
    static func serverSubtitlesDisabledForResume(
        selectedTrackID: Int64?, hasExplicitChoice: Bool,
        pendingEmbeddedIndex: Int?, pendingSidecarID: Int64?,
        pendingServerRenderedID: Int64? = nil
    ) -> Bool {
        hasExplicitChoice && selectedTrackID == nil
            && pendingSidecarID == nil && pendingServerRenderedID == nil
            && (pendingEmbeddedIndex ?? -1) < 0
    }

    var hasDisabledServerSubtitlesForResume: Bool {
        Self.serverSubtitlesDisabledForResume(
            selectedTrackID: viewerSubtitleId, hasExplicitChoice: hasExplicitSubtitleChoice,
            pendingEmbeddedIndex: pendingSubtitleFfIndex, pendingSidecarID: pendingSidecarSubtitleTrackId,
            pendingServerRenderedID: pendingServerRenderedSubtitleTrackId
        )
    }

    /// The embedded subtitle stream a reload asks for: an index, -1 for none
    /// (Off, or a subtitle file that's re-applied another way), or nil when
    /// nothing is known yet.
    func resolvedSubtitleTrackIndexForResume() -> Int? {
        if hasDisabledServerSubtitlesForResume { return -1 }
        // A reload carries the viewer's own selection, not a replay's track.
        let selectedSubtitleId = viewerSubtitleId
        if let index = Self.selectedEmbeddedSubtitleIndexForResume(
            plan: activePreparedProtocolV3?.plan, selectedTrackID: selectedSubtitleId
        ) {
            return index
        }
        // The ID space decides, not the row's metadata: a Silo picker row is
        // published in the sidecar space and carries its FFmpeg index only so
        // an embedded pick can be saved. Restoring it as an embedded index
        // would arm both identities for the same subtitle.
        if let selectedSubtitleId, SubtitleTrackIdSpace.isSidecar(selectedSubtitleId) {
            // A file Silo serves for one of the media file's own streams is
            // that stream: the reload finds it by stream index, in the stored
            // file or as Silo's file for it again. Silo still isn't asked.
            if let streamIndex = siloEmbeddedSubtitleStreams[selectedSubtitleId] { return streamIndex }
            // A Silo subtitle file picked on this device stays local; it's
            // re-applied after the reload rather than sent to Silo.
            if lazySubtitleSidecars[selectedSubtitleId] != nil { return -1 }
            // Emby and Jellyfin mount their subtitle files again with each
            // session, so the server stream index finds the same file.
            if activePreparedProtocolV3 == nil {
                return SubtitleTrackIdSpace.sidecarIndex(from: selectedSubtitleId)
            }
            // A Silo replacement load that failed after clearing its files
            // left the carried pick unapplied, so that pick is still the
            // intent. An explicit Off has already returned above.
            if let carried = Self.unappliedSubtitlePick(pendingSubtitleFfIndex) { return carried }
            // Silo sidecars are re-applied locally once the new session lists
            // its files; embedded subtitles stay off until then.
            return -1
        }
        if let selectedSubtitleId,
           let selected = subtitleTracks.first(where: { $0.trackId == selectedSubtitleId }),
           let ffIndex = selected.ffIndex {
            return ffIndex
        }
        // The same on Silo when the failed load had already cleared the
        // selection: nothing playing replaces the carried pick.
        if selectedSubtitleId == nil, activePreparedProtocolV3 != nil,
           let carried = Self.unappliedSubtitlePick(pendingSubtitleFfIndex) {
            return carried
        }
        if !subtitleTracks.isEmpty || lastLoadRequest?.preferredSubtitleTrackIndex == -1 {
            return -1
        }
        return lastLoadRequest?.preferredSubtitleTrackIndex
    }

    /// A held embedded subtitle pick no load has applied yet, or nil when
    /// there's none (nil) or it's Off (-1).
    static func unappliedSubtitlePick(_ pending: Int?) -> Int? {
        guard let pending, pending >= 0 else { return nil }
        return pending
    }

    /// The subtitle a Silo replan asks for: always none, because Vivid picks
    /// and draws subtitles itself.
    func resolvedProtocolV3SubtitleIndexForResume() -> Int? {
        -1
    }

    /// The sidecar subtitle a reload re-applies, if any.
    func resolvedSidecarSubtitleTrackIdForResume() -> Int64? {
        if hasDisabledServerSubtitlesForResume { return nil }
        // As above: the viewer's own selection, not a replay's track.
        let selectedSubtitleId = viewerSubtitleId
        // A Silo subtitle file picked on this device is never sent to Silo;
        // `loadVivid` re-applies it locally.
        if let selectedSubtitleId, lazySubtitleSidecars[selectedSubtitleId] != nil { return nil }
        if Self.selectedEmbeddedSubtitleIndexForResume(
            plan: activePreparedProtocolV3?.plan, selectedTrackID: selectedSubtitleId
        ) != nil { return nil }
        // A burn-in row has no file of its own; its stream index carries it.
        if isServerBurnInRow(selectedSubtitleId) { return nil }
        if let selectedSubtitleId, SubtitleTrackIdSpace.isSidecar(selectedSubtitleId) {
            return selectedSubtitleId
        }
        // Emby and Jellyfin: another subtitle has replaced the file this load
        // began with, which would otherwise be put back over it. While the
        // file is still waiting to be shown, what's selected is only the
        // stream's own default.
        if activePreparedProtocolV3 == nil, selectedSubtitleId != nil, pendingSidecarSubtitleTrackId == nil { return nil }
        return lastLoadRequest?.preferredSidecarSubtitleTrackId
    }

    /// Takes a Silo plan's tracks as the item's reload intent, so renewals
    /// and replans repeat what the server is rendering.
    func adoptProtocolV3RenewalIntent(from prepared: PreparedPlayback) {
        guard let protocolV3 = prepared.protocolV3,
              let lastLoadRequest,
              lastLoadRequest.offlineDownloadId == nil else {
            return
        }
        let adopted = lastLoadRequest.adoptingProtocolV3Intent(
            plan: protocolV3.plan,
            selectedVersion: prepared.selectedVersion,
            activeQualityId: prepared.activeQualityId,
            bandwidthCap: prepared.bandwidthCap
        )
        self.lastLoadRequest = adopted

        // The plan says which tracks are actually rendered. Arm it before the
        // new source lists its tracks, so container defaults and Auto can't
        // drift from what the server keeps through replans and renewals.
        let intent = Self.protocolV3PendingTrackIntent(plan: protocolV3.plan, request: adopted)
        pendingAudioFfIndex = intent.audioIndex
        // Subtitle selection belongs to the local decoder.
        pendingSidecarSubtitleTrackId = nil
        pendingServerRenderedSubtitleTrackId = nil

        // Adopting the server's plan doesn't turn an automatic choice into a
        // viewer's pick. A pick stays latched; an automatic choice can still
        // follow later policy changes.
        if hasExplicitSubtitleChoice {
            prefsForCurrentItem = nil
            prefsResolvedForCurrentItem = true
        }
    }

    // MARK: Stream requests

    /// The request the engine opens a session's stream with. Emby and
    /// Jellyfin build their own; Silo's resolves the plan's URL against the
    /// current server with the account's credentials, plus the profile
    /// headers on Silo's v2 API (refused when the signed-in account belongs to
    /// another server). A download's `file://` URL passes straight through.
    ///
    /// With `directGateway`, for a Silo plan on the direct path, the same
    /// plan URL and headers are resolved against the engine's loopback
    /// gateway instead of the server address, which also drops the saved
    /// address's path as the direct path requires. Nil when that gateway is
    /// no longer the running engine's, which the caller treats as a failed
    /// load and so as a replan onto the regular path.
    func makeStreamRequest(
        session: PlaybackSessionResponse,
        additionalHeaders: [String: String] = [:],
        requiresHeaderAuthenticatedMedia: Bool = false,
        allowsAuthorizedMediaOrigins: Bool = false,
        nativeApiMajor: Int? = nil,
        directGateway: SiloDirectGateway? = nil
    ) async -> StreamRequest? {
        // First of all: it's on another server, which gets its own key and
        // nothing of this one's.
        if let recording = RecordingPlayback.request(for: session) { return recording }
        if MediaServerProvider.active == .jellyfin, !session.streamUrl.hasPrefix("file://") {
            return await sessionBridge.jellyfinStreamRequest(sessionID: session.sessionId)
        }
        if MediaServerProvider.active == .emby, !session.streamUrl.hasPrefix("file://") {
            return await sessionBridge.embyStreamRequest(sessionID: session.sessionId)
        }
        let serverUrl = await VividAPI.shared.currentServerUrl()
        let auth = await TokenStore.shared.captureOrdinaryRequestAuth()
        var headers = additionalHeaders
        if nativeApiMajor == 2 {
            guard let accountServerURL = auth?.account.serverURL,
                  ServerRegistry.normalize(url: accountServerURL) == ServerRegistry.normalize(url: serverUrl) else {
                return nil
            }
            headers["X-Profile-Id"] = auth?.profileId
            headers["X-Profile-Token"] = auth?.profileToken
        }
        if let directGateway {
            return Self.directStreamRequest(
                rawURL: session.streamUrl,
                gateway: directGateway,
                isLive: SiloDirectConnection.shared.isLive(directGateway),
                headers: headers,
                accessToken: auth?.accessToken,
                nativeApiMajor: nativeApiMajor
            )
        }
        return StreamRequest.resolve(
            rawURL: session.streamUrl,
            serverURL: serverUrl,
            additionalHeaders: headers,
            accessToken: auth?.accessToken,
            requiresHeaderAuthenticatedMedia: requiresHeaderAuthenticatedMedia,
            // The caller knows the attempt's session, so a proxy URL naming
            // another one is refused rather than trusted.
            authorizedMediaOriginSessionId: allowsAuthorizedMediaOrigins ? session.sessionId : nil,
            nativeApiMajor: nativeApiMajor
        )
    }

    /// A direct plan's stream through the gateway: the plan's relative
    /// native v2 URL under `http://127.0.0.1:<port>/<secret>`, with the same
    /// headers the server address would get. Its `serverUrl` is the gateway
    /// base, so the plan's subtitle files and font bundles resolve under it
    /// too. Nil for a gateway that has stopped, a plan that isn't native v2,
    /// or anything but a relative `/api/v2/` media path: a proxy's absolute
    /// URL is never sent through the gateway.
    static func directStreamRequest(
        rawURL: String,
        gateway: SiloDirectGateway,
        isLive: Bool,
        headers: [String: String],
        accessToken: String?,
        nativeApiMajor: Int?
    ) -> StreamRequest? {
        guard isLive, nativeApiMajor == 2 else { return nil }
        return StreamRequest.resolve(
            rawURL: rawURL,
            serverURL: gateway.baseURL,
            additionalHeaders: headers,
            accessToken: accessToken,
            requiresHeaderAuthenticatedMedia: true,
            authorizedMediaOriginSessionId: nil,
            nativeApiMajor: 2
        )
    }

    /// The stream request for a freshly prepared item or replan, with the
    /// plan's headers and the features its attempt negotiated.
    func makeStreamRequest(for prepared: PreparedPlayback) async -> StreamRequest? {
        let protocolV3 = prepared.protocolV3
        return await makeStreamRequest(
            session: prepared.session,
            additionalHeaders: protocolV3?.plan.stream.headers ?? [:],
            requiresHeaderAuthenticatedMedia: protocolV3?.serverFeatures.contains(
                PlaybackProtocolV3.headerAuthenticatedMediaFeature
            ) == true,
            allowsAuthorizedMediaOrigins: protocolV3?.negotiatedAuthorizedMediaOrigins == true,
            nativeApiMajor: protocolV3?.plan.nativeApiMajor,
            directGateway: protocolV3?.directGateway
        )
    }

    /// The quality menu for a prepared item: the provider's own options, or
    /// Silo's available qualities.
    static func playbackQualityOptions(for prepared: PreparedPlayback) -> [ApplePlaybackQualityOption] {
        prepared.nativeQualityOptions ?? ApplePlaybackQuality.playbackOptions(
            serverQualities: prepared.protocolV3?.plan.availableQualities ?? [],
            fallbackVersion: prepared.selectedVersion
        )
    }

    /// A stable reason for the diagnostics breadcrumb. A Silo start or
    /// re-plan that ended for good carries a reason code, from the server
    /// (such as `routing_policy_unsatisfied`) or from Vivid (such as
    /// `invalid_replan`), and that code wins when it is a short snake_case
    /// token. Otherwise the reason is read from the message.
    static func playbackFailureToken(message: String, terminalReason: String? = nil) -> String {
        if let terminalReason, isDiagnosticsReasonCode(terminalReason),
           !messageReasonTokens.contains(terminalReason) {
            return terminalReason
        }
        let lowered = message.lowercased()
        if lowered.contains("timed out") || lowered.contains("timeout") { return "timeout" }
        if lowered.contains("404") || lowered.contains("not found") { return "not_found" }
        if lowered.contains("401") || lowered.contains("403") || lowered.contains("unauthorized") || lowered.contains("forbidden") {
            return "auth"
        }
        if lowered.contains("cancel") { return "cancelled" }
        if lowered.contains("decode") { return "decode" }
        if lowered.contains("remux") || lowered.contains("mux") { return "remux" }
        if lowered.contains("network") || lowered.contains("connection") { return "network" }
        return "playback_error"
    }

    /// The reasons read from a message. `AppHealthMonitor` treats some of
    /// them specially (it skips `cancelled`, and `network` and `timeout`
    /// while offline), so a terminal code with one of these names falls back
    /// to the message instead of borrowing that meaning.
    private static let messageReasonTokens: Set<String> = [
        "timeout", "not_found", "auth", "cancelled", "decode", "remux", "network", "playback_error",
    ]

    /// Lowercase letters, digits and underscores, starting with a letter and
    /// short enough for the diagnostics report's 32-character reason field.
    /// This limits the code to a short snake_case token; it checks the shape
    /// only, not what the token says.
    private static func isDiagnosticsReasonCode(_ value: String) -> Bool {
        guard let first = value.unicodeScalars.first, ("a"..."z").contains(first), value.count <= 32 else {
            return false
        }
        return value.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" }
    }
}
