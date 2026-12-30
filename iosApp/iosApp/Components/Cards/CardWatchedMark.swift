import Combine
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
    /// Each mark as it's made. `latest` alone can miss one of two that land
    /// before SwiftUI updates, which a list counting them can't afford.
    @ObservationIgnored let made = PassthroughSubject<Mark, Never>()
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
        made.send(mark)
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

    /// Runs one title's changes one at a time, in the order asked, so a
    /// second press can't overtake the first.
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
            let refreshHome = StartupContentPrefetcher.homeRefreshAfterPlaybackWrite()
            do {
                try await VividAPI.shared.setWatched(contentId: contentId, played: played, expectedAuth: auth)
            } catch {
                return false
            }
            #if os(iOS)
            if let profile = auth.profileId {
                await DownloadManager.shared.changeState(of: DownloadScope(serverId: auth.account.serverId, profileId: profile)) {
                    $0.applyWatchedChange(.init(contentId: contentId, seriesId: nil, seasonNumber: nil), played: played)
                }
            }
            #endif
            // The mark is that profile's; another one's caches aren't stale.
            guard scope == VividCacheScope.current else { return true }
            dropStaleCopies(contentId: contentId, played: played)
            refreshHome()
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
}
