#if os(iOS) || os(tvOS)
import CryptoKit
import Foundation
import Observation

/// MDBList sync for the active server account and profile: completed
/// watches go to MDBList, and the server watchlist and MDBList's are kept in
/// step both ways. Connecting only checks the key; watched history is never
/// imported or scanned.
///
/// The API key joins the iCloud vault through `VividCloudPreferences`. The
/// checkpoint and the watchlist baseline stay in this device's defaults.
@Observable @MainActor
final class MDBListSyncStore {
    static let shared = MDBListSyncStore()

    /// Vivid's own connection for this profile, with a key in the vault.
    private(set) var hasLocalConnection = false {
        didSet { wakeup.wake() }
    }
    private let wakeup = TrackerSyncWakeup()
    private(set) var isSyncing = false
    private(set) var syncProgress: MDBListSyncProgress?
    private(set) var localStatus = String(localized: "Not connected")
    private(set) var watchlistRevision = 0

    /// Connected here or on the profile's Silo server.
    var isConnected: Bool { hasLocalConnection || isServerManaged }
    /// The profile's Silo server syncs MDBList itself, so Vivid doesn't.
    var isServerManaged: Bool { SiloServerTrackers.shared.isConnected(.mdblist, scope: loadedScope) }
    /// Connect sets MDBList up on the profile's Silo server.
    var connectsOnServer: Bool { !hasLocalConnection && SiloServerTrackers.shared.offers(.mdblist, scope: loadedScope) }
    var status: String {
        isServerManaged ? SiloServerTrackers.shared.status(.mdblist, scope: loadedScope) : localStatus
    }

    private let keychain = SharedKeychain(audience: .currentUser)
    private let client = MDBListClient()
    private var loadedScope: String?
    private var credential = ""
    private var revision = UUID()
    private var nextSync = Date.distantPast
    private var quotaRetryAfter = Date.distantPast
    private var state = Checkpoint()
    private var watchlistEntries: [String: WatchlistEntry] = [:]
    /// The last watchlist pass hit its batch limit, so the next check
    /// carries on.
    private var pendingWatchlistWork = false

    /// What the last sync confirmed for one server watchlist title.
    struct WatchlistEntry: Codable {
        var item: MDBListWatchlistItem
        var local: Bool
        var remote: Bool
    }
    struct Checkpoint: Codable {
        var userID: Int = 0
        /// MDBList IDs (`type:provider:value`) MDBList has confirmed as watched.
        var acknowledged: Set<String> = []
        var exportedContentIDs: Set<String> = []
        /// Completed watches still to send, with when they finished.
        /// Optional, because checkpoints from before the queue have none.
        var pendingCompletions: [String: String]? = [:]
        var quotaRetryAfter: Date?
        var lastSync: Date?
        var watchlistCheck: WatchlistCheck?
        var unmatchedUntil: [String: Date]?
    }

    /// A shortcut only. Never use these inputs to infer a removal.
    struct WatchlistCheck: Codable {
        /// How long matches stand while neither list changes, and so the
        /// longest a title newly added to the server waits to be matched.
        static let recheckInterval: TimeInterval = 60 * 60

        let digest: Data
        let checkedAt: Date

        struct Inputs: Encodable {
            let local: [String]
            let remote: [MDBListWatchlistItem]
            let removed: [String]
            let baseline: [String: WatchlistEntry]
        }

        static func fingerprint(_ value: some Encodable) throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return Data(SHA256.hash(data: try encoder.encode(value)))
        }

