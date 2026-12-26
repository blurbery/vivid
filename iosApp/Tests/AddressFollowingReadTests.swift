import Security
import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Home's read when requests move to another of the server's addresses while
/// it's out: asked again there, once, for the same sign-in only. Every other
/// server, and every read with no move, goes out exactly as it did.
@MainActor
final class AddressFollowingReadTests: XCTestCase {
    private let home = "http://follow-home.invalid"
    private let away = "http://follow-away.invalid"
    private let native: [MediaServerProvider] = [.emby, .jellyfin]

    // MARK: A move

    func testAReadHeldAtAnAddressThatWasLeftIsAskedAgainAtTheNewOne() async throws {
        for provider in native {
            let registry = try makeRegistry(provider)
            let reads = Reads()
            let page = Task { try await self.follow(registry, reads) }
            try await waitUntil { reads.count == 1 }
            XCTAssertEqual(AddressFollowingRead.count, 1)

            let moved = await registry.useAddress(away, forServerID: registry.activeServerId!)
            XCTAssertTrue(moved)
            try await waitUntil { reads.count == 2 }
            reads.answer(2, "fresh")
            let answer = try await page.value
            XCTAssertEqual(answer, "fresh")
            // The first goes out like any other; the second is held to the
            // same sign-in, at the new address.
            XCTAssertEqual(reads.auths, [nil, auth(at: away)], provider.rawValue)
            XCTAssertEqual(reads.cancelled, [1])
            XCTAssertEqual(AddressFollowingRead.count, 0)
        }
    }

    /// Away and back again. What the first try gets late, from an address
    /// that's in use once more, doesn't pass as an answer to the second.
    func testASecondMoveEndsTheReadForGood() async throws {
        for provider in native {
            let registry = try makeRegistry(provider)
            let reads = Reads(ignoringCancellation: [1])
            let page = Task { try await self.follow(registry, reads) }
            try await waitUntil { reads.count == 1 }
            await registry.useAddress(away, forServerID: registry.activeServerId!)
            reads.answer(1, "late")
            try await waitUntil { reads.count == 2 }
            await registry.useAddress(home, forServerID: registry.activeServerId!)
            await assertIdentityChanged(page, provider.rawValue)
            XCTAssertEqual(reads.count, 2, "Never a third time")
            XCTAssertEqual(reads.cancelled, [2])
            XCTAssertEqual(AddressFollowingRead.count, 0)
        }
    }

    /// The move lands after the read is listed and before it's sent.
    func testAMoveBeforeTheReadIsSentIsNotMissed() async throws {
        for provider in native {
            let registry = try makeRegistry(provider)
            let reads = Reads(answering: "fresh")
            let id = registry.activeServerId!, away = away
            let moved = Mutex(false)
            let there = auth(at: away)
            let answer = try await AddressFollowingRead.value(registry: registry, signIn: {
                if moved.withLock({ let first = !$0; $0 = true; return first }) {
                    await registry.useAddress(away, forServerID: id)
                }
                return there
            }, read: { try await reads.next($0) })
            XCTAssertEqual(answer, "fresh")
            XCTAssertEqual(reads.auths, [auth(at: away)], "Only the read held to the new address goes out")
        }
    }

    func testAnotherSignInOrProfileIsNeverAskedInItsPlace() async throws {
        let others = [
            auth(at: away, profile: "profile-b"), auth(at: away, proof: "proof-b"),
            auth(at: away, server: "emby:other"), auth(at: away, generation: UUID()), nil,
        ]
        for other in others {
            let registry = try makeRegistry(.emby)
            let reads = Reads()
            let calls = Mutex(0)
            let before = auth(at: home)
            let page = Task {
                try await AddressFollowingRead.value(registry: registry, signIn: {
                    calls.withLock { $0 += 1; return $0 } == 1 ? before : other
                }, read: { try await reads.next($0) })
            }
            try await waitUntil { reads.count == 1 }
            await registry.useAddress(away, forServerID: registry.activeServerId!)
            await assertIdentityChanged(page)
            XCTAssertEqual(reads.count, 1)
        }
    }

