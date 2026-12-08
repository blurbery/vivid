import Foundation
import OSLog

/// What one of a server's addresses answered when it was checked.
enum ServerAddressAnswer: Equatable, Sendable {
    /// A server of the right type answered. `remoteServerID` is the identity
    /// it reported, or nil for a server too old to report one.
    case answered(remoteServerID: String?)
    case unreachable
}

/// Checks one address without credentials: whether the server answers there,
/// and which server it is. Nothing is saved and `ConnectionMonitor` isn't
/// told, so checking an address that doesn't answer never marks the server
/// itself unreachable.
enum ServerAddressProbe {
    static let timeout: TimeInterval = 5

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        // An HTTPS address never follows a redirect down to plain HTTP on a
        // public host, as for every other Silo request.
        return URLSession(configuration: configuration, delegate: PlainHTTPRedirectGuard.SessionDelegate.shared,
                          delegateQueue: nil)
    }()

    private enum Reply {
        case object([String: Any])
        /// The host answered, but not with a JSON object.
        case other
        /// Nothing answered: refused, timed out, no route or a bad address.
        case transportFailure
    }

    /// The whole check, however many requests it makes, ends after
    /// `timeout` seconds.
    static func check(_ address: String, provider: MediaServerProvider) async -> ServerAddressAnswer {
        await withTaskGroup(of: ServerAddressAnswer?.self) { group in
            group.addTask { await checkWithoutDeadline(address, provider: provider) }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .unreachable
        }
    }

    private static func checkWithoutDeadline(_ address: String, provider: MediaServerProvider) async -> ServerAddressAnswer {
        switch provider {
        case .silo:
            // Silo reports a stable `server_id` at every address. A server
            // older than that endpoint still counts once it answers health.
            // Nothing answering at all ends the check at once.
            guard let base = URL(string: ServerRegistry.normalize(url: address)) else { return .unreachable }
            let identity = await get(base.appendingSiloPath("/api/v2/system/identity"))
            switch identity {
            case .transportFailure: return .unreachable
            case .object(let object):
                if let id = object["server_id"] as? String, !id.isEmpty { return .answered(remoteServerID: id) }
            case .other: break
            }
            guard !Task.isCancelled else { return .unreachable }
            if case .object(let health) = await get(base.appendingSiloPath("/api/v1/health")), health["status"] != nil {
                return .answered(remoteServerID: nil)
            }
            guard !Task.isCancelled else { return .unreachable }
            if case .object(let info) = await get(base.appendingSiloPath("/api/v2/system/info")), info["api_major"] is Int {
                return .answered(remoteServerID: nil)
            }
            return .unreachable
        case .emby, .jellyfin:
            // Built as each provider builds its own requests, so Emby's
            // `/emby` prefix is used just as it is for signing in.
            let url: URL?
            if provider == .emby {
                url = try? EmbyConnection.url(serverURL: address, path: "/System/Info/Public")
            } else {
                url = try? JellyfinConnection.url(serverURL: address, path: "/System/Info/Public")
            }
            guard case .object(let info) = await get(url),
                  let id = info["Id"] as? String, info["Version"] is String else { return .unreachable }
            return .answered(remoteServerID: id.isEmpty ? nil : id)
        }
    }

    private static func get(_ url: URL?) async -> Reply {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return .transportFailure }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request) else { return .transportFailure }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .other }
        return .object(object)
    }
}

private extension URL {
    /// The address with a Silo API path after any path it already has, such
    /// as a reverse proxy's prefix.
    func appendingSiloPath(_ path: String) -> URL? {
        URL(string: absoluteString + path)
    }
}

/// Which address to use, decided from answers as they arrive.
///
/// The identity to match is the saved one, or else the one the main address
/// reports. While it's known, only an address reporting that same identity
/// counts; one reporting none could be any server, such as another device at
/// the same local address on a different network. Only a server that has
/// never reported an identity (a Silo server older than that endpoint) is
/// accepted on its answer alone. With a current address to keep, it's kept
/// for as long as it answers; otherwise the first usable address wins.
struct ServerRouteDecision {
    enum Outcome: Equatable {
        case use(String)
        case wait
        case none
    }

    let addresses: [String]
    let current: String?
    let expectedRemoteID: String?
    private(set) var answers: [(address: String, answer: ServerAddressAnswer)] = []

    init(addresses: [String], current: String?, expectedRemoteID: String?) {
        self.addresses = addresses
        self.current = current.flatMap { current in addresses.first { $0 == current } }
        self.expectedRemoteID = expectedRemoteID
    }

    mutating func record(_ answer: ServerAddressAnswer, for address: String) -> Outcome {
        if !answers.contains(where: { $0.address == address }) { answers.append((address, answer)) }
        return outcome
    }

