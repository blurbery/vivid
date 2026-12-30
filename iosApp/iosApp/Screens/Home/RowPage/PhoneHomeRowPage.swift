#if os(iOS)
import SwiftUI

/// All the titles behind a Home row, starting with the cards already on Home.
struct PhoneHomeRowPage: View {
    @State private var model: HomeRowPageModel
    @State private var loadedFirstPage = false
    /// Reloading an emptied page for playback, which isn't the viewer waiting.
    @State private var refillsEmptyPage = false
    @State private var gridWidth: CGFloat = 0
    @State private var updating = Set<String>()
    @State private var actionError: ErrorState?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    init(request: HomeRowPageRequest) {
        _model = State(initialValue: HomeRowPageModel(request: request))
    }

    var body: some View {
        content
            .vividBackground()
            .navigationTitle(model.request.title)
            .vividNavigationTitleDisplayMode(.large)
            .refreshable { await refresh() }
            .task {
                guard !loadedFirstPage else { return }
                await model.load()
                loadedFirstPage = !Task.isCancelled && model.error == nil
            }
            // Out here, so a page a refresh emptied can fill again.
            .onReceive(NotificationCenter.default.publisher(for: .homeSectionsShouldRefresh)) { _ in
                // Progress and dismissals can change which episode belongs here.
                // A poster's menu updates its tick without losing the scrolled page.
                // An emptied row is told apart by the cards it opened with.
                let cards = HomeFeedCards(sectionType: model.request.sectionType,
                                          items: model.items.isEmpty ? model.request.seedItems : model.items)
                if cards.usesStills { Task { await reloadLoadedPages() } }
            }
            .alert("Couldn\u{2019}t Update Item", isPresented: Binding(
                get: { actionError != nil },
                set: { if !$0 { actionError = nil } }
            ), presenting: actionError) { _ in
                Button("OK", role: .cancel) {}
            } message: { error in
                Text(verbatim: error.message)
            }
    }

