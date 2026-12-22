import SwiftUI

/// One collection's titles, 60 at a time. Silo's first page is cached so a
/// return visit paints straight away. An Emby or Jellyfin playlist opens
/// here too (`kind` `.playlist`), with its titles in the playlist's order.
struct LibraryCollectionDetailView: View {
    let libraryId: Int
    let collectionId: String
    let title: String?
    let kind: LibraryCollectionKind?

    @State private var items: [BrowseItem] = []
    @State private var isLoading = false
    @State private var error: ErrorState?
    @State private var hasMore = true
    /// Only set when the server's total is exact.
    @State private var total: Int?
    @State private var nextOffset = 0
    @State private var snapshot: String?
    @Environment(AppRouter.self) private var router

    private let pageSize = 60

    init(libraryId: Int, collectionId: String, title: String?, kind: LibraryCollectionKind?) {
        self.libraryId = libraryId
        self.collectionId = collectionId
        self.title = title
        self.kind = kind
    }

    private struct LoadKey: Hashable {
        let libraryId: Int
        let collectionId: String
    }

    var body: some View {
        content
            .vividBackground()
            #if os(tvOS)
            // Theme Mode Adaptive carries on from the page this was opened
            // from, and this collection's posters drive its colour.
            .tvAdaptivePage()
            #endif
            .navigationTitle(title ?? String(localized: "Collection"))
            .vividNavigationTitleDisplayMode(.large)
            #if os(iOS)
            .refreshable { await load(reset: true) }
            #endif
            .task(id: LoadKey(libraryId: libraryId, collectionId: collectionId)) { await load(reset: true) }
    }

    @ViewBuilder
    private var content: some View {
        if !items.isEmpty {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: VividTheme.padding) {
                    Text(countLabel)
                        .vividFont(.caption)
                        .foregroundStyle(Color.vividSecondaryText)
                    grid
                }
                #if os(iOS)
                .padding(.horizontal, VividTheme.padding)
                #else
                .padding(.horizontal, VividTheme.safePadding)
                #endif
                .padding(.top, VividTheme.smallPadding)
                .padding(.bottom, VividTheme.largePadding)
            }
            #if os(iOS)
            .duoRefreshLayout()
            #else
            // Owns its side insets itself, like the library page.
            .ignoresSafeArea(edges: .horizontal)
            #endif
        } else if let error {
            ErrorView(state: error, onRetry: { Task { await load(reset: true) } })
        } else if isLoading {
            #if os(iOS)
            MobilePageLoadingDots()
            #else
            Color.clear
            #endif
        } else if kind == .playlist {
            EmptyStateView(
                icon: "square.stack.3d.up.fill",
                title: "Playlist is empty",
                subtitle: "This playlist does not have any items yet."
            )
        } else {
            EmptyStateView(
                icon: "square.stack.3d.up.fill",
                title: "Collection is empty",
                subtitle: "This collection does not have any items yet."
            )
        }
    }

    @ViewBuilder
    private var grid: some View {
        #if os(iOS)
        CatalogGrid(
            items: items,
            isLoading: isLoading,
            hasMore: hasMore,
            forcesThreeColumnsOnPhone: true,
            onLoadMore: loadNextPage
        )
        #else
        TVCatalogGrid(
            items: items,
            isLoading: isLoading,
            hasMore: hasMore,
            onItemTap: open,
            onNearEnd: { _ in loadNextPage() },
            fixedColumnCount: VividTheme.Skyline.posterGridColumns
        )
        #endif
    }

    private var countLabel: String {
        if let total, !hasMore { return String(localized: "\(total) items") }
        if hasMore { return String(localized: "\(items.count)+ items") }
        return String(localized: "\(items.count) items")
    }

    /// `page` without titles already shown or repeated within it, in order.
    nonisolated static func withoutRepeats(_ page: [BrowseItem], after shown: [BrowseItem]) -> [BrowseItem] {
        var seen = Set(shown.map(\.contentId))
        return page.filter { seen.insert($0.contentId).inserted }
    }

    private func open(_ item: BrowseItem) {
        router.navigate(to: Route.itemDetail(browseItem: item))
    }

    private func loadNextPage() {
        guard hasMore, !isLoading else { return }
        Task { await load(reset: false) }
    }

    private func load(reset: Bool, repeatPages: Int = 0) async {
        guard !isLoading else { return }
        let itemsKey = CacheKey.collectionItems(collectionId)
        var paintedPage: CatalogResponse?
        if reset {
            // A cached first page is only painted while the first page is
            // fetched again; paging always restarts from the top.
            if items.isEmpty, MediaServerProvider.active == .silo,
               let cached = ResponseCache.shared.get(itemsKey, as: CatalogResponse.self) {
                items = cached.items
                hasMore = cached.hasMore ?? false
                total = cached.totalExact == false ? nil : cached.total
                paintedPage = cached
            } else {
                items = []
                hasMore = true
                total = nil
            }
            nextOffset = 0
            snapshot = nil
        } else {
            guard hasMore else { return }
        }

        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            let page: CatalogResponse
            if kind == .playlist {
                page = try await VividAPI.shared.playlistItems(playlistId: collectionId, offset: nextOffset, limit: pageSize)
            } else if kind == .userCollections {
                page = try await VividAPI.shared.userCollectionItems(
                    collectionId: collectionId, offset: nextOffset, limit: pageSize, snapshot: snapshot
                )
            } else {
                page = try await VividAPI.shared.libraryCollectionItems(
                    libraryId: libraryId, collectionId: collectionId,
                    offset: nextOffset, limit: pageSize, snapshot: snapshot
                )
            }
            // Cards are told apart by content ID, and a playlist can hold the
            // same title twice, so a repeat keeps only its first place.
            let fresh = Self.withoutRepeats(page.items, after: reset ? [] : items)
            if reset {
                items = fresh
                ResponseCache.shared.set(page, for: itemsKey)
            } else {
                items += fresh
            }
            total = page.totalExact == false ? nil : page.total
            hasMore = page.hasMore ?? false
            nextOffset += page.items.count
            if snapshot == nil { snapshot = page.snapshot }
            // A page that was all repeats adds no card to scroll to, so the
            // next one is fetched straight away, while paging still moves on.
            if fresh.isEmpty, !page.items.isEmpty, hasMore, repeatPages < 10, !Task.isCancelled {
                isLoading = false
                await load(reset: false, repeatPages: repeatPages + 1)
            }
        } catch {
            if items.isEmpty {
                self.error = ErrorState(error)
            } else if let paintedPage {
                // The cached page stays, so later pages follow on from it.
                nextOffset = paintedPage.items.count
                snapshot = paintedPage.snapshot
            }
        }
    }
}

