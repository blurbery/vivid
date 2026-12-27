import Foundation
import OSLog

/// The routing identity of a request that must not follow the app's active
/// server and profile (the settings outbox, for one). It's captured before
/// the work is queued; `TokenStore` then checks it and reads the matching
/// credentials in one actor turn before anything is sent.
struct HTTPRequestIdentity: Equatable, Sendable {
    let serverId: String
    let serverURL: String
    let profileId: String
    let clientFamily: String
    var credentialGenerationID: UUID? = nil
}

enum CapturedHTTPRequestCredentialOwner: Equatable, Sendable {
    case persistentServer(serverId: String)
}

/// The credentials for one request with a captured identity.
struct CapturedHTTPRequestAuth: Sendable {
    let account: RefreshAccountIdentity
    let serverURL: String
    let accessToken: String?
    let refreshToken: String?
    let profileId: String
    let profileToken: String?
    let credentialOwner: CapturedHTTPRequestCredentialOwner

    init(
        account: RefreshAccountIdentity,
        serverURL: String,
        accessValue: String?,
        refreshValue value: String?,
        profileId: String,
        profileValue otherValue: String?,
        credentialOwner: CapturedHTTPRequestCredentialOwner
    ) {
        self.account = account
        self.serverURL = serverURL
        accessToken = accessValue
        refreshToken = value
        self.profileId = profileId
        profileToken = otherValue
        self.credentialOwner = credentialOwner
    }
}

/// Which request path joined an existing refresh flight, so tests can prove
/// both paths share one.
enum RefreshFlightJoinKind: Sendable {
    case scoped
    case ordinary
}

