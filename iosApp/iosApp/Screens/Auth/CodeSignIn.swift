import Foundation

/// Sign-in with a code approved somewhere else, for accounts without a
/// password: Jellyfin Quick Connect (approved from a signed-in Jellyfin app),
/// Emby Connect (a PIN entered at emby.media/pin) or Silo's device sign-in
/// (approved in the server's web app, reached by QR code on Apple TV and in
/// the browser sheet on iPhone and iPad). Shows the code, waits for approval,
/// then hands the new session to the sign-in form that started it. Password
/// sign-in stays available alongside.
@Observable @MainActor
final class CodeSignIn {
    enum Service: Equatable {
        case jellyfinQuickConnect, embyConnect, siloDeviceSignIn

        /// The choice offered for a provider, if any.
        init?(_ provider: MediaServerProvider) {
            switch provider {
            case .jellyfin: self = .jellyfinQuickConnect
            case .emby: self = .embyConnect
            case .silo: self = .siloDeviceSignIn
            }
        }

        /// Quick Connect and Emby Connect are product names, kept in English.
        /// Silo's device sign-in is a description, so it is translated.
        var title: String {
            switch self {
            case .jellyfinQuickConnect: "Quick Connect"
            case .embyConnect: "Emby Connect"
            case .siloDeviceSignIn: String(localized: "Device Sign-In")
            }
        }

        /// The code screen's heading. Silo's is approved through the
        /// server's own sign-in, whatever provider it uses, so it names Silo
        /// rather than repeating "Sign-In".
        var signInTitle: String {
            switch self {
            case .jellyfinQuickConnect, .embyConnect: String(localized: "Sign in with \(title)")
            case .siloDeviceSignIn: String(localized: "Sign in with Silo")
            }
        }

        // Whole phrases rather than "code"/"PIN" inserted into one sentence:
        // articles and adjectives agree with the noun in other languages.
        var getNewLabel: String {
            switch self {
            case .jellyfinQuickConnect, .siloDeviceSignIn: String(localized: "Get a new code")
            case .embyConnect: String(localized: "Get a new PIN")
            }
        }

        var getNewTitle: String {
            switch self {
            case .jellyfinQuickConnect, .siloDeviceSignIn: String(localized: "Get a New Code")
            case .embyConnect: String(localized: "Get a New PIN")
            }
        }

        var replaceBelowText: String {
            switch self {
            case .jellyfinQuickConnect, .siloDeviceSignIn: String(localized: "Replace the code below with a new one.")
            case .embyConnect: String(localized: "Replace the PIN below with a new one.")
            }
        }

        /// What the screen calls the code, as a title or label: "Code" or "PIN".
        var codeTitle: String {
            switch self {
            case .jellyfinQuickConnect, .siloDeviceSignIn: String(localized: "Code", comment: "A sign-in code, as a title or label")
            case .embyConnect: String(localized: "PIN", comment: "An Emby Connect sign-in PIN")
            }
        }

        /// VoiceOver reads the code digit by digit after the service's name.
        func codeAccessibilityLabel(_ code: String) -> String {
            let digits = code.map(String.init).joined(separator: " ")
            switch self {
            case .jellyfinQuickConnect: return String(localized: "Quick Connect code \(digits)")
            case .embyConnect: return String(localized: "Emby Connect PIN \(digits)")
            case .siloDeviceSignIn:
                // Silo groups its eight digits with a dash, which isn't read.
                let digits = code.filter(\.isNumber).map(String.init).joined(separator: " ")
                return String(localized: "Device Sign-In code \(digits)")
            }
        }

        /// How the choice works, for the Apple TV profile editor's row.
        var summary: String {
            switch self {
            case .jellyfinQuickConnect: String(localized: "Approve this Apple TV from Jellyfin on a signed-in device, without a password.")
            case .embyConnect: String(localized: "Sign in with a PIN entered at emby.media/pin, without a password.")
            case .siloDeviceSignIn: String(localized: "Scan a QR code with your phone and approve this Apple TV in Silo, without a password.")
            }
        }

        /// What to do with the code. Silo's names the server's own approval
        /// page, so it is written once that address has arrived (see
        /// ``CodeSignIn/instructions``). Until then, and after a failure, no
        /// QR code or page is on screen, so it only says how the sign-in works.
        var instructions: String {
            switch self {
            case .jellyfinQuickConnect:
                return String(localized: "On a device that’s signed in to Jellyfin, go to Settings > Quick Connect and enter this code.")
            case .embyConnect:
                return String(localized: "On your phone or computer, go to emby.media/pin and enter this PIN with your Emby Connect email and password.")
            case .siloDeviceSignIn:
                #if os(tvOS)
                return String(localized: "Scan a QR code with your phone and approve this Apple TV in Silo, without a password.")
                #else
                return String(localized: "Sign in to Silo and approve this device, without a password.")
                #endif
            }
        }
    }

