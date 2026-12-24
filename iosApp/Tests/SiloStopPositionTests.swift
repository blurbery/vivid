import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A Silo session that may not say where it is ends without moving the
/// title's saved position, whatever is lost on the way: file 2 holds an hour,
/// and the session is of file 1, twenty minutes in.
@MainActor
final class SiloStopPositionTests: XCTestCase {
    private let hour = FakeSilo.Saved(file: 2, position: 3_600)

    /// Runs `body` on a server with one open session, for every order in
    /// which its first requests can fail.
    private func forEveryFailure(of requests: Int, isV2: Bool,
                                 _ body: (PlaybackSessionBridge) async -> Void) async throws {
        for fates in FakeSiloTransport.fates(requests) {
            var server = FakeSilo(saved: hour)
            server.isV2 = isV2
            server.fates = fates
            server.start("session", file: 1, at: 1_200)
            FakeSiloTransport.server = server
            let bridge = PlaybackSessionBridge()
            await bridge.playSilo("session", on: try await FakeSiloTransport.api(in: self))
            await body(bridge)
            let order = "v\(isV2 ? 2 : 1) \(fates) \(FakeSiloTransport.server.writes)"
            XCTAssertEqual(FakeSiloTransport.server.saved, hour, order)
            // A v1 server that heard nothing at all still ends the session
            // where it started. Nothing sent can help there.
            if isV2 {
                FakeSiloTransport.with { $0.expire() }
                XCTAssertEqual(FakeSiloTransport.server.saved, hour, order + " expired")
            }
        }
    }

    func testAHeldSessionEndsWithoutMovingThePosition() async throws {
        for isV2 in [true, false] {
            try await forEveryFailure(of: 3, isV2: isV2) { bridge in
                _ = await bridge.reportProgress(position: 1_210, isPaused: false, eligible: false)
                _ = await bridge.stopSession(position: 1_220, isPaused: true, eligible: false)
            }
        }
    }

    func testARefusedOrAbandonedSessionEndsWithoutMovingThePosition() async throws {
        for isV2 in [true, false] {
            try await forEveryFailure(of: 3, isV2: isV2) { bridge in
                await bridge.retireAbandonedSession("session", reason: "test")
            }
        }
    }

    /// v2 takes the zero with the stop. v1 takes none, so it goes first and
    /// the stop only follows once the server has it.
    func testTheZeroTravelsWithTheStop() async throws {
        for (isV2, fates, writes) in [
            (true, [], ["stop@0"]), (false, [], ["progress@0", "stop"]),
            (false, [.lost], ["progress@0", "progress@0", "stop"]),
            (false, [.lost, .lost], ["progress@0", "progress@0"]),
        ] as [(Bool, [FakeSilo.Fate], [String])] {
            var server = FakeSilo(saved: hour)
            server.isV2 = isV2
            server.fates = fates
            server.start("session", file: 1, at: 1_200)
            FakeSiloTransport.server = server
            let bridge = PlaybackSessionBridge()
            await bridge.playSilo("session", on: try await FakeSiloTransport.api(in: self))
            await bridge.retireAbandonedSession("session", reason: "test")
            XCTAssertEqual(FakeSiloTransport.server.writes, writes)
        }
    }

    /// A session that did report ends where it said.
    func testAReportedPositionStillStands() async throws {
        for isV2 in [true, false] {
            var server = FakeSilo(saved: hour)
            server.isV2 = isV2
            server.start("session", file: 1, at: 0)
            FakeSiloTransport.server = server
            let bridge = PlaybackSessionBridge()
            await bridge.playSilo("session", on: try await FakeSiloTransport.api(in: self))
            _ = await bridge.reportProgress(position: 900, isPaused: false, eligible: true)
            _ = await bridge.stopSession(position: 910, isPaused: true, eligible: true)
            XCTAssertEqual(FakeSiloTransport.server.saved, .init(file: 1, position: 910))
            XCTAssertEqual(FakeSiloTransport.server.writes.last, "stop")
        }
    }

    private enum Rejection: CaseIterable { case otherCut, incompatible, noHeaderMedia, unplayable, repeatedKey }

