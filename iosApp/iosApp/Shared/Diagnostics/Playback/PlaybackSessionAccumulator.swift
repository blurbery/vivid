#if os(iOS) || os(tvOS)
import Foundation

/// Counts what went wrong in one playback session. Pure value logic with an
/// injected clock, so it can be tested without a player.
///
/// mpv's frame counters are cumulative for the file. Each sample adds only
/// the change since the previous one, so a seek or reload that resets a
/// counter can't produce a negative or doubled count. Changes during warm-up
/// (start, seek, resume, buffering recovery and display switches) are kept
/// separately, because some dropped frames there are normal.
struct PlaybackSessionAccumulator {
    /// How long after start, seek, resume, buffering or a display switch
    /// frame drops are treated as warm-up rather than a problem.
    static let warmupSeconds: TimeInterval = 5
    /// Drift beyond this is noticeable lip-sync error.
    static let avSyncThresholdMs: Double = 100
    static let maxTimelineMinutes = 240
    /// Fault names come from a fixed list, but cap the distinct names anyway
    /// so the session can never grow with the length of the movie.
    static let maxFaultKinds = 16
    /// Controls going away sooner than this after appearing count as an
    /// early hide. They normally stay 5 seconds after the last interaction.
    static let earlyControlsHideSeconds: TimeInterval = 1.5
    static let maxRecentControlsHides = 10
    /// The playhead not moving this long in steady playback, without
    /// buffering, is a stall. On AirPlay this is how a parked speaker clock
    /// shows: video waits for it, so A/V sync stays near zero.
    static let stallSeconds: TimeInterval = 2
    /// How many of the latest interruptions, route changes, holds and stalls
    /// are kept one by one. Older ones stay in the counts.
    static let maxRecentAudioEvents = 10
    /// A stall names an interruption, route change or hold from this long
    /// before the playhead stopped up to when the stall was noticed. Resuming
    /// is followed by 5 seconds of warm-up, when a stall can't start, so this
    /// is longer.
    static let stallContextSeconds: TimeInterval = 15
    /// Every stall context fits: three audio paths, each with or without
    /// each of the three things a stall can follow.
    static let maxStallContexts = 24
    /// How many of the audio output's first steps are kept.
    static let maxAudioStartEvents = 24

    private(set) var totals = PlaybackSessionReport.Totals()
    private(set) var minutes: [Int: PlaybackSessionReport.Minute] = [:]

    private var lastTick: TimeInterval?
    private var warmupUntil: TimeInterval
    private var playing = false
    private var buffering = false
    /// False while the app is in the background playing audio only, when
    /// video frame counts and A/V sync mean nothing.
    private var videoVisible = true
    /// A seek the viewer is waiting on, before (or without) the player
    /// reporting buffering. Time spent here is loading, not a pause.
    private var seeking = false
    /// The current stretch of waiting, counted with the same capped ticks as
    /// `waitSeconds`, so a suspended app can't turn it into an hour.
    private var currentWaitSeconds: TimeInterval = 0
    /// Buffering before the first played second is startup, not a rebuffer.
    private var bufferingIsRebuffer = false
    private var lastAvSyncMs: Double?
    private var lastCounters: [Counter: Int] = [:]
    private let startedAt: TimeInterval
    /// Until the playhead first moves, a shown first frame is held (on
    /// AirPlay, until the speakers start), so that time isn't playback.
    private var playheadStarted = false
    private var lastPosition: Double?
    /// When the last position sample arrived, so a stall grows by the time
    /// between samples, not by other updates' ticks.
    private var lastPositionAt: TimeInterval?
    private var lastMoveAt: TimeInterval?
    /// How long the playhead has gone without moving in steady playback.
    /// Each position sample adds the time since the previous one, 5 seconds
    /// at most, as `tick` does. This is a stall's length wherever it shows.
    private var stillSeconds: TimeInterval = 0
    private var stalled = false
    private var audioPassthrough: Bool?
    private var lastInterruptionAt: TimeInterval?
    private var lastRouteChangeAt: TimeInterval?
    private var lastHoldAt: TimeInterval?
    /// The player's hold in progress. `key` is its name in `localHolds`.
    private var hold: (key: String, began: TimeInterval)?

