import Darwin
import Foundation

// The only file that knows the engine's C API (`vdc.h` in Lucid Engine's
// `SiloDirect` product). The app never links the framework: it is embedded,
// loaded here with `dlopen` the first time an eligible Silo server is about
// to be used, and its symbols are found with `dlsym`. A build without the
// framework simply has no engine.
//
// The engine's API only grows, so everything here reads what it knows and
// ignores the rest: JSON members, event types and error codes Vivid doesn't
// know are skipped, never guessed at. Nothing is read out of message text.

enum SiloDirectEngineLoader {
    static let frameworkName = "VDC"

    /// Where the embedded framework's binary would be.
    static var binaryPath: String? {
        Bundle.main.privateFrameworksPath.map { "\($0)/\(frameworkName).framework/\(frameworkName)" }
    }

    /// Whether this build carries the engine. Reads the file system only.
    static var isEmbedded: Bool {
        binaryPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
    }

    /// True once `load()` has run `dlopen`, whether or not it worked.
    static var hasAttemptedLoad: Bool { attempted.withLock { $0 } }

    /// Milliseconds the one `dlopen` took, for diagnostics.
    static var loadDurationMs: Int? { duration.withLock { $0 } }

    private static let attempted = SiloDirectLocked(false)
    private static let duration = SiloDirectLocked<Int?>(nil)

    /// Opens the library. Swift runs this initialiser once, so the library
    /// is opened at most once per process, and nothing ever closes it: the Go
    /// runtime inside can't be unloaded. Each way it can fail has its own
    /// reason, with the loader's own words (scrubbed) for the first.
    private static let opened: Result<any SiloDirectEngine, SiloDirectRefusal> = {
        guard let path = binaryPath else { return .failure(.init(.noEngine)) }
        attempted.withLock { $0 = true }
        let began = DispatchTime.now().uptimeNanoseconds
        guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) else {
            let text = dlerror().map { String(cString: $0) } ?? ""
            return .failure(.init(.engineOpenFailed, detail: SiloDirectRedactor.scrub(text, maxLength: 240)))
        }
        duration.withLock { $0 = Int((DispatchTime.now().uptimeNanoseconds - began) / 1_000_000) }
        switch VDCSymbols.resolve(handle: handle) {
        case .failure(let missing):
            return .failure(.init(.engineSymbolMissing, detail: missing.names.joined(separator: " ")))
        case .success(let symbols):
            guard let version = SiloDirectVDCFormat.version(symbols.take(symbols.version()) ?? "") else {
                return .failure(.init(.engineAPIMismatch, detail: "vdc_version gave nothing Vivid can read"))
            }
            if let problem = version.incompatibility {
                return .failure(.init(.engineAPIMismatch, detail: problem))
            }
            return .success(VDCEngine(symbols: symbols, version: version))
        }
    }()

    /// Loads the engine, or says exactly why not. A build without the
    /// framework, and a call made before crash capture is in place, never
    /// reach `dlopen`; the second can be asked again later.
    static func load() -> Result<any SiloDirectEngine, SiloDirectRefusal> {
        guard let path = binaryPath, FileManager.default.fileExists(atPath: path) else {
            return .failure(.init(.noEngine))
        }
        #if os(iOS) || os(tvOS)
        // The Go runtime installs its own signal handlers when it loads and
        // forwards to the ones already there. Vivid's crash capture installs
        // its handlers once at launch, so loading before that would leave
        // Vivid's on top and the engine's unreachable.
        guard AppHealthMonitor.hasRunInstall else { return .failure(.init(.engineLoadTooEarly)) }
        #endif
        return opened
    }
}

/// A value behind a lock, for the few flags read from any thread.
///
/// `@unchecked Sendable`: `lock` guards `value`, and `withLock` hands it to
/// `body` only while the lock is held. `Value` isn't required to be
/// `Sendable`, so keep to values that are, as every current use does.
final class SiloDirectLocked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

/// The required functions a library doesn't export.
struct SiloDirectMissingSymbols: Error {
    let names: [String]
}

// MARK: - C API

