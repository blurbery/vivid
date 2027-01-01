import AVFoundation
import Foundation
import Observation
import OSLog
import UIKit

/// Live TV's own player, on the engine every video uses.
///
/// It plays a playlist's channels and nothing else, and nothing else plays in
/// it. A broadcast has no server session, item, length, resume point or end,
/// so it shares the engine and the controller that drives it
/// (`VividPlaybackController`), and none of what's built on those for films
/// and episodes. Nothing here reports, saves or remembers anything.
///
/// Where an account allows one connection, the old stream has finished closing
/// before the next one opens. A stream that drops is opened again by itself.
///
/// The viewer is at live until they pause, or go back on a channel whose
/// service keeps its past (`LiveBroadcastPlayer+Past.swift`). Where they are is
/// then a time on the clock, whatever stream it comes from.
///
/// In multiview there's one of these for each picture, and `role` says which is
/// which (`LiveBroadcastPlayer+Role.swift`). A channel on its own never leaves
/// the first.
///
/// `LiveBroadcastPlayback` puts it on the page. The controls only read it and
/// call it.
@MainActor
@Observable
final class LiveBroadcastPlayer {
    enum Stage: Equatable {
        case opening
        case playing
        /// It had a picture, and is being opened again.
        case reconnecting
        /// Given up. `retry()` starts again.
        case failed(String)
    }

    /// What the stream that's open plays, or the one being opened.
    enum Spot: Equatable {
        case live
        /// Asked for from this moment of the channel's past. Where it has got
        /// to since is `moment`.
        case past(Date)
    }

    /// Whose picture it is.
    enum Role: Equatable {
        /// The only one.
        case alone
        /// The large one in multiview. `canPause` at full screen, which is the
        /// ordinary player. Over the small ones it's always at live.
        case large(canPause: Bool)
        /// A small one, or one that's out of sight behind the large one. It's
        /// at live, holds less, shows no subtitles and is in no one's Now
        /// Playing.
        case beside
    }

    // MARK: What the controls show

    var role = Role.alone
    var stage = Stage.opening
    private(set) var channel: LiveBroadcast?
    /// What the channel is showing. Set by whoever has the guide.
    var programme: LiveProgramme? {
        didSet { if programme != oldValue { publishNowPlaying() } }
    }
    var hasPicture = false
    /// The viewer wants it playing and it is, or is filling its buffer.
    private(set) var isPlaying = false
    /// Between streams, or short of data.
    var isWaiting = true
    private(set) var audioTracks: [PlayerTrack] = []
    private(set) var subtitleTracks: [PlayerTrack] = []
    private(set) var audioID: Int64?
    /// Nil is off.
    private(set) var subtitleID: Int64?
    /// How much later the subtitles come, for this channel only.
    private(set) var subtitleDelayMs = 0
    /// The picture and sound in a few words. Empty until there's a picture.
    private(set) var format = LiveBroadcastFormat()
    private(set) var stats = PlaybackStats.empty
    /// The controls are showing `stats`, which costs nothing otherwise.
    var showsStats = false {
        didSet { if showsStats { refreshStats(controller.engine.liveTelemetry) } }
    }
    /// There's one for the whole of multiview, which goes with the large one.
    var sleepTimer: SleepTimer
    /// Where the viewer is on the channel. Nil at live on a channel with no
    /// past, where there's nothing to say and nothing keeps time.
    var standing: LiveStanding?
    var spot = Spot.live
    /// How far back the channel's past can be played, nil when it has none.
    private(set) var reach: TimeInterval?
    /// The stream was let go while it was paused, and Play asks for it again.
    var isParked = false
    /// The last picture of a stream that was let go.
    var still: LiveBroadcastStill?
    /// It's paused, and no more of the channel is being kept for Play.
    var hasRunOut = false

    var isPaused: Bool { (hasPicture || isParked) && !isPlaying }
    var failure: String? { if case .failed(let message) = stage { message } else { nil } }
    /// The screen may go to sleep: it was stopped by the sleep timer, gave up,
    /// or has been paused for longer than there was room for.
    var allowsSleep: Bool { failure != nil || (stoppedForSleep && !isPlaying) || (isPaused && hasRunOut) }

    // MARK: How it's told

    struct Listener {
        var showedPicture: @MainActor () -> Void = {}
        var lostPicture: @MainActor () -> Void = {}
        var gaveUp: @MainActor (_ message: String) -> Void = { _ in }
        /// The viewer went to another moment, so something else may be on.
        var wentElsewhere: @MainActor () -> Void = {}
        /// About twice a second while there's a picture.
        var read: @MainActor (LiveBroadcastReading) -> Void = { _ in }
        /// Something other than the viewer took the stream away, and it had a
        /// picture. It's tried again after this. With when the last of it came,
        /// by the system's uptime: what was in hand plays on for seconds after
        /// that.
        var wasCutOff: @MainActor (_ lastArrived: TimeInterval) -> Void = { _ in }
        /// Play was asked for, whoever by.
        var wasPlayed: @MainActor () -> Void = {}
        /// The sleep timer ended, just before it pauses.
        var fellAsleep: @MainActor () -> Void = {}
    }

    /// How long to wait and how often to try. Tests shorten it.
    struct Patience {
        /// Before trying again while a channel opens, once each of its
        /// addresses has had a turn.
        var opening: [TimeInterval] = [1, 2, 4]
        var openingLimit: TimeInterval = 25
        /// Before asking again when the server is busy. It can go on counting
        /// the channel before for a moment, or ten seconds after HLS.
        var busy: [TimeInterval] = [0.4, 0.8, 1.5, 3, 4, 5, 6]
        /// Before each try after a picture was lost.
        var reconnecting: [TimeInterval] = [0.5, 1, 2, 4, 8, 15]
        var reconnectingLimit: TimeInterval = 90
        /// Playing this long earns every try back.
        var steadyPlay: TimeInterval = 20
        /// How much to gather before carrying on, each time it runs dry. One
        /// second gets it going only to stop again. The sound's own buffer
        /// fills first, with another second or two.
        var cushions: [TimeInterval] = [2, 4, 7]
        /// Running dry more often than this in `dryTogether` seconds is worse
        /// than a moment without a picture, so the channel's other address
        /// has a turn.
        var dryAllowed = 2
        var dryTogether: TimeInterval = 120
        /// The first moments of a picture can catch up with what has arrived.
        var gettingGoing: TimeInterval = 3
        /// The other address is the better one after this long without a stop.
        var provesItself: TimeInterval = 60
        /// A clock that stands still this long is a lost stream.
        var stall: TimeInterval = 15
        /// A pause shorter than this is no pause: it plays on, still at live.
        /// After a longer one the viewer's own Play carries on where it was,
        /// and any other joins the channel at live.
        var stalePause: TimeInterval = 2
        /// The most to hold for a paused channel. Nil is what a film may use.
        var room: Int?
        /// How often a viewer who isn't at live is looked after.
        var glance: TimeInterval = 1
        /// A channel with a past isn't kept open for longer than this once its
        /// room has run out. By then its service has what was missed.
        var letsGo: TimeInterval = LiveJump.joinsLive
        /// Skips pressed this close together are one.
        var skips: TimeInterval = 0.5
        /// A seek in what's held takes a moment. After this it isn't coming.
        var seeking: TimeInterval = 3
        /// A programme is asked for by the minute, and the seconds after it are
        /// skipped if they arrive this soon.
        var arriving: TimeInterval = 8
        /// Channels pressed this close together wait for the last one.
        var pressesClose: TimeInterval = 1
        var betweenPresses: TimeInterval = 0.35
        /// How often a small picture in multiview asks a busy server again. Its
        /// place says why it isn't there, and a press tries once more.
        var busyBeside = 2
        /// How often its picture and sound are read.
        var besideGlance: TimeInterval = 5
        /// One second of the sleep timer.
        var tick: Duration = .seconds(1)
        /// How long an old stream may take to close, and for its server to
        /// notice that it has.
        var closing: TimeInterval = 4
        var settling: TimeInterval = 0.25
    }