    enum Counter: CaseIterable { case dropped, decoderDropped, delayed }

    init(startedAt now: TimeInterval) {
        startedAt = now
        warmupUntil = now + Self.warmupSeconds
        lastTick = now
        totals.pausedSeconds = 0
        totals.waitSeconds = 0
        totals.longestWaitSeconds = 0
        // Zero, not nil, says this build recorded them and none happened.
        totals.interruptionsBegan = 0
        totals.interruptionsEnded = 0
        totals.interruptionsEndedShouldResume = 0
        totals.localHeldSeconds = 0
        totals.longestStallSeconds = 0
    }

    private var minuteIndex: Int { min(Int(totals.playedSeconds / 60), Self.maxTimelineMinutes - 1) }

    private func inWarmup(_ now: TimeInterval) -> Bool { now < warmupUntil }

    /// Loading the viewer is waiting on: buffering that isn't a rebuffer, or
    /// a seek the player hasn't reported buffering for.
    private var isWaiting: Bool { buffering ? !bufferingIsRebuffer : seeking }

    mutating func markWarmup(at now: TimeInterval) {
        warmupUntil = max(warmupUntil, now + Self.warmupSeconds)
        // Nothing stalls in warm-up, and a stall from before it ends here.
        resetStallTracking(at: now)
    }

    /// The playhead moved, or this isn't steady playback: no stall is in
    /// progress and the next one is timed from now.
    private mutating func resetStallTracking(at now: TimeInterval) {
        lastMoveAt = now
        stillSeconds = 0
        stalled = false
    }

    /// Advances played time. Call regularly, at least once a second, and on
    /// every state change so time is attributed to the right state.
    mutating func tick(at now: TimeInterval) {
        defer { lastTick = now }
        guard let lastTick, now > lastTick else { return }
        let elapsed = min(now - lastTick, 5)
        if isWaiting {
            // Loading after opening, seeking or resuming isn't a rebuffer,
            // but it's still time the viewer spent waiting.
            totals.waitSeconds = (totals.waitSeconds ?? 0) + elapsed
            currentWaitSeconds += elapsed
            totals.longestWaitSeconds = max(totals.longestWaitSeconds ?? 0, currentWaitSeconds)
            return
        }
        if buffering {
            totals.rebufferSeconds += elapsed
            let index = minuteIndex
            minutes[index, default: .init(minute: index)].rebufferSeconds += elapsed
            return
        }
        guard playing else {
            if playheadStarted { totals.pausedSeconds = (totals.pausedSeconds ?? 0) + elapsed }
            return
        }
        guard playheadStarted else {
            totals.warmupSeconds += elapsed
            return
        }
        totals.playedSeconds += elapsed
        if inWarmup(now) {
            totals.warmupSeconds += elapsed
        } else if let drift = lastAvSyncMs, abs(drift) > Self.avSyncThresholdMs {
            totals.avSyncOver100msSeconds += elapsed
        }
    }

    mutating func setPlaying(_ isPlaying: Bool, at now: TimeInterval) {
        tick(at: now)
        if isPlaying && !playing {
            markWarmup(at: now)
            if totals.firstFrameSeconds == nil { totals.firstFrameSeconds = Self.rounded(now - startedAt) }
        }
        playing = isPlaying
    }

    /// The playhead position, read once a second. Nil when the player
    /// didn't report one; then the playhead is assumed to be moving.
    mutating func position(_ seconds: Double?, at now: TimeInterval) {
        let previousSample = lastPositionAt ?? now
        lastPositionAt = now
        tick(at: now)
        guard let seconds, seconds.isFinite else {
            if playing, !playheadStarted { startPlayhead(at: now) }
            resetStallTracking(at: now)
            return
        }
        defer { lastPosition = seconds }
        let moved = lastPosition.map { abs(seconds - $0) >= 0.05 } ?? false
        if moved, playing, !playheadStarted { startPlayhead(at: now) }
        // Only steady playback can stall; anything else restarts the timer.
        guard playing, playheadStarted, !buffering, !inWarmup(now), !moved, let since = lastMoveAt else {
            resetStallTracking(at: now)
            return
        }
        let elapsed = max(0, min(now - previousSample, 5))
        stillSeconds += elapsed
        guard stalled || stillSeconds >= Self.stallSeconds else { return }
        // The sample that notices a stall counts the whole run so far.
        let began = !stalled
        let added = began ? stillSeconds : elapsed
        if began {
            stalled = true
            totals.stalls += 1
        }
        let index = minuteIndex
        totals.stallSeconds += added
        minutes[index, default: .init(minute: index)].stallSeconds += added
        noteStall(began: began, since: since)
    }

