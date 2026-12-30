import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Which episode a series' Play offers once the server's dates count: the one
/// after the episode finished last, and today's rule whenever they don't say.
@MainActor
final class SeriesCarryOnTests: XCTestCase {
    private typealias Watch = SeriesCarryOn.Watch
    nonisolated private static let now = Date()
    private let id = "carry-" + UUID().uuidString

    override func tearDown() async throws {
        ResponseCache.shared.removeAll(withPrefix: "item:" + id)
        try await super.tearDown()
    }

    /// Days before `now`, and seconds after that.
    private func watch(_ season: Int, _ episode: Int, days: Double?, seconds: Double = 0, to last: Int? = nil,
                       finished: Bool = true, started: Bool = false) -> Watch {
        Watch(episodeId: "s\(season)e\(episode)", season: season, episode: episode, lastEpisode: last,
              date: days.map { Self.now.addingTimeInterval(-$0 * 86_400 + seconds) },
              isFinished: finished, isInProgress: started)
    }

    // MARK: The rule

    func testTheTable() async throws {
        let all = try Show(watched: [1: 1...3, 2: 1...3, 3: 1...3])
        let current = try Show(watched: [1: 1...3, 2: 1...1])
        let skipped = try Show(watched: [1: 1...3, 2: 1...2], unwatched: ["s1e2"])
        struct Case {
            let name: String
            let show: Show
            let watches: [Watch]
            let expected: String?
        }
        let cases: [Case] = [
            Case(name: "a rewatch goes on", show: all,
                 watches: [watch(2, 1, days: 1), watch(1, 3, days: 2), watch(3, 3, days: 400)], expected: "s2e2"),
            Case(name: "its first night, with everything watched", show: all,
                 watches: [watch(1, 1, days: 1), watch(3, 3, days: 400)], expected: "s1e2"),
            Case(name: "across a season's end", show: all,
                 watches: [watch(1, 3, days: 1), watch(1, 2, days: 2)], expected: "s2e1"),
            Case(name: "the last episode", show: all, watches: [watch(3, 3, days: 1), watch(3, 2, days: 2)], expected: nil),
            Case(name: "a first watch", show: current, watches: [watch(2, 1, days: 1), watch(1, 3, days: 2)], expected: "s2e2"),
            Case(name: "an episode skipped long ago", show: skipped,
                 watches: [watch(2, 2, days: 1), watch(2, 1, days: 2)], expected: "s2e3"),
            Case(name: "only one episode watched", show: try Show(watched: [2: 1...1]),
                 watches: [watch(2, 1, days: 1)], expected: "s2e2"),

            Case(name: "no dates", show: all, watches: [watch(2, 1, days: nil), watch(1, 3, days: nil)], expected: nil),
            Case(name: "nothing listed", show: all, watches: [], expected: nil),
            Case(name: "a date in 1970", show: all,
                 watches: [Watch(episodeId: "s2e1", season: 2, episode: 1, date: Date(timeIntervalSince1970: 0))], expected: nil),
            Case(name: "a date in the future", show: all, watches: [watch(2, 1, days: -2), watch(1, 3, days: 2)], expected: nil),
            Case(name: "the others have no date", show: current,
                 watches: [watch(2, 1, days: 1), watch(1, 3, days: nil)], expected: nil),
            Case(name: "a season marked at once", show: current,
                 watches: [watch(1, 3, days: 1), watch(1, 2, days: 1), watch(1, 1, days: 1)], expected: nil),
            Case(name: "a season marked one after another", show: current,
                 watches: [watch(1, 3, days: 1, seconds: 4), watch(1, 2, days: 1, seconds: 2), watch(1, 1, days: 1)], expected: nil),
            Case(name: "marked a year ago, watched since", show: all,
                 watches: [watch(2, 2, days: 1), watch(1, 1, days: 365), watch(1, 2, days: 365)], expected: "s2e3"),
            // A skipped episode marked as watched looks like this too.
            Case(name: "back to an earlier episode with others left", show: current,
                 watches: [watch(1, 1, days: 1), watch(2, 1, days: 2)], expected: nil),
            Case(name: "and then the one after it", show: current,
                 watches: [watch(1, 2, days: 1), watch(1, 1, days: 2), watch(2, 1, days: 3)], expected: "s1e3"),

            Case(name: "a special watched last", show: all,
                 watches: [watch(0, 1, days: 1), watch(2, 1, days: 2), watch(1, 3, days: 3)], expected: "s2e2"),
            Case(name: "two copies of one episode", show: all,
                 watches: [watch(2, 1, days: 1), watch(2, 1, days: 1), watch(1, 3, days: 2)], expected: "s2e2"),
            Case(name: "a file of two episodes", show: all,
                 watches: [watch(2, 1, days: 1, to: 2), watch(1, 3, days: 2)], expected: "s2e3"),

            Case(name: "one in progress watched last", show: try Show(watched: [1: 1...3], started: ["s2e2"]),
                 watches: [watch(2, 2, days: 1, finished: false, started: true), watch(1, 3, days: 2)], expected: "s2e2"),
            Case(name: "one in progress before that", show: try Show(watched: [1: 1...3, 2: 1...1], started: ["s1e2"]),
                 watches: [watch(2, 1, days: 1), watch(1, 2, days: 9, finished: false, started: true), watch(1, 1, days: 10)],
                 expected: nil),
            Case(name: "one given up on long ago", show: try Show(watched: [1: 1...3, 2: 1...2], started: ["s1e2"]),
                 watches: [watch(2, 2, days: 1), watch(2, 1, days: 2), watch(1, 3, days: 3),
                           watch(1, 2, days: 90, finished: false, started: true)], expected: "s2e3"),
            Case(name: "old, but little was watched since", show: try Show(watched: [1: 1...3, 2: 1...2], started: ["s1e2"]),
                 watches: [watch(2, 2, days: 1), watch(2, 1, days: 2),
                           watch(1, 2, days: 90, finished: false, started: true)], expected: nil),

            Case(name: "the next one is missing", show: try Show(watched: [1: 1...3, 2: 1...1], absent: ["s2e2"]),
                 watches: [watch(2, 1, days: 1), watch(1, 3, days: 2)], expected: nil),
            Case(name: "the next one has no file", show: try Show(watched: [1: 1...3, 2: 1...1], empty: ["s2e2"]),
                 watches: [watch(2, 1, days: 1), watch(1, 3, days: 2)], expected: nil),
            Case(name: "the next season doesn't start at 1", show: try Show(watched: [1: 1...3], absent: ["s2e1"]),
                 watches: [watch(1, 3, days: 1), watch(1, 2, days: 2)], expected: nil),
            Case(name: "a whole season is missing", show: try Show(watched: [1: 1...3], seasons: [1, 3]),
                 watches: [watch(1, 3, days: 1), watch(1, 2, days: 2)], expected: nil),
        ]
        for item in cases {
            let found = await SeriesCarryOn.find(item.watches, seasons: item.show.seasons, now: Self.now) { item.show.pages[$0] }
            XCTAssertEqual(found?.episodeId, item.expected, item.name)
        }
    }

