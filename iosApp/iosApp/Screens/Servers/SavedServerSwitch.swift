import Foundation

/// What Manage Servers does when another saved server is chosen.
enum SavedServerSwitch: Equatable {
    /// Switches to the server, which then opens what it last had or asks for
    /// whatever it still needs: setup, sign-in or a profile.
    case switchServer
    /// The saved profile that would open has a Vivid PIN, so it opens
    /// through the PIN pad like anywhere else.
    case enterPIN(TVSavedAccount)
    /// Which saved profile would open can't be told, or it has to sign in
    /// again, and at least one there has a Vivid PIN, so Who's watching asks.
    case chooseProfile
}

@MainActor
extension TVSavedAccountStore {
    /// Works out what choosing a saved server would open, without changing
    /// the server or profile in use.
    func serverSwitch(to serverID: String) -> SavedServerSwitch {
        serverSwitch(to: serverID, userID: VividCacheScope.accountID(for: serverID),
                     keychain: SharedKeychain(), launch: .shared)
    }

    /// The same, reading the server's session from `keychain`. An item that
    /// can't be read isn't taken as missing: the switch could read it a
    /// moment later and open a different profile.
    func serverSwitch(to serverID: String, userID: String?, keychain: SharedKeychain,
                      launch: ProfileLaunchPreferences) -> SavedServerSwitch {
        guard hasPINProfile(on: serverID) else { return .switchServer }
        let credentials = keychain.withAudience(TokenStore.accountCredentialAudience)
        let proofs = keychain.withAudience(TokenStore.profileCredentialAudience)
        let resolution: ProfileLaunchResolution
        do {
            // Without a session the server only shows its sign-in page.
            guard try credentials.getChecked(TokenStore.accessTokenKey(for: serverID)) != nil else { return .switchServer }
            // The same rule the switch restores the viewing profile by.
            resolution = launch.resolution(
                for: serverID,
                accountEpoch: try credentials.getChecked(TokenStore.accountEpochKey(for: serverID)),
                hasStoredProfileToken: try proofs.getChecked(TokenStore.profileTokenKey(for: serverID)) != nil
            )
        } catch {
            return .chooseProfile
        }
        var viewingProfileID: String?
        if case .restore(let remembered) = resolution { viewingProfileID = remembered.profileID }
        return serverSwitch(to: serverID, userID: userID, viewingProfileID: viewingProfileID)
    }

    /// The decision for a server with a session.
    /// - Parameters:
    ///   - userID: the server user the session belongs to.
    ///   - viewingProfileID: the viewing profile it would restore. Without
    ///     one, Silo enters the account's primary profile.
    func serverSwitch(to serverID: String, userID: String?, viewingProfileID: String?) -> SavedServerSwitch {
        guard hasPINProfile(on: serverID) else { return .switchServer }
        guard let userID else { return .chooseProfile }
        let opening = savedProfiles(openedOn: serverID, userID: userID, viewingProfileID: viewingProfileID)
        guard opening.count == 1, let account = opening.first else { return .chooseProfile }
        guard hasPIN(account.id) else { return .switchServer }
        return needsLogin(account) ? .chooseProfile : .enterPIN(account)
    }

    /// The saved profiles a session on `serverID` could be, normally one. A
    /// Silo sign-in can have a saved profile for each household member.
    func savedProfiles(openedOn serverID: String, userID: String, viewingProfileID: String?) -> [TVSavedAccount] {
        let isSilo = MediaServerProvider.forServerID(serverID) == .silo
        return accounts.filter { account in
            guard account.serverID == serverID, account.userID == userID else { return false }
            guard isSilo else { return true }
            guard let viewingProfileID else { return account.siloProfileID == nil }
            return (account.siloProfileID ?? account.profile?.id) == viewingProfileID
        }
    }

    private func hasPINProfile(on serverID: String) -> Bool {
        accounts.contains { $0.serverID == serverID && hasPIN($0.id) }
    }
}
