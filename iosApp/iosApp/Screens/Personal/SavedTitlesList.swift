#if os(iOS)
import SwiftUI

/// For You's Watchlist or Favourites list. Without a filter it shows the
/// cached first page and loads more as you scroll; with one it loads every title
/// the filter keeps.
struct SavedTitlesList: View {
    enum Kind {
        case watchlist
        case favourites

        /// The catalogue source `PersonalListLoader` pages through.
        var source: String { self == .watchlist ? "watchlist" : "favorites" }
        var cacheKey: String { self == .watchlist ? CacheKey.watchlist : CacheKey.favorites }
    }

    /// What reloads the list. Favourites reloads on any filter change; the
    /// Watchlist also reloads when a tracker plugin changes it on the server.
    private struct ReloadKey: Hashable {
        var filter: PersonalListFilter?
        var filterKey: String?
        var syncRevision: Int?
    }

    let kind: Kind
    let filter: PersonalListFilter
    /// Clears the filter from the "No titles match" state.
    var onClearFilters: (() -> Void)? = nil

    @State private var items: [BrowseItem] = []
    @State private var isLoading = false
    @State private var nextOffset: Int?
    @State private var loadingMore = false
    @State private var loadMoreFailed = false
    @State private var error: ErrorState?
    /// The filter `items` was loaded with.
    @State private var itemsFilter = PersonalListFilter()
    /// The server and profile `items` was loaded for.
    @State private var itemsAccount: MainTabLibraryAuthority?
    /// Bumped by every load, so only the newest one lands.
    @State private var loadGeneration = 0
    /// Bumped when the iCloud vault changes an Emby or Jellyfin watchlist.
    @State private var cloudRevision = 0
    /// Bumped when a watched mark calls for the Watchlist to load again.
    @State private var markRevision = 0
    /// A refresh of Emby's or Jellyfin's Watchlist failed. Its order can have
    /// changed, so the next page is only read once the list has loaded again.
    @State private var needsReload = false
    @Environment(\.forYouPageTabs) private var pageTabs

    var body: some View {
        VStack(spacing: 0) {
            if items.isEmpty {
                pageTabs
                stateView
            } else {
                ScrollView {
                    pageTabs
                    SavedTitlesGrid(
                        items: items,
                        nextOffset: loadMoreFailed || isLoading ? nil : nextOffset,
                        onLoadMore: loadMore,
                        onRemovedState: removeIfNoLongerSaved
                    )
                    .padding(16)
                    CatalogGridFooter(isLoading: loadingMore, loadMoreFailed: loadMoreFailed, onLoadMore: loadMore)
                }
                .duoRefreshLayout()
                .reportsPageChromeScroll()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay {
            if items.isEmpty && isLoading && error == nil { MobilePageLoadingDots() }
        }
        .vividBackground()
        .refreshable { await load() }
        .task(id: reloadKey) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: VividCloudPreferences.watchlistsChanged)) { _ in
            cloudRevision += 1
        }
        .onReceive(CardWatchedMarks.shared.made) { titleWasMarked($0) }
        .onDisappear {
            // A Watchlist load still running when the list goes away is dropped.
            if kind == .watchlist { loadGeneration += 1 }
        }
    }

    private var reloadKey: ReloadKey {
        switch kind {
        case .favourites:
            ReloadKey(filter: filter)
        case .watchlist:
            ReloadKey(
                filterKey: filter.cacheKey,
                syncRevision: MDBListSyncStore.shared.watchlistRevision + SimklSyncStore.shared.watchlistRevision + TraktSyncStore.shared.watchlistRevision + cloudRevision + markRevision
            )
        }
    }

    @ViewBuilder
    private var stateView: some View {
        if let error {
            ErrorView(state: error, onRetry: { Task { await load() } })
        } else if isLoading {
            Color.clear
        } else if filter.isActive {
            clearableEmptyState(EmptyStateView(icon: "line.3.horizontal.decrease", title: "No titles match these filters"))
        } else if kind == .watchlist {
            EmptyStateView(
                icon: "bookmark",
                title: "Watchlist is empty",
                subtitle: "Tap the bookmark icon on any item to add it here"
            )
        } else {
            EmptyStateView(
                icon: "heart",
                title: "No favourites",
                subtitle: "Tap the heart icon on any item to add it here"
            )
        }
    }

    private func clearableEmptyState(_ view: EmptyStateView) -> EmptyStateView {
        guard let onClearFilters else { return view }
        return view.action("Clear filters", systemImage: "xmark.circle", perform: onClearFilters)
    }

