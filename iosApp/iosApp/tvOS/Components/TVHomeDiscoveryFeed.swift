#if os(tvOS)
import SwiftUI
import Observation

/// The Apple TV Home feed: the Spotlight carousel, Studios & Networks, the
/// server's rows and (on Home) the Collections row. It remembers which card
/// each row last had focused, returns focus to whatever opened a detail page,
/// and gates row artwork to the rows near focus.
struct TVHomeDiscoveryFeed: View {
    let sections: [ResolvedSection]
    let slides: [TVHomeSpotlightSlide]
    let focusRequest: Int
    let detailReturnFocusRequest: Int
    let isTopMenuFocused: Bool
    let onTopMenuFocusRequest: (() -> Void)?
    let onItemTap: (String, SectionItem) -> Void
    var onRemoveFromContinueWatching: ((SectionItem) -> Void)? = nil
    var onSetWatched: ((SectionItem, Bool) async -> Bool)? = nil
    /// Home pins the Collections row below its rows; other feeds don't.
    var showsCollections = false
    /// Opens a Spotlight slide with the zoom source of its card.
    var onSpotlightTap: ((String, SectionItem, String) -> Void)? = nil

    @Environment(AppRouter.self) private var router
    @State private var homeCards = TVHomeCardPreferences.shared
    @State private var spotlightEnterRequest = 0
    @State private var rowFocusOwnership = TVHomeFocusOwnership()
    @State private var rowFocusMemory = TVHomeRowFocusMemory()
    @State private var spotlightAmbience = TVHomeSpotlightAmbience()
    @State private var rowArtworkWindow = TVHomeRowArtworkWindow()
    @State private var scrollDiagnostics = TVHomeScrollDiagnostics()
    @State private var firstRowFocusRequest = 0
    @State private var studiosNetworksEntry = TVHomeStudiosNetworksEntry()
    @State private var spotlightOpenedDetail = false
    @State private var studiosNetworksOpenedDetail = false
    @State private var collectionsFocusRequest = 0
    @State private var collectionsOpenedDetail = false
    @State private var appliedFocusRequest = 0

    private static let spotlightAnchor = "vivid.home.discovery.spotlight"
    /// Focus owner while Studios & Networks has focus. It isn't a Home
    /// section, so no section restores focus, and the top menu boundary
    /// knows focus has left the Spotlight.
    private static let studiosNetworksOwner = "vivid.home.studiosNetworks"
    /// Focus owner while the Collections row has focus, for the same reasons.
    static let collectionsOwner = "vivid.home.collections"

