// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Next Up when an episode between the current one and the one it offers is
/// missing from the server: no count runs and nothing plays on by itself,
/// and the viewer's Play Now still plays the later episode.
@MainActor
final class NextUpMissingEpisodeTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    /// The titles a player asked to load. They stop there, so no test
    /// reaches a server.
    @MainActor
    private final class Starts {
        var all: [String] = []
    }

    /// A player whose next episode, S1E3, comes after a missing S1E2.
    private func player(position: Double) throws -> (model: PlayerViewModel, epoch: VividPlaybackController.LoadEpoch, starts: Starts) {
        let fixture = try PlayerPolishFixture.make(in: self, position: position)
        let model = fixture.model
        model.vividPlaybackController.activateAudioSession = { true }
        model.nextUpEpisode = try gapCandidate()
        let starts = Starts()
        model.debugFreshLoadInterceptor = { request, _ in
            starts.all.append(request.contentId)
            return true
        }
        return (model, fixture.epoch, starts)
    }

    private func gapCandidate() throws -> PlayerNextUpEpisode {
        let next = try JSONDecoder().decode(EpisodeListItem.self, from: Data(
            #"{"contentId":"fixture-episode-3","seasonNumber":1,"episodeNumber":3,"title":"The one after"}"#.utf8
        ))
        return PlayerNextUpEpisode(
            episode: next, seriesId: "fixture-series", seriesTitle: "Fixture series",
            missingEpisode: PlayerNextUpMissingEpisode(seasonNumber: 1, episodeNumber: 2, isInAnotherSeason: false)
        )
    }

    private func assertWaiting(_ model: PlayerViewModel, _ starts: Starts, _ label: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(model.showNextUpScreen, label, file: file, line: line)
        XCTAssertNil(model.nextUpCountdownSeconds, label, file: file, line: line)
        XCTAssertNil(model.nextUpCountdownTask, label, file: file, line: line)
        XCTAssertEqual(starts.all, [], label, file: file, line: line)
        XCTAssertEqual(model.nextUpEpisode?.missingEpisode?.episodeNumber, 2, label, file: file, line: line)
    }

    func testThePromptBeforeTheEndNeverCountsDownOrPlaysOn() throws {
        let (model, epoch, starts) = try player(position: 3_590)
        model.updateNextUpPresentation(for: 3_590)
        assertWaiting(model, starts, "prompt")
        model.updateNextUpPresentation(for: 3_599.9)
        assertWaiting(model, starts, "last moments")

        // The prompt was up when the episode ended.
        model.currentTime = 3_599.9
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
        XCTAssertTrue(model.nextUpScreenVideoEnded)
        assertWaiting(model, starts, "end")

        model.playNextEpisodeNow()
        XCTAssertEqual(starts.all, ["fixture-episode-3"], "Play Now plays the later episode")
    }

    func testTheEndWithoutAPromptDoesNotCountDown() throws {
        let (model, epoch, starts) = try player(position: 3_597)
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
        XCTAssertTrue(model.nextUpScreenVideoEnded)
        assertWaiting(model, starts, "end")

        // Nothing that restarts a count brings one back.
        model.setNextUpAutoPlayEnabled(true)
        assertWaiting(model, starts, "Auto-play turned on")
        model.setSleepTimer(.endOfEpisode)
        model.setSleepTimer(.off)
        assertWaiting(model, starts, "Sleep Timer turned off")
        model.playNextEpisode(startOrigin: .automatic)
        assertWaiting(model, starts, "automatic start")
    }

    func testCreditsOpenNextUpWithoutACount() throws {
        let (model, _, starts) = try player(position: 3_400)
        model.creditsRange = TimeRange(start: 3_390, end: 3_598)
        model.updateNextUpPresentation(for: 3_400)
        XCTAssertEqual(model.nextUpPresentationSource, .credits)
        assertWaiting(model, starts, "credits")
    }

    func testNextUpOpenedFromTheControlsNeverCountsDown() throws {
        let (model, _, starts) = try player(position: 3_400)
        model.showNextUpNow()
        XCTAssertEqual(model.nextUpPresentationSource, .hud)
        model.updateNextUpPresentation(for: 3_550)
        assertWaiting(model, starts, "under the threshold")
        model.updateNextUpPresentation(for: 3_599.9)
        assertWaiting(model, starts, "last moments")
    }

    // MARK: Finding the gap

    private func row(_ number: Int, files: [EpisodeFile]?) -> EpisodeListItem {
        EpisodeListItem(contentId: "fixture-episode-\(number)", seasonNumber: 1, episodeNumber: number, title: nil,
                        overview: nil, airDate: "2020-01-0\(number)", runtime: nil, imdbId: nil, tmdbId: nil,
                        tvdbId: nil, stillUrl: nil, stillThumbhash: nil, userData: nil, files: files)
    }

    /// The player's own lookup against a server that lists S1E1 and S1E3, and
    /// S1E2 only in its list of missing episodes, as Silo does.
    func testThePlayersLookupWaitsForTheMissingListAndNeverPlaysOn() async throws {
        let (model, epoch, starts) = try player(position: 3_590)
        let season = try JSONDecoder().decode(Season.self, from: Data(#"{"contentId":"season-1","seasonNumber":1}"#.utf8))
        let file = EpisodeFile(fileId: 1, resolution: nil, codecVideo: nil, hdr: nil, audioChannels: nil,
                               container: nil, fileSize: nil)
        let listed = [row(1, files: [file]), row(3, files: [file])]
        let missing = [row(2, files: [])]
        var offeredBeforeTheList = false
        model.nextUpRequests = PlayerNextUpRequests(
            seasons: { _ in [season] },
            episodes: { _, number in number == 1 ? listed : [] },
            missingList: { [weak model] in
                // The end is close, so an early candidate could play on.
                model?.updateNextUpPresentation(for: 3_599.9)
                offeredBeforeTheList = model?.nextUpEpisode != nil
                return { seasonId in seasonId == "season-1" ? missing : [] }
            }
        )

        model.loadNextUpCandidate(for: try XCTUnwrap(model.currentWatchDetail))
        XCTAssertTrue(model.isLoadingNextUpEpisode)
        await model.nextUpLookupTask?.value

        XCTAssertFalse(offeredBeforeTheList)
        XCTAssertEqual(model.nextUpEpisode?.contentId, "fixture-episode-3")
        XCTAssertFalse(model.isLoadingNextUpEpisode)
        assertWaiting(model, starts, "found")
        model.currentTime = 3_599.9
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
        assertWaiting(model, starts, "end")
    }

    func testShuffleAndOfflineNeverAskForTheMissingList() async throws {
        for offline in [false, true] {
            let model = try PlayerPolishFixture.make(in: self, offline: offline).model
            var asked = 0
            model.nextUpRequests = PlayerNextUpRequests(
                seasons: { _ in asked += 1; return [] }, episodes: { _, _ in asked += 1; return [] },
                missingList: { asked += 1; return nil }
            )
            model.offlineNextUpLookup = { _ in nil }
            if !offline {
                model.shuffleQueue = EpisodeShuffleQueue(seriesId: "fixture-series", seriesTitle: nil,
                                                         episodes: [row(1, files: nil), row(4, files: nil)])
            }
            model.loadNextUpCandidate(for: try XCTUnwrap(model.currentWatchDetail))
            await model.nextUpLookupTask?.value
            XCTAssertEqual(asked, 0, offline ? "offline" : "shuffle")
            XCTAssertEqual(model.nextUpEpisode?.contentId, offline ? nil : "fixture-episode-4")
        }
    }

    /// A refresh that finds the gap stops a count already running.
    func testARefreshedCandidateWithAGapStopsTheCount() throws {
        let (model, epoch, starts) = try player(position: 3_597)
        let gap = try XCTUnwrap(model.nextUpEpisode)
        model.nextUpEpisode = nil
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
        let next = try JSONDecoder().decode(EpisodeListItem.self, from: Data(
            #"{"contentId":"fixture-episode-2","seasonNumber":1,"episodeNumber":2,"title":"The next one"}"#.utf8
        ))
        model.nextUpEpisode = PlayerNextUpEpisode(episode: next, seriesId: "fixture-series", seriesTitle: "Fixture series")
        model.startNextUpCountdownIfNeeded()
        XCTAssertNotNil(model.nextUpCountdownTask, "No gap, so it counts down")

        model.nextUpEpisode = gap
        model.startNextUpCountdownIfNeeded()
        assertWaiting(model, starts, "refreshed")
    }
}
