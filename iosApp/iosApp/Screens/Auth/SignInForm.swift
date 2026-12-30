import Foundation

/// The sign-in form on iPhone, iPad and Apple TV: a password, or a code
/// approved somewhere else (Quick Connect, Emby Connect or Silo's device
/// sign-in).
@MainActor @Observable
final class SignInForm {
    var username = ""
    var password = ""
    private(set) var isBusy = false
    var message: String?
    #if os(iOS)
    /// Set while the Add Server sign-in page is off screen, so a credential
    /// check that finishes then is dropped.
    var hasLeftPage = false
    #endif
    /// The network sign-in the page is waiting on. Nil once its session is
    /// being saved, and once the page is left.
    private var networkAttempt: UUID?

    /// Something has been typed, or a sign-in is running.
    var isInUse: Bool { isBusy || !username.isEmpty || !password.isEmpty }

    private func credentialsProblem(for provider: MediaServerProvider) -> String? {
        if username.trimmingCharacters(in: .whitespaces).isEmpty {
            return String(localized: "Please enter your username.")
        }
        if provider == .silo, password.isEmpty {
            return String(localized: "Please enter your password.")
        }
        return nil
    }

    /// First run: signs in to the active server, then prepares Home.
    func signIn(router: AppRouter) {
        guard !isBusy else { return }
        let provider = MediaServerProvider.active
        if let problem = credentialsProblem(for: provider) {
            message = problem
            return
        }
        isBusy = true
        message = nil
        let username = username, password = password
        Task {
            do {
                if provider == .silo {
                    try await AuthService.shared.login(username: username, password: password, defersSiloSignInRecord: true)
                    self.password = ""
                    #if os(iOS) || os(tvOS)
                    TVSavedAccountStore.shared.beginProfileChoice()
                    #endif
                } else {
                    try await AuthService.shared.login(username: username, password: password)
                    self.password = ""
                }
                await prepareHome(router: router)
            } catch {
                message = Self.failureMessage(for: error)
            }
            isBusy = false
        }
    }

    /// What a failed password sign-in says, in words rather than the
    /// transport's own. No session exists yet, so a refused password never
    /// reads as one that ended. A server's own reason stays where it sends
    /// one, such as a disabled Silo account or Emby's allowed hours.
    static func failureMessage(for error: Error) -> String {
        let refused = String(localized: "Couldn’t sign in. Check the server address, username and password, then try again.")
        switch error {
        case EmbyError.signInRequired, JellyfinError.signInRequired:
            return refused
        case HTTPError.http(let status, _):
            if status == 401 { return refused }
            // Silo's 500 only says that something unexpected happened.
            if status != 500, let reason = (error as? HTTPError)?.serverMessage { return reason }
            let state = ErrorState(error)
            // A 403 or 404 describes a page there, not a sign-in.
            return state.isTransient ? state.message : refused
        case is DecodingError, is CocoaError:
            // A reply that couldn't be read, such as a proxy's web page.
            return ErrorState(HTTPError.invalidResponse).message
        case is URLError, is LocalizedError:
            return ErrorState(error).message
        default:
            return refused
        }
    }

    /// Starts a code sign-in. First run uses the active server; Add Server
    /// uses the server that was found.
    func startCodeSignIn(_ service: CodeSignIn.Service, with flow: CodeSignIn, adding server: ServerProbe?, router: AppRouter) {
        message = nil
        #if os(iOS)
        if let server {
            startAddingWithCode(service, with: flow, server: server, router: router)
            return
        }
        #endif
        // The address in use, which the session is checked against before
        // it's installed.
        let serverURL = ServerRegistry.shared.activeServerRoute
        switch service {
        case .jellyfinQuickConnect:
            flow.startQuickConnect(serverURL: serverURL) { login in
                do {
                    try await AuthService.shared.installQuickConnectSession(login, approvedAt: serverURL)
                } catch {
                    return error.localizedDescription
                }
                self.password = ""
                await self.prepareHome(router: router)
                return nil
            }
        case .embyConnect:
            flow.startEmbyConnect(serverURL: serverURL) { login in
                do {
                    try await AuthService.shared.installEmbyConnectSession(login, approvedAt: serverURL)
                } catch {
                    return error.localizedDescription
                }
                self.password = ""
                await self.prepareHome(router: router)
                return nil
            }
        case .siloDeviceSignIn:
            flow.startSiloDeviceSignIn(serverURL: serverURL) { login in
                await self.finishSiloSignIn(login, serverURL: serverURL, router: router)
            }
        }
    }

