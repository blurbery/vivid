#if os(tvOS)
import SwiftUI

/// A horizontal row of episode cards for one season, used on the season page
/// and on an episode that couldn't open its series.
struct TVEpisodeRail: View {
    private let episodes: [EpisodeListItem]
    private let onSelect: (String) -> Void
    private let spoilerSeasons: [Season]
    private let onPlay: ((String) -> Void)?
    private let onFocusedEpisodeChange: ((String?) -> Void)?
    private let onSetWatched: ((_ contentId: String, _ played: Bool) async -> Bool)?
    private let onSetFavorite: ((_ contentId: String, _ isFavorite: Bool) async -> Bool)?
    private let currentContentId: String?
    private let currentContentIsFavorite: Bool
    private let favoriteStates: [String: Bool]
    private let prefersCurrentContentFocus: Bool
    private let cardWidth: CGFloat
    private let cardSpacing: CGFloat
    private let anchorsFocusedCard: Bool
    /// Set when the rail takes the place of a focused Try Again:
    /// its first card then takes the focus, once.
    @Binding private var claimsFocus: Bool

    /// Episode stills are 400 by 225 points, the size of the series page's
    /// episode shelf.
    static let defaultCardWidth: CGFloat = 400
    static let defaultCardHeight: CGFloat = defaultCardWidth * 9 / 16

    @State private var homeCards = TVHomeCardPreferences.shared
    @FocusState private var focusedId: String?
    @Environment(EpisodeReveals.self) private var reveals: EpisodeReveals?

    init(
        episodes: [EpisodeListItem],
        onSelect: @escaping (String) -> Void,
        spoilerSeasons: [Season] = [],
        onPlay: ((String) -> Void)? = nil,
        onFocusedEpisodeChange: ((String?) -> Void)? = nil,
        onSetWatched: ((_ contentId: String, _ played: Bool) async -> Bool)? = nil,
        onSetFavorite: ((_ contentId: String, _ isFavorite: Bool) async -> Bool)? = nil,
        currentContentId: String? = nil,
        currentContentIsFavorite: Bool = false,
        favoriteStates: [String: Bool] = [:],
        prefersCurrentContentFocus: Bool = false,
        cardWidth: CGFloat = TVEpisodeRail.defaultCardWidth,
        cardSpacing: CGFloat = 54,
        anchorsFocusedCard: Bool = false,
        claimsFocus: Binding<Bool> = .constant(false)
    ) {
        _claimsFocus = claimsFocus
        self.episodes = episodes
        self.onSelect = onSelect
        self.spoilerSeasons = spoilerSeasons
        self.onPlay = onPlay
        self.onFocusedEpisodeChange = onFocusedEpisodeChange
        self.onSetWatched = onSetWatched
        self.onSetFavorite = onSetFavorite
        self.currentContentId = currentContentId
        self.currentContentIsFavorite = currentContentIsFavorite
        self.favoriteStates = favoriteStates
        self.prefersCurrentContentFocus = prefersCurrentContentFocus
        self.cardWidth = cardWidth
        self.cardSpacing = cardSpacing
        self.anchorsFocusedCard = anchorsFocusedCard
    }

    /// The episodes as shown, with Hide Episode Spoilers applied.
    private var shownEpisodes: [EpisodeListItem] {
        let settings = PlayerSettings.shared
        let scope = settings.episodeSpoilerScope
        guard scope != .off, let first = episodes.first else { return episodes }
        let position = EpisodeSpoilerPolicy.position(
            for: scope,
            seasons: spoilerSeasons,
            pages: [first.seasonNumber: episodes.filter { !$0.isUpcoming }],
            upcoming: [first.seasonNumber: episodes.filter(\.isUpcoming)]
        )
        return EpisodeSpoilerPolicy.cover(
            episodes, after: position, hiding: settings.episodeSpoilerContent, hidingTitles: settings.hidesEpisodeTitles,
            revealed: reveals?.episodeIds ?? []
        )
    }

    var body: some View {
        let caption = homeCards.presentation.caption
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: cardSpacing) {
                    ForEach(shownEpisodes, id: \.contentId) { episode in
                        card(for: episode, width: cardWidth, caption: caption)
                            .id(episode.contentId)
                    }
                }
                .scrollTargetLayout()
                .padding(.vertical, 12)
            }
            .scrollIndicators(.hidden)
            .modifier(TVEpisodeRailTargeting(viewAligned: anchorsFocusedCard))
            .scrollClipDisabled()
            .focusSection()
            .modifier(TVEpisodeRailDefaultFocus(
                focus: $focusedId,
                currentId: prefersCurrentContentFocus ? currentContentId : nil
            ))
            .onChange(of: focusedId) { _, newValue in
                onFocusedEpisodeChange?(newValue)
            }
            .onAppear {
                if claimsFocus {
                    claimsFocus = false
                    focusedId = episodes.first?.contentId
                    return
                }
                guard let currentContentId else { return }
                let anchor: UnitPoint = anchorsFocusedCard ? .leading : .center
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: VividTheme.normalDuration)) {
                        proxy.scrollTo(currentContentId, anchor: anchor)
                    }
                }
            }
            .onDisappear {
                onFocusedEpisodeChange?(nil)
            }
        }
    }

    private func card(for episode: EpisodeListItem, width: CGFloat, caption: CardCaptionStyle) -> some View {
        let id = episode.contentId
        let isCurrent = id == currentContentId
        return TVEpisodeRailCard(
            episode: episode,
            cardWidth: width,
            caption: caption,
            isCurrent: isCurrent,
            isFavorite: isCurrent ? currentContentIsFavorite : (favoriteStates[id] ?? false),
            focus: $focusedId,
            onSelect: { onSelect(id) },
            onPlay: onPlay.map { play in { play(id) } },
            onSetWatched: onSetWatched.map { action in { played in await action(id, played) } },
            onSetFavorite: onSetFavorite.map { action in { favorite in await action(id, favorite) } }
        )
    }
}

