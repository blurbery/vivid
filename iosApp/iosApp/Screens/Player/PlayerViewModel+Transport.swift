import Foundation
import OSLog

/// Play and pause, Retry, and quality: the viewer's choice and the automatic
/// step down when playback keeps stalling.
extension PlayerViewModel {
    // MARK: - Play, pause and retry

    /// Starts the last load again after an error, as a fresh session. That
    /// also copes with a server session that has been cleaned up meanwhile.
    ///
    /// Only the failure panel's Retry button and Next Up's Try Again call
    /// this, so it's the viewer's own start, stamped here: it plays through a
    /// hold on playback and ends it, as their Play does.
    func retry() {
        guard let last = lastLoadRequest else { return }
        noteViewer()
        let retryingQueueStart = failedQueueEntry?.contentId == last.contentId
        if retryingQueueStart, let entry = failedQueueEntry {
            playbackQueue.sessionChanged()
            guard playbackQueueScope == playbackQueue.scopeID, playbackQueue.canPresent else { return }
            if playbackQueue.entries.contains(where: { $0.id == entry.id }) {
                guard playbackQueue.reserve(entry.id) else { return }
                pendingQueueEntry = entry
                failedQueueEntry = nil
            }
        }
        Self.logger.info("Retrying playback for contentId=\(last.contentId, privacy: .public)")
        // An item that never played starts again as the viewer asked, whatever
        // Silo's plan or a recovery made of the load since: until then,
        // `currentTime` can be zero or the outgoing item's. Once it has, it resumes where it stopped (a
        // Play from Beginning would ignore `currentTime`) with the audio that
        // was playing, which may be a track switched to since.
        let resumesInPlace = hasStartedPlayback && !retryingQueueStart
        let intent = last.startIntent ?? .init(startFromBeginning: last.startFromBeginning)
        var request = last
        request.startFromBeginning = intent.startFromBeginning
        if resumesInPlace {
            request = last.resumingInPlace()
            request.preferredAudioTrackIndex = resolvedAudioTrackIndexForResume()
            request.audioRestoredFromPlayback = request.preferredAudioTrackIndex != nil
        }
        beginFreshLoad(
            request: request,
            progressPosition: currentTime,
            resumePositionOverride: resumesInPlace ? currentTime : intent.resumePosition,
            allowNearEndResume: resumesInPlace || intent.allowsNearEndResume,
            stepsBack: !resumesInPlace && intent.stepsBack,
            startOrigin: .viewer(VividPlaybackHold.shared.viewerStamp())
        )
    }

    func togglePlayPause(revealedBy cause: PlayerControlsCause = .control) {
        #if os(tvOS)
        if playFromChosenTime() { return }
        #endif
        // The engine's pause callback is the only writer of `isPlaying`, so
        // the controls can't drift from the real state on an error path.
        if isPlaying {
            vividPlaybackController.pause()
            prismNote(.pause)
        } else {
            // The Play button, a gesture, the keyboard and the Siri Remote
            // all come through here: the viewer's Play, which ends a hold.
            vividPlaybackController.play()
            prismNote(.play)
        }
        scheduleHideControls(revealedBy: cause)
    }

    #if os(tvOS)
    /// Select entering the timeline, as in Apple's player: pause at once and
    /// keep the full transport up. When the controls were hidden,
    /// `TVPlayerControls` takes a separate request to focus the scrubber.
    func pauseForTimelineSelection() {
        guard !isLoading, !hasReachedEndOfFile else { return }
        if isPlaying {
            vividPlaybackController.pause()
            prismNote(.pause)
        }
        pinControlsVisible()
    }
    #endif

    // MARK: - Quality

    func switchQuality(_ qualityId: String) {
        // From here the quality is the viewer's, whatever heat asked for.
        // Picking the capped mode heat's transcode is already playing changes
        // no stream, so the switch below does nothing: the mode's buffering
        // fallback is armed here, as picking it would have, in place of
        // whichever mode the viewing had before heat stepped in.
        if let asked = heatTranscode, asked.isStillHeatsChoice,
           asked.contentId == currentWatchDetail?.contentId,
           let mode = PlaybackFallbackMode(rawValue: qualityId), mode.rawValue == activeQualityId {
            playbackFallbackMode = mode
            playbackFallbackGate = PlaybackFallbackGate()
        }
        heatTranscode?.isStillHeatsChoice = false
        performQualitySwitch(qualityId, isFallback: false)
    }

