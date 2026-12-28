#if os(tvOS)
import CollectionHStack
import Combine
import SwiftUI
import UIKit

/// The last slot can be an action. Keep it out of the media list used for
/// artwork, playback and choosing a neighbour after a removal.
struct TVHomeRowCard: Identifiable {
    static let seeAllID = "vivid.home.seeAll"
    let item: SectionItem?
    var id: String { item?.contentId ?? Self.seeAllID }
}

/// Both collections read the same slots without copying the row.
private struct CollectionRowCards: RandomAccessCollection {
    let items: [SectionItem]
    let showsSeeAll: Bool
    var startIndex: Int { 0 }
    var endIndex: Int { items.count + (showsSeeAll ? 1 : 0) }

    subscript(index: Int) -> TVHomeRowCard {
        TVHomeRowCard(item: index == items.count ? nil : items[index])
    }

    var ids: [String] {
        var result = items.map(\.contentId)
        if showsSeeAll { result.append(TVHomeRowCard.seeAllID) }
        return result
    }

    func index(for id: String?) -> Int? {
        guard let id else { return nil }
        if showsSeeAll, id == TVHomeRowCard.seeAllID { return items.count }
        return items.firstIndex { $0.contentId == id }
    }
}

/// A Home row on Apple TV. The long-feed trial uses fixed UIKit geometry.
/// The cards' own buttons own focus. Focus enters, returns from a
/// detail page and moves on from a removed card through explicit requests,
/// which only the row that owns restoration consumes.
///
/// `@preconcurrency` because `==` checks whether the action closures are set,
/// and they aren't Sendable, so it stays on the main actor, where SwiftUI
/// compares views.
struct VividCollectionMediaRow: View, @preconcurrency Equatable {
    let section: ResolvedSection
    let onSelect: (String) -> Void
    let onPlay: (SectionItem) -> Void
    let onSetWatched: (SectionItem, Bool) async -> Bool
    var onRemove: ((SectionItem) -> Void)?
    var onSeeAll: (() -> Void)?
    var onItemFocus: ((TVHomeRowCard) -> Void)?
    var onMoveUp: (() -> Void)?
    var focusRequest = 0
    var detailReturnFocusRequest = 0
    var rememberedItemID: String?
    var ownsReturnFocus: Binding<Bool>?
    var posterWidth = VividTheme.Skyline.densePosterCardWidth
    var rowIndex: Int? = nil
    var isSpotlightHandoffPending: (() -> Bool)? = nil

