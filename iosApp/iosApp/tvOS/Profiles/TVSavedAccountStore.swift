#if os(tvOS) || os(iOS)
import Foundation
import CryptoKit
#if os(tvOS)
import TVServices
#endif

/// The saved profiles on this device (or this native Apple TV user): their
/// list, the active one, their sessions and PINs in the Keychain, signing in,
/// switching, signing out and deleting, and the hooks iCloud sync uses.
@Observable
@MainActor
final class TVSavedAccountStore {
    static let shared = TVSavedAccountStore()

    private(set) var accounts: [TVSavedAccount] = []
    /// Set while a Settings Profiles page is arranging profiles, so every
    /// iCloud check holds off and can't reorder the list under the draft.
    @ObservationIgnored var isArrangingProfiles = false
    private(set) var activeID: String? {
        didSet {
            // A saved profile on the chosen server is in use, so the note has
            // done its job. Later sign-outs and deletions sync as before.
            if let chosenServerID, activeAccount?.serverID == chosenServerID { self.chosenServerID = nil }
        }
    }
    var showsSelector = false {
        didSet {
            #if os(iOS)
            // Showing it, or choosing a profile, ends any wait for a video.
            selectorWaitsForVideo = false
            selectorKeepsVideo = false
            // Only Apple TV plays the animation, and its page clears this as
            // it ends. Left set here, it kept device handoff off.
            if !showsSelector { showsAnimation = false }
            #endif
        }
    }
    #if os(iOS)
    /// Who's watching is due after time away, and shows as soon as the video
    /// open in the player closes. Kept in memory only: a relaunch asks anyway.
    private(set) var selectorWaitsForVideo = false
    /// Who's watching is showing while a video allowed to carry on plays in
    /// the Picture in Picture window, whose player may come back over it.
    private(set) var selectorKeepsVideo = false
    #endif
    /// Who's watching is showing, or is due once the open video closes.
    /// Nothing that opens a title or a page may act until it's answered.
    var selectionIsPending: Bool {
        #if os(iOS)
        showsSelector || selectorWaitsForVideo
        #else
        showsSelector
        #endif
    }
    var showsAnimation = false
    /// Always Ask Who's Watching in Settings > Profiles: every return to Vivid
    /// asks, however short the time away, except to a page in `signInPages`.
    /// Off until turned on, and kept on this device only, as iCloud leaves it
    /// alone.
    var alwaysAsks: Bool {
        didSet {
            guard alwaysAsks != oldValue else { return }
            defaults.set(alwaysAsks ? "1" : "0", forKey: alwaysAsksKey)
        }
    }
    /// The pages with a sign-in on them. Asking would close one
    /// that was only left to approve its code or to copy a password.
    @ObservationIgnored private var signInPages: Set<UUID> = []
    /// Who's watching came due after the switch under way began, so the
    /// switch leaves it showing.
    @ObservationIgnored private var askedWhileSwitching = false
    /// A profile has been chosen, and the one before is still being saved. The
    /// switch hasn't begun, but the choice has been made.
    @ObservationIgnored private var hasChosen = false
    private(set) var busy = false
    /// The server is being asked about a username and password, and nothing
    /// has changed yet. The page with the form stays up meanwhile, or a
    /// refused sign-in would take what was typed, and its reason, with it.
    private(set) var isCheckingSignIn = false
    /// Busy with what a page can't stay up through.
    var replacesPages: Bool { busy && !isCheckingSignIn }
    @ObservationIgnored private var signInCheck: Task<(VerifiedServerLogin, String), any Error>?
    private(set) var pendingProfileChoice: PendingSiloProfileChoice?
    /// The server the person last chose from server setup or the server list
    /// (see ``VividCloudRestorePolicy``), until a saved profile on it is
    /// active. Never saved, so a relaunch restores the active saved profile as
    /// before.
    private var chosenServerID: String?
    /// Set when a new install's first launch stopped waiting for iCloud and
    /// showed setup (see ``VividCloudAccountSync/synchronizeForFirstLaunch(router:limit:)``).
    /// Until the person signs in, sync still imports saved profiles but
    /// neither chooses one nor restores its session: either would rebuild
    /// the setup screen under them and lose what they typed. Never saved, so
    /// the next launch restores as before. Only iCloud sync and
    /// ``resumeCloudRestore()`` change it.
    var holdsCloudRestore = false
    /// A sync is restoring the active saved profile's session.
    private(set) var isRestoringCloudSession = false
    /// A sync is signing out of a session whose saved profile was deleted or
    /// signed out elsewhere. A capture would save that profile again.
    /// A profile chosen meanwhile waits for it.
    @ObservationIgnored private(set) var endingCloudSession: Task<Void, Never>?
    private(set) var contentRevision = UUID()
    /// Changes when a sync ends the session in use, whose video can't carry
    /// on for whoever comes next. The root view closes it.
    private(set) var lostSessionRevision = 0
    /// The user last read for a credential generation, so leaving a profile
    /// can save it without waiting for its server.
    private var capturedUser: (identity: RefreshAccountIdentity, user: UserInfo)?
    /// Saved profiles per device, or per native Apple TV user.
    static let maximumAccounts = 8
    var canAddAccount: Bool {
        accounts.count < Self.maximumAccounts
    }
    var error: String?
    /// The access token of the last session `authenticate` saved or made
    /// active, including one it then failed to finish with.
    @ObservationIgnored private var keptAccessToken: String?
    /// The saved profile whose PIN was just entered, until it is selected.
    private var unlockedID: String?
    private let defaults: SharedDefaults
    private let keychain: SharedKeychain
    /// Sessions and PINs whose deletion Keychain refused, tried again at
    /// launch and on each iCloud sync.
    private let pendingDeletions: PendingCredentialDeletions
    private let collaborators: Collaborators
    private let listKey = SharedStorage.savedAccountsKey
    private let activeKey = SharedStorage.activeSavedAccountKey
    private let modificationDatesKey = "vivid.accountModificationDates.v1"
    private let backgroundedAtKey = "vivid.accounts.backgroundedAt"
    private let unchosenKey = SharedStorage.restoredUnchosenKey
    private let alwaysAsksKey = "vivid.accounts.alwaysAsks.v1"
    /// When each saved profile last changed on this device, which decides
    /// whether an iCloud copy is newer.
    private var modificationDates: [String: Date] = [:]
    private let fieldChangesKey = "vivid.accountFieldChanges.v1"
    /// How recent each saved profile's PIN and server name are. A profile
    /// without an entry hasn't changed since these were kept, so neither has
    /// a known edit, and both can be as recent as the profile.
    private var fieldChanges: [String: VividCloudFieldChanges] = [:]

    /// The shared services most of the saved-profile rules below call,
    /// besides the store's own defaults and Keychain, so a test can stand in
    /// for them. ``live`` calls exactly what those rules called before this
    /// existed. These still call the shared services directly, so a test
    /// must not run them: restoring the saved session at launch, signing in,
    /// switching, capturing the live session, the Silo viewing profile's
    /// target and committing its choice, saving the profile order, signing
    /// out and deleting.
    struct Collaborators: Sendable {
        var activeServerID: @MainActor @Sendable () -> String?
        /// The server user the live session on a server belongs to, when
        /// it's known (see ``VividCacheScope/accountID(for:)``).
        var liveUserID: @MainActor @Sendable (_ serverID: String) -> String?
        var serverEntry: @MainActor @Sendable (_ serverID: String) -> ServerEntry?
        var saveServer: @MainActor @Sendable (ServerEntry) -> ServerEntry?
        var restoreServer: @MainActor @Sendable (_ serverID: String) -> Void
        var adoptNewerAddresses: @MainActor @Sendable (ServerEntry) -> Void
        var removeServer: @MainActor @Sendable (_ serverID: String) async -> Bool
        var isLoggedIn: @MainActor @Sendable () -> Bool
        var signOut: @MainActor @Sendable () async -> Bool
        var restoreSession: @MainActor @Sendable (TVSavedAccountSession, _ serverID: String, _ accountID: String) async throws -> Void
        var resetLaunchBehavior: @MainActor @Sendable () -> Void
        var signedInAfterDeletion: @MainActor @Sendable (_ identity: String, VividCloudAccountVault) -> Bool
        var pendingProfileDeletions: @MainActor @Sendable () -> [String: VividCloudAccountTombstone]
        var noteExplicitAuthentication: @MainActor @Sendable (TVSavedAccount) -> Void
        var synchronize: @MainActor @Sendable () async -> Void
        /// Clears what this device keeps for a deleted profile. Only the
        /// last step, the Home cache, can fail.
        var deleteLocalData: @MainActor @Sendable (TVSavedAccount) async throws -> Void
        /// Tells Top Shelf, or the Home Screen widgets and Spotlight, that
        /// who's watching may have changed.
        var savedProfilesDidChange: @MainActor @Sendable () -> Void
        /// Ends the video in the Picture in Picture window and waits, for a
        /// short time at most, for its last report.
        var endPictureInPicture: @MainActor @Sendable () async -> Void = {}

