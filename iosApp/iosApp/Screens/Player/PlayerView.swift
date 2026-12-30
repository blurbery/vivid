import SwiftUI
#if os(tvOS)
import UIKit
#endif

/// The full-screen player. It hosts the video surface from
/// `PlayerViewModel` and lays each platform's controls over it: touch
/// controls with anchored popovers on iPhone and iPad, and on Apple TV a
/// focus-driven transport bar with the floating HUD for routes, tracks,
/// chapters and playback settings.
struct PlayerView: View {
    let handoffID: UUID?
    let contentId: String
    let presentationID: UUID?
    let queueEntryID: UUID?
    let preferredFileId: Int?
    let preferredAudioTrackIndex: Int?
    let preferredSubtitleTrackIndex: Int?
    /// Set when the caller asked to start over instead of resuming where
    /// the server left off. The session bridge receives it so direct play
    /// and transcodes start at the same place.
    let startFromBeginning: Bool
    let resumePositionOverride: Double?
    /// A Home card's position, for an item fetched without progress.
    let cardPosition: Double?
    /// The cut to play when no file is named, for a title with more than one.
    let edition: String?
    let prefersLastUsedVersion: Bool
    let movieLimit: MoviePlaybackLimit?
    /// Set to play a finished download offline. Loading then goes through
    /// `OfflinePlaybackBuilder` (the saved manifest and the local file, no
    /// server session), so it works without a network and progress waits for
    /// the next `/sync/progress` upload.
    let offlineDownloadId: String?
    /// Set when the downloaded copy may take over a start the server never
    /// answers.
    let downloadStandIn: DownloadStandIn?
    /// When the viewer asked for this title, from the router; nil when
    /// nobody at this device did. Appearing on screen is never the viewer's
    /// action: only this stamp lets the first load play while playback is
    /// held.
    let viewerStart: ViewerStartStamp?
    /// Artwork the presenting screen already has. With it, Now Playing
    /// doesn't fetch the catalogue item just for artwork; without it, the
    /// usual fetch while preparing runs.
    let posterURLHint: String?
    let backdropURLHint: String?
    let onPlaybackStarted: (() -> Void)?
    let onDismissRequested: (() -> Void)?

    /// Set when this is Live's player, which is also a small picture in a
    /// page and has a model of its own (`+Live`).
    let live: LiveStage?

    /// The model playing here.
    var player: PlayerViewModel {
        get { live?.player ?? ownPlayer }
        nonmutating set { ownPlayer = newValue }
    }
    @State private var ownPlayer = PlayerViewModel()
    @State var liveIsOpen = false
    @State var hasReportedPlayback = false
    @Environment(\.dismiss) var dismiss
    #if os(iOS)
    @State var orientation = PlayerOrientationCoordinator.shared
    /// Set while an iPhone Duo is half folded like a laptop: video above the
    /// crease, controls below.
    @State var duoTabletop: DuoTabletop?
    /// Held here rather than by the controls, which Next Up takes away, so
    /// the level set lasts until the player closes.
    @State var brightness = MobilePlayerBrightness()
    #endif
    #if os(tvOS)
    @Environment(\.scenePhase) var scenePhase
    @State var isOnScreen = false
    @State var showsTimelinePeek = false
    @State var timeReadout: TVPlayerTimeDisplayMode = .elapsedRemaining
    @State var timelineFocusRequest: TVTimelineSelectionRequest?
    @State var peekHideTask: Task<Void, Never>?
    @State var touchMayToggleReadout = false
    #endif

    init(
        handoffID: UUID? = nil,
        contentId: String,
        presentationID: UUID? = nil,
        queueEntryID: UUID? = nil,
        preferredFileId: Int? = nil,
        preferredAudioTrackIndex: Int? = nil,
        preferredSubtitleTrackIndex: Int? = nil,
        startFromBeginning: Bool = false,
        resumePositionOverride: Double? = nil,
        cardPosition: Double? = nil,
        edition: String? = nil,
        prefersLastUsedVersion: Bool = false,
        movieLimit: MoviePlaybackLimit? = nil,
        offlineDownloadId: String? = nil,
        downloadStandIn: DownloadStandIn? = nil,
        viewerStart: ViewerStartStamp? = nil,
        posterURLHint: String? = nil,
        backdropURLHint: String? = nil,
        onPlaybackStarted: (() -> Void)? = nil,
        onDismissRequested: (() -> Void)? = nil,
        live: LiveStage? = nil
    ) {
        self.handoffID = handoffID
        self.contentId = contentId
        self.presentationID = presentationID
        self.queueEntryID = queueEntryID
        self.preferredFileId = preferredFileId
        self.preferredAudioTrackIndex = preferredAudioTrackIndex
        self.preferredSubtitleTrackIndex = preferredSubtitleTrackIndex
        self.startFromBeginning = startFromBeginning
        self.resumePositionOverride = resumePositionOverride
        self.cardPosition = cardPosition
        self.edition = edition
        self.prefersLastUsedVersion = prefersLastUsedVersion
        self.movieLimit = movieLimit
        self.offlineDownloadId = offlineDownloadId
        self.downloadStandIn = downloadStandIn
        self.viewerStart = viewerStart
        self.posterURLHint = posterURLHint
        self.backdropURLHint = backdropURLHint
        self.onPlaybackStarted = onPlaybackStarted
        self.onDismissRequested = onDismissRequested
        self.live = live
    }

