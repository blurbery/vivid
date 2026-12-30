import CryptoKit
import Foundation
import Observation

/// An episode of a series from the profile's Continue Watching or Watchlist
/// that airs soon.
struct UpcomingEpisode: Identifiable, Hashable, Sendable {
    /// Where the series came from, most personal first.
    enum Source: Int, Codable, Comparable, Hashable, Sendable {
        /// `caughtUp` is a show the profile has watched every available
        /// episode of. It reads as Continue Watching, but carries over and
        /// counts on its own when its read fails. Its raw value skips 2,
        /// which files saved by earlier builds used for watch history.
        case continueWatching = 0, watchlist = 1, caughtUp = 3

        var label: String {
            switch self {
            case .continueWatching, .caughtUp: String(localized: "Continue Watching")
            case .watchlist: String(localized: "Watchlist")
            }
        }

        /// Continue Watching, then caught-up shows, then the Watchlist.
        private var rank: Int {
            switch self {
            case .continueWatching: 0
            case .caughtUp: 1
            case .watchlist: 2
            }
        }

        /// Continue Watching and caught-up shows share its 40 places.
        var isWatching: Bool { self != .watchlist }

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
    }

    let seriesContentId: String
    let seriesTitle: String
    let posterUrl: String?
    let posterThumbhash: String?
    let season: Int?
    let number: Int?
    let name: String?
    /// The local day it airs.
    let day: Date
    /// The exact time, when TVmaze knows it. A streaming drop or a TMDb date
    /// has a day only.
    let airsAt: Date?
    let source: Source

    var id: String { "\(seriesContentId):\(season ?? -1):\(number ?? -1):\(day.timeIntervalSince1970)" }
    var isPremiere: Bool { number == 1 }
}

/// A popular movie or series from TMDb that comes out soon.
struct TrendingTitle: Identifiable, Hashable, Codable, Sendable {
    enum Kind: String, Codable, Sendable { case movie, series }

    let tmdbId: Int
    let kind: Kind
    let title: String
    let overview: String?
    let posterURL: URL?
    /// The local day it comes out.
    let day: Date
    /// For the Trending filter. A title saved by an earlier version has
    /// none, and is read again once a filter is on.
    var genreIds: [Int]? = nil
    var originalLanguage: String? = nil
    /// TMDb's countries of origin. A movie has only the ones the store
    /// found it in, because TMDb's movie lists don't say.
    var countries: [String]? = nil

    var id: String { "\(kind.rawValue):\(tmdbId)" }
}

/// Loads the Calendar tab. Upcoming reads the profile's own series from the
/// active server, then their air times from TVmaze through Vivid's relay,
/// falling back to TMDb's next air date. Trending is TMDb's popular upcoming
/// titles. Everything belongs to one server and profile, so a switch drops
/// the old lists and any answer still on its way.
///
/// Each series' air dates are kept on the device for that profile, and the
/// list is rebuilt from them and the profile's current series on every visit.
/// So a show added to or taken off the Watchlist shows or goes at once, while
/// only new series and ones that are due are looked up again.
@Observable @MainActor
final class CalendarStore {
    static let shared = CalendarStore()

    /// Vivid's relay, beside TMDb's `TVTMDbStore.relayBase`.
    nonisolated static let tvmazeBase = "https://tmdb.vividapp.co/tvmaze/"
    /// How far ahead Upcoming and Trending look.
    nonisolated static let upcomingDays = 90
    nonisolated static let trendingDays = 60
    /// How far back the Popular rails look.
    nonisolated static let popularDays = 365
    /// How many titles a Trending list shows when a filter is on, and how
    /// many it reads pages for. Two of TMDb's pages, as with no filter.
    nonisolated static let trendingListSize = 40
    /// The most pages a filtered Trending list reads to fill up.
    nonisolated static let trendingMaxPages = 5
    /// Enough series for a busy Continue Watching and Watchlist.
    nonisolated static let maxSeries = 60
    /// Emby's and Jellyfin's Continue Watching and Next Up series kept, so
    /// they leave at least 20 places for the Watchlist, as Home's two
    /// 20-item rows did.
    nonisolated static let maxWatchingSeries = 40
    /// Keeps a daily show from flooding the list.
    nonisolated static let maxEpisodesPerSeries = 6
    /// How long a series' air dates are kept before it's looked up again. It
    /// still shows while that runs. The relay keeps TVmaze's answers for 6
    /// hours, so sooner would mostly get the same answer.
    nonisolated static let seriesLifetime: TimeInterval = 12 * 60 * 60
    /// A stand-in saved while TVmaze or TMDb was busy is tried again sooner.
    nonisolated static let retryLifetime: TimeInterval = 30 * 60

    private(set) var upcoming: [UpcomingEpisode] = [] {
        didSet {
            #if os(iOS)
            // The Upcoming widget shows the soonest of these, once the list
            // is known: saved from an earlier visit, or just read.
            HomeScreenSurfaces.upcomingDidChange(upcoming, isKnown: upcomingIsKnown)
            #endif
        }
    }
    /// Whether `upcoming` comes from an Upcoming read, saved or just made,
    /// rather than standing empty because Upcoming has never loaded.
    @ObservationIgnored private(set) var upcomingIsKnown = false
    /// Each Trending list as read, before the profile's filter.
    private var allTrendingSeries: [TrendingTitle] = []
    private var allTrendingMovies: [TrendingTitle] = []
    /// TMDb's most popular titles that came out in the past year, for the
    /// Popular rails under what's coming soon. They load with Trending, and
    /// a list that fails keeps what it had.
    private var allPopularSeries: [TrendingTitle] = []
    private var allPopularMovies: [TrendingTitle] = []
    /// What each list shows with the profile's filter. A change to the
    /// filter shows here at once, from the lists already read, while the
    /// lists are read again for it.
    var trendingSeries: [TrendingTitle] { filtered(allTrendingSeries) }
    var trendingMovies: [TrendingTitle] { filtered(allTrendingMovies) }
    var popularSeries: [TrendingTitle] { filtered(allPopularSeries) }
    var popularMovies: [TrendingTitle] { filtered(allPopularMovies) }
    /// True when Trending has nothing at all to show.
    var hasNoTrendingTitles: Bool {
        trendingSeries.isEmpty && trendingMovies.isEmpty && popularSeries.isEmpty && popularMovies.isEmpty
    }
    var trendingFilter: CalendarTrendingFilter { CalendarTrendingFilterStore.shared.filter }
    /// True when the lists on hand were read for other filter choices, so
    /// they're read again.
    var trendingNeedsFilterReload: Bool { (saved.trendingFilterKey ?? "") != trendingFilter.key }

    private func filtered(_ titles: [TrendingTitle]) -> [TrendingTitle] {
        let filter = trendingFilter
        guard filter.isActive else { return titles }
        return Array(titles.lazy.filter(filter.matches).prefix(Self.trendingListSize))
    }
    var isLoadingUpcoming: Bool { upcomingLoad?.context == context }
    var isLoadingTrending: Bool { trendingLoad?.context == trendingLoadKey || isWaitingForFilterReload }
    /// True for the moment between a filter change and its reload.
    private(set) var isWaitingForFilterReload = false
    @ObservationIgnored private var filterWait = 0
    /// A Trending load is for one server, profile, filter and day.
    private var trendingLoadKey: String {
        context + "|" + trendingFilter.key + "|" + Self.dayString(Date(), calendar: .current)
    }
    /// False after a server or profile switch until the next load, while
    /// `upcoming` still holds the previous profile's episodes. An empty list
    /// only counts once a load for this context has finished, since the
    /// saved file is dropped after a time-zone or language change and an
    /// empty list then means "not looked up yet", not "nothing coming".
    var upcomingIsCurrent: Bool {
        loadedContext == context && (fetchedContext == context || !upcoming.isEmpty)
    }
    /// The context the last finished Upcoming load was for.
    @ObservationIgnored private var fetchedContext: String?
    private(set) var upcomingReadIncomplete = false
    private(set) var upcomingFailed = false
    private(set) var trendingSeriesFailed = false
    private(set) var trendingMoviesFailed = false
    /// Either Trending list failed, so an empty page can offer a retry.
    var trendingFailed: Bool { seriesFailed || moviesFailed }
    private(set) var popularSeriesFailed = false
    private(set) var popularMoviesFailed = false
    /// The last read couldn't check which films are from a hidden country,
    /// or from Japan for Hide anime, so a movie rail may still show some the
    /// filter hides. Nothing shows this yet, and it isn't saved: such a read
    /// counts as failed, so the lists are read again on the next visit.
    var trendingExclusionsUnchecked: Bool { trendingMoviesUnchecked || popularMoviesUnchecked }
    private var trendingMoviesUnchecked = false
    private var popularMoviesUnchecked = false
    /// Either of a filter's own two lists failed, for that filter's grid.
    var seriesFailed: Bool { trendingSeriesFailed || popularSeriesFailed }
    var moviesFailed: Bool { trendingMoviesFailed || popularMoviesFailed }

    /// Each load in flight, with the server and profile it's for. The store
    /// owns it, so switching sub-tabs or leaving the page doesn't cancel it,
    /// and another call waits for it rather than starting a second one. A
    /// server or profile switch cancels it and starts its own.
    private var upcomingLoad: (context: String, task: Task<Void, Never>)?
    private var trendingLoad: (context: String, task: Task<Void, Never>)?
    /// The server and profile the lists and `saved` belong to.
    @ObservationIgnored private var loadedContext: String?
    @ObservationIgnored private var saved = Saved()
    @ObservationIgnored private var savedURL: URL?
    @ObservationIgnored private var trendingLoadedAt: Date?
    private let session = URLSession(configuration: .ephemeral)

    /// The server, profile, TMDb revision and language, plus the time zone:
    /// days are saved as local midnights, so a list built in another zone
    /// starts again, as the saved file already does.
    private var context: String { TVTMDbStore.shared.contextKey + "|" + TimeZone.current.identifier }

