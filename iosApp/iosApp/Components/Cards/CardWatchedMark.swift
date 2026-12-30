import Foundation

/// The last watched mark the server took for the profile in use, wherever it
/// was made, so every card showing that title agrees straight away.
@Observable @MainActor
final class CardWatchedMarks {
    static let shared = CardWatchedMarks()

    struct Mark: Equatable {
        let id = UUID()
        let contentId: String
        let played: Bool
        let madeAt = Date()

        /// What a card for this title shows over the server's last answer:
        /// nothing once that already says the same.
        func shown(over serverValue: Bool?) -> Bool? {
            played == (serverValue ?? false) ? nil : played
        }
    }

    private(set) var latest: Mark?
    /// This session's marks, for a list read before one of them. Emptied
    /// when someone else starts watching.
    @ObservationIgnored private var marks: [String: Mark] = [:]
    @ObservationIgnored private var scope: String?
    private static let limit = 500
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    init(
        center: NotificationCenter = .default,
        isCurrent: @escaping @MainActor @Sendable (_ serverId: String, _ profileId: String) -> Bool = {
            ServerRegistry.activeServerIDSnapshot == $0 && AuthService.shared.profileId == $1
        }
    ) {
        observer = center.addObserver(forName: .watchedMarkDidChange, object: nil, queue: .main) { [weak self] notification in
            // A mark that can't say whose it is could be another profile's.
            guard let change = notification.object as? WatchedMarkChange,
                  let server = change.serverId, let profile = change.profileId else { return }
            MainActor.assumeIsolated {
                guard isCurrent(server, profile) else { return }
                self?.note(Mark(contentId: change.contentId, played: change.played))
            }
        }
    }

    private func note(_ mark: Mark) {
        let current = VividCacheScope.current
        if scope != current || marks.count >= Self.limit { marks = [:] }
        scope = current
        marks[mark.contentId] = mark
        latest = mark
    }

    /// How the title was marked after `date`, or nil when it wasn't.
    func played(_ contentId: String, since date: Date) -> Bool? {
        guard scope == VividCacheScope.current, let mark = marks[contentId], mark.madeAt > date else { return nil }
        return mark.played
    }

    /// A title's state in a list read at `date`, with any mark made since.
    func state(of item: BrowseItem, readAt date: Date?) -> MediaItemUserState? {
        guard let state = item.userState,
              let played = played(item.contentId, since: date ?? .distantPast), played != state.played else { return item.userState }
        return MediaItemUserState(played: played, isFavorite: state.isFavorite, inWatchlist: state.inWatchlist)
    }
}

/// Saves Mark as Watched from a poster outside Home's rows, for the profile
/// it was chosen in only, and lets go of what the change made stale.
@MainActor
enum CardWatchedMark {
    private struct SaveKey: Hashable {
        let scope: String?
        let contentId: String
    }

    private static var lastSaves: [SaveKey: (id: UUID, task: Task<Bool, Never>)] = [:]

    /// Whether a poster offers it: films only. One press on a series, a
    /// season or a collection would mark every episode in it.
    static func isOffered(mediaType: String?, contentId: String?) -> Bool {
        guard let mediaType, let contentId, !contentId.isEmpty else { return false }
        return VividMediaType.isMovieLibrary(mediaType)
    }

