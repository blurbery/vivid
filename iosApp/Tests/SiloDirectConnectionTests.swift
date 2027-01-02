import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The direct connection's state machine, driven with a fake server, a fake
/// engine and a clock the test moves by hand.
final class SiloDirectConnectionTests: XCTestCase {
    private var defaultsName = ""
    private var previousDefaults: UserDefaults = .standard
    private var harness: Harness!

    override func setUp() {
        super.setUp()
        defaultsName = "SiloDirectConnectionTests." + UUID().uuidString
        previousDefaults = SiloDirectFeature.defaults
        SiloDirectFeature.defaults = UserDefaults(suiteName: defaultsName)!
        harness = Harness()
    }

    override func tearDown() {
        harness = nil
        SiloDirectFeature.defaults = previousDefaults
        UserDefaults().removePersistentDomain(forName: defaultsName)
        super.tearDown()
    }

    // MARK: - Nothing happens unless it may

    func testSwitchOffSendsNothingAndLoadsNothing() async {
        SiloDirectFeature.defaults.set(false, forKey: SiloDirectFeature.defaultsKey)
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.intent()

        let state = await connection.state
        XCTAssertEqual(state, .ineligible(.rowOff))
        // Not even the capability read.
        XCTAssertEqual(harness.server.capabilityCalls, 0)
        XCTAssertEqual(harness.server.enrollKeys, [])
        XCTAssertEqual(harness.server.withdrawCalls, 0)
        XCTAssertEqual(harness.engine.loads, 0)
        XCTAssertNil(connection.readyGateway(for: harness.context))
        XCTAssertFalse(connection.hasReadyGateway)
    }

    func testAnotherProviderSendsNothingAndLeavesNoRecord() async {
        harness.isSilo = false
        let connection = harness.makeConnection()
        await connection.intent()

        let state = await connection.state
        XCTAssertEqual(state, .off)
        XCTAssertEqual(harness.server.capabilityCalls, 0)
        XCTAssertEqual(harness.engine.loads, 0)
        XCTAssertNil(harness.diagnostics.snapshot(), "an Emby or Jellyfin account leaves no direct-connection record")
    }

    func testAddressesThatCannotUseDirectNeverAskTheServer() async {
        let cases: [(String, SiloDirectReason)] = [
            ("http://silo.example.com", .httpAddress),
            ("https://192.168.1.20:8443", .localRoute),
            ("https://silo.local", .localRoute),
            ("https://silo.tailnet-1234.ts.net", .overlayAddress),
            ("https://100.64.10.4", .overlayAddress),
        ]
        for (route, reason) in cases {
            let harness = Harness()
            harness.context = harness.makeContext(route: route)
            let connection = harness.makeConnection()
            await connection.intent()
            let state = await connection.state
            XCTAssertEqual(state, .ineligible(reason), route)
            XCTAssertEqual(harness.server.capabilityCalls, 0, route)
            XCTAssertEqual(harness.engine.loads, 0, route)
            XCTAssertNil(connection.readyGateway(for: harness.context), route)
        }
    }

    func testBuildWithoutTheEngineNeverAsksTheServer() async {
        harness.engine.isAvailable = false
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.intent()

        let state = await connection.state
        XCTAssertEqual(state, .ineligible(.noEngine))
        XCTAssertEqual(harness.server.capabilityCalls, 0)
        XCTAssertEqual(harness.server.enrollKeys, [])
        XCTAssertEqual(harness.engine.loads, 0)
    }

    /// T5. A build without the engine keeps no record at all, whatever
    /// happens: no line in the trail, no change written to the exit marker,
    /// and no section in a report, so a report from it says nothing about
    /// direct connections for any account.
    func testBuildWithoutTheEngineKeepsNoRecord() async {
        harness.engine.isAvailable = false
        let connection = harness.makeConnection()
        let player = ObjectIdentifier(self)
        await connection.intent()
        await connection.openPlayerOnSilo(player)
        await settle()
        connection.sceneEnteredBackground()
        await settle()
        connection.sceneBecameActive()
        connection.playerClosed(player)
        await settle()
        // The switch can't be reached in such a build, but a stored "off"
        // or a reset still tells the connection.
        SiloDirectFeature.defaults.set(false, forKey: SiloDirectFeature.defaultsKey)
        connection.featureChanged()
        await settle()
        await connection.intent()
        harness.diagnostics.playbackStarted(requested: false, plan: "regular")
        await connection.stop(reason: .signOut, withdraw: false)

        XCTAssertNil(harness.diagnostics.snapshot())
        XCTAssertEqual(harness.diagnostics.transitionCountForTesting, 0)
        XCTAssertNil(AppHealthMonitor.playbackFailureDetails(
            reason: "network", playMethod: nil, positionMs: nil, provider: .silo,
            directConnection: harness.diagnostics)["direct_connection"])
        XCTAssertEqual(harness.server.capabilityCalls, 0)
        XCTAssertEqual(harness.server.withdrawCalls, 0)
    }

    func testSignedOutOrProfilelessDoesNothing() async {
        for reason in [SiloDirectReason.signedOut, .noProfile] {
            let harness = Harness()
            harness.contextFailure = reason
            let connection = harness.makeConnection()
            await connection.intent()
            let state = await connection.state
            XCTAssertEqual(state, .ineligible(reason))
            XCTAssertEqual(harness.server.capabilityCalls, 0)
            XCTAssertEqual(harness.engine.loads, 0)
        }
    }

    /// A server that doesn't offer direct connections gets one capability
    /// read, and then nothing: no enrollment and no engine.
    func testServerThatDoesNotOfferDirectNeverLoadsTheEngine() async {
        let cases: [(HTTPRawResponse?, SiloDirectReason)] = [
            (Harness.reply(200, Harness.capabilityJSON(["state": "disabled", "hosts": [[String: Any]]()])), .serverDisabled),
            (Harness.reply(200, Harness.capabilityJSON(["state": "not_configured"])), .notConfigured),
            (Harness.reply(200, Harness.capabilityJSON(["state": "brand_new_state"])), .unknownState),
            (Harness.reply(200, Harness.capabilityJSON(["allowed": false])), .notAllowed),
            (Harness.reply(200, Harness.capabilityJSON(["hosts": [["host_id": "api", "node_key": Harness.apiNodeKey, "state": "draining"]]])), .hostUnavailable),
            (Harness.reply(200, Harness.capabilityJSON(["protocol_revision": "2"])), .unknownRevision),
            (Harness.reply(200, "not json"), .invalidCapability),
            (Harness.reply(404), .serverUnsupported),
            (Harness.reply(403), .notAllowed),
            (nil, .v1Server),
        ]
        for (reply, reason) in cases {
            let harness = Harness()
            harness.server.capabilityReplies = [reply]
            let connection = harness.makeConnection()
            await connection.intent()
            await connection.waitForStartForTesting()

            let state = await connection.state
            XCTAssertEqual(state, .ineligible(reason), "\(reason)")
            XCTAssertEqual(harness.server.capabilityCalls, 1, "\(reason)")
            XCTAssertEqual(harness.server.enrollKeys, [], "\(reason)")
            XCTAssertEqual(harness.engine.loads, 0, "\(reason)")
            XCTAssertEqual(harness.engine.sessions.count, 0, "\(reason)")
            XCTAssertNil(connection.readyGateway(for: harness.context))

            // The answer is trusted for a while rather than asked for on
            // every detail page, then asked for again.
            await connection.intent()
            await connection.waitForStartForTesting()
            XCTAssertEqual(harness.server.capabilityCalls, 1, "\(reason)")
            harness.clock.advance(by: 1_900)
            await connection.intent()
            await connection.waitForStartForTesting()
            XCTAssertEqual(harness.server.capabilityCalls, 2, "\(reason)")
        }
    }

    func testEngineThatDoesNotSpeakTheRevisionIsNotStarted() async {
        harness.engine.revisions = ["0"]
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        let state = await connection.state
        XCTAssertEqual(state, .ineligible(.unknownRevision))
        XCTAssertEqual(harness.server.enrollKeys, [])
        XCTAssertEqual(harness.engine.sessions.count, 0)
    }

    // MARK: - Bring-up

    func testEligibleServerBecomesReadyForExactlyItsAccountProfileAndAddress() async throws {
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()

        let state = await connection.state
        XCTAssertEqual(state, .ready)
        XCTAssertEqual(harness.engine.loads, 1)
        XCTAssertEqual(harness.server.capabilityCalls, 1)
        XCTAssertEqual(harness.server.enrollKeys, [harness.engine.publicKey(of: harness.keys.current("owner-a"))])
        XCTAssertEqual(harness.server.enrollContexts, [harness.context])

        let config = try XCTUnwrap(harness.engine.configs.first)
        XCTAssertEqual(config.ticket, "ticket-1")
        XCTAssertEqual(config.privateKey, harness.keys.current("owner-a"))
        XCTAssertEqual(config.plan.coordinationURL, "https://silo.example.com/base/api/v2/direct-connections")
        XCTAssertEqual(config.plan.upstreamHost, "silo.example.com")
        XCTAssertEqual(config.plan.basePath, "/base")
        XCTAssertEqual(config.plan.receiveWindowMiB, SiloDirectEligibility.receiveWindowCapMiB)

        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        XCTAssertEqual(gateway.baseURL, harness.engine.sessions.first?.baseURL)
        XCTAssertTrue(gateway.baseURL.hasPrefix("http://127.0.0.1:40001/"))
        XCTAssertTrue(connection.isLive(gateway))
        XCTAssertTrue(connection.canContinue(on: gateway))
        XCTAssertTrue(connection.hasReadyGateway)

        // Another profile, another sign-in of the same account, another
        // address: none of them is handed this gateway.
        XCTAssertNil(connection.readyGateway(for: harness.makeContext(profile: "profile-b")))
        XCTAssertNil(connection.readyGateway(for: harness.makeContext(route: "https://other.example.com")))
        XCTAssertNil(connection.readyGateway(for: harness.makeContext(generation: UUID())))
        XCTAssertNil(connection.readyGateway(for: harness.makeContext(server: "server-b")))

        // The switch is read on every call.
        SiloDirectFeature.defaults.set(false, forKey: SiloDirectFeature.defaultsKey)
        XCTAssertNil(connection.readyGateway(for: harness.context))
        XCTAssertFalse(connection.isLive(gateway))
        XCTAssertFalse(connection.canContinue(on: gateway))
        SiloDirectFeature.defaults.removeObject(forKey: SiloDirectFeature.defaultsKey)

        // A second intent starts nothing more.
        await connection.intent()
        await connection.waitForStartForTesting()
        XCTAssertEqual(harness.engine.sessions.count, 1)
        XCTAssertEqual(harness.server.enrollKeys.count, 1)

        guard case .object(let engine)? = harness.diagnostics.snapshot()?["engine"] else { return XCTFail("No engine record") }
        XCTAssertEqual(engine["state"], .string("ready"))
        XCTAssertEqual(harness.diagnostics.snapshot()?["state"], .string("ready"))
    }

    /// Play pressed while the engine is still coming up gets no gateway and
    /// no wait: the start goes out as a regular one.
    func testPlaybackNeverWaitsForAnEngineThatIsNotReadyYet() async throws {
        harness.engine.holdsReady = true
        let connection = harness.makeConnection()
        await connection.intent()
        guard await eventually(5, { self.harness.engine.sessions.first?.isWaitingForReady == true }) else { return }

        let began = Date()
        XCTAssertNil(connection.readyGateway(for: harness.context))
        XCTAssertFalse(connection.hasReadyGateway)
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.05)
        var state = await connection.state
        XCTAssertEqual(state, .starting)

        // A second intent while starting doesn't start a second engine.
        await connection.intent()
        XCTAssertEqual(harness.engine.sessions.count, 1)

