import SwiftUI

/// The Search tab: collections, playlists, studios and networks whose names
/// match in one row, people in a People row, library titles
/// from the server and the on-device index, then the other saved profiles'
/// titles a row each, with titles to request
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
    @State private var playlists = LivePlaylistStore.shared
    @Environment(AppRouter.self) private var router
    @Environment(\.liveIsOn) private var liveIsOn

    #if os(iOS)
    @FocusState private var fieldFocused: Bool
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.usesDuoSideTabBar) private var usesDuoSideTabBar
    @Environment(\.duoTabBarLength) private var duoTabBarLength
    @Environment(\.duoSideStrip) private var duoSideStrip
    /// The room the Duo's page has for its content, under the field and
    /// above the keyboard.
    @State private var duoPageHeight: CGFloat = 0
    @State private var duoRecentsHeight: CGFloat = 0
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
            // The last playlist went, or Live was turned off. What was typed
            // was for the channels here, so no server is asked about it.
            .onChange(of: offersLive) { _, offers in
                if !offers, model.mediaType == .live {
                    model.query = ""
                    model.mediaType = .all
                }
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
        case .all, .live: .all
        case .movie: .movie
        case .series: .series
        }
    }

    private func updateRequests() {
        // Nobody requests a channel.
        requests.onQueryChanged(showsLive ? "" : model.query, mediaType: requestMediaType)
    }

    /// Live's channels have a tab of their own once there's a playlist.
    private var offersLive: Bool { liveIsOn && !playlists.playlists.isEmpty }

    private var showsLive: Bool { offersLive && model.mediaType == .live }

    private var tabs: [SearchMediaType] { SearchMediaType.allCases.filter { $0 != .live || offersLive } }

    private var fieldPrompt: String {
        offersLive ? String(localized: "Search movies, series and channels...") : String(localized: "Search movies and series...")
    }

    private var liveResults: some View {
        LiveSearchResults(query: model.query) { channel, plays, found in
            rememberSearch(found)
            // On iPhone and iPad this page has a router of its own, which has
            // no tabs.
            LiveOpening.shared.open(channel, plays: plays, router: router.appRouter ?? router)
        }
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

    /// Opens a person from the People row on their person page, keeping the
    /// search that found them.
    private func openPerson(_ personId: String) {
        guard let id = Int(personId) else { return }
        rememberSearch(model.peopleQuery)
        router.navigate(to: .personDetail(personId: id))
    }

    /// Opens a collection, playlist, studio or network on its own page,
    /// keeping the search that found it.
    private func open(_ group: SearchGroup) {
        rememberSearch(model.groupsQuery)
        router.navigate(to: group.route)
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
            centredOnScreen(ErrorView(state: error, onRetry: { Task { await model.search(reset: true) } }))
        } else if model.hasSearched && model.results.isEmpty {
            // People and collections found by name are results too, so the
            // message only shows when none matched either.
            if model.people.isEmpty, model.groups.isEmpty {
                emptyState(title: "No results", subtitle: "Try a different search term")
            }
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

    /// Collections, playlists, studios and networks whose names match, above
    /// the People row: it's known first, so nothing lands above it later.
    /// Left out when none match.
    @ViewBuilder
    private var groupsRow: some View {
        if !model.isQueryBlank, !model.groups.isEmpty {
            SearchGroupsRow(groups: model.groups, onOpen: { open($0) })
        }
    }

    /// People whose names match the search, on the same portrait cards as a
    /// title's Cast & Crew, above the titles. Left out when nobody matches.
    /// A card opens the person page.
    @ViewBuilder
    private var peopleRow: some View {
        if !model.isQueryBlank, !model.people.isEmpty {
            let people = model.people.map(\.castMember)
            #if os(iOS)
            // The section insets itself as a detail page's does, so it
            // steps out of the page's margin and its rail scrolls edge to
            // edge.
            MobileCastCrewSection(cast: people, crew: [], onSelectPerson: openPerson, title: Text("People"))
                .padding(.horizontal, -16)
            #else
            TVDetailSection(title: "People") {
                TVCastAndCrewRail(cast: people, crew: [], onSelectPerson: openPerson)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            #endif
        }
    }

    private func emptyState(title: LocalizedStringKey, subtitle: LocalizedStringKey) -> some View {
        centredOnScreen(VStack {
            Spacer(minLength: emptyStateTopSpace)
            EmptyStateView(icon: "magnifyingglass", title: title, subtitle: subtitle)
        })
    }

    /// Beside the side strip on the iPhone Duo's inner screen, centres a
    /// view that fills the page's width on the whole screen. Elsewhere the
    /// view is unchanged.
    private func centredOnScreen(_ view: some View) -> some View {
        #if os(iOS)
        view.onDuo { $0.duoCentredOnScreen(duoSideStrip) }
        #else
        view
        #endif
    }

    private var resultsGrid: some View {
        VStack(alignment: .leading, spacing: resultsSpacing) {
            if model.showingSavedResults {
                savedResultsNotice
            } else {
                Text("\(model.displayedTotal) results")
                    .vividFont(.caption)
                    .foregroundStyle(Color.vividSecondaryText)
            }
            #if os(iOS)
            CatalogGrid(
                items: model.results,
                isLoading: model.isSearching,
                hasMore: model.hasMore,
                loadMoreFailed: model.loadMoreFailed,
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
                onNearEnd: { _ in if !model.loadMoreFailed { loadMore() } },
                onRetry: retryResults,
                fixedColumnCount: VividTheme.Skyline.posterGridColumns,
                prefersDefaultFocusOnFirstItem: true
            )
            #endif
        }
    }

    /// Apple TV keeps Try Again under the grid, so nothing above the
    /// results takes focus.
    @ViewBuilder
    private var savedResultsNotice: some View {
        let notice = Text("Showing saved results. Couldn’t reach your server.")
            .foregroundStyle(Color.vividSecondaryText)
        #if os(iOS)
        HStack {
            notice
            Button("Try Again") { Task { await model.search(reset: true) } }
        }
        .vividFont(.caption)
        #else
        notice.vividFont(.caption)
        #endif
    }

    #if os(tvOS)
    private var retryResults: (() -> Void)? {
        if model.showingSavedResults {
            return { Task { await model.search(reset: true) } }
        }
        guard model.loadMoreFailed else { return nil }
        return { loadMore() }
    }
    #endif

    #if os(iOS)
    private var resultsSpacing: CGFloat { 16 }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private var showsTypeTabs: Bool { !model.isQueryBlank }

    /// The Duo's cover screen has little room above the keyboard.
    private var emptyStateTopSpace: CGFloat { PhoneDuo.isDuo ? 24 : 80 }

    private var page: some View {
        pageLayout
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

    @ViewBuilder
    private var pageLayout: some View {
        if PhoneDuo.isDuo {
            duoPage
        } else {
            standardPage
        }
    }

    // MARK: iPhone Duo

    /// The Duo's Search has no navigation bar. Its field is a glass pill
    /// on the line a navigation bar's row takes, which is the X's line on
    /// the inner screen in portrait. On the inner screen the field, the
    /// recent searches, the page's messages, My Requests and the type tabs
    /// are centred on the whole screen, and results keep the width beside
    /// the strip, as every other grid does. On the cover everything stays
    /// beside the strip, in line with the results.
    private var duoPage: some View {
        ScrollView(.vertical) {
            VStack(spacing: 16) {
                if model.isQueryBlank {
                    duoStartPage
                } else {
                    if !usesDuoSideTabBar {
                        typeTabs
                    }
                    if showsLive {
                        liveResults
                    } else {
                        groupsRow
                        peopleRow
                        content
                        otherProfileRows
                        if MediaRequestsSource.isAvailable {
                            RequestSearchSectionView(viewModel: requests, onOpen: { rememberSearch(requests.resultsQuery) })
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            // Measures the room the page has, without taking any itself.
            .background {
                Color.clear
                    .containerRelativeFrame(.vertical)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { duoPageHeight = $0 }
                    .allowsHitTesting(false)
            }
        }
        .dismissesSearchKeyboard($fieldFocused, restingBounce: .basedOnSize)
        .duoHeaderScrollContent()
        .duoBottomPageTabs(isActive: showsTypeTabs && usesDuoSideTabBar) {
            typeTabs
                .duoCentredOnScreen(duoSideStrip)
                .padding(.horizontal, 16)
                .padding(.top, 8)
        }
        .background(VividAppBackdrop())
        .navigationTitle("Search")
        .duoPageHeader { duoField }
        // My Requests stands next to the X, where the keyboard never covers
        // it and it's as close while results are showing.
        .duoStripShortcutButton(
            systemName: "tray.full",
            accessibilityLabel: "My Requests",
            isShown: MediaRequestsSource.isAvailable
        ) {
            router.navigate(to: .myRequests)
        }
    }

    /// Before anything is typed: the recent searches at the top, and the
    /// prompt centred in the room that's left, above the keyboard while
    /// it's up. It's as tall as the page, so there's nothing to scroll
    /// unless it can't all fit. When the recent searches leave too little
    /// room above the keyboard for the prompt, it goes.
    private var duoStartPage: some View {
        VStack(spacing: 16) {
            if showsRecentSearches {
                duoRecentSearches
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { duoRecentsHeight = $0 }
            }
            Spacer(minLength: 0)
            if duoShowsPrompt {
                EmptyStateView(icon: "magnifyingglass", title: "Search Vivid", subtitle: "Find movies and series")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .duoCentredOnScreen(duoSideStrip)
        .frame(minHeight: duoPageHeight)
    }

    /// The prompt takes about 125 points with the gap above it.
    private var duoShowsPrompt: Bool {
        guard showsRecentSearches, duoPageHeight > 0 else { return true }
        return duoPageHeight - duoRecentsHeight >= 125
    }

    private var duoField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .vividFont(size: 17, weight: .medium)
                .foregroundStyle(Color.white.opacity(0.6))
            TextField(fieldPrompt, text: $model.query)
                .focused($fieldFocused)
                .vividFont(size: 17)
                .foregroundStyle(Color.white)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { rememberSearch(model.query) }
            if !model.query.isEmpty {
                Button {
                    model.query = ""
                    // Ready to type again, even after a filter put the keyboard away.
                    fieldFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .frame(width: 30, height: PhoneDuo.HeaderLine.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear search"))
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The whole pill takes the tap, not only its text.
        .contentShape(Capsule())
        .onTapGesture { fieldFocused = true }
        .vividGlass(in: Capsule())
    }

    // MARK: iPhone and iPad

    private var standardPage: some View {
        ScrollView(.vertical) {
            VStack(spacing: 16) {
                if isPad {
                    inlineField
                }
                if showsRecentSearches {
                    recentSearches
                }
                if showsTypeTabs {
                    typeTabs
                }
                if showsLive, showsTypeTabs {
                    liveResults
                } else {
                    groupsRow
                    peopleRow
                    content
                    otherProfileRows
                    if MediaRequestsSource.isAvailable {
                        RequestSearchSectionView(viewModel: requests, onOpen: { rememberSearch(requests.resultsQuery) })
                        myRequestsEntry
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .dismissesSearchKeyboard($fieldFocused)
        .background(VividAppBackdrop())
        .navigationTitle("Search")
        .vividNavigationTitleDisplayMode(.inline)
        .vividToolbarColorSchemeDark()
        .toolbarBackground(Color.black, for: .navigationBar)
        .modifier(PhoneSearchField(isActive: !isPad, prompt: fieldPrompt, text: $model.query, isFocused: $fieldFocused))
    }

    private var inlineField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(fieldPrompt, text: $model.query)
                .focused($fieldFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { rememberSearch(model.query) }
            if !model.query.isEmpty {
                Button {
                    model.query = ""
                    // Ready to type again, even after a filter put the keyboard away.
                    fieldFocused = true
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
        .contentShape(Capsule())
        .onTapGesture { fieldFocused = true }
        .frame(maxWidth: .infinity)
    }

    private var typeTabs: some View {
        HStack(spacing: 4) {
            ForEach(tabs) { type in
                let isSelected = type == model.mediaType
                Button {
                    fieldFocused = false
                    model.mediaType = type
                } label: {
                    Text(verbatim: tabTitle(type))
                        .vividFont(size: 14, weight: .semibold)
                        .lineLimit(1)
                        .minimumScaleFactor(tabs.count > 3 ? 0.7 : PhoneDuo.isDuo ? 0.85 : 1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, PhoneDuo.isDuo ? 0 : 11)
                        .padding(.horizontal, tabs.count > 3 ? 4 : 0)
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

    /// The recent searches, newest first, then a bin that clears them all,
    /// wrapping onto as many centred lines as they need, as on the iPhone
    /// Duo. Touch and hold a search to remove only that one.
    private var recentSearches: some View {
        duoRecentSearches
    }

    /// The recent searches and the bin wrap onto as many centred lines as
    /// they need, so none is ever off screen.
    private var duoRecentSearches: some View {
        FlowLayout(spacing: 8, centresLines: true) {
            recentSearchButtons
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var recentSearchButtons: some View {
        ForEach(recentQueries, id: \.self) { query in
            Button {
                fieldFocused = false
                searchAgain(query)
            } label: {
                Label {
                    // Shorten the middle, so two long searches that
                    // differ at the end still read differently.
                    Text(verbatim: query).lineLimit(1).truncationMode(.middle)
                } icon: {
                    Image(systemName: "clock.arrow.circlepath")
                }
                .vividFont(size: 14, weight: .semibold)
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
            .vividFont(size: 14, weight: .semibold)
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
        let prompt: String
        let text: Binding<String>
        let isFocused: FocusState<Bool>.Binding

        func body(content: Content) -> some View {
            if isActive {
                content
                    .vividSearchable(text: text, prompt: prompt)
                    .searchFocused(isFocused)
            } else {
                content
            }
        }
    }
    #else
    private var resultsSpacing: CGFloat { 24 }

    private var emptyStateTopSpace: CGFloat { 80 }

    private static let recentSearchesTopPadding: CGFloat = -40

    /// How far the recent searches sit below their old place over the
    /// keyboard's divider, so they clear it. The gap to the tabs shrinks by
    /// the same amount, which keeps the tabs where they were.
    private static let recentSearchesDrop: CGFloat = 28

    private var page: some View {
        ScrollView(.vertical) {
            VStack(spacing: 24) {
                if showsRecentSearches {
                    recentSearches
                        .padding(.bottom, -Self.recentSearchesDrop)
                }
                typeTabs
                    .padding(.horizontal, 48)
                    .frame(maxWidth: .infinity)
                    .focusSection()
                if showsLive {
                    liveResults
                        .padding(.horizontal, 80)
                } else {
                    groupsRow
                    peopleRow
                    content
                    otherProfileRows
                    if MediaRequestsSource.isAvailable {
                        RequestSearchSectionView(viewModel: requests, onOpen: { rememberSearch(requests.resultsQuery) })
                        myRequestsEntry
                    }
                }
            }
            // With recent searches the row moves up into the space below
            // the keyboard's divider, about as far from the divider as it is
            // from the tabs below.
            .padding(.top, showsRecentSearches ? Self.recentSearchesTopPadding + Self.recentSearchesDrop : 48)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Search")
        .vividSearchable(text: $model.query, prompt: fieldPrompt)
    }

    private var typeTabs: some View {
        HStack(spacing: 24) {
            rule
            HStack(spacing: 8) {
                ForEach(tabs) { type in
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
