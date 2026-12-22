import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Home's fallback refresh, its retries after a failure, and the entry rules
/// that use rows fetched moments ago instead of asking again. Runs on iPhone
/// and Apple TV, which share the schedule.
final class HomeRefreshScheduleTests: XCTestCase {
    func testForegroundRefreshIgnoresBriefInterruptions() {
        var refresh = ForegroundRefresh()
        XCTAssertFalse(refresh.shouldRefresh(on: .inactive))
        XCTAssertTrue(refresh.shouldRefresh(on: .active))
        XCTAssertFalse(refresh.shouldRefresh(on: .inactive))
        XCTAssertFalse(refresh.shouldRefresh(on: .active))
        XCTAssertFalse(refresh.shouldRefresh(on: .background))
        XCTAssertFalse(refresh.shouldRefresh(on: .inactive))
        XCTAssertTrue(refresh.shouldRefresh(on: .active))
        XCTAssertFalse(refresh.shouldRefresh(on: .active))
    }

    private struct StubFailure: Error {}

    private func makeRow(_ id: String, itemID: String) throws -> ResolvedSection {
        let json: [String: Any] = ["contentId": itemID, "type": "movie", "title": "Test Item"]
        let item = try JSONDecoder().decode(SectionItem.self, from: JSONSerialization.data(withJSONObject: json))
        return ResolvedSection(
            id: id, sectionType: "latest", title: id, featured: false, itemLimit: nil,
            totalCount: 1, isCustom: false, customized: false, items: [item]
        )
    }

    private func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// Stands in for the shared Home fetch: each fetch records its rows and
    /// time as `StartupContentPrefetcher` does, and `dropCache` stands in for
    /// a change that removes the cached Home rows.
    @MainActor
    private final class SharedFetch {
        /// Each fetch answers with the next row as Home's only row.
        var rows: [ResolvedSection]
        var requests = 0
        var fails = false
        var recent: RecentHomeSections?

        init(_ rows: ResolvedSection...) { self.rows = rows }

        func fetch() throws -> SectionsResponse {
            requests += 1
            if fails { throw StubFailure() }
            let response = SectionsResponse(sections: rows.isEmpty ? [] : [rows[min(requests, rows.count) - 1]])
            recent = RecentHomeSections(response: response, fetchedAt: Date())
            return response
        }

        func dropCache() { recent = nil }

        @MainActor
        func model(fallbackInterval: Duration? = nil) -> HomeViewModel {
            HomeViewModel(
                fetchHomeSections: { try await self.fetch() },
                recentHomeSections: { self.recent },
                fallbackInterval: fallbackInterval
            )
        }
    }

    /// Records the fallback loop's waits and how often it checks the front.
    @MainActor
    private final class LoopProbe {
        var waits: [Duration] = []
        var checks = 0
    }

    // MARK: Schedule

    func testNothingFetchedYetIsDueAtOnce() {
        XCTAssertEqual(HomeRefreshSchedule().delay(at: Date()), .zero)
    }

    func testFallbackCountsFromTheLastSuccess() {
        let start = Date()
        var schedule = HomeRefreshSchedule()
        schedule.recordSuccess(at: start)

        XCTAssertEqual(schedule.fallbackInterval, .seconds(300))
        XCTAssertEqual(seconds(schedule.delay(at: start)), 300, accuracy: 0.01)
        XCTAssertEqual(seconds(schedule.delay(at: start.addingTimeInterval(100))), 200, accuracy: 0.01)
        XCTAssertEqual(schedule.delay(at: start.addingTimeInterval(300)), .zero)
        XCTAssertEqual(schedule.delay(at: start.addingTimeInterval(3_600)), .zero)

        // A later refresh, such as one after playback, moves the next one back.
        schedule.recordSuccess(at: start.addingTimeInterval(250))
        XCTAssertEqual(seconds(schedule.delay(at: start.addingTimeInterval(300))), 250, accuracy: 0.01)
    }

    func testOnlyAppleTVSiloKeepsTheHalfHour() {
        for provider in [MediaServerProvider.silo, .emby, .jellyfin] {
            XCTAssertEqual(HomeRefreshSchedule.fallbackInterval(for: provider, onTelevision: false), .seconds(300))
        }
        XCTAssertEqual(HomeRefreshSchedule.fallbackInterval(for: .silo, onTelevision: true), .seconds(1_800))
        XCTAssertEqual(HomeRefreshSchedule.fallbackInterval(for: .emby, onTelevision: true), .seconds(300))
        XCTAssertEqual(HomeRefreshSchedule.fallbackInterval(for: .jellyfin, onTelevision: true), .seconds(300))
    }

