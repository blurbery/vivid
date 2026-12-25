import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// What the server is told, and what this device keeps, as a playback closes
/// or moves to an AirPlay receiver. Requests go to a stand-in server.
@MainActor
final class EditionReportingTests: XCTestCase {
    private var session: URLSession?

    override func tearDown() async throws {
        session?.invalidateAndCancel()
        session = nil
        ReportingStub.handler = nil
        try await super.tearDown()
    }

    /// Everything sent, as "Path@seconds", or without a position. `status`
    /// answers each path.
    @discardableResult
    private func stub(_ status: @escaping @Sendable (String) -> Int = { _ in 204 }) -> Sent {
        let sent = Sent()
        ReportingStub.handler = { path, body in
            let name = path.components(separatedBy: "/Sessions/").last ?? path
            let ticks = (body?["PositionTicks"] as? NSNumber)?.doubleValue
            sent.add(name + (ticks.map { "@\(Int($0 / 10_000_000))" } ?? ""))
            return status(name)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReportingStub.self]
        session = URLSession(configuration: configuration)
        return sent
    }

    private func emby(_ playSession: String) throws -> EmbyPlayback {
        let url = try XCTUnwrap(URL(string: "https://media.example.test"))
        return EmbyPlayback(
            connection: EmbyConnection(serverURL: url.absoluteString, token: "test-token", userID: "user-1", identity: nil,
                                       sessionOverride: session),
            itemID: "film", sourceID: "file", playSessionID: playSession,
            stream: StreamRequest(url: url, headers: [:], serverUrl: url.absoluteString),
            method: "DirectPlay", audioIndex: nil, subtitleIndex: nil, position: 0
        )
    }

    private func response(_ id: String) -> PlaybackSessionResponse {
        PlaybackSessionResponse(sessionId: id, userId: nil, profileId: nil, mediaFileId: 1, playMethod: "DirectPlay",
                                position: 0, isPaused: false, streamUrl: "", audioTrackIndex: nil, durationSeconds: 7_200,
                                subtitleUrls: nil, playbackInfo: nil)
    }

    // MARK: Closing

    /// Closes the player at 900 s on a cut the server is told about.
    private func placeAfterClosing(_ status: @escaping @Sendable (String) -> Int) async throws -> EditionState.Place? {
        let sent = stub(status)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = EditionMemory(defaults: defaults) { "one" }
        let model = try PlayerPolishFixture.make(in: self, position: 900).model
        model.editionMemory = memory
        model.seriesProfileID = "one"
        model.hasStartedPlayback = true
        model.editionPlay = .init(owner: try XCTUnwrap(memory.owner("one")), contentId: "film", edition: "extended",
                                  isEpisode: false)
        await model.sessionBridge.play(try emby("live"), session: response("live"))
        model.cleanup()
        await model.waitForCleanupCompletion()
        XCTAssertTrue(sent.all.contains("Playing/Stopped@900"))
        return memory.place(contentId: "film")
    }

