// SPDX-License-Identifier: GPL-3.0-only
// Additional permission applies to Vivid's adapter only: LICENSE-APPLE-EXCEPTION.
#if os(iOS) || os(tvOS)
import AVFoundation
import AVKit
import Combine
import Libmpv
import MediaPlayer
import SwiftUI

/// Vivid's Lucid Engine adapter. It turns Vivid's load options into one
/// engine session per load and the engine's properties and events into the
/// state the player shows. Lucid owns output and audio and video timing.
@MainActor
final class VividMPVPlayer: NSObject, ObservableObject {
    // MARK: State the player shows

    let clock = PlaybackClock()
    let diagnostics = VividDiagnostics()
    let systemCaptionRequest = PassthroughSubject<SystemCaptionRequest, Never>()
    /// The id of an external subtitle file that couldn't be fetched or read
    /// for the current load. The track stays listed until its owner removes
    /// it with `removeExternalSubtitleTrack(id:)`.
    let externalSubtitleFailed = PassthroughSubject<Int, Never>()
    @Published var state: PlaybackState = .idle
    @Published var playbackPhase: PlaybackPhase = .idle
    @Published var duration: Double = 0
    @Published var isBuffering = false
    @Published var isLoadingSubtitles = false
    @Published var hasFirstFrameReadyForDisplay = false
    @Published var errorInfo: PlaybackErrorInfo?
    @Published var startupProgress: StartupProgress?
    @Published var audioTracks: [TrackInfo] = []
    @Published var subtitleTracks: [TrackInfo] = []
    @Published var mediaChapters: [MediaChapter] = []
    @Published var subtitleCues: [SubtitleCue] = []
    @Published var secondarySubtitleCues: [SubtitleCue] = []
    @Published private(set) var currentAVPlayer: AVPlayer?
    @Published private(set) var currentAVPlayerItem: AVPlayerItem?
    @Published var videoRoute: VideoRoute = .none
    @Published var softwarePiPSource: SampleBufferPiPSource?
    @Published var activeSubtitleTrackIndex: Int?
    var activeAudioTrackIndex: Int?
    var isSeeking = false
    var isSessionReady = false

    // MARK: The source as Lucid reports it

    var sourceVideoWidth: Int32 = 0
    var sourceVideoHeight: Int32 = 0
    var sourceVideoPixelAspectRatio: Double = 1
    var sourceVideoFrameRate: Double?
    var sourceVideoBitrate: Int64 = 0
    var sourceDVProfile: Int?
    var sourceVideoFormat: VideoFormat = .sdr
    var videoFormat: VideoFormat = .sdr
    /// The kind of video playing, which picks the subtitle brightness.
    @Published private(set) var subtitleVideoRange = SubtitleVideoRange.sdr

    func setSubtitleVideoRange(_ range: SubtitleVideoRange) {
        guard range != subtitleVideoRange else { return }
        subtitleVideoRange = range
        refreshSubtitleStyle()
    }

    /// The picture's size with its pixel aspect ratio applied (mpv's `dw`
    /// and `dh`), so an anamorphic video has its shown shape.
    var sourceDisplaySize: CGSize?

    // MARK: Settings the controller sets

    var backgroundPlaybackEnabled = true
    /// Whether leaving the app pauses this video: Background Playback is
    /// off and Picture in Picture isn't showing it. Read when the app is
    /// backgrounded, never before.
    var pausesWhenBackgrounded: Bool { !backgroundPlaybackEnabled && !pictureInPictureActive }
    var pictureInPictureActive = false {
        didSet { pictureInPictureDidChange() }
    }
    var deactivatesAudioSessionOnStop = false
    /// Carries out the Picture in Picture window's Play or Pause, and the
    /// pause on leaving the app with Background Playback off. The playback
    /// controller sets it, so they go through its `play()` and `pause()` like
    /// the player's own. With no handler they drive Lucid directly.
    private var windowTransportHandler: ((_ playing: Bool) -> Void)?
    func handleWindowTransport(_ handler: @escaping (_ playing: Bool) -> Void) {
        windowTransportHandler = handler
    }
    func windowTransportRequested(playing: Bool) {
        if let windowTransportHandler {
            windowTransportHandler(playing)
        } else if playing {
            play()
        } else {
            pause()
        }
    }
    var ownsVideoNowPlayingSession = false
    var volume: Float = 1 {
        didSet { core?.setProperty("volume", value: String(volumeForEngine * 100)) }
    }
    var videoGravity: AVLayerVideoGravity = .resizeAspect {
        didSet { core?.sampleBufferDisplayLayer?.videoGravity = videoGravity }
    }
    var transientRecoveryBudget: VividTransientRecoveryBudget?
    var refreshSourceHeaders: (@Sendable () async -> [String: String]?)?
    var preferLosslessAudio = false
    /// Kept across loads, as each one has a core of its own.
    private(set) var displayMatching = DisplayMatching.automatic
    /// The persistent host view, kept across loads.
    let surface = VividMPVHostView()

    // MARK: Beside other players (`VividMPVPlayer+Beside.swift`)