    private mutating func startPlayhead(at now: TimeInterval) {
        playheadStarted = true
        totals.playbackStartSeconds = Self.rounded(now - startedAt)
    }

    private static func rounded(_ seconds: TimeInterval) -> Double { (seconds * 10).rounded() / 10 }

    mutating func setBuffering(_ isBuffering: Bool, at now: TimeInterval) {
        tick(at: now)
        guard isBuffering != buffering else { return }
        buffering = isBuffering
        if isBuffering {
            // Refilling just after starting, seeking, resuming or a display
            // switch is expected; only a stall in steady playback counts.
            bufferingIsRebuffer = totals.playedSeconds > 0 && !inWarmup(now)
            if bufferingIsRebuffer { totals.rebuffers += 1 }
        } else {
            markWarmup(at: now)
        }
        if !isWaiting { currentWaitSeconds = 0 }
    }

    /// A seek is in progress while the viewer wants playback. Seeks while
    /// paused aren't reported, so they stay paused time.
    mutating func setSeeking(_ isSeeking: Bool, at now: TimeInterval) {
        tick(at: now)
        seeking = isSeeking
        if !isWaiting { currentWaitSeconds = 0 }
    }

    mutating func seeked(at now: TimeInterval) {
        tick(at: now)
        totals.seeks += 1
        markWarmup(at: now)
        lastAvSyncMs = nil
    }

    /// Video went out of view (background audio) or came back.
    mutating func setVideoVisible(_ visible: Bool, at now: TimeInterval) {
        tick(at: now)
        guard visible != videoVisible else { return }
        videoVisible = visible
        lastAvSyncMs = nil
        markWarmup(at: now)
    }

    mutating func displaySwitched(at now: TimeInterval) {
        tick(at: now)
        totals.displaySwitches += 1
        markWarmup(at: now)
    }

    mutating func reloaded(at now: TimeInterval) {
        tick(at: now)
        totals.reloads += 1
        markWarmup(at: now)
        lastAvSyncMs = nil
    }

    mutating func audioOutputChanged(at now: TimeInterval) {
        tick(at: now)
        totals.audioOutputChanges += 1
        markWarmup(at: now)
    }

    /// A cumulative mpv frame counter. Nil leaves the counter unmeasured.
    mutating func counter(_ counter: Counter, value: Int?, at now: TimeInterval) {
        guard let value, value >= 0 else { return }
        tick(at: now)
        defer { lastCounters[counter] = value }
        if totalValue(counter) == nil { setTotal(counter, 0) }
        guard let previous = lastCounters[counter] else {
            // The first sample is a baseline. Anything counted before the
            // recorder started belongs to startup.
            if counter == .dropped, value > 0 { totals.warmupDroppedFrames = (totals.warmupDroppedFrames ?? 0) + value }
            return
        }
        guard value > previous else { return } // reset after a reload or seek
        let delta = value - previous
        guard videoVisible else { return }
        if inWarmup(now) || !playing || buffering {
            // Only dropped frames are kept for warm-up; late and decoder
            // drops there are normal and not reported.
            if counter == .dropped { totals.warmupDroppedFrames = (totals.warmupDroppedFrames ?? 0) + delta }
            return
        }
        setTotal(counter, (totalValue(counter) ?? 0) + delta)
        var minute = minutes[minuteIndex, default: .init(minute: minuteIndex)]
        switch counter {
        case .dropped: minute.droppedFrames += delta
        case .decoderDropped: minute.decoderDroppedFrames += delta
        case .delayed: minute.delayedFrames += delta
        }
        minutes[minuteIndex] = minute
    }

