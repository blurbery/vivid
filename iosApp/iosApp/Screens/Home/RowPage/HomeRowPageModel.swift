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
        /// The row Vivid merges: every Continue Watching title, then those of
        /// the Next Up section `nextUp`, as Home orders them.
        case combined(nextUp: String)
    }

    /// Whether `section` stopped short of what the server has: it reached its
    /// limit (20 on Emby and Jellyfin and for saved rows, which set none), or
    /// the server reports more titles than it sent.
    nonisolated static func isCutOff(_ section: ResolvedSection, provider: MediaServerProvider) -> Bool {
        let count = section.items.count
        let limit = section.itemLimit ?? (section.sectionType == "smart" || provider.usesNativeUser ? 20 : 0)
        return (limit > 0 && count >= limit) || (section.totalCount ?? 0) > count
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
        return make(for: section, serverID: serverID)
    }

    static func make(
        for section: ResolvedSection, serverID: String?, smartRows: [SmartHomeRow] = []
    ) -> HomeRowPageRequest? {
        let provider = MediaServerProvider.forServerID(serverID)
        let merged = section.mergedFrom
        // A merged row has no limit of its own, so it goes by its parts.
        guard !section.items.isEmpty, !section.id.isEmpty, !section.sectionType.isEmpty,
              merged?.cutOff ?? isCutOff(section, provider: provider) else { return nil }

        var sectionId = section.id
        let source: Source
        let smart = section.sectionType == "smart"
        if smart {
            guard section.id.hasPrefix("smart:"), let row = smartRows.first(where: { $0.id == section.id }),
                  SmartHomeQuery.supports(row, provider: provider) else { return nil }
            source = .smart(row)
        } else if provider == .silo {
            // Silo resolves the profile's section, including library filters
            // that aren't encoded in the section ID.
            guard section.sectionType != "collection_posters" else { return nil }
            switch (merged?.resume, merged?.nextUp) {
            case let (resume?, nextUp?):
                sectionId = resume
                source = .combined(nextUp: nextUp)
            case let (nil, nextUp?):
                // No Continue Watching row came back, so the merged row is
                // Next Up's titles alone.
                sectionId = nextUp
                source = .section
            default:
                source = .section
            }
        } else if section.sectionType == "continue_watching" || section.sectionType == "next_up" {
            if provider == .emby {
                guard (try? EmbyConnection.id(section.id)) != nil else { return nil }
            } else {
                guard section.id == section.sectionType else { return nil }
            }
            // Emby and Jellyfin's adapters find each half by type. Without a
            // Continue Watching row the merged row is Next Up alone, and
            // paging Resume would add titles Home doesn't show.
            if let merged, merged.resume == nil, let nextUp = merged.nextUp {
                sectionId = nextUp
                source = .section
            } else if merged != nil {
                source = .combined(nextUp: "next_up")
            } else {
                source = .section
            }
        } else if let parent = latestParent(section, provider: provider) {
            source = .latest(parent: parent)
        } else if provider == .emby, section.sectionType != section.id || legacyEmbyRows.contains(section.id),
                  (try? EmbyConnection.id(section.id)) != nil {
            // The server's own Home sections, and the older Home's
            // Recently Released Movies and Collections rows.
            source = .section
        } else {
            return nil
        }
        return Self(sectionId: sectionId, sectionType: section.sectionType, title: section.title,
                    seedItems: section.items, serverID: serverID, source: source)
    }

    /// The older Emby Home's rows that page by section, besides the
    /// playback and Latest rows.
    private static let legacyEmbyRows: Set<String> = ["collections", "latestmoviereleases"]

    /// The library behind an older-style Latest row, when its ID names one.
    private static func latestParent(_ section: ResolvedSection, provider: MediaServerProvider) -> String? {
        guard section.sectionType == section.id else { return nil }
        let prefixes = provider == .emby ? ["latestmedia_", "latest-"] : ["latestmedia_"]
        guard let prefix = prefixes.first(where: section.id.hasPrefix) else { return nil }
        let parent = String(section.id.dropFirst(prefix.count))
        if provider == .emby {
            guard (try? EmbyConnection.id(parent)) != nil else { return nil }
        } else {
            guard (try? JellyfinConnection.id(parent)) != nil else { return nil }
        }
        return parent
    }

    func query(offset: Int, snapshot: String?) -> [String: String] {
        query(section: sectionId, offset: offset, snapshot: snapshot)
    }

    /// `section` is only read for section sources: the merged row asks for
    /// its Next Up half by type.
    func query(section: String, offset: Int, snapshot: String?) -> [String: String] {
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
        case .section, .combined:
            var query = ["source": "section", "scope": "home", "section_id": section,
                         "offset": String(offset), "limit": String(limit)]
            query["snapshot"] = snapshot
            return query
        }
    }

    func fetch(offset: Int, snapshot: String?) async throws -> SmartHomeQuery.Page {
        try await fetch(section: sectionId, offset: offset, snapshot: snapshot)
    }

    func fetch(section: String, offset: Int, snapshot: String?) async throws -> SmartHomeQuery.Page {
        let provider = MediaServerProvider.forServerID(serverID)
        let auth = try await SmartHomeQuery.captureAuth(provider: provider)
        guard auth.account.serverId == serverID else { throw CancellationError() }
        if offset == 0, case .smart(let row) = source {
            let libraries = try await VividAPI.shared.libraries(expectedAuth: auth)
            try SmartHomeQuery.validate(row, provider: provider, libraries: libraries)
        }
        try Task.checkCancellation()
        var hasHomeRules = false
        if case .smart(let row) = source { hasHomeRules = row.filters.hasHomeRules }
        return try await SmartHomeQuery.page(query(section: section, offset: offset, snapshot: snapshot), auth: auth,
                                             hasHomeRules: hasHomeRules)
    }
}

