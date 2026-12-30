import AVFoundation
import Combine
import Foundation
#if os(iOS) || os(tvOS)
import MediaPlayer
#endif

/// The single owner of Vivid's video engine.
///
/// Sessions, queues and screen state belong to the player view model. This
/// type owns loading, transport and watching the engine, and stamps every
/// engine event with the load that produced it, so whatever a replaced load
/// reports late is thrown away.
@MainActor
final class VividPlaybackController {
    // MARK: - Types

    struct EmbeddedSubtitleSelectionError: LocalizedError {
        let streamIndex: Int
        var errorDescription: String? { "The selected embedded subtitle is unavailable in the opened media." }
    }

    /// A typed engine failure that ended a load, with the error that
    /// carried it.
    struct LoadFailure: LocalizedError {
        let failure: PlaybackErrorInfo
        let underlying: Error

        var errorDescription: String? { failure.message }
    }

    struct LoadEpoch: RawRepresentable, Equatable, Hashable, Sendable {
        let rawValue: UInt64
    }

    enum Event {
        case state(PlaybackState)
        case phase(PlaybackPhase)
        case playerTime(Double)
        case duration(Double)
        case buffering(Bool)
        case subtitleLoading(Bool)
        /// A subtitle file added under this app track ID couldn't be fetched
        /// or read. It stays registered until the player removes it.
        case subtitleFileFailed(Int64)
        case firstFrame
        case inventoryChanged
        case telemetryChanged(LiveTelemetry?)
        case ended
        case failure(PlaybackErrorInfo)
        case transportRestoreFailed(String)
    }

    struct ScopedEvent {
        let epoch: LoadEpoch
        let event: Event
    }

    /// News that isn't tied to one load, so it still arrives after a load
    /// has gone and Now Playing or the route controls can let go.
    enum ControllerEvent {
        /// Whatever owns system media (the player, its session or the
        /// route) changed.
        case systemMediaChanged
        /// Whether video can go to an external screen, and whether it is.
        case externalPlaybackChanged(supported: Bool, active: Bool)
        /// Work the AirPlay video hand-off needs from the player (iPhone and
        /// iPad only).
        case airPlayHandOff(AirPlayHandOffRequest)
        /// The system's media services restarted. The app's hold is already
        /// in place and this controller paused; the player decides whether
        /// its load needs a new engine (`activeLoadPredatesMediaServicesReset`).
        case mediaServicesWereReset
    }

    /// What the AirPlay hand-off asks of the player, which owns the server
    /// session and the load requests.
    enum AirPlayHandOffRequest {
        /// Prepare a receiver session; answer with `airPlayStreamArrived` or
        /// `airPlayStreamFailed` for the same request.
        case requestStream(request: Int)
        /// Commit a prepared receiver session, retiring the live session at
        /// `position`; answer with `airPlayCommitFinished`.
        case commitStream(request: Int, stream: AirPlayReceiverStream, position: Double)
        /// Bring Lucid back at this source position with a fresh load.
        case resumeLucid(at: Double)
        /// End a prepared receiver session nothing will commit.
        case releaseStream(AirPlayReceiverStream)
        /// Run the output-route check the probe held back.
        case recheckOutputRoute
        /// The receiver's clock is moving.
        case receiverStarted
        /// Check the output route again, retrying a receiver session that
        /// couldn't be had last time.
        case retryRouteCheck
        /// A restart's stream couldn't be had; the receiver plays on with the
        /// stream it has, so the choice behind the restart is undone.
        case restartFailed(request: Int)
    }

    enum SeekResult: Equatable {
        case completed(sourceSeconds: Double)
        case requiresReplan(sourceSeconds: Double)
    }

    // MARK: - Public state

    let engine: VividEngine
    var onEvent: ((ScopedEvent) -> Void)?
    var onControllerEvent: ((ControllerEvent) -> Void)?
    /// A Play was accepted, before any restore or reload it has to wait for.
    var onPlayRequested: (() -> Void)?
    /// Play or Pause in the Picture in Picture window.
    var onPictureInPictureTransport: (() -> Void)?
    /// Automatic Subtitles on iOS 26 switches captions on without any API
    /// that reports it; the engine passing the request along is the only
    /// sign. By then the engine has dropped its own rendition, so the answer
    /// is to pick a matching app track. Only sent during a load, with that
    /// load's epoch.
    var onSystemCaptionRequest: ((LoadEpoch, SystemCaptionRequest) -> Void)?
    #if os(iOS)
    var onPictureInPictureSkip: ((LoadEpoch, Double) -> Void)?
    #endif

    private(set) var activeSpec: VividLoadSpec?
    private(set) var activeLoadEpoch: LoadEpoch?

    /// False when there's no load, so `play()`, `pause()` and seeks would
    /// reach nothing. A system media control mustn't report success then.
    var hasActiveLoad: Bool { activeLoadEpoch != nil && activeSpec != nil }

    /// The load has finished opening, so the engine holds its session.
    var hasCommittedActiveLoad: Bool { load.committed && hasActiveLoad }

    /// The last Play or Pause the viewer asked for, kept apart from what the
    /// engine is doing at the moment (loading, buffering, failing). A
    /// replacement load reads it when it commits, so pressing Play or Pause
    /// mid-load still counts.
    private(set) var playOrigin: PlaybackStartOrigin?
    var shouldPlayWhenReady: Bool { playOrigin != nil }

    /// A Play on the outgoing title must not count as a Play during preparation.
    private var viewerPlayCount: UInt64 = 0

    struct PendingStart {
        fileprivate let origin: PlaybackStartOrigin
        fileprivate let viewerPlayCount: UInt64
    }

    func pendingStart(_ origin: PlaybackStartOrigin) -> PendingStart {
        PendingStart(origin: stampedOrigin(origin), viewerPlayCount: viewerPlayCount)
    }

    func resolvedStart(_ start: PendingStart) -> PlaybackStartOrigin {
        if viewerPlayCount != start.viewerPlayCount, case .viewer(let stamp) = playOrigin {
            return .viewer(stamp)
        }
        return start.origin
    }

    /// Stamp an automatic request once. A retry keeps the original generation.
    private func stampedOrigin(_ origin: PlaybackStartOrigin) -> PlaybackStartOrigin {
        origin == .automatic ? .automaticLoad(holdGeneration: hold.generation) : origin
    }

    /// True while playback is held paused for a call, Siri, an alarm or
    /// lost headphones. A Prism group wasn't told of the pause, and its Play
    /// isn't applied here meanwhile. The hold is the app's
    /// (`VividPlaybackHold`), shared by every controller, so a controller
    /// made during a hold is held too.
    var isLocallyHeld: Bool { hold.isHeld }
    /// Whether an automatic path (autoplay, Next Up, a group, a server
    /// command) may ask for playback at the moment.
    var permitsAutomaticPlay: Bool { hold.permitsPlay(.automatic) }
    private var hold: VividPlaybackHold { .shared }
    /// Asks for the audio session on the first Play after an interruption
    /// began or headphones went away. Best effort, as a refusal leaves Play
    /// exactly as it was before. A refusal (the call still has the session,
    /// say) keeps the request for the next Play.
    var activateAudioSession: () -> Bool = {
        #if os(iOS) || os(tvOS)
        return (try? AVAudioSession.sharedInstance().setActive(true)) != nil
        #else
        return true
        #endif
    }

    private(set) var supportsExternalPlayback = false
    private(set) var isExternalPlaybackActive = false

    /// The rate last asked for: the viewer's speed, or the hold-for-2x rate
    /// while that gesture is down.
    var requestedRate: Float { transport.rate }

    // MARK: - Private state

    /// Bookkeeping for the load in progress. The spec goes in before
    /// `VividEngine.load` starts, so events the engine sends while loading
    /// already carry the new epoch, but `committed` stays false until the
    /// load returns: until then the engine can still be showing the outgoing
    /// AVPlayer, which matters for the AirPlay rules.
    private struct LoadProgress {
        var number: UInt64 = 0
        var committed = false
        var engineStarted = false
        /// How many media services resets this controller had seen when the
        /// load's engine was last built.
        var engineBuiltAfterResets: UInt64?
        var firstFrameSent = false
        var endSent = false
    }

    private struct Transport {
        var intent: UInt64 = 0
        var restore: Task<Void, Never>?
        var rate: Float = 1
        var volume: Float = 1
        var muted = false
    }

    private struct AirPlayTracking {
        var player: AVPlayer?
        var observation: NSKeyValueObservation?
        var deferredPolicy: Task<Void, Never>?
        /// The outgoing AVPlayer's AirPlay setting while its item is being
        /// replaced, so clearing the spec doesn't cut an active AirPlay route
        /// before the next load has done its own hand-over.
        var carriedPolicy: Bool?
        var reportedSupport = false
        var reportedActive = false
        /// The AirPlay hand-off state last reported with them, so the player
        /// always hears when it changes.
        var reportedHandOff = false
    }

