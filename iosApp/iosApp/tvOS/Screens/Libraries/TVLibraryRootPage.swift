#if os(tvOS)
import SwiftUI

extension TVMainTabView {
    /// The Library tab's sub-tabs.
    enum ForYouTab: Hashable, CaseIterable, Identifiable {
        case watchlist
        case favourites
        case collections
        case playlists

        var id: Self { self }

        var title: String {
            switch self {
            case .watchlist: String(localized: "Watchlist")
            case .favourites: String(localized: "Favourites")
            case .collections: String(localized: "Collections")
            case .playlists: String(localized: "Playlists")
            }
        }

        /// The sub-tabs a server offers, in order. Playlists is only on
        /// Emby and Jellyfin.
        static func offered(for provider: MediaServerProvider) -> [ForYouTab] {
            allCases.filter { $0 != .playlists || provider.supportsPlaylists }
        }

        /// The catalogue source a list pages through.
        var source: String { self == .watchlist ? "watchlist" : "favorites" }

        /// Watchlist and Favourites page through the catalogue; Collections
        /// and Playlists are card grids.
        var isCatalogueList: Bool { self == .watchlist || self == .favourites }

        var filterChoices: PersonalListFilter.Choices {
            switch self {
            case .watchlist: .watchlist
            case .favourites: .lists
            case .collections: .collections
            case .playlists: []
            }
        }
    }

    /// The Library tab: the row of libraries, then Watchlist, Favourites,
    /// Collections and (on Emby and Jellyfin) Playlists, each with its own
    /// A–Z letter and, where it has one, filter.
    struct LibraryRootPage: View {
        @Binding var tab: ForYouTab
        /// The libraries in the server's order. The row shows them in the
        /// order the profile arranged; Collections reads them as given.
        let libraries: [Library]
        let focusRequest: Int
        let isTopMenuFocused: Bool
        let onTopMenuFocusRequest: () -> Void

        @State private var letters: [ForYouTab: String] = [:]
        @State private var filters: [ForYouTab: PersonalListFilter] = [:]
        @State private var items: [BrowseItem] = []
        @State private var isLoading = false
        @State private var hasMore = true
        /// A refresh of Emby's or Jellyfin's Watchlist failed. Its order can
        /// have changed, so more is only read once the list has loaded again.
        @State private var needsReload = false
        @State private var error: ErrorState?
        /// A later page failed, so the grid waits for Try Again.
        @State private var loadMoreFailed = false
        @State private var nextOffset = 0
        /// Bumped by every reload; older responses are dropped.
        @State private var generation = 0
        /// What `items` was loaded for.
        @State private var shownList: ShownList?
        @State private var isRefreshing = false
        /// The grid asked for more during a refresh, or was waiting for a page
        /// the refresh dropped, so it's asked for again afterwards.
        @State private var morePending = false
        /// Bumped when the iCloud vault changes an Emby or Jellyfin watchlist.
        @State private var cloudRevision = 0
        @State private var lastAppliedFocusRequest = 0
        /// The library card that last held focus, which entry returns to.
        @State private var lastLibraryId: Int?
        /// The library row is being rearranged; Menu ends it.
        @State private var isArrangingLibraries = false
        @State private var libraryOrder = LibraryRowOrderStore.shared
        @FocusState private var focusedLibraryId: Int?
        @FocusState private var focusedTab: ForYouTab?
        @FocusState private var alphabetFocused: Bool
        @FocusState private var filterFocused: Bool
        @FocusState private var choiceFocused: Bool
        @Environment(AppRouter.self) private var router

        private static let pageSize = 70

        private var choices: PersonalListFilter.Choices { tab.filterChoices }

        private var selectedFilter: PersonalListFilter {
            (filters[tab] ?? PersonalListFilter()).limited(to: choices)
        }

        private var letter: String? { letters[tab] }

        /// In memory under `personal:`, so a profile change clears it.
        private var pageCacheKey: String {
            "personal:tvForYou:\(tab):letter=\(letter ?? "none"):\(selectedFilter.cacheKey)"
        }

        /// One list, letter and filter, for one server and profile.
        private struct ShownList: Equatable {
            let key: String
            let account: MainTabLibraryAuthority?
        }