    /// Other players have a picture on the screen as well, as in Live's
    /// multiview. Off for everything else, and then none of this does anything.
    var isBesideOthers = false {
        didSet { if isBesideOthers != oldValue { companyChanged() } }
    }
    /// How the load that's open was opened, or the next one will be.
    var openedBesideOthers = false
    /// Silenced at the output (`setSilenced(_:)`).
    var isSilenced = false
    /// Nothing is played until the output has taken that.
    var holdsVolumeDown = false
    /// Silenced by having no output at all (`hasOneOutput`).
    var hasNoOutput = false
    /// Whether interlaced pictures are deinterlaced (`setDeinterlacing(_:)`).
    var deinterlaces = true
    /// Turned on before the file's tracks were known, which decide how.
    var deinterlacesOnceKnown = false
    /// An audio output has opened, or changed what it plays.
    var audioOutputOpened: (() -> Void)?

    #if DEBUG
    /// Simulates an audio session refusal before a core exists.
    var debugBeforeAudioActivation: (@MainActor () throws -> Void)?

    /// A read-only snapshot for tests that verify settings across loads.
    var debugAppliedSettings: (audio: VividAudioEnhancement, audioDelayMs: Int,
                               appearance: SubtitleAppearance?, subtitleDelay: Double) {
        (appliedAudioEnhancement, audioDelayMs, subtitleAppearance, subtitleDelaySeconds)
    }

    /// Puts the engine in a state with no media, for tests.
    func debugSetState(_ state: PlaybackState) { self.state = state }

    /// The subtitle style last sent to Lucid, for tests.
    var debugSubtitleStyle: [String: String] { subtitleStyleOptions }
    var debugEngineSubtitleBrightness: String { engineSubtitleBrightness }

    /// Whether stopping this player for good gives the audio session back.
    var debugOwnsAudioSession: Bool { audioSessionToken != nil && audioSessionToken == Self.audioSessionOwner }

    /// Whether Lucid itself is asked to play, apart from the controller's intent.
    var debugWantsPlay: Bool { wantsPlay }

    /// Stands in for a title that has opened, with no media.
    func debugMarkSessionReady() { isSessionReady = true }

    /// Whether the open load is treated as playing over AirPlay.
    func debugSetAirPlay(_ airPlay: Bool) { core?.airPlayPCM = airPlay }

    /// Stands in for a line from Lucid's audio output.
    func debugReceiveAudioLine(_ text: String) {
        event("log-message", data: ["prefix": "ao/avfoundation", "level": "warn", "text": text + "\n"], token: generation)
    }

    /// Whether Lucid itself has its start-up hold on, nil with no core.
    func debugEngineHoldsStart() async throws -> Bool? {
        guard let core else { return nil }
        let value: String? = try await withCheckedThrowingContinuation { continuation in
            core.getPropertyAsync("ao-avfoundation-compressed-hold") { continuation.resume(with: $0) }
        }
        return value.map { $0 == "yes" }
    }

    /// Runs what the core calls as its scene enters the background. False
    /// with no core, or one with nothing to call.
    func debugEnterBackground() -> Bool {
        guard let leave = core?.onEnterBackground else { return false }
        leave()
        return true
    }
    #endif

    // MARK: One load

    struct LoadedSource {
        let url: URL
        let options: LoadOptions
        let audioSourceStreamIndex: Int32?
    }

    var core: VividMPVCore?
    var delegateProxy: VividMPVDelegate?
    /// Bumped by every stop, so work started for an earlier load finds itself stale.
    var generation: UInt64 = 0
    var seekGeneration: UInt64 = 0
    /// The HTTP status a playlist's server refused this load with, read from
    /// Lucid's log. Only for `LoadOptions.isLiveBroadcast`.
    var broadcastRefusal: Int?
    /// The last refusal any channel had met as this load began
    /// (`LiveBroadcastRefusals`).
    var refusalsBefore = 0
    var source: LoadedSource?
    /// The source Vivid reads on Lucid's behalf for this load, if any.
    var managedSource: VividManagedStreamSource?
    var managedSourceURL: URL?
    var requestedRate: Float = 1
    /// The speed Lucid was last given, with the `audio-spdif` that goes with
    /// it: the load's, then each speed change once its writes have succeeded.
    var appliedRate: Float = 1
    /// Read from Settings at each load and changed live by
    /// `setAudioEnhancement(_:)`.
    var audioEnhancement = VividAudioEnhancement.off
    /// The enhancement Lucid was last given in full: the load's, then each
    /// live change once all its writes have succeeded.
    var appliedAudioEnhancement = VividAudioEnhancement.off
    /// A live change stopped part-way, so Lucid may hold some of its values.
    /// The next change writes all three properties instead of only the ones
    /// that differ from `appliedAudioEnhancement`.
    var audioEnhancementWritesIncomplete = false
    /// Set during an AirPlay video hand-off: nothing is written to Lucid's
    /// audio, including a change that was already queued.
    var audioChangesHeld = false
    /// The filters the linked engine has.
    var audioCapabilities = LucidAudioCapabilities.linked
    /// Read from Settings at each load and changed live by `setAudioDelay(milliseconds:)`.
    var audioDelayMs = 0
    var rateTask: Task<Void, Never>?
    var endConfirmationTask: Task<Void, Never>?
    var wantsPlay = false
    /// Play was asked for at the end of the file, or while the end was still
    /// being confirmed. mpv was seen to stay paused on the last picture then
    /// without reporting it, so a rewind drops that request.
    var playRequestedAtEnd = false
    var rawTracks: [[String: Any]] = []
    var videoTrack: [String: Any] = [:]
    /// The resume starts on the keyframe at or before the saved position.
    var keyframeResumePending = false
    var initialAudioApplied = false
    var outputChannels: Int?
    var outputAudioFormat: String?
    var videoDecoder: String?
    var audioDecoder: String?
    var cacheSnapshot: [String: Any] = [:]
    var trace: PlaybackTrialTrace?
    var sessionSampler: Task<Void, Never>?
    /// Watches for a memory warning during one load (`startCacheMemoryWatch`).
    var cacheMemoryWarningObserver: NSObjectProtocol?
    /// The packet cache's split for the title playing, reused by its reloads.
    var cacheBudgetMemo: VividDemuxerCacheBudget.Memo?
    #if VIVID_P8_TRIAL
    var audioTraceTask: Task<Void, Never>?
    #endif

