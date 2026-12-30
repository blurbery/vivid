import Foundation
import Observation
import SwiftUI

/// The root view's state for the life of the process: the router, the launch
/// splash and first route, the saved-login alert, the queued deep link and the
/// Restore from iCloud sheet.
@MainActor
@Observable
final class AppRootModel {
    let router = AppRouter()

    @ObservationIgnored var foregroundRefresh = ForegroundRefresh()
    var startupAttempt = 0
    private(set) var isStartupCheckRunning = false
    var showsCredentialAlert = false
    /// Why launch stopped for good, and whether its alert is up.
    private(set) var launchStop: FreshInstallLocalData.LaunchStop?
    var showsLaunchStop = false
    private(set) var splashFinished = false
    private(set) var showsSplashOverlay = true
    private(set) var pendingInitialState: AppRouter.AuthState?
    var showsCloudRestore = false

    /// One link waits at a time; the latest wins.
    @ObservationIgnored var pendingDeepLink: URL? {
        didSet {
            pendingLinkStart = nil
            pendingDeepLinkAccountID = nil
        }
    }
    @ObservationIgnored var pendingLinkStart: ViewerStartStamp?
    @ObservationIgnored var returnLocked = { ProfileLaunchPreferences.shared.requiresSelectionAfterBackground() }
    @ObservationIgnored var selectingAccount = { TVSavedAccountStore.shared.linksWait }
    @ObservationIgnored var selectedAccount = { TVSavedAccountStore.shared.activeAccount?.id }
    #if os(iOS)
    @ObservationIgnored var availabilityTap: Task<Void, Never>?
    /// A Downloads link waiting for the saved downloads to be read.
    @ObservationIgnored var downloadsTap: Task<Void, Never>?
    /// Reads the profile's saved downloads if they aren't yet. True when it
    /// has downloads.
    @ObservationIgnored var loadDownloads: @MainActor () async -> Bool = {
        await DownloadManager.shared.activateScopeIfNeeded()
        return DownloadManager.shared.downloadsEnabled
    }
    @ObservationIgnored var resolveAvailability: @MainActor (URL) async -> AvailabilityTarget? = { await AvailabilityNotifications.shared.resolve($0) }
    /// A shared title being looked up on the active server.
    @ObservationIgnored var sharedTitleTap: Task<Void, Never>?
    /// The last shared title iOS delivered, and when.
    @ObservationIgnored var lastSharedTitle: (url: URL, at: ContinuousClock.Instant)?
    @ObservationIgnored var resolveSharedTitle: @MainActor (SharedTitleLink) async -> SharedTitleAnswer = { await SharedTitleResolver.live.resolve($0) }
    @ObservationIgnored var showSharedTitleProblem: @MainActor (SharedTitleProblem, @escaping @MainActor () -> Void) -> Void = SharedTitleProblem.show
    @ObservationIgnored var openPlayer = OpenPlayer.shared
    @ObservationIgnored var downloadedCopies = DownloadedCopies.live
    #endif
    /// The player settings this model reloads once the server or profile
    /// they belong to has changed. On Apple TV nothing else does: without it
    /// a details page, the theme music and the next player keep the previous
    /// viewer's quality, spoiler and music choices until Settings is opened.
    /// Asked for when needed, so the model doesn't create them at launch.
    @ObservationIgnored var playerSettings: @MainActor () -> PlayerSettings = { .shared }
    /// The saved profile that was active when a link was queued behind the
    /// saved-profile picker or an open player, empty when one behind a player
    /// had none. The link opens only for that profile. Set after
    /// `pendingDeepLink`, which clears it.
    @ObservationIgnored var pendingDeepLinkAccountID: String?
    @ObservationIgnored var isApplyingReturnLock = false
    @ObservationIgnored private var didAppear = false
    @ObservationIgnored private var startupRun: UUID?
    @ObservationIgnored private let environment: StartupEnvironment

    private static let providerSetupKey = "vivid.didCompleteProviderSetup"

    /// Everything the launch check reads or starts outside this model: the
    /// saved setting, the launch records, the server list, the saved
    /// profiles, the Keychain, iCloud and the network. `live` is what the app
    /// uses; tests supply their own so the route decision runs without any of
    /// them.
    struct StartupEnvironment: Sendable {
        var providerSetupComplete: @MainActor @Sendable () -> Bool
        var setProviderSetupComplete: @MainActor @Sendable (Bool) -> Void

        var recordSplashFinished: @MainActor @Sendable () -> Void
        var recordInitialStateCheckStarted: @MainActor @Sendable () -> Void
        var recordInitialStateResolved: @MainActor @Sendable (AppRouter.AuthState) -> Void
        var recordFirstContent: @MainActor @Sendable (AppRouter.AuthState) -> Void

