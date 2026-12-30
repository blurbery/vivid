import Foundation
import Network
import os
import OSLog

extension Notification.Name {
    /// Posted on the main thread when `ConnectionMonitor.isOnMobileData`
    /// or `isOnCellular` changes.
    static let vividMobileDataChanged = Notification.Name("vivid.connection.mobileDataChanged")
}

/// The app's connection state: whether the device has a network path, and
/// whether the server answers, learned from the outcome of every `HTTPClient`
/// request. Screens use it to tell cached data shown during an outage from a
/// healthy session, and playback entry points check it before opening a
/// player that can't stream.
///
/// Server status is optimistic: `.unknown` counts as reachable, so nothing is
/// blocked before a failure has been seen. Any HTTP response, a 4xx or 5xx
/// included, proves the server is up; only transport failures (refused,
/// timed out, DNS) mark it unreachable, and only the second in a row. The
/// first asks the server once more straight away, so one dropped request
/// (a socket that went stale while the app was suspended) doesn't flip the
/// state. While it's unreachable a loop probes the server after 3 seconds
/// and then every 15, so the state recovers by itself. The probe is `GET /api/v1/health` for
/// Silo and the public system info route for Emby and Jellyfin, whose
/// requests report their outcomes here through `ServerRouteCoordinator`.
@MainActor
@Observable
final class ConnectionMonitor {
    static let shared = ConnectionMonitor()

    enum ServerStatus {
        case unknown
        case reachable
        case unreachable
    }

    /// The device has a usable network path (Wi-Fi, cellular or wired).
    private(set) var isDeviceOnline = true
    /// The path is one iOS counts as expensive (cellular, or a Personal
    /// Hotspot) or has Low Data Mode on. Emby and Jellyfin series monitoring
    /// waits for another while Download over Wi-Fi only is on.
    private(set) var isOnExpensiveNetwork = false
    /// The path is cellular, a Personal Hotspot or in Low Data Mode, for the
    /// Mobile Data choice in Settings > Playback and for a download waiting
    /// for Wi-Fi. Unlike `isOnExpensiveNetwork` it covers 5G with Allow More
    /// Data on 5G on, which iOS treats like Wi-Fi. Posts
    /// `vividMobileDataChanged`.
    private(set) var isOnMobileData = false
    /// The path is cellular itself, which is all that Download over Wi-Fi Only
    /// ruled out in earlier versions. Posts `vividMobileDataChanged` too.
    private(set) var isOnCellular = false
    private(set) var serverStatus: ServerStatus = .unknown

    /// Gate for starting server work. `.unknown` passes, so the first request
    /// after launch is never blocked.
    var isServerReachable: Bool { isDeviceOnline && serverStatus != .unreachable }

    /// Drives the offline UI: true only once a failure has been seen or the
    /// device itself is offline.
    var isOffline: Bool { !isDeviceOnline || serverStatus == .unreachable }

    /// Transport failures in a row that mark the server unreachable.
    static let failuresBeforeUnreachable = 2
    /// Transport failures since the server last answered. Not observed:
    /// nothing redraws for it, and it is written after every request.
    @ObservationIgnored private(set) var consecutiveFailures = 0
    /// Steps each time the count starts again (a reply, or the network
    /// coming back), so a GET that is sent again can tell whether its first
    /// failure still stands when the second one comes in.
    @ObservationIgnored private(set) var failureEpoch = 0

    /// Whether a GET that got no reply is worth one quiet second attempt:
    /// not while the device is offline, the server is marked unreachable or
    /// a first failure is being checked, when it would only double the wait.
    var allowsTransientRetry: Bool {
        isDeviceOnline && serverStatus != .unreachable && consecutiveFailures == 0
    }

