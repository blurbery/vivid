import AVFoundation
import Foundation

/// A viewer who isn't at live: they paused the channel, went back on it, or
/// are watching something that has been on.
///
/// A place is always a time on the clock (`LivePlaceClock`). What the engine
/// holds is played from memory. Anything else is asked for again from that
/// time, through the same opening as a change of channel, so the stream before
/// has closed first. Nothing is written anywhere.
///
/// On a channel with no past that nobody pauses, none of this runs.
extension LiveBroadcastPlayer {
    // MARK: What the controls ask

    /// At live, and not paused or behind.
    var isLive: Bool { standing?.isLive ?? true }
    /// What's playing comes from the channel's past.
    var isInPast: Bool { if case .past = spot { true } else { false } }
    /// The same as not `isLive`, from the player itself: what the controls are
    /// told changes once a second.
    var isBehindOrPaused: Bool { isInPast || clock != nil || isParked }
    /// The service keeps what the channel has broadcast.
    var hasPast: Bool { reach != nil }

    /// What's on at the place reached began long enough ago to ask for, and
    /// the guide says when.
    var canStartOver: Bool {
        guard let reach, let programme, !programme.isFiller else { return false }
        let ago = today.timeIntervalSince(programme.start)
        return ago >= LiveJump.joinsLive && ago <= reach
    }

    /// What's on at the place reached, from its start.
    func startOver() {
        guard canStartOver, let programme else { return }
        goBack(to: programme.start, staysPaused: false, wasChosen: true)
    }

    /// Back or on by `seconds`. Presses add up, and go once they stop.
    func skip(by seconds: TimeInterval) {
        guard canMove, seconds.isFinite else { return }
        aimed(at: (pressed ?? moment ?? today) + seconds)
        pressing?.cancel()
        pressing = Task { [weak self, patience] in
            try? await Task.sleep(for: .seconds(patience.skips))
            guard let self, !Task.isCancelled else { return }
            self.goWhereItWasPressed()
        }
    }

    /// To a moment of the channel, as when a finger lifts from the timeline.
    func jump(to date: Date) {
        guard canMove, date.timeIntervalSince1970.isFinite else { return }
        aimed(at: date)
        goWhereItWasPressed()
    }

    /// The channel as it is now, playing.
    func backToLive() {
        guard channel != nil, !isClosed, isInPast || clock != nil || isParked || failure != nil else { return }
        let hadPicture = pictureCame != nil
        forgetThePast()
        isWantedAgain()
        startAfresh()
        spot = .live
        goElsewhere(hadPicture: hadPicture)
    }

    /// The same for one that's already there, unless it isn't playing. Always
    /// at live is what multiview is.
    func joinLive() {
        guard channel != nil, !isClosed else { return }
        // A skip that was still waiting for another press.
        pressing?.cancel()
        pressing = nil
        if pressed != nil {
            pressed = nil
            showWhereItIs()
        }
        if isInPast || clock != nil || isParked { return backToLive() }
        guard failure == nil, isStale || !controller.shouldPlayWhenReady else { return }
        play()
    }

    // MARK: Where it is

    /// The time by the clock, as `now` tells it.
    var today: Date { Date(timeIntervalSince1970: now()) }

    /// Where a viewer who isn't at live has got to, or is on the way to. Nil
    /// at live.
    var moment: Date? { aim ?? clock?.moment }

    /// Live where a service wouldn't have it yet, or has no past.
    func spot(at moment: Date?) -> Spot {
        guard let moment, reach != nil, today.timeIntervalSince(moment) >= LiveJump.joinsLive else { return .live }
        return .past(moment)
    }

    /// What to open when this stream can't go on.
    func whereToCarryOn() -> Spot { spot(at: moment) }

    /// Opens the channel again at the place reached, or at live.
    func carryOn(_ origin: PlaybackStartOrigin, isPress: Bool) {
        startAfresh()
        spot = whereToCarryOn()
        stage = .reconnecting
        listener.lostPicture()
        open(origin, isPress: isPress)
    }

    /// A stream is about to be opened for `spot`.
    func takeUp(_ spot: Spot) {
        switch spot {
        case .live:
            aim = nil
            clock = nil
            wentBack = false
        case .past(let moment):
            aim = moment
            listener.wentElsewhere()
        }
        keepTime()
    }

    func forgetThePast() {
        pressing?.cancel()
        pressing = nil
        pressed = nil
        aim = nil
        clock = nil
        wentBack = false
        timekeeper?.cancel()
        timekeeper = nil
        standing = nil
    }

    // MARK: Jumps

