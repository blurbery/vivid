import Foundation
import Network

// Silo's direct connections, as Vivid reads them: the capability document,
// the enrollment answer, the reasons a server or address can't use the
// direct path, and the rules that decide it. Nothing here sends a request or
// touches the engine.

/// Why Vivid isn't using, or has stopped using, the direct path. The raw
/// values are stable tokens: they're written to diagnostics and compared
/// across builds, so they never change.
enum SiloDirectReason: String, Equatable, Sendable {
    // The switch, the account and the address.
    case rowOff = "row_off"
    case notSilo = "not_silo"
    case signedOut = "signed_out"
    case noProfile = "no_profile"
    case v1Server = "v1_server"
    case invalidAddress = "invalid_address"
    case httpAddress = "http_address"
    case localRoute = "local_route"
    case overlayAddress = "overlay_address"

    // What the server's capability document says.
    case serverUnsupported = "server_unsupported"
    case serverDisabled = "server_disabled"
    case notConfigured = "not_configured"
    case unknownState = "unknown_state"
    case notAllowed = "not_allowed"
    case hostUnavailable = "host_unavailable"
    case unknownRevision = "unknown_revision"
    case invalidCapability = "invalid_capability"
    case capabilityFailed = "capability_failed"
    case capabilityChanged = "capability_changed"

    // The engine.
    /// The build doesn't carry the framework.
    case noEngine = "no_engine"
    /// `dlopen` refused the framework.
    case engineOpenFailed = "engine_open_failed"
    /// The framework opened but lacks a function Vivid needs.
    case engineSymbolMissing = "engine_symbol_missing"
    /// The framework opened but doesn't answer as an engine Vivid knows.
    case engineAPIMismatch = "engine_api_mismatch"
    /// Asked for before crash capture had installed its handlers.
    case engineLoadTooEarly = "engine_load_too_early"
    case engineFailed = "engine_failed"
    case engineStopped = "engine_stopped"
    /// The engine couldn't reach, or was turned away by, the coordination
    /// service when it started.
    case coordinationFailed = "coordination_failed"
    /// The gateway stopped listening (the system can reclaim a suspended
    /// app's sockets): the engine is restarted.
    case gatewayClosed = "gateway_closed"
    case startTimeout = "start_timeout"
    /// The app was suspended while the engine waited for its first path.
    case startInterrupted = "start_interrupted"
    case notReady = "not_ready"
    case keyUnavailable = "key_unavailable"

    // Enrollment.
    case deviceLimit = "device_limit"
    case nodeKeyConflict = "node_key_conflict"
    case sessionExpired = "session_expired"
    case enrollRefused = "enroll_refused"
    case enrollFailed = "enroll_failed"
    case leaseExpired = "lease_expired"
    case ticketRejected = "ticket_rejected"
    /// New enrollments kept being accepted and their tickets refused.
    case ticketRejectedRepeatedly = "ticket_rejected_repeatedly"

    // Playback and lifetime.
    case playbackFailed = "playback_failed"
    /// A failure with nothing to show the path caused it: the title moved to
    /// the regular path, and the engine was left alone.
    case leftAfterFailure = "left_after_failure"
    case stalled = "stalled"
    case startStalled = "start_stalled"
    case pathLost = "path_lost"
    case idle = "idle"
    case background = "background"
    case signOut = "sign_out"
    case identityChanged = "identity_changed"
    case repeatedFailures = "repeated_failures"
}

/// The account, viewing profile and address one engine was started for. A
/// gateway is only ever handed to a playback whose own context equals it.
struct SiloDirectContext: Equatable, Sendable {
    let identity: RefreshAccountIdentity
    let profileId: String
    /// The address in use, normalised: what API calls go to, and what the
    /// plan's relative URLs would be resolved against.
    let route: String
}

/// The loopback gateway of a running engine. `baseURL` is
/// `http://127.0.0.1:<port>/<secret>`; the secret never leaves the process
/// and is never logged.
struct SiloDirectGateway: Equatable, Sendable {
    let baseURL: String
    /// Unique to one engine start in this process.
    let generation: UInt64
}

/// `GET /api/v2/capabilities/direct-connections`. Every field is optional
/// when decoding, so a document from a newer or older server still reads;
/// `SiloDirectEligibility` decides what a missing or unknown value means.
struct SiloDirectCapability: Decodable, Equatable, Sendable {
    struct Host: Decodable, Equatable, Sendable {
        let hostId: String?
        let nodeKey: String?
        let state: String?

        private enum CodingKeys: String, CodingKey {
            case hostId = "host_id"
            case nodeKey = "node_key"
            case state
        }
    }

    let state: String?
    let allowed: Bool?
    let protocolRevision: String?
    let coordinationURL: String?
    let tlsPin: String?
    let stunServers: [String]?
    let ackDecimation: Bool?
    let receiveWindowMiB: Int?
    let hosts: [Host]?

