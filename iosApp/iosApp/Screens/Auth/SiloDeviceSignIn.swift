import Foundation

/// Why a Silo device sign-in ended without a session.
enum SiloDeviceSignInError: LocalizedError, Equatable {
    case notAvailable
    case denied
    case expired
    case used
    case withdrawn
    /// The code was approved, but the one reply with the session never
    /// arrived.
    case replyLost
    case invalidReply

    var errorDescription: String? {
        switch self {
        case .notAvailable: String(localized: "Device Sign-In isn’t set up on this Silo server.")
        case .denied: String(localized: "Sign-in wasn’t approved.")
        case .expired: String(localized: "This code has expired.")
        case .used: String(localized: "This code has already been used.")
        case .withdrawn: String(localized: "This code was cancelled.")
        case .replyLost: String(localized: "This code was approved, but the connection dropped before Vivid could sign in. Get a new code and approve it again.")
        case .invalidReply: String(localized: "The server’s reply couldn’t be used to sign in. Please try again.")
        }
    }
}

/// Silo's device sign-in, for accounts without a password (OIDC, passkeys):
/// the device starts a request and shows its code, someone signed in to the
/// server's web app approves it, and the device collects a session by
/// polling. Everything here is free of UI and takes its network calls as
/// closures.
enum SiloDeviceSignIn {
    /// The four calls the flow makes.
    struct Transport: Sendable {
        var capability: @Sendable () async throws -> DeviceLoginCapability
        var start: @Sendable (DeviceLoginStartRequest) async throws -> DeviceLoginStartResponse
        var poll: @Sendable (DeviceLoginPollRequest) async throws -> DeviceLoginPollResponse
        /// Best effort: withdraws a code nobody is waiting on any more.
        var cancel: @Sendable (_ deviceCode: String) async -> Void

        /// The calls for the server at `serverURL`, which needn't be the
        /// active one. The paths are v1; `SiloAPICompatibility` maps them and
        /// the replies for a v2 server.
        static func server(_ serverURL: String) -> Transport {
            let client = HTTPClient.shared
            return Transport(
                capability: {
                    try await client.getUnauthenticated(serverURL: serverURL, path: "/api/v1/auth/device/capability",
                                                        quietStatuses: [404])
                },
                start: { try await client.postUnauthenticated(serverURL: serverURL, path: "/api/v1/auth/device/start", body: $0) },
                poll: { try await client.postUnauthenticated(serverURL: serverURL, path: "/api/v1/auth/device/poll", body: $0) },
                cancel: { deviceCode in
                    let _: DeviceLoginCancelResponse? = try? await client.postUnauthenticated(
                        serverURL: serverURL, path: "/api/v1/auth/device/cancel",
                        body: DeviceLoginCancelRequest(deviceCode: deviceCode)
                    )
                }
            )
        }
    }

    /// Whether the server at `serverURL` takes a password. It's false only
    /// when the server says so, and nil when it doesn't say (a v1 server) or
    /// can't be asked, so the password form stays.
    static func passwordLogin(serverURL: String) async -> Bool? {
        let discovery: SiloAuthProviderDiscovery? = try? await HTTPClient.shared.getUnauthenticated(
            serverURL: serverURL, path: "/api/v1/auth/providers", quietStatuses: [404]
        )
        return discovery?.passwordLogin
    }

    /// How saving an approved session went. One that wasn't kept is signed
    /// out again, so a failed save doesn't leave it live on the server.
    enum Completion: Equatable {
        case signedIn
        case failed(message: String, sessionKept: Bool)
    }

    /// A started request and the secret its polls carry, if it has one.
    struct Request: Equatable {
        let start: DeviceLoginStartResponse
        let binding: DeviceLoginBinding?
    }

    /// Where the approver goes: the page for the QR code and the browser, and
    /// the plain address for typing the code in on another device.
    struct Approval: Equatable {
        let page: URL
        let address: String

        /// Nil unless both links are web addresses. Nothing else can go in
        /// the QR code or be opened in the browser sheet.
        init?(_ start: DeviceLoginStartResponse) {
            guard let page = Self.webURL(start.verificationUriComplete),
                  let entry = Self.webURL(start.verificationUri), let host = entry.host else { return nil }
            self.page = page
            let port = entry.port.map { ":\($0)" } ?? ""
            address = host + port + (entry.path == "/" ? "" : entry.path)
        }

        private static func webURL(_ text: String) -> URL? {
            guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host?.isEmpty == false else { return nil }
            return url
        }
    }

    enum PollOutcome: Equatable {
        /// Still waiting. `expiresAt` is the request's current expiry, which
        /// the server moves later while someone has the approval page open.
        case pending(pollAfter: Int?, expiresAt: Date?)
        case approved(LoginResponse)

        static func == (lhs: PollOutcome, rhs: PollOutcome) -> Bool {
            switch (lhs, rhs) {
            case (.pending(let a, let b), .pending(let c, let d)): a == c && b == d
            case (.approved(let a), .approved(let b)):
                a.accessToken == b.accessToken && a.refreshToken == b.refreshToken && a.user.id == b.user.id
            default: false
            }
        }
    }

