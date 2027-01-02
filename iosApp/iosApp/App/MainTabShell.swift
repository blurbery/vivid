#if os(iOS)
import SwiftUI
import UIKit

/// The signed-in shell on iPhone and iPad: one navigation stack under a
/// glass tab bar, with Search and Settings opening as pages over it.
struct MainTabView: View {
    @Bindable var router: AppRouter

    @AppStorage private var showsDownloadsTab: Bool
    @AppStorage private var showsCalendarTab: Bool
    @AppStorage private var showsLiveTab: Bool
    @State private var showsSearchPage = false
    /// A search to run as the Search page opens, such as one asked for by a
    /// switch to another saved profile.
    @State private var seededSearch: AppRouter.SearchRequest?
    @State private var showsSettingsPage = false
    @State private var duoSideStrip: PhoneDuo.SideStrip?
    @State private var duoControlCorner: PhoneDuo.ControlCorner?
    /// The tab bar, in the bottom corner or the Duo's side strip, shows only
    /// Search and the current tab's symbol until that symbol is tapped, and
    /// minimises again once a tab, Search or Settings is picked.
    @State private var tabBarExpanded = false
    /// This window's bottom safe area, for the home indicator, read while
    /// neither Search nor Settings is open, so it never includes a keyboard.
    @State private var windowBottomInset: CGFloat = 0
    @State private var selectedID: MainTabDestinationID = .app(.home)
    @State private var pageMemory = MainTabPageMemory()
    /// The profile chosen from the avatar's menu, while its PIN is entered.
    @State private var pinAccount: TVSavedAccount?
    @State private var librarySnapshot: MainTabLibrarySnapshot
    @State private var libraryRefreshes = 0
    /// Why the libraries couldn't load, while none have.
    @State private var libraryError: ErrorState?
    @Namespace private var zoomNamespace
    @State private var libraryForeground = ForegroundRefresh()
    @Environment(\.scenePhase) private var scenePhase

    init(router: AppRouter) {
        self.router = router
        _showsDownloadsTab = AppStorage(wrappedValue: true, MobileProfilePreferenceKeys.key("vivid.mobile.showDownloadsTab"))
        _showsCalendarTab = AppStorage(wrappedValue: true, MobileProfilePreferenceKeys.key("vivid.mobile.showCalendarTab"))
        _showsLiveTab = AppStorage(wrappedValue: false, MobileProfilePreferenceKeys.key("vivid.mobile.showLiveTab"))
        _librarySnapshot = State(initialValue: MainTabLibrarySnapshot.cachedForCurrentAuthority())
    }

    // MARK: Tabs

    private var currentAuthority: MainTabLibraryAuthority? {
        MainTabLibraryAuthority(
            serverId: ServerRegistry.shared.activeServerId,
            profileId: ServerRegistry.shared.activeProfileId
        )
    }

    private var visibleDestinations: [MainTabDestination] {
        var destinations = libraryMainTabDestinations(menuItems: UICustomizationPreferences.shared.resolvedPrimaryMenuItems())
        if showsLiveTab { destinations.append(.app(.live)) }
        if showsCalendarTab, !destinations.contains(where: { $0.id == .app(.calendar) }) {
            destinations.append(.app(.calendar))
        }
        if showsDownloadsTab, !destinations.contains(where: { $0.id == .app(.downloads) }) {
            destinations.append(.app(.downloads))
        }
        return destinations
    }

    private var selectedDestination: MainTabDestination {
        visibleDestinations.first { $0.id == selectedID } ?? .app(.home)
    }

    private var isPageShown: Bool { showsSearchPage || showsSettingsPage }

    // MARK: Body

