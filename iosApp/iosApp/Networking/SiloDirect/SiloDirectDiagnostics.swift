import Foundation
import OSLog

// What Vivid records about Silo's direct path, for Settings > Diagnostics.
// Everything kept here is a fixed token, a number or scrubbed text: never a
// ticket, a key, the gateway's secret, a server name or an address.

/// Scrubbing for text and addresses that come out of the engine.
enum SiloDirectRedactor {
    private struct Rule {
        let regex: NSRegularExpression
        let template: String

        init(_ pattern: String, _ template: String, caseInsensitive: Bool = true) {
            // Fixed patterns, so a failure here is a programming error.
            regex = try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
            self.template = template
        }

        func apply(to text: String) -> String {
            regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
        }
    }

    /// Keeps an IPv6 rule from taking the last part of an IPv4 address with
    /// its port (`192.0.2.1:443:`), which would hide the rest from the IPv4 rule.
    /// An address that only follows an IPv4 one and a full stop still counts.
    private static let notInsideIPv4 = "(?!(?<=(?:\\d{1,3}\\.){3})\\d{1,3}(?![0-9a-f]))"
    /// Leaves a time of day such as `12:34:56` readable.
    private static let notClockTime = "(?!(?:[01]?\\d|2[0-3]):[0-5]\\d:[0-5]\\d(?![0-9a-f]|:[0-9a-f:]))"

    /// Applied after the app's own diagnostics redactor, in this order.
    private static let rules: [Rule] = [
        Rule("\\b(?:nodekey|discokey|privkey|mkey|nlpub):[0-9a-f]+", "[key]"),
        // Whatever is left of a URL after the app's own redactor: the
        // scheme and a stand-in for the host say nothing a report needs.
        Rule("\\bhttps?://[^\\s\"']+", "[url]"),
        Rule("\\b(?:authorization\\s*[:=]\\s*)?bearer\\s+\\S+", "[credential]"),
        Rule("\\b(?:ticket|token|secret|private_key|authorization)\\b\\s*[=:]?\\s*\\S+", "[credential]"),
        // Bracketed IPv6 with an optional port. Every IPv6 rule comes before
        // the IPv4 one, so an embedded IPv4 tail (`::ffff:192.0.2.1`) goes
        // with the rest of its address.
        Rule("\\[" + notClockTime + "[0-9a-f:.]*:[0-9a-f:.]*(?:%[0-9a-z._-]+)?\\](?::\\d{1,5})?", "[ip6]"),
        // Bare text that can only be an address: it has a `::` or at least
        // five groups. It may follow a word and a colon (`peer:2001:db8::1`)
        // or have more text after one (`2001:db8::1:443: refused`).
        Rule("(?<![0-9a-z])" + notInsideIPv4 + "(?=[0-9a-f:]*::|(?:[0-9a-f]{1,4}:){4})(?:[0-9a-f]{0,4}:){2,}"
             + "(?:(?:\\d{1,3}\\.){3}\\d{1,3}(?!\\d)|[0-9a-f]{0,4}(?![0-9a-z]))(?:%[0-9a-z._-]+(?::\\d{1,5}(?!\\d))?)?(?::\\d{5}(?!\\d))?", "[ip6]"),
        // Shorter runs of groups, which may be a cut-off address.
        Rule("(?<![0-9a-z:])" + notInsideIPv4 + notClockTime + "(?:[0-9a-f]{0,4}:){2,}[0-9a-f]{0,4}(?![0-9a-z:]|\\.\\d)",
             "[ip6]"),
        // IPv4 with an optional port, which isn't the start of another
        // address. A longer dotted number goes whole.
        Rule("(?<!\\d)(?:\\d{1,3}\\.){3,}\\d{1,3}(?::\\d{1,5}(?!\\d|\\.\\d))?(?!\\d)", "[ip]"),
        // An address the engine's own length limit cut short, at the end.
        Rule("(?<![0-9a-z.])(?:\\d{1,3}(?:\\.\\d{1,3}){1,2}\\.?|[0-9a-f]{1,4}(?::[0-9a-f]{0,4})+)\\.\\.\\.$", "[ip]..."),
        // A port named in words, as in "gateway on port 49152".
        Rule("(?<=\\bport )\\d{2,5}\\b", "[port]"),
        Rule("\\b[0-9a-f]{16,}\\b", "[hex]"),
        // A long opaque run. It needs a capital or a digit somewhere, so
        // the engine's own lowercase names (`coordination_unreachable`)
        // stay readable.
        Rule("(?<![A-Za-z0-9+/_=-])(?=[a-z+/_-]*[A-Z0-9])[A-Za-z0-9+/_-]{24,}={0,2}(?![A-Za-z0-9+/_=-])", "[opaque]",
             caseInsensitive: false),
        // A dotted name with a letters-only last label, with an optional
        // port: a STUN or server host the engine named, in any case. It also
        // takes dotted identifiers such as a Go package path, which costs
        // nothing a report needs.
        Rule("(?<![A-Za-z0-9_.-])(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,24}(?::\\d{1,5})?(?![A-Za-z0-9_-])",
             "[host]"),
    ]

