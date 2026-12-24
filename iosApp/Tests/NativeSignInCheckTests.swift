import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// When a 401 from Emby or Jellyfin ends the sign-in and when it doesn't.
/// Each test has its own token store and stubbed server, so nothing here
/// reads or changes the simulator's own accounts.
final class NativeSignInCheckTests: XCTestCase {
    private let providers: [MediaServerProvider] = [.emby, .jellyfin]

    override func tearDown() {
        SignInCheckStub.server = nil
        super.tearDown()
    }

    // MARK: - The sign-in still works

    func testAHiddenLibraryIsNoAccessAndKeepsTheSignIn() async throws {
        for provider in providers {
            let setup = try await makeSetup(provider)
            setup.server.update { $0.hidesItems = true }

            await assertRefused(setup, as: .noAccess)

            XCTAssertEqual(setup.server.asked, ["items", "identity", "account"], provider.rawValue)
            XCTAssertEqual(setup.server.askedWithToken, ["items", "account"], "\(provider): the identity is asked for without the token")
            await assertKept(setup)
            XCTAssertEqual(setup.log.unconfirmed, [], "\(provider): the server is fine")
        }
    }

    func testManyRefusalsOfAWorkingSignInShareOneCheck() async throws {
        for provider in providers {
            let setup = try await makeSetup(provider)
            setup.server.update { $0.hidesItems = true; $0.identityDelay = .milliseconds(300) }

            let outcomes = await refuseTogether(setup, count: 12)

            XCTAssertEqual(outcomes, Array(repeating: .noAccess, count: 12), provider.rawValue)
            XCTAssertEqual(setup.server.count("account"), 1, provider.rawValue)
            // One refused straight afterwards uses the same answer.
            await assertRefused(setup, as: .noAccess)
            XCTAssertEqual(setup.server.count("account"), 1, provider.rawValue)
            await assertKept(setup)
        }
    }

    /// An answer that kept the sign-in lasts only moments, however often
    /// it's used, so a sign-in that ends afterwards is still noticed.
    func testAnEarlierGoodAnswerDoesNotHideALaterExpiry() async throws {
        for provider in providers {
            let setup = try await makeSetup(provider, reuseInterval: .milliseconds(200))
            setup.server.update { $0.hidesItems = true }
            await assertRefused(setup, as: .noAccess)

            setup.server.update { $0.acceptsToken = false }
            try await Task.sleep(for: .milliseconds(120))
            _ = await setup.refuse()
            try await Task.sleep(for: .milliseconds(120))
            await assertRefused(setup, as: .signInRequired)

            await assertEnded(setup)
        }
    }

    // MARK: - The sign-in has ended

    func testARevokedTokenEndsTheSignInOnce() async throws {
        for provider in providers {
            let setup = try await makeSetup(provider)
            setup.server.update { $0.acceptsToken = false }

            await assertRefused(setup, as: .signInRequired)

            await assertEnded(setup)
            XCTAssertEqual(setup.server.count("account"), 1, provider.rawValue)
        }
    }

    func testManyRequestsRefusedTogetherEndTheSignInOnceWithOneCheck() async throws {
        for provider in providers {
            let setup = try await makeSetup(provider)
            setup.server.update { $0.acceptsToken = false; $0.identityDelay = .milliseconds(300) }

            let outcomes = await refuseTogether(setup, count: 12)

            XCTAssertEqual(outcomes, Array(repeating: .signInRequired, count: 12), provider.rawValue)
            XCTAssertEqual(setup.server.count("account"), 1, provider.rawValue)
            await assertEnded(setup)
        }
    }

    // MARK: - Another server, or no clear answer

    func testAnotherServerAtTheAddressKeepsTheSignInAndNeverGetsTheAccountCheck() async throws {
        for provider in providers {
            let setup = try await makeSetup(provider)
            setup.server.update { $0.acceptsToken = false; $0.identity = "someone-elses-server" }

            await assertRefused(setup, as: .unreachable)

            XCTAssertEqual(setup.server.asked, ["items", "identity"], provider.rawValue)
            XCTAssertEqual(setup.log.unconfirmed, [setup.serverURL], "\(provider): the addresses are checked again")
            await assertKept(setup)
        }
    }

