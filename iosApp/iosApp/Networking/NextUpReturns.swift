import Foundation
import UIKit

/// A new season of a show the profile had finished, waiting in Next Up.
struct ReturningShow: Codable, Equatable, Sendable {
    let seriesId: String
    /// The new season's first episode, which Next Up offers.
    let episodeId: String
    let addedAt: Date
}

/// Which shows in Emby's or Jellyfin's Next Up have come back. Both servers
/// list it by when each show was last watched, so a new season of a show
/// finished long ago sits far down, past the 20 Home reads.
enum NextUpReturnPolicy {
    /// How long a new season stays at the front once it's on the server. A
    /// show left alone for longer goes back to the server's own place.
    static let days = 30
    static let limit = 5
    /// The most shows whose last watch is asked for in one check.
    static let candidateLimit = 8
    /// How often Next Up is searched for them.
    static let interval: TimeInterval = 60 * 60

    /// A Next Up episode, as the adapters write it.
    struct Entry: Decodable, Sendable {
        struct State: Decodable, Sendable {
            let isInProgress: Bool?
        }

        let contentId: String
        let type: String
        let seriesId: String?
        let seasonNumber: Int?
        let episodeNumber: Int?
        let addedAt: String?
        let userData: State?
    }

    struct Page: Decodable, Sendable {
        let items: [Entry]
    }

    /// The first episodes of a later season that arrived lately, newest
    /// first. One that's been started is no longer new to the viewer, and a
    /// started show is what Remove from Continue Watching takes away, so
    /// neither comes forward.
    static func candidates(_ nextUp: [Entry], now: Date) -> [ReturningShow] {
        let shows = nextUp.compactMap { entry -> ReturningShow? in
            guard entry.type.lowercased() == "episode", entry.episodeNumber == 1, (entry.seasonNumber ?? 0) > 1,
                  entry.userData?.isInProgress != true, let series = entry.seriesId, !series.isEmpty,
                  let added = entry.addedAt.flatMap(CalendarStore.serverDate), isRecent(added, now: now)
            else { return nil }
            return ReturningShow(seriesId: series, episodeId: entry.contentId, addedAt: added)
        }
        return Array(shows.sorted { $0.addedAt > $1.addedAt }.prefix(candidateLimit))
    }

    /// Only a season that arrived after the show was last watched. Without a
    /// date for that, the show keeps the server's place.
    static func returned(_ candidates: [ReturningShow], lastWatched: [String: Date]) -> [ReturningShow] {
        Array(candidates.filter { show in
            lastWatched[show.seriesId].map { $0 < show.addedAt } ?? false
        }.prefix(limit))
    }

    static func isRecent(_ added: Date, now: Date) -> Bool {
        added <= now && now.timeIntervalSince(added) < Double(days) * 24 * 60 * 60
    }
}