        /// The first use of the server list, then of the saved profiles.
        var loadStores: @MainActor @Sendable () -> Void
        /// The pause between tries of a Keychain read that is briefly
        /// unavailable.
        var keychainRetryWait: @MainActor @Sendable () async throws -> Void
        var retryInitialRegistryRead: @MainActor @Sendable () throws -> Void
        var restoreLocalSessionForLaunch: @MainActor @Sendable () async throws -> Void
        var savedAccountsAreEmpty: @MainActor @Sendable () -> Bool
        var noSavedProfileIsActive: @MainActor @Sendable () -> Bool
        /// Someone has removed a profile or a server here before.
        var hasRemovedProfiles: @MainActor @Sendable () -> Bool
        var registryIsEmpty: @MainActor @Sendable () -> Bool
        var registryHasActiveServer: @MainActor @Sendable () -> Bool
        var activeServerID: @MainActor @Sendable () -> String?
        var synchronizeForFirstLaunch: @MainActor @Sendable (AppRouter, Duration) async -> Bool
        var synchronize: @MainActor @Sendable (AppRouter) async -> Void
        var prepareColdLaunch: @MainActor @Sendable () -> Void
        var showSavedProfiles: @MainActor @Sendable () -> Void
        /// See `TVSavedAccountStore.restoredIsUnchosen`.
        var restoredIsUnchosen: @MainActor @Sendable () -> Bool
        var setRestoredIsUnchosen: @MainActor @Sendable (Bool) -> Void
        var hasAccessTokenForActiveServer: @MainActor @Sendable (String) async throws -> Bool
        var checkActiveServerBeforeContinuing: @MainActor @Sendable () async -> Void
        var refreshInactiveServers: @MainActor @Sendable () -> Void
        var hasServer: @MainActor @Sendable () -> Bool
        var resolveActiveProfileForSession: @MainActor @Sendable () async -> Bool
        var prefetchForInitialRoute: @MainActor @Sendable (AppRouter.AuthState) async -> Bool

        static let live = StartupEnvironment(
            providerSetupComplete: { UserDefaults.standard.bool(forKey: AppRootModel.providerSetupKey) },
            setProviderSetupComplete: { UserDefaults.standard.set($0, forKey: AppRootModel.providerSetupKey) },
            recordSplashFinished: { LaunchTimeline.recordSplashFinished() },
            recordInitialStateCheckStarted: { LaunchTimeline.recordInitialStateCheckStarted() },
            recordInitialStateResolved: { LaunchTimeline.recordInitialStateResolved($0) },
            recordFirstContent: { LaunchTimeline.recordFirstContent($0) },
            loadStores: {
                _ = ServerRegistry.shared
                _ = TVSavedAccountStore.shared
            },
            // The same pause `KeychainReadFailure.retryTemporaryRead` takes by default.
            keychainRetryWait: { try await Task.sleep(for: .milliseconds(250)) },
            retryInitialRegistryRead: {
                try FreshInstallLocalData.requireReadableSettings()
                try ServerRegistry.shared.retryInitialRegistryReadIfNeeded()
            },
            restoreLocalSessionForLaunch: { try await TVSavedAccountStore.shared.restoreLocalSessionForLaunch() },
            savedAccountsAreEmpty: { TVSavedAccountStore.shared.accounts.isEmpty },
            noSavedProfileIsActive: { TVSavedAccountStore.shared.activeAccount == nil },
            hasRemovedProfiles: { VividCloudAccountSync.shared.hasRemovedProfiles },
            registryIsEmpty: { ServerRegistry.shared.entries.isEmpty },
            registryHasActiveServer: { ServerRegistry.shared.hasActiveServer },
            activeServerID: { ServerRegistry.shared.activeServerId },
            synchronizeForFirstLaunch: { router, limit in
                await VividCloudAccountSync.shared.synchronizeForFirstLaunch(router: router, limit: limit)
            },
            synchronize: { router in await VividCloudAccountSync.shared.synchronize(router: router) },
            prepareColdLaunch: { TVSavedAccountStore.shared.prepareColdLaunch() },
            showSavedProfiles: { TVSavedAccountStore.shared.showsSelector = true },
            restoredIsUnchosen: { TVSavedAccountStore.shared.restoredIsUnchosen },
            setRestoredIsUnchosen: { TVSavedAccountStore.shared.restoredIsUnchosen = $0 },
            hasAccessTokenForActiveServer: { serverId in
                try await TokenStore.shared.hasAccessTokenForActiveServer(serverId: serverId)
            },
            checkActiveServerBeforeContinuing: { await ServerRouteCoordinator.shared.checkActiveServerBeforeContinuing() },
            refreshInactiveServers: { ServerRouteCoordinator.shared.refreshInactiveServers() },
            hasServer: { AuthService.shared.hasServer },
            resolveActiveProfileForSession: { await AuthService.shared.resolveActiveProfileForSession() },
            prefetchForInitialRoute: { await StartupContentPrefetcher.prefetchForInitialRoute($0) }
        )
    }