    /// The device moved to another network after the first identity answer.
    func testAServerThatChangesDuringTheCheckKeepsTheSignIn() async throws {
        for provider in providers {
            let setup = try await makeSetup(provider)
            setup.server.update { $0.acceptsToken = false }
            setup.server.onAccount { setup.server.update { $0.identity = "someone-elses-server" } }

            await assertRefused(setup, as: .unreachable)

            await assertKept(setup)
        }
    }

    func testUnclearAnswersKeepTheSignIn() async throws {
        typealias Change = @Sendable (inout SignInCheckServer.State) -> Void
        let cases: [(String, Change)] = [
            ("nothing answers", { $0.identityReply = .failure }),
            ("a proxy refuses the identity", { $0.identityReply = .status(401) }),
            ("the identity can't be read", { $0.identityReply = .status(502) }),
            ("the account check gets no reply", { $0.accountReply = .failure }),
            ("the account check meets a server error", { $0.accountReply = .status(503) }),
            ("a proxy asks the account check for its own sign-in", { $0.accountReply = .proxySignIn }),
            ("a proxy redirects the account check", { $0.accountReply = .status(302) }),
            ("a proxy answers the account check with its own page", { $0.accountReply = .status(200) }),
        ]
        for provider in providers {
            for (name, change) in cases {
                let setup = try await makeSetup(provider)
                setup.server.update { $0.acceptsToken = false; change(&$0) }

                await assertRefused(setup, as: .unreachable, "\(provider) \(name)")

                await assertKept(setup, "\(provider) \(name)")
            }
        }
    }

    func testACheckThatTakesTooLongKeepsTheSignIn() async throws {
        for provider in providers {
            let setup = try await makeSetup(provider, timeLimit: .milliseconds(200))
            setup.server.update { $0.acceptsToken = false; $0.identityDelay = .seconds(4) }
            let started = ContinuousClock.now

            await assertRefused(setup, as: .unreachable)

            XCTAssertLessThan(started.duration(to: .now), .seconds(3), provider.rawValue)
            await assertKept(setup)
        }
    }

    /// An account last signed in on a version that saved no identity for it:
    /// only the server's saved name can show it's the same one, and without
    /// that a refusal proves nothing.
    func testWithoutASavedIdentityOnlyTheSavedNameCanConfirmARefusal() async throws {
        let cases: [(saved: NativeSignInCheck.SavedServer?, ends: Bool)] = [
            (.init(remoteServerID: nil, name: "Living Room"), true),
            (.init(remoteServerID: nil, name: "Another Name"), false),
            (.init(remoteServerID: nil, name: ""), false),
            (.init(remoteServerID: nil, name: nil), false),
            (nil, false),
            // A saved identity always decides, whatever the name says.
            (.init(remoteServerID: "other", name: "Living Room"), false),
        ]
        for provider in providers {
            for (saved, ends) in cases {
                let setup = try await makeSetup(provider)
                setup.saved.value = saved
                setup.server.update { $0.acceptsToken = false }

                await assertRefused(setup, as: ends ? .signInRequired : .unreachable, "\(provider) \(String(describing: saved))")

                if ends { await assertEnded(setup) } else { await assertKept(setup) }
            }
        }
    }

    /// The other type of server never passes on its name alone. A saved
    /// identity decides by itself, since an Emby server can be saved as a
    /// Jellyfin account.
    func testTheTypeOfServerOnlyMattersWithoutASavedIdentity() async throws {
        for ends in [false, true] {
            let setup = try await makeSetup(.jellyfin)
            setup.saved.value = .init(remoteServerID: ends ? "home-server" : nil, name: "Living Room")
            setup.server.update { $0.acceptsToken = false; $0.product = "Emby Server" }

            await assertRefused(setup, as: ends ? .signInRequired : .unreachable)

            if ends { await assertEnded(setup) } else { await assertKept(setup) }
        }
    }