    @ViewBuilder
    private var content: some View {
        if !model.items.isEmpty {
            let cards = HomeFeedCards(sectionType: model.request.sectionType, items: model.items)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: VividTheme.padding) {
                    Text(countLabel)
                        .vividFont(.caption)
                        .foregroundStyle(Color.vividSecondaryText)
                    grid(cards)
                    footer
                }
                .padding(.horizontal, VividTheme.padding)
                .padding(.top, VividTheme.smallPadding)
                .padding(.bottom, VividTheme.largePadding)
            }
            .duoRefreshLayout()
            .modifier(PhoneHomeRowPaging(model: model, loadedFirstPage: loadedFirstPage))
            .task(id: cards.usesSeriesBackdrops ? model.items.map(\.contentId) : []) {
                if cards.usesSeriesBackdrops { await HomeSeriesBackdrops.shared.keepPrepared(model.items) }
            }
        } else if let error = model.error {
            ErrorView(state: error) { Task { await retry() } }
        } else if (model.isLoading && !refillsEmptyPage) || !loadedFirstPage {
            MobilePageLoadingDots()
        } else {
            // In a scroll view so pull to refresh still reaches an emptied page.
            ScrollView {
                EmptyStateView(icon: "play.rectangle.on.rectangle", title: "No titles found")
                    .containerRelativeFrame(.vertical)
            }
        }
    }

    private var countLabel: String {
        if model.hasMore { return String(localized: "\(model.items.count)+ items") }
        return String(localized: "\(model.items.count) items")
    }

    private func grid(_ cards: HomeFeedCards) -> some View {
        let count = columnCount(stills: cards.usesStills)
        let spacing = VividTheme.smallPadding
        let columns = Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: count)
        let width = AdaptiveColumns.fittedPosterWidth(
            containerWidth: gridWidth, columnCount: count, spacing: spacing, maximumWidth: nil
        )
        return LazyVGrid(columns: columns, spacing: VividTheme.spacing) {
            ForEach(model.items, id: \.contentId) { item in
                cards.card(
                    item,
                    presentation: TVHomeCardPreferences.shared.presentation,
                    width: width,
                    onRemoveFromContinueWatching: removeFromContinueWatching,
                    onSetWatched: { @concurrent in await setWatched($0, played: $1) }
                )
                .frame(maxWidth: .infinity)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if abs(width - gridWidth) >= 0.5 { gridWidth = width }
        }
        .scrollTargetLayout()
    }

    private func columnCount(stills: Bool) -> Int {
        let wideDuo = PhoneDuo.usesWideLayout(horizontalSizeClass)
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        if stills {
            guard wideDuo || pad else { return 2 }
            let spacing = VividTheme.smallPadding
            let count = (gridWidth + spacing) / (HomeFeedMetrics.stillWidth + spacing)
            return max(2, Int(count.rounded()))
        }
        if wideDuo { return AdaptiveColumns.duoPosterCount(containerWidth: gridWidth) }
        if pad { return AdaptiveColumns.tabletPosterCount(containerWidth: gridWidth) }
        return 3
    }

    @ViewBuilder
    private var footer: some View {
        if model.isLoading && loadedFirstPage {
            ProgressView()
                .tint(Color.vividOnSurface)
                .padding()
                .frame(maxWidth: .infinity)
        } else if model.error != nil {
            VStack(spacing: 10) {
                Text("Couldn’t load more titles")
                    .vividFont(.caption)
                    .foregroundStyle(Color.vividSecondaryText)
                Button {
                    Task { await retry() }
                } label: {
                    Label("Try Again", systemImage: "arrow.clockwise")
                        .vividFont(.body)
                        .foregroundStyle(Color.vividOnSurface)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .vividGlass(in: .capsule)
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }

    private func refresh() async {
        await model.refresh()
        loadedFirstPage = !Task.isCancelled && model.error == nil
    }

    /// Playback and other changes keep the pages already loaded, so the
    /// viewer keeps their place. Only pull to refresh starts over.
    private func reloadLoadedPages() async {
        // The first page never arrived, so ask for that.
        guard model.replacements > 0 || model.error == nil else { return await retry() }
        let refills = loadedFirstPage && model.items.isEmpty && !refillsEmptyPage
        if refills { refillsEmptyPage = true }
        defer { if refills { refillsEmptyPage = false } }
        await model.refreshLoadedPages()
        if !Task.isCancelled, model.replacements > 0, model.error == nil { loadedFirstPage = true }
    }

    private func retry() async {
        await model.retry()
        if !Task.isCancelled, model.error == nil { loadedFirstPage = true }
    }

    private func setWatched(_ item: SectionItem, played: Bool) async -> Bool {
        CardUndo.shared.withdraw(contentId: item.contentId)
        let scope = VividCacheScope.current
        var saved: StateBeforeWatched?
        let done = await update(item) {
            guard let auth = await TokenStore.shared.captureOrdinaryRequestAuth(), scope == VividCacheScope.current else {
                throw HTTPError.requestIdentityChanged
            }
            // Not a series: its mark covers episodes that were watched already.
            if played, VividMediaType.isDirectlyPlayable(item.type) {
                saved = await CardWatchedMark.stateBefore(contentId: item.contentId, auth: auth)
            }
            try await VividAPI.shared.setWatched(contentId: item.contentId, played: played, expectedAuth: auth)
        }
        guard done, scope == VividCacheScope.current else { return done }
        CardWatchedMark.dropStaleCopies(contentId: item.contentId, played: played)
        if let saved {
            CardUndo.shared.show(CardWatchedMark.undoOffer(saved, scope: scope, undone: reloadAfterUndo))
        }
        return true
    }

    private func removeFromContinueWatching(_ item: SectionItem) {
        guard item.dismissalStamp != nil || item.dismissalSeriesID != nil else { return }
        let scope = VividCacheScope.current
        Task {
            var auth: CapturedOrdinaryRequestAuth?
            let dismissed = await update(item) { auth = try await item.dismissFromContinueWatching(chosenIn: scope) }
            guard dismissed else { return }
            model.removeDismissed(item)
            guard let auth else { return }
            CardUndo.shared.show(.removal(
                of: item.contentId, nextUp: item.dismissalStamp == nil, auth: auth, scope: scope,
                undone: {
                    item.removalChangedItsPlace()
                    reloadAfterUndo()
                }
            ))
        }
    }

    /// The server's list has the title where it was. A page of stills hears
    /// about the change with Home and reloads by itself.
    private func reloadAfterUndo() {
        let cards = HomeFeedCards(sectionType: model.request.sectionType,
                                  items: model.items.isEmpty ? model.request.seedItems : model.items)
        if !cards.usesStills { Task { await reloadLoadedPages() } }
    }

    @discardableResult
    private func update(_ item: SectionItem, send: () async throws -> Void) async -> Bool {
        guard updating.insert(item.contentId).inserted else { return false }
        defer { updating.remove(item.contentId) }
        let scope = VividCacheScope.current
        let refreshHome = StartupContentPrefetcher.homeRefreshAfterPlaybackWrite()
        do {
            try await send()
            refreshHome()
            return true
        } catch {
            // Not about anything the profile switched to has done.
            if scope == VividCacheScope.current { actionError = ErrorState(error) }
            return false
        }
    }
}

/// Keep visibility changes local so scrolling doesn't rebuild the grid.
private struct PhoneHomeRowPaging: ViewModifier {
    let model: HomeRowPageModel
    let loadedFirstPage: Bool
    @State private var visibleIDs: [String] = []

    func body(content: Content) -> some View {
        let trigger = nextPageAfter
        content
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.01) { visibleIDs = $0 }
            .task(id: trigger) {
                if trigger != nil { await model.loadMore() }
            }
    }

    /// Check the last six again when the server replaces the seed cards, even
    /// if the visible cards stayed the same. A refresh drops a page asked for
    /// while it ran, so a replaced list asks again even with the same last card.
    private var nextPageAfter: NextPage? {
        guard loadedFirstPage, model.hasMore, model.error == nil,
              model.items.suffix(6).contains(where: { visibleIDs.contains($0.contentId) }) else { return nil }
        return NextPage(lastID: model.items.last?.contentId, replacements: model.replacements)
    }

    private struct NextPage: Equatable {
        let lastID: String?
        let replacements: Int
    }
}
#endif
