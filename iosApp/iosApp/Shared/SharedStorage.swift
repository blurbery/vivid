import Foundation
import OSLog
import Security

private let storageLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.vivid.app", category: "SharedStorage")

/// Storage shared by the apps and the Top Shelf extension: the App Group
/// defaults, the shared Keychain and every key either side reads. Installed
/// apps already hold values under these names, so none of them may change.
enum SharedStorage {
    static let appGroupIdentifier = "group.com.blurbery.vivid"
    static let keychainService = "com.blurbery.vivid"
    static let sharedKeychainGroup = "com.blurbery.vivid.shared"

    static let accountCredentialAudience: KeychainAudience = .currentUser

    static let mirroredAccessTokenAccount = "com.blurbery.vivid.topshelf.accessToken"
    static let mirroredProfileTokenAccount = "com.blurbery.vivid.topshelf.profileToken"
    static let applePushDisplayTokenAccount = "com.blurbery.vivid.push.displayToken"
    static let applePushDisplayTokenExpiresAtKey = "applePush.displayTokenExpiresAt"
    static let applePushDisplayTokenServerIdKey = "applePush.displayTokenServerId"

    static func accessTokenAccount(for serverID: String) -> String { serverAccount(serverID, "accessToken") }
    static func refreshTokenAccount(for serverID: String) -> String { serverAccount(serverID, "refreshToken") }
    static func profileTokenAccount(for serverID: String) -> String { serverAccount(serverID, "profileToken") }
    static func accountEpochAccount(for serverID: String) -> String { serverAccount(serverID, "accountEpoch") }
    /// The Emby or Jellyfin user the stored access token belongs to.
    static func nativeUserIDAccount(for serverID: String) -> String { "vivid.nativeUserID." + serverID }
    /// A saved profile's PIN record. The Top Shelf treats any item here as a
    /// PIN, so the app and the extension must name it the same way.
    static func savedProfilePINAccount(for accountID: String) -> String { "vivid.account." + accountID + ".pin.v1" }
    /// A saved profile's Vivid PIN kept on this device for Face ID or Touch
    /// ID, readable only after that check. Not a PIN record: the name must
    /// not end like one.
    static func savedProfileBiometricPINAccount(for accountID: String) -> String {
        "vivid.account." + accountID + ".biometricPIN.v1"
    }

    private static func serverAccount(_ serverID: String, _ name: String) -> String {
        "com.blurbery.vivid." + serverID + "." + name
    }

    static let serverUrlKey = "serverUrl"
    static let activeServerIdKey = "activeServerId"
    static let profileIdKey = "profileId"
    static let profileLaunchStateKey = "profileLaunchState.v1"
    static let savedAccountsKey = "vivid.accounts.v1"
    static let activeSavedAccountKey = "vivid.activeAccount.v1"
    /// Set while nobody has chosen a profile iCloud brought to a new Apple TV.
    static let restoredUnchosenKey = "vivid.accounts.restoredUnchosen"
    static let topShelfViewingProfilesKey = "vivid.topShelf.viewingProfiles.v1"
    /// Earlier builds kept a count here. It is only named to delete it.
    static let legacyViewingProfileCountsKey = "vivid.viewingProfileCounts.v1"
    static let topShelfLastStatusKey = "topShelf.lastStatus"
    static let topShelfLastRunAtKey = "topShelf.lastRunAt"
    static let appLanguageKey = "vivid.appLanguage.v1"

    /// The App Group defaults, or the standard defaults when the group can't
    /// be opened. Each read makes a new instance.
    static var suite: UserDefaults {
        UserDefaults(suiteName: appGroupIdentifier) ?? .standard
    }

    // MARK: - Configuration from the Info.plist, worked out once

