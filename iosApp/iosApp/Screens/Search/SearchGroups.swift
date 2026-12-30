import Foundation

/// A collection, playlist, studio or network whose name matches a search.
enum SearchGroup: Identifiable, Equatable {
    /// A server or personal collection, or an Emby or Jellyfin playlist.
    case collection(HomeCollection)
    case brand(StudioNetworkBrand)

    var id: String {
        switch self {
        case .collection(let entry): "\((entry.collection.kind ?? .regular).rawValue):\(entry.id)"
        case .brand(let brand): "brand:\(brand.id)"
        }
    }

    var name: String {
        switch self {
        case .collection(let entry): entry.collection.name
        case .brand(let brand): brand.name
        }
    }

    /// Every name it answers to. A server can tag a brand with an older name.
    fileprivate var names: [String] {
        switch self {
        case .collection(let entry): [entry.collection.name]
        case .brand(let brand): [brand.name] + brand.libraryNames
        }
    }

    var route: Route {
        switch self {
        case .collection(let entry):
            .libraryCollection(libraryId: entry.libraryID, collectionId: entry.id,
                               title: entry.collection.name, kind: entry.collection.kind ?? .regular)
        case .brand(let brand): .studioNetwork(brandId: brand.id)
        }
    }
}

/// Finds collections, playlists, studios and networks by name for Search, on
/// the device, in the lists Vivid already keeps for the active profile. Each
/// list holds only what the server let that profile see.
@MainActor
enum SearchGroups {
    nonisolated static let limit = 20

    /// What there is to match, for the active server and profile only.
    /// Collections first, then playlists, then studios and networks that have
    /// a title in the library.
    static func known() -> [SearchGroup] {
        var groups = HomeCollectionsStore.shared.currentCollections.map(SearchGroup.collection)
        if MediaServerProvider.active.supportsPlaylists,
           let playlists = ResponseCache.shared.get(CacheKey.playlists, as: [LibraryCollection].self) {
            groups += playlists.map { .collection(HomeCollection(collection: $0, libraryID: 0)) }
        }
        if let server = ServerRegistry.shared.activeServerId {
            let matches = StudiosNetworksStore.shared.pickerMatches(
                serverID: server, profileID: AuthService.shared.profileId
            )
            groups += StudiosNetworksStore.catalogue.filter { matches[$0.id]?.isEmpty == false }.map(SearchGroup.brand)
        }
        return groups
    }

    /// Reads the lists once if Home or Library hasn't yet. Typing never does.
    static func warmUp() async {
        async let collections: Void = HomeCollectionsStore.shared.loadIfNeeded()
        async let playlists: Void = loadPlaylists()
        _ = await (collections, playlists)
    }

    private static func loadPlaylists() async {
        guard MediaServerProvider.active.supportsPlaylists, let scope = VividCacheScope.current,
              ResponseCache.shared.get(CacheKey.playlists, as: [LibraryCollection].self) == nil,
              let playlists = try? await VividAPI.shared.playlists(),
              scope == VividCacheScope.current else { return }
        ResponseCache.shared.set(playlists, for: CacheKey.playlists)
    }

    /// The groups whose name holds the query's words, best first: the whole
    /// name, then names that start with it, then the rest, each A to Z. A
    /// word matches from its start, so "art" doesn't find Marvel.
    nonisolated static func matches(_ query: String, in groups: [SearchGroup], limit: Int = limit) -> [SearchGroup] {
        let wanted = SearchMatching.key(query)
        guard !wanted.isEmpty else { return [] }
        let words = SearchMatching.words(of: query)
        let ranked = groups.compactMap { group -> (rank: Int, group: SearchGroup)? in
            group.names.compactMap { rank($0, key: wanted, words: words) }.min().map { ($0, group) }
        }
        return ranked.sorted { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            switch TitleSortOrder.compare(lhs.group.name, rhs.group.name) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return lhs.group.id < rhs.group.id
            }
        }.prefix(limit).map(\.group)
    }

    nonisolated private static func rank(_ name: String, key wanted: String, words: [String]) -> Int? {
        let nameWords = SearchMatching.words(of: name)
        let joined = nameWords.joined()
        if joined == wanted { return 0 }
        if joined.hasPrefix(wanted) { return 1 }
        // From the start of any word, whatever spacing or punctuation is
        // between them, so "spiderman" finds The Spider-Man Collection.
        for start in nameWords.indices.dropFirst() where nameWords[start...].joined().hasPrefix(wanted) { return 2 }
        // The words in any order, so "bond james" finds James Bond.
        if words.count > 1, words.allSatisfy({ word in nameWords.contains { $0.hasPrefix(word) } }) { return 3 }
        // Japanese and Chinese names have no spaces to start a word at.
        let isLatin = wanted.unicodeScalars.allSatisfy(\.isASCII)
        return !isLatin && wanted.count > 1 && joined.contains(wanted) ? 4 : nil
    }
}
