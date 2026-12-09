import Foundation

// The engine as the rest of Vivid sees it. `SiloDirectVDC.swift` is the only
// file that knows the engine's C API; tests use a fake through these
// protocols.

/// What `start` needs. The ticket and the private key are secrets: they go
/// to the engine and nowhere else.
struct SiloDirectEngineConfig: Sendable {
    let plan: SiloDirectPlan
    let ticket: String
    /// 32 bytes.
    let privateKey: Data
    let startTimeoutMs: Int
}

/// What a build of the engine is and speaks (`vdc_version`).
struct SiloDirectEngineVersion: Equatable, Sendable {
    /// The engine's own version, such as `1.0.0`.
    var vdc: String
    /// Counts additions to the C API.
    var api: Int
    var statusSchema: Int
    var protocolRevisions: Set<String>
    /// The versions of what it is built from (`shunpike`, `quic_go`,
    /// `tailscale`, `go`) and its `build` kind.
    var components: [String: String] = [:]

    /// The status schemas and engine major versions Vivid can read.
    static let knownStatusSchemas: Set<Int> = [1]
    static let knownMajors: Set<Int> = [1]

    var major: Int? { vdc.split(separator: ".").first.flatMap { Int($0) } }

    /// Why Vivid can't use this engine, or nil when it can. The API only
    /// grows within a major version, so a newer `api` is fine; another major
    /// or another status schema is not.
    var incompatibility: String? {
        guard let major, Self.knownMajors.contains(major) else { return "engine version \(vdc)" }
        guard api >= 1 else { return "api \(api)" }
        guard Self.knownStatusSchemas.contains(statusSchema) else { return "status schema \(statusSchema)" }
        return nil
    }

    var description: String { "vdc \(vdc) api \(api)" }
}

/// An error the engine reported, with its stable code and name. The message
/// is scrubbed where it is read.
struct SiloDirectEngineErrorInfo: Equatable, Sendable {
    var code: Int
    var name: String
    var message: String = ""
    var httpStatus: Int?
    /// For a status's `cause`: what failed, `registration`, `netmap`,
    /// `signal` or `gateway`.
    var op: String?
}

/// The engine's stable error codes that Vivid acts on (`vdc_error_code`).
enum SiloDirectEngineCode {
    static let invalidConfig = 1
    static let stopped = 5
    static let engineStart = 10
    static let gatewayListen = 11
    static let gatewayClosed = 12
    static let coordinationTimeout = 20
    static let coordinationUnreachable = 21
    static let coordinationStatus = 22
    static let coordinationInvalid = 23
    static let ticketRejected = 24
    static let ticketMissing = 25
    static let signalFailed = 26
    static let readyTimeout = 30
    static let pathNotReady = 31
    static let pathLost = 32
    static let upstreamTransport = 40
    static let upstreamHeaderTimeout = 41
    static let upstreamStall = 42

    /// A failed start with one of these couldn't reach, or was turned away
    /// by, the coordination service. It says nothing about the path.
    static let coordination: Set<Int> = [
        coordinationTimeout, coordinationUnreachable, coordinationStatus, coordinationInvalid, ticketMissing,
        signalFailed, stopped,
    ]
}

/// One reading of a running engine (`vdc_status`, schema 1), already safe to
/// keep: the endpoint is reduced to its class and error text is scrubbed
/// where it is read.
struct SiloDirectEngineStatus: Equatable, Sendable {
    /// `running`, `stopped` or `gateway_closed`; `unknown` for a handle the
    /// engine no longer has.
    var state = "running"
    /// `vdc_ready` succeeded and the path is still direct.
    var ready = true
    /// The path class: `none`, `direct` or `relayed`.
    var path = "none"
    /// How it is reached: as `path`, or `direct_mapped_port`.
    var via: String?
    /// `public_ipv4`, `private_ipv4`, `cgnat_ipv4`, `ipv6`, `private_ipv6`,
    /// `loopback` or `other`. Nil without a direct path.
    var endpointClass: String?
    /// Nil until it has happened.
    var timeToFirstReadyMs: Int?
    var timeToDirectMs: Int?
    var gatewayListening = true
    /// Requests the gateway is carrying now.
    var activeRequests = 0
    var requests: Int?
    /// The last error of any kind. A wait for the path that ran out
    /// (`ready_timeout`) replaces whatever led to it.
    var error: SiloDirectEngineErrorInfo?
    /// Why there is no path: the last failure of something a direct path
    /// depends on (coordination, signalling, the ticket, the gateway), which
    /// later errors don't replace. Nil when those work as far as the engine
    /// knows, and from an engine that doesn't report it.
    var cause: SiloDirectEngineErrorInfo?
    var lastEventSequence: UInt64 = 0
    /// Every count the engine reports, by dotted name: `gateway.status_421`,
    /// `coordination.registration.failed`, `udp.udp4_packets`,
    /// `path_changes` and so on. Ports, the handle and times are left out.
    var counters: [String: Int] = [:]

