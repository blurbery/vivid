import SwiftUI

/// The Search tab: library titles from the server and the on-device index,
/// then the other saved profiles' titles a row each, with titles to request
/// and the way to My Requests below them when the account has a request
/// service (Silo's own requests or Seerr).
struct SearchView: View {
    private let blurRequest: Int
    @Binding private var seededQuery: AppRouter.SearchRequest?

    @State private var model = SearchViewModel()
    @State private var requests = RequestSearchSectionViewModel()
    @State private var otherProfileSettings = OtherProfileSearchSettings.shared
    @State private var recents = RecentSearches.shared
    @State private var savedAccounts = TVSavedAccountStore.shared
    @Environment(AppRouter.self) private var router

    #if os(iOS)
    @FocusState private var fieldFocused: Bool
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.usesDuoSideTabBar) private var usesDuoSideTabBar
    @Environment(\.duoTabBarLength) private var duoTabBarLength
    @Environment(\.duoControlCorner) private var duoControlCorner
    #endif

    /// `usesTVTopMenuInset` is accepted for callers' sake; the Apple TV top
    /// inset is fixed.
    init(
        usesTVTopMenuInset: Bool = true,
        blurRequest: Int = 0,
        seededQuery: Binding<AppRouter.SearchRequest?> = .constant(nil)
    ) {
        self.blurRequest = blurRequest
        _seededQuery = seededQuery
    }

    var body: some View {
        page
            .onChange(of: model.query) {
                model.queryDidChange()
                updateRequests()
            }
            .onChange(of: model.mediaType) {
                updateRequests()
                Task { await model.mediaTypeDidChange() }
            }
            .onChange(of: MediaRequestsSource.identity) {
                updateRequests()
            }
            .onChange(of: otherProfileSettings.isEnabled) {
                model.otherProfilesSettingDidChange()
            }
            .onSubmit(of: .search) {
                rememberSearch(model.query)
            }
            .onAppear {
                model.warmUp()
                updateRequests()
                recents.keepOnly(profileIDs: Set(savedAccounts.accounts.map(\.id)))
            }
            .task(id: seededQuery?.id) {
                // A Siri search applies once, then the request is cleared.
                guard let request = seededQuery else { return }
                model.mediaType = .all
                model.query = request.query
                seededQuery = nil
            }
    }

    private var requestMediaType: RequestMediaType {
        switch model.mediaType {
        case .all: .all
        case .movie: .movie
        case .series: .series
        }
    }

    private func updateRequests() {
        requests.onQueryChanged(model.query, mediaType: requestMediaType)
    }

    private func tabTitle(_ type: SearchMediaType) -> String {
        type == .all ? String(localized: "Top Results") : type.title
    }

    /// Opens a library result, keeping the search whose results it came from.
    private func open(_ item: BrowseItem) {
        rememberSearch(model.searchedQuery)
        router.navigate(to: .itemDetail(browseItem: item))
    }

    private func loadMore() {
        Task { await model.loadMore() }
    }

    // MARK: Recent searches

    /// Recent searches belong to the saved profile in use.
    private var profileID: String? { savedAccounts.activeID }

    private var recentQueries: [String] { recents.queries(for: profileID) }

    private var showsRecentSearches: Bool { model.isQueryBlank && !recentQueries.isEmpty }

    private func rememberSearch(_ text: String) {
        recents.record(text, for: profileID)
    }

    private func searchAgain(_ text: String) {
        model.query = text
        rememberSearch(text)
    }

    private func forget(_ text: String) {
        recents.remove(text, for: profileID)
    }

    private func clearRecentSearches() {
        recents.clear(for: profileID)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if model.isSearching && model.results.isEmpty {
            Color.clear
        } else if let error = model.error, model.results.isEmpty {
            // A failed next page keeps the results already on screen.
            ErrorView(state: error, onRetry: { Task { await model.search(reset: true) } })
        } else if model.hasSearched && model.results.isEmpty {
            emptyState(title: "No results", subtitle: "Try a different search term")
        } else if model.results.isEmpty {
            emptyState(title: "Search Vivid", subtitle: "Find movies and series")
        } else {
            resultsGrid
        }
    }

    /// The other saved profiles' rows go under whatever this profile shows,
    /// "No results" and a failed search included. They wait while this
    /// profile's first results are still coming, so the grid always lands
    /// above them and never pushes them down.
    @ViewBuilder
    private var otherProfileRows: some View {
        if otherProfileSettings.isEnabled, !model.isQueryBlank, !model.otherProfiles.isEmpty,
           !(model.isSearching && model.results.isEmpty) {
            // Switching to another profile rebuilds the app, so the search is
            // kept here, under the profile it was made in, before it starts.
            OtherProfileSearchRows(
                rows: model.otherProfiles,
                query: model.otherProfilesQuery,
                onLeave: { rememberSearch(model.otherProfilesQuery) }
            )
        }
    }

    private func emptyState(title: LocalizedStringKey, subtitle: LocalizedStringKey) -> some View {
        VStack {
            Spacer(minLength: 80)
            EmptyStateView(icon: "magnifyingglass", title: title, subtitle: subtitle)
        }
    }

    private var resultsGrid: some View {
        VStack(alignment: .leading, spacing: resultsSpacing) {
            Text("\(model.displayedTotal) results")
                .font(.vividCaption)
                .foregroundStyle(Color.vividSecondaryText)
            #if os(iOS)
            CatalogGrid(
                items: model.results,
                isLoading: model.isSearching,
                hasMore: model.hasMore,
                forcesThreeColumnsOnPhone: true,
                onItemOpen: { _ in rememberSearch(model.searchedQuery) },
                onLoadMore: loadMore
            )
            #else
            TVCatalogGrid(
                items: model.results,
                isLoading: model.isSearching,
                hasMore: model.hasMore,
                onItemTap: open,
                onNearEnd: { _ in loadMore() },
                fixedColumnCount: VividTheme.Skyline.posterGridColumns,
                prefersDefaultFocusOnFirstItem: true
            )
            #endif
        }
    }

    #if os(iOS)
    private var resultsSpacing: CGFloat { 16 }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private var showsTypeTabs: Bool { !model.isQueryBlank }

    /// On the Duo's inner screen in portrait the X stands in the top corner,
    /// on the search field's line, so the field ends before the X's column.
    /// Beside the side strip the safe area already keeps them apart.
    private var searchFieldTrailingInset: CGFloat {
        guard let duoControlCorner, duoControlCorner.edge == .trailing, !usesDuoSideTabBar else { return 0 }
        return 2 * PhoneDuo.ControlCorner.centreFromEdge
    }

    private var page: some View {
        ScrollView(.vertical) {
            VStack(spacing: 16) {
                if isPad {
                    inlineField
                }
                if showsRecentSearches {
                    recentSearches
                }
                if showsTypeTabs && !usesDuoSideTabBar {
                    typeTabs
                }
                content
                otherProfileRows
                if MediaRequestsSource.isAvailable {
                    RequestSearchSectionView(viewModel: requests, onOpen: { rememberSearch(requests.resultsQuery) })
                    myRequestsEntry
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .onDuo { scrollView in
            scrollView.duoBottomPageTabs(isActive: showsTypeTabs && usesDuoSideTabBar) {
                typeTabs
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
        }
        .background(VividAppBackdrop())
        .navigationTitle("Search")
        .vividNavigationTitleDisplayMode(.inline)
        .vividToolbarColorSchemeDark()
        .toolbarBackground(Color.black, for: .navigationBar)
        .modifier(PhoneSearchField(
            isActive: !isPad,
            text: $model.query,
            isFocused: $fieldFocused,
            trailingInset: searchFieldTrailingInset
        ))
        .onDuoTabletopChange { posture in
            if posture != nil, router.presentedItemDetail == nil, router.presentedPlayer == nil, router.path.isEmpty {
                fieldFocused = true
            }
        }
        .onChange(of: blurRequest) { fieldFocused = false }
        .onChange(of: router.presentedItemDetail?.id) { _, id in
            if id != nil { fieldFocused = false }
        }
        .onDisappear { fieldFocused = false }
    }

    private var inlineField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(String(localized: "Search movies and series..."), text: $model.query)
                .focused($fieldFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { rememberSearch(model.query) }
            if !model.query.isEmpty {
                Button {
                    model.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear search"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.1), in: Capsule())
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
    }

    private var typeTabs: some View {
        HStack(spacing: 4) {
            ForEach(SearchMediaType.allCases) { type in
                let isSelected = type == model.mediaType
                Button {
                    model.mediaType = type
                } label: {
                    Text(verbatim: tabTitle(type))
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, PhoneDuo.isDuo ? 0 : 11)
                        .frame(height: PhoneDuo.isDuo ? PhoneDuo.pageTabSegmentHeight : nil)
                        .foregroundStyle(isSelected ? Color.black : Color.white)
                        .background(Capsule().fill(isSelected ? Color.white : Color.clear))
                        // The whole segment takes the tap, not only its title.
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5)
        // A tap in the gaps stops here. On the Duo the tabs float over the
        // results, and it would otherwise open the poster behind them.
        .contentShape(Capsule())
        .vividGlass(in: Capsule())
        .overlay(
            // The platter glass has no rim.
            Capsule()
                .strokeBorder(Color.white.opacity(PhoneDuo.usesPlatterGlass ? 0 : 0.12), lineWidth: 1)
                .allowsHitTesting(false)
        )
        .frame(maxWidth: isPad ? 520 : .infinity)
        .onDuo { $0.frame(maxWidth: PhoneDuo.pageTabsMaxWidth(horizontalSizeClass)) }
        .frame(maxWidth: duoTabBarLength)
        .frame(maxWidth: .infinity)
    }

    /// The recent searches in one row, newest first, then a bin that clears
    /// them all. Centred when they fit, otherwise the row scrolls sideways.
    /// Touch and hold a search to remove only that one.
    private var recentSearches: some View {
        ViewThatFits(in: .horizontal) {
            recentSearchRow
                .frame(maxWidth: .infinity)
            ScrollView(.horizontal, showsIndicators: false) {
                recentSearchRow
            }
        }
    }

    private var recentSearchRow: some View {
        HStack(spacing: 8) {
            ForEach(recentQueries, id: \.self) { query in
                Button {
                    searchAgain(query)
                } label: {
                    Label {
                        Text(verbatim: query).lineLimit(1)
                    } icon: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.white.opacity(0.1), in: Capsule())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(role: .destructive) {
                        forget(query)
                    } label: {
                        Label("Remove from Recent Searches", systemImage: "trash")
                    }
                }
            }
            Button(action: clearRecentSearches) {
                Image(systemName: "trash")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.1), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Clear Recent Searches"))
        }
        .fixedSize()
    }

    /// Opens My Requests. Shown where the request results go whenever the
    /// account has a request service, styled as a recent search is.
    private var myRequestsEntry: some View {
        Button {
            router.navigate(to: .myRequests)
        } label: {
            Label {
                Text("My Requests").lineLimit(1)
            } icon: {
                Image(systemName: "tray.full")
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }

    /// The system search field in the navigation bar, used on iPhone. iPad
    /// shows its own field in the page instead.
    private struct PhoneSearchField: ViewModifier {
        let isActive: Bool
        let text: Binding<String>
        let isFocused: FocusState<Bool>.Binding
        let trailingInset: CGFloat

        func body(content: Content) -> some View {
            if isActive {
                content
                    .vividSearchable(
                        text: text,
                        prompt: String(localized: "Search movies and series..."),
                        trailingInset: trailingInset
                    )
                    .searchFocused(isFocused)
            } else {
                content
            }
        }
    }
    #else
    private var resultsSpacing: CGFloat { 24 }

    private static let recentSearchesTopPadding: CGFloat = -40

    private var page: some View {
        ScrollView(.vertical) {
            VStack(spacing: 24) {
                if showsRecentSearches {
                    recentSearches
                }
                typeTabs
                    .padding(.horizontal, 48)
                    .frame(maxWidth: .infinity)
                    .focusSection()
                content
                otherProfileRows
                if MediaRequestsSource.isAvailable {
                    RequestSearchSectionView(viewModel: requests, onOpen: { rememberSearch(requests.resultsQuery) })
                    myRequestsEntry
                }
            }
            // With recent searches the row moves up over the keyboard's
            // divider, as far from the letters as it is from the tabs below.
            .padding(.top, showsRecentSearches ? Self.recentSearchesTopPadding : 48)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Search")
        .vividSearchable(text: $model.query, prompt: String(localized: "Search movies and series..."))
    }

    private var typeTabs: some View {
        HStack(spacing: 24) {
            rule
            HStack(spacing: 8) {
                ForEach(SearchMediaType.allCases) { type in
                    Button {
                        model.mediaType = type
                    } label: {
                        Text(verbatim: tabTitle(type))
                            .font(.system(size: 23, weight: .semibold))
                            .padding(.horizontal, 24)
                            .padding(.vertical, 13)
                    }
                    .buttonStyle(TabButtonStyle(isSelected: type == model.mediaType))
                }
            }
            .padding(6)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
            .fixedSize()
            rule
        }
        .padding(.vertical, 20)
    }

    /// The recent searches in one row, newest first, then a bin that clears
    /// them all. Press and hold a search to remove only that one.
    private var recentSearches: some View {
        ViewThatFits(in: .horizontal) {
            recentSearchRow
                .frame(maxWidth: .infinity)
            ScrollView(.horizontal) {
                recentSearchRow
                    .padding(.horizontal, 48)
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }

    private var recentSearchRow: some View {
        HStack(spacing: 16) {
            ForEach(recentQueries, id: \.self) { query in
                Button {
                    searchAgain(query)
                } label: {
                    Label {
                        Text(verbatim: query).lineLimit(1)
                    } icon: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .font(.system(size: 23, weight: .semibold))
                    .padding(.horizontal, 24)
                    .padding(.vertical, 13)
                }
                .buttonStyle(TabButtonStyle(isSelected: false, restingFill: Color.white.opacity(0.12)))
                .contextMenu {
                    Button(role: .destructive) {
                        forget(query)
                    } label: {
                        Label("Remove from Recent Searches", systemImage: "trash")
                    }
                }
            }
            Button(action: clearRecentSearches) {
                Image(systemName: "trash")
                    .font(.system(size: 23, weight: .semibold))
                    .padding(13)
            }
            .buttonStyle(TabButtonStyle(isSelected: false, restingFill: Color.white.opacity(0.12)))
            .accessibilityLabel(Text("Clear Recent Searches"))
        }
        .fixedSize()
    }

    /// Opens My Requests. Shown where the request results go whenever the
    /// account has a request service, styled as a recent search is.
    private var myRequestsEntry: some View {
        Button {
            router.navigate(to: .myRequests)
        } label: {
            Label {
                Text("My Requests").lineLimit(1)
            } icon: {
                Image(systemName: "tray.full")
            }
            .font(.system(size: 23, weight: .semibold))
            .padding(.horizontal, 24)
            .padding(.vertical, 13)
        }
        .buttonStyle(TabButtonStyle(isSelected: false, restingFill: Color.white.opacity(0.12)))
        .frame(maxWidth: .infinity)
        .focusSection()
    }

    private var rule: some View {
        Rectangle()
            .fill(Color.white.opacity(0.18))
            .frame(height: 1)
            .frame(maxWidth: .infinity)
    }

    private struct TabButtonStyle: ButtonStyle {
        let isSelected: Bool
        var restingFill: Color = .clear

        func makeBody(configuration: Configuration) -> some View {
            TabButton(configuration: configuration, isSelected: isSelected, restingFill: restingFill)
        }
    }

    private struct TabButton: View {
        let configuration: ButtonStyleConfiguration
        let isSelected: Bool
        let restingFill: Color
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .foregroundStyle(isFocused ? Color.black : Color.white)
                .background(Capsule().fill(fill))
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .animation(.easeOut(duration: 0.15), value: isFocused)
        }

        private var fill: Color {
            if isFocused { return .white }
            return isSelected ? Color.white.opacity(0.24) : restingFill
        }
    }
    #endif
}
