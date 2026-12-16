import Security
import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Silo's direct path as playback sees it: what goes on the wire, when a
/// start or replan asks for it, and where a direct plan's URLs lead.
///
/// The first group proves the rule everything else rests on: a request that
/// doesn't ask for the direct path is byte-for-byte what it was before the
/// feature existed.
final class SiloDirectRequestTests: XCTestCase {
    // MARK: - Byte-identical when not asked

    /// The start request's fields as they were before `media_transport`.
    private struct StartRequestBeforeDirect: Encodable {
        let protocolVersion: Int
        let clientFeatures: [String]
        let fileId: Int
        let profileId: String
        let playbackAttemptId: String
        let qualityPreference: String
        let subtitleFidelityPreference: String
        let progressPersistence: String?
        let startPosition: Double?
        let audioTrackId: String?
        let audioTrackIndex: Int?
        let subtitleTrackId: String?
        let subtitleTrackIndex: Int?
        let metered: Bool
        let bandwidthEstimateKbps: Int?
        let bandwidthCapKbps: Int?
        let clientCapabilities: PlaybackV3CodecCapabilities
        let clientPlaybackContext: PlaybackV3ClientContext
    }

    /// The replan request's fields as they were before `media_transport`.
    private struct ReplanRequestBeforeDirect: Encodable {
        let protocolVersion: Int
        let clientFeatures: [String]
        let operation: String
        let playbackAttemptId: String
        let replanRequestId: String
        let failedPlanId: String
        let planAttemptId: String
        let planAttemptKey: String
        let attemptedPlanKeys: [String]
        let attemptCount: Int
        let qualityPreference: String
        let positionSeconds: Double
        let metered: Bool
        let bandwidthEstimateKbps: Int?
        let bandwidthCapKbps: Int?
        let selectedTracks: PlaybackV3SelectedTracks
        let failure: PlaybackV3Failure?
        let localMutations: [String]
        let clientCapabilities: PlaybackV3CodecCapabilities
        let clientPlaybackContext: PlaybackV3ClientContext
    }

    private var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private func startRequest(mediaTransport: String?) -> PlaybackV3StartRequest {
        let snapshot = ApplePlaybackV3Capabilities.snapshot()
        return PlaybackV3StartRequest(
            protocolVersion: 3,
            clientFeatures: ApplePlaybackV3Capabilities.startFeatures(authorizedMediaOrigins: false),
            fileId: 42,
            profileId: "profile-a",
            playbackAttemptId: "apple:11111111-1111-4111-8111-111111111111",
            qualityPreference: "auto",
            subtitleFidelityPreference: "preserve",
            progressPersistence: nil,
            startPosition: 12.5,
            audioTrackId: "file:42:audio:0",
            audioTrackIndex: 0,
            subtitleTrackId: nil,
            subtitleTrackIndex: nil,
            metered: false,
            bandwidthEstimateKbps: nil,
            bandwidthCapKbps: 8_000,
            clientCapabilities: snapshot.capabilities,
            clientPlaybackContext: snapshot.context,
            mediaTransport: mediaTransport
        )
    }

    private func startRequestBeforeDirect() -> StartRequestBeforeDirect {
        let request = startRequest(mediaTransport: nil)
        return StartRequestBeforeDirect(
            protocolVersion: request.protocolVersion, clientFeatures: request.clientFeatures, fileId: request.fileId,
            profileId: request.profileId, playbackAttemptId: request.playbackAttemptId,
            qualityPreference: request.qualityPreference,
            subtitleFidelityPreference: request.subtitleFidelityPreference,
            progressPersistence: request.progressPersistence, startPosition: request.startPosition,
            audioTrackId: request.audioTrackId, audioTrackIndex: request.audioTrackIndex,
            subtitleTrackId: request.subtitleTrackId, subtitleTrackIndex: request.subtitleTrackIndex,
            metered: request.metered, bandwidthEstimateKbps: request.bandwidthEstimateKbps,
            bandwidthCapKbps: request.bandwidthCapKbps, clientCapabilities: request.clientCapabilities,
            clientPlaybackContext: request.clientPlaybackContext)
    }

    private func replanRequest(mediaTransport: String?) -> PlaybackV3ReplanRequest {
        let snapshot = ApplePlaybackV3Capabilities.snapshot()
        return PlaybackV3ReplanRequest(
            protocolVersion: 3,
            clientFeatures: ApplePlaybackV3Capabilities.startFeatures(authorizedMediaOrigins: false),
            operation: PlaybackProtocolV3.ReplanOperation.failureRecovery,
            playbackAttemptId: "apple:11111111-1111-4111-8111-111111111111",
            replanRequestId: "apple-replan:22222222-2222-4222-8222-222222222222",
            failedPlanId: "plan-1",
            planAttemptId: "attempt-1",
            planAttemptKey: "key-1",
            attemptedPlanKeys: ["key-0"],
            attemptCount: 2,
            qualityPreference: "auto",
            positionSeconds: 90,
            metered: false,
            bandwidthEstimateKbps: nil,
            bandwidthCapKbps: nil,
            selectedTracks: PlaybackV3SelectedTracks(
                audio: PlaybackV3TrackIdentity(id: "file:42:audio:0", index: 0), subtitle: nil),
            failure: PlaybackV3Failure(classification: "network_degraded", message: "stalled", decoderName: nil),
            localMutations: [],
            clientCapabilities: snapshot.capabilities,
            clientPlaybackContext: snapshot.context,
            mediaTransport: mediaTransport
        )
    }