    private enum CodingKeys: String, CodingKey {
        case state
        case allowed
        case protocolRevision = "protocol_revision"
        case coordinationURL = "coordination_url"
        case tlsPin = "tls_pin"
        case stunServers = "stun_servers"
        case ackDecimation = "ack_decimation"
        case receiveWindowMiB = "receive_window_mib"
        case hosts
    }

    /// The API host, the only one the contract lists.
    var apiHost: Host? { hosts?.first { $0.hostId == "api" } }
}

/// `POST /api/v2/direct-connections/enrollment`.
struct SiloDirectEnrollment: Decodable, Equatable, Sendable {
    let ticket: String
    let expiresAt: Date
    let coordinationURL: String?

    private enum CodingKeys: String, CodingKey {
        case ticket
        case expiresAt = "expires_at"
        case coordinationURL = "coordination_url"
    }

    init(ticket: String, expiresAt: Date, coordinationURL: String?) {
        self.ticket = ticket
        self.expiresAt = expiresAt
        self.coordinationURL = coordinationURL
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ticket = try container.decode(String.self, forKey: .ticket)
        coordinationURL = try container.decodeIfPresent(String.self, forKey: .coordinationURL)
        let raw = try container.decode(String.self, forKey: .expiresAt)
        guard let date = Self.instant(raw) else {
            throw DecodingError.dataCorruptedError(forKey: .expiresAt, in: container, debugDescription: "not an instant")
        }
        expiresAt = date
    }

    /// An RFC 3339 instant, with or without fractional seconds.
    static func instant(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        let whole = ISO8601DateFormatter()
        whole.formatOptions = [.withInternetDateTime]
        return whole.date(from: text)
    }
}

/// What the engine needs from the capability document and the address in
/// use, once both have passed every check.
struct SiloDirectPlan: Equatable, Sendable {
    let protocolRevision: String
    /// Absolute `https` base of registration, netmap and signal.
    let coordinationURL: String
    let apiNodeKey: String
    let tlsPin: String
    let stunServers: [String]
    let ackDecimation: Bool
    /// The stream receive window in MiB, already capped for this device. 0
    /// keeps the engine's default.
    let receiveWindowMiB: Int
    /// The authority sent over the direct path.
    let upstreamHost: String
    /// The saved base URL's path, removed from a request that still has it.
    let basePath: String
}

enum SiloDirectEligibility {
    /// Direct protocol revisions Vivid knows, checked before the engine is
    /// loaded so an unknown revision never loads it. Compared for exact
    /// equality, as the contract requires; the loaded engine's own list is
    /// checked as well.
    static let knownProtocolRevisions: Set<String> = ["1"]

    /// Silo advises a window of up to 128 MiB per stream. The engine would
    /// hold that much beside Lucid's own forward buffer, so Vivid caps what
    /// it grants. The server doesn't check the value.
    static let receiveWindowCapMiB = 16
    /// The smallest window the engine's policy accepts.
    static let receiveWindowFloorMiB = 4

    // MARK: The address in use

    /// Whether the address in use may carry coordination and count as "no
    /// local route": `https`, and neither on the viewer's own network nor a
    /// private overlay such as a tailnet. Nil means it may.
    static func addressRefusal(route: String) -> SiloDirectReason? {
        guard let components = URLComponents(string: ServerRegistry.normalize(url: route)),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else { return .invalidAddress }
        guard scheme == "https" else { return scheme == "http" ? .httpAddress : .invalidAddress }
        let canonical = canonicalHost(host)
        if KeyframeStillService.isLocalHost(canonical) { return .localRoute }
        if isOverlayHost(canonical) { return .overlayAddress }
        return nil
    }

    /// The host as the address rules should read it: without the trailing
    /// dot of a fully qualified name (`nas.local.` is `nas.local`), and an
    /// IPv4-mapped IPv6 literal (`[::ffff:192.168.1.10]`) as the IPv4
    /// address it carries. Only the direct-connection rules use this, so the
    /// keyframe budget's reading of a host is unchanged.
    static func canonicalHost(_ rawHost: String) -> String {
        var host = rawHost.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        while host.hasSuffix(".") { host.removeLast() }
        // Any spelling of an IPv4-mapped IPv6 address (::ffff:a.b.c.d,
        // 0:0::ffff:c0a8:10a, ...) is read as the IPv4 address it carries.
        let unscoped = host.split(separator: "%", maxSplits: 1).first.map(String.init) ?? host
        if unscoped.contains(":"), let v6 = IPv6Address(unscoped) {
            let bytes = [UInt8](v6.rawValue)
            if bytes.count == 16, bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff {
                return "\(bytes[12]).\(bytes[13]).\(bytes[14]).\(bytes[15])"
            }
        }
        return host
    }

    /// A Tailscale-style overlay address: a `*.ts.net` name, the carrier-grade
    /// NAT range 100.64.0.0/10 that tailnets hand out, or Tailscale's IPv6
    /// range fd7a:115c:a1e0::/48. Nothing is looked up.
    static func isOverlayHost(_ rawHost: String) -> Bool {
        var host = rawHost.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        while host.hasSuffix(".") { host.removeLast() }
        if host == "ts.net" || host.hasSuffix(".ts.net") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        if parts.count == 4, let first = parts[0], let second = parts[1], parts[2] != nil, parts[3] != nil {
            return first == 100 && (64...127).contains(second)
        }
        return host.hasPrefix("fd7a:115c:a1e0:")
    }

