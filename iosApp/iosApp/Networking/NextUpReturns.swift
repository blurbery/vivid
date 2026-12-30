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
    /// The most shows whose last watch is asked for in one search.
    static let candidateLimit = 8
    /// How often Next Up is searched for them, and how soon after a search
    /// that failed.
    static let interval: TimeInterval = 60 * 60
    static let retryInterval: TimeInterval = 10 * 60
    static let searchSeconds: Double = 60
    static let checkSeconds: Double = 15

    enum Progress: Sendable { case untouched, started, watched }

    /// How far the viewer is with an episode as the server sent it, or nil
    /// when it doesn't say. The servers count a play as it starts and keep
    /// the count when its place is cleared, so an episode started and then
    /// removed from Continue Watching, on any device, still counts as started.
    static func progress(_ raw: [String: Any]) -> Progress? {
        guard let user = raw["UserData"] as? [String: Any], let played = user["Played"] as? Bool else { return nil }
        if played { return .watched }
        let place = MediaServerItem.number(user["PlaybackPositionTicks"])?.doubleValue ?? 0
        let plays = MediaServerItem.number(user["PlayCount"])?.intValue ?? 0
        return place > 0 || plays > 0 ? .started : .untouched
    }

    /// The first episodes of a later season that arrived lately and haven't
    /// been started, newest first, from the server's own Next Up items.
    static func candidates(_ nextUp: [[String: Any]], now: Date) -> [ReturningShow] {
        let shows = nextUp.compactMap { raw -> ReturningShow? in
            guard (raw["Type"] as? String)?.lowercased() == "episode",
                  MediaServerItem.number(raw["IndexNumber"])?.intValue == 1,
                  let season = MediaServerItem.number(raw["ParentIndexNumber"])?.intValue, season > 1,
                  WatchDetail.hasMediaFile(raw), progress(raw) == .untouched,
                  let id = raw["Id"] as? String, !id.isEmpty,
                  let series = raw["SeriesId"] as? String, !series.isEmpty,
                  let added = (raw["DateCreated"] as? String).flatMap(CalendarStore.serverDate),
                  isRecent(added, now: now)
            else { return nil }
            return ReturningShow(seriesId: series, episodeId: id, addedAt: added)
        }
        return Array(shows.sorted { $0.addedAt > $1.addedAt }.prefix(candidateLimit))
    }

    static func isRecent(_ added: Date, now: Date) -> Bool {
        added <= now && now.timeIntervalSince(added) < Double(days) * 24 * 60 * 60
    }
}

/// Puts returning shows at the front of Next Up on Emby and Jellyfin.
///
/// Home and See All never wait for any of it. A search of Next Up, at most
/// hourly, saves which shows have come back. Each load then asks about those
/// few episodes beside its own requests, and uses whatever is known when its
/// rows are ready. A show is only brought forward once the server has said,
/// since Vivid opened, that its episode is there and hasn't been started.
///
/// Home reloads while it's open, so the shows in front are chosen at the
/// first load, and again once Vivid has been in the background. In between
/// they can leave but none joins, so a row in use doesn't move.
///
/// `@unchecked Sendable`: everything that changes is read and written under
/// `lock`, which is never held across a request.
final class NextUpReturns: @unchecked Sendable {
    static let shared = followingTheApp()

    /// The optional reads, as each server takes them, pinned to the sign-in
    /// that asked. Each is nil when it fails, and none signs anyone out.
    struct Reads: Sendable {
        /// The user, whose settings name the libraries left out of Home.
        /// Asking for one show or episode ignores those.
        let user: @Sendable () async -> Data?
        let nextUp: @Sendable () async -> Data?
        /// A show's last played episode.
        let lastPlayed: @Sendable (_ seriesId: String) async -> Data?
        let episodes: @Sendable (_ ids: [String]) async -> Data?
        /// A server item as a Home card.
        let card: @Sendable ([String: Any]) -> [String: Any]?
    }

