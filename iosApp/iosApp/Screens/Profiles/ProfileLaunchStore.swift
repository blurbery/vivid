import Foundation
import Observation
import os
#if os(tvOS)
import TVServices
#endif

/// When Vivid asks which profile is watching, and which profile it last
/// used on each server. Every change is written straight back to shared
/// defaults; a change that can't be saved is undone, except clearing a
/// server's selection-required mark, which stays cleared in memory either way.
/// Main actor only, because SwiftUI reads it there.
@MainActor
@Observable
final class ProfileLaunchPreferences {
    static let shared = ProfileLaunchPreferences()

    private(set) var state: ProfileLaunchState

    @ObservationIgnored private let defaults: SharedDefaults
    @ObservationIgnored private let persistenceOverride: ((ProfileLaunchState) -> Bool)?
    @ObservationIgnored private let stateDidChange: @MainActor () -> Void
    @ObservationIgnored private var hasPendingChangeNotice = false

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.vivid.app",
        category: "ProfileLaunchPreferences"
    )

    /// `stateDidChange` tells the Home Screen surfaces (Top Shelf on Apple
    /// TV) that the saved state changed; tests pass their own.
    init(
        defaults: SharedDefaults = .shared,
        persistenceOverride: ((ProfileLaunchState) -> Bool)? = nil,
        stateDidChange: @escaping @MainActor () -> Void = ProfileLaunchPreferences.tellSurfaces
    ) {
        self.defaults = defaults
        self.persistenceOverride = persistenceOverride
        self.stateDidChange = stateDidChange
        state = ProfileLaunchState.load(from: defaults)
        save()
    }

    var behavior: ProfileLaunchBehavior {
        get { state.behavior }
        set {
            guard newValue != state.behavior else { return }
            let previous = state
            state.behavior = newValue
            if newValue == .automatic { state.backgroundedAt = nil }
            if !save() {
                state = previous
                save()
            }
        }
    }

    func rememberedProfile(for serverID: String?) -> RememberedProfile? {
        guard let serverID else { return nil }
        return state.rememberedByServerID[serverID]
    }

    func resolution(
        for serverID: String,
        accountEpoch: String?,
        hasStoredProfileToken: Bool,
        knownProfileIDs: Set<String>? = nil,
        now: Date = .now
    ) -> ProfileLaunchResolution {
        state.resolution(
            for: serverID,
            accountEpoch: accountEpoch,
            hasStoredProfileToken: hasStoredProfileToken,
            knownProfileIDs: knownProfileIDs,
            now: now
        )
    }

    func requiresSelectionAfterBackground(at now: Date = .now) -> Bool {
        state.requiresSelectionAfterBackground(at: now)
    }

    @discardableResult
    func remember(profileID: String, requiresPIN: Bool, accountEpoch: String, for serverID: String) -> Bool {
        let previous = state
        state.rememberedByServerID[serverID] = RememberedProfile(
            profileID: profileID,
            requiredPINAtSelection: requiresPIN,
            accountEpoch: accountEpoch
        )
        state.selectionRequiredServerIDs.remove(serverID)
        state.backgroundedAt = nil
        return commit(undoingTo: previous)
    }

    @discardableResult
    func markBackgrounded(at date: Date = .now) -> Bool {
        guard state.behavior != .automatic else { return clearBackgroundedAt() }
        let previous = state
        state.backgroundedAt = date
        return commit(undoingTo: previous, announcingAtOnce: true)
    }

    @discardableResult
    func clearBackgroundedAt() -> Bool {
        guard state.backgroundedAt != nil else { return true }
        let previous = state
        state.backgroundedAt = nil
        return commit(undoingTo: previous)
    }

    @discardableResult
    func markSelectionRequired(for serverID: String) -> Bool {
        guard !state.selectionRequiredServerIDs.contains(serverID) else { return true }
        let previous = state
        state.selectionRequiredServerIDs.insert(serverID)
        return commit(undoingTo: previous)
    }

    func clearSelectionRequired(for serverID: String) {
        guard state.selectionRequiredServerIDs.remove(serverID) != nil else { return }
        save()
    }

    @discardableResult
    func clearRememberedProfile(for serverID: String) -> Bool {
        let previous = state
        let hadProfile = state.rememberedByServerID.removeValue(forKey: serverID) != nil
        let hadMark = state.selectionRequiredServerIDs.remove(serverID) != nil
        guard hadProfile || hadMark else { return true }
        return commit(undoingTo: previous)
    }

    /// Carries a profile remembered by an older registry entry into the
    /// launch state. True when the server ends up remembering that profile.
    @discardableResult
    func migrateLegacyProfile(profileID: String?, requiresPIN: Bool, accountEpoch: String?, for serverID: String) -> Bool {
        if let existing = state.rememberedByServerID[serverID] {
            return existing.profileID == profileID && existing.accountEpoch == accountEpoch
        }
        guard let profileID, !profileID.isEmpty, let accountEpoch, !accountEpoch.isEmpty else { return false }
        return remember(profileID: profileID, requiresPIN: requiresPIN, accountEpoch: accountEpoch, for: serverID)
    }

    // MARK: Saving

    private func commit(undoingTo previous: ProfileLaunchState, announcingAtOnce: Bool = false) -> Bool {
        guard save(announcingAtOnce: announcingAtOnce) else {
            state = previous
            return false
        }
        return true
    }

    /// Writes the state and reads it back. False when nothing was written
    /// or the stored bytes don't match.
    @discardableResult
    private func save(announcingAtOnce: Bool = false) -> Bool {
        if let persistenceOverride, !persistenceOverride(state) { return false }
        let data: Data
        do {
            data = try JSONEncoder().encode(state)
        } catch {
            Self.logger.error("Profile launch state encode failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        let key = SharedStorage.profileLaunchStateKey
        let stored = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(ProfileLaunchState.self, from: $0) }
        defaults.set(data, forKey: key)
        let saved = defaults.data(forKey: key) == data
        if saved, stored != state { announceChange(atOnce: announcingAtOnce) }
        return saved
    }

    /// Tells the surfaces after the current main-actor job, once for any
    /// number of changes in it. Never during it: they read
    /// `ServerRegistry.shared`, whose initialiser may be the caller (it
    /// creates `shared`, which saves when the stored state is missing, and
    /// its legacy migration remembers profiles), and reaching a `static let`
    /// again while it's being built traps. Only the time-away stamp goes at
    /// once, so it reaches the widgets before iOS suspends Vivid; Vivid only
    /// writes it once it's running.
    private func announceChange(atOnce: Bool) {
        if atOnce {
            stateDidChange()
            return
        }
        guard !hasPendingChangeNotice else { return }
        hasPendingChangeNotice = true
        Task { @MainActor in
            self.hasPendingChangeNotice = false
            self.stateDidChange()
        }
    }

    static func tellSurfaces() {
        #if os(tvOS)
        TVTopShelfContentProvider.topShelfContentDidChange()
        #else
        HomeScreenSurfaces.viewerMayHaveChanged()
        #endif
    }
}
