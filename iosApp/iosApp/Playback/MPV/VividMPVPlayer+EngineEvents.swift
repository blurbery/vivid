// SPDX-License-Identifier: GPL-3.0-only
// Additional permission applies to Vivid's adapter only: LICENSE-APPLE-EXCEPTION.
#if os(iOS) || os(tvOS)
import AVFoundation

// MARK: - Property changes

extension VividMPVPlayer {
    func property(_ name: String, value: Any?, token: UInt64) {
        guard token == generation else { return }
        switch name {
        case "time-pos":
            guard let seconds = value as? Double, seconds.isFinite else { return }
            clock.currentTime = seconds
            updateExternalCues()
        case "duration":
            duration = value as? Double ?? 0
        case "demuxer-cache-state":
            let held = cacheSnapshot["cache-end"] as? NSNumber
            cacheSnapshot = value as? [String: Any] ?? [:]
            // More of the channel arrived after its server refused a piece, so
            // that was put right and explains nothing that goes wrong later.
            if broadcastRefusal != nil, let holds = cacheSnapshot["cache-end"] as? NSNumber, holds != held { broadcastRefusal = nil }
        case "paused-for-cache":
            isBuffering = value as? Bool ?? false
            report?.setBuffering(isBuffering)
            trace?.event("mpv_buffering", fields: "active=\(isBuffering)")
            recordPipelineSnapshot()
            updatePhase()
        case "seeking":
            isSeeking = value as? Bool ?? false
            if isSeeking {
                endAirPlayStartHold()
                report?.seeked()
            }
            updatePhase()
        case "pause":
            wantsPlay = !(value as? Bool ?? true)
            updatePhase()
        case "eof-reached":
            observeEndOfFile(value as? Bool ?? false)
        case "track-list":
            rawTracks = value as? [[String: Any]] ?? []
            tracksAreKnown()
            readTracks()
        case "chapter-list":
            readChapters(value as? [[String: Any]] ?? [])
        case "aid":
            activeAudioTrackIndex = sourceTrackID(mpvID: Self.trackNumber(value), type: "audio")
        case "sid":
            // An external track the overlay draws keeps its own id.
            if externalTracks[activeSubtitleTrackIndex ?? -1] == nil {
                activeSubtitleTrackIndex = sourceTrackID(mpvID: Self.trackNumber(value), type: "sub")
            }
        case "secondary-sid":
            if externalTracks[secondarySubtitleID ?? -1] == nil {
                secondarySubtitleID = sourceTrackID(mpvID: Self.trackNumber(value), type: "sub")
            }
        case "video-params":
            readVideoParams(value as? [String: Any] ?? [:])
        case "video-out-params":
            let info = value as? [String: Any] ?? [:]
            videoFormat = Self.format(info, dolbyVision: sourceDVProfile != nil && core?.hdrEnabled == true)
            // Empty while there's no video output, as in the background. The
            // same video comes back, so subtitles keep its brightness.
            if !info.isEmpty { setSubtitleVideoRange(SubtitleVideoRange(videoFormat)) }
            // The record corrects this label by what the display can show.
            report?.setOutputDynamicRange(
                Self.dynamicRangeToken(videoFormat),
                base: Self.dynamicRangeToken(Self.format(info, dolbyVision: false)))
        case "audio-out-params":
            readAudioOutput(value as? [String: Any] ?? [:])
        case "audio-codec-name":
            audioDecoder = value as? String
            let codec = audioDecoder.flatMap(Self.formatToken)
            report?.updateMedia { $0.audioCodec = codec }
        case "hwdec-current":
            let hwdec = value as? String
            videoDecoder = hwdec.map { "Lucid (\($0))" }
            let decoderToken = hwdec.flatMap(Self.formatToken)
            report?.updateMedia { $0.hardwareDecoding = decoderToken }
        case "container-fps":
            sourceVideoFrameRate = value as? Double
            let fps = sourceVideoFrameRate
            report?.updateMedia { $0.contentFps = fps }
        case "avsync":
            throttleAvSyncGap((value as? Double).map { $0 * 1000 })
        case "demuxer-cache-duration", "frame-drop-count":
            var stats = diagnostics.liveTelemetry ?? LiveTelemetry()
            if name == "demuxer-cache-duration" { stats.forwardBufferSeconds = value as? Double }
            if name == "frame-drop-count" { stats.droppedFrameCount = (value as? Double).map(Int.init) }
            // A held A/V sync value rides along with this update.
            if let gap = pendingAvSyncGapMs {
                stats.avSyncGapMs = gap
                pendingAvSyncGapMs = nil
            }
            diagnostics.liveTelemetry = stats
        default:
            break
        }
    }

