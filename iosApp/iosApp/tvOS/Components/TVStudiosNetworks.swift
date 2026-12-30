#if os(tvOS)
import CollectionHStack
import SwiftUI

/// Logo tile shared by the Home row, the settings preview and the pick grid.
private struct TVStudioNetworkTile: View {
    let id: String
    let width: CGFloat
    @State private var store = StudiosNetworksStore.shared

    var body: some View {
        StudioNetworkLogo(brand: store.brand(id), url: store.results[id]?.logoURL, fallbackName: id)
            .frame(maxWidth: width * 0.62, maxHeight: width * 9 / 16 * 0.42 * (store.brand(id)?.logoHeightScale ?? 1))
            .frame(width: width, height: width * 9 / 16)
            .background(Color.white.opacity(0.06))
    }
}

// MARK: - Home row

/// Pinned under the Spotlight with no header. Six tiles span the hero's
/// width, and the row scrolls sideways to the rest, up to 20.
struct TVStudiosNetworksRow: View {
    /// Increments when the Spotlight hands focus down to this row.
    let enterRequest: Int
    /// Only when the row tops Home: Up returns to the top menu, as from
    /// the first Home row without a Spotlight.
    var onMoveUp: (() -> Void)? = nil
    let onFocused: () -> Void
    /// Called just before a tile opens its page, so Home can return focus here.
    let onOpen: () -> Void

    @State private var store = StudiosNetworksStore.shared
    @FocusState private var focusedTile: String?
    @Environment(\.tvHomeScrollDiagnostics) private var diagnostics
    @State private var lastTile: String?
    @Environment(AppRouter.self) private var router

    private static let spacing: CGFloat = 30
    /// The Spotlight card's inset on each side.
    private static let heroInset: CGFloat = 60

    static func tileWidth(screenWidth: CGFloat) -> CGFloat {
        let rowWidth = screenWidth - heroInset * 2
        let visible = CGFloat(StudiosNetworksStore.visibleTiles)
        return (rowWidth - spacing * (visible - 1)) / visible
    }

    var body: some View {
        if store.showsRow {
            GeometryReader { proxy in
                let tileWidth = Self.tileWidth(screenWidth: proxy.size.width)
                // Every tile is built up front, so focus can return to one
                // scrolled out of view and the focus engine scrolls to it.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Self.spacing) {
                        ForEach(store.picks, id: \.self) { id in
                            Button {
                                lastTile = id
                                onOpen()
                                router.navigate(to: .studioNetwork(brandId: id))
                            } label: {
                                TVStudioNetworkTile(id: id, width: tileWidth)
                                    .overlay { TVFocusRing() }
                            }
                            .buttonStyle(.card)
                            .focused($focusedTile, equals: id)
                            .accessibilityLabel(store.brand(id)?.name ?? id)
                            .addToLiveMenu({ LiveCandidate(brandID: id, name: store.brand(id)?.name ?? id) }) {
                                lastTile = id
                                onOpen()
                                router.navigate(to: .studioNetwork(brandId: id))
                            }
                        }
                    }
                }
                .contentMargins(.horizontal, Self.heroInset, for: .scrollContent)
                // Keeps the focused tile's lift from being cut off.
                .scrollClipDisabled()
                // Up and Down are native, like moving between other Home
                // rows. A manual claim here raced the focus engine on swipes
                // and pulled focus to the remembered Continue Watching card.
                .focusSection()
                .onMoveCommand { direction in
                    guard let onMoveUp, direction == .up, focusedTile != nil else { return }
                    onMoveUp()
                }
                .onChange(of: focusedTile) { _, tile in
                    guard let tile else { return }
                    diagnostics?.pinnedFocus(studios: true, card: store.picks.firstIndex(of: tile),
                                             count: store.picks.count)
                    lastTile = tile
                    onFocused()
                }
                .onChange(of: enterRequest) { _, _ in
                    focusedTile = lastTile.flatMap { store.picks.contains($0) ? $0 : nil } ?? store.picks.first
                }
            }
            .frame(height: Self.tileWidth(screenWidth: 1920) * 9 / 16)
        }
    }
}

// MARK: - Brand page

