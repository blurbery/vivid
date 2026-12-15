#if os(iOS)
import Foundation

/// Who iPhone and iPad's Home Screen surfaces (the widgets and Spotlight) may
/// show the library of: the viewer Vivid would open as right now, checked
/// against the Apple TV Top Shelf's rules (`TopShelfAccess`) with the PINs and
/// sign-in marker kept in the Keychain.
struct HomeScreenViewer: Equatable, Sendable {
    let serverID: String
    let savedAccountID: String
    let profileID: String
    let accountEpoch: String

    var widgetOwner: HomeWidgetSnapshot.Owner {
        HomeWidgetSnapshot.Owner(serverID: serverID, savedAccountID: savedAccountID,
                                 profileID: profileID, accountEpoch: accountEpoch)
    }

    /// The viewer, or the first rule that refuses them. Reads the Keychain
    /// and the App Group defaults, which is safe on any thread.
    static func current(
        defaults: SharedDefaults = .shared,
        keychain: SharedKeychain = SharedKeychain(),
        now: Date = Date()
    ) -> Result<HomeScreenViewer, TopShelfAccess.Refusal> {
        let accountKeychain = keychain.withAudience(SharedStorage.accountCredentialAudience)
        let personalKeychain = keychain.withAudience(.currentUser)
        let serverID = defaults.string(forKey: SharedStorage.activeServerIdKey).flatMap { $0.isEmpty ? nil : $0 }
        let epoch = serverID.flatMap { accountKeychain.get(SharedStorage.accountEpochAccount(for: $0)) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let snapshot = TopShelfAccess.Snapshot.fromSharedDefaults(defaults, accountEpoch: epoch)
        return decide(snapshot, hasStoredPIN: { accountID in
            // A Keychain that can't answer might be hiding a PIN, so a failed
            // read counts as one.
            (try? personalKeychain.getChecked(SharedStorage.savedProfilePINAccount(for: accountID)) != nil) ?? true
        }, now: now)
    }

    /// The decision for a snapshot of shared storage.
    static func decide(
        _ snapshot: TopShelfAccess.Snapshot,
        hasStoredPIN: (String) -> Bool,
        now: Date
    ) -> Result<HomeScreenViewer, TopShelfAccess.Refusal> {
        if let refusal = TopShelfAccess.refusal(for: snapshot, hasStoredPIN: hasStoredPIN, now: now) {
            return .failure(refusal)
        }
        // The rules pass only with a server, a saved profile, a remembered
        // profile and a sign-in marker.
        guard let serverID = snapshot.serverID,
              let accountID = snapshot.activeSavedAccountID, !accountID.isEmpty,
              let profileID = snapshot.activeProfileID, !profileID.isEmpty,
              let epoch = snapshot.accountEpoch
        else { return .failure(.profileNotRemembered) }
        return .success(HomeScreenViewer(serverID: serverID, savedAccountID: accountID,
                                         profileID: profileID, accountEpoch: epoch))
    }
}

/// Tells the Home Screen surfaces that who's watching, or whether they may be
/// shown, may have changed: a sign-in or sign-out, a profile or server switch,
/// a PIN, a launch setting, or Vivid leaving the screen. Called from the same
/// places that ask Apple TV to reload Top Shelf.
@MainActor
enum HomeScreenSurfaces {
    static func viewerMayHaveChanged() {
        HomeWidgetPublisher.shared.revalidate()
        LibrarySpotlightIndexer.shared.revalidate()
    }

    /// For callers off the main actor.
    nonisolated static func requestRevalidation() {
        Task { @MainActor in viewerMayHaveChanged() }
    }
}
#endif