    private var canMove: Bool { channel != nil && !isClosed && failure == nil && (clock != nil || hasPast) }

    private func aimed(at date: Date) {
        let oldest = reach.map { today - $0 } ?? held()?.lowerBound ?? moment ?? today
        pressed = min(max(date, oldest), today)
        showWhereItIs()
    }

    private func goWhereItWasPressed() {
        pressing?.cancel()
        pressing = nil
        guard let target = pressed else { return }
        pressed = nil
        guard canMove else { return showWhereItIs() }
        switch LiveJump.way(to: target, from: moment ?? today, now: today, held: held(), reach: reach) {
        case .stay: showWhereItIs()
        case .live: clock == nil && !isInPast ? showWhereItIs() : backToLive()
        case .held(let date):
            pastTries.startAgain()
            if date < moment ?? today { wentBack = true }
            seekInWhatsHeld(to: date)
        case .past(let date): goBack(to: date, staysPaused: isToStayPaused)
        }
    }

    /// A jump shows its picture and no more. Between two of them there's no
    /// picture to go by.
    private var isToStayPaused: Bool { staysPaused || isPausedOnPurpose || (isPaused && !controller.shouldPlayWhenReady) }

    private func goBack(to date: Date, staysPaused: Bool, wasChosen: Bool = false) {
        let hadPicture = pictureCame != nil || isParked
        pressing?.cancel()
        pressing = nil
        pressed = nil
        if !staysPaused { isWantedAgain() }
        self.staysPaused = staysPaused
        self.wasChosen = wasChosen
        wentBack = true
        startAfresh()
        spot = .past(date)
        goElsewhere(hadPicture: hadPicture)
    }

    private func goElsewhere(hadPicture: Bool) {
        stage = hadPicture ? .reconnecting : .opening
        if hadPicture { listener.lostPicture() }
        open(.viewer(VividPlaybackHold.shared.viewerStamp()), isPress: true)
        listener.wentElsewhere()
    }

    /// The moments the engine can go to by itself. Nil while it opens.
    private func held() -> ClosedRange<Date>? {
        guard run == nil, hasPicture, !isParked, !isStale else { return nil }
        let clock = clock ?? LivePlaceClock(moment: today, stream: lastTime)
        let engine = controller.engine
        guard let time = clock.stream, let range = LiveHeld(engine.cacheSnapshot).reachable(around: time),
              let first = clock.date(at: range.lowerBound), let last = clock.date(at: range.upperBound) else { return nil }
        // The engine won't go past a length, and a stream's own can be wrong.
        guard engine.duration > 0, range.upperBound > engine.duration else { return first...last }
        guard let length = clock.date(at: engine.duration), length > first else { return nil }
        return first...length
    }

    /// A seek the engine turns out not to hold never finishes, and fails
    /// playback after fifteen seconds, so the moment is asked for long before.
    private func seekInWhatsHeld(to date: Date) {
        if clock == nil { clock = LivePlaceClock(moment: today, stream: lastTime) }
        guard let time = clock?.seek(to: date) else { return goBack(to: date, staysPaused: isToStayPaused) }
        aim = nil
        lastPicture = nil
        if !isInPast { makeRoom() }
        keepTime()
        listener.wentElsewhere()
        publishNowPlaying()
        seeking?.cancel()
        seeking = Task { [weak self, patience] in
            // Another channel may have been chosen before this began.
            guard !Task.isCancelled, let engine = self?.controller.engine else { return }
            let seek = Task { await engine.seek(to: time) }
            defer { seek.cancel() }
            let limit = ProcessInfo.processInfo.systemUptime + patience.seeking
            repeat {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
            } while engine.isSeeking && ProcessInfo.processInfo.systemUptime < limit
            guard let self, self.run == nil, !self.isClosed else { return }
            self.seeking = nil
            guard engine.isSeeking else {
                self.clock?.landed(at: engine.currentTime)
                self.showWhereItIs()
                return self.publishNowPlaying()
            }
            Self.logger.warning("A seek in what's held didn't finish")
            if self.spot(at: date) == .live { self.backToLive() } else { self.goBack(to: date, staysPaused: self.isToStayPaused) }
        }
    }

    // MARK: A picture

    func opened(isPaused: Bool) {
        // It may have been a small one when it was asked for.
        if role != .alone, !isSmall, !isInPast { set(LiveBroadcastEngine.usualRoom) }
        if isInPast {
            settleOnTheSecond()
        } else if isSmall {
            // It may have become one while it opened.
            set(LiveBroadcastEngine.smallRoom)
        } else if hasPast {
            set([("demuxer-max-back-bytes", String(LiveBroadcastEngine.roomBehind(LiveBroadcastEngine.film())))])
        }
        #if os(iOS)
        controller.engine.softwarePiPSource?.programmeRange = { [weak self] in self?.programmeInStream }
        #endif
        keepTime()
        if isPaused { wasPaused() }
    }

