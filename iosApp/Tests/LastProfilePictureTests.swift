import os
import UIKit
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A saved profile keeps the picture link from when it was last open, and
/// the link expires. Its last saved picture must still show, and no other
/// artwork may be used that way.
final class LastProfilePictureTests: XCTestCase {
    private static let scopePrefix = "test-last-picture-"
    private static let now = 1_800_000_000
    private static let picture = "https://last-picture.invalid/api/v2/artwork/profile-avatars/7/kim/aaaa/w256.webp"
    private static let otherPicture = "https://last-picture.invalid/api/v2/artwork/profile-avatars/7/kim/bbbb/w256.webp"
    private let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: TimeInterval(LastProfilePictureTests.now)))
    private var scope = ""
    private var opened: [(pipeline: VividImagePipeline, scope: String)] = []

    /// Each test has scopes of its own. A cache's folder can't be removed
    /// while it is open, so those an earlier run left go here.
    override class func setUp() {
        super.setUp()
        guard let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("com.vivid.app.artwork/v2", isDirectory: true),
              let scopes = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        else { return }
        for scope in scopes where scope.hasPrefix(scopePrefix) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(scope, isDirectory: true))
        }
    }

    override func setUp() {
        super.setUp()
        PictureServer.reset()
        scope = Self.scopePrefix + UUID().uuidString
    }

    override func tearDown() {
        for (pipeline, scope) in opened { pipeline.cache.responses(for: scope).removeAllCachedResponses() }
        opened = []
        super.tearDown()
    }

    /// A pipeline over this test's scope. Each call opens the disk cache
    /// again, as a relaunch does.
    private func makePipeline() -> VividImagePipeline {
        let pipeline = VividImagePipeline(diskCapacity: 64 * 1024 * 1024, now: { [clock] in clock.withLock { $0 } }) {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [PictureServer.self]
            return configuration
        }
        opened.append((pipeline, scope))
        return pipeline
    }

    private func advance(hours: Double) { clock.withLock { $0 += hours * 3600 } }

    /// `link` signed to work for `hours` from the start of the test.
    private func request(
        _ link: String = picture, expiresAfter hours: Int, signature: String = "first", scope: String? = nil, keepsLastCopy: Bool = true
    ) -> VividImageRequest {
        let url = URL(string: "\(link)?exp=\(Self.now + hours * 3600)&sig=\(signature)")!
        var request = VividImageRequest(exactURL: url, cacheScope: scope ?? self.scope)
        request.keepsLastCopy = keepsLastCopy
        return request
    }

    /// Saves `body` as the picture, with a copy that is stale in an hour.
    private func save(_ body: String = "picture", as request: VividImageRequest, in pipeline: VividImagePipeline) async throws {
        PictureServer.answer(.body(body))
        let data = try await pipeline.data(for: request)
        XCTAssertEqual(data, Data(body.utf8))
        try await waitForRelaunch(toFind: true, request)
        PictureServer.forgetRequests()
    }

    /// `URLCache` writes and removes a moment after its call returns, so this
    /// waits until a disk cache opened afresh has, or no longer has, the
    /// picture.
    private func waitForRelaunch(toFind expected: Bool, _ request: VividImageRequest) async throws {
        for _ in 0..<200 {
            if makePipeline().cache.containsData(for: request) == expected { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("The disk never caught up")
    }

    private func status(of request: VividImageRequest, in pipeline: VividImagePipeline) async -> Int? {
        do {
            _ = try await pipeline.data(for: request)
            return nil
        } catch {
            return (error as? VividImageHTTPError)?.statusCode ?? -1
        }
    }

    // MARK: The last picture

    func testAnExpiredLinkShowsTheLastPictureWithoutARequest() async throws {
        let link = request(expiresAfter: 24)
        try await save(as: link, in: makePipeline())
        advance(hours: 24 * 60)
        PictureServer.answer(.status(403))
        let data = try await makePipeline().data(for: link)
        XCTAssertEqual(data, Data("picture".utf8))
        XCTAssertEqual(PictureServer.requests.count, 0)
    }

    func testAnUnreachableServerShowsTheLastPicture() async throws {
        let link = request(expiresAfter: 72)
        try await save(as: link, in: makePipeline())
        advance(hours: 2)
        for answer in [PictureServer.Answer.failure(.secureConnectionFailed), .status(503), .status(522)] {
            PictureServer.answer(answer)
            let data = try await makePipeline().data(for: link)
            XCTAssertEqual(data, Data("picture".utf8), "\(answer)")
        }
        XCTAssertEqual(PictureServer.requests.count, 3)
    }

    /// The same link and copy, asked for as any other artwork is.
    func testOtherArtworkStillNeedsTheServer() async throws {
        let link = request(expiresAfter: 24)
        let strict = request(expiresAfter: 24, keepsLastCopy: false)
        XCTAssertNotEqual(strict, link)
        XCTAssertNotEqual(strict.key, link.key)
        XCTAssertFalse(VividImageRequest(url: link.url).keepsLastCopy)
        let pipeline = makePipeline()
        try await save(as: link, in: pipeline)
        advance(hours: 48)
        PictureServer.answer(.status(403))
        let refused = await status(of: strict, in: pipeline)
        XCTAssertEqual(refused, 403)
        PictureServer.answer(.status(503))
        let unavailable = await status(of: strict, in: pipeline)
        XCTAssertEqual(unavailable, 503)
    }

    func testARenewedLinkTakesTheServersPicture() async throws {
        try await save("old", as: request(expiresAfter: 24), in: makePipeline())
        advance(hours: 48)
        PictureServer.answer(.body("new"))
        let renewed = request(expiresAfter: 72, signature: "second")
        let data = try await makePipeline().data(for: renewed)
        XCTAssertEqual(data, Data("new".utf8))
        XCTAssertEqual(PictureServer.requests, [renewed.url])
    }

    // MARK: What is never kept

    func testAPictureTheServerHasRemovedIsNotKept() async throws {
        for code in [404, 410] {
            let link = request(expiresAfter: 24, scope: Self.scopePrefix + UUID().uuidString)
            let pipeline = makePipeline()
            opened.append((pipeline, link.cacheScope))
            try await save(as: link, in: pipeline)
            advance(hours: 2)
            PictureServer.answer(.status(code))
            let removed = await status(of: link, in: pipeline)
            XCTAssertEqual(removed, code)
            XCTAssertFalse(pipeline.cache.containsData(for: link))
            // Nor does it come back once the link has expired as well.
            advance(hours: 48)
            let later = await status(of: link, in: pipeline)
            XCTAssertEqual(later, code)
            clock.withLock { $0 = Date(timeIntervalSince1970: TimeInterval(Self.now)) }
        }
    }

    /// Decoded copies go too, at every size and as the card warm keeps them,
    /// and a decode that was waiting doesn't put one back.
    func testARemovedPictureLeavesNothingDecoded() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let png = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32), format: format).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        func sized(_ size: Float, _ request: VividImageRequest) -> VividImageRequest {
            var request = request
            request.thumbnail = .init(maxPixelSize: size)
            return request
        }
        let link = request(expiresAfter: 72)
        let shown = sized(16, link)
        let warmed = sized(24, request(expiresAfter: 72, keepsLastCopy: false))
        let waiting = sized(8, link)
        let pipeline = makePipeline()
        PictureServer.answer(.data(png))
        _ = try await pipeline.image(for: shown)
        _ = try await pipeline.image(for: warmed)
        XCTAssertNotNil(pipeline.cache[shown])
        XCTAssertNotNil(pipeline.cache[warmed])
        try await waitForRelaunch(toFind: true, link)

        pipeline.debugSuspendDecoding(true)
        defer { pipeline.debugSuspendDecoding(false) }
        let decode = Task { _ = try await pipeline.image(for: waiting) }
        for _ in 0..<400 where pipeline.debugPendingDecodeCount == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(pipeline.debugPendingDecodeCount, 1)

        advance(hours: 2)
        PictureServer.answer(.status(404))
        let removed = await status(of: link, in: pipeline)
        XCTAssertEqual(removed, 404)
        XCTAssertNil(pipeline.cache[shown])
        XCTAssertNil(pipeline.cache[warmed])
        pipeline.debugSuspendDecoding(false)
        _ = try await decode.value
        XCTAssertNil(pipeline.cache[waiting])

        // Later refusals leave other artwork in memory alone.
        var poster = VividImageRequest(exactURL: URL(string: "https://last-picture.invalid/poster.png")!, cacheScope: scope)
        poster.thumbnail = .init(maxPixelSize: 16)
        PictureServer.answer(.data(png))
        _ = try await pipeline.image(for: poster)
        PictureServer.answer(.status(404))
        let again = await status(of: link, in: pipeline)
        XCTAssertEqual(again, 404)
        XCTAssertNotNil(pipeline.cache[poster])
    }

    func testAnAnswerFromBeforeTheRemovalIsNotStored() async throws {
        let link = request(expiresAfter: 72)
        let cache = makePipeline().cache
        let headers = ["Cache-Control": "public, max-age=3600"]
        func store(_ token: VividImageCache.WriteToken) -> String? {
            cache.storeSigned(Data("picture".utf8), headers: headers, at: link.storageURL, scope: scope, unlessRemovedSince: token)
        }
        func begin() -> VividImageCache.WriteToken { cache.beginSignedDownload(at: link.storageURL, scope: scope) }
        let earlier = begin()
        defer { cache.endSignedDownload(earlier) }
        cache.discardRemovedPicture(nil, for: link)
        XCTAssertNil(store(earlier))
        XCTAssertFalse(cache.containsData(for: link))

        // A picture put back on the server is stored, and removing it again
        // clears memory even when the disk has lost its copy.
        let later = begin()
        defer { cache.endSignedDownload(later) }
        XCTAssertNotNil(store(later))
        cache[link] = VividImageContainer(UIImage())
        cache.discardRemovedPicture(nil, for: link)
        XCTAssertNil(cache[link])
    }

    func testAGoodLinkTheServerForbidsShowsNothing() async throws {
        let link = request(expiresAfter: 24)
        let pipeline = makePipeline()
        try await save(as: link, in: pipeline)
        advance(hours: 2)
        PictureServer.answer(.status(403))
        let forbidden = await status(of: link, in: pipeline)
        XCTAssertEqual(forbidden, 403)
        XCTAssertTrue(pipeline.cache.containsData(for: link))
    }

    func testAChangedPictureNeverShowsTheOldOne() async throws {
        let pipeline = makePipeline()
        try await save(as: request(expiresAfter: 24), in: pipeline)
        advance(hours: 48)
        PictureServer.answer(.status(503))
        let changed = await status(of: request(Self.otherPicture, expiresAfter: 72), in: pipeline)
        XCTAssertEqual(changed, 503)
    }

    func testAnotherProfilesPictureIsNeverUsed() async throws {
        let pipeline = makePipeline()
        try await save(as: request(expiresAfter: 24), in: pipeline)
        advance(hours: 48)
        PictureServer.answer(.status(403))
        let other = Self.scopePrefix + UUID().uuidString
        opened.append((pipeline, other))
        let answer = await status(of: request(expiresAfter: 24, scope: other), in: pipeline)
        XCTAssertEqual(answer, 403)
    }

    func testRemovingTheProfileRemovesItsPicture() async throws {
        let link = request(expiresAfter: 24)
        let pipeline = makePipeline()
        try await save(as: link, in: pipeline)
        await pipeline.removeAllArtwork(inScope: scope)
        try await waitForRelaunch(toFind: false, link)
        advance(hours: 48)
        PictureServer.answer(.status(403))
        let removed = await status(of: link, in: pipeline)
        XCTAssertEqual(removed, 403)
    }

    @MainActor
    func testAnExpiredLinkWithoutACopyIsAskedForOnce() async throws {
        let link = request(expiresAfter: 24)
        let pipeline = makePipeline()
        advance(hours: 48)
        PictureServer.answer(.status(403))
        do {
            _ = try await pipeline.recoveredImage(for: { link })
            XCTFail("Nothing is saved, so nothing can show")
        } catch {
            XCTAssertEqual((error as? VividImageHTTPError)?.statusCode, 403)
        }
        XCTAssertEqual(PictureServer.requests.count, 1)
    }

    /// Emby and Jellyfin pictures, and presets, aren't signed.
    func testAnUnsignedPictureIsUnchanged() async throws {
        var link = VividImageRequest(exactURL: URL(string: "https://last-picture.invalid/Users/kim/Images/Primary?tag=1")!, cacheScope: scope)
        link.keepsLastCopy = true
        PictureServer.answer(.status(503))
        let answer = await status(of: link, in: makePipeline())
        XCTAssertEqual(answer, 503)
    }

    // MARK: Staying on disk

    /// The disk cache drops what was written longest ago, so the picture is
    /// written again once a run, and is no fresher for it.
    func testAPictureInUseIsWrittenAgainOnceARun() async throws {
        func entry(_ pipeline: VividImagePipeline) throws -> HTTPURLResponse {
            try XCTUnwrap(pipeline.cache.storedResponse(at: request(expiresAfter: 72).storageURL, scope: scope)?.response as? HTTPURLResponse)
        }
        func header(_ name: String, _ pipeline: VividImagePipeline) throws -> String? {
            try entry(pipeline).value(forHTTPHeaderField: name)
        }
        PictureServer.answer(.body("picture", cacheControl: "public, max-age=2592000, immutable"))
        let link = request(expiresAfter: 72)
        let first = makePipeline()
        _ = try await first.data(for: link)
        try await waitForRelaunch(toFind: true, link)
        let stamp = try header(VividArtworkFreshness.storedAtHeader, first)
        let copy = try header(VividArtworkFreshness.copyHeader, first)
        XCTAssertNil(try header(VividArtworkFreshness.revisionHeader, first))

        advance(hours: 25)
        let second = makePipeline()
        // Other artwork is left as it was written.
        _ = try await second.data(for: request(expiresAfter: 72, keepsLastCopy: false))
        XCTAssertNil(try header(VividArtworkFreshness.revisionHeader, second))
        let data = try await second.data(for: link)
        XCTAssertEqual(data, Data("picture".utf8))
        // `URLCache` takes a write a moment after it returns.
        for _ in 0..<400 where try header(VividArtworkFreshness.revisionHeader, second) == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        let revision = try XCTUnwrap(try header(VividArtworkFreshness.revisionHeader, second))
        XCTAssertEqual(try header(VividArtworkFreshness.storedAtHeader, second), stamp)
        XCTAssertEqual(try header(VividArtworkFreshness.copyHeader, second), copy)
        XCTAssertEqual(second.cache.storedResponse(at: link.storageURL, scope: scope)?.data, Data("picture".utf8))

        _ = try await second.data(for: link)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(try header(VividArtworkFreshness.revisionHeader, second), revision)
        XCTAssertEqual(PictureServer.requests.count, 1)
    }

    /// The last copy, shown for an expired link or an unreachable server, is
    /// written again too, and still only once a run.
    func testTheLastPictureIsWrittenAgainOnceARun() async throws {
        for (expiry, answer) in [(24, PictureServer.Answer.status(403)), (72, .status(503))] {
            let link = request(expiresAfter: expiry, scope: Self.scopePrefix + UUID().uuidString)
            func revision(_ pipeline: VividImagePipeline) -> String? {
                (pipeline.cache.storedResponse(at: link.storageURL, scope: link.cacheScope)?.response as? HTTPURLResponse)?
                    .value(forHTTPHeaderField: VividArtworkFreshness.revisionHeader)
            }
            try await save(as: link, in: makePipeline())
            advance(hours: 25)
            PictureServer.answer(answer)
            let pipeline = makePipeline()
            opened.append((pipeline, link.cacheScope))
            XCTAssertNil(revision(pipeline))
            _ = try await pipeline.data(for: link)
            for _ in 0..<200 where revision(pipeline) == nil { try await Task.sleep(for: .milliseconds(5)) }
            let first = try XCTUnwrap(revision(pipeline), "\(answer)")
            let data = try await pipeline.data(for: link)
            XCTAssertEqual(data, Data("picture".utf8))
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(revision(pipeline), first)
            clock.withLock { $0 = Date(timeIntervalSince1970: TimeInterval(Self.now)) }
        }
    }

    /// `URLCache` can still answer for a moment after a removal, which a
    /// rewrite mustn't turn into the picture coming back.
    func testARemovedPictureIsNotWrittenAgain() async throws {
        let link = request(expiresAfter: 24)
        try await save(as: link, in: makePipeline())
        advance(hours: 48)
        let cache = makePipeline().cache
        let copy = try XCTUnwrap(cache.signedEntry(at: link.storageURL, scope: scope)?.copy)
        let token = cache.beginSignedDownload(at: link.storageURL, scope: scope)
        defer { cache.endSignedDownload(token) }
        cache.removeAllData(inScope: scope)
        cache.renewSigned(copy, for: link, unlessRemovedSince: token)
        try await waitForRelaunch(toFind: false, link)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(makePipeline().cache.containsData(for: link))
    }
}

/// Synthetic answers only: no server, credentials or real network.
private final class PictureServer: URLProtocol {
    enum Answer: Sendable {
        case body(String, cacheControl: String = "public, max-age=3600")
        case data(Data)
        case status(Int)
        case failure(URLError.Code)
    }

    private static let state = OSAllocatedUnfairLock(initialState: (answer: Answer.status(500), seen: [URL]()))

    static var requests: [URL] { state.withLock { $0.seen } }
    static func answer(_ answer: Answer) { state.withLock { $0.answer = answer } }
    static func forgetRequests() { state.withLock { $0.seen = [] } }
    static func reset() { state.withLock { $0 = (.status(500), []) } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "last-picture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let answer = Self.state.withLock { state in
            state.seen.append(url)
            return state.answer
        }
        func respond(_ status: Int, _ headers: [String: String], _ body: Data) {
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
        switch answer {
        case .body(let text, let cacheControl):
            respond(200, ["Cache-Control": cacheControl, "Content-Type": "image/webp"], Data(text.utf8))
        case .data(let body):
            respond(200, ["Cache-Control": "public, max-age=3600", "Content-Type": "image/png"], body)
        case .status(let code):
            respond(code, [:], Data())
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }
}