    /// Why there's no stream.
    enum Loss: Equatable {
        case dropped, stalled
        /// The server answered with this HTTP status.
        case refused(Int)
        /// No answer, or nothing the engine could play.
        case wontOpen
        case noAddress

        init(_ error: Error) {
            let failure = (error as? VividPlaybackController.LoadFailure)?.failure ?? error as? PlaybackErrorInfo
            if let failure, failure.kind == .sourceRefused, failure.underlyingDomain == nil, let status = failure.underlyingCode {
                self = .refused(status)
            } else {
                self = .wontOpen
            }
        }

        /// The same address may work in a moment: another stream is still
        /// counted, or the server is busy.
        var isBusy: Bool {
            guard case .refused(let status) = self else { return false }
            return [401, 403, 423, 429, 458].contains(status) || status >= 500
        }

        /// The address will never work.
        var isFinal: Bool {
            guard case .refused(let status) = self else { return self == .noAddress }
            return [404, 410].contains(status)
        }

        /// For the log. Never an address.
        var token: String {
            switch self {
            case .dropped: "dropped"
            case .stalled: "stalled"
            case .refused(let status): "http_\(status)"
            case .wontOpen: "wont_open"
            case .noAddress: "no_address"
            }
        }
    }

    static let logger = Logger(subsystem: "com.blurbery.vivid", category: "LiveBroadcast")
    /// Vivid by its own name first.
    private static let agent = "Vivid/\(AppleDeviceIdentity.bundleAppVersion)"

    @ObservationIgnored let controller: VividPlaybackController
    @ObservationIgnored let settings: PlayerSettings
    @ObservationIgnored var listener = Listener()
    @ObservationIgnored private let streams: @MainActor (LiveBroadcast) async -> [URL]
    @ObservationIgnored private let allowance: @MainActor (LiveBroadcast) -> Int?
    @ObservationIgnored private let archive: @MainActor (LiveBroadcast, LiveArchiveSpan) async -> [URL]
    @ObservationIgnored private let reaches: @MainActor (LiveBroadcast) -> TimeInterval?
    @ObservationIgnored let patience: Patience
    /// Seconds that pass whether or not Vivid runs.
    @ObservationIgnored let now: @MainActor () -> TimeInterval
    @ObservationIgnored let nowPlaying = LiveBroadcastNowPlaying()
    /// Waits until the channel's account has room for another stream, where
    /// several are open. False when they have taken it all, which counts as
    /// the service being busy. Nil waits for every stream that's closing.
    @ObservationIgnored var waitsForRoom: (@MainActor (LiveBroadcast) async -> Bool)?
    /// Why it gave up.
    private(set) var lastLoss: Loss?
    /// How many are open, which the health record counts as one.
    private static var openPlayers = 0
    /// In the order they were made.
    private static var made = 0
    @ObservationIgnored let number: Int
    @ObservationIgnored private(set) var isClosed = false

    /// Opening, reconnecting or waiting to: whatever fails meanwhile is the
    /// running task's.
    @ObservationIgnored private(set) var run: Task<Void, Never>?
    @ObservationIgnored private var runNumber: UInt64 = 0
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private(set) var reading = LiveBroadcastReading()
    @ObservationIgnored private var epoch: VividPlaybackController.LoadEpoch?
    /// The first picture of this load is up, and the load has settled. They
    /// come in either order.
    @ObservationIgnored private var showsFirstPicture = false
    @ObservationIgnored private var hasSettled = false

    /// Where a viewer who isn't at live has got to. Nil at live.
    @ObservationIgnored var clock: LivePlaceClock?
    /// The second they asked for, until the minute it's in has opened and the
    /// seconds before it are skipped.
    @ObservationIgnored var aim: Date?
    /// Where the presses of a skip have got to, until they stop.
    @ObservationIgnored var pressed: Date?
    /// The minute the open stream of the channel's past was asked from.
    @ObservationIgnored private(set) var askedFrom: Date?
    /// What's left of it while it's paused.
    @ObservationIgnored var room: LiveRoom?
    @ObservationIgnored var pastTries: LiveArchiveTries
    /// The viewer chose this programme, or its start, so they're told when it
    /// can't be had. A skip that can't be close to now goes back to live.
    @ObservationIgnored var wasChosen = false
    /// The viewer went back on the channel. False for one that's only behind
    /// because it was paused, wherever the rest of it comes from.
    @ObservationIgnored var wentBack = false
    /// A jump made while it's paused shows its picture and stays paused.
    @ObservationIgnored var staysPaused = false
    /// The picture was turned off as Vivid left the screen, along with all the
    /// engine held of it.
    @ObservationIgnored var isOutOfSight = false
    @ObservationIgnored var lastPicture: LiveBroadcastStill?
    @ObservationIgnored var timekeeper: Task<Void, Never>?
    @ObservationIgnored var pressing: Task<Void, Never>?
    @ObservationIgnored var seeking: Task<Void, Never>?
    @ObservationIgnored private var memoryWatch: NSObjectProtocol?

    /// How far the stream had come in, and when that last changed. Only beside
    /// others, where it tells a stream that was cut off for another.
    @ObservationIgnored var arrival: (end: Double?, at: TimeInterval)?
    /// The open stream's address is an HLS one, which a service goes on
    /// counting for a while.
    @ObservationIgnored private(set) var isHLS = false
    @ObservationIgnored private var addresses: [URL] = []
    @ObservationIgnored private var place = 0
    /// Which name Vivid gives itself. Some services refuse one of them.
    @ObservationIgnored private var usesEngineAgent = false
    /// The addresses that will never work, by their place. The same one asked
    /// twice is still one.
    @ObservationIgnored private var refusedForGood: Set<Int> = []
    @ObservationIgnored private var tries = 0
    @ObservationIgnored private var busyTries = 0
    @ObservationIgnored private var troubleBegan: TimeInterval?
    @ObservationIgnored private var hadPicture = false
    @ObservationIgnored private(set) var pictureCame: TimeInterval?
    /// What `played` was then.
    @ObservationIgnored private var playedBefore: TimeInterval = 0
    /// The viewer's own press counts through every try of an opening.
    @ObservationIgnored private var origin = PlaybackStartOrigin.automatic
    @ObservationIgnored private var isPress = false
    @ObservationIgnored private var openedAt: TimeInterval?
    /// When each step of this opening ended, for one line in the log.
    @ObservationIgnored private var steps: [(name: String, at: TimeInterval)] = []