    mutating func avSync(ms: Double?, at now: TimeInterval) {
        tick(at: now)
        // A reading from warm-up mustn't count as drift once warm-up ends.
        guard let ms, ms.isFinite, playing, !buffering, videoVisible, !inWarmup(now) else { lastAvSyncMs = nil; return }
        lastAvSyncMs = ms
        let drift = abs(ms)
        totals.maxAvSyncMs = max(totals.maxAvSyncMs ?? 0, drift)
        var minute = minutes[minuteIndex, default: .init(minute: minuteIndex)]
        minute.maxAvSyncMs = max(minute.maxAvSyncMs ?? 0, drift)
        minutes[minuteIndex] = minute
    }

    mutating func audioFault(_ name: String, at now: TimeInterval) {
        tick(at: now)
        var token = VividMPVPlayer.formatToken(name) ?? "other"
        if totals.audioFaults[token] == nil, totals.audioFaults.count >= Self.maxFaultKinds { token = "other" }
        totals.audioFaults[token, default: 0] += 1
        if ["playback_not_engaged", "compressed_start_failed"].contains(token) { audioStartEvent(token, at: now) }
        let index = minuteIndex
        minutes[index, default: .init(minute: index)].faults[token, default: 0] += 1
    }

    /// A step of the audio output starting, as a fixed token, with a second
    /// one after a colon. The first ones are kept, unlike the recent lists:
    /// they are what says why a title opened without sound.
    mutating func audioStartEvent(_ step: String, at now: TimeInterval) {
        var steps = totals.audioStart ?? []
        guard steps.count < Self.maxAudioStartEvents else { return }
        // Checked here, as `formatToken` takes 24 characters and Apple's
        // longest reason for waiting has 25.
        let isToken = step.count <= 48 && step.allSatisfy { ("a"..."z").contains($0) || $0 == "_" || $0 == ":" }
        let step = isToken ? step : "other"
        steps.append("\(step) at \(Self.rounded(max(0, now - startedAt))) s")
        totals.audioStart = steps
    }

    /// When the controls last appeared and what showed them.
    private var controlsShownAt: TimeInterval?
    private var controlsShownBy = "other"

    /// The player controls appearing or going away. Causes are fixed tokens
    /// from the player, never free text.
    mutating func controlsChanged(visible: Bool, cause: String, at now: TimeInterval) {
        let cause = VividMPVPlayer.formatToken(cause) ?? "other"
        guard !visible else {
            totals.controlsShown = (totals.controlsShown ?? 0) + 1
            controlsShownAt = now
            controlsShownBy = cause
            return
        }
        guard let shownAt = controlsShownAt else { return }
        controlsShownAt = nil
        let visibleSeconds = max(0, now - shownAt)
        let visibleMs = Int((visibleSeconds * 1000).rounded())
        totals.shortestControlsVisibleMs = min(totals.shortestControlsVisibleMs ?? visibleMs, visibleMs)
        guard visibleSeconds < Self.earlyControlsHideSeconds else { return }
        var early = totals.controlsHiddenEarly ?? [:]
        var key = "\(controlsShownBy)>\(cause)"
        if early[key] == nil, early.count >= Self.maxFaultKinds { key = "other" }
        early[key, default: 0] += 1
        totals.controlsHiddenEarly = early
        var recent = totals.recentEarlyControlsHides ?? []
        recent.append("\(key) \(visibleMs) ms")
        totals.recentEarlyControlsHides = Array(recent.suffix(Self.maxRecentControlsHides))
    }

    mutating func networkKbps(_ kbps: Int?) {
        guard let kbps, kbps > 0 else { return }
        totals.lowestNetworkKbps = min(totals.lowestNetworkKbps ?? kbps, kbps)
    }

