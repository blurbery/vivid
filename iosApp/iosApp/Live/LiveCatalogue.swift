import Foundation
import Observation

/// The picker's lists: collections, series, studios and networks, people.
///
/// Collections and studios come from the stores Home already keeps, so
/// showing and searching them asks the server for nothing. Series load a page
/// at a time and people through the app's own people search.
@MainActor
@Observable
final class LiveCatalogue {
    enum Status: Equatable { case loading, ready, failed }

    private(set) var candidates: [LiveCandidate] = []
    private(set) var status: Status = .loading

    @ObservationIgnored private let server: LiveServer
    @ObservationIgnored private let shelf: Shelf
    @ObservationIgnored private var kind: LiveSource.Kind = .collection
    @ObservationIgnored private var query = ""
    @ObservationIgnored private var hasShown = false
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Moves on with each list asked for, so an answer to an earlier one is
    /// dropped.
    @ObservationIgnored private var token = 0
    /// Where the series on screen carry on from. Nil when there are no more.
    @ObservationIgnored private var next: (offset: Int, snapshot: String?)?
    @ObservationIgnored private var isLoadingMore = false
    @ObservationIgnored private var looks: [String: LiveCandidate.Look] = [:]
    @ObservationIgnored private var lookUpdate: Task<Void, Never>?

    /// What the picker reads that isn't asked of the server here.
    struct Shelf: Sendable {
        var collections: @MainActor @Sendable () -> (list: [LiveCandidate], status: Status)
        var studios: @MainActor @Sendable () -> (list: [LiveCandidate], status: Status)
        /// A studio's first few titles, from the same index.
        var studio: @MainActor @Sendable (_ brandID: String) async -> LiveCandidate.Contents?
        var load: @MainActor @Sendable (LiveSource.Kind, _ force: Bool) async -> Void
        var scope: @MainActor @Sendable () -> LiveScope?
    }

    init(server: LiveServer? = nil, shelf: Shelf? = nil) {
        #if DEBUG
        if server == nil, let fixture = LiveFixture.shared {
            self.server = fixture.environment.server
            self.shelf = fixture.shelf
            return
        }
        #endif
        self.server = server ?? .live
        self.shelf = shelf ?? .live
    }

    // MARK: Showing

    /// Shows one kind, or every kind that matches when `query` isn't empty.
    func show(_ kind: LiveSource.Kind, query: String = "") {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hasShown || kind != self.kind || query != self.query else { return }
        // A kind's own list goes at once. A search keeps the last results up
        // until it has its own.
        let keepsList = !query.isEmpty && !self.query.isEmpty
        let changesSearchOnly = !query.isEmpty && query == self.query
        hasShown = true
        self.kind = kind
        self.query = query
        if !changesSearchOnly { start(keepsList: keepsList) }
    }

    func retry() { start(keepsList: false, force: true) }

    private func start(keepsList: Bool, force: Bool = false) {
        task?.cancel()
        token += 1
        next = nil
        isLoadingMore = false
        if !keepsList {
            set([])
            set(.loading)
        }
        let token = token
        task = Task {
            if query.isEmpty { await load(kind, token, force: force) } else { await search(query, token) }
        }
    }

    private func load(_ kind: LiveSource.Kind, _ token: Int, force: Bool) async {
        switch kind {
        case .collection, .studio:
            await loadShelf(kind, token, force: force)
        case .series:
            await loadSeries("", from: (0, nil), after: [], token)
        case .person:
            await answer(token) { [server, scope = shelf.scope()] in try await Self.kept.people(scope: scope, server: server) }
        }
    }

    /// One answer for the whole list.
    private func answer(_ token: Int, _ read: @escaping @Sendable () async throws -> [LiveCandidate]) async {
        do {
            let list = try await read()
            guard token == self.token else { return }
            set(list)
            set(.ready)
        } catch {
            if token == self.token, !Task.isCancelled { set(candidates.isEmpty ? .failed : .ready) }
        }
    }

    /// Home's own store fills in as it loads: a saved list first, then the
    /// server's, which Emby can take twenty seconds over.
    private func loadShelf(_ kind: LiveSource.Kind, _ token: Int, force: Bool) async {
        var playlists: [LiveCandidate] = []
        var shown: (list: [LiveCandidate], playlists: Int)?
        func show() {
            let shelf = kind == .collection ? shelf.collections() : shelf.studios()
            // Sorting hundreds of names is only worth it when they've changed.
            guard shown.map({ $0.list != shelf.list || $0.playlists != playlists.count }) ?? true else {
                if candidates.isEmpty { set(shelf.status) }
                return
            }
            shown = (shelf.list, playlists.count)
            set(Self.merged(shelf.list, playlists: playlists))
            set(candidates.isEmpty ? shelf.status : .ready)
        }
        let load = Task { await shelf.load(kind, force) }
        let server = server, scope = shelf.scope()
        async let read = kind == .collection ? try? Self.kept.playlists(scope: scope, server: server) : []
        show()
        let watch = Task {
            // A light look at two stores in memory while they load, as their
            // own observation can't be cancelled.
            while !Task.isCancelled, token == self.token {
                try? await Task.sleep(for: .milliseconds(300))
                if token == self.token, !Task.isCancelled { show() }
            }
        }
        playlists = await read ?? []
        if token == self.token { show() }
        await load.value
        watch.cancel()
        if token == self.token { show() }
    }

