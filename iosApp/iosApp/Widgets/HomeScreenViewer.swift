#if os(iOS)
import Foundation
import WidgetKit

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
        var temporarilyUnavailable = false
        func read(_ keychain: SharedKeychain, _ account: String) throws -> String? {
            do {
                return try keychain.getChecked(account)
            } catch let failure as KeychainReadFailure where failure.isTemporary {
                temporarilyUnavailable = true
                throw failure
            }
        }
        let epoch = serverID.flatMap { try? read(accountKeychain, SharedStorage.accountEpochAccount(for: $0)) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let snapshot = TopShelfAccess.Snapshot.fromSharedDefaults(defaults, accountEpoch: epoch)
        let decision = decide(snapshot, hasStoredPIN: { accountID in
            // A Keychain that can't answer might be hiding a PIN, so a failed
            // read counts as one.
            (try? read(personalKeychain, SharedStorage.savedProfilePINAccount(for: accountID)) != nil) ?? true
        }, now: now)
        // Before the first unlock after a restart nothing can be decided, and
        // clearing would throw away rows and a Spotlight index for nothing.
        if temporarilyUnavailable { return .failure(.keychainUnavailable) }
        return decision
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
/// places that ask Apple TV to reload Top Shelf. New Episode Alerts, Request
/// Alerts and the downloads Live Activity hear about it too, so a new PIN takes
/// the names out of them.
///
/// Off while unit tests run, so tests that build Home, Calendar or profile
/// state on their own defaults never touch the device's real widget
/// snapshot, Spotlight index or widget reloads. Tests drive their own
/// publisher and indexer instead.
@MainActor
enum HomeScreenSurfaces {
    static let isEnabled = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil

    static func viewerMayHaveChanged() {
        guard isEnabled else { return }
        HomeWidgetPublisher.shared.revalidate()
        LibrarySpotlightIndexer.shared.revalidate()
        refreshUpcomingIfShown()
        // Once this main actor job is done, because it can run while the
        // saved profiles these read are still being set up.
        Task { @MainActor in
            EpisodeAirNotifications.shared.profilePINsMayHaveChanged()
            AvailabilityNotifications.shared.profilePINsMayHaveChanged()
            DownloadManager.shared.profilePINsMayHaveChanged()
        }
    }

    /// For callers off the main actor.
    nonisolated static func requestRevalidation() {
        Task { @MainActor in viewerMayHaveChanged() }
    }

    static func homeSectionsDidChange(_ sections: [ResolvedSection], readFor session: HomeWidgetPublisher.Session?) {
        guard isEnabled else { return }
        HomeWidgetPublisher.shared.homeSectionsDidChange(sections, readFor: session)
    }

    static func libraryDidChange() {
        guard isEnabled else { return }
        LibrarySpotlightIndexer.shared.libraryDidChange()
    }

    static func upcomingDidChange(_ upcoming: [UpcomingEpisode], isKnown: Bool) {
        guard isEnabled else { return }
        HomeWidgetPublisher.shared.upcomingDidChange(upcoming, isKnown: isKnown)
    }

    /// When an Upcoming widget is on the Home Screen or Lock Screen and the
    /// viewer may be shown, fills it from the Calendar saved on the device,
    /// then has the Calendar look again as visiting it would, at most every
    /// half hour. Without the widget, nothing is asked.
    private static var lastUpcomingRefresh: Date?
    private static var isCheckingWidgets = false

    static func refreshUpcomingIfShown(now: Date = Date()) {
        guard case .success = HomeScreenViewer.current() else { return }
        guard !isCheckingWidgets else { return }
        isCheckingWidgets = true
        WidgetCenter.shared.getCurrentConfigurations { result in
            let shown = (try? result.get())?.contains { $0.kind == HomeWidgetKind.upcoming.rawValue } ?? false
            Task { @MainActor in
                isCheckingWidgets = false
                guard shown, case .success = HomeScreenViewer.current() else { return }
                let calendar = CalendarStore.shared
                calendar.showSavedUpcoming()
                if let last = lastUpcomingRefresh, now.timeIntervalSince(last) < 30 * 60 { return }
                lastUpcomingRefresh = now
                await calendar.loadUpcoming()
            }
        }
    }
}
#endif