    enum Phase: Equatable {
        case idle
        case starting
        case waiting(code: String)
        case signingIn
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var service: Service = .jellyfinQuickConnect
    private var task: Task<Void, Never>?
    /// Where a Silo code is approved, kept from the start reply.
    private var siloApproval: SiloDeviceSignIn.Approval?

    var isActive: Bool { phase != .idle }

    /// Once the code is approved, the sign-in finishes like a password
    /// sign-in in progress, so the code screen can't be cancelled.
    var canCancel: Bool { phase != .signingIn }

    var code: String? {
        if case .waiting(let code) = phase { return code }
        return nil
    }

    /// The approval page of the Silo code on screen, for the QR code and the
    /// browser sheet. Nil for the other services, and once the code is
    /// approved, replaced, cancelled or failed.
    var approval: SiloDeviceSignIn.Approval? {
        if service == .siloDeviceSignIn, case .waiting = phase { return siloApproval }
        return nil
    }

    /// What to do with the code on screen.
    var instructions: String {
        guard service == .siloDeviceSignIn, let address = approval?.address else { return service.instructions }
        #if os(tvOS)
        return String(localized: "Scan the QR code with your phone, or go to \(address) on another device and enter this code. Then sign in to Silo and approve this Apple TV.")
        #else
        return String(localized: "Sign in to Silo in the page that opens, then approve this device. Or, on another device, go to \(address) and enter this code.")
        #endif
    }

    var failure: String? {
        if case .failed(let message) = phase { return message }
        return nil
    }

    var status: String? {
        switch phase {
        case .starting: service == .embyConnect ? String(localized: "Getting a PIN…") : String(localized: "Getting a code…")
        case .waiting: String(localized: "Waiting for approval…")
        case .signingIn: String(localized: "Signing in…")
        case .idle, .failed: nil
        }
    }

    /// Whether the active server offers this choice on the first-run form.
    /// Jellyfin reports whether Quick Connect is turned on; any Emby server
    /// can be linked to Emby Connect; Silo's capability document says whether
    /// device sign-in is set up. Errors count as no, so the password form
    /// never waits on this check.
    static func isAvailable(_ service: Service, serverURL: String) async -> Bool {
        switch service {
        case .jellyfinQuickConnect:
            return (try? await JellyfinConnection.signIn(serverURL: serverURL).quickConnectEnabled()) ?? false
        case .embyConnect:
            return true
        case .siloDeviceSignIn:
            return (try? await SiloDeviceSignIn.Transport.server(serverURL).capability())?.isAvailable ?? false
        }
    }

    /// Starts a Jellyfin Quick Connect code, replacing any earlier one.
    /// `complete` saves the approved session and returns a message to show
    /// when that fails.
    func startQuickConnect(serverURL: String, connection: JellyfinConnection? = nil,
                           complete: @escaping @MainActor (JellyfinLogin) async -> String?) {
        run(.jellyfinQuickConnect, complete: complete) { [weak self] in
            let connection = connection ?? JellyfinConnection.signIn(serverURL: serverURL)
            guard try await connection.quickConnectEnabled() else { throw JellyfinError.quickConnectDisabled }
            let request = try await connection.initiateQuickConnect()
            // A cancelled or replaced flow must not show its code.
            try Task.checkCancellation()
            self?.phase = .waiting(code: request.code)
            try await Self.poll(expired: JellyfinError.quickConnectExpired) {
                try await connection.quickConnectApproved(secret: request.secret)
            }
            try Task.checkCancellation()
            self?.phase = .signingIn
            return try await Self.retryingTemporaryFailures {
                try await connection.authenticate(quickConnectSecret: request.secret)
            }
        }
    }

    /// Starts an Emby Connect PIN, replacing any earlier one.
    func startEmbyConnect(serverURL: String, complete: @escaping @MainActor (EmbyLogin) async -> String?) {
        run(.embyConnect, complete: complete) { [weak self] in
            let pin = try await EmbyConnectService.createPIN()
            try Task.checkCancellation()
            self?.phase = .waiting(code: pin.pin)
            try await Self.poll(expired: EmbyError.connectPINExpired) {
                try await EmbyConnectService.isConfirmed(pin)
            }
            try Task.checkCancellation()
            self?.phase = .signingIn
            let account = try await Self.retryingTemporaryFailures { try await EmbyConnectService.authenticate(pin) }
            return try await Self.retryingTemporaryFailures {
                try await EmbyConnection.login(serverURL: serverURL, connect: account)
            }
        }
    }

