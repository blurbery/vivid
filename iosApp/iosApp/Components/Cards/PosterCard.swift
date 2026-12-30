import SwiftUI

extension EnvironmentValues {
    /// Set by Home rows so their cards use Home's card size instead of the
    /// profile's interface preference.
    @Entry var homeCardPresentation: CardPresentationPreference? = nil
}

extension View {
    /// The source of the zoom transition into item detail, when there is a
    /// namespace to zoom within.
    @ViewBuilder
    func zoomTransitionSource(id: String, in namespace: Namespace.ID?) -> some View {
        if let namespace {
            matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
    }
}

/// A poster with its title and year below. On iPhone and iPad a card with a
/// content id opens item detail itself, so it can zoom from the poster, and
/// calls `onOpen` first; on Apple TV selecting it calls `action`.
struct MediaCard: View {
    let title: String
    let posterUrl: String
    let thumbhash: String?
    let year: Int?
    /// Replaces the year, such as a series' "2021 - Present".
    let yearCaption: String?
    let subtitle: String?
    let userState: MediaItemUserState?
    let titleFont: VividTextStyle
    let usesHomeCaption: Bool
    /// Apple TV only: the card draws the focus ring.
    let showsFocusRing: Bool
    let action: () -> Void
    let playAction: (() -> Void)?
    /// Apple TV only: `playAction` plays a series, so the menu offers it too.
    let playsSeries: Bool
    let focusedItemId: FocusState<String?>.Binding?
    let contentId: String?
    /// The title's type, such as "movie". A film's menu on iPhone and iPad
    /// offers Mark as Watched; without a type, or for anything else, it doesn't.
    let mediaType: String?
    let onSetWatched: ((Bool) async -> Bool)?
    let cardWidthOverride: CGFloat?
    let episodeAccessibilityLabel: String?
    /// Set for an episode on Home, so Hide on Home Too can cover its still
    /// and title as the card's own watched mark changes.
    let homeEpisode: SectionItem?
    let onUserStateChanged: ((MediaItemUserState) -> Void)?
    /// iPhone and iPad: runs as a card with a content id opens item detail
    /// itself, where `action` isn't called.
    let onOpen: (() -> Void)?
    /// What Add to Live makes a channel from: the series or collection the
    /// card stands for. Nil for a film or an episode, which offer nothing.
    let liveSource: LiveSource?

    @State private var watched = CardWatchedState()
    @State private var favoriteOverride: Bool?
    @State private var watchlistOverride: Bool?
    @Environment(\.homeCardPresentation) private var homeCardPresentation

    #if os(iOS)
    /// One per card, so the same title in two rows zooms from the right one.
    @State private var zoomSourceID = UUID().uuidString
    @Environment(AppRouter.self) private var router
    @Environment(\.zoomNamespace) private var zoomNamespace
    #else
    @FocusState private var isStandaloneFocused: Bool
    @Environment(\.tvHomeStableRows) private var inHomeRows
    @Environment(\.tvHomeRowHasEpisodes) private var rowHasEpisodes
    #endif

    /// `overlayData` is accepted for callers' sake and not drawn.
    init(
        title: String,
        posterUrl: String,
        thumbhash: String? = nil,
        year: Int? = nil,
        yearCaption: String? = nil,
        subtitle: String? = nil,
        userState: MediaItemUserState? = nil,
        overlayData: OverlayData? = nil,
        titleFont: VividTextStyle = .subheadline,
        usesHomeCaption: Bool = false,
        showsFocusRing: Bool = false,
        action: @escaping () -> Void,
        playAction: (() -> Void)? = nil,
        playsSeries: Bool = false,
        focusedItemId: FocusState<String?>.Binding? = nil,
        contentId: String? = nil,
        mediaType: String? = nil,
        onSetWatched: ((Bool) async -> Bool)? = nil,
        cardWidthOverride: CGFloat? = nil,
        episodeAccessibilityLabel: String? = nil,
        homeEpisode: SectionItem? = nil,
        onUserStateChanged: ((MediaItemUserState) -> Void)? = nil,
        onOpen: (() -> Void)? = nil,
        liveSource: LiveSource? = nil
    ) {
        self.title = title
        self.posterUrl = posterUrl
        self.thumbhash = thumbhash
        self.year = year
        self.yearCaption = yearCaption ?? year.map { String($0) }
        self.subtitle = subtitle
        self.userState = userState
        self.titleFont = titleFont
        self.usesHomeCaption = usesHomeCaption
        self.showsFocusRing = showsFocusRing
        self.action = action
        self.playAction = playAction
        self.playsSeries = playsSeries
        self.focusedItemId = focusedItemId
        self.contentId = contentId
        self.mediaType = mediaType
        self.onSetWatched = onSetWatched
        self.cardWidthOverride = cardWidthOverride
        self.episodeAccessibilityLabel = episodeAccessibilityLabel
        self.homeEpisode = homeEpisode
        self.onUserStateChanged = onUserStateChanged
        self.onOpen = onOpen
        self.liveSource = liveSource
    }

