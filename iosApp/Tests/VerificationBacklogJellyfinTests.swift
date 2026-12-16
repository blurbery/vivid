import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Deterministic parts of Jellyfin paths the docs still list as unchecked on
/// a live server or an Apple TV: media segments on an item with several
/// versions, the Quick Connect code screen's states, and reading a
/// PlaybackInfo answer (shared with Emby) before a burn-in or an AirPlay
/// receiver stream is built. Every reply is a stub.
final class VerificationBacklogJellyfinTests: XCTestCase {
    private var session: URLSession?
    private let user = "11111111111111111111111111111111"
    private let item = "22222222222222222222222222222222"

    override func tearDown() {
        session?.invalidateAndCancel()
        session = nil
        BacklogRequestStub.handler = nil
        JellyfinLegacyRoutes.shared.reset()
        super.tearDown()
    }

    // MARK: - Media segments

    /// Each version of an item is asked for by its own media source ID and
    /// keeps only its own segments. One whose request fails, and one whose
    /// ID can't go in a path, get none, and the others keep theirs.
    func testEachVersionKeepsItsOwnSegmentsAndAFailedOneGetsNone() async throws {
        let theatrical = "33333333333333333333333333333333"
        let extended = "44444444444444444444444444444444"
        let broken = "55555555555555555555555555555555"
        let paths = RecordedPaths()
        let adapter = JellyfinAdapter(connection: stubbedConnection { request in
            paths.append(request.url!.path)
            switch request.url!.lastPathComponent {
            case theatrical:
                return (200, ["Items": [["Type": "Intro", "StartTicks": 100_000_000, "EndTicks": 600_000_000]]])
            case extended:
                return (200, ["Items": [
                    ["Type": "Intro", "StartTicks": 200_000_000, "EndTicks": 900_000_000],
                    ["Type": "Outro", "StartTicks": 30_000_000_000, "EndTicks": 31_000_000_000],
                ]])
            default:
                return (500, [:])
            }
        })
        let raw: [String: Any] = ["Id": item, "Name": "Example", "MediaSources": [
            ["Id": theatrical], ["Id": extended], ["Id": broken], ["Id": "un/safe"],
        ]]
        let result = await adapter.addingMediaSegments(to: raw)

        XCTAssertEqual(paths.sorted, [theatrical, extended, broken].map { "/jellyfin/MediaSegments/\($0)" },
                       "One request per version, and none for an ID that can't go in a path")
        XCTAssertEqual(result["Id"] as? String, item)
        XCTAssertEqual(result["Name"] as? String, "Example")
        let sources = try XCTUnwrap(result["MediaSources"] as? [[String: Any]])
        XCTAssertEqual(sources.map { $0["Id"] as? String }, [theatrical, extended, broken, "un/safe"])
        XCTAssertEqual(sources.map { $0[JellyfinAdapter.mediaSegmentsKey] != nil }, [true, true, false, false])
        let versions: [FileVersion] = try sources.map { try JellyfinAdapter.decode(adapter.version($0)) }
        XCTAssertEqual(versions.map(\.intro), [TimeRange(start: 10, end: 60), TimeRange(start: 20, end: 90), nil, nil])
        XCTAssertEqual(versions.map(\.credits), [nil, TimeRange(start: 3_000, end: 3_100), nil, nil])
        XCTAssertEqual(versions.map(\.recap), [nil, nil, nil, nil])
    }

    /// An item without media sources, or whose sources have no usable ID,
    /// asks nothing and comes back as it was.
    func testAnItemWithNothingToAskForIsLeftAlone() async {
        let paths = RecordedPaths()
        let adapter = JellyfinAdapter(connection: stubbedConnection { request in
            paths.append(request.url!.path)
            return (200, ["Items": [["Type": "Intro", "StartTicks": 0, "EndTicks": 600_000_000]]])
        })
        let bare = await adapter.addingMediaSegments(to: ["Id": item])
        XCTAssertEqual(bare.count, 1)
        XCTAssertEqual(bare["Id"] as? String, item)
        let unusable = await adapter.addingMediaSegments(to: ["Id": item, "MediaSources": [["Id": "a/b"], ["Name": "No ID"]]])
        let sources = unusable["MediaSources"] as? [[String: Any]]
        XCTAssertEqual(sources?.count, 2)
        XCTAssertEqual(sources?.contains { $0[JellyfinAdapter.mediaSegmentsKey] != nil }, false)
        XCTAssertTrue(paths.sorted.isEmpty)
    }

    // MARK: - Quick Connect code screen