/// Pages the merged Continue Watching and Next Up row: Continue Watching
/// to its end, then Next Up from its start. The model's offset counts every
/// card received, so Next Up's offset is what's left after Continue
/// Watching's last card. Repeats across the two are dropped by the model.
@MainActor
final class HomeRowCombinedPages {
    typealias Fetch = @MainActor (_ section: String, _ offset: Int) async throws -> SmartHomeQuery.Page

    private let resumeID: String
    private let nextUpID: String
    private let fetchSection: Fetch
    /// Where Next Up starts in the model's offsets, once Continue Watching ends.
    private var nextUpStart: Int?

    init(resumeID: String, nextUpID: String = "next_up", fetchSection: @escaping Fetch) {
        self.resumeID = resumeID
        self.nextUpID = nextUpID
        self.fetchSection = fetchSection
    }

    func fetch(offset: Int, snapshot _: String?) async throws -> SmartHomeQuery.Page {
        // A retry of a page the model threw away asks again from before
        // Next Up's start, so Continue Watching may not have ended there.
        if offset == 0 || offset < (nextUpStart ?? 0) { nextUpStart = nil }
        if nextUpStart == nil {
            let page = try await fetchSection(resumeID, offset)
            let count = page.items?.count ?? 0
            if count > 0, page.hasMore == true { return page }
            nextUpStart = offset + count
            // Continue Watching ended here, so Next Up's first page joins it.
            // The row's own Next Up cards then stay on screen instead of
            // leaving until the next page.
            let next = try await fetchSection(nextUpID, 0)
            return .init(items: (page.items ?? []) + (next.items ?? []), hasMore: next.hasMore, snapshot: nil)
        }
        return try await fetchSection(nextUpID, offset - (nextUpStart ?? 0))
    }
}

/// The titles behind one Home row. Page results never go back to Home.
@Observable @MainActor
final class HomeRowPageModel {
    let request: HomeRowPageRequest
    private(set) var items: [SectionItem]
    private(set) var isLoading = false
    private(set) var hasMore = true
    /// The last request's failure. Cards already showing stay, and `retry()`
    /// asks for the same thing again.
    private(set) var error: ErrorState?
    /// Counts the times a refresh replaced the list, however it was started,
    /// queued behind a page or not, so a page can reset what it kept.
    private(set) var replacements = 0
    /// Whether a refresh is running. Still true just after a replacement when
    /// another refresh was waiting for it.
    @ObservationIgnored private(set) var isReplacing = false

