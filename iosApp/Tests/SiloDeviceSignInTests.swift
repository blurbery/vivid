import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Silo's device sign-in: what Vivid sends, how a v2 server's replies decode,
/// and what each poll answer does to the wait.
final class SiloDeviceSignInTests: XCTestCase {
    private let decoder = HTTPClient.makeJSONDecoder()

    /// A v2 reply as the models see it, after the compatibility layer.
    private func decode<T: Decodable>(_ type: T.Type, _ json: String, path: String) throws -> T {
        try decoder.decode(T.self, from: SiloAPICompatibility.response(Data(json.utf8), path: path))
    }

    private static let approvedReply = #"""
        {"status":"approved","poll_after":3,"opened":true,"profile_id":"","profile_token":"","temporary":false,
         "tokens":{"access_token":"access","refresh_token":"refresh","expires_in":3600,
                   "user":{"id":"42","username":"sam","email":"sam@example.test","role":"admin","permissions":["x"]}}}
        """#

    private func start(expiresIn: Int = 900, from now: Date = Date(timeIntervalSince1970: 1_000), interval: Int = 3,
                       page: String = "https://silo.example.test/activate?code=48217730") -> DeviceLoginStartResponse {
        DeviceLoginStartResponse(
            deviceCode: "device", userCode: "4821-7730", matchCode: "warm pony",
            verificationUri: "https://silo.example.test/activate", verificationUriComplete: page,
            expiresAt: now.addingTimeInterval(TimeInterval(expiresIn)), expiresIn: expiresIn, interval: interval,
            deviceName: "Living room", devicePlatform: "tvOS"
        )
    }

    private func pending(pollAfter: Int? = 3, expiresAt: Date? = nil) -> DeviceLoginPollResponse {
        DeviceLoginPollResponse(status: "pending", pollAfter: pollAfter, expiresAt: expiresAt,
                                accessToken: nil, refreshToken: nil, expiresIn: nil, user: nil)
    }

    private func approved() throws -> DeviceLoginPollResponse {
        try decode(DeviceLoginPollResponse.self, Self.approvedReply, path: "/api/v1/auth/device/poll")
    }

    /// The network calls, scripted. Poll answers are used in order, and the
    /// clock moves only when the wait sleeps.
    private final class Script: Sendable {
        private struct State {
            var answers: [Result<DeviceLoginPollResponse, Error>]
            var polls: [DeviceLoginPollRequest] = []
            var starts: [DeviceLoginStartRequest] = []
            var sleeps: [Duration] = []
            var now = Date(timeIntervalSince1970: 1_000)
            var capability: Result<DeviceLoginCapability, Error> = .success(DeviceLoginCapability(state: "available", sessionBinding: true))
            var startReply: DeviceLoginStartResponse?
            var cancels: [String] = []
            var signOuts: [String] = []
            var onCancel: (@Sendable () -> Void)?
            var onSignOut: (@Sendable () -> Void)?
            var beforePollAnswers: (@MainActor @Sendable () async -> Void)?
        }

        private let state: Mutex<State>

        var polls: [DeviceLoginPollRequest] { state.withLock { $0.polls } }
        var starts: [DeviceLoginStartRequest] { state.withLock { $0.starts } }
        var sleeps: [Duration] { state.withLock { $0.sleeps } }
        var now: Date { state.withLock { $0.now } }
        var capability: Result<DeviceLoginCapability, Error> {
            get { state.withLock { $0.capability } }
            set { state.withLock { $0.capability = newValue } }
        }
        var startReply: DeviceLoginStartResponse? {
            get { state.withLock { $0.startReply } }
            set { state.withLock { $0.startReply = newValue } }
        }
        var cancels: [String] { state.withLock { $0.cancels } }
        var signOuts: [String] { state.withLock { $0.signOuts } }
        var onCancel: (@Sendable () -> Void)? {
            get { state.withLock { $0.onCancel } }
            set { state.withLock { $0.onCancel = newValue } }
        }
        var onSignOut: (@Sendable () -> Void)? {
            get { state.withLock { $0.onSignOut } }
            set { state.withLock { $0.onSignOut = newValue } }
        }
        /// Holds a poll's answer back, after the poll has been sent.
        /// `@MainActor` because the tests set it from main-actor methods, where
        /// a plain closure ran on the main actor; `@Sendable` alone would move it.
        var beforePollAnswers: (@MainActor @Sendable () async -> Void)? {
            get { state.withLock { $0.beforePollAnswers } }
            set { state.withLock { $0.beforePollAnswers = newValue } }
        }

        init(_ answers: [Result<DeviceLoginPollResponse, Error>] = []) { state = Mutex(State(answers: answers)) }

        var transport: SiloDeviceSignIn.Transport {
            SiloDeviceSignIn.Transport(
                capability: { try self.capability.get() },
                start: { request in
                    self.state.withLock { $0.starts.append(request) }
                    return try XCTUnwrap(self.startReply)
                },
                poll: { request in
                    let answer = self.state.withLock { state -> Result<DeviceLoginPollResponse, Error> in
                        state.polls.append(request)
                        return state.answers.isEmpty ? .failure(HTTPError.invalidResponse) : state.answers.removeFirst()
                    }
                    await self.beforePollAnswers?()
                    return try answer.get()
                },
                cancel: { deviceCode in
                    self.state.withLock { $0.cancels.append(deviceCode) }
                    self.onCancel?()
                }
            )
        }

        func signOut(_ accessToken: String) {
            state.withLock { $0.signOuts.append(accessToken) }
            onSignOut?()
        }

        func sleep(_ duration: Duration) {
            state.withLock {
                $0.sleeps.append(duration)
                $0.now.addTimeInterval(TimeInterval(duration.components.seconds))
            }
        }

        func wait(_ request: SiloDeviceSignIn.Request) async throws -> LoginResponse {
            try await SiloDeviceSignIn.waitForApproval(request, transport: transport, now: { self.now }, sleep: { self.sleep($0) })
        }
    }

    // MARK: Routes and replies

    func testDeviceRoutesKeepTheirNamesOnV2() {
        for name in ["capability", "start", "poll", "cancel"] {
            let method = name == "capability" ? "GET" : "POST"
            let routed = SiloAPICompatibility.route("/api/v1/auth/device/\(name)", method: method)
            XCTAssertEqual(routed.0, "/api/v2/auth/device/\(name)")
            XCTAssertEqual(routed.1, method)
        }
    }

    func testCapabilityReplyDecodes() throws {
        let available = try decode(DeviceLoginCapability.self, #"""
            {"revision":"r","state":"available","remote_playback_handoff":true,"jellyfin_quick_connect":true,
             "protocol_versions":[2],"cancel":true,"opened_signal":true,"session_binding":true}
            """#, path: "/api/v1/auth/device/capability")
        XCTAssertTrue(available.isAvailable)
        XCTAssertEqual(available.sessionBinding, true)
        let off = try decode(DeviceLoginCapability.self, #"{"revision":"r","state":"not_configured"}"#,
                             path: "/api/v1/auth/device/capability")
        XCTAssertFalse(off.isAvailable)
        XCTAssertNil(off.sessionBinding)
    }

    func testProviderListSaysWhetherTheServerTakesPasswords() throws {
        let path = "/api/v1/auth/providers"
        XCTAssertEqual(SiloAPICompatibility.route(path, method: "GET").0, "/api/v2/auth/providers")
        let off = try decode(SiloAuthProviderDiscovery.self, #"""
            {"items":[{"id":"oidc-3","display_name":"Authentik","mode":"oauth","default":true,"installation_id":"3"}],
             "password_login":false}
            """#, path: path)
        XCTAssertEqual(off.passwordLogin, false)
        let on = try decode(SiloAuthProviderDiscovery.self, #"""
            {"items":[{"id":"local","display_name":"Silo account","mode":"credentials","default":true}],"password_login":true}
            """#, path: path)
        XCTAssertEqual(on.passwordLogin, true)
        // A reply without the field doesn't say.
        let legacy = try decoder.decode(SiloAuthProviderDiscovery.self, from: Data(#"{"providers":[]}"#.utf8))
        XCTAssertNil(legacy.passwordLogin)
    }

    @MainActor
    func testAPasswordAnswerIsKeptForTheSameHostAndPortOnly() {
        XCTAssertEqual(SignInForm.serverKey(for: "Silo.example.com:8080/silo"), "silo.example.com:8080")
        XCTAssertEqual(SignInForm.serverKey(for: "http://silo.example.com:8080"), "silo.example.com:8080")
        XCTAssertNotEqual(SignInForm.serverKey(for: "silo.example.com:8080"), SignInForm.serverKey(for: "silo.example.com:8081"))
        XCTAssertEqual(SignInForm.serverKey(for: "https://silo.example.com"), "silo.example.com")
        XCTAssertNil(SignInForm.serverKey(for: " "))
    }

    @MainActor
    func testThePasswordFormIsHiddenOnlyWhenDeviceSignInCanReplaceIt() {
        XCTAssertFalse(SignInForm.Offer(codeService: .siloDeviceSignIn, passwordLogin: false).passwordSignIn)
        XCTAssertTrue(SignInForm.Offer(codeService: .siloDeviceSignIn, passwordLogin: true).passwordSignIn)
        // A server that doesn't say, or one without Device Sign-In, keeps it.
        XCTAssertTrue(SignInForm.Offer(codeService: .siloDeviceSignIn, passwordLogin: nil).passwordSignIn)
        XCTAssertTrue(SignInForm.Offer(codeService: nil, passwordLogin: false).passwordSignIn)
        XCTAssertTrue(SignInForm.Offer(codeService: .jellyfinQuickConnect, passwordLogin: false).passwordSignIn)
    }

    func testStartReplyDecodesAndGivesTheApprovalPage() throws {
        let reply = try decode(DeviceLoginStartResponse.self, #"""
            {"device_code":"d3v1c3","user_code":"4821-7730","match_code":"warm pony",
             "verification_uri":"http://192.168.1.20:8090/silo/activate",
             "verification_uri_complete":"http://192.168.1.20:8090/silo/activate?code=48217730",
             "expires_at":"2026-01-02T03:14:05.678Z","expires_in":900,"interval":3,
             "device_name":"Living room","device_platform":"tvOS","client_purpose":"device_login","temporary":false}
            """#, path: "/api/v1/auth/device/start")
        XCTAssertEqual(reply.userCode, "4821-7730")
        XCTAssertEqual(reply.interval, 3)
        let approval = try XCTUnwrap(SiloDeviceSignIn.Approval(reply))
        XCTAssertEqual(approval.page.absoluteString, "http://192.168.1.20:8090/silo/activate?code=48217730")
        XCTAssertEqual(approval.address, "192.168.1.20:8090/silo/activate")
    }

    func testOnlyWebAddressesBecomeAnApprovalPage() {
        XCTAssertEqual(SiloDeviceSignIn.Approval(start())?.address, "silo.example.test/activate")
        XCTAssertNil(SiloDeviceSignIn.Approval(start(page: "javascript:alert(1)")))
        XCTAssertNil(SiloDeviceSignIn.Approval(start(page: "vivid://activate?code=1")))
        XCTAssertNil(SiloDeviceSignIn.Approval(start(page: "")))
    }

    func testApprovedPollBecomesAPasswordStyleSession() throws {
        guard case .approved(let login) = try SiloDeviceSignIn.outcome(of: approved()) else {
            return XCTFail("An approved reply with tokens is a session")
        }
        XCTAssertEqual(login.accessToken, "access")
        XCTAssertEqual(login.refreshToken, "refresh")
        XCTAssertEqual(login.expiresIn, 3600)
        XCTAssertEqual(login.user.id, 42)
        XCTAssertEqual(login.user.username, "sam")
        XCTAssertEqual(login.user.role, "admin")
    }

    func testPendingPollCarriesTheExtendedExpiry() throws {
        let reply = try decode(DeviceLoginPollResponse.self, #"""
            {"status":"pending","poll_after":3,"opened":true,"expires_at":"2026-01-02T03:20:00Z",
             "profile_id":"","profile_token":"","temporary":false}
            """#, path: "/api/v1/auth/device/poll")
        guard case .pending(let pollAfter, let expiresAt) = try SiloDeviceSignIn.outcome(of: reply) else {
            return XCTFail("A pending reply keeps waiting")
        }
        XCTAssertEqual(pollAfter, 3)
        XCTAssertEqual(expiresAt, ISO8601DateFormatter().date(from: "2026-01-02T03:20:00Z"))
    }

    // MARK: Outcomes

    func testEveryOtherStatusEndsTheSignIn() {
        func failure(_ status: String, tokens: Bool = false) -> SiloDeviceSignInError? {
            let reply = DeviceLoginPollResponse(status: status, pollAfter: 3, accessToken: tokens ? "a" : nil,
                                                refreshToken: tokens ? "r" : nil, expiresIn: nil, user: nil)
            do {
                _ = try SiloDeviceSignIn.outcome(of: reply)
                return nil
            } catch {
                return error as? SiloDeviceSignInError
            }
        }
        XCTAssertEqual(failure("denied"), .denied)
        XCTAssertEqual(failure("expired"), .expired)
        XCTAssertEqual(failure("consumed"), .used)
        XCTAssertEqual(failure("canceled"), .withdrawn)
        XCTAssertEqual(failure("something_new"), .invalidReply)
        // The tokens come once, so approval without a whole session is final.
        XCTAssertEqual(failure("approved"), .invalidReply)
        XCTAssertEqual(failure("approved", tokens: true), .invalidReply, "No user")
    }

    // MARK: Binding

    func testBindingIsTheSHA256OfTheSecretInBase64URL() throws {
        // The example in Silo's API description: 32 zero bytes.
        let known = DeviceLoginBinding(secretBytes: [UInt8](repeating: 0, count: 32))
        XCTAssertEqual(known.secret, String(repeating: "A", count: 43))
        XCTAssertEqual(known.binding, "Zmh6rfhivXdsj8GLjp-OIAiXFIVu4jOzkCpZHQ1fKSU")

        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        let first = DeviceLoginBinding(), second = DeviceLoginBinding()
        XCTAssertNotEqual(first.secret, second.secret)
        for text in [first.secret, first.binding] {
            XCTAssertEqual(text.count, 43)
            XCTAssertTrue(text.unicodeScalars.allSatisfy(allowed.contains))
        }
    }

    // MARK: Starting

    func testStartSendsABindingOnlyWhenTheServerTakesOne() async throws {
        let script = Script()
        script.startReply = start()
        let bound = try await SiloDeviceSignIn.begin(script.transport, device: ("Living room", "tvOS"))
        XCTAssertEqual(script.starts.last?.binding, bound.binding?.binding)
        XCTAssertEqual(script.starts.last?.binding?.count, 43)
        XCTAssertEqual(script.starts.last?.deviceName, "Living room")

        script.capability = .success(DeviceLoginCapability(state: "available"))
        let unbound = try await SiloDeviceSignIn.begin(script.transport, device: ("Living room", "tvOS"))
        XCTAssertNil(unbound.binding)
        XCTAssertNil(script.starts.last?.binding)
    }

    func testAServerWithoutDeviceSignInNeverStartsACode() async {
        let script = Script()
        script.startReply = start()
        for capability in [Result<DeviceLoginCapability, Error>.success(DeviceLoginCapability(state: "not_configured")),
                           .failure(HTTPError.http(statusCode: 404, body: nil)),
                           .failure(HTTPError.decodingFailed(type: "DeviceLoginCapability", underlying: URLError(.cannotParseResponse)))] {
            script.capability = capability
            do {
                _ = try await SiloDeviceSignIn.begin(script.transport, device: ("Living room", "tvOS"))
                XCTFail("Device sign-in isn't offered")
            } catch {
                XCTAssertEqual(error as? SiloDeviceSignInError, .notAvailable)
            }
        }
        XCTAssertTrue(script.starts.isEmpty)
        // No connection says nothing about the server, so it is shown as it is.
        script.capability = .failure(HTTPError.network(underlying: URLError(.notConnectedToInternet)))
        do {
            _ = try await SiloDeviceSignIn.begin(script.transport, device: ("Living room", "tvOS"))
            XCTFail("The check failed")
        } catch {
            XCTAssertNil(error as? SiloDeviceSignInError)
        }
    }

    // MARK: Waiting

    func testWaitKeepsPollingThroughTemporaryFailuresUntilApproved() async throws {
        let script = Script([
            .success(pending(pollAfter: 5)),
            .failure(HTTPError.network(underlying: URLError(.notConnectedToInternet))),
            .failure(HTTPError.http(statusCode: 503, body: nil)),
            .failure(HTTPError.http(statusCode: 429, body: nil)),
            .failure(HTTPError.requestIdentityChanged),
            .success(try approved()),
        ])
        let binding = DeviceLoginBinding()
        let login = try await script.wait(SiloDeviceSignIn.Request(start: start(), binding: binding))
        XCTAssertEqual(login.accessToken, "access")
        XCTAssertEqual(script.polls.count, 6)
        XCTAssertTrue(script.polls.allSatisfy { $0.deviceCode == "device" && $0.bindingSecret == binding.secret })
        // The start's interval, the server's poll_after, then twice that
        // after rate limiting.
        XCTAssertEqual(script.sleeps, [.seconds(3), .seconds(5), .seconds(5), .seconds(5), .seconds(10), .seconds(10)])
    }

    func testWaitKeepsTheServersSlowerPaceButStillPollsBeforeExpiry() async throws {
        let script = Script([
            .success(pending(pollAfter: 45)),
            .success(pending(pollAfter: 45)),
            .success(try approved()),
        ])
        let login = try await script.wait(SiloDeviceSignIn.Request(start: start(expiresIn: 60), binding: nil))
        XCTAssertEqual(login.accessToken, "access")
        // 45 seconds as asked, then only the 12 left before the code expires.
        XCTAssertEqual(script.sleeps, [.seconds(3), .seconds(45), .seconds(12)])
    }

    func testRateLimitingAfterTheLargestPollIntervalStopsAtExpiry() async {
        let script = Script([
            .success(pending(pollAfter: .max)),
            .failure(HTTPError.http(statusCode: 429, body: nil)),
        ])
        do {
            _ = try await script.wait(SiloDeviceSignIn.Request(start: start(expiresIn: 60), binding: nil))
            XCTFail("The code expires")
        } catch {
            XCTAssertEqual(error as? SiloDeviceSignInError, .expired)
        }
        XCTAssertEqual(script.sleeps, [.seconds(3), .seconds(57)])
        XCTAssertEqual(script.polls.count, 2)
    }

    func testWaitEndsOnAnAnswerAboutTheCode() async {
        let answers: [(Result<DeviceLoginPollResponse, Error>, SiloDeviceSignInError)] = [
            (.success(DeviceLoginPollResponse(status: "denied", pollAfter: 3, accessToken: nil, refreshToken: nil,
                                              expiresIn: nil, user: nil)), .denied),
            (.failure(HTTPError.http(statusCode: 404, body: nil)), .expired),
        ]
        for (answer, expected) in answers {
            let script = Script([.success(pending()), answer])
            do {
                _ = try await script.wait(SiloDeviceSignIn.Request(start: start(), binding: nil))
                XCTFail("The wait ends")
            } catch {
                XCTAssertEqual(error as? SiloDeviceSignInError, expected)
            }
            XCTAssertEqual(script.polls.count, 2)
        }
        // A refusal that isn't about waiting, such as a binding mismatch, is
        // passed on as it is.
        let refused = Script([.failure(HTTPError.http(statusCode: 403, body: nil))])
        do {
            _ = try await refused.wait(SiloDeviceSignIn.Request(start: start(), binding: nil))
            XCTFail("The wait ends")
        } catch {
            XCTAssertEqual((error as? HTTPError)?.statusCode, 403)
        }
    }

    func testUnrepresentableTimeLeftRejectsTheReplyBeforePolling() async {
        let script = Script([])
        let now = Date(timeIntervalSinceReferenceDate: 0)
        let request = SiloDeviceSignIn.Request(start: start(expiresIn: .max, from: now), binding: nil)
        do {
            _ = try await SiloDeviceSignIn.waitForApproval(request, transport: script.transport, now: { now },
                                                           sleep: { _ in throw CancellationError() })
            XCTFail("The reply must be rejected")
        } catch {
            XCTAssertEqual(error as? SiloDeviceSignInError, .invalidReply)
        }
        XCTAssertTrue(script.polls.isEmpty)
    }

    func testWaitFollowsTheLatestExpiryAndIgnoresTheDeviceClock() async {
        // The server's clock is an hour ahead of this device's. The code
        // lasts 9 seconds, and the second poll moves its expiry 6 seconds on.
        let serverNow = Date(timeIntervalSince1970: 1_000 + 3_600)
        let extended = serverNow.addingTimeInterval(15)
        let script = Script([.success(pending()), .success(pending(expiresAt: extended))]
            + Array(repeating: .failure(HTTPError.http(statusCode: 500, body: nil)), count: 10))
        do {
            _ = try await script.wait(SiloDeviceSignIn.Request(start: start(expiresIn: 9, from: serverNow), binding: nil))
            XCTFail("The code expires")
        } catch {
            XCTAssertEqual(error as? SiloDeviceSignInError, .expired)
        }
        // Polls at 3, 6, 9, 12 and 15 seconds: three without the extension.
        XCTAssertEqual(script.polls.count, 5)
    }

    func testACodeUsedAfterAMissedReplySaysTheReplyWasLost() async {
        let consumed = DeviceLoginPollResponse(status: "consumed", pollAfter: 3, accessToken: nil, refreshToken: nil,
                                               expiresIn: nil, user: nil)
        let cases: [(Result<DeviceLoginPollResponse, Error>, SiloDeviceSignInError)] = [
            (.failure(HTTPError.http(statusCode: 503, body: nil)), .replyLost),
            (.failure(HTTPError.requestIdentityChanged), .replyLost),
            (.success(pending()), .used),
        ]
        for (first, expected) in cases {
            let script = Script([first, .success(consumed)])
            do {
                _ = try await script.wait(SiloDeviceSignIn.Request(start: start(), binding: nil))
                XCTFail("The wait ends")
            } catch {
                XCTAssertEqual(error as? SiloDeviceSignInError, expected)
            }
        }
    }

    // MARK: The code screen's state

    /// Suspends until `condition` holds, woken by each change of the phase.
    @MainActor
    private func wait(for flow: CodeSignIn, until condition: () -> Bool) async {
        while !condition() {
            await withCheckedContinuation { continuation in
                withObservationTracking { _ = flow.phase } onChange: { continuation.resume() }
            }
        }
    }

    /// A wait between polls that only ends when the flow is cancelled.
    private static let untilCancelled: @Sendable (Duration) async throws -> Void = { _ in
        try await Task.sleep(for: .seconds(3_600))
    }

    private static let atOnce: @Sendable (Duration) async throws -> Void = { _ in }

    @MainActor
    private func startSilo(_ flow: CodeSignIn, _ script: Script, waitsUntilCancelled: Bool = false,
                           complete: @escaping @MainActor (LoginResponse) async -> SiloDeviceSignIn.Completion = { _ in .signedIn }) {
        script.startReply = start()
        flow.startSiloDeviceSignIn(serverURL: "https://silo.example.test", transport: script.transport,
                                   signOut: { script.signOut($0) },
                                   sleep: waitsUntilCancelled ? Self.untilCancelled : Self.atOnce, complete: complete)
    }

    @MainActor
    func testCancellingWhileWaitingWithdrawsTheCode() async {
        let script = Script()
        let withdrawn = expectation(description: "The code is withdrawn")
        script.onCancel = { withdrawn.fulfill() }
        let flow = CodeSignIn()
        startSilo(flow, script, waitsUntilCancelled: true)
        await wait(for: flow) { flow.code != nil }
        XCTAssertEqual(flow.code, "4821-7730")
        XCTAssertEqual(flow.approval?.address, "silo.example.test/activate")

        flow.cancel()
        XCTAssertNil(flow.approval)
        await fulfillment(of: [withdrawn], timeout: 10)
        XCTAssertEqual(script.cancels, ["device"])
        XCTAssertTrue(script.signOuts.isEmpty)
        XCTAssertEqual(flow.phase, .idle)
    }

    @MainActor
    func testASiloApprovalPageDoesNotOutliveItsService() async {
        let script = Script()
        let withdrawn = expectation(description: "The Silo code is withdrawn")
        script.onCancel = { withdrawn.fulfill() }
        let flow = CodeSignIn()
        startSilo(flow, script, waitsUntilCancelled: true)
        await wait(for: flow) { flow.approval != nil }

        // The profile editors keep one flow across a change of provider.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [QuickConnectStub.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let jellyfin = JellyfinConnection(serverURL: "https://media.example.test/jellyfin", token: nil, userID: nil,
                                          identity: nil, sessionOverride: session)
        flow.startQuickConnect(serverURL: "https://media.example.test/jellyfin", connection: jellyfin) { _ in nil }
        XCTAssertNil(flow.approval)
        await wait(for: flow) { flow.code != nil || flow.failure != nil }
        XCTAssertEqual(flow.service, .jellyfinQuickConnect)
        XCTAssertEqual(flow.code, "123456")
        XCTAssertNil(flow.approval, "A Quick Connect code has no Silo approval page")
        await fulfillment(of: [withdrawn], timeout: 10)
        flow.cancel()
    }

    @MainActor
    func testAnApprovalThatArrivesAfterCancellingIsSignedOut() async throws {
        let script = Script([.success(try approved())])
        let polling = expectation(description: "The approving poll is out")
        let signedOut = expectation(description: "The session is signed out")
        let release = AsyncStream<Void>.makeStream()
        script.beforePollAnswers = {
            polling.fulfill()
            for await _ in release.stream { break }
        }
        script.onSignOut = { signedOut.fulfill() }
        let flow = CodeSignIn()
        var completed = false
        startSilo(flow, script) { _ in
            completed = true
            return .signedIn
        }
        await fulfillment(of: [polling], timeout: 10)
        flow.cancel()
        release.continuation.yield()
        await fulfillment(of: [signedOut], timeout: 10)
        XCTAssertEqual(script.signOuts, ["access"])
        XCTAssertFalse(completed)
        XCTAssertEqual(flow.phase, .idle)
    }

    @MainActor
    func testASessionThatCouldNotBeKeptIsSignedOut() async throws {
        for kept in [false, true] {
            let script = Script([.success(try approved())])
            let flow = CodeSignIn()
            startSilo(flow, script) { login in
                XCTAssertEqual(login.user.id, 42)
                return .failed(message: "Couldn’t save it.", sessionKept: kept)
            }
            await wait(for: flow) { flow.failure != nil }
            XCTAssertEqual(flow.failure, "Couldn’t save it.")
            // A session that is saved or active stays signed in.
            XCTAssertEqual(script.signOuts, kept ? [] : ["access"])
            XCTAssertTrue(script.cancels.isEmpty)
        }
    }

    func testAnAbandonedSessionIsSignedOutOnceAnAccountSwitchLetsItThrough() async {
        // The first two tries meet the closed gate; the third is sent.
        let tries = Script()
        let sent = expectation(description: "The sign-out is sent")
        let waits = expectation(description: "It waits for the gate before each new try")
        waits.expectedFulfillmentCount = 2
        await SiloDeviceSignIn.signOutAbandoned(untilOpen: { waits.fulfill() }) {
            tries.signOut("access")
            guard tries.signOuts.count == 3 else { return false }
            sent.fulfill()
            return true
        }
        await fulfillment(of: [waits, sent], timeout: 10)
        XCTAssertEqual(tries.signOuts.count, 3)

        // A gate that never opens is given up on.
        let refused = Script()
        let gaveUp = expectation(description: "The last try")
        await SiloDeviceSignIn.signOutAbandoned(attempts: 3, untilOpen: {}) {
            refused.signOut("access")
            if refused.signOuts.count == 3 { gaveUp.fulfill() }
            return false
        }
        await fulfillment(of: [gaveUp], timeout: 10)
        XCTAssertEqual(refused.signOuts.count, 3)
    }

    func testSignInRepliesAreNeverLoggedWhenTheyDoNotDecode() {
        for path in ["/api/v1/auth/device/start", "/api/v1/auth/device/poll", "/api/v1/auth/login", "/api/v1/auth/refresh"] {
            XCTAssertFalse(HTTPClient.logsResponseBody(for: path), path)
        }
        XCTAssertTrue(HTTPClient.logsResponseBody(for: "/api/v1/items/42"))
    }

    @MainActor
    func testASavedSessionIsLeftSignedIn() async throws {
        let script = Script([.success(try approved())])
        let flow = CodeSignIn()
        let saved = expectation(description: "The session is saved")
        startSilo(flow, script) { _ in
            saved.fulfill()
            return .signedIn
        }
        await fulfillment(of: [saved], timeout: 10)
        await wait(for: flow) { flow.phase == .idle }
        XCTAssertTrue(script.signOuts.isEmpty)
        XCTAssertTrue(script.cancels.isEmpty)
    }

    // MARK: The choice

    func testSiloOffersDeviceSignIn() {
        XCTAssertEqual(CodeSignIn.Service(.silo), .siloDeviceSignIn)
        XCTAssertEqual(CodeSignIn.Service(.jellyfin), .jellyfinQuickConnect)
        XCTAssertEqual(CodeSignIn.Service(.emby), .embyConnect)
        XCTAssertEqual(CodeSignIn.Service.siloDeviceSignIn.codeAccessibilityLabel("4821-7730"),
                       "Device Sign-In code 4 8 2 1 7 7 3 0")
    }

    func testTemporaryFailuresKeepASiloCodeWaiting() {
        XCTAssertTrue(SiloDeviceSignIn.isTemporary(HTTPError.network(underlying: URLError(.timedOut))))
        XCTAssertFalse(SiloDeviceSignIn.isTemporary(HTTPError.network(underlying: URLError(.cancelled))))
        XCTAssertTrue(SiloDeviceSignIn.isTemporary(HTTPError.requestIdentityChanged))
        for status in [408, 429, 500, 503] {
            XCTAssertTrue(SiloDeviceSignIn.isTemporary(HTTPError.http(statusCode: status, body: nil)), "\(status)")
        }
        for status in [400, 403, 404] {
            XCTAssertFalse(SiloDeviceSignIn.isTemporary(HTTPError.http(statusCode: status, body: nil)), "\(status)")
        }
        XCTAssertFalse(SiloDeviceSignIn.isTemporary(SiloDeviceSignInError.denied))
    }
}

/// A Jellyfin server with Quick Connect on, which hands out one code.
private final class QuickConnectStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url?.path ?? ""
        let (status, body): (Int, String)
        if path.hasSuffix("/QuickConnect/Enabled") {
            (status, body) = (200, "true")
        } else if path.hasSuffix("/QuickConnect/Initiate") {
            (status, body) = (200, #"{"Code":"123456","Secret":"secret"}"#)
        } else {
            (status, body) = (200, #"{"Authenticated":false}"#)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