/// What Apple TV's detail pages say, over Try Again, where episodes that
/// couldn't be read would be.
struct TVEpisodesFailedMessage: View {
    var body: some View {
        Text("Couldn’t load episodes")
            .font(.system(size: 22))
            .foregroundStyle(Color.vividSecondaryText)
    }
}

/// The message and Try Again on the separate season and episode pages. It
/// stays while they load, so focus stays with it, and `hadFocus` tells the
/// rail that replaces it to take that focus.
struct TVEpisodesRetry: View {
    let viewModel: ItemDetailViewModel
    @Binding var hadFocus: Bool

    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            TVEpisodesFailedMessage()
            Button("Try Again") {
                Task {
                    await viewModel.retryEpisodes()
                    // An empty season has no rail to take the focus.
                    if viewModel.episodes.isEmpty, viewModel.missingSeasonNumber == nil { hadFocus = false }
                }
            }
            .focused($isFocused)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        .onChange(of: isFocused) { _, focused in
            if focused {
                hadFocus = true
            } else if viewModel.episodes.isEmpty {
                hadFocus = false
            }
        }
    }
}

private struct TVEpisodeRailTargeting: ViewModifier {
    let viewAligned: Bool

    func body(content: Content) -> some View {
        if viewAligned {
            content.scrollTargetBehavior(.viewAligned)
        } else {
            content
        }
    }
}

private struct TVEpisodeRailDefaultFocus: ViewModifier {
    var focus: FocusState<String?>.Binding
    let currentId: String?

    func body(content: Content) -> some View {
        if let currentId {
            content.defaultFocus(focus, currentId, priority: .userInitiated)
        } else {
            content
        }
    }
}

/// One episode in the rail: its still with the status row (the resume bar
/// on its bottom edge, and a pill with the time left or the watched tick),
/// and the title below when the interface's caption choice shows one.
private struct TVEpisodeRailCard: View {
    let episode: EpisodeListItem
    let cardWidth: CGFloat
    let caption: CardCaptionStyle
    let isCurrent: Bool
    let isFavorite: Bool
    var focus: FocusState<String?>.Binding
    let onSelect: () -> Void
    let onPlay: (() -> Void)?
    let onSetWatched: ((Bool) async -> Bool)?
    let onSetFavorite: ((Bool) async -> Bool)?

    @State private var watchedOverride: Bool?
    @State private var favoriteOverride: Bool?

    private var isFocused: Bool { focus.wrappedValue == episode.contentId }
    private var stillSize: CGSize { CGSize(width: cardWidth, height: cardWidth * 9 / 16) }
    private var isWatched: Bool { watchedOverride ?? episode.userData?.played ?? false }
    private var isFavoriteShown: Bool { favoriteOverride ?? isFavorite }
    private var hasMenu: Bool { !episode.isUpcoming && (onPlay != nil || onSetWatched != nil || onSetFavorite != nil) }

    var body: some View {
        // An upcoming episode takes focus, so the row can be read to its
        // end, but Select does nothing.
        Button { if !episode.isUpcoming { onSelect() } } label: {
            VStack(alignment: .leading, spacing: 18) {
                still
                if caption.showsTitle {
                    captionView
                }
            }
            .frame(width: cardWidth, alignment: .leading)
            .overlay { TVTitleFocusRing() }
        }
        .buttonStyle(.card)
        .focused(focus, equals: episode.contentId)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
        .modifier(TVEpisodeCardMenu(
            isEnabled: hasMenu,
            episode: episode,
            isWatched: isWatched,
            isFavorite: isFavoriteShown,
            onPlay: onPlay,
            onToggleWatched: onSetWatched.map { _ in toggleWatched },
            onToggleFavorite: onSetFavorite.map { _ in toggleFavorite }
        ))
        .onChange(of: episode.userData?.played) { _, played in
            if let played, played == watchedOverride { watchedOverride = nil }
        }
        .onChange(of: isFavorite) { _, favorite in
            if favorite == favoriteOverride { favoriteOverride = nil }
        }
    }