    // MARK: - Changes during the check

    func testAnAccountServerOrAddressChangeDuringTheCheckIsLeftAlone() async throws {
        typealias Change = @Sendable (TokenStore) async -> Void
        let changes: [(String, Change, token: String?)] = [
            ("a new sign-in", { await $0.saveTokens(accessToken: "new-token", refreshToken: "", nativeUserID: "user-1") }, "new-token"),
            ("another server", {
                await $0.switchActiveServer(serverId: "emby:other")
                await $0.saveTokens(accessToken: "other-token", refreshToken: "", nativeUserID: "user-2")
            }, "other-token"),
            ("another address", { await $0.setServerUrl("https://elsewhere.example.test") }, "secret-token"),
        ]
        for provider in providers {
            for (name, change, token) in changes {
                let setup = try await makeSetup(provider)
                setup.server.update { $0.acceptsToken = false }
                setup.server.onAccount { await change(setup.store) }

                await assertRefused(setup, as: .identityChanged, "\(provider) \(name)")

                XCTAssertEqual(setup.log.expired.count, 0, "\(provider) \(name)")
                let kept = await setup.store.getAccessToken()
                XCTAssertEqual(kept, token, "\(provider) \(name)")
            }
        }
    }

    /// The sign-in the check was about is still there after switching away
    /// and isn't deleted from the Keychain either.
    func testAServerLeftDuringTheCheckKeepsItsSavedToken() async throws {
        for provider in providers {
            let setup = try await makeSetup(provider)
            setup.server.update { $0.acceptsToken = false }
            setup.server.onAccount { await setup.store.switchActiveServer(serverId: "emby:other") }

            await assertRefused(setup, as: .identityChanged)

            await setup.store.switchActiveServer(serverId: setup.serverID)
            let token = await setup.store.getAccessToken()
            XCTAssertEqual(token, "secret-token", provider.rawValue)
        }
    }

    /// A cancelled request returns at once. The check it started still
    /// finishes, so a sign-in that really ended does end.
    func testACancelledRequestDoesNotWaitForTheCheckOrStopIt() async throws {
        for provider in providers {
            let setup = try await makeSetup(provider)
            setup.server.update { $0.acceptsToken = false; $0.identityDelay = .milliseconds(600) }
            let request = Task { await setup.refuse() }
            try await waitUntil { setup.server.count("identity") == 1 }
            let started = ContinuousClock.now
            request.cancel()

            let outcome = await request.value

            XCTAssertEqual(outcome, .cancelled, provider.rawValue)
            XCTAssertLessThan(started.duration(to: .now), .milliseconds(400), provider.rawValue)
            try await waitUntil { setup.log.expired.count == 1 }
            await assertEnded(setup)
        }
    }

    // MARK: - Emby's parental controls

    func testEmbyParentalHoursKeepTheSignInAndSayWhy() async throws {
        let setup = try await makeSetup(.emby)
        setup.server.update { $0.outsideHours = true }

        await assertRefused(setup, as: .restricted)

        XCTAssertEqual(setup.server.asked, ["items"], "The server gave the reason, so nothing more is asked")
        await assertKept(setup)
        XCTAssertEqual(ErrorState(EmbyError.accountRestricted).message, EmbyError.accountRestricted.errorDescription)
        XCTAssertFalse(ErrorState(EmbyError.accountRestricted).isAuthFailure)

        // The hours can also end between the request and the check.
        let later = try await makeSetup(.emby)
        later.server.update { $0.hidesItems = true }
        later.server.update { $0.accountReply = .parentalControl }
        await assertRefused(later, as: .restricted)
        await assertKept(later)
    }