    /// The states the Quick Connect screen shows on iPhone, iPad and Apple
    /// TV, up to the code waiting for approval. Cancelling goes back to the
    /// password form without asking the server anything more and without a
    /// sign-in.
    @MainActor
    func testQuickConnectShowsItsCodeAndCancellingReturnsToThePasswordForm() async {
        let paths = RecordedPaths()
        let connection = stubbedConnection(signedIn: false) { request in
            paths.append("\(request.httpMethod ?? "") \(request.url!.path)")
            switch request.url!.path {
            case "/jellyfin/QuickConnect/Enabled": return (200, true)
            case "/jellyfin/QuickConnect/Initiate": return (200, ["Code": "123456", "Secret": "secret-1", "Authenticated": false])
            default: return (404, [:])
            }
        }
        let flow = CodeSignIn()
        XCTAssertEqual(flow.phase, .idle)
        XCTAssertFalse(flow.isActive)
        var signedIn = false
        flow.startQuickConnect(serverURL: "https://media.example.test/jellyfin", connection: connection) { _ in
            signedIn = true
            return nil
        }
        XCTAssertEqual(flow.phase, .starting, "The screen shows that a code is on its way")
        XCTAssertEqual(flow.service, .jellyfinQuickConnect)
        XCTAssertNil(flow.code)

        await waitUntil { flow.code != nil || flow.failure != nil }
        XCTAssertEqual(flow.phase, .waiting(code: "123456"))
        XCTAssertEqual(flow.code, "123456")
        XCTAssertNil(flow.failure)
        XCTAssertNil(flow.approval, "Only Silo's code has an approval page")
        XCTAssertTrue(flow.canCancel)
        XCTAssertTrue(flow.isActive)

        flow.cancel()
        XCTAssertEqual(flow.phase, .idle)
        XCTAssertNil(flow.code)
        XCTAssertFalse(signedIn)
        XCTAssertEqual(paths.inOrder, ["GET /jellyfin/QuickConnect/Enabled", "POST /jellyfin/QuickConnect/Initiate"])
    }

    /// A server that has Quick Connect turned off, or isn't Jellyfin, shows
    /// its own message, and asking again replaces a failure or a waiting
    /// code with the new one.
    @MainActor
    func testQuickConnectSaysWhyThereIsNoCodeAndANewCodeReplacesTheOld() async {
        let flow = CodeSignIn()
        let server = "https://media.example.test/jellyfin"

        let off = stubbedConnection(signedIn: false) { request in
            if request.url!.path == "/jellyfin/QuickConnect/Enabled" { return (200, false) }
            return (404, [:])
        }
        flow.startQuickConnect(serverURL: server, connection: off) { _ in nil }
        await waitUntil { flow.code != nil || flow.failure != nil }
        XCTAssertEqual(flow.phase, .failed((JellyfinError.quickConnectDisabled as Error).localizedDescription))
        XCTAssertNil(flow.code)
        XCTAssertTrue(flow.canCancel)

        let notJellyfin = stubbedConnection(signedIn: false) { _ in (404, [:]) }
        flow.startQuickConnect(serverURL: server, connection: notJellyfin) { _ in nil }
        XCTAssertEqual(flow.phase, .starting, "Asking again clears the failure")
        await waitUntil { flow.code != nil || flow.failure != nil }
        XCTAssertEqual(flow.failure, (JellyfinError.quickConnectUnavailable as Error).localizedDescription)

        func offering(_ code: String) -> JellyfinConnection {
            stubbedConnection(signedIn: false) { request in
                switch request.url!.path {
                case "/jellyfin/QuickConnect/Enabled": return (200, true)
                case "/jellyfin/QuickConnect/Initiate": return (200, ["Code": code, "Secret": "secret-\(code)"])
                default: return (404, [:])
                }
            }
        }
        flow.startQuickConnect(serverURL: server, connection: offering("123456")) { _ in nil }
        await waitUntil { flow.code != nil || flow.failure != nil }
        XCTAssertEqual(flow.code, "123456")

        flow.startQuickConnect(serverURL: server, connection: offering("654321")) { _ in nil }
        XCTAssertEqual(flow.phase, .starting, "A replaced code leaves the screen at once")
        XCTAssertNil(flow.code)
        await waitUntil { flow.code != nil || flow.failure != nil }
        XCTAssertEqual(flow.phase, .waiting(code: "654321"))
        flow.cancel()
        XCTAssertEqual(flow.phase, .idle)
    }

    // MARK: - PlaybackInfo answers