/// Puts returning shows at the front of Next Up on Emby and Jellyfin.
///
/// Finding them reads far more of Next Up than a row shows, so it happens in
/// the background after a row has loaded, at most hourly, and is kept for
/// that server and user. Home reloads while it's open, so a search's find
/// waits until Vivid has been in the background or opened again, and never
/// moves a row someone is looking at.
actor NextUpReturns {
    static let shared = followingTheApp()

    private struct Saved: Codable {
        var checkedAt: Date
        var shows: [ReturningShow]
        /// Episodes that were in front and have been watched, started or
        /// taken away since. None comes forward again, so one removed from
        /// Continue Watching stays where the viewer left it.
        var retired: [String]?
    }

    private static let key = "vivid.nextUp.returningShows.v1"
    private static let scopeLimit = 8
    private static let retiredLimit = 50

    private let defaults: UserDefaults
    private var checking = Set<String>()
    /// What each scope's rows use for as long as Vivid stays in front.
    private var inUse: [String: [ReturningShow]] = [:]
    /// The cards last put in front, by scope and episode, so one slow answer
    /// doesn't take a show off an open Home and bring it back at the next.
    private var cards: [String: [String: Data]] = [:]
    /// The most episodes any first page has put in front, by scope.
    private var fronted: [String: Int] = [:]

    /// Emby's own ID for each scope's Next Up section, which its See All
    /// asks for without saying what it is.
    private var sections: [String: String] = [:]

    init(defaults: sending UserDefaults) {
        self.defaults = defaults
    }

    /// The app's own store, which takes up new finds once Vivid leaves the screen.
    private static func followingTheApp() -> NextUpReturns {
        let store = NextUpReturns(defaults: .standard)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
        ) { _ in Task { await store.useLatest() } }
        return store
    }

    func useLatest() { inUse = [:] }

    private func read() -> [String: Saved] {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Saved].self, from: $0) } ?? [:]
    }

    func shows(for scope: String, now: Date = Date()) -> [ReturningShow] {
        if let shows = inUse[scope] { return shows }
        let saved = read()[scope]
        let shows = (saved?.shows ?? []).filter {
            NextUpReturnPolicy.isRecent($0.addedAt, now: now) && saved?.retired?.contains($0.episodeId) != true
        }
        inUse[scope] = shows
        return shows
    }

    private func retire(_ ids: [String], for scope: String) {
        inUse[scope]?.removeAll { ids.contains($0.episodeId) }
        for id in ids { cards[scope]?[id] = nil }
        var all = read()
        guard let saved = all[scope] else { return }
        all[scope]?.retired = Array(((saved.retired ?? []) + ids).suffix(Self.retiredLimit))
        write(all)
    }

    private func write(_ all: [String: Saved]) {
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: Self.key) }
    }

    private func card(_ id: String, for scope: String) -> Data? { cards[scope]?[id] }
    private func keep(_ card: Data, as id: String, for scope: String) { cards[scope, default: [:]][id] = card }

    func mostFronted(for scope: String) -> Int { fronted[scope] ?? 0 }
    func noteFronted(_ count: Int, for scope: String) { fronted[scope] = max(count, mostFronted(for: scope)) }

    func noteNextUpSection(_ id: String, for scope: String) { sections[scope] = id }
    func isNextUpSection(_ id: String, for scope: String) -> Bool { sections[scope] == id }

    /// Searches again when the last search is old enough. A search that
    /// fails keeps what's saved and waits as long, so a server that can't
    /// answer isn't asked at every load.
    func refreshIfDue(_ scope: String, now: Date = Date(), find: @Sendable () async throws -> [ReturningShow]) async {
        if let checked = read()[scope]?.checkedAt, checked <= now,
           now.timeIntervalSince(checked) < NextUpReturnPolicy.interval { return }
        guard checking.insert(scope).inserted else { return }
        defer { checking.remove(scope) }
        let found = try? await find()
        var all = read()
        all[scope] = Saved(checkedAt: now, shows: found ?? all[scope]?.shows ?? [], retired: all[scope]?.retired)
        if all.count > Self.scopeLimit, let oldest = all.min(by: { $0.value.checkedAt < $1.value.checkedAt })?.key {
            all[oldest] = nil
        }
        write(all)
    }

    /// Drops what's kept for a deleted account.
    func forget(serverID: String, accountID: String) {
        let ending = "." + serverID + "." + accountID
        let all = read()
        let kept = all.filter { !$0.key.hasSuffix(ending) }
        inUse = inUse.filter { !$0.key.hasSuffix(ending) }
        cards = cards.filter { !$0.key.hasSuffix(ending) }
        if kept.count < all.count { write(kept) }
    }

    // MARK: Pages

    /// A page of Next Up with returning shows first. `load` reads the
    /// server's own page from an offset and `next` a show's own Next Up, so
    /// a show the server no longer offers there isn't brought back. In a row
    /// Emby has merged with Continue Watching they go before the first
    /// episode that isn't started, `afterStarted`.
    ///
    /// The later pages start as many places earlier as there have been
    /// episodes in front, and keep them where the server has them. A page
    /// may then repeat a few, which every reader of these pages drops, but
    /// can never leave one out, even if the first page was read before them.
    nonisolated func page(
        scope: String, offset: Int, afterStarted: Bool = false,
        load: (Int) async throws -> [String: Any],
        next: (_ seriesId: String) async throws -> [String: Any]
    ) async throws -> [String: Any] {
        guard offset == 0 else {
            let fronted = await mostFronted(for: scope)
            return try await load(max(0, offset - fronted))
        }
        var page = try await load(0)
        let shows = await shows(for: scope)
        var front: [[String: Any]] = []
        let items = Self.items(page)
        for show in shows {
            var card = items.first { $0["contentId"] as? String == show.episodeId }
            if card == nil {
                if let answer = try await Self.optional({ Self.items(try await next(show.seriesId)) }) {
                    card = answer.first { $0["contentId"] as? String == show.episodeId }
                } else if let kept = await self.card(show.episodeId, for: scope) {
                    card = try? JSONSerialization.jsonObject(with: kept) as? [String: Any]
                } else {
                    continue
                }
            }
            // Watched, started, or gone since: nothing to bring forward, now
            // or later.
            guard let card, !Self.isStarted(card) else {
                await retire([show.episodeId], for: scope)
                continue
            }
            front.append(card)
            if let data = try? JSONSerialization.data(withJSONObject: card) {
                await keep(data, as: show.episodeId, for: scope)
            }
        }
        let ids = front.compactMap { $0["contentId"] as? String }
        guard !front.isEmpty else { return page }
        await noteFronted(ids.count, for: scope)
        var ordered = items.filter { !ids.contains($0["contentId"] as? String ?? "") }
        let place = afterStarted ? ordered.firstIndex { !Self.isStarted($0) } ?? ordered.count : 0
        ordered.insert(contentsOf: front, at: place)
        page["items"] = ordered
        return page
    }

    private nonisolated static func isStarted(_ item: [String: Any]) -> Bool {
        (item["userData"] as? [String: Any])?["isInProgress"] as? Bool == true
    }

    private nonisolated static func items(_ page: [String: Any]) -> [[String: Any]] {
        page["items"] as? [[String: Any]] ?? []
    }

    /// Nil when a show can't be read. The row itself has loaded, so only a
    /// cancelled load or a changed sign-in ends it.
    private nonisolated static func optional(
        _ read: () async throws -> [[String: Any]]
    ) async throws -> [[String: Any]]? {
        do {
            return try await read()
        } catch {
            try Task.checkCancellation()
            if case HTTPError.requestIdentityChanged = error { throw error }
            return nil
        }
    }
}