    /// Engine text made safe to keep: URLs, credentials, saved server hosts
    /// and paths go through the app's diagnostics redactor, then keys,
    /// addresses, long hex or opaque runs and host names are replaced.
    static func scrub(_ text: String, maxLength: Int = 200) -> String {
        let flattened = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        var result = DiagLog.sanitizedText(String(flattened.prefix(2_048)), maxLength: 2_048)
        for rule in rules { result = rule.apply(to: result) }
        guard result.count > maxLength else { return result }
        return String(result.prefix(max(0, maxLength - 3))) + "..."
    }

    /// The class of a `host:port` endpoint, which is all that's kept of it.
    static func endpointClass(_ endpoint: String) -> String {
        var host = endpoint.trimmingCharacters(in: .whitespaces).lowercased()
        if host.hasPrefix("[") {
            host = String(host.dropFirst().prefix { $0 != "]" })
        } else if host.filter({ $0 == ":" }).count == 1, let colon = host.lastIndex(of: ":") {
            host = String(host[..<colon])
        }
        if let zone = host.firstIndex(of: "%") { host = String(host[..<zone]) }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        if parts.count == 4, let first = parts[0], let second = parts[1], parts[2] != nil, parts[3] != nil {
            switch (first, second) {
            case (127, _): return "loopback"
            case (10, _), (192, 168), (169, 254), (172, 16...31): return "private_ipv4"
            case (100, 64...127): return "cgnat_ipv4"
            default: return "public_ipv4"
            }
        }
        guard host.contains(":"), host.allSatisfy({ $0.isHexDigit || $0 == ":" || $0 == "." }) else { return "other" }
        if host == "::1" { return "loopback" }
        if ["fe8", "fe9", "fea", "feb", "fc", "fd"].contains(where: { host.hasPrefix($0) }) { return "private_ipv6" }
        return "ipv6"
    }

    /// A version string kept to the characters versions are made of.
    static func scrubVersion(_ text: String) -> String {
        String(text.unicodeScalars.filter { scalar in
            ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
                || scalar == "." || scalar == "-" || scalar == "_" || scalar == "+"
        }.prefix(40).map(Character.init))
    }
}

/// The record itself. One per process, safe from any thread.
///
/// `@unchecked Sendable`: `lock` guards `state`. Some methods lock and
/// unlock by hand around early returns, so moving to `Mutex` would mean
/// restructuring them.
final class SiloDirectDiagnostics: @unchecked Sendable {
    static let shared = SiloDirectDiagnostics()

    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.vivid.app", category: "SiloDirect")

    static let historyLimit = 24
    static let eventLimit = 40

    private struct Capability {
        var state: String?
        var allowed: Bool?
        var protocolRevision: String?
        var hostState: String?
        var httpStatus: Int?
        var fetchedAt: Date?
    }

    private struct Enrollment {
        var state = "none"
        var lastStatus: Int?
        var lastErrorCode: String?
        var enrollments = 0
        var renewals = 0
        var failures = 0
        var leaseSeconds: Int?
        var keyStored: Bool?
    }