    /// Remembered IDs are consumed only by explicit entry and detail request
    /// tokens or section changes, all compared here. Comparing passive memory
    /// would refresh every visited row when Spotlight re-renders the feed.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.section == rhs.section
            && lhs.focusRequest == rhs.focusRequest
            && lhs.detailReturnFocusRequest == rhs.detailReturnFocusRequest
            && lhs.posterWidth == rhs.posterWidth
            && lhs.rowIndex == rhs.rowIndex
            && (lhs.onSeeAll == nil) == (rhs.onSeeAll == nil)
            && (lhs.onRemove == nil) == (rhs.onRemove == nil)
            && (lhs.onMoveUp == nil) == (rhs.onMoveUp == nil)
            && (lhs.onItemFocus == nil) == (rhs.onItemFocus == nil)
            && (lhs.ownsReturnFocus == nil) == (rhs.ownsReturnFocus == nil)
            && (lhs.isSpotlightHandoffPending == nil) == (rhs.isSpotlightHandoffPending == nil)
    }

    @Environment(\.tvHomeRailPool) private var railPool
    private var usesNativeRail: Bool { railPool != nil }
    @EnvironmentObject private var overlayStore: OverlayPrefsStore
    @Environment(\.homeCardPresentation) private var presentation
    @Environment(\.tvArtworkLoadingEnabled) private var artworkLoadingEnabled
    @Environment(\.tvHomeRowArtworkGate) private var artworkGate
    @Environment(\.tvHomeFocusOwnership) private var ownership
    @Environment(\.tvHomeScrollDiagnostics) private var diagnostics
    @Environment(\.showsHomeSeriesBackdrops) private var showsHomeSeriesBackdrops
    /// Passed on to the cards, which are hosted outside this view's
    /// environment, so a series poster can offer Add to Live.
    @Environment(\.liveIsOn) private var liveIsOn
    @StateObject private var proxy = CollectionHStackProxy()
    @StateObject private var focus = CollectionRowFocus()
    @State private var appliedEntry = 0
    @State private var appliedReturn = 0

    var body: some View {
        let _ = diagnostics?.event("collectionRow.body", index: rowIndex)
        let geometry = nativeGeometry
        let fillsRow = (geometry?.extent(count: cards.count) ?? 0) >= TVHomeSpotlightCarousel.screen.width
        VStack(alignment: .leading, spacing: TVHomeRowGeometry.headingSpacing) {
            HStack {
                Text(section.title)
                    .font(.system(size: 36, weight: .semibold))
                    .lineLimit(1)
                Spacer()
            }
            .frame(height: TVHomeRowGeometry.headingHeight)
            .padding(.horizontal, VividTheme.safePadding)

            mediaStrip(geometry)
                .onAppear { diagnostics?.rail(rowIndex, mounted: true) }
                .onDisappear { diagnostics?.rail(rowIndex, mounted: false) }
        }
        .modifier(CollectionRowFocusSection(fillsRow: fillsRow))
        .onChange(of: section.id) { previous, _ in
            ownership?.unregisterCancellation(for: previous)
            if usesNativeRail { focus.bind(actions) }
            diagnostics?.event("rail.reuse", index: rowIndex)
        }
        .onChange(of: focusRequest, initial: true) { _, request in
            guard request > appliedEntry else { return }
            appliedEntry = request
            restore(rememberedItemID, allowsHandoffFallback: true)
        }
        .onChange(of: detailReturnFocusRequest, initial: true) { _, request in
            guard request > appliedReturn else { return }
            appliedReturn = request
            guard ownsReturnFocus?.wrappedValue == true else { return }
            let id = focus.lastItemID ?? rememberedItemID
            // A refresh while the page was open can move the tile past the viewport.
            restore(id, forceScroll: id == TVHomeRowCard.seeAllID)
        }
        .onChange(of: CollectionRowItems(id: section.id, ids: section.items.map(\.contentId),
                                         showsSeeAll: onSeeAll != nil)) { old, new in
            let oldIDs = old.ids
            let newIDs = new.ids
            guard old.id == new.id, ownsReturnFocus?.wrappedValue == true,
                  let removed = focus.lastItemID ?? rememberedItemID, !newIDs.isEmpty else { return }
            if removed == TVHomeRowCard.seeAllID, old.showsSeeAll, !new.showsSeeAll {
                restore(newIDs.last)
                return
            }
            guard let index = oldIDs.firstIndex(of: removed), !newIDs.contains(removed) else { return }
            restore(newIDs[min(index, newIDs.count - 1)])
        }
        .modifier(CollectionRowUpperBoundary(onMoveUp: onMoveUp))
        .task(id: section.items.map(\.contentId)) {
            if usesSeriesBackdrops { await HomeSeriesBackdrops.shared.keepPrepared(section.items) }
        }
        .onDisappear {
            focus.cancelRequest()
            ownership?.unregisterCancellation(for: section.id)
        }
    }

    private var cards: CollectionRowCards {
        CollectionRowCards(items: section.items, showsSeeAll: onSeeAll != nil)
    }

    private var actions: CollectionRowActions {
        CollectionRowActions(sectionID: section.id, select: onSelect, play: onPlay, watched: onSetWatched,
                             remove: onRemove, seeAll: onSeeAll, focused: onItemFocus, owner: ownsReturnFocus)
    }

    private var currentActions: CollectionRowActions? {
        // A surviving row can switch back to CollectionHStack after a refresh.
        // Only native cells use the coordinator's rebound actions.
        guard usesNativeRail, let bound = focus.actions else { return actions }
        return bound.sectionID == section.id ? bound : nil
    }

    private var nativeGeometry: HomeStripGeometry? {
        usesNativeRail ? stripGeometry : nil
    }

    private var stripGeometry: HomeStripGeometry {
        let wide = section.tvHomeUsesLandscapeArtwork
        let style = presentation ?? TVHomeCardPreferences.shared.presentation
        let width = (wide ? VividTheme.thumbnailCardWidth : posterWidth) * style.posterSize.scale
        let height = TVHomeRowGeometry.stripHeight(
            layout: wide ? .thumbnail : .poster, posterWidth: posterWidth,
            presentation: style, hasEpisodes: section.tvHomeHasEpisodes
        )
        return HomeStripGeometry(width: wide ? width.rounded() : width,
                                 height: height - 2 * TVHomeRowGeometry.cardPadding,
                                 inset: VividTheme.safePadding, spacing: 40)
    }

    @ViewBuilder private func mediaStrip(_ geometry: HomeStripGeometry?) -> some View {
        if let geometry {
            HomeCollectionStrip(section: section, geometry: geometry, rememberedItemID: rememberedItemID,
                                focus: focus, actions: actions, rowIndex: rowIndex, diagnostics: diagnostics,
                                pool: railPool, key: cardKey) { item in
                AnyView(renderedCell(item).id(CollectionCardID(section: section.id, item: item.id)))
            }
            .frame(height: geometry.height + 2 * TVHomeRowGeometry.cardPadding)
        } else {
            CollectionHStack(uniqueElements: cards, layout: .selfSizingSameSize(rows: 1)) { item in
                renderedCell(item)
            }
            .proxy(proxy)
            .clipsToBounds(false)
            .insets(horizontal: VividTheme.safePadding, vertical: TVHomeRowGeometry.cardPadding)
            .itemSpacing(40)
            .scrollBehavior(.continuous)
        }
    }

    private func renderedCell(_ item: TVHomeRowCard) -> some View {
        VividImageDiagnostics.shared.count("rail.cell.make")
        return hostedCell(item)
            .environmentObject(overlayStore)
            .environment(\.homeCardPresentation, presentation)
            .environment(\.tvHomeStableRows, true)
            .environment(\.tvHomeRowHasEpisodes, section.tvHomeHasEpisodes)
            .environment(\.tvArtworkLoadingEnabled, artworkLoadingEnabled)
            .environment(\.tvHomeRowArtworkGate, artworkGate)
            .environment(\.liveIsOn, liveIsOn)
    }

    private func hostedCell(_ slot: TVHomeRowCard) -> some View {
        CollectionMediaCell(itemID: slot.id, coordinator: focus,
                            isCurrent: { currentActions != nil },
                            ownsRestoration: { currentActions?.owner?.wrappedValue == true },
                            onFocus: { currentActions?.focused?(slot) }) { binding in
            if let media = slot.item {
                TVHomeMediaCard(
                    item: media, section: section, posterWidth: posterWidth,
                    usesSeriesBackdrops: usesSeriesBackdrops, focus: binding,
                    select: { currentActions?.select(media.contentId) },
                    play: { currentActions?.play(media) },
                    remove: onRemove.map { _ in { currentActions?.remove?(media) } },
                    watched: { played in await currentActions?.watched(media, played) ?? false }
                )
            } else {
                seeAllTile(focus: binding)
            }
        }
    }

    private func seeAllTile(focus: FocusState<String?>.Binding) -> some View {
        let geometry = stripGeometry
        let wide = section.tvHomeUsesLandscapeArtwork
        let height = wide
            ? (geometry.width * VividTheme.thumbnailCardHeight / VividTheme.thumbnailCardWidth).rounded()
            : geometry.width * VividTheme.posterCardHeight / VividTheme.posterCardWidth
        // The slot keeps the cards' width, so the rail's geometry stays
        // uniform; the control sits at its leading edge.
        return TVHomeSeeAllControl(focus: focus, artworkHeight: height) { currentActions?.seeAll?() }
            .frame(width: geometry.width, height: geometry.height, alignment: .topLeading)
    }

    private func cardKey(_ slot: TVHomeRowCard) -> CollectionCardKey {
        CollectionCardKey(
            item: slot.item, sectionID: section.id, sectionType: section.sectionType,
            landscape: section.tvHomeUsesLandscapeArtwork, hasEpisodes: section.tvHomeHasEpisodes,
            provider: MediaServerProvider.active, presentation: presentation,
            posterWidth: posterWidth, seriesBackdrops: usesSeriesBackdrops,
            canRemove: onRemove != nil, artworkEnabled: artworkLoadingEnabled,
            gate: artworkGate.map(ObjectIdentifier.init), overlays: ObjectIdentifier(overlayStore),
            coordinator: ObjectIdentifier(focus), liveIsOn: liveIsOn
        )
    }

    /// Only Home's Continue Watching and Next Up, not the same rows in For You.
    private var usesSeriesBackdrops: Bool {
        showsHomeSeriesBackdrops && section.tvHomeUsesLandscapeArtwork
            && HomeSeriesBackdrops.applies(toSectionType: section.sectionType)
    }

    private func restore(_ itemID: String?, allowsHandoffFallback: Bool = false, forceScroll: Bool = false) {
        guard !section.items.isEmpty else { return }
        // A tile that went away while its page was open hands focus to the
        // card that was beside it.
        let fallback = itemID == TVHomeRowCard.seeAllID ? section.items.count - 1 : 0
        let target = cards[cards.index(for: itemID) ?? fallback].id
        if usesNativeRail { focus.bind(actions) }
        ownership?.registerCancellation(for: section.id) { [weak focus] in focus?.cancelRequest() }
        let diagnosticRowIndex = rowIndex
        focus.onDiagnosticEvent = diagnostics.map { diagnostics in
            { event in diagnostics.event(event, index: diagnosticRowIndex) }
        }
        focus.request(target, onExpiry: allowsHandoffFallback ? {
            guard ownsReturnFocus?.wrappedValue == true,
                  isSpotlightHandoffPending?() == true else { return }
            // Only an unconsumed Spotlight entry can retry, once. Detail return
            // and ordinary directional movement never enter this fallback.
            restore(target, forceScroll: true)
        } : nil)
        // Only explicit restoration may need to mount an off-screen cell.
        // An existing cell receives the event; a newly mounted one reads it
        // on appearance, once, while this row still owns restoration.
        // The collection already retains its last focused card and offset.
        // A Spotlight handoff back to that card must not scroll it sideways.
        if forceScroll || target != focus.lastItemID {
            if usesNativeRail {
                focus.collection?.reveal(target, in: section.id)
            } else {
                proxy.scrollTo(id: target, animated: false)
            }
        }
        focus.requests.send(target)
    }
}