    /// Apple TV only: set once it has had a server. After that, provider
    /// setup is no longer needed, the saved-profile selector may show, and a
    /// server that needs setting up opens the server setup page. Never set on
    /// iPhone and iPad.
    var didCompleteProviderSetup: Bool {
        didSet {
            guard didCompleteProviderSetup != oldValue else { return }
            environment.setProviderSetupComplete(didCompleteProviderSetup)
        }
    }

    init(environment: StartupEnvironment = .live) {
        self.environment = environment
        didCompleteProviderSetup = environment.providerSetupComplete()
    }

    // MARK: Splash

    func splashDidFinish() {
        environment.recordSplashFinished()
        splashFinished = true
        commitFirstRouteIfReady()
    }

    /// Removes the splash once the hand-off has played. A re-key of the
    /// content starts the wait again.
    func removeSplashAfterHandoff(duration: Double) async {
        guard splashFinished, showsSplashOverlay else { return }
        try? await Task.sleep(for: .seconds(duration))
        guard !Task.isCancelled else { return }
        showsSplashOverlay = false
    }

    // MARK: First route

    func runStartupCheckIfNeeded() async {
        guard router.authState == .loading, !isStartupCheckRunning else { return }
        let run = UUID()
        startupRun = run
        isStartupCheckRunning = true
        environment.recordInitialStateCheckStarted()
        await resolveFirstRoute()
        if startupRun == run { isStartupCheckRunning = false }
    }

    func retryStartup() {
        startupAttempt += 1
    }

    private func resolveFirstRoute() async {
        #if DEBUG && os(iOS)
        if ProcessInfo.processInfo.environment["VIVID_SHOW_SERVER_SETUP"] == "1" {
            router.path = NavigationPath()
            pendingInitialState = .needsServerSetup
            self.environment.recordInitialStateResolved(.needsServerSetup)
            commitFirstRouteIfReady()
            return
        }
        #endif

        let environment = environment
        environment.loadStores()

        do {
            try await KeychainReadFailure.retryTemporaryRead(wait: environment.keychainRetryWait) { @MainActor @Sendable in
                try environment.retryInitialRegistryRead()
                #if os(tvOS)
                try await environment.restoreLocalSessionForLaunch()
                #endif
            }
        } catch {
            isStartupCheckRunning = false
            guard !Task.isCancelled else { return }
            launchStop = error as? FreshInstallLocalData.LaunchStop
            if launchStop == nil { showsCredentialAlert = true } else { showsLaunchStop = true }
            return
        }

        #if os(iOS)
        let needsCloudBootstrap = environment.savedAccountsAreEmpty() || environment.registryIsEmpty()
            || !environment.registryHasActiveServer()
        let checksCloudFirst = needsCloudBootstrap
        #else
        let needsCloudBootstrap = environment.savedAccountsAreEmpty() || environment.registryIsEmpty()
        // Only an Apple TV that has never been set up: one whose profiles
        // were all removed, or all signed out, goes on as before. Nothing is
        // saved on a new one, unless its profiles arrived from iCloud too
        // late for the first launch and nobody has opened one yet.
        let isNew = !didCompleteProviderSetup && !environment.hasRemovedProfiles()
        let hasNothingSaved = environment.savedAccountsAreEmpty() && environment.registryIsEmpty()
        let checksCloudFirst = isNew
            && (hasNothingSaved || (!needsCloudBootstrap && environment.noSavedProfileIsActive()))
        #endif
        if checksCloudFirst {
            #if os(tvOS)
            environment.setRestoredIsUnchosen(true)
            #endif
            _ = await environment.synchronizeForFirstLaunch(router, .seconds(5))
        } else if !needsCloudBootstrap {
            let router = router
            Task { await environment.synchronize(router) }
        }

        #if os(tvOS)
        if !environment.registryIsEmpty() { didCompleteProviderSetup = true }
        let needsProviderSetup = !didCompleteProviderSetup
        #else
        let needsProviderSetup = false
        #endif
        if !needsProviderSetup {
            environment.prepareColdLaunch()
        }

        var hasToken = false
        let checkedServerID = environment.activeServerID()
        if !needsProviderSetup, let serverId = environment.activeServerID(), !serverId.isEmpty {
            do {
                // A server switch during the read makes the answer useless.
                hasToken = try await KeychainReadFailure.retryTemporaryRead(
                    wait: environment.keychainRetryWait
                ) { @MainActor @Sendable in
                    guard environment.activeServerID() == serverId else { throw HTTPError.requestIdentityChanged }
                    let found = try await environment.hasAccessTokenForActiveServer(serverId)
                    guard environment.activeServerID() == serverId else { throw HTTPError.requestIdentityChanged }
                    return found
                }
                guard environment.activeServerID() == serverId else { throw HTTPError.requestIdentityChanged }
            } catch {
                isStartupCheckRunning = false
                guard !Task.isCancelled else { return }
                if environment.activeServerID() != serverId {
                    startupAttempt += 1
                } else {
                    showsCredentialAlert = true
                }
                return
            }
        }

        // A server with extra addresses starts on whichever answers first,
        // before the first request goes out, unless none answers within a
        // few seconds; the check then finishes in the background.
        if hasToken, !needsProviderSetup {
            await environment.checkActiveServerBeforeContinuing()
            environment.refreshInactiveServers()
            // iCloud may have switched servers during that wait, so the
            // token answer no longer fits. Start again for the new one.
            guard environment.activeServerID() == checkedServerID else {
                isStartupCheckRunning = false
                if !Task.isCancelled { startupAttempt += 1 }
                return
            }
        }

        #if os(tvOS)
        // Nobody has chosen a profile iCloud just brought here, so Who's
        // watching asks, as after Restore from iCloud, even with only one.
        if checksCloudFirst, environment.savedAccountsAreEmpty() { environment.setRestoredIsUnchosen(false) }
        let opensSavedProfiles = !needsProviderSetup && !environment.savedAccountsAreEmpty()
            && environment.restoredIsUnchosen()
        if opensSavedProfiles { environment.showSavedProfiles() }
        let needsServer = needsProviderSetup || (!environment.hasServer() && !opensSavedProfiles)
        #else
        let needsServer = !environment.hasServer()
        #endif

        let target: AppRouter.AuthState
        if needsServer {
            target = .needsServerSetup
        } else if !hasToken {
            target = .needsLogin
        } else if await environment.resolveActiveProfileForSession() {
            target = .authenticated
        } else {
            target = .needsProfile
        }
        environment.recordInitialStateResolved(target)

        guard await environment.prefetchForInitialRoute(target) else {
            isStartupCheckRunning = false
            if !Task.isCancelled { startupAttempt += 1 }
            return
        }

        pendingInitialState = target
        commitFirstRouteIfReady()
    }