    /// The service was asked for a whole minute. What's before the second the
    /// viewer wanted is skipped if it arrives quickly, as it mostly does.
    private func settleOnTheSecond() {
        guard let wanted = aim, let askedFrom, wanted.timeIntervalSince(askedFrom) >= 3 else { return aim = nil }
        seeking?.cancel()
        seeking = Task { [weak self, patience] in
            let limit = ProcessInfo.processInfo.systemUptime + patience.arriving
            while ProcessInfo.processInfo.systemUptime < limit {
                try? await Task.sleep(for: .milliseconds(150))
                guard let self, !Task.isCancelled, self.run == nil else { return }
                // It has played as far by itself.
                guard let reached = self.clock?.moment, reached < wanted else { break }
                if self.held()?.contains(wanted) == true { return self.seekInWhatsHeld(to: wanted) }
            }
            guard let self, !Task.isCancelled else { return }
            self.aim = nil
            self.showWhereItIs()
            self.publishNowPlaying()
        }
    }

    // MARK: Paused

    /// The viewer's own pause holds the channel. Any other pause of a channel
    /// that's at live goes back to live, as there's nobody waiting for it.
    func wasPaused() {
        if hasRunOut { hasRunOut = false }
        lastPicture = nil
        guard clock != nil || (isPausedOnPurpose && !stoppedForSleep && !isPausedForACall) else { return }
        guard !isOutOfSight else {
            // Only its sound is there to hold. The place is enough.
            if clock == nil, hasPast { clock = LivePlaceClock(moment: today) }
            if clock != nil { isStale = true }
            return keepTime()
        }
        if clock == nil { clock = LivePlaceClock(moment: today, stream: lastTime) }
        if isInPast { room = LiveRoom(bytes: .max) } else { makeRoom() }
        keepTime()
    }

    /// As much as a film may have on this device now.
    private func makeRoom() {
        guard room == nil else {
            room?.pausedAgain()
            return
        }
        let film = LiveBroadcastEngine.film()
        let behind = hasPast ? LiveBroadcastEngine.roomBehind(film) : LiveBroadcastEngine.roomBehindAPause
        let ahead = patience.room ?? max(LiveBroadcastEngine.memory.forwardBytes, film.totalBytes - behind)
        set(LiveBroadcastEngine.room(ahead: ahead, behind: behind))
        room = LiveRoom(bytes: ahead, asks: LiveHeld(controller.engine.cacheSnapshot).asks)
    }

    /// Played again before it fell behind, so it's still at live.
    func endShortPause() {
        guard !isInPast, let clock, today.timeIntervalSince(clock.moment) < patience.stalePause else { return }
        self.clock = nil
        wentBack = false
        room = nil
        set(LiveBroadcastEngine.usualRoom)
        if hasPast { set([("demuxer-max-back-bytes", String(LiveBroadcastEngine.roomBehind(LiveBroadcastEngine.film())))]) }
        showWhereItIs()
    }

    /// There was no room for the channel after this, so it goes on from the
    /// service's own copy, or at live.
    func playedWhatWasHeld(at time: Double) {
        guard !isInPast, run == nil, controller.shouldPlayWhenReady, let room, room.hasRunOut, let end = room.end, time >= end - 0.5 else { return }
        carryOn(.automatic, isPress: false)
    }

    /// Lets go of a paused stream, with its last picture left up. Play asks for
    /// the place again, or joins the channel at live.
    func park() {
        guard !isParked, run == nil else { return }
        let picture = lastPicture ?? takePicture()
        if !hasPast {
            aim = nil
            clock = nil
        }
        cancelRun()
        letGoOfStream()
        isParked = true
        still = picture
        hasPicture = picture != nil
        hasRunOut = true
        isWaiting = false
        publishNowPlaying()
        showWhereItIs()
    }

    func takePicture() -> LiveBroadcastStill? {
        controller.engine.surface.core?.sampleBufferDisplayLayer?.sampleBufferRenderer.displayedPixelBuffer().map(LiveBroadcastStill.init)
    }

