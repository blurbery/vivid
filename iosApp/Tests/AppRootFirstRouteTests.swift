import Security
import SwiftUI
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// One thing the launch check did that the tests care about the order of.
private enum FirstRouteCall: Equatable {
    case splashFinished
    case checkStarted
    case loadStores
    case registryRead
    case localSessionRestore
    case firstLaunchSync
    case saveProviderSetup(Bool)
    case prepareColdLaunch
    case tokenRead(String)
    case addressCheck
    case inactiveServerRefresh
    case profileResolve
    case resolved(AppRouter.AuthState)
    case prefetch(AppRouter.AuthState)
    case firstContent(AppRouter.AuthState)
}

/// Holds one step of the launch check until the test lets it go.
private actor FirstRouteGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}

/// Cancels the task it is called from, the way SwiftUI cancels a `.task`
/// whose view has gone.
private func cancelFirstRouteTask() {
    withUnsafeCurrentTask { task in
        if let task { task.cancel() }
    }
}

/// Everything the launch check would read or start, held in memory. The
/// model under test gets only these closures, so the check can't reach the
/// Keychain, the saved defaults, the server list, the saved profiles, iCloud,
/// the launch timeline or the network. The model's own router still notes a
/// committed route the way it does in `AppRouterNavigationTests`.
@MainActor
private final class FirstRouteWorld {
    typealias Step = @MainActor (FirstRouteWorld) async -> Void

    // What is saved on the device.
    var providerSetupComplete = false
    var hasSavedAccounts = false
    var serverIDs: [String] = []
    var activeServerID: String?
    var hasToken = false

    // How the outside world answers.
    var profileResolves = true
    var prefetchSucceeds = true
    var firstLaunchSyncFinishes = true
    /// Errors each read throws, one per try, before it works.
    var registryReadFailures: [Error] = []
    var localRestoreFailures: [Error] = []
    var tokenReadFailures: [Error] = []

    // What happens while a step is running.
    var whenCheckStarts: (@MainActor (FirstRouteWorld) -> Void)?
    var duringKeychainWait: Step?
    var duringFirstLaunchSync: Step?
    var duringTokenRead: Step?
    var duringAddressCheck: Step?
    var duringPrefetch: Step?

    // What the check did.
    private(set) var calls: [FirstRouteCall] = []
    private(set) var providerSetupReads = 0
    private(set) var keychainWaits = 0
    private(set) var firstLaunchSyncLimit: Duration?
    private(set) var firstLaunchSyncRouter: AppRouter?
    private(set) var backgroundSyncRouters: [AppRouter] = []
    let backgroundSyncStarted = XCTestExpectation(description: "the background iCloud sync started")

    init() {
        // A check that runs twice starts the background sync twice.
        backgroundSyncStarted.assertForOverFulfill = false
    }

    var hasActiveServer: Bool {
        guard let activeServerID else { return false }
        return serverIDs.contains(activeServerID)
    }

    func count(of call: FirstRouteCall) -> Int {
        calls.filter { $0 == call }.count
    }

