#if os(iOS)
import SwiftUI

/// The Calendar tab: Upcoming episodes of the profile's own series, and
/// TMDb's popular movies and series, out in the past year and coming soon. Days and times are the
/// device's own, in its locale.
struct CalendarView: View {
    enum Page: String, CaseIterable {
        case upcoming = "Upcoming", trending = "Trending"

        var title: String {
            switch self {
            case .upcoming: String(localized: "Upcoming")
            case .trending: String(localized: "Trending")
            }
        }
    }
    /// The page showing, which the shell keeps while another tab is open.
    @Binding var page: Page
    @State private var store = CalendarStore.shared
    @State private var tmdb = TVTMDbStore.shared
    @State private var filters = CalendarTrendingFilterStore.shared
    /// The day the lists were loaded for.
    @State private var today = CalendarDay()
    @State private var refreshState = PageRefreshState.idle
    @State private var trendingFilter: TrendingFilter = .all
    @State private var selectedTitle: TrendingTitle?
    /// What a Trending title's sheet was asked to open, used once it closes.
    @State private var titleAction: TrendingTitleAction?
    /// The library lookup for the Trending title that was last tapped.
    @State private var openingTitle: Task<Void, Never>?
    @State private var isOpeningTitle = false
    /// The Trending titles the profile's library has, by title ID, with
    /// each one's content ID there.
    @State private var libraryTitles: [String: String] = [:]
    /// The profile `libraryTitles` was read for.
    @State private var markedContext: String?
    @Environment(\.zoomNamespace) private var zoomNamespace
    @State private var showsMonth = false
    /// The day picked in the month view, used once it closes.
    @State private var monthPick: Date?
    /// Trending narrowed to one day from its month view.
    @State private var trendingDay: Date?
    /// Feeds the shared glass strip behind the status bar, as on For You.
    @State private var chromeScrollState = PageChromeScrollState()
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.usesDuoSideTabBar) private var usesDuoSideTabBar
    @Environment(\.duoTabBarLength) private var duoTabBarLength

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// A Trending title opens its full page: its library page when the
    /// profile has it, or its request page when the account can request.
    /// With neither, the sheet shows what TMDb says about it.
    private func open(_ title: TrendingTitle) {
        // A second tap while the first is still opening its page is
        // dropped, so the page isn't pushed twice.
        guard !isOpeningTitle else { return }
        isOpeningTitle = true
        openingTitle?.cancel()
        openingTitle = Task {
            defer { isOpeningTitle = false }
            let actions = TrendingTitleActionModel(title: title)
            await actions.load()
            guard !Task.isCancelled else { return }
            // Either page zooms out of the poster, as a title does on Home.
            switch actions.action {
            case .openInLibrary(let contentId):
                router.pendingZoomSourceID = Self.zoomID(title)
                router.navigate(to: .itemDetail(contentId: contentId))
            case .request(let mediaType, let tmdbId):
                router.requestZoomSourceID = zoomNamespace == nil ? nil : Self.zoomID(title)
                router.navigate(to: .requestDetail(mediaType: mediaType, tmdbId: tmdbId))
            case nil:
                router.requestZoomSourceID = nil
                selectedTitle = title
            }
        }
    }

    private static func zoomID(_ title: TrendingTitle) -> String { "trending:" + title.id }

    private struct LibraryMarksKey: Equatable {
        let titles: [String]
        let context: String
        let libraryRevision: Int
    }

    /// Looks every Trending title up in the saved library index, so the
    /// ones the profile already has can say so.
    private func markLibraryTitles() async {
        // Another profile's marks never show while this one's are read.
        let context = tmdb.contextKey
        if markedContext != context {
            markedContext = context
            libraryTitles = [:]
        }
        guard let found = await TrendingTitle.libraryContentIds(
            for: store.popularSeries + store.popularMovies + store.trendingSeries + store.trendingMovies
        ) else { return }
        libraryTitles = found
    }

    private func poster(_ title: TrendingTitle, width: CGFloat?, showsDate: Bool) -> some View {
        Button { open(title) } label: {
            TrendingPoster(
                title: title, width: width, showsDate: showsDate, isInLibrary: libraryTitles[title.id] != nil
            )
            .zoomTransitionSource(id: Self.zoomID(title), in: zoomNamespace)
        }
        .buttonStyle(.plain)
    }

    private var loadKey: String {
        "\(tmdb.contextKey):\(page.rawValue):\(page == .trending ? filters.filter.key : ""):\(today.key)"
    }

    private var showsLoadingDots: Bool {
        switch page {
        case .upcoming: return store.isLoadingUpcoming && days.isEmpty
        case .trending:
            guard store.isLoadingTrending else { return false }
            if store.hasNoTrendingTitles { return true }
            guard trendingDay == nil else { return false }
            switch trendingFilter {
            case .all: return false
            case .movies: return store.popularMovies.isEmpty && store.trendingMovies.isEmpty
            case .series: return store.popularSeries.isEmpty && store.trendingSeries.isEmpty
            }
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // With the Duo's tab bar in its side strip, the page tabs
                    // sit at the bottom, as on For You and Search.
                    if usesDuoSideTabBar {
                        Color.clear.frame(height: 0).id("top")
                    } else {
                        header
                            .id("top")
                    }
                    switch page {
                    case .upcoming: upcoming(proxy)
                    case .trending: trending
                    }
                }
                .frame(maxWidth: isPad ? 720 : .infinity, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
            .modifier(PagePullToRefresh(state: $refreshState))
            .reportsPageChromeScroll()
            .onDuo {
                $0.duoBottomPageTabs(isActive: usesDuoSideTabBar) {
                    header.padding(.horizontal, 16).padding(.top, 12)
                }
            }
            .sheet(isPresented: $showsMonth, onDismiss: {
                guard let day = monthPick else { return }
                monthPick = nil
                switch page {
                case .upcoming:
                    withAnimation { proxy.scrollTo(day, anchor: .top) }
                case .trending:
                    trendingDay = day
                    withAnimation { proxy.scrollTo("top", anchor: .top) }
                }
            }) {
                monthSheet
            }
            .onChange(of: showsMonth) { _, shown in
                if shown { router.tabSheetDidPresent() }
            }
        }
        .modifier(PageRefreshTask(state: $refreshState) {
            switch page {
            case .upcoming: await store.loadUpcoming(force: true)
            case .trending: await store.loadTrending(force: true)
            }
        })
        .overlay(alignment: .top) {
            if refreshState != .idle {
                RefreshStatusPill(state: refreshState)
            } else if showsLoadingDots {
                MobilePageLoadingDots()
            }
        }
        .animation(.easeInOut(duration: 0.18), value: refreshState != .idle)
        .modifier(MobileTopScrollEdgeModifier())
        .environment(chromeScrollState)
        .background(VividAppBackdrop())
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: loadKey) { refreshState = .idle }
        .tracksCalendarDay($today)
        .task(id: loadKey) {
            switch page {
            case .upcoming: await store.loadUpcoming()
            case .trending: await store.loadTrendingAfterFilterChange()
            }
        }
        // A lookup still running when Calendar goes opens nothing later.
        .onDisappear {
            openingTitle?.cancel()
            isOpeningTitle = false
        }
        // Again when the lists change, when the profile does, and when the
        // saved library index has been read or rebuilt.
        .task(id: LibraryMarksKey(
            titles: (store.popularSeries + store.popularMovies + store.trendingSeries + store.trendingMovies).map(\.id),
            context: tmdb.contextKey,
            libraryRevision: StudiosNetworksStore.shared.movieLookupRevision
        )) {
            await markLibraryTitles()
        }
        .sheet(item: $selectedTitle, onDismiss: {
            guard let action = titleAction else { return }
            titleAction = nil
            switch action {
            case .openInLibrary(let contentId):
                router.navigate(to: .itemDetail(contentId: contentId))
            case .request(let mediaType, let tmdbId):
                router.navigate(to: .requestDetail(mediaType: mediaType, tmdbId: tmdbId))
            }
        }) { title in
            TrendingTitleSheet(title: title) { action in
                titleAction = action
                selectedTitle = nil
            }
        }
        .onChange(of: selectedTitle != nil) { _, shown in
            if shown { router.tabSheetDidPresent() }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(Page.allCases, id: \.self) { item in
                    Button { page = item; chromeScrollState.reset() } label: {
                        Text(item.title).vividFont(size: 14, weight: .semibold).lineLimit(1)
                            .frame(maxWidth: .infinity).padding(.vertical, PhoneDuo.isDuo ? 0 : 12)
                            .frame(height: PhoneDuo.isDuo ? PhoneDuo.pageTabSegmentHeight : nil)
                            .foregroundStyle(page == item ? Color.black : .white)
                            .background(page == item ? Color.white : .clear, in: Capsule())
                            // The whole segment takes the tap, not only its title.
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(page == item ? .isSelected : [])
                }
            }
            .padding(5)
            // A tap in the gaps stops here. On the Duo the tabs float over
            // the list, and it would otherwise open the title behind them.
            .contentShape(Capsule())
            .vividGlass(in: Capsule())
            .frame(maxWidth: isPad ? 520 : .infinity)
            .frame(maxWidth: duoTabBarLength)
            Button {
                showsMonth = true
            } label: {
                Image(systemName: "calendar")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 50, height: 50)
                    .vividGlass(in: Circle())
            }
            .accessibilityLabel("Month")
            .accessibilityHint(page == .upcoming ? "Shows the months ahead, to jump to a day" : "Shows the months ahead, to see what's coming out on a day")
        }
        .onDuo {
            $0.frame(maxWidth: PhoneDuo.pageTabsMaxWidth(hSize))
                .frame(maxWidth: .infinity)
        }
        // iPad caps the tabs' width, so centre them in the page column as
        // For You does.
        .frame(maxWidth: isPad ? .infinity : nil)
    }

    /// Upcoming's month marks days with new episodes; Trending's marks
    /// release days for the titles its filter shows.
    private var monthSheet: some View {
        let isUpcoming = page == .upcoming
        return CalendarMonthSheet(
            markedDays: Set(isUpcoming ? store.upcoming.map(\.day) : trendingTitles.map(\.day)),
            windowDays: isUpcoming ? CalendarStore.upcomingDays : CalendarStore.trendingDays,
            caption: isUpcoming
                ? "Dots mark days with new episodes. Tap one to jump to it."
                : "Dots mark days with releases. Tap one to see what's coming out.",
            markedValue: isUpcoming ? "New episodes" : "Releases",
            unmarkedValue: isUpcoming ? "Nothing airing" : "Nothing coming out"
        ) { day in
            monthPick = day
            showsMonth = false
        }
    }

    // MARK: Upcoming

    private var days: [(day: Date, episodes: [UpcomingEpisode])] { store.upcomingByDay }

    @ViewBuilder
    private func upcoming(_ proxy: ScrollViewProxy) -> some View {
        let days = days
        weekStrip(days: Set(days.map(\.day)), proxy: proxy)
        if days.isEmpty {
            if store.isLoadingUpcoming {
                Color.clear.frame(height: 240)
            } else if store.upcomingFailed {
                EmptyStateView(icon: "wifi.exclamationmark", title: "Couldn't load your calendar", subtitle: "Pull down to try again.")
                    .frame(minHeight: 320)
            } else {
                EmptyStateView(
                    icon: "calendar",
                    title: "Nothing airing soon",
                    subtitle: "New episodes of shows in your Continue Watching and Watchlist appear here."
                )
                .frame(minHeight: 320)
            }
        } else {
            ForEach(days, id: \.day) { entry in
                VStack(alignment: .leading, spacing: 10) {
                    Text(dayTitle(entry.day))
                        .vividFont(size: 12, weight: .semibold)
                        .tracking(1)
                        .foregroundStyle(Color.vividSecondaryText)
                        .padding(.top, 4)
                    ForEach(entry.episodes) { episode in
                        Button { router.navigate(to: .itemDetail(contentId: episode.seriesContentId)) } label: {
                            UpcomingEpisodeRow(episode: episode)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .id(entry.day)
            }
            // TVmaze's licence asks for credit with a link back.
            Text("Air times from [TVmaze](https://www.tvmaze.com), shown in your time zone.")
                .vividFont(.small)
                .foregroundStyle(Color.vividSecondaryText)
                .tint(Color.vividOnSurface)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
        }
    }

    /// Two weeks from today. Days with an episode have a dot and scroll the
    /// list to that day.
    private func weekStrip(days: Set<Date>, proxy: ScrollViewProxy) -> some View {
        let today = Calendar.current.startOfDay(for: Date())
        let dates = CalendarMonthGrid.days(14, from: today)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(dates, id: \.self) { date in
                    let hasEpisodes = days.contains(date)
                    Button {
                        guard hasEpisodes else { return }
                        withAnimation { proxy.scrollTo(date, anchor: .top) }
                    } label: {
                        VStack(spacing: 4) {
                            Text(date.formatted(.dateTime.weekday(.abbreviated)))
                                .vividFont(size: 12)
                                .foregroundStyle(Color.vividSecondaryText)
                            Text(date.formatted(.dateTime.day()))
                                .font(.system(size: 17, weight: date == today ? .semibold : .regular))
                                .foregroundStyle(date == today ? Color.black : (hasEpisodes ? .white : Color.vividSecondaryText))
                                .frame(width: 34, height: 34)
                                .background(date == today ? Color.white : .clear, in: Circle())
                            Circle()
                                .fill(hasEpisodes ? Color.vividAccent : .clear)
                                .frame(width: 5, height: 5)
                        }
                        .containerRelativeFrame(.horizontal, count: 7, spacing: 0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .accessibilityValue(hasEpisodes ? "New episodes" : "Nothing airing")
                }
            }
        }
        .scrollTargetBehavior(.paging)
    }

    /// "Today · Thursday 23 October", in the device's language and order.
    private func dayTitle(_ day: Date) -> String {
        let date = day.formatted(.dateTime.weekday(.wide).day().month(.wide))
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return String(localized: "Today · \(date)").uppercased() }
        if calendar.isDateInTomorrow(day) { return String(localized: "Tomorrow · \(date)").uppercased() }
        return date.uppercased()
    }

    // MARK: Trending

    enum TrendingEmptyState { case clearFilters, failed, empty }

    static func trendingEmptyState(
        for category: TrendingFilter, filter: CalendarTrendingFilter, seriesFailed: Bool, moviesFailed: Bool
    ) -> TrendingEmptyState {
        if category.failed(series: seriesFailed, movies: moviesFailed) { return .failed }
        return filter.isActive ? .clearFilters : .empty
    }

    @ViewBuilder
    private var trending: some View {
        let contentFilter = filters.filter
        // The Filter button drops its word before the choices are squeezed.
        ViewThatFits(in: .horizontal) {
            trendingRow(contentFilter, showsFilterTitle: true)
            trendingRow(contentFilter, showsFilterTitle: false)
        }
        if contentFilter.isActive {
            Text(verbatim: contentFilter.summary)
                .vividFont(.small)
                .foregroundStyle(Color.vividSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, -6)
        }
        if store.hasNoTrendingTitles {
            let state = Self.trendingEmptyState(for: trendingFilter, filter: contentFilter,
                                                seriesFailed: store.seriesFailed, moviesFailed: store.moviesFailed)
            if store.isLoadingTrending {
                Color.clear.frame(height: 240)
            } else if state == .clearFilters {
                EmptyStateView(icon: "line.3.horizontal.decrease", title: "No titles match these filters")
                    .action("Clear filters", systemImage: "xmark.circle") { filters.filter = CalendarTrendingFilter() }
                    .frame(minHeight: 320)
            } else {
                EmptyStateView(
                    icon: state == .failed ? "wifi.exclamationmark" : "sparkles",
                    title: state == .failed ? "Couldn't load what's coming" : "Nothing coming soon",
                    subtitle: state == .failed ? "Pull down to try again." : nil
                )
                .frame(minHeight: 320)
            }
        } else if let trendingDay {
            HStack {
                Text(dayTitle(trendingDay))
                    .vividFont(size: 12, weight: .semibold)
                    .tracking(1)
                    .foregroundStyle(Color.vividSecondaryText)
                Spacer()
                Button { self.trendingDay = nil } label: {
                    Text("Show all")
                        .vividFont(size: 13, weight: .semibold)
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .foregroundStyle(.white)
                        .background(Color.white.opacity(0.1), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            let titles = trendingTitles.filter { $0.day == trendingDay }
            if titles.isEmpty {
                EmptyStateView(icon: "calendar", title: "Nothing coming out that day", subtitle: "Choose another day or show all.")
                    .frame(minHeight: 320)
            } else {
                trendingGrid(titles)
            }
        } else {
            switch trendingFilter {
            case .all:
                // What's out already leads, then what's coming.
                trendingRail("Popular Series", titles: store.popularSeries, showsDates: false)
                trendingRail("Popular Movies", titles: store.popularMovies, showsDates: false)
                trendingRail("New series coming soon", titles: store.trendingSeries)
                trendingRail("Movies coming soon", titles: store.trendingMovies)
            case .movies:
                // One grid: the popular titles, then the ones coming.
                filteredTrending(TrendingTitle.mixed(store.popularMovies, store.trendingMovies), failed: store.moviesFailed)
            case .series:
                filteredTrending(TrendingTitle.mixed(store.popularSeries, store.trendingSeries), failed: store.seriesFailed)
            }
            Text("From TMDb, most popular first.")
                .vividFont(.small)
                .foregroundStyle(Color.vividSecondaryText)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
        }
    }

    /// All, Movies and Series, then the Filter button at the end.
    private func trendingRow(_ contentFilter: CalendarTrendingFilter, showsFilterTitle: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(TrendingFilter.allCases, id: \.self) { filter in
                Button { trendingFilter = filter } label: {
                    Text(filter.title)
                        .vividFont(size: 13, weight: .semibold)
                        .lineLimit(1)
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .foregroundStyle(trendingFilter == filter ? Color.black : .white)
                        .background(trendingFilter == filter ? Color.white : Color.white.opacity(0.1), in: Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityAddTraits(trendingFilter == filter ? .isSelected : [])
            }
            Spacer(minLength: 6)
            if filters.canFilter {
                contentFilterMenu(contentFilter, showsTitle: showsFilterTitle)
            }
        }
    }

    /// The Filter button: countries, genres and anime, for this profile.
    /// The badge counts the groups that are on.
    private func contentFilterMenu(_ filter: CalendarTrendingFilter, showsTitle: Bool) -> some View {
        Menu {
            CalendarTrendingFilterMenuContent(filter: Binding(
                get: { filters.filter },
                set: { filters.filter = $0 }
            ))
        } label: {
            contentFilterLabel(filter, showsTitle: showsTitle)
        }
        .accessibilityLabel(filter.isActive ? Text("Filter, \(filter.activeCount) on") : Text("Filter"))
        .accessibilityHint(Text("Choose filters"))
    }

    private func contentFilterLabel(_ filter: CalendarTrendingFilter, showsTitle: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease")
                .vividFont(size: 13, weight: .semibold)
            if showsTitle {
                Text("Filter")
                    .vividFont(size: 13, weight: .semibold)
                    .lineLimit(1)
            }
            if filter.isActive {
                Text("\(filter.activeCount)")
                    .vividFont(size: 11, weight: .bold, design: .monospaced)
                    .foregroundStyle(Color.vividBackground)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.vividOnSurface))
            }
        }
        .foregroundStyle(Color.vividOnSurface)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .vividGlass(in: .capsule)
        .fixedSize()
    }

    /// One filter's grid. Its list can be empty while the other has titles,
    /// or failed to load on its own.
    @ViewBuilder
    private func filteredTrending(_ titles: [TrendingTitle], failed: Bool) -> some View {
        if titles.isEmpty, store.isLoadingTrending {
            Color.clear.frame(height: 240)
        } else if titles.isEmpty, !failed, filters.filter.isActive {
            EmptyStateView(icon: "line.3.horizontal.decrease", title: "No titles match these filters")
                .action("Clear filters", systemImage: "xmark.circle") { filters.filter = CalendarTrendingFilter() }
                .frame(minHeight: 320)
        } else if titles.isEmpty {
            EmptyStateView(
                icon: failed ? "wifi.exclamationmark" : "sparkles",
                title: failed ? "Couldn't load what's coming" : "Nothing coming soon",
                subtitle: failed ? "Pull down to try again." : nil
            )
            .frame(minHeight: 320)
        } else {
            trendingGrid(titles)
        }
    }

    /// The titles the Trending filter shows.
    private var trendingTitles: [TrendingTitle] {
        switch trendingFilter {
        case .all: store.trendingSeries + store.trendingMovies
        case .movies: store.trendingMovies
        case .series: store.trendingSeries
        }
    }

    @ViewBuilder
    private func trendingRail(
        _ heading: LocalizedStringKey, titles: [TrendingTitle], showsDates: Bool = true
    ) -> some View {
        if !titles.isEmpty {
            Text(heading).vividFont(size: 17, weight: .semibold).foregroundStyle(.white)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(titles) { title in
                        poster(title, width: 110, showsDate: showsDates)
                    }
                }
            }
            .scrollClipDisabled()
        }
    }

    private func trendingGrid(_ titles: [TrendingTitle]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: isPad ? 5 : 3), spacing: 16) {
            ForEach(titles) { title in
                // Only a title still to come has a day badge.
                poster(title, width: nil, showsDate: title.day >= Calendar.current.startOfDay(for: Date()))
            }
        }
    }
}

