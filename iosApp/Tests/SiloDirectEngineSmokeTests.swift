import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The real engine, end to end: Vivid's loader opens the embedded framework,
/// the connection brings it up against a stand-in server, and bytes are read
/// through the loopback gateway.
///
/// It needs two things no ordinary test run has, and skips without them:
///
/// - an app built with `VDC.framework` embedded, from a test build of the
///   engine (one that takes `test_ca_pem`);
/// - `VIVID_VDC_SMOKE_CONFIG`, the path of the configuration a running
///   stand-in server wrote (pass it to `xcodebuild` as
///   `TEST_RUNNER_VIVID_VDC_SMOKE_CONFIG`). The stand-in is the engine's own
///   smoke server: coordination, signalling, STUN and an API host that serves
///   `/api/v2/stream/media.bin` over the direct listener.
///
/// The failure test also needs to tell the stand-in what to do, and skips
/// without these: `VIVID_VDC_SMOKE_CONTROL`, a named pipe that is the
/// stand-in's standard input (it takes `reject on` and `reject off`), and
/// `VIVID_VDC_SMOKE_PID`, a file holding its process id, so the test can
/// kill it mid-stream. A simulator's processes share the Mac's file system
/// and process table, which is what makes both work.
///
/// Loading the engine starts its Go runtime in the test process for good, so
/// this never runs by accident.
final class SiloDirectEngineSmokeTests: XCTestCase {
    private struct Smoke: Sendable {
        let coordinationURL: String
        let ticket: String
        let privateKey: Data
        let apiNodeKey: String
        let tlsPin: String
        let stunServers: [String]
        let upstreamHost: String
        let basePath: String
        let testCA: String?
    }

