#if os(tvOS) || os(iOS)
import CryptoKit
import Foundation

/// Keychain items that should be gone but whose deletion failed, kept until
/// a retry removes them.
///
/// A profile deleted or signed out on another device is removed here even
/// when Keychain refuses the deletion, for example while the device is
/// locked. Without a record, the session or PIN would stay behind for good,
/// and a profile later saved under the same name would find it again.
///
/// Each record keeps a digest of the value that should go, so a credential
/// saved under the same name afterwards is neither blocked nor deleted.
struct PendingCredentialDeletions {
    static let defaultsKey = "vivid.credentials.pendingDeletions.v1"

    let defaults: SharedDefaults
    let keychain: SharedKeychain

    init(defaults: SharedDefaults = .shared, keychain: SharedKeychain = SharedKeychain(audience: .currentUser)) {
        self.defaults = defaults
        self.keychain = keychain
    }

    /// Keychain account name to the digest of the value to delete, or an
    /// empty string when the value couldn't be read.
    private var records: [String: String] {
        get {
            defaults.data(forKey: Self.defaultsKey)
                .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        }
        nonmutating set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: Self.defaultsKey)
            } else if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Self.defaultsKey)
            }
        }
    }

    var isEmpty: Bool { records.isEmpty }

    /// Deletes the item. A failure is remembered and tried again later.
    @discardableResult
    func delete(_ account: String) -> Bool {
        let value = try? keychain.getChecked(account)
        if keychain.delete(account) {
            settle(account)
            return true
        }
        note(account, value: value ?? nil)
        return false
    }

    /// Remembers an item another owner failed to delete.
    func note(_ account: String) {
        note(account, value: (try? keychain.getChecked(account)) ?? nil)
    }

    func note(_ account: String, value: String?) {
        records[account] = value.map(Self.digest) ?? ""
    }

    /// A new value was saved under this name, or the item is gone.
    func settle(_ account: String) {
        guard records[account] != nil else { return }
        records[account] = nil
    }

    /// Whether `value`, just read from this item, is the one that should
    /// have been deleted and so must not be used.
    func blocks(_ account: String, value: String?) -> Bool {
        guard let value, let digest = records[account] else { return false }
        return digest.isEmpty || digest == Self.digest(value)
    }

    /// The item's value, or nil when it is waiting to be deleted.
    func usable(_ account: String) -> String? {
        try? usableChecked(account)
    }

    /// Uploads must distinguish a missing credential from a failed read.
    func usableChecked(_ account: String) throws -> String? {
        let value = try keychain.getChecked(account)
        return blocks(account, value: value) ? nil : value
    }

    /// Tries every remembered deletion again. An item that can't be read
    /// stays for the next try; one holding a newer value is left alone.
    func retry() {
        for (account, digest) in records {
            let current: String?
            do { current = try keychain.getChecked(account) } catch { continue }
            guard let current, digest.isEmpty || digest == Self.digest(current) else {
                settle(account)
                continue
            }
            if keychain.delete(account) { settle(account) }
        }
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
#endif
