import Foundation
import OSLog
import Synchronization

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

    /// Emby and Jellyfin requests never follow a redirect, so their check
    /// doesn't either: an address that only answers through one can't be
    /// used, however the server it leads to answers.
    private static let nativeSession = URLSession(configuration: session.configuration,
                                                  delegate: JellyfinRedirectPolicy(), delegateQueue: nil)

    /// The largest reply read. Every endpoint checked answers with a small
    /// JSON object; anything bigger stops downloading once it passes this.
    static let maximumReplyBytes = 64 * 1024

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
            let identity = await get(base.appendingSiloPath("/api/v2/system/identity"), session: session)
            switch identity {
            case .transportFailure: return .unreachable
            case .object(let object):
                if let id = object["server_id"] as? String, !id.isEmpty { return .answered(remoteServerID: id) }
            case .other: break
            }
            guard !Task.isCancelled else { return .unreachable }
            if case .object(let health) = await get(base.appendingSiloPath("/api/v1/health"), session: session),
               health["status"] != nil {
                return .answered(remoteServerID: nil)
            }
            guard !Task.isCancelled else { return .unreachable }
            if case .object(let info) = await get(base.appendingSiloPath("/api/v2/system/info"), session: session),
               info["api_major"] is Int {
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
            guard case .object(let info) = await get(url, session: nativeSession),
                  let id = info["Id"] as? String, info["Version"] is String else { return .unreachable }
            return .answered(remoteServerID: id.isEmpty ? nil : id)
        }
    }

    /// How an Emby or Jellyfin server names itself to anyone who asks.
    struct NativeIdentity: Equatable, Sendable {
        let id: String
        let name: String?
        /// The type of server, when the reply makes it clear.
        let product: MediaServerProvider?
    }

    /// The identity and name the server at `address` reports without
    /// credentials, or nil when nothing answers or the reply isn't clear.
    /// `session` is for tests.
    static func nativeIdentity(at address: String, provider: MediaServerProvider,
                               session: URLSession? = nil) async -> NativeIdentity? {
        let url: URL?
        switch provider {
        case .emby: url = try? EmbyConnection.url(serverURL: address, path: "/System/Info/Public")
        case .jellyfin: url = try? JellyfinConnection.url(serverURL: address, path: "/System/Info/Public")
        case .silo: return nil
        }
        guard case .object(let info) = await get(url, session: session ?? nativeSession),
              let id = info["Id"] as? String, !id.isEmpty, info["Version"] is String else { return nil }
        return NativeIdentity(id: id, name: info["ServerName"] as? String, product: ServerProduct.provider(forPublicInfo: info))
    }

    /// The status is checked before the body is read, and the body stops
    /// downloading once it passes `maximumReplyBytes`.
    private static func get(_ url: URL?, session: URLSession) async -> Reply {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return .transportFailure }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (bytes, response) = try? await session.bytes(for: request) else { return .transportFailure }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            bytes.task.cancel()
            return .other
        }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > maximumReplyBytes {
                    bytes.task.cancel()
                    return .other
                }
            }
        } catch {
            return .other
        }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .other }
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