    @ObservationIgnored private var offset = 0
    @ObservationIgnored private var snapshot: String?
    @ObservationIgnored private var showsSeed = true
    /// Asked for while another request ran; each runs once that one ends.
    @ObservationIgnored private var refreshPending = false
    @ObservationIgnored private var morePending = false
    /// An edit landed during the first load, whose answer may predate it.
    @ObservationIgnored private var editedDuringFirstLoad = false
    @ObservationIgnored private var reloadThrough: Int?
    @ObservationIgnored private var failedRefresh = false
    private let isCurrent: @MainActor () -> Bool
    private let fetch: @MainActor (Int, String?) async throws -> SmartHomeQuery.Page

    convenience init(request: HomeRowPageRequest) {
        let profile = AuthService.shared.profileId
        let fetch: @MainActor (Int, String?) async throws -> SmartHomeQuery.Page
        if case .combined(let nextUp) = request.source {
            let pages = HomeRowCombinedPages(resumeID: request.sectionId, nextUpID: nextUp) { section, offset in
                try await request.fetch(section: section, offset: offset, snapshot: nil)
            }
            fetch = pages.fetch
        } else {
            fetch = request.fetch
        }
        self.init(request: request, isCurrent: {
            ServerRegistry.activeServerIDSnapshot == request.serverID && AuthService.shared.profileId == profile
        }, fetch: fetch)
    }

    init(request: HomeRowPageRequest, isCurrent: @escaping @MainActor () -> Bool,
         fetch: @escaping @MainActor (Int, String?) async throws -> SmartHomeQuery.Page) {
        self.request = request
        items = request.seedItems.filter { VividMediaType.isSupportedSectionItem($0.type) }
        self.isCurrent = isCurrent
        self.fetch = fetch
    }

    /// Takes a removed title off the page, with its show's other cards when
    /// the whole show went. The offset counts what the server sent, so paging
    /// carries on from the same place.
    func removeDismissed(_ item: SectionItem) {
        guard isCurrent() else { return }
        let show = item.dismissalSeriesID
        items.removeAll { $0.contentId == item.contentId || (show != nil && $0.dismissalSeriesID == show) }
    }

    func load() async {
        guard offset == 0 else { return }
        await refresh()
    }

    func loadMore() async {
        guard offset > 0, hasMore, error == nil else { return }
        _ = await run(replacing: false)
    }

    /// Starts the list over from its first page, as pull to refresh does.
    /// True when the page now shows what the server sent: false when the
    /// request failed, was dropped, or waits behind another one.
    @discardableResult
    func refresh() async -> Bool {
        // A cancelled call does nothing, so Try Again still covers every page.
        if !Task.isCancelled { reloadThrough = nil }
        return await run(replacing: true)
    }

    /// A changed list can move every later offset. Rebuild the loaded range
    /// from zero and publish it together so a late failure keeps the old grid.
    func refreshLoadedPages() async {
        // Nothing came from the server yet, so the row's own cards stay. Once
        // it has answered, even with nothing, its first page is asked again.
        guard !showsSeed else {
            if isLoading { editedDuringFirstLoad = true }
            return
        }
        reloadThrough = offset
        _ = await run(replacing: true)
    }

    /// Asks again for whatever failed last.
    /// True when it repeated a refresh that replaced the list.
    @discardableResult
    func retry() async -> Bool {
        if failedRefresh || offset == 0 {
            // As much of the list as the refresh that failed.
            return await run(replacing: true)
        }
        error = nil
        await loadMore()
        return false
    }