    /// `avsync` changes on almost every presented frame but only feeds the
    /// statistics overlay, which formats about once a second. It's published
    /// at most four times a second, always finishing on the latest value.
    static let avSyncPublishInterval: TimeInterval = 0.25
    var pendingAvSyncGapMs: Double??
    var lastAvSyncPublishUptime: TimeInterval = 0
    var avSyncPublishTask: Task<Void, Never>?

    // MARK: Subtitles

    var secondarySubtitleID: Int?
    var externalTracks: [Int: ExternalSubtitleTrack] = [:]
    var nextExternalID = 1_000_000
    /// ASS files Lucid draws, by external track id.
    var nativeExternalFiles: [Int: URL] = [:]
    /// Picture in Picture shows only Lucid's pictures, so a text file the
    /// overlay draws is also given to Lucid, unselected, once it's chosen,
    /// and drawn by libass while Picture in Picture runs (iOS).
    var pictureInPictureFiles: [Int: URL] = [:]
    var pictureInPictureTexts: [Int: String] = [:]
    var pictureInPictureCopying: Set<Int> = []
    var externalCues: [Int: VividSubtitleCueCursor] = [:]
    /// External tracks whose cues are given as they arrive, not read from a
    /// file (a live translation).
    var liveSubtitleIDs: Set<Int> = []
    var subtitleTasks: [Int: Task<Void, Never>] = [:]

    /// What the overlay was last given, so a clock tick that changes no cue
    /// publishes nothing.
    struct CuePublication: Equatable {
        let trackID: Int?
        let offsets: [Int]
        static let empty = CuePublication(trackID: nil, offsets: [])
    }

    var primaryCuePublication = CuePublication.empty
    var secondaryCuePublication = CuePublication.empty
    var subtitleDelaySeconds: Double = 0
    /// The secondary track keeps its own delay, so an OpenSubtitles file's
    /// offset on the main subtitle doesn't shift the other one.
    var secondarySubtitleDelaySeconds: Double = 0
    /// The style last sent to Lucid, so a layout pass that changes nothing
    /// sends nothing.
    var subtitleAppearance: SubtitleAppearance?
    var subtitleGeometry: LucidSubtitleStyle.Geometry?
    var subtitleStyleOptions: [String: String] = [:]
    /// The brightness this load's core has. A new core starts at 100.
    var engineSubtitleBrightness = "100"

    /// Gives a slow AirPlay start more time, until it ends or a seek needs
    /// the engine's own timing back.
    var airPlayStartHold: Task<Void, Never>?
    /// How long that lasts. With the engine's own second after it, audio has
    /// about four seconds to start once the recovery seek has run.
    static let airPlayStartHoldSeconds: Double = 3

    // MARK: The shared audio session

    /// The load that activated the session most recently, across every player.
    static var audioSessionOwner: UUID?
    var audioSessionToken: UUID?
    /// Entered for each retired core until its disposal completes.
    static let audioTeardown = DispatchGroup()
    /// The same for this player's own.
    let ownTeardown = DispatchGroup()

    // MARK: Derived state

    var nativePlayerLayer: AVPlayerLayer? { nil }
    var videoNowPlayingSession: MPNowPlayingSession? { nil }
    var isSubtitleActive: Bool { activeSubtitleTrackIndex != nil }
    var isSecondarySubtitleActive: Bool { secondarySubtitleID != nil }
    var nativeSubtitleTracks: [TrackInfo] { subtitleTracks.filter { !$0.isExternal } }
    var currentTime: Double { clock.currentTime }
    var activeVideoFormat: VideoFormat { videoFormat }
    var activeVideoDecoder: String? { videoDecoder }
    var activeAudioDecoder: String? { audioDecoder }
    var readAheadAvailableSeconds: Double? { diagnostics.liveTelemetry?.forwardBufferSeconds }
    var liveTelemetry: LiveTelemetry? { diagnostics.liveTelemetry }

