import SwiftUI
import UIKit

/// The app's root: the launch splash, then whichever screen the sign-in
/// state calls for. Everything below the two identity keys is rebuilt when
/// the active server or saved profile changes; the startup check and the
/// observers sit outside them and are never restarted by a rebuild.
struct ContentView: View {
    @State private var model = AppRootModel()
    @AppStorage(SharedStorage.profileIdKey, store: SharedDefaults.shared.suite) private var queueProfileID: String?
    @StateObject private var overlayPrefs = OverlayPrefsStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init() {}

    private var router: AppRouter { model.router }

    /// How long the splash takes to hand over to the first screen.
    private var handoffDuration: Double { reduceMotion ? 0.2 : 0.55 }

    var body: some View {
        @Bindable var model = model
        savedProfileKeyedContent
            .onOpenURL { url in
                NotificationCenter.default.post(name: .vividDeepLink, object: nil, userInfo: ["url": url])
            }
            #if os(iOS)
            .onContinueUserActivity(LibrarySpotlightIndexer.openActivityType) { activity in
                LibrarySpotlightIndexer.shared.open(activity)
            }
            // A shared title's web link. SwiftUI can deliver one here, through
            // `onOpenURL` or both; `handleDeepLink` takes the first.
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                guard let url = activity.webpageURL else { return }
                NotificationCenter.default.post(name: .vividDeepLink, object: nil, userInfo: ["url": url])
            }
            #endif
            .task(id: model.startupAttempt) {
                await model.runStartupCheckIfNeeded()
            }
            .sheet(isPresented: $model.showsCloudRestore) {
                TVCloudRestoreView(onRestored: model.cloudRestoreFinished)
                    .vividGlassSheet(startsTall: true)
            }
            .environmentObject(overlayPrefs)
            .preferredColorScheme(.dark)
            .progressViewStyle(VividLoadingProgressStyle())
            .onReceive(NotificationCenter.default.publisher(for: .vividDeepLink)) { notification in
                model.receiveDeepLink(notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: .vividSavedProfileChosen)) { _ in
                guard model.router.authState == .authenticated else { return }
                #if os(iOS)
                model.episodeAlertsSessionChanged()
                #endif
                model.openPendingDeepLink()
            }
            #if os(iOS)
            .modifier(PendingSelectionModifier())
            .onChange(of: RequestAlertScanner.sourceID) { _, _ in
                guard router.authState == .authenticated, !RequestAlertScanner.sourcePending,
                      EpisodeAirNotifications.shared.requestsEnabled else { return }
                AvailabilityNotifications.shared.refresh(scope: EpisodeAirNotifications.activeScope(), force: true)
            }
            // A link that waited for the player opens once it closes.
            .onChange(of: model.isVideoOpen) { _, isOpen in
                guard !isOpen, router.authState == .authenticated, !TVSavedAccountStore.shared.showsSelector else { return }
                model.openPendingDeepLink()
            }
            #endif
            .onAppear {
                model.rootViewAppeared()
            }
            .onReceive(NotificationCenter.default.publisher(for: .vividSessionExpired)) { notification in
                model.sessionDidExpire(notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: .vividProfileSelectionRequired)) { _ in
                model.profileSelectionDidBecomeRequired()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                LaunchTimeline.recordMemoryWarning(scenePhase.timelineToken)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
                LaunchTimeline.recordTermination(scenePhase.timelineToken)
            }
            #if os(tvOS)
            // A phone can start a title here while Vivid is in front. Kept
            // on the root, which no player or page covers.
            .task(id: playOnListener) {
                guard playOnListener != nil else { return }
                await PlayOnReceiver.shared.run(screen: PlayOnReceiver.shared.screen(router: router))
            }
            .onChange(of: router.authState, initial: true) {
                model.noteProviderSetupIfComplete()
            }
            #endif
            .task(id: pluginSyncKey(MDBListSyncStore.shared.contextKey)) {
                await model.syncMDBList(scenePhase: scenePhase)
            }
            .task(id: pluginSyncKey(SimklSyncStore.shared.contextKey)) {
                await model.syncSimkl(scenePhase: scenePhase)
            }
            .task(id: pluginSyncKey(TraktApp.isAvailable ? TraktSyncStore.shared.contextKey : "unavailable")) {
                await model.syncTrakt(scenePhase: scenePhase)
            }
            .onChange(of: router.presentedPlayer?.id) { _, _ in
                PlaybackQueue.shared.presentationChanged()
            }
            .onChange(of: TVSavedAccountStore.shared.showsSelector) { _, showing in
                #if os(tvOS)
                // Holding the avatar opened it, and Back can return to the same
                // profile. Choosing another one ends its queue below.
                if showing, WhosWatchingReturn.shared.isOpen { return }
                #else
                // It names something of the profile that's leaving.
                if showing { LiveTouchUndoNote.hide(animated: false) }
                #endif
                PlaybackQueue.shared.sessionChanged(locked: showing || router.authState != .authenticated)
            }
            .onChange(of: TVLoginPreparation.shared.isPresented) { _, showing in
                PlaybackQueue.shared.sessionChanged(locked: showing || router.authState != .authenticated)
            }
            .onChange(of: TVSavedAccountStore.shared.busy) { _, _ in
                PlaybackQueue.shared.sessionChanged(locked: router.authState != .authenticated)
            }
            .onChange(of: TVSavedAccountStore.shared.contentRevision) { _, _ in
                PlaybackQueue.shared.sessionChanged(locked: router.authState != .authenticated)
            }
            .onChange(of: TVSavedAccountStore.shared.lostSessionRevision) { _, _ in
                PlayerIdentityBoundary.endEngagedVideoPictureInPicture()
                router.presentedPlayer = nil
            }
            .onChange(of: TVSavedAccountStore.shared.activeID) { _, _ in
                PlaybackQueue.shared.sessionChanged(locked: router.authState != .authenticated)
            }
            .task(id: router.authState) {
                PlaybackQueue.shared.sessionChanged(locked: router.authState != .authenticated)
                await model.authStateChanged()
            }
            .task(id: queueProfileID) {
                PlaybackQueue.shared.sessionChanged(locked: router.authState != .authenticated)
                await model.activeProfileChanged()
            }
            .task(id: ServerRegistry.shared.activeServerId) {
                PlaybackQueue.shared.sessionChanged(locked: router.authState != .authenticated)
                await model.activeServerChanged()
            }
            .task {
                // Prism: SharePlay sessions can arrive at any time, including
                // the launch a FaceTime invitation opens Vivid for.
                PrismCenter.shared.startListening(router: router)
            }
            .modifier(PrismAlertPresenter())
            .onChange(of: scenePhase) { _, phase in
                model.scenePhaseChanged(to: phase)
            }
            #if os(iOS)
            .onChange(of: PictureInPictureCoordinator.shared.isEngaged) {
                // Picture in Picture starting stops the away clock; ending
                // while hidden starts a fresh interval.
                if scenePhase == .background { model.applyBackgroundAwayClock() }
            }
            #endif
    }

    #if os(tvOS)
    /// Who listens for a phone: the server and profile in use while Vivid is
    /// in front, else nil.
    private var playOnListener: String? {
        guard scenePhase == .active, router.authState == .authenticated, !TVSavedAccountStore.shared.linksWait,
              let server = ServerRegistry.shared.activeServerId, let profile = queueProfileID else { return nil }
        return server + "|" + profile
    }
    #endif

    private func pluginSyncKey(_ contextKey: String) -> String {
        "\(contextKey)|\(scenePhase.timelineToken)|\(router.authState.diagnosticsState)"
    }

    // MARK: Identity layers

    private var savedProfileKeyedContent: some View {
        serverKeyedContent
            #if os(tvOS)
            .background { TVAppBackdrop() }
            #endif
            .id(TVSavedAccountStore.shared.contentRevision)
    }

    private var serverKeyedContent: some View {
        @Bindable var model = model
        return launchStack
            .environment(router)
            .alert("Saved login unavailable", isPresented: $model.showsCredentialAlert) {
                Button("Retry") { model.retryStartup() }
            } message: {
                Text("Vivid couldn’t read your saved login from Keychain. Your saved account has not been removed. Try again.")
            }
            .alert(launchStopTitle, isPresented: $model.showsLaunchStop) {
                // The check runs and stops again, so the alert comes back
                // rather than leaving an empty screen.
                Button("OK", role: .cancel) { model.retryStartup() }
            } message: {
                if model.launchStop == .oldLoginsNotCleared {
                    Text("Close Vivid and open it again.")
                } else {
                    Text("Close Vivid and open it again. Your logins are safe.")
                }
            }
            .id(ServerRegistry.shared.activeServerId)
    }

    private var launchStopTitle: LocalizedStringKey {
        model.launchStop == .oldLoginsNotCleared ? "Saved login unavailable" : "Couldn’t load your settings"
    }

    // MARK: Launch

    private var launchStack: some View {
        ZStack {
            // Keyed to the splash finishing, so the first screen replacing the
            // loading layer in the same update fades in with it.
            routedContent
                .opacity(model.splashFinished ? 1 : 0)
                .animation(.easeInOut(duration: 0.6 * handoffDuration).delay(0.4 * handoffDuration), value: model.splashFinished)
                .disabled(model.showsSplashOverlay)
                .accessibilityHidden(model.showsSplashOverlay)

            if model.showsSplashOverlay {
                VividStartupView(
                    isContentReady: model.pendingInitialState != nil,
                    isLoading: model.isStartupCheckRunning && !model.showsCredentialAlert,
                    onCompletion: model.splashDidFinish
                )
                .animation(.easeInOut(duration: 0.4 * handoffDuration)) { splash in
                    splash
                        .opacity(model.splashFinished ? 0 : 1)
                        .scaleEffect(model.splashFinished && !reduceMotion ? 0.96 : 1)
                }
                .zIndex(1)
            }
        }
        .background { VividAppBackdrop() }
        .task(id: model.splashFinished) {
            await model.removeSplashAfterHandoff(duration: handoffDuration)
        }
    }

    // MARK: Routing

    #if os(tvOS)
    @ViewBuilder
    private var routedContent: some View {
        if TVLoginPreparation.shared.isPresented {
            TVLoginPreparationView()
        } else if TVSavedAccountStore.shared.replacesPages {
            ZStack {
                Color.clear.ignoresSafeArea()
                VividLoadingDots()
            }
        } else if model.didCompleteProviderSetup, isPastSetup, TVSavedAccountStore.shared.showsSelector {
            TVSavedProfilesScreen(router: router)
        } else {
            switch router.authState {
            case .loading:
                Color.clear.ignoresSafeArea()
            case .needsServerSetup, .needsLogin:
                signedOutStack {
                    TVProviderSelectionView(onRestore: model.beginCloudRestore)
                }
                .toolbar(.hidden, for: .navigationBar)
            case .needsProfile:
                Color.clear.ignoresSafeArea()
                    .onAppear { model.beginLoginPreparation() }
            case .authenticated:
                TVMainTabView(router: router)
                    .modifier(ProfileSwitchDestinationOpener(router: router))
            }
        }
    }
    #else
    @ViewBuilder
    private var routedContent: some View {
        if TVLoginPreparation.shared.isPresented {
            // Outside the signed-out stack, so the Duo's strip is measured
            // here too, for the profile choice and failure pages.
            TVLoginPreparationView()
                .duoStripEnvironment()
        } else if TVSavedAccountStore.shared.replacesPages {
            ZStack {
                VividAppBackdrop()
                MobilePageLoadingDots()
            }
        } else if isPastSetup, TVSavedAccountStore.shared.showsSelector {
            PhoneSavedProfilesScreen()
                .modifier(PlayerOverSelectorModifier(router: router))
        } else {
            switch router.authState {
            case .loading:
                VividAppBackdrop()
            case .needsServerSetup:
                signedOutStack {
                    PhoneProviderSelectionView(router: router, onRestore: model.beginCloudRestore)
                }
            case .needsLogin:
                signedOutStack {
                    LoginView(router: router)
                }
            case .needsProfile:
                VividAppBackdrop()
                    .onAppear { model.beginLoginPreparation() }
            case .authenticated:
                MainTabView(router: router)
                    .modifier(ProfileSwitchDestinationOpener(router: router))
                    // Under the player Who's watching waits for. The shell
                    // stays, because it presents that player. Live's is part
                    // of the shell, and covers the rest of it itself.
                    .opacity(TVSavedAccountStore.shared.selectorWaitsForVideo && !router.isLiveFullScreen ? 0 : 1)
            }
        }
    }
    #endif

    private var isPastSetup: Bool {
        router.authState != .loading && router.authState != .needsServerSetup
    }

    private func signedOutStack<Root: View>(@ViewBuilder root: () -> Root) -> some View {
        @Bindable var router = router
        return NavigationStack(path: $router.path) {
            root()
                .navigationDestination(for: Route.self) { route in
                    signedOutDestination(route)
                }
        }
        #if os(iOS)
        // Outside the main tab shell, so the Duo's strip is measured here.
        .duoStripEnvironment()
        #endif
    }

    @ViewBuilder
    private func signedOutDestination(_ route: Route) -> some View {
        switch route {
        case .serverNeedsSetup:
            #if os(tvOS)
            TVServerNeedsSetupView(router: router)
            #else
            ServerNeedsSetupView(router: router)
            #endif
        #if os(tvOS)
        case .login:
            TVLoginView(router: router)
        case .serverSetup:
            TVServerSetupView(router: router, prefillCurrentServer: true)
        #endif
        default:
            EmptyStateView(icon: "questionmark.circle", title: "Unknown", subtitle: nil)
                .vividPageBackground()
        }
    }
}

/// Opens what a switch to another saved profile asked for (a title or a
/// search from Search's other-profile rows) once the shell the switch
/// rebuilt is showing. The switch sets it just after `select` returns, while
/// the old shell is already gone, so `initial: true` catches it as the new
/// shell appears; one set while a shell is up opens straight away.
private struct ProfileSwitchDestinationOpener: ViewModifier {
    let router: AppRouter

    func body(content: Content) -> some View {
        content
            .onChange(of: router.profileSwitchDestination, initial: true) {
                router.openProfileSwitchDestination(contentRevision: TVSavedAccountStore.shared.contentRevision)
            }
    }
}