    private struct Engine {
        var embedded: Bool?
        var loaded = false
        var loadMs: Int?
        var version: SiloDirectEngineVersion?
        var state = "not_started"
        var starts = 0
        var timeToGatewayMs: Int?
        var timeToReadyMs: Int?
        var startErrorCode: String?
        var startError: String?
        var startErrorStatus: Int?
        var loadErrorCode: String?
        var loadError: String?
        var receiveWindowMiB: Int?
        var status: SiloDirectEngineStatus?
        var statusAt: Date?
        var networkChanges = 0
    }

    private struct Playback {
        var startedAt = Date()
        var requested = false
        var plan: String?
        var usedDirect = false
        var replansOnDirect = 0
        var fallbackReason: String?
        var fallbackAfterMs: Int?
        var fallbackClassification: String?
    }

    private struct State {
        var touched = false
        var transitions = 0
        var connection = "off"
        var reason: String?
        var failures = 0
        var cooldownSeconds: Int?
        var capability = Capability()
        var enrollment = Enrollment()
        var engine = Engine()
        var history: [String] = []
        var events: [String] = []
        var playback: Playback?
    }

    private let lock = NSLock()
    private var state = State()
    private let startedAt = Date()

    private func update(_ change: (inout State) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        state.touched = true
        change(&state)
    }

    // MARK: Recording

    /// A change of the connection's state, with its stable reason. Written
    /// to the record, to the recent-events trail and to the unified log.
    func transition(to connection: String, reason: SiloDirectReason?, failures: Int = 0,
                    cooldownSeconds: Int? = nil, isFailure: Bool = false) {
        var changed = false
        update { state in
            changed = state.connection != connection || state.reason != reason?.rawValue
            guard changed else { return }
            let line = "+\(Int(Date().timeIntervalSince(startedAt)))s \(state.connection)>\(connection)"
                + (reason.map { " \($0.rawValue)" } ?? "")
            state.history.append(line)
            if state.history.count > Self.historyLimit { state.history.removeFirst(state.history.count - Self.historyLimit) }
            state.transitions += 1
            state.connection = connection
            state.reason = reason?.rawValue
            state.failures = failures
            state.cooldownSeconds = cooldownSeconds
        }
        guard changed else { return }
        trace("direct connection \(connection)", outcome: connection, errorCode: reason?.rawValue, isFailure: isFailure)
        #if os(iOS) || os(tvOS)
        AppHealthMonitor.directConnectionChanged(
            state: connection, engineLoaded: SiloDirectEngineLoader.hasAttemptedLoad)
        #endif
    }

    func capabilityRead(_ capability: SiloDirectCapability?, httpStatus: Int?) {
        update { state in
            state.capability = Capability(
                state: capability?.state.flatMap(SiloDirectVDCFormat.token),
                allowed: capability?.allowed,
                protocolRevision: capability?.protocolRevision.flatMap(SiloDirectVDCFormat.token),
                hostState: capability?.apiHost?.state.flatMap(SiloDirectVDCFormat.token),
                httpStatus: httpStatus,
                fetchedAt: Date()
            )
        }
    }

    /// An enrollment or renewal that worked.
    func enrolled(renewal: Bool, leaseSeconds: Int, keyStored: Bool) {
        update { state in
            state.enrollment.state = "enrolled"
            state.enrollment.lastStatus = 200
            state.enrollment.lastErrorCode = nil
            state.enrollment.leaseSeconds = leaseSeconds
            state.enrollment.keyStored = keyStored
            if renewal { state.enrollment.renewals += 1 } else { state.enrollment.enrollments += 1 }
        }
        if !renewal { trace("direct enrollment accepted", outcome: "enrolled", status: 200) }
    }

    /// A renewal answered with a lease that is already over by this device's
    /// clock. It is still taken, so the record stays "enrolled" and keeps
    /// the code until the next answer.
    func renewalLeaseAlreadyOver() {
        let code = "lease_already_over"
        update { state in state.enrollment.lastErrorCode = code }
        trace("direct renewal lease already over", outcome: "enrolled", errorCode: code, status: 200)
    }

