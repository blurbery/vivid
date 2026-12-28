import UIKit
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Live leaves no trace: whatever plays on a channel, the server keeps no
/// position and nothing else in Vivid changes. A title that has really been
/// watched is marked as any other. Requests go to a stand-in server.
@MainActor
final class LiveTraceTests: XCTestCase {
    private var session: URLSession?

    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        session?.invalidateAndCancel()
        session = nil
        LiveServerStub.handler = nil
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    // MARK: Fixtures

    /// Everything sent, as "METHOD Path@seconds", or without a position.
    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        var all: [String] { lock.withLock { items } }
        func add(_ item: String) { lock.withLock { items.append(item) } }
        var positions: [String] { all.filter { $0.contains("@") } }
        var marks: [String] { all.filter { $0.contains("PlayedItems") } }
    }

    private func stub() -> Sent {
        let sent = Sent()
        LiveServerStub.handler = { method, path, body in
            let name = path.components(separatedBy: "/Sessions/").last ?? path
            let ticks = (body?["PositionTicks"] as? NSNumber)?.doubleValue
            let failed = body?["Failed"] as? Bool == true ? " failed" : ""
            sent.add("\(method) \(name)" + (ticks.map { "@\(Int($0 / 10_000_000))" } ?? "") + failed)
            return method == "GET" ? (200, Data(#"{"Id":"x","UserData":{"Played":false}}"#.utf8)) : (204, Data())
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LiveServerStub.self]
        session = URLSession(configuration: configuration)
        return sent
    }

    private enum Server: CaseIterable { case emby, jellyfin }

    private func connect(_ model: PlayerViewModel, to server: Server) async throws {
        var request = PlaybackSessionBridge.StartRequest(contentId: "x", startFromBeginning: false)
        request.leavesNoTrace = model.leavesNoTrace
        await model.sessionBridge.beginViewing(request)
        let url = try XCTUnwrap(URL(string: "https://media.example.test"))
        let stream = StreamRequest(url: url, headers: [:], serverUrl: url.absoluteString)
        let item = "11111111111111111111111111111111"
        let response = PlaybackSessionResponse(
            sessionId: "live", userId: nil, profileId: nil, mediaFileId: 1, playMethod: "DirectPlay", position: 0,
            isPaused: false, streamUrl: "", audioTrackIndex: nil, durationSeconds: 3_600, subtitleUrls: nil,
            playbackInfo: nil)
        switch server {
        case .emby:
            await model.sessionBridge.playForLive(EmbyPlayback(
                connection: EmbyConnection(serverURL: url.absoluteString, token: "test-token", userID: "user-1",
                                           identity: nil, sessionOverride: session),
                itemID: item, sourceID: "file", playSessionID: "live", stream: stream,
                method: "DirectPlay", audioIndex: nil, subtitleIndex: nil, position: 0
            ), session: response)
        case .jellyfin:
            await model.sessionBridge.playForLive(JellyfinPlayback(
                connection: JellyfinConnection(serverURL: url.absoluteString, token: "test-token", userID: item,
                                               identity: nil, sessionOverride: session),
                itemID: item, sourceID: "file", playSessionID: "live", stream: stream,
                method: "DirectPlay", audioIndex: nil, subtitleIndex: nil, position: 0
            ), session: response)
        }
        model.currentWatchDetail = try JSONDecoder().decode(WatchDetail.self, from: Data(#"""
            {"contentId":"\#(item)","type":"movie","title":"T","versions":[{"fileId":1}]}
            """#.utf8))
    }

    private func player(at position: Double, on programme: LiveProgrammeStub?) throws
        -> (model: PlayerViewModel, epoch: VividPlaybackController.LoadEpoch) {
        let fixture = try PlayerPolishFixture.make(in: self, position: position)
        fixture.model.vividPlaybackController.activateAudioSession = { true }
        fixture.model.programme = programme
        fixture.model.hasStartedPlayback = true
        return (fixture.model, fixture.epoch)
    }

    /// Plays from where the player is to `end`, a second at a time.
    private func play(_ model: PlayerViewModel, _ epoch: VividPlaybackController.LoadEpoch, to end: Double) {
        var time = model.currentTime
        while time < end {
            time = min(end, time + 1)
            model.handleVividEvent(.init(epoch: epoch, event: .playerTime(time)))
        }
    }

    private func close(_ model: PlayerViewModel) async {
        model.cleanup()
        await model.waitForCleanupCompletion()
    }

    // MARK: Emby and Jellyfin

    func testNothingIsReportedFromTheFirstPictureToTheEnd() async throws {
        for server in Server.allCases {
            let sent = stub()
            let (model, epoch) = try player(at: 0, on: LiveProgrammeStub(isPreview: true))
            try await connect(model, to: server)
            play(model, epoch, to: 3_590)
            XCTAssertFalse(model.progressIsEligible, "\(server)")
            XCTAssertNil(model.completedPlaybackContentId, "\(server): it only played in the preview")
            model.flushPlaybackProgressNow(reason: "test")
            await model.sessionBridge.drainHandoffProgress()
            await close(model)
            XCTAssertEqual(sent.positions, [], "\(server): \(sent.all)")
            XCTAssertEqual(sent.marks, [], "\(server)")
            XCTAssertTrue(model.contentIdsNeedingDetailRefresh.isEmpty)
            XCTAssertTrue(model.completedContentIdsNeedingDetailAdvance.isEmpty)
        }
    }

    func testAWatchedTitleIsMarkedTheNormalWay() async throws {
        for server in Server.allCases {
            let sent = stub()
            let heard = Sent()
            let observer = NotificationCenter.default.addObserver(forName: .watchedMarkDidChange, object: nil, queue: nil) {
                if let mark = $0.object as? WatchedMarkChange, mark.played { heard.add(mark.contentId) }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            let programme = LiveProgrammeStub(isPreview: false)
            let (model, epoch) = try player(at: 1_500, on: programme)
            try await connect(model, to: server)
            play(model, epoch, to: 3_200)
            XCTAssertEqual(sent.positions, [], "\(server): nothing before it counts")
            play(model, epoch, to: 3_590)
            XCTAssertNotNil(model.completedPlaybackContentId, "\(server)")
            await model.naturalEndProgressTask?.value
            XCTAssertEqual(heard.all, ["11111111111111111111111111111111"], "\(server): Live's channels hear it at once")
            await close(model)
            XCTAssertEqual(sent.marks.count, 1, "\(server): \(sent.all)")
            // Marked, and still no place: going back and leaving would keep
            // one in Continue Watching.
            XCTAssertEqual(sent.positions, [], "\(server)")
        }
    }

    /// The same playback without a programme, so the stand-in proves itself.
    func testAnOrdinaryPlayerStillReports() async throws {
        for server in Server.allCases {
            let sent = stub()
            let (model, epoch) = try player(at: 600, on: nil)
            try await connect(model, to: server)
            play(model, epoch, to: 700)
            XCTAssertTrue(model.progressIsEligible)
            await close(model)
            XCTAssertTrue(sent.positions.contains { $0.hasSuffix("@700") }, "\(server): \(sent.all)")
        }
    }

    // MARK: Silo

    /// What the player asks its bridge for, on its way to Silo.
    private func start(_ model: PlayerViewModel, at position: Double?) async throws {
        let request = model.sessionStartRequest(
            for: try XCTUnwrap(model.lastLoadRequest), resumePosition: position, allowNearEndResume: false)
        try await model.sessionBridge.startSilo(request, at: position, on: try await FakeSiloTransport.api(in: self))
    }

    /// Silo turns such a start down without a position, so it always has one.
    func testSiloIsAskedToKeepNothing() async throws {
        for (position, asked) in [(nil, ""), (0, "@0"), (1_200, "@1200")] as [(Double?, String)] {
            for isLive in [true, false] {
                FakeSiloTransport.server = FakeSilo(saved: .init(file: 2, position: 3_600))
                let (model, _) = try player(at: 1_200, on: isLive ? LiveProgrammeStub(isPreview: true) : nil)
                try await start(model, at: position)
                XCTAssertEqual(FakeSiloTransport.server.starts, isLive ? ["client" + (asked.isEmpty ? "@0" : asked)] : ["server" + asked])
                // Recovery, renewal and a change of quality, track or cut
                // all replace the session with a start like the first.
                try await start(model, at: 1_300)
                XCTAssertEqual(FakeSiloTransport.server.starts.last, isLive ? "client@1300" : "server@1300")
                await close(model)
            }
        }
    }

    #if os(iOS)
    func testAnAirPlayReceiversSessionIsAskedToKeepNothing() async throws {
        for isLive in [true, false] {
            FakeSiloTransport.server = FakeSilo(saved: .init(file: 2, position: 3_600))
            let (model, _) = try player(at: 1_200, on: isLive ? LiveProgrammeStub(isPreview: true) : nil)
            try await start(model, at: 1_200)
            try await model.sessionBridge.askForReceiver(at: 1_250)
            XCTAssertEqual(FakeSiloTransport.server.starts,
                           isLive ? ["client@1200", "client@1250"] : ["server@1200", "server@1250"])
            await close(model)
        }
    }
    #endif

    /// A v1 server saves where a session was asked to start if it expires
    /// unheard, which is all that happens when Vivid is gone straight away.
    func testSiloKeepsTheSavedPlaceEvenIfVividIsGoneStraightAway() async throws {
        let hour = FakeSilo.Saved(file: 2, position: 3_600)
        for isLive in [true, false] {
            var server = FakeSilo(saved: hour)
            server.isV2 = false
            FakeSiloTransport.server = server
            let (model, _) = try player(at: 1_200, on: isLive ? LiveProgrammeStub(isPreview: true) : nil)
            try await start(model, at: 1_200)
            FakeSiloTransport.with { $0.expire() }
            XCTAssertEqual(FakeSiloTransport.server.saved == hour, isLive, "\(FakeSiloTransport.server.writes)")
            await close(model)
        }
    }

    /// The server hears where Live really is, for its own list of what's
    /// playing, and keeps none of it however the session ends.
    func testAWholeSiloSessionLeavesTheSavedPlace() async throws {
        let hour = FakeSilo.Saved(file: 2, position: 3_600)
        for isV2 in [true, false] {
            for (isLive, isClosed) in [(true, true), (true, false), (false, true)] {
                var server = FakeSilo(saved: hour)
                server.isV2 = isV2
                FakeSiloTransport.server = server
                let (model, epoch) = try player(at: 1_200, on: isLive ? LiveProgrammeStub(isPreview: true) : nil)
                try await start(model, at: 1_200)
                play(model, epoch, to: 3_000)
                model.flushPlaybackProgressNow(reason: "test")
                await Task.yield()
                await model.sessionBridge.drainHandoffProgress()
                let result = await model.sessionBridge.reportProgress(position: 3_000, isPaused: false, eligible: model.progressIsEligible)
                XCTAssertEqual(result, isLive ? .deferred : .success, "nothing was saved, so nothing reloads")
                if !isClosed { FakeSiloTransport.with { $0.expire() } }
                await close(model)
                let message = "v2 \(isV2), Live \(isLive), closed \(isClosed): \(FakeSiloTransport.server.writes)"
                XCTAssertEqual(FakeSiloTransport.server.saved == hour, isLive, message)
                XCTAssertTrue(FakeSiloTransport.server.writes.contains("progress@3000"), message)
                XCTAssertFalse(FakeSiloTransport.server.writes.contains { $0.hasSuffix("@0") }, message)
                XCTAssertEqual(FakeSiloTransport.server.open, [], "nothing is left open")
            }
        }
    }

    /// Silo records nothing itself, so Vivid's own mark is the only one. It's
    /// made once, whatever is reported after it and however many sessions
    /// the title takes, and again only when it didn't get through.
    func testAFinishedTitleIsMarkedOnceOnSilo() async throws {
        for fates in [[], [.lost], [.lost, .lost]] as [[FakeSilo.Fate]] {
            var server = FakeSilo(saved: .init(file: 2, position: 3_600))
            server.markFates = fates
            FakeSiloTransport.server = server
            let heard = Sent()
            let observer = NotificationCenter.default.addObserver(forName: .watchedMarkDidChange, object: nil, queue: nil) {
                if let mark = $0.object as? WatchedMarkChange, mark.played {
                    heard.add("\(mark.contentId) \(mark.serverId ?? "") \(mark.profileId ?? "")")
                }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            let (model, epoch) = try player(at: 0, on: LiveProgrammeStub(isPreview: false))
            try await start(model, at: 0)
            play(model, epoch, to: 3_300)
            await model.naturalEndProgressTask?.value
            XCTAssertEqual(FakeSiloTransport.server.marks.count, fates.isEmpty ? 1 : 0, "\(fates)")
            // The end of the file, then the session is lost and replaced.
            model.updatePlaybackCompletion(at: 3_600, endedNaturally: true)
            await model.naturalEndProgressTask?.value
            _ = await model.sessionBridge.stopSession(
                position: 3_600, isPaused: true, eligible: false, completedContentId: model.completedPlaybackContentId)
            try await start(model, at: 3_600)
            await close(model)
            XCTAssertEqual(FakeSiloTransport.server.marks, [PlayerPolishFixture.contentId], "\(fates)")
            XCTAssertEqual(heard.all, ["\(PlayerPolishFixture.contentId) server-a profile-a"], "\(fates)")
        }
    }

    /// The next title on the channel has a mark of its own.
    func testEachTitleIsMarkedOnSilo() async throws {
        FakeSiloTransport.server = FakeSilo(saved: .init(file: 2, position: 3_600))
        let bridge = PlaybackSessionBridge()
        let api = try await FakeSiloTransport.api(in: self)
        for title in ["one", "two", "one"] {
            var request = PlaybackSessionBridge.StartRequest(contentId: title, startFromBeginning: true)
            request.leavesNoTrace = true
            try await bridge.startSilo(request, at: 0, on: api)
            for _ in 0..<2 {
                _ = await bridge.reportProgress(position: 3_500, isPaused: false, eligible: false, completedContentId: title)
            }
            _ = await bridge.stopSession(position: 3_600, isPaused: true, eligible: false, completedContentId: title)
        }
        XCTAssertEqual(FakeSiloTransport.server.marks, ["one", "two", "one"])
    }

    /// A channel of one film, watched twice.
    func testTheSameTitleIsMarkedForEachViewing() async throws {
        FakeSiloTransport.server = FakeSilo(saved: .init(file: 2, position: 3_600))
        let bridge = PlaybackSessionBridge()
        let api = try await FakeSiloTransport.api(in: self)
        for isNew in [true, false, true] {
            var request = PlaybackSessionBridge.StartRequest(contentId: "one", startFromBeginning: true)
            request.leavesNoTrace = true
            if isNew { await bridge.startNewViewing() }
            try await bridge.startSilo(request, at: 0, on: api)
            _ = await bridge.stopSession(position: 3_600, isPaused: true, eligible: false, completedContentId: "one")
        }
        XCTAssertEqual(FakeSiloTransport.server.marks, ["one", "one"], "a quality change isn't another viewing")
    }

    /// Flicking from channel to channel cancels each start as the next one
    /// comes, and with it the stop of the channel before.
    func testAChannelLeftInAHurryIsStillLetGo() async throws {
        FakeSiloTransport.server = FakeSilo(saved: .init(file: 2, position: 3_600))
        let bridge = PlaybackSessionBridge()
        let api = try await FakeSiloTransport.api(in: self)
        for title in ["one", "two", "three"] {
            var request = PlaybackSessionBridge.StartRequest(contentId: title, startFromBeginning: true)
            request.leavesNoTrace = true
            try await bridge.startSilo(request, at: 0, on: api)
            let leaving = Task { await bridge.stopSession(position: 10, isPaused: true, eligible: false) }
            await Task.yield()
            leaving.cancel()
            // The next start stops whatever is there, which waits for it.
            _ = await bridge.stopSession(position: 10, isPaused: true, eligible: false)
            _ = await leaving.value
            XCTAssertEqual(FakeSiloTransport.server.open, [], title)
        }
        XCTAssertEqual(FakeSiloTransport.server.stopped.count, 3)
    }

    // MARK: What counts as watched

    /// Next Up makes the picture a small one, as the preview is.
    func testNextUpsSmallPictureIsNotWatching() throws {
        let (model, epoch) = try player(at: 1_500, on: LiveProgrammeStub(isPreview: false))
        play(model, epoch, to: 3_000)
        model.showNextUpScreen = true
        play(model, epoch, to: 3_590)
        XCTAssertFalse(model.hasWatchedHalfAtFullScreen)
    }

    func testHalfHasToHavePlayedAtFullScreen() throws {
        // Joined in the preview, opened with 40% left.
        let programme = LiveProgrammeStub(isPreview: true)
        let (model, epoch) = try player(at: 0, on: programme)
        play(model, epoch, to: 2_160)
        programme.isPreview = false
        play(model, epoch, to: 3_600)
        XCTAssertFalse(model.hasWatchedHalfAtFullScreen)
        XCTAssertNil(model.completedPlaybackContentId)

        // The preview in the middle doesn't undo what was watched.
        let (other, otherEpoch) = try player(at: 0, on: programme)
        play(other, otherEpoch, to: 1_000)
        programme.isPreview = true
        play(other, otherEpoch, to: 2_000)
        programme.isPreview = false
        play(other, otherEpoch, to: 3_000)
        XCTAssertTrue(other.hasWatchedHalfAtFullScreen)
        XCTAssertNil(other.completedPlaybackContentId, "not at its completion point yet")
        programme.isPreview = true
        play(other, otherEpoch, to: 3_300)
        XCTAssertNotNil(other.completedPlaybackContentId)
    }

    /// Swiping Home at full screen leaves Live there, with the title playing
    /// on in Picture in Picture or as sound alone.
    func testPlayingOnInAWindowOrTheBackgroundIsNotWatching() throws {
        for isWindow in [true, false] {
            let (model, epoch) = try player(at: 0, on: LiveProgrammeStub(isPreview: false))
            var isAway = false
            model.isInBackground = { isAway }
            play(model, epoch, to: 600)
            if isWindow { model.vividEngine.pictureInPictureActive = true } else { isAway = true }
            play(model, epoch, to: 3_000)
            model.vividEngine.pictureInPictureActive = false
            isAway = false
            play(model, epoch, to: 3_590)
            XCTAssertFalse(model.hasWatchedHalfAtFullScreen, "in a window: \(isWindow)")
            XCTAssertNil(model.completedPlaybackContentId, "in a window: \(isWindow)")

            // Back at full screen, watching goes on counting.
            model.showNextUpScreen = false
            model.currentTime = 600
            play(model, epoch, to: 1_900)
            XCTAssertTrue(model.hasWatchedHalfAtFullScreen, "in a window: \(isWindow)")
        }
    }

    func testJumpingAndRepeatingAreNotWatching() throws {
        let programme = LiveProgrammeStub(isPreview: false)
        let (model, epoch) = try player(at: 0, on: programme)
        // The same ten minutes, over and over.
        for _ in 0..<5 {
            model.currentTime = 0
            play(model, epoch, to: 600)
        }
        XCTAssertFalse(model.hasWatchedHalfAtFullScreen)
        // Skipping along in ten-second steps.
        for time in stride(from: 610.0, through: 3_590, by: 10) {
            model.currentTime = time
            model.handleVividEvent(.init(epoch: epoch, event: .playerTime(time + 0.5)))
        }
        XCTAssertFalse(model.hasWatchedHalfAtFullScreen)
        XCTAssertNil(model.completedPlaybackContentId)
    }

    /// A channel can play the title again, or be told to start it over.
    func testStartingTheSameTitleAgainIsANewViewing() async throws {
        let programme = LiveProgrammeStub(isPreview: false)
        let (model, epoch) = try player(at: 0, on: programme)
        play(model, epoch, to: 3_400)
        XCTAssertNotNil(model.completedPlaybackContentId)
        model.testRecorder?.prepareFreshPlayback = { _ in throw CancellationError() }
        let same = programme.entry(PlayerPolishFixture.contentId, slot: "again")
        model.playProgramme(same, at: 0, followingOn: false, startOrigin: .automatic)
        XCTAssertNil(model.completedPlaybackContentId)
        XCTAssertFalse(model.hasWatchedHalfAtFullScreen)
        XCTAssertFalse(model.progressIsEligible)
        await model.freshLoadTask?.value
    }

    // MARK: The rest of Vivid

    func testNothingElseHearsOfIt() throws {
        let (model, _) = try player(at: 600, on: LiveProgrammeStub(isPreview: false))
        XCTAssertFalse(model.canOfferHandoff)
        #if os(tvOS)
        XCTAssertNil(model.remotePlaying)
        #endif
        let (ordinary, _) = try player(at: 600, on: nil)
        XCTAssertFalse(ordinary.leavesNoTrace)
        #if os(tvOS)
        XCTAssertNotNil(ordinary.remotePlaying)
        #endif
    }
}

/// A programme a test can turn between the preview and full screen.
@MainActor
final class LiveProgrammeStub: PlayerProgramme {
    var isPreview: Bool
    var following: ProgrammeEntry?
    private(set) var movedOn: [String] = []
    private(set) var pictures = 0
    private(set) var ends: [Bool] = []
    private(set) var failures: [ProgrammeFailure] = []

    init(isPreview: Bool, following: ProgrammeEntry? = nil) {
        self.isPreview = isPreview
        self.following = following
    }

    func entry(_ contentId: String, slot: String, isMovie: Bool = true, series: String? = nil) -> ProgrammeEntry {
        ProgrammeEntry(
            slotID: slot,
            episode: PlayerNextUpEpisode(
                contentId: contentId, seriesId: series, seriesTitle: series.map { "Series \($0)" }, seasonNumber: 1,
                episodeNumber: 2, title: "Title \(contentId)", overview: nil, runtime: 60, stillUrl: nil,
                stillThumbhash: nil, airDate: nil, offlineDownloadId: nil),
            isMovie: isMovie,
            artwork: PlayerNextUpTitleArtwork(titleId: contentId, title: series.map { "Series \($0)" } ?? "Title \(contentId)",
                                              logoUrl: nil, backdropUrl: nil, backdropThumbhash: nil)
        )
    }

    func playerMovedOn(to entry: ProgrammeEntry) { movedOn.append(entry.slotID) }
    func playerShowedPicture() { pictures += 1 }
    func playerReached(_ position: Double, of duration: Double) {}
    func playerReachedEnd(sleepTimerStopped: Bool) { ends.append(sleepTimerStopped) }
    func playerFailed(_ failure: ProgrammeFailure, message: String) { failures.append(failure) }
    func lastPictureIsCovered() async {}
}

private extension PlaybackSessionBridge {
    #if os(iOS)
    /// The start an AirPlay hand-off sends. What Silo answers here isn't a
    /// stream a receiver can fetch, so it goes no further.
    func askForReceiver(at position: Double) async throws {
        let detail = try JSONDecoder().decode(WatchDetail.self, from: Data(
            #"{"contentId":"film","type":"movie","title":"T","versions":[{"fileId":2}]}"#.utf8))
        await PlaybackV3CapabilityGate.shared.answerForTesting(.init(supported: true, authorizedMediaOrigins: false))
        _ = try? await requestStartPlan(
            detail: detail, version: detail.versions[0], profileId: "profile-a", quality: "original",
            bandwidthCapKbps: nil, startPosition: position, audioIndex: nil, subtitleCombinedIndex: nil,
            airPlayReceiverServerURL: "https://media.example.test")
        await PlaybackV3CapabilityGate.shared.answerForTesting(nil)
    }
    #endif

    func playForLive(_ playback: EmbyPlayback, session: PlaybackSessionResponse) {
        embyPlayback = playback
        adoptSession(session)
    }

    func playForLive(_ playback: JellyfinPlayback, session: PlaybackSessionResponse) {
        jellyfinPlayback = playback
        adoptSession(session)
    }
}

private final class LiveServerStub: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (String, String, [String: Any]?) -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = (try? JSONSerialization.jsonObject(with: Self.data(of: request))) as? [String: Any]
        let (status, data) = Self.handler?(request.httpMethod ?? "GET", request.url?.path ?? "", body) ?? (503, Data())
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func data(of request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
