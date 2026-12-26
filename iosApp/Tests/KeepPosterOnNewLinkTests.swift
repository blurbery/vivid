import SwiftUI
import Synchronization
import UIKit
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Silo signs its artwork links again on every refresh. A picture already on
/// screen stays up while the new link loads, and only then: anything else
/// about the artwork changing still clears it.
final class KeepPosterOnNewLinkTests: XCTestCase {
    private static let old = request("version=1&exp=100&sig=old")
    private static let renewed = request("version=1&exp=200&sig=new")

    override func setUp() {
        super.setUp()
        RenewedLinkStub.reset()
    }

    func testOnlyANewSignatureIsARenewal() {
        XCTAssertTrue(Self.renewed.isRenewal(of: Self.old))
        for (what, other) in Self.otherArtwork {
            XCTAssertFalse(other.isRenewal(of: Self.old), what)
            XCTAssertFalse(Self.old.isRenewal(of: other), what)
        }
        let unsigned = Self.request("version=1")
        XCTAssertFalse(unsigned.isRenewal(of: unsigned), "An unsigned link has no signature to renew")
    }

    /// The view keeps the one picture it had until the new one is decoded,
    /// then lets go of it.
    @MainActor
    func testThePictureStaysUpUntilItsNewLinkHasLoaded() async throws {
        let pipeline = useStubPipeline()
        RenewedLinkStub.answer { url, _ in (200, url.query?.contains("sig=new") == true ? 16 : 8) }
        let poster = Poster(Self.old)
        let window = try await show(PosterView(poster: poster))
        defer { window.isHidden = true }
        try await waitUntil("The first picture shows") { poster.frames.last == "8" }
        weak var firstPicture: UIImage?
        firstPicture = pipeline.cache[Self.old]?.image
        XCTAssertNotNil(firstPicture)

        pipeline.debugSuspendDecoding(true)
        defer { pipeline.debugSuspendDecoding(false) }
        poster.change(to: Self.renewed)
        // As an Apple TV Home row does when a card's link changes.
        pipeline.cache.removeCachedImage(for: Self.old, caches: .memory)
        try await waitUntil("The new link was asked for") { RenewedLinkStub.count(Self.renewed.url) == 1 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(Set(poster.frames), ["8"], "The picture never goes blank while the new link loads")

        pipeline.debugSuspendDecoding(false)
        try await waitUntil("The new link's picture shows") { poster.frames.last == "16" }
        XCTAssertFalse(poster.frames.contains("blank"))
        // If focus is looked up while the picture changes, SwiftUI keeps the
        // old one until the next lookup. On Apple TV any press of the remote
        // makes one, so this does too.
        try await waitUntil("The first picture is let go") {
            #if os(tvOS)
            if firstPicture != nil {
                window.setNeedsFocusUpdate()
                window.updateFocusIfNeeded()
            }
            #endif
            return firstPicture == nil
        }
    }

    /// Changed artwork, and a reused view that now draws another title.
    @MainActor
    func testOtherArtworkNeverShowsThePictureBeforeIt() async throws {
        let pipeline = useStubPipeline()
        let poster = Poster(Self.old)
        let window = try await show(PosterView(poster: poster))
        defer { window.isHidden = true }
        try await waitUntil("The first picture shows") { poster.frames.last == "8" }
        pipeline.debugSuspendDecoding(true)
        defer { pipeline.debugSuspendDecoding(false) }
        for (what, other) in Self.otherArtwork {
            poster.change(to: other)
            try await waitUntil("\(what) was drawn") { !poster.frames.isEmpty }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(Set(poster.frames), ["blank"], what)
            // Still decoded in memory, so it's back at once.
            poster.change(to: Self.old)
            try await waitUntil("The first picture is back") { poster.frames.last == "8" }
        }
    }

    /// An outage during a refresh leaves the picture up, and the new link is
    /// still asked for again when the connection returns. Uses up all the
    /// app's retries once, without the waits between them.
    @MainActor
    func testANewLinkThatFailsKeepsThePictureAndStillRecovers() async throws {
        useStubPipeline().debugRecoveryDelays = VividImageRetry.recoveryDelays.map { _ in .zero }
        RenewedLinkStub.answer { url, attempt in
            guard url.query?.contains("sig=new") == true else { return (200, 8) }
            return attempt > 4 ? (200, 16) : (503, 0)
        }
        let poster = Poster(Self.old)
        let window = try await show(PosterView(poster: poster))
        defer { window.isHidden = true }
        try await waitUntil("The first picture shows") { poster.frames.last == "8" }

        poster.change(to: Self.renewed)
        try await waitUntil("The retries were used up") { poster.frames.last == "8 failed" }
        XCTAssertEqual(RenewedLinkStub.count(Self.renewed.url), 4)

        NotificationCenter.default.post(name: .vividConnectionReturned, object: nil)
        try await waitUntil("The new link's picture shows") { poster.frames.last == "16" }
        XCTAssertEqual(RenewedLinkStub.count(Self.renewed.url), 5)
        XCTAssertFalse(poster.frames.contains { $0.hasPrefix("blank") })
    }

    /// The view doesn't hear of a move to another of the server's addresses,
    /// so a failure there has to clear the picture from the address left.
    @MainActor
    func testAFailureAtAnotherAddressClearsThePicture() async throws {
        _ = useStubPipeline()
        RenewedLinkStub.answer { url, _ in url.query?.contains("sig=new") == true ? (404, 0) : (200, 8) }
        let moved = Self.request("version=1&exp=200&sig=new", path: "/moved/poster")
        for (address, expected) in [(nil, "8 failed"), (moved, "blank failed")] {
            let poster = Poster(Self.old)
            let window = try await show(PosterView(poster: poster))
            defer { window.isHidden = true }
            try await waitUntil("The first picture shows") { poster.frames.last == "8" }
            poster.requestInUse = address
            poster.change(to: Self.renewed)
            try await waitUntil("The new link failed") { poster.frames.last?.hasSuffix(" failed") == true }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(poster.frames.last, expected)
            XCTAssertEqual(poster.frames.first, "8", "The picture stays up until the load fails")
        }
        XCTAssertEqual(RenewedLinkStub.count(moved.url), 1)
    }

    // MARK: - Helpers

    private static func request(_ query: String, path: String = "/poster", scope: String = "renewal-test") -> VividImageRequest {
        VividImageRequest(exactURL: URL(string: "https://renewed-link.invalid\(path)?\(query)")!, cacheScope: scope)
    }

    /// Requests `old`'s picture must never stand in for, each with a new
    /// signature too.
    private static var otherArtwork: [(String, VividImageRequest)] {
        let signature = "exp=200&sig=new"
        var resized = renewed
        resized.thumbnail = .init(size: CGSize(width: 4, height: 4), unit: .pixels, contentMode: .aspectFill)
        var softened = renewed
        softened.softening = 0.05
        var trimmed = renewed
        trimmed.trimsTransparentEdges = true
        return [
            ("Another title", request("version=1&\(signature)", path: "/another")),
            ("A replaced poster", request("version=2&\(signature)")),
            ("Another profile", request("version=1&\(signature)", scope: "renewal-test-other")),
            ("An unsigned link", request("version=1")),
            ("Another size", resized),
            ("A covered still", softened),
            ("A trimmed logo", trimmed),
        ]
    }

    /// The request a view draws, and what it has drawn since that changed:
    /// the picture's width in pixels, or "blank".
    @MainActor
    @Observable
    fileprivate final class Poster {
        private(set) var request: VividImageRequest
        @ObservationIgnored private(set) var frames: [String] = []
        /// What `request` becomes at the server's address in use, once that
        /// has moved. Not observed, as the app's isn't.
        @ObservationIgnored var requestInUse: VividImageRequest?

        init(_ request: VividImageRequest) { self.request = request }

        func change(to request: VividImageRequest) {
            frames = []
            self.request = request
        }

        func drew(_ state: VividImageState) {
            let picture = state.pixelSize.map { "\(Int($0.width))" } ?? "blank"
            frames.append(state.error == nil ? picture : picture + " failed")
        }
    }

    /// Drawn as Apple TV's artwork is, without keeping other sizes.
    private struct PosterView: View {
        let poster: Poster

        var body: some View {
            VividLazyImage(request: poster.request, transaction: Transaction(animation: nil),
                           currentRequest: { poster.requestInUse ?? $0 }) { state in
                let _ = poster.drew(state)
                if let image = state.image { image.resizable() } else { Color.clear }
            }
            .frame(width: 40, height: 60)
        }
    }

    /// The view under test loads through the app's own pipeline.
    private func useStubPipeline() -> VividImagePipeline {
        let app = VividImagePipeline.shared
        let pipeline = VividImagePipeline(diskCapacity: 0, sessionConfiguration: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [RenewedLinkStub.self]
            return configuration
        })
        VividImagePipeline.shared = pipeline
        addTeardownBlock { VividImagePipeline.shared = app }
        return pipeline
    }

    /// These tests can run soon after launch, before the app has its scene.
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

/// Answers each link with a status and a square PNG of a chosen width, and
/// counts the requests. Nothing may be stored, so every link is asked for.
private final class RenewedLinkStub: URLProtocol {
    typealias Answer = @Sendable (_ url: URL, _ attempt: Int) -> (status: Int, width: Int)
    private struct State {
        var answer: Answer = { _, _ in (200, 8) }
        var counts: [URL: Int] = [:]
    }
    private static let state = Mutex(State())

    static func reset() { state.withLock { $0 = State() } }
    static func answer(_ answer: @escaping Answer) { state.withLock { $0.answer = answer } }
    static func count(_ url: URL) -> Int { state.withLock { $0.counts[url] ?? 0 } }

    private static func png(width: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: width, height: width)
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "renewed-link.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let (answer, attempt) = Self.state.withLock { state in
            state.counts[url, default: 0] += 1
            return (state.answer, state.counts[url]!)
        }
        let (status, width) = answer(url, attempt)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                       headerFields: ["Cache-Control": "no-store", "Content-Type": "image/png"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: status == 200 ? Self.png(width: width) : Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
