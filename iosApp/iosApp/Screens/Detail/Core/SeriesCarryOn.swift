import Foundation

/// Where a series' Play carries on once nothing is in progress: the episode
/// after the one finished last, watched before or not. Someone watching a
/// series again, or who skipped an episode long ago, goes on from where they
/// are, not from the first unwatched episode.
///
/// It needs the server's dates. Without them, or when they leave any doubt,
/// there is no carry-on, and the season and episode come from the usual rule:
/// `ItemDetailViewModel.openingSeason` and `EpisodeShuffleQueue.defaultEpisode`.
struct SeriesCarryOn: Equatable, Sendable {
    /// The episode Play offers.
    let episodeId: String
    let season: Int
    let episode: Int
    /// The one finished last. Nil when Play offers an episode in progress.
    var after: String?
    /// The offered episode had been watched before, as in a rewatch.
    var isRewatch = false
    /// Episodes left part-way and given up on.
    var abandoned: Set<String> = []

    /// Whether a season's list, which can be newer than the dates, still
    /// leaves this episode next: nothing else there has been started, it hasn't
    /// been finished meanwhile, and what it was chosen for still holds.
    func stands(in page: [EpisodeListItem], now: Date = Date()) -> Bool {
        guard let own = page.first(where: { $0.contentId == episodeId }), EpisodeShuffleQueue.canPlay(own, now: now) else { return false }
        if let after {
            guard Self.hasAired(own, now: now),
                  page.first(where: { $0.contentId == after })?.userData?.played != false else { return false }
        } else if own.userData?.isInProgress != true {
            return false
        }
        if own.userData?.played == true, !isRewatch, own.userData?.isInProgress != true { return false }
        return !Self.hasOtherProgress(page, besides: episodeId, abandoned: abandoned)
    }

    /// An episode the server says was watched, and when.
    struct Watch: Equatable, Sendable {
        let episodeId: String
        let season: Int
        /// Its number, and the last one its file covers.
        let episode: Int
        var lastEpisode: Int
        let date: Date?
        var isFinished = true
        var isInProgress = false

        init(episodeId: String, season: Int, episode: Int, lastEpisode: Int? = nil, date: Date?,
             isFinished: Bool = true, isInProgress: Bool = false) {
            self.episodeId = episodeId
            self.season = season
            self.episode = episode
            self.lastEpisode = max(episode, lastEpisode ?? episode)
            self.date = date
            self.isFinished = isFinished
            self.isInProgress = isInProgress
        }

        fileprivate var place: (Int, Int) { (season, episode) }
    }

    /// What the dates point at, before the season's list has confirmed it.
    enum Lead: Equatable, Sendable {
        case after(Watch, abandoned: Set<String>)
        case resume(Watch)

        var watch: Watch {
            switch self {
            case .after(let watch, _), .resume(let watch): watch
            }
        }
    }

    // MARK: - The rule

    /// Two episodes finished closer together than this were marked together,
    /// or brought in from another service, not watched one after the other.
    static let shortestGap: TimeInterval = 60
    /// An episode left part-way is given up on once this long has passed, and
    /// this many others were finished since.
    static let abandonedAfter: TimeInterval = 30 * 24 * 60 * 60
    static let abandonedBehind = 3

    /// The dates could matter: something is watched, and the server doesn't
    /// say that something is in progress, which always comes first.
    static func isWorthAsking(_ seasons: [Season]) -> Bool {
        guard !seasons.contains(where: { ($0.userData?.inProgressCount ?? 0) > 0 }) else { return false }
        return seasons.contains { season in
            guard isRegular(season), let userData = season.userData else { return false }
            return (userData.watchedCount ?? 0) > 0 || (userData.played && season.episodeCount > 0)
        }
    }

    /// Plain progress through a series: everything before the season the usual
    /// rule opens on is watched, nothing after it is, and in it nothing after
    /// the first unwatched episode. The dates nearly always agree then, so a
    /// page doesn't wait for them. A rewatch or a skipped episode isn't plain.
    static func isPlain(_ seasons: [Season], page: [EpisodeListItem]?) -> Bool {
        guard let opening = ItemDetailViewModel.openingSeason(of: seasons), isRegular(opening),
              opening.userData?.played != true else { return false }
        for season in seasons where isRegular(season) && season.episodeCount > 0 {
            if season.seasonNumber < opening.seasonNumber, season.userData?.played != true { return false }
            if season.seasonNumber > opening.seasonNumber,
               season.userData?.played == true || (season.userData?.watchedCount ?? 0) > 0 { return false }
        }
        guard let page else { return true }
        return !regular(page, season: opening.seasonNumber).drop { $0.userData?.played == true }
            .contains { $0.userData?.played == true }
    }

