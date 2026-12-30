#if os(tvOS)
import SwiftUI

/// A catalogue poster with the system card lift and Home's caption choice.
/// `overlayData` and `leadingCaption` are accepted for callers' sake; overlays
/// are not drawn and the caption is always leading.
struct TVMediaCard: View {
    let title: String
    let posterUrl: String
    let posterThumbhash: String?
    let year: Int?
    let yearCaption: String?
    let userState: MediaItemUserState?
    let action: () -> Void
    let playAction: (() -> Void)?
    /// `playAction` plays a series, so the menu offers it too.
    let playsSeries: Bool
    let cardWidth: CGFloat
    let posterSize: CardPosterSize?
    let loadsArtwork: Bool
    let prefersDefaultFocus: Bool
    let defaultFocusNamespace: Namespace.ID?
    let focusBinding: FocusState<String?>.Binding?
    let focusContentId: String?
    /// Reports its poster to Theme Mode Adaptive when it takes focus, for a
    /// card outside a grid or row that already reports for its cards.
    let reportsAdaptiveFocus: Bool
    let contentId: String?
    /// The title's type, such as "movie". A film's menu offers Mark as
    /// Watched; without a type, or for anything else, it doesn't.
    let mediaType: String?
    /// Off on a page whose posters carry no watched tick, so its look stays
    /// as it is while the menu still says which way the mark goes.
    let showsWatchedTick: Bool
    /// Called once the server has saved a change made in the hold menu, with
    /// only the flag that was saved: the other's save can still be on its way.
    let onUserStateChanged: ((TVTitleStateChange) -> Void)?

    @State private var watchedOverride: Bool?
    /// The last mark the server took since `userState`, for a refused one to
    /// go back to.
    @State private var savedWatched: Bool?
    @State private var favoriteOverride: Bool?
    @State private var watchlistOverride: Bool?
    @FocusState private var isFocused: Bool

    init(
        title: String,
        posterUrl: String,
        posterThumbhash: String? = nil,
        year: Int? = nil,
        yearCaption: String? = nil,
        userState: MediaItemUserState? = nil,
        overlayData: OverlayData? = nil,
        action: @escaping () -> Void,
        playAction: (() -> Void)? = nil,
        playsSeries: Bool = false,
        cardWidth: CGFloat = VividTheme.posterCardWidth,
        posterSize: CardPosterSize? = nil,
        loadsArtwork: Bool = true,
        prefersDefaultFocus: Bool = false,
        defaultFocusNamespace: Namespace.ID? = nil,
        leadingCaption: Bool = true,
        focusBinding: FocusState<String?>.Binding? = nil,
        focusContentId: String? = nil,
        reportsAdaptiveFocus: Bool = false,
        contentId: String? = nil,
        mediaType: String? = nil,
        showsWatchedTick: Bool = true,
        onUserStateChanged: ((TVTitleStateChange) -> Void)? = nil
    ) {
        self.title = title
        self.posterUrl = posterUrl
        self.posterThumbhash = posterThumbhash
        self.year = year
        self.yearCaption = yearCaption ?? year.map { String($0) }
        self.userState = userState
        self.action = action
        self.playAction = playAction
        self.playsSeries = playsSeries
        self.cardWidth = cardWidth
        self.posterSize = posterSize
        self.loadsArtwork = loadsArtwork
        self.prefersDefaultFocus = prefersDefaultFocus
        self.defaultFocusNamespace = defaultFocusNamespace
        self.focusBinding = focusBinding
        self.focusContentId = focusContentId
        self.reportsAdaptiveFocus = reportsAdaptiveFocus
        self.contentId = contentId
        self.mediaType = mediaType
        self.showsWatchedTick = showsWatchedTick
        self.onUserStateChanged = onUserStateChanged
    }

    /// The series as Live's picker would show it, made only when the menu
    /// needs it. Nil for a film.
    private func liveCandidate() -> LiveCandidate? {
        guard playsSeries, let id = contentId ?? focusContentId else { return nil }
        return LiveCandidate(seriesID: id, title: title, posterURL: posterUrl, posterThumbhash: posterThumbhash)
    }

    private var posterFrame: CGSize {
        let scale = (posterSize ?? UICustomizationPreferences.shared.cardPresentation.posterSize).scale
        let width = cardWidth * scale
        return CGSize(width: width, height: width * 1.5)
    }

    private var isPlayed: Bool { watchedOverride ?? userState?.played ?? false }
    private var showsTick: Bool { isPlayed && showsWatchedTick }
    private var isFavorite: Bool { favoriteOverride ?? userState?.isFavorite ?? false }
    private var isOnWatchlist: Bool { watchlistOverride ?? userState?.inWatchlist ?? false }

