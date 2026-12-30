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
    /// Everyone's newest marks, so a save that ends after a profile switch
    /// still knows whether its title was marked again.
    @ObservationIgnored private var newest: [Owned: Bool] = [:]
    private static let limit = 500

    private struct Owned: Hashable {
        let server: String
        let profile: String
        let contentId: String
    }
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
                self?.remember(change.played, for: Owned(server: server, profile: profile, contentId: change.contentId))
                guard isCurrent(server, profile) else { return }
                self?.note(Mark(contentId: change.contentId, played: change.played))
            }
        }
    }

    private func remember(_ played: Bool, for title: Owned) {
        if newest.count >= Self.limit { newest = [:] }
        newest[title] = played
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

    /// Whether nothing newer says otherwise about a mark the server took.
    func isLatest(_ contentId: String, played: Bool) -> Bool {
        self.played(contentId, since: .distantPast) != !played
    }

    /// The same for a mark of that profile's, in use or not.
    func isLatest(_ contentId: String, played: Bool, server: String, profile: String) -> Bool {
        newest[Owned(server: server, profile: profile, contentId: contentId)] != !played
    }

    /// A title's state in a list, with what has changed in Vivid since the
    /// list was read, so a card made again shows what the last one did.
    func state(of item: BrowseItem) -> MediaItemUserState? {
        state(of: item, readAt: item.readAt.date)
    }

    func state(of item: BrowseItem, readAt date: Date?) -> MediaItemUserState? {
        guard let state = item.userState else { return nil }
        let date = date ?? .distantPast
        let kept = ResponseCache.shared.get(CacheKey.itemUserState(item.contentId), as: UserItemState.self)
        let lists = kept.flatMap { $0.readAt > date ? $0 : nil }
        return MediaItemUserState(
            played: played(item.contentId, since: date) ?? state.played,
            isFavorite: lists?.isFavorite ?? state.isFavorite,
            inWatchlist: lists?.inWatchlist ?? state.inWatchlist
        )
    }

    // MARK: Silo's Watchlist

    struct WatchlistExit: Equatable {
        let id = UUID()
        let contentId: String
    }

    /// The last film Silo took off the Watchlist because it was watched, for
    /// the cards showing it.
    private(set) var leftWatchlist: WatchlistExit?

    /// Silo takes a watched film off the Watchlist a moment after it takes
    /// the mark, unless the profile has that turned off, so it's asked. True
    /// when the film has gone.
    @discardableResult
    func checkWatchlist(
        contentId: String, isFavorite: Bool,
        isListed: @Sendable (String) async throws -> Bool = { try await VividAPI.shared.isInWatchlist(contentId: $0) },
        pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async -> Bool {
        let current = VividCacheScope.current
        for wait in [Duration.milliseconds(400), .seconds(2)] {
            guard (try? await pause(wait)) != nil, current == VividCacheScope.current,
                  isLatest(contentId, played: true) else { return false }
            guard let listed = try? await isListed(contentId), !listed else { continue }
            guard current == VividCacheScope.current else { return false }
            PersonalListSync.noteLeftWatchlist(contentId: contentId, isFavorite: isFavorite)
            leftWatchlist = WatchlistExit(contentId: contentId)
            return true
        }
        return false
    }
}

/// What a poster shows of its watched mark while presses are being saved.
struct CardWatchedState: Equatable {
    /// Over the server's own answer.
    private(set) var shown: Bool?
    private var saved: Bool?
    private var pending = 0

    mutating func press(_ played: Bool) {
        shown = played
        pending += 1
    }

    /// `confirmed` is the title's mark now, which another press can have
    /// changed, or nil when the server didn't take this one. The newest press
    /// stays on screen until it has its own answer.
    mutating func finish(confirmed: Bool?) {
        pending -= 1
        if let confirmed { saved = confirmed }
        if pending == 0 { shown = saved }
    }

    /// Marked, here or anywhere else.
    mutating func marked(_ mark: CardWatchedMarks.Mark, over serverValue: Bool?) {
        saved = mark.played
        if pending == 0 { shown = mark.shown(over: serverValue) }
    }

    /// The server answered again.
    mutating func refreshed() {
        saved = nil
        if pending == 0 { shown = nil }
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

    /// Sends a mark, for the profile it was chosen in, once the title's
    /// earlier ones are done, and brings its downloaded copy into line.
    static func send(contentId: String, played: Bool) async throws {
        let scope = VividCacheScope.current
        var failure: (any Error)?
        _ = await inOrder(contentId: contentId) {
            do {
                guard let auth = await TokenStore.shared.captureOrdinaryRequestAuth(),
                      scope == VividCacheScope.current else { throw HTTPError.requestIdentityChanged }
                try await VividAPI.shared.setWatched(contentId: contentId, played: played, expectedAuth: auth)
                #if os(iOS)
                await updateDownload(.init(contentId: contentId, seriesId: nil, seasonNumber: nil), played: played, auth: auth)
                #endif
                return true
            } catch {
                failure = error
                return false
            }
        }
        if let failure { throw failure }
    }

    #if os(iOS)
    /// A mark's tracker exports run before this, and the title can have been
    /// marked again meanwhile: the newer mark has the last word.
    static func updateDownload(_ target: ItemDetailRequests.WatchedTarget, played: Bool, auth: CapturedOrdinaryRequestAuth) async {
        guard let profile = auth.profileId,
              CardWatchedMarks.shared.isLatest(target.contentId, played: played, server: auth.account.serverId, profile: profile)
        else { return }
        await DownloadManager.shared.changeState(of: DownloadScope(serverId: auth.account.serverId, profileId: profile)) {
            $0.applyWatchedChange(target, played: played)
        }
    }
    #endif

    /// How the title is marked now, or nil when the server didn't take it, so
    /// the card goes back. `lists` are what the card says about the title.
    static func save(contentId: String, played: Bool, lists: MediaItemUserState) async -> Bool? {
        let scope = VividCacheScope.current
        let refreshHome = StartupContentPrefetcher.homeRefreshAfterPlaybackWrite()
        guard (try? await send(contentId: contentId, played: played)) != nil else { return nil }
        // The mark is that profile's; another one's caches aren't stale.
        guard scope == VividCacheScope.current else { return played }
        let now = CardWatchedMarks.shared.played(contentId, since: .distantPast) ?? played
        dropStaleCopies(contentId: contentId, played: now)
        refreshHome()
        checkWatchlist(contentId: contentId, played: played, lists: lists)
        return now
    }

    /// See `CardWatchedMarks.checkWatchlist`. Only a saved film can leave.
    static func checkWatchlist(contentId: String, played: Bool, lists: MediaItemUserState) {
        guard played, lists.inWatchlist, MediaServerProvider.active == .silo else { return }
        Task { await CardWatchedMarks.shared.checkWatchlist(contentId: contentId, isFavorite: lists.isFavorite) }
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

extension SectionItem {
    /// A film marked from Home can leave Silo's Watchlist (`checkWatchlist`).
    @MainActor
    func checkWatchlistAfterMark(played: Bool) {
        guard VividMediaType.isMovieLibrary(type), let userState else { return }
        CardWatchedMark.checkWatchlist(contentId: contentId, played: played, lists: userState)
    }
}