    private func load() async {
        guard !Task.isCancelled else { return }
        loadingMore = false
        loadMoreFailed = false
        if filter.isActive { nextOffset = nil }
        loadGeneration += 1
        let generation = loadGeneration
        defer { if generation == loadGeneration { isLoading = false } }
        let isCurrent = { generation == loadGeneration && !Task.isCancelled }

        let account = Self.account
        if filter != itemsFilter || account != itemsAccount {
            items = []
            itemsFilter = filter
            itemsAccount = account
        }

        if filter.isActive {
            error = nil
            if items.isEmpty { isLoading = true }
            let result = await Self.filteredTitles(shown: items, isSameAccount: { Self.account == account }) {
                try await PersonalListLoader.loadAll(source: kind.source, filter: filter)
            }
            guard isCurrent() else { return }
            items = result.items
            error = result.error
            return
        }

        if items.isEmpty, let cached = ResponseCache.shared.get(kind.cacheKey, as: CatalogResponse.self) {
            apply(cached, offset: 0)
        }
        isLoading = true
        error = nil
        do {
            // Reload as far as the viewer has already scrolled and swap it in
            // once, so a refresh or a tracker sync never shortens the list
            // under them.
            let depth = items.count
            var pages = [try await page(offset: 0)]
            var end = pages[0].items.count
            while end < depth, let last = pages.last, !last.items.isEmpty, hasMore(after: last, end: end) {
                guard isCurrent() else { return }
                let next = try await page(offset: end)
                pages.append(next)
                end += next.items.count
            }
            guard isCurrent() else { return }
            needsReload = false
            ResponseCache.shared.set(pages[0], for: kind.cacheKey)
            var offset = 0
            for page in pages {
                apply(page, offset: offset)
                offset += page.items.count
            }
        } catch {
            guard isCurrent() else { return }
            guard items.isEmpty else {
                if kind == .watchlist, nextOffset != nil, MediaServerProvider.active.usesNativeUser {
                    needsReload = true
                    loadMoreFailed = true
                }
                return
            }
            self.error = ErrorState(error)
        }
    }

    private static var account: MainTabLibraryAuthority? {
        MainTabLibraryAuthority(serverId: ServerRegistry.activeServerIDSnapshot, profileId: AuthService.shared.profileId)
    }

    /// What a filtered list shows after loading again. A failed load keeps the
    /// titles `shown` for the same filter, unless the server refused the list
    /// or they belong to another account. The error page is for an empty list.
    static func filteredTitles(
        shown: [BrowseItem], isSameAccount: () -> Bool, load: () async throws -> [BrowseItem]
    ) async -> (items: [BrowseItem], error: ErrorState?) {
        do {
            let loaded = try await load()
            guard isSameAccount() else { throw HTTPError.requestIdentityChanged }
            return (loaded, nil)
        } catch {
            let failure = ErrorState(error)
            guard isSameAccount(), !failure.isRefusal, !shown.isEmpty else { return ([], failure) }
            return (shown, nil)
        }
    }

    private func page(offset: Int) async throws -> CatalogResponse {
        if kind == .watchlist {
            guard MediaServerProvider.active.usesNativeUser else {
                return try await VividAPI.shared.watchlist(offset: offset, limit: 100)
            }
            // Emby and Jellyfin's is Vivid's own list, newest first.
            return try await VividAPI.shared.catalog(query: [
                "source": "watchlist", "sort": WatchlistOrder.sort, "offset": String(offset), "limit": "100",
            ])
        }
        return try await VividAPI.shared.favorites(offset: offset, limit: 100)
    }

    private func apply(_ response: CatalogResponse, offset: Int) {
        if offset == 0 { items = [] }
        var seen = Set(items.map(\.contentId))
        items += response.items.filter { seen.insert($0.contentId).inserted }
        // Advance past duplicates too, since the server counts them.
        let end = offset + response.items.count
        nextOffset = hasMore(after: response, end: end) && end > offset ? end : nil
    }

    private func hasMore(after response: CatalogResponse, end: Int) -> Bool {
        response.hasMore ?? response.total.map { end < $0 } ?? (response.items.count == 100)
    }

    private func loadMore() {
        guard !filter.isActive, !isLoading, !loadingMore, let offset = nextOffset else { return }
        guard !needsReload else {
            Task { await load() }
            return
        }
        let generation = loadGeneration
        loadingMore = true
        loadMoreFailed = false
        Task {
            defer { if generation == loadGeneration { loadingMore = false } }
            do {
                let response = try await page(offset: offset)
                guard generation == loadGeneration else { return }
                apply(response, offset: offset)
            } catch {
                guard generation == loadGeneration else { return }
                loadMoreFailed = true
            }
        }
    }