    /// Lucid outputs profile 8.1 for profile 7.
    var activeDolbyProfileLabel: String? {
        guard videoFormat == .dolbyVision, let profile = sourceDVProfile else { return nil }
        if profile == 7 { return "DV Profile 8.1" }
        let compatibility = videoTrack["dolby-vision-compatibility-id"] as? Int64
        return "DV Profile \(profile)" + (compatibility.map { ".\($0)" } ?? "")
    }

    var activeAudioOutputFormat: String? {
        guard isSessionReady, !audioTracks.isEmpty else { return nil }
        // Output parameters tell the compressed carrier from decoded PCM.
        guard outputAudioFormat?.contains("spdif") == true else {
            guard let count = outputChannels else { return "Not reported" }
            return "PCM " + (Self.channelLayouts[count] ?? "\(count) ch")
        }
        let codec: String
        switch outputAudioFormat {
        case "spdif-eac3": codec = "E-AC-3"
        case "spdif-ac3": codec = "AC-3"
        default: return "Compressed audio"
        }
        // IEC carrier channels don't describe the compressed audio's layout.
        let track = audioTracks.first { $0.id == activeAudioTrackIndex }
        let layout = track.flatMap { Self.channelLayouts[$0.channels] }
        var atmos = ""
        if #available(iOS 26.0, tvOS 26.0, *), AVAudioSession.sharedInstance().renderingMode == .dolbyAtmos {
            atmos = " Atmos"
        }
        return codec + atmos + (layout.map { " " + $0 } ?? "")
    }

    var softwareDisplaySize: CGSize? {
        guard sourceVideoWidth > 0 else { return nil }
        return sourceDisplaySize ?? CGSize(width: Int(sourceVideoWidth), height: Int(sourceVideoHeight))
    }

    private static let channelLayouts = [1: "1.0", 2: "2.0", 6: "5.1", 8: "7.1"]

    static var appleRenderingMode: Int {
        if #available(iOS 26.0, tvOS 26.0, *) { return AVAudioSession.sharedInstance().renderingMode.rawValue }
        return 0
    }

    private func pictureInPictureDidChange() {
        core?.isPipActive = pictureInPictureActive
        report?.setPictureInPicture(pictureInPictureActive)
        core?.setPipSubtitleCompositing(pictureInPictureActive)
        core?.externalDisplayDidChange()
        core?.updateFrame()
        refreshSubtitleGeometry()
        // A chosen text file switches between the overlay and Lucid's copy.
        guard !pictureInPictureFiles.isEmpty else { return }
        if let id = activeSubtitleTrackIndex, pictureInPictureFiles[id] != nil { selectSubtitleTrack(index: id) }
        if let id = secondarySubtitleID, pictureInPictureFiles[id] != nil { selectSecondarySubtitleTrack(index: id) }
    }
}

// MARK: - Display matching

extension VividMPVPlayer {
    /// When Apple TV follows a title's frame rate and range.
    enum DisplayMatching {
        /// As the title opens and whenever it changes: every full-screen player.
        case automatic
        /// Not yet: the picture is still a small one in a page.
        case deferred
    }

    /// Changing to `automatic` during playback matches the title that's
    /// playing, with no reload and no seek. The mode it's already in is left
    /// alone. Does nothing on iPhone and iPad.
    /// `fromNextTitle` leaves the title that's going as it is, when another
    /// has been chosen and is still being fetched.
    func setDisplayMatching(_ matching: DisplayMatching, fromNextTitle: Bool = false) {
        displayMatching = matching
        #if os(tvOS)
        if !fromNextTitle { core?.setDisplayMatchingDeferred(matching == .deferred) }
        #endif
    }

    var hasCore: Bool { core != nil }

    /// Takes the TV out of the mode a stopped title left it in.
    func releaseDisplayMode(in window: UIWindow) {
        #if os(tvOS)
        VividPlayerDisplayCriteria.clear(in: window)
        #endif
    }

    #if os(tvOS)
    /// Puts matching off and returns the TV to `rate`, keeping the range a
    /// title set. Returns whether the TV was asked for anything.
    func returnRefreshRate(to rate: Double) -> Bool {
        setDisplayMatching(.deferred)
        return VividPlayerDisplayCriteria.returnRefreshRate(to: rate, window: surface.window)
    }
    #endif
}

// MARK: - The load's core

/// The bridge's core with the options one load starts with. It restates the
/// core's `@unchecked Sendable`: the adapter sets these options on main,
/// once, before `initialize`. After that the core reads them on main, and
/// reads `plannedAudio` on the event queue too.
/// `managedStreamsRegistered` is written inside `initialize`, on main.
final class VividMPVCore: VividPlayerCore, @unchecked Sendable {
    var headers: [String: String] = [:]
    var reconnectsDroppedConnections = true
    var followsRedirects = true
    var readsStoredFile = false
    var registersManagedStreams = false
    private(set) var managedStreamsRegistered = false
    var startPosition: Double = 0
    var autoplay = true
    var audioOnly = false
    var initialRate: Float = 1
    var initialVolume: Float = 1
    var audioEnhancement = VividAudioEnhancement.off
    var audioCapabilities = LucidAudioCapabilities.linked
    var audioDelayMs = 0
    var audioLanguages: [String] = []
    var plannedAudio: (streamIndex: Int32?, ordinal: Int?) = (nil, nil)
    var airPlayPCM = false
    /// Two channels and nothing passed through, for a sound beside others. It
    /// keeps one output, which a mute stays on.
    var soundStaysStereo = false
    /// The sound is decoded, keeps the picture's time and goes nowhere.
    var hasNoOutput = false
    var cacheBudget = VividDemuxerCacheBudget.floor
    /// Empty for everything but a playlist's channel.
    var broadcastOptions: [LiveBroadcastEngine.Option] = []