    /// Everything being held goes at once, before the system closes Vivid.
    func memoryIsShort() {
        // What multiview closes for it is its own to choose.
        if isSmall { return set(LiveBroadcastEngine.leastRoom) }
        guard !isClosed, run == nil, !isParked, hasPicture else { return }
        guard clock != nil else {
            if hasPast { set(LiveBroadcastEngine.usualRoom) }
            return
        }
        if isPaused { return park() }
        if isInPast { set(LiveBroadcastEngine.shortOfMemory) } else { carryOn(.automatic, isPress: false) }
    }

    /// Vivid left the screen, and not in a window. The engine has thrown away
    /// every picture it held, so what's paused is let go. What's playing plays
    /// on for its sound.
    func leftTheScreen() {
        isOutOfSight = true
        guard clock != nil, isPaused else { return }
        park()
    }

    /// Back, after `returned` where that's due.
    func cameBack() {
        if isOutOfSight, clock != nil, run == nil, !isParked, !controller.shouldPlayWhenReady { isStale = true }
        isOutOfSight = false
    }

    func set(_ options: [LiveBroadcastEngine.Option]) {
        guard let core = controller.engine.surface.core else { return }
        for option in options { core.setProperty(option.name, value: option.value) }
    }

    /// Beside others, once a second.
    func noteWhatArrived() {
        let end = LiveHeld(controller.engine.cacheSnapshot).end
        if arrival == nil || arrival?.end != end { arrival = (end, ProcessInfo.processInfo.systemUptime) }
    }

    // MARK: Keeping time

    private var keepsTime: Bool { !isClosed && channel != nil && failure == nil && !isSmall && (clock != nil || isInPast || hasPast) }

    /// Looks after a viewer who isn't at live, or could go back, about once a
    /// second.
    func keepTime() {
        showWhereItIs()
        guard timekeeper == nil, keepsTime else { return }
        timekeeper = Task { [weak self, patience] in
            while true {
                try? await Task.sleep(for: .seconds(patience.glance))
                guard let self, !Task.isCancelled else { return }
                guard self.keepsTime else {
                    self.timekeeper = nil
                    return self.showWhereItIs()
                }
                self.lookAfterWhatsHeld()
                self.showWhereItIs()
            }
        }
    }

    private func lookAfterWhatsHeld() {
        guard run == nil, !isParked, hasPicture, room != nil else { return }
        let held = LiveHeld(controller.engine.cacheSnapshot)
        if !isInPast, room?.wasLost(held) == true {
            if isPaused { isStale = true } else { return carryOn(.automatic, isPress: false) }
        }
        guard isPaused, let pausedAt else { return }
        if lastPicture == nil, !isOutOfSight { lastPicture = takePicture() }
        room?.take(held, at: now())
        guard room?.hasRunOut == true || isStale else { return }
        let hasWaited = now() - pausedAt >= patience.letsGo
        // All of a past programme can be there in a moment, and a short pause
        // of one is like a film's.
        if !hasRunOut, !isInPast || hasWaited { hasRunOut = true }
        // A window needs its stream to come back to.
        guard hasPast, hasWaited, !controller.engine.pictureInPictureActive else { return }
        park()
    }

    /// Writes only what changed.
    private func showWhereItIs() {
        func whole(_ date: Date) -> Date { Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)) }
        var new: LiveStanding?
        if keepsTime {
            // Once there was no more room, it joins live where that was,
            // however much has come in since.
            let end = !isInPast && room?.hasRunOut == true ? room?.end : LiveHeld(controller.engine.cacheSnapshot).end
            let held = hasPicture && !isParked ? end.map { max(0, $0 - lastTime) } : nil
            new = LiveStanding(moment: whole(pressed ?? moment ?? today), now: whole(today),
                               isLive: pressed == nil && clock == nil && !isInPast, held: (held ?? 0).rounded(.down), reach: reach)
        }
        if new != standing { standing = new }
    }

    /// What the Lock Screen and Control Centre say of a past programme.
    var pastShown: LiveBroadcastNowPlaying.Past? {
        guard isInPast, let programme, let moment, programme.seconds > 0 else { return nil }
        return .init(elapsed: min(programme.seconds, max(0, moment.timeIntervalSince(programme.start))), length: programme.seconds)
    }

    #if os(iOS)
    /// Where a past programme lies on the stream's own clock, for the window.
    private var programmeInStream: CMTimeRange? {
        guard isInPast, let programme, let start = clock?.time(at: programme.start) else { return nil }
        return CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), duration: CMTime(seconds: programme.seconds, preferredTimescale: 600))
    }
    #endif
}

/// The last picture of a channel whose stream was let go while it was paused.
final class LiveBroadcastStill {
    let picture: CVPixelBuffer
    init(_ picture: CVPixelBuffer) { self.picture = picture }
}