    private func replanRequestBeforeDirect() -> ReplanRequestBeforeDirect {
        let request = replanRequest(mediaTransport: nil)
        return ReplanRequestBeforeDirect(
            protocolVersion: request.protocolVersion, clientFeatures: request.clientFeatures,
            operation: request.operation, playbackAttemptId: request.playbackAttemptId,
            replanRequestId: request.replanRequestId, failedPlanId: request.failedPlanId,
            planAttemptId: request.planAttemptId, planAttemptKey: request.planAttemptKey,
            attemptedPlanKeys: request.attemptedPlanKeys, attemptCount: request.attemptCount,
            qualityPreference: request.qualityPreference, positionSeconds: request.positionSeconds,
            metered: request.metered, bandwidthEstimateKbps: request.bandwidthEstimateKbps,
            bandwidthCapKbps: request.bandwidthCapKbps, selectedTracks: request.selectedTracks,
            failure: request.failure, localMutations: request.localMutations,
            clientCapabilities: request.clientCapabilities, clientPlaybackContext: request.clientPlaybackContext)
    }

    func testStartAndReplanBodiesAreUnchangedWithoutTheDirectPath() throws {
        XCTAssertEqual(try encoder.encode(startRequest(mediaTransport: nil)),
                       try encoder.encode(startRequestBeforeDirect()))
        XCTAssertEqual(try encoder.encode(replanRequest(mediaTransport: nil)),
                       try encoder.encode(replanRequestBeforeDirect()))

        // The models built without naming the field at all, as every other
        // caller and test does, are the same value.
        let snapshot = ApplePlaybackV3Capabilities.snapshot()
        let unnamed = PlaybackV3StartRequest(
            protocolVersion: 3, clientFeatures: ApplePlaybackV3Capabilities.startFeatures(authorizedMediaOrigins: false),
            fileId: 42, profileId: "profile-a", playbackAttemptId: "apple:11111111-1111-4111-8111-111111111111",
            qualityPreference: "auto", subtitleFidelityPreference: "preserve", progressPersistence: nil,
            startPosition: 12.5, audioTrackId: "file:42:audio:0", audioTrackIndex: 0, subtitleTrackId: nil,
            subtitleTrackIndex: nil, metered: false, bandwidthEstimateKbps: nil, bandwidthCapKbps: 8_000,
            clientCapabilities: snapshot.capabilities, clientPlaybackContext: snapshot.context)
        XCTAssertEqual(try encoder.encode(unnamed), try encoder.encode(startRequestBeforeDirect()))
    }

