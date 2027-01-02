import Foundation
import SwiftUI
#if os(tvOS)
import TVServices
#endif

/// Inactive can mean a system prompt, including one shown on the way
/// back from the background. Only a background visit arms another refresh.
struct ForegroundRefresh {
    private var pending = true

    mutating func shouldRefresh(on phase: ScenePhase) -> Bool {
        if phase == .background { pending = true }
        guard phase == .active, pending else { return false }
        pending = false
        return true
    }
}

extension Notification.Name {
    /// Vivid is back from the background with the same profile, so a title
    /// page left open can be behind what was watched elsewhere.
    static let titlePagesShouldRefresh = Notification.Name("titlePagesShouldRefresh")
}

/// Work tied to the signed-in session: what runs on sign-in, on a server or
/// profile change and on each foreground and background.
extension AppRootModel {
    // MARK: Sign-in, server and profile changes

    func authStateChanged() async {
        #if os(iOS)
        episodeAlertsSessionChanged()
        #endif
        ThemeMusicCenter.shared.sessionDidChange(signedIn: router.authState == .authenticated)
        #if os(iOS)
        HomeScreenSurfaces.viewerMayHaveChanged()
        #endif
        guard router.authState == .authenticated else { return }
        #if os(iOS)
        DownloadSettings.shared.reloadForCurrentProfile()
        TVTMDbStore.shared.reloadForCurrentProfile()
        #endif
        // The first sign-in after a held first launch lets iCloud restore again.
        TVSavedAccountStore.shared.resumeCloudRestore()
        Task { await TVSavedAccountStore.shared.captureCurrent() }
        #if os(iOS)
        Task { await DownloadManager.shared.onAppActive() }
        // A Where to Watch sign-in a crash left behind. Usually none, and
        // never in the way of the first page.
        Task(priority: .background) {
            try? await Task.sleep(for: .seconds(15))
            guard !SiloRemoteLeftovers.all().isEmpty else { return }
            await SiloRemoteLeftovers.signOut()
        }
        #endif

        let queuedLink = pendingDeepLink
        openPendingDeepLink()
        #if os(tvOS)
        reopenTrailerTitle(hadPendingLink: queuedLink != nil)
        #endif

        // None of these reads another's answer, so they load together. The
        // requests check alone keeps its place behind the overlay and image
        // size requests: it never renews the session itself, and they do.
        async let profile: Void = CurrentProfileStore.shared.refresh()
        async let customisation: Void = UICustomizationPreferences.shared.refresh()
        async let imageSizes: Void = ImageSizeCapability.shared.refresh()
        await hydrateOverlayPreferences(phase: "session_hydrate")
        await imageSizes
        await RequestsFeatureStore.shared.refresh()
        _ = await (profile, customisation)
    }

    func activeProfileChanged() async {
        // First, and before anything waits: the theme music, a details page
        // and the next player all read these for the new profile.
        playerSettings().reloadIfScopeChanged()
        ChoicesCloudSync.shared.viewerChanged()
        #if os(iOS)
        episodeAlertsSessionChanged()
        #endif
        ThemeMusicCenter.shared.sessionDidChange()
        #if os(iOS)
        HomeScreenSurfaces.viewerMayHaveChanged()
        #endif
        guard router.authState == .authenticated else { return }
        #if os(iOS)
        // A profile change on the same server changes neither the sign-in
        // state nor the server, so the downloads follow it from here.
        Task { await DownloadManager.shared.onAppActive() }
        #endif
        await UICustomizationPreferences.shared.refresh()
    }

    func activeServerChanged() async {
        ThemeMusicCenter.shared.sessionDidChange()
        // The registry publishes a new server while the switch still holds
        // requests back; nothing server-scoped may run before it commits.
        guard await HTTPClient.shared.waitForRequestDispatchOpen(), !Task.isCancelled else { return }
        await TokenStore.shared.switchActiveServer(serverId: ServerRegistry.shared.activeServerId ?? "")
        // The settings are kept per server too, and a profile can carry the
        // same ID on both.
        playerSettings().reloadIfScopeChanged()
        ChoicesCloudSync.shared.viewerChanged()
        #if os(iOS)
        HomeScreenSurfaces.viewerMayHaveChanged()
        #endif
        OverlayPrefsStore.shared.clear()
        guard !Task.isCancelled else { return }
        Task { await AuthService.shared.refreshActiveServerName() }
        #if os(iOS)
        episodeAlertsSessionChanged()
        #endif
        guard router.authState == .authenticated else { return }
        #if os(iOS)
        // Moving between signed-in servers leaves the sign-in state alone.
        Task { await DownloadManager.shared.onAppActive() }
        #endif
        await UICustomizationPreferences.shared.refresh()
        await hydrateOverlayPreferences(phase: "server_switch_hydrate")
    }