    /// The list can be newer than the dates, and a file can come early.
    func testTheSeasonsListHasTheLastWord() async throws {
        let watches = [watch(2, 1, days: 1), watch(1, 3, days: 2)]
        let unmarked = try Show(watched: [1: 1...3], unwatched: ["s1e1"])
        var found = await SeriesCarryOn.find(watches, seasons: unmarked.seasons, now: Self.now) { unmarked.pages[$0] }
        XCTAssertNil(found, "marked unwatched since")
        let early = try Show(watched: [1: 1...3, 2: 1...1], unaired: ["s2e2"])
        found = await SeriesCarryOn.find(watches, seasons: early.seasons, now: Self.now) { early.pages[$0] }
        XCTAssertNil(found, "not aired, though its file is there")
    }

    /// Silo says how many are in progress, and that always comes first.
    func testASeasonWithSomethingInProgressIsLeftAlone() async throws {
        let show = try Show(watched: [1: 1...3, 2: 1...1])
        var seasons = show.seasons
        seasons[0].userData?.inProgressCount = 1
        let found = await SeriesCarryOn.find([watch(2, 1, days: 1), watch(1, 3, days: 2)], seasons: seasons,
                                             now: Self.now) { show.pages[$0] }
        XCTAssertNil(found)
    }

    /// A kept list can show the next episode, never that there is none.
    func testAKeptListIsCheckedBeforeItRulesAnythingOut() async throws {
        let show = try Show(watched: [1: 1...3, 2: 1...3, 3: 1...3])
        let watches = [watch(2, 1, days: 1), watch(1, 3, days: 2)]
        let unread = SeasonLists { show.pages[$0] }
        var found = await SeriesCarryOn.find(watches, seasons: show.seasons, now: Self.now, kept: { show.pages[$0] }) {
            await unread.page($0)
        }
        XCTAssertEqual(found?.episodeId, "s2e2")
        XCTAssertTrue(unread.pages.isEmpty)
        let read = SeasonLists { show.pages[$0] }
        found = await SeriesCarryOn.find(watches, seasons: show.seasons, now: Self.now,
                                         kept: { show.pages[$0].map { Array($0.prefix(1)) } }) { await read.page($0) }
        XCTAssertEqual(found?.episodeId, "s2e2", "not the season after")
        XCTAssertEqual(Array(read.pages.keys), [2])
    }

    /// By the season list alone, which decides the season a page opens on.
    func testTheSeasonTheNextEpisodeShouldBeIn() throws {
        let show = try Show(watched: [1: 1...3, 2: 1...3, 3: 1...1])
        func expected(_ season: Int, _ episode: Int) -> Int? {
            SeriesCarryOn.expectedSeason(.after(watch(season, episode, days: 1), abandoned: []), in: show.seasons)
        }
        XCTAssertEqual(expected(2, 1), 2)
        XCTAssertEqual(expected(1, 3), 2)
        XCTAssertEqual(expected(3, 1), 3)
        XCTAssertEqual(expected(3, 3), 3, "something is left in it")
        XCTAssertNil(expected(4, 1))
    }

    /// Silo leaves an episode with no file out of the season's list.
    func testAMissingFinaleIsNotPassedOver() async throws {
        let show = try Show(watched: [1: 1...3])
        let watches = [watch(1, 3, days: 1), watch(1, 2, days: 2)]
        let answers: [([SeriesCarryOn.Place]?, String?)] = [
            ([.init(season: 1, episode: 4)], nil), ([.init(season: 1, episode: 2)], "s2e1"), ([], "s2e1"),
            (nil, nil),  // Silo couldn't be asked.
        ]
        for (missing, expected) in answers {
            let found = await SeriesCarryOn.find(watches, seasons: show.seasons, now: Self.now, unavailable: { season in
                XCTAssertEqual(season, "season-1")
                return missing
            }) { show.pages[$0] }
            XCTAssertEqual(found?.episodeId, expected)
        }
    }

    /// Only a rewatch or a skipped episode is worth a wait.
    func testPlainProgress() throws {
        func isPlain(_ show: Show) -> Bool {
            let opening = ItemDetailViewModel.openingSeason(of: show.seasons)?.seasonNumber ?? 0
            return SeriesCarryOn.isPlain(show.seasons, page: show.pages[opening])
        }
        XCTAssertTrue(isPlain(try Show(watched: [1: 1...2])))
        XCTAssertTrue(isPlain(try Show(watched: [1: 1...3])), "between seasons")
        XCTAssertTrue(isPlain(try Show(watched: [1: 1...3, 2: 1...1])))
        XCTAssertFalse(isPlain(try Show(watched: [1: 1...3, 2: 1...3, 3: 1...3])), "a rewatch")
        XCTAssertFalse(isPlain(try Show(watched: [1: 1...3], unwatched: ["s1e2"])), "a gap")
        XCTAssertFalse(isPlain(try Show(watched: [1: 1...3, 2: 1...2], unwatched: ["s1e3"])), "a gap in an earlier season")
        XCTAssertFalse(isPlain(try Show(watched: [2: 1...1, 3: 1...3])), "a later season watched")
    }

    // MARK: The page

