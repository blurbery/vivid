#if os(tvOS) || os(iOS)
import SwiftUI
import OSLog

/// Why login preparation stopped, mapped to the recovery the user can take.
/// Each case names the real cause so a dead server, an expired sign-in and a
/// mistyped PIN no longer share one generic message.
enum LoginPreparationFailure: Equatable {
    case offline
    case unreachable
    case wrongPIN
    case tooManyAttempts
    case signInExpired
    case serverError
    case unexpectedResponse
    case noPrimaryProfile
    /// A household member's saved profile whose Silo profile is gone.
    case profileUnavailable
    /// Emby's parental controls don't let the account in right now.
    case accountRestricted
    case unknown

    /// `usesNativeUser` is for an Emby or Jellyfin account. Its sign-in only
    /// ends with a 401 the server has confirmed, so a 403 there refuses the
    /// one request and mustn't offer to sign out.
    static func classify(_ error: Error, enteredPIN: Bool, usesNativeUser: Bool = false) -> LoginPreparationFailure {
        let error = unwrapped(error)
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return .offline
            default: return .unreachable
            }
        }
        if let status = httpStatus(of: error) {
            switch status {
            case 403 where usesNativeUser: return .unknown
            case 401, 403: return enteredPIN ? .wrongPIN : .signInExpired
            case 429: return .tooManyAttempts
            // Gateway and Cloudflare origin errors mean the server behind the
            // proxy is down, not that it answered badly.
            case 502, 503, 504, 520...524, 530: return .unreachable
            case 500...599: return .serverError
            default: return .unknown
            }
        }
        if case EmbyError.accountRestricted = error { return .accountRestricted }
        if enteredPIN, case ProfileTransitionError.missingPINProof = error { return .wrongPIN }
        if case HTTPError.decodingFailed = error { return .unexpectedResponse }
        if case HTTPError.invalidResponse = error { return .unexpectedResponse }
        return .unknown
    }

    /// Network failures that are worth one quiet retry before showing an error.
    static func isTemporary(_ error: Error) -> Bool {
        let error = unwrapped(error)
        if let urlError = error as? URLError {
            return [.timedOut, .networkConnectionLost, .cannotConnectToHost, .notConnectedToInternet].contains(urlError.code)
        }
        if case HTTPError.http(let status, _) = error { return [502, 503, 504].contains(status) }
        return false
    }

    /// The transport error inside the HTTP client's network wrapper.
    private static func unwrapped(_ error: Error) -> Error {
        if case HTTPError.network(let underlying) = error { return underlying }
        return error
    }

    private static func httpStatus(of error: Error) -> Int? {
        if case HTTPError.http(let code, _) = error { return code }
        if case APIError.httpError(let code) = error { return code }
        return nil
    }

    var title: String {
        switch self {
        case .offline: String(localized: "You’re offline")
        case .unreachable: String(localized: "Can’t reach your server")
        case .wrongPIN: String(localized: "That PIN didn’t match")
        case .tooManyAttempts: String(localized: "Too many attempts")
        case .signInExpired: String(localized: "Your sign-in has expired")
        case .serverError: String(localized: "Your server ran into a problem")
        case .unexpectedResponse: String(localized: "Unexpected server response")
        case .noPrimaryProfile: String(localized: "No primary profile")
        case .profileUnavailable: String(localized: "This profile isn’t available")
        case .accountRestricted, .unknown: String(localized: "Couldn’t open your profile")
        }
    }

    var message: String {
        switch self {
        case .offline:
            String(localized: "Check your Wi-Fi or network connection, then try again.")
        case .unreachable:
            String(localized: "The server isn’t responding. If it has moved or shut down, go back and sign in to a different server.")
        case .wrongPIN:
            String(localized: "Enter the profile PIN again.")
        case .tooManyAttempts:
            String(localized: "Wait a minute, then try again.")
        case .signInExpired:
            String(localized: "This server signed you out, or your sign-in timed out. Sign in again to continue.")
        case .serverError:
            String(localized: "It returned an error while loading your profile. Try again in a moment.")
        case .unexpectedResponse:
            String(localized: "Check the server address and any reverse proxy in front of it, then try again.")
        case .noPrimaryProfile:
            String(localized: "Set a primary profile for this account on your server, then try again.")
        case .profileUnavailable:
            String(localized: "It may have been removed from your server. Try again, or go back and remove this profile from Vivid.")
        case .accountRestricted:
            String(localized: "This account can’t be used right now. Your server limits when it can be used.")
        case .unknown:
            String(localized: "Something went wrong while preparing your profile. Try again, or go back and sign in to a different server.")
        }
    }

    var symbol: String {
        switch self {
        case .offline: "wifi.slash"
        case .unreachable: "server.rack"
        case .wrongPIN, .tooManyAttempts: "lock"
        case .signInExpired: "person.crop.circle.badge.exclamationmark"
        case .serverError, .unexpectedResponse: "exclamationmark.triangle"
        case .noPrimaryProfile: "person.crop.circle.badge.questionmark"
        case .profileUnavailable: "person.crop.circle.badge.xmark"
        case .accountRestricted, .unknown: "exclamationmark.circle"
        }
    }

    /// What the PIN pad says when a PIN it checked was refused. Nil for the
    /// failures that leave the pad for the failure page.
    var pinPadMessage: String? {
        switch self {
        case .wrongPIN: String(localized: "That PIN didn’t match. Try again.")
        case .tooManyAttempts: String(localized: "Too many attempts. Wait a minute, then try again.")
        default: nil
        }
    }

    /// An expired sign-in can't be fixed by retrying, so its primary action
    /// leaves the account instead.
    var primaryActionSignsOut: Bool { self == .signInExpired }

    var primaryTitle: String {
        switch self {
        case .wrongPIN: String(localized: "Enter PIN")
        case .signInExpired: String(localized: "Sign in again")
        default: String(localized: "Try again")
        }
    }

    var primarySymbol: String {
        switch self {
        case .wrongPIN: "lock.open"
        case .signInExpired: "person.crop.circle"
        default: "arrow.clockwise"
        }
    }
}