    /// Steps quality down once playback has stalled for long enough, when the
    /// viewer chose a fallback mode. Fed by every buffering change.
    func updateQualityFallback(buffering: Bool) {
        updateDirectStallWatch(buffering: buffering)
        let eligible = canUseQualityFallback
        playbackFallbackGate.update(buffering: buffering, eligible: eligible,
                                    now: ProcessInfo.processInfo.systemUptime)
        guard buffering, eligible, !playbackFallbackGate.consumed else {
            qualityFallbackTask?.cancel()
            qualityFallbackTask = nil
            return
        }
        guard qualityFallbackTask == nil else { return }
        let epoch = activeVividLoadEpoch
        qualityFallbackTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(PlaybackFallbackGate.delay)) } catch { return }
            guard let self, !Task.isCancelled, self.activeVividLoadEpoch == epoch else { return }
            self.qualityFallbackTask = nil
            guard let mode = self.playbackFallbackMode,
                  self.playbackFallbackGate.consumeIfReady(
                      now: ProcessInfo.processInfo.systemUptime, eligible: self.canUseQualityFallback
                  ) else { return }
            self.performQualitySwitch(mode.fallbackID, isFallback: true)
        }
    }

    // MARK: - Silo direct path

    /// How long a plan on Silo's direct path may buffer in settled playback
    /// before the title is moved to the regular path.
    static let directStallSeconds: Double = 8
    /// How long a plan on the direct path may take to open before the
    /// engine is asked whether its path is still there, and how often it is
    /// asked after that.
    static let directStartCheckSeconds: Double = 15
    static let directStartRecheckSeconds: Double = 5
    /// How long a path the engine reports as down is given to come back
    /// before a slow start is ended over it. It is just past the engine's
    /// own limit for a request on a dead path, so a path that is still down
    /// then has already failed the open by itself.
    nonisolated static let directStartConfirmSeconds: Double = 4

    /// Moves a title off Silo's direct path when it buffers for
    /// `directStallSeconds` in settled playback: a path that has gone quiet
    /// rather than failed. The replan is a failure recovery, so the bridge
    /// sends it without a transport and Silo answers with the same plan on
    /// the regular path. Fed by every buffering change; does nothing for a
    /// plan that isn't on the direct path.
    func updateDirectStallWatch(buffering: Bool) {
        guard buffering, activePreparedProtocolV3?.directGateway != nil, canWatchDirectStall else {
            directStallTask?.cancel()
            directStallTask = nil
            return
        }
        guard directStallTask == nil else { return }
        let epoch = activeVividLoadEpoch
        directStallTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(Self.directStallSeconds)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.directStallTask = nil
            guard self.activeVividLoadEpoch == epoch, self.activePreparedProtocolV3?.directGateway != nil,
                  self.canWatchDirectStall else { return }
            Self.logger.warning("Direct path stalled; replanning on the regular path")
            self.attemptProtocolV3Replan(
                position: self.currentTime,
                classification: PlaybackSessionBridge.directStallClassification,
                message: "Playback on the direct connection stalled."
            )
        }
    }

    /// Settled streaming playback with nothing else in flight and under a
    /// second of buffer left: the same conditions the quality fallback
    /// waits for, without the ones about quality.
    private var canWatchDirectStall: Bool {
        !isDisposed && isPlaying
            && !vividPlaybackController.isAirPlayHandOffEngaged
            && activeVividLoadEpoch != nil && startedVividLoadEpoch == activeVividLoadEpoch
            && committedProtocolV3LoadEpoch != nil
            && lastLoadRequest?.offlineDownloadId == nil
            && !isScrubbing && seekTargetTime == nil && !isQualitySwitching
            && protocolV3ReplanTask == nil && error == nil
            && !hasReachedEndOfFile && !showNextUpScreen
            && bufferedAheadSeconds < 1
    }

    /// Watches a plan on the direct path while it opens. A slow start is not
    /// a dead path: a server may hold the first request while a transcode
    /// starts, and the engine itself fails a request on a dead path within
    /// seconds and allows thirty for headers. So this never gives up on time
    /// alone. From `directStartCheckSeconds` on it asks the engine, and only
    /// when the engine has no direct path, twice in a row a few seconds
    /// apart, is the gateway reported as failed.
    /// That stops the engine and closes its connections, the open fails at
    /// once, and the load's own recovery replans onto the regular path.
    /// While the engine says the path is healthy the load is left to open or
    /// to fail in its own time, exactly as on the regular path.
    func watchDirectStart(gateway: SiloDirectGateway, loadEpoch: VividPlaybackController.LoadEpoch) {
        directStartWatchTask?.cancel()
        directStartWatchTask = Task { @MainActor [weak self] in
            var wait = Self.directStartCheckSeconds
            var pathWasDown = false
            while true {
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                guard let self, !Task.isCancelled, !self.isDisposed,
                      self.activeVividLoadEpoch == loadEpoch,
                      self.establishedVividLoadEpoch != loadEpoch else { return }
                let evidence = await SiloDirectConnection.shared.pathEvidence(for: gateway)
                guard !Task.isCancelled, self.activeVividLoadEpoch == loadEpoch,
                      self.establishedVividLoadEpoch != loadEpoch else { return }
                switch Self.directStartVerdict(evidence, pathWasDown: pathWasDown) {
                case .keepWaiting:
                    pathWasDown = false
                    wait = Self.directStartRecheckSeconds
                case .confirm:
                    pathWasDown = true
                    wait = Self.directStartConfirmSeconds
                case .alreadyStopped:
                    return
                case .giveUp:
                    Self.logger.warning("Direct path lost while opening; closing its gateway")
                    SiloDirectDiagnostics.shared.playbackLeftDirect(reason: .startStalled, classification: nil)
                    SiloDirectConnection.shared.noteDirectFailure(gateway, reason: .startStalled)
                    return
                }
            }
        }
    }

    enum DirectStartVerdict: Equatable {
        case keepWaiting, confirm, giveUp, alreadyStopped
    }

    /// What a start that is taking a while does with the engine's answer.
    /// A path is given up on only when two checks in a row found it down: a
    /// network change drops it for a moment, and one reading taken in that
    /// moment must not end a start that is merely slow.
    nonisolated static func directStartVerdict(
        _ evidence: SiloDirectPathEvidence, pathWasDown: Bool = true
    ) -> DirectStartVerdict {
        switch evidence {
        // An engine error with the path still direct may have nothing to do
        // with this load, and the engine times a held request out itself.
        case .healthy, .transportFailed: .keepWaiting
        case .gone: .alreadyStopped
        case .pathDown: pathWasDown ? .giveUp : .confirm
        }
    }

    /// A stall counts towards a fallback only during settled streaming
    /// playback with a lower quality to go to and nothing else in flight,
    /// with more than ten seconds of the item and under a second of buffer
    /// left.
    private var canUseQualityFallback: Bool {
        playbackFallbackMode != nil && !isDisposed && isPlaying
            // A slow direct path is left for the regular one first (see
            // `updateDirectStallWatch`); quality only steps down for a stall
            // on the path the server measures.
            && activePreparedProtocolV3?.directGateway == nil
            // An AirPlay receiver fetches its own stream; Lucid's quality
            // isn't what's stalling.
            && !vividPlaybackController.isAirPlayHandOffEngaged
            && playbackFallbackMode?.isActive(qualityID: activeQualityId) == true
            && activeVividLoadEpoch != nil && startedVividLoadEpoch == activeVividLoadEpoch
            && !isAudioOnlyVividLoad && lastLoadRequest?.offlineDownloadId == nil
            && qualityOptions.contains(where: { !$0.isAuto && !$0.isOriginal })
            && !isScrubbing && seekTargetTime == nil && !isQualitySwitching
            && protocolV3ReplanTask == nil && error == nil
            && !hasReachedEndOfFile && !showNextUpScreen
            && (duration <= 0 || duration - currentTime > 10)
            && bufferedAheadSeconds < 1
    }

    // MARK: - Device heat

    /// Asks for a 1080p transcode when the device is hot (`.serious` or
    /// worse) and a larger picture is being decoded on the processor, which
    /// is the work heating it. Once per item, and only for a stream with a
    /// lower quality to go to; `PlaybackHeatPolicy` has the rule. The file
    /// stays the one playing, as in a buffering fallback, and the change
    /// isn't carried to the next episode. Called on the progress tick, so
    /// it answers within ten seconds.
    ///
    /// The change is an ordinary quality change once asked for: if the
    /// server can't deliver it, playback ends as a failed quality change
    /// does.
    func respondToDeviceHeat() {
        let reading = heatReading()
        guard reading.isHot else { return }
        let contentId = currentWatchDetail?.contentId
        let engine = vividEngine
        let playback = PlaybackHeatPolicy.Playback(
            videoDecoder: engine.activeVideoDecoder,
            videoWidth: Int(engine.sourceVideoWidth),
            videoHeight: Int(engine.sourceVideoHeight),
            canChangeQuality: canChangeQualityForHeat,
            remainingSeconds: duration.isFinite && duration > 0 ? duration - currentTime : nil,
            alreadyAsked: contentId != nil && heatTranscode?.contentId == contentId
        )
        guard let contentId, PlaybackHeatPolicy.action(reading: reading, playback: playback) == .requestTranscode else {
            return
        }
        heatTranscode = PlaybackHeatPolicy.Asked(
            contentId: contentId, priorQualityId: activeQualityId, priorBandwidthCap: activeBandwidthCap)
        Self.logger.warning(
            "Device is hot (\(reading.thermalToken, privacy: .public)); asking for a 1080p transcode of a software-decoded \(playback.videoWidth)x\(playback.videoHeight) picture"
        )
        #if os(iOS) || os(tvOS)
        DiagTrace.breadcrumb(
            .essential,
            level: .warning,
            category: .playback,
            tag: "Player",
            message: "device heat asked for a transcode",
            attrs: [
                "thermal_state": .string(reading.thermalToken),
                "low_power": .bool(reading.isLowPowerModeEnabled),
                "video_width": .int(playback.videoWidth),
                "video_height": .int(playback.videoHeight),
                "play_method": .string(activeRouteLabel),
                "quality": .string(PlaybackHeatPolicy.transcodeQualityId),
            ]
        )
        #endif
        performQualitySwitch(PlaybackHeatPolicy.transcodeQualityId, isFallback: true)
        // The viewer didn't ask for this, so a change refused on the spot
        // isn't left in the quality menu as theirs to try again.
        if !isQualitySwitching { qualitySwitchError = nil }
    }

    /// A stream that has shown its picture, with a lower quality to go to
    /// and nothing else in flight: no load, seek, quality change, replan,
    /// session renewal or credential reload, and not while buffering. A
    /// download, an AirPlay receiver's own stream and audio-only playback
    /// have no transcode to ask for. Nor has a viewing already on the 1080p
    /// or 720p mode: the server was asked for that size and has answered,
    /// so asking again would change nothing.
    var canChangeQualityForHeat: Bool {
        let cappedAtOrBelowTarget = [PlaybackFallbackMode.fullHD, .hd]
            .contains { $0.isActive(qualityID: activeQualityId) }
        return !isDisposed && isPlaying && !isBuffering && !cappedAtOrBelowTarget
            && staleSessionRecoveryTask == nil && authenticationReloadGeneration == nil
            && !vividPlaybackController.isAirPlayHandOffEngaged
            && activeVividLoadEpoch != nil && startedVividLoadEpoch == activeVividLoadEpoch
            && !isAudioOnlyVividLoad && lastLoadRequest?.offlineDownloadId == nil
            && qualityOptions.contains(where: { !$0.isAuto && !$0.isOriginal })
            && !isLoading && !isScrubbing && seekTargetTime == nil && !isQualitySwitching
            && protocolV3ReplanTask == nil && error == nil
            && !hasReachedEndOfFile && !showNextUpScreen
    }

    /// Silo asks the server for a replan at the new quality. Emby, Jellyfin
    /// and direct play reload the same file and tracks at the current
    /// position.
    private func performQualitySwitch(_ qualityId: String, isFallback: Bool) {
        let resolvedQualityId = activePreparedProtocolV3 == nil
            ? ApplePlaybackQuality.normalizeStoredId(qualityId)
            : ApplePlaybackQuality.protocolV3QualityId(qualityId)
        // A receiver given Quality in place of a Mobile Data choice already
        // plays the quality its menu ticks. Taking that tap for a change would
        // give Lucid the receiver's quality when it takes the title back.
        if vividPlaybackController.isAirPlayHandOffEngaged, airPlayReceiverSavedQuality != nil,
           resolvedQualityId == activeQualityId {
            qualitySwitchError = nil
            return
        }
        // Tapping the quality already playing isn't a new choice, and nor is
        // one that's refused: each path below notes the pick once it stands.
        let isViewersPick = !isFallback && resolvedQualityId != activeQualityId
        // Picking a different fallback mode counts as a change even when it
        // resolves to the quality already playing.
        let changesFallbackMode = !isFallback && playbackFallbackMode != nil
            && resolvedQualityId != playbackFallbackMode?.rawValue
        guard resolvedQualityId != activeQualityId || qualitySwitchError != nil || changesFallbackMode else { return }

        qualityFallbackTask?.cancel()
        qualityFallbackTask = nil
        if !isFallback {
            playbackFallbackMode = PlaybackFallbackMode(rawValue: qualityId)
            playbackFallbackGate = PlaybackFallbackGate()
        }
        #if os(iOS)
        if vividPlaybackController.isAirPlayHandOffEngaged {
            // An AirPlay receiver has the title: it gets a new stream at this
            // quality, which Lucid also uses when it takes the title back.
            airPlayChangeKind = .quality
            if isViewersPick { lastLoadRequest?.startQuality.isViewersPick = true }
            lastLoadRequest?.preferredQualityOverride = resolvedQualityId
            lastLoadRequest?.carriedBandwidthCap = nil
            activeQualityId = resolvedQualityId
            qualitySwitchError = nil
            restartAirPlayReceiverIfHandedOff()
            return
        }
        #endif

        let target = currentTime.isFinite ? max(0, currentTime) : 0
        isQualitySwitching = true
        qualitySwitchError = nil
        setControlsVisible(true, cause: .qualitySwitch)
        hideControlsTask?.cancel()

        if activePreparedProtocolV3 != nil {
            let replanStarted = attemptProtocolV3Replan(
                position: target,
                classification: "quality_changed",
                message: "User selected playback quality \(resolvedQualityId).",
                operation: PlaybackProtocolV3.ReplanOperation.qualityChange,
                qualityPreference: resolvedQualityId,
                completesQualitySwitch: true,
                onCommitted: { [weak self] in
                    if isViewersPick { self?.lastLoadRequest?.startQuality.isViewersPick = true }
                }
            )
            if !replanStarted {
                // The refusal already cleared `isQualitySwitching`; without a
                // message the menu just snapped back to the old quality.
                isQualitySwitching = false
                qualitySwitchError = String(localized: "Couldn't change quality right now. Try again.")
            }
            return
        }

        guard var request = lastLoadRequest, request.offlineDownloadId == nil else {
            isQualitySwitching = false
            qualitySwitchError = String(localized: "Quality selection is unavailable for offline playback.")
            return
        }
        if isViewersPick {
            lastLoadRequest?.startQuality.isViewersPick = true
            request.startQuality.isViewersPick = true
        }
        request = request.copyForRecovery(
            preferredFileId: isFallback ? (currentSelectedVersion?.fileId ?? request.preferredFileId) : request.preferredFileId,
            preferredAudioTrackIndex: resolvedAudioTrackIndexForResume(),
            preferredSubtitleTrackIndex: resolvedSubtitleTrackIndexForResume(),
            preferredSidecarSubtitleTrackId: resolvedSidecarSubtitleTrackIdForResume(),
            offlineDownloadId: nil,
            serverSubtitlesDisabled: hasDisabledServerSubtitlesForResume
        )
        request.preferredQualityOverride = resolvedQualityId
        request.keepsAutomaticSubtitles = !hasExplicitSubtitleChoice
        // A new choice works out its own cap; one carried from earlier
        // playback must not apply to it.
        request.carriedBandwidthCap = nil
        // The viewer's pick or an automatic step down, this reload isn't a
        // Play: it starts playing as before, and opens paused while playback
        // is held (the load's default start origin).
        beginFreshLoad(
            request: request,
            progressPosition: target,
            finalizeCurrentSession: true,
            resumePositionOverride: target,
            allowNearEndResume: true
        )
    }
}