    /// Saves a first-run Silo session that came without a password. Continues
    /// as a Silo password sign-in does: the saved profile is made once the
    /// viewing profile is chosen.
    private func finishSiloSignIn(_ login: LoginResponse, serverURL: String, router: AppRouter) async -> SiloDeviceSignIn.Completion {
        do {
            try await AuthService.shared.installSiloDeviceSession(login, approvedAt: serverURL, defersSiloSignInRecord: true)
        } catch {
            // Every failure here comes before the tokens are saved.
            return .failed(message: error.localizedDescription, sessionKept: false)
        }
        password = ""
        #if os(iOS) || os(tvOS)
        TVSavedAccountStore.shared.beginProfileChoice()
        #endif
        await prepareHome(router: router)
        return .signedIn
    }

    // MARK: Network sign-in

    /// Signs in as the owner of this device on the server's network. First
    /// run uses the active server; Add Server uses the server that was found.
    func signIn(with network: SiloNetworkSignIn, adding server: ServerProbe?, router: AppRouter) {
        #if os(iOS)
        if let server {
            let store = TVSavedAccountStore.shared
            guard store.canAddAccount else {
                message = String(localized: "You can save up to eight profiles. Delete a saved profile to add another.")
                return
            }
            startNetworkSignIn(network, serverURL: server.url) { login in
                let fallback = String(localized: "Couldn’t finish signing in with \(network.provider). Please try again.")
                let added = await store.authenticate(
                    id: nil, serverURL: server.url, username: login.user.username, password: "", router: router,
                    provider: .silo, siloDeviceSignIn: login, serverName: server.fetchedName, failureMessage: fallback
                )
                return added ? .signedIn : .failed(message: store.error ?? fallback, sessionKept: store.keeps(login))
            }
            return
        }
        #endif
        let serverURL = ServerRegistry.shared.activeServerRoute
        startNetworkSignIn(network, serverURL: serverURL) { login in
            await self.finishSiloSignIn(login, serverURL: serverURL, router: router)
        }
    }

    /// Asks for the session, then has `complete` save it. A session that
    /// arrives after the page was left, or that couldn't be kept, is signed
    /// out, so it doesn't stay live on the server. `request` and `signOut`
    /// are the server's unless a test replaces them.
    func startNetworkSignIn(_ network: SiloNetworkSignIn, serverURL: String,
                            request: (@MainActor () async throws -> LoginResponse)? = nil,
                            signOut: (@MainActor (LoginResponse) async -> Void)? = nil,
                            complete: @escaping @MainActor (LoginResponse) async -> SiloDeviceSignIn.Completion) {
        guard !isBusy else { return }
        let request = request ?? { try await network.signIn(serverURL: serverURL) }
        let signOut = signOut ?? { login in
            await SiloDeviceSignIn.signOutAbandoned {
                await HTTPClient.shared.logoutSession(serverURL: serverURL, accessToken: login.accessToken)
            }
        }
        let attempt = UUID()
        networkAttempt = attempt
        isBusy = true
        message = nil
        // Never cancelled: a reply nobody waits for still has to be signed out.
        Task {
            let login: LoginResponse
            do {
                login = try await request()
            } catch {
                guard networkAttempt == attempt else { return }
                networkAttempt = nil
                message = network.message(for: error)
                isBusy = false
                return
            }
            guard networkAttempt == attempt else {
                await signOut(login)
                return
            }
            // Saving replaces the server's stored login, so a session that
            // couldn't be renewed later is refused first, as Device Sign-In does.
            guard !login.accessToken.isEmpty, !login.refreshToken.isEmpty else {
                networkAttempt = nil
                message = SiloDeviceSignInError.invalidReply.localizedDescription
                isBusy = false
                if !login.accessToken.isEmpty { await signOut(login) }
                return
            }
            // The page disappears while Home is prepared, which no longer
            // stops anything from here.
            networkAttempt = nil
            if case .failed(let text, let sessionKept) = await complete(login) {
                if !sessionKept { await signOut(login) }
                message = text
            }
            isBusy = false
        }
    }

    /// The page was left: a network sign-in still waiting for its reply is
    /// given up. One that is already being saved carries on.
    func leaveNetworkSignIn() {
        guard networkAttempt != nil else { return }
        networkAttempt = nil
        isBusy = false
    }

    /// Hands a first-run sign-in over to profile entry and Home preparation.
    private func prepareHome(router: AppRouter) async {
        #if os(iOS) || os(tvOS)
        await TVLoginPreparation.shared.begin(router: router, newSignIn: true)
        #endif
    }

    #if os(iOS)
    /// Add Server: checks the password with the found server first, and only
    /// then saves it as a new profile and switches to it.
    func signIn(adding server: ServerProbe, router: AppRouter) {
        guard !isBusy else { return }
        if let problem = credentialsProblem(for: server.provider) {
            message = problem
            return
        }
        let store = TVSavedAccountStore.shared
        guard store.canAddAccount else {
            message = String(localized: "You can save up to eight profiles. Delete a saved profile to add another.")
            return
        }
        isBusy = true
        message = nil
        let username = username, password = password
        Task {
            do {
                let verified = try await VerifiedServerLogin.signIn(
                    serverURL: server.url, provider: server.provider, username: username, password: password
                )
                if !hasLeftPage {
                    let added = await store.authenticate(
                        id: nil, serverURL: server.url, username: username, password: password, router: router,
                        provider: server.provider, verified: verified, serverName: server.fetchedName
                    )
                    if added { self.password = "" } else { message = store.error }
                }
            } catch {
                if !hasLeftPage { message = Self.failureMessage(for: error) }
            }
            isBusy = false
        }
    }

