#if os(iOS)
import Foundation

/// Whether a profile has a PIN, Vivid's own on the saved profile or a Silo
/// profile PIN, so what it watches stays off the Lock Screen. New Episode
/// Alerts, download notifications and the downloads Live Activity all ask
/// here, each for the profile its text belongs to, which may not be the one
/// in use now.
@MainActor
struct ProfilePINCheck {
    let store: TVSavedAccountStore
    /// The server and profile in use.
    let liveServerID: String?
    let liveProfileID: String?
    /// The profile in use, once loaded.
    let currentProfile: UserProfile?
    /// Each Silo server's viewing profiles, as last read by Vivid.
    let viewingProfiles: [String: TopShelfAccess.ViewingProfiles]

    static var current: ProfilePINCheck {
        ProfilePINCheck(
            store: .shared,
            liveServerID: ServerRegistry.shared.activeServerId,
            liveProfileID: AuthService.shared.profileId,
            currentProfile: CurrentProfileStore.shared.profile,
            viewingProfiles: SharedDefaults.shared.data(forKey: SharedStorage.topShelfViewingProfilesKey)
                .flatMap { try? JSONDecoder().decode([String: TopShelfAccess.ViewingProfiles].self, from: $0) } ?? [:]
        )
    }

    /// Nil when it can't be told, such as when the Keychain can't be read or
    /// the profile is no longer saved here. Text for that profile names nothing.
    func hasPIN(serverID: String, profileID: String) -> Bool? {
        guard !serverID.isEmpty, !profileID.isEmpty else { return nil }
        let isLive = serverID == liveServerID && profileID == liveProfileID
        var owners = store.accounts.filter { $0.serverID == serverID && Self.profileID(of: $0) == profileID }
        // The saved profile in use may not hold this profile yet, as just
        // after signing in or choosing another Silo profile, even when another
        // saved one does.
        if isLive, let active = store.activeAccount, active.serverID == serverID,
           active.siloProfileID == nil, !owners.contains(where: { $0.id == active.id }) {
            owners.append(active)
        }

        let list = viewingProfiles[serverID]
        if list?.lockedProfileIDs.contains(profileID) == true { return true }
        var known: [UserProfile?] = owners.flatMap { [$0.profile, store.savedSession(for: $0)?.profile] }
        if isLive { known.append(currentProfile) }
        let profiles = known.compactMap { $0 }.filter { $0.id == profileID }
        if profiles.contains(where: \.hasPin) { return true }

        let vividPINs = owners.map { store.knownPIN($0.id) }
        if vividPINs.contains(true) { return true }
        if vividPINs.contains(nil) { return nil }
        // Only a saved profile can have a Vivid PIN, and the one in use may
        // not be saved yet.
        if owners.isEmpty, !isLive || store.activeAccount != nil { return nil }
        // Emby and Jellyfin have no profile PINs of their own.
        if TopShelfAccess.isNativeServer(serverID) { return false }
        return profiles.isEmpty && list?.profileIDs.contains(profileID) != true ? nil : false
    }

    /// The saved profiles, and the one in use, known to have a PIN.
    var profilesWithPIN: [EpisodeAirScope] { profiles(havingPIN: true) }

    /// Those known to have none. A profile no longer saved here isn't one.
    var profilesWithoutPIN: [EpisodeAirScope] { profiles(havingPIN: false) }

    private func profiles(havingPIN: Bool) -> [EpisodeAirScope] {
        var scopes = Set(store.accounts.compactMap { account in
            Self.profileID(of: account).map { EpisodeAirScope(serverID: account.serverID, profileID: $0) }
        })
        if let liveServerID, let liveProfileID {
            scopes.insert(EpisodeAirScope(serverID: liveServerID, profileID: liveProfileID))
        }
        return Array(scopes).filter { hasPIN(serverID: $0.serverID, profileID: $0.profileID) == havingPIN }
    }

    private static func profileID(of account: TVSavedAccount) -> String? {
        (account.profile?.id ?? account.siloProfileID).flatMap { $0.isEmpty ? nil : $0 }
    }
}
#endif
