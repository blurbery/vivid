import Synchronization
import XCTest
@testable import Vivid

/// The connection monitor's two-failure rule, the one quiet retry for a GET
/// that got no reply, and the text an error panel shows for each kind of
/// network failure.
final class NetworkReliabilityTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            // No test here may reach a real server through the probe.
            ConnectionMonitor.shared.probeOverride = { false }
            ConnectionMonitor.shared.noteServerResponded()
        }
        RetryStub.reset()
    }

    override func tearDown() async throws {
        await MainActor.run {
            ConnectionMonitor.shared.noteServerResponded()
            ConnectionMonitor.shared.probeOverride = nil
        }
        try await super.tearDown()
    }

    // MARK: - Unreachable detection

    @MainActor
    func testOneFailedRequestDoesNotMarkTheServerUnreachable() {
        let monitor = ConnectionMonitor.shared
        monitor.noteServerUnreachable()

        XCTAssertNotEqual(monitor.serverStatus, .unreachable)
        XCTAssertEqual(monitor.consecutiveFailures, 1)
        XCTAssertEqual(monitor.isServerReachable, monitor.isDeviceOnline, "Play stays available after one failure")
    }

    @MainActor
    func testTwoFailuresInARowMarkTheServerUnreachable() {
        let monitor = ConnectionMonitor.shared
        monitor.noteServerUnreachable()
        monitor.noteServerUnreachable()

        XCTAssertEqual(monitor.serverStatus, .unreachable)
        XCTAssertFalse(monitor.isServerReachable)
        XCTAssertTrue(monitor.isOffline)
    }

    @MainActor
    func testAReplyBetweenFailuresStartsTheCountAgain() {
        let monitor = ConnectionMonitor.shared
        monitor.noteServerUnreachable()
        monitor.noteServerResponded()
        monitor.noteServerUnreachable()

        XCTAssertEqual(monitor.serverStatus, .reachable)
        XCTAssertEqual(monitor.consecutiveFailures, 1)
    }

    @MainActor
    func testAReplyAfterAnOutageMarksTheServerReachableAgain() {
        let monitor = ConnectionMonitor.shared
        monitor.noteServerUnreachable()
        monitor.noteServerUnreachable()
        monitor.noteServerResponded()

        XCTAssertEqual(monitor.serverStatus, .reachable)
        XCTAssertEqual(monitor.consecutiveFailures, 0)
        XCTAssertFalse(monitor.isOffline && monitor.isDeviceOnline)
    }

    /// The first failure asks the server again at once, and that check's own
    /// failure is the second, so a server that is really down is still found
    /// without waiting for another request.
    @MainActor
    func testFirstFailureAsksTheServerAgainAndAFailedCheckMarksItUnreachable() async throws {
        let monitor = ConnectionMonitor.shared
        try XCTSkipUnless(monitor.isDeviceOnline, "The check only runs while the device is online")
        final class Count { var value = 0 }
        let probes = Count()
        monitor.probeOverride = {
            probes.value += 1
            // What a failed probe request reports through the request path.
            ConnectionMonitor.shared.noteServerUnreachable()
            return false
        }

        monitor.noteServerUnreachable()
        XCTAssertNotEqual(monitor.serverStatus, .unreachable, "The check hasn't answered yet")

        let deadline = ContinuousClock.now + .seconds(5)
        while monitor.serverStatus != .unreachable, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(monitor.serverStatus, .unreachable)
        XCTAssertEqual(probes.value, 1)
    }

    @MainActor
    func testFirstFailureCheckThatGetsAnAnswerKeepsTheServerReachable() async throws {
        let monitor = ConnectionMonitor.shared
        try XCTSkipUnless(monitor.isDeviceOnline, "The check only runs while the device is online")
        let answered = expectation(description: "the check ran")
        monitor.probeOverride = {
            ConnectionMonitor.shared.noteServerResponded()
            answered.fulfill()
            return true
        }

        monitor.noteServerUnreachable()
        await fulfillment(of: [answered], timeout: 5)

        XCTAssertEqual(monitor.serverStatus, .reachable)
        XCTAssertEqual(monitor.consecutiveFailures, 0)
    }

    /// A GET's second failure counts as two only while its first one still
    /// stands. A reply from the server between the attempts starts the
    /// count again, so the second failure is then an ordinary first one.
    @MainActor
    func testSecondAttemptCountsOnceWhenAReplyCameBetweenTheAttempts() {
        let monitor = ConnectionMonitor.shared
        let firstFailureEpoch = monitor.failureEpoch
        monitor.noteServerResponded()
        monitor.noteServerUnreachable(askedTwiceSince: firstFailureEpoch)

        XCTAssertNotEqual(monitor.serverStatus, .unreachable)
        XCTAssertEqual(monitor.consecutiveFailures, 1)

        monitor.noteServerResponded()
        monitor.noteServerUnreachable(askedTwiceSince: monitor.failureEpoch)
        XCTAssertEqual(monitor.serverStatus, .unreachable, "With nothing in between, both attempts count")
    }

    @MainActor
    func testRetryIsHeldBackWhileTheServerIsFailing() throws {
        let monitor = ConnectionMonitor.shared
        try XCTSkipUnless(monitor.isDeviceOnline, "Offline, no retry is allowed at all")
        XCTAssertTrue(monitor.allowsTransientRetry)

        monitor.noteServerUnreachable()
        XCTAssertFalse(monitor.allowsTransientRetry, "The check after a first failure must not be doubled")

        monitor.noteServerUnreachable()
        XCTAssertFalse(monitor.allowsTransientRetry, "An outage must not double every request's wait")

        monitor.noteServerResponded()
        XCTAssertTrue(monitor.allowsTransientRetry)
    }

    // MARK: - Which failures are retried

    func testOnlyAGetThatFailedForAPassingReasonIsRetried() {
        for code: URLError.Code in [.networkConnectionLost, .timedOut, .cannotFindHost, .dnsLookupFailed] {
            XCTAssertTrue(TransientRequestRetry.isRetryable(method: "GET", error: URLError(code)), "\(code)")
            XCTAssertTrue(TransientRequestRetry.isRetryable(method: nil, error: URLError(code)), "no method is a GET")
            for method in ["POST", "PUT", "PATCH", "DELETE"] {
                XCTAssertFalse(TransientRequestRetry.isRetryable(method: method, error: URLError(code)), "\(method) \(code)")
            }
        }
        for code: URLError.Code in [.cancelled, .cannotConnectToHost, .notConnectedToInternet, .secureConnectionFailed,
                                    .serverCertificateUntrusted, .badServerResponse, .userAuthenticationRequired] {
            XCTAssertFalse(TransientRequestRetry.isRetryable(method: "GET", error: URLError(code)), "\(code)")
        }
        XCTAssertFalse(TransientRequestRetry.isRetryable(method: "GET", error: CancellationError()))
        XCTAssertFalse(TransientRequestRetry.isRetryable(method: "GET", error: HTTPError.http(statusCode: 503, body: nil)))
    }

    func testATimeoutIsNotRetriedWhereTheFirstWaitWasAlreadyLong() {
        XCTAssertFalse(TransientRequestRetry.isRetryable(method: "GET", error: URLError(.timedOut), retriesTimeout: false))
        XCTAssertTrue(TransientRequestRetry.isRetryable(method: "GET", error: URLError(.networkConnectionLost), retriesTimeout: false))
        XCTAssertTrue(TransientRequestRetry.isRetryable(method: "GET", error: URLError(.dnsLookupFailed), retriesTimeout: false))
    }

    func testBackoffIsShortAndSpreadOut() {
        let delays = (0..<200).map { _ in TransientRequestRetry.backoff() }
        XCTAssertTrue(delays.allSatisfy { $0 >= .milliseconds(200) && $0 <= .milliseconds(500) })
        XCTAssertGreaterThan(Set(delays).count, 1, "Requests that failed together must not all go again at once")
    }

    // MARK: - The Silo transport

    func testGetThatLosesItsConnectionOnceIsSentAgainAndSucceeds() async throws {
        try await skipUnlessOnline()
        let http = await makeClient()
        RetryStub.configure { attempt, _ in
            if attempt == 1 { throw URLError(.networkConnectionLost) }
            return (200, #"{"status":"ok"}"#)
        }

        let health: HealthStatus = try await http.get("/api/v1/health")

        XCTAssertEqual(health.status, "ok")
        XCTAssertEqual(RetryStub.requests().count, 2)
        let failures = await MainActor.run { ConnectionMonitor.shared.consecutiveFailures }
        XCTAssertEqual(failures, 0, "A failure the retry recovered from is never reported")
    }

    /// Both attempts of one GET failed, so the server has already been asked
    /// twice: it is marked unreachable without a further check.
    func testGetThatFailsBothAttemptsThrowsAndMarksTheServerUnreachable() async throws {
        try await skipUnlessOnline()
        let http = await makeClient()
        RetryStub.configure { _, _ in throw URLError(.networkConnectionLost) }

        do {
            let _: HealthStatus = try await http.get("/api/v1/health")
            XCTFail("Both attempts failed")
        } catch HTTPError.network(let underlying) {
            XCTAssertEqual((underlying as? URLError)?.code, .networkConnectionLost)
        }

        XCTAssertEqual(RetryStub.requests().count, 2, "One retry, never more")
        let status = await MainActor.run { ConnectionMonitor.shared.serverStatus }
        XCTAssertEqual(status, .unreachable)
    }

    func testRequestThatIsNotRetriedCountsAsOneFailure() async throws {
        let http = await makeClient()
        RetryStub.configure { _, _ in throw URLError(.cannotConnectToHost) }

        do {
            try await http.postVoid("/api/v1/watchlist")
            XCTFail("The request failed")
        } catch HTTPError.network {}

        let (failures, status) = await MainActor.run {
            (ConnectionMonitor.shared.consecutiveFailures, ConnectionMonitor.shared.serverStatus)
        }
        XCTAssertEqual(failures, 1)
        XCTAssertNotEqual(status, .unreachable, "One failure only asks the server again")
    }

    /// After a long time away the first request out is the one that asks
    /// which API the server speaks, so it is the one that meets a stale
    /// socket.
    func testDiscoveryThatLosesItsConnectionOnceIsAskedAgain() async throws {
        try await skipUnlessOnline()
        let http = await makeClient(discovery: SiloAPIDiscovery())
        RetryStub.configure { attempt, request in
            if attempt == 1 { throw URLError(.networkConnectionLost) }
            if request.url!.path == "/api/v2/system/info" { return (404, "{}") }
            return (200, #"{"status":"ok"}"#)
        }

        let health: HealthStatus = try await http.get("/api/v1/health")

        XCTAssertEqual(health.status, "ok")
        XCTAssertEqual(RetryStub.requests().map { $0.url!.path },
                       ["/api/v2/system/info", "/api/v2/system/info", "/api/v1/health"])
        let failures = await MainActor.run { ConnectionMonitor.shared.consecutiveFailures }
        XCTAssertEqual(failures, 0)
    }

    func testDiscoveryThatFailsBothAttemptsMarksTheServerUnreachable() async throws {
        try await skipUnlessOnline()
        let http = await makeClient(discovery: SiloAPIDiscovery())
        RetryStub.configure { _, _ in throw URLError(.networkConnectionLost) }

        do {
            let _: HealthStatus = try await http.get("/api/v1/health")
            XCTFail("Both attempts failed")
        } catch HTTPError.network {}

        XCTAssertEqual(RetryStub.requests().count, 2)
        let status = await MainActor.run { ConnectionMonitor.shared.serverStatus }
        XCTAssertEqual(status, .unreachable)
    }

    /// A request that reports no reachability (a server being added, or
    /// another saved one) keeps its caller's own retry rules.
    func testGetToAServerThatIsNotTheOneInUseIsNotSentAgain() async throws {
        let http = await makeClient()
        RetryStub.configure { _, _ in throw URLError(.networkConnectionLost) }

        do {
            let _: HealthStatus = try await http.getUnauthenticated(
                serverURL: "http://network-reliability-candidate.invalid", path: "/api/v1/health")
            XCTFail("The request failed")
        } catch HTTPError.network {}

        XCTAssertEqual(RetryStub.requests().count, 1)
        let failures = await MainActor.run { ConnectionMonitor.shared.consecutiveFailures }
        XCTAssertEqual(failures, 0, "A candidate server's failure says nothing about the one in use")
    }

    func testPostThatLosesItsConnectionIsNotSentAgain() async throws {
        let http = await makeClient()
        RetryStub.configure { _, _ in throw URLError(.networkConnectionLost) }

        do {
            try await http.postVoid("/api/v1/watchlist")
            XCTFail("The request failed")
        } catch HTTPError.network {}

        XCTAssertEqual(RetryStub.requests().count, 1, "A write must never be sent twice")
    }

    func testGetRefusedByTheServerIsNotSentAgain() async throws {
        let http = await makeClient()
        RetryStub.configure { _, _ in throw URLError(.cannotConnectToHost) }

        do {
            let _: HealthStatus = try await http.get("/api/v1/health")
            XCTFail("The request failed")
        } catch HTTPError.network {}

        XCTAssertEqual(RetryStub.requests().count, 1)
    }

    func testGetIsNotSentAgainWhileTheServerIsAlreadyFailing() async throws {
        let http = await makeClient()
        await MainActor.run { ConnectionMonitor.shared.noteServerUnreachable() }
        RetryStub.configure { _, _ in throw URLError(.networkConnectionLost) }

        do {
            let _: HealthStatus = try await http.get("/api/v1/health")
            XCTFail("The request failed")
        } catch HTTPError.network {}

        XCTAssertEqual(RetryStub.requests().count, 1)
        let status = await MainActor.run { ConnectionMonitor.shared.serverStatus }
        XCTAssertEqual(status, .unreachable, "The second failure in a row marks the server unreachable")
    }

    // MARK: - Emby and Jellyfin

    func testSignedInEmbyGetThatLosesItsConnectionIsSentAgainOnce() async throws {
        try await skipUnlessOnline()
        let connection = try await embyConnection(signedIn: true)
        RetryStub.configure { attempt, _ in
            if attempt == 1 { throw URLError(.networkConnectionLost) }
            return (200, "{}")
        }

        _ = try await connection.data("GET", "/System/Info")

        XCTAssertEqual(RetryStub.requests().count, 2)
    }

    func testSignedInJellyfinGetThatLosesItsConnectionIsSentAgainOnce() async throws {
        try await skipUnlessOnline()
        let connection = try await jellyfinConnection(signedIn: true)
        RetryStub.configure { attempt, _ in
            if attempt == 1 { throw URLError(.dnsLookupFailed) }
            return (200, "{}")
        }

        _ = try await connection.data("GET", "/System/Info")

        XCTAssertEqual(RetryStub.requests().count, 2)
    }

    /// Emby and Jellyfin wait 30 seconds for a reply, so a timeout isn't
    /// doubled, and a write is never sent twice.
    func testEmbyAndJellyfinDoNotRepeatATimeoutOrAWrite() async throws {
        let emby = try await embyConnection(signedIn: true)
        RetryStub.configure { _, _ in throw URLError(.timedOut) }
        await assertThrowsURLError(.timedOut) { _ = try await emby.data("GET", "/System/Info") }
        XCTAssertEqual(RetryStub.requests().count, 1)

        await resetMonitor()
        RetryStub.reset()
        RetryStub.configure { _, _ in throw URLError(.networkConnectionLost) }
        await assertThrowsURLError(.networkConnectionLost) { _ = try await emby.data("POST", "/Sessions/Playing", body: [:]) }
        XCTAssertEqual(RetryStub.requests().count, 1)

        await resetMonitor()
        RetryStub.reset()
        let jellyfin = try await jellyfinConnection(signedIn: true)
        RetryStub.configure { _, _ in throw URLError(.timedOut) }
        await assertThrowsURLError(.timedOut) { _ = try await jellyfin.data("GET", "/System/Info") }
        XCTAssertEqual(RetryStub.requests().count, 1)
    }

    /// A sign-in page checking an address has no account: its failures say
    /// nothing about the server in use and keep their own retry rules.
    func testConnectionWithoutASignInIsNotRetriedAndReportsNothing() async throws {
        // The same address is the one in use, so only the missing sign-in
        // keeps these failures away from the monitor.
        var connection = try await embyConnection(signedIn: true)
        connection = EmbyConnection(serverURL: connection.serverURL, token: nil, userID: nil, identity: nil,
                                    sessionOverride: connection.sessionOverride)
        RetryStub.configure { _, _ in throw URLError(.networkConnectionLost) }

        await assertThrowsURLError(.networkConnectionLost) { _ = try await connection.data("GET", "/System/Info/Public") }
        await assertThrowsURLError(.networkConnectionLost) { _ = try await connection.data("GET", "/System/Info/Public") }

        XCTAssertEqual(RetryStub.requests().count, 2, "One request each, no second attempts")
        try await Task.sleep(for: .milliseconds(100))
        let (failures, status) = await MainActor.run {
            (ConnectionMonitor.shared.consecutiveFailures, ConnectionMonitor.shared.serverStatus)
        }
        XCTAssertEqual(failures, 0)
        XCTAssertNotEqual(status, .unreachable)
    }

    func testSignedInEmbyRequestsMarkTheServerUnreachableAndReachableAgain() async throws {
        let connection = try await embyConnection(signedIn: true)
        try await assertOutcomesReachTheMonitor { _ = try await connection.data("GET", "/System/Info") }
    }

    func testSignedInEmbyGetThatFailsBothAttemptsMarksTheServerUnreachable() async throws {
        try await skipUnlessOnline()
        let connection = try await embyConnection(signedIn: true)
        RetryStub.configure { _, _ in throw URLError(.networkConnectionLost) }

        await assertThrowsURLError(.networkConnectionLost) { _ = try await connection.data("GET", "/System/Info") }

        XCTAssertEqual(RetryStub.requests().count, 2)
        let deadline = ContinuousClock.now + .seconds(5)
        while await MainActor.run(body: { ConnectionMonitor.shared.serverStatus != .unreachable }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let status = await MainActor.run { ConnectionMonitor.shared.serverStatus }
        XCTAssertEqual(status, .unreachable, "A GET that failed twice has already asked the server again")
    }

    func testSignedInJellyfinRequestsMarkTheServerUnreachableAndReachableAgain() async throws {
        let connection = try await jellyfinConnection(signedIn: true)
        try await assertOutcomesReachTheMonitor { _ = try await connection.data("GET", "/System/Info") }
    }

    /// The probe counts any HTTP reply as an answer, and a 401 from it must
    /// not end the session the way an account request's would.
    func testProbeCountsAnyReplyAndNeverEndsTheSession() async throws {
        let expired = expectation(forNotification: .vividSessionExpired, object: nil)
        expired.isInverted = true
        let emby = try await embyConnection(signedIn: true)
        RetryStub.configure { _, _ in (401, "{}") }

        let embyAnswered = await emby.answersProbe()
        XCTAssertTrue(embyAnswered)
        XCTAssertEqual(RetryStub.requests().last?.url?.path, "/emby/System/Info/Public")
        XCTAssertNil(RetryStub.requests().last?.value(forHTTPHeaderField: "X-Emby-Token"), "The probe carries no credential")

        RetryStub.configure { _, _ in throw URLError(.networkConnectionLost) }
        let embyDown = await emby.answersProbe()
        XCTAssertFalse(embyDown)
        XCTAssertEqual(RetryStub.requests().count, 2, "The probe is itself the second ask and is never sent again")
        await fulfillment(of: [expired], timeout: 0.3)

        await resetMonitor()
        RetryStub.reset()
        let jellyfin = try await jellyfinConnection(signedIn: true)
        RetryStub.configure { _, _ in (401, "{}") }
        let jellyfinAnswered = await jellyfin.answersProbe()
        XCTAssertTrue(jellyfinAnswered)
        XCTAssertEqual(RetryStub.requests().last?.url?.path, "/System/Info/Public")
        XCTAssertNil(RetryStub.requests().last?.value(forHTTPHeaderField: "Authorization"))
    }

    // MARK: - Error text

    func testNetworkFailuresAreToldApart() {
        typealias Failure = ErrorState.NetworkFailure
        XCTAssertEqual(Failure(URLError(.notConnectedToInternet), isDeviceOnline: true), .deviceOffline)
        XCTAssertEqual(Failure(URLError(.dataNotAllowed), isDeviceOnline: true), .deviceOffline)
        XCTAssertEqual(Failure(URLError(.timedOut), isDeviceOnline: false), .deviceOffline)
        XCTAssertEqual(Failure(URLError(.secureConnectionFailed), isDeviceOnline: false), .deviceOffline)
        XCTAssertEqual(Failure(URLError(.secureConnectionFailed), isDeviceOnline: true), .insecureConnection)
        XCTAssertEqual(Failure(URLError(.serverCertificateUntrusted), isDeviceOnline: true), .insecureConnection)
        XCTAssertEqual(Failure(URLError(.serverCertificateHasBadDate), isDeviceOnline: true), .insecureConnection)
        XCTAssertEqual(Failure(URLError(.timedOut), isDeviceOnline: true), .timedOut)
        XCTAssertEqual(Failure(URLError(.cannotConnectToHost), isDeviceOnline: true), .serverUnreachable)
        XCTAssertEqual(Failure(URLError(.cannotFindHost), isDeviceOnline: true), .serverUnreachable)
        XCTAssertEqual(Failure(URLError(.networkConnectionLost), isDeviceOnline: true), .serverUnreachable)
        XCTAssertEqual(Failure(CancellationError(), isDeviceOnline: true), .serverUnreachable)

        let messages = Set([Failure.deviceOffline, .insecureConnection, .timedOut, .serverUnreachable].map(\.message))
        XCTAssertEqual(messages.count, 4, "Each kind of failure has its own text")
    }

    /// Emby and Jellyfin throw the system's error unwrapped, where Silo's
    /// transport wraps it. Neither may reach the panel as system text.
    func testWrappedAndUnwrappedTransportErrorsReadTheSame() {
        for code: URLError.Code in [.timedOut, .cannotConnectToHost, .secureConnectionFailed, .notConnectedToInternet] {
            let raw = ErrorState(URLError(code), isDeviceOnline: true)
            let wrapped = ErrorState(HTTPError.network(underlying: URLError(code)), isDeviceOnline: true)
            XCTAssertEqual(raw, wrapped, "\(code)")
            XCTAssertNil(raw.statusCode)
            XCTAssertTrue(raw.isTransient)
            XCTAssertEqual(raw.message, ErrorState.NetworkFailure(URLError(code), isDeviceOnline: true).message)
            XCTAssertNotEqual(raw.message, URLError(code).localizedDescription)
        }
    }

    func testOfflineDeviceReadsAsOfflineWhateverTheError() {
        let offline = ErrorState.NetworkFailure.deviceOffline.message
        XCTAssertEqual(ErrorState(URLError(.timedOut), isDeviceOnline: false).message, offline)
        XCTAssertEqual(ErrorState(HTTPError.network(underlying: URLError(.cannotFindHost)), isDeviceOnline: false).message, offline)
        XCTAssertNotEqual(ErrorState(HTTPError.http(statusCode: 500, body: nil), isDeviceOnline: false).message, offline,
                          "A reply from the server is never an offline device")
    }

    func testForbiddenIsNotAnExpiredSession() {
        let forbidden = ErrorState(HTTPError.http(statusCode: 403, body: nil))
        XCTAssertFalse(forbidden.isAuthFailure, "Signing in again doesn't lift a refusal")
        XCTAssertTrue(forbidden.isForbidden)
        XCTAssertFalse(forbidden.isTransient)

        let expired = ErrorState(HTTPError.http(statusCode: 401, body: nil))
        XCTAssertTrue(expired.isAuthFailure)
        XCTAssertFalse(expired.isForbidden)
        XCTAssertNotEqual(forbidden.message, expired.message)

        XCTAssertEqual(ErrorState(APIError.httpError(statusCode: 403)).message, forbidden.message)
    }

    // MARK: - Helpers

    private func skipUnlessOnline() async throws {
        let online = await MainActor.run { ConnectionMonitor.shared.isDeviceOnline }
        try XCTSkipUnless(online, "No retry is made while the device is offline")
    }

    private func resetMonitor() async {
        await MainActor.run { ConnectionMonitor.shared.noteServerResponded() }
    }

    private func assertThrowsURLError(
        _ code: URLError.Code, file: StaticString = #filePath, line: UInt = #line, _ work: () async throws -> Void
    ) async {
        do {
            try await work()
            XCTFail("The request failed", file: file, line: line)
        } catch {
            XCTAssertEqual((error as? URLError)?.code, code, "Emby and Jellyfin throw the system's error as it is", file: file, line: line)
        }
    }

    /// Two failed requests mark the server unreachable, and the next reply
    /// marks it reachable again, as for Silo.
    private func assertOutcomesReachTheMonitor(
        file: StaticString = #filePath, line: UInt = #line, _ request: () async throws -> Void
    ) async throws {
        RetryStub.configure { _, _ in throw URLError(.cannotConnectToHost) }
        try? await request()
        try? await request()
        let deadline = ContinuousClock.now + .seconds(5)
        while await MainActor.run(body: { ConnectionMonitor.shared.serverStatus != .unreachable }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let down = await MainActor.run { ConnectionMonitor.shared.serverStatus }
        XCTAssertEqual(down, .unreachable, file: file, line: line)

        RetryStub.configure { _, _ in (500, "{}") }
        try? await request()
        let up = await MainActor.run { ConnectionMonitor.shared.serverStatus }
        XCTAssertEqual(up, .reachable, "Any HTTP reply, an error status included, shows the server is up", file: file, line: line)
    }

    private func stubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RetryStub.self]
        let session = URLSession(configuration: config)
        addTeardownBlock { session.invalidateAndCancel() }
        return session
    }

    private func embyConnection(signedIn: Bool) async throws -> EmbyConnection {
        let identity = signedIn
            ? try await installThemeTestSession(serverID: "emby:network-test-\(UUID().uuidString)", token: "secret-token") : nil
        return EmbyConnection(serverURL: "https://media.example.test", token: identity?.accessToken, userID: "user-1",
                              identity: identity, sessionOverride: stubSession())
    }

    private func jellyfinConnection(signedIn: Bool) async throws -> JellyfinConnection {
        let identity = signedIn
            ? try await installThemeTestSession(serverID: "jellyfin:network-test-\(UUID().uuidString)", token: "secret-token") : nil
        return JellyfinConnection(serverURL: "https://media.example.test", token: identity?.accessToken, userID: "user-1",
                                  identity: identity, sessionOverride: stubSession())
    }

    private func makeClient(discovery: SiloAPIDiscovery = SiloAPIDiscovery(legacyOnly: true)) async -> HTTPClient {
        let name = "NetworkReliabilityTests." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        let tokens = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                                defaults: SharedDefaults(suite: suite, standard: suite))
        await tokens.switchActiveServer(serverId: "server-a")
        await tokens.setServerUrl("http://network-reliability-test.invalid")
        await tokens.setProfileId("profile-a")
        await tokens.saveTokens(accessToken: "fake", refreshToken: "dummy")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RetryStub.self]
        let session = URLSession(configuration: config)
        addTeardownBlock {
            session.invalidateAndCancel()
            UserDefaults().removePersistentDomain(forName: name)
        }
        return HTTPClient(apiDiscovery: discovery, session: session, tokenStore: tokens)
    }
}

/// Answers each request from a handler that is told which attempt it is.
private final class RetryStub: URLProtocol {
    typealias Reply = (Int, String)
    private struct State {
        var handler: (@Sendable (Int, URLRequest) throws -> Reply)?
        var recorded: [URLRequest] = []
    }
    private static let state = Mutex(State())

    static func reset() {
        state.withLock { $0 = State() }
    }
    static func configure(_ handler: @escaping @Sendable (Int, URLRequest) throws -> Reply) {
        state.withLock { $0.handler = handler }
    }
    static func requests() -> [URLRequest] {
        state.withLock { $0.recorded }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (attempt, handler) = Self.state.withLock { state -> (Int, (@Sendable (Int, URLRequest) throws -> Reply)?) in
                state.recorded.append(request)
                return (state.recorded.count, state.handler)
            }
            guard let handler else { throw URLError(.badServerResponse) }
            let (status, body) = try handler(attempt, request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