        static let live = Collaborators(
            activeServerID: { ServerRegistry.shared.activeServerId },
            liveUserID: { VividCacheScope.accountID(for: $0) },
            serverEntry: { ServerRegistry.shared.entry(with: $0) },
            saveServer: { ServerRegistry.shared.addOrUpdate($0) },
            restoreServer: { serverID in _ = ServerRegistry.shared.restoreEntry(forServerID: serverID) },
            adoptNewerAddresses: { server in _ = ServerRegistry.shared.adoptNewerAddresses(from: server) },
            removeServer: { await ServerRegistry.shared.remove(serverId: $0) },
            isLoggedIn: { AuthService.shared.isLoggedIn },
            signOut: { await AuthService.shared.signOut() },
            restoreSession: { session, serverID, accountID in
                try await AuthService.shared.restoreTVAccount(session, serverID: serverID, accountID: accountID)
            },
            resetLaunchBehavior: { ProfileLaunchPreferences.shared.behavior = .automatic },
            signedInAfterDeletion: { VividCloudAccountSync.shared.signedInAfterDeletion($0, in: $1) },
            pendingProfileDeletions: { VividCloudAccountSync.shared.pendingProfileDeletions() },
            noteExplicitAuthentication: { VividCloudAccountSync.shared.noteExplicitAuthentication($0) },
            synchronize: { await VividCloudAccountSync.shared.synchronize() },
            deleteLocalData: { account in
                CalendarStore.deleteSavedData(serverID: account.serverID, accountID: account.userID)
                #if os(iOS)
                EpisodeAirNotifications.removePreference(serverID: account.serverID, profileID: account.profile?.id ?? account.siloProfileID ?? "")
                #endif
                await TVPosterWallStore.delete(for: account)
                try await TVHomeMetadataCache.shared.deleteAccountCache(account)
            },
            savedProfilesDidChange: {
                #if os(tvOS)
                TVTopShelfContentProvider.topShelfContentDidChange()
                #else
                HomeScreenSurfaces.viewerMayHaveChanged()
                #endif
            },
            endPictureInPicture: { await PlayerIdentityBoundary.endPictureInPictureAfterLastReport() }
        )
    }

    init(defaults: SharedDefaults = .shared,
         keychain: SharedKeychain = SharedKeychain(audience: .currentUser),
         collaborators: Collaborators = .live,
         settingsAreReadable: Bool = FreshInstallLocalData.settingsAreReadable) {
        self.defaults = defaults
        self.keychain = keychain
        pendingDeletions = PendingCredentialDeletions(defaults: defaults, keychain: keychain)
        self.collaborators = collaborators
        alwaysAsks = defaults.string(forKey: alwaysAsksKey) == "1"
        // The App Group can load when the app's own settings don't. Launch
        // stops then, and nothing may be saved over them before it does.
        if settingsAreReadable { pendingDeletions.retry() }
        if let data = defaults.data(forKey: listKey),
           let values = try? JSONDecoder().decode([TVSavedAccount].self, from: data) {
            accounts = values
        }
        if let data = defaults.data(forKey: modificationDatesKey),
           let values = try? JSONDecoder().decode([String: Date].self, from: data) {
            modificationDates = values
        }
        fieldChanges = savedFieldChanges
        activeID = defaults.string(forKey: activeKey)
        // Profiles saved before change dates were kept count as changed now.
        let undated = accounts.filter { modificationDates[$0.id] == nil }
        guard settingsAreReadable, !undated.isEmpty else { return }
        let now = Date()
        for account in undated { modificationDates[account.id] = now }
        persist()
    }

    var activeAccount: TVSavedAccount? { accounts.first { $0.id == activeID } }

    private func accountIndex(_ id: String) -> Int? { accounts.firstIndex { $0.id == id } }

    // MARK: Chosen server and first-launch hold

    /// The person chose the registry's active server, to sign in to or to use.
    func noteChosenServer() {
        let server = collaborators.activeServerID()
        // The active saved profile is already on it, so there's nothing for
        // sync to keep, and a note left set would outlive a later sign-out.
        chosenServerID = activeAccount?.serverID == server ? nil : server
    }

    /// A saved profile is signed in, so sync may choose and restore saved
    /// profiles again.
    func resumeCloudRestore() {
        holdsCloudRestore = false
    }

    private var keepsChosenServer: Bool {
        VividCloudRestorePolicy.keepsChosenServer(chosenServerID: chosenServerID,
                                                  activeServerID: collaborators.activeServerID(),
                                                  activeAccountServerID: activeAccount?.serverID)
    }

    // MARK: Storage

    private func sessionKey(_ id: String) -> String { "vivid.account.\(id).session.v1" }
    private func pinKey(_ id: String) -> String { SharedStorage.savedProfilePINAccount(for: id) }

    private func saveSession(_ session: TVSavedAccountSession, id: String) throws {
        guard writeJSON(session, to: sessionKey(id)) else { throw ServerRegistryError.persistenceFailed }
    }

    private func session(_ id: String) -> TVSavedAccountSession? {
        readJSON(TVSavedAccountSession.self, from: sessionKey(id))
    }

    /// A saved profile's stored session, read only, so Search can look in
    /// its library without switching to it.
    func savedSession(for account: TVSavedAccount) -> TVSavedAccountSession? {
        session(account.id)
    }