    private func loadSmoke() throws -> Smoke {
        guard SiloDirectEngineLoader.isEmbedded else {
            throw XCTSkip("This build doesn't embed the direct-connection engine.")
        }
        guard let path = ProcessInfo.processInfo.environment["VIVID_VDC_SMOKE_CONFIG"], !path.isEmpty else {
            throw XCTSkip("Set VIVID_VDC_SMOKE_CONFIG to a stand-in server's configuration.")
        }
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any])
        return Smoke(
            coordinationURL: try XCTUnwrap(object["coordination_url"] as? String),
            ticket: try XCTUnwrap(object["ticket"] as? String),
            privateKey: try XCTUnwrap((object["private_key"] as? String).flatMap { Data(base64Encoded: $0) }),
            apiNodeKey: try XCTUnwrap(object["api_node_key"] as? String),
            tlsPin: try XCTUnwrap(object["tls_pin"] as? String),
            stunServers: object["stun_servers"] as? [String] ?? [],
            upstreamHost: object["upstream_host"] as? String ?? "example.com",
            basePath: object["base_path"] as? String ?? "",
            testCA: object["test_ca_pem"] as? String
        )
    }

    func testEngineLoadsStartsCarriesBytesAndStopsCleanly() async throws {
        let smoke = try loadSmoke()
        let name = "SiloDirectEngineSmokeTests." + UUID().uuidString
        let previousDefaults = SiloDirectFeature.defaults
        SiloDirectFeature.defaults = UserDefaults(suiteName: name)!
        #if DEBUG
        if let testCA = smoke.testCA { SiloDirectVDCFormat.debugExtraStartConfiguration = ["test_ca_pem": testCA] }
        #endif
        defer {
            SiloDirectFeature.defaults = previousDefaults
            UserDefaults().removePersistentDomain(forName: name)
            #if DEBUG
            SiloDirectVDCFormat.debugExtraStartConfiguration = [:]
            #endif
        }

        // The address Vivid would have saved: the stand-in's upstream host
        // and base path. Coordination is the stand-in's own absolute URL.
        let route = "https://\(smoke.upstreamHost)\(smoke.basePath)"
        let context = SiloDirectContext(
            identity: RefreshAccountIdentity(serverId: "smoke", serverURL: route, credentialGenerationID: UUID()),
            profileId: "profile-smoke", route: route)
        let capability = try Self.capabilityDocument(smoke)
        let enrolledKeys = SiloDirectLocked<[String]>([])
        var timing = SiloDirectEnvironment.Timing()
        timing.cooldowns = [0.5, 0.5]
        timing.statusInterval = 0.5
        let environment = Self.environment(
            smoke: smoke, context: context, capability: capability, timing: timing, enrolledKeys: enrolledKeys,
            ticket: { _ in smoke.ticket })
        let diagnostics = SiloDirectDiagnostics()
        let connection = SiloDirectConnection(environment: environment, diagnostics: diagnostics)
        // A test that fails part-way still stops the real engine, whose C
        // session outlives the Swift object.
        addTeardownBlock { await connection.stop(reason: .signOut, withdraw: false) }

        // Bring-up: load, enroll, start, confirmed direct path.
        let began = Date()
        await connection.intent()
        await connection.waitForStartForTesting()
        var state = await connection.state
        XCTAssertEqual(state, .ready, "\(String(describing: diagnostics.snapshot()))")
        guard state == .ready else { return }
        print("SMOKE ready after \(Int(Date().timeIntervalSince(began) * 1000)) ms")
        XCTAssertTrue(SiloDirectEngineLoader.hasAttemptedLoad)
        let enrolled = enrolledKeys.withLock { $0 }
        XCTAssertEqual(enrolled.count, 1)
        XCTAssertTrue(SiloDirectEligibility.isNodeKey(enrolled.first ?? ""))

        let gateway = try XCTUnwrap(connection.readyGateway(for: context))
        XCTAssertTrue(gateway.baseURL.hasPrefix("http://127.0.0.1:"))

        // The player's own URL builder, then a Range read as the managed
        // reader makes one.
        let headers = ["X-Profile-Id": "profile-smoke"]
        let built = await MainActor.run {
            PlayerViewModel.directStreamRequest(
                rawURL: "/api/v2/stream/media.bin", gateway: gateway, isLive: connection.isLive(gateway),
                headers: headers, accessToken: "smoke-bearer", nativeApiMajor: 2)
        }
        let request = try XCTUnwrap(built)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        func read(_ url: URL, range: String?, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
            var urlRequest = URLRequest(url: url, timeoutInterval: 20)
            for (field, value) in headers { urlRequest.setValue(value, forHTTPHeaderField: field) }
            if let range { urlRequest.setValue(range, forHTTPHeaderField: "Range") }
            let (data, response) = try await session.data(for: urlRequest)
            return (data, try XCTUnwrap(response as? HTTPURLResponse))
        }
        let (ranged, rangedResponse) = try await read(request.url, range: "bytes=1000-1999", headers: request.headers)
        XCTAssertEqual(rangedResponse.statusCode, 206)
        XCTAssertEqual(ranged.count, 1_000)
        let (tail, tailResponse) = try await read(request.url, range: "bytes=5000000-5000099", headers: request.headers)
        XCTAssertEqual(tailResponse.statusCode, 206)
        XCTAssertEqual(tail.count, 100)

        // A request that still carries the saved address's path loses it in
        // the gateway, and one without the secret is refused.
        if !smoke.basePath.isEmpty {
            let prefixed = try XCTUnwrap(URL(string: gateway.baseURL + smoke.basePath + "/api/v2/stream/media.bin"))
            let (again, againResponse) = try await read(prefixed, range: "bytes=0-9", headers: request.headers)
            XCTAssertEqual(againResponse.statusCode, 206)
            XCTAssertEqual(again.count, 10)
        }
        let port = try XCTUnwrap(URLComponents(string: gateway.baseURL)?.port)
        let bare = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/api/v2/stream/media.bin"))
        let (_, bareResponse) = try await read(bare, range: "bytes=0-9", headers: request.headers)
        XCTAssertEqual(bareResponse.statusCode, 403)

        // What diagnostics learned, with nothing secret in it.
        try await Task.sleep(for: .seconds(1.2))
        let section = try XCTUnwrap(diagnostics.snapshot())
        guard case .object(let engine)? = section["engine"] else { return XCTFail("No engine record") }
        XCTAssertEqual(engine["loaded"], .bool(true))
        XCTAssertEqual(engine["path"], .string("direct"))
        XCTAssertNotNil(engine["endpoint_class"])
        XCTAssertNotNil(engine["ready_ms"])
        let encoded = String(data: try JSONEncoder().encode(section), encoding: .utf8) ?? ""
        print("SMOKE diagnostics \(encoded)")
        let secret = gateway.baseURL.split(separator: "/").last.map(String.init) ?? "no-secret"
        for forbidden in [smoke.ticket, smoke.privateKey.base64EncodedString(), secret, smoke.apiNodeKey, smoke.tlsPin,
                          enrolled.first ?? "no-key", "127.0.0.1:\(port)"] {
            XCTAssertFalse(encoded.contains(forbidden), "\(forbidden) leaked into diagnostics")
        }

        // A failure closes the gateway at once: a reader gets a refused
        // connection rather than a hang, which is what lets the player's own
        // recovery take over.
        connection.noteDirectFailure(gateway, reason: .playbackFailed)
        let closing = Date()
        while Date().timeIntervalSince(closing) < 5 {
            if await connection.state != .ready { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(connection.isLive(gateway))
        XCTAssertNil(connection.readyGateway(for: context))
        let refusedAt = Date()
        do {
            _ = try await read(request.url, range: "bytes=0-9", headers: request.headers)
            XCTFail("The gateway should be closed")
        } catch {
            XCTAssertLessThan(Date().timeIntervalSince(refusedAt), 3, "a closed gateway must fail fast")
        }

        // After the pause the same process brings a new engine up, with a
        // new gateway, without loading the library again.
        try await Task.sleep(for: .seconds(0.7))
        await connection.intent()
        await connection.waitForStartForTesting()
        state = await connection.state
        XCTAssertEqual(state, .ready, "\(String(describing: diagnostics.snapshot()))")
        if state == .ready {
            let second = try XCTUnwrap(connection.readyGateway(for: context))
            XCTAssertNotEqual(second, gateway)
            let rebuilt = await MainActor.run {
                PlayerViewModel.directStreamRequest(
                    rawURL: "/api/v2/stream/media.bin", gateway: second, isLive: connection.isLive(second),
                    headers: headers, accessToken: "smoke-bearer", nativeApiMajor: 2)
            }
            let again = try XCTUnwrap(rebuilt)
            let (data, response) = try await read(again.url, range: "bytes=0-99", headers: again.headers)
            XCTAssertEqual(response.statusCode, 206)
            XCTAssertEqual(data.count, 100)
        }

        await connection.stop(reason: .signOut, withdraw: false)
        state = await connection.state
        XCTAssertEqual(state, .off)
        XCTAssertNil(connection.readyGateway(for: context))
    }

    /// A connection's surroundings with the real engine and a server that
    /// answers every request: the capability document given, and an
    /// enrollment whose ticket `ticket` chooses from how many were asked for
    /// before.
    private static func environment(
        smoke: Smoke, context: SiloDirectContext, capability: Data, timing: SiloDirectEnvironment.Timing,
        enrolledKeys: SiloDirectLocked<[String]>, ticket: @escaping @Sendable (_ earlier: Int) async -> String
    ) -> SiloDirectEnvironment {
        SiloDirectEnvironment(
            isSiloActive: { true },
            currentContext: { .success(context) },
            keyOwner: { _ in SiloDirectKeyOwner(owner: "smoke-owner", serverTag: "smoke-server", accountTag: "smoke-account") },
            accountTags: { _ in ["smoke-account"] },
            liveAccounts: { nil },
            keyIndex: SiloDirectKeyIndex.Store(read: { [:] }, write: { _ in }),
            capability: { _, _ in HTTPRawResponse(data: capability, statusCode: 200, headers: [:]) },
            enroll: { key, _ in
                let earlier = enrolledKeys.withLock { keys -> Int in
                    keys.append(key)
                    return keys.count - 1
                }
                let body = try JSONSerialization.data(withJSONObject: [
                    "ticket": await ticket(earlier),
                    "expires_at": ISO8601DateFormatter().string(from: Date().addingTimeInterval(3_600)),
                ])
                return HTTPRawResponse(data: body, statusCode: 200, headers: [:])
            },
            withdraw: { _ in HTTPRawResponse(data: Data(), statusCode: 204, headers: [:]) },
            engine: .bundled,
            keys: SiloDirectNodeKeyStore(
                key: { _ in (privateKey: smoke.privateKey, stored: true) },
                replace: { _ in nil },
                remove: { _ in true },
                has: { _ in true }),
            timing: timing
        )
    }

    private static func capabilityDocument(_ smoke: Smoke) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "state": "available", "allowed": true, "protocol_revision": "1",
            "coordination_url": smoke.coordinationURL, "tls_pin": smoke.tlsPin,
            "stun_servers": smoke.stunServers, "ack_decimation": true, "receive_window_mib": 64,
            "hosts": [["host_id": "api", "node_key": smoke.apiNodeKey, "state": "available"]],
        ] as [String: Any])
    }

    private func waitUntil(_ limit: TimeInterval, _ condition: () async -> Bool) async -> Bool {
        let began = Date()
        while Date().timeIntervalSince(began) < limit {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return await condition()
    }

    /// The engine's failures as the app meets them, against the real engine:
    /// a start whose ticket the server refuses, a ticket refused while
    /// running, a gateway closed underneath, and a server killed mid-stream.
    /// The last one leaves no server, so this test runs after the other.
    func testEngineRecoversFromRefusedTicketsAClosedGatewayAndFallsBackFromADeadServer() async throws {
        let smoke = try loadSmoke()
        let variables = ProcessInfo.processInfo.environment
        guard let controlPath = variables["VIVID_VDC_SMOKE_CONTROL"], !controlPath.isEmpty,
              let pidPath = variables["VIVID_VDC_SMOKE_PID"],
              let serverPID = Int32((try? String(contentsOfFile: pidPath, encoding: .utf8))?
                  .trimmingCharacters(in: .whitespacesAndNewlines) ?? "") else {
            throw XCTSkip("Set VIVID_VDC_SMOKE_CONTROL and VIVID_VDC_SMOKE_PID to drive the stand-in server.")
        }
        let control = try XCTUnwrap(FileHandle(forWritingAtPath: controlPath))
        defer { try? control.close() }
        let tell: @Sendable (String) -> Void = { command in control.write(Data((command + "\n").utf8)) }

        let name = "SiloDirectEngineSmokeTests." + UUID().uuidString
        let previousDefaults = SiloDirectFeature.defaults
        SiloDirectFeature.defaults = UserDefaults(suiteName: name)!
        #if DEBUG
        if let testCA = smoke.testCA { SiloDirectVDCFormat.debugExtraStartConfiguration = ["test_ca_pem": testCA] }
        #endif
        defer {
            SiloDirectFeature.defaults = previousDefaults
            UserDefaults().removePersistentDomain(forName: name)
            #if DEBUG
            SiloDirectVDCFormat.debugExtraStartConfiguration = [:]
            #endif
        }

        let route = "https://\(smoke.upstreamHost)\(smoke.basePath)"
        let context = SiloDirectContext(
            identity: RefreshAccountIdentity(serverId: "smoke", serverURL: route, credentialGenerationID: UUID()),
            profileId: "profile-smoke", route: route)
        let enrolledKeys = SiloDirectLocked<[String]>([])
        var timing = SiloDirectEnvironment.Timing()
        timing.cooldowns = [0.5, 0.5]
        timing.statusInterval = 0.5
        timing.restartDelay = 0.5
        let environment = Self.environment(
            smoke: smoke, context: context, capability: try Self.capabilityDocument(smoke), timing: timing,
            enrolledKeys: enrolledKeys,
            ticket: { earlier in
                // The first ticket is one the server never issued. Every
                // enrollment after the second is a renewal the app asked for
                // because the engine said its ticket was refused: the server
                // takes tickets again from then, as a real one would for a
                // ticket it has just issued.
                if earlier == 0 { return String(repeating: "0", count: 64) }
                if earlier >= 2 {
                    tell("reject off")
                    try? await Task.sleep(for: .milliseconds(300))
                }
                return smoke.ticket
            })
        let diagnostics = SiloDirectDiagnostics()
        let connection = SiloDirectConnection(environment: environment, diagnostics: diagnostics)
        // A test that fails part-way still stops the real engine, whose C
        // session outlives the Swift object.
        addTeardownBlock { await connection.stop(reason: .signOut, withdraw: false) }
        func record() -> String {
            diagnostics.snapshot().flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        func engineRecord() -> [String: DiagnosticsJSONValue] {
            guard case .object(let engine)? = diagnostics.snapshot()?["engine"] else { return [:] }
            return engine
        }
        // Something is playing throughout, as it would be.
        final class Player {}
        let player = Player()
        connection.playerOpened(ObjectIdentifier(player))
        defer { connection.playerClosed(ObjectIdentifier(player)) }

        // 1. A start the server refuses the ticket for: the engine's own
        // error says so, and the app enrolls again, once.
        await connection.intent()
        _ = await waitUntil(25) { await connection.state == .ready }
        let state = await connection.state
        XCTAssertEqual(state, .ready, record())
        guard state == .ready else { return }
        XCTAssertEqual(enrolledKeys.withLock { $0.count }, 2)
        XCTAssertEqual(engineRecord()["start_error_code"], .string("ticket_rejected"))
        XCTAssertEqual(engineRecord()["start_error_http_status"], .int(401))
        XCTAssertTrue(record().contains("start_failed ticket_rejected http=401"), "the failed start's own events")
        var failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
        let first = try XCTUnwrap(connection.readyGateway(for: context))
        print("SMOKE start-refused diagnostics \(record())")

        // 2. The server refuses the ticket of a running engine. The engine
        // reports it as an event, the app enrolls again and hands the new
        // ticket over, and the same engine gets its path back.
        var began = Date()
        tell("reject on")
        let renewed = await waitUntil(90) { enrolledKeys.withLock { $0.count } >= 3 }
        XCTAssertTrue(renewed, "no renewal after a refused ticket: \(record())")
        print("SMOKE ticket-rejected renewal after \(Int(Date().timeIntervalSince(began) * 1000)) ms")
        let recovered = await waitUntil(60) {
            guard let now = connection.readyGateway(for: context) else { return false }
            return now == first
        }
        XCTAssertTrue(recovered, "the path didn't come back after the new ticket: \(record())")
        XCTAssertTrue(record().contains("ticket_rejected"))
        failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0, "a refused ticket is not a failure of the path")
        print("SMOKE ticket-rejected recovered after \(Int(Date().timeIntervalSince(began) * 1000)) ms")
        print("SMOKE ticket-rejected diagnostics \(record())")
        guard recovered else { return }

        // 3. The gateway stops listening underneath the session (the test
        // build's own hook; the system can do this to a suspended app). The
        // app stops handing the gateway out and starts a new engine.
        let library = try XCTUnwrap(SiloDirectEngineLoader.binaryPath.flatMap { dlopen($0, RTLD_NOW | RTLD_LOCAL) })
        typealias CloseGateway = @convention(c) (Int64) -> Int32
        let closeGateway = unsafeBitCast(
            try XCTUnwrap(dlsym(library, "vdc_test_close_gateway"), "not a test build of the engine"), to: CloseGateway.self)
        began = Date()
        XCTAssertTrue((1...64).contains { closeGateway(Int64($0)) == 1 }, "no running session took the hook")
        let restarted = await waitUntil(30) {
            guard let now = connection.readyGateway(for: context) else { return false }
            return now != first
        }
        XCTAssertTrue(restarted, "no new engine after the gateway closed: \(record())")
        guard restarted else { return }
        print("SMOKE gateway-closed restarted after \(Int(Date().timeIntervalSince(began) * 1000)) ms")
        XCTAssertFalse(connection.isLive(first))
        XCTAssertTrue(record().contains("gateway_closed"))
        failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0, "one restart costs nothing")
        let second = try XCTUnwrap(connection.readyGateway(for: context))
        print("SMOKE gateway-closed diagnostics \(record())")

        // 4. The server dies while a stream is being read through the
        // gateway. The read is cut off, the engine reports the lost path, and
        // the bridge's own rule for a failure nothing classified leaves the
        // direct path and counts it.
        let built = await MainActor.run {
            PlayerViewModel.directStreamRequest(
                rawURL: "/api/v2/stream/paced.bin", gateway: second, isLive: connection.isLive(second),
                headers: ["X-Profile-Id": "profile-smoke"], accessToken: "smoke-bearer", nativeApiMajor: 2)
        }
        let request = try XCTUnwrap(built)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var urlRequest = URLRequest(url: request.url, timeoutInterval: 30)
        for (field, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: field) }
        let (bytes, response) = try await session.bytes(for: urlRequest)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        var received = 0
        var killedAt: Date?
        var cutOff = false
        do {
            for try await _ in bytes {
                received += 1
                if received == 200_000 {
                    if kill(serverPID, SIGKILL) == 0 {
                        killedAt = Date()
                    } else {
                        XCTFail("couldn't kill the stand-in server")
                    }
                }
            }
        } catch {
            cutOff = true
        }
        // The stand-in must have been killed by this test, or the timing
        // below proves nothing.
        guard let killedAt else {
            return XCTFail("the stream ended after \(received) bytes before the stand-in server was killed")
        }
        let cutAfter = Date().timeIntervalSince(killedAt)
        XCTAssertTrue(cutOff, "the stream ended cleanly after \(received) bytes")
        XCTAssertLessThan(cutAfter, 10, "a dead server must cut the stream off promptly")
        print("SMOKE server-killed stream cut off \(Int(cutAfter * 1000)) ms after the kill, \(received) bytes in")

        let evidence = await connection.pathEvidence(for: second)
        XCTAssertTrue(evidence == .pathDown || evidence == .transportFailed, "\(evidence)")
        let classification = "playback_failed"
        let failureClass = PlaybackSessionBridge.directFailureClass(classification: classification, message: "")
        XCTAssertEqual(failureClass, .unknown)
        let decision = PlaybackSessionBridge.directReplanDecision(
            currentPlanIsDirect: true, operation: PlaybackProtocolV3.ReplanOperation.failureRecovery,
            classification: classification, gatewayIsUsable: connection.canContinue(on: second),
            failureClass: failureClass, evidence: evidence, unprovenFailures: 0)
        XCTAssertEqual(decision, .leave(countsAgainstPath: true))
        XCTAssertNil(PlaybackSessionBridge.requestedMediaTransport(direct: decision.asksForDirect),
                     "the replan goes out with no media_transport")
        // Let a status poll read the engine's events before the engine stops.
        try await Task.sleep(for: .seconds(1.2))
        diagnostics.playbackStarted(requested: true, plan: PlaybackProtocolV3.MediaTransport.direct)
        let reason = PlaybackSessionBridge.directFailureReason(classification: classification)
        diagnostics.playbackLeftDirect(reason: reason, classification: classification)
        connection.noteDirectFailure(second, reason: reason)
        let paused = await waitUntil(5) {
            if case .coolingDown = await connection.state { return true }
            return false
        }
        XCTAssertTrue(paused, record())
        XCTAssertNil(connection.readyGateway(for: context))
        XCTAssertFalse(connection.isLive(second))
        failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 1)
        let last = record()
        XCTAssertTrue(last.contains("path_lost"), last)
        print("SMOKE server-killed evidence \(evidence) diagnostics \(last)")

        // Nothing secret in any of it.
        for forbidden in [smoke.ticket, smoke.privateKey.base64EncodedString(), smoke.apiNodeKey, smoke.tlsPin, "127.0.0.1",
                          first.baseURL.split(separator: "/").last.map(String.init) ?? "no-secret",
                          second.baseURL.split(separator: "/").last.map(String.init) ?? "no-secret"] {
            XCTAssertFalse(last.contains(forbidden), "\(forbidden) leaked into diagnostics")
        }
        await connection.stop(reason: .signOut, withdraw: false)
    }
}