    /// Playlists count as collections and sit among them, A to Z, after the
    /// profile's own.
    static func merged(_ collections: [LiveCandidate], playlists: [LiveCandidate]) -> [LiveCandidate] {
        guard !playlists.isEmpty else { return collections }
        let own = collections.prefix {
            if case .collection(_, .userCollections, _) = $0.source { true } else { false }
        }
        let rest = Array(collections.dropFirst(own.count)) + playlists
        return own + rest.sorted { TitleSortOrder.compare($0.name, $1.name) == .orderedAscending }
    }

    // MARK: Series pages

    private func loadSeries(_ query: String, from place: (offset: Int, snapshot: String?), after list: [LiveCandidate], _ token: Int) async {
        do {
            let page = try await server.series(query, place.offset, place.snapshot, server.signIn())
            guard token == self.token else { return }
            next = page.hasMore ? (page.nextOffset, page.snapshot) : nil
            set(Self.unique(list + page.candidates))
            set(.ready)
        } catch {
            if token == self.token, !Task.isCancelled, candidates.isEmpty { set(.failed) }
        }
    }

    /// Called as tiles near the end appear, for lists that load in pages.
    func reached(_ candidate: LiveCandidate) {
        guard let next, !isLoadingMore, query.isEmpty, kind == .series,
              candidates.suffix(24).contains(where: { $0.id == candidate.id }) else { return }
        isLoadingMore = true
        let token = token
        task = Task {
            await loadSeries("", from: next, after: candidates, token)
            if token == self.token { isLoadingMore = false }
        }
    }

    // MARK: Search

    /// What's already on the device answers at once. Series and people from
    /// the server follow it, so nothing already on screen moves.
    private func search(_ query: String, _ token: Int) async {
        let local = (shelf.collections().list + shelf.studios().list).filter { $0.name.localizedStandardContains(query) }
        if !local.isEmpty || candidates.isEmpty {
            set(local)
            if !local.isEmpty { set(.ready) }
        }
        // Typing sends one search, not one a letter.
        guard (try? await Task.sleep(for: .milliseconds(300))) != nil, token == self.token else { return }
        let server = server, scope = shelf.scope()
        async let series = Self.answer { try await server.series(query, 0, nil, server.signIn()).candidates }
        async let people = Self.answer { try await server.people(query, server.signIn()) }
        async let playlists = Self.answer { try await Self.kept.playlists(scope: scope, server: server).filter { $0.name.localizedStandardContains(query) } }
        let answers = await (series, people, playlists)
        guard token == self.token, !Task.isCancelled else { return }
        let found = [local, answers.2, answers.0, answers.1].compactMap { $0 }.flatMap { $0 }
        set(Self.unique(found))
        set(found.isEmpty && answers.0 == nil && answers.1 == nil ? .failed : .ready)
    }

    private nonisolated static func answer(_ read: @Sendable () async throws -> [LiveCandidate]) async -> [LiveCandidate]? {
        try? await read()
    }

    // MARK: Posters

    /// A collection's stacked posters load as its tile appears, and what's in
    /// it comes with them.
    func loadPosters(for candidate: LiveCandidate) async {
        guard candidate.source.kind == .collection, candidate.contents == nil, looks[candidate.id] == nil,
              var look = try? await Self.kept.look(at: candidate.source, scope: shelf.scope(), server: server) else { return }
        // A server that leaves the total out of the page sent it with the
        // collection. A playlist's counts episodes, not titles.
        if look.contents?.count == nil, case .collection(_, let kind, _) = candidate.source, kind != .playlist {
            look.contents?.count = candidate.count
        }
        keep(look, for: candidate.id)
    }

    /// What's in a collection or a studio, for a picker that describes the
    /// tile in focus. Series and people come with theirs.
    func loadContents(for candidate: LiveCandidate) async {
        guard case .studio(let brandID) = candidate.source else { return await loadPosters(for: candidate) }
        guard candidate.contents == nil, looks[candidate.id] == nil, let contents = await shelf.studio(brandID), !Task.isCancelled else { return }
        keep(.init(contents: contents), for: candidate.id)
    }

    private func keep(_ look: LiveCandidate.Look, for id: String) {
        looks[id] = look
        // Tiles appear by the dozen, so what they brought goes up together.
        guard lookUpdate == nil else { return }
        lookUpdate = Task {
            try? await Task.sleep(for: .milliseconds(80))
            lookUpdate = nil
            set(candidates)
        }
    }

    private static let kept = Kept()

