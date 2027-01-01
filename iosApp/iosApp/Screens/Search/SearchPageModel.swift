import Foundation
import Observation

/// The kinds of title Search can be limited to, and live channels, which are
/// never among the titles.
enum SearchMediaType: String, CaseIterable, Identifiable {
    case all
    case movie
    case series
    /// Only offered with a playlist in Live.
    case live

    var id: Self { self }

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .movie: String(localized: "Movies")
        case .series: String(localized: "Series")
        case .live: String(localized: "Live")
        }
    }

    /// The catalogue's `type` value.
    var queryValue: String {
        switch self {
        case .all, .live: "video"
        case .movie: "movie"
        case .series: "series"
        }
    }
}

/// Search's results, built from the on-device library index and the
/// server's catalogue. Strong index matches show at once; the server's
/// titles, the weaker matches and the query's pieces follow as they arrive.
@Observable
@MainActor
final class SearchViewModel {
    typealias CatalogFetch = ([String: String]) async throws -> CatalogResponse
    /// Asks for one of the query's pieces, several at a time.
    typealias PieceFetch = @Sendable ([String: String]) async throws -> CatalogResponse
    typealias PeopleFetch = (String) async throws -> [PersonSearchResult]
    /// The library index to search, and the saved library's details for the
    /// content IDs it finds.
    typealias LibraryIndex = @MainActor () -> LibrarySearchIndex?
    typealias LibraryItems = ([String]) async -> [BrowseItem]
    /// The collections, playlists, studios and networks there are to match.
    typealias KnownGroups = @MainActor () -> [SearchGroup]

    var query = ""
    var mediaType: SearchMediaType = .all
    private(set) var results: [BrowseItem] = []
    private(set) var isSearching = false
    private(set) var error: ErrorState?
    var loadMoreFailed: Bool { error != nil && hasMore }
    var showingSavedResults: Bool { error != nil && !hasMore && !results.isEmpty }
    private(set) var hasSearched = false
    private(set) var hasMore = false
    private(set) var displayedTotal = 0
    /// The other saved profiles' titles for this search, in saved order,
    /// each shown as a row under these results. Only profiles that found
    /// something are here.
    private(set) var otherProfiles: [OtherProfileResults] = []
    /// The query that found `otherProfiles`.
    private(set) var otherProfilesQuery = ""
    /// The people whose names match the search, for the People row above
    /// the titles. Empty when nobody matches or the search failed.
    private(set) var people: [PersonSearchResult] = []
    /// The query that found `people`.
    @ObservationIgnored private(set) var peopleQuery = ""
    /// The collections, playlists, studios and networks whose names match,
    /// for the row above People. Worked out on the device once per search,
    /// before anything is asked of the server, so the row is in place before
    /// the titles under it and never changes while they arrive (`groupListsDidLoad`).
    private(set) var groups: [SearchGroup] = []
    /// The query that found `groups`.
    @ObservationIgnored private(set) var groupsQuery = ""
    /// The text that found the results on screen, which Recent Searches
    /// keeps when one is opened. It changes only when a new search's results
    /// are shown, so a newer query still loading never takes the place of
    /// the one the tapped result came from. Blank until results are shown,
    /// and again when the field is cleared.
    @ObservationIgnored private(set) var searchedQuery = ""
    /// The text of the search in progress, until its results are shown.
    @ObservationIgnored private var runningQuery = ""

    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var nextOffset = 0
    /// Moves on with every change of query or type, so older work can tell
    /// it has been replaced.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var serverTotal: Int?
    @ObservationIgnored private var list = SearchResultList()
    /// The other saved profiles' search, run beside this profile's so it
    /// never holds up the grid.
    @ObservationIgnored private var otherProfileSearch: Task<Void, Never>?
    /// The people search, run beside the title search so it never holds up
    /// the grid.
    @ObservationIgnored private var peopleSearch: Task<Void, Never>?
    private let fetchCatalog: CatalogFetch
    private let fetchPiece: PieceFetch
    private let fetchPeople: PeopleFetch
    private let libraryIndex: LibraryIndex
    private let libraryItems: LibraryItems
    private let knownGroups: KnownGroups
    /// Whether the other saved profiles are searched too. The app's own
    /// setting unless a test supplies one.
    private let otherProfileSettings: OtherProfileSearchSettings