    /// The page's list can be newer than the dates.
    func testNewerProgressOnThePageWins() throws {
        let model = ItemDetailViewModel()
        model.seasons = try Show(watched: [1: 1...3, 2: 1...1]).seasons
        model.carryOn = SeriesCarryOn(episodeId: "s2e2", season: 2, episode: 2, after: "s2e1")
        func offered(watched: ClosedRange<Int>, started: Set<String> = []) throws -> String? {
            let page = try XCTUnwrap(Show(watched: [2: watched], started: started).pages[2])
            return model.playEpisode(in: page)?.contentId
        }
        XCTAssertEqual(try offered(watched: 1...1), "s2e2")
        XCTAssertEqual(try offered(watched: 1...1, started: ["s2e3"]), "s2e3", "one started since")
        XCTAssertEqual(try offered(watched: 1...2), "s2e3", "finished since")
        model.carryOn?.isRewatch = true
        XCTAssertEqual(try offered(watched: 1...3), "s2e2")
        model.carryOn?.abandoned = ["s2e3"]
        XCTAssertEqual(try offered(watched: 1...2, started: ["s2e3"]), "s2e2")
        // Chosen because it was in progress, and it no longer is.
        model.carryOn = SeriesCarryOn(episodeId: "s2e3", season: 2, episode: 3)
        XCTAssertEqual(try offered(watched: 1...1, started: ["s2e3"]), "s2e3")
        XCTAssertEqual(try offered(watched: 1...1), "s2e2")
        // Chosen because of an episode that's unwatched again.
        model.carryOn = SeriesCarryOn(episodeId: "s2e3", season: 2, episode: 3, after: "s2e2")
        XCTAssertEqual(try offered(watched: 1...1), "s2e2")
        XCTAssertNil(model.carriedEpisode, "nor is it on the page's Play")
        model.episodesBySeason = [2: try XCTUnwrap(Show(watched: [2: 1...1]).pages[2])]
        XCTAssertNil(model.standingCarryOn, "nor does it say what to cover")
    }

    private func offered(_ model: ItemDetailViewModel) -> String? {
        #if os(iOS)
        MobileDetailSession(model: model).playbackEpisode(isSeries: true)?.contentId
        #else
        TVDetailPlaybackRules.openingEpisode(of: model)?.contentId
        #endif
    }

    /// Someone watching everything again, who has just finished season 2's
    /// first episode.
    private var rewatch: [Watch] { [watch(2, 1, days: 1), watch(1, 3, days: 2)] }

    private func allWatched() throws -> Show { try Show(watched: [1: 1...3, 2: 1...3, 3: 1...3]) }

    /// The dates come last: the seasons and episodes show without them, and
    /// stay as they are.
    func testOnlyPlayWaitsForTheDates() async throws {
        let server = try await allWatched().server(id)
        let dates = HeldDates()
        let model = ItemDetailViewModel(requests: requests(server, dates))
        let load = Task { await model.loadDetail(contentId: id) }
        await waitUntil { !model.episodes.isEmpty }
        XCTAssertEqual(model.seasons.count, 3)
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 1)
        XCTAssertFalse(model.isLoadingEpisodes)
        XCTAssertTrue(model.isChoosingEpisode)
        #if os(iOS)
        let session = MobileDetailSession(model: model)
        XCTAssertNil(session.playbackEpisode(isSeries: true))
        XCTAssertTrue(session.canPlayEpisode(nil), "a press waits for the episode")
        XCTAssertEqual(session.listEpisode?.contentId, "s1e1", "the list is where it would be without them")
        #else
        XCTAssertEqual(TVDetailPlaybackRules.listTarget(playTarget: nil, activeEpisodeId: nil, of: model)?.contentId, "s1e1")
        #endif