    /// An enrollment or renewal that failed. `status` is nil for a request
    /// that got no answer.
    func enrollmentFailed(renewal: Bool, status: Int?, code: String?) {
        let token = code.flatMap(SiloDirectVDCFormat.token) ?? (status == nil ? "network_error" : nil)
        var isRepeat = false
        update { state in
            // A server that stays down answers every retry the same way: the
            // record counts those, and only the first is written as a line.
            isRepeat = state.enrollment.state == "failed" && state.enrollment.lastStatus == status
                && state.enrollment.lastErrorCode == token
            state.enrollment.state = "failed"
            state.enrollment.lastStatus = status
            state.enrollment.lastErrorCode = token
            state.enrollment.failures += 1
        }
        guard !isRepeat else { return }
        trace(renewal ? "direct renewal failed" : "direct enrollment failed",
              outcome: "failed", errorCode: token, status: status, isFailure: true)
    }

    func withdrawn(status: Int?) {
        update { state in
            state.enrollment.state = "withdrawn"
            state.enrollment.lastStatus = status
        }
        trace("direct enrollment withdrawn", outcome: "withdrawn", status: status)
    }

    func engineAvailability(embedded: Bool) {
        update { $0.engine.embedded = embedded }
    }

    func engineLoaded(version: SiloDirectEngineVersion, loadMs: Int?) {
        update { state in
            state.engine.loaded = true
            state.engine.version = version
            state.engine.loadMs = loadMs
        }
        trace("direct engine loaded", outcome: "loaded", durationMs: loadMs)
    }

    /// The library wouldn't load: which of the ways it can fail, and the
    /// loader's own words for it, scrubbed.
    func engineLoadFailed(reason: SiloDirectReason, detail: String?) {
        update { state in
            state.engine.state = "load_failed"
            state.engine.loadErrorCode = reason.rawValue
            state.engine.loadError = detail.map { SiloDirectRedactor.scrub($0, maxLength: 240) }
        }
        trace("direct engine load failed", outcome: "failed", errorCode: reason.rawValue, isFailure: true)
    }

    func engineStarting(receiveWindowMiB: Int) {
        update { state in
            state.engine.state = "starting"
            state.engine.starts += 1
            // The last failed start stays on the record after a later start
            // works, so a report still says what went wrong on the way.
            state.engine.timeToGatewayMs = nil
            state.engine.timeToReadyMs = nil
            state.engine.receiveWindowMiB = receiveWindowMiB
            state.engine.status = nil
        }
    }

    func engineGatewayUp(afterMs: Int) {
        update { state in
            state.engine.state = "gateway_up"
            state.engine.timeToGatewayMs = afterMs
        }
    }

    func engineReady(afterMs: Int) {
        update { state in
            state.engine.state = "ready"
            state.engine.timeToReadyMs = afterMs
        }
        trace("direct engine ready", outcome: "ready", durationMs: afterMs)
    }

    /// A start that failed, with the engine's own code for it and the
    /// failed session's events from the process's ring.
    func engineStartFailed(_ error: SiloDirectEngineError) {
        let token = SiloDirectVDCFormat.token(error.code) ?? "internal"
        update { state in
            state.engine.state = "failed"
            state.engine.startErrorCode = token
            state.engine.startError = error.message.isEmpty ? nil : SiloDirectRedactor.scrub(error.message)
            state.engine.startErrorStatus = error.httpStatus
            Self.append(error.events, prefix: "start ", to: &state.events)
        }
        trace("direct engine start failed", outcome: "failed", errorCode: token, status: error.httpStatus, isFailure: true)
    }

    func engineStopped() {
        update { $0.engine.state = "stopped" }
    }

    func engineStatus(_ status: SiloDirectEngineStatus) {
        update { state in
            state.engine.status = status
            state.engine.statusAt = Date()
        }
    }

    func engineEvents(_ events: [SiloDirectEngineEvent]) {
        guard !events.isEmpty else { return }
        update { Self.append(events, prefix: "", to: &$0.events) }
    }