/// Gets a signed-in account ready before Home appears: enters its viewing
/// profile (asking for a PIN or a household member when needed), saves a new
/// saved profile, and warms Home's local content.
@Observable @MainActor
final class TVLoginPreparation {
    static let shared = TVLoginPreparation()
    var isPresented = false
    var status = String(localized: "Getting ready")
    var ready = false
    private(set) var failure: LoginPreparationFailure?
    /// Name of the server the failure belongs to, so the page says which
    /// server it is stuck on.
    private(set) var failedServerName: String?
    var pinProfile: UserProfile?
    /// Why the server refused the PIN just typed. The pad stays up and shows
    /// it, where this used to open the failure page.
    private(set) var pinRejection: LoginPreparationFailure?
    /// Household members to choose from when a new saved profile signs in to
    /// a Silo account with more than one viewing profile.
    private(set) var profileChoices: [UserProfile]?
    private var chosenProfile: UserProfile?
    /// Signing in from the sign-in form adds a saved profile, so a Silo
    /// account with several viewing profiles chooses one.
    private var isNewSignIn = false
    private(set) var isSigningOut = false
    private(set) var showsWelcome = false
    private var router: AppRouter?
    /// The saved profile being prepared, if it was saved already.
    private var preparedAccountID: String?
    private let completionKey = "vivid.didCompleteFirstLoginPreparation"

    /// Longest Home waits for a first Studios & Networks load.
    static let studiosNetworksWait: TimeInterval = 120

    func begin(router: AppRouter, newSignIn: Bool = false) async {
        guard !isPresented else { return }
        self.router = router
        showsWelcome = !UserDefaults.standard.bool(forKey: completionKey)
        chosenProfile = nil
        isNewSignIn = newSignIn
        preparedAccountID = TVSavedAccountStore.shared.activeID
        isPresented = true
        await prepare()
    }