    private var load = LoadProgress()
    /// Where the last stop left the TV in its title's mode, for the title
    /// that follows it in Live's preview. The page can have gone by the time
    /// the mode is let go.
    private weak var windowInTitlesMode: UIWindow?
    /// The media services resets this controller has seen. Each one leaves
    /// an engine built before it dead.
    private(set) var mediaServicesResets: UInt64 = 0
    /// The load the last reset invalidated. A replacement gets a new epoch
    /// before the adapter builds its new core.
    private(set) var invalidatedEngineEpoch: LoadEpoch?
    private var transport = Transport()
    private var airPlay = AirPlayTracking()
    #if os(iOS)
    /// The AirPlay video hand-off. While `handOffEngaged`, Lucid is paused
    /// and muted, the transport drives the receiver's player, and the
    /// engine's playback signals are held back.
    private let airPlayVideo = AirPlayVideoHandOff()
    /// The load that leaving the app paused while a receiver was still being
    /// tried. Its play intent is only the receiver's, so it goes if the try
    /// ends without one.
    private var loadPausedDuringReceiverTry: LoadEpoch?
    private var handOffPolicy = AirPlayHandOffPolicy()
    private var handOffEngaged = false
    // Keep the policy until the viewer leaves the end screen, but ignore
    // the dead receiver's item and route notifications in the meantime.
    private var receiverLostToReset = false
    /// Prepared receiver streams by request, until they're started or
    /// released. Held in memory only: their URLs carry a credential.
    private var receiverStreams: [Int: AirPlayReceiverStream] = [:]
    /// Set by the player: the current load could be handed off at all.
    private var airPlayHandOffAvailable = false
    /// A route check waiting to retry a receiver session.
    private var airPlayRetryTask: Task<Void, Never>?
    #endif
    private var engineObservers: Set<AnyCancellable> = []
    /// External subtitles (Silo sidecars, for example) by app id, with the
    /// engine id each was registered under, in both directions.
    private let settings: PlayerSettings
    private var engineSubtitleIDs: [Int64: Int] = [:]
    private var appSubtitleIDs: [Int: Int64] = [:]

    /// - Parameter settings: Where the Background Playback choice is read
    ///   from. Tests pass their own.
    init(settings: PlayerSettings = .shared) throws {
        self.settings = settings
        engine = try VividEngine()
        #if os(tvOS)
        // On Apple TV, AVPlayerViewController owns the system video session.
        engine.ownsVideoNowPlayingSession = false
        #elseif os(iOS)
        engine.ownsVideoNowPlayingSession = true
        #endif
        syncBackgroundPlaybackSetting()
        observeBackgroundPlaybackSetting()
        watchEngine()
        hold.add(self)
        engine.handleWindowTransport { [weak self] in self?.windowTransportRequested(playing: $0) }
        #if os(iOS)
        airPlayVideo.onSignal = { [weak self] in self?.airPlayVideoSignal($0) }
        #endif
    }

    /// Gives the engine the Settings choice for playing in the background.
    /// The engine only reads it when the app is backgrounded, so this runs
    /// again at every load: an edit then reaches the next playback even when
    /// this controller has outlived it.
    private func syncBackgroundPlaybackSetting() {
        engine.backgroundPlaybackEnabled = settings.backgroundPlaybackEnabled
    }