    /// A switch after the sign-in is checked and before the read goes out.
    /// Nothing reaches the server; a renewed access token isn't a switch.
    func testASwitchJustBeforeTheSecondReadIsSentRefusesIt() async throws {
        let changes: [(name: String, sends: Int, change: @Sendable (TokenStore) async -> Void)] = [
            ("profile", 0, { await $0.setProfileId("profile-b") }),
            ("account", 0, {
                await $0.clearTokens()
                await $0.saveTokens(accessToken: "other", refreshToken: "other")
                await $0.setProfileId("profile-a")
            }),
            ("server", 0, { await $0.switchActiveServer(serverId: "server-b") }),
            ("address", 0, { [home] in await $0.setServerUrl(home) }),
            ("access token only", 1, { [away] tokens in
                let account = await tokens.captureOrdinaryRequestAuth()!.account
                let credential = await tokens.captureRefreshCredential(expected: account)!
                _ = await tokens.saveRefreshedTokens("renewed", "renewed", replacing: credential)
                XCTAssertEqual(account.serverURL, away)
            }),
        ]
        for (name, sends, change) in changes {
            let (http, tokens) = await makeClient(at: home)
            let registry = try makeRegistry(.emby)
            let held = Reads()
            let page = Task {
                try await AddressFollowingRead.value(registry: registry, signIn: { await tokens.captureOrdinaryRequestAuth() }) { expected -> String in
                    guard let expected else { return try await held.next(nil) }
                    await change(tokens)
                    let reply = try await http.getData("/api/v2/things", expectedAuth: expected)
                    return String(decoding: reply, as: UTF8.self)
                }
            }
            try await waitUntil { held.count == 1 }
            await tokens.setServerUrl(away)
            await registry.useAddress(away, forServerID: registry.activeServerId!)
            if sends == 0 {
                await assertIdentityChanged(page, name)
            } else {
                let answer = try await page.value
                XCTAssertEqual(answer, "follow-away.invalid renewed", name)
            }
            XCTAssertEqual(CountingStub.requests, sends, name)
        }
    }

    /// Home's saved filter rows wait for the library list the shell asked for,
    /// so both follow the move: a row is never left to that list's timeout.
    func testTheLibraryListRecoversBesideHome() async throws {
        for provider in native {
            let registry = try makeRegistry(provider)
            let homeReads = Reads(), libraryReads = Reads()
            let libraries = Task { try await self.follow(registry, libraryReads) }
            let page = Task { try await self.follow(registry, homeReads) }
            let row = Task {
                _ = try await page.value
                return "row from " + (try await libraries.value)
            }
            try await waitUntil { homeReads.count == 1 && libraryReads.count == 1 }
            await registry.useAddress(away, forServerID: registry.activeServerId!)
            try await waitUntil { homeReads.count == 2 && libraryReads.count == 2 }
            homeReads.answer(2, "home")
            libraryReads.answer(2, "libraries")
            let shown = try await row.value
            XCTAssertEqual(shown, "row from libraries", provider.rawValue)
            XCTAssertEqual(libraryReads.auths, [nil, auth(at: away)])
        }
    }

    /// The other profile's list is never handed to the one that asked.
    func testAProfileSwitchDuringTheMoveRefusesBoth() async throws {
        let registry = try makeRegistry(.emby)
        let profile = Mutex("profile-a")
        let accounts = ["profile-a": auth(at: home), "profile-b": auth(at: away, profile: "profile-b")]
        let homeReads = Reads(), libraryReads = Reads()
        let asked = [homeReads, libraryReads].map { reads in
            Task {
                try await AddressFollowingRead.value(registry: registry, signIn: { accounts[profile.withLock { $0 }] },
                                                     read: { try await reads.next($0) })
            }
        }
        try await waitUntil { homeReads.count == 1 && libraryReads.count == 1 }
        profile.withLock { $0 = "profile-b" }
        await registry.useAddress(away, forServerID: registry.activeServerId!)
        for read in asked { await assertIdentityChanged(read) }
        XCTAssertEqual([homeReads.count, libraryReads.count], [1, 1])
    }

