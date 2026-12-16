import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The pool shares one request between callers asking for the same thing at
/// the same moment, but only for the same sign-in and profile. These cover
/// what joins a running request and what never does, with a stand-in server
/// and sign-in so nothing reaches the network or the saved session.
final class MetadataRequestPoolTests: XCTestCase {
    // MARK: Sharing

    func testCallersOnOneSignInShareARequest() async throws {
        let server = PoolTestServer()
        let signIn = PoolTestSignIn()
        let pool = MetadataRequestPool(source: server.source(signIn: signIn))

        async let first = pool.itemDetail(contentId: "movie")
        async let second = pool.itemDetail(contentId: "movie")
        await server.waitForRequests("detail:movie", count: 1)
        await signIn.waitForCallers(2)
        await server.releaseAll()

        let titles = try await [first.title, second.title]
        XCTAssertEqual(titles, ["answer 1", "answer 1"])
        let requests = await server.requests("detail:movie")
        XCTAssertEqual(requests, 1)
    }

    func testAFinishedRequestIsNotKeptForTheNextCaller() async throws {
        let server = PoolTestServer()
        await server.releaseAll()
        let pool = MetadataRequestPool(source: server.source(signIn: PoolTestSignIn()))

        let first = try await pool.watchDetail(contentId: "movie")
        let second = try await pool.watchDetail(contentId: "movie")

        XCTAssertEqual([first.title, second.title], ["answer 1", "answer 2"])
    }

    // MARK: Sign-in and profile

    func testAProfileSwitchNeverJoinsThePreviousProfilesRequest() async throws {
        let server = PoolTestServer()
        let signIn = PoolTestSignIn(profile: "profile-a")
        let pool = MetadataRequestPool(source: server.source(signIn: signIn))

        async let before = pool.itemDetail(contentId: "movie")
        await server.waitForRequests("detail:movie", count: 1)
        signIn.use(profile: "profile-b")
        async let after = pool.itemDetail(contentId: "movie")
        await server.waitForRequests("detail:movie", count: 2)
        await server.releaseAll()

        let titles = try await [before.title, after.title]
        XCTAssertEqual(Set(titles), ["answer 1", "answer 2"], "each profile gets its own answer")
        let requests = await server.requests("detail:movie")
        XCTAssertEqual(requests, 2)
    }

    func testAServerSwitchNeverJoinsThePreviousServersRequest() async throws {
        let server = PoolTestServer()
        let signIn = PoolTestSignIn(server: "server-a")
        let pool = MetadataRequestPool(source: server.source(signIn: signIn))

        async let before = pool.seasons(seriesId: "series")
        await server.waitForRequests("seasons:series", count: 1)
        signIn.use(server: "server-b")
        async let after = pool.seasons(seriesId: "series")
        await server.waitForRequests("seasons:series", count: 2)
        await server.releaseAll()

        _ = try await [before.seasons.count, after.seasons.count]
        let requests = await server.requests("seasons:series")
        XCTAssertEqual(requests, 2)
    }

    func testANewSignInOnTheSameServerAndProfileStartsItsOwnRequest() async throws {
        let server = PoolTestServer()
        let signIn = PoolTestSignIn(server: "server-a", profile: "profile-a")
        let pool = MetadataRequestPool(source: server.source(signIn: signIn))

        async let before = pool.watchDetail(contentId: "movie")
        await server.waitForRequests("watch:movie", count: 1)
        // Signing in again keeps the server and profile but replaces the
        // credential generation.
        signIn.signInAgain()
        async let after = pool.watchDetail(contentId: "movie")
        await server.waitForRequests("watch:movie", count: 2)
        await server.releaseAll()

        let titles = try await [before.title, after.title]
        XCTAssertEqual(Set(titles), ["answer 1", "answer 2"])
    }

    func testSignedOutCallersShareWithEachOtherButNotWithASignIn() async throws {
        let server = PoolTestServer()
        let signIn = PoolTestSignIn()
        signIn.signOut()
        let pool = MetadataRequestPool(source: server.source(signIn: signIn))

        async let first = pool.itemDetail(contentId: "movie")
        async let second = pool.itemDetail(contentId: "movie")
        await server.waitForRequests("detail:movie", count: 1)
        await signIn.waitForCallers(2)
        let whileSignedOut = await server.requests("detail:movie")
        XCTAssertEqual(whileSignedOut, 1)

        signIn.signInAgain()
        async let third = pool.itemDetail(contentId: "movie")
        await server.waitForRequests("detail:movie", count: 2)
        await server.releaseAll()

        let titles = try await [first.title, second.title, third.title]
        XCTAssertEqual(titles[0], titles[1], "the signed-out callers shared one answer")
        XCTAssertNotEqual(titles[2], titles[0], "the signed-in caller got its own")
    }

