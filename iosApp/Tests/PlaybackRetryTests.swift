// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Where Retry resumes, and what the failure panel says. A title that failed before its first picture repeats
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

    // MARK: After a failed recovery

    /// The renewal has already disposed the engine when it fails, so without
    /// the Retry screen the viewer is left with a black player and a Play
    /// button that does nothing.
    func testAFailedSessionRenewalEndsAtRetryInPlace() async throws {
        let model = try PlayerPolishFixture.make(in: self, position: 1_200).model
        let recorder = try XCTUnwrap(model.testRecorder)
        model.hasStartedPlayback = true
        recorder.syncRenewalProgress = {}
        recorder.prepareFreshPlayback = { _ in throw ServerDown() }
        XCTAssertTrue(model.attemptStaleSessionRenewal(reason: "server_address_changed", observedPosition: 1_200))
        await model.staleSessionRecoveryTask?.value
        await model.freshLoadTask?.value
        try assertEndedAtRetry(model, recorder, resumingAt: 1_200)
    }

    #if os(iOS)
    func testAFailedReturnFromAirPlayEndsAtRetryInPlace() async throws {
        let model = try PlayerPolishFixture.make(in: self, position: 600).model
        let recorder = try XCTUnwrap(model.testRecorder)
        model.hasStartedPlayback = true
        recorder.prepareFreshPlayback = { _ in throw ServerDown() }
        model.handleVividControllerEvent(.airPlayHandOff(.resumeLucid(at: 1_500)))
        await model.freshLoadTask?.value
        try assertEndedAtRetry(model, recorder, resumingAt: 1_500)
    }
    #endif

    // MARK: What the panel says

    /// Emby and Jellyfin's transports throw the system's error, whose text
    /// carries the server's address.
    func testAnUnreachableServerNeverShowsTheSystemsErrorOrItsAddress() async throws {
        let address = "https://media.example.invalid:8920/Items/1"
        let error = URLError(.cannotConnectToHost, userInfo: [
            "NSErrorFailingURLStringKey": address, NSURLErrorFailingURLErrorKey: try XCTUnwrap(URL(string: address)),
        ])
        let model = try playerWithAnotherTitleOnTheClock()
        let recorder = try XCTUnwrap(model.testRecorder)
        recorder.prepareFreshPlayback = { _ in throw error }
        await load(request(), in: model, resumingAt: nil)
        XCTAssertEqual(model.error, ErrorState(error).message)
        XCTAssertFalse(try XCTUnwrap(model.error).contains("example.invalid"))
        XCTAssertTrue(recorder.entries.contains(.terminalError("The network request failed (-1004).")),
                      "what diagnostics read names no address either")

        // Next Up's notice reads the same.
        model.debugFreshLoadInterceptor = nil
        model.beginFreshLoad(request: request(), progressPosition: nil, origin: .autoplay)
        await model.freshLoadTask?.value
        XCTAssertEqual(model.nextUpStartError, ErrorState(error).message)
    }

    func testFailuresThatAreNotPlaybackFailuresReadAsErrorState() {
        let errors: [Error] = [
            URLError(.timedOut), HTTPError.network(underlying: URLError(.cannotFindHost)),
            HTTPError.http(statusCode: 503, body: nil), HTTPError.invalidURL("https://media.example.invalid"),
            HTTPError.http(statusCode: 401, body: #"{"message":"token expired"}"#),
            HTTPError.http(statusCode: 502, body: #"{"message":"dial tcp 192.0.2.7:8096: connection refused"}"#),
            HTTPError.http(statusCode: 502, body: #"{"message":"Get https://media.example.invalid/x failed"}"#),
            APIError.httpError(statusCode: 404),
        ]
        for error in errors {
            XCTAssertEqual(PlaybackFailureText.describe(error).shown, ErrorState(error).message, "\(error)")
        }
        // Errors with no wording of their own never show their description.
        for error in [ServerDown(), VividLoadSpec.ValidationError.invalidStreamURL("https://media.example.invalid/a"),
                      CancellationError()] as [Error] {
            XCTAssertEqual(PlaybackFailureText.describe(error).shown,
                           PlaybackFailureText.localized("Playback recovery exhausted the protocol V3 route ladder."))
        }
    }

    func testVividsAndTheServersOwnReasonsAreKept() {
        let limit = HTTPError.http(statusCode: 429, body: #"{"message":"You're already playing too many videos."}"#)
        XCTAssertEqual(PlaybackFailureText.describe(limit).shown, "You're already playing too many videos.")

        let refused = PlaybackV3TerminalFailure(reason: "profile_required",
                                                message: "Select a profile before starting playback.", retryable: false)
        let failure = PlaybackErrorInfo(kind: .softwarePipelineFailed, message: "Lucid playback failed (-13).")
        for error in [refused, failure, OfflinePlaybackBuilder.LoadError.mediaMissing] as [any LocalizedError] {
            let text = PlaybackFailureText.describe(error)
            XCTAssertEqual(text.message, error.errorDescription)
            XCTAssertNil(text.shown)
        }
        let timeout = PlaybackFailureText.describe(PlayerViewModel.BeginFreshLoadError.startSessionTimeout)
        XCTAssertEqual(timeout.message, "The server didn't respond in time.")
        XCTAssertNil(timeout.shown)
    }

    // MARK: Helpers

    private func assertEndedAtRetry(
        _ model: PlayerViewModel, _ recorder: PlayerTestRecorder, resumingAt position: Double,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        XCTAssertNil(model.activeVividLoadEpoch, "nothing is left to play", file: file, line: line)
        XCTAssertFalse(model.isLoading, file: file, line: line)
        let failures = recorder.entries.filter { if case .terminalError = $0 { true } else { false } }
        XCTAssertEqual(failures.count, 1, file: file, line: line)
        let retry = try retried(model, file: file, line: line)
        XCTAssertEqual(retry.position, position, file: file, line: line)
        XCTAssertFalse(retry.request.startFromBeginning, file: file, line: line)
    }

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