    override var selectsAudioWhilePreloading: Bool {
        plannedAudio.streamIndex != nil || plannedAudio.ordinal != nil
    }

    override func preloadedAudioTrackID(tracks: [[String: Any]]) -> Int64? {
        VividMPVPlayer.plannedAudioTrackID(in: tracks, streamIndex: plannedAudio.streamIndex,
                                           ordinal: plannedAudio.ordinal)
    }

    /// The options every load sets, each reported by name if Lucid refuses it.
    private var loadOptions: [(name: String, value: String)] {
        [("ao", hasNoOutput ? VividMPVPlayer.noOutput : VividMPVPlayer.output),
         ("audio-spdif", soundStaysStereo ? "" : VividMPVAudio.spdifCodecs(rate: initialRate, enhancement: audioEnhancement)),
         ("ao-avfoundation-manage-audio-session", "no"),
         ("audio-exclusive", "yes"),
         ("audio-channels", soundStaysStereo ? "stereo" : airPlayPCM ? "7.1,5.1,stereo" : "auto-safe"),
         ("audio-delay", VividMPVAudio.audioDelay(milliseconds: audioDelayMs)),
         ("config", "no"),
         ("load-scripts", "no"),
         ("input-default-bindings", "no"),
         ("input-vo-keyboard", "no"),
         ("osd-level", "0"),
         ("pause", autoplay ? "no" : "yes"),
         ("start", String(startPosition)),
         ("speed", String(initialRate)),
         // A resume starts on the keyframe at or before the saved position.
         // An exact resume first downloads and decodes everything from that
         // keyframe up to the position, about 5 MB for a 4K remux, before the
         // first picture. Vivid's own seeks ask for exact positions.
         ("hr-seek", startPosition > 0 ? "no" : "default"),
         ("volume", String(initialVolume * 100)),
         ("sid", "no"),
         ("secondary-sid", "no"),
         ("cache", "yes"),
         ("demuxer-max-bytes", String(cacheBudget.forwardBytes)),
         ("demuxer-max-back-bytes", String(cacheBudget.backBytes)),
         ("alang", audioLanguages.joined(separator: ",")),
         ("terminal", "no")]
    }

    override func configurePlatformMpvOptions(mpv: OpaquePointer) {
        for option in loadOptions {
            let status = mpv_set_option_string(mpv, option.name, option.value)
            // An engine built with -Dcplugins=disabled, as well as without Lua
            // and JavaScript, has no script options at all, so nothing to refuse.
            if option.name == "load-scripts", status == MPV_ERROR_OPTION_NOT_FOUND.rawValue { continue }
            checkError(status, option: option.name)
        }
        for (name, value) in VividMPVAudio.enhancementOptions(audioEnhancement, capabilities: audioCapabilities) {
            checkError(mpv_set_option_string(mpv, name, value), option: name)
        }
        // Checks HTTPS certificates when the linked FFmpeg uses Secure Transport.
        // An FFmpeg built with OpenSSL has no trust store on Apple platforms.
        checkError(LucidTLS.apply(to: mpv), option: "tls-verify")
        #if os(tvOS)
        // Reads at most a minute ahead. This doesn't cap memory: mpv lends the
        // back buffer whatever forward space is unused, so when a minute of the
        // stream is smaller than the forward limit, the rest of the budget
        // keeps what was just played, for skipping back.
        checkError(mpv_set_option_string(mpv, "cache-secs", "60"))
        if airPlayPCM {
            checkError(mpv_set_option_string(mpv, "ao-avfoundation-max-lookahead", "4"))
            // AVPlayer's clock stays parked at AirPlay startup until the driver's
            // seek-to-start recovery. Video stays anchored to the parked clock,
            // so it waits for the audio.
            checkError(mpv_set_option_string(mpv, "ao-avfoundation-compressed-anchor-start", "yes"))
            // That recovery is what starts AirPlay's clock, so it runs after one
            // second rather than two. Seeks and resumes engage in about 0.6 s
            // without it, so they still don't trigger it.
            checkError(mpv_set_option_string(mpv, "ao-avfoundation-compressed-start-grace", "1"))
            // A title's first start never engages without that recovery, so it
            // runs as soon as AVPlayer's item is ready rather than after the
            // full second. Later seeks and resumes keep the one-second grace.
            checkError(mpv_set_option_string(mpv, "ao-avfoundation-compressed-first-start-grace", "0.25"))
            // After a pause AirPlay's clock can stay on the paused playhead for
            // most of a second. mpv is anchored to it, as at startup, so video
            // waits for the audio instead of running ahead and stopping to resync.
            checkError(mpv_set_option_string(mpv, "ao-avfoundation-compressed-anchor-resume", "yes"))
            // Starts with 1.25 s of audio queued instead of two. While the
            // stream is still ramping up, the extra audio can take over a
            // second to arrive, and the picture holds until it does. It stays
            // above the driver's one-second priming reserve: at exactly one
            // second, the driver's next read can come up short and mpv
            // rebuffers straight after starting.
            checkError(mpv_set_option_string(mpv, "ao-avfoundation-compressed-buffer", "1.25"))
        }
        #endif
        if audioOnly { checkError(mpv_set_option_string(mpv, "vid", "no")) }
        VividMPVHeaders.apply(headers, to: mpv)
        for option in VividMPVNetwork.options(storedFile: readsStoredFile, reconnects: reconnectsDroppedConnections, redirects: followsRedirects) {
            checkError(mpv_set_option_string(mpv, option.name, option.value), option: option.name)
        }
        if registersManagedStreams { managedStreamsRegistered = VividManagedStreamProtocol.register(on: mpv) }
        for option in broadcastOptions {
            checkError(mpv_set_option_string(mpv, option.name, option.value), option: option.name)
        }
    }
}