    func environment() -> AppRootModel.StartupEnvironment {
        let world = self
        return AppRootModel.StartupEnvironment(
            providerSetupComplete: {
                world.providerSetupReads += 1
                return world.providerSetupComplete
            },
            setProviderSetupComplete: { value in
                world.providerSetupComplete = value
                world.calls.append(.saveProviderSetup(value))
            },
            recordSplashFinished: { world.calls.append(.splashFinished) },
            recordInitialStateCheckStarted: {
                world.calls.append(.checkStarted)
                world.whenCheckStarts?(world)
            },
            recordInitialStateResolved: { state in world.calls.append(.resolved(state)) },
            recordFirstContent: { state in world.calls.append(.firstContent(state)) },
            loadStores: { world.calls.append(.loadStores) },
            keychainRetryWait: {
                world.keychainWaits += 1
                await world.duringKeychainWait?(world)
            },
            retryInitialRegistryRead: {
                world.calls.append(.registryRead)
                if !world.registryReadFailures.isEmpty { throw world.registryReadFailures.removeFirst() }
            },
            restoreLocalSessionForLaunch: {
                world.calls.append(.localSessionRestore)
                if !world.localRestoreFailures.isEmpty { throw world.localRestoreFailures.removeFirst() }
            },
            savedAccountsAreEmpty: { !world.hasSavedAccounts },
            registryIsEmpty: { world.serverIDs.isEmpty },
            registryHasActiveServer: { world.hasActiveServer },
            activeServerID: { world.activeServerID },
            synchronizeForFirstLaunch: { router, limit in
                world.calls.append(.firstLaunchSync)
                world.firstLaunchSyncRouter = router
                world.firstLaunchSyncLimit = limit
                await world.duringFirstLaunchSync?(world)
                return world.firstLaunchSyncFinishes
            },
            synchronize: { router in
                world.backgroundSyncRouters.append(router)
                world.backgroundSyncStarted.fulfill()
            },
            prepareColdLaunch: { world.calls.append(.prepareColdLaunch) },
            hasAccessTokenForActiveServer: { serverID in
                world.calls.append(.tokenRead(serverID))
                await world.duringTokenRead?(world)
                if !world.tokenReadFailures.isEmpty { throw world.tokenReadFailures.removeFirst() }
                return world.hasToken
            },
            checkActiveServerBeforeContinuing: {
                world.calls.append(.addressCheck)
                await world.duringAddressCheck?(world)
            },
            refreshInactiveServers: { world.calls.append(.inactiveServerRefresh) },
            hasServer: { world.hasActiveServer },
            resolveActiveProfileForSession: {
                world.calls.append(.profileResolve)
                return world.profileResolves
            },
            prefetchForInitialRoute: { state in
                world.calls.append(.prefetch(state))
                await world.duringPrefetch?(world)
                return world.prefetchSucceeds
            }
        )
    }
}

/// The launch check that picks the first screen, and the splash it waits for.
@MainActor
final class AppRootFirstRouteTests: XCTestCase {
    // MARK: First route

    func testSignedInLaunchRunsEachStepInOrderAndOpensHome() async throws {
        let world = signedInWorld()
        let model = try makeModel(world)
        model.splashDidFinish()
        await runCheck(model)

        XCTAssertEqual(model.router.authState, .authenticated)
        XCTAssertEqual(world.calls, joined([.splashFinished], openingCalls, [
            .prepareColdLaunch, .tokenRead("server-a"), .addressCheck, .inactiveServerRefresh,
            .profileResolve, .resolved(.authenticated), .prefetch(.authenticated), .firstContent(.authenticated),
        ]))
        XCTAssertNil(model.pendingInitialState)
        XCTAssertFalse(model.isStartupCheckRunning)
        XCTAssertFalse(model.showsCredentialAlert)
        XCTAssertEqual(model.startupAttempt, 0)
        XCTAssertTrue(model.router.path.isEmpty)
        XCTAssertEqual(world.providerSetupReads, 1)
        #if os(iOS)
        // Provider setup is an Apple TV step: iPhone and iPad never mark it.
        XCTAssertFalse(model.didCompleteProviderSetup)
        #endif
    }

    func testProfileThatCannotBeEnteredOpensProfileSelection() async throws {
        let world = signedInWorld()
        // For example, the remembered profile needs its PIN.
        world.profileResolves = false
        let model = try makeModel(world)
        model.splashDidFinish()
        await runCheck(model)

        XCTAssertEqual(model.router.authState, .needsProfile)
        XCTAssertEqual(Array(world.calls.suffix(4)), [
            .profileResolve, .resolved(.needsProfile), .prefetch(.needsProfile), .firstContent(.needsProfile),
        ])
    }

