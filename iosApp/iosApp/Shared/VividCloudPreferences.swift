#if os(iOS) || os(tvOS)
import Foundation
import CryptoKit

struct VividCloudPreference: Codable, Equatable {
    var value: Data?
    var modifiedAt: Date
    var writer: String

    // Older vault codecs preserve the writer string but drop unknown fields.
    // Only Home entries qualify the installation ID with the last deletion.
    var homeLifetime: Int64 {
        guard writer.hasPrefix("home:") else { return 0 }
        return Int64(writer.dropFirst(5).prefix { $0 != ":" }) ?? 0
    }

    static func homeWriter(_ writer: String, lifetime: Int64) -> String {
        lifetime == 0 ? writer : "home:\(lifetime):\(writer)"
    }

    static func homeDeletion(at date: Date, writer: String) -> Self {
        let lifetime = Int64((date.timeIntervalSince1970 * 1_000_000).rounded())
        return Self(value: nil, modifiedAt: date, writer: homeWriter(writer, lifetime: lifetime))
    }

    func replacingHomeValue(_ value: Data?, writer: String) -> Self {
        Self(value: value, modifiedAt: Date(), writer: Self.homeWriter(writer, lifetime: homeLifetime))
    }
}

enum VividCloudPreferencePolicy {
    /// Budget the encoded layouts together, including hidden definitions and
    /// history. Only trim the upload projection, never the local ledger. Retain
    /// the last cloud snapshot until its replacement fits. Never reuse a
    /// snapshot from a deleted lifetime, even if its replacement is too large.
    static func homeUpload(
        _ proposed: [String: VividCloudPreference], previous: [String: VividCloudPreference],
        budget: Int = 384 * 1024
    ) throws -> [String: VividCloudPreference] {
        let encoder = JSONEncoder()
        var result = proposed
        var remaining = budget
        var pending: [(String, VividCloudPreference, Int)] = []
        for name in proposed.keys.sorted() where HomeLayoutSync.matches(name) {
            guard let entry = proposed[name], entry.value != nil else { continue }
            let prior = previous[name]
            let fallback: VividCloudPreference?
            if prior?.homeLifetime == entry.homeLifetime {
                fallback = prior
            } else if entry.homeLifetime > 0 {
                fallback = VividCloudPreference(value: nil, modifiedAt: .distantPast, writer: entry.writer)
            } else {
                fallback = nil
            }
            let oldSize = try fallback.map { try encoder.encode($0).count } ?? 0
            let newSize = try encoder.encode(entry).count
            if newSize <= oldSize {
                remaining -= newSize
            } else {
                remaining -= oldSize
                result[name] = fallback
                pending.append((name, entry, newSize - oldSize))
            }
        }
        for (name, entry, growth) in pending where growth <= remaining {
            result[name] = entry
            remaining -= growth
        }
        return result
    }

    /// Account cleanup can suspend after capture. Include Home writes made
    /// during that gap before the remote snapshot can replace local defaults.
    static func refreshingHomeLayouts(
        _ entries: [String: VividCloudPreference], keys: Set<String>, writer: String,
        deletedLayouts: [String: VividCloudPreference] = [:],
        read: (String) throws -> Data?
    ) rethrows -> [String: VividCloudPreference] {
        // A deferred defaults observer may itself have captured a late write.
        var local = entries.merging(deletedLayouts) { _, deletion in deletion }
        for key in keys {
            let name = "defaults|" + key
            guard deletedLayouts[name] == nil, HomeLayoutSync.matches(name), let value = try read(key),
                  value != entries[name]?.value else { continue }
            local[name] = entries[name]?.replacingHomeValue(value, writer: writer)
                ?? VividCloudPreference(value: value, modifiedAt: Date(),
                                        writer: newEntryWriter(name, entries: entries, writer: writer))
        }
        return local
    }

    /// A profile's first rows with rules join its layout's current lifetime.
    /// Anything else new starts with none.
    static func newEntryWriter(_ name: String, entries: [String: VividCloudPreference], writer: String) -> String {
        guard entries[name] == nil, let layout = HomeLayoutSync.layoutName(forRules: name) else { return writer }
        return VividCloudPreference.homeWriter(writer, lifetime: entries[layout]?.homeLifetime ?? 0)
    }

    /// A merge keeps its own snapshot across account cleanup. The defaults
    /// observer may capture the same bytes again after two more edits.
    struct Capture {
        let entries: [String: VividCloudPreference]
        /// The defaults keys this capture could read.
        let keys: Set<String>
        let filterEdits: [String: Int]
        /// Credentials this sync has already looked for in every older
        /// Keychain place (see `SharedKeychain.getChecked(_:searched:)`).
        let searched: Set<String>

        init(entries: [String: VividCloudPreference], keys: Set<String>, baseline: Capture? = nil,
             searched: Set<String> = [],
             editCount: (String) -> Int = CalendarTrendingFilterStore.editCount(forKey:)) {
            self.entries = entries
            self.keys = keys
            self.searched = searched
            filterEdits = Dictionary(uniqueKeysWithValues: keys.filter(CalendarTrendingFilterStore.isDefaultsKey).map {
                // Keep the first count through fetches and conflict retries,
                // while taking fresh entries and including new profiles.
                ($0, baseline?.filterEdits[$0] ?? editCount($0))
            })
        }
    }

    /// The Calendar's Trending filter is saved as it's ticked, so one changed
    /// or cleared during the same gap is read again too. It's dated now,
    /// which lets it beat the remote copy the capture would have lost to.
    /// Count edits even when they end on the captured value.
    /// A filter nobody has touched since the capture keeps its entry.
    static func refreshingTrendingFilters(
        _ local: [String: VividCloudPreference], captured: Capture,
        keys: Set<String>, writer: String, now: Date = Date(),
        editCount: (String) -> Int = CalendarTrendingFilterStore.editCount(forKey:),
        read: (String) throws -> Data?
    ) rethrows -> [String: VividCloudPreference] {
        var local = local
        for (key, count) in captured.filterEdits where keys.contains(key) {
            let name = "defaults|" + key
            let value = try read(key)
            guard value != captured.entries[name]?.value || editCount(key) != count else { continue }
            local[name] = VividCloudPreference(value: value, modifiedAt: now, writer: writer)
        }
        return local
    }

    /// Runs `work`, which sets its flag once it has changed what a store
    /// caches, and tells that store on the way out, even when a later step
    /// of the work throws. Nothing changed means nothing is told.
    static func notifying<Value>(
        _ notify: () -> Void, after work: (inout Bool) throws -> Value
    ) rethrows -> Value {
        var changed = false
        defer { if changed { notify() } }
        return try work(&changed)
    }

    static func merge(_ local: [String: VividCloudPreference], _ remote: [String: VividCloudPreference],
                      now: Date = Date()) -> [String: VividCloudPreference] {
        var result = local
        for (name, rhs) in remote {
            guard let lhs = result[name] else { result[name] = rhs; continue }
            if name.hasPrefix(ProviderWatchlistStore.vaultPrefix) {
                result[name] = mergedWatchlist(lhs, rhs, now: now)
            } else if HomeLayoutSync.matches(name) {
                let latest = newer(lhs, rhs)
                result[name] = HomeLayoutSync.merge(latest, latest == lhs ? rhs : lhs)
            } else if LiveChannelsSync.matches(name) {
                let latest = newer(lhs, rhs)
                result[name] = LiveChannelsSync.merge(latest, latest == lhs ? rhs : lhs, now: now)
            } else {
                result[name] = newer(lhs, rhs)
            }
        }
        return result
    }