    /// Only an unsigned sideload on a system older than iOS 26 may keep
    /// Keychain items outside the shared group.
    static let allowsAppLocalFallback: Bool = {
        #if os(tvOS) || DEBUG
        return false
        #else
        let channel = Bundle.main.object(forInfoDictionaryKey: "VividBuildChannel") as? String
        let iOS26 = OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)
        return SharedKeychainPolicy.allowsAppLocalFallback(
            buildChannel: channel,
            isOlderThanIOS26: !ProcessInfo.processInfo.isOperatingSystemAtLeast(iOS26)
        )
        #endif
    }()

    static let keychainAccessGroup: String? = {
        let value = Bundle.main.object(forInfoDictionaryKey: "VividKeychainAccessGroup") as? String
        let group = SharedKeychainPolicy.acceptedAccessGroup(value, allowsBareGroup: allowsAppLocalFallback)
        if group == nil {
            storageLog.error("The Info.plist has no usable shared Keychain access group")
        }
        return group
    }()

    static let usesUserIndependentKeychain: Bool = {
        switch Bundle.main.object(forInfoDictionaryKey: "VividUsesUserIndependentKeychain") {
        case let flag as Bool: return flag
        case let text as String: return ["1", "true", "yes"].contains(text.lowercased())
        default: return false
        }
    }()

    /// The team prefix older builds put in front of the bundle identifier to
    /// form their Keychain group.
    static let legacyTeamPrefix: String? = {
        guard let prefix = SharedKeychainPolicy.legacyTeamPrefix(forAccessGroup: keychainAccessGroup) else {
            storageLog.error("No legacy team prefix can be derived from the shared Keychain access group")
            return nil
        }
        return prefix
    }()
}

/// The rules behind the shared Keychain configuration, kept apart from the
/// Info.plist so they can be checked directly.
enum SharedKeychainPolicy {
    private static let sharedGroupSuffix = "." + SharedStorage.sharedKeychainGroup

    static func allowsAppLocalFallback(buildChannel: String?, isOlderThanIOS26: Bool) -> Bool {
        buildChannel?.trimmingCharacters(in: .whitespacesAndNewlines) == "sideload" && isOlderThanIOS26
    }

    /// A team-prefixed shared group, or the bare group an unsigned archive
    /// carries when that is allowed.
    static func acceptedAccessGroup(_ value: String?, allowsBareGroup: Bool) -> String? {
        guard let value else { return nil }
        if value.hasSuffix(sharedGroupSuffix) { return value }
        if allowsBareGroup, value == SharedStorage.sharedKeychainGroup { return value }
        return nil
    }

    static func legacyTeamPrefix(forAccessGroup group: String?) -> String? {
        guard let group, group.hasSuffix(sharedGroupSuffix) else { return nil }
        return String(group.dropLast(sharedGroupSuffix.count)) + "."
    }
}

/// Reads prefer the App Group and fall back to the standard defaults; writes
/// go to both.
///
/// `@unchecked Sendable` only because the SDK doesn't mark `UserDefaults`
/// `Sendable`. It's documented as thread-safe, and both stores are constants.
struct SharedDefaults: @unchecked Sendable {
    static let shared = SharedDefaults()

    let suite: UserDefaults
    private let standard: UserDefaults

    init(suite: UserDefaults = SharedStorage.suite, standard: UserDefaults = .standard) {
        self.suite = suite
        self.standard = standard
    }

    func string(forKey key: String) -> String? {
        suite.string(forKey: key) ?? standard.string(forKey: key)
    }

    func data(forKey key: String) -> Data? {
        suite.data(forKey: key) ?? standard.data(forKey: key)
    }

    func bool(forKey key: String) -> Bool {
        suite.object(forKey: key) != nil ? suite.bool(forKey: key) : standard.bool(forKey: key)
    }

    func containsObject(forKey key: String) -> Bool {
        suite.object(forKey: key) != nil || standard.object(forKey: key) != nil
    }

    func set(_ value: String?, forKey key: String) {
        guard let value else {
            removeObject(forKey: key)
            return
        }
        suite.set(value, forKey: key)
        standard.set(value, forKey: key)
    }

    func set(_ value: Data, forKey key: String) {
        suite.set(value, forKey: key)
        standard.set(value, forKey: key)
    }

    func set(_ value: Bool, forKey key: String) {
        suite.set(value, forKey: key)
        standard.set(value, forKey: key)
    }

    func removeObject(forKey key: String) {
        suite.removeObject(forKey: key)
        standard.removeObject(forKey: key)
    }
}

/// A Keychain read that failed for a reason other than a missing item.
struct KeychainReadFailure: Error, Equatable {
    let status: OSStatus

    /// The Keychain is briefly unavailable, for example before first unlock.
    var isTemporary: Bool {
        status == errSecInteractionNotAllowed || status == errSecNotAvailable
    }

    /// Runs `operation` up to three times while it fails with a temporary
    /// status, waiting between attempts. Any other error ends it at once.
    static func retryTemporaryRead<Value>(
        wait: () async throws -> Void = { try await Task.sleep(for: .milliseconds(250)) },
        operation: () async throws -> Value
    ) async throws -> Value {
        var attempt = 1
        while true {
            try Task.checkCancellation()
            do {
                return try await operation()
            } catch let failure as KeychainReadFailure where failure.isTemporary && attempt < 3 {
                try await wait()
                attempt += 1
            }
        }
    }
}