/// One studio's or network's page: its logo, its rails, then every matching
/// title in the library with a filter.
struct TVStudioNetworkPage: View {
    let brandId: String
    @State private var store = StudiosNetworksStore.shared
    @State private var homeCards = TVHomeCardPreferences.shared
    @State private var uiCustomization = UICustomizationPreferences.shared
    /// All in Your Library, read from the saved library when the page opens
    /// and again whenever the brand's list changes.
    @State private var all: [BrowseItem] = []

    var body: some View {
        // The store changes while other brands load or refresh. Only this
        // brand's rows reach the content, so those changes don't rebuild
        // every card on the page.
        let result = store.results[brandId] ?? StudioNetworkResult()
        TVStudioNetworkPageContent(
            brandId: brandId,
            brand: store.brand(brandId),
            logoURL: result.logoURL,
            rows: store.pageRows(for: brandId).map { TVStudioNetworkPageContent.Row(title: $0.title, items: $0.items) },
            all: all,
            railPosterSize: homeCards.presentation.posterSize,
            gridPosterSize: uiCustomization.cardPresentation.posterSize
        )
        .equatable()
        .task { await store.loadIfNeeded() }
        .task(id: store.libraryGridKey(for: brandId)) {
            let titles = await store.libraryTitles(for: brandId)
            if !Task.isCancelled { all = titles }
        }
    }
}

private struct TVStudioNetworkPageContent: View, Equatable {
    struct Row: Equatable {
        let title: String
        let items: [BrowseItem]
    }

    let brandId: String
    let brand: StudioNetworkBrand?
    let logoURL: URL?
    let rows: [Row]
    let all: [BrowseItem]
    let railPosterSize: CardPosterSize
    /// The grid's poster size, so the first row resizes with the rest of the
    /// grid when the setting changes.
    let gridPosterSize: CardPosterSize

    @Environment(AppRouter.self) private var router
    @EnvironmentObject private var overlayStore: OverlayPrefsStore
    /// Passed on to the rail's cards, which are hosted outside this view's
    /// environment, so a series poster can offer Add to Live.
    @Environment(\.liveIsOn) private var liveIsOn
    @State private var filter = StudioNetworkLibraryFilter()

