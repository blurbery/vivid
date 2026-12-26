import Foundation
import OSLog
import Synchronization

/// A server the user has added to the device. Its tokens live in Keychain
/// under `id`, never in the entry, and its name is the one the server
/// advertises.
struct ServerEntry: Codable, Identifiable, Equatable, Hashable {
    /// Base64url of the normalised address (see `ServerRegistry.serverId(for:)`),
    /// or a provider-prefixed ID for Emby and Jellyfin. Treated as opaque.
    let id: String

    /// The normalised address: trimmed, with no trailing slash.
    var url: String

    /// The server's advertised name (branding, or the older health name),
    /// filled on first connect and refreshed when the server is activated.
    var fetchedName: String?

    /// When the server was last activated. Only used for sorting.
    var lastUsedAt: Date

    /// Other addresses the same server answers at, such as a local network
    /// name beside a VPN or public one. `url` stays the server's main
    /// address and its identity. Nil means none were ever set here, which is
    /// also how an entry from an older build arrives, so a merge keeps the
    /// list it already has; an empty list means they were all removed.
    var alternateURLs: [String]?

    /// When `alternateURLs` last changed, so the newer list wins when two
    /// devices' copies of the server meet through iCloud.
    var addressesUpdatedAt: Date?

    /// The identity the server itself reports (Silo's `server_id`, Emby's and
    /// Jellyfin's system `Id`), learned from the main address. An extra
    /// address that reports a different identity is never used.
    var remoteServerID: String?

    /// The advertised name, or the address without one.
    var displayName: String {
        if let fetchedName, !fetchedName.isEmpty { return fetchedName }
        return url
    }

    /// The main address first, then the extra ones, without repeats.
    var addresses: [String] {
        var seen = Set<String>()
        return ([url] + (alternateURLs ?? [])).filter { seen.insert(ServerRegistry.comparisonKey(for: $0)).inserted }
    }

    /// Only read while moving the older registry's profile into the current
    /// user's launch store. New entries leave it nil, because the server list
    /// is shared between Apple TV users while the profile choice isn't.
    fileprivate(set) var legacyProfileId: String?

    init(id: String, url: String, fetchedName: String?, profileId: String? = nil, lastUsedAt: Date,
         alternateURLs: [String]? = nil, addressesUpdatedAt: Date? = nil, remoteServerID: String? = nil) {
        self.id = id
        self.url = url
        self.fetchedName = fetchedName
        self.lastUsedAt = lastUsedAt
        self.legacyProfileId = profileId
        self.alternateURLs = alternateURLs
        self.addressesUpdatedAt = addressesUpdatedAt
        self.remoteServerID = remoteServerID
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case url
        case fetchedName
        case profileId
        case lastUsedAt
        case alternateURLs
        case addressesUpdatedAt
        case remoteServerID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        url = try container.decode(String.self, forKey: .url)
        fetchedName = try container.decodeIfPresent(String.self, forKey: .fetchedName)
        lastUsedAt = try container.decode(Date.self, forKey: .lastUsedAt)
        legacyProfileId = try container.decodeIfPresent(String.self, forKey: .profileId)
        // Read leniently: a list this build can't read is treated as unknown,
        // so it never stops the server, or the iCloud vault it travels in,
        // from loading.
        alternateURLs = (try? container.decodeIfPresent([String].self, forKey: .alternateURLs)) ?? nil
        addressesUpdatedAt = (try? container.decodeIfPresent(Date.self, forKey: .addressesUpdatedAt)) ?? nil
        remoteServerID = (try? container.decodeIfPresent(String.self, forKey: .remoteServerID)) ?? nil
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(url, forKey: .url)
        try container.encodeIfPresent(fetchedName, forKey: .fetchedName)
        // Kept only until the profile has been moved and read back, so a
        // move that's interrupted can try again.
        try container.encodeIfPresent(legacyProfileId, forKey: .profileId)
        try container.encode(lastUsedAt, forKey: .lastUsedAt)
        // Left out when unset, so a server without extra addresses encodes
        // exactly as before and doesn't change the iCloud vault.
        try container.encodeIfPresent(alternateURLs, forKey: .alternateURLs)
        try container.encodeIfPresent(addressesUpdatedAt, forKey: .addressesUpdatedAt)
        try container.encodeIfPresent(remoteServerID, forKey: .remoteServerID)
    }

    /// `incoming` saved over `existing`: what the incoming copy doesn't know
    /// (an empty name, no address list, no identity) is kept from the saved
    /// one, and of two address lists the one changed most recently wins.
    static func merging(_ incoming: ServerEntry, over existing: ServerEntry) -> ServerEntry {
        var merged = incoming
        if merged.fetchedName?.isEmpty ?? true { merged.fetchedName = existing.fetchedName }
        // The identity is learnt once, from the main address, and never
        // replaced by another device's copy.
        if let saved = existing.remoteServerID { merged.remoteServerID = saved }
        let incomingDate = incoming.addressesUpdatedAt ?? .distantPast
        let existingDate = existing.addressesUpdatedAt ?? .distantPast
        if incoming.alternateURLs == nil || (existing.alternateURLs != nil && existingDate > incomingDate) {
            merged.alternateURLs = existing.alternateURLs
            merged.addressesUpdatedAt = existing.addressesUpdatedAt
        }
        return merged
    }
}

/// The saved registry on iPhone and iPad (and in older Apple TV builds).
private struct RegistryState: Codable {
    var activeServerId: String?
    var entries: [ServerEntry]
}

/// The saved registry on Apple TV, where the active ID is kept separately.
private struct SharedRegistryState: Codable {
    var entries: [ServerEntry]
}

enum ServerRegistryError: LocalizedError {
    case persistenceFailed

    var errorDescription: String? {
        String(localized: "Vivid couldn't save the server list. Please try again.")
    }
}

/// A registry's lock-protected copies of the active server ID and every saved
/// server's addresses, by server ID, for code off the main actor. One lock
/// covers both, so the active server and its addresses are read together.
private final class RegistrySnapshots: Sendable {
    private struct State {
        var activeServerID: String?
        var value: [String: [String]] = [:]
        /// Addresses removed from each server since launch. Links and queued
        /// requests made while one was in use still move onto the route.
        var former: [String: [String]] = [:]
        /// The saved routes, read from defaults once and kept here after that.
        var routes: [String: String]?
    }

    private let state = Mutex(State())

    func readActiveServerID() -> String? {
        state.withLock { $0.activeServerID }
    }

    /// The active server's ID and its current addresses, main first, from one
    /// moment.
    func readActiveServer() -> (id: String?, addresses: [String]?) {
        state.withLock { state in (state.activeServerID, state.activeServerID.flatMap { state.value[$0] }) }
    }

    func writeActiveServerID(_ newValue: String?) {
        state.withLock { $0.activeServerID = newValue }
    }

    func readRoutes(loading load: () -> [String: String]) -> [String: String] {
        state.withLock { state in
            if let routes = state.routes { return routes }
            let loaded = load()
            state.routes = loaded
            return loaded
        }
    }

    func writeRoutes(_ newValue: [String: String]) {
        state.withLock { $0.routes = newValue }
    }

    func read(_ id: String) -> [String]? {
        state.withLock { $0.value[id] }
    }

    func readAll() -> [String: [String]] {
        state.withLock { $0.value }
    }

