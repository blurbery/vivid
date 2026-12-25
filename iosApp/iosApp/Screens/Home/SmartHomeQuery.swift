import Foundation

/// A saved row runs Browse's query against the library on each Home refresh.
/// A title's position in the currently loaded Browse grid has no bearing on it.
@MainActor
enum SmartHomeQuery {
    enum Failure: Error {
        case unavailable
        case unsupported
    }

    struct Page: Decodable, Sendable {
        let items: [SectionItem]?
        let hasMore: Bool?
        let snapshot: String?
    }

    static func supports(_ row: SmartHomeRow, provider: MediaServerProvider) -> Bool {
        let filters = row.filters
        guard filters.namePrefix == nil, filters.normalized(for: provider) == filters,
              CatalogSortKey.available(for: row.mediaType, provider: provider).contains(filters.sort),
              filters.decades.allSatisfy({ (0...9990).contains($0) }),
              [filters.maxRuntimeMinutes, filters.addedWithinDays, filters.minimumScore].allSatisfy({ ($0 ?? 1) > 0 })
        else { return false }
        if let scope = filters.mediaScope {
            guard row.mediaType == .mixed, scope == "movie" || scope == "series" else { return false }
        }
        // Neither native adapter maps resolution to a server sort. Both
        // would otherwise silently return titles in alphabetical order.
        if provider.usesNativeUser && filters.sort == .resolution { return false }
        return true
    }

    static func load(
        _ row: SmartHomeRow, provider: MediaServerProvider, libraries: LibrariesResponse
    ) async throws -> [SectionItem] {
        try Task.checkCancellation()
        try validate(row, provider: provider, libraries: libraries)
        let auth = try await captureAuth(provider: provider)
        return try await collect(row, provider: provider) { query in
            try await page(query, auth: auth, hasHomeRules: row.filters.hasHomeRules)
        }
    }

    static func validate(
        _ row: SmartHomeRow, provider: MediaServerProvider, libraries: LibrariesResponse
    ) throws {
        guard let library = libraries.libraries.first(where: { $0.id == row.libraryId }),
              BrowseMediaType.from(libraryType: library.type) == row.mediaType
        else { throw Failure.unavailable }
        guard supports(row, provider: provider) else { throw Failure.unsupported }
    }

    static func captureAuth(provider: MediaServerProvider) async throws -> CapturedOrdinaryRequestAuth {
        let serverID = ServerRegistry.activeServerIDSnapshot
        let profileID = AuthService.shared.profileId
        guard provider == .active, let auth = await TokenStore.shared.captureOrdinaryRequestAuth(),
              auth.account.serverId == serverID, auth.profileId == profileID
        else { throw CancellationError() }
        return auth
    }

    /// `hasHomeRules` marks a row whose rules an older Silo server refuses.
    static func page(
        _ query: [String: String], auth: CapturedOrdinaryRequestAuth, hasHomeRules: Bool = false
    ) async throws -> Page {
        let page: Page
        do {
            page = try await VividAPI.shared.catalog(query: query, as: Page.self, expectedAuth: auth)
        } catch EmbyError.unsupportedFeature {
            throw Failure.unsupported
        } catch HTTPError.http(let status, _)
            where hasHomeRules && isRefusal(status: status, query: query) {
            throw Failure.unsupported
        }
        try Task.checkCancellation()
        guard ServerRegistry.activeServerIDSnapshot == auth.account.serverId, AuthService.shared.profileId == auth.profileId
        else { throw CancellationError() }
        return page
    }

    /// Whether the server turned the row's own filters down. It checks them on
    /// the first page; later pages can also be refused for a stale snapshot.
    static func isRefusal(status: Int, query: [String: String]) -> Bool {
        (status == 400 || status == 422) && query["snapshot"] == nil && query["offset"] == "0"
    }

    static func query(
        _ row: SmartHomeRow, provider: MediaServerProvider, offset: Int, limit: Int, snapshot: String?
    ) -> [String: String] {
        var query = CatalogQueryBuilder.build(
            row.filters, libraryId: row.libraryId, mediaType: row.mediaType,
            offset: offset, limit: limit, snapshot: snapshot, includeTotal: false, provider: provider
        )
        if provider == .emby && row.filters.sort == .lastEpisodeReleased {
            query["emby_require_exact_sort"] = "true"
        }
        return query
    }

    static func collect(
        _ row: SmartHomeRow, provider: MediaServerProvider,
        fetch: ([String: String]) async throws -> Page
    ) async throws -> [SectionItem] {
        let limit = 20
        var result: [SectionItem] = []
        var seen = Set<String>()
        var offset = 0
        var snapshot: String?
        // Normally one page. Bound retries for short pages or titles moving
        // between pages, advancing by every item received, including repeats.
        for _ in 0..<3 {
            try Task.checkCancellation()
            let query = query(row, provider: provider, offset: offset, limit: limit, snapshot: snapshot)
            let page = try await fetch(query)
            try Task.checkCancellation()
            guard let items = page.items, !items.isEmpty else { break }
            for item in items where VividMediaType.isSupportedSectionItem(item.type) {
                if seen.insert(item.contentId).inserted { result.append(item) }
                if result.count == limit { return result }
            }
            guard page.hasMore == true else { break }
            offset += items.count
            snapshot = snapshot ?? page.snapshot
        }
        return result
    }
}
