#if os(tvOS) || os(iOS)
import Foundation
import CryptoKit

// The saved profiles' private iCloud records and the rules for merging them.
// Older Vivid builds read the same JSON, so the property names and order are
// the stored format.

/// One saved profile in iCloud, with its session, server and PIN.
struct VividCloudAccountEnvelope: Codable {
    var account: TVSavedAccount
    var session: TVSavedAccountSession?
    var server: ServerEntry
    var pinRecord: String?
    var updatedAt: Date
    var authenticatedAt: Date? = nil
    /// How recent the PIN and the server name are, apart from the rest of the
    /// profile (see ``VividCloudFieldChange``). Older Vivid builds neither
    /// write these nor keep them.
    var pinChange: VividCloudFieldChange? = nil
    var serverNameChange: VividCloudFieldChange? = nil

    /// Takes the PIN, or its removal, from another copy of the same profile.
    mutating func takePIN(from other: Self) {
        account.pinEnabled = other.account.pinEnabled
        pinRecord = other.pinRecord
        pinChange = other.pinChange
    }

    mutating func takeServerName(from other: Self) {
        account.serverName = other.account.serverName
        serverNameChange = other.serverNameChange
    }
}

/// How recent a saved profile's PIN or server name is. Each travels with its
/// own, so a device with a newer session but an older PIN or name can't undo
/// a change made on another.
struct VividCloudFieldChange: Codable, Equatable {
    /// When the person changed it or, without a known edit, the latest it can
    /// have changed: older builds date only the whole profile, for any change.
    var date: Date
    var isEdit: Bool

    /// A value with no known edit, from a profile last changed at `date`.
    static func inherited(_ date: Date) -> Self { Self(date: date, isEdit: false) }

    /// Whether iCloud's value replaces this device's. The later of two edits
    /// wins, and an edit wins over a value that can't have changed since.
    /// Anything else can't be told apart, so the newer profile wins as a
    /// whole, as it does for a copy from an older build, which has no change.
    static func takesCloudValue(cloud: Self?, local: Self?, cloudProfileIsNewer: Bool) -> Bool {
        guard let cloud, let local else { return cloudProfileIsNewer }
        if cloud.isEdit, isLater(cloud.date, than: local.date) { return true }
        if local.isEdit, isLater(local.date, than: cloud.date) { return false }
        return cloudProfileIsNewer
    }

    /// The change to keep for a value that replaced another. One with no
    /// known edit won because its profile was newer, so an edit older than
    /// the value it replaced can't bring that edit back over it.
    func replacing(_ other: Self) -> Self {
        isEdit ? self : .inherited(max(date, other.date))
    }

    /// iCloud keeps dates in milliseconds, so a date can read back very
    /// slightly different from the one saved here.
    private static func isLater(_ date: Date, than other: Date) -> Bool {
        date.timeIntervalSince(other) > 0.0005
    }

    /// An edit made now, always later than the change before it, even when
    /// that came from a device whose clock runs ahead.
    static func edit(after previous: Self) -> Self {
        Self(date: max(Date(), previous.date.addingTimeInterval(0.001)), isEdit: true)
    }
}

/// The changes a device keeps for one saved profile.
struct VividCloudFieldChanges: Codable, Equatable {
    var pin: VividCloudFieldChange
    var serverName: VividCloudFieldChange
}

struct VividCloudAccountTombstone: Codable {
    var deletedAt: Date
}

/// The older vault codec retains preference entries even when it removes
/// the account envelope. Keep the scope beside the layout in that record.
/// This is never a defaults key or a credential.
struct VividHomeScope: Codable, Hashable {
    let identity: String
    let server: String
    let profile: String

    init?(_ account: TVSavedAccount) {
        guard let id = account.profile?.id ?? account.siloProfileID, !id.isEmpty else { return nil }
        identity = VividCloudAccountIdentity.key(for: account)
        server = account.serverID
        profile = id
    }

    var names: [String] {
        ["tvos.homeSections.v1.", "tvos.homeSections.v2.", HomeLayoutSync.rulesPrefix]
            .map { "defaults|\($0)\(server).\(profile)" }
    }

    var key: String { "homeScope|" + identity }