    /// Checks the server offers device sign-in, then starts a request, bound
    /// to a new secret when the server supports that.
    static func begin(_ transport: Transport, device: (name: String, platform: String)) async throws -> Request {
        let capability: DeviceLoginCapability
        do {
            capability = try await transport.capability()
        } catch let error where !isTemporary(error) && !(error is CancellationError) {
            // No such route, or an answer that isn't Silo's: an older server,
            // or an address that isn't a Silo server.
            throw SiloDeviceSignInError.notAvailable
        }
        guard capability.isAvailable else { throw SiloDeviceSignInError.notAvailable }
        let binding = capability.sessionBinding == true ? DeviceLoginBinding() : nil
        let start = try await transport.start(DeviceLoginStartRequest(
            deviceName: String(device.name.prefix(128)), devicePlatform: String(device.platform.prefix(64)),
            binding: binding?.binding
        ))
        return Request(start: start, binding: binding)
    }

    /// What one poll reply means. The tokens come once, on `approved`, so an
    /// approved reply without a full session can't be asked for again.
    static func outcome(of reply: DeviceLoginPollResponse) throws -> PollOutcome {
        switch DeviceLoginStatus(raw: reply.status) {
        case .pending:
            return .pending(pollAfter: reply.pollAfter, expiresAt: reply.expiresAt)
        case .approved:
            guard let login = login(from: reply) else { throw SiloDeviceSignInError.invalidReply }
            return .approved(login)
        case .denied: throw SiloDeviceSignInError.denied
        case .expired: throw SiloDeviceSignInError.expired
        case .consumed: throw SiloDeviceSignInError.used
        case .canceled: throw SiloDeviceSignInError.withdrawn
        case .unknown: throw SiloDeviceSignInError.invalidReply
        }
    }

    /// The approved reply as the session a password sign-in returns, so both
    /// are saved the same way.
    static func login(from reply: DeviceLoginPollResponse) -> LoginResponse? {
        guard let accessToken = reply.accessToken, !accessToken.isEmpty,
              let refreshToken = reply.refreshToken, !refreshToken.isEmpty,
              let user = reply.user else { return nil }
        return LoginResponse(accessToken: accessToken, refreshToken: refreshToken, expiresIn: reply.expiresIn ?? 0, user: user)
    }

    /// Polls until the request is approved. It waits as long as the server
    /// asks between polls, and until the request's expiry, which follows the
    /// latest one a pending reply gives. A temporary failure keeps waiting,
    /// more slowly after rate limiting.
    static func waitForApproval(
        _ request: Request,
        transport: Transport,
        now: () -> Date = Date.init,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> LoginResponse {
        let start = request.start
        // The expiry is the server's time. Measuring it against the server's
        // own clock at the start keeps a wrong device clock out of it.
        let serverAhead = start.expiresAt.addingTimeInterval(-TimeInterval(start.expiresIn)).timeIntervalSince(now())
        var deadline = start.expiresAt.addingTimeInterval(-serverAhead)
        var interval = pollInterval(start.interval)
        let body = DeviceLoginPollRequest(deviceCode: start.deviceCode, bindingSecret: request.binding?.secret)
        var missedReply = false
        while now() < deadline {
            // A wait longer than the request has left ends at its expiry, so
            // one last poll still happens before giving up.
            guard let remaining = Int(exactly: deadline.timeIntervalSince(now()).rounded(.up)) else {
                throw SiloDeviceSignInError.invalidReply
            }
            try await sleep(.seconds(pollInterval(min(interval, remaining))))
            do {
                switch try outcome(of: try await transport.poll(body)) {
                case .approved(let login):
                    return login
                case .pending(let pollAfter, let expiresAt):
                    interval = pollInterval(pollAfter ?? start.interval)
                    if let expiresAt { deadline = max(deadline, expiresAt.addingTimeInterval(-serverAhead)) }
                }
            } catch HTTPError.http(404, _) {
                // The server no longer knows the request.
                throw SiloDeviceSignInError.expired
            } catch SiloDeviceSignInError.used where missedReply {
                // Only this device polls with the code, so the poll that
                // failed was the one that collected the session.
                throw SiloDeviceSignInError.replyLost
            } catch let error where isTemporary(error) {
                try Task.checkCancellation()
                missedReply = true
                // Backing off never polls sooner than the server last asked.
                if case HTTPError.http(429, _) = error, interval < 30 {
                    interval = min(interval * 2, 30)
                }
            }
        }
        throw SiloDeviceSignInError.expired
    }

    /// Signs out a session nobody will use, best effort. `send` answers
    /// false when an account switch kept the request from going out; it is
    /// then asked again in the background, each time once `untilOpen`
    /// returns, so the session isn't left live because of bad timing.
    static func signOutAbandoned(
        attempts: Int = 5,
        untilOpen: @escaping @Sendable () async -> Void = {
            _ = await HTTPClient.shared.waitForRequestDispatchOpen()
            try? await Task.sleep(for: .seconds(1))
        },
        send: @escaping @Sendable () async -> Bool
    ) async {
        if await send() { return }
        Task {
            for _ in 1..<max(attempts, 1) {
                await untilOpen()
                if await send() { return }
            }
        }
    }

    /// The server's pace, but never more than once a second.
    private static func pollInterval(_ seconds: Int) -> Int { max(seconds, 1) }

    /// A failure that says nothing about the request: no connection, a
    /// timeout, rate limiting, a server error, or a request Vivid dropped
    /// because another account was being switched at that moment.
    static func isTemporary(_ error: Error) -> Bool {
        switch error {
        case HTTPError.network(let underlying):
            return (underlying as? URLError)?.code != .cancelled
        case HTTPError.requestIdentityChanged:
            return true
        default:
            return CodeSignIn.isTemporary(error)
        }
    }
}