    /// The gateway stopped listening: its URLs are dead until a restart.
    var isGatewayClosed: Bool { state == "gateway_closed" || !gatewayListening }

    /// A confirmed direct path through a listening gateway.
    var isDirect: Bool { path == "direct" && ready && !isGatewayClosed && state == "running" }

    /// The path is direct again after a drop, but the engine hasn't been
    /// asked to confirm it since: `vdc_ready` has to be called once more.
    var needsReadiness: Bool { path == "direct" && !ready && !isGatewayClosed && state == "running" }

    /// Requests that failed because of the transport, since the engine
    /// started: 421s the gateway made or the server sent, and responses cut
    /// off after their headers. Requests the player gave up are not in it.
    var transportFailures: Int {
        ["gateway.gateway_421", "gateway.upstream_421", "gateway.streams_aborted"].reduce(0) { $0 + (counters[$1] ?? 0) }
    }
}

/// One line of the engine's event log (`vdc_events`), scrubbed: the endpoint
/// is its class and the detail has no address in it.
struct SiloDirectEngineEvent: Equatable, Sendable {
    var sequence: UInt64
    /// `ready`, `path_change`, `ticket_rejected`, `gateway_421` and so on.
    var type: String
    var code: Int?
    /// The code's name, such as `path_lost`.
    var error: String?
    var httpStatus: Int?
    /// The coordination operation, the HTTP method, or the log level.
    var op: String?
    var path: String?
    var via: String?
    var endpointClass: String?
    var elapsedMs: Int?
    var bytes: Int?
    /// How many times it repeated within two seconds.
    var count: Int?
    /// The name and code of the failure behind this event, such as the
    /// refused ticket behind a `ready_timeout`.
    var cause: String?
    var causeCode: Int?
    var detail: String?

    var isTicketRejection: Bool { type == "ticket_rejected" || code == SiloDirectEngineCode.ticketRejected }
    var isGatewayClosed: Bool { type == "gateway_closed" || code == SiloDirectEngineCode.gatewayClosed }
}

/// Events after a sequence number, and where to read from next.
struct SiloDirectEngineEventPage: Equatable, Sendable {
    var events: [SiloDirectEngineEvent] = []
    var lastSequence: UInt64 = 0
    /// Events the engine's ring no longer held.
    var dropped = 0
}

/// A start that failed (`vdc_last_start_error`), with the failed session's
/// own events from the process's ring.
struct SiloDirectEngineError: Error, Equatable, Sendable {
    /// The code's stable name, such as `coordination_timeout`.
    var code: String
    /// Scrubbed.
    var message: String
    var number: Int = 3
    var httpStatus: Int?
    var events: [SiloDirectEngineEvent] = []

    /// The server refused the ticket: enrol again.
    var isTicketRejection: Bool {
        number == SiloDirectEngineCode.ticketRejected || httpStatus == 401 || httpStatus == 403
    }
}

/// A loaded engine library. Loading starts the Go runtime, which can't be
/// unloaded, so there is at most one of these per process.
protocol SiloDirectEngine: AnyObject, Sendable {
    var version: SiloDirectEngineVersion { get }
    /// `nodekey:<64 hex>` for a 32-byte private key.
    func publicNodeKey(privateKey: Data) -> String?
    /// Blocks until the first registration and netmap, or the timeout.
    /// Throws `SiloDirectEngineError`.
    func start(_ config: SiloDirectEngineConfig) throws -> any SiloDirectEngineSession
}

/// One running engine with its loopback gateway. Every call is thread-safe.
protocol SiloDirectEngineSession: AnyObject, Sendable {
    /// `http://127.0.0.1:<port>/<secret>`.
    var baseURL: String { get }
    /// Blocks until both directions of the direct path are confirmed, or the
    /// timeout.
    func waitUntilReady(timeoutMs: Int32) -> Bool
    @discardableResult func setTicket(_ ticket: String) -> Bool
    func status() -> SiloDirectEngineStatus
    /// Events after `sequence`.
    func events(since sequence: UInt64) -> SiloDirectEngineEventPage
    func networkChanged()
    /// Blocks until the gateway, the coordination client and the sockets
    /// are closed.
    func stop()
}

/// How the connection gets its engine. Production loads the bundled
/// framework; tests hand in a fake.
struct SiloDirectEngineProvider: Sendable {
    /// Whether an engine could be loaded at all, without loading it.
    let isAvailable: @Sendable () -> Bool
    /// Loads it. Called at most once per process by the production provider.
    let load: @Sendable () -> Result<any SiloDirectEngine, SiloDirectRefusal>

    static let bundled = SiloDirectEngineProvider(
        isAvailable: { SiloDirectEngineLoader.isEmbedded },
        load: { SiloDirectEngineLoader.load() }
    )
}
