import CryptoKit
import Foundation
import Security

/// The engine's node private keys: one per Silo server and account, as the
/// contract requires, never reused across either.
///
/// A key stays on this device. It is stored with
/// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` and as a
/// non-synchronisable item, so neither iCloud Keychain nor a backup restored
/// to another device carries it, and its account name isn't one Vivid's
/// private iCloud vault collects. It shares the app's Keychain service, so
/// the clean-install sweep that removes earlier installs' items removes these
/// too.
struct SiloDirectNodeKeyStore: Sendable {
    /// The private key for `owner`, made now when there is none. `stored` is
    /// false when the Keychain refused it, in which case the key lasts for
    /// this run of the app only.
    var key: @Sendable (_ owner: String) -> (privateKey: Data, stored: Bool)?
    /// Makes and stores a new key for `owner`, replacing the old one.
    var replace: @Sendable (_ owner: String) -> (privateKey: Data, stored: Bool)?
    /// Deletes the key for `owner`. True once it is gone or was never
    /// there; false when the Keychain refused, so the caller keeps track of
    /// it and tries again later.
    var remove: @Sendable (_ owner: String) -> Bool
    /// Whether a key exists for `owner`, without making one.
    var has: @Sendable (_ owner: String) -> Bool

    /// Names the pair a key belongs to without storing either part: a
    /// SHA-256 of the server's identity and the account.
    static func owner(server: String, account: String) -> String {
        SHA256.hash(data: Data("\(server)|\(account)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static let keychain = SiloDirectNodeKeyStore(
        key: { owner in
            if let existing = KeychainItems.read(owner) { return (existing, true) }
            if let remembered = KeychainItems.unsaved.withLock({ $0[owner] }) { return (remembered, false) }
            return KeychainItems.make(owner)
        },
        replace: { owner in
            _ = KeychainItems.delete(owner)
            KeychainItems.unsaved.withLock { $0[owner] = nil }
            return KeychainItems.make(owner)
        },
        remove: { owner in
            KeychainItems.unsaved.withLock { $0[owner] = nil }
            return KeychainItems.delete(owner)
        },
        has: { owner in
            KeychainItems.read(owner) != nil || KeychainItems.unsaved.withLock { $0[owner] != nil }
        }
    )

    static func randomKey() -> Data? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess,
              bytes.contains(where: { $0 != 0 }) else { return nil }
        return Data(bytes)
    }

    static func accountName(for owner: String) -> String { "vivid.siloDirect.nodeKey.v1." + owner }

    private enum KeychainItems {
        /// Keys the Keychain wouldn't store, kept for this run so one
        /// account doesn't enroll a new key on every start.
        static let unsaved = SiloDirectLocked<[String: Data]>([:])

        static func query(_ owner: String, group: String?) -> [String: Any] {
            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: SharedStorage.keychainService,
                kSecAttrAccount as String: accountName(for: owner),
                kSecAttrSynchronizable as String: false,
            ]
            if let group { query[kSecAttrAccessGroup as String] = group }
            return query
        }

        /// The shared group first, then the app's own Keychain for a build
        /// signed without the group.
        static var groups: [String?] {
            SharedStorage.keychainAccessGroup == nil ? [nil] : [SharedStorage.keychainAccessGroup, nil]
        }

        static func read(_ owner: String) -> Data? {
            for group in groups {
                var query = query(owner, group: group)
                query[kSecReturnData as String] = true
                query[kSecMatchLimit as String] = kSecMatchLimitOne
                var result: CFTypeRef?
                if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
                   let data = result as? Data, data.count == 32 {
                    return data
                }
            }
            return nil
        }

        static func make(_ owner: String) -> (privateKey: Data, stored: Bool)? {
            guard let key = randomKey() else { return nil }
            for group in groups {
                var attributes = query(owner, group: group)
                attributes[kSecValueData as String] = key
                attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                let status = SecItemAdd(attributes as CFDictionary, nil)
                if status == errSecSuccess { return (key, true) }
                if status == errSecDuplicateItem {
                    // Another start stored one first: use theirs.
                    if let existing = read(owner) { return (existing, true) }
                }
            }
            unsaved.withLock { $0[owner] = key }
            return (key, false)
        }

        /// True when no group holds the key any more.
        @discardableResult
        static func delete(_ owner: String) -> Bool {
            var gone = true
            for group in groups {
                let status = SecItemDelete(query(owner, group: group) as CFDictionary)
                if status != errSecSuccess && status != errSecItemNotFound { gone = false }
            }
            return gone
        }
    }
}

/// The account a node key was made for, as two tags that name neither the
/// server nor the account: hashes of the server, and of the server with the
/// account.
struct SiloDirectKeyOwner: Equatable, Sendable {
    /// What the key is stored under.
    let owner: String
    let serverTag: String
    let accountTag: String
}

/// Which node keys this device holds and whose they are, so a key can be
/// removed when its account signs out or no longer exists, however its owner
/// was worked out when the key was made.
///
/// Kept in this device's settings under a `player.` key, which iCloud
/// preference sync never carries. It holds hashes only.
enum SiloDirectKeyIndex {
    struct Entry: Codable, Equatable, Sendable {
        let serverTag: String
        let accountTag: String
        /// Set when signing out couldn't delete the key. It is tried again at
        /// every prune, whether or not the account's card still exists, and
        /// before the key could be used again.
        var pendingRemoval: Bool? = nil
    }

    /// What still exists, as tags, for finding keys that have no account.
    struct LiveAccounts: Equatable, Sendable {
        var serverTags: Set<String>
        var accountTags: Set<String>
    }

    struct Store: Sendable {
        var read: @Sendable () -> [String: Entry]
        var write: @Sendable ([String: Entry]) -> Void

        static let defaults = Store(
            read: {
                guard let data = SiloDirectFeature.defaults.data(forKey: defaultsKey) else { return [:] }
                return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
            },
            write: { entries in
                if entries.isEmpty {
                    SiloDirectFeature.defaults.removeObject(forKey: defaultsKey)
                } else if let data = try? JSONEncoder().encode(entries) {
                    SiloDirectFeature.defaults.set(data, forKey: defaultsKey)
                }
            }
        )
    }

    static let defaultsKey = "player.siloDirectNodeKeys.v1"

    static func serverTag(_ serverID: String) -> String {
        SiloDirectNodeKeyStore.owner(server: "server", account: serverID)
    }

    /// `kind` tells a Silo user ID from a sign-in epoch, so the two can
    /// never be mistaken for each other.
    static func accountTag(serverID: String, kind: String, account: String) -> String {
        SiloDirectNodeKeyStore.owner(server: serverID, account: "\(kind):\(account)")
    }

    /// The owners whose account is one of `accountTags`.
    static func owners(in entries: [String: Entry], accountTags: Set<String>) -> [String] {
        entries.filter { accountTags.contains($0.value.accountTag) }.keys.sorted()
    }

    /// The owners whose server is no longer saved, or whose account is
    /// neither a saved profile nor the server's current sign-in.
    static func orphans(in entries: [String: Entry], live: LiveAccounts) -> [String] {
        entries.filter { entry in
            entry.value.pendingRemoval == true
                || !live.serverTags.contains(entry.value.serverTag) || !live.accountTags.contains(entry.value.accountTag)
        }.keys.sorted()
    }
}
