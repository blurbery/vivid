import Foundation

extension HTTPClient {
    // MARK: - Emby and Jellyfin

    /// Answers an Emby or Jellyfin account's request from its adapter. The
    /// connection must still be exactly the captured sign-in, and an
    /// explicit `X-Profile-Id` must be its user.
    ///
    /// With `expecting`, a route the adapter maps directly answers
    /// ``AuthorisedReply/typed(_:)`` with that model, skipping the JSON round
    /// trip. Otherwise the reply is a 200 with the adapter's JSON.
    func routeToNativeAdapter(
        method: String,
        path: String,
        serverUrl: String,
        capturedAuth: CapturedOrdinaryRequestAuth?,
        additionalHeaders: [String: String],
        expecting: Any.Type? = nil,
        makeRequest: @Sendable (String) throws -> URLRequest
    ) async throws -> AuthorisedReply {
        let explicitProfile = additionalHeaders.first { $0.key.lowercased() == "x-profile-id" }?.value
        let route: (_ query: [String: String], _ body: Any?) async throws -> MediaServerAnswer
        let outgoing: URLRequest
        if MediaServerProvider.forServerID(capturedAuth?.account.serverId) == .jellyfin {
            let connection = try await JellyfinConnection.current()
            guard connection.identity == capturedAuth else { throw HTTPError.requestIdentityChanged }
            if let explicitProfile, explicitProfile != connection.identity?.profileId { throw HTTPError.requestIdentityChanged }
            outgoing = try makeRequest(serverUrl)
            route = { query, body in
                let result = try await JellyfinAdapter(connection: connection)
                    .answer(method: method, path: path, query: query, body: body, expecting: expecting)
                try await connection.validate()
                return result
            }
        } else {
            let connection = try await EmbyConnection.current()
            guard connection.identity == capturedAuth else { throw HTTPError.requestIdentityChanged }
            if let explicitProfile, explicitProfile != connection.identity?.profileId { throw HTTPError.requestIdentityChanged }
            outgoing = try makeRequest(serverUrl)
            route = { query, body in
                let result = try await EmbyAdapter(connection: connection)
                    .answer(method: method, path: path, query: query, body: body, expecting: expecting)
                try await connection.validate()
                return result
            }
        }
        let items = URLComponents(url: outgoing.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }) { _, last in last }
        let body = try outgoing.httpBody.map { try JSONSerialization.jsonObject(with: $0) }
        switch try await route(query, body) {
        case .typed(let value):
            return .typed(value)
        case .json(let result):
            let data = try JSONSerialization.data(withJSONObject: result, options: [.fragmentsAllowed])
            return .data(data, HTTPURLResponse(url: outgoing.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    /// `routeToNativeAdapter` for a request with a captured identity, which
    /// must match the active connection's account and profile.
    func routeScopedToNativeAdapter(
        method: String,
        path: String,
        query: [String: String],
        body: Data?,
        identity: HTTPRequestIdentity
    ) async throws -> HTTPRawResponse {
        _ = try captureRequestDispatchRevision()
        let auth = try await tokenStore.captureRequestAuth(expected: identity)
        let result: Any
        if MediaServerProvider.forServerID(identity.serverId) == .jellyfin {
            let connection = try await JellyfinConnection.current()
            guard connection.identity?.account == auth.account, connection.identity?.profileId == auth.profileId else {
                throw HTTPError.requestIdentityChanged
            }
            let value = try body.map { try JSONSerialization.jsonObject(with: $0) }
            result = try await JellyfinAdapter(connection: connection).route(method: method, path: path, query: query, body: value)
            try await connection.validate()
        } else {
            let connection = try await EmbyConnection.current()
            guard connection.identity?.account == auth.account, connection.identity?.profileId == auth.profileId else {
                throw HTTPError.requestIdentityChanged
            }
            let value = try body.map { try JSONSerialization.jsonObject(with: $0) }
            result = try await EmbyAdapter(connection: connection).route(method: method, path: path, query: query, body: value)
            try await connection.validate()
        }
        return HTTPRawResponse(data: try JSONSerialization.data(withJSONObject: result, options: [.fragmentsAllowed]), statusCode: 200, headers: [:])
    }
}