    /// Silo answers on the live session with another cut's file. Whatever
    /// Vivid turns the answer down for, that session is closed and the
    /// position stays with this cut.
    func testARefusedAnswerOnTheLiveSessionClosesIt() async throws {
        for rejection in Rejection.allCases {
            let closed = try await answer(rejection, file: 1)
            XCTAssertNil(closed, "\(rejection)")
            XCTAssertEqual(FakeSiloTransport.server.open, [], "\(rejection): nothing is left open")
            XCTAssertEqual(FakeSiloTransport.server.writes.last, FakeSiloTransport.server.isV2 ? "stop@0" : "stop")
            XCTAssertEqual(FakeSiloTransport.server.saved, .init(file: 2, position: 3_650), "\(rejection)")
        }
        // The same cut's own file, or a title with one cut, is as before.
        for rejection in Rejection.allCases where rejection != .otherCut {
            let kept = try await answer(rejection, file: 2)
            XCTAssertEqual(kept, "session", "\(rejection)")
            let single = try await answer(rejection, file: 1, editions: ("extended", "extended"))
            XCTAssertEqual(single, "session", "\(rejection)")
        }
    }

    /// The session left after an answer that puts it on `file`.
    private func answer(_ rejection: Rejection, file: Int,
                        editions: (String, String) = ("extended", "theatrical")) async throws -> String? {
        let detail = try JSONDecoder().decode(WatchDetail.self, from: Data(#"""
            {"contentId":"film","type":"movie","title":"T","versions":[
              {"fileId":1,"editionKey":"\#(editions.0)"},{"fileId":2,"editionKey":"\#(editions.1)"}]}
            """#.utf8))
        let plan = PlaybackEndFixtures.plan(sessionId: "session", durationSeconds: FakeSilo.duration)
        let live = try self.plan(["effectiveMediaFileId": 2, "planAttemptKey": "v3:live"], of: plan)
        var changes: [String: Any] = ["effectiveMediaFileId": file]
        if rejection == .repeatedKey { changes["planAttemptKey"] = "v3:live" }
        if rejection == .unplayable {
            changes["delivery"] = PlaybackProtocolV3.PlanDelivery.remuxHLS // on a stream that isn't HLS
        }
        let headers = [PlaybackProtocolV3.headerAuthenticatedMediaFeature]
        let features = [PlaybackProtocolV3.planFeature] + (rejection == .noHeaderMedia ? [] : headers)
        var server = FakeSilo(saved: hour)
        // A v2 server's answers always carry header media.
        server.isV2 = rejection != .noHeaderMedia
        server.start("session", file: 2, at: 3_600)
        server.replan = (try JSONEncoder().encode(PlaybackV3DecisionResponse(
            protocolVersion: PlaybackProtocolV3.version, serverFeatures: features,
            outcome: rejection == .incompatible ? "unknown" : "playable", sessionId: "session",
            playbackPlan: try self.plan(changes, of: plan), terminal: nil)), file)
        FakeSiloTransport.server = server

        let bridge = PlaybackSessionBridge()
        await bridge.playSilo("session", on: try await FakeSiloTransport.api(in: self), attempt: .init(
            playbackAttemptId: "apple:fixture", planAttemptId: "apple-plan:fixture", planAttemptKey: "v3:live",
            triedPlanKeys: ["v3:live"], attemptCount: 1, clientQualityId: "original", qualityIsServerOwned: false,
            bandwidthCapKbps: nil, snapshot: ApplePlaybackV3Capabilities.snapshot(),
            serverFeatures: [PlaybackProtocolV3.planFeature] + headers,
            negotiatedAuthorizedMediaOrigins: false, plan: live, requestedFileId: 2))
        _ = await bridge.reportProgress(position: 3_650, isPaused: false, eligible: true)
        do {
            _ = try await bridge.replanProtocolV3(
                watchDetail: detail, position: 3_655, classification: "decode_error", message: "",
                operation: PlaybackProtocolV3.ReplanOperation.failureRecovery)
            XCTFail("\(rejection) was accepted")
        } catch let failure as PlaybackV3TerminalFailure where rejection == .otherCut {
            XCTAssertEqual(failure.reason, "effective_file_unavailable")
        } catch {}
        return await bridge.sessionId
    }

    private func plan(_ changes: [String: Any], of plan: PlaybackV3Plan) throws -> PlaybackV3Plan {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(plan)) as? [String: Any])
        for (key, value) in changes { json[key] = value }
        return try JSONDecoder().decode(PlaybackV3Plan.self, from: JSONSerialization.data(withJSONObject: json))
    }
}