/// How Lucid's own HTTP reader rides out a dropped connection: Emby,
/// Jellyfin, plain HTTP and server HLS. Silo's managed reader
/// (`vividstream://`) and downloads don't use it.
enum VividMPVNetwork {
    /// How long a connect or a read of a stored file may stall before it
    /// counts as failed. mpv's own default is a minute, which left a
    /// connection that died silently, such as Wi-Fi handing over to
    /// cellular, frozen for that long. A stored file is served straight
    /// from disk, so its bytes never wait on a transcoder.
    ///
    /// Server streams (HLS, Silo's progressive remux) keep mpv's minute:
    /// a transcoder can take a long time to produce a segment after a start
    /// or seek, and FFmpeg's HLS demuxer skips a segment whose open times
    /// out rather than failing, so a shorter limit would skip slow segments.
    static let storedFileTimeoutSeconds = 30
    /// The longest wait between FFmpeg's reconnect attempts. It retries
    /// straight away and then after 1, 3 and 7 seconds, about 11 seconds of
    /// waiting, plus each attempt's own connect time, which on a path that
    /// drops packets silently can reach the timeout.
    static let reconnectDelayMaxSeconds = 7

    /// `reconnect` resumes a response of known length at the first byte not
    /// yet read, with a ranged request. mpv's file reader already sets these
    /// two values for every file it opens; FFmpeg's HLS demuxer opens server
    /// HLS itself without them, and `stream-lavf-o` reaches it, so this
    /// brings the playlist and its kept-alive segment connections in line.
    /// FFmpeg never applies it to a piped stream (`reconnect_streamed` stays
    /// off), because that would restart it from its first byte. Connect
    /// failures and HTTP errors aren't retried here
    /// (`reconnect_on_network_error` and `reconnect_on_http_error` stay off),
    /// so a source that can't be opened still fails at once.
    ///
    /// `max_redirects` is FFmpeg's own, at none where `redirects` is off: a
    /// redirect then fails the load before anything is asked of the new
    /// address.
    static func options(storedFile: Bool, reconnects: Bool, redirects: Bool = true) -> [(name: String, value: String)] {
        var options: [(name: String, value: String)] = []
        if storedFile {
            options.append((name: "network-timeout", value: String(storedFileTimeoutSeconds)))
        }
        let network = (reconnects ? ["reconnect=1", "reconnect_delay_max=\(reconnectDelayMaxSeconds)"] : []) + (redirects ? [] : ["max_redirects=0"])
        if !network.isEmpty { options.append((name: "stream-lavf-o", value: network.joined(separator: ","))) }
        return options
    }
}

enum VividMPVHeaders {
    /// Sets the headers as a typed string list, so commas in header values
    /// are never read as separators.
    static func apply(_ headers: [String: String], to mpv: OpaquePointer) {
        var strings = headers.sorted { $0.key < $1.key }.map { strdup("\($0.key): \($0.value)") }
        defer { for string in strings { free(string) } }
        strings.withUnsafeMutableBufferPointer { buffer in
            var list = mpv_node_list(num: Int32(buffer.count), values: nil, keys: nil)
            var nodes = buffer.map { pointer -> mpv_node in
                var node = mpv_node()
                node.format = MPV_FORMAT_STRING
                node.u.string = pointer
                return node
            }
            nodes.withUnsafeMutableBufferPointer { values in
                list.values = values.baseAddress
                withUnsafeMutablePointer(to: &list) { listPointer in
                    var node = mpv_node()
                    node.format = MPV_FORMAT_NODE_ARRAY
                    node.u.list = listPointer
                    _ = mpv_set_option(mpv, "http-header-fields", MPV_FORMAT_NODE, &node)
                }
            }
        }
    }
}