    /// Runs one title's changes one at a time, in the order asked, so an
    /// undo or a second press can't overtake the first.
    static func inOrder(contentId: String, _ save: @escaping @MainActor () async -> Bool) async -> Bool {
        let key = SaveKey(scope: VividCacheScope.current, contentId: contentId)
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

    /// False when the server didn't take it, so the card goes back.
    static func save(contentId: String, played: Bool) async -> Bool {
        let scope = VividCacheScope.current
        return await inOrder(contentId: contentId) {
            guard let auth = await TokenStore.shared.captureOrdinaryRequestAuth(),
                  scope == VividCacheScope.current else { return false }
            #if os(iOS)
            CardUndo.shared.withdraw(contentId: contentId)
            let before = played ? await stateBefore(contentId: contentId, auth: auth) : nil
            #endif
            let refreshHome = StartupContentPrefetcher.homeRefreshAfterPlaybackWrite()
            do {
                try await VividAPI.shared.setWatched(contentId: contentId, played: played, expectedAuth: auth)
            } catch {
                #if os(iOS)
                if scope == VividCacheScope.current { CardUndo.shared.showFailure() }
                #endif
                return false
            }
            // The mark is that profile's; another one's caches aren't stale.
            guard scope == VividCacheScope.current else { return true }
            dropStaleCopies(contentId: contentId, played: played)
            refreshHome()
            #if os(iOS)
            CardUndo.Offer.refreshWidgets()
            if let before { CardUndo.shared.show(undoOffer(before, scope: scope)) }
            #endif
            return true
        }
    }

    /// Drops the copies kept between visits that a watched mark made stale:
    /// the title's page, and the first pages of lists that show it or leave
    /// watched titles out. What's on screen stays where it is.
    static func dropStaleCopies(contentId: String, played: Bool) {
        let cache = ResponseCache.shared
        cache.remove(CacheKey.itemDetail(contentId))
        cache.remove(CacheKey.itemWatchDetail(contentId))
        cache.remove(CacheKey.itemStartedVersion(contentId))
        cache.remove(CacheKey.recommendations)
        for prefix in ["browse:", "tvlibrary:", "collection:", "personal:"] {
            cache.removeAll(withPrefix: prefix)
        }
        #if os(tvOS)
        ItemDetailCache.shared.markStaleFamily(contentId: contentId)
        ItemDetailCache.shared.titleChanges.send(TVTitleStateChange(contentId: contentId, played: played))
        #endif
    }

    /// Drops the kept pages of a title whose saved place has changed, and of
    /// its series, so Resume isn't offered from a place that has gone.
    static func dropPagesShowingPlace(contentId: String, seriesId: String?) {
        let cache = ResponseCache.shared
        cache.remove(CacheKey.itemDetail(contentId))
        cache.remove(CacheKey.itemWatchDetail(contentId))
        if let seriesId, !seriesId.isEmpty { cache.removeAll(withPrefix: CacheKey.itemDetail(seriesId)) }
        #if os(tvOS)
        ItemDetailCache.shared.markStaleFamily(contentId: contentId)
        #endif
    }

    #if os(iOS)
    /// `VividAPI.stateBeforeWatched`, for as long as a press can wait. A
    /// slow answer means no Undo, not a slow mark.
    static func stateBefore(contentId: String, auth: CapturedOrdinaryRequestAuth) async -> StateBeforeWatched? {
        await ThemeSongFiles.withDeadline(seconds: 4) {
            await VividAPI.shared.stateBeforeWatched(contentId: contentId, expectedAuth: auth)
        }
    }

    /// Undo for a mark just saved. The cards hear about it through
    /// `CardWatchedMarks`, as they do about any mark.
    static func undoOffer(
        _ before: StateBeforeWatched, scope: String?,
        send: @escaping @MainActor (StateBeforeWatched) async throws -> Void = { try await VividAPI.shared.undoWatched($0) },
        undone: @escaping @MainActor () -> Void = {}
    ) -> CardUndo.Offer {
        let contentId = before.contentId
        return CardUndo.Offer(contentId: contentId, change: .watched, scope: scope) {
            let saved = await inOrder(contentId: contentId) {
                let refreshHome = StartupContentPrefetcher.homeRefreshAfterPlaybackWrite()
                let isDone = (try? await send(before)) != nil
                guard scope == VividCacheScope.current else { return isDone }
                // A failed one can have put some of it back already.
                dropStaleCopies(contentId: contentId, played: false)
                if isDone { undone() }
                refreshHome()
                CardUndo.Offer.refreshWidgets()
                return isDone
            }
            if !saved { throw HTTPError.invalidResponse }
        }
    }
    #endif
}
