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
/// A digest identifies a readable value. For an unreadable one, a random
/// deletion ID lets a later write identify itself as its replacement.
struct PendingCredentialDeletions {
    static let defaultsKey = "vivid.credentials.pendingDeletions.v1"

    let defaults: SharedDefaults
    let keychain: SharedKeychain

    init(defaults: SharedDefaults = .shared, keychain: SharedKeychain = SharedKeychain(audience: .currentUser)) {
        self.defaults = defaults
        self.keychain = keychain
    }

    /// Earlier unreadable entries used an empty string. Keep recognising
    /// them until the item is replaced or deleted.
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
        records[account] = value.map(Self.digest) ?? "unreadable:" + UUID().uuidString
    }

    /// Only a successful write can retire the deletion. If the app exits
    /// before settle, the marker is already part of the new item.
    func save(_ value: String, for account: String) -> Bool {
        let marker = records[account].flatMap { $0.isEmpty || $0.hasPrefix("unreadable:") ? $0 : nil }
        guard keychain.set(value, for: account, replacing: marker) else { return false }
        settle(account)
        return true
    }

    /// A new value was saved under this name, or the item is gone.
    func settle(_ account: String) {
        guard records[account] != nil else { return }
        records[account] = nil
    }

    /// Whether `value`, just read from this item, is the one that should
    /// have been deleted and so must not be used.
    func blocks(_ account: String, value: String?) -> Bool {
        (try? blocksChecked(account, value: value)) ?? true
    }

    private func blocksChecked(_ account: String, value: String?) throws -> Bool {
        guard let value, let record = records[account] else { return false }
        if record.isEmpty || record.hasPrefix("unreadable:") {
            return try !keychain.matchesReplacement(record, for: account)
        }
        return record == Self.digest(value)
    }

    /// The item's value, or nil when it is waiting to be deleted.
    func usable(_ account: String) -> String? {
        try? usableChecked(account)
    }

    /// Uploads must distinguish a missing credential from a failed read.
    func usableChecked(_ account: String) throws -> String? {
        let value = try keychain.getChecked(account)
        return try blocksChecked(account, value: value) ? nil : value
    }

    /// Tries every remembered deletion again. An item that can't be read
    /// stays for the next try; one holding a newer value is left alone.
    func retry() {
        for account in records.keys {
            do {
                let current = try keychain.getChecked(account)
                if try !blocksChecked(account, value: current) || keychain.delete(account) {
                    settle(account)
                }
            } catch { continue }
        }
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
#endif