        private var currentList: ShownList {
            ShownList(key: pageCacheKey, account: MainTabLibraryAuthority(
                serverId: ServerRegistry.activeServerIDSnapshot, profileId: AuthService.shared.profileId
            ))
        }

        /// What reloads the list, as on iPhone and iPad: another list, and on
        /// Watchlist a change from a tracker plugin or iCloud.
        private struct ReloadKey: Hashable {
            let page: String
            let watchlistRevision: Int
        }

        private var reloadKey: ReloadKey {
            guard tab == .watchlist else { return ReloadKey(page: pageCacheKey, watchlistRevision: 0) }
            let trackers = MDBListSyncStore.shared.watchlistRevision + SimklSyncStore.shared.watchlistRevision
                + TraktSyncStore.shared.watchlistRevision
            return ReloadKey(page: pageCacheKey, watchlistRevision: trackers + cloudRevision)
        }

        /// Focus is on the top menu, the library row or the sub-tab row.
        private var isFocusAboveContent: Bool {
            isTopMenuFocused || focusedLibraryId != nil || focusedTab != nil
                || alphabetFocused || filterFocused || choiceFocused
        }

        var body: some View {
            let shownLibraries = libraryOrder.ordered(libraries)
            VStack(alignment: .leading, spacing: 32) {
                ScrollView(.vertical) {
                    if !libraries.isEmpty {
                        VStack(alignment: .leading, spacing: TVHomeRowGeometry.headingSpacing) {
                            libraryHeading
                            LibraryCardRow(
                                libraries: shownLibraries,
                                focusedLibraryId: $focusedLibraryId,
                                defaultLibraryId: entryLibraryId,
                                isArranging: $isArrangingLibraries,
                                onOpen: { router.navigate(to: .library(libraryId: $0.id, title: $0.name)) },
                                onMove: { library, offset in
                                    libraryOrder.move(library, by: offset, in: shownLibraries)
                                },
                                onMoveUp: handUpToTopMenu
                            )
                        }
                        .padding(.bottom, 16)
                    }
                    subTabRow
                        .padding(.bottom, tab.isCatalogueList ? 32 : 0)
                    content
                }
                .contentMargins(.top, 28, for: .scrollContent)
                .scrollClipDisabled()
                .scrollIndicators(tab.isCatalogueList ? .automatic : .hidden)
                .modifier(TVPersonalScrollAppearance())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.top, VividTheme.Skyline.barTopInset + 82)
            // Also runs again on coming back from a title.
            .task(id: reloadKey) { await reload() }
            .onReceive(NotificationCenter.default.publisher(for: VividCloudPreferences.watchlistsChanged)) { _ in
                cloudRevision += 1
            }
            .onDisappear { isArrangingLibraries = false }
            .onAppear {
                // Playlists still selected from an Emby or Jellyfin account, now on Silo.
                if !ForYouTab.offered(for: MediaServerProvider.active).contains(tab) { tab = .watchlist }
                applyFocusRequest()
            }
            .onChange(of: focusRequest) { applyFocusRequest() }
            .onChange(of: isTopMenuFocused) {
                if !isTopMenuFocused { applyFocusRequest() }
            }
            .onChange(of: focusedLibraryId) {
                if let focusedLibraryId { lastLibraryId = focusedLibraryId }
            }
        }

        // MARK: Library row heading

        /// The library row's title, like a Home row's.
        private var libraryHeading: some View {
            Text("Libraries")
                .font(.system(size: 36, weight: .semibold))
                .lineLimit(1)
                .frame(height: TVHomeRowGeometry.headingHeight)
                .padding(.horizontal, VividTheme.safePadding)
                .accessibilityAddTraits(.isHeader)
        }

        // MARK: Sub-tabs

