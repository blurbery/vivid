#if os(iOS)
import XCTest
import UserNotifications
@testable import Vivid

@MainActor
final class AvailabilityCoordinatorTests: XCTestCase {
    @MainActor
    private final class World {
        let scope = EpisodeAirScope(serverID: "server", profileID: "profile")
        let suite = UUID().uuidString
        lazy var defaults = UserDefaults(suiteName: suite)!
        var account = "owner"
        var locked = false
        var allowed = true
        var pending = false
        var source: String? = "silo"
        var playable = true
        var fail = false
        var invalidate = false
        var retry = false
        var scans = 0
        var duringPost: (@MainActor (URL) async -> Void)?
        var unavailable: String?
        var duringScan: (() -> Void)?
        var requestTarget: Int?
        var batch: [AvailabilityHit]?
        var hit = AvailabilityHit(contentID: "private-episode", seriesID: "series", season: 2, episode: 1)
        var delivered = ["download-completed-1", "vivid.episodeAir.other"]
        var links: [URL] = []
        var item: ItemDetail?
        lazy var coordinator = makeCoordinator()

        private func makeCoordinator() -> AvailabilityNotifications {
            var env = AvailabilityNotifications.Dependencies()
            env.defaults = defaults
            env.currentScope = { [unowned self] in self.scope }
            env.account = { [unowned self] _ in self.account }
            env.locked = { [unowned self] in self.locked }
            env.source = { [unowned self] in self.source }
            env.pending = { [unowned self] in self.pending }
            env.authorised = { [unowned self] in self.allowed }
            env.delivered = { [unowned self] in self.delivered }
            env.remove = { [unowned self] ids in self.delivered.removeAll { ids.contains($0) } }
            env.capture = { [unowned self] in
                CapturedOrdinaryRequestAuth(
                    account: RefreshAccountIdentity(serverId: self.scope.serverID, serverURL: "https://example.invalid",
                                                    credentialGenerationID: UUID()),
                    credentialOwner: .persistentServer(serverId: self.scope.serverID),
                    accessToken: nil, profileId: self.scope.profileID, profileToken: nil)
            }
            env.current = { _ in true }
            env.scan = { [unowned self] requests, previous, _ in
                self.scans += 1
                self.duringScan?()
                if let batch = self.batch { return (Data([1]), batch, false) }
                var target = self.hit
                if requests, let tmdb = self.requestTarget { target.requestedTMDbID = tmdb }
                let snapshot = RequestAlertSnapshot(source: self.source ?? "")
                let data = requests ? try? JSONEncoder().encode(snapshot) : Data([1])
                return (data ?? Data(), previous == nil ? [target] : [], self.retry)
            }
            env.post = { [unowned self] request in
                if self.fail { throw URLError(.timedOut) }
                self.delivered.append(request.identifier)
                XCTAssertFalse(request.content.body.contains(self.hit.contentID))
                let url = try XCTUnwrap(NotificationDeepLinkCoordinator.deepLinkURL(from: request.content.userInfo))
                self.links.append(url)
                await self.duringPost?(url)
                if self.invalidate { self.locked = true }
            }
            env.playable = { [unowned self] hit, _ in self.playable && hit.contentID != self.unavailable }
            env.requestItem = { [unowned self] _, _ in self.item }
            env.hasPIN = { _ in true }
            env.scopesWithoutPIN = { [] }
            env.anyNamesTitle = { false }
            env.hideTitles = { _ in }
            env.episodeToPlay = { _, _ in nil }
            return AvailabilityNotifications(env)
        }

        init(requests: Bool = false) {
            defaults.set(true, forKey: requests ? scope.requestsKey : scope.availableKey)
        }

        func run(force: Bool = true) async {
            await coordinator.refresh(scope: scope, force: force).value
        }

        func check(_ url: URL, _ expected: String?) async {
            let result = await coordinator.resolve(url)
            XCTAssertEqual(result, expected.map { AvailabilityTarget.item($0) })
        }

        func clean() { defaults.removePersistentDomain(forName: suite) }
    }

    func testLockedProfileAndFailedOrInvalidatedDeliveryCanRetry() async {
        let w = World()
        defer { w.clean() }
        w.locked = true
        await w.run()
        XCTAssertEqual(w.scans, 0)
        w.locked = false
        w.fail = true
        await w.run(force: false)
        w.fail = false
        w.invalidate = true
        await w.run(force: false)
        XCTAssertEqual(w.delivered.count, 2)
        w.invalidate = false
        w.locked = false
        await w.run(force: false)
        XCTAssertEqual(w.delivered.count, 3)
        XCTAssertEqual(w.scans, 3)
        await w.run(force: false)
        XCTAssertEqual(w.scans, 3)
    }