    init(live: LiveStage) {
        self.init(contentId: "", live: live)
    }

    var body: some View {
        if let live {
            liveBody(live)
        } else {
            fullScreenBody
        }
    }

    private var fullScreenBody: some View {
        PlayerSurfaceLayout(isPreview: player.showNextUpScreen,
                            isTransitioning: player.isNextUpTransitioning,
                            topRegionHeight: tabletopVideoHeight) {
            videoLayer
        } content: {
            backdropLayer
        }
        .overlay(alignment: .top) { foregroundLayer }
        #if os(iOS)
        .overlay(alignment: .topTrailing) { rotationButtons }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
            orientation.refreshInterfaceOrientation()
        }
        .onChange(of: hasFailure) { _, failed in
            if failed, !player.hasShownPicture { orientation.playbackFailedBeforePicture() }
        }
        .onChange(of: player.hasShownPicture) { _, shown in
            if shown { orientation.firstPictureArrived() }
        }
        .onDuoTabletopChange { tabletop in
            duoTabletop = tabletop
            orientation.setDuoTabletop(tabletop != nil)
        }
        .mobilePlayerKeyboardShortcuts(player, onClose: closePlayer)
        .modifier(MobilePlayerVoiceOver(viewModel: player, onClose: closePlayer))
        #endif
        #if os(tvOS)
        // The remote's Play/Pause button always works, and on Next Up it
        // starts the next episode.
        .onPlayPauseCommand(perform: handlePlayPausePress)
        // Menu unwinds one layer at a time (see `handleMenuPress`). It sits
        // on the whole screen so it still works if focus has wandered; the
        // HUD's own `onExitCommand` deals with the usual case of focus inside
        // it.
        .onExitCommand(perform: handleMenuPress)
        #endif
        .onChange(of: player.settings.introDBEnabled) { _, _ in
            player.refreshIntroDBPreference()
        }
        .onChange(of: player.isPlaying) { _, playing in
            reportFirstPlayback(playing)
        }
        #if os(tvOS)
        .onChange(of: scenePhase) { _, phase in
            guard isOnScreen else { return }
            updateIdleTimer(for: phase)
        }
        .onChange(of: player.allowsDeviceSleep) { _, _ in
            guard isOnScreen else { return }
            updateIdleTimer(for: scenePhase)
        }
        .onChange(of: player.showControls) { _, shown in
            controlsVisibilityChanged(shown)
        }
        #endif
        .onChange(of: player.remoteDismissToken) { _, token in
            if token != nil { closePlayer() }
        }
        #if os(iOS)
        .onChange(of: player.pictureInPictureMinimiseToken) { _, token in
            if token != nil { minimiseForPictureInPicture() }
        }
        #endif
        .onAppear(perform: presentationDidAppear)
        .onDisappear(perform: presentationDidDisappear)
        .vividStatusBarHidden()
        #if !os(tvOS)
        .navigationBarHidden(true)
        #endif
        .preferredColorScheme(.dark)
    }

    // MARK: Layers

    var hasFailure: Bool { player.error != nil }

    /// The video, hidden behind the failure panel when playback has failed.
    var videoLayer: some View {
        surfaceWithSubtitles()
            .opacity(hasFailure ? 0 : 1)
            .accessibilityHidden(hasFailure)
    }

    /// Black behind the video, and the Next Up screen once it has settled.
    var backdropLayer: some View {
        ZStack {
            // Live's is already as big as its picture (`+Live`).
            Color.black.ignoresSafeArea(edges: live == nil ? .all : [])
                #if os(iOS)
                .onTapGesture(perform: revealControlsBeforeLoad)
                #endif
            if showsNextUpScreen {
                if let live {
                    nextUpScreen.safeAreaPadding(live.insets)
                } else {
                    nextUpScreen
                }
            }
        }
    }

    private var nextUpScreen: PlayerNextUpScreen {
        #if os(iOS)
        PlayerNextUpScreen(viewModel: player, onClose: closePlayer, tabletop: duoTabletop)
        #else
        PlayerNextUpScreen(viewModel: player, onClose: closePlayer)
        #endif
    }

    private var showsNextUpScreen: Bool {
        player.showNextUpScreen && !player.isNextUpTransitioning && !hasFailure
    }

    /// The failure panel, or the controls and loading indicator.
    var foregroundLayer: some View {
        ZStack(alignment: .top) {
            if let error = player.error {
                PlaybackFailurePanel(error: error, isLongPause: player.endedByLongPause,
                                     onRetry: player.retry, onBack: closePlayer)
            } else {
                #if os(iOS)
                MobilePlayerVoiceOverSurface(viewModel: player, isHalfFolded: duoTabletop != nil)
                // Next Up has its own X beside Play Now. This one only covers
                // the wait for the next episode's first picture, when neither
                // Next Up nor the controls are on screen.
                if player.showNextUpScreen, player.isNextUpTransitioning { earlyCloseButton }
                #endif
                if !player.showNextUpScreen {
                    playbackControls
                }

                PlayerLoadingIndicator(
                    isLoading: player.isLoading,
                    isBuffering: player.isBuffering,
                    isPlaying: player.isPlaying,
                    currentTime: { player.currentTime }
                )
                #if os(iOS)
                .duoPlayerFullWidth()
                .duoTabletopTopHalf(duoTabletop)
                #endif
            }
        }
    }

    /// The controls shown while an item plays (not on Next Up).
    @ViewBuilder
    private var playbackControls: some View {
        #if os(tvOS)
        if remoteCaptureIsActive {
            TVPressCaptureView(
                onArrowTap: handleArrowTap,
                onArrowHoldBegin: handleArrowHold,
                onDirectionalPressBegan: { touchMayToggleReadout = false },
                onTouchSurfaceContactBegan: peekTouchBegan,
                onTouchSurfaceContactEnded: peekTouchEnded,
                onTouchSurfaceContactCancelled: peekTouchCancelled,
                onSelect: handleSelectPress
            )
            .ignoresSafeArea()
        }

        if mountsTransportControls {
            TVPlayerControls(
                viewModel: player,
                showsTimelinePreview: showsTimelinePeek,
                timeDisplayMode: timeReadout,
                timelineSelectionRequest: timelineFocusRequest,
                onToggleTimeDisplayMode: toggleTimeDisplayModeAnimated,
                onDismiss: { closePlayer() }
            )
        }

        // While a hold-to-seek session runs, the transport bar is unmounted so
        // the capture view keeps focus, which makes this chip the only
        // feedback until Select commits or Menu cancels.
        if player.isHoldSeeking {
            HoldSeekIndicator(
                rate: player.holdSeekRate,
                previewTime: player.scrubPreviewTime,
                duration: player.duration,
                previewImage: player.scrubPreviewImage
            )
            .transition(.opacity)
            .allowsHitTesting(false)
        }
        #else
        // The controls (with their own close button) only appear once the
        // file has opened, so until then a tap shows this close button.
        // Apple TV closes with Menu instead.
        if player.isLoading {
            earlyCloseButton
        }

        if !player.isLoading {
            // The invisible gestures (tap to show or hide, double-tap to
            // skip, hold for 2x, pinch) sit under the buttons.
            MobilePlayerGestureLayer(viewModel: player)
                .duoTabletopTopHalf(duoTabletop)
        }
        MobilePlayerControls(
            viewModel: player,
            onDismiss: { closePlayer() },
            brightness: brightness,
            tabletop: duoTabletop
        )
        #endif

        if let notice = player.activeNotice {
            PlayerNoticeOverlay(notice: notice)
        }
    }

    /// The video surface. Apple TV drives it through focus; on iPhone and
    /// iPad the touch gestures live in `MobilePlayerGestureLayer` above it.
    /// Vivid chooses the native or software route behind this one surface.
    private func surfaceWithSubtitles() -> some View {
        VividPlayerSurface(engine: player.vividEngine)
            // Each engine draws into its own host view, which the
            // representable hands over only when it's made. A cover that
            // adopts a running session after Picture in Picture starts with
            // a placeholder model, so a new engine needs a new surface.
            .id(ObjectIdentifier(player.vividEngine))
            .background(Color.black)
            .overlay {
                #if os(iOS)
                // While an AirPlay receiver has the title the phone keeps
                // only its black video area; the receiver shows subtitles.
                if !player.isAirPlayVideoHandedOff { subtitleLayer }
                #else
                subtitleLayer
                #endif
            }
    }

    private var subtitleLayer: some View {
        VividSubtitleOverlay(
            engine: player.vividEngine,
            sourceTime: { player.currentTime },
            primaryUsesMovieTimeline: player.subtitleUsesMovieTimeline(player.selectedSubtitleId),
            secondaryUsesMovieTimeline: player.subtitleUsesMovieTimeline(player.selectedSecondarySubtitleId, slot: .secondary),
            appearance: player.settings.effectiveSubtitleAppearance,
            subtitleSyncMs: player.subtitleDelayMs,
            secondarySubtitleSyncMs: player.secondarySubtitleDelayMs
        )
        .onChange(of: player.settings.effectiveSubtitleAppearance, initial: true) {
            player.applySubtitleAppearanceToPlayer()
        }
        .onChange(of: [player.subtitleDelayMs, player.secondarySubtitleDelayMs]) {
            // Switching to or from an OpenSubtitles file changes these too.
            player.applySubtitleAppearanceToPlayer()
        }
    }

    /// How tall the video is above the crease of a half-folded iPhone Duo.
    var tabletopVideoHeight: CGFloat? {
        #if os(iOS)
        duoTabletop?.crease.minY
        #else
        nil
        #endif
    }
}
