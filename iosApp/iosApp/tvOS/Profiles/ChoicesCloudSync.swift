#if os(iOS) || os(tvOS)
import CloudKit
import Foundation
import OSLog

/// Keeps what a profile's series are remembered with, and Hide Episode
/// Spoilers with its options, in step between the person's devices.
///
/// They have an iCloud record to themselves. The saved profiles and their
/// sign-ins are in another, and nothing here reads or writes it, waits for it
/// or makes it wait. Versions before this one never look at this record. It's
/// first read once the saved profiles have synced. A profile removed on another
/// device after that goes from here, with its choices, when they next sync.
///
/// Whatever fails, the choices stay as they are here and go up at the next
/// chance.
@MainActor
final class ChoicesCloudSync {
    static let shared = ChoicesCloudSync()

    /// Where the record is kept. Tests keep it in memory.
    struct Cloud: Sendable {
        /// Names the iCloud account in use, for nothing but telling it from
        /// another.
        var user: @MainActor @Sendable () async throws -> String
        /// The record's payload, nil when there is no record yet, and what
        /// `save` needs to write over that copy and no later one.
        var read: @MainActor @Sendable () async throws -> (payload: Data?, copy: CKRecord)
        /// False when another device has saved since that copy was read.
        var save: @MainActor @Sendable (Data, CKRecord) async throws -> Bool

        static let recordID = CKRecord.ID(recordName: SyncedChoicesRecord.recordName)
        /// The saved profiles' record type, so production needs no new one.
        static let recordType = "VividAccountVault"
        private static let payloadKey = "payload"

        static let live = Cloud(
            user: { try await container.userRecordID().recordName },
            read: {
                do {
                    let record = try await database.record(for: recordID)
                    let value = record.encryptedValues[payloadKey]
                    guard let payload = value as? Data ?? (value as? NSData).map({ $0 as Data }) else { throw Unreadable() }
                    return (payload, record)
                } catch let error as CKError where error.code == .unknownItem {
                    return (nil, CKRecord(recordType: recordType, recordID: recordID))
                }
            },
            save: { payload, record in
                record.encryptedValues[payloadKey] = payload as NSData
                do {
                    _ = try await database.save(record)
                    return true
                } catch let error as CKError where error.code == .serverRecordChanged {
                    return false
                }
            }
        )

        private static var container: CKContainer { CKContainer(identifier: "iCloud.com.blurbery.vivid") }
        private static var database: CKDatabase { container.privateCloudDatabase }
    }

    /// There, but not ours to write over.
    struct Unreadable: Error {}

    private static let knownKey = "vivid.syncedChoices.spoilers.v1"
    private static let removalsKey = "vivid.syncedChoices.removals.v1"
    private static let userKey = "vivid.syncedChoices.user.v1"
    /// Where removals wait while iCloud hasn't said whose account it is.
    private static let unplaced = ""
    private static let saveAttempts = 3
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.vivid.app", category: "ChoicesCloudSync")

    private let cloud: Cloud
    private let defaults: UserDefaults
    private let series: SeriesTrackPreferences
    private let accounts: @MainActor () -> [TVSavedAccount]
    /// A profile is being signed in to, switched or removed, here or by a sync
    /// of the saved profiles.
    private let isBusy: @MainActor () -> Bool
    private let playerScope: @MainActor (TVSavedAccount) -> String?
    private let activeScope: @MainActor () -> String?
    private let playerSettings: @MainActor () -> PlayerSettings
    private let settle: Duration
    private let spacing: Duration

    /// The spoiler options each profile's devices last agreed on, by their
    /// name in the record.
    private var known: [String: SyncedChoices]
    /// Set once the saved profiles have synced since launch.
    private(set) var accountsAreCurrent = false
    /// Steps when the iCloud account changes. What was read or synced before
    /// says nothing about the new one.
    private(set) var session = 0
    private var user: String?
    /// Profiles removed that the record hasn't heard of yet, by iCloud
    /// account. The saved profiles forget a removal once someone signs in
    /// again, so these are on disk until a sync has used them.
    private var pendingRemovals: [String: [String: Date]]
    /// Those the last sync of the saved profiles gave, used or not.
    private var removals: [String: Date] = [:]
    /// Those the record already has.
    private var usedRemovals: [String: Date] = [:]
    /// The saved profiles at the last sync of those.
    private var identities: Set<String> = []
    private var lastRead: ContinuousClock.Instant?
    private var pending: Task<Void, Never>?
    private(set) var running: Task<Void, Never>?
    private var runsAgain = false
    /// Partitions that took a choice from another device while nobody was
    /// signed in to them. The settings in memory can be theirs from before.
    private var changedWhileAway: Set<String> = []

