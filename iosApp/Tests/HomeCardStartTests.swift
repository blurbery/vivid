// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Where a start from a Home card begins. The card can be older than the
/// server, so its position counts only when the item came without progress.
@MainActor
final class HomeCardStartTests: XCTestCase {
    private typealias StartRequest = PlaybackSessionBridge.StartRequest
    private typealias StartMetadata = PlaybackSessionBridge.StartMetadata

    private func request(
        card: Double?, explicit: Double? = nil, startFromBeginning: Bool = false, allowNearEndResume: Bool = false
    ) -> StartRequest {
        StartRequest(contentId: "movie", startFromBeginning: startFromBeginning, resumePosition: explicit,
                     cardPosition: card, allowNearEndResume: allowNearEndResume)
    }

    private func start(_ request: StartRequest, stored: Double?, carriesProgress: Bool = true) async -> Double? {
        await PlaybackSessionBridge().resolvedStartPosition(
            request, storedPosition: stored, storedDuration: nil, selectedDuration: 6_000,
            carriesProgress: carriesProgress
        )
    }

    private func detail(userData: String? = nil) throws -> WatchDetail {
        let progress = userData.map { ",\"userData\":\($0)" } ?? ""
        return try JSONDecoder().decode(WatchDetail.self, from: Data(
            "{\"contentId\":\"movie\",\"type\":\"movie\",\"title\":\"Film\"\(progress)}".utf8
        ))
    }

    // MARK: - Which position wins

    func testTheServersPositionBeatsTheCardsInBothDirections() async {
        let behind = await start(request(card: 720), stored: 2_400)
        XCTAssertEqual(behind, 2_400, "watched further on another device")
        let ahead = await start(request(card: 2_400), stored: 720)
        XCTAssertEqual(ahead, 720, "moved back on another device")
        // Emby and Jellyfin cards without progress carry a zero.
        let untouched = await start(request(card: 0), stored: 2_400)
        XCTAssertEqual(untouched, 2_400, "started on another device")
    }

    func testAFinishedOrResetTitleIgnoresTheCard() async {
        let zero = await start(request(card: 720), stored: 0)
        XCTAssertEqual(zero, 0)
        // Silo leaves a zero position out of the progress it sends.
        let omitted = await start(request(card: 720), stored: nil)
        XCTAssertNil(omitted)
    }

    func testTheCardCountsWhenTheItemCarriesNoProgress() async {
        let silo = await start(request(card: 720), stored: nil, carriesProgress: false)
        XCTAssertEqual(silo, 720)
        // The Emby and Jellyfin adapters fill in a zero.
        let native = await start(request(card: 720), stored: 0, carriesProgress: false)
        XCTAssertEqual(native, 720)
        let nearEnd = await start(request(card: 5_998), stored: nil, carriesProgress: false)
        XCTAssertEqual(nearEnd, 0, "the near-end rule still applies")
        let unusable = await start(request(card: .nan), stored: nil, carriesProgress: false)
        XCTAssertNil(unusable)
    }

    func testAnExplicitPositionAndStartOverStillWin() async {
        for carriesProgress in [true, false] {
            let explicit = await start(request(card: 720, explicit: 1_500, allowNearEndResume: true),
                                       stored: 2_400, carriesProgress: carriesProgress)
            XCTAssertEqual(explicit, 1_500)
            let startOver = await start(request(card: 720, startFromBeginning: true),
                                        stored: 2_400, carriesProgress: carriesProgress)
            XCTAssertEqual(startOver, 0)
        }
    }

    // MARK: - What each server sends

