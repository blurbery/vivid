import SwiftUI
import Synchronization
import UIKit
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Artwork that failed while the server or the network was away: what brings
/// it back while the app stays open, and what the Spotlight does meanwhile.
final class ArtworkAfterOutageTests: XCTestCase {
    override func setUp() {
        super.setUp()
        OutageStub.reset()
    }

    // MARK: - The signal

    /// On a monitor of the test's own, so nothing here can ask a signed-in
    /// server anything or move it to another address.
    @MainActor
    func testConnectionReturnIsAnnouncedOncePerOutage() {
        let events = Events()
        let monitor = ConnectionMonitor(effects: .init(
            checkRoutes: {}, reportServerReachable: { _ in }, connectionReturned: { events.add("returned") }
        ), probe: { false })

        monitor.noteServerResponded()
        monitor.noteServerUnreachable()
        monitor.noteServerResponded()
        XCTAssertEqual(events.all, [], "A reply while online, or after one failure, ends no outage")

        for outage in 1...2 {
            monitor.noteServerUnreachable()
            monitor.noteServerUnreachable()
            XCTAssertTrue(monitor.isOffline)
            monitor.noteServerResponded()
            monitor.noteServerResponded()
            XCTAssertEqual(events.all.count, outage)
        }
    }

    @MainActor
    func testAnAnnouncementIsCountedAndPosted() {
        let posted = expectation(forNotification: .vividConnectionReturned, object: nil)
        let before = VividConnectionReturn.count
        VividConnectionReturn.announce()
        XCTAssertGreaterThan(VividConnectionReturn.count, before)
        wait(for: [posted], timeout: 1)
    }

    // MARK: - Retry rules

    /// The signal finds no error to act on while the last try is still
    /// failing, so the retries themselves have to notice it.
    func testRetriesStartAgainWhenTheConnectionReturnsDuringTheLastTry() async throws {
        var attempts = 0
        let value = try await VividImageRetry.recover(
            reconnects: { attempts >= 3 ? 1 : 0 }, delays: [.milliseconds(1), .milliseconds(1)]
        ) {
            attempts += 1
            if attempts < 5 { throw URLError(.networkConnectionLost) }
            return "poster"
        }
        XCTAssertEqual(value, "poster")
        XCTAssertEqual(attempts, 5)
    }

    func testAReconnectBeforeTheLastTryDoesNotExtendTheRetries() async {
        var attempts = 0
        do {
            _ = try await VividImageRetry.recover(
                reconnects: { attempts >= 1 ? 1 : 0 }, delays: [.milliseconds(1), .milliseconds(1)]
            ) { () -> Int in
                attempts += 1
                throw VividImageHTTPError(statusCode: 503)
            }
            XCTFail("Expected the retries to end")
        } catch { XCTAssertEqual(attempts, 3) }
    }

    // MARK: - Artwork on screen