    #if os(tvOS)
    /// Reopens the title whose trailer went to YouTube, unless a link is
    /// already taking the person somewhere. It opens as a link does, so it
    /// waits behind Who's watching for the same profile.
    private func reopenTrailerTitle(hadPendingLink: Bool) {
        let contentId = TVTrailerReturnStore.shared.consumeColdLaunchRestore()
        guard let contentId, !hadPendingLink, router.path.isEmpty, let url = Self.itemLink(contentId) else { return }
        handleDeepLink(url)
    }
    #endif

    /// Logs a refresh only when this call actually fetched.
    func hydrateOverlayPreferences(phase: String) async {
        let mark = DispatchTime.now()
        let store = OverlayPrefsStore.shared
        guard await store.hydrateIfNeeded() else { return }
        LaunchTimeline.recordRefreshOutcome(
            phase: phase, startedAt: mark,
            failureReason: store.lastError == nil ? nil : "overlay_prefs_unavailable"
        )
    }

    // MARK: Scene phase

    func scenePhaseChanged(to phase: ScenePhase) {
        // Launch has stopped, and closing Vivid is what its alert asks for.
        // Anything saved here would pass for real settings the next time.
        guard FreshInstallLocalData.settingsAreReadable else { return }
        let refresh = foregroundRefresh.shouldRefresh(on: phase)
        LaunchTimeline.recordScenePhase(phase.timelineToken)
        let savedAccounts = TVSavedAccountStore.shared

        switch phase {
        case .active:
            #if os(iOS)
            OpenPlayer.shared.cameToForeground()
            #else
            savedAccounts.enteredForeground()
            #endif
            // The network may have changed while Vivid was away.
            ServerRouteCoordinator.shared.enteredForeground()
            SiloDirectConnection.shared.sceneBecameActive()
            #if os(iOS)
            DownloadManager.shared.resumeNormalPreparation()
            #endif
        case .background:
            savedAccounts.enteredBackground()
            ServerRouteCoordinator.shared.enteredBackground()
            // Stops Silo's direct-connection engine unless something is
            // still playing (background audio or picture in picture).
            SiloDirectConnection.shared.sceneEnteredBackground()
            #if os(tvOS)
            // The Home Screen is next on screen, so the Top Shelf reloads to
            // show what was just watched.
            TVTopShelfContentProvider.topShelfContentDidChange()
            #endif
            #if os(iOS)
            VividImagePipeline.shared.prepareForMacSuspension()
            let downloads = DownloadManager.shared
            downloads.handOffQueuedTransfers()
            if downloads.downloadsEnabled {
                DownloadBackgroundRefresh.schedule(soon: downloads.hasServerPreparingDownloads)
            }
            #endif
        default:
            break
        }

        if refresh, allowsCloudSyncOnForeground {
            let router = router
            Task { await VividCloudAccountSync.shared.synchronize(router: router) }
        }

        if phase == .background {
            LivePlaylistCloudSync.shared.finishBeforeLeaving()
            applyBackgroundAwayClock()
            #if os(iOS)
            // After the away clock is stamped, so the widgets can plan when
            // the time-away lock hides them.
            HomeScreenSurfaces.viewerMayHaveChanged()
            #endif
        } else if phase == .active, router.authState == .authenticated {
            let launch = ProfileLaunchPreferences.shared
            if isPictureInPictureEngaged {
                launch.clearBackgroundedAt()
            } else if launch.requiresSelectionAfterBackground() {
                #if os(iOS)
                HomeScreenSurfaces.viewerMayHaveChanged()
                #endif
                #if os(iOS)
                AvailabilityNotifications.shared.pause()
                #endif
                Task { await applyProfileReturnLock() }
                return
            } else {
                launch.clearBackgroundedAt()
            }
        }
        #if os(iOS)
        // Catches anything that changed while Vivid was away or closed.
        if refresh { HomeScreenSurfaces.viewerMayHaveChanged() }
        #endif

        guard refresh, router.authState == .authenticated else { return }
        Task { await hydrateOverlayPreferences(phase: "foreground_refresh") }
        Task { await ImageSizeCapability.shared.refresh() }
        Task { await RequestsFeatureStore.shared.refresh() }
        Task { await UICustomizationPreferences.shared.refresh() }
        NotificationCenter.default.post(name: .titlePagesShouldRefresh, object: nil)
        #if os(tvOS)
        NotificationCenter.default.post(name: .homeSectionsShouldRefresh, object: nil)
        #else
        Task { await DownloadManager.shared.onAppActive() }
        Task { await EpisodeAirNotifications.shared.appBecameActive() }
        #endif
    }