    init(cloud: Cloud = .live, defaults: UserDefaults = .standard, series: SeriesTrackPreferences = .shared,
         accounts: @escaping @MainActor () -> [TVSavedAccount] = { TVSavedAccountStore.shared.accounts },
         isBusy: @escaping @MainActor () -> Bool = {
             TVSavedAccountStore.shared.busy || VividCloudAccountSync.shared.isSynchronizing
         },
         playerScope: @escaping @MainActor (TVSavedAccount) -> String? = ChoicesCloudSync.savedScope(for:),
         activeScope: @escaping @MainActor () -> String? = { PlayerSettings.currentScopeIdentifier },
         playerSettings: @escaping @MainActor () -> PlayerSettings = { .shared },
         settle: Duration = .seconds(2), spacing: Duration = .seconds(15)) {
        self.cloud = cloud
        self.defaults = defaults
        self.series = series
        self.accounts = accounts
        self.isBusy = isBusy
        self.playerScope = playerScope
        self.activeScope = activeScope
        self.playerSettings = playerSettings
        self.settle = settle
        self.spacing = spacing
        known = defaults.data(forKey: Self.knownKey)
            .flatMap { try? JSONDecoder().decode([String: SyncedChoices].self, from: $0) } ?? [:]
        pendingRemovals = defaults.data(forKey: Self.removalsKey)
            .flatMap { try? JSONDecoder().decode([String: [String: Date]].self, from: $0) } ?? [:]
    }

    // MARK: When