    /// Follows the Settings choice while this controller lives, so an edit
    /// made over a running video or Picture in Picture decides the next time
    /// the app is backgrounded, not only the next video.
    ///
    /// Picture in Picture needs nothing here: the engine never pauses a
    /// video it is showing there, so turning the setting off doesn't end it.
    /// An AirPlay video hand-off keeps the engine allowed in the background
    /// whatever the setting says, and takes the setting up again as it ends.
    private func observeBackgroundPlaybackSetting() {
        withObservationTracking {
            _ = settings.backgroundPlaybackEnabled
        } onChange: { [weak self] in
            // Called before the new value is stored, and only once.
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !isAirPlayHandOffEngaged { syncBackgroundPlaybackSetting() }
                observeBackgroundPlaybackSetting()
            }
        }
    }

    // MARK: - Loading

    /// Installs the new load's identity at once, before `VividEngine.load`
    /// gets a chance to publish anything about the new media.
    @discardableResult
    func beginLoad(
        _ spec: VividLoadSpec,
        shouldPlayWhenReady: Bool = true,
        origin: PlaybackStartOrigin = .automatic
    ) -> LoadEpoch {
        // A hold keeps the load paused, unless the viewer asked for the
        // title after the hold began, which ends the hold like their Play.
        let playsWhenReady = shouldPlayWhenReady && hold.permitsPlay(origin)
        if playsWhenReady, case .viewer = origin { endHold(by: "play") }
        #if os(iOS)
        handleHandOff(.loadReplaced)
        // The player says again once this load has settled.
        airPlayHandOffAvailable = false
        #endif
        advanceLoadNumber()
        playOrigin = playsWhenReady ? stampedOrigin(origin) : nil
        let epoch = LoadEpoch(rawValue: load.number)
        syncBackgroundPlaybackSetting()
        activeLoadEpoch = epoch
        load.engineBuiltAfterResets = nil
        load.committed = false
        activeSpec = spec
        applyAirPlayRules()
        updateExternalPlaybackStatus()
        forgetSubtitleAliases()
        load.firstFrameSent = false
        load.endSent = false
        return epoch
    }

    #if DEBUG
    /// Holds startup after the epoch is known, before
    /// the new engine can publish a clock sample.
    var debugBeforeEngineLoad: (@MainActor () async -> Void)?

    /// Simulates events or a startup failure after the core has opened
    /// but before the controller commits this epoch.
    var debugBeforeLoadCommit: (@MainActor () throws -> Void)?
    #endif

    /// Opens what `beginLoad` installed. Throws `CancellationError` once a
    /// newer load or a stop has taken over, and `LoadFailure` when the
    /// engine reported a typed failure.
    func finishLoad(_ epoch: LoadEpoch) async throws {
        guard epoch == activeLoadEpoch, let spec = activeSpec else { throw CancellationError() }
        do {
            load.engineStarted = true
            #if DEBUG
            if let debugBeforeEngineLoad {
                await debugBeforeEngineLoad()
                try Task.checkCancellation()
                guard epoch == activeLoadEpoch else { throw CancellationError() }
            }
            #endif
            try await engine.load(
                url: spec.sourceURL,
                startPosition: spec.vividStartPosition,
                options: spec.options,
                audioSourceStreamIndex: spec.audioSourceStreamIndex,
                onCoreBuilt: { self.coreBuilt(for: epoch) }
            )
            #if DEBUG
            try debugBeforeLoadCommit?()
            #endif
        } catch {
            guard epoch == activeLoadEpoch else { throw CancellationError() }
            if error is CancellationError {
                dropFailedLoad()
                throw error
            }
            // Read the engine's own failure before the load is cleared.
            let engineFailure = engine.errorInfo
            dropFailedLoad()
            if let engineFailure {
                throw LoadFailure(failure: engineFailure, underlying: error)
            }
            throw error
        }
        guard epoch == activeLoadEpoch else { throw CancellationError() }
        load.committed = true
        airPlay.carriedPolicy = nil
        applyAirPlayRules()
        updateExternalPlaybackStatus()
        announceSystemMediaChange()
    }

    /// Clears a load that failed or was cancelled.
    private func dropFailedLoad() {
        activeLoadEpoch = nil
        activeSpec = nil
        airPlay.carriedPolicy = nil
        forgetSubtitleAliases()
        applyAirPlayRules()
        updateExternalPlaybackStatus()
        announceSystemMediaChange()
    }

    /// Hands the playing source new request headers in place. False when the
    /// load, URL or expected headers no longer match, for native remote HLS,
    /// or when the engine can't swap them on the open source.
    @discardableResult
    func updateSourceHeaders(_ headers: [String: String], for epoch: LoadEpoch,
                             expectedHeaders: [String: String], sourceURL: URL) -> Bool {
        guard epoch == activeLoadEpoch, var spec = activeSpec,
              sourceURL == spec.sourceURL, expectedHeaders == spec.options.httpHeaders,
              !spec.options.nativeRemoteHLS,
              engine.updateSourceHeaders(headers, for: sourceURL) else {
            return false
        }
        spec.updateHTTPHeaders(headers)
        activeSpec = spec
        return true
    }

    // MARK: - Transport

    func applyPlayIntentAfterLoad() {
        guard let playOrigin, play(origin: playOrigin) else {
            pause()
            return
        }
    }

    /// Plays only if the app's hold permits `origin`; a permitted viewer
    /// origin ends the hold like `play()`. Returns whether it plays. A
    /// refused call changes nothing: the play intent stays as it was.
    @discardableResult
    func play(origin: PlaybackStartOrigin) -> Bool {
        guard hold.permitsPlay(origin) else { return false }
        play(endingHoldBy: "play", origin: origin)
        return true
    }

    /// Keep Watching has authorised Play, but the old engine at EOF
    /// cannot play. Carry the intent into the replacement load instead.
    func playAfterMediaServicesRebuild(origin: PlaybackStartOrigin) {
        playWhenSeekReloads(origin: origin)
    }

    /// Keep Watching's Play when its seek back from the end can't stay on
    /// the loaded stream: the engine at the end has nothing to play, so the
    /// reload or reanchor the seek causes takes the play intent instead and
    /// opens playing. Only for a viewer's action the hold permits.
    func playWhenSeekReloads(origin: PlaybackStartOrigin) {
        guard case .viewer = origin, hold.permitsPlay(origin) else { return }
        playOrigin = origin
        onPlayRequested?()
    }

    /// The viewer's Play, now. Ends the hold.
    func play() { play(endingHoldBy: "play") }

    private func play(endingHoldBy cause: String, origin: PlaybackStartOrigin? = nil) {
        playOrigin = origin.map(stampedOrigin) ?? .viewer(hold.viewerStamp())
        if case .viewer = playOrigin { viewerPlayCount &+= 1 }
        onPlayRequested?()
        endHold(by: cause)
        #if os(iOS)
        loadPausedDuringReceiverTry = nil
        if handOffEngaged {
            _ = startTransportIntent()
            // A receiver a hold paused asks for the session back too.
            activateAudioSessionIfNeeded()
            airPlayVideo.play()
            return
        }
        #endif
        // Between `beginLoad` and the end of `engine.load` the controller
        // looks exactly like a load torn down in the background (no route,
        // no ready session). Restoring then would start a second
        // `engine.load` and cancel the startup in flight, which is what
        // Play/Pause on the Siri Remote used to do over the loading spinner.
        let action = VividPlayIntent.action(
            hasCommittedActiveLoad: load.committed,
            sessionRequiresRestore: sessionNeedsRestore
        )
        guard action != .ignore else { return }

        let intent = startTransportIntent()
        transport.restore = Task { @MainActor [weak self] in
            guard let self, let epoch = self.activeLoadEpoch, self.activeSpec != nil else { return }
            if self.load.committed, self.sessionNeedsRestore {
                do {
                    try await self.engine.reloadAtCurrentPosition {
                        self.coreBuilt(for: epoch)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    if intent == self.transport.intent, epoch == self.activeLoadEpoch {
                        self.emit(.transportRestoreFailed(error.localizedDescription), for: epoch)
                    }
                    return
                }
            }
            let stillWanted = !Task.isCancelled
                && intent == self.transport.intent
                && epoch == self.activeLoadEpoch
                && self.activeSpec != nil
                && self.engine.videoRoute != .none
            guard stillWanted else { return }
            // A hold that began while a restore was awaited paused this
            // controller, which retired the intent above.
            self.activateAudioSessionIfNeeded()
            self.engine.play()
            self.engine.setRate(self.transport.rate)
            self.transport.restore = nil
        }
    }

    /// True when the active load's session is gone and only a reload brings
    /// it back, which is how Vivid's wedge-safe background teardown leaves
    /// it.
    ///
    /// `videoRoute` is the supported way to ask which pipeline is serving,
    /// and `.none` means torn down (`playbackBackend` says the same, but
    /// hosts mustn't branch on it). Also requiring `isSessionReady` to be
    /// false, the flag hosts gate corrective actions on, keeps a short
    /// reroute (the route changes while a session still exists) from looking
    /// like a teardown.
    private var sessionNeedsRestore: Bool {
        engine.videoRoute == .none && !engine.isSessionReady
    }

    /// A reset during audio session activation precedes the new core.
    /// A reset while that core opens the file invalidates it.
    private func coreBuilt(for epoch: LoadEpoch) {
        guard activeLoadEpoch == epoch else { return }
        load.engineBuiltAfterResets = mediaServicesResets
        invalidatedEngineEpoch = nil
    }

    /// True when the active load's engine was built before the latest media
    /// services reset, so it is dead and only a new load brings it back.
    ///
    /// False with no load, and for a committed load whose session was torn
    /// down in the background: no core exists there, and the restore on the
    /// viewer's Play already builds one. A load still opening counts when
    /// its engine began before the reset.
    var activeLoadPredatesMediaServicesReset: Bool {
        guard hasActiveLoad, let builtAfter = load.engineBuiltAfterResets,
              builtAfter != mediaServicesResets else { return false }
        return !(load.committed && sessionNeedsRestore)
    }

    func pause() {
        playOrigin = nil
        #if os(iOS)
        loadPausedDuringReceiverTry = nil
        #endif
        _ = startTransportIntent()
        #if os(iOS)
        if handOffEngaged {
            airPlayVideo.pause()
            return
        }
        #endif
        engine.pause()
    }

    /// Supersedes any earlier Play or Pause and its restore.
    private func startTransportIntent() -> UInt64 {
        transport.intent &+= 1
        transport.restore?.cancel()
        transport.restore = nil
        return transport.intent
    }

    func setRate(_ rate: Float) {
        guard rate.isFinite, rate >= 0 else { return }
        guard rate > 0 else {
            pause()
            return
        }
        transport.rate = rate
        #if os(iOS)
        if handOffEngaged {
            airPlayVideo.setRate(rate)
            return
        }
        #endif
        // Any non-zero AVPlayer rate also means play, so a speed change made
        // while paused waits for the next Play.
        if shouldPlayWhenReady {
            engine.setRate(rate)
        }
    }

    func setSpeed(_ rate: Double) { setRate(Float(rate)) }

    /// The speed the next load opens at, set before `beginLoad`. `setRate`
    /// holds a speed back until playback should run, which is too late for a
    /// load that starts playing by itself.
    func setOpeningSpeed(_ rate: Double) {
        guard rate.isFinite, rate > 0 else { return }
        transport.rate = Float(rate)
        engine.openingRate = Float(rate)
    }

    /// Volume Boost, Enhanced Dialogue and Night Mode, applied to playback
    /// that is already running. A new load reads them from Settings itself.
    ///
    /// Not during an AirPlay video hand-off: the receiver plays its own
    /// stream, and Lucid, paused, must not seek or reopen its audio output
    /// under it. The view model applies the settings again when Lucid takes
    /// the title back.
    func setAudioEnhancement(_ enhancement: VividAudioEnhancement) {
        #if os(iOS)
        guard !handOffEngaged else { return }
        #endif
        engine.setAudioEnhancement(enhancement)
    }

    /// Audio Delay, applied to playback that is already running, and held
    /// back during an AirPlay video hand-off like the enhancements.
    func setAudioDelay(milliseconds: Int) {
        #if os(iOS)
        guard !handOffEngaged else { return }
        #endif
        engine.setAudioDelay(milliseconds: milliseconds)
    }

    func setVolume(_ volume: Float) {
        transport.volume = min(max(volume, 0), 1)
        applyVolume()
    }

    func setMuted(_ value: Bool) {
        transport.muted = value
        applyVolume()
    }

    private func applyVolume() {
        // A hand-off keeps Lucid silent whatever the viewer's volume, gives
        // the viewer's setting to the receiver meanwhile, and back to Lucid
        // when it ends.
        engine.volume = transport.muted || isAirPlayHandOffEngaged ? 0 : transport.volume
        #if os(iOS)
        airPlayVideo.setVolume(transport.volume, muted: transport.muted)
        #endif
    }

    var volume: Float { transport.volume }

    var isMuted: Bool { transport.muted }

    var isPaused: Bool {
        #if os(iOS)
        if handOffEngaged { return airPlayVideo.isPaused }
        #endif
        return engine.state != .playing
    }

    /// Whether playback is wanted now, for a count or skip that a pause puts
    /// off. This is the play intent, as buffering isn't a pause, except once
    /// an AirPlay receiver has started the title: its own remote pauses and
    /// plays without changing the intent, so the receiver answers.
    var isPlaybackWanted: Bool {
        #if os(iOS)
        if handOffEngaged, let playing = airPlayVideo.receiverIsPlaying { return playing }
        if isPausedDuringReceiverTry { return false }
        #endif
        return shouldPlayWhenReady
    }

    /// Whether a seek is still landing, on whichever player has the title.
    var isSeeking: Bool {
        #if os(iOS)
        if handOffEngaged { return airPlayVideo.isSeeking }
        #endif
        return engine.isSeeking
    }

    /// Taken when a seek is asked for, ahead of the task that runs it, so
    /// the seek can tell a Play pressed with it from one pressed earlier.
    struct SeekRequest {
        fileprivate let intent: UInt64
        fileprivate let playWasWaiting: Bool
    }

    /// Call when the seek is asked for, and pass the result to `seek`.
    func seekRequest(playsFromTarget: Bool = false) -> SeekRequest {
        SeekRequest(intent: transport.intent, playWasWaiting: playsFromTarget || (shouldPlayWhenReady && transport.restore != nil))
    }

    /// Whether Play was pressed in the same turn as the seek `request` is
    /// for: just before it, with its restore still waiting to run when the
    /// seek was asked for (a Prism catch-up), or after it, before the seek
    /// ran (Keep Watching). A Play pressed at the end and left there isn't.
    private func playBelongs(to request: SeekRequest?) -> Bool {
        guard let request, shouldPlayWhenReady else { return false }
        return request.playWasWaiting || transport.intent != request.intent
    }

    /// A reset can replace the engine instead of seeking it. Both paths
    /// must settle the play intent before the replacement reads it.
    @discardableResult
    func preparePlayForSeek(_ request: SeekRequest?) -> Bool {
        // A rewind from the end lands paused and waits for Play, and a
        // Play pressed at the end and left there doesn't survive it: the
        // engine drops that one. The request to play kept here goes too,
        // so a reload, a hand-off or a speed change made while the
        // rewind waits doesn't start playback. A Play pressed with the
        // seek plays on from it.
        let keepsPlay = playBelongs(to: request)
        if engine.state == .ended || engine.holdsPlayPressedAtEnd, !keepsPlay {
            playOrigin = nil
        }
        return keepsPlay
    }

    func seek(toSourceTime sourceSeconds: Double, request: SeekRequest? = nil) async -> SeekResult {
        #if os(iOS)
        if handOffEngaged {
            // The receiver stream covers the title, so a seek stays on it and
            // never asks for a replan.
            load.endSent = false
            let target = max(0, sourceSeconds.isFinite ? sourceSeconds : 0)
            // A stream not yet on the player (or a restart waiting) starts at
            // the target instead.
            handleHandOff(.seekRequested(position: target))
            guard airPlayVideo.hasStream else { return .completed(sourceSeconds: target) }
            if airPlayVideo.needsNewStream(forSourceTime: target) {
                // Before the start of a stream that began mid-title (a Silo
                // transcode): a new stream starts at the target, now or once
                // a commit that's out lands.
                handleHandOff(.restartRequested(position: target))
                return .completed(sourceSeconds: target)
            }
            await airPlayVideo.seek(toSourceTime: target)
            let landed = handOffEngaged ? airPlayVideo.sourcePosition : max(0, sourceSeconds)
            return .completed(sourceSeconds: landed)
        }
        #endif
        let keepsPlay = preparePlayForSeek(request)
        guard let timeline = activeSpec?.timeline else {
            return .requiresReplan(sourceSeconds: max(0, sourceSeconds))
        }
        switch timeline.seekDisposition(forSourceTime: sourceSeconds) {
        case .replan(let target):
            return .requiresReplan(sourceSeconds: target)
        case .local(let playerSeconds):
            // Rewinding from the end-of-playback Next Up keeps this load, so
            // its next genuine end must be able to publish again.
            load.endSent = false
            let loadAtSeek = load.number
            await engine.seek(to: playerSeconds, keepingPlayPressedAtEnd: keepsPlay)
            guard load.number == loadAtSeek else {
                return .requiresReplan(sourceSeconds: max(0, sourceSeconds))
            }
            return .completed(sourceSeconds: timeline.sourcePosition(forPlayerTime: engine.clock.currentTime))
        }
    }

    // MARK: - Replacement and teardown

    /// Pauses the outgoing item while leaving Vivid's native host in place
    /// for the next load, which then does the teardown itself. That lets one
    /// native item hand over to the next without resetting Apple TV's display
    /// criteria, swapping the player layer or giving up the shared audio
    /// session between episodes.
    func prepareForReplacement() {
        #if os(iOS)
        handleHandOff(.loadReplaced)
        #endif
        invalidateActiveLoad(keepingAirPlayPolicy: true)
        engine.deactivatesAudioSessionOnStop = false
        // Without this the engine unloads the outgoing AVPlayerItem as `load`
        // begins, and the shared player layer sits empty while Next Up grows
        // back to full screen. On Apple TV the layer can stay black while the
        // next item's audio and clock run. The one-shot item swap has to be
        // armed before the old item is paused.
        engine.prepareForItemReplacement()
        engine.pause()
        updateExternalPlaybackStatus()
        announceSystemMediaChange()
    }

    func dispose(keepingDisplayMode: Bool = false) { stop(keepingDisplayMode: keepingDisplayMode) }

    /// Another title is about to take this one's place, once its session has
    /// closed. Until then Play has nothing to play.
    func retireLoad() { load.committed = false }

    /// With `keepingDisplayMode` the TV stays in the mode the last title put
    /// it in, until a later stop without it.
    func stop(keepingDisplayMode: Bool = false) {
        #if os(iOS)
        handleHandOff(.userStopped)
        airPlayHandOffAvailable = false
        airPlayRetryTask?.cancel()
        airPlayRetryTask = nil
        #endif
        invalidateActiveLoad()
        playOrigin = nil
        // The app's hold stays: the player that replaces this one, or the
        // next automatic load, is held like this one was.
        // SwiftUI may build a model eagerly and throw it away unused. Its
        // clean-up must leave another engine's audio session and the active
        // player's display criteria alone.
        guard load.engineStarted else {
            if !keepingDisplayMode, let window = windowInTitlesMode {
                windowInTitlesMode = nil
                engine.releaseDisplayMode(in: window)
            }
            return
        }
        load.engineStarted = false
        // Between two titles there's no core to take the TV out of the mode
        // the first one left it in.
        if !keepingDisplayMode, !engine.hasCore, let window = windowInTitlesMode { engine.releaseDisplayMode(in: window) }
        windowInTitlesMode = keepingDisplayMode ? engine.surface.window ?? windowInTitlesMode : nil
        // Video is the app's only playback owner, so the final teardown hands
        // the shared audio session back and other apps can carry on.
        engine.deactivatesAudioSessionOnStop = true
        engine.stop(resetDisplayCriteria: !keepingDisplayMode, finalTeardown: true)
        updateExternalPlaybackStatus()
        announceSystemMediaChange()
    }

    private func invalidateActiveLoad(keepingAirPlayPolicy: Bool = false) {
        airPlay.carriedPolicy = keepingAirPlayPolicy ? airPlay.player?.allowsExternalPlayback : nil
        advanceLoadNumber()
        activeLoadEpoch = nil
        load.committed = false
        activeSpec = nil
        applyAirPlayRules()
        forgetSubtitleAliases()
        load.firstFrameSent = false
        load.endSent = false
    }

    /// Moves to a new load number, which also retires any pending Play or
    /// Pause.
    private func advanceLoadNumber() {
        load.number &+= 1
        _ = startTransportIntent()
    }

    // MARK: - System media

    #if os(iOS) || os(tvOS)
    /// The engine's native video session, once a native host exists. The
    /// software route has none.
    var videoNowPlayingSession: MPNowPlayingSession? {
        engine.videoRoute.usesNativeVideoSession ? engine.videoNowPlayingSession : nil
    }
    #endif

    /// Only routes without an `MPNowPlayingSession` fall back on the
    /// app-wide Now Playing centres.
    var shouldUseSharedVideoNowPlayingFallback: Bool {
        engine.videoRoute == .sampleBuffer
    }

    // MARK: - Tracks

    func validateEmbeddedSubtitleSelection(_ streamIndex: Int) throws {
        let present = engine.subtitleTracks.contains { $0.id == streamIndex && !$0.isExternal }
        if !present {
            throw EmbeddedSubtitleSelectionError(streamIndex: streamIndex)
        }
    }

    func selectAudioTrack(id: Int) { engine.selectAudioTrack(index: id) }

    func selectSubtitleTrack(id: Int64?) {
        guard let engineID = id.flatMap(vividSubtitleID(forAppID:)) else {
            engine.clearSubtitle()
            return
        }
        engine.selectSubtitleTrack(index: engineID)
    }

    func selectSecondarySubtitleTrack(id: Int64?) {
        guard let engineID = id.flatMap(vividSubtitleID(forAppID:)) else {
            engine.clearSecondarySubtitle()
            return
        }
        engine.selectSecondarySubtitleTrack(index: engineID)
    }

    func appSubtitleID(forVividID id: Int) -> Int64 {
        appSubtitleIDs[id] ?? Int64(id)
    }

    /// Reverses `appSubtitleID(forVividID:)`. Internal so the boundary tests
    /// can check the round trip.
    func vividSubtitleID(forAppID id: Int64) -> Int? {
        if let registered = engineSubtitleIDs[id] { return registered }
        // A Silo sidecar id means nothing to the engine. Sent through as it
        // is, the engine would quietly ignore it as an unknown external id
        // and leave the old subtitle showing.
        if SubtitleTrackIdSpace.isSidecar(id) { return nil }
        return Int(exactly: id)
    }

    /// True when the subtitle follows the movie's clock (an external file)
    /// rather than the stream's. With no track id only the primary slot has
    /// an answer, read from the engine's active track.
    func subtitleUsesMovieTimeline(appTrackID: Int64?, slot: SubtitleSlot) -> Bool {
        let engineID: Int? = if let appTrackID {
            vividSubtitleID(forAppID: appTrackID)
        } else if slot == .primary {
            engine.activeSubtitleTrackIndex
        } else {
            nil
        }
        return engine.subtitleTracks.contains { $0.isExternal && $0.id == engineID }
    }

    func containsSubtitle(appTrackID: Int64) -> Bool {
        if engineSubtitleIDs[appTrackID] != nil { return true }
        return engine.subtitleTracks.contains { !$0.isExternal && Int64($0.id) == appTrackID }
    }

    /// Registers an external subtitle with the engine under `appTrackID`,
    /// at most once per load.
    @discardableResult
    func addExternalSubtitleTrack(_ track: ExternalSubtitleTrack, appTrackID: Int64) -> Int64 {
        guard engineSubtitleIDs[appTrackID] == nil else { return appTrackID }
        var timed = track
        // Sidecar cues are in movie time; native ASS draws on the stream clock.
        timed.nativeTimelineOffsetSeconds = activeSpec?.timeline.timelineOffsetSeconds ?? 0
        let engineID = engine.addExternalSubtitleTrack(timed).id
        engineSubtitleIDs[appTrackID] = engineID
        appSubtitleIDs[engineID] = appTrackID
        return appTrackID
    }

    /// Whether an external subtitle's text has arrived: its cues, or the
    /// file Lucid draws. False for one still being fetched, or not added.
    func hasLoadedExternalSubtitle(appTrackID: Int64) -> Bool {
        guard let engineID = engineSubtitleIDs[appTrackID] else { return false }
        return engine.hasLoadedExternalSubtitle(id: engineID)
    }

    /// Registers a track whose cues arrive while it plays (a live
    /// translation) under `appTrackID`, at most once per load. Its cues are
    /// on the movie's timeline, like a subtitle file's.
    func addLiveSubtitleTrack(_ track: ExternalSubtitleTrack, appTrackID: Int64) {
        guard engineSubtitleIDs[appTrackID] == nil else { return }
        var timed = track
        timed.nativeTimelineOffsetSeconds = activeSpec?.timeline.timelineOffsetSeconds ?? 0
        let engineID = engine.addLiveSubtitleTrack(timed).id
        engineSubtitleIDs[appTrackID] = engineID
        appSubtitleIDs[engineID] = appTrackID
    }

    /// Gives a live track its cues so far. Nothing happens when this load
    /// doesn't hold the track.
    func setLiveSubtitleCues(_ cues: [SubtitleCue], appTrackID: Int64) {
        guard let engineID = engineSubtitleIDs[appTrackID] else { return }
        engine.setLiveSubtitleCues(cues, id: engineID)
    }

    /// Takes a live track away, turning it off if it was showing.
    func removeLiveSubtitleTrack(appTrackID: Int64) {
        guard let engineID = engineSubtitleIDs[appTrackID] else { return }
        engine.removeLiveSubtitleTrack(id: engineID)
        engineSubtitleIDs[appTrackID] = nil
        appSubtitleIDs[engineID] = nil
    }

    /// Forgets a subtitle file whose text never arrived, so adding it again
    /// under the same `appTrackID` fetches it again. A file that loaded, or
    /// an ID that names no file, is left alone. Returns whether it was
    /// removed.
    @discardableResult
    func removeExternalSubtitleTrack(appTrackID: Int64) -> Bool {
        guard let engineID = engineSubtitleIDs[appTrackID],
              engine.removeExternalSubtitleTrack(id: engineID) else { return false }
        engineSubtitleIDs[appTrackID] = nil
        appSubtitleIDs[engineID] = nil
        return true
    }

    private func forgetSubtitleAliases() {
        engineSubtitleIDs.removeAll()
        appSubtitleIDs.removeAll()
    }

    // MARK: - Engine events

    /// The subscriptions fire with their current values as they're made, so
    /// their order is kept stable.
    private func watchEngine() {
        observePlaybackSignals()
        observeInventoryAndTelemetry()
        observeRouteChanges()
    }

    /// While an AirPlay hand-off is engaged the paused, muted engine isn't
    /// what the viewer is watching: its state, clock, buffering, first frame
    /// and failures are held back, and the receiver's are sent instead.
    private func observePlaybackSignals() {
        engine.$state
            .sink { [weak self] state in self?.engineSignal { $0.engineStateChanged(state) } }
            .store(in: &engineObservers)
        engine.$playbackPhase
            .sink { [weak self] phase in self?.engineSignal { $0.emit(.phase(phase)) } }
            .store(in: &engineObservers)
        engine.clock.$currentTime
            .sink { [weak self] time in self?.engineSignal { $0.emit(.playerTime(time)) } }
            .store(in: &engineObservers)
        engine.$duration
            .sink { [weak self] in self?.emit(.duration($0)) }
            .store(in: &engineObservers)
        engine.$isBuffering
            .sink { [weak self] buffering in self?.engineSignal { $0.emit(.buffering(buffering)) } }
            .store(in: &engineObservers)
        engine.$isLoadingSubtitles
            .removeDuplicates()
            .sink { [weak self] loading in self?.engineSignal { $0.emit(.subtitleLoading(loading)) } }
            .store(in: &engineObservers)
        // Not held back during a hand-off: the file failed either way, and
        // the player has to forget it before it can be chosen again.
        engine.externalSubtitleFailed
            .sink { [weak self] engineID in
                guard let self, let appTrackID = appSubtitleIDs[engineID] else { return }
                emit(.subtitleFileFailed(appTrackID))
            }
            .store(in: &engineObservers)
        #if DEBUG && (os(iOS) || os(tvOS))
        engine.$startupProgress
            .compactMap { $0?.checkpoint }
            .removeDuplicates()
            .sink { checkpoint in
                DiagTrace.breadcrumb(.essential, category: .playback, tag: "StartupTiming", message: "engine \(checkpoint)")
            }
            .store(in: &engineObservers)
        #endif
        engine.$hasFirstFrameReadyForDisplay
            .sink { [weak self] ready in self?.engineSignal { $0.firstFrameReadinessChanged(ready) } }
            .store(in: &engineObservers)
        engine.$errorInfo
            .compactMap { $0 }
            .sink { [weak self] failure in self?.engineSignal { $0.emit(.failure(failure)) } }
            .store(in: &engineObservers)
    }

    /// Runs an engine playback signal unless a hand-off holds them back.
    private func engineSignal(_ forward: (VividPlaybackController) -> Void) {
        guard !isAirPlayHandOffEngaged else { return }
        forward(self)
    }

    private func observeInventoryAndTelemetry() {
        let inventory = Publishers.Merge3(
            engine.$audioTracks.map { _ in () },
            engine.$subtitleTracks.map { _ in () },
            engine.$mediaChapters.map { _ in () }
        )
        // @Published sends before it stores the new value, and listeners
        // read the engine's lists, so the event is delivered once the
        // current assignments are done, tagged with the load it began under.
        inventory
            .compactMap { [weak self] _ in self?.activeLoadEpoch }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.emit(.inventoryChanged, for: $0) }
            .store(in: &engineObservers)
        // Forward the sample that was sent: reading the property here would
        // still give the previous one, for the same @Published reason.
        engine.diagnostics.$liveTelemetry
            .sink { [weak self] in self?.emit(.telemetryChanged($0)) }
            .store(in: &engineObservers)
        #if os(iOS)
        engine.$softwarePiPSource
            .sink { [weak self] source in
                guard let epoch = self?.activeLoadEpoch else { return }
                source?.onSkip = { [weak self] seconds in
                    self?.onPictureInPictureSkip?(epoch, seconds)
                }
            }
            .store(in: &engineObservers)
        #endif
        engine.systemCaptionRequest
            .sink { [weak self] request in
                guard let self, let epoch = self.activeLoadEpoch else { return }
                self.onSystemCaptionRequest?(epoch, request)
            }
            .store(in: &engineObservers)
    }

    private func observeRouteChanges() {
        engine.$currentAVPlayer
            .sink { [weak self] player in
                guard let self else { return }
                self.watchExternalPlayback(of: player)
                self.announceSystemMediaChange()
            }
            .store(in: &engineObservers)
        // A native host can keep its AVPlayer and swap only the item, so the
        // AirPlay rules and session binding are applied again then too.
        engine.$currentAVPlayerItem
            .sink { [weak self] _ in self?.routeMayHaveChanged() }
            .store(in: &engineObservers)
        engine.$videoRoute
            .sink { [weak self] _ in self?.routeMayHaveChanged() }
            .store(in: &engineObservers)
        #if os(iOS) || os(tvOS)
        // The audio session posts route changes on a secondary thread.
        // Pausing for an interruption or lost headphones is the app's hold's
        // to do, once for every controller (`VividPlaybackHold`).
        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateExternalPlaybackStatus() }
            .store(in: &engineObservers)
        #endif
    }

    // MARK: - Audio interruptions and lost headphones

    enum AudioSessionChange: Equatable {
        case interruptionBegan
        /// iOS's interruption for a route that went away. The route change
        /// that comes with it does the pausing.
        case interruptionBeganForLostRoute
        case interruptionEnded
        /// Headphones, a Bluetooth or USB output or a car went away.
        case personalOutputLost
    }

    /// An interruption or lost headphones, as the audio session reported
    /// it. The app's hold answers for every controller at once: it pauses
    /// each one that was playing through its ordinary `pause()`, so the
    /// controls, Now Playing and the play intent agree. Nothing here ever
    /// plays: the viewer's next Play does that.
    func audioSessionChanged(_ change: AudioSessionChange?) {
        hold.audioSessionChanged(change)
    }

    /// Ends the app's hold for the viewer's Play, here, in the Picture in
    /// Picture window, or by starting a title.
    private func endHold(by cause: String) {
        // For the latest-playback record only.
        if hold.isHeld { PlaybackSessionRecorder.shared.localHold(ended: cause) }
        hold.end()
    }

    /// The first Play after an interruption began or headphones went away
    /// asks for the audio session before the engine starts.
    private func activateAudioSessionIfNeeded() {
        if hold.needsAudioSessionActivation, activateAudioSession() {
            hold.audioSessionActivated()
        }
    }

    /// The Picture in Picture window's Play and Pause are the viewer's own,
    /// so they go through `play()` and `pause()` like the player's buttons:
    /// the play intent follows them, a Play still waiting can't win over the
    /// window's Pause, and the window's Play ends a hold, asks for the audio
    /// session and plays at the speed last asked for.
    ///
    /// Leaving the app with Background Playback off pauses through here too.
    /// While an AirPlay receiver is still being tried, that pause is only
    /// Lucid's: the receiver starts playing, as the viewer asked. There's no
    /// Picture in Picture window then, so its Pause can't be mistaken for it.
    private func windowTransportRequested(playing: Bool) {
        if engine.pictureInPictureActive { onPictureInPictureTransport?() }
        if playing {
            play(endingHoldBy: "window_play")
        } else if airPlayHandOffOwnsOutputRoute, !isAirPlayHandOffEngaged, !engine.pictureInPictureActive {
            #if os(iOS)
            loadPausedDuringReceiverTry = activeLoadEpoch
            #endif
            engine.pause()
        } else {
            pause()
        }
    }

    #if os(iOS) || os(tvOS)
    nonisolated static func audioSessionChange(for notification: Notification) -> AudioSessionChange? {
        let info = notification.userInfo
        if notification.name == AVAudioSession.interruptionNotification {
            var routeDisconnected = false
            #if os(iOS)
            // Losing the route is the route change's to pause for, below.
            routeDisconnected = info?[AVAudioSessionInterruptionReasonKey] as? UInt
                == AVAudioSession.InterruptionReason.routeDisconnected.rawValue
            #endif
            return interruptionChange(
                type: info?[AVAudioSessionInterruptionTypeKey] as? UInt, routeDisconnected: routeDisconnected
            )
        }
        let previous = info?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
        return isPersonalOutputLoss(
            reason: info?[AVAudioSessionRouteChangeReasonKey] as? UInt,
            previousOutputs: previous?.outputs.map(\.portType) ?? []
        ) ? .personalOutputLost : nil
    }

    nonisolated static func interruptionChange(type: UInt?, routeDisconnected: Bool) -> AudioSessionChange? {
        switch type.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) {
        case .began: routeDisconnected ? .interruptionBeganForLostRoute : .interruptionBegan
        case .ended: .interruptionEnded
        default: nil
        }
    }

    /// Apple's guidance is to pause when the output the viewer was listening
    /// on privately goes away, so the sound doesn't carry on from a speaker.
    /// AirPlay, HDMI and the built-in speaker aren't that.
    nonisolated static func isPersonalOutputLoss(reason: UInt?, previousOutputs: [AVAudioSession.Port]) -> Bool {
        let personal: Set<AVAudioSession.Port> = [
            .headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .usbAudio, .carAudio,
        ]
        return reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            && previousOutputs.contains(where: personal.contains)
    }
    #endif

    private func engineStateChanged(_ state: PlaybackState) {
        emit(.state(state))
        guard state == .ended, !load.endSent else { return }
        load.endSent = true
        emit(.ended)
    }

    private func firstFrameReadinessChanged(_ ready: Bool) {
        guard ready, !load.firstFrameSent else { return }
        load.firstFrameSent = true
        emit(.firstFrame)
    }

    private func announceSystemMediaChange() {
        onControllerEvent?(.systemMediaChanged)
    }

    /// Sends an engine event stamped with the active load. An event meant
    /// for a particular `epoch` is dropped once a different load is active.
    private func emit(_ event: Event, for epoch: LoadEpoch? = nil) {
        guard let current = activeLoadEpoch else { return }
        if let epoch, epoch != current { return }
        onEvent?(ScopedEvent(epoch: current, event: event))
    }

    // MARK: - AirPlay and external playback

    private func routeMayHaveChanged() {
        applyAirPlayRules()
        updateExternalPlaybackStatus()
        announceSystemMediaChange()
    }

    private func watchExternalPlayback(of player: AVPlayer?) {
        airPlay.deferredPolicy?.cancel()
        airPlay.deferredPolicy = nil
        airPlay.observation?.invalidate()
        airPlay.observation = nil
        airPlay.player = player
        applyAirPlayRules()

        guard let player else {
            updateExternalPlaybackStatus()
            return
        }
        airPlay.observation = player.observe(\.isExternalPlaybackActive, options: [.initial, .new]) { [weak self, weak player] _, _ in
            Task { @MainActor [weak self, weak player] in
                guard let self, let player, self.isWatching(player) else { return }
                self.updateExternalPlaybackStatus()
            }
        }
    }

    /// True while `player` is both the one being watched and the engine's
    /// current AVPlayer.
    private func isWatching(_ player: AVPlayer) -> Bool {
        airPlay.player === player && engine.currentAVPlayer === player
    }

    private func applyAirPlayRules() {
        guard let player = airPlay.player, engine.currentAVPlayer === player else { return }
        applyAirPlayPolicy(to: player)

        // Other custom player screens bind to the same published AVPlayer
        // during this same update. Apply the rule once more after they've
        // all run, so a generic PiP host can't hand a credentialed remote HLS
        // URL to an AirPlay receiver that can't send its headers.
        airPlay.deferredPolicy?.cancel()
        airPlay.deferredPolicy = Task { @MainActor [weak self, weak player] in
            await Task.yield()
            guard !Task.isCancelled, let self, let player, self.isWatching(player) else { return }
            self.applyAirPlayPolicy(to: player)
            self.updateExternalPlaybackStatus()
            self.airPlay.deferredPolicy = nil
        }
    }

    private func applyAirPlayPolicy(to player: AVPlayer) {
        let allowed = mayUseExternalPlayback
        player.allowsExternalPlayback = allowed
        #if os(iOS)
        player.usesExternalPlaybackWhileExternalScreenIsActive = allowed
        #endif
    }

    /// Whether video may go to an AirPlay receiver at the moment.
    private var mayUseExternalPlayback: Bool {
        Self.externalPlaybackAllowed(
            activePolicy: receiverCanFetchActiveSource,
            preservedReplacementPolicy: airPlay.carriedPolicy,
            preservedPolicyIsReceiverSafe: carriedPolicyIsSafeForNextLoad
        )
    }

    /// A loopback route reaches the receiver through Vivid's AirPlay host
    /// rewrite. A remote HLS bypass only does when it has no custom request
    /// headers: AVURLAsset keeps those on the sending device, and a receiver
    /// can't repeat them.
    private var receiverCanFetchActiveSource: Bool {
        engine.videoRoute.isReceiverFetchable(
            hasCommittedLoad: load.committed && activeSpec != nil,
            hasCustomHeaders: activeSpec?.options.httpHeaders.isEmpty != true
        )
    }

    /// The outgoing player's setting only carries over when the next load
    /// can use the same receiver route, which header-authenticated remote
    /// HLS can't (its headers stay on the sender). This is checked as soon
    /// as `beginLoad` installs the next spec, before the engine swaps the
    /// item.
    private var carriedPolicyIsSafeForNextLoad: Bool {
        guard let options = activeSpec?.options, options.nativeRemoteHLS else { return true }
        return options.httpHeaders.isEmpty
    }

    nonisolated static func externalPlaybackAllowed(
        activePolicy: Bool,
        preservedReplacementPolicy: Bool?,
        preservedPolicyIsReceiverSafe: Bool
    ) -> Bool {
        preservedPolicyIsReceiverSafe ? (preservedReplacementPolicy ?? activePolicy) : activePolicy
    }

    private func updateExternalPlaybackStatus() {
        let current = engine.currentAVPlayer
        let playerSendsVideo = current?.isExternalPlaybackActive == true
        #if os(tvOS)
        // HDMI is how Apple TV normally plays. Captions move from Vivid's
        // overlay to the system only when AVPlayer itself sends video out.
        engine.setNativeSubtitleRendering(playerSendsVideo)
        #endif
        var active = playerSendsVideo
            || (engine.videoRoute.usesNativeVideoSession && Self.outputIsExternal)
        var supported = current != nil && (mayUseExternalPlayback || active)
        #if os(iOS)
        // Lucid's own picture never goes to a receiver; a video title is
        // handed to `AirPlayVideoHandOff` instead. The route button shows
        // only where that could happen: a committed video load on Lucid's
        // own route that the player says a receiver could take, outside
        // Picture in Picture. This is only the status: the engine AVPlayer's
        // AirPlay setting above stays as it was.
        let handOffPossible = airPlayHandOffAvailable && load.committed
            && activeSpec?.options.audioOnly == false && engine.videoRoute == .sampleBuffer
            && !engine.pictureInPictureActive
        supported = supported || handOffPossible || handOffEngaged
        active = active || handOffEngaged
        #endif

        supportsExternalPlayback = supported
        isExternalPlaybackActive = active
        if supported == airPlay.reportedSupport, active == airPlay.reportedActive,
           isAirPlayHandOffEngaged == airPlay.reportedHandOff { return }
        airPlay.reportedSupport = supported
        airPlay.reportedActive = active
        airPlay.reportedHandOff = isAirPlayHandOffEngaged
        onControllerEvent?(.externalPlaybackChanged(supported: supported, active: active))
    }

    private static var outputIsExternal: Bool {
        let externalPorts: Set<AVAudioSession.Port> = [.airPlay, .HDMI]
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { externalPorts.contains($0.portType) }
    }

    // MARK: - AirPlay video hand-off

    /// True while an AirPlay receiver plays the title and Lucid waits paused
    /// and muted. Always false on Apple TV.
    var isAirPlayHandOffEngaged: Bool {
        #if os(iOS)
        return handOffEngaged
        #else
        return false
        #endif
    }

    /// True while the probe or the hand-off owns the output route, so a
    /// route change mustn't replan Lucid's stream.
    var airPlayHandOffOwnsOutputRoute: Bool {
        #if os(iOS)
        return handOffPolicy.ownsOutputRoute
        #else
        return false
        #endif
    }

    #if os(iOS)
    /// The player says whether the current load could be handed to a
    /// receiver at all (a server stream with a receiver route), which is
    /// when the AirPlay button shows.
    func setAirPlayHandOffAvailable(_ available: Bool) {
        guard airPlayHandOffAvailable != available else { return }
        airPlayHandOffAvailable = available
        updateExternalPlaybackStatus()
    }

    /// Reads Picture in Picture and the load again for the AirPlay button.
    func refreshExternalPlaybackStatus() {
        updateExternalPlaybackStatus()
    }

    /// The player reports the output route: `routeID` names the AirPlay
    /// outputs, or is nil for a local route. `canHandOff` says whether the
    /// current load could be handed to a receiver right now.
    func airPlayRouteChanged(routeID: String?, canHandOff: Bool) {
        guard !receiverLostToReset else { return }
        guard let routeID else {
            handleHandOff(.routeBecameLocal)
            return
        }
        guard canHandOff else { return }
        handleHandOff(.airPlayRouteAppeared(route: routeID))
    }

    /// The AirPlay route picker closed, which may have been to pick the same
    /// receiver again; the player checks the route right after.
    func airPlayRoutePickerClosed() {
        handleHandOff(.routePickerClosed)
    }

    /// Answers `requestStream` with a prepared receiver session.
    /// `lucidPosition` is where playback is now, on the source axis.
    func airPlayStreamArrived(_ stream: AirPlayReceiverStream, request: Int, lucidPosition: Double) {
        receiverStreams[request] = stream
        handleHandOff(.streamReady(request: request, position: lucidPosition))
    }

    /// The receiver session can't be had for this load and route.
    func airPlayStreamFailed(request: Int) {
        handleHandOff(.streamFailed(request: request))
    }

    /// The receiver session couldn't be had this time (network, timeout, a
    /// busy server); it's tried again shortly, a couple of times.
    func airPlayStreamUnavailable(request: Int) {
        handleHandOff(.streamUnavailable(request: request))
    }

    /// The player can't hand off right now after all; the route gets tried
    /// again once that clears.
    func airPlayHandOffBlocked(request: Int) {
        handleHandOff(.handOffBlocked(request: request))
    }

    /// Answers `commitStream`. The stream is let go afterwards: a first
    /// stream starts as its commit lands, a restart's was already started.
    func airPlayCommitFinished(request: Int, result: AirPlayReceiverCommit) {
        defer { receiverStreams[request] = nil }
        handleHandOff(.commitFinished(request: request, result: result))
    }

    #if DEBUG
    /// Drive the real hand-off policy without opening a receiver stream.
    func debugCommitAirPlayReceiver(at position: Double) {
        _ = handOffPolicy.handle(.airPlayRouteAppeared(route: "test"))
        _ = handOffPolicy.handle(.probeExternalActive)
        _ = handOffPolicy.handle(.streamReady(request: 1, position: position))
        _ = handOffPolicy.handle(.commitFinished(request: 1, result: .committed))
        _ = handOffPolicy.handle(.playbackStarted)
        engageHandOff()
        updateExternalPlaybackStatus()
    }
    #endif

    /// The receiver's player died with the system's media services, so the
    /// hand-off ends as it does when the receiver's item fails: Lucid takes
    /// the title back at `position`, where the player last saw playback,
    /// through a fresh load once a receiver session was committed, otherwise
    /// in place. Neither plays while playback is held. Nothing happens when
    /// no hand-off is engaged.
    func airPlayReceiverLostToMediaServicesReset(at position: Double) {
        guard handOffEngaged else { return }
        handleHandOff(.receiverFailed(position: position))
    }

    /// Replaces the receiver stream with one for the current tracks and
    /// quality, at the current position, now or once a commit that's out
    /// lands. False when no hand-off is running, so the change is Lucid's.
    @discardableResult
    func restartAirPlayReceiverStream() -> Bool {
        handleHandOff(.restartRequested(position: nil))
        return handOffPolicy.isActive
    }

    @discardableResult
    private func handleHandOff(_ event: AirPlayHandOffPolicy.Event) -> [AirPlayHandOffPolicy.Effect] {
        // The receiver has the title now, so the pause is over.
        if case .playbackStarted = event { loadPausedDuringReceiverTry = nil }
        let effects = handOffPolicy.handle(event)
        guard !effects.isEmpty else { return effects }
        for effect in effects { applyHandOff(effect) }
        updateExternalPlaybackStatus()
        if !handOffEngaged, !handOffPolicy.ownsOutputRoute, isPausedDuringReceiverTry { pause() }
        return effects
    }

    private var isPausedDuringReceiverTry: Bool {
        loadPausedDuringReceiverTry != nil && loadPausedDuringReceiverTry == activeLoadEpoch
    }

    /// No receiver took the title, so Lucid takes it back paused, as leaving
    /// the app left it.
    private func keepPauseFromReceiverTry() {
        guard isPausedDuringReceiverTry else { return }
        loadPausedDuringReceiverTry = nil
        playOrigin = nil
    }

    private func applyHandOff(_ effect: AirPlayHandOffPolicy.Effect) {
        switch effect {
        case .startProbe:
            recordHandOff("probe")
            airPlayVideo.startProbe()
        case .stopProbe:
            airPlayVideo.stop()
        case .requestStream(let request):
            recordHandOff("request_stream")
            onControllerEvent?(.airPlayHandOff(.requestStream(request: request)))
        case .pauseAndMuteLucid:
            engageHandOff()
        case .commitStream(let request, let position):
            guard let stream = receiverStreams[request] else {
                handleHandOff(.commitFinished(request: request, result: .refused))
                return
            }
            onControllerEvent?(.airPlayHandOff(.commitStream(request: request, stream: stream, position: position)))
        case .startStream(let request, let position):
            guard let stream = receiverStreams[request] else { return }
            recordHandOff("start transcode=\(stream.isTranscode)")
            // The existing spinner covers the receiver's startup.
            emit(.phase(.loading))
            // A held player has no play intent, and the receiver reads the
            // hold itself before it plays.
            airPlayVideo.play(stream, atSourceTime: position, autoplay: shouldPlayWhenReady, rate: transport.rate)
            if airPlayVideo.needsNewStream(forSourceTime: position) {
                // A seek made during the commit went before this stream's
                // start (a Silo transcode), so another stream starts there.
                handleHandOff(.restartRequested(position: position))
            }
        case .resumeLucid(let position):
            keepPauseFromReceiverTry()
            onControllerEvent?(.airPlayHandOff(.resumeLucid(at: position)))
        case .resumeLucidInPlace:
            // Lucid never lost its session: it plays on where it paused, as
            // the viewer last asked, unless a hold is in place. Paused, the
            // engine's own state goes out again, since its pause was held
            // back while engaged.
            keepPauseFromReceiverTry()
            if shouldPlayWhenReady, play(origin: .automatic) {
                // Playing on.
            } else {
                emit(.state(engine.state))
                emit(.phase(engine.playbackPhase))
            }
        case .endHandOff(let reason):
            recordHandOff("end reason=\(reason.rawValue)")
            airPlayVideo.stop()
            disengageHandOff()
        case .releaseStream(let request):
            guard let stream = receiverStreams.removeValue(forKey: request) else { return }
            onControllerEvent?(.airPlayHandOff(.releaseStream(stream)))
        case .recheckOutputRoute:
            onControllerEvent?(.airPlayHandOff(.recheckOutputRoute))
        case .retryRouteCheck(let seconds):
            airPlayRetryTask?.cancel()
            airPlayRetryTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled, let self else { return }
                self.airPlayRetryTask = nil
                self.onControllerEvent?(.airPlayHandOff(.retryRouteCheck))
            }
        case .armRestartDeadline(let request):
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: AirPlayVideoHandOff.prepareTimeout)
                self?.handleHandOff(.restartTimedOut(request: request))
            }
        case .restartFailed(let request):
            recordHandOff("restart_failed")
            onControllerEvent?(.airPlayHandOff(.restartFailed(request: request)))
        }
    }

    /// Lucid steps aside before the receiver session is committed: paused
    /// with the engine directly, so `shouldPlayWhenReady` keeps following
    /// the viewer for the receiver and for the reload that ends the
    /// hand-off. Its picture is hidden (leaving the plain black video area),
    /// Picture in Picture is held back, and background playback is kept on
    /// so leaving the app can't tear down the audio session the receiver's
    /// player shares.
    private func engageHandOff() {
        guard !handOffEngaged else { return }
        _ = startTransportIntent()
        handOffEngaged = true
        engine.holdAudioChanges(true)
        engine.pause()
        applyVolume()
        engine.backgroundPlaybackEnabled = true
        engine.setPictureHiddenForAirPlay(true)
        PictureInPictureCoordinator.shared.setSuppressed(true, for: engine)
    }

    private func disengageHandOff() {
        guard handOffEngaged else { return }
        handOffEngaged = false
        receiverLostToReset = false
        engine.holdAudioChanges(false)
        receiverStreams.removeAll()
        applyVolume()
        syncBackgroundPlaybackSetting()
        engine.setPictureHiddenForAirPlay(false)
        PictureInPictureCoordinator.shared.setSuppressed(false, for: engine)
    }

    #if DEBUG
    /// A receiver route is being tried and nothing has been handed over yet.
    func debugTryAirPlayReceiver() {
        _ = handOffPolicy.handle(.airPlayRouteAppeared(route: "test"))
    }

    func debugEndAirPlayReceiverTry() { handleHandOff(.probeTimedOut) }

    /// The stream was ready and Lucid gave way, then the server refused it.
    func debugRefuseAirPlayReceiverStream(at position: Double) {
        _ = handOffPolicy.handle(.probeExternalActive)
        _ = handOffPolicy.handle(.streamReady(request: 1, position: position))
        engageHandOff()
        handleHandOff(.commitFinished(request: 1, result: .refused))
    }

    func debugAirPlayVideoSignal(_ signal: AirPlayVideoHandOff.Signal) {
        airPlayVideoSignal(signal)
    }

    func debugSetAirPlayReceiverStatus(_ status: AVPlayer.TimeControlStatus?) {
        airPlayVideo.debugReceiverStatus = status
    }
    #endif

    private func airPlayVideoSignal(_ signal: AirPlayVideoHandOff.Signal) {
        guard !receiverLostToReset else { return }
        switch signal {
        case .probeExternalActive:
            handleHandOff(.probeExternalActive)
        case .probeTimedOut:
            handleHandOff(.probeTimedOut)
        case .probeFailed:
            handleHandOff(.probeFailed)
        case .prepareTimedOut:
            handleHandOff(.prepareTimedOut)
        case .playbackStarted:
            handleHandOff(.playbackStarted)
            if handOffEngaged {
                onControllerEvent?(.airPlayHandOff(.receiverStarted))
            }
        case .startTimedOut:
            handleHandOff(.startTimedOut)
        case .externalLost:
            handleHandOff(.externalLost)
        case .externalRestored:
            handleHandOff(.externalRestored)
        case .externalLostDebounced:
            handleHandOff(.externalLostDebounced(position: airPlayVideo.sourcePosition))
        case .receiverFailed:
            handleHandOff(.receiverFailed(position: airPlayVideo.sourcePosition))
        case .ended:
            guard handOffEngaged, let epoch = activeLoadEpoch else { return }
            // The receiver keeps the title paused at its end, so the normal
            // end of the item (Next Up, completion, Replay or a scrub back)
            // runs against it rather than against Lucid's retired session.
            handleHandOff(.playbackEnded)
            emit(.state(.ended), for: epoch)
            guard !load.endSent else { return }
            load.endSent = true
            emit(.ended, for: epoch)
        case .playing(let playing):
            guard handOffEngaged else { return }
            // What the receiver does doesn't change what the viewer asked
            // for: a receiver pausing as it disconnects mustn't leave Lucid
            // paused on the way back.
            emit(.state(playing ? .playing : .paused))
            emit(.phase(playing ? .playing : .paused))
        case .buffering(let buffering):
            guard handOffEngaged else { return }
            emit(.buffering(buffering))
            emit(.phase(buffering ? .rebuffering : (airPlayVideo.isPaused ? .paused : .playing)))
        case .time(let sourceSeconds):
            guard handOffEngaged, let timeline = activeSpec?.timeline else { return }
            // Unclamped, so the player's own source mapping gives exactly
            // `sourceSeconds` back, even before a re-anchored Silo
            // transport's offset.
            emit(.playerTime(sourceSeconds - timeline.timelineOffsetSeconds))
        }
    }

    /// A diagnostics breadcrumb without the stream URL or any server
    /// identity.
    private func recordHandOff(_ message: String) {
        DiagTrace.breadcrumb(.essential, category: .playback, tag: "airplay_video_handoff", message: message)
    }
    #endif
}