/// The app's HTTP client.
///
/// - Builds requests against the active server's address and signs them
///   (`Authorization: Bearer`, `X-Profile-Id`, `X-Profile-Token` and the
///   device headers), except `/auth/refresh` and `/auth/login`.
/// - Hands an Emby or Jellyfin account's requests to its adapter, and maps
///   Silo requests to v2 where the server has it.
/// - On a 401, joins every concurrent failure for the same account into one
///   refresh and retries once with the new token. A refused refresh is sent
///   again after 3 and 6 seconds, inside the same flight, before the session
///   is treated as expired.
/// - Keeps a gate that identity switches close: while a switch or a
///   cancellation pass runs, new requests are refused, and responses that
///   arrive for requests sent before it are dropped.
/// - Codes JSON with snake_case conversion, so models use camelCase
///   properties and only need `CodingKeys` where a wire name isn't the plain
///   snake_case of the property.
actor HTTPClient {
    static let shared = HTTPClient()

    static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.vivid.app",
        category: "HTTPClient"
    )

    let session: URLSession
    /// For endpoints that hold the connection past the standard timeout
    /// (`HTTPTimeout.extended`). A separate session keeps the timeout clear.
    let longWaitSession: URLSession
    let apiDiscovery: SiloAPIDiscovery
    let tokenStore: TokenStore
    let decoder: JSONDecoder
    let encoder: JSONEncoder
    /// Pauses before a refused refresh is sent again.
    let refusedRefreshRetryDelays: [Duration]

    // Test hooks. Production passes nil for all of them.
    let refreshFlightJoinObserver: (@Sendable (RefreshFlightJoinKind) -> Void)?
    /// Runs at the start of each cancellation pass.
    let cancellationPassBarrier: (@Sendable () async -> Void)?
    /// Runs after each session's tasks are cancelled, with its number.
    let cancellationSessionBarrier: (@Sendable (Int) async -> Void)?
    /// Runs between a successful scoped refresh and its retry.
    private let scopedRefreshRetryBarrier: (@Sendable () async -> Void)?
    private let requestCaptureBarrier: (@Sendable () async -> Void)?
    let responseReceivedBarrier: (@Sendable () async -> Void)?

    /// Each refresh returns a new token pair for the server account, which
    /// the active session saves, so ordinary and captured-identity requests
    /// share one flight per account. Silo doesn't revoke the refresh token it
    /// was given (see `refreshedAccessForSavedProfile`).
    var inFlightRefreshes: [RefreshAccountIdentity: RefreshFlight] = [:]
    /// Cancellation passes run one after another, so a new identity can wait
    /// for its own pass without an older one cancelling its requests later.
    var cancellationTail: CancellationFlight?
    var activeIdentityTransitionLease: HTTPIdentityTransitionLease?
    var identityTransitionWaiters: [IdentityTransitionWaiter] = []
    var requestDispatchWaiters: [RequestDispatchWaiter] = []
    /// Bumped by every switch and cancellation pass, so a request captured
    /// before one is refused even if a short switch began and ended while it
    /// was waiting on another actor.
    var requestDispatchRevision: UInt64 = 0

    /// Silo v2 state, cleared by every cancellation pass: catalogue window
    /// cursors (keyed with the credentials, never logged), the playback
    /// installation per address, and each playback session's installation and
    /// progress sequence. The sessions are keyed by Silo's session ID alone
    /// and outlast a move to another of the server's addresses: Silo saves
    /// nothing from a sequence lower than the last one it accepted. A nil
    /// installation is read again before the session's next request.
    var siloCatalogWindows: [String: String] = [:]
    var siloPlaybackInstallations: [URL: String] = [:]
    var siloPlaybackSessions: [String: (installation: String?, sequence: Int)] = [:]

    struct RefreshFlight {
        let id: UUID
        let task: Task<Bool, Never>
    }

    struct CancellationFlight {
        let id: UUID
        let task: Task<Void, Never>
    }

    struct IdentityTransitionWaiter {
        let id: UUID
        let lease: HTTPIdentityTransitionLease
        let continuation: CheckedContinuation<HTTPIdentityTransitionLease?, Never>
    }

    struct RequestDispatchWaiter {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    init(
        apiDiscovery: SiloAPIDiscovery = SiloAPIDiscovery(),
        session: URLSession? = nil,
        tokenStore: TokenStore = .shared,
        refusedRefreshRetryDelays: [Duration] = HTTPClient.defaultRefusedRefreshRetryDelays,
        refreshFlightJoinObserver: (@Sendable (RefreshFlightJoinKind) -> Void)? = nil,
        cancellationPassBarrier: (@Sendable () async -> Void)? = nil,
        cancellationSessionBarrier: (@Sendable (Int) async -> Void)? = nil,
        scopedRefreshRetryBarrier: (@Sendable () async -> Void)? = nil,
        requestCaptureBarrier: (@Sendable () async -> Void)? = nil,
        responseReceivedBarrier: (@Sendable () async -> Void)? = nil
    ) {
        self.apiDiscovery = apiDiscovery
        // An injected session (tests) serves both timeouts, so mocks see
        // every request.
        self.session = session ?? Self.makeSession(requestTimeout: 15)
        self.longWaitSession = session ?? Self.makeSession(requestTimeout: 90)
        self.tokenStore = tokenStore
        self.refusedRefreshRetryDelays = refusedRefreshRetryDelays
        self.refreshFlightJoinObserver = refreshFlightJoinObserver
        self.cancellationPassBarrier = cancellationPassBarrier
        self.cancellationSessionBarrier = cancellationSessionBarrier
        self.scopedRefreshRetryBarrier = scopedRefreshRetryBarrier
        self.requestCaptureBarrier = requestCaptureBarrier
        self.responseReceivedBarrier = responseReceivedBarrier
        self.decoder = Self.makeJSONDecoder()
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder
    }

    /// Snake_case keys, and ISO 8601 dates with or without fractional
    /// seconds (Silo sends `2026-04-13T04:46:42.211273Z`, which the built-in
    /// `.iso8601` strategy rejects).
    static func makeJSONDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = Self.isoFractional.date(from: text) { return date }
            if let date = Self.isoWhole.date(from: text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unparseable ISO-8601 date: \(text)")
        }
        return decoder
    }

    // `nonisolated(unsafe)`: Foundation's date formatters are thread-safe,
    // but the SDK doesn't mark them `Sendable`. Both are set up once here and
    // only parse dates after that.
    nonisolated(unsafe) private static let isoFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    nonisolated(unsafe) private static let isoWhole: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    /// No shared HTTP cache: a URL-keyed cache ignores the auth and profile
    /// headers, so a response fetched for one profile (or a cached 401) could
    /// be served to another. The timeout is the longest quiet gap between
    /// bytes, not a total, so a slow but live server is unaffected while a
    /// dead one fails in seconds rather than a minute. Redirects are
    /// followed, except from HTTPS down to plain HTTP on a public host.
    private static func makeSession(requestTimeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = requestTimeout
        return URLSession(configuration: configuration, delegate: PlainHTTPRedirectGuard.SessionDelegate.shared, delegateQueue: nil)
    }

    // MARK: - Requests

    /// `sendsProfile: false` sends the account credential without the
    /// profile headers, for an account-level read that must still answer
    /// after the active profile has been removed.
    func get<T: Decodable>(
        _ path: String,
        query: [String: String] = [:],
        expectedAuth: CapturedOrdinaryRequestAuth? = nil,
        sendsProfile: Bool = true
    ) async throws -> T {
        try await send(method: "GET", path: path, query: query, body: Optional<String>.none,
                       expectedAuth: expectedAuth, sendsProfile: sendsProfile)
    }

    /// Asks a server the user is adding, without touching the active routing
    /// or sending the active server's credentials.
    func getUnauthenticated<T: Decodable>(
        serverURL: String,
        path: String,
        quietStatuses: Set<Int> = [],
        diagnosticPath: String? = nil
    ) async throws -> T {
        let data = try await sendDetached(serverURL: serverURL, method: "GET", path: path, body: nil, quietStatuses: quietStatuses)
        return try decode(T.self, from: data, path: diagnosticPath ?? path)
    }

    /// Posts to a server nobody is signed in to yet, without the active
    /// server's routing or credentials. It carries the device headers, which
    /// Silo records on the session a device sign-in opens. A reply that has
    /// arrived is kept even when an account switch closed the gate
    /// meanwhile: it belongs to no account, and a device sign-in's approving
    /// poll hands its tokens over only once.
    func postUnauthenticated<T: Decodable>(serverURL: String, path: String, body: (any Encodable & Sendable)?) async throws -> T {
        let revision = try captureRequestDispatchRevision()
        var request = try buildRequest(serverUrl: ServerRegistry.normalize(url: serverURL), method: "POST",
                                       path: path, query: [:], body: body)
        AppleDeviceIdentity.current.applyHeaders(to: &request)
        let (data, response) = try await perform(request: request, dispatchRevision: revision, reportReachability: false,
                                                 keepsFinishedReply: true)
        try ensureSuccess(data, response, method: "POST")
        return try decode(T.self, from: data, path: path)
    }

    #if os(tvOS) || os(iOS)
    func loginSavedAccount(serverURL: String, username: String, password: String) async throws -> LoginResponse {
        let data = try await sendDetached(serverURL: serverURL, method: "POST", path: "/api/v1/auth/login",
                                          body: LoginRequest(username: username, password: password))
        return try decoder.decode(LoginResponse.self, from: data)
    }

    /// Checks a viewing profile's PIN for a session other than the active
    /// one; Silo binds the returned proof to that session. Nil means the PIN
    /// didn't match.
    func verifyProfilePIN(serverURL: String, accessToken: String, profileID: String, pin: String) async throws -> String? {
        let data = try await sendDetached(serverURL: serverURL, method: "POST", path: "/api/v1/profiles/\(profileID)/verify-pin",
                                          body: VerifyPinRequest(pin: pin), accessToken: accessToken)
        let result = try decoder.decode(VerifyPinResponse.self, from: data)
        return result.valid ? result.profileToken : nil
    }

    /// Ends a session other than the active one, best effort. False when it
    /// may not have arrived: an account switch had the gate closed, so the
    /// request was never sent or was cancelled on its way (asking again once
    /// the gate opens can work), the device is offline, the server wasn't
    /// reached at `serverURL`, or it answered 429 or a 5xx, there or to the
    /// check for its API. Any other reply counts as delivered.
    @discardableResult
    func logoutSession(serverURL: String, accessToken: String) async -> Bool {
        guard let revision = try? captureRequestDispatchRevision() else { return false }
        guard var request = try? buildRequest(serverUrl: ServerRegistry.normalize(url: serverURL), method: "POST",
                                              path: "/api/v1/auth/logout", query: [:], body: nil)
        else { return true }
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        do {
            let (_, response) = try await perform(request: request, dispatchRevision: revision, reportReachability: false)
            return response.statusCode != 429 && response.statusCode < 500
        } catch {
            // Also when the check for Silo's API failed, so it never went out.
            return false
        }
    }

    /// Reads a Silo route for a saved profile other than the active one,
    /// signed only with that profile's own credentials, so Search can look in
    /// its library without switching. Nothing here reads or writes
    /// `TokenStore`, refreshes, or reports reachability. A 401 is expected
    /// (an expired access token) and is thrown quietly for the caller to
    /// refresh in memory. A profile switch closes the gate and cancels it
    /// like any other request.
    func getForSavedProfile(
        serverURL: String,
        path: String,
        query: [String: String],
        accessToken: String,
        profileID: String?,
        profileToken: String?
    ) async throws -> Data {
        let revision = try captureRequestDispatchRevision()
        var request = try buildRequest(serverUrl: ServerRegistry.normalize(url: serverURL), method: "GET",
                                       path: path, query: query, body: nil)
        // The same headers a captured-identity request carries.
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        if let profileID { request.setValue(profileID, forHTTPHeaderField: "X-Profile-Id") }
        if let profileToken { request.setValue(profileToken, forHTTPHeaderField: "X-Profile-Token") }
        AppleDeviceIdentity.current.applyHeaders(to: &request)
        let (data, response) = try await perform(request: request, dispatchRevision: revision, reportReachability: false)
        try ensureSuccess(data, response, method: "GET", quietStatuses: [401])
        return data
    }

    /// A new access token for a saved profile other than the active one,
    /// returned to the caller and never saved. Silo's refresh checks the
    /// session and issues a new pair without revoking the refresh token it
    /// was given, so the saved pair keeps working until it expires as before. Unlike `refreshTokens`, a
    /// refusal here never clears a session or posts its expiry.
    func refreshedAccessForSavedProfile(serverURL: String, refreshToken: String) async throws -> String {
        let revision = try captureRequestDispatchRevision()
        var request = try buildRequest(serverUrl: ServerRegistry.normalize(url: serverURL), method: "POST",
                                       path: "/api/v1/auth/refresh", query: [:],
                                       body: RefreshRequest(refreshToken: refreshToken))
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.performRefreshTransport(request: request, session: session, apiDiscovery: apiDiscovery)
        } catch {
            guard isDispatchOpen(at: revision) else { throw HTTPError.requestIdentityChanged }
            throw HTTPError.network(underlying: error)
        }
        guard isDispatchOpen(at: revision) else { throw HTTPError.requestIdentityChanged }
        guard let http = response as? HTTPURLResponse else { throw HTTPError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw HTTPError.http(statusCode: http.statusCode, body: nil) }
        let token = try decoder.decode(RefreshResponse.self, from: data).accessToken
        guard !token.isEmpty else { throw HTTPError.invalidResponse }
        return token
    }
    #endif

    func post<T: Decodable>(
        _ path: String,
        body: (any Encodable & Sendable)? = nil,
        query: [String: String] = [:],
        timeout: HTTPTimeout = .standard,
        expectedAuth: CapturedOrdinaryRequestAuth? = nil
    ) async throws -> T {
        try await send(method: "POST", path: path, query: query, body: body, timeout: timeout, expectedAuth: expectedAuth)
    }

    func postVoid(
        _ path: String,
        body: (any Encodable & Sendable)? = nil,
        query: [String: String] = [:],
        expectedAccount: RefreshAccountIdentity? = nil,
        expectedAuth: CapturedOrdinaryRequestAuth? = nil
    ) async throws {
        _ = try await performWithAuthRetry(
            method: "POST", path: path, timeout: .standard, expectedAccount: expectedAccount, expectedAuth: expectedAuth
        ) { serverUrl in
            try self.buildRequest(serverUrl: serverUrl, method: "POST", path: path, query: query, body: body)
        }
    }

    func putVoid(_ path: String, body: (any Encodable & Sendable)? = nil, query: [String: String] = [:],
                 expectedAuth: CapturedOrdinaryRequestAuth? = nil) async throws {
        _ = try await sendRaw(method: "PUT", path: path, query: query, body: body, expectedAuth: expectedAuth)
    }

    func delete(_ path: String, query: [String: String] = [:], expectedAuth: CapturedOrdinaryRequestAuth? = nil) async throws {
        _ = try await sendRaw(method: "DELETE", path: path, query: query, body: Optional<String>.none, expectedAuth: expectedAuth)
    }

    func delete(_ path: String, body: any Encodable & Sendable) async throws {
        _ = try await sendRaw(method: "DELETE", path: path, query: [:], body: body)
    }

    func patch<T: Decodable>(
        _ path: String,
        body: (any Encodable & Sendable)? = nil,
        query: [String: String] = [:],
        expectedAuth: CapturedOrdinaryRequestAuth? = nil
    ) async throws -> T {
        try await send(method: "PATCH", path: path, query: query, body: body, expectedAuth: expectedAuth)
    }

    func patchVoid(
        _ path: String,
        body: (any Encodable & Sendable)? = nil,
        query: [String: String] = [:],
        expectedAuth: CapturedOrdinaryRequestAuth? = nil
    ) async throws {
        _ = try await sendRaw(method: "PATCH", path: path, query: query, body: body, expectedAuth: expectedAuth)
    }

    /// The undecoded body of an endpoint that returns bytes rather than
    /// JSON (the download artwork and subtitle proxies), with the same
    /// signing and 401 refresh as `get`.
    func getData(_ path: String, query: [String: String] = [:], expectedAuth: CapturedOrdinaryRequestAuth? = nil) async throws -> Data {
        try await sendRaw(method: "GET", path: path, query: query, body: Optional<String>.none, expectedAuth: expectedAuth)
    }

    /// True for any 2xx and false for 404, for endpoints that answer by
    /// status alone (`/favorites/{id}` answers 204 or 404). Anything else
    /// throws. The 404 is quiet, so it isn't logged as a failure.
    func exists(_ path: String, query: [String: String] = [:],
                expectedAuth: CapturedOrdinaryRequestAuth? = nil) async throws -> Bool {
        do {
            _ = try await sendRaw(method: "GET", path: path, query: query, body: Optional<String>.none,
                                  quietStatuses: [404], expectedAuth: expectedAuth)
            return true
        } catch HTTPError.http(let code, _) where code == 404 {
            return false
        }
    }

    /// Sends a ready-made body with extra headers and no JSON coding, and
    /// returns the status and headers with the bytes. The typed settings API
    /// needs this: its values must keep their object keys exactly, it sends
    /// `X-Silo-Mutation-Id` and it reads `X-Silo-Idempotent-Replay`.
    ///
    /// `headers` go on after the auth, profile and device headers, so a
    /// caller can address another profile. With a `requestIdentity` the
    /// request is pinned to that server and profile: it's refused if either
    /// has changed, and only refreshes for that same account.
    func requestData(
        method: String,
        path: String,
        query: [String: String] = [:],
        body: Data? = nil,
        contentType: String = "application/json",
        headers: [String: String] = [:],
        quietStatuses: Set<Int> = [],
        timeout: HTTPTimeout = .standard,
        requestIdentity: HTTPRequestIdentity? = nil
    ) async throws -> HTTPRawResponse {
        guard let requestIdentity else {
            let (data, response) = try await performWithAuthRetry(
                method: method, path: path, additionalHeaders: headers, quietStatuses: quietStatuses, timeout: timeout
            ) { serverUrl in
                var request = try self.buildRequest(serverUrl: serverUrl, method: method, path: path, query: query, body: Optional<String>.none)
                if let body {
                    request.httpBody = body
                    request.setValue(contentType, forHTTPHeaderField: "Content-Type")
                }
                return request
            }
            return HTTPRawResponse(data: data, statusCode: response.statusCode, headers: response.allHeaderFields)
        }

        switch MediaServerProvider.forServerID(requestIdentity.serverId) {
        case .jellyfin, .emby:
            return try await routeScopedToNativeAdapter(method: method, path: path, query: query, body: body, identity: requestIdentity)
        case .silo:
            return try await sendScoped(
                method: method, path: path, query: query, body: body, contentType: contentType,
                headers: headers, quietStatuses: quietStatuses, timeout: timeout, identity: requestIdentity
            )
        }
    }

    // MARK: - Sending

    private func send<T: Decodable>(
        method: String,
        path: String,
        query: [String: String],
        body: (any Encodable & Sendable)?,
        timeout: HTTPTimeout = .standard,
        expectedAuth: CapturedOrdinaryRequestAuth? = nil,
        sendsProfile: Bool = true
    ) async throws -> T {
        // An Emby or Jellyfin adapter may answer with `T` itself; anything
        // else (Silo, or an adapter's JSON) is decoded as before.
        let reply: AuthorisedReply
        do {
            reply = try await performAuthorised(
                method: method, path: path, timeout: timeout, expectedAuth: expectedAuth, sendsProfile: sendsProfile,
                expecting: T.self
            ) { serverUrl in
                try self.buildRequest(serverUrl: serverUrl, method: method, path: path, query: query, body: body)
            }
        } catch HTTPError.decodingFailed(let type, let underlying) {
            // A typed Emby or Jellyfin answer that failed where the decode
            // below would have is logged the same way.
            Self.logDecodingFailure(type: type, path: path, error: underlying, data: Data())
            throw HTTPError.decodingFailed(type: type, underlying: underlying)
        }
        let data: Data
        switch reply {
        case .typed(let value):
            guard let typed = value as? T else {
                let type = String(describing: T.self)
                Self.logDecodingFailure(type: type, path: path, error: HTTPError.invalidResponse, data: Data())
                throw HTTPError.decodingFailed(type: type, underlying: HTTPError.invalidResponse)
            }
            return typed
        case .data(let bytes, _):
            data = bytes
        }
        if data.isEmpty, let empty = EmptyResponse.empty as? T { return empty }
        return try decode(T.self, from: data, path: path)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data, path: String) throws -> T {
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            Self.logDecodingFailure(type: String(describing: T.self), path: path, error: error, data: data)
            throw HTTPError.decodingFailed(type: String(describing: T.self), underlying: error)
        }
    }

    /// The body of a signed request, with the 401 refresh and non-2xx errors.
    private func sendRaw(
        method: String,
        path: String,
        query: [String: String],
        body: (any Encodable & Sendable)?,
        quietStatuses: Set<Int> = [],
        timeout: HTTPTimeout = .standard,
        expectedAuth: CapturedOrdinaryRequestAuth? = nil,
        sendsProfile: Bool = true
    ) async throws -> Data {
        try await performWithAuthRetry(
            method: method, path: path, quietStatuses: quietStatuses, timeout: timeout,
            expectedAuth: expectedAuth, sendsProfile: sendsProfile
        ) { serverUrl in
            try self.buildRequest(serverUrl: serverUrl, method: method, path: path, query: query, body: body)
        }.0
    }

    /// A request to a server that isn't (or isn't yet) the active one: no
    /// active credentials, no reachability reports. `accessToken` signs it
    /// for a session other than the active one.
    private func sendDetached(
        serverURL: String,
        method: String,
        path: String,
        body: (any Encodable & Sendable)?,
        accessToken: String? = nil,
        quietStatuses: Set<Int> = []
    ) async throws -> Data {
        let revision = try captureRequestDispatchRevision()
        var request = try buildRequest(serverUrl: ServerRegistry.normalize(url: serverURL), method: method, path: path, query: [:], body: body)
        if let accessToken { request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await perform(request: request, dispatchRevision: revision, reportReachability: false)
        try ensureSuccess(data, response, method: method, quietStatuses: quietStatuses)
        return data
    }

    /// The signing, provider hand-off, 401 refresh and success check every
    /// ordinary request shares. `makeRequest` builds a fresh unsigned request
    /// for each attempt, so the retry carries the new token with the
    /// caller's body intact. `additionalHeaders` go on last, so they can
    /// override the session's (to address another profile, say);
    /// `sendsProfile: false` leaves the profile headers off both attempts.
    private func performWithAuthRetry(
        method: String,
        path: String,
        additionalHeaders: [String: String] = [:],
        quietStatuses: Set<Int> = [],
        timeout: HTTPTimeout,
        expectedAccount: RefreshAccountIdentity? = nil,
        expectedAuth: CapturedOrdinaryRequestAuth? = nil,
        sendsProfile: Bool = true,
        makeRequest: @Sendable (String) throws -> URLRequest
    ) async throws -> (Data, HTTPURLResponse) {
        let reply = try await performAuthorised(
            method: method, path: path, additionalHeaders: additionalHeaders, quietStatuses: quietStatuses,
            timeout: timeout, expectedAccount: expectedAccount, expectedAuth: expectedAuth, sendsProfile: sendsProfile,
            expecting: nil, makeRequest: makeRequest
        )
        switch reply {
        case .data(let data, let response):
            return (data, response)
        case .typed:
            // Only a request that names the model it expects is answered
            // with one.
            throw HTTPError.invalidResponse
        }
    }

    /// ``performWithAuthRetry(method:path:additionalHeaders:quietStatuses:timeout:expectedAccount:expectedAuth:sendsProfile:makeRequest:)``,
    /// letting an Emby or Jellyfin adapter answer with the model `expecting`
    /// directly.
    private func performAuthorised(
        method: String,
        path: String,
        additionalHeaders: [String: String] = [:],
        quietStatuses: Set<Int> = [],
        timeout: HTTPTimeout,
        expectedAccount: RefreshAccountIdentity? = nil,
        expectedAuth: CapturedOrdinaryRequestAuth? = nil,
        sendsProfile: Bool = true,
        expecting: Any.Type?,
        makeRequest: @Sendable (String) throws -> URLRequest
    ) async throws -> AuthorisedReply {
        let dispatchRevision = try captureRequestDispatchRevision()
        if let requestCaptureBarrier { await requestCaptureBarrier() }
        let capturedAuth: CapturedOrdinaryRequestAuth?
        if let expectedAuth {
            guard let matching = await tokenStore.currentOrdinaryRequestAuth(matchingIdentityOf: expectedAuth) else {
                throw HTTPError.requestIdentityChanged
            }
            capturedAuth = matching
        } else {
            capturedAuth = await tokenStore.captureOrdinaryRequestAuth()
        }
        if let expectedAccount, capturedAuth?.account != expectedAccount {
            throw HTTPError.requestIdentityChanged
        }
        let serverUrl = if let capturedAuth { capturedAuth.account.serverURL } else { await tokenStore.getServerUrl() }
        guard !serverUrl.isEmpty else { throw HTTPError.serverUrlNotConfigured }

        switch MediaServerProvider.forServerID(capturedAuth?.account.serverId) {
        case .jellyfin, .emby:
            return try await routeToNativeAdapter(
                method: method, path: path, serverUrl: serverUrl, capturedAuth: capturedAuth,
                additionalHeaders: additionalHeaders, expecting: expecting, makeRequest: makeRequest
            )
        case .silo:
            break
        }

        func signed(_ auth: CapturedOrdinaryRequestAuth?) async throws -> URLRequest {
            var request = try makeRequest(serverUrl)
            if let auth {
                attachOrdinaryAuthHeaders(&request, auth: auth, sendsProfile: sendsProfile)
            } else {
                await attachLegacyAuthHeaders(&request, sendsProfile: sendsProfile)
            }
            Self.apply(additionalHeaders, to: &request)
            return request
        }

        let (data, response) = try await perform(request: try await signed(capturedAuth), timeout: timeout, dispatchRevision: dispatchRevision)
        if response.statusCode == 401, shouldAttemptRefresh(path: path) {
            // Retry only with one complete, still-current snapshot of the
            // account and profile; if any of it moved during the shared
            // refresh, the original 401 stands rather than mixing credentials.
            if let capturedAuth,
               let refreshedAuth = await refreshTokens(expected: capturedAuth, dispatchRevision: dispatchRevision),
               refreshedAuth.accessToken != nil,
               await tokenStore.currentOrdinaryRequestAuth(matchingIdentityOf: refreshedAuth) == refreshedAuth {
                let retry = try await signed(refreshedAuth)
                logRefreshRetry(method: method, path: path, retried: true)
                let (retryData, retryResponse) = try await perform(request: retry, timeout: timeout, dispatchRevision: dispatchRevision)
                try ensureSuccess(retryData, retryResponse, method: method, quietStatuses: quietStatuses)
                return .data(retryData, retryResponse)
            }
            // No captured credentials, the refresh failed, or the identity
            // moved underneath it.
            logRefreshRetry(method: method, path: path, retried: false)
        }
        try ensureSuccess(data, response, method: method, quietStatuses: quietStatuses)
        return .data(data, response)
    }

    /// A request pinned to a captured Silo identity. Its 401 only refreshes
    /// that same account, and the retry only goes out under the exact owner
    /// and generation that sent the refused request.
    private func sendScoped(
        method: String,
        path: String,
        query: [String: String],
        body: Data?,
        contentType: String,
        headers: [String: String],
        quietStatuses: Set<Int>,
        timeout: HTTPTimeout,
        identity: HTTPRequestIdentity
    ) async throws -> HTTPRawResponse {
        let dispatchRevision = try captureRequestDispatchRevision()
        if let requestCaptureBarrier { await requestCaptureBarrier() }
        let auth = try await tokenStore.captureRequestAuth(expected: identity)

        func signed(_ auth: CapturedHTTPRequestAuth) throws -> URLRequest {
            var request = try buildRequest(serverUrl: auth.serverURL, method: method, path: path, query: query, body: Optional<String>.none)
            if let body {
                request.httpBody = body
                request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
            attachCapturedAuthHeaders(&request, auth: auth)
            Self.apply(headers, to: &request)
            return request
        }

        var (data, response) = try await perform(request: try signed(auth), timeout: timeout, dispatchRevision: dispatchRevision)
        if response.statusCode == 401, shouldAttemptRefresh(path: path) {
            if await refreshScopedTokens(auth: auth, expected: identity, dispatchRevision: dispatchRevision) {
                if let scopedRefreshRetryBarrier { await scopedRefreshRetryBarrier() }
                // The identity carries no credential epoch, so capture again
                // after every suspension and compare with the original.
                if let refreshed = try? await tokenStore.captureRequestAuth(expected: identity),
                   refreshed.account == auth.account,
                   refreshed.credentialOwner == auth.credentialOwner,
                   refreshed.accessToken != nil,
                   refreshed.accessToken != auth.accessToken || refreshed.refreshToken != auth.refreshToken {
                    let retry = try signed(refreshed)
                    logRefreshRetry(method: method, path: path, retried: true)
                    (data, response) = try await perform(request: retry, timeout: timeout, dispatchRevision: dispatchRevision)
                } else {
                    // The refresh said yes but the new capture disagreed, which
                    // from outside looks like no refresh at all.
                    logRefreshRetry(method: method, path: path, retried: false)
                }
            } else {
                // Eligible but declined: another owner, no refresh token, or
                // the gate is closed.
                logRefreshRetry(method: method, path: path, retried: false)
            }
        }
        try ensureSuccess(data, response, method: method, quietStatuses: quietStatuses)
        return HTTPRawResponse(data: data, statusCode: response.statusCode, headers: response.allHeaderFields)
    }
}

/// What a signed request returns: the reply's bytes, or the model an Emby or
/// Jellyfin adapter answered with directly (see `MediaServerAnswer`).
enum AuthorisedReply {
    case data(Data, HTTPURLResponse)
    case typed(any Sendable)
}

/// Lets a generic `send` return for an empty body.
private struct EmptyResponse: Decodable {
    static let empty = EmptyResponse()
    init() {}
    init(from decoder: Decoder) throws {}
}