    /// The title's own length can be longer than this cut's, and the player
    /// forgets it as it closes. 400 s is past 5% of one and not the other.
    func testClosingFollowsTheSameRuleAsPlayback() async throws {
        for (length, isSent) in [(9_000, false), (7_200, true)] {
            let sent = stub { _ in 204 }
            let model = try PlayerPolishFixture.make(in: self, position: 400).model
            model.currentWatchDetail = try JSONDecoder().decode(WatchDetail.self, from: Data(#"""
                {"contentId":"film","type":"movie","title":"T","versions":[{"fileId":1,"editionKey":"extended"}],
                 "userData":{"positionSeconds":3600,"durationSeconds":\#(length)}}
                """#.utf8))
            model.currentSelectedVersion = nil
            model.duration = 7_200
            model.hasStartedPlayback = true
            model.holdsOtherCutPlace = true
            model.cutWatched = 40
            XCTAssertEqual(model.progressIsEligible, isSent)
            await model.sessionBridge.play(try emby("live"), session: response("live"))
            model.cleanup()
            await model.waitForCleanupCompletion()
            XCTAssertEqual(sent.all.contains { $0.hasSuffix("@400") }, isSent, "\(length): \(sent.all)")
        }
    }

    func testAPlaceIsKeptWhenOnlyStopReachesTheServer() async throws {
        let kept = try await placeAfterClosing { $0 == "Playing/Progress" ? 500 : 204 }
        XCTAssertEqual(kept, EditionState.Place(edition: "extended", position: 900))
        let usual = try await placeAfterClosing { _ in 204 }
        XCTAssertEqual(usual?.position, 900)
        let lost = try await placeAfterClosing { _ in 500 }
        XCTAssertNil(lost, "the server took neither")
    }

    /// The title's page is back as soon as the player closes, so its Edition
    /// menu can be used before the server has answered.
    func testACutPickedAsThePlayerClosesStays() async throws {
        let film = try EditionLook.film(position: 900, lastFile: 1)
        for progressStatus in [204, 500] {
            stub { $0 == "Playing/Progress" ? progressStatus : 204 }
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let memory = EditionMemory(defaults: defaults) { "one" }
            let model = try PlayerPolishFixture.make(in: self, position: 900).model
            model.editionMemory = memory
            model.seriesProfileID = "one"
            model.hasStartedPlayback = true
            model.editionPlay = .init(owner: try XCTUnwrap(memory.owner("one")), contentId: "film", edition: "extended",
                                      isEpisode: false, isWatched: true)
            await model.sessionBridge.play(try emby("live"), session: response("live"))
            model.cleanup()
            memory.pick(2, contentId: "film", seriesId: nil, in: memory.state(of: film))
            await model.waitForCleanupCompletion()
            XCTAssertEqual(memory.place(contentId: "film"), .init(edition: "extended", position: 900), "\(progressStatus)")
            XCTAssertEqual(memory.state(of: film).opening, "theatrical", "\(progressStatus)")
        }
    }

    // MARK: An hour in one cut, a look at another

    /// Emby's and Jellyfin's rule for a title's one position: a report under
    /// 5% clears it, and one after that replaces it.
    private final class NativeServer: @unchecked Sendable {
        private let lock = NSLock()
        private var position: Double = 3_600
        private var fates: [FakeSilo.Fate]
        init(_ fates: [FakeSilo.Fate]) { self.fates = fates }
        var saved: Double { lock.withLock { position } }

        func receive(_ name: String, _ seconds: Double?) -> Int {
            lock.withLock {
                let fate = fates.isEmpty ? .answered : fates.removeFirst()
                if fate != .lost, let seconds, name != "Playing" {
                    position = seconds < FakeSilo.duration * 0.05 ? 0 : seconds
                }
                return fate == .answered ? 204 : 503
            }
        }
    }

    /// Theatrical's hour is still Theatrical's, whatever is lost while
    /// Extended is looked at.
    func testALookAtAnotherCutNeverCostsTheHourOnEmby() async throws {
        for (looked, seeksBack) in [(5, false), (40, false), (40, true), (300, false)] {
            for fates in FakeSiloTransport.fates(2) {
                let server = NativeServer(fates)
                let suite = UUID().uuidString
                let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
                defer { defaults.removePersistentDomain(forName: suite) }
                let memory = EditionMemory(defaults: defaults) { "one" }
                memory.notePlace(3_600, for: .init(owner: try XCTUnwrap(memory.owner("one")), contentId: "film",
                                                   edition: "theatrical", isEpisode: false))
                stub()
                ReportingStub.handler = { path, body in
                    server.receive(path.components(separatedBy: "/Sessions/").last ?? path,
                                   (body?["PositionTicks"] as? NSNumber).map { $0.doubleValue / 10_000_000 })
                }
                let model = try PlayerPolishFixture.make(in: self, position: 0).model
                await model.sessionBridge.play(try emby("live"), session: response("live"))
                try await EditionLook.at(1, for: looked, seeksBack: seeksBack, in: model, memory: memory,
                                         detail: EditionLook.film(position: 3_600, lastFile: nil))
                XCTAssertEqual(server.saved, 3_600, "\(looked) s, \(seeksBack), \(fates)")
                try EditionLook.checkTheHour(in: memory, position: server.saved, lastFile: nil)
            }
        }
    }

    // MARK: AirPlay

    #if os(iOS)
    private func stream(_ id: String) throws -> AirPlayReceiverStream {
        AirPlayReceiverStream(url: try XCTUnwrap(URL(string: "https://media.example.test/stream")), sourceOffset: 0,
                              isTranscode: false, serverSessionId: id, showsSubtitleRendition: false)
    }

    func testAnEmbyReceiverTellsTheServerNothingUntilItMayReport() async throws {
        for mayReport in [false, true] {
            let sent = stub()
            let bridge = PlaybackSessionBridge()
            let phone = try emby("phone")
            await bridge.play(phone, session: response("phone"))
            await bridge.hold(.emby(try emby("receiver"), try prepared("receiver"), replacing: phone), as: "receiver")
            let result = await bridge.commitAirPlayReceiverSession(try stream("receiver"), position: 20, mayReport: mayReport)
            XCTAssertEqual(result, .committed)
            XCTAssertEqual(sent.all, mayReport
                           ? ["Playing/Stopped@20", "Playing@20", "Playing/Progress@20"] : ["Playing/Ping"])
            // From then on it reports as usual.
            _ = await bridge.reportProgress(position: 40, isPaused: false, eligible: true)
            XCTAssertEqual(sent.all.last, "Playing/Progress@40")
        }
    }

    func testAJellyfinReceiverTellsTheServerNothingUntilItMayReport() async throws {
        let sent = stub()
        let url = try XCTUnwrap(URL(string: "https://media.example.test"))
        let connection = JellyfinConnection(serverURL: url.absoluteString, token: "test-token",
                                            userID: "11111111111111111111111111111111", identity: nil,
                                            sessionOverride: session)
        func playback(_ id: String) -> JellyfinPlayback {
            JellyfinPlayback(connection: connection, itemID: "film", sourceID: "file", playSessionID: id,
                             stream: StreamRequest(url: url, headers: [:], serverUrl: url.absoluteString),
                             method: "DirectPlay", audioIndex: nil, subtitleIndex: nil, position: 0)
        }
        let bridge = PlaybackSessionBridge()
        let phone = playback("phone")
        await bridge.play(phone, session: response("phone"))
        let receiver = try prepared("receiver")
        await bridge.hold(.jellyfin(playback("receiver"), receiver,
                                    .init(connection: connection, raw: [:], detail: receiver.watchDetail), replacing: phone),
                          as: "receiver")
        let result = await bridge.commitAirPlayReceiverSession(try stream("receiver"), position: 20, mayReport: false)
        XCTAssertEqual(result, .committed)
        XCTAssertFalse(sent.all.contains { $0.contains("@") }, "\(sent.all)")
        _ = await bridge.reportProgress(position: 40, isPaused: false, eligible: true)
        XCTAssertEqual(sent.all.last, "Playing/Progress@40")
    }

    private func prepared(_ id: String) throws -> PreparedPlayback {
        PreparedPlayback(watchDetail: try PlayerPolishFixture.watchDetail(type: "movie"),
                         selectedVersion: PlayerPolishFixture.version(), session: response(id))
    }
    #endif
}

private extension PlaybackSessionBridge {
    func play(_ playback: EmbyPlayback, session: PlaybackSessionResponse) {
        embyPlayback = playback
        adoptSession(session)
    }

    #if os(iOS)
    func play(_ playback: JellyfinPlayback, session: PlaybackSessionResponse) {
        jellyfinPlayback = playback
        adoptSession(session)
    }

    func hold(_ receiver: PreparedAirPlayReceiver, as id: String) {
        preparedAirPlayReceivers[id] = receiver
    }
    #endif
}

private final class Sent: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    var all: [String] { lock.withLock { items } }
    func add(_ item: String) { lock.withLock { items.append(item) } }
}

private final class ReportingStub: URLProtocol {
    // Read and written only while `lock` is held.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored: ((String, [String: Any]?) -> Int)?
    static var handler: ((String, [String: Any]?) -> Int)? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let handler = Self.handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
            return
        }
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            body = data
        }
        let status = handler(url.path, body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                          headerFields: ["Content-Type": "application/json"]) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