    // The defaults are `@Sendable`, as `PersonPageModel`'s are, because
    // complete concurrency checking rejects a non-Sendable default that
    // calls another actor from a main-actor initialiser.
    init(
        fetchCatalog: @escaping CatalogFetch = { @Sendable in try await VividAPI.shared.catalog(query: $0) },
        fetchPiece: @escaping PieceFetch = { try await VividAPI.shared.catalog(query: $0) },
        fetchPeople: @escaping PeopleFetch = { @Sendable in try await VividAPI.shared.searchPeople($0) },
        libraryIndex: @escaping LibraryIndex = { @MainActor in StudiosNetworksStore.shared.searchIndex() },
        libraryItems: @escaping LibraryItems = { @Sendable in await StudiosNetworksStore.shared.libraryItems($0) },
        knownGroups: @escaping KnownGroups = { @MainActor in SearchGroups.known() },
        otherProfileSettings: OtherProfileSearchSettings = .shared
    ) {
        self.fetchCatalog = fetchCatalog
        self.fetchPiece = fetchPiece
        self.fetchPeople = fetchPeople
        self.libraryIndex = libraryIndex
        self.libraryItems = libraryItems
        self.knownGroups = knownGroups
        self.otherProfileSettings = otherProfileSettings
    }

    private static let pageSize = 60
    private nonisolated static let pieceLimit = 100
    private nonisolated static let indexLimit = 100
    private static let artworkRefreshLimit = 3