/// The rail and its full page keep the same playback and context actions.
struct TVHomeMediaCard: View {
    let item: SectionItem
    let section: ResolvedSection
    let posterWidth: CGFloat
    let usesSeriesBackdrops: Bool
    let focus: FocusState<String?>.Binding
    let select: () -> Void
    let play: () -> Void
    let remove: (() -> Void)?
    let watched: (Bool) async -> Bool

    var body: some View {
        let isSeries = VividMediaType.isSeries(item.type)
        let playable = isSeries || VividMediaType.isDirectlyPlayable(item.type)
        let playTitle: String? = isSeries ? TVSeriesPosterPlay.menuTitle : section.isContinueWatchingSection && playable
            ? ((item.positionSeconds ?? 0) > 0 ? String(localized: "Resume") : String(localized: "Play")) : nil
        if section.tvHomeUsesLandscapeArtwork {
            EpisodeThumbCard(
                item: item,
                showProgress: true,
                action: select,
                showsEpisodeDetails: MediaServerProvider.active.usesNativeUser
                    && section.sectionType.lowercased().contains("next"),
                playAction: playable ? play : nil,
                focusedItemId: focus,
                contextPlayTitle: playTitle,
                onRemoveFromContinueWatching: remove,
                onSetWatched: watched,
                usesRuntimeStatus: MediaRuntimeStatusOverlay.applies(
                    toType: item.type, inContinueWatching: section.isContinueWatchingSection
                ),
                usesSeriesBackdrop: usesSeriesBackdrops,
                showsFocusRing: true
            )
        } else {
            MediaCard(
                title: item.type.lowercased() == "episode" ? (item.seriesTitle ?? item.title) : item.title,
                posterUrl: item.posterUrl ?? "",
                thumbhash: item.posterThumbhash,
                year: item.year,
                subtitle: EpisodeCardCaption.line(for: item),
                userState: item.userState,
                overlayData: OverlayData.from(item),
                showsFocusRing: true,
                action: select,
                playAction: playable ? play : nil,
                playsSeries: isSeries,
                focusedItemId: focus,
                contentId: item.contentId,
                onSetWatched: watched,
                cardWidthOverride: posterWidth,
                episodeAccessibilityLabel: EpisodeCardCaption.accessibilityLabel(for: item),
                homeEpisode: EpisodeCardCaption.isEpisode(item) ? item : nil,
                liveSource: isSeries ? .series(id: item.contentId) : nil
            )
        }
    }
}

