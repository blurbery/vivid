// SPDX-License-Identifier: GPL-3.0-only
// Additional permission applies to Vivid's adapter only: LICENSE-APPLE-EXCEPTION.
#if os(iOS) || os(tvOS)
import AVFoundation

// MARK: - Transport

extension VividMPVPlayer {
    func play() {
        wantsPlay = true
        playRequestedAtEnd = state == .ended || endConfirmationTask != nil
        core?.setProperty("pause", value: "no")
        updatePhase()
    }

    func pause() {
        wantsPlay = false
        playRequestedAtEnd = false
        core?.setProperty("pause", value: "yes")
        updatePhase()
    }

    #if os(iOS)
    /// The app left with Background Playback off. Once the title has opened
    /// this is a pause like the Picture in Picture window's, so the
    /// controller's play intent follows it. A load still opening keeps the
    /// intent it was started with, which it applies when it finishes.
    func pauseForBackground() {
        guard pausesWhenBackgrounded else { return }
        if isSessionReady {
            windowTransportRequested(playing: false)
        } else {
            pause()
        }
    }
    #endif

    /// The speed the next load's core starts with. The outgoing one, paused
    /// by then, is left alone.
    var openingRate: Float {
        get { requestedRate }
        set { if newValue.isFinite, newValue > 0 { requestedRate = newValue } }
    }