    func testCleanupIsScopedAndBothChannelsAnnounceOnce() async throws {
        for action in ["signout", "disable", "revoke", "switch"] {
            let w = World()
            defer { w.clean() }
            w.defaults.set(true, forKey: w.scope.requestsKey)
            await w.run()
            let url = try XCTUnwrap(w.links.first)
            XCTAssertEqual(w.links.count, 1)
            await w.check(url, w.hit.contentID)
            w.playable = false
            await w.check(url, nil)
            w.playable = true
            switch action {
            case "signout": await w.coordinator.refresh(scope: nil, force: true).value
            case "disable":
                w.defaults.removeObject(forKey: w.scope.availableKey)
                w.defaults.removeObject(forKey: w.scope.requestsKey)
                await w.run()
            case "revoke":
                w.allowed = false
                await w.run(force: false)
            default:
                w.account = "other"
                w.fail = true
                await w.run()
            }
            XCTAssertEqual(w.delivered, ["download-completed-1", "vivid.episodeAir.other"])
            if action != "signout" { await w.check(url, nil) }
        }
    }

    func testPendingSourcePreservesRoutesAndDoesNotThrottleRecovery() async throws {
        let w = World(requests: true)
        defer { w.clean() }
        w.hit.requestedTMDbID = 42
        await w.run()
        let url = try XCTUnwrap(w.links.first)
        let saved = w.defaults.data(forKey: w.scope.requestStateKey)
        w.pending = true
        w.source = nil
        await w.run()
        XCTAssertEqual(w.delivered.count, 3)
        XCTAssertEqual(w.defaults.data(forKey: w.scope.requestStateKey), saved)
        w.pending = false
        w.source = "silo"
        await w.run(force: false)
        XCTAssertEqual(w.scans, 2)
        XCTAssertEqual(w.links.count, 1)
        for tmdb in [41, 42] {
            w.item = try JSONDecoder().decode(ItemDetail.self, from: Data("""
            {"contentId":"series","type":"series","title":"Series","tmdbId":"\(tmdb)"}
            """.utf8))
            await w.check(url, tmdb == 42 ? "series" : nil)
        }
        w.source = nil
        await w.run()
        XCTAssertEqual(w.delivered.count, 2)
        await w.check(url, nil)
    }

    func testRetryDoesNotWaitForCooldown() async {
        let w = World()
        defer { w.clean() }
        w.retry = true
        await w.run()
        await w.run(force: false)
        XCTAssertEqual(w.scans, 2)
    }

    func testColdTapWaitsForUnlockAndPlayerAndRejectsDifferentAccount() async throws {
        let model = AppRootModel()
        let url = try XCTUnwrap(URL(string: "vivid://availability/one"))
        model.selectedAccount = { "owner" }
        model.selectingAccount = { false }
        model.returnLocked = { false }
        model.resolveAvailability = { .item($0.lastPathComponent) }
        model.handleDeepLink(url)
        XCTAssertEqual(model.pendingDeepLink, url)
        model.router.authState = .authenticated
        model.returnLocked = { true }
        model.openPendingDeepLink()
        XCTAssertEqual(model.pendingDeepLink, url)
        model.returnLocked = { false }
        model.selectingAccount = { true }
        model.openPendingDeepLink()
        model.selectedAccount = { "other" }
        model.selectingAccount = { false }
        model.openPendingDeepLink()
        XCTAssertNil(model.availabilityTap)
        model.selectingAccount = { true }
        model.handleDeepLink(url)
        model.selectingAccount = { false }
        model.router.presentPlayer(contentId: "playing")
        model.openPendingDeepLink()
        XCTAssertEqual(model.pendingDeepLink, url)
        model.router.presentedPlayer = nil
        model.openPendingDeepLink()
        await model.availabilityTap?.value
        XCTAssertEqual(model.router.presentedItemDetail?.contentId, "one")
    }

    func testPickerInterruptsValidationAndRetriesOnlyForOriginalViewer() async throws {
        for changed in [false, true] {
            let model = AppRootModel()
            model.router.authState = .authenticated
            model.returnLocked = { false }
            model.selectedAccount = { "owner" }
            model.selectingAccount = { false }
            let url = try XCTUnwrap(URL(string: "vivid://availability/item"))
            model.resolveAvailability = { [weak model] _ in
                model?.selectingAccount = { true }
                return nil
            }
            model.handleDeepLink(url)
            await model.availabilityTap?.value
            XCTAssertEqual(model.pendingDeepLink, url)
            model.selectingAccount = { false }
            model.selectedAccount = { changed ? "other" : "owner" }
            model.resolveAvailability = { _ in .item("verified") }
            model.openPendingDeepLink()
            await model.availabilityTap?.value
            XCTAssertEqual(model.router.presentedItemDetail?.contentId, changed ? nil : "verified")
        }
    }