        harness.engine.sessions.first?.releaseReady(true)
        await connection.waitForStartForTesting()
        state = await connection.state
        XCTAssertEqual(state, .ready)
        XCTAssertNotNil(connection.readyGateway(for: harness.context))
    }

    func testCapabilityIsReadConditionallyAndHonoursRetryAfter() async {
        harness.server.capabilityReplies = [
            Harness.reply(503, headers: ["Retry-After": "5"]),
            Harness.reply(200, Harness.capabilityJSON(), headers: ["ETag": "\"v1\""]),
        ]
        let connection = harness.makeConnection()
        await connection.intent()
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
        XCTAssertEqual(harness.server.capabilityCalls, 1)
        harness.clock.advance(by: 5)
        await connection.waitForStartForTesting()
        var state = await connection.state
        XCTAssertEqual(state, .ready)
        XCTAssertEqual(harness.server.capabilityCalls, 2)
        XCTAssertEqual(harness.server.capabilityETags, [nil, nil])

        // The next read sends the validator, and an unchanged document is
        // used from memory.
        await connection.stop(reason: .idle, withdraw: false)
        harness.server.capabilityReplies = [Harness.reply(304)]
        await connection.intent()
        await connection.waitForStartForTesting()
        state = await connection.state
        XCTAssertEqual(state, .ready)
        XCTAssertEqual(harness.server.capabilityETags.last ?? nil, "\"v1\"")
    }

    func testEngineStartFailureAndAPathThatNeverComesUpPause() async {
        harness.engine.startError = SiloDirectEngineError(code: "invalid_config", message: "tls_pin must be a digest", number: 1)
        var connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        var state = await connection.state
        XCTAssertEqual(state, .coolingDown(until: harness.clock.now.addingTimeInterval(60), reason: .engineFailed))
        XCTAssertNil(connection.readyGateway(for: harness.context))
        guard case .object(let engine)? = harness.diagnostics.snapshot()?["engine"] else { return XCTFail("No engine record") }
        XCTAssertEqual(engine["start_error_code"], .string("invalid_config"))

        harness = Harness()
        harness.engine.readyAnswer = false
        connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        state = await connection.state
        XCTAssertEqual(state, .coolingDown(until: harness.clock.now.addingTimeInterval(60), reason: .notReady))
        XCTAssertEqual(harness.engine.sessions.first?.isStopped, true, "an engine that never got a path is stopped")
        XCTAssertNil(connection.readyGateway(for: harness.context))
    }

    // MARK: - Enrollment

    func testNodeKeyConflictMakesOneNewKeyAndEnrollsAgain() async {
        harness.server.enrollReplies = [
            Harness.problem(409, "direct_node_key_conflict"),
            harness.enrolled("ticket-after-conflict"),
        ]
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()

        let state = await connection.state
        XCTAssertEqual(state, .ready)
        XCTAssertEqual(harness.keys.replacements, 1)
        XCTAssertEqual(harness.server.enrollKeys.count, 2)
        XCTAssertNotEqual(harness.server.enrollKeys[0], harness.server.enrollKeys[1])
        XCTAssertEqual(harness.engine.configs.first?.ticket, "ticket-after-conflict")
        XCTAssertEqual(harness.engine.configs.first?.privateKey, harness.keys.current("owner-a"))
    }

    func testASecondConflictIsAFailureNotALoop() async {
        harness.server.enrollReplies = [Harness.problem(409, "direct_node_key_conflict")]
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()

        let state = await connection.state
        XCTAssertEqual(state, .ineligible(.nodeKeyConflict))
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(harness.keys.replacements, 1)
        XCTAssertEqual(harness.server.enrollKeys.count, 2)
        XCTAssertEqual(harness.engine.sessions.count, 0)
    }

    /// A3. The limit clears by itself when a lease lapses, so Vivid asks
    /// again after ten minutes rather than staying off until relaunch, and
    /// the wait holds for that account on that server only.
    func testDeviceLimitWaitsTenMinutesForItsOwnAccountOnly() async {
        harness.server.enrollReplies = [Harness.problem(409, "direct_device_limit")]
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()

        var state = await connection.state
        XCTAssertEqual(state, .ineligible(.deviceLimit))
        XCTAssertEqual(harness.engine.sessions.count, 0)
        var failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0, "the limit says nothing about the path")
        guard case .object(let enrollment)? = harness.diagnostics.snapshot()?["enrollment"] else { return XCTFail("No record") }
        XCTAssertEqual(enrollment["last_status"], .int(409))
        XCTAssertEqual(enrollment["last_error_code"], .string("direct_device_limit"))
        XCTAssertEqual(harness.diagnostics.snapshot()?["reason"], .string("device_limit"))

        // Not asked again while a lease could still hold the slot.
        harness.clock.advance(by: 590)
        await connection.intent()
        await connection.waitForStartForTesting()
        XCTAssertEqual(harness.server.enrollKeys.count, 1)
        XCTAssertEqual(harness.server.capabilityCalls, 1)

        // Another account on the device isn't held back by it.
        let first = harness.context
        harness.context = harness.makeContext(profile: "profile-b", generation: UUID())
        harness.server.enrollReplies = [harness.enrolled("ticket-b", lease: 600, from: 590)]
        await connection.intent()
        await connection.waitForStartForTesting()
        state = await connection.state
        XCTAssertEqual(state, .ready)
        XCTAssertNotNil(connection.readyGateway(for: harness.context))
        await connection.stop(reason: .identityChanged, withdraw: false)

        // Ten minutes on, the first account is asked again and gets in.
        harness.context = first
        harness.clock.advance(by: 20)
        harness.server.enrollReplies = [harness.enrolled("ticket-a", lease: 600, from: 610)]
        await connection.intent()
        await connection.waitForStartForTesting()
        state = await connection.state
        XCTAssertEqual(state, .ready)
        failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
    }

    func testOtherEnrollmentAnswers() async {
        let cases: [(HTTPRawResponse?, SiloDirectConnection.State)] = [
            (Harness.problem(409, "capability_disabled"), .ineligible(.serverDisabled)),
            (Harness.problem(403, "permission_denied"), .ineligible(.notAllowed)),
            (Harness.reply(405), .ineligible(.serverUnsupported)),
            // None of these is the path's fault, so none counts against it.
            // A 404 here is the profile deleted while the request ran.
            (Harness.reply(404), .ineligible(.enrollFailed)),
            (Harness.problem(401, "session_expired"), .ineligible(.sessionExpired)),
            (Harness.problem(422, "validation_failed"), .ineligible(.enrollRefused)),
            (Harness.reply(200, "{}"), .ineligible(.enrollFailed)),
        ]
        for (reply, expected) in cases {
            let harness = Harness()
            harness.server.enrollReplies = [reply]
            let connection = harness.makeConnection()
            await connection.intent()
            await connection.waitForStartForTesting()
            let state = await connection.state
            XCTAssertEqual(state, expected, "\(expected)")
            XCTAssertEqual(harness.engine.sessions.count, 0, "\(expected)")
            XCTAssertEqual(harness.server.enrollKeys.count, 1, "\(expected)")
            let failures = await connection.failureCountForTesting
            XCTAssertEqual(failures, 0, "\(expected)")
        }
    }

    func testEnrollmentHonoursRetryAfter() async {
        harness.server.enrollReplies = [
            Harness.problem(503, "dependency_unavailable", headers: ["Retry-After": "5"]),
            harness.enrolled("ticket-after-wait"),
        ]
        let connection = harness.makeConnection()
        await connection.intent()
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
        XCTAssertEqual(harness.server.enrollKeys.count, 1, "no second attempt before the server's wait is over")
        var state = await connection.state
        XCTAssertEqual(state, .starting)

        harness.clock.advance(by: 5)
        await connection.waitForStartForTesting()
        state = await connection.state
        XCTAssertEqual(state, .ready)
        XCTAssertEqual(harness.server.enrollKeys.count, 2)
        XCTAssertEqual(harness.engine.configs.first?.ticket, "ticket-after-wait")
    }

    // MARK: - Renewal

    func testRenewsAtHalfTheLeaseAndHandsTheTicketToTheEngine() async {
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        // A ten-minute lease renews after five.
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(300) }) else { return }

        harness.server.enrollReplies = [harness.enrolled("ticket-2", lease: 600, from: 300)]
        harness.clock.advance(by: 299)
        XCTAssertEqual(harness.server.enrollKeys.count, 1)
        harness.clock.advance(by: 1)
        guard await eventually(5, { self.harness.engine.sessions.first?.tickets == ["ticket-2"] }) else { return }
        XCTAssertEqual(harness.server.enrollKeys.count, 2)
        XCTAssertEqual(harness.server.enrollKeys[0], harness.server.enrollKeys[1], "a renewal keeps its node key")
        XCTAssertEqual(harness.server.enrollContexts, [harness.context, harness.context])
        let state = await connection.state
        XCTAssertEqual(state, .ready)
        // And it is scheduled again from the new lease.
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(300) }) else { return }
    }

    /// A renewal whose lease is already over by this device's clock is taken,
    /// recorded, and renewed again in two minutes rather than at once.
    func testARenewalWithALeaseAlreadyOverIsTakenAndRetriedInTwoMinutes() async {
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(300) }) else { return }

        // Over at the moment it is answered: five minutes in, a lease that
        // ended then.
        harness.server.enrollReplies = [harness.enrolled("ticket-2", lease: 300)]
        harness.clock.advance(by: 300)
        guard await eventually(5, { self.harness.engine.sessions.first?.tickets == ["ticket-2"] }) else { return }
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(120) }) else { return }
        XCTAssertEqual(harness.server.enrollKeys.count, 2, "no request at once")
        let state = await connection.state
        XCTAssertEqual(state, .ready)
        guard case .object(let enrollment)? = harness.diagnostics.snapshot()?["enrollment"] else { return XCTFail("No record") }
        XCTAssertEqual(enrollment["state"], .string("enrolled"))
        XCTAssertEqual(enrollment["last_error_code"], .string("lease_already_over"))

        harness.server.enrollReplies = [harness.enrolled("ticket-3", lease: 600, from: 420)]
        harness.clock.advance(by: 120)
        guard await eventually(5, { self.harness.engine.sessions.first?.tickets == ["ticket-2", "ticket-3"] }) else { return }
        XCTAssertEqual(harness.server.enrollKeys.count, 3)
    }

    func testRenewalWaitsOutA503AndGivesUpWhenTheLeaseLapses() async {
        let connection = harness.makeConnection()
        // Something is playing, so the idle limit doesn't end this first.
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { await connection.state == .ready }) else { return }
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(300) }) else { return }

        harness.server.enrollReplies = [
            Harness.problem(503, "dependency_unavailable", headers: ["Retry-After": "20"]),
            harness.enrolled("ticket-2", lease: 600, from: 320),
        ]
        harness.clock.advance(by: 300)
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(20) }) else { return }
        XCTAssertEqual(harness.server.enrollKeys.count, 2)
        harness.clock.advance(by: 20)
        guard await eventually(5, { self.harness.engine.sessions.first?.tickets == ["ticket-2"] }) else { return }
        var state = await connection.state
        XCTAssertEqual(state, .ready)

        // From here the server never answers again: retries stop when the
        // lease would have ended, and the engine with them.
        harness.server.enrollError = URLError(.timedOut)
        for _ in 0..<120 {
            harness.clock.advance(by: 10)
            try? await Task.sleep(for: .milliseconds(25))
            if await connection.state != .ready { break }
        }
        // A server that can't be reached is not a path failure: the engine
        // stops and is tried again later, with nothing counted.
        state = await connection.state
        XCTAssertEqual(state, .ineligible(.leaseExpired))
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(harness.engine.sessions.first?.isStopped, true)
        XCTAssertNil(connection.readyGateway(for: harness.context))
    }

    /// The engine reports its ticket was refused (another session of the
    /// account enrolled this device, or the enrollment was withdrawn): Vivid
    /// enrolls again at once.
    func testRefusedTicketEnrollsAgainOncePerRejection() async {
        let connection = harness.makeConnection()
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { await connection.state == .ready }) else { return }
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }

        // Registration and netmap both report it, within the same read:
        // that is one rejection, and one new enrollment.
        let session = harness.engine.sessions[0]
        session.emit("ticket_rejected", code: 24, error: "ticket_rejected", httpStatus: 401, op: "registration")
        session.emit("ticket_rejected", code: 24, error: "ticket_rejected", httpStatus: 401, op: "netmap")
        // The path goes with the ticket, and the engine's last error stays
        // what it is from here on.
        session.reportedStatus = SiloDirectEngineStatus(
            ready: false, path: "none",
            error: SiloDirectEngineErrorInfo(code: 31, name: "path_not_ready", message: "no direct path after 3s"))
        harness.server.enrollReplies = [harness.enrolled("ticket-re-enrolled", lease: 600, from: 5)]
        harness.clock.advance(by: 5)
        guard await eventually(5, { session.tickets == ["ticket-re-enrolled"] }) else { return }
        XCTAssertEqual(harness.server.enrollKeys.count, 2)
        XCTAssertEqual(harness.server.enrollKeys[0], harness.server.enrollKeys[1])
        XCTAssertNil(connection.readyGateway(for: harness.context), "not handed out while the path is gone")

        // The same events are never read twice, and the sticky last error
        // starts nothing: later reads enroll no more.
        for _ in 0..<3 {
            guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
            harness.clock.advance(by: 5)
            await settle()
        }
        XCTAssertEqual(harness.server.enrollKeys.count, 2)

        // The path comes back with the new ticket.
        session.reportedStatus = SiloDirectEngineStatus(path: "direct")
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
        harness.clock.advance(by: 5)
        guard await eventually(5, { connection.readyGateway(for: self.harness.context) != nil }) else { return }
        var state = await connection.state
        XCTAssertEqual(state, .ready)
        XCTAssertEqual(harness.engine.sessions.count, 1, "no restart was needed")

        // A new rejection later is a new event, and is acted on.
        harness.server.enrollReplies = [harness.enrolled("ticket-third", lease: 600, from: 60)]
        session.emit("ticket_rejected", code: 24, error: "ticket_rejected", httpStatus: 403, op: "signal")
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
        harness.clock.advance(by: 10)
        guard await eventually(5, { session.tickets == ["ticket-re-enrolled", "ticket-third"] }) else { return }
        state = await connection.state
        XCTAssertEqual(state, .ready)
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
    }

    /// A start the server refuses the ticket for enrolls again and starts
    /// again, once. A second refusal waits, without counting.
    func testAStartRefusedForItsTicketEnrollsAgainOnce() async {
        let rejected = SiloDirectEngineError(code: "ticket_rejected", message: "registration: HTTP 401", number: 24, httpStatus: 401)
        harness.engine.startErrors = [rejected]
        harness.server.enrollReplies = [harness.enrolled("ticket-1"), harness.enrolled("ticket-2")]
        var connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        var state = await connection.state
        XCTAssertEqual(state, .ready)
        XCTAssertEqual(harness.server.enrollKeys.count, 2)
        XCTAssertEqual(harness.engine.configs.map(\.ticket), ["ticket-1", "ticket-2"])
        guard case .object(let engine)? = harness.diagnostics.snapshot()?["engine"] else { return XCTFail("No engine record") }
        XCTAssertEqual(engine["start_error_code"], .string("ticket_rejected"))
        XCTAssertEqual(engine["start_error_http_status"], .int(401))

        harness = Harness()
        // A 403 with another code is a refused ticket all the same.
        harness.engine.startErrors = [
            rejected, SiloDirectEngineError(code: "coordination_status", message: "", number: 22, httpStatus: 403),
        ]
        connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        state = await connection.state
        XCTAssertEqual(state, .ineligible(.ticketRejected))
        XCTAssertEqual(harness.server.enrollKeys.count, 2)
        XCTAssertEqual(harness.engine.sessions.count, 0)
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
    }

    /// The gateway stopped listening (the system can take a suspended app's
    /// sockets): nothing is handed it again and the engine starts afresh.
    /// The first time costs nothing; a second soon after counts.
    func testAClosedGatewayRestartsTheEngine() async throws {
        let connection = harness.makeConnection()
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { await connection.state == .ready }) else { return }
        let first = try XCTUnwrap(connection.readyGateway(for: harness.context))
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }

        harness.engine.sessions[0].reportedStatus = SiloDirectEngineStatus(
            state: "gateway_closed", ready: false, path: "none", gatewayListening: false,
            error: SiloDirectEngineErrorInfo(code: 12, name: "gateway_closed"))
        harness.clock.advance(by: 5)
        guard await eventually(5, { self.harness.engine.sessions[0].isStopped }) else { return }
        // The session stops before the connection publishes why.
        guard await eventually(5, { await connection.state == .ineligible(.gatewayClosed) }) else { return }
        XCTAssertNil(connection.readyGateway(for: harness.context))
        XCTAssertFalse(connection.isLive(first))
        var state = await connection.state
        XCTAssertEqual(state, .ineligible(.gatewayClosed))
        var failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)

        // Started again after a short wait, by itself, since something plays.
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
        harness.clock.advance(by: 5)
        guard await eventually(5, { await connection.state == .ready }) else { return }
        XCTAssertEqual(harness.engine.sessions.count, 2)
        let second = try XCTUnwrap(connection.readyGateway(for: harness.context))
        XCTAssertNotEqual(second, first)

        // It closes again within minutes: the restart didn't help.
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
        harness.engine.sessions[1].emit("gateway_closed", code: 12, error: "gateway_closed")
        harness.clock.advance(by: 5)
        guard await eventually(5, { self.harness.engine.sessions[1].isStopped }) else { return }
        guard await eventually(5, { await connection.state == .coolingDown(until: self.harness.clock.now.addingTimeInterval(60), reason: .gatewayClosed) }) else { return }
        state = await connection.state
        XCTAssertEqual(state, .coolingDown(until: harness.clock.now.addingTimeInterval(60), reason: .gatewayClosed))
        failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 1)
    }

    func testAnEngineWithAnAPIVividCannotReadIsNeverStarted() async {
        harness.engine.vdc = "2.0.0"
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        let state = await connection.state
        XCTAssertEqual(state, .disabledForRun(.engineAPIMismatch))
        XCTAssertEqual(harness.server.enrollKeys, [])
        XCTAssertEqual(harness.engine.sessions.count, 0)
        guard case .object(let engine)? = harness.diagnostics.snapshot()?["engine"] else { return XCTFail("No engine record") }
        XCTAssertEqual(engine["load_error_code"], .string("engine_api_mismatch"))
        XCTAssertEqual(engine["load_error"], .string("engine version 2.0.0"))
    }

    /// A renewal can't cross an account switch: for another account, profile
    /// or address the request is never sent and the engine stops.
    func testRenewalIsPinnedToTheAccountItStartedFor() async {
        let changes: [(String, (Harness) -> SiloDirectContext)] = [
            ("another sign-in", { $0.makeContext(generation: UUID()) }),
            ("another profile", { $0.makeContext(profile: "profile-b") }),
            ("another address", { $0.makeContext(route: "https://other.example.com") }),
        ]
        for (name, change) in changes {
            let harness = Harness()
            let connection = harness.makeConnection()
            await connection.intent()
            await connection.waitForStartForTesting()
            guard await eventually(5, { harness.clock.pendingSleeps.contains(300) }) else { return }
            let original = harness.context

            harness.context = change(harness)
            harness.clock.advance(by: 300)
            guard await eventually(5, { harness.engine.sessions.first?.isStopped == true }) else { return }
            guard await eventually(5, { await connection.state == .off }) else { return }
            XCTAssertEqual(harness.server.enrollContexts, [original], name)
            XCTAssertEqual(harness.server.enrollKeys.count, 1, name)
            XCTAssertNil(connection.readyGateway(for: original), name)
            XCTAssertNil(connection.readyGateway(for: harness.context), name)
            let state = await connection.state
            XCTAssertEqual(state, .off, name)
        }
    }

    /// The same guard where the request is signed: the client refuses it.
    func testRenewalRefusedByTheClientStopsTheEngine() async {
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(300) }) else { return }

        harness.server.enrollError = HTTPError.requestIdentityChanged
        harness.clock.advance(by: 300)
        guard await eventually(5, { self.harness.engine.sessions.first?.isStopped == true }) else { return }
        guard await eventually(5, { await connection.state == .off }) else { return }
        let state = await connection.state
        XCTAssertEqual(state, .off)
        XCTAssertEqual(harness.engine.sessions.first?.tickets, [])
    }

    func testAnIdentityTransitionStopsAnEngineStartedForSomeoneElse() async {
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        let original = harness.context

        // A transition that changes nothing leaves the engine alone.
        connection.identityTransitionEnded()
        await settle()
        XCTAssertNotNil(connection.readyGateway(for: original))

        harness.context = harness.makeContext(profile: "profile-b")
        connection.identityTransitionEnded()
        guard await eventually(5, { self.harness.engine.sessions.first?.isStopped == true }) else { return }
        XCTAssertNil(connection.readyGateway(for: original))
        XCTAssertEqual(harness.server.withdrawCalls, 0)
    }

    /// Intents that arrive while an identity change's stop is held: once it
    /// finishes, exactly one engine runs for the new identity, and it is the
    /// one the connection hands out.
    func testCompetingIntentsDuringAnIdentityChangeStopLeaveOneEngine() async throws {
        // Only the first engine's stop is held.
        harness.engine.holdsStop = true
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        let first = harness.engine.sessions[0]
        harness.engine.holdsStop = false
        harness.context = harness.makeContext(profile: "profile-b")

        let stopping = Task { await connection.intent() }
        guard await eventually(5, { first.isStopRequested }) else {
            first.releaseStop()
            return
        }
        let competing = (0..<3).map { _ in Task { await connection.intent() } }
        await settle()
        first.releaseStop()
        await stopping.value
        for task in competing { await task.value }
        await connection.waitForStartForTesting()
        guard await eventually(5, { first.isStopped }) else { return }
        await settle()

        XCTAssertEqual(harness.engine.sessions.count, 2, "one new engine for the new identity")
        let running = harness.engine.sessions.filter { !$0.isStopRequested }
        XCTAssertEqual(running.count, 1)
        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        XCTAssertTrue(connection.isLive(gateway))
        XCTAssertNil(connection.readyGateway(for: harness.makeContext(profile: "profile-a")))
    }

    // MARK: - Failures

    func testPathFailuresPauseLongerEachTimeButNeverUntilRelaunch() async throws {
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        var gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))

        // First failure: the engine stops and nothing asks for a minute.
        XCTAssertEqual(harness.index.all, ["owner-a": .init(serverTag: "server-tag-a", accountTag: "account-tag-a")])
        connection.noteDirectFailure(gateway, reason: .playbackFailed)
        guard await eventually(5, { self.harness.engine.sessions[0].isStopped }) else { return }
        guard await eventually(5, { await connection.state == .coolingDown(until: self.harness.clock.now.addingTimeInterval(60), reason: .playbackFailed) }) else { return }
        var state = await connection.state
        XCTAssertEqual(state, .coolingDown(until: harness.clock.now.addingTimeInterval(60), reason: .playbackFailed))
        XCTAssertNil(connection.readyGateway(for: harness.context))
        XCTAssertFalse(connection.isLive(gateway))
        harness.clock.advance(by: 59)
        await connection.intent()
        await connection.waitForStartForTesting()
        XCTAssertEqual(harness.engine.sessions.count, 1)

        harness.clock.advance(by: 1)
        await connection.intent()
        await connection.waitForStartForTesting()
        XCTAssertEqual(harness.engine.sessions.count, 2)
        let second = try XCTUnwrap(connection.readyGateway(for: harness.context))
        XCTAssertNotEqual(second.generation, gateway.generation, "every engine start has its own gateway")
        // A failure reported for the old gateway is ignored.
        connection.noteDirectFailure(gateway, reason: .playbackFailed)
        await settle()
        state = await connection.state
        XCTAssertEqual(state, .ready)
        gateway = second

        // Second failure: ten minutes.
        connection.noteDirectFailure(gateway, reason: .stalled)
        guard await eventually(5, { self.harness.engine.sessions[1].isStopped }) else { return }
        guard await eventually(5, { await connection.state == .coolingDown(until: self.harness.clock.now.addingTimeInterval(600), reason: .stalled) }) else { return }
        state = await connection.state
        XCTAssertEqual(state, .coolingDown(until: harness.clock.now.addingTimeInterval(600), reason: .stalled))
        harness.clock.advance(by: 600)
        await connection.intent()
        await connection.waitForStartForTesting()
        gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))

        // Third and later: an hour each, never "until relaunch".
        for round in 3...5 {
            connection.noteDirectFailure(gateway, reason: .startStalled)
            guard await eventually(5, { self.harness.engine.sessions[round - 1].isStopped }) else { return }
            guard await eventually(5, { await connection.state == .coolingDown(until: self.harness.clock.now.addingTimeInterval(3_600), reason: .startStalled) }) else { return }
            state = await connection.state
            XCTAssertEqual(state, .coolingDown(until: harness.clock.now.addingTimeInterval(3_600), reason: .startStalled))
            harness.clock.advance(by: 3_599)
            await connection.intent()
            await connection.waitForStartForTesting()
            XCTAssertEqual(harness.engine.sessions.count, round)
            harness.clock.advance(by: 1)
            await connection.intent()
            await connection.waitForStartForTesting()
            XCTAssertEqual(harness.engine.sessions.count, round + 1)
            gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        }
        XCTAssertEqual(harness.server.withdrawCalls, 0, "a failure never withdraws; the lease lapses")
    }

    /// With no further failure for half an hour after a pause, the count
    /// starts again: the next failure pauses for a minute, not an hour.
    func testFailuresFadeWithTime() async throws {
        let connection = harness.makeConnection()
        for pause in [60.0, 600.0] {
            await connection.intent()
            await connection.waitForStartForTesting()
            let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
            connection.noteDirectFailure(gateway, reason: .pathLost)
            guard await eventually(5, { await connection.state != .ready }) else { return }
            harness.clock.advance(by: pause)
        }
        var failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 2)

        // Not yet faded just after the pause: the next one is the third.
        harness.clock.advance(by: 1_799)
        await connection.intent()
        await connection.waitForStartForTesting()
        failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 2)
        await connection.stop(reason: .background, withdraw: false)

        harness.clock.advance(by: 1)
        await connection.intent()
        await connection.waitForStartForTesting()
        failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        connection.noteDirectFailure(gateway, reason: .pathLost)
        guard await eventually(5, { await connection.state != .ready }) else { return }
        let state = await connection.state
        XCTAssertEqual(state, .coolingDown(until: harness.clock.now.addingTimeInterval(60), reason: .pathLost))
    }

    /// A direct plan that keeps playing for a few minutes clears the count.
    /// Reaching a first frame alone doesn't: a path that starts and dies
    /// every time must still add up.
    func testADirectPlanThatKeepsPlayingClearsEarlierFailures() async throws {
        let connection = harness.makeConnection()
        let player = ObjectIdentifier(self)
        await connection.openPlayerOnSilo(player)
        guard await eventually(5, { await connection.state == .ready }) else { return }
        var gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))

        // First frame, then dead within seconds, twice: one, then two.
        for expected in [60.0, 600.0] {
            connection.noteDirectSuccess(gateway)
            await settle()
            harness.clock.advance(by: 20)
            await settle()
            connection.noteDirectFailure(gateway, reason: .playbackFailed)
            guard await eventually(5, { await connection.state != .ready }) else { return }
            let state = await connection.state
            guard case .coolingDown(let until, _) = state else { return XCTFail("Expected a pause, got \(state)") }
            XCTAssertEqual(until.timeIntervalSince(harness.clock.now), expected, accuracy: 0.5)
            harness.clock.advance(by: expected)
            await connection.intent()
            await connection.waitForStartForTesting()
            gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        }
        var failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 2)

        // This one plays on. Three minutes later the count is clear.
        harness.server.enrollReplies = [harness.enrolled("ticket-long", lease: 86_400, from: 0)]
        connection.noteDirectSuccess(gateway)
        await settle()
        harness.clock.advance(by: 179)
        await settle()
        failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 2)
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
        harness.clock.advance(by: 6)
        guard await eventually(5, { await connection.failureCountForTesting == 0 }) else { return }
        failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
    }

    func testAPathThatStaysGoneIsGivenUpOn() async throws {
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        let session = harness.engine.sessions[0]
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }

        // The path drops: no new title is handed the gateway, but a moment's
        // loss doesn't stop the engine.
        session.reportedStatus = SiloDirectEngineStatus(path: "relayed")
        harness.clock.advance(by: 5)
        guard await eventually(5, { connection.readyGateway(for: self.harness.context) == nil }) else { return }
        XCTAssertTrue(connection.isLive(gateway))
        XCTAssertFalse(connection.canContinue(on: gateway))
        XCTAssertFalse(session.isStopped)

        // It comes back. The engine withdrew its "ready" when the path
        // dropped and gives it back only when asked again.
        session.reportedStatus = SiloDirectEngineStatus(ready: false, path: "direct")
        session.statusOnceConfirmed = SiloDirectEngineStatus(path: "direct")
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
        harness.clock.advance(by: 5)
        guard await eventually(5, { connection.readyGateway(for: self.harness.context) != nil }) else { return }

        // And goes for good.
        session.reportedStatus = SiloDirectEngineStatus(path: "none")
        for _ in 0..<20 where !session.isStopped {
            guard await eventually(0.5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
            harness.clock.advance(by: 5)
            await settle()
        }
        // The engine is stopped and started afresh after a short wait. That
        // costs nothing the first time.
        XCTAssertTrue(session.isStopped)
        guard await eventually(5, { await connection.state == .ineligible(.pathLost) }) else { return }
        var state = await connection.state
        XCTAssertEqual(state, .ineligible(.pathLost))
        var failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
        harness.clock.advance(by: 5)
        await connection.intent()
        await connection.waitForStartForTesting()
        XCTAssertEqual(harness.engine.sessions.count, 2)

        // The new engine loses its path too: now it is the path.
        let second = harness.engine.sessions[1]
        second.reportedStatus = SiloDirectEngineStatus(path: "none")
        for _ in 0..<20 where !second.isStopped {
            guard await eventually(0.5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
            harness.clock.advance(by: 5)
            await settle()
        }
        XCTAssertTrue(second.isStopped)
        state = await connection.state
        guard case .coolingDown(_, let reason) = state else { return XCTFail("Expected a pause, got \(state)") }
        XCTAssertEqual(reason, .pathLost)
        failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 1)
    }

    // MARK: - Stopping

    /// Signing out ends the login session, and Silo then withdraws that
    /// session's enrollments itself. So sign-out stops the engine and
    /// removes the keys without a request of its own, and never waits.
    func testSignOutStopsAndRemovesKeysWithoutARequestOfItsOwn() async throws {
        // Never enrolled: signing out does nothing at all.
        var connection = harness.makeConnection()
        await connection.stop(reason: .signOut, withdraw: false)
        XCTAssertEqual(harness.server.withdrawCalls, 0)
        XCTAssertEqual(harness.server.capabilityCalls, 0)
        XCTAssertEqual(harness.engine.loads, 0)
        XCTAssertNil(harness.diagnostics.snapshot())

        // Any other reason to stop keeps the key for the next start.
        harness = Harness()
        connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        await connection.stop(reason: .background, withdraw: false)
        XCTAssertEqual(harness.keys.current("owner-a").count, 32)

        harness = Harness()
        connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))

        XCTAssertEqual(harness.keys.current("owner-a").count, 32)
        await connection.stop(reason: .signOut, withdraw: false)
        XCTAssertEqual(harness.keys.current("owner-a"), Data(), "signing out removes the account's node key")
        XCTAssertEqual(harness.server.withdrawCalls, 0, "the logout ends the session, which withdraws it")
        XCTAssertEqual(harness.clock.pendingSleeps, [], "nothing is waited for")
        XCTAssertEqual(harness.engine.sessions.first?.isStopped, true)
        XCTAssertNil(connection.readyGateway(for: harness.context))
        XCTAssertFalse(connection.isLive(gateway))
        let state = await connection.state
        XCTAssertEqual(state, .off)

        // The enrollment is the ended session's, so turning the switch off
        // afterwards has nothing left to withdraw.
        SiloDirectFeature.defaults.set(false, forKey: SiloDirectFeature.defaultsKey)
        connection.featureChanged()
        await settle()
        XCTAssertEqual(harness.server.withdrawCalls, 0)
    }

    /// N7. After a switch of account the enrollment this process remembers
    /// is the old account's. A withdrawal is then sent for the account in
    /// use, when it has a key, and never for the old one.
    func testWithdrawalFollowsTheAccountInUse() async throws {
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        await connection.stop(reason: .identityChanged, withdraw: false)

        let second = harness.makeContext(profile: "profile-b", generation: UUID())
        harness.context = second
        harness.keyOwner = SiloDirectKeyOwner(owner: "owner-b", serverTag: "server-tag-a", accountTag: "account-tag-b")
        harness.accountTags = ["account-tag-b"]
        // No key for the second account: it never enrolled, so nothing goes.
        await connection.stop(reason: .rowOff, withdraw: true)
        XCTAssertEqual(harness.server.withdrawCalls, 0)

        // With a key from an earlier run, its own withdrawal goes.
        harness.keys.seed("owner-b")
        await connection.stop(reason: .rowOff, withdraw: true)
        XCTAssertEqual(harness.server.withdrawContexts, [second])
    }

    func testTurningTheSwitchOffStopsTheEngineAndWithdraws() async {
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()

        SiloDirectFeature.defaults.set(false, forKey: SiloDirectFeature.defaultsKey)
        connection.featureChanged()
        guard await eventually(5, { self.harness.server.withdrawCalls == 1 }) else { return }
        guard await eventually(5, { await connection.state == .ineligible(.rowOff) }) else { return }
        XCTAssertEqual(harness.engine.sessions.first?.isStopped, true)
        XCTAssertNil(connection.readyGateway(for: harness.context))
        XCTAssertEqual(harness.diagnostics.snapshot()?["row"], .string("off"))
        XCTAssertEqual(harness.diagnostics.snapshot()?["reason"], .string("row_off"))

        // While it stays off, intent does nothing at all.
        let calls = harness.server.capabilityCalls
        await connection.intent()
        await connection.waitForStartForTesting()
        XCTAssertEqual(harness.server.capabilityCalls, calls)
        XCTAssertEqual(harness.engine.sessions.count, 1)

        // Back on, the next intent brings it up again.
        SiloDirectFeature.defaults.removeObject(forKey: SiloDirectFeature.defaultsKey)
        connection.featureChanged()
        await settle()
        await connection.intent()
        await connection.waitForStartForTesting()
        let state = await connection.state
        XCTAssertEqual(state, .ready)
        XCTAssertEqual(harness.engine.sessions.count, 2)
    }

    func testBackgroundStopsTheEngineUnlessSomethingIsPlaying() async {
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()

        // Something is playing (background audio or picture in picture).
        let player = ObjectIdentifier(self)
        await connection.openPlayerOnSilo(player)
        await settle()
        connection.sceneEnteredBackground()
        await settle()
        var state = await connection.state
        XCTAssertEqual(state, .ready)
        XCTAssertEqual(harness.engine.sessions.first?.isStopped, false)

        // Playback ends while still in the background.
        connection.playerClosed(player)
        guard await eventually(5, { self.harness.engine.sessions.first?.isStopped == true }) else { return }
        guard await eventually(5, { await connection.state == .off }) else { return }
        state = await connection.state
        XCTAssertEqual(state, .off)
        XCTAssertEqual(harness.server.withdrawCalls, 0, "the lease lapses by itself")

        // Back in front with nothing playing: up on the next intent, down
        // again on the way to the background.
        connection.sceneBecameActive()
        await settle()
        await connection.intent()
        await connection.waitForStartForTesting()
        XCTAssertEqual(harness.engine.sessions.count, 2)
        connection.sceneEnteredBackground()
        guard await eventually(5, { self.harness.engine.sessions[1].isStopped }) else { return }
    }

    /// A2. The scene becomes active after Control Centre, Notification
    /// Centre, the app switcher and system alerts too. None of those took
    /// the app away, so none touches the engine or asks the server anything.
    func testBecomingActiveWithoutABackgroundTouchesNothing() async throws {
        let connection = harness.makeConnection()
        let player = ObjectIdentifier(self)
        await connection.openPlayerOnSilo(player)
        guard await eventually(5, { await connection.state == .ready }) else { return }
        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        let calls = harness.server.capabilityCalls

        for _ in 0..<5 {
            connection.sceneBecameActive()
            await settle()
        }
        let session = harness.engine.sessions[0]
        XCTAssertEqual(session.networkChanges, 0, "no rebind: it would drop the path under a playing title")
        XCTAssertEqual(harness.server.capabilityCalls, calls)
        XCTAssertEqual(harness.server.enrollKeys.count, 1)
        XCTAssertEqual(connection.readyGateway(for: harness.context), gateway)
        XCTAssertTrue(connection.canContinue(on: gateway))
    }

    /// A2. Back from a real background in which playback carried on (audio,
    /// picture in picture): the path is still direct, so there is no rebind.
    /// The capability is read again, as the contract asks.
    func testReturningFromABackgroundThatKeptPlayingDoesNotRebind() async throws {
        let connection = harness.makeConnection()
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { await connection.state == .ready }) else { return }
        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        let calls = harness.server.capabilityCalls
        harness.server.capabilityReplies = [Harness.reply(304)]

        connection.sceneEnteredBackground()
        await settle()
        connection.sceneBecameActive()
        guard await eventually(5, { self.harness.server.capabilityCalls == calls + 1 }) else { return }
        await settle()
        XCTAssertEqual(harness.engine.sessions[0].networkChanges, 0)
        XCTAssertEqual(harness.server.enrollKeys.count, 1)
        XCTAssertTrue(connection.canContinue(on: gateway))
        let state = await connection.state
        XCTAssertEqual(state, .ready)
    }

    /// A2. Back from a background the process slept through, with a paused
    /// player holding the engine: the status is read first, a lapsed lease
    /// is renewed before anything else, then the sockets are rebound, then
    /// the capability is read.
    func testReturningFromSuspensionRenewsALapsedLeaseThenRebinds() async throws {
        let connection = harness.makeConnection()
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { await connection.state == .ready }) else { return }
        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        let session = harness.engine.sessions[0]
        let calls = harness.server.capabilityCalls
        harness.server.capabilityReplies = [Harness.reply(304)]
        connection.sceneEnteredBackground()
        await settle()

        // Suspended for longer than the lease: no timer ran meanwhile.
        harness.clock.jump(by: 900)
        harness.server.enrollReplies = [harness.enrolled("ticket-after-sleep", lease: 600, from: 900)]
        session.order = []
        connection.sceneBecameActive()
        guard await eventually(5, { self.harness.server.capabilityCalls == calls + 1 }) else { return }
        XCTAssertEqual(session.tickets, ["ticket-after-sleep"])
        XCTAssertEqual(session.networkChanges, 1)
        XCTAssertEqual(Array(session.order.prefix(4)), ["status", "events", "ticket", "network_changed"],
                       "status first, then the lease, then the rebind")
        XCTAssertTrue(connection.isLive(gateway), "the engine was kept")
        XCTAssertFalse(connection.canContinue(on: gateway), "not asked for again until the path is confirmed")
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)

        // The next poll confirms the path and the gateway is handed out again.
        session.reportedStatus = SiloDirectEngineStatus(ready: false, path: "direct")
        session.statusOnceConfirmed = SiloDirectEngineStatus(path: "direct")
        harness.clock.advance(by: 1)
        guard await eventually(5, { connection.readyGateway(for: self.harness.context) != nil }) else { return }
        XCTAssertNotNil(connection.readyGateway(for: harness.context))
    }

    /// A2. A gateway the system closed while the app was away is replaced
    /// as soon as the app is back, not at the next poll.
    func testReturningToAClosedGatewayRestartsAtOnce() async throws {
        let connection = harness.makeConnection()
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { await connection.state == .ready }) else { return }
        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        let session = harness.engine.sessions[0]
        connection.sceneEnteredBackground()
        await settle()

        harness.clock.jump(by: 120)
        session.reportedStatus = SiloDirectEngineStatus(
            state: "gateway_closed", ready: false, path: "none", gatewayListening: false,
            error: SiloDirectEngineErrorInfo(code: 12, name: "gateway_closed"))
        connection.sceneBecameActive()
        guard await eventually(5, { session.isStopped }) else { return }
        guard await eventually(5, { await connection.state == .ineligible(.gatewayClosed) }) else { return }
        XCTAssertFalse(connection.isLive(gateway))
        XCTAssertEqual(session.networkChanges, 0)
        let state = await connection.state
        XCTAssertEqual(state, .ineligible(.gatewayClosed))
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
    }

    /// S1. A suspended process runs its overdue timers as it resumes,
    /// before the scene becomes active. The renewal loop's is one of them,
    /// so its request is already out when the return finds the lease
    /// lapsed. The return joins that request. Cancelling it would look like
    /// a server that couldn't be reached for the whole lease, and stop the
    /// engine.
    func testAnOverdueRenewalAndTheReturnShareOneRequest() async throws {
        let connection = harness.makeConnection()
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { await connection.state == .ready }) else { return }
        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        let session = harness.engine.sessions[0]
        harness.server.capabilityReplies = [Harness.reply(304)]
        connection.sceneEnteredBackground()
        await settle()

        // Suspended for longer than the lease. Every timer is overdue and
        // runs: the renewal asks at once, and the server is slow to answer.
        harness.server.enrollGate.isHolding = true
        harness.server.enrollReplies = [harness.enrolled("ticket-after-sleep", lease: 600, from: 900)]
        session.order = []
        harness.clock.advance(by: 900)
        guard await eventually(5, { self.harness.server.enrollGate.waiting == 1 }) else { return }
        connection.sceneBecameActive()
        await settle()
        XCTAssertFalse(session.isStopped, "the engine was stopped as if the lease had run out")
        XCTAssertEqual(harness.server.enrollGate.waiting, 1, "a second request was sent")
        XCTAssertFalse(connection.canContinue(on: gateway), "not asked for again until the lease is renewed")

        harness.server.enrollGate.release()
        guard await eventually(5, { session.networkChanges == 1 }) else { return }
        XCTAssertEqual(session.tickets, ["ticket-after-sleep"])
        XCTAssertEqual(harness.server.enrollKeys.count, 2)
        let order = session.order
        XCTAssertLessThan(try XCTUnwrap(order.firstIndex(of: "ticket")), try XCTUnwrap(order.firstIndex(of: "network_changed")),
                          "the lease before the rebind")
        XCTAssertFalse(session.isStopped)
        XCTAssertTrue(connection.isLive(gateway))
        var state = await connection.state
        XCTAssertEqual(state, .ready)
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)

        // The renewal loop carries on from the new lease: half of it later
        // it renews again, once.
        harness.server.enrollReplies = [harness.enrolled("ticket-next", lease: 600, from: 1_200)]
        session.reportedStatus = SiloDirectEngineStatus(ready: false, path: "direct")
        session.statusOnceConfirmed = SiloDirectEngineStatus(path: "direct")
        await run(300)
        guard await eventually(5, { session.tickets.count == 2 }) else { return }
        XCTAssertEqual(session.tickets, ["ticket-after-sleep", "ticket-next"])
        XCTAssertNotNil(connection.readyGateway(for: harness.context))
        state = await connection.state
        XCTAssertEqual(state, .ready)
    }

    /// S2. The status poll's timer is overdue after a suspension too, and
    /// runs before the scene becomes active. The engine hasn't had time to
    /// notice that its path died, so that read still says "direct". It
    /// isn't believed, the gateway is withheld, and the return rebinds.
    func testAPollThatRunsBeforeTheReturnStillLeadsToARebind() async throws {
        let connection = harness.makeConnection()
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { await connection.state == .ready }) else { return }
        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        let session = harness.engine.sessions[0]
        harness.server.capabilityReplies = [Harness.reply(304)]
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
        connection.sceneEnteredBackground()
        await settle()

        // Two minutes suspended. The overdue poll runs first and reads a
        // status that still says "direct".
        let polls = session.order.filter { $0 == "status" }.count
        harness.clock.advance(by: 120)
        guard await eventually(5, { session.order.filter { $0 == "status" }.count > polls }) else { return }
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
        XCTAssertNil(connection.readyGateway(for: harness.context), "a status read moments after resuming was believed")
        XCTAssertFalse(connection.canContinue(on: gateway))
        XCTAssertEqual(session.networkChanges, 0)

        connection.sceneBecameActive()
        guard await eventually(5, { session.networkChanges == 1 }) else { return }
        XCTAssertNil(connection.readyGateway(for: harness.context), "handed out while the engine was rebinding")
        XCTAssertTrue(connection.isLive(gateway))
        XCTAssertEqual(harness.server.enrollKeys.count, 1, "the lease had not lapsed")

        // The path is confirmed again and the gateway is handed out.
        session.reportedStatus = SiloDirectEngineStatus(ready: false, path: "direct")
        session.statusOnceConfirmed = SiloDirectEngineStatus(path: "direct")
        await run(5)
        XCTAssertEqual(connection.readyGateway(for: harness.context), gateway)
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
    }

    /// S2. Woken in the background without ever being brought forward, the
    /// engine keeps running and its path survives: a later read says so,
    /// the gateway is handed out again, and a return much later rebinds
    /// nothing.
    func testAPathThatSurvivedASuspensionIsNotReboundLater() async throws {
        let connection = harness.makeConnection()
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { await connection.state == .ready }) else { return }
        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        let session = harness.engine.sessions[0]
        harness.server.capabilityReplies = [Harness.reply(304)]
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
        connection.sceneEnteredBackground()
        await settle()
        harness.clock.advance(by: 120)
        guard await eventually(5, { connection.readyGateway(for: self.harness.context) == nil }) else { return }

        await run(10)
        XCTAssertEqual(connection.readyGateway(for: harness.context), gateway)
        connection.sceneBecameActive()
        await settle()
        XCTAssertEqual(session.networkChanges, 0)
        XCTAssertTrue(connection.canContinue(on: gateway))
    }

    /// S2. A capability read that hangs while the app plays in the
    /// background (picture in picture, audio) is a slow server, not a
    /// suspension: the process ran throughout, so the return leaves a
    /// working path alone.
    func testASlowRequestInTheBackgroundIsNotASuspension() async throws {
        let connection = harness.makeConnection()
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { await connection.state == .ready }) else { return }
        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        let session = harness.engine.sessions[0]
        harness.server.capabilityReplies = [Harness.reply(304)]
        connection.sceneEnteredBackground()
        await settle()

        // A minute in, the poll asks the server again and gets no answer
        // for twenty seconds.
        harness.server.capabilityGate.isHolding = true
        await run(60)
        guard await eventually(5, { self.harness.server.capabilityGate.waiting == 1 }) else { return }
        harness.clock.advance(by: 20)
        await settle()

        // Back while it still hangs, and again after it has answered.
        connection.sceneBecameActive()
        await settle()
        XCTAssertEqual(session.networkChanges, 0, "a slow read was taken for a suspension")
        XCTAssertTrue(connection.canContinue(on: gateway))
        harness.server.capabilityGate.release()
        await settle()
        connection.sceneEnteredBackground()
        await settle()
        connection.sceneBecameActive()
        await settle()
        XCTAssertEqual(session.networkChanges, 0)
        XCTAssertTrue(connection.canContinue(on: gateway))
        XCTAssertEqual(connection.readyGateway(for: harness.context), gateway)
        let state = await connection.state
        XCTAssertEqual(state, .ready)
    }

    /// S2. Leaving and coming back while the engine still waits for its
    /// first path touches nothing: a rebind would throw away the probes the
    /// start is waiting on, and could end in a failure counted against a
    /// path that was fine.
    func testReturningDuringASlowStartLeavesTheProbesAlone() async throws {
        harness.engine.holdsReady = true
        let connection = harness.makeConnection()
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { self.harness.engine.sessions.first?.isWaitingForReady == true }) else { return }
        let session = harness.engine.sessions[0]
        let calls = harness.server.capabilityCalls
        connection.sceneEnteredBackground()
        await settle()
        harness.clock.jump(by: 17)
        session.order = []
        connection.sceneBecameActive()
        await settle()
        XCTAssertEqual(session.networkChanges, 0, "rebound in the middle of the first probe")
        XCTAssertEqual(session.order, [])
        XCTAssertEqual(harness.server.capabilityCalls, calls)

        session.releaseReady(true)
        guard await eventually(5, { await connection.state == .ready }) else { return }
        XCTAssertNotNil(connection.readyGateway(for: harness.context))
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
    }

    /// S2. A start whose wait for the path ran out while the process was
    /// suspended says nothing about the path: the engine stops, nothing is
    /// counted, and the next intent starts again.
    func testAStartTheProcessSleptThroughIsNotCounted() async throws {
        harness.engine.holdsReady = true
        let connection = harness.makeConnection()
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { self.harness.engine.sessions.first?.isWaitingForReady == true }) else { return }
        let session = harness.engine.sessions[0]
        connection.sceneEnteredBackground()
        await settle()

        harness.clock.jump(by: 300)
        session.reportedStatus = SiloDirectEngineStatus(
            ready: false, path: "none", error: SiloDirectEngineErrorInfo(code: 30, name: "ready_timeout"),
            counters: ["coordination.signal.opens": 1])
        session.releaseReady(false)
        guard await eventually(5, { session.isStopped }) else { return }
        guard await eventually(5, { await connection.state == .ineligible(.startInterrupted) }) else { return }
        var state = await connection.state
        XCTAssertEqual(state, .ineligible(.startInterrupted))
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0, "a suspension was counted against the path")

        harness.engine.holdsReady = false
        connection.sceneBecameActive()
        harness.clock.advance(by: 5)
        await connection.intent()
        await connection.waitForStartForTesting()
        state = await connection.state
        XCTAssertEqual(state, .ready)
    }

    /// T1. A refused ticket among the events the return reads is answered
    /// there and then, not dropped until the engine reports the next one.
    func testARefusedTicketReadOnTheWayBackIsAnswered() async throws {
        let connection = harness.makeConnection()
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { await connection.state == .ready }) else { return }
        let session = harness.engine.sessions[0]
        harness.server.capabilityReplies = [Harness.reply(304)]
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
        connection.sceneEnteredBackground()
        await settle()

        session.emit("ticket_rejected", code: 24, error: "ticket_rejected", httpStatus: 401, op: "netmap")
        harness.server.enrollReplies = [harness.enrolled("ticket-on-return", lease: 600)]
        connection.sceneBecameActive()
        guard await eventually(5, { session.tickets == ["ticket-on-return"] }) else { return }
        XCTAssertEqual(harness.server.enrollKeys.count, 2)

        // The poll reads nothing it hasn't seen, and enrolls no more.
        await run(15)
        XCTAssertEqual(harness.server.enrollKeys.count, 2)
        XCTAssertEqual(engineEvents(harness).filter { $0.contains("ticket_rejected") }.count, 1)
        XCTAssertFalse(session.isStopped)
    }

    /// T1. The poll and the return can read the engine at the same moment
    /// and get the same events. Each event is recorded once and acted on
    /// once.
    func testEventsReadTwiceAtOnceAreRecordedOnce() async throws {
        let connection = harness.makeConnection()
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { await connection.state == .ready }) else { return }
        let session = harness.engine.sessions[0]
        harness.server.capabilityReplies = [Harness.reply(304)]
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
        connection.sceneEnteredBackground()
        await settle()

        session.emit("path_change")
        session.emit("ticket_rejected", code: 24, error: "ticket_rejected", httpStatus: 401, op: "netmap")
        harness.server.enrollReplies = [harness.enrolled("ticket-once", lease: 600)]
        session.holdsEvents = true
        harness.clock.advance(by: 5)
        guard await eventually(5, { session.waitingEventReaders == 1 }) else { session.releaseEvents(); return }
        connection.sceneBecameActive()
        guard await eventually(5, { session.waitingEventReaders == 2 }) else { session.releaseEvents(); return }
        session.releaseEvents()
        guard await eventually(5, { session.tickets == ["ticket-once"] }) else { return }
        await run(10)

        let lines = engineEvents(harness)
        XCTAssertEqual(lines.filter { $0.hasPrefix("#1 ") }.count, 1, "\(lines)")
        XCTAssertEqual(lines.filter { $0.hasPrefix("#2 ") }.count, 1, "\(lines)")
        XCTAssertEqual(session.tickets, ["ticket-once"])
        XCTAssertEqual(harness.server.enrollKeys.count, 2)
    }

    /// T2. The scene's changes and an intent each start a task, and the
    /// tasks can run in any order. Where the app is changes at once, in the
    /// order the calls were made, so the first intent after a return warms
    /// the engine even when it runs before the return's own task, and a
    /// late "entered background" can't undo a return.
    func testTheFirstIntentAfterAReturnWarmsTheEngine() async throws {
        // An earlier "no" that the return is to end.
        harness.server.capabilityReplies = [Harness.reply(200, Harness.capabilityJSON(["state": "disabled", "hosts": [[String: Any]]()]))]
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        XCTAssertEqual(harness.server.capabilityCalls, 1)
        connection.sceneEnteredBackground()
        await settle()

        // The intent arrives before the return's task has run: only the
        // part of the return that happens at once has.
        harness.server.capabilityReplies = [Harness.reply(200, Harness.capabilityJSON())]
        connection.noteSceneActive()
        await connection.intent()
        await connection.waitForStartForTesting()
        var state = await connection.state
        XCTAssertEqual(state, .ready)

        // Away and back in one breath, then an intent, several times over:
        // whatever order the three tasks run in, the engine comes up and
        // stays up.
        for round in 1...8 {
            await connection.stop(reason: .idle, withdraw: false)
            connection.sceneEnteredBackground()
            connection.sceneBecameActive()
            connection.noteIntentForTesting()
            guard await eventually(5, { self.harness.engine.sessions.count == round + 1 }) else { return }
            guard await eventually(5, { await connection.state == .ready }) else { return }
            await settle()
            state = await connection.state
            XCTAssertEqual(state, .ready, "round \(round)")
            XCTAssertEqual(harness.engine.sessions.last?.isStopped, false, "round \(round)")
        }
    }

    /// N5. A restart that was waiting when the app left with nothing
    /// playing starts nothing in the background.
    func testNothingStartsInTheBackgroundWithNoPlayer() async {
        let connection = harness.makeConnection()
        connection.sceneEnteredBackground()
        await settle()
        await connection.ensureStarted()
        await connection.waitForStartForTesting()
        XCTAssertEqual(harness.server.capabilityCalls, 0)
        XCTAssertEqual(harness.engine.sessions.count, 0)

        connection.sceneBecameActive()
        await settle()
        await connection.intent()
        await connection.waitForStartForTesting()
        let state = await connection.state
        XCTAssertEqual(state, .ready)
    }

    // MARK: - What the engine said, kept

    /// A1. Stopping an engine discards its events, so they are read once
    /// more first: a failure mid-title reaches diagnostics with the events
    /// and counts that say why, not a status up to five seconds old.
    func testTheEnginesLastEventsAreReadBeforeItIsStopped() async throws {
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        let session = harness.engine.sessions[0]

        // The path dies and the player notices before the next poll.
        session.emit("gateway_421", code: 32, error: "path_lost", httpStatus: 421, op: "gateway")
        session.emit("gateway_stream_aborted", code: 40, error: "upstream_transport", op: "get")
        session.reportedStatus = SiloDirectEngineStatus(
            ready: false, path: "none", error: SiloDirectEngineErrorInfo(code: 32, name: "path_lost"),
            counters: ["gateway.gateway_421": 1, "gateway.streams_aborted": 1])
        connection.noteDirectFailure(gateway, reason: .playbackFailed)
        guard await eventually(5, { session.isStopped }) else { return }
        await settle()
        XCTAssertEqual(Array(session.order.suffix(3)), ["status", "events", "stop"])

        let section = try XCTUnwrap(harness.diagnostics.snapshot())
        guard case .array(let events)? = section["engine_events"], case .object(let engine)? = section["engine"],
              case .object(let counters)? = engine["counters"], case .object(let error)? = engine["last_error"] else {
            return XCTFail("No events or status on the record")
        }
        let lines = events.compactMap { value -> String? in
            if case .string(let line) = value { return line }
            return nil
        }
        XCTAssertTrue(lines.contains { $0.contains("gateway_421") && $0.contains("path_lost") }, "\(lines)")
        XCTAssertTrue(lines.contains { $0.contains("gateway_stream_aborted") }, "\(lines)")
        XCTAssertEqual(counters["gateway.streams_aborted"], .int(1))
        XCTAssertEqual(error["name"], .string("path_lost"))
        XCTAssertEqual(engine["state"], .string("stopped"))

        // Read once: a stop that follows a poll doesn't write them twice.
        harness = Harness()
        let second = harness.makeConnection()
        await second.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { await second.state == .ready }) else { return }
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
        harness.engine.sessions[0].emit("path_change")
        harness.clock.advance(by: 5)
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
        await second.stop(reason: .idle, withdraw: false)
        guard case .array(let again)? = harness.diagnostics.snapshot()?["engine_events"] else { return XCTFail("No events") }
        XCTAssertEqual(again.count, 1)
    }

    /// A1. A start that never gets a path is the likeliest failure in the
    /// field, and polling hasn't begun when it ends: its events are read
    /// all the same.
    func testAStartThatNeverGetsAPathKeepsItsEvents() async throws {
        harness.engine.readyAnswer = false
        harness.engine.prepare = { session in
            session.emit("signal_open", httpStatus: 101, op: "signal")
            session.emit("path_change")
            session.emit("ready_timeout", code: 30, error: "ready_timeout")
            session.reportedStatus = SiloDirectEngineStatus(
                ready: false, path: "none", error: SiloDirectEngineErrorInfo(code: 30, name: "ready_timeout"),
                counters: ["coordination.signal.opens": 1, "coordination.ticket_rejections": 0])
        }
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        let state = await connection.state
        XCTAssertEqual(state, .coolingDown(until: harness.clock.now.addingTimeInterval(60), reason: .notReady))
        XCTAssertEqual(harness.engine.sessions.first?.isStopped, true)

        guard case .array(let events)? = harness.diagnostics.snapshot()?["engine_events"] else { return XCTFail("No events") }
        XCTAssertEqual(events.count, 3, "each once")
        XCTAssertTrue(events.contains { value in
            if case .string(let line) = value { return line.contains("ready_timeout") }
            return false
        })
    }

    /// A6. A start whose signalling or ticket fails after the engine is up
    /// never tried a path at all. The engine's last error is always the
    /// wait that ran out, so the cause is read from its events and counts,
    /// and it neither counts against the path nor pauses it.
    func testAStartWhoseCoordinationFailedAfterStartingDoesNotCount() async throws {
        let timeout = SiloDirectEngineErrorInfo(code: 30, name: "ready_timeout")
        let cases: [(String, SiloDirectReason, @Sendable (FakeSession) -> Void)] = [
            ("signalling never opened", .coordinationFailed, { session in
                session.emit("signal_error", code: 26, error: "signal_failed", httpStatus: 200, op: "signal")
                session.reportedStatus = SiloDirectEngineStatus(
                    ready: false, path: "none", error: timeout,
                    counters: ["coordination.signal.opens": 0, "coordination.signal.failed": 4,
                               "coordination.signal.connected": 0])
            }),
            ("ticket refused, by count", .ticketRejected, { session in
                session.reportedStatus = SiloDirectEngineStatus(
                    ready: false, path: "none", error: timeout,
                    counters: ["coordination.signal.opens": 1, "coordination.ticket_rejections": 2])
            }),
            ("ticket refused, by event", .ticketRejected, { session in
                session.emit("ticket_rejected", code: 24, error: "ticket_rejected", httpStatus: 401, op: "netmap")
                session.reportedStatus = SiloDirectEngineStatus(ready: false, path: "none", error: timeout)
            }),
        ]
        for (name, reason, prepare) in cases {
            let harness = Harness()
            harness.engine.readyAnswer = false
            harness.engine.prepare = prepare
            let connection = harness.makeConnection()
            await connection.intent()
            await connection.waitForStartForTesting()
            let state = await connection.state
            XCTAssertEqual(state, .ineligible(reason), name)
            let failures = await connection.failureCountForTesting
            XCTAssertEqual(failures, 0, name)
            XCTAssertEqual(harness.engine.sessions.first?.isStopped, true, name)
            XCTAssertEqual(harness.diagnostics.snapshot()?["reason"], .string(reason.rawValue), name)
            // Asked again after a wait, without a relaunch.
            harness.engine.prepare = nil
            harness.engine.readyAnswer = true
            harness.clock.advance(by: 31)
            await connection.intent()
            await connection.waitForStartForTesting()
            let later = await connection.state
            XCTAssertEqual(later, .ready, name)
        }

        // The rule itself.
        typealias Connection = SiloDirectConnection
        let opened = ["coordination.signal.opens": 2]
        XCTAssertEqual(Connection.unreadyStartReason(
            status: SiloDirectEngineStatus(ready: false, path: "none", error: timeout, counters: opened), events: []), .notReady)
        XCTAssertEqual(Connection.unreadyStartReason(
            status: SiloDirectEngineStatus(ready: false, path: "none", error: timeout), events: []), .notReady,
            "nothing known about signalling is not a coordination failure")
        XCTAssertEqual(Connection.unreadyStartReason(
            status: SiloDirectEngineStatus(
                ready: false, path: "none", error: SiloDirectEngineErrorInfo(code: 26, name: "signal_failed"), counters: opened),
            events: []), .coordinationFailed, "an engine that names the cause is believed")
        XCTAssertEqual(Connection.unreadyStartReason(
            status: SiloDirectEngineStatus(
                ready: false, path: "none", error: SiloDirectEngineErrorInfo(code: 31, name: "path_not_ready"), counters: opened),
            events: []), .notReady)
        // The engine's own cause is believed first, whatever its last error.
        XCTAssertEqual(Connection.unreadyStartReason(
            status: SiloDirectEngineStatus(
                ready: false, path: "none", error: timeout,
                cause: SiloDirectEngineErrorInfo(code: 26, name: "signal_failed", op: "signal"), counters: opened),
            events: []), .coordinationFailed)
        XCTAssertEqual(Connection.unreadyStartReason(
            status: SiloDirectEngineStatus(
                ready: false, path: "none", error: timeout,
                cause: SiloDirectEngineErrorInfo(code: 24, name: "ticket_rejected", httpStatus: 401, op: "netmap"), counters: opened),
            events: []), .ticketRejected)
        XCTAssertEqual(Connection.unreadyStartReason(
            status: SiloDirectEngineStatus(ready: false, path: "none", error: timeout, counters: opened),
            events: [SiloDirectEngineEvent(sequence: 9, type: "ready_timeout", code: 30, error: "ready_timeout",
                                           cause: "coordination_unreachable", causeCode: 21)]), .coordinationFailed)
    }

    /// A7. A ticket that keeps being refused although each new enrollment
    /// is accepted is enrolled for three times, then the engine stops and
    /// direct connections wait ten minutes, with a reason of their own.
    func testATicketThatKeepsBeingRefusedStopsBeingRenewed() async throws {
        let connection = harness.makeConnection()
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { await connection.state == .ready }) else { return }
        let session = harness.engine.sessions[0]
        session.reportedStatus = SiloDirectEngineStatus(ready: false, path: "none")
        harness.server.enrollReplies = [harness.enrolled("ticket-again", lease: 6_000)]

        var rounds = 0
        while !session.isStopped, rounds < 12 {
            rounds += 1
            // The last refusal stops the session, and its timers with it.
            guard await eventually(5, { session.isStopped || self.harness.clock.pendingSleeps.contains(5) }) else { return }
            if session.isStopped { break }
            // The engine tries its coordination again every thirty seconds
            // at most, and reports each refusal as a new event.
            session.emit("ticket_rejected", code: 24, error: "ticket_rejected", httpStatus: 401, op: "netmap")
            harness.clock.advance(by: 30)
            await settle()
        }
        XCTAssertTrue(session.isStopped)
        guard await eventually(5, { await connection.state == .ineligible(.ticketRejectedRepeatedly) }) else { return }
        XCTAssertEqual(harness.server.enrollKeys.count, 4, "the first enrollment and three more")
        let state = await connection.state
        XCTAssertEqual(state, .ineligible(.ticketRejectedRepeatedly))
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0, "nothing was learnt about the path")
        XCTAssertEqual(harness.diagnostics.snapshot()?["reason"], .string("ticket_rejected_repeatedly"))

        // The open player starts nothing for ten minutes.
        harness.clock.advance(by: 300)
        await connection.intent()
        await connection.waitForStartForTesting()
        XCTAssertEqual(harness.engine.sessions.count, 1)
        XCTAssertEqual(harness.server.enrollKeys.count, 4)
        harness.clock.advance(by: 301)
        await connection.intent()
        await connection.waitForStartForTesting()
        XCTAssertEqual(harness.engine.sessions.count, 2)
    }

    /// S3. The count doesn't start again because a path came up in between.
    /// Two devices that share a device ID each get a path until the other
    /// enrolls, so every refusal there follows a working path: it is still
    /// three new enrollments in ten minutes, then a wait.
    func testRefusalsWithADirectPathBetweenAreStillCounted() async throws {
        let connection = harness.makeConnection()
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { await connection.state == .ready }) else { return }
        let session = harness.engine.sessions[0]
        harness.server.enrollReplies = [harness.enrolled("ticket-again", lease: 60_000)]
        var rounds = 0
        while !session.isStopped, rounds < 12 {
            rounds += 1
            // The path is direct between one refusal and the next.
            await run(25, whileRunning: session)
            XCTAssertTrue(session.isStopped || connection.readyGateway(for: harness.context) != nil)
            session.emit("ticket_rejected", code: 24, error: "ticket_rejected", httpStatus: 401, op: "netmap")
            await run(5, whileRunning: session)
        }
        XCTAssertTrue(session.isStopped)
        guard await eventually(5, { await connection.state == .ineligible(.ticketRejectedRepeatedly) }) else { return }
        XCTAssertEqual(harness.server.enrollKeys.count, 4, "the first enrollment and three more")
        let state = await connection.state
        XCTAssertEqual(state, .ineligible(.ticketRejectedRepeatedly))
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
    }

    /// S3. Refusals that come now and then (the account really was used on
    /// another session of this device) are each answered, for as long as
    /// they stay under three in ten minutes.
    func testOccasionalRefusalsAreAlwaysAnswered() async throws {
        let connection = harness.makeConnection()
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { await connection.state == .ready }) else { return }
        let session = harness.engine.sessions[0]
        harness.server.enrollReplies = [harness.enrolled("ticket-again", lease: 60_000)]
        for _ in 1...5 {
            // Each refusal is answered by an enrollment of its own, or by
            // the lease renewal it shares a request with: the renewal loop
            // runs every five minutes too, so a round can add one or two.
            let before = harness.server.enrollKeys.count
            let ticketsBefore = session.tickets.count
            session.emit("ticket_rejected", code: 24, error: "ticket_rejected", httpStatus: 401, op: "netmap")
            await run(300)
            guard await eventually(5, { self.harness.server.enrollKeys.count > before }) else { return }
            guard await eventually(5, { session.tickets.count > ticketsBefore }) else { return }
        }
        XCTAssertFalse(session.isStopped)
        let state = await connection.state
        XCTAssertEqual(state, .ready)
    }

    /// S3. A ticket refused at every start used to cost a capability read,
    /// two enrollments and an engine start for every detail page opened
    /// fifteen seconds apart. The same count applies: after three answers in
    /// ten minutes direct connections wait ten minutes, then twenty, and
    /// nothing is counted against the path.
    func testATicketRefusedAtEveryStartBacksOff() async {
        harness.engine.startError = SiloDirectEngineError(
            code: "ticket_rejected", message: "registration: HTTP 401", number: 24, httpStatus: 401)
        harness.server.enrollReplies = [harness.enrolled("ticket", lease: 60_000)]
        let connection = harness.makeConnection()
        func open() async {
            await connection.intent()
            await connection.waitForStartForTesting()
        }
        await open()
        var state = await connection.state
        XCTAssertEqual(state, .ineligible(.ticketRejected))
        XCTAssertEqual(harness.server.enrollKeys.count, 2)
        harness.clock.advance(by: 15)
        await open()
        state = await connection.state
        XCTAssertEqual(state, .ineligible(.ticketRejectedRepeatedly))
        XCTAssertEqual(harness.server.enrollKeys.count, 4)
        let calls = harness.server.capabilityCalls
        let transitions = harness.diagnostics.transitionCountForTesting

        // Ten minutes of detail pages ask the server nothing and write
        // nothing, and a trip to the background doesn't cut the wait short.
        for _ in 0..<10 {
            harness.clock.advance(by: 59)
            connection.sceneEnteredBackground()
            await settle()
            connection.sceneBecameActive()
            await settle()
            await open()
        }
        XCTAssertEqual(harness.server.enrollKeys.count, 4)
        XCTAssertEqual(harness.server.capabilityCalls, calls)
        XCTAssertEqual(harness.diagnostics.transitionCountForTesting, transitions, "logged once")

        // Then the same again, and the wait after it is twice as long.
        harness.clock.advance(by: 10)
        await open()
        harness.clock.advance(by: 15)
        await open()
        XCTAssertEqual(harness.server.enrollKeys.count, 8)
        state = await connection.state
        XCTAssertEqual(state, .ineligible(.ticketRejectedRepeatedly))
        harness.clock.advance(by: 1_199)
        await open()
        XCTAssertEqual(harness.server.enrollKeys.count, 8)
        harness.clock.advance(by: 1)
        await open()
        XCTAssertEqual(harness.server.enrollKeys.count, 10)
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)

        // A start that works is all it takes to be back.
        harness.engine.startError = nil
        harness.clock.advance(by: 15)
        await open()
        state = await connection.state
        XCTAssertEqual(state, .ready)
    }

    /// T3 and T4. The device limit and the ticket wait have their own
    /// lengths. They add nothing to the back-off of later, unrelated
    /// trouble, and coming back from the background doesn't end them early,
    /// though it does end an ordinary "no".
    func testWaitsWithTheirOwnLengthStandApart() async {
        harness.server.enrollReplies = [Harness.problem(409, "direct_device_limit")]
        let connection = harness.makeConnection()
        func open() async {
            await connection.intent()
            await connection.waitForStartForTesting()
        }
        await open()
        var state = await connection.state
        XCTAssertEqual(state, .ineligible(.deviceLimit))
        for _ in 0..<3 {
            harness.clock.advance(by: 60)
            connection.sceneEnteredBackground()
            await settle()
            connection.sceneBecameActive()
            await settle()
            await open()
        }
        XCTAssertEqual(harness.server.enrollKeys.count, 1, "a return from the background asked again")
        XCTAssertEqual(harness.server.capabilityCalls, 1)

        // The limit clears, and then the server can't be reached: that is
        // the first wait of its kind, thirty seconds, not the second.
        harness.clock.advance(by: 420)
        harness.server.capabilityError = URLError(.notConnectedToInternet)
        await open()
        state = await connection.state
        XCTAssertEqual(state, .ineligible(.capabilityFailed))
        XCTAssertEqual(harness.server.capabilityCalls, 2)
        harness.clock.advance(by: 29)
        await open()
        XCTAssertEqual(harness.server.capabilityCalls, 2)
        harness.clock.advance(by: 1)
        await open()
        XCTAssertEqual(harness.server.capabilityCalls, 3, "the device limit lengthened an unrelated wait")

        // That ordinary wait (sixty seconds now) does end with a return
        // from the background, as the contract asks.
        connection.sceneEnteredBackground()
        await settle()
        connection.sceneBecameActive()
        await settle()
        await open()
        XCTAssertEqual(harness.server.capabilityCalls, 4)
    }

    /// N6. A coordination service that never works costs an enrollment and
    /// an engine start each time it is tried, so its wait keeps doubling
    /// past five minutes, to an hour. A start that works clears it.
    func testACoordinationServiceThatNeverWorksIsTriedLessAndLess() async {
        harness.engine.startError = SiloDirectEngineError(code: "coordination_unreachable", message: "", number: 21)
        harness.server.enrollReplies = [harness.enrolled("ticket", lease: 600_000)]
        let connection = harness.makeConnection()
        func open() async {
            await connection.intent()
            await connection.waitForStartForTesting()
        }
        var tries = 0
        for wait in [30.0, 60, 120, 240, 480, 960, 1_920, 3_600, 3_600] {
            await open()
            tries += 1
            XCTAssertEqual(harness.server.enrollKeys.count, tries)
            let state = await connection.state
            XCTAssertEqual(state, .ineligible(.coordinationFailed))
            harness.clock.advance(by: wait - 1)
            await open()
            XCTAssertEqual(harness.server.enrollKeys.count, tries, "tried again inside its \(wait) s wait")
            harness.clock.advance(by: 1)
        }
        var failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)

        harness.engine.startError = nil
        await open()
        var state = await connection.state
        XCTAssertEqual(state, .ready)
        tries += 1
        await connection.stop(reason: .idle, withdraw: false)

        // After a start that worked, the next trouble waits thirty seconds.
        harness.engine.startError = SiloDirectEngineError(code: "coordination_unreachable", message: "", number: 21)
        await open()
        tries += 1
        state = await connection.state
        XCTAssertEqual(state, .ineligible(.coordinationFailed))
        harness.clock.advance(by: 30)
        await open()
        XCTAssertEqual(harness.server.enrollKeys.count, tries + 1)
        failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
    }

    /// N9. Once a pause has ended the record no longer says "cooling down":
    /// direct connections are off, with the reason they were paused, until
    /// the next intent to play.
    func testTheRecordStopsSayingCoolingDownWhenThePauseEnds() async throws {
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        connection.noteDirectFailure(gateway, reason: .stalled)
        guard await eventually(5, { self.harness.engine.sessions[0].isStopped }) else { return }
        XCTAssertEqual(harness.diagnostics.snapshot()?["state"], .string("cooling_down"))

        harness.clock.advance(by: 59)
        await settle()
        XCTAssertEqual(harness.diagnostics.snapshot()?["state"], .string("cooling_down"))
        harness.clock.advance(by: 1)
        guard await eventually(5, { await connection.state == .off }) else { return }
        let section = try XCTUnwrap(harness.diagnostics.snapshot())
        XCTAssertEqual(section["state"], .string("off"))
        XCTAssertEqual(section["reason"], .string("stalled"))
        XCTAssertEqual(section["failures"], .int(1), "the count is kept: only the pause is over")

        await connection.intent()
        await connection.waitForStartForTesting()
        let state = await connection.state
        XCTAssertEqual(state, .ready)
    }

    func testTenIdleMinutesStopTheEngineButNotWhilePlaying() async {
        let connection = harness.makeConnection()
        let player = ObjectIdentifier(self)
        await connection.openPlayerOnSilo(player)
        guard await eventually(5, { await connection.state == .ready }) else { return }

        harness.server.enrollReplies = [harness.enrolled("ticket-2", lease: 1_200, from: 300)]
        harness.clock.advance(by: 700)
        await settle()
        var state = await connection.state
        XCTAssertEqual(state, .ready, "playing keeps it up however long")

        connection.playerClosed(player)
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(600) }) else { return }
        harness.clock.advance(by: 599)
        await settle()
        state = await connection.state
        XCTAssertEqual(state, .ready)
        harness.clock.advance(by: 1)
        guard await eventually(5, { self.harness.engine.sessions.first?.isStopped == true }) else { return }
        guard await eventually(5, { await connection.state == .off }) else { return }
        state = await connection.state
        XCTAssertEqual(state, .off)
        XCTAssertEqual(harness.diagnostics.snapshot()?["reason"], .string("idle"))
    }


    // MARK: - What never counts against the path

    /// An expired access token on the capability read (these requests never
    /// renew it) waits a few seconds and asks again. However often it
    /// happens, nothing is counted and nothing is paused for long.
    func testCapability401WaitsForTheSessionToBeRenewedWithoutCounting() async {
        harness.server.capabilityReplies = [Harness.reply(401)]
        let connection = harness.makeConnection()
        for attempt in 1...6 {
            await connection.intent()
            await connection.waitForStartForTesting()
            let state = await connection.state
            XCTAssertEqual(state, .ineligible(.capabilityFailed))
            XCTAssertEqual(harness.server.capabilityCalls, attempt)
            // Not hammered: a second intent inside the wait asks nothing.
            harness.clock.advance(by: 14)
            await connection.intent()
            await connection.waitForStartForTesting()
            XCTAssertEqual(harness.server.capabilityCalls, attempt)
            harness.clock.advance(by: 1)
        }
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(harness.engine.loads, 0)

        // Once an ordinary request has renewed the session it just works.
        harness.server.capabilityReplies = [Harness.reply(200, Harness.capabilityJSON())]
        await connection.intent()
        await connection.waitForStartForTesting()
        let state = await connection.state
        XCTAssertEqual(state, .ready)
    }

    /// No network, a 5xx and a 503 without `Retry-After` back off (30 s,
    /// then doubling to five minutes) and never count, so a server that is
    /// down for a day leaves direct connections usable the moment it is back.
    func testAnUnreachableServerBacksOffWithoutCounting() async {
        for reply in ["offline", "500", "503"] {
            let harness = Harness()
            switch reply {
            case "offline": harness.server.capabilityError = URLError(.notConnectedToInternet)
            case "500": harness.server.capabilityReplies = [Harness.reply(500)]
            default: harness.server.capabilityReplies = [Harness.reply(503)]
            }
            let connection = harness.makeConnection()
            var calls = 0
            for wait in [30.0, 60, 120, 240, 300, 300, 300, 300] {
                await connection.intent()
                await connection.waitForStartForTesting()
                calls += 1
                XCTAssertEqual(harness.server.capabilityCalls, calls, reply)
                let state = await connection.state
                XCTAssertEqual(state, .ineligible(.capabilityFailed), reply)
                harness.clock.advance(by: wait - 1)
                await connection.intent()
                await connection.waitForStartForTesting()
                XCTAssertEqual(harness.server.capabilityCalls, calls, "\(reply): asked again inside its \(wait) s wait")
                harness.clock.advance(by: 1)
            }
            let failures = await connection.failureCountForTesting
            XCTAssertEqual(failures, 0, reply)

            harness.server.capabilityError = nil
            harness.server.capabilityReplies = [Harness.reply(200, Harness.capabilityJSON())]
            await connection.intent()
            await connection.waitForStartForTesting()
            let state = await connection.state
            XCTAssertEqual(state, .ready, reply)
        }
    }

    /// A 503 that names its wait is honoured in place when it is short, and
    /// kept as the wait when it isn't.
    func testCapability503WithALongRetryAfterWaitsThatLong() async {
        harness.server.capabilityReplies = [Harness.reply(503, headers: ["Retry-After": "45"])]
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        XCTAssertEqual(harness.server.capabilityCalls, 1)
        harness.clock.advance(by: 44)
        await connection.intent()
        await connection.waitForStartForTesting()
        XCTAssertEqual(harness.server.capabilityCalls, 1)
        harness.clock.advance(by: 1)
        harness.server.capabilityReplies = [Harness.reply(200, Harness.capabilityJSON())]
        await connection.intent()
        await connection.waitForStartForTesting()
        let state = await connection.state
        XCTAssertEqual(state, .ready)
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
    }

    /// A first enrollment refused with 401, or a server that won't answer
    /// the enrollment, is the session or the server, not the path.
    func testEnrollmentTroubleNeverCounts() async {
        for _ in 0..<5 {
            let harness = Harness()
            harness.server.enrollReplies = [Harness.problem(401, "session_expired")]
            let connection = harness.makeConnection()
            for _ in 0..<4 {
                await connection.intent()
                await connection.waitForStartForTesting()
                harness.clock.advance(by: 15)
            }
            XCTAssertEqual(harness.server.enrollKeys.count, 4)
            let failures = await connection.failureCountForTesting
            XCTAssertEqual(failures, 0)
            let state = await connection.state
            XCTAssertEqual(state, .ineligible(.sessionExpired))
        }

        harness.server.enrollError = URLError(.timedOut)
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        let state = await connection.state
        XCTAssertEqual(state, .ineligible(.enrollFailed))
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(harness.engine.sessions.count, 0)
    }

    /// A start the coordination service refused or couldn't be reached for
    /// says nothing about the path either.
    func testAnEngineStartThatCouldNotReachCoordinationDoesNotCount() async {
        let codes: [(String, Int)] = [
            ("coordination_timeout", 20), ("coordination_unreachable", 21), ("coordination_status", 22),
            ("coordination_invalid", 23), ("ticket_missing", 25), ("signal_failed", 26), ("stopped", 5),
        ]
        for (name, number) in codes {
            let harness = Harness()
            harness.engine.startError = SiloDirectEngineError(code: name, message: "", number: number)
            let connection = harness.makeConnection()
            await connection.intent()
            await connection.waitForStartForTesting()
            let state = await connection.state
            XCTAssertEqual(state, .ineligible(.coordinationFailed), name)
            let failures = await connection.failureCountForTesting
            XCTAssertEqual(failures, 0, name)
        }
        // The engine's own failures do count.
        for (name, number) in [("engine_start", 10), ("gateway_listen", 11), ("internal", 3), ("invalid_config", 1), ("a_new_code", 77)] {
            let harness = Harness()
            harness.engine.startError = SiloDirectEngineError(code: name, message: "", number: number)
            let connection = harness.makeConnection()
            await connection.intent()
            await connection.waitForStartForTesting()
            let failures = await connection.failureCountForTesting
            XCTAssertEqual(failures, 1, name)
        }
    }

    // MARK: - The library itself

    func testEachWayTheLibraryCanFailToLoadHasItsOwnReason() async {
        let cases: [(SiloDirectRefusal, String?)] = [
            (.init(.engineOpenFailed, detail: "dlopen(/private/var/containers/Bundle/Application/ABC/Vivid.app/Frameworks/VDC.framework/VDC, 0x0006): tried: '/private/var/x' (mach-o file, but is an incompatible architecture)"), "incompatible architecture"),
            (.init(.engineSymbolMissing, detail: "vdc_ready vdc_status"), "vdc_ready vdc_status"),
            (.init(.engineAPIMismatch, detail: "vdc_version gave nothing"), "vdc_version gave nothing"),
        ]
        for (failure, expected) in cases {
            let harness = Harness()
            harness.engine.loadFailure = failure
            let connection = harness.makeConnection()
            await connection.intent()
            await connection.waitForStartForTesting()
            let state = await connection.state
            XCTAssertEqual(state, .disabledForRun(failure.reason))
            XCTAssertEqual(harness.server.enrollKeys, [])
            guard case .object(let engine)? = harness.diagnostics.snapshot()?["engine"] else { return XCTFail("No engine record") }
            XCTAssertEqual(engine["load_error_code"], .string(failure.reason.rawValue))
            guard case .string(let text)? = engine["load_error"] else { return XCTFail("No load error text") }
            XCTAssertTrue(text.contains(expected ?? ""), text)
            XCTAssertFalse(text.contains("/private/var"), "paths are scrubbed: \(text)")
        }

        // Asked before crash capture was in place: not the library's fault,
        // and asked again later.
        let harness = Harness()
        harness.engine.loadFailure = .init(.engineLoadTooEarly)
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        var state = await connection.state
        XCTAssertEqual(state, .ineligible(.engineLoadTooEarly))
        harness.engine.loadFailure = nil
        harness.clock.advance(by: 30)
        await connection.intent()
        await connection.waitForStartForTesting()
        state = await connection.state
        XCTAssertEqual(state, .ready)
    }

    // MARK: - Following the server while running

    /// Contract rule 1: a running engine's server is asked again every
    /// minute with the validator from the last read, and on foreground. A
    /// server that has turned direct connections off stops the engine at
    /// once, with nothing counted.
    func testARunningEngineFollowsTheCapabilityDocument() async throws {
        harness.server.capabilityReplies = [Harness.reply(200, Harness.capabilityJSON(), headers: ["ETag": "\"v1\""])]
        let connection = harness.makeConnection()
        await connection.openPlayerOnSilo(ObjectIdentifier(self))
        guard await eventually(5, { await connection.state == .ready }) else { return }
        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        XCTAssertEqual(harness.server.capabilityCalls, 1)

        // Unchanged: 304, and nothing happens.
        harness.server.capabilityReplies = [Harness.reply(304)]
        harness.clock.advance(by: 59)
        await settle()
        XCTAssertEqual(harness.server.capabilityCalls, 1, "not before the minute is up")
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
        harness.clock.advance(by: 5)
        guard await eventually(5, { self.harness.server.capabilityCalls == 2 }) else { return }
        XCTAssertEqual(harness.server.capabilityETags.last ?? nil, "\"v1\"")
        var state = await connection.state
        XCTAssertEqual(state, .ready)

        // Foregrounding asks at once.
        await returnFromBackground(connection)
        guard await eventually(5, { self.harness.server.capabilityCalls == 3 }) else { return }
        state = await connection.state
        XCTAssertEqual(state, .ready)

        // A read that fails changes nothing.
        harness.server.capabilityError = URLError(.timedOut)
        await returnFromBackground(connection)
        guard await eventually(5, { self.harness.server.capabilityCalls == 4 }) else { return }
        await settle()
        state = await connection.state
        XCTAssertEqual(state, .ready)
        harness.server.capabilityError = nil

        // The administrator turns direct connections off.
        harness.server.capabilityReplies = [
            Harness.reply(200, Harness.capabilityJSON(["state": "disabled", "hosts": [[String: Any]]()]), headers: ["ETag": "\"v2\""]),
        ]
        await returnFromBackground(connection)
        guard await eventually(5, { self.harness.engine.sessions.first?.isStopped == true }) else { return }
        guard await eventually(5, { await connection.state == .ineligible(.serverDisabled) }) else { return }
        state = await connection.state
        XCTAssertEqual(state, .ineligible(.serverDisabled))
        XCTAssertNil(connection.readyGateway(for: harness.context))
        XCTAssertFalse(connection.isLive(gateway), "a title playing over it now fails over through the player")
        let evidence = await connection.pathEvidence(for: gateway)
        XCTAssertEqual(evidence, .gone)
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(harness.server.withdrawCalls, 0)
    }

    func testADrainingHostOrARevokedAccountStopsTheEngineOnTheNextCheck() async {
        let cases: [(HTTPRawResponse, SiloDirectReason)] = [
            (Harness.reply(200, Harness.capabilityJSON(["hosts": [["host_id": "api", "node_key": Harness.apiNodeKey, "state": "draining"]]])), .hostUnavailable),
            (Harness.reply(200, Harness.capabilityJSON(["allowed": false])), .notAllowed),
            (Harness.reply(403), .notAllowed),
        ]
        for (reply, reason) in cases {
            let harness = Harness()
            let connection = harness.makeConnection()
            await connection.openPlayerOnSilo(ObjectIdentifier(self))
            guard await eventually(5, { await connection.state == .ready }) else { return }
            harness.server.capabilityReplies = [reply]
            guard await eventually(5, { harness.clock.pendingSleeps.contains(5) }) else { return }
            harness.clock.advance(by: 60)
            guard await eventually(5, { harness.engine.sessions.first?.isStopped == true }) else { return }
            guard await eventually(5, { await connection.state == .ineligible(reason) }) else { return }
            let state = await connection.state
            XCTAssertEqual(state, .ineligible(reason), "\(reason)")
            let failures = await connection.failureCountForTesting
            XCTAssertEqual(failures, 0)
        }
    }

    /// New advice (the receive window, here) can't be given to a running
    /// engine. It is applied by a restart when nothing is playing, and left
    /// for the next start while something is.
    func testChangedAdviceRestartsAnIdleEngineOnly() async {
        let connection = harness.makeConnection()
        let player = ObjectIdentifier(self)
        await connection.openPlayerOnSilo(player)
        guard await eventually(5, { await connection.state == .ready }) else { return }
        harness.server.capabilityReplies = [Harness.reply(200, Harness.capabilityJSON(["receive_window_mib": 8]))]
        await returnFromBackground(connection)
        guard await eventually(5, { self.harness.server.capabilityCalls == 2 }) else { return }
        await settle()
        XCTAssertEqual(harness.engine.sessions.count, 1)
        XCTAssertEqual(harness.engine.sessions.first?.isStopped, false)

        connection.playerClosed(player)
        guard await eventually(5, { self.harness.clock.pendingSleeps.contains(5) }) else { return }
        harness.clock.advance(by: 60)
        guard await eventually(5, { self.harness.engine.sessions.count == 2 }) else { return }
        guard await eventually(5, { await connection.state == .ready }) else { return }
        XCTAssertEqual(harness.engine.sessions.first?.isStopped, true)
        XCTAssertEqual(harness.engine.configs.last?.plan.receiveWindowMiB, 8)
        let failures = await connection.failureCountForTesting
        XCTAssertEqual(failures, 0)
    }

    // MARK: - What the engine says about its path

    func testPathEvidence() async throws {
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        let session = harness.engine.sessions[0]

        var evidence = await connection.pathEvidence(for: gateway)
        XCTAssertEqual(evidence, .healthy)
        // A response cut off, or a 421, since the path was last known good.
        session.reportedStatus = SiloDirectEngineStatus(
            path: "direct", error: SiloDirectEngineErrorInfo(code: 42, name: "upstream_stall"),
            counters: ["gateway.streams_aborted": 1, "gateway.client_aborts": 4])
        evidence = await connection.pathEvidence(for: gateway)
        XCTAssertEqual(evidence, .transportFailed)
        // An engine error with no failed request isn't evidence, and nor is
        // a request the player gave up.
        session.reportedStatus = SiloDirectEngineStatus(
            path: "direct", error: SiloDirectEngineErrorInfo(code: 26, name: "signal_failed"),
            counters: ["gateway.client_aborts": 9])
        evidence = await connection.pathEvidence(for: gateway)
        XCTAssertEqual(evidence, .healthy)
        session.reportedStatus = SiloDirectEngineStatus(path: "direct", counters: ["gateway.gateway_421": 2])
        evidence = await connection.pathEvidence(for: gateway)
        XCTAssertEqual(evidence, .transportFailed)
        // A direct plan reaching its first frame makes that the new normal.
        connection.noteDirectSuccess(gateway)
        await settle()
        evidence = await connection.pathEvidence(for: gateway)
        XCTAssertEqual(evidence, .healthy)
        session.reportedStatus = SiloDirectEngineStatus(path: "relayed")
        evidence = await connection.pathEvidence(for: gateway)
        XCTAssertEqual(evidence, .pathDown)
        session.reportedStatus = SiloDirectEngineStatus(path: "none")
        evidence = await connection.pathEvidence(for: gateway)
        XCTAssertEqual(evidence, .pathDown)
        // A4. Direct, but the engine hasn't been asked to confirm it since
        // the last change of path: that is asked now, and a path the engine
        // still calls direct is never reported as down.
        session.reportedStatus = SiloDirectEngineStatus(ready: false, path: "direct")
        session.statusOnceConfirmed = SiloDirectEngineStatus(path: "direct")
        evidence = await connection.pathEvidence(for: gateway)
        XCTAssertEqual(evidence, .healthy)
        XCTAssertEqual(session.reportedStatus.ready, true, "the engine was asked to confirm")
        harness.engine.sessions[0].readyOverride = false
        session.reportedStatus = SiloDirectEngineStatus(ready: false, path: "direct")
        evidence = await connection.pathEvidence(for: gateway)
        XCTAssertEqual(evidence, .healthy, "unconfirmed within the limit is still not down")
        session.reportedStatus = SiloDirectEngineStatus(
            ready: false, path: "direct", counters: ["gateway.gateway_421": 5])
        evidence = await connection.pathEvidence(for: gateway)
        XCTAssertEqual(evidence, .transportFailed)
        XCTAssertEqual(PlayerViewModel.directStartVerdict(.healthy), .keepWaiting)
        XCTAssertEqual(PlayerViewModel.directStartVerdict(.transportFailed), .keepWaiting)

        let other = SiloDirectGateway(baseURL: gateway.baseURL, generation: gateway.generation &+ 99)
        evidence = await connection.pathEvidence(for: other)
        XCTAssertEqual(evidence, .gone)
        await connection.stop(reason: .background, withdraw: false)
        evidence = await connection.pathEvidence(for: gateway)
        XCTAssertEqual(evidence, .gone)
    }

    /// The pause is in place before the engine has finished stopping, so an
    /// intent that arrives meanwhile starts nothing.
    func testAnIntentWhileTheEngineIsStoppingDoesNotBypassThePause() async throws {
        harness.engine.holdsStop = true
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        let gateway = try XCTUnwrap(connection.readyGateway(for: harness.context))
        let session = harness.engine.sessions[0]

        connection.noteDirectFailure(gateway, reason: .playbackFailed)
        guard await eventually(5, { session.isStopRequested }) else { return }
        XCTAssertFalse(session.isStopped, "the engine is still stopping")
        var state = await connection.state
        XCTAssertEqual(state, .coolingDown(until: harness.clock.now.addingTimeInterval(60), reason: .playbackFailed))
        XCTAssertNil(connection.readyGateway(for: harness.context))
        XCTAssertFalse(connection.isLive(gateway))

        await connection.intent()
        await connection.waitForStartForTesting()
        XCTAssertEqual(harness.engine.sessions.count, 1)
        session.releaseStop()
        guard await eventually(5, { session.isStopped }) else { return }
        guard await eventually(5, { await connection.state == .coolingDown(until: self.harness.clock.now.addingTimeInterval(60), reason: .playbackFailed) }) else { return }
        state = await connection.state
        XCTAssertEqual(state, .coolingDown(until: harness.clock.now.addingTimeInterval(60), reason: .playbackFailed))
    }

    // MARK: - No churn when direct isn't in use

    /// With the switch off, or an address that can't use the direct path,
    /// going to the background and coming back writes nothing: one line
    /// when the reason is first known, and none after.
    func testNothingIsRewrittenWhileDirectIsNotInUse() async throws {
        for mode in ["row_off", "http_address"] {
            let harness = Harness()
            switch mode {
            case "row_off": SiloDirectFeature.defaults.set(false, forKey: SiloDirectFeature.defaultsKey)
            default: harness.context = harness.makeContext(route: "http://silo.example.com")
            }
            let connection = harness.makeConnection()
            await connection.intent()
            let first = await connection.state
            for _ in 0..<5 {
                connection.sceneEnteredBackground()
                await settle()
                let inBackground = await connection.state
                XCTAssertEqual(inBackground, first, mode)
                connection.sceneBecameActive()
                await settle()
                await connection.intent()
                let player = ObjectIdentifier(self)
                await connection.openPlayerOnSilo(player)
                connection.playerClosed(player)
                await settle()
            }
            let last = await connection.state
            XCTAssertEqual(last, first, mode)
            XCTAssertEqual(harness.server.capabilityCalls, 0, mode)

            // The record is the three values that say why, and nothing else.
            let section = try XCTUnwrap(harness.diagnostics.snapshot())
            XCTAssertEqual(Set(section.keys), ["row", "state", "eligible", "reason"], mode)
            XCTAssertEqual(section["state"], .string("ineligible"), mode)
            XCTAssertEqual(section["reason"], .string(mode), mode)
            XCTAssertEqual(harness.diagnostics.transitionCountForTesting, 1, mode)
            SiloDirectFeature.defaults.removeObject(forKey: SiloDirectFeature.defaultsKey)
        }
    }

    /// A5. A server that says no is asked again every few minutes of
    /// browsing. Each answer is the same, so only the first is written: one
    /// line in the trail, one change of state, and no "starting" in between.
    func testAServerThatKeepsSayingNoWritesOneLine() async throws {
        for reply in [Harness.reply(200, Harness.capabilityJSON(["state": "disabled", "hosts": [[String: Any]]()])),
                      Harness.reply(404), nil] {
            let harness = Harness()
            harness.server.capabilityReplies = [reply]
            let connection = harness.makeConnection()
            for round in 0..<4 {
                await connection.intent()
                await connection.waitForStartForTesting()
                connection.sceneEnteredBackground()
                await settle()
                connection.sceneBecameActive()
                await settle()
                harness.clock.advance(by: 1_900)
                XCTAssertEqual(harness.server.capabilityCalls, round + 1)
            }
            XCTAssertEqual(harness.diagnostics.transitionCountForTesting, 1)
            let state = await connection.state
            guard case .ineligible = state else { return XCTFail("Expected a refusal, got \(state)") }
        }
        // A server that says yes still passes through "starting".
        let connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        guard case .array(let history)? = harness.diagnostics.snapshot()?["history"] else { return XCTFail("No history") }
        XCTAssertEqual(history.count, 2)
    }

    // MARK: - Keys and withdrawal across launches

    /// Turning the switch off withdraws an enrollment made in an earlier run
    /// too: the key is still here, so the enrollment may still be live.
    func testSwitchOffWithdrawsAnEnrollmentFromAnEarlierLaunch() async {
        // A key for this account exists, but this run never enrolled.
        harness.keys.seed("owner-a")
        harness.index.all = ["owner-a": .init(serverTag: "server-tag-a", accountTag: "account-tag-a")]
        var connection = harness.makeConnection()
        SiloDirectFeature.defaults.set(false, forKey: SiloDirectFeature.defaultsKey)
        connection.featureChanged()
        guard await eventually(5, { self.harness.server.withdrawCalls == 1 }) else { return }
        XCTAssertEqual(harness.server.withdrawContexts, [harness.context])
        XCTAssertEqual(harness.keys.current("owner-a").count, 32, "the key stays for when the switch comes back on")
        XCTAssertEqual(harness.server.capabilityCalls, 0)
        XCTAssertEqual(harness.engine.loads, 0)

        // No key, no enrollment to withdraw: nothing is sent.
        harness = Harness()
        connection = harness.makeConnection()
        connection.featureChanged()
        await settle()
        guard await eventually(5, { await connection.state == .ineligible(.rowOff) }) else { return }
        XCTAssertEqual(harness.server.withdrawCalls, 0)

        // A key that belongs to another account on this device isn't this
        // account's enrollment.
        harness = Harness()
        harness.keys.seed("owner-other")
        harness.index.all = ["owner-other": .init(serverTag: "server-tag-a", accountTag: "account-tag-other")]
        connection = harness.makeConnection()
        connection.featureChanged()
        guard await eventually(5, { await connection.state == .ineligible(.rowOff) }) else { return }
        await settle()
        XCTAssertEqual(harness.server.withdrawCalls, 0)
        SiloDirectFeature.defaults.removeObject(forKey: SiloDirectFeature.defaultsKey)
    }

    /// Sign-out removes every key recorded for the account, however its
    /// owner was named when the key was made, and withdraws when one exists.
    func testSignOutRemovesTheAccountsKeysHoweverTheyWereNamed() async {
        // Made under the sign-in's epoch before a saved profile existed.
        harness.keys.seed("owner-epoch")
        harness.keys.seed("owner-other")
        harness.index.all = [
            "owner-epoch": .init(serverTag: "server-tag-a", accountTag: "account-tag-epoch"),
            "owner-other": .init(serverTag: "server-tag-a", accountTag: "account-tag-other"),
        ]
        // Today the owner would be worked out from the saved profile.
        harness.accountTags = ["account-tag-a", "account-tag-epoch"]
        let connection = harness.makeConnection()
        await connection.stop(reason: .signOut, withdraw: false)

        XCTAssertEqual(harness.keys.current("owner-epoch"), Data())
        XCTAssertEqual(harness.keys.current("owner-other").count, 32, "another account's key is left alone")
        XCTAssertEqual(Array(harness.index.all.keys), ["owner-other"])
        XCTAssertEqual(harness.server.withdrawCalls, 0, "the logout ends the session, which withdraws its enrollments")
    }

    /// Signing out from profile selection, with no viewing profile, still
    /// removes the account's keys.
    func testSignOutWithoutAViewingProfileRemovesTheKeys() async {
        harness.keys.seed("owner-epoch")
        harness.index.all = ["owner-epoch": .init(serverTag: "server-tag-a", accountTag: "account-tag-epoch")]
        harness.accountTags = ["account-tag-epoch"]
        harness.contextFailure = .noProfile
        let connection = harness.makeConnection()
        await connection.stop(reason: .signOut, withdraw: false)

        XCTAssertEqual(harness.keys.current("owner-epoch"), Data())
        XCTAssertTrue(harness.index.all.isEmpty)
    }

    /// A key the Keychain won't delete keeps its index entry, so a later
    /// prune can try again.
    func testAKeyTheKeychainKeepsStaysIndexed() async {
        harness.keys.seed("owner-epoch")
        harness.keys.undeletable = ["owner-epoch"]
        harness.index.all = ["owner-epoch": .init(serverTag: "server-tag-a", accountTag: "account-tag-epoch")]
        harness.accountTags = ["account-tag-epoch"]
        var connection = harness.makeConnection()
        await connection.stop(reason: .signOut, withdraw: false)

        XCTAssertEqual(Array(harness.index.all.keys), ["owner-epoch"])
        XCTAssertEqual(harness.index.all["owner-epoch"]?.pendingRemoval, true)

        // The signed-out account's card is still listed, and the key is
        // tried again all the same once the Keychain lets it go.
        harness.keys.undeletable = []
        harness.liveAccounts = .init(serverTags: ["server-tag-a"], accountTags: ["account-tag-epoch"])
        connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        XCTAssertEqual(harness.keys.current("owner-epoch"), Data())
        XCTAssertNil(harness.index.all["owner-epoch"])
    }

    /// A key that never reached the index and that the Keychain won't
    /// delete at sign-out gets an entry marked for removal.
    func testAnUnindexedKeyTheKeychainKeepsIsIndexedForRetry() async {
        harness.keyOwner = SiloDirectKeyOwner(owner: "owner-new", serverTag: "server-tag-a", accountTag: "account-tag-new")
        harness.keys.seed("owner-new")
        harness.keys.undeletable = ["owner-new"]
        harness.index.all = [:]
        let connection = harness.makeConnection()
        await connection.stop(reason: .signOut, withdraw: false)

        XCTAssertEqual(harness.index.all["owner-new"]?.pendingRemoval, true)
        XCTAssertEqual(harness.index.all["owner-new"]?.accountTag, "account-tag-new")
    }

    /// A key the Keychain can't read at sign-out is deleted anyway, and when
    /// that fails too it is indexed for another try.
    func testSignOutDeletesAKeyTheKeychainCannotRead() async {
        harness.keyOwner = SiloDirectKeyOwner(owner: "owner-new", serverTag: "server-tag-a", accountTag: "account-tag-new")
        harness.index.all = [:]
        harness.keys.seed("owner-new")
        harness.keys.unreadable = ["owner-new"]
        var connection = harness.makeConnection()
        await connection.stop(reason: .signOut, withdraw: false)
        XCTAssertEqual(harness.keys.current("owner-new").count, 0, "the unreadable key is deleted")
        XCTAssertNil(harness.index.all["owner-new"])

        harness.keys.seed("owner-new")
        harness.keys.undeletable = ["owner-new"]
        connection = harness.makeConnection()
        await connection.stop(reason: .signOut, withdraw: false)
        XCTAssertEqual(harness.index.all["owner-new"]?.pendingRemoval, true)
        XCTAssertEqual(harness.index.all["owner-new"]?.accountTag, "account-tag-new")
    }

    /// Signing out account A while account B takes over on the same server
    /// removes none of B's keys.
    func testSignOutOfAnAccountThatIsNoLongerCurrentRemovesNoKeys() async {
        harness.keys.seed("owner-epoch")
        harness.index.all = ["owner-epoch": .init(serverTag: "server-tag-a", accountTag: "account-tag-epoch")]
        harness.accountTags = ["account-tag-epoch"]
        let current = harness.context.identity
        let signedOut = RefreshAccountIdentity(serverId: current.serverId, serverURL: current.serverURL, credentialGenerationID: UUID())
        let connection = harness.makeConnection()
        await connection.stop(reason: .signOut, withdraw: false, signingOut: signedOut)

        XCTAssertEqual(harness.keys.current("owner-epoch").count, 32, "the current account's key stays")
        XCTAssertNotNil(harness.index.all["owner-epoch"])
    }

    /// A saved profile deleted without signing out, or a removed server,
    /// leaves no key behind.
    func testKeysOfAccountsThatNoLongerExistAreRemoved() async {
        for owner in ["owner-a", "owner-gone-account", "owner-gone-server"] { harness.keys.seed(owner) }
        harness.index.all = [
            "owner-a": .init(serverTag: "server-tag-a", accountTag: "account-tag-a"),
            "owner-gone-account": .init(serverTag: "server-tag-a", accountTag: "account-tag-deleted"),
            "owner-gone-server": .init(serverTag: "server-tag-removed", accountTag: "account-tag-x"),
        ]
        // Nothing can be told from an empty registry, so nothing is removed.
        harness.liveAccounts = nil
        var connection = harness.makeConnection()
        await connection.intent()
        XCTAssertEqual(harness.index.all.count, 3)

        harness.liveAccounts = .init(serverTags: ["server-tag-a"], accountTags: ["account-tag-a"])
        connection = harness.makeConnection()
        await connection.intent()
        await connection.waitForStartForTesting()
        XCTAssertEqual(Array(harness.index.all.keys), ["owner-a"])
        XCTAssertEqual(harness.keys.current("owner-a").count, 32)
        XCTAssertEqual(harness.keys.current("owner-gone-account"), Data())
        XCTAssertEqual(harness.keys.current("owner-gone-server"), Data())

        // And after a profile or server change, even with nothing running.
        harness.keys.seed("owner-later")
        harness.index.all["owner-later"] = .init(serverTag: "server-tag-a", accountTag: "account-tag-later")
        await connection.stop(reason: .background, withdraw: false)
        connection.identityTransitionEnded()
        guard await eventually(5, { self.harness.keys.current("owner-later") == Data() }) else { return }
        XCTAssertEqual(Array(harness.index.all.keys), ["owner-a"])
    }

    func testKeyIndexRules() {
        let entries: [String: SiloDirectKeyIndex.Entry] = [
            "one": .init(serverTag: "s1", accountTag: "a1"),
            "two": .init(serverTag: "s1", accountTag: "a2"),
            "three": .init(serverTag: "s2", accountTag: "a3"),
        ]
        XCTAssertEqual(SiloDirectKeyIndex.owners(in: entries, accountTags: ["a1", "a3"]), ["one", "three"])
        XCTAssertEqual(SiloDirectKeyIndex.owners(in: entries, accountTags: []), [])
        XCTAssertEqual(SiloDirectKeyIndex.orphans(in: entries, live: .init(serverTags: ["s1", "s2"], accountTags: ["a1", "a2", "a3"])), [])
        XCTAssertEqual(SiloDirectKeyIndex.orphans(in: entries, live: .init(serverTags: ["s1"], accountTags: ["a1", "a2", "a3"])), ["three"])
        XCTAssertEqual(SiloDirectKeyIndex.orphans(in: entries, live: .init(serverTags: ["s1", "s2"], accountTags: ["a1"])), ["three", "two"])

        // Tags name neither the server nor the account, and a user ID can
        // never pass for a sign-in epoch.
        let user = SiloDirectKeyIndex.accountTag(serverID: "server-one", kind: "user", account: "42")
        XCTAssertNotEqual(user, SiloDirectKeyIndex.accountTag(serverID: "server-one", kind: "epoch", account: "42"))
        XCTAssertNotEqual(user, SiloDirectKeyIndex.accountTag(serverID: "server-two", kind: "user", account: "42"))
        XCTAssertFalse(user.contains("server-one"))
        XCTAssertFalse(SiloDirectKeyIndex.serverTag("server-one").contains("server-one"))
        XCTAssertFalse(VividCloudPreferencePolicy.isSharedSetting(SiloDirectKeyIndex.defaultsKey))
    }

    // MARK: - Helpers

    /// Waits until `condition` holds, for work the connection does in its
    /// own tasks.
    /// Waits for `condition`, and fails the test at the caller's line when
    /// it never holds, so a missed checkpoint can't let a test pass without
    /// reaching what it names.
    @discardableResult
    private func eventually(
        _ timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line,
        _ condition: @escaping () async -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for a condition", file: file, line: line)
        return false
    }

    /// A trip to the background and back, as the scene reports it.
    private func returnFromBackground(_ connection: SiloDirectConnection) async {
        connection.sceneEnteredBackground()
        await settle()
        connection.sceneBecameActive()
    }

    /// Lets `seconds` pass one status interval at a time, as they do for a
    /// process that keeps running. One big step would look like a
    /// suspension: every timer overdue at once. A session that stops on the
    /// way takes its timers with it, so there's nothing left to wait for.
    private func run(_ seconds: TimeInterval, harness: Harness? = nil, whileRunning session: FakeSession? = nil) async {
        let harness = harness ?? self.harness!
        var left = seconds
        while left > 0 {
            guard await eventually(5, {
                session?.isStopped == true || harness.clock.pendingSleeps.contains { $0 > 0 && $0 <= 5 }
            }) else { return }
            if session?.isStopped == true { break }
            let step = min(5, left)
            harness.clock.advance(by: step)
            left -= step
        }
        await settle()
    }

    /// The record's lines for the engine's events.
    private func engineEvents(_ harness: Harness) -> [String] {
        guard case .array(let lines)? = harness.diagnostics.snapshot()?["engine_events"] else { return [] }
        return lines.compactMap { if case .string(let line) = $0 { line } else { nil } }
    }

    /// Lets queued tasks run when there is no state to wait for.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(60))
    }
}