    /// The card as Live's picker would show it, made only when its menu
    /// needs it.
    private func liveCandidate() -> LiveCandidate? {
        guard let liveSource else { return nil }
        let poster = posterUrl.isEmpty ? [] : [LiveCandidate.Artwork(url: posterUrl, thumbhash: thumbhash)]
        return LiveCandidate(source: liveSource, name: title, posters: poster)
    }

    // MARK: State

    private var isWatched: Bool { watched.shown ?? userState?.played ?? false }
    private var isFavorite: Bool { favoriteOverride ?? userState?.isFavorite ?? false }
    private var isOnWatchlist: Bool { watchlistOverride ?? userState?.inWatchlist ?? false }
    private var hasPersonalActions: Bool { contentId != nil && userState != nil }

    /// Size from Home or the profile; captions always follow Home's choice.
    private var presentation: CardPresentationPreference {
        var value = homeCardPresentation ?? UICustomizationPreferences.shared.cardPresentation
        value.caption = TVHomeCardPreferences.shared.presentation.caption
        return value
    }

    private var cardSize: CGSize {
        let width = (cardWidthOverride ?? VividTheme.posterCardWidth) * presentation.posterSize.scale
        return CGSize(width: width, height: width * VividTheme.posterCardHeight / VividTheme.posterCardWidth)
    }

    /// The Home episode without its title, while that is hidden.
    private var untitledEpisode: SectionItem? {
        guard let homeEpisode, HomeEpisodeSpoilers.hidesTitle(of: homeEpisode, played: isWatched) else { return nil }
        return HomeEpisodeSpoilers.captioned(homeEpisode, played: isWatched)
    }

    private var shownTitle: String {
        untitledEpisode.map { $0.seriesTitle ?? $0.title } ?? title
    }

    private var secondLine: String? {
        if let untitledEpisode { return EpisodeCardCaption.line(for: untitledEpisode) }
        return subtitle ?? yearCaption
    }

    /// Only episodes get a spoken episode label.
    private var isEpisodeCard: Bool { episodeAccessibilityLabel != nil }

    private var accessibilityText: String {
        mediaCardAccessibilityLabel(
            title: shownTitle,
            episodeLabel: untitledEpisode.map { EpisodeCardCaption.accessibilityLabel(for: $0) } ?? episodeAccessibilityLabel,
            year: yearCaption,
            isWatched: isWatched
        )
    }

    private var personalListItems: PersonalListMenuItems? {
        guard hasPersonalActions else { return nil }
        return PersonalListMenuItems(
            watched: watchedMenuItem,
            isFavorite: isFavorite,
            inWatchlist: isOnWatchlist,
            onToggleFavorite: toggleFavorite,
            onToggleWatchlist: toggleWatchlist
        )
    }

    /// Apple TV's Home cards have their own, in `contextMenuItems`.
    private var watchedMenuItem: WatchedMenuItem? {
        #if os(iOS)
        guard CardWatchedMark.isOffered(mediaType: mediaType, contentId: contentId) else { return nil }
        return WatchedMenuItem(isWatched: isWatched, onToggle: markWatched) {
            if let contentId, !isWatched { WatchedUndoReads.shared.prepare(contentId) }
        }
        #else
        return nil
        #endif
    }

    var body: some View {
        card
            .onChange(of: userState) {
                watched.refreshed()
                favoriteOverride = nil
                watchlistOverride = nil
            }
            #if os(iOS)
            .onChange(of: CardWatchedMarks.shared.latest) { _, mark in
                guard let mark, mark.contentId == contentId else { return }
                watched.marked(mark, over: userState?.played)
            }
            #endif
            .onChange(of: CardWatchedMarks.shared.leftWatchlist) { _, left in
                if let left, left.contentId == contentId { watchlistOverride = left.isBack }
            }
    }