    func testServerWithoutASavedTokenOpensSignIn() async throws {
        let world = signedInWorld()
        world.hasToken = false
        let model = try makeModel(world)
        model.splashDidFinish()
        await runCheck(model)

        XCTAssertEqual(model.router.authState, .needsLogin)
        // No token means no address check and no profile to enter.
        XCTAssertEqual(world.calls, joined([.splashFinished], openingCalls, [
            .prepareColdLaunch, .tokenRead("server-a"),
            .resolved(.needsLogin), .prefetch(.needsLogin), .firstContent(.needsLogin),
        ]))
        XCTAssertTrue(model.router.path.isEmpty)
        XCTAssertFalse(model.showsCredentialAlert)
    }

    func testNothingSavedOpensServerSetup() async throws {
        let world = FirstRouteWorld()
        let model = try makeModel(world)
        await runCheck(model)

        #if os(tvOS)
        // A new Apple TV goes straight to provider setup: it doesn't wait
        // for iCloud and doesn't prepare the saved-profile selector.
        let afterOpening: [FirstRouteCall] = [.resolved(.needsServerSetup), .prefetch(.needsServerSetup)]
        #else
        let afterOpening: [FirstRouteCall] = [
            .firstLaunchSync, .prepareColdLaunch, .resolved(.needsServerSetup), .prefetch(.needsServerSetup),
        ]
        #endif
        XCTAssertEqual(world.calls, joined(openingCalls, afterOpening))
        XCTAssertEqual(model.pendingInitialState, .needsServerSetup)

        model.splashDidFinish()
        XCTAssertEqual(model.router.authState, .needsServerSetup)
        XCTAssertTrue(model.router.path.isEmpty)
        XCTAssertFalse(model.didCompleteProviderSetup)
        await letBackgroundWorkRun()
        XCTAssertTrue(world.backgroundSyncRouters.isEmpty)
    }

    #if os(tvOS)
    func testAppleTVProviderSetupSkipsTheSavedProfilesAndTheTokenRead() async throws {
        let world = FirstRouteWorld()
        // An active server ID and a token with no saved server: provider
        // setup still comes first, and neither is read.
        world.activeServerID = "server-a"
        world.hasToken = true
        world.hasSavedAccounts = true
        let model = try makeModel(world)
        model.splashDidFinish()
        await runCheck(model)

        XCTAssertEqual(model.router.authState, .needsServerSetup)
        XCTAssertEqual(world.calls, joined([.splashFinished], openingCalls, [
            .resolved(.needsServerSetup), .prefetch(.needsServerSetup), .firstContent(.needsServerSetup),
        ]))
        XCTAssertTrue(model.router.path.isEmpty)
        XCTAssertFalse(model.didCompleteProviderSetup)
    }

    func testAppleTVPastProviderSetupWithNoServerPushesServerSetup() async throws {
        let world = FirstRouteWorld()
        world.providerSetupComplete = true
        let model = try makeModel(world)
        XCTAssertTrue(model.didCompleteProviderSetup)
        await runCheck(model)

        XCTAssertEqual(world.calls, joined(openingCalls, [
            .prepareColdLaunch, .resolved(.needsServerSetup), .prefetch(.needsServerSetup),
        ]))
        XCTAssertTrue(model.router.path.isEmpty)

        model.splashDidFinish()
        XCTAssertEqual(model.router.authState, .needsServerSetup)
        XCTAssertEqual(model.router.path, NavigationPath([Route.serverSetup]))
    }

    func testAppleTVWithAServerMarksProviderSetupCompleteOnce() async throws {
        let world = signedInWorld()
        world.providerSetupComplete = false
        let model = try makeModel(world)
        XCTAssertFalse(model.didCompleteProviderSetup)
        await runCheck(model)

        XCTAssertTrue(model.didCompleteProviderSetup)
        XCTAssertTrue(world.providerSetupComplete)
        XCTAssertEqual(world.calls, joined(openingCalls, [
            .saveProviderSetup(true), .prepareColdLaunch, .tokenRead("server-a"), .addressCheck,
            .inactiveServerRefresh, .profileResolve, .resolved(.authenticated), .prefetch(.authenticated),
        ]))
    }
    #endif