    @ObservationIgnored private(set) var pausedAt: TimeInterval?
    /// What the engine holds is no use any more, so Play opens the stream
    /// again.
    @ObservationIgnored var isStale = false
    private(set) var stoppedForSleep = false
    /// The viewer, the sleep timer or a call while it opened paused it, and
    /// nobody has asked for it since. It counts while a channel opens as well,
    /// through every try. A pause Vivid makes by itself as it leaves the
    /// screen isn't one.
    @ObservationIgnored private(set) var isPausedOnPurpose = false
    /// It was a call that did, as it opened. Nobody is waiting for the channel
    /// from there, so Play joins it at live.
    @ObservationIgnored private(set) var isPausedForACall = false
    /// Vivid left the screen with Background Playback off, so nothing starts
    /// until it's back.
    @ObservationIgnored private var isPausedWhileAway = false
    /// It was playing when its stream was closed for leaving Vivid.
    @ObservationIgnored private var wasPlayingAsItLeft = false
    @ObservationIgnored private var lastTick: TimeInterval = 0
    @ObservationIgnored private(set) var lastTime = 0.0
    @ObservationIgnored private var statsShownAt: TimeInterval = 0
    /// Seconds of the channel that have played.
    @ObservationIgnored private(set) var played: TimeInterval = 0

    /// When it ran dry, or dropped, lately. How often it has on this channel.
    @ObservationIgnored private var dry: [TimeInterval] = []
    @ObservationIgnored private var dryCount = 0
    /// The kind of address it went to after running dry too often at the
    /// other. Once only: if that's no better, the line is the trouble.
    @ObservationIgnored private var movedTo: String?
    /// Which kind of address has proved better for a playlist, while Vivid is
    /// open.
    @ObservationIgnored private let better: LiveBroadcastBetter

    /// Picks made on this channel, kept through a reconnect.
    @ObservationIgnored private var pickedAudio: PlayerTrack?
    private enum SubtitlePick { case off, track(PlayerTrack) }
    @ObservationIgnored private var pickedSubtitle: SubtitlePick?