    var body: some View {
        let _ = scrollDiagnostics.event("feed.body")
        Group {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 30) {
                    if !slides.isEmpty {
                        TVHomeSpotlightCarousel(
                            ambience: spotlightAmbience,
                            slides: slides,
                            enterRequest: spotlightEnterRequest,
                            initialPosition: rowFocusMemory.spotlightPosition,
                            onPositionChange: {
                                rowFocusMemory.spotlightPosition = $0
                                spotlightAmbience.position = $0
                                if rowFocusMemory.spotlightFocused { reportSpotlightFocus(position: $0) }
                            },
                            onFocusChange: { focused in
                                rowFocusMemory.spotlightFocused = focused
                                if focused {
                                    // Runs again as focus lands, not once Home
                                    // has finished scrolling back up.
                                    spotlightAmbience.comeForward()
                                    reportSpotlightFocus(position: rowFocusMemory.spotlightPosition)
                                    rowFocusOwnership.rowID = nil
                                    rowArtworkWindow.focus(index: 0)
                                }
                            },
                            onEnterFirstRow: enterStudiosNetworks,
                            onSelect: { slide, position in
                                spotlightOpenedDetail = true
                                studiosNetworksOpenedDetail = false
                                collectionsOpenedDetail = false
                                rowFocusOwnership.rowID = nil
                                // An episode with a known series and season
                                // opens its series directly, as its Continue
                                // Watching card does.
                                let destination = TVSeriesDetailNavigationContextStore.destination(for: slide.item)
                                if let onSpotlightTap {
                                    let zoomSourceID = tvSpotlightZoomSourceID(position: position)
                                    // The card's logo goes a frame before the page
                                    // opens, so the flying copy never doubles it.
                                    TVSpotlightLogoFlight.shared.prepare(sourceID: zoomSourceID, slideID: slide.id)
                                    DispatchQueue.main.async {
                                        TVSpotlightLogoFlight.shared.open(sourceID: zoomSourceID, slideID: slide.id)
                                        onSpotlightTap(destination, slide.item, zoomSourceID)
                                    }
                                } else {
                                    onItemTap(destination, slide.item)
                                }
                            },
                            onPlay: play
                        )
                        .id(Self.spotlightAnchor)
                        // The rows start below the first screen, so the card
                        // has the same margin under it as beside it.
                        .padding(.bottom, 30)
                    }

                    // Shown with or without the Spotlight; without it, the row
                    // tops Home and takes focus first.
                    studiosNetworksRow

                    TVHomeRailGroup(sections: sections, pool: rowArtworkWindow.pool,
                                    presentation: homeCards.presentation) { index, section in
                        SectionRow(
                            section: section,
                            onOpen: {
                                spotlightOpenedDetail = false
                                studiosNetworksOpenedDetail = false
                                collectionsOpenedDetail = false
                            },
                            onItemTap: onItemTap,
                            onRemoveFromContinueWatching: onRemoveFromContinueWatching,
                            onSetWatched: onSetWatched,
                            showsHeadingIcon: false,
                            prefersDefaultFocusOnFirstItem: slides.isEmpty && index == 0 && !StudiosNetworksStore.shared.showsRow,
                            defaultFocusPriority: .userInitiated,
                            focusRequest: index == 0 ? firstRowFocusRequest : 0,
                            defaultFocusItemId: rowFocusMemory.items[section.id],
                            focusRequestItemId: rowFocusMemory.items[section.id],
                            detailReturnFocusRequest: spotlightOpenedDetail || studiosNetworksOpenedDetail || collectionsOpenedDetail
                                ? 0 : detailReturnFocusRequest,
                            onMoveUp: index == 0 && slides.isEmpty && !StudiosNetworksStore.shared.showsRow
                                ? { onTopMenuFocusRequest?() } : nil,
                            onItemFocus: { card in
                                let position = card.item == nil ? section.items.count
                                    : section.items.firstIndex { $0.contentId == card.id } ?? -1
                                scrollDiagnostics.focus(row: index, card: position)
                                rowArtworkWindow.focus(index: index)
                                rowFocusMemory.items[section.id] = card.id
                                if rowFocusOwnership.rowID != section.id { rowFocusOwnership.rowID = section.id }
                                if let item = card.item {
                                    TVAdaptiveAmbience.shared.focused(artwork: adaptiveArtwork(for: item, in: section))
                                }
                            },
                            cardWidth: VividTheme.Skyline.densePosterCardWidth,
                            homeRowIndex: index,
                            focusRestorationOwner: Binding(
                                get: { rowFocusOwnership.rowID == section.id },
                                set: { if $0 { rowFocusOwnership.rowID = section.id } }
                            ),
                            isSpotlightHandoffPending: { index == 0 && rowFocusMemory.spotlightFocused }
                        )
                        .modifier(TVHomeRowArtworkVisibility(index: index, window: rowArtworkWindow))
                        .modifier(TVHomeDiagnosticRow(diagnostics: scrollDiagnostics, index: index))
                    }

                    // Always last, below the server's rows and outside their limit.
                    if showsCollections, HomeCollectionsStore.shared.showsRow {
                        collectionsRow
                    }
                }
                .environment(\.tvHomeStableRows, true)
                .padding(.top, VividTheme.Skyline.barTopInset + (slides.isEmpty ? 86 : TVHomeSpotlightCarousel.topInset))
                .padding(.bottom, 80)
                // Part of the scrolling content, so it leaves with the
                // spotlight and has faded out by the first rows.
                .background(alignment: .top) {
                    if !slides.isEmpty {
                      ZStack(alignment: .top) {
                        TVHomeSpotlightGlow(
                            ambience: spotlightAmbience,
                            slides: slides,
                            initialPosition: rowFocusMemory.spotlightPosition
                        )
                        TVHomeSpotlightBlurBackdrop(
                            ambience: spotlightAmbience,
                            slides: slides,
                            initialPosition: rowFocusMemory.spotlightPosition
                        )
                        TVHomeSpotlightTunnel(ambience: spotlightAmbience)
                      }
                    }
                }
            }
            .modifier(TVHomeDiagnosticFeed(diagnostics: scrollDiagnostics))
            .modifier(TVTopMenuTucksOnScroll())
            // Home is two pages: the Spotlight, then the rows. The focus
            // engine picks its own short scroll to the first row; this
            // moves that scroll's resting place to the rows page, so the
            // engine carries the Spotlight off in its one move.
            .scrollTargetBehavior(TVHomeSpotlightPaging(rowsOffset: slides.isEmpty ? 0 : TVHomeSpotlightPaging.rowsOffset))
            // Home off its top and at rest means it has settled on the rows.
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 20
            } action: { _, scrolledDown in
                spotlightAmbience.scrolledDown = scrolledDown
                if !scrolledDown { spotlightAmbience.comeForward() }
            }
            .onScrollPhaseChange { (_: ScrollPhase, phase: ScrollPhase) in
                if phase == .idle {
                    spotlightAmbience.scrollSettled()
                    rowArtworkWindow.pool.updateVisibleRows()
                }
            }
            .onChange(of: focusRequest, initial: true) { _, request in
                guard request > appliedFocusRequest, !isTopMenuFocused else { return }
                appliedFocusRequest = request
                if slides.isEmpty { enterStudiosNetworks() }
                else { enterSpotlight() }
            }
            .onChange(of: detailReturnFocusRequest) { _, _ in
                if spotlightOpenedDetail { enterSpotlight() }
                else if studiosNetworksOpenedDetail { enterStudiosNetworks() }
                else if collectionsOpenedDetail { enterCollections() }
            }
            .onChange(of: slides.isEmpty) { _, empty in
                if empty && rowFocusMemory.spotlightFocused { enterStudiosNetworks() }
            }
            .onChange(of: isTopMenuFocused) { _, focused in
                if focused { rowFocusOwnership.rowID = nil }
            }
        }
        .background {
            TVHomeArtworkWarmupWorker(sections: sections, presentation: homeCards.presentation,
                focus: rowFocusOwnership, memory: rowFocusMemory, seriesBackdrops: showsCollections)
        }
        .background {
            TVHomeTopMenuBoundary(focus: rowFocusOwnership, hasSpotlight: !slides.isEmpty)
        }
        .environment(\.homeCardPresentation, homeCards.presentation)
        .environment(\.showsHomeSeriesBackdrops, showsCollections)
        .environment(\.tvHomeFocusOwnership, rowFocusOwnership)
        .environment(\.tvHomeScrollDiagnostics, scrollDiagnostics.enabled ? scrollDiagnostics : nil)
        .onChange(of: sections.map(\.id), initial: true) { _, ids in
            let owner = rowFocusOwnership.rowID
            let index = owner == Self.collectionsOwner ? ids.count : ids.firstIndex { $0 == owner }
            rowArtworkWindow.resize(to: ids.count, focusedIndex: index)
        }
        .onDisappear { rowArtworkWindow.stopPendingPreparation() }
        // Theme Mode Adaptive: start on the Spotlight's colour when nothing
        // has set one, even if focus is on the tab bar.
        .onAppear { seedAdaptiveSpotlight() }
        // A reload, or an episode's series background arriving after its
        // slide first appeared, changes the current slide's artwork in place.
        .onChange(of: currentSpotlightArtwork) {
            if rowFocusMemory.spotlightFocused { reportSpotlightFocus(position: rowFocusMemory.spotlightPosition) }
            else { seedAdaptiveSpotlight() }
        }
        // Loads Studios & Networks, and again once TMDb is available for the account.
        .task(id: TVTMDbStore.shared.isConfigured) { await StudiosNetworksStore.shared.loadIfNeeded() }
        .ignoresSafeArea()
    }

    /// Play/Pause on a slide starts what its poster in the slide's own row
    /// does. Home can hide that row, and then a part-watched title counts as
    /// one from Continue Watching.
    private func play(_ slide: TVHomeSpotlightSlide, open: @escaping () -> Void) {
        let item = slide.item
        let row = sections.first { $0.id == slide.rowID }
        SectionRow.play(item, prefersLastUsedVersion: row?.isContinueWatchingSection ?? ((item.positionSeconds ?? 0) > 0),
                        router: router, open: open)
    }

    /// Theme Mode Adaptive: the Spotlight's colour while it has focus.
    private func reportSpotlightFocus(position: Int) {
        guard !slides.isEmpty else { return }
        let slide = slides[((position % slides.count) + slides.count) % slides.count]
        TVAdaptiveAmbience.shared.focused(artwork: slide.content.backdropUrl ?? slide.content.fallbackArtworkUrl,
                                          source: .spotlight)
    }

    private func seedAdaptiveSpotlight() {
        TVAdaptiveAmbience.shared.seedSpotlight(artwork: currentSpotlightArtwork)
    }

    /// The artwork of the slide the carousel last reported, as the Spotlight
    /// Only backdrop works it out.
    private var currentSpotlightArtwork: String? {
        guard !slides.isEmpty else { return nil }
        let position = rowFocusMemory.spotlightPosition
        let slide = slides[((position % slides.count) + slides.count) % slides.count]
        return slide.content.backdropUrl ?? slide.content.fallbackArtworkUrl
    }

    /// The artwork a Home card shows, chosen as the artwork warm-up does:
    /// a landscape row's series backdrop or thumbnail, otherwise the poster.
    private func adaptiveArtwork(for item: SectionItem, in section: ResolvedSection) -> String? {
        let wide = section.tvHomeUsesLandscapeArtwork
        if wide && showsCollections && HomeSeriesBackdrops.applies(toSectionType: section.sectionType) {
            return HomeSeriesBackdrops.shared.art(for: item).url
        }
        return wide ? (item.backdropUrl.flatMap { $0.isEmpty ? nil : $0 } ?? item.posterUrl) : item.posterUrl
    }

    private func enterSpotlight() {
        guard !slides.isEmpty else { onTopMenuFocusRequest?(); return }
        // The spotlight is mounted eagerly. Let the focus engine perform its
        // own scroll instead of racing a separate ScrollViewReader animation.
        rowFocusOwnership.rowID = nil
        spotlightEnterRequest += 1
    }

    /// Pinned between the Spotlight and the first row when it has tiles.
    private var studiosNetworksRow: some View {
        TVHomeStudiosNetworksEntryRow(
            entry: studiosNetworksEntry,
            onMoveUp: slides.isEmpty ? { onTopMenuFocusRequest?() } : nil,
            onFocused: {
                rowArtworkWindow.focus(index: 0)
                rowFocusOwnership.rowID = Self.studiosNetworksOwner
            },
            onOpen: {
                spotlightOpenedDetail = false
                studiosNetworksOpenedDetail = true
                collectionsOpenedDetail = false
            }
        )
    }

    /// Pinned below the last row, with the same reserved height as a poster row.
    private var collectionsRow: some View {
        TVHomeCollectionsRow(
            enterRequest: collectionsFocusRequest,
            onFocused: {
                if rowFocusOwnership.rowID != Self.collectionsOwner { rowFocusOwnership.rowID = Self.collectionsOwner }
                rowArtworkWindow.focus(index: sections.count)
            },
            onOpen: {
                spotlightOpenedDetail = false
                studiosNetworksOpenedDetail = false
                collectionsOpenedDetail = true
            }
        )
        .frame(height: TVHomeRowGeometry.headingHeight
            + TVHomeRowGeometry.headingSpacing
            + TVHomeRowGeometry.stripHeight(
                layout: .poster,
                posterWidth: VividTheme.Skyline.densePosterCardWidth,
                presentation: homeCards.presentation
            ), alignment: .top)
        .modifier(TVHomeRowArtworkVisibility(index: sections.count, window: rowArtworkWindow))
    }

    /// Back from a collection's page, focus returns to the card that opened it.
    private func enterCollections() {
        guard HomeCollectionsStore.shared.showsRow else { enterFirstRow(); return }
        rowFocusOwnership.rowID = Self.collectionsOwner
        collectionsFocusRequest += 1
    }

    /// Spotlight Down lands on Studios & Networks when it's showing,
    /// otherwise on the first row as before.
    private func enterStudiosNetworks() {
        guard StudiosNetworksStore.shared.showsRow else { enterFirstRow(); return }
        rowFocusOwnership.rowID = Self.studiosNetworksOwner
        studiosNetworksEntry.request += 1
    }

    private func enterFirstRow() {
        guard let first = sections.first else { return }
        rowArtworkWindow.focus(index: 0)
        rowFocusOwnership.rowID = first.id
        firstRowFocusRequest += 1
    }
}