    private var accessibilityText: String {
        var parts = [title]
        if let yearCaption { parts.append(yearCaption) }
        if showsTick { parts.append(String(localized: "Watched")) }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private var personalListItems: PersonalListMenuItems? {
        guard contentId != nil, userState != nil else { return nil }
        return PersonalListMenuItems(
            watched: CardWatchedMark.isOffered(mediaType: mediaType, contentId: contentId)
                ? WatchedMenuItem(isWatched: isPlayed, onToggle: toggleWatched) : nil,
            isFavorite: isFavorite,
            inWatchlist: isOnWatchlist,
            onToggleFavorite: toggleFavorite,
            onToggleWatchlist: toggleWatchlist
        )
    }

    var body: some View {
        let size = posterFrame
        let caption = TVHomeCardPreferences.shared.presentation.caption
        VStack(alignment: .leading, spacing: VividTheme.Skyline.posterGridCaptionGap) {
            posterButton(size)
            if caption.showsTitle {
                captionView(width: size.width, showsYear: caption.showsMetadata)
            }
        }
        .frame(width: size.width)
        .background(
            TVCardDetailPreload(
                contentId: contentId ?? focusContentId,
                focusedItemId: focusContentId == nil ? nil : focusBinding,
                standaloneFocused: $isFocused,
                focusId: focusContentId
            )
        )
        .onChange(of: userState) {
            watchedOverride = nil
            savedWatched = nil
            favoriteOverride = nil
            watchlistOverride = nil
        }
        .onChange(of: CardWatchedMarks.shared.latest) { _, mark in
            guard let mark, mark.contentId == contentId else { return }
            watchedOverride = mark.shown(over: userState?.played)
            savedWatched = mark.played
        }
        .onChange(of: isFocused) {
            if isFocused, reportsAdaptiveFocus { TVAdaptiveAmbience.shared.focused(artwork: posterUrl) }
        }
    }

    private func posterButton(_ size: CGSize) -> some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                CachedAsyncImage(
                    url: posterUrl,
                    targetSize: size,
                    thumbhash: loadsArtwork ? posterThumbhash : nil,
                    contentMode: .fill,
                    isArtworkResident: loadsArtwork
                )
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: VividTheme.cornerRadius))
                if showsTick {
                    WatchedCheckPill()
                        .padding(10)
                }
            }
            .frame(width: size.width, height: size.height)
            .overlay { TVSeriesPlayDots(contentId: playsSeries ? contentId : nil, isFocused: isFocused) }
            .overlay { TVPageFocusRing(artwork: posterUrl) }
        }
        .buttonStyle(.card)
        .focused($isFocused)
        .modifier(CallerFocus(binding: focusBinding, id: focusContentId))
        .applyDefaultFocusIfNeeded(prefersDefaultFocus, namespace: defaultFocusNamespace)
        .tvSeriesPlayWait(playsSeries ? contentId : nil, isFocused: isFocused)
        .onPlayPauseCommand(perform: playAction)
        .tvPosterMenu(personalListItems, playNext: playsSeries ? playAction : nil, live: liveCandidate, open: action)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private func captionView(width: CGFloat, showsYear: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title)
                .font(.vividPosterTitle)
                .foregroundStyle(isFocused ? Color.vividOnSurface : Color.vividOnSurface.opacity(0.92))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: width, alignment: .leading)
                .clipped()
            if showsYear, let yearCaption {
                Text(verbatim: yearCaption)
                    .font(.vividPosterMetadata)
                    .foregroundStyle(Color.vividSecondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: width, alignment: .leading)
                    .clipped()
            }
        }
        .frame(width: width, alignment: .leading)
    }

    // MARK: Watched

    private func toggleWatched() {
        guard let contentId else { return }
        let newValue = !isPlayed
        watchedOverride = newValue
        Task {
            if await CardWatchedMark.save(contentId: contentId, played: newValue) {
                savedWatched = newValue
                onUserStateChanged?(TVTitleStateChange(contentId: contentId, played: newValue))
            } else if watchedOverride == newValue {
                // Unless it has been pressed again since.
                watchedOverride = savedWatched
            }
        }
    }

    // MARK: Personal lists

    private func toggleFavorite() {
        guard let contentId else { return }
        let previous = isFavorite
        let onWatchlist = isOnWatchlist
        favoriteOverride = !previous
        Task {
            let saved = await PersonalListSync.setFavorite(
                contentId: contentId, isFavorite: !previous, inWatchlist: onWatchlist
            )
            if saved {
                onUserStateChanged?(TVTitleStateChange(contentId: contentId, isFavorite: !previous))
            } else {
                favoriteOverride = previous
            }
        }
    }

    private func toggleWatchlist() {
        guard let contentId else { return }
        let previous = isOnWatchlist
        let favorite = isFavorite
        watchlistOverride = !previous
        Task {
            let saved = await PersonalListSync.setWatchlist(
                contentId: contentId, isFavorite: favorite, inWatchlist: !previous
            )
            if saved {
                onUserStateChanged?(TVTitleStateChange(contentId: contentId, inWatchlist: !previous))
            } else {
                watchlistOverride = previous
            }
        }
    }
}

/// Ties the card's button to the caller's focus state under the given id.
private struct CallerFocus: ViewModifier {
    let binding: FocusState<String?>.Binding?
    let id: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let binding, let id {
            content.focused(binding, equals: id)
        } else {
            content
        }
    }
}
#endif