    #if os(iOS)
    private func markWatched() {
        guard let contentId else { return }
        let newValue = !isWatched
        let lists = MediaItemUserState(isFavorite: isFavorite, inWatchlist: isOnWatchlist)
        watched.press(newValue)
        let card = CardWatchedMark.Card(title: title, type: mediaType ?? "", lists: lists)
        Task {
            let now = await CardWatchedMark.save(contentId: contentId, played: newValue, lists: lists, card: card)
            watched.finish(confirmed: now)
        }
    }
    #endif

    // MARK: Personal lists

    private func toggleFavorite() {
        guard let contentId else { return }
        let previous = isFavorite
        let newValue = !previous
        let onWatchlist = isOnWatchlist
        favoriteOverride = newValue
        Task {
            let saved = await PersonalListSync.setFavorite(
                contentId: contentId, isFavorite: newValue, inWatchlist: onWatchlist
            )
            if saved {
                onUserStateChanged?(MediaItemUserState(played: isWatched, isFavorite: newValue, inWatchlist: onWatchlist))
            } else {
                favoriteOverride = previous
            }
        }
    }

    private func toggleWatchlist() {
        guard let contentId else { return }
        let previous = isOnWatchlist
        let newValue = !previous
        let favorite = isFavorite
        watchlistOverride = newValue
        Task {
            let saved = await PersonalListSync.setWatchlist(
                contentId: contentId, isFavorite: favorite, inWatchlist: newValue
            )
            if saved {
                onUserStateChanged?(MediaItemUserState(played: isWatched, isFavorite: favorite, inWatchlist: newValue))
            } else {
                watchlistOverride = previous
            }
        }
    }

    // MARK: Artwork

    private func artwork(_ size: CGSize, pillPadding: CGFloat) -> some View {
        let covered = homeEpisode.map { HomeEpisodeSpoilers.coversArtwork(posterUrl, of: $0, played: isWatched) } ?? false
        return ZStack(alignment: .bottom) {
            AsyncImageView(
                url: posterUrl, thumbhash: thumbhash, targetSize: size, contentMode: .fill,
                decodeSize: covered ? EpisodeSpoilerPolicy.coveredStillDecodeSize : nil,
                softening: covered ? EpisodeSpoilerPolicy.coveredStillSoftening : nil
            )
                .frame(width: size.width, height: size.height)
                .clipped()
                .spoilerCovered(covered, symbolSize: 40)
                .clipShape(RoundedRectangle(cornerRadius: VividTheme.cornerRadius))
            if isWatched {
                WatchedCheckPill()
                    .padding(pillPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .allowsHitTesting(false)
            }
            #if os(iOS)
            DownloadedBadgeOverlay(contentId: contentId, padding: 6)
            #endif
        }
        .frame(width: size.width, height: size.height)
    }

    #if os(iOS)
    // MARK: iPhone and iPad

    private var card: some View {
        let size = cardSize
        let caption = presentation.caption
        return Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                artwork(size, pillPadding: 6)
                if caption.showsTitle {
                    titleText(width: size.width)
                }
                if caption.forEpisodes(isEpisodeCard).showsMetadata, let secondLine {
                    secondLineText(secondLine, width: size.width)
                }
            }
            .zoomTransitionSource(id: zoomSourceID, in: contentId == nil ? nil : zoomNamespace)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .personalListContextMenu(personalListItems, live: liveCandidate, open: open)
        .frame(width: size.width)
    }

    @ViewBuilder
    private func titleText(width: CGFloat) -> some View {
        if usesHomeCaption {
            Text(verbatim: shownTitle)
                .homePosterTitleStyle()
                .frame(width: width, alignment: .leading)
        } else {
            Text(verbatim: shownTitle)
                .vividFont(titleFont)
                .foregroundStyle(Color.vividTextStrong)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(width: width, alignment: .leading)
        }
    }