    /// From launch, so that a choice made before the first sync has its date.
    func start() {
        guard FreshInstallLocalData.settingsAreReadable else { return }
        for partition in partitions() { EpisodeSpoilerChoices.noteEdits(scopeID: partition.scope, defaults: defaults) }
        EpisodeSpoilerChoices.watch { [weak self] in self?.choicesChanged() }
        NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.cloudAccountChanged() }
        }
    }

    /// Waits for the saved profiles to sync with the new account.
    func cloudAccountChanged() {
        session += 1
        accountsAreCurrent = false
        user = nil
        removals = [:]
        usedRemovals = [:]
        lastRead = nil
        // Nobody can say any more which account these came from.
        var pending = pendingRemovals
        pending[Self.unplaced] = nil
        save(pending)
    }

    /// The saved profiles have just synced. `removals` are those removed on
    /// any of the person's devices, and when. `own` are those noted on this
    /// device, which can be from another iCloud account, so they wait until
    /// iCloud has said whose this is. Who's watching does this every ten
    /// seconds, so a read soon after the last is left out unless a profile has
    /// come or gone. `session` is this one's from as that sync began.
    func accountsSynchronized(removals: [String: Date], own: [String: Date], session: Int) {
        guard session == self.session else { return }
        accountsAreCurrent = true
        let identities = Set(accounts().map { VividCloudAccountIdentity.key(for: $0) })
        // Those of a sync that hasn't been used yet are still owed.
        let unused = self.removals.filter { usedRemovals[$0.key] != $0.value }
        self.removals = removals.merging(unused, uniquingKeysWith: max)
        let isNews = self.removals.merging(own, uniquingKeysWith: max).contains { usedRemovals[$0.key] != $0.value }
            || identities != self.identities
        self.identities = identities
        keepUnusedRemovals(own: own)
        if !isNews, let lastRead, ContinuousClock.now < lastRead + spacing { return }
        synchronize()
    }

    private func keepUnusedRemovals(own: [String: Date] = [:]) {
        let user = user ?? Self.unplaced
        var pending = pendingRemovals
        pending[user, default: [:]].merge(removals.merging(own, uniquingKeysWith: max), uniquingKeysWith: max)
        pending[user] = pending[user]?.filter { usedRemovals[$0.key] != $0.value }
        if pending[user]?.isEmpty == true { pending[user] = nil }
        save(pending)
    }

    private func save(_ pending: [String: [String: Date]]) {
        guard pending != pendingRemovals else { return }
        pendingRemovals = pending
        if let data = try? JSONEncoder().encode(pending) { defaults.set(data, forKey: Self.removalsKey) }
    }

    /// Someone changed a choice here. Several at once go up together.
    func choicesChanged() {
        pending?.cancel()
        pending = Task { [weak self, settle] in
            do { try await Task.sleep(for: settle) } catch { return }
            self?.synchronize()
        }
    }

    /// Signing back in to the same profile doesn't read its settings again.
    func viewerChanged() {
        // A profile added since launch, whose first change needs its date.
        if let scope = activeScope() { EpisodeSpoilerChoices.noteEdits(scopeID: scope, defaults: defaults) }
        guard !changedWhileAway.isEmpty, let scope = activeScope(), changedWhileAway.remove(scope) != nil else { return }
        EpisodeSpoilerChoices.show(scopeID: scope, defaults: defaults, in: playerSettings())
    }

    private func synchronize() {
        guard accountsAreCurrent, FreshInstallLocalData.settingsAreReadable else { return }
        guard running == nil else { runsAgain = true; return }
        running = Task {
            repeat {
                runsAgain = false
                do { try await synchronizeOnce() } catch {
                    Self.logger.notice("Private iCloud choices sync is temporarily unavailable.")
                }
            } while runsAgain
            running = nil
        }
    }

    private func synchronizeOnce() async throws {
        // Asked again on each pass: the account can change between two.
        guard accountsAreCurrent else { return }
        let session = session
        if user == nil {
            let user = try await cloud.user()
            guard session == self.session else { return }
            self.user = user
            // Those from before it was known are this account's, unless
            // another one was in use the last time.
            var pending = pendingRemovals
            let waiting = pending.removeValue(forKey: Self.unplaced) ?? [:]
            if [nil, user].contains(defaults.string(forKey: Self.userKey)) {
                pending[user, default: [:]].merge(waiting, uniquingKeysWith: max)
            }
            defaults.set(user, forKey: Self.userKey)
            save(pending)
            keepUnusedRemovals()
        }
        for _ in 0..<Self.saveAttempts {
            lastRead = .now
            let (payload, copy) = try await cloud.read()
            // Its choices may be half gone, and could be put back. The sync
            // that follows starts this again.
            guard !isBusy(), session == self.session else { lastRead = nil; return }
            let before = try payload.map { try JSONDecoder().decode(SyncedChoicesRecord.self, from: $0) } ?? SyncedChoicesRecord()
            let applied = removals.merging(user.flatMap { pendingRemovals[$0] } ?? [:], uniquingKeysWith: max)
            let after = exchange(before, removals: applied)
            func noteUsed() {
                usedRemovals.merge(applied) { _, new in new }
                keepUnusedRemovals()
            }
            guard after != before else { return noteUsed() }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(after)
            guard data.count <= SyncedChoicesRecord.sizeLimit else {
                Self.logger.notice("The choices are too large to sync, so they stay on this device.")
                return
            }
            if try await cloud.save(data, copy) {
                if session == self.session { noteUsed() }
                return
            }
            guard session == self.session else { return }
        }
    }

    // MARK: What

    /// Gives this device what its profiles' other devices chose, and returns
    /// the record with what was chosen here. Nothing waits in between, so a
    /// choice made during the read is part of it.
    private func exchange(_ record: SyncedChoicesRecord, removals: [String: Date]) -> SyncedChoicesRecord {
        var record = record
        let partitions = partitions()
        for partition in partitions { record.note(owners: partition.owners, of: partition.name) }
        record.apply(removals)
        for account in accounts() {
            let name = SyncedChoicesRecord.seriesName(VividCloudAccountIdentity.key(for: account))
            if let shared = record.choices(name) { series.merge(shared, profile: account.id) }
            if let all = series.syncedChoices(for: account.id) { record.merge(all, into: name) }
        }
        var agreed: [String: SyncedChoices] = [:]
        for partition in partitions where record.isReadable(partition.name) {
            var local = EpisodeSpoilerChoices.changes(since: known[partition.name], scopeID: partition.scope, defaults: defaults)
                ?? known[partition.name] ?? SyncedChoices()
            // Whose they are goes with them, for when one of those is removed.
            if !local.groups.isEmpty || record.choices(partition.name)?.groups.isEmpty == false {
                local.owners.formUnion(partition.owners)
            }
            record.applyKeptRemovals(to: partition.name, owners: partition.owners)
            agreed[partition.name] = record.merge(local, into: partition.name)
        }
        // On disk before this device's own marks go, so none is lost between.
        let kept = known.filter { name, _ in partitions.contains { $0.name == name } }.merging(agreed) { _, new in new }
        if kept != known {
            known = kept
            if let data = try? JSONEncoder().encode(known) { defaults.set(data, forKey: Self.knownKey) }
        }
        for partition in partitions {
            guard let choices = agreed[partition.name] else { continue }
            let isActive = partition.scope == activeScope()
            let changed = EpisodeSpoilerChoices.install(choices, scopeID: partition.scope, defaults: defaults,
                                                        settings: isActive ? playerSettings() : nil)
            if changed, !isActive { changedWhileAway.insert(partition.scope) }
            EpisodeSpoilerChoices.noteSent(scopeID: partition.scope, defaults: defaults)
        }
        return record
    }

    /// Where the player settings keep a saved profile's options. They go by
    /// the server's main address, so there's none once the server is removed.
    static func savedScope(for account: TVSavedAccount) -> String? {
        guard let profile = account.profile?.id, let server = ServerRegistry.shared.entry(with: account.serverID) else { return nil }
        return PlayerSettings.scopeIdentifier(serverURL: server.url, profileID: profile, deviceID: AppleDeviceIdentity.current.id)
    }

    /// The saved profiles' spoiler options: their name in the record, their
    /// partition of the player settings, and the saved profiles sharing them.
    private func partitions() -> [(name: String, scope: String, owners: Set<String>)] {
        var names: [String: String] = [:]
        var owners: [String: Set<String>] = [:]
        for account in accounts() {
            guard let profile = account.profile?.id, let scope = playerScope(account) else { continue }
            let name = SyncedChoicesRecord.spoilersName(server: account.serverID, profile: profile)
            names[scope] = min(names[scope] ?? name, name)
            owners[scope, default: []].insert(VividCloudAccountIdentity.key(for: account))
        }
        return names.map { (name: $0.value, scope: $0.key, owners: owners[$0.key] ?? []) }
    }
}
#endif
