// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Where Retry resumes. A title that failed before its first picture repeats
/// the request it was started with, never the player's clock, which can be
/// zero or the previous title's. One that has played resumes where it was.
///
/// The loads are real up to the session start, which fails here in place of
/// a server.
@MainActor
final class PlaybackRetryTests: XCTestCase {
    private struct ServerDown: Error {}

    // MARK: Before the first picture

    func testRetryBeforeOpeningRepeatsTheExplicitResumePosition() async throws {
        let model = try playerWithAnotherTitleOnTheClock()
        await load(request(), in: model, resumingAt: 4_200)
        // Another try that fails the same way still remembers it.
        model.retry()
        await model.freshLoadTask?.value
        XCTAssertNotNil(model.error)
        XCTAssertEqual(try retried(model).position, 4_200)
    }

    func testRetryBeforeOpeningLeavesTheSavedPlaceToTheServerOrDownload() async throws {
        for downloadId in [nil, "download-film"] {
            let model = try playerWithAnotherTitleOnTheClock()
            await load(request(downloadId: downloadId), in: model, resumingAt: nil)
            let retry = try retried(model)
            XCTAssertNil(retry.position, "any position, zero included, would win over the saved one")
            XCTAssertEqual(retry.request.offlineDownloadId, downloadId)
            XCTAssertFalse(retry.request.startFromBeginning)
        }
    }

    func testRetryOfAStartFromTheBeginningStaysOne() async throws {
        let model = try playerWithAnotherTitleOnTheClock()
        await load(request(startFromBeginning: true), in: model, resumingAt: nil)
        let retry = try retried(model)
        XCTAssertTrue(retry.request.startFromBeginning)
        XCTAssertNil(retry.position)

        // A page can also ask for the start with an explicit zero.
        await load(request(), in: model, resumingAt: 0)
        XCTAssertEqual(try retried(model).position, 0)
    }

    func testRetryOfTheMovieAfterCinemaIntrosKeepsItsResumePosition() async throws {
        let model = try playerWithAnotherTitleOnTheClock()
        let intro = CinemaIntro(contentId: "trailer", kind: .trailer)
        model.cinemaIntroQueue = .init(
            feature: request(), featureResumePositionOverride: 4_200, featureTitle: "Film", intros: [intro]
        )
        model.lastLoadRequest = .cinemaIntro(intro)
        model.debugFreshLoadInterceptor = nil
        model.skipCinemaIntro(all: true)
        await model.freshLoadTask?.value
        let retry = try retried(model)
        XCTAssertEqual(retry.request.contentId, "film")
        XCTAssertNil(retry.request.cinemaIntro)
        XCTAssertEqual(retry.position, 4_200)
    }

    func testRetryOfAQueuedTitleUsesItsOwnSavedPlace() async throws {
        let model = try playerWithAnotherTitleOnTheClock()
        model.playbackQueue = PlaybackQueue { .init(server: "s", profile: "p", account: nil) }
        model.attachPlaybackQueue(to: PlayerPolishFixture.contentId, offline: false)
        let entry = PlaybackQueueEntry(contentId: "film", title: "Film")
        model.playbackQueue.add(entry, next: true)
        model.playQueuedItem(entry)
        await model.freshLoadTask?.value
        XCTAssertEqual(model.failedQueueEntry, entry)
        let retry = try retried(model)
        XCTAssertEqual(retry.request.contentId, "film")
        XCTAssertNil(retry.position)
    }

    func testASeekWhileOpeningIsWhereRetryResumes() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        model.lastLoadRequest?.resumePosition = 1_200
        XCTAssertFalse(model.hasStartedPlayback)
        model.commitSeek(to: 2_000, source: "test")
        model.seekReplanTask?.cancel()
        model.finalizeTerminalPlaybackError("The media could not be opened.")
        XCTAssertEqual(try retried(model).position, 2_000)
    }

    // MARK: After playback started

    func testRetryOnceTheTitleHasPlayedResumesInPlace() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 1_200).model
        model.hasStartedPlayback = true
        model.lastLoadRequest?.startFromBeginning = true
        model.lastLoadRequest?.resumePosition = 60
        model.finalizeTerminalPlaybackError("The media stream ended.")
        let retry = try retried(model)
        XCTAssertEqual(retry.position, 1_200)
        XCTAssertFalse(retry.request.startFromBeginning, "Retry doesn't repeat a Play from Beginning")
    }

    // MARK: Helpers

    /// A player whose session starts all fail, with an episode part-way
    /// through that the loads under test replace.
    private func playerWithAnotherTitleOnTheClock() throws -> PlayerViewModel {
        let model = try PlayerPolishFixture.make(in: self, position: 1_200).model
        model.hasStartedPlayback = true
        model.testRecorder?.prepareFreshPlayback = { _ in throw ServerDown() }
        return model
    }

    private func request(startFromBeginning: Bool = false, downloadId: String? = nil) -> PlayerViewModel.LoadRequest {
        PlayerViewModel.LoadRequest(
            contentId: "film", preferredFileId: nil, preferredAudioTrackIndex: nil,
            preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil,
            startFromBeginning: startFromBeginning, offlineDownloadId: downloadId
        )
    }

    private func load(
        _ request: PlayerViewModel.LoadRequest, in model: PlayerViewModel, resumingAt position: Double?
    ) async {
        model.debugFreshLoadInterceptor = nil
        model.beginFreshLoad(request: request, progressPosition: nil, resumePositionOverride: position)
        await model.freshLoadTask?.value
        XCTAssertNotNil(model.error, "the load ends at the Retry screen")
        XCTAssertFalse(model.hasStartedPlayback)
    }

    /// Presses Retry and returns what it asked for, without loading it.
    private func retried(
        _ model: PlayerViewModel, file: StaticString = #filePath, line: UInt = #line
    ) throws -> (request: PlayerViewModel.LoadRequest, position: Double?) {
        XCTAssertNotNil(model.error, "Retry is only offered on the failure panel", file: file, line: line)
        var asked: PlayerViewModel.LoadRequest?
        model.debugFreshLoadInterceptor = { request, _ in
            asked = request
            return true
        }
        // Not a position any test expects, so a Retry that never asked shows.
        model.testRecorder?.freshResumePosition = -1
        model.retry()
        return (try XCTUnwrap(asked, file: file, line: line), model.testRecorder?.freshResumePosition)
    }
}