    /// Starts the profile's away clock, or stops it while Picture in Picture
    /// keeps the video on screen.
    func applyBackgroundAwayClock() {
        guard router.authState == .authenticated, AuthService.shared.profileId != nil else { return }
        if isPictureInPictureEngaged {
            ProfileLaunchPreferences.shared.clearBackgroundedAt()
        } else {
            ProfileLaunchPreferences.shared.markBackgrounded(at: .now)
        }
    }

    private var allowsCloudSyncOnForeground: Bool {
        #if os(tvOS)
        !TVSavedAccountStore.shared.accounts.isEmpty && router.authState != .needsServerSetup && !showsCloudRestore
        #else
        true
        #endif
    }

    private var isPictureInPictureEngaged: Bool {
        #if os(iOS)
        PictureInPictureCoordinator.shared.isEngaged
        #else
        false
        #endif
    }

    /// Once the away time has run out, the profile is signed out the way
    /// choosing another profile signs it out.
    private func applyProfileReturnLock() async {
        let launch = ProfileLaunchPreferences.shared
        guard !isApplyingReturnLock, router.authState == .authenticated, !isPictureInPictureEngaged,
              launch.requiresSelectionAfterBackground(),
              let expectedProfileID = AuthService.shared.profileId else { return }
        isApplyingReturnLock = true
        defer { isApplyingReturnLock = false }
        router.presentedPlayer = nil
        guard router.authState == .authenticated, !isPictureInPictureEngaged,
              launch.requiresSelectionAfterBackground() else { return }
        let deactivated = await AuthService.shared.deactivateProfile(
            preserveRememberedProfile: true, markSelectionRequired: true, expectedProfileID: expectedProfileID
        )
        if deactivated {
            router.showProfileSelection()
        }
    }

    // MARK: Session observers

    func sessionDidExpire(_ notification: Notification) {
        guard let event = notification.object as? SessionExpiryEvent,
              case .persistentSessionCleared = event.disposition else { return }
        let router = router
        Task { @MainActor in
            // A newer sign-in on the same server may already have replaced
            // the credentials this event is about.
            guard await TokenStore.shared.shouldConsumeSessionExpiryEvent(event) else { return }
            #if os(iOS)
            let downloads = DownloadManager.shared
            // Expiry already cleared the token store's profile. Prefer the
            // saved card if the manager hasn't caught up with a switch yet.
            let server = event.account.serverId
            let scope: DownloadScope?
            if let card = TVSavedAccountStore.shared.activeAccount, card.serverID == server,
               let profile = card.profile?.id, !profile.isEmpty {
                scope = DownloadScope(serverId: server, profileId: profile)
            } else {
                scope = downloads.currentScope?.serverId == server ? downloads.currentScope : nil
            }
            await downloads.clearForSignOut(scope: scope)
            guard await TokenStore.shared.shouldConsumeSessionExpiryEvent(event) else { return }
            #endif
            TVSavedAccountStore.shared.sessionExpired(serverID: event.account.serverId)
            router.expiredSession()
        }
    }

    func profileSelectionDidBecomeRequired() {
        let auth = AuthService.shared
        guard shouldPresentProfileSelectionAfterRecovery(isLoggedIn: auth.isLoggedIn, activeProfileID: auth.profileId) else { return }
        router.showProfileSelection()
    }

    // MARK: Plugins

    func syncMDBList(scenePhase: ScenePhase) async {
        guard scenePhase == .active, router.authState == .authenticated else { return }
        await MDBListSyncStore.shared.run { self.router.isPlayerOpen }
    }

    func syncSimkl(scenePhase: ScenePhase) async {
        guard scenePhase == .active, router.authState == .authenticated, SimklApp.isAvailable else { return }
        await SimklSyncStore.shared.run()
    }

    func syncTrakt(scenePhase: ScenePhase) async {
        guard scenePhase == .active, router.authState == .authenticated, TraktApp.isAvailable else { return }
        await TraktSyncStore.shared.run()
    }
}

extension ScenePhase {
    /// The scene phase as launch diagnostics name it.
    var timelineToken: String {
        switch self {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
    }
}