    private static func newer(_ lhs: VividCloudPreference, _ rhs: VividCloudPreference) -> VividCloudPreference {
        if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt > rhs.modifiedAt ? lhs : rhs }
        return lhs.writer >= rhs.writer ? lhs : rhs
    }

    /// An Emby or Jellyfin watchlist merges item by item, so changes made on
    /// two devices at once all survive. A removed account's empty entry
    /// still wins or loses whole, by date, like every other entry.
    static func mergedWatchlist(_ lhs: VividCloudPreference, _ rhs: VividCloudPreference,
                                now: Date = Date()) -> VividCloudPreference {
        let later = newer(lhs, rhs)
        guard let left = lhs.value.flatMap(ProviderWatchlistPolicy.decoded),
              let right = rhs.value.flatMap(ProviderWatchlistPolicy.decoded) else { return later }
        let merged = ProviderWatchlistPolicy.transported(ProviderWatchlistPolicy.merge(left, right), now: now)
        return VividCloudPreference(value: ProviderWatchlistPolicy.encoded(merged),
                                    modifiedAt: later.modifiedAt, writer: later.writer)
    }
    /// The profile whose remembered OpenSubtitles files go with its key: an
    /// accepted deletion from another device, not yet in this device's
    /// ledger. A key that merely couldn't be read never produces one.
    static func disconnectedSubtitleScope(_ name: String, entry: VividCloudPreference,
                                          ledger: VividCloudPreference?) -> String? {
        let prefix = "keychain|vivid.opensubtitles.key.v1."
        guard name.hasPrefix(prefix), entry.value == nil, ledger != entry else { return nil }
        return String(name.dropFirst(prefix.count))
    }

    /// Credentials a passive capture never deletes: MDBList, OpenSubtitles
    /// and Seerr. Reading one as missing can be Keychain being unavailable,
    /// so only the explicit connect and disconnect record a change of them.
    static func isPluginCredential(_ name: String) -> Bool {
        name.hasPrefix("keychain|vivid.mdblist.key.v1.") ||
        name.hasPrefix("keychain|vivid.opensubtitles.key.v1.") ||
        name.hasPrefix("keychain|vivid.cloud.credential.seerr.")
    }

    /// What the ledger holds for one credential after reading it here.
    static func capturedCredential(
        _ name: String, observed: Data?, previous: VividCloudPreference?,
        bootstrap: Bool, now: Date = Date(), writer: String
    ) -> VividCloudPreference? {
        guard isPluginCredential(name) else {
            return capturedDefault(observed, previous: previous, isHomeLayout: false, bootstrap: bootstrap, now: now, writer: writer)
        }
        return capturedPluginCredential(observed, previous: previous, modifiedAt: bootstrap ? .distantPast : now, writer: writer)
    }

    /// Saves or removes a plugin credential and records it for the vault as
    /// one step. Nothing is touched when the current value can't be read:
    /// the rollback after a failed ledger save needs it, and without it
    /// that rollback would delete a credential it merely couldn't see.
    static func commitCredential(
        _ value: String?, now: Date = Date(), writer: String,
        read: () throws -> String?, write: (String) -> Bool, delete: () -> Bool,
        rollbackFailed: (String) -> Void = { _ in },
        persist: (VividCloudPreference) throws -> Void
    ) throws -> VividCloudPreference {
        let oldValue = try read()
        let written = value.map(write) ?? delete()
        guard written else { throw ServerRegistryError.persistenceFailed }
        let entry = VividCloudPreference(value: value.map { Data($0.utf8) }, modifiedAt: now, writer: writer)
        do { try persist(entry) }
        catch {
            let restored = oldValue.map(write) ?? delete()
            // A refused Connect must not become a new login on the next
            // capture, even if Keychain refused the rollback as well.
            if !restored, let value, value != oldValue { rollbackFailed(value) }
            throw error
        }
        return entry
    }

    /// A missing local credential is not an explicit disconnect. Keep the
    /// last known value so an update or unavailable Keychain cannot erase it.
    static func capturedPluginCredential(_ observed: Data?, previous: VividCloudPreference?,
                                         modifiedAt: Date, writer: String) -> VividCloudPreference? {
        guard let observed else { return previous }
        guard previous?.value != observed else { return previous }
        return VividCloudPreference(value: observed, modifiedAt: modifiedAt, writer: writer)
    }

    static func needsCredentialRestore(_ entry: VividCloudPreference, stored: Data?) -> Bool {
        entry.value != stored
    }

    static func matchesAccountContext(server: String, profile: String,
                                      accountServer: String, accountProfile: String?,
                                      requiresLogin: Bool) -> Bool {
        !requiresLogin && !profile.isEmpty && server == accountServer && profile == accountProfile
    }

    static func ordered(_ identities: [String], preferred: [String]) -> [String] {
        let available = Set(identities)
        var seen = Set<String>()
        return (preferred.filter { available.contains($0) } + identities).filter { seen.insert($0).inserted }
    }
    static func moving(_ identities: [String], id: String, by offset: Int) -> [String] {
        guard offset == -1 || offset == 1,
              let source = identities.firstIndex(of: id),
              identities.indices.contains(source + offset) else { return identities }
        var result = identities
        result.swapAt(source, source + offset)
        return result
    }
    static func isSharedSetting(_ key: String) -> Bool {
        // Silo keeps the keys it reads for Home on the profile, which every
        // device already shares, so a synced copy could only overwrite it.
        !(key.hasPrefix("playback.") || key.hasPrefix("player.") || key.hasPrefix("subtitle."))
            && !SiloLocalInterfaceSettings.serverReadKeys.contains(key)
    }

    // MARK: Tab Bar switches

    /// The Tab Bar switches are edited through `@AppStorage`, which writes the
    /// standard defaults only. Sync writes both stores, so after a value
    /// arrives from another device the App Group copy is the stale one.
    static func isAppStorageDefault(_ key: String) -> Bool {
        ["vivid.mobile.swapMenuUtilities.profile.", "vivid.mobile.showDownloadsTab.profile.",
         "vivid.mobile.showCalendarTab.profile.", "vivid.mobile.showLiveTab.profile."].contains { key.hasPrefix($0) }
    }

    /// The stored value of a synced default. The App Group copy is read first,
    /// except for the Tab Bar switches, whose standard copy is the one the
    /// person edits; a stale App Group copy of those is repaired on the way.
    static func storedDefault(_ key: String, suite: UserDefaults, standard: UserDefaults) -> Any? {
        guard isAppStorageDefault(key), let value = standard.object(forKey: key) else {
            return suite.object(forKey: key) ?? standard.object(forKey: key)
        }
        if suite !== standard, (suite.object(forKey: key) as? NSObject) != (value as? NSObject) {
            suite.set(value, forKey: key)
        }
        return value
    }

    // MARK: Server-backed settings

    /// The top menu and card presentation are saved per kind of device.
    static func isFamilySetting(_ key: String) -> Bool {
        key == SettingKey.navPrimaryMenu.rawValue || key == SettingKey.uiCardPresentation.rawValue
    }

    /// The shared settings to exchange. On Silo the interface settings are on
    /// this device and the rest on the server, so they are read apart: the
    /// menu and cards still sync while the server is unreachable or too old.
    @MainActor
    static func sharedSettingRows(
        keys: [SettingKey], serverId: String,
        fetch: @MainActor ([SettingKey]) async throws -> [EffectiveSettingValue]
    ) async throws -> [EffectiveSettingValue] {
        // A second save can leave the same Boolean marker set. Do not let
        // a row read before that save consume it or take part in apply.
        let revisions = VividCloudPreferences.settingEditRevisions
        let rows: [EffectiveSettingValue]
        if SiloLocalInterfaceSettings.applies(toServerID: serverId) {
            let local = keys.filter { SiloLocalInterfaceSettings.owns($0) }
            let remote = keys.filter { !SiloLocalInterfaceSettings.owns($0) }
            let localRows = local.isEmpty ? [] : try await fetch(local)
            // The next capture asks the server again.
            let remoteRows = remote.isEmpty ? [] : (try? await fetch(remote)) ?? []
            rows = remoteRows + localRows
        } else {
            rows = try await fetch(keys)
        }
        return rows.filter { revisions[$0.key] == VividCloudPreferences.settingEditRevisions[$0.key] }
    }

    /// What the vault and the observation hold for one setting after reading
    /// its row on this device.
    ///
    /// - A device override stays on its device: it is neither recorded nor
    ///   used as the baseline for the family's value underneath it.
    /// - `legacy` seeds this family's entry once where this device has no
    ///   different choice. Its observation may be a device override, so
    ///   only a family observation can establish that this row changed.
    /// - `edited` marks a change the person made here since the last capture.
    ///   It is dated now even with nothing observed before, so it beats an
    ///   older value from another device. Anything else read for the first
    ///   time keeps the lowest priority.
    static func capturedSetting(
        value: Data, scope: SettingScope?, observed: Data?, edited: Bool,
        entry: VividCloudPreference?, legacy: VividCloudPreference? = nil,
        now: Date = Date(), writer: String
    ) -> (entry: VividCloudPreference?, observed: Data?) {
        guard scope != .profileDevice else { return (entry, observed) }
        var entry = entry
        if entry == nil, let legacy, legacy.value != nil, scope == nil || legacy.value == value {
            entry = legacy
        }
        if edited || (observed != nil && observed != value) {
            entry = VividCloudPreference(value: value, modifiedAt: now, writer: writer)
        } else if entry == nil, scope != nil {
            entry = VividCloudPreference(value: value, modifiedAt: .distantPast, writer: writer)
        }
        return (entry, value)
    }

    /// The scope a value from the vault is written at, or nil when it must
    /// not be written: a device's own row never takes a shared value.
    static func settingWriteScope(row scope: SettingScope?, default fallback: SettingScopeIdentity) -> SettingScopeIdentity? {
        switch scope {
        case .profileDevice: return nil
        case .profileClient: return .profileClient
        case .account: return .account
        case .profileLibrary, .profileSeries: return nil
        default: return fallback == .profileDevice ? nil : fallback
        }
    }

    // MARK: Defaults

    /// What the ledger holds for one default after reading it on this device.
    static func capturedDefault(
        _ value: Data?, previous: VividCloudPreference?, isHomeLayout: Bool,
        bootstrap: Bool, now: Date = Date(), writer: String
    ) -> VividCloudPreference? {
        if let previous {
            guard previous.value != value else { return previous }
            return isHomeLayout ? previous.replacingHomeValue(value, writer: writer)
                : VividCloudPreference(value: value, modifiedAt: now, writer: writer)
        }
        guard let value else { return nil }
        return VividCloudPreference(value: value, modifiedAt: bootstrap ? .distantPast : now, writer: writer)
    }

    /// Account cleanup can suspend after capture. A default changed or reset
    /// during that gap is read again and dated now, so the value from another
    /// device the capture would have lost to can't replace it. Home layouts
    /// and the Trending filter have their own checks above. A value the
    /// ledger already holds, such as a cleanup's own deletion, is left alone.
    static func refreshingEditedDefaults(
        _ local: [String: VividCloudPreference], captured: Capture,
        keys: Set<String>, writer: String, now: Date = Date(),
        read: (String) throws -> Data?
    ) rethrows -> [String: VividCloudPreference] {
        var local = local
        for key in captured.keys where keys.contains(key) {
            let name = "defaults|" + key
            guard !HomeLayoutSync.matches(name), !CalendarTrendingFilterStore.isDefaultsKey(key) else { continue }
            let value = try read(key)
            guard value != captured.entries[name]?.value, value != local[name]?.value else { continue }
            // Removing a channel is saved in its list, so a missing list was
            // never given to this device rather than cleared here.
            if value == nil, LiveChannelsSync.matches(name) { continue }
            local[name] = VividCloudPreference(value: value, modifiedAt: now, writer: writer)
        }
        return local
    }

    /// The entries this device keeps after a merge. A default or credential
    /// from another device stays out of the ledger until this device can
    /// apply it (its profile is saved here). The ledger then never holds a
    /// value the device doesn't, which a later capture would read as the
    /// person having deleted it. The vault keeps every entry either way.
    static func ledger(
        _ merged: [String: VividCloudPreference], local: [String: VividCloudPreference],
        applies: (String) -> Bool
    ) -> [String: VividCloudPreference] {
        merged.filter { name, _ in
            local[name] != nil || !(name.hasPrefix("defaults|") || name.hasPrefix("keychain|")) || applies(name)
        }
    }

    /// Whether a merged default is written to this device. An entry an
    /// earlier build received before its profile was saved here is written
    /// once the profile arrives, while its value is still missing.
    static func installsDefault(_ entry: VividCloudPreference, ledger: VividCloudPreference?,
                                newlyEligible: Bool, stored: Data?) -> Bool {
        if ledger != entry { return true }
        return newlyEligible && entry.value != nil && stored == nil
    }
}