    // MARK: What a request is for

    func testAReadWithExtrasNeverSharesWithOneWithoutThem() async throws {
        let server = PoolTestServer()
        let pool = MetadataRequestPool(source: server.source(signIn: PoolTestSignIn()))

        async let plain = pool.itemDetail(contentId: "movie")
        async let withExtras = pool.itemDetail(contentId: "movie", extras: true)
        await server.waitForRequests("detail:movie", count: 1)
        await server.waitForRequests("detail+extras:movie", count: 1)
        await server.releaseAll()

        _ = try await [plain.title, withExtras.title]
        let plainRequests = await server.requests("detail:movie")
        let extrasRequests = await server.requests("detail+extras:movie")
        XCTAssertEqual([plainRequests, extrasRequests], [1, 1])
    }

    func testAFreshnessRevisionStartsItsOwnRequest() async throws {
        let server = PoolTestServer()
        let signIn = PoolTestSignIn()
        let pool = MetadataRequestPool(source: server.source(signIn: signIn))

        async let old = pool.itemDetail(contentId: "movie", freshnessDiscriminator: "revision-1")
        await server.waitForRequests("detail:movie", count: 1)
        async let new = pool.itemDetail(contentId: "movie", freshnessDiscriminator: "revision-2")
        await server.waitForRequests("detail:movie", count: 2)
        async let sameAsNew = pool.itemDetail(contentId: "movie", freshnessDiscriminator: "revision-2")
        await signIn.waitForCallers(3)
        await server.releaseAll()

        let titles = try await [old.title, new.title, sameAsNew.title]
        XCTAssertNotEqual(titles[0], titles[1], "the newer revision never joins the older request")
        XCTAssertEqual(titles[1], titles[2], "the same revision still shares")
        let requests = await server.requests("detail:movie")
        XCTAssertEqual(requests, 2)
    }

    func testSeasonsOfOneSeriesEachHaveTheirOwnEpisodeRequest() async throws {
        let server = PoolTestServer()
        let signIn = PoolTestSignIn()
        let pool = MetadataRequestPool(source: server.source(signIn: signIn))

        async let seasonOne = pool.episodes(seriesId: "series", seasonNumber: 1)
        async let seasonTwo = pool.episodes(seriesId: "series", seasonNumber: 2)
        async let seasonTwoAgain = pool.episodes(seriesId: "series", seasonNumber: 2)
        await server.waitForRequests("episodes:series:1", count: 1)
        await server.waitForRequests("episodes:series:2", count: 1)
        await signIn.waitForCallers(3)
        await server.releaseAll()

        _ = try await [seasonOne.episodes.count, seasonTwo.episodes.count, seasonTwoAgain.episodes.count]
        let first = await server.requests("episodes:series:1")
        let second = await server.requests("episodes:series:2")
        XCTAssertEqual([first, second], [1, 1])
    }

    // MARK: Failure and cancellation

    func testAFailureReachesEveryWaiterAndTheNextCallerAsksAgain() async throws {
        let server = PoolTestServer()
        await server.failNext("detail:movie")
        let signIn = PoolTestSignIn()
        let pool = MetadataRequestPool(source: server.source(signIn: signIn))

        async let first: ItemDetail? = try? await pool.itemDetail(contentId: "movie")
        async let second: ItemDetail? = try? await pool.itemDetail(contentId: "movie")
        await server.waitForRequests("detail:movie", count: 1)
        await signIn.waitForCallers(2)
        await server.releaseAll()
        let failed = await [first?.title, second?.title]
        XCTAssertEqual(failed, [nil, nil], "both waiters see the one failure")

        let retried = try await pool.itemDetail(contentId: "movie")
        XCTAssertEqual(retried.title, "answer 1", "a failure is not kept")
        let requests = await server.requests("detail:movie")
        XCTAssertEqual(requests, 2)
    }