    /// Resolve the reset before a later sign-in retires the account tombstone.
    /// Server deletions still apply when the household vault was unavailable.
    static func applyingResets(
        to remote: [String: VividCloudPreference], local: [String: VividCloudPreference],
        accounts: [TVSavedAccount], profiles: [String: VividCloudAccountTombstone],
        servers: [String: VividCloudAccountTombstone], writer: String
    ) throws -> [String: VividCloudPreference] {
        var result = remote
        var scopes = Set(accounts.compactMap(Self.init))
        for ledger in [remote, local] {
            for (name, entry) in ledger where name.hasPrefix("homeScope|") {
                if let data = entry.value, let scope = try? JSONDecoder().decode(Self.self, from: data),
                   name == scope.key { scopes.insert(scope) }
            }
        }
        for scope in scopes {
            if result[scope.key] == nil,
               scope.names.contains(where: { remote[$0] != nil || local[$0] != nil }) {
                result[scope.key] = VividCloudPreference(
                    value: try JSONEncoder().encode(scope), modifiedAt: Date(), writer: writer)
            }
            guard let date = [profiles[scope.identity]?.deletedAt, servers[scope.server]?.deletedAt]
                .compactMap({ $0 }).max() else { continue }
            let reset = VividCloudPreference.homeDeletion(at: date, writer: writer)
            for name in scope.names where (result[name]?.homeLifetime ?? 0) < reset.homeLifetime {
                result[name] = reset
            }
        }
        // An older version can have retired the deletion already.
        return HomeLayoutSync.followingLayoutLifetimes(result, local: local)
    }
}

/// The decoded payload of an iCloud account record.
struct VividCloudAccountVault: Codable {
    var schemaVersion = 1
    var preferences: [String: VividCloudPreference]? = nil
    var accounts: [String: VividCloudAccountEnvelope] = [:]
    var tombstones: [String: VividCloudAccountTombstone] = [:]
    var serverTombstones: [String: VividCloudAccountTombstone]? = nil

    /// Resolve sign-ins and tombstones first. The envelope can be the only
    /// copy of the profile scope on a device removing an entire server.
    mutating func removeDeletedAccounts(writer: String) -> [String: [String: VividCloudPreference]] {
        var resets: [String: [String: VividCloudPreference]] = [:]
        for (identity, tombstone) in tombstones {
            guard let account = accounts.removeValue(forKey: identity)?.account,
                  let profile = account.profile?.id ?? account.siloProfileID, !profile.isEmpty else { continue }
            let deletion = VividCloudPreference.homeDeletion(at: tombstone.deletedAt, writer: writer)
            for prefix in ["tvos.homeSections.v1.", "tvos.homeSections.v2.", HomeLayoutSync.rulesPrefix] {
                let name = "defaults|\(prefix)\(account.serverID).\(profile)"
                resets[identity, default: [:]][name] = deletion
            }
        }
        return resets
    }

    /// Turns each deleted server into tombstones for its saved profiles, in
    /// the vault or on this device, unless the profile signed in again after
    /// the deletion. A newer tombstone already there is kept.
    mutating func applyServerDeletions(local: [String: VividCloudAccountEnvelope], authentications: [String: Date]) {
        let candidates = accounts.merging(local) { existing, _ in existing }
        for (identity, envelope) in candidates {
            guard let deletion = serverTombstones?[envelope.server.id] else { continue }
            let authenticatedAt = [envelope.authenticatedAt, authentications[identity]].compactMap { $0 }.max()
            guard VividCloudDeletionPolicy.tombstoneWins(
                deletedAt: deletion.deletedAt, explicitAuthenticationAt: authenticatedAt
            ) else { continue }
            if tombstones[identity].map({ $0.deletedAt >= deletion.deletedAt }) != true {
                tombstones[identity] = deletion
            }
        }
    }
}

/// What applying a vault did to the active saved profile and its servers.
struct VividCloudApplyResult {
    var activeAccountDeleted = false
    var activeSessionInvalidated = false
    var orphanedServerIDs: Set<String> = []
}

/// The key a saved profile is stored under in iCloud.
enum VividCloudAccountIdentity {
    /// Lowercase hex SHA-256 of the server and user IDs, plus the bound Silo
    /// profile for a household member, separated by NUL characters.
    static func key(serverID: String, userID: String, siloProfileID: String? = nil) -> String {
        var raw = "\(serverID)\u{0}\(userID)"
        if let siloProfileID { raw += "\u{0}\(siloProfileID)" }
        return SHA256.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    static func key(for account: TVSavedAccount) -> String {
        key(serverID: account.serverID, userID: account.userID, siloProfileID: account.siloProfileID)
    }
}

/// Saved profiles bound to a Silo household member sync in their own iCloud
/// record. Older Vivid builds read only the original record, and they would
/// merge two saved profiles for one login into one (or duplicate them on every
/// sync), so the original record keeps exactly the profiles it always held.
enum VividCloudVaultPartition {
    /// One vault for the sync logic: the original record plus the household
    /// members' record. Tombstones, server deletions and preferences only ever
    /// live in the original record.
    static func combined(main: VividCloudAccountVault, profiles: VividCloudAccountVault) -> VividCloudAccountVault {
        var vault = main
        for (identity, envelope) in profiles.accounts
        where envelope.account.siloProfileID != nil && vault.accounts[identity] == nil {
            vault.accounts[identity] = envelope
        }
        return vault
    }

