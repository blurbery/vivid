#if os(tvOS)
import SwiftUI

/// One server row on Apple TV Home, drawn as a collection row. Continue
/// Watching episodes open their series at the episode.
struct SectionRow: View {
    let section: ResolvedSection
    let onOpen: () -> Void
    let onItemTap: (_ destinationContentId: String, _ item: SectionItem) -> Void
    let onRemoveFromContinueWatching: ((SectionItem) -> Void)?
    let onSetWatched: ((SectionItem, Bool) async -> Bool)?
    let focusRequest: Int
    let defaultFocusItemId: String?
    let focusRequestItemId: String?
    let detailReturnFocusRequest: Int
    let onMoveUp: (() -> Void)?
    let onItemFocus: ((TVHomeRowCard) -> Void)?
    let cardWidth: CGFloat?
    let homeRowIndex: Int?
    let focusRestorationOwner: Binding<Bool>?
    let isSpotlightHandoffPending: (() -> Bool)?

    @Environment(AppRouter.self) private var router

    /// `showsHeadingIcon`, `prefersDefaultFocusOnFirstItem` and
    /// `defaultFocusPriority` are accepted for the feed's sake and unused.
    init(
        section: ResolvedSection,
        onOpen: @escaping () -> Void,
        onItemTap: @escaping (_ destinationContentId: String, _ item: SectionItem) -> Void,
        onRemoveFromContinueWatching: ((SectionItem) -> Void)? = nil,
        onSetWatched: ((SectionItem, Bool) async -> Bool)? = nil,
        showsHeadingIcon: Bool = true,
        prefersDefaultFocusOnFirstItem: Bool = false,
        defaultFocusPriority: DefaultFocusEvaluationPriority = .userInitiated,
        focusRequest: Int = 0,
        defaultFocusItemId: String? = nil,
        focusRequestItemId: String? = nil,
        detailReturnFocusRequest: Int = 0,
        onMoveUp: (() -> Void)? = nil,
        onItemFocus: ((TVHomeRowCard) -> Void)? = nil,
        cardWidth: CGFloat? = nil,
        homeRowIndex: Int? = nil,
        focusRestorationOwner: Binding<Bool>? = nil,
        isSpotlightHandoffPending: (() -> Bool)? = nil
    ) {
        self.section = section
        self.onOpen = onOpen
        self.onItemTap = onItemTap
        self.onRemoveFromContinueWatching = onRemoveFromContinueWatching
        self.onSetWatched = onSetWatched
        self.focusRequest = focusRequest
        self.defaultFocusItemId = defaultFocusItemId
        self.focusRequestItemId = focusRequestItemId
        self.detailReturnFocusRequest = detailReturnFocusRequest
        self.onMoveUp = onMoveUp
        self.onItemFocus = onItemFocus
        self.cardWidth = cardWidth
        self.homeRowIndex = homeRowIndex
        self.focusRestorationOwner = focusRestorationOwner
        self.isSpotlightHandoffPending = isSpotlightHandoffPending
    }

    var body: some View {
        VividCollectionMediaRow(
            section: section,
            onSelect: select,
            onPlay: play,
            // `@concurrent`, not the bare method: complete concurrency
            // checking would otherwise start the call on the main actor
            // instead of hopping through the concurrent pool as before.
            onSetWatched: { @concurrent in await setWatched($0, $1) },
            onRemove: section.isContinueWatchingSection ? onRemoveFromContinueWatching : nil,
            onSeeAll: HomeRowPageRequest.make(for: section).map { request in
                {
                    onOpen()
                    router.navigate(to: .homeRow(request))
                }
            },
            onItemFocus: onItemFocus,
            onMoveUp: onMoveUp,
            focusRequest: focusRequest,
            detailReturnFocusRequest: detailReturnFocusRequest,
            rememberedItemID: focusRequestItemId ?? defaultFocusItemId,
            ownsReturnFocus: focusRestorationOwner,
            posterWidth: cardWidth ?? VividTheme.posterCardWidth,
            rowIndex: homeRowIndex,
            isSpotlightHandoffPending: isSpotlightHandoffPending
        )
        .equatable()
    }

    private func setWatched(_ item: SectionItem, _ played: Bool) async -> Bool {
        guard let onSetWatched else { return false }
        return await onSetWatched(item, played)
    }

    /// A series plays the episode its page would, or calls `open` for the
    /// page when it can't.
    static func play(_ item: SectionItem, in section: ResolvedSection, router: AppRouter,
                     open: @escaping () -> Void) {
        play(item, prefersLastUsedVersion: section.isContinueWatchingSection, router: router, open: open)
    }

    static func play(_ item: SectionItem, prefersLastUsedVersion: Bool, router: AppRouter,
                     open: @escaping () -> Void) {
        if VividMediaType.isSeries(item.type) {
            TVSeriesPosterPlay.shared.press(contentId: item.contentId, posterURL: item.posterUrl,
                                            backdropURL: item.backdropUrl, router: router, open: open)
            return
        }
        router.presentPlayer(
            contentId: item.contentId,
            cardPosition: item.positionSeconds,
            prefersLastUsedVersion: prefersLastUsedVersion,
            posterURL: item.posterUrl,
            backdropURL: item.backdropUrl,
            viewerStart: VividPlaybackHold.shared.viewerStamp()
        )
    }

    private func play(_ item: SectionItem) {
        Self.play(item, in: section, router: router) { select(item.contentId) }
    }

    private func select(_ contentId: String) {
        guard let item = section.items.first(where: { $0.contentId == contentId }) else { return }
        onOpen()
        onItemTap(Self.destination(for: item, in: section), item)
    }

    static func destination(for item: SectionItem, in section: ResolvedSection) -> String {
        section.isContinueWatchingSection
            ? TVSeriesDetailNavigationContextStore.destination(for: item) : item.contentId
    }
}
#endif