    func testARestrictedAccountIsNotTreatedAsASignedOutOne() {
        XCTAssertTrue(HomeRowRecovery.failsHome(EmbyError.accountRestricted), "It isn't about one row")
        XCTAssertTrue(DownloadFailureReport.isRetryable(EmbyError.accountRestricted), "It can work later")
        let failure = LoginPreparationFailure.classify(EmbyError.accountRestricted, enteredPIN: false)
        XCTAssertEqual(failure, .accountRestricted)
        XCTAssertFalse(failure.primaryActionSignsOut)
        XCTAssertEqual(failure.message, EmbyError.accountRestricted.errorDescription)
    }

    /// The server has just said the sign-in works, so opening the profile
    /// offers to try again rather than to sign out.
    func testARefusedProfileOnAWorkingSignInDoesNotOfferToSignOut() {
        let refused = HTTPError.http(statusCode: 403, body: nil)
        let native = LoginPreparationFailure.classify(refused, enteredPIN: false, usesNativeUser: true)
        XCTAssertFalse(native.primaryActionSignsOut)
        XCTAssertEqual(LoginPreparationFailure.classify(refused, enteredPIN: false), .signInExpired, "Silo is unchanged")
    }

    // MARK: - Signing in

    /// Signing in has no captured sign-in, so a wrong password is still a
    /// refused sign-in, with nothing else asked.
    func testAWrongPasswordStillSaysSo() async throws {
        for provider in providers {
            let setup = try await makeSetup(provider)
            setup.server.update { $0.acceptsToken = false }

            let outcome = await setup.signInWithWrongPassword()

            XCTAssertEqual(outcome, .signInRequired, provider.rawValue)
            XCTAssertEqual(setup.server.asked, ["signIn"], provider.rawValue)
            await assertKept(setup)
        }
    }

    // MARK: - Learning the identity

    func testTheFirstAcceptedRequestSavesTheServersIdentity() async throws {
        for provider in providers {
            // Never saved, and saved before the server was set up again.
            for before in [nil, "before-reinstall"] as [String?] {
                let setup = try await makeSetup(provider)
                setup.saved.value = .init(remoteServerID: before, name: "Living Room")

                let first = await setup.refuse()
                let second = await setup.refuse()

                XCTAssertEqual([first, second], [.succeeded, .succeeded], provider.rawValue)
                try await waitUntil { setup.saved.value?.remoteServerID == "home-server" }
                XCTAssertEqual(setup.server.count("account"), 1, "\(provider): asked once per sign-in")
            }
        }
    }

    func testAnIdentityIsNotLearntFromAServerThatDoesNotKnowTheAccount() async throws {
        for provider in providers {
            let setup = try await makeSetup(provider)
            setup.saved.value = .init(remoteServerID: "real-server", name: "Living Room")
            setup.server.update { $0.accountReply = .status(401) }

            _ = await setup.refuse()

            try await waitUntil { setup.server.count("account") == 1 }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(setup.saved.value?.remoteServerID, "real-server", provider.rawValue)
            await assertKept(setup)
        }
    }

    @MainActor
    func testOnlyAConfirmedSignInReplacesASavedIdentity() throws {
        let name = "NativeSignInCheckTests." + UUID().uuidString
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let defaults = SharedDefaults(suite: suite, standard: suite)
        let registry = ServerRegistry(defaults: defaults, keychain: SharedKeychain(service: name, accessGroup: nil),
                                      launchPreferences: ProfileLaunchPreferences(defaults: defaults))
        XCTAssertNotNil(registry.addOrUpdate(ServerEntry(id: "jellyfin:a", url: "https://media.example.test",
                                                         fetchedName: "Living Room", lastUsedAt: Date())))

        registry.learnRemoteServerID("first", forServerID: "jellyfin:a")
        registry.learnRemoteServerID("second", forServerID: "jellyfin:a")
        XCTAssertEqual(registry.entry(with: "jellyfin:a")?.remoteServerID, "first")

        registry.learnRemoteServerID("", forServerID: "jellyfin:a", replacingSaved: true)
        XCTAssertEqual(registry.entry(with: "jellyfin:a")?.remoteServerID, "first")
        registry.learnRemoteServerID("second", forServerID: "jellyfin:a", replacingSaved: true)
        XCTAssertEqual(registry.entry(with: "jellyfin:a")?.remoteServerID, "second")
    }