/// Stable identities keep the headings and row frames in native scroll order.
private struct TVHomeRailGroup<Row: View>: View {
    let sections: [ResolvedSection]
    let pool: TVHomeRailPool
    let presentation: CardPresentationPreference
    @ViewBuilder let row: (Int, ResolvedSection) -> Row

    var body: some View {
        VStack(alignment: .leading, spacing: TVHomeRowGeometry.rowSpacing) {
            ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                row(index, section)
                    .frame(height: height(section), alignment: .top)
            }
        }
        .environment(\.tvHomeRailPool, sections.count > TVHomeRailPool.standardLimit ? pool : nil)
    }

    private func height(_ section: ResolvedSection) -> CGFloat {
        TVHomeRowGeometry.headingHeight + TVHomeRowGeometry.headingSpacing
            + TVHomeRowGeometry.stripHeight(
                layout: section.tvHomeUsesLandscapeArtwork ? .thumbnail : .poster,
                posterWidth: VividTheme.Skyline.densePosterCardWidth,
                presentation: presentation, hasEpisodes: section.tvHomeHasEpisodes
            )
    }
}

/// Counts the Spotlight handing focus down to Studios & Networks. Only the
/// row's wrapper reads it, so the handover doesn't redraw the whole feed
/// (and the Spotlight with it) in the middle of the move.
@Observable
private final class TVHomeStudiosNetworksEntry {
    var request = 0
}