    /// Kept between launches, by server and user.
    private struct Saved: Codable {
        var searchAfter = Date.distantPast
        var shows: [ReturningShow] = []
        /// The libraries left out of Home when that was last read. `shows`
        /// has nothing from them.
        var excluded: Set<String> = []
        /// Episodes that were started and titles the viewer removed, with
        /// when. No season added before that comes forward again.
        var retired: [String: Date] = [:]
    }

    private struct Card {
        /// JSON, nil while the server has only ever called it watched.
        var item: Data?
        /// The episode, its season and its show, any of which can be marked.
        let titles: Set<String>
        var isWatched = false
    }

    /// One server and user's rows since Vivid opened.
    private struct Rows {
        /// What's in front, or nil when the next load is to choose.
        var front: [ReturningShow]?
        /// The last check's answers, by episode.
        var cards: [String: Card] = [:]
        /// Checks numbered up to here are out of date.
        var staleThrough = 0
        /// The profile was deleted then. What was already on its way for it,
        /// or starts before it's signed out, is ignored.
        var forgottenAt: ContinuousClock.Instant?
        var isForgotten: Bool { forgottenAt.map { $0.duration(to: .now) < .seconds(60) } ?? false }
        var search: Int?
        /// The most episodes any first page has put in front.
        var mostFronted = 0
        /// Emby's own ID for its Next Up section, which See All asks for
        /// without saying what it is.
        var sectionID: String?
    }

    private struct Checked: Sendable {
        struct Episode: Sendable {
            let id: String
            let titles: Set<String>
            let progress: NextUpReturnPolicy.Progress
            let card: Data?
        }

        let episodes: [Episode]
        let excluded: Set<String>
    }

    private struct Found: Sendable {
        let shows: [ReturningShow]
        let excluded: Set<String>
    }

    private static let key = "vivid.nextUp.returningShows.v1"

    private let lock = NSLock()
    private let defaults: UserDefaults
    private var saved: [String: Saved]
    private var rows: [String: Rows] = [:]
    /// Numbers the checks and searches in the order they start.
    private var issued = 0