/// The end of a row: a round glass control, drawn like the detail page's
/// circles, with "See All" directly under it, the pair centred on the artwork.
/// It reads as an action rather than a title and loads no artwork.
private struct TVHomeSeeAllControl: View {
    let focus: FocusState<String?>.Binding
    let artworkHeight: CGFloat
    let action: () -> Void

    @State private var isPressed = false

    private typealias Layout = TVDetailActionRowLayout

    private var isFocused: Bool { focus.wrappedValue == TVHomeRowCard.seeAllID }

    var body: some View {
        Button(action: action) {
            // The circle and its label sit together, centred on the artwork.
            VStack(spacing: 18) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 31, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: Layout.controlHeight, height: Layout.controlHeight)
                    .vividGlass(in: Circle(), tint: .black.opacity(0.26))
                    .overlay {
                        Circle()
                            .strokeBorder(LinearGradient.vividPrimaryRim, lineWidth: 2.5)
                            .opacity(isFocused ? 1 : 0)
                    }
                    .shadow(color: .black.opacity(isFocused ? 0.34 : 0), radius: isFocused ? 16 : 0, y: isFocused ? 6 : 0)
                    .scaleEffect(isPressed ? 0.95 : isFocused ? 1.1 : 1)
                Text("See All")
                    .font(.vividPosterTitle)
                    .foregroundStyle(isFocused ? Color.vividTextPrimary : Color.vividTextStrong)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(minWidth: Layout.controlHeight, minHeight: artworkHeight)
            .animation(.smooth(duration: 0.28, extraBounce: 0), value: isFocused)
            .animation(.easeOut(duration: VividTheme.fastDuration), value: isPressed)
        }
        .buttonStyle(TVDetailInvisibleControlStyle { isPressed = $0 })
        .focused(focus, equals: TVHomeRowCard.seeAllID)
        .accessibilityLabel(Text("See All"))
    }
}

