import Foundation
import OSLog

/// Skips, scrubbing, the Apple TV hold-to-seek session and the seek commit
/// they all end in.
///
/// Every seek goes through `commitSeek`, which moves the playhead straight
/// away and holds back stale clock reports until the engine lands. A target
/// the loaded stream can't reach (outside a re-anchored Silo transport)
/// replans on the server or reloads at that position.
extension PlayerViewModel {
    // MARK: - Skips

    func skipForward(_ seconds: Double = 30, revealingControls: Bool = true) {
        guard !hasReachedEndOfFile else { return }
        Self.logger.info(
            "[CMP-SEEK] skip forward requested seconds=\(seconds, privacy: .public) current=\(self.currentTime, privacy: .public) preview=\(self.scrubPreviewTime, privacy: .public) isScrubbing=\(self.isScrubbing, privacy: .public)"
        )
        queueSkipDebounce(delta: seconds)
        if revealingControls || showControls {
            scheduleHideControls()
        }
    }

    func skipBackward(_ seconds: Double = 10, revealingControls: Bool = true) {
        guard !hasReachedEndOfFile else { return }
        Self.logger.info(
            "[CMP-SEEK] skip backward requested seconds=\(seconds, privacy: .public) current=\(self.currentTime, privacy: .public) preview=\(self.scrubPreviewTime, privacy: .public) isScrubbing=\(self.isScrubbing, privacy: .public)"
        )
        queueSkipDebounce(delta: -seconds)
        if revealingControls || showControls {
            scheduleHideControls()
        }
    }

    func skipIntro() {
        noteViewer()
        PlaybackTrialTrace.controlEvent("skip_intro_action", fields: "has_range=\(activeIntroSkipRange != nil) loading=\(isLoading)")
        guard let introRange = activeIntroSkipRange else { return }
        if let key = currentIntroSkipKey(for: introRange) {
            autoSkippedIntroKey = key
        }
        cancelPendingIntroAutoSkip()
        seekTo(seconds: introRange.end, revealingControls: false)
    }

    func skipCredits() {
        noteViewer()
        PlaybackTrialTrace.controlEvent("skip_credits_action", fields: "has_range=\(creditsRange != nil) loading=\(isLoading)")
        guard let creditsRange else { return }
        // Credits that hand over to Next Up open it and play on in the mini
        // player, rather than ending the episode on a paused frame.
        if openNextUpForCredits() { return }
        if let key = currentCreditsSkipKey(for: creditsRange) {
            autoSkippedCreditsKey = key
        }
        performCreditsSkip(to: creditsRange.end)
    }

    func cancelIntroAutoSkip() {
        noteViewer()
        if let introRange = activeIntroSkipRange,
           let key = currentIntroSkipKey(for: introRange) {
            autoSkipIntroCancelledKey = key
            Self.logger.info("[CMP-MARKERS] cancelled auto-skip intro key=\(key, privacy: .public)")
        }
        cancelPendingIntroAutoSkip()
    }

