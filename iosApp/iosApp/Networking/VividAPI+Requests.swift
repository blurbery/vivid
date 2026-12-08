import Foundation

/// Silo's own media requests (`/api/v2/requests`). Every call goes through
/// `optionalSiloV2Request`, so it's nil, with nothing sent, when the account
/// isn't Silo or its server doesn't speak v2. Older v1-only Silo servers
/// therefore have no requests in Vivid. The status check never renews the
/// session; search, detail and create run only after it said requests are
/// on, so their 401 renews it once like an ordinary request.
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

    /// A series request names no seasons, so Silo asks for every aired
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