// MARK: - Month view

/// The months a Calendar page covers, with a dot on each day that has
/// something on it. Picking one of those days hands it back.
private struct CalendarMonthSheet: View {
    let markedDays: Set<Date>
    /// How many days ahead the page looks, which sets the last month.
    let windowDays: Int
    let caption: LocalizedStringKey
    /// What VoiceOver says for a day with and without a dot.
    let markedValue: LocalizedStringKey
    let unmarkedValue: LocalizedStringKey
    let onPick: (Date) -> Void

    @State private var month = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
    @Environment(\.dismiss) private var dismiss

    private var calendar: Calendar { .current }
    private var today: Date { calendar.startOfDay(for: Date()) }
    private var firstMonth: Date { calendar.dateInterval(of: .month, for: today)?.start ?? today }
    /// The month the page's window ends in.
    private var lastMonth: Date { CalendarMonthGrid.lastMonth(windowDays: windowDays, today: today, calendar: calendar) }
    private var cells: [Date?] { CalendarMonthGrid.cells(for: month, calendar: calendar) }
    private var weekdaySymbols: [String] {
        CalendarMonthGrid.weekdaySymbols(calendar.veryShortStandaloneWeekdaySymbols, calendar: calendar)
    }

    var body: some View {
        NavigationStack {
            // The month and its arrows live in the bar, so a six-row month
            // scrolls under them instead of pushing into the close button.
            ScrollView {
                VStack(spacing: 14) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 4) {
                        ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                            Text(symbol)
                                .vividFont(size: 12)
                                .foregroundStyle(Color.vividSecondaryText)
                        }
                        ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                            if let day { dayCell(day) } else { Color.clear.frame(height: 42) }
                        }
                    }
                    Text(caption)
                        .vividFont(.small)
                        .foregroundStyle(Color.vividSecondaryText)
                        .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle(month.formatted(.dateTime.month(.wide).year()))
            .vividNavigationTitleDisplayMode(.inline)
            .toolbar {
                VividSheetCloseItem { dismiss() }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    monthButton("chevron.left", label: "Previous month", enabled: month > firstMonth, by: -1)
                    monthButton("chevron.right", label: "Next month", enabled: month < lastMonth, by: 1)
                }
            }
        }
        .vividGlassSheet()
    }

    private func monthButton(_ symbol: String, label: LocalizedStringKey, enabled: Bool, by offset: Int) -> some View {
        Button {
            if let next = calendar.date(byAdding: .month, value: offset, to: month) { month = next }
        } label: {
            Image(systemName: symbol)
        }
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    private func dayCell(_ day: Date) -> some View {
        let isToday = day == today
        let hasEpisodes = markedDays.contains(day)
        let isPast = day < today
        return Button {
            guard hasEpisodes else { return }
            onPick(day)
        } label: {
            VStack(spacing: 3) {
                Text(day.formatted(.dateTime.day()))
                    .font(.system(size: 16, weight: isToday || hasEpisodes ? .semibold : .regular))
                    .foregroundStyle(isToday ? Color.black : (hasEpisodes ? .white : Color.vividSecondaryText))
                    .frame(width: 34, height: 34)
                    .background(isToday ? Color.white : .clear, in: Circle())
                Circle()
                    .fill(hasEpisodes ? Color.vividAccent : .clear)
                    .frame(width: 5, height: 5)
            }
            .frame(maxWidth: .infinity, minHeight: 42)
            .opacity(isPast ? 0.35 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).day().month(.wide)))
        .accessibilityValue(hasEpisodes ? markedValue : unmarkedValue)
    }
}