    /// Uses up all the app's retries once, without the waits between them, for
    /// every kind of view together, then reconnects without leaving the app.
    @MainActor
    func testOnlyFailedArtworkOnScreenIsAskedForAgainWhenTheConnectionReturns() async throws {
        let pipeline = useStubPipeline()
        pipeline.debugRecoveryDelays = VividImageRetry.recoveryDelays.map { _ in .zero }
        OutageStub.answer { path, _ in ["/loaded", "/new-address"].contains(path) ? 200 : path == "/missing" ? 404 : 503 }
        let shown = Events()
        let address = Address("/old-address")
        let spotlight = Events()
        let window = try await show(VStack {
            ForEach(["/poster", "/loaded", "/missing"], id: \.self) { path in
                VividLazyImage(request: VividImageRequest(url: OutageStub.url(path), cacheScope: "outage-test"),
                               transaction: Transaction(animation: nil)) { state in
                    if state.image != nil { Color.green.onAppear { shown.add(path) } } else { Color.clear }
                }
            }
            VividLazyImage(request: VividImageRequest(url: OutageStub.url("/old-address"), cacheScope: "outage-test"),
                           transaction: Transaction(animation: nil),
                           currentRequest: { $0.replacingURL(OutageStub.url(address.path)) }) { state in
                if state.image != nil { Color.green.onAppear { shown.add("moved") } } else { Color.clear }
            }
            TVSpotlightBackdropImage(url: OutageStub.url("/backdrop").absoluteString, size: CGSize(width: 80, height: 45),
                                     onReady: { spotlight.add("ready") }, onLayout: { _, _ in spotlight.add("shown") })
        })
        defer { window.isHidden = true }

        try await waitUntil("The retries were used up") {
            OutageStub.count("/poster") == 4 && OutageStub.count("/backdrop") == 4 && OutageStub.count("/old-address") == 4
        }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(spotlight.all, ["ready"], "Ready once, at the first failure")
        // The real waits from here on: the counts below are taken before the
        // next retry.
        pipeline.debugRecoveryDelays = nil

        // The server answers again, for one view at another of its addresses.
        address.path = "/new-address"
        // The connection flaps, and the first try after it fails too.
        for _ in 1...3 { NotificationCenter.default.post(name: .vividConnectionReturned, object: nil) }
        try await waitUntil("The failed views asked again") {
            OutageStub.count("/poster") == 5 && OutageStub.count("/backdrop") == 5
        }
        XCTAssertEqual(OutageStub.count("/missing"), 1, "A permanent failure isn't asked for again")
        try await waitUntil("The view whose server moved shows its artwork") { shown.all.contains("moved") }
        XCTAssertEqual(OutageStub.count("/old-address"), 4, "The address that went away isn't asked again")
        XCTAssertEqual(OutageStub.count("/new-address"), 1)

        // Coming to the front while those loads are going adds no requests.
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.post(name: .vividConnectionReturned, object: nil)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(OutageStub.count("/poster"), 5)
        XCTAssertEqual(OutageStub.count("/backdrop"), 5)

        OutageStub.answer { path, _ in path == "/missing" ? 404 : 200 }
        try await waitUntil("The poster arrived") { shown.all.contains("/poster") }
        // The backdrop may go through Vision before it shows, which can be slow
        // on a busy CI machine. CI ends a test at 60 seconds.
        try await waitUntil("The Spotlight picture arrived", timeout: 40) { spotlight.all.contains("shown") }
        XCTAssertEqual(spotlight.all, ["ready", "shown"], "The late picture doesn't report ready again")

        NotificationCenter.default.post(name: .vividConnectionReturned, object: nil)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(OutageStub.count("/poster"), 6)
        XCTAssertEqual(OutageStub.count("/backdrop"), 6)
        XCTAssertEqual(OutageStub.count("/loaded"), 1, "Artwork without an error does nothing")
    }

    #if os(tvOS)
    /// A slide is ready at the first failure of its picture and logo, as it
    /// always was, and both are still asked for again afterwards.
    @MainActor
    func testSpotlightSlideIsReadyAtTheFirstFailureAndItsLogoStillArrives() async throws {
        useStubPipeline()
        OutageStub.answer { path, attempt in path == "/logo" && attempt > 1 ? 200 : 503 }
        let item = try JSONDecoder().decode(SectionItem.self, from: Data("""
        {"contentId":"outage-test","type":"movie","title":"Test Film",
         "backdropUrl":"\(OutageStub.url("/slide").absoluteString)","logoUrl":"\(OutageStub.url("/logo").absoluteString)"}
        """.utf8))
        let events = Events()
        let slide = TVHomeSpotlightSlide(item: item, rowID: "row", rowTitle: "Row")
        let window = try await show(TVHomeSpotlightArtwork(slide: slide, zoomSourceID: "outage-test", onReady: {
            events.add("ready after \(OutageStub.count("/logo")) logo request")
        }))
        defer { window.isHidden = true }

        try await waitUntil("The logo was asked for again") { OutageStub.count("/logo") == 2 }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(events.all, ["ready after 1 logo request"])
        XCTAssertEqual(OutageStub.count("/logo"), 2)
    }
    #endif