        await dates.answer(rewatch)
        await load.value
        XCTAssertFalse(model.isChoosingEpisode)
        XCTAssertEqual(offered(model), "s2e2")
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 1, "a list on screen isn't swapped")
        XCTAssertEqual(model.episodes.first?.seasonNumber, 1)
        #if os(iOS)
        XCTAssertEqual(session.listEpisode?.contentId, "s1e1")
        XCTAssertEqual(session.currentOffer()?.offeredEpisodeId, "s2e2")
        #endif
    }

    /// Plain progress names its episode at once, and keeps it whatever comes
    /// later.
    func testPlainProgressNeverWaits() async throws {
        let server = try await Show(watched: [1: 1...3, 2: 1...1]).server(id)
        let dates = HeldDates()
        let model = ItemDetailViewModel(requests: requests(server, dates))
        await model.loadDetail(contentId: id)
        XCTAssertFalse(model.isSettlingPlay)
        XCTAssertFalse(model.datesCouldChoose)
        XCTAssertEqual(offered(model), "s2e2")

        // Season 1 was being watched again, which the flags can't show.
        await dates.answer([watch(1, 2, days: 1), watch(1, 1, days: 2), watch(2, 1, days: 30)])
        #if os(iOS)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(offered(model), "s2e2")
        #else
        await waitUntil { model.carryOn != nil }
        XCTAssertEqual(TVDetailPlaybackRules.targetAfterFirstLoad(pinned: "s2e2", of: model), "s2e2", "it stays for this visit")
        XCTAssertEqual(offered(model), "s1e3", "and the next one has it right")
        #endif
    }

    func testAnUnwatchedSeriesNeverWaits() async throws {
        let server = try await Show(watched: [:]).server(id)
        let model = ItemDetailViewModel(requests: requests(server, HeldDates()))
        await model.loadDetail(contentId: id)
        XCTAssertEqual(offered(model), "s1e1")
        XCTAssertFalse(model.datesCouldChoose)
    }

    func testAServerThatNeverAnswersHoldsPlayUpBriefly() async throws {
        let server = try await allWatched().server(id)
        let model = ItemDetailViewModel(requests: requests(server, HeldDates()))
        let started = ContinuousClock.now
        await model.loadDetail(contentId: id)
        XCTAssertLessThan(started.duration(to: .now), .seconds(10))
        XCTAssertFalse(model.isChoosingEpisode)
        XCTAssertEqual(offered(model), "s1e1")
    }

    /// No answer, and one that settles nothing, leave the page as it was.
    func testWithoutUsableDatesThePageKeepsItsRule() async throws {
        for watches in [nil, [], [watch(2, 1, days: nil)]] as [[Watch]?] {
            ResponseCache.shared.removeAll(withPrefix: "item:" + id)
            let server = try await allWatched().server(id)
            let model = ItemDetailViewModel(requests: requests(server, HeldDates(watches)))
            await model.loadDetail(contentId: id)
            XCTAssertNil(model.carryOn)
            XCTAssertEqual(model.selectedSeason?.seasonNumber, 1)
            XCTAssertEqual(offered(model), "s1e1")
        }
    }

    /// Loads a page whose dates are here before its season list.
    private func openWithDates(_ show: Show, _ watches: [Watch]) async throws -> (ItemDetailViewModel, DetailTestServer) {
        let server = await show.server(id)
        await server.hold("seasons:\(id)")
        let model = ItemDetailViewModel(requests: requests(server, HeldDates(watches)))
        let load = Task { await model.loadDetail(contentId: id) }
        await waitUntil { model.dates?.answer != nil }
        await server.answer("seasons:\(id)", show.seasonsJSON)
        await load.value
        return (model, server)
    }

    func testDatesInTimeOpenTheirSeasonWithOneReadOfEach() async throws {
        let (model, server) = try await openWithDates(allWatched(), rewatch)
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 2)
        XCTAssertEqual(model.episodes.first?.seasonNumber, 2)
        XCTAssertTrue(model.isEpisodePageConfirmed)
        XCTAssertFalse(model.isLoadingEpisodes)
        XCTAssertEqual(offered(model), "s2e2")
        for season in 1...2 {
            let reads = await server.count("episodes:\(id):\(season)")
            XCTAssertEqual(reads, 1, "season \(season)")
        }
    }

    /// Caught up, with an episode skipped long ago: the next one isn't here
    /// yet, so the page opens as it does without dates.
    func testAMissingNextEpisodeOpensTheUsualSeason() async throws {
        let show = try Show(watched: [1: 1...3, 2: 1...1], unwatched: ["s1e2"], empty: ["s2e2"])
        let (model, _) = try await openWithDates(show, rewatch)
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 1)
        XCTAssertEqual(model.episodes.first?.seasonNumber, 1)
        XCTAssertFalse(model.isLoadingEpisodes)
        XCTAssertEqual(offered(model), "s1e2")
    }

    /// The dates' season is slow: the usual list shows, and Play still
    /// settles on the right episode.
    func testASlowSeasonDoesNotHoldUpTheUsualList() async throws {
        let show = try allWatched()
        let server = await show.server(id)
        await server.hold("seasons:\(id)")
        await server.hold("episodes:\(id):2")
        let model = ItemDetailViewModel(requests: requests(server, HeldDates(rewatch)))
        let load = Task { await model.loadDetail(contentId: id) }
        await waitUntil { model.dates?.answer != nil }
        await server.answer("seasons:\(id)", show.seasonsJSON)
        await waitUntil { !model.episodes.isEmpty }
        XCTAssertEqual(model.episodes.first?.seasonNumber, 1)
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 1)
        // It's read again for Play, as the first read may never have ended.
        for request in 0..<2 { await server.answer("episodes:\(id):2", request: request, show.episodesJSON[2] ?? "") }
        await load.value
        XCTAssertEqual(offered(model), "s2e2")
        XCTAssertEqual(model.episodes.first?.seasonNumber, 1, "The list stays")
    }

    /// The usual season can't be read and the dates' one never answers: the
    /// page says so, rather than loading until that request ends.
    func testAFailedUsualSeasonDoesNotWaitForASlowOne() async throws {
        let show = try allWatched()
        let server = await show.server(id)
        await server.hold("seasons:\(id)")
        await server.hold("episodes:\(id):2")
        await server.fail("episodes:\(id):1", with: URLError(.timedOut))
        let model = ItemDetailViewModel(requests: requests(server, HeldDates(rewatch)))
        let load = Task { await model.loadDetail(contentId: id) }
        await waitUntil { model.dates?.answer != nil }
        await server.answer("seasons:\(id)", show.seasonsJSON)
        await waitUntil { model.isLoadingEpisodes }
        await waitUntil { !model.isLoadingEpisodes }
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 1)
        XCTAssertTrue(model.episodes.isEmpty)
        for request in 0..<2 { await server.answer("episodes:\(id):2", request: request, show.episodesJSON[2] ?? "") }
        await load.value
    }

    #if os(iOS)
    /// The page was left open on season 2, and season 3 was started on
    /// another device.
    func testASeasonStartedElsewhereIsOpenedOverTheCarriedOne() async throws {
        let (model, _) = try await openWithDates(allWatched(), rewatch)
        XCTAssertEqual(model.seasonToOpen()?.seasonNumber, 2)
        model.seasons[2].userData?.inProgressCount = 1
        XCTAssertEqual(model.seasonToOpen()?.seasonNumber, 3)
    }
    #endif

    func testOnlyALaterEpisodeWithNoFileIsAMissingFinale() async throws {
        let show = try allWatched()
        for (missing, leavesOut, expected) in [
            ([SeriesCarryOn.Place(season: 2, episode: 4)], true, true), ([.init(season: 2, episode: 2)], true, false),
            ([.init(season: 3, episode: 4)], true, false), ([], true, false), (nil, true, nil),
            ([.init(season: 2, episode: 4)], false, nil),
        ] as [([SeriesCarryOn.Place]?, Bool, Bool?)] {
            var requests = DetailTestServer().requests
            requests.listsLeaveEpisodesOut = { leavesOut }
            requests.missingEpisodes = { _ in { _ in missing } }
            let model = ItemDetailViewModel(requests: requests)
            (model.seasons, model.episodesBySeason) = (show.seasons, show.pages)
            let isMissing = await model.isMissingAFinale(season: 2)
            XCTAssertEqual(isMissing, expected, "\(String(describing: missing)), \(leavesOut)")
        }
    }

    /// Every season has been watched before.
    func testARewatchGoesOnOnceTheSeasonHasEnded() throws {
        let show = try allWatched()
        let model = ItemDetailViewModel()
        (model.seasons, model.episodesBySeason) = (show.seasons, show.pages)
        let playing = SeriesCarryOn(episodeId: "s2e2", season: 2, episode: 2, after: "s2e1", isRewatch: true)
        XCTAssertEqual(model.carryOnIntoNextSeason(from: playing, finished: ["s2e2", "s2e3"])?.episodeId, "s3e1")
        model.episodesBySeason[3] = nil
        XCTAssertNil(model.carryOnIntoNextSeason(from: playing, finished: ["s2e2", "s2e3"]), "Not here yet")
    }

    /// Two are part-watched, so the page's usual rule decides everywhere.
    func testTwoPartWatchedEpisodesAreLeftToTheUsualRule() async throws {
        let show = try Show(watched: [1: 1...1], started: ["s1e2", "s1e3"])
        let latest = Watch(episodeId: "s1e3", season: 1, episode: 3, date: Date().addingTimeInterval(-86_400), isFinished: false, isInProgress: true)
        let found = await SeriesCarryOn.find([latest], seasons: show.seasons) { show.pages[$0] }
        XCTAssertNil(found)
        let alone = try Show(watched: [1: 1...2], started: ["s1e3"])
        let resumed = await SeriesCarryOn.find([latest], seasons: alone.seasons) { alone.pages[$0] }
        XCTAssertEqual(resumed?.episodeId, "s1e3")
    }

    func testASeasonNumberAtTheLimitHasNoNext() throws {
        var seasons = try allWatched().seasons
        XCTAssertNil(SeriesCarryOn.seasonAfter(.max, in: seasons))
        seasons.removeAll()
        XCTAssertNil(SeriesCarryOn.seasonAfter(1, in: seasons))
    }

    /// The end of a season takes the next one's list too.
    func testPlayGoesOnToTheNextSeason() async throws {
        let (model, _) = try await openWithDates(allWatched(), [watch(2, 3, days: 1), watch(2, 2, days: 2)])
        XCTAssertEqual(offered(model), "s3e1")
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 1)
    }

    func testAWatchedChangeMeanwhileDropsTheAnswer() async throws {
        let server = try await allWatched().server(id)
        let dates = HeldDates()
        var requests = requests(server, dates)
        requests.setWatched = { _, _ in }
        let model = ItemDetailViewModel(requests: requests)
        let load = Task { await model.loadDetail(contentId: id) }
        await waitUntil { model.isChoosingEpisode && !model.episodes.isEmpty }
        let saved = await model.setEpisodeWatched(contentId: "s1e2", played: false)
        XCTAssertTrue(saved)
        await dates.answer(rewatch)
        await load.value
        XCTAssertNil(model.carryOn)
        XCTAssertEqual(offered(model), "s1e2")
    }

    func testARetryGoesByTheDatesToo() async throws {
        let show = try allWatched()
        let server = await show.server(id)
        await server.fail("seasons:\(id)", with: URLError(.cannotConnectToHost))
        let model = ItemDetailViewModel(requests: requests(server, HeldDates(rewatch)))
        await model.loadDetail(contentId: id)
        XCTAssertTrue(model.seasonListFailed)
        await server.set("seasons:\(id)", show.seasonsJSON)
        await model.retryEpisodes()
        XCTAssertEqual(offered(model), "s2e2")
        XCTAssertFalse(model.isSettlingPlay)
        XCTAssertNil(model.missingSeasonNumber)
    }

    #if os(iOS)
    func testASeasonTheViewerPicksEndsTheWait() async throws {
        let server = try await allWatched().server(id)
        let dates = HeldDates()
        let model = ItemDetailViewModel(requests: requests(server, dates))
        let session = MobileDetailSession(model: model)
        let load = Task { await model.loadDetail(contentId: id) }
        await waitUntil { model.isChoosingEpisode && !model.episodes.isEmpty }
        session.chooseEpisode(nil, seasonNumber: 1)
        XCTAssertEqual(session.playbackEpisode(isSeries: true)?.contentId, "s1e1")
        await dates.answer(rewatch)
        await load.value
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(model.carryOn)
        XCTAssertEqual(session.playbackEpisode(isSeries: true)?.contentId, "s1e1")
    }

    /// An open page that reloads keeps its season, and Play goes by the newest
    /// dates. A lost answer changes nothing.
    func testAReloadMovesPlayButNotTheList() async throws {
        let server = try await allWatched().server(id)
        let answers = Answers([rewatch, nil, [watch(2, 2, days: 0.5)] + rewatch])
        var requests = server.requests
        requests.watchDates = { _ in await answers.next() }
        let model = ItemDetailViewModel(requests: requests)
        await model.loadDetail(contentId: id)
        XCTAssertEqual(offered(model), "s2e2")
        let season = model.selectedSeason?.seasonNumber
        await model.loadDetail(contentId: id)
        await model.settling?.value
        XCTAssertEqual(offered(model), "s2e2")
        await model.loadDetail(contentId: id)
        await model.settling?.value
        XCTAssertEqual(offered(model), "s2e3")
        XCTAssertEqual(model.selectedSeason?.seasonNumber, season)
        XCTAssertFalse(model.isChoosingEpisode)
    }

    /// What a shuffle played says nothing about where the viewer is up to.
    func testShuffleLeavesPlayAsItWas() async throws {
        let server = try await allWatched().server(id)
        let answers = Answers([rewatch, [watch(3, 1, days: 0.5)] + rewatch])
        var requests = server.requests
        requests.watchDates = { _ in await answers.next() }
        let model = ItemDetailViewModel(requests: requests)
        await model.loadDetail(contentId: id)
        model.keepsCarryOn = true
        await model.loadDetail(contentId: id)
        await model.settling?.value
        XCTAssertEqual(offered(model), "s2e2")
    }
    #endif

    // MARK: Watched changes on the page

    func testAFinishedEpisodeMovesPlayOnAcrossSeasons() async throws {
        let show = try allWatched()
        var requests = DetailTestServer().requests
        requests.listsLeaveEpisodesOut = { true }
        let silo = ItemDetailViewModel(requests: requests)
        requests.listsLeaveEpisodesOut = { false }
        let model = ItemDetailViewModel(requests: requests)
        for model in [silo, model] { (model.seasons, model.episodesBySeason) = (show.seasons, show.pages) }
        let next = SeriesCarryOn(episodeId: "s2e2", season: 2, episode: 2, after: "s2e1", isRewatch: true)
        model.carryOn = next
        model.applyCompletedPlayback(contentIds: ["s2e2"])
        XCTAssertEqual(model.carryOn?.episodeId, "s2e3")
        model.carryOn = next
        model.applyCompletedPlayback(contentIds: ["s2e2", "s2e3"])
        XCTAssertEqual(model.carryOn?.episodeId, "s3e1")
        silo.carryOn = next
        silo.applyCompletedPlayback(contentIds: ["s2e2"])
        XCTAssertEqual(silo.carryOn?.episodeId, "s2e3")
        silo.applyCompletedPlayback(contentIds: ["s2e3"])
        XCTAssertNil(silo.carryOn, "Silo's list can end before the finale")
        model.carryOn = next
        model.applyCompletedPlayback(contentIds: ["s1e1"])
        XCTAssertEqual(model.carryOn, next, "another episode")
        model.episodesBySeason[3] = nil
        model.applyCompletedPlayback(contentIds: ["s2e2", "s2e3"])
        XCTAssertNil(model.carryOn, "the season after isn't here")
    }

    func testMarksMovePlayOnlyWhenTheyConcernIt() async throws {
        let changes: [(target: String, played: Bool, expected: String?)] = [
            ("s2e3", true, nil),        // The offered one, and season 3 isn't here.
            ("s1e2", true, "s2e3"),     // The episode skipped long ago.
            ("s2e2", false, nil),       // The one it follows, taken back.
            ("season-1", true, "s2e3"),
            ("season-2", true, nil),
        ]
        for change in changes {
            let show = try Show(watched: [1: 1...3, 2: 1...2], unwatched: ["s1e2"])
            for refused in [false, true] {
                var requests = DetailTestServer().requests
                requests.setWatched = { _, _ in if refused { throw URLError(.timedOut) } }
                let model = ItemDetailViewModel(requests: requests)
                model.seriesIdInUse = id
                model.seasons = show.seasons
                model.episodesBySeason = show.pages.filter { $0.key < 3 }
                model.carryOn = SeriesCarryOn(episodeId: "s2e3", season: 2, episode: 3, after: "s2e2")
                _ = await model.setEpisodeWatched(contentId: change.target, played: change.played)
                XCTAssertEqual(model.carryOn?.episodeId, refused ? "s2e3" : change.expected, "\(change), refused: \(refused)")
            }
        }
    }

    /// Silo's list ends before a finale with no file, so a mark doesn't show
    /// that the season has ended.
    func testAMarkDoesNotPassAnEpisodeSiloLeavesOut() async throws {
        let show = try Show(watched: [1: 1...3, 2: 1...2], unwatched: ["s1e2"])
        for leavesOut in [true, false] {
            var requests = DetailTestServer().requests
            requests.listsLeaveEpisodesOut = { leavesOut }
            requests.setWatched = { _, _ in }
            let model = ItemDetailViewModel(requests: requests)
            model.seriesIdInUse = id
            (model.seasons, model.episodesBySeason) = (show.seasons, show.pages)
            model.carryOn = SeriesCarryOn(episodeId: "s2e3", season: 2, episode: 3, after: "s2e2")
            _ = await model.setEpisodeWatched(contentId: "s2e3", played: true)
            XCTAssertEqual(model.carryOn?.episodeId, leavesOut ? nil : "s3e1")
        }
    }

    #if os(tvOS)
    private func keep(_ show: Show) throws {
        let cache = ResponseCache.shared
        cache.set(try JSONDecoder().decode(ItemDetail.self, from: Data(#"{"contentId":"\#(id)","type":"series","title":"Show"}"#.utf8)),
                  for: CacheKey.itemDetail(id))
        cache.set(SeasonsResponse(seasons: show.seasons), for: CacheKey.itemSeasons(id))
        for (number, page) in show.pages {
            cache.set(EpisodesResponse(episodes: page), for: CacheKey.itemEpisodes(seriesId: id, seasonNumber: number))
        }
    }

    /// A page warmed from its poster shows its list at once, and Play waits
    /// only when the dates could matter.
    func testAKeptPageHoldsOnlyPlay() async throws {
        let started = try Show(watched: [1: 1...3, 2: 1...1])
        try keep(started)
        let plain = ItemDetailViewModel(requests: requests(await started.server(id), HeldDates()))
        plain.hydrateFromCache(contentId: id)
        XCTAssertFalse(plain.datesCouldChoose)
        XCTAssertEqual(offered(plain), "s2e2")

        let show = try allWatched()
        try keep(show)
        let dates = HeldDates()
        let model = ItemDetailViewModel(requests: requests(await show.server(id), dates))
        model.hydrateFromCache(contentId: id)
        XCTAssertTrue(model.datesCouldChoose, "before the first frame")
        XCTAssertEqual(model.episodes.first?.contentId, "s1e1")
        let load = Task { await model.loadDetail(contentId: id) }
        await waitUntil { model.isChoosingEpisode }
        await dates.answer(rewatch)
        await load.value
        XCTAssertFalse(model.isSettlingPlay)
        XCTAssertEqual(offered(model), "s2e2")

        // From then on the kept page has it straight away.
        model.hydrateFromCache(contentId: id)
        XCTAssertFalse(model.datesCouldChoose)
    }

    func testAKeptPageIsNotHeldUpByASlowTitle() async throws {
        let show = try allWatched()
        try keep(show)
        let server = await show.server(id)
        await server.hold("detail:\(id)")
        await server.hold("seasons:\(id)")
        let model = ItemDetailViewModel(requests: requests(server, HeldDates(rewatch)))
        let load = Task { await model.loadDetail(contentId: id) }
        await waitUntil { model.isChoosingEpisode }
        await waitUntil { !model.isSettlingPlay }
        XCTAssertEqual(offered(model), "s1e1")
        load.cancel()
        await load.value
    }

    func testAKeptPageStillShowsWhenTheServerIsAway() async throws {
        try keep(try allWatched())
        var requests = DetailTestServer().requests
        requests.mayAskForDates = { false }
        let model = ItemDetailViewModel(requests: requests)
        await model.loadDetail(contentId: id)
        XCTAssertFalse(model.isSettlingPlay)
        XCTAssertEqual(offered(model), "s1e1")
    }

    /// Dates that come after the page named its episode wait for the next
    /// visit, unless that episode has been finished since.
    func testANamedEpisodeStaysWhileItHolds() throws {
        let model = ItemDetailViewModel()
        let show = try Show(watched: [1: 1...3, 2: 1...2, 3: 1...1], unwatched: ["s1e2"])
        (model.seasons, model.episodesBySeason) = (show.seasons, show.pages)
        let earlier = SeriesCarryOn(episodeId: "s2e3", season: 2, episode: 3, after: "s2e2")
        model.carryOn = SeriesCarryOn(episodeId: "s3e2", season: 3, episode: 2, after: "s3e1")
        XCTAssertEqual(TVDetailPlaybackRules.targetAfterFirstLoad(pinned: "s2e3", earlier: earlier, of: model), "s2e3")
        XCTAssertEqual(TVDetailPlaybackRules.targetAfterFirstLoad(pinned: "s1e2", of: model), "s1e2")
        XCTAssertEqual(TVDetailPlaybackRules.targetAfterFirstLoad(pinned: "s2e2", of: model), "s3e2", "finished meanwhile")

        // Something in another season was started on another device.
        let started = try Show(watched: [1: 1...3, 2: 1...2, 3: 1...1], unwatched: ["s1e2"], started: ["s3e2"])
        (model.seasons, model.episodesBySeason) = (started.seasons, started.pages)
        model.seasons[2].userData?.inProgressCount = 1
        XCTAssertEqual(TVDetailPlaybackRules.targetAfterFirstLoad(pinned: "s2e3", earlier: earlier, of: model), "s3e2")
        // Emby and Jellyfin don't count it, but their dates name it.
        model.seasons[2].userData?.inProgressCount = nil
        model.carryOn = SeriesCarryOn(episodeId: "s3e2", season: 3, episode: 2)
        // Also when the kept one is what Play would offer without dates.
        XCTAssertEqual(TVDetailPlaybackRules.targetAfterFirstLoad(pinned: "s1e2", of: model), "s3e2")
        XCTAssertEqual(TVDetailPlaybackRules.targetAfterFirstLoad(pinned: "s2e3", earlier: earlier, of: model), "s3e2")
    }

    /// Play/Pause on the poster, with no more reads than it needs.
    func testThePosterPlaysWhatThePageOffers() async throws {
        let server = try await allWatched().server(id)
        let model = ItemDetailViewModel(requests: requests(server, HeldDates(rewatch)))
        let episode = await model.readOpeningEpisode(seriesId: id)
        XCTAssertEqual(episode?.contentId, "s2e2")
        let reads = await server.log.filter { $0.hasPrefix("episodes:") }
        XCTAssertEqual(reads.count, 1)
        XCTAssertEqual(offered(model), "s2e2")

        // Dates kept from then aren't used for the next press.
        let kept = model.dates
        _ = await model.readOpeningEpisode(seriesId: id)
        XCTAssertFalse(model.dates === kept)

        // Nor is what they named, when there are no new ones.
        let unanswered = ItemDetailViewModel(requests: server.requests)
        unanswered.carryOn = model.carryOn
        let usual = await unanswered.readOpeningEpisode(seriesId: id)
        XCTAssertEqual(usual?.contentId, "s1e1")
    }

    func testAppleTVMovesOnOnlyFromTheEpisodesThatRanOn() throws {
        let show = try Show(watched: [1: 1...3, 2: 1...3])
        let next = SeriesCarryOn(episodeId: "s2e1", season: 2, episode: 1, after: "s1e3")
        func moved(_ active: String?, _ completed: Set<String>) -> String? {
            TVDetailPlaybackRules.carriedOn(from: active, completed: completed, to: next, pages: show.pages)
        }
        XCTAssertEqual(moved("s1e3", ["s1e3"]), "s2e1")
        XCTAssertEqual(moved("s1e2", ["s1e2", "s1e3"]), "s2e1")
        XCTAssertNil(moved("s1e1", ["s1e3"]), "a shuffle leaves Play alone")
        XCTAssertNil(moved("s1e1", ["s1e1", "s1e3"]))
        XCTAssertNil(moved("s2e2", ["s2e2"]), "another episode")
        XCTAssertNil(moved(nil, ["s1e3"]))
        XCTAssertNil(TVDetailPlaybackRules.carriedOn(from: "s1e3", completed: ["s1e3"], to: next, pages: [1: show.pages[1] ?? []]),
                     "its season hasn't loaded")
    }
    #else
    /// Request alerts and Siri, which share this.
    func testARequestAlertPlaysTheSameEpisode() async throws {
        let show = try allWatched()
        var library = SeriesPlayEpisode.Library(
            seasons: { _ in show.seasons }, episodes: { _, number in show.pages[number] ?? [] }, playable: { _ in true })
        var found = await SeriesPlayEpisode.find(series: "show", library: library)
        XCTAssertEqual(found, "s1e1")
        let watches = [watch(2, 3, days: 1), watch(2, 2, days: 2)]
        library.watchDates = { _ in watches }
        found = await SeriesPlayEpisode.find(series: "show", library: library)
        XCTAssertEqual(found, "s3e1")
    }
    #endif

    // MARK: Hide Episode Spoilers

    /// The episode on offer is readable, and the ones after it are covered,
    /// whatever was skipped before it.
    func testLaterEpisodesStartsFromTheEpisodeOnOffer() {
        typealias Position = EpisodeSpoilerPolicy.Position
        let offered = SeriesCarryOn(episodeId: "s2e3", season: 2, episode: 3)
        let gap = Position(season: 1, episode: 2)
        XCTAssertEqual(EpisodeSpoilerPolicy.position(gap, offering: offered), Position(season: 2, episode: 3))
        let ahead = Position(season: 3, episode: 1)
        XCTAssertEqual(EpisodeSpoilerPolicy.position(ahead, offering: offered), ahead, "a rewatch covers no more than before")
        XCTAssertEqual(EpisodeSpoilerPolicy.position(gap, offering: nil), gap)
        XCTAssertEqual(EpisodeSpoilerPolicy.position(.everyUnwatched, offering: offered), .everyUnwatched)
        XCTAssertNil(EpisodeSpoilerPolicy.position(nil, offering: offered))
    }

    // MARK: What the servers send

    func testEmbyAndJellyfinRows() throws {
        let data = Data(#"""
        {"Items":[
          {"Id":"a","SeriesId":"show","ParentIndexNumber":2,"IndexNumber":1,"IndexNumberEnd":2,
           "UserData":{"Played":true,"PlaybackPositionTicks":0,"LastPlayedDate":"2026-12-10T08:30:00.1234567Z"}},
          {"Id":"b","SeriesId":"show","ParentIndexNumber":1,"IndexNumber":3,"UserData":{"Played":false,"PlaybackPositionTicks":9000000000,"LastPlayedDate":"2026-12-09T08:30:00Z"}},
          {"Id":"opened","SeriesId":"show","ParentIndexNumber":1,"IndexNumber":2,"UserData":{"Played":false,"PlaybackPositionTicks":0,"LastPlayedDate":"2026-12-09T08:30:00Z"}},
          {"Id":"other","SeriesId":"elsewhere","ParentIndexNumber":1,"IndexNumber":1,"UserData":{"Played":true}},
          {"Id":"undated","SeriesId":"show","ParentIndexNumber":1,"IndexNumber":1,"UserData":{"Played":true}}
        ]}
        """#.utf8)
        let rows = SeriesWatchDates.nativeWatches(data, seriesId: "show")
        XCTAssertEqual(rows.map(\.episodeId), ["a", "b", "undated"])
        XCTAssertEqual(rows[0].lastEpisode, 2)
        XCTAssertNotNil(rows[0].date)
        XCTAssertTrue(rows[1].isInProgress && !rows[1].isFinished)
        XCTAssertNil(rows[2].date)
        XCTAssertEqual(SeriesWatchDates.nativeWatches(Data("oops".utf8), seriesId: "show"), [])
        XCTAssertEqual(SeriesWatchDates.nativeQuery(.emby, seriesId: "show")["Fields"], EmbyAdapter.lastPlayedField)
        XCTAssertNil(SeriesWatchDates.nativeQuery(.jellyfin, seriesId: "show")["Fields"])
        XCTAssertEqual(SeriesWatchDates.nativeQuery(.jellyfin, seriesId: "show")["ParentId"], "show")
    }

    func testSiloRows() throws {
        let data = Data(#"""
        {"items":[
          {"content_id":"episode:x-s02e01","type":"episode","series_id":"series:x","series_title":"X","season_number":2,"episode_number":1,
           "sort_metrics":{"viewed_at":"2026-12-10T08:30:00.123456789Z"}},
          {"content_id":"episode:y-s01e01","type":"episode","series_id":"series:y","season_number":1,"episode_number":1,
           "sort_metrics":{"viewed_at":"2026-12-09T08:30:00Z"}},
          {"content_id":"series:x","type":"series","series_id":"series:x"}
        ]}
        """#.utf8)
        let page = try XCTUnwrap(SeriesWatchDates.siloRows(data, seriesId: "series:x"))
        XCTAssertEqual(page.watches.map(\.episodeId), ["episode:x-s02e01"])
        XCTAssertNotNil(page.watches.first?.date)
        XCTAssertEqual(page.title, "X")
        XCTAssertTrue(page.isEnough, "it's the whole history")
        XCTAssertNil(SeriesWatchDates.siloRows(Data("oops".utf8), seriesId: "series:x"))

        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: SeriesWatchDates.siloBody(title: "X")) as? [String: Any])
        XCTAssertEqual(body["type"] as? String, "episode")
        XCTAssertEqual(body["sort"] as? String, "date_viewed")
        XCTAssertEqual(body["limit"] as? Int, SeriesWatchDates.limit)
        let rules = try XCTUnwrap((body["groups"] as? [[String: Any]])?.first?["rules"] as? [[String: Any]])
        XCTAssertEqual(rules.compactMap { $0["field"] as? String }, ["watched", "show_title"])
        XCTAssertEqual(rules.last?["value"] as? String, "X")
    }

    /// Silo's list holds every show's episodes. With one or none of the
    /// series' own in a full page, what came before isn't known.
    func testAFullPageNeedsTwoOfTheSeriesOwnEpisodes() throws {
        func isEnough(own: [Int], season: Int = 1, others: Int) throws -> Bool? {
            let rows: [[String: Any]] = own.map { ["content_id": "x\($0)", "type": "episode", "series_id": "x", "season_number": season, "episode_number": $0] }
                + (0..<others).map { ["content_id": "y\($0)", "type": "episode", "series_id": "y", "season_number": 1, "episode_number": $0 + 1] }
            return SeriesWatchDates.siloRows(try JSONSerialization.data(withJSONObject: ["items": rows]), seriesId: "x")?.isEnough
        }
        XCTAssertEqual(try isEnough(own: [2, 1], others: 48), true)
        XCTAssertEqual(try isEnough(own: [2], others: 49), false)
        XCTAssertEqual(try isEnough(own: [], others: 50), false)
        XCTAssertEqual(try isEnough(own: [2, 2], others: 48), false, "two copies of one episode")
        XCTAssertEqual(try isEnough(own: [2, 1], season: 0, others: 48), false, "specials")
        XCTAssertEqual(try isEnough(own: [2], others: 12), true, "the whole history")
    }

    func testAServerThatCannotAnswerIsLeftAloneForAWhile() {
        var servers = SeriesWatchDates.SlowServers()
        let now = ContinuousClock.now
        servers.pause("a", now: now)
        XCTAssertTrue(servers.isPaused("a", now: now))
        XCTAssertFalse(servers.isPaused("b", now: now))
        XCTAssertFalse(servers.isPaused("a", now: now.advanced(by: .seconds(601))))
    }

    // MARK: Fixture

    private func requests(_ server: DetailTestServer, _ dates: HeldDates) -> ItemDetailRequests {
        var requests = server.requests
        requests.watchDates = { _ in await dates.ask() }
        return requests
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting", file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Dates that answer when the test says so, or at once when made with an
    /// answer.
    private actor HeldDates {
        private var ready: [Watch]??
        private var waiting: [UUID: CheckedContinuation<[Watch]?, Never>] = [:]

        init() { ready = nil }
        init(_ answer: [Watch]?) { ready = .some(answer) }

        func ask() async -> [Watch]? {
            if let ready { return ready }
            let id = UUID()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { waiting[id] = $0 }
            } onCancel: {
                Task { await self.cancel(id) }
            }
        }

        private func cancel(_ id: UUID) { waiting.removeValue(forKey: id)?.resume(returning: nil) }

        func answer(_ watches: [Watch]?) {
            ready = .some(watches)
            for continuation in waiting.values { continuation.resume(returning: watches) }
            waiting = [:]
        }
    }

    private actor Answers {
        private var left: [[Watch]?]
        init(_ answers: [[Watch]?]) { left = answers }
        func next() -> [Watch]? { left.isEmpty ? nil : left.removeFirst() }
    }

    /// Three seasons of three episodes.
    private struct Show: Sendable {
        var seasons: [Season] = []
        var pages: [Int: [EpisodeListItem]] = [:]
        let seasonsJSON: String
        private(set) var episodesJSON: [Int: String] = [:]

        init(watched: [Int: ClosedRange<Int>], unwatched: Set<String> = [], started: Set<String> = [],
             absent: Set<String> = [], empty: Set<String> = [], unaired: Set<String> = [], seasons numbers: [Int] = [1, 2, 3]) throws {
            var seasonRows: [[String: Any]] = []
            for number in numbers {
                let rows: [[String: Any]] = (1...3).map { ("s\(number)e\($0)", $0) }.filter { !absent.contains($0.0) }.map { id, episode in
                    let played = watched[number]?.contains(episode) == true && !unwatched.contains(id) && !started.contains(id)
                    return ["contentId": id, "seasonNumber": number, "episodeNumber": episode,
                            "airDate": unaired.contains(id) ? "2099-01-01" : "2020-01-01",
                            "files": empty.contains(id) ? [] : [["fileId": number * 10 + episode]],
                            "userData": ["played": played, "isInProgress": started.contains(id)]]
                }
                let count = rows.filter { ($0["userData"] as? [String: Any])?["played"] as? Bool == true }.count
                seasonRows.append(["contentId": "season-\(number)", "seasonNumber": number, "episodeCount": rows.count,
                                   "userData": ["played": count == rows.count, "watchedCount": count]])
                pages[number] = try Self.decode([EpisodeListItem].self, rows)
                episodesJSON[number] = try Self.json(["episodes": rows])
            }
            seasonsJSON = try Self.json(["seasons": seasonRows])
            seasons = try Self.decode([Season].self, seasonRows)
        }

        func server(_ id: String) async -> DetailTestServer {
            let server = DetailTestServer()
            await server.set("detail:\(id)", #"{"contentId":"\#(id)","type":"series","title":"Show"}"#)
            await server.set("seasons:\(id)", seasonsJSON)
            for (number, json) in episodesJSON { await server.set("episodes:\(id):\(number)", json) }
            await server.set("favorite:\(id)", "false")
            await server.set("watchlist:\(id)", "false")
            return server
        }

        private static func json(_ value: Any) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
        }

        private static func decode<Value: Decodable>(_ type: Value.Type, _ value: Any) throws -> Value {
            try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: value))
        }
    }
}