/// Volume Boost, Enhanced Dialogue, Night Mode and Audio Delay as Lucid options.
enum VividMPVAudio {
    /// The codecs Lucid may pass through compressed: AC-3 and E-AC-3 at 1x,
    /// unless an enhancement is on. mpv's gain and filters leave a bitstream
    /// untouched, so those tracks are then decoded and Dolby Atmos plays as
    /// its surround bed.
    static func spdifCodecs(rate: Float, enhancement: VividAudioEnhancement) -> String {
        rate == 1 && !enhancement.isActive ? "ac3,eac3" : ""
    }

    /// Set only while an enhancement is on, so the default options are unchanged.
    static func enhancementOptions(_ enhancement: VividAudioEnhancement,
                                   capabilities: LucidAudioCapabilities) -> [(String, String)] {
        var options: [(String, String)] = []
        let gain = volumeGain(enhancement, capabilities: capabilities)
        if gain != defaultVolumeGain { options.append(("volume-gain", gain)) }
        let filters = filterChain(enhancement, capabilities: capabilities)
        if !filters.isEmpty { options.append(("af", filters)) }
        return options
    }

    /// mpv's `volume-gain` when nothing boosts through it.
    static let defaultVolumeGain = "0.00"

    /// Volume Boost as mpv's gain in decibels, applied to decoded audio after
    /// the filters. mpv's `volume` is cubic, so the boost can't use it. 200%
    /// is +6.02 dB, inside mpv's default 12 dB limit.
    ///
    /// Nothing after that gain can catch a peak it pushes over full scale.
    /// An engine with a limiter boosts inside the filter graph instead
    /// (``filterChain(_:capabilities:)``), and this gain stays at zero.
    static func volumeGain(_ enhancement: VividAudioEnhancement, capabilities: LucidAudioCapabilities) -> String {
        guard enhancement.boostPercent > 100, !capabilities.limiter else { return defaultVolumeGain }
        return String(format: "%.2f", enhancement.boostDecibels)
    }

    /// mpv's `af` for these enhancements: one `lavfi` graph, or nothing.
    /// The stages run in this order, each only when the engine has its
    /// filter:
    /// 1. Enhanced Dialogue (`firequalizer`), while it's on; it never adds
    ///    gain.
    /// 2. Night Mode (`acompressor`), while it's on.
    /// 3. The peak limiter (`alimiter`), while Volume Boost is on, which it
    ///    applies, or Night Mode is on, after its make-up gain. It runs last,
    ///    so nothing after it can push a peak back over full scale.
    ///
    /// Every stage takes any channel layout and keeps the channel count, and
    /// the compressor and limiter turn every channel down together, so a
    /// surround mix keeps its balance. A stage whose filter the engine lacks
    /// is left out: mpv disables a whole graph that names a missing filter.
    static func filterChain(_ enhancement: VividAudioEnhancement, capabilities: LucidAudioCapabilities) -> String {
        let compresses = enhancement.nightMode && capabilities.compressor
        let boostsInGraph = enhancement.boostPercent > 100 && capabilities.limiter
        // The compressor's make-up gain needs the limiter behind it: the
        // start of a loud sound passes before the compressor reacts.
        let makeUp = compresses && capabilities.limiter
        var stages: [String] = []
        if enhancement.enhancedDialogue { stages.append(dialogueStage) }
        if compresses { stages.append(nightModeStage(makeUp: makeUp ? nightModeMakeUp : 1)) }
        if boostsInGraph || makeUp {
            stages.append(limiterStage(gain: boostsInGraph ? Double(enhancement.boostPercent) / 100 : 1))
        }
        return stages.isEmpty ? "" : "lavfi=[" + stages.joined(separator: ",") + "]"
    }

    /// Enhanced Dialogue as one FIR equaliser. It handles every channel
    /// layout and never adds gain, so it can't push a peak over full scale:
    /// - With a centre channel (3.0 and up, in native order), the centre
    ///   keeps its level and every other channel drops 6 dB. `chid` 2 is
    ///   FFmpeg's front centre, and bit 2 of `chlayout` is its mask bit.
    /// - Otherwise (mono, stereo, quad and the rest), the 1.5 to 4 kHz speech
    ///   band keeps its level, bass below 120 Hz drops 8 dB and the rest
    ///   drops 2 to 3 dB.
    ///
    /// It runs before the mix-down to the route, so a stereo route still
    /// hears the louder centre. Zero-phase mode moves the timestamps back by
    /// the filter's 10 ms delay, which keeps the audio in sync.
    static let dialogueStage = "firequalizer=multi=on:zero_phase=on"
        + ":gain_entry='entry(0,-8);entry(120,-8);entry(300,-3);entry(1000,-2);"
        + "entry(1500,0);entry(4000,0);entry(6000,-3);entry(24000,-3)'"
        + ":gain='if(gte(chs,3)*mod(floor(chlayout/4),2),if(eq(chid,2),0,-6),gain_interpolate(f))'"

    /// Enhanced Dialogue alone, as mpv's `af`.
    static let dialogueFilter = "lavfi=[" + dialogueStage + "]"

    /// The gain Night Mode adds after compressing, so quiet sound comes up: +6 dB.
    static let nightModeMakeUp = 2.0