extension ServerAddressProbe {
    /// Which type of server answers at `address`, asking each type in
    /// `order` its public identity endpoint until one claims it: Jellyfin's
    /// `/System/Info/Public`, the same under Emby's `/emby` prefix, and
    /// Silo's identity, then health. Only `address` is asked: no redirect is
    /// followed, no credentials are sent and nothing is saved. A reply that
    /// could be Emby or Jellyfin, at the path of the type that was `picked`,
    /// counts as that type, as its own check accepts it. Nothing answering,
    /// no type claiming the replies, or `timeout` twice over passing, gives
    /// nil. `session` is for tests.
    static func identify(_ address: String, order: [MediaServerProvider], picked: MediaServerProvider? = nil,
                         session: URLSession? = nil) async -> MediaServerProvider? {
        let session = session ?? nativeSession
        return await withTaskGroup(of: MediaServerProvider?.self) { group in
            group.addTask { await identifyWithoutDeadline(address, order: order, picked: picked, session: session) }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout * 2))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private static func identifyWithoutDeadline(_ address: String, order: [MediaServerProvider], picked: MediaServerProvider?,
                                                session: URLSession) async -> MediaServerProvider? {
        var asked = Set<URL>()
        for provider in order {
            guard !Task.isCancelled else { return nil }
            switch provider {
            case .silo:
                guard let base = URL(string: ServerRegistry.normalize(url: address)) else { continue }
                switch await get(base.appendingSiloPath("/api/v2/system/identity"), session: session) {
                case .transportFailure:
                    // Nothing answers, so no other path will either.
                    return nil
                case .object(let identity):
                    if let id = identity["server_id"] as? String, !id.isEmpty { return .silo }
                case .other:
                    break
                }
                guard !Task.isCancelled else { return nil }
                // A Silo server older than the identity endpoint.
                if case .object(let health) = await get(base.appendingSiloPath("/api/v1/health"), session: session),
                   health["status"] != nil {
                    return .silo
                }
            case .emby, .jellyfin:
                let url = provider == .emby
                    ? try? EmbyConnection.url(serverURL: address, path: "/System/Info/Public")
                    : try? JellyfinConnection.url(serverURL: address, path: "/System/Info/Public")
                // An address already ending in /emby is the same request both ways.
                guard let url, asked.insert(url).inserted else { continue }
                switch await get(url, session: session) {
                case .transportFailure:
                    return nil
                case .other:
                    continue
                case .object(let info):
                    if let product = ServerProduct.provider(forPublicInfo: info) { return product }
                    // A reply that could be either type counts only at the
                    // picked type's own path, where its own check accepts it.
                    if provider == picked, info["Id"] is String, info["Version"] is String { return provider }
                }
            }
        }
        return nil
    }
}

/// A page's read that starts again when requests move to another of the
/// server's addresses while it's out. Emby and Jellyfin requests are out of
/// reach of the move, so one left at an address that has gone quiet would
/// hold its page for the full 30 seconds. Silo's are cancelled by the move,
/// which left the page to its next scheduled try. Only reads that go through
/// here are affected, only for a server with more than one address, and only
/// when a move happens: otherwise the read runs as it would anywhere.
@MainActor
enum AddressFollowingRead {
    /// One try, listed under the address it's sent to before it starts. Once a
    /// move has ended it, nothing it gets counts, even if requests come back.
    @MainActor
    private final class Attempt {
        let address: String
        private(set) var hasEnded = false
        private var stop: (() -> Void)?

        init(address: String) {
            self.address = ServerRegistry.normalize(url: address)
        }

        func end() {
            hasEnded = true
            stop?()
        }

        func result<Value: Sendable>(of read: @escaping @MainActor () async throws -> Value) async -> Result<Value, Error> {
            guard !hasEnded else { return .failure(CancellationError()) }
            let task = Task { @MainActor in try await read() }
            stop = { task.cancel() }
            return await withTaskCancellationHandler {
                await task.result
            } onCancel: {
                task.cancel()
            }
        }
    }

    private static var running: [ObjectIdentifier: Attempt] = [:]