    func testFailuresBackOffToAMinute() {
        XCTAssertEqual(HomeRefreshSchedule.retryDelay(afterFailures: 0), .zero)
        let delays = (1...6).map { seconds(HomeRefreshSchedule.retryDelay(afterFailures: $0)) }
        XCTAssertEqual(delays, [10, 20, 40, 60, 60, 60])
        XCTAssertEqual(HomeRefreshSchedule.retryDelay(afterFailures: 10_000), .seconds(60))
    }

    func testRetryCountsFromTheLastFailureAndSuccessResetsIt() {
        let start = Date()
        var schedule = HomeRefreshSchedule()
        schedule.recordSuccess(at: start)
        schedule.recordFailure(at: start.addingTimeInterval(60))
        XCTAssertEqual(seconds(schedule.delay(at: start.addingTimeInterval(60))), 10, accuracy: 0.01)

        schedule.recordFailure(at: start.addingTimeInterval(70))
        XCTAssertEqual(schedule.consecutiveFailures, 2)
        XCTAssertEqual(seconds(schedule.delay(at: start.addingTimeInterval(75))), 15, accuracy: 0.01)

        schedule.recordSuccess(at: start.addingTimeInterval(90))
        XCTAssertEqual(schedule.consecutiveFailures, 0)
        XCTAssertNil(schedule.lastFailureAt)
        XCTAssertEqual(seconds(schedule.delay(at: start.addingTimeInterval(90))), 300, accuracy: 0.01)
    }

    func testFreshnessLastsThirtySecondsAndIgnoresAClockSetBack() {
        let start = Date()
        XCTAssertTrue(HomeRefreshSchedule.isFresh(start, at: start.addingTimeInterval(29.9)))
        XCTAssertFalse(HomeRefreshSchedule.isFresh(start, at: start.addingTimeInterval(30)))
        XCTAssertFalse(HomeRefreshSchedule.isFresh(start, at: start.addingTimeInterval(-60)))

        // Set back an hour, the wait is still at most the interval.
        var schedule = HomeRefreshSchedule()
        schedule.recordSuccess(at: start)
        XCTAssertEqual(schedule.delay(at: start.addingTimeInterval(-3_600)), .seconds(300))
    }

    // MARK: Home entry

    @MainActor
    func testEntryTakesUpRowsTheLaunchPrefetchJustFetched() async throws {
        ResponseCache.shared.remove(CacheKey.homeSections)
        let prefetched = try makeRow("latest", itemID: "prefetched")
        let shared = SharedFetch(try makeRow("latest", itemID: "fetched"))
        let fetchedAt = Date()
        shared.recent = RecentHomeSections(response: SectionsResponse(sections: [prefetched]), fetchedAt: fetchedAt)
        let model = shared.model()

        await model.refreshForHomeEntry(sinceLastHidden: nil, minimumTimeAway: 0, now: fetchedAt.addingTimeInterval(5))
        XCTAssertEqual(shared.requests, 0)
        XCTAssertEqual(model.sections.first?.items.map(\.contentId), ["prefetched"])
        XCTAssertEqual(model.refreshSchedule.lastSuccessAt, fetchedAt)

        // Once they're old, Home asks.
        await model.refreshForHomeEntry(sinceLastHidden: nil, minimumTimeAway: 0, now: fetchedAt.addingTimeInterval(31))
        XCTAssertEqual(shared.requests, 1)
        XCTAssertEqual(model.sections.first?.items.map(\.contentId), ["fetched"])
    }

    @MainActor
    func testEntryAsksWhenThePrefetchIsOld() async throws {
        ResponseCache.shared.remove(CacheKey.homeSections)
        let shared = SharedFetch(try makeRow("latest", itemID: "fresh"))
        shared.recent = RecentHomeSections(
            response: SectionsResponse(sections: [try makeRow("latest", itemID: "old")]),
            fetchedAt: Date().addingTimeInterval(-31)
        )
        let model = shared.model()

        await model.refreshForHomeEntry(sinceLastHidden: nil)
        XCTAssertEqual(shared.requests, 1)
        XCTAssertEqual(model.sections.first?.items.map(\.contentId), ["fresh"])
    }