    init(defaults: UserDefaults) {
        self.defaults = defaults
        saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Saved].self, from: $0) } ?? [:]
    }

    private static func followingTheApp() -> NextUpReturns {
        let store = NextUpReturns(defaults: .standard)
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in
            store.useLatest()
        }
        center.addObserver(forName: .watchedMarkDidChange, object: nil, queue: nil) { notification in
            guard let change = notification.object as? WatchedMarkChange,
                  let server = change.serverId, let user = change.profileId else { return }
            store.marked(change.contentId, watched: change.played, serverID: server, userID: user)
        }
        return store
    }

    // MARK: What happens elsewhere

    /// Vivid has left the screen, so the next load can choose again, by a new
    /// check: a show can have been played or left out of Home meanwhile.
    func useLatest() {
        lock.withLock {
            for scope in rows.keys {
                rows[scope]?.front = nil
                rows[scope]?.cards = [:]
                rows[scope]?.staleThrough = issued
                // Its answer, and the check after it, are from before too.
                rows[scope]?.search = nil
            }
        }
    }

    /// A season or a whole show was marked unwatched here, so its new season
    /// is no longer where the viewer is up to. The next search finds it again
    /// if the server still says it is.
    func viewerUnwatched(show: String, auth: CapturedOrdinaryRequestAuth?) {
        guard let auth, let user = auth.profileId else { return }
        viewerUnwatched(show: show, serverID: auth.account.serverId, userID: user)
    }

    func viewerUnwatched(show: String, serverID: String, userID: String) {
        lock.withLock {
            for scope in Set(rows.keys).union(saved.keys) where Self.isOwned(scope, serverID: serverID, userID: userID) {
                rows[scope]?.staleThrough = issued
                // A search under way can have read the list from before.
                rows[scope]?.search = nil
                let cards = rows[scope]?.cards ?? [:]
                rows[scope]?.cards = cards.filter { !$0.value.titles.contains(show) }
                rows[scope]?.front?.removeAll { $0.seriesId == show }
                guard saved[scope]?.shows.contains(where: { $0.seriesId == show }) == true else { continue }
                saved[scope]?.shows.removeAll { $0.seriesId == show }
                save()
            }
        }
    }

    /// A film, episode, season or show was marked, or finished playing. The
    /// card keeps its place in front, so an Undo puts it back there.
    func marked(_ id: String, watched: Bool, serverID: String, userID: String) {
        lock.withLock {
            for scope in rows.keys where Self.isOwned(scope, serverID: serverID, userID: userID) {
                // A check already out may have been answered before the mark.
                rows[scope]?.staleThrough = issued
                // A search can have read it as watched before an Undo.
                if !watched { rows[scope]?.search = nil }
                for (episode, card) in rows[scope]?.cards ?? [:] where card.titles.contains(id) {
                    rows[scope]?.cards[episode]?.isWatched = watched
                    // A search since the mark left the show out.
                    guard !watched, var record = saved[scope],
                          let show = rows[scope]?.front?.first(where: { $0.episodeId == episode }),
                          !record.shows.contains(show) else { continue }
                    record.shows = (record.shows + [show]).sorted { $0.addedAt > $1.addedAt }
                    saved[scope] = record
                    save()
                }
            }
        }
    }

    /// The viewer removed a title from Continue Watching. `ids` are the title
    /// and its show, whose new season would only bring it straight back.
    func viewerRemoved(_ ids: [String?], auth: CapturedOrdinaryRequestAuth?, now: Date = Date()) {
        guard let auth, let user = auth.profileId else { return }
        viewerRemoved(ids, serverID: auth.account.serverId, userID: user, now: now)
    }

    func viewerRemoved(_ ids: [String?], serverID: String, userID: String, now: Date = Date()) {
        lock.withLock {
            for scope in Set(rows.keys).union(saved.keys)
            where Self.isOwned(scope, serverID: serverID, userID: userID) && rows[scope]?.isForgotten != true {
                retire(ids.compactMap { $0 }, in: scope, now: now)
            }
        }
    }

    /// Drops everything kept for a deleted profile. What's still being asked
    /// for it is dropped too when it arrives.
    func forget(serverID: String, userID: String) {
        lock.withLock {
            let isTheirs = { Self.isOwned($0, serverID: serverID, userID: userID) }
            for scope in rows.keys where isTheirs(scope) { rows[scope] = Rows(staleThrough: issued, forgottenAt: .now) }
            let kept = saved.filter { !isTheirs($0.key) }
            guard kept.count < saved.count else { return }
            saved = kept
            save()
        }
    }

    /// Scopes are the adapters' `storagePrefix`.
    private static func isOwned(_ scope: String, serverID: String, userID: String) -> Bool {
        scope.hasSuffix("." + serverID + "." + userID)
    }

    /// Called with `lock` held, as is `save`.
    private func retire(_ ids: [String], in scope: String, now: Date) {
        guard !ids.isEmpty else { return }
        var record = saved[scope] ?? Saved()
        // By then no season added before it is new any more.
        record.retired = record.retired.filter { NextUpReturnPolicy.isRecent($0.value, now: now) }
        for id in ids { record.retired[id] = now }
        saved[scope] = record
        let cards = rows[scope]?.cards ?? [:]
        rows[scope]?.cards = cards.filter { $0.value.titles.isDisjoint(with: ids) }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: Self.key) }
    }

    /// The saved shows that may still come forward, newest first.
    private func waiting(_ scope: String, now: Date) -> [ReturningShow] {
        guard let record = saved[scope] else { return [] }
        return record.shows.filter { show in
            NextUpReturnPolicy.isRecent(show.addedAt, now: now) && ![show.episodeId, show.seriesId].contains {
                record.retired[$0].map { $0 >= show.addedAt } ?? false
            }
        }
    }

    // MARK: Rows

    /// Next Up's first page with the returning shows first. `watching` is the
    /// same answer's Continue Watching. In a row Emby has merged with it they
    /// go before the first episode that isn't started, `afterStarted`.
    func arranged(
        _ items: [[String: Any]], beside watching: [[String: Any]] = [], afterStarted: Bool = false,
        for scope: String, now: Date = Date()
    ) -> [[String: Any]] {
        lock.withLock {
            var row = rows[scope] ?? Rows()
            defer { rows[scope] = row }
            let cards = row.cards
            // Only what's still waiting: a show can have been removed, marked
            // unwatched, left out of Home or gone from the last search.
            let eligible = waiting(scope, now: now)
            // One watched since keeps its place, hidden, for an Undo.
            let chosen = row.front?.filter { eligible.contains($0) || cards[$0.episodeId]?.isWatched == true } ?? Array(eligible.filter { show in
                guard let card = cards[show.episodeId] else { return false }
                return card.item != nil && !card.isWatched
            }.prefix(NextUpReturnPolicy.limit))
            var front: [[String: Any]] = []
            row.front = chosen.filter { show in
                // Gone from the server, started, or removed.
                guard let card = cards[show.episodeId] else { return false }
                // The check can be older than these rows, so what they say
                // about the show wins.
                let listed = items.filter { $0["seriesId"] as? String == show.seriesId }
                let own = listed.first { $0["contentId"] as? String == show.episodeId }
                if card.isWatched { return true }
                guard listed.isEmpty || own != nil, !(own.map(Self.isStarted) ?? false),
                      !watching.contains(where: { Self.isShow(show, in: $0) }) else { return false }
                if let shown = own ?? card.item.flatMap(Self.object) { front.append(shown) }
                return true
            }
            // On a page of nothing but started titles, the next page can have
            // more of them, so the shows keep the server's place.
            let place = afterStarted ? items.firstIndex { !Self.isStarted($0) } : 0
            guard !front.isEmpty, place != nil else { return items }
            row.mostFronted = max(row.mostFronted, front.count)
            let ids = Set(front.compactMap { $0["contentId"] as? String })
            var ordered = items.filter { !ids.contains($0["contentId"] as? String ?? "") }
            ordered.insert(contentsOf: front, at: afterStarted ? ordered.firstIndex { !Self.isStarted($0) } ?? ordered.count : 0)
            return ordered
        }
    }

    /// A See All page of Next Up. `load` reads the server's own page.
    ///
    /// Later pages start as many places earlier as there have been episodes
    /// in front, and keep them where the server has them. A page may then
    /// repeat a few, which every reader of these pages drops, but can never
    /// leave one out, even if the first page was read before they were there.
    func page(
        for scope: String, offset: String, afterStarted: Bool = false, reads: Reads,
        load: (_ offset: String) async throws -> [String: Any]
    ) async throws -> [String: Any] {
        let start = Int(offset) ?? 0
        guard start == 0 else {
            let fronted = lock.withLock { rows[scope]?.mostFronted ?? 0 }
            return try await load(String(max(0, start - fronted)))
        }
        check(for: scope, reads: reads)
        var page = try await load(offset)
        if let items = page["items"] as? [[String: Any]] {
            page["items"] = arranged(items, afterStarted: afterStarted, for: scope)
        }
        return page
    }

    func noteNextUpSection(_ id: String?, for scope: String) {
        lock.withLock { rows[scope, default: Rows()].sectionID = id }
    }

    func isNextUpSection(_ id: String, for scope: String) -> Bool {
        lock.withLock { rows[scope]?.sectionID == id }
    }

    private static func isStarted(_ item: [String: Any]) -> Bool {
        (item["userData"] as? [String: Any])?["isInProgress"] as? Bool == true
    }

    private static func isShow(_ show: ReturningShow, in item: [String: Any]) -> Bool {
        item["contentId"] as? String == show.episodeId || item["seriesId"] as? String == show.seriesId
    }

    private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func items(_ data: Data) -> [[String: Any]]? {
        object(data)?["Items"] as? [[String: Any]]
    }

    private static func excludedLibraries(_ user: Data?) -> Set<String>? {
        guard let user = user.flatMap(object) else { return nil }
        let configuration = user["Configuration"] as? [String: Any]
        return Set(configuration?["LatestItemsExcludes"] as? [String] ?? [])
    }

    // MARK: Checking

    /// Starts asking what has become of the saved shows, in one request, and
    /// returns at once. Nil when there are none.
    @discardableResult
    func check(for scope: String, reads: Reads, now: Date = Date()) -> Task<Void, Never>? {
        let begun = lock.withLock { () -> (ids: [String], number: Int)? in
            let row = rows[scope, default: Rows()]
            guard !row.isForgotten else { return nil }
            rows[scope] = row
            var seen = Set<String>()
            let ids = waiting(scope, now: now).map(\.episodeId).filter { seen.insert($0).inserted }
            guard !ids.isEmpty else { return nil }
            issued += 1
            return (ids, issued)
        }
        guard let begun else { return nil }
        return Task(priority: .userInitiated) {
            let answer = await ThemeSongFiles.withDeadline(seconds: NextUpReturnPolicy.checkSeconds) {
                await Self.checked(begun.ids, reads: reads)
            }
            guard let answer else { return }
            take(answer, about: begun.ids, number: begun.number, for: scope, now: now)
        }
    }

    private static func checked(_ ids: [String], reads: Reads) async -> Checked? {
        async let user = reads.user()
        async let episodes = reads.episodes(ids)
        guard let excluded = excludedLibraries(await user), let rows = await episodes.flatMap(items) else { return nil }
        let found = rows.compactMap { raw -> Checked.Episode? in
            guard let id = raw["Id"] as? String, WatchDetail.hasMediaFile(raw),
                  let progress = NextUpReturnPolicy.progress(raw) else { return nil }
            let titles = [id, raw["SeasonId"] as? String, raw["SeriesId"] as? String].compactMap { $0 }
            var card: Data?
            if progress == .untouched {
                guard let item = reads.card(raw), JSONSerialization.isValidJSONObject(item) else { return nil }
                card = try? JSONSerialization.data(withJSONObject: item)
            }
            return Checked.Episode(id: id, titles: Set(titles), progress: progress, card: card)
        }
        return Checked(episodes: found, excluded: excluded)
    }

    private func take(_ answer: Checked, about ids: [String], number: Int, for scope: String, now: Date) {
        lock.withLock {
            guard var row = rows[scope], number > row.staleThrough else { return }
            row.staleThrough = number
            let before = row.cards
            for id in ids { row.cards[id] = nil }
            var started: [String] = []
            for episode in answer.episodes {
                switch episode.progress {
                case .untouched:
                    row.cards[episode.id] = Card(item: episode.card, titles: episode.titles)
                case .watched:
                    row.cards[episode.id] = Card(item: before[episode.id]?.item, titles: episode.titles, isWatched: true)
                case .started:
                    started.append(episode.id)
                }
            }
            rows[scope] = row
            leaveOut(answer.excluded, in: scope)
            retire(started, in: scope, now: now)
        }
    }

    /// Home has just read which libraries the user leaves out of it.
    func noteExcluded(_ excluded: Set<String>, for scope: String) {
        lock.withLock { leaveOut(excluded, in: scope) }
    }

    /// Which shows a changed setting covers isn't known, so a library newly
    /// left out takes them all off until the next search, and what's already
    /// being asked is from before it. Called with `lock` held.
    private func leaveOut(_ excluded: Set<String>, in scope: String) {
        guard let record = saved[scope], excluded != record.excluded else { return }
        saved[scope]?.searchAfter = .distantPast
        saved[scope]?.excluded = excluded
        rows[scope]?.staleThrough = issued
        rows[scope]?.search = nil
        if !excluded.isSubset(of: record.excluded) {
            saved[scope]?.shows = []
            rows[scope]?.cards = [:]
        }
        save()
    }

    // MARK: Searching

    /// Starts a search when the last one is old enough, and returns at once.
    /// A search that fails keeps what's saved.
    @discardableResult
    func searchIfDue(for scope: String, reads: Reads, now: Date = Date()) -> Task<Void, Never>? {
        let begun = lock.withLock { () -> (known: [ReturningShow], number: Int)? in
            let wait = saved[scope]?.searchAfter.timeIntervalSince(now) ?? 0
            // Longer than a search ever waits means the clock was set back.
            guard rows[scope]?.isForgotten != true, rows[scope]?.search == nil, wait <= 0 || wait > NextUpReturnPolicy.interval else { return nil }
            issued += 1
            rows[scope, default: Rows()].search = issued
            return (saved[scope]?.shows ?? [], issued)
        }
        guard let begun else { return nil }
        return Task(priority: .utility) {
            let found = await ThemeSongFiles.withDeadline(seconds: NextUpReturnPolicy.searchSeconds) {
                await Self.search(known: begun.known, reads: reads, now: now)
            }
            guard finish(found, number: begun.number, for: scope, now: now) else { return }
            await check(for: scope, reads: reads, now: now)?.value
        }
    }

    /// Only a season that arrived after the show was last watched. Without a
    /// date for that, the show keeps the server's place.
    private static func search(known: [ReturningShow], reads: Reads, now: Date) async -> Found? {
        async let user = reads.user()
        async let nextUp = reads.nextUp()
        guard let excluded = excludedLibraries(await user), let rows = await nextUp.flatMap(items) else { return nil }
        let candidates = NextUpReturnPolicy.candidates(rows, now: now)
        // One found before stays found, so it isn't lost to a failed request.
        var unasked = candidates.filter { !known.contains($0) }[...]
        var lastWatched: [String: Date] = [:]
        await withTaskGroup(of: CalendarStore.RecentWatch?.self) { group in
            func askNext() {
                guard let show = unasked.popFirst() else { return }
                group.addTask { await reads.lastPlayed(show.seriesId).flatMap { CalendarStore.nativeRecentWatches($0).first } }
            }
            // As few at once as Home's own rows.
            for _ in 0..<EmbyAdapter.homeRowConcurrency { askNext() }
            while let watch = await group.next() {
                if let watch { lastWatched[watch.seriesId] = watch.watchedAt }
                askNext()
            }
        }
        guard !Task.isCancelled else { return nil }
        let returned = candidates.filter { show in
            known.contains(show) || (lastWatched[show.seriesId].map { $0 < show.addedAt } ?? false)
        }
        return Found(shows: Array(returned.prefix(NextUpReturnPolicy.limit)), excluded: excluded)
    }

    /// True when it found a show that hasn't been checked yet.
    private func finish(_ found: Found?, number: Int, for scope: String, now: Date) -> Bool {
        lock.withLock {
            // Forgotten meanwhile.
            guard rows[scope]?.search == number else { return false }
            rows[scope]?.search = nil
            var record = saved[scope] ?? Saved()
            record.searchAfter = now + (found == nil ? NextUpReturnPolicy.retryInterval : NextUpReturnPolicy.interval)
            if let found {
                record.shows = found.shows
                record.excluded = found.excluded
            }
            saved[scope] = record
            save()
            return found?.shows.contains { rows[scope]?.cards[$0.episodeId] == nil } ?? false
        }
    }
}