    func prepare(pin: String? = nil) async {
        guard !isSigningOut else { return }
        ready = false
        failure = nil
        status = String(localized: "Getting ready")
        // The pad stays up while its PIN is checked, so a wrong one is
        // answered on it.
        if pin == nil { pinProfile = nil }
        pinRejection = nil
        profileChoices = nil
        // Only the PIN check itself can mean a wrong PIN. A 401 from the
        // profile list is an expired sign-in even when a PIN was typed.
        var checkedPIN = false
        do {
            let account = await TokenStore.shared.refreshAccountIdentity()
            let store = TVSavedAccountStore.shared
            if !AuthService.shared.hasProfile {
                let profiles = try await retryTemporaryFailure { try await StartupContentPrefetcher.fetchProfiles() }
                guard let target = profileToEnter(in: profiles, store: store) else {
                    pinProfile = nil
                    return
                }
                let pin = Self.pinToSubmit(pin, typedFor: pinProfile, target: target)
                if target.hasPin, pin == nil {
                    pinProfile = target
                    return
                }
                checkedPIN = pin != nil
                try await AuthService.shared.selectProfile(profileId: target.id, pin: pin, requiresPIN: target.hasPin)
                store.noteChosenProfile(target, profileCount: profiles.count)
            }
            pinProfile = nil
            guard try await savePendingProfile(store) else { return }
            // Home hydrates its profile-scoped disk snapshot before its first
            // render. Fresh sections and libraries must not gate the handoff.
            guard account == (await TokenStore.shared.refreshAccountIdentity()) else { throw CancellationError() }
            guard await StartupContentPrefetcher.prefetchAuthenticatedContent() else { throw CancellationError() }
            await waitForStudiosNetworks()
            try Task.checkCancellation()
            guard account == (await TokenStore.shared.refreshAccountIdentity()) else { throw CancellationError() }
            ready = true
        } catch is CancellationError {
            cancel()
        } catch {
            Logger(subsystem: "Vivid", category: "LoginPreparation")
                .error("Profile preparation failed: \(String(describing: type(of: error)), privacy: .public)")
            let failure = LoginPreparationFailure.classify(
                error, enteredPIN: checkedPIN, usesNativeUser: MediaServerProvider.active.usesNativeUser
            )
            if Self.staysOnPINPad(failure, checkedPIN: checkedPIN, padIsShowing: pinProfile != nil) {
                pinRejection = failure
            } else {
                pinProfile = nil
                fail(failure)
            }
        }
    }

    /// A PIN the server refused, or refused to check after too many tries,
    /// is answered on the pad that asked for it. Everything else, and the
    /// same answers with no pad showing, opens the failure page.
    static func staysOnPINPad(_ failure: LoginPreparationFailure, checkedPIN: Bool, padIsShowing: Bool) -> Bool {
        checkedPIN && padIsShowing && failure.pinPadMessage != nil
    }

    /// The PIN to check against the profile about to be entered. A PIN
    /// typed on a pad that named another profile is dropped, so the profile
    /// the server now gives is asked for by name, never tried with it.
    nonisolated static func pinToSubmit(_ pin: String?, typedFor shown: UserProfile?, target: UserProfile) -> String? {
        guard let pin else { return nil }
        if let shown, shown.id != target.id { return nil }
        return pin
    }

    /// Checks a PIN typed on the pad and enters its profile. The pad stays
    /// open for a refused PIN; any other ending has left the pad already.
    func submitPIN(_ pin: String) async -> PINEntryOutcome {
        await prepare(pin: pin)
        if let message = pinRejection?.pinPadMessage, pinProfile != nil { return .rejected(message) }
        return pinProfile == nil ? .accepted : .dismissed
    }

    /// The viewing profile to enter, or nil when preparation stopped to show
    /// a failure or the household choice.
    private func profileToEnter(in profiles: [UserProfile], store: TVSavedAccountStore) -> UserProfile? {
        switch store.profileTarget(newSignIn: isNewSignIn) {
        case .bound(let profileID):
            // A household member's saved profile never falls back to the
            // primary profile.
            guard let bound = profiles.first(where: { $0.id == profileID }) else {
                fail(.profileUnavailable)
                return nil
            }
            return bound
        case .choose where profiles.count > 1:
            store.beginProfileChoice()
            guard let chosen = chosenProfile.flatMap({ chosen in profiles.first { $0.id == chosen.id } }) else {
                chosenProfile = nil
                profileChoices = profiles.filter(\.isPrimary) + profiles.filter { !$0.isPrimary }
                return nil
            }
            return chosen
        case .choose, .primary:
            guard let primary = profiles.first(where: \.isPrimary) ?? (profiles.count == 1 ? profiles.first : nil) else {
                fail(.noPrimaryProfile)
                return nil
            }
            return primary
        }
    }

