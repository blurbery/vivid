import Foundation

/// One traversal per set of choices. Keep the first page for when the
/// traversal wraps, and leave the current batch with the caller for Another.
@MainActor
final class MovieChoiceCatalogue {
    private let auth: CapturedOrdinaryRequestAuth
    private let provider: MediaServerProvider
    private let filters: CatalogFilterState
    private let libraryId: Int?
    private let pageSize = 32
    private var first: CatalogResponse?
    private var start = 0
    private var offset = 0
    private var wrapped = false

    init(auth: CapturedOrdinaryRequestAuth, provider: MediaServerProvider,
         filters: CatalogFilterState, libraryId: Int? = nil) {
        self.auth = auth
        self.provider = provider
        self.filters = filters
        self.libraryId = libraryId
    }

    func genres() async throws -> [String] {
        let result = try await VividAPI.shared.catalogFilters(
            libraryId: libraryId, includeTechnical: false, expectedAuth: auth
        )
        try Task.checkCancellation()
        return result.genres
    }

    func detail(for item: BrowseItem) async throws -> ItemDetail {
        try Task.checkCancellation()
        let detail = try await VividAPI.shared.itemDetail(contentId: item.contentId, expectedAuth: auth)
        try Task.checkCancellation()
        guard detail.contentId == item.contentId, detail.type == "movie" else {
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
            more = page.items.count == pageSize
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
            filters, libraryId: libraryId, mediaType: .movie, offset: offset, limit: limit,
            snapshot: first?.snapshot, includeTotal: first == nil, provider: provider
        )
        let page = try await VividAPI.shared.catalog(query: query, as: CatalogResponse.self, expectedAuth: auth)
        try Task.checkCancellation()
        return page
    }
}
