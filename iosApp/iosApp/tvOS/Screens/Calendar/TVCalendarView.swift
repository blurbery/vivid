#if os(tvOS)
import SwiftUI

/// The Apple TV Calendar root, laid out like For You: Upcoming and Trending
/// as sub-tabs, with the Calendar month button where For You keeps Filter and
/// A–Z. One scroll view holds both sub-tabs, so the tab row stays mounted and
/// keeps focus when the selection changes.
struct TVCalendarView: View {
    enum Page: String, CaseIterable {
        case upcoming = "Upcoming", trending = "Trending"

        var title: String {
            switch self {
            case .upcoming: String(localized: "Upcoming")
            case .trending: String(localized: "Trending")
            }
        }
    }

    @Binding var page: Page
    let focusRequest: Int
    let isTopMenuFocused: Bool
    let onTopMenuFocusRequest: () -> Void

    @State private var store = CalendarStore.shared
    @State private var tmdb = TVTMDbStore.shared
    @State private var filters = CalendarTrendingFilterStore.shared
    @State private var showsMonth = false
    @State private var monthPick: Date?
    /// Trending narrowed to one day from its month view.
    @State private var trendingDay: Date?
    @State private var trendingFilter: TrendingFilter = .all
    /// A Trending title with no page to open, shown in its sheet.
    private struct Fallback: Identifiable {
        let title: TrendingTitle
        let context: String
        var id: String { title.id }
    }
    @State private var selectedTitle: Fallback?
    @State private var readyRequest: Fallback?
    /// The library lookup for the Trending title that was last chosen.
    @State private var openingTitle: Task<Void, Never>?
    /// The Trending titles the profile's library has, by title ID, with
    /// each one's content ID there.
    @State private var libraryTitles: [String: String] = [:]
    /// The profile `libraryTitles` was read for.
    @State private var markedContext: String?
    @State private var lastAppliedFocusRequest = 0
    /// The day the lists were loaded for.
    @State private var today = CalendarDay()
    @FocusState private var focusedTab: Page?
    @FocusState private var monthFocused: Bool
    @Environment(AppRouter.self) private var router

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 40, alignment: .top), count: 3)

    private var allTrendingTitles: [TrendingTitle] {
        store.popularSeries + store.popularMovies + store.trendingSeries + store.trendingMovies
    }

    private struct LibraryMarksKey: Equatable {
        let titles: [String]
        let context: String
        let libraryRevision: Int
    }

    /// A Trending title opens its full page, as on iPhone and iPad: its
    /// library page when the profile has it, or its request page when the
    /// account can request. With neither, the sheet shows what TMDb says
    /// about it.
    private func open(_ title: TrendingTitle) {
        // A second press while the first is still opening its page is
        // dropped, so the page isn't pushed twice.
        guard page == .trending, openingTitle == nil else { return }
        let context = tmdb.contextKey
        openingTitle = Task {
            defer { if !Task.isCancelled { openingTitle = nil } }
            let actions = TrendingTitleActionModel(title: title)
            await actions.load()
            // A Silo account whose request check is still running may turn
            // out to have requests, so the sheet waits for its answer, for
            // a few seconds at most.
            var waits = 0
            while actions.action == nil, MediaRequestsSource.isPending, waits < 25, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                waits += 1
            }
            guard !Task.isCancelled, page == .trending, context == tmdb.contextKey else { return }
            switch actions.action {
            case .openInLibrary(let contentId):
                router.navigate(to: .itemDetail(contentId: contentId))
            case .request(let mediaType, let tmdbId):
                router.navigate(to: .requestDetail(mediaType: mediaType, tmdbId: tmdbId))
            case nil:
                selectedTitle = Fallback(title: title, context: context)
            }
        }
    }

    private func cancelLookup() {
        openingTitle?.cancel()
        openingTitle = nil
    }

    private func cancelOpening() {
        cancelLookup()
        readyRequest = nil
        selectedTitle = nil
    }

    private func openReadyRequest() {
        defer { readyRequest = nil }
        guard let readyRequest, page == .trending, readyRequest.context == tmdb.contextKey,
              MediaRequestsSource.isAvailable else { return }
        let title = readyRequest.title
        router.navigate(to: .requestDetail(mediaType: title.kind == .movie ? .movie : .series, tmdbId: title.tmdbId))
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
        guard let found = await TrendingTitle.libraryContentIds(for: allTrendingTitles) else { return }
        libraryTitles = found
    }

    private func poster(_ title: TrendingTitle, showsDate: Bool) -> some View {
        TVTrendingPoster(title: title, showsDate: showsDate, isInLibrary: libraryTitles[title.id] != nil) {
            open(title)
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 36) {
                    sectionTabs
                        .id("top")
                    switch page {
                    case .upcoming: upcoming
                    case .trending: trending
                    }
                }
                .padding(.bottom, 64)
            }
            .contentMargins(.top, 28, for: .scrollContent)
            .scrollClipDisabled()
            .modifier(TVPersonalScrollAppearance())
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
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, VividTheme.Skyline.barTopInset + 82)
        .tracksCalendarDay($today)
        .task(id: loadKey) {
            switch page {
            case .upcoming: await store.loadUpcoming()
            case .trending: await store.loadTrendingAfterFilterChange()
            }
        }
        .onChange(of: focusRequest) { applyFocusRequest() }
        .onAppear { applyFocusRequest() }
        .onChange(of: page) { _, _ in cancelOpening() }
        .onChange(of: tmdb.contextKey) { _, _ in cancelOpening() }
        .onDisappear(perform: cancelLookup)
        // Again when the lists change, when the profile does, and when the
        // saved library index has been read or rebuilt.
        .task(id: LibraryMarksKey(
            titles: allTrendingTitles.map(\.id),
            context: tmdb.contextKey,
            libraryRevision: StudiosNetworksStore.shared.movieLookupRevision
        )) {
            await markLibraryTitles()
        }
        .sheet(item: $selectedTitle, onDismiss: openReadyRequest) { fallback in
            TVTrendingTitleSheet(title: fallback.title)
                // A late status response or retry can complete the original
                // selection. Menu dismissal leaves no pending navigation.
                .onChange(of: MediaRequestsSource.isAvailable, initial: true) { _, available in
                    guard available, fallback.title.tmdbId > 0, selectedTitle?.id == fallback.id,
                          page == .trending, tmdb.contextKey == fallback.context else { return }
                    readyRequest = fallback
                    selectedTitle = nil
                }
        }
    }

    /// Another profile, page, filter or day loads the page again.
    private var loadKey: String {
        "\(tmdb.contextKey):\(page.rawValue):\(page == .trending ? filters.filter.key : ""):\(today.key)"
    }

    /// Each request lands once, on the current sub-tab. Coming back from a
    /// title leaves focus where the navigation stack restores it.
    private func applyFocusRequest() {
        guard focusRequest > 0, focusRequest != lastAppliedFocusRequest, !isTopMenuFocused else { return }
        lastAppliedFocusRequest = focusRequest
        focusedTab = page
    }

    // MARK: Tab row

    private var sectionTabs: some View {
        HStack(spacing: 14) {
            ForEach(Page.allCases, id: \.self) { tab in
                let focused = focusedTab == tab
                Button {
                    page = tab
                } label: {
                    Text(tab.title)
                        .font(.system(size: 26, weight: .semibold))
                        .padding(.horizontal, 22)
                        .frame(height: TVBrowseControlPillStyle.height)
                        .foregroundStyle(Color.white.opacity(focused || page == tab ? 1 : 0.65))
                        .background(TVBrowsePillBackground(isFocused: focused, isSelected: page == tab))
                }
                .buttonStyle(.vividFlat)
                .focusEffectDisabled()
                .focused($focusedTab, equals: tab)
                .accessibilityAddTraits(page == tab ? .isSelected : [])
            }
            Spacer(minLength: 0)
            Button { showsMonth = true } label: {
                Label("Calendar", systemImage: "calendar")
            }
            .buttonStyle(TVBrowseControlPillStyle())
            .focused($monthFocused)
            .accessibilityHint(page == .upcoming ? "Shows the months ahead, to jump to a day" : "Shows the months ahead, to see what's coming out on a day")
        }
        .padding(.horizontal, VividTheme.safePadding)
        // As on For You: Up and Down between the row and the content are
        // native, and only Up to the top menu is a boundary hand-up.
        .defaultFocus($focusedTab, page, priority: .userInitiated)
        .focusSection()
        .onMoveCommand { direction in
            if direction == .up {
                monthFocused = false; focusedTab = nil; onTopMenuFocusRequest()
            }
        }
    }

    // MARK: Upcoming

    private var days: [(day: Date, episodes: [UpcomingEpisode])] { store.upcomingByDay }

    @ViewBuilder
    private var upcoming: some View {
        let days = days
        if days.isEmpty {
            if store.isLoadingUpcoming {
                ProgressView().frame(maxWidth: .infinity, minHeight: 360)
            } else {
                EmptyStateView(
                    icon: store.upcomingFailed ? "wifi.exclamationmark" : "calendar",
                    title: Text(store.upcomingFailed ? "Couldn't load your calendar" : "Nothing airing soon"),
                    subtitle: Text(store.upcomingFailed ? "Try again in a moment." : "New episodes of shows in your Continue Watching and Watchlist appear here.")
                )
                .frame(maxWidth: .infinity, minHeight: 360)
                .focusable()
            }
        } else {
            ForEach(days, id: \.day) { entry in
                VStack(alignment: .leading, spacing: 20) {
                    Text(TVCalendarView.dayTitle(entry.day))
                        .font(.system(size: 22, weight: .semibold))
                        .tracking(2)
                        .foregroundStyle(Color.vividSecondaryText)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 40) {
                        ForEach(entry.episodes) { episode in
                            Button { router.navigate(to: .itemDetail(contentId: episode.seriesContentId)) } label: {
                                TVUpcomingEpisodeCard(episode: episode)
                            }
                            .buttonStyle(.card)
                            .tvAdaptiveFocusReport(episode.posterUrl)
                        }
                    }
                }
                .padding(.horizontal, VividTheme.safePadding)
                .id(entry.day)
            }
            Text("Air times from TVmaze, shown in your time zone.")
                .font(.system(size: 20))
                .foregroundStyle(Color.vividSecondaryText)
                .frame(maxWidth: .infinity)
        }
    }

    /// "Today · Thursday 23 October", in the device's language and order.
    static func dayTitle(_ day: Date) -> String {
        let date = day.formatted(.dateTime.weekday(.wide).day().month(.wide))
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return String(localized: "Today · \(date)").uppercased() }
        if calendar.isDateInTomorrow(day) { return String(localized: "Tomorrow · \(date)").uppercased() }
        return date.uppercased()
    }

    // MARK: Trending

    @ViewBuilder
    private var trending: some View {
        let contentFilter = filters.filter
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                ForEach(TrendingFilter.allCases, id: \.self) { filter in
                    Button { trendingFilter = filter } label: { Text(filter.title) }
                        .buttonStyle(TVBrowseControlPillStyle(active: trendingFilter == filter))
                        .accessibilityAddTraits(trendingFilter == filter ? .isSelected : [])
                }
                Spacer(minLength: 14)
                if filters.canFilter {
                    contentFilterMenu(contentFilter)
                }
            }
            if contentFilter.isActive {
                Text(verbatim: contentFilter.summary)
                    .font(.system(size: 22))
                    .foregroundStyle(Color.vividSecondaryText)
            }
        }
        // The row's full width is its focus section, so Up from any poster
        // below lands on a filter.
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, VividTheme.safePadding)
        .focusSection()
        if trendingDay == nil, store.hasNoTrendingTitles {
            let failed = trendingFilter.failed(series: store.seriesFailed, movies: store.moviesFailed)
            if store.isLoadingTrending {
                ProgressView().frame(maxWidth: .infinity, minHeight: 360)
            } else if contentFilter.isActive, !failed {
                filterEmptyState
            } else {
                EmptyStateView(
                    icon: failed ? "wifi.exclamationmark" : "sparkles",
                    title: Text(failed ? "Couldn't load what's coming" : "Nothing coming soon"),
                    subtitle: failed ? Text("Try again in a moment.") : nil
                )
                .frame(maxWidth: .infinity, minHeight: 360)
                .focusable()
            }
        } else if let trendingDay {
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    Text(TVCalendarView.dayTitle(trendingDay))
                        .font(.system(size: 22, weight: .semibold))
                        .tracking(2)
                        .foregroundStyle(Color.vividSecondaryText)
                    Spacer()
                    Button { self.trendingDay = nil } label: { Text("Show all") }
                        .buttonStyle(TVBrowseControlPillStyle())
                }
                let titles = trendingTitles.filter { $0.day == trendingDay }
                if titles.isEmpty {
                    EmptyStateView(
                        icon: "calendar",
                        title: Text("Nothing coming out that day"),
                        subtitle: Text("Choose another day or show all.")
                    )
                    .frame(maxWidth: .infinity, minHeight: 360)
                } else {
                    trendingGrid(titles)
                }
            }
            .padding(.horizontal, VividTheme.safePadding)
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
                .font(.system(size: 20))
                .foregroundStyle(Color.vividSecondaryText)
                .frame(maxWidth: .infinity)
        }
    }

    /// The Filter pill: countries, genres and anime, for this profile.
    private func contentFilterMenu(_ filter: CalendarTrendingFilter) -> some View {
        Menu {
            CalendarTrendingFilterMenuContent(filter: Binding(
                get: { filters.filter },
                set: { filters.filter = $0 }
            ))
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
        .accessibilityHint(Text("Choose filters"))
    }

    /// Every title is filtered out. Clear filters stays focusable, so the
    /// page never has nothing to land on.
    private var filterEmptyState: some View {
        VStack(spacing: 24) {
            EmptyStateView(icon: "line.3.horizontal.decrease", title: Text("No titles match these filters"))
            Button("Clear filters") { filters.filter = CalendarTrendingFilter() }
                .buttonStyle(TVBrowseControlPillStyle())
        }
        .frame(maxWidth: .infinity, minHeight: 360)
        .focusSection()
    }

    /// One filter's grid. Its list can be empty while the other has titles,
    /// or failed to load on its own.
    @ViewBuilder
    private func filteredTrending(_ titles: [TrendingTitle], failed: Bool) -> some View {
        if titles.isEmpty, store.isLoadingTrending {
            ProgressView().frame(maxWidth: .infinity, minHeight: 360)
        } else if titles.isEmpty, !failed, filters.filter.isActive {
            filterEmptyState
        } else if titles.isEmpty {
            EmptyStateView(
                icon: failed ? "wifi.exclamationmark" : "sparkles",
                title: Text(failed ? "Couldn't load what's coming" : "Nothing coming soon"),
                subtitle: failed ? Text("Try again in a moment.") : nil
            )
            .frame(maxWidth: .infinity, minHeight: 360)
        } else {
            trendingGrid(titles)
                .padding(.horizontal, VividTheme.safePadding)
        }
    }

    /// The coming titles the Trending filter shows.
    private var trendingTitles: [TrendingTitle] {
        switch trendingFilter {
        case .all: store.trendingSeries + store.trendingMovies
        case .movies: store.trendingMovies
        case .series: store.trendingSeries
        }
    }

    private func trendingGrid(_ titles: [TrendingTitle]) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 40, alignment: .top), count: VividTheme.Skyline.posterGridColumns),
            alignment: .leading, spacing: 48
        ) {
            ForEach(titles) { title in
                // Only a title still to come has a day badge.
                poster(title, showsDate: title.day >= Calendar.current.startOfDay(for: Date()))
            }
        }
    }

    @ViewBuilder
    private func trendingRail(
        _ heading: LocalizedStringKey, titles: [TrendingTitle], showsDates: Bool = true
    ) -> some View {
        if !titles.isEmpty {
            VStack(alignment: .leading, spacing: 20) {
                Text(heading)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, VividTheme.safePadding)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 40) {
                        ForEach(titles) { title in
                            poster(title, showsDate: showsDates)
                                .frame(width: VividTheme.Skyline.railPosterWidth)
                        }
                    }
                    .padding(.vertical, 24)
                }
                // The gutter is a scroll margin, so the rail scrolls far
                // enough to show it after the last poster.
                .contentMargins(.horizontal, VividTheme.safePadding, for: .scrollContent)
                .scrollClipDisabled()
            }
            .focusSection()
        }
    }

    // MARK: Month

    private var monthSheet: some View {
        let isUpcoming = page == .upcoming
        return TVCalendarMonthSheet(
            markedDays: Set(isUpcoming ? store.upcoming.map(\.day) : trendingTitles.map(\.day)),
            windowDays: isUpcoming ? CalendarStore.upcomingDays : CalendarStore.trendingDays,
            caption: isUpcoming
                ? "Dots mark days with new episodes. Choose one to jump to it."
                : "Dots mark days with releases. Choose one to see what's coming out.",
            markedValue: isUpcoming ? "New episodes" : "Releases"
        ) { day in
            monthPick = day
            showsMonth = false
        }
    }
}