    /// The identity the server must report: the saved one, or else the one
    /// its main address reported.
    var requiredRemoteID: String? {
        if let expectedRemoteID { return expectedRemoteID }
        guard let main = addresses.first,
              case .answered(let id)? = answers.first(where: { $0.address == main })?.answer else { return nil }
        return id
    }

    func isUsable(_ address: String) -> Bool {
        guard case .answered(let id)? = answers.first(where: { $0.address == address })?.answer else { return false }
        guard let required = requiredRemoteID else { return true }
        return id == required
    }

    private var pending: [String] { addresses.filter { address in !answers.contains { $0.address == address } } }

    var outcome: Outcome {
        if let current {
            if isUsable(current) { return .use(current) }
            if pending.contains(current) { return .wait }
        }
        // Without a saved identity, the main address decides which identity
        // counts, so another address waits until it has answered or failed.
        let mainPending = addresses.first.map { pending.contains($0) } ?? false
        for entry in answers where isUsable(entry.address) {
            if expectedRemoteID == nil, mainPending, entry.address != addresses.first { continue }
            return .use(entry.address)
        }
        return pending.isEmpty ? .none : .wait
    }
}

/// Moves requests between a saved server's addresses: at launch and when a
/// saved profile is opened it uses whichever address answers first; after
/// that it keeps the address in use for as long as it answers, and only
/// moves when it stops (a request fails to reach the server, the network
/// changes or Vivid comes back from the background). A server with one
/// address is never checked, so it behaves exactly as before.
@MainActor
final class ServerRouteCoordinator {
    static let shared = ServerRouteCoordinator()

    enum Mode {
        /// Use the first address that answers.
        case fastest
        /// Keep the address in use while it answers.
        case keepCurrent
    }