/// Generic-password items under one service. Items don't sync.
struct SharedKeychain {
    let service: String
    let accessGroup: String?
    let audience: KeychainAudience
    let usesUserIndependentKeychain: Bool
    let allowsAppLocalFallback: Bool
    private let addItem: (([String: Any]) -> OSStatus)?
    private let moveItem: (([String: Any], [String: Any]) -> OSStatus)?
    private let readAttributes: (([String: Any]) -> (OSStatus, [String: Any]?))?
    private let readItem: (([String: Any]) -> (OSStatus, Data?))?
    private let removeItem: (([String: Any]) -> OSStatus)?
    private let writeItem: (([String: Any]) -> OSStatus)?

    init(
        service: String = SharedStorage.keychainService,
        accessGroup: String? = SharedStorage.keychainAccessGroup,
        audience: KeychainAudience = .currentUser,
        usesUserIndependentKeychain: Bool = SharedStorage.usesUserIndependentKeychain,
        allowsAppLocalFallback: Bool = SharedStorage.allowsAppLocalFallback,
        addItem: (([String: Any]) -> OSStatus)? = nil,
        moveItem: (([String: Any], [String: Any]) -> OSStatus)? = nil,
        readAttributes: (([String: Any]) -> (OSStatus, [String: Any]?))? = nil,
        readItem: (([String: Any]) -> (OSStatus, Data?))? = nil,
        removeItem: (([String: Any]) -> OSStatus)? = nil,
        writeItem: (([String: Any]) -> OSStatus)? = nil
    ) {
        self.service = service
        self.accessGroup = accessGroup
        self.audience = audience
        self.usesUserIndependentKeychain = usesUserIndependentKeychain
        self.allowsAppLocalFallback = allowsAppLocalFallback
        self.addItem = addItem
        self.moveItem = moveItem
        self.readAttributes = readAttributes
        self.readItem = readItem
        self.removeItem = removeItem
        self.writeItem = writeItem
    }

    func withAudience(_ audience: KeychainAudience) -> SharedKeychain {
        SharedKeychain(
            service: service,
            accessGroup: accessGroup,
            audience: audience,
            usesUserIndependentKeychain: usesUserIndependentKeychain,
            allowsAppLocalFallback: allowsAppLocalFallback,
            addItem: addItem,
            moveItem: moveItem,
            readAttributes: readAttributes,
            readItem: readItem,
            removeItem: removeItem,
            writeItem: writeItem
        )
    }

    @discardableResult
    func set(_ value: String, for account: String) -> Bool {
        set(value, for: account, replacing: nil)
    }

    /// Write the replacement marker in the same Keychain operation as the
    /// credential. A restart can then recognise it even with old defaults.
    func set(_ value: String, for account: String, replacing retirement: String?) -> Bool {
        guard let data = value.data(using: .utf8) else {
            storageLog.error("Keychain value for \(account, privacy: .public) is not UTF-8")
            return false
        }
        let status = write(data, account: account, group: accessGroup, replacing: retirement)
        if status == errSecSuccess { return true }
        if fallbackApplies(to: status) {
            let local = write(data, account: account, group: nil, replacing: retirement)
            if local == errSecSuccess {
                storageLog.notice("Stored an item in the app's own Keychain")
                return true
            }
            storageLog.error("App Keychain write failed: \(local, privacy: .public)")
            return false
        }
        storageLog.error("Keychain write for \(account, privacy: .public) failed: \(status, privacy: .public)")
        return false
    }

    func get(_ account: String) -> String? {
        try? getChecked(account)
    }

    /// Nil only when the item doesn't exist. Every other failure throws.
    func getChecked(_ account: String) throws -> String? {
        var searched = Set<String>()
        return try getChecked(account, searched: &searched)
    }

    /// The same read, for work that asks for one item several times.
    /// `searched` names the items whose older places were all searched and
    /// held nothing, so that work doesn't search them again. The item's own
    /// place is always read, and a failed search is never recorded. Start
    /// with an empty set each time, so an item that turns up in an older
    /// place later is still found.
    func getChecked(_ account: String, searched: inout Set<String>) throws -> String? {
        let (status, value) = read(account, group: accessGroup)
        if status == errSecSuccess { return value }
        if fallbackApplies(to: status) {
            let (localStatus, localValue) = read(account, group: nil)
            switch localStatus {
            case errSecSuccess: return localValue
            case errSecItemNotFound: return nil
            default:
                storageLog.error("App Keychain read failed: \(localStatus, privacy: .public)")
                throw KeychainReadFailure(status: localStatus)
            }
        }
        guard status == errSecItemNotFound else { throw KeychainReadFailure(status: status) }
        guard !searched.contains(account) else { return nil }
        let migrated = try migrateFromLegacyLocation(account)
        if migrated == nil { searched.insert(account) }
        return migrated
    }

