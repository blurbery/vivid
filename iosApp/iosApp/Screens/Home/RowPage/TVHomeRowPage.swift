#if os(tvOS)
import SwiftUI

/// The full list behind a Home row. Keep the row's shape even if a later
/// page adds an episode to a list that started with posters.
struct TVHomeRowPage: View {
    private let section: ResolvedSection
    @State private var model: HomeRowPageModel
    @State private var loaded = false
    @State private var visible = false
    @State private var editRevision = ItemDetailCache.shared.editRevision
    @State private var refreshesOnReturn = false
    @State private var selectedID: String?
    @State private var restoreFocus: (id: String, index: Int)?
    @State private var nearEndCount: Int?
    @State private var removed = Set<String>()
    @State private var updating = Set<String>()
    @State private var actionError: ErrorState?
    @State private var removalQuestion = TVRemovalQuestion()
    @FocusState private var focusedID: String?
    @Namespace private var scope
    @Environment(AppRouter.self) private var router

    init(request: HomeRowPageRequest) {
        _model = State(initialValue: HomeRowPageModel(request: request))
        section = ResolvedSection(
            id: request.sectionId, sectionType: request.sectionType, title: request.title,
            featured: nil, itemLimit: nil, totalCount: nil, isCustom: nil, customized: nil,
            items: request.seedItems
        )
    }

    private var isPlaybackRow: Bool {
        section.isContinueWatchingSection || section.sectionType.lowercased() == "next_up"
    }

    private var usesSeriesBackdrops: Bool {
        HomeSeriesBackdrops.applies(toSectionType: section.sectionType)
    }