    /// mpv reports track ids as strings, or `no` and `auto`.
    private static func trackNumber(_ value: Any?) -> Int? {
        (value as? String).flatMap(Int.init)
    }

    private func readChapters(_ chapters: [[String: Any]]) {
        mediaChapters = chapters.enumerated().map { index, chapter in
            let number = index + 1
            let name = chapter["title"] as? String
                ?? String(localized: "Chapter \(number)", comment: "Fallback name for an untitled chapter")
            return MediaChapter(id: index, name: name, startSeconds: chapter["time"] as? Double ?? 0)
        }
    }

    private func readVideoParams(_ info: [String: Any]) {
        sourceVideoWidth = Int32(clamping: info["w"] as? Int64 ?? 0)
        sourceVideoHeight = Int32(clamping: info["h"] as? Int64 ?? 0)
        sourceVideoPixelAspectRatio = info["par"] as? Double ?? 1
        if let width = info["dw"] as? Int64, let height = info["dh"] as? Int64, width > 0, height > 0 {
            sourceDisplaySize = CGSize(width: Int(width), height: Int(height))
        } else {
            sourceDisplaySize = nil
        }
        refreshSubtitleGeometry()
        sourceVideoFormat = Self.format(info, dolbyVision: sourceDVProfile != nil)
        recordSourceVideo()
    }

    private func readAudioOutput(_ info: [String: Any]) {
        outputChannels = (info["channel-count"] as? Int64).map(Int.init)
        outputAudioFormat = info["format"] as? String
        audioOutputChanged()
        let (format, channels) = (outputAudioFormat, outputChannels)
        report?.updateMedia {
            $0.audioOutputFormat = format.flatMap(Self.formatToken)
            $0.audioOutputChannels = channels
            $0.audioPassthrough = format.map { $0.hasPrefix("spdif") }
        }
        report?.refreshAudioRoute()
        trace?.event("mpv_audio_output", fields: "format=\(outputAudioFormat ?? "unknown") "
            + "channels=\(outputChannels ?? 0) apple_mode=\(Self.appleRenderingMode)")
    }

    private static func format(_ info: [String: Any], dolbyVision: Bool) -> VideoFormat {
        if dolbyVision { return .dolbyVision }
        switch info["gamma"] as? String {
        case "pq", "smpte2084": return .hdr10
        case "hlg", "arib-std-b67": return .hlg
        default: return .sdr
        }
    }

    private func throttleAvSyncGap(_ gap: Double?) {
        pendingAvSyncGapMs = .some(gap)
        let wait = lastAvSyncPublishUptime + Self.avSyncPublishInterval - ProcessInfo.processInfo.systemUptime
        guard wait > 0 else {
            publishPendingAvSyncGap()
            return
        }
        guard avSyncPublishTask == nil else { return }
        let token = generation
        avSyncPublishTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled, token == generation else { return }
            avSyncPublishTask = nil
            publishPendingAvSyncGap()
        }
    }

    private func publishPendingAvSyncGap() {
        avSyncPublishTask?.cancel()
        avSyncPublishTask = nil
        guard let gap = pendingAvSyncGapMs else { return }
        pendingAvSyncGapMs = nil
        lastAvSyncPublishUptime = ProcessInfo.processInfo.systemUptime
        report?.avSync(ms: gap)
        var stats = diagnostics.liveTelemetry ?? LiveTelemetry()
        stats.avSyncGapMs = gap
        diagnostics.liveTelemetry = stats
    }
}

// MARK: - Events