    /// The app's memory use with each sample. A minute keeps its highest
    /// reading, so steady growth towards the system's limit shows.
    mutating func memory(mb: Int?) {
        guard let mb, mb > 0 else { return }
        let index = minuteIndex
        var minute = minutes[index, default: .init(minute: index)]
        minute.memoryMB = max(minute.memoryMB ?? 0, mb)
        minutes[index] = minute
    }

    mutating func ended(reason: String, at now: TimeInterval) {
        tick(at: now)
        totals.endReason = reason
        localHoldEnded(by: "session_end", at: now)
    }

    // MARK: Interruptions, route changes, holds, resets and what a stall followed

    // None of these moves played time or starts a warm-up, so the other
    // totals and the timeline read the same with or without them.

    /// Whether mpv is sending compressed audio to Lucid's passthrough output.
    mutating func setAudioPassthrough(_ passthrough: Bool?) { audioPassthrough = passthrough }

    /// An audio session interruption beginning or ending. `reason` is a
    /// fixed token, nil where the system doesn't give one.
    mutating func audioInterruption(began: Bool, reason: String?, shouldResume: Bool, at now: TimeInterval) {
        lastInterruptionAt = now
        var entry = began ? "began" : "ended"
        if began {
            totals.interruptionsBegan = (totals.interruptionsBegan ?? 0) + 1
            if let reason = reason.flatMap(VividMPVPlayer.formatToken) {
                Self.count(reason, in: &totals.interruptionReasons)
                entry += ":\(reason)"
            }
        } else {
            totals.interruptionsEnded = (totals.interruptionsEnded ?? 0) + 1
            if shouldResume {
                totals.interruptionsEndedShouldResume = (totals.interruptionsEndedShouldResume ?? 0) + 1
                entry += ":should_resume"
            }
        }
        Self.append("\(entry) at \(offset(now)) s", to: &totals.recentInterruptions)
    }

    /// A route change that wasn't Vivid's own category change, as it
    /// arrives: its count, and its time for a stall's context.
    mutating func audioRouteChanged(reason: String, at now: TimeInterval) {
        lastRouteChangeAt = now
        Self.count(VividMPVPlayer.formatToken(reason) ?? "other", in: &totals.routeChanges)
    }

    /// The same change's entry in the recent list, added once the output it
    /// changed to has been read. `now` is when the change arrived. The
    /// outputs are port-type tokens, never a port's name.
    mutating func audioRouteChangeOutputs(reason: String, from old: String, to new: String, at now: TimeInterval) {
        let reason = VividMPVPlayer.formatToken(reason) ?? "other"
        let old = VividMPVPlayer.formatToken(old) ?? "other"
        let new = VividMPVPlayer.formatToken(new) ?? "other"
        Self.append("\(reason):\(old)>\(new) at \(offset(now)) s", to: &totals.recentRouteChanges)
    }

    /// The playback controller holding the player for an interruption or a
    /// lost personal output. `pausing` is whether Vivid meant to be playing
    /// (the play intent or Picture in Picture's Play); when it didn't, the
    /// controller only holds for an interruption. A report while a hold is
    /// open changes nothing: headphones lost during an interruption keep the
    /// open hold, under its own name, until Play.
    mutating func localHoldBegan(reason: String, pausing: Bool, at now: TimeInterval) {
        guard hold == nil else { return }
        let reason = VividMPVPlayer.formatToken(reason) ?? "other"
        let key = pausing ? reason : "\(reason)_while_paused"
        hold = (key: key, began: now)
        lastHoldAt = now
        Self.count(key, in: &totals.localHolds)
    }

    /// What ended the hold: play, window_play, interruption_ended or
    /// session_end. Nothing is recorded when no hold is open, as when the
    /// hold began before this record did.
    mutating func localHoldEnded(by cause: String, at now: TimeInterval) {
        guard let open = hold else { return }
        hold = nil
        lastHoldAt = now
        let cause = VividMPVPlayer.formatToken(cause) ?? "other"
        let seconds = max(0, now - open.began)
        totals.localHeldSeconds = (totals.localHeldSeconds ?? 0) + seconds
        Self.count(cause, in: &totals.localHoldEnds)
        Self.append("\(open.key)>\(cause) \(Int(seconds.rounded())) s at \(offset(open.began)) s",
                    to: &totals.recentLocalHolds)
    }