    var body: some View {
        let items = removed.isEmpty ? model.items : model.items.filter { !removed.contains($0.contentId) }
        // Latch the count that reached the threshold. The loading indicator
        // can move the end out of range while that request is still running.
        let pageEnd = items.isEmpty ? model.items.count : nearEndCount
        content(items)
            .vividBackground()
            .tvAdaptivePage()
            .navigationTitle(section.title)
            .vividNavigationTitleDisplayMode(.large)
            .onAppear {
                visible = true
                if refreshesOnReturn {
                    // Covers any edit made there too.
                    refreshesOnReturn = false
                    editRevision = ItemDetailCache.shared.editRevision
                    refreshGrid(anchor: selectedID ?? focusedID)
                } else {
                    refreshAfterEdit(ItemDetailCache.shared.editRevision)
                }
            }
            .onDisappear { visible = false }
            .onReceive(ItemDetailCache.shared.$editRevision) { revision in
                // A write may finish just after Back.
                if visible { refreshAfterEdit(revision) }
            }
            .task {
                if !loaded { await load() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .tvPlaybackStateDidRefresh)) { _ in
                // Playback finishes, advances or moves titles in these rows.
                // Detail edits are tracked separately from playback.
                guard loaded, isPlaybackRow else { return }
                // Under a detail page the list waits, so Back can land on the
                // card that opened it before the server's list moves it.
                if visible { refreshGrid(anchor: focusedID ?? selectedID) } else { refreshesOnReturn = true }
            }
            .onChange(of: model.replacements) {
                // Only a list the server replaced drops the titles hidden here,
                // and paging starts over, so the next page end must fire again.
                // With another refresh already running, this list may predate
                // the change that asked for it, so both wait for that one.
                let replacesAgain = model.isReplacing
                if !replacesAgain { removed = [] }
                if nearEndCount != model.items.count { nearEndCount = nil }
                if let anchor = restoreFocus {
                    if !replacesAgain { restoreFocus = nil }
                    let cards = model.items
                    // Leave focus alone when its card is still here: the
                    // viewer may have moved on while the list reloaded.
                    if visible, !cards.isEmpty, let focused = focusedID,
                       !cards.contains(where: { $0.id == focused }) {
                        focusedID = cards.contains { $0.id == anchor.id }
                            ? anchor.id : cards[min(anchor.index, cards.count - 1)].id
                    }
                }
            }
            // A replaced list starts paging over, even at the same length.
            .task(id: [loaded ? pageEnd ?? -1 : -1, model.replacements]) {
                guard loaded, pageEnd == model.items.count, model.hasMore, model.error == nil else { return }
                await model.loadMore()
            }
            .modifier(TVRemovalQuestionAlert(question: removalQuestion))
            .alert("Couldn’t Update Item", isPresented: Binding(
                get: { actionError != nil },
                set: { if !$0 { actionError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                if let actionError { Text(verbatim: actionError.message) }
            }
    }

    @ViewBuilder
    private func content(_ items: [SectionItem]) -> some View {
        if !items.isEmpty {
            let count = model.items.count
            GeometryReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: VividTheme.padding) {
                        Text(model.hasMore
                             ? String(localized: "\(items.count)+ items")
                             : String(localized: "\(items.count) items"))
                            .vividFont(.caption)
                            .foregroundStyle(Color.vividSecondaryText)
                        grid(items, width: proxy.size.width - 2 * VividTheme.safePadding)
                        if let error = model.error {
                            errorPanel(error)
                        } else if model.isLoading {
                            VividLoadingDots().frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, VividTheme.safePadding)
                    .padding(.top, VividTheme.smallPadding)
                    .padding(.bottom, VividTheme.largePadding)
                }
                .onScrollGeometryChange(for: Int?.self) { geometry in
                    let remaining = geometry.contentSize.height - geometry.visibleRect.maxY
                    return remaining <= geometry.containerSize.height ? count : nil
                } action: { _, end in
                    if let end { nearEndCount = end }
                }
            }
            // Owns its side insets itself, like the library page. With the
            // system's as well, the columns are narrower than landscape cards.
            .ignoresSafeArea(edges: .horizontal)
        } else if let error = model.error {
            errorPanel(error)
        } else if !loaded || model.isLoading || model.hasMore {
            VividLoadingDots().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            EmptyStateView(icon: "square.stack.3d.up.fill", title: "No titles found")
        }
    }

    private func grid(_ items: [SectionItem], width: CGFloat) -> some View {
        let presentation = TVHomeCardPreferences.shared.presentation
        let wide = section.tvHomeUsesLandscapeArtwork
        let columns = wide ? 4 : VividTheme.Skyline.posterGridColumns
        let spacing = VividTheme.Skyline.collectionGridColumnSpacing
        let cellWidth = max(1, (width - CGFloat(columns - 1) * spacing) / CGFloat(columns))
        let column = GridItem(.flexible(), spacing: spacing, alignment: .top)
        return LazyVGrid(columns: Array(repeating: column, count: columns),
                         spacing: VividTheme.Skyline.collectionGridRowSpacing) {
            ForEach(items) { item in
                TVHomeMediaCard(
                    item: item, section: section, posterWidth: cellWidth / presentation.posterSize.scale,
                    usesSeriesBackdrops: usesSeriesBackdrops, focus: $focusedID,
                    select: { open(item) },
                    play: {
                        selectedID = item.id
                        SectionRow.play(item, in: section, router: router) { open(item) }
                    },
                    remove: section.isContinueWatchingSection ? {
                        let scope = VividCacheScope.current
                        removalQuestion.removing(item) {
                            Task { await update(item, played: nil, chosenIn: scope) }
                        }
                    } : nil,
                    watched: { played in await update(item, played: played) }
                )
                .prefersDefaultFocus(item.id == items.first?.id, in: scope)
                .modifier(TVHomeRowPageFocus(item: item, focusedID: $focusedID, wide: wide,
                                             usesSeriesBackdrops: usesSeriesBackdrops))
            }
        }
        .environment(\.homeCardPresentation, presentation)
        .focusScope(scope)
        .focusSection()
        .task(id: model.items.count) {
            if usesSeriesBackdrops { await HomeSeriesBackdrops.shared.keepPrepared(items) }
        }
    }

    private func open(_ item: SectionItem) {
        selectedID = item.id
        let id = SectionRow.destination(for: item, in: section)
        router.navigate(to: .itemDetail(destinationContentId: id, sectionItem: item))
    }

    private func errorPanel(_ error: ErrorState) -> some View {
        ErrorView(state: error) {
            Task {
                // Asks again for the page or refresh that failed. A refresh
                // that replaces the list resets the page through replacements.
                await model.retry()
                guard !Task.isCancelled, model.error == nil else { return }
                loaded = true
            }
        }
    }

    private func refreshAfterEdit(_ revision: Int) {
        guard revision != editRevision else { return }
        editRevision = revision
        refreshGrid(anchor: selectedID ?? focusedID)
    }

    private func refreshGrid(anchor: String?) {
        if let id = anchor, let index = model.items.firstIndex(where: { $0.id == id }) {
            restoreFocus = (id, index)
        }
        Task { await model.refreshLoadedPages() }
    }

    private func load() async {
        await model.load()
        loaded = !Task.isCancelled && model.error == nil
    }

    /// A nil watched state dismisses a Continue Watching card. Only hide a
    /// title after the server confirms the change, keeping paging offsets intact.
    private func update(_ item: SectionItem, played: Bool?, chosenIn chosenScope: String? = nil) async -> Bool {
        guard updating.insert(item.id).inserted else { return false }
        defer { updating.remove(item.id) }
        let scope = chosenScope ?? VividCacheScope.current
        let refreshHome = StartupContentPrefetcher.homeRefreshAfterPlaybackWrite()
        do {
            if let played {
                let auth = await TokenStore.shared.captureOrdinaryRequestAuth()
                guard scope == VividCacheScope.current else { return false }
                try await VividAPI.shared.setWatched(contentId: item.id, played: played, expectedAuth: auth)
            } else if item.dismissalStamp != nil || item.dismissalSeriesID != nil {
                try await item.dismissFromContinueWatching(chosenIn: scope)
            } else {
                return false
            }
            refreshHome()
            if played == nil || (played == true && isPlaybackRow) {
                refreshGrid(anchor: item.id)
                if played == nil { model.removeDismissed(item) }
                removed.insert(item.id)
            }
            return true
        } catch {
            // Not about anything the profile switched to has done.
            if scope == VividCacheScope.current { actionError = ErrorState(error) }
            return false
        }
    }
}

/// Keep horizontal focus changes local to the cards, even on a long list.
private struct TVHomeRowPageFocus: ViewModifier {
    let item: SectionItem
    let focusedID: FocusState<String?>.Binding
    let wide: Bool
    let usesSeriesBackdrops: Bool

    func body(content: Content) -> some View {
        content.onChange(of: focusedID.wrappedValue == item.id) { _, focused in
            guard focused else { return }
            let artwork = usesSeriesBackdrops ? HomeSeriesBackdrops.shared.art(for: item).url
                : wide ? item.backdropUrl ?? item.posterUrl : item.posterUrl
            TVAdaptiveAmbience.shared.focused(artwork: artwork)
        }
    }
}
#endif
