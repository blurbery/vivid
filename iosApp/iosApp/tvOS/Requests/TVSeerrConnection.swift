#if os(tvOS) || os(iOS)
import Foundation
import CryptoKit

/// A saved Seerr login. Kept in Keychain as JSON, so the property names
/// are the stored keys.
struct TVSeerrConfiguration: Codable {
    var id = UUID()
    let url: String
    let username: String
    let password: String
}

struct TVSeerrError: LocalizedError {
    let message: String
    /// Seerr refused to cancel a request, so what My Requests shows for it
    /// is out of date.
    var refusesCancel = false
    var errorDescription: String? { message }
}

/// Seerr gets its own session and cookie jar per account, never the media
/// server's session or headers, and redirects are never followed.
private final class TVSeerrRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Talks to one Seerr instance with one login. It signs in on first use
/// and once more when the session has expired.
actor TVSeerrClient {
    private let configuration: TVSeerrConfiguration
    private let baseURL: URL
    private let session: URLSession
    private var permissions = 0
    private var signedIn = false
    /// The signed-in user's Seerr ID, from the login reply or `auth/me`.
    private var userID: Int?
    /// Titles and artwork already looked up for My Requests, by detail path.
    private var titles: [String: SeerrTitle] = [:]

    /// The most requests one My Requests page asks for, which also bounds
    /// the title lookups a page can start.
    static let myRequestsPageSize = 20
    private static let concurrentTitleLookups = 4
    /// How many looked-up titles are remembered before older ones go.
    private let titleCacheLimit: Int

    /// The address as typed, trimmed: http or https with a host, and no
    /// login, query or fragment.
    static func validatedURL(_ text: String) throws -> URL {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw TVSeerrError(message: String(localized: "Enter a complete Seerr URL, including https:// or http://."))
        }
        return url
    }

    init(
        configuration: TVSeerrConfiguration, sessionConfiguration: URLSessionConfiguration = .ephemeral,
        titleCacheLimit: Int = 300
    ) throws {
        self.configuration = configuration
        self.titleCacheLimit = titleCacheLimit
        baseURL = try Self.validatedURL(configuration.url)
        let options = sessionConfiguration
        options.timeoutIntervalForRequest = 20
        options.timeoutIntervalForResource = 30
        options.urlCache = nil
        session = URLSession(configuration: options, delegate: TVSeerrRedirectPolicy(), delegateQueue: nil)
    }

    // MARK: Signing in

    /// An address with an @ is a local Seerr account; anything else is a
    /// user Seerr imported from Jellyfin or Emby.
    func authenticate() async throws {
        let isLocal = configuration.username.contains("@")
        let body = [isLocal ? "email" : "username": configuration.username, "password": configuration.password]
        let (data, status) = try await send(isLocal ? "auth/local" : "auth/jellyfin", body: body)
        let user = try JSONDecoder().decode(SeerrUser.self, from: checked(data, status: status))
        permissions = user.permissions
        userID = user.id
        signedIn = true
    }

    // MARK: Requests

    func search(_ query: String) async throws -> RequestMediaPage {
        let page: SeerrPage = try await request("search", query: [
            URLQueryItem(name: "query", value: query), URLQueryItem(name: "page", value: "1"),
        ])
        return RequestMediaPage(
            page: page.page, totalPages: page.totalPages, totalResults: page.totalResults,
            results: page.results.compactMap { item in
                guard let type = item.type else { return nil }
                return RequestMediaResult(
                    mediaType: type, tmdbId: item.id, title: item.displayTitle,
                    year: item.year, overview: item.overview,
                    posterPath: item.posterPath, backdropPath: item.backdropPath,
                    releaseDate: item.date, voteAverage: item.voteAverage,
                    availability: Self.availability(item.mediaInfo), libraryContentId: nil,
                    request: state(item.mediaInfo, type: type))
            })
    }

    func detail(type: RequestMediaType, id: Int) async throws -> RequestMediaDetail {
        let item: SeerrItem = try await request("\(Self.path(type))/\(id)")
        let seasons = type == .series ? Self.seasons(item) : nil
        let requestState = stateAllowingMoreSeasons(
            state(item.mediaInfo, type: type), info: item.mediaInfo, seasons: seasons)
        return RequestMediaDetail(
            mediaType: type, tmdbId: id,
            imdbId: item.externalIds?.imdbId, tvdbId: item.externalIds?.tvdbId,
            title: item.displayTitle, tagline: item.tagline, overview: item.overview,
            posterPath: item.posterPath, backdropPath: item.backdropPath,
            releaseDate: item.date, year: item.year,
            runtime: item.runtime ?? item.episodeRunTime?.first,
            genres: item.genres?.map(\.name),
            voteAverage: item.voteAverage, voteCount: item.voteCount, contentRating: nil,
            // Specials (season 0) aren't counted.
            numberOfSeasons: item.seasons?.filter { $0.seasonNumber != 0 }.count,
            numberOfEpisodes: item.numberOfEpisodes,
            networks: item.networks?.map(\.name),
            cast: item.credits?.cast?.compactMap { member in
                member.name.map {
                    RequestCastMember(
                        name: $0, character: member.character, profilePath: member.profilePath, order: member.order)
                }
            },
            director: item.credits?.names(jobs: ["director"]).first,
            writers: item.credits?.names(jobs: ["writer", "screenplay", "story"]),
            creators: item.createdBy?.map(\.name), recommendations: nil,
            availability: Self.availability(item.mediaInfo), libraryContentId: nil,
            request: requestState,
            seasons: seasons)
    }

    /// A series whose open request covers only some seasons can still be
    /// asked for the rest, so its page keeps the request button and marks
    /// the seasons already asked for. Seerr takes a further request for
    /// other seasons while one is open.
    private func stateAllowingMoreSeasons(
        _ state: RequestState, info: SeerrMediaInfo?, seasons: [RequestMediaSeason]?
    ) -> RequestState {
        // Apple TV has no season choice to show which seasons are already
        // asked for, so there the open request keeps its state.
        #if os(tvOS)
        return state
        #else
        guard state.status != nil, !state.requestable,
              seasons?.contains(where: \.requested) == true, seasons?.contains(where: \.isRequestable) == true,
              permissions & SeerrPermission.requests(for: .series) != 0,
              info?.status != SeerrMediaInfo.blocked, info?.status != SeerrMediaInfo.available else { return state }
        return RequestState(status: nil, requestable: true, reason: nil, requestId: nil)
        #endif
    }

    /// The regular seasons, with what Seerr knows of each: in the library
    /// whole or in part, and covered by a standard request still open.
    private static func seasons(_ item: SeerrItem) -> [RequestMediaSeason]? {
        guard let listed = item.seasons?.filter({ $0.seasonNumber != 0 }), !listed.isEmpty else { return nil }
        let info = item.mediaInfo
        let open = (info?.requests ?? [])
            .filter { ($0.status == SeerrRequest.pending || $0.status == SeerrRequest.approved) && $0.is4k != true }
        let requested = Set(open.flatMap { $0.seasons ?? [] }.map(\.seasonNumber))
        let approved = Set(open.filter { $0.status == SeerrRequest.approved }
            .flatMap { $0.seasons ?? [] }.map(\.seasonNumber))
        return listed.map { season in
            let status = info?.seasons?.first { $0.seasonNumber == season.seasonNumber }?.status
            let availability: RequestSeasonAvailability = switch status {
            case SeerrMediaInfo.available: .available
            case SeerrMediaInfo.partlyAvailable: .partial
            default: .missing
            }
            // A season Seerr has pending or processing is asked for even
            // when the request isn't listed, as another user's isn't.
            let isRequested = requested.contains(season.seasonNumber)
                || status == SeerrMediaInfo.pending || status == SeerrMediaInfo.processing
            let isApproved = approved.contains(season.seasonNumber) || status == SeerrMediaInfo.processing
            return RequestMediaSeason(
                seasonNumber: season.seasonNumber, name: season.name, episodeCount: season.episodeCount,
                airDate: season.airDate, availability: availability,
                requested: isRequested,
                // Seerr takes a request only for a season it has none of.
                requestable: availability == .missing && !isRequested && status != SeerrMediaInfo.blocked,
                requestApproved: isRequested ? isApproved : nil)
        }
    }

    /// Always a standard (not 4K) request. A series request names its
    /// seasons, or asks for them all.
    func create(_ input: CreateRequestInput) async throws -> MediaRequest {
        var body: [String: Any] = ["mediaType": Self.path(input.mediaType), "mediaId": input.tmdbId, "is4k": false]
        if input.mediaType == .series { body["seasons"] = input.seasons ?? "all" }
        let result: SeerrRequest = try await request("request", body: body)
        return MediaRequest(
            id: String(result.id), mediaType: input.mediaType, tmdbId: input.tmdbId,
            title: input.title, year: input.year, overview: input.overview,
            posterPath: input.posterPath, backdropPath: input.backdropPath,
            status: result.status == SeerrRequest.pending ? .pending : .approved,
            outcome: .active, targets: nil, libraryContentId: nil, lastError: nil,
            createdAt: Date(), updatedAt: Date(), completedAt: nil)
    }

    // MARK: My Requests

    /// The signed-in user's own requests, newest first, starting `skip` in.
    /// The login is this person's own Seerr account (a session cookie, never
    /// an API key), so "my" is that account. Seerr's list has no titles or
    /// artwork, so each title on the page is looked up once and remembered.
    func myRequests(skip: Int = 0) async throws -> MyMediaRequestsPage {
        let user = try await currentUserID()
        let skip = max(skip, 0)
        let list: SeerrRequestList = try await request("user/\(user)/requests", query: [
            URLQueryItem(name: "take", value: String(Self.myRequestsPageSize)),
            URLQueryItem(name: "skip", value: String(skip)),
        ])
        // A server that ignores `take` still gets one page's worth of
        // lookups; the rest come with the next page.
        let results = Array(list.results.prefix(Self.myRequestsPageSize))
        await resolveTitles(for: results.compactMap(\.titlePath))
        // A page cut short by cancellation is never returned half-titled.
        try Task.checkCancellation()
        let next = skip + results.count
        return MyMediaRequestsPage(
            requests: results.compactMap { record($0, user: user) },
            nextCursor: !results.isEmpty && next < (list.pageInfo?.results ?? 0) ? String(next) : nil
        )
    }

    /// Deletes a request, which is how Seerr cancels one. Seerr allows it
    /// for the requester while the request is pending. It answers 401 both
    /// for an expired session and for a request this account may not
    /// delete, so a 401 signs in once more before it counts as a refusal. A
    /// request that is already gone counts as cancelled.
    func cancel(requestID: String) async throws {
        guard let id = Int(requestID), id > 0 else {
            throw TVSeerrError(message: String(localized: "Seerr returned an invalid response."))
        }
        if !signedIn { try await authenticate() }
        var (data, status) = try await send("request/\(id)", method: "DELETE")
        if status == 401 {
            signedIn = false
            try await authenticate()
            (data, status) = try await send("request/\(id)", method: "DELETE")
            if status == 401 {
                throw TVSeerrError(
                    message: String(localized: "Seerr doesn't allow this request to be cancelled."),
                    refusesCancel: true)
            }
        }
        if status == 404 { return }
        _ = try checked(data, status: status)
    }

    /// Seerr's request status and the title's media status as the shared
    /// request status and outcome. Request: 1 pending, 2 approved, 3
    /// declined, 4 failed, 5 completed. Media: 5 available.
    static func recordState(request: Int, media: Int?) -> (status: RequestStatus, outcome: RequestOutcome) {
        switch request {
        case SeerrRequest.pending: (.pending, .active)
        case SeerrRequest.declined: (.pending, .declined)
        case SeerrRequest.failed: (.approved, .failed)
        case SeerrRequest.completed: (.completed, .active)
        default: (media == SeerrMediaInfo.available ? .completed : .approved, .active)
        }
    }

    private func currentUserID() async throws -> Int {
        if !signedIn { try await authenticate() }
        if let userID { return userID }
        let me: SeerrUser = try await request("auth/me")
        guard let id = me.id else {
            throw TVSeerrError(message: String(localized: "Seerr returned an invalid response."))
        }
        userID = id
        return id
    }

    /// Looks up the titles not yet remembered, a few at a time. One that
    /// fails, or isn't reached before the task is cancelled, is left out
    /// (never remembered as missing) and asked for again with the next page
    /// that has it. When the cache is full, everything but this page's
    /// titles goes.
    private func resolveTitles(for paths: [String]) async {
        var seen = Set<String>()
        let missing = paths.filter { titles[$0] == nil && seen.insert($0).inserted }
        guard !missing.isEmpty, !Task.isCancelled else { return }
        let found = await withTaskGroup(of: (String, SeerrTitle?).self) { group -> [(String, SeerrTitle)] in
            var waiting = missing.makeIterator()
            var found: [(String, SeerrTitle)] = []
            for _ in 0..<Self.concurrentTitleLookups {
                guard let path = waiting.next() else { break }
                group.addTask { (path, await self.title(at: path)) }
            }
            for await (path, title) in group {
                if let title { found.append((path, title)) }
                if !Task.isCancelled, let path = waiting.next() {
                    group.addTask { (path, await self.title(at: path)) }
                }
            }
            return found
        }
        if titles.count + found.count > titleCacheLimit {
            let needed = Set(paths)
            titles = titles.filter { needed.contains($0.key) }
        }
        for (path, title) in found { titles[path] = title }
    }

    private func title(at path: String) async -> SeerrTitle? {
        let item: SeerrItem
        do { item = try await request(path) } catch { return nil }
        return SeerrTitle(
            title: item.displayTitle, year: item.year, overview: item.overview,
            posterPath: item.posterPath, backdropPath: item.backdropPath)
    }

    /// Nil for a request without a movie or series TMDb ID.
    private func record(_ item: SeerrRequest, user: Int) -> MyMediaRequest? {
        guard let type = item.mediaType, let tmdbId = item.media?.tmdbId, let path = item.titlePath else { return nil }
        let title = titles[path]
        let state = Self.recordState(
            request: item.status, media: item.is4k == true ? item.media?.status4k : item.media?.status)
        let created = Self.date(item.createdAt)
        let request = MediaRequest(
            id: String(item.id), mediaType: type, tmdbId: tmdbId,
            title: title?.title ?? String(localized: "Untitled"), year: title?.year, overview: title?.overview,
            posterPath: title?.posterPath, backdropPath: title?.backdropPath,
            status: state.status, outcome: state.outcome, targets: nil, libraryContentId: nil, lastError: nil,
            createdAt: created ?? Date(), updatedAt: Self.date(item.updatedAt) ?? created ?? Date(),
            completedAt: nil, seasons: item.seasons?.map(\.seasonNumber))
        return MyMediaRequest(
            request: request,
            canCancel: MyMediaRequest.canCancel(
                status: state.status, outcome: state.outcome, isOwn: item.requestedBy?.id == user),
            isOwn: item.requestedBy?.id == user, hasTitle: title != nil, requires4K: item.is4k == true)
    }

    /// Seerr's dates are ISO 8601, with or without milliseconds.
    private static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text))
    }

    // MARK: Mapping

    private static func path(_ type: RequestMediaType) -> String {
        type == .movie ? "movie" : "tv"
    }

    private static func availability(_ info: SeerrMediaInfo?) -> RequestAvailability {
        info?.status == SeerrMediaInfo.available ? .available : .missing
    }

    /// The title's standard request, and whether this account may request
    /// it. 4K requests are ignored.
    private func state(_ info: SeerrMediaInfo?, type: RequestMediaType) -> RequestState {
        let active = info?.requests?.first {
            ($0.status == SeerrRequest.pending || $0.status == SeerrRequest.approved) && $0.is4k != true
        }
        let status: RequestStatus?
        if let active {
            status = active.status == SeerrRequest.pending ? .pending : .approved
        } else if info?.status == SeerrMediaInfo.pending {
            status = .pending
        } else if info?.status == SeerrMediaInfo.processing {
            status = .approved
        } else {
            status = nil
        }
        let allowed = permissions & SeerrPermission.requests(for: type) != 0
        let blocked = info?.status == SeerrMediaInfo.blocked
        let requestable = allowed && !blocked && status == nil && info?.status != SeerrMediaInfo.available
        let reason: String? = blocked ? "blocked" : allowed ? nil : "permission_denied"
        return RequestState(status: status, requestable: requestable, reason: reason, requestId: active.map { String($0.id) })
    }

    // MARK: Transport

    /// Signs in first if needed, and once more if Seerr says the session
    /// has expired.
    private func request<T: Decodable>(_ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil) async throws -> T {
        if !signedIn { try await authenticate() }
        var (data, status) = try await send(path, query: query, body: body)
        if status == 401 {
            signedIn = false
            try await authenticate()
            (data, status) = try await send(path, query: query, body: body)
        }
        return try JSONDecoder().decode(T.self, from: checked(data, status: status))
    }

    /// RFC 3986's unreserved characters, which never need escaping.
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// Escapes everything else in a query item's plain name and value. Seerr
    /// refuses a search with a reserved character such as `:`, `,` or `!` in
    /// it, and `URLComponents.queryItems` leaves most of those as they are.
    private static func encoded(_ item: URLQueryItem) -> URLQueryItem {
        func escape(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "" }
        return URLQueryItem(name: escape(item.name), value: item.value.map(escape))
    }

    /// A GET, or a JSON POST when there's a body, unless `method` says otherwise.
    private func send(
        _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil, method: String? = nil
    ) async throws -> (Data, Int) {
        var components = URLComponents(url: baseURL.appendingPathComponent("api/v1/" + path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.percentEncodedQueryItems = query.map(Self.encoded) }
        var request = URLRequest(url: components.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        if let method { request.httpMethod = method }
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else {
            throw TVSeerrError(message: String(localized: "Seerr returned an invalid response."))
        }
        return (data, response.statusCode)
    }

    /// The body of a successful answer. A failure is described by its status
    /// only, never by the body, which can echo the submitted login.
    private func checked(_ data: Data, status: Int) throws -> Data {
        guard !(200..<300).contains(status) else { return data }
        let message: String
        switch status {
        case 301...399: message = String(localized: "Use the final Seerr URL; this address redirects elsewhere.")
        case 401: message = String(localized: "Seerr could not sign in. Check your username and password.")
        case 403: message = String(localized: "Seerr rejected the login or this account does not have permission.")
        case 409: message = String(localized: "This title has already been requested.")
        case 429: message = String(localized: "Seerr's request limit was reached. Try again later.")
        default: message = String(localized: "Seerr could not complete this request (\(status)). Check its connection and request settings.")
        }
        throw TVSeerrError(message: message)
    }
}

// MARK: - Seerr's API

/// Seerr's permission bits that allow standard requests.
private enum SeerrPermission {
    static let admin = 2
    static let request = 32
    static let requestMovie = 262_144
    static let requestTV = 524_288

    static func requests(for type: RequestMediaType) -> Int {
        admin | request | (type == .movie ? requestMovie : requestTV)
    }
}

private struct SeerrUser: Decodable {
    let id: Int?
    let permissions: Int
}

/// What My Requests shows of a title, looked up from its Seerr detail.
private struct SeerrTitle: Sendable {
    let title: String
    let year: Int?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
}

/// `GET /user/{id}/requests`.
private struct SeerrRequestList: Decodable {
    struct PageInfo: Decodable {
        /// How many requests the user has in all.
        let results: Int
    }

    let pageInfo: PageInfo?
    let results: [SeerrRequest]
}

private struct SeerrPage: Decodable {
    let page: Int
    let totalPages: Int
    let totalResults: Int
    let results: [SeerrItem]
}

private struct SeerrRequest: Decodable {
    static let pending = 1
    static let approved = 2
    static let declined = 3
    static let failed = 4
    static let completed = 5

    /// The title a listed request is for. Search results leave it out.
    struct Media: Decodable {
        let tmdbId: Int?
        let mediaType: String?
        let status: Int?
        let status4k: Int?
    }

    struct Requester: Decodable {
        let id: Int
    }

    struct Season: Decodable {
        let seasonNumber: Int
    }

    let id: Int
    let status: Int
    let is4k: Bool?
    let type: String?
    let media: Media?
    /// The seasons a series request covers.
    let seasons: [Season]?
    let requestedBy: Requester?
    let createdAt: String?
    let updatedAt: String?

    var mediaType: RequestMediaType? {
        switch media?.mediaType ?? type {
        case "movie": .movie
        case "tv": .series
        default: nil
        }
    }

    /// The title's detail route, such as `movie/603`.
    var titlePath: String? {
        guard let mediaType, let tmdbId = media?.tmdbId else { return nil }
        return "\(mediaType == .movie ? "movie" : "tv")/\(tmdbId)"
    }
}

private struct SeerrMediaInfo: Decodable {
    static let pending = 2
    static let processing = 3
    static let partlyAvailable = 4
    static let available = 5
    static let blocked = 6

    struct Season: Decodable {
        let seasonNumber: Int
        let status: Int?
    }

    let status: Int
    let requests: [SeerrRequest]?
    let seasons: [Season]?
}

private struct SeerrName: Decodable {
    let name: String
}

private struct SeerrSeason: Decodable {
    let seasonNumber: Int
    let name: String?
    let episodeCount: Int?
    let airDate: String?
}

private struct SeerrExternalIDs: Decodable {
    let imdbId: String?
    let tvdbId: Int?
}

/// A movie or series from search or detail. Movies have a title and a
/// release date, series a name and a first air date.
private struct SeerrItem: Decodable {
    let id: Int
    let mediaType: String?
    let title: String?
    let name: String?
    let tagline: String?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let releaseDate: String?
    let firstAirDate: String?
    let voteAverage: Double?
    let voteCount: Int?
    let runtime: Int?
    let episodeRunTime: [Int]?
    let numberOfEpisodes: Int?
    let seasons: [SeerrSeason]?
    let genres: [SeerrName]?
    let networks: [SeerrName]?
    let createdBy: [SeerrName]?
    let externalIds: SeerrExternalIDs?
    let mediaInfo: SeerrMediaInfo?
    /// On a movie or series, not on a search result.
    let credits: SeerrCredits?

    /// People and anything else that isn't a movie or series is nil.
    var type: RequestMediaType? {
        switch mediaType {
        case "movie": .movie
        case "tv": .series
        default: nil
        }
    }
    var displayTitle: String { title ?? name ?? String(localized: "Untitled") }
    var date: String? { releaseDate ?? firstAirDate }
    var year: Int? { date.flatMap { Int($0.prefix(4)) } }
}

private struct SeerrCredits: Decodable {
    struct Cast: Decodable {
        let name: String?
        let character: String?
        let profilePath: String?
        let order: Int?
    }

    struct Crew: Decodable {
        let name: String?
        let job: String?
    }

    let cast: [Cast]?
    let crew: [Crew]?

    /// The crew with one of these jobs, in lower case, each named once.
    func names(jobs: Set<String>) -> [String] {
        var names: [String] = []
        for member in crew ?? [] {
            guard let name = member.name, let job = member.job?.lowercased(), jobs.contains(job),
                  !names.contains(name) else { continue }
            names.append(name)
        }
        return names
    }
}

// MARK: - Saved connection

/// The Seerr connection for the active server account and profile.
///
/// It's kept in Keychain under the account's vault key, so it syncs with
/// the person's other devices. A connection saved by an earlier version
/// under a key of its own is moved across the first time it's read.
@Observable @MainActor
final class TVSeerrConnectionStore {
    static let shared = TVSeerrConnectionStore()

    private var revision = 0
    private let keychain = SharedKeychain(audience: .currentUser)
    private var clients: [UUID: TVSeerrClient] = [:]

    private var accountContext: String {
        #if os(tvOS)
        TVSavedAccountStore.shared.activeID ?? ""
        #else
        AuthService.shared.profileId ?? ""
        #endif
    }

    /// The server, account and profile, hashed.
    private var scope: String {
        let parts = [ServerRegistry.shared.activeServerId ?? "", accountContext, AuthService.shared.profileId ?? ""]
        return SHA256.hash(data: Data(parts.joined(separator: "\u{0}").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The Keychain key, moving a connection saved under the old key first.
    private var key: String {
        let legacy = "vivid.seerr.\(scope)"
        guard let canonical = VividCloudPreferences.activeCredentialKey("seerr") else { return legacy }
        Self.migrate(legacy: legacy, canonical: canonical, keychain: keychain)
        return canonical
    }

    static func migrate(legacy: String, canonical: String, keychain: SharedKeychain) {
        // Only when the new key is known to be empty: one that can't be read
        // right now must not be replaced by the older copy.
        if case .some(.none) = try? keychain.getChecked(canonical),
           let value = keychain.get(legacy), keychain.set(value, for: canonical) {
            _ = keychain.delete(legacy)
        }
    }

    /// Nil without a matching saved account, so nothing is read for a
    /// server or profile the connection doesn't belong to.
    var configuration: TVSeerrConfiguration? {
        _ = revision
        guard VividCloudPreferences.matchingActiveAccount != nil,
              let string = PendingCredentialDeletions(keychain: keychain).usable(key),
              let data = string.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(TVSeerrConfiguration.self, from: data)
    }

    /// Changes whenever the account, profile or saved connection does, so
    /// an answer that arrives after a change is dropped.
    var identity: String { "\(scope):\(configuration?.id.uuidString ?? "none")" }
    var isConfigured: Bool { configuration != nil }

    /// The vault brought in a change from another device.
    func cloudPreferencesChanged() {
        clients.removeAll()
        revision += 1
    }

    /// Signs in before saving. A blank password keeps the saved one when the
    /// address and username are unchanged.
    func connect(url: String, username: String, password: String) async throws {
        guard VividCloudPreferences.matchingActiveAccount != nil else { throw CancellationError() }
        let start = identity
        let cleanedURL = try TVSeerrClient.validatedURL(url).absoluteString
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = configuration
        let sameLogin = existing?.url == cleanedURL && existing?.username == username
        let password = password.isEmpty && sameLogin ? existing?.password ?? "" : password
        guard !username.isEmpty, !password.isEmpty else {
            throw TVSeerrError(message: String(localized: "Enter your Seerr username and password."))
        }
        let config = TVSeerrConfiguration(url: cleanedURL, username: username, password: password)
        let client = try TVSeerrClient(configuration: config)
        try await client.authenticate()
        guard start == identity else { throw CancellationError() }
        // Saved and recorded for the vault in one step, like the other
        // plugin credentials: sync never infers a change from what it reads.
        guard let value = String(data: try JSONEncoder().encode(config), encoding: .utf8),
              (try? VividCloudPreferences.shared.setPluginCredential(value, for: key)) != nil else {
            throw TVSeerrError(message: String(localized: "Couldn't securely save this connection."))
        }
        clients = [config.id: client]
        revision += 1
    }

    func disconnect() throws {
        guard VividCloudPreferences.matchingActiveAccount != nil else { throw CancellationError() }
        guard (try? VividCloudPreferences.shared.setPluginCredential(nil, for: key)) != nil else {
            throw TVSeerrError(message: String(localized: "Couldn't remove the saved connection."))
        }
        clients.removeAll()
        revision += 1
    }

    func search(_ query: String) async throws -> RequestMediaPage {
        try await current { try await $0.search(query) }
    }

    func detail(type: RequestMediaType, id: Int) async throws -> RequestMediaDetail {
        try await current { try await $0.detail(type: type, id: id) }
    }

    func create(_ input: CreateRequestInput) async throws -> MediaRequest {
        try await current { try await $0.create(input) }
    }

    /// The signed-in Seerr user's own requests, newest first.
    func myRequests(skip: Int = 0) async throws -> MyMediaRequestsPage {
        try await current { try await $0.myRequests(skip: skip) }
    }

    /// Cancels one of the Seerr user's own pending requests.
    func cancel(requestID: String) async throws {
        try await current { try await $0.cancel(requestID: requestID) }
    }

    /// Runs a call on the saved connection's client, dropping the answer if
    /// the account, profile or connection changed meanwhile.
    private func current<T>(_ call: (TVSeerrClient) async throws -> T) async throws -> T {
        let start = identity
        let result = try await call(client())
        guard start == identity else { throw CancellationError() }
        return result
    }

    /// One client per saved connection, so its sign-in is reused.
    private func client() throws -> TVSeerrClient {
        guard let config = configuration else {
            throw TVSeerrError(message: String(localized: "Configure Seerr in Settings to request titles."))
        }
        if let cached = clients[config.id] { return cached }
        let client = try TVSeerrClient(configuration: config)
        clients = [config.id: client]
        return client
    }
}
#endif