    @discardableResult
    func delete(_ account: String) -> Bool {
        // The delete below can't tell when the app may not use the shared group,
        // where a copy could remain. Find that out before removing anything.
        if accessGroup != nil, !allowsAppLocalFallback, read(account, group: accessGroup).0 == errSecMissingEntitlement {
            storageLog.error("Keychain delete for \(account, privacy: .public) can't use the shared group")
            return false
        }
        // Without a group, one delete covers every group the app can use, so no
        // older copy is left to come back at a later read. There is no second
        // step to fail once the item is gone.
        let status = deleteItem(account, group: nil)
        if status == errSecSuccess || status == errSecItemNotFound { return true }
        storageLog.error("Keychain delete for \(account, privacy: .public) failed: \(status, privacy: .public)")
        return false
    }

    /// Removes every item of this service from each place this keychain may
    /// have used. False when any of them failed. A group the app can't use
    /// isn't a failure: nothing in it can be read either.
    @discardableResult
    func deleteAllItems() -> Bool {
        var groups: [String?] = [accessGroup]
        if accessGroup != nil { groups += legacyGroups }
        if allowsAppLocalFallback { groups.append(nil) }
        var visited: [String?] = []
        var succeeded = true
        for group in groups where !visited.contains(group) {
            visited.append(group)
            let status = SecItemDelete(baseQuery(group: group) as CFDictionary)
            if [errSecSuccess, errSecItemNotFound, errSecMissingEntitlement].contains(status) { continue }
            storageLog.error("Keychain clean-up failed: \(status, privacy: .public)")
            succeeded = false
        }
        return succeeded
    }

    // MARK: - Private

    /// The older places an item may still be: no group, then the team-prefixed
    /// bundle group earlier builds used.
    private var legacyGroups: [String?] {
        var groups: [String?] = [nil]
        if let prefix = SharedStorage.legacyTeamPrefix, let bundleID = Bundle.main.bundleIdentifier {
            groups.append(prefix + bundleID)
        }
        return groups
    }

    private func fallbackApplies(to status: OSStatus) -> Bool {
        allowsAppLocalFallback && accessGroup != nil && status == errSecMissingEntitlement
    }

    private func migrateFromLegacyLocation(_ account: String) throws -> String? {
        #if os(tvOS)
        // Without the user-independent Keychain, both audiences are one place
        // and there is nothing to move between them.
        if audience == .userIndependent, usesUserIndependentKeychain {
            let personal = withAudience(.currentUser)
            if let value = try personal.getChecked(account) {
                let moved = try addMoved(value, for: account)
                if moved.isSaved { personal.delete(account) }
                return moved.value
            }
        }
        #endif
        guard accessGroup != nil else { return nil }
        for group in legacyGroups {
            let (status, value, oldGroup) = readOlderCopy(account, group: group)
            if status == errSecItemNotFound { continue }
            guard status == errSecSuccess, let value else { throw KeychainReadFailure(status: status) }
            // Already moved, or in a group Vivid can't name: nothing to write.
            guard let oldGroup, oldGroup != accessGroup else { return value }
            // One step, so an item another process deletes meanwhile can't be
            // written back, nor a newer one replaced.
            let moved = moveToOwnGroup(account, from: oldGroup)
            guard [errSecSuccess, errSecItemNotFound, errSecDuplicateItem].contains(moved) else {
                storageLog.error("Keychain move of \(account, privacy: .public) failed: \(moved, privacy: .public)")
                return value
            }
            // The shared group has the answer now, whichever process moved,
            // replaced or deleted the item.
            let (currentStatus, current) = read(account, group: accessGroup)
            if currentStatus == errSecItemNotFound { return nil }
            guard currentStatus == errSecSuccess else {
                // The value was read and moved, so it's known. Failing here
                // would make a PIN look like no PIN.
                if moved == errSecSuccess { return value }
                throw KeychainReadFailure(status: currentStatus)
            }
            return current
        }
        return nil
    }