    // MARK: - Helpers

    private func makeSetup(_ provider: MediaServerProvider, reuseInterval: Duration = .seconds(5),
                           timeLimit: Duration = NativeSignInCheck.timeLimit) async throws -> SignInCheckSetup {
        let name = "NativeSignInCheckTests." + UUID().uuidString
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        let store = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                               defaults: SharedDefaults(suite: suite, standard: suite))
        let serverID = provider.rawValue + ":" + name
        await store.switchActiveServer(serverId: serverID)
        await store.setServerUrl("https://media.example.test")
        await store.saveTokens(accessToken: "secret-token", refreshToken: "", nativeUserID: "user-1")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SignInCheckStub.self]
        let session = URLSession(configuration: configuration)
        addTeardownBlock {
            session.invalidateAndCancel()
            await store.deleteTokens(for: serverID)
            await store.deleteTokens(for: "emby:other")
            UserDefaults().removePersistentDomain(forName: name)
        }
        let captured = await store.captureOrdinaryRequestAuth()
        let setup = SignInCheckSetup(provider: provider, serverID: serverID, store: store, auth: try XCTUnwrap(captured),
                                     session: session, reuseInterval: reuseInterval, timeLimit: timeLimit)
        SignInCheckStub.server = setup.server
        return setup
    }

    private func refuseTogether(_ setup: SignInCheckSetup, count: Int) async -> [SignInCheckSetup.Outcome] {
        await withTaskGroup(of: SignInCheckSetup.Outcome.self) { group in
            for _ in 0..<count { group.addTask { await setup.refuse() } }
            var outcomes: [SignInCheckSetup.Outcome] = []
            for await outcome in group { outcomes.append(outcome) }
            return outcomes
        }
    }

    private func assertRefused(_ setup: SignInCheckSetup, as expected: SignInCheckSetup.Outcome, _ message: String = "",
                               file: StaticString = #filePath, line: UInt = #line) async {
        let outcome = await setup.refuse()
        XCTAssertEqual(outcome, expected, "\(setup.provider) \(message)", file: file, line: line)
    }

    private func assertKept(_ setup: SignInCheckSetup, _ message: String = "",
                            file: StaticString = #filePath, line: UInt = #line) async {
        let current = await setup.store.captureOrdinaryRequestAuth()
        XCTAssertEqual(current, setup.auth, "\(setup.provider) \(message)", file: file, line: line)
        XCTAssertEqual(setup.log.expired.count, 0, "\(setup.provider) \(message)", file: file, line: line)
    }

    private func assertEnded(_ setup: SignInCheckSetup, file: StaticString = #filePath, line: UInt = #line) async {
        let token = await setup.store.getAccessToken()
        XCTAssertNil(token, "\(setup.provider)", file: file, line: line)
        XCTAssertEqual(setup.log.expired.map(\.account), [setup.auth.account], "\(setup.provider)", file: file, line: line)
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "Timed out", file: file, line: line)
    }
}

/// One signed-in account at a stubbed server, and what its check did.
private final class SignInCheckSetup: Sendable {
    enum Outcome: Equatable, Sendable {
        case succeeded, noAccess, signInRequired, restricted, unreachable, identityChanged, cancelled
        case other(String)
    }

    let provider: MediaServerProvider
    let serverID: String
    let store: TokenStore
    let auth: CapturedOrdinaryRequestAuth
    let server: SignInCheckServer
    let log = SignInCheckLog()
    let saved: SavedServerBox
    private let session: URLSession
    private let check: NativeSignInCheck

    var serverURL: String { auth.account.serverURL }