    /// A new saved profile is saved once its viewing profile is entered.
    /// Returns false when that failed and the failure page is showing.
    private func savePendingProfile(_ store: TVSavedAccountStore) async throws -> Bool {
        guard let pending = store.pendingProfileChoice else { return true }
        if pending.profile == nil {
            // Entered before preparation began, such as the only profile.
            let profiles = try await retryTemporaryFailure { try await StartupContentPrefetcher.fetchProfiles() }
            guard let live = profiles.first(where: { $0.id == AuthService.shared.profileId }) else {
                fail(.unknown)
                return false
            }
            store.noteChosenProfile(live, profileCount: profiles.count)
        }
        guard await store.commitProfileChoice() else {
            fail(.unknown)
            return false
        }
        return true
    }

    /// Home waits for Studios & Networks, so its row is there when Home first
    /// appears. Saved results are ready almost at once, so this only takes a
    /// while the first time for a server and profile. A failure, or a load
    /// still running after the limit, never holds Home: the row fills in later.
    private func waitForStudiosNetworks() async {
        let store = StudiosNetworksStore.shared
        // Clear a status left from another account or profile, then start or
        // join this one's load. That runs before the first check below, and a
        // retry shows as loading straight away.
        store.refresh()
        Task { await store.loadIfNeeded() }
        let start = Date()
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            let elapsed = Date().timeIntervalSince(start)
            guard elapsed < Self.studiosNetworksWait else { return }
            switch store.status {
            // Results on screen, saved or fresh, are enough. A refresh of saved
            // results carries on behind Home.
            case .ready: return
            // With no load running, this attempt has ended.
            case .failed, .needsAccount: if !store.isLoading { return }
            case .loading: break
            // A load that hasn't started within a few seconds isn't coming.
            case .idle: if elapsed > 5 { return }
            }
        }
    }

    private func fail(_ failure: LoginPreparationFailure) {
        failedServerName = ServerRegistry.shared.activeServer?.displayName
        self.failure = failure
    }

    /// Tries once more, a second later, after a temporary network failure.
    private func retryTemporaryFailure<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch {
            guard LoginPreparationFailure.isTemporary(error) else { throw error }
            try await Task.sleep(for: .seconds(1))
            return try await operation()
        }
    }

    /// Enters the household member chosen for the new saved profile.
    func choose(_ profile: UserProfile) async {
        guard profileChoices != nil, !isSigningOut else { return }
        chosenProfile = profile
        await prepare()
    }

    /// Cancelling a chosen member's PIN returns to the choice; otherwise it
    /// leaves the account being prepared.
    func cancelPIN() async {
        if chosenProfile != nil, TVSavedAccountStore.shared.pendingProfileChoice != nil {
            chosenProfile = nil
            await prepare()
        } else {
            await signOutToLogin()
        }
    }

    /// Runs the failure page's primary action.
    func performPrimaryAction() async {
        if failure?.primaryActionSignsOut == true {
            await signOutToLogin()
        } else {
            await prepare()
        }
    }

    func finish() {
        guard ready else { return }
        UserDefaults.standard.set(true, forKey: completionKey)
        router?.resetToHome()
        isPresented = false
        isNewSignIn = false
        router = nil
    }

    /// Leaves the account being prepared rather than only hiding this screen.
    /// While the account still needs a profile, the screen underneath starts
    /// preparation again, so an unreachable server would bring the user
    /// straight back here. The overlay stays up until the sign-out has moved
    /// the router to login or server setup.
    func signOutToLogin() async {
        guard isPresented, !isSigningOut, let router else { return }
        isSigningOut = true
        pinProfile = nil
        pinRejection = nil
        profileChoices = nil
        defer { isSigningOut = false }
        let store = TVSavedAccountStore.shared
        // A new saved profile that was never saved has nothing to mark.
        let abandonedChoice = store.abandonProfileChoice()
        // The profile was deleted on another device meanwhile, and the active
        // one is now somebody else's, which mustn't be signed out for it.
        // With nothing signed in, preparing again could only fail.
        if !abandonedChoice, let preparedAccountID, !store.accounts.contains(where: { $0.id == preparedAccountID }) {
            await store.endingCloudSession?.value
            if !AuthService.shared.isLoggedIn {
                if ServerRegistry.shared.hasActiveServer { router.resetToLogin() } else { router.resetToServerSetup() }
            }
            cancel()
            return
        }
        if let account = store.activeAccount, account.serverID == ServerRegistry.shared.activeServerId {
            // Marks the saved account as needing sign-in, so iCloud sync can't
            // restore its session on this or another device.
            await store.signOut(router: router)
            // A failed sign-out leaves this account active. After one that
            // worked, sync can already have made another profile active.
            guard store.activeID != account.id else {
                fail(.unknown)
                return
            }
        } else {
            guard await AuthService.shared.signOut() else {
                fail(.unknown)
                return
            }
            if ServerRegistry.shared.hasActiveServer {
                router.resetToLogin()
            } else {
                router.resetToServerSetup()
            }
            if abandonedChoice {
                Task { await VividCloudAccountSync.shared.synchronize(router: router) }
            }
        }
        cancel()
    }

    func cancel() {
        isPresented = false
        pinProfile = nil
        pinRejection = nil
        profileChoices = nil
        chosenProfile = nil
        isNewSignIn = false
        failure = nil
        failedServerName = nil
        preparedAccountID = nil
        router = nil
    }
}