    /// Reads the dates. Nil leaves the choice as it was: no dates, several
    /// episodes marked at once, or a jump back to an earlier episode while
    /// others are still unwatched, which can be a skipped episode marked as
    /// watched as easily as the start of a rewatch. A second episode settles
    /// that.
    static func lead(_ watches: [Watch], seasons: [Season], now: Date = Date()) -> Lead? {
        guard isWorthAsking(seasons) else { return nil }
        var seen = Set<String>()
        let regular = Set(seasons.filter(isRegular).map(\.seasonNumber))
        // Specials never interrupt the run. Copies of one episode are one.
        let rows = watches
            .filter { regular.contains($0.season) && $0.episode > 0 && ($0.isFinished || $0.isInProgress) }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            .filter { seen.insert("\($0.season)-\($0.episode)").inserted }
        guard let newest = rows.first, isReliable(newest.date, now: now) else { return nil }
        if newest.isInProgress { return .resume(newest) }

        let finished = rows.filter { !$0.isInProgress }
        guard let last = finished.first, let lastDate = last.date else { return nil }
        var abandoned = Set<String>()
        for row in rows where row.isInProgress {
            guard let date = row.date, isReliable(date, now: now),
                  lastDate.timeIntervalSince(date) > abandonedAfter,
                  finished.prefix(while: { ($0.date ?? .distantPast) > date }).count >= abandonedBehind
            else { return nil }
            abandoned.insert(row.episodeId)
        }
        if finished.count > 1 {
            let before = finished[1]
            guard let date = before.date, isReliable(date, now: now),
                  lastDate.timeIntervalSince(date) >= shortestGap else { return nil }
            if last.place < before.place, !isAllWatched(seasons) { return nil }
        }
        return .after(last, abandoned: abandoned)
    }

    /// The season whose first episode follows the last one of `season`.
    static func seasonAfter(_ season: Int, in seasons: [Season]) -> Int? {
        seasons.first { isRegular($0) && $0.seasonNumber == season &+ 1 && $0.episodeCount > 0 }?.seasonNumber
    }

    /// The season the next episode should be in, going by the season list
    /// alone. Nil when nothing follows, or the server gives no counts.
    static func expectedSeason(_ lead: Lead, in seasons: [Season]) -> Int? {
        let watch = lead.watch
        guard case .after = lead else { return watch.season }
        guard let season = seasons.first(where: { $0.seasonNumber == watch.season }), season.episodeCount > 0 else { return nil }
        if watch.lastEpisode < season.episodeCount || season.userData?.played != true { return watch.season }
        return seasonAfter(watch.season, in: seasons)
    }

    enum Answer: Equatable {
        case found(SeriesCarryOn)
        /// The season ends with that episode, so the next one decides.
        case seasonEnded
        case none
    }

    /// Checks the lead against its season's list. The next episode has to be
    /// there and playable: one that's missing or hasn't aired is never passed
    /// over for a later one.
    static func answer(_ lead: Lead, in page: [EpisodeListItem], now: Date = Date()) -> Answer {
        let watch = lead.watch
        let rows = regular(page, season: watch.season)
        switch lead {
        case .resume:
            guard let row = rows.first(where: { $0.contentId == watch.episodeId }),
                  isInProgress(row), EpisodeShuffleQueue.canPlay(row, now: now),
                  // With two part-watched, every way in goes by the page's
                  // usual rule.
                  !hasOtherProgress(rows, besides: row.contentId, abandoned: []) else { return .none }
            return .found(SeriesCarryOn(episodeId: row.contentId, season: row.seasonNumber, episode: row.episodeNumber,
                                        isRewatch: row.userData?.played == true))
        case .after(_, let abandoned):
            // The list can be newer than the dates, and say it's unwatched.
            guard let own = rows.first(where: { $0.episodeNumber == watch.episode }),
                  own.userData?.played != false else { return .none }
            let spanned = (own.spannedEpisodes ?? []).compactMap(\.episodeNumber).max() ?? 0
            let end = max(watch.lastEpisode, spanned)
            let later = rows.filter { $0.episodeNumber > end }
            guard !later.isEmpty else {
                return hasOtherProgress(rows, besides: nil, abandoned: abandoned) ? .none : .seasonEnded
            }
            return first(at: end &+ 1, in: rows, after: watch, abandoned: abandoned, now: now)
        }
    }