private extension SiloDirectConnection {
    /// `playerOpened` as the app calls it with a Silo server active. That hook
    /// asks the app's own server list which server is active, not the
    /// environment, so on a simulator signed in to Emby or Jellyfin it would
    /// do nothing. It also passes for a connection already in use, so this
    /// says so for the length of the call. Nothing else changes `active`
    /// meanwhile: every other write is on this actor.
    func openPlayerOnSilo(_ player: ObjectIdentifier) {
        let wasActive = active.withLock { active in
            defer { active = true }
            return active
        }
        playerOpened(player)
        active.withLock { $0 = wasActive }
    }
}

// MARK: - Fakes

private final class Harness: Sendable {
    static let epoch = Date(timeIntervalSince1970: 2_000_000_000)
    static let apiNodeKey = "nodekey:" + String(repeating: "ab", count: 32)

    let clock = ManualClock(start: Harness.epoch)
    let server = FakeServer()
    let engine = FakeEngine()
    let keys = FakeKeys()
    let index = FakeIndex()
    let diagnostics = SiloDirectDiagnostics()
    static let owner = SiloDirectKeyOwner(owner: "owner-a", serverTag: "server-tag-a", accountTag: "account-tag-a")

    private struct State {
        var context: SiloDirectContext
        var failure: SiloDirectReason?
        var isSilo = true
        var owner: SiloDirectKeyOwner? = Harness.owner
        var tags: Set<String> = ["account-tag-a"]
        var live: SiloDirectKeyIndex.LiveAccounts? = .init(
            serverTags: ["server-tag-a"], accountTags: ["account-tag-a"])
    }