    private func moveToOwnGroup(_ account: String, from group: String) -> OSStatus {
        guard let accessGroup else { return errSecParam }
        let query = itemQuery(account, group: group)
        let changes: [String: Any] = [
            kSecAttrAccessGroup as String: accessGroup,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        if let moveItem { return moveItem(query, changes) }
        return SecItemUpdate(query as CFDictionary, changes as CFDictionary)
    }

    #if os(tvOS)
    /// Saves a value from the current user's Keychain in the device-wide one,
    /// which an update can't do, without ever replacing one: another process
    /// may have saved a newer one since. Returns the value to use and
    /// whether the item's own place now holds it.
    private func addMoved(_ value: String, for account: String) throws -> (value: String?, isSaved: Bool) {
        var item = itemQuery(account, group: accessGroup)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = (addItem ?? writeItem)?(item) ?? SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let (newerStatus, newer) = read(account, group: accessGroup)
            if newerStatus == errSecItemNotFound { return (nil, false) }
            guard newerStatus == errSecSuccess else { throw KeychainReadFailure(status: newerStatus) }
            return (newer, true)
        }
        if status != errSecSuccess {
            storageLog.error("Keychain move of \(account, privacy: .public) failed: \(status, privacy: .public)")
        }
        return (value, status == errSecSuccess)
    }
    #endif


    private func baseQuery(group: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let group { query[kSecAttrAccessGroup as String] = group }
        #if os(tvOS)
        if audience == .userIndependent, usesUserIndependentKeychain {
            query[kSecUseUserIndependentKeychain as String] = kCFBooleanTrue
        }
        #endif
        return query
    }

    private func itemQuery(_ account: String, group: String?) -> [String: Any] {
        var query = baseQuery(group: group)
        query[kSecAttrAccount as String] = account
        return query
    }

    private func read(_ account: String, group: String?) -> (OSStatus, String?) {
        var query = itemQuery(account, group: group)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let status: OSStatus
        let data: Data?
        if let readItem {
            (status, data) = readItem(query)
        } else {
            var result: CFTypeRef?
            status = SecItemCopyMatching(query as CFDictionary, &result)
            data = result as? Data
        }
        guard status == errSecSuccess else { return (status, nil) }
        guard let data, let value = String(data: data, encoding: .utf8) else { return (errSecDecode, nil) }
        return (errSecSuccess, value)
    }

    /// Reads an item with the group it is really in, which a read without a
    /// group doesn't otherwise tell. Both come from one read, so they always
    /// belong to the same item.
    private func readOlderCopy(_ account: String, group: String?) -> (OSStatus, String?, group: String?) {
        var query = itemQuery(account, group: group)
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let status: OSStatus
        let item: [String: Any]?
        if let readAttributes {
            (status, item) = readAttributes(query)
        } else if let readItem {
            let (readStatus, data) = readItem(query)
            (status, item) = (readStatus, data.map { [kSecValueData as String: $0] })
        } else {
            var result: CFTypeRef?
            status = SecItemCopyMatching(query as CFDictionary, &result)
            item = result as? [String: Any]
        }
        guard status == errSecSuccess else { return (status, nil, nil) }
        guard let data = item?[kSecValueData as String] as? Data, let value = String(data: data, encoding: .utf8) else {
            return (errSecDecode, nil, nil)
        }
        return (errSecSuccess, value, item?[kSecAttrAccessGroup as String] as? String ?? group)
    }

    func matchesReplacement(_ retirement: String, for account: String) throws -> Bool {
        func attributes(group: String?) -> (OSStatus, Data?) {
            var query = itemQuery(account, group: group)
            query[kSecReturnAttributes as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            let attributes = result as? [String: Any]
            return (status, attributes?[kSecAttrGeneric as String] as? Data)
        }
        var result = attributes(group: accessGroup)
        if fallbackApplies(to: result.0) { result = attributes(group: nil) }
        guard result.0 == errSecSuccess else { throw KeychainReadFailure(status: result.0) }
        return result.1 == Data(("vivid.replacement." + retirement).utf8)
    }

    private func write(_ data: Data, account: String, group: String?, replacing retirement: String?) -> OSStatus {
        let query = itemQuery(account, group: group)
        var attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        if let retirement {
            attributes[kSecAttrGeneric as String] = Data(("vivid.replacement." + retirement).utf8)
        }
        if let writeItem { return writeItem(query.merging(attributes) { _, new in new }) }
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        return SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
    }

    private func deleteItem(_ account: String, group: String?) -> OSStatus {
        let query = itemQuery(account, group: group)
        if let removeItem { return removeItem(query) }
        return SecItemDelete(query as CFDictionary)
    }
}

/// A clean install must not pick up Keychain items left by an earlier install,
/// because the Keychain outlives the app.
enum FreshInstallLocalData {
    private static let installationMarkerKey = "vivid.installationMarker.v1"
    /// The marker from before the first clear until it succeeds, so one that
    /// failed or was cut off is tried again.
    private static let clearingPending = "clearing"
    private static let earlierInstallKeys: Set<String> = [
        "serverUrl", "activeServerId", "profileId", "vivid.accounts.v1", "vivid.didCompleteProviderSetup",
    ]

