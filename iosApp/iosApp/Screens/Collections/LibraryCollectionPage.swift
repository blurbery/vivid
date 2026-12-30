import SwiftUI

/// One collection's titles, 60 at a time. Silo's first page is cached so a
/// return visit paints straight away. An Emby or Jellyfin playlist opens
/// here too (`kind` `.playlist`), with its titles in the playlist's order.
struct LibraryCollectionDetailView: View {
    let libraryId: Int
    let collectionId: String
    let title: String?
    let kind: LibraryCollectionKind?

    @State private var model = Model()
    @State private var play = CollectionPlay()
    #if os(tvOS)
    @FocusState private var playIsFocused: Bool
    #endif
    @Environment(AppRouter.self) private var router

    init(libraryId: Int, collectionId: String, title: String?, kind: LibraryCollectionKind?) {
        self.libraryId = libraryId
        self.collectionId = collectionId
        self.title = title
        self.kind = kind
    }

    private var source: Source {
        Source(libraryId: libraryId, collectionId: collectionId, kind: kind)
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
            .refreshable { await model.refresh(source) }
            #endif
            .task(id: source) { await model.refresh(source) }
            .onDisappear { play.cancel() }
            .alert(
                play.failure?.title ?? "",
                isPresented: Binding(get: { play.failure != nil }, set: { if !$0 { play.failure = nil } }),
                presenting: play.failure
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { failure in
                if let message = failure.message { Text(verbatim: message) }
            }
    }

    @ViewBuilder
    private var content: some View {
        if !model.items.isEmpty {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: VividTheme.padding) {
                    HStack {
                        Text(countLabel)
                            .vividFont(.caption)
                            .foregroundStyle(Color.vividSecondaryText)
                        Spacer()
                        playButton
                    }
                    #if os(tvOS)
                    // The whole line, so Up reaches Play from any column.
                    .focusSection()
                    #endif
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
        } else if let error = model.error {
            ErrorView(state: error, onRetry: { Task { await model.refresh(source) } })
        } else if model.isLoading {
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

    /// Starts the first title not watched and queues the rest.
    private var playButton: some View {
        Button {
            play.press(router: router) { try await model.everyTitle(limit: CollectionPlay.titleLimit) }
        } label: {
            Label {
                Text("Play")
            } icon: {
                Image(systemName: "play.fill")
                    .opacity(play.isPreparing ? 0 : 1)
                    .overlay { if play.isPreparing { ProgressView() } }
            }
            #if os(iOS)
            // The same pill as Choose for me above the library lists.
            .vividFont(size: 14, weight: .semibold)
            .foregroundStyle(Color.vividOnSurface)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .vividGlass(in: Capsule())
            #endif
        }
        #if os(tvOS)
        .buttonStyle(TVBrowseControlPillStyle())
        .focusEffectDisabled()
        .focused($playIsFocused)
        // Moving off it gives up its Play, as on a poster, so it can't win
        // over one pressed later.
        .onChange(of: playIsFocused) { if !playIsFocused { play.cancel() } }
        #endif
    }

    @ViewBuilder
    private var grid: some View {
        #if os(iOS)
        CatalogGrid(
            items: model.items,
            isLoading: model.isLoading,
            hasMore: model.hasMore,
            forcesThreeColumnsOnPhone: true,
            onLoadMore: loadNextPage
        )
        #else
        TVCatalogGrid(
            items: model.items,
            isLoading: model.isLoading,
            hasMore: model.hasMore,
            onItemTap: open,
            onNearEnd: { _ in if !model.loadMoreFailed { loadNextPage() } },
            onRetry: model.loadMoreFailed ? { loadNextPage() } : nil,
            fixedColumnCount: VividTheme.Skyline.posterGridColumns,
            // Play sits above the grid, which still takes focus first.
            prefersDefaultFocusOnFirstItem: true
        )
        #endif
    }

    private var countLabel: String {
        if let total = model.total, !model.hasMore { return String(localized: "\(total) items") }
        if model.hasMore { return String(localized: "\(model.items.count)+ items") }
        return String(localized: "\(model.items.count) items")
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
        Task { await model.loadMore() }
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