    func readFormer(_ id: String) -> [String] {
        state.withLock { $0.former[id] ?? [] }
    }

    func write(_ entries: [ServerEntry]) {
        let addresses = Dictionary(entries.map { ($0.id, $0.addresses) }, uniquingKeysWith: { first, _ in first })
        // An address now saved for any server, this one or another, is no
        // longer a former one.
        let savedKeys = Set(addresses.values.joined().map(ServerRegistry.comparisonKey(for:)))
        state.withLock { state in
            var updated: [String: [String]] = [:]
            for id in addresses.keys {
                var seen = savedKeys
                let removed = (state.former[id] ?? []) + (state.value[id] ?? [])
                let kept = removed.filter { seen.insert(ServerRegistry.comparisonKey(for: $0)).inserted }
                if !kept.isEmpty { updated[id] = kept }
            }
            state.former = updated
            state.value = addresses
        }
    }
}

/// The servers the user has added and which one is active, observed by
/// SwiftUI.
///
/// The registry owns each server's address and name; `TokenStore` owns its
/// tokens. On iPhone and iPad the list and active ID are saved in shared
/// defaults (mirrored to the App Group for Top Shelf). On Apple TV each
/// native user's list is in their own Keychain and the active ID in their
/// defaults. Switching servers writes the active ID and address, then
/// retargets `TokenStore` at the new server's Keychain slot.
///
/// Main actor only, async methods included: SwiftUI reads it on main, so it
/// changes and saves there too. Code off the main actor uses the nonisolated
/// statics, which read lock-protected snapshots.
@MainActor
@Observable
final class ServerRegistry {
    static let shared = ServerRegistry(snapshots: sharedSnapshots)

    /// The shared registry's snapshots. They're kept outside it, so code off
    /// the main actor reads them without touching `shared`, which only the
    /// main actor can create. They start from the saved registry, in case
    /// that code asks first.
    private nonisolated static let sharedSnapshots = savedSnapshots()

    private let snapshots: RegistrySnapshots

    /// The active server ID for background code, which can't read the
    /// observable property safely.
    nonisolated static var activeServerIDSnapshot: String? {
        sharedSnapshots.readActiveServerID()
    }

    /// `activeServerUrl` for code off the main actor, read from the
    /// snapshots. Reading it doesn't observe the registry.
    nonisolated static var activeServerURLSnapshot: String {
        activeServerURL(in: sharedSnapshots)
    }

    /// `activeServerRoute` for code off the main actor, read from the
    /// snapshots. Reading it doesn't observe the registry.
    nonisolated static var activeServerRouteSnapshot: String {
        activeServerRoute(in: sharedSnapshots, defaults: .shared)
    }

    /// This registry's `activeServerURLSnapshot`, so tests can check the
    /// snapshots against the observed values.
    nonisolated var snapshotActiveServerURL: String {
        Self.activeServerURL(in: snapshots)
    }

    /// This registry's `activeServerRouteSnapshot`, for the same tests.
    nonisolated var snapshotActiveServerRoute: String {
        Self.activeServerRoute(in: snapshots, defaults: defaults)
    }

    private nonisolated static func activeServerURL(in snapshots: RegistrySnapshots) -> String {
        snapshots.readActiveServer().addresses?.first ?? ""
    }

    private nonisolated static func activeServerRoute(in snapshots: RegistrySnapshots, defaults: SharedDefaults) -> String {
        let active = snapshots.readActiveServer()
        guard let id = active.id, let addresses = active.addresses, let main = addresses.first else { return "" }
        let stored = storedRoutes(in: snapshots, defaults: defaults)[id].map(comparisonKey(for:))
        return addresses.first { comparisonKey(for: $0) == stored } ?? main
    }

    private nonisolated static let defaultsKey = "vividServerRegistry.v1"
    private nonisolated static let sharedTVRegistryAccount = "com.blurbery.vivid.serverRegistry.v2"
    private nonisolated static let currentTVRegistryAccount = "com.blurbery.vivid.serverRegistry.currentUser.v1"

    private struct SavedAccountServerReference: Decodable { let serverID: String }