    /// Keychain items hold their JSON as a UTF-8 string.
    private func readJSON<Value: Decodable>(_ type: Value.Type, from key: String) -> Value? {
        guard let string = stored(key), let data = string.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func writeJSON<Value: Encodable>(_ value: Value, to key: String) -> Bool {
        guard let data = try? JSONEncoder().encode(value),
              let string = String(data: data, encoding: .utf8) else { return false }
        return save(string, to: key)
    }

    /// A session or PIN item's value. One still waiting to be deleted reads
    /// as missing, so a credential another device removed is never used.
    private func stored(_ key: String) -> String? {
        pendingDeletions.usable(key)
    }

    private func save(_ value: String, to key: String) -> Bool {
        pendingDeletions.save(value, for: key)
    }

    /// Deletes an item for a change that has already happened elsewhere, so
    /// it can't be refused. A failed deletion is remembered and retried.
    private func remove(_ key: String) {
        pendingDeletions.delete(key)
    }

    private var savedFieldChanges: [String: VividCloudFieldChanges] {
        defaults.data(forKey: fieldChangesKey)
            .flatMap { try? JSONDecoder().decode([String: VividCloudFieldChanges].self, from: $0) } ?? [:]
    }

    private func persist() {
        // JSON object order can differ even when the saved profiles haven't changed.
        if defaults.string(forKey: activeKey) == activeID,
           let list = defaults.data(forKey: listKey),
           let dates = defaults.data(forKey: modificationDatesKey),
           (try? JSONDecoder().decode([TVSavedAccount].self, from: list)) == accounts,
           (try? JSONDecoder().decode([String: Date].self, from: dates)) == modificationDates,
           savedFieldChanges == fieldChanges { return }

        if let data = try? JSONEncoder().encode(accounts) { defaults.set(data, forKey: listKey) }
        if let data = try? JSONEncoder().encode(modificationDates) {
            defaults.set(data, forKey: modificationDatesKey)
        }
        if let data = try? JSONEncoder().encode(fieldChanges) { defaults.set(data, forKey: fieldChangesKey) }
        defaults.set(activeID, forKey: activeKey)
        collaborators.savedProfilesDidChange()
    }

    /// The PIN and server name keep their own dates: a new sign-in or a
    /// renewed session doesn't make them any newer.
    private func markAccountChanged(_ id: String, at date: Date = Date()) {
        fieldChanges[id] = currentFieldChanges(id)
        modificationDates[id] = date
    }

    /// A profile just added here has set neither, so any edit made on another
    /// device for the same sign-in is newer.
    private func currentFieldChanges(_ id: String) -> VividCloudFieldChanges {
        if let changes = fieldChanges[id] { return changes }
        let changed = modificationDates[id] ?? .distantPast
        return VividCloudFieldChanges(pin: .inherited(changed), serverName: .inherited(changed))
    }

    /// Saves a local change to one profile's PIN or server name and shares
    /// it through iCloud.
    private func commitChange(to id: String, _ field: WritableKeyPath<VividCloudFieldChanges, VividCloudFieldChange>) {
        markAccountChanged(id)
        var changes = currentFieldChanges(id)
        changes[keyPath: field] = .edit(after: changes[keyPath: field])
        fieldChanges[id] = changes
        persist()
        Task { await collaborators.synchronize() }
    }

    // MARK: PIN

    private struct PINRecord: Codable {
        let salt: String
        let digest: String
        var failures: Int = 0
        var blockedUntil: Date?
    }

    private static let pinAttemptsBeforeBlock = 5
    private static let pinBlockDuration: TimeInterval = 30

    private static func pinDigest(salt: String, pin: String) -> String {
        SHA256.hash(data: Data((salt + pin).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Changes whenever a PIN kept for Face ID or Touch ID may have been
    /// saved or removed, so Settings reads the switch again.
    private(set) var biometricUnlockRevision = 0

    /// Whether a PIN record from iCloud holds another PIN than the one here.
    /// Records also count wrong tries, so only the PIN's own fields compare.
    nonisolated static func pinChanged(from current: String?, to incoming: String?) -> Bool {
        func identity(_ raw: String?) -> [String]? {
            guard let data = raw?.data(using: .utf8),
                  let record = try? JSONDecoder().decode(PINRecord.self, from: data) else { return nil }
            return [record.salt, record.digest]
        }
        return identity(current) != identity(incoming)
    }

    func hasPIN(_ id: String) -> Bool {
        accounts.first { $0.id == id }?.pinEnabled == true || stored(pinKey(id)) != nil
    }

    /// `hasPIN`, but nil when the Keychain can't say whether there is one.
    func knownPIN(_ id: String) -> Bool? {
        if accounts.first(where: { $0.id == id })?.pinEnabled == true { return true }
        do {
            return try pendingDeletions.usableChecked(pinKey(id)) != nil
        } catch {
            return nil
        }
    }

    func needsLogin(_ account: TVSavedAccount) -> Bool { account.requiresLogin || session(account.id) == nil }

    /// Only the signed-in active profile can change its own PIN.
    private func canChangePIN(of id: String) -> Bool {
        activeID == id && !showsSelector && collaborators.isLoggedIn()
    }

    func setPIN(_ pin: String, accountID: String) -> Bool {
        guard canChangePIN(of: accountID) else { return false }
        guard pin.count == 4, pin.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            error = String(localized: "Enter exactly four digits."); return false
        }
        let salt = UUID().uuidString
        let record = PINRecord(salt: salt, digest: Self.pinDigest(salt: salt, pin: pin))
        guard writeJSON(record, to: pinKey(accountID)) else {
            error = String(localized: "Couldn’t save the PIN."); return false
        }
        if let index = accountIndex(accountID) { accounts[index].pinEnabled = true }
        #if os(iOS)
        biometricUnlock.pinChanged(for: accountID, to: pin)
        biometricUnlockRevision += 1
        #endif
        commitChange(to: accountID, \.pin)
        return true
    }

    func removePIN(_ id: String) -> Bool {
        guard canChangePIN(of: id), keychain.delete(pinKey(id)) else { return false }
        if let index = accountIndex(id) { accounts[index].pinEnabled = false }
        #if os(iOS)
        biometricUnlock.disable(for: id)
        biometricUnlockRevision += 1
        #endif
        commitChange(to: id, \.pin)
        return true
    }

    /// Checks a PIN. Five wrong tries in a row block the profile for 30
    /// seconds, and the count starts again after the block.
    func unlock(_ id: String, pin: String) -> Bool {
        guard checkPIN(id, pin: pin) == .valid else { return false }
        unlockedID = id
        return true
    }

    /// Checks a PIN and counts a wrong one, without opening the profile.
    /// `error` says why a PIN was refused.
    private func checkPIN(_ id: String, pin: String) -> SavedProfilePINCheck {
        guard var record = readJSON(PINRecord.self, from: pinKey(id)) else { return .unreadable }
        if let until = record.blockedUntil, until > Date() {
            error = String(localized: "Too many attempts. Wait 30 seconds and try again."); return .blocked
        }
        let valid = pin.count == 4 && Self.pinDigest(salt: record.salt, pin: pin) == record.digest
        if valid {
            record.failures = 0
            record.blockedUntil = nil
        } else {
            record.failures += 1
            if record.failures >= Self.pinAttemptsBeforeBlock {
                record.blockedUntil = Date().addingTimeInterval(Self.pinBlockDuration)
                record.failures = 0
            }
        }
        guard writeJSON(record, to: pinKey(id)) else { return .unreadable }
        if valid {
            error = nil
        } else {
            error = String(localized: "Incorrect PIN. Try again.")
        }
        return valid ? .valid : .wrong
    }

    #if os(iOS)
    // MARK: Face ID and Touch ID

    @ObservationIgnored private let biometricUnlock = ProfileBiometricUnlock(vault: KeychainProfileBiometricVault())

    /// The check that opens this profile on this device in place of typing
    /// its Vivid PIN, or nil when that is off or the profile has no PIN.
    func biometricUnlockKind(for id: String) -> PINBiometricKind? {
        hasPIN(id) ? biometricUnlock.enabledKind(for: id) : nil
    }

    /// The check this device offers for a profile with a Vivid PIN.
    var availableBiometricKind: PINBiometricKind? { biometricUnlock.kind }

    /// Turns it on for the signed-in active profile, once its PIN is typed
    /// correctly. A wrong PIN counts towards the block like any other.
    func enableBiometricUnlock(_ id: String, pin: String) -> Bool {
        guard canChangePIN(of: id) else { return false }
        defer { biometricUnlockRevision += 1 }
        return biometricUnlock.enable(for: id, pin: pin) { checkPIN(id, pin: $0) } == .valid
    }

    /// Turns it off. False when the kept PIN couldn't be removed, in which
    /// case it is still on.
    @discardableResult
    func disableBiometricUnlock(_ id: String) -> Bool {
        defer { biometricUnlockRevision += 1 }
        return biometricUnlock.disable(for: id)
    }

    /// Asks for Face ID or Touch ID and opens the profile for `select` when
    /// the PIN kept on this device still matches.
    func unlockWithBiometrics(_ id: String, reason: String) async -> ProfileBiometricUnlock.Unlock {
        let result = await biometricUnlock.unlock(id, reason: reason) { checkPIN(id, pin: $0) }
        if result == .unlocked { unlockedID = id }
        // The kept PIN no longer matched and was removed. The pad says so
        // itself, so the check's "Incorrect PIN" isn't left for the page
        // behind it to show.
        if result == .turnedOff {
            error = nil
            biometricUnlockRevision += 1
        }
        return result
    }
    #endif

    // MARK: Launch and background

    /// Restore only this native user's explicitly selected local account.
    /// Cloud availability must not decide whether an existing user is signed in.
    func restoreLocalSessionForLaunch() async throws {
        guard let account = activeAccount, !account.requiresLogin,
              ServerRegistry.shared.entry(with: account.serverID) != nil else { return }
        let credentials = keychain.withAudience(SharedStorage.accountCredentialAudience)
        if ServerRegistry.shared.activeServerId == account.serverID,
           try credentials.getChecked(TokenStore.accessTokenKey(for: account.serverID)) != nil {
            return
        }
        guard let raw = try keychain.getChecked(sessionKey(account.id)),
              !pendingDeletions.blocks(sessionKey(account.id), value: raw),
              let data = raw.data(using: .utf8),
              let saved = try? JSONDecoder().decode(TVSavedAccountSession.self, from: data) else { return }
        try await AuthService.shared.restoreTVAccount(saved, serverID: account.serverID, accountID: account.userID)
    }

    func prepareColdLaunch() {
        collaborators.resetLaunchBehavior()
        unlockedID = nil
        showsAnimation = false
        defaults.removeObject(forKey: backgroundedAtKey)
        showsSelector = asksBeforeOpening
    }

    /// Whether Who's watching comes before a profile nobody has just chosen:
    /// with several saved, or when the only one has a PIN or must sign in, or
    /// came from iCloud to a new Apple TV.
    private var asksBeforeOpening: Bool {
        accounts.count > 1 || accounts.first.map { $0.requiresLogin || hasPIN($0.id) } == true
            || (!accounts.isEmpty && restoredIsUnchosen)
    }

    /// iCloud brought the saved profiles to a new Apple TV and nobody has
    /// chosen one yet, so Who's watching asks at every launch and Top Shelf
    /// shows no rows. Set before they arrive, as a launch can be cut off right
    /// after.
    var restoredIsUnchosen: Bool {
        get { defaults.string(forKey: unchosenKey) != nil }
        set {
            guard newValue != restoredIsUnchosen else { return }
            if newValue { defaults.set("1", forKey: unchosenKey) } else { defaults.removeObject(forKey: unchosenKey) }
            collaborators.savedProfilesDidChange()
        }
    }

    func enteredBackground() {
        defaults.set(String(Date().timeIntervalSince1970), forKey: backgroundedAtKey)
    }

    /// After 15 minutes away, a device with several profiles, or a PIN on the
    /// active one, asks who's watching again. With `alwaysAsks`, one with
    /// several asks after any time away.
    func enteredForeground() {
        let asks = timeAwayAsksAgain
        defaults.removeObject(forKey: backgroundedAtKey)
        guard asks else { return }
        askWhoIsWatching()
    }

    /// Whether the time away noted so far is long enough to ask again.
    var timeAwayAsksAgain: Bool {
        let since = Double(defaults.string(forKey: backgroundedAtKey) ?? "") ?? 0
        guard since > 0 else { return false }
        // Who's watching already showing has nothing more to ask, and asking
        // again would play its animation over a page opened from it. Once a
        // profile has been chosen there, it does.
        if alwaysAsks, accounts.count > 1, signInPages.isEmpty, !showsSelector || replacesPages || hasChosen { return true }
        return Date().timeIntervalSince1970 - since >= 15 * 60
            && (accounts.count > 1 || activeID.map { hasPIN($0) } == true)
    }

    /// Whether a link has to wait for Who's watching: it's showing or due, or
    /// the link arrived on the way back, before the time away was looked at.
    var linksWait: Bool { selectionIsPending || timeAwayAsksAgain }

    /// A page with a sign-in on it came or went.
    func setSignInPage(_ id: UUID, isOpen: Bool) {
        if isOpen { signInPages.insert(id) } else { signInPages.remove(id) }
    }

    private func askWhoIsWatching() {
        unlockedID = nil
        askedWhileSwitching = busy || hasChosen
        showsSelector = true
        showsAnimation = true
    }

    #if os(iOS)
    /// As above, with a video open. One that is still playing carries on,
    /// and so does any other on a profile without a Vivid PIN. Who's watching
    /// then waits for the player to close, or shows at once when the video is
    /// only in the Picture in Picture window. While it waits, every return
    /// checks again, however short the time away.
    @discardableResult
    func enteredForeground(video: ReturningVideo?) -> ReturnOutcome {
        guard let video else {
            // The video it waited for is gone, however it went.
            let waited = selectorWaitsForVideo
            enteredForeground()
            if waited, !showsSelector { askWhoIsWatching() }
            selectorKeepsVideo = false
            return .unchanged
        }
        let left = defaults.string(forKey: backgroundedAtKey) != nil
        let asks = timeAwayAsksAgain
        defaults.removeObject(forKey: backgroundedAtKey)
        guard left, asks || selectionIsPending else { return .unchanged }
        let carriesOn = video.isStillPlaying || !activeProfileMayHavePIN
        if showsSelector {
            // Shown for another reason, with nothing due, it judges no video.
            guard asks || selectorKeepsVideo else { return .unchanged }
            if asks { askWhoIsWatching() }
            selectorKeepsVideo = carriesOn
        } else if carriesOn, video.isOnScreen {
            unlockedID = nil
            askedWhileSwitching = busy || hasChosen
            selectorWaitsForVideo = true
        } else {
            askWhoIsWatching()
            selectorKeepsVideo = carriesOn
        }
        return carriesOn ? .carriesOn : .refused
    }

    /// Whether the active profile has a Vivid PIN, or might: one that can't
    /// be read counts, and so does not knowing who is active.
    var activeProfileMayHavePIN: Bool {
        activeID.map { knownPIN($0) != false } ?? true
    }

    /// The player Who's watching waited for closed. `continuingInWindow` when
    /// its video plays on in Picture in Picture.
    func waitedForVideoClosed(continuingInWindow: Bool) {
        guard selectorWaitsForVideo else { return }
        askWhoIsWatching()
        selectorKeepsVideo = continuingInWindow
    }

    /// A PIN no longer waits for the video: Who's watching takes its place,
    /// or a player brought back over it closes.
    func stopWaitingForVideo() {
        if selectorWaitsForVideo { askWhoIsWatching() }
        selectorKeepsVideo = false
    }
    #endif

    // MARK: Capturing the live session

    func captureCurrent(refreshMetadata: Bool = true) async {
        restoreMissingServers()
        _ = await capture(refreshMetadata: refreshMetadata, committing: nil)
    }

    /// Puts back the server of any saved profile whose server has gone
    /// missing from this Apple TV's list. Without it, the profile's sign-in
    /// page showed the active server's address, a sign-in there went to the
    /// wrong server and switching to the profile failed. It waits while a
    /// sign-in or deletion is running, which can leave a profile without its
    /// server for a moment on purpose.
    func restoreMissingServers() {
        #if os(tvOS)
        guard !busy else { return }
        for serverID in Set(accounts.map(\.serverID)) {
            collaborators.restoreServer(serverID)
        }
        #endif
    }

    /// Saves the live session into the saved profile that owns it. Routine
    /// capture never picks a saved profile by server and user alone once a
    /// Silo login can have several; committing a pending choice saves the
    /// chosen household member's own saved profile.
    private func capture(refreshMetadata: Bool, committing pending: PendingSiloProfileChoice?) async -> Bool {
        // A pending choice owns the live session until it commits. Its commit
        // runs inside the sign-in that holds `busy`.
        func blocked() -> Bool {
            pending == nil ? busy || endingCloudSession != nil || pendingProfileChoice != nil : pendingProfileChoice != pending
        }
        guard !blocked(), AuthService.shared.isLoggedIn,
              let server = ServerRegistry.shared.activeServerId,
              let identity = await TokenStore.shared.refreshAccountIdentity() else { return false }
        // The session and server must still be the ones this capture started on.
        func stillCurrent() async -> Bool {
            guard !blocked() else { return false }
            return identity == (await TokenStore.shared.refreshAccountIdentity())
                && server == ServerRegistry.shared.activeServerId
        }
        // Leaving an account must not wait for its server. Reuse only user
        // metadata verified for this exact credential generation.
        let user: UserInfo?
        if refreshMetadata {
            user = try? await VividAPI.shared.currentUser()
        } else {
            user = capturedUser?.identity == identity ? capturedUser?.user : nil
        }
        guard await stillCurrent(), let user, let userID = user.id else { return false }
        let liveProfileID = AuthService.shared.profileId
        let isSilo = MediaServerProvider.forServerID(server) == .silo
        // A Silo session is saved only once its viewing profile is known, so a
        // sign-in still choosing one can't overwrite another saved profile.
        if isSilo, liveProfileID == nil { return false }
        if let pending, pending.profile?.id != liveProfileID { return false }
        VividCacheScope.recordAccount(userID, serverID: server)
        capturedUser = (identity, user)
        let sameLogin: (TVSavedAccount) -> Bool = { $0.serverID == server && $0.userID == userID }
        var profile = pending?.profile ?? CurrentProfileStore.shared.profile
        if profile == nil, refreshMetadata {
            profile = (try? await AuthService.shared.getProfiles())?.first { $0.id == liveProfileID }
        }
        if profile == nil {
            profile = accounts.first { sameLogin($0) && $0.profile?.id == liveProfileID }?.profile
        }
        guard let stored = await TokenStore.shared.savedTVSession(expected: identity, profile: profile),
              await stillCurrent() else { return false }
        guard let owner = captureOwner(sameLogin: sameLogin, isSilo: isSilo, liveProfileID: liveProfileID,
                                       profile: profile, pending: pending) else { return false }
        let existing = owner.index.map { accounts[$0] }
        guard existing != nil || canAddAccount else { return false }
        let id = existing?.id ?? UUID().uuidString
        let value = TVSavedAccount(id: id, serverID: server, userID: userID,
                                   username: user.username, profile: profile, requiresLogin: false,
                                   pinEnabled: existing?.pinEnabled,
                                   siloProfileID: owner.binding,
                                   serverName: existing?.serverName,
                                   isAdmin: user.isAdmin ?? existing?.isAdmin)
        guard saveCapture(value, session: stored, isSignIn: pending != nil) else { return false }
        if pending == nil { Task { await VividCloudAccountSync.shared.synchronize() } }
        return true
    }

    /// Saves the captured live session under `value` and makes it the active
    /// profile. The profile counts as changed only for a new sign-in or when
    /// it or its stored session differs: a routine capture that dated an
    /// unchanged profile now would replace newer changes in iCloud. A stored
    /// session that can't be read counts as different.
    func saveCapture(_ value: TVSavedAccount, session captured: TVSavedAccountSession, isSignIn: Bool) -> Bool {
        let index = accountIndex(value.id)
        if isSignIn || index.map({ accounts[$0] }) != value || session(value.id) != captured {
            do {
                try saveSession(captured, id: value.id)
            } catch {
                self.error = String(localized: "Couldn’t save this profile on this device.")
                return false
            }
            if let index { accounts[index] = value } else { accounts.append(value) }
            markAccountChanged(value.id)
        }
        activeID = value.id
        persist()
        return true
    }

    /// The saved profile a capture writes: an existing index, or nil to add
    /// one, with its Silo binding. Nil means nothing may be saved.
    private func captureOwner(sameLogin: (TVSavedAccount) -> Bool, isSilo: Bool, liveProfileID: String?,
                              profile: UserProfile?, pending: PendingSiloProfileChoice?) -> (index: Int?, binding: String?)? {
        if let pending {
            // A login's original saved profile may already hold this member.
            if let held = accounts.firstIndex(where: {
                sameLogin($0) && $0.siloProfileID == nil && $0.profile?.id == pending.profile?.id
            }) {
                return (held, nil)
            }
            return (accounts.firstIndex { sameLogin($0) && $0.siloProfileID == pending.binding }, pending.binding)
        }
        if let active = accounts.firstIndex(where: { $0.id == activeID && sameLogin($0) }) {
            // A bound saved profile only ever saves its own household member.
            guard SiloProfileBinding.accepts(accounts[active], profileID: liveProfileID) else { return nil }
            return (active, accounts[active].siloProfileID)
        }
        guard isSilo else { return (accounts.firstIndex(where: sameLogin), nil) }
        if let bound = accounts.firstIndex(where: {
            sameLogin($0) && $0.siloProfileID != nil && $0.siloProfileID == liveProfileID
        }) {
            return (bound, accounts[bound].siloProfileID)
        }
        if let unbound = accounts.firstIndex(where: {
            sameLogin($0) && $0.siloProfileID == nil && $0.profile?.id == liveProfileID
        }) {
            return (unbound, nil)
        }
        guard let profile else { return nil }
        // A login's first saved profile is always the original kind, as before.
        let original = accounts.firstIndex { sameLogin($0) && $0.siloProfileID == nil }
        if profile.isPrimary || original == nil { return (original, nil) }
        // Another household member without a saved profile, for example after
        // the app closed between entering the profile and saving it.
        return (nil, profile.id)
    }

    // MARK: Silo household members

    /// The viewing profile login preparation enters for the live session.
    /// Only an explicit new sign-in chooses; a saved profile bound to a
    /// household member enters that member; everything else enters the
    /// primary profile as before.
    func profileTarget(newSignIn: Bool) -> SiloProfileTarget {
        guard let server = ServerRegistry.shared.activeServerId,
              MediaServerProvider.forServerID(server) == .silo else { return .primary }
        if pendingProfileChoice != nil || newSignIn { return .choose }
        guard let account = activeAccount, account.serverID == server,
              let userID = VividCacheScope.accountID(for: server), account.userID == userID else { return .primary }
        return account.siloProfileID.map(SiloProfileTarget.bound) ?? .primary
    }

    /// Hold the live Silo session for a profile choice. No saved profile owns
    /// it meanwhile, and iCloud sync waits so it can't restore another one.
    func beginProfileChoice() {
        guard pendingProfileChoice == nil, let server = collaborators.activeServerID() else { return }
        pendingProfileChoice = PendingSiloProfileChoice(serverID: server)
        if activeID != nil {
            activeID = nil
            persist()
        }
    }

    /// Records the viewing profile that was entered for the pending choice.
    func noteChosenProfile(_ profile: UserProfile, profileCount: Int) {
        guard var pending = pendingProfileChoice else { return }
        pending.profile = profile
        pending.binding = SiloProfileBinding.binding(for: profile, profileCount: profileCount, serverID: pending.serverID)
        pendingProfileChoice = pending
    }

    /// Saves the chosen household member as a saved profile. The choice stays
    /// pending if saving fails, so retrying saves it.
    func commitProfileChoice() async -> Bool {
        guard let pending = pendingProfileChoice else { return true }
        guard pending.profile != nil else { return false }
        // Add Profile already knows the signed-in user from its login.
        let identity = await TokenStore.shared.refreshAccountIdentity()
        let knowsUser = identity != nil && capturedUser?.identity == identity
        guard await capture(refreshMetadata: !knowsUser, committing: pending) else { return false }
        pendingProfileChoice = nil
        restoredIsUnchosen = false
        if let account = activeAccount { VividCloudAccountSync.shared.noteExplicitAuthentication(account) }
        Task { await VividCloudAccountSync.shared.synchronize() }
        return true
    }

    /// Whether this household member already has a saved profile for the
    /// login on this device.
    func hasSavedProfile(_ profile: UserProfile, serverID: String, userID: String, profileCount: Int) -> Bool {
        let binding = SiloProfileBinding.binding(for: profile, profileCount: profileCount, serverID: serverID)
        return accounts.contains {
            $0.serverID == serverID && $0.userID == userID
                && ($0.siloProfileID == binding || ($0.siloProfileID == nil && $0.profile?.id == profile.id))
        }
    }

    /// Saves another household member of `account`'s Silo login as its own
    /// saved profile, with the session approved for it. The live session and
    /// active saved profile are unchanged.
    func addHouseholdProfile(_ profile: UserProfile, profileCount: Int, session: TVSavedAccountSession,
                             alongside account: TVSavedAccount) -> Bool {
        guard !busy, canAddAccount,
              !hasSavedProfile(profile, serverID: account.serverID, userID: account.userID, profileCount: profileCount) else {
            return false
        }
        let added = TVSavedAccount(
            id: UUID().uuidString, serverID: account.serverID, userID: account.userID,
            username: account.username, profile: profile, requiresLogin: false,
            siloProfileID: SiloProfileBinding.binding(for: profile, profileCount: profileCount, serverID: account.serverID)
        )
        guard (try? saveSession(session, id: added.id)) != nil else { return false }
        accounts.append(added)
        markAccountChanged(added.id)
        persist()
        collaborators.noteExplicitAuthentication(added)
        Task { await collaborators.synchronize() }
        return true
    }

    /// The sign-in was cancelled before a profile was saved. The caller signs
    /// out of the live session, then syncs.
    @discardableResult
    func abandonProfileChoice() -> Bool {
        guard pendingProfileChoice != nil else { return false }
        pendingProfileChoice = nil
        showsSelector = !accounts.isEmpty
        return true
    }

    // MARK: Switching and signing in

    /// The session `select` switches to, or nil when the switch can't start.
    ///
    /// Another profile's video doesn't carry on in Picture in Picture once a
    /// PIN opens this one. A switch already known to fail leaves it playing.
    func sessionForSwitch(to account: TVSavedAccount) -> (saved: TVSavedAccountSession, endsWindow: Bool)? {
        guard !busy, !account.requiresLogin, let saved = session(account.id) else { return nil }
        let enteredPIN = unlockedID == account.id
        guard !hasPIN(account.id) || enteredPIN else { return nil }
        unlockedID = nil
        let endsWindow = enteredPIN && activeAccount?.id != account.id
            && collaborators.serverEntry(account.serverID) != nil
        return (saved, endsWindow)
    }

    /// Whether the live session belongs to another user of `account`'s
    /// server. One whose user isn't known counts as the account's own.
    private func liveSessionIsAnotherUsers(than account: TVSavedAccount) -> Bool {
        collaborators.liveUserID(account.serverID).map { $0 != account.userID } ?? false
    }

    /// Whether opening `account` has to restore its saved session, rather
    /// than carry on with the live one.
    func needsRestore(_ account: TVSavedAccount) -> Bool {
        activeID != account.id || collaborators.activeServerID() != account.serverID
            || !collaborators.isLoggedIn() || liveSessionIsAnotherUsers(than: account)
    }

    /// Manage Servers switched to a server that was still signed in. The
    /// saved profile it opened becomes the active one straight away, without
    /// waiting for the server as a capture does. Nothing changes when it
    /// can't be told which one that is, or while Silo has still to enter a
    /// viewing profile: login preparation's capture settles that.
    func noteServerSwitch(viewingProfileID: String?) {
        guard collaborators.isLoggedIn(), let server = collaborators.activeServerID(),
              let userID = collaborators.liveUserID(server),
              viewingProfileID != nil || MediaServerProvider.forServerID(server) != .silo else { return }
        let opened = savedProfiles(openedOn: server, userID: userID, viewingProfileID: viewingProfileID)
        guard opened.count == 1, let account = opened.first else { return }
        activeID = account.id
        persist()
    }

    /// From the choice until `beginSwitch`, or `dropChoice` when it can't.
    func noteChoice() {
        hasChosen = true
        askedWhileSwitching = false
    }

    private func dropChoice() {
        hasChosen = false
        askedWhileSwitching = false
    }

    func beginSwitch() {
        busy = true; error = nil
        // Leaving since the choice still counts.
        if !hasChosen { askedWhileSwitching = false }
        hasChosen = false
    }

    /// The switch got there, so Who's watching has its answer, unless it came
    /// due again meanwhile.
    func closeSelectorAfterSwitch() {
        showsSelector = askedWhileSwitching
        askedWhileSwitching = false
    }

    func select(_ account: TVSavedAccount, router: AppRouter) async {
        guard !hasChosen, let (saved, endsWindow) = sessionForSwitch(to: account) else { return }
        noteChoice()
        await captureCurrent(refreshMetadata: false)
        guard !busy else { return dropChoice() }
        beginSwitch()
        defer { busy = false; Task { await captureCurrent() } }
        // Before the restore, which cancels requests and then refuses any
        // from the sign-in it replaces, the window's last position included.
        if endsWindow { await collaborators.endPictureInPicture() }
        // Until then the session a sync is ending still looks live, and could
        // be taken for this profile's.
        await endingCloudSession?.value
        do {
            #if os(tvOS)
            ServerRegistry.shared.restoreEntry(forServerID: account.serverID)
            #endif
            if needsRestore(account) {
                if ServerRegistry.shared.activeServerId != account.serverID {
                    await ServerRouteCoordinator.shared.prepareServer(id: account.serverID)
                }
                try await AuthService.shared.restoreTVAccount(saved, serverID: account.serverID, accountID: account.userID)
            }
            activeID = account.id
            persist()
            await finishLogin(router: router)
        } catch {
            self.error = String(localized: "Couldn’t switch profiles. Please try again.")
            showsSelector = true
        }
    }

    /// Whether `authenticate` saved `login`'s session or made it the active
    /// one, even if it then reported a failure. A session it never kept can
    /// be signed out on its server; one it kept is in use.
    func keeps(_ login: LoginResponse) -> Bool {
        keptAccessToken == login.accessToken
    }

    /// - Parameters:
    ///   - quickConnect: a Jellyfin session already approved through Quick
    ///     Connect for `serverURL`, used instead of the username and password.
    ///   - embyConnect: an Emby session for `serverURL` reached through Emby
    ///     Connect, used the same way.
    ///   - siloDeviceSignIn: a Silo session for `serverURL` approved through
    ///     its device sign-in, used the same way.
    ///   - failureMessage: shown instead of the usual text when the sign-in
    ///     can't be finished.
    func authenticate(id: String?, serverURL: String, username: String, password: String, router: AppRouter,
                      provider requestedProvider: MediaServerProvider? = nil, quickConnect: JellyfinLogin? = nil,
                      embyConnect: EmbyLogin? = nil, siloDeviceSignIn: LoginResponse? = nil,
                      verified: VerifiedServerLogin? = nil, serverName: String? = nil,
                      failureMessage: String? = nil) async -> Bool {
        guard !busy else { return false }
        guard id != nil || canAddAccount else {
            error = String(localized: "You can save up to eight profiles. Delete a saved profile to add another.")
            return false
        }
        await captureCurrent(refreshMetadata: false)
        guard !busy else { return false }
        busy = true; error = nil
        defer { busy = false; isCheckingSignIn = false; signInCheck = nil; Task { await captureCurrent() } }
        // A device sign-in's session written to a card before it is active.
        var unfinished: (id: String, previous: TVSavedAccountSession?)?
        do {
            let normalized = ServerRegistry.shared.normalizedUserAddress(serverURL)
            guard let url = URL(string: normalized), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil else {
                error = String(localized: "Enter a valid server address."); return false
            }
            let selected = id.flatMap { accountIndex($0) }.map { accounts[$0] }
            let provider = requestedProvider
                ?? MediaServerProvider.forServerID(selected?.serverID ?? ServerRegistry.shared.activeServerId)
            // Any address of a saved server, main or extra, signs in to that
            // server, which keeps its main address as its identity.
            let savedServer = ServerRegistry.shared.savedServer(atAddress: normalized, provider: provider)
            let mainAddress = savedServer?.url ?? normalized
            let serverID = savedServer?.id
                ?? (provider.usesNativeUser ? provider.rawValue + ":" : "") + ServerRegistry.serverId(for: mainAddress)
            // Where the sign-in went, so requests carry on there: the address
            // typed when it's one of the server's extra ones, or wherever a
            // password sign-in below answered. Otherwise the address this
            // device already uses stays.
            var signedInAt: String? = ServerRegistry.comparisonKey(for: normalized)
                == ServerRegistry.comparisonKey(for: mainAddress) ? nil : normalized
            let checked: VerifiedServerLogin
            if let verified {
                checked = verified
            } else if provider == .jellyfin, let quickConnect {
                checked = .jellyfin(quickConnect)
            } else if provider == .emby, let embyConnect {
                checked = .emby(embyConnect)
            } else if provider == .silo, let siloDeviceSignIn {
                checked = .silo(siloDeviceSignIn)
            } else {
                let check = Task {
                    try await signInTryingEachAddress(
                        typed: normalized, saved: savedServer, provider: provider, username: username, password: password
                    )
                }
                signInCheck = check
                isCheckingSignIn = true
                let (login, address) = try await check.value
                // Left before the answer.
                guard !check.isCancelled else { return false }
                isCheckingSignIn = false
                signInCheck = nil
                checked = login
                signedInAt = address
            }
            let (login, nativeUserID) = checked.response
            let userID = String(login.user.id)
            let sameLogin = accounts.first { $0.serverID == serverID && $0.userID == userID }
            func saveServer() async throws {
                let entry = ServerEntry(id: serverID, url: mainAddress,
                                        fetchedName: fetchedName(serverName, serverID: serverID), lastUsedAt: Date())
                guard ServerRegistry.shared.addOrUpdate(entry) != nil else { throw ServerRegistryError.persistenceFailed }
                // Requests carry on at the address the sign-in answered at.
                if let signedInAt, ServerRegistry.shared.savedAddress(signedInAt, forServerID: serverID) != nil {
                    await ServerRegistry.shared.useAddress(signedInAt, forServerID: serverID)
                }
            }
            // Adding a Silo profile may be another household member of a login
            // that is already saved, so its saved profile is chosen once the
            // viewing profile is known.
            if id == nil, provider == .silo {
                guard sameLogin != nil || canAddAccount else {
                    error = String(localized: "You can save up to eight profiles."); return false
                }
                let saved = TVSavedAccountSession(accessToken: login.accessToken, refreshToken: login.refreshToken,
                                                  profile: nil, profileToken: nil, nativeUserID: nativeUserID)
                try await saveServer()
                // Past its own early exits, the restore saves these tokens
                // as the active session.
                try await AuthService.shared.restoreTVAccount(saved, serverID: serverID, accountID: userID)
                keptAccessToken = login.accessToken
                if let identity = await TokenStore.shared.refreshAccountIdentity() {
                    // Silo's sign-in carries the account's real role, so the
                    // chosen profile is saved with it.
                    capturedUser = (identity, UserInfo(id: userID, username: login.user.username,
                                                       isAdmin: login.user.role == "admin"))
                }
                pendingProfileChoice = PendingSiloProfileChoice(serverID: serverID)
                activeID = nil
                persist()
                // The explicit sign-in is recorded when the chosen profile is
                // saved, for that saved profile's own identity.
                await finishLogin(router: router, prepareHome: true)
                return true
            }
            // Read again after signing in: iCloud sync may have changed it meanwhile.
            let existing = id.flatMap { accountIndex($0) }.map { accounts[$0] } ?? sameLogin
            if let existing, existing.userID != userID || existing.serverID != serverID {
                error = String(localized: "These credentials belong to a different account. Use Add Profile instead.")
                return false
            }
            guard existing != nil || canAddAccount else {
                error = String(localized: "You can save up to eight profiles."); return false
            }
            let accountID = existing?.id ?? UUID().uuidString
            let account = TVSavedAccount(id: accountID, serverID: serverID, userID: userID,
                                         username: login.user.username, profile: existing?.profile, requiresLogin: false,
                                         pinEnabled: existing?.pinEnabled, siloProfileID: existing?.siloProfileID,
                                         serverName: existing?.serverName, isAdmin: existing?.isAdmin)
            // Re-authentication requires a fresh PIN proof for a protected pairing.
            let pairing = existing?.profile.flatMap { $0.hasPin ? nil : $0 }
            let saved = TVSavedAccountSession(accessToken: login.accessToken, refreshToken: login.refreshToken,
                                              profile: pairing, profileToken: nil, nativeUserID: nativeUserID)
            let previous = session(accountID)
            try saveSession(saved, id: accountID)
            if siloDeviceSignIn != nil { unfinished = (accountID, previous) }
            try await saveServer()
            try await AuthService.shared.restoreTVAccount(saved, serverID: serverID, accountID: userID)
            unfinished = nil
            keptAccessToken = login.accessToken
            if let index = accountIndex(accountID) { accounts[index] = account } else { accounts.append(account) }
            activeID = accountID
            markAccountChanged(accountID)
            persist()
            VividCloudAccountSync.shared.noteExplicitAuthentication(account)
            await finishLogin(router: router, prepareHome: true)
            return true
        } catch {
            if isCheckingSignIn, signInCheck?.isCancelled == true { return false }
            // The approved session never became the active one, so the
            // caller signs it out: otherwise the active session, saved again
            // after this, could replace it and leave it live with no owner.
            // The card gets its earlier session back. If even that fails,
            // the card holds a session that no longer works and asks to
            // sign in again, which is better than an unowned live one.
            if let unfinished {
                if let previous = unfinished.previous {
                    try? saveSession(previous, id: unfinished.id)
                } else {
                    remove(sessionKey(unfinished.id))
                }
            }
            if let failureMessage {
                self.error = failureMessage
            } else if quickConnect != nil {
                self.error = String(localized: "Couldn’t finish signing in with Quick Connect. Please try again.")
            } else if embyConnect != nil {
                self.error = String(localized: "Couldn’t finish signing in with Emby Connect. Please try again.")
            } else if siloDeviceSignIn != nil {
                self.error = String(localized: "Couldn’t finish signing in with Device Sign-In. Please try again.")
            } else if case EmbyError.accountRestricted = error {
                self.error = EmbyError.accountRestricted.localizedDescription
            } else {
                self.error = String(localized: "Couldn’t sign in. Check the server address, username and password, then try again.")
            }
            return false
        }
    }

    /// The page asking for the sign-in has gone. Nothing happens once the
    /// server has accepted it.
    func cancelSignInCheck() {
        signInCheck?.cancel()
    }

    /// Signs in with a username and password. For a saved server with more
    /// than one address it starts at the address that answers here (or the
    /// one typed, when that's an extra address), and when an address can't
    /// be reached it tries the server's others. See
    /// `ServerAddressSignIn.attempt` for which addresses get the password.
    private func signInTryingEachAddress(
        typed: String, saved: ServerEntry?, provider: MediaServerProvider, username: String, password: String
    ) async throws -> (VerifiedServerLogin, String) {
        guard let saved, saved.addresses.count > 1 else {
            return (try await .signIn(serverURL: typed, provider: provider, username: username, password: password), typed)
        }
        let typedIsMain = ServerRegistry.comparisonKey(for: typed) == ServerRegistry.comparisonKey(for: saved.url)
        if typedIsMain { await ServerRouteCoordinator.shared.prepareServer(id: saved.id) }
        let first = typedIsMain ? (ServerRegistry.shared.route(forServerID: saved.id) ?? typed) : typed
        let firstKey = ServerRegistry.comparisonKey(for: first)
        let order = [first] + (ServerRegistry.shared.entry(with: saved.id) ?? saved).addresses
            .filter { ServerRegistry.comparisonKey(for: $0) != firstKey }
        return try await ServerAddressSignIn.attempt(
            order: order,
            mainAddress: saved.url,
            answersAsSameServer: { address in
                let latest = ServerRegistry.shared.entry(with: saved.id) ?? saved
                return await ServerRouteCoordinator.shared.answersAsSameServer(address, entry: latest)
            },
            signIn: { address in
                try await .signIn(serverURL: address, provider: provider, username: username, password: password)
            }
        )
    }

    /// The name the server just gave wins over a saved one, so a renamed
    /// server shows its new name. Without one, the saved name stays.
    private func fetchedName(_ serverName: String?, serverID: String) -> String? {
        if let serverName, !serverName.isEmpty { return serverName }
        return ServerRegistry.shared.entry(with: serverID)?.fetchedName
    }

    private func finishLogin(router: AppRouter, prepareHome: Bool = false) async {
        // A sign-in has just had its password or code, which is answer enough.
        if prepareHome { showsSelector = false } else { closeSelectorAfterSwitch() }
        // A household still has to choose who this is, and can cancel.
        if pendingProfileChoice == nil { restoredIsUnchosen = false }
        if !AuthService.shared.hasProfile {
            let profiles = try? await StartupContentPrefetcher.fetchProfiles()
            // A household member's saved profile never enters another
            // profile, even the only one left. With no profile, profile
            // selection below starts login preparation, which reports the
            // bound profile as unavailable.
            if let only = profiles?.first, profiles?.count == 1, !only.hasPin,
               activeAccount.map({ SiloProfileBinding.accepts($0, profileID: only.id) }) ?? true {
                try? await AuthService.shared.selectProfile(profileId: only.id)
            }
        }
        guard AuthService.shared.hasProfile else {
            router.showProfileSelection()
            return
        }
        #if os(iOS)
        HomeSectionPreferences.shared.refresh()
        TVHomeSpotlightPreferences.shared.refresh()
        DownloadSettings.shared.reloadForCurrentProfile()
        TVTMDbStore.shared.reloadForCurrentProfile()
        UICustomizationPreferences.shared.restoreCachedPreferences()
        await PlayerSettings.shared.reloadForCurrentProfile()
        router.dismissItemDetail()
        #endif
        // A player shown for the profile before must not carry over. On Apple
        // TV one opened from Home would open again over the rebuilt screens.
        router.presentedPlayer = nil
        // Prepare the local snapshot before rebuilding an already-visible
        // Home for a saved-account switch. Network refresh remains async.
        if !prepareHome {
            guard await StartupContentPrefetcher.prefetchAuthenticatedContent() else { return }
        }
        // Server publication precedes the token/profile commit. Rebuild
        // only after restoration so both platforms discard early loads
        // and same-server account state from the outgoing session.
        contentRevision = UUID()
        if prepareHome {
            await TVLoginPreparation.shared.begin(router: router)
        } else {
            router.resetToHome()
        }
        // A link that waited behind the picker can open now Home is set up,
        // or goes on waiting if the picker is back.
        guard !showsSelector else { return }
        NotificationCenter.default.post(name: .vividSavedProfileChosen, object: nil)
    }

    // MARK: Signing out and expiry

    func signOut(router: AppRouter) async {
        guard !busy, let id = activeID else { return }
        busy = true; error = nil
        defer { busy = false }
        #if os(iOS)
        showsSelector = true
        #endif
        // Delete the saved session first: a failed remote logout must never restore it later.
        guard keychain.delete(sessionKey(id)) else { error = String(localized: "Couldn’t clear the saved login. Try again."); return }
        if let index = accountIndex(id) { accounts[index].requiresLogin = true }
        markAccountChanged(id)
        persist()
        guard await AuthService.shared.signOut() else {
            error = String(localized: "Couldn’t finish signing out. Please try again."); return
        }
        activeID = nil
        contentRevision = UUID()
        persist()
        showsSelector = true
        showsAnimation = true
        router.resetToLogin()
        await VividCloudAccountSync.shared.synchronize(router: router)
    }

    /// The server behind `serverID` refused the active session, which
    /// TokenStore has already dropped. Without this the app lands on the bare
    /// sign-in form with no saved profiles until a relaunch recomputes the
    /// selector.
    ///
    /// The active account needs a fresh sign-in, so it is marked like an
    /// explicit sign-out marks it. That one flag stops every automatic
    /// restore path (launch, cloud sync, the selector's periodic sync) from
    /// reinstalling the refused session and looping back here. It is not
    /// recorded as an account change, so it isn't pushed to other devices
    /// whose sessions may be fine, though an upload already pending for this
    /// account can still carry it. A newer sign-in synced from another device
    /// still replaces it. `activeID` is kept so cloud sync does not pick and
    /// restore a different saved account on its own.
    func sessionExpired(serverID: String) {
        if let index = accounts.firstIndex(where: { $0.id == activeID && $0.serverID == serverID }),
           !accounts[index].requiresLogin {
            accounts[index].requiresLogin = true
            persist()
        }
        unlockedID = nil
        showsSelector = !accounts.isEmpty
    }

    // MARK: Deleting

    @discardableResult
    func deleteAccount(_ id: String, router: AppRouter) async -> Bool {
        guard let account = accounts.first(where: { $0.id == id }) else { return false }
        return await deleteAccounts([account], removedServerID: nil, router: router)
    }

    @discardableResult
    func deleteServer(_ serverID: String, router: AppRouter) async -> Bool {
        await deleteAccounts(accounts.filter { $0.serverID == serverID }, removedServerID: serverID, router: router)
    }

    /// Deletes saved profiles in an order that can be retried at any step:
    /// credentials first, then the live session, local caches,
    /// the profiles and their iCloud records, then unused servers.
    private func deleteAccounts(_ selected: [TVSavedAccount], removedServerID: String?, router: AppRouter) async -> Bool {
        guard !busy else { return false }
        busy = true
        error = nil
        defer { busy = false }
        let ids = Set(selected.map(\.id))
        for account in selected {
            guard keychain.delete(sessionKey(account.id)), keychain.delete(pinKey(account.id)) else {
                error = String(localized: "Couldn’t delete the saved profile. Try again.")
                return false
            }
            #if os(iOS)
            biometricUnlock.disable(for: account.id)
            #endif
            if let index = accountIndex(account.id) {
                accounts[index].requiresLogin = true
                accounts[index].pinEnabled = false
                markAccountChanged(account.id)
                persist()
            }
        }
        if let activeID, ids.contains(activeID) {
            guard await AuthService.shared.signOut() else {
                error = String(localized: "Couldn’t finish signing out. Try deleting again.")
                return false
            }
            self.activeID = nil
            persist()
        }
        for account in selected { CalendarStore.deleteSavedData(serverID: account.serverID, accountID: account.userID) }
        #if os(iOS)
        for account in selected { EpisodeAirNotifications.removePreference(serverID: account.serverID, profileID: account.profile?.id ?? account.siloProfileID ?? "") }
        #endif
        for account in selected {
            RecentSearches.shared.clear(for: account.id)
            SeriesTrackPreferences.shared.clear(profile: account.id)
            EditionMemory.shared.clear(profile: account.id)
        }
        do {
            for account in selected { try await TVHomeMetadataCache.shared.deleteAccountCache(account) }
            for account in selected { await TVPosterWallStore.delete(for: account) }
        } catch {
            self.error = String(localized: "Couldn’t clear the account cache. Try deleting again.")
            return false
        }
        let finished = await finishDeletion(
            selected, removedServerID: removedServerID,
            recordProfile: VividCloudAccountSync.shared.noteDeletion,
            recordServer: VividCloudAccountSync.shared.noteServerDeletion
        )
        guard finished else { return false }
        if activeID == nil {
            showsSelector = !accounts.isEmpty
            if accounts.isEmpty { router.resetToServerSetup() } else { router.resetToLogin() }
        }
        await VividCloudAccountSync.shared.synchronize(router: router)
        return true
    }

    /// The caller has signed out the selected cards. Persist each completed
    /// removal before trying the next one. Keep the Settings entry available
    /// for retry until all of the selected profiles have been processed.
    func finishDeletion(
        _ selected: [TVSavedAccount], removedServerID: String?,
        recordProfile: (TVSavedAccount) throws -> Void,
        recordServer: (String) -> Void
    ) async -> Bool {
        for account in selected {
            do {
                try recordProfile(account)
            } catch {
                self.error = String(localized: "Couldn’t delete the saved profile. Try again.")
                return false
            }
            accounts.removeAll { $0.id == account.id }
            modificationDates.removeValue(forKey: account.id)
            fieldChanges.removeValue(forKey: account.id)
            if unlockedID == account.id { unlockedID = nil }
            persist()
            contentRevision = UUID()
        }

        var serverIDs = Set(selected.map(\.serverID))
        if let removedServerID { serverIDs.insert(removedServerID) }
        for serverID in serverIDs where VividCloudDeletionPolicy.canRemoveServer(serverID, remainingAccounts: accounts)
            && collaborators.serverEntry(serverID) != nil {
            guard await collaborators.removeServer(serverID) else {
                // Delete Profile has already committed. The remaining server
                // entry is independently removable through Manage Servers.
                if removedServerID == nil { continue }
                error = String(localized: "Couldn’t remove the saved server. Try again.")
                return false
            }
        }
        if let removedServerID { recordServer(removedServerID) }
        return true
    }

    // MARK: Server names and order

    /// Names the server for one saved profile, here and, through iCloud, on
    /// the person's other devices. A nil or blank name shows the server's own
    /// label again. Other profiles on the same server keep their own.
    @discardableResult
    func renameServer(for accountID: String, to name: String?) -> Bool {
        guard !busy, let index = accountIndex(accountID) else { return false }
        let name = TVSavedAccount.serverName(from: name)
        guard accounts[index].serverName != name else { return true }
        accounts[index].serverName = name
        commitChange(to: accountID, \.serverName)
        return true
    }

    /// A server's extra addresses changed. The server travels with each of
    /// its saved profiles, so marking them changed shares the new list with
    /// the person's other devices through iCloud.
    func serverAddressesChanged(serverID: String) {
        let affected = accounts.filter { $0.serverID == serverID }.map(\.id)
        guard !affected.isEmpty else { return }
        let now = Date()
        for id in affected { markAccountChanged(id, at: now) }
        persist()
        Task { await collaborators.synchronize() }
    }

    @discardableResult
    func saveAccountOrder(_ ids: [String]) -> Bool {
        guard !busy else { return false }
        let sorted = VividCloudPreferencePolicy.ordered(accounts.map(\.id), preferred: ids)
        let byID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        let ordered = sorted.compactMap { byID[$0] }
        let order = VividCloudAccountOrder.values(for: ordered)
        do {
            try VividCloudPreferences.shared.setAccountOrder(ordered)
        } catch {
            self.error = String(localized: "Couldn’t save the profile order. Try again.")
            return false
        }
        applyCloudOrder(legacy: order.legacy, full: order.full)
        Task { await VividCloudAccountSync.shared.synchronize() }
        return true
    }

    func applyCloudOrder(legacy: [String]?, full: [String]?) {
        let identities = accounts.map { VividCloudAccountIdentity.key(for: $0) }
        let legacyIdentities = Set(accounts.filter { $0.siloProfileID == nil }.map { VividCloudAccountIdentity.key(for: $0) })
        let sorted = VividCloudAccountOrder.resolved(identities: identities, legacyIdentities: legacyIdentities,
                                                     legacy: legacy, full: full)
        let positions = Dictionary(uniqueKeysWithValues: sorted.enumerated().map { ($1, $0) })
        func position(_ account: TVSavedAccount) -> Int { positions[VividCloudAccountIdentity.key(for: account), default: 0] }
        accounts.sort { position($0) < position($1) }
        if identities != sorted { persist() }
    }

    // MARK: iCloud sync hooks (used by VividCloudAccountSync)

    /// Every saved profile whose server is still saved, keyed by identity.
    /// When two share an identity, the newer change wins.
    func cloudSnapshot() -> [String: VividCloudAccountEnvelope] {
        cloudProfiles().mapValues { profile in
            var envelope = profile
            envelope.session = session(profile.account.id)
            envelope.pinRecord = stored(pinKey(profile.account.id))
            return envelope
        }
    }

    /// Choose the newest profile before reading credentials. A failed read
    /// mustn't let an older copy of the same identity take its place.
    private func cloudProfiles() -> [String: VividCloudAccountEnvelope] {
        // A profile whose server went missing would otherwise stop syncing.
        restoreMissingServers()
        var snapshot: [String: VividCloudAccountEnvelope] = [:]
        for account in accounts {
            guard let server = collaborators.serverEntry(account.serverID) else { continue }
            let changes = currentFieldChanges(account.id)
            let envelope = VividCloudAccountEnvelope(
                account: account,
                session: nil,
                server: server,
                pinRecord: nil,
                updatedAt: modificationDates[account.id] ?? .distantPast,
                pinChange: changes.pin,
                serverNameChange: changes.serverName
            )
            let identity = VividCloudAccountIdentity.key(for: account)
            if let existing = snapshot[identity], existing.updatedAt >= envelope.updatedAt { continue }
            snapshot[identity] = envelope
        }
        return snapshot
    }

    /// The profiles to upload. A session or PIN that can't be read right now
    /// must not be uploaded as missing: another device would take the newer
    /// record and delete its own good copy. A profile whose session or PIN
    /// read fails, whose session can't be decoded, or whose record says
    /// signed in or PIN-protected with nothing stored, is left out, so
    /// iCloud keeps its copy and the next sync tries again.
    func uploadableCloudSnapshot() -> [String: VividCloudAccountEnvelope] {
        cloudProfiles().compactMapValues { profile in
            let account = profile.account
            var envelope = profile
            do {
                if let raw = try pendingDeletions.usableChecked(sessionKey(account.id)) {
                    envelope.session = try JSONDecoder().decode(TVSavedAccountSession.self, from: Data(raw.utf8))
                }
                envelope.pinRecord = try pendingDeletions.usableChecked(pinKey(account.id))
            } catch {
                return nil
            }
            if !account.requiresLogin, envelope.session == nil { return nil }
            if account.pinEnabled == true, envelope.pinRecord == nil { return nil }
            return envelope
        }
    }

    /// Applies a merged vault: deletions first, then newer or new profiles,
    /// then picks an active profile if none is, and signs out of a deleted
    /// or invalidated active session. Nobody chose a profile that becomes
    /// active here, so Who's watching asks first by the cold launch rule.
    func applyCloudVault(_ vault: VividCloudAccountVault) async -> VividCloudApplyResult {
        pendingDeletions.retry()
        let previousActiveID = activeID
        var result = VividCloudApplyResult()
        for identity in vault.tombstones.keys {
            await applyTombstone(identity, in: vault, previousActiveID: previousActiveID, result: &result)
        }
        // Cache cleanup above can suspend while this device deletes another
        // profile. Recheck before importing any saved sessions, without yielding.
        let localDeletions = collaborators.pendingProfileDeletions()
        for identity in vault.accounts.keys.sorted() where vault.tombstones[identity] == nil {
            guard let envelope = vault.accounts[identity] else { continue }
            if let deletion = localDeletions[identity],
               VividCloudDeletionPolicy.tombstoneWins(
                   deletedAt: deletion.deletedAt, explicitAuthenticationAt: envelope.authenticatedAt
               ) { continue }
            importEnvelope(envelope, identity: identity, previousActiveID: previousActiveID, result: &result)
        }
        restoreMissingServers()

        if let activeID, !accounts.contains(where: { $0.id == activeID }) {
            self.activeID = nil
        }
        var pickedProfile = false
        if activeID == nil, pendingProfileChoice == nil, !keepsChosenServer, !holdsCloudRestore {
            activeID = accounts
                .filter { !$0.requiresLogin && session($0.id) != nil }
                .max { (modificationDates[$0.id] ?? .distantPast) < (modificationDates[$1.id] ?? .distantPast) }?
                .id
            pickedProfile = activeID != nil
        }
        persist()
        // iOS keys its entire routed screen tree by this revision. Importing
        // saved-account metadata must not discard an open Settings page or
        // playback session. Only a changed active account or invalidated
        // authority requires rebuilding that tree.
        let losesActiveSession = result.activeAccountDeleted || result.activeSessionInvalidated
        if activeID != previousActiveID || losesActiveSession {
            contentRevision = UUID()
        }
        // Set here rather than when the sync routes, which a failed upload
        // skips, and before the sign-out, which can wait for its server.
        if pickedProfile || losesActiveSession, asksBeforeOpening {
            showsSelector = true
        }
        if losesActiveSession {
            lostSessionRevision += 1
            let ending = Task { _ = await collaborators.signOut() }
            endingCloudSession = ending
            await ending.value
            endingCloudSession = nil
        }
        for serverID in result.orphanedServerIDs
        where VividCloudDeletionPolicy.canRemoveServer(serverID, remainingAccounts: accounts) {
            _ = await collaborators.removeServer(serverID)
        }
        return result
    }

    /// Removes the saved profiles a tombstone deletes, unless this device
    /// signed in to them after the deletion. If a cache can't be cleared, the
    /// profiles stay as signed out so the next sync retries.
    private func applyTombstone(_ identity: String, in vault: VividCloudAccountVault, previousActiveID: String?,
                                result: inout VividCloudApplyResult) async {
        if collaborators.signedInAfterDeletion(identity, vault) { return }
        let matches: (TVSavedAccount) -> Bool = { VividCloudAccountIdentity.key(for: $0) == identity }
        let matching = accounts.filter(matches)
        var cacheCleanupFailed = false
        for account in matching {
            do {
                try await collaborators.deleteLocalData(account)
            } catch {
                cacheCleanupFailed = true
                self.error = String(localized: "Couldn’t clear a deleted account’s cache. Vivid will retry on the next sync.")
            }
        }
        for account in matching {
            remove(sessionKey(account.id))
            remove(pinKey(account.id))
            #if os(iOS)
            biometricUnlock.disable(for: account.id)
            #endif
            modificationDates.removeValue(forKey: account.id)
            fieldChanges.removeValue(forKey: account.id)
            SeriesTrackPreferences.shared.clear(profile: account.id)
            EditionMemory.shared.clear(profile: account.id)
            // Search sweeps these too, but only the next time it opens.
            RecentSearches.shared.clear(for: account.id)
            if account.id == previousActiveID { result.activeAccountDeleted = true }
            result.orphanedServerIDs.insert(account.serverID)
        }
        guard !cacheCleanupFailed else {
            for index in accounts.indices where matches(accounts[index]) {
                accounts[index].requiresLogin = true
                accounts[index].pinEnabled = false
            }
            return
        }
        accounts.removeAll(where: matches)
    }

    /// Adds a profile from iCloud, or replaces the local copy when iCloud's
    /// is newer, keeping the local ID. The PIN and server name go by their
    /// own dates, whichever copy of the rest is newer. A profile whose
    /// credentials or server can't be saved here is skipped.
    private func importEnvelope(_ envelope: VividCloudAccountEnvelope, identity: String, previousActiveID: String?,
                                result: inout VividCloudApplyResult) {
        // A household member's saved profile only applies under its own identity.
        if envelope.account.siloProfileID != nil,
           VividCloudAccountIdentity.key(for: envelope.account) != identity { return }
        let existingIndex = accounts.firstIndex { VividCloudAccountIdentity.key(for: $0) == identity }
        guard existingIndex != nil || canAddAccount else { return }
        let localID = existingIndex.map { accounts[$0].id } ?? envelope.account.id
        let localDate = modificationDates[localID] ?? .distantPast
        let cloudIsNewer = envelope.updatedAt > localDate || existingIndex == nil
        var changes = currentFieldChanges(localID)
        let takesPIN = existingIndex == nil || VividCloudFieldChange.takesCloudValue(
            cloud: envelope.pinChange, local: changes.pin, cloudProfileIsNewer: cloudIsNewer)
        let takesServerName = existingIndex == nil || VividCloudFieldChange.takesCloudValue(
            cloud: envelope.serverNameChange, local: changes.serverName, cloudProfileIsNewer: cloudIsNewer)
        // An older build's copy can hold an edit made any time up to its date.
        let undated = VividCloudFieldChange.inherited(envelope.updatedAt)
        if takesPIN { changes.pin = (envelope.pinChange ?? undated).replacing(changes.pin) }
        if takesServerName { changes.serverName = (envelope.serverNameChange ?? undated).replacing(changes.serverName) }

        let remote = envelope.account
        if !cloudIsNewer, let existingIndex {
            adoptNewerAddresses(from: envelope.server)
            guard takesPIN || takesServerName else { return }
            if takesPIN {
                guard importPIN(from: envelope, localID: localID) else { return }
                accounts[existingIndex].pinEnabled = remote.pinEnabled
            }
            if takesServerName { accounts[existingIndex].serverName = remote.serverName }
            fieldChanges[localID] = changes
            return
        }

        let imported = TVSavedAccount(
            id: localID, serverID: remote.serverID, userID: remote.userID, username: remote.username,
            profile: remote.profile, requiresLogin: remote.requiresLogin,
            pinEnabled: takesPIN ? remote.pinEnabled : existingIndex.flatMap { accounts[$0].pinEnabled },
            siloProfileID: remote.siloProfileID,
            serverName: takesServerName ? remote.serverName : existingIndex.flatMap { accounts[$0].serverName },
            // A copy from a device that doesn't know the role yet keeps ours.
            isAdmin: remote.isAdmin ?? existingIndex.flatMap { accounts[$0].isAdmin }
        )
        if let saved = envelope.session {
            guard (try? saveSession(saved, id: localID)) != nil else { return }
        } else {
            remove(sessionKey(localID))
        }
        if takesPIN { guard importPIN(from: envelope, localID: localID) else { return } }
        guard collaborators.saveServer(envelope.server) != nil else { return }
        if let existingIndex { accounts[existingIndex] = imported } else { accounts.append(imported) }
        modificationDates[localID] = envelope.updatedAt
        fieldChanges[localID] = changes
        if localID == previousActiveID, imported.requiresLogin || envelope.session == nil {
            result.activeSessionInvalidated = true
        }
    }

    /// Saves iCloud's PIN for a profile here, or removes the one it no
    /// longer has. False when Keychain refuses the new one.
    private func importPIN(from envelope: VividCloudAccountEnvelope, localID: String) -> Bool {
        #if os(iOS)
        // A PIN set or removed on another device ends Face ID and Touch ID
        // unlock here: the PIN kept for it no longer opens the profile.
        if Self.pinChanged(from: stored(pinKey(localID)), to: envelope.pinRecord) {
            biometricUnlock.disable(for: localID)
            biometricUnlockRevision += 1
        }
        #endif
        if let pin = envelope.pinRecord {
            guard save(pin, to: pinKey(localID)) else { return false }
        } else {
            remove(pinKey(localID))
        }
        return true
    }

    /// Takes iCloud's list of a server's addresses when it changed more
    /// recently than this device's, even when the rest of the profile here
    /// is newer and stays. Otherwise a list changed on another device would
    /// never arrive once this device had uploaded its newer profile with it.
    func adoptNewerAddresses(from server: ServerEntry) {
        // Not marked as changed here: it came from iCloud, so there's
        // nothing new to send back.
        collaborators.adoptNewerAddresses(server)
    }

    /// Restores the active saved profile's session after a sync, unless it's
    /// already live or the person is setting up or signing in elsewhere.
    func restoreActiveCloudSessionIfNeeded() async -> Bool {
        guard let account = activeAccount, !account.requiresLogin,
              let saved = session(account.id),
              collaborators.serverEntry(account.serverID) != nil else { return false }
        // While a sign-in, switch or deletion runs, the live session can
        // already be the next profile's. That work finishes it.
        if collaborators.isLoggedIn(), collaborators.activeServerID() == account.serverID,
           busy || !liveSessionIsAnotherUsers(than: account) {
            return true
        }
        guard !keepsChosenServer, !holdsCloudRestore else { return false }
        isRestoringCloudSession = true
        defer { isRestoringCloudSession = false }
        do {
            try await collaborators.restoreSession(saved, account.serverID, account.userID)
            return true
        } catch {
            return false
        }
    }
}
#endif
