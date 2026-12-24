import MachO
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The rules that decide whether a server and an address may use Silo's
/// direct path, the engine's wire formats, and what diagnostics keeps.
final class SiloDirectEligibilityTests: XCTestCase {
    private static let nodeKey = "nodekey:" + String(repeating: "ab", count: 32)
    private static let pin = Data(repeating: 7, count: 32).base64EncodedString()

    private func capability(_ overrides: [String: Any?] = [:]) throws -> SiloDirectCapability {
        var object: [String: Any] = [
            "revision": "r1",
            "state": "available",
            "allowed": true,
            "protocol_revision": "1",
            "coordination_url": "/api/v2/direct-connections",
            "tls_pin": Self.pin,
            "stun_servers": ["stun.example.net:3478"],
            "ack_decimation": true,
            "receive_window_mib": 128,
            "hosts": [["host_id": "api", "node_key": Self.nodeKey, "state": "available"]],
        ]
        for (key, value) in overrides {
            if let value { object[key] = value } else { object.removeValue(forKey: key) }
        }
        return try JSONDecoder().decode(SiloDirectCapability.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func reason(_ capability: SiloDirectCapability, route: String = "https://example.com/silo") -> SiloDirectReason? {
        if case .failure(let refusal) = SiloDirectEligibility.evaluate(capability, route: route) { return refusal.reason }
        return nil
    }

    // MARK: - Addresses

    func testOnlyAnHTTPSAddressOffTheLocalNetworkAndOffAnOverlayIsEligible() {
        let cases: [(String, SiloDirectReason?)] = [
            ("https://example.com", nil),
            ("https://example.com/silo", nil),
            ("https://media.example.com:8443/", nil),
            ("https://203.0.113.9", nil),
            ("https://[2001:db8::1]:8443", nil),
            // Plain HTTP never enrolls (contract rule 8).
            ("http://example.com", .httpAddress),
            ("http://192.168.1.10:8080", .httpAddress),
            // The viewer's own network is Vivid's local route.
            ("https://192.168.1.10", .localRoute),
            ("https://10.0.0.5:8443", .localRoute),
            ("https://172.20.1.1", .localRoute),
            ("https://169.254.10.1", .localRoute),
            ("https://nas.local", .localRoute),
            ("https://localhost:8443", .localRoute),
            ("https://127.0.0.1", .localRoute),
            ("https://[fd00::1]", .localRoute),
            ("https://nas.local.", .localRoute),
            ("https://[::ffff:192.168.1.10]", .localRoute),
            ("https://[::ffff:c0a8:010a]", .localRoute),
            ("https://[0:0::ffff:c0a8:10a]", .localRoute),
            ("https://[0:0:0:0:0:ffff:192.168.1.10]", .localRoute),
            ("https://[::ffff:100.64.1.2]", .overlayAddress),
            ("https://[::ffff:203.0.113.7]", nil),
            ("https://media.example.com.", nil),
            ("https://[fe80::1]", .localRoute),
            // A tailnet or another carrier-grade NAT overlay counts as local.
            ("https://silo.tail1234.ts.net", .overlayAddress),
            ("https://SILO.Tail1234.TS.NET/base", .overlayAddress),
            ("https://100.64.0.1", .overlayAddress),
            ("https://100.101.102.103:8443", .overlayAddress),
            ("https://100.127.255.254", .overlayAddress),
            ("https://[fd7a:115c:a1e0::1]", .localRoute),
            // Just outside 100.64.0.0/10.
            ("https://100.63.255.255", nil),
            ("https://100.128.0.1", nil),
            ("https://ts.net.example.com", nil),
            ("https://notts.net", nil),
            // Not an address Vivid can use.
            ("", .invalidAddress),
            ("example.com", .invalidAddress),
            ("ftp://example.com", .invalidAddress),
            ("https://user:secret@example.com", .invalidAddress),
        ]
        for (route, expected) in cases {
            XCTAssertEqual(SiloDirectEligibility.addressRefusal(route: route), expected, route)
        }
        XCTAssertTrue(SiloDirectEligibility.isOverlayHost("fd7a:115c:a1e0:ab12::1"))
        XCTAssertTrue(SiloDirectEligibility.isOverlayHost("host.ts.net."))
        XCTAssertFalse(SiloDirectEligibility.isOverlayHost("example.com"))
    }

    // MARK: - Capability

    func testAvailableAllowedCapabilityGivesTheEnginePlan() throws {
        guard case .success(let plan) = SiloDirectEligibility.evaluate(try capability(), route: "https://example.com:8443/silo/") else {
            return XCTFail("Expected an eligible capability")
        }
        XCTAssertEqual(plan.protocolRevision, "1")
        // A relative coordination URL keeps the saved address's path.
        XCTAssertEqual(plan.coordinationURL, "https://example.com:8443/silo/api/v2/direct-connections")
        XCTAssertEqual(plan.apiNodeKey, Self.nodeKey)
        XCTAssertEqual(plan.tlsPin, Self.pin)
        XCTAssertEqual(plan.stunServers, ["stun.example.net:3478"])
        XCTAssertTrue(plan.ackDecimation)
        XCTAssertEqual(plan.upstreamHost, "example.com:8443")
        XCTAssertEqual(plan.basePath, "/silo")
        // The advised 128 MiB is capped for a device that also holds Lucid's
        // own buffer.
        XCTAssertEqual(plan.receiveWindowMiB, SiloDirectEligibility.receiveWindowCapMiB)

        guard case .success(let small) = SiloDirectEligibility.evaluate(
            try capability(["receive_window_mib": 8, "ack_decimation": nil]), route: "https://example.com") else {
            return XCTFail("Expected an eligible capability")
        }
        XCTAssertEqual(small.receiveWindowMiB, 8)
        XCTAssertFalse(small.ackDecimation)
        XCTAssertEqual(small.basePath, "")
        XCTAssertEqual(small.upstreamHost, "example.com")
        guard case .success(let unset) = SiloDirectEligibility.evaluate(
            try capability(["receive_window_mib": nil]), route: "https://example.com") else {
            return XCTFail("Expected an eligible capability")
        }
        XCTAssertEqual(unset.receiveWindowMiB, SiloDirectEligibility.receiveWindowCapMiB,
                       "absent means Vivid's cap, never the engine's 128 MiB default")
        // Always a value the engine's policy accepts: 4 to 16.
        for (advised, expected) in [(nil, 16), (0, 4), (1, 4), (3, 4), (4, 4), (8, 8), (16, 16), (17, 16), (128, 16), (-5, 4)] as [(Int?, Int)] {
            XCTAssertEqual(SiloDirectEligibility.receiveWindow(advised: advised), expected, "\(String(describing: advised))")
        }
        guard case .success(let tiny) = SiloDirectEligibility.evaluate(
            try capability(["receive_window_mib": 2]), route: "https://example.com") else {
            return XCTFail("Expected an eligible capability")
        }
        XCTAssertEqual(tiny.receiveWindowMiB, 4)
    }

    func testEveryOtherCapabilityIsIneligibleWithItsReason() throws {
        XCTAssertNil(reason(try capability()))
        XCTAssertEqual(reason(try capability(["state": "disabled"])), .serverDisabled)
        XCTAssertEqual(reason(try capability(["state": "not_configured"])), .notConfigured)
        // An unknown or missing state is unavailable.
        XCTAssertEqual(reason(try capability(["state": "paused_for_maintenance"])), .unknownState)
        XCTAssertEqual(reason(try capability(["state": nil])), .unknownState)
        XCTAssertEqual(reason(try capability(["allowed": false])), .notAllowed)
        XCTAssertEqual(reason(try capability(["allowed": nil])), .notAllowed)
        for state in ["unavailable", "draining", "something_new"] {
            let hosts: [[String: Any]] = [["host_id": "api", "node_key": Self.nodeKey, "state": state]]
            XCTAssertEqual(reason(try capability(["hosts": hosts])), .hostUnavailable, state)
        }
        XCTAssertEqual(reason(try capability(["hosts": [[String: Any]]()])), .hostUnavailable)
        XCTAssertEqual(reason(try capability(["hosts": nil])), .hostUnavailable)
        let otherHost: [[String: Any]] = [["host_id": "proxy-1", "node_key": Self.nodeKey, "state": "available"]]
        XCTAssertEqual(reason(try capability(["hosts": otherHost])), .hostUnavailable)
        // Revisions are compared for exact equality, never ordered.
        for revision in ["2", "1.0", "01", " 1", "", "v1"] {
            XCTAssertEqual(reason(try capability(["protocol_revision": revision])), .unknownRevision, revision)
        }
        XCTAssertEqual(reason(try capability(["protocol_revision": nil])), .unknownRevision)
        // Values the engine can't use.
        XCTAssertEqual(reason(try capability(["tls_pin": "not-base64"])), .invalidCapability)
        XCTAssertEqual(reason(try capability(["tls_pin": Data(repeating: 1, count: 16).base64EncodedString()])), .invalidCapability)
        XCTAssertEqual(reason(try capability(["coordination_url": "http://example.com/api/v2/direct-connections"])), .invalidCapability)
        XCTAssertEqual(reason(try capability(["coordination_url": nil])), .invalidCapability)
        let badKey: [[String: Any]] = [["host_id": "api", "node_key": "nodekey:" + String(repeating: "0", count: 64), "state": "available"]]
        XCTAssertEqual(reason(try capability(["hosts": badKey])), .invalidCapability)
    }

    func testCapabilityDecodingToleratesMissingAndExtraFields() throws {
        let empty = try JSONDecoder().decode(SiloDirectCapability.self, from: Data("{}".utf8))
        XCTAssertNil(empty.state)
        XCTAssertEqual(reason(empty), .unknownState)
        // A `not_configured` document has empty strings and no advice.
        let notConfigured = try JSONDecoder().decode(SiloDirectCapability.self, from: Data(
            #"{"revision":7,"state":"not_configured","allowed":false,"protocol_revision":"","coordination_url":"","tls_pin":"","stun_servers":[],"hosts":[],"future_field":{"a":1}}"#.utf8))
        XCTAssertEqual(reason(notConfigured), .notConfigured)
    }

    func testCoordinationURLFollowsTheContract() {
        let resolve = SiloDirectEligibility.coordinationURL
        XCTAssertEqual(resolve("/api/v2/direct-connections", "https://example.com/silo"),
                       "https://example.com/silo/api/v2/direct-connections")
        XCTAssertEqual(resolve("https://coord.example.net/base/", "https://example.com/silo"),
                       "https://coord.example.net/base")
        XCTAssertNil(resolve("http://coord.example.net/base", "https://example.com"))
        XCTAssertNil(resolve("//evil.example.net/path", "https://example.com"))
        XCTAssertNil(resolve("api/v2/direct-connections", "https://example.com"))
        XCTAssertNil(resolve("https://user:pass@coord.example.net", "https://example.com"))
        XCTAssertNil(resolve("", "https://example.com"))
        XCTAssertNil(resolve(nil, "https://example.com"))
        // Never built on a plain-HTTP address.
        XCTAssertNil(resolve("/api/v2/direct-connections", "http://example.com"))
    }

    func testEnrollmentDecodesItsLease() throws {
        let whole = try JSONDecoder().decode(SiloDirectEnrollment.self, from: Data(
            #"{"ticket":"ticket-value","expires_at":"2030-01-02T03:04:05Z","coordination_url":"/api/v2/direct-connections"}"#.utf8))
        XCTAssertEqual(whole.ticket, "ticket-value")
        XCTAssertEqual(whole.expiresAt.timeIntervalSince1970, 1_893_553_445, accuracy: 0.5)
        let fractional = try JSONDecoder().decode(SiloDirectEnrollment.self, from: Data(
            #"{"ticket":"t","expires_at":"2030-01-02T03:04:05.250Z"}"#.utf8))
        XCTAssertEqual(fractional.expiresAt.timeIntervalSince1970, 1_893_553_445.25, accuracy: 0.01)
        XCTAssertNil(fractional.coordinationURL)
        XCTAssertThrowsError(try JSONDecoder().decode(SiloDirectEnrollment.self, from: Data(
            #"{"ticket":"t","expires_at":"soon"}"#.utf8)))
    }

    func testRenewalAndRetryTiming() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        // Half of what is left of a ten-minute lease.
        XCTAssertEqual(SiloDirectEligibility.renewalDelay(expiresAt: now.addingTimeInterval(600), now: now), 300)
        XCTAssertEqual(SiloDirectEligibility.renewalDelay(expiresAt: now.addingTimeInterval(200), now: now), 100)
        // Never spinning, never sleeping through a lease.
        XCTAssertEqual(SiloDirectEligibility.renewalDelay(expiresAt: now.addingTimeInterval(10), now: now), 5)
        XCTAssertEqual(SiloDirectEligibility.renewalDelay(expiresAt: now.addingTimeInterval(0.5), now: now), 0.25)
        XCTAssertEqual(SiloDirectEligibility.renewalDelay(expiresAt: now.addingTimeInterval(-50), now: now), 0)
        XCTAssertEqual(SiloDirectEligibility.renewalDelay(expiresAt: now.addingTimeInterval(86_400), now: now), 300)

        XCTAssertEqual(SiloDirectEligibility.retryAfter("5"), 5)
        XCTAssertEqual(SiloDirectEligibility.retryAfter(" 30 "), 30)
        XCTAssertEqual(SiloDirectEligibility.retryAfter("0"), 1)
        XCTAssertEqual(SiloDirectEligibility.retryAfter("3600"), 60)
        XCTAssertNil(SiloDirectEligibility.retryAfter(nil))
        XCTAssertNil(SiloDirectEligibility.retryAfter("Wed, 21 Oct 2026 07:28:00 GMT"))
        XCTAssertNil(SiloDirectEligibility.retryAfter("-1"))
    }

    func testNodeKeyShape() {
        XCTAssertTrue(SiloDirectEligibility.isNodeKey(Self.nodeKey))
        XCTAssertFalse(SiloDirectEligibility.isNodeKey("nodekey:" + String(repeating: "0", count: 64)))
        XCTAssertFalse(SiloDirectEligibility.isNodeKey("nodekey:" + String(repeating: "AB", count: 32)))
        XCTAssertFalse(SiloDirectEligibility.isNodeKey("nodekey:abcd"))
        XCTAssertFalse(SiloDirectEligibility.isNodeKey(String(repeating: "ab", count: 32)))
    }

    // MARK: - The switch and the key

    func testTheSwitchIsOnByDefaultAndStaysOnThisDevice() {
        let name = "SiloDirectEligibilityTests." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        let previous = SiloDirectFeature.defaults
        SiloDirectFeature.defaults = suite
        defer {
            SiloDirectFeature.defaults = previous
            UserDefaults().removePersistentDomain(forName: name)
        }
        XCTAssertTrue(SiloDirectFeature.isEnabled)
        suite.set(false, forKey: SiloDirectFeature.defaultsKey)
        XCTAssertFalse(SiloDirectFeature.isEnabled)
        suite.removeObject(forKey: SiloDirectFeature.defaultsKey)
        XCTAssertTrue(SiloDirectFeature.isEnabled)
        // iCloud preference sync never carries a `player.` key.
        XCTAssertFalse(VividCloudPreferencePolicy.isSharedSetting(SiloDirectFeature.defaultsKey))
    }

    func testNodeKeysAreNamedPerServerAndAccountAndNeverByEitherInClear() {
        let first = SiloDirectNodeKeyStore.owner(server: "server-one", account: "user-1")
        XCTAssertEqual(first, SiloDirectNodeKeyStore.owner(server: "server-one", account: "user-1"))
        XCTAssertNotEqual(first, SiloDirectNodeKeyStore.owner(server: "server-one", account: "user-2"))
        XCTAssertNotEqual(first, SiloDirectNodeKeyStore.owner(server: "server-two", account: "user-1"))
        XCTAssertEqual(first.count, 64)
        XCTAssertFalse(first.contains("server-one"))
        XCTAssertFalse(first.contains("user-1"))
        let name = SiloDirectNodeKeyStore.accountName(for: first)
        XCTAssertTrue(name.hasPrefix("vivid.siloDirect.nodeKey.v1."))

        let one = SiloDirectNodeKeyStore.randomKey()
        let two = SiloDirectNodeKeyStore.randomKey()
        XCTAssertEqual(one?.count, 32)
        XCTAssertNotEqual(one, two)
    }

    // MARK: - The engine's formats

    /// The Direct Connections row is offered on a Silo server in a build
    /// that carries the engine, and nowhere else: without the engine it
    /// would do nothing.
    func testTheRowIsOfferedOnlyWhereItCanDoSomething() {
        XCTAssertTrue(SiloDirectFeature.isOffered(provider: .silo, engineIsEmbedded: true))
        XCTAssertFalse(SiloDirectFeature.isOffered(provider: .silo, engineIsEmbedded: false))
        XCTAssertFalse(SiloDirectFeature.isOffered(provider: .emby, engineIsEmbedded: true))
        XCTAssertFalse(SiloDirectFeature.isOffered(provider: .jellyfin, engineIsEmbedded: true))
        if !SiloDirectEngineLoader.isEmbedded { XCTAssertFalse(SiloDirectFeature.isOffered) }
        // The switch itself stays on by default, for the build that has one.
        let name = "SiloDirectRowTests." + UUID().uuidString
        let previous = SiloDirectFeature.defaults
        SiloDirectFeature.defaults = UserDefaults(suiteName: name)!
        defer {
            SiloDirectFeature.defaults = previous
            UserDefaults().removePersistentDomain(forName: name)
        }
        XCTAssertTrue(SiloDirectFeature.isEnabled)
    }

    /// The committed project embeds the framework, so the unit-test host
    /// carries it: carrying it must load nothing. The Go runtime starts only
    /// when an eligible Silo server is about to be used, never at launch.
    ///
    /// The host is the app itself. On a simulator signed in to a Silo server
    /// that offers direct connections it may open the engine during the run,
    /// as it should, so then the test checks what that server had said.
    func testEmbeddedFrameworkIsCarriedButNotLoaded() throws {
        try XCTSkipUnless(SiloDirectEngineLoader.isEmbedded, "This build doesn't embed the framework")
        XCTAssertTrue(SiloDirectEngineProvider.bundled.isAvailable())
        let framework = try XCTUnwrap(Bundle.main.privateFrameworksPath) + "/VDC.framework"
        let files = try FileManager.default.contentsOfDirectory(atPath: framework)
        XCTAssertFalse(files.contains("Headers"), "the build phase leaves the headers out")
        XCTAssertFalse(files.contains("Modules"), "the build phase leaves the module map out")
        XCTAssertTrue(files.contains("PrivacyInfo.xcprivacy"), "the engine's own privacy manifest ships with it")
        // The engine smoke tests load it on purpose when they're given a
        // stand-in server, so this holds only in a run without one.
        let smokeConfig = ProcessInfo.processInfo.environment["VIVID_VDC_SMOKE_CONFIG"] ?? ""
        try XCTSkipUnless(smokeConfig.isEmpty, "The engine smoke tests may have loaded the engine in this run")
        // Read in the reverse of the order that opening the engine sets them,
        // so one the app opens meanwhile can't look like one nobody opened.
        let duration = SiloDirectEngineLoader.loadDurationMs
        let loaded = (0..<_dyld_image_count()).contains { index in
            _dyld_get_image_name(index).map { String(cString: $0).hasSuffix("/VDC.framework/VDC") } ?? false
        }
        guard SiloDirectEngineLoader.hasAttemptedLoad else {
            XCTAssertNil(duration)
            XCTAssertFalse(loaded, "the app doesn't link the engine, so its image isn't in the process")
            return
        }
        // The app's connection goes to "starting" once a server has said yes,
        // and only then opens the engine.
        var history: [String] = []
        if case .array(let lines)? = SiloDirectDiagnostics.shared.snapshot()?["history"] {
            history = lines.compactMap { if case .string(let line) = $0 { line } else { nil } }
        }
        XCTAssertTrue(history.contains { $0.hasSuffix(">starting") },
                      "only a server that offers direct connections opens the engine: \(history)")
    }

    /// Nothing opens the engine as the app launches, whichever server the
    /// simulator is signed in to: none of the app's load commands names it.
    func testTheAppDoesNotLinkTheEngine() {
        let app = "/" + Bundle.main.bundleURL.lastPathComponent + "/"
        let commands: Set<UInt32> = [
            UInt32(LC_LOAD_DYLIB), UInt32(LC_LOAD_WEAK_DYLIB), UInt32(LC_REEXPORT_DYLIB),
            UInt32(LC_LAZY_LOAD_DYLIB), UInt32(LC_LOAD_UPWARD_DYLIB),
        ]
        var linked: [String] = []
        for index in 0..<_dyld_image_count() {
            guard let name = _dyld_get_image_name(index).map({ String(cString: $0) }), name.contains(app),
                  !name.hasSuffix("/VDC.framework/VDC"), let header = _dyld_get_image_header(index) else { continue }
            var command = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
            for _ in 0..<header.pointee.ncmds {
                let load = command.load(as: load_command.self)
                if commands.contains(load.cmd) {
                    let offset = Int(command.load(as: dylib_command.self).dylib.name.offset)
                    linked.append(String(cString: command.advanced(by: offset).assumingMemoryBound(to: CChar.self)))
                }
                command = command.advanced(by: Int(load.cmdsize))
            }
        }
        XCTAssertTrue(linked.contains { $0.contains("UIKit") }, "the app's own load commands were read")
        XCTAssertEqual(linked.filter { $0.contains("VDC") }, [])
    }

    func testAppBuiltWithoutTheFrameworkHasNoEngineAndNeverLoadsOne() throws {
        // A build without the framework (one that doesn't set
        // SILO_DIRECT_ENGINE) has no engine and never reaches dlopen.
        try XCTSkipIf(SiloDirectEngineLoader.isEmbedded, "This build embeds the framework")
        XCTAssertFalse(SiloDirectEngineProvider.bundled.isAvailable())
        if case .failure(let refusal) = SiloDirectEngineLoader.load() {
            XCTAssertEqual(refusal.reason, .noEngine)
        } else {
            XCTFail("There is no engine to load")
        }
        XCTAssertFalse(SiloDirectEngineLoader.hasAttemptedLoad, "dlopen must not run without the framework")
        XCTAssertNil(SiloDirectEngineLoader.loadDurationMs)
    }

    func testStartConfigurationCarriesTheContractAndNothingElse() throws {
        let plan = SiloDirectPlan(
            protocolRevision: "1", coordinationURL: "https://example.com/silo/api/v2/direct-connections",
            apiNodeKey: Self.nodeKey, tlsPin: Self.pin, stunServers: ["stun.example.net:3478"], ackDecimation: true,
            receiveWindowMiB: 16, upstreamHost: "example.com", basePath: "/silo")
        let key = Data(repeating: 9, count: 32)
        let text = try XCTUnwrap(SiloDirectVDCFormat.startConfig(
            SiloDirectEngineConfig(plan: plan, ticket: "ticket-value", privateKey: key, startTimeoutMs: 15_000)))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(object["coordination_url"] as? String, plan.coordinationURL)
        XCTAssertEqual(object["ticket"] as? String, "ticket-value")
        XCTAssertEqual(object["private_key"] as? String, key.base64EncodedString())
        XCTAssertEqual(object["api_node_key"] as? String, Self.nodeKey)
        XCTAssertEqual(object["tls_pin"] as? String, Self.pin)
        XCTAssertEqual(object["stun_servers"] as? [String], ["stun.example.net:3478"])
        XCTAssertEqual(object["upstream_host"] as? String, "example.com")
        XCTAssertEqual(object["base_path"] as? String, "/silo")
        XCTAssertEqual(object["ack_decimation"] as? Bool, true)
        XCTAssertEqual(object["receive_window_mib"] as? Int, 16)
        XCTAssertEqual(object["start_timeout_ms"] as? Int, 15_000)
        // Vivid watches the network itself, and the engine logs nothing.
        XCTAssertEqual(object["static_network"] as? Bool, true)
        XCTAssertEqual(object["debug_log"] as? Bool, false)
        XCTAssertEqual(Set(object.keys), [
            "coordination_url", "ticket", "private_key", "api_node_key", "tls_pin", "stun_servers", "upstream_host",
            "base_path", "ack_decimation", "receive_window_mib", "start_timeout_ms", "static_network", "debug_log",
        ])
    }

    func testGatewayAnswerMustBeALoopbackURLWithASecret() {
        let ok = #"{"port":49152,"token":"0123456789abcdef0123456789abcdef","base_url":"http://127.0.0.1:49152/0123456789abcdef0123456789abcdef","node_key":"nodekey:aa"}"#
        XCTAssertEqual(SiloDirectVDCFormat.gatewayBaseURL(ok), "http://127.0.0.1:49152/0123456789abcdef0123456789abcdef")
        for bad in [
            #"{"base_url":"http://192.168.1.4:49152/secret"}"#,
            #"{"base_url":"https://127.0.0.1:49152/secret"}"#,
            #"{"base_url":"http://127.0.0.1:49152"}"#,
            #"{"base_url":"http://127.0.0.1:49152/"}"#,
            #"{"base_url":"http://127.0.0.1/secret"}"#,
            #"{"port":49152}"#,
            "coordination: timed out",
        ] {
            XCTAssertNil(SiloDirectVDCFormat.gatewayBaseURL(bad), bad)
        }
    }

    // MARK: - Redaction

    func testEndpointsAreKeptOnlyAsAClass() {
        let cases = [
            ("203.0.113.7:41641", "public_ipv4"),
            ("192.168.1.20:41641", "private_ipv4"),
            ("10.1.2.3:1", "private_ipv4"),
            ("172.16.5.5:9", "private_ipv4"),
            ("100.100.1.1:41641", "cgnat_ipv4"),
            ("127.0.0.1:8080", "loopback"),
            ("[2001:db8::7]:41641", "ipv6"),
            ("[fd12:3456::1]:41641", "private_ipv6"),
            ("[fe80::1%en0]:41641", "private_ipv6"),
            ("[::1]:80", "loopback"),
            ("silo.example.com:443", "other"),
            ("", "other"),
        ]
        for (endpoint, expected) in cases {
            XCTAssertEqual(SiloDirectRedactor.endpointClass(endpoint), expected, endpoint)
        }
    }

    func testNoPartOfAnAddressSurvivesHoweverItIsWritten() {
        let addresses = [
            "192.0.2.1", "2001:db8::1", "2001:db8::", "2001:db8:1:2:3:4:5:6", "::ffff:192.0.2.1", "2001:db8::192.0.2.1",
            "fe80::1%en0",
        ]
        let shapes = [
            "dial tcp @: refused", "write tcp @->@: write: broken pipe", "lookup on @", "at @.", "closed.@", "...@...",
            "@:443", "@:443: refused", "@:443:x", "@.443", "[@]", "[@]:443", "[@]:443: refused", "write tcp [@]:5->[@]:443: write",
            "@,@", "@:443,@:443: refused", "[@ @:443]", "@:443:@:443", "@|@:443|", "@:443-@:443",
            "/@/", "//@/a", "@/24", "(@)", "<@>", "{@:443}", "\"@:443\"", "addr=@",
            "peer:@", "udp6:@", "peer3:@:443", "3:1:@:443", "tcp @:reset", "12:34:56 @:443: refused",
        ]
        for shape in shapes {
            for address in addresses {
                let raw = shape.replacingOccurrences(of: "@", with: address)
                let scrubbed = SiloDirectRedactor.scrub(raw, maxLength: 1_000)
                XCTAssertTrue(scrubbed.contains("[ip"), "\(raw) became \(scrubbed)")
                for part in ["192", "0.2", ".2.1", "2001", "db8", "ffff", "fe80", "::", "5:6"] {
                    XCTAssertFalse(scrubbed.contains(part), "\(part) of \(raw) survived in: \(scrubbed)")
                }
            }
        }
        for (raw, scrubbed) in [
            ("192.0.2.1.fe80::1%en0", "[ip].[ip6]"), ("192.0.2.1:198.51.100.7:443: write", "[ip]:[ip]: write"),
            ("2001:db8::1:54321: write", "[ip6]: write"),
            ("fe80::1%en0:443: refused", "[ip6]: refused"),
            // Cut short by the engine's own limit.
            ("peers: 192.0.2.1:443 198.51...", "peers: [ip] [ip]..."), ("peers: 198.51.100....", "peers: [ip]..."),
            ("peers: 2001:db...", "peers: [ip]..."), ("peer:198.51...", "peer:[ip]..."), ("udp6:2001:db...", "udp6:[ip]..."),
        ] {
            XCTAssertEqual(SiloDirectRedactor.scrub(raw), scrubbed)
        }
        XCTAssertEqual(
            SiloDirectRedactor.scrub("write tcp 192.0.2.1:50000->192.0.2.2:443: write: broken pipe"),
            "write tcp [ip]->[ip]: write: broken pipe")
    }

    func testOrdinaryEngineTextStaysReadable() {
        for text in [
            "at 12:34:56 done", "[12:34:56] done", "12:34:56.789 retry", "9:05:07: retry", "2026-12-24T12:34:56Z",
            "engine 1.2.3 build 45", "go1.24.1", "v1.98.0-t123", "libmpv 0.41.0", "line:12:34: failed",
            "coordination_unreachable op=registration ms=999", "error 401: refused",
        ] {
            XCTAssertEqual(SiloDirectRedactor.scrub(text), text)
        }
    }

    func testEngineTextIsScrubbedOfKeysAddressesAndHosts() {
        let secret = "0123456789abcdef0123456789abcdef"
        let ticket = "eyJhY2NvdW50IjoiYSIsImRldmljZSI6ImQifQ.c2lnbmF0dXJlLXZhbHVlLWhlcmU"
        let raw = """
        registration: Post "https://silo.example.com/silo/api/v2/direct-connections/registration": dial tcp 198.51.100.4:443: \
        connect: refused; peer nodekey:\(String(repeating: "ab", count: 32)) at [2001:db8::7]:41641 via stun.example.net:3478 \
        ticket=\(ticket) gateway http://127.0.0.1:49152/\(secret)/api/v2/stream/abc Authorization: Bearer abc.def.ghi
        """
        let scrubbed = SiloDirectRedactor.scrub(raw, maxLength: 1_000)
        for forbidden in ["silo.example.com", "198.51.100.4", "2001:db8", "stun.example.net", secret, ticket,
                          String(repeating: "ab", count: 32), "abc.def.ghi"] {
            XCTAssertFalse(scrubbed.contains(forbidden), "\(forbidden) survived in: \(scrubbed)")
        }
        // Compressed, scoped and IPv4-tailed IPv6 addresses leave nothing.
        for address in ["2a02::1234", "2001:db8:1:2:3:4:5::", "[fe80::1%en0]:3478", "fe80::1%en0", "::ffff:192.0.2.1", "[2001:db8::7%utun3]"] {
            let line = SiloDirectRedactor.scrub("peer \(address) unreachable")
            XCTAssertEqual(line, "peer [ip6] unreachable", address)
        }
        // A host written with capitals is a host all the same.
        let capitals = SiloDirectRedactor.scrub("dial STUN.Example.NET:3478 and Coord.Example.Org failed")
        XCTAssertFalse(capitals.lowercased().contains("example"), capitals)
        XCTAssertTrue(capitals.contains("failed"))
        XCTAssertTrue(scrubbed.contains("registration"))
        XCTAssertTrue(scrubbed.contains("refused"))
        XCTAssertLessThanOrEqual(SiloDirectRedactor.scrub(String(repeating: "word ", count: 200)).count, 200)
        // The app's own log redactor already drops a gateway URL whole.
        XCTAssertFalse(MediaLogRedactor.sanitize("open http://127.0.0.1:49152/\(secret)/api/v2/stream/abc failed").contains(secret))
        // So does the trail's, port included, and Lucid's own log lines are
        // reduced to fixed labels, so a URL in one never leaves the player.
        let trail = DiagLog.sanitizedText("stream open http://127.0.0.1:49152/\(secret)/api/v2/stream/abc failed", maxLength: 512)
        XCTAssertFalse(trail.contains(secret), trail)
        XCTAssertFalse(trail.contains("49152"), trail)
        #if os(iOS) || os(tvOS)
        for prefix in ["ffmpeg", "stream", "demux", "lavf", "cplayer", "ao/avfoundation"] {
            let fields = LucidLogDiagnostics.fields(from: [
                "prefix": prefix, "level": "error",
                "text": "http: HTTP error 421 Misdirected Request opening http://127.0.0.1:49152/\(secret)/api/v2/stream/abc",
            ])
            XCTAssertFalse(fields?.contains(secret) ?? false, prefix)
            XCTAssertFalse(fields?.contains("127.0.0.1") ?? false, prefix)
        }
        #endif
    }

    func testDiagnosticsSectionSaysEverythingAndLeaksNothing() throws {
        let name = "SiloDirectEligibilityTests." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        let previous = SiloDirectFeature.defaults
        SiloDirectFeature.defaults = suite
        defer {
            SiloDirectFeature.defaults = previous
            UserDefaults().removePersistentDomain(forName: name)
        }
        let diagnostics = SiloDirectDiagnostics()
        // Nothing at all until the direct path has come up in some way, so
        // Emby and Jellyfin reports are unchanged.
        XCTAssertNil(diagnostics.snapshot())
        diagnostics.playbackStarted(requested: false, plan: "regular")
        XCTAssertNil(diagnostics.snapshot())
        XCTAssertNil(diagnostics.latestPlaybackUsedDirect)

        // A device where direct never got as far as the server says why in
        // three values, and the same state reported again writes nothing.
        let idle = SiloDirectDiagnostics()
        idle.transition(to: "ineligible", reason: .httpAddress)
        idle.transition(to: "ineligible", reason: .httpAddress)
        idle.playbackStarted(requested: false, plan: "regular")
        XCTAssertEqual(idle.transitionCountForTesting, 1)
        XCTAssertEqual(idle.snapshot(), [
            "row": .string("on"), "state": .string("ineligible"), "eligible": .bool(false), "reason": .string("http_address"),
        ])

        let secret = "0123456789abcdef0123456789abcdef"
        diagnostics.transition(to: "starting", reason: nil)
        diagnostics.capabilityRead(try capability(), httpStatus: 200)
        diagnostics.engineAvailability(embedded: true)
        diagnostics.engineLoaded(
            version: SiloDirectEngineVersion(vdc: "1.0.0", api: 1, statusSchema: 1, protocolRevisions: ["1"]), loadMs: 42)
        diagnostics.enrolled(renewal: false, leaseSeconds: 600, keyStored: true)
        diagnostics.engineStarting(receiveWindowMiB: 16)
        diagnostics.engineGatewayUp(afterMs: 900)
        diagnostics.engineReady(afterMs: 2_400)
        diagnostics.transition(to: "ready", reason: nil)
        diagnostics.engineStatus(SiloDirectVDCFormat.status(
            #"{"schema":1,"state":"running","ready":true,"path":"direct","via":"direct","endpoint":"203.0.113.7:41641","endpoint_scope":"public","gateway":{"port":49152,"listening":true,"requests":3,"active":1},"error":{"code":26,"name":"signal_failed","message":"signal_failed: dial silo.example.com:443 ticket=abc.def gateway http://127.0.0.1:49152/\#(secret)/x"},"last_event_seq":1}"#))
        diagnostics.engineEvents(SiloDirectVDCFormat.events(
            #"{"events":[{"seq":1,"time_ms":1,"type":"path_change","path":"direct","via":"direct","endpoint":"203.0.113.7:41641","detail":"peer 203.0.113.7:41641 via stun.example.net:3478"}],"last_seq":1,"dropped":0,"capacity":200}"#).events)
        diagnostics.playbackStarted(requested: true, plan: "direct")
        XCTAssertEqual(diagnostics.latestPlaybackUsedDirect, true)
        diagnostics.playbackLeftDirect(reason: .stalled, classification: "direct_path_stalled")
        diagnostics.enrollmentFailed(renewal: true, status: 503, code: "dependency_unavailable")
        diagnostics.transition(to: "cooling_down", reason: .stalled, failures: 1, cooldownSeconds: 60, isFailure: true)

        let section = try XCTUnwrap(diagnostics.snapshot())
        XCTAssertEqual(section["row"], .string("on"))
        XCTAssertEqual(section["state"], .string("cooling_down"))
        XCTAssertEqual(section["reason"], .string("stalled"))
        XCTAssertEqual(section["eligible"], .bool(false))
        XCTAssertEqual(section["failures"], .int(1))
        XCTAssertEqual(section["cooldown_s"], .int(60))
        guard case .object(let capability)? = section["capability"], case .object(let enrollment)? = section["enrollment"],
              case .object(let engine)? = section["engine"], case .object(let playback)? = section["playback"],
              case .array(let history)? = section["history"], case .array(let events)? = section["engine_events"] else {
            return XCTFail("Missing a part of the section: \(section.keys.sorted())")
        }
        XCTAssertEqual(capability["state"], .string("available"))
        XCTAssertEqual(capability["allowed"], .bool(true))
        XCTAssertEqual(capability["protocol_revision"], .string("1"))
        XCTAssertEqual(capability["host_state"], .string("available"))
        XCTAssertEqual(enrollment["state"], .string("failed"))
        XCTAssertEqual(enrollment["last_status"], .int(503))
        XCTAssertEqual(enrollment["last_error_code"], .string("dependency_unavailable"))
        XCTAssertEqual(enrollment["enrollments"], .int(1))
        // Nothing made from the key is kept: it would be the same in every
        // report, which would link them.
        XCTAssertEqual(Set(enrollment.keys), [
            "state", "enrollments", "renewals", "failures", "last_status", "last_error_code", "lease_s", "key_stored",
        ])
        XCTAssertEqual(engine["loaded"], .bool(true))
        XCTAssertEqual(engine["load_ms"], .int(42))
        XCTAssertEqual(engine["ready_ms"], .int(2_400))
        XCTAssertEqual(engine["gateway_ms"], .int(900))
        XCTAssertEqual(engine["path"], .string("direct"))
        XCTAssertEqual(engine["endpoint_class"], .string("public_ipv4"))
        XCTAssertEqual(engine["requests"], .int(3))
        XCTAssertEqual(engine["receive_window_mib"], .int(16))
        XCTAssertEqual(playback["requested"], .bool(true))
        XCTAssertEqual(playback["plan"], .string("direct"))
        XCTAssertEqual(playback["used_direct"], .bool(true))
        XCTAssertEqual(playback["fallback_reason"], .string("stalled"))
        XCTAssertEqual(playback["fallback_classification"], .string("direct_path_stalled"))
        XCTAssertNotNil(playback["fallback_after_ms"])
        XCTAssertEqual(history.count, 3)
        XCTAssertEqual(events.count, 1)

        // The row's state is read live.
        suite.set(false, forKey: SiloDirectFeature.defaultsKey)
        XCTAssertEqual(diagnostics.snapshot()?["row"], .string("off"))

        // Nothing secret or identifying is anywhere in what would be sent.
        let encoded = String(data: try JSONEncoder().encode(section), encoding: .utf8) ?? ""
        for forbidden in [secret, "203.0.113.7", "silo.example.com",
                          "stun.example.net", "abc.def", "127.0.0.1:49152", Self.pin, Self.nodeKey] {
            XCTAssertFalse(encoded.contains(forbidden), "\(forbidden) leaked into: \(encoded)")
        }
    }

    /// A record of a direct connection that was used and then lost, as the
    /// two reports below would find it.
    private func usedDirectRecord() -> SiloDirectDiagnostics {
        let diagnostics = SiloDirectDiagnostics()
        diagnostics.transition(to: "starting", reason: nil)
        diagnostics.capabilityRead(nil, httpStatus: 200)
        diagnostics.transition(to: "ready", reason: nil)
        diagnostics.playbackStarted(requested: true, plan: "direct")
        diagnostics.playbackLeftDirect(reason: .pathLost, classification: nil)
        return diagnostics
    }

    /// N11. A playback failure report on Silo says whether the failing
    /// attempt was on the direct path and carries the direct connection's
    /// record. Emby, Jellyfin and a device that never touched the direct
    /// path get neither key.
    func testAPlaybackFailureReportCarriesTheDirectRecord() throws {
        let diagnostics = usedDirectRecord()
        let details = AppHealthMonitor.playbackFailureDetails(
            reason: "network", playMethod: "direct_play", positionMs: 125_000,
            provider: .silo, directConnection: diagnostics)
        XCTAssertEqual(details["reason"], .string("network"))
        XCTAssertEqual(details["server"], .string("silo"))
        XCTAssertEqual(details["position_min"], .int(2))
        // The playback fell back before it failed, so the failing attempt
        // was on the regular path; the record keeps that it once was direct.
        XCTAssertEqual(details["direct"], .bool(false))
        guard case .object(let section)? = details["direct_connection"] else { return XCTFail("No direct_connection") }
        XCTAssertEqual(Set(section.keys), Set(try XCTUnwrap(diagnostics.snapshot()).keys))
        XCTAssertEqual(section["state"], .string("ready"))
        guard case .object(let playback)? = section["playback"] else { return XCTFail("No playback entry") }
        XCTAssertEqual(playback["used_direct"], .bool(true))
        XCTAssertEqual(playback["fallback_reason"], .string("path_lost"))

        // A failure while still on the direct path says so.
        diagnostics.playbackStarted(requested: true, plan: "direct")
        let onDirect = AppHealthMonitor.playbackFailureDetails(
            reason: "network", playMethod: nil, positionMs: nil, provider: .silo, directConnection: diagnostics)
        XCTAssertEqual(onDirect["direct"], .bool(true))

        // A download played after it leaves no trace of the streaming title.
        diagnostics.playbackStarted(requested: false, plan: nil)
        guard case .object(let afterDownload)? = diagnostics.snapshot()?["playback"] else { return XCTFail("No playback entry") }
        XCTAssertEqual(afterDownload["used_direct"], .bool(false))
        XCTAssertNil(afterDownload["plan"])

        // An attempt that asked for the direct path and was given the
        // regular one says so.
        diagnostics.playbackStarted(requested: true, plan: "regular")
        let declined = AppHealthMonitor.playbackFailureDetails(
            reason: "decode", playMethod: nil, positionMs: nil, provider: .silo, directConnection: diagnostics)
        XCTAssertEqual(declined["direct"], .bool(false))
        XCTAssertNotNil(declined["direct_connection"])

        for provider in [MediaServerProvider.emby, .jellyfin] {
            let other = AppHealthMonitor.playbackFailureDetails(
                reason: "network", playMethod: nil, positionMs: nil, provider: provider, directConnection: diagnostics)
            XCTAssertEqual(Set(other.keys), ["reason", "server"], provider.rawValue)
        }
        let untouched = AppHealthMonitor.playbackFailureDetails(
            reason: "network", playMethod: nil, positionMs: nil, provider: .silo, directConnection: SiloDirectDiagnostics())
        XCTAssertEqual(Set(untouched.keys), ["reason", "server"])
    }

    /// N11. The latest playback record on Silo carries the same record in
    /// its setup, and it survives being saved and read back.
    @MainActor
    func testTheLatestPlaybackRecordCarriesTheDirectRecord() throws {
        let diagnostics = usedDirectRecord()
        func report(server: MediaServerProvider?) -> PlaybackSessionReport {
            var report = PlaybackSessionReport(
                startedAt: Date(), updatedAt: Date(),
                app: AppHealthAppInfo(version: "1.1", build: "1", os: "iOS 27.0", device: "iPhone19,1"),
                setup: .init(), media: .init(), totals: .init(), timeline: [], notMeasured: [])
            report.setup.serverType = server?.rawValue
            return report
        }
        let accumulator = PlaybackSessionAccumulator(startedAt: 0)

        let silo = PlaybackSessionRecorder.finish(report(server: .silo), accumulator, directConnection: diagnostics)
        let section = try XCTUnwrap(silo.setup.directConnection)
        XCTAssertEqual(Set(section.keys), Set(try XCTUnwrap(diagnostics.snapshot()).keys))
        XCTAssertEqual(section["state"], .string("ready"))
        let saved = try XCTUnwrap(PlaybackSessionRecorder.encode(silo))
        let text = String(data: saved, encoding: .utf8) ?? ""
        XCTAssertTrue(text.contains("path_lost"), text)
        // The numbers are whole seconds old by the time it is read back, so
        // the keys are what is compared.
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        let setup = try XCTUnwrap(object["setup"] as? [String: Any])
        let direct = try XCTUnwrap(setup.first { $0.key.lowercased().replacingOccurrences(of: "_", with: "") == "directconnection" }?.value as? [String: Any])
        XCTAssertEqual(Set(direct.keys), Set(section.keys))

        for server in [MediaServerProvider.emby, .jellyfin, nil] {
            let other = PlaybackSessionRecorder.finish(report(server: server), accumulator, directConnection: diagnostics)
            XCTAssertNil(other.setup.directConnection, server?.rawValue ?? "none")
        }
        let untouched = PlaybackSessionRecorder.finish(
            report(server: .silo), accumulator, directConnection: SiloDirectDiagnostics())
        XCTAssertNil(untouched.setup.directConnection)
    }

    /// Earlier versions saved a fingerprint of the node key, the same in
    /// every report for as long as the key lasted. A record they left on the
    /// device still loads, and comes out without it and otherwise unchanged,
    /// in the latest playback record and in a playback failure report.
    func testASavedRecordComesOutWithoutTheKeyFingerprint() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SiloDirectEligibilityTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fingerprint = "9f86d081"
        func record(fingerprint: String?) -> [String: DiagnosticsJSONValue] {
            var enrollment: [String: DiagnosticsJSONValue] = [
                "state": .string("enrolled"), "enrollments": .int(1), "renewals": .int(2), "last_status": .int(200),
                "lease_s": .int(600), "key_stored": .bool(true),
            ]
            if let fingerprint { enrollment["key_fingerprint"] = .string(fingerprint) }
            return [
                "row": .string("on"), "state": .string("ready"), "eligible": .bool(true),
                "enrollment": .object(enrollment),
                "engine": .object(["state": .string("ready"), "starts": .int(1)]),
                "history": .array([.string("+1s starting>ready")]),
            ]
        }
        // Saved dates are whole seconds, and recent enough to be kept.
        let date = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let app = AppHealthAppInfo(version: "1.1", build: "1", os: "iOS 27.0", device: "iPhone19,1")

        func playback(fingerprint: String?) -> PlaybackSessionReport {
            var report = PlaybackSessionReport(
                startedAt: date, updatedAt: date, app: app,
                setup: .init(), media: .init(), totals: .init(), timeline: [], notMeasured: [])
            report.setup.serverType = "silo"
            report.setup.directConnection = record(fingerprint: fingerprint)
            return report
        }
        let playbackFile = folder.appendingPathComponent("LatestPlayback.json")
        let savedPlayback = try XCTUnwrap(PlaybackSessionRecorder.encode(playback(fingerprint: fingerprint)))
        XCTAssertTrue(String(decoding: savedPlayback, as: UTF8.self).contains(fingerprint))
        try savedPlayback.write(to: playbackFile)
        let loadedPlayback = try XCTUnwrap(PlaybackSessionRecorder.load(from: playbackFile))
        XCTAssertEqual(loadedPlayback, playback(fingerprint: nil))
        let sentPlayback = String(decoding: try XCTUnwrap(PlaybackSessionRecorder.encode(loadedPlayback)), as: UTF8.self)
        XCTAssertFalse(sentPlayback.contains("key_fingerprint"), sentPlayback)

        func failure(fingerprint: String?) -> AppHealthReport {
            AppHealthReport(
                kind: .playbackFailure, source: .app, recordedAt: date, app: app,
                details: [
                    "reason": .string("network"), "server": .string("silo"), "direct": .bool(true),
                    "direct_connection": .object(record(fingerprint: fingerprint)),
                ],
                context: ["phase": .string("playing"), "direct_connection": .string("ready")],
                recentEvents: ["14:13:20.000Z I network/SiloDirect direct engine ready"],
                fingerprintSeed: "saved")
        }
        let reports = folder.appendingPathComponent("HealthReports", isDirectory: true)
        try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        let old = failure(fingerprint: fingerprint)
        let savedFailure = try AppHealthStore.encoder.encode(old)
        XCTAssertTrue(String(decoding: savedFailure, as: UTF8.self).contains(fingerprint))
        try savedFailure.write(to: reports.appendingPathComponent(old.id).appendingPathExtension("json"))
        let store = AppHealthStore(directory: reports, limits: .platformDefault)
        let loadedFailures = store.reports()
        XCTAssertEqual(loadedFailures, [failure(fingerprint: nil)])
        let export = String(decoding: store.exportData(loadedFailures), as: UTF8.self)
        XCTAssertTrue(export.contains("direct_connection"), export)
        XCTAssertFalse(export.contains("key_fingerprint"), export)
        XCTAssertFalse(export.contains(fingerprint), export)
    }

    func testFallbackIsRecordedOncePerPlayback() {
        let diagnostics = SiloDirectDiagnostics()
        diagnostics.playbackStarted(requested: true, plan: "regular")
        XCTAssertEqual(diagnostics.latestPlaybackUsedDirect, false)
        diagnostics.playbackStarted(requested: true, plan: "direct")
        diagnostics.playbackStayedDirect()
        diagnostics.playbackLeftDirect(reason: .startStalled, classification: nil)
        diagnostics.playbackLeftDirect(reason: .playbackFailed, classification: "network_degraded")
        guard case .object(let playback)? = diagnostics.snapshot()?["playback"] else { return XCTFail("No playback entry") }
        XCTAssertEqual(playback["fallback_reason"], .string("start_stalled"), "the first reason is the one that counts")
        XCTAssertEqual(playback["replans_on_direct"], .int(1))
        XCTAssertNil(playback["fallback_classification"])
    }

    func testReasonTokensAreStable() {
        let expected: [SiloDirectReason: String] = [
            .rowOff: "row_off", .noEngine: "no_engine", .serverDisabled: "server_disabled", .notAllowed: "not_allowed",
            .hostUnavailable: "host_unavailable", .unknownRevision: "unknown_revision", .httpAddress: "http_address",
            .localRoute: "local_route", .overlayAddress: "overlay_address", .deviceLimit: "device_limit",
            .engineFailed: "engine_failed", .notConfigured: "not_configured", .serverUnsupported: "server_unsupported",
            .stalled: "stalled", .playbackFailed: "playback_failed", .identityChanged: "identity_changed",
            .engineOpenFailed: "engine_open_failed", .engineSymbolMissing: "engine_symbol_missing",
            .engineAPIMismatch: "engine_api_mismatch", .engineLoadTooEarly: "engine_load_too_early",
            .capabilityChanged: "capability_changed", .leftAfterFailure: "left_after_failure",
            .startInterrupted: "start_interrupted", .ticketRejectedRepeatedly: "ticket_rejected_repeatedly",
        ]
        for (reason, token) in expected {
            XCTAssertEqual(reason.rawValue, token)
        }
    }
}
