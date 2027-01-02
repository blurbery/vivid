#if os(iOS) || os(tvOS)
import CloudKit
import Foundation
import OSLog
import UIKit

/// Keeps Live's playlists and favourites in step between the person's devices.
///
/// They have an iCloud record to themselves, as the playback choices do and in
/// the same way (`ChoicesCloudSync`). Nothing here reads or writes the saved
/// profiles' records, the choices' or Vivid's own channels, waits for them or
/// makes them wait, and versions before this one never look at it. It's first
/// read once the saved profiles have synced, and never for someone who has no
/// playlist and Live turned off.
///
/// The record holds logins, in its encrypted part and nowhere else. Whatever
/// fails, what's here stays as it is and goes up at the next chance.
@MainActor
final class LivePlaylistCloudSync {
    static let shared = LivePlaylistCloudSync()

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

        static let recordID = CKRecord.ID(recordName: LivePlaylistsRecord.recordName)
        /// The saved profiles' record type, so production needs no new one.
        static let recordType = "VividAccountVault"
        private static let payloadKey = "payload"

        #if targetEnvironment(simulator)
        /// A simulator can be signed in to someone's own iCloud, and what it
        /// has is for testing.
        static let live: Cloud? = nil
        #else
        static let live: Cloud? = Cloud(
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
        #endif
    }

    /// There, but not ours to write over.
    struct Unreadable: Error {}

    private static let removalsKey = "vivid.livePlaylistsSync.removals.v1"
    private static let userKey = "vivid.livePlaylistsSync.user.v1"
    /// Where removals wait while iCloud hasn't said whose account it is.
    private static let unplaced = ""
    private static let saveAttempts = 3
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.vivid.app", category: "LivePlaylistCloudSync")

    private let cloud: Cloud?
    private let defaults: UserDefaults
    private let store: @MainActor () -> LivePlaylistStore
    private let accounts: @MainActor () -> [TVSavedAccount]
    /// A profile is being signed in to, switched or removed, here or by a sync
    /// of the saved profiles.
    private let isBusy: @MainActor () -> Bool
    private let isLiveOn: @MainActor () -> Bool
    /// Whether a server and profile has anything here. One look at a setting.
    private let hasPlaylists: @MainActor (LiveScope) -> Bool
    private let now: @MainActor () -> Date
    private let settle: Duration
    private let spacing: Duration
    /// The same for someone with no playlist, who may be about to get one.
    private let idleSpacing: Duration
    /// How soon something that couldn't be done is tried again, and the most
    /// that grows to.
    private let retry: Double
    private let longestWait: Double

    /// Set once the saved profiles have synced since launch.
    private(set) var accountsAreCurrent = false
    /// Steps when the iCloud account changes.
    private(set) var session = 0
    private var user: String?
    /// The account the last exchange was with, however long ago.
    private var lastUser: String?
    /// Profiles removed that the record hasn't heard of yet, by iCloud
    /// account, kept on disk until a sync has used them.
    private var pendingRemovals: [String: [String: Date]]
    private var removals: [String: Date] = [:]
    private var usedRemovals: [String: Date] = [:]
    private var identities: Set<String> = []
    private var lastRead: ContinuousClock.Instant?
    private(set) var pending: Task<Void, Never>?
    /// A change is waiting for more like it, or for the saved profiles to sync
    /// first, and hasn't been sent.
    private var isWaiting = false
    private(set) var running: Task<Void, Never>?
    private var runsAgain = false
    /// The last one didn't get through.
    private var hasFailed = false
    /// Something the Keychain refused, or a playlist that was playing.
    private var owed: Task<Void, Never>?
    private var wait: Double
    private var observer: NSObjectProtocol?

