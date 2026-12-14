import Foundation

/// Silo's own media requests (`/api/v2/requests`). Every call goes through
/// `optionalSiloV2Request`, so it's nil, with nothing sent, when the account
/// isn't Silo or its server doesn't speak v2. Older v1-only Silo servers
/// therefore have no requests in Vivid. The status check never renews the
/// session; search, detail, create, My Requests and cancel run only after it
/// said requests are on, so their 401 renews it once like an ordinary request.
extension VividAPI {
    /// Whether requests are on for this server, account and profile. A
    /// server without the feature answers 404.
    func siloRequestsStatus() async throws -> SiloRequestsStatus? {
        try await siloRequests(method: "GET", path: "/api/v2/requests/status", quietStatuses: [401, 403, 404], refreshesSession: false)
    }

    /// Titles matching `query`, each with its availability on this server
    /// and the viewer's request state.
    func siloRequestsSearch(_ query: String, mediaType: RequestMediaType) async throws -> RequestMediaPage? {
        let type: RequestMediaType = mediaType == .movie || mediaType == .series ? mediaType : .all
        return try await siloRequests(
            method: "GET", path: "/api/v2/requests/search",
            query: ["q": query, "media_type": type.rawValue, "page": "1"]
        )
    }

    func siloRequestDetail(type: RequestMediaType, tmdbId: Int) async throws -> RequestMediaDetail? {
        guard type == .movie || type == .series else { throw HTTPError.invalidURL(type.rawValue) }
        return try await siloRequests(method: "GET", path: "/api/v2/requests/detail/\(type.rawValue)/\(tmdbId)")
    }

    /// A series request that names no seasons asks Silo for every aired
    /// season the library doesn't have yet.
    func siloCreateRequest(_ input: CreateRequestInput) async throws -> MediaRequest? {
        let body: Data
        do {
            body = try SiloRequestsCoding.encoder.encode(input)
        } catch {
            throw HTTPError.encodingFailed(underlying: error)
        }
        return try await siloRequests(method: "POST", path: "/api/v2/requests", body: body)
    }

    /// The signed-in account's requests, newest first, one page at a time.
    /// `cursor` is the last page's `next_cursor`; Silo sends at most 50.
    func siloMyRequests(cursor: String? = nil, limit: Int = 50) async throws -> SiloMyRequestsPage? {
        var query = ["limit": String(min(max(limit, 1), 50))]
        if let cursor, !cursor.isEmpty { query["cursor"] = cursor }
        return try await siloRequests(method: "GET", path: "/api/v2/requests/mine", query: query)
    }

    /// Withdraws one of the account's own requests. Silo allows it only
    /// until the request has been sent on, and answers 409 afterwards.
    func siloCancelRequest(id: String, reason: String? = nil) async throws -> MediaRequest? {
        guard let path = Self.siloCancelRequestPath(id: id) else { throw HTTPError.invalidURL(id) }
        let body: Data
        do {
            body = try SiloRequestsCoding.encoder.encode(CancelRequestInput(reason: reason))
        } catch {
            throw HTTPError.encodingFailed(underlying: error)
        }
        return try await siloRequests(method: "POST", path: path, body: body)
    }

    /// The cancel route for a request ID, which is opaque, so it's escaped
    /// as one path segment. Nil for an empty ID and for `.` and `..`, which
    /// a URL resolves to another route.
    static func siloCancelRequestPath(id: String) -> String? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/%")
        guard !id.isEmpty, id != ".", id != "..", let segment = id.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return "/api/v2/requests/\(segment)/cancel"
    }

    private func siloRequests<T: Decodable>(
        method: String,
        path: String,
        query: [String: String] = [:],
        body: Data? = nil,
        quietStatuses: Set<Int> = [],
        refreshesSession: Bool = true
    ) async throws -> T? {
        guard let response = try await http.optionalSiloV2Request(
            method: method, path: path, query: query, body: body,
            quietStatuses: quietStatuses, refreshesSession: refreshesSession
        ) else { return nil }
        do {
            return try SiloRequestsCoding.decoder.decode(T.self, from: response.data)
        } catch {
            throw HTTPError.decodingFailed(type: String(describing: T.self), underlying: error)
        }
    }
}

/// Silo's v2 request bodies use snake_case keys and RFC 3339 dates with
/// milliseconds, the same as the rest of its API.
enum SiloRequestsCoding {
    static let decoder = HTTPClient.makeJSONDecoder()

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }()
}