/// Include metadata, progress and artwork even when the media ID stays the same.
private struct CollectionCardKey: Equatable {
    let item: SectionItem?
    let sectionID: String
    let sectionType: String
    let landscape: Bool
    let hasEpisodes: Bool
    let provider: MediaServerProvider
    let presentation: CardPresentationPreference?
    let posterWidth: CGFloat
    let seriesBackdrops: Bool
    let canRemove: Bool
    let artworkEnabled: Bool
    let gate: ObjectIdentifier?
    let overlays: ObjectIdentifier
    let coordinator: ObjectIdentifier
    /// Turning the Live tab on or off changes a series poster's menu.
    let liveIsOn: Bool
}

private struct CollectionCardID: Hashable {
    let section: String
    let item: String
}

private struct CollectionRowItems: Equatable {
    let id: String
    let ids: [String]
    let showsSeeAll: Bool
}

private struct CollectionRowActions {
    let sectionID: String
    let select: (String) -> Void
    let play: (SectionItem) -> Void
    let watched: (SectionItem, Bool) async -> Bool
    let remove: ((SectionItem) -> Void)?
    let seeAll: (() -> Void)?
    let focused: ((TVHomeRowCard) -> Void)?
    let owner: Binding<Bool>?
}

private struct CollectionRowUpperBoundary: ViewModifier {
    let onMoveUp: (() -> Void)?

    @ViewBuilder func body(content: Content) -> some View {
        if let onMoveUp {
            content.onMoveCommand { direction in
                if direction == .up { onMoveUp() }
            }
        } else {
            content
        }
    }
}

/// Home has fixed card geometry. A recycled strip can choose its viewport
/// before asking UIKit for any cells, even for a completely different row.
private struct HomeStripGeometry: Equatable {
    let width: CGFloat
    let height: CGFloat
    let inset: CGFloat
    let spacing: CGFloat

    func extent(count: Int) -> CGFloat {
        inset * 2 + CGFloat(count) * (width + spacing) - spacing
    }

    func offset(count: Int, target: Int, viewport: CGFloat, previous: CGFloat?) -> CGFloat {
        guard count > 0, viewport > 0 else { return 0 }
        let maximum = max(0, extent(count: count) - viewport)
        let left = inset + CGFloat(min(max(0, target), count - 1)) * (width + spacing)
        if let previous, previous >= 0, previous <= maximum,
           left >= previous, left + width <= previous + viewport {
            return previous
        }
        return min(maximum, max(0, left + (width - viewport) / 2))
    }
}

private struct HomeCollectionStrip: UIViewControllerRepresentable {
    let section: ResolvedSection
    let geometry: HomeStripGeometry
    let rememberedItemID: String?
    let focus: CollectionRowFocus
    let actions: CollectionRowActions
    let rowIndex: Int?
    let diagnostics: TVHomeScrollDiagnostics?
    let pool: TVHomeRailPool?
    let key: (TVHomeRowCard) -> CollectionCardKey
    let render: (TVHomeRowCard) -> AnyView

    private var cards: CollectionRowCards {
        CollectionRowCards(items: section.items, showsSeeAll: actions.seeAll != nil)
    }

    func makeUIViewController(context: Context) -> Container { Container() }

    func updateUIViewController(_ container: Container, context: Context) {
        let rail = container.rail
        rail.isScrollEnabled = context.environment.isScrollEnabled
        focus.collection = rail
        focus.bind(actions)
        let resuming = rail.superview == nil && rail.sectionID == section.id
        rail.apply(self, resuming: resuming)
        container.bind(pool, index: rowIndex)
    }

    static func dismantleUIViewController(_ container: Container, coordinator: ()) {
        container.bind(nil, index: nil)
    }