    /// The shared fetches only talk to the app's own session, so what they
    /// send is checked where it's written: each goes through the rule above
    /// and hands on the sign-in the second try is held to.
    func testHomeAndTheLibraryListAreTheReadsThatFollowAMove() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "iosApp/Startup/StartupPrefetch.swift")
        // Without comments and spacing, so only a change to the calls counts.
        let source = try String(contentsOf: file, encoding: .utf8)
            .replacing(/\/\/[^\n]*/, with: "").replacing(/\s+/, with: "")
        for call in ["homeSections", "libraries"] {
            let followed = "AddressFollowingRead.value{tryawaitVividAPI.shared.\(call)(expectedAuth:$0)}"
            XCTAssertEqual(source.components(separatedBy: followed).count, 2, call)
            XCTAssertEqual(source.components(separatedBy: "VividAPI.shared.\(call)(").count, 2, call)
        }
        XCTAssertEqual(source.components(separatedBy: "AddressFollowingRead").count, 3, "Nothing else follows a move")
    }

    // MARK: Silo

    /// The move cancels a Silo read while requests are still held back.
    func testASiloReadCancelledByAMoveIsAskedAgainOnceRequestsOpen() async throws {
        let (http, tokens) = await makeClient(at: home)
        CountingStub.hold(home)
        let page = silo(http, tokens, try makeRegistry(.silo))
        try await waitUntil { CountingStub.requests == 1 }

        let taken = await http.beginIdentityTransition()
        let lease = try XCTUnwrap(taken)
        await http.cancelInFlightRequests(keepingSiloPlaybackSessions: true)
        await tokens.setServerUrl(away)
        try await waitForAHeldBackRead(http)
        XCTAssertEqual(CountingStub.requests, 1)
        await http.endIdentityTransition(lease)

        let answer = try await page.value
        XCTAssertEqual(answer, "follow-away.invalid fake")
        XCTAssertEqual(CountingStub.requests, 2)
    }

    /// Any other switch fails the read as before, wherever it leaves things,
    /// and so does a page that closed while requests were held back.
    func testASiloReadCancelledByAnythingElseIsNotAskedAgain() async throws {
        let away = away
        let changes: [(String, @Sendable (TokenStore) async -> Void)] = [
            ("nothing", { _ in }),
            ("profile", { await $0.setProfileId("profile-b") }),
            ("profile and address", { await $0.setProfileId("profile-b"); await $0.setServerUrl(away) }),
            ("server", { await $0.switchActiveServer(serverId: "server-b"); await $0.setServerUrl(away) }),
            ("closed page", { await $0.setServerUrl(away) }),
        ]
        for (name, change) in changes {
            let (http, tokens) = await makeClient(at: home)
            CountingStub.hold(home)
            let page = silo(http, tokens, try makeRegistry(.silo))
            try await waitUntil { CountingStub.requests == 1 }
            let taken = await http.beginIdentityTransition()
            let lease = try XCTUnwrap(taken)
            await http.cancelInFlightRequests()
            await change(tokens)
            try await waitForAHeldBackRead(http)
            if name == "closed page" {
                page.cancel()
                await assertIdentityChanged(page, name)
            }
            await http.endIdentityTransition(lease)
            await assertIdentityChanged(page, name)
            XCTAssertEqual(CountingStub.requests, 1, name)
        }
    }

    /// The second try is held to the address it was sent to as well.
    func testASecondMoveEndsASiloReadForGood() async throws {
        let (http, tokens) = await makeClient(at: home)
        CountingStub.hold(home, away)
        let page = silo(http, tokens, try makeRegistry(.silo))
        for (sent, next) in [(1, away), (2, home)] {
            try await waitUntil { CountingStub.requests == sent }
            let taken = await http.beginIdentityTransition()
            let lease = try XCTUnwrap(taken)
            await http.cancelInFlightRequests(keepingSiloPlaybackSessions: true)
            await tokens.setServerUrl(next)
            await http.endIdentityTransition(lease)
        }
        await assertIdentityChanged(page)
        XCTAssertEqual(CountingStub.requests, 2, "Never a third time")
    }

    /// Only Silo's reads are cancelled by the move itself, so an Emby or
    /// Jellyfin read refused for another reason fails at once.
    func testAnEmbyOrJellyfinReadNeverWaitsForRequestsToOpen() async throws {
        for provider in native {
            let page = Task {
                try await AddressFollowingRead.value(registry: try self.makeRegistry(provider), requestsOpen: {
                    XCTFail("Waited for requests to open")
                    return true
                }, signIn: { nil }) { _ -> String in throw HTTPError.requestIdentityChanged }
            }
            await assertIdentityChanged(page, provider.rawValue)
        }
    }

    private func waitForAHeldBackRead(_ http: HTTPClient, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<1_000 {
            if await http.pendingRequestDispatchWaiterCount() > 0 { return }
            try await Task.sleep(for: .milliseconds(3))
        }
        XCTFail("No read is waiting for requests to open", file: file, line: line)
        throw CancellationError()
    }

    private func silo(_ http: HTTPClient, _ tokens: TokenStore, _ registry: ServerRegistry) -> Task<String, Error> {
        Task {
            try await AddressFollowingRead.value(
                registry: registry, requestsOpen: { await http.waitForRequestDispatchOpen() },
                signIn: { await tokens.captureOrdinaryRequestAuth() }
            ) {
                String(decoding: try await http.getData("/api/v2/things", expectedAuth: $0), as: UTF8.self)
            }
        }
    }

    // MARK: Everything else

    func testAReadWithNoMoveGoesOutOnceAndUnpinned() async throws {
        for provider in native {
            let registry = try makeRegistry(provider)
            let reads = Reads(answering: "now")
            let answer = try await follow(registry, reads)
            XCTAssertEqual(answer, "now")
            XCTAssertEqual(reads.auths, [nil])

            // A failure is handed on as it came, and not asked again.
            do {
                _ = try await AddressFollowingRead.value(registry: registry, signIn: { nil }) { _ -> String in
                    throw URLError(.timedOut)
                }
                XCTFail("The failure was lost")
            } catch {
                XCTAssertEqual((error as? URLError)?.code, .timedOut)
            }
            XCTAssertEqual(AddressFollowingRead.count, 0)
        }
    }

    /// With one address the read isn't listed, the sign-in isn't read and
    /// nothing can end it.
    func testOtherServersAreLeftAlone() async throws {
        let registries = [
            try makeRegistry(.emby, others: []), try makeRegistry(.jellyfin, others: []), try makeRegistry(.silo, others: []),
        ]
        for registry in registries {
            let reads = Reads()
            let page = Task {
                try await AddressFollowingRead.value(registry: registry, signIn: {
                    XCTFail("The sign-in was read")
                    return nil
                }, read: { try await reads.next($0) })
            }
            try await waitUntil { reads.count == 1 }
            XCTAssertEqual(AddressFollowingRead.count, 0)
            AddressFollowingRead.addressLeft(home)
            reads.answer(1, "same")
            let answer = try await page.value
            XCTAssertEqual(answer, "same")
            XCTAssertEqual(reads.auths, [nil])
            XCTAssertEqual(reads.cancelled, [])
        }
    }

    func testAMoveFromElsewhereOrToAnotherSpellingEndsNothing() async throws {
        let registry = try makeRegistry(.emby, routedAt: home + "/")
        let reads = Reads()
        let page = Task { try await self.follow(registry, reads) }
        try await waitUntil { reads.count == 1 }
        AddressFollowingRead.addressLeft(away)
        let respelled = await registry.useAddress(home, forServerID: registry.activeServerId!)
        XCTAssertTrue(respelled)
        XCTAssertEqual(AddressFollowingRead.count, 1)
        reads.answer(1, "same")
        let answer = try await page.value
        XCTAssertEqual(answer, "same")
        XCTAssertEqual(reads.count, 1)
    }

    func testAClosedPageIsNotAskedAgain() async throws {
        let registry = try makeRegistry(.emby)
        let reads = Reads()
        let page = Task { try await self.follow(registry, reads) }
        try await waitUntil { reads.count == 1 }
        page.cancel()
        try await waitUntil { reads.cancelled == [1] }
        await registry.useAddress(away, forServerID: registry.activeServerId!)
        do {
            _ = try await page.value
            XCTFail("A closed page's read must not succeed")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(reads.count, 1)
        XCTAssertEqual(AddressFollowingRead.count, 0)
    }

    // MARK: Helpers

    /// Reads a test answers by number, or all at once with `answering`.
    @MainActor
    private final class Reads {
        private(set) var auths: [CapturedOrdinaryRequestAuth?] = []
        private(set) var cancelled: [Int] = []
        private var answers: [Int: String] = [:]
        private let always: String?
        private let ignoringCancellation: Set<Int>
        var count: Int { auths.count }

        init(answering: String? = nil, ignoringCancellation: Set<Int> = []) {
            always = answering
            self.ignoringCancellation = ignoringCancellation
        }

        func answer(_ number: Int, _ text: String) { answers[number] = text }

        func next(_ auth: CapturedOrdinaryRequestAuth?) async throws -> String {
            auths.append(auth)
            let number = auths.count
            if let always { return always }
            for _ in 0..<2_000 {
                if let answer = answers[number] { return answer }
                if Task.isCancelled, !ignoringCancellation.contains(number) {
                    cancelled.append(number)
                    throw CancellationError()
                }
                // Not `Task.sleep`, which would return at once when cancelled.
                await withCheckedContinuation { next in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.002) { next.resume() }
                }
            }
            throw URLError(.timedOut)
        }
    }

    /// `reads` through the app's rule, signed in at whichever address the
    /// registry sends requests to.
    private func follow(_ registry: ServerRegistry, _ reads: Reads) async throws -> String {
        let here = auth(at: home), there = auth(at: away)
        return try await AddressFollowingRead.value(registry: registry, signIn: {
            await registry.activeServerRoutingAddress == there.account.serverURL ? there : here
        }, read: { try await reads.next($0) })
    }

    private let generation = UUID()

    private func auth(at address: String, server: String = "emby:follow", generation: UUID? = nil,
                      profile: String = "profile-a", proof: String? = nil) -> CapturedOrdinaryRequestAuth {
        CapturedOrdinaryRequestAuth(
            account: RefreshAccountIdentity(serverId: server, serverURL: address,
                                            credentialGenerationID: generation ?? self.generation),
            credentialOwner: .persistentServer(serverId: server), accessToken: "fake", profileId: profile, profileToken: proof)
    }

    private func assertIdentityChanged(_ page: Task<String, Error>, _ message: String = "",
                                       file: StaticString = #filePath, line: UInt = #line) async {
        do {
            let answer = try await page.value
            XCTFail("Answered with \(answer). \(message)", file: file, line: line)
        } catch HTTPError.requestIdentityChanged {
        } catch {
            XCTFail("\(message): \(error)", file: file, line: line)
        }
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<1_000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(3))
        }
        XCTFail("Timed out waiting", file: file, line: line)
        throw CancellationError()
    }

    /// A registry of the test's own, loaded with the server already active so
    /// the shared token store never switches server.
    private func makeRegistry(_ provider: MediaServerProvider, others: [String]? = nil,
                              routedAt route: String? = nil) throws -> ServerRegistry {
        let name = "AddressFollowingReadTests." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: name)
            Self.deleteKeychainItems(service: name)
        }
        let defaults = SharedDefaults(suite: suite, standard: suite)
        func load() -> ServerRegistry {
            ServerRegistry(defaults: defaults, keychain: SharedKeychain(service: name, accessGroup: nil),
                           launchPreferences: ProfileLaunchPreferences(defaults: defaults))
        }
        let id = (provider == .silo ? "" : provider.rawValue + ":") + "follow"
        XCTAssertNotNil(load().addOrUpdate(ServerEntry(id: id, url: home, fetchedName: nil, lastUsedAt: .distantPast,
                                                       alternateURLs: others ?? [away])))
        #if os(tvOS)
        defaults.set(id, forKey: SharedStorage.activeServerIdKey)
        #else
        let key = "vividServerRegistry.v1"
        let data = try XCTUnwrap(defaults.data(forKey: key))
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        saved["activeServerId"] = id
        defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: key)
        #endif
        let registry = load()
        XCTAssertEqual(registry.activeServerId, id)
        defaults.set(route ?? home, forKey: SharedStorage.serverUrlKey)
        return registry
    }

    private func makeClient(at address: String) async -> (HTTPClient, TokenStore) {
        CountingStub.reset()
        let name = "AddressFollowingReadTests.client." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        let tokens = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                                defaults: SharedDefaults(suite: suite, standard: suite))
        await tokens.switchActiveServer(serverId: "server-a")
        await tokens.setServerUrl(address)
        await tokens.setProfileId("profile-a")
        await tokens.saveTokens(accessToken: "fake", refreshToken: "dummy")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CountingStub.self]
        let session = URLSession(configuration: configuration)
        addTeardownBlock {
            session.invalidateAndCancel()
            UserDefaults().removePersistentDomain(forName: name)
            Self.deleteKeychainItems(service: name)
        }
        return (HTTPClient(apiDiscovery: SiloAPIDiscovery(), session: session, tokenStore: tokens), tokens)
    }

    private nonisolated static func deleteKeychainItems(service: String) {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ] as CFDictionary)
    }
}

/// Counts requests and answers each with its host and bearer token, except
/// at held addresses, which never answer.
private final class CountingStub: URLProtocol {
    private static let count = Mutex(0)
    private static let held = Mutex<Set<String>>([])
    static var requests: Int { count.withLock { $0 } }
    static func hold(_ addresses: String...) { held.withLock { $0 = Set(addresses.compactMap { URL(string: $0)?.host }) } }
    static func reset() {
        count.withLock { $0 = 0 }
        held.withLock { $0 = [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.count.withLock { $0 += 1 }
        guard !Self.held.withLock({ $0 }).contains(request.url?.host ?? "") else { return }
        let token = request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "") ?? ""
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("\(request.url?.host ?? "") \(token)".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
