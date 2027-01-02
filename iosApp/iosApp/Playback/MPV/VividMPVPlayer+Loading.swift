// SPDX-License-Identifier: GPL-3.0-only
// Additional permission applies to Vivid's adapter only: LICENSE-APPLE-EXCEPTION.
#if os(iOS) || os(tvOS)
import AVFoundation

// MARK: - Loading

extension VividMPVPlayer {
    /// Waits between audio session activation attempts on one load. Activation
    /// can be refused for a moment while a new output route settles (HDMI or
    /// eARC renegotiation, a soundbar or headphones switching).
    nonisolated static let audioSessionActivationRetryDelays: [Duration] = [
        .milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2),
    ]

    /// Bad parameters, a missing entitlement or an incompatible category fail
    /// the same way every time, so only other refusals are retried.
    nonisolated static func isRetryableAudioSessionActivationError(_ error: Error) -> Bool {
        let code = (error as NSError).code
        return ![
            AVAudioSession.ErrorCode.badParam,
            .missingEntitlement,
            .incompatibleCategory,
        ].contains { $0.rawValue == code }
    }

    /// Every property the adapter observes, in registration order.
    private static let observations: [(name: String, format: String)] = [
        ("time-pos", "double"), ("duration", "double"), ("pause", "flag"),
        ("paused-for-cache", "flag"), ("seeking", "flag"), ("eof-reached", "flag"),
        ("track-list", "node"), ("chapter-list", "node"), ("aid", "string"), ("sid", "string"),
        ("secondary-sid", "string"), ("video-params", "node"), ("video-out-params", "node"),
        ("audio-out-params", "node"), ("audio-codec-name", "string"), ("hwdec-current", "string"),
        ("container-fps", "double"), ("demuxer-cache-duration", "double"),
        ("demuxer-cache-state", "node"),
        ("avsync", "double"), ("frame-drop-count", "double"),
    ]

    func load(url: URL, startPosition: Double = 0, options: LoadOptions = LoadOptions(),
              audioSourceStreamIndex: Int32? = nil, onCoreBuilt: @MainActor () -> Void = {}) async throws {
        // A reload of the same source (audio recovery, header refresh)
        // continues the latest-playback session; a different source starts
        // a new one and replaces the previous session.
        let continuesSession = source?.url == url && report?.isRecording == true
        let replacesPlayer = core != nil
        stop(resetDisplayCriteria: false, endsSessionRecording: false)
        if continuesSession, !isBesideOthers {
            report?.reloaded()
        } else {
            report?.end(reason: "replaced")
            openedBesideOthers = isBesideOthers
            report?.begin(matchContentEnabled: options.matchContentEnabled, audioOnly: options.audioOnly)
        }
        if replacesPlayer { recordPreviousPlayerClose() }
        let token = generation
        state = .loading
        playbackPhase = .loading
        isBuffering = true
        startupProgress = StartupProgress(checkpoint: "opening")
        source = LoadedSource(url: url, options: options, audioSourceStreamIndex: audioSourceStreamIndex)
        wantsPlay = options.autoplay
        playRequestedAtEnd = false
        trace = PlaybackTrialTrace()

        // Vivid presents the persistent surface before committing its source.
        // Picture in Picture can have closed the player that hosts it. The load
        // then waits for the player to come back rather than failing out of
        // sight. Once the Picture in Picture window closes, it has the usual
        // 5 seconds to do that.
        var surfaceWaits = 0
        while surface.window == nil, surfaceWaits < 100 {
            if !pictureInPictureActive { surfaceWaits += 1 }
            try await Task.sleep(for: .milliseconds(50))
            guard generation == token else { throw CancellationError() }
        }
        guard let window = surface.window else {
            throw failure(PlaybackErrorInfo(kind: .softwarePipelineFailed,
                                            message: "The playback surface is unavailable."))
        }

        let session = AVAudioSession.sharedInstance()
        do {
            try await activateAudioSession(session, token: token)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Typed apart from media failures: a refused audio session fails
            // the same way on every route, so recovery must not step down.
            let native = error as NSError
            throw failure(PlaybackErrorInfo(kind: .audioSessionUnavailable,
                                            message: "Audio output isn't available right now. Try again in a moment.",
                                            underlyingDomain: native.domain, underlyingCode: native.code))
        }
        if !isBesideOthers { ownAudioSession() }
        trace?.mark("mpv_audio_session_ready")

        let instance = makeCore(url: url, startPosition: startPosition, options: options,
                                audioSourceStreamIndex: audioSourceStreamIndex, session: session)
        let proxy = VividMPVDelegate(owner: self, generation: token)
        delegateProxy = proxy
        instance.delegate = proxy
        core = instance
        engineSubtitleBrightness = "100"
        onCoreBuilt()
        guard instance.initialize(in: window, hostView: surface) else {
            throw failure(PlaybackErrorInfo(kind: .softwarePipelineFailed, message: "Lucid could not initialise."))
        }
        // The window stays up across a reload, and nothing assigns the
        // adapter's flag again for the new core.
        if pictureInPictureActive {
            instance.isPipActive = true
            instance.setPipSubtitleCompositing(true)
        }
        applySubtitleSettings(appearance: PlayerSettings.shared.effectiveSubtitleAppearance,
                              delayMilliseconds: PlayerSettings.shared.subtitleSyncMs)
        surface.core = instance
        surface.didLayout = { [weak self] in self?.refreshSubtitleGeometry() }
        instance.sampleBufferDisplayLayer?.videoGravity = videoGravity
        instance.setVisible(true)
        #if os(iOS)
        if !options.audioOnly, let layer = instance.sampleBufferDisplayLayer {
            softwarePiPSource = SampleBufferPiPSource(layer: layer, engine: self)
        }
        #endif
        #if VIVID_P8_TRIAL
        instance.setLogLevel("v")
        startAudioTrace(token: token)
        #else
        instance.setLogLevel("warn")
        #endif
        for observation in Self.observations {
            instance.observeProperty(observation.name, format: observation.format)
        }
        startSessionSampler(token: token)
        // A playlist's channel holds nothing behind the picture, so a memory
        // warning has nothing to cut. Its floor would be more, not less.
        if !options.isLiveBroadcast { startCacheMemoryWatch(token: token) }
        videoRoute = options.audioOnly ? .audio : .sampleBuffer
        trace?.event("mpv_initialised", fields: "backend=mpv compressed_sink=avplayer pcm_sink=samplebuffer")
        let layouts = instance.airPlayPCM ? "7.1,5.1,stereo" : "auto-safe"
        trace?.event("mpv_audio_policy", fields: "airplay_pcm=\(instance.airPlayPCM) layouts=\(layouts) "
            + "boost=\(audioEnhancement.boostPercent) dialogue=\(audioEnhancement.enhancedDialogue) "
            + "night=\(audioEnhancement.nightMode) limiter=\(audioCapabilities.limiter) delay_ms=\(audioDelayMs)")

        let openURL = registerManagedSource(url: url, options: options, core: instance) ?? url
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            instance.commandAsync(["loadfile", openURL.absoluteString, "replace"]) { result in
                continuation.resume(with: result.map { _ in () })
            }
        }
        try await waitUntilReady(token: token, externalSubtitles: options.externalSubtitles)
    }

    /// Notes in the latest-playback record when the player this load
    /// replaced finished closing. Recording only.
    private func recordPreviousPlayerClose() {
        guard let id = report?.sessionID else { return }
        Self.audioTeardown.notify(queue: .main) {
            MainActor.assumeIsolated {
                PlaybackSessionRecorder.shared.audioStartEvent("previous_player_closed", sessionID: id)
            }
        }
    }

    /// The load's core with every option it starts with.
    private func makeCore(url: URL, startPosition: Double, options: LoadOptions, audioSourceStreamIndex: Int32?,
                          session: AVAudioSession) -> VividMPVCore {
        let instance = VividMPVCore()
        #if os(iOS)
        instance.onEnterBackground = { [weak self] in
            Task { @MainActor [weak self] in
                self?.pauseForBackground()
            }
        }
        #endif
        instance.matchContentEnabled = options.matchContentEnabled
        instance.displayCriteria.setDeferred(displayMatching == .deferred)
        instance.headers = options.httpHeaders
        instance.reconnectsDroppedConnections = options.reconnectsDroppedConnections
        instance.followsRedirects = options.followsRedirects
        instance.readsStoredFile = options.readsStoredFile
        instance.registersManagedStreams = options.managedHTTPReader && VividManagedStreamProtocol.isEnabled
            && VividManagedStreamSource.isEligible(url)
        instance.startPosition = max(0, startPosition)
        keyframeResumePending = startPosition > 0
        // Playback keeps running through content matching. The display core
        // negotiates HDMI on its own; it must not add a startup pause.
        instance.autoplay = options.autoplay
        instance.audioOnly = options.audioOnly
        instance.initialRate = requestedRate
        appliedRate = requestedRate
        hasNoOutput = isSilenced && Self.hasOneOutput
        instance.hasNoOutput = hasNoOutput
        holdsVolumeDown = isSilenced
        instance.initialVolume = volumeForEngine
        instance.soundStaysStereo = openedBesideOthers
        instance.staysOnDevice = isBesideOthers
        instance.deinterlacesFrames = deinterlaces
        audioEnhancement = PlayerSettings.shared.audioEnhancement.supported(by: audioCapabilities)
        appliedAudioEnhancement = audioEnhancement
        audioEnhancementWritesIncomplete = false
        instance.audioEnhancement = audioEnhancement
        instance.audioCapabilities = audioCapabilities
        audioDelayMs = VividAudioDelay.snapped(PlayerSettings.shared.audioDelayMs)
        instance.audioDelayMs = audioDelayMs
        instance.audioLanguages = options.preferredAudioLanguages
        instance.plannedAudio = (audioSourceStreamIndex, options.audioTrackOrdinal)
        #if os(tvOS)
        instance.airPlayPCM = session.currentRoute.outputs.contains { $0.portType == .airPlay }
        #endif
        let choice = VividDemuxerCacheBudget.forLoad(
            source: url, previous: cacheBudgetMemo, platform: .current,
            physicalMemory: ProcessInfo.processInfo.physicalMemory,
            availableMemory: VividDemuxerCacheBudget.availableMemory)
        cacheBudgetMemo = choice.memo
        instance.cacheBudget = choice.memo.budget
        if options.isLiveBroadcast {
            instance.broadcastOptions = LiveBroadcastEngine.options(for: options.broadcastPlaylist, isSmall: options.isSmallBroadcast)
            recordCacheBudget(.init(source: url, target: choice.memo.target, budget: LiveBroadcastEngine.memory,
                                    availableMemory: choice.memo.availableMemory), reused: false)
        } else {
            recordCacheBudget(choice.memo, reused: choice.reused)
        }
        return instance
    }

    /// Hands the source to Vivid's own reader when the core registered it.
    /// Returns the `vividstream` URL to open, or nil to open `url` itself.
    private func registerManagedSource(url: URL, options: LoadOptions, core: VividMPVCore) -> URL? {
        guard core.managedStreamsRegistered else { return nil }
        // The app's refresh hook is read when it's needed: it's installed
        // for each load epoch and may arrive after this point.
        let managed = VividManagedStreamSource(url: url, headers: options.httpHeaders,
                                               isEmbyOrJellyfin: options.isEmbyOrJellyfinFile) { [weak self] in
            await self?.refreshManagedSourceHeaders()
        }
        guard let managedURL = VividManagedStreamProtocol.add(managed) else { return nil }
        managedSource = managed
        managedSourceURL = managedURL
        trace?.event("mpv_source_reader", fields: "reader=vivid")
        return managedURL
    }

    private func refreshManagedSourceHeaders() async -> [String: String]? {
        await refreshSourceHeaders?()
    }

    /// Waits up to 60 seconds for `file-loaded`, then applies the planned
    /// audio track and adds the external subtitles.
    private func waitUntilReady(token: UInt64, externalSubtitles: [ExternalSubtitleTrack]) async throws {
        for _ in 0..<1200 {
            try Task.checkCancellation()
            guard generation == token else { throw CancellationError() }
            if let errorInfo { throw errorInfo }
            if isSessionReady {
                applyInitialAudioSelection()
                for track in externalSubtitles { _ = addExternalSubtitleTrack(track) }
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw failure(PlaybackErrorInfo(kind: .noPlayableTrackWithinBudget,
                                        message: "Lucid did not open the source within 60 seconds."))
    }

    /// On iPhone and iPad video has to use the long-form video policy, or
    /// the system keeps it on the device when the viewer picks an AirPlay
    /// receiver and the AirPlay hand-off can't reach it. Apple TV keeps
    /// long-form audio.
    #if os(iOS)
    private static let routeSharingPolicy = AVAudioSession.RouteSharingPolicy.longFormVideo
    #else
    private static let routeSharingPolicy = AVAudioSession.RouteSharingPolicy.longFormAudio
    #endif

    private func activateAudioSession(_ session: AVAudioSession, token: UInt64) async throws {
        var delays = Self.audioSessionActivationRetryDelays[...]
        while true {
            do {
                #if DEBUG
                try debugBeforeAudioActivation?()
                #endif
                // The active route is kept across episode changes and audio-output reloads.
                if session.category != .playback || session.mode != .moviePlayback
                    || session.routeSharingPolicy != Self.routeSharingPolicy {
                    try session.setCategory(.playback, mode: .moviePlayback, policy: Self.routeSharingPolicy)
                }
                try session.setActive(true)
                return
            } catch {
                guard Self.isRetryableAudioSessionActivationError(error),
                      let delay = delays.popFirst() else { throw error }
                trace?.event("mpv_audio_session_retry", fields: "code=\((error as NSError).code)")
                try await Task.sleep(for: delay)
                guard generation == token else { throw CancellationError() }
            }
        }
    }
}
#endif
