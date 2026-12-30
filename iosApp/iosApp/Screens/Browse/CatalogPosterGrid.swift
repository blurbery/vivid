#if os(iOS)
import SwiftUI

/// A grid of poster cards that asks for more as its end comes into view.
/// The grid and its footer (the spinner, or the retry after a failed request
/// for more) are siblings, so the caller's stack spaces them and its
/// modifiers apply to both.
struct CatalogGrid: View {
    let items: [BrowseItem]
    let isLoading: Bool
    let hasMore: Bool
    /// The last request for more failed: the footer offers to try again,
    /// which calls `onLoadMore`.
    var loadMoreFailed = false
    var forcesThreeColumnsOnPhone = false
    /// Runs as a card opens its title. The card presents item detail itself,
    /// so it can zoom from the poster; this is for anything the caller notes
    /// on the way, such as Search keeping the query.
    let onItemOpen: ((BrowseItem) -> Void)?
    let onLoadMore: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var width: CGFloat = 0
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private let spacing: CGFloat = 8

    init(
        items: [BrowseItem],
        isLoading: Bool,
        hasMore: Bool,
        loadMoreFailed: Bool = false,
        forcesThreeColumnsOnPhone: Bool = false,
        onItemOpen: ((BrowseItem) -> Void)? = nil,
        onLoadMore: @escaping () -> Void
    ) {
        self.items = items
        self.isLoading = isLoading
        self.hasMore = hasMore
        self.loadMoreFailed = loadMoreFailed
        self.forcesThreeColumnsOnPhone = forcesThreeColumnsOnPhone
        self.onItemOpen = onItemOpen
        self.onLoadMore = onLoadMore
    }

    var body: some View {
        let columns = columns
        let cardWidth = cardWidth(columnCount: columns.count)
        let posterWidth = cardWidth * posterSize.scale
        let pixelSize = CGSize(
            width: posterWidth * displayScale,
            height: posterWidth * VividTheme.posterCardHeight / VividTheme.posterCardWidth * displayScale
        )
        let indexed = items.indices.lazy.map { (index: $0, item: items[$0]) }
        // Any of the last six asks for more, so a page that adds only a few
        // titles can't leave the trigger on a card that has already appeared.
        // Callers ignore the request while a load is running.
        let loadMoreIDs = Set(items.suffix(6).map(\.contentId))
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(indexed, id: \.item.contentId) { index, item in
                MediaCard(
                    // An episode (an Emby or Jellyfin playlist) shows its
                    // series and episode line.
                    title: item.posterTitle,
                    posterUrl: item.posterUrl ?? "",
                    thumbhash: item.posterThumbhash,
                    year: item.year,
                    yearCaption: item.posterYearCaption,
                    subtitle: EpisodeCardCaption.statusCardLine(for: item),
                    userState: CardWatchedMarks.shared.state(of: item),
                    // Unused: a card with a content id opens detail itself.
                    action: {},
                    contentId: item.contentId,
                    mediaType: item.type,
                    cardWidthOverride: cardWidth,
                    episodeAccessibilityLabel: EpisodeCardCaption.accessibilityLabel(for: item),
                    onOpen: onItemOpen.map { onItemOpen in { onItemOpen(item) } },
                    liveSource: .series(type: item.type, id: item.contentId)
                )
                .frame(maxWidth: .infinity)
                .background {
                    if let row = lookahead(at: index, columns: columns.count, pixelSize: pixelSize) {
                        CatalogPosterLookahead(row: row)
                    }
                }
                .onAppear {
                    if hasMore && loadMoreIDs.contains(item.contentId) { onLoadMore() }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
            if abs(newWidth - width) >= 0.5 { width = newWidth }
        }
        .scrollTargetLayout()

        CatalogGridFooter(isLoading: isLoading, loadMoreFailed: loadMoreFailed && hasMore, onLoadMore: onLoadMore)
    }

    /// Only the first card tracks visibility for its row. Each visible row
    /// warms the row two places ahead, including a partial final row.
    private func lookahead(at index: Int, columns: Int, pixelSize: CGSize) -> CatalogPosterRow? {
        guard width > 0, columns > 0, index.isMultiple(of: columns) else { return nil }
        let start = index + 2 * columns
        guard start < items.count else { return nil }
        let base = MediaServerProvider.active == .silo
            ? URL(string: ServerRegistry.shared.activeServerRoute) : nil
        let urls = items[start...].prefix(columns).compactMap { item -> URL? in
            guard let raw = item.posterUrl, !raw.isEmpty else { return nil }
            return SiloAPICompatibility.artworkURL(raw, relativeTo: base)
        }
        return CatalogPosterRow(urls: urls, pixelSize: pixelSize, scope: VividCacheScope.artwork)
    }

    private var usesDuoWideLayout: Bool { PhoneDuo.usesWideLayout(horizontalSizeClass) }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private var usesThreeColumns: Bool {
        forcesThreeColumnsOnPhone
            && (UIDevice.current.userInterfaceIdiom == .phone || horizontalSizeClass != .regular)
    }

    private var posterSize: CardPosterSize {
        UICustomizationPreferences.shared.cardPresentation.posterSize
    }

    private var columns: [GridItem] {
        let count: Int
        if usesDuoWideLayout {
            count = AdaptiveColumns.duoPosterCount(containerWidth: width)
        } else if isPad {
            count = AdaptiveColumns.tabletPosterCount(containerWidth: width)
        } else if usesThreeColumns {
            count = 3
        } else {
            return AdaptiveColumns.posters(for: horizontalSizeClass, posterSize: posterSize, spacing: spacing)
        }
        return Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: count)
    }