    /// The same for the season after, when the lead's own has ended.
    static func answer(_ lead: Lead, inSeasonAfter page: [EpisodeListItem], season: Int, now: Date = Date()) -> Answer {
        guard case .after(let watch, let abandoned) = lead else { return .none }
        return first(at: 1, in: regular(page, season: season), after: watch, abandoned: abandoned, now: now)
    }

    private static func first(at number: Int, in rows: [EpisodeListItem], after watch: Watch,
                              abandoned: Set<String>, now: Date) -> Answer {
        guard let next = rows.first(where: { $0.episodeNumber == number && EpisodeShuffleQueue.canPlay($0, now: now) }),
              hasAired(next, now: now),
              !next.contentId.isEmpty,
              !hasOtherProgress(rows, besides: next.contentId, abandoned: abandoned) else { return .none }
        return .found(SeriesCarryOn(episodeId: next.contentId, season: next.seasonNumber,
                                    episode: next.episodeNumber, after: watch.episodeId,
                                    isRewatch: next.userData?.played == true, abandoned: abandoned))
    }

    /// A file can be there before its air date.
    private static func hasAired(_ row: EpisodeListItem, now: Date) -> Bool {
        guard let day = row.airDate.flatMap(EpisodeShuffleQueue.day(of:)) else { return true }
        return day <= now
    }

    private static func hasOtherProgress(_ rows: [EpisodeListItem], besides id: String?, abandoned: Set<String>) -> Bool {
        rows.contains { isInProgress($0) && $0.contentId != id && !abandoned.contains($0.contentId) }
    }

    private static func regular(_ page: [EpisodeListItem], season: Int) -> [EpisodeListItem] {
        page.filter { $0.seasonNumber == season && $0.episodeNumber > 0 && !$0.isUpcoming }
            .sorted { $0.episodeNumber < $1.episodeNumber }
    }

    private static func isInProgress(_ row: EpisodeListItem) -> Bool { row.userData?.isInProgress == true }

    private static func isRegular(_ season: Season) -> Bool { season.seasonNumber > 0 && season.isSpecials != true }

    private static func isAllWatched(_ seasons: [Season]) -> Bool {
        seasons.allSatisfy { !isRegular($0) || $0.episodeCount == 0 || $0.userData?.played == true }
    }

    /// Servers send year 1 or 1970 for a date they don't have. A clock can be
    /// a little ahead.
    private static func isReliable(_ date: Date?, now: Date) -> Bool {
        guard let date else { return false }
        return date.timeIntervalSince1970 > 365 * 24 * 60 * 60 && date <= now.addingTimeInterval(60 * 60)
    }

    // MARK: - Working it out

    /// Episodes of a season its own list leaves out, by the season's content
    /// ID. Silo leaves out the ones with no file, aired or not. Nil when it
    /// couldn't be asked.
    typealias Unavailable = @MainActor @Sendable (_ seasonId: String) async -> [Place]?
    /// A season's episodes from the server, or nil when the read failed.
    typealias Page = @MainActor @Sendable (_ season: Int) async -> [EpisodeListItem]?

    struct Place: Equatable, Sendable {
        let season: Int
        let episode: Int
    }

    static func siloUnavailable(as auth: CapturedOrdinaryRequestAuth) -> Unavailable {
        { await SeriesWatchDates.siloMissing(season: $0, as: auth) }
    }

    /// The same for the viewer the seasons were read for: `scope`, or nobody.
    static func siloUnavailable(in scope: String?) -> Unavailable {
        { season in
            guard let auth = await TokenStore.shared.captureOrdinaryRequestAuth(), scope == VividCacheScope.current else { return nil }
            return await SeriesWatchDates.siloMissing(season: season, as: auth)
        }
    }

    /// The whole answer for a caller with no page of its own: the dates, then
    /// `find`. It gives up after `SeriesWatchDates.longest` altogether, and
    /// the usual rule decides.
    @MainActor
    static func find(_ dates: @escaping @MainActor @Sendable () async -> [Watch]?, seasons: [Season],
                     unavailable: @escaping Unavailable, page: @escaping Page) async -> SeriesCarryOn? {
        guard isWorthAsking(seasons) else { return nil }
        let search = Task { () -> SeriesCarryOn? in
            guard let watches = await dates() else { return nil }
            return await find(watches, seasons: seasons, unavailable: unavailable, page: page)
        }
        defer { search.cancel() }
        return await SeriesWatchDates.first(search) { try? await Task.sleep(for: SeriesWatchDates.longest) } ?? nil
    }