    /// Picks up a server or profile switch: drops the old lists and any load
    /// still on its way, and shows what's saved for the new profile.
    private func prepare(_ context: String) {
        guard loadedContext != context else { return dropPastDays() }
        loadedContext = context
        upcomingLoad?.task.cancel()
        upcomingLoad = nil
        trendingLoad?.task.cancel()
        trendingLoad = nil
        savedURL = Self.savedFileURL()
        saved = Self.read(savedURL)
        upcomingIsKnown = saved.upcomingLoadedAt != nil
        upcoming = Self.upcoming(for: saved.candidates, saved: saved.series, window: Self.upcomingWindow())
        upcomingFailed = false
        upcomingReadIncomplete = false
        let today = Calendar.current.startOfDay(for: Date())
        allTrendingSeries = saved.trendingSeries.filter { $0.day >= today }
        allTrendingMovies = saved.trendingMovies.filter { $0.day >= today }
        allPopularSeries = saved.popularSeries ?? []
        allPopularMovies = saved.popularMovies ?? []
        // Lists read with a filter keep their time apart, so a build
        // without the filter never takes them for fresh unfiltered lists.
        trendingLoadedAt = (saved.trendingFilterKey ?? "").isEmpty ? saved.trendingSavedAt : saved.filteredTrendingSavedAt
        trendingSeriesFailed = false
        trendingMoviesFailed = false
        popularSeriesFailed = false
        popularMoviesFailed = false
        trendingMoviesUnchecked = false
        popularMoviesUnchecked = false
    }

    /// Takes days that have passed off the lists on hand, as after a night
    /// with Vivid open, without waiting for the load that replaces them.
    private func dropPastDays() {
        let today = Calendar.current.startOfDay(for: Date())
        if upcoming.contains(where: { $0.day < today }) { upcoming.removeAll { $0.day < today } }
        if allTrendingSeries.contains(where: { $0.day < today }) { allTrendingSeries.removeAll { $0.day < today } }
        if allTrendingMovies.contains(where: { $0.day < today }) { allTrendingMovies.removeAll { $0.day < today } }
    }

    // MARK: Upcoming

    /// Shows what's saved for the current profile, without asking anything.
    /// The Upcoming widget uses it when Calendar hasn't been opened yet.
    func showSavedUpcoming() {
        prepare(context)
    }

    func loadUpcoming(force: Bool = false) async {
        let context = context
        prepare(context)
        if let upcomingLoad, upcomingLoad.context == context {
            await upcomingLoad.task.value
            return
        }
        guard TVTMDbStore.shared.isConfigured else { return }
        let task = Task { await fetchUpcoming(context: context, force: force) }
        upcomingLoad = (context, task)
        await task.value
        if upcomingLoad?.task == task { upcomingLoad = nil }
    }

    /// Reads the profile's series on every visit and shows the list from what's
    /// saved straight away, so a series taken off the Watchlist goes at once.
    /// Then looks up the new and due series, or every one when forced.
    private func fetchUpcoming(context: String, force: Bool) async {
        let read: (candidates: [Candidate], failed: Set<UpcomingEpisode.Source>)
        do {
            read = try await Self.candidateSeries()
        } catch {
            guard self.context == context else { return }
            upcomingReadIncomplete = true
            if upcoming.isEmpty { upcomingFailed = true }
            return
        }
        guard self.context == context, !Task.isCancelled else { return }
        upcomingReadIncomplete = !read.failed.isEmpty
        // Finished shows are added below, beside the list's own places. Carried
        // over with a source that failed, they would take a place each.
        let own = (saved.candidates ?? []).filter { $0.source != .caughtUp || saved.finished?[$0.contentId] == nil }
        let following = Self.candidates(read.candidates, carryingOver: own, from: read.failed)
        // One marked unwatched since it was found isn't finished any more.
        saved.finished = saved.finished?.filter { CardWatchedMarks.shared.played($0.key, since: $0.value) != false }
        let window = Self.upcomingWindow()
        var candidates = Self.adding(finished: saved.finished, saved: saved.series, window: window, to: following)
        saved.candidates = candidates
        saved.upcomingLoadedAt = Date()
        upcomingIsKnown = true
        upcoming = Self.upcoming(for: candidates, saved: saved.series, window: window)
        upcomingFailed = false

        let due = Self.seriesToLookUp(candidates, saved: saved.series, now: Date(), force: force)
        if !due.isEmpty {
            let found = await lookUp(due, context: context)
            guard self.context == context, !Task.isCancelled else { return }
            let now = Date()
            for (contentId, lookup) in found {
                switch lookup {
                case .complete(let series):
                    saved.series[contentId] = series
                case .partial(let series):
                    // Air dates saved before beat a stand-in, which may have
                    // no time or nothing at all, while any are still to come.
                    if saved.series[contentId]?.episodes.contains(where: { window.contains($0.day) }) == true {
                        saved.series[contentId]?.refreshAfter = now.addingTimeInterval(Self.retryLifetime)
                    } else {
                        saved.series[contentId] = series
                    }
                case .failed:
                    break
                }
            }
            // The day can have changed during the lookup.
            upcoming = Self.upcoming(for: candidates, saved: saved.series, window: Self.upcomingWindow())
        }
        fetchedContext = context
        dropUnusedSeries(keeping: candidates)
        save()

        // Extra, so it comes after the list is up and saved.
        guard Self.finishedCheckIsDue(last: saved.finishedCheckedAt, now: Date()) else { return }
        // A show marked unwatched from here on isn't in the answer.
        let askedAt = Date()
        let watchedInFull = await Self.finishedSeries()
        guard self.context == context, !Task.isCancelled else { return }
        guard let finished = watchedInFull else {
            // Keeps what's known, and asks again in an hour, not every visit.
            saved.finishedCheckedAt = Self.finishedRetryDate(after: Date())
            save()
            return
        }
        let toCheck = Self.finishedToCheck(
            finished, checked: saved.finished ?? [:], following: Set(candidates.map(\.contentId))
        )
        let found = await lookUp(toCheck.map { Candidate(contentId: $0, source: .caughtUp) }, context: context)
        guard self.context == context, !Task.isCancelled else { return }
        for (contentId, lookup) in found {
            switch lookup {
            case .complete(let series), .partial(let series):
                if series.episodes.contains(where: { window.contains($0.day) }) { saved.series[contentId] = series }
            case .failed:
                break
            }
        }
        let now = Date()
        let listed = Set(finished)
        var checked = (saved.finished ?? [:]).filter { listed.contains($0.key) }
        // One that failed waits its turn again, so it never holds up the rest.
        for contentId in toCheck { checked[contentId] = askedAt }
        saved.finished = checked
        saved.finishedCheckedAt = now
        candidates = Self.adding(finished: checked, saved: saved.series, window: window, to: following)
        saved.candidates = candidates
        upcoming = Self.upcoming(for: candidates, saved: saved.series, window: Self.upcomingWindow())
        dropUnusedSeries(keeping: candidates)
        save()
    }

    /// Keeps the file small: a series that's gone and due would be looked up
    /// again anyway.
    private func dropUnusedSeries(keeping candidates: [Candidate]) {
        let current = Set(candidates.map(\.contentId))
        let now = Date()
        saved.series = saved.series.filter { current.contains($0.key) || $0.value.refreshAfter > now }
    }

    // MARK: Finished shows

    /// Shows the profile finished longer ago than `caughtUpDays` are looked
    /// up a few at a time, the longest unchecked first, once a day. A new
    /// season is dated months ahead, so a few a day is soon enough, and the
    /// relay's TVmaze limit is shared by every device.
    nonisolated static let finishedPerDay = 10
    nonisolated static let finishedInterval: TimeInterval = 24 * 60 * 60
    nonisolated static let finishedRetry: TimeInterval = 60 * 60
    /// Pages of finished shows read at most, of 200 each. Nearly every
    /// library needs one.
    nonisolated static let finishedPages = 10
    /// Places for finished shows with a date, beside the list's own 60, so a
    /// full Continue Watching never hides a show that's coming back.
    nonisolated static let finishedPlaces = 10

    nonisolated static func finishedCheckIsDue(last: Date?, now: Date) -> Bool {
        guard let last, last <= now else { return true }
        return now.timeIntervalSince(last) >= finishedInterval
    }

    /// What to save as the last check when one fails, so the next is due
    /// after `finishedRetry`.
    nonisolated static func finishedRetryDate(after failure: Date) -> Date {
        failure.addingTimeInterval(finishedRetry - finishedInterval)
    }

    /// The next finished shows to look up, never one the list already follows.
    nonisolated static func finishedToCheck(
        _ finished: [String], checked: [String: Date], following: Set<String>
    ) -> [String] {
        let waiting = finished.enumerated().filter { !following.contains($0.element) }
        let ordered = waiting.sorted { lhs, rhs in
            let left = checked[lhs.element] ?? .distantPast
            let right = checked[rhs.element] ?? .distantPast
            return left == right ? lhs.offset < rhs.offset : left < right
        }
        return ordered.prefix(finishedPerDay).map(\.element)
    }

    /// The list with every finished show that has an episode coming, as a
    /// caught-up show. It's then looked up as often as the others.
    nonisolated static func adding(
        finished: [String: Date]?, saved: [String: SavedSeries], window: DateInterval, to candidates: [Candidate]
    ) -> [Candidate] {
        let known = Set(candidates.map(\.contentId))
        let returning = (finished ?? [:]).keys.compactMap { id -> (id: String, day: Date)? in
            guard !known.contains(id), let next = saved[id]?.episodes.map(\.day).filter(window.contains).min() else { return nil }
            return (id, next)
        }
        guard !returning.isEmpty else { return candidates }
        let soonest = returning.sorted { $0.day == $1.day ? $0.id < $1.id : $0.day < $1.day }.prefix(finishedPlaces)
        var list = candidates
        let place = list.firstIndex { !$0.source.isWatching } ?? list.count
        list.insert(contentsOf: soonest.map { Candidate(contentId: $0.id, source: .caughtUp) }, at: place)
        return list
    }