    init(provider: MediaServerProvider, serverID: String, store: TokenStore, auth: CapturedOrdinaryRequestAuth,
         session: URLSession, reuseInterval: Duration, timeLimit: Duration) {
        self.provider = provider
        self.serverID = serverID
        self.store = store
        self.auth = auth
        self.session = session
        server = SignInCheckServer(provider: provider)
        let saved = SavedServerBox()
        self.saved = saved
        check = NativeSignInCheck(
            tokenStore: store, reuseInterval: reuseInterval, timeLimit: timeLimit,
            savedServer: { _ in saved.value },
            saveIdentity: { id, _ in saved.value = .init(remoteServerID: id, name: saved.value?.name) },
            sessionExpired: { [log] in log.noteExpired($0) },
            serverUnconfirmed: { [log] in log.noteUnconfirmed($0) }
        )
    }

    /// One main request, for a library's items.
    func refuse() async -> Outcome {
        await outcome {
            if self.provider == .emby {
                _ = try await EmbyConnection(serverURL: self.serverURL, token: self.auth.accessToken, userID: "user-1",
                                             identity: self.auth, sessionOverride: self.session, signInCheck: self.check)
                    .data("GET", "/Users/user-1/Items", query: ["ParentId": "library"])
            } else {
                _ = try await JellyfinConnection(serverURL: self.serverURL, token: self.auth.accessToken, userID: "user-1",
                                                 identity: self.auth, sessionOverride: self.session, signInCheck: self.check)
                    .data("GET", "/Items", query: ["ParentId": "library"])
            }
        }
    }

    /// A password sign-in's request, sent as `login` sends it.
    func signInWithWrongPassword() async -> Outcome {
        await outcome {
            let body = ["Username": "viewer", "Pw": "wrong"]
            if self.provider == .emby {
                _ = try await EmbyConnection(serverURL: self.serverURL, token: nil, userID: nil, identity: nil,
                                             sessionOverride: self.session, signInCheck: self.check)
                    .object("POST", "/Users/AuthenticateByName", body: body)
            } else {
                _ = try await JellyfinConnection(serverURL: self.serverURL, token: nil, userID: nil, identity: nil,
                                                 sessionOverride: self.session, signInCheck: self.check)
                    .object("POST", "/Users/AuthenticateByName", body: body)
            }
        }
    }

    private func outcome(_ request: () async throws -> Void) async -> Outcome {
        do {
            try await request()
            return .succeeded
        } catch EmbyError.signInRequired, JellyfinError.signInRequired {
            return .signInRequired
        } catch EmbyError.accountRestricted {
            return .restricted
        } catch HTTPError.http(statusCode: 403, body: _) {
            return .noAccess
        } catch HTTPError.requestIdentityChanged {
            return .identityChanged
        } catch is CancellationError {
            return .cancelled
        } catch let error as URLError where error.code == .cannotConnectToHost && error.isUnconfirmedRefusal {
            return .unreachable
        } catch {
            return .other(String(describing: error))
        }
    }
}

private final class SavedServerBox: Sendable {
    private let stored = Mutex<NativeSignInCheck.SavedServer?>(.init(remoteServerID: "home-server", name: "Living Room"))
    var value: NativeSignInCheck.SavedServer? {
        get { stored.withLock { $0 } }
        set { stored.withLock { $0 = newValue } }
    }
}

private final class SignInCheckLog: Sendable {
    private let events = Mutex<[SessionExpiryEvent]>([])
    private let addresses = Mutex<[String]>([])
    var expired: [SessionExpiryEvent] { events.withLock { $0 } }
    var unconfirmed: [String] { addresses.withLock { $0 } }
    func noteExpired(_ event: SessionExpiryEvent) { events.withLock { $0.append(event) } }
    func noteUnconfirmed(_ address: String) { addresses.withLock { $0.append(address) } }
}

/// The stubbed server's answers and the requests it got.
private final class SignInCheckServer: Sendable {
    enum Reply: Sendable {
        case normal, failure, parentalControl, proxySignIn
        case status(Int)
    }