    @MainActor
    func testEveryReturnAsksOnceRowsAreNoLongerFresh() async throws {
        ResponseCache.shared.remove(CacheKey.homeSections)
        let shared = SharedFetch(try makeRow("latest", itemID: "movie"))
        let model = shared.model()

        let now = Date()
        await model.refreshForHomeEntry(sinceLastHidden: nil, minimumTimeAway: 0, now: now)
        XCTAssertEqual(shared.requests, 1)
        await model.refreshForHomeEntry(sinceLastHidden: nil, minimumTimeAway: 0, now: now.addingTimeInterval(10))
        XCTAssertEqual(shared.requests, 1)
        await model.refreshForHomeEntry(sinceLastHidden: nil, minimumTimeAway: 0, now: now.addingTimeInterval(60))
        XCTAssertEqual(shared.requests, 2)
    }

    @MainActor
    func testDroppedHomeCacheMakesTheNextEntryAsk() async throws {
        ResponseCache.shared.remove(CacheKey.homeSections)
        let shared = SharedFetch(try makeRow("latest", itemID: "movie"))
        let model = shared.model()

        await model.refreshForHomeEntry(sinceLastHidden: nil, minimumTimeAway: 0)
        XCTAssertEqual(shared.requests, 1)
        // A watchlist or favourite change drops the cached Home rows.
        shared.dropCache()
        await model.refreshForHomeEntry(sinceLastHidden: nil, minimumTimeAway: 0)
        XCTAssertEqual(shared.requests, 2)
    }

    @MainActor
    func testQueuedRefreshAndShowingErrorBeatFreshRows() async throws {
        ResponseCache.shared.remove(CacheKey.homeSections)
        let before = try makeRow("continue", itemID: "before")
        let after = try makeRow("continue", itemID: "after")
        let shared = SharedFetch(before, after, after)
        let model = shared.model()

        await model.refreshForHomeEntry(sinceLastHidden: nil, minimumTimeAway: 0)
        XCTAssertEqual(shared.requests, 1)

        // Apple TV queues a playback refresh while Home is hidden.
        await model.refreshPlaybackSections(refreshImmediately: false)
        await model.refreshForHomeEntry(sinceLastHidden: Date())
        XCTAssertEqual(shared.requests, 2)
        XCTAssertEqual(model.sections.first?.items.map(\.contentId), ["after"])

        model.error = ErrorState(StubFailure())
        await model.refreshForHomeEntry(sinceLastHidden: nil, minimumTimeAway: 0)
        XCTAssertEqual(shared.requests, 3)
    }

    @MainActor
    func testFailedRefreshIsRetriedOnTheNextReturnAndSoonAfter() async throws {
        let row = try makeRow("latest", itemID: "cached")
        ResponseCache.shared.set(SectionsResponse(sections: [row]), for: CacheKey.homeSections)
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }
        let shared = SharedFetch(row)
        let model = shared.model()

        await model.refreshForHomeEntry(sinceLastHidden: nil, minimumTimeAway: 0)
        XCTAssertEqual(shared.requests, 1)
        shared.fails = true
        await model.loadSections()
        XCTAssertEqual(shared.requests, 2)
        XCTAssertEqual(model.refreshSchedule.consecutiveFailures, 1)
        XCTAssertNil(model.error, "cached rows stay instead of an error")
        XCTAssertLessThanOrEqual(model.refreshSchedule.delay(at: Date()), Duration.seconds(10))