    nonisolated static func pieceQuery(_ piece: String, type: String) -> [String: String] {
        [
            "source": "query",
            "q": piece,
            "type": type,
            "limit": String(pieceLimit),
            "offset": "0",
        ]
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespaces)
    }

    var isQueryBlank: Bool { trimmedQuery.isEmpty }

    func queryDidChange() {
        debounce?.cancel()
        otherProfileSearch?.cancel()
        peopleSearch?.cancel()
        generation += 1
        guard !isQueryBlank else {
            reset()
            return
        }
        // Channels are found on the device, so the server isn't asked. It is
        // once a kind of title is chosen.
        guard mediaType != .live else { return }
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await self?.search(reset: true)
        }
    }

    func mediaTypeDidChange() async {
        debounce?.cancel()
        otherProfileSearch?.cancel()
        generation += 1
        guard !isQueryBlank, mediaType != .live else { return }
        await search(reset: true)
    }

    func loadMore() async {
        guard hasMore, !isSearching else { return }
        await search(reset: false)
    }

    /// Turning the setting off clears the other profiles' rows at once;
    /// turning it on searches them for the query already shown.
    func otherProfilesSettingDidChange() {
        guard !isQueryBlank else {
            otherProfileSearch?.cancel()
            otherProfiles = []
            return
        }
        searchOtherProfiles(trimmedQuery, type: mediaType.queryValue, token: generation)
    }

    /// Starts loading the library index and the lists the first search
    /// matches, for any that aren't kept yet.
    func warmUp() {
        Task { [weak self] in
            await SearchGroups.warmUp()
            #if os(iOS)
            self?.groupListsDidLoad()
            // Studios and networks can still be on their way.
            await StudiosNetworksStore.shared.loadIfNeeded()
            self?.groupListsDidLoad()
            #endif
        }
        Task { @MainActor in
            _ = StudiosNetworksStore.shared.searchIndex()
        }
    }

    /// The lists arrived after a search had looked in them, as when Search
    /// is the first thing opened, so that search looks again. Never on Apple
    /// TV, where focus could be on anything under the row: the next letter
    /// typed looks in the new lists.
    func groupListsDidLoad() {
        guard !groupsQuery.isEmpty, groupsQuery == trimmedQuery else { return }
        let found = SearchGroups.matches(groupsQuery, in: knownGroups())
        if found != groups { groups = found }
    }

    func search(reset isReset: Bool) async {
        let text = trimmedQuery
        guard !text.isEmpty else {
            reset()
            return
        }
        if !isReset && !hasMore { return }
        // A next page continues the results on screen. While a new query
        // waits out the debounce, those results' offset doesn't apply to it.
        if !isReset && text != searchedQuery { return }
        if isReset { generation += 1 }
        let token = generation
        let offset = isReset ? 0 : nextOffset
        let type = mediaType.queryValue
        if isReset {
            runningQuery = text
            searchOtherProfiles(text, type: type, token: token)
            searchPeople(text, token: token)
        }
        isSearching = true
        error = nil

        var indexMatches: [LibrarySearchIndex.Match] = []
        /// The matches' details, read from the saved library.
        var matchedItems: [String: BrowseItem] = [:]
        var startedList = false
        if isReset {
            let index = libraryIndex()
            let types: Set<String>? = mediaType == .all ? nil : [type]
            indexMatches = await Task.detached(priority: .userInitiated) {
                index?.search(text, types: types, limit: Self.indexLimit) ?? []
            }.value
            guard isCurrent(token) else { return }
            let found = SearchGroups.matches(text, in: knownGroups())
            if found != groups { groups = found }
            groupsQuery = text
            for item in await libraryItems(indexMatches.map(\.contentId)) {
                matchedItems[item.contentId] = item
            }
            guard isCurrent(token) else { return }
            let strong = indexMatches.filter(\.isStrong).compactMap { matchedItems[$0.contentId] }
            if !strong.isEmpty {
                list = SearchResultList()
                list.append(strong)
                serverTotal = nil
                hasMore = false
                nextOffset = 0
                show()
                hasSearched = true
                startedList = true
            }
        }
        let weaker = indexMatches.filter { !$0.isStrong && $0.tier != .initials }.compactMap { matchedItems[$0.contentId] }
        // Titles found by their initials go after everything that matches the
        // query's letters, the pieces' finds included.
        let byInitials = indexMatches.filter { $0.tier == .initials }.compactMap { matchedItems[$0.contentId] }
        let usesPieces = isReset && !indexMatches.contains(where: \.matchesAsTyped)
        async let pieceItems = Self.pieceResults(
            usesPieces ? SearchMatching.pieces(of: text) : [],
            type: type,
            query: text,
            fetch: fetchPiece
        )

        var serverItems: [BrowseItem]?
        do {
            let response = try await fetchCatalog([
                "source": "query",
                "q": text,
                "limit": String(Self.pageSize),
                "offset": String(offset),
                "type": type,
            ])
            guard isCurrent(token) else { return }
            let kept = response.items.filter { VividMediaType.isSupportedSectionItem($0.type) }
            if isReset && !startedList { list = SearchResultList() }
            list.merge(kept)
            list.append(weaker)
            nextOffset = offset + response.items.count
            serverTotal = response.total
            hasMore = response.hasMore ?? false
            show()
            hasSearched = true

            if isReset {
                let found = await pieceItems
                guard isCurrent(token) else { return }
                list.append(found)
                if usesPieces, !SearchMatching.hasMatch(in: list.items, query: text) {
                    let splitItems = await Self.pieceResults(SearchMatching.splits(of: text), type: type, query: text, fetch: fetchPiece)
                    guard isCurrent(token) else { return }
                    list.append(splitItems)
                }
                list.append(byInitials)
                show()
                serverItems = kept
            }
        } catch {
            guard isCurrent(token) else { return }
            self.error = ErrorState(error)
            if isReset {
                if !startedList { list = SearchResultList() }
                list.append(weaker)
                list.append(byInitials)
                serverTotal = nil
                hasMore = false
                show()
                hasSearched = true
            }
        }

        isSearching = false
        if let serverItems, !indexMatches.isEmpty {
            let matched = (indexMatches.filter(\.isStrong) + indexMatches.filter { !$0.isStrong })
                .compactMap { matchedItems[$0.contentId] }
            await refreshArtwork(from: matched, excluding: serverItems, type: type, token: token)
        }
    }

    private func isCurrent(_ token: Int) -> Bool {
        !Task.isCancelled && token == generation
    }

    /// Searches the other saved profiles for a new query or type. The rows
    /// from the last search go when the new search starts, and each new row
    /// is added at the end as soon as its profile answers, so a slow server
    /// only holds back its own row and a shown row never moves.
    /// While a new query waits out the debounce the old rows stay, so their
    /// headers search with `otherProfilesQuery`, the query that found them.
    private func searchOtherProfiles(_ text: String, type: String, token: Int) {
        otherProfileSearch?.cancel()
        otherProfileSearch = nil
        otherProfiles = []
        otherProfilesQuery = text
        guard otherProfileSettings.isEnabled else { return }
        otherProfileSearch = Task { [weak self] in
            await OtherProfileSearch.searchAll(query: text, type: type) { row in
                guard let self, self.isCurrent(token), let row = Self.withoutRepeats(row) else { return }
                self.otherProfiles.append(row)
            }
        }
    }

    /// Searches people by name beside the titles, for the People row. The
    /// row from the last search stays until this one answers, as the titles
    /// do. An answer for a replaced query or type is dropped, and a failure
    /// only empties the row, with no error and the titles untouched.
    private func searchPeople(_ text: String, token: Int) {
        peopleSearch?.cancel()
        peopleSearch = Task { [weak self] in
            guard let fetch = self?.fetchPeople else { return }
            var found: [PersonSearchResult]
            do {
                found = try await fetch(text)
            } catch {
                found = []
            }
            guard let self, self.isCurrent(token) else { return }
            var seen = Set<Int>()
            found = found.filter { seen.insert($0.id).inserted }
            self.people = found
            self.peopleQuery = text
        }
    }

    /// The row with each title only once, since a row's cards are told apart
    /// by content ID, or nil when nothing is left.
    private static func withoutRepeats(_ row: OtherProfileResults) -> OtherProfileResults? {
        var seen = Set<String>()
        var row = row
        row.items = row.items.filter { seen.insert($0.contentId).inserted }
        return row.items.isEmpty ? nil : row
    }

    private func show() {
        searchedQuery = runningQuery
        results = list.items
        displayedTotal = hasMore ? max(serverTotal ?? 0, results.count) : results.count
    }

    private func reset() {
        searchedQuery = ""
        runningQuery = ""
        list = SearchResultList()
        results = []
        isSearching = false
        error = nil
        hasSearched = false
        hasMore = false
        displayedTotal = 0
        serverTotal = nil
        nextOffset = 0
        otherProfileSearch?.cancel()
        otherProfileSearch = nil
        otherProfiles = []
        peopleSearch?.cancel()
        peopleSearch = nil
        people = []
        peopleQuery = ""
        groups = []
        groupsQuery = ""
    }

    /// Titles found through the query's pieces: every piece is asked for at
    /// once, then the titles holding the whole query are kept.
    private nonisolated static func pieceResults(
        _ pieces: [String], type: String, query: String, fetch: @escaping PieceFetch
    ) async -> [BrowseItem] {
        guard !pieces.isEmpty else { return [] }
        let pages = await withTaskGroup(of: (Int, [BrowseItem]).self) { group in
            for (position, piece) in pieces.enumerated() {
                group.addTask {
                    let response = try? await fetch(pieceQuery(piece, type: type))
                    return (position, response?.items ?? [])
                }
            }
            var pages = Array(repeating: [BrowseItem](), count: pieces.count)
            for await (position, items) in group {
                pages[position] = items
            }
            return pages
        }
        return SearchMatching.matches(in: pages, query: query)
            .filter { VividMediaType.isSupportedSectionItem($0.type) }
    }

    /// The index can hold signed artwork links that are about to expire.
    /// Asks the server again for a few of those titles and swaps in its cards.
    private func refreshArtwork(
        from ordered: [BrowseItem],
        excluding serverItems: [BrowseItem],
        type: String,
        token: Int
    ) async {
        let served = Set(serverItems.map(\.contentId))
        let soon = Date().addingTimeInterval(60)
        var titles: [String] = []
        for item in ordered {
            guard !served.contains(item.contentId), !titles.contains(item.title),
                  let poster = item.posterUrl,
                  let expiry = SiloAPICompatibility.artworkExpiry(poster), expiry < soon else { continue }
            titles.append(item.title)
            if titles.count == Self.artworkRefreshLimit { break }
        }
        guard !titles.isEmpty else { return }
        let refreshed = await withTaskGroup(of: [BrowseItem].self) { group in
            for title in titles {
                group.addTask {
                    (try? await VividAPI.shared.catalog(query: Self.pieceQuery(title, type: type)))?.items ?? []
                }
            }
            var items: [BrowseItem] = []
            for await found in group {
                items += found
            }
            return items
        }
        guard isCurrent(token) else { return }
        list.replace(refreshed)
        show()
    }
}