    private let state: Mutex<State>

    var keyOwner: SiloDirectKeyOwner? {
        get { state.withLock { $0.owner } }
        set { state.withLock { $0.owner = newValue } }
    }

    var accountTags: Set<String> {
        get { state.withLock { $0.tags } }
        set { state.withLock { $0.tags = newValue } }
    }

    var liveAccounts: SiloDirectKeyIndex.LiveAccounts? {
        get { state.withLock { $0.live } }
        set { state.withLock { $0.live = newValue } }
    }

    var context: SiloDirectContext {
        get { state.withLock { $0.context } }
        set { state.withLock { $0.context = newValue } }
    }

    var contextFailure: SiloDirectReason? {
        get { state.withLock { $0.failure } }
        set { state.withLock { $0.failure = newValue } }
    }

    var isSilo: Bool {
        get { state.withLock { $0.isSilo } }
        set { state.withLock { $0.isSilo = newValue } }
    }

    private let generation = UUID()

    init() {
        state = Mutex(State(context: SiloDirectContext(
            identity: RefreshAccountIdentity(serverId: "server-a", serverURL: "https://silo.example.com/base",
                                             credentialGenerationID: generation),
            profileId: "profile-a", route: "https://silo.example.com/base")))
        server.capabilityReplies = [Harness.reply(200, Harness.capabilityJSON())]
        server.enrollReplies = [enrolled("ticket-1")]
    }

