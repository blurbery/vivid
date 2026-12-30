import SwiftUI

/// The Next Up screen at the end of an episode. The persistent player
/// surface shrinks into the preview slot this screen marks out, and that
/// slot is the way back to the episode: a tap on iPhone and iPad, Select on
/// Apple TV.
struct PlayerNextUpScreen: View {
    let viewModel: PlayerViewModel
    var player: PlayerViewModel { viewModel }
    /// Leaves the player.
    let onClose: () -> Void
    #if os(iOS)
    /// The iPhone Duo half folded, when the video keeps the top half.
    var tabletop: DuoTabletop? = nil
    #endif

    #if os(tvOS)
    enum Focus: Hashable {
        case playNow
        case close
        case preview
        case autoPlay
    }

    @FocusState var focus: Focus?
    @State var playNowPressed = false
    @State var closePressed = false
    @State var initialFocusRequested = false
    @Namespace var defaultFocusNamespace
    static let captionSize: CGFloat = 19
    #else
    private static let captionSize: CGFloat = 13
    #endif

    var nextEpisode: PlayerNextUpEpisode? { player.nextUpEpisode }
    var hasNextEpisode: Bool { nextEpisode != nil }
    /// The next episode failed to start, so Try Again takes Play Now's place.
    var triesAgain: Bool { player.canTryNextEpisodeAgain }
    var hasPlayButton: Bool { hasNextEpisode || triesAgain }
    var playIcon: String { triesAgain ? "arrow.clockwise" : "play.fill" }
    var playTitle: LocalizedStringKey { triesAgain ? "Try Again" : "Play Now" }
    var isFindingEpisode: Bool { player.isLoadingNextUpEpisode }
    var videoEnded: Bool { player.nextUpScreenVideoEnded }
    var isMovie: Bool {
        if let programme = player.nextProgramme { return programme.isMovie }
        if let queued = player.queuedNextUpEntry { return queued.seasonNumber == nil || queued.episodeNumber == nil }
        return player.currentWatchDetail.map { $0.type != "episode" } ?? false
    }

    /// The series name for an episode, or the movie's title: the logo's
    /// label, and what shows when there's no logo.
    var titleName: String? {
        // A channel's next title can be of another series, or a movie after
        // an episode, so it never takes its name from the one that's ending.
        if let programme = player.nextProgramme { return programme.artwork.title }
        if let queued = player.queuedNextUpEntry {
            let candidates = isMovie ? [queued.title, player.nextUpTitleArtwork?.title]
                : [queued.seriesTitle, player.nextUpTitleArtwork?.title, queued.title]
            return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
        }
        let detail = player.currentWatchDetail
        let name = isMovie
            ? detail?.title ?? player.nextUpTitleArtwork?.title
            : nextEpisode?.seriesTitle ?? detail?.seriesTitle ?? player.nextUpTitleArtwork?.title
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name
    }

    /// The backdrop is decoded this small and blurred once by the image
    /// pipeline, then drawn under a flat dark layer. Nothing blurs per frame
    /// while the mini player's video keeps playing above it.
    #if os(tvOS)
    private static let backdropDecodeSize = CGSize(width: 480, height: 270)
    #else
    // Sizes are multiplied by the screen scale, which is 3 on an iPhone.
    private static let backdropDecodeSize = CGSize(width: 240, height: 135)
    #endif
    private static let backdropSoftening: Float = 0.02

    var body: some View {
        let change = Animation.easeInOut(duration: 0.2)
        return GeometryReader { proxy in
            ZStack {
                // Clear, so the artwork behind the screen shows through.
                Color.clear.ignoresSafeArea()
                    #if os(iOS)
                    // A tap on the background shows or hides the rotation
                    // buttons without catching Play Now, Close or Auto Play.
                    .contentShape(Rectangle())
                    .onTapGesture { player.toggleControls(cause: .nextUpTap) }
                    #endif
                #if os(tvOS)
                tvLayout(in: proxy.size)
                #else
                if let tabletop {
                    tabletopLayout(tabletop, in: proxy)
                } else {
                    PlayerNextUpMobileLayout {
                        previewSlot()
                    } panel: { compact in
                        mobileNextUpPanel(compact: compact)
                            .anchorPreference(key: PlayerPreviewBoundsKey.self, value: .bounds) { .init(actions: $0) }
                    } extras: {
                    }
                    .padding(.top, MobilePlayerRotationControls.topClearance)
                }
                #endif
            }
            // The artwork is decoration and mustn't grow this ZStack's ideal
            // size, so the whole screen is pinned to the real viewport.
            .frame(width: proxy.size.width, height: proxy.size.height)
            .background { backdrop }
            .clipped()
        }
        #if os(tvOS)
        .ignoresSafeArea()
        #endif
        .animation(change, value: player.nextUpCountdownSeconds)
        .animation(change, value: player.nextUpEpisode)
        .animation(change, value: player.nextUpCarouselItems)
        .animation(change, value: player.nextUpTitleArtwork)
        #if os(tvOS)
        .onAppear(perform: focusFirstActionOnce)
        .onChange(of: player.nextUpEpisode?.contentId) { _, _ in
            focusFirstActionOnce()
        }
        #endif
    }

