import SwiftUI

/// Mark as Watched or Unwatched in a card's context menu, worded as on Home.
struct WatchedMenuItem: View {
    let isWatched: Bool
    let onToggle: () -> Void
    /// As the menu opens.
    var onOpen: () -> Void = {}

    var body: some View {
        Button(action: onToggle) {
            if isWatched {
                Label("Mark as Unwatched", systemImage: "circle")
            } else {
                Label("Mark as Watched", systemImage: "checkmark.circle")
            }
        }
        .onAppear(perform: onOpen)
    }
}

/// Favourite and watchlist buttons for a card's context menu, with its
/// watched one when it has one. They only forward taps; the caller updates
/// its state and the server.
struct PersonalListMenuItems: View {
    /// Set on a film's poster only.
    var watched: WatchedMenuItem? = nil
    let isFavorite: Bool
    let inWatchlist: Bool
    let onToggleFavorite: () -> Void
    let onToggleWatchlist: () -> Void

    var body: some View {
        Group {
            #if os(iOS)
            if let watched { watched }
            #endif
            Button(action: onToggleFavorite) {
                if isFavorite {
                    Label("Remove from Favourites", systemImage: "heart.slash")
                } else {
                    Label("Add to Favourites", systemImage: "heart")
                }
            }
            Button(action: onToggleWatchlist) {
                if inWatchlist {
                    Label("Remove from Watchlist", systemImage: "bookmark.slash")
                } else {
                    Label("Add to Watchlist", systemImage: "bookmark")
                }
            }
            #if os(tvOS)
            // Last, as the menu opens with its first item in focus.
            if let watched { watched }
            #endif
        }
    }
}

extension View {
    /// A context menu with the items, or the view unchanged for nil.
    @ViewBuilder
    func personalListContextMenu(_ items: PersonalListMenuItems?) -> some View {
        if let items {
            contextMenu { items }
        } else {
            self
        }
    }

    /// The same for a card that can become a Live channel. While the Live
    /// tab is on its menu ends with Add to Live, and a card with no items
    /// gains a menu of Open and Add to Live.
    @ViewBuilder
    func personalListContextMenu(_ items: PersonalListMenuItems?, live: @escaping () -> LiveCandidate?,
                                 open: @escaping () -> Void) -> some View {
        if let items {
            contextMenu {
                items
                AddToLiveMenuRow(candidate: live)
            }
        } else {
            addToLiveMenu(live, open: open)
        }
    }
}

/// Saves a favourite or watchlist change, then refreshes the cached copies
/// other screens paint from. The flag that didn't change prefers the cached
/// value, so when two changes to one item overlap the later keeps the earlier.
@MainActor
enum PersonalListSync {
    enum List: Hashable { case favorites, watchlist }

    private struct SaveKey: Hashable {
        let scope: String?
        let contentId: String
        let list: List
    }

    private static var lastSaves: [SaveKey: (id: UUID, task: Task<Bool, Never>)] = [:]

    /// Runs one item's saves to one list one at a time, in the order asked.
    /// Two quick taps would otherwise overlap, and the earlier one finishing
    /// last would leave its value in the cache.
    static func inOrder(contentId: String, list: List, _ save: @escaping @MainActor () async -> Bool) async -> Bool {
        let key = SaveKey(scope: VividCacheScope.current, contentId: contentId, list: list)
        let previous = lastSaves[key]?.task
        let id = UUID()
        let task = Task { @MainActor in
            _ = await previous?.value
            return await save()
        }
        lastSaves[key] = (id, task)
        let saved = await task.value
        if lastSaves[key]?.id == id { lastSaves[key] = nil }
        return saved
    }

    /// Sent only for the profile in use when it was asked for, or for
    /// `expectedAuth`, and the cached copy is only written while that profile
    /// is still the one in use.
    static func setFavorite(contentId: String, isFavorite: Bool, inWatchlist: Bool,
                            expectedAuth: CapturedOrdinaryRequestAuth? = nil) async -> Bool {
        let scope = VividCacheScope.current
        let expectedAuth = await pinned(expectedAuth)
        guard scope == VividCacheScope.current else { return false }
        do {
            try await VividAPI.shared.toggleFavorite(contentId: contentId, isFavorite: isFavorite,
                                                     expectedAuth: expectedAuth)
            if let expectedAuth,
               await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: expectedAuth) == nil {
                return false
            }
        } catch {
            return false
        }
        if expectedAuth != nil, scope == nil || scope != VividCacheScope.current { return false }
        let cached = cachedState(contentId)
        store(UserItemState(isFavorite: isFavorite, inWatchlist: cached?.inWatchlist ?? inWatchlist), for: contentId)
        return true
    }

    static func setWatchlist(contentId: String, isFavorite: Bool, inWatchlist: Bool,
                             expectedAuth: CapturedOrdinaryRequestAuth? = nil, isUndo: Bool = false) async -> Bool {
        let scope = VividCacheScope.current
        let expectedAuth = await pinned(expectedAuth)
        guard scope == VividCacheScope.current else { return false }
        do {
            try await VividAPI.shared.toggleWatchlist(contentId: contentId, isInWatchlist: inWatchlist,
                                                      expectedAuth: expectedAuth, isUndo: isUndo)
            if let expectedAuth,
               await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: expectedAuth) == nil {
                return false
            }
        } catch {
            return false
        }
        // Recheck synchronously on the main actor immediately before storing.
        if expectedAuth != nil, scope == nil || scope != VividCacheScope.current { return false }
        let cached = cachedState(contentId)
        store(UserItemState(isFavorite: cached?.isFavorite ?? isFavorite, inWatchlist: inWatchlist), for: contentId)
        return true
    }

    /// The server says where a film is now, without having been told here:
    /// Silo took a watched one off, or an answer was lost.
    static func noteWatchlist(contentId: String, isFavorite: Bool, isListed: Bool) {
        store(UserItemState(isFavorite: cachedState(contentId)?.isFavorite ?? isFavorite, inWatchlist: isListed), for: contentId)
    }

    private static func pinned(_ auth: CapturedOrdinaryRequestAuth?) async -> CapturedOrdinaryRequestAuth? {
        if let auth { return auth }
        return await TokenStore.shared.captureOrdinaryRequestAuth()
    }

    private static func cachedState(_ contentId: String) -> UserItemState? {
        ResponseCache.shared.get(CacheKey.itemUserState(contentId), as: UserItemState.self)
    }

    private static func store(_ state: UserItemState, for contentId: String) {
        let cache = ResponseCache.shared
        cache.set(state, for: CacheKey.itemUserState(contentId))
        cache.remove(CacheKey.favorites)
        cache.remove(CacheKey.watchlist)
        cache.remove(CacheKey.homeSections)
    }
}
