import Foundation
import Network
import SwiftUI

/// A Silo server that announced itself on the home network and answered as
/// the server it says it is.
struct NearbySiloServer: Identifiable, Equatable, Sendable {
    /// The server's own ID, shared by every process and address it announces.
    let id: String
    let name: String
    /// Where it answered, such as `http://192.168.1.20:8090`.
    let address: String
}

/// Lists the Silo servers on the home network while a server address page is
/// open. Silo announces `_silo._tcp` over Bonjour.
///
/// An announcement can come from anything on the network, so it's only a
/// suggestion: a server is listed once its address answers with the announced
/// identity, and choosing one is the same as typing its address, with the
/// same check before any sign-in. Nothing is sent but that check, and nothing
/// is saved. Without Local Network permission nothing is found, and the page
/// works as it does without this list.
@MainActor @Observable
final class SiloServerBrowser {
    /// One announcement, before anything about it has been checked.
    struct Announcement: Hashable, Sendable {
        let endpoint: NWEndpoint
        let name: String
        let serverID: String
    }

    typealias Announcements = @MainActor @Sendable () -> AsyncStream<[Announcement]>
    typealias Resolve = @Sendable (NWEndpoint) async -> String?
    typealias Identify = @Sendable (String) async -> String?

    static let serviceType = "_silo._tcp"
    /// More than a home has, and few enough that a noisy network can't fill
    /// the page or keep Vivid busy.
    static let limit = 8

    /// In the order they answered. A listed server stays until the page
    /// closes, so nothing moves or loses focus under the person choosing. Its
    /// address is confirmed again each time the page comes back.
    private(set) var servers: [NearbySiloServer] = []

    @ObservationIgnored private let announcements: Announcements
    @ObservationIgnored private let resolve: Resolve
    @ObservationIgnored private let identify: Identify
    /// Announcements being checked, or confirmed, in this run.
    @ObservationIgnored private var handled = Set<Announcement>()
    /// The servers whose address was confirmed in this run.
    @ObservationIgnored private var confirmed = Set<String>()

    /// The arguments are for tests.
    init(announcements: @escaping Announcements = { SiloServerBrowser.bonjourAnnouncements() },
         resolve: @escaping Resolve = { await SiloServerBrowser.address(of: $0) },
         identify: @escaping Identify = { address in
             guard case .answered(let id) = await ServerAddressProbe.check(address, provider: .silo) else { return nil }
             return id
         }) {
        self.announcements = announcements
        self.resolve = resolve
        self.identify = identify
    }

    /// Looks for servers while the page is in front, from its `task`. After
    /// the background the device may be on another network, so the list
    /// starts again.
    func follow(_ phase: ScenePhase) async {
        if phase == .background { forget() }
        if phase == .active { await run() }
    }

    /// The page went away. The device may be on another network by the time
    /// it's back.
    func forget() { servers = [] }

    /// Looks for servers until the task is cancelled, as the page's `task` is
    /// when it closes.
    func run() async {
        handled = []
        confirmed = []
        await withTaskGroup(of: Void.self) { group in
            for await found in announcements() {
                for announcement in found where mayCheck(announcement) {
                    handled.insert(announcement)
                    group.addTask { await self.check(announcement) }
                }
            }
            group.cancelAll()
        }
    }

    /// One server can announce itself from several processes and addresses, so
    /// the limit counts servers, with room for a few announcements each.
    private func mayCheck(_ announcement: Announcement) -> Bool {
        guard !handled.contains(announcement), handled.count < Self.limit * 4 else { return false }
        let ids = Set(handled.map(\.serverID)).union(servers.map(\.id))
        return ids.contains(announcement.serverID) || ids.count < Self.limit
    }

    private func check(_ announcement: Announcement) async {
        guard let address = await resolve(announcement.endpoint), !Task.isCancelled,
              await identify(address) == announcement.serverID, !Task.isCancelled else {
            // Tried again if the network announces it again. A run that has
            // ended leaves the next one's list alone.
            if !Task.isCancelled { handled.remove(announcement) }
            return
        }
        // The first address to answer in this run is the one shown.
        guard confirmed.insert(announcement.serverID).inserted else { return }
        let server = NearbySiloServer(id: announcement.serverID, name: announcement.name, address: address)
        if let index = servers.firstIndex(where: { $0.id == server.id }) {
            servers[index] = server
        } else {
            servers.append(server)
        }
    }

    // MARK: Bonjour

    static func bonjourAnnouncements() -> AsyncStream<[Announcement]> {
        let (stream, report) = AsyncStream.makeStream(of: [Announcement].self, bufferingPolicy: .bufferingNewest(1))
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { results, _ in
            report.yield(results.compactMap { result in
                guard case .bonjour(let record) = result.metadata else { return nil }
                return announcement(from: result.endpoint, serverID: record["id"])
            })
        }
        browser.stateUpdateHandler = { state in
            // Refused or without a network, it waits quietly.
            if case .failed = state { report.finish() }
        }
        report.onTermination = { _ in browser.cancel() }
        browser.start(queue: .main)
        return stream
    }

    /// Nil without a server ID, which the check needs. The name comes from
    /// the network, so only its printable text is kept.
    nonisolated static func announcement(from endpoint: NWEndpoint, serverID: String?) -> Announcement? {
        guard case .service(let label, _, _, _) = endpoint, let serverID, !serverID.isEmpty else { return nil }
        let printable = label.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let name = String(String.UnicodeScalarView(printable)).trimmingCharacters(in: .whitespacesAndNewlines)
        return Announcement(endpoint: endpoint, name: name.isEmpty ? MediaServerProvider.silo.name : name, serverID: serverID)
    }

    /// The address and port a service is at, found by connecting to it
    /// without sending anything. Silo's guide says to connect by address, as
    /// its `.local` names don't resolve everywhere. Nil after five seconds,
    /// and for an address outside the home network.
    nonisolated static func address(of endpoint: NWEndpoint) async -> String? {
        let parameters = NWParameters.tcp
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let connection = NWConnection(to: endpoint, using: parameters)
        defer { connection.cancel() }
        return await withTaskCancellationHandler {
            let (states, report) = AsyncStream.makeStream(of: NWConnection.State.self)
            connection.stateUpdateHandler = { report.yield($0) }
            connection.start(queue: .main)
            let timeout = Task {
                try? await Task.sleep(for: .seconds(5))
                report.finish()
            }
            defer { timeout.cancel() }
            for await state in states {
                switch state {
                case .ready: return httpAddress(of: connection.currentPath?.remoteEndpoint)
                case .failed, .cancelled: return nil
                default: continue
                }
            }
            return nil
        } onCancel: {
            connection.cancel()
        }
    }

    /// An announced server speaks plain HTTP. Only a private IPv4 address is
    /// taken, so an announcement can't point Vivid at one on the internet.
    nonisolated static func httpAddress(of endpoint: NWEndpoint?) -> String? {
        guard case .hostPort(.ipv4(let host), let port) = endpoint else { return nil }
        let bytes = [UInt8](host.rawValue)
        guard bytes.count == 4 else { return nil }
        let isPrivate = switch (bytes[0], bytes[1]) {
        case (10, _), (192, 168), (172, 16...31), (169, 254): true
        default: false
        }
        guard isPrivate else { return nil }
        return "http://" + bytes.map(String.init).joined(separator: ".") + ":\(port.rawValue)"
    }
}