    /// `isDeviceOnline` for code that isn't on the main actor, such as the
    /// text of an error.
    nonisolated static var isDeviceOnlineSnapshot: Bool { deviceOnlineSnapshot.withLock { $0 } }
    private nonisolated static let deviceOnlineSnapshot = OSAllocatedUnfairLock(initialState: true)

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.vivid.app",
        category: "ConnectionMonitor"
    )
    private static let probeSpacing: Duration = .seconds(15)
    /// The wait before the loop's first probe, so a server that was only
    /// away for a moment isn't shown as unreachable for a full 15 seconds.
    private static let firstProbeDelay: Duration = .seconds(3)

    private let pathMonitor = NWPathMonitor()
    /// The first network path has arrived, so the path state is real rather
    /// than the optimistic default.
    private(set) var hasInitialPath = false
    private var probeLoop: Task<Void, Never>?
    /// The check that follows a first failure, so only one runs at a time.
    private var failureCheck: Task<Bool, Never>?
    /// `failureEpoch` when that check began, so a reply it already had counts.
    private var failureCheckEpoch = 0
    /// Stands in for the probe in tests, so one can't reach a real server
    /// and change the state behind the test.
    var probeOverride: (@MainActor () async -> Bool)?

    /// The kinds of interface the current path can use, so a move between
    /// networks (Wi-Fi to cellular, joining a wired network) can be told
    /// apart from churn on the same one. Never traced or logged.
    private var pathInterfaceKinds: Set<String> = []

    /// Steps each time the device moves to another kind of network, goes
    /// offline or comes back. Work prepared over one network (the next
    /// episode's start, say) compares it to tell the network has changed
    /// since. Not observed: nothing redraws for it.
    @ObservationIgnored private(set) var pathGeneration = 0

    /// What a change of state sets off elsewhere in the app.
    struct Effects: Sendable {
        /// Asks a server with several addresses which one answers.
        var checkRoutes: @MainActor @Sendable () -> Void
        var reportServerReachable: @MainActor @Sendable (Bool) -> Void
        /// `isOffline` went from true to false.
        var connectionReturned: @MainActor @Sendable () -> Void

        static let live = Effects(
            checkRoutes: { ServerRouteCoordinator.shared.scheduleActiveServerCheck() },
            reportServerReachable: { AppHealthMonitor.serverReachabilityChanged($0) },
            connectionReturned: { VividConnectionReturn.announce() }
        )
    }
    private let effects: Effects

    /// A monitor of a test's own. It watches no network path, and only its
    /// `effects` and `probe` are called, so it can't reach a real server or
    /// change the app's state.
    init(effects: Effects, probe: @escaping @MainActor () async -> Bool) {
        self.effects = effects
        probeOverride = probe
    }

    private init() {
        effects = .live
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            let expensive = path.isExpensive || path.isConstrained
            let cellular = path.usesInterfaceType(.cellular)
            let mobileData = expensive || cellular
            let kinds = Set(path.availableInterfaces.map { String(describing: $0.type) })
            Task { @MainActor in
                if self?.isOnExpensiveNetwork != expensive { self?.isOnExpensiveNetwork = expensive }
                if self?.isOnMobileData != mobileData || self?.isOnCellular != cellular {
                    self?.isOnMobileData = mobileData
                    self?.isOnCellular = cellular
                    NotificationCenter.default.post(name: .vividMobileDataChanged, object: nil)
                }
                self?.devicePathChanged(online: online)
                self?.interfacesChanged(kinds)
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "com.vivid.connection-monitor"))
    }

    // MARK: - Signals from HTTPClient

    /// An HTTP response arrived, so the server is up whatever the status code.
    ///
    /// This runs after every request, so only the change to reachable is
    /// traced and reported. The health report writes to UserDefaults, and a
    /// defaults write makes iCloud preference sync re-read the server's
    /// settings, whose reply lands back here: reporting every time caused a
    /// settings request every few seconds.
    func noteServerResponded() {
        let wasOffline = isOffline
        startFailureCountAgain()
        if serverStatus != .reachable {
            Self.logger.info("Server marked reachable")
            trace("server reachable", outcome: "reachable")
            effects.reportServerReachable(true)
        }
        serverStatus = .reachable
        stopProbing()
        announceReturn(wasOffline: wasOffline)
    }

    /// A request failed with no HTTP response. Callers don't report
    /// cancellations here. The first failure since the server last answered
    /// only asks it again; the second in a row, which that check's own
    /// failure can be, marks it unreachable. `askedTwiceSince` is for a GET
    /// whose second attempt failed too, with the `failureEpoch` its first
    /// failure saw: the server has already been asked again, so it counts
    /// as both, unless a reply or a new network came between the two, when
    /// the first no longer counts. Traced once per outage, not once per
    /// failure.
    func noteServerUnreachable(askedTwiceSince firstFailureEpoch: Int? = nil) {
        guard serverStatus != .unreachable else { return }
        let askedTwice = firstFailureEpoch != nil && firstFailureEpoch == failureEpoch
        consecutiveFailures += askedTwice ? Self.failuresBeforeUnreachable : 1
        guard consecutiveFailures >= Self.failuresBeforeUnreachable else {
            checkAfterFirstFailure()
            return
        }
        Self.logger.info("Server marked unreachable")
        trace("server unreachable", level: .warning, outcome: "unreachable")
        serverStatus = .unreachable
        effects.reportServerReachable(false)
        startProbing()
        // A server with other addresses may still answer at one of them.
        effects.checkRoutes()
    }

    /// Call after a change that may have ended an outage.
    private func announceReturn(wasOffline: Bool) {
        guard wasOffline, !isOffline else { return }
        effects.connectionReturned()
    }

    private func startFailureCountAgain() {
        consecutiveFailures = 0
        failureEpoch &+= 1
    }

    /// Asks the server again straight after a first failure. The answer, or
    /// the lack of one, reaches `noteServerResponded` or
    /// `noteServerUnreachable` through the request path like any other.
    private func checkAfterFirstFailure() {
        // A server with other addresses may still answer at one of them.
        effects.checkRoutes()
        guard failureCheck == nil, isDeviceOnline else { return }
        trace("first failure, asking again", outcome: "unconfirmed")
        failureCheckEpoch = failureEpoch
        failureCheck = Task { [weak self] in
            let answered = await self?.probeServer() ?? false
            self?.failureCheck = nil
            return answered
        }
    }

    /// Whether the server is away, for a request it has just not answered.
    /// Known already when it is marked unreachable. Otherwise the check that
    /// first failure started decides, or a new one when none is running. Any
    /// reply in the meantime, an error status included, means it is up.
    func isServerStillAway() async -> Bool {
        await Self.isStillAway(isReachable: isServerReachable, runningCheck: failureCheck, checkEpoch: failureCheckEpoch,
                               epoch: { self.failureEpoch }, probe: { await self.probeServer() })
    }

    static func isStillAway(isReachable: Bool, runningCheck: Task<Bool, Never>?, checkEpoch: Int, epoch: () -> Int,
                            probe: () async -> Bool) async -> Bool {
        guard isReachable else { return true }
        let before = runningCheck == nil ? epoch() : checkEpoch
        let answered = if let runningCheck { await runningCheck.value } else { await probe() }
        return !answered && epoch() == before
    }

    // MARK: - Probing

    /// One health check of the server in use. It goes through `HTTPClient`
    /// for Silo and the account's own connection for Emby and Jellyfin, whose
    /// outcome reporting updates `serverStatus`.
    @discardableResult
    func probeServer() async -> Bool {
        if let probeOverride { return await probeOverride() }
        switch MediaServerProvider.active {
        case .silo:
            do {
                let _: HealthStatus = try await HTTPClient.shared.get("/api/v1/health")
                return true
            } catch {
                return false
            }
        case .emby:
            guard let connection = try? await EmbyConnection.current() else { return false }
            return await connection.answersProbe()
        case .jellyfin:
            guard let connection = try? await JellyfinConnection.current() else { return false }
            return await connection.answersProbe()
        }
    }

    /// Waits, up to `timeout` seconds, for the first network path, so launch
    /// decisions (such as opening on Downloads when offline) don't read the
    /// optimistic default.
    func waitForInitialPath(timeout: TimeInterval = 1.0) async {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while !hasInitialPath, ContinuousClock.now < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    // MARK: - Internals

    /// The monitor repeats paths on interface churn (Wi-Fi roaming, a VPN
    /// reconfiguring), so only a change in whether the device is online
    /// counts. Only that boolean is traced, never the interface, SSID or
    /// anything else about the path that could reveal a location.
    private func devicePathChanged(online: Bool) {
        Self.deviceOnlineSnapshot.withLock { $0 = online }
        hasInitialPath = true
        guard online != isDeviceOnline else { return }
        let wasOffline = isOffline
        isDeviceOnline = online
        pathGeneration &+= 1
        AppHealthMonitor.deviceOnlineChanged(online)
        let state = online ? "online" : "offline"
        Self.logger.info("Device network path: \(state, privacy: .public)")
        trace("device network path changed", level: online ? .info : .warning, outcome: state)

        guard online else {
            stopProbing()
            return
        }
        // A failure counted on the network the device has just left says
        // nothing about this one.
        if serverStatus != .unreachable { startFailureCountAgain() }
        // Probing pauses while offline, so pick it up again and check now
        // rather than waiting for the next request.
        if serverStatus == .unreachable {
            startProbing()
            Task { await self.probeServer() }
        }
        announceReturn(wasOffline: wasOffline)
    }

    /// Moving to another kind of network can change which of a server's
    /// addresses answers (a local name only works at home), so the address
    /// in use is checked again. Servers with one address aren't affected.
    private func interfacesChanged(_ kinds: Set<String>) {
        defer { pathInterfaceKinds = kinds }
        guard hasInitialPath, !pathInterfaceKinds.isEmpty, kinds != pathInterfaceKinds, isDeviceOnline else { return }
        pathGeneration &+= 1
        effects.checkRoutes()
    }

    /// Arming is traced once; ticks aren't. A failed Silo probe is already
    /// traced by HTTPClient and the recovery by `noteServerResponded`.
    private func startProbing() {
        guard probeLoop == nil, isDeviceOnline else { return }
        trace("reprobe loop armed", outcome: "unreachable")
        probeLoop = Task { [weak self] in
            var delay = Self.firstProbeDelay
            while !Task.isCancelled {
                try? await Task.sleep(for: delay)
                delay = Self.probeSpacing
                guard !Task.isCancelled,
                      let self,
                      self.serverStatus == .unreachable,
                      self.isDeviceOnline
                else { return }
                self.effects.checkRoutes()
                await self.probeServer()
            }
        }
    }

    private func stopProbing() {
        probeLoop?.cancel()
        probeLoop = nil
    }

    private func trace(_ message: String, level: DiagnosticsLogLevel = .info, outcome: String) {
        #if os(iOS) || os(tvOS)
        DiagTrace.log(.essential, level: level, category: .network, tag: "Reach",
                      message: message, attrs: ["outcome": .string(outcome)])
        #endif
    }
}
