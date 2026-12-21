import Foundation
import Observation

/// Home only builds this value. Nothing loads until the page opens.
struct HomeRowPageRequest: Hashable {
    let sectionId: String
    let sectionType: String
    let title: String
    let seedItems: [SectionItem]
    let serverID: String?
    let source: Source

    enum Source: Hashable {
        case smart(SmartHomeRow)
        case latest(parent: String)
        case section
    }

    init(sectionId: String, sectionType: String, title: String, seedItems: [SectionItem],
         serverID: String? = nil, source: Source = .section) {
        self.sectionId = sectionId
        self.sectionType = sectionType
        self.title = title
        self.seedItems = seedItems
        self.serverID = serverID
        self.source = source
    }
}

@MainActor
extension HomeRowPageRequest {
    /// Read only the in-memory values Home already uses to arrange its rows.
    static func make(for section: ResolvedSection) -> HomeRowPageRequest? {
        let serverID = ServerRegistry.shared.activeServerId
        let provider = MediaServerProvider.forServerID(serverID)
        if section.sectionType == "smart" {
            return make(for: section, serverID: serverID, smartRows: HomeSectionPreferences.shared.smartRows)
        }
        if provider.usesNativeUser && (section.sectionType == "continue_watching" || section.sectionType == "next_up") {
            let layout = HomeSectionPreferences.shared
            let combined = provider == .jellyfin ? layout.combineJellyfinNextUp : layout.combineEmbyNextUp
            return make(for: section, serverID: serverID, combined: combined)
        }
        return make(for: section, serverID: serverID)
    }

    static func make(
        for section: ResolvedSection, serverID: String?, combined: Bool = false, smartRows: [SmartHomeRow] = []
    ) -> HomeRowPageRequest? {
        let count = section.items.count
        let provider = MediaServerProvider.forServerID(serverID)
        let smart = section.sectionType == "smart"
        let limit = section.itemLimit ?? (smart || provider.usesNativeUser ? 20 : 0)
        guard count > 0, !section.id.isEmpty, !section.sectionType.isEmpty,
              (limit > 0 && count >= limit) || (section.totalCount ?? 0) > count else { return nil }

        let source: Source
        if smart {
            guard section.id.hasPrefix("smart:"), let row = smartRows.first(where: { $0.id == section.id }),
                  SmartHomeQuery.supports(row, provider: provider) else { return nil }
            source = .smart(row)
        } else if provider == .silo {
            // Silo resolves the profile's section, including library filters
            // that aren't encoded in the section ID.
            guard section.sectionType != "collection_posters" else { return nil }
            source = .section
        } else if section.sectionType == "continue_watching" || section.sectionType == "next_up" {
            // One provider request can't reproduce the two merged lists.
            guard !combined else { return nil }
            if provider == .emby {
                guard (try? EmbyConnection.id(section.id)) != nil else { return nil }
            } else {
                guard section.id == section.sectionType else { return nil }
            }
            source = .section
        } else {
            guard section.sectionType == section.id else { return nil }
            let prefixes = provider == .emby ? ["latestmedia_", "latest-"] : ["latestmedia_"]
            guard let prefix = prefixes.first(where: section.id.hasPrefix) else { return nil }
            let parent = String(section.id.dropFirst(prefix.count))
            if provider == .emby {
                guard (try? EmbyConnection.id(parent)) != nil else { return nil }
            } else {
                guard (try? JellyfinConnection.id(parent)) != nil else { return nil }
            }
            source = .latest(parent: parent)
        }
        return Self(sectionId: section.id, sectionType: section.sectionType, title: section.title,
                    seedItems: section.items, serverID: serverID, source: source)
    }

    func query(offset: Int, snapshot: String?) -> [String: String] {
        let limit = 60
        let provider = MediaServerProvider.forServerID(serverID)
        switch source {
        case .smart(let row):
            return SmartHomeQuery.query(row, provider: provider, offset: offset, limit: limit, snapshot: snapshot)
        case .latest(let parent):
            let library = provider == .emby ? EmbyAdapter.numberID(parent) : JellyfinAdapter.numberID(parent)
            var filters = CatalogFilterState.none
            filters.sort = .addedAt
            filters.order = .desc
            return CatalogQueryBuilder.build(filters, libraryId: library, mediaType: .mixed, offset: offset,
                                             limit: limit, snapshot: snapshot, includeTotal: false, provider: provider)
        case .section:
            var query = ["source": "section", "scope": "home", "section_id": sectionId,
                         "offset": String(offset), "limit": String(limit)]
            query["snapshot"] = snapshot
            return query
        }
    }