    init(streams: @escaping @MainActor (LiveBroadcast) async -> [URL],
         allowance: @escaping @MainActor (LiveBroadcast) -> Int? = { _ in nil },
         archive: @escaping @MainActor (LiveBroadcast, LiveArchiveSpan) async -> [URL] = { _, _ in [] },
         reach: @escaping @MainActor (LiveBroadcast) -> TimeInterval? = { _ in nil }, patience: Patience = Patience(),
         better: LiveBroadcastBetter, settings: PlayerSettings = .shared, now: @escaping @MainActor () -> TimeInterval = { Date.now.timeIntervalSince1970 }) {
        do {
            controller = try VividPlaybackController(settings: settings)
        } catch {
            fatalError("Lucid could not be set up: \(error)")
        }
        sleepTimer = SleepTimer(tick: patience.tick)
        Self.made += 1
        number = Self.made
        self.streams = streams
        self.allowance = allowance
        self.archive = archive
        reaches = reach
        self.patience = patience
        pastTries = LiveArchiveTries(busyWaits: patience.busy, waits: Array(patience.reconnecting.prefix(3)), steadyPlay: patience.steadyPlay)
        self.better = better
        self.settings = settings
        self.now = now
        controller.onEvent = { [weak self] in self?.handle($0) }
        controller.onControllerEvent = { [weak self] event in
            guard case .mediaServicesWereReset = event else { return }
            self?.engineDied()
        }
        controller.onPlayRequested = { [weak self] in self?.playWasRequested() }
        // Told just before the window's Play or Pause is done. A Play then
        // says so itself.
        controller.onPictureInPictureTransport = { [weak self] in self?.isPausedOnPurpose = true }
        #if os(iOS)
        controller.onPictureInPictureSkip = { [weak self] epoch, seconds in
            guard let self, epoch == self.epoch else { return }
            self.skip(by: seconds)
        }
        #endif
        memoryWatch = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.memoryIsShort() } }
        sleepTimer.configure { [weak self] in MainActor.assumeIsolated { self?.sleepTimerFired() } }
        Self.openPlayers += 1
        #if os(iOS) || os(tvOS)
        if Self.openPlayers == 1 { AppHealthMonitor.playerOpened() }
        #endif
    }

    // MARK: Tuning

    /// Plays `channel` in place of whatever is on, at live or from a moment of
    /// its past. Only the last of several quick calls opens anything.
    func tune(to channel: LiveBroadcast, startOrigin: PlaybackStartOrigin, from moment: Date? = nil, goesBack: Bool = true) {
        guard !isClosed else { return }
        VividPlaybackHold.shared.acceptViewerStart(startOrigin)
        if channel.id != self.channel?.id {
            pickedAudio = nil
            pickedSubtitle = nil
            subtitleDelayMs = 0
            usesEngineAgent = false
            dry = []
            dryCount = 0
            movedTo = nil
            // The same channel keeps its words while it's opened again.
            format = LiveBroadcastFormat()
            reading = LiveBroadcastReading()
            pastTries = LiveArchiveTries(busyWaits: patience.busy, waits: Array(patience.reconnecting.prefix(3)), steadyPlay: patience.steadyPlay)
        }
        self.channel = channel
        reach = reaches(channel)
        forgetThePast()
        startAfresh()
        isWantedAgain()
        spot = spot(at: moment)
        wasChosen = isInPast
        wentBack = isInPast && goesBack
        stage = .opening
        open(startOrigin, isPress: true)
    }

    /// The failure panel's Retry.
    func retry() {
        guard channel != nil, !isClosed else { return }
        startAfresh()
        isWantedAgain()
        spot = whereToCarryOn()
        stage = .opening
        open(.viewer(VividPlaybackHold.shared.viewerStamp()), isPress: true)
    }

    /// For good. The connection closes a moment later. `keepingDisplayMode`
    /// while others play on, as the TV's mode isn't this one's to take away.
    func close(keepingDisplayMode: Bool = false) {
        guard !isClosed else { return }
        isClosed = true
        cancelRun()
        VividPlaybackHold.shared.remove(controller)
        sleepTimer.cancel()
        nowPlaying.end()
        forgetThePast()
        if let memoryWatch { NotificationCenter.default.removeObserver(memoryWatch) }
        epoch = nil
        controller.dispose(keepingDisplayMode: keepingDisplayMode)
        isPlaying = false
        isWaiting = false
        hasPicture = false
        addresses = []
        Self.openPlayers -= 1
        #if os(iOS) || os(tvOS)
        if Self.openPlayers == 0 { AppHealthMonitor.playerClosed() }
        #endif
    }

    func startAfresh() {
        pastTries.startAgain()
        place = 0
        refusedForGood = []
        tries = 0
        busyTries = 0
        troubleBegan = nil
        hadPicture = false
        pictureCame = nil
        addresses = []
    }

    /// The channel that's on, as its playlist has it since a refresh: another
    /// name or logo for the same stream, so nothing is opened again.
    func isNow(_ channel: LiveBroadcast) {
        guard channel.id == self.channel?.id, channel != self.channel else { return }
        self.channel = channel
        reach = reaches(channel)
        keepTime()
        publishNowPlaying()
    }

    func isWantedAgain() {
        staysPaused = false
        isPausedOnPurpose = false
        isPausedForACall = false
        isPausedWhileAway = false
        stoppedForSleep = false
    }

    func cancelRun() {
        run?.cancel()
        run = nil
        runNumber &+= 1
        watch?.cancel()
        watch = nil
        reader?.cancel()
        reader = nil
    }

    /// Closes the stream that's on now and opens one after `wait`. Where the
    /// account allows only one, or doesn't say, the old one has really closed
    /// first.
    func open(_ startOrigin: PlaybackStartOrigin, isPress: Bool, after wait: TimeInterval = 0) {
        guard let channel else { return }
        cancelRun()
        reach = reaches(channel)
        let spot = spot
        takeUp(spot)
        let number = runNumber
        origin = startOrigin
        self.isPress = isPress
        let hadStream = openedAt != nil
        let pressedBefore = openedAt.map { now() - $0 < patience.pressesClose } ?? false
        steps = [("asked", now())]
        // Beside others its place keeps its last picture until it's back.
        let last = role != .alone && stage == .reconnecting ? still ?? takePicture() : nil
        letGoOfStream()
        still = last
        isWaiting = true
        publishNowPlaying()
        let isAlone = (allowance(channel) ?? 1) < 2
        run = Task { [weak self, patience, waitsForRoom] in
            if let waitsForRoom {
                guard await waitsForRoom(channel) else {
                    guard let self, self.isCurrent(number) else { return }
                    return self.lost(.refused(458))
                }
            } else if isAlone {
                await VividMPVPlayer.retiredStreamsClosed(within: patience.closing)
            }
            var pause = isPress && pressedBefore ? max(wait, patience.betweenPresses) : wait
            if hadStream, isAlone { pause = max(pause, patience.settling) }
            if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
            guard let self, self.isCurrent(number) else { return }
            // Asked for every time: the password can have been changed on
            // another device since the last.
            var addresses: [URL], askedFrom: Date?
            switch spot {
            case .live: addresses = await self.streams(channel)
            case .past(let moment):
                let show = self.programme.flatMap { $0.isOn(at: moment) ? $0.end : nil }
                let stretch = LiveArchiveSpan.stretch(from: moment, programmeEnds: show)
                addresses = await self.archive(channel, stretch)
                askedFrom = stretch.start
            }
            guard self.isCurrent(number) else { return }
            addresses = addresses.filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
            self.askedFrom = askedFrom
            if askedFrom == nil { self.take(addresses, for: channel) } else { self.addresses = addresses }
            await self.load(number)
        }
    }

    /// The channel's addresses as they are now. While it's being tried they
    /// keep their order, as `place` counts along it. None at all is a password
    /// that couldn't be read just now, and then the ones it had still do.
    private func take(_ new: [URL], for channel: LiveBroadcast) {
        func kind(_ address: URL) -> String { address.pathExtension.lowercased() }
        if !addresses.isEmpty, new.isEmpty || Set(new.map(kind)) == Set(addresses.map(kind)) {
            addresses = addresses.map { old in new.first { kind($0) == kind(old) } ?? old }
            return
        }
        place = 0
        refusedForGood = []
        let first = movedTo ?? better.kind(in: channel.playlistID)
        addresses = new.filter { kind($0) == first } + new.filter { kind($0) != first }
    }

    private func isCurrent(_ number: UInt64) -> Bool {
        !Task.isCancelled && number == runNumber && !isClosed
    }

    /// The engine lets go of the stream at once, keeping the audio session and
    /// the TV's mode for the next. Its connection closes a moment later
    /// (`retiredStreamsClosed`).
    func letGoOfStream() {
        seeking?.cancel()
        seeking = nil
        room = nil
        hasRunOut = false
        lastPicture = nil
        still = nil
        isParked = false
        arrival = nil
        epoch = nil
        showsFirstPicture = false
        hasSettled = false
        pausedAt = nil
        isStale = false
        controller.prepareForReplacement()
        controller.engine.stop(resetDisplayCriteria: false)
        // Its last events are ignored along with the rest.
        isPlaying = false
        hasPicture = false
        audioTracks = []
        subtitleTracks = []
        audioID = nil
        subtitleID = nil
        stats = .empty
        reader?.cancel()
        reader = nil
    }

    /// False when it was paused while it waited, and then nothing is opened
    /// until Play. A press plays whatever the controller was left at.
    private func isStillWanted() -> Bool {
        if staysPaused { return true }
        if isPress ? !isPausedOnPurpose && !isPausedWhileAway : controller.shouldPlayWhenReady { return true }
        run = nil
        isStale = true
        isWaiting = false
        return false
    }

    private func load(_ number: UInt64) async {
        guard !addresses.isEmpty else { return lost(.noAddress) }
        guard isStillWanted() else { return }
        openedAt = now()
        steps.append(("closing", now()))
        let agent = usesEngineAgent ? nil : Self.agent
        lastLoss = nil
        var address = addresses[(askedFrom == nil ? place : pastTries.form) % addresses.count]
        var playlist: LiveBroadcastPlaylist?
        isHLS = address.pathExtension.lowercased() == "m3u8"
        if address.pathExtension.lowercased() == "m3u8" {
            let settled = await LiveBroadcastAddress.settle(address, agent: agent)
            guard isCurrent(number) else { return }
            switch settled {
            case .success(let kept):
                address = kept.address
                playlist = kept.playlist
                steps.append(("address", now()))
            case .failure(let refusal): return lost(refusal.status.map(Loss.refused) ?? .wontOpen)
            }
            // A far server takes a second or more, which is long enough.
            guard isStillWanted() else { return }
        }
        // Lucid is told what it is before it opens.
        if askedFrom != nil { playlist = LiveBroadcastPlaylist(past: playlist == nil ? .stream : .pieces) }
        let languages = VividInitialAudioPreference.languages(selectedOrdinal: nil, tracks: [],
                                                              fallbackLanguage: pickedAudio?.lang ?? settings.audioLanguage)
        do {
            let spec = try VividLoadSpec(broadcast: address, agent: agent, playlist: playlist, isSmall: isSmall, preferredAudioLanguages: languages)
            controller.engine.videoGravity = settings.videoGravity.avGravity
            if let askedFrom { clock = LivePlaceClock(moment: askedFrom) }
            let epoch = controller.beginLoad(spec, shouldPlayWhenReady: !staysPaused, origin: origin)
            self.epoch = epoch
            watchTheClock(number)
            try await controller.finishLoad(epoch)
            guard isCurrent(number) else { return }
            steps.append(("loading", now()))
            hasSettled = true
            readTracks()
            controller.engine.applySubtitleSettings(appearance: settings.effectiveSubtitleAppearance, delayMilliseconds: subtitleDelayMs)
            // A call can begin while a channel opens, and be over again.
            if !VividPlaybackHold.shared.permitsPlay(controller.playOrigin ?? origin) {
                let isForACall = !isPausedOnPurpose
                pause()
                isPausedForACall = isForACall
            }
            controller.applyPlayIntentAfterLoad()
            run = nil
            notePicture()
        } catch {
            guard isCurrent(number) else { return }
            guard !(error is CancellationError) else {
                // Something else stopped the engine. Play opens it again.
                run = nil
                isStale = true
                isWaiting = false
                return
            }
            lost(Loss(error))
        }
    }

    // MARK: Losing the stream

    /// The stream ended, broke or never opened. Tries again, a little later
    /// each time, until it has gone on for too long.
    func lost(_ loss: Loss) {
        guard channel != nil, !isClosed else { return }
        if isInPast || whereToCarryOn() != .live { return lostThePast(loss) }
        let hadPicture = hadPicture
        // Counted by what has played: a stream that stands still isn't steady.
        if pictureCame != nil, played - playedBefore >= patience.steadyPlay {
            tries = 0
            busyTries = 0
            troubleBegan = nil
            refusedForGood = []
        }
        let wasPlaying = pictureCame != nil
        pictureCame = nil
        let began = troubleBegan ?? now()
        troubleBegan = began
        // Each address has its turn at once while a channel opens.
        let turns = hadPicture ? 0 : max(0, addresses.count - 1)
        let waits = Array(repeating: 0, count: turns) + (hadPicture ? patience.reconnecting : patience.opening)
        let limit = hadPicture ? patience.reconnectingLimit : patience.openingLimit
        if loss.isFinal, !hadPicture, !addresses.isEmpty { refusedForGood.insert(place % addresses.count) }
        Self.logger.warning("Live stream lost reason=\(loss.token, privacy: .public) try=\(self.tries, privacy: .public) reconnecting=\(hadPicture, privacy: .public)")
        let isHopeless = loss == .noAddress || (!hadPicture && refusedForGood.count >= max(1, addresses.count))
        if wasPlaying {
            listener.wasCutOff(arrival?.at ?? ProcessInfo.processInfo.systemUptime)
            // It can be the one that has to go.
            guard !isClosed else { return }
        }
        let mostBusy = isSmall && !hadPicture ? min(patience.busyBeside, patience.busy.count) : patience.busy.count
        let isSpent = loss.isBusy ? busyTries >= mostBusy : tries >= waits.count
        guard !isHopeless, !isSpent, now() - began < limit else { return giveUp(loss) }
        let wait = loss.isBusy ? patience.busy[busyTries] : waits[tries]
        if loss.isBusy { busyTries += 1 } else { tries += 1 }
        switch loss {
        case .refused(let status) where loss.isBusy:
            // A fault says nothing about who's watching.
            if status < 500 { noteTheWait() }
            if [401, 403].contains(status) { usesEngineAgent.toggle() }
            // A service may give only one of the two. Turning both of Vivid's
            // names away, or a fault, says nothing about the other.
            if !hadPicture, status >= 500 || ([401, 403].contains(status) && !usesEngineAgent) { place += 1 }
        // The one that was playing is still the best guess, until it has
        // stopped too often.
        case .dropped where hadPicture, .stalled where hadPicture:
            if hasRunDryTooOften() { moveOn() }
        default: place += 1
        }
        // While it opens, one that will never work isn't worth a try.
        while !hadPicture, !refusedForGood.isEmpty, refusedForGood.contains(place % addresses.count) { place += 1 }
        if hadPicture {
            stage = .reconnecting
            listener.lostPicture()
        }
        open(hadPicture ? .automatic : origin, isPress: isPress && !hadPicture, after: wait)
    }

    private func giveUp(_ loss: Loss) {
        lastLoss = loss
        giveUp(saying: Self.message(for: loss, hadPicture: hadPicture))
    }

    private func giveUp(saying message: String) {
        cancelRun()
        letGoOfStream()
        isWaiting = false
        stage = .failed(message)
        nowPlaying.end()
        listener.gaveUp(message)
    }

    /// The same for a stretch of its past, by rules of its own. It's asked for
    /// again from the place reached, which can be close enough to now by then
    /// to join the channel at live.
    private func lostThePast(_ loss: Loss) {
        let reached = moment ?? today
        let hadPicture = hadPicture, isReopening = stage == .reconnecting
        let trouble: LiveArchiveTries.Trouble
        if pictureCame != nil {
            trouble = .stopped(after: pastTries.isNew(played - playedBefore, upTo: reached))
        } else {
            switch loss {
            case .refused(let status): trouble = .refused(status)
            case .noAddress: trouble = .noAddress
            case .wontOpen, .dropped, .stalled: trouble = .wontOpen
            }
        }
        pictureCame = nil
        let isAtEdge = reach.map { today.timeIntervalSince(reached) > $0 - Self.edge } ?? false
        let step = pastTries.next(after: trouble, forms: addresses.count, isAtEdge: isAtEdge)
        Self.logger.warning("Past programme lost reason=\(loss.token, privacy: .public) form=\(self.pastTries.form, privacy: .public) reconnecting=\(hadPicture, privacy: .public)")
        let wait: TimeInterval
        switch step {
        case .ask(let after, let usesOtherName):
            if usesOtherName { usesEngineAgent.toggle() }
            wait = after
            spot = whereToCarryOn()
        // It ran on to where the service has got to, which is later for some
        // than for others. The channel itself is still there.
        case .stop(.gone) where !wasChosen && today.timeIntervalSince(reached) < Self.lateness:
            wait = 0
            spot = .live
        case .stop(let reason):
            spot = .past(reached)
            return giveUp(saying: Self.message(for: reason, isStillOn: programme.map { $0.isOn(at: reached) && $0.end > today } ?? false))
        }
        if spot == .live { startAfresh() }
        if hadPicture || isReopening {
            stage = .reconnecting
            listener.lostPicture()
            self.hadPicture = hadPicture
        }
        open(hadPicture ? .automatic : origin, isPress: isPress && !hadPicture, after: wait)
    }

    /// Older than this from the far end of what a service keeps, a refusal
    /// means it has gone.
    private static let edge: TimeInterval = 1_800
    /// The furthest behind a service is with what it has just broadcast.
    private static let lateness: TimeInterval = 600

    static func message(for reason: LiveArchiveTries.Reason, isStillOn: Bool) -> String {
        switch reason {
        case .gone where isStillOn:
            String(localized: "This programme can be watched from the start once it has finished.",
                   comment: "Live TV: Start Over was refused for what's on now, as some services only offer a programme once it has ended")
        case .gone:
            String(localized: "This programme isn’t available any more.",
                   comment: "Live TV: a programme from a channel's past that its service no longer has")
        case .busy: message(for: .refused(458), hadPicture: false)
        case .fault: message(for: .wontOpen, hadPicture: false)
        case .noAddress: message(for: .noAddress, hadPicture: false)
        }
    }

    static func message(for loss: Loss, hadPicture: Bool) -> String {
        if loss == .noAddress {
            return String(localized: "This channel can’t be played. Its playlist may need signing in to again.",
                          comment: "Live TV: a playlist's channel has no address, as when its password isn't on this device")
        }
        if loss.isBusy {
            return String(localized: "The playlist’s server refused this channel. It may already be playing on another device.",
                          comment: "Live TV: a playlist's channel won't play because the account is in use or the server is busy")
        }
        if hadPicture {
            return String(localized: "This channel stopped, and trying again hasn’t brought it back.",
                          comment: "Live TV: a playlist's channel dropped out for good")
        }
        return String(localized: "This channel isn’t available at the moment.",
                      comment: "Live TV: a playlist's channel won't play")
    }

    /// The picture stopped for want of data. It waits for a bigger cushion
    /// than the last time, unless it's time to try the other address.
    private func ranDry() {
        guard run == nil, !isInPast, hasPicture, controller.shouldPlayWhenReady, let pictureCame,
              now() - pictureCame >= patience.gettingGoing else { return }
        if hasRunDryTooOften() {
            Self.logger.warning("Live stream ran dry too often, trying the other address")
            moveOn()
            spot = whereToCarryOn()
            stage = .reconnecting
            listener.lostPicture()
            return open(.automatic, isPress: false)
        }
        guard !patience.cushions.isEmpty else { return }
        let cushion = patience.cushions[min(dryCount, patience.cushions.count) - 1]
        Self.logger.info("Live stream ran dry count=\(self.dryCount, privacy: .public)")
        controller.engine.surface.core?.setProperty("cache-pause-wait", value: String(cushion))
    }

    /// Counts one more, and says whether to move to the other address.
    private func hasRunDryTooOften() -> Bool {
        let moment = now()
        dryCount += 1
        dry = dry.filter { moment - $0 < patience.dryTogether } + [moment]
        guard dry.count > patience.dryAllowed, addresses.count > 1, movedTo == nil else { return false }
        dry = []
        return true
    }

    /// Kept through a pause and Retry, unlike `place`.
    private func moveOn() {
        place += 1
        movedTo = addresses[place % addresses.count].pathExtension.lowercased()
    }

    /// A service can go on counting an HLS viewer who has left, and turn the
    /// next channel away for ten seconds. Once is enough: from then on the
    /// playlist's channels start as one stream, which closes when it closes.
    private func noteTheWait() {
        // None yet when its account was full before they were asked for.
        guard !hadPicture, busyTries == 1, let channel, !addresses.isEmpty, addresses[place % addresses.count].pathExtension.lowercased() == "m3u8",
              let endless = addresses.first(where: { $0.pathExtension.lowercased() != "m3u8" }) else { return }
        better.remember(endless, in: channel.playlistID)
    }

    /// The other address has played without a stop for long enough to go
    /// first on the playlist's other channels.
    private func noteWhatWorks() {
        guard movedTo != nil, !isInPast, dry.isEmpty, let channel, let pictureCame, now() - pictureCame >= patience.provesItself else { return }
        better.remember(addresses[place % addresses.count], in: channel.playlistID)
    }

    /// A stream can stay open and send nothing, or send a clock that never
    /// moves.
    private func watchTheClock(_ number: UInt64) {
        lastTick = now()
        watch?.cancel()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.isCurrent(number) else { return }
                if self.role != .alone { self.noteWhatArrived() }
                guard self.controller.shouldPlayWhenReady else {
                    self.lastTick = self.now()
                    continue
                }
                if self.now() - self.lastTick > self.patience.stall { return self.lost(.stalled) }
                self.noteWhatWorks()
            }
        }
    }

    // MARK: Play and pause

    /// Pauses what's wanted, whether or not it has a picture yet, and plays
    /// anything that's paused, whoever by.
    func togglePause() {
        let isWanted = failure == nil && !isStale && !isPausedOnPurpose && !isPausedWhileAway && !isHeldForACall
            && (run != nil && isPress || controller.shouldPlayWhenReady)
        if isWanted { pause() } else { play() }
    }

    func pause() {
        isPausedOnPurpose = true
        isPausedForACall = false
        controller.pause()
    }

    /// The viewer's own Play, which ends a hold after a call.
    func play() {
        if failure != nil { return retry() }
        controller.play()
    }

    /// Play after the viewer's own pause carries on from what's held. After any
    /// other it wants the channel as it is now, not the old pictures the engine
    /// still has. The controller finds no load then, so it starts nothing
    /// itself.
    private func playWasRequested() {
        isWantedAgain()
        listener.wasPlayed()
        // Asked again while it opens, which may be after a call.
        if run != nil, let asked = controller.playOrigin { origin = asked }
        guard run == nil, channel != nil, !isClosed, failure == nil else { return }
        let hasWaited = pausedAt.map { now() - $0 >= patience.stalePause } ?? false
        guard isStale || isParked || (hasWaited && clock == nil) else { return endShortPause() }
        carryOn(controller.playOrigin ?? .automatic, isPress: false)
    }

    func sleepTimerFired() {
        guard !isClosed else { return }
        listener.fellAsleep()
        // First, as nothing is held for someone who has gone to sleep.
        stoppedForSleep = true
        pause()
    }

    /// Vivid is off the screen and the channel isn't in a window. With
    /// Background Playback off nothing plays there, whether it's playing now
    /// or still opening. `returned` ends it.
    func pauseWhileAway() {
        guard !isClosed, failure == nil, !settings.backgroundPlaybackEnabled, !isPausedOnPurpose else { return }
        isPausedWhileAway = true
        controller.pause()
    }

    /// Whether its sound goes on with Vivid off the screen and no window.
    var playsWhileAway: Bool {
        #if os(iOS)
        settings.backgroundPlaybackEnabled
        #else
        false
        #endif
    }

    /// Nothing plays while Vivid is away, so its stream closes: the service
    /// would go on counting it. `returned` opens it again, and Play does for
    /// one that was paused.
    func letGoWhileAway() {
        guard !isClosed, failure == nil, !isParked else { return }
        wasPlayingAsItLeft = (controller.shouldPlayWhenReady || isPausedWhileAway) && !isPausedOnPurpose && !isHeldForACall
        guard run != nil || !hasPicture else { return park() }
        cancelRun()
        letGoOfStream()
        isWaiting = false
        isStale = true
    }

    /// A call has it paused, or did while it opened. Only Play ends that.
    private var isHeldForACall: Bool {
        VividPlaybackHold.shared.isHeld || (!hadPicture && !VividPlaybackHold.shared.permitsPlay(origin))
    }

    /// Back in Vivid after `away` seconds, in which `played` moved on by
    /// `listened`. A stream that fell behind, or was paused only because
    /// Vivid left the screen, joins the channel again at live, and one that
    /// wasn't at live is opened again where it has got to. One the viewer
    /// paused, in the window as well, stays paused, and so does one the sleep
    /// timer or a call did.
    func returned(after away: TimeInterval, listened: TimeInterval) {
        guard !isClosed, failure == nil else { return }
        if wasPlayingAsItLeft {
            wasPlayingAsItLeft = false
            // Paused since, from the Lock Screen or by the sleep timer.
            guard !isPausedOnPurpose, !stoppedForSleep, !isHeldForACall else { return }
            isWantedAgain()
            return carryOn(.automatic, isPress: true)
        }
        guard run == nil else {
            // Still opening, so it has only to be wanted again.
            if isPausedWhileAway, !isPausedOnPurpose, !isHeldForACall { controller.play(origin: .automatic) }
            return
        }
        let vividPausedIt = !settings.backgroundPlaybackEnabled && !isPausedOnPurpose && !isHeldForACall
        let isWanted = controller.shouldPlayWhenReady || vividPausedIt
        let fellBehind = clock == nil ? away - listened > 5 : isOutOfSight
        guard isWanted, isStale || !controller.shouldPlayWhenReady || fellBehind else { return }
        isWantedAgain()
        carryOn(.automatic, isPress: true)
    }

    /// The system's media services restarted, so the engine is dead and
    /// playback is held until the viewer's own Play.
    private func engineDied() {
        guard !isClosed, failure == nil else { return }
        cancelRun()
        letGoOfStream()
        isWaiting = false
        isStale = true
    }

    // MARK: The engine

    private func handle(_ scoped: VividPlaybackController.ScopedEvent) {
        guard !isClosed, let epoch, scoped.epoch == epoch else { return }
        switch scoped.event {
        case .playerTime(let time): moved(to: time)
        case .firstFrame:
            showsFirstPicture = true
            notePicture()
        case .state(let state): stateChanged(state)
        case .phase(let phase): phaseChanged(phase)
        case .buffering(let isBuffering):
            if hasPicture { isWaiting = isBuffering }
            if isBuffering { ranDry() }
        case .ended:
            // It ran out while nobody was watching. Play opens it again.
            guard controller.shouldPlayWhenReady else { return isStale = true }
            if room?.hasRunOut == true, !isInPast { return carryOn(.automatic, isPress: false) }
            lost(.dropped)
        case .failure(let failure):
            // While one opens, the task that opens it hears of it too.
            guard run == nil else { return }
            lost(Loss(failure) == .wontOpen ? .dropped : Loss(failure))
        case .transportRestoreFailed:
            guard run == nil else { return }
            lost(.dropped)
        case .inventoryChanged: readTracks()
        case .telemetryChanged(let telemetry): refreshStats(telemetry)
        // An endless stream has no length, whatever its container says.
        case .duration, .subtitleLoading, .subtitleFileFailed: break
        }
    }

    private func stateChanged(_ state: PlaybackState) {
        switch state {
        case .playing:
            pausedAt = nil
            if hasRunOut { hasRunOut = false }
            if hasPicture { isPlaying = true }
            publishNowPlaying()
        case .paused:
            guard hasPicture, !controller.shouldPlayWhenReady else { return }
            if pausedAt == nil {
                pausedAt = now()
                wasPaused()
            }
            isPlaying = false
            publishNowPlaying()
        case .idle, .ended, .error, .loading, .seeking: break
        }
    }

    private func phaseChanged(_ phase: PlaybackPhase) {
        guard hasPicture else { return }
        switch phase {
        case .rebuffering, .stalled, .loading: isWaiting = true
        case .playing, .paused: isWaiting = false
        default: break
        }
    }

    private func moved(to time: Double) {
        guard time.isFinite, time != lastTime else { return }
        // A stream's own clock starts anywhere and can jump either way.
        let step = time - lastTime
        if step > 0, step < 5 { played += step }
        if hasPicture, !steps.isEmpty { noteTheOpening() }
        lastTime = time
        lastTick = now()
        guard clock != nil else { return }
        clock?.moved(to: time)
        playedWhatWasHeld(at: time)
    }

    private func notePicture() {
        guard showsFirstPicture, hasSettled, !hasPicture else { return }
        let isWanted = controller.shouldPlayWhenReady
        still = nil
        hasPicture = true
        hadPicture = true
        steps.append(("picture", now()))
        pictureCame = now()
        playedBefore = played
        lastTick = now()
        // The first picture comes a moment before the rest, while the engine
        // still calls itself paused. The viewer hasn't paused anything.
        isPlaying = isWanted
        if !isWanted { pausedAt = now() }
        isWaiting = false
        stage = .playing
        // From here on it's only carrying on.
        wasChosen = false
        opened(isPaused: !isWanted)
        publishNowPlaying()
        readTheFormat()
        listener.showedPicture()
    }

    /// How long each step took, now that it's moving. Times only.
    private func noteTheOpening() {
        steps.append(("moving", now()))
        let each = zip(steps.dropFirst(), steps).map { "\($0.name)=\(Int(($0.at - $1.at) * 1_000))" }.joined(separator: " ")
        Self.logger.info("Live stream opened \(each, privacy: .public) total=\(Int((self.now() - self.steps[0].at) * 1_000), privacy: .public)")
        steps = []
    }

    func publishNowPlaying() {
        guard let channel, !isClosed, failure == nil, !isSmall else { return }
        let show = programme.flatMap { $0.isFiller ? nil : $0 }
        nowPlaying.show(show?.title.title ?? channel.shownName(), on: show.map { channel.shownName($0.eventChannel) }, isPlaying: isPlaying, past: pastShown,
                        offers: nowPlayingOffers) { [weak self] command in
            switch command {
            case .play: self?.play()
            case .pause: self?.pause()
            // With no pausing, it's only there to play.
            case .toggle: self?.role == .large(canPause: false) ? self?.play() : self?.togglePause()
            case .skip(let seconds): self?.skip(by: seconds)
            case .seek(let seconds): if let start = self?.programme?.start { self?.jump(to: start + seconds) }
            }
        }
    }

    // MARK: Picture, sound and subtitles

    func setGravity(_ gravity: VideoGravity) {
        settings.setVideoGravity(gravity)
        controller.engine.videoGravity = gravity.avGravity
    }

    func selectAudio(_ track: PlayerTrack) {
        pickedAudio = track
        audioID = track.trackId
        controller.selectAudioTrack(id: Int(track.trackId))
        // Automatic subtitles go by the sound's language.
        if pickedSubtitle == nil { chooseSubtitle() }
    }

    /// Nil turns them off.
    func selectSubtitle(_ track: PlayerTrack?) {
        pickedSubtitle = track.map { .track($0) } ?? .off
        chooseSubtitle()
    }

    func setSubtitleDelay(_ milliseconds: Int) {
        subtitleDelayMs = milliseconds
        controller.engine.applySubtitleSettings(appearance: settings.effectiveSubtitleAppearance, delayMilliseconds: milliseconds)
    }

    private func readTracks() {
        let engine = controller.engine
        let audio = engine.audioTracks.enumerated().map { place, track in
            PlayerTrack(trackId: Int64(track.id), kind: .audio, title: track.name, lang: track.language, codec: track.codec,
                        audioChannelCount: track.channels > 0 ? track.channels : nil, bitrate: nil, isDefault: track.isDefault,
                        isForced: track.isForced, isHearingImpaired: track.isHearingImpaired, isExternal: false,
                        isSelected: false, ffIndex: track.sourceStreamIndex ?? track.id, srcId: place)
        }
        let subtitles = LucidSubtitleInventory.ordered(engine.subtitleTracks.map { LucidSubtitleInventory.playerTrack($0) })
        if audio != audioTracks { audioTracks = audio }
        guard hasSettled else { return }
        if audioID == nil {
            if let pickedAudio, let same = Self.same(pickedAudio, in: audio) {
                audioID = same.trackId
                if engine.activeAudioTrackIndex != Int(same.trackId) { controller.selectAudioTrack(id: Int(same.trackId)) }
            } else {
                audioID = engine.activeAudioTrackIndex.map(Int64.init)
            }
        }
        guard subtitles != subtitleTracks else { return }
        subtitleTracks = subtitles
        chooseSubtitle()
    }

    /// The same track on the same channel's next stream: its place in the
    /// file if it still says the same, or its language.
    private static func same(_ track: PlayerTrack, in tracks: [PlayerTrack]) -> PlayerTrack? {
        tracks.first { $0.trackId == track.trackId && $0.lang == track.lang && $0.codec == track.codec }
            ?? tracks.first { $0.normalizedLanguageCode != nil && $0.normalizedLanguageCode == track.normalizedLanguageCode }
    }

    /// The viewer's pick on this channel, or what Settings > Subtitles asks for.
    /// A small picture has none, and its own again once it's large.
    func chooseSubtitle() {
        let chosen: PlayerTrack? = switch pickedSubtitle {
        case _ where isSmall: nil
        case .off: nil
        case .track(let track): Self.same(track, in: subtitleTracks)
        case nil: automaticSubtitle()
        }
        guard chosen?.trackId != subtitleID else { return }
        subtitleID = chosen?.trackId
        controller.selectSubtitleTrack(id: chosen?.trackId)
    }

    private func automaticSubtitle() -> PlayerTrack? {
        let sound = audioTracks.first { $0.trackId == audioID }?.lang
        let choice = SubtitleAutoResolver.resolve(LiveBroadcastSubtitles.wishes(settings, tracks: subtitleTracks, sound: sound))
        guard case .select(let track) = choice else { return nil }
        return track
    }

    // MARK: Picture and sound format

    /// Follows what's being decoded for as long as there's a picture. Adverts
    /// and sport can come in another format from the programme round them.
    func readTheFormat() {
        reader?.cancel()
        reader = Task { [weak self] in
            let began = ProcessInfo.processInfo.systemUptime
            var picture = LiveBroadcastSteady<String>(), rate = LiveBroadcastSteady<String>()
            var sound = LiveBroadcastSteady<String>(), range = LiveBroadcastSteady<String>()
            while !Task.isCancelled {
                guard let self, let core = self.controller.engine.surface.core else { return }
                let (new, heard) = await Self.read(core)
                guard !Task.isCancelled, self.reader != nil else { return }
                self.reading = new
                self.listener.read(new)
                let time = ProcessInfo.processInfo.systemUptime
                // At once the first time, and after a moment when it changes.
                func wait(_ steady: LiveBroadcastSteady<String>, _ first: TimeInterval = 0) -> TimeInterval { steady.value == nil ? first : 2 }
                picture.take(LiveBroadcastFormat.picture(width: new.width, height: new.height, isInterlaced: new.isInterlaced),
                             at: time, for: wait(picture))
                rate.take(LiveBroadcastFormat.rate(new), at: time, for: wait(rate, 0.4))
                sound.take(self.soundWords(heard), at: time, for: wait(sound))
                range.take(new.width > 0 ? (new.range == .sdr ? "" : new.range.rawValue) : nil, at: time, for: wait(range))
                let words = LiveBroadcastFormat(picture: picture.value, rate: rate.value, sound: sound.value,
                                                range: range.value.flatMap { $0.isEmpty ? nil : $0 }, isSettled: time - began > 4)
                if words != self.format { self.format = words }
                try? await Task.sleep(for: self.isSmall ? .seconds(self.patience.besideGlance) : .milliseconds(500))
            }
        }
    }

    /// The speakers a sound is for, as the engine names them.
    private struct Sound {
        /// What's being decoded, and how many channels it has.
        var decoded: String?
        var channels: Int?
        /// What the stream says of the track.
        var track: String?
    }

    /// What's being decoded. A track sent to the receiver as it is goes in a
    /// carrier with channels of its own, so the stream's word is taken then.
    private func soundWords(_ heard: Sound) -> String? {
        let engine = controller.engine
        let track = engine.audioTracks.first { $0.id == engine.activeAudioTrackIndex }
        let output = engine.activeAudioOutputFormat ?? ""
        let isPassedOn = output.contains("AC-3") || output.hasPrefix("Compressed")
        let known = !isPassedOn && heard.channels != nil
        return LiveBroadcastFormat.sound(layout: known ? heard.decoded : heard.track,
                                         channels: (known ? heard.channels : track?.channels) ?? 0,
                                         isAtmos: track?.isAtmos == true || output.contains("Atmos"))
    }

    private static func read(_ core: VividPlayerCore) async -> (LiveBroadcastReading, Sound) {
        func text(_ name: String) async -> String? {
            let value = try? await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String?, Error>) in
                core.getPropertyAsync(name) { continuation.resume(with: $0) }
            }
            return value ?? nil
        }
        var new = LiveBroadcastReading()
        new.width = await text("video-params/w").flatMap(Int.init) ?? 0
        new.height = await text("video-params/h").flatMap(Int.init) ?? 0
        new.claimedRate = await text("container-fps").flatMap(Double.init)
        new.measuredRate = await text("estimated-vf-fps").flatMap(Double.init)
        new.isDoubled = await text("deinterlace-active") == "yes"
        let isFields = await text("video-frame-info/interlaced") == "yes"
        new.isInterlaced = new.isDoubled || isFields
        new.transfer = await text("video-params/gamma")
        new.primaries = await text("video-params/primaries")
        new.matrix = await text("video-params/colormatrix")
        new.peak = await text("video-params/sig-peak").flatMap(Double.init)
        new.dolbyVisionProfile = await text("current-tracks/video/dolby-vision-profile").flatMap(Int64.init) ?? 0
        new.dolbyVisionLevel = await text("current-tracks/video/dolby-vision-level").flatMap(Int64.init) ?? 0
        var heard = Sound()
        heard.decoded = await text("audio-params/hr-channels")
        heard.channels = await text("audio-params/channel-count").flatMap(Int.init)
        heard.track = await text("current-tracks/audio/demux-channels")
        return (new, heard)
    }

    // MARK: Stats

    private func refreshStats(_ telemetry: LiveTelemetry?) {
        guard showsStats, hasPicture, now() - statsShownAt >= 1 || stats == .empty else { return }
        statsShownAt = now()
        // No source line: a playlist's address is part of its login.
        let source = VividPlaybackStatsSourceMetadata(sourceURL: nil, delivery: nil, container: nil, playbackRate: 1)
        stats = VividPlaybackStatsProjection.make(
            snapshot: VividPlaybackStatsSnapshot(engine: controller.engine, telemetry: telemetry), source: source, sampledAt: .now)
    }
}