    func testSiloCarriesProgressOnlyWithItsBlock() throws {
        XCTAssertFalse(StartMetadata.silo(try detail()).carriesProgress)
        XCTAssertTrue(StartMetadata.silo(try detail(userData: #"{"played":true}"#)).carriesProgress)
        XCTAssertTrue(StartMetadata.silo(try detail(userData: #"{"positionSeconds":2400}"#)).carriesProgress)
    }

    func testEmbyAndJellyfinProgressIsReadFromTheItem() throws {
        let filledIn = try detail(userData: #"{"played":false,"positionSeconds":0}"#)
        let emby = EmbyConnection(serverURL: "https://media.example.test", token: nil, userID: "user-1",
                                  identity: nil, sessionOverride: nil)
        let jellyfin = JellyfinConnection(serverURL: "https://media.example.test", token: nil,
                                          userID: "11111111111111111111111111111111", identity: nil,
                                          sessionOverride: nil)
        for (raw, expected) in [
            (["Id": "movie"] as [String: Any], false),
            (["Id": "movie", "UserData": ["PlaybackPositionTicks": 0]] as [String: Any], true),
        ] {
            XCTAssertEqual(
                StartMetadata.emby(.init(connection: emby, raw: raw, detail: filledIn)).carriesProgress, expected)
            XCTAssertEqual(
                StartMetadata.jellyfin(.init(connection: jellyfin, raw: raw, detail: filledIn)).carriesProgress, expected)
        }
    }

    // MARK: - From the card to the server request

    func testACardStartAndItsRetryKeepThePositionAFallback() throws {
        let model = PlayerViewModel()
        defer { model.cleanup() }
        var loads: [PlayerViewModel.LoadRequest] = []
        model.debugFreshLoadInterceptor = { request, _ in
            loads.append(request)
            return true
        }

        model.loadAndPlay(contentId: "movie", startFromBeginning: false, cardPosition: 720)
        let first = try XCTUnwrap(loads.first)
        let sent = model.sessionStartRequest(for: first, resumePosition: nil, allowNearEndResume: false)
        XCTAssertNil(sent.resumePosition)
        XCTAssertEqual(sent.cardPosition, 720)

        model.lastLoadRequest = first
        model.retry()
        XCTAssertEqual(loads.count, 2)
        XCTAssertEqual(loads.last?.cardPosition, 720)
    }

    /// Silo's plan replaces the request before the first frame, so a load
    /// that then fails to open is retried from the plan's copy.
    func testRetryAfterASiloPlanKeepsTheFallback() throws {
        let model = PlayerViewModel()
        defer { model.cleanup() }
        var loads: [PlayerViewModel.LoadRequest] = []
        model.debugFreshLoadInterceptor = { request, _ in
            loads.append(request)
            return true
        }
        model.lastLoadRequest = cardRequest()
        let plan = PlaybackEndFixtures.plan(sessionId: "session-1", durationSeconds: 6_000)
        let version = FileVersion(fileId: 42, fileName: "film.mkv", resolution: "1920x1080", codecVideo: "h264",
                                  codecAudio: "aac", hdr: false, container: "mkv", fileSize: 1_000, duration: 6_000,
                                  bitrate: 768_000, videoTracks: nil, audioTracks: nil, subtitleTracks: nil,
                                  chapters: nil)
        model.adoptProtocolV3RenewalIntent(from: PreparedPlayback(
            watchDetail: try detail(), selectedVersion: version,
            session: ApplePlaybackV3PlanAdapter.playbackSession(
                plan: plan, sessionId: "session-1", selectedVersion: version, serverFeatures: []),
            protocolV3: PreparedPlaybackV3(
                playbackAttemptId: "apple:fixture-attempt", planAttemptId: "apple-plan:fixture-attempt",
                planAttemptKey: plan.planAttemptKey, outputContextId: nil,
                serverFeatures: [PlaybackProtocolV3.planFeature], plan: plan)
        ))
        XCTAssertNotNil(model.lastLoadRequest?.preferredQualityOverride, "the plan was adopted")

        model.retry()
        let retried = try XCTUnwrap(loads.last)
        XCTAssertEqual(retried.cardPosition, 720)
        let sent = model.sessionStartRequest(for: retried, resumePosition: nil, allowNearEndResume: false)
        XCTAssertNil(sent.resumePosition, "still not an explicit position")
        XCTAssertEqual(sent.cardPosition, 720)
    }

    func testTheFallbackEndsWhenTheTitlePlays() throws {
        let fixture = try PlayerPolishFixture.make(in: self)
        let model = fixture.model
        model.lastLoadRequest = cardRequest(contentId: PlayerPolishFixture.contentId)
        model.startedVividLoadEpoch = nil

        model.handleVividEvent(.init(epoch: fixture.epoch, event: .firstFrame))

        XCTAssertTrue(model.hasStartedPlayback)
        XCTAssertEqual(model.lastLoadRequest?.contentId, PlayerPolishFixture.contentId)
        XCTAssertNil(model.lastLoadRequest?.cardPosition)
    }

    private func cardRequest(contentId: String = "movie") -> PlayerViewModel.LoadRequest {
        var request = PlayerViewModel.LoadRequest(
            contentId: contentId, preferredFileId: nil, preferredAudioTrackIndex: nil,
            preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: false
        )
        request.cardPosition = 720
        return request
    }

    func testThePresentationKeepsTheCardsPositionApart() throws {
        let router = AppRouter()
        #if os(tvOS)
        let item = try JSONDecoder().decode(SectionItem.self, from: Data(
            #"{"contentId":"movie","type":"movie","title":"Film","positionSeconds":720,"durationSeconds":6000}"#.utf8
        ))
        let section = ResolvedSection(id: "continue", sectionType: "continue_watching", title: "Continue Watching",
                                      featured: nil, itemLimit: nil, totalCount: nil, isCustom: nil,
                                      customized: nil, items: [item])
        SectionRow.play(item, in: section, router: router) { XCTFail("a film never opens its page") }
        #else
        router.presentPlayer(contentId: "movie", cardPosition: 720)
        #endif
        let presentation = try XCTUnwrap(router.presentedPlayer)
        XCTAssertNil(presentation.resumePosition)
        XCTAssertEqual(presentation.cardPosition, 720)
        #if os(iOS)
        XCTAssertEqual(presentation.reopened().cardPosition, 720)
        #endif
    }
}
