#if os(iOS) || os(tvOS)
import CloudKit
import Foundation

/// One foreground handoff transaction at a time per instance. Use a separate
/// instance for each independent polling loop so each retains its own change tag.
@MainActor
final class DeviceHandoffStore {
    private enum Failure: Error {
        case unavailable, busy, invalidRecord, missingSnapshot
    }

    private let container = CKContainer(identifier: "iCloud.com.blurbery.vivid")
    private let profileScope: String
    private var cloudUser: CKRecord.ID?
    private var snapshot: CKRecord?
    var modifiedAt: Date? { snapshot?.modificationDate }
    private var busy = false

    init(scope: String) {
        profileScope = scope
    }

    /// Only the already unlocked, active saved profile can participate. The
    /// caller also checks the foreground scene and authenticated router.
    static func scope() -> String? {
        let accounts = TVSavedAccountStore.shared
        guard !accounts.busy, !accounts.showsSelector, !accounts.showsAnimation,
              !accounts.isRestoringCloudSession, accounts.pendingProfileChoice == nil,
              !ProfileLaunchPreferences.shared.requiresSelectionAfterBackground(),
              let account = accounts.activeAccount, !accounts.needsLogin(account),
              AuthService.shared.isLoggedIn,
              let live = VividCacheScope.currentIdentity,
              ServerRegistry.shared.activeServerId == live.serverID,
              account.serverID == live.serverID, account.userID == live.accountID,
              let profile = account.profile, profile.id == live.profileID,
              SiloProfileBinding.accepts(account, profileID: live.profileID) else { return nil }

        // Native profiles use the full Emby/Jellyfin user ID. The numeric
        // account ID alone is a surrogate and can't identify a native login.
        if MediaServerProvider.forServerID(live.serverID).usesNativeUser {
            let credentials = SharedKeychain(audience: SharedStorage.accountCredentialAudience)
            guard credentials.get(SharedStorage.nativeUserIDAccount(for: live.serverID)) == live.profileID
            else { return nil }
        } else if profile.hasPin {
            let credentials = SharedKeychain(audience: TokenStore.profileCredentialAudience)
            guard credentials.get(TokenStore.profileTokenKey(for: live.serverID))?.isEmpty == false
            else { return nil }
        }
        return VividCacheScope.key(serverID: live.serverID, accountID: live.accountID, profileID: live.profileID)
    }

    /// Pin this instance to the original private database, including across
    /// a change of current Apple TV user. Check again after CloudKit suspends.
    private func validate() async throws -> CKRecord.ID {
        try Task.checkCancellation()
        guard Self.scope() == profileScope else { throw Failure.unavailable }
        let user = try await container.userRecordID()
        try Task.checkCancellation()
        guard Self.scope() == profileScope, cloudUser == nil || cloudUser == user else {
            throw Failure.unavailable
        }
        cloudUser = user
        return user
    }

    func read() async throws -> DeviceHandoffRecord? {
        guard !busy else { throw Failure.busy }
        busy = true
        defer { busy = false }
        snapshot = nil
        let user = try await validate()
        let key = VividCacheScope.key(serverID: "handoff-v1", accountID: user.recordName, profileID: profileScope)
        let id = CKRecord.ID(recordName: "playback-handoff-v1-" + key)
        let record: CKRecord
        do {
            record = try await container.privateCloudDatabase.record(for: id)
        } catch let error as CKError where error.code == .unknownItem {
            _ = try await validate()
            // Reuse the deployed encrypted field, never either account record.
            snapshot = CKRecord(recordType: "VividAccountVault", recordID: id)
            return nil
        }
        _ = try await validate()
        guard record.recordType == "VividAccountVault" else { throw Failure.invalidRecord }
        let result = try Self.decode(record.encryptedValues["payload"] as? Data,
                                     modified: record.modificationDate, now: Date())
        // Even a recovered record retains its change tag. A concurrent repair
        // or new offer must win over a stale replacement.
        snapshot = record
        return result
    }

    /// Three minutes covers the v1 offer, clock tolerance and commit grace.
    /// Leave unreadable recent writes alone, including a newer client's phase.
    /// Only recycle old slots with a known modification date, and honour any
    /// readable expiry even when the rest of the payload is unfamiliar.
    nonisolated static func decode(_ data: Data?, modified: Date?, now: Date) throws -> DeviceHandoffRecord? {
        struct Header: Decodable { let expires: Date }
        let decoder = JSONDecoder()
        if let data, let record = try? decoder.decode(DeviceHandoffRecord.self, from: data) {
            return record
        }
        guard let modified, now.timeIntervalSince(modified) > 180 else { throw Failure.invalidRecord }
        if let data, let header = try? decoder.decode(Header.self, from: data),
           header.expires.addingTimeInterval(10) > now {
            throw Failure.invalidRecord
        }
        return nil
    }

    /// A missing record is a create-only write. A conflict, cancellation or
    /// ambiguous network failure requires a fresh read and a new decision.
    func save(_ record: DeviceHandoffRecord) async throws {
        guard !busy else { throw Failure.busy }
        guard let current = snapshot else { throw Failure.missingSnapshot }
        busy = true
        defer { busy = false }
        snapshot = nil
        let data = try JSONEncoder().encode(record)
        _ = try await validate()
        current.encryptedValues["payload"] = data as NSData
        let result = try await container.privateCloudDatabase.modifyRecords(
            saving: [current], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false
        )
        guard let saved = try result.saveResults[current.recordID]?.get() else { throw Failure.invalidRecord }
        _ = try await validate()
        snapshot = saved
    }
}
#endif