    /// The servers an Apple TV user's saved accounts (and active server)
    /// use, so moving off the shared legacy registry only takes their own.
    nonisolated static func ownedLegacyServerIDs(savedAccounts: Data?, activeServerID: String?) -> Set<String> {
        let accounts = savedAccounts.flatMap {
            try? JSONDecoder().decode([SavedAccountServerReference].self, from: $0)
        } ?? []
        var ids = Set(accounts.map(\.serverID))
        if let activeServerID, !activeServerID.isEmpty { ids.insert(activeServerID) }
        return ids
    }

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.vivid.app",
        category: "ServerRegistry"
    )

    /// Every change goes through `persist()`, so saved and observed state
    /// stay together.
    private(set) var entries: [ServerEntry] = [] {
        didSet { snapshots.write(entries) }
    }
    private(set) var activeServerId: String? {
        didSet { snapshots.writeActiveServerID(activeServerId) }
    }

    private let defaults: SharedDefaults
    private let keychain: SharedKeychain
    private let launchPreferences: ProfileLaunchPreferences
    private let persistenceOverride: (([ServerEntry], String?) -> Bool)?
    private var needsRegistryReadRetry = false
    /// The Apple TV registry was there but couldn't be decoded.
    private var hasUndecodableRegistry = false
    private var needsProfileMigrationRetry = false

    /// A registry with snapshots of its own.
    convenience init(
        defaults: SharedDefaults = .shared,
        keychain: SharedKeychain = SharedKeychain(),
        launchPreferences: ProfileLaunchPreferences = .shared,
        persistenceOverride: (([ServerEntry], String?) -> Bool)? = nil
    ) {
        self.init(defaults: defaults, keychain: keychain, launchPreferences: launchPreferences,
                  persistenceOverride: persistenceOverride, snapshots: RegistrySnapshots())
    }

    private init(
        defaults: SharedDefaults = .shared,
        keychain: SharedKeychain = SharedKeychain(),
        launchPreferences: ProfileLaunchPreferences = .shared,
        persistenceOverride: (([ServerEntry], String?) -> Bool)? = nil,
        snapshots: RegistrySnapshots
    ) {
        self.defaults = defaults
        self.keychain = keychain
        self.launchPreferences = launchPreferences
        self.persistenceOverride = persistenceOverride
        self.snapshots = snapshots
        load()
        if FreshInstallLocalData.settingsAreReadable {
            do { try migrateLegacyProfileMappingsIfNeeded() }
            catch { needsProfileMigrationRetry = true }
        }
        snapshots.writeActiveServerID(activeServerId)
        snapshots.write(entries)
    }

    /// Snapshots of the saved registry: the list and active server `load()`
    /// would find, read the same way, without saving anything back.
    private nonisolated static func savedSnapshots() -> RegistrySnapshots {
        let saved = savedState()
        // As loading does, so diagnostics lines never name a saved server's
        // host, even before the shared registry exists.
        Self.registerDiagnosticsSensitiveHosts(saved.entries)
        let snapshots = RegistrySnapshots()
        snapshots.write(saved.entries)
        snapshots.writeActiveServerID(saved.activeServerID)
        return snapshots
    }

    /// The saved list and active server as `load()` reads them, from the same
    /// places in the same order. Like `load()`, it finds nothing while the
    /// Apple TV Keychain can't be read, and its Keychain reads can move an
    /// item out of an older Keychain location, as `load()`'s would.
    nonisolated static func savedState(
        defaults: SharedDefaults = .shared,
        keychain: SharedKeychain = SharedKeychain()
    ) -> (entries: [ServerEntry], activeServerID: String?) {
        var entries: [ServerEntry] = []
        var activeID: String?
        #if os(tvOS)
        do {
            let current = try keychain.withAudience(.currentUser).getChecked(currentTVRegistryAccount)
            if let current, let data = current.data(using: .utf8),
               let state = try? JSONDecoder().decode(SharedRegistryState.self, from: data) {
                entries = state.entries
                activeID = defaults.string(forKey: SharedStorage.activeServerIdKey)
            } else if let data = defaults.data(forKey: defaultsKey),
                      let legacy = try? JSONDecoder().decode(RegistryState.self, from: data) {
                entries = legacy.entries
                activeID = legacy.activeServerId
            } else if let encoded = try keychain.withAudience(.userIndependent).getChecked(sharedTVRegistryAccount),
                      let data = encoded.data(using: .utf8),
                      let state = try? JSONDecoder().decode(SharedRegistryState.self, from: data) {
                activeID = defaults.string(forKey: SharedStorage.activeServerIdKey)
                let owned = ownedLegacyServerIDs(savedAccounts: defaults.data(forKey: "vivid.accounts.v1"),
                                                 activeServerID: activeID)
                entries = state.entries.filter { owned.contains($0.id) }
            }
        } catch {
            return ([], nil)
        }
        if activeID == nil || !entries.contains(where: { $0.id == activeID }) {
            activeID = entries.sorted { $0.lastUsedAt > $1.lastUsedAt }.first?.id
        }
        #else
        if let data = defaults.data(forKey: defaultsKey),
           let state = try? JSONDecoder().decode(RegistryState.self, from: data) {
            entries = state.entries
            activeID = state.activeServerId
        }
        #endif
        return (entries, activeID)
    }

    // MARK: - Reading

    var activeServer: ServerEntry? {
        guard let activeServerId else { return nil }
        return entry(with: activeServerId)
    }

    /// The active server's main address, which identifies it. Requests go
    /// to `activeServerRoute`, which can be one of its other addresses.
    var activeServerUrl: String { activeServer?.url ?? "" }

    /// The address requests to the active server use on this device: its
    /// main address, or the extra address last found answering.
    var activeServerRoute: String { activeServer.map(route(for:)) ?? "" }

    /// The address requests to the active server are going to right now,
    /// which a route change writes last.
    var activeServerRoutingAddress: String? { defaults.string(forKey: SharedStorage.serverUrlKey) }

    /// Changes whenever a saved route does, so views showing the address in
    /// use update with it. Routes themselves live in defaults, which
    /// observation doesn't see.
    private(set) var routeRevision = 0

    var activeProfileId: String? { defaults.string(forKey: SharedStorage.profileIdKey) }
    var hasActiveServer: Bool { activeServer != nil }

    func entry(with id: String) -> ServerEntry? {
        entries.first { $0.id == id }
    }

    /// The active server first, then most recently used.
    var sortedEntries: [ServerEntry] {
        entries.sorted { a, b in
            if a.id == activeServerId { return true }
            if b.id == activeServerId { return false }
            return a.lastUsedAt > b.lastUsedAt
        }
    }

    // MARK: - Adding and naming

    /// Adds or updates an entry, keeping the saved name when the new entry
    /// has none. `preservingProfile: false` forgets the remembered profile
    /// (the profile itself lives in `ProfileLaunchPreferences`). Nil when it
    /// couldn't be saved, in which case nothing changes.
    @discardableResult
    func addOrUpdate(_ entry: ServerEntry, preservingProfile: Bool = true) -> ServerEntry? {
        let previousEntries = entries
        var merged = entry
        let index = entries.firstIndex { $0.id == entry.id }
        if let index {
            // Sign-in, setup and an older build's iCloud copy all arrive
            // without the extra addresses, which mustn't erase them.
            merged = ServerEntry.merging(entry, over: entries[index])
            entries[index] = merged
        } else {
            entries.append(merged)
        }
        guard persist() else {
            entries = previousEntries
            persist()
            // On Apple TV this means the Keychain write failed; otherwise
            // Add Server silently does nothing.
            recordRegistryEvent(phase: "addServer", outcome: "failed", reason: "persistFailed")
            return nil
        }
        // Logged after the host is registered, so no line is written while
        // the redactor doesn't know it yet.
        Self.registerDiagnosticsSensitiveHosts([merged])
        recordRegistryEvent(phase: "addServer", outcome: "succeeded", reason: index == nil ? "addedNew" : "updatedExisting")
        if !preservingProfile {
            launchPreferences.clearRememberedProfile(for: entry.id)
        }
        // Another device may have removed the address requests are using.
        if merged.id == activeServerId, let routed = defaults.string(forKey: SharedStorage.serverUrlKey),
           savedAddress(routed, forServerID: merged.id) == nil {
            let id = merged.id
            Task { @MainActor in
                if let entry = self.entry(with: id) { await self.useAddress(self.route(for: entry), forServerID: id) }
            }
        }
        return merged
    }

    /// Saves a non-empty name the server advertised. False when the server
    /// isn't known or the change couldn't be saved.
    @discardableResult
    func updateFetchedName(for serverId: String, fetchedName: String?) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == serverId }) else { return false }
        let previousEntries = entries
        if let fetchedName, !fetchedName.isEmpty { entries[index].fetchedName = fetchedName }
        guard persist() else {
            entries = previousEntries
            persist()
            return false
        }
        return true
    }

    // MARK: - Switching

    /// Makes a server active. The switch runs inside an HTTP identity
    /// transition: outgoing requests are cancelled and caches cleared before
    /// the new server is published, so nothing from the old server lands
    /// afterwards. False when the server is unknown, another transition owns
    /// the client, the task was cancelled or the change couldn't be saved.
    @discardableResult
    func switchTo(serverId: String, resolveDestinationProfile: Bool = false) async -> Bool {
        guard entries.contains(where: { $0.id == serverId }) else {
            Self.logger.error("switchTo called with unknown server id")
            recordRegistryEvent(phase: "switchServer", outcome: "failed", reason: "unknownServer")
            return false
        }
        guard let lease = await HTTPClient.shared.beginIdentityTransition() else {
            // Otherwise the tap appears to do nothing, with no error anywhere.
            recordRegistryEvent(phase: "switchServer", outcome: "failed", reason: "transitionUnavailable")
            return false
        }
        guard !Task.isCancelled else {
            await HTTPClient.shared.endIdentityTransition(lease)
            return false
        }
        await HTTPClient.shared.cancelInFlightRequests()
        guard !Task.isCancelled, await commitSwitchTo(serverId: serverId, abortIfCancelled: true) else {
            await HTTPClient.shared.endIdentityTransition(lease)
            return false
        }
        if resolveDestinationProfile, AuthService.shared.isLoggedIn {
            _ = await AuthService.shared.resolveActiveProfileForSession(holding: lease)
        }
        await HTTPClient.shared.endIdentityTransition(lease)
        await resetServerScopedFeatures()
        return true
    }

    /// Commits a switch while the caller already holds the transition lease.
    /// Sign-in uses this to publish its new tokens, defaults and active
    /// server with no gap in between.
    @discardableResult
    func commitSwitchTo(serverId: String, holding transitionLease: HTTPIdentityTransitionLease) async -> Bool {
        guard entries.contains(where: { $0.id == serverId }),
              await HTTPClient.shared.isIdentityTransitionActive(transitionLease)
        else {
            Self.logger.error("gated switchTo called without its identity transition")
            recordRegistryEvent(phase: "switchServer", outcome: "failed", reason: "staleTransitionLease")
            return false
        }
        // Sign-in has already written the new credentials under this lease,
        // so finish even if cancelled now: stopping would leave the old
        // server routed with the new credentials.
        return await commitSwitchTo(serverId: serverId, abortIfCancelled: false)
    }

    /// Writes the server change while requests are paused, rolling it back
    /// if it can't be saved.
    @discardableResult
    private func commitSwitchTo(serverId: String, abortIfCancelled: Bool) async -> Bool {
        guard let entry = entry(with: serverId) else {
            Self.logger.error("switchTo target was removed while waiting for transition")
            return false
        }
        AuthService.shared.clearCachesForServerChange()
        if abortIfCancelled, Task.isCancelled { return false }

        let snapshot = routingSnapshot()
        mirror(entry)
        activeServerId = serverId
        if let index = entries.firstIndex(where: { $0.id == serverId }) {
            entries[index].lastUsedAt = Date()
        }
        guard persist() else {
            restore(snapshot)
            // The old server is still active, so the failure is logged here;
            // the transition gate stops a diagnostics line being recorded.
            Self.logger.error("switchTo failed to persist the destination server")
            return false
        }
        await TokenStore.shared.switchActiveServer(serverId: serverId)
        return true
    }

    /// Signs out of a server without removing it: its tokens and remembered
    /// profile go, its address and name stay.
    func signOut(serverId: String) async {
        await TokenStore.shared.deleteTokens(for: serverId)
        launchPreferences.clearRememberedProfile(for: serverId)
        // Checked after the awaits: if another server became active
        // meanwhile, its profile selection mustn't be cleared.
        let signsOutActiveServer = serverId == activeServerId
        if signsOutActiveServer {
            defaults.removeObject(forKey: SharedStorage.profileIdKey)
        }
        recordRegistryEvent(phase: "signOutServer", outcome: "succeeded", reason: signsOutActiveServer ? "activeServer" : "otherServer")
    }

    /// Removes a saved server, its tokens and remembered profile. Removing
    /// the active server makes the most recently used one active (or none),
    /// inside an identity transition like `switchTo`.
    @discardableResult
    func remove(serverId: String, resolveFallbackProfile: Bool = false) async -> Bool {
        guard let lease = await HTTPClient.shared.beginIdentityTransition() else {
            recordRegistryEvent(phase: "removeServer", outcome: "failed", reason: "transitionUnavailable")
            return false
        }
        guard !Task.isCancelled else {
            await HTTPClient.shared.endIdentityTransition(lease)
            recordRegistryEvent(phase: "removeServer", outcome: "cancelled", reason: "taskCancelled")
            return false
        }
        guard entries.contains(where: { $0.id == serverId }) else {
            await HTTPClient.shared.endIdentityTransition(lease)
            recordRegistryEvent(phase: "removeServer", outcome: "failed", reason: "unknownServer")
            return false
        }
        let removesActiveServer = activeServerId == serverId
        // Removing the active server can't be recorded once the gate is
        // closed, so those failures are logged instead.
        guard !Task.isCancelled else {
            await HTTPClient.shared.endIdentityTransition(lease)
            if removesActiveServer {
                Self.logger.error("removeServer cancelled before removing the server")
            } else {
                recordRegistryEvent(phase: "removeServer", outcome: "cancelled", reason: "taskCancelledBeforeRemoval")
            }
            return false
        }
        if removesActiveServer {
            // Stop the old server's responses and clear every cache before
            // the fallback is published.
            await HTTPClient.shared.cancelInFlightRequests()
            AuthService.shared.clearCachesForServerChange()
            guard !Task.isCancelled else {
                await HTTPClient.shared.endIdentityTransition(lease)
                Self.logger.error("removeServer cancelled after clearing caches")
                return false
            }
        }

        let snapshot = routingSnapshot()
        // The fallback becomes active before the list drops the removed
        // server, so the active ID always names a server in the list.
        if removesActiveServer {
            let fallback = entries.filter { $0.id != serverId }.sorted { $0.lastUsedAt > $1.lastUsedAt }.first
            mirror(fallback)
            activeServerId = fallback?.id
        }
        entries.removeAll { $0.id == serverId }
        guard persist() else {
            restore(snapshot)
            await HTTPClient.shared.endIdentityTransition(lease)
            if removesActiveServer {
                Self.logger.error("removeServer failed to persist the removal")
            } else {
                recordRegistryEvent(phase: "removeServer", outcome: "failed", reason: "persistFailed")
            }
            return false
        }

        if removesActiveServer {
            await TokenStore.shared.switchActiveServer(serverId: activeServerId ?? "")
        } else {
            recordRegistryEvent(phase: "removeServer", outcome: "succeeded", reason: "otherServer")
        }
        await TokenStore.shared.deleteTokens(for: serverId)
        launchPreferences.clearRememberedProfile(for: serverId)
        if removesActiveServer, resolveFallbackProfile, AuthService.shared.isLoggedIn {
            _ = await AuthService.shared.resolveActiveProfileForSession(holding: lease)
        }
        await HTTPClient.shared.endIdentityTransition(lease)
        if removesActiveServer { await resetServerScopedFeatures() }
        return true
    }

    /// Drops the old server's feature checks and cached profile once the
    /// address, profile, active ID and token slot all point at the new
    /// server, then checks again. A switch between signed-in servers can
    /// keep the session authenticated, so nothing else would trigger the
    /// checks before the next foreground.
    private func resetServerScopedFeatures() async {
        await MainActor.run {
            ImageSizeCapability.shared.reset()
            RequestsFeatureStore.shared.reset()
            CurrentProfileStore.shared.reset()
            RequestsEventBus.shared.reset()
            Task { await RequestsFeatureStore.shared.refresh() }
            Task { await CurrentProfileStore.shared.refresh() }
            Task { await ImageSizeCapability.shared.refresh() }
        }
    }

    // MARK: - Routing defaults

    /// The registry and the routing defaults, so a change that can't be
    /// saved can be put back.
    private struct RoutingSnapshot {
        let entries: [ServerEntry]
        let activeServerId: String?
        let serverURL: String?
        let mirroredServerID: String?
        let profileID: String?
    }

    private func routingSnapshot() -> RoutingSnapshot {
        RoutingSnapshot(
            entries: entries,
            activeServerId: activeServerId,
            serverURL: defaults.string(forKey: SharedStorage.serverUrlKey),
            mirroredServerID: defaults.string(forKey: SharedStorage.activeServerIdKey),
            profileID: defaults.string(forKey: SharedStorage.profileIdKey)
        )
    }

    private func restore(_ snapshot: RoutingSnapshot) {
        entries = snapshot.entries
        activeServerId = snapshot.activeServerId
        persist()
        defaults.set(snapshot.serverURL, forKey: SharedStorage.serverUrlKey)
        defaults.set(snapshot.mirroredServerID, forKey: SharedStorage.activeServerIdKey)
        defaults.set(snapshot.profileID, forKey: SharedStorage.profileIdKey)
    }

    /// Points the routing defaults at `entry` (or clears them) and drops the
    /// previous server's profile selection. Written before the observable
    /// active ID changes, so views reacting to it read matching defaults.
    private func mirror(_ entry: ServerEntry?) {
        if let entry {
            defaults.set(route(for: entry), forKey: "serverUrl")
            defaults.set(entry.id, forKey: SharedStorage.activeServerIdKey)
        } else {
            defaults.removeObject(forKey: "serverUrl")
            defaults.removeObject(forKey: SharedStorage.activeServerIdKey)
        }
        defaults.removeObject(forKey: SharedStorage.profileIdKey)
    }

    // MARK: - Extra addresses

    /// Which of each server's addresses this device last used, by server ID.
    /// Kept per device and never synced: a phone and an Apple TV reach the
    /// same server differently.
    private nonisolated static let routesKey = "vivid.serverRoutes.v1"
    nonisolated static let maximumAlternateAddresses = 4

    private nonisolated func storedRoutes() -> [String: String] {
        Self.storedRoutes(in: snapshots, defaults: defaults)
    }

    private nonisolated static func storedRoutes(in snapshots: RegistrySnapshots, defaults: SharedDefaults) -> [String: String] {
        snapshots.readRoutes {
            guard let data = defaults.data(forKey: routesKey),
                  let routes = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
            return routes
        }
    }

    private func storeRoute(_ address: String?, for serverID: String) {
        var routes = storedRoutes().filter { id, _ in entries.contains { $0.id == id } }
        routes[serverID] = address
        snapshots.writeRoutes(routes)
        if let data = try? JSONEncoder().encode(routes) { defaults.set(data, forKey: Self.routesKey) }
        routeRevision &+= 1
    }

    /// The address this device uses for `entry`: the extra address it last
    /// found answering while that's still one of the server's, otherwise the
    /// main address.
    func route(for entry: ServerEntry) -> String {
        _ = routeRevision
        guard let stored = storedRoutes()[entry.id] else { return entry.url }
        let key = Self.comparisonKey(for: stored)
        return entry.addresses.first { Self.comparisonKey(for: $0) == key } ?? entry.url
    }

    /// The address this device uses for a saved server, or nil when the
    /// server isn't saved.
    func route(forServerID id: String) -> String? {
        entry(with: id).map(route(for:))
    }

    /// `url` moved onto the address this device uses for a saved server (the
    /// active one by default) when it points at one of that server's other
    /// addresses, so artwork and files saved while another address was in
    /// use still load. Anything else, such as signed storage links on
    /// another host, comes back unchanged. Safe off the main actor.
    ///
    /// Without `serverID` the link is taken to be the active server's,
    /// unless it sits more specifically under another saved server's
    /// address (two servers behind one host, told apart by path).
    nonisolated static func rebasedOntoRoute(_ url: URL, serverID: String? = nil) -> URL {
        rebasedOntoRoute(url, serverID: serverID ?? activeServerIDSnapshot, checkingOtherServers: serverID == nil,
                         snapshots: sharedSnapshots, defaults: .shared)
    }

    /// `url` as it reads at each address of the saved server it belongs to,
    /// including addresses removed since launch, itself included. For
    /// removing everything cached for a link, whichever address was in use
    /// when it was fetched. Safe off the main actor.
    nonisolated static func addressVariants(of url: URL) -> Set<URL> {
        addressVariants(of: url, in: sharedSnapshots)
    }

    nonisolated func addressVariants(of url: URL) -> Set<URL> {
        Self.addressVariants(of: url, in: snapshots)
    }

    private nonisolated static func addressVariants(of url: URL, in snapshots: RegistrySnapshots) -> Set<URL> {
        let addressesSnapshot = snapshots
        var best: (id: String, addresses: [String], length: Int)?
        for (id, current) in addressesSnapshot.readAll() {
            let addresses = current + addressesSnapshot.readFormer(id)
            guard let length = Self.matchedBase(url, among: Self.requestBases(addresses, serverID: id))?.basePath.count,
                  length > (best?.length ?? -1) else { continue }
            best = (id, addresses, length)
        }
        guard let best, best.addresses.count > 1 else { return [url] }
        return Set([url] + best.addresses.map { rebase(url, serverID: best.id, from: best.addresses, onto: $0) })
    }

    /// `rebasedOntoRoute(_:serverID:)` for this registry. Addresses removed
    /// since launch still count as the server's, so what was queued while
    /// one was in use still moves.
    nonisolated func rebasedOntoRoute(_ url: URL, serverID id: String?, checkingOtherServers: Bool) -> URL {
        Self.rebasedOntoRoute(url, serverID: id, checkingOtherServers: checkingOtherServers,
                              snapshots: snapshots, defaults: defaults)
    }

    private nonisolated static func rebasedOntoRoute(
        _ url: URL, serverID id: String?, checkingOtherServers: Bool,
        snapshots: RegistrySnapshots, defaults: SharedDefaults
    ) -> URL {
        let addressesSnapshot = snapshots
        guard let id, let current = addressesSnapshot.read(id) else { return url }
        let addresses = current + addressesSnapshot.readFormer(id)
        guard addresses.count > 1 else { return url }
        let stored = storedRoutes(in: snapshots, defaults: defaults)[id].map(Self.comparisonKey(for:))
        let route = current.first { Self.comparisonKey(for: $0) == stored } ?? current[0]
        if checkingOtherServers {
            let own = Self.matchedBase(url, among: Self.requestBases(addresses, serverID: id))?.basePath.count ?? -1
            for (otherID, otherAddresses) in addressesSnapshot.readAll() where otherID != id {
                let other = Self.matchedBase(url, among: Self.requestBases(otherAddresses, serverID: otherID))?.basePath.count ?? -1
                if other > own { return url }
            }
        }
        return Self.rebase(url, serverID: id, from: addresses, onto: route)
    }

    /// `rebase(_:from:onto:)` with each address as the server's requests
    /// use it: Emby's API sits under `/emby`, which its links carry even
    /// when an address was saved without it.
    nonisolated static func rebase(_ url: URL, serverID: String, from addresses: [String], onto route: String) -> URL {
        let bases = requestBases(addresses, serverID: serverID)
        return rebase(url, from: bases, onto: requestBases([route], serverID: serverID)[0])
    }

    private nonisolated static func requestBases(_ addresses: [String], serverID: String) -> [String] {
        guard MediaServerProvider.forServerID(serverID) == .emby else { return addresses }
        return addresses.map { address in
            let normalized = normalize(url: address)
            guard var components = URLComponents(string: normalized) else { return normalized }
            // Built as `EmbyConnection.url` builds its requests: from the
            // decoded path, so `/%65mby` counts as `/emby` and reads as the
            // links Emby requests make.
            let decoded = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let endsInEmby = decoded.split(separator: "/").last?.lowercased() == "emby"
            components.path = "/" + (endsInEmby ? decoded : decoded.isEmpty ? "emby" : decoded + "/emby")
            return components.string ?? normalized
        }
    }

    /// A saved server's addresses, main first. Safe off the main actor.
    nonisolated static func addresses(forServerID id: String) -> [String]? {
        sharedSnapshots.read(id)
    }

    /// `addresses(forServerID:)` followed by those removed since launch, for
    /// moving links saved while one of them was in use.
    nonisolated static func addressesIncludingRemoved(forServerID id: String) -> [String]? {
        let addresses = sharedSnapshots
        return addresses.read(id).map { $0 + addresses.readFormer(id) }
    }

    /// `url` with the address it starts with, when that's one of `addresses`
    /// other than `route`, replaced by `route`. The scheme, host and port
    /// must match (a default port written or not), and the address's path
    /// must be a whole-segment prefix of the URL's path. When several
    /// addresses match, the one with the longest path is the one it starts
    /// with; when that's `route` itself, the URL is already there.
    nonisolated static func rebase(_ url: URL, from addresses: [String], onto route: String) -> URL {
        guard let target = URLComponents(string: normalize(url: route)),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let match = matchedBase(url, among: addresses + [route]),
              comparisonKey(for: match.address) != comparisonKey(for: route) else { return url }
        let path = components.percentEncodedPath
        components.scheme = target.scheme
        components.percentEncodedHost = target.percentEncodedHost
        components.port = target.port
        components.percentEncodedPath = target.percentEncodedPath + String(path.dropFirst(match.basePath.count))
        return components.url ?? url
    }

    /// The address among `addresses` that `url` sits under with the longest
    /// path, and that path.
    private nonisolated static func matchedBase(_ url: URL, among addresses: [String]) -> (address: String, basePath: String)? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let origin = originKey(components) else { return nil }
        let path = components.percentEncodedPath
        var best: (address: String, basePath: String)?
        for address in addresses {
            guard let base = URLComponents(string: normalize(url: address)), originKey(base) == origin else { continue }
            let basePath = base.percentEncodedPath
            guard basePath.isEmpty || path == basePath || path.hasPrefix(basePath + "/") else { continue }
            if basePath.count > (best?.basePath.count ?? -1) { best = (address, basePath) }
        }
        return best
    }

    /// The scheme, host and effective port, compared without case.
    private nonisolated static func originKey(_ components: URLComponents) -> String? {
        guard let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.percentEncodedHost?.lowercased(), !host.isEmpty else { return nil }
        let port = components.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }

    /// The saved server of type `provider` that `address` is one of the
    /// addresses of, main or extra, or nil when it's none of them.
    func savedServer(atAddress address: String, provider: MediaServerProvider) -> ServerEntry? {
        let key = Self.comparisonKey(for: address)
        return entries.first { entry in
            MediaServerProvider.forServerID(entry.id) == provider
                && entry.addresses.contains { Self.comparisonKey(for: $0) == key }
        }
    }

    /// The saved server's address matching `address`, in its saved spelling.
    func savedAddress(_ address: String, forServerID id: String) -> String? {
        let key = Self.comparisonKey(for: address)
        return entry(with: id)?.addresses.first { Self.comparisonKey(for: $0) == key }
    }

    /// Uses `address`, one of the server's own, for it from now on. For the
    /// active server the change happens inside an identity transition, so a
    /// request started on one address never finishes against the other;
    /// caches and Silo's playback progress counts stay, because it's the
    /// same server, account and profile. False when the address
    /// isn't the server's, the server stopped being active meanwhile or the
    /// transition couldn't be taken.
    ///
    /// With `replacing`, the change only happens while requests still go to
    /// that address, checked again inside the transition, so a later answer
    /// never undoes a move made meanwhile.
    @discardableResult
    func useAddress(_ address: String, forServerID id: String, replacing expected: String? = nil) async -> Bool {
        guard let match = savedAddress(address, forServerID: id) else { return false }
        let stillExpected = { [self] in
            expected.map { Self.comparisonKey(for: $0) == Self.comparisonKey(for: self.route(forServerID: id) ?? "") } ?? true
        }
        guard stillExpected() else { return false }
        guard id == activeServerId else {
            storeRoute(match, for: id)
            return true
        }
        if defaults.string(forKey: SharedStorage.serverUrlKey) == match {
            storeRoute(match, for: id)
            return true
        }
        guard let lease = await HTTPClient.shared.beginIdentityTransition() else { return false }
        // Checked again after waiting for the lease.
        guard id == activeServerId, savedAddress(match, forServerID: id) == match, stillExpected() else {
            await HTTPClient.shared.endIdentityTransition(lease)
            return false
        }
        await HTTPClient.shared.cancelInFlightRequests(keepingSiloPlaybackSessions: true)
        // And again after cancelling: another device may have removed the
        // address, or another check moved requests, meanwhile.
        guard id == activeServerId, savedAddress(match, forServerID: id) == match, stillExpected() else {
            await HTTPClient.shared.endIdentityTransition(lease)
            return false
        }
        let left = defaults.string(forKey: SharedStorage.serverUrlKey)
        storeRoute(match, for: id)
        defaults.set(match, forKey: SharedStorage.serverUrlKey)
        await HTTPClient.shared.endIdentityTransition(lease)
        // Another spelling of the same address leaves nothing behind.
        if let left, Self.normalize(url: left) != Self.normalize(url: match) { AddressFollowingRead.addressLeft(left) }
        recordRegistryEvent(phase: "switchAddress", outcome: "succeeded",
                            reason: match == entry(with: id)?.url ? "mainAddress" : "extraAddress")
        return true
    }

    /// Replaces a server's extra addresses, here and, through its saved
    /// profiles, on the person's other devices. A route that's no longer one
    /// of its addresses goes back to the main one; for the active server the
    /// caller switches requests over with `useAddress`. False when the
    /// server isn't saved or the change couldn't be saved.
    @discardableResult
    func setAlternateAddresses(_ addresses: [String], remoteServerID: String? = nil, forServerID id: String) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return false }
        let previousEntries = entries
        let mainKey = Self.comparisonKey(for: entries[index].url)
        var seen: Set<String> = [mainKey]
        let alternates = addresses.map(Self.normalize(url:)).filter { seen.insert(Self.comparisonKey(for: $0)).inserted }
        entries[index].alternateURLs = Array(alternates.prefix(Self.maximumAlternateAddresses))
        entries[index].addressesUpdatedAt = Date()
        if let remoteServerID, entries[index].remoteServerID == nil {
            entries[index].remoteServerID = remoteServerID
        }
        guard persist() else {
            entries = previousEntries
            persist()
            recordRegistryEvent(phase: "setAddresses", outcome: "failed", reason: "persistFailed")
            return false
        }
        Self.registerDiagnosticsSensitiveHosts([entries[index]])
        if let stored = storedRoutes()[id], savedAddress(stored, forServerID: id) == nil {
            storeRoute(nil, for: id)
        }
        recordRegistryEvent(phase: "setAddresses", outcome: "succeeded", reason: "count\(alternates.count)")
        return true
    }

    /// Takes `server`'s list of addresses from another device's copy when it
    /// changed more recently than the one saved here, keeping everything
    /// else saved here. True when the list changed.
    @discardableResult
    func adoptNewerAddresses(from server: ServerEntry) -> Bool {
        guard let local = entry(with: server.id),
              VividCloudAccountSync.hasNewerAddresses(server, than: local) else { return false }
        var updated = local
        updated.alternateURLs = server.alternateURLs
        updated.addressesUpdatedAt = server.addressesUpdatedAt
        return addOrUpdate(updated) != nil
    }

    /// Saves the identity a server reported at its main address, when it
    /// isn't known yet. It replaces one already saved only with
    /// `replacingSaved`, for a server that has just accepted the account's
    /// own sign-in while reporting the new one.
    func learnRemoteServerID(_ remoteServerID: String, forServerID id: String, replacingSaved: Bool = false) {
        guard let index = entries.firstIndex(where: { $0.id == id }), !remoteServerID.isEmpty,
              entries[index].remoteServerID == nil || (replacingSaved && entries[index].remoteServerID != remoteServerID)
        else { return }
        let previousEntries = entries
        entries[index].remoteServerID = remoteServerID
        if !persist() {
            entries = previousEntries
            persist()
        }
    }

    // MARK: - Addresses

    /// The key two spellings of one address share: the scheme and host
    /// lowercased and a default port dropped. An address that isn't http or
    /// https keeps its trimmed spelling.
    nonisolated static func comparisonKey(for url: String) -> String {
        canonicalComparisonURL(for: url) ?? normalize(url: url)
    }

    /// The registry key for an address. The exact normalised spelling is
    /// kept, because this value already scopes credentials and local data.
    nonisolated static func serverId(for url: String) -> String {
        Data(normalize(url: url).utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// The address a server ID was made from, with or without its Emby or
    /// Jellyfin prefix. Nil when the ID isn't one `serverId(for:)` makes.
    nonisolated static func address(forServerID id: String) -> String? {
        let provider = MediaServerProvider.forServerID(id)
        let prefix = provider.usesNativeUser ? provider.rawValue + ":" : ""
        guard id.hasPrefix(prefix) else { return nil }
        var encoded = String(id.dropFirst(prefix.count))
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let data = Data(base64Encoded: encoded), let address = String(data: data, encoding: .utf8),
              serverId(for: address) == String(id.dropFirst(prefix.count)),
              // Only an http or https address with a host, never an empty one.
              canonicalComparisonURL(for: address) != nil else { return nil }
        return address
    }

    /// Puts back a saved profile's server when its entry has gone missing,
    /// from the address in its ID, so the profile's sign-in and switching
    /// use its own server instead of falling back to the active one. On
    /// Apple TV it does nothing while the registry couldn't be read or
    /// decoded, so a partial list is never saved over it.
    @discardableResult
    func restoreEntry(forServerID id: String) -> ServerEntry? {
        if let entry = entry(with: id) { return entry }
        #if os(tvOS)
        guard !needsRegistryReadRetry, !hasUndecodableRegistry else { return nil }
        #endif
        guard let address = Self.address(forServerID: id) else { return nil }
        recordRegistryEvent(phase: "restoreServer", outcome: "attempted", reason: "missingForSavedProfile")
        return addOrUpdate(ServerEntry(id: id, url: address, fetchedName: nil, lastUsedAt: .distantPast))
    }

    /// The address to keep when a profile form switches to `provider`: a
    /// saved server of another type is swapped for the most recent saved
    /// server of this type, or cleared. A typed address is kept as entered.
    func address(_ input: String, keptFor provider: MediaServerProvider) -> String {
        let normalized = normalizedUserAddress(input)
        guard let saved = entries.first(where: { $0.url == normalized }),
              MediaServerProvider.forServerID(saved.id) != provider
        else { return input }
        return sortedEntries.first { MediaServerProvider.forServerID($0.id) == provider }?.url ?? ""
    }

    /// Normalises an address the user typed or pasted. Schemes and host names
    /// are case-insensitive but sign-in checks and server IDs aren't, so
    /// `Https://Media.Example.com` is lowercased to avoid a separate server.
    /// The path keeps its case, since reverse proxies can treat it as
    /// case-sensitive. An address matching a saved server reuses that
    /// server's stored spelling, so its ID and saved accounts stay the same.
    func normalizedUserAddress(_ input: String) -> String {
        let candidate = Self.lowercasedAddress(input)
        // Addresses are compared rather than IDs: an ID is made from one exact
        // spelling, so it wouldn't match the same server typed differently.
        if let canonical = Self.canonicalComparisonURL(for: candidate),
           let saved = entries.first(where: { Self.canonicalComparisonURL(for: $0.url) == canonical }) {
            return saved.url
        }
        return candidate
    }

    /// A typed address trimmed, with its scheme and host lowercased and the
    /// path's case kept.
    nonisolated static func lowercasedAddress(_ input: String) -> String {
        let trimmed = normalize(url: input)
        guard var components = URLComponents(string: trimmed), components.host != nil else { return trimmed }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        guard let lowered = components.string else { return trimmed }
        return normalize(url: lowered)
    }

    /// Trimmed, with trailing slashes removed.
    nonisolated static func normalize(url: String) -> String {
        var normalized = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while normalized.hasSuffix("/") { normalized.removeLast() }
        return normalized
    }

    /// An http or https address with its scheme and host lowercased and a
    /// default port dropped, for comparing addresses.
    private nonisolated static func canonicalComparisonURL(for url: String) -> String? {
        guard var components = URLComponents(string: normalize(url: url)),
              let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = components.host?.lowercased(),
              !host.isEmpty
        else { return nil }
        components.scheme = scheme
        components.host = host
        if (scheme == "http" && components.port == 80) || (scheme == "https" && components.port == 443) {
            components.port = nil
        }
        return components.string
    }

    // MARK: - Persistence

    /// Tries again what a locked Keychain stopped at launch: reading the
    /// Apple TV registry, then moving older profile selections.
    func retryInitialRegistryReadIfNeeded() throws {
        #if os(tvOS)
        if needsRegistryReadRetry {
            try loadTVRegistry()
            needsRegistryReadRetry = false
            needsProfileMigrationRetry = true
        }
        #endif
        if needsProfileMigrationRetry {
            try migrateLegacyProfileMappingsIfNeeded()
            needsProfileMigrationRetry = false
        }
    }

    #if os(tvOS)
    /// Reads the current Apple TV user's registry from their Keychain. Older
    /// installs move in from the per-user defaults, or from the registry once
    /// shared by every Apple TV user, taking only the servers this user's
    /// saved accounts use. A Keychain that can't be read throws, so nothing
    /// is erased or moved while it's locked.
    private func loadTVRegistry() throws {
        let currentKeychain = keychain.withAudience(.currentUser)
        let legacyKeychain = keychain.withAudience(.userIndependent)
        let currentEncoded = try currentKeychain.getChecked(Self.currentTVRegistryAccount)
        let currentState = currentEncoded.flatMap { $0.data(using: .utf8) }.flatMap {
            try? JSONDecoder().decode(SharedRegistryState.self, from: $0)
        }
        hasUndecodableRegistry = currentEncoded != nil && currentState == nil
        var loadedEntries = entries
        var loadedActiveID = activeServerId
        var savesLoadedList = false
        if let state = currentState {
            loadedEntries = state.entries
            loadedActiveID = defaults.string(forKey: SharedStorage.activeServerIdKey)
        } else if let data = defaults.data(forKey: Self.defaultsKey),
                  let legacy = try? JSONDecoder().decode(RegistryState.self, from: data) {
            loadedEntries = legacy.entries
            loadedActiveID = legacy.activeServerId
            savesLoadedList = true
        } else if let encoded = try legacyKeychain.getChecked(Self.sharedTVRegistryAccount),
                  let data = encoded.data(using: .utf8),
                  let state = try? JSONDecoder().decode(SharedRegistryState.self, from: data) {
            loadedActiveID = defaults.string(forKey: SharedStorage.activeServerIdKey)
            let owned = Self.ownedLegacyServerIDs(
                savedAccounts: defaults.data(forKey: "vivid.accounts.v1"),
                activeServerID: loadedActiveID
            )
            loadedEntries = state.entries.filter { owned.contains($0.id) }
            savesLoadedList = !loadedEntries.isEmpty
        }
        if loadedActiveID == nil || !loadedEntries.contains(where: { $0.id == loadedActiveID }) {
            loadedActiveID = loadedEntries.sorted { $0.lastUsedAt > $1.lastUsedAt }.first?.id
        }
        // The list first, then an active ID from it, so code off the main
        // actor never reads an active server that isn't in the list.
        entries = loadedEntries
        activeServerId = loadedActiveID
        Self.registerDiagnosticsSensitiveHosts(entries)
        // Nothing is saved over settings that couldn't be read.
        guard FreshInstallLocalData.settingsAreReadable else { return }
        if savesLoadedList { persist() }
        mirrorActiveServer()
    }
    #endif

    private func load() {
        #if os(tvOS)
        do { try loadTVRegistry() }
        catch { needsRegistryReadRetry = true }
        #else
        guard let data = defaults.data(forKey: Self.defaultsKey) else { return }
        do {
            let state = try JSONDecoder().decode(RegistryState.self, from: data)
            entries = state.entries
            activeServerId = state.activeServerId
            Self.registerDiagnosticsSensitiveHosts(state.entries)
        } catch {
            Self.logger.error("Registry decode failed: \(error.localizedDescription, privacy: .public). Starting empty.")
            return
        }
        // Nothing is saved over settings that couldn't be read.
        guard FreshInstallLocalData.settingsAreReadable else { return }
        // `SharedDefaults` reads fall back to the standard defaults, but Top
        // Shelf only sees the App Group suite, so the first launch after an
        // upgrade saves the registry there too.
        if defaults.suite.data(forKey: Self.defaultsKey) == nil {
            persist()
            if let activeServer {
                defaults.set(route(for: activeServer), forKey: SharedStorage.serverUrlKey)
            }
        }
        // Vivid may have stopped after an address was removed but before
        // requests moved off it. A request address that's still one of the
        // active server's is left alone; nothing is checked over the network.
        if let activeServer, let routed = defaults.string(forKey: SharedStorage.serverUrlKey),
           savedAddress(routed, forServerID: activeServer.id) == nil {
            defaults.set(route(for: activeServer), forKey: SharedStorage.serverUrlKey)
        }
        #endif
    }

    /// A registry change for diagnostics. An entry is an address, a name and
    /// an ID that is base64 of the address, so none of them are logged: only
    /// the change and its outcome.
    private func recordRegistryEvent(phase: String, outcome: String, reason: String) {
        #if os(iOS) || os(tvOS)
        DiagTrace.breadcrumb(
            .essential,
            category: .lifecycle,
            tag: "Servers",
            message: "server registry changed",
            attrs: [
                "phase": .string(phase),
                "outcome": .string(outcome),
                "reason": .string(reason),
            ]
        )
        #endif
    }

    /// Every saved server's host, not just the active one's, is hashed in
    /// diagnostics lines.
    private nonisolated static func registerDiagnosticsSensitiveHosts(_ entries: [ServerEntry]) {
        #if os(iOS) || os(tvOS)
        for entry in entries {
            for address in entry.addresses {
                if let host = URL(string: address)?.host {
                    DiagLog.registerSensitiveHost(host)
                }
            }
        }
        #endif
    }

    /// Saves the registry and reads it back. On Apple TV the list goes in the
    /// current user's Keychain and the active ID in their defaults, and the
    /// older defaults copy is removed.
    @discardableResult
    private func persist() -> Bool {
        if let persistenceOverride, !persistenceOverride(entries, activeServerId) {
            return false
        }
        #if os(tvOS)
        do {
            let data = try JSONEncoder().encode(SharedRegistryState(entries: entries))
            guard let encoded = String(data: data, encoding: .utf8) else { return false }
            let currentKeychain = keychain.withAudience(.currentUser)
            guard currentKeychain.set(encoded, for: Self.currentTVRegistryAccount),
                  currentKeychain.get(Self.currentTVRegistryAccount) == encoded else { return false }
            // A list that couldn't be decoded has now been replaced by a good one.
            hasUndecodableRegistry = false
            defaults.removeObject(forKey: Self.defaultsKey)
            if let activeServerId {
                defaults.set(activeServerId, forKey: SharedStorage.activeServerIdKey)
                return defaults.string(forKey: SharedStorage.activeServerIdKey) == activeServerId
            }
            defaults.removeObject(forKey: SharedStorage.activeServerIdKey)
            return defaults.string(forKey: SharedStorage.activeServerIdKey) == nil
        } catch {
            Self.logger.error("Registry encode failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        #else
        do {
            let data = try JSONEncoder().encode(RegistryState(activeServerId: activeServerId, entries: entries))
            defaults.set(data, forKey: Self.defaultsKey)
            return defaults.data(forKey: Self.defaultsKey) == data
        } catch {
            Self.logger.error("Registry encode failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        #endif
    }

    private func mirrorActiveServer() {
        guard let active = activeServer else {
            defaults.removeObject(forKey: SharedStorage.serverUrlKey)
            defaults.removeObject(forKey: SharedStorage.activeServerIdKey)
            return
        }
        defaults.set(route(for: active), forKey: SharedStorage.serverUrlKey)
        defaults.set(active.id, forKey: SharedStorage.activeServerIdKey)
    }

    /// Moves the older registry's profile ID into the current user's launch
    /// store. The old field stays saved until the new mapping and the account
    /// epoch can be read back, so an interrupted move tries again. A Keychain
    /// that can't be read throws and keeps the old field.
    private func migrateLegacyProfileMappingsIfNeeded() throws {
        let accountKeychain = keychain.withAudience(SharedStorage.accountCredentialAudience)
        let profileKeychain = keychain.withAudience(.currentUser)
        for index in entries.indices {
            guard let profileID = entries[index].legacyProfileId, !profileID.isEmpty else { continue }
            let serverID = entries[index].id
            let accessKey = TokenStore.accessTokenKey(for: serverID)
            let epochKey = TokenStore.accountEpochKey(for: serverID)

            guard try accountKeychain.getChecked(accessKey) != nil else {
                // A signed-out entry has no account to bind the profile to.
                entries[index].legacyProfileId = nil
                if !persist() { entries[index].legacyProfileId = profileID }
                continue
            }

            let accountEpoch: String
            if let existing = try accountKeychain.getChecked(epochKey), !existing.isEmpty {
                accountEpoch = existing
            } else {
                let generated = UUID().uuidString
                guard accountKeychain.set(generated, for: epochKey),
                      try accountKeychain.getChecked(epochKey) == generated else { continue }
                accountEpoch = generated
            }

            let requiresPIN = try profileKeychain.getChecked(TokenStore.profileTokenKey(for: serverID)) != nil
            guard launchPreferences.migrateLegacyProfile(
                profileID: profileID,
                requiresPIN: requiresPIN,
                accountEpoch: accountEpoch,
                for: serverID
            ) else { continue }
            entries[index].legacyProfileId = nil
            if !persist() { entries[index].legacyProfileId = profileID }
        }
    }
}