        private var subTabRow: some View {
            HStack(spacing: 14) {
                ForEach(ForYouTab.offered(for: MediaServerProvider.active)) { option in
                    subTabButton(option)
                }
                Spacer()
                if libraries.contains(where: { $0.isMovieLibrary || $0.isSeriesLibrary || $0.isMixedLibrary }) {
                    Button { router.navigate(to: .movieChoice) } label: {
                        ViewThatFits(in: .horizontal) {
                            Label("Choose for me", systemImage: "die.face.5").fixedSize()
                            Image(systemName: "die.face.5")
                        }
                    }
                    .focused($choiceFocused)
                    .accessibilityLabel("Choose for me")
                    .buttonStyle(TVBrowseControlPillStyle(scalesOnFocus: false))
                    .focusEffectDisabled()
                }
                if !choices.isEmpty {
                    filterMenu
                }
                TVAlphabetMenu(selected: letter, scalesOnFocus: false) { letters[tab] = $0 }
                    .focusEffectDisabled()
                    .focused($alphabetFocused)
            }
            .padding(.horizontal, 80)
            .focusSection()
            .defaultFocus($focusedTab, tab, priority: .userInitiated)
            .onMoveCommand { direction in
                // With libraries above, Up moves to their row natively.
                guard direction == .up, libraries.isEmpty else { return }
                handUpToTopMenu()
            }
        }

        private func subTabButton(_ option: ForYouTab) -> some View {
            let isSelected = option == tab
            let isFocused = focusedTab == option
            return Button { tab = option } label: {
                Text(verbatim: option.title)
                    .font(.system(size: 26, weight: .semibold))
                    .padding(.horizontal, 22)
                    .frame(height: TVBrowseControlPillStyle.height)
                    .foregroundStyle(isFocused || isSelected ? Color.white : Color.white.opacity(0.65))
                    .background(TVBrowsePillBackground(isFocused: isFocused, isSelected: isSelected))
            }
            .buttonStyle(.vividFlat)
            .focusEffectDisabled()
            .focused($focusedTab, equals: option)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }

        private var filterMenu: some View {
            let filter = selectedFilter
            return Menu {
                PersonalListFilterMenuContent(
                    filter: Binding(get: { selectedFilter }, set: { filters[tab] = $0 }),
                    showsAlphabet: false,
                    choices: choices
                )
            } label: {
                Label {
                    if filter.isActive {
                        Text("Filter · \(filter.activeCount)")
                    } else {
                        Text("Filter")
                    }
                } icon: {
                    Image(systemName: "line.3.horizontal.decrease")
                }
            }
            .menuStyle(.button)
            .buttonStyle(TVBrowseControlPillStyle(active: filter.isActive, scalesOnFocus: false))
            .focusEffectDisabled()
            .focused($filterFocused)
            .accessibilityHint(Text("Choose filters"))
        }

        // MARK: Content

        @ViewBuilder
        private var content: some View {
            if !tab.isCatalogueList {
                TVLibraryCollectionsView(
                    libraries: libraries,
                    filter: selectedFilter,
                    letter: letter,
                    isFocusUp: isFocusAboveContent,
                    showsPlaylists: tab == .playlists
                )
                // Collections and Playlists don't share loaded cards.
                .id(tab)
            } else if items.isEmpty, let error {
                ErrorView(state: error, onRetry: { Task { await reload() } })
            } else if items.isEmpty && !isLoading {
                emptyState
                    .frame(maxWidth: .infinity, minHeight: 360)
                    .focusable()
            } else {
                TVCatalogGrid(
                    items: items,
                    isLoading: isLoading,
                    hasMore: hasMore,
                    onItemTap: { router.navigate(to: .itemDetail(browseItem: $0)) },
                    onNearEnd: { _ in Task { await loadPage(reset: false) } },
                    onRetry: loadMoreFailed ? { Task { await tryAgain() } } : nil,
                    fixedColumnCount: VividTheme.Skyline.posterGridColumns,
                    isFocusElsewhere: isFocusAboveContent,
                    onUserStateChanged: { change in
                        if let index = items.firstIndex(where: { $0.contentId == change.contentId }),
                           let state = items[index].userState {
                            // Kept for a card built again further along.
                            items[index].userState = MediaItemUserState(
                                played: change.played ?? state.played, isFavorite: change.isFavorite ?? state.isFavorite,
                                inWatchlist: change.inWatchlist ?? state.inWatchlist)
                        }
                        finishedTitleLeft(change)
                        removeIfNoLongerSaved(change)
                    }
                )
                // A root page, so the Adaptive backdrop is behind it.
                .environment(\.tvPosterFocusRing, .backdrop)
                .padding(.horizontal, 80)
                .padding(.bottom, 48)
            }
        }