extension VividMPVPlayer {
    func event(_ name: String, data: [String: Any]?, token: UInt64) {
        guard token == generation else { return }
        switch name {
        case "display-commit-lock":
            guard let transition = data?["transition"] as? String, ["start_file", "end_file"].contains(transition),
                  let wait = data?["wait_ms"] as? Double, wait.isFinite, wait >= 0,
                  let held = data?["held_ms"] as? Double, held.isFinite, held >= 0 else { return }
            trace?.event("mpv_display_commit_lock", fields: "transition=\(transition) wait_ms=\(wait) held_ms=\(held)")
        case "display-criteria-prepared":
            trace?.mark("mpv_display_criteria_prepared")
        case "display-switch-started":
            report?.settling()
            trace?.event("mpv_display_switch_started")
            recordPipelineSnapshot()
        case "display-switch-ended":
            report?.displaySwitched()
            trace?.event("mpv_display_switch_ended")
            recordPipelineSnapshot()
        case "file-loaded":
            isSessionReady = true
            startupProgress = nil
            applyInitialAudioSelection()
            updatePhase()
            trace?.mark("mpv_file_loaded")
        case "playback-restart":
            if keyframeResumePending {
                // Later seeks without an explicit precision are exact again.
                keyframeResumePending = false
                core?.setProperty("hr-seek", value: "default")
            }
            hasFirstFrameReadyForDisplay = true
            isSeeking = false
            isBuffering = false
            updatePhase()
            trace?.mark("mpv_playback_restart")
            trace?.seekPicture()
        case "end-file":
            handleEndFile(data)
        case "log-message":
            recordLogMessage(data)
        default:
            break
        }
    }

    private func recordLogMessage(_ data: [String: Any]?) {
        if source?.options.isLiveBroadcast == true, let status = LiveBroadcastEngine.refusedStatus(from: data) {
            broadcastRefusal = status
            LiveBroadcastRefusals.shared.note(status)
        }
        guard let fields = LucidLogDiagnostics.fields(from: data) else { return }
        if fields.hasPrefix("fault=") {
            let fault = String(fields.dropFirst("fault=".count))
            report?.audioFault(fault)
            if fault == LucidLogDiagnostics.recoverySeek { holdAirPlayStart() }
        } else if let state = LucidLogDiagnostics.passthroughPlayerState(from: fields) {
            report?.audioStartEvent(state)
        }
        trace?.event("mpv_audio_diagnostic", fields: fields)
        let snapshotEvents = ["raw_s=", "event=audio_transport ", "event=pcm_transport ", "event=audio_edge "]
        if snapshotEvents.contains(where: { fields.hasPrefix($0) }) {
            recordPipelineSnapshot()
        }
    }