    func testOnlyDirectIsEverWritten() throws {
        XCTAssertNil(PlaybackSessionBridge.requestedMediaTransport(direct: false))
        XCTAssertEqual(PlaybackSessionBridge.requestedMediaTransport(direct: true), "direct")

        func keys(_ value: some Encodable) throws -> Set<String> {
            Set(try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(value)) as? [String: Any]).keys)
        }
        XCTAssertFalse(try keys(startRequest(mediaTransport: nil)).contains("media_transport"))
        XCTAssertFalse(try keys(replanRequest(mediaTransport: nil)).contains("media_transport"))
        let direct = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoder.encode(startRequest(mediaTransport: "direct"))) as? [String: Any])
        XCTAssertEqual(direct["media_transport"] as? String, "direct")
        XCTAssertEqual(try keys(startRequest(mediaTransport: "direct")).subtracting(["media_transport"]),
                       try keys(startRequestBeforeDirect()))
    }

    // MARK: - On the wire

    /// A start and a failure replan sent through the real client to a v2
    /// stub: without the direct path the bodies carry no `media_transport`
    /// and equal the bodies the pre-change models produce, and nothing goes
    /// to a direct-connection endpoint.
    func testWireBodiesCarryNoTransportAndNoDirectEndpointIsCalled() async throws {
        let http = await makeClient()
        SiloDirectWireStub.configure { request in
            switch request.url!.path {
            case "/api/v2/system/info": return (200, [:], #"{"api_major":2}"#)
            case "/api/v2/playback/capabilities": return (200, [:], #"{"installation_id":"installation-a"}"#)
            default: return (200, [:], "{}")
            }
        }
        let api = VividAPI(http: http)

        // The decision bodies are empty, so decoding fails after the request
        // has gone out, which is all this test reads.
        _ = try? await api.startPlaybackV3(request: startRequest(mediaTransport: nil))
        let _: PlaybackV3DecisionResponse? = try? await http.post(
            "/api/v1/playback/start", body: startRequestBeforeDirect(), timeout: .extended)
        _ = try? await api.replanPlaybackV3(sessionId: "session-a", request: replanRequest(mediaTransport: nil))
        let _: PlaybackV3DecisionResponse? = try? await http.post(
            "/api/v1/playback/session-a/replan", body: replanRequestBeforeDirect(), timeout: .extended)

        let sent = SiloDirectWireStub.requests()
        let posts = sent.filter { $0.request.httpMethod == "POST" }
        XCTAssertEqual(posts.count, 4, "\(sent.map { $0.request.url!.path })")
        for post in posts {
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: post.body) as? [String: Any])
            XCTAssertNil(body["media_transport"])
            XCTAssertEqual(body["installation_id"] as? String, "installation-a")
        }
        XCTAssertEqual(posts[0].request.url, posts[1].request.url)
        XCTAssertEqual(try jsonObject(posts[0].body), try jsonObject(posts[1].body))
        XCTAssertEqual(posts[2].request.url, posts[3].request.url)
        XCTAssertEqual(try jsonObject(posts[2].body), try jsonObject(posts[3].body))
        XCTAssertEqual(posts[0].request.allHTTPHeaderFields?.keys.sorted(),
                       posts[1].request.allHTTPHeaderFields?.keys.sorted())

        let paths = sent.map { $0.request.url!.path }
        XCTAssertFalse(paths.contains { $0.contains("direct-connections") }, "\(paths)")
    }

    func testWireBodyCarriesDirectOnlyWhenAsked() async throws {
        let http = await makeClient()
        SiloDirectWireStub.configure { request in
            switch request.url!.path {
            case "/api/v2/system/info": return (200, [:], #"{"api_major":2}"#)
            case "/api/v2/playback/capabilities": return (200, [:], #"{"installation_id":"installation-a"}"#)
            default: return (200, [:], "{}")
            }
        }
        _ = try? await VividAPI(http: http).startPlaybackV3(request: startRequest(mediaTransport: "direct"))
        let post = try XCTUnwrap(SiloDirectWireStub.requests().first { $0.request.httpMethod == "POST" })
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: post.body) as? [String: Any])
        XCTAssertEqual(body["media_transport"] as? String, "direct")
    }

    /// The exchange the direct connection uses is pinned to one account and
    /// profile: for any other, nothing is sent.
    func testPinnedExchangeIsNotSentForAnotherProfile() async throws {
        let http = await makeClient()
        SiloDirectWireStub.configure { request in
            request.url!.path == "/api/v2/system/info" ? (200, [:], #"{"api_major":2}"#) : (204, ["Retry-After": "5"], "")
        }
        let tokens = try XCTUnwrap(lastTokenStore)
        let identity = await tokens.refreshAccountIdentity()
        let account = try XCTUnwrap(identity)

        let answer = try await http.optionalSiloV2Exchange(
            method: "DELETE", path: SiloDirectEnvironment.enrollmentPath, expected: (account, "profile-a"))
        XCTAssertEqual(answer?.statusCode, 204)
        XCTAssertEqual(answer?.header("retry-after"), "5")
        let withdrawal = try XCTUnwrap(SiloDirectWireStub.requests().last?.request)
        XCTAssertEqual(withdrawal.url?.path, "/api/v2/direct-connections/enrollment")
        XCTAssertNotNil(withdrawal.value(forHTTPHeaderField: "X-Silo-Device-Id"))
        XCTAssertEqual(withdrawal.value(forHTTPHeaderField: "X-Profile-Id"), "profile-a")

        let before = SiloDirectWireStub.requests().count
        do {
            _ = try await http.optionalSiloV2Exchange(
                method: "POST", path: SiloDirectEnvironment.enrollmentPath, body: Data("{}".utf8),
                expected: (account, "profile-b"))
            XCTFail("A request for another profile must not be sent")
        } catch HTTPError.requestIdentityChanged {
        }
        let other = RefreshAccountIdentity(
            serverId: account.serverId, serverURL: account.serverURL, credentialGenerationID: UUID())
        do {
            _ = try await http.optionalSiloV2Exchange(
                method: "POST", path: SiloDirectEnvironment.enrollmentPath, body: Data("{}".utf8),
                expected: (other, "profile-a"))
            XCTFail("A request for another sign-in must not be sent")
        } catch HTTPError.requestIdentityChanged {
        }
        XCTAssertEqual(SiloDirectWireStub.requests().count, before)
    }

    // MARK: - Who may ask

    func testOnlyThePlayersBridgeOnSiloMayAsk() {
        // The embedded-subtitle probe and every other side bridge is built
        // without the permission.
        XCTAssertFalse(PlaybackSessionBridge().allowsDirectTransport)
        XCTAssertTrue(PlaybackSessionBridge(allowsDirectTransport: true).allowsDirectTransport)

        func may(_ bridge: Bool, airPlay: Bool, _ provider: MediaServerProvider) -> Bool {
            PlaybackSessionBridge.mayAskForDirectPath(bridgeAllows: bridge, isAirPlayReceiver: airPlay, provider: provider)
        }
        XCTAssertTrue(may(true, airPlay: false, .silo))
        XCTAssertFalse(may(false, airPlay: false, .silo), "the subtitle probe bridge")
        XCTAssertFalse(may(true, airPlay: true, .silo), "an AirPlay receiver attempt")
        XCTAssertFalse(may(true, airPlay: false, .emby))
        XCTAssertFalse(may(true, airPlay: false, .jellyfin))
    }

    // MARK: - What a plan and a replan do

    func testAPlanIsDirectOnlyWhenAskedAndAnswered() throws {
        let gateway = SiloDirectGateway(baseURL: "http://127.0.0.1:49152/0123456789abcdef0123456789abcdef", generation: 1)
        func plan(transport: String?, native: Int? = 2, url: String = "/api/v2/stream/session-a") throws -> PlaybackV3Plan {
            try Self.plan(transport: transport, nativeApiMajor: native, streamURL: url)
        }
        typealias Use = PlaybackSessionBridge.DirectUse
        func use(asked: SiloDirectGateway?, _ plan: PlaybackV3Plan, current: Use = .notAsked) -> Use {
            PlaybackSessionBridge.directUse(asked: asked, plan: plan, current: current)
        }

        XCTAssertEqual(use(asked: gateway, try plan(transport: "direct")), .playing(gateway))
        // Not asked: a server that says direct anyway is played as regular,
        // and the attempt stays as it was.
        XCTAssertEqual(use(asked: nil, try plan(transport: "direct")), .notAsked)
        XCTAssertEqual(use(asked: nil, try plan(transport: "regular")), .notAsked)
        XCTAssertEqual(use(asked: nil, try plan(transport: nil)), .notAsked)
        // Asked and declined, by an old server included: never asked again.
        XCTAssertEqual(use(asked: gateway, try plan(transport: "regular")), .left)
        XCTAssertEqual(use(asked: gateway, try plan(transport: nil)), .left)
        XCTAssertEqual(use(asked: gateway, try plan(transport: "something_new")), .left)
        // Only an API-relative native v2 stream goes through the gateway.
        XCTAssertEqual(use(asked: gateway, try plan(transport: "direct", native: nil)), .left)
        XCTAssertEqual(use(asked: gateway, try plan(transport: "direct", url: "https://proxy.example.com/stream/v3/session-a")), .left)
        // Once a title has left, it stays left.
        XCTAssertEqual(use(asked: nil, try plan(transport: "regular"), current: .playing(gateway)), .left)
        XCTAssertEqual(use(asked: nil, try plan(transport: "direct"), current: .left), .left)
    }

    func testATitleOnTheRegularPathKeepsItThroughReplansToOtherFiles() {
        func files(_ current: Set<Int>, leaving: Bool = false, requested: Int?, playing: Int, next: Int? = nil) -> Set<Int> {
            PlaybackSessionBridge.regularOnlyFiles(current, leaving: leaving, requested: requested, playing: playing, next: next)
        }
        // Leaving: the file asked for (A) and the one Silo chose (B).
        let left = files([], leaving: true, requested: 1, playing: 2)
        XCTAssertEqual(left, [1, 2])
        // A regular replan to file C for the same viewing adds C, so a
        // renewal of C stays regular.
        let replanned = files(left, requested: 1, playing: 2, next: 3)
        XCTAssertEqual(replanned, [1, 2, 3])
        // And so on through a later replan from C to D.
        XCTAssertEqual(files(replanned, requested: 1, playing: 3, next: 4), [1, 2, 3, 4])
        // A replacement start that asks for regular-only B and is given C
        // adds C, so the renewal after it stays regular too.
        XCTAssertEqual(files([1, 2], requested: 2, playing: 3), [1, 2, 3])
        // Known only by the playing file (no requested file recorded).
        XCTAssertEqual(files([2], requested: nil, playing: 2, next: 3), [2, 3])
        // A title that never left the direct path adds nothing on a replan.
        XCTAssertEqual(files([], requested: 5, playing: 5, next: 6), [])
        XCTAssertEqual(files([1, 2], requested: 5, playing: 6, next: 7), [1, 2])
    }

    func testIntentsAndSeeksKeepTheDirectPathWhileItsGatewayIsUsable() {
        typealias Operation = PlaybackProtocolV3.ReplanOperation
        func decide(direct: Bool, _ operation: String, classification: String = "playback_error",
                    usable: Bool = true) -> PlaybackSessionBridge.DirectReplanDecision {
            PlaybackSessionBridge.directReplanDecision(
                currentPlanIsDirect: direct, operation: operation, classification: classification, gatewayIsUsable: usable)
        }
        // A regular plan never moves to the direct path.
        for operation in [Operation.failureRecovery, Operation.trackChange, Operation.qualityChange,
                          Operation.outputChange, Operation.seekReanchor] {
            XCTAssertEqual(decide(direct: false, operation), .regular, operation)
        }
        for operation in [Operation.trackChange, Operation.qualityChange, Operation.outputChange] {
            XCTAssertEqual(decide(direct: true, operation), .keep, operation)
            XCTAssertEqual(decide(direct: true, operation, usable: false), .dropForIntent, operation)
        }
        // An output change an older server takes as failure recovery is
        // still an intent.
        XCTAssertEqual(decide(direct: true, Operation.failureRecovery, classification: "output_route_changed"), .keep)
        XCTAssertEqual(decide(direct: true, Operation.seekReanchor), .keep)
        XCTAssertEqual(decide(direct: true, Operation.seekReanchor, usable: false), .leaveInsteadOfReanchor)

        XCTAssertTrue(PlaybackSessionBridge.DirectReplanDecision.keep.asksForDirect)
        XCTAssertTrue(PlaybackSessionBridge.DirectReplanDecision.keepAfterFailure.asksForDirect)
        XCTAssertFalse(PlaybackSessionBridge.DirectReplanDecision.keepAfterFailure.leavesDirect)
        XCTAssertTrue(PlaybackSessionBridge.DirectReplanDecision.leave(countsAgainstPath: false).leavesDirect)
        XCTAssertFalse(PlaybackSessionBridge.DirectReplanDecision.leave(countsAgainstPath: true).asksForDirect)
        XCTAssertTrue(PlaybackSessionBridge.DirectReplanDecision.leaveInsteadOfReanchor.leavesDirect)
        XCTAssertFalse(PlaybackSessionBridge.DirectReplanDecision.dropForIntent.leavesDirect)
    }

    func testFailuresAreToldApart() {
        typealias Bridge = PlaybackSessionBridge
        // The media or the device: another path wouldn't change it.
        for classification in ["decoder_error", "unsupported_stream", "subtitle_embedded_failed", "authentication",
                               PlaybackErrorKind.dolbyVisionRequiresHardware.rawValue,
                               PlaybackErrorKind.demuxedAudioLiveUnsupported.rawValue,
                               PlaybackErrorKind.audioBridgeProducedNoOutput.rawValue,
                               PlaybackErrorKind.audioTrackSwitchFailed.rawValue,
                               PlaybackErrorKind.audioSessionUnavailable.rawValue,
                               PlaybackErrorKind.sourceRateLimited.rawValue] {
            XCTAssertEqual(Bridge.directFailureClass(classification: classification, message: "x"), .media, classification)
        }
        // The transport: refused or dropped, ended early, or stalled.
        for classification in [PlaybackErrorKind.sourceRefused.rawValue, PlaybackErrorKind.vodSourceFailed.rawValue,
                               "network_degraded", "source_unavailable", Bridge.directStallClassification,
                               Bridge.directPathUnavailableClassification] {
            XCTAssertEqual(Bridge.directFailureClass(classification: classification, message: "x"), .transport, classification)
        }
        XCTAssertEqual(Bridge.directFailureClass(
            classification: PlaybackErrorKind.softwarePipelineFailed.rawValue,
            message: "The media stream ended before playback started."), .transport)
        // Lucid's generic failure, and anything nobody named, could be either.
        for classification in [PlaybackErrorKind.softwarePipelineFailed.rawValue, "playback_error",
                               PlaybackErrorKind.nativeItemFailed.rawValue,
                               PlaybackErrorKind.noPlayableTrackWithinBudget.rawValue, "something_new"] {
            XCTAssertEqual(Bridge.directFailureClass(classification: classification, message: "Lucid playback failed (-13)."),
                           .unknown, classification)
        }
    }

    @MainActor
    func testAnEarlyEndIsNamedAsATransportFailure() {
        XCTAssertTrue(PlaybackSessionBridge.directTransportFailureMessages.contains(PlayerViewModel.prematureSourceEndMessage))
        XCTAssertEqual(PlaybackSessionBridge.directFailureClass(
            classification: "playback_error", message: PlayerViewModel.prematureSourceEndMessage), .transport)
    }

    /// A failure on a direct plan: only the path's own failures leave the
    /// path and count against it.
    func testOnlyPathFailuresLeaveTheDirectPathAndCount() {
        typealias Bridge = PlaybackSessionBridge
        func decide(_ failureClass: Bridge.DirectFailureClass, evidence: SiloDirectPathEvidence? = nil,
                    usable: Bool = true, unproven: Int = 0) -> Bridge.DirectReplanDecision {
            Bridge.directReplanDecision(
                currentPlanIsDirect: true, operation: PlaybackProtocolV3.ReplanOperation.failureRecovery,
                classification: "anything", gatewayIsUsable: usable, failureClass: failureClass,
                evidence: evidence, unprovenFailures: unproven)
        }
        // A decoder, audio or subtitle failure takes today's ladder, still
        // asking for the direct path: the engine isn't stopped and nothing
        // counts. Silo then treats it as a recipe failure and moves on,
        // rather than handing the same failing plan back.
        XCTAssertEqual(decide(.media), .keepAfterFailure)
        XCTAssertEqual(decide(.media, unproven: 5), .keepAfterFailure)
        // With no usable gateway it can't ask, so it leaves, uncounted.
        XCTAssertEqual(decide(.media, usable: false), .leave(countsAgainstPath: false))

        // A transport failure leaves and counts, whatever the engine says.
        XCTAssertEqual(decide(.transport), .leave(countsAgainstPath: true))
        XCTAssertEqual(decide(.transport, usable: false), .leave(countsAgainstPath: true))

        // One that could be either goes by the engine.
        XCTAssertEqual(decide(.unknown, evidence: .healthy), .keepAfterFailure)
        XCTAssertEqual(decide(.unknown, evidence: .pathDown), .leave(countsAgainstPath: true))
        XCTAssertEqual(decide(.unknown, evidence: .transportFailed), .leave(countsAgainstPath: true))
        XCTAssertEqual(decide(.unknown, evidence: .gone), .leave(countsAgainstPath: false))
        // A second in a row on a path that looks healthy leaves, so a path
        // that isn't what it looks can't burn the ladder. The engine still
        // calls the path healthy, so it isn't stopped and nothing counts.
        XCTAssertEqual(decide(.unknown, evidence: .healthy, unproven: 1), .leave(countsAgainstPath: false))
        // Healthy, but the path isn't confirmed right now: it can't ask.
        XCTAssertEqual(decide(.unknown, evidence: .healthy, usable: false), .leave(countsAgainstPath: false))
        // No path, or a new transport failure, counts however many came before.
        XCTAssertEqual(decide(.unknown, evidence: .pathDown, unproven: 1), .leave(countsAgainstPath: true))
        XCTAssertEqual(decide(.unknown, evidence: .transportFailed, unproven: 1), .leave(countsAgainstPath: true))
        XCTAssertEqual(decide(.unknown, evidence: nil), .leave(countsAgainstPath: true))

        XCTAssertTrue(Bridge.isFailureReplan(operation: PlaybackProtocolV3.ReplanOperation.failureRecovery, classification: "decoder_error"))
        XCTAssertFalse(Bridge.isFailureReplan(operation: PlaybackProtocolV3.ReplanOperation.failureRecovery, classification: "output_route_changed"))
        XCTAssertFalse(Bridge.isFailureReplan(operation: PlaybackProtocolV3.ReplanOperation.trackChange, classification: "audio_track_changed"))
    }

    /// A start that is taking a while is given up on only when the engine
    /// has lost its path, never on time alone.
    func testASlowStartIsNotADeadPath() {
        XCTAssertEqual(PlayerViewModel.directStartVerdict(.healthy), .keepWaiting)
        XCTAssertEqual(PlayerViewModel.directStartVerdict(.transportFailed), .keepWaiting)
        // One reading of a path that is down is checked again before the
        // start is ended over it; a second in a row ends it.
        XCTAssertEqual(PlayerViewModel.directStartVerdict(.pathDown, pathWasDown: false), .confirm)
        XCTAssertEqual(PlayerViewModel.directStartVerdict(.pathDown, pathWasDown: true), .giveUp)
        XCTAssertEqual(PlayerViewModel.directStartVerdict(.healthy, pathWasDown: true), .keepWaiting)
        XCTAssertGreaterThan(PlayerViewModel.directStartConfirmSeconds, 3.5, "past the engine's own dead-path limit")
        XCTAssertEqual(PlayerViewModel.directStartVerdict(.gone), .alreadyStopped)
    }

    /// Leaving the direct path is a same-plan retry: the failed key isn't
    /// excluded, no attempt is spent, and an answer with the same plan isn't
    /// a new rung.
    func testLeavingDirectIsNotARecipeFailure() {
        let excluded = PlaybackSessionBridge.excludedPlanKeys(
            tried: ["key-0", "key-1"], current: "key-1", isSeekReanchor: false, restartsLadder: false,
            retriesOnAPIOrigin: true)
        XCTAssertEqual(excluded, ["key-0"])

        let same = PlaybackSessionBridge.ladderAfterReplan(
            excluded: excluded, failedKey: "key-1", nextKey: "key-1", attemptCount: 2,
            restartsLadder: false, retriesOnAPIOrigin: true)
        XCTAssertEqual(same.attemptCount, 2)
        XCTAssertEqual(Set(same.tried), ["key-0", "key-1"])

        // An ordinary failure of the same plan afterwards does exclude it
        // and does cost an attempt.
        let ordinary = PlaybackSessionBridge.excludedPlanKeys(
            tried: same.tried, current: "key-1", isSeekReanchor: false, restartsLadder: false,
            retriesOnAPIOrigin: false)
        XCTAssertEqual(ordinary, ["key-0", "key-1"])
        let next = PlaybackSessionBridge.ladderAfterReplan(
            excluded: ordinary, failedKey: "key-1", nextKey: "key-2", attemptCount: same.attemptCount,
            restartsLadder: false, retriesOnAPIOrigin: false)
        XCTAssertEqual(next.attemptCount, 3)
    }

    func testFailureReasons() {
        XCTAssertEqual(PlaybackSessionBridge.directFailureReason(classification: "network_degraded"), .playbackFailed)
        XCTAssertEqual(PlaybackSessionBridge.directFailureReason(
            classification: PlaybackSessionBridge.directStallClassification), .stalled)
        XCTAssertEqual(PlaybackSessionBridge.directFailureReason(
            classification: PlaybackSessionBridge.directPathUnavailableClassification), .engineStopped)
    }

    // MARK: - Diagnostics

    /// The replan breadcrumb's direct-path fields are fixed tokens, present
    /// only for a plan on the direct path.
    func testReplanDiagnosticsNameTheDirectDecision() {
        typealias Bridge = PlaybackSessionBridge
        let decisions: [(Bridge.DirectReplanDecision, String)] = [
            (.regular, "regular"), (.keep, "keep"), (.keepAfterFailure, "keep_after_failure"),
            (.leave(countsAgainstPath: true), "leave_counted"), (.leave(countsAgainstPath: false), "leave_uncounted"),
            (.leaveInsteadOfReanchor, "leave_instead_of_reanchor"), (.dropForIntent, "drop_for_intent"),
        ]
        for (decision, token) in decisions { XCTAssertEqual(decision.diagnosticsToken, token) }
        XCTAssertEqual(Set(decisions.map(\.1)).count, decisions.count)
        XCTAssertEqual([Bridge.DirectFailureClass.media, .transport, .unknown].map(\.diagnosticsToken),
                       ["media", "transport", "unknown"])
        XCTAssertEqual([SiloDirectPathEvidence.gone, .pathDown, .transportFailed, .healthy].map(\.diagnosticsToken),
                       ["gone", "path_down", "transport_failed", "healthy"])

        // A regular plan's breadcrumb gains nothing.
        XCTAssertEqual(Bridge.directReplanDiagnostics(decision: .regular, failureClass: .unknown, evidence: .healthy), [:])
        // A failure says what it was classed as and what the engine said.
        XCTAssertEqual(
            Bridge.directReplanDiagnostics(decision: .keepAfterFailure, failureClass: .unknown, evidence: .healthy),
            ["direct_decision": "keep_after_failure", "direct_failure_class": "unknown", "direct_evidence": "healthy"])
        // The engine is only asked about a failure nothing classifies.
        XCTAssertEqual(
            Bridge.directReplanDiagnostics(decision: .leave(countsAgainstPath: true), failureClass: .transport, evidence: nil),
            ["direct_decision": "leave_counted", "direct_failure_class": "transport", "direct_evidence": "none"])
        // An intent or a seek has no failure to class.
        XCTAssertEqual(Bridge.directReplanDiagnostics(decision: .keep, failureClass: nil, evidence: nil),
                       ["direct_decision": "keep"])
    }

    /// Only the adapter's exact end-of-file failure message gives a code, so
    /// no other text can reach diagnostics through it.
    func testEngineFailureCodeIsReadOnlyFromTheExactMessage() {
        let code = PlaybackSessionBridge.engineFailureCode(fromMessage:)
        XCTAssertEqual(code("Lucid playback failed (-13)."), -13)
        XCTAssertEqual(code("Lucid playback failed (0)."), 0)
        XCTAssertEqual(code("Lucid playback failed (7)."), 7)

        for message in [
            "", "Lucid could not initialise.", "The media stream ended before playback started.",
            "Lucid playback failed ().", "Lucid playback failed (-).", "Lucid playback failed (+13).",
            "Lucid playback failed (--13).", "Lucid playback failed (1 3).", "Lucid playback failed (1.5).",
            "Lucid playback failed (-13)", "Lucid playback failed (-13). ", " Lucid playback failed (-13).",
            "lucid playback failed (-13).", "Lucid playback failed (-13).\n", "Lucid playback failed (12345678901).",
            "Lucid playback failed (https://example.invalid/api/v2/stream?token=abc).",
            "Lucid playback failed (-13). https://example.invalid/api/v2/stream?token=abc",
            "https://example.invalid/stream Lucid playback failed (-13).",
            "Lucid playback failed (-13) for https://example.invalid/stream (2).",
        ] {
            XCTAssertNil(code(message), message)
        }
    }

    /// The new fields are registered for playback lines, or they would be
    /// dropped from the line.
    func testReplanDiagnosticsFieldsAreRegistered() {
        let playback = DiagnosticsAttributeRegistry.keys[.playback]
        for key in ["direct_decision", "direct_failure_class", "direct_evidence"] {
            XCTAssertEqual(playback?[key].map { $0.accepts(.string("x")) }, true, key)
        }
        XCTAssertEqual(playback?["failure_code"].map { $0.accepts(.int(-13)) }, true)
    }

    // MARK: - URLs through the gateway

    @MainActor
    func testDirectPlanURLsResolveUnderTheGateway() throws {
        let gateway = SiloDirectGateway(baseURL: "http://127.0.0.1:49152/0123456789abcdef0123456789abcdef", generation: 7)
        let headers = ["X-Profile-Id": "profile-a", "X-Profile-Token": "profile-proof"]
        func direct(_ raw: String, isLive: Bool = true, native: Int? = 2) -> StreamRequest? {
            PlayerViewModel.directStreamRequest(
                rawURL: raw, gateway: gateway, isLive: isLive, headers: headers,
                accessToken: "bearer-value", nativeApiMajor: native)
        }

        // The saved address `https://example.com/silo` never appears: the
        // plan's URL is relative, so the prefix is gone and the secret stays.
        let stream = try XCTUnwrap(direct("/api/v2/stream/session-a?seek=12.5"))
        XCTAssertEqual(stream.url.absoluteString,
                       "http://127.0.0.1:49152/0123456789abcdef0123456789abcdef/api/v2/stream/session-a?seek=12.5")
        XCTAssertEqual(stream.serverUrl, gateway.baseURL)
        XCTAssertEqual(stream.headers["Authorization"], "Bearer bearer-value")
        XCTAssertEqual(stream.headers["X-Profile-Id"], "profile-a")
        XCTAssertNil(stream.apiOriginHeaders)

        let playlist = try XCTUnwrap(direct("/api/v2/playback/transcode/session-a/master.m3u8"))
        XCTAssertEqual(playlist.url.absoluteString,
                       "http://127.0.0.1:49152/0123456789abcdef0123456789abcdef/api/v2/playback/transcode/session-a/master.m3u8")

        // Subtitle files and font bundles resolve against the request's
        // server URL, as the player does, and so go through the gateway too.
        for path in ["/api/v2/stream/session-a/subtitles/3.vtt?embedded_stream_index=4",
                     "/api/v2/stream/session-a/subtitles/3/fonts"] {
            let resolved = try XCTUnwrap(StreamRequest.resolve(
                rawURL: path, serverURL: stream.serverUrl, additionalHeaders: [:], accessToken: nil,
                requiresHeaderAuthenticatedMedia: true, nativeApiMajor: 2)?.url)
            XCTAssertEqual(resolved.absoluteString, gateway.baseURL + path)
            XCTAssertEqual(
                VividLoadSpec.subtitleRequestHeaders(
                    stream.headers, resourceURL: resolved,
                    trustedOriginURLs: [try XCTUnwrap(URL(string: stream.serverUrl))])["Authorization"],
                "Bearer bearer-value")
        }

        // Never through the gateway: a proxy's absolute URL, a path outside
        // the media routes, a plan that isn't native v2, or a gateway that
        // has stopped.
        XCTAssertNil(direct("https://proxy.example.com/stream/v3/session-a"))
        XCTAssertNil(direct("http://127.0.0.1:49152/other/api/v2/stream/session-a"))
        XCTAssertNil(direct("/api/v2/profiles"))
        XCTAssertNil(direct("/api/v1/stream/session-a"))
        XCTAssertNil(direct("//evil.example.com/api/v2/stream/session-a"))
        XCTAssertNil(direct("/api/v2/stream/session-a", native: nil))
        XCTAssertNil(direct("/api/v2/stream/session-a", isLive: false))
    }

    /// Without a gateway the request is the one the server address gives,
    /// path prefix and all, exactly as before.
    func testRegularPlanURLsStillResolveAgainstTheSavedAddress() throws {
        let stream = try XCTUnwrap(StreamRequest.resolve(
            rawURL: "/api/v2/stream/session-a", serverURL: "https://example.com/silo",
            additionalHeaders: ["X-Profile-Id": "profile-a"], accessToken: "bearer-value",
            requiresHeaderAuthenticatedMedia: true, nativeApiMajor: 2))
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/silo/api/v2/stream/session-a")
        XCTAssertEqual(stream.serverUrl, "https://example.com/silo")
    }

    @MainActor
    func testDirectLoadIsNotTreatedAsALocalNetworkLoad() throws {
        let plan = try Self.plan(transport: "direct", nativeApiMajor: 2, streamURL: "/api/v2/stream/session-a")
        let loopback = try XCTUnwrap(URL(string: "http://127.0.0.1:49152/0123456789abcdef0123456789abcdef/api/v2/stream/session-a"))
        var spec = try VividLoadSpec(
            validating: plan, sessionID: "session-a", matchContentEnabled: false, sourceURLOverride: loopback,
            panelIsInHDRMode: false)
        XCTAssertFalse(spec.usesDirectTransport, "off unless the player sets it")
        // The same loopback URL is local for a regular load and remote for a
        // direct one, as the keyframe budget reads it.
        XCTAssertTrue(KeyframeStillService.isLocalNetworkLoad(spec))
        spec.usesDirectTransport = true
        XCTAssertFalse(KeyframeStillService.isLocalNetworkLoad(spec))
    }

    // MARK: - Decoding

    func testPlansDecodeTheirTransportAndOlderPlansStillDecode() throws {
        XCTAssertEqual(try Self.plan(transport: "direct", nativeApiMajor: 2, streamURL: "/api/v2/stream/a").mediaTransport, "direct")
        XCTAssertEqual(try Self.plan(transport: "regular", nativeApiMajor: 2, streamURL: "/api/v2/stream/a").mediaTransport, "regular")
        XCTAssertNil(try Self.plan(transport: nil, nativeApiMajor: nil, streamURL: "/stream/a").mediaTransport)
        // An AirPlay receiver's stored plan round-trips the field untouched.
        #if os(iOS)
        let plan = try Self.plan(transport: "regular", nativeApiMajor: 2, streamURL: "/api/v2/stream/a?st=signed")
        XCTAssertEqual(try PlaybackSessionBridge.planWithoutStreamReferences(plan).mediaTransport, "regular")
        #endif
    }

    // MARK: - Helpers

    /// The vendored decision's plan with a transport, API major and stream
    /// URL of the test's choosing.
    static func plan(transport: String?, nativeApiMajor: Int?, streamURL: String) throws -> PlaybackV3Plan {
        let url = try PlaybackV3FixtureTestSupport.fixtureURL(named: "decision_response", bundleClass: SiloDirectRequestTests.self)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var plan = try XCTUnwrap(object["playback_plan"] as? [String: Any])
        var stream = try XCTUnwrap(plan["stream"] as? [String: Any])
        stream["url"] = streamURL
        plan["stream"] = stream
        plan["media_transport"] = transport
        plan["native_api_major"] = nativeApiMajor
        return try PlaybackV3FixtureTestSupport.decoder.decode(
            PlaybackV3Plan.self, from: JSONSerialization.data(withJSONObject: plan))
    }

    private func jsonObject(_ data: Data) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    private var lastTokenStore: TokenStore?

    private func makeClient() async -> HTTPClient {
        let name = "SiloDirectRequestTests." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        let tokens = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                                defaults: SharedDefaults(suite: suite, standard: suite))
        await tokens.switchActiveServer(serverId: "server-a")
        await tokens.setServerUrl("http://silo-direct-test.invalid")
        await tokens.setProfileId("profile-a")
        await tokens.saveTokens(accessToken: "fake", refreshToken: "dummy")
        lastTokenStore = tokens
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SiloDirectWireStub.self]
        let session = URLSession(configuration: config)
        addTeardownBlock {
            session.invalidateAndCancel()
            UserDefaults().removePersistentDomain(forName: name)
            // The tokens went to a Keychain service of this test's own.
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: name,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            ]
            SecItemDelete(query as CFDictionary)
        }
        return HTTPClient(apiDiscovery: SiloAPIDiscovery(), session: session, tokenStore: tokens)
    }
}

/// Answers every request from a closure and keeps what was sent, bodies
/// included (a session hands a protocol the body as a stream).
private final class SiloDirectWireStub: URLProtocol {
    typealias Reply = (Int, [String: String], String)
    private struct State {
        var handler: (@Sendable (URLRequest) throws -> Reply)?
        var recorded: [(request: URLRequest, body: Data)] = []
    }

    private static let state = Mutex(State())

    static func configure(_ body: @escaping @Sendable (URLRequest) throws -> Reply) {
        state.withLock {
            $0.handler = body
            $0.recorded = []
        }
    }

    static func requests() -> [(request: URLRequest, body: Data)] {
        state.withLock { $0.recorded }
    }

    private static func body(of request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = request
        let handler = Self.state.withLock { state -> (@Sendable (URLRequest) throws -> Reply)? in
            state.recorded.append((request, Self.body(of: request)))
            return state.handler
        }
        do {
            guard let handler else { throw URLError(.badServerResponse) }
            let (status, headers, body) = try handler(request)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: nil,
                headerFields: headers.merging(["Content-Type": "application/json"]) { existing, _ in existing })!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
