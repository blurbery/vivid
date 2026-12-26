import XCTest
import SwiftUI
@testable import Vivid

final class VividImageRetryTests: XCTestCase {
    /// As many retries as the app makes, without the 22 seconds of waiting.
    private static let noDelays = VividImageRetry.recoveryDelays.map { _ in Duration.zero }

    @MainActor
    func testVisibleFailedImageRetriesWhenAppReturnsToForeground() async throws {
        let imageURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: imageURL) }
        let failed = expectation(description: "Missing image shows an error")
        let recovered = expectation(description: "Same image request recovers on foreground")
        let request = VividImageRequest(url: imageURL, cacheScope: UUID().uuidString)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        window.rootViewController = UIHostingController(rootView:
            VividLazyImage(request: request, transaction: Transaction(animation: nil)) { state in
                if state.image != nil {
                    Color.green.onAppear { recovered.fulfill() }
                } else if state.error != nil {
                    Color.red.onAppear { failed.fulfill() }
                } else {
                    Color.clear
                }
            }
        )
        window.makeKeyAndVisible()
        await fulfillment(of: [failed], timeout: 5)

        let png = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        try png.write(to: imageURL)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await fulfillment(of: [recovered], timeout: 5)
        window.isHidden = true
    }

    /// A view may keep its bitmap up while another size of the same artwork
    /// loads, but never for other artwork, another account or another
    /// treatment, such as a spoiler-softened still.
    func testOnlyAnotherSizeOfTheSameArtworkCanStandIn() {
        let url = URL(string: "https://artwork.example/backdrop")!
        func request(_ url: URL, width: CGFloat, scope: String = "owner") -> VividImageRequest {
            PosterImageCache.displayRequest(url: url, pixelSize: CGSize(width: width, height: 600), cacheScope: scope)
        }
        let cover = request(url, width: 1398)
        let inner = request(url, width: 2007)
        XCTAssertNotEqual(cover, inner)
        XCTAssertTrue(inner.isSameArtwork(as: cover))
        XCTAssertFalse(inner.isSameArtwork(as: request(URL(string: "https://artwork.example/other")!, width: 1398)))
        XCTAssertFalse(inner.isSameArtwork(as: request(url, width: 1398, scope: "another-account")))
        var softened = cover
        softened.softening = 0.05
        XCTAssertFalse(inner.isSameArtwork(as: softened))
        XCTAssertFalse(softened.isSameArtwork(as: inner))
        var trimmed = cover
        trimmed.trimsTransparentEdges = true
        XCTAssertFalse(inner.isSameArtwork(as: trimmed))
    }

    func testRenewedSignatureCanStandInWithoutSatisfyingTheNewRequest() {
        func request(_ query: String, scope: String = "owner") -> VividImageRequest {
            VividImageRequest(exactURL: URL(string: "https://artwork.example/poster?" + query)!, cacheScope: scope)
        }
        let old = request("version=1&exp=100&sig=old")
        let renewed = request("version=1&exp=200&sig=new")
        XCTAssertNotEqual(old, renewed)
        XCTAssertNotEqual(old.key, renewed.key)
        XCTAssertTrue(old.isSameArtwork(as: renewed))
        XCTAssertFalse(old.isSameArtwork(as: request("version=2&exp=200&sig=new")))
        XCTAssertFalse(old.isSameArtwork(as: request("version=1")))
        XCTAssertFalse(old.isSameArtwork(as: request("version=1&exp=200&sig=new", scope: "other")))
        var softened = renewed
        softened.softening = 0.05
        XCTAssertFalse(old.isSameArtwork(as: softened))
    }

    func testCacheOwnershipSeparatesServerAccountAndProfile() {
        let owner = VividCacheScope.key(serverID: "s", accountID: "a", profileID: "p")
        XCTAssertEqual(owner, VividCacheScope.key(serverID: "s", accountID: "a", profileID: "p"))
        for other in [
            VividCacheScope.key(serverID: "other", accountID: "a", profileID: "p"),
            VividCacheScope.key(serverID: "s", accountID: "other", profileID: "p"),
            VividCacheScope.key(serverID: "s", accountID: "a", profileID: "other")
        ] { XCTAssertNotEqual(owner, other) }
        let url = URL(string: "https://artwork.example/avatar")!
        let first = VividImageRequest(url: url, cacheScope: owner)
        let second = VividImageRequest(url: url, cacheScope: "another-account")
        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(first.key, second.key)
        let cache = VividImageCache(costLimit: 1024, countLimit: 2, diskCapacity: 0)
        XCTAssertFalse(cache.responses(for: owner) === cache.responses(for: second.cacheScope))
    }

    func testSameURLDoesNotShareInFlightBytesAcrossAccounts() async throws {
        let flights = VividImageDataFlights()
        let url = URL(string: "https://artwork.example/avatar")!
        let started = expectation(description: "First account request started")
        let outgoing = Task {
            try await flights.load(url, scope: "first") { _ in
                started.fulfill()
                try await Task.sleep(for: .seconds(30))
                return Data([1])
            }
        }
        await fulfillment(of: [started], timeout: 2)
        defer { outgoing.cancel() }
        let other = try await flights.load(url, scope: "second") { _ in Data([2]) }
        XCTAssertEqual(other, Data([2]))
        await flights.cancelAll()
        do {
            _ = try await outgoing.value
            XCTFail("Expected cancellation of the original request")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testAccountSwitchCancelsSharedArtworkAndAllowsFreshRequest() async throws {
        let flights = VividImageDataFlights()
        let url = URL(string: "https://artwork.example/emby/Items/1/Images/Primary")!
        let started = expectation(description: "Outgoing artwork started")
        let outgoing = Task {
            try await flights.load(url) { _ in
                started.fulfill()
                try await Task.sleep(for: .seconds(30))
                return Data([1])
            }
        }
        await fulfillment(of: [started], timeout: 2)
        await flights.cancelAll()
        let fresh = try await flights.load(url) { _ in Data([2]) }
        XCTAssertEqual(fresh, Data([2]))
        do {
            _ = try await outgoing.value
            XCTFail("The outgoing account's artwork must be cancelled")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testTransientStartupFailureRecoversWithoutRecreatingView() async throws {
        var attempts = 0
        let value = try await VividImageRetry.load {
            attempts += 1
            if attempts == 1 { throw URLError(.networkConnectionLost) }
            return "poster"
        }
        XCTAssertEqual(value, "poster")
        XCTAssertEqual(attempts, 2)
    }

    func testPersistentFailureStopsAfterOneRetry() async {
        var attempts = 0
        do {
            _ = try await VividImageRetry.load { () -> Int in
                attempts += 1
                throw URLError(.timedOut)
            }
            XCTFail("Expected the failed request to finish")
        } catch { XCTAssertEqual(attempts, 2) }
    }

    func testHTTPAndCancellationFailuresAreNotRetried() async {
        for code in [URLError.Code.badServerResponse, .cancelled, .cannotDecodeContentData] {
            var attempts = 0
            do {
                _ = try await VividImageRetry.load { () -> Int in
                    attempts += 1
                    throw URLError(code)
                }
                XCTFail("Expected failure")
            } catch { XCTAssertEqual(attempts, 1) }
        }
    }

    func testCancellationDuringBackoffDoesNotStartAnotherRequest() async {
        let started = expectation(description: "First request failed")
        let task = Task {
            var attempts = 0
            do {
                _ = try await VividImageRetry.load { () -> Int in
                    attempts += 1
                    started.fulfill()
                    throw URLError(.timedOut)
                }
            } catch {}
            return attempts
        }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        let attempts = await task.value
        XCTAssertEqual(attempts, 1)
    }
    func testRecoveryClassifiesTemporaryFailuresOnly() {
        for status in [408, 500, 502, 503, 504] {
            XCTAssertTrue(VividImageRetry.isRecoverable(VividImageHTTPError(statusCode: status)))
        }
        for status in [400, 401, 403, 404, 429, 501] {
            XCTAssertFalse(VividImageRetry.isRecoverable(VividImageHTTPError(statusCode: status)))
        }
        for error in [URLError(.cancelled), URLError(.cannotDecodeContentData), URLError(.badServerResponse)] {
            XCTAssertFalse(VividImageRetry.isRecoverable(error))
        }
        XCTAssertFalse(VividImageRetry.isRecoverable(CancellationError()))
    }

    func testVisibleArtworkRecoversFromServerFailure() async throws {
        var attempts = 0
        let image = try await VividImageRetry.recover(delays: Self.noDelays) {
            attempts += 1
            if attempts == 1 { throw VividImageHTTPError(statusCode: 503) }
            return "poster"
        }
        XCTAssertEqual(image, "poster")
        XCTAssertEqual(attempts, 2)
    }

    /// The waits the app's artwork really uses, which these tests leave out.
    @MainActor
    func testVisibleArtworkWaitsLongerBeforeEachRetry() {
        XCTAssertEqual(VividImagePipeline(diskCapacity: 0).recoveryDelays, [.seconds(2), .seconds(5), .seconds(15)])
        XCTAssertEqual(VividImagePipeline(diskCapacity: 0).recoveryDelays, VividImageRetry.recoveryDelays)
    }

    func testVisibleArtworkRecoveryBudgetIsBounded() async {
        var attempts = 0
        do {
            _ = try await VividImageRetry.recover(delays: Self.noDelays) { () -> Int in
                attempts += 1
                throw VividImageHTTPError(statusCode: 503)
            }
            XCTFail("Expected recovery to stop")
        } catch { XCTAssertEqual(attempts, 4) }
    }

    func testCancellingVisibleArtworkStopsDelayedRecovery() async {
        let started = expectation(description: "Artwork request started")
        let task = Task {
            var attempts = 0
            do {
                _ = try await VividImageRetry.recover(delays: VividImageRetry.recoveryDelays) { () -> Int in
                    attempts += 1
                    started.fulfill()
                    throw VividImageHTTPError(statusCode: 503)
                }
            } catch {}
            return attempts
        }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        let attempts = await task.value
        XCTAssertEqual(attempts, 1)
    }

    func testComposedDemandTransportBudgetRemainsBounded() async {
        var attempts = 0
        do {
            _ = try await VividImageRetry.recover(delays: Self.noDelays) {
                try await VividImageRetry.load { () -> Int in
                    attempts += 1
                    throw URLError(.networkConnectionLost)
                }
            }
            XCTFail("Expected persistent transport failure")
        } catch { XCTAssertEqual(attempts, 8) }
    }

}