    final class Container: UIViewController {
        let rail = Rail(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
        private weak var pool: TVHomeRailPool?
        private var index: Int?

        func bind(_ next: TVHomeRailPool?, index: Int?) {
            let id = ObjectIdentifier(self)
            if pool !== next {
                pool?.rows[id] = nil
                pool = next
                next?.rows[id] = { [weak self] current in self?.update(current) }
            }
            self.index = index
            if let next { update(next.current) }
        }

        private func update(_ current: Int) {
            guard let index else { return }
            if abs(index - current) <= 1 {
                if rail.superview == nil { mount() }
            } else if let window = view.window, !view.bounds.isEmpty {
                // Focus can run several rows ahead during a hold. Keep the
                // whole path between it and the scrolling viewport intact.
                let frame = view.convert(view.bounds, to: window)
                let passed = index < current ? frame.maxY < window.bounds.minY
                                             : frame.minY > window.bounds.maxY
                if passed {
                    if rail.superview != nil { rail.removeFromSuperview() }
                } else if rail.superview == nil {
                    mount()
                }
            }
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
        }

        func mount() {
            rail.owner = self
            rail.frame = view.bounds
            rail.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(rail)
        }
    }

    final class Cell: UICollectionViewCell {
        private var key: CollectionCardKey?
        private var host: UIHostingController<AnyView>?

        func display(_ item: TVHomeRowCard, from source: HomeCollectionStrip) {
            let next = source.key(item)
            guard key != next else { return }
            key = next
            let content = source.render(item)
            if let host {
                host.rootView = content
            } else {
                // The collection owns the screen margins. Applying the
                // window's safe area again shifts cards at the viewport edges.
                let controller = UIHostingController(rootView: content)
                controller.safeAreaRegions = []
                host = controller
            }
        }

        func attach(to owner: UIViewController) {
            guard let host, host.parent !== owner else { return }
            owner.addChild(host)
            let card = host.view!
            card.backgroundColor = .clear
            card.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(card)
            NSLayoutConstraint.activate([
                card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                card.topAnchor.constraint(equalTo: contentView.topAnchor),
                card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
            ])
            host.didMove(toParent: owner)
        }

        deinit {
            // Keep the controller attached while the cell is in UIKit's
            // reuse queue. Release containment when UIKit discards the cell.
            guard let host else { return }
            Task { @MainActor in
                guard host.parent != nil else { return }
                host.willMove(toParent: nil)
                host.view.removeFromSuperview()
                host.removeFromParent()
            }
        }
    }

    final class Rail: UICollectionView, UICollectionViewDataSource, UICollectionViewDelegate {
        weak var owner: Container?
        private var source: HomeCollectionStrip?
        var sectionID: String? { source?.section.id }
        private var pendingPosition: (index: Int, offset: CGFloat?)?
        private var offsets: [String: CGFloat] = [:]

        private func configure(_ cell: Cell, at index: Int, from source: HomeCollectionStrip) {
            cell.display(source.cards[index], from: source)
            if let owner { cell.attach(to: owner) }
        }

        override init(frame: CGRect, collectionViewLayout layout: UICollectionViewLayout) {
            super.init(frame: frame, collectionViewLayout: layout)
            register(Cell.self, forCellWithReuseIdentifier: "card")
            backgroundColor = .clear
            clipsToBounds = false
            showsHorizontalScrollIndicator = false
            alwaysBounceHorizontal = true
            isPrefetchingEnabled = false
            contentInsetAdjustmentBehavior = .never
            dataSource = self
            delegate = self
        }

        required init?(coder: NSCoder) { fatalError("Programmatic Home collection") }

