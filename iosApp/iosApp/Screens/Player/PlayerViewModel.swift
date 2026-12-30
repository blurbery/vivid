import AVFoundation
import Combine
import CoreGraphics
import Foundation
import OSLog
import SwiftUI
#if os(iOS) || os(tvOS)
import UIKit
#endif

/// The player's state, shared by the iPhone, iPad and Apple TV player screens.
///
/// This file holds the stored state, `init` and teardown. Behaviour lives in
/// the `PlayerViewModel+<Area>.swift` extensions beside it: loading
/// (`+SessionLoad`, `+VividLoad`), engine events (`+EngineEvents`), recovery
/// (`+Recovery`), the end of an item (`+PlaybackEnd`), progress
/// (`+Progress`), and the controls, tracks, Next Up and other areas.
@MainActor
@Observable
class PlayerViewModel {
    static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.vivid.app",
        category: "Player"
    )

    // MARK: Engine and load epochs

    @ObservationIgnored
    var vividPlaybackController: VividPlaybackController!
    /// The load whose events the player accepts. Cleared the moment a new
    /// load starts, so nothing late from the outgoing item lands on it.
    @ObservationIgnored
    var activeVividLoadEpoch: VividPlaybackController.LoadEpoch? {
        didSet {
            if openedSource?.epoch != activeVividLoadEpoch { openedSource = nil }
        }
    }
    /// The epoch whose `finishLoad` has returned, so its engine startup ran to
    /// completion and its decode route is settled.
    ///
    /// The engine publishes its track inventory during startup, several
    /// steps before it puts the source on a backend. Applying a deferred
    /// track pick then makes the engine rebuild its pipeline against a route
    /// it hasn't chosen yet: on a software-decoded source (VC-1, AV1) the
    /// rebuild lands on the native path, which refuses the codec, kills the
    /// load and leaves a spinner. Nothing that drives the engine off a
    /// pending selection may run before this is set for the current epoch.
    @ObservationIgnored
    var establishedVividLoadEpoch: VividPlaybackController.LoadEpoch?
    /// The epoch whose Silo plan transition has committed.
    @ObservationIgnored
    var committedProtocolV3LoadEpoch: VividPlaybackController.LoadEpoch?
    /// A first frame seen before its Silo plan committed, reported once it does.
    @ObservationIgnored
    var pendingProtocolV3FirstFrameEpoch: VividPlaybackController.LoadEpoch?
    /// The latest seek reanchor asked for while a replan was running.
    @ObservationIgnored
    var pendingProtocolV3SeekReanchorPosition: Double?
    /// The load that has already been asked to make that seek itself, so only
    /// a later one repeats it. Nil while it waits for a server or an engine.
    @ObservationIgnored
    var pendingSeekMadeOnEpoch: VividPlaybackController.LoadEpoch?
    /// The load epoch whose startup milestone has run. Video loads reach it
    /// on the first frame; audio-only loads have no picture and reach it when
    /// the audio route starts playing. Both go through one latch per epoch,
    /// so a load can never take the milestone twice.
    @ObservationIgnored
    var startedVividLoadEpoch: VividPlaybackController.LoadEpoch?
    /// Next Up and On Deck for the current item are fetched at its startup
    /// milestone, not while the stream is still opening.
    @ObservationIgnored
    var nextUpPrefetchPending = false
    /// Finds the downloaded episode after the one playing offline. Tests
    /// replace it so no download store is read.
    @ObservationIgnored
    var offlineNextUpLookup: @MainActor (OfflineNextUp.Current) -> DownloadRecord? = { current in
        DownloadManager.shared.offlineNextUp(after: current)
    }
    /// Whether a download beside that episode has no number, which makes a
    /// gap uncertain.
    @ObservationIgnored
    var offlineUnnumberedLookup: @MainActor (OfflineNextUp.Current) -> Bool = { current in
        DownloadManager.shared.hasUnnumberedEpisode(besides: current)
    }
    /// The requests that find the next episode while streaming. Tests replace
    /// them so no server is reached.
    @ObservationIgnored
    var nextUpRequests = PlayerNextUpRequests()
    /// The downloaded copies that can stand in when the server is away.
    /// Tests replace them so no download store or server is read.
    @ObservationIgnored
    var downloadedCopies = DownloadedCopies.live
    /// Whether a downloaded item was finished on this device.
    @ObservationIgnored
    var offlineWatchedLookup: @MainActor (String) -> Bool = { contentId in
        DownloadManager.shared.savedProgress(for: contentId)?.completed == true
    }
    /// A track change the viewer made while a replan was already running.
    /// Sent once that replan settles, so the selection the UI already shows
    /// is applied by the server. The position is read when it's sent, since
    /// playback moved on meanwhile.
    @ObservationIgnored
    var pendingProtocolV3TrackChange: QueuedProtocolV3TrackChange?
    @ObservationIgnored
    var scrubPreviewProvider: VividScrubPreviewProvider!
    /// "What's this song?" for the item playing. Observed on its own.
    @ObservationIgnored
    let songIdentification = SongIdentificationModel()
    @MainActor var vividEngine: VividEngine { vividPlaybackController.engine }
    var hasActiveVividSession: Bool {
        vividPlaybackController.activeSpec != nil
    }

    /// Tears the engine load down. The scrub preview reader shares its
    /// lifetime, and the returned task finishes once that reader has shut
    /// down, for callers that own the final teardown. A replacement keeps the
    /// engine's display and audio hand-off and this item's OpenSubtitles files.
    @discardableResult
    func disposeVividPlayback(forReplacement: Bool = false) -> Task<Void, Never>? {
        // A replacement may be the same file again (a quality change, or a
        // seek that reloads), which keeps its preview sheets.
        let previewShutdown = scrubPreviewProvider.endSession(keepingSheets: forReplacement)
        // A song found belongs to the load that played it.
        songIdentification.reset()
        isLoadingSubtitles = false
        activeVividLoadEpoch = nil
        establishedVividLoadEpoch = nil
        committedProtocolV3LoadEpoch = nil
        pendingProtocolV3FirstFrameEpoch = nil
        pendingProtocolV3SeekReanchorPosition = nil
        pendingProtocolV3TrackChange = nil
        if forReplacement {
            vividPlaybackController.prepareForReplacement()
        } else {
            // A title that ends for good in Live's preview is followed by
            // another, so the TV keeps its mode until Live itself ends.
            vividPlaybackController.dispose(keepingDisplayMode: programme?.isPreview == true && !isDisposed)
        }
        #if os(iOS) || os(tvOS)
        if !forReplacement { removeOpenSubtitleFiles(openSubtitleFiles.clear()) }
        #endif
        // A translation's live track belongs to this file's loads.
        if !forReplacement { endSiloTranslation(updatingTracks: false) }
        return previewShutdown
    }

    // MARK: Playback state

    var isPlaying = false
    var currentTime: Double = 0 {
        didSet {
            guard currentTime != oldValue else { return }
            refreshSkipWindow()
            refreshCurrentChapter()
        }
    }
    var duration: Double = 0 {
        didSet {
            if duration != oldValue { applyLoadedIntroDBSegments() }
        }
    }
    var title: String = ""
    var isLoading = true
    var isBuffering = false
    var isLoadingSubtitles = false
    /// Fill progress (0 to 100) towards the point buffering resumes; nil when
    /// not buffering or when the engine doesn't report it.
    var bufferingProgress: Double?
    var error: String?
    var showControls = false {
        didSet {
            #if os(iOS)
            // The player shows the controls itself when a video ends, and
            // Next Up hides them straight away. That isn't the viewer's
            // doing, so it isn't recorded.
            let cause = pendingControlsCause ?? .other
            if showControls != oldValue, cause != .playbackEnded {
                PlaybackSessionRecorder.shared.controlsChanged(visible: showControls, cause: cause.rawValue)
            }
            if showControls && !oldValue {
                controlsAppearedAt = ProcessInfo.processInfo.systemUptime
            }
            #endif
            pendingControlsCause = nil
        }
    }
    /// What is about to change `showControls`, for the Latest Playback
    /// report. Set only by `setControlsVisible` and cleared on every set.
    @ObservationIgnored var pendingControlsCause: PlayerControlsCause?
    #if os(iOS)
    /// System uptime when the controls last went from hidden to visible.
    /// Presses while they're already up don't move it.
    @ObservationIgnored var controlsAppearedAt: TimeInterval?
    var shouldShowMobilePlayerChrome: Bool {
        // Loading and Next Up must not reveal the player chrome on their own.
        // Close and rotation follow the same tap and auto-hide state as the
        // transport.
        showControls
    }
    #endif
    var activeNotice: PlayerNotice?
    var incomingHandoff: IncomingHandoff?
    @ObservationIgnored var handoffSourceID: String?
    @ObservationIgnored var handoffDrain: HandoffDrain?
    @ObservationIgnored var handoffRetired = false
    var handoffSpeed: Double?
    /// When the viewer asked for this presentation's title (a tap, a deep
    /// link, an accepted hand-off), stamped at that moment by the router's
    /// caller. Nil when nobody at this device did: a Prism group's title, a
    /// queue's next item. The first load takes it as its start origin, so a
    /// request made before playback was held doesn't play through the hold.
    @ObservationIgnored var presentationViewerStart: ViewerStartStamp?
    var remoteDismissToken: UUID?

    // MARK: Tracks, chapters and markers

    var audioTracks: [PlayerTrack] = []
    /// True while `audioTracks` holds the file's catalogue tracks instead of
    /// the engine's: a Silo plan, or an Emby or Jellyfin transcode, whose
    /// stream carries only the selected audio. Those rows are picked through
    /// a server replan or a reload and their `trackId` is not an engine track
    /// id.
    var audioTracksAreCatalogueRows = false
    var subtitleTracks: [PlayerTrack] = []
    /// The preferred subtitle language for the current item, read when it
    /// loads. Used only to float that language's group to the top of the
    /// track lists.
    var subtitleOrderingLanguage: String?
    var chapters: [PlayerChapterInfo] = [] { didSet { refreshCurrentChapter() } }
    /// Index of the chapter containing the playhead. Stored, and only written
    /// when playback crosses into another chapter, so chapter lists don't
    /// redraw on every time tick.
    private(set) var currentChapterIndex: Int?
    var recapRange: TimeRange? { didSet { refreshSkipWindow() } }
    var introRange: TimeRange? { didSet { refreshSkipWindow() } }
    var creditsRange: TimeRange? { didSet { refreshSkipWindow() } }
    /// Which marker range contains the playhead. Stored, and only written
    /// when playback crosses a range edge, so views showing the skip buttons
    /// don't depend on `currentTime` and redraw on every time tick.
    private(set) var skipWindow = PlayerSkipWindow()
    var introAutoSkipCountdownSeconds: Int?
    var selectedAudioId: Int64? {
        didSet { if selectedAudioId != oldValue { reportPlayingTracksToServer() } }
    }
    var selectedSubtitleId: Int64? {
        didSet {
            guard selectedSubtitleId != oldValue else { return }
            reportPlayingTracksToServer()
            remoteSubtitlesDidChange()
        }
    }
    var selectedSecondarySubtitleId: Int64?
    /// The replay showing subtitles after a skip back, if one is. Its track
    /// is `selectedSubtitleId` for as long as it shows; `viewerSubtitleId`
    /// is the selection without it. Observed, because the menus' Secondary
    /// Subtitles section reads `viewerSubtitleId`; their ticks still follow
    /// `selectedSubtitleId`, so they show the replay's track.
    var replaySubtitleSession: ReplaySubtitles.Session?
    /// Whether the skip presses being gathered began while a scrub was
    /// under way, moving its preview rather than skipping from the playhead.
    @ObservationIgnored var skipBurstBeganMidScrub = false
    /// The playhead when the skip presses being gathered began.
    @ObservationIgnored var skipBurstOrigin: Double = 0

    // MARK: Quality

    var qualityOptions: [ApplePlaybackQualityOption] = [ApplePlaybackQuality.auto]
    var selectableQualityOptions: [ApplePlaybackQualityOption] {
        guard lastLoadRequest?.offlineDownloadId == nil, !isAudioOnlyVividLoad else { return [] }
        let base = [ApplePlaybackQuality.auto, ApplePlaybackQuality.original]
        guard qualityOptions.contains(where: { !$0.isAuto && !$0.isOriginal }) else { return base }
        return base + PlaybackFallbackMode.allCases.map(\.option)
    }
    var selectedQualityChoiceID: String {
        PlaybackFallbackMode.matching(activeQualityId)?.rawValue ?? activeQualityId
    }
    var playbackFallbackMode: PlaybackFallbackMode?
    var playbackFallbackGate = PlaybackFallbackGate()
    var qualityFallbackTask: Task<Void, Never>?
    /// The device's heat and power state. Tests replace it.
    @ObservationIgnored var heatReading: @MainActor () -> PlaybackHeatReading = { .current }
    /// Whether the network counts as mobile data: cellular, or a Personal
    /// Hotspot, which uses another device's. Tests replace it.
    @ObservationIgnored var isOnMobileData: @MainActor () -> Bool = { ConnectionMonitor.shared.isOnMobileData }
    /// The transcode a hot device asked for, kept so it's asked once per
    /// item and doesn't become the next episode's quality (see
    /// `respondToDeviceHeat`).
    @ObservationIgnored var heatTranscode: PlaybackHeatPolicy.Asked?
    /// Runs while a plan on Silo's direct path is buffering; see
    /// `updateDirectStallWatch`.
    @ObservationIgnored
    var directStallTask: Task<Void, Never>?
    /// Runs while a plan on Silo's direct path is opening; see
    /// `watchDirectStart`.
    @ObservationIgnored
    var directStartWatchTask: Task<Void, Never>?
    var activeQualityId: String = ApplePlaybackQuality.autoId
    /// The cap the current playback was asked for with. It moves in step with
    /// `activeQualityId`, so a load that carries that quality forward repeats
    /// the same cap.
    @ObservationIgnored
    var activeBandwidthCap: CarriedBandwidthCap = .savedSetting
    var isQualitySwitching = false
    var qualitySwitchError: String?

    // MARK: Scrubbing and buffer

    var isScrubbing = false
    @ObservationIgnored var scrubResumeOrigin: PlaybackStartOrigin?
    /// Whether the preview has moved since the scrub began.
    @ObservationIgnored var scrubPreviewHasMoved = false
    #if os(tvOS)
    /// Goes up each time Play/Pause ends a scrub, so the Apple TV timeline
    /// closes its selection.
    private(set) var chosenTimePlayCount = 0
    func noteChosenTimePlayed() { chosenTimePlayCount += 1 }
    #endif
    var scrubPreviewTime: Double = 0
    /// The latest still for the scrub target, fenced to its load. Nil is a
    /// normal state: a cache miss, or a source that can't open a second
    /// reader, keeps the time-only preview.
    var scrubPreviewImage: CGImage?
    var scrubPreviewImageSourceTime: Double?
    /// True while the iOS touch-and-hold fast-forward gesture is engaged.
    /// The temporary rate goes straight to the engine and is never saved, so
    /// letting go always restores the viewer's speed.
    var isHoldFastForwarding = false
    /// The group's speed while a Prism session runs, which wins over the
    /// saved speed without replacing it. Nil without a session.
    var prismGroupRate: Double?
    /// The ready-to-play buffer playback recovery reads. Kept separate from
    /// the deeper read-ahead cache the Apple TV timeline shows.
    var bufferedAheadSeconds: Double = 0
    var playbackStats: PlaybackStats = .empty
    var playbackReadAheadSeconds: Double?
    @ObservationIgnored var playbackStatsCadence = VividPlaybackStatsCadence()
    @ObservationIgnored var playbackStatsEpoch: VividPlaybackController.LoadEpoch?
    @ObservationIgnored var playbackStatsRefreshTask: Task<Void, Never>?
    @ObservationIgnored var pendingPlaybackStatsTelemetry: LiveTelemetry?
    #if DEBUG
    @ObservationIgnored var debugPlaybackStatsUptime: TimeInterval?
    /// Test-only. Nil in the app, where nothing is recorded.
    @ObservationIgnored var testRecorder: PlayerTestRecorder?
    /// Test-only. Stands in for opening the stream again and waiting for it
    /// to play, given the position it reopens at.
    @ObservationIgnored var debugDirectStreamReopenLoader: (@MainActor (Double) async throws -> Void)?
    /// Test-only. Stands in for opening the source again on a new engine
    /// after a media services reset, given the position it opens at.
    @ObservationIgnored var debugMediaServicesRebuildLoader: (@MainActor (Double) async throws -> Void)?
    /// Supplies a committed session without registering it with a server.
    @ObservationIgnored var debugResetCommittedSession: PlaybackSessionResponse?
    /// Stands in for a sender waiting for the other device's verdict.
    @ObservationIgnored var debugResetPublication: Task<Void, Error>?
    /// Test-only. Sees each fresh load's request and start origin before
    /// anything is retired, prepared or sent; returning true ends the load
    /// there.
    @ObservationIgnored var debugFreshLoadInterceptor: (@MainActor (LoadRequest, PlaybackStartOrigin) -> Bool)?
    #endif
    #if os(tvOS)
    /// Presentation only: the measured read-ahead, falling back to the
    /// ready-to-play buffer on routes that don't measure it.
    var timelineBufferedAheadSeconds: Double {
        if let available = playbackReadAheadSeconds, available.isFinite {
            return max(0, available)
        }
        return bufferedAheadSeconds.isFinite ? max(0, bufferedAheadSeconds) : 0
    }
    #endif

    // MARK: Next Up

    var showNextUpScreen = false {
        didSet {
            #if os(iOS)
            // An AirPlay receiver picked while Next Up covered the player
            // gets its check once Next Up goes.
            if oldValue, !showNextUpScreen { evaluateAirPlayRoute() }
            #endif
        }
    }
    /// A Next Up load keeps its preview until the next item's own startup
    /// milestone. Repeated actions can't reload it or expand a frame that
    /// isn't ready.
    var isNextUpTransitioning = false
    var nextUpEpisode: PlayerNextUpEpisode?
    @ObservationIgnored var playbackQueue = PlaybackQueue.shared
    @ObservationIgnored var playbackQueueChanges: AnyCancellable?
    @ObservationIgnored var observingQueueAvailability = false
    var playbackQueueScope: UUID?
    /// The server and profile the last load began under. Unlike
    /// `playbackQueueScope`, a download has one too.
    var loadScope: UUID?
    var queuedNextUpEntry: PlaybackQueueEntry?
    /// Keep a queued start's selection independent of later detail picks,
    /// including recovery and quality reloads after its reservation is gone.
    @ObservationIgnored var startedFromQueue = false
    var pendingQueueEntry: PlaybackQueueEntry?
    @ObservationIgnored var failedQueueEntry: PlaybackQueueEntry?
    /// The shuffle order this viewing plays through, when it started from
    /// Shuffle. Next Up follows it instead of the series order, and every
    /// episode in it starts from the beginning.
    var shuffleQueue: EpisodeShuffleQueue?
    /// Live's timetable, for a player that follows one. Set before its first
    /// load and never taken away: see `leavesNoTrace` (`+Programme`).
    @ObservationIgnored var programme: (any PlayerProgramme)?
    /// The timetable's title that's loaded.
    @ObservationIgnored var programmeEntry: ProgrammeEntry?
    /// The timetable's title that Next Up offers.
    var nextProgramme: ProgrammeEntry?
    /// The seconds of that title that have played at full screen.
    @ObservationIgnored var programmeWatched = IndexSet()
    /// The next fresh load is a new viewing, even of the same title.
    @ObservationIgnored var beginsProgrammeTitle = false
    @ObservationIgnored var programmeStartPrepared = false
    /// The cinema intros playing before a movie, and the movie waiting
    /// behind them. Nil once the movie itself loads.
    var cinemaIntroQueue: CinemaIntroQueue?
    /// Asks the server for a movie's intros before its first load.
    @ObservationIgnored var cinemaIntroLookupTask: Task<Void, Never>?
    @ObservationIgnored var cinemaIntroSource = CinemaIntroSource.live
    var nextUpOnDeckItems: [PlayerOnDeckItem] = []
    /// Nil until the catalogue answers, and when it has no artwork to give.
    var nextUpTitleArtwork: PlayerNextUpTitleArtwork?
    var isLoadingNextUpEpisode = false
    var isLoadingNextUpOnDeck = false
    var nextUpLookupError: String?
    /// Set when an autoplay load fails (a timeout or any other error while
    /// starting). Shown as a recoverable message on the Next Up screen
    /// instead of taking over the player with `error`. Cleared by
    /// `resetPublishedLoadState` on the next load.
    var nextUpStartError: String?
    var nextUpCountdownSeconds: Int?
    var nextUpCountdownTotalSeconds: Int = 10
    var nextUpScreenVideoEnded = false
    /// When the postroll last had permission to start its countdown.
    @ObservationIgnored var nextUpPostrollGeneration: UInt64?
    enum NextUpPresentationSource {
        case automatic
        case hud
        /// Opened as the credits began. Counts down on a timer, not by the
        /// time left in the episode.
        case credits
    }
    /// The item whose credits the viewer went back to watch, so Next Up
    /// stays away until the episode ends, the viewer asks for it again, or
    /// they seek back before the credits. Kept by item, so reloading the
    /// same episode (a quality change, a retry) doesn't bring Next Up back.
    @ObservationIgnored var nextUpCreditsDismissedContentId: String?
    var nextUpPresentationSource: NextUpPresentationSource = .automatic

    // MARK: Metadata and HUD

    /// Secondary metadata for the player overlay, from the `WatchDetail` and
    /// `FileVersion` the session started with. Empty until then; the overlay
    /// hides the matching rows.
    var metadata: PlayerMetadata = .empty

    /// The Info panel's Stream pills. The audio pill reads the selected
    /// track, so it changes with the Audio row when the viewer switches audio.
    var streamBadges: [String] {
        metadata.streamBadges(playingAudio: audioTracks.first { $0.trackId == selectedAudioId })
    }

    /// True while the Apple TV options HUD is open. The one source of truth,
    /// so `TVPlayerControls` (presentation) and `PlayerView` (Menu and exit
    /// handling) agree. Driven by `openHUD()` and `closeHUD()`.
    var isHUDPresented = false

    var isRecapSkipActive: Bool { skipWindow.inRecap }

    var introSkipLabel: String {
        isRecapSkipActive ? String(localized: "Skip Recap") : String(localized: "Skip Intro")
    }
    /// The skip button while its auto-skip countdown runs.
    var introSkipNowLabel: String {
        isRecapSkipActive ? String(localized: "Skip Recap Now") : String(localized: "Skip Intro Now")
    }
    /// Accessibility label for cancelling the auto-skip countdown.
    var introSkipCancelLabel: String {
        isRecapSkipActive ? String(localized: "Cancel Skip Recap") : String(localized: "Cancel Skip Intro")
    }
    var activeIntroSkipRange: TimeRange? { isRecapSkipActive ? recapRange : introRange }
    var openingSkipRanges: [TimeRange] { [recapRange, introRange].compactMap { $0 } }

    /// Prompts follow whatever markers loaded: TheIntroDB and IntroDB while
    /// the Intro & Credit Skipper is on, the server's own otherwise.
    var showIntroSkip: Bool {
        skipWindow.inRecap || skipWindow.inIntro
    }

    var showCreditsSkip: Bool {
        skipWindow.inCredits
    }

    private func refreshCurrentChapter() {
        let index = chapters.lastIndex { $0.time <= currentTime }
        if index != currentChapterIndex { currentChapterIndex = index }
    }

    private func refreshSkipWindow() {
        #if os(tvOS)
        // Next Up takes the place of Skip Credits when the credits open it.
        let skippableCredits = creditsNextUpRange == nil ? creditsRange : nil
        #else
        // On iPhone and iPad Skip Credits stays, as the way back to Next Up
        // after returning to the episode.
        let skippableCredits = creditsRange
        #endif
        let window = PlayerSkipWindow(time: currentTime, recap: recapRange, intro: introRange, credits: skippableCredits)
        if window != skipWindow { skipWindow = window }
    }

    // MARK: Hold seeking

    /// Signed rate of a hold-to-seek session; zero when not seeking. Positive
    /// is forward. Magnitudes come from `Self.seekRates`. Entered by holding
    /// an arrow past the tap threshold and left with Select (commit) or Menu
    /// (cancel). Left and Right step the rate along the ladder meanwhile.
    ///
    /// The Apple TV shell watches it to draw the rate chip and to keep the
    /// focus sink alive, so presses aren't lost to the scrubber.
    var holdSeekRate: Int = 0
    /// Any non-zero rate means a seek session is running.
    var isHoldSeeking: Bool { holdSeekRate != 0 }

    #if os(tvOS)
    enum TVHUDEntryPoint: Equatable {
        case settings
        case playback
    }

    var requestedTVHUDEntryPoint: TVHUDEntryPoint?
    #endif

    /// The signed speed ladder Left and Right step through during a seek
    /// session. No zero: pausing is Select or Menu. It tops out at 32x so a
    /// long file can be crossed in a few seconds of tapping; the ramp on
    /// entry only reaches 8x, so the faster rates take deliberate steering.
    static let seekRates: [Int] = [-32, -16, -8, -4, -2, -1, 1, 2, 4, 8, 16, 32]

    // MARK: Volume, routes and capabilities

    /// The viewer's volume and mute, owned here. A fresh load can replace the
    /// engine's audio route, so these are applied again after every load.
    var userVolume: Float = 1.0
    var userMuted = false
    /// Moves on with every load, replan and same-route reload. Work started
    /// for an older value is stale (see `requireCurrentStreamLoad`).
    var streamLoadGeneration: UInt64 = 0
    var backendCapabilities: PlayerBackendCapabilities {
        let engine = vividPlaybackController.engine
        let selected = engine.activeSubtitleTrackIndex.flatMap { selectedID in
            engine.subtitleTracks.first { $0.id == selectedID }
        }
        let codec = selected?.codec.lowercased() ?? ""
        let authored = selected?.isNativelyRenderedSubtitle == true &&
            (SubtitleCodecClassifier.isBitmap(codec) || codec == "ass" || codec == "ssa")
        // A subtitle the server draws into the video takes no styling either.
        let burnedIn = isServerBurnedInSubtitle(selectedSubtitleId)
        return .vivid(
            subtitleOverlayControls: !authored && !burnedIn,
            hasTextSubtitleTrack: subtitleTracks.contains {
                !SubtitleCodecClassifier.isBitmap($0.codec)
            }
        )
    }
    /// The route's English label, for logs and diagnostics.
    var activeRouteLabel: String {
        guard let delivery = vividPlaybackController.activeSpec?.delivery else {
            return VividPlaybackEngineIdentity.name
        }
        switch delivery {
        case PlaybackProtocolV3.PlanDelivery.originalHTTP: return "Original"
        case PlaybackProtocolV3.PlanDelivery.remuxProgressive: return "Server Remux"
        case PlaybackProtocolV3.PlanDelivery.remuxHLS: return "Server Remux HLS"
        case PlaybackProtocolV3.PlanDelivery.transcodeHLS: return "Server Transcode HLS"
        default: return delivery.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
    /// The delivery the player's panels show. An Emby or Jellyfin load always
    /// says it plays the original, which playback decisions rely on, so for a
    /// server transcode it comes from the prepared playback instead.
    var displayedDelivery: String? {
        guard let spec = vividPlaybackController.activeSpec else { return nil }
        guard spec.delivery == PlaybackProtocolV3.PlanDelivery.originalHTTP, spec.options.nativeRemoteHLS else {
            return spec.delivery
        }
        return openedPlayback?.serverHLSDelivery
    }
    /// The route in the app's language: Original, or what Stats' Delivery row
    /// says. `activeRouteLabel` still names an Emby or Jellyfin transcode
    /// Original.
    var activeRouteDisplayLabel: String {
        if displayedDelivery == PlaybackProtocolV3.PlanDelivery.originalHTTP {
            return String(localized: "route.original", defaultValue: "Original", comment: "Playback route: the original file, played as it is")
        }
        return VividPlaybackStatsSourceMetadata.deliveryLabel(displayedDelivery) ?? VividPlaybackEngineIdentity.name
    }
    /// One line describing the route, for the player HUD.
    var playbackRouteDisplay: String {
        "\(VividPlaybackEngineIdentity.name) · \(activeRouteDisplayLabel)"
    }
    var routeStatusRows: [PlayerRouteStatusRow] {
        [
            PlayerRouteStatusRow(label: String(localized: "Playback", comment: "Route row: how the title is being played"), value: activeRouteDisplayLabel),
            PlayerRouteStatusRow(label: String(localized: "Engine", comment: "Route row: the playback engine"), value: VividPlaybackEngineIdentity.name),
            PlayerRouteStatusRow(
                label: String(localized: "Route", comment: "Route row: the engine's video route"),
                value: vividPlaybackController.engine.videoRoute.rawValue
            ),
        ]
    }
    /// What the controller's current load was opened with, so a plan still
    /// being loaded, or the title before, never speaks for it in Stats.
    var openedPlayback: PreparedPlayback? {
        guard let source = openedSource, source.epoch == vividPlaybackController.activeLoadEpoch else { return nil }
        return source.prepared
    }
    /// Why the server converts the stream that's open.
    var conversionReason: PlaybackConversionReason? { openedPlayback?.conversionReason }
    var supportsSecondarySubtitles: Bool { backendCapabilities.supportsSecondarySubtitles }
    /// `subtitleTracks` grouped by language and sorted by preferred format,
    /// for display. The stored array stays in source order, which the
    /// selection and track replacement code relies on. The two pickers in
    /// the player list this.
    var orderedSubtitleTracks: [PlayerTrack] {
        orderedSubtitles(subtitleTracks)
    }
    var availableSecondarySubtitleTracks: [PlayerTrack] {
        guard backendCapabilities.supportsSecondarySubtitles else { return [] }
        return orderedSubtitles(subtitleTracks.filter {
            !SubtitleCodecClassifier.isBitmap($0.codec) && canRenderAsSecondarySubtitle($0)
        })
    }
    private func orderedSubtitles(_ tracks: [PlayerTrack]) -> [PlayerTrack] {
        LucidSubtitleInventory.ordered(tracks)
    }

    // MARK: Lifecycle and presentation

    /// Set by `cleanup()` and `deinit`. Every async callback checks it, so a
    /// late hand-off can't start a new pipeline on a view that's gone.
    var isDisposed = false
    var needsReplacementForPresentation: Bool { isDisposed }
    /// Whether the engine has a native video route a receiver can fetch.
    /// Header-authenticated remote HLS stays false, because the receiver
    /// can't repeat the sender's request headers.
    var supportsExternalPlayback = false
    /// Follows the active AVPlayer route, with the AirPlay or HDMI audio
    /// route used only to bridge the engine's brief native item replacement.
    var isExternalPlaybackActive = false
    /// True while an AirPlay receiver plays the title and Lucid waits
    /// (iPhone and iPad). The phone then shows only its black video area.
    var isAirPlayVideoHandedOff = false
    /// The Silo receiver session realtime events arrive for while handed
    /// off; the player's own session id still names the retired one.
    @ObservationIgnored var airPlayReceiverSessionId: String?
    #if os(iOS)
    /// The tracks and quality each receiver request was prepared with, by
    /// request, and the kind of change that asked for it.
    @ObservationIgnored var airPlayRequestSelections: [Int: (selection: AirPlayReceiverSelection, change: AirPlayReceiverChange)] = [:]
    /// What the receiver is actually playing, for undoing a change whose
    /// new stream couldn't be had.
    @ObservationIgnored var airPlayReceiverSelection: AirPlayReceiverSelection?
    /// The kind of the latest change made while handed off.
    @ObservationIgnored var airPlayChangeKind = AirPlayReceiverChange.seek
    #endif
    #if os(iOS)
    var isPlayerPresentationVisible = false
    /// Knows whether Who's watching is due behind this player. Tests replace it.
    @ObservationIgnored var openPlayer = OpenPlayer.shared
    /// Set when Picture in Picture starts from the player's own button, so
    /// the full-screen player closes and leaves the session playing in the
    /// window. See `pictureInPictureWillStartFromPlayer`.
    var pictureInPictureMinimiseToken: UUID?
    /// A PiP start from the button has asked the cover to close, and it
    /// hasn't yet. A start failure in that gap leaves the cover where it is.
    @ObservationIgnored var pictureInPictureMinimisePending = false
    /// The cover closed for a PiP start that hasn't landed yet. If AVKit
    /// then fails to start, the player comes back instead of the session
    /// ending out of sight.
    @ObservationIgnored var closedForPictureInPictureStart = false
    /// AVKit's restore completion handler, held while the re-presented cover
    /// is still on its way to `PlayerView.onAppear`. See
    /// `restorePictureInPictureUserInterface`.
    var pendingRestoreCompletion: ((Bool) -> Void)?
    var pendingRestoreTimeoutTask: Task<Void, Never>?
    /// How long the re-presented cover gets to actually mount before the
    /// restore counts as failed. Generous next to a SwiftUI presentation,
    /// short next to a session that would otherwise play on forever.
    static let pictureInPictureRestoreTimeoutNanoseconds: UInt64 = 3_000_000_000
    #endif
    /// True after a confirmed end of stream. Keeps the UI paused at the end
    /// without late callbacks overwriting it or showing a false decode error.
    var hasReachedEndOfFile = false
    /// An early end held while a load or replan owned failures.
    var pendingUnexpectedEndEpoch: VividPlaybackController.LoadEpoch?
    let settings = PlayerSettings.shared
    let sleepTimer = SleepTimer()
    /// The sleep timer ran out while a fresh load was still preparing, so
    /// that load must come up paused. Cleared by the load that reads it and
    /// by the next fresh load.
    @ObservationIgnored var sleepTimerHoldsPendingLoad = false
    /// A timed sleep timer ran out and nothing has been asked for since, so
    /// Apple TV may sleep (`allowsDeviceSleep`). Play, a seek, a start the
    /// viewer asked for or another item clears it; a recovery that reopens
    /// the paused item doesn't.
    var sleepTimerStoppedPlayback = false
    /// The item being reloaded is an episode. A reload clears
    /// `currentWatchDetail` until its replacement is prepared, and moving on
    /// before then still leaves an episode. Cleared by a new item.
    var reloadsEpisode = false
    let nowPlaying = VividVideoNowPlayingCoordinator()
    /// Apple TV withdraws Now Playing when a video ends, so tvOS doesn't
    /// badge a finished item. True until something plays again.
    var nowPlayingWithdrawnAtEnd = false
    /// The subtitles offered to system remotes: the list last handed to Now
    /// Playing, its identifiers, and the pending update. See
    /// `+RemoteSubtitles`.
    @ObservationIgnored var remoteSubtitleList: RemoteSubtitleList?
    @ObservationIgnored var remoteSubtitleCatalogue = RemoteSubtitleCatalogue()
    @ObservationIgnored var remoteSubtitleSync: Task<Void, Never>?
    /// The viewer's last subtitle, for a remote's On after Off, and the
    /// series or title it was shown on (as `subtitleDelaySource`).
    @ObservationIgnored var lastShownSubtitle: (track: PlayerTrack, source: String?)?
    /// Poster and backdrop URLs the presenter supplies, so Now Playing can
    /// show artwork without fetching the catalogue item just for them. Set
    /// through `applyArtworkURLHints`. Nil falls back to a fetch in
    /// `pushNowPlayingArtwork`.
    var artworkPosterURLHint: String?
    var artworkBackdropURLHint: String?

    /// Limits Now Playing updates. The system animates the scrubber between
    /// updates from `playbackRate`, so the elapsed time only needs pushing
    /// every couple of seconds.
    var lastNowPlayingPush: Date = .distantPast

    /// The one bridge that may ask Silo for the direct path.
    let sessionBridge = PlaybackSessionBridge(allowsDirectTransport: true)
    @ObservationIgnored
    var realtimeClient: PlaybackRealtimeClient!
    /// The IntroDB and TheIntroDB lookup for the current item, and its raw
    /// result kept until a finite duration arrives.
    var introDBLookupTask: Task<Void, Never>?
    var loadedIntroDBSegments: VividIntroDBClient.Segments?

    private var cleanupCompletionTask: Task<Void, Never>?
    /// The immediate progress write at a natural end, so teardown and
    /// autoplay can wait for it before stopping or replacing the session,
    /// rather than waiting for the ten-second report.
    var naturalEndProgressTask: Task<Void, Never>?

    // MARK: Tasks

    var hideControlsTask: Task<Void, Never>?
    #if os(iOS)
    var touchControlsPinned = false
    var touchControlPressed = false
    /// Asked each time, as VoiceOver can turn on or off mid-title. Tests
    /// replace it.
    @ObservationIgnored var isVoiceOverRunning: @MainActor () -> Bool = { UIAccessibility.isVoiceOverRunning }
    /// The same for Switch Control.
    @ObservationIgnored var isSwitchControlRunning: @MainActor () -> Bool = { UIAccessibility.isSwitchControlRunning }
    /// VoiceOver or Switch Control, rather than the viewer or a pin, is why
    /// the controls have no auto-hide.
    @ObservationIgnored var voiceOverHoldsControls = false
    #endif
    var noticeDismissTask: Task<Void, Never>?
    var remoteDismissTask: Task<Void, Never>?
    var progressTask: Task<Void, Never>?
    var staleSessionRecoveryTask: Task<Void, Never>?
    /// The device settings fetch `init` starts, held so `cleanup()` can
    /// cancel it and loads can wait for it.
    var settingsRefreshTask: Task<Void, Never>?
    /// Covers the gap while the controller still owns the outgoing load.
    @ObservationIgnored var pendingReplacement: PendingPlayer?
    var freshLoadTask: Task<Void, Never>?
    var freshLoadGeneration: UInt64 = 0
    /// True while `freshLoadTask` is the only owner of a load failure. The
    /// engine publishes its typed failure before the load throws, so without
    /// this a direct-play or offline failure would be handled twice: by
    /// `handleVividFailure` and by the load's own catch.
    var freshLoadOwnsFailureHandling = false
    /// The latest `audioTrackSwitchFailed` the engine published while a load
    /// owned failures. The engine kills the load in the same rebuild, so the
    /// load's catch sees only a cancellation and wouldn't know why.
    @ObservationIgnored
    var lastVividAudioTrackSwitchFailure: PlaybackErrorInfo?
    /// Runs every Silo source replacement one at a time, including a reload of
    /// the same plan whose only change is a refreshed bearer, so credential
    /// recovery can't race route replans, seeks or track changes.
    var protocolV3ReplanTask: Task<Void, Never>?
    var authenticationRecoveryBudget = VividAuthenticationRecoveryBudget()
    var transientRecoveryBudget = VividTransientRecoveryBudget()
    @ObservationIgnored var prematureEndRecoveryGate = VividPrematureEndRecoveryGate()
    /// The stream generation of a credential or connection reload in flight.
    var authenticationReloadGeneration: UInt64?
    /// The stream an Emby, Jellyfin or other URL load opened, for reopening
    /// it after a dropped connection (`+StreamReopen`).
    var directStreamReopenSource: DirectStreamReopenSource? {
        guard let source = openedSource, source.prepared.protocolV3 == nil,
              !source.streamRequest.url.isFileURL else { return nil }
        return DirectStreamReopenSource(epoch: source.epoch, prepared: source.prepared, streamRequest: source.streamRequest)
    }
    /// What the active load was opened with, whatever its source, so a new
    /// engine can open it again after a media services reset
    /// (`+MediaServicesReset`).
    @ObservationIgnored var openedSource: OpenedSource?
    /// A media services reset arrived and whether this player's load needs a
    /// new engine hasn't been settled: a load, replan or reopen was in
    /// flight, or the title had ended.
    @ObservationIgnored var mediaServicesRebuildPending = false
    @ObservationIgnored var resetRebuildInFlight = false
    /// Set while a reset rebuild's task runs. Its target is the latest seek
    /// accepted since the rebuild took a seek or began: the rebuild opens
    /// there (or queues it as a reanchor), a rebuild that fails keeps it for
    /// Retry, and clock samples from the engine the reset killed don't move
    /// the player off it.
    @ObservationIgnored var resetRebuildSeek: ResetRebuildSeek?
    @ObservationIgnored var resetRouteCheckPending = false
    #if os(tvOS)
    /// The output changed and hasn't been compared yet: Vivid wasn't on
    /// screen (the Apple TV going to sleep), there was no output or network,
    /// or a load or replan was busy. Stays set until an output that exists
    /// has been compared.
    @ObservationIgnored var outputRouteCheckPending = false
    /// The TV's change of mode while Live grows to full screen or shrinks
    /// back. No other player asks for one in the middle of a title.
    @ObservationIgnored private(set) lazy var displayChange = DisplayModeChange { [weak self] in
        self?.checkDeferredOutputRoute()
    }
    /// Waits for a network to compare the output with.
    @ObservationIgnored var outputRouteNetworkTask: Task<Void, Never>?
    /// How many times Vivid has gone to the background, so a request can
    /// tell that it did while the request was out.
    @ObservationIgnored var backgroundEntries: UInt = 0
    @ObservationIgnored var isAppActive: @MainActor () -> Bool = {
        UIApplication.shared.applicationState == .active
    }
    #endif
    /// Reads the output now. Tests stand in for it.
    @ObservationIgnored var readOutputSnapshot: @MainActor () -> ApplePlaybackV3CapabilitySnapshot = {
        ApplePlaybackV3Capabilities.snapshot()
    }
    @ObservationIgnored var mediaServicesResetSessionID = 0
    /// Whether the device has a network path, read while a reopen waits.
    @ObservationIgnored var directStreamNetworkIsAvailable: @MainActor () -> Bool = {
        ConnectionMonitor.shared.isDeviceOnline
    }
    /// The address the active server is reached at now, compared with the
    /// kept stream's before a reopen.
    @ObservationIgnored var directStreamServerAddress: @MainActor () -> String? = {
        ServerRegistry.shared.activeServerRoutingAddress
    }
    var nextUpLookupTask: Task<Void, Never>?
    var nextUpOnDeckTask: Task<Void, Never>?
    var nextUpArtworkTask: Task<Void, Never>?
    var nextUpCountdownTask: Task<Void, Never>?
    /// Debounces skip taps on the trailing edge: each tap moves the preview
    /// and restarts this timer, and the seek runs once after
    /// `skipDebounceNanos` of quiet. Seeking on the first tap stuttered on
    /// bursts, jumping to tap one, playing briefly, then jumping again.
    var skipDebounceTask: Task<Void, Never>?
    /// Button skips share the seek preview, but mustn't fade touch controls.
    var isTimelineScrubbing: Bool { isScrubbing && skipDebounceTask == nil }
    let skipDebounceNanos: UInt64 = 200_000_000 // 200ms

    /// Moves the preview during a hold-to-seek session, every
    /// `holdSeekTickNanos`, by `holdSeekBaseStep * holdSeekRate` seconds,
    /// until `commitHoldSeek` or `cancelHoldSeek`.
    var holdSeekTask: Task<Void, Never>?
    /// Ramps the rate 1, 2, 4, 8 over the first four seconds or so of a hold,
    /// and stops as soon as the viewer changes the rate themselves.
    var holdSeekAutoRampTask: Task<Void, Never>?
    static let holdSeekBaseStep: Double = 2.0 // seconds per tick at 1x
    static let holdSeekTickNanos: UInt64 = 100_000_000 // 100ms (10Hz)

    /// Seek filter: the playhead before the seek and the target asked for.
    /// Time reports nearer the origin than the target are stale and dropped,
    /// in either direction and across back-to-back seeks. The filter lifts as
    /// soon as a report crosses the midpoint. A timeout lifts it if no
    /// report arrives (for example a transport error on a transcode), since
    /// a stuck filter would pin the scrubber to the target for good.
    var seekOriginTime: Double?
    var seekTargetTime: Double?
    var seekFilterTimeoutTask: Task<Void, Never>?
    /// The running `commitSeek` wait, held so a new load can cancel a seek
    /// whose replan answer would otherwise arrive after its item has gone.
    var seekReplanTask: Task<Void, Never>?
    static let seekFilterNanos: UInt64 = 5_000_000_000 // 5s

    // MARK: Load request and track intent

    /// The download being played locally, with no server session. While set,
    /// progress goes to `DownloadManager.recordOfflineProgress`, which queues
    /// it for the next sync, so nothing on this path reaches a server session
    /// or progress endpoint.
    struct OfflinePlaybackContext {
        /// The server and profile the download belongs to.
        var scope: DownloadScope? = nil
        let downloadId: String
        let mediaItemId: String
        /// The download's series, for a manifest that names none.
        var seriesKey: String? = nil
        /// The last episode number the file holds, or nil when that isn't
        /// known, and then Next Up names no gap after it.
        var lastEpisodeNumber: Int? = nil
    }
    var offlinePlaybackContext: OfflinePlaybackContext?
    /// Track picks held for this load (FFmpeg stream indexes; -1 for subtitles
    /// is Off), until the engine lists a matching track and the pick is
    /// applied, or the viewer picks something else.
    var pendingAudioFfIndex: Int?
    var pendingSubtitleFfIndex: Int?
    /// True when the load came with an explicit subtitle pick (a route
    /// argument or the detail page). Auto stands aside then.
    var hasExplicitSubtitleChoice: Bool = false
    /// External subtitle picks have no FFmpeg index, so a reload remembers
    /// the sidecar `trackId` and re-applies it once the files are mounted again.
    var pendingSidecarSubtitleTrackId: Int64?
    /// A Silo subtitle can keep its sidecar picker row even when the new plan
    /// renders it on the server (for example a PGS subtitle burned into HLS).
    /// This keeps that row selected across a reload without also opening the
    /// sidecar locally.
    var pendingServerRenderedSubtitleTrackId: Int64?
    /// Auto's inputs for the current item, applied once the engine lists its
    /// embedded tracks and cleared when the next load starts.
    var prefsForCurrentItem: PrefsSnapshot?
    var seriesProfileID: String? {
        didSet { editionOwner = editionMemory.owner(seriesProfileID) }
    }
    /// The saved profile a start is for. Tests replace it.
    @ObservationIgnored var viewingProfile: @MainActor () -> String? = { TVSavedAccountStore.shared.activeID }
    /// The cuts `seriesProfileID` picked. Tests replace it.
    @ObservationIgnored var editionMemory = EditionMemory.shared
    /// What `seriesProfileID` remembered for each series. Tests replace it.
    @ObservationIgnored var seriesTracks = SeriesTrackPreferences.shared
    /// The speed remembered for the series playing, or picked during this
    /// episode. See `takeSeriesSpeed(for:)`.
    var seriesSpeed: SeriesSpeed?
    /// A speed picked before `speedTitle` has opened. It plays at once and is
    /// saved when the title opens, unless the load fails or another title is
    /// chosen instead.
    var speedPickedWhileLoading: Double?
    /// The title those two are for, from when it is asked for. See
    /// `expectSpeed(for:)`.
    @ObservationIgnored var speedTitle: String?
    /// The cut playing, for a title with more than one. Nil without a saved
    /// profile to keep its place for.
    @ObservationIgnored var editionPlay: EditionMemory.Play?
    @ObservationIgnored var editionOwner: EditionMemory.Owner?
    /// How many seconds of this cut have been watched in this viewing.
    @ObservationIgnored var cutWatched: Double = 0
    /// The saved position belonged to another cut when this viewing began.
    /// Only a position that would replace it is reported, from start to end:
    /// see `mayReplaceSavedPlace(at:)`.
    @ObservationIgnored var holdsOtherCutPlace = false
    /// Whether a viewing that began that way has come far enough to be the
    /// version last streamed.
    @ObservationIgnored var heldCutHasPlayed = false
    /// The saved series subtitle choice read when the current item started.
    var seriesSubtitlePrefsForCurrentItem: PrefsSnapshot?
    struct PrefsSnapshot: Codable {
        let preferredLanguage: String?
        let additionalPreferredLanguages: [String]
        let mode: SubtitleMode?
        let showForced: Bool
        let forcedOnly: Bool
        let preferAccessibilityTracks: Bool
        let disableWhenNoLanguageMatch: Bool
        let trackSignature: SubtitleTrackSignature?
        /// Settings > Subtitles > Backup Language: tried only when no track
        /// is in a preferred language.
        var fallbackLanguages: [String] = []
        /// The forced track follows the audio's language: Apple's Forced
        /// Only, and Auto with no subtitle language chosen.
        var forcedFollowsAudio = false
    }
    /// A subtitle pick, or Off, made in the player. It holds for the rest of
    /// this viewing, including next episodes that play on from here, while
    /// Settings > Subtitles stays the default for anything started afresh.
    var viewingSubtitlePrefs: PrefsSnapshot?
    /// The language of an audio pick made in this viewing, in the player or
    /// on the detail page. Next episodes that play on start in it when they
    /// have it; anything started afresh goes back to Settings > Playback >
    /// Audio Language. See `VividInitialAudioPreference.carriedLanguage`.
    var viewingAudioLanguage: String? {
        didSet { viewingAudioSource = currentWatchDetail.map { Self.viewingAudioSource($0) } }
    }
    /// The series, or the title outside one, the pick was made on. A picked
    /// description or commentary isn't carried anywhere else.
    @ObservationIgnored private(set) var viewingAudioSource: String?
    /// The series, or the title outside one, that opened last in this
    /// viewing, so the subtitle delay goes no further than it.
    @ObservationIgnored var subtitleDelaySource: String?
    /// A detail-page audio pick whose language is read once its file is
    /// known, at the start of the load.
    var viewingAudioSeedOrdinal: Int?
    /// The viewer switched audio during the current item, so the load's own
    /// audio ordinal no longer says which track is playing.
    var audioPickedForCurrentItem = false
    /// The catalogue ordinal of the audio the current load asked for: the
    /// track sent to Emby or Jellyfin, or chosen for a download. Silo's plan
    /// says the same through `activePreparedProtocolV3`.
    var loadAudioOrdinal: Int?
    /// Orders the playing-track updates handed to an Emby or Jellyfin session.
    var playingTracksGeneration: UInt64 = 0
    /// Set once Auto has run for the current item, so later track list
    /// updates don't run it again and override the viewer.
    var prefsResolvedForCurrentItem: Bool = false
    var resolvedServerUrl: String = ""
    var currentWatchDetail: WatchDetail?
    var currentSelectedVersion: FileVersion?
    var activePreparedProtocolV3: PreparedPlaybackV3?
    var activePlaybackSessionId: String?
    var autoSkippedIntroKey: String?
    var autoSkippedCreditsKey: String?
    var autoSkipIntroCancelledKey: String?
    var pendingAutoSkipIntroKey: String?
    var autoSkipIntroCountdownTask: Task<Void, Never>?
    /// The lost session a renewal has already started for.
    var staleSessionRecoverySessionId: String?

    static let autoplayStartSessionTimeout: TimeInterval = 15
    /// Latched at the current item's first startup milestone and kept across
    /// recovery reloads of it; a new item or Play from Beginning clears it.
    /// Until then `currentTime` is only the requested start, not a position
    /// anyone watched. A failed or abandoned load reports nothing, so Emby
    /// and Jellyfin can't reset a saved resume point to a Play from
    /// Beginning start of zero.
    @ObservationIgnored var hasStartedPlayback = false
    /// This player has shown a picture, whatever title it was. Unlike
    /// `hasStartedPlayback` it never goes back, so a failure between two
    /// titles isn't taken for one on opening.
    var hasShownPicture = false
    /// The paused position the server, or a download's queue, has already
    /// taken. Cleared by a play, a seek or a new item. See
    /// `isLeftPaused(at:)`.
    @ObservationIgnored var savedPausedPlace: Double?
    /// Set by a resume that began a little early, until the viewer seeks or
    /// another title starts. It outlasts reaching the saved place, as a
    /// replacement stream asked for before then can still open behind it.
    @ObservationIgnored var resumeStepBack: ResumeStepBack?
    /// Whether Vivid has been in the background since playback last moved.
    @ObservationIgnored var leftScreenSinceMoving = false
    /// Tests replace it.
    @ObservationIgnored var isInBackground: @MainActor () -> Bool = {
        UIApplication.shared.applicationState == .background
    }
    var completedPlaybackContentId: String?
    var progressIsEligible: Bool { progressIsEligible(at: currentTime) }
    /// Whether `position` may be reported. A cinema intro is never eligible:
    /// nothing about it is reported. Nor is a position that would only cost
    /// another cut, or another device, its saved one. Nor is anything on Live,
    /// until a title has been watched.
    func progressIsEligible(at position: Double) -> Bool {
        !suppressHandoffProgress && !isPlayingCinemaIntro
            && ((hasStartedPlayback && !leavesNoTrace && mayReplaceSavedPlace(at: position) && !isLeftPaused(at: position))
                || completedPlaybackContentId != nil)
    }
    /// The longest length known of the title as the player closed, for the
    /// last word on whether its position may be reported.
    @ObservationIgnored var closingDuration: Double?
    var lastLoadRequest: LoadRequest?
    static let nextUpCountdownDefaultSeconds = 10
    static let nextUpHUDCountdownThresholdSeconds: Double = 100
    static let introAutoSkipCountdownDefaultSeconds = 5
    var nextUpAutoplayCancelled = false
    /// Titles in a row that Next Up started by itself with nobody touching
    /// anything. See `noteViewer()`.
    @ObservationIgnored var unattendedStarts = 0
    /// Set by `withoutNotingViewer(_:)`.
    @ObservationIgnored var playerActsAlone = false
    /// Set when the viewer taps Keep Watching. Stops the pre-end Next Up
    /// prompt coming back while the playhead stays inside its window.
    /// Cleared when the playhead leaves the window (a seek back) or a new
    /// item loads, so the prompt can appear again. Doesn't apply to the
    /// end-of-playback screen.
    @ObservationIgnored var nextUpPromptDismissed = false
    var contentIdsNeedingDetailRefresh: Set<String> = []
    #if os(iOS) || os(tvOS)
    @ObservationIgnored
    var refreshHomeAfterPlaybackWrite: (@MainActor () -> Void)?
    #endif
    /// Items that crossed the completion point used by the final progress
    /// report. The Apple TV detail page reads this only after that report
    /// has finished, so it can move to the next unwatched episode without
    /// racing old catalogue data. Each has the time it was reached, so a
    /// change the viewer made to the episode afterwards wins.
    var completedContentIdsNeedingDetailAdvance: [String: ContinuousClock.Instant] = [:]
    #if os(tvOS)
    /// Where each item that played was left, for the Apple TV detail pages.
    @ObservationIgnored var playedPositions: [String: Double] = [:]
    #endif
    var nextUpCarouselItems: [PlayerOnDeckItem] {
        let hiddenIds = Set([lastLoadRequest?.contentId, nextUpEpisode?.contentId].compactMap { $0 })
        return nextUpOnDeckItems.filter { !hiddenIds.contains($0.contentId) }
    }

    var canShowNextUpScreen: Bool {
        nextUpEpisode != nil
            || !nextUpCarouselItems.isEmpty
            || isLoadingNextUpEpisode
            || isLoadingNextUpOnDeck
    }

    // MARK: System observers

    /// Re-applies subtitle styling when the viewer changes the system's
    /// Subtitles & Captioning settings during playback.
    private var systemCaptionObserverToken: NSObjectProtocol?
    private var systemCaptionForegroundObserverToken: NSObjectProtocol?
    /// Asks Silo for a new plan when the audio route the session was planned
    /// for changes.
    private var outputRouteObserverToken: NSObjectProtocol?
    /// Saves the resume point when the app is about to lose foreground time.
    /// The periodic report runs every ten seconds, so without this a
    /// backgrounded (or terminated) player loses up to that much progress.
    /// It doesn't stop the session: Picture in Picture and background audio
    /// carry on.
    private var foregroundExitObserverToken: NSObjectProtocol?
    /// Re-checks the AirPlay button and route when Picture in Picture
    /// starts or stops (iPhone and iPad).
    private var pictureInPictureObserverToken: NSObjectProtocol?

    // MARK: Subtitle files

    #if os(iOS) || os(tvOS)
    var openSubtitleFiles = OpenSubtitleSessionFiles()
    #endif
    /// Goes up each time the viewer picks a subtitle or Off, so a download
    /// chosen before a newer pick can't replace it.
    @ObservationIgnored var subtitlePickCount = 0
    /// Silo subtitle files for the current load, by sidecar track ID: text
    /// files beside the media, and text subtitles Silo stores (downloaded,
    /// uploaded or AI-made). They're fetched only when chosen, because each
    /// fetch can start a server subtitle sync job.
    var lazySubtitleSidecars: [Int64: ExternalSubtitleTrack] = [:]
    /// The media file's own text subtitle streams that Silo serves as files
    /// for the current load, by sidecar track ID. Silo's HLS streams and
    /// remuxes carry no subtitle streams, so these stand in for the engine's
    /// embedded rows there. Each is also in `lazySubtitleSidecars`, fetched
    /// only when chosen. Empty while the stored file plays.
    @ObservationIgnored var siloEmbeddedSubtitleRows: [Int64: PlayerTrack] = [:]
    /// The FFmpeg stream index in the media file of each row above that has
    /// one. A pick is carried across reloads by it, as the engine's own
    /// embedded tracks are, so it survives a move between a server stream
    /// and the stored file.
    @ObservationIgnored var siloEmbeddedSubtitleStreams: [Int64: Int] = [:]
    /// The request the current load's Silo subtitle files resolve against, so
    /// a subtitle Silo finishes making mid-playback can be offered too.
    var lazySubtitleSidecarRequest: StreamRequest?
    /// A Silo subtitle file picked on this device. Silo never sees it, so
    /// replacement loads of the same file re-apply it here. `storedID` names a
    /// stored subtitle, which another plan can list at a different index.
    var localExternalSubtitlePick: (trackID: Int64, contentID: String, fileID: Int?, storedID: Int?)?
    /// The Silo subtitle translation this player asked for, until its stored
    /// subtitle takes over or it fails. Its live track's row reads it.
    var siloTranslation: SiloSubtitleTranslation.Session?
    /// Whether the Silo server said subtitle translation is on. Nil until it
    /// answers, and for Emby, Jellyfin and downloads.
    var siloTranslationEnabled: Bool?
    /// The language the Translate menu was last set to in this player.
    var siloTranslationLanguageChoice: String?
    @ObservationIgnored var siloTranslationStatusTask: Task<Void, Never>?
    /// The request and the job checks of the current translation.
    @ObservationIgnored var siloTranslationTask: Task<Void, Never>?
    /// The wait for a finished translation's stored subtitle to load.
    @ObservationIgnored var siloTranslationHandoffTask: Task<Void, Never>? {
        didSet {
            if siloTranslationHandoffTask == nil { openedSource?.waitingForResetTranslation = false }
        }
    }
    /// Counts translations started and ended, so a late answer for an
    /// earlier one is dropped.
    @ObservationIgnored var siloTranslationGeneration: UInt64 = 0
    /// Emby and Jellyfin transcodes: what the server does with bitmap
    /// subtitles for the current load. Nil on direct play, Silo and offline.
    var serverTranscodeSubtitles: ServerTranscodeSubtitles?
    /// Bitmap tracks the server can draw into the current transcode, listed
    /// after the subtitles Vivid plays itself. Views read `subtitleTracks`.
    @ObservationIgnored var serverBurnInRows: [PlayerTrack] = []
    struct ServerBurnInFailure: Hashable {
        let contentId: String
        let fileId: Int
        let index: Int
    }
    /// Burn-ins the server didn't confirm or couldn't play. Those rows are
    /// dropped for the rest of the item, so no pick asks for them again.
    @ObservationIgnored var failedServerBurnIns: Set<ServerBurnInFailure> = []

    // MARK: Init and teardown

    init() {
        do {
            vividPlaybackController = try VividPlaybackController()
        } catch {
            fatalError("VividEngine initialization failed: \(error)")
        }
        scrubPreviewProvider = VividScrubPreviewProvider(engine: vividPlaybackController.engine)
        scrubPreviewProvider.onPreview = { [weak self] preview in
            guard let self else { return }
            self.scrubPreviewImage = preview?.image
            self.scrubPreviewImageSourceTime = preview?.sourceTime
        }
        scrubPreviewProvider.stillPlayerSource = self
        connectSongIdentification()
        observeAudioSettings()
        observeSubtitleAppearance()
        vividPlaybackController.onEvent = { [weak self] event in
            self?.handleVividEvent(event)
        }
        vividPlaybackController.onControllerEvent = { [weak self] event in
            self?.handleVividControllerEvent(event)
        }
        vividPlaybackController.onPlayRequested = { [weak self] in
            self?.sleepTimerStoppedPlayback = false
            self?.forgetPausedPlace()
        }
        vividPlaybackController.onPictureInPictureTransport = { [weak self] in self?.noteViewer() }
        #if os(iOS)
        vividPlaybackController.onPictureInPictureSkip = { [weak self] epoch, seconds in
            guard let self, !self.isDisposed, self.activeVividLoadEpoch == epoch else { return }
            self.noteViewer()
            self.commitSeek(to: self.currentTime + seconds, source: "pictureInPicture")
        }
        #endif
        vividPlaybackController.onSystemCaptionRequest = { [weak self] epoch, request in
            self?.handleSystemCaptionRequest(epoch: epoch, request: request)
        }
        realtimeClient = PlaybackRealtimeClient(
            commandHandler: { [weak self] command in
                guard let self else {
                    throw PlaybackRealtimeCommandExecutionError.commandFailed
                }
                try await self.handleRealtimeCommand(command)
            },
            eventHandler: { [weak self] event in
                guard let self else { return }
                await self.handleRealtimeEvent(event)
            }
        )
        sleepTimer.configure { [weak self] in
            MainActor.assumeIsolated {
                self?.sleepTimerFired()
            }
        }
        observeSystemNotifications()
        settingsRefreshTask = Task { @MainActor [weak self] in
            await self?.refreshSettingsFromServer()
        }
    }

    private func observeSystemNotifications() {
        let center = NotificationCenter.default
        systemCaptionObserverToken = center.addObserver(
            forName: SystemCaptionAppearance.settingsChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.systemCaptionSettingsDidChange() }
        }
        #if os(iOS) || os(tvOS)
        // Caption settings only change outside Vivid. Catch up on the way
        // back in too, in case the change notification didn't arrive.
        systemCaptionForegroundObserverToken = center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.systemCaptionSettingsDidChange()
                // Played on in the background, so it wasn't left paused.
                if self?.isPlaying == true { self?.leftScreenSinceMoving = false }
                #if os(tvOS)
                self?.checkDeferredOutputRoute()
                #endif
            }
        }
        #endif
        outputRouteObserverToken = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.audioOutputRouteDidChange() }
        }
        #if os(iOS) || os(tvOS)
        foregroundExitObserverToken = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                #if os(tvOS)
                self?.backgroundEntries &+= 1
                #endif
                self?.flushPlaybackProgressNow(reason: "foreground_exit")
                // After the flush, which still has to report the pause.
                self?.leftScreenSinceMoving = true
            }
        }
        #endif
        #if os(iOS)
        pictureInPictureObserverToken = center.addObserver(
            forName: PictureInPictureCoordinator.engagementDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.pictureInPictureEngagementChanged() }
        }
        #endif
    }

    /// On iPhone and iPad an AirPlay output may be a video receiver, which the
    /// AirPlay hand-off probes for first. While the probe or a hand-off owns
    /// the route Lucid's plan is left alone; a speaker gets the usual check
    /// once the probe has its answer.
    ///
    /// Nothing here plays. When headphones went away, `VividPlaybackHold`
    /// reads the same notification and pauses and holds the player. A replan
    /// started here doesn't depend on which of the two ran first: its load
    /// takes the play intent as it finds it after the server has answered,
    /// and asks the hold again when it opens.
    private func audioOutputRouteDidChange() {
        #if os(iOS)
        evaluateAirPlayRoute()
        if vividPlaybackController.airPlayHandOffOwnsOutputRoute { return }
        #endif
        replanForOutputRouteIfNeeded()
    }

    /// Asks Silo for a new plan when the audio output the session was planned
    /// for has really changed (not just a notification for the same output).
    ///
    /// An Apple TV going to sleep loses its output just after Vivid goes to
    /// the background, and tvOS suspends Vivid before Silo can answer. So on
    /// Apple TV an output is compared only while Vivid can act on it
    /// (`isReadyToCompareOutput`), and having none at all isn't a new one.
    /// Until then the check stays pending. iPhone and iPad play in the
    /// background, so nothing is put off there.
    func replanForOutputRouteIfNeeded() {
        if resetRebuildInFlight || (mediaServicesRebuildPending && activePreparedProtocolV3 != nil) {
            // Keep the sender's epoch, the dismissed PiP surface and the end
            // screen intact. Read the actual route once the reset settles.
            resetRouteCheckPending = true
            return
        }
        #if os(tvOS)
        outputRouteCheckPending = true
        guard isReadyToCompareOutput() else { return }
        #endif
        guard let activeProtocolV3 = activePreparedProtocolV3, !isDisposed, !isLoading else { return }
        let observedSnapshot = readOutputSnapshot()
        #if os(tvOS)
        guard observedSnapshot.context.output.sinkType != nil else { return }
        outputRouteCheckPending = false
        #endif
        guard PlaybackSessionBridge.isMaterialOutputRouteChange(
            activeOutputContextId: activeProtocolV3.outputContextId,
            observedOutputContextId: observedSnapshot.outputContextId
        ) else {
            Self.logger.debug("Ignoring AVAudioSession route notification with unchanged Playback V3 output context")
            return
        }
        attemptProtocolV3Replan(
            position: currentTime,
            classification: "output_route_changed",
            message: "The Apple audio output route changed.",
            outputRouteSnapshot: observedSnapshot,
            resetSource: resetRouteCheckPending ? openedSource : nil
        )
    }

    /// Compares the output now if a change was put off, by a media services
    /// reset or because Apple TV couldn't act on it, and nothing still holds
    /// it up. On Apple TV a title that has just ended needs no plan for a new
    /// output; what plays next is planned for it.
    func checkDeferredOutputRoute(titleEnded: Bool = false) {
        guard protocolV3ReplanTask == nil, !freshLoadOwnsFailureHandling else { return }
        resetRebuildInFlight = false
        var checkIsPending = resetRouteCheckPending
        #if os(tvOS)
        checkIsPending = checkIsPending || (outputRouteCheckPending && !titleEnded)
        #endif
        guard checkIsPending, !mediaServicesRebuildPending, !isLoading else { return }
        #if os(tvOS)
        guard isReadyToCompareOutput() else { return }
        #endif
        guard !isDisposed, !handoffRetired, !hasReachedEndOfFile, error == nil else {
            resetRouteCheckPending = false
            return
        }
        audioOutputRouteDidChange()
        #if os(tvOS)
        // There was no output to compare yet. The replan for one that comes
        // still has to know it follows a reset.
        if outputRouteCheckPending { return }
        #endif
        resetRouteCheckPending = false
    }

    #if os(tvOS)
    /// Whether Vivid could ask Silo for a new plan now: active, with nothing
    /// else loading, and on a network. Without a network the old stream
    /// plays on, and the output is compared when one is back.
    private func isReadyToCompareOutput() -> Bool {
        guard !isDisposed, activePreparedProtocolV3 != nil, isAppActive(), !isLoading,
              protocolV3ReplanTask == nil, !freshLoadOwnsFailureHandling else { return false }
        // An HDMI change can take the audio output away and bring it back.
        // Silo mustn't plan again for that, or the title would reload.
        if leavesNoTrace, displayChange.isSettling { return false }
        if directStreamNetworkIsAvailable() { return true }
        guard outputRouteNetworkTask == nil else { return false }
        outputRouteNetworkTask = Task { @MainActor [weak self] in
            // Asleep again: coming back to the screen compares the output.
            // So does the end of the next load, if this one has gone.
            while !Task.isCancelled, let self, !self.isDisposed, self.activePreparedProtocolV3 != nil, self.isAppActive(),
                  !self.directStreamNetworkIsAvailable() {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            guard !Task.isCancelled, let self else { return }
            self.outputRouteNetworkTask = nil
            self.checkDeferredOutputRoute()
        }
        return false
    }
    #endif

    private func removeSystemObservers() {
        let center = NotificationCenter.default
        for token in [
            outputRouteObserverToken,
            systemCaptionObserverToken,
            systemCaptionForegroundObserverToken,
            foregroundExitObserverToken,
            pictureInPictureObserverToken,
        ] {
            if let token { center.removeObserver(token) }
        }
        outputRouteObserverToken = nil
        systemCaptionObserverToken = nil
        systemCaptionForegroundObserverToken = nil
        foregroundExitObserverToken = nil
        pictureInPictureObserverToken = nil
    }

    /// Final teardown, from `PlayerView.onDisappear` (deferred while Picture
    /// in Picture is engaged) or an identity change. Runs once.
    ///
    /// Everything synchronous stops here. The final writes then run in
    /// `cleanupCompletionTask`, in order: the natural-end progress write if
    /// one is running, the final progress report, Home's refresh signal, the
    /// session stop, the scrub preview shutdown and the realtime unbind. A
    /// download records its final position in its offline queue instead and
    /// stops no server session.
    func cleanup() {
        guard !isDisposed else { return }
        // A closed player is no longer one a call holds, even while its
        // clean-up still runs.
        pendingReplacement = nil
        VividPlaybackHold.shared.remove(vividPlaybackController)
        detachPlaybackQueue()
        shuffleQueue = nil
        cinemaIntroLookupTask?.cancel()
        cinemaIntroLookupTask = nil
        #if os(tvOS)
        outputRouteNetworkTask?.cancel()
        outputRouteNetworkTask = nil
        #endif
        #if os(iOS) || os(tvOS)
        AppHealthMonitor.playerClosed()
        #endif
        qualityFallbackTask?.cancel()
        qualityFallbackTask = nil
        // A next episode prepared for Next Up is never going to start.
        Task { [sessionBridge] in await sessionBridge.discardPreparedStart() }
        directStallTask?.cancel()
        directStallTask = nil
        directStartWatchTask?.cancel()
        directStartWatchTask = nil
        siloTranslationStatusTask?.cancel()
        siloTranslationStatusTask = nil
        SiloDirectConnection.shared.playerClosed(ObjectIdentifier(self))
        Self.logger.info("PlayerViewModel.cleanup()")
        // Closing before publication cancels the drain synchronously and
        // may restore a missed completion. Capture the final write afterwards.
        // A commit already in flight still owns the outgoing position.
        isDisposed = true
        let pendingDecision = DeviceHandoff.shared.pendingProgressDecision(for: self)
        let senderPosition = handoffDraining ? completionProgressPositionForCurrentItem() : nil
        if pendingDecision != nil, handoffDraining {
            // Capture the threshold before teardown clears the detail. The
            // final report still requires a confirmed cancellation.
            _ = latchPlaybackCompletionIfReached(
                at: handoffDrain?.naturalEndPosition ?? currentTime,
                endedNaturally: handoffDrain?.naturalEndPosition != nil || hasReachedEndOfFile)
        }
        let pendingSender = pendingDecision != nil && handoffDraining && hasStartedPlayback
        DeviceHandoff.shared.closed(self)
        recordCurrentPlaybackMutation(markedCompleted: completedPlaybackContentId != nil, pendingSender: pendingSender)
        #if os(tvOS)
        // The page shows this position before the server has it. Without its
        // cut, a page still naming the last file would take it for that one's.
        if progressIsEligible, let editionPlay, let position = playedPositions[editionPlay.contentId] {
            editionMemory.notePlace(position, for: editionPlay)
        }
        ItemDetailCache.shared.playbackDidClose(
            positions: playedPositions.filter { completedContentIdsNeedingDetailAdvance[$0.key] == nil })
        #endif
        let pendingNaturalEndProgressTask = naturalEndProgressTask
        naturalEndProgressTask = nil
        let skipsFinalProgress = suppressHandoffProgress
        // Closing the player leaves a Prism session; everyone else watches on.
        PrismCenter.shared.playerClosed(self)
        transientRecoveryBudget.cancel()
        #if os(iOS)
        openPlayer.left(self)
        // A restore waiting on a cover that will now never mount has to be
        // answered, or AVKit is left holding a handler for a dead session.
        resolvePendingPictureInPictureRestore(false)
        // The PiP coordinator is a singleton whose controller holds the
        // player layer, the player and everything hanging off them. SwiftUI's
        // `dismantleUIView` normally releases it, but not in a guaranteed
        // order with this teardown, so it's dropped here too. Keyed by owner,
        // so a late teardown can't unbind a newer session's PiP.
        PictureInPictureCoordinator.shared.endSession(owner: self)
        // A restore that staged this view model but never reached SwiftUI
        // would otherwise hold the whole playback graph on a static.
        PlayerPresentationRestoration.discardAdoption(for: self)
        #endif
        activePlaybackSessionId = nil
        staleSessionRecoverySessionId = nil
        // The final report below asks for it.
        closingDuration = longestDuration
        currentWatchDetail = nil
        currentSelectedVersion = nil
        bufferedAheadSeconds = 0
        playbackReadAheadSeconds = nil
        cancelPlaybackStatsRefresh()
        playbackStatsCadence.reset()
        playbackStatsEpoch = nil
        playbackStats = .empty
        loadedIntroDBSegments = nil
        introRange = nil
        recapRange = nil
        creditsRange = nil
        introDBLookupTask?.cancel()
        introDBLookupTask = nil
        cancelPendingIntroAutoSkip()
        autoSkippedIntroKey = nil
        autoSkippedCreditsKey = nil
        autoSkipIntroCancelledKey = nil
        pendingServerRenderedSubtitleTrackId = nil
        noticeDismissTask?.cancel()
        noticeDismissTask = nil
        remoteDismissTask?.cancel()
        remoteDismissTask = nil
        activeNotice = nil
        tearDownHoldSeek()
        hideControlsTask?.cancel()
        progressTask?.cancel()
        staleSessionRecoveryTask?.cancel()
        staleSessionRecoveryTask = nil
        settingsRefreshTask?.cancel()
        settingsRefreshTask = nil
        freshLoadTask?.cancel()
        freshLoadOwnsFailureHandling = false
        streamLoadGeneration &+= 1
        protocolV3ReplanTask?.cancel()
        protocolV3ReplanTask = nil
        seekReplanTask?.cancel()
        seekReplanTask = nil
        removeSystemObservers()
        nextUpLookupTask?.cancel()
        nextUpOnDeckTask?.cancel()
        nextUpArtworkTask?.cancel()
        nextUpCountdownTask?.cancel()
        autoSkipIntroCountdownTask?.cancel()
        autoSkipIntroCountdownTask = nil
        skipDebounceTask?.cancel()
        seekFilterTimeoutTask?.cancel()
        holdSeekTask?.cancel()
        holdSeekAutoRampTask?.cancel()
        sleepTimer.cancel()
        nowPlaying.detach()

        // A download has no server session of its own (its load stopped any
        // earlier one), so it saves its final position to the offline queue
        // and skips the server stop below, which would report against an old
        // session. The values are read now so the task doesn't read state
        // that's being torn down.
        let stopsServerSession = offlinePlaybackContext == nil
        if let offline = offlinePlaybackContext {
            let finalOfflinePosition = completionProgressPositionForCurrentItem()
            let endedNaturally = completedPlaybackContentId != nil
            // Holds `self` on purpose: this is the last write of the resume
            // point and mustn't be lost because the view model was released
            // between the dismissal and the hop to the main actor.
            Task { @MainActor in
                self.recordOfflineProgress(
                    context: offline,
                    position: finalOfflinePosition,
                    markCompleted: endedNaturally
                )
                // After the final write, so a watched download it held back
                // from deletion is judged on its final state.
                self.releaseOfflinePlaybackHold()
            }
        } else {
            releaseOfflinePlaybackHold()
        }

        // The real position is reported. Watched state is sent separately
        // after progress and Stop, with the same rule as offline playback.
        let finalPosition = senderPosition ?? completionProgressPositionForCurrentItem()
        let finalProgressEligible = progressIsEligible(at: finalPosition)
            || (pendingDecision != nil && hasStartedPlayback && mayReplaceSavedPlace(at: finalPosition))
        let finalPlace = placeToSave(at: finalPosition)
        let finalCompletedContentId = completedPlaybackContentId
        let changesPages = !leavesNoTrace || finalCompletedContentId != nil
        let playbackMutationContentIds = contentIdsNeedingDetailRefresh
        let completions = completedContentIdsNeedingDetailAdvance
        #if os(iOS) || os(tvOS)
        let refreshHome = refreshHomeAfterPlaybackWrite
        #endif
        let finalPlay = editionPlay
        // The title's page is back before the server answers, so another cut
        // can be picked there meanwhile.
        let closedAt = ContinuousClock.now
        let scrubPreviewShutdown = disposeVividPlayback()

        cleanupCompletionTask = Task {
            await pendingNaturalEndProgressTask?.value
            let ownsProgress = await pendingDecision?.value ?? !skipsFinalProgress
            if stopsServerSession && !ownsProgress {
                // Drain the bridge's pending writes and release the stream without
                // replacing the other device's progress with our last position.
                await sessionBridge.stopSession(
                    position: finalPlace, isPaused: true, eligible: false,
                    finalProgressAlreadyReported: true
                )
            } else if stopsServerSession {
                // The resume point goes first. Session bookkeeping and the
                // DELETE can finish afterwards; neither changes Continue
                // Watching, so making Home wait for them would only leave old
                // progress showing after the player has closed.
                let progressResult = await sessionBridge.reportProgress(
                    position: finalPlace,
                    isPaused: true,
                    eligible: finalProgressEligible,
                    completedContentId: finalCompletedContentId
                )
                if progressResult == .success, let finalPlay {
                    editionMemory.notePlace(finalPlace, for: finalPlay, isFinished: finalCompletedContentId != nil,
                                            sentAt: closedAt)
                }
                #if os(iOS) || os(tvOS)
                if progressResult == .success {
                    refreshHome?()
                    NotificationCenter.default.post(
                        name: .playbackProgressDidCommit,
                        object: PlaybackProgressCommittedEvent(
                            contentIds: playbackMutationContentIds,
                            completions: completions
                        )
                    )
                }
                #endif
                let stopProgressResult = await sessionBridge.stopSession(
                    position: finalPlace,
                    isPaused: true,
                    eligible: finalProgressEligible,
                    completedContentId: finalCompletedContentId,
                    finalProgressAlreadyReported: progressResult == .success
                )
                // The final report can be lost and Stop still arrive, with
                // the same position.
                if progressResult != .success, finalProgressEligible, stopProgressResult == .success, let finalPlay {
                    editionMemory.notePlace(finalPlace, for: finalPlay, isFinished: finalCompletedContentId != nil,
                                            sentAt: closedAt)
                }
                #if os(iOS) || os(tvOS)
                if progressResult != .success, changesPages {
                    refreshHome?()
                    let confirmed = PlaybackProgressCommitPolicy.confirmedCompletedContentIds(
                        Set(completions.keys),
                        initialResult: progressResult,
                        stopResult: stopProgressResult
                    )
                    NotificationCenter.default.post(
                        name: .playbackProgressDidCommit,
                        object: PlaybackProgressCommittedEvent(
                            contentIds: playbackMutationContentIds,
                            completions: completions.filter { confirmed.contains($0.key) }
                        )
                    )
                }
                #endif
                #if os(iOS)
                // Emby and Jellyfin apply their resume thresholds to the Stop
                // report, which can clear or finish what the progress write
                // just put in Continue Watching. Apple TV reloads Home once
                // cleanup ends; iPhone and iPad ask again here, as Home no
                // longer polls. `stopProgressResult` also covers the watched
                // write after Stop, so it isn't a sign Stop was refused.
                if progressResult == .success, MediaServerProvider.active != .silo {
                    refreshHome?()
                }
                #endif
            }
            await scrubPreviewShutdown?.value
            await realtimeClient.unbind()
        }
    }

    func waitForCleanupCompletion() async {
        // `onDisappear` calls `cleanup()` just before the Apple TV receiver
        // is unregistered. Yield briefly if teardown hasn't installed the
        // final progress task yet.
        for _ in 0..<100 where cleanupCompletionTask == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        await cleanupCompletionTask?.value
    }

    /// A safety net. SwiftUI normally calls `cleanup()` from
    /// `PlayerView.onDisappear`, but if that's missed in an edge case of sheet
    /// or navigation teardown the engine still has to go, so audio can't
    /// outlive the view. Disposing twice is harmless.
    deinit {
        print("[CMP-LIFE] deinit PlayerViewModel")
        MainActor.assumeIsolated {
            Self.logger.info("PlayerViewModel.deinit")
            isDisposed = true
            detachPlaybackQueue()
            // A player that missed cleanup() mustn't keep the direct
            // connection's engine alive; closing twice is harmless.
            SiloDirectConnection.shared.playerClosed(ObjectIdentifier(self))
            // Nor its hold on a download, which monitoring would then never
            // delete. Releasing twice is harmless.
            DownloadManager.shared.releasePlaybackHold(owner: ObjectIdentifier(self))
            playbackStatsRefreshTask?.cancel()
            transientRecoveryBudget.cancel()
            removeSystemObservers()
            freshLoadTask?.cancel()
            introDBLookupTask?.cancel()
            streamLoadGeneration &+= 1
            protocolV3ReplanTask?.cancel()
            seekReplanTask?.cancel()
            staleSessionRecoveryTask?.cancel()
            autoSkipIntroCountdownTask?.cancel()
            disposeVividPlayback()
            let realtimeClient = self.realtimeClient
            Task {
                await realtimeClient?.unbind()
            }
        }
    }
}
