// SPDX-License-Identifier: GPL-3.0-only
// Additional permission applies to Vivid's adapter only: LICENSE-APPLE-EXCEPTION.
#if os(iOS) || os(tvOS)
import AVFoundation

// MARK: - Transport

extension VividMPVPlayer {
    func play() {
        wantsPlay = true
        core?.setProperty("pause", value: "no")
        updatePhase()
    }

    func pause() {
        wantsPlay = false
        core?.setProperty("pause", value: "yes")
        updatePhase()
    }

    func setRate(_ rate: Float) {
        PlaybackSessionRecorder.shared.settling()
        guard rate.isFinite, rate > 0 else { return }
        trace?.event("mpv_rate_requested", fields: "rate=\(rate) previous=\(requestedRate)")
        // Crossing 1x on an AC-3 or E-AC-3 track swaps compressed output for
        // PCM, or back, which replaces the audio output. With Volume Boost or
        // Enhanced Dialogue on, those tracks are decoded at every speed.
        let codec = audioTracks.first { $0.id == activeAudioTrackIndex }?.codec ?? ""
        let swapsAudioOutput = (rate == 1) != (requestedRate == 1) && ["ac3", "eac3"].contains(codec)
            && !audioEnhancement.isActive
        requestedRate = rate
        guard let core else { return }
        let token = generation
        let previous = rateTask
        let spdif = VividMPVAudio.spdifCodecs(rate: rate, enhancement: audioEnhancement)
        // Compressed packets can't pass through a tempo filter, so passthrough
        // ends before the speed leaves 1x and starts again after it returns.
        let changes = rate == 1
            ? [("speed", String(rate)), ("audio-spdif", spdif)]
            : [("audio-spdif", spdif), ("speed", String(rate))]
        rateTask = Task { @MainActor [weak self, weak core] in
            await previous?.value
            guard let self, let core, generation == token, !Task.isCancelled else { return }
            do {
                for (name, value) in changes {
                    guard generation == token, !Task.isCancelled else { return }
                    if name == "audio-spdif", swapsAudioOutput {
                        // Otherwise mpv plays out the old output's queue (about seven
                        // seconds over AirPlay) with the picture held, then shows the
                        // picture silent until it reaches the audio. Seeking in place
                        // drops that queue and restarts both together. The seek is
                        // queued just before the option so mpv takes both before
                        // decoding again.
                        core.command(["seek", "0", "relative+exact"])
                    }
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        core.setPropertyAsync(name, value: value) { continuation.resume(with: $0) }
                    }
                }
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                fail(PlaybackErrorInfo(kind: .softwarePipelineFailed, message: "Lucid could not change playback speed."))
            }
        }
    }

    /// Seeks exactly, within the duration once it's known, and fails playback
    /// if the seek hasn't finished after 15 seconds.
    func seek(to seconds: Double) async {
        guard let core, seconds.isFinite else { return }
        cancelEndConfirmation()
        let token = generation
        seekGeneration &+= 1
        let seekToken = seekGeneration
        isSeeking = true
        state = .seeking
        updatePhase()
        trace?.beginSeek(target: seconds)
        let target = max(0, duration > 0 ? min(seconds, duration) : seconds)
        core.command(["seek", String(target), "absolute+exact"])
        for _ in 0..<300 {
            try? await Task.sleep(for: .milliseconds(50))
            if Task.isCancelled || token != generation || seekToken != seekGeneration || !isSeeking || errorInfo != nil {
                return
            }
        }
        fail(PlaybackErrorInfo(kind: .softwarePipelineFailed, message: "The Lucid seek did not complete."))
    }

    func prepareForItemReplacement() {
        pause()
        hasFirstFrameReadyForDisplay = false
    }

    #if os(iOS)
    /// Hides Lucid's picture (and the subtitles drawn into it) while an
    /// AirPlay receiver plays the title, the way an external screen does, so
    /// the phone shows only its black video area.
    func setPictureHiddenForAirPlay(_ hidden: Bool) {
        core?.setVisible(!hidden)
    }
    #endif

    func updatePhase() {
        // The latest-playback session counts only time with video actually
        // on screen, so opening the file is never mistaken for playback.
        PlaybackSessionRecorder.shared.setPlaying(isSessionReady && hasFirstFrameReadyForDisplay && wantsPlay
            && !isSeeking && !isBuffering && errorInfo == nil && state != .ended && endConfirmationTask == nil)
        // A seek the viewer is waiting on counts as loading, not as a pause.
        PlaybackSessionRecorder.shared.setSeeking(isSessionReady && wantsPlay && isSeeking
            && errorInfo == nil && state != .ended)
        guard isSessionReady, errorInfo == nil, state != .ended else { return }
        if isSeeking {
            state = .seeking
            playbackPhase = .seeking
        } else if !wantsPlay {
            state = .paused
            playbackPhase = .paused
        } else if isBuffering {
            playbackPhase = .rebuffering
        } else {
            state = .playing
            playbackPhase = .playing
        }
    }

    func fail(_ error: PlaybackErrorInfo) {
        cancelEndConfirmation()
        core?.setProperty("pause", value: "yes")
        errorInfo = error
        state = .error(error.message)
        playbackPhase = .error(error.message)
        PlaybackSessionRecorder.shared.end(reason: "failed_\(error.kind.rawValue)")
        isBuffering = false
        isSeeking = false
        trace?.event("mpv_failed", fields: "kind=\(error.kind.rawValue)")
    }

    /// Fails the load and returns the error for the caller to throw.
    func failure(_ error: PlaybackErrorInfo) -> PlaybackErrorInfo {
        fail(error)
        return error
    }
}
#endif