    func testPrivateLinkCannotDisplaceQueuedSearch() throws {
        let model = AppRootModel()
        let search = try XCTUnwrap(URL(string: "vivid://search?q=movie"))
        model.pendingDeepLink = search
        model.handleDeepLink(try XCTUnwrap(URL(string: "vivid://availability/invalid")))
        XCTAssertEqual(model.pendingDeepLink, search)
    }

    func testEarlyTapWaitsForCommitAndAbortedDeliveryDoesNotResolve() async {
        for invalidate in [false, true] {
            let w = World()
            defer { w.clean() }
            w.invalidate = invalidate
            var tap: Task<AvailabilityTarget?, Never>?
            w.duringPost = { [unowned w] url in
                tap = Task { await w.coordinator.resolve(url) }
                let deadline = ContinuousClock.now.advanced(by: .seconds(2))
                while w.coordinator.pendingTapCount == 0 && ContinuousClock.now < deadline {
                    await Task.yield()
                }
                XCTAssertEqual(w.coordinator.pendingTapCount, 1)
            }
            await w.run()
            let result = await tap?.value
            XCTAssertEqual(result, invalidate ? nil : AvailabilityTarget.item(w.hit.contentID))
        }
    }

    func testReplacementWaitsForPostedRoute() async {
        let w = World()
        defer { w.clean() }
        var replacement: Task<Void, Never>?
        w.duringPost = { [unowned w] _ in
            w.duringPost = nil
            replacement = w.coordinator.refresh(scope: w.scope, force: true)
        }
        await w.run()
        await replacement?.value
        XCTAssertEqual(w.links.count, 1)
        XCTAssertEqual(w.scans, 2)
    }

    func testPauseCancelsWorkAndDoesNotAdvanceSnapshot() async {
        let w = World()
        defer { w.clean() }
        w.duringScan = { [unowned w] in w.coordinator.pause() }
        await w.run()
        XCTAssertTrue(w.links.isEmpty)
        XCTAssertNil(w.defaults.data(forKey: w.scope.episodeStateKey))
        w.duringScan = nil
        await w.run(force: false)
        XCTAssertEqual(w.links.count, 1)
    }

    func testDistinctDestinationsAndSourceChangeBypassCooldown() async {
        let w = World()
        defer { w.clean() }
        w.requestTarget = 42
        w.defaults.set(true, forKey: w.scope.requestsKey)
        await w.run()
        XCTAssertEqual(w.links.count, 2)
        w.source = "new"
        await w.run(force: false)
        XCTAssertEqual(w.scans, 4)
        XCTAssertEqual(w.delivered.count, 4)
        let count = w.links.count
        w.source = "silo"
        await w.run(force: false)
        XCTAssertEqual(w.links.count, count)
    }

    func testPendingSourceCannotSuppressCalendar() async {
        let w = World(requests: true)
        defer { w.clean() }
        await w.run()
        w.source = nil
        w.pending = true
        w.defaults.set(true, forKey: w.scope.availableKey)
        await w.run(force: false)
        XCTAssertEqual(w.links.count, 2)
    }

    func testGroupedRetryAndSeparateRequestsForOneSeries() async {
        let calendar = World()
        let requests = World(requests: true)
        defer { calendar.clean(); requests.clean() }
        let next = AvailabilityHit(contentID: "next", seriesID: "series", season: 2, episode: 2)
        calendar.batch = [calendar.hit, next]
        await calendar.run()
        await calendar.run()
        XCTAssertEqual(calendar.links.count, 1)
        calendar.unavailable = calendar.hit.contentID
        if let url = calendar.links.first { await calendar.check(url, next.destination) }
        var first = calendar.hit
        first.requestedTMDbID = 42
        first.requestKey = "first"
        requests.batch = [first]
        await requests.run()
        first.requestKey = "second"
        requests.batch = [first]
        await requests.run()
        await requests.run()
        XCTAssertEqual(requests.links.count, 2)
    }

    func testNewestTapWins() async throws {
        let model = AppRootModel()
        model.router.authState = .authenticated
        model.selectingAccount = { false }
        model.returnLocked = { false }
        var release: CheckedContinuation<Void, Never>?
        let url = try XCTUnwrap(URL(string: "vivid://availability/first"))
        model.resolveAvailability = { link in
            if link == url { await withCheckedContinuation { release = $0 } }
            return .item(link.lastPathComponent)
        }
        model.handleDeepLink(url)
        let first = model.availabilityTap
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while release == nil && ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertNotNil(release)
        model.handleDeepLink(url.appendingPathComponent("second"))
        await model.availabilityTap?.value
        release?.resume()
        await first?.value
        XCTAssertEqual(model.router.presentedItemDetail?.contentId, "second")
    }
}
#endif
