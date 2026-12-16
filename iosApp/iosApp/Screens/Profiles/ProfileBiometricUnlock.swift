#if os(iOS)
import Foundation
import LocalAuthentication
import Security

/// What asking the vault for a PIN came to.
enum ProfileBiometricRead: Equatable {
    case pin(String)
    /// The person cancelled, or the device didn't recognise them. The PIN is
    /// still kept.
    case cancelled
    /// Nothing is kept for this profile, or iOS dropped it because the
    /// device's Face ID or Touch ID changed.
    case missing
}

/// Where a saved profile's Vivid PIN is kept for Face ID or Touch ID.
protocol ProfileBiometricVault: Sendable {
    /// The check this device has set up, or nil when it has none.
    func availableKind() -> PINBiometricKind?
    /// Whether a PIN is kept for this profile. Never asks the person.
    func holdsPIN(for accountID: String) -> Bool
    func save(_ pin: String, for accountID: String) -> Bool
    /// Asks for Face ID or Touch ID, then returns the PIN.
    func readPIN(for accountID: String, reason: String) async -> ProfileBiometricRead
    @discardableResult
    func delete(for accountID: String) -> Bool
}

/// Face ID or Touch ID in place of typing a saved profile's Vivid PIN, on
/// this device only and only for profiles that turned it on.
///
/// The device keeps the PIN itself, so every unlock still checks a real PIN
/// against the profile's PIN record: its lockout applies, and a PIN changed
/// on another device turns this off here. A Silo viewing profile's own PIN
/// is never kept; the server checks that one each time it is typed.
struct ProfileBiometricUnlock: Sendable {
    enum Unlock: Equatable {
        case unlocked
        /// The person cancelled or wasn't recognised; nothing changed.
        case cancelled
        /// The profile is blocked after too many wrong PINs.
        case blocked
        /// The PIN kept here no longer opens the profile, or iOS dropped it.
        /// It was removed, so the PIN must be typed and this turned on again.
        case turnedOff
    }

    let vault: any ProfileBiometricVault

    var kind: PINBiometricKind? { vault.availableKind() }

    /// The check that opens this profile here, or nil when it is off.
    func enabledKind(for accountID: String) -> PINBiometricKind? {
        guard let kind, vault.holdsPIN(for: accountID) else { return nil }
        return kind
    }

    /// Keeps the PIN once it has been checked. A wrong PIN keeps nothing.
    func enable(for accountID: String, pin: String, check: (String) -> SavedProfilePINCheck) -> SavedProfilePINCheck {
        guard kind != nil else { return .unreadable }
        let result = check(pin)
        guard result == .valid else { return result }
        return vault.save(pin, for: accountID) ? .valid : .unreadable
    }

    /// False when the kept PIN couldn't be removed, so this is still on.
    @discardableResult
    func disable(for accountID: String) -> Bool {
        vault.delete(for: accountID)
    }

    /// Follows a PIN changed on this device: a profile that had this on
    /// keeps it with the new PIN, and a removed PIN removes the kept one.
    func pinChanged(for accountID: String, to pin: String?) {
        guard vault.holdsPIN(for: accountID) else { return }
        if let pin, vault.save(pin, for: accountID) { return }
        vault.delete(for: accountID)
    }

    /// Asks for Face ID or Touch ID, then checks the kept PIN the way a
    /// typed one is checked.
    @MainActor
    func unlock(_ accountID: String, reason: String, check: (String) -> SavedProfilePINCheck) async -> Unlock {
        switch await vault.readPIN(for: accountID, reason: reason) {
        case .cancelled:
            return .cancelled
        case .missing:
            vault.delete(for: accountID)
            return .turnedOff
        case .pin(let pin):
            switch check(pin) {
            case .valid: return .unlocked
            case .blocked: return .blocked
            case .unreadable: return .cancelled
            case .wrong:
                vault.delete(for: accountID)
                return .turnedOff
            }
        }
    }
}

/// Keeps each PIN as its own Keychain item that only this device can read,
/// and only after Face ID or Touch ID. Items stay in Vivid's existing
/// Keychain service and access group, never sync, and stop being readable
/// when a face or fingerprint is added or removed.
struct KeychainProfileBiometricVault: ProfileBiometricVault {
    func availableKind() -> PINBiometricKind? {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return nil }
        switch context.biometryType {
        case .faceID: return .faceID
        case .touchID: return .touchID
        case .opticID: return .opticID
        default: return nil
        }
    }

    func holdsPIN(for accountID: String) -> Bool {
        var query = itemQuery(accountID)
        // Looks for the item without reading it, so nothing is asked.
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext as String] = context
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    func save(_ pin: String, for accountID: String) -> Bool {
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, nil
        ) else { return false }
        delete(for: accountID)
        var attributes = itemQuery(accountID)
        attributes[kSecValueData as String] = Data(pin.utf8)
        attributes[kSecAttrAccessControl as String] = access
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    func readPIN(for accountID: String, reason: String) async -> ProfileBiometricRead {
        // The Keychain shows Face ID or Touch ID and waits for it, so the
        // read runs off the main thread.
        await Task.detached(priority: .userInitiated) {
            var query = itemQuery(accountID)
            let context = LAContext()
            context.localizedReason = reason
            query[kSecUseAuthenticationContext as String] = context
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            switch status {
            case errSecSuccess:
                guard let data = result as? Data, let pin = String(data: data, encoding: .utf8) else { return .missing }
                return .pin(pin)
            case errSecItemNotFound:
                return .missing
            default:
                return .cancelled
            }
        }.value
    }

    @discardableResult
    func delete(for accountID: String) -> Bool {
        let status = SecItemDelete(itemQuery(accountID) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private func itemQuery(_ accountID: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: SharedStorage.keychainService,
            kSecAttrAccount as String: SharedStorage.savedProfileBiometricPINAccount(for: accountID),
        ]
        if let group = SharedStorage.keychainAccessGroup { query[kSecAttrAccessGroup as String] = group }
        return query
    }
}
#endif