/// Which of a playlist's two kinds of address its channels start with, `.ts`
/// or `.m3u8`.
///
/// The endless stream goes first, as the playlist's own order has it. It opens
/// in less than half the time HLS takes, which has a playlist and whole pieces
/// to fetch first, and the service stops counting it as it closes, where an HLS
/// viewer is counted for ten seconds more. HLS holds more in hand, so it's
/// where a channel goes that keeps running dry.
///
/// What has played better, or been turned away, is remembered until Vivid
/// closes. It was the line's trouble, and tomorrow's is another.
@MainActor
final class LiveBroadcastBetter {
    private var kinds: [String: String] = [:]

    func remember(_ address: URL, in playlistID: String) { kinds[playlistID] = address.pathExtension.lowercased() }

    /// Nil leaves the playlist's own order.
    func kind(in playlistID: String) -> String? { kinds[playlistID] }
}

/// Settings > Subtitles, or the device's caption settings when Vivid follows
/// them, as the resolver takes them.
enum LiveBroadcastSubtitles {
    @MainActor
    static func wishes(_ settings: PlayerSettings, tracks: [PlayerTrack], sound: String?) -> SubtitleAutoResolver.Inputs {
        if settings.subtitleMatchesSystemAppearance {
            let device = settings.subtitleSystemSelectionPreferences
            let onlyForced = device.displayMode == .forcedOnly
            let languages = device.displayMode == .automatic && !device.deviceLanguages.isEmpty
                ? Array(device.deviceLanguages.prefix(1)) : device.preferredLanguages
            return .init(
                preferredLanguage: languages.first, additionalPreferredLanguages: Array(languages.dropFirst()),
                mode: device.displayMode == .alwaysOn ? .always : .auto, showForced: true, forcedOnly: onlyForced,
                forcedFollowsAudio: onlyForced, preferAccessibilityTracks: device.prefersAccessibilityTracks,
                disableWhenNoLanguageMatch: true, trackSignature: nil, availableSubtitles: tracks, currentAudioLanguage: sound
            )
        }
        let language = settings.preferredSubtitleLanguage == PlaybackPrefSentinel.none ? nil : settings.preferredSubtitleLanguage
        let backup = settings.preferredSubtitleBackupLanguage
        let mode = SubtitleMode(rawValue: settings.preferredSubtitleMode) ?? .auto
        // Always with no language still shows some: the device's, or the
        // channel's own. Auto with none shows only a forced track.
        let always = language == nil && mode == .always
        let onlyForced = language == nil && mode == .auto && settings.showForcedSubtitles
        let hasBackup = language != nil && !backup.isEmpty && backup != PlaybackPrefSentinel.none
        return .init(
            preferredLanguage: language, mode: mode, showForced: settings.showForcedSubtitles, forcedOnly: onlyForced,
            forcedFollowsAudio: onlyForced, preferAccessibilityTracks: settings.preferSDHSubtitles,
            disableWhenNoLanguageMatch: !always, trackSignature: nil,
            fallbackLanguages: always ? Locale.preferredLanguages : hasBackup ? [backup] : [],
            availableSubtitles: tracks, currentAudioLanguage: sound
        )
    }
}