    /// One line per event, from what the parser kept: the type, the error's
    /// name, numbers, and the endpoint as its class only. The detail is the
    /// engine's own redacted text with addresses scrubbed out of it.
    static func line(for event: SiloDirectEngineEvent) -> String {
        var line = "#\(event.sequence) \(event.type)"
        if let value = event.error { line += " \(value)" }
        if let value = event.httpStatus { line += " http=\(value)" }
        if let value = event.op { line += " op=\(value)" }
        if let value = event.path { line += " path=\(value)" }
        if let value = event.via, value != event.path { line += " via=\(value)" }
        if let value = event.endpointClass { line += " endpoint=\(value)" }
        if let value = event.elapsedMs { line += " ms=\(value)" }
        if let value = event.bytes { line += " bytes=\(value)" }
        if let value = event.count, value > 1 { line += " x\(value)" }
        if let value = event.cause { line += " cause=\(value)" }
        if let value = event.detail, !value.isEmpty { line += " \(value)" }
        return String(line.prefix(260))
    }

    private static func append(_ events: [SiloDirectEngineEvent], prefix: String, to lines: inout [String]) {
        lines.append(contentsOf: events.map { prefix + line(for: $0) })
        if lines.count > eventLimit { lines.removeFirst(lines.count - eventLimit) }
    }

    func networkChanged() {
        update { $0.engine.networkChanges += 1 }
    }

    // MARK: Per playback

    /// A new playback attempt: whether it asked for the direct path, and
    /// what the plan said.
    func playbackStarted(requested: Bool, plan: String?) {
        let planToken = plan.flatMap(SiloDirectVDCFormat.token)
        let used = requested && planToken == PlaybackProtocolV3.MediaTransport.direct
        lock.lock()
        // A regular start on a device that has never touched the direct path
        // leaves no record at all.
        guard requested || state.touched else {
            lock.unlock()
            return
        }
        state.touched = true
        state.playback = Playback(requested: requested, plan: planToken, usedDirect: used)
        lock.unlock()
        guard requested else { return }
        playbackTrace("direct playback \(used ? "granted" : "declined")", reason: used ? "direct" : (planToken ?? "regular"))
    }

    /// A replan that kept the direct path.
    func playbackStayedDirect() {
        update { $0.playback?.replansOnDirect += 1 }
    }

    /// The playback left the direct path, or lost it.
    func playbackLeftDirect(reason: SiloDirectReason, classification: String?) {
        var recorded = false
        update { state in
            guard var playback = state.playback, playback.fallbackReason == nil else { return }
            playback.fallbackReason = reason.rawValue
            playback.fallbackClassification = classification.flatMap(SiloDirectVDCFormat.token)
            playback.fallbackAfterMs = max(0, Int(Date().timeIntervalSince(playback.startedAt) * 1000))
            state.playback = playback
            recorded = true
        }
        if recorded { playbackTrace("direct playback fell back to regular", reason: reason.rawValue, isFailure: true) }
    }

    // MARK: Reading

    /// Whether the latest playback is on the direct path now, for a playback
    /// failure report: it asked for and got the direct path, and hasn't
    /// fallen back since. Nil when it never asked. The record's `used_direct`
    /// keeps whether it ever did.
    var latestPlaybackUsedDirect: Bool? {
        lock.lock()
        defer { lock.unlock() }
        guard let playback = state.playback, playback.requested else { return nil }
        return playback.usedDirect && playback.fallbackReason == nil
    }

