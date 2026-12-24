// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Next Up after the next episode failed to start: Try Again, in Play Now's
/// place and on the Siri Remote's Play/Pause, starts that episode as the
/// viewer's own pick from its own saved place.
///
/// The loads are real up to the session start, which fails here in place of
/// a server.
@MainActor
final class NextEpisodeTryAgainTests: XCTestCase {
    private struct ServerDown: Error {}

    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    func testTryAgainStartsTheFailedEpisodeFromItsOwnPlace() async throws {
        let model = try player()
        await failNextEpisode(of: model)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertTrue(model.canTryNextEpisodeAgain)
        XCTAssertNil(model.error)

        let start = try XCTUnwrap(pressed(model))
        XCTAssertEqual(start.request.contentId, PlayerPolishFixture.nextContentId)
        XCTAssertNil(start.position, "Any position, the last episode's included, would win over the saved one")
        XCTAssertFalse(start.request.startFromBeginning)
        XCTAssertFalse(start.origin.isAutomatic)
    }

    func testNothingStartsByItselfAfterTheFailure() async throws {
        let model = try player()
        await failNextEpisode(of: model)
        let loads = model.freshLoadGeneration

        model.startNextUpCountdownIfNeeded()
        model.playNextEpisode(startOrigin: .automatic)

        XCTAssertTrue(model.nextUpAutoplayCancelled)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertEqual(model.freshLoadGeneration, loads)
        XCTAssertTrue(model.canTryNextEpisodeAgain)
        XCTAssertTrue(model.settings.autoPlayNextEpisode)
    }

    func testPressingTwiceLoadsOnceAndAnotherFailureEndsAtRetry() async throws {
        let model = try player()
        await failNextEpisode(of: model)
        let loads = model.freshLoadGeneration

        model.playNextEpisodeNow()
        XCTAssertFalse(model.canTryNextEpisodeAgain)
        XCTAssertFalse(model.showNextUpScreen)
        model.playNextEpisodeNow()
        XCTAssertEqual(model.freshLoadGeneration, loads + 1)

        await model.freshLoadTask?.value
        XCTAssertNotNil(model.error)
        XCTAssertFalse(model.canTryNextEpisodeAgain)
        XCTAssertEqual(model.lastLoadRequest?.contentId, PlayerPolishFixture.nextContentId)
    }

    func testTryAgainPlaysThroughAHold() async throws {
        let model = try player()
        await failNextEpisode(of: model)
        VividPlaybackHold.shared.holdUntilPlay()

        let start = try XCTUnwrap(pressed(model))

        XCTAssertTrue(VividPlaybackHold.shared.permitsPlay(start.origin))
    }

    func testAShuffleOffersTheOneAfterAndTriesOnlyItsLastAgain() async throws {
        let model = try player()
        model.shuffleQueue = EpisodeShuffleQueue(seriesId: "fixture-series", seriesTitle: nil, episodes: [
            try episode(PlayerPolishFixture.contentId, 1), try episode(PlayerPolishFixture.nextContentId, 2),
            try episode("fixture-episode-3", 3),
        ])
        await failNextEpisode(of: model)
        XCTAssertNotNil(model.nextUpStartError)
        XCTAssertFalse(model.canTryNextEpisodeAgain)
        XCTAssertEqual(model.nextUpEpisode?.contentId, "fixture-episode-3")

        // Play Now goes on to it, and it fails too.
        model.playNextEpisodeNow()
        XCTAssertEqual(model.lastLoadRequest?.contentId, "fixture-episode-3")
        await model.freshLoadTask?.value
        XCTAssertTrue(model.canTryNextEpisodeAgain)

        let start = try XCTUnwrap(pressed(model))
        XCTAssertEqual(start.request.contentId, "fixture-episode-3")
        XCTAssertTrue(start.request.startFromBeginning, "Shuffled episodes play from the start")
        XCTAssertTrue(start.request.isShuffled)
    }

    func testAQueuedTitleThatFailsStillEndsAtRetry() async throws {
        let model = try player()
        model.playbackQueue = PlaybackQueue { .init(server: "s", profile: "p", account: nil) }
        model.attachPlaybackQueue(to: PlayerPolishFixture.contentId, offline: false)
        let film = PlaybackQueueEntry(contentId: "film", title: "Film")
        model.playbackQueue.add(film, next: false)

        await failNextEpisode(of: model)

        XCTAssertNotNil(model.error)
        XCTAssertFalse(model.canTryNextEpisodeAgain)
        XCTAssertEqual(model.playbackQueue.entries, [film])
    }

    func testADownloadIsTriedAgainAsTheSameDownload() async throws {
        let model = try offlinePlayer()
        await failNextEpisode(of: model)
        XCTAssertTrue(model.canTryNextEpisodeAgain)

        let start = try XCTUnwrap(pressed(model))
        XCTAssertEqual(start.request.contentId, PlayerPolishFixture.nextContentId)
        XCTAssertEqual(start.request.offlineDownloadId, "download-2")
        XCTAssertNil(start.position)
    }

    func testAnotherServerOrProfileTakesTryAgainAway() async throws {
        let model = try player()
        var profile = "p"
        model.playbackQueue = PlaybackQueue { .init(server: "s", profile: profile, account: nil) }
        model.attachPlaybackQueue(to: PlayerPolishFixture.contentId, offline: false)
        await failNextEpisode(of: model)
        XCTAssertTrue(model.canTryNextEpisodeAgain)

        profile = "other"
        model.playbackQueue.sessionChanged()

        XCTAssertFalse(model.canTryNextEpisodeAgain)
        XCTAssertNil(pressed(model))
    }

