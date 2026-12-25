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
        XCTAssertFalse(model.hasStartedPlayback)
        // A Start Over gives way too: the seek is the later choice.
        model.lastLoadRequest?.startFromBeginning = true
        model.lastLoadRequest?.startIntent = .init(startFromBeginning: true)
        model.commitSeek(to: 2_000, source: "test")
        model.seekReplanTask?.cancel()
        model.finalizeTerminalPlaybackError("The media could not be opened.")
        let retry = try retried(model)
        XCTAssertEqual(retry.position, 2_000)
        XCTAssertFalse(retry.request.startFromBeginning)
    }

    /// The server is still answering, so the engine has nothing yet.
    func testASeekBeforeTheEngineHasALoadIsWhereRetryResumes() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        model.lastLoadRequest?.startIntent = .init(startFromBeginning: true)
        model.activeVividLoadEpoch = nil
        model.freshLoadTask = Task {}
        model.commitSeek(to: 2_000, source: "test")
        model.seekReplanTask?.cancel()
        XCTAssertEqual(model.lastLoadRequest?.startIntent?.resumePosition, 2_000)
        XCTAssertEqual(model.lastLoadRequest?.startIntent?.startFromBeginning, false)
    }

    /// Silo's plan replaces the load's request before the first picture. The
    /// open then fails here, as the prepared session names no stream.
    func testRetryAfterSilosPlanWasAdoptedStillStartsAsAsked() async throws {
        let cases: [(position: Double?, fromBeginning: Bool)] = [(4_200, false), (nil, true), (nil, false)]
        for asked in cases {
            let model = try playerWithAnotherTitleOnTheClock()
            let prepared = try siloPlayback()
            model.testRecorder?.prepareFreshPlayback = { _ in prepared }
            await load(request(startFromBeginning: asked.fromBeginning), in: model, resumingAt: asked.position)
            let adopted = try XCTUnwrap(model.lastLoadRequest)
            XCTAssertEqual(adopted.preferredFileId, 42, "the plan was adopted")
            XCTAssertFalse(adopted.startFromBeginning, "a recovery of the plan doesn't start over")

            let retry = try retried(model)
            XCTAssertEqual(retry.position, asked.position, "\(asked)")
            XCTAssertEqual(retry.request.startFromBeginning, asked.fromBeginning, "\(asked)")
        }
    }

    /// Silo could only play another cut, and it fails before its first
    /// picture. The saved place can be that cut's, where Shuffle never starts.
    func testRetryOfAShuffledEpisodeOnAnotherCutStillStartsFromTheBeginning() async throws {
        for isShuffled in [true, false] {
            let model = try playerWithAnotherTitleOnTheClock()
            let prepared = try siloPlayback(
                versions: #"[{"file_id":42,"edition_key":"theatrical"},{"file_id":1,"edition_key":"extended"}]"#)
            model.testRecorder?.prepareFreshPlayback = { _ in prepared }
            var asked = request(startFromBeginning: true)
            asked.edition = "extended"
            asked.isShuffled = isShuffled
            await load(asked, in: model, resumingAt: nil)
            XCTAssertEqual(model.lastLoadRequest?.edition, "theatrical")

            let retry = try retried(model)
            XCTAssertNil(retry.position)
            XCTAssertEqual(retry.request.startFromBeginning, isShuffled, "a page's start leaves it to that cut's place")
            XCTAssertEqual(retry.request.isShuffled, isShuffled)
        }
    }

    // MARK: After playback started

    func testRetryOnceTheTitleHasPlayedResumesInPlace() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 1_200).model
        model.hasStartedPlayback = true
        model.lastLoadRequest?.startFromBeginning = true
        model.lastLoadRequest?.startIntent = .init(startFromBeginning: true, resumePosition: 60)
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

    /// Silo's own words show as they are, unless they name an address.
    func testServerTextIsHiddenOnlyWhenItNamesAnAddress() {
        let addresses = [
            "Get https://media.example.invalid/x failed", "rtsp://nas/film", "Can't reach media.example.com.",
            "nas.local refused the connection", "Node media-1.tail0000.ts.net is offline", "nas:8096 is offline",
            "dial tcp 192.0.2.7:8096: connection refused", "Node 192.0.2.7 is busy.", "lookup nas: no such host",
            "Node 2001:db8::7 is busy", "dial [2001:db8::7]:8096", "fe80::1%en0: refused", "::1: refused",
            "Node 2001:db8:0:0:0:0:0:7.",
            String(repeating: "a", count: 200_000), "Failed to connect to nas:445", "nas:445: connection refused",
        ]
        let ordinary = [
            "You're already playing too many videos.", "Couldn't open The.Film.2024.1080p.WEB-DL.x264-GROUP.mkv",
            "Film (2024).mkv is missing", "Update Silo to 1.12.3 or later", "Needs version 4.10.2.0",
            "Resume at 1:10:00 failed", "Available from 10:30", "H.264, HEVC, E-AC-3 5.1 and TrueHD 7.1 aren't allowed",
            "Unsupported codec hvc1.2.4.L153.B0 or avc1.640028", "status:503", "16:9 at 23.976 fps",
            "Metadata lookup failed: try again", "Transcoding is off, e.g. for guests.",
            "Couldn't open Track.alac", "Couldn't connect to the transcoder", "Connection reset, try again at 10:30",
        ]
        for (texts, hidden) in [(addresses, true), (ordinary, false)] {
            for text in texts {
                XCTAssertEqual(PlaybackFailureText.namesAnAddress(text), hidden, text)
                let refusal = PlaybackV3TerminalFailure(reason: "route_capacity_unavailable", message: text, retryable: false)
                let shown = PlaybackFailureText.describe(refusal).shown ?? PlaybackFailureText.localized(text)
                XCTAssertEqual(shown != text, hidden, text)
                let http = HTTPError.http(statusCode: 503, body: String(
                    decoding: try! JSONEncoder().encode(["message": text]), as: UTF8.self))
                XCTAssertEqual(PlaybackFailureText.describe(http).shown != text, hidden, text)
            }
        }
    }

    func testLogLinesNeverCarryAnErrorsOwnText() {
        let address = "https://media.example.invalid:8920/Items/1"
        let network = URLError(.cannotConnectToHost, userInfo: ["NSErrorFailingURLStringKey": address])
        let refusal = PlaybackV3TerminalFailure(reason: "route_capacity_unavailable", message: address, retryable: false)
        let engine = PlaybackErrorInfo(kind: .sourceRefused, message: "The media source returned HTTP 404.", underlyingCode: 404)
        let expected: [(Error, String)] = [
            (network, "cannot_connect_to_host"), (HTTPError.network(underlying: network), "cannot_connect_to_host"),
            (HTTPError.http(statusCode: 503, body: address), "http_error(status: 503)"),
            (refusal, "refused route_capacity_unavailable"),
            (engine, "sourceRefused status 404: The media source returned HTTP 404."),
            (PlaybackErrorInfo(kind: .vodSourceFailed, message: "nas.local"), "vodSourceFailed: [message with an address]"),
        ]
        for (error, reason) in expected { XCTAssertEqual(PlaybackFailureText.logReason(error), reason) }
        XCTAssertFalse(PlaybackFailureText.logReason(VividLoadSpec.ValidationError.invalidStreamURL(address)).contains("example"))
    }

    // MARK: Helpers

    /// A playback on a Silo plan whose session has no stream to open.
    private func siloPlayback(versions: String = "[]") throws -> PreparedPlayback {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let detail = try decoder.decode(WatchDetail.self, from: Data(
            #"{"content_id":"film","type":"movie","title":"Film","versions":\#(versions)}"#.utf8))
        let plan = PlaybackEndFixtures.plan(sessionId: "silo-session", durationSeconds: PlayerPolishFixture.duration)
        let session = PlaybackSessionResponse(
            sessionId: "silo-session", userId: nil, profileId: nil, mediaFileId: 42,
            playMethod: "DirectPlay", position: 900, isPaused: false,
            streamUrl: "", audioTrackIndex: nil, durationSeconds: PlayerPolishFixture.duration,
            subtitleUrls: nil, playbackInfo: nil
        )
        return PreparedPlayback(
            watchDetail: detail, selectedVersion: PlayerPolishFixture.version(), session: session,
            protocolV3: PreparedPlaybackV3(
                playbackAttemptId: "apple:fixture", planAttemptId: "apple-plan:fixture",
                planAttemptKey: plan.planAttemptKey,
                outputContextId: ApplePlaybackV3Capabilities.snapshot().outputContextId,
                serverFeatures: [PlaybackProtocolV3.planFeature], plan: plan
            )
        )
    }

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