    /// Lucid has just run the seek that starts AirPlay's clock. It would give
    /// up on compressed audio a second later, but the speakers can take
    /// nearly two. While its hold is on it doesn't give up, and it still
    /// notices the clock starting, so a start that works is no different.
    private func holdAirPlayStart() {
        guard let core, core.airPlayPCM else { return }
        airPlayStartHold?.cancel()
        core.setProperty(Self.startHoldOption, value: "yes")
        airPlayStartHold = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.airPlayStartHoldSeconds))
            guard !Task.isCancelled else { return }
            self?.endAirPlayStartHold()
        }
    }

    /// Hands start-up back to Lucid. A seek does this too: the audio starts
    /// again after one, and a clock that sticks there needs Lucid's rescue.
    func endAirPlayStartHold() {
        guard let hold = airPlayStartHold else { return }
        hold.cancel()
        airPlayStartHold = nil
        core?.setProperty(Self.startHoldOption, value: "no")
    }

    private static let startHoldOption = "ao-avfoundation-compressed-hold"

    private func handleEndFile(_ data: [String: Any]?) {
        if source?.options.isLiveBroadcast == true, let code = data?["error"] as? Int { return failBroadcast(code) }
        if let code = data?["error"] as? Int {
            fail(managedSource?.refusal ?? PlaybackErrorInfo(kind: .softwarePipelineFailed, message: "Lucid playback failed (\(code))."))
        } else if data?["reason"] as? Int == 0 {
            observeEndOfFile(true)
        } else {
            cancelEndConfirmation()
        }
    }

    /// Lucid hands over its log only once nothing else is waiting, so the
    /// line with the HTTP status can come just after the failure it explains.
    private func failBroadcast(_ code: Int) {
        let token = generation
        let refusal = broadcastRefusal
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard let self, generation == token, errorInfo == nil else { return }
            var status = refusal ?? broadcastRefusal
            if let status { LiveBroadcastRefusals.shared.used(status) }
            // Beside other channels the line goes to one of their players,
            // which can have a picture to see to first.
            for wait in [0, 80, 160] where status == nil && isBesideOthers {
                try? await Task.sleep(for: .milliseconds(wait))
                guard generation == token, errorInfo == nil else { return }
                status = LiveBroadcastRefusals.shared.take(after: refusalsBefore)
            }
            guard let status else {
                return fail(PlaybackErrorInfo(kind: .softwarePipelineFailed, message: "Lucid playback failed (\(code))."))
            }
            fail(PlaybackErrorInfo(kind: .sourceRefused, message: "The channel's server answered with status \(status).",
                                   underlyingCode: status))
        }
    }

    func cancelEndConfirmation() {
        endConfirmationTask?.cancel()
        endConfirmationTask = nil
    }

    private func observeEndOfFile(_ reached: Bool) {
        guard reached else {
            // An end that is called off before it's confirmed wasn't one, so
            // a Play pressed meanwhile is an ordinary request to play.
            if state != .ended { playRequestedAtEnd = false }
            cancelEndConfirmation()
            updatePhase()
            return
        }
        // The playhead stops at the end, and keep-open holds the last frame
        // under Next Up; neither is playback for the latest-playback record.
        report?.setPlaying(false)
        guard errorInfo == nil, state != .ended, endConfirmationTask == nil else { return }
        let token = generation
        let seekToken = seekGeneration
        // keep-open keeps the source for rewinding from Next Up. Its EOF
        // property can arrive before end-file(error), so queued errors win.
        endConfirmationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, generation == token,
                  seekGeneration == seekToken, errorInfo == nil else { return }
            endConfirmationTask = nil
            if let refusal = managedSource?.refusal {
                fail(refusal)
                return
            }
            guard isSessionReady, hasFirstFrameReadyForDisplay else {
                fail(PlaybackErrorInfo(kind: .softwarePipelineFailed,
                                       message: "The media stream ended before playback started."))
                return
            }
            isSeeking = false
            isBuffering = false
            playbackPhase = .ended
            state = .ended
        }
    }

    /// Trace fields for the playback pipeline: position, state, A/V sync and
    /// mpv's numeric cache fields, overall and for each stream.
    private func recordPipelineSnapshot() {
        guard trace != nil else { return }
        var fields = ["position_s=\(currentTime)", "playing=\(wantsPlay)", "buffering=\(isBuffering)",
                      "seeking=\(isSeeking)"]
        if let gap = pendingAvSyncGapMs ?? diagnostics.liveTelemetry?.avSyncGapMs, gap.isFinite {
            fields.append("avsync_ms=\(gap)")
        }
        let cacheKeys = ["fw-bytes", "total-bytes", "raw-input-rate", "reader-pts", "cache-end", "cache-duration",
                         "eof", "underrun", "idle"]
        for key in cacheKeys {
            if let number = cacheSnapshot[key] as? NSNumber, number.doubleValue.isFinite {
                fields.append("\(key)=\(number)")
            }
        }
        for stream in cacheSnapshot["ts-per-stream"] as? [[String: Any]] ?? [] {
            guard let type = stream["type"] as? String, ["audio", "video", "sub"].contains(type) else { continue }
            for key in ["reader-pts", "cache-end", "cache-duration"] {
                if let number = stream[key] as? NSNumber, number.doubleValue.isFinite {
                    fields.append("\(type)_\(key)=\(number)")
                }
            }
        }
        trace?.event("mpv_pipeline", fields: fields.joined(separator: " "))
    }

    #if VIVID_P8_TRIAL
    /// Trial builds trace the pipeline and the audio route every 2 seconds.
    func startAudioTrace(token: UInt64) {
        audioTraceTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
                guard let self, generation == token else { return }
                recordPipelineSnapshot()
                recordAudioRoute()
            }
        }
    }

    private func recordAudioRoute() {
        let session = AVAudioSession.sharedInstance()
        let airPlay = session.currentRoute.outputs.contains { $0.portType == .airPlay }
        let hdmi = session.currentRoute.outputs.contains { $0.portType == .HDMI }
        trace?.event("mpv_audio_route", fields:
            "airplay=\(airPlay) hdmi=\(hdmi) session_channels=\(session.outputNumberOfChannels) "
            + "sample_rate=\(session.sampleRate) latency_s=\(session.outputLatency) io_buffer_s=\(session.ioBufferDuration) "
            + "player_channels=\(outputChannels ?? 0) apple_mode=\(Self.appleRenderingMode)")
    }
    #endif
}
#endif