    func setRate(_ rate: Float) {
        report?.settling()
        guard rate.isFinite, rate > 0 else { return }
        trace?.event("mpv_rate_requested", fields: "rate=\(rate) previous=\(requestedRate)")
        // Crossing 1x on an AC-3 or E-AC-3 track swaps compressed output for
        // PCM, or back, which replaces the audio output. With an audio
        // enhancement on, those tracks are decoded at every speed.
        let swapsAudioOutput = (rate == 1) != (requestedRate == 1) && activeAudioPassesThrough
            && !audioEnhancement.isActive && !openedBesideOthers
        requestedRate = rate
        guard let core else { return }
        let token = generation
        let previous = rateTask
        let spdif = openedBesideOthers ? "" : VividMPVAudio.spdifCodecs(rate: rate, enhancement: audioEnhancement)
        // Compressed packets can't pass through a tempo filter, so passthrough
        // ends before the speed leaves 1x and starts again after it returns.
        let changes = rate == 1
            ? [("speed", String(rate)), ("audio-spdif", spdif)]
            : [("audio-spdif", spdif), ("speed", String(rate))]
        rateTask = Task { @MainActor [weak self, weak core] in
            await previous?.value
            guard let self, let core, generation == token, !Task.isCancelled else { return }
            do {
                // An enhancement change that stopped part-way may have left a
                // filter or gain with Lucid. Neither can stay when
                // passthrough returns, so both are cleared first.
                if !spdif.isEmpty, audioEnhancementWritesIncomplete {
                    for (name, value) in [("af", ""), ("volume-gain", VividMPVAudio.defaultVolumeGain)] {
                        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                            core.setPropertyAsync(name, value: value) { continuation.resume(with: $0) }
                        }
                        guard generation == token, !Task.isCancelled else { return }
                    }
                }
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
                guard generation == token, !Task.isCancelled else { return }
                appliedRate = rate
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                fail(PlaybackErrorInfo(kind: .softwarePipelineFailed, message: "Lucid could not change playback speed."))
            }
        }
    }

    /// Whether the playing audio track is one Lucid passes through compressed
    /// at 1x with every enhancement off.
    var activeAudioPassesThrough: Bool {
        let codec = audioTracks.first { $0.id == activeAudioTrackIndex }?.codec ?? ""
        return ["ac3", "eac3"].contains(codec)
    }

    /// Applies Volume Boost, Enhanced Dialogue and Night Mode to playback
    /// that is already running, and keeps them for speed changes. With no
    /// load there is nothing to change: the next one reads Settings.
    func setAudioEnhancement(_ requested: VividAudioEnhancement) {
        guard !audioChangesHeld else { return }
        let enhancement = requested.supported(by: audioCapabilities)
        guard enhancement != audioEnhancement || audioEnhancementWritesIncomplete else { return }
        // Speed changes read this at once, so they plan for where the queue ends up.
        audioEnhancement = enhancement
        guard let core else {
            appliedAudioEnhancement = enhancement
            return
        }
        report?.settling()
        let token = generation
        // Queued behind any speed change: both write `audio-spdif`.
        let previousTask = rateTask
        rateTask = Task { @MainActor [weak self, weak core] in
            await previousTask?.value
            guard let self, let core, generation == token, !Task.isCancelled else { return }
            // A hand-off began while this waited its turn. Lucid is left as
            // it is, and the change is asked for again when the hand-off ends.
            guard !audioChangesHeld else {
                if audioEnhancement == enhancement { audioEnhancement = appliedAudioEnhancement }
                return
            }
            // Planned here, not when it was asked for, from what Lucid was
            // last given and the track playing now: an earlier change in the
            // queue may have failed, and the track may have changed since.
            // The speed is the one Lucid has, not the newest one asked for: a
            // speed change queued behind this one writes `audio-spdif` itself,
            // after its own `speed`.
            var changes = VividMPVAudio.liveChanges(from: appliedAudioEnhancement, to: enhancement,
                                                    rate: appliedRate,
                                                    passesThroughCodec: activeAudioPassesThrough,
                                                    capabilities: audioCapabilities,
                                                    rewritingAll: audioEnhancementWritesIncomplete)
            // Nothing is passed through beside other players.
            if openedBesideOthers { changes.removeAll { $0.name == "audio-spdif" } }
            trace?.event("mpv_audio_enhancement", fields: "boost=\(enhancement.boostPercent) "
                + "dialogue=\(enhancement.enhancedDialogue) night=\(enhancement.nightMode) "
                + "sets=\(changes.map(\.name).joined(separator: ","))")
            for change in changes {
                guard generation == token, !Task.isCancelled else { return }
                // A hand-off began between two writes. The rest is left
                // unwritten, and the change asked for again afterwards
                // writes everything.
                guard !audioChangesHeld else {
                    audioEnhancementWritesIncomplete = true
                    if audioEnhancement == enhancement { audioEnhancement = appliedAudioEnhancement }
                    return
                }
                // Drops the old output's queue, as in `setRate`.
                if change.seeksInPlace { core.command(["seek", "0", "relative+exact"]) }
                do {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        core.setPropertyAsync(change.name, value: change.value) { continuation.resume(with: $0) }
                    }
                } catch {
                    guard generation == token, !Task.isCancelled else { return }
                    // Playback carries on. The writes are ordered so that
                    // stopping part-way never leaves a filter or gain on a
                    // bitstream: Lucid is left decoding with at most part of
                    // the change. The adapter goes back to what Lucid last
                    // took in full for the next speed change, and the next
                    // enhancement change, the same one asked again included,
                    // writes all three properties, since Lucid may hold some
                    // of this one's.
                    trace?.event("mpv_audio_enhancement_failed", fields: "property=\(change.name)")
                    audioEnhancementWritesIncomplete = true
                    if audioEnhancement == enhancement { audioEnhancement = appliedAudioEnhancement }
                    return
                }
            }
            guard generation == token, !Task.isCancelled else { return }
            appliedAudioEnhancement = enhancement
            audioEnhancementWritesIncomplete = false
        }
    }

    /// Holds every audio change back from Lucid, a queued one included,
    /// while an AirPlay receiver plays the title, and lets them through again
    /// afterwards. The caller applies the saved settings again then.
    func holdAudioChanges(_ held: Bool) {
        audioChangesHeld = held
    }

    /// Moves the sound later (above zero) or earlier against the picture.
    /// Lucid only reschedules the picture against its audio clock, so the
    /// audio output, its queue and passthrough are untouched.
    func setAudioDelay(milliseconds: Int) {
        guard !audioChangesHeld else { return }
        let delay = VividAudioDelay.snapped(milliseconds)
        guard delay != audioDelayMs else { return }
        audioDelayMs = delay
        guard let core else { return }
        // The picture drops or holds frames for a moment to take up the change.
        report?.settling()
        trace?.event("mpv_audio_delay", fields: "ms=\(delay)")
        core.setProperty("audio-delay", value: VividMPVAudio.audioDelay(milliseconds: delay))
    }

    /// A Play pressed at the end that mpv hasn't taken, which the next seek
    /// drops unless the seek is told to keep it.
    var holdsPlayPressedAtEnd: Bool { wantsPlay && playRequestedAtEnd }

    /// Seeks exactly, within the duration once it's known, and fails playback
    /// if the seek hasn't finished after 15 seconds.
    ///
    /// `keepingPlayPressedAtEnd` is for a Play that belongs to this seek
    /// (Keep Watching, a Prism catch-up): it plays on from the target.
    func seek(to seconds: Double, keepingPlayPressedAtEnd: Bool = false) async {
        guard let core, seconds.isFinite else { return }
        // Asked to play at the end of a file, mpv was seen to pause itself
        // again without reporting it, leaving `wantsPlay` true over a paused
        // mpv. The seek then lands paused, like any rewind from the end, and
        // the pause is written ahead of it so nothing plays in between. A
        // request to play made before the end (playback that runs into an
        // end that isn't confirmed, say) is left alone.
        var playsBehindSeek = false
        if wantsPlay && playRequestedAtEnd {
            if keepingPlayPressedAtEnd {
                playsBehindSeek = true
            } else {
                wantsPlay = false
                core.setProperty("pause", value: "yes")
            }
        }
        playRequestedAtEnd = false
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
        // mpv never took the Play pressed at the end, so the one this seek
        // keeps is written again behind the seek, where mpv does take it.
        if playsBehindSeek { core.setProperty("pause", value: "no") }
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
        report?.setPlaying(isSessionReady && hasFirstFrameReadyForDisplay && wantsPlay
            && !isSeeking && !isBuffering && errorInfo == nil && state != .ended && endConfirmationTask == nil)
        // A seek the viewer is waiting on counts as loading, not as a pause.
        report?.setSeeking(isSessionReady && wantsPlay && isSeeking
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
        report?.end(reason: "failed_\(error.kind.rawValue)")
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