    // MARK: The capability document

    /// The reason a capability document rules the direct path out, or the
    /// values the engine needs when it doesn't.
    static func evaluate(
        _ capability: SiloDirectCapability,
        route: String,
        knownRevisions: Set<String> = knownProtocolRevisions
    ) -> Result<SiloDirectPlan, SiloDirectRefusal> {
        switch capability.state {
        case "available": break
        case "disabled": return .failure(.init(.serverDisabled))
        case "not_configured": return .failure(.init(.notConfigured))
        default: return .failure(.init(.unknownState))
        }
        guard capability.allowed == true else { return .failure(.init(.notAllowed)) }
        guard let host = capability.apiHost, host.state == "available" else {
            return .failure(.init(.hostUnavailable))
        }
        guard let revision = capability.protocolRevision, !revision.isEmpty,
              knownRevisions.contains(revision) else { return .failure(.init(.unknownRevision)) }
        guard let nodeKey = host.nodeKey, isNodeKey(nodeKey),
              let pin = capability.tlsPin, Data(base64Encoded: pin)?.count == 32,
              let coordination = coordinationURL(capability.coordinationURL, route: route),
              let base = URLComponents(string: ServerRegistry.normalize(url: route)),
              let baseHost = base.host, !baseHost.isEmpty else {
            return .failure(.init(.invalidCapability))
        }
        let authority = base.port.map { "\(baseHost):\($0)" } ?? baseHost
        let window = receiveWindow(advised: capability.receiveWindowMiB)
        return .success(SiloDirectPlan(
            protocolRevision: revision,
            coordinationURL: coordination,
            apiNodeKey: nodeKey,
            tlsPin: pin,
            stunServers: (capability.stunServers ?? []).filter { !$0.isEmpty },
            ackDecimation: capability.ackDecimation ?? false,
            receiveWindowMiB: window,
            upstreamHost: authority,
            basePath: base.percentEncodedPath == "/" ? "" : base.percentEncodedPath
        ))
    }

    /// The stream receive window Vivid grants, in MiB: the server's advice
    /// kept within what the engine accepts (4 at least) and what Vivid allows
    /// (`receiveWindowCapMiB` at most). With no advice it is the cap, never
    /// the engine's own default, which is 128 MiB a stream.
    static func receiveWindow(advised: Int?) -> Int {
        min(max(advised ?? receiveWindowCapMiB, receiveWindowFloorMiB), receiveWindowCapMiB)
    }

    /// Contract rule 3: a value that starts with `/` is appended to the
    /// address in use and keeps its path; an absolute `https` URL is used as
    /// it is; anything else is refused.
    static func coordinationURL(_ value: String?, route: String) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("/") {
            guard !raw.hasPrefix("//") else { return nil }
            let base = ServerRegistry.normalize(url: route)
            guard base.lowercased().hasPrefix("https://"), URL(string: base + raw)?.host != nil else { return nil }
            return base + raw
        }
        guard let components = URLComponents(string: raw), components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
              components.fragment == nil else { return nil }
        return ServerRegistry.normalize(url: raw)
    }

    /// `nodekey:` and 64 lowercase hex digits, not all zero.
    static func isNodeKey(_ value: String) -> Bool {
        guard value.hasPrefix("nodekey:") else { return false }
        let hex = value.dropFirst("nodekey:".count)
        guard hex.count == 64, hex.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else { return false }
        return hex.contains { $0 != "0" }
    }

    // MARK: Timing

    /// Half of what is left of the lease, at most five minutes and never past
    /// its end. A lease that is already over by this device's clock is
    /// handled where it is received, so this never spins.
    static func renewalDelay(expiresAt: Date, now: Date) -> TimeInterval {
        // Half of what is left, at most five minutes, and never past the
        // lease's end: a lease with ten seconds left is renewed in five, one
        // with half a second left in a quarter, and one already past at once.
        // A renewal that fails backs off on its own schedule.
        min(max(expiresAt.timeIntervalSince(now) / 2, 0), 300)
    }

    /// A `Retry-After` in seconds, kept between 1 and 60. Nil without a
    /// usable header.
    static func retryAfter(_ header: String?) -> TimeInterval? {
        guard let text = header?.trimmingCharacters(in: .whitespaces), let seconds = Double(text),
              seconds.isFinite, seconds >= 0 else { return nil }
        return min(max(seconds, 1), 60)
    }
}

/// A refusal with its stable reason.
struct SiloDirectRefusal: Error, Equatable, Sendable {
    let reason: SiloDirectReason
    /// Scrubbed text that says more, such as why the library wouldn't open.
    var detail: String?
    init(_ reason: SiloDirectReason, detail: String? = nil) {
        self.reason = reason
        self.detail = detail
    }
}