// MARK: - Collection labels

/// The spoken label for a collection card: its name, what kind of
/// collection it is and how many titles it holds.
@MainActor
func libraryCollectionAccessibilityLabel(_ collection: LibraryCollection) -> String {
    let counted = countedCollection(collection)
    let type = counted.kind == .userCollections
        ? String(localized: "User collection")
        : collectionTypeName(counted.collectionType) ?? String(localized: "Collection")
    var parts = [counted.name, type]
    if let count = counted.itemCount {
        parts.append(String(localized: "\(count) items"))
    } else if !MediaServerProvider.active.usesNativeUser {
        parts.append(String(localized: "Smart"))
    }
    return parts.joined(separator: ", ")
}

/// The badge on a For You collection card: the title count, or "Smart" for
/// a Silo collection the server doesn't count.
@MainActor
func libraryCollectionCountBadge(_ collection: LibraryCollection) -> String? {
    if let count = countedCollection(collection).itemCount { return String(count) }
    return MediaServerProvider.active.usesNativeUser ? nil : String(localized: "Smart")
}

/// Emby leaves counts out of its collection list, so they come from Home's.
@MainActor
private func countedCollection(_ collection: LibraryCollection) -> LibraryCollection {
    MediaServerProvider.active.usesNativeUser ? HomeCollectionsStore.shared.withKnownCount(collection) : collection
}

private func collectionTypeName(_ type: String?) -> String? {
    guard let type else { return nil }
    switch type.lowercased() {
    case "manual": return String(localized: "Manual", comment: "Collection type: titles added by hand")
    case "smart": return String(localized: "Smart")
    case "collection": return String(localized: "Collection")
    case "movies": return String(localized: "Movies")
    case "playlist": return String(localized: "Playlist", comment: "Card type read out for an Emby or Jellyfin playlist")
    default: return type.capitalized
    }
}