    var body: some View {
        layeredShell
            .onAppear { router.handoffOverlayPresented = isPageShown }
            .task(id: LibraryRefreshKey(authority: currentAuthority, activation: libraryRefreshes)) {
                await refreshLibraries(for: currentAuthority)
            }
            .onChange(of: scenePhase, initial: true) { old, phase in
                // The authority task already loads libraries on appearance.
                let returned = libraryForeground.shouldRefresh(on: phase)
                guard old != phase else { return }
                // Libraries that failed to load try again on any return, such
                // as after turning Wi-Fi on in Control Centre.
                if returned || (phase == .active && libraryError != nil) { libraryRefreshes += 1 }
            }
            .onReceive(NotificationCenter.default.publisher(for: .userLibrariesDidRefresh)) { notification in
                applyRefreshedLibraries(notification)
            }
            .onChange(of: showsSearchPage, initial: true) {
                router.isSearchPageOpen = showsSearchPage
            }
            .onChange(of: router.requestedTab, initial: true) {
                applyRequestedTab()
            }
            .onChange(of: router.requestedSearch, initial: true) {
                applyRequestedSearch()
            }
            .onChange(of: router.requestsMyRequests, initial: true) {
                openRequestedMyRequests()
            }
            .onChange(of: router.requestedPage, initial: true) {
                openRequestedPage()
            }
            .onChange(of: showsDownloadsTab) {
                keepSelectionVisible()
            }
            .onChange(of: showsCalendarTab) {
                keepSelectionVisible()
            }
            .onChange(of: showsLiveTab) {
                LiveStore.tabChanged()
                keepSelectionVisible()
            }
            .onChange(of: UICustomizationPreferences.shared.primaryMenu) {
                keepSelectionVisible()
            }
            .onChange(of: librarySnapshot) {
                keepSelectionVisible()
            }
            .task {
                await startOnDownloadsIfOffline()
            }
            .modifier(PlayerPresentationModifier(router: router))
            .modifier(ItemDetailPresentationModifier(router: router, zoomNamespace: zoomNamespace))
            .environment(router)
            .environment(\.liveIsOn, showsLiveTab)
    }

    private var layeredShell: some View {
        GeometryReader { geometry in
            ZStack {
                tabLayout
                    .allowsHitTesting(!isPageShown)
                    .accessibilityHidden(isPageShown)

                if usesCornerTabBar, router.path.isEmpty {
                    cornerTabBar
                        .modifier(ShellBarVisibility(isHidden: router.isLiveFullScreen, isCovered: isPageShown))
                }

                if let duoSideStrip, router.path.isEmpty {
                    duoSideTabBar(duoSideStrip)
                        .modifier(ShellBarVisibility(isHidden: router.isLiveFullScreen, isCovered: isPageShown))
                }

                // Live's sidebar opens over the tab bar. It's nothing at all
                // until Live shows a playlist.
                LiveTouchSidebarLayer()
                    .modifier(ShellBarVisibility(isHidden: router.isLiveFullScreen, isCovered: isPageShown))

                if showsSearchPage {
                    MobileSearchPage(safeAreaInsets: geometry.safeAreaInsets, seededQuery: $seededSearch, onDismiss: dismissSearch)
                        .transition(.mobilePageSlide)
                        .zIndex(10)
                }

                if showsSettingsPage {
                    MobileSettingsPage(router: router, safeAreaInsets: geometry.safeAreaInsets, onDismiss: dismissSettings)
                        .transition(.mobilePageSlide)
                        .zIndex(10)
                }
            }
            .environment(\.usesDuoSideTabBar, duoSideStrip?.edge != nil)
            // Beside the side strip a page's tabs are as long as the open tab
            // bar. In portrait on the inner screen they keep their full width.
            .environment(\.duoTabBarLength, duoSideStrip != nil
                ? MobileGlassNavigationBar.compactLength(tabCount: visibleDestinations.count) : nil)
            .environment(\.duoSideStrip, duoSideStrip)
            .environment(\.duoControlCorner, duoControlCorner)
            .onChange(of: LayoutFrame(geometry), initial: true) {
                updateLayout(geometry)
            }
            .onChange(of: isPageShown) {
                updateLayout(geometry)
            }
            .onChange(of: PhoneDuo.isInnerScreen(geometry)) { _, isInnerScreen in
                guard PhoneDuo.isDuo else { return }
                // Folding moves the app between screens.
                PlayerOrientationCoordinator.shared.duoScreenDidChange(portraitPagePresented: isPageShown && !isInnerScreen)
            }
        }
        .readsDuoStatusArea()
        .ignoresSafeArea(.keyboard, edges: isPageShown ? [] : .bottom)
        .tint(Color.vividOnSurface)
        .sheet(item: $pinAccount) { account in
            SavedAccountPINEntry(account: account) { pinAccount = nil }
        }
        // The PIN pad covers the tabs as Settings does, so Live's preview
        // stops and no handoff opens under it.
        .onChange(of: pinAccount != nil) { router.handoffOverlayPresented = isPageShown || pinAccount != nil }
    }

