import Foundation
import OSLog

extension HTTPClient {
    // MARK: - Building and signing

    /// `nonisolated` because it only reads `encoder`, so the closures that
    /// build a request can be `@Sendable`.
    nonisolated func buildRequest(
        serverUrl: String,
        method: String,
        path: String,
        query: [String: String],
        body: (any Encodable)?
    ) throws -> URLRequest {
        guard var components = URLComponents(string: serverUrl) else { throw HTTPError.invalidURL(serverUrl) }
        // `path` may come with or without its leading slash.
        let path = path.hasPrefix("/") ? path : "/" + path
        let base = components.percentEncodedPath
        let trimmedBase = base.hasSuffix("/") ? String(base.dropLast()) : base
        components.percentEncodedPath = try Self.validatedRequestPath(trimmedBase + path)
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components.url else { throw HTTPError.invalidURL(components.description) }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            do {
                request.httpBody = try encoder.encode(AnyEncodable(body))
            } catch {
                throw HTTPError.encodingFailed(underlying: error)
            }
        }
        return request
    }

    /// Checks a request path without Foundation's trapping
    /// `percentEncodedPath` setter. Already-encoded asset paths keep their
    /// escaping.
    static func validatedRequestPath(_ path: String) throws -> String {
        guard path.hasPrefix("/"),
              let parsed = URLComponents(string: "https://path.invalid" + path, encodingInvalidCharacters: false),
              parsed.host == "path.invalid", parsed.query == nil, parsed.fragment == nil,
              parsed.percentEncodedPath == path
        else { throw HTTPError.invalidURL(path) }
        return parsed.percentEncodedPath
    }

    /// `request` with any `+` left in its query escaped. Silo's v2 adaptation
    /// and paging rebuild the query, which would undo it, so it's done as the
    /// request leaves.
    static func escapingPlusSigns(in request: URLRequest) -> URLRequest {
        guard let url = request.url,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.percentEncodedQuery?.contains("+") == true else { return request }
        components.escapePlusSigns()
        guard let escaped = components.url else { return request }
        var request = request
        request.url = escaped
        return request
    }

    static func apply(_ headers: [String: String], to request: inout URLRequest) {
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    }

    /// For the state before any server is registered. Normal requests use
    /// `attachOrdinaryAuthHeaders`, whose credentials are read in one turn.
    func attachLegacyAuthHeaders(_ request: inout URLRequest, sendsProfile: Bool = true) async {
        let path = request.url?.path ?? ""
        guard !Self.isAuthEndpoint(path) else { return }
        var attached: [String] = []
        if let token = await tokenStore.getAccessToken() {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            attached.append("auth")
        }
        if sendsProfile, let profileId = await tokenStore.getProfileId() {
            request.setValue(profileId, forHTTPHeaderField: "X-Profile-Id")
            attached.append("profile")
        }
        if sendsProfile, let profileToken = await tokenStore.getProfileToken() {
            request.setValue(profileToken, forHTTPHeaderField: "X-Profile-Token")
            attached.append("profileToken")
        }
        attachIdentityAndTrace(&request, path: path, credentials: attached)
    }

    /// Signs with the snapshot captured before the request was built, with no
    /// actor hops between headers, so a profile change can't mix them.
    func attachOrdinaryAuthHeaders(_ request: inout URLRequest, auth: CapturedOrdinaryRequestAuth, sendsProfile: Bool = true) {
        let path = request.url?.path ?? ""
        guard !Self.isAuthEndpoint(path) else { return }
        var attached: [String] = []
        if let token = auth.accessToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            attached.append("auth")
        }
        if sendsProfile, let profileId = auth.profileId {
            request.setValue(profileId, forHTTPHeaderField: "X-Profile-Id")
            attached.append("profile")
        }
        if sendsProfile, let profileToken = auth.profileToken {
            request.setValue(profileToken, forHTTPHeaderField: "X-Profile-Token")
            attached.append("profileToken")
        }
        attachIdentityAndTrace(&request, path: path, credentials: attached)
    }

    /// The device headers and the one-line request trace, shared by both
    /// signing paths. `credentials` names what was attached; nothing here is
    /// user data, so the line is public.
    private func attachIdentityAndTrace(_ request: inout URLRequest, path: String, credentials: [String]) {
        let device = AppleDeviceIdentity.current
        device.applyHeaders(to: &request)
        let trace = credentials + [
            "device=\(device.platform)/\(device.clientFamily)",
            // The channel is the only thing that tells a re-signed sideload
            // from a release build of the same version.
            "client=\(device.clientName) \(device.appVersion) (\(device.appBuild)) \(device.channel)",
        ]
        let method = request.httpMethod ?? ""
        let attachedDescription = trace.joined(separator: ", ")
        Self.logger.debug("→ \(method, privacy: .public) \(path, privacy: .public) headers=[\(attachedDescription, privacy: .public)]")
    }

    /// Signs a request with a captured identity. These don't use the shared
    /// refresh: after a switch, a 401 is safer than refreshing into the wrong
    /// server's slot.
    func attachCapturedAuthHeaders(_ request: inout URLRequest, auth: CapturedHTTPRequestAuth) {
        if let token = auth.accessToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.setValue(auth.profileId, forHTTPHeaderField: "X-Profile-Id")
        if let profileToken = auth.profileToken {
            request.setValue(profileToken, forHTTPHeaderField: "X-Profile-Token")
        }
        AppleDeviceIdentity.current.applyHeaders(to: &request)
    }

    /// No auth headers go to `/auth/refresh` (it would recurse) or
    /// `/auth/login` (an expired token can't authorise a fresh sign-in), and
    /// a 401 from either isn't refreshed.
    private static func isAuthEndpoint(_ path: String) -> Bool {
        path.hasSuffix("/auth/refresh") || path.hasSuffix("/auth/login")
    }

    func shouldAttemptRefresh(path: String) -> Bool {
        !Self.isAuthEndpoint(path)
    }
}

extension URLComponents {
    /// Servers read a bare `+` in a query as a space, and `queryItems` leaves
    /// one as it is. Only for a query Vivid built, where a `+` is always the
    /// character itself: a space is already `%20`.
    mutating func escapePlusSigns() {
        percentEncodedQuery = percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }

    /// `queryItems` for an address a server sent, reading a bare `+` as the
    /// space the server meant, so building the query again keeps its meaning.
    var serverQueryItems: [URLQueryItem]? {
        var components = self
        components.percentEncodedQuery = percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
        return components.queryItems
    }
}

/// Wraps an `any Encodable` body for `JSONEncoder`, which needs a concrete type.
private struct AnyEncodable: Encodable {
    private let wrapped: any Encodable

    init(_ wrapped: any Encodable) {
        self.wrapped = wrapped
    }

    func encode(to encoder: Encoder) throws {
        try wrapped.encode(to: encoder)
    }
}
