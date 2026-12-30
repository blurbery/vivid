import AVFoundation
import Foundation

/// The first frame may be at an earlier keyframe. Allow pre-roll but wait
/// for the clock to reach the requested point. A slow plan commit can leave
/// the clock several seconds ahead, particularly at higher speeds.
struct HandoffPlaybackClock {
    let startedAt: TimeInterval
    private var previous: Double?

    init(startedAt: TimeInterval) {
        self.startedAt = startedAt
    }

    mutating func observe(position: Double, target: Double, speed: Double, now: TimeInterval) -> Bool {
        let elapsed = now - startedAt
        guard elapsed.isFinite, elapsed >= 0, position.isFinite, position >= 0,
              target.isFinite, target >= 0, speed.isFinite, speed > 0,
              position >= target - 2, position <= target + elapsed * speed + 2 else {
            previous = nil
            return false
        }
        defer { self.previous = position }
        guard let previous else { return false }
        return position >= target && position > previous
    }

    mutating func interrupted() { previous = nil }
}

extension PlayerViewModel {
    struct IncomingHandoff {
        let snapshot: DeviceHandoffSnapshot
        let requestID: UUID
        var clock: HandoffPlaybackClock?
        var confirmedEpoch: VividPlaybackController.LoadEpoch?
    }

    private func playingHandoffItem(allowBuffering: Bool = false) -> Bool {
        guard !isDisposed, !handoffRetired, !isPlayingCinemaIntro, !leavesNoTrace,
              !isAirPlayVideoHandedOff,
              !vividPlaybackController.airPlayHandOffOwnsOutputRoute,
              !PrismCenter.shared.isActive, !PrismCenter.shared.isBusy,
              !isHoldFastForwarding, !isNextUpTransitioning, !hasReachedEndOfFile,
              offlinePlaybackContext == nil, activePlaybackSessionId != nil,
              isPlaying, vividPlaybackController.shouldPlayWhenReady,
              allowBuffering || (!isLoading && !isBuffering),
              !isScrubbing, !vividPlaybackController.isSeeking, seekTargetTime == nil, error == nil,
              let epoch = activeVividLoadEpoch, startedVividLoadEpoch == epoch,
              establishedVividLoadEpoch == epoch,
              activePreparedProtocolV3 == nil || committedProtocolV3LoadEpoch == epoch else { return false }
        #if os(iOS)
        if isExternalPlaybackActive || vividEngine.pictureInPictureActive { return false }
        #elseif os(tvOS)
        // HDMI is Apple TV’s normal output. Only an actual AVPlayer route counts.
        if vividEngine.currentAVPlayer?.isExternalPlaybackActive == true { return false }
        #endif
        return true
    }

    /// A nil index means the selection cannot be shared. Off requires
    /// both the picker and the engine to have cleared the primary track.
    var handoffSubtitleIndex: Int? {
        guard selectedSecondarySubtitleId == nil, replaySubtitleSession == nil,
              siloTranslation?.showsLiveTrack != true,
              pendingSidecarSubtitleTrackId == nil, pendingServerRenderedSubtitleTrackId == nil,
              !isLoadingSubtitles else { return nil }
        if let burned = serverTranscodeSubtitles?.burnedIndex {
            return isServerBurnedInSubtitle(selectedSubtitleId) && vividEngine.activeSubtitleTrackIndex == nil
                ? burned : nil
        }
        guard let selected = selectedSubtitleId else {
            guard vividEngine.activeSubtitleTrackIndex == nil,
                  (pendingSubtitleFfIndex ?? -1) < 0 else { return nil }
            return -1
        }
        // Forced lines nobody asked for never stop a transfer, nor have the
        // other device's server draw them into the video.
        if showsOnlyForcedLines, let track = subtitleTracks.first(where: { $0.trackId == selected }),
           track.isExternal || SubtitleTrackIdSpace.isSidecar(selected) || SubtitleCodecClassifier.isBitmap(track.codec) {
            return -1
        }
        guard !openSubtitleIDs.contains(selected), selected != SiloSubtitleTranslation.liveTrackID,
              let active = vividEngine.activeSubtitleTrackIndex,
              vividPlaybackController.appSubtitleID(forVividID: active) == selected,
              let index = resolvedSubtitleTrackIndexForResume(), index >= 0 else { return nil }
        return index
    }

    /// Keep focus stable through rebuffering. The menu does not subscribe
    /// to the playback clock and a send always takes a fresh snapshot.
    var canOfferHandoff: Bool {
        guard incomingHandoff == nil, lastLoadRequest?.movieLimit == nil, playingHandoffItem(allowBuffering: true),
              let detail = currentWatchDetail, let version = currentSelectedVersion,
              detail.contentId == lastLoadRequest?.contentId,
              detail.versions.filter({ $0.fileId == version.fileId }).count == 1,
              activePreparedProtocolV3 != nil || handoffSourceID != nil else { return false }
        return handoffSubtitleIndex != nil
    }

