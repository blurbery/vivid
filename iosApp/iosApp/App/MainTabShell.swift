#if os(iOS)
import SwiftUI
import UIKit

/// The signed-in shell on iPhone and iPad: one navigation stack under a
/// glass tab bar, with Search and Settings opening as pages over it.
struct MainTabView: View {
    @Bindable var router: AppRouter

    @AppStorage private var showsDownloadsTab: Bool
    @AppStorage private var showsCalendarTab: Bool
    @State private var tabBarScroll = MobileTabBarScrollState()
    @State private var showsSearchPage = false
    /// A search to run as the Search page opens, such as one asked for by a
    /// switch to another saved profile.
    @State private var seededSearch: AppRouter.SearchRequest?
    @State private var showsSettingsPage = false
    @State private var duoSideStrip: PhoneDuo.SideStrip?
    @State private var duoControlCorner: PhoneDuo.ControlCorner?
    @State private var usesPadSideBar = false
    /// The Duo's tab bar, in the side strip or the portrait corner, shows
    /// only Search and the current tab's symbol until that symbol is tapped,
    /// and minimises again once a tab, Search or Settings is picked.
    @State private var duoTabBarExpanded = false
    @State private var selectedID: MainTabDestinationID = .app(.home)
    @State private var librarySnapshot: MainTabLibrarySnapshot
    @State private var libraryRefreshes = 0
    /// Why the libraries couldn't load, while none have.
    @State private var libraryError: ErrorState?
    @Namespace private var zoomNamespace
    @Environment(\.scenePhase) private var scenePhase