    struct State: Sendable {
        var identity = "home-server"
        var product: String?
        var acceptsToken = true
        var hidesItems = false
        var outsideHours = false
        var identityDelay: Duration = .zero
        var identityReply = Reply.normal
        var accountReply = Reply.normal
        fileprivate var asked: [(name: String, hasToken: Bool)] = []
        fileprivate var onAccount: (@Sendable () async -> Void)?
    }

    private let provider: MediaServerProvider
    private let state = Mutex(State())

    init(provider: MediaServerProvider) { self.provider = provider }

    var asked: [String] { state.withLock { $0.asked.map(\.name) } }
    var askedWithToken: [String] { state.withLock { $0.asked.filter(\.hasToken).map(\.name) } }
    func count(_ name: String) -> Int { asked.count { $0 == name } }
    func update(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
    /// Runs once, before the next account check is answered.
    func onAccount(_ action: @escaping @Sendable () async -> Void) { state.withLock { $0.onAccount = action } }

    func answer(_ request: URLRequest) async throws -> (status: Int, headers: [String: String], body: Data) {
        let path = request.url!.path
        let name = path.hasSuffix("/System/Info/Public") ? "identity"
            : path.hasSuffix("/Users/user-1") ? "account"
            : path.hasSuffix("/AuthenticateByName") ? "signIn" : "items"
        let hasToken = (request.allHTTPHeaderFields ?? [:]).values.contains { $0.contains("secret-token") }
        state.withLock { $0.asked.append((name, hasToken)) }
        let now = state.withLock { $0 }
        switch name {
        case "identity":
            try await Task.sleep(for: now.identityDelay)
            var info = ["Id": now.identity, "Version": provider == .emby ? "4.9.1.80" : "10.11.6", "ServerName": "Living Room"]
            if provider == .jellyfin { info["ProductName"] = now.product ?? "Jellyfin Server" }
            return try reply(now.identityReply, normal: (200, [:], JSONEncoder().encode(info)))
        case "account":
            let action = state.withLock { state in
                defer { state.onAccount = nil }
                return state.onAccount
            }
            await action?()
            guard now.acceptsToken else { return try reply(now.accountReply, normal: (401, [:], Data())) }
            return try reply(now.accountReply, normal: (200, [:], JSONEncoder().encode(["Id": "user-1", "Name": "viewer"])))
        case "signIn":
            return (401, [:], Data())
        default:
            if now.outsideHours { return try reply(.parentalControl, normal: (401, [:], Data())) }
            return (now.acceptsToken && !now.hidesItems ? 200 : 401, [:], Data("{}".utf8))
        }
    }

    private func reply(_ reply: Reply, normal: (Int, [String: String], Data)) throws -> (Int, [String: String], Data) {
        switch reply {
        case .normal: normal
        case .failure: throw URLError(.networkConnectionLost)
        case .parentalControl: (401, ["X-Application-Error-Code": "ParentalControl"], Data())
        case .proxySignIn: (401, ["WWW-Authenticate": #"Bearer realm="example", Basic realm="Home""#], Data())
        case .status(let status): (status, [:], Data("<html></html>".utf8))
        }
    }
}

private final class SignInCheckStub: URLProtocol {
    private static let current = Mutex<SignInCheckServer?>(nil)
    static var server: SignInCheckServer? {
        get { current.withLock { $0 } }
        set { current.withLock { $0 = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let server = Self.server
        let request = request
        // Answered from one task only.
        nonisolated(unsafe) let stub = self
        Task {
            do {
                guard let server else { throw URLError(.badServerResponse) }
                let (status, headers, body) = try await server.answer(request)
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
                stub.client?.urlProtocol(stub, didReceive: response, cacheStoragePolicy: .notAllowed)
                stub.client?.urlProtocol(stub, didLoad: body)
                stub.client?.urlProtocolDidFinishLoading(stub)
            } catch {
                stub.client?.urlProtocol(stub, didFailWithError: error)
            }
        }
    }
}