    func testAFailureAfterTheServerOrProfileChangedOffersNothing() async throws {
        let model = try player()
        await failNextEpisodeWhileTheProfileChanges(of: model)
        assertNothingOffered(model)
    }

    func testAShuffleOffersNothingAfterTheServerOrProfileChanged() async throws {
        let model = try player()
        model.shuffleQueue = EpisodeShuffleQueue(seriesId: "fixture-series", seriesTitle: nil, episodes: [
            try episode(PlayerPolishFixture.contentId, 1), try episode(PlayerPolishFixture.nextContentId, 2),
            try episode("fixture-episode-3", 3),
        ])
        await failNextEpisodeWhileTheProfileChanges(of: model)
        assertNothingOffered(model)
    }

    func testADownloadOffersNothingAfterTheServerOrProfileChanged() async throws {
        let during = try offlinePlayer()
        await failNextEpisodeWhileTheProfileChanges(of: during, offline: true)
        assertNothingOffered(during)

        // Or once Try Again is already showing.
        let after = try offlinePlayer()
        var profile = "p"
        after.playbackQueue = PlaybackQueue { .init(server: "s", profile: profile, account: nil) }
        await failNextEpisode(of: after)
        XCTAssertTrue(after.canTryNextEpisodeAgain)
        profile = "other"
        after.playbackQueue.sessionChanged()
        XCTAssertFalse(after.canTryNextEpisodeAgain)
        XCTAssertNil(pressed(after))
    }

    func testTheEndOfASeriesHasNothingToTryAgain() throws {
        let model = try player()
        model.nextUpEpisode = nil
        model.beginNextUpPostroll(videoEnded: true)
        XCTAssertFalse(model.canTryNextEpisodeAgain)
        XCTAssertNil(pressed(model))
    }

    // MARK: Helpers

    private typealias Start = (request: PlayerViewModel.LoadRequest, position: Double?, origin: PlaybackStartOrigin)

    /// An episode near its end, with another one after it.
    private func player() throws -> PlayerViewModel {
        let model = try PlayerPolishFixture.make(in: self, position: 3_400).model
        model.hasStartedPlayback = true
        return model
    }

    /// A downloaded episode near its end, with another download after it.
    private func offlinePlayer() throws -> PlayerViewModel {
        let model = try PlayerPolishFixture.make(in: self, position: 3_400, offline: true).model
        model.hasStartedPlayback = true
        model.offlineWatchedLookup = { _ in false }
        model.offlineNextUpLookup = { _ in
            DownloadRecord(
                id: "download-2", contentId: "fixture-series", episodeId: PlayerPolishFixture.nextContentId,
                mediaFileId: 1, format: "original", serverStatus: "ready", localStatus: .completed, fileSize: 100,
                bytesDownloaded: 100, mediaFilename: "media.mp4", manifestFilename: "manifest.json", title: "Two",
                type: "episode", seriesId: "fixture-series", seriesTitle: "Fixture series", seasonNumber: 1,
                episodeNumber: 2, registeredAt: Date(timeIntervalSince1970: 0)
            )
        }
        model.loadNextUpCandidate(for: try XCTUnwrap(model.currentWatchDetail))
        return model
    }

    /// The change lands while the next episode is still starting.
    private func failNextEpisodeWhileTheProfileChanges(of model: PlayerViewModel, offline: Bool = false) async {
        var profile = "p"
        let queue = PlaybackQueue { .init(server: "s", profile: profile, account: nil) }
        model.playbackQueue = queue
        model.attachPlaybackQueue(to: PlayerPolishFixture.contentId, offline: offline)
        model.testRecorder?.prepareFreshPlayback = { _ in
            profile = "other"
            queue.sessionChanged()
            throw ServerDown()
        }
        model.showNextUpNow()
        model.playNextEpisode(startOrigin: .automatic)
        XCTAssertEqual(model.lastLoadRequest?.contentId, PlayerPolishFixture.nextContentId)
        await model.freshLoadTask?.value
    }

    private func assertNothingOffered(_ model: PlayerViewModel, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(model.showNextUpScreen, "The failure still ends at Next Up", file: file, line: line)
        XCTAssertNil(model.nextUpStartError, file: file, line: line)
        XCTAssertNil(model.nextUpEpisode, file: file, line: line)
        XCTAssertNil(pressed(model), file: file, line: line)
    }

    /// Next Up plays on by itself, and the start fails.
    private func failNextEpisode(of model: PlayerViewModel) async {
        model.testRecorder?.prepareFreshPlayback = { _ in throw ServerDown() }
        model.showNextUpNow()
        model.playNextEpisode(startOrigin: .automatic)
        XCTAssertNotNil(model.freshLoadTask)
        await model.freshLoadTask?.value
    }

    /// Presses the button (or Play/Pause) and returns what it asked for,
    /// without loading it. Nil when nothing was.
    private func pressed(_ model: PlayerViewModel) -> Start? {
        var asked: (PlayerViewModel.LoadRequest, PlaybackStartOrigin)?
        model.debugFreshLoadInterceptor = { request, origin in
            asked = (request, origin)
            return true
        }
        // Not a position any test expects.
        model.testRecorder?.freshResumePosition = -1
        model.playNextEpisodeNow()
        model.debugFreshLoadInterceptor = nil
        return asked.map { ($0.0, model.testRecorder?.freshResumePosition, $0.1) }
    }

    private func episode(_ contentId: String, _ number: Int) throws -> EpisodeListItem {
        try JSONDecoder().decode(EpisodeListItem.self, from: Data(
            #"{"contentId":"\#(contentId)","seasonNumber":1,"episodeNumber":\#(number),"title":"Episode"}"#.utf8
        ))
    }
}