        // The earlier success is still within thirty seconds, but a failure
        // since then means a return asks again.
        shared.fails = false
        await model.refreshForHomeEntry(sinceLastHidden: nil, minimumTimeAway: 0)
        XCTAssertEqual(shared.requests, 3)
        XCTAssertEqual(model.refreshSchedule.consecutiveFailures, 0)
        XCTAssertGreaterThan(model.refreshSchedule.delay(at: Date()), Duration.seconds(290))
    }

    @MainActor
    func testCancelledFetchIsNotAFailure() async throws {
        let row = try makeRow("latest", itemID: "cached")
        ResponseCache.shared.set(SectionsResponse(sections: [row]), for: CacheKey.homeSections)
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }
        let model = HomeViewModel(
            fetchHomeSections: { throw CancellationError() },
            recentHomeSections: { nil }
        )

        await model.loadSections()
        XCTAssertEqual(model.refreshSchedule.consecutiveFailures, 0)
    }

    @MainActor
    func testPlaybackRefreshBeatsFreshRows() async throws {
        ResponseCache.shared.remove(CacheKey.homeSections)
        let shared = SharedFetch(try makeRow("continue", itemID: "before"), try makeRow("continue", itemID: "after"))
        let model = shared.model()

        await model.refreshForHomeEntry(sinceLastHidden: nil, minimumTimeAway: 0)
        XCTAssertEqual(shared.requests, 1)
        await model.refreshPlaybackSections()
        XCTAssertEqual(shared.requests, 2)
        XCTAssertEqual(model.sections.first?.items.map(\.contentId), ["after"])
    }

    @MainActor
    func testModelUsesTheFallbackItIsGiven() {
        let model = SharedFetch().model(fallbackInterval: .seconds(1_800))
        XCTAssertEqual(model.refreshSchedule.fallbackInterval, .seconds(1_800))
    }

    @MainActor
    func testFallbackLoopStopsWhenHomeLeavesTheFront() async throws {
        ResponseCache.shared.remove(CacheKey.homeSections)
        let shared = SharedFetch()
        let model = shared.model()

        await model.refreshWhileInFront { false }
        XCTAssertEqual(shared.requests, 0)

        // Cancelled while it waits, as when Home leaves the front.
        let task = Task { await model.refreshWhileInFront { true } }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await task.value
        XCTAssertEqual(shared.requests, 0)
    }

    @MainActor
    func testFallbackWaitsUntilDueThenRefreshes() async throws {
        ResponseCache.shared.remove(CacheKey.homeSections)
        let shared = SharedFetch(try makeRow("latest", itemID: "movie"))
        // The default follows the signed-in server, which can be Apple TV's
        // half-hour Silo fallback.
        let model = shared.model(fallbackInterval: HomeRefreshSchedule.standardFallbackInterval)
        await model.loadSections()
        XCTAssertEqual(shared.requests, 1)
        let fetchedAt = try XCTUnwrap(model.refreshSchedule.lastSuccessAt)

        // A hundred seconds on, it waits out the rest and doesn't ask.
        let waiting = LoopProbe()
        await model.refreshWhileInFront(
            { waiting.checks += 1; return waiting.checks <= 2 },
            now: { fetchedAt.addingTimeInterval(100) },
            sleep: { waiting.waits.append($0) }
        )
        XCTAssertEqual(waiting.waits.map { seconds($0) }, [200])
        XCTAssertEqual(shared.requests, 1)

        // Once due, it waits the shortest pause and asks.
        let due = LoopProbe()
        await model.refreshWhileInFront(
            { due.checks += 1; return due.checks <= 2 },
            now: { fetchedAt.addingTimeInterval(301) },
            sleep: { due.waits.append($0) }
        )
        XCTAssertEqual(due.waits, [HomeRefreshSchedule.firstRetryDelay])
        XCTAssertEqual(shared.requests, 2)
    }

    @MainActor
    func testFallbackRetriesSoonAfterAFailure() async throws {
        // Cached rows, so the failure keeps them instead of retrying at once.
        let row = try makeRow("latest", itemID: "movie")
        ResponseCache.shared.set(SectionsResponse(sections: [row]), for: CacheKey.homeSections)
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }
        let shared = SharedFetch(row)
        shared.fails = true
        let model = shared.model()
        await model.loadSections()
        let failedAt = try XCTUnwrap(model.refreshSchedule.lastFailureAt)

        shared.fails = false
        let probe = LoopProbe()
        await model.refreshWhileInFront(
            { probe.checks += 1; return probe.checks <= 2 },
            now: { failedAt.addingTimeInterval(10) },
            sleep: { probe.waits.append($0) }
        )
        XCTAssertEqual(probe.waits, [HomeRefreshSchedule.firstRetryDelay])
        XCTAssertEqual(shared.requests, 2)
        XCTAssertEqual(model.refreshSchedule.consecutiveFailures, 0)
    }

    /// Pull to refresh or a playback refresh failing while the loop waits
    /// out the five minutes ends that wait, so the retry comes in ten
    /// seconds.
    @MainActor
    func testFailureElsewhereWakesTheFallbackWait() async throws {
        let row = try makeRow("latest", itemID: "movie")
        ResponseCache.shared.set(SectionsResponse(sections: [row]), for: CacheKey.homeSections)
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }
        let shared = SharedFetch(row)
        let model = shared.model(fallbackInterval: HomeRefreshSchedule.standardFallbackInterval)
        await model.loadSections()

        let probe = LoopProbe()
        let loop = Task {
            await model.refreshWhileInFront(
                { probe.waits.count < 2 },
                sleep: { wait in
                    probe.waits.append(wait)
                    // The first, long wait lasts until it's interrupted.
                    if probe.waits.count == 1 { try await Task.sleep(for: .seconds(3_600)) }
                }
            )
        }
        while probe.waits.isEmpty { await Task.yield() }
        XCTAssertGreaterThan(probe.waits[0], Duration.seconds(290))

        shared.fails = true
        await model.loadSections()
        // Bounded, so a wait that never wakes fails rather than hangs.
        for _ in 0..<200 where probe.waits.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        loop.cancel()
        await loop.value
        XCTAssertEqual(probe.waits.count, 2)
        XCTAssertEqual(probe.waits.last, HomeRefreshSchedule.firstRetryDelay)
    }

    /// Home comes back before the previous loop has finished: the old loop
    /// ending must leave the new loop's wait wakeable.
    @MainActor
    func testEndingLoopLeavesTheNewLoopsWaitWakeable() async throws {
        let row = try makeRow("latest", itemID: "movie")
        ResponseCache.shared.set(SectionsResponse(sections: [row]), for: CacheKey.homeSections)
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }
        let shared = SharedFetch(row)
        let model = shared.model(fallbackInterval: HomeRefreshSchedule.standardFallbackInterval)
        await model.loadSections()

        let old = LoopProbe()
        let oldLoop = Task {
            await model.refreshWhileInFront({ true }, sleep: { wait in
                old.waits.append(wait)
                try await Task.sleep(for: .seconds(3_600))
            })
        }
        while old.waits.isEmpty { await Task.yield() }

        let new = LoopProbe()
        let newLoop = Task {
            await model.refreshWhileInFront({ new.waits.count < 2 }, sleep: { wait in
                new.waits.append(wait)
                if new.waits.count == 1 { try await Task.sleep(for: .seconds(3_600)) }
            })
        }
        while new.waits.isEmpty { await Task.yield() }

        oldLoop.cancel()
        await oldLoop.value

        shared.fails = true
        await model.loadSections()
        for _ in 0..<200 where new.waits.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        newLoop.cancel()
        await newLoop.value
        XCTAssertEqual(new.waits.count, 2)
        XCTAssertEqual(new.waits.last, HomeRefreshSchedule.firstRetryDelay)
    }

    /// A first fetch that never lands, such as one cache drops kept
    /// overtaking, leaves the cached rows up but doesn't count as Home's
    /// first entry, so even Apple TV's quick return asks again.
    @MainActor
    func testOvertakenFirstFetchMakesTheNextEntryAsk() async throws {
        let row = try makeRow("latest", itemID: "cached")
        ResponseCache.shared.set(SectionsResponse(sections: [row]), for: CacheKey.homeSections)
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }
        var requests = 0
        let model = HomeViewModel(
            fetchHomeSections: {
                requests += 1
                if requests == 1 { throw CancellationError() }
                return SectionsResponse(sections: [row])
            },
            recentHomeSections: { nil }
        )

        await model.refreshForHomeEntry(sinceLastHidden: nil)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(model.sections.first?.items.map(\.contentId), ["cached"])
        await model.refreshForHomeEntry(sinceLastHidden: Date())
        XCTAssertEqual(requests, 2)
        // Now a fetch has landed, a quick return keeps the rows.
        await model.refreshForHomeEntry(sinceLastHidden: Date())
        XCTAssertEqual(requests, 2)
    }

    @MainActor
    func testDroppedHomeCacheBeatsAppleTVsQuickReturn() async throws {
        ResponseCache.shared.remove(CacheKey.homeSections)
        let shared = SharedFetch(try makeRow("latest", itemID: "before"), try makeRow("latest", itemID: "after"))
        let model = shared.model()

        await model.refreshForHomeEntry(sinceLastHidden: nil)
        XCTAssertEqual(shared.requests, 1)
        // A quick return keeps the rows.
        shared.dropCache()
        await model.refreshForHomeEntry(sinceLastHidden: Date())
        XCTAssertEqual(shared.requests, 1)

        // A watchlist or favourite change drops the Home cache entry.
        ResponseCache.shared.remove(CacheKey.homeSections)
        await model.refreshForHomeEntry(sinceLastHidden: Date())
        XCTAssertEqual(shared.requests, 2)
        XCTAssertEqual(model.sections.first?.items.map(\.contentId), ["after"])
    }

    // MARK: Shared fetch record

    @MainActor
    func testStartupReusesOnlyFreshRowsForTheSameViewer() throws {
        let now = Date()
        let response = SectionsResponse(sections: [try makeRow("latest", itemID: "movie")])
        defer { StartupContentPrefetcher.invalidateHomeSectionsInFlight() }
        StartupContentPrefetcher.rememberHomeSections(RecentHomeSections(response: response, fetchedAt: now), scope: "a")
        XCTAssertTrue(StartupContentPrefetcher.hasFreshHome(for: "a", at: now))
        XCTAssertFalse(StartupContentPrefetcher.hasFreshHome(for: "b", at: now))
        XCTAssertFalse(StartupContentPrefetcher.hasFreshHome(for: nil, at: now))
        XCTAssertFalse(StartupContentPrefetcher.hasFreshHome(for: "a", at: now.addingTimeInterval(30)))
        ResponseCache.shared.remove(CacheKey.homeSections)
        XCTAssertFalse(StartupContentPrefetcher.hasFreshHome(for: "a", at: now))
    }

    /// Goes through `StartupContentPrefetcher` itself: dropping the cached
    /// Home rows ends the shortcut, even after the snapshot fills the entry
    /// again as `TVHomeMetadataCache.hydrate()` does.
    @MainActor
    func testDroppedHomeCacheEndsTheSharedRowsEvenAfterARefill() throws {
        let response = SectionsResponse(sections: [try makeRow("latest", itemID: "movie")])
        defer { ResponseCache.shared.remove(CacheKey.homeSections) }

        StartupContentPrefetcher.rememberHomeSections(RecentHomeSections(response: response, fetchedAt: Date()))
        XCTAssertNotNil(StartupContentPrefetcher.currentHomeSections)
        ResponseCache.shared.remove(CacheKey.homeSections)
        XCTAssertNil(StartupContentPrefetcher.currentHomeSections)
        ResponseCache.shared.set(response, for: CacheKey.homeSections)
        XCTAssertNil(StartupContentPrefetcher.currentHomeSections)

        StartupContentPrefetcher.rememberHomeSections(RecentHomeSections(response: response, fetchedAt: Date()))
        XCTAssertNotNil(StartupContentPrefetcher.currentHomeSections)
        ResponseCache.shared.invalidateAllItemMetadata()
        ResponseCache.shared.set(response, for: CacheKey.homeSections)
        XCTAssertNil(StartupContentPrefetcher.currentHomeSections)

        // A removal while the fetch was still in flight counts against it.
        let generationAtStart = ResponseCache.shared.removalGeneration(of: CacheKey.homeSections)
        ResponseCache.shared.remove(CacheKey.homeSections)
        StartupContentPrefetcher.rememberHomeSections(
            RecentHomeSections(response: response, fetchedAt: Date()), cacheGenerationAtStart: generationAtStart
        )
        XCTAssertNil(StartupContentPrefetcher.currentHomeSections)

        StartupContentPrefetcher.rememberHomeSections(RecentHomeSections(response: response, fetchedAt: Date()))
        StartupContentPrefetcher.invalidateHomeSectionsInFlight()
        XCTAssertNil(StartupContentPrefetcher.currentHomeSections)
        XCTAssertNil(StartupContentPrefetcher.latestHomeSections)
    }

    func testRemovalGenerationMovesOnForEveryKindOfRemoval() async {
        await MainActor.run {
            let cache = ResponseCache.shared
            let key = CacheKey.homeSections
            var last = cache.removalGeneration(of: key)
            cache.set(1, for: key)
            XCTAssertEqual(cache.removalGeneration(of: key), last, "a write isn't a removal")
            cache.remove(key)
            XCTAssertGreaterThan(cache.removalGeneration(of: key), last)
            last = cache.removalGeneration(of: key)
            cache.set(1, for: key)
            cache.removeAll(withPrefix: "home:")
            XCTAssertGreaterThan(cache.removalGeneration(of: key), last)
            last = cache.removalGeneration(of: key)
            cache.remove(CacheKey.recommendations)
            XCTAssertEqual(cache.removalGeneration(of: key), last, "another key's removal leaves it alone")
            let untracked = cache.removalGeneration(of: CacheKey.recommendations)
            cache.remove(CacheKey.recommendations)
            XCTAssertEqual(cache.removalGeneration(of: CacheKey.recommendations), untracked, "only tracked keys keep a history")
        }
    }
}