private typealias VDCString = UnsafeMutablePointer<CChar>?
private typealias VDCStart = @convention(c) (UnsafePointer<CChar>?, UnsafeMutablePointer<VDCString>?) -> Int64
private typealias VDCSetTicket = @convention(c) (Int64, UnsafePointer<CChar>?) -> Int32
private typealias VDCReady = @convention(c) (Int64, Int32) -> Int32
private typealias VDCHandleString = @convention(c) (Int64) -> VDCString
private typealias VDCHandleVoid = @convention(c) (Int64) -> Void
private typealias VDCPublicKey = @convention(c) (UnsafePointer<UInt8>?) -> VDCString
private typealias VDCNoArgumentString = @convention(c) () -> VDCString
private typealias VDCFree = @convention(c) (VDCString) -> Void
private typealias VDCEvents = @convention(c) (Int64, UInt64) -> VDCString

/// The twelve functions of `vdc.h`.
///
/// `@unchecked Sendable`: C function pointers aren't `Sendable` in Swift.
/// These are the engine library's exported functions, found once when it
/// loads and never changed, and the engine makes every call thread-safe.
private struct VDCSymbols: @unchecked Sendable {
    let start: VDCStart
    let lastStartError: VDCNoArgumentString
    let setTicket: VDCSetTicket
    let ready: VDCReady
    let path: VDCHandleString
    let status: VDCHandleString
    let events: VDCEvents
    let networkChanged: VDCHandleVoid
    let stop: VDCHandleVoid
    let publicKey: VDCPublicKey
    let version: VDCNoArgumentString
    let free: VDCFree

    static let required = [
        "vdc_start", "vdc_last_start_error", "vdc_set_ticket", "vdc_ready", "vdc_path", "vdc_status", "vdc_events",
        "vdc_network_changed", "vdc_stop", "vdc_public_key", "vdc_version", "vdc_free",
    ]

    /// The bound functions, or the names of the ones the library doesn't
    /// export.
    static func resolve(handle: UnsafeMutableRawPointer) -> Result<VDCSymbols, SiloDirectMissingSymbols> {
        let missing = required.filter { dlsym(handle, $0) == nil }
        guard missing.isEmpty, let symbols = VDCSymbols(handle: handle) else {
            return .failure(SiloDirectMissingSymbols(names: missing))
        }
        return .success(symbols)
    }

    private init?(handle: UnsafeMutableRawPointer) {
        func symbol<T>(_ name: String, _: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let start = symbol("vdc_start", VDCStart.self),
              let lastStartError = symbol("vdc_last_start_error", VDCNoArgumentString.self),
              let setTicket = symbol("vdc_set_ticket", VDCSetTicket.self),
              let ready = symbol("vdc_ready", VDCReady.self),
              let path = symbol("vdc_path", VDCHandleString.self),
              let status = symbol("vdc_status", VDCHandleString.self),
              let events = symbol("vdc_events", VDCEvents.self),
              let networkChanged = symbol("vdc_network_changed", VDCHandleVoid.self),
              let stop = symbol("vdc_stop", VDCHandleVoid.self),
              let publicKey = symbol("vdc_public_key", VDCPublicKey.self),
              let version = symbol("vdc_version", VDCNoArgumentString.self),
              let free = symbol("vdc_free", VDCFree.self) else { return nil }
        self.start = start
        self.lastStartError = lastStartError
        self.setTicket = setTicket
        self.ready = ready
        self.path = path
        self.status = status
        self.events = events
        self.networkChanged = networkChanged
        self.stop = stop
        self.publicKey = publicKey
        self.version = version
        self.free = free
    }

    /// Copies an engine string and frees the engine's copy.
    func take(_ pointer: VDCString) -> String? {
        guard let pointer else { return nil }
        defer { free(pointer) }
        return String(cString: pointer)
    }
}

private final class VDCEngine: SiloDirectEngine, Sendable {
    private let symbols: VDCSymbols
    let version: SiloDirectEngineVersion

    init(symbols: VDCSymbols, version: SiloDirectEngineVersion) {
        self.symbols = symbols
        self.version = version
    }

    func publicNodeKey(privateKey: Data) -> String? {
        guard privateKey.count == 32 else { return nil }
        let text = privateKey.withUnsafeBytes { bytes in
            symbols.take(symbols.publicKey(bytes.bindMemory(to: UInt8.self).baseAddress))
        }
        return text.flatMap { SiloDirectEligibility.isNodeKey($0) ? $0 : nil }
    }