    /// `read`, asked once more at the new address if a move ends it. The first
    /// time it's given nil and goes out like any other. The second time it's
    /// given the sign-in it must be held to, so a change of server, account or
    /// profile in between refuses it, and another move ends it for good.
    static func value<Value: Sendable>(
        registry: ServerRegistry = .shared,
        requestsOpen: @escaping @Sendable () async -> Bool = { await HTTPClient.shared.waitForRequestDispatchOpen() },
        signIn: @escaping @Sendable () async -> CapturedOrdinaryRequestAuth? = AddressFollowingRead.currentSignIn,
        read: @escaping @MainActor (_ expectedAuth: CapturedOrdinaryRequestAuth?) async throws -> Value
    ) async throws -> Value {
        guard let server = registry.activeServer, server.addresses.count > 1,
              let address = registry.activeServerRoutingAddress else { return try await read(nil) }

        let first = Attempt(address: address)
        running[ObjectIdentifier(first)] = first
        let before = await signIn()
        let answer = await first.result { try await read(nil) }
        running[ObjectIdentifier(first)] = nil
        if !first.hasEnded {
            // A Silo read is cancelled while the move is still under way, as
            // it is by any other switch. Requests open again when that ends.
            guard MediaServerProvider.forServerID(server.id) == .silo,
                  case .failure(HTTPError.requestIdentityChanged) = answer, await requestsOpen(),
                  let before, let now = await signIn(), now.account.serverURL != before.account.serverURL
            else { return try answer.get() }
        }
        guard !Task.isCancelled else { return try answer.get() }

        guard let before, let now = await signIn(), now.isSameSignIn(as: before), !Task.isCancelled else {
            throw HTTPError.requestIdentityChanged
        }
        let second = Attempt(address: now.account.serverURL)
        running[ObjectIdentifier(second)] = second
        let secondAnswer = await second.result { try await read(now) }
        running[ObjectIdentifier(second)] = nil
        guard !second.hasEnded || Task.isCancelled else { throw HTTPError.requestIdentityChanged }
        return try secondAnswer.get()
    }

    @Sendable private nonisolated static func currentSignIn() async -> CapturedOrdinaryRequestAuth? {
        await TokenStore.shared.captureOrdinaryRequestAuth()
    }

    /// Requests to the active server have just left `address`.
    static func addressLeft(_ address: String) {
        let address = ServerRegistry.normalize(url: address)
        for attempt in running.values where attempt.address == address { attempt.end() }
    }

    /// How many reads are out. Read by tests.
    static var count: Int { running.count }
}