    init(cloud: Cloud? = .live, defaults: UserDefaults = .standard, store: @escaping @MainActor () -> LivePlaylistStore = { .shared },
         accounts: @escaping @MainActor () -> [TVSavedAccount] = { TVSavedAccountStore.shared.accounts },
         isBusy: @escaping @MainActor () -> Bool = {
             TVSavedAccountStore.shared.busy || VividCloudAccountSync.shared.isSynchronizing
         },
         isLiveOn: @escaping @MainActor () -> Bool = { LiveEnvironment.live.isOn() },
         hasPlaylists: @escaping @MainActor (LiveScope) -> Bool = {
             UserDefaults.standard.object(forKey: LivePlaylistEnvironment.key($0)) != nil
         },
         now: @escaping @MainActor () -> Date = { Date() },
         settle: Duration = .seconds(2), spacing: Duration = .seconds(15), idleSpacing: Duration = .seconds(300), retry: Double = 20, longestWait: Double = 600) {
        self.cloud = cloud
        self.defaults = defaults
        self.store = store
        self.accounts = accounts
        self.isBusy = isBusy
        self.isLiveOn = isLiveOn
        self.hasPlaylists = hasPlaylists
        self.now = now
        self.settle = settle
        self.spacing = spacing
        self.idleSpacing = idleSpacing
        self.retry = retry
        self.longestWait = longestWait
        wait = retry
        lastUser = defaults.string(forKey: Self.userKey)
        pendingRemovals = defaults.data(forKey: Self.removalsKey)
            .flatMap { try? JSONDecoder().decode([String: [String: Date]].self, from: $0) } ?? [:]
    }

    // MARK: When

    /// Waits for the saved profiles to sync with the new account.
    func cloudAccountChanged() {
        session += 1
        accountsAreCurrent = false
        user = nil
        removals = [:]
        usedRemovals = [:]
        lastRead = nil
        owed?.cancel()
        // Nobody can say any more which account these came from.
        var pending = pendingRemovals
        pending[Self.unplaced] = nil
        save(pending)
    }