    func makeContext(server: String = "server-a", profile: String = "profile-a",
                     route: String = "https://silo.example.com/base", generation: UUID? = nil) -> SiloDirectContext {
        SiloDirectContext(
            identity: RefreshAccountIdentity(serverId: server, serverURL: route,
                                             credentialGenerationID: generation ?? self.generation),
            profileId: profile, route: route)
    }

    func makeConnection() -> SiloDirectConnection {
        let server = server
        let engine = engine
        let clock = clock
        let environment = SiloDirectEnvironment(
            isSiloActive: { [weak self] in self?.isSilo ?? false },
            currentContext: { [weak self] in
                guard let self else { return .failure(.init(.signedOut)) }
                if let failure = self.contextFailure { return .failure(.init(failure)) }
                return .success(self.context)
            },
            accountContext: { [weak self] in
                guard let self, self.isSilo else { return nil }
                return SiloDirectContext(identity: self.context.identity, profileId: "", route: self.context.route)
            },
            keyOwner: { [weak self] _ in self?.keyOwner },
            accountTags: { [weak self] _ in self?.accountTags ?? [] },
            liveAccounts: { [weak self] in self?.liveAccounts },
            keyIndex: index.store,
            capability: { etag, _ in
                try await server.capabilityGate.pass()
                return try server.capability(etag: etag)
            },
            enroll: { key, context in
                try await server.enrollGate.pass()
                return try server.enroll(key: key, context: context)
            },
            withdraw: { context in server.withdraw(context: context) },
            engine: SiloDirectEngineProvider(
                isAvailable: { engine.isAvailable },
                load: {
                    engine.noteLoad()
                    if let failure = engine.loadFailure { return .failure(failure) }
                    return .success(engine)
                }),
            keys: keys.store,
            now: { clock.now },
            sleep: { try await clock.sleep($0) },
            watchesNetwork: false
        )
        return SiloDirectConnection(environment: environment, diagnostics: diagnostics)
    }