    /// How long launch and opening a profile wait for an answer before going
    /// ahead with the address used last; the check then finishes in the
    /// background.
    static let waitBeforeContinuing: Duration = .seconds(3)

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.vivid.app",
        category: "ServerRoutes"
    )

    private let registry: ServerRegistry
    private let probe: @Sendable (String, MediaServerProvider) async -> ServerAddressAnswer
    private let addressesChanged: @MainActor (String) -> Void
    private var runningCheck: Task<Void, Never>?
    private var needsRecheck = false
    private var scheduledCheck: Task<Void, Never>?
    private var inactiveRefresh: Task<Void, Never>?
    private var wasInBackground = false

    init(registry: ServerRegistry = .shared,
         probe: @escaping @Sendable (String, MediaServerProvider) async -> ServerAddressAnswer = ServerAddressProbe.check,
         addressesChanged: @escaping @MainActor (String) -> Void = { TVSavedAccountStore.shared.serverAddressesChanged(serverID: $0) }) {
        self.registry = registry
        self.probe = probe
        self.addressesChanged = addressesChanged
    }

    // MARK: - Choosing an address

    /// Whether `address` answers as `entry`'s server: with the saved
    /// identity when one is known, or at all for a server that has never
    /// reported one. Used before credentials go to another of its addresses.
    func answersAsSameServer(_ address: String, entry: ServerEntry) async -> Bool {
        let answer = await probe(address, MediaServerProvider.forServerID(entry.id))
        guard case .answered(let reported) = answer else { return false }
        guard let expected = entry.remoteServerID else { return true }
        return reported == expected
    }

    /// Checks `entry`'s addresses together and returns the one to use, or nil
    /// when none answered as this server. It also saves the identity the
    /// main address reported, when none was saved yet.
    func chooseAddress(for entry: ServerEntry, current: String?) async -> String? {
        let provider = MediaServerProvider.forServerID(entry.id)
        var decision = ServerRouteDecision(addresses: entry.addresses, current: current,
                                           expectedRemoteID: entry.remoteServerID)
        let probe = self.probe
        // A current address is asked first, alone: while it answers there's
        // nothing to compare, so the other addresses aren't contacted.
        let order = current.map { current in [current] } ?? []
        var chosen: String?
        var decided = false
        for address in order where entry.addresses.contains(address) {
            switch decision.record(await probe(address, provider), for: address) {
            case .use(let address): chosen = address; decided = true
            case .none: decided = true
            case .wait: break
            }
        }
        if !decided {
            let remaining = entry.addresses.filter { !order.contains($0) }
            chosen = await withTaskGroup(of: (String, ServerAddressAnswer).self) { group in
                for address in remaining {
                    group.addTask { (address, await probe(address, provider)) }
                }
                while let result = await group.next() {
                    switch decision.record(result.1, for: result.0) {
                    case .use(let address):
                        group.cancelAll()
                        return address
                    case .none:
                        group.cancelAll()
                        return nil
                    case .wait:
                        continue
                    }
                }
                return nil
            }
        }
        if entry.remoteServerID == nil,
           case .answered(let id?)? = decision.answers.first(where: { $0.address == entry.url })?.answer {
            registry.learnRemoteServerID(id, forServerID: entry.id)
        }
        return chosen
    }

    /// Checks the active server's addresses and moves requests to the one to
    /// use. Does nothing for a server with only its main address, or while
    /// the device is offline. Checks run one at a time; one asked for while
    /// another runs happens straight after it.
    func checkActiveServer(mode: Mode) async {
        // A check asked for while another runs waits for it (suspending, so
        // the running one can finish), then runs in its own mode. The
        // running check clears `runningCheck` itself before it ends, so a
        // waiter never finds a finished check still marked as running.
        while let running = runningCheck {
            await running.value
        }
        let check = Task {
            await self.performActiveServerCheck(mode: mode)
            self.runningCheck = nil
        }
        runningCheck = check
        await check.value
    }

    private func performActiveServerCheck(mode: Mode) async {
        guard let entry = registry.activeServer, entry.addresses.count > 1,
              ConnectionMonitor.shared.isDeviceOnline else { return }
        let current = registry.activeServerRoute
        guard let chosen = await chooseAddress(for: entry, current: mode == .keepCurrent ? current : nil),
              !Task.isCancelled, registry.activeServerId == entry.id,
              // Another check may have moved it meanwhile.
              registry.activeServerRoute == current, chosen != current else { return }
        if await registry.useAddress(chosen, forServerID: entry.id) {
            Self.logger.info("Moved requests to another of the server's addresses")
            await ConnectionMonitor.shared.probeServer()
        }
    }

    /// Like `checkActiveServer(mode: .fastest)`, but goes ahead after
    /// `waitBeforeContinuing` and lets the check finish in the background,
    /// so launch isn't held up by addresses that don't answer.
    func checkActiveServerBeforeContinuing() async {
        guard let entry = registry.activeServer, entry.addresses.count > 1 else { return }
        let check = Task { await self.checkActiveServer(mode: .fastest) }
        await Self.waitAtMost(Self.waitBeforeContinuing, for: check)
    }

    /// Starts a keep-current check in the background. Used for signals that
    /// can repeat quickly: failed requests, network changes and returning to
    /// the foreground. One that arrives while a check runs makes it run
    /// once more afterwards rather than being dropped.
    func scheduleActiveServerCheck() {
        guard let entry = registry.activeServer, entry.addresses.count > 1 else { return }
        guard scheduledCheck == nil else {
            needsRecheck = true
            return
        }
        scheduledCheck = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.needsRecheck = false
                await self.checkActiveServer(mode: .keepCurrent)
            } while self.needsRecheck && !Task.isCancelled
            self.scheduledCheck = nil
        }
    }

    /// Before signing in to or opening a saved server, chooses the address
    /// that answers first, so the sign-in and the first requests go there.
    /// A server that isn't active only has its choice saved; the active one
    /// keeps the address in use while it answers. Waits at most
    /// `waitBeforeContinuing`; a slower answer is still saved for next time.
    func prepareServer(id: String) async {
        guard let entry = registry.entry(with: id), entry.addresses.count > 1 else { return }
        if id == registry.activeServerId {
            scheduleActiveServerCheck()
            return
        }
        guard ConnectionMonitor.shared.isDeviceOnline else { return }
        let check = Task {
            if let chosen = await self.chooseAddress(for: entry, current: nil), self.registry.activeServerId != id {
                await self.registry.useAddress(chosen, forServerID: id)
            }
        }
        await Self.waitAtMost(Self.waitBeforeContinuing, for: check)
    }

    // MARK: - Lifecycle

    func enteredBackground() {
        wasInBackground = true
    }

    /// Back from the background (not just from Control Center or a sign-in
    /// sheet): the network may have changed meanwhile.
    func enteredForeground() {
        guard wasInBackground else { return }
        wasInBackground = false
        scheduleActiveServerCheck()
        refreshInactiveServers()
    }

    /// Saves which address answers for every other saved server with more
    /// than one, so their profile pictures and searches across profiles use
    /// one that works here. It never touches the active server's requests.
    func refreshInactiveServers() {
        guard inactiveRefresh == nil, ConnectionMonitor.shared.isDeviceOnline else { return }
        let others = registry.entries.filter { $0.id != registry.activeServerId && $0.addresses.count > 1 }
        guard !others.isEmpty else { return }
        inactiveRefresh = Task { [weak self] in
            guard let self else { return }
            for entry in others where !Task.isCancelled {
                if let chosen = await self.chooseAddress(for: entry, current: nil), self.registry.activeServerId != entry.id {
                    await self.registry.useAddress(chosen, forServerID: entry.id)
                }
            }
            self.inactiveRefresh = nil
        }
    }

    /// Returns when `task` finishes or `limit` passes, whichever is first;
    /// the task carries on either way.
    private static func waitAtMost(_ limit: Duration, for task: Task<Void, Never>) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resume = ResumeOnce(continuation)
            Task { await task.value; resume.resume() }
            Task { try? await Task.sleep(for: limit); resume.resume() }
        }
    }

    // MARK: - Editing addresses

    enum AddressChangeFailure: Error, Equatable {
        case invalid
        case alreadyAdded
        case otherServer
        case limitReached
        case unreachable
        case differentServer
        case notSaved
    }

    /// Adds an address the user typed to a saved server, once it answers as
    /// the same server. Without a scheme, HTTPS is tried first and, for a
    /// local address, plain HTTP after it, as when adding a server. The
    /// address is saved in the form that answered.
    func addAddress(_ typed: String, toServerID id: String) async -> Result<String, AddressChangeFailure> {
        guard let entry = registry.entry(with: id) else { return .failure(.notSaved) }
        guard entry.addresses.count <= ServerRegistry.maximumAlternateAddresses else { return .failure(.limitReached) }
        let provider = MediaServerProvider.forServerID(id)
        let candidates: [String]
        switch ServerAddressForm.candidates(typed: typed, portField: "", choice: .auto, provider: provider,
                                            spelling: ServerRegistry.lowercasedAddress) {
        case .success(let addresses): candidates = addresses
        case .failure: return .failure(.invalid)
        }
        guard !candidates.isEmpty else { return .failure(.invalid) }
        let candidateKeys = candidates.map(ServerRegistry.comparisonKey(for:))
        let ownKeys = Set(entry.addresses.map(ServerRegistry.comparisonKey(for:)))
        if candidateKeys.contains(where: ownKeys.contains) { return .failure(.alreadyAdded) }
        let otherKeys = Set(registry.entries.filter { $0.id != id }.flatMap(\.addresses).map(ServerRegistry.comparisonKey(for:)))
        if candidateKeys.contains(where: otherKeys.contains) { return .failure(.otherServer) }

        // The identity to match: the saved one, or what the main address
        // reports now. Without either, the server has never reported one.
        var expectedID = entry.remoteServerID
        var learnedID: String?
        if expectedID == nil, case .answered(let id?) = await probe(entry.url, provider) {
            expectedID = id
            learnedID = id
        }
        guard !Task.isCancelled else { return .failure(.unreachable) }
        var sawDifferentServer = false
        for candidate in candidates {
            guard !Task.isCancelled else { return .failure(.unreachable) }
            guard case .answered(let reported) = await probe(candidate, provider) else { continue }
            if let expectedID, reported != expectedID {
                sawDifferentServer = true
                continue
            }
            guard !Task.isCancelled else { return .failure(.unreachable) }
            // Read again: the list may have changed while checking.
            guard let latest = registry.entry(with: id) else { return .failure(.notSaved) }
            guard latest.addresses.count <= ServerRegistry.maximumAlternateAddresses else { return .failure(.limitReached) }
            guard registry.setAlternateAddresses((latest.alternateURLs ?? []) + [candidate], remoteServerID: learnedID,
                                                 forServerID: id) else { return .failure(.notSaved) }
            addressesChanged(id)
            return .success(registry.savedAddress(candidate, forServerID: id) ?? candidate)
        }
        return .failure(sawDifferentServer ? .differentServer : .unreachable)
    }

    /// Removes one of a server's extra addresses. Requests using it move to
    /// the main address at once, then to whichever address answers.
    @discardableResult
    func removeAddress(_ address: String, fromServerID id: String) async -> Bool {
        guard let entry = registry.entry(with: id) else { return false }
        let key = ServerRegistry.comparisonKey(for: address)
        guard ServerRegistry.comparisonKey(for: entry.url) != key else { return false }
        let routed = id == registry.activeServerId ? registry.activeServerRoutingAddress : registry.route(for: entry)
        let wasRoute = routed.map { ServerRegistry.comparisonKey(for: $0) == key } ?? false
        let remaining = (entry.alternateURLs ?? []).filter { ServerRegistry.comparisonKey(for: $0) != key }
        guard registry.setAlternateAddresses(remaining, forServerID: id) else { return false }
        addressesChanged(id)
        guard wasRoute, let updated = registry.entry(with: id) else { return true }
        // Nothing more goes to the removed address, which may now reach
        // something else, while the others are checked.
        await registry.useAddress(updated.url, forServerID: id)
        if id == registry.activeServerId {
            scheduleActiveServerCheck()
        } else if updated.addresses.count > 1, let chosen = await chooseAddress(for: updated, current: nil) {
            await registry.useAddress(chosen, forServerID: id)
        }
        return true
    }
}

/// Resumes a continuation once, from whichever caller comes first.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        let pending = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { continuation = nil }
            return continuation
        }
        pending?.resume()
    }
}