/// Values, including credentials, are retained in Keychain and transported
/// only inside the existing CloudKit encrypted account-vault payload.
@MainActor
final class VividCloudPreferences {
    static let shared = VividCloudPreferences()
    private let keychain: SharedKeychain

    init(keychain: SharedKeychain = SharedKeychain(audience: .currentUser)) {
        self.keychain = keychain
    }

    private let ledgerKey = "vivid.cloud.preferences.ledger.v1"
    private let writerKey = "vivid.cloud.preferences.writer.v1"
    private(set) var applying = false
    private var observer: NSObjectProtocol?
    private var pending: Task<Void, Never>?
    private var entries: [String: VividCloudPreference] = [:]
    private var loaded = false
    private var capturedOnce = false
    private var credentialSyncPending = false
    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
    var writer: String {
        if let value = UserDefaults.standard.string(forKey: writerKey) { return value }
        let value = UUID().uuidString
        UserDefaults.standard.set(value, forKey: writerKey)
        return value
    }
    func startObserving() {
        guard observer == nil else { return }
        // No queue: with one, whoever writes a setting waits for the main
        // thread to run this. A store that writes off the main thread while
        // holding its lock (`ProviderWatchlistStore`, `LocalSettingsWrites`)
        // would then wait for a capture that is waiting for that lock.
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { [weak self] notification in
            guard Self.capturesChange(from: notification.object) else { return }
            Task { @MainActor in self?.schedule() }
        }
    }
    /// Two stores never hold a synced preference and are written all through
    /// playback: the health monitor's, every 30 seconds and after every hang,
    /// and the remembered cuts', every 10 seconds. Capturing on each of those
    /// writes kept the main thread busy.
    nonisolated static func capturesChange(from object: Any?) -> Bool {
        guard let changed = object as? UserDefaults else { return true }
        return changed !== AppHealthMonitor.store && changed !== EditionMemory.store
    }
    func schedule() {
        guard !applying else { return }
        pending?.cancel()
        pending = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            let previous = self.entries
            guard (try? self.capture(accounts: TVSavedAccountStore.shared.accounts)) != nil else { return }
            try? await self.captureSharedSettings()
            guard previous != self.entries || self.credentialSyncPending else { return }
            self.credentialSyncPending = false
            await VividCloudAccountSync.shared.synchronize()
        }
    }
    private func load() throws {
        guard !loaded else { return }
        if let raw = keychain.get(ledgerKey) {
            capturedOnce = true
            entries = try JSONDecoder().decode([String: VividCloudPreference].self, from: Data(raw.utf8))
        }
        loaded = true
    }
    private func persist() throws { try persist(entries) }

    private func persist(_ proposed: [String: VividCloudPreference]) throws {
        let data = try Self.encoder.encode(proposed)
        guard let raw = String(data: data, encoding: .utf8), keychain.set(raw, for: ledgerKey) else { throw ServerRegistryError.persistenceFailed }
    }
    private var settingsIdentity: HTTPRequestIdentity?
    private var settingRows: [String: EffectiveSettingValue] = [:]

    private func activeSettingsIdentity() -> HTTPRequestIdentity? {
        guard Self.matchingActiveAccount != nil,
              let server = ServerRegistry.shared.activeServer,
              let profile = AuthService.shared.profileId, !profile.isEmpty,
              AuthService.shared.isLoggedIn else { return nil }
        // The address in use, which `TokenStore` checks the captured one against.
        return HTTPRequestIdentity(serverId: server.id, serverURL: ServerRegistry.shared.route(for: server), profileId: profile,
                                   clientFamily: AppleDeviceIdentity.current.clientFamily)
    }

    /// The vault name for one server-backed setting. On Silo, Vivid's own
    /// interface settings use a separate name: older Vivid builds would
    /// otherwise write them back to Silo's shared rows (changing Silo's own
    /// apps), and values captured from Silo under the old name stay out of
    /// the device store.
    ///
    /// The top menu and card presentation belong to each kind of device, so
    /// their name ends with the device family: an iPhone, an iPad and an
    /// Apple TV each keep their own. Without `family` this is the name older
    /// builds share between every kind of device, which now only seeds a
    /// family that has no entry yet.
    static func settingName(serverId: String, profileId: String, key: String, family: String? = nil) -> String {
        let owner = SiloLocalInterfaceSettings.applies(toServerID: serverId)
            && SiloLocalInterfaceSettings.owns(key)
            ? "vivid-setting|"
            : "setting|"
        let name = owner + Data("\(serverId)|\(profileId)".utf8).base64EncodedString() + "|" + key
        guard let family, VividCloudPreferencePolicy.isFamilySetting(key) else { return name }
        return name + "|" + family
    }

    private static func settingName(_ identity: HTTPRequestIdentity, key: String) -> String {
        settingName(serverId: identity.serverId, profileId: identity.profileId, key: key, family: identity.clientFamily)
    }

    private func settingName(_ identity: HTTPRequestIdentity, key: String) -> String {
        Self.settingName(identity, key: key)
    }

    private static let observedPrefix = "vivid.cloud.observed."
    private static let editedPrefix = "vivid.cloud.edited."

    // Only in-flight reads need a revision. The durable edit marker stays a Boolean.
    fileprivate static var settingEditRevisions: [String: UInt64] = [:]

    /// The person changed or reset this setting on this device. The next
    /// capture dates it now, even when the setting was never read here before.
    static func noteSettingEdit(_ identity: HTTPRequestIdentity, key: SettingKey,
                                defaults: UserDefaults = .standard) {
        settingEditRevisions[key.rawValue, default: 0] &+= 1
        defaults.set(true, forKey: editedPrefix + settingName(identity, key: key.rawValue))
    }

    /// Server-backed UI and metadata preferences use the same vault.
    /// Playback, subtitle and the device's download preferences never enter
    /// this snapshot or its write path.
    func captureSharedSettings() async throws {
        try load()
        guard let identity = activeSettingsIdentity() else { return }
        let keys = SettingKey.allCases.filter { VividCloudPreferencePolicy.isSharedSetting($0.rawValue) }
        let rows = try await VividCloudPreferencePolicy.sharedSettingRows(keys: keys, serverId: identity.serverId) {
            try await VividAPI.shared.getEffectiveValues(keys: $0, requestIdentity: identity).settings
        }
        guard activeSettingsIdentity() == identity else { throw CancellationError() }
        settingsIdentity = identity
        settingRows = Dictionary(rows.map { ($0.key, $0) }, uniquingKeysWith: { _, last in last })
        let defaults = UserDefaults.standard
        var changed = false
        for row in rows where VividCloudPreferencePolicy.isSharedSetting(row.key) && !row.constrained {
            let key = settingName(identity, key: row.key)
            let value = try Self.encoder.encode(row.value)
            let observationKey = Self.observedPrefix + key
            let previous = defaults.data(forKey: observationKey)
            let edited = defaults.bool(forKey: Self.editedPrefix + key)
            // The name older builds share between every kind of device.
            let shared = Self.settingName(serverId: identity.serverId, profileId: identity.profileId, key: row.key)
            let legacy = shared == key ? nil : entries[shared]
            let captured = VividCloudPreferencePolicy.capturedSetting(
                value: value, scope: row.scope, observed: previous, edited: edited,
                entry: entries[key], legacy: legacy, writer: writer)
            if entries[key] != captured.entry { entries[key] = captured.entry; changed = true }
            if previous != captured.observed { defaults.set(captured.observed, forKey: observationKey) }
            if edited, row.scope != .profileDevice { defaults.removeObject(forKey: Self.editedPrefix + key) }
        }
        if changed { try persist() }
    }

    func applySharedSettings() async throws {
        guard let identity = activeSettingsIdentity() else { return }
        try await captureSharedSettings()
        guard activeSettingsIdentity() == identity else { throw CancellationError() }
        var changed = false
        for row in settingRows.values where VividCloudPreferencePolicy.isSharedSetting(row.key) && !row.constrained {
            let name = settingName(identity, key: row.key)
            guard let key = SettingKey(rawValue: row.key), let data = entries[name]?.value else { continue }
            let value = try JSONDecoder().decode(SettingJSONValue.self, from: data)
            guard value != row.value else { continue }
            guard activeSettingsIdentity() == identity else { throw CancellationError() }
            guard let scope = VividCloudPreferencePolicy.settingWriteScope(
                row: row.scope, default: Self.defaultWriteScope(for: key)) else { continue }
            do {
                _ = try await VividAPI.shared.putValue(key: key, scope: scope, value: value,
                                                      mutationId: UUID().uuidString, requestIdentity: identity)
            } catch {
                guard activeSettingsIdentity() == identity else { throw CancellationError() }
                guard UICustomizationPreferences.isPermanentRejection(error) else { continue }
                // The server will never accept this value at this scope, so
                // keep the server's value instead of sending it again on every
                // launch and foreground.
                let serverValue = try Self.encoder.encode(row.value)
                entries[name] = VividCloudPreference(value: serverValue, modifiedAt: Date(), writer: writer)
                UserDefaults.standard.set(serverValue, forKey: Self.observedPrefix + name)
                try persist()
                continue
            }
            guard activeSettingsIdentity() == identity else { throw CancellationError() }
            UserDefaults.standard.set(data, forKey: Self.observedPrefix + name)
            changed = true
        }
        if changed {
            await UICustomizationPreferences.shared.refresh()
            await OverlayPrefsStore.shared.refresh()
        }
    }

    /// Scope for a value that hasn't been saved on the server yet. The top
    /// menu and card presentation belong to each device family, matching
    /// UICustomizationPreferences, and library page state to each device. The
    /// server rejects all of these at profile scope.
    static func defaultWriteScope(for key: SettingKey) -> SettingScopeIdentity {
        switch key {
        case .navPrimaryMenu, .uiCardPresentation: return .profileClient
        case .uiLibraryPageState, .uiRememberLibraryPageState: return .profileDevice
        default: return .profile
        }
    }

    /// The Emby and Jellyfin watchlists of the saved profiles, as vault name
    /// to the provider's storage prefix. Silo keeps its watchlist itself.
    static func watchlistPrefixes(accounts: [TVSavedAccount]) -> [String: String] {
        var result: [String: String] = [:]
        for account in accounts {
            guard let user = account.profile?.id,
                  let prefix = ProviderWatchlistStore.storagePrefix(
                    provider: MediaServerProvider.forServerID(account.serverID),
                    serverID: account.serverID, userID: user) else { continue }
            result[ProviderWatchlistStore.vaultName(prefix: prefix)] = prefix
        }
        return result
    }

    /// Bumped when the vault changes an Emby or Jellyfin watchlist on this
    /// device, so an open Watchlist reloads.
    static let watchlistsChanged = Notification.Name("vivid.cloud.watchlistsChanged")

    /// The titles the active Emby or Jellyfin user took off their watchlist,
    /// on any device, while the removal is still kept. MDBList, Simkl and
    /// Trakt leave such a title alone when they have no record of it yet, where
    /// they would otherwise add it back from their own list.
    func removedProviderWatchlistIDs() -> Set<String> {
        guard let account = Self.matchingActiveAccount else { return [] }
        var removed = Set<String>()
        for prefix in Self.watchlistPrefixes(accounts: [account]).values {
            removed.formUnion(ProviderWatchlistPolicy.removals(ProviderWatchlistStore.document(prefix: prefix) ?? [:]))
        }
        return removed
    }

    /// MDBList, Simkl and Trakt compare the watchlist with what they last saw. On
    /// Emby and Jellyfin they first take in what other devices changed, so a
    /// title removed elsewhere isn't read as still wanted and sent back.
    func refreshProviderWatchlists() async {
        guard MediaServerProvider.active.usesNativeUser, !applying else { return }
        await VividCloudAccountSync.shared.synchronize()
    }

    func defaultsKeys(accounts: [TVSavedAccount], remoteNames: [String] = []) -> Set<String> {
        var keys = Set<String>()
        let storedKeys = Set(UserDefaults.standard.dictionaryRepresentation().keys)
            .union(SharedStorage.suite.dictionaryRepresentation().keys)
        let candidateKeys = storedKeys.union(remoteNames.filter { $0.hasPrefix("defaults|") }.map { String($0.dropFirst(9)) })
        // Only names within the explicit profile allowlist are inspected.

        for account in accounts {
            guard let profile = account.profile?.id else { continue }
            let suffix = "\(account.serverID).\(profile)"
            keys.formUnion(["tvos.homeSections.v1.\(suffix)", "tvos.homeSections.v2.\(suffix)", HomeLayoutSync.rulesPrefix + suffix, "tvos.homeSpotlight.v1.\(suffix)", "tvos.homeStudiosNetworks.v1.\(suffix)", "tvos.homeCollections.v1.\(suffix)", "tvos.homeCards.v1.\(suffix)", "tvos.homeCards.v1.\(suffix).captions"])
            keys.insert(LiveChannelsSync.key(server: account.serverID, profile: profile))
            keys.insert(LibraryRowOrderStore.defaultsKey(serverId: account.serverID, profileId: profile))
            keys.insert(CalendarTrendingFilterStore.defaultsKey(serverId: account.serverID, profileId: profile))
            for key in storedKeys {
                for prefix in ["ios.browsePrefs.", "tv.browsePrefs."] where key.hasPrefix(prefix + suffix + ".") {
                    let canonical = "vivid.browsePrefs." + String(key.dropFirst(prefix.count))
                    if !SharedDefaults.shared.containsObject(forKey: canonical),
                       let value = SharedStorage.suite.object(forKey: key) ?? UserDefaults.standard.object(forKey: key) {
                        SharedStorage.suite.set(value, forKey: canonical)
                        UserDefaults.standard.set(value, forKey: canonical)
                    }
                    SharedDefaults.shared.removeObject(forKey: key)
                    keys.insert(canonical)
                }
            }
            keys.formUnion(candidateKeys.filter { $0.hasPrefix("vivid.browsePrefs." + suffix + ".") && ($0.hasSuffix(".state") || $0.hasSuffix(".preserve")) })
            let scope = Data("\(account.serverID)|\(profile)".utf8).base64EncodedString()
            keys.formUnion(["vivid.mobile.swapMenuUtilities.profile.\(scope)", "vivid.mobile.showDownloadsTab.profile.\(scope)", "vivid.mobile.showCalendarTab.profile.\(scope)", "vivid.mobile.showLiveTab.profile.\(scope)"])
        }
        return keys
    }
    private func credentialKeys(accounts: [TVSavedAccount]) -> Set<String> {
        var searched = Set<String>()
        return credentialKeys(accounts: accounts, searched: &searched)
    }

    private func credentialKeys(accounts: [TVSavedAccount], searched: inout Set<String>) -> Set<String> {
        var result = Set<String>()
        for account in accounts {
            guard let profile = account.profile?.id else { continue }
            let scope = Data("\(account.serverID)|\(profile)".utf8).base64EncodedString()
            // TMDb keys aren't used any more. Still listed, so one saved by an
            // earlier version is retired through the vault and with the account.
            let tmdb = Self.credentialKey("tmdb", server: account.serverID, profile: profile)
            let seerr = Self.credentialKey("seerr", server: account.serverID, profile: profile)
            // An old global credential has no provable owner. Never assign it
            // to whichever account happens to become active first.
            let tmdbAliases = ["vivid.tmdb.credential.v1.profile." + scope]
            let seerrAliases = [account.id, profile].map { context in
                let raw = [account.serverID, context, profile].joined(separator: "\u{0}")
                return "vivid.seerr." + SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
            }
            migrateCredential(tmdb, aliases: tmdbAliases, searched: &searched)
            migrateCredential(seerr, aliases: seerrAliases, searched: &searched)
            let pluginScope = Self.pluginScope(server: account.serverID, user: account.userID, profile: profile)
            result.formUnion([tmdb, seerr, "vivid.mdblist.key.v1." + pluginScope,
                              "vivid.opensubtitles.key.v1." + pluginScope])
        }
        return result
    }
    /// Never expose a reset to the defaults observer or a later sync unless
    /// credential cleanup and the durable ledger write both succeeded.
    static func commitDeletion(
        _ proposed: [String: VividCloudPreference],
        credentials: Set<String>,
        delete: (String) -> Bool,
        persist: ([String: VividCloudPreference]) throws -> Void
    ) throws -> [String: VividCloudPreference] {
        for key in credentials {
            guard delete(key) else { throw ServerRegistryError.persistenceFailed }
        }
        try persist(proposed)
        return proposed
    }

    /// `deletedAt` is when another device removed the profile, when this
    /// runs for a deletion that arrived through the vault. A watchlist
    /// changed on this device after that time is kept and still sent.
    @discardableResult
    func removeAccountPreferences(_ account: TVSavedAccount, deletedAt: Date? = nil,
                                  deleting: Set<String> = []) throws -> Date {
        try load()
        let defaults = defaultsKeys(accounts: [account])
        let credentials = credentialKeys(accounts: [account])
        let profile = account.profile?.id ?? ""
        let scope = Data("\(account.serverID)|\(profile)".utf8).base64EncodedString() + "|"
        let eligible = Set(defaults.map { "defaults|" + $0 } + credentials.map { "keychain|" + $0 })
            .union(entries.keys.filter { $0.hasPrefix("setting|" + scope) || $0.hasPrefix("vivid-setting|" + scope) })
        let deletion = VividCloudPreference.homeDeletion(at: deletedAt ?? Date(), writer: writer)
        var proposed = entries
        var listsToRemove: [String] = []
        // Live's channels merge one by one, so their list has to say when it
        // was cleared, here and in the vault.
        let clearedChannels = LiveChannelsDocument.cleared(at: deletion.modifiedAt)
        // Someone who never made a channel has nothing to clear.
        let hadChannels = eligible.contains { key in
            LiveChannelsSync.matches(key)
                && (entries[key] != nil || SharedDefaults.shared.containsObject(forKey: String(key.dropFirst("defaults|".count))))
        }
        for key in eligible where hadChannels || !LiveChannelsSync.matches(key) {
            proposed[key] = HomeLayoutSync.matches(key) ? deletion
                : VividCloudPreference(value: LiveChannelsSync.matches(key) ? LiveChannelsSync.value(of: clearedChannels) : nil,
                                       modifiedAt: Date(), writer: writer)
        }
        // The watchlist goes with the profile, here and on the person's other devices.
        for (name, prefix) in Self.watchlistPrefixes(accounts: [account])
        where entries[name] != nil || ProviderWatchlistStore.exists(prefix: prefix) {
            if let deletedAt, let document = ProviderWatchlistStore.document(prefix: prefix),
               let changed = ProviderWatchlistPolicy.lastChange(document), changed > deletedAt {
                continue
            }
            proposed[name] = VividCloudPreference(value: nil, modifiedAt: deletedAt ?? Date(), writer: writer)
            listsToRemove.append(prefix)
        }
        // Reconcile removes deleted identities from the winning order.
        // Dating this device's copy here could overwrite a newer move.
        entries = try Self.commitDeletion(proposed, credentials: credentials, delete: keychain.delete, persist: persist)
        for prefix in listsToRemove { ProviderWatchlistStore.remove(prefix: prefix) }
        for key in defaults {
            if LiveChannelsSync.matches("defaults|" + key), hadChannels, let data = clearedChannels.encoded {
                SharedDefaults.shared.set(data, forKey: key)
            } else {
                SharedDefaults.shared.removeObject(forKey: key)
            }
        }
        // Simkl's and Trakt's sign-ins are per device and never in the vault, so they're removed here.
        if !profile.isEmpty {
            let scope = Self.pluginScope(server: account.serverID, user: account.userID, profile: profile)
            // A sign-in Keychain wouldn't delete is tried again on later syncs.
            let pending = PendingCredentialDeletions(keychain: keychain)
            if !SimklSyncStore.forget(scope: scope) {
                pending.note(SimklSyncStore.tokenKeychainAccount(scope))
            }
            if !TraktSyncStore.forget(scope: scope) {
                pending.note(TraktTokenVault.key(scope))
            }
        }
        if !profile.isEmpty { removeLocalState(account, profile: profile, deleting: deleting) }
        if !profile.isEmpty { StudiosNetworksStore.removeCache(server: account.serverID, profile: profile) }
        if !profile.isEmpty { HomeCollectionsStore.removeCache(server: account.serverID, profile: profile) }
        if !profile.isEmpty { HomeSeriesBackdrops.removeCache(server: account.serverID, profile: profile) }
        if !profile.isEmpty { LiveDiskCache.removeAll(server: account.serverID, profile: profile) }
        LivePlaylistStore.removeAll(of: account, accounts: TVSavedAccountStore.shared.accounts, deleting: deleting)
        LiveStore.channelsChangedElsewhere()
        TVHomeCardPreferences.shared.cloudPreferencesChanged()
        CalendarTrendingFilterStore.shared.cloudPreferencesChanged()
        return deletion.modifiedAt
    }

    /// What only this device keeps for a removed profile, which no vault
    /// entry covers: remembered subtitle files, MDBList's sync position, the
    /// menu and card cache with its queued writes, the provider's local
    /// setting rows, sync's own observations, and the player and download
    /// preferences. Safe to run again.
    private func removeLocalState(_ account: TVSavedAccount, profile: String, deleting: Set<String>) {
        let plugin = Self.pluginScope(server: account.serverID, user: account.userID, profile: profile)
        OpenSubtitlesSelectionMemory.shared.clear(scope: plugin)
        MDBListSyncStore.forget(scope: plugin)
        SiloServerTrackers.shared.forget(scope: plugin)
        for user in Set([account.userID, profile]) {
            EmbyLocalPreferences.forget(serverID: account.serverID, userID: user)
            JellyfinLocalPreferences.forget(serverID: account.serverID, userID: user)
            NextUpReturns.shared.forget(serverID: account.serverID, userID: user)
        }
        // Another saved card can use the same server and profile, and
        // these are kept per server and profile, so they stay for it.
        let stillUsed = Self.stillUsesProfile(of: account, accounts: TVSavedAccountStore.shared.accounts, deleting: deleting)
        guard !stillUsed else { return }
        Self.forgetSettingObservations(serverID: account.serverID, profileID: profile)
        UICustomizationPreferences.shared.forget(serverID: account.serverID, profileID: profile)
        SiloLocalInterfaceSettings.forget(serverId: account.serverID, profileId: profile)
        // The player and download preferences are kept under the server's
        // main address, which is read here while the server is still saved.
        guard let server = ServerRegistry.shared.entry(with: account.serverID),
              let scope = PlayerSettings.scopeIdentifier(
                serverURL: server.url, profileID: profile, deviceID: AppleDeviceIdentity.current.id) else { return }
        PlayerSettings.shared.forget(scopeID: scope)
        DownloadSettings.shared.forget(scope: scope)
    }

    static func stillUsesProfile(of account: TVSavedAccount, accounts: [TVSavedAccount], deleting: Set<String>) -> Bool {
        accounts.contains {
            $0.id != account.id && $0.serverID == account.serverID && $0.profile?.id == account.profile?.id
                && !deleting.contains(VividCloudAccountIdentity.key(for: $0))
        }
    }

    /// Removes what sync last observed, and any edit mark, for every
    /// server-backed setting of one profile.
    static func forgetSettingObservations(serverID: String, profileID: String, defaults: UserDefaults = .standard) {
        let scope = Data("\(serverID)|\(profileID)".utf8).base64EncodedString() + "|"
        let prefixes = [observedPrefix, editedPrefix].flatMap { kind in
            ["setting|", "vivid-setting|"].map { kind + $0 + scope }
        }
        for key in defaults.dictionaryRepresentation().keys where prefixes.contains(where: key.hasPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    /// `PendingCredentialDeletions.usable`, without searching the older
    /// places again for an item this sync has already looked for there.
    private func usableCredential(_ key: String, searched: inout Set<String>) -> String? {
        let value = try? keychain.getChecked(key, searched: &searched)
        return PendingCredentialDeletions(keychain: keychain).blocks(key, value: value) ? nil : value
    }

    private func migrateCredential(_ key: String, aliases: [String], searched: inout Set<String>) {
        if let saved = entries["keychain|" + key], saved.value == nil {
            for alias in aliases { _ = keychain.delete(alias) }
            return
        }
        // A key that can't be read right now is not a missing one: copying
        // an older alias over it, or deleting the aliases, waits for a read.
        var current: String?
        do { current = try keychain.getChecked(key, searched: &searched) } catch { return }
        if current == nil {
            for alias in aliases {
                if let value = try? keychain.getChecked(alias, searched: &searched), keychain.set(value, for: key) { current = value; break }
            }
        }
        if current != nil {
            for alias in aliases { _ = keychain.delete(alias) }
        }
    }
    nonisolated static func pluginScope(server: String, user: String, profile: String) -> String {
        let data = try! JSONEncoder().encode([server, user, profile])
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func credentialKey(_ name: String, server: String, profile: String) -> String {
        let scope = Data("\(server)|\(profile)".utf8).base64EncodedString()
        return "vivid.cloud.credential.\(name).\(scope)"
    }
    static var matchingActiveAccount: TVSavedAccount? {
        guard AuthService.shared.isLoggedIn,
              let account = TVSavedAccountStore.shared.activeAccount,
              let server = ServerRegistry.shared.activeServerId,
              let profile = AuthService.shared.profileId,
              VividCloudPreferencePolicy.matchesAccountContext(
                server: server, profile: profile, accountServer: account.serverID,
                accountProfile: account.profile?.id, requiresLogin: account.requiresLogin
              ) else { return nil }
        return account
    }
    static func activeCredentialKey(_ name: String) -> String? {
        guard let account = matchingActiveAccount, let profile = account.profile?.id else { return nil }
        return credentialKey(name, server: account.serverID, profile: profile)
    }
    private func encodedDefault(_ key: String) throws -> Data? {
        guard let value = VividCloudPreferencePolicy.storedDefault(
            key, suite: SharedStorage.suite, standard: .standard) else { return nil }
        // A damaged channel list counts as missing, so the vault's replaces it.
        if LiveChannelsSync.matches("defaults|" + key), let data = value as? Data, !LiveChannelsSync.isWhole(data) { return nil }
        return try PropertyListSerialization.data(fromPropertyList: ["value": value], format: .binary, options: 0)
    }
    /// The order the ledger holds under `key`, when it can be read.
    private func storedOrder(_ key: String) -> [String]? {
        entries[key]?.value.flatMap { try? JSONDecoder().decode([String].self, from: $0) }
    }

    /// The saved-profile order to record for `accounts`, in their order here.
    /// Profiles this device doesn't hold keep their places.
    private func order(for accounts: [TVSavedAccount]) -> (legacy: [String], full: [String]?) {
        VividCloudAccountOrder.values(for: accounts, storedLegacy: storedOrder(VividCloudAccountOrder.legacyKey),
                                      storedFull: storedOrder(VividCloudAccountOrder.fullKey))
    }

    /// Explicit moves must beat the bootstrap order, even before first capture.
    func setAccountOrder(_ accounts: [TVSavedAccount]) throws {
        try load()
        let previous = entries
        let now = Date()
        let order = order(for: accounts)
        entries[VividCloudAccountOrder.legacyKey] = VividCloudPreference(
            value: try Self.encoder.encode(order.legacy), modifiedAt: now, writer: writer
        )
        if let full = order.full {
            entries[VividCloudAccountOrder.fullKey] = VividCloudPreference(
                value: try Self.encoder.encode(full), modifiedAt: now, writer: writer
            )
        } else if entries[VividCloudAccountOrder.fullKey]?.value != nil {
            entries[VividCloudAccountOrder.fullKey] = VividCloudPreference(value: nil, modifiedAt: now, writer: writer)
        }
        do { try persist() }
        catch { entries = previous; throw error }
    }

    /// Record explicit plugin edits immediately, including disconnect tombstones.
    /// Background observation cannot distinguish a missing key from a failed read.
    func setPluginCredential(_ value: String?, for key: String) throws {
        try load()
        let name = "keychain|" + key
        let previous = entries[name]
        let pending = PendingCredentialDeletions(keychain: keychain)
        do {
            entries[name] = try VividCloudPreferencePolicy.commitCredential(
                value, writer: writer,
                read: { try pending.usableChecked(key) }, write: { keychain.set($0, for: key) },
                delete: { keychain.delete(key) },
                rollbackFailed: { rejected in
                    if key.hasPrefix("vivid.cloud.credential.seerr.") { pending.note(key, value: rejected) }
                },
                persist: { entries[name] = $0; try persist() })
            pending.settle(key)
        } catch {
            entries[name] = previous
            throw error
        }
        credentialSyncPending = true
        schedule()
    }

    /// TMDb keys aren't used any more: Vivid's relay answers every TMDb lookup.
    nonisolated static func isRetiredCredential(_ key: String) -> Bool {
        key.hasPrefix("vivid.cloud.credential.tmdb.")
    }

    /// Deletes the TMDb key an earlier version saved for any saved account
    /// on this device, and records each deletion so the vault removes it from
    /// the person's other devices too. Keys arriving from the vault later are
    /// turned away in `reconcile`.
    func retireTMDbKeys() {
        guard !applying, (try? load()) != nil else { return }
        var changed = false
        for key in credentialKeys(accounts: TVSavedAccountStore.shared.accounts) where Self.isRetiredCredential(key) {
            let name = "keychain|" + key
            let stored = keychain.get(key) != nil
            if stored { _ = keychain.delete(key) }
            guard stored || entries[name]?.value != nil else { continue }
            entries[name] = VividCloudPreference(value: nil, modifiedAt: Date(), writer: writer)
            changed = true
        }
        guard changed, (try? persist()) != nil else { return }
        credentialSyncPending = true
        schedule()
    }

    func capture(accounts: [TVSavedAccount], baseline: VividCloudPreferencePolicy.Capture? = nil) throws -> VividCloudPreferencePolicy.Capture {
        let started = DispatchTime.now()
        defer { Self.recordSlowCapture(milliseconds: LaunchTimeline.milliseconds(since: started)) }
        try load()
        var values: [String: Data] = [:]
        let keys = defaultsKeys(accounts: accounts)
        var searched = baseline?.searched ?? []
        let credentials = credentialKeys(accounts: accounts, searched: &searched)
        for key in keys { values["defaults|" + key] = try encodedDefault(key) }
        for key in credentials {
            values["keychain|" + key] = usableCredential(key, searched: &searched).map { Data($0.utf8) }
        }
        var eligible = Set(keys.map { "defaults|" + $0 } + credentials.map { "keychain|" + $0 })
        if !accounts.isEmpty {
            eligible.formUnion([VividCloudAccountOrder.legacyKey, VividCloudAccountOrder.fullKey])
            let order = order(for: accounts)
            values[VividCloudAccountOrder.legacyKey] = try Self.encoder.encode(order.legacy)
            values[VividCloudAccountOrder.fullKey] = try order.full.map { try Self.encoder.encode($0) }
        }
        var changed = false
        for key in eligible {
            let value = values[key]
            if key.hasPrefix("keychain|") {
                let observation = VividCloudPreferencePolicy.capturedCredential(
                    key, observed: value, previous: entries[key], bootstrap: !capturedOnce, writer: writer)
                if entries[key] != observation { entries[key] = observation; changed = true }
                continue
            }
            // Vivid never clears a Home layout or its rows with rules by hand:
            // an emptied one is still stored, and deleting a profile records
            // that itself. So a missing one was never given to this device,
            // such as after 1.0.2, which kept every entry in its ledger and
            // wrote only the ones it knew. `reconcile` installs it.
            // The same goes for Live's channels, whose removals are kept in
            // their list.
            if value == nil, HomeLayoutSync.matches(key) || LiveChannelsSync.matches(key) { continue }
            let observation = VividCloudPreferencePolicy.capturedDefault(
                value, previous: entries[key], isHomeLayout: HomeLayoutSync.matches(key), bootstrap: !capturedOnce,
                writer: VividCloudPreferencePolicy.newEntryWriter(key, entries: entries, writer: writer))
            if entries[key] != observation { entries[key] = observation; changed = true }
        }
        for (name, prefix) in Self.watchlistPrefixes(accounts: accounts) {
            guard let document = ProviderWatchlistStore.document(prefix: prefix) else { continue }
            let value = ProviderWatchlistPolicy.encoded(ProviderWatchlistPolicy.transported(document, now: Date()))
            guard entries[name]?.value != value else { continue }
            // Dated by the list's own latest change, not by when it was
            // captured: a list nobody has changed since a profile was
            // removed must not outlive that removal, and a title added
            // after it must.
            entries[name] = VividCloudPreference(value: value, modifiedAt: ProviderWatchlistPolicy.lastChange(document) ?? .distantPast,
                                                 writer: writer)
            changed = true
        }
        capturedOnce = true
        if changed { try persist() }
        return .init(entries: entries, keys: keys, baseline: baseline, searched: searched)
    }
    /// Capture reads Keychain and both settings stores on the main thread, so
    /// a slow pass is logged where a freeze report will show it.
    private static let slowCaptureThresholdMs = 250
    private static func recordSlowCapture(milliseconds: Int) {
        guard milliseconds >= slowCaptureThresholdMs else { return }
        DiagTrace.breadcrumb(
            .essential,
            level: .warning,
            category: .lifecycle,
            tag: "CloudPreferences",
            message: "preference capture slow",
            attrs: ["duration_ms": .int(milliseconds)]
        )
    }
    /// Keep the original ledger deletions across asynchronous account cleanup.
    func homeDeletions(for account: TVSavedAccount) -> [String: VividCloudPreference] {
        var result: [String: VividCloudPreference] = [:]
        for key in defaultsKeys(accounts: [account]) {
            let name = "defaults|" + key
            if HomeLayoutSync.matches(name), let entry = entries[name], entry.value == nil {
                result[name] = entry
            }
        }
        return result
    }

    func reconcile(_ remote: [String: VividCloudPreference], accounts: [TVSavedAccount],
                   captured: VividCloudPreferencePolicy.Capture,
                   deletedLayouts: [String: VividCloudPreference] = [:],
                   deletedAccounts: Set<String> = [], localSignIns: [String: Date] = [:]) throws -> [String: VividCloudPreference] {
        // The Trending filter is cached by the Calendar, and reconcile writes
        // it to defaults before the ledger is saved. The cache is dropped
        // whenever it was written, even if that save or a later write fails.
        try VividCloudPreferencePolicy.notifying({ CalendarTrendingFilterStore.shared.cloudPreferencesChanged() }) { filterChanged in
            try reconcile(remote, accounts: accounts, captured: captured, deletedLayouts: deletedLayouts, localSignIns: localSignIns,
                          deletedAccounts: deletedAccounts, trendingFilterChanged: &filterChanged)
        }
    }

    private func reconcile(_ remote: [String: VividCloudPreference], accounts: [TVSavedAccount],
                           captured: VividCloudPreferencePolicy.Capture,
                           deletedLayouts: [String: VividCloudPreference], localSignIns: [String: Date],
                           deletedAccounts: Set<String>, trendingFilterChanged: inout Bool) throws -> [String: VividCloudPreference] {
        try load()
        let keys = defaultsKeys(accounts: accounts, remoteNames: Array(remote.keys))
        var local = try VividCloudPreferencePolicy.refreshingHomeLayouts(
            entries, keys: keys, writer: writer, deletedLayouts: deletedLayouts, read: encodedDefault
        )
        local = try VividCloudPreferencePolicy.refreshingTrendingFilters(
            local, captured: captured, keys: keys, writer: writer, read: encodedDefault
        )
        local = try VividCloudPreferencePolicy.refreshingEditedDefaults(
            local, captured: captured, keys: keys, writer: writer, read: encodedDefault
        )
        var candidates = local.filter { key, value in
            remote[key] == nil || value.modifiedAt != .distantPast ||
                ((HomeLayoutSync.matches(key) || LiveChannelsSync.matches(key)) && remote[key]?.value != nil && value.value != nil)
        }
        for scope in accounts.compactMap(VividHomeScope.init) {
            guard let signIn = localSignIns[scope.identity] else { continue }
            for name in scope.names {
                guard let previous = local[name], let reset = remote[name],
                      let fresh = HomeLayoutSync.afterSignIn(previous, reset: reset, signIn: signIn, writer: writer)
                else { continue }
                candidates[name] = fresh
            }
        }
        var merged = VividCloudPreferencePolicy.merge(candidates, remote)
        // Deletion is independent of moves. Keep the winner's date and writer
        // so a retry against another device's more recent order can still win.
        if !deletedAccounts.isEmpty {
            for key in [VividCloudAccountOrder.legacyKey, VividCloudAccountOrder.fullKey] {
                guard let data = merged[key]?.value,
                      let order = try? JSONDecoder().decode([String].self, from: data),
                      order.contains(where: deletedAccounts.contains) else { continue }
                merged[key]?.value = try Self.encoder.encode(order.filter { !deletedAccounts.contains($0) })
            }
        }
        // Cleanup may leave a signed-out card for retry. It must not restore
        // defaults or upload edits made while its local data was being cleared.
        for (name, deletion) in deletedLayouts {
            merged[name] = deletion
            SharedDefaults.shared.removeObject(forKey: String(name.dropFirst("defaults|".count)))
        }
        var searched = captured.searched
        let credentials = credentialKeys(accounts: accounts, searched: &searched)
        applying = true
        defer { applying = false }
        var changed = false
        for (name, entry) in merged {
            if name.hasPrefix("defaults|"), keys.contains(String(name.dropFirst(9))) {
                let key = String(name.dropFirst(9))
                // Only a profile that arrived during this sync needs the read,
                // and a Home layout or Live's channels, which `capture` can
                // leave missing.
                let newlyEligible = !captured.keys.contains(key) || HomeLayoutSync.matches(name) || LiveChannelsSync.matches(name)
                guard VividCloudPreferencePolicy.installsDefault(
                    entry, ledger: local[name], newlyEligible: newlyEligible,
                    stored: newlyEligible && local[name] == entry ? try encodedDefault(key) : nil
                ) else { continue }
                if let data = entry.value {
                    let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                    guard let value = (plist as? [String: Any])?["value"] else { continue }
                    SharedStorage.suite.set(value, forKey: key)
                    UserDefaults.standard.set(value, forKey: key)
                } else { SharedDefaults.shared.removeObject(forKey: key) }
                changed = true
                if CalendarTrendingFilterStore.isDefaultsKey(key) { trendingFilterChanged = true }
            } else if name.hasPrefix("keychain|"), credentials.contains(String(name.dropFirst(9))),
                      Self.isRetiredCredential(String(name.dropFirst(9))) {
                // Never restore a TMDb key from another device. Answer with a
                // deletion, which this sync uploads, so that device drops it too.
                let key = String(name.dropFirst(9))
                if keychain.get(key) != nil { _ = keychain.delete(key); changed = true }
                if entry.value != nil {
                    merged[name] = VividCloudPreference(value: nil, modifiedAt: Date(), writer: writer)
                }
            } else if name.hasPrefix("keychain|"), credentials.contains(String(name.dropFirst(9))) {
                let key = String(name.dropFirst(9))
                let pending = PendingCredentialDeletions(keychain: keychain)
                // A disconnect must also reach a copy that turned up in an
                // older place since the last search, so it searches again.
                let stored = (entry.value == nil ? pending.usable(key) : usableCredential(key, searched: &searched))
                    .map { Data($0.utf8) }
                guard local[name] != entry || VividCloudPreferencePolicy.needsCredentialRestore(entry, stored: stored) else { continue }
                if let value = entry.value {
                    guard let text = String(data: value, encoding: .utf8), keychain.set(text, for: key) else { throw ServerRegistryError.persistenceFailed }
                } else if !keychain.delete(key) { throw ServerRegistryError.persistenceFailed }
                pending.settle(key)
                // Disconnected on another device: the files remembered for
                // that profile go too, whether or not it is the active one.
                if let scope = VividCloudPreferencePolicy.disconnectedSubtitleScope(name, entry: entry, ledger: local[name]) {
                    OpenSubtitlesSelectionMemory.shared.clear(scope: scope)
                }
                changed = true
            }
        }
        var watchlistChanged = false
        for (name, prefix) in Self.watchlistPrefixes(accounts: accounts) {
            guard let entry = merged[name] else { continue }
            guard let remote = entry.value.flatMap(ProviderWatchlistPolicy.decoded) else {
                guard entry.value == nil, local[name] != entry,
                      let document = ProviderWatchlistStore.document(prefix: prefix) else { continue }
                if let changed = ProviderWatchlistPolicy.lastChange(document), changed > entry.modifiedAt {
                    // A title was added or removed here after the profile
                    // was removed elsewhere, so the list stays and is sent.
                    merged[name] = VividCloudPreference(
                        value: ProviderWatchlistPolicy.encoded(ProviderWatchlistPolicy.transported(document, now: Date())),
                        modifiedAt: changed, writer: writer)
                } else {
                    // The profile was removed on another device after this list last changed.
                    ProviderWatchlistStore.remove(prefix: prefix)
                    watchlistChanged = true
                }
                continue
            }
            // Merged with the device's own list, not the last captured copy,
            // so a change made since the capture isn't written over.
            let applied = ProviderWatchlistStore.apply(remote, prefix: prefix)
            let value = ProviderWatchlistPolicy.encoded(ProviderWatchlistPolicy.transported(applied.document, now: Date()))
            if value != entry.value {
                merged[name] = VividCloudPreference(
                    value: value,
                    modifiedAt: max(entry.modifiedAt, ProviderWatchlistPolicy.lastChange(applied.document) ?? .distantPast),
                    writer: writer)
            }
            if applied.listChanged { watchlistChanged = true }
        }
        // Before the ledger is saved: the lists themselves have already
        // changed, so the reload must happen even if that save fails.
        var heldSections: [ResolvedSection]?
        if watchlistChanged {
            // This also drops Home's rows, which a row turned on below needs.
            heldSections = ResponseCache.shared.get(CacheKey.homeSections, as: SectionsResponse.self)?.sections
            ResponseCache.shared.remove(CacheKey.watchlist)
            ResponseCache.shared.invalidateAllItemMetadata()
            NotificationCenter.default.post(name: Self.watchlistsChanged, object: nil)
        }
        let ledger = VividCloudPreferencePolicy.ledger(merged, local: local) { name in
            let key = String(name.dropFirst(9))
            return name.hasPrefix("defaults|") ? keys.contains(key) : credentials.contains(key)
        }
        if entries != ledger { entries = ledger; try persist() }
        if changed {
            let turnedOn = HomeSectionPreferences.shared.reloadAfterSync()
            TVHomeSpotlightPreferences.shared.refresh(force: true)
            if !turnedOn.isEmpty { TVHomeMetadataCache.shared.reconcilePreferences(turnedOn: turnedOn, held: heldSections) }
            StudiosNetworksStore.shared.refresh(force: true)
            HomeCollectionsStore.shared.refresh(force: true)
            LiveStore.channelsChangedElsewhere()
            TVHomeCardPreferences.shared.cloudPreferencesChanged()
            LibraryRowOrderStore.shared.cloudPreferencesChanged()
            TVTMDbStore.shared.reloadForCurrentProfile(force: true)
            TVSeerrConnectionStore.shared.cloudPreferencesChanged()
            MDBListSyncStore.shared.reload()
            OpenSubtitlesStore.shared.reload()
            NotificationCenter.default.post(name: .homeSectionsShouldRefresh, object: nil)
        }
        return merged
    }
}
#endif