    /// The whole answer, reading at most two season lists. `kept` is a list
    /// from earlier. It can show that the next episode is there, but only
    /// `page` can show that it isn't.
    @MainActor
    static func find(_ watches: [Watch], seasons: [Season], now: Date = Date(),
                     kept: (Int) -> [EpisodeListItem]? = { _ in nil },
                     unavailable: @escaping Unavailable = { _ in [] },
                     page: @escaping Page) async -> SeriesCarryOn? {
        guard let lead = lead(watches, seasons: seasons, now: now),
              let season = seasons.first(where: { $0.seasonNumber == lead.watch.season }) else { return nil }
        if let own = kept(season.seasonNumber), case .found(let found) = answer(lead, in: own, now: now) { return found }

        // It looks like the season's last, so what decides next is read too.
        let number = seasonAfter(season.seasonNumber, in: seasons)
        var missing: Task<[Place]?, Never>?
        var following: Task<[EpisodeListItem]?, Never>?
        defer {
            missing?.cancel()
            following?.cancel()
        }
        if let number, expectedSeason(lead, in: seasons) == number {
            missing = Task { await unavailable(season.contentId) }
            following = Task { await page(number) }
        }
        guard let own = await page(season.seasonNumber) else { return nil }
        switch answer(lead, in: own, now: now) {
        case .found(let found): return found
        case .none: return nil
        case .seasonEnded: break
        }
        guard let number else { return nil }
        // A finale that's missing or still to air isn't passed over either.
        let left: [Place]?
        if let missing { left = await missing.value } else { left = await unavailable(season.contentId) }
        guard let left, !left.contains(where: { $0.season == season.seasonNumber && $0.episode > lead.watch.lastEpisode })
        else { return nil }
        let next: [EpisodeListItem]?
        if let following { next = await following.value } else { next = await page(number) }
        guard let next, case .found(let found) = answer(lead, inSeasonAfter: next, season: number, now: now) else { return nil }
        return found
    }

    /// The carry-on once the episode on offer has been watched, from the lists
    /// already here. Nil when they don't have the next one. `intoNextSeason`
    /// is false when a list can leave out an episode with no file, so its end
    /// doesn't show that the season has ended.
    func next(in pages: [Int: [EpisodeListItem]], seasons: [Season], intoNextSeason: Bool = true,
              now: Date = Date()) -> SeriesCarryOn? {
        guard let page = pages[season] else { return nil }
        let lead = Lead.after(Watch(episodeId: episodeId, season: season, episode: episode, date: nil), abandoned: abandoned)
        switch Self.answer(lead, in: page, now: now) {
        case .found(let next): return next
        case .none: return nil
        case .seasonEnded: break
        }
        guard intoNextSeason, let number = Self.seasonAfter(season, in: seasons), let page = pages[number],
              case .found(let next) = Self.answer(lead, inSeasonAfter: page, season: number, now: now) else { return nil }
        return next
    }
}

/// A series' season lists for a caller with no page: each is read once, and
/// again only after a failure.
@MainActor
final class SeasonLists {
    private(set) var pages: [Int: [EpisodeListItem]] = [:]
    private let read: @MainActor (Int) async throws -> [EpisodeListItem]?

    init(read: @escaping @MainActor (Int) async throws -> [EpisodeListItem]?) { self.read = read }

    func page(_ season: Int) async -> [EpisodeListItem]? {
        if let page = pages[season] { return page }
        let page = try? await read(season)
        pages[season] = page
        return page
    }
}

// MARK: - Hide Episode Spoilers

extension EpisodeSpoilerPolicy {
    /// Later Episodes covers what comes after the episode Play offers, when
    /// that's further on than the first unwatched one. An episode skipped
    /// long ago would otherwise cover the one the viewer is up to.
    static func position(_ position: Position?, offering carryOn: SeriesCarryOn?) -> Position? {
        guard let position, position != .everyUnwatched, let carryOn else { return position }
        return max(position, Position(season: carryOn.season, episode: carryOn.episode))
    }
}