    init(router: AppRouter) {
        self.router = router
        _showsDownloadsTab = AppStorage(wrappedValue: true, MobileProfilePreferenceKeys.key("vivid.mobile.showDownloadsTab"))
        _showsCalendarTab = AppStorage(wrappedValue: true, MobileProfilePreferenceKeys.key("vivid.mobile.showCalendarTab"))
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
            .task(id: LibraryRefreshKey(authority: currentAuthority, activation: libraryRefreshes)) {
                await refreshLibraries(for: currentAuthority)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { libraryRefreshes += 1 }
            }
            .onReceive(NotificationCenter.default.publisher(for: .userLibrariesDidRefresh)) { notification in
                applyRefreshedLibraries(notification)
            }
            .onChange(of: router.requestedTab) {
                applyRequestedTab()
            }
            .onChange(of: router.requestedSearch, initial: true) {
                applyRequestedSearch()
            }
            .onChange(of: showsDownloadsTab) {
                keepSelectionVisible(resettingTabBar: true)
            }
            .onChange(of: showsCalendarTab) {
                keepSelectionVisible(resettingTabBar: true)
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
    }

    private var layeredShell: some View {
        GeometryReader { geometry in
            ZStack {
                tabLayout
                    .allowsHitTesting(!isPageShown)
                    .accessibilityHidden(isPageShown)

                if usesDuoCornerTabBar, router.path.isEmpty {
                    duoCornerTabBar
                        .allowsHitTesting(!isPageShown)
                        .accessibilityHidden(isPageShown)
                }

                if let duoSideStrip, router.path.isEmpty {
                    duoSideTabBar(duoSideStrip)
                        .allowsHitTesting(!isPageShown)
                        .accessibilityHidden(isPageShown)
                }

                if showsSearchPage {
                    MobileSearchPage(safeAreaInsets: geometry.safeAreaInsets, seededQuery: $seededSearch, onDismiss: dismissSearch)
                        .transition(.move(edge: .bottom))
                        .zIndex(10)
                }

                if showsSettingsPage {
                    MobileSettingsPage(router: router, safeAreaInsets: geometry.safeAreaInsets, onDismiss: dismissSettings)
                        .transition(.move(edge: .bottom))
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
            .onChange(of: PhoneDuo.isInnerScreen(geometry)) { _, isInnerScreen in
                guard PhoneDuo.isDuo else { return }
                // Folding moves the app between screens.
                PlayerOrientationCoordinator.shared.duoScreenDidChange(portraitPagePresented: isPageShown && !isInnerScreen)
            }
        }
        .readsDuoStatusArea()
        .ignoresSafeArea(.keyboard, edges: isPageShown ? [] : .bottom)
        .tint(Color.vividOnSurface)
    }

    private var tabLayout: some View {
        NavigationStack(path: $router.path) {
            rootPage(for: selectedDestination.id)
                .id(selectedID)
                .toolbar(.hidden, for: .tabBar)
                .safeAreaInset(edge: .bottom, spacing: duoSideStrip == nil ? 2 : 0) {
                    if router.path.isEmpty, duoSideStrip == nil, !usesDuoCornerTabBar, !usesPadSideBar {
                        bottomTabBar
                    } else if router.path.isEmpty, usesDuoCornerTabBar {
                        // The corner bar floats over the page. This keeps as
                        // much room under the content as the bar takes, so
                        // the last row scrolls clear of it.
                        Color.clear
                            .frame(height: max(0, Self.duoCornerBarClearance - PhoneDuo.windowBottomInset))
                            .allowsHitTesting(false)
                    }
                }
                .safeAreaInset(edge: .trailing, spacing: 2) {
                    if router.path.isEmpty, usesPadSideBar {
                        glassTabBar(isVertical: true)
                            .frame(maxHeight: .infinity)
                            .padding(.trailing, 16)
                    }
                }
                .navigationDestination(for: Route.self) { route in
                    pushedPage(for: route)
                        .duoStripBackButton()
                }
        }
        .environment(\.zoomNamespace, zoomNamespace)
        .environment(tabBarScroll)
        .onChange(of: selectedID) { tabBarScroll.reset() }
        .onChange(of: router.path.count) { tabBarScroll.reset() }
    }

    private var bottomTabBar: some View {
        let isHidden = tabBarScroll.isHidden
        return glassTabBar(isVertical: false)
            .padding(.horizontal, 16)
            .padding(.bottom, 0)
            .offset(y: isHidden ? 90 : 0)
            .opacity(isHidden ? 0 : 1)
            .allowsHitTesting(!isHidden)
            .accessibilityHidden(isHidden)
            .animation(.easeInOut(duration: 0.22), value: isHidden)
    }

    /// On the Duo the bar stands in the status bar strip, on the status
    /// icons' line, only as tall as its tabs. It ends as far above the bottom
    /// of the screen as the status icons' platter starts below the top.
    private func duoSideTabBar(_ strip: PhoneDuo.SideStrip) -> some View {
        let growth = DuoStatusArea.shared.growth
        let alignment: Alignment = strip.edge == .trailing ? .bottomTrailing : .bottomLeading
        let columnWidth: CGFloat = 2 * 36
        return glassTabBar(isVertical: true, isCompact: true, isCollapsed: !duoTabBarExpanded)
            .frame(width: columnWidth)
            .padding(.top, 150 + growth)
            .padding(.bottom, PhoneDuo.statusPlatterInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .ignoresSafeArea(.container, edges: .bottom)
            .offset(x: strip.edge == .trailing ? columnWidth : -columnWidth)
    }

    /// The inner screen in portrait has no side strip: the status platter
    /// lies across its top trailing corner. The tab bar lies across the
    /// bottom trailing corner, as far from the screen's edges as the
    /// platter is from its own.
    private var usesDuoCornerTabBar: Bool {
        PhoneDuo.isDuo && duoSideStrip == nil && duoControlCorner != nil
    }

    /// From the bottom of the screen to 8 points above the corner bar.
    private static let duoCornerBarClearance =
        PhoneDuo.ControlCorner.centreFromEdge + PhoneDuo.stripControlWidth / 2 + 8

    private var duoCornerTabBar: some View {
        let barHeight = PhoneDuo.stripControlWidth
        return glassTabBar(isVertical: false, isCompact: true, isCollapsed: !duoTabBarExpanded)
            .padding(.trailing, PhoneDuo.statusPlatterInset)
            .padding(.bottom, PhoneDuo.ControlCorner.centreFromEdge - barHeight / 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .ignoresSafeArea()
    }

    private func setDuoTabBarExpanded(_ expanded: Bool) {
        guard duoTabBarExpanded != expanded else { return }
        withAnimation(.easeInOut(duration: 0.25)) { duoTabBarExpanded = expanded }
    }

    private func glassTabBar(isVertical: Bool, isCompact: Bool = false, isCollapsed: Bool = false) -> some View {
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
                setDuoTabBarExpanded(false)
            },
            onSearch: presentSearch,
            onProfile: presentSettings,
            isVertical: isVertical,
            isCompact: isCompact,
            isCollapsed: isCollapsed,
            onExpand: { setDuoTabBarExpanded(true) }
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
                libraries: LibraryRowOrderStore.browsable(librarySnapshot.availableLibraries(for: currentAuthority)),
                librariesError: libraryError,
                onRetryLibraries: { libraryRefreshes += 1 }
            )
        case .app(.calendar):
            CalendarView()
        case .app(.downloads):
            DownloadsView()
        case .app:
            unknownPage
        }
    }

    @ViewBuilder
    private func pushedPage(for route: Route) -> some View {
        switch route {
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
        let orientation = PlayerOrientationCoordinator.shared
        orientation.setPortraitPagePresented(!orientation.rotatesBrowsing)
        showsSettingsPage = false
        setDuoTabBarExpanded(false)
        withAnimation(.easeInOut(duration: 0.34)) { showsSearchPage = true }
    }

    private func presentSettings() {
        let orientation = PlayerOrientationCoordinator.shared
        orientation.setPortraitPagePresented(!orientation.rotatesBrowsing)
        showsSearchPage = false
        setDuoTabBarExpanded(false)
        withAnimation(.easeInOut(duration: 0.34)) { showsSettingsPage = true }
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
        let insets = geometry.safeAreaInsets
        let windowWidth = geometry.size.width + insets.leading + insets.trailing
        let windowHeight = geometry.size.height + insets.top + insets.bottom
        usesPadSideBar = UIDevice.current.userInterfaceIdiom == .pad && windowWidth > windowHeight
        guard PhoneDuo.isDuo else { return }
        duoSideStrip = PhoneDuo.sideStrip(geometry)
        duoControlCorner = PhoneDuo.controlCorner(geometry)
    }

    // MARK: Libraries and selection

    private func refreshLibraries(for requested: MainTabLibraryAuthority?) async {
        let sameAccount = librarySnapshot.authority == requested
        let kept = sameAccount ? librarySnapshot.libraries : []
        librarySnapshot = MainTabLibrarySnapshot(authority: requested, libraries: kept)
        // Another server or profile's error never shows for this one.
        if !sameAccount { libraryError = nil }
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
        selectedID = resolvedRequestedMainTabDestination(tab, visibleDestinations: visibleDestinations)
        router.requestedTab = nil
    }

    /// Opens Search with the requested words, or runs them on the Search
    /// page already open.
    private func applyRequestedSearch() {
        guard let request = router.requestedSearch else { return }
        router.requestedSearch = nil
        seededSearch = request
        if !showsSearchPage { presentSearch() }
    }

    private func keepSelectionVisible(resettingTabBar: Bool = false) {
        selectedID = resolvedVisibleMainTabDestination(selectedID, visibleDestinations: visibleDestinations)
        if resettingTabBar { tabBarScroll.reset() }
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

/// The library fetch reruns when the authority changes and on every scene
/// activation.
private struct LibraryRefreshKey: Equatable {
    let authority: MainTabLibraryAuthority?
    let activation: Int
}

#endif
