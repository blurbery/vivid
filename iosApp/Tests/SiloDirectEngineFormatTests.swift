import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Vivid's reading of the engine's JSON, checked against what the engine
/// itself returned in each state of its own end-to-end test (the `vdc.*`
/// files under `Fixtures/SiloDirect`; see `SOURCE` there).
final class SiloDirectEngineFormatTests: XCTestCase {
    private func fixture(_ name: String, _ ext: String = "json") throws -> String {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "vdc." + name, withExtension: ext),
                                "Missing engine fixture vdc.\(name).\(ext)")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Every port the recorded output names: the gateway's, the engine's
    /// own and the stand-in server's. They differ between recordings, so
    /// they are read from the files rather than written here.
    private func recordedPorts(_ names: [String]) throws -> Set<String> {
        let pattern = try NSRegularExpression(pattern: #"(?:"(?:local_)?port":|127\.0\.0\.1:)(\d{4,5})"#)
        var ports: Set<String> = []
        for name in names {
            let text = try fixture(name)
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let range = Range(match.range(at: 1), in: text) { ports.insert(String(text[range])) }
            }
        }
        XCTAssertFalse(ports.isEmpty, "the recordings name ports")
        return ports
    }

    // MARK: - Version

    func testVersion() throws {
        let version = try XCTUnwrap(SiloDirectVDCFormat.version(try fixture("version")))
        XCTAssertEqual(version.vdc, "1.0.0")
        XCTAssertEqual(version.api, 1)
        XCTAssertEqual(version.statusSchema, 1)
        XCTAssertEqual(version.protocolRevisions, ["1"])
        XCTAssertEqual(version.components["shunpike"], "v0.2.0")
        XCTAssertEqual(version.components["quic_go"], "v0.66.0-shunpike.1")
        XCTAssertEqual(version.components["tailscale"], "v1.106.1-shunpike.1")
        XCTAssertEqual(version.components["go"], "go1.27.4")
        XCTAssertEqual(version.components["build"], "test")
        XCTAssertNil(version.incompatibility)
    }

    func testAnEngineVividCannotReadIsRefused() {
        func version(vdc: String = "1.4.2", api: Int = 1, schema: Int = 1) -> SiloDirectEngineVersion {
            SiloDirectEngineVersion(vdc: vdc, api: api, statusSchema: schema, protocolRevisions: ["1"])
        }
        // The API only grows within a major version: more of it is fine.
        XCTAssertNil(version().incompatibility)
        XCTAssertNil(version(api: 7).incompatibility)
        XCTAssertNotNil(version(vdc: "2.0.0").incompatibility)
        XCTAssertNotNil(version(vdc: "0.9.0").incompatibility)
        XCTAssertNotNil(version(vdc: "banana").incompatibility)
        XCTAssertNotNil(version(api: 0).incompatibility)
        XCTAssertNotNil(version(schema: 2).incompatibility)

        // Not the engine's JSON at all.
        XCTAssertNil(SiloDirectVDCFormat.version("vdc 0.1 shunpike v0.2.0 protocol 1"))
        XCTAssertNil(SiloDirectVDCFormat.version(#"{"vdc":"1.0.0"}"#))
        XCTAssertNil(SiloDirectVDCFormat.version(""))
    }

    // MARK: - Status

    func testStatusOfAReadyEngine() throws {
        let status = SiloDirectVDCFormat.status(try fixture("started-ready.status"))
        XCTAssertEqual(status.state, "running")
        XCTAssertTrue(status.ready)
        XCTAssertEqual(status.path, "direct")
        XCTAssertEqual(status.via, "direct")
        XCTAssertEqual(status.endpointClass, "loopback")
        XCTAssertGreaterThan(try XCTUnwrap(status.timeToFirstReadyMs), 0, "a time, so it differs between recordings")
        XCTAssertEqual(status.timeToDirectMs, 502)
        XCTAssertTrue(status.gatewayListening)
        XCTAssertEqual(status.activeRequests, 0)
        XCTAssertEqual(status.requests, 0)
        XCTAssertNil(status.error)
        XCTAssertTrue(status.isDirect)
        XCTAssertFalse(status.isGatewayClosed)
        XCTAssertEqual(status.transportFailures, 0)
        // The nested counts, by dotted name.
        XCTAssertEqual(status.counters["coordination.registration.attempts"], 3)
        XCTAssertEqual(status.counters["coordination.registration.ok"], 3)
        XCTAssertEqual(status.counters["coordination.registration.last_status"], 204)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(status.counters["coordination.netmap.attempts"]), 1)
        XCTAssertEqual(status.counters["coordination.signal.opens"], 1)
        XCTAssertEqual(status.counters["coordination.signal.connected"], 1)
        XCTAssertEqual(status.counters["coordination.ticket_rejections"], 0)
        XCTAssertEqual(status.counters["gateway.gateway_421"], 0)
        XCTAssertEqual(status.counters["path_changes"], 1)
        XCTAssertEqual(status.counters["udp.udp4_packets"], 0)
        // Ports, the handle and Unix times are not counts and aren't kept.
        for name in status.counters.keys {
            XCTAssertFalse(name.hasSuffix("port"), name)
            XCTAssertFalse(name.hasSuffix("_time_ms"), name)
        }
        XCTAssertNil(status.counters["session"])
        XCTAssertNil(status.counters["time_to_direct_ms"])
    }

    func testStatusAfterAStalledResponse() throws {
        let status = SiloDirectVDCFormat.status(try fixture("stall.status"))
        XCTAssertTrue(status.isDirect, "a stalled response is not a lost path")
        XCTAssertEqual(status.error?.name, "upstream_stall")
        XCTAssertEqual(status.error?.code, SiloDirectEngineCode.upstreamStall)
        XCTAssertEqual(status.counters["gateway.stall_timeouts"], 1)
        XCTAssertEqual(status.counters["gateway.streams_aborted"], 1)
        XCTAssertGreaterThan(status.transportFailures, 0)
    }

    func testStatusWhenTheTicketWasRejected() throws {
        let status = SiloDirectVDCFormat.status(try fixture("ticket-rejected.status"))
        XCTAssertEqual(status.state, "running")
        XCTAssertFalse(status.ready)
        XCTAssertEqual(status.path, "none")
        XCTAssertNil(status.endpointClass)
        XCTAssertFalse(status.isDirect)
        XCTAssertNil(status.timeToDirectMs, "-1 means not yet, never a count of -1")
        XCTAssertGreaterThan(try XCTUnwrap(status.timeToFirstReadyMs), 0, "a time, so it differs between recordings")
        XCTAssertEqual(status.counters["coordination.ticket_rejections"], 4)
        XCTAssertEqual(status.counters["coordination.registration.last_status"], 401)
        XCTAssertEqual(status.counters["coordination.netmap.last_status"], 401)
        XCTAssertEqual(status.counters["gateway.gateway_421"], 1)
        XCTAssertEqual(status.counters["gateway.upstream_421"], 1)
        XCTAssertEqual(status.counters["gateway.path_not_ready"], 1)
        // The engine's last error is whatever came last, here a 421. The
        // rejection is found in the events, never in this text.
        XCTAssertEqual(status.error?.name, "path_not_ready")
        XCTAssertEqual(status.error?.code, 31)
        XCTAssertEqual(status.lastEventSequence, 16)
    }

    /// A wait for the path that ran out replaces the engine's last error.
    /// Its `cause` keeps the failure behind the missing path, and that is
    /// what decides whether the path or the coordination is at fault.
    func testTheCauseOutlivesAReadyTimeout() throws {
        let status = SiloDirectVDCFormat.status(try fixture("ready-timeout-ticket-rejected.status"))
        XCTAssertEqual(status.error?.code, SiloDirectEngineCode.readyTimeout)
        XCTAssertEqual(status.error?.name, "ready_timeout")
        let cause = try XCTUnwrap(status.cause)
        XCTAssertEqual(cause.code, SiloDirectEngineCode.ticketRejected)
        XCTAssertEqual(cause.name, "ticket_rejected")
        XCTAssertEqual(cause.httpStatus, 401)
        XCTAssertEqual(cause.op, "netmap")
        XCTAssertFalse(status.isDirect)

        let page = SiloDirectVDCFormat.events(try fixture("ready-timeout-ticket-rejected.events"))
        let timeout = try XCTUnwrap(page.events.last { $0.type == "ready_timeout" })
        XCTAssertEqual(timeout.cause, "ticket_rejected")
        XCTAssertEqual(timeout.causeCode, SiloDirectEngineCode.ticketRejected)
        XCTAssertTrue(SiloDirectDiagnostics.line(for: timeout).contains("cause=ticket_rejected"))

        // Not the path's fault, by the cause alone and by the events alone.
        XCTAssertEqual(SiloDirectConnection.unreadyStartReason(status: status, events: page.events), .ticketRejected)
        var bare = SiloDirectEngineStatus(ready: false, path: "none", error: status.error, cause: status.cause)
        XCTAssertEqual(SiloDirectConnection.unreadyStartReason(status: bare, events: []), .ticketRejected)
        bare.cause = nil
        XCTAssertEqual(SiloDirectConnection.unreadyStartReason(status: bare, events: [timeout]), .ticketRejected)
        XCTAssertEqual(SiloDirectConnection.unreadyStartReason(status: bare, events: []), .notReady)

        // Signalling that fails is the cause after the server was killed,
        // and its text names no address.
        let killed = SiloDirectVDCFormat.status(try fixture("server-killed.status"))
        XCTAssertEqual(killed.error?.name, "ready_timeout")
        XCTAssertEqual(killed.cause?.name, "signal_failed")
        XCTAssertEqual(killed.cause?.op, "signal")
        XCTAssertFalse(killed.cause?.message.contains("127.0.0.1") ?? true)
        XCTAssertFalse(killed.cause?.message.lowercased().contains("https://") ?? true)
        XCTAssertEqual(SiloDirectConnection.unreadyStartReason(status: killed, events: []), .coordinationFailed)
        // A healthy engine and one whose stream merely stalled name none.
        XCTAssertNil(SiloDirectVDCFormat.status(try fixture("started-ready.status")).cause)
        XCTAssertNil(SiloDirectVDCFormat.status(try fixture("stall.status")).cause)
    }

    func testStatusAfterTheServerWasKilled() throws {
        let status = SiloDirectVDCFormat.status(try fixture("server-killed.status"))
        XCTAssertFalse(status.isDirect)
        XCTAssertEqual(status.path, "none")
        XCTAssertEqual(status.counters["gateway.path_lost"], 1)
        XCTAssertEqual(status.counters["gateway.streams_aborted"], 2)
        XCTAssertEqual(status.counters["gateway.gateway_421"], 2)
        XCTAssertEqual(status.counters["coordination.signal.failed"], 25)
        XCTAssertEqual(status.counters["coordination.signal.connected"], 0)
        XCTAssertEqual(status.counters["coordination.registration.failed"], 3)
        XCTAssertEqual(status.counters["reconnects"], 1)
        XCTAssertEqual(status.transportFailures, 5)
        XCTAssertEqual(status.error?.name, "ready_timeout")
    }

    func testStatusOfAClosedGatewayAndAStoppedSession() throws {
        let closed = SiloDirectVDCFormat.status(try fixture("gateway-closed.status"))
        XCTAssertEqual(closed.state, "gateway_closed")
        XCTAssertTrue(closed.isGatewayClosed)
        XCTAssertFalse(closed.gatewayListening)
        XCTAssertFalse(closed.isDirect)
        XCTAssertEqual(closed.path, "none")
        XCTAssertEqual(closed.error?.code, SiloDirectEngineCode.gatewayClosed)
        XCTAssertEqual(closed.error?.name, "gateway_closed")
        XCTAssertFalse(closed.error?.message.contains("127.0.0.1") ?? true, "addresses are scrubbed out of messages")

        // `{}`: a handle the engine no longer has.
        let gone = SiloDirectVDCFormat.status(try fixture("after-stop.status"))
        XCTAssertEqual(gone.state, "unknown")
        XCTAssertFalse(gone.isDirect)
        XCTAssertFalse(gone.ready)
        XCTAssertEqual(SiloDirectVDCFormat.status("not json").state, "unknown")
        // The process's own status has no session state either.
        XCTAssertEqual(SiloDirectVDCFormat.status(try fixture("started-ready.status0")).state, "unknown")
    }

    // MARK: - Events

    func testEventsOfAReadyEngine() throws {
        let page = SiloDirectVDCFormat.events(try fixture("started-ready.events"))
        XCTAssertEqual(page.dropped, 0)
        XCTAssertEqual(page.lastSequence, UInt64(page.events.count))
        XCTAssertEqual(page.events.map(\.sequence), page.events.indices.map { UInt64($0 + 1) })
        XCTAssertTrue(page.events.map(\.type).starts(with: ["coordination_ok", "start", "signal_open", "coordination_ok", "path_change", "ready"]))
        let ready = try XCTUnwrap(page.events.first { $0.type == "ready" })
        XCTAssertEqual(ready.path, "direct")
        XCTAssertEqual(ready.endpointClass, "loopback", "the peer's address is kept as its class only")
        XCTAssertNotNil(ready.elapsedMs)
        let registration = try XCTUnwrap(page.events.first { $0.type == "coordination_ok" && $0.op == "registration" })
        XCTAssertEqual(registration.httpStatus, 204)
        XCTAssertFalse(page.events.contains(where: \.isTicketRejection))
        XCTAssertFalse(page.events.contains(where: \.isGatewayClosed))
    }

    func testTicketRejectionIsReadFromEventsWithItsSequence() throws {
        let page = SiloDirectVDCFormat.events(try fixture("ticket-rejected.events"))
        let rejections = page.events.filter(\.isTicketRejection)
        XCTAssertEqual(rejections.map(\.sequence), [13, 15])
        XCTAssertEqual(rejections.map(\.op), ["registration", "netmap"])
        XCTAssertEqual(rejections.map(\.httpStatus), [401, 401])
        XCTAssertEqual(rejections.map(\.code), [24, 24])
        XCTAssertEqual(rejections.map(\.error), ["ticket_rejected", "ticket_rejected"])
        XCTAssertEqual(page.lastSequence, 16)
        // A 421 the gateway made has a code; one the server sent has none.
        let made = try XCTUnwrap(page.events.last { $0.type == "gateway_421" })
        XCTAssertEqual(made.error, "path_not_ready")
        XCTAssertEqual(made.httpStatus, 421)
        let sent = try XCTUnwrap(page.events.first { $0.type == "gateway_421" })
        XCTAssertNil(sent.code)
        XCTAssertEqual(sent.op, "upstream")
        // Repeats within two seconds arrive as one event with a count.
        XCTAssertEqual(page.events.first { $0.type == "gateway_forbidden" }?.count, 3)
    }

    func testEventsAfterTheServerWasKilled() throws {
        let page = SiloDirectVDCFormat.events(try fixture("server-killed.events"))
        XCTAssertEqual(page.events.count, 30)
        let lost = try XCTUnwrap(page.events.first { $0.error == "path_lost" })
        XCTAssertEqual(lost.type, "gateway_stream_aborted")
        XCTAssertEqual(lost.code, SiloDirectEngineCode.pathLost)
        XCTAssertEqual(lost.bytes, 272_623)
        XCTAssertEqual(page.events.first { $0.error == "upstream_stall" }?.code, SiloDirectEngineCode.upstreamStall)
        XCTAssertEqual(page.events.filter { $0.type == "path_change" }.map(\.path), ["direct", "none", "direct", "none"])
        XCTAssertTrue(page.events.contains { $0.type == "ticket_updated" })
        XCTAssertTrue(page.events.contains { $0.type == "coordination_error" && $0.error == "coordination_unreachable" })
        XCTAssertTrue(page.events.contains { $0.type == "signal_error" && $0.error == "signal_failed" })

        // Nothing that identifies a network or a server survives: no
        // address, no port, no URL.
        let ports = try recordedPorts(["server-killed.events", "server-killed.status"])
        for event in page.events {
            let line = SiloDirectDiagnostics.line(for: event)
            XCTAssertFalse(line.contains("127.0.0.1"), line)
            for port in ports { XCTAssertFalse(line.contains(port), line) }
            XCTAssertFalse(line.lowercased().contains("https://"), line)
        }
        let line = SiloDirectDiagnostics.line(for: lost)
        XCTAssertTrue(line.hasPrefix("#28 gateway_stream_aborted path_lost op=get bytes=272623"), line)
    }

    func testAClosedGatewayIsAnEvent() throws {
        let page = SiloDirectVDCFormat.events(try fixture("gateway-closed.events"))
        let closed = try XCTUnwrap(page.events.last)
        XCTAssertTrue(closed.isGatewayClosed)
        XCTAssertEqual(closed.type, "gateway_closed")
        XCTAssertEqual(closed.sequence, page.lastSequence)
        XCTAssertGreaterThan(closed.sequence, 1)
        XCTAssertFalse(closed.detail?.contains("127.0.0.1") ?? true)
    }

    func testEventsAreReadFromWhereTheLastReadEnded() {
        let page = SiloDirectVDCFormat.events(
            #"{"events":[{"seq":41,"time_ms":1,"type":"ready"},{"seq":42,"time_ms":2,"type":"something_new","novel":{"a":1}},{"time_ms":3,"type":"no_seq"},{"seq":43}],"last_seq":43,"dropped":7,"capacity":200}"#)
        // An event type Vivid doesn't know is kept as it is; one without a
        // sequence or a type is not an event.
        XCTAssertEqual(page.events.map(\.sequence), [41, 42])
        XCTAssertEqual(page.events.map(\.type), ["ready", "something_new"])
        XCTAssertEqual(page.lastSequence, 43)
        XCTAssertEqual(page.dropped, 7)
        XCTAssertEqual(SiloDirectVDCFormat.events("").lastSequence, 0)
        XCTAssertTrue(SiloDirectVDCFormat.events("[]").events.isEmpty)
    }

    // MARK: - Failed starts

    func testAStartTheServerRefusedTheTicketFor() throws {
        let error = SiloDirectVDCFormat.startError(try fixture("start-failed-ticket-rejected.last_start_error"))
        XCTAssertEqual(error.code, "ticket_rejected")
        XCTAssertEqual(error.number, SiloDirectEngineCode.ticketRejected)
        XCTAssertEqual(error.httpStatus, 401)
        XCTAssertTrue(error.isTicketRejection)

        // The process's ring holds the failed session's own events.
        let ring = SiloDirectVDCFormat.events(try fixture("start-failed-ticket-rejected.events0"))
        XCTAssertEqual(ring.events.map(\.type), ["ticket_rejected", "start_failed"])
        XCTAssertEqual(ring.events.last?.httpStatus, 401)
        XCTAssertEqual(ring.events.last?.error, "ticket_rejected")

        // The text the start returned is for people, and isn't an error
        // Vivid reads anything from.
        let text = try fixture("start-failed-ticket-rejected.start", "txt")
        XCTAssertEqual(SiloDirectVDCFormat.startError(text).code, "internal")
        XCTAssertFalse(SiloDirectVDCFormat.startError(text).isTicketRejection)
    }

    func testAStartThatCouldNotReachCoordination() throws {
        let error = SiloDirectVDCFormat.startError(try fixture("start-failed-unreachable.last_start_error"))
        XCTAssertEqual(error.code, "coordination_unreachable")
        XCTAssertEqual(error.number, SiloDirectEngineCode.coordinationUnreachable)
        XCTAssertNil(error.httpStatus)
        XCTAssertFalse(error.isTicketRejection)
        XCTAssertTrue(SiloDirectEngineCode.coordination.contains(error.number))
        XCTAssertFalse(error.message.contains("127.0.0.1"), error.message)
        for port in try recordedPorts(["start-failed-unreachable.last_start_error"]) {
            XCTAssertFalse(error.message.contains(port), error.message)
        }

        let ring = SiloDirectVDCFormat.events(try fixture("start-failed-unreachable.events0"))
        XCTAssertEqual(ring.events.last?.type, "start_failed")
        XCTAssertEqual(ring.events.last?.error, "coordination_unreachable")
        XCTAssertTrue(ring.events.contains { $0.type == "panic_recovered" }, "the ring outlives sessions")

        // No start has failed yet: `null`.
        XCTAssertEqual(SiloDirectVDCFormat.startError("null").code, "internal")
        // The engine keeps the last failed start for the life of the
        // process, so a later session that is ready still reports it.
        let kept = SiloDirectVDCFormat.startError(try fixture("started-ready.last_start_error"))
        XCTAssertEqual(kept.code, "ticket_rejected")
        // A 403 is a refused ticket too.
        XCTAssertTrue(SiloDirectVDCFormat.startError(#"{"code":22,"name":"coordination_status","message":"x","http_status":403}"#).isTicketRejection)
    }

    func testTheProcessRingAfterAStop() throws {
        let ring = SiloDirectVDCFormat.events(try fixture("after-stop.events0"))
        XCTAssertTrue(ring.events.contains { $0.type == "stop" })
        XCTAssertEqual(ring.lastSequence, ring.events.last?.sequence)
    }

    // MARK: - What a report gets

    /// The whole record built from the engine's own output for a server
    /// killed mid-stream, with nothing in it that identifies the network.
    func testDiagnosticsFromRealEngineOutput() throws {
        let diagnostics = SiloDirectDiagnostics()
        diagnostics.transition(to: "starting", reason: nil)
        diagnostics.engineLoaded(version: try XCTUnwrap(SiloDirectVDCFormat.version(try fixture("version"))), loadMs: 12)
        diagnostics.engineStarting(receiveWindowMiB: 16)
        diagnostics.engineStatus(SiloDirectVDCFormat.status(try fixture("server-killed.status")))
        diagnostics.engineEvents(SiloDirectVDCFormat.events(try fixture("server-killed.events")).events)
        var failed = SiloDirectVDCFormat.startError(try fixture("start-failed-unreachable.last_start_error"))
        failed.events = SiloDirectVDCFormat.events(try fixture("start-failed-ticket-rejected.events0")).events
        diagnostics.engineStartFailed(failed)

        let section = try XCTUnwrap(diagnostics.snapshot())
        guard case .object(let engine)? = section["engine"], case .object(let version)? = engine["version"],
              case .object(let counters)? = engine["counters"], case .object(let lastError)? = engine["last_error"],
              case .array(let events)? = section["engine_events"] else {
            return XCTFail("Missing a part of the engine record: \(section.keys.sorted())")
        }
        XCTAssertEqual(version["vdc"], .string("1.0.0"))
        XCTAssertEqual(version["api"], .int(1))
        XCTAssertEqual(version["status_schema"], .int(1))
        XCTAssertEqual(version["protocol_revisions"], .array([.string("1")]))
        XCTAssertEqual(version["shunpike"], .string("v0.2.0"))
        XCTAssertEqual(engine["engine_state"], .string("running"))
        XCTAssertEqual(engine["path"], .string("none"))
        XCTAssertEqual(engine["path_ready"], .bool(false))
        guard case .int(let firstReady)? = engine["engine_first_ready_ms"] else { return XCTFail("No time to first ready") }
        XCTAssertGreaterThan(firstReady, 0)
        XCTAssertEqual(engine["requests"], .int(16))
        XCTAssertEqual(lastError["name"], .string("ready_timeout"))
        XCTAssertEqual(lastError["code"], .int(30))
        guard case .object(let cause)? = engine["cause"] else { return XCTFail("No cause on the record") }
        XCTAssertEqual(cause["name"], .string("signal_failed"))
        XCTAssertEqual(cause["op"], .string("signal"))
        XCTAssertEqual(counters["gateway.gateway_421"], .int(2))
        XCTAssertEqual(counters["gateway.path_lost"], .int(1))
        XCTAssertEqual(counters["gateway.stall_timeouts"], .int(1))
        XCTAssertEqual(counters["gateway.header_timeouts"], .int(0))
        XCTAssertEqual(counters["coordination.ticket_rejections"], .int(4))
        guard case .int(let registrations)? = counters["coordination.registration.attempts"] else { return XCTFail("No attempts") }
        XCTAssertGreaterThan(registrations, 3, "more attempts than failures")
        XCTAssertEqual(counters["coordination.registration.failed"], .int(3))
        XCTAssertEqual(counters["coordination.netmap.last_status"], .int(0))
        XCTAssertEqual(counters["coordination.signal.failed"], .int(25))
        XCTAssertEqual(engine["start_error_code"], .string("coordination_unreachable"))
        // The last events of the session, then the failed start's own.
        XCTAssertEqual(events.count, 32)
        guard case .string(let last)? = events.last else { return XCTFail("No last event") }
        XCTAssertTrue(last.hasPrefix("start #2 start_failed ticket_rejected http=401 ms="), last)
        XCTAssertTrue(last.hasSuffix(" registration: HTTP 401"), last)

        let encoded = String(data: try JSONEncoder().encode(section), encoding: .utf8) ?? ""
        let ports = try recordedPorts(["server-killed.events", "server-killed.status", "start-failed-ticket-rejected.events0",
                                       "start-failed-unreachable.last_start_error"])
        for forbidden in ["127.0.0.1", "https:"] + ports.sorted() {
            XCTAssertFalse(encoded.contains(forbidden), "\(forbidden) leaked into: \(encoded)")
        }
    }
}