    /// Collections, people and playlists already read, for every picker opened
    /// while the app runs.
    private actor Kept {
        private struct Key: Hashable {
            let scope: LiveScope?
            let list: String
        }

        private var looks: [Key: (value: LiveCandidate.Look, readAt: Date)] = [:]
        private var lists: [Key: (value: [LiveCandidate], readAt: Date)] = [:]

        func look(at source: LiveSource, scope: LiveScope?, server: LiveServer) async throws -> LiveCandidate.Look {
            let key = Key(scope: scope, list: source.channelID)
            if let kept = looks[key], Self.isGood(kept.readAt, for: 30 * 60, kept.value.posters.map(\.url) + (kept.value.contents?.links ?? [])) {
                return kept.value
            }
            let look = try await server.look(source, server.signIn())
            looks[key] = (look, .now)
            return look
        }

        /// Working out who to offer takes a read for each of a couple of
        /// dozen films, so it's done once a day.
        func people(scope: LiveScope?, server: LiveServer) async throws -> [LiveCandidate] {
            try await list("people", for: 24 * 3600, scope) { try await server.notablePeople(server.signIn()) }
        }

        func playlists(scope: LiveScope?, server: LiveServer) async throws -> [LiveCandidate] {
            try await list("playlists", for: 5 * 60, scope) { try await server.playlists(server.signIn()) }
        }

        private func list(_ name: String, for age: TimeInterval, _ scope: LiveScope?,
                          _ read: () async throws -> [LiveCandidate]) async throws -> [LiveCandidate] {
            let key = Key(scope: scope, list: name)
            if let kept = lists[key],
               Self.isGood(kept.readAt, for: age, kept.value.flatMap { [$0.photo?.url].compactMap { $0 } + ($0.contents?.links ?? []) }) {
                return kept.value
            }
            let list = try await read()
            if !list.isEmpty { lists[key] = (list, .now) }
            return list
        }

        private static func isGood(_ readAt: Date, for age: TimeInterval, _ links: [String]) -> Bool {
            Date.now.timeIntervalSince(readAt) < age
                && links.allSatisfy { (SiloAPICompatibility.artworkExpiry($0) ?? .distantFuture) > .now }
        }
    }

    // MARK: Setting

    private func set(_ list: [LiveCandidate]) {
        let list = looks.isEmpty ? list : list.map { candidate in
            guard let look = looks[candidate.id] else { return candidate }
            var candidate = candidate
            if candidate.posters.isEmpty { candidate.posters = look.posters }
            if candidate.contents == nil { candidate.contents = look.contents }
            return candidate
        }
        if list != candidates { candidates = list }
    }

    private func set(_ status: Status) {
        if status != self.status { self.status = status }
    }

    private static func unique(_ list: [LiveCandidate]) -> [LiveCandidate] {
        var seen = Set<String>()
        return list.filter { seen.insert($0.id).inserted }
    }
}

extension LiveCatalogue.Shelf {
    static let live = LiveCatalogue.Shelf(
        collections: {
            let store = HomeCollectionsStore.shared
            store.refresh()
            let status: LiveCatalogue.Status = switch store.status {
            case .ready: .ready
            case .failed, .needsAccount: .failed
            case .idle, .loading: .loading
            }
            return (store.collections.map(LiveCandidate.init), status)
        },
        studios: {
            let store = StudiosNetworksStore.shared
            store.refresh()
            // The same brands Home offers, with enough in the library.
            let brands = StudiosNetworksStore.catalogue.filter { store.isEligible($0.id) }
            let status: LiveCatalogue.Status = switch store.status {
            case .ready: .ready
            case .failed, .needsAccount: .failed
            case .idle, .loading: .loading
            }
            return (brands.map { LiveCandidate(source: .studio(brandID: $0.id), name: $0.name, count: store.results[$0.id]?.allIDs.count) }, status)
        },
        studio: { brandID in
            // The library file on the device, so there's nothing to ask for.
            let store = StudiosNetworksStore.shared, ids = store.results[brandID]?.allIDs ?? []
            guard !ids.isEmpty else { return nil }
            let first = await store.libraryItems(Array(ids.prefix(6))).compactMap(LiveTitle.init)
            return first.isEmpty ? nil : .init(first, count: ids.count, isWhole: ids.count == first.count)
        },
        load: { kind, force in
            switch kind {
            case .collection: await HomeCollectionsStore.shared.loadIfNeeded(force: force)
            case .studio: await StudiosNetworksStore.shared.loadIfNeeded(retrying: force)
            case .series, .person: break
            }
        },
        scope: { LiveScope.current }
    )
}

#if DEBUG
extension LiveFixture {
    var shelf: LiveCatalogue.Shelf {
        let candidates = candidates
        return LiveCatalogue.Shelf(
            collections: { (candidates.filter { $0.source.kind == .collection }, .ready) },
            studios: { (candidates.filter { $0.source.kind == .studio }, .ready) },
            studio: { self.look(at: .studio(brandID: $0)).contents },
            load: { _, _ in }, scope: { LiveScope(server: "fixture", profile: "fixture") }
        )
    }
}
#endif