    private var tabLayout: some View {
        NavigationStack(path: $router.path) {
            rootPage(for: selectedDestination.id)
                .id(selectedID)
                .toolbar(.hidden, for: .tabBar)
                .safeAreaInset(edge: .bottom, spacing: duoSideStrip == nil ? 2 : 0) {
                    if usesCornerTabBar {
                        // The corner bar floats over the page. This keeps as
                        // much room under the content as the bar takes, so
                        // the last row scrolls clear of it. It stays while a
                        // page is pushed: the root page is still on screen
                        // during the push and pop, and losing the room would
                        // resize it (Home's Spotlight, and every row below).
                        Color.clear
                            .frame(height: max(0, Self.cornerBarClearance - windowBottomInset))
                            .allowsHitTesting(false)
                    }
                }
                .navigationDestination(for: Route.self) { route in
                    pushedPage(for: route)
                        .duoStripBackButton()
                }
                // A signed-out profile chosen from the avatar's menu.
                .navigationDestination(for: PhoneSavedProfilesScreen.EditorTarget.self) { target in
                    PhoneSavedProfilesScreen.AccountEditor(accountID: target.accountID)
                        .duoStripBackButton()
                }
        }
        .environment(\.zoomNamespace, zoomNamespace)
        .onChange(of: router.requestsSearchPage) {
            guard router.requestsSearchPage else { return }
            router.requestsSearchPage = false
            if !isPageShown { presentSearch() }
        }
        // An open bar never waits behind a pushed page, a title's detail
        // page, the player, a tab's own sheet or another tab.
        .onChange(of: selectedID) { setTabBarExpanded(false) }
        .onChange(of: router.path.count) { setTabBarExpanded(false) }
        .onChange(of: router.isItemDetailPresentationActive) { titleOrPlayerDidChange() }
        .onChange(of: router.presentedPlayer != nil) { titleOrPlayerDidChange() }
        .onChange(of: router.tabSheetPresentations) { setTabBarExpanded(false) }
    }