    /// The system's media services restarted while a player was open. The
    /// count stays nil in a record that saw none.
    mutating func mediaServicesReset(at now: TimeInterval) {
        totals.mediaServicesResets = (totals.mediaServicesResets ?? 0) + 1
    }

    /// A step of the player's rebuild after a reset, as a fixed token from
    /// the player: started, rebuilt, failed, cancelled, deferred, reanchored
    /// or not_needed. Nil in a record that saw none.
    mutating func mediaServicesRebuild(_ outcome: String, at now: TimeInterval) {
        let outcome = VividMPVPlayer.formatToken(outcome) ?? "other"
        Self.count(outcome, in: &totals.mediaServicesRebuilds)
        Self.append("\(outcome) at \(offset(now)) s", to: &totals.recentMediaServicesRebuilds)
    }

    /// Keeps the longest stall and the latest ones. The stall in progress is
    /// always the last entry, which grows with it. A stall's length is the
    /// same run of position samples the total and the timeline count, so
    /// the four agree; `since`, when the playhead stopped, is its time.
    private mutating func noteStall(began: Bool, since: TimeInterval) {
        let seconds = stillSeconds
        totals.longestStallSeconds = max(totals.longestStallSeconds ?? 0, Self.rounded(seconds))
        var recent = totals.recentStalls ?? []
        let context: String
        if began {
            context = stallContext(since: since)
            Self.count(context, in: &totals.stallContexts, limit: Self.maxStallContexts)
        } else {
            // Keep the context the stall was first noticed with.
            context = recent.popLast()?.split(separator: " ").first.map(String.init) ?? stallContext(since: since)
        }
        recent.append("\(context) \(Int(seconds.rounded())) s at \(offset(since)) s")
        totals.recentStalls = Array(recent.suffix(Self.maxRecentAudioEvents))
    }

    /// The audio path, then what happened shortly before the stall, for
    /// example "passthrough,after_interruption". It's worked out when the
    /// stall is noticed, at least 2 seconds after the playhead stopped
    /// (`since`), at the next position reading, so an event in that gap counts as well, and the
    /// audio path is the one at that moment.
    private func stallContext(since: TimeInterval) -> String {
        var tokens = [audioPassthrough.map { $0 ? "passthrough" : "pcm" } ?? "audio_unknown"]
        let earliest = since - Self.stallContextSeconds
        if let at = lastHoldAt, at >= earliest { tokens.append("after_hold") }
        if let at = lastInterruptionAt, at >= earliest { tokens.append("after_interruption") }
        if let at = lastRouteChangeAt, at >= earliest { tokens.append("after_route_change") }
        return tokens.joined(separator: ",")
    }

    /// Whole seconds since the session opened, paused time included.
    private func offset(_ now: TimeInterval) -> Int { max(0, Int((now - startedAt).rounded())) }

    private static func count(_ key: String, in counts: inout [String: Int]?, limit: Int = maxFaultKinds) {
        var values = counts ?? [:]
        let key = values[key] == nil && values.count >= limit ? "other" : key
        values[key, default: 0] += 1
        counts = values
    }

    private static func append(_ entry: String, to list: inout [String]?) {
        list = Array(((list ?? []) + [entry]).suffix(maxRecentAudioEvents))
    }

    /// Minutes with a memory reading or a problem, oldest first.
    var timeline: [PlaybackSessionReport.Minute] {
        minutes.values.filter { !$0.isQuiet || $0.memoryMB != nil }.sorted { $0.minute < $1.minute }
    }

    private func totalValue(_ counter: Counter) -> Int? {
        switch counter {
        case .dropped: totals.droppedFrames
        case .decoderDropped: totals.decoderDroppedFrames
        case .delayed: totals.delayedFrames
        }
    }

    private mutating func setTotal(_ counter: Counter, _ value: Int) {
        switch counter {
        case .dropped: totals.droppedFrames = value
        case .decoderDropped: totals.decoderDroppedFrames = value
        case .delayed: totals.delayedFrames = value
        }
    }
}
#endif