struct TVLoginPreparationView: View {
    @State private var preparation = TVLoginPreparation.shared
    // An iPhone's shorter screen puts the status line close to the bottom, so
    // the indicator sits lower to keep clear of it.
    #if os(tvOS)
    private let progressBottomInset: CGFloat = 80
    #else
    private let progressBottomInset: CGFloat = 36
    #endif
    var body: some View {
        if let failure = preparation.failure {
            LoginPreparationFailureView(
                failure: failure,
                serverName: preparation.failedServerName,
                isSigningOut: preparation.isSigningOut,
                onPrimary: { Task { await preparation.performPrimaryAction() } },
                onSignOut: { Task { await preparation.signOutToLogin() } }
            )
        } else if preparation.isSigningOut {
            LoginPreparationSigningOutView()
        } else if let profile = preparation.pinProfile {
            PINEntryView(profile: profile, onCancel: { Task { await preparation.cancelPIN() } }) { pin in
                await preparation.submitPIN(pin)
            }
        } else if let profiles = preparation.profileChoices {
            SiloProfileChoiceView(
                profiles: profiles,
                onChoose: { profile in Task { await preparation.choose(profile) } },
                onCancel: { Task { await preparation.signOutToLogin() } }
            )
        } else {
            VividStartupView(isContentReady: preparation.ready,
                             statusText: preparation.showsWelcome ? preparation.status : String(localized: "Loading your Home")) {
                preparation.finish()
            }
            .overlay(alignment: .bottom) {
                if !preparation.ready {
                    ProgressView().padding(.bottom, progressBottomInset)
                        // The Duo's screens are short enough for the dots to
                        // land on the text, so measure from the screen's edge
                        // and centre them under the logo.
                        .onDuo {
                            $0.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                                .ignoresSafeArea()
                        }
                }
            }
        }
    }
}

// MARK: - Failure page

/// Recovery page shown when a signed-in account can't open its profile. It
/// uses the same Aurora language as server setup and sign-in, and keeps a
/// real way out: going back signs out of the account rather than only
/// hiding this page.
private struct LoginPreparationFailureView: View {
    let failure: LoginPreparationFailure
    let serverName: String?
    let isSigningOut: Bool
    let onPrimary: () -> Void
    let onSignOut: () -> Void

    #if os(tvOS)
    @FocusState private var focusedAction: Action?
    private enum Action: Hashable { case primary, signOut }