    /// Adds a skip to the preview and restarts a trailing 200 ms timer, so a
    /// burst of presses becomes a single seek once they stop. Seeking on the
    /// first press and again at the end made the picture jump twice.
    private func queueSkipDebounce(delta: Double) {
        noteViewer()
        guard !DeviceHandoff.shared.blocksSenderSeek(self) else { return }
        if skipDebounceTask == nil {
            // A press that moves a scrub's preview isn't a skip from the
            // playhead, so it doesn't count as one for replay subtitles.
            skipBurstBeganMidScrub = isScrubbing
            // Taken at the first press: playback moves on while the presses
            // are gathered, which would stretch a full minute's skip past
            // the limit.
            skipBurstOrigin = currentTime
        }
        let base = isScrubbing ? scrubPreviewTime : currentTime
        let cap = duration > 0 ? duration : base + abs(delta)
        let target = max(0, min(base + delta, cap))

        isScrubbing = true
        scrubPreviewTime = target
        // A skip press shows its target time only. A still would flash up
        // and vanish with every press, so none is asked for.
        Self.logger.info(
            "[CMP-SEEK] skip debounce queued delta=\(delta, privacy: .public) base=\(base, privacy: .public) target=\(target, privacy: .public) duration=\(self.duration, privacy: .public)"
        )

        skipDebounceTask?.cancel()
        skipDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: self?.skipDebounceNanos ?? 200_000_000)
            guard !Task.isCancelled, let self else { return }
            Self.logger.info(
                "[CMP-SEEK] skip debounce commit target=\(self.scrubPreviewTime, privacy: .public) current=\(self.currentTime, privacy: .public)"
            )
            let origin = self.skipBurstOrigin
            let isSkipFromPlayhead = !self.skipBurstBeganMidScrub
            let reloadsPlayback = self.commitSeek(
                to: self.scrubPreviewTime, source: "skipDebounce", keepsReplaySubtitles: isSkipFromPlayhead)
            self.skipDebounceTask = nil
            if isSkipFromPlayhead {
                self.replaySubtitlesAfterSkip(from: origin, to: self.currentTime, seekReloadsPlayback: reloadsPlayback)
            }
        }
    }

    /// Drops a pending skip, so it can't commit behind a newer seek.
    private func cancelSkipDebounce() {
        skipDebounceTask?.cancel()
        skipDebounceTask = nil
    }

    // MARK: - Hold to seek (Apple TV)

    /// Enters continuous seek mode. The rate starts at 1x in the arrow's
    /// direction and ramps 2x, 4x, 8x over about four seconds unless the
    /// viewer steers it with Left and Right. The session outlasts the press:
    /// Select commits it and Menu cancels it.
    ///
    /// Doesn't schedule the auto-hide: the focus sink has to stay in place
    /// so the following presses reach the player rather than the scrubber
    /// or the transport buttons.
    func beginHoldSeek(forward: Bool) {
        noteViewer()
        guard !DeviceHandoff.shared.blocksSenderSeek(self) else { return }
        guard !hasReachedEndOfFile, !isHoldSeeking else { return }
        Self.logger.info(
            "[CMP-SEEK] hold seek begin direction=\(forward ? "forward" : "backward", privacy: .public) current=\(self.currentTime, privacy: .public)"
        )
        cancelSkipDebounce()

        holdSeekRate = forward ? 1 : -1
        // Always start from the live playhead, not a skip preview that never
        // landed.
        scrubPreviewTime = currentTime
        isScrubbing = true
        scrubPreviewProvider.begin(atSourceTime: scrubPreviewTime)

        holdSeekTask?.cancel()
        holdSeekTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let rate = self.holdSeekRate
                if rate == 0 { break }
                let step = Self.holdSeekBaseStep * Double(rate)
                let cap = self.duration > 0 ? self.duration : self.scrubPreviewTime + abs(step)
                self.scrubPreviewTime = max(0, min(self.scrubPreviewTime + step, cap))
                self.scrubPreviewProvider.request(atSourceTime: self.scrubPreviewTime)
                try? await Task.sleep(nanoseconds: Self.holdSeekTickNanos)
            }
        }

        startHoldSeekAutoRamp()
    }

    /// Steps the rate along `seekRates`; a positive `delta` moves forward.
    /// Stops the automatic ramp, since the viewer is now steering.
    func adjustHoldSeekRate(delta: Int) {
        guard isHoldSeeking else { return }
        holdSeekAutoRampTask?.cancel()
        holdSeekAutoRampTask = nil
        guard let index = Self.seekRates.firstIndex(of: holdSeekRate) else { return }
        holdSeekRate = Self.seekRates[max(0, min(Self.seekRates.count - 1, index + delta))]
    }

    /// Seeks to the preview and leaves seek mode. The auto-hide follows, so
    /// the landed position shows on the timeline briefly.
    func commitHoldSeek() {
        guard isHoldSeeking else { return }
        Self.logger.info(
            "[CMP-SEEK] hold seek commit target=\(self.scrubPreviewTime, privacy: .public) current=\(self.currentTime, privacy: .public)"
        )
        tearDownHoldSeek()
        commitSeek(to: scrubPreviewTime, source: "holdSeek")
        scheduleHideControls()
    }

    /// Leaves seek mode without moving the playhead.
    func cancelHoldSeek() {
        guard isHoldSeeking else { return }
        tearDownHoldSeek()
        cancelScrub()
    }

    /// Raises the rate's size to 2, 4 and then 8, 1.2 seconds apart, keeping
    /// its direction.
    private func startHoldSeekAutoRamp() {
        holdSeekAutoRampTask?.cancel()
        holdSeekAutoRampTask = Task { @MainActor [weak self] in
            for magnitude in [2, 4, 8] {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard !Task.isCancelled, let self else { return }
                let current = self.holdSeekRate
                guard current != 0 else { return }
                self.holdSeekRate = current > 0 ? magnitude : -magnitude
            }
        }
    }

    func tearDownHoldSeek() {
        holdSeekTask?.cancel()
        holdSeekTask = nil
        holdSeekAutoRampTask?.cancel()
        holdSeekAutoRampTask = nil
        holdSeekRate = 0
    }

    // MARK: - Commit

    /// Seeks to `target` (clamped to the item) and returns true when the
    /// loaded stream can't reach it, so a replan or reload takes over.
    ///
    /// `currentTime` moves to the target at once, and clock reports nearer
    /// the old position than the target are dropped until one crosses the
    /// midpoint, or for five seconds at most. Without that the timeline
    /// jumps back between the seek and the first report after it. Back-to-
    /// back seeks work because the origin is the previous optimistic target.
    ///
    /// Only a skip keeps replay subtitles going. Any other seek (a scrub, a
    /// chapter, a marker, a remote command) is the viewer moving elsewhere,
    /// so it ends them.
    @discardableResult
    func commitSeek(
        to target: Double, source: String = "unspecified", keepsReplaySubtitles: Bool = false,
        scrubResume: PlaybackStartOrigin? = nil
    ) -> Bool {
        if let incomingHandoff {
            DeviceHandoff.shared.cancel(id: incomingHandoff.requestID)
            return false
        }
        guard !DeviceHandoff.shared.blocksSenderSeek(self) else {
            cancelScrub()
            return false
        }
        DeviceHandoff.shared.cancelSender(self)
        if !keepsReplaySubtitles {
            endReplaySubtitles(restoringSelection: true, reason: "seek")
        }
        pendingUnexpectedEndEpoch = nil
        #if os(iOS)
        if vividPlaybackController.isAirPlayHandOffEngaged { airPlayChangeKind = .seek }
        #endif
        let clampedTarget = duration > 0 ? min(max(0, target), duration) : max(0, target)
        let requiresReplan: Bool
        if vividPlaybackController.isAirPlayHandOffEngaged {
            // The receiver's stream covers the title, so its seeks stay local.
            requiresReplan = false
        } else if let timeline = vividPlaybackController.activeSpec?.timeline,
           case .local = timeline.seekDisposition(forSourceTime: clampedTarget) {
            requiresReplan = false
        } else {
            requiresReplan = true
        }

        Self.logger.info(
            "[CMP-SEEK] commit requested source=\(source, privacy: .public) target=\(clampedTarget, privacy: .public) current=\(self.currentTime, privacy: .public) route=\(self.activeRouteLabel, privacy: .public) replan=\(requiresReplan, privacy: .public)"
        )
        hasReachedEndOfFile = false
        sleepTimerStoppedPlayback = false
        forgetPausedPlace()
        // Wherever the viewer goes is their place now. A skip the player makes
        // by itself, over the last of an intro, isn't their choice.
        if !playerActsAlone { resumeStepBack = nil }
        if Self.prismReportsSeek(source: source) {
            prismNote(.seek(to: clampedTarget))
        }
        seekOriginTime = currentTime
        seekTargetTime = clampedTarget
        currentTime = clampedTarget
        if !hasStartedPlayback,
           activeVividLoadEpoch != nil || protocolV3ReplanTask != nil || freshLoadTask != nil {
            // The latest choice wins, over a Play from Beginning too: should
            // the item fail before its first picture, Retry opens here.
            lastLoadRequest?.startIntent = .init(resumePosition: clampedTarget, allowsNearEndResume: true)
        }
        scrubPreviewTime = clampedTarget
        isScrubbing = false
        scrubPreviewProvider.endInteraction()

        // A reset rebuild owns this target even when it has to wait
        // for the Picture in Picture cover to return.
        // A same-route replacement has no usable core until it opens.
        // Queue these seeks too, including local seeks on downloads.
        let awaitingReplacement = resetRebuildSeek?.generation == streamLoadGeneration
            && (resetRebuildSeek?.awaitingReplan == true || !vividPlaybackController.hasCommittedActiveLoad)
        // Keep Watching asks the replacement to play without playing the old engine.
        let seekRequest = vividPlaybackController.seekRequest(playsFromTarget: source == "nextUpBack")
        if (awaitingReplacement || mediaServicesRebuildPending), !vividPlaybackController.isAirPlayHandOffEngaged {
            vividPlaybackController.preparePlayForSeek(seekRequest)
        }
        if awaitingReplacement {
            // Once the replacement opens, its timeline decides whether
            // to seek locally or request a new plan.
            resetRebuildSeek?.target = clampedTarget
            pendingProtocolV3SeekReanchorPosition = clampedTarget
            pendingSeekMadeOnEpoch = nil
        }
        if awaitingReplacement || rebuildAfterMediaServicesResetIfNeeded(seekRequiresReplan: requiresReplan) {
            seekReplanTask?.cancel()
            seekReplanTask = nil
            seekFilterTimeoutTask?.cancel()
            seekFilterTimeoutTask = nil
            seekOriginTime = nil
            seekTargetTime = nil
            return true
        }
        // The latest seek owns whatever an earlier one left waiting: a
        // reanchor queued behind a replan or a reset rebuild takes this
        // target instead of overtaking it once the new engine has opened,
        // and so does a rebuild still on its way to opening.
        // The stream playing while Silo plans its replacement can make this
        // seek, but the replacement opens where the plan was asked for. So the
        // seek is queued too, and repeated there. A same-route reopen reads
        // the position again itself.
        let awaitsReplacementPlan = protocolV3ReplanTask != nil && activePreparedProtocolV3 != nil
            && authenticationReloadGeneration != streamLoadGeneration
            && !vividPlaybackController.isAirPlayHandOffEngaged
        if pendingProtocolV3SeekReanchorPosition != nil || (awaitsReplacementPlan && !requiresReplan) {
            pendingProtocolV3SeekReanchorPosition = clampedTarget
            pendingSeekMadeOnEpoch = requiresReplan ? nil : vividPlaybackController.activeLoadEpoch
        }
        if resetRebuildSeek?.generation == streamLoadGeneration {
            resetRebuildSeek?.target = clampedTarget
        }

        // Taken now, before the seek is issued. A `.requiresReplan` answer
        // that arrives after another item started loading would otherwise
        // restart that new item at this one's position.
        // A seek outside the stream must not turn an expired scrub resume
        // into a fresh automatic start. A later viewer Play still wins.
        let pendingResume = scrubResume.map { vividPlaybackController.pendingStart($0) }
        let seekFreshLoadGeneration = freshLoadGeneration
        let seekLoadEpoch = vividPlaybackController.activeLoadEpoch
        seekReplanTask?.cancel()
        seekReplanTask = Task { @MainActor [weak self] in
            guard let self, !self.isDisposed else { return }
            let result = await self.vividPlaybackController.seek(toSourceTime: clampedTarget, request: seekRequest)
            guard !Task.isCancelled,
                  !self.isDisposed,
                  self.freshLoadGeneration == seekFreshLoadGeneration,
                  self.vividPlaybackController.activeLoadEpoch == seekLoadEpoch else {
                return
            }
            self.seekReplanTask = nil
            if case .requiresReplan(let sourceSeconds) = result {
                self.replanOrReloadForSeek(to: sourceSeconds, pendingResume: pendingResume)
            }
        }

        seekFilterTimeoutTask?.cancel()
        seekFilterTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.seekFilterNanos)
            guard !Task.isCancelled, let self else { return }
            self.seekOriginTime = nil
            self.seekTargetTime = nil
            self.seekFilterTimeoutTask = nil
        }
        return requiresReplan
    }

    /// A target outside the loaded stream: a Silo server that can re-anchor
    /// the stream does so, anything else reloads at that position.
    ///
    /// A seek is never a Play, whoever made it (the viewer, a Prism group, a
    /// server), so neither starts playback that is held: the replan keeps
    /// the paused play intent and the reload opens paused.
    func replanOrReloadForSeek(to sourceSeconds: Double, pendingResume: VividPlaybackController.PendingStart? = nil) {
        if let protocolV3 = activePreparedProtocolV3,
           protocolV3.serverFeatures.contains(PlaybackProtocolV3.seekReanchorFeature) {
            // `attemptProtocolV3Replan` raises the spinner once it commits to
            // a replan. Raising it first left the player spinning after an
            // early refusal (no watch detail), with nothing left to clear it.
            let replanStarted = attemptProtocolV3Replan(
                position: sourceSeconds,
                classification: "seek_reanchor",
                message: "Reanchor the active stream at the requested source position.",
                operation: PlaybackProtocolV3.ReplanOperation.seekReanchor
            )
            guard !replanStarted else { return }
            isLoading = false
            showNotice(
                title: String(localized: "Couldn't seek"),
                message: String(localized: "Playback couldn't move to that position. Try again."),
                tone: .warning,
                duration: 5
            )
        } else if let request = lastLoadRequest {
            beginFreshLoad(
                request: request.resumingInPlace(),
                progressPosition: seekOriginTime,
                preservePlayIntent: vividPlaybackController.engine.state == .ended
                    || vividPlaybackController.engine.holdsPlayPressedAtEnd,
                resumePositionOverride: sourceSeconds,
                allowNearEndResume: true,
                startOrigin: pendingResume.map { vividPlaybackController.resolvedStart($0) } ?? .automatic
            )
        }
    }

    func seek(to fraction: Double) {
        guard !hasReachedEndOfFile, duration > 0 else { return }
        cancelSkipDebounce()
        Self.logger.info(
            "[CMP-SEEK] fraction seek requested fraction=\(fraction, privacy: .public) duration=\(self.duration, privacy: .public)"
        )
        commitSeek(to: fraction * duration, source: "fraction")
        scheduleHideControls()
    }

    /// Seeks to a time in seconds: chapters, markers, the Apple TV timeline
    /// and the system's remote commands.
    func seekTo(seconds: Double, revealingControls: Bool = true) {
        guard !hasReachedEndOfFile else { return }
        cancelSkipDebounce()
        Self.logger.info(
            "[CMP-SEEK] absolute seek requested seconds=\(seconds, privacy: .public)"
        )
        commitSeek(to: max(0, seconds), source: "absolute")
        if revealingControls || showControls {
            scheduleHideControls()
        }
    }

    // MARK: - Scrubbing

    func beginScrub(fraction: Double, holdGeneration: UInt64? = nil) {
        noteViewer()
        guard !hasReachedEndOfFile, duration > 0 else { return }
        cancelSkipDebounce()
        scrubResumeOrigin = .automaticLoad(holdGeneration: holdGeneration ?? VividPlaybackHold.shared.generation)
        isScrubbing = true
        scrubPreviewTime = max(0, min(fraction, 1)) * duration
        scrubPreviewHasMoved = false
        scrubPreviewProvider.begin(atSourceTime: scrubPreviewTime)
        hideControlsTask?.cancel()
    }

    func updateScrub(fraction: Double) {
        guard !hasReachedEndOfFile, duration > 0 else { return }
        let target = max(0, min(fraction, 1)) * duration
        if target != scrubPreviewTime { scrubPreviewHasMoved = true }
        scrubPreviewTime = target
        scrubPreviewProvider.request(atSourceTime: scrubPreviewTime)
    }

    func endScrub(resumePlayback: Bool = false, shouldSeek: Bool = true) {
        guard !hasReachedEndOfFile else {
            // The item ended mid-scrub. There's nothing to seek, but the scrub
            // still ends, or it would keep the controls up and its preview
            // reader open until the next load.
            cancelScrub()
            return
        }
        guard isScrubbing else { return }
        // Skip presses still being gathered are committed here when Select
        // or a focus change ends them early. They're still a skip.
        let commitsSkip = skipDebounceTask != nil && !skipBurstBeganMidScrub
        cancelSkipDebounce()
        let resume = resumePlayback ? scrubResumeOrigin : nil
        let reloadsPlaybackPipeline: Bool
        if shouldSeek {
            Self.logger.info(
                "[CMP-SEEK] scrub ended target=\(self.scrubPreviewTime, privacy: .public) current=\(self.currentTime, privacy: .public)"
            )
            let origin = skipBurstOrigin
            reloadsPlaybackPipeline = commitSeek(
                to: scrubPreviewTime, source: "scrub", keepsReplaySubtitles: commitsSkip, scrubResume: resume)
            if commitsSkip {
                replaySubtitlesAfterSkip(from: origin, to: currentTime, seekReloadsPlayback: reloadsPlaybackPipeline)
            }
        } else {
            // Select entered and left the timeline without moving. Leave the
            // engine paused where it is: a seek to the same place can snap to
            // a nearby keyframe and rebuffer.
            isScrubbing = false
            scrubPreviewTime = currentTime
            scrubPreviewProvider.endInteraction()
            reloadsPlaybackPipeline = false
            Self.logger.info(
                "[CMP-SEEK] scrub ended without movement; resuming without seek at current=\(self.currentTime, privacy: .public)"
            )
        }
        guard !DeviceHandoff.shared.blocksSenderSeek(self) else {
            scheduleHideControls()
            return
        }
        // The resume was decided when the scrub began. It isn't the viewer's
        // Play, so playback held since then (a call, lost headphones) stays
        // paused, and a Play that didn't happen isn't sent to the group.
        if let resume, VividPlaybackHold.shared.permitsPlay(resume) {
            if !reloadsPlaybackPipeline { vividPlaybackController.play(origin: resume) }
            prismNote(.play)
        }
        scheduleHideControls()
    }

    /// Abandons a scrub without seeking, for example when a sheet opens, so
    /// the preview doesn't become an accidental seek.
    func cancelScrub() {
        guard isScrubbing else { return }
        cancelSkipDebounce()
        isScrubbing = false
        scrubPreviewTime = currentTime
        scrubPreviewProvider.endInteraction()
    }

    #if os(iOS)
    /// Moves the scrub with a finger on the progress bar. A skip still
    /// waiting to be sent isn't the drag's scrub: beginning one drops it, so
    /// it can't land on the drag's position.
    func dragTimeline(to fraction: Double) {
        if isTimelineScrubbing {
            updateScrub(fraction: fraction)
        } else {
            beginScrub(fraction: fraction)
        }
    }

    /// A drag on the progress bar was interrupted, so the scrub ends where
    /// playback is, without a seek, and the auto-hide starts again. A skip
    /// still waiting to be sent has taken the scrub over and lands as usual.
    func abandonTimelineDrag() {
        guard isTimelineScrubbing else { return }
        cancelScrub()
        if showControls { scheduleHideControls() }
    }
    #endif

    #if os(tvOS)
    /// Play/Pause while the viewer is choosing a time, on the timeline or in
    /// a hold-to-seek session: lands on that time as Select does, and always
    /// plays from there. Returns false when no time is being chosen, so the
    /// press does what it usually does. Skip presses still being gathered
    /// aren't a chosen time, and Next Up has its own Play/Pause.
    ///
    /// Unlike the resume after Select, this is the viewer's Play, stamped
    /// now, so it ends a playback hold. A Prism group gets the seek, then one
    /// Play, or no Play when the film was still playing under the scrub.
    func playFromChosenTime() -> Bool {
        guard !showNextUpScreen, isHoldSeeking || isTimelineScrubbing else { return false }
        noteChosenTimePlayed()
        // The item ended mid-selection, so there's nothing to seek, as with
        // Select. A hold-to-seek session can still go back from the end.
        guard isHoldSeeking || !hasReachedEndOfFile else {
            cancelScrub()
            return false
        }
        let seeks = isHoldSeeking || scrubPreviewHasMoved
        let target = scrubPreviewTime
        tearDownHoldSeek()
        guard !DeviceHandoff.shared.blocksSenderSeek(self) else {
            cancelScrub()
            scheduleHideControls()
            return true
        }
        Self.logger.info(
            "[CMP-SEEK] play from chosen time target=\(target, privacy: .public) current=\(self.currentTime, privacy: .public) seeks=\(seeks, privacy: .public)"
        )
        let alreadyPlaying = isPlaying && vividPlaybackController.shouldPlayWhenReady
        let start: PlaybackStartOrigin? = alreadyPlaying
            ? nil : .viewer(VividPlaybackHold.shared.viewerStamp())
        // Ends the hold at the press, so a seek that reloads opens playing.
        if let start { VividPlaybackHold.shared.acceptViewerStart(start) }

        var reloadsPlayback = false
        if seeks {
            if let start, mediaServicesRebuildPending {
                vividPlaybackController.playAfterMediaServicesRebuild(origin: start)
            }
            reloadsPlayback = commitSeek(to: target, source: "chosenTimePlay", scrubResume: start)
            // Seeking can give up a handoff still arriving, which retires
            // this player: it mustn't play on from the old place.
            if handoffRetired {
                cancelScrub()
                return true
            }
        } else {
            // As with Select, a time that never moved isn't seeked to.
            cancelScrub()
        }
        if let start {
            if reloadsPlayback {
                vividPlaybackController.playWhenSeekReloads(origin: start)
            } else {
                vividPlaybackController.play(origin: start)
            }
            prismNote(.play)
        }
        scheduleHideControls()
        return true
    }
    #endif
}
