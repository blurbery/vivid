import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Silo's network sign-in ("Continue as …" through Tailscale): when it's
/// offered, what is sent, and what happens to a session nobody keeps.
final class SiloNetworkSignInTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String, path: String) throws -> T {
        try HTTPClient.makeJSONDecoder().decode(T.self, from: SiloAPICompatibility.response(Data(json.utf8), path: path))
    }

    private func providers(_ items: String, passwordLogin: Bool = true) throws -> SiloAuthProviderDiscovery {
        try decode(SiloAuthProviderDiscovery.self, #"{"items":[\#(items)],"password_login":\#(passwordLogin)}"#,
                   path: "/api/v1/auth/providers")
    }

    private static let local = #"{"id":"local","display_name":"Silo account","mode":"credentials","default":true}"#

    private func network(path: String = "/api/v2/auth/network/5/sign-in", mode: String = "network", name: String = "Tailscale",
                         identity: String = #"{"display_name":"Sam Example","username":"sam@example.test"}"#) -> String {
        #"{"id":"plugin:5:tailscale","display_name":"\#(name)","mode":"\#(mode)","default":false,"installation_id":"5","network_identity":\#(identity),"network_sign_in_path":"\#(path)"}"#
    }

    private func signIn() throws -> SiloNetworkSignIn {
        try XCTUnwrap(try providers(network()).networkSignIn)
    }

    // MARK: The offer

    func testTheProviderListOffersANetworkSignInOnlyWhenItHasOne() throws {
        let offered = try providers("\(Self.local),\(network())")
        XCTAssertEqual(offered.passwordLogin, true)
        XCTAssertEqual(offered.networkSignIn?.provider, "Tailscale")
        XCTAssertEqual(offered.networkSignIn?.owner, "Sam Example")
        XCTAssertNil(try providers(Self.local).networkSignIn)
        XCTAssertNil(try providers(network(mode: "oauth")).networkSignIn)
        XCTAssertNil(try providers(network(name: " ")).networkSignIn)
    }

    func testTheOwnerFallsBackToTheUsernameThenToNothing() throws {
        XCTAssertEqual(try providers(network(identity: #"{"display_name":"","username":"sam"}"#)).networkSignIn?.owner, "sam")
        let unnamed = try XCTUnwrap(try providers(network(identity: "null")).networkSignIn)
        XCTAssertNil(unnamed.owner)
    }

    /// An entry Vivid can't read must not bring the password form back on a
    /// server that takes no passwords.
    func testAnUnreadableEntryKeepsThePasswordAnswerAndTheOtherEntries() throws {
        let mixed = try providers(#"{"mode":7},"text",\#(network())"#, passwordLogin: false)
        XCTAssertEqual(mixed.passwordLogin, false)
        XCTAssertEqual(mixed.networkSignIn?.provider, "Tailscale")
        let odd = try decode(SiloAuthProviderDiscovery.self, #"{"items":"none","password_login":false}"#, path: "/api/v1/auth/providers")
        XCTAssertEqual(odd.passwordLogin, false)
        XCTAssertNil(odd.networkSignIn)
    }

    func testOnlyAPathOfTheExpectedShapeIsUsed() throws {
        let path = try signIn().path
        XCTAssertEqual(SiloAPICompatibility.route(path, method: "POST").0, "/api/v2/auth/network/5/sign-in")
        for path in ["https://evil.example/api/v2/auth/network/5/sign-in", "/api/v2/auth/network/5/../logout/sign-in",
                     "/api/v2/auth/network//sign-in", "/api/v2/auth/network/x/sign-in", "/api/v2/auth/logout",
                     "/api/v2/auth/network/5/sign-in?x=1", ""] {
            XCTAssertNil(try providers(network(path: path)).networkSignIn, path)
        }
    }

    @MainActor
    func testANetworkSignInLeavesTheRestOfTheOfferAlone() throws {
        let network = try signIn()
        XCTAssertNil(SignInForm.Offer(codeService: .siloDeviceSignIn, passwordLogin: true).networkSignIn)
        XCTAssertTrue(SignInForm.Offer(codeService: .siloDeviceSignIn, passwordLogin: true, networkSignIn: network).passwordSignIn)
        XCTAssertFalse(SignInForm.Offer(codeService: .siloDeviceSignIn, passwordLogin: false, networkSignIn: network).passwordSignIn)
        XCTAssertTrue(SignInForm.Offer(codeService: nil, passwordLogin: false, networkSignIn: network).passwordSignIn)
        XCTAssertEqual(SignInForm.Offer(codeService: nil, networkSignIn: network).networkSignIn, network)
    }

    /// The profile editors only ask about the password form. A server without
    /// Device Sign-In answers them at once, however slow its provider list.
    @MainActor
    func testOnlyTheSignInPagesWaitForTheProviderListWithoutDeviceSignIn() async throws {
        let list = try providers(network(), passwordLogin: false)
        let slow: @Sendable (String) async -> SiloAuthProviderDiscovery? = { _ in
            try? await Task.sleep(for: .seconds(4))
            return Task.isCancelled ? nil : list
        }
        let clock = ContinuousClock(), started = clock.now
        let editor = await SignInForm.offer(for: .silo, serverURL: "https://silo.example.test",
                                            hasCode: { _, _ in false }, providers: slow)
        XCTAssertLessThan(clock.now - started, .seconds(2))
        XCTAssertEqual(editor, SignInForm.Offer())

        let page = await SignInForm.offer(for: .silo, serverURL: "https://silo.example.test", includesNetworkSignIn: true,
                                          hasCode: { _, _ in false }, providers: { _ in list })
        XCTAssertEqual(page.networkSignIn?.provider, "Tailscale")
        XCTAssertNil(page.codeService)
        XCTAssertTrue(page.passwordSignIn)
        let withCode = await SignInForm.offer(for: .silo, serverURL: "https://silo.example.test",
                                              hasCode: { _, _ in true }, providers: { _ in list })
        XCTAssertFalse(withCode.passwordSignIn)
        XCTAssertNil(withCode.networkSignIn)
    }

    // MARK: The reply

    private func login(access: String = "acc", refresh: String = "ref") throws -> LoginResponse {
        try decode(LoginResponse.self, #"""
            {"access_token":"\#(access)","refresh_token":"\#(refresh)","expires_in":3600,"account_created_at":"2025-03-14T09:26:53.589793Z",
             "user":{"id":"1","username":"sam","email":"sam@example.test","role":"user","permissions":["marker_edit"],
                     "download_allowed":true,"password_change_required":false}}
            """#, path: try signIn().path)
    }

    func testTheReplyDecodesAsAPasswordSignInsDoes() throws {
        let login = try login()
        XCTAssertEqual(login.accessToken, "acc")
        XCTAssertEqual(login.refreshToken, "ref")
        XCTAssertEqual(login.user.id, 1)
    }

    func testRefusalsSayWhatToDo() throws {
        let network = try signIn()
        func message(_ status: Int, _ type: String) -> String {
            network.message(for: HTTPError.http(statusCode: status, body:
                #"{"type":"https://siloserver.org/docs/api/v2/problems/\#(type)","status":\#(status),"detail":"Server detail"}"#))
        }
        XCTAssertEqual(message(403, "network_identity_required"), "Connect this device to Tailscale, then try again.")
        XCTAssertEqual(message(403, "not_permitted"), "Tailscale doesn’t allow this device to sign in to this server.")
        XCTAssertTrue(message(409, "email_in_use").contains("then connect Tailscale in Silo"))
        XCTAssertTrue(message(403, "account_required").contains("Ask the server’s owner"))
        XCTAssertEqual(message(503, "provider_unavailable"), "Server detail")
    }

    // MARK: The form

    @MainActor
    private final class Run {
        let form = SignInForm()
        var requests = 0
        var saved: [String] = []
        var signedOut: [String] = []
        var completion = SiloDeviceSignIn.Completion.signedIn
        private var reply: CheckedContinuation<LoginResponse, Error>?

        func start(_ network: SiloNetworkSignIn) {
            form.startNetworkSignIn(
                network, serverURL: "https://silo.example.test",
                request: {
                    self.requests += 1
                    return try await withCheckedThrowingContinuation { self.reply = $0 }
                },
                signOut: { self.signedOut.append($0.accessToken) },
                complete: { self.saved.append($0.accessToken); return self.completion }
            )
        }

        func answer(_ result: Result<LoginResponse, Error>) async {
            await settle { self.reply != nil }
            reply?.resume(with: result)
            reply = nil
        }

        func settle(until done: () -> Bool) async {
            for _ in 0..<1_000 where !done() { await Task.yield() }
        }
    }

    @MainActor
    func testASessionIsSavedOnceHoweverOftenTheButtonIsPressed() async throws {
        let run = Run(), network = try signIn()
        run.start(network)
        run.start(network)
        XCTAssertTrue(run.form.isBusy)
        await run.answer(.success(try login()))
        await run.settle { !run.form.isBusy }
        XCTAssertEqual(run.requests, 1)
        XCTAssertEqual(run.saved, ["acc"])
        XCTAssertEqual(run.signedOut, [])
        XCTAssertNil(run.form.message)
        XCTAssertFalse(run.form.isBusy)
    }

    @MainActor
    func testARefusalSavesNothingAndLeavesTheFormReady() async throws {
        let run = Run()
        run.start(try signIn())
        await run.answer(.failure(HTTPError.http(statusCode: 503, body: nil)))
        await run.settle { !run.form.isBusy }
        XCTAssertFalse(run.form.isBusy)
        XCTAssertNotNil(run.form.message)
        XCTAssertEqual(run.saved, [])
        XCTAssertEqual(run.signedOut, [])
    }

    /// Saving would replace a working login with one that can't be renewed.
    @MainActor
    func testAnIncompleteSessionIsNeverSaved() async throws {
        for (access, refresh, signedOut) in [("acc", "", ["acc"]), ("", "ref", [])] {
            let run = Run()
            run.start(try signIn())
            await run.answer(.success(try login(access: access, refresh: refresh)))
            await run.settle { !run.form.isBusy && run.signedOut == signedOut }
            XCTAssertEqual(run.saved, [])
            XCTAssertEqual(run.signedOut, signedOut)
            XCTAssertNotNil(run.form.message)
            XCTAssertFalse(run.form.isBusy)
        }
    }

    @MainActor
    func testASessionThatArrivesAfterThePageWasLeftIsSignedOut() async throws {
        let run = Run()
        run.start(try signIn())
        await run.settle { run.requests == 1 }
        run.form.leaveNetworkSignIn()
        XCTAssertFalse(run.form.isBusy)
        await run.answer(.success(try login()))
        await run.settle { !run.signedOut.isEmpty }
        XCTAssertEqual(run.signedOut, ["acc"])
        XCTAssertEqual(run.saved, [])
        XCTAssertNil(run.form.message)
    }

    @MainActor
    func testASessionThatCouldNotBeSavedIsSignedOutUnlessItWasKept() async throws {
        for kept in [false, true] {
            let run = Run()
            run.completion = .failed(message: "Couldn’t save", sessionKept: kept)
            run.start(try signIn())
            await run.answer(.success(try login()))
            await run.settle { !run.form.isBusy }
            XCTAssertEqual(run.form.message, "Couldn’t save")
            XCTAssertEqual(run.signedOut, kept ? [] : ["acc"])
        }
    }
}