    // MARK: iCloud

    #if os(iOS)
    func testNothingSavedWaitsForICloudBeforeRouting() async throws {
        let world = FirstRouteWorld()
        let gate = FirstRouteGate()
        let waiting = expectation(description: "the launch check is waiting for iCloud")
        world.duringFirstLaunchSync = { _ in
            waiting.fulfill()
            await gate.wait()
        }
        let model = try makeModel(world)
        let check = Task { await model.runStartupCheckIfNeeded() }
        await fulfillment(of: [waiting], timeout: 2)

        XCTAssertEqual(world.calls, joined(openingCalls, [.firstLaunchSync]))
        XCTAssertTrue(model.isStartupCheckRunning)
        XCTAssertNil(model.pendingInitialState)
        XCTAssertEqual(world.firstLaunchSyncLimit, Duration.seconds(5))
        XCTAssertTrue(world.firstLaunchSyncRouter === model.router)

        await gate.open()
        await check.value
        XCTAssertEqual(model.pendingInitialState, .needsServerSetup)
        XCTAssertFalse(model.isStartupCheckRunning)
        await letBackgroundWorkRun()
        XCTAssertTrue(world.backgroundSyncRouters.isEmpty)
    }

    func testSavedProfilesWithoutAnActiveServerWaitForICloud() async throws {
        let world = FirstRouteWorld()
        world.hasSavedAccounts = true
        world.serverIDs = ["server-a"]
        // The wait running out changes nothing: launch routes with what it has.
        world.firstLaunchSyncFinishes = false
        let model = try makeModel(world)
        await runCheck(model)

        XCTAssertEqual(world.calls, joined(openingCalls, [
            .firstLaunchSync, .prepareColdLaunch, .resolved(.needsServerSetup), .prefetch(.needsServerSetup),
        ]))
        XCTAssertEqual(model.pendingInitialState, .needsServerSetup)
    }
    #endif

    func testSavedProfilesAndServersSyncWithICloudInTheBackground() async throws {
        let world = signedInWorld()
        let model = try makeModel(world)
        await runCheck(model)
        await fulfillment(of: [world.backgroundSyncStarted], timeout: 2)

        XCTAssertEqual(world.backgroundSyncRouters.count, 1)
        XCTAssertTrue(world.backgroundSyncRouters.first === model.router)
        XCTAssertEqual(world.count(of: .firstLaunchSync), 0)
        XCTAssertEqual(model.pendingInitialState, .authenticated)
    }

    // MARK: Server switches

    func testServerSwitchDuringTheAddressCheckStartsTheCheckAgain() async throws {
        let world = signedInWorld()
        world.duringAddressCheck = { world in
            world.serverIDs.append("server-b")
            world.activeServerID = "server-b"
        }
        let model = try makeModel(world)
        model.splashDidFinish()
        await runCheck(model)

        // The token answer was for the old server, so nothing is routed.
        XCTAssertEqual(model.startupAttempt, 1)
        assertNothingRouted(model)
        XCTAssertFalse(model.showsCredentialAlert)
        XCTAssertEqual(world.calls, joined([.splashFinished], openingCalls, [
            .prepareColdLaunch, .tokenRead("server-a"), .addressCheck, .inactiveServerRefresh,
        ]))

        // The root view runs the check again when the attempt goes up.
        world.duringAddressCheck = nil
        await runCheck(model)
        XCTAssertEqual(world.count(of: .tokenRead("server-b")), 1)
        XCTAssertEqual(model.router.authState, .authenticated)
        XCTAssertEqual(model.startupAttempt, 1)
    }

