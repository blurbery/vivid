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
    func serverSwitch(to serverID: String) async -> SavedServerSwitch {
        guard hasPINProfile(on: serverID) else { return .switchServer }
        let credentials = SharedKeychain(audience: SharedStorage.accountCredentialAudience)
        do {
            // Without a session the server only shows its sign-in page.
            guard try credentials.getChecked(TokenStore.accessTokenKey(for: serverID)) != nil else { return .switchServer }
        } catch {
            return .chooseProfile
        }
        // The same rule the switch restores the viewing profile by.
        let resolution = ProfileLaunchPreferences.shared.resolution(
            for: serverID,
            accountEpoch: credentials.get(TokenStore.accountEpochKey(for: serverID)),
            hasStoredProfileToken: await TokenStore.shared.hasStoredProfileToken(for: serverID)
        )
        var viewingProfileID: String?
        if case .restore(let remembered) = resolution { viewingProfileID = remembered.profileID }
        return serverSwitch(to: serverID, userID: VividCacheScope.accountID(for: serverID),
                            viewingProfileID: viewingProfileID)
    }

    /// The decision for a server with a session.
    /// - Parameters:
    ///   - userID: the server user the session belongs to.
    ///   - viewingProfileID: the viewing profile it would restore. Without
    ///     one, Silo enters the account's primary profile.
    func serverSwitch(to serverID: String, userID: String?, viewingProfileID: String?) -> SavedServerSwitch {
        guard hasPINProfile(on: serverID) else { return .switchServer }
        guard let userID else { return .chooseProfile }
        let isSilo = MediaServerProvider.forServerID(serverID) == .silo
        // A Silo sign-in can have a saved profile for each household member.
        let opening = accounts.filter { account in
            guard account.serverID == serverID, account.userID == userID else { return false }
            guard isSilo else { return true }
            guard let viewingProfileID else { return account.siloProfileID == nil }
            return (account.siloProfileID ?? account.profile?.id) == viewingProfileID
        }
        guard opening.count == 1, let account = opening.first else { return .chooseProfile }
        guard hasPIN(account.id) else { return .switchServer }
        return needsLogin(account) ? .chooseProfile : .enterPIN(account)
    }

    private func hasPINProfile(on serverID: String) -> Bool {
        accounts.contains { $0.serverID == serverID && hasPIN($0.id) }
    }
}