    /// On the Duo the bar stands in the status bar strip, on the status
    /// icons' line, only as tall as its tabs. It ends as far above the bottom
    /// of the screen as the status icons' platter starts below the top.
    private func duoSideTabBar(_ strip: PhoneDuo.SideStrip) -> some View {
        let growth = DuoStatusArea.shared.growth
        let alignment: Alignment = strip.edge == .trailing ? .bottomTrailing : .bottomLeading
        let columnWidth: CGFloat = 2 * 36
        return glassTabBar(isVertical: true)
            .frame(width: columnWidth)
            .padding(.top, 150 + growth)
            .padding(.bottom, PhoneDuo.statusPlatterInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .ignoresSafeArea(.container, edges: .bottom)
            .offset(x: strip.edge == .trailing ? columnWidth : -columnWidth)
    }

    /// Without a side strip the tab bar lies across the bottom trailing
    /// corner: on iPhone and iPad, and on the Duo's inner screen in portrait,
    /// where the status platter lies across the top trailing corner and the
    /// bar is as far from the screen's edges as the platter is from its own.
    private var usesCornerTabBar: Bool {
        // The Duo's strip and corner are both unset until its first layout.
        PhoneDuo.isDuo ? duoSideStrip == nil && duoControlCorner != nil : true
    }

    /// From the bottom of the screen to 8 points above the corner bar.
    private static let cornerBarClearance =
        PhoneDuo.ControlCorner.centreFromEdge + PhoneDuo.stripControlWidth / 2 + 8

    private var cornerTabBar: some View {
        let barHeight = PhoneDuo.stripControlWidth
        return glassTabBar(isVertical: false)
            // The same margin at both ends, for a window too narrow for
            // the open bar.
            .padding(.horizontal, PhoneDuo.statusPlatterInset)
            .padding(.bottom, PhoneDuo.ControlCorner.centreFromEdge - barHeight / 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .ignoresSafeArea()
    }

    /// A title or video opened from outside, by a link or from Picture in
    /// Picture, can't show until the PIN pad is gone.
    private func titleOrPlayerDidChange() {
        setTabBarExpanded(false)
        pinAccount = nil
    }

    private func setTabBarExpanded(_ expanded: Bool) {
        guard tabBarExpanded != expanded else { return }
        withAnimation(.easeInOut(duration: 0.25)) { tabBarExpanded = expanded }
    }

    private func glassTabBar(isVertical: Bool) -> some View {
        let destinations = visibleDestinations
        return MobileGlassNavigationBar(
            items: destinations.map {
                MobileGlassNavigationBar.Item(id: Self.itemID($0.id), title: $0.title, icon: $0.icon, selectedIcon: $0.selectedIcon)
            },
            // The raw selection: a hidden selected tab highlights nothing.
            selectedID: Self.itemID(selectedID),
            onSelect: { itemID in
                if let destination = destinations.first(where: { Self.itemID($0.id) == itemID }) {
                    selectedID = destination.id
                }
                setTabBarExpanded(false)
            },
            onSearch: presentSearch,
            onProfile: presentSettings,
            onChooseAccount: { switchProfile(to: $0) },
            isVertical: isVertical,
            isCompact: true,
            isCollapsed: !tabBarExpanded,
            onExpand: { setTabBarExpanded(true) }
        )
    }

    private static func itemID(_ id: MainTabDestinationID) -> String {
        switch id {
        case .app(let tab): "app.\(tab.rawValue)"
        case .libraryCategory(let category): "category.\(category.rawValue)"
        }
    }

    // MARK: Pages

    @ViewBuilder
    private func rootPage(for id: MainTabDestinationID) -> some View {
        switch id {
        case .app(.home):
            HomeView()
        case .app(.libraries), .app(.recommendations), .libraryCategory:
            RecommendationsView(
                selection: $pageMemory.libraryList,
                filters: $pageMemory.libraryFilters,
                libraries: LibraryRowOrderStore.browsable(librarySnapshot.availableLibraries(for: currentAuthority)),
                librariesError: libraryError,
                onRetryLibraries: { libraryRefreshes += 1 }
            )
        case .app(.calendar):
            CalendarView(page: $pageMemory.calendarPage)
        case .app(.downloads):
            DownloadsView()
        case .app(.live):
            LivePage()
        case .app:
            unknownPage
        }
    }

    @ViewBuilder
    private func pushedPage(for route: Route) -> some View {
        switch route {
        case .movieChoice:
            MovieChoicePage()
        case .homeRow(let request):
            PhoneHomeRowPage(request: request)
        case .library(let libraryId, _):
            if let library = librarySnapshot.availableLibraries(for: currentAuthority).first(where: { $0.id == libraryId }) {
                PhoneLibraryPage(library: library)
            } else {
                unknownPage
            }
        case .libraryCollection(let libraryId, let collectionId, let title, let kind):
            LibraryCollectionDetailView(libraryId: libraryId, collectionId: collectionId, title: title, kind: kind)
        case .personDetail(let personId):
            PersonDetailView(personId: personId)
        case .studioNetwork(let brandId):
            PhoneStudioNetworkPage(brandId: brandId)
        case .requestDetail(let mediaType, let tmdbId):
            // Opened from a Calendar Trending title, out of its poster as
            // a library title opens from Home.
            RequestDetailView(mediaType: mediaType, tmdbId: tmdbId)
                .modifier(RequestPageZoom(sourceID: router.requestZoomSourceID, namespace: zoomNamespace))
        case .myRequests:
            // Opened from a request alert.
            MyRequestsView()
        case .player:
            // The player is a cover, not a page.
            EmptyView()
        case .offlineSeriesBrowse(let seriesId):
            OfflineSeriesBrowseView(seriesId: seriesId)
        case .offlineDownloadDetail(let downloadId):
            OfflineDownloadDetailView(downloadId: downloadId)
        default:
            unknownPage
        }
    }

    private var unknownPage: some View {
        EmptyStateView(icon: "questionmark.circle", title: "Unknown", subtitle: nil)
            .vividPageBackground()
    }

    private func presentSearch() {
        router.handoffOverlayPresented = true
        let orientation = PlayerOrientationCoordinator.shared
        orientation.setPortraitPagePresented(!orientation.rotatesBrowsing)
        showsSettingsPage = false
        setTabBarExpanded(false)
        withAnimation(.easeInOut(duration: 0.34)) { showsSearchPage = true }
    }

    private func presentSettings() {
        router.handoffOverlayPresented = true
        let orientation = PlayerOrientationCoordinator.shared
        orientation.setPortraitPagePresented(!orientation.rotatesBrowsing)
        showsSearchPage = false
        setTabBarExpanded(false)
        withAnimation(.easeInOut(duration: 0.34)) { showsSettingsPage = true }
    }

    /// The avatar's menu switches as Settings > Profiles does: a signed-out
    /// profile opens its page to sign in, one with a PIN asks for it, and the
    /// rest switch straight away.
    private func switchProfile(to account: TVSavedAccount) {
        let store = TVSavedAccountStore.shared
        setTabBarExpanded(false)
        guard !store.busy, !store.isCurrent(account) else { return }
        if store.needsLogin(account) {
            router.path.append(PhoneSavedProfilesScreen.EditorTarget(accountID: account.id))
        } else if store.hasPIN(account.id) {
            pinAccount = account
        } else {
            let router = router
            Task { await store.select(account, router: router) }
        }
    }

    private func dismissSearch() {
        withAnimation(.easeInOut(duration: 0.34), completionCriteria: .logicallyComplete) {
            showsSearchPage = false
        } completion: {
            pageDismissalDidFinish()
        }
    }

    private func dismissSettings() {
        withAnimation(.easeInOut(duration: 0.34), completionCriteria: .logicallyComplete) {
            showsSettingsPage = false
        } completion: {
            pageDismissalDidFinish()
        }
    }

    private func pageDismissalDidFinish() {
        router.handoffOverlayPresented = isPageShown || pinAccount != nil
        let orientation = PlayerOrientationCoordinator.shared
        orientation.setPortraitPagePresented(isPageShown && !orientation.rotatesBrowsing)
    }

    // MARK: Layout

    /// The window's size and safe areas, which decide where the bar goes.
    private struct LayoutFrame: Equatable {
        let size: CGSize
        let insets: EdgeInsets

        init(_ geometry: GeometryProxy) {
            size = geometry.size
            insets = geometry.safeAreaInsets
        }
    }

    private func updateLayout(_ geometry: GeometryProxy) {
        // While Search or Settings is open the shell makes room for the
        // keyboard, which would count as bottom safe area here.
        if !isPageShown, windowBottomInset != geometry.safeAreaInsets.bottom {
            windowBottomInset = geometry.safeAreaInsets.bottom
        }
        guard PhoneDuo.isDuo else { return }
        duoSideStrip = PhoneDuo.sideStrip(geometry)
        duoControlCorner = PhoneDuo.controlCorner(geometry)
    }

    // MARK: Libraries and selection

    private func refreshLibraries(for requested: MainTabLibraryAuthority?) async {
        let sameAccount = librarySnapshot.authority == requested
        let kept = sameAccount ? librarySnapshot.libraries : []
        librarySnapshot = MainTabLibrarySnapshot(authority: requested, libraries: kept)
        // Another server or profile's error never shows for this one, and
        // neither do the lists and filters chosen there.
        if !sameAccount {
            libraryError = nil
            pageMemory = MainTabPageMemory()
        }
        guard let requested else {
            libraryError = nil
            return
        }
        do {
            let response = try await StartupContentPrefetcher.fetchUserLibraries()
            guard !Task.isCancelled, requested == currentAuthority else { return }
            libraryError = nil
            librarySnapshot = MainTabLibrarySnapshot(authority: requested, libraries: response.libraries)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), requested == currentAuthority else { return }
            // Libraries already showing stay; only an empty row reports it.
            libraryError = kept.isEmpty ? ErrorState(error) : nil
        }
    }

    private func applyRefreshedLibraries(_ notification: Notification) {
        guard let response = notification.object as? LibrariesResponse, let authority = currentAuthority else { return }
        libraryError = nil
        librarySnapshot = MainTabLibrarySnapshot(authority: authority, libraries: response.libraries)
    }

    private func applyRequestedTab() {
        guard var tab = router.requestedTab else { return }
        // For You now lives in the Library tab.
        if tab == .recommendations { tab = .libraries }
        let destination = resolvedRequestedMainTabDestination(tab, visibleDestinations: visibleDestinations)
        // Downloads is asked for from outside the app, whatever is open. With
        // its tab hidden there is nothing to uncover. Live is asked for from
        // Search, which is over it, and which Siri can open over a pushed page.
        if destination == .app(.downloads) || destination == .app(.live) { uncoverTabs() }
        if destination == .app(.live), !router.path.isEmpty { router.popToRoot() }
        selectedID = destination
        router.requestedTab = nil
    }

    /// Closes what a link can find open over the tabs: titles, Search and
    /// Settings. Links wait for a player before they get here.
    private func uncoverTabs() {
        router.dismissTitles()
        pinAccount = nil
        if showsSearchPage { dismissSearch() }
        if showsSettingsPage { dismissSettings() }
    }

    /// Opens Search with the requested words, or runs them on the Search
    /// page already open.
    private func applyRequestedSearch() {
        guard let request = router.requestedSearch else { return }
        router.requestedSearch = nil
        // Search would open under the PIN pad.
        pinAccount = nil
        seededSearch = request
        if !showsSearchPage { presentSearch() }
    }

    private func openRequestedMyRequests() {
        guard router.requestsMyRequests else { return }
        router.requestsMyRequests = false
        uncoverTabs()
        router.navigate(to: .myRequests)
    }

    private func openRequestedPage() {
        guard let page = router.requestedPage else { return }
        router.requestedPage = nil
        uncoverTabs()
        router.navigate(to: page)
    }

    private func keepSelectionVisible() {
        selectedID = resolvedVisibleMainTabDestination(selectedID, visibleDestinations: visibleDestinations)
    }

    /// Offline at launch with something to watch: start on Downloads.
    private func startOnDownloadsIfOffline() async {
        let connection = ConnectionMonitor.shared
        await connection.waitForInitialPath()
        guard !connection.isDeviceOnline else { return }
        let downloads = DownloadManager.shared
        await downloads.activateScopeIfNeeded()
        guard downloads.downloadsEnabled, downloads.records.contains(where: \.isPlayableOffline),
              selectedID == .app(.home), router.requestedTab == nil else { return }
        selectedID = .app(.downloads)
    }
}

/// What was chosen on a tab's page, kept while another tab is open. Changing
/// tab rebuilds the page, so these are the choices and not the page itself.
/// Gone with the shell, which a profile or server switch rebuilds.
struct MainTabPageMemory {
    var libraryList: ForYouList = .watchlist
    var libraryFilters: [ForYouList: PersonalListFilter] = [:]
    var calendarPage: CalendarView.Page = .upcoming
}

/// Zooms a pushed request page out of the card that opened it, the
/// transition a detail page has. The card's ID is read once, as the page is
/// made, so a later tap elsewhere doesn't move the zoom.
private struct RequestPageZoom: ViewModifier {
    @State private var sourceID: String?
    let namespace: Namespace.ID

    init(sourceID: String?, namespace: Namespace.ID) {
        _sourceID = State(initialValue: sourceID)
        self.namespace = namespace
    }

    @Environment(AppRouter.self) private var router

    func body(content: Content) -> some View {
        Group {
            if let sourceID {
                content.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
            } else {
                content
            }
        }
        // Used once: the next request page, from a sheet or a list, doesn't
        // zoom out of this card.
        .onAppear { router.requestZoomSourceID = nil }
    }
}

/// A tab bar under Search or Settings can't be reached. One under Live's
/// full-screen player, which is part of its page, isn't seen either.
private struct ShellBarVisibility: ViewModifier {
    let isHidden: Bool
    let isCovered: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isHidden ? 0 : 1)
            .animation(.easeInOut(duration: 0.25), value: isHidden)
            .allowsHitTesting(!isCovered && !isHidden)
            .accessibilityHidden(isCovered || isHidden)
    }
}

/// The library fetch reruns when the authority changes and on every scene
/// activation.
private struct LibraryRefreshKey: Equatable {
    let authority: MainTabLibraryAuthority?
    let activation: Int
}

#endif