        func covers(_ inputs: Inputs, now: Date) throws -> Bool {
            guard now >= checkedAt, now.timeIntervalSince(checkedAt) < Self.recheckInterval else { return false }
            return try digest == Self.fingerprint(inputs)
        }
    }

    var contextKey: String { scope ?? "signed-out" }
    private var scope: String? {
        guard let account = VividCloudPreferences.matchingActiveAccount,
              let profile = account.profile?.id else { return nil }
        return VividCloudPreferences.pluginScope(server: account.serverID, user: account.userID, profile: profile)
    }
    private static func credentialKey(_ scope: String) -> String { "vivid.mdblist.key.v1." + scope }
    private static func checkpointKey(_ scope: String) -> String { "vivid.mdblist.history.v1." + scope }
    private static func watchlistKey(_ scope: String) -> String { "vivid.mdblist.watchlist.v1." + scope }
    /// The history import's old record. Connecting no longer imports, so
    /// it's only ever removed.
    private static func importKey(_ scope: String) -> String { "vivid.mdblist.imports.v1." + scope }

    /// Removing a saved profile removes its sync position from this device:
    /// the history checkpoint, the watchlist baseline and the import records
    /// older versions left. MDBList keeps the person's history and lists.
    /// The API key goes through the vault.
    static func forget(scope: String, defaults: UserDefaults = .standard) {
        for key in [checkpointKey(scope), watchlistKey(scope), importKey(scope), importKey(scope) + ".ignored"] {
            defaults.removeObject(forKey: key)
        }
        guard shared.loadedScope == scope else { return }
        shared.loadedScope = nil
        shared.reload()
    }

    func reload() {
        let current = scope
        let storedCredential = current.flatMap { keychain.get(Self.credentialKey($0)) } ?? ""
        guard loadedScope != current || credential != storedCredential else { return }
        revision = UUID()
        syncProgress = nil
        loadedScope = current
        credential = storedCredential
        state = current.flatMap { UserDefaults.standard.data(forKey: Self.checkpointKey($0)) }
            .flatMap { try? JSONDecoder().decode(Checkpoint.self, from: $0) } ?? Checkpoint()
        if let current {
            UserDefaults.standard.removeObject(forKey: Self.importKey(current))
            UserDefaults.standard.removeObject(forKey: Self.importKey(current) + ".ignored")
        }
        watchlistEntries = current.flatMap { UserDefaults.standard.data(forKey: Self.watchlistKey($0)) }
            .flatMap { try? JSONDecoder().decode([String: WatchlistEntry].self, from: $0) } ?? [:]
        hasLocalConnection = !credential.isEmpty
        localStatus = hasLocalConnection ? String(localized: "Connected") : String(localized: "Not connected")
        nextSync = .distantPast
        quotaRetryAfter = state.quotaRetryAfter ?? .distantPast
    }

    /// Asks the profile's Silo server whether it syncs MDBList itself. When it
    /// does, the server wins: Vivid's own connection for the profile is
    /// removed, here and through the vault on the person's other devices.
    func refreshServer() async {
        reload()
        guard let capturedScope = scope, let context = await SiloServerTrackers.activeContext(),
              context.scope == capturedScope,
              MediaServerProvider.forServerID(context.auth.account.serverId) == .silo else { return }
        guard (try? await SiloServerTrackers.shared.refresh(scope: capturedScope, auth: context.auth)) != nil,
              scope == capturedScope, hasLocalConnection, isServerManaged else { return }
        retireLocalConnection(scope: capturedScope)
    }

    func connect(_ input: String) async throws {
        reload()
        guard let capturedScope = scope else { throw MDBListFailure.noProfile }
        let capturedRevision = revision
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.count <= 4096, !key.contains(where: \.isWhitespace) else {
            throw MDBListFailure.invalidKey
        }
        if let auth = await TokenStore.shared.captureOrdinaryRequestAuth(), auth.accessToken != nil,
           MediaServerProvider.forServerID(auth.account.serverId) == .silo {
            guard let context = await SiloServerTrackers.activeContext(), context.scope == capturedScope,
                  context.auth.account == auth.account, context.auth.profileId == auth.profileId
            else { throw CancellationError() }
            try await SiloServerTrackers.shared.refresh(scope: capturedScope, auth: auth, force: true)
            guard scope == capturedScope, revision == capturedRevision else { throw CancellationError() }
            if SiloServerTrackers.shared.isConnected(.mdblist, scope: capturedScope) { return }
            if SiloServerTrackers.shared.offers(.mdblist, scope: capturedScope) {
                do {
                    try await SiloServerTrackers.shared.connect(.mdblist, apiKey: key, scope: capturedScope, auth: auth)
                } catch ServerTrackerFailure.refused { throw MDBListFailure.invalidKey }
                return
            }
        }
        let userID = try await client.validate(key: key)
        try Task.checkCancellation()
        guard scope == capturedScope, revision == capturedRevision else { throw CancellationError() }
        try VividCloudPreferences.shared.setPluginCredential(key, for: Self.credentialKey(capturedScope))
        if state.userID != userID {
            state = Checkpoint(userID: userID)
            watchlistEntries = [:]
            UserDefaults.standard.removeObject(forKey: Self.importKey(capturedScope) + ".ignored")
        }
        quotaRetryAfter = state.quotaRetryAfter ?? .distantPast
        credential = key
        revision = UUID()
        hasLocalConnection = true
        localStatus = String(localized: "Connected")
        nextSync = .distantPast
        try save()
        VividCloudPreferences.shared.schedule()
    }

    /// Removes the server's connection when the server syncs MDBList, and
    /// Vivid's own otherwise.
    func disconnect() async throws {
        reload()
        guard let scope else { throw MDBListFailure.noProfile }
        if isServerManaged {
            guard let context = await SiloServerTrackers.activeContext(), context.scope == scope else { throw CancellationError() }
            try await SiloServerTrackers.shared.disconnect(.mdblist, scope: scope, auth: context.auth)
            return
        }
        try VividCloudPreferences.shared.setPluginCredential(nil, for: Self.credentialKey(scope))
        credential = ""
        revision = UUID()
        hasLocalConnection = false
        localStatus = String(localized: "Not connected")
        syncProgress = nil
        VividCloudPreferences.shared.schedule()
    }

    /// The server owns MDBList for this profile: Vivid's key, checkpoint and
    /// watchlist baseline for it go. MDBList keeps the person's history and
    /// lists, and the server carries on syncing them.
    /// A key the vault won't remove is tried again on the next check.
    private func retireLocalConnection(scope: String) {
        // A pass already under way stops here, even if the cleanup fails.
        revision = UUID()
        guard (try? VividCloudPreferences.shared.setPluginCredential(nil, for: Self.credentialKey(scope))) != nil else { return }
        Self.forget(scope: scope)
        credential = ""
        revision = UUID()
        hasLocalConnection = false
        localStatus = String(localized: "Not connected")
        syncProgress = nil
        state = Checkpoint()
        watchlistEntries = [:]
        VividCloudPreferences.shared.schedule()
    }

    /// A connection the server keeps follows the server's own schedule.
    func syncNow() {
        guard !isServerManaged else { return }
        Task { await sync(force: true) }
    }

    // Only called after the originating server confirms a completed watch.
    // `watchedAt` is when it finished, which for a download can be days ago.
    func completedWatch(contentID: String, watchedAt: Date = Date(), expected: CapturedOrdinaryRequestAuth?) async {
        guard let expected, let current = await TokenStore.shared.captureOrdinaryRequestAuth(),
              current.account == expected.account, current.profileId == expected.profileId else { return }
        reload()
        guard hasLocalConnection, !state.exportedContentIDs.contains(contentID) else { return }
        if state.pendingCompletions?[contentID] == nil {
            if state.pendingCompletions == nil { state.pendingCompletions = [:] }
            state.pendingCompletions?[contentID] = ISO8601DateFormatter().string(from: watchedAt)
        }
        do { try save(); nextSync = .distantPast }
        catch { localStatus = String(localized: "Your server progress is saved. MDBList will try again later.") }
    }

    func run(playerOpen: () -> Bool) async {
        reload()
        while !Task.isCancelled {
            if hasLocalConnection && (!playerOpen() || state.pendingCompletions?.isEmpty == false) {
                await sync()
            }
            await wakeup.wait(connected: hasLocalConnection)
        }
    }

    func sync(force: Bool = false) async {
        reload()
        guard hasLocalConnection, !isSyncing, Date() >= quotaRetryAfter,
              force || Date() >= nextSync, let scope else { return }
        isSyncing = true
        defer { isSyncing = false; syncProgress = nil }
        let generation = revision
        let key = credential
        guard let auth = await TokenStore.shared.captureOrdinaryRequestAuth(),
              let profile = auth.profileId, auth.accessToken != nil,
              self.scope == scope, revision == generation else { return }
        // A Silo server that syncs MDBList for this profile owns it, so
        // Vivid's own connection goes. One that didn't say holds this pass
        // back rather than risk both syncing.
        if MediaServerProvider.forServerID(auth.account.serverId) == .silo {
            guard let context = await SiloServerTrackers.activeContext(), context.scope == scope,
                  context.auth.account == auth.account, context.auth.profileId == auth.profileId else { return }
            do {
                try await SiloServerTrackers.shared.refresh(scope: scope, auth: auth)
            } catch is CancellationError {
                return
            } catch {
                // A late failure is about the profile that asked, too.
                guard self.scope == scope, revision == generation else { return }
                nextSync = Date().addingTimeInterval(120)
                if force { localStatus = ServerTrackerFailure.unavailable.localizedDescription }
                return
            }
        }
        guard self.scope == scope, revision == generation else { return }
        if isServerManaged {
            retireLocalConnection(scope: scope)
            return
        }
        let identity = HTTPRequestIdentity(serverId: auth.account.serverId, serverURL: auth.account.serverURL,
                                           profileId: profile, clientFamily: "apple",
                                           credentialGenerationID: auth.account.credentialGenerationID)
        localStatus = String(localized: "Syncing…")
        pendingWatchlistWork = false
        syncProgress = MDBListSyncProgress(step: 1, label: String(localized: "Sending completed watches"))
        // Ten-minute checks bound routine usage; failures back off as well.
        nextSync = Date().addingTimeInterval(600)
        do {
            let userID = try await client.validate(key: key)
            try await validate(scope: scope, revision: generation, auth: auth)
            if state.userID != userID {
                let queued = state.userID == 0 ? state.pendingCompletions : [:]
                state = Checkpoint(userID: userID, pendingCompletions: queued)
                watchlistEntries = [:]
                UserDefaults.standard.removeObject(forKey: Self.importKey(scope) + ".ignored")
                try save()
            }
            var unresolvedExports = 0
            let pending = (state.pendingCompletions ?? [:]).sorted { $0.value < $1.value }
            for (contentID, watchedAt) in pending {
                try await validate(scope: scope, revision: generation, auth: auth)
                syncProgress = MDBListSyncProgress(step: 1, label: String(localized: "Sending completed watches"))
                let detail: ItemDetail
                do {
                    let raw = try await HTTPClient.shared.requestData(method: "GET",
                        path: "/api/v1/catalog/items/\(contentID)", requestIdentity: identity)
                    detail = try Self.decoder().decode(ItemDetail.self, from: raw.data)
                } catch HTTPError.http(statusCode: 404, body: _) {
                    unresolvedExports += 1
                    continue
                }
                try await validate(scope: scope, revision: generation, auth: auth)
                guard detail.type == "movie" || detail.type == "episode" else {
                    state.pendingCompletions?.removeValue(forKey: contentID)
                    try save()
                    continue
                }
                guard detail.userData?.played == true else {
                    if detail.userData?.played == false {
                        state.pendingCompletions?.removeValue(forKey: contentID)
                        try save()
                    } else { unresolvedExports += 1 }
                    continue
                }
                let ids = Self.identifiers(detail)
                guard let preferred = ids.first else { unresolvedExports += 1; continue }
                if !ids.contains(where: { state.acknowledged.contains($0.key) }) {
                    do {
                        try await client.add(preferred, watchedAt: watchedAt, key: key)
                    } catch MDBListFailure.incomplete {
                        try await validate(scope: scope, revision: generation, auth: auth)
                        unresolvedExports += 1
                        continue
                    }
                    try await validate(scope: scope, revision: generation, auth: auth)
                }
                state.acknowledged.formUnion(ids.map(\.key))
                state.exportedContentIDs.insert(contentID)
                state.pendingCompletions?.removeValue(forKey: contentID)
                try save()
            }
            try await syncWatchlist(scope: scope, generation: generation, auth: auth, identity: identity, key: key, force: force)
            try await validate(scope: scope, revision: generation, auth: auth)
            state.lastSync = Date()
            try save()
            if unresolvedExports > 0 {
                localStatus = String(localized: "Sync finished. \(unresolvedExports) watched items could not be matched or confirmed and will be retried.")
            } else {
                localStatus = pendingWatchlistWork ? String(localized: "This batch is synced. More watchlist changes remain for the next check.") : String(localized: "Watched history and watchlists are synced.")
            }
        } catch is CancellationError {
            guard revision == generation else { return }
            try? save()
            localStatus = String(localized: "Connected. Sync paused.")
        } catch {
            guard revision == generation else { return }
            try? save()
            localStatus = (error as? MDBListFailure)?.localizedDescription ?? String(localized: "Sync interrupted. It will try again later.")
            // The quota pause outlives a relaunch, so it's saved with the checkpoint.
            if case MDBListFailure.quota = error {
                quotaRetryAfter = Date().addingTimeInterval(3600)
                state.quotaRetryAfter = quotaRetryAfter
                nextSync = quotaRetryAfter
                try? save()
            }
        }
    }

    func watchlistChanged(expected: CapturedOrdinaryRequestAuth?) async {
        guard let expected, let current = await TokenStore.shared.captureOrdinaryRequestAuth(),
              current.account == expected.account, current.profileId == expected.profileId else { return }
        reload()
        guard hasLocalConnection else { return }
        nextSync = .distantPast
    }

    private func syncWatchlist(scope: String, generation: UUID, auth: CapturedOrdinaryRequestAuth,
                              identity: HTTPRequestIdentity, key: String, force: Bool) async throws {
        func validateContext() async throws {
            try await validate(scope: scope, revision: generation, auth: auth)
        }
        // Titles already identified in this pass. Emby's and Jellyfin's listings
        // identify theirs; one listed without an ID Vivid can use isn't here,
        // so it's asked for by itself, as every title is on Silo.
        var detailCache: [String: MDBListWatchlistItem] = [:]
        let listingsIdentify = MediaServerProvider.forServerID(auth.account.serverId) != .silo
        /// Every page, or for a title search with a limit, only until it has
        /// more results than that. A watchlist is never read with one.
        func catalog(path: String, query: [String: String] = [:], limit: Int? = nil) async throws -> [SyncCatalogPage.Row] {
            var items: [SyncCatalogPage.Row] = []
            var seen = Set<String>()
            var offset = 0
            var snapshot: String?
            for page in 0..<100 {
                try await validateContext()
                var q = query.merging(["offset": String(offset), "limit": "100"]) { _, new in new }
                if let snapshot { q["snapshot"] = snapshot }
                let raw = try await HTTPClient.shared.requestData(method: "GET", path: path, query: q, requestIdentity: identity)
                let response = try Self.decoder().decode(SyncCatalogPage.self, from: raw.data)
                try await validateContext()
                if snapshot == nil { snapshot = response.snapshot }
                for item in response.items {
                    guard seen.insert(item.contentId).inserted else { throw MDBListFailure.incomplete }
                    items.append(item)
                    if listingsIdentify {
                        detailCache[item.contentId] = Self.watchlistItem(
                            type: item.type, title: item.title, tmdb: item.tmdbId, imdb: item.imdbId)
                    }
                }
                if let limit, items.count > limit { return items }
                offset += response.items.count
                let more = response.hasMore ?? (response.total.map { offset < $0 } ?? (response.items.count == 100))
                if !more { return items }
                guard !response.items.isEmpty, page < 99 else { throw MDBListFailure.incomplete }
            }
            throw MDBListFailure.incomplete
        }
        var missingDetails = Set<String>()
        func detail(_ contentID: String) async throws -> MDBListWatchlistItem? {
            try await validateContext()
            if let cached = detailCache[contentID] { return cached }
            if missingDetails.contains(contentID) { return nil }
            do {
                let raw = try await HTTPClient.shared.requestData(method: "GET", path: "/api/v1/catalog/items/\(contentID)",
                    requestIdentity: identity)
                let item = try Self.decoder().decode(ItemDetail.self, from: raw.data)
                try await validateContext()
                let resolved = Self.watchlistItem(type: item.type, title: item.title, tmdb: item.tmdbId, imdb: item.imdbId)
                detailCache[contentID] = resolved
                return resolved
            } catch HTTPError.http(statusCode: 404, body: _) {
                // A late 404 is about the profile that asked, too.
                try await validateContext()
                missingDetails.insert(contentID)
                return nil
            }
        }
        // On Emby and Jellyfin the watchlist is Vivid's own, shared through
        // iCloud. Take in other devices' changes first, so a title removed
        // elsewhere isn't read as still wanted here and sent back.
        await VividCloudPreferences.shared.refreshProviderWatchlists()
        try await validateContext()
        syncProgress = MDBListSyncProgress(step: 2, label: String(localized: "Reading watchlists"))
        var remote = try await client.watchlist(key: key)
        try await validateContext()
        let local = try await catalog(path: "/api/v1/watchlist")
        // Silo's listing leaves fully watched series out, so a title the last
        // pass confirmed is asked about before it counts as removed.
        let localIDs = try await SyncWatchlistEntries.complete(
            listed: Set(local.map(\.contentId)),
            alsoCheck: watchlistEntries.filter { $0.value.local }.keys,
            auth: auth, identity: identity, validate: validateContext)
        let now = Date()
        try await validateContext()
        let removed = VividCloudPreferences.shared.removedProviderWatchlistIDs().sorted()
        func inputs() -> WatchlistCheck.Inputs {
            .init(local: localIDs.sorted(), remote: remote, removed: removed, baseline: watchlistEntries)
        }
        if !force, try state.watchlistCheck?.covers(inputs(), now: now) == true { return }
        // A reply missing most of the titles the last sync confirmed is more
        // likely a bad answer than a mass removal, and trusting it would take
        // them off Vivid's watchlist too. It's read once more, and only a
        // title missing from both replies counts as gone.
        if MDBListRemovalCheck.isSuspicious(confirmed: watchlistEntries.values.filter(\.remote).map(\.item), remote: remote) {
            let again = try await client.watchlist(key: key)
            try await validateContext()
            let listed = Set(again.flatMap(\.keys))
            remote = again + remote.filter { $0.keys.isDisjoint(with: listed) }
        }
        // Only a complete, settled pass can enable the shortcut again.
        state.watchlistCheck = nil
        var unmatched: [String: Date] = [:]
        var resolved: [String: MDBListWatchlistItem] = [:]
        // Revalidate mappings even for absent local entries: a missing library item
        // must never be mistaken for an intentional watchlist removal.
        let remoteIndex = MDBListWatchlistIndex(remote)
        let activeMappings = watchlistEntries.filter { _, entry in
            entry.local || entry.remote || remoteIndex.hasMatch(for: entry.item)
        }
        let lookupIDs = localIDs.union(activeMappings.keys).sorted()
        let lookupCount = lookupIDs.count + remote.count
        for (index, id) in lookupIDs.enumerated() {
            syncProgress = MDBListSyncProgress(step: 2, label: String(localized: "Checking watchlist matches"), completed: index, total: lookupCount)
            if let item = try await detail(id) {
                if let old = watchlistEntries[id], !old.item.matches(item) { continue }
                resolved[id] = item
            }
        }
        var resolvedIndex = MDBListWatchlistIndex(resolved.values)
        for (index, item) in remote.enumerated() {
            syncProgress = MDBListSyncProgress(step: 2, label: String(localized: "Checking watchlist matches"), completed: lookupIDs.count + index, total: lookupCount)
            guard !resolvedIndex.hasMatch(for: item) else { continue }
            guard !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let token = try WatchlistCheck.fingerprint(item).base64EncodedString()
            if !force, let expiry = state.unmatchedUntil?[token], expiry > now {
                unmatched[token] = expiry
                continue
            }
            let candidates = try await catalog(path: "/api/v1/catalog",
                query: ["q": item.title, "type": item.type == "show" ? "series" : "movie"], limit: 100)
            // Never choose from a truncated candidate set or fan out across a huge ambiguous title.
            guard candidates.count <= 100 else {
                unmatched[token] = now.addingTimeInterval(WatchlistCheck.recheckInterval)
                continue
            }
            var matches: [String: MDBListWatchlistItem] = [:]
            for (candidateIndex, candidate) in candidates.enumerated() {
                syncProgress = MDBListSyncProgress(step: 2, label: String(localized: "Matching \(item.title)"), completed: candidateIndex, total: candidates.count)
                if let found = try await detail(candidate.contentId), found.matches(item) { matches[candidate.contentId] = found }
            }
            if matches.isEmpty { unmatched[token] = now.addingTimeInterval(WatchlistCheck.recheckInterval) }
            // A title already identified keeps the IDs it was given first.
            if matches.count == 1, let (id, found) = matches.first, resolved[id] == nil {
                resolved[id] = found
                resolvedIndex.insert(found)
            }
        }
        // Titles taken off Vivid's own watchlist on any device (Emby and Jellyfin).
        let removedElsewhere = VividCloudPreferences.shared.removedProviderWatchlistIDs()
        var localWrites = false
        defer { if localWrites { watchlistRevision += 1 } }
        var remoteWrites = false
        var plans: [(String, MDBListWatchlistItem, Bool)] = []
        // Titles this pass changed on the server, and those it added.
        var writtenLocally = Set<String>()
        var addedLocally = Set<String>()
        var mutations = 0
        var localRemovals = 0
        var goneFromBoth = Set<String>()
        for (index, entry) in resolved.sorted(by: { $0.key < $1.key }).enumerated() {
            let (id, item) = entry
            syncProgress = MDBListSyncProgress(step: 2, label: String(localized: "Syncing watchlist changes"), completed: index, total: resolved.count)
            // Ambiguous server copies and conflicting remote IDs remain untouched.
            guard resolvedIndex.hasOnlyOneMatch(for: item) else { continue }
            let overlaps = remoteIndex.sharingID(with: item)
            guard overlaps.allSatisfy({ $0.matches(item) }) else { continue }
            let remotePresent = !overlaps.isEmpty
            let localPresent = localIDs.contains(id)
            let previous = watchlistEntries[id]
            // With no record of this title yet, MDBList still listing it
            // would read as a title to add. It was removed in Vivid, perhaps
            // on another device, so it is left alone on both sides: adding
            // it back would undo that removal everywhere.
            if previous == nil, !localPresent, remotePresent, removedElsewhere.contains(id) { continue }
            let desired = MDBListWatchlistPolicy.desired(local: localPresent, remote: remotePresent,
                previousLocal: previous?.local, previousRemote: previous?.remote)
            try await validateContext()
            // If MDBList's list is wrong after all, one pass takes only a few
            // titles off Vivid's, and the next pass reads the list again.
            if localPresent && !desired {
                guard localRemovals < 10 else { pendingWatchlistWork = true; continue }
                localRemovals += 1
            }
            if localPresent != desired || remotePresent != desired {
                guard mutations < 32 else { pendingWatchlistWork = true; break }
                mutations += 1
            }
            if remotePresent != desired {
                try await client.setWatchlist(item, present: desired, key: key)
                try await validateContext()
                remoteWrites = true
            }
            if localPresent != desired {
                _ = try await HTTPClient.shared.requestData(method: desired ? "PUT" : "DELETE",
                    path: "/api/v1/watchlist/\(id)", requestIdentity: identity)
                try await validateContext()
                ResponseCache.shared.remove(CacheKey.watchlist)
                ResponseCache.shared.invalidateAllItemMetadata()
                localWrites = true
                writtenLocally.insert(id)
                if desired { addedLocally.insert(id) }
            }
            if !localPresent, !remotePresent, previous?.local == true, previous?.remote == true { goneFromBoth.insert(id) }
            plans.append((id, item, desired))
        }
        // While the rest of a big drop waits, MDBList's list may still turn
        // out wrong. A title also taken off in Vivid keeps its baseline until
        // then, so a list that comes back has it removed rather than restored.
        if pendingWatchlistWork { plans.removeAll { goneFromBoth.contains($0.0) } }
        func rememberCheck() throws {
            state.unmatchedUntil = unmatched
            guard !pendingWatchlistWork, !localWrites, !remoteWrites else { return }
            // A carried-over miss must still be retried at its original deadline.
            let checkedAt = unmatched.values.min()?.addingTimeInterval(-WatchlistCheck.recheckInterval) ?? now
            state.watchlistCheck = try WatchlistCheck(digest: WatchlistCheck.fingerprint(inputs()), checkedAt: checkedAt)
        }
        guard !plans.isEmpty else { try rememberCheck(); try save(); return }
        // Read back writes. Failed or partial responses never advance the baseline.
        syncProgress = MDBListSyncProgress(step: 2, label: String(localized: "Verifying watchlist changes"))
        let confirmedRemote = remoteWrites ? try await client.watchlist(key: key) : remote
        try await validateContext()
        // Hidden titles this pass already found stay found; only titles it
        // added are asked about again, as Silo's listing may hide them too.
        let confirmedLocal = try await SyncWatchlistEntries.complete(
            listed: Set(try await catalog(path: "/api/v1/watchlist").map(\.contentId))
                .union(localIDs.subtracting(writtenLocally)),
            alsoCheck: addedLocally,
            auth: auth, identity: identity, validate: validateContext)
        let confirmedIndex = remoteWrites ? MDBListWatchlistIndex(confirmedRemote) : remoteIndex
        var unconfirmed = false
        for (id, item, desired) in plans {
            guard confirmedLocal.contains(id) == desired,
                  confirmedIndex.hasMatch(for: item) == desired else { unconfirmed = true; continue }
            watchlistEntries[id] = WatchlistEntry(item: item, local: desired, remote: desired)
        }
        // The searches finished whatever became of the writes, so their
        // misses are kept even when the whole check can't be.
        state.unmatchedUntil = unmatched
        if !unconfirmed, confirmedLocal == localIDs { try rememberCheck() }
        try save()
        if unconfirmed { throw MDBListFailure.incomplete }
    }

    private func validate(scope: String, revision: UUID, auth: CapturedOrdinaryRequestAuth) async throws {
        try Task.checkCancellation()
        guard self.scope == scope, self.revision == revision, hasLocalConnection,
              let current = await TokenStore.shared.captureOrdinaryRequestAuth(),
              current.account == auth.account, current.profileId == auth.profileId,
              current.accessToken != nil else { throw CancellationError() }
        try Task.checkCancellation()
        guard self.scope == scope, self.revision == revision else { throw CancellationError() }
    }

    private func save() throws {
        guard let scope = loadedScope, scope == self.scope else { throw CancellationError() }
        UserDefaults.standard.set(try JSONEncoder().encode(state), forKey: Self.checkpointKey(scope))
        UserDefaults.standard.set(try JSONEncoder().encode(watchlistEntries), forKey: Self.watchlistKey(scope))
    }

    static func identifiers(_ item: ItemDetail) -> [MDBListItemID] {
        [("tmdb", item.tmdbId), ("imdb", item.imdbId), ("tvdb", item.tvdbId)].compactMap {
            MDBListItemID(type: item.type, provider: $0.0, value: $0.1)
        }
    }

    /// Nil for anything but a movie or series with an ID MDBList takes.
    private static func watchlistItem(type: String, title: String, tmdb: String?, imdb: String?) -> MDBListWatchlistItem? {
        MDBListWatchlistItem(type: type == "series" ? "show" : type, title: title, tmdb: tmdb, imdb: imdb)
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}
#endif