    /// The transparent slot the shrunken player surface is drawn into. It's
    /// a button, so the mini player itself is Keep Watching. The surface is
    /// drawn above it without taking touches or focus, so it reports its
    /// focus with its bounds and the surface draws the ring. `fillsFrame`
    /// makes it fill the space it's given instead of a 16:9 box.
    func previewSlot(fillsFrame: Bool = false) -> some View {
        Button {
            // With nothing left to go back to (an autoplay failure can
            // dispose the old playback), the player closes instead.
            if !player.keepWatchingCurrentEpisode() {
                onClose()
            }
        } label: {
            if fillsFrame {
                Color.clear
            } else {
                Color.clear.aspectRatio(16 / 9, contentMode: .fit)
            }
        }
        .buttonStyle(NextUpPreviewButtonStyle())
        .disabled(player.isNextUpTransitioning)
        .accessibilityLabel("Keep Watching")
        .accessibilityIdentifier("next-up-preview")
        #if os(tvOS)
        .focused($focus, equals: .preview)
        .prefersDefaultFocus(!hasNextEpisode && !videoEnded, in: defaultFocusNamespace)
        .onMoveCommand { direction in
            player.noteViewer()
            // The actions sit below and to the left of the mini player, out
            // of the focus engine's straight-line reach.
            if direction == .down || direction == .left {
                focus = actionFocus
            }
        }
        #endif
        .anchorPreference(key: PlayerPreviewBoundsKey.self, value: .bounds) {
            .init(bounds: $0, isFocused: previewIsFocused)
        }
    }

    private var previewIsFocused: Bool {
        #if os(tvOS)
        focus == .preview
        #else
        false
        #endif
    }

    private var backdrop: some View {
        ZStack {
            Color.black
            if let artwork = backdropArtwork {
                AsyncImageView(
                    url: artwork.url,
                    thumbhash: artwork.thumbhash,
                    targetSize: Self.backdropDecodeSize,
                    placeholderStyle: .clear,
                    softening: Self.backdropSoftening
                )
                .scaledToFill()
                .overlay(Color.black.opacity(0.52))
                .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    /// The series or movie background, else the next episode's still, else
    /// the first On Deck item's artwork.
    private var backdropArtwork: (url: String, thumbhash: String?)? {
        if let backdrop = player.nextUpTitleArtwork?.backdropUrl {
            return (backdrop, player.nextUpTitleArtwork?.backdropThumbhash)
        }
        if let still = nextEpisode?.stillUrl {
            return (still, nextEpisode?.stillThumbhash)
        }
        guard let first = player.nextUpCarouselItems.first, let artwork = first.artworkUrl else { return nil }
        return (artwork, first.artworkThumbhash)
    }

    var autoPlayToggle: some View {
        Button {
            player.setNextUpAutoPlayEnabled(!player.settings.autoPlayNextEpisode)
        } label: {
            Text(player.settings.autoPlayNextEpisode ? "Auto-play is On" : "Auto-play is Off")
                .vividFont(size: Self.captionSize, weight: .semibold)
        }
        .buttonStyle(AutoPlayToggleButtonStyle())
        #if os(tvOS)
        .focused($focus, equals: .autoPlay)
        .onMoveCommand { direction in
            player.noteViewer()
            // Nothing sits below the toggle on Apple TV.
            if direction == .up {
                focus = actionFocus
            }
        }
        #endif
    }

    var finishedMessage: String {
        if player.nextUpStartError != nil {
            return String(localized: "Couldn't start the next episode. Try again or go back.")
        }
        if player.nextUpLookupError != nil {
            return String(localized: "Couldn't load the next episode. Go back to choose something else.")
        }
        if let missing = player.nextEpisodeNotDownloaded { return missing.message }
        return String(localized: "No next episode is available.")
    }

    @ViewBuilder
    var countdown: some View {
        if let seconds = player.nextUpCountdownSeconds {
            CountdownRing(seconds: seconds, totalSeconds: player.nextUpCountdownTotalSeconds)
        }
    }
}

/// The mini player's button draws nothing: the video is drawn above it, and
/// so is its focus ring.
private struct NextUpPreviewButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            #if os(tvOS)
            .focusEffectDisabled()
            #endif
    }
}

private struct AutoPlayToggleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        AutoPlayToggleLabel(configuration: configuration)
    }
}

/// A view of its own so it can read the button's focus from the
/// environment.
private struct AutoPlayToggleLabel: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        let scale: CGFloat = configuration.isPressed ? 0.98 : (isFocused ? 1.04 : 1.0)
        configuration.label
            .foregroundStyle(.white.opacity(isFocused ? 0.92 : 0.54))
            .padding(.horizontal, 22)
            .padding(.vertical, 10)
            .overlay(Capsule().stroke(.white.opacity(isFocused ? 0.55 : 0), lineWidth: 1.5))
            .scaleEffect(scale)
            #if os(tvOS)
            .focusEffectDisabled()
            #endif
            .animation(VividTheme.springAnimation, value: isFocused)
            .animation(.easeOut(duration: VividTheme.fastDuration), value: configuration.isPressed)
    }
}

/// The Next Up countdown: a ring that empties as the seconds run down.
private struct CountdownRing: View {
    let seconds: Int
    let totalSeconds: Int

    #if os(tvOS)
    private let diameter: CGFloat = 58
    private let digitSize: CGFloat = 24
    #else
    private let diameter: CGFloat = 44
    private let digitSize: CGFloat = 17
    #endif

    var body: some View {
        ZStack {
            Circle()
                .stroke(.white.opacity(0.12), lineWidth: 3)
            Circle()
                .trim(from: 0, to: remaining)
                .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(seconds)")
                .font(.system(size: digitSize, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityLabel("Playing next in \(seconds) seconds")
    }

    /// The share of the countdown left, from 0 to 1.
    private var remaining: Double {
        guard totalSeconds > 0 else { return 0 }
        return min(1, max(0, Double(seconds) / Double(totalSeconds)))
    }
}