// MARK: - Rows and posters

private struct UpcomingEpisodeRow: View {
    let episode: UpcomingEpisode

    private var episodeLine: String { episode.episodeLine(hidingName: PlayerSettings.shared.hidesEpisodeTitles) }

    var body: some View {
        HStack(spacing: 12) {
            poster
            VStack(alignment: .leading, spacing: 3) {
                Text(episode.seriesTitle)
                    .vividFont(size: 15, weight: .semibold)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if !episodeLine.isEmpty {
                    Text(episodeLine)
                        .vividFont(size: 13)
                        .foregroundStyle(Color.vividSecondaryText)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    if let airsAt = episode.airsAt {
                        CalendarChip(text: airsAt.formatted(date: .omitted, time: .shortened))
                    }
                    if episode.isPremiere {
                        CalendarChip(text: String(localized: "Premiere"), tint: .vividBrandOrange)
                    }
                    CalendarChip(text: episode.source.label)
                }
                .padding(.top, 3)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder
    private var poster: some View {
        ZStack {
            Color.vividSurfaceVariant
            if let url = episode.posterUrl, !url.isEmpty {
                AsyncImageView(url: url, thumbhash: episode.posterThumbhash, targetSize: CGSize(width: 48, height: 72), contentMode: .fill)
            } else {
                Image(systemName: "tv").foregroundStyle(Color.vividSecondaryText)
            }
        }
        .frame(width: 48, height: 72)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var accessibilityText: String {
        var parts = [episode.seriesTitle, episodeLine]
        if let airsAt = episode.airsAt { parts.append(airsAt.formatted(date: .omitted, time: .shortened)) }
        if episode.isPremiere { parts.append(String(localized: "Premiere")) }
        parts.append(episode.source.label)
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

private struct CalendarChip: View {
    let text: String
    var tint: Color? = nil

    var body: some View {
        Text(text)
            .vividFont(size: 11, weight: .medium)
            .lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(tint.map { $0.opacity(0.95) } ?? Color.white.opacity(0.8))
            .background((tint ?? .white).opacity(tint == nil ? 0.1 : 0.22), in: Capsule())
    }
}

private struct TrendingPoster: View {
    let title: TrendingTitle
    /// Nil fills a grid column.
    let width: CGFloat?
    /// The day badge. A title that's out already has none.
    var showsDate = true
    /// Shows the ribbon a request card has for a title in the library.
    var isInLibrary = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topLeading) {
                Color.vividSurfaceVariant
                if let url = title.posterURL {
                    AsyncImageView(url: url.absoluteString, targetSize: CGSize(width: width ?? 120, height: (width ?? 120) * 1.5), contentMode: .fill)
                }
                // The top corner holds the day, the In library ribbon, or
                // the day with the ribbon under it.
                VStack(alignment: .leading, spacing: 4) {
                    if showsDate {
                        Text(title.day.formatted(.dateTime.day().month(.abbreviated)).uppercased())
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Color.white, in: Capsule())
                    }
                    if isInLibrary {
                        RequestStatusRibbon(badge: .inLibrary)
                    }
                }
                .padding(6)
            }
            .aspectRatio(2 / 3, contentMode: .fit)
            .frame(width: width)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(title.title)
                .vividFont(size: 12, weight: .medium)
                .foregroundStyle(.white)
                .lineLimit(1)
            Text(title.kind.label)
                .vividFont(size: 11)
                .foregroundStyle(Color.vividSecondaryText)
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        let day = title.day.formatted(.dateTime.day().month(.wide))
        switch title.kind {
        case .movie: return String(localized: "\(title.title), movie, \(day)")
        case .series: return String(localized: "\(title.title), series, \(day)")
        }
    }
}

private extension TrendingTitle.Kind {
    /// "Movie" or "Series" under a Trending title.
    var label: String {
        switch self {
        case .movie: String(localized: "Movie")
        case .series: String(localized: "series.typeLabel", defaultValue: "Series", comment: "Media type label for a single series")
        }
    }
}

/// A Trending title's poster, date and overview. Most aren't out yet, so
/// they aren't in the library to open. One that is gets Open in Library, and
/// any other can be requested when the account has a request service; the
/// sheet closes first and the page then opens over Calendar.
private struct TrendingTitleSheet: View {
    let title: TrendingTitle
    let onAction: (TrendingTitleAction) -> Void
    @State private var actions: TrendingTitleActionModel
    @Environment(\.dismiss) private var dismiss

    init(title: TrendingTitle, onAction: @escaping (TrendingTitleAction) -> Void) {
        self.title = title
        self.onAction = onAction
        _actions = State(initialValue: TrendingTitleActionModel(title: title))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 16) {
                        ZStack {
                            Color.vividSurfaceVariant
                            if let url = title.posterURL {
                                AsyncImageView(url: url.absoluteString, targetSize: CGSize(width: 120, height: 180), contentMode: .fill)
                            }
                        }
                        .frame(width: 120, height: 180)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 6) {
                            Text(title.title).vividFont(size: 20, weight: .bold).foregroundStyle(.white)
                            Text(title.kind.label).foregroundStyle(Color.vividSecondaryText)
                            Text(title.kind == .movie ? "Out \(title.day.formatted(date: .long, time: .omitted))" : "Premieres \(title.day.formatted(date: .long, time: .omitted))")
                                .vividFont(size: 14, weight: .semibold)
                                .foregroundStyle(.white)
                        }
                    }
                    if let action = actions.action {
                        // The detail page's glass Play button, as the
                        // request page it leads to has.
                        PhonePrimaryPillButton(
                            icon: action.symbol,
                            title: action.title,
                            action: { onAction(action) },
                            fullWidth: true
                        )
                        .environment(\.phoneDetailUsesTVStyle, false)
                    }
                    if let overview = title.overview, !overview.isEmpty {
                        Text(overview).vividFont(size: 15).foregroundStyle(Color.vividOnSurface)
                    }
                    Text("From TMDb.").vividFont(.small).foregroundStyle(Color.vividSecondaryText)
                }
                .padding(20)
            }
            .toolbar { VividSheetCloseItem { dismiss() } }
        }
        .vividGlassSheet()
        .task { await actions.load() }
    }
}
#endif