    nonisolated static func hasEnded(_ status: String?) -> Bool {
        ["ended", "canceled", "cancelled"].contains(status?.lowercased() ?? "")
    }

    private struct FinishedPage: Decodable, Sendable {
        struct Entry: Decodable, Sendable {
            let contentId: String
            let showStatus: String?
            let userState: MediaItemUserState?
        }

        let items: [Entry]
        let hasMore: Bool?
    }

    /// Every series the profile has watched all of that hasn't ended, from
    /// the filter the libraries offer, or nil when any of it can't be read:
    /// a show missing from the list is taken as no longer finished.
    private static func finishedSeries() async -> [String]? {
        var filter = CatalogFilterState()
        filter.watchStatus = .watched
        filter.sort = .title
        var ids: [String] = []
        for page in 0..<finishedPages {
            let query = CatalogQueryBuilder.build(
                filter, libraryId: nil, mediaType: .series, offset: page * 200, limit: 200, includeTotal: false
            )
            guard let answer = try? await VividAPI.shared.catalog(query: query, as: FinishedPage.self) else { return nil }
            ids += answer.items.filter { !hasEnded($0.showStatus) && $0.userState?.played != false }.map(\.contentId)
            guard answer.hasMore == true, !answer.items.isEmpty else { break }
        }
        return ids
    }

    struct Candidate: Codable, Hashable, Sendable {
        let contentId: String
        /// Every list the series is in, so one that fails to load next time
        /// can keep it.
        var sources: Set<UpcomingEpisode.Source>

        init(contentId: String, sources: Set<UpcomingEpisode.Source>) {
            self.contentId = contentId
            self.sources = sources
        }

        init(contentId: String, source: UpcomingEpisode.Source) {
            self.init(contentId: contentId, sources: [source])
        }

        /// Skips sources Upcoming no longer reads, such as history in files
        /// saved by earlier builds, so their saved air dates still load.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            contentId = try container.decode(String.self, forKey: .contentId)
            let raw = try container.decode([Int].self, forKey: .sources)
            sources = Set(raw.compactMap(UpcomingEpisode.Source.init(rawValue:)))
        }