    func testServerSwitchDuringTheTokenReadStartsTheCheckAgain() async throws {
        let world = signedInWorld()
        world.duringTokenRead = { world in world.activeServerID = "server-b" }
        let model = try makeModel(world)
        model.splashDidFinish()
        await runCheck(model)

        XCTAssertEqual(model.startupAttempt, 1)
        XCTAssertFalse(model.showsCredentialAlert)
        assertNothingRouted(model)
        // A switch isn't a Keychain failure, so the read isn't tried again.
        XCTAssertEqual(world.count(of: .tokenRead("server-a")), 1)
        XCTAssertEqual(world.keychainWaits, 0)
        XCTAssertEqual(world.count(of: .addressCheck), 0)
    }

    func testServerSwitchWhileWaitingToRetryTheTokenReadStartsTheCheckAgain() async throws {
        let world = signedInWorld()
        world.tokenReadFailures = [KeychainReadFailure(status: errSecInteractionNotAllowed)]
        world.duringKeychainWait = { world in world.activeServerID = "server-b" }
        let model = try makeModel(world)
        await runCheck(model)

        XCTAssertEqual(model.startupAttempt, 1)
        XCTAssertFalse(model.showsCredentialAlert)
        assertNothingRouted(model)
        // The second try sees the switch before it reads anything.
        XCTAssertEqual(world.count(of: .tokenRead("server-a")), 1)
        XCTAssertEqual(world.count(of: .tokenRead("server-b")), 0)
        XCTAssertEqual(world.keychainWaits, 1)
    }

    // MARK: Unreadable saved logins

    func testUnreadableServerListShowsTheSavedLoginAlertAndRetryRecovers() async throws {
        let world = signedInWorld()
        world.registryReadFailures = [KeychainReadFailure(status: errSecAuthFailed)]
        let model = try makeModel(world)
        model.splashDidFinish()
        await runCheck(model)

        XCTAssertTrue(model.showsCredentialAlert)
        assertNothingRouted(model)
        XCTAssertEqual(model.startupAttempt, 0)
        // A lasting failure isn't retried, and nothing after it runs.
        XCTAssertEqual(world.calls, [.splashFinished, .checkStarted, .loadStores, .registryRead])
        XCTAssertEqual(world.keychainWaits, 0)

        // Retry in the alert: it closes, and the root view runs the check again.
        model.showsCredentialAlert = false
        model.retryStartup()
        XCTAssertEqual(model.startupAttempt, 1)
        await runCheck(model)
        XCTAssertEqual(model.router.authState, .authenticated)
        XCTAssertFalse(model.showsCredentialAlert)
    }

    /// Only opening Vivid again helps, so there is nothing to retry. OK runs
    /// the check again, which brings the alert back.
    func testALaunchStopShowsItsOwnAlertAndComesBack() async throws {
        for stop in [FreshInstallLocalData.LaunchStop.settingsUnreadable, .oldLoginsNotCleared] {
            let world = signedInWorld()
            world.registryReadFailures = [stop, stop]
            let model = try makeModel(world)
            model.splashDidFinish()
            for _ in 0..<2 {
                await runCheck(model)
                XCTAssertTrue(model.showsLaunchStop)
                XCTAssertEqual(model.launchStop, stop)
                XCTAssertFalse(model.showsCredentialAlert)
                assertNothingRouted(model)
                model.showsLaunchStop = false
                model.retryStartup()
            }
            XCTAssertEqual(world.keychainWaits, 0)
            XCTAssertEqual(world.count(of: .registryRead), 2)
        }
    }

    func testTemporaryKeychainFailureIsRetriedTwice() async throws {
        let world = signedInWorld()
        world.registryReadFailures = [
            KeychainReadFailure(status: errSecInteractionNotAllowed),
            KeychainReadFailure(status: errSecNotAvailable),
        ]
        let model = try makeModel(world)
        model.splashDidFinish()
        await runCheck(model)

        XCTAssertEqual(world.count(of: .registryRead), 3)
        XCTAssertEqual(world.keychainWaits, 2)
        XCTAssertFalse(model.showsCredentialAlert)
        XCTAssertEqual(model.router.authState, .authenticated)
    }