        func apply(_ next: HomeCollectionStrip, resuming: Bool) {
            let old = source
            let changed = old?.section.id != next.section.id
            let resized = old?.geometry != next.geometry
            let items = next.section.items
            if changed, let old {
                // A slot holds at most five logical rows in a 20-row trial.
                if offsets.count >= 5, offsets[old.section.id] == nil { offsets.removeAll(keepingCapacity: true) }
                offsets[old.section.id] = contentOffset.x
                if next.diagnostics?.enabled == true {
                    let ids = Set(old.section.items.map(\.contentId))
                    let shared = items.filter { ids.contains($0.contentId) }.count
                    next.diagnostics?.event("rail.bind", index: next.rowIndex, values: [
                        Double(ids.count), Double(items.count), Double(shared),
                        old.geometry.width == next.geometry.width ? 0 : 1, Double(contentOffset.x)
                    ])
                }
            }
            if resized, let flow = collectionViewLayout as? UICollectionViewFlowLayout {
                let geometry = next.geometry
                flow.scrollDirection = .horizontal
                flow.minimumLineSpacing = geometry.spacing
                flow.minimumInteritemSpacing = geometry.spacing
                // Flow layout centres the single row in the strip's 48 pt
                // of vertical slack, as the standard collection does.
                flow.sectionInset = UIEdgeInsets(top: 0, left: geometry.inset, bottom: 0, right: geometry.inset)
                flow.itemSize = CGSize(width: geometry.width, height: geometry.height)
            }
            let before = changed ? [] : old?.cards.ids ?? []
            let after = changed ? [] : next.cards.ids
            if changed || (pendingPosition != nil && before != after) || (resuming && (resized || before != after)) {
                source = next
                let target = next.cards.index(for: next.rememberedItemID) ?? 0
                pendingPosition = (target, resuming ? contentOffset.x : offsets[next.section.id])
                // This slot has left the focus neighbourhood. Never animate a
                // delete-all/insert-all diff between independent sections.
                UIView.performWithoutAnimation { reloadData() }
                setNeedsLayout()
                return
            }

            if resuming, let target = next.cards.index(for: next.rememberedItemID) {
                // A row can leave mid-scroll. Keep its exact offset if the
                // remembered card still fits, otherwise reveal it once.
                pendingPosition = (target, contentOffset.x)
                setNeedsLayout()
            }

            // Within a section keep UIKit's item identities for removals
            // and insertions, including Continue Watching changes.
            if before != after {
                let changes = after.difference(from: before)
                // UIKit must see the old count during its preflight layout.
                performBatchUpdates {
                    self.source = next
                    for change in changes {
                        switch change {
                        case let .remove(index, _, _):
                            deleteItems(at: [IndexPath(item: index, section: 0)])
                        case let .insert(index, _, _):
                            insertItems(at: [IndexPath(item: index, section: 0)])
                        }
                    }
                }
            } else {
                source = next
            }
            for case let cell as Cell in visibleCells {
                guard let index = indexPath(for: cell)?.item, next.cards.indices.contains(index) else { continue }
                cell.display(next.cards[index], from: next)
            }
        }

        func reveal(_ id: String, in sectionID: String) {
            guard let source, source.section.id == sectionID,
                  let index = source.cards.index(for: id) else { return }
            if pendingPosition != nil || bounds.width <= 0 {
                pendingPosition = (index, nil)
                setNeedsLayout()
            } else {
                scrollToItem(at: IndexPath(item: index, section: 0), at: .centeredHorizontally, animated: false)
            }
        }

        override func layoutSubviews() {
            if let pending = pendingPosition, let source, bounds.width > 0 {
                pendingPosition = nil
                let x = source.geometry.offset(count: source.cards.count, target: pending.index,
                                               viewport: bounds.width, previous: pending.offset)
                bounds.origin.x = x
                source.diagnostics?.event("rail.position.initial", index: source.rowIndex,
                                          values: [Double(pending.index), Double(x)])
                super.layoutSubviews()
                if source.diagnostics?.enabled == true {
                    let visible = indexPathsForVisibleItems.contains(IndexPath(item: pending.index, section: 0))
                    source.diagnostics?.event("rail.position.laidOut", index: source.rowIndex,
                                              values: [Double(contentOffset.x), visible ? 1 : 0])
                }
                return
            }
            super.layoutSubviews()
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            source?.cards.count ?? 0
        }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = dequeueReusableCell(withReuseIdentifier: "card", for: indexPath) as! Cell
            if let source {
                // Focus may reach a new button before willDisplay.
                configure(cell, at: indexPath.item, from: source)
                source.diagnostics?.event("rail.prepared", index: source.rowIndex,
                                          values: [Double(indexPath.item), Double(contentOffset.x)])
            }
            return cell
        }

        func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
                            forItemAt indexPath: IndexPath) {
            // An update while prefetched can change progress or badges.
            if let source, let cell = cell as? Cell,
               source.cards.indices.contains(indexPath.item) {
                configure(cell, at: indexPath.item, from: source)
            }
            source?.diagnostics?.event("rail.willDisplay", index: source?.rowIndex,
                                       values: [Double(indexPath.item), Double(contentOffset.x)])
        }