        /// The most personal list, shown on its rows.
        var source: UpcomingEpisode.Source { sources.min() ?? .watchlist }
    }

    /// A Watchlist series.
    private struct CatalogEntry: Decodable, Sendable {
        let contentId: String
    }

    private struct CatalogPage: Decodable, Sendable {
        let items: [CatalogEntry]
    }

    /// The profile's series, most personal source first, and the sources that
    /// didn't load. Each source is read on its own, so one that fails still
    /// leaves the others.
    private static func candidateSeries() async throws -> (candidates: [Candidate], failed: Set<UpcomingEpisode.Source>) {
        var order: [String] = []
        var sources: [String: Set<UpcomingEpisode.Source>] = [:]
        func add(_ id: String?, _ source: UpcomingEpisode.Source) {
            guard let id, !id.isEmpty else { return }
            if sources[id] == nil { order.append(id) }
            sources[id, default: []].insert(source)
        }

        // Read together: the Watchlist, then Continue Watching and Next Up,
        // and the watch history for caught-up shows.
        async let watchlist = try? VividAPI.shared.catalog(query: [
            "source": "watchlist", "type": "series", "offset": "0", "limit": "200", "include_total": "false",
        ], as: CatalogPage.self)
        async let caughtUpRead = recentlyWatchedSeries()

        // Continue Watching and Next Up. Emby and Jellyfin are asked here,
        // so a show whose new season just arrived is found however far down
        // Next Up it is. Silo's come from Home's cache when it has one, and a
        // miss goes through Home's own fetch, which fills that cache for the
        // next visit and joins a fetch already running.
        var failed: Set<UpcomingEpisode.Source> = []
        var watching: [String] = []
        if MediaServerProvider.active.usesNativeUser {
            if let series = try? await nativeWatchingSeries() {
                watching = series
            } else {
                failed.insert(.continueWatching)
            }
        } else {
            var home: SectionsResponse? = ResponseCache.shared.get(CacheKey.homeSections)
            if home == nil { home = try? await StartupContentPrefetcher.fetchHomeSections() }
            if home == nil { failed.insert(.continueWatching) }
            for section in home?.sections ?? [] where ["continue_watching", "next_up"].contains(section.sectionType) {
                for item in section.items {
                    if let id = VividMediaType.isSeries(item.type) ? item.contentId : item.seriesId, !id.isEmpty {
                        watching.append(id)
                    }
                }
            }
        }

        // Shows the profile is caught up on: watched in the last
        // `caughtUpDays` but out of Next Up because no episode is left to
        // watch. A failed read keeps last visit's caught-up shows only.
        let caughtUp = await caughtUpRead
        if caughtUp == nil { failed.insert(.caughtUp) }
        let shared = watchingShare(watching: watching, caughtUp: caughtUp ?? [])
        for id in shared.watching { add(id, .continueWatching) }
        for id in shared.caughtUp { add(id, .caughtUp) }

        if let watchlist = await watchlist {
            for item in watchlist.items { add(item.contentId, .watchlist) }
        } else {
            failed.insert(.watchlist)
        }
        // Caught-up shows are extra, so their read failing alone never fails
        // the whole list.
        guard failed.subtracting([.caughtUp]).count < 2 else { throw URLError(.cannotLoadFromNetwork) }
        return (ranked(order.map { Candidate(contentId: $0, sources: sources[$0]!) }), failed)
    }

    /// How far back a watched show counts as one the profile is following.
    /// One finished before that is checked for new dates once in a while
    /// (`finishedPerDay`).
    nonisolated static let caughtUpDays = 60
    /// Places within Continue Watching's 40 kept for caught-up shows, so a
    /// long Next Up doesn't leave none.
    nonisolated static let caughtUpShare = 15

    /// Continue Watching and Next Up, then caught-up shows not already in
    /// them, within `maxWatchingSeries`, with up to `caughtUpShare` places
    /// kept for caught-up shows.
    nonisolated static func watchingShare(watching: [String], caughtUp: [String]) -> (watching: [String], caughtUp: [String]) {
        var seen = Set<String>()
        let watching = watching.filter { seen.insert($0).inserted }
        let fresh = caughtUp.filter { seen.insert($0).inserted }
        let kept = Array(watching.prefix(maxWatchingSeries - min(caughtUpShare, fresh.count)))
        return (kept, Array(fresh.prefix(maxWatchingSeries - kept.count)))
    }

    /// A series and when the profile last watched it.
    struct RecentWatch: Hashable, Sendable {
        let seriesId: String
        let watchedAt: Date
        /// False when the series has nothing left marked watched: Silo keeps
        /// a play in history after the episode is marked unwatched.
        var stillWatched = true
    }

    /// The series watched in the last `days`, most recent first, once each.
    /// A series whose watches were all marked unwatched isn't one the
    /// profile follows.
    nonisolated static func caughtUpSeries(_ watches: [RecentWatch], now: Date, days: Int = caughtUpDays) -> [String] {
        let since = now.addingTimeInterval(-Double(days) * 24 * 60 * 60)
        var seen = Set<String>()
        return watches.filter { $0.watchedAt >= since && $0.stillWatched }.sorted { $0.watchedAt > $1.watchedAt }.compactMap {
            seen.insert($0.seriesId).inserted ? $0.seriesId : nil
        }
    }

    /// Emby's or Jellyfin's played episodes, as each one's series and when
    /// it was last played.
    nonisolated static func nativeRecentWatches(_ data: Data) -> [RecentWatch] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["Items"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let series = row["SeriesId"] as? String, !series.isEmpty,
                  let played = (row["UserData"] as? [String: Any])?["LastPlayedDate"] as? String,
                  let date = serverDate(played) else { return nil }
            return RecentWatch(seriesId: series, watchedAt: date)
        }
    }

    /// Silo's `/api/v2/history` cards: an episode's watch is shown as its
    /// series' card, with the watch's time. Marking episodes unwatched keeps
    /// their plays in Silo's history, so the card's own state says whether
    /// any episode is still watched: not finished and none watched means
    /// they were all marked unwatched. A card without counts is kept.
    nonisolated static func siloRecentWatches(_ data: Data) -> [RecentWatch] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["items"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard VividMediaType.isSeries(row["type"] as? String ?? ""),
                  let series = row["content_id"] as? String, !series.isEmpty,
                  let watched = (row["watch"] as? [String: Any])?["watched_at"] as? String,
                  let date = serverDate(watched) else { return nil }
            let state = row["user_state"] as? [String: Any]
            let noneWatched = state?["played"] as? Bool == false && (state?["watched_count"] as? Int) == 0
            return RecentWatch(seriesId: series, watchedAt: date, stillWatched: !noneWatched)
        }
    }

    nonisolated(unsafe) private static let fractionalDates: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    nonisolated(unsafe) private static let wholeDates = ISO8601DateFormatter()

    /// ISO 8601 with or without a fraction, including Jellyfin's seven
    /// fractional digits. The formatters are shared; they're thread-safe.
    nonisolated static func serverDate(_ text: String) -> Date? {
        if let date = fractionalDates.date(from: text) ?? wholeDates.date(from: text) { return date }
        // Trim a longer fraction to milliseconds.
        guard let dot = text.firstIndex(of: "."),
              let end = text[dot...].firstIndex(where: { !$0.isNumber && $0 != "." }) else { return nil }
        let digits = text[text.index(after: dot)..<end].prefix(3)
        return fractionalDates.date(from: String(text[..<dot]) + "." + digits + String(text[end...]))
    }

    /// Pages of watch history read at most, until the oldest row is past
    /// `caughtUpDays`.
    nonisolated static let historyPages = 4

    /// A page of an Emby or Jellyfin account's played episodes, the last
    /// played first.
    nonisolated static func nativeHistoryQuery(_ provider: MediaServerProvider, page: Int) -> [String: String] {
        var query = [
            "Recursive": "true", "IncludeItemTypes": "Episode", "Filters": "IsPlayed",
            "SortBy": "DatePlayed", "SortOrder": "Descending", "Limit": String(nativeHistoryPageSize),
            "StartIndex": String(page * nativeHistoryPageSize),
            "EnableUserData": "true", "EnableImages": "false", "EnableTotalRecordCount": "false",
        ]
        // Emby leaves the played date out of a list unless it's asked for.
        if provider == .emby { query["Fields"] = EmbyAdapter.lastPlayedField }
        return query
    }

    nonisolated static let nativeHistoryPageSize = 200

    /// Recently watched series from the server's watch history, or nil when
    /// it can't be read. An optional read: nothing here signs anyone out.
    /// History is newest first, so it's read a page at a time until a page
    /// reaches past `caughtUpDays`, ends, or `historyPages` is reached.
    private static func recentlyWatchedSeries() async -> [String]? {
        let now = Date()
        let since = now.addingTimeInterval(-Double(caughtUpDays) * 24 * 60 * 60)
        var watches: [RecentWatch] = []
        switch MediaServerProvider.active {
        case .jellyfin, .emby:
            for page in 0..<historyPages {
                let provider = MediaServerProvider.active
                let query = nativeHistoryQuery(provider, page: page)
                let data: Data?
                if provider == .jellyfin {
                    guard let connection = try? await JellyfinConnection.current(), let user = connection.userID else { return nil }
                    data = await connection.optionalData("/Items", query: query.merging(["UserId": user]) { _, new in new })
                } else {
                    guard let connection = try? await EmbyConnection.current(), let user = connection.userID else { return nil }
                    data = await connection.optionalData("/Users/\(user)/Items", query: query)
                }
                guard let data else { return page == 0 ? nil : caughtUpSeries(watches, now: now) }
                let rows = nativeRecentWatches(data)
                watches += rows
                guard nativeRowCount(data) == nativeHistoryPageSize, let oldest = rows.map(\.watchedAt).min(), oldest >= since else { break }
            }
        case .silo:
            var cursor: String?
            for page in 0..<historyPages {
                var query = ["limit": "200"]
                if let cursor { query["cursor"] = cursor }
                let response: OptionalSiloV2Response?
                do {
                    response = try await HTTPClient.shared.optionalSiloV2Request(
                        method: "GET", path: "/api/v2/history", query: query, quietStatuses: [401, 403, 404]
                    )
                } catch HTTPError.http(statusCode: let status, body: _) where [403, 404].contains(status) {
                    // A server without the v2 history list, or one that
                    // keeps it to itself, has no caught-up shows to add.
                    return page == 0 ? [] : caughtUpSeries(watches, now: now)
                } catch {
                    return page == 0 ? nil : caughtUpSeries(watches, now: now)
                }
                // A Silo server without v2 at all has none either.
                guard let response else { return page == 0 ? [] : caughtUpSeries(watches, now: now) }
                let rows = siloRecentWatches(response.data)
                watches += rows
                cursor = siloNextCursor(response.data)
                // A page can be short or empty while more follow.
                guard cursor != nil, rows.map(\.watchedAt).min().map({ $0 >= since }) ?? true else { break }
            }
        }
        return caughtUpSeries(watches, now: now)
    }

    /// How many rows an Emby or Jellyfin page held, read or not.
    nonisolated static func nativeRowCount(_ data: Data) -> Int {
        ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["Items"] as? [Any])?.count ?? 0
    }

    /// The cursor for Silo's next history page, if there is one.
    nonisolated static func siloNextCursor(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cursor = (object["page"] as? [String: Any])?["next_cursor"] as? String, !cursor.isEmpty else { return nil }
        return cursor
    }

    /// An in-progress or next episode on Emby or Jellyfin.
    struct WatchingEntry: Decodable, Hashable, Sendable {
        let contentId: String
        let type: String
        let seriesId: String?
        /// When the episode was added to the server, as the server writes it.
        let addedAt: String?
    }

    private struct WatchingPage: Decodable, Sendable {
        let items: [WatchingEntry]
    }

    /// Emby's or Jellyfin's Continue Watching and Next Up series, asked for
    /// directly rather than read from Home. Home loads 20 of each, Emby skips
    /// a row hidden on Home, and both servers list Next Up by when each show
    /// was last watched, so a finished show whose new season just arrived is
    /// often past the 20th.
    private static func nativeWatchingSeries() async throws -> [String] {
        let resumeQuery = [
            "Limit": "50", "IncludeItemTypes": "Episode", "MediaTypes": "Video",
            "Fields": "DateCreated", "EnableImages": "false",
        ]
        let nextUpQuery = ["Limit": "200", "Fields": "DateCreated", "EnableImages": "false"]
        let resume: [WatchingEntry]
        let nextUp: [WatchingEntry]
        switch MediaServerProvider.active {
        case .jellyfin:
            let connection = try await JellyfinConnection.current()
            let adapter = JellyfinAdapter(connection: connection)
            // Only the rows are read, so Jellyfin needn't count every one.
            resume = try JellyfinAdapter.decode(await adapter.items(
                "/UserItems/Resume", query: resumeQuery.merging(["EnableTotalRecordCount": "false"]) { _, new in new }
            ), as: WatchingPage.self).items
            nextUp = try JellyfinAdapter.decode(await adapter.items(
                "/Shows/NextUp",
                query: nextUpQuery.merging(["EnableResumable": "false", "EnableTotalRecordCount": "false"]) { _, new in new }
            ), as: WatchingPage.self).items
            try await connection.validate()
        case .emby:
            let connection = try await EmbyConnection.current()
            let adapter = EmbyAdapter(connection: connection)
            resume = try EmbyAdapter.decode(
                await adapter.items("/Users/\(adapter.userID)/Items/Resume", query: resumeQuery), as: WatchingPage.self
            ).items
            nextUp = try EmbyAdapter.decode(await adapter.items(
                "/Shows/NextUp", query: nextUpQuery.merging(["LegacyNextUp": "true"]) { _, new in new }
            ), as: WatchingPage.self).items
            try await connection.validate()
        case .silo:
            return []
        }
        return watchingSeries(resume: resume, nextUp: nextUp)
    }

    /// Series with an episode in progress, in the server's order, then Next
    /// Up with the most recently added episode first, up to
    /// `maxWatchingSeries`. A show still airing keeps getting new episodes,
    /// so it comes before old shows waiting on an unwatched episode and
    /// stays within the limit.
    nonisolated static func watchingSeries(resume: [WatchingEntry], nextUp: [WatchingEntry]) -> [String] {
        // Parsed rather than compared as text: Jellyfin drops trailing zeros
        // from the fraction, so ".1Z" and ".12Z" don't sort as strings.
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let whole = ISO8601DateFormatter()
        func added(_ text: String?) -> Date? {
            guard let text else { return nil }
            return fractional.date(from: text) ?? whole.date(from: text)
        }
        let newest = nextUp.enumerated().map { ($0.offset, $0.element, added($0.element.addedAt)) }.sorted {
            switch ($0.2, $1.2) {
            case let (lhs?, rhs?) where lhs != rhs: return lhs > rhs
            case (_?, nil): return true
            case (nil, _?): return false
            default: return $0.0 < $1.0
            }
        }.map(\.1)
        var seen = Set<String>()
        let series = (resume + newest).compactMap { entry -> String? in
            let id = VividMediaType.isSeries(entry.type) ? entry.contentId : entry.seriesId
            guard let id, !id.isEmpty, seen.insert(id).inserted else { return nil }
            return id
        }
        return Array(series.prefix(maxWatchingSeries))
    }

    /// Most personal source first, keeping each source's own order, up to
    /// `maxSeries`.
    /// Also keeps Continue Watching and caught-up shows to their 40, carried
    /// over ones included, so the Watchlist always has its room.
    nonisolated private static func ranked(_ candidates: [Candidate]) -> [Candidate] {
        let sorted = candidates.enumerated().sorted {
            $0.element.source == $1.element.source ? $0.offset < $1.offset : $0.element.source < $1.element.source
        }
        var watching = 0
        let capped = sorted.map(\.element).filter { candidate in
            guard candidate.source.isWatching else { return true }
            watching += 1
            // One also on the Watchlist stays, as a Watchlist show.
            return watching <= maxWatchingSeries || candidate.sources.contains(.watchlist)
        }
        return Array(capped.prefix(maxSeries))
    }

    /// The profile's series, with every series the last list had in a source
    /// that didn't load carried over, so a busy Watchlist read doesn't drop
    /// its series. Only the failed sources come over: the ones that loaded
    /// say where each series is now. With every source loaded, it's the list
    /// as it is now, so a series taken off the Watchlist goes at once.
    nonisolated static func candidates(
        _ current: [Candidate], carryingOver previous: [Candidate], from failed: Set<UpcomingEpisode.Source>
    ) -> [Candidate] {
        guard !failed.isEmpty else { return current }
        var merged = current
        var positions = Dictionary(current.enumerated().map { ($1.contentId, $0) }, uniquingKeysWith: { first, _ in first })
        for candidate in previous {
            let kept = candidate.sources.intersection(failed)
            guard !kept.isEmpty else { continue }
            if let position = positions[candidate.contentId] {
                merged[position].sources.formUnion(kept)
            } else {
                positions[candidate.contentId] = merged.count
                merged.append(Candidate(contentId: candidate.contentId, sources: kept))
            }
        }
        return ranked(merged)
    }

    /// What's saved for one series: enough to list it without asking the
    /// server or TVmaze again.
    struct SavedSeries: Codable, Sendable {
        struct Episode: Codable, Sendable {
            let season: Int?
            let number: Int?
            let name: String?
            let day: Date
            let airsAt: Date?
        }

        /// The show itself, by its TVDB, IMDb or TMDb ID or else its name.
        let show: String
        let seriesContentId: String
        let title: String
        let posterUrl: String?
        let posterThumbhash: String?
        /// A few more than are shown, so ones that air while it's saved are
        /// replaced by the next.
        var episodes: [Episode]
        /// When it's looked up again.
        var refreshAfter: Date
    }

    /// The list from the profile's series as they are now and what's saved
    /// for them. A series no longer in Continue Watching or the Watchlist
    /// drops out even though its air dates are kept, and each one
    /// shows where it comes from now. A show in two libraries is listed once,
    /// from its most personal source.
    nonisolated static func upcoming(
        for candidates: [Candidate], saved: [String: SavedSeries], window: DateInterval
    ) -> [UpcomingEpisode] {
        var shows = Set<String>()
        var results: [UpcomingEpisode] = []
        for candidate in candidates {
            guard let series = saved[candidate.contentId] else { continue }
            let episodes = series.episodes.filter { window.contains($0.day) }.prefix(maxEpisodesPerSeries)
            guard !episodes.isEmpty, shows.insert(series.show).inserted else { continue }
            results += episodes.map {
                UpcomingEpisode(
                    seriesContentId: series.seriesContentId, seriesTitle: series.title,
                    posterUrl: series.posterUrl, posterThumbhash: series.posterThumbhash,
                    season: $0.season, number: $0.number, name: $0.name, day: $0.day, airsAt: $0.airsAt,
                    source: candidate.source
                )
            }
        }
        return results.sorted {
            if $0.day != $1.day { return $0.day < $1.day }
            switch ($0.airsAt, $1.airsAt) {
            case let (lhs?, rhs?) where lhs != rhs: return lhs < rhs
            case (nil, _?): return false
            case (_?, nil): return true
            default: return $0.seriesTitle.localizedStandardCompare($1.seriesTitle) == .orderedAscending
            }
        }
    }

    /// The series with nothing saved yet or that are due, or all of them.
    nonisolated static func seriesToLookUp(
        _ candidates: [Candidate], saved: [String: SavedSeries], now: Date, force: Bool
    ) -> [Candidate] {
        candidates.filter { force || (saved[$0.contentId]?.refreshAfter ?? .distantPast) <= now }
    }

    nonisolated static func upcomingWindow(now: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: upcomingDays, to: start) ?? start
        return DateInterval(start: start, end: end)
    }

    /// Whether a TVmaze season's dates overlap the window. A day either side
    /// covers seasons dated in another time zone. Counted as calendar days:
    /// the day clocks go back is 25 hours long.
    nonisolated static func seasonOverlaps(
        premiereDate: String?, endDate: String?, window: DateInterval, calendar: Calendar = .current
    ) -> Bool {
        guard let premiere = localDay(premiereDate, calendar: calendar) else { return false }
        let lastDay = localDay(endDate, calendar: calendar)
        func dayStart(_ offset: Int, from date: Date) -> Date {
            calendar.startOfDay(for: calendar.date(byAdding: .day, value: offset, to: date) ?? date)
        }
        return premiere <= dayStart(1, from: window.end)
            && (lastDay.map { $0 >= dayStart(-1, from: window.start) } ?? true)
    }

    private enum Lookup: Sendable {
        /// Every answer came back, including TVmaze not knowing the show.
        case complete(SavedSeries)
        /// TVmaze or TMDb was busy or unreachable, so this is a stand-in.
        case partial(SavedSeries)
        /// The server's details for the series didn't load.
        case failed
    }

    /// Three series at a time: TVmaze's limit is per address, and every
    /// device shares the relay's.
    private func lookUp(_ candidates: [Candidate], context: String) async -> [String: Lookup] {
        let window = Self.upcomingWindow()
        var found: [String: Lookup] = [:]
        var next = 0
        await withTaskGroup(of: (String, Lookup).self) { group in
            func start() {
                guard next < candidates.count else { return }
                let contentId = candidates[next].contentId
                next += 1
                group.addTask { (contentId, await self.lookUp(contentId, window: window)) }
            }
            for _ in 0..<3 { start() }
            for await (contentId, lookup) in group {
                found[contentId] = lookup
                if self.context == context, !Task.isCancelled { start() }
            }
        }
        return found
    }

    private func lookUp(_ contentId: String, window: DateInterval) async -> Lookup {
        guard let detail = try? await MetadataRequestPool.shared.itemDetail(contentId: contentId) else { return .failed }
        let show = [("tvdb", detail.tvdbId), ("imdb", detail.imdbId), ("tmdb", detail.tmdbId)]
            .first { !($0.1 ?? "").isEmpty }.map { "\($0.0):\($0.1!)" } ?? "title:\(detail.title.lowercased())"
        func series(_ episodes: [SavedSeries.Episode], complete: Bool) -> Lookup {
            let saved = SavedSeries(
                show: show, seriesContentId: detail.contentId, title: detail.title,
                posterUrl: detail.posterUrl, posterThumbhash: detail.posterThumbhash,
                episodes: Array(episodes.prefix(Self.maxEpisodesPerSeries * 2)),
                refreshAfter: Date().addingTimeInterval(complete ? Self.seriesLifetime : Self.retryLifetime)
            )
            return complete ? .complete(saved) : .partial(saved)
        }
        guard VividMediaType.isSeries(detail.type) else { return series([], complete: true) }
        if Self.hasEnded(detail.showStatus) {
            return series([], complete: true)
        }

        var tvmazeAnswered = true
        switch await tvmazeID(for: detail) {
        case .found(let showID):
            if let seasons: [TVmazeSeason] = try? await get(Self.tvmazeBase + "shows/\(showID)/seasons") {
                // Only the seasons that overlap the window: a long daily show's
                // whole episode list runs to several megabytes.
                let current = seasons.filter {
                    Self.seasonOverlaps(premiereDate: $0.premiereDate, endDate: $0.endDate, window: window)
                }
                // A season that fails could hold the next episodes, so TMDb's
                // date stands in unless every season loaded.
                var episodes: [SavedSeries.Episode] = []
                var loaded = true
                for season in current.suffix(2) {
                    guard let schedule: [TVmazeEpisode] = try? await get(Self.tvmazeBase + "seasons/\(season.id)/episodes") else {
                        loaded = false
                        break
                    }
                    episodes += schedule.compactMap { item in
                        guard let airing = item.airing, window.contains(airing.day) else { return nil }
                        return SavedSeries.Episode(season: item.season, number: item.number, name: item.name, day: airing.day, airsAt: airing.time)
                    }
                }
                if loaded { return series(episodes, complete: true) }
            }
            tvmazeAnswered = false
        case .none:
            break
        case .unavailable:
            tvmazeAnswered = false
        }

        // Without TVmaze, TMDb knows the next episode's day but not its time.
        guard let tmdbID = Int(detail.tmdbId ?? ""), tmdbID > 0 else { return series([], complete: tvmazeAnswered) }
        let tmdb: TMDbSeries
        do {
            tmdb = try await get(TVTMDbStore.urlRequest("tv/\(tmdbID)", language: VividAppLanguage.tmdbLanguage).url?.absoluteString ?? "")
        } catch RelayError.notFound {
            return series([], complete: tvmazeAnswered)
        } catch {
            return series([], complete: false)
        }
        guard let next = tmdb.next_episode_to_air, let day = Self.localDay(next.air_date), window.contains(day) else {
            return series([], complete: tvmazeAnswered)
        }
        return series(
            [SavedSeries.Episode(season: next.season_number, number: next.episode_number, name: next.name, day: day, airsAt: nil)],
            complete: tvmazeAnswered
        )
    }

    // MARK: TVmaze

    private struct TVmazeShow: Decodable { let id: Int }
    private struct TVmazeSeason: Decodable {
        let id: Int
        let premiereDate: String?
        let endDate: String?
    }
    private struct TVmazeEpisode: Decodable {
        let season: Int?
        let number: Int?
        let name: String?
        let airdate: String?
        let airtime: String?
        let airstamp: String?

        var airing: (day: Date, time: Date?)? {
            CalendarStore.airing(airdate: airdate, airtime: airtime, airstamp: airstamp)
        }
    }

    private struct TMDbExternalIDs: Decodable { let tvdb_id: Int?; let imdb_id: String? }
    private struct TMDbSeries: Decodable {
        struct Episode: Decodable {
            let air_date: String?
            let season_number: Int?
            let episode_number: Int?
            let name: String?
        }
        let next_episode_to_air: Episode?
    }

    /// TVmaze IDs found before, by TVDB or IMDb ID. They don't change.
    private static let tvmazeIDsKey = "vivid.calendar.tvmazeIDs.v1"
    private var tvmazeIDs: [String: Int] = UserDefaults.standard.dictionary(forKey: CalendarStore.tvmazeIDsKey) as? [String: Int] ?? [:]
    /// Lookups TVmaze had no show for, and when. The relay doesn't cache a
    /// miss, so they're kept for a few days rather than asked again on every
    /// refresh, which would spend the TVmaze limit every device shares.
    private static let tvmazeMissesKey = "vivid.calendar.tvmazeMisses.v1"
    private static let tvmazeMissLifetime: TimeInterval = 3 * 24 * 60 * 60
    private var tvmazeMisses: [String: Date] = (UserDefaults.standard.dictionary(forKey: CalendarStore.tvmazeMissesKey) as? [String: Date] ?? [:])
        .filter { Date().timeIntervalSince($0.value) < CalendarStore.tvmazeMissLifetime }

    private enum TVmazeMatch {
        case found(Int)
        /// No ID to look up by, or TVmaze has no show for it.
        case none
        /// The relay, TVmaze or TMDb was busy or unreachable.
        case unavailable
    }

    private func tvmazeID(for detail: ItemDetail) async -> TVmazeMatch {
        func tvdbValue(_ id: Int?) -> String? { id.flatMap { $0 > 0 ? String($0) : nil } }
        func imdbValue(_ id: String?) -> String? {
            id.flatMap { $0.range(of: "^tt[0-9]{7,10}$", options: .regularExpression) != nil ? $0 : nil }
        }
        var tvdb = tvdbValue(detail.tvdbId.flatMap(Int.init))
        var imdb = imdbValue(detail.imdbId)
        if tvdb == nil, imdb == nil, let tmdbID = Int(detail.tmdbId ?? ""), tmdbID > 0 {
            do {
                let ids: TMDbExternalIDs = try await get(TVTMDbStore.relayBase + "tv/\(tmdbID)/external_ids")
                tvdb = tvdbValue(ids.tvdb_id)
                imdb = imdbValue(ids.imdb_id)
            } catch RelayError.notFound {
            } catch {
                return .unavailable
            }
        }
        for (name, value) in [("thetvdb", tvdb), ("imdb", imdb)] {
            guard let value else { continue }
            let key = "\(name):\(value)"
            if let known = tvmazeIDs[key] { return .found(known) }
            if let missed = tvmazeMisses[key], Date().timeIntervalSince(missed) < Self.tvmazeMissLifetime { continue }
            do {
                let show: TVmazeShow = try await get(Self.tvmazeBase + "lookup/shows?\(name)=\(value)")
                tvmazeIDs[key] = show.id
                UserDefaults.standard.set(tvmazeIDs, forKey: Self.tvmazeIDsKey)
                return .found(show.id)
            } catch RelayError.notFound {
                tvmazeMisses[key] = Date()
                UserDefaults.standard.set(tvmazeMisses, forKey: Self.tvmazeMissesKey)
            } catch {
                // Busy or unreachable: TMDb's date stands in this time.
                return .unavailable
            }
        }
        return .none
    }

    // MARK: Trending

    /// Loads Trending when the page shows or its filter changes. After a
    /// change it waits a moment first, so ticking several choices reads the
    /// lists once, after the last; what's on hand is filtered meanwhile, and
    /// the page counts as loading.
    func loadTrendingAfterFilterChange() async {
        prepare(context)
        if trendingNeedsFilterReload, TVTMDbStore.shared.isConfigured {
            // A newer change's wait is left alone when this one ends.
            filterWait += 1
            let wait = filterWait
            isWaitingForFilterReload = true
            try? await Task.sleep(for: .milliseconds(700))
            if filterWait == wait { isWaitingForFilterReload = false }
            guard !Task.isCancelled else { return }
        }
        await loadTrending()
    }

    func loadTrending(force: Bool = false) async {
        let context = context
        prepare(context)
        let filter = trendingFilter
        let key = trendingLoadKey
        if let trendingLoad, trendingLoad.context == key {
            await trendingLoad.task.value
            return
        }
        // A load for the filter's earlier choices is no longer wanted.
        trendingLoad?.task.cancel()
        trendingLoad = nil
        // A file saved before the Popular rails has none yet, so it loads
        // now rather than in 6 hours, and lists read for other filter
        // choices or on an earlier day, whose dates have moved on, load now
        // too.
        if !force, saved.popularSeries != nil, saved.popularMovies != nil, !trendingNeedsFilterReload,
           let trendingLoadedAt, Calendar.current.isDateInToday(trendingLoadedAt),
           Date().timeIntervalSince(trendingLoadedAt) < 6 * 60 * 60 { return }
        guard TVTMDbStore.shared.isConfigured else { return }
        let task = Task { await fetchTrending(context: context, filter: filter, key: key) }
        trendingLoad = (key, task)
        await task.value
        if trendingLoad?.task == task { trendingLoad = nil }
    }

    /// The first and last days Trending and the Popular rails ask TMDb for.
    /// Popular is out already: the year up to yesterday.
    nonisolated static func trendingDates(
        now: Date = Date(), calendar: Calendar = .current
    ) -> (from: String, to: String, popularFrom: String, popularTo: String) {
        let start = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> String {
            dayString(calendar.date(byAdding: .day, value: offset, to: start) ?? start, calendar: calendar)
        }
        return (day(0), day(trendingDays), day(-popularDays), day(-1))
    }

    private func fetchTrending(context: String, filter: CalendarTrendingFilter, key: String) async {
        let (from, to, since, until) = Self.trendingDates()
        async let series = trending(
            media: "tv", kind: .series, query: ["first_air_date.gte": from, "first_air_date.lte": to], filter: filter)
        async let movies = trending(
            media: "movie", kind: .movie, query: ["primary_release_date.gte": from, "primary_release_date.lte": to], filter: filter)
        async let popularTV = trending(
            media: "tv", kind: .series, query: ["first_air_date.gte": since, "first_air_date.lte": until], filter: filter)
        async let popularFilms = trending(
            media: "movie", kind: .movie, query: ["primary_release_date.gte": since, "primary_release_date.lte": until], filter: filter)
        let (seriesResult, moviesResult) = await (series, movies)
        let (popularSeriesResult, popularMoviesResult) = await (popularTV, popularFilms)
        guard self.context == context, trendingLoadKey == key, !Task.isCancelled else { return }
        // Lists read for the earlier choices are dropped, even one that
        // failed now, so they never show as if read for these.
        let replacesAll = trendingNeedsFilterReload
        if let popularSeriesResult {
            allPopularSeries = popularSeriesResult.titles
            saved.popularSeries = popularSeriesResult.titles
        } else if replacesAll {
            allPopularSeries = []
            saved.popularSeries = nil
        }
        if let popularMoviesResult {
            allPopularMovies = popularMoviesResult.titles
            saved.popularMovies = popularMoviesResult.titles
            popularMoviesUnchecked = !popularMoviesResult.exclusionsChecked
        } else if replacesAll {
            allPopularMovies = []
            saved.popularMovies = nil
            popularMoviesUnchecked = false
        }
        if let seriesResult {
            allTrendingSeries = seriesResult.titles
            saved.trendingSeries = seriesResult.titles
        } else if replacesAll {
            allTrendingSeries = []
            saved.trendingSeries = []
        }
        if let moviesResult {
            allTrendingMovies = moviesResult.titles
            saved.trendingMovies = moviesResult.titles
            trendingMoviesUnchecked = !moviesResult.exclusionsChecked
        } else if replacesAll {
            allTrendingMovies = []
            saved.trendingMovies = []
            trendingMoviesUnchecked = false
        }
        saved.trendingFilterKey = filter.key
        // A list that failed, or that a filtered read left incomplete, is
        // tried again on the next visit, not in 6 hours, the Popular ones
        // included. An incomplete list still shows what it has.
        trendingSeriesFailed = seriesResult?.isComplete != true
        trendingMoviesFailed = moviesResult?.isComplete != true
        popularSeriesFailed = popularSeriesResult?.isComplete != true
        popularMoviesFailed = popularMoviesResult?.isComplete != true
        // A refresh that failed in part forgets the last good load, so the
        // next visit tries again even inside the 6 hours.
        trendingLoadedAt = nil
        saved.trendingSavedAt = nil
        saved.filteredTrendingSavedAt = nil
        if !trendingFailed {
            trendingLoadedAt = Date()
            if filter.key.isEmpty {
                saved.trendingSavedAt = trendingLoadedAt
            } else {
                saved.filteredTrendingSavedAt = trendingLoadedAt
            }
        }
        save()
    }

    /// One Trending list as read: its titles, and whether every request
    /// for it answered and covered the displayed titles.
    struct ListRead {
        var titles: [TrendingTitle]
        var isComplete: Bool
        /// False when a lookup that says which films are from a hidden
        /// country, or from Japan for Hide anime, failed or fell short. The titles are
        /// then the ones read, with those films still among them.
        var exclusionsChecked = true
    }

    /// One page of a TMDb list, or nil when the request failed. The tests
    /// stand in for the relay with this.
    typealias DiscoverFetch = @Sendable (
        _ media: String, _ query: [String: String], _ page: Int, _ localized: Bool
    ) async -> TVTMDbStore.DiscoverPage?

    nonisolated static let relayFetch: DiscoverFetch = { media, query, page, localized in
        try? await TVTMDbStore.shared.discover(media: media, query: query, page: page, localized: localized)
    }

    /// A list's per-country reads go this many at a time, so ticking many
    /// countries doesn't send every request at once. The four lists load
    /// together, so that's at most 12 in flight.
    nonisolated static let countryReadsAtOnce = 3

    /// The most popular titles in the window, for the filter. With no filter
    /// that's two pages. "Only show" choices go to TMDb, a read for each
    /// country (see `onlyCountryList`); with "Hide" ones, pages are read
    /// until enough titles are left, up to five. Results without a poster
    /// or a date are left out. Nil when the list couldn't be read at all.
    private func trending(
        media: String, kind: TrendingTitle.Kind, query window: [String: String], filter: CalendarTrendingFilter
    ) async -> ListRead? {
        let request = filter.request(for: kind)
        if request.isEmpty { return ListRead(titles: [], isComplete: true) }
        var query = window
        if let genres = request.genres { query["with_genres"] = genres }

        if !request.onlyCountries.isEmpty {
            return await Self.onlyCountryList(
                request, media: media, kind: kind, query: query, filter: filter, fetch: Self.relayFetch)
        }

        return await Self.pagedList(
            request, media: media, kind: kind, query: query, filter: filter, fetch: Self.relayFetch)
    }

    /// The list without "Only show" countries: pages read until enough
    /// titles are left, up to five. Movies from hidden countries are tagged
    /// as the list is read, so the count of titles left is right before
    /// deciding to read on.
    static func pagedList(
        _ request: CalendarTrendingFilter.Request, media: String, kind: TrendingTitle.Kind,
        query: [String: String], filter: CalendarTrendingFilter, fetch: @escaping DiscoverFetch
    ) async -> ListRead? {
        let tagger = CountryTagger(countries: request.tagCountries, media: media, query: query, fetch: fetch)
        var results: [TVTMDbStore.DiscoverPage.Result] = []
        var seen = Set<Int>()
        var isComplete = true
        let pages = filter.isActive ? trendingMaxPages : 2
        for page in 1...pages {
            guard let result = await fetch(media, query, page, true) else {
                if page == 1 { return nil }
                isComplete = false
                break
            }
            results += result.results.filter { seen.insert($0.id).inserted }
            if (result.totalPages ?? 1) <= page || result.results.isEmpty || Task.isCancelled { break }
            guard filter.isActive, page >= 2 else { continue }
            guard await tagger.tag() else {
                isComplete = false
                continue
            }
            let left = results.lazy
                .compactMap { title(Discovered(result: $0, countries: tagger.countries(for: $0.id)), kind: kind) }
                .filter(filter.matches).count
            if left >= trendingListSize { break }
        }
        // Retry any lookup that failed earlier from where it stopped.
        // With no titles there is nothing to look up, and a cancelled read
        // asks for nothing more.
        var tagged = true
        if !results.isEmpty, !Task.isCancelled {
            tagged = await tagger.tag()
        }
        let found = results.map { Discovered(result: $0, countries: tagger.countries(for: $0.id)) }
        return listRead(found, kind: kind, filter: filter, complete: isComplete, tagged: tagged, caps: tagger.caps)
    }

    /// "Only show" countries: one read for each, merged by popularity,
    /// because TMDb takes one country at a time. Every country reads its
    /// first page. After that a country reads on, up to five pages, only
    /// while the list is short of 40 titles or the last title it read is
    /// still more popular than the 40th: only then could its next page hold
    /// a title that belongs in the list. So a title from any country's
    /// second page isn't missed, and co-productions that several countries
    /// share don't leave the list short.
    ///
    /// The count is of the titles the filter keeps, after Hide anime's
    /// lookup of Japan's list has tagged the co-productions read so far, so
    /// a film that lookup drops is never counted as one of the 40. When
    /// Japan is one of several countries its own read is that lookup: it
    /// keeps reading while a Japanese tag could hide a displayed film.
    static func onlyCountryList(
        _ request: CalendarTrendingFilter.Request, media: String, kind: TrendingTitle.Kind,
        query: [String: String], filter: CalendarTrendingFilter, fetch: @escaping DiscoverFetch
    ) async -> ListRead? {
        var reads = Dictionary(request.onlyCountries.map { ($0, CountryRead()) }, uniquingKeysWith: { first, _ in first })
        let tagger = CountryTagger(countries: request.tagCountries, media: media, query: query, fetch: fetch)
        var found: [Discovered] = []
        var tagged = true
        var due = reads.keys.sorted()
        while !due.isEmpty {
            let pages = await nextPages(of: due, reads: reads, media: media, query: query, fetch: fetch)
            for (country, page) in pages { reads[country]?.add(page) }
            found = merged(reads)
            if Task.isCancelled { break }
            if !request.tagCountries.isEmpty, !found.isEmpty {
                tagged = await tagger.tag()
                for index in found.indices {
                    found[index].countries.formUnion(tagger.countries(for: found[index].result.id))
                }
            }
            let kept = found.compactMap { item -> KeptTitle? in
                guard title(item, kind: kind).map(filter.matches) == true else { return nil }
                return KeptTitle(popularity: item.result.popularity ?? 0, countries: item.countries,
                                 animated: item.result.genreIds?.contains(CalendarTrendingFilter.Genre.animationId) == true)
            }
            due = countriesToReadOn(reads, kept: tagged ? kept : [])
            // Japan doubles as an exclusion lookup. A co-production can
            // rank lower here than on the other country's cached pages.
            if kind == .movie, filter.hidesAnime, let japan = reads["JP"], !japan.isDone, !japan.failed,
               !due.contains("JP"), kept.prefix(trendingListSize).contains(where: \.animated) {
                due.append("JP")
            }
        }
        guard reads.values.contains(where: { $0.pagesRead > 0 }) else { return nil }
        var caps = tagger.caps
        if filter.hidesAnime, kind == .movie, reads.count > 1, let japan = reads["JP"] {
            if japan.failed { tagged = false }
            if japan.pagesRead == trendingMaxPages, !japan.exhausted { caps.insert("JP") }
        }
        return listRead(found, kind: kind, filter: filter, complete: !reads.values.contains(where: \.failed),
                        tagged: tagged, caps: caps)
    }

    /// A later page could still tag a film regardless of its popularity
    /// in another cached query. Only flag a gap if it could affect the rail.
    private static func listRead(
        _ found: [Discovered], kind: TrendingTitle.Kind, filter: CalendarTrendingFilter,
        complete: Bool, tagged: Bool, caps: Set<String>
    ) -> ListRead {
        var checked = tagged
        var shown = 0
        let titles = found.compactMap { item -> TrendingTitle? in
            guard let title = title(item, kind: kind) else { return nil }
            if checked, !caps.isEmpty, shown < trendingListSize, filter.matches(title) {
                shown += 1
                for country in caps {
                    var candidate = title
                    candidate.countries = (title.countries ?? []) + [country]
                    if !filter.matches(candidate) {
                        checked = false
                        break
                    }
                }
            }
            return title
        }
        return ListRead(titles: titles, isComplete: complete && checked, exclusionsChecked: checked)
    }

    /// One "Only show" country's list, as far as it has been read.
    struct CountryRead: Sendable {
        var results: [TVTMDbStore.DiscoverPage.Result] = []
        var pagesRead = 0
        /// The least popular title read: nothing on a later page beats it.
        var lowest = Double.infinity
        /// Reaching the page cap stops paging but doesn't exhaust the list.
        var exhausted = false
        var isDone: Bool { exhausted || pagesRead >= CalendarStore.trendingMaxPages }
        /// A page didn't answer. The list keeps what it read before.
        var failed = false

        mutating func add(_ page: TVTMDbStore.DiscoverPage?) {
            guard let page else { failed = true; return }
            pagesRead += 1
            results += page.results
            if let lowest = page.results.compactMap(\.popularity).min() { self.lowest = min(self.lowest, lowest) }
            exhausted = (page.totalPages ?? 1) <= pagesRead || page.results.isEmpty
        }
    }

    /// A title the filter keeps, with the countries it has been read for.
    struct KeptTitle: Sendable {
        var popularity: Double
        var countries: Set<String>
        var animated: Bool
    }

    /// The countries whose next page could still hold one of the list's 40
    /// titles: every one with pages left while fewer are kept, then only
    /// those whose last title read is more popular than the 40th kept. A
    /// country whose last title ties with the 40th reads on only when a kept
    /// title just as popular isn't tagged with it yet: its next page can hold
    /// that title too, such as a co-production that page would tag.
    nonisolated static func countriesToReadOn(_ reads: [String: CountryRead], kept: [KeptTitle]) -> [String] {
        guard kept.count >= trendingListSize else {
            return reads.filter { !$0.value.isDone && !$0.value.failed }.keys.sorted()
        }
        let floor = kept.map(\.popularity).sorted(by: >)[trendingListSize - 1]
        return reads.filter { country, read in
            guard !read.isDone, !read.failed else { return false }
            if read.lowest > floor { return true }
            return read.lowest == floor
                && kept.contains { $0.popularity == floor && !$0.countries.contains(country) }
        }.keys.sorted()
    }

    /// Every country's titles, most popular first, each with the countries
    /// it was read for.
    private static func merged(_ reads: [String: CountryRead]) -> [Discovered] {
        var merged: [Int: Discovered] = [:]
        for (country, read) in reads {
            for result in read.results {
                merged[result.id, default: Discovered(result: result)].countries.insert(country)
            }
        }
        return merged.values.sorted { lhs, rhs in
            let left = lhs.result.popularity ?? 0, right = rhs.result.popularity ?? 0
            return left != right ? left > right : lhs.result.id < rhs.result.id
        }
    }

    /// A discover result with the countries the store found it in.
    private struct Discovered {
        let result: TVTMDbStore.DiscoverPage.Result
        var countries: Set<String> = []
    }

    nonisolated private static func title(_ found: Discovered, kind: TrendingTitle.Kind) -> TrendingTitle? {
        let item = found.result
        guard let name = item.title ?? item.name, let posterPath = item.posterPath,
              let day = localDay(item.releaseDate ?? item.firstAirDate) else { return nil }
        let countries = found.countries.union(item.originCountry ?? [])
        return TrendingTitle(
            tmdbId: item.id, kind: kind, title: name, overview: item.overview,
            posterURL: URL(string: "https://image.tmdb.org/t/p/w342" + posterPath), day: day,
            genreIds: item.genreIds, originalLanguage: item.originalLanguage,
            countries: countries.isEmpty ? nil : countries.sorted()
        )
    }

    nonisolated private static func countryQuery(_ query: [String: String], _ country: String) -> [String: String] {
        query.merging(["with_origin_country": country]) { _, new in new }
    }

    /// Reads the next page of each of these countries' lists,
    /// `countryReadsAtOnce` at a time, starting the next as each one
    /// finishes, as Upcoming's lookups do.
    private static func nextPages(
        of countries: [String], reads: [String: CountryRead], media: String, query: [String: String],
        fetch: @escaping DiscoverFetch
    ) async -> [(country: String, page: TVTMDbStore.DiscoverPage?)] {
        var pages: [(country: String, page: TVTMDbStore.DiscoverPage?)] = []
        var next = 0
        await withTaskGroup(of: (String, TVTMDbStore.DiscoverPage?).self) { group in
            func start() {
                guard next < countries.count else { return }
                let country = countries[next]
                let countryQuery = countryQuery(query, country)
                let page = (reads[country]?.pagesRead ?? 0) + 1
                next += 1
                group.addTask { (country, await fetch(media, countryQuery, page, true)) }
            }
            for _ in 0..<countryReadsAtOnce { start() }
            for await (country, page) in group {
                pages.append((country: country, page: page))
                if !Task.isCancelled { start() }
            }
        }
        return pages
    }

    /// TMDb's movie lists don't say where a film is from, so each hidden
    /// country's own list for the same window tags the films it has.
    /// The relay caches queries separately, so their popularity scores
    /// can differ. Read to the end or the five-page limit.
    @MainActor
    private final class CountryTagger {
        private struct Progress: Sendable {
            var ids = Set<Int>()
            var pagesRead = 0
            var isDone = false
        }

        private var progress: [String: Progress]
        private let media: String
        private let query: [String: String]
        private let fetch: DiscoverFetch

        init(
            countries: [String], media: String, query: [String: String],
            fetch: @escaping DiscoverFetch = CalendarStore.relayFetch
        ) {
            progress = Dictionary(uniqueKeysWithValues: countries.map { ($0, Progress()) })
            self.media = media
            self.query = query
            self.fetch = fetch
        }

        var caps: Set<String> {
            Set(progress.filter { !$0.value.isDone && $0.value.pagesRead == CalendarStore.trendingMaxPages }.keys)
        }

        func countries(for id: Int) -> Set<String> {
            Set(progress.compactMap { $0.value.ids.contains(id) ? $0.key : nil })
        }

        /// A failed country read resumes where it stopped next time.
        func tag() async -> Bool {
            var isComplete = true
            let remaining = progress.filter { !$0.value.isDone && $0.value.pagesRead < CalendarStore.trendingMaxPages }
            let reads = remaining.sorted { $0.key < $1.key }.map {
                (country: $0.key, progress: $0.value, query: CalendarStore.countryQuery(query, $0.key))
            }
            let media = media, fetch = fetch
            var next = 0
            var finished: [(String, Progress, Bool)] = []
            await withTaskGroup(of: (String, Progress, Bool).self) { group in
                func start() {
                    guard next < reads.count else { return }
                    let read = reads[next]
                    next += 1
                    group.addTask {
                        let (progress, ok) = await Self.read(
                            read.progress, media: media, query: read.query, fetch: fetch)
                        return (read.country, progress, ok)
                    }
                }
                for _ in 0..<CalendarStore.countryReadsAtOnce { start() }
                for await result in group {
                    finished.append(result)
                    if !Task.isCancelled { start() }
                }
            }
            for (country, read, ok) in finished {
                progress[country] = read
                if !ok { isComplete = false }
            }
            return isComplete
        }

        private static func read(
            _ start: Progress, media: String, query: [String: String], fetch: DiscoverFetch
        ) async -> (Progress, Bool) {
            var progress = start
            while !progress.isDone, progress.pagesRead < CalendarStore.trendingMaxPages {
                guard let page = await fetch(media, query, progress.pagesRead + 1, false) else { return (progress, false) }
                progress.pagesRead += 1
                progress.ids.formUnion(page.results.map(\.id))
                if (page.totalPages ?? 1) <= progress.pagesRead || page.results.isEmpty { progress.isDone = true }
                if Task.isCancelled { break }
            }
            return (progress, true)
        }
    }

    // MARK: Saved on the device

    /// One profile's Calendar, in the Caches folder, so the system can clear
    /// it when space runs low: which series are in its Continue Watching and
    /// Watchlist, their titles, posters and air dates, and Trending.
    struct Saved: Codable {
        /// Saved days are local, so another time zone starts again.
        var timeZone = TimeZone.current.identifier
        /// TMDb's episode names and Trending come in Vivid's language, so
        /// another language starts again too. `nil` is English.
        var language = VividAppLanguage.tmdbLanguage
        var candidates: [Candidate] = []
        var series: [String: SavedSeries] = [:]
        var trendingSeries: [TrendingTitle] = []
        var trendingMovies: [TrendingTitle] = []
        var trendingSavedAt: Date?
        /// Optional, so a file saved before the Popular rails still reads.
        var popularSeries: [TrendingTitle]?
        var popularMovies: [TrendingTitle]?
        /// The Trending filter the lists were read for. Optional, so a file
        /// saved before the filter reads as read with none.
        var trendingFilterKey: String?
        /// When lists read with a filter were saved. Kept apart from
        /// `trendingSavedAt`, which earlier builds read as "fresh unfiltered
        /// lists", so they load their own after a rollback.
        var filteredTrendingSavedAt: Date?
        /// When Upcoming last read the profile's series. A file saved by a
        /// Trending visit alone has none, so the Upcoming widget doesn't take
        /// its empty list as "nothing coming". Optional for older files.
        var upcomingLoadedAt: Date?
        /// Finished shows still running, and when each was last looked up,
        /// and when that was last done. Optional for older files.
        var finished: [String: Date]?
        var finishedCheckedAt: Date?
        /// Earlier builds read TMDb's and TVmaze's dates in the device's own
        /// calendar, which gave wrong days unless it was Gregorian. Their
        /// files don't have this.
        var datesAreGregorian: Bool? = true

        /// Drops what an earlier build may have saved on the wrong day, and
        /// has every series looked up again. An episode with an exact time
        /// always had the right day, so it stays, along with its alert.
        mutating func dropMisreadDates() {
            for id in series.keys {
                series[id]?.episodes.removeAll { $0.airsAt == nil }
                series[id]?.refreshAfter = .distantPast
            }
            // With nothing left, the widget waits for the new look-up rather
            // than saying nothing is coming.
            if series.values.allSatisfy(\.episodes.isEmpty) { upcomingLoadedAt = nil }
            trendingSeries = []
            trendingMovies = []
            popularSeries = nil
            popularMovies = nil
            trendingSavedAt = nil
            filteredTrendingSavedAt = nil
        }
    }

    /// Reads and writes in order, off the main thread.
    nonisolated private static let files = DispatchQueue(label: "co.vividapp.calendar.saved", qos: .utility)

    /// A folder for each server account, so deleting the account removes
    /// every profile's file.
    nonisolated private static func folder(serverID: String, accountID: String) -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let account = SHA256.hash(data: Data("\(serverID)\n\(accountID)".utf8)).map { String(format: "%02x", $0) }.joined()
        return caches.appendingPathComponent("Vivid/Calendar/v1/\(account)", isDirectory: true)
    }

    nonisolated private static func savedFileURL() -> URL? {
        guard let identity = VividCacheScope.currentIdentity,
              let folder = folder(serverID: identity.serverID, accountID: identity.accountID) else { return nil }
        let scope = VividCacheScope.key(serverID: identity.serverID, accountID: identity.accountID, profileID: identity.profileID)
        return folder.appendingPathComponent(scope + ".json")
    }

    nonisolated private static func read(_ url: URL?) -> Saved {
        guard let url else { return Saved() }
        return files.sync { try? Data(contentsOf: url) }.map { decodeSaved($0) } ?? Saved()
    }

    nonisolated static func decodeSaved(_ data: Data, calendar: Calendar = .current) -> Saved {
        guard var saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.timeZone == TimeZone.current.identifier,
              saved.language == VividAppLanguage.tmdbLanguage else { return Saved() }
        // A series saved by an earlier build only for being in history.
        saved.candidates.removeAll { $0.sources.isEmpty }
        if saved.datesAreGregorian != true, calendar.identifier != .gregorian { saved.dropMisreadDates() }
        saved.datesAreGregorian = true
        return saved
    }

    private func save() {
        guard let url = savedURL, let data = try? JSONEncoder().encode(saved) else { return }
        Self.files.async {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Removes what the Calendar keeps for every profile of a deleted account.
    nonisolated static func deleteSavedData(serverID: String, accountID: String) {
        guard let folder = folder(serverID: serverID, accountID: accountID) else { return }
        files.async { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: Requests and dates

    private enum RelayError: Error { case notFound, unavailable }

    private func get<T: Decodable>(_ address: String) async throws -> T {
        guard let url = URL(string: address) else { throw RelayError.unavailable }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw RelayError.notFound }
        guard status == 200, data.count <= 2_000_000 else { throw RelayError.unavailable }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// The local day and time a TVmaze episode airs. `airstamp` is UTC, so a
    /// 9 pm US show lands on the next morning in Australia. TVmaze leaves
    /// `airtime` empty for a streaming drop and puts a placeholder time in
    /// `airstamp`, so that keeps the day it lists, with no time.
    nonisolated static func airing(
        airdate: String?, airtime: String?, airstamp: String?, calendar: Calendar = .current
    ) -> (day: Date, time: Date?)? {
        if let airtime, !airtime.isEmpty, let airstamp,
           let time = ISO8601DateFormatter().date(from: airstamp) {
            return (calendar.startOfDay(for: time), time)
        }
        return localDay(airdate, calendar: calendar).map { ($0, nil) }
    }

    /// A "yyyy-MM-dd" date as that day here. Built from its parts, so the day
    /// never shifts in a time zone behind UTC. TMDb's and TVmaze's dates are
    /// Gregorian whatever calendar the device uses, so only `calendar`'s time
    /// zone counts.
    nonisolated static func localDay(_ text: String?, calendar: Calendar = .current) -> Date? {
        guard let parts = text?.split(separator: "-").compactMap({ Int($0) }), parts.count == 3 else { return nil }
        return gregorian(calendar.timeZone).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// The reverse of `localDay`: the day `date` falls on here, as TMDb
    /// writes it.
    nonisolated static func dayString(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = gregorian(calendar.timeZone).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    nonisolated private static func gregorian(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}
