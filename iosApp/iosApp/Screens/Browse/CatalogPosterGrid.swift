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
        // Any of the last six asks for more, so a page that adds only a few
        // titles can't leave the trigger on a card that has already appeared.
        // Callers ignore the request while a load is running.
        let loadMoreIDs = Set(items.suffix(6).map(\.contentId))
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(items, id: \.contentId) { item in
                MediaCard(
                    // An episode (an Emby or Jellyfin playlist) shows its
                    // series and episode line.
                    title: item.posterTitle,
                    posterUrl: item.posterUrl ?? "",
                    thumbhash: item.posterThumbhash,
                    year: item.year,
                    yearCaption: item.posterYearCaption,
                    subtitle: EpisodeCardCaption.statusCardLine(for: item),
                    userState: item.userState,
                    // Unused: a card with a content id opens detail itself.
                    action: {},
                    contentId: item.contentId,
                    cardWidthOverride: cardWidth,
                    episodeAccessibilityLabel: EpisodeCardCaption.accessibilityLabel(for: item),
                    onOpen: onItemOpen.map { onItemOpen in { onItemOpen(item) } }
                )
                .frame(maxWidth: .infinity)
                .onAppear {
                    if hasMore && loadMoreIDs.contains(item.contentId) { onLoadMore() }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
            if abs(newWidth - width) >= 0.5 { width = newWidth }
        }
        .scrollTargetLayout()

        if isLoading {
            HStack {
                Spacer()
                ProgressView()
                    .tint(Color.vividOnSurface)
                    .padding()
                Spacer()
            }
        } else if loadMoreFailed && hasMore {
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
#endif