/// Which address to use, decided from answers as they arrive.
///
/// The identity to match is the saved one, or else the one the main address
/// reports. While it's known, only an address reporting that same identity
/// counts; one reporting none could be any server, such as another device at
/// the same local address on a different network. Without a saved identity
/// nothing is usable until the main address answers: only when it answers
/// without one (a Silo server older than that endpoint) are the addresses
/// accepted on their answer alone. A main address that doesn't answer
/// proves nothing, so then no other address is used. With a current address
/// to keep, it's kept for as long as it answers; otherwise the first usable
/// address wins.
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
        if let required = requiredRemoteID { return id == required }
        return mainAnsweredWithoutIdentity
    }

    /// The main address answered and reported no identity: a server too old
    /// to report one.
    private var mainAnsweredWithoutIdentity: Bool {
        guard let main = addresses.first,
              case .answered(nil)? = answers.first(where: { $0.address == main })?.answer else { return false }
        return true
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
    /// Checks waiting for the running one to finish. Read by tests.
    private(set) var checksWaiting = 0
    private var needsRecheck = false
    private var scheduledCheck: Task<Void, Never>?
    private var inactiveRefresh: Task<Void, Never>?
    private var wasInBackground = false

    init(registry: ServerRegistry = .shared,
         probe: @escaping @Sendable (String, MediaServerProvider) async -> ServerAddressAnswer = { await ServerAddressProbe.check($0, provider: $1) },
         addressesChanged: @escaping @MainActor (String) -> Void = { TVSavedAccountStore.shared.serverAddressesChanged(serverID: $0) }) {
        self.registry = registry
        self.probe = probe
        self.addressesChanged = addressesChanged
    }

    // MARK: - Choosing an address

    /// Whether `address` answers as `entry`'s server, by the same rule as
    /// choosing an address: with the saved identity, or else the one the
    /// main address reports now (which is then saved). Without either, only
    /// a server whose main address answers without an identity counts.
    /// Used before credentials go to one of its other addresses.
    func answersAsSameServer(_ address: String, entry: ServerEntry) async -> Bool {
        let provider = MediaServerProvider.forServerID(entry.id)
        var expected = entry.remoteServerID
        let isMain = ServerRegistry.comparisonKey(for: address) == ServerRegistry.comparisonKey(for: entry.url)
        if expected == nil, !isMain {
            switch await probe(entry.url, provider) {
            case .unreachable: return false
            case .answered(let id?):
                registry.learnRemoteServerID(id, forServerID: entry.id)
                expected = id
            case .answered(nil): break
            }
        }
        guard case .answered(let reported) = await probe(address, provider) else { return false }
        guard let expected else { return true }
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
            checksWaiting += 1
            await running.value
            checksWaiting -= 1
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
        if await registry.useAddress(chosen, forServerID: entry.id, replacing: current) {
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

    /// An Emby or Jellyfin request to `serverURL` failed without a reply.
    /// When that's where the active server's requests go, the connection
    /// monitor counts the failure, as it does a failed Silo request, and the
    /// address in use is asked again. Once the monitor has marked the
    /// server unreachable, nothing more is queued while any check of the
    /// active server runs or is scheduled, so an outage doesn't keep one
    /// coming. `askedTwiceSince` is for a GET whose second attempt failed
    /// too, with the monitor's `failureEpoch` at its first failure.
    nonisolated static func nativeRequestFailed(_ error: Error, serverURL: String, askedTwiceSince firstFailureEpoch: Int? = nil) {
        guard !(error is CancellationError), let urlError = error as? URLError, urlError.code != .cancelled else { return }
        let isUnreachable = LoginPreparationFailure.classify(error, enteredPIN: false) == .unreachable
        let key = ServerRegistry.comparisonKey(for: serverURL)
        Task { @MainActor in
            let coordinator = ServerRouteCoordinator.shared
            guard let routed = coordinator.registry.activeServerRoutingAddress,
                  ServerRegistry.comparisonKey(for: routed) == key else { return }
            ConnectionMonitor.shared.noteServerUnreachable(askedTwiceSince: firstFailureEpoch)
            guard isUnreachable, coordinator.scheduledCheck == nil, coordinator.runningCheck == nil else { return }
            coordinator.scheduleActiveServerCheck()
        }
    }

    /// An Emby or Jellyfin request to `serverURL` got an HTTP reply. When
    /// that's where the active server's requests go, the server is up
    /// whatever the status code, as for a Silo request.
    nonisolated static func nativeRequestAnswered(serverURL: String) async {
        let key = ServerRegistry.comparisonKey(for: serverURL)
        await MainActor.run {
            guard let routed = ServerRouteCoordinator.shared.registry.activeServerRoutingAddress,
                  ServerRegistry.comparisonKey(for: routed) == key else { return }
            ConnectionMonitor.shared.noteServerResponded()
        }
    }

    /// Asks `id`'s address in use again and, when it doesn't answer, moves
    /// to another that answers as the same server. Returns the address to
    /// use afterwards. For a request that just failed outside the usual
    /// request path, which never reports reachability.
    func recoverRoute(forServerID id: String) async -> String? {
        guard let entry = registry.entry(with: id) else { return nil }
        guard entry.addresses.count > 1, ConnectionMonitor.shared.isDeviceOnline else { return registry.route(for: entry) }
        if id == registry.activeServerId {
            await checkActiveServer(mode: .keepCurrent)
        } else if let chosen = await chooseAddress(for: entry, current: registry.route(for: entry)),
                  registry.activeServerId != id {
            await registry.useAddress(chosen, forServerID: id)
        }
        return registry.route(forServerID: id)
    }

    /// Before signing in to or opening a saved server, chooses the address
    /// that answers first, so the sign-in and the first requests go there.
    /// The active server keeps the address in use while it answers. Waits at
    /// most `waitBeforeContinuing`. A slower answer is still used: saved for
    /// a server that isn't active, or, once the server has become active,
    /// it moves requests unless something else has moved them first.
    func prepareServer(id: String) async {
        guard let entry = registry.entry(with: id), entry.addresses.count > 1 else { return }
        if id == registry.activeServerId {
            scheduleActiveServerCheck()
            return
        }
        guard ConnectionMonitor.shared.isDeviceOnline else { return }
        let startRoute = registry.route(for: entry)
        let check = Task {
            guard let chosen = await self.chooseAddress(for: entry, current: nil) else { return }
            if self.registry.activeServerId != id {
                await self.registry.useAddress(chosen, forServerID: id)
            } else if self.registry.activeServerRoute == startRoute, chosen != startRoute {
                // The profile opened before the answer came. Requests move
                // over unless something else has moved them meanwhile,
                // checked again inside the transition.
                await self.registry.useAddress(chosen, forServerID: id, replacing: startRoute)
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
        case mainAddressUnreachable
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
        // The address as typed (the first form) already saved ends it. Any
        // other form already saved, here or for another server, is skipped
        // and the rest are still tried.
        let ownKeys = Set(entry.addresses.map(ServerRegistry.comparisonKey(for:)))
        let otherKeys = Set(registry.entries.filter { $0.id != id }.flatMap(\.addresses).map(ServerRegistry.comparisonKey(for:)))
        let typedKey = ServerRegistry.comparisonKey(for: candidates[0])
        if ownKeys.contains(typedKey) { return .failure(.alreadyAdded) }
        if otherKeys.contains(typedKey) { return .failure(.otherServer) }
        let eligible = candidates.filter {
            let key = ServerRegistry.comparisonKey(for: $0)
            return !ownKeys.contains(key) && !otherKeys.contains(key)
        }

        // The identity to match: the saved one, or what the main address
        // reports now. A main address that doesn't answer can't confirm
        // which server an address reaches, so nothing is added; one that
        // answers without an identity is a server too old to report one.
        var expectedID = entry.remoteServerID
        var learnedID: String?
        if expectedID == nil {
            switch await probe(entry.url, provider) {
            case .unreachable: return .failure(.mainAddressUnreachable)
            case .answered(let id?):
                expectedID = id
                learnedID = id
            case .answered(nil): break
            }
        }
        guard !Task.isCancelled else { return .failure(.unreachable) }
        var sawDifferentServer = false
        for candidate in eligible {
            guard !Task.isCancelled else { return .failure(.unreachable) }
            guard case .answered(let reported) = await probe(candidate, provider) else { continue }
            if let expectedID, reported != expectedID {
                sawDifferentServer = true
                continue
            }
            guard !Task.isCancelled else { return .failure(.unreachable) }
            // Read again: the list, or the identity, may have changed while
            // checking.
            guard let latest = registry.entry(with: id) else { return .failure(.notSaved) }
            if let saved = latest.remoteServerID, reported != saved {
                sawDifferentServer = true
                continue
            }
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

/// A password sign-in tried at each of a saved server's addresses in turn.
@MainActor
enum ServerAddressSignIn {
    /// Signs in at the first address in `order` that takes it. Any address
    /// other than the main one gets the password only once it answers as
    /// the same server. Only failures that count as unreachable (no
    /// connection, a timeout, or a proxy reporting the server down) move on
    /// to the next address; a wrong password or any other reply ends it.
    static func attempt<Login>(
        order: [String],
        mainAddress: String,
        answersAsSameServer: (String) async -> Bool,
        signIn: (String) async throws -> Login
    ) async throws -> (Login, String) {
        let mainKey = ServerRegistry.comparisonKey(for: mainAddress)
        var lastError: Error = HTTPError.serverUrlNotConfigured
        for address in order {
            try Task.checkCancellation()
            // Something else could be answering at a local name on another
            // network, so the password waits until the address proves it's
            // this server.
            if ServerRegistry.comparisonKey(for: address) != mainKey {
                guard await answersAsSameServer(address) else { continue }
            }
            do {
                return (try await signIn(address), address)
            } catch {
                guard LoginPreparationFailure.classify(error, enteredPIN: false) == .unreachable else { throw error }
                lastError = error
            }
        }
        throw lastError
    }
}

/// Resumes a continuation once, from whichever caller comes first.
private final class ResumeOnce: Sendable {
    private let continuation: Mutex<CheckedContinuation<Void, Never>?>

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = Mutex(continuation)
    }

    func resume() {
        let pending = continuation.withLock { continuation -> CheckedContinuation<Void, Never>? in
            defer { continuation = nil }
            return continuation
        }
        pending?.resume()
    }
}