    func testTemporaryKeychainFailureThatLastsShowsTheSavedLoginAlert() async throws {
        let world = signedInWorld()
        let failure = KeychainReadFailure(status: errSecInteractionNotAllowed)
        world.registryReadFailures = [failure, failure, failure]
        let model = try makeModel(world)
        await runCheck(model)

        XCTAssertEqual(world.count(of: .registryRead), 3)
        XCTAssertEqual(world.keychainWaits, 2)
        XCTAssertTrue(model.showsCredentialAlert)
        assertNothingRouted(model)
        XCTAssertEqual(model.startupAttempt, 0)
    }

    func testUnreadableTokenShowsTheSavedLoginAlert() async throws {
        let world = signedInWorld()
        world.tokenReadFailures = [KeychainReadFailure(status: errSecAuthFailed)]
        let model = try makeModel(world)
        model.splashDidFinish()
        await runCheck(model)

        XCTAssertTrue(model.showsCredentialAlert)
        assertNothingRouted(model)
        XCTAssertEqual(model.startupAttempt, 0)
        // The account isn't treated as signed out: nothing is resolved.
        XCTAssertEqual(world.calls, joined([.splashFinished], openingCalls, [
            .prepareColdLaunch, .tokenRead("server-a"),
        ]))
    }

    func testTemporaryTokenFailureIsRetried() async throws {
        let world = signedInWorld()
        world.tokenReadFailures = [KeychainReadFailure(status: errSecInteractionNotAllowed)]
        let model = try makeModel(world)
        model.splashDidFinish()
        await runCheck(model)

        XCTAssertEqual(world.count(of: .tokenRead("server-a")), 2)
        XCTAssertEqual(world.keychainWaits, 1)
        XCTAssertFalse(model.showsCredentialAlert)
        XCTAssertEqual(model.router.authState, .authenticated)
    }

    #if os(tvOS)
    func testAppleTVSessionRestoreFailureShowsTheSavedLoginAlert() async throws {
        let world = signedInWorld()
        world.localRestoreFailures = [KeychainReadFailure(status: errSecAuthFailed)]
        let model = try makeModel(world)
        await runCheck(model)

        XCTAssertTrue(model.showsCredentialAlert)
        assertNothingRouted(model)
        XCTAssertEqual(world.calls, openingCalls)
    }

    func testAppleTVTemporarySessionRestoreFailureReadsTheServerListAgain() async throws {
        let world = signedInWorld()
        world.localRestoreFailures = [KeychainReadFailure(status: errSecInteractionNotAllowed)]
        let model = try makeModel(world)
        await runCheck(model)

        // The two reads are retried together.
        XCTAssertEqual(Array(world.calls.prefix(6)), [
            .checkStarted, .loadStores, .registryRead, .localSessionRestore, .registryRead, .localSessionRestore,
        ])
        XCTAssertEqual(world.keychainWaits, 1)
        XCTAssertFalse(model.showsCredentialAlert)
        XCTAssertEqual(model.pendingInitialState, .authenticated)
    }
    #endif

    // MARK: Prefetch

    func testRefusedPrefetchStartsTheCheckAgainWithoutRouting() async throws {
        let world = signedInWorld()
        world.prefetchSucceeds = false
        let model = try makeModel(world)
        model.splashDidFinish()
        await runCheck(model)

        XCTAssertEqual(model.startupAttempt, 1)
        assertNothingRouted(model)
        XCTAssertFalse(model.showsCredentialAlert)
        XCTAssertEqual(Array(world.calls.suffix(2)), [.resolved(.authenticated), .prefetch(.authenticated)])
    }

    // MARK: Cancellation

    func testCheckCancelledBeforeItsFirstReadDoesNothing() async throws {
        let world = signedInWorld()
        world.whenCheckStarts = { _ in cancelFirstRouteTask() }
        let model = try makeModel(world)
        model.splashDidFinish()
        await runCheck(model)

        XCTAssertEqual(world.calls, [.splashFinished, .checkStarted, .loadStores])
        assertCancelledCheckLeftNoTrace(model)
    }