    /// The cell width, undoing the card's own poster-size scaling so posters
    /// fill their cells.
    private func cardWidth(columnCount: Int) -> CGFloat {
        let fitted: CGFloat
        if usesDuoWideLayout {
            fitted = AdaptiveColumns.duoPosterWidth(containerWidth: width)
        } else if isPad {
            fitted = AdaptiveColumns.tabletPosterWidth(containerWidth: width)
        } else {
            fitted = AdaptiveColumns.fittedPosterWidth(
                containerWidth: width,
                columnCount: columnCount,
                spacing: spacing,
                maximumWidth: usesThreeColumns ? nil : VividTheme.posterCardWidth
            )
        }
        return fitted / posterSize.scale
    }
}

struct CatalogGridFooter: View {
    let isLoading: Bool
    let loadMoreFailed: Bool
    let onLoadMore: () -> Void

    var body: some View {
        if isLoading {
            HStack {
                Spacer()
                ProgressView()
                    .tint(Color.vividOnSurface)
                    .padding()
                Spacer()
            }
        } else if loadMoreFailed {
            VStack(spacing: 10) {
                Text("Couldn’t load more titles")
                    .vividFont(.caption)
                    .foregroundStyle(Color.vividSecondaryText)
                Button(action: onLoadMore) {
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
}

private struct CatalogPosterLookahead: View {
    let row: CatalogPosterRow
    @State private var visible = false

    var body: some View {
        Color.clear
            .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
            .task(id: visible ? row : nil, priority: .utility) {
                if visible { await row.warm() }
            }
    }
}

struct CatalogPosterRow: Equatable, Sendable {
    let urls: [URL]
    let pixelSize: CGSize
    let scope: String

    /// Use the same fill size and saved-copy choice as CachedAsyncImage.
    /// Disk checks stay off the main actor. Scrolling past the source row,
    /// resizing or replacing the results cancels the task.
    func request(for url: URL) -> VividImageRequest? {
        let display = PosterImageCache.displayArtwork(for: url, pixelSize: pixelSize, fills: true, cacheScope: scope)
        guard let sized = display.url else { return nil }
        var request = PosterImageCache.displayRequest(url: sized, pixelSize: pixelSize, priority: .low, cacheScope: scope)
        if display.warmed == nil || display.standsIn {
            switch PosterImageCache.savedCopy(for: request, original: url) {
            case .pending:
                let wider = PosterImageCache.cachedWiderURL(for: url, wanted: sized, cacheScope: scope)
                guard !Task.isCancelled, scope == VividCacheScope.artwork else { return nil }
                PosterImageCache.recordSavedCopy(wider, for: request)
                if let wider { request = request.replacingURL(VividImageRequest.rebasedURL(wider)) }
            case .wider(let wider):
                request = request.replacingURL(VividImageRequest.rebasedURL(wider))
            case .none, .notNeeded:
                break
            }
        }
        return request
    }

    func warm() async {
        for url in urls {
            guard !Task.isCancelled, scope == VividCacheScope.artwork else { return }
            guard let request = request(for: url) else { continue }
            guard !Task.isCancelled, scope == VividCacheScope.artwork else { return }
            _ = try? await VividImagePipeline.shared.image(for: request)
        }
    }
}
#endif
