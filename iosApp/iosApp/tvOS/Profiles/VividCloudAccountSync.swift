#if os(tvOS) || os(iOS)
import Foundation
import CloudKit
import OSLog

/// Keeps the saved profiles in step with the person's private iCloud
/// records, so a profile added, changed or deleted on one device follows on
/// their others.
@Observable
@MainActor
final class VividCloudAccountSync {
    static let shared = VividCloudAccountSync()

    private static let containerIdentifier = "iCloud.com.blurbery.vivid"
    private static let recordType = "VividAccountVault"
    private static let payloadKey = "payload"
    private static let recordID = CKRecord.ID(recordName: "account-vault-v1")
    /// Saved profiles bound to a Silo household member (see ``VividCloudVaultPartition``).
    private static let profileRecordID = CKRecord.ID(recordName: "account-vault-profiles-v1")
    private static let tombstoneDefaultsKey = "vivid.cloudAccountTombstones.v1"
    private static let serverTombstoneDefaultsKey = "vivid.cloudServerTombstones.v1"
    private static let resurrectionDefaultsKey = "vivid.cloudAccountResurrections.v1"
    /// Tries a save this many times when another device changed the record first.
    private static let saveAttempts = 3
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.vivid.app",
        category: "CloudAccountSync"
    )

    private let container = CKContainer(identifier: containerIdentifier)
    private let defaults = UserDefaults.standard
    private(set) var bootstrapFailed = false
    private(set) var isSynchronizing = false
    /// The profiles removed on any device, as the last sync that worked saw
    /// them, those noted on this one, and the choices' session it began in.
    private var synchronizedRemovals: (removals: [String: Date], own: [String: Date], session: Int)?
    /// This device's removals from syncs that didn't finish. One can have
    /// saved a newer sign-in, and the next would then pass its removal over.
    private var unfinishedRemovals: (own: [String: Date], session: Int)?
    private var needsAnotherSynchronization = false
    private var pendingRouter: AppRouter?
    private var firstLaunchRestore: Task<Void, Never>?

    private var store: TVSavedAccountStore { .shared }
    private var preferences: VividCloudPreferences { .shared }

    private init() {}

    // MARK: Local deletion and sign-in records

    /// Whether someone has ever removed a profile or a server on this device.
    var hasRemovedProfiles: Bool {
        defaults.object(forKey: Self.tombstoneDefaultsKey) != nil || defaults.object(forKey: Self.serverTombstoneDefaultsKey) != nil
    }

    func noteDeletion(of account: TVSavedAccount) throws {
        let deletedAt = try preferences.removeAccountPreferences(account)
        let identity = VividCloudAccountIdentity.key(for: account)
        var tombstones = loadTombstones()
        tombstones[identity] = VividCloudAccountTombstone(deletedAt: deletedAt)
        save(tombstones, key: Self.tombstoneDefaultsKey)

        var resurrections = loadResurrections()
        resurrections.removeValue(forKey: identity)
        save(resurrections, key: Self.resurrectionDefaultsKey)
    }

    func noteServerDeletion(_ serverID: String) {
        var deletions = loadServerTombstones()
        deletions[serverID] = VividCloudAccountTombstone(deletedAt: Date())
        save(deletions, key: Self.serverTombstoneDefaultsKey)
    }

    /// A sync reads deletions before it applies them. If this device signed in
    /// to the account after the deletion, even while the sync was running,
    /// the account is kept; the next sync retires the deletion.
    func signedInAfterDeletion(_ identity: String, in vault: VividCloudAccountVault) -> Bool {
        guard let deletedAt = vault.tombstones[identity]?.deletedAt,
              let signedInAt = loadResurrections()[identity] else { return false }
        return !VividCloudDeletionPolicy.tombstoneWins(deletedAt: deletedAt, explicitAuthenticationAt: signedInAt)
    }

    func pendingProfileDeletions() -> [String: VividCloudAccountTombstone] {
        let signIns = loadResurrections()
        return loadTombstones().filter { identity, deletion in
            VividCloudDeletionPolicy.tombstoneWins(
                deletedAt: deletion.deletedAt, explicitAuthenticationAt: signIns[identity])
        }
    }

    /// Keep sign-ins omitted from the upload or changed while it ran.
    static func resurrections(_ current: [String: Date], afterUploading synced: [String: Date]) -> [String: Date] {
        current.filter { identity, date in synced[identity] != date }
    }

    /// Only a record that was saved or already up to date acknowledges a
    /// sign-in. The household record can be unavailable for this whole sync.
    static func uploadedResurrections(_ started: [String: Date], in vault: VividCloudAccountVault,
                                      householdAvailable: Bool) -> [String: Date] {
        started.filter { identity, date in
            guard let envelope = vault.accounts[identity],
                  householdAvailable || envelope.account.siloProfileID == nil,
                  let saved = envelope.authenticatedAt else { return false }
            return saved >= date
        }
    }

    /// Only an explicit credential entry may revive an account identity that
    /// was previously deleted. Routine capture and stale-device uploads never
    /// create this marker.
    func noteExplicitAuthentication(_ account: TVSavedAccount) {
        noteExplicitAuthentication(serverID: account.serverID, userID: account.userID, siloProfileID: account.siloProfileID)
    }

    func noteExplicitAuthentication(serverID: String, userID: String, siloProfileID: String? = nil) {
        var resurrections = loadResurrections()
        resurrections[VividCloudAccountIdentity.key(serverID: serverID, userID: userID, siloProfileID: siloProfileID)] = Date()
        save(resurrections, key: Self.resurrectionDefaultsKey)
    }

    // MARK: Synchronising

    /// Runs a sync, or asks the running one to go round again and waits for
    /// it. The newest router given is the one the sync routes with.
    func synchronize(router: AppRouter? = nil) async {
        if let router {
            pendingRouter = router
        }
        guard !isSynchronizing else {
            needsAnotherSynchronization = true
            while isSynchronizing, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
            }
            return
        }

        isSynchronizing = true
        var routingContext = router
        repeat {
            needsAnotherSynchronization = false
            if let pendingRouter {
                routingContext = pendingRouter
                self.pendingRouter = nil
            }
            await synchronizeOnce(router: routingContext)
        } while needsAnotherSynchronization
        isSynchronizing = false
        // In a record of its own, and nothing here waits for it.
        if let (removals, own, session) = synchronizedRemovals {
            synchronizedRemovals = nil
            // Live's playlists too, which nothing waits for either.
            LivePlaylistCloudSync.shared.accountsSynchronized(removals: removals, own: own, isCurrent: session == ChoicesCloudSync.shared.session)
            ChoicesCloudSync.shared.accountsSynchronized(removals: removals, own: own, session: session)
        }
    }

    /// A new install's first launch waits for iCloud to restore saved
    /// profiles, but for no longer than `limit`: a slow or blocked iCloud
    /// must not keep the startup splash up. Returns false when the wait ran
    /// out. The sync carries on and still imports saved profiles, but holds
    /// back choosing one and restoring its session (see
    /// ``TVSavedAccountStore/holdsCloudRestore``), so it can't rebuild the
    /// setup screen the person is already using.
    func synchronizeForFirstLaunch(router: AppRouter, limit: Duration) async -> Bool {
        // Launch is still on the splash, so a hold left by an attempt that
        // never reached setup doesn't apply to this one.
        store.holdsCloudRestore = false
        if firstLaunchRestore == nil {
            // Unstructured, so it keeps going once launch stops waiting. A
            // retried launch waits on the same sync rather than starting one.
            firstLaunchRestore = Task {
                await self.synchronize(router: router)
                self.firstLaunchRestore = nil
            }
        }
        let deadline = ContinuousClock.now.advanced(by: limit)
        while firstLaunchRestore != nil, !Task.isCancelled {
            // A session restore under way is local and quick. Let it finish
            // so launch routes with it, rather than showing setup over it.
            if ContinuousClock.now >= deadline, !store.isRestoringCloudSession {
                store.holdsCloudRestore = true
                Self.logger.notice("Private iCloud account restore is slow; continuing to setup.")
                return false
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return firstLaunchRestore == nil
    }

    private func synchronizeOnce(router: AppRouter?) async {
        // A Silo profile choice owns the live session; the commit syncs after it.
        guard store.pendingProfileChoice == nil else { return }
        // The saved profiles look empty, and an import would save over them.
        guard FreshInstallLocalData.settingsAreReadable else { return }
        let choicesSession = ChoicesCloudSync.shared.session
        do {
            bootstrapFailed = false
            let status = try await container.accountStatus()
            guard status == .available else {
                bootstrapFailed = status != .noAccount
                return
            }
            let baseline = try preferences.capture(accounts: store.accounts)
            // A media server outage must not block account restoration.
            try? await preferences.captureSharedSettings()
            var activeWasDeleted = false
            var activeSessionWasInvalidated = false
            // Sign-ins recorded before this sync started. Any recorded while it
            // runs stay local for the next sync.
            let initialSignIns = loadResurrections()
            var savedSignIns: [String: Date]?
            // The profiles removed on any device, for what else follows them.
            var removals: [String: Date] = [:]
            var own = unfinishedRemovals.flatMap { $0.session == choicesSession ? $0.own : nil } ?? [:]

            for _ in 0..<Self.saveAttempts {
                let (record, existingPayload) = try await fetchRecord()
                // Without a readable household record, sync carries on but never
                // writes that record, so other devices' saved profiles survive.
                let profileState = await fetchProfileRecord()
                var vault = VividCloudVaultPartition.combined(
                    main: try decodeVault(existingPayload),
                    profiles: profileState?.vault ?? VividCloudAccountVault()
                )
                let known = vault.tombstones
                own.merge(Self.ownRemovals(loadTombstones(), in: vault).mapValues(\.deletedAt), uniquingKeysWith: max)
                unfinishedRemovals = (own, choicesSession)
                let captured = try preferences.capture(accounts: store.accounts, baseline: baseline)
                let profileResets = vault.tombstones.merging(loadTombstones()) {
                    $0.deletedAt > $1.deletedAt ? $0 : $1
                }
                let scopes = store.accounts + vault.accounts.values.map(\.account)
                let resurrections = vault.accounts.compactMapValues(\.authenticatedAt)
                    .merging(loadResurrections(), uniquingKeysWith: max)
                // Without the household record, a member's later sign-in there
                // can't be seen, so an old deletion here proves nothing.
                let unreadable = profileState == nil
                    ? Set(store.accounts.filter { $0.siloProfileID != nil }.map { VividCloudAccountIdentity.key(for: $0) }) : []
                // Another device's deletion of such a member can't be judged
                // either. Its settings would be cleared for good, so the whole
                // sync waits until the record can be read.
                guard unreadable.isDisjoint(with: vault.tombstones.keys) else { bootstrapFailed = true; return }
                Self.mergeDeletions(into: &vault, resurrections: resurrections, local: store.cloudSnapshot(),
                                    profiles: loadTombstones(), servers: loadServerTombstones(), unreadable: unreadable)
                removals = vault.tombstones.merging(known) { $0.deletedAt > $1.deletedAt ? $0 : $1 }
                    .mapValues(\.deletedAt)
                vault.preferences = try VividHomeScope.applyingResets(
                    to: vault.preferences ?? [:], local: captured.entries, accounts: scopes,
                    profiles: profileResets, servers: vault.serverTombstones ?? [:], writer: preferences.writer
                )
                var homeDeletions = vault.removeDeletedAccounts(writer: preferences.writer)
                // The cards stay in the store until applyCloudVault. Only a
                // surviving card should keep shared local settings alive.
                let deleting = Set(store.accounts.map { VividCloudAccountIdentity.key(for: $0) }.filter {
                    vault.tombstones[$0] != nil && !signedInAfterDeletion($0, in: vault)
                })
                for account in store.accounts {
                    let identity = VividCloudAccountIdentity.key(for: account)
                    guard deleting.contains(identity) else { continue }
                    try preferences.removeAccountPreferences(
                        account, deletedAt: vault.tombstones[identity]?.deletedAt, deleting: deleting)
                    homeDeletions[identity, default: [:]].merge(preferences.homeDeletions(for: account)) { _, local in local }
                }

                guard store.pendingProfileChoice == nil else { return }
                let applyResult = await store.applyCloudVault(vault)
                activeWasDeleted = activeWasDeleted || applyResult.activeAccountDeleted
                activeSessionWasInvalidated = activeSessionWasInvalidated || applyResult.activeSessionInvalidated

                Self.mergeLocalProfiles(store.uploadableCloudSnapshot(), into: &vault, resurrections: resurrections)
                var deletedLayouts: [String: VividCloudPreference] = [:]
                for (identity, layouts) in homeDeletions where !signedInAfterDeletion(identity, in: vault) {
                    deletedLayouts.merge(layouts) { current, _ in current }
                }
                let previous = vault.preferences ?? [:]
                let signIns = loadResurrections()
                let deletedAccounts = vault.tombstones.filter { identity, deletion in
                    VividCloudDeletionPolicy.tombstoneWins(
                        deletedAt: deletion.deletedAt, explicitAuthenticationAt: signIns[identity])
                }.keys
                let reconciled = try preferences.reconcile(
                    previous, accounts: store.accounts, captured: captured,
                    deletedLayouts: deletedLayouts, deletedAccounts: Set(deletedAccounts), localSignIns: signIns
                )
                vault.preferences = try VividCloudPreferencePolicy.homeUpload(reconciled, previous: previous)
                applyOrder(from: vault.preferences)
                if try await upload(vault, record: record, existingPayload: existingPayload, profileState: profileState) {
                    savedSignIns = Self.uploadedResurrections(initialSignIns, in: vault,
                                                             householdAvailable: profileState != nil)
                    break
                }
            }

            guard let savedSignIns else { bootstrapFailed = true; return }
            preferences.startObserving()
            retireUploadedRecords(syncedResurrections: savedSignIns)
            // Another pass can follow, and see a removal this one retired.
            if let earlier = synchronizedRemovals, earlier.session == choicesSession {
                removals.merge(earlier.removals, uniquingKeysWith: max)
                own.merge(earlier.own, uniquingKeysWith: max)
            }
            synchronizedRemovals = (removals, own, choicesSession)
            unfinishedRemovals = nil
            // A profile choice that began during this sync keeps the live session.
            guard store.pendingProfileChoice == nil else { return }
            let restored = await store.restoreActiveCloudSessionIfNeeded()
            if restored { try? await preferences.applySharedSettings() }
            route(router, restored: restored, lostActiveSession: activeWasDeleted || activeSessionWasInvalidated)
        } catch {
            bootstrapFailed = true
            Self.logger.notice("Private iCloud account sync is temporarily unavailable.")
        }
    }

    /// The removals noted on this device that count for the choices in this
    /// iCloud account, read before they're merged into it: also one that a
    /// new sign-in here is about to retire, which the vault then forgets. One
    /// this account's own devices had already signed in after says nothing
    /// about it: it can have been made in another iCloud account.
    static func ownRemovals(_ local: [String: VividCloudAccountTombstone],
                            in vault: VividCloudAccountVault) -> [String: VividCloudAccountTombstone] {
        local.filter { identity, removal in
            guard let signedInAt = vault.accounts[identity]?.authenticatedAt else { return true }
            return VividCloudDeletionPolicy.tombstoneWins(deletedAt: removal.deletedAt, explicitAuthenticationAt: signedInAt)
        }
    }

    /// Adds this device's server deletions and profile deletions to the
    /// vault and retires deletions that a later sign-in beat. No deletion is
    /// added for `unreadable`, the household members saved here while their
    /// record can't be read: theirs waits for a sync that can read it.
    static func mergeDeletions(into vault: inout VividCloudAccountVault, resurrections: [String: Date],
                               local: [String: VividCloudAccountEnvelope],
                               profiles: [String: VividCloudAccountTombstone],
                               servers: [String: VividCloudAccountTombstone], unreadable: Set<String>) {
        for (serverID, deletion) in servers {
            if vault.serverTombstones?[serverID].map({ $0.deletedAt >= deletion.deletedAt }) == true { continue }
            if vault.serverTombstones == nil { vault.serverTombstones = [:] }
            vault.serverTombstones?[serverID] = deletion
        }
        vault.applyServerDeletions(local: local.filter { !unreadable.contains($0.key) }, authentications: resurrections)

        for (identity, signedInAt) in resurrections {
            if let tombstone = vault.tombstones[identity],
               !VividCloudDeletionPolicy.tombstoneWins(deletedAt: tombstone.deletedAt, explicitAuthenticationAt: signedInAt) {
                vault.tombstones.removeValue(forKey: identity)
            }
        }
        for (identity, tombstone) in profiles where !unreadable.contains(identity) {
            guard VividCloudDeletionPolicy.tombstoneWins(deletedAt: tombstone.deletedAt,
                                                        explicitAuthenticationAt: resurrections[identity]) else { continue }
            if let existing = vault.tombstones[identity], existing.deletedAt >= tombstone.deletedAt { continue }
            vault.tombstones[identity] = tombstone
        }
    }

    /// Puts this device's profiles into the vault where they are newer or
    /// carry a newer sign-in than iCloud's copy.
    static func mergeLocalProfiles(_ local: [String: VividCloudAccountEnvelope], into vault: inout VividCloudAccountVault,
                                   resurrections: [String: Date]) {
        for (identity, var envelope) in local where vault.tombstones[identity] == nil {
            let existing = vault.accounts[identity]
            envelope.authenticatedAt = [existing?.authenticatedAt, resurrections[identity]].compactMap { $0 }.max()
            if let existing, existing.updatedAt >= envelope.updatedAt,
               existing.authenticatedAt == envelope.authenticatedAt {
                // iCloud's copy is current, unless this device has a newer
                // PIN, server name or list of the server's addresses (for
                // example after an older build synced the profile without
                // one). Then only those go up.
                let hasNewerAddresses = Self.hasNewerAddresses(envelope.server, than: existing.server)
                let hasNewerPIN = !VividCloudFieldChange.takesCloudValue(
                    cloud: existing.pinChange, local: envelope.pinChange, cloudProfileIsNewer: true)
                let hasNewerName = !VividCloudFieldChange.takesCloudValue(
                    cloud: existing.serverNameChange, local: envelope.serverNameChange, cloudProfileIsNewer: true)
                guard hasNewerAddresses || hasNewerPIN || hasNewerName else { continue }
                var updated = existing
                if hasNewerAddresses { updated.server = ServerEntry.merging(envelope.server, over: existing.server) }
                if hasNewerPIN { updated.takePIN(from: envelope) }
                if hasNewerName { updated.takeServerName(from: envelope) }
                // Just newer than the copy it changes, so a device holding
                // that copy takes it, but one with a newer change of its own,
                // such as a sign-out, keeps that. An address list still counts
                // as changed now.
                let next = existing.updatedAt.addingTimeInterval(0.001)
                updated.updatedAt = hasNewerAddresses ? max(Date(), next) : next
                vault.accounts[identity] = updated
                continue
            }
            if let existing {
                // A newer profile doesn't carry an older address list, PIN or
                // server name over a newer one.
                envelope.server = ServerEntry.merging(envelope.server, over: existing.server)
                if VividCloudFieldChange.takesCloudValue(
                    cloud: existing.pinChange, local: envelope.pinChange, cloudProfileIsNewer: false) {
                    envelope.takePIN(from: existing)
                } else {
                    envelope.pinChange = envelope.pinChange?.replacing(existing.pinChange ?? .inherited(existing.updatedAt))
                }
                if VividCloudFieldChange.takesCloudValue(
                    cloud: existing.serverNameChange, local: envelope.serverNameChange, cloudProfileIsNewer: false) {
                    envelope.takeServerName(from: existing)
                } else {
                    envelope.serverNameChange = envelope.serverNameChange?
                        .replacing(existing.serverNameChange ?? .inherited(existing.updatedAt))
                }
            }
            vault.accounts[identity] = envelope
        }
    }

    /// True when `local` has an address list iCloud's copy lacks or that
    /// changed more recently, for example after an older build synced the
    /// profile without it.
    nonisolated static func hasNewerAddresses(_ local: ServerEntry, than remote: ServerEntry) -> Bool {
        guard local.alternateURLs != nil else { return false }
        guard remote.alternateURLs != nil else { return true }
        return (local.addressesUpdatedAt ?? .distantPast) > (remote.addressesUpdatedAt ?? .distantPast)
    }

    private func applyOrder(from preferences: [String: VividCloudPreference]?) {
        func order(_ key: String) -> [String]? {
            preferences?[key]?.value.flatMap { try? JSONDecoder().decode([String].self, from: $0) }
        }
        let legacy = order(VividCloudAccountOrder.legacyKey)
        let full = order(VividCloudAccountOrder.fullKey)
        if legacy != nil || full != nil {
            store.applyCloudOrder(legacy: legacy, full: full)
        }
    }

    /// Saves whichever records changed. Returns false when another device
    /// saved a record first, so the sync should start again from a fresh read.
    private func upload(_ vault: VividCloudAccountVault, record: CKRecord, existingPayload: Data?,
                        profileState: (record: CKRecord, payload: Data?, vault: VividCloudAccountVault)?) async throws -> Bool {
        let parts = VividCloudVaultPartition.split(vault)
        let payload = try Self.encoder.encode(parts.main)
        let profilePayload = try Self.encoder.encode(parts.profiles)
        let savesMain = payload != existingPayload
        // The household record is created only once a member is saved.
        let savesProfiles = profileState.map {
            profilePayload != $0.payload && ($0.payload != nil || !parts.profiles.accounts.isEmpty)
        } ?? false
        guard savesMain || savesProfiles else { return true }
        do {
            if savesMain {
                record.encryptedValues[Self.payloadKey] = payload as NSData
                _ = try await container.privateCloudDatabase.save(record)
            }
            if savesProfiles, let profileRecord = profileState?.record {
                profileRecord.encryptedValues[Self.payloadKey] = profilePayload as NSData
                _ = try await container.privateCloudDatabase.save(profileRecord)
            }
            return true
        } catch let error as CKError where error.code == .serverRecordChanged {
            return false
        }
    }

    /// After a successful upload, keeps only the local deletions no sign-in
    /// has since replaced, and sign-ins still waiting to be uploaded.
    private func retireUploadedRecords(syncedResurrections: [String: Date]) {
        var retainedTombstones = loadTombstones()
        let originalCount = retainedTombstones.count
        let signIns = loadResurrections()
        for identity in signIns.keys {
            retainedTombstones.removeValue(forKey: identity)
        }
        if retainedTombstones.count != originalCount {
            save(retainedTombstones, key: Self.tombstoneDefaultsKey)
        }
        let pendingResurrections = Self.resurrections(signIns, afterUploading: syncedResurrections)
        guard pendingResurrections != signIns else { return }
        if pendingResurrections.isEmpty {
            defaults.removeObject(forKey: Self.resurrectionDefaultsKey)
        } else {
            save(pendingResurrections, key: Self.resurrectionDefaultsKey)
        }
    }

    /// Moves the app on after a sync that lost or restored the active session.
    private func route(_ router: AppRouter?, restored: Bool, lostActiveSession: Bool) {
        if lostActiveSession {
            if restored {
                showSignedIn(router)
            } else if store.accounts.isEmpty {
                router?.resetToServerSetup()
            } else {
                store.showsSelector = true
                router?.resetToLogin()
            }
        } else if restored, let router,
                  router.authState == .needsLogin || router.authState == .needsServerSetup {
            showSignedIn(router)
        }
    }

    private func showSignedIn(_ router: AppRouter?) {
        if AuthService.shared.hasProfile { router?.resetToHome() } else { router?.showProfileSelection() }
    }

    // MARK: Records

    private func fetchRecord() async throws -> (CKRecord, Data?) {
        do {
            let record = try await container.privateCloudDatabase.record(for: Self.recordID)
            guard let payload = Self.payloadData(from: record) else { throw ServerRegistryError.persistenceFailed }
            return (record, payload)
        } catch let error as CKError where error.code == .unknownItem {
            return (CKRecord(recordType: Self.recordType, recordID: Self.recordID), nil)
        }
    }

    /// The household record, or nil when it can't be read or decoded. A
    /// record that doesn't exist yet reads as empty.
    private func fetchProfileRecord() async -> (record: CKRecord, payload: Data?, vault: VividCloudAccountVault)? {
        do {
            let record = try await container.privateCloudDatabase.record(for: Self.profileRecordID)
            guard let payload = Self.payloadData(from: record),
                  let vault = try? decodeVault(payload) else { return nil }
            return (record, payload, vault)
        } catch let error as CKError where error.code == .unknownItem {
            return (CKRecord(recordType: Self.recordType, recordID: Self.profileRecordID), nil, VividCloudAccountVault())
        } catch {
            return nil
        }
    }

    private func decodeVault(_ data: Data?) throws -> VividCloudAccountVault {
        guard let data else { return VividCloudAccountVault() }
        let vault = try Self.decoder.decode(VividCloudAccountVault.self, from: data)
        guard vault.schemaVersion == 1 else { throw ServerRegistryError.persistenceFailed }
        return vault
    }

    private static func payloadData(from record: CKRecord) -> Data? {
        if let data = record.encryptedValues[payloadKey] as? Data { return data }
        if let data = record.encryptedValues[payloadKey] as? NSData { return data as Data }
        return nil
    }

    // MARK: Local storage

    private func loadTombstones() -> [String: VividCloudAccountTombstone] {
        load([String: VividCloudAccountTombstone].self, key: Self.tombstoneDefaultsKey) ?? [:]
    }

    private func loadServerTombstones() -> [String: VividCloudAccountTombstone] {
        load([String: VividCloudAccountTombstone].self, key: Self.serverTombstoneDefaultsKey) ?? [:]
    }

    private func loadResurrections() -> [String: Date] {
        load([String: Date].self, key: Self.resurrectionDefaultsKey) ?? [:]
    }

    private func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? Self.decoder.decode(type, from: data)
    }

    private func save<T: Encodable>(_ value: T, key: String) {
        guard let data = try? Self.encoder.encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }()
}
#endif