    func testCheckCancelledDuringAFailedTokenReadShowsNoAlert() async throws {
        let world = signedInWorld()
        world.tokenReadFailures = [KeychainReadFailure(status: errSecAuthFailed)]
        world.duringTokenRead = { _ in cancelFirstRouteTask() }
        let model = try makeModel(world)
        model.splashDidFinish()
        await runCheck(model)

        XCTAssertEqual(world.count(of: .tokenRead("server-a")), 1)
        assertCancelledCheckLeftNoTrace(model)
    }

    func testCheckCancelledDuringAServerSwitchDoesNotStartAgain() async throws {
        // Once in the token read, once in the address check.
        for switchesDuringTokenRead in [true, false] {
            let world = signedInWorld()
            let switchAndCancel: FirstRouteWorld.Step = { world in
                world.activeServerID = "server-b"
                cancelFirstRouteTask()
            }
            if switchesDuringTokenRead {
                world.duringTokenRead = switchAndCancel
            } else {
                world.duringAddressCheck = switchAndCancel
            }
            let model = try makeModel(world)
            model.splashDidFinish()
            await runCheck(model)

            XCTAssertEqual(world.count(of: .addressCheck), switchesDuringTokenRead ? 0 : 1)
            assertCancelledCheckLeftNoTrace(model)
        }
    }

    func testCheckCancelledDuringARefusedPrefetchDoesNotStartAgain() async throws {
        let world = signedInWorld()
        world.prefetchSucceeds = false
        world.duringPrefetch = { _ in cancelFirstRouteTask() }
        let model = try makeModel(world)
        model.splashDidFinish()
        await runCheck(model)

        XCTAssertEqual(world.count(of: .prefetch(.authenticated)), 1)
        assertCancelledCheckLeftNoTrace(model)
    }

    // MARK: Splash

    func testRouteWaitsForTheSplashAndCommitsOnce() async throws {
        let world = signedInWorld()
        let model = try makeModel(world)
        await runCheck(model)

        // The check is done, but the splash is still playing.
        XCTAssertEqual(model.router.authState, .loading)
        XCTAssertEqual(model.pendingInitialState, .authenticated)
        XCTAssertFalse(model.isStartupCheckRunning)
        XCTAssertFalse(model.splashFinished)
        XCTAssertEqual(world.count(of: .firstContent(.authenticated)), 0)

        model.splashDidFinish()
        XCTAssertTrue(model.splashFinished)
        XCTAssertEqual(model.router.authState, .authenticated)
        XCTAssertNil(model.pendingInitialState)
        XCTAssertEqual(Array(world.calls.suffix(2)), [.splashFinished, .firstContent(.authenticated)])

        model.splashDidFinish()
        XCTAssertEqual(world.count(of: .firstContent(.authenticated)), 1)
        XCTAssertEqual(model.router.authState, .authenticated)
    }

    func testSplashFinishingDuringTheCheckCommitsWhenTheCheckEnds() async throws {
        let world = signedInWorld()
        let gate = FirstRouteGate()
        let reading = expectation(description: "the token read started")
        world.duringTokenRead = { _ in
            reading.fulfill()
            await gate.wait()
        }
        let model = try makeModel(world)
        let check = Task { await model.runStartupCheckIfNeeded() }
        await fulfillment(of: [reading], timeout: 2)

        model.splashDidFinish()
        XCTAssertEqual(model.router.authState, .loading)
        XCTAssertTrue(model.isStartupCheckRunning)

        await gate.open()
        await check.value
        XCTAssertEqual(model.router.authState, .authenticated)
        XCTAssertFalse(model.isStartupCheckRunning)
        XCTAssertEqual(world.calls.last, .firstContent(.authenticated))
    }