    /// A PlaybackInfo answer as the servers send it, decoded from JSON. Only
    /// the media source that was asked for is read, and `ErrorCode: null`
    /// isn't an error.
    func testAPlaybackInfoAnswerIsReadForTheSourceThatWasAskedFor() throws {
        let json = #"""
        {"MediaSources":[
          {"Id":"other","SupportsDirectPlay":true,"SupportsTranscoding":true,"MediaStreams":[]},
          {"Id":"source","SupportsDirectPlay":false,"SupportsTranscoding":true,
           "TranscodingUrl":"/videos/1/master.m3u8?SubtitleStreamIndex=3&SubtitleMethod=Encode",
           "MediaStreams":[{"Type":"Video","Index":0,"Codec":"hevc"},{"Type":"Subtitle","Index":3,"Codec":"PGSSUB","DeliveryMethod":"Encode"}]}
        ],"PlaySessionId":"play-1","ErrorCode":null}
        """#
        let info = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])

        let offer = try XCTUnwrap(ServerSubtitleBurnIn.Offer(info, sourceID: "source"))
        XCTAssertEqual(offer.playSessionID, "play-1")
        XCTAssertFalse(offer.direct)
        XCTAssertEqual(offer.transcodingURL, "/videos/1/master.m3u8?SubtitleStreamIndex=3&SubtitleMethod=Encode")
        XCTAssertEqual(offer.mediaStreams.count, 2)
        XCTAssertEqual(offer.playable["Id"] as? String, "source")
        XCTAssertTrue(ServerSubtitleBurnIn.confirms(3, transcodingURL: offer.transcodingURL, mediaStreams: offer.mediaStreams))

        let other = try XCTUnwrap(ServerSubtitleBurnIn.Offer(info, sourceID: "other"))
        XCTAssertTrue(other.direct)
        XCTAssertNil(other.transcodingURL)
        XCTAssertTrue(other.mediaStreams.isEmpty)
        XCTAssertNil(ServerSubtitleBurnIn.Offer(info, sourceID: "Source"), "IDs match exactly")
        XCTAssertNil(ServerSubtitleBurnIn.Offer(info, sourceID: "missing"))
    }

    func testAnAnswerWithAnErrorOrWithoutAPlaySessionIsNoOffer() {
        let sources: [[String: Any]] = [["Id": "source", "SupportsDirectPlay": true]]
        XCTAssertNotNil(ServerSubtitleBurnIn.Offer(["MediaSources": sources, "PlaySessionId": "play"], sourceID: "source"))
        for code in ["NoCompatibleStream", "NotAllowed", "RateLimitExceeded"] {
            XCTAssertNil(ServerSubtitleBurnIn.Offer(
                ["MediaSources": sources, "PlaySessionId": "play", "ErrorCode": code], sourceID: "source"), code)
        }
        XCTAssertNotNil(ServerSubtitleBurnIn.Offer(
            ["MediaSources": sources, "PlaySessionId": "play", "ErrorCode": NSNull()], sourceID: "source"))
        XCTAssertNil(ServerSubtitleBurnIn.Offer(["MediaSources": sources], sourceID: "source"))
        XCTAssertNil(ServerSubtitleBurnIn.Offer(["MediaSources": sources, "PlaySessionId": 12], sourceID: "source"))
        XCTAssertNil(ServerSubtitleBurnIn.Offer(["MediaSources": sources, "PlaySessionId": NSNull()], sourceID: "source"))
        XCTAssertNil(ServerSubtitleBurnIn.Offer(["PlaySessionId": "play"], sourceID: "source"))
        XCTAssertNil(ServerSubtitleBurnIn.Offer(["MediaSources": [[String: Any]](), "PlaySessionId": "play"], sourceID: "source"))
        XCTAssertNil(ServerSubtitleBurnIn.Offer([:], sourceID: "source"))

        // A source that doesn't say it direct plays doesn't, and has nothing to transcode from either.
        let silent = ServerSubtitleBurnIn.Offer(["MediaSources": [["Id": "source"]], "PlaySessionId": "play"], sourceID: "source")
        XCTAssertEqual(silent?.direct, false)
        XCTAssertNil(silent?.transcodingURL)
        XCTAssertEqual(silent?.mediaStreams.isEmpty, true)
    }

    // MARK: - Helpers

    private func stubbedConnection(signedIn: Bool = true,
                                   _ handler: @escaping (URLRequest) throws -> (Int, Any)) -> JellyfinConnection {
        BacklogRequestStub.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BacklogRequestStub.self]
        let session = URLSession(configuration: configuration)
        self.session?.invalidateAndCancel()
        self.session = session
        return JellyfinConnection(serverURL: "https://media.example.test/jellyfin", token: signedIn ? "test-token" : nil,
                                  userID: signedIn ? user : nil, identity: nil, sessionOverride: session)
    }

    /// Waits for `condition`, checked on the main actor between the flow's
    /// own steps, and gives up after `timeout` so a broken flow fails its
    /// assertions instead of hanging the run.
    @MainActor
    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// Request details gathered from the stub's thread while requests run side
/// by side.
private final class RecordedPaths: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []

    func append(_ value: String) { lock.lock(); defer { lock.unlock() }; values.append(value) }
    var inOrder: [String] { lock.lock(); defer { lock.unlock() }; return values }
    var sorted: [String] { inOrder.sorted() }
}

private final class BacklogRequestStub: URLProtocol {
    // Read and written only while `lock` is held. Not a `Mutex`, because the
    // handler is a test's closure returning `Any`, which isn't Sendable.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedHandler: ((URLRequest) throws -> (Int, Any))?
    static var handler: ((URLRequest) throws -> (Int, Any))? {
        get { lock.lock(); defer { lock.unlock() }; return storedHandler }
        set { lock.lock(); defer { lock.unlock() }; storedHandler = newValue }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            // A request still in flight after its test's tearDown cleared the
            // handler fails on its own instead of asserting into the next test.
            guard let handler = Self.handler else { throw URLError(.cancelled) }
            let (status, body) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            let data = try JSONSerialization.data(withJSONObject: body, options: [.fragmentsAllowed])
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}