    /// Starts a Silo device sign-in, replacing any earlier code. The session
    /// arrives on the one poll that reports approval and can't be asked for
    /// again, so it is either kept by `complete` or signed out: when nobody
    /// is waiting any more, and when `complete` couldn't keep it.
    /// `signOut` ends such a session by its access token.
    func startSiloDeviceSignIn(serverURL: String, transport: SiloDeviceSignIn.Transport? = nil,
                               signOut: (@Sendable (String) async -> Void)? = nil,
                               sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                               complete: @escaping @MainActor (LoginResponse) async -> SiloDeviceSignIn.Completion) {
        let transport = transport ?? .server(serverURL)
        let signOut = signOut ?? { accessToken in
            await SiloDeviceSignIn.signOutAbandoned {
                await HTTPClient.shared.logoutSession(serverURL: serverURL, accessToken: accessToken)
            }
        }
        let save: @MainActor (LoginResponse) async -> String? = { login in
            switch await complete(login) {
            case .signedIn:
                return nil
            case .failed(let message, let sessionKept):
                if !sessionKept { await signOut(login.accessToken) }
                return message
            }
        }
        run(.siloDeviceSignIn, complete: save, abandon: { await signOut($0.accessToken) }) { [weak self] in
            let device = AppleDeviceIdentity.current
            let request = try await SiloDeviceSignIn.begin(transport, device: (device.name, device.platform))
            do {
                // A cancelled or replaced flow must not show its code.
                try Task.checkCancellation()
                guard let approval = SiloDeviceSignIn.Approval(request.start) else { throw SiloDeviceSignInError.invalidReply }
                self?.siloApproval = approval
                self?.phase = .waiting(code: request.start.userCode)
                let login = try await SiloDeviceSignIn.waitForApproval(request, transport: transport, sleep: sleep)
                if Task.isCancelled {
                    Task { await signOut(login.accessToken) }
                    throw CancellationError()
                }
                self?.phase = .signingIn
                return login
            } catch {
                // A cancelled or replaced code is withdrawn, so it can't be
                // approved after it has left the screen.
                if Task.isCancelled {
                    Task { await transport.cancel(request.start.deviceCode) }
                }
                throw error
            }
        }
    }

    /// Stops waiting and returns to the password form.
    func cancel() {
        task?.cancel()
        task = nil
        siloApproval = nil
        phase = .idle
    }

    /// Every start goes through here. An approved code that is still signing
    /// in is never replaced, whichever button asked. `abandon` gets a session
    /// that arrived for a flow already cancelled, when it can't simply be
    /// dropped.
    private func run<Login: Sendable>(_ service: Service, complete: @escaping @MainActor (Login) async -> String?,
                                      abandon: (@Sendable (Login) async -> Void)? = nil,
                                      flow: @escaping @MainActor () async throws -> Login) {
        guard canCancel else { return }
        task?.cancel()
        self.service = service
        siloApproval = nil
        phase = .starting
        task = Task { [weak self] in
            do {
                let login = try await flow()
                if Task.isCancelled {
                    if let abandon { Task { await abandon(login) } }
                    return
                }
                // The form disappears while Home is prepared, which cancels
                // this flow. Finishing the sign-in must outlive it, as a
                // password sign-in does.
                let message = await Task { await complete(login) }.value
                guard !Task.isCancelled else { return }
                self?.phase = message.map { .failed($0) } ?? .idle
            } catch {
                guard !Task.isCancelled else { return }
                self?.phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Checks every five seconds, as Jellyfin's and Emby's own apps do. A
    /// temporary failure keeps waiting; the code itself expires after ten
    /// minutes.
    private static func poll(expired: Error, approved: () async throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10 * 60)
        while Date() < deadline {
            try await Task.sleep(for: .seconds(5))
            do {
                if try await approved() { return }
            } catch let error where isTemporary(error) {
                try Task.checkCancellation()
            }
        }
        throw expired
    }

    /// The approved code stays valid briefly, so a temporary failure after
    /// approval is tried twice more before giving up.
    private static func retryingTemporaryFailures<T>(_ operation: () async throws -> T) async throws -> T {
        var attempt = 1
        while true {
            do {
                return try await operation()
            } catch let error where attempt < 3 && isTemporary(error) {
                attempt += 1
                try await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// No connection, a timeout, rate limiting or a server error, rather than
    /// an answer about the code.
    nonisolated static func isTemporary(_ error: Error) -> Bool {
        if let error = error as? URLError { return error.code != .cancelled }
        if case HTTPError.http(let status, _) = error { return status == 408 || status == 429 || status >= 500 }
        if case EmbyError.connectUnavailable = error { return true }
        return false
    }
}
