import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Someone an hour into one cut looks at another. For less than it takes to
/// replace the position they still have their hour, on the same cut.
@MainActor
enum EditionLook {
    static func film(position: Double, lastFile: Int?) throws -> WatchDetail {
        try JSONDecoder().decode(WatchDetail.self, from: Data(#"""
            {"contentId":"film","type":"movie","title":"T","versions":[
              {"fileId":1,"duration":7200,"editionKey":"extended"},{"fileId":2,"duration":7200,"editionKey":"theatrical"}],
             "userData":{"positionSeconds":\#(position),"durationSeconds":7200,"isInProgress":true,
                         "lastFileId":\#(lastFile.map(String.init) ?? "null")}}
            """#.utf8))
    }

    /// Plays `file` for `seconds` from its beginning, reporting twice on the
    /// way, then closes the player. `model`'s bridge already has its session.
    /// `seeksBack` jumps to twenty minutes and back to a hundred seconds first.
    static func at(_ file: Int, for seconds: Int, seeksBack: Bool = false, in model: PlayerViewModel, memory: EditionMemory,
                   detail: WatchDetail) async throws {
        model.editionMemory = memory
        model.seriesProfileID = "one"
        model.downloadedCopies.rememberVersion = { _, _, _ in }
        model.downloadedCopies.hasUnsentPosition = { _ in false }
        model.currentWatchDetail = detail
        let version = try XCTUnwrap(detail.versions.first { $0.fileId == file })
        model.currentSelectedVersion = version
        model.duration = FakeSilo.duration
        model.hasStartedPlayback = false
        model.followEdition(
            of: PreparedPlayback(watchDetail: detail, selectedVersion: version, session: PlaybackSessionResponse(
                sessionId: "live", userId: nil, profileId: nil, mediaFileId: file, playMethod: "DirectPlay", position: 0,
                isPaused: false, streamUrl: "", audioTrackIndex: nil, durationSeconds: FakeSilo.duration,
                subtitleUrls: nil, playbackInfo: nil)),
            request: try XCTUnwrap(model.lastLoadRequest)
        )
        model.hasStartedPlayback = true
        model.currentTime = 0
        for second in 1...seconds {
            model.countCutPlay(until: Double(second))
            model.currentTime = Double(second)
            if second == seconds / 2 || second == seconds { await report(in: model) }
        }
        if seeksBack {
            model.currentTime = 1_200
            model.countCutPlay(until: 1_201)
            model.currentTime = 100
            await report(in: model)
        }
        model.cleanup()
        await model.waitForCleanupCompletion()
    }

    /// The ten-second report, without its timer.
    static func report(in model: PlayerViewModel) async {
        let (position, play) = (model.currentTime, model.editionPlay)
        let result = await model.sessionBridge.reportProgress(position: position, isPaused: false,
                                                              eligible: model.progressIsEligible)
        if result == .success, let play { model.editionMemory.notePlace(position, for: play) }
    }

    /// What a page makes of the server's answer afterwards.
    static func checkTheHour(in memory: EditionMemory, position: Double, lastFile: Int?, _ order: String = "",
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let state = memory.state(of: try film(position: position, lastFile: lastFile))
        XCTAssertEqual(state.positionEdition, "theatrical", order, file: file, line: line)
        XCTAssertTrue(state.holdsPosition(2), order, file: file, line: line)
        XCTAssertFalse(state.holdsPosition(1), order, file: file, line: line)
        XCTAssertEqual(state.opening, "theatrical", order, file: file, line: line)
    }
}

@MainActor
final class EditionHourTests: XCTestCase {
    private let hour = FakeSilo.Saved(file: 2, position: 3_600)

    private func store() throws -> EditionMemory {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return EditionMemory(defaults: defaults) { "one" }
    }

    /// Looks at Extended for `seconds`. The session starts, and Silo names
    /// its file as the last one, before anything is reported.
    private func look(for seconds: Int, seeksBack: Bool = false, memory: EditionMemory) async throws {
        FakeSiloTransport.with { $0.start("live", file: 1, at: 0) }
        let model = try PlayerPolishFixture.make(in: self, position: 0).model
        await model.sessionBridge.playSilo("live", on: try await FakeSiloTransport.api(in: self))
        try await EditionLook.at(1, for: seconds, seeksBack: seeksBack, in: model, memory: memory,
                                 detail: EditionLook.film(position: 3_600, lastFile: 2))
    }

    func testALookAtAnotherCutNeverCostsTheHour() async throws {
        for isV2 in [true, false] {
            for (seconds, seeksBack) in [(5, false), (40, false), (40, true), (300, false)] {
                for fates in FakeSiloTransport.fates(3) {
                    var server = FakeSilo(saved: hour)
                    server.isV2 = isV2
                    server.fates = fates
                    FakeSiloTransport.server = server
                    let memory = try store()
                    try await look(for: seconds, seeksBack: seeksBack, memory: memory)
                    FakeSiloTransport.with { $0.expire() }
                    let order = "v\(isV2 ? 2 : 1), \(seconds) s, \(seeksBack), \(fates), \(FakeSiloTransport.server.writes)"
                    XCTAssertEqual(FakeSiloTransport.server.saved, hour, order)
                    try EditionLook.checkTheHour(in: memory, position: 3_600, lastFile: 1, order)
                }
            }
        }
    }

    /// A server that saves nothing before 10%: Extended's reports are answered
    /// and passed over, then taken.
    func testReportsPassedOverLeaveTheHourWithItsCut() async throws {
        for (seconds, isReplaced) in [(500, false), (900, true)] {
            var server = FakeSilo(saved: hour)
            server.minimum = 0.1
            FakeSiloTransport.server = server
            let memory = try store()
            try await look(for: seconds, memory: memory)
            XCTAssertTrue(FakeSiloTransport.server.writes.contains("progress@\(seconds)"))
            let saved = FakeSiloTransport.server.saved
            if isReplaced {
                XCTAssertEqual(saved, .init(file: 1, position: 900))
                let state = memory.state(of: try EditionLook.film(position: saved.position, lastFile: 1))
                XCTAssertEqual(state.positionEdition, "extended")
            } else {
                XCTAssertEqual(saved, hour)
                try EditionLook.checkTheHour(in: memory, position: saved.position, lastFile: 1)
            }
        }
    }

    #if os(iOS)
    /// Extended is taken to twenty minutes and handed to a receiver before it
    /// may report, then closed.
    func testAHeldCutHandedToAReceiverNeverCostsTheHour() async throws {
        func attempt(_ id: String) -> PlaybackSessionBridge.SiloAttempt {
            .init(playbackAttemptId: "apple:\(id)", planAttemptId: "apple-plan:\(id)", planAttemptKey: "v3:\(id)",
                  triedPlanKeys: [], attemptCount: 1, clientQualityId: "original", qualityIsServerOwned: false,
                  bandwidthCapKbps: nil, snapshot: ApplePlaybackV3Capabilities.snapshot(), serverFeatures: [],
                  negotiatedAuthorizedMediaOrigins: false,
                  plan: PlaybackEndFixtures.plan(sessionId: id, durationSeconds: FakeSilo.duration))
        }
        let stream = AirPlayReceiverStream(url: try XCTUnwrap(URL(string: "https://media.example.test/stream")),
                                           sourceOffset: 0, isTranscode: false, serverSessionId: "receiver",
                                           showsSubtitleRendition: false)
        for isCommitted in [true, false] {
            for fates in FakeSiloTransport.fates(4) {
                var server = FakeSilo(saved: hour)
                server.fates = fates
                // A seek re-anchored the phone's session there first.
                server.start("phone", file: 1, at: 1_200)
                server.start("receiver", file: 1, at: 1_200)
                FakeSiloTransport.server = server
                let bridge = PlaybackSessionBridge()
                let phone = attempt("phone")
                await bridge.playSilo("phone", on: try await FakeSiloTransport.api(in: self), attempt: phone)
                await bridge.prepareSilo(receiver: attempt("receiver"), as: "receiver", replacing: phone,
                                         version: PlayerPolishFixture.version())
                if isCommitted {
                    let result = await bridge.commitAirPlayReceiverSession(stream, position: 1_200, mayReport: false)
                    XCTAssertEqual(result, .committed)
                } else {
                    await bridge.abandonAirPlayReceiverSession(stream)
                }
                _ = await bridge.stopSession(position: 1_210, isPaused: true, eligible: false)
                FakeSiloTransport.with { $0.expire() }
                XCTAssertEqual(FakeSiloTransport.server.saved, hour,
                               "\(isCommitted) \(fates) \(FakeSiloTransport.server.writes)")
            }
        }
    }
    #endif
}

#if os(iOS)
private extension PlaybackSessionBridge {
    func prepareSilo(receiver: SiloAttempt, as id: String, replacing live: SiloAttempt,
                     version: FileVersion) {
        preparedAirPlayReceivers[id] = .silo(
            AcceptedStart(
                attempt: receiver, sessionId: id, version: version,
                session: PlaybackSessionResponse(
                    sessionId: id, userId: nil, profileId: nil, mediaFileId: 1, playMethod: "DirectPlay", position: 1_200,
                    isPaused: false, streamUrl: "", audioTrackIndex: nil, durationSeconds: FakeSilo.duration,
                    subtitleUrls: nil, playbackInfo: nil)),
            replacing: live.stamp)
    }
}
#endif