    // MARK: - Recovery for a view that draws its own artwork

    @MainActor
    func testFirstFailureIsReportedOnceBeforeTheImageArrives() async throws {
        OutageStub.answer { _, attempt in attempt == 1 ? 503 : 200 }
        let events = Events()
        let image = try await makePipeline().recoveredImage(for: { Self.request("/first") }, onFirstFailure: {
            events.add("failed after \(OutageStub.count("/first"))")
        })
        XCTAssertNotNil(image.cgImage)
        XCTAssertEqual(events.all, ["failed after 1"])
        XCTAssertEqual(OutageStub.count("/first"), 2)
    }

    @MainActor
    func testPermanentFailureIsReportedAndNotRetried() async {
        OutageStub.answer { _, _ in 404 }
        let events = Events()
        do {
            _ = try await makePipeline().recoveredImage(for: { Self.request("/gone") }, onFirstFailure: { events.add("failed") })
            XCTFail("Expected failure")
        } catch { XCTAssertEqual((error as? VividImageHTTPError)?.statusCode, 404) }
        XCTAssertEqual(events.all, ["failed"])
        XCTAssertEqual(OutageStub.count("/gone"), 1)
    }

    @MainActor
    func testCancellingStopsTheRecovery() async throws {
        OutageStub.answer { _, _ in 503 }
        let pipeline = makePipeline()
        let events = Events()
        let load = Task { @MainActor in
            _ = try await pipeline.recoveredImage(for: { Self.request("/cancelled") }, onFirstFailure: { events.add("failed") })
        }
        try await waitUntil("The first try failed") { events.all == ["failed"] }
        load.cancel()
        do {
            try await load.value
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
        try await Task.sleep(for: .milliseconds(2_500))
        XCTAssertEqual(OutageStub.count("/cancelled"), 1)
        XCTAssertEqual(events.all, ["failed"])
    }

    @MainActor
    func testRecoveryStopsWhenTheAccountChanges() async {
        OutageStub.answer { _, _ in 503 }
        var scope = "first-account"
        do {
            _ = try await makePipeline().recoveredImage(
                for: { Self.request("/account", scope: scope) }, onFirstFailure: { scope = "second-account" }
            )
            XCTFail("Expected the recovery to stop")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(OutageStub.count("/account"), 1)
    }

    /// Another of the server's addresses is a different link: a retry uses
    /// the one in use by then, and an image from one left meanwhile isn't
    /// returned.
    @MainActor
    func testLateImageFromAnEarlierAddressIsNotUsed() async throws {
        OutageStub.answer { path, _ in path == "/home" ? 503 : 200 }
        var asked = 0
        // The scope, the first try, the retry, then a move while it loads.
        let paths = ["/home", "/home", "/away", "/tunnel"]
        _ = try await makePipeline().recoveredImage(for: {
            defer { asked += 1 }
            return Self.request(paths[min(asked, paths.count - 1)])
        }, onFirstFailure: {})
        XCTAssertEqual(paths.dropFirst().map(OutageStub.count), [1, 1, 1])
    }

    /// A load started by a reconnect hasn't failed yet itself, so the check
    /// can't wait for a failure.
    @MainActor
    func testFirstImageFromAnEarlierAddressIsNotUsed() async throws {
        var asked = 0
        // The scope, the first try, then a move while it loads.
        let paths = ["/before", "/before", "/after"]
        let events = Events()
        _ = try await makePipeline().recoveredImage(for: {
            defer { asked += 1 }
            return Self.request(paths[min(asked, paths.count - 1)])
        }, onFirstFailure: { events.add("failed") })
        XCTAssertEqual(OutageStub.count("/before"), 1)
        XCTAssertEqual(OutageStub.count("/after"), 1)
        XCTAssertEqual(events.all, [], "A move isn't a failure")
    }

    @MainActor
    func testFirstImageForAnEarlierAccountIsNotUsed() async {
        var asked = 0
        let events = Events()
        do {
            _ = try await makePipeline().recoveredImage(for: {
                defer { asked += 1 }
                return Self.request("/switched", scope: asked < 2 ? "first-account" : "second-account")
            }, onFirstFailure: { events.add("failed") })
            XCTFail("Expected the image to be dropped")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(OutageStub.count("/switched"), 1)
        XCTAssertEqual(events.all, ["failed"], "The slide still settles on what it has")
    }

    /// An ordinary image view's first load shows what it asked for, as before.
    @MainActor
    func testAnOrdinaryFirstLoadIsNotRepeatedAfterAMove() async throws {
        var asked = 0
        _ = try await makePipeline().recoveredImage(for: {
            defer { asked += 1 }
            return Self.request(asked < 2 ? "/trusted" : "/unused")
        }, trustsFirstTry: true)
        XCTAssertEqual(OutageStub.count("/trusted"), 1)
        XCTAssertEqual(OutageStub.count("/unused"), 0)
    }

    // MARK: - Helpers

    /// Where a server's requests go, changed by a test. A class, so changing
    /// it redraws nothing.
    @MainActor
    private final class Address {
        var path: String
        init(_ path: String) { self.path = path }
    }

    @MainActor
    private final class Events {
        private(set) var all: [String] = []
        func add(_ event: String) { all.append(event) }
    }

    private static func request(_ path: String, scope: String = "outage-test") -> VividImageRequest {
        VividImageRequest(url: OutageStub.url(path), cacheScope: scope)
    }

    private func makePipeline() -> VividImagePipeline {
        VividImagePipeline(diskCapacity: 0, sessionConfiguration: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [OutageStub.self]
            return configuration
        })
    }

    /// The views under test load through the app's own pipeline.
    @discardableResult
    private func useStubPipeline() -> VividImagePipeline {
        let app = VividImagePipeline.shared
        let pipeline = makePipeline()
        VividImagePipeline.shared = pipeline
        addTeardownBlock { VividImagePipeline.shared = app }
        return pipeline
    }

    /// These tests run soon after launch, before the app may have its scene.
    @MainActor
    private func show(_ content: some View) async throws -> UIWindow {
        func scene() -> UIWindowScene? { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first }
        try await waitUntil("The app has a scene") { scene() != nil }
        let window = UIWindow(windowScene: try XCTUnwrap(scene()))
        window.rootViewController = UIHostingController(rootView: content)
        window.makeKeyAndVisible()
        return window
    }

    @MainActor
    private func waitUntil(_ what: String, timeout: Double = 20, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out: \(what)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// Answers artwork requests with a status chosen by path and attempt, and
/// counts them. A 200 carries a small PNG.
private final class OutageStub: URLProtocol {
    typealias Answer = @Sendable (_ path: String, _ attempt: Int) -> Int
    private struct State {
        var answer: Answer = { _, _ in 200 }
        var counts: [String: Int] = [:]
    }
    private static let state = Mutex(State())
    private static let png = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
        UIColor.red.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    }

    static func reset() { state.withLock { $0 = State() } }
    static func answer(_ answer: @escaping Answer) { state.withLock { $0.answer = answer } }
    static func count(_ path: String) -> Int { state.withLock { $0.counts[path] ?? 0 } }
    static func url(_ path: String) -> URL { URL(string: "https://outage.invalid" + path)! }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "outage.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let (answer, attempt) = Self.state.withLock { state in
            state.counts[url.path, default: 0] += 1
            return (state.answer, state.counts[url.path]!)
        }
        let status = answer(url.path, attempt)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                       headerFields: ["Cache-Control": "no-store", "Content-Type": "image/png"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: status == 200 ? Self.png : Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
