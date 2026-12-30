#if os(iOS)
import SwiftUI

/// The active Silo profile's own collections, for For You. Starts from the
/// cached list so a return visit shows them straight away.
@MainActor @Observable
final class PersonalCollectionsLoader {
    private(set) var collections: [UserCollection] = []
    private(set) var groups: [CollectionGroup] = []
    private(set) var error: ErrorState?

    init() {
        if let cached = ResponseCache.shared.get(CacheKey.collections, as: CollectionsResponse.self) {
            adopt(cached)
        }
    }

    func load() async {
        error = nil
        do {
            let response = try await VividAPI.shared.collections()
            ResponseCache.shared.set(response, for: CacheKey.collections)
            adopt(response)
        } catch {
            if collections.isEmpty && groups.isEmpty { self.error = ErrorState(error) }
        }
    }

    private func adopt(_ response: CollectionsResponse) {
        collections = response.collections ?? []
        groups = response.groups ?? []
    }
}

/// For You's Collections tab: the libraries' collections and, on Silo, the
/// profile's own, grouped into User Collections and Collections. With
/// `showsPlaylists` it's the Playlists tab instead: Emby and Jellyfin's
/// video playlists, with the same cards.
struct ForYouCollectionsGrid: View {
    /// A collection and the library it belongs to (0 for Emby, Jellyfin and
    /// personal collections).
    private struct Entry: Identifiable {
        let libraryID: Int
        let collection: LibraryCollection
        var id: String { "\((collection.kind ?? .regular).rawValue):\(collection.id)" }
    }

    private struct Section: Identifiable {
        let kind: LibraryCollectionKind
        let title: LocalizedStringKey
        let entries: [Entry]
        var id: String { kind.rawValue }
    }

    /// The libraries the page's row already shows. Silo's Collections reads
    /// each one's collections. Required, so a caller can't leave them out
    /// and bring back a library list request on every visit.
    let libraries: [Library]
    let filter: PersonalListFilter
    var showsPlaylists = false
    /// Clears the filter from the "No collections match" state.
    var onClearFilters: (() -> Void)? = nil

    @State private var personal = PersonalCollectionsLoader()
    @State private var entries: [Entry] = []
    @State private var isLoading = true
    @State private var isRefreshing = false
    @State private var error: ErrorState?
    /// Emby and Jellyfin loads: the newest started, and the newest on screen.
    @State private var latestNativeLoad = 0
    @State private var shownNativeLoad = 0
    /// The newest Silo load started. An older one still running leaves the
    /// spinner and the outcome to it.
    @State private var latestSiloLoad = 0
    @State private var gridWidth: CGFloat = 0
    @Environment(\.forYouPageTabs) private var pageTabs
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private let spacing: CGFloat = 12

