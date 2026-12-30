import Foundation
import Observation

extension LibraryCollectionDetailView {
    /// The collection or playlist a page shows.
    struct Source: Hashable {
        let libraryId: Int
        let collectionId: String
        let kind: LibraryCollectionKind?
    }

    /// One collection's titles and how far they're paged. A refresh leaves
    /// both alone until the new first page arrives, so a failed one keeps the
    /// titles on screen and later pages still follow on from them.
    @Observable
    @MainActor
    final class Model {
        private(set) var items: [BrowseItem] = []
        private(set) var isLoading = false
        private(set) var error: ErrorState?
        private(set) var hasMore = true
        /// A later page failed, so Apple TV's grid waits for Try Again.
        private(set) var loadMoreFailed = false
        /// Only set when the server's total is exact.
        private(set) var total: Int?

        @ObservationIgnored private var nextOffset = 0
        @ObservationIgnored private var snapshot: String?
        /// What the titles on screen were loaded for.
        @ObservationIgnored private var shown: (source: Source, account: MainTabLibraryAuthority?)?
        /// Moves on with every refresh, so a page asked for before it is dropped.
        @ObservationIgnored private var generation = 0
        @ObservationIgnored private var isRefreshing = false
        /// The grid asked for more during a refresh, or was waiting for a page
        /// the refresh dropped. A card asks once as it appears, so the page is
        /// asked for again when the refresh ends.
        @ObservationIgnored private var morePending = false

        private static let pageSize = 60
        private static let wholeListPageSize = 200
        /// Pages in a row that may add nothing new before paging waits.
        private static let repeatPageLimit = 10

        private let account: @MainActor () -> MainTabLibraryAuthority?
        private let cachedPage: @MainActor (_ key: String) -> CatalogResponse?
        private let fetchPage: (_ source: Source, _ offset: Int, _ limit: Int, _ snapshot: String?) async throws -> CatalogResponse

        // `fetchPage`'s default is `@Sendable` for the reason in
        // `BrowseView.Model`.
        init(
            account: @escaping @MainActor () -> MainTabLibraryAuthority? = {
                MainTabLibraryAuthority(
                    serverId: ServerRegistry.activeServerIDSnapshot, profileId: AuthService.shared.profileId
                )
            },
            cachedPage: @escaping @MainActor (_ key: String) -> CatalogResponse? = { key in
                MediaServerProvider.active == .silo ? ResponseCache.shared.get(key, as: CatalogResponse.self) : nil
            },
            fetchPage: @escaping (
                _ source: Source, _ offset: Int, _ limit: Int, _ snapshot: String?
            ) async throws -> CatalogResponse = { @Sendable source, offset, limit, snapshot in
                switch source.kind {
                case .playlist:
                    return try await VividAPI.shared.playlistItems(
                        playlistId: source.collectionId, offset: offset, limit: limit
                    )
                case .userCollections:
                    return try await VividAPI.shared.userCollectionItems(
                        collectionId: source.collectionId, offset: offset, limit: limit, snapshot: snapshot
                    )
                default:
                    return try await VividAPI.shared.libraryCollectionItems(
                        libraryId: source.libraryId, collectionId: source.collectionId,
                        offset: offset, limit: limit, snapshot: snapshot
                    )
                }
            }
        ) {
            self.account = account
            self.cachedPage = cachedPage
            self.fetchPage = fetchPage
        }

        /// Loads the list again, as far as it was already paged, and carries on
        /// paging from there. The new titles go up together, so the list never
        /// gets shorter under the viewer.
        func refresh(_ source: Source) async {
            generation += 1
            let current = generation
            let owner = account()
            if shown == nil || shown?.source != source || shown?.account != owner {
                clear()
                shown = (source, owner)
                morePending = false
            } else if isLoading, !isRefreshing {
                morePending = true
            }
            let cacheKey = CacheKey.collectionItems(source.collectionId)
            if items.isEmpty, let cached = cachedPage(cacheKey) { show([cached]) }
            isLoading = true
            isRefreshing = true
            error = nil
            do {
                let pages = try await CatalogResponse.pages(covering: nextOffset) { offset, snapshot in
                    let page = try await fetchPage(source, offset, Self.pageSize, snapshot)
                    guard current == generation else { throw CancellationError() }
                    guard owner == account() else { throw HTTPError.requestIdentityChanged }
                    return page
                }
                show(pages)
                ResponseCache.shared.set(pages[0], for: cacheKey)
            } catch {
                guard current == generation else { return }
                requestFailed(error, source: source, owner: owner)
            }
            isLoading = false
            isRefreshing = false
            let wantsMore = morePending && !items.isEmpty
            morePending = false
            if wantsMore, !Task.isCancelled { await loadMore() }
        }