    /// Why launch has to stop. Opening Vivid again is the way on from both.
    enum LaunchStop: Error {
        /// Vivid's settings are on disk but don't load, or a new marker
        /// doesn't read back. Nothing was cleared.
        case settingsUnreadable
        /// A new install couldn't clear an earlier one's Keychain items.
        case oldLoginsNotCleared
    }

    /// Nil when launch can go on. Worked out once: everything that loaded its settings at launch holds
    /// empty ones by then, so only opening Vivid again puts it right.
    private static let launchStop: LaunchStop? = {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let file = "Preferences/\(Bundle.main.bundleIdentifier ?? "").plist"
        return prepare(defaults: .standard, appGroup: SharedStorage.suite, settingsFile: library.appendingPathComponent(file)) {
            // Never Apple TV's device-wide Keychain. Its other users may still
            // need it, and one user's settings can't show that they don't.
            SharedKeychain(audience: .currentUser).deleteAllItems()
        }
    }()

    static var settingsAreReadable: Bool { launchStop == nil }

    /// Call before anything reads a credential.
    static func prepare() { _ = launchStop }

    static func requireReadableSettings() throws {
        if let launchStop { throw launchStop }
    }

    /// Clears the Keychain only for an install that is certainly new. Settings
    /// that read as empty are not proof, because the system can fail to load
    /// them, so the file itself is checked too. When in doubt nothing is
    /// deleted, and no marker is written over settings that couldn't be read.
    static func prepare(defaults: UserDefaults, appGroup: UserDefaults, settingsFile: URL, clearKeychain: () -> Bool) -> LaunchStop? {
        let saved = defaults.string(forKey: installationMarkerKey)
        guard saved == nil || saved == clearingPending else { return nil }
        let isRetry = saved == clearingPending
        var isNewInstall = isRetry
        if !isRetry, !holdsVividSettings(defaults.dictionaryRepresentation()) {
            guard fileHoldsNoVividSettings(settingsFile) else {
                storageLog.error("The saved settings can't be read, so nothing is cleared")
                return .settingsUnreadable
            }
            isNewInstall = true
        }
        // The Top Shelf can save its own status in the App Group before the
        // app first opens. Only the app saves these. Before a retry they mean
        // that an older version let someone sign in, so nothing is cleared.
        if earlierInstallKeys.contains(where: { defaults.object(forKey: $0) != nil || appGroup.object(forKey: $0) != nil }) {
            isNewInstall = false
        }
        // The one retry is used up as it starts, so an old login that can't be
        // deleted never keeps Vivid from opening.
        let marker = isNewInstall && !isRetry ? clearingPending : UUID().uuidString
        defaults.set(marker, forKey: installationMarkerKey)
        // Only this process's view: it doesn't show that the marker is on disk.
        guard defaults.string(forKey: installationMarkerKey) == marker else {
            storageLog.error("The new marker doesn't read back, so nothing is cleared")
            return .settingsUnreadable
        }
        guard isNewInstall else { return nil }
        let cleared = clearKeychain()
        if isRetry { return nil }
        // When it failed launch stops, so no one signs in before the retry.
        if cleared { defaults.set(UUID().uuidString, forKey: installationMarkerKey) }
        return cleared ? nil : .oldLoginsNotCleared
    }

    private static func holdsVividSettings(_ settings: [String: Any]) -> Bool {
        settings.keys.contains { $0.hasPrefix("vivid.") || earlierInstallKeys.contains($0) }
    }

    /// True when there is no file, or one the system made with only its own
    /// settings. A file that can't be read might hold anything.
    private static func fileHoldsNoVividSettings(_ file: URL) -> Bool {
        do {
            let settings = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
            return (settings as? [String: Any]).map { !holdsVividSettings($0) } ?? false
        } catch {
            return (error as? CocoaError)?.code == .fileReadNoSuchFile
        }
    }
}