    /// An enrollment answer whose lease ends `lease` seconds after the clock
    /// reads `from` seconds past its start.
    func enrolled(_ ticket: String, lease: TimeInterval = 600, from offset: TimeInterval = 0) -> HTTPRawResponse {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let expires = formatter.string(from: Harness.epoch.addingTimeInterval(offset + lease))
        return Harness.reply(200, #"{"ticket":"\#(ticket)","expires_at":"\#(expires)","coordination_url":"/api/v2/direct-connections"}"#)
    }

    static func reply(_ status: Int, _ body: String = "", headers: [String: String] = [:]) -> HTTPRawResponse {
        HTTPRawResponse(data: Data(body.utf8), statusCode: status, headers: headers)
    }

    static func problem(_ status: Int, _ code: String, headers: [String: String] = [:]) -> HTTPRawResponse {
        reply(status, #"{"type":"https://siloserver.org/docs/api/v2/problems/\#(code)","title":"x","status":\#(status)}"#,
              headers: headers)
    }

    static func capabilityJSON(_ overrides: [String: Any] = [:]) -> String {
        var object: [String: Any] = [
            "revision": "r1",
            "state": "available",
            "allowed": true,
            "protocol_revision": "1",
            "coordination_url": "/api/v2/direct-connections",
            "tls_pin": Data(repeating: 7, count: 32).base64EncodedString(),
            "stun_servers": ["stun.example.net:3478"],
            "ack_decimation": true,
            "receive_window_mib": 128,
            "hosts": [["host_id": "api", "node_key": apiNodeKey, "state": "available"]],
        ]
        for (key, value) in overrides { object[key] = value }
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

/// Time that only moves when the test says so. A sleep ends when the clock
/// passes its deadline, or throws when its task is cancelled.
private final class ManualClock: Sendable {
    private typealias Sleeper = (deadline: Date, continuation: CheckedContinuation<Void, Error>)

    private struct State {
        var current: Date
        var sleepers: [UUID: Sleeper] = [:]
        var cancelledEarly: Set<UUID> = []
    }

    private let state: Mutex<State>

    init(start: Date) { state = Mutex(State(current: start)) }

    var now: Date { state.withLock { $0.current } }

    /// Seconds left on each sleep in progress, rounded.
    var pendingSleeps: [TimeInterval] {
        state.withLock { state in
            state.sleepers.values.map { $0.deadline.timeIntervalSince(state.current).rounded() }
        }
    }

    func sleep(_ seconds: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let cancelled = state.withLock { state -> Bool in
                    if state.cancelledEarly.remove(id) != nil || Task.isCancelled { return true }
                    state.sleepers[id] = (state.current.addingTimeInterval(seconds), continuation)
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeper = state.withLock { state -> Sleeper? in
                let sleeper = state.sleepers.removeValue(forKey: id)
                if sleeper == nil { state.cancelledEarly.insert(id) }
                return sleeper
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Moves the time without waking anything, as a suspended process sees
    /// it: its timers haven't run when it comes back.
    func jump(by seconds: TimeInterval) {
        state.withLock { $0.current = $0.current.addingTimeInterval(seconds) }
    }

    func advance(by seconds: TimeInterval) {
        let due = state.withLock { state -> [UUID: Sleeper] in
            let current = state.current.addingTimeInterval(seconds)
            state.current = current
            let due = state.sleepers.filter { $0.value.deadline <= current }
            for id in due.keys { state.sleepers.removeValue(forKey: id) }
            return due
        }
        for sleeper in due.values { sleeper.continuation.resume() }
    }
}

/// Holds requests until the test lets them through, as a slow server does.
/// A request whose task is cancelled while it waits fails at once, as a
/// cancelled `URLSession` request does.
private final class RequestGate: Sendable {
    private struct State {
        var holding = false
        var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
        var cancelledEarly: Set<UUID> = []
    }

    /// What became of a request that reached the gate.
    private enum Arrival {
        case cancelled, passed, held
    }

    private let state = Mutex(State())

    var isHolding: Bool {
        get { state.withLock { $0.holding } }
        set { state.withLock { $0.holding = newValue } }
    }

    /// Requests waiting right now.
    var waiting: Int { state.withLock { $0.waiters.count } }

    func pass() async throws {
        guard isHolding else { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let arrival = state.withLock { state -> Arrival in
                    if state.cancelledEarly.remove(id) != nil || Task.isCancelled { return .cancelled }
                    guard state.holding else { return .passed }
                    state.waiters[id] = continuation
                    return .held
                }
                switch arrival {
                case .cancelled: continuation.resume(throwing: URLError(.cancelled))
                case .passed: continuation.resume()
                case .held: break
                }
            }
        } onCancel: {
            let waiter = state.withLock { state -> CheckedContinuation<Void, Error>? in
                let waiter = state.waiters.removeValue(forKey: id)
                if waiter == nil { state.cancelledEarly.insert(id) }
                return waiter
            }
            waiter?.resume(throwing: URLError(.cancelled))
        }
    }

    /// Lets everything through, now and from here on.
    func release() {
        let released = state.withLock { state -> [UUID: CheckedContinuation<Void, Error>] in
            state.holding = false
            let released = state.waiters
            state.waiters = [:]
            return released
        }
        for waiter in released.values { waiter.resume() }
    }
}

/// Answers from queues: each call takes the next reply, and the last one
/// repeats.
private final class FakeServer: Sendable {
    let capabilityGate = RequestGate()
    let enrollGate = RequestGate()

    private struct State {
        var capabilityQueue: [HTTPRawResponse?] = []
        var enrollQueue: [HTTPRawResponse?] = []
        var enrollFailure: Error?
        var capabilityFailure: Error?
        var capabilityETags: [String?] = []
        var enrolls: [(key: String, context: SiloDirectContext)] = []
        var withdrawals: [SiloDirectContext] = []
    }

    private let state = Mutex(State())

    var capabilityReplies: [HTTPRawResponse?] {
        get { state.withLock { $0.capabilityQueue } }
        set { state.withLock { $0.capabilityQueue = newValue } }
    }

    var enrollReplies: [HTTPRawResponse?] {
        get { state.withLock { $0.enrollQueue } }
        set { state.withLock { $0.enrollQueue = newValue } }
    }

    var capabilityError: Error? {
        get { state.withLock { $0.capabilityFailure } }
        set { state.withLock { $0.capabilityFailure = newValue } }
    }

    var enrollError: Error? {
        get { state.withLock { $0.enrollFailure } }
        set { state.withLock { $0.enrollFailure = newValue } }
    }

    var capabilityCalls: Int { state.withLock { $0.capabilityETags.count } }
    var capabilityETags: [String?] { state.withLock { $0.capabilityETags } }
    var enrollKeys: [String] { state.withLock { $0.enrolls.map(\.key) } }
    var enrollContexts: [SiloDirectContext] { state.withLock { $0.enrolls.map(\.context) } }
    var withdrawCalls: Int { state.withLock { $0.withdrawals.count } }
    var withdrawContexts: [SiloDirectContext] { state.withLock { $0.withdrawals } }

    func capability(etag: String?) throws -> HTTPRawResponse? {
        try state.withLock { state throws -> HTTPRawResponse? in
            state.capabilityETags.append(etag)
            if let capabilityFailure = state.capabilityFailure { throw capabilityFailure }
            if state.capabilityQueue.count > 1 { return state.capabilityQueue.removeFirst() }
            return state.capabilityQueue.first ?? nil
        }
    }

    func enroll(key: String, context: SiloDirectContext) throws -> HTTPRawResponse? {
        try state.withLock { state throws -> HTTPRawResponse? in
            if let enrollFailure = state.enrollFailure {
                if case HTTPError.requestIdentityChanged = enrollFailure { throw enrollFailure }
                state.enrolls.append((key, context))
                throw enrollFailure
            }
            state.enrolls.append((key, context))
            if state.enrollQueue.count > 1 { return state.enrollQueue.removeFirst() }
            return state.enrollQueue.first ?? nil
        }
    }

    func withdraw(context: SiloDirectContext) -> HTTPRawResponse? {
        state.withLock { $0.withdrawals.append(context) }
        return HTTPRawResponse(data: Data(), statusCode: 204, headers: [:])
    }
}

private final class FakeKeys: Sendable {
    private struct State {
        var keys: [String: Data] = [:]
        var counter: UInt8 = 0
        var replaced = 0
        var undeletable: Set<String> = []
        var unreadable: Set<String> = []

        mutating func make(_ owner: String) -> Data {
            counter += 1
            let key = Data(repeating: counter, count: 32)
            keys[owner] = key
            return key
        }
    }

    private let state = Mutex(State())

    var replacements: Int { state.withLock { $0.replaced } }

    func current(_ owner: String) -> Data { state.withLock { $0.keys[owner] ?? Data() } }

    /// Owners whose key the fake Keychain refuses to delete.
    var undeletable: Set<String> {
        get { state.withLock { $0.undeletable } }
        set { state.withLock { $0.undeletable = newValue } }
    }

    /// Owners whose key the fake Keychain can't read, so `has` says no.
    var unreadable: Set<String> {
        get { state.withLock { $0.unreadable } }
        set { state.withLock { $0.unreadable = newValue } }
    }

    /// A key left by an earlier run of the app.
    func seed(_ owner: String) { state.withLock { $0.keys[owner] = Data(repeating: 0xEE, count: 32) } }

    var store: SiloDirectNodeKeyStore {
        SiloDirectNodeKeyStore(
            key: { [self] owner in
                state.withLock { state -> (privateKey: Data, stored: Bool)? in
                    let existing = state.keys[owner]
                    let key = existing ?? state.make(owner)
                    return (privateKey: key, stored: true)
                }
            },
            replace: { [self] owner in
                state.withLock { state -> (privateKey: Data, stored: Bool)? in
                    state.replaced += 1
                    let key = state.make(owner)
                    return (privateKey: key, stored: true)
                }
            },
            remove: { [self] owner in
                state.withLock { state -> Bool in
                    guard !state.undeletable.contains(owner) else { return false }
                    state.keys[owner] = nil
                    return true
                }
            },
            has: { [self] owner in
                state.withLock { state -> Bool in
                    state.keys[owner] != nil && !state.unreadable.contains(owner)
                }
            }
        )
    }
}

private final class FakeIndex: Sendable {
    private let entries = Mutex<[String: SiloDirectKeyIndex.Entry]>([:])

    var all: [String: SiloDirectKeyIndex.Entry] {
        get { entries.withLock { $0 } }
        set { entries.withLock { $0 = newValue } }
    }

    var store: SiloDirectKeyIndex.Store {
        SiloDirectKeyIndex.Store(read: { [self] in all }, write: { [self] in all = $0 })
    }
}

private final class FakeEngine: SiloDirectEngine, Sendable {
    private struct State {
        var loadCount = 0
        var startedConfigs: [SiloDirectEngineConfig] = []
        var startedSessions: [FakeSession] = []
        var available = true
        var failure: SiloDirectEngineError?
        var ready = true
        var holds = false
        var supported: Set<String>? = ["1"]
        var refusal: SiloDirectRefusal?
        var slowStop = false
        var prepareSession: (@Sendable (FakeSession) -> Void)?
        var engineVersion = "1.0.0"
        var failures: [SiloDirectEngineError] = []
    }

    private let state = Mutex(State())

    /// Run on each new session before `start` returns it, to give it the
    /// events and status the engine would have by then.
    var prepare: (@Sendable (FakeSession) -> Void)? {
        get { state.withLock { $0.prepareSession } }
        set { state.withLock { $0.prepareSession = newValue } }
    }

    var version: SiloDirectEngineVersion {
        state.withLock {
            SiloDirectEngineVersion(vdc: $0.engineVersion, api: 1, statusSchema: 1, protocolRevisions: $0.supported ?? [])
        }
    }

    /// What `vdc_version` would say the engine is.
    var vdc: String {
        get { state.withLock { $0.engineVersion } }
        set { state.withLock { $0.engineVersion = newValue } }
    }

    /// Errors the next starts throw, one each, before starts work again.
    var startErrors: [SiloDirectEngineError] {
        get { state.withLock { $0.failures } }
        set { state.withLock { $0.failures = newValue } }
    }

    /// Makes loading the library fail this way.
    var loadFailure: SiloDirectRefusal? {
        get { state.withLock { $0.refusal } }
        set { state.withLock { $0.refusal = newValue } }
    }

    /// Makes `stop` block until the test releases it.
    var holdsStop: Bool {
        get { state.withLock { $0.slowStop } }
        set { state.withLock { $0.slowStop = newValue } }
    }

    var isAvailable: Bool {
        get { state.withLock { $0.available } }
        set { state.withLock { $0.available = newValue } }
    }

    var startError: SiloDirectEngineError? {
        get { state.withLock { $0.failure } }
        set { state.withLock { $0.failure = newValue } }
    }

    var readyAnswer: Bool {
        get { state.withLock { $0.ready } }
        set { state.withLock { $0.ready = newValue } }
    }

    /// Makes `waitUntilReady` block until the test releases it.
    var holdsReady: Bool {
        get { state.withLock { $0.holds } }
        set { state.withLock { $0.holds = newValue } }
    }

    var revisions: Set<String>? {
        get { state.withLock { $0.supported } }
        set { state.withLock { $0.supported = newValue } }
    }

    var loads: Int { state.withLock { $0.loadCount } }
    var configs: [SiloDirectEngineConfig] { state.withLock { $0.startedConfigs } }
    var sessions: [FakeSession] { state.withLock { $0.startedSessions } }

    func noteLoad() { state.withLock { $0.loadCount += 1 } }

    func publicKey(of privateKey: Data) -> String {
        "nodekey:" + privateKey.map { String(format: "%02x", $0) }.joined()
    }

    func publicNodeKey(privateKey: Data) -> String? {
        privateKey.count == 32 ? publicKey(of: privateKey) : nil
    }

    func start(_ config: SiloDirectEngineConfig) throws -> any SiloDirectEngineSession {
        try state.withLock { state throws -> FakeSession in
            if !state.failures.isEmpty {
                state.startedConfigs.append(config)
                throw state.failures.removeFirst()
            }
            if let failure = state.failure { throw failure }
            state.startedConfigs.append(config)
            let number = state.startedSessions.count + 1
            let session = FakeSession(
                baseURL: "http://127.0.0.1:\(40_000 + number)/secret000000000000000000000000\(number)",
                readyAnswer: state.ready, holdsReady: state.holds, holdsStop: state.slowStop)
            state.prepareSession?(session)
            state.startedSessions.append(session)
            return session
        }
    }
}

private final class FakeSession: SiloDirectEngineSession, Sendable {
    let baseURL: String
    private let readyAnswer: Bool
    private let gate: DispatchSemaphore?
    private let stopGate: DispatchSemaphore?
    private let eventsGate = DispatchSemaphore(value: 0)

    private struct State {
        var released: Bool?
        var waiting = false
        var receivedTickets: [String] = []
        var currentStatus = SiloDirectEngineStatus(path: "direct")
        var stopped = false
        var networkChangeCount = 0
        var stopRequested = false
        var calls: [String] = []
        var readyAnswerOverride: Bool?
        var confirmedStatus: SiloDirectEngineStatus?
        var log: [SiloDirectEngineEvent] = []
        var eventsHeld = false
        var eventReaders = 0
    }

    private let state = Mutex(State())

    /// The calls made to the engine, in order.
    var order: [String] {
        get { state.withLock { $0.calls } }
        set { state.withLock { $0.calls = newValue } }
    }

    /// Changes what `waitUntilReady` answers from now on.
    var readyOverride: Bool? {
        get { state.withLock { $0.readyAnswerOverride } }
        set { state.withLock { $0.readyAnswerOverride = newValue } }
    }

    init(baseURL: String, readyAnswer: Bool, holdsReady: Bool, holdsStop: Bool = false) {
        self.baseURL = baseURL
        self.readyAnswer = readyAnswer
        gate = holdsReady ? DispatchSemaphore(value: 0) : nil
        stopGate = holdsStop ? DispatchSemaphore(value: 0) : nil
    }

    var isStopRequested: Bool { state.withLock { $0.stopRequested } }
    func releaseStop() { stopGate?.signal() }

    var tickets: [String] { state.withLock { $0.receivedTickets } }
    var isStopped: Bool { state.withLock { $0.stopped } }
    var isWaitingForReady: Bool { state.withLock { $0.waiting } }
    var networkChanges: Int { state.withLock { $0.networkChangeCount } }

    var reportedStatus: SiloDirectEngineStatus {
        get { state.withLock { $0.currentStatus } }
        set { state.withLock { $0.currentStatus = newValue } }
    }

    func releaseReady(_ answer: Bool) {
        state.withLock { $0.released = answer }
        gate?.signal()
    }

    /// What the engine reports once it has been asked to confirm its path
    /// again, as the real one does after a drop.
    var statusOnceConfirmed: SiloDirectEngineStatus? {
        get { state.withLock { $0.confirmedStatus } }
        set { state.withLock { $0.confirmedStatus = newValue } }
    }

    func waitUntilReady(timeoutMs: Int32) -> Bool {
        let confirmed = state.withLock { state -> Bool in
            guard let next = state.confirmedStatus else { return false }
            state.currentStatus = next
            state.confirmedStatus = nil
            return true
        }
        if confirmed { return true }
        if let answer = state.withLock({ $0.readyAnswerOverride }) { return answer }
        guard let gate else { return readyAnswer }
        state.withLock { $0.waiting = true }
        gate.wait()
        return state.withLock { $0.released ?? readyAnswer }
    }

    func setTicket(_ ticket: String) -> Bool {
        state.withLock {
            $0.receivedTickets.append(ticket)
            $0.calls.append("ticket")
        }
        return true
    }

    func status() -> SiloDirectEngineStatus {
        state.withLock {
            $0.calls.append("status")
            return $0.currentStatus
        }
    }

    /// Adds an event to the engine's log, with the next sequence number.
    func emit(_ type: String, code: Int? = nil, error: String? = nil, httpStatus: Int? = nil, op: String? = nil) {
        state.withLock {
            $0.log.append(SiloDirectEngineEvent(
                sequence: UInt64($0.log.count + 1), type: type, code: code, error: error, httpStatus: httpStatus, op: op))
        }
    }

    /// Makes `events` block until the test releases it, so two readers can
    /// be made to read at the same moment.
    var holdsEvents: Bool {
        get { state.withLock { $0.eventsHeld } }
        set { state.withLock { $0.eventsHeld = newValue } }
    }

    /// Readers blocked in `events` right now.
    var waitingEventReaders: Int { state.withLock { $0.eventReaders } }

    func releaseEvents() {
        let readers = state.withLock { state -> Int in
            state.eventsHeld = false
            return state.eventReaders
        }
        for _ in 0..<readers { eventsGate.signal() }
    }

    func events(since sequence: UInt64) -> SiloDirectEngineEventPage {
        // What the engine has when it is asked, as the real one answers.
        let page = state.withLock { state -> SiloDirectEngineEventPage in
            state.calls.append("events")
            return SiloDirectEngineEventPage(
                events: state.log.filter { $0.sequence > sequence }, lastSequence: UInt64(state.log.count), dropped: 0)
        }
        let held = state.withLock { state -> Bool in
            if state.eventsHeld { state.eventReaders += 1 }
            return state.eventsHeld
        }
        if held {
            eventsGate.wait()
            state.withLock { $0.eventReaders -= 1 }
        }
        return page
    }

    func networkChanged() {
        state.withLock {
            $0.networkChangeCount += 1
            $0.calls.append("network_changed")
        }
    }

    func stop() {
        state.withLock {
            $0.stopRequested = true
            $0.calls.append("stop")
        }
        stopGate?.wait()
        state.withLock { $0.stopped = true }
        gate?.signal()
    }
}