    /// Splits a combined vault back into the two records.
    static func split(_ vault: VividCloudAccountVault) -> (main: VividCloudAccountVault, profiles: VividCloudAccountVault) {
        var main = vault
        main.accounts = vault.accounts.filter { $0.value.account.siloProfileID == nil }
        var profiles = VividCloudAccountVault()
        profiles.accounts = vault.accounts.filter { $0.value.account.siloProfileID != nil }
        return (main, profiles)
    }
}

/// Saved-profile order in iCloud. `accountOrder` keeps only the profiles an
/// older build knows about, in the same form it writes, so devices on
/// different builds agree on it instead of rewriting it on every sync.
/// `accountOrder.profiles` adds household members, and exists only while one
/// is saved.
enum VividCloudAccountOrder {
    static let legacyKey = "accountOrder"
    static let fullKey = "accountOrder.profiles"

    static func values(for accounts: [TVSavedAccount]) -> (legacy: [String], full: [String]?) {
        let legacy = accounts.filter { $0.siloProfileID == nil }.map { VividCloudAccountIdentity.key(for: $0) }
        guard accounts.contains(where: { $0.siloProfileID != nil }) else { return (legacy, nil) }
        return (legacy, accounts.map { VividCloudAccountIdentity.key(for: $0) })
    }

    /// The order to keep for the profiles saved on this device, given the
    /// order iCloud already holds. A device may hold only some of the
    /// profiles (it saves at most eight, and the household record can be
    /// unreadable), so a profile it doesn't know keeps its place and the
    /// known ones fill the remaining places in this device's order. With
    /// nothing moved here, the stored order comes back unchanged.
    static func preserving(local: [String], stored: [String]?) -> [String] {
        guard let stored else { return local }
        let known = Set(local)
        // A new profile can already have been moved ahead of an existing one.
        var remaining = local[...]
        let placed = stored.map { known.contains($0) ? (remaining.popFirst() ?? $0) : $0 }
        return placed + remaining
    }

    /// ``values(for:)`` with the profiles this device doesn't hold kept in
    /// place. The full order goes only once every profile in it is known
    /// here and none of them is a household member.
    static func values(for accounts: [TVSavedAccount], storedLegacy: [String]?,
                       storedFull: [String]?) -> (legacy: [String], full: [String]?) {
        let local = values(for: accounts)
        let legacy = preserving(local: local.legacy, stored: storedLegacy)
        if let full = local.full { return (legacy, preserving(local: full, stored: storedFull)) }
        guard let storedFull,
              !Set(storedFull).isSubset(of: local.legacy) else { return (legacy, nil) }
        return (legacy, preserving(local: local.legacy, stored: storedFull))
    }

    /// The full order positions every profile. The legacy order, which an
    /// older build may have changed since, then decides the order of the
    /// original profiles within the places they hold.
    static func resolved(identities: [String], legacyIdentities: Set<String>,
                         legacy: [String]?, full: [String]?) -> [String] {
        var result = VividCloudPreferencePolicy.ordered(identities, preferred: full ?? legacy ?? [])
        guard let legacy else { return result }
        let slots = result.indices.filter { legacyIdentities.contains(result[$0]) }
        let reordered = VividCloudPreferencePolicy.ordered(slots.map { result[$0] }, preferred: legacy)
        for (slot, identity) in zip(slots, reordered) { result[slot] = identity }
        return result
    }
}

enum VividCloudDeletionPolicy {
    /// A server is removed only once no saved profile, signed in or not, uses it.
    static func canRemoveServer(_ serverID: String, remainingAccounts: [TVSavedAccount]) -> Bool {
        !remainingAccounts.contains { $0.serverID == serverID }
    }

    /// A tombstone always wins over routine local state. It can be retired
    /// only by a credential entry that happened after the deletion.
    static func tombstoneWins(deletedAt: Date, explicitAuthenticationAt: Date?) -> Bool {
        guard let explicitAuthenticationAt else { return true }
        return explicitAuthenticationAt <= deletedAt
    }
}

enum VividCloudRestorePolicy {
    /// iCloud sync leaves the active server alone while the person is signing
    /// in to a server they chose, until a saved profile on it is active.
    /// Restoring another saved profile would switch servers under them and
    /// rebuild the sign-in screen, losing what they typed, for example after
    /// leaving Vivid to copy a password.
    static func keepsChosenServer(chosenServerID: String?, activeServerID: String?,
                                  activeAccountServerID: String?) -> Bool {
        guard let chosenServerID, chosenServerID == activeServerID else { return false }
        return activeAccountServerID != chosenServerID
    }
}
#endif