    private func run(replacing: Bool) async -> Bool {
        guard !isLoading else {
            if replacing { refreshPending = true } else { morePending = true }
            return false
        }
        var committed = await read(replacing: replacing)
        if editedDuringFirstLoad {
            editedDuringFirstLoad = false
            // Any answer counts, an empty one too. A failed load has a retry.
            if !showsSeed {
                reloadThrough = offset
                refreshPending = true
            }
        }
        // What arrived meanwhile: a refresh first, since it starts over.
        while refreshPending || morePending, !Task.isCancelled {
            if refreshPending {
                refreshPending = false
                morePending = false
                committed = await read(replacing: true) || committed
            } else {
                morePending = false
                guard offset > 0, hasMore, error == nil else { break }
                _ = await read(replacing: false)
            }
        }
        // A cancelled caller mustn't take a waiting refresh with it: run it
        // on its own, where `read` still checks the server and profile.
        if refreshPending, Task.isCancelled {
            refreshPending = false
            Task { [weak self] in await self?.run(replacing: true) }
        }
        return committed
    }

    private func read(replacing: Bool) async -> Bool {
        guard !isLoading, !Task.isCancelled, isCurrent() else { return false }
        isLoading = true
        isReplacing = replacing
        defer {
            isLoading = false
            isReplacing = false
        }
        do {
            var start = replacing ? 0 : offset
            var cursor = replacing ? nil : snapshot
            var seen = replacing ? Set<String>() : Set(items.map(\.contentId))
            // A page that arrived while this waited belongs to the range too.
            let end = replacing ? reloadThrough.map { max($0, offset) } : nil
            var replacement: [SectionItem] = []
            var emptyPages = 0
            // A page of repeats or unsupported cards has no new last card
            // to trigger another load. Look ahead as Home does, with a bound.
            while emptyPages < 3 {
                let page = try await fetch(start, cursor)
                try Task.checkCancellation()
                guard isCurrent() else { return false }
                guard let raw = page.items else { throw HTTPError.invalidResponse }
                let added = raw.filter {
                    VividMediaType.isSupportedSectionItem($0.type) && seen.insert($0.contentId).inserted
                }
                start += raw.count
                cursor = cursor ?? page.snapshot
                let more = !raw.isEmpty && page.hasMore == true
                if replacing { replacement.append(contentsOf: added) }
                if let end, more, start < end { continue }
                if added.isEmpty && more {
                    emptyPages += 1
                    if emptyPages < 3 || end == nil { continue }
                }
                // A server that can't page this row answers an empty first
                // page. Keep the row's own cards rather than showing nothing.
                // Asking again after playback keeps them too. A later refresh
                // that comes back empty does empty the page.
                if replacing, end == nil ? showsSeed : replacements == 0, added.isEmpty, !items.isEmpty {
                    showsSeed = false
                    if !refreshPending { reloadThrough = nil }
                    hasMore = false
                    error = nil
                    failedRefresh = false
                    return false
                }
                if replacing {
                    // The first page repeats the row's own cards. Keep them,
                    // so their artwork doesn't load again under the viewer.
                    let shown = showsSeed && end == nil ? Dictionary(items.map { ($0.contentId, $0) }) { first, _ in first } : [:]
                    items = replacement.map { shown[$0.contentId] ?? $0 }
                    if end != nil, !refreshPending { reloadThrough = nil }
                    showsSeed = false
                    replacements += 1
                } else {
                    items.append(contentsOf: added)
                }
                offset = start
                snapshot = cursor
                hasMore = more && emptyPages < 3
                error = nil
                failedRefresh = false
                return replacing
            }
            hasMore = false
            return false
        } catch {
            guard isCurrent(), !Task.isCancelled, !(error is CancellationError),
                  (error as? URLError)?.code != .cancelled else { return false }
            if case HTTPError.requestIdentityChanged = error { return false }
            if case HTTPError.network(let underlying) = error, (underlying as? URLError)?.code == .cancelled { return false }
            // Paging stops at the failure rather than calling the list done,
            // so the page can offer to try again.
            self.error = ErrorState(error)
            failedRefresh = replacing
            return false
        }
    }
}
