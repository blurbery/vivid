import Foundation

// MARK: - Optional Silo v2 requests

/// The body of an optional Silo v2 request, with the server it came from so
/// a root-relative URL in it can be resolved.
struct OptionalSiloV2Response: Sendable {
    let data: Data
    let serverURL: String
}

extension HTTPClient {
    /// A signed request straight to a Silo v2 route (`path` starts with
    /// `/api/v2/`, so it skips the v1 mapping) for an optional feature such
    /// as theme music. It carries the same account, profile and device
    /// headers, dispatch gate and diagnostics as an ordinary request, but
    /// unless `refreshesSession` is set a 401 never starts a token refresh:
    /// it's retried once only if another request has already stored a newer
    /// token for the same identity, and otherwise comes back as
    /// `HTTPError.http`. So an optional route that a proxy or an older server
    /// refuses can't rotate the tokens or expire the session. Nil, with nothing sent, when the active account isn't Silo,
    /// has no access token, or its server answered that it doesn't speak
    /// v2; a discovery probe that gets no answer throws instead. `quietStatuses`
    /// are logged as expected rather than as errors.
    ///
    /// `refreshesSession` is for a route the server has already said it
    /// serves, called because the person asked for it (such as a media
    /// request search): its 401 then renews the session once, as an ordinary
    /// request's does, and is sent again.
    func optionalSiloV2Request(
        method: String,
        path: String,
        query: [String: String] = [:],
        body: Data? = nil,
        quietStatuses: Set<Int> = [],
        refreshesSession: Bool = false,
        expectedAuth: CapturedOrdinaryRequestAuth? = nil
    ) async throws -> OptionalSiloV2Response? {
        guard path.hasPrefix("/api/v2/") else { throw HTTPError.invalidURL(path) }
        let dispatchRevision = try captureRequestDispatchRevision()
        let auth = await tokenStore.captureOrdinaryRequestAuth()
        if let expectedAuth, auth?.isSameSignIn(as: expectedAuth) != true { throw HTTPError.requestIdentityChanged }
        guard let auth, auth.accessToken != nil, MediaServerProvider.forServerID(auth.account.serverId) == .silo else { return nil }
        let serverURL = auth.account.serverURL
        // The same probe URL ordinary requests derive, so the cached answer
        // is shared. A probe that fails throws, so the caller can tell "no
        // answer" from a server that really is v1.
        guard let probe = try buildRequest(serverUrl: serverURL, method: "GET", path: "/api/v1/", query: [:], body: nil).url
        else { return nil }
        let usesV2: Bool
        do {
            usesV2 = try await discoversV2(for: probe)
        } catch let error as URLError {
            throw HTTPError.network(underlying: error)
        }
        guard usesV2 else { return nil }

        func signed(_ auth: CapturedOrdinaryRequestAuth) throws -> URLRequest {
            var request = try buildRequest(serverUrl: serverURL, method: method, path: path, query: query, body: nil)
            if let body {
                request.httpBody = body
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            attachOrdinaryAuthHeaders(&request, auth: auth)
            return request
        }

        var (data, response) = try await perform(request: try signed(auth), dispatchRevision: dispatchRevision, reportReachability: false)
        if response.statusCode == 401,
           let current = await tokenStore.currentOrdinaryRequestAuth(matchingIdentityOf: auth),
           current.accessToken != nil, current.accessToken != auth.accessToken {
            (data, response) = try await perform(request: try signed(current), dispatchRevision: dispatchRevision, reportReachability: false)
        } else if response.statusCode == 401, refreshesSession,
                  let renewed = await refreshTokens(expected: auth, dispatchRevision: dispatchRevision) {
            (data, response) = try await perform(request: try signed(renewed), dispatchRevision: dispatchRevision, reportReachability: false)
        }
        try ensureSuccess(data, response, method: method, quietStatuses: quietStatuses)
        return OptionalSiloV2Response(data: data, serverURL: serverURL)
    }
}

extension HTTPClient {
    /// A Silo v2 request for Silo's direct connections, which read the answer
    /// themselves: any status comes back with its headers and body instead of
    /// throwing, so `Retry-After`, an `ETag` and a problem code can be read,
    /// and nothing is logged as an error here. Otherwise it is sent like
    /// `optionalSiloV2Request`: the same headers, dispatch gate and v2 check,
    /// and a 401 never starts a token refresh (it's retried once only with a
    /// newer token another request already stored). Nil, with nothing sent,
    /// when the active account isn't Silo, has no access token, or its server
    /// doesn't speak v2.
    ///
    /// `expected` pins the request to one account and viewing profile: when
    /// the signed-in account or profile is no longer that one the request is
    /// never sent and `HTTPError.requestIdentityChanged` is thrown, so work
    /// started for one account can't be carried out as another.
    ///
    /// It is kept apart from `optionalSiloV2Request`, which it leaves
    /// unchanged.
    func optionalSiloV2Exchange(
        method: String,
        path: String,
        query: [String: String] = [:],
        body: Data? = nil,
        headers: [String: String] = [:],
        expected: (account: RefreshAccountIdentity, profileId: String)? = nil
    ) async throws -> HTTPRawResponse? {
        guard path.hasPrefix("/api/v2/") else { throw HTTPError.invalidURL(path) }
        let dispatchRevision = try captureRequestDispatchRevision()
        guard let auth = await tokenStore.captureOrdinaryRequestAuth(), auth.accessToken != nil,
              MediaServerProvider.forServerID(auth.account.serverId) == .silo
        else { return nil }
        if let expected, auth.account != expected.account || auth.profileId != expected.profileId {
            throw HTTPError.requestIdentityChanged
        }
        let serverURL = auth.account.serverURL
        guard let probe = try buildRequest(serverUrl: serverURL, method: "GET", path: "/api/v1/", query: [:], body: nil).url
        else { return nil }
        let usesV2: Bool
        do {
            usesV2 = try await discoversV2(for: probe)
        } catch let error as URLError {
            throw HTTPError.network(underlying: error)
        }
        guard usesV2 else { return nil }

        func signed(_ auth: CapturedOrdinaryRequestAuth) throws -> URLRequest {
            var request = try buildRequest(serverUrl: serverURL, method: method, path: path, query: query, body: nil)
            if let body {
                request.httpBody = body
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            for (field, value) in headers {
                request.setValue(value, forHTTPHeaderField: field)
            }
            attachOrdinaryAuthHeaders(&request, auth: auth)
            return request
        }

        var (data, response) = try await perform(request: try signed(auth), dispatchRevision: dispatchRevision, reportReachability: false)
        if response.statusCode == 401,
           let current = await tokenStore.currentOrdinaryRequestAuth(matchingIdentityOf: auth),
           current.accessToken != nil, current.accessToken != auth.accessToken {
            (data, response) = try await perform(request: try signed(current), dispatchRevision: dispatchRevision, reportReachability: false)
        }
        return HTTPRawResponse(data: data, statusCode: response.statusCode, headers: response.allHeaderFields)
    }
}