private struct TVHomeStudiosNetworksEntryRow: View {
    let entry: TVHomeStudiosNetworksEntry
    var onMoveUp: (() -> Void)? = nil
    let onFocused: () -> Void
    let onOpen: () -> Void

    var body: some View {
        TVStudiosNetworksRow(enterRequest: entry.request, onMoveUp: onMoveUp, onFocused: onFocused, onOpen: onOpen)
    }
}

/// Keep a real upward focus destination available while browsing the spotlight.
struct TVHomeTopMenuAvailabilityKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// True while Home has settled with nothing to show, so the top bar is the
/// only place focus can be.
struct TVHomeIsEmptyKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

private struct TVHomeTopMenuBoundary: View {
    let focus: TVHomeFocusOwnership
    let hasSpotlight: Bool

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .preference(key: TVHomeTopMenuAvailabilityKey.self,
                        value: hasSpotlight && focus.rowID == nil)
    }
}

/// Keep focus bookkeeping outside the feed's view dependencies. Only the
/// affected rows and artwork worker need to observe a change of row owner.
@Observable
final class TVHomeFocusOwnership {
    var rowID: String? {
        didSet {
            guard oldValue != rowID, let oldValue else { return }
            cancellations[oldValue]?()
        }
    }
    @ObservationIgnored private var cancellations: [String: () -> Void] = [:]