    private func startAddingWithCode(_ service: CodeSignIn.Service, with flow: CodeSignIn, server: ServerProbe, router: AppRouter) {
        let fallback = String(localized: "Couldn’t finish signing in with \(service.title). Please try again.")
        let store = TVSavedAccountStore.shared
        switch service {
        case .jellyfinQuickConnect:
            flow.startQuickConnect(serverURL: server.url) { login in
                let added = await store.authenticate(
                    id: nil, serverURL: server.url, username: login.username, password: "", router: router,
                    provider: .jellyfin, quickConnect: login, serverName: server.fetchedName
                )
                return added ? nil : store.error ?? fallback
            }
        case .embyConnect:
            flow.startEmbyConnect(serverURL: server.url) { login in
                let added = await store.authenticate(
                    id: nil, serverURL: server.url, username: login.username, password: "", router: router,
                    provider: .emby, embyConnect: login, serverName: server.fetchedName
                )
                return added ? nil : store.error ?? fallback
            }
        case .siloDeviceSignIn:
            flow.startSiloDeviceSignIn(serverURL: server.url) { login in
                let added = await store.authenticate(
                    id: nil, serverURL: server.url, username: login.user.username, password: "", router: router,
                    provider: .silo, siloDeviceSignIn: login, serverName: server.fetchedName
                )
                return added ? .signedIn : .failed(message: store.error ?? fallback, sessionKept: store.keeps(login))
            }
        }
    }
    #endif

    /// The host shown above the form: the address's host, or the address
    /// without its scheme when it doesn't parse.
    static func hostLabel(for address: String) -> String? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let host = URL(string: text)?.host, !host.isEmpty { return host }
        return text.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
    }

    /// The host and port of an address, lowercased, so a password check's
    /// answer is kept while only the path or scheme is edited but not for
    /// another server on the same host. Nil when there's no host.
    static func serverKey(for address: String) -> String? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = text.contains("://") ? text : "https://" + text
        guard let components = URLComponents(string: full), let host = components.host?.lowercased(),
              !host.isEmpty else { return nil }
        return components.port.map { "\(host):\($0)" } ?? host
    }

    /// What a sign-in page offers for a server: a code sign-in when the
    /// server has one, and the password form unless the server says it
    /// takes no passwords. Only Silo says that, and the form is hidden only
    /// when Device Sign-In is there to use instead.
    struct Offer: Equatable {
        var codeService: CodeSignIn.Service?
        var passwordSignIn = true
        /// Set only while this device reaches a Silo server through a
        /// network that knows its owner.
        var networkSignIn: SiloNetworkSignIn?

        /// `passwordLogin` is the server's answer, or nil when it gave none.
        init(codeService: CodeSignIn.Service? = nil, passwordLogin: Bool? = nil, networkSignIn: SiloNetworkSignIn? = nil) {
            self.codeService = codeService
            self.networkSignIn = networkSignIn
            passwordSignIn = !(codeService == .siloDeviceSignIn && passwordLogin == false)
        }
    }

    /// The offer for `provider` at `serverURL`. Both checks run together, and
    /// a failed check leaves the password form in place. The sign-in pages
    /// pass `includesNetworkSignIn`; without it, a server with no code
    /// sign-in is answered at once, not after a slow provider list.
    /// `hasCode` and `providers` ask the server unless a test replaces them.
    static func offer(
        for provider: MediaServerProvider, serverURL: String, includesNetworkSignIn: Bool = false,
        hasCode: @Sendable (CodeSignIn.Service, String) async -> Bool = { await CodeSignIn.isAvailable($0, serverURL: $1) },
        providers: @escaping @Sendable (String) async -> SiloAuthProviderDiscovery? = { await SiloDeviceSignIn.providers(serverURL: $0) }
    ) async -> Offer {
        guard let service = CodeSignIn.Service(provider) else { return Offer() }
        async let listed = service == .siloDeviceSignIn ? providers(serverURL) : nil
        let hasCode = await hasCode(service, serverURL)
        guard hasCode || includesNetworkSignIn else { return Offer() }
        let discovery = await listed
        return Offer(codeService: hasCode ? service : nil, passwordLogin: discovery?.passwordLogin,
                     networkSignIn: includesNetworkSignIn ? discovery?.networkSignIn : nil)
    }
}