    private var still: some View {
        let hidesSpoilers = episode.blursStill
        return ZStack(alignment: .bottom) {
            Color.vividSurfaceElevated
            if let url = episode.stillUrl, !url.isEmpty {
                CachedAsyncImage(
                    url: url,
                    targetSize: hidesSpoilers ? EpisodeSpoilerPolicy.coveredStillDecodeSize : stillSize,
                    thumbhash: episode.stillThumbhash,
                    contentMode: .fill,
                    softening: hidesSpoilers ? EpisodeSpoilerPolicy.coveredStillSoftening : nil
                )
                .frame(width: stillSize.width, height: stillSize.height)
                .spoilerCovered(hidesSpoilers, symbolSize: 40)
                .upcomingArtwork(episode, symbolSize: 48)
            } else {
                Image(systemName: "film")
                    .font(.system(size: 48))
                    .foregroundStyle(Color.vividSecondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if episode.isUpcoming {
                // These cards have no date line.
                UpcomingEpisodePill(episode: episode, showsDate: true)
            } else {
                MediaRuntimeStatusOverlay(
                    isPlayed: isWatched,
                    duration: episode.userData?.durationSeconds,
                    progress: resumeProgress?.fraction,
                    runtimeMinutes: episode.runtime,
                    metrics: .standard
                )
            }
        }
        .frame(width: stillSize.width, height: stillSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay {
            if isCurrent, !isFocused {
                RoundedRectangle(cornerRadius: 18)
                    .stroke(Color.white.opacity(0.7), lineWidth: 2)
            }
        }
    }

    /// Hidden as soon as the episode is marked watched or unwatched here.
    private var resumeProgress: (fraction: Double, duration: Double)? {
        guard watchedOverride == nil,
              let duration = episode.userData?.durationSeconds, duration > 0,
              let position = episode.userData?.positionSeconds, position > 0, position < duration else { return nil }
        return (position / duration, duration)
    }

    private var captionView: some View {
        // The runtime sits in the pill on the still.
        titleText
            .font(.system(size: 28, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(isCurrent || isFocused ? Color.vividTextPrimary : Color.vividTextStrong)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var titleText: Text {
        // A missing or blank title falls back to the episode number.
        if let title = EpisodeCardCaption.ownTitle(episode.title) {
            return Text(verbatim: title)
        }
        return Text("Episode \(String(episode.episodeNumber))")
    }

    private var accessibilityLabel: String {
        var parts: [String] = []
        if episode.isUpcoming {
            parts.append(UpcomingEpisodes.spoken(episode))
        } else if let aired = DetailDateFormatting.abbreviatedDate(episode.airDate) {
            parts.append(aired)
        }
        if !episode.isUpcoming, let runtime = episode.runtime, runtime > 0 {
            parts.append(TVHeroMetadata.shortRuntime(runtime))
        }
        return episodeRailAccessibilityLabel(
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber,
            title: episode.title,
            metadata: parts.isEmpty ? nil : parts.joined(separator: "  \u{00B7}  "),
            isCurrent: isCurrent,
            isPlayed: isWatched
        )
    }

    private func toggleWatched() {
        guard let onSetWatched else { return }
        let played = !isWatched
        watchedOverride = played
        Task {
            let succeeded = await onSetWatched(played)
            if !succeeded { watchedOverride = nil }
        }
    }

    private func toggleFavorite() {
        guard let onSetFavorite else { return }
        let favorite = !isFavoriteShown
        favoriteOverride = favorite
        Task {
            let succeeded = await onSetFavorite(favorite)
            if !succeeded { favoriteOverride = nil }
        }
    }
}

/// The long-press menu of an episode card, attached only when it has rows.
struct TVEpisodeCardMenu: ViewModifier {
    let isEnabled: Bool
    let episode: EpisodeListItem
    let isWatched: Bool
    let isFavorite: Bool
    let onPlay: (() -> Void)?
    let onToggleWatched: (() -> Void)?
    let onToggleFavorite: (() -> Void)?

    @Environment(EpisodeReveals.self) private var reveals: EpisodeReveals?

    func body(content: Content) -> some View {
        if isEnabled {
            content.contextMenu {
                if let onPlay {
                    Button(action: onPlay) {
                        Label("Play S\(String(episode.seasonNumber)):E\(String(episode.episodeNumber))", systemImage: "play.fill")
                    }
                }
                TVQueueMenuRows(episode: episode)
                if let onToggleWatched {
                    Button(action: onToggleWatched) {
                        if isWatched {
                            Label("Mark as Unwatched", systemImage: "circle")
                        } else {
                            Label("Mark as Watched", systemImage: "checkmark.circle")
                        }
                    }
                }
                if let onToggleFavorite {
                    Button(action: onToggleFavorite) {
                        if isFavorite {
                            Label("Remove from Favourites", systemImage: "heart.slash")
                        } else {
                            Label("Add to Favourites", systemImage: "heart")
                        }
                    }
                }
                EpisodeRevealButton(episode: episode, reveals: reveals)
            }
        } else {
            content
        }
    }
}
#endif