        func loadMore() async {
            guard hasMore, let shown else { return }
            guard !isLoading else {
                if isRefreshing { morePending = true }
                return
            }
            let current = generation
            isLoading = true
            error = nil
            defer { if current == generation { isLoading = false } }
            do {
                var repeatPages = 0
                while true {
                    let page = try await fetchPage(shown.source, nextOffset, Self.pageSize, snapshot)
                    guard current == generation, shown.account == account() else { return }
                    loadMoreFailed = false
                    let fresh = LibraryCollectionDetailView.withoutRepeats(page.items, after: items)
                    items += fresh
                    total = page.totalExact == false ? nil : page.total
                    hasMore = page.hasMore ?? false
                    nextOffset += page.items.count
                    if snapshot == nil { snapshot = page.snapshot }
                    // A page that was all repeats adds no card to scroll to, so the
                    // next one is fetched straight away, while paging still moves on.
                    guard fresh.isEmpty, !page.items.isEmpty, hasMore,
                          repeatPages < Self.repeatPageLimit, !Task.isCancelled else { return }
                    repeatPages += 1
                }
            } catch {
                guard current == generation else { return }
                requestFailed(error, source: shown.source, owner: shown.account)
                if !items.isEmpty, !ItemDetailViewModel.isCancellation(error) { loadMoreFailed = true }
            }
        }

        /// Every title up to `limit`, read again for Play, so one finished a
        /// moment ago counts as watched. The titles on screen stay as they are.
        func everyTitle(limit: Int) async throws -> [BrowseItem] {
            guard let shown else { return [] }
            let pages = try await CatalogResponse.pages(covering: limit) { offset, snapshot in
                let page = try await fetchPage(shown.source, offset, Self.wholeListPageSize, snapshot)
                guard shown.account == account() else { throw HTTPError.requestIdentityChanged }
                return page
            }
            // A title twice in a playlist is there on purpose, so it plays
            // twice, though the grid shows it once.
            let titles = pages.flatMap(\.items)
            return shown.source.kind == .playlist ? titles : LibraryCollectionDetailView.withoutRepeats(titles, after: [])
        }

        /// Keeps the titles on screen, unless the server refused the list or
        /// they belong to another account. A page past the end comes back
        /// empty, not as a refusal.
        private func requestFailed(_ error: Error, source: Source, owner: MainTabLibraryAuthority?) {
            let failure = ErrorState(error)
            if failure.isRefusal {
                ResponseCache.shared.remove(CacheKey.collectionItems(source.collectionId))
                clear()
            } else if owner != account() {
                clear()
            }
            if items.isEmpty { self.error = failure }
        }

        /// Puts the list's first pages on screen with the paging that follows
        /// on from them.
        private func show(_ pages: [CatalogResponse]) {
            guard let last = pages.last else { return }
            let titles = pages.flatMap(\.items)
            // Cards are told apart by content ID, and a playlist can hold the
            // same title twice, so a repeat keeps only its first place.
            items = LibraryCollectionDetailView.withoutRepeats(titles, after: [])
            total = last.totalExact == false ? nil : last.total
            hasMore = last.hasMore ?? false
            nextOffset = titles.count
            snapshot = pages.lazy.compactMap(\.snapshot).first
            loadMoreFailed = false
        }

        private func clear() {
            loadMoreFailed = false
            items = []
            total = nil
            hasMore = true
            nextOffset = 0
            snapshot = nil
        }
    }
}