    var body: some View {
        ZStack {
            Color.clear.ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    VividLogoView(size: 96)
                    Spacer(minLength: 0)
                }

                Spacer(minLength: 48)

                VStack(spacing: 28) {
                    LoginPreparationBadge(symbol: failure.symbol, size: 118, glyph: 50)

                    VStack(spacing: 14) {
                        AuroraEyebrow(text: "Profile setup", centered: true)
                        Text(failure.title)
                            .font(.vividTitle)
                            .foregroundStyle(Color.auroraInk)
                            .multilineTextAlignment(.center)
                        Text(failure.message)
                            .font(.vividBody)
                            .foregroundStyle(Color.auroraInkSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        if let serverName {
                            LoginPreparationServerLabel(name: serverName)
                        }
                    }

                    HStack(spacing: 24) {
                        Button(action: onPrimary) {
                            Label(failure.primaryTitle, systemImage: failure.primarySymbol)
                        }
                        .buttonStyle(AuroraPrimaryButtonStyle(isLoading: isSigningOut && failure.primaryActionSignsOut))
                        .focused($focusedAction, equals: .primary)

                        if !failure.primaryActionSignsOut {
                            Button(isSigningOut ? "Signing out…" : "Back to sign in", action: onSignOut)
                                .buttonStyle(AuroraGhostButtonStyle())
                                .focused($focusedAction, equals: .signOut)
                        }
                    }
                    .disabled(isSigningOut)
                    .focusSection()
                }
                .padding(56)
                .frame(width: 820)
                .auroraGlass(cornerRadius: 30, emphasized: true)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 96)
            .padding(.top, 64)
            .padding(.bottom, 64)
        }
        .ignoresSafeArea()
        .defaultFocus($focusedAction, .primary, priority: .userInitiated)
        .animation(.easeInOut(duration: 0.2), value: failure)
    }
    #else
    var body: some View {
        AuroraScreen(variant: .profile, scrim: .soft) {
            VividMarkView(width: 112)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 24)

            AuroraEyebrow(text: "Profile setup", centered: true)
                .padding(.bottom, 16)

            LoginPreparationBadge(symbol: failure.symbol, size: 78, glyph: 32)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 18)

            VStack(spacing: 12) {
                Text(failure.title)
                    .font(.vividTitle)
                    .foregroundStyle(Color.auroraInk)
                    .multilineTextAlignment(.center)
                Text(failure.message)
                    .font(.vividBody)
                    .foregroundStyle(Color.auroraInkSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if let serverName {
                    LoginPreparationServerLabel(name: serverName)
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 22)

            VStack(spacing: 16) {
                Button(action: onPrimary) {
                    Label(failure.primaryTitle, systemImage: failure.primarySymbol)
                }
                .buttonStyle(AuroraPrimaryButtonStyle(isLoading: isSigningOut && failure.primaryActionSignsOut))

                if !failure.primaryActionSignsOut {
                    Button(isSigningOut ? "Signing out…" : "Back to sign in", action: onSignOut)
                        .buttonStyle(AuroraGhostButtonStyle())
                        .frame(maxWidth: .infinity)
                }
            }
            .disabled(isSigningOut)
            .padding(22)
            .auroraGlass(cornerRadius: 24, emphasized: true)
        }
        .animation(.easeInOut(duration: 0.2), value: failure)
    }
    #endif
}

private struct LoginPreparationBadge: View {
    let symbol: String
    let size: CGFloat
    let glyph: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(Color.auroraAccent.opacity(0.14))
            Circle().stroke(Color.auroraAccent.opacity(0.34), lineWidth: 1)
            Image(systemName: symbol)
                .font(.system(size: glyph, weight: .regular))
                .foregroundStyle(Color.auroraAccent)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct LoginPreparationServerLabel: View {
    let name: String

    var body: some View {
        Label(name, systemImage: "server.rack")
            .font(.vividCaption)
            .foregroundStyle(Color.auroraInkTertiary)
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityLabel("Server: \(name)")
    }
}

/// Shown while leaving an account from the PIN prompt, where there is no
/// failure page to carry the progress.
private struct LoginPreparationSigningOutView: View {
    var body: some View {
        VStack(spacing: 24) {
            VividLogoView(size: logoSize)
            ProgressView()
            Text("Signing out…")
                .font(.vividBody)
                .foregroundStyle(Color.auroraInkSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The theme backdrop, as on the loading logo and the pages around it.
        .background(VividAppBackdrop())
        .preferredColorScheme(.dark)
    }

    #if os(tvOS)
    private let logoSize: CGFloat = 96
    #else
    private let logoSize: CGFloat = 72
    #endif
}

#endif