    /// Silo takes a film off the Watchlist itself once it's watched. The card
    /// stays where it is, with the next page starting one place earlier.
    private func titleWasMarked(_ mark: CardWatchedMarks.Mark) {
        guard kind == .watchlist, mark.played, MediaServerProvider.active == .silo, !filter.isActive,
              let offset = nextOffset, items.contains(where: { $0.contentId == mark.contentId }) else { return }
        if isLoading {
            markRevision += 1
        } else {
            // An answer already on its way starts from the old place.
            if loadingMore { loadGeneration += 1 }
            loadingMore = false
            nextOffset = max(1, offset - 1)
        }
    }

    /// A card's context menu took the title off this list.
    private func removeIfNoLongerSaved(_ contentId: String, _ state: MediaItemUserState) {
        let stillSaved = kind == .watchlist ? state.inWatchlist : state.isFavorite
        guard !stillSaved, items.contains(where: { $0.contentId == contentId }) else { return }
        // An answer already on its way could bring the title back.
        loadGeneration += 1
        loadingMore = false
        isLoading = false
        // Removing a title shifts every later server page back one place.
        if let offset = nextOffset { nextOffset = offset - 1 }
        withAnimation {
            items.removeAll { $0.contentId == contentId }
        }
    }
}

/// The poster grid For You's lists share, sized like Home's posters.
private struct SavedTitlesGrid: View {
    let items: [BrowseItem]
    let nextOffset: Int?
    let onLoadMore: () -> Void
    let onRemovedState: (String, MediaItemUserState) -> Void

    @State private var width: CGFloat = 0
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(AppRouter.self) private var router

    private let spacing: CGFloat = 8

    var body: some View {
        let columns = columnCount
        let cardWidth = cardWidth(columns: columns)
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: columns),
            spacing: 12
        ) {
            ForEach(items) { item in
                MediaCard(
                    // A favourite episode shows its series and episode line.
                    title: item.posterTitle,
                    posterUrl: item.posterUrl ?? "",
                    thumbhash: item.posterThumbhash,
                    year: item.year,
                    yearCaption: item.posterYearCaption,
                    subtitle: EpisodeCardCaption.statusCardLine(for: item),
                    userState: CardWatchedMarks.shared.state(of: item),
                    overlayData: OverlayData.from(item),
                    usesHomeCaption: true,
                    action: { router.navigate(to: .itemDetail(contentId: item.contentId)) },
                    contentId: item.contentId,
                    mediaType: item.type,
                    cardWidthOverride: cardWidth,
                    episodeAccessibilityLabel: EpisodeCardCaption.accessibilityLabel(for: item),
                    onUserStateChanged: { onRemovedState(item.contentId, $0) },
                    liveSource: .series(type: item.type, id: item.contentId)
                )
                .frame(maxWidth: .infinity)
                .task(id: item.contentId == items.last?.contentId ? nextOffset : nil) {
                    if !Task.isCancelled, nextOffset != nil, item.contentId == items.last?.contentId { onLoadMore() }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
            if abs(newWidth - width) >= 0.5 { width = newWidth }
        }
    }

    private var usesDuoWideLayout: Bool { PhoneDuo.usesWideLayout(horizontalSizeClass) }
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private var columnCount: Int {
        if usesDuoWideLayout { return AdaptiveColumns.duoPosterCount(containerWidth: width) }
        if isPad { return AdaptiveColumns.tabletPosterCount(containerWidth: width) }
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        return horizontalSizeClass == .regular && !isPhone ? 5 : 3
    }

    /// The cell width, undoing the card's own poster-size scaling so posters
    /// fill their cells.
    private func cardWidth(columns: Int) -> CGFloat {
        let fitted: CGFloat
        if usesDuoWideLayout {
            fitted = AdaptiveColumns.duoPosterWidth(containerWidth: width)
        } else if isPad {
            fitted = AdaptiveColumns.tabletPosterWidth(containerWidth: width)
        } else {
            fitted = AdaptiveColumns.fittedPosterWidth(
                containerWidth: width, columnCount: columns, spacing: spacing, maximumWidth: nil
            )
        }
        return fitted / UICustomizationPreferences.shared.cardPresentation.posterSize.scale
    }
}
#endif