    /// The whole record as report JSON, or nil on a device where the direct
    /// path has never come up (any Emby or Jellyfin account, any account in
    /// a build without the engine, and a Silo one
    /// before the first check), so those reports stay as they were.
    func snapshot(now: Date = Date()) -> [String: DiagnosticsJSONValue]? {
        lock.lock()
        let state = state
        lock.unlock()
        guard state.touched else { return nil }

        var section: [String: DiagnosticsJSONValue] = [
            "row": .string(SiloDirectFeature.isEnabled ? "on" : "off"),
            "state": .string(state.connection),
            "eligible": .bool(["starting", "ready"].contains(state.connection)),
        ]
        if let reason = state.reason { section["reason"] = .string(reason) }
        // A device where the direct path has never got as far as the server
        // (the switch is off, or the address can't use it) says so in three
        // values and nothing more.
        let neverTried = state.capability.fetchedAt == nil && state.enrollment.state == "none"
            && state.engine.starts == 0 && !state.engine.loaded && state.engine.loadErrorCode == nil
            && state.playback?.requested != true
        if neverTried { return section }
        if state.failures > 0 { section["failures"] = .int(state.failures) }
        if let cooldown = state.cooldownSeconds { section["cooldown_s"] = .int(cooldown) }

        var capability: [String: DiagnosticsJSONValue] = [:]
        if let value = state.capability.state { capability["state"] = .string(value) }
        if let value = state.capability.allowed { capability["allowed"] = .bool(value) }
        if let value = state.capability.protocolRevision { capability["protocol_revision"] = .string(value) }
        if let value = state.capability.hostState { capability["host_state"] = .string(value) }
        if let value = state.capability.httpStatus { capability["http_status"] = .int(value) }
        if let fetched = state.capability.fetchedAt { capability["age_s"] = .int(max(0, Int(now.timeIntervalSince(fetched)))) }
        if !capability.isEmpty { section["capability"] = .object(capability) }

        var enrollment: [String: DiagnosticsJSONValue] = [
            "state": .string(state.enrollment.state),
            "enrollments": .int(state.enrollment.enrollments),
            "renewals": .int(state.enrollment.renewals),
        ]
        if state.enrollment.failures > 0 { enrollment["failures"] = .int(state.enrollment.failures) }
        if let value = state.enrollment.lastStatus { enrollment["last_status"] = .int(value) }
        if let value = state.enrollment.lastErrorCode { enrollment["last_error_code"] = .string(value) }
        if let value = state.enrollment.leaseSeconds { enrollment["lease_s"] = .int(value) }
        if let value = state.enrollment.keyStored { enrollment["key_stored"] = .bool(value) }
        section["enrollment"] = .object(enrollment)

        var engine: [String: DiagnosticsJSONValue] = [
            "loaded": .bool(state.engine.loaded),
            "state": .string(state.engine.state),
            "starts": .int(state.engine.starts),
        ]
        if let value = state.engine.embedded { engine["embedded"] = .bool(value) }
        if let value = state.engine.loadMs { engine["load_ms"] = .int(value) }
        if let version = state.engine.version {
            var object: [String: DiagnosticsJSONValue] = [
                "vdc": .string(version.vdc), "api": .int(version.api), "status_schema": .int(version.statusSchema),
                "protocol_revisions": .array(version.protocolRevisions.sorted().map { .string($0) }),
            ]
            for (name, value) in version.components { object[name] = .string(value) }
            engine["version"] = .object(object)
        }
        if let value = state.engine.timeToGatewayMs { engine["gateway_ms"] = .int(value) }
        if let value = state.engine.timeToReadyMs { engine["ready_ms"] = .int(value) }
        if let value = state.engine.startErrorCode { engine["start_error_code"] = .string(value) }
        if let value = state.engine.startError { engine["start_error"] = .string(value) }
        if let value = state.engine.startErrorStatus { engine["start_error_http_status"] = .int(value) }
        if let value = state.engine.loadErrorCode { engine["load_error_code"] = .string(value) }
        if let value = state.engine.loadError { engine["load_error"] = .string(value) }
        if let value = state.engine.receiveWindowMiB { engine["receive_window_mib"] = .int(value) }
        if state.engine.networkChanges > 0 { engine["network_changes"] = .int(state.engine.networkChanges) }
        if let status = state.engine.status {
            engine["engine_state"] = .string(status.state)
            engine["path"] = .string(status.path)
            engine["path_ready"] = .bool(status.ready)
            if let value = status.via { engine["via"] = .string(value) }
            if let value = status.endpointClass { engine["endpoint_class"] = .string(value) }
            if let value = status.timeToDirectMs { engine["engine_direct_ms"] = .int(value) }
            if let value = status.timeToFirstReadyMs { engine["engine_first_ready_ms"] = .int(value) }
            if let value = status.requests { engine["requests"] = .int(value) }
            if let error = status.error {
                var object: [String: DiagnosticsJSONValue] = ["code": .int(error.code), "name": .string(error.name)]
                if !error.message.isEmpty { object["message"] = .string(error.message) }
                if let value = error.httpStatus { object["http_status"] = .int(value) }
                engine["last_error"] = .object(object)
            }
            if let cause = status.cause {
                // Why there is no path, which the last error alone can hide.
                var object: [String: DiagnosticsJSONValue] = ["code": .int(cause.code), "name": .string(cause.name)]
                if !cause.message.isEmpty { object["message"] = .string(cause.message) }
                if let value = cause.httpStatus { object["http_status"] = .int(value) }
                if let value = cause.op { object["op"] = .string(value) }
                engine["cause"] = .object(object)
            }
            if !status.counters.isEmpty {
                engine["counters"] = .object(status.counters.mapValues { .int($0) })
            }
            if let at = state.engine.statusAt { engine["status_age_s"] = .int(max(0, Int(now.timeIntervalSince(at)))) }
        }
        section["engine"] = .object(engine)

        if !state.history.isEmpty { section["history"] = .array(state.history.map { .string($0) }) }
        if !state.events.isEmpty { section["engine_events"] = .array(state.events.map { .string($0) }) }

        if let playback = state.playback {
            var entry: [String: DiagnosticsJSONValue] = [
                "requested": .bool(playback.requested),
                "used_direct": .bool(playback.usedDirect),
            ]
            if let value = playback.plan { entry["plan"] = .string(value) }
            if playback.replansOnDirect > 0 { entry["replans_on_direct"] = .int(playback.replansOnDirect) }
            if let value = playback.fallbackReason { entry["fallback_reason"] = .string(value) }
            if let value = playback.fallbackClassification { entry["fallback_classification"] = .string(value) }
            if let value = playback.fallbackAfterMs { entry["fallback_after_ms"] = .int(value) }
            section["playback"] = .object(entry)
        }
        return section
    }