extension VividPlaybackController: VividPlaybackHoldMember {
    var hasPlaybackToHold: Bool { hasCommittedActiveLoad }

    var wantsPlayback: Bool { shouldPlayWhenReady }

    /// The same `pause()` as the viewer's. During an AirPlay hand-off that
    /// pauses the receiver, which is what plays the title then.
    func pauseForHold() { pause() }

    /// Counted even with no load, so a load whose engine starts later is
    /// known to be newer than this reset. The player answers the event: it
    /// owns the sources and the viewer's choices a new engine needs.
    func mediaServicesWereReset() {
        mediaServicesResets &+= 1
        invalidatedEngineEpoch = activeLoadPredatesMediaServicesReset ? activeLoadEpoch : nil
        #if os(iOS)
        receiverLostToReset = handOffEngaged
        #endif
        onControllerEvent?(.mediaServicesWereReset)
    }
}

/// Whether `play()` may rebuild a torn-down session, or must leave the load
/// in flight to finish.
///
/// It's a separate, pure rule because the danger never shows on the normal
/// path: between `beginLoad` and the end of `VividEngine.load` the
/// controller passes the background-teardown test, and restoring then calls
/// `reloadAtCurrentPosition()`, a second `load` that replaces the startup
/// still running.
enum VividPlayIntent {
    enum Action: Equatable {
        /// Nothing has committed yet; the `engine.load` in flight owns the
        /// startup and plays when it finishes.
        case ignore
        /// The session is up, so just play.
        case play
        /// A committed load was torn down in the background: rebuild it,
        /// then play.
        case restoreThenPlay
    }

    static func action(
        hasCommittedActiveLoad: Bool,
        sessionRequiresRestore: Bool
    ) -> Action {
        switch (hasCommittedActiveLoad, sessionRequiresRestore) {
        case (false, _): .ignore
        case (true, true): .restoreThenPlay
        case (true, false): .play
        }
    }
}