    func testSecondCheckDoesNothingWhileOneIsRunning() async throws {
        let world = signedInWorld()
        let gate = FirstRouteGate()
        let reading = expectation(description: "the token read started")
        world.duringTokenRead = { _ in
            reading.fulfill()
            await gate.wait()
        }
        let model = try makeModel(world)
        let first = Task { await model.runStartupCheckIfNeeded() }
        await fulfillment(of: [reading], timeout: 2)
        XCTAssertTrue(model.isStartupCheckRunning)
        let callsSoFar = world.calls

        // Only the first check waits at the gate, so a second one that did
        // run would finish and fail here rather than hang.
        world.duringTokenRead = nil
        await model.runStartupCheckIfNeeded()
        XCTAssertEqual(world.calls, callsSoFar)
        XCTAssertTrue(model.isStartupCheckRunning)

        await gate.open()
        await first.value
        XCTAssertEqual(world.count(of: .checkStarted), 1)
        XCTAssertEqual(world.count(of: .tokenRead("server-a")), 1)
        XCTAssertEqual(model.pendingInitialState, .authenticated)
        XCTAssertFalse(model.isStartupCheckRunning)
    }

    func testCheckDoesNothingOnceARouteIsShowing() async throws {
        let world = signedInWorld()
        let model = try makeModel(world)
        model.splashDidFinish()
        await runCheck(model)
        XCTAssertEqual(model.router.authState, .authenticated)
        let callsSoFar = world.calls

        await runCheck(model)
        XCTAssertEqual(world.calls, callsSoFar)
        XCTAssertFalse(model.isStartupCheckRunning)
        XCTAssertEqual(model.router.authState, .authenticated)
    }

    // MARK: Helpers

    /// One server, active, with a saved profile whose token can be read. On
    /// Apple TV, provider setup is already behind it.
    private func signedInWorld() -> FirstRouteWorld {
        let world = FirstRouteWorld()
        world.serverIDs = ["server-a"]
        world.activeServerID = "server-a"
        world.hasSavedAccounts = true
        world.hasToken = true
        #if os(tvOS)
        world.providerSetupComplete = true
        #endif
        return world
    }

    private func makeModel(_ world: FirstRouteWorld) throws -> AppRootModel {
        // A debug iPhone or iPad build launched with this set skips the check.
        try XCTSkipIf(ProcessInfo.processInfo.environment["VIVID_SHOW_SERVER_SETUP"] == "1")
        return AppRootModel(environment: world.environment())
    }

    /// Runs the check in its own task, as the root view's `.task` does, so a
    /// test that cancels it cancels nothing else.
    private func runCheck(_ model: AppRootModel) async {
        await Task { await model.runStartupCheckIfNeeded() }.value
    }

    /// Lets a task the check started and didn't wait for have its turn.
    private func letBackgroundWorkRun() async {
        for _ in 0..<5 { await Task.yield() }
    }

    /// What every launch starts with: the server list, then on Apple TV the
    /// saved session.
    private var openingCalls: [FirstRouteCall] {
        #if os(tvOS)
        return [.checkStarted, .loadStores, .registryRead, .localSessionRestore]
        #else
        return [.checkStarted, .loadStores, .registryRead]
        #endif
    }

    private func joined(_ parts: [FirstRouteCall]...) -> [FirstRouteCall] {
        parts.flatMap { $0 }
    }

    private func assertNothingRouted(_ model: AppRootModel, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(model.router.authState, .loading, file: file, line: line)
        XCTAssertNil(model.pendingInitialState, file: file, line: line)
        XCTAssertFalse(model.isStartupCheckRunning, file: file, line: line)
    }

    private func assertCancelledCheckLeftNoTrace(
        _ model: AppRootModel, file: StaticString = #filePath, line: UInt = #line
    ) {
        assertNothingRouted(model, file: file, line: line)
        XCTAssertFalse(model.showsCredentialAlert, file: file, line: line)
        XCTAssertEqual(model.startupAttempt, 0, file: file, line: line)
    }
}