    /// The saved profiles have just synced, as `ChoicesCloudSync` is told.
    /// `isCurrent` is false when the iCloud account changed meanwhile.
    func accountsSynchronized(removals: [String: Date], own: [String: Date], isCurrent: Bool = true) {
        guard cloud != nil, isCurrent else { return }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor in self?.cloudAccountChanged() }
            }
        }
        accountsAreCurrent = true
        // Nothing is read for someone who doesn't use this, but for a profile
        // removed here: its playlists' logins go from iCloud with it, and
        // nothing comes back from there (`exchange`).
        if !isUsed { keepUnusedRemovals(own: own) }
        guard isUsed || owesRemovals else { return }
        let identities = Set(accounts().map { VividCloudAccountIdentity.key(for: $0) })
        // Those of a sync that hasn't been used yet are still owed.
        let unused = self.removals.filter { usedRemovals[$0.key] != $0.value }
        self.removals = removals.merging(unused, uniquingKeysWith: max)
        let isNews = self.removals.merging(own, uniquingKeysWith: max).contains { usedRemovals[$0.key] != $0.value }
            || identities != self.identities
        self.identities = identities
        keepUnusedRemovals(own: own)
        if !isNews, wasJustRead { return }
        synchronize()
    }

    private var wasJustRead: Bool {
        lastRead.map { ContinuousClock.now < $0 + (hasSomething ? spacing : idleSpacing) } ?? false
    }

    /// Live is on screen, or a playlist's page in Settings. There's no word of
    /// what another device changes, so this looks. Live asks as it opens and
    /// once a minute after that.
    func look() {
        guard cloud != nil, accountsAreCurrent, running == nil, isUsed, !wasJustRead else { return }
        synchronize()
    }

    /// Whether there's anything to sync here, or was, or could be. Everyone
    /// else stops at this.
    private var isUsed: Bool { hasSomething || lastUser != nil || isLiveOn() }

    /// Whether profiles were removed here that iCloud hasn't been told of.
    private var owesRemovals: Bool { user.map { pendingRemovals[$0]?.isEmpty == false } ?? !pendingRemovals.isEmpty }

    private var hasSomething: Bool { partitions().contains { hasPlaylists($0.scope) } }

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

    /// Something was changed here, or Live was turned on. Several changes at
    /// once go up together.
    func playlistsChanged() {
        guard cloud != nil else { return }
        pending?.cancel()
        isWaiting = true
        pending = Task { [weak self, settle] in
            do { try await Task.sleep(for: settle) } catch { return }
            self?.sendWhatChanged()
        }
    }

    private func sendWhatChanged() {
        // Live can be off again by now, with nothing here to send.
        guard isUsed || owesRemovals else {
            isWaiting = false
            return
        }
        synchronize()
    }

    /// Vivid is being left, and may be stopped in a few seconds. What was just
    /// changed goes up now and not when Vivid is next opened, so it's on the
    /// device they turn to. `time` asks the system to let it finish.
    func finishBeforeLeaving(time: @MainActor (_ ended: @escaping @MainActor () -> Void) -> @MainActor () -> Void = LivePlaylistCloudSync.backgroundTime) {
        guard isWaiting || running != nil else { return }
        if isWaiting, accountsAreCurrent {
            pending?.cancel()
            sendWhatChanged()
        }
        // Changed before the saved profiles have synced since launch, it goes
        // up behind them, and that's waited for too.
        guard isWaiting || running != nil else { return }
        var work: Task<Void, Never>?
        let end = time { [weak self] in
            work?.cancel()
            self?.running?.cancel()
        }
        work = Task {
            let latest = ContinuousClock.now + .seconds(25)
            while isWaiting, !Task.isCancelled, ContinuousClock.now < latest { try? await Task.sleep(for: .milliseconds(100)) }
            await running?.value
            // Sent early in place of a moment later, and it didn't get there:
            // it has that moment after all, if Vivid is still here or back.
            if hasFailed { playlistsChanged() }
            end()
        }
    }

    /// Asks for the time, and gives back what ends it. `ended` is called when
    /// the system wants it back first.
    private static func backgroundTime(_ ended: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        let app = UIApplication.shared
        var id = UIBackgroundTaskIdentifier.invalid
        let end: @MainActor () -> Void = {
            guard id != .invalid else { return }
            app.endBackgroundTask(id)
            id = .invalid
        }
        id = app.beginBackgroundTask(withName: "Vivid live TV playlists") {
            ended()
            end()
        }
        return end
    }

    private func synchronize() {
        guard cloud != nil, accountsAreCurrent, FreshInstallLocalData.settingsAreReadable else { return }
        isWaiting = false
        guard running == nil else { runsAgain = true; return }
        running = Task {
            repeat {
                runsAgain = false
                hasFailed = false
                do { try await synchronizeOnce() } catch {
                    hasFailed = true
                    // The error can say more than it should.
                    Self.logger.notice("Private iCloud playlist sync is temporarily unavailable.")
                }
            } while runsAgain
            running = nil
        }
    }

    private func synchronizeOnce() async throws {
        // Asked again on each pass: the account can change between two.
        guard let cloud, accountsAreCurrent else { return }
        let session = session
        if user == nil {
            let user = try await cloud.user()
            guard session == self.session else { return }
            self.user = user
            // Those from before it was known are this account's, unless
            // another one was in use the last time.
            var pending = pendingRemovals
            let waiting = pending.removeValue(forKey: Self.unplaced) ?? [:]
            if [nil, user].contains(lastUser) { pending[user, default: [:]].merge(waiting, uniquingKeysWith: max) }
            save(pending)
            keepUnusedRemovals()
        }
        for _ in 0..<Self.saveAttempts {
            lastRead = .now
            let (payload, copy) = try await cloud.read()
            // What's here may be half gone, and could be put back. The sync
            // that follows starts this again.
            guard !isBusy(), session == self.session else { lastRead = nil; return }
            let before = try payload.map { try JSONDecoder().decode(LivePlaylistsRecord.self, from: $0) } ?? LivePlaylistsRecord()
            let applied = removals.merging(user.flatMap { pendingRemovals[$0] } ?? [:], uniquingKeysWith: max)
            let (after, isOwed) = exchange(before, removals: applied)
            func finish() {
                for partition in partitions() {
                    if let saved = after.playlists(partition.name) { store().noteShared(saved, in: partition.scope) }
                }
                usedRemovals.merge(applied) { _, new in new }
                keepUnusedRemovals()
                // From here on this account's removals count.
                if isUsed, !after.entries.isEmpty, let user, lastUser != user {
                    lastUser = user
                    defaults.set(user, forKey: Self.userKey)
                }
                tryAgain(if: isOwed)
            }
            guard after != before else { return finish() }
            guard let sent = try after.fitted(after: before) else {
                Self.logger.notice("The playlists are too large to sync, so they stay on this device.")
                return
            }
            if sent.record != after { Self.logger.notice("The sidebar's choices are too large to sync, so they stay on this device.") }
            guard sent.record != before else { return finish() }
            if try await cloud.save(sent.data, copy) {
                if session == self.session { finish() }
                return
            }
            guard session == self.session else { return }
        }
    }

    /// Longer each time, for as long as something is owed.
    private func tryAgain(if isOwed: Bool) {
        owed?.cancel()
        guard isOwed else {
            wait = retry
            return
        }
        let delay = wait
        wait = min(longestWait, wait * 2)
        owed = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.synchronize()
        }
    }

    // MARK: What

    /// Gives this device what the person's other devices have, and returns the
    /// record with what's here. Nothing waits in between, so a change made
    /// during the read is part of it.
    private func exchange(_ record: LivePlaylistsRecord, removals: [String: Date]) -> (LivePlaylistsRecord, isOwed: Bool) {
        var record = record, isOwed = false
        let partitions = partitions()
        for partition in partitions {
            guard var shared = record.playlists(partition.name), !shared.isEmpty else { continue }
            shared.owners.formUnion(partition.owners)
            record.set(shared, for: partition.name)
        }
        // Nobody's playlists have been here, so there's nothing to clear.
        if !record.entries.isEmpty {
            record.apply(removals, current: Set(accounts().map { VividCloudAccountIdentity.key(for: $0) }), now: now())
        }
        let isAnotherAccount = lastUser != nil && lastUser != user
        // Only here to clear a removed profile's: Live is off, so the others'
        // playlists stay where they are.
        guard isUsed else { return (record, false) }
        for partition in partitions where record.isReadable(partition.name) {
            let known = record.playlists(partition.name)
            guard known != nil || hasPlaylists(partition.scope) else { continue }
            guard let exchanged = store().exchange(known, in: partition.scope, keepsEverything: isAnotherAccount) else { continue }
            isOwed = isOwed || exchanged.isOwed
            var synced = exchanged.synced
            guard !synced.isEmpty else { continue }
            synced.owners.formUnion(partition.owners)
            record.set(synced, for: partition.name)
        }
        return (record, isOwed)
    }

    /// The saved profiles' playlists: their name in the record, where they are
    /// here, and the saved profiles sharing them.
    private func partitions() -> [(name: String, scope: LiveScope, owners: Set<String>)] {
        var owners: [LiveScope: Set<String>] = [:]
        for account in accounts() {
            guard let profile = account.profile?.id, !profile.isEmpty else { continue }
            owners[LiveScope(server: account.serverID, profile: profile), default: []].insert(VividCloudAccountIdentity.key(for: account))
        }
        return owners.map { (name: LivePlaylistsRecord.name(server: $0.key.server, profile: $0.key.profile), scope: $0.key, owners: $0.value) }
            .sorted { $0.name < $1.name }
    }
}
#endif