// MARK: - Cards

private struct TVUpcomingEpisodeCard: View {
    let episode: UpcomingEpisode

    private var episodeLine: String { episode.episodeLine(hidingName: PlayerSettings.shared.hidesEpisodeTitles) }

    var body: some View {
        HStack(spacing: 22) {
            ZStack {
                Color.vividSurfaceVariant
                if let url = episode.posterUrl, !url.isEmpty {
                    AsyncImageView(url: url, thumbhash: episode.posterThumbhash, targetSize: CGSize(width: 110, height: 165), contentMode: .fill)
                } else {
                    Image(systemName: "tv").foregroundStyle(Color.vividSecondaryText)
                }
            }
            .frame(width: 110, height: 165)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                Text(episode.seriesTitle)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if !episodeLine.isEmpty {
                    Text(episodeLine)
                        .font(.system(size: 22))
                        .foregroundStyle(Color.vividSecondaryText)
                        .lineLimit(2)
                }
                HStack(spacing: 10) {
                    if let airsAt = episode.airsAt {
                        TVCalendarChip(text: airsAt.formatted(date: .omitted, time: .shortened))
                    }
                    if episode.isPremiere {
                        TVCalendarChip(text: String(localized: "Premiere"), tint: .vividBrandOrange)
                    }
                    TVCalendarChip(text: episode.source.label)
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([episode.seriesTitle, episodeLine, episode.airsAt.map { $0.formatted(date: .omitted, time: .shortened) } ?? "", episode.source.label]
            .filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

private struct TVCalendarChip: View {
    let text: String
    var tint: Color? = nil

    var body: some View {
        Text(text)
            .font(.system(size: 18, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .foregroundStyle(tint ?? Color.white.opacity(0.85))
            .background((tint ?? .white).opacity(tint == nil ? 0.12 : 0.24), in: Capsule())
    }
}

/// Only the artwork is the card, as on Home's rows: the system's focus lift
/// and platter follow the poster, and the captions sit below it.
private struct TVTrendingPoster: View {
    let title: TrendingTitle
    /// The day badge. A title that's out already has none.
    var showsDate = true
    /// Shows the ribbon a request card has for a title in the library.
    var isInLibrary = false
    let action: () -> Void

    var body: some View {
        // Room under the poster for the card's focus lift, so it never
        // covers the title.
        VStack(alignment: .leading, spacing: VividTheme.Skyline.posterCaptionGap) {
            Button(action: action) { artwork }
                .buttonStyle(.card)
                .accessibilityLabel(spokenLabel)
                .tvAdaptiveFocusReport(title.posterURL?.absoluteString)
            VStack(alignment: .leading, spacing: 4) {
                Text(title.title)
                    .font(.vividPosterTitle)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(title.kind == .movie ? String(localized: "Movie") : String(localized: "series.typeLabel", defaultValue: "Series", comment: "Media type label for a single series"))
                    .font(.vividPosterMetadata)
                    .foregroundStyle(Color.vividSecondaryText)
            }
        }
    }

    private var spokenLabel: String {
        let day = title.day.formatted(.dateTime.day().month(.wide))
        let label = title.kind == .movie
            ? String(localized: "\(title.title), movie, \(day)")
            : String(localized: "\(title.title), series, \(day)")
        return isInLibrary ? label + ", " + RequestBadge.inLibrary.label : label
    }

    private var artwork: some View {
            ZStack(alignment: .topLeading) {
                Color.vividSurfaceVariant
                if let url = title.posterURL {
                    AsyncImageView(url: url.absoluteString, targetSize: CGSize(width: VividTheme.Skyline.railPosterWidth, height: VividTheme.Skyline.railPosterWidth * 1.5), contentMode: .fill)
                }
                // The top corner holds the day, the In library ribbon, or
                // the day with the ribbon under it.
                VStack(alignment: .leading, spacing: 8) {
                    if showsDate {
                        Text(title.day.formatted(.dateTime.day().month(.abbreviated)).uppercased())
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Color.white, in: Capsule())
                    }
                    if isInLibrary {
                        RequestStatusRibbon(badge: .inLibrary)
                    }
                }
                .padding(10)
            }
            .aspectRatio(2 / 3, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// A Trending title's poster, date and overview, for a title with no page
/// to open: one the library doesn't have, on an account with no request
/// service. Menu closes it, and the text is its one focus target.
private struct TVTrendingTitleSheet: View {
    let title: TrendingTitle

    var body: some View {
        HStack(alignment: .top, spacing: 60) {
            ZStack {
                Color.vividSurfaceVariant
                if let url = title.posterURL {
                    AsyncImageView(url: url.absoluteString, targetSize: CGSize(width: 340, height: 510), contentMode: .fill)
                }
            }
            .frame(width: 340, height: 510)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            VStack(alignment: .leading, spacing: 16) {
                Text(title.title).font(.system(size: 52, weight: .bold)).foregroundStyle(.white)
                Text(title.kind == .movie ? String(localized: "Movie") : String(localized: "series.typeLabel", defaultValue: "Series", comment: "Media type label for a single series")).font(.system(size: 26)).foregroundStyle(Color.vividSecondaryText)
                Text(title.kind == .movie ? "Out \(title.day.formatted(date: .long, time: .omitted))" : "Premieres \(title.day.formatted(date: .long, time: .omitted))")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white)
                if let overview = title.overview, !overview.isEmpty {
                    Text(overview).font(.system(size: 26)).foregroundStyle(Color.vividOnSurface).padding(.top, 12)
                }
                Text("From TMDb.").font(.system(size: 20)).foregroundStyle(Color.vividSecondaryText)
            }
            .frame(maxWidth: 1000, alignment: .leading)
            .focusable()
        }
        .padding(80)
    }
}

// MARK: - Month view

/// The months a Calendar page covers, with a dot on each day that has
/// something on it. Days with a dot and the month arrows are the focus
/// targets; choosing a day hands it back.
private struct TVCalendarMonthSheet: View {
    let markedDays: Set<Date>
    let windowDays: Int
    let caption: LocalizedStringKey
    /// What VoiceOver says for a day with a dot.
    let markedValue: LocalizedStringKey
    let onPick: (Date) -> Void

    @State private var month = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()

    private var calendar: Calendar { .current }
    private var today: Date { calendar.startOfDay(for: Date()) }
    private var firstMonth: Date { calendar.dateInterval(of: .month, for: today)?.start ?? today }
    private var lastMonth: Date { CalendarMonthGrid.lastMonth(windowDays: windowDays, today: today, calendar: calendar) }
    private var cells: [Date?] { CalendarMonthGrid.cells(for: month, calendar: calendar) }
    private var weekdaySymbols: [String] {
        CalendarMonthGrid.weekdaySymbols(calendar.shortStandaloneWeekdaySymbols, calendar: calendar)
    }

    var body: some View {
        VStack(spacing: 28) {
            HStack(spacing: 40) {
                monthButton("chevron.left", label: "Previous month", enabled: month > firstMonth, by: -1)
                Text(month.formatted(.dateTime.month(.wide).year()))
                    .font(.system(size: 40, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(minWidth: 420)
                monthButton("chevron.right", label: "Next month", enabled: month < lastMonth, by: 1)
            }
            .focusSection()
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(110), spacing: 16), count: 7), spacing: 12) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol)
                        .font(.system(size: 22))
                        .foregroundStyle(Color.vividSecondaryText)
                }
                ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                    if let day { dayCell(day) } else { Color.clear.frame(height: 80) }
                }
            }
            .focusSection()
            Text(caption)
                .font(.system(size: 22))
                .foregroundStyle(Color.vividSecondaryText)
        }
        .padding(60)
    }

    private func monthButton(_ symbol: String, label: LocalizedStringKey, enabled: Bool, by offset: Int) -> some View {
        Button {
            if let next = calendar.date(byAdding: .month, value: offset, to: month) { month = next }
        } label: {
            Image(systemName: symbol)
        }
        .buttonStyle(TVBrowseControlPillStyle())
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func dayCell(_ day: Date) -> some View {
        let isToday = day == today
        let isMarked = markedDays.contains(day)
        let label = VStack(spacing: 6) {
            Text(day.formatted(.dateTime.day()))
                .font(.system(size: 30, weight: isToday || isMarked ? .semibold : .regular))
                .foregroundStyle(isMarked || isToday ? .white : Color.vividSecondaryText)
            Circle()
                .fill(isMarked ? Color.vividAccent : .clear)
                .frame(width: 8, height: 8)
        }
        .frame(width: 110, height: 80)
        .background(isToday ? Color.white.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .opacity(day < today ? 0.35 : 1)

        if isMarked {
            Button { onPick(day) } label: { label }
                .buttonStyle(.card)
                .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                .accessibilityValue(markedValue)
        } else {
            label
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).day().month(.wide)))
        }
    }

}
#endif