    func fetch(offset: Int, snapshot: String?) async throws -> SmartHomeQuery.Page {
        let provider = MediaServerProvider.forServerID(serverID)
        let auth = try await SmartHomeQuery.captureAuth(provider: provider)
        guard auth.account.serverId == serverID else { throw CancellationError() }
        if offset == 0, case .smart(let row) = source {
            let libraries = try await VividAPI.shared.libraries(expectedAuth: auth)
            try SmartHomeQuery.validate(row, provider: provider, libraries: libraries)
        }
        try Task.checkCancellation()
        return try await SmartHomeQuery.page(query(offset: offset, snapshot: snapshot), auth: auth)
    }
}

/// The titles behind one Home row. Page results never go back to Home.
@Observable @MainActor
final class HomeRowPageModel {
    let request: HomeRowPageRequest
    private(set) var items: [SectionItem]
    private(set) var isLoading = false
    private(set) var hasMore = true
    private(set) var error: ErrorState?

    @ObservationIgnored private var offset = 0
    @ObservationIgnored private var snapshot: String?
    @ObservationIgnored private var showsSeed = true
    private let isCurrent: @MainActor () -> Bool
    private let fetch: @MainActor (Int, String?) async throws -> SmartHomeQuery.Page

    convenience init(request: HomeRowPageRequest) {
        let profile = AuthService.shared.profileId
        self.init(request: request, isCurrent: {
            ServerRegistry.activeServerIDSnapshot == request.serverID && AuthService.shared.profileId == profile
        }, fetch: request.fetch)
    }

    init(request: HomeRowPageRequest, isCurrent: @escaping @MainActor () -> Bool,
         fetch: @escaping @MainActor (Int, String?) async throws -> SmartHomeQuery.Page) {
        self.request = request
        items = request.seedItems.filter { VividMediaType.isSupportedSectionItem($0.type) }
        self.isCurrent = isCurrent
        self.fetch = fetch
    }

    func load() async {
        guard offset == 0 else { return }
        await refresh()
    }

    func loadMore() async {
        guard offset > 0, hasMore else { return }
        await read(replacing: false)
    }

    func refresh() async {
        await read(replacing: true)
    }

    private func read(replacing: Bool) async {
        guard !isLoading, !Task.isCancelled, isCurrent() else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            var start = replacing ? 0 : offset
            var cursor = replacing ? nil : snapshot
            var seen = replacing ? Set<String>() : Set(items.map(\.contentId))
            // A page of repeats or unsupported cards has no new last card
            // to trigger another load. Look ahead as Home does, with a bound.
            for _ in 0..<3 {
                let page = try await fetch(start, cursor)
                try Task.checkCancellation()
                guard isCurrent() else { return }
                guard let raw = page.items else { throw HTTPError.invalidResponse }
                let added = raw.filter {
                    VividMediaType.isSupportedSectionItem($0.type) && seen.insert($0.contentId).inserted
                }
                start += raw.count
                cursor = cursor ?? page.snapshot
                let more = !raw.isEmpty && page.hasMore == true
                if added.isEmpty && more { continue }
                // A server that can't page this row answers an empty first
                // page. Keep the row's own cards rather than showing nothing.
                if replacing, added.isEmpty, !items.isEmpty {
                    hasMore = false
                    return
                }
                if replacing {
                    // The first page repeats the row's own cards. Keep them,
                    // so their artwork doesn't load again under the viewer.
                    let shown = showsSeed ? Dictionary(items.map { ($0.contentId, $0) }) { first, _ in first } : [:]
                    items = added.map { shown[$0.contentId] ?? $0 }
                    showsSeed = false
                } else {
                    items.append(contentsOf: added)
                }
                offset = start
                snapshot = cursor
                hasMore = more
                error = nil
                return
            }
            hasMore = false
        } catch {
            guard isCurrent(), !Task.isCancelled, !(error is CancellationError),
                  (error as? URLError)?.code != .cancelled else { return }
            if case HTTPError.requestIdentityChanged = error { return }
            if case HTTPError.network(let underlying) = error, (underlying as? URLError)?.code == .cancelled { return }
            hasMore = false
            self.error = items.isEmpty ? ErrorState(error) : nil
        }
    }
}
