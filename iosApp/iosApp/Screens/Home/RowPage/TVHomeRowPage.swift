#if os(tvOS)
import SwiftUI

/// The full list behind a Home row. Keep the row's shape even if a later
/// page adds an episode to a list that started with posters.
struct TVHomeRowPage: View {
    private let section: ResolvedSection
    @State private var model: HomeRowPageModel
    @State private var loaded = false
    @State private var nearEndCount: Int?
    @State private var removed = Set<String>()
    @State private var updating = Set<String>()
    @State private var actionError: ErrorState?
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
            .task {
                // Returning from detail keeps the loaded pages and scroll position.
                if !loaded { await load() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .tvPlaybackStateDidRefresh)) { _ in
                // Playback finishes, advances or moves titles in these rows.
                // Only after playback, so marking a title here keeps the grid.
                guard loaded, isPlaybackRow else { return }
                Task {
                    // Only a page the server replaced drops the titles hidden here.
                    if await model.refresh() {
                        removed = []
                        // The list starts over, so the next page end must fire again.
                        nearEndCount = nil
                    }
                }
            }
            .task(id: loaded ? pageEnd : nil) {
                guard loaded, pageEnd == model.items.count, model.hasMore, model.error == nil else { return }
                await model.loadMore()
            }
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
                    select: {
                        let id = SectionRow.destination(for: item, in: section)
                        router.navigate(to: .itemDetail(destinationContentId: id, sectionItem: item))
                    },
                    play: { SectionRow.play(item, in: section, router: router) },
                    remove: section.isContinueWatchingSection ? { Task { await update(item, played: nil) } } : nil,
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

    private func errorPanel(_ error: ErrorState) -> some View {
        ErrorView(state: error) {
            Task {
                // Asks again for the page or refresh that failed. A refresh
                // that replaced the list drops the titles hidden here, as
                // the playback refresh does.
                if await model.retry() { removed = [] }
                guard !Task.isCancelled, model.error == nil else { return }
                loaded = true
                nearEndCount = nil
            }
        }
    }

    private func load() async {
        await model.load()
        loaded = !Task.isCancelled && model.error == nil
    }

    /// A nil watched state dismisses a Continue Watching card. Only hide a
    /// title after the server confirms the change, keeping paging offsets intact.
    private func update(_ item: SectionItem, played: Bool?) async -> Bool {
        guard updating.insert(item.id).inserted else { return false }
        defer { updating.remove(item.id) }
        let refreshHome = StartupContentPrefetcher.homeRefreshAfterPlaybackWrite()
        do {
            if let played {
                try await VividAPI.shared.setWatched(contentId: item.id, played: played)
            } else if let stamp = item.progressUpdatedAt {
                try await VividAPI.shared.dismissContinueWatchingItem(contentId: item.id, progressUpdatedAt: stamp)
            } else if let seriesID = item.seriesId, !seriesID.isEmpty {
                try await VividAPI.shared.dismissNextUpItem(contentId: item.id, seriesId: seriesID)
            } else {
                return false
            }
            refreshHome()
            if played == nil || (played == true && isPlaybackRow) {
                removed.insert(item.id)
            }
            return true
        } catch {
            actionError = ErrorState(error)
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