        func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell,
                            forItemAt indexPath: IndexPath) {
            source?.diagnostics?.event("rail.didEnd", index: source?.rowIndex,
                                       values: [Double(indexPath.item), Double(contentOffset.x)])
        }

        private func cardIndex(_ candidate: UIView?) -> Int? {
            var ancestor = candidate
            while let view = ancestor, view !== self {
                if let cell = view as? Cell { return indexPath(for: cell)?.item }
                ancestor = view.superview
            }
            return nil
        }

        override func didUpdateFocus(in context: UIFocusUpdateContext,
                                     with coordinator: UIFocusAnimationCoordinator) {
            super.didUpdateFocus(in: context, with: coordinator)
            guard let source, let index = cardIndex(context.nextFocusedView) else { return }
            // UIKit has chosen the destination. Prepare its neighbours in
            // this transaction, before SwiftUI updates the card artwork.
            if let row = source.rowIndex, let pool = source.pool, pool.current != row {
                pool.move(to: row)
            }
            guard source.diagnostics?.enabled == true else { return }
            source.diagnostics?.event("rail.nativeFocus", index: source.rowIndex, values: [
                Double(index), Double(contentOffset.x), Double(context.focusHeading.rawValue),
                Double(cardIndex(context.previouslyFocusedView) ?? -1),
                context.previouslyFocusedView?.window == nil ? 0 : 1
            ])
        }

        // Only the SwiftUI card buttons participate in tvOS focus.
        func collectionView(_ collectionView: UICollectionView, canFocusItemAt indexPath: IndexPath) -> Bool {
            false
        }
    }
}

private struct CollectionRowFocusSection: ViewModifier {
    let fillsRow: Bool

    func body(content: Content) -> some View {
        // Short rows need a guide to reach the nearest card from an empty
        // column. Full rows already have buttons across the viewport.
        if fillsRow {
            content
        } else {
            content.focusSection()
        }
    }
}

@MainActor
private final class CollectionRowFocus: ObservableObject {
    let requests = PassthroughSubject<String, Never>()
    private final class Request {
        let itemID: String
        init(_ itemID: String) { self.itemID = itemID }
    }
    private var pending: Request?
    var actions: CollectionRowActions?
    var lastItemID: String?
    weak var collection: HomeCollectionStrip.Rail?

    func bind(_ next: CollectionRowActions) {
        if actions?.sectionID != next.sectionID {
            cancelRequest()
            lastItemID = nil
        }
        actions = next
    }

    var onDiagnosticEvent: ((String) -> Void)?

    func request(_ id: String, onExpiry: (() -> Void)?) {
        let request = Request(id)
        pending = request
        onDiagnosticEvent?("restore.request")
        // Ownership/focus events invalidate immediately. This is only a
        // backstop for a target that never materialises, not a retry cadence.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(750)) { [weak self, weak request] in
            guard let self, let request, self.pending === request else { return }
            self.onDiagnosticEvent?("restore.expire")
            self.cancelRequest()
            onExpiry?()
        }
    }

    func cancelRequest() {
        if pending != nil { onDiagnosticEvent?("restore.cancel") }
        pending = nil
    }

    func consumeRequest(for id: String, ownsRestoration: Bool) -> Bool {
        guard ownsRestoration else {
            cancelRequest()
            return false
        }
        guard pending?.itemID == id else { return false }
        onDiagnosticEvent?("restore.consume")
        // Consume before writing FocusState, even if UIKit cannot honour it.
        // Reuse must never turn one restoration into repeated focus claims.
        cancelRequest()
        return true
    }

    func didFocus(_ id: String) {
        lastItemID = id
        cancelRequest()
    }
}

private struct CollectionMediaCell<Content: View>: View {
    let itemID: String
    let coordinator: CollectionRowFocus
    let isCurrent: () -> Bool
    let ownsRestoration: () -> Bool
    let onFocus: () -> Void
    @ViewBuilder let content: (FocusState<String?>.Binding) -> Content
    @FocusState private var focusedID: String?
    @Environment(\.tvArtworkLoadingEnabled) private var parentArtworkEnabled
    @Environment(\.tvHomeRowArtworkGate) private var artworkGate

    var body: some View {
        let _ = VividImageDiagnostics.shared.count("leaf.CollectionMediaCell.body")
        // Browsing Home never prepares a destination page or playback payload.
        content($focusedID)
            .environment(\.tvArtworkLoadingEnabled, parentArtworkEnabled && (artworkGate?.enabled ?? true))
            .onChange(of: focusedID) { _, id in
                guard id == itemID, isCurrent() else { return }
                coordinator.didFocus(itemID)
                onFocus()
            }
            .onAppear {
                VividImageDiagnostics.shared.count("cell.appear")
                if isCurrent(), coordinator.consumeRequest(for: itemID, ownsRestoration: ownsRestoration()) {
                    focusedID = itemID
                }
            }
            .onDisappear { VividImageDiagnostics.shared.count("cell.disappear") }
            .onReceive(coordinator.requests) { id in
                guard id == itemID, isCurrent(),
                      coordinator.consumeRequest(for: itemID, ownsRestoration: ownsRestoration()) else { return }
                focusedID = itemID
            }
    }
}
#endif