    /// A saved record without the node key's fingerprint. Earlier versions
    /// kept one, and it stays the same for as long as the key does, so it
    /// could link separate reports. Everything else is left as it was saved.
    static func withoutKeyFingerprint(_ record: [String: DiagnosticsJSONValue]) -> [String: DiagnosticsJSONValue] {
        guard case .object(var enrollment)? = record["enrollment"],
              enrollment.removeValue(forKey: "key_fingerprint") != nil else { return record }
        var record = record
        record["enrollment"] = .object(enrollment)
        return record
    }

    /// How many state changes have been written since launch.
    var transitionCountForTesting: Int {
        lock.lock()
        defer { lock.unlock() }
        return state.transitions
    }

    func resetForTesting() {
        lock.lock()
        state = State()
        lock.unlock()
    }

    // MARK: Trace lines

    /// One essential line for the recent-events trail, using only attributes
    /// the network category registers. A failure is a warning, not an error:
    /// a path that didn't come up isn't an app fault, and an error line would
    /// file an app-error report for it.
    private func trace(_ message: String, outcome: String, errorCode: String? = nil,
                       status: Int? = nil, durationMs: Int? = nil, isFailure: Bool = false) {
        Self.log.log(level: isFailure ? .error : .info,
                     "\(message, privacy: .public) code=\(errorCode ?? "-", privacy: .public) status=\(status ?? 0, privacy: .public)")
        #if os(iOS) || os(tvOS)
        var attrs: [String: DiagLogAttributeValue] = ["outcome": .string(outcome)]
        if let errorCode { attrs["error_code"] = .string(errorCode) }
        if let status { attrs["status"] = .int(status) }
        if let durationMs { attrs["duration_ms"] = .int(durationMs) }
        DiagTrace.log(.essential, level: isFailure ? .warning : .info, category: .network,
                      tag: "SiloDirect", message: message, attrs: attrs)
        #endif
    }

    private func playbackTrace(_ message: String, reason: String, isFailure: Bool = false) {
        Self.log.log(level: isFailure ? .error : .info, "\(message, privacy: .public) reason=\(reason, privacy: .public)")
        #if os(iOS) || os(tvOS)
        DiagTrace.log(.essential, level: isFailure ? .warning : .info, category: .playback,
                      tag: "SiloDirect", message: message, attrs: ["reason": .string(reason)])
        #endif
    }
}