    func handoffSnapshot(allowBuffering: Bool = false) -> DeviceHandoffSnapshot? {
        guard canOfferHandoff, allowBuffering || (!isLoading && !isBuffering),
              currentTime.isFinite, currentTime >= 0,
              let detail = currentWatchDetail, let version = currentSelectedVersion,
              let subtitle = handoffSubtitleIndex else { return nil }
        return DeviceHandoffSnapshot(
            contentId: detail.contentId, fileId: version.fileId, sourceID: handoffSourceID,
            // The other device saves where it starts, so in the first
            // seconds of a resume it gets the saved place.
            position: placeToSave(at: currentTime), speed: prismEffectivePlaybackSpeed,
            audioTrackIndex: resolvedAudioTrackIndexForResume(),
            subtitleTrackIndex: subtitle
        )
    }

    func acceptHandoff(_ snapshot: DeviceHandoffSnapshot, requestID: UUID) {
        incomingHandoff = IncomingHandoff(snapshot: snapshot, requestID: requestID)
        handoffSpeed = PlayerSettings.clampPlaybackSpeed(snapshot.speed)
    }

    private func matchesHandoff(_ snapshot: DeviceHandoffSnapshot) -> Bool {
        playingHandoffItem() && currentWatchDetail?.contentId == snapshot.contentId
            && currentSelectedVersion?.fileId == snapshot.fileId && handoffSourceID == snapshot.sourceID
            && prismEffectivePlaybackSpeed == snapshot.speed
            && resolvedAudioTrackIndexForResume() == snapshot.audioTrackIndex
            && handoffSubtitleIndex == (snapshot.subtitleTrackIndex ?? -1)
    }

    /// A first picture may be paused, and the initial clock can be a seek target.
    /// Require advancing source time on the committed load before signalling.
    func observeHandoffPlayback() {
        guard let pending = incomingHandoff, pending.confirmedEpoch == nil else { return }
        guard matchesHandoff(pending.snapshot) else {
            incomingHandoff?.clock?.interrupted()
            return
        }
        guard incomingHandoff?.clock?.observe(
            position: currentTime, target: pending.snapshot.position, speed: pending.snapshot.speed,
            now: ProcessInfo.processInfo.systemUptime
        ) == true else { return }
        incomingHandoff?.confirmedEpoch = activeVividLoadEpoch
        DeviceHandoff.shared.confirm(self, requestID: pending.requestID)
    }

    func handoffStillPlaying(_ requestID: UUID) -> Bool {
        guard let pending = incomingHandoff, pending.requestID == requestID,
              let epoch = pending.confirmedEpoch, epoch == activeVividLoadEpoch else { return false }
        return matchesHandoff(pending.snapshot)
    }

    func completeHandoff() {
        guard let transfer = incomingHandoff, !handoffRetired, !isDisposed else { return }
        incomingHandoff = nil
        // Only the receiver's own queue applies after acceptance.
        attachPlaybackQueue(to: transfer.snapshot.contentId, offline: false)
        if let detail = currentWatchDetail, queuedSuccessor != nil {
            loadNextUpCandidate(for: detail, refreshingQueue: true)
        }
        startProgressReporting()
        flushPlaybackProgressNow(reason: "handoff")
    }

    func abandonHandoff() {
        guard incomingHandoff != nil else { return }
        finishHandoff()
    }

    func finishHandoff() {
        guard !isDisposed, !handoffRetired else { return }
        handoffRetired = true
        incomingHandoff = nil
        progressTask?.cancel()
        freshLoadTask?.cancel()
        vividPlaybackController.pause()
        #if os(iOS)
        endRemotelyDismissedSessionWithoutCover()
        #endif
        remoteDismissToken = UUID()
    }

    struct HandoffDrain {
        let epoch: VividPlaybackController.LoadEpoch
        var naturalEndPosition: Double?
    }

    var handoffDraining: Bool {
        guard let drain = handoffDrain else { return false }
        return drain.epoch == activeVividLoadEpoch
    }

    func beginHandoffDrain() {
        guard !isDisposed, !suppressHandoffProgress, let epoch = activeVividLoadEpoch else { return }
        handoffDrain = HandoffDrain(epoch: epoch)
        progressTask?.cancel()
        progressTask = nil
    }

    func endHandoffDrain(transferred: Bool) {
        guard let drain = handoffDrain else { return }
        handoffDrain = nil
        guard let epoch = activeVividLoadEpoch, !suppressHandoffProgress else { return }
        if epoch == drain.epoch {
            guard !transferred else { return }
            // EOF has no subsequent clock tick. A close can also arrive
            // after the watched threshold, before the next progress report.
            updatePlaybackCompletion(
                at: drain.naturalEndPosition ?? currentTime,
                endedNaturally: drain.naturalEndPosition != nil || hasReachedEndOfFile
            )
        }
        // A replacement may already have started its own timer while the
        // outgoing commit was in flight. Leave its cadence alone.
        guard !isDisposed, startedVividLoadEpoch == epoch, error == nil,
              activePreparedProtocolV3 == nil || committedProtocolV3LoadEpoch == epoch,
              progressTask?.isCancelled != false else { return }
        startProgressReporting()
    }

    var suppressHandoffProgress: Bool { incomingHandoff != nil || handoffRetired || handoffDraining }
}