    func testOneCallerCancellingLeavesTheRequestRunningForTheOther() async throws {
        let server = PoolTestServer()
        let signIn = PoolTestSignIn()
        let pool = MetadataRequestPool(source: server.source(signIn: signIn))

        let leaving = Task { try await pool.itemDetail(contentId: "movie") }
        let staying = Task { try await pool.itemDetail(contentId: "movie") }
        await server.waitForRequests("detail:movie", count: 1)
        await signIn.waitForCallers(2)
        leaving.cancel()
        // Long enough for the cancellation to have stopped the request, had
        // it been the last caller's.
        try await Task.sleep(for: .milliseconds(50))
        await server.releaseAll()

        let kept = try await staying.value
        XCTAssertEqual(kept.title, "answer 1")
        do {
            _ = try await leaving.value
            XCTFail("A cancelled caller should not get a value")
        } catch is CancellationError {}
        let cancelledRequests = await server.cancellations("detail:movie")
        XCTAssertEqual(cancelledRequests, 0, "someone still waited for it")
        let requests = await server.requests("detail:movie")
        XCTAssertEqual(requests, 1)
    }
}

// MARK: - Stand-ins

/// The sign-in the pool scopes its requests to, changed by the test.
private final class PoolTestSignIn: Sendable {
    private struct State {
        var server: String
        var profile: String?
        var generation = UUID()
        var isSignedIn = true
        var captures = 0
    }

    private let state: Mutex<State>

    init(server: String = "server-a", profile: String? = "profile-a") {
        state = Mutex(State(server: server, profile: profile))
    }

    func use(profile: String) { state.withLock { $0.profile = profile } }

    func use(server: String) {
        state.withLock {
            $0.server = server
            $0.generation = UUID()
        }
    }

    func signInAgain() {
        state.withLock {
            $0.generation = UUID()
            $0.isSignedIn = true
        }
    }

    func signOut() { state.withLock { $0.isSignedIn = false } }

    /// Waits until `count` callers have read the sign-in, which each does
    /// once, just before it joins a request or starts one. A short pause
    /// after it lets the last of them do that.
    func waitForCallers(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while state.withLock({ $0.captures }) < count {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for caller \(count)", file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        try? await Task.sleep(for: .milliseconds(50))
    }

    var current: CapturedOrdinaryRequestAuth? {
        state.withLock { state in
            state.captures += 1
            guard state.isSignedIn else { return nil }
            return CapturedOrdinaryRequestAuth(
                account: RefreshAccountIdentity(serverId: state.server, serverURL: "https://\(state.server).invalid",
                                                credentialGenerationID: state.generation),
                credentialOwner: .persistentServer(serverId: state.server),
                accessToken: "token",
                profileId: state.profile,
                profileToken: nil
            )
        }
    }
}

/// Answers the pool's reads. Every request stays open until the test
/// releases it, and each answer is numbered so a shared one can be told from
/// one of the caller's own.
private actor PoolTestServer {
    private var started: [String: Int] = [:]
    private var cancelled: [String: Int] = [:]
    private var failing: Set<String> = []
    private var answers = 0
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    nonisolated func source(signIn: PoolTestSignIn) -> MetadataRequestPool.Source {
        MetadataRequestPool.Source(
            signIn: { signIn.current },
            itemDetail: { id, extras in
                let title = try await self.answer(extras ? "detail+extras:\(id)" : "detail:\(id)")
                return try Self.decode(ItemDetail.self, #"{"contentId":"\#(id)","type":"movie","title":"\#(title)"}"#)
            },
            seasons: { id in
                _ = try await self.answer("seasons:\(id)")
                return try Self.decode(SeasonsResponse.self, #"{"seasons":[]}"#)
            },
            episodes: { id, season in
                _ = try await self.answer("episodes:\(id):\(season)")
                return try Self.decode(EpisodesResponse.self, #"{"episodes":[]}"#)
            },
            watchDetail: { id in
                let title = try await self.answer("watch:\(id)")
                return try Self.decode(WatchDetail.self, #"{"contentId":"\#(id)","type":"movie","title":"\#(title)"}"#)
            }
        )
    }

    func failNext(_ key: String) { failing.insert(key) }

    func requests(_ key: String) -> Int { started[key, default: 0] }

    func cancellations(_ key: String) -> Int { cancelled[key, default: 0] }

    func releaseAll() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }

    /// Waits until `count` requests for `key` have reached the server.
    nonisolated func waitForRequests(_ key: String, count: Int, file: StaticString = #filePath,
                                     line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while await requests(key) < count {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for request \(count) of \(key)", file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func answer(_ key: String) async throws -> String {
        started[key, default: 0] += 1
        if !isOpen {
            await withCheckedContinuation { waiters.append($0) }
        }
        if Task.isCancelled {
            cancelled[key, default: 0] += 1
            throw CancellationError()
        }
        if failing.remove(key) != nil { throw URLError(.badServerResponse) }
        answers += 1
        return "answer \(answers)"
    }

    private static func decode<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }
}
