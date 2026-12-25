#if os(tvOS)
import UIKit
import XCTest
@testable import VividTV

/// Play on a series poster starts what the series page's Play would, answers
/// one press at a time and gives up when the viewer moves on.
@MainActor
final class TVSeriesPosterPlayTests: XCTestCase {
    typealias Start = TVDetailPlaybackRules.EpisodeStart

    private let id = "series-poster-play-test-" + UUID().uuidString

    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        VividPlaybackHold.shared.resetForTesting()
        ResponseCache.shared.removeAll(withPrefix: "item:" + id)
        try await super.tearDown()
    }

    // MARK: The same episode as the page

    /// The page used to offer the next episode of the season it was last left
    /// on, here season 2's first, while the viewer is part way through season 1.
    func testASeasonLeftOpenChangesNeitherThePageNorThePoster() async throws {
        let server = await makeServer(seasons: [season(1, watched: 1), season(2)], pages: [
            1: [episode(1, 1, played: true), episode(1, 2, position: 600)],
            2: [episode(2, 1), episode(2, 2)],
        ])
        let cache = ItemDetailCache { ItemDetailViewModel(requests: server.requests) }
        let model = cache.viewModel(for: id)
        await model.loadDetail(contentId: id)
        await model.selectSeason(try XCTUnwrap(model.seasons.first { $0.seasonNumber == 2 }))
        XCTAssertEqual(model.episodes.first?.contentId, episodeID(2, 1))

        XCTAssertEqual(TVDetailPlaybackRules.openingEpisode(of: model)?.contentId, episodeID(1, 2))
        let start = await TVDetailPlaybackRules.readSeriesStart(seriesId: id, cache: cache, memory: try makeMemory())
        XCTAssertEqual(start?.contentId, episodeID(1, 2))
        XCTAssertEqual(start?.resume, 600)
        XCTAssertEqual(model.selectedSeason?.seasonNumber, 2, "an open page keeps its season")
        XCTAssertEqual(model.episodes.first?.contentId, episodeID(2, 1))
    }

    func testThePosterAndANewPageAgree() async throws {
        let cases: [(name: String, seasons: [String], pages: [Int: [String]], expected: String)] = [
            ("not started", [season(0), season(1), season(2)],
             [0: [episode(0, 1)], 1: [episode(1, 1), episode(1, 2)]], episodeID(1, 1)),
            ("a finished season", [season(1, watched: 2, played: true), season(2)],
             [1: [episode(1, 1, played: true)], 2: [episode(2, 1)]], episodeID(2, 1)),
            ("a finished series", [season(1, watched: 2, played: true)],
             [1: [episode(1, 1, played: true), episode(1, 2, played: true)]], episodeID(1, 1)),
            ("a missing episode", [season(1, watched: 1)],
             [1: [episode(1, 1, played: true), episode(1, 2, files: "[]"), episode(1, 3)]], episodeID(1, 3)),
            ("a special part way through", [season(0, inProgress: 1), season(1)],
             [0: [episode(0, 1), episode(0, 2, position: 300, inProgress: true)], 1: [episode(1, 1)]], episodeID(0, 2)),
        ]
        for test in cases {
            ResponseCache.shared.removeAll(withPrefix: "item:" + id)
            let server = await makeServer(seasons: test.seasons, pages: test.pages)
            let start = await TVDetailPlaybackRules.readSeriesStart(
                seriesId: id, cache: ItemDetailCache { ItemDetailViewModel(requests: server.requests) }, memory: try makeMemory())
            XCTAssertEqual(start?.contentId, test.expected, test.name)

            ResponseCache.shared.removeAll(withPrefix: "item:" + id)
            let page = ItemDetailViewModel(requests: server.requests)
            await page.loadDetail(contentId: id)
            XCTAssertEqual(TVDetailPlaybackRules.openingEpisode(of: page)?.contentId, test.expected, test.name)
        }
    }

    func testThePosterStartsTheCutThePageShows() async throws {
        let progress = #"{"played":false,"isInProgress":true,"positionSeconds":600,"durationSeconds":2700,"lastFileId":1}"#
        let versions = #"[{"fileId":1,"editionRaw":"Extended","editionKey":"extended"},"#
            + #"{"fileId":2,"editionRaw":"Theatrical","editionKey":"theatrical"}]"#
        let playback = #"{"contentId":"\#(episodeID(1, 1))","type":"episode","title":"E","seriesId":"\#(id)","#
            + #""versions":\#(versions),"userData":\#(progress)}"#
        let server = await makeServer(seasons: [season(1, inProgress: 1)],
                                      pages: [1: [episode(1, 1, position: 600, inProgress: true, lastFile: 1)]])
        await server.set("watch:\(episodeID(1, 1))", playback)
        let cache = ItemDetailCache { ItemDetailViewModel(requests: server.requests) }
        let memory = try makeMemory()
        let detail = try JSONDecoder().decode(ItemDetail.self, from: Data(playback.utf8))
        func page() -> Start {
            TVDetailPlaybackRules.seriesStart(of: detail.contentId, seriesId: id,
                                              episode: cache.viewModel(for: id).episodesBySeason[1]?.first,
                                              detail: detail, memory: memory)
        }

        let resumed = await TVDetailPlaybackRules.readSeriesStart(seriesId: id, cache: cache, memory: memory)
        XCTAssertEqual(resumed, Start(contentId: episodeID(1, 1), fileId: 1, resume: 600, edition: "extended"))
        XCTAssertEqual(resumed, page())

        // The place belongs to the other cut, so the one picked starts over.
        memory.pick(2, contentId: detail.contentId, seriesId: id, in: memory.state(of: detail))
        let picked = await TVDetailPlaybackRules.readSeriesStart(seriesId: id, cache: cache, memory: memory)
        XCTAssertEqual(picked, Start(contentId: episodeID(1, 1), fileId: 2, fromBeginning: true, edition: "theatrical"))
        XCTAssertEqual(picked, page())
    }

    /// Watched on another device since the episode's details were read: the
    /// list names the other cut and its place, and Play goes by the list.
    func testTheListsNewerProgressChoosesTheCut() async throws {
        let versions = #"[{"fileId":1,"editionRaw":"Extended","editionKey":"extended"},"#
            + #"{"fileId":2,"editionRaw":"Theatrical","editionKey":"theatrical"}]"#
        let older = #"{"contentId":"\#(episodeID(1, 1))","type":"episode","title":"E","seriesId":"\#(id)","#
            + #""versions":\#(versions),"userData":{"played":false,"isInProgress":true,"positionSeconds":120,"#
            + #""durationSeconds":2700,"lastFileId":1}}"#
        let server = await makeServer(seasons: [season(1, inProgress: 1)],
                                      pages: [1: [episode(1, 1, position: 1_500, inProgress: true, lastFile: 2)]])
        await server.set("watch:\(episodeID(1, 1))", older)
        let cache = ItemDetailCache { ItemDetailViewModel(requests: server.requests) }
        let memory = try makeMemory()
        let expected = Start(contentId: episodeID(1, 1), fileId: 2, resume: 1_500, edition: "theatrical")
        let poster = await TVDetailPlaybackRules.readSeriesStart(seriesId: id, cache: cache, memory: memory)
        XCTAssertEqual(poster, expected)

        let detail = try JSONDecoder().decode(ItemDetail.self, from: Data(older.utf8))
        XCTAssertEqual(TVDetailPlaybackRules.seriesStart(
            of: detail.contentId, seriesId: id, episode: cache.viewModel(for: id).episodesBySeason[1]?.first,
            detail: detail, memory: memory
        ), expected, "the page's Play agrees")
    }

    func testAfterPlaybackThePosterMovesOn() async throws {
        let server = await makeServer(seasons: [season(1, watched: 1)],
                                      pages: [1: [episode(1, 1, played: true), episode(1, 2), episode(1, 3)]])
        let cache = ItemDetailCache { ItemDetailViewModel(requests: server.requests) }
        let first = await TVDetailPlaybackRules.readSeriesStart(seriesId: id, cache: cache, memory: try makeMemory())
        XCTAssertEqual(first?.contentId, episodeID(1, 2))

        await server.set("episodes:\(id):1", page([episode(1, 1, played: true), episode(1, 2, played: true), episode(1, 3)]))
        let refreshed = await cache.refreshAfterPlayback(contentIds: [episodeID(1, 2), id, "\(id)-S1"])
        XCTAssertEqual(refreshed, [id], "a series played from its poster is kept up to date like one played from its page")
        XCTAssertEqual(TVDetailPlaybackRules.openingEpisode(of: cache.viewModel(for: id))?.contentId, episodeID(1, 3))
    }

    /// The page was left on season 2, and the season it opens on has no files.
    func testASeasonLeftOpenIsNotPlayedWhenTheOpeningOneHasNothing() async throws {
        let server = await makeServer(seasons: [season(1), season(2)], pages: [
            1: [episode(1, 1, files: "[]")], 2: [episode(2, 1)],
        ])
        let cache = ItemDetailCache { ItemDetailViewModel(requests: server.requests) }
        let model = cache.viewModel(for: id)
        await model.loadDetail(contentId: id)
        await model.selectSeason(try XCTUnwrap(model.seasons.first { $0.seasonNumber == 2 }))
        let start = await TVDetailPlaybackRules.readSeriesStart(seriesId: id, cache: cache, memory: try makeMemory())
        XCTAssertNil(start, "the page opens instead")
        XCTAssertEqual(model.episodes.first?.contentId, episodeID(2, 1))
    }

    func testNothingToPlayAndFailedReadsFindNothing() async throws {
        let memory = try makeMemory()
        let server = await makeServer(seasons: [season(1)], pages: [1: [episode(1, 1, files: "[]")]])
        let cache = ItemDetailCache { ItemDetailViewModel(requests: server.requests) }
        let missing = await TVDetailPlaybackRules.readSeriesStart(seriesId: id, cache: cache, memory: memory)
        XCTAssertNil(missing)

        await server.fail("episodes:\(id):1", with: URLError(.cannotConnectToHost))
        let noEpisodes = await TVDetailPlaybackRules.readSeriesStart(seriesId: id, cache: cache, memory: memory)
        XCTAssertNil(noEpisodes, "a kept page isn't played when the server doesn't answer")

        await server.fail("seasons:\(id)", with: URLError(.cannotConnectToHost))
        let noSeasons = await TVDetailPlaybackRules.readSeriesStart(seriesId: id, cache: cache, memory: memory)
        XCTAssertNil(noSeasons)
        XCTAssertFalse(cache.viewModel(for: id).seasonListFailed, "the page opened next loads as usual")
    }

    // MARK: The press

    func testAPressPlaysOnceHoweverOftenItIsRepeated() async throws {
        let answers = Answers()
        let play = TVSeriesPosterPlay(find: answers.find)
        let router = AppRouter()
        press(play, router) { XCTFail("the page opens only when nothing can play") }
        press(play, router) { XCTFail("the page opens only when nothing can play") }
        await answers.waitForRequests(1)
        await settle()
        XCTAssertEqual(answers.asked, [id])

        answers.reply(Start(contentId: "episode", fileId: 7, resume: 600))
        await settle()
        let player = try XCTUnwrap(router.presentedPlayer)
        XCTAssertEqual(player.contentId, "episode")
        XCTAssertEqual(player.fileId, 7)
        XCTAssertEqual(player.resumePosition, 600)
        XCTAssertFalse(player.startFromBeginning)
        XCTAssertNotNil(player.viewerStart, "it's the viewer's own Play")
        XCTAssertNil(play.waitingID)
    }

    func testNothingFoundOpensThePage() async {
        let answers = Answers()
        let play = TVSeriesPosterPlay(find: answers.find)
        let router = AppRouter()
        var opened = 0
        press(play, router) { opened += 1 }
        await answers.waitForRequests(1)
        answers.reply(nil)
        await settle()
        XCTAssertEqual(opened, 1)
        XCTAssertNil(router.presentedPlayer)
    }

    func testMovingAwayOrOpeningSomethingDropsThePress() async {
        let leaves: [(String, @MainActor (TVSeriesPosterPlay, AppRouter) -> Void)] = [
            ("focus left", { play, _ in play.cancel(self.id) }),
            ("the app was left", { _, _ in
                NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
            }),
            ("a page opened", { _, router in router.navigate(to: .settings) }),
            ("another player opened", { _, router in router.presentPlayer(contentId: "other") }),
            ("a call came", { _, _ in VividPlaybackHold.shared.holdUntilPlay() }),
        ]
        for (name, leave) in leaves {
            for found in [Start(contentId: "episode"), nil] {
                let answers = Answers()
                let play = TVSeriesPosterPlay(find: answers.find)
                let router = AppRouter()
                press(play, router) { XCTFail("\(name): the page opened late") }
                await answers.waitForRequests(1)
                leave(play, router)
                answers.reply(found)
                await settle()
                XCTAssertNotEqual(router.presentedPlayer?.contentId, "episode", name)
                XCTAssertNil(play.waitingID, name)
            }
        }
    }

    func testAnotherPostersLostFocusLeavesThePress() async {
        let answers = Answers()
        let play = TVSeriesPosterPlay(find: answers.find)
        press(play, AppRouter()) {}
        play.cancel("another-series")
        XCTAssertEqual(play.waitingID, id)
        play.cancel()
        await settle()
        answers.reply(nil)
    }

    func testTheDotsWaitForASlowAnswer() async throws {
        let answers = Answers()
        let play = TVSeriesPosterPlay(find: answers.find)
        press(play, AppRouter()) {}
        await answers.waitForRequests(1)
        XCTAssertNil(play.dotsID, "a quick answer never shows them")
        let deadline = ContinuousClock.now + .seconds(5)
        while play.dotsID == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(play.dotsID, id)

        answers.reply(nil)
        await settle()
        XCTAssertNil(play.dotsID)
    }

    // MARK: Helpers

    /// Holds every search until the test answers it.
    @MainActor
    private final class Answers {
        private(set) var asked: [String] = []
        private var waiting: [CheckedContinuation<Start?, Never>] = []

        func find(_ id: String) async -> Start? {
            asked.append(id)
            return await withCheckedContinuation { waiting.append($0) }
        }

        func reply(_ start: Start?) {
            let all = waiting
            waiting = []
            all.forEach { $0.resume(returning: start) }
        }

        func waitForRequests(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async {
            let deadline = ContinuousClock.now + .seconds(5)
            while waiting.count < count {
                guard ContinuousClock.now < deadline else { return XCTFail("Timed out", file: file, line: line) }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    private func press(_ play: TVSeriesPosterPlay, _ router: AppRouter, open: @escaping () -> Void) {
        play.press(contentId: id, posterURL: nil, backdropURL: nil, router: router, open: open)
    }

    private func settle() async {
        try? await Task.sleep(for: .milliseconds(50))
    }

    private func makeMemory() throws -> EditionMemory {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return EditionMemory(defaults: defaults) { "one" }
    }

    private func makeServer(seasons: [String], pages: [Int: [String]]) async -> DetailTestServer {
        let server = DetailTestServer()
        await server.set("detail:\(id)", #"{"contentId":"\#(id)","type":"series","title":"Show"}"#)
        await server.set("seasons:\(id)", #"{"seasons":[\#(seasons.joined(separator: ","))]}"#)
        for (number, rows) in pages { await server.set("episodes:\(id):\(number)", page(rows)) }
        return server
    }

    private func page(_ rows: [String]) -> String { #"{"episodes":[\#(rows.joined(separator: ","))]}"# }

    private func season(_ number: Int, watched: Int = 0, inProgress: Int = 0, played: Bool = false) -> String {
        #"{"contentId":"\#(id)-season-\#(number)","seasonNumber":\#(number),"episodeCount":\#(played ? watched : 3),"#
            + #""userData":{"played":\#(played),"watchedCount":\#(watched),"inProgressCount":\#(inProgress)}}"#
    }

    private func episodeID(_ season: Int, _ episode: Int) -> String { "\(id)-s\(season)e\(episode)" }

    private func episode(_ season: Int, _ number: Int, played: Bool = false, position: Double = 0,
                         inProgress: Bool = false, lastFile: Int? = nil, files: String = "null") -> String {
        #"{"contentId":"\#(episodeID(season, number))","seasonNumber":\#(season),"episodeNumber":\#(number),"#
            + #""files":\#(files),"userData":{"played":\#(played),"isInProgress":\#(inProgress),"#
            + #""positionSeconds":\#(position),"durationSeconds":2700"#
            + (lastFile.map { #","lastFileId":\#($0)"# } ?? "") + "}}"
    }
}
#endif
