// SPDX-License-Identifier: GPL-3.0-only
// Additional permission applies to Vivid's adapter only: LICENSE-APPLE-EXCEPTION.
#if os(iOS) || os(tvOS)
import AVFoundation
import MediaPlayer

// MARK: - Headers, reloads and stopping

extension VividMPVPlayer {
    /// Only a Vivid-read source can take new headers live; Lucid's own HTTP
    /// reader keeps the headers it opened with.
    func updateSourceHeaders(_ headers: [String: String], for url: URL) -> Bool {
        guard let managedSource, managedSource.url == url else { return false }
        managedSource.update(headers)
        return true
    }

    func reloadAtCurrentPosition(onCoreBuilt: @MainActor () -> Void) async throws {
        guard let source else { return }
        var options = source.options
        options.autoplay = wantsPlay
        if let fresh = await refreshSourceHeaders?() { options.httpHeaders = fresh }
        try await load(url: source.url, startPosition: currentTime, options: options,
                       audioSourceStreamIndex: source.audioSourceStreamIndex, onCoreBuilt: onCoreBuilt)
    }

    func stop(resetDisplayCriteria: Bool = true, finalTeardown: Bool? = nil) {
        stop(resetDisplayCriteria: resetDisplayCriteria, endsSessionRecording: true)
    }

    func stop(resetDisplayCriteria: Bool, endsSessionRecording: Bool) {
        if endsSessionRecording {
            report?.end(reason: state == .ended ? "ended" : "stopped")
            // The playback session is over, so the next load measures again.
            cacheBudgetMemo = nil
        }
        sessionSampler?.cancel()
        sessionSampler = nil
        stopCacheMemoryWatch()
        generation &+= 1
        #if VIVID_P8_TRIAL
        audioTraceTask?.cancel()
        audioTraceTask = nil
        #endif
        cancelEndConfirmation()
        airPlayStartHold?.cancel()
        airPlayStartHold = nil
        rateTask?.cancel()
        rateTask = nil
        softwarePiPSource = nil
        // Unblock any reader before Lucid tears down, which may be synchronous.
        managedSource?.cancel()
        retireCore(resetDisplayCriteria: resetDisplayCriteria)
        core = nil
        delegateProxy = nil
        surface.core = nil
        source = nil
        VividManagedStreamProtocol.remove(managedSourceURL)
        managedSource = nil
        managedSourceURL = nil
        trace?.event("mpv_stopped")
        trace = nil
        resetLoadState()
    }

    /// Disposes the core and, on a final stop, releases the shared audio
    /// session once every retired core, from any player, has finished.
    private func retireCore(resetDisplayCriteria: Bool) {
        core?.delegate = nil
        if let core {
            let teardown = Self.audioTeardown, own = ownTeardown
            teardown.enter()
            own.enter()
            core.dispose(preserveDisplayCriteria: !resetDisplayCriteria) {
                own.leave()
                teardown.leave()
            }
        }
        // The others are still being heard.
        guard deactivatesAudioSessionOnStop, !isBesideOthers, let sessionToRelease = audioSessionToken else { return }
        audioSessionToken = nil
        Self.audioTeardown.notify(queue: .main) {
            MainActor.assumeIsolated {
                // Never release a newer load's session, including another player's.
                guard Self.audioSessionOwner == sessionToRelease else { return }
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                Self.audioSessionOwner = nil
            }
        }
    }

    /// Returns once every stopped player, this one's or another's, has let go
    /// of its connection, or after `limit`. A playlist's account may allow
    /// only one at a time.
    static func retiredStreamsClosed(within limit: TimeInterval) async {
        await closed(audioTeardown, within: limit)
    }

    /// The same for this player's own streams, whatever any other is doing.
    func streamsClosed(within limit: TimeInterval) async {
        await Self.closed(ownTeardown, within: limit)
    }

    private static func closed(_ teardown: DispatchGroup, within limit: TimeInterval) async {
        let (closed, continuation) = AsyncStream.makeStream(of: Void.self)
        teardown.notify(queue: .main) { continuation.finish() }
        let timer = Task {
            try? await Task.sleep(for: .seconds(limit))
            continuation.finish()
        }
        for await _ in closed {}
        timer.cancel()
    }

    private func resetLoadState() {
        broadcastRefusal = nil
        refusalsBefore = LiveBroadcastRefusals.shared.last
        state = .idle
        playbackPhase = .idle
        videoRoute = .none
        isSessionReady = false
        isSeeking = false
        isBuffering = false
        hasFirstFrameReadyForDisplay = false
        errorInfo = nil
        startupProgress = nil
        clock.currentTime = 0
        duration = 0
        audioTracks = []
        subtitleTracks = []
        mediaChapters = []
        initialAudioApplied = false
        for file in nativeExternalFiles.values { try? FileManager.default.removeItem(at: file) }
        for file in pictureInPictureFiles.values { try? FileManager.default.removeItem(at: file) }
        nativeExternalFiles = [:]
        pictureInPictureFiles = [:]
        pictureInPictureTexts = [:]
        pictureInPictureCopying = []
        rawTracks = []
        videoTrack = [:]
        externalTracks = [:]
        externalCues = [:]
        liveSubtitleIDs = []
        for task in subtitleTasks.values { task.cancel() }
        subtitleTasks = [:]
        isLoadingSubtitles = false
        activeAudioTrackIndex = nil
        activeSubtitleTrackIndex = nil
        secondarySubtitleID = nil
        updateExternalCues()
        sourceVideoWidth = 0
        sourceVideoHeight = 0
        sourceVideoBitrate = 0
        sourceVideoFrameRate = nil
        sourceVideoPixelAspectRatio = 1
        sourceDisplaySize = nil
        sourceDVProfile = nil
        sourceVideoFormat = .sdr
        videoFormat = .sdr
        setSubtitleVideoRange(.sdr)
        outputChannels = nil
        outputAudioFormat = nil
        videoDecoder = nil
        audioDecoder = nil
        diagnostics.liveTelemetry = nil
        avSyncPublishTask?.cancel()
        avSyncPublishTask = nil
        pendingAvSyncGapMs = nil
        lastAvSyncPublishUptime = 0
        cacheSnapshot = [:]
    }

    func setNativeSubtitleRendering(_ active: Bool) {}

    func updateNativeMetadata(title: String, artwork: MPMediaItemArtwork?) {}

    func makeFrameExtractor(url: URL, httpHeaders: [String: String]) -> FrameExtractor? {
        #if os(iOS)
        return FrameExtractor(url: url, headers: httpHeaders)
        #else
        return nil
        #endif
    }
}
#endif
