import os
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Signed artwork links change their signature every few hours. The same
/// artwork must keep one disk entry and one download across those changes.
final class SignedArtworkCacheTests: XCTestCase {
    private static let scopePrefix = "test-signed-"
    private var scope = ""
    private var pipeline: VividImagePipeline?
    private let clock = TestClock()

    /// Each test has a scope of its own, and so an empty disk cache that
    /// holds only its synthetic bytes. A cache's folder can't be removed
    /// while the cache is open, so the folders an earlier run left are
    /// removed here, before this run opens any.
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
        SignedArtworkStub.reset()
        scope = Self.scopePrefix + UUID().uuidString
    }

    override func tearDown() {
        pipeline?.cache.responses(for: scope).removeAllCachedResponses()
        pipeline = nil
        super.tearDown()
    }

    /// A pipeline over this test's scope. Each call opens the scope's folder
    /// with a new disk cache, as a relaunch does.
    private func makePipeline() -> VividImagePipeline {
        let pipeline = VividImagePipeline(diskCapacity: 64 * 1024 * 1024, now: { [clock] in clock.now }) {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [SignedArtworkStub.self]
            return configuration
        }
        self.pipeline = pipeline
        return pipeline
    }

    private func request(_ link: String) -> VividImageRequest {
        VividImageRequest(exactURL: URL(string: link)!, cacheScope: scope)
    }

    private static func bytes(_ count: Int, seed: UInt8 = 1) -> Data {
        var value = UInt32(seed) &* 2_654_435_761 | 1
        return Data((0..<count).map { _ in
            value = value &* 1_664_525 &+ 1_013_904_223
            return UInt8(truncatingIfNeeded: value >> 24)
        })
    }

    private static let poster = "https://signed-artwork.invalid/api/v2/artwork/posters/a.w500.webp"
    /// Where every signature of `poster` is stored.
    private static let storedPoster = VividSignedArtwork.storageURL(for: URL(string: signed(1))!).absoluteString
    private static let month = "public, max-age=2592000, immutable"
    /// Two Cloudflare tokens as Silo writes them: the Base64 of a SHA-256
    /// HMAC, percent-encoded.
    private static let tokens = [
        "dpLDrTVAu4A8Ags67mbNiIcSMjTqDG5xQ8Ct1z%2F0Me0%3D", "%2BDeD0YQ2gB060KUt5qyQ2Kd3Bjbr%2BgOMjGFvozotm1M%3D",
    ]
    private static let amazonSigning = "X-Amz-Algorithm=AWS4-HMAC-SHA256"
        + "&X-Amz-Credential=key%2F20261007%2Fauto%2Fs3%2Faws4_request&X-Amz-SignedHeaders=host"

    private static func signed(_ signature: Int, of link: String = poster) -> String {
        link + (link.contains("?") ? "&" : "?") + "exp=\(1_791_000_000 + signature * 14_400)&sig=signature\(signature)"
    }

    // MARK: One entry for every signature

    /// The number this change is measured by: one poster loaded under five
    /// signatures, with the requests that reached the server and the bytes
    /// the scope's disk cache holds afterwards.
    func testFiveSignaturesOfOnePosterDownloadOnceAndKeepOneCopy() async throws {
        let body = Self.bytes(256 * 1024)
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": Self.month, "ETag": "\"v1\""], body: body) }
        let pipeline = makePipeline()
        let disk = pipeline.cache.responses(for: scope)
        for signature in 1...5 {
            let data = try await pipeline.data(for: request(Self.signed(signature)))
            XCTAssertEqual(data, body)
            _ = await settledDiskUsage(of: disk)
        }
        let usage = await settledDiskUsage(of: disk)
        print("SIGNED-ARTWORK-MEASURE requests=\(SignedArtworkStub.requests.count) diskUsage=\(usage) bodyBytes=\(body.count)")
        XCTAssertEqual(SignedArtworkStub.requests.count, 1)
        XCTAssertGreaterThan(usage, body.count)
        XCTAssertLessThan(usage, body.count * 2)
        // One entry, under the link without its signature, and none under a
        // signature. No signature is written to disk either.
        let stored = disk.cachedResponse(for: URLRequest(url: URL(string: Self.storedPoster)!))
        XCTAssertEqual(stored?.data, body)
        XCTAssertEqual(stored?.response.url?.absoluteString, Self.storedPoster)
        for signature in 1...5 {
            XCTAssertNil(disk.cachedResponse(for: URLRequest(url: URL(string: Self.signed(signature))!)))
            XCTAssertTrue(pipeline.cache.containsData(for: request(Self.signed(signature))))
        }
    }

    func testEverySignatureFormSharesOneEntry() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": Self.month], body: body) }
        let pipeline = makePipeline()
        let amazon = "https://signed-artwork.invalid/bucket/posters/b.webp?" + Self.amazonSigning + "&x-id=GetObject"
        let token = "https://signed-artwork.invalid/cdn/c.webp?verify="
        let forms: [(first: String, second: String)] = [
            (Self.signed(1), Self.signed(2)),
            (amazon + "&X-Amz-Date=20261007T120000Z&X-Amz-Expires=14400&X-Amz-Signature=0f1e2d",
             amazon + "&X-Amz-Date=20261007T160000Z&X-Amz-Expires=14400&X-Amz-Signature=9a8b7c&X-Amz-Security-Token=session"),
            (token + "1791374400-" + Self.tokens[0], token + "1791385200-" + Self.tokens[1]),
        ]
        var stored = Set<URL>()
        for form in forms {
            let before = SignedArtworkStub.requests.count
            XCTAssertEqual(request(form.first).storageURL, request(form.second).storageURL)
            XCTAssertTrue(request(form.first).storageURL.absoluteString.hasPrefix("vivid-signed-https://signed-artwork.invalid/"))
            stored.insert(request(form.first).storageURL)
            let first = try await pipeline.data(for: request(form.first))
            let second = try await pipeline.data(for: request(form.second))
            XCTAssertEqual(first, body)
            XCTAssertEqual(second, body)
            XCTAssertEqual(SignedArtworkStub.requests.count - before, 1, form.first)
        }
        XCTAssertEqual(stored.count, forms.count)
        let usage = await settledDiskUsage(of: pipeline.cache.responses(for: scope))
        XCTAssertGreaterThan(usage, 0)
    }

    // MARK: Keys

    func testAStorageLinkNamesTheArtworkWithoutItsSignatureOrItsAddress() throws {
        func stored(_ link: String) -> String { VividSignedArtwork.storageURL(for: URL(string: link)!).absoluteString }
        // Scheme, host and port stay; the rest is a SHA-256 of the link
        // without its signature.
        let key = try XCTUnwrap(URLComponents(string: stored("https://cdn.example.com:8443/posters/a.webp?width=500&exp=1791000000&sig=0f1e2d")))
        XCTAssertEqual(key.scheme, "vivid-signed-https")
        XCTAssertEqual(key.host, "cdn.example.com")
        XCTAssertEqual(key.port, 8443)
        XCTAssertNil(key.query)
        XCTAssertEqual(key.path.count, 65, key.path)
        XCTAssertTrue(key.path.dropFirst().allSatisfy { $0.isHexDigit && !$0.isUppercase }, key.path)
        // Only the signature is left out of what is hashed: everything else
        // still says which image it is, in the order and encoding given.
        let image = "https://cdn.example.com/a.webp?width=500&exp=1791000000&format=webp&sig=0f1e2d&tag=a%2Fb"
        XCTAssertEqual(stored(image), stored("https://cdn.example.com/a.webp?width=500&format=webp&tag=a%2Fb&exp=1791014400&sig=9a8b7c"))
        XCTAssertEqual(stored(image), stored(image + "#fragment"))
        XCTAssertNotEqual(stored(image), stored("https://cdn.example.com/a.webp?width=500&format=webp&tag=a/b&exp=1791000000&sig=0f1e2d"))
        XCTAssertNotEqual(stored(image), stored("https://cdn.example.com/a.webp?format=webp&width=500&tag=a%2Fb&exp=1791000000&sig=0f1e2d"))
        // A storage link has nothing left to remove.
        XCTAssertEqual(stored(stored(Self.signed(1))), Self.storedPoster)
        // A secret among the other query items, or in the path, never
        // reaches the storage link, and still tells two images apart.
        let secret = stored("https://user:password@cdn.example.com/private-folder/a.webp?exp=123&sig=s&token=secret")
        for part in ["secret", "token", "password", "user:", "@", "private-folder", "a.webp", "sig=", "exp=", "?"] {
            XCTAssertFalse(secret.contains(part), part)
        }
        XCTAssertNotEqual(secret, stored("https://user:password@cdn.example.com/private-folder/a.webp?exp=123&sig=s&token=other"))
        // Different images never share a link: another path, host, port,
        // size or scheme.
        let different = [
            "https://cdn.example.com/a.webp?exp=1791000000&sig=0f1e2d",
            "https://cdn.example.com/b.webp?exp=1791000000&sig=0f1e2d",
            "https://other.example.com/a.webp?exp=1791000000&sig=0f1e2d",
            "https://cdn.example.com:8443/a.webp?exp=1791000000&sig=0f1e2d",
            "https://cdn.example.com/a.webp?width=300&exp=1791000000&sig=0f1e2d",
            "https://cdn.example.com/a.webp?width=500&exp=1791000000&sig=0f1e2d",
            "http://cdn.example.com/a.webp?exp=1791000000&sig=0f1e2d",
            "http://[fd00::1]:8096/a.webp?exp=1791000000&sig=0f1e2d",
            "http://[fd00::2]:8096/a.webp?exp=1791000000&sig=0f1e2d",
        ]
        XCTAssertEqual(Set(different.map(stored)).count, different.count)
        // Every link treated as signed is one the app reads an expiry from,
        // and its storage link is never a link that could be requested.
        for link in different + [
            "https://cdn.example.com/a.jpg?" + Self.amazonSigning
                + "&X-Amz-Date=20261007T120000Z&X-Amz-Expires=14400&X-Amz-Signature=0f1e2d",
            "https://cdn.example.com/posters/a.webp?verify=1791374400-" + Self.tokens[0],
        ] {
            XCTAssertNotNil(SiloAPICompatibility.artworkExpiry(link), link)
            XCTAssertTrue(stored(link).hasPrefix("vivid-signed-http"), link)
        }
    }

    func testLinksWithoutAWholeSignatureAreKeptExactly() {
        let amazon = "https://cdn.example.com/a.jpg?" + Self.amazonSigning
        for link in [
            "https://emby.example.com/emby/Items/1/Images/Primary?maxWidth=500&tag=abc&quality=90",
            "https://image.tmdb.org/t/p/w500/poster.jpg",
            "https://cdn.example.com/a.webp",
            "https://cdn.example.com/a.webp?signature=first",
            // Half of Silo's pair, or one that isn't a time and a signature.
            "https://cdn.example.com/a.webp?exp=1791000000",
            "https://cdn.example.com/a.webp?sig=0f1e2d",
            "https://cdn.example.com/a.webp?exp=soon&sig=0f1e2d",
            "https://cdn.example.com/a.webp?exp=-1791000000&sig=0f1e2d",
            "https://cdn.example.com/a.webp?exp=1791000000&sig=",
            "https://cdn.example.com/a.webp?exp=1791000000&exp=1791000001&sig=0f1e2d",
            // Part of an Amazon signature.
            "https://cdn.example.com/a.jpg?X-Amz-Date=20261007T120000Z&X-Amz-Expires=14400",
            "https://cdn.example.com/a.jpg?X-Amz-Signature=0f1e2d",
            "https://cdn.example.com/a.jpg?X-Amz-Date=20261007T120000Z&X-Amz-Expires=14400&X-Amz-Signature=0f1e2d",
            amazon + "&X-Amz-Date=20261007T120000Z&X-Amz-Expires=14400&X-Amz-Signature=",
            amazon + "&X-Amz-Date=20261007T120000Z&X-Amz-Expires=soon&X-Amz-Signature=0f1e2d",
            // A session token that is empty, or given twice.
            amazon + "&X-Amz-Date=20261007T120000Z&X-Amz-Expires=14400&X-Amz-Signature=0f1e2d&X-Amz-Security-Token=",
            amazon + "&X-Amz-Date=20261007T120000Z&X-Amz-Expires=14400&X-Amz-Signature=0f1e2d"
                + "&X-Amz-Security-Token=one&X-Amz-Security-Token=two",
            // A `verify` that means something else.
            "https://cdn.example.com/a.webp?verify=1-blue",
            "https://cdn.example.com/a.webp?verify=token",
            "https://cdn.example.com/a.webp?verify=1791374400-",
            "https://cdn.example.com/a.webp?verify=1791374400-q1w2e3%2Br4%3D",
            "https://cdn.example.com/a.webp?verify=soon-" + Self.tokens[0],
            "https://cdn.example.com/a.webp?verify=1791374400-" + Self.tokens[0] + "%20",
            // Not a link artwork is requested from.
            "ftp://cdn.example.com/a.webp?exp=1791000000&sig=0f1e2d",
        ] {
            XCTAssertEqual(VividSignedArtwork.storageURL(for: URL(string: link)!).absoluteString, link)
        }
    }

    func testDifferentImagesWithTheSameSignatureKeepTheirOwnBytes() async throws {
        SignedArtworkStub.setReply { request in
            let link = request.url!.absoluteString
            let seed: UInt8 = link.contains("/b.webp") ? 2 : link.contains("width=300") ? 3 : 1
            return .init(headers: ["Cache-Control": Self.month], body: Self.bytes(2048, seed: seed))
        }
        let pipeline = makePipeline()
        let links = [
            "https://signed-artwork.invalid/a.webp?width=500&exp=1791000000&sig=same",
            "https://signed-artwork.invalid/b.webp?width=500&exp=1791000000&sig=same",
            "https://signed-artwork.invalid/a.webp?width=300&exp=1791000000&sig=same",
        ]
        var loaded: [Data] = []
        for link in links + links { loaded.append(try await pipeline.data(for: request(link))) }
        XCTAssertEqual(loaded, [1, 2, 3, 1, 2, 3].map { Self.bytes(2048, seed: $0) })
        XCTAssertEqual(SignedArtworkStub.requests.count, 3)
    }

    func testAnUnsignedLinkIsStoredByTheSessionUnderItsOwnLink() async throws {
        let body = Self.bytes(64 * 1024)
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": "public, max-age=3600"], body: body) }
        let pipeline = makePipeline()
        let disk = pipeline.cache.responses(for: scope)
        let links = [
            "https://signed-artwork.invalid/emby/Items/1/Images/Primary?maxWidth=500&tag=abc",
            "https://signed-artwork.invalid/poster?signature=first",
            "https://signed-artwork.invalid/poster?signature=second",
        ]
        for link in links {
            XCTAssertEqual(request(link).storageURL, URL(string: link)!)
            let data = try await pipeline.data(for: request(link))
            XCTAssertEqual(data, body)
        }
        XCTAssertEqual(SignedArtworkStub.requests.map(\.url.absoluteString), links)
        XCTAssertNil(SignedArtworkStub.requests.first?.cachePolicyHeader)
        for link in links {
            // Kept by the session, as before: the pipeline's own entries
            // carry its stamp, and these don't.
            try await waitUntil("The session stored \(link)") { pipeline.cache.containsData(for: self.request(link)) }
            let stored = disk.cachedResponse(for: URLRequest(url: URL(string: link)!))?.response as? HTTPURLResponse
            XCTAssertEqual(stored?.url?.absoluteString, link)
            XCTAssertNil(stored?.value(forHTTPHeaderField: VividArtworkFreshness.storedAtHeader))
        }
    }

    // MARK: Freshness

    func testAStaleEntryIsCheckedWithTheServerAndReplacedWhenItChanged() async throws {
        let first = Self.bytes(4096, seed: 1)
        let replaced = Self.bytes(4096, seed: 2)
        SignedArtworkStub.setReply { request in
            request.value(forHTTPHeaderField: "If-None-Match") == "\"v1\""
                ? .init(status: 304, headers: ["Cache-Control": "private, max-age=3600", "ETag": "\"v1\""])
                : .init(headers: ["Cache-Control": "private, max-age=3600", "ETag": "\"v1\""], body: first)
        }
        let pipeline = makePipeline()
        let loaded = try await pipeline.data(for: request(Self.signed(1)))
        XCTAssertEqual(loaded, first)
        // Inside the hour the server said, another signature reads the disk.
        clock.advance(by: 3599)
        let fresh = try await pipeline.data(for: request(Self.signed(2)))
        XCTAssertEqual(fresh, first)
        XCTAssertEqual(SignedArtworkStub.requests.count, 1)
        // Past it, the server is asked whether the poster changed, through
        // the new link, and sends no bytes when it hasn't.
        clock.advance(by: 2)
        let confirmed = try await pipeline.data(for: request(Self.signed(3)))
        XCTAssertEqual(confirmed, first)
        XCTAssertEqual(SignedArtworkStub.requests.count, 2)
        XCTAssertEqual(SignedArtworkStub.requests.last?.url.absoluteString, Self.signed(3))
        XCTAssertEqual(SignedArtworkStub.requests.last?.ifNoneMatch, "\"v1\"")
        // That answer keeps it fresh for another hour.
        clock.advance(by: 3599)
        let stillConfirmed = try await pipeline.data(for: request(Self.signed(4)))
        XCTAssertEqual(stillConfirmed, first)
        XCTAssertEqual(SignedArtworkStub.requests.count, 2)
        // The server replaces the poster: the next check brings the new one.
        SignedArtworkStub.setReply { _ in
            .init(headers: ["Cache-Control": "private, max-age=3600", "ETag": "\"v2\""], body: replaced)
        }
        clock.advance(by: 2)
        let updated = try await pipeline.data(for: request(Self.signed(5)))
        XCTAssertEqual(updated, replaced)
        XCTAssertEqual(SignedArtworkStub.requests.count, 3)
        let afterwards = try await pipeline.data(for: request(Self.signed(6)))
        XCTAssertEqual(afterwards, replaced)
        XCTAssertEqual(SignedArtworkStub.requests.count, 3)
    }

    func testAStaleEntryWithNothingToCheckItByDownloadsAgain() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": "max-age=60"], body: body) }
        let pipeline = makePipeline()
        _ = try await pipeline.data(for: request(Self.signed(1)))
        clock.advance(by: 61)
        let again = try await pipeline.data(for: request(Self.signed(2)))
        XCTAssertEqual(again, body)
        XCTAssertEqual(SignedArtworkStub.requests.count, 2)
        XCTAssertNil(SignedArtworkStub.requests.last?.ifNoneMatch)
    }

    func testAnEntryWithNoStatedLifetimeIsCheckedAfterFourHours() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { request in
            request.value(forHTTPHeaderField: "If-Modified-Since") == nil
                ? .init(headers: ["Last-Modified": "Wed, 07 Oct 2026 12:00:00 GMT"], body: body)
                : .init(status: 304)
        }
        let pipeline = makePipeline()
        _ = try await pipeline.data(for: request(Self.signed(1)))
        clock.advance(by: 4 * 3600 - 1)
        _ = try await pipeline.data(for: request(Self.signed(2)))
        XCTAssertEqual(SignedArtworkStub.requests.count, 1)
        clock.advance(by: 2)
        let checked = try await pipeline.data(for: request(Self.signed(3)))
        XCTAssertEqual(checked, body)
        XCTAssertEqual(SignedArtworkStub.requests.count, 2)
        XCTAssertEqual(SignedArtworkStub.requests.last?.ifModifiedSince, "Wed, 07 Oct 2026 12:00:00 GMT")
    }

    func testALongLivedEntryIsNeverTrustedPastThirtyDaysAndIsWrittenAgainOnceConfirmed() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { request in
            request.value(forHTTPHeaderField: "If-None-Match") == nil
                ? .init(headers: ["Cache-Control": "public, max-age=31536000, immutable", "ETag": "\"v1\""], body: body)
                : .init(status: 304, headers: ["Cache-Control": "public, max-age=31536000, immutable"])
        }
        let pipeline = makePipeline()
        let disk = pipeline.cache.responses(for: scope)
        _ = try await pipeline.data(for: request(Self.signed(1)))
        let usage = await settledDiskUsage(of: disk)
        XCTAssertGreaterThan(usage, 0)
        let storedAt = clock.now
        clock.advance(by: 30 * 24 * 3600 + 1)
        _ = try await pipeline.data(for: request(Self.signed(2)))
        XCTAssertEqual(SignedArtworkStub.requests.count, 2)
        XCTAssertEqual(SignedArtworkStub.requests.last?.ifNoneMatch, "\"v1\"")
        // The confirmed entry restarts its lifetime on disk, with its bytes.
        let stored = pipeline.cache.storedResponse(at: URL(string: Self.storedPoster)!, scope: scope)
        XCTAssertEqual(stored?.data, body)
        let stamp = (stored?.response as? HTTPURLResponse)?.value(forHTTPHeaderField: VividArtworkFreshness.storedAtHeader)
        XCTAssertEqual(stamp, String(Int(clock.now.timeIntervalSince1970)))
        XCTAssertNotEqual(stamp, String(Int(storedAt.timeIntervalSince1970)))
        // So the next signature reads the disk again.
        _ = try await pipeline.data(for: request(Self.signed(3)))
        XCTAssertEqual(SignedArtworkStub.requests.count, 2)
    }

    func testAnswersTheServerSaysNotToKeepAreNotKept() async throws {
        let body = Self.bytes(4096)
        // `no-store` is never written; `no-cache` is kept, and checked with
        // the server every time.
        SignedArtworkStub.setReply { request in
            if request.url!.path.contains("unstored") { return .init(headers: ["Cache-Control": "no-store"], body: body) }
            return request.value(forHTTPHeaderField: "If-None-Match") == nil
                ? .init(headers: ["Cache-Control": "private, no-cache", "ETag": "\"v1\""], body: body)
                : .init(status: 304, headers: ["Cache-Control": "private, no-cache", "ETag": "\"v1\""])
        }
        let pipeline = makePipeline()
        let unstored = "https://signed-artwork.invalid/unstored.webp"
        for signature in 1...2 { _ = try await pipeline.data(for: request(Self.signed(signature, of: unstored))) }
        XCTAssertEqual(SignedArtworkStub.requests.count, 2)
        XCTAssertFalse(pipeline.cache.containsData(for: request(Self.signed(1, of: unstored))))

        for signature in 1...3 {
            let data = try await pipeline.data(for: request(Self.signed(signature)))
            XCTAssertEqual(data, body)
        }
        XCTAssertEqual(SignedArtworkStub.requests.suffix(3).map(\.ifNoneMatch), [nil, "\"v1\"", "\"v1\""])
    }

    func testAnExpiryWithoutADateIsMeasuredFromWhenTheAnswerArrived() async throws {
        let body = Self.bytes(4096)
        let expires = Self.httpDate(clock.now.addingTimeInterval(3600))
        SignedArtworkStub.setReply { _ in .init(headers: ["Expires": expires], body: body) }
        let pipeline = makePipeline()
        _ = try await pipeline.data(for: request(Self.signed(1)))
        // Fifty minutes into the hour it was given, not ten minutes past a
        // lifetime that shrank as the clock moved.
        clock.advance(by: 3000)
        _ = try await pipeline.data(for: request(Self.signed(2)))
        XCTAssertEqual(SignedArtworkStub.requests.count, 1)
        clock.advance(by: 601)
        _ = try await pipeline.data(for: request(Self.signed(3)))
        XCTAssertEqual(SignedArtworkStub.requests.count, 2)
    }

    func testANotModifiedAnswerKeepsItsDirectivesAndValidatorForLaterChecks() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { request in
            request.value(forHTTPHeaderField: "If-None-Match") == nil
                ? .init(headers: ["Cache-Control": Self.month, "ETag": "\"v1\""], body: body)
                : .init(status: 304, headers: ["Cache-Control": "private, no-cache", "ETag": "\"v1\""])
        }
        let pipeline = makePipeline()
        _ = try await pipeline.data(for: request(Self.signed(1)))
        clock.advance(by: 30 * 24 * 3600 + 1)
        // The check that finds the month over is told to ask every time from
        // now on.
        _ = try await pipeline.data(for: request(Self.signed(2)))
        XCTAssertEqual(SignedArtworkStub.requests.last?.ifNoneMatch, "\"v1\"")
        _ = try await pipeline.data(for: request(Self.signed(3)))
        XCTAssertEqual(SignedArtworkStub.requests.count, 3)
        XCTAssertEqual(SignedArtworkStub.requests.last?.ifNoneMatch, "\"v1\"")
        // An answer that says nothing about caching leaves that in place:
        // the month the first answer gave doesn't come back.
        SignedArtworkStub.setReply { _ in .init(status: 304) }
        for signature in 4...6 {
            let data = try await pipeline.data(for: request(Self.signed(signature)))
            XCTAssertEqual(data, body)
        }
        XCTAssertEqual(SignedArtworkStub.requests.count, 6)
        XCTAssertEqual(SignedArtworkStub.requests.last?.ifNoneMatch, "\"v1\"")
    }

    func testAClockSetBackNeverMakesAnEntryFresh() async throws {
        let body = Self.bytes(4096)
        let everyTime = "https://signed-artwork.invalid/every-time.webp"
        SignedArtworkStub.setReply { request in
            let caching = request.url!.path.contains("every-time") ? "private, no-cache" : "private, max-age=3600"
            return request.value(forHTTPHeaderField: "If-None-Match") == nil
                ? .init(headers: ["Cache-Control": caching, "ETag": "\"v1\""], body: body)
                : .init(status: 304, headers: ["Cache-Control": caching])
        }
        let pipeline = makePipeline()
        // "Ask every time" still asks after a small step back.
        _ = try await pipeline.data(for: request(Self.signed(1, of: everyTime)))
        clock.advance(by: -30)
        _ = try await pipeline.data(for: request(Self.signed(2, of: everyTime)))
        XCTAssertEqual(SignedArtworkStub.requests.count, 2)
        XCTAssertEqual(SignedArtworkStub.requests.last?.ifNoneMatch, "\"v1\"")
        // An hour's entry, confirmed for another hour once the first ran out.
        _ = try await pipeline.data(for: request(Self.signed(1)))
        clock.advance(by: 3601)
        _ = try await pipeline.data(for: request(Self.signed(2)))
        XCTAssertEqual(SignedArtworkStub.requests.count, 4)
        _ = try await pipeline.data(for: request(Self.signed(3)))
        XCTAssertEqual(SignedArtworkStub.requests.count, 4)
        // Set back to before the confirmation, and before the entry was
        // stored, neither still counts.
        clock.advance(by: -7200)
        _ = try await pipeline.data(for: request(Self.signed(4)))
        XCTAssertEqual(SignedArtworkStub.requests.count, 5)
    }

    // MARK: Across launches

    /// A header of the poster's entry as `pipeline`'s cache holds it: what
    /// it was last given, or for a pipeline that has written nothing, as
    /// after a relaunch, what is on disk.
    private func storedHeader(_ name: String, in pipeline: VividImagePipeline) -> String? {
        (pipeline.cache.storedResponse(at: URL(string: Self.storedPoster)!, scope: scope)?
            .response as? HTTPURLResponse)?.value(forHTTPHeaderField: name)
    }

    func testAStoredEntryIsServedAndRemovedAfterTheCacheIsReopened() async throws {
        let body = Self.bytes(64 * 1024)
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": Self.month], body: body) }
        let removals: [(String, @Sendable (VividImagePipeline, VividImageRequest) async -> Void)] = [
            ("removeCachedData", { pipeline, request in pipeline.cache.removeCachedData(for: request) }),
            ("removeAllArtwork", { pipeline, request in await pipeline.removeAllArtwork(inScope: request.cacheScope) }),
        ]
        var writer = makePipeline()
        var requests = 0
        for (name, remove) in removals {
            _ = try await writer.data(for: request(Self.signed(1)))
            requests += 1
            XCTAssertEqual(SignedArtworkStub.requests.count, requests, name)
            let usage = await settledDiskUsage(of: writer.cache.responses(for: scope))
            XCTAssertGreaterThan(usage, body.count, name)

            // A new pipeline, with a new disk cache over the same folder,
            // has only the disk to read.
            let reopened = makePipeline()
            XCTAssertFalse(reopened.cache.responses(for: scope) === writer.cache.responses(for: scope))
            try await waitUntil("\(name): the entry is on disk") { reopened.cache.containsData(for: self.request(Self.signed(2))) }
            let served = try await reopened.data(for: request(Self.signed(2)))
            XCTAssertEqual(served, body, name)
            XCTAssertEqual(SignedArtworkStub.requests.count, requests, "\(name): served from disk")

            await remove(reopened, request(Self.signed(3)))
            let afterwards = makePipeline()
            try await waitUntil("\(name) cleared the entry on disk") {
                !afterwards.cache.containsData(for: self.request(Self.signed(4)))
            }
            writer = afterwards
        }
        // Gone for good: the next load asks the server.
        _ = try await writer.data(for: request(Self.signed(5)))
        XCTAssertEqual(SignedArtworkStub.requests.count, requests + 1)
    }

    /// A month-long entry the server later says to ask about every time,
    /// with a new tag, must stay that way for a later launch, and through a
    /// "not modified" that says nothing about caching.
    func testWhatANotModifiedAnswerWithdrewStaysWithdrawnAfterARelaunch() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { request in
            request.value(forHTTPHeaderField: "If-None-Match") == nil
                ? .init(headers: ["Cache-Control": Self.month, "ETag": "\"v1\""], body: body)
                : .init(status: 304, headers: ["Cache-Control": "private, no-cache", "ETag": "\"v1\""])
        }
        let first = makePipeline()
        _ = try await first.data(for: request(Self.signed(1)))
        clock.advance(by: 30 * 24 * 3600 + 1)
        _ = try await first.data(for: request(Self.signed(2)))
        XCTAssertEqual(SignedArtworkStub.requests.last?.ifNoneMatch, "\"v1\"")

        // The next launch reads what the server last said from disk.
        let second = makePipeline()
        try await waitUntil("The withdrawn lifetime reached the disk") {
            self.storedHeader("Cache-Control", in: second) == "private, no-cache" && self.storedHeader("ETag", in: second) == "\"v1\""
        }
        SignedArtworkStub.setReply { _ in .init(status: 304) }
        for signature in 3...4 {
            let data = try await second.data(for: request(Self.signed(signature)))
            XCTAssertEqual(data, body)
        }
        XCTAssertEqual(SignedArtworkStub.requests.count, 4)
        XCTAssertEqual(SignedArtworkStub.requests.suffix(2).map(\.ifNoneMatch), ["\"v1\"", "\"v1\""])

        // And the launch after that, with no memory of either answer.
        let third = makePipeline()
        for signature in 5...6 {
            let data = try await third.data(for: request(Self.signed(signature)))
            XCTAssertEqual(data, body)
        }
        XCTAssertEqual(SignedArtworkStub.requests.count, 6)
        XCTAssertEqual(SignedArtworkStub.requests.last?.ifNoneMatch, "\"v1\"")
        XCTAssertEqual(storedHeader("Cache-Control", in: third), "private, no-cache")
    }

    func testAnUnchangedShortConfirmationIsNotWrittenAgainAndAShorterOneIs() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { request in
            request.value(forHTTPHeaderField: "If-None-Match") == nil
                ? .init(headers: ["Cache-Control": "private, max-age=3600", "ETag": "\"v1\""], body: body)
                : .init(status: 304, headers: ["Cache-Control": "private, max-age=3600", "ETag": "\"v1\""])
        }
        let pipeline = makePipeline()
        let stamp = VividArtworkFreshness.storedAtHeader
        _ = try await pipeline.data(for: request(Self.signed(1)))
        let written = String(Int(clock.now.timeIntervalSince1970))
        XCTAssertEqual(storedHeader(stamp, in: pipeline), written)
        // Confirmed for the same hour, and again for a longer one: the disk
        // entry is left as it was, twice.
        for (signature, caching) in [(2, "private, max-age=3600"), (3, "private, max-age=7200")] {
            SignedArtworkStub.setReply { _ in .init(status: 304, headers: ["Cache-Control": caching, "ETag": "\"v1\""]) }
            clock.advance(by: 7201)
            _ = try await pipeline.data(for: request(Self.signed(signature)))
            XCTAssertEqual(SignedArtworkStub.requests.count, signature)
            XCTAssertEqual(storedHeader(stamp, in: pipeline), written)
            XCTAssertEqual(storedHeader("Cache-Control", in: pipeline), "private, max-age=3600")
        }
        // Confirmed for a shorter time than the disk says: written, so a
        // later launch can't trust it for the hour.
        SignedArtworkStub.setReply { _ in .init(status: 304, headers: ["Cache-Control": "private, max-age=60"]) }
        clock.advance(by: 7201)
        _ = try await pipeline.data(for: request(Self.signed(4)))
        XCTAssertEqual(SignedArtworkStub.requests.count, 4)
        XCTAssertEqual(storedHeader(stamp, in: pipeline), String(Int(clock.now.timeIntervalSince1970)))
        XCTAssertEqual(storedHeader("Cache-Control", in: pipeline), "private, max-age=60")
        XCTAssertEqual(storedHeader("ETag", in: pipeline), "\"v1\"")
    }

    // MARK: Kept apart from unsigned links

    func testASignedLinkNeverSharesAnEntryOrADownloadWithTheSameAddressUnsigned() async throws {
        let placeholder = Self.bytes(4096, seed: 9)
        let artwork = Self.bytes(4096, seed: 1)
        SignedArtworkStub.setReply { request in
            request.url!.query == nil
                ? .init(headers: ["Cache-Control": "public, max-age=3600"], body: placeholder)
                : .init(headers: ["Cache-Control": Self.month], body: artwork)
        }
        SignedArtworkStub.holdResponses()
        let pipeline = makePipeline()
        let disk = pipeline.cache.responses(for: scope)
        let unsigned = Task { [request = request(Self.poster)] in try await pipeline.data(for: request) }
        let signed = Task { [request = request(Self.signed(1))] in try await pipeline.data(for: request) }
        defer { unsigned.cancel(); signed.cancel(); SignedArtworkStub.releaseResponses() }
        // Loading at once, each asks the server for itself.
        try await waitUntil("Both links asked the server") { SignedArtworkStub.requests.count == 2 }
        let unsignedWaiters = await pipeline.debugDataFlightWaiterCount(for: request(Self.poster))
        let signedWaiters = await pipeline.debugDataFlightWaiterCount(for: request(Self.signed(1)))
        XCTAssertEqual(unsignedWaiters, 1)
        XCTAssertEqual(signedWaiters, 1)
        SignedArtworkStub.releaseResponses()
        let (publicBytes, signedBytes) = try await (unsigned.value, signed.value)
        XCTAssertEqual(publicBytes, placeholder)
        XCTAssertEqual(signedBytes, artwork)
        // Afterwards each has its own entry, and another signature reads
        // the signed one.
        let again = try await pipeline.data(for: request(Self.signed(2)))
        XCTAssertEqual(again, artwork)
        XCTAssertEqual(SignedArtworkStub.requests.count, 2)
        try await waitUntil("The session stored the unsigned link") { pipeline.cache.containsData(for: self.request(Self.poster)) }
        let usage = await settledDiskUsage(of: disk)
        XCTAssertGreaterThan(usage, placeholder.count + artwork.count)
        XCTAssertEqual(disk.cachedResponse(for: URLRequest(url: URL(string: Self.poster)!))?.data, placeholder)
        XCTAssertEqual(disk.cachedResponse(for: URLRequest(url: URL(string: Self.storedPoster)!))?.data, artwork)
        // Removing one leaves the other.
        pipeline.cache.removeCachedData(for: request(Self.signed(3)))
        try await waitUntil("The signed entry was removed") { !pipeline.cache.containsData(for: self.request(Self.signed(1))) }
        XCTAssertTrue(pipeline.cache.containsData(for: request(Self.poster)))
    }

    func testOnlyTheHeadersFreshnessNeedsAreWrittenToDisk() async throws {
        let body = Self.bytes(4096)
        let elsewhere = Self.signed(9)
        SignedArtworkStub.setReply { _ in
            .init(headers: [
                "Age": "5", "Cache-Control": Self.month, "Content-Length": "4096", "Content-Type": "image/webp",
                "Date": "Wed, 07 Oct 2026 12:00:00 GMT", "ETag": "\"v1\"", "Expires": "Fri, 06 Nov 2026 12:00:00 GMT",
                "Last-Modified": "Tue, 06 Oct 2026 12:00:00 GMT", "Vary": "Accept",
                "Content-Location": elsewhere, "Link": "<\(elsewhere)>; rel=\"canonical\"", "Location": elsewhere,
                "Set-Cookie": "session=secret; Path=/", "X-Amz-Request-Id": "secret", "X-Signed-Link": elsewhere,
            ], body: body)
        }
        let pipeline = makePipeline()
        let disk = pipeline.cache.responses(for: scope)
        // The link has a secret of its own beside its signature.
        let link = request(Self.signed(1, of: Self.poster + "?token=secret"))
        _ = try await pipeline.data(for: link)
        let usage = await settledDiskUsage(of: disk)
        XCTAssertGreaterThan(usage, 0)
        let stored = try XCTUnwrap(disk.cachedResponse(for: URLRequest(url: link.storageURL))?.response as? HTTPURLResponse)
        XCTAssertEqual(stored.url, link.storageURL)
        for part in ["secret", "token", "sig=", "exp=", "?", "posters", "a.w500.webp"] {
            XCTAssertFalse(stored.url?.absoluteString.contains(part) ?? true, part)
        }
        var headers: [String: String] = [:]
        for (name, value) in stored.allHeaderFields { headers["\(name)".lowercased()] = "\(value)" }
        let stamp = VividArtworkFreshness.storedAtHeader.lowercased()
        XCTAssertEqual(headers.removeValue(forKey: stamp), String(Int(clock.now.timeIntervalSince1970)))
        // A random name for this copy, nothing taken from the link.
        let copy = try XCTUnwrap(headers.removeValue(forKey: VividArtworkFreshness.copyHeader.lowercased()))
        XCTAssertNotNil(UUID(uuidString: copy))
        XCTAssertEqual(headers, [
            "age": "5", "cache-control": Self.month, "content-length": "4096", "content-type": "image/webp",
            "date": "Wed, 07 Oct 2026 12:00:00 GMT", "etag": "\"v1\"", "expires": "Fri, 06 Nov 2026 12:00:00 GMT",
            "last-modified": "Tue, 06 Oct 2026 12:00:00 GMT",
        ])
        // `Vary` isn't stored, or the cache would never return the entry.
        XCTAssertEqual(Set(headers.keys), Set(VividArtworkFreshness.keptHeaders.map { $0.lowercased() }).subtracting(["vary"]))
        // No signature, cookie or other header's value reached the disk.
        for value in headers.values {
            XCTAssertFalse(value.contains("sig="), value)
            XCTAssertFalse(value.contains("secret"), value)
        }
    }

    // MARK: Home snapshots

    /// Home evicts the artwork a refreshed snapshot stops showing. A refresh
    /// that only brings new signatures must keep the bytes its new links
    /// read, and have nothing to warm.
    func testAHomeRefreshThatOnlyChangesSignaturesKeepsTheArtworkOnDisk() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": Self.month], body: body) }
        let pipeline = makePipeline()
        let departed = "https://signed-artwork.invalid/api/v2/artwork/posters/departed.w500.webp"
        let previous = Set([Self.signed(1), Self.signed(1, of: departed)].map { URL(string: $0)! })
        for url in previous { _ = try await pipeline.data(for: VividImageRequest(url: url, cacheScope: scope)) }
        XCTAssertEqual(SignedArtworkStub.requests.count, 2)
        let usage = await settledDiskUsage(of: pipeline.cache.responses(for: scope))
        XCTAssertGreaterThan(usage, 0)

        // The refreshed snapshot: the same poster under a new signature, and
        // one title gone.
        let desired = Set([URL(string: Self.signed(2))!])
        let missing = TVHomeMetadataCache.evictArtwork(
            previous.subtracting(desired), keeping: desired, from: pipeline.cache, cacheScope: scope)
        XCTAssertEqual(missing, [], "Nothing is left to warm")
        try await waitUntil("The departed title's artwork was evicted") {
            !pipeline.cache.containsData(for: self.request(Self.signed(2, of: departed)))
        }
        XCTAssertTrue(pipeline.cache.containsData(for: request(Self.signed(2))))
        let shown = try await pipeline.data(for: request(Self.signed(2)))
        XCTAssertEqual(shown, body)
        XCTAssertEqual(SignedArtworkStub.requests.count, 2, "The new signature read the disk")

        // A superseded pass must not remove a poster the next pass needs.
        let cache = pipeline.cache
        let cacheScope = scope
        await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = TVHomeMetadataCache.evictArtwork(desired, keeping: [], from: cache, cacheScope: cacheScope)
        }.value
        XCTAssertTrue(cache.containsData(for: request(Self.signed(3))))

        // A snapshot that drops the poster altogether still evicts it.
        let cleared = TVHomeMetadataCache.evictArtwork(desired, keeping: [], from: pipeline.cache, cacheScope: scope)
        XCTAssertEqual(cleared, [])
        try await waitUntil("The poster was evicted") { !pipeline.cache.containsData(for: self.request(Self.signed(3))) }
    }

    // MARK: Removal

    func testEveryRemovalClearsTheEntryWhateverSignatureAsks() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": Self.month], body: body) }
        let pipeline = makePipeline()
        // One server with two addresses: the entry was stored through the
        // second, and the removal names the first.
        let previous = VividImageRequest.addressVariants
        VividImageRequest.addressVariants = { url in
            [url, URL(string: url.absoluteString.replacingOccurrences(of: "//other.invalid/", with: "//signed-artwork.invalid/"))!]
        }
        defer { VividImageRequest.addressVariants = previous }
        let removals: [(String, @Sendable (VividImagePipeline, String) async -> Void)] = [
            ("removeCachedData", { pipeline, scope in
                pipeline.cache.removeCachedData(for: VividImageRequest(exactURL: URL(string: Self.signed(7))!, cacheScope: scope))
            }),
            ("removeCachedArtwork", { pipeline, scope in
                let elsewhere = Self.signed(8).replacingOccurrences(of: "//signed-artwork.invalid/", with: "//other.invalid/")
                await pipeline.removeCachedArtwork(for: [URL(string: elsewhere)!], scope: scope)
            }),
            ("removeAllArtwork", { pipeline, scope in await pipeline.removeAllArtwork(inScope: scope) }),
        ]
        var expected = 0
        for (name, remove) in removals {
            _ = try await pipeline.data(for: request(Self.signed(1)))
            expected += 1
            XCTAssertEqual(SignedArtworkStub.requests.count, expected, name)
            XCTAssertTrue(pipeline.cache.containsData(for: request(Self.signed(2))), name)
            await remove(pipeline, scope)
            try await waitUntil("\(name) cleared the entry") {
                !pipeline.cache.containsData(for: self.request(Self.signed(1)))
                    && !pipeline.cache.containsData(for: self.request(Self.signed(2)))
            }
        }
        // And the bytes really are gone: the next load asks the server.
        _ = try await pipeline.data(for: request(Self.signed(3)))
        XCTAssertEqual(SignedArtworkStub.requests.count, expected + 1)
    }

    func testRemovingArtworkStopsAnotherSignaturesDownloadFromStoringIt() async throws {
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": Self.month], body: Self.bytes(4096)) }
        SignedArtworkStub.holdResponses()
        let pipeline = makePipeline()
        let loading = Task { [request = request(Self.signed(1))] in try await pipeline.data(for: request) }
        defer { loading.cancel(); SignedArtworkStub.releaseResponses() }
        try await waitUntil("The signed download started") { SignedArtworkStub.requests.count == 1 }
        await pipeline.removeCachedArtwork(for: [URL(string: Self.signed(2))!], scope: scope)
        try await waitUntil("The removal stopped the transfer") { SignedArtworkStub.stops == 1 }
        SignedArtworkStub.releaseResponses()
        do { _ = try await loading.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(pipeline.cache.containsData(for: request(Self.signed(1))))
    }

    /// The window after a download's answer has arrived and its cancellation
    /// has been checked, and before it is written: a removal there must
    /// still win.
    func testARemovalBetweenTheAnswerAndItsWriteKeepsTheArtworkRemoved() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": Self.month], body: body) }
        let removals: [(name: String, cancels: Bool, remove: @Sendable (VividImagePipeline, VividImageRequest) async -> Void)] = [
            ("removeCachedData", false, { pipeline, request in pipeline.cache.removeCachedData(for: request) }),
            ("removeCachedArtwork", true, { pipeline, request in
                await pipeline.removeCachedArtwork(for: [request.url], scope: request.cacheScope)
            }),
            ("removeAllArtwork", true, { pipeline, request in await pipeline.removeAllArtwork(inScope: request.cacheScope) }),
            ("cancelForAccountSwitch", true, { pipeline, _ in await pipeline.cancelForAccountSwitch() }),
        ]
        let pipeline = makePipeline()
        defer { pipeline.debugBeforeSignedStore = nil }
        for (index, removal) in removals.enumerated() {
            let link = "https://signed-artwork.invalid/window/\(index).webp"
            let other = request(Self.signed(2, of: link))
            let reached = OSAllocatedUnfairLock(initialState: false)
            pipeline.debugBeforeSignedStore = { [weak pipeline] in
                guard let pipeline else { return }
                reached.withLock { $0 = true }
                await removal.remove(pipeline, other)
            }
            do {
                let data = try await pipeline.data(for: request(Self.signed(1, of: link)))
                XCTAssertEqual(data, body, removal.name)
                XCTAssertFalse(removal.cancels, "\(removal.name) cancels the download it interrupts")
            } catch {
                XCTAssertTrue(removal.cancels && error is CancellationError, "\(removal.name): \(error)")
            }
            XCTAssertTrue(reached.withLock { $0 }, removal.name)
            pipeline.debugBeforeSignedStore = nil
            // Nothing was written, straight away or once the disk settles.
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertFalse(pipeline.cache.containsData(for: other), removal.name)
            // Only that download lost its write: the next one is kept.
            let again = try await pipeline.data(for: other)
            XCTAssertEqual(again, body, removal.name)
            XCTAssertEqual(SignedArtworkStub.requests.count, (index + 1) * 2, removal.name)
            XCTAssertTrue(pipeline.cache.containsData(for: request(Self.signed(3, of: link))), removal.name)
        }
    }

    /// Removing other artwork in the scope while a poster is checked
    /// doesn't stop the server's stricter answer about that poster.
    func testAnUnrelatedRemovalDoesNotStopAStricterAnswerFromLanding() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { request in
            request.value(forHTTPHeaderField: "If-None-Match") == nil
                ? .init(headers: ["Cache-Control": Self.month, "ETag": "\"v1\""], body: body)
                : .init(status: 304, headers: ["Cache-Control": "no-store"])
        }
        let pipeline = makePipeline()
        defer { pipeline.debugBeforeSignedStore = nil }
        let other = request(Self.signed(1, of: "https://signed-artwork.invalid/other.webp"))
        _ = try await pipeline.data(for: request(Self.signed(1)))
        _ = try await pipeline.data(for: other)
        clock.advance(by: 30 * 24 * 3600 + 1)
        pipeline.debugBeforeSignedStore = { [weak pipeline] in pipeline?.cache.removeCachedData(for: other) }
        let data = try await pipeline.data(for: request(Self.signed(2)))
        XCTAssertEqual(data, body)
        XCTAssertEqual(SignedArtworkStub.requests.last?.ifNoneMatch, "\"v1\"")
        // The removals reach the disk a moment later.
        try await waitUntil("Both entries are gone, the poster because the answer said not to keep it") {
            !pipeline.cache.containsData(for: other) && !pipeline.cache.containsData(for: self.request(Self.signed(3)))
        }
    }

    /// A `no-cache` that arrives when the entry's `Expires` has already
    /// passed changes neither lifetime, but is still written, so a later
    /// launch doesn't let an answer with only a new `Expires` trust it.
    func testANewDirectiveIsWrittenWhenNeitherLifetimeChanges() async throws {
        let body = Self.bytes(4096)
        let expires = Self.httpDate(clock.now.addingTimeInterval(60))
        SignedArtworkStub.setReply { request in
            request.value(forHTTPHeaderField: "If-None-Match") == nil
                ? .init(headers: ["Expires": expires, "ETag": "\"v1\""], body: body)
                : .init(status: 304, headers: ["Cache-Control": "private, no-cache", "ETag": "\"v1\""])
        }
        let first = makePipeline()
        _ = try await first.data(for: request(Self.signed(1)))
        clock.advance(by: 120)
        _ = try await first.data(for: request(Self.signed(2)))
        XCTAssertEqual(SignedArtworkStub.requests.count, 2)

        let second = makePipeline()
        try await waitUntil("The new directive reached the disk") {
            self.storedHeader("Cache-Control", in: second) == "private, no-cache"
        }
        let later = Self.httpDate(clock.now.addingTimeInterval(3600))
        SignedArtworkStub.setReply { _ in .init(status: 304, headers: ["Expires": later]) }
        for signature in 3...4 {
            let data = try await second.data(for: request(Self.signed(signature)))
            XCTAssertEqual(data, body)
        }
        XCTAssertEqual(SignedArtworkStub.requests.count, 4, "still checked every time")
    }

    /// The same answer, from a copy that had already been cached upstream
    /// for a minute, isn't written again each time it's confirmed.
    func testAnUnchangedConfirmationWithAnAgeIsNotWrittenAgain() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { request in
            request.value(forHTTPHeaderField: "If-None-Match") == nil
                ? .init(headers: ["Cache-Control": "private, max-age=3600", "ETag": "\"v1\""], body: body)
                : .init(status: 304, headers: ["Cache-Control": "private, max-age=3600", "ETag": "\"v1\"", "Age": "60"])
        }
        let pipeline = makePipeline()
        let stamp = VividArtworkFreshness.storedAtHeader
        _ = try await pipeline.data(for: request(Self.signed(1)))
        let written = String(Int(clock.now.timeIntervalSince1970))
        for signature in 2...4 {
            clock.advance(by: 3601)
            _ = try await pipeline.data(for: request(Self.signed(signature)))
            XCTAssertEqual(SignedArtworkStub.requests.count, signature)
            XCTAssertEqual(storedHeader(stamp, in: pipeline), written)
        }
    }

    func testConfirmationOnlyRefreshesTheCopyItChecked() throws {
        let cache = makePipeline().cache
        let url = request(Self.signed(1)).storageURL
        func store(_ body: Data, tag: String) {
            let token = cache.beginSignedDownload(at: url, scope: scope)
            defer { cache.endSignedDownload(token) }
            cache.storeSigned(body, headers: ["Cache-Control": "max-age=60", "ETag": tag],
                              at: url, scope: scope, unlessRemovedSince: token)
        }

        let original = Self.bytes(4096)
        store(original, tag: "\"v1\"")
        // Pause the first read between fetching the response and looking up its confirmation.
        let snapshot = try XCTUnwrap(cache.storedResponse(at: url, scope: scope))
        store(Self.bytes(4096, seed: 2), tag: "\"v2\"")
        clock.advance(by: 61)
        let replacement = try XCTUnwrap(cache.signedEntry(at: url, scope: scope))
        XCTAssertFalse(replacement.isFresh)
        let token = cache.beginSignedDownload(at: url, scope: scope)
        defer { cache.endSignedDownload(token) }
        cache.confirmSigned(replacement, headers: ["Cache-Control": "max-age=3600"],
                            at: url, scope: scope, unlessRemovedSince: token)
        let confirmed = try XCTUnwrap(cache.signedEntry(at: url, scope: scope))
        XCTAssertTrue(confirmed.isFresh)
        XCTAssertEqual(confirmed.headers["ETag"], "\"v2\"")

        let earlier = try XCTUnwrap(cache.signedEntry(from: snapshot, scope: scope))
        XCTAssertNotEqual(earlier.copy, confirmed.copy)
        XCTAssertEqual(earlier.data, original)
        XCTAssertEqual(earlier.headers["ETag"], "\"v1\"")
        XCTAssertEqual(earlier.headers["Cache-Control"], "max-age=60")
        XCTAssertFalse(earlier.isFresh)
    }

    func testLaterNoStoreRemovesTheBodyAnEarlierConfirmationRewrote() throws {
        try checkNoStoreAfterRewrite(noStoreStartedFirst: false)
    }

    func testEarlierNoStoreRemovesTheBodyALaterConfirmationRewrote() throws {
        try checkNoStoreAfterRewrite(noStoreStartedFirst: true)
    }

    private func checkNoStoreAfterRewrite(noStoreStartedFirst: Bool) throws {
        let cache = makePipeline().cache
        let url = request(Self.signed(1)).storageURL
        let seed = cache.beginSignedDownload(at: url, scope: scope)
        cache.storeSigned(Self.bytes(4096), headers: ["Cache-Control": "no-cache", "ETag": "\"v1\""],
                          at: url, scope: scope, unlessRemovedSince: seed)
        cache.endSignedDownload(seed)
        // Two retries read the same stale body before either answer arrives.
        let first = cache.beginSignedDownload(at: url, scope: scope)
        let second = cache.beginSignedDownload(at: url, scope: scope)
        defer {
            cache.endSignedDownload(first)
            cache.endSignedDownload(second)
        }
        let stale = try XCTUnwrap(cache.signedEntry(at: url, scope: scope))
        XCTAssertFalse(stale.isFresh)
        cache.confirmSigned(stale, headers: ["Cache-Control": Self.month], at: url, scope: scope,
                            unlessRemovedSince: noStoreStartedFirst ? second : first)
        let rewritten = try XCTUnwrap(cache.signedEntry(at: url, scope: scope))
        XCTAssertTrue(rewritten.isFresh)
        XCTAssertEqual(rewritten.copy, stale.copy)
        let response = try XCTUnwrap(cache.storedResponse(at: url, scope: scope)?.response as? HTTPURLResponse)
        let revision = try XCTUnwrap(response.value(forHTTPHeaderField: VividArtworkFreshness.revisionHeader))
        XCTAssertNotEqual(revision, stale.copy)
        cache.confirmSigned(stale, headers: ["Cache-Control": "no-store"], at: url, scope: scope,
                            unlessRemovedSince: noStoreStartedFirst ? first : second)
        XCTAssertNil(cache.signedEntry(at: url, scope: scope))
    }

    /// A check that finds its copy removed and downloaded again while it
    /// waited leaves the new copy alone, even when the bytes and headers
    /// are the same.
    func testAnAnswerAboutARemovedCopyIsNotAppliedToItsReplacement() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { request in
            request.value(forHTTPHeaderField: "If-None-Match") == nil
                ? .init(headers: ["Cache-Control": "private, no-cache", "ETag": "\"v1\""], body: body)
                : .init(status: 304, headers: ["Cache-Control": "no-store"])
        }
        let pipeline = makePipeline()
        defer { pipeline.debugBeforeSignedStore = nil }
        // `no-cache`, so the next load checks straight away: the first copy,
        // its replacement and the answer all fall in the same second.
        _ = try await pipeline.data(for: request(Self.signed(1)))
        let refilled = OSAllocatedUnfairLock(initialState: false)
        let original = request(Self.signed(1))
        let scope = self.scope
        let freshHeaders = ["Cache-Control": "private, no-cache", "ETag": "\"v1\""]
        pipeline.debugBeforeSignedStore = { [weak pipeline] in
            guard let pipeline, !refilled.withLock({ $0 }) else { return }
            refilled.withLock { $0 = true }
            // Removed, then stored again in the same second, identically.
            pipeline.cache.removeCachedData(for: original)
            let token = pipeline.cache.beginSignedDownload(at: original.storageURL, scope: scope)
            pipeline.cache.storeSigned(body, headers: freshHeaders, at: original.storageURL, scope: scope,
                                       unlessRemovedSince: token)
            pipeline.cache.endSignedDownload(token)
        }
        _ = try await pipeline.data(for: request(Self.signed(2)))
        XCTAssertTrue(refilled.withLock { $0 })
        XCTAssertEqual(SignedArtworkStub.requests.last?.ifNoneMatch, "\"v1\"")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(pipeline.cache.containsData(for: request(Self.signed(3))),
                      "the old copy's no-store doesn't remove its replacement")
    }

    /// A download that lost its write to a removal doesn't take the copy
    /// stored since with it, even when its answer says to keep nothing. The
    /// copy it was asked over is still its to remove.
    func testAnAnswerNotToStoreDoesNotRemoveACopyStoredSince() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { request in
            request.value(forHTTPHeaderField: "If-None-Match") == nil
                ? .init(headers: ["Cache-Control": "private, no-cache", "ETag": "\"v1\""], body: body)
                : .init(headers: ["Cache-Control": "no-store"], body: body)
        }
        let pipeline = makePipeline()
        defer { pipeline.debugBeforeSignedStore = nil }
        _ = try await pipeline.data(for: request(Self.signed(1)))
        let replaced = OSAllocatedUnfairLock(initialState: false)
        let original = request(Self.signed(1))
        let scope = self.scope
        pipeline.debugBeforeSignedStore = { [weak pipeline] in
            guard let cache = pipeline?.cache, !replaced.withLock({ $0 }) else { return }
            replaced.withLock { $0 = true }
            cache.removeCachedData(for: original)
            let token = cache.beginSignedDownload(at: original.storageURL, scope: scope)
            cache.storeSigned(body, headers: ["Cache-Control": Self.month, "ETag": "\"v2\""], at: original.storageURL,
                              scope: scope, unlessRemovedSince: token)
            cache.endSignedDownload(token)
        }
        _ = try await pipeline.data(for: request(Self.signed(2)))
        pipeline.debugBeforeSignedStore = nil
        XCTAssertTrue(replaced.withLock { $0 })
        XCTAssertEqual(SignedArtworkStub.requests.last?.ifNoneMatch, "\"v1\"")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(storedHeader("ETag", in: pipeline), "\"v2\"", "the answer about the removed copy leaves its replacement")
        // An account switch stops the write too, but removes nothing, so the
        // copy the download was asked over is still there for it to remove.
        clock.advance(by: 30 * 24 * 3600 + 1)
        pipeline.debugBeforeSignedStore = { [weak pipeline] in pipeline?.cache.invalidateWrites() }
        _ = try await pipeline.data(for: request(Self.signed(3)))
        XCTAssertEqual(SignedArtworkStub.requests.last?.ifNoneMatch, "\"v2\"")
        try await waitUntil("The copy the server said not to keep is gone") {
            !pipeline.cache.containsData(for: self.request(Self.signed(4)))
        }
    }

    /// Removing one poster while another downloads leaves the other's answer
    /// to be kept, so its next signature reads it from disk.
    func testRemovingOtherArtworkKeepsADownloadsAnswer() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": Self.month], body: body) }
        let pipeline = makePipeline()
        defer { pipeline.debugBeforeSignedStore = nil }
        let removed = request(Self.signed(1, of: "https://signed-artwork.invalid/removed.webp"))
        _ = try await pipeline.data(for: removed)
        let reached = OSAllocatedUnfairLock(initialState: false)
        pipeline.debugBeforeSignedStore = { [weak pipeline] in
            reached.withLock { $0 = true }
            await pipeline?.removeCachedArtwork(for: [removed.url], scope: removed.cacheScope)
        }
        let data = try await pipeline.data(for: request(Self.signed(1)))
        pipeline.debugBeforeSignedStore = nil
        XCTAssertEqual(data, body)
        XCTAssertTrue(reached.withLock { $0 })
        // The removal reaches the disk a moment later.
        try await waitUntil("The other poster's answer is kept, and the removed poster is gone") {
            pipeline.cache.containsData(for: self.request(Self.signed(2))) && !pipeline.cache.containsData(for: removed)
        }
        _ = try await pipeline.data(for: request(Self.signed(2)))
        XCTAssertEqual(SignedArtworkStub.requests.count, 2)
    }

    /// Two downloads of one poster can overlap, as when a signature the
    /// server turned down is tried again beside a newer one. The answer to
    /// the download that started later is the newer, whichever arrives first.
    func testAnOlderDownloadsAnswerDoesNotReplaceANewerOne() async throws {
        let older = Self.bytes(4096, seed: 1)
        let newer = Self.bytes(4096, seed: 2)
        func headers(_ tag: String) -> [String: String] { ["Cache-Control": Self.month, "ETag": tag] }
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": Self.month, "ETag": "\"v1\""], body: older) }
        let pipeline = makePipeline()
        defer { pipeline.debugBeforeSignedStore = nil }
        let poster = request(Self.signed(1))
        let scope = self.scope
        let newerHeaders = headers("\"v2\"")
        pipeline.debugBeforeSignedStore = { [weak pipeline] in
            guard let cache = pipeline?.cache else { return }
            // Started after the download under way, and answered before it.
            let token = cache.beginSignedDownload(at: poster.storageURL, scope: scope)
            cache.storeSigned(newer, headers: newerHeaders, at: poster.storageURL, scope: scope, unlessRemovedSince: token)
            cache.endSignedDownload(token)
        }
        let data = try await pipeline.data(for: poster)
        pipeline.debugBeforeSignedStore = nil
        XCTAssertEqual(data, older, "the caller still gets what its own download fetched")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(storedHeader("ETag", in: pipeline), "\"v2\"")
        XCTAssertEqual(pipeline.cache.signedEntry(at: poster.storageURL, scope: scope)?.data, newer)
        // Arriving in the order they started, each replaces the one before.
        let cache = pipeline.cache
        let first = cache.beginSignedDownload(at: poster.storageURL, scope: scope)
        let second = cache.beginSignedDownload(at: poster.storageURL, scope: scope)
        cache.storeSigned(older, headers: headers("\"v3\""), at: poster.storageURL, scope: scope, unlessRemovedSince: first)
        XCTAssertEqual(storedHeader("ETag", in: pipeline), "\"v3\"")
        cache.storeSigned(newer, headers: headers("\"v4\""), at: poster.storageURL, scope: scope, unlessRemovedSince: second)
        cache.endSignedDownload(first)
        cache.endSignedDownload(second)
        XCTAssertEqual(storedHeader("ETag", in: pipeline), "\"v4\"")
        XCTAssertEqual(cache.signedEntry(at: poster.storageURL, scope: scope)?.data, newer)
    }

    func testAgeCanOnlyShortenFreshness() {
        func lifetime(_ maxAge: String, age: String) -> TimeInterval? {
            VividArtworkFreshness.lifetime(of: ["Cache-Control": "max-age=" + maxAge, "Age": age], receivedAt: Date())
        }
        XCTAssertEqual(lifetime("0", age: "-60"), 0)
        XCTAssertEqual(lifetime("120", age: "-60"), 120)
        XCTAssertEqual(lifetime("120", age: "60"), 60)
    }

    /// A comma inside a quoted directive value doesn't split it.
    func testQuotedDirectiveValuesAreReadWhole() {
        let headers = ["Cache-Control": "private=\"X-A, no-store, X-B\", max-age=600"]
        XCTAssertEqual(VividArtworkFreshness.cacheControlDirectives(of: headers),
                       ["private=\"x-a, no-store, x-b\"", "max-age=600"])
        XCTAssertEqual(VividArtworkFreshness.lifetime(of: headers, receivedAt: Date()), 600)
        XCTAssertEqual(VividArtworkFreshness.directiveNames(of: headers), ["private", "max-age"])
        XCTAssertNil(VividArtworkFreshness.lifetime(of: ["Cache-Control": "no-store, private=\"a\""], receivedAt: Date()))
    }

    /// A "not modified" naming another version than the one asked about
    /// doesn't relabel the stored bytes: the image itself is fetched.
    func testANotModifiedForAnotherVersionFetchesTheImage() async throws {
        let first = Self.bytes(4096, seed: 1)
        let replaced = Self.bytes(4096, seed: 2)
        SignedArtworkStub.setReply { request in
            request.value(forHTTPHeaderField: "If-None-Match") == nil
                ? .init(headers: ["Cache-Control": "private, max-age=60", "ETag": "\"v1\""], body: first)
                : .init(status: 304, headers: ["Cache-Control": "private, max-age=60", "ETag": "\"v2\""])
        }
        let pipeline = makePipeline()
        _ = try await pipeline.data(for: request(Self.signed(1)))
        clock.advance(by: 61)
        SignedArtworkStub.setReply { request in
            request.value(forHTTPHeaderField: "If-None-Match") == nil
                ? .init(headers: ["Cache-Control": "private, max-age=60", "ETag": "\"v2\""], body: replaced)
                : .init(status: 304, headers: ["Cache-Control": "private, max-age=60", "ETag": "\"v2\""])
        }
        let data = try await pipeline.data(for: request(Self.signed(2)))
        XCTAssertEqual(data, replaced)
        XCTAssertEqual(SignedArtworkStub.requests.suffix(2).map(\.ifNoneMatch), ["\"v1\"", nil])
        try await waitUntil("The new version is stored") { self.storedHeader("ETag", in: pipeline) == "\"v2\"" }
        // A weak marker alone isn't another version.
        clock.advance(by: 61)
        SignedArtworkStub.setReply { _ in .init(status: 304, headers: ["Cache-Control": "private, max-age=60", "ETag": "W/\"v2\""]) }
        let confirmed = try await pipeline.data(for: request(Self.signed(3)))
        XCTAssertEqual(confirmed, replaced)
        XCTAssertEqual(SignedArtworkStub.requests.count, 4)
    }

    /// `Vary: *` keeps an answer from being reused for another signature.
    func testAnAnswerThatVariesOnEverythingIsNotShared() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": "max-age=3600", "Vary": "*"], body: body) }
        let pipeline = makePipeline()
        for signature in 1...2 { _ = try await pipeline.data(for: request(Self.signed(signature))) }
        XCTAssertEqual(SignedArtworkStub.requests.count, 2)
        XCTAssertFalse(pipeline.cache.containsData(for: request(Self.signed(3))))
        XCTAssertEqual(VividArtworkFreshness.lifetime(of: ["Cache-Control": "max-age=60", "Vary": "Accept"], receivedAt: Date()), 60)
    }

    /// An Amazon link whose signing time can't be read isn't treated as
    /// signed, so it keeps its own entry.
    func testAnAmazonLinkWithAnUnreadableDateKeepsItsAddress() {
        let base = "https://cdn.example.com/a.jpg?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=key%2F20261007%2Fus-east-1%2Fs3%2Faws4_request"
            + "&X-Amz-SignedHeaders=host&X-Amz-Expires=60&X-Amz-Signature=0f1e2d"
        for date in ["invalid", "20261399T999999Z", "20260230T120000Z"] {
            let invalid = URL(string: base + "&X-Amz-Date=\(date)")!
            XCTAssertEqual(VividSignedArtwork.storageURL(for: invalid), invalid, date)
        }
        let valid = URL(string: base + "&X-Amz-Date=20261007T120000Z")!
        XCTAssertNotEqual(VividSignedArtwork.storageURL(for: valid), valid)
    }

    func testAccountSwitchCancelsASignedDownload() async throws {
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": Self.month], body: Self.bytes(4096)) }
        SignedArtworkStub.holdResponses()
        let pipeline = makePipeline()
        let loading = Task { [request = request(Self.signed(1))] in try await pipeline.data(for: request) }
        defer { loading.cancel(); SignedArtworkStub.releaseResponses() }
        try await waitUntil("The signed download started") { SignedArtworkStub.requests.count == 1 }
        await pipeline.cancelForAccountSwitch()
        try await waitUntil("The account switch stopped the transfer") { SignedArtworkStub.stops == 1 }
        do { _ = try await loading.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(pipeline.cache.containsData(for: request(Self.signed(1))))
    }

    /// `URLCache` writes to disk after its call returns, and until an entry's
    /// write has got there it drops another write to the same entry: the
    /// earlier one stays. A removal lands later too. The cache answers with
    /// the latest change at once, and gives the disk a change that came
    /// close behind another again, so the next launch reads it too.
    func testAChangeCloseBehindAnotherIsNotLost() async throws {
        let pipeline = makePipeline()
        let cache = pipeline.cache
        let poster = request(Self.signed(1))
        let scope = self.scope
        let older = Self.bytes(4096, seed: 1)
        let newer = Self.bytes(4096, seed: 2)
        func store(_ data: Data, _ tag: String) {
            let token = cache.beginSignedDownload(at: poster.storageURL, scope: scope)
            cache.storeSigned(data, headers: ["Cache-Control": Self.month, "ETag": tag], at: poster.storageURL, scope: scope,
                              unlessRemovedSince: token)
            cache.endSignedDownload(token)
        }
        // Two writes with nothing between them.
        store(older, "\"v1\"")
        store(newer, "\"v2\"")
        XCTAssertEqual(storedHeader("ETag", in: pipeline), "\"v2\"", "the cache answers with the later one at once")
        XCTAssertEqual(cache.signedEntry(at: poster.storageURL, scope: scope)?.data, newer)
        let relaunched = makePipeline()
        try await waitUntil("The later write reached the disk") { self.storedHeader("ETag", in: relaunched) == "\"v2\"" }
        XCTAssertEqual(relaunched.cache.signedEntry(at: poster.storageURL, scope: scope)?.data, newer)

        // A removal, then a write straight behind it.
        cache.removeCachedData(for: poster)
        XCTAssertFalse(cache.containsData(for: poster), "gone at once")
        store(older, "\"v3\"")
        XCTAssertEqual(storedHeader("ETag", in: pipeline), "\"v3\"")
        try await waitUntil("The write after the removal reached the disk") { self.storedHeader("ETag", in: relaunched) == "\"v3\"" }

        // A write, then a removal straight behind it.
        store(newer, "\"v4\"")
        cache.removeCachedData(for: poster)
        XCTAssertFalse(cache.containsData(for: poster))
        try await waitUntil("The removal reached the disk") { !relaunched.cache.containsData(for: poster) }
        // Still gone once every check the cache makes has run.
        try await Task.sleep(for: .seconds(VividImageCache.settleInterval * 2.5))
        XCTAssertFalse(relaunched.cache.containsData(for: poster))
        XCTAssertFalse(cache.containsData(for: poster))
    }

    // MARK: Shared downloads

    func testTwoSignaturesLoadingAtOnceShareOneDownload() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": Self.month], body: body) }
        SignedArtworkStub.holdResponses()
        let pipeline = makePipeline()
        let first = Task { [request = request(Self.signed(1))] in try await pipeline.data(for: request) }
        let second = Task { [request = request(Self.signed(2))] in try await pipeline.data(for: request) }
        defer { first.cancel(); second.cancel(); SignedArtworkStub.releaseResponses() }
        try await waitUntil("Both signatures joined one download") {
            await pipeline.debugDataFlightWaiterCount(for: self.request(Self.signed(3))) == 2
        }
        SignedArtworkStub.releaseResponses()
        let (one, two) = try await (first.value, second.value)
        XCTAssertEqual(one, body)
        XCTAssertEqual(two, body)
        XCTAssertEqual(SignedArtworkStub.requests.count, 1)
    }

    /// `Vary: *` also keeps an answer from a caller that joined the download
    /// with another signature: that one asks the server itself.
    func testAnAnswerThatVariesOnEverythingIsNotGivenToAnotherSignatureWaiting() async throws {
        try await checkAnAnswerIsNotShared(headers: ["Cache-Control": "max-age=3600", "Vary": "*"])
    }

    func testAnAnswerWithNoStoreIsNotGivenToAnotherSignatureWaiting() async throws {
        try await checkAnAnswerIsNotShared(headers: ["Cache-Control": "private, no-store"])
    }

    private func checkAnAnswerIsNotShared(headers: [String: String]) async throws {
        SignedArtworkStub.setReply { request in
            let second = request.url?.absoluteString == Self.signed(2)
            return .init(headers: headers, body: Self.bytes(4096, seed: second ? 2 : 1))
        }
        SignedArtworkStub.holdResponses()
        let pipeline = makePipeline()
        let first = Task { [request = request(Self.signed(1))] in try await pipeline.data(for: request) }
        let second = Task { [request = request(Self.signed(2))] in try await pipeline.data(for: request) }
        defer { first.cancel(); second.cancel(); SignedArtworkStub.releaseResponses() }
        try await waitUntil("Both signatures joined one download") {
            await pipeline.debugDataFlightWaiterCount(for: self.request(Self.signed(3))) == 2
        }
        try await waitUntil("The one download reached the server") { SignedArtworkStub.requests.count == 1 }
        SignedArtworkStub.releaseResponses()
        let (one, two) = try await (first.value, second.value)
        XCTAssertEqual(one, Self.bytes(4096, seed: 1))
        XCTAssertEqual(two, Self.bytes(4096, seed: 2))
        XCTAssertEqual(Set(SignedArtworkStub.requests.map(\.url.absoluteString)), [Self.signed(1), Self.signed(2)])
        XCTAssertEqual(SignedArtworkStub.requests.count, 2)
        XCTAssertFalse(pipeline.cache.containsData(for: request(Self.signed(3))))
    }

    func testANotModifiedAnswerThatVariesOnEverythingIsNotGivenToAnotherSignatureWaiting() async throws {
        try await checkANotModifiedAnswerIsNotShared(headers: ["Vary": "*"])
    }

    func testANotModifiedAnswerWithNoStoreIsNotGivenToAnotherSignatureWaiting() async throws {
        try await checkANotModifiedAnswerIsNotShared(headers: ["Cache-Control": "private, no-store"])
    }

    private func checkANotModifiedAnswerIsNotShared(headers: [String: String]) async throws {
        let stored = Self.bytes(4096, seed: 1)
        let replacement = Self.bytes(4096, seed: 2)
        let original = request(Self.signed(1))
        let renewed = request(Self.signed(2))
        let pipeline = makePipeline()
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": "no-cache", "ETag": "\"v1\""], body: stored) }
        _ = try await pipeline.data(for: original)

        SignedArtworkStub.setReply { request in
            request.url == original.url
                ? .init(status: 304, headers: headers)
                : .init(headers: ["Cache-Control": Self.month], body: replacement)
        }
        SignedArtworkStub.holdResponses()
        let first = Task { try await pipeline.data(for: original) }
        defer { first.cancel(); SignedArtworkStub.releaseResponses() }
        try await waitUntil("The original link asked about the stored poster") { SignedArtworkStub.requests.count == 2 }
        XCTAssertEqual(SignedArtworkStub.requests.last?.ifNoneMatch, "\"v1\"")
        let second = Task { try await pipeline.data(for: renewed) }
        defer { second.cancel() }
        try await waitUntil("The renewed link joined the revalidation") {
            await pipeline.debugDataFlightWaiterCount(for: renewed) == 2
        }
        SignedArtworkStub.releaseResponses()
        let (one, two) = try await (first.value, second.value)
        XCTAssertEqual(one, stored)
        XCTAssertEqual(two, replacement)
        XCTAssertEqual(SignedArtworkStub.requests.map(\.url), [original.url, original.url, renewed.url])
        XCTAssertNil(SignedArtworkStub.requests.last?.ifNoneMatch)
    }

    func testDiskWarmingUnderOneSignatureServesAnother() async throws {
        let body = Self.bytes(4096)
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": Self.month], body: body) }
        let pipeline = makePipeline()
        let prefetcher = VividImagePrefetcher(pipeline: pipeline, destination: .diskCache)
        defer { prefetcher.stopPrefetching() }
        prefetcher.startPrefetching(with: [request(Self.signed(1))])
        try await waitUntil("The poster was warmed onto disk") { pipeline.cache.containsData(for: self.request(Self.signed(2))) }
        let shown = try await pipeline.data(for: request(Self.signed(2)))
        XCTAssertEqual(shown, body)
        XCTAssertEqual(SignedArtworkStub.requests.count, 1)
    }

    func testInvalidSignedBodiesCannotPoisonReplacementSignatures() async throws {
        let pipeline = makePipeline()
        let bad = Data("<html>expired link</html>".utf8)
        for (type, body) in [("text/html", bad), ("image/png", Data())] {
            SignedArtworkStub.setReply { _ in
                .init(headers: ["Cache-Control": Self.month, "Content-Type": type], body: body)
            }
            do {
                _ = try await pipeline.data(for: request(Self.signed(1)))
                XCTFail("Expected a bad response")
            } catch { XCTAssertEqual((error as? URLError)?.code, .cannotDecodeContentData) }
            XCTAssertFalse(pipeline.cache.containsData(for: request(Self.signed(2))))
        }

        SignedArtworkStub.setReply { _ in
            .init(headers: ["Cache-Control": Self.month, "Content-Type": "image/png"], body: bad)
        }
        do {
            _ = try await pipeline.image(for: request(Self.signed(3)))
            XCTFail("Expected a failed decode")
        } catch { XCTAssertEqual((error as? URLError)?.code, .cannotDecodeContentData) }
        XCTAssertFalse(pipeline.cache.containsData(for: request(Self.signed(4))))
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        SignedArtworkStub.setReply { _ in
            .init(headers: ["Cache-Control": Self.month, "Content-Type": "image/png"], body: png)
        }
        _ = try await pipeline.image(for: request(Self.signed(4)))
        XCTAssertEqual(SignedArtworkStub.requests.count, 4)
    }

    func testLateDecodeFailureLeavesAReplacementCopyAlone() async throws {
        let pipeline = makePipeline()
        let first = request(Self.signed(1))
        let next = request(Self.signed(2))
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": "max-age=1"], body: Data([1, 2])) }
        pipeline.debugSuspendDecoding(true)
        let decode = Task { try await pipeline.image(for: first) }
        defer { decode.cancel(); pipeline.debugSuspendDecoding(false) }
        try await waitUntil("Decode queued") { pipeline.debugPendingDecodeCount == 1 }
        clock.advance(by: 2)
        let replacement = Self.bytes(4096)
        SignedArtworkStub.setReply { _ in .init(headers: ["Cache-Control": Self.month], body: replacement) }
        _ = try await pipeline.data(for: next)
        pipeline.debugSuspendDecoding(false)
        do { _ = try await decode.value; XCTFail("Expected a failed decode") }
        catch { XCTAssertEqual((error as? URLError)?.code, .cannotDecodeContentData) }
        XCTAssertEqual(pipeline.cache.signedEntry(at: next.storageURL, scope: scope)?.data, replacement)
    }

    // MARK: Rejected links

    func testScopeRemovalBetweenSharedRejectionAndRetryStopsTheRetry() async throws {
        let pipeline = makePipeline()
        let first = request(Self.signed(1))
        let next = request(Self.signed(2))
        SignedArtworkStub.setReply { request in
            request.url == first.url ? .init(status: 403) : .init(headers: ["Cache-Control": Self.month], body: Data([1]))
        }
        pipeline.debugBeforeSignedRetry = { [weak pipeline, scope] in
            await pipeline?.removeAllArtwork(inScope: scope)
        }
        SignedArtworkStub.holdResponses()
        let expired = Task { try await pipeline.data(for: first) }
        defer { expired.cancel(); SignedArtworkStub.releaseResponses() }
        try await waitUntil("First request started") { SignedArtworkStub.requests.count == 1 }
        let replacement = Task { try await pipeline.data(for: next) }
        defer { replacement.cancel() }
        try await waitUntil("Both signatures joined") { await pipeline.debugDataFlightWaiterCount(for: next) == 2 }
        SignedArtworkStub.releaseResponses()
        do { _ = try await expired.value; XCTFail("Expected rejection") }
        catch { XCTAssertEqual((error as? VividImageHTTPError)?.statusCode, 403) }
        do { _ = try await replacement.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(SignedArtworkStub.requests.count, 1)
        XCTAssertFalse(pipeline.cache.containsData(for: next))
    }

    func testARejectedSignedLinkIsReportedForTheLinkThatFailed() async throws {
        SignedArtworkStub.setReply { _ in .init(status: 404) }
        let rejected = RejectedLinks()
        defer { rejected.stop() }
        let pipeline = makePipeline()
        do {
            _ = try await pipeline.data(for: request(Self.signed(1)))
            XCTFail("Expected the server's refusal")
        } catch {
            XCTAssertEqual((error as? VividImageHTTPError)?.statusCode, 404)
        }
        XCTAssertEqual(rejected.links.map(\.absoluteString), [Self.signed(1)])
        XCTAssertFalse(pipeline.cache.containsData(for: request(Self.signed(1))))
    }

    func testAnOlderSignatureTurnedDownDoesNotFailItsReplacement() async throws {
        let body = Self.bytes(4096)
        let older = Self.signed(1)
        let newer = Self.signed(2)
        SignedArtworkStub.setReply { request in
            request.url!.absoluteString == older ? .init(status: 404) : .init(headers: ["Cache-Control": Self.month], body: body)
        }
        SignedArtworkStub.holdResponses()
        let rejected = RejectedLinks()
        defer { rejected.stop() }
        let pipeline = makePipeline()
        let expired = Task { [request = request(older)] in try await pipeline.data(for: request) }
        defer { expired.cancel(); SignedArtworkStub.releaseResponses() }
        try await waitUntil("The older link's download started") { SignedArtworkStub.requests.count == 1 }
        let replacement = Task { [request = request(newer)] in try await pipeline.data(for: request) }
        defer { replacement.cancel() }
        try await waitUntil("The newer link joined it") {
            await pipeline.debugDataFlightWaiterCount(for: self.request(newer)) == 2
        }
        SignedArtworkStub.releaseResponses()
        do { _ = try await expired.value; XCTFail("Expected the server's refusal") }
        catch { XCTAssertEqual((error as? VividImageHTTPError)?.statusCode, 404) }
        let data = try await replacement.value
        XCTAssertEqual(data, body)
        XCTAssertEqual(SignedArtworkStub.requests.map(\.url.absoluteString), [older, newer])
        XCTAssertEqual(rejected.links.map(\.absoluteString), [older])
    }

    // MARK: Helpers

    private func waitUntil(_ message: String, condition: () async -> Bool,
                           file: StaticString = #filePath, line: UInt = #line) async throws {
        // Long enough for a write the cache has to give the disk again.
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !(await condition()) {
            guard ContinuousClock.now < deadline else {
                XCTFail(message, file: file, line: line)
                throw URLError(.timedOut)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func httpDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: date)
    }

    /// The disk cache writes after the load returns, so its size is read once
    /// it has stopped changing.
    private func settledDiskUsage(of disk: URLCache) async -> Int {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        var last = -1
        var steady = 0
        while ContinuousClock.now < deadline {
            let usage = disk.currentDiskUsage
            steady = usage == last && usage > 0 ? steady + 1 : 0
            if steady >= 3 { return usage }
            last = usage
            try? await Task.sleep(for: .milliseconds(100))
        }
        return disk.currentDiskUsage
    }
}

/// The pipeline's clock, moved by the test.
private final class TestClock: Sendable {
    private let time = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
    var now: Date { time.withLock { $0 } }
    func advance(by seconds: TimeInterval) { time.withLock { $0 += seconds } }
}

/// The links `.vividArtworkLinkRejected` was posted for.
private final class RejectedLinks: Sendable {
    private let seen = OSAllocatedUnfairLock(initialState: [URL]())
    private let observer = OSAllocatedUnfairLock<(any NSObjectProtocol)?>(uncheckedState: nil)

    init() {
        let token = NotificationCenter.default.addObserver(forName: .vividArtworkLinkRejected, object: nil, queue: nil) { [seen] note in
            guard let link = note.object as? URL, link.host == "signed-artwork.invalid" else { return }
            seen.withLock { $0.append(link) }
        }
        observer.withLockUnchecked { $0 = token }
    }

    var links: [URL] { seen.withLock { $0 } }

    func stop() {
        if let token = observer.withLockUnchecked({ $0 }) { NotificationCenter.default.removeObserver(token) }
    }
}

/// Synthetic HTTP responses only. No server credentials or real network I/O.
private final class SignedArtworkStub: URLProtocol {
    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
    }

    struct Seen: Sendable {
        let url: URL
        let ifNoneMatch: String?
        let ifModifiedSince: String?
        /// A `Cache-Control` request header, which the pipeline never sends.
        let cachePolicyHeader: String?
    }

    // Read and written only while `lock` is held. Not a `Mutex`, because
    // `pending` holds DispatchWorkItems, which aren't Sendable.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var seen: [Seen] = []
    nonisolated(unsafe) private static var stoppedRequests = 0
    nonisolated(unsafe) private static var holdingResponses = false
    nonisolated(unsafe) private static var pending: [DispatchWorkItem] = []
    nonisolated(unsafe) private static var reply: @Sendable (URLRequest) -> Reply = { _ in Reply() }
    private var response: DispatchWorkItem?

    /// The requests that reached the server, in order.
    static var requests: [Seen] { lock.lock(); defer { lock.unlock() }; return seen }
    static var stops: Int { lock.lock(); defer { lock.unlock() }; return stoppedRequests }

    static func setReply(_ reply: @escaping @Sendable (URLRequest) -> Reply) {
        lock.lock(); defer { lock.unlock() }
        self.reply = reply
    }

    static func holdResponses() {
        lock.lock(); defer { lock.unlock() }
        holdingResponses = true
    }

    static func releaseResponses() {
        lock.lock()
        holdingResponses = false
        let responses = pending
        pending.removeAll()
        lock.unlock()
        responses.forEach { DispatchQueue.global().async(execute: $0) }
    }

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        seen = []
        stoppedRequests = 0
        holdingResponses = false
        pending.forEach { $0.cancel() }
        pending.removeAll()
        reply = { _ in Reply() }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "signed-artwork.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.seen.append(Seen(
            url: request.url!,
            ifNoneMatch: request.value(forHTTPHeaderField: "If-None-Match"),
            ifModifiedSince: request.value(forHTTPHeaderField: "If-Modified-Since"),
            cachePolicyHeader: request.value(forHTTPHeaderField: "Cache-Control")))
        let reply = Self.reply(request)
        Self.lock.unlock()
        // The reply goes out from a global queue on purpose. URLProtocol
        // isn't Sendable, so the weak reference opts out of the check. It's
        // declared, then set, because `weak let` needs Swift 6.3 and CI
        // builds with 6.2.
        nonisolated(unsafe) weak var weakSelf: SignedArtworkStub?
        weakSelf = self
        let response = DispatchWorkItem {
            guard let self = weakSelf else { return }
            let http = HTTPURLResponse(url: self.request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: reply.headers)!
            // As the HTTP loader does: the session may keep any answer the
            // server doesn't forbid, in whatever cache it has.
            let storable = reply.status == 200 && reply.headers["Cache-Control"]?.contains("no-store") != true
            self.client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: storable ? .allowed : .notAllowed)
            self.client?.urlProtocol(self, didLoad: reply.body)
            self.client?.urlProtocolDidFinishLoading(self)
        }
        self.response = response
        Self.lock.lock()
        let held = Self.holdingResponses
        if held { Self.pending.append(response) }
        Self.lock.unlock()
        if !held { DispatchQueue.global().async(execute: response) }
    }

    override func stopLoading() {
        response?.cancel()
        Self.lock.lock(); defer { Self.lock.unlock() }
        Self.stoppedRequests += 1
    }
}