        /// A chosen letter narrows the list as much as a filter does.
        @ViewBuilder
        private var emptyState: some View {
            if selectedFilter.isActive || letter != nil {
                EmptyStateView(
                    icon: "line.3.horizontal.decrease",
                    title: String(localized: "No titles match these filters")
                )
            } else if tab == .watchlist {
                EmptyStateView(icon: "bookmark", title: String(localized: "Your watchlist is empty"))
            } else {
                EmptyStateView(icon: "heart", title: String(localized: "Your favourites are empty"))
            }
        }

        /// The remembered library card while it's still offered, else the
        /// first.
        private var entryLibraryId: Int? {
            if let lastLibraryId, libraries.contains(where: { $0.id == lastLibraryId }) { return lastLibraryId }
            return libraryOrder.ordered(libraries).first?.id
        }

        private func handUpToTopMenu() {
            focusedLibraryId = nil
            focusedTab = nil
            alphabetFocused = false
            filterFocused = false
            choiceFocused = false
            onTopMenuFocusRequest()
        }

        /// Each request lands once, on the library row or, without
        /// libraries, on the current sub-tab. Coming back from a pushed page
        /// leaves focus where the navigation stack restores it.
        private func applyFocusRequest() {
            guard focusRequest > 0, focusRequest != lastAppliedFocusRequest, !isTopMenuFocused else { return }
            lastAppliedFocusRequest = focusRequest
            if let entryLibraryId {
                focusedLibraryId = entryLibraryId
            } else {
                focusedTab = tab
            }
        }

        // MARK: Loading

        /// What a cached first page keeps: the titles as shown, repeats
        /// already dropped.
        private struct CachedPage {
            let items: [BrowseItem]
            let hasMore: Bool
        }

        /// Loads the list again. Titles already shown for it stay up, as far as
        /// they were scrolled, until the new ones replace them together.
        private func reload() async {
            generation += 1
            let current = generation
            if isLoading, !isRefreshing { morePending = true }
            isLoading = false
            isRefreshing = false
            error = nil
            loadMoreFailed = false
            let list = currentList
            if items.isEmpty || !tab.isCatalogueList || shownList != list {
                items = []
                nextOffset = 0
                hasMore = true
                needsReload = false
                morePending = false
                shownList = list
                guard tab.isCatalogueList else { return }
                if let cached = ResponseCache.shared.get(list.key, as: CachedPage.self) {
                    items = cached.items
                    nextOffset = cached.items.count
                    hasMore = cached.hasMore
                }
            }
            await loadPage(reset: true)
            guard generation == current, morePending else { return }
            morePending = false
            if !Task.isCancelled { await loadPage(reset: false) }
        }

        /// Try Again under the list: the page that failed, or the whole list
        /// first and then the next page.
        private func tryAgain() async {
            let readsListFirst = needsReload
            await loadPage(reset: false, retry: true)
            if readsListFirst, !needsReload { await loadPage(reset: false) }
        }