    func start(_ config: SiloDirectEngineConfig) throws -> any SiloDirectEngineSession {
        guard let json = SiloDirectVDCFormat.startConfig(config) else {
            throw SiloDirectEngineError(code: "invalid_config", message: "The engine configuration couldn't be encoded.",
                                        number: SiloDirectEngineCode.invalidConfig)
        }
        // Where the process's own event ring stands, so a failed start's
        // events can be told from earlier ones.
        let before = SiloDirectVDCFormat.events(symbols.take(symbols.events(0, 0)) ?? "").lastSequence
        var out: VDCString = nil
        let handle = json.withCString { symbols.start($0, &out) }
        let answer = symbols.take(out) ?? ""
        guard handle > 0 else {
            // The text the start returned is for people. The structured
            // error and the failed session's events say what happened.
            var error = SiloDirectVDCFormat.startError(symbols.take(symbols.lastStartError()) ?? "")
            error.events = SiloDirectVDCFormat.events(symbols.take(symbols.events(0, before)) ?? "").events
            throw error
        }
        guard let baseURL = SiloDirectVDCFormat.gatewayBaseURL(answer) else {
            symbols.stop(handle)
            throw SiloDirectEngineError(code: "internal", message: "The engine returned no usable gateway.")
        }
        return VDCSession(symbols: symbols, handle: handle, baseURL: baseURL)
    }
}

private final class VDCSession: SiloDirectEngineSession, Sendable {
    private let symbols: VDCSymbols
    private let handle: Int64
    let baseURL: String
    private let stopped = SiloDirectLocked(false)

    init(symbols: VDCSymbols, handle: Int64, baseURL: String) {
        self.symbols = symbols
        self.handle = handle
        self.baseURL = baseURL
    }

    func waitUntilReady(timeoutMs: Int32) -> Bool {
        guard !stopped.withLock({ $0 }), symbols.ready(handle, timeoutMs) == 1 else { return false }
        // Ready, and still reached directly a moment later.
        return SiloDirectVDCFormat.isDirectVia(symbols.take(symbols.path(handle)) ?? "")
    }

    func setTicket(_ ticket: String) -> Bool {
        guard !stopped.withLock({ $0 }) else { return false }
        return ticket.withCString { symbols.setTicket(handle, $0) } == 1
    }

    func status() -> SiloDirectEngineStatus {
        guard !stopped.withLock({ $0 }) else { return SiloDirectVDCFormat.status("{}") }
        return SiloDirectVDCFormat.status(symbols.take(symbols.status(handle)) ?? "")
    }

    func events(since sequence: UInt64) -> SiloDirectEngineEventPage {
        guard !stopped.withLock({ $0 }) else { return SiloDirectEngineEventPage(lastSequence: sequence) }
        return SiloDirectVDCFormat.events(symbols.take(symbols.events(handle, sequence)) ?? "")
    }

    func networkChanged() {
        guard !stopped.withLock({ $0 }) else { return }
        symbols.networkChanged(handle)
    }

    func stop() {
        let alreadyStopped = stopped.withLock { value -> Bool in
            defer { value = true }
            return value
        }
        guard !alreadyStopped else { return }
        symbols.stop(handle)
    }
}

// MARK: - Wire formats

/// The JSON the engine takes and returns, exactly as `vdc.h` defines it.
/// Internal so the tests can read the engine's own recorded output through
/// it without an engine.
enum SiloDirectVDCFormat {
    #if DEBUG
    /// Extra keys merged into the start configuration, for the engine smoke
    /// test only: a test build of the engine takes `test_ca_pem`, which lets
    /// it reach a stand-in server on this Mac. Not compiled into a release
    /// build, and a release build of the engine ignores the key anyway.
    /// `nonisolated(unsafe)`: only the smoke tests write it, before they
    /// start the engine and again in teardown, never while a start runs.
    nonisolated(unsafe) static var debugExtraStartConfiguration: [String: Any] = [:]
    #endif