    private static let inset: CGFloat = 80
    private static let columns = VividTheme.Skyline.posterGridColumns
    private static let columnSpacing: CGFloat = 40
    /// Matches TVCatalogGrid's row spacing.
    private static let gridRowSpacing: CGFloat = 60

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.brandId == rhs.brandId && lhs.brand == rhs.brand && lhs.logoURL == rhs.logoURL
            && lhs.rows == rhs.rows && lhs.all == rhs.all && lhs.railPosterSize == rhs.railPosterSize
            && lhs.gridPosterSize == rhs.gridPosterSize
    }

    var body: some View {
        // Read from the saved library's file, so once and not for each card.
        let readAt = StudiosNetworksStore.shared.libraryReadAt
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 48) {
                StudioNetworkLogo(brand: brand, url: logoURL, fallbackName: brandId)
                    .frame(maxWidth: 480, maxHeight: 150)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 110)
                    .padding(.bottom, 20)
                    .accessibilityElement()
                    .accessibilityLabel(brand?.name ?? brandId)
                    .accessibilityAddTraits(.isHeader)

                ForEach(rows, id: \.title) { row in
                    rail(title: row.title, items: row.items, readAt: readAt)
                }

                if !all.isEmpty {
                    let shown = filter.apply(to: all)
                    VStack(alignment: .leading, spacing: 24) {
                        libraryHeader
                        // The first row is built up front so Down from the
                        // filter always has somewhere to land. The rest is
                        // the For You and library grid, which builds rows as
                        // they near the screen and prefetches their artwork.
                        VStack(alignment: .leading, spacing: Self.gridRowSpacing) {
                            firstGridRow(Array(shown.prefix(Self.columns)), readAt: readAt)
                            if shown.count > Self.columns {
                                TVCatalogGrid(
                                    items: shown.dropFirst(Self.columns).map { item in
                                        var item = item
                                        item.userState = CardWatchedMarks.shared.state(of: item, readAt: readAt)
                                        return item
                                    },
                                    isLoading: false,
                                    hasMore: false,
                                    onItemTap: { router.navigate(to: .itemDetail(browseItem: $0)) },
                                    onNearEnd: { _ in },
                                    fixedColumnCount: Self.columns
                                )
                            }
                        }
                        .padding(.horizontal, Self.inset)
                    }
                }
            }
            .padding(.bottom, 80)
        }
        .frame(width: 1920, alignment: .leading)
        .vividBackground()
        // Theme Mode Adaptive carries on from Home, and this page's posters
        // drive its colour.
        .tvAdaptivePage()
        // Owns the 80pt inset itself, like the Home feed, instead of stacking
        // it on the system safe area.
        .ignoresSafeArea()
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 36, weight: .semibold))
            .padding(.leading, Self.inset)
            .accessibilityAddTraits(.isHeader)
    }

    /// The heading with the filter menu at the end of its row. A native menu
    /// owns presentation and returns focus to its button, like the library
    /// pills. The row is a focus section, so Down from any rail card lands
    /// on the filter and Down again reaches the grid.
    private var libraryHeader: some View {
        HStack(alignment: .center, spacing: 24) {
            Text("All in Your Library")
                .font(.system(size: 36, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Menu {
                StudioNetworkFilterMenuContent(filter: $filter, items: all)
            } label: {
                Label(filter.label, systemImage: "line.3.horizontal.decrease")
            }
            .menuStyle(.button)
            .buttonStyle(TVBrowseControlPillStyle(active: filter.isNarrowed))
            .font(.system(size: 24, weight: .medium))
            .accessibilityLabel(Text("Filter"))
            .accessibilityValue(filter.label)
        }
        .padding(.horizontal, Self.inset)
        .focusSection()
    }

    /// Uses the same collection row as Home, which keeps left and right
    /// movement smooth by reusing cells instead of building SwiftUI cards.
    private func rail(title: String, items: [BrowseItem], readAt: Date?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(title)
            CollectionHStack(uniqueElements: items, layout: .selfSizingSameSize(rows: 1)) { item in
                TVMediaCard(
                    title: item.title,
                    posterUrl: item.posterUrl ?? "",
                    posterThumbhash: item.posterThumbhash,
                    year: item.year,
                    userState: CardWatchedMarks.shared.state(of: item, readAt: readAt),
                    action: { router.navigate(to: .itemDetail(browseItem: item)) },
                    playAction: seriesPlay(item),
                    playsSeries: VividMediaType.isSeries(item.type),
                    // Same size as Home posters, like More Like This.
                    cardWidth: VividTheme.Skyline.densePosterCardWidth,
                    posterSize: railPosterSize,
                    reportsAdaptiveFocus: true,
                    contentId: item.contentId,
                    mediaType: item.type
                )
                .environmentObject(overlayStore)
                .environment(\.liveIsOn, liveIsOn)
            }
            .clipsToBounds(false)
            .insets(horizontal: Self.inset, vertical: 30)
            .itemSpacing(Self.columnSpacing)
            .scrollBehavior(.continuous)
            .focusSection()
        }
    }

    /// Series play from these rows as they do from the grid below them.
    private func seriesPlay(_ item: BrowseItem) -> (() -> Void)? {
        guard VividMediaType.isSeries(item.type) else { return nil }
        return {
            TVSeriesPosterPlay.shared.press(contentId: item.contentId, posterURL: item.posterUrl,
                                            backdropURL: item.backdropUrl, router: router) {
                router.navigate(to: .itemDetail(browseItem: item))
            }
        }
    }

    /// Laid out like a TVCatalogGrid row: `posterGridColumns` equal columns
    /// across the inset width, cards sized to fill them.
    private func firstGridRow(_ items: [BrowseItem], readAt: Date?) -> some View {
        let width = (1920 - Self.inset * 2 - Self.columnSpacing * CGFloat(Self.columns - 1)) / CGFloat(Self.columns)
            / gridPosterSize.scale
        return HStack(alignment: .top, spacing: Self.columnSpacing) {
            ForEach(items) { item in
                TVMediaCard(
                    title: item.title,
                    posterUrl: item.posterUrl ?? "",
                    posterThumbhash: item.posterThumbhash,
                    year: item.year,
                    userState: CardWatchedMarks.shared.state(of: item, readAt: readAt),
                    overlayData: OverlayData.from(item),
                    action: { router.navigate(to: .itemDetail(browseItem: item)) },
                    playAction: seriesPlay(item),
                    playsSeries: VividMediaType.isSeries(item.type),
                    cardWidth: width,
                    reportsAdaptiveFocus: true,
                    contentId: item.contentId,
                    mediaType: item.type
                )
                .frame(maxWidth: .infinity)
            }
            ForEach(items.count..<Self.columns, id: \.self) { _ in
                Color.clear.frame(maxWidth: .infinity).frame(height: 1)
            }
        }
        .frame(maxWidth: .infinity)
        .focusSection()
    }
}