        private func loadPage(reset asksForReset: Bool, retry: Bool = false) async {
            guard tab.isCatalogueList else { return }
            // Only Try Again reads the whole list again, not moving near its end.
            if needsReload, !asksForReset, !retry { return }
            let reset = asksForReset || needsReload
            if !reset && (!hasMore || loadMoreFailed != retry) { return }
            guard !isLoading else {
                if isRefreshing { morePending = true }
                return
            }

            isLoading = true
            isRefreshing = reset
            let requestGeneration = generation
            let requestTab = tab
            let requestLetter = letter
            let requestFilter = selectedFilter
            let requestList = currentList
            defer {
                if generation == requestGeneration {
                    isLoading = false
                    isRefreshing = false
                }
            }

            let isCurrent = {
                generation == requestGeneration
                    && currentList == requestList
                    && !Task.isCancelled
            }

            var query = [
                "source": requestTab.source,
                "limit": String(Self.pageSize),
                "include_total": "false",
            ]
            if let requestLetter {
                query["name_prefix"] = requestLetter
                query["sort"] = "title"
                query["order"] = "asc"
            }
            requestFilter.apply(to: &query)

            do {
                var pages: [CachedPage] = []
                if requestFilter.needsWholeList {
                    var wholeListFilter = requestFilter
                    wholeListFilter.namePrefix = requestLetter
                    let all = try await PersonalListLoader.loadAll(source: requestTab.source, filter: wholeListFilter)
                    pages = [CachedPage(items: all, hasMore: false)]
                } else {
                    let start = reset ? 0 : nextOffset
                    let baseQuery = query
                    let fetch: @MainActor (Int, String?) async throws -> CatalogResponse = { offset, _ in
                        var pageQuery = baseQuery
                        pageQuery["offset"] = String(offset)
                        let page = try await VividAPI.shared.catalog(query: pageQuery)
                        guard isCurrent() else { throw CancellationError() }
                        return page
                    }
                    let responses: [CatalogResponse]
                    if reset {
                        responses = try await CatalogResponse.pages(covering: nextOffset, fetch: fetch)
                    } else {
                        responses = [try await fetch(start, nil)]
                    }
                    var end = start
                    for response in responses {
                        end += response.items.count
                        pages.append(CachedPage(items: response.items, hasMore: response.continues(past: end)))
                    }
                }
                guard isCurrent() else { return }
                loadMoreFailed = false
                needsReload = false

                var shown = reset ? [] : items
                var end = reset ? 0 : nextOffset
                var seen = Set(shown.map(\.contentId))
                var firstPage: CachedPage?
                for page in pages {
                    shown.append(contentsOf: page.items.filter { seen.insert($0.contentId).inserted })
                    end += page.items.count
                    if firstPage == nil { firstPage = CachedPage(items: shown, hasMore: page.hasMore) }
                }
                items = shown
                nextOffset = end
                hasMore = pages.last?.hasMore ?? false
                if reset, let firstPage {
                    ResponseCache.shared.set(firstPage, for: requestList.key)
                }
            } catch {
                guard isCurrent() else { return }
                let failure = ErrorState(error)
                if failure.isRefusal {
                    // The server won't show the list, so neither does the page.
                    ResponseCache.shared.remove(requestList.key)
                    items = []
                    nextOffset = 0
                    hasMore = false
                    self.error = failure
                } else if reset {
                    self.error = failure
                    needsReload = tab == .watchlist && !items.isEmpty && hasMore && MediaServerProvider.active.usesNativeUser
                    if needsReload { loadMoreFailed = true }
                } else if !ItemDetailViewModel.isCancellation(error) {
                    loadMoreFailed = true
                }
            }
        }

        /// Silo takes a film off the Watchlist itself once it's watched. The
        /// card stays, with the next page starting one place earlier.
        private func finishedTitleLeft(_ change: TVTitleStateChange) {
            guard tab == .watchlist, change.played == true, MediaServerProvider.active == .silo,
                  hasMore, items.contains(where: { $0.contentId == change.contentId }) else { return }
            guard !isRefreshing else {
                Task { await reload() }
                return
            }
            nextOffset = max(0, nextOffset - 1)
            guard isLoading else { return }
            // An answer already on its way starts from the old place.
            generation += 1
            isLoading = false
            Task { await loadPage(reset: false) }
        }

        /// A poster's hold menu took the title off this list. The grid gives
        /// focus to the title that takes its place.
        private func removeIfNoLongerSaved(_ change: TVTitleStateChange) {
            guard tab.isCatalogueList, (tab == .watchlist ? change.inWatchlist : change.isFavorite) == false,
                  let index = items.firstIndex(where: { $0.contentId == change.contentId }) else { return }
            // An answer already on its way could bring the title back.
            generation += 1
            isLoading = false
            isRefreshing = false
            morePending = false
            // Removing a title shifts every later server page back one place.
            nextOffset = max(0, nextOffset - 1)
            ResponseCache.shared.removeAll(withPrefix: "personal:tvForYou:\(tab):")
            items.remove(at: index)
        }
    }
}
#endif