    var body: some View {
        let sections = visibleSections
        let activeFilter = filter.limited(to: choices)
        ScrollView {
            pageTabs
            LazyVStack(spacing: 24) {
                ForEach(sections) { section in
                    sectionView(section)
                }
                if isLoading && !isRefreshing && !sections.isEmpty {
                    ProgressView().tint(.white)
                }
                if let error {
                    ErrorView(state: error, onRetry: { Task { await load() } })
                } else if !isLoading && sections.isEmpty {
                    if showsPlaylists {
                        if activeFilter.isActive {
                            clearable(EmptyStateView(icon: "line.3.horizontal.decrease", title: "No playlists match these filters"))
                        } else {
                            EmptyStateView(icon: "square.stack", title: "No playlists", subtitle: "Your playlists will appear here.")
                        }
                    } else if activeFilter.isActive {
                        clearable(EmptyStateView(icon: "line.3.horizontal.decrease", title: "No collections match these filters"))
                    } else {
                        EmptyStateView(icon: "square.stack", title: "No collections", subtitle: "Your collections will appear here.")
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
            .padding(16)
        }
        .duoRefreshLayout()
        .reportsPageChromeScroll()
        .overlay {
            if isLoading && !isRefreshing && sections.isEmpty && error == nil { MobilePageLoadingDots() }
        }
        .vividBackground()
        .refreshable { await refresh() }
        .task(id: Self.reloadKey(
            libraries: libraries,
            readsLibraries: !showsPlaylists && !MediaServerProvider.active.usesNativeUser
        )) { await load() }
    }

    private func sectionView(_ section: Section) -> some View {
        let columns = columnCount
        let cardWidth = cardWidth(columns: columns)
        return VStack(alignment: .leading, spacing: 12) {
            Text(section.title)
                .vividFont(size: 12, weight: .regular, design: .monospaced)
                .tracking(12 * 0.26)
                .textCase(.uppercase)
                .foregroundStyle(Color.vividOnSurface.opacity(0.38))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: columns), spacing: 16) {
                ForEach(section.entries) { entry in
                    NavigationLink(value: Route.libraryCollection(
                        libraryId: entry.libraryID,
                        collectionId: entry.collection.id,
                        title: entry.collection.name,
                        kind: entry.collection.kind ?? section.kind
                    )) {
                        ForYouCollectionCard(collection: entry.collection, width: cardWidth)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(libraryCollectionAccessibilityLabel(entry.collection))
                    .addToLiveMenu({ LiveCandidate(collection: entry.collection, libraryID: entry.libraryID) }) {
                        router.navigate(to: .libraryCollection(
                            libraryId: entry.libraryID,
                            collectionId: entry.collection.id,
                            title: entry.collection.name,
                            kind: entry.collection.kind ?? section.kind
                        ))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: What shows

    /// Playlists only have A–Z.
    private var choices: PersonalListFilter.Choices {
        showsPlaylists ? [] : .collections
    }

    private var visibleSections: [Section] {
        let activeFilter = filter.limited(to: choices)
        if showsPlaylists { return playlistSections(activeFilter) }
        let profileID = ServerRegistry.shared.activeProfileId
        let personalIDs = Set(personal.collections.map(\.id))

        var shown: [Entry] = []
        if MediaServerProvider.active == .silo, activeFilter.source == .all || activeFilter.source == .mine {
            shown += personal.collections.map {
                Entry(
                    libraryID: HomeCollection.personalLibraryID,
                    collection: LibraryCollection(personal: $0, profileID: profileID)
                )
            }
        }
        shown += entries.filter { entry in
            let kind = entry.collection.kind ?? .regular
            if kind == .userCollections && personalIDs.contains(entry.collection.id) { return false }
            return activeFilter.matchesCollection(
                kind: kind,
                creatorProfileID: entry.collection.creatorProfileId,
                activeProfileID: profileID
            )
        }
        if let letter = activeFilter.namePrefix {
            shown = shown.filter { TitleSortOrder.name($0.collection.name, startsWith: letter) }
        }

        let ordered: (Entry, Entry) -> Bool = { lhs, rhs in
            switch TitleSortOrder.compare(lhs.collection.name, rhs.collection.name) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: lhs.collection.id < rhs.collection.id
            }
        }
        let layout: [(LibraryCollectionKind, LocalizedStringKey)] = [
            (.userCollections, "User Collections"),
            (.regular, "Collections"),
        ]
        return layout.compactMap { kind, title in
            let members = shown.filter { ($0.collection.kind ?? .regular) == kind }.sorted(by: ordered)
            return members.isEmpty ? nil : Section(kind: kind, title: title, entries: members)
        }
    }

    /// The playlists, A to Z like collections, in one section.
    private func playlistSections(_ activeFilter: PersonalListFilter) -> [Section] {
        var shown = entries
        if let letter = activeFilter.namePrefix {
            shown = shown.filter { TitleSortOrder.name($0.collection.name, startsWith: letter) }
        }
        shown.sort { lhs, rhs in
            switch TitleSortOrder.compare(lhs.collection.name, rhs.collection.name) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: lhs.collection.id < rhs.collection.id
            }
        }
        return shown.isEmpty ? [] : [Section(kind: .playlist, title: "Playlists", entries: shown)]
    }

    private var usesDuoWideLayout: Bool { PhoneDuo.usesWideLayout(horizontalSizeClass) }
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private var columnCount: Int {
        if usesDuoWideLayout { return AdaptiveColumns.duoPosterCount(containerWidth: gridWidth, spacing: spacing) }
        if isPad { return AdaptiveColumns.tabletPosterCount(containerWidth: gridWidth, spacing: spacing) }
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        return horizontalSizeClass == .regular && !isPhone ? 5 : 3
    }

    private func cardWidth(columns: Int) -> CGFloat {
        if usesDuoWideLayout { return AdaptiveColumns.duoPosterWidth(containerWidth: gridWidth, spacing: spacing) }
        if isPad { return AdaptiveColumns.tabletPosterWidth(containerWidth: gridWidth, spacing: spacing) }
        return AdaptiveColumns.fittedPosterWidth(
            containerWidth: gridWidth, columnCount: columns, spacing: spacing, maximumWidth: nil
        )
    }

    // MARK: Loading

    private func clearable(_ view: EmptyStateView) -> EmptyStateView {
        guard let onClearFilters else { return view }
        return view.action("Clear filters", systemImage: "xmark.circle", perform: onClearFilters)
    }

    private func load() async {
        if showsPlaylists {
            await loadPlaylists()
        } else if MediaServerProvider.active.usesNativeUser {
            await loadNativeCollections()
        } else {
            await loadSiloCollections()
        }
    }

    /// Emby and Jellyfin answer with every box set in one list.
    private func loadNativeCollections() async {
        isLoading = true
        error = nil
        // Supplies the item counts Emby leaves out of its list.
        Task { await HomeCollectionsStore.shared.loadIfNeeded() }
        latestNativeLoad += 1
        let load = latestNativeLoad
        defer { if load == latestNativeLoad { isLoading = false } }

        if let cached = ResponseCache.shared.get(CacheKey.nativeCollections, as: [LibraryCollection].self) {
            entries = cached.map { Entry(libraryID: 0, collection: $0) }
            isLoading = false
        }
        do {
            let response: LibraryCollectionsWireResponse = try await HTTPClient.shared.get("/api/v1/collections")
            guard load > shownNativeLoad else { return }
            shownNativeLoad = load
            ResponseCache.shared.set(response.collections, for: CacheKey.nativeCollections)
            entries = response.collections.map { Entry(libraryID: 0, collection: $0) }
            error = nil
        } catch {
            if load == latestNativeLoad, shownNativeLoad < load, entries.isEmpty {
                self.error = ErrorState(error)
            }
        }
    }

    /// Emby and Jellyfin's video playlists, in one list. Silo has none.
    private func loadPlaylists() async {
        guard MediaServerProvider.active.supportsPlaylists else {
            entries = []
            isLoading = false
            return
        }
        isLoading = true
        error = nil
        latestNativeLoad += 1
        let load = latestNativeLoad
        defer { if load == latestNativeLoad { isLoading = false } }

        if let cached = ResponseCache.shared.get(CacheKey.playlists, as: [LibraryCollection].self) {
            entries = cached.map { Entry(libraryID: 0, collection: $0) }
            isLoading = false
        }
        do {
            let playlists = try await VividAPI.shared.playlists()
            // A server or account switch cancels this view's task, so an
            // answer from the account before it never fills the cache.
            guard load > shownNativeLoad, !Task.isCancelled else { return }
            shownNativeLoad = load
            ResponseCache.shared.set(playlists, for: CacheKey.playlists)
            entries = playlists.map { Entry(libraryID: 0, collection: $0) }
            error = nil
        } catch {
            if load == latestNativeLoad, shownNativeLoad < load, entries.isEmpty {
                self.error = ErrorState(error)
            }
        }
    }

    /// Silo: each movie, series and mixed library's collections, fetched
    /// together, alongside the profile's own collections.
    private func loadSiloCollections(refreshingLibraries: Bool = false) async {
        isLoading = true
        error = nil
        latestSiloLoad += 1
        let load = latestSiloLoad
        defer { if load == latestSiloLoad { isLoading = false } }
        async let personalLoad: Void = personal.load()

        let libraries: [Library]
        do {
            libraries = try await Self.collectionLibraries(shown: self.libraries, refreshing: refreshingLibraries) {
                try await StartupContentPrefetcher.fetchUserLibraries().libraries
            }
        } catch {
            await personalLoad
            // A replaced or cancelled load reports nothing.
            guard load == latestSiloLoad, !Task.isCancelled else { return }
            if entries.isEmpty && personal.collections.isEmpty {
                self.error = ErrorState(error)
            } else {
                self.error = nil
            }
            return
        }

        // A newer load has its own libraries to show.
        guard load == latestSiloLoad else { return }
        var sectionsByLibrary: [Int: [LibraryCollectionSection]] = [:]
        for library in libraries {
            if let cached = ResponseCache.shared.get(Self.cacheKey(library.id), as: [LibraryCollectionSection].self) {
                sectionsByLibrary[library.id] = cached
            }
        }
        publish(libraries: libraries, sections: sectionsByLibrary)

        var firstFailure: Error?
        await withTaskGroup(of: (Int, Result<[LibraryCollectionSection], Error>).self) { group in
            for library in libraries {
                let id = library.id
                group.addTask {
                    do {
                        return (id, .success(try await VividAPI.shared.visibleLibraryCollections(libraryId: id).resolvedSections))
                    } catch {
                        return (id, .failure(error))
                    }
                }
            }
            for await (id, result) in group {
                // An older load's answers never replace a newer load's list.
                guard !Task.isCancelled, load == latestSiloLoad else { continue }
                switch result {
                case .success(let sections):
                    sectionsByLibrary[id] = sections
                    ResponseCache.shared.set(sections, for: Self.cacheKey(id))
                    publish(libraries: libraries, sections: sectionsByLibrary)
                case .failure(let failure):
                    if firstFailure == nil { firstFailure = failure }
                }
            }
        }

        await personalLoad
        guard load == latestSiloLoad, !Task.isCancelled else { return }
        if entries.isEmpty && personal.collections.isEmpty {
            error = firstFailure.map { ErrorState($0) } ?? personal.error
        } else {
            error = nil
        }
    }

    /// A pull to refresh. On Silo's Collections it also looks for libraries
    /// added on the server.
    private func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        if showsPlaylists || MediaServerProvider.active.usesNativeUser {
            await load()
        } else {
            await loadSiloCollections(refreshingLibraries: true)
        }
    }

    /// The movie, series and mixed libraries whose collections are read:
    /// the ones the page already shows. A page with none yet asks the server
    /// for the list, and so does a pull to refresh, which keeps the ones
    /// shown when that fails. Asking on every visit also handed the answer
    /// to the library row, and since Silo signs each library's artwork link
    /// afresh in every answer, the row loaded its artwork again each time
    /// Collections opened.
    static func collectionLibraries(
        shown: [Library],
        refreshing: Bool = false,
        fetch: () async throws -> [Library]
    ) async throws -> [Library] {
        let known: [Library]
        if shown.isEmpty {
            known = try await fetch()
        } else if refreshing {
            known = (try? await fetch()) ?? shown
        } else {
            known = shown
        }
        return known.filter { $0.isMovieLibrary || $0.isSeriesLibrary || $0.isMixedLibrary }
    }

    /// What reloads the page while it is open: which libraries the row
    /// shows, when the page reads them (Silo's Collections). A library
    /// added or removed reloads it; a re-signed artwork link doesn't.
    static func reloadKey(libraries: [Library], readsLibraries: Bool) -> [Int] {
        readsLibraries ? libraries.map(\.id) : []
    }

    /// Libraries in order, then their sections and collections in order; the
    /// first copy of a collection wins.
    private func publish(libraries: [Library], sections: [Int: [LibraryCollectionSection]]) {
        var seen = Set<String>()
        var published: [Entry] = []
        for library in libraries {
            for section in sections[library.id] ?? [] {
                for collection in section.collections {
                    let entry = Entry(libraryID: library.id, collection: collection)
                    if seen.insert(entry.id).inserted { published.append(entry) }
                }
            }
        }
        entries = published
    }

    private static func cacheKey(_ libraryID: Int) -> String { "library:\(libraryID):collections" }
}

/// A collection's poster with its title count badge, sized like a poster card.
/// Search shows it too.
struct ForYouCollectionCard: View {
    let collection: LibraryCollection
    let width: CGFloat

    private var height: CGFloat { width * VividTheme.posterCardHeight / VividTheme.posterCardWidth }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .bottomTrailing) {
                poster
                if let badge = libraryCollectionCountBadge(collection) {
                    Text(badge)
                        .font(.vividSmall)
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.65))
                        .clipShape(Capsule())
                        .padding(8)
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: VividTheme.smallCornerRadius))

            if TVHomeCardPreferences.shared.presentation.caption.showsTitle {
                Text(collection.name)
                    .homePosterTitleStyle()
            }
        }
        .frame(width: width, alignment: .leading)
    }

    @ViewBuilder
    private var poster: some View {
        if let url = collection.posterUrl, !url.isEmpty {
            AsyncImageView(
                url: url,
                thumbhash: collection.posterThumbhash,
                targetSize: CGSize(width: width, height: height),
                contentMode: .fill
            )
            .frame(width: width, height: height)
            .clipped()
        } else {
            ZStack {
                Color.vividSurfaceVariant
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Color.vividSecondaryText)
            }
            .frame(width: width, height: height)
        }
    }
}
#endif