    func registerCancellation(for rowID: String, action: @escaping () -> Void) {
        cancellations[rowID] = action
    }

    func unregisterCancellation(for rowID: String) {
        cancellations.removeValue(forKey: rowID)
    }
}

private struct TVHomeFocusOwnershipKey: EnvironmentKey {
    static var defaultValue: TVHomeFocusOwnership? { nil }
}

private struct TVHomeScrollDiagnosticsKey: EnvironmentKey {
    static let defaultValue: TVHomeScrollDiagnostics? = nil
}

extension EnvironmentValues {
    @Entry var tvHomeRailPool: TVHomeRailPool? = nil

    var tvHomeFocusOwnership: TVHomeFocusOwnership? {
        get { self[TVHomeFocusOwnershipKey.self] }
        set { self[TVHomeFocusOwnershipKey.self] = newValue }
    }
    var tvHomeScrollDiagnostics: TVHomeScrollDiagnostics? {
        get { self[TVHomeScrollDiagnosticsKey.self] }
        set { self[TVHomeScrollDiagnosticsKey.self] = newValue }
    }
}

/// Rests Home's vertical scroll on the Spotlight or on the rows, never in
/// between. It only moves where a scroll will end; the scroll itself stays
/// the focus engine's.
private struct TVHomeSpotlightPaging: ScrollTargetBehavior {
    /// The offset that puts the first row just under the tab bar.
    static let rowsOffset: CGFloat = TVHomeSpotlightCarousel.pullTravel
    /// The engine's own target for the Spotlight card is at or near the
    /// top; its targets for the first row are far below this.
    static let spotlightReach: CGFloat = 150
    let rowsOffset: CGFloat

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let y = target.rect.minY
        guard y > 1, y < rowsOffset else { return }
        // Where the engine is heading says which page it wants: only a
        // scroll to show the whole Spotlight card ends near the top. Any
        // other target in between is for a row (arriving at the first row,
        // or moving along it), and those all rest on the rows page. Going
        // by direction instead sent a move along the first row back up to
        // the Spotlight.
        target.rect.origin.y = y < Self.spotlightReach ? 0 : rowsOffset
    }
}

/// Remember card selection without invalidating the entire feed for every
/// horizontal focus move. Each row already observes its own focused card.
final class TVHomeRowFocusMemory {
    var items: [String: String] = [:]
    var spotlightPosition = 0
    var spotlightFocused = false
}

#endif