    @ViewBuilder
    private func secondLineText(_ text: String, width: CGFloat) -> some View {
        if usesHomeCaption {
            Text(verbatim: text)
                .homePosterSecondLineStyle()
                .frame(width: width, alignment: .leading)
        } else {
            Text(verbatim: text)
                .vividFont(.caption)
                .foregroundStyle(Color.vividSecondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: width, alignment: .leading)
        }
    }

    private func open() {
        guard let contentId else {
            action()
            return
        }
        onOpen?()
        router.pendingZoomSourceID = zoomSourceID
        router.presentItemDetail(contentId: contentId)
    }

    #else
    // MARK: Apple TV

    private var isManaged: Bool { focusedItemId != nil && contentId != nil }

    private var isCardFocused: Bool {
        if let focusedItemId, let contentId { return focusedItemId.wrappedValue == contentId }
        return isStandaloneFocused
    }

    private var hasContextMenu: Bool { onSetWatched != nil || hasPersonalActions }

    private var card: some View {
        let size = cardSize
        let caption = presentation.caption
        return VStack(alignment: .leading, spacing: VividTheme.Skyline.posterCaptionGap) {
            artworkButton(size)
            if caption.showsTitle {
                tvCaption(width: size.width, caption: caption)
            }
        }
        .frame(width: size.width)
        .background(
            TVCardDetailPreload(
                contentId: contentId,
                focusedItemId: isManaged ? focusedItemId : nil,
                standaloneFocused: isManaged ? nil : $isStandaloneFocused
            )
        )
    }

    private func artworkButton(_ size: CGSize) -> some View {
        focusBound(
            Button(action: action) {
                artwork(size, pillPadding: 10)
                    .overlay { TVSeriesPlayDots(contentId: playsSeries ? contentId : nil, isFocused: isCardFocused) }
                    .overlay { if showsFocusRing { TVFocusRing() } }
            }
            .buttonStyle(.card)
        )
        .tvSeriesPlayWait(playsSeries ? contentId : nil, isFocused: isCardFocused)
        .onPlayPauseCommand(perform: playAction)
        .modifier(CardContextMenu(isEnabled: hasContextMenu, live: liveCandidate, open: action) { contextMenuItems })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder
    private func focusBound(_ button: some View) -> some View {
        if let focusedItemId, let contentId {
            button.focused(focusedItemId, equals: contentId)
        } else {
            button.focused($isStandaloneFocused)
        }
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        if playsSeries, let playAction {
            TVPlayNextEpisodeButton(action: playAction)
        }
        if onSetWatched != nil {
            Button(action: toggleWatched) {
                if isWatched {
                    Label("Mark as Unwatched", systemImage: "circle")
                } else {
                    Label("Mark as Watched", systemImage: "checkmark.circle")
                }
            }
        }
        if let personalListItems {
            personalListItems
        }
    }

    private func toggleWatched() {
        guard let onSetWatched else { return }
        let newValue = !isWatched
        watched.press(newValue)
        Task { watched.finish(confirmed: await onSetWatched(newValue) ? newValue : nil) }
    }

    private func tvCaption(width: CGFloat, caption: CardCaptionStyle) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: shownTitle)
                .font(.vividPosterTitle)
                .foregroundStyle(isCardFocused ? Color.vividTextPrimary : Color.vividTextStrong)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: width, alignment: .leading)
                .clipped()
            if caption.forEpisodes(isEpisodeCard).showsMetadata, let secondLine {
                Text(verbatim: secondLine)
                    .font(.vividPosterMetadata)
                    .foregroundStyle(Color.vividSecondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: width, alignment: .leading)
                    .clipped()
            }
        }
        .frame(
            width: width,
            height: inHomeRows
                ? TVHomeRowGeometry.captionHeight(caption.forEpisodes(rowHasEpisodes), layout: .poster) : nil,
            alignment: .topLeading
        )
    }
    #endif
}

#if os(tvOS)
/// A context menu only when there is something to put in it. While the
/// Live tab is on, a series or collection card's menu ends with Add to Live,
/// and one with nothing else gains Open and Add to Live.
private struct CardContextMenu<MenuItems: View>: ViewModifier {
    let isEnabled: Bool
    let live: () -> LiveCandidate?
    let open: () -> Void
    @ViewBuilder let items: () -> MenuItems

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content.contextMenu {
                items()
                AddToLiveMenuRow(candidate: live)
            }
        } else {
            content.addToLiveMenu(live, open: open)
        }
    }
}
#endif