    /// `vdc_start`'s configuration. `static_network` is on because Vivid
    /// watches the network itself and calls `vdc_network_changed`.
    static func startConfig(_ config: SiloDirectEngineConfig) -> String? {
        var object: [String: Any] = [
            "coordination_url": config.plan.coordinationURL,
            "ticket": config.ticket,
            "private_key": config.privateKey.base64EncodedString(),
            "api_node_key": config.plan.apiNodeKey,
            "tls_pin": config.plan.tlsPin,
            "stun_servers": config.plan.stunServers,
            "upstream_host": config.plan.upstreamHost,
            "ack_decimation": config.plan.ackDecimation,
            "receive_window_mib": config.plan.receiveWindowMiB,
            "start_timeout_ms": config.startTimeoutMs,
            "static_network": true,
            "debug_log": false,
        ]
        if !config.plan.basePath.isEmpty { object["base_path"] = config.plan.basePath }
        #if DEBUG
        for (key, value) in debugExtraStartConfiguration { object[key] = value }
        #endif
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// The gateway base from `vdc_start`'s answer, only when it is a loopback
    /// `http` URL with a path, which is the secret.
    static func gatewayBaseURL(_ answer: String) -> String? {
        guard let object = object(answer), let base = object["base_url"] as? String,
              let components = URLComponents(string: base), components.scheme == "http",
              components.host == "127.0.0.1", components.port != nil,
              components.percentEncodedPath.count > 1, components.query == nil, components.fragment == nil else {
            return nil
        }
        return ServerRegistry.normalize(url: base)
    }

    /// `vdc_version`. Nil for anything that isn't the engine's JSON with an
    /// `api`, a `status_schema` and its protocol revisions.
    static func version(_ text: String) -> SiloDirectEngineVersion? {
        guard let object = object(text) else { return nil }
        return version(object)
    }

    private static func version(_ object: [String: Any]) -> SiloDirectEngineVersion? {
        guard let vdc = object["vdc"] as? String, let api = integer(object["api"]),
              let schema = integer(object["status_schema"]),
              let revisions = object["protocol_revisions"] as? [String] else { return nil }
        var components: [String: String] = [:]
        for key in ["shunpike", "quic_go", "tailscale", "go", "build"] {
            if let value = object[key] as? String { components[key] = SiloDirectRedactor.scrubVersion(value) }
        }
        return SiloDirectEngineVersion(
            vdc: SiloDirectRedactor.scrubVersion(vdc), api: api, statusSchema: schema,
            protocolRevisions: Set(revisions), components: components)
    }

    /// `vdc_last_start_error`: the code, its name and the HTTP status of the
    /// coordination answer that caused it. `null`, or anything else that
    /// can't be read, is the engine's own `internal`.
    static func startError(_ text: String) -> SiloDirectEngineError {
        guard let object = object(text), let info = errorInfo(object) else {
            return SiloDirectEngineError(code: "internal", message: "")
        }
        return SiloDirectEngineError(code: info.name, message: info.message, number: info.code, httpStatus: info.httpStatus)
    }

    /// `vdc_status`, schema 1. `{}` (a handle the engine no longer has) and
    /// anything unreadable give a state of `unknown` with no path.
    static func status(_ text: String) -> SiloDirectEngineStatus {
        var status = SiloDirectEngineStatus(state: "unknown", ready: false)
        guard let object = object(text), let state = (object["state"] as? String).flatMap(token) else { return status }
        status.state = state
        status.ready = object["ready"] as? Bool ?? false
        let path = (object["path"] as? String).flatMap(token) ?? "none"
        status.path = ["none", "direct", "relayed"].contains(path) ? path : "none"
        status.via = (object["via"] as? String).flatMap(token)
        if let endpoint = object["endpoint"] as? String, !endpoint.isEmpty {
            status.endpointClass = SiloDirectRedactor.endpointClass(endpoint)
        }
        // -1 means "not yet" for these two, which are times, not counts.
        status.timeToFirstReadyMs = integer(object["time_to_first_ready_ms"]).flatMap { $0 >= 0 ? $0 : nil }
        status.timeToDirectMs = integer(object["time_to_direct_ms"]).flatMap { $0 >= 0 ? $0 : nil }
        status.lastEventSequence = integer(object["last_event_seq"]).map { UInt64(max(0, $0)) } ?? 0
        status.error = (object["error"] as? [String: Any]).flatMap(errorInfo)
        status.cause = (object["cause"] as? [String: Any]).flatMap(errorInfo)

        for key in ["path_changes", "reconnects", "network_changes", "panics_recovered", "uptime_ms"] {
            if let value = integer(object[key]) { status.counters[key] = value }
        }
        if let gateway = object["gateway"] as? [String: Any] {
            status.gatewayListening = gateway["listening"] as? Bool ?? true
            status.activeRequests = integer(gateway["active"]) ?? 0
            status.requests = integer(gateway["requests"])
            // The port is the gateway's address: left out.
            flatten(gateway, under: "gateway", skipping: ["port"], into: &status.counters)
        }
        if let coordination = object["coordination"] as? [String: Any] {
            flatten(coordination, under: "coordination", skipping: [], into: &status.counters)
            for (name, value) in coordination {
                guard let name = token(name), let nested = value as? [String: Any] else { continue }
                flatten(nested, under: "coordination.\(name)", skipping: [], into: &status.counters)
                if name == "signal", let connected = nested["connected"] as? Bool {
                    status.counters["coordination.signal.connected"] = connected ? 1 : 0
                }
            }
        }
        if let udp = object["udp"] as? [String: Any] {
            flatten(udp, under: "udp", skipping: [], into: &status.counters)
        }
        return status
    }

    /// `vdc_events`: `{"events":[...],"last_seq":N,"dropped":N,"capacity":N}`.
    static func events(_ text: String) -> SiloDirectEngineEventPage {
        var page = SiloDirectEngineEventPage()
        guard let object = object(text) else { return page }
        page.lastSequence = integer(object["last_seq"]).map { UInt64(max(0, $0)) } ?? 0
        page.dropped = integer(object["dropped"]) ?? 0
        for entry in (object["events"] as? [Any]) ?? [] {
            guard let event = entry as? [String: Any], let sequence = integer(event["seq"]), sequence >= 0,
                  let type = (event["type"] as? String).flatMap(token) else { continue }
            var parsed = SiloDirectEngineEvent(sequence: UInt64(sequence), type: type)
            parsed.code = integer(event["code"])
            parsed.error = (event["error"] as? String).flatMap(token)
            parsed.httpStatus = integer(event["http_status"])
            parsed.op = (event["op"] as? String).flatMap(token)
            parsed.path = (event["path"] as? String).flatMap(token)
            parsed.via = (event["via"] as? String).flatMap(token)
            if let endpoint = event["endpoint"] as? String, !endpoint.isEmpty {
                parsed.endpointClass = SiloDirectRedactor.endpointClass(endpoint)
            }
            parsed.elapsedMs = integer(event["elapsed_ms"])
            parsed.bytes = integer(event["bytes"])
            parsed.count = integer(event["count"])
            parsed.cause = (event["cause"] as? String).flatMap(token)
            parsed.causeCode = integer(event["cause_code"])
            // The engine redacts tickets, tokens and URL paths itself. Its
            // texts still carry addresses and ports, which go here.
            parsed.detail = (event["detail"] as? String).map { SiloDirectRedactor.scrub($0, maxLength: 200) }
            page.events.append(parsed)
            page.lastSequence = max(page.lastSequence, parsed.sequence)
        }
        return page
    }

    /// Whether `vdc_path`'s answer is a direct one.
    static func isDirectVia(_ via: String) -> Bool {
        via == "direct" || via == "direct_mapped_port"
    }

    /// A short lowercase token (letters, digits, `_`, `-`, `.`), or nil.
    static func token(_ value: String) -> String? {
        let lowered = value.lowercased()
        guard !lowered.isEmpty, lowered.count <= 48, lowered.unicodeScalars.allSatisfy({ scalar in
            ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "_" || scalar == "-" || scalar == "."
        }) else { return nil }
        return lowered
    }

    private static func errorInfo(_ object: [String: Any]) -> SiloDirectEngineErrorInfo? {
        guard let code = integer(object["code"]), let name = (object["name"] as? String).flatMap(token) else { return nil }
        let status = integer(object["http_status"]).flatMap { $0 > 0 ? $0 : nil }
        let message = (object["message"] as? String).map { SiloDirectRedactor.scrub($0, maxLength: 200) } ?? ""
        let op = (object["op"] as? String).flatMap(token)
        return SiloDirectEngineErrorInfo(code: code, name: name, message: message, httpStatus: status, op: op)
    }

    /// Adds an object's whole-number members as `prefix.name`. Unix times
    /// are left out: they say when, which a report already knows.
    private static func flatten(_ source: [String: Any], under prefix: String, skipping: Set<String>,
                                into counters: inout [String: Int]) {
        for (key, value) in source {
            guard let name = token(key), !skipping.contains(name), !name.hasSuffix("_time_ms"),
                  let number = integer(value), counters.count < 96 else { continue }
            counters["\(prefix).\(name)"] = number
        }
    }

    /// A JSON whole number. Booleans are not numbers.
    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double == double.rounded(), abs(double) < 9e15 else { return nil }
        return number.intValue
    }

    private static func object(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