    /// Night Mode as FFmpeg's compressor. Sound above -20 dBFS (RMS, on the
    /// loudest channel) rises a quarter as fast, so a full-scale explosion
    /// drops about 15 dB against quiet speech. It reacts in 10 ms, lets go
    /// over 300 ms and looks at nothing ahead of time, so it adds no delay,
    /// unlike `loudnorm`, whose analysis window holds audio back for seconds.
    static func nightModeStage(makeUp: Double) -> String {
        "acompressor=threshold=0.1:ratio=4:attack=10:release=300:knee=2.8"
            + ":link=maximum:detection=rms:makeup=" + String(format: "%.2f", makeUp)
    }

    /// The highest sample the limiter lets through: -0.45 dBFS.
    static let limiterCeiling = 0.95

    /// Volume Boost inside the graph, with FFmpeg's look-ahead limiter. The
    /// limiter applies the boost itself (`level_in`), then holds peaks to the
    /// ceiling, so a boosted loud moment is turned down smoothly rather than
    /// clipped. `level=0` stops it raising the result back to full scale, and
    /// `latency=1` takes its 5 ms look-ahead back off the timestamps.
    static func limiterStage(gain: Double) -> String {
        "alimiter=level_in=" + String(format: "%.4f", gain)
            + ":limit=" + String(limiterCeiling) + ":attack=5:release=50:level=0:latency=1"
    }

    /// One property a live enhancement change sets, in order.
    struct LiveChange: Equatable {
        var name: String
        var value: String
        /// Seek in place just before setting it, because it replaces the
        /// audio output (compressed for PCM, or back).
        var seeksInPlace = false
    }

    /// The properties to set, in order, to move running playback from one
    /// enhancement to another. Only what differs is set, so changing the
    /// boost level while boosted, or anything on a track that is already
    /// decoded, swaps no output and seeks nothing.
    ///
    /// Passthrough ends before a filter or gain is set and starts again only
    /// after they are cleared, because neither can work on a bitstream. That
    /// swap seeks in place on an AC-3 or E-AC-3 track, as a speed change does.
    ///
    /// `rewritingAll` writes all three whatever `old` is, in the same order:
    /// after a change that stopped part-way, Lucid may hold values `old`
    /// doesn't describe.
    static func liveChanges(from old: VividAudioEnhancement, to new: VividAudioEnhancement, rate: Float,
                            passesThroughCodec: Bool, capabilities: LucidAudioCapabilities,
                            rewritingAll: Bool = false) -> [LiveChange] {
        // A setting the engine can't apply changes nothing, passthrough included.
        let old = old.supported(by: capabilities)
        let new = new.supported(by: capabilities)
        var decoded: [LiveChange] = []
        let filters = filterChain(new, capabilities: capabilities)
        if rewritingAll || filters != filterChain(old, capabilities: capabilities) {
            decoded.append(LiveChange(name: "af", value: filters))
        }
        let gain = volumeGain(new, capabilities: capabilities)
        if rewritingAll || gain != volumeGain(old, capabilities: capabilities) {
            decoded.append(LiveChange(name: "volume-gain", value: gain))
        }
        let spdif = spdifCodecs(rate: rate, enhancement: new)
        guard rewritingAll || spdif != spdifCodecs(rate: rate, enhancement: old) else { return decoded }
        let output = LiveChange(name: "audio-spdif", value: spdif, seeksInPlace: passesThroughCodec)
        return spdif.isEmpty ? [output] + decoded : decoded + [output]
    }

    /// mpv's `audio-delay` in seconds: above zero the sound plays later than
    /// the picture. mpv doesn't check the range, so it's bounded here.
    static func audioDelay(milliseconds: Int) -> String {
        String(format: "%.3f", Double(VividAudioDelay.snapped(milliseconds)) / 1000)
    }
}

// MARK: - Delivery and surface

/// Passes the core's deliveries to the adapter through a main-actor task,
/// tagged with the load they belong to, so a stopped load's arrive stale.
///
/// `@unchecked Sendable`: `owner` is set once in `init` and never changes.
/// It stays `weak var` because CI's Swift 6.2 doesn't have `weak let`.
final class VividMPVDelegate: VividPlayerCoreDelegate, @unchecked Sendable {
    weak var owner: VividMPVPlayer?
    let generation: UInt64

    init(owner: VividMPVPlayer, generation: UInt64) {
        self.owner = owner
        self.generation = generation
    }

    func onPropertyChange(name: String, value: Any?, sourceId: Int64?) {
        // Unchecked: the core's values are plain data nothing changes later.
        nonisolated(unsafe) let value = value
        Task { @MainActor [weak self] in
            guard let self else { return }
            owner?.property(name, value: value, token: generation)
        }
    }

    func onEvent(name: String, data: [String: Any]?) {
        // Unchecked: the core's payloads are plain data nothing changes later.
        nonisolated(unsafe) let data = data
        Task { @MainActor [weak self] in
            guard let self else { return }
            owner?.event(name, data: data, token: generation)
        }
    }
}

typealias VividEngine = VividMPVPlayer
typealias VividPlayerSurface = VividMPVSurface
#endif
