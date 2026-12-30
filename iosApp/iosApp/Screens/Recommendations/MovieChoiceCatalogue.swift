import Foundation

/// One traversal per set of choices. Keep the first page for when the
/// traversal wraps, and leave the current batch with the caller for Another.
@MainActor
final class MovieChoiceCatalogue {
    private let auth: CapturedOrdinaryRequestAuth
    private let provider: MediaServerProvider
    private let filters: CatalogFilterState
    private let mediaType: BrowseMediaType
    private let libraryId: Int?
    private let pageSize = 32
    private var first: CatalogResponse?
    private var start = 0
    private var offset = 0
    private var wrapped = false
    private var pageIndex = 0
    private var previousIDs: [String]?

    // Alternate between opposite halves of an exact catalogue, visiting
    // each page once without allocating an array of every page number.
    static func pageNumber(index: Int, start: Int, count: Int) -> Int {
        (start + index / 2 + (index % 2) * ((count + 1) / 2)) % count
    }

    func interests() async -> MovieChoice.Interests {
        async let saved = sample(.watchlist)
        async let favourites = sample(.favorited)
        async let watched = sample(.watched)
        return await MovieChoice.Interests(saved: saved, favourites: favourites, watched: watched)
    }

    // Sample a circular window of each filtered catalogue. The first read
    // supplies the total and any rows needed if the window wraps around.
    // Date added is a catalogue sort, not the time a viewer watched a title.
    // Taste comes from every library, even when the choice is from one.
    private func sample(_ status: CatalogFilterState.WatchStatus) async -> [BrowseItem] {
        var state = CatalogFilterState()
        state.watchStatus = status
        state.sort = .addedAt
        let limit = 16
        func read(offset: Int, snapshot: String? = nil) async -> CatalogResponse? {
            guard !Task.isCancelled else { return nil }
            let query = CatalogQueryBuilder.build(
                state, libraryId: nil, mediaType: .mixed, offset: offset, limit: limit,
                snapshot: snapshot, includeTotal: offset == 0, provider: provider
            )
            return try? await VividAPI.shared.catalog(query: query, as: CatalogResponse.self, expectedAuth: auth)
        }
        guard let initial = await read(offset: 0), !initial.items.isEmpty else { return [] }
        let index: Int
        if let total = initial.total, total > limit, initial.hasMore != false {
            index = Int.random(in: 0..<total)
        } else {
            index = Self.startOffset(for: initial)
        }
        var rows = initial.items
        if index > 0, let other = await read(offset: index, snapshot: initial.snapshot) {
            rows = other.items + initial.items
        }
        guard !Task.isCancelled else { return [] }
        var seen = Set<String>()
        return rows.prefix(limit).filter { item in
            guard item.type == "movie" || item.type == "series", !item.contentId.isEmpty,
                  seen.insert(item.contentId).inserted else { return false }
            // Silo can omit user state. Trust the server filter then, but
            // never use a row that explicitly contradicts it.
            switch status {
            case .watchlist: return item.userState?.inWatchlist != false
            case .favorited: return item.userState?.isFavorite != false
            case .watched: return item.userState?.played != false
            default: return false
            }
        }
    }

    init(auth: CapturedOrdinaryRequestAuth, provider: MediaServerProvider,
         filters: CatalogFilterState, mediaType: BrowseMediaType = .mixed, libraryId: Int? = nil) {
        self.auth = auth
        self.provider = provider
        self.filters = filters
        self.mediaType = mediaType
        self.libraryId = libraryId
    }

    func facets() async throws -> CatalogFilters {
        let result = try await VividAPI.shared.catalogFilters(
            libraryId: libraryId, includeTechnical: !provider.usesNativeUser, expectedAuth: auth
        )
        try Task.checkCancellation()
        return result
    }

    func detail(for item: BrowseItem) async throws -> ItemDetail {
        try Task.checkCancellation()
        let detail = try await VividAPI.shared.itemDetail(contentId: item.contentId, expectedAuth: auth)
        try Task.checkCancellation()
        guard detail.contentId == item.contentId, detail.type == item.type else {
            throw URLError(.badServerResponse)
        }
        return detail
    }

    func nextPage() async throws -> [BrowseItem]? {
        try Task.checkCancellation()
        if first == nil {
            let page = try await fetch(offset: 0, limit: pageSize)
            start = Self.startOffset(for: page)
            offset = start
            first = page
        }
        guard let first, !first.items.isEmpty, !wrapped || offset < start else { return nil }
        if let total = first.total, first.totalExact != false, first.hasMore != false,
           total > pageSize, first.items.count == pageSize {
            let count = (total - 1) / pageSize + 1
            guard pageIndex < count else { return nil }
            let number = Self.pageNumber(index: pageIndex, start: start / pageSize, count: count)
            let result = number == 0 ? first : try await fetch(offset: number * pageSize, limit: pageSize)
            pageIndex += 1
            return result.items
        }
        let page: CatalogResponse
        if offset == 0 {
            page = first
        } else {
            let limit = wrapped ? min(pageSize, start - offset) : pageSize
            page = try await fetch(offset: offset, limit: limit)
        }
        let (next, overflow) = offset.addingReportingOverflow(page.items.count)
        let more: Bool
        if let hasMore = page.hasMore {
            more = hasMore
        } else if let total = first.total, first.totalExact != false {
            more = next < total
        } else {
            // A server may cap the requested limit. Without an explicit
            // end marker, probe the next offset until it returns no rows.
            let ids = page.items.map(\.contentId)
            // Stop if the server ignores the offset and repeats a page.
            more = !ids.isEmpty && ids != previousIDs
            previousIDs = ids
        }
        if !overflow, !page.items.isEmpty, more {
            offset = next
        } else if !wrapped && start > 0 {
            wrapped = true
            offset = 0
        } else {
            wrapped = true
            offset = start
        }
        // A shrinking catalogue can make the initial offset empty.
        if page.items.isEmpty {
            return try await nextPage()
        }
        return page.items
    }

    /// Sample a title index, giving a short final page its fair share.
    /// An estimate can guide the starting point but never ends a search.
    /// Without a count, try a random page nearby, favouring smaller jumps
    /// so even a small catalogue rarely needs an extra empty request.
    private static func startOffset(for page: CatalogResponse) -> Int {
        let count = page.items.count
        guard count > 0, page.hasMore != false else { return 0 }
        if let total = page.total, total > count {
            return (Int.random(in: 0..<total) / count) * count
        }
        guard page.hasMore == true else { return 0 }
        var index = 0
        while index < 8, Bool.random() { index += 1 }
        return index * count
    }

    private func fetch(offset: Int, limit: Int) async throws -> CatalogResponse {
        let query = CatalogQueryBuilder.build(
            filters, libraryId: libraryId, mediaType: mediaType, offset: offset, limit: limit,
            snapshot: first?.snapshot, includeTotal: first == nil, provider: provider
        )
        let page = try await VividAPI.shared.catalog(query: query, as: CatalogResponse.self, expectedAuth: auth)
        try Task.checkCancellation()
        return page
    }
}