    /// Commits the first route once both the splash and the check are done,
    /// whichever finishes last.
    private func commitFirstRouteIfReady() {
        guard router.authState == .loading, splashFinished, let target = pendingInitialState else { return }
        pendingInitialState = nil
        environment.recordFirstContent(target)
        #if os(tvOS)
        if target == .needsServerSetup, didCompleteProviderSetup {
            router.path = NavigationPath([Route.serverSetup])
        }
        #endif
        router.authState = target
    }

    // MARK: Appearance

    /// Runs once, when the root view first appears.
    func rootViewAppeared() {
        guard !didAppear else { return }
        didAppear = true
        LaunchTimeline.recordRootViewAppeared()
        #if os(iOS)
        if let url = NotificationDeepLinkCoordinator.shared.takePendingURL() { handleDeepLink(url) }
        #endif
        if let url = IntentDeepLink.consumePending() { handleDeepLink(url) }
    }

    // MARK: Signed-out flow

    func beginLoginPreparation() {
        let router = router
        // Preparation swaps this screen out straight away, so the task must
        // outlive it.
        Task { await TVLoginPreparation.shared.begin(router: router) }
    }

    /// Restore from iCloud, from the set-up page.
    func beginCloudRestore() {
        #if os(tvOS)
        // Asked for by hand, they still wait for someone to choose one. Set
        // before they arrive, as a launch can be cut off right after, and kept
        // if nothing does: signing in clears it.
        if !didCompleteProviderSetup { environment.setRestoredIsUnchosen(true) }
        #endif
        showsCloudRestore = true
    }

    func cloudRestoreFinished() {
        #if os(tvOS)
        didCompleteProviderSetup = true
        #endif
        TVSavedAccountStore.shared.showsSelector = true
        showsCloudRestore = false
        router.resetToLogin()
    }

    #if os(tvOS)
    func noteProviderSetupIfComplete() {
        let state = router.authState
        guard state != .loading, state != .needsServerSetup, !ServerRegistry.shared.entries.isEmpty else { return }
        didCompleteProviderSetup = true
    }
    #endif
}