// MARK: - Settings editor

/// The Home pickers share a wide column. Keep the native preview
/// strips and grids aligned with its edges as their tiles lift.
struct TVHomePickerPage<Content: View>: View {
    let title: LocalizedStringResource
    let note: String
    /// The page has no control yet, so its note takes focus: Back needs
    /// something in focus.
    var focusesNote = false
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                TVSettingsPageHeader(title: Text(title))
                TVSettingsFooter(note)
                    .focusable(focusesNote)
                    .focusEffectDisabled()
                    .padding(.bottom, 4)
                content
            }
            .frame(width: TVSettingsLayout.homePickerWidth, alignment: .leading)
            .padding(.bottom, 260)
        }
        .padding(.top, 150)
        .ignoresSafeArea()
        .environment(\.tvSettingsHasPane, false)
        .tvSettingsPageSurface()
    }
}

extension TVSettingsLayout {
    static let homePickerWidth: CGFloat = 1200
}

/// Chooses and orders the brands on the Home row.
struct TVStudiosNetworksSettingsView: View {
    @State private var store = StudiosNetworksStore.shared
    @State private var movingID: String?
    @State private var explainsMissingPicks = false
    @FocusState private var focus: Target?
    @Environment(\.dismiss) private var dismiss

    private enum Target: Hashable { case show, retry, slot(String), pick(String), reset }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var moveAnimation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.2) }
    private let previewSpacing: CGFloat = TVSettingsLayout.scaled(24)
    /// Room around the clipped preview strip for a focused tile's lift.
    private let previewGutter: CGFloat = TVSettingsLayout.scaled(24)
    private var previewTileWidth: CGFloat {
        let visible = CGFloat(StudiosNetworksStore.visibleTiles)
        return (TVSettingsLayout.homePickerWidth - previewSpacing * (visible - 1)) / visible
    }

    /// Only a list that has loaded or failed has something to choose.
    private var hasNoControls: Bool {
        switch store.status {
        case .idle, .loading, .needsAccount: true
        case .ready, .failed: false
        }
    }

    private var subtitle: String {
        switch store.status {
        case .needsAccount: String(localized: "Studios & Networks needs TMDb, which isn’t available.")
        case .loading, .idle: String(localized: "Matching your library with TMDb…")
        case .failed: String(localized: "Couldn’t load from TMDb or your server. Check your connection and try again.")
        case .ready where store.needsMorePicks:
            String(localized: "Choose \(store.missingPicks) more to finish, or turn off Show on Home.")
        case .ready: String(localized: "Pinned under the Spotlight on Home. \(store.picks.count) of \(StudiosNetworksStore.maxPicks) chosen.")
        }
    }

    var body: some View {
        TVHomePickerPage(title: "Studios & Networks", note: subtitle,
                         focusesNote: hasNoControls) {
            statusContent
        }
        .defaultFocus($focus, store.status == .failed ? .retry : .show)
        .task { await store.loadIfNeeded() }
        .onExitCommand {
            // Six are required while the row shows on Home, as on iPhone,
            // where Back is hidden until then. Menu says so instead of
            // doing nothing.
            if movingID != nil {
                movingID = nil
            } else if store.needsMorePicks {
                explainsMissingPicks = true
            } else {
                dismiss()
            }
        }
        .tvSystemAlert("Studios & Networks", isPresented: $explainsMissingPicks,
                       message: "Choose \(store.missingPicks) more to finish, or turn off Show on Home.",
                       buttons: [.cancel("OK")])
        .onAppear { store.beginEditing() }
        .onDisappear { store.endEditing() }
    }

    @ViewBuilder
    private var statusContent: some View {
        switch store.status {
        case .ready:
            readyContent
        case .loading, .idle:
            TVSettingsGroup {
                VStack(spacing: TVSettingsLayout.scaled(18)) {
                    ProgressView()
                    if let progress = store.progressText {
                        Text(progress).font(.tvSettings(26, weight: .semibold)).monospacedDigit()
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, TVSettingsLayout.scaled(28))
            }
            TVSettingsFooter(StudiosNetworksStore.firstLoadNotice)
        case .failed:
            TVSettingsGroup {
                Button { Task { await store.loadIfNeeded(retrying: true) } } label: {
                    TVSettingsRowLabel(title: "Try Again")
                }
                .buttonStyle(TVSettingsPaneRowStyle())
                .focused($focus, equals: .retry)
            }
        case .needsAccount:
            EmptyView()
        }
    }

    @ViewBuilder
    private var readyContent: some View {
        TVSettingsGroup {
            TVSettingsToggleRow(title: "Show on Home", isOn: store.isEnabled) {
                store.setEnabled(!store.isEnabled)
            }
            .focused($focus, equals: .show)
        }
        .disabled(movingID != nil)

        TVSettingsSectionHeader("PREVIEW", topInset: 19)
        preview
        TVSettingsFooter(movingID == nil
            ? "Press and hold a tile to rearrange. Changes save automatically."
            : "Move left or right, then press centre to drop. Press Play/Pause to remove.")

        pickSection(title: "NETWORKS", kind: .network)
        pickSection(title: "STUDIOS", kind: .studio)

        TVSettingsGroup {
            Button { store.resetToAutomatic() } label: { TVSettingsRowLabel(title: "Reset to Automatic") }
                .buttonStyle(TVSettingsPaneRowStyle())
                .focused($focus, equals: .reset)
        }
        .padding(.top, 20)
        .disabled(movingID != nil)
        TVSettingsFooter(TVSettingsScope.footer(
            String(localized: "Counts are titles in your library from each network or studio. Brands need at least \(StudiosNetworksStore.minimumCount)."),
            TVSettingsScope.synced))
    }

    // MARK: Preview with arrange mode

    /// Six tiles across, scrolling sideways to the rest. It stays clipped,
    /// so tiles scrolled to the left never cover the settings categories,
    /// with a gutter that keeps the strip where six fixed slots sat.
    private var preview: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: previewSpacing) {
                    // Keyed by brand so the picked-up tile keeps its identity,
                    // and its focus, as it moves between slots.
                    ForEach(store.picks, id: \.self) { id in
                        slot(id).id(id)
                    }
                    // Only shows what's still needed to reach six.
                    ForEach(store.picks.count..<max(store.picks.count, StudiosNetworksStore.minimumPicks), id: \.self) { _ in
                        emptySlot
                    }
                }
            }
            .contentMargins(previewGutter, for: .scrollContent)
            .padding(-previewGutter)
            .focusSection()
            .animation(moveAnimation, value: store.picks)
            // Moving a picked-up tile doesn't move focus, so the focus
            // engine won't scroll; keep the tile in view as it travels.
            .onChange(of: store.picks) { _, _ in
                guard let movingID else { return }
                withAnimation(moveAnimation) { proxy.scrollTo(movingID) }
            }
        }
    }

    private func tileFace(_ id: String) -> some View {
        TVStudioNetworkTile(id: id, width: previewTileWidth)
            .clipShape(RoundedRectangle(cornerRadius: TVSettingsLayout.scaled(12), style: .continuous))
    }

    @ViewBuilder
    private func slot(_ id: String) -> some View {
        let name = store.brand(id)?.name ?? id
        let isMoving = movingID == id
        // One button for both states. Swapping it for another view when the
        // tile is picked up tears down the focused view, and focus falls back
        // to the first control before the tile can move. The picked-up tile keeps the
        // normal card focus look and wobbles; centre places it.
        Button { if isMoving { movingID = nil } } label: {
            tileFace(id)
                .opacity(movingID != nil && !isMoving ? 0.8 : 1)
                .modifier(ProfileArrangeWobble(active: movingID != nil))
        }
        .buttonStyle(.card)
        .focused($focus, equals: .slot(id))
        .disabled(movingID != nil && !isMoving)
        .highPriorityGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in
            if movingID == nil { movingID = id }
        })
        .onMoveCommand { direction in
            guard isMoving else { return }
            switch direction {
            case .left: store.move(id, by: -1)
            case .right: store.move(id, by: 1)
            default: break
            }
        }
        .onPlayPauseCommand {
            guard isMoving else { return }
            store.toggle(id)
            movingID = nil
        }
        .accessibilityLabel(isMoving ? Text("Move \(name). Move left or right, then press centre to drop.") : Text(name))
        .accessibilityAction(named: "Rearrange") { movingID = id }
    }

    private var emptySlot: some View {
        RoundedRectangle(cornerRadius: TVSettingsLayout.scaled(12), style: .continuous)
            .strokeBorder(Color.white.opacity(0.25), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            .frame(width: previewTileWidth, height: previewTileWidth * 9 / 16)
            .overlay(Image(systemName: "plus").font(.tvSettings(28, weight: .semibold)).opacity(0.45))
            .accessibilityLabel("Empty slot")
    }

    // MARK: Pick grid

    private func pickSection(title: LocalizedStringKey, kind: StudioNetworkBrand.Kind) -> some View {
        let brands = StudiosNetworksStore.catalogue.filter { $0.kind == kind }
        let width = (TVSettingsLayout.homePickerWidth - TVSettingsLayout.scaled(24) * 3) / 4
        let rows = stride(from: 0, to: brands.count, by: 4).map { Array(brands[$0..<min($0 + 4, brands.count)]) }
        return VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(16)) {
            TVSettingsSectionHeader(title, topInset: 19)
            // Not lazy: tiles below the screen must exist for Down to land on
            // them, otherwise focus skipped a section and jumped to Reset.
            // Rows align at the top so a two-line name can't lift a tile.
            Grid(alignment: .topLeading, horizontalSpacing: TVSettingsLayout.scaled(24), verticalSpacing: TVSettingsLayout.scaled(36)) {
                ForEach(rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(rows[row]) { brand in
                            pickTile(brand, width: width)
                        }
                    }
                }
            }
            .focusSection()
            .disabled(movingID != nil)
        }
    }

    private func pickTile(_ brand: StudioNetworkBrand, width: CGFloat) -> some View {
        let picked = store.picks.contains(brand.id)
        let count = store.count(brand.id)
        let eligible = store.isEligible(brand.id)
        let unavailable = !eligible || (store.picks.count >= StudiosNetworksStore.maxPicks && !picked)
        var label = String(localized: "\(brand.name), \(count) titles")
        if picked { label = String(localized: "\(label), chosen") }
        if unavailable { label = String(localized: "\(label), unavailable") }
        return VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(10)) {
            // Unavailable tiles stay focusable but do nothing, so a section
            // with none available can still be reached and scrolled to.
            Button { if !unavailable { store.toggle(brand.id) } } label: {
                TVStudioNetworkTile(id: brand.id, width: width)
                    .overlay(alignment: .topTrailing) {
                        if picked { WatchedCheckPill().padding(TVSettingsLayout.scaled(10)) }
                    }
            }
            .buttonStyle(.card)
            .focused($focus, equals: .pick(brand.id))
            .opacity(unavailable ? 0.45 : 1)
            .accessibilityLabel(label)

            Text(brand.name).font(.tvSettings(22, weight: .semibold))
            Text(Self.countLabel(count, eligible: eligible))
                .font(.tvSettings(19))
                .opacity(0.6)
        }
    }

    /// How many library titles a brand has, worded as too few when it has
    /// fewer than it needs to be picked.
    static func countLabel(_ count: Int, eligible: Bool) -> String {
        if eligible { return String(localized: "\(count) titles") }
        return count == 0 ? String(localized: "None in your library") : String(localized: "Only \(count) titles")
    }
}
#endif
