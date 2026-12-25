import Foundation

/// Vivid's Trakt app registration, from the `VIVID_TRAKT_CLIENT_ID` and
/// optional `VIVID_TRAKT_CLIENT_SECRET` build settings (set in the ignored
/// `Signing/Local.xcconfig`) through Info.plist. Trakt's current apps sign
/// people in with a client ID alone and get no secret; an older app's secret
/// is still sent when it's set. While the client ID is empty the plugin stays
/// hidden and sign-in and sync do nothing; removing a saved account still
/// deletes its stored Trakt data (`TraktSyncStore.forget`).
enum TraktApp {
    struct Credentials: Equatable, Sendable {
        let clientID: String
        let clientSecret: String?
    }

    static let credentials = parse(info: Bundle.main.infoDictionary ?? [:])
    static var clientID: String { credentials?.clientID ?? "" }
    static var clientSecret: String? { credentials?.clientSecret }
    static var isAvailable: Bool { credentials != nil }
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    /// Nil unless the client ID holds a usable value; the secret is kept only
    /// when it does too. An unset build setting arrives empty, and a value
    /// Xcode didn't expand is ignored.
    static func parse(info: [String: Any]) -> Credentials? {
        func value(_ key: String) -> String? {
            guard let raw = (info[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
                  !raw.contains("$("), raw.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { return nil }
            return raw
        }
        guard let id = value("VividTraktClientID") else { return nil }
        return Credentials(clientID: id, clientSecret: value("VividTraktClientSecret"))
    }
}

enum TraktFailure: LocalizedError, Equatable {
    case notConfigured, signInRequired, signInExpired, signInTimedOut, signInDenied
    case unauthorised, invalidResponse, rateLimited(retryAfter: TimeInterval?), accountLimit, locked
    case forbidden, unavailable, storage, noProfile, incomplete

    var errorDescription: String? {
        switch self {
        case .notConfigured: return String(localized: "Trakt isn’t available in this version of Vivid.")
        case .signInRequired, .unauthorised: return String(localized: "Sign in to Trakt to sync.")
        case .signInExpired: return String(localized: "Your Trakt sign-in has ended. Sign in again to keep syncing.")
        case .signInTimedOut: return String(localized: "The Trakt code expired. Sign in again to get a new one.")
        case .signInDenied: return String(localized: "Vivid wasn’t approved on Trakt. Sign in again to try once more.")
        case .invalidResponse: return String(localized: "Trakt returned an unreadable response. Sync will try again later.")
        case .rateLimited: return String(localized: "Trakt is busy. Sync will try again shortly.")
        case .accountLimit: return String(localized: "Your Trakt account has reached a list limit. Make room on Trakt or upgrade your Trakt account.")
        case .locked: return String(localized: "Your Trakt account is locked or deactivated. Check it on trakt.tv.")
        case .forbidden: return String(localized: "Trakt is refusing requests from Vivid. Sync will try again later.")
        case .unavailable: return String(localized: "Trakt is unavailable. Sync will try again later.")
        case .storage: return String(localized: "Vivid couldn’t save the Trakt sign-in securely.")
        case .noProfile: return String(localized: "Select a signed-in server account and viewing profile first.")
        case .incomplete: return String(localized: "Sync is incomplete. It will continue on the next check.")
        }
    }
}

struct TraktTokens: Codable, Equatable, Sendable {
    let accessToken: String
    /// Trakt replaces the refresh token on every refresh, so the new pair
    /// is saved before it's used.
    let refreshToken: String
    let expiresAt: Date
    /// Whose sign-in this is, so it's never used with another account's
    /// checkpoint. Nil in one saved before this was kept, which goes with
    /// the checkpoint beside it.
    var accountID: String?
}

struct TraktDeviceAuthorization: Sendable {
    let deviceCode: String
    let userCode: String
    let verificationURL: URL
    let expiresAt: Date
    let interval: TimeInterval
}

enum TraktTokenPoll: Equatable, Sendable {
    /// 400: not approved yet.
    case pending
    /// 429: polling too often.
    case slowDown
    /// 404: Trakt doesn't know the device code.
    case invalidCode
    /// 409: the code was already used.
    case alreadyUsed
    /// 410: the code expired.
    case expired
    /// 418: the person declined.
    case denied
    case approved(TraktTokens)
}

/// External IDs, normalised. Trakt matches these itself, so writes never
/// need a lookup first. Titles are never sent: a fuzzy title match could
/// mark the wrong item.
struct TraktIDs: Codable, Hashable, Sendable {
    var trakt: Int?
    var tmdb: Int?
    var imdb: String?
    var tvdb: Int?

    init(trakt: Int? = nil, tmdb: String? = nil, imdb: String? = nil, tvdb: String? = nil) {
        self.trakt = trakt.flatMap { $0 > 0 ? $0 : nil }
        self.tmdb = Self.number(tmdb)
        self.imdb = Self.imdbValue(imdb)
        self.tvdb = Self.number(tvdb)
    }

    init(json: [String: Any]?) {
        let json = json ?? [:]
        self.init(trakt: TraktClient.int(json["trakt"]),
                  tmdb: TraktClient.string(json["tmdb"]),
                  imdb: TraktClient.string(json["imdb"]),
                  tvdb: TraktClient.string(json["tvdb"]))
    }

    var hasExternal: Bool { tmdb != nil || imdb != nil || tvdb != nil }
    var isEmpty: Bool { trakt == nil && !hasExternal }

    /// Trakt takes its own, TMDb and TVDB IDs as numbers.
    var payload: [String: Any] {
        var result: [String: Any] = [:]
        if let trakt { result["trakt"] = trakt }
        if let tmdb { result["tmdb"] = tmdb }
        if let imdb { result["imdb"] = imdb }
        if let tvdb { result["tvdb"] = tvdb }
        return result
    }

    /// The same title: an equal Trakt ID, or at least one shared external
    /// ID with no contradicting one from the same provider.
    func matches(_ other: TraktIDs) -> Bool {
        if let trakt, let theirs = other.trakt { return trakt == theirs }
        var shared = false
        for (mine, theirs) in [(tmdb.map(String.init), other.tmdb.map(String.init)), (imdb, other.imdb),
                               (tvdb.map(String.init), other.tvdb.map(String.init))] {
            guard let mine, let theirs else { continue }
            guard mine == theirs else { return false }
            shared = true
        }
        return shared
    }

    private static func number(_ raw: String?) -> Int? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.allSatisfy(\.isASCII), let value = Int(raw), value > 0 else { return nil }
        return value
    }

    private static func imdbValue(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), value.hasPrefix("tt"),
              value.count > 2, value.dropFirst(2).allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return value
    }
}

enum TraktKind: String, Codable, Sendable { case movie, show }

/// One movie or show on the person's Trakt watchlist.
struct TraktWatchlistItem: Codable, Hashable, Sendable {
    let trakt: Int
    let kind: TraktKind
    var ids: TraktIDs
    var title: String
    var year: Int?

    /// Trakt numbers movies and shows separately, so the kind is part of the key.
    var key: String { Self.key(kind: kind, trakt: trakt) }
    static func key(kind: TraktKind, trakt: Int) -> String { "\(kind.rawValue):\(trakt)" }
}

/// The `/sync/last_activities` timestamps that show a watchlist change.
struct TraktActivities: Codable, Equatable, Sendable {
    var all: String?
    var watchlist: [String: String]

    init(all: String?, watchlist: [String: String]) {
        self.all = all
        self.watchlist = watchlist
    }

    init(json: Any?) throws {
        guard let object = json as? [String: Any] else { throw TraktFailure.invalidResponse }
        if let raw = object["all"], !(raw is NSNull) {
            guard let value = raw as? String else { throw TraktFailure.invalidResponse }
            all = value
        } else { all = nil }
        var stamps: [String: String] = [:]
        for (block, key) in [("movies", "watchlisted_at"), ("shows", "watchlisted_at"), ("watchlist", "updated_at")] {
            if let value = (object[block] as? [String: Any])?[key] as? String { stamps[block] = value }
        }
        watchlist = stamps
    }

    /// With no watchlist timestamps to compare, the watchlist is read every time.
    func watchlistMoved(since old: TraktActivities) -> Bool {
        watchlist.isEmpty || watchlist != old.watchlist
    }
}

/// A finished movie or episode, sent with the movie's or the show's IDs.
struct TraktHistoryEntry: Equatable, Sendable {
    let ids: TraktIDs
    let season: Int?
    let episode: Int?
    let watchedAt: String

    var isMovie: Bool { season == nil }

    var payload: [String: Any] {
        var item: [String: Any] = ["ids": ids.payload]
        if let season, let episode {
            item["seasons"] = [["number": season, "episodes": [["number": episode, "watched_at": watchedAt]]]]
        } else {
            item["watched_at"] = watchedAt
        }
        return item
    }
}

struct TraktListItem: Equatable, Sendable {
    let kind: TraktKind
    let ids: TraktIDs

    var payload: [String: Any] { ["ids": ids.payload] }
}

/// A write whose reply was lost after it may have reached Trakt.
struct TraktUncertainDelivery: Error {}

struct TraktHistoryResult: Equatable, Sendable {
    /// Entries Trakt didn't list as not found.
    var accepted: Set<Int>
    /// Accepted entries Trakt's counts don't account for. Trakt keeps every
    /// play it's sent, so these are reported, never sent again.
    var unconfirmed: Int
}

private final class TraktRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Separate transport: media-server credentials never enter Trakt requests.
/// Requests go one at a time with at least a second between writes, as
/// Trakt asks.
final class TraktClient: @unchecked Sendable {
    static let redirectURI = "urn:ietf:wg:oauth:2.0:oob"
    private let session: URLSession
    private let clientID: String
    private let clientSecret: String?
    private let lock = NSLock()
    private var lastPost = Date.distantPast

    init(configuration: URLSessionConfiguration = .ephemeral, clientID: String = TraktApp.clientID,
         clientSecret: String? = TraktApp.clientSecret) {
        self.clientID = clientID
        self.clientSecret = clientSecret.flatMap { $0.isEmpty ? nil : $0 }
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        session = URLSession(configuration: configuration, delegate: TraktRedirectPolicy(), delegateQueue: nil)
    }

    // MARK: Sign-in

    func requestDeviceCode() async throws -> TraktDeviceAuthorization {
        let (status, json, _) = try await send("/oauth/device/code", method: "POST", body: ["client_id": clientID])
        guard status != 401, status != 403 else { throw TraktFailure.notConfigured }
        guard (200..<300).contains(status) else { throw Self.failure(status: status, retryAfter: nil) }
        return try Self.parseDeviceAuthorization(json, now: Date())
    }

    func pollToken(deviceCode: String) async throws -> TraktTokenPoll {
        let (status, json, _) = try await send("/oauth/device/token", method: "POST",
                                               body: withSecret(["code": deviceCode, "client_id": clientID]))
        return try Self.parsePoll(status: status, json: json, now: Date())
    }

    func refresh(refreshToken: String) async throws -> TraktTokens {
        let (status, json, _) = try await send("/oauth/token", method: "POST",
                                               body: Self.refreshBody(refreshToken: refreshToken, clientID: clientID,
                                                                      clientSecret: clientSecret))
        switch status {
        case 200..<300: return try Self.parseTokens(json, now: Date())
        case 400, 401: throw TraktFailure.signInExpired
        default: throw Self.failure(status: status, retryAfter: nil)
        }
    }

    /// Ends the grant on Trakt. Best effort: the sign-in is already gone here.
    /// Best effort, and never skipped because the caller was cancelled, such
    /// as a sign-in the person cancelled after approving it.
    func revoke(token: String) async {
        await Task {
            _ = try? await self.send("/oauth/revoke", method: "POST",
                                     body: self.withSecret(["token": token, "client_id": self.clientID]))
        }.value
    }

    // MARK: Reads

    /// A stable identity for the Trakt account, to notice a different
    /// account signing in on the same profile.
    func accountID(token: String) async throws -> String {
        let (json, _) = try await api("/users/settings", token: token)
        guard let user = (json as? [String: Any])?["user"] as? [String: Any] else { throw TraktFailure.invalidResponse }
        let ids = user["ids"] as? [String: Any]
        let candidates = [Self.string(ids?["uuid"]), Self.string(ids?["slug"]), Self.string(user["username"])]
        guard let id = candidates.compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty }) else { throw TraktFailure.invalidResponse }
        return id
    }

    func activities(token: String) async throws -> TraktActivities {
        try TraktActivities(json: try await api("/sync/last_activities", token: token).0)
    }

    /// Every movie or show on the watchlist, a page at a time when Trakt pages it.
    func watchlist(_ kind: TraktKind, token: String) async throws -> [TraktWatchlistItem] {
        var items: [TraktWatchlistItem] = []
        var page = 1
        while true {
            let (json, http) = try await api("/sync/watchlist/\(kind == .movie ? "movies" : "shows")",
                                             query: ["page": String(page), "limit": "250"], token: token)
            items += try Self.parseWatchlist(json, kind: kind)
            let pages = http.value(forHTTPHeaderField: "X-Pagination-Page-Count").flatMap { Int($0) } ?? 1
            guard page < pages else { return items }
            guard page < 100 else { throw TraktFailure.incomplete }
            page += 1
        }
    }

    // MARK: Writes

    func addHistory(_ entries: [TraktHistoryEntry], token: String) async throws -> TraktHistoryResult {
        guard !entries.isEmpty else { return TraktHistoryResult(accepted: [], unconfirmed: 0) }
        guard entries.count <= 50 else { throw TraktFailure.incomplete }
        let json: Any?
        do {
            json = try await api("/sync/history", method: "POST", body: Self.historyBody(entries), token: token,
                                 flagsUncertainDelivery: true).0
        } catch is TraktUncertainDelivery {
            // The connection broke after the batch may have reached Trakt.
            // Trakt keeps every play it's sent, so sending it again could
            // record each one twice: count them as unconfirmed instead.
            return TraktHistoryResult(accepted: Set(entries.indices), unconfirmed: entries.count)
        }
        // Trakt answered success, so the plays are in; a reply that can't be
        // read only means Vivid can't tell which, so none are sent again.
        guard let result = try? Self.historyResult(json, entries: entries) else {
            return TraktHistoryResult(accepted: Set(entries.indices), unconfirmed: entries.count)
        }
        return result
    }

    func addToWatchlist(_ items: [TraktListItem], token: String) async throws -> Set<Int> {
        guard !items.isEmpty else { return [] }
        guard items.count <= 50 else { throw TraktFailure.incomplete }
        let json = try await api("/sync/watchlist", method: "POST", body: Self.listBody(items), token: token).0
        return try Self.listResult(json, items: items, key: "added")
    }

    /// Only takes titles off the watchlist. Watched history stays.
    func removeFromWatchlist(_ items: [TraktListItem], token: String) async throws -> Set<Int> {
        guard !items.isEmpty else { return [] }
        guard items.count <= 50 else { throw TraktFailure.incomplete }
        let json = try await api("/sync/watchlist/remove", method: "POST", body: Self.listBody(items), token: token).0
        return try Self.listResult(json, items: items, key: "deleted")
    }

    // MARK: Transport

    private func api(_ path: String, method: String = "GET", query: [String: String] = [:],
                     body: [String: Any]? = nil, token: String,
                     flagsUncertainDelivery: Bool = false) async throws -> (Any?, HTTPURLResponse) {
        var attempt = 0
        while true {
            attempt += 1
            let (status, json, http) = try await send(path, method: method, query: query, body: body, token: token,
                                                      flagsUncertainDelivery: flagsUncertainDelivery)
            if (200..<300).contains(status) { return (json, http) }
            // A gateway error from Trakt's front end can come after the
            // write behind it went through.
            if flagsUncertainDelivery, [502, 504].contains(status) || (520...524).contains(status) {
                throw TraktUncertainDelivery()
            }
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After")
                .flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }
            let error = Self.failure(status: status, retryAfter: retryAfter)
            // A short wait is taken here; a longer one ends the check.
            if case .rateLimited(let wait) = error, attempt < 3, (wait ?? 1.5) <= 10 {
                try await Task.sleep(for: .seconds(max(1, wait ?? 1.5)))
                continue
            }
            throw error
        }
    }

    private func send(_ path: String, method: String = "GET", query: [String: String] = [:],
                      body: [String: Any]? = nil, token: String? = nil,
                      flagsUncertainDelivery: Bool = false) async throws -> (Int, Any?, HTTPURLResponse) {
        guard !clientID.isEmpty else { throw TraktFailure.notConfigured }
        try Task.checkCancellation()
        if method == "POST" {
            let wait = lock.withLock { () -> TimeInterval in
                let next = max(Date(), lastPost.addingTimeInterval(1.1))
                lastPost = next
                return next.timeIntervalSinceNow
            }
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
        }
        // The next write waits from when this one finished, so a write that
        // started late can't bring the next one closer than Trakt allows.
        defer { if method == "POST" { lock.withLock { lastPost = max(lastPost, Date()) } } }
        var components = URLComponents(string: "https://api.trakt.tv" + path)!
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("2", forHTTPHeaderField: "trakt-api-version")
        request.setValue(clientID, forHTTPHeaderField: "trakt-api-key")
        request.setValue("Vivid/\(TraktApp.version)", forHTTPHeaderField: "User-Agent")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch {
            try Task.checkCancellation()
            if flagsUncertainDelivery, Self.mayHaveReachedTrakt(error) { throw TraktUncertainDelivery() }
            // Never surface URLSession's error, which carries the request URL.
            throw TraktFailure.unavailable
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw TraktFailure.invalidResponse }
        let json = data.isEmpty ? nil : try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        // A successful reply that isn't readable JSON, such as one cut short,
        // is never read as an empty list.
        if json == nil, !data.isEmpty, (200..<300).contains(http.statusCode) {
            if flagsUncertainDelivery { throw TraktUncertainDelivery() }
            throw TraktFailure.invalidResponse
        }
        return (http.statusCode, json, http)
    }

    /// False only for failures where the request never left the device.
    static func mayHaveReachedTrakt(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return true }
        switch error.code {
        case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .internationalRoamingOff, .dataNotAllowed, .callIsActive, .secureConnectionFailed,
             .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
             .serverCertificateHasUnknownRoot, .clientCertificateRejected, .clientCertificateRequired,
             .appTransportSecurityRequiresSecureConnection, .badURL, .unsupportedURL:
            return false
        default:
            return true
        }
    }

    static func failure(status: Int, retryAfter: TimeInterval?) -> TraktFailure {
        switch status {
        case 401: return .unauthorised
        case 403: return .forbidden
        case 420: return .accountLimit
        case 423: return .locked
        case 429: return .rateLimited(retryAfter: retryAfter)
        case 400..<500: return .invalidResponse
        default: return .unavailable
        }
    }

    // MARK: Parsing

    static func string(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        if let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() { return value.stringValue }
        return nil
    }

    static func int(_ value: Any?) -> Int? { string(value).flatMap { Int($0) } }

    static func refreshBody(refreshToken: String, clientID: String, clientSecret: String?) -> [String: Any] {
        var body: [String: Any] = ["refresh_token": refreshToken, "client_id": clientID,
                                   "redirect_uri": redirectURI, "grant_type": "refresh_token"]
        if let clientSecret, !clientSecret.isEmpty { body["client_secret"] = clientSecret }
        return body
    }

    /// Adds the client secret to a body only for an app that has one; a
    /// public (PKCE) app has none and must not send an empty one.
    private func withSecret(_ body: [String: Any]) -> [String: Any] {
        guard let clientSecret else { return body }
        return body.merging(["client_secret": clientSecret]) { current, _ in current }
    }

    static func parseDeviceAuthorization(_ json: Any?, now: Date) throws -> TraktDeviceAuthorization {
        guard let object = json as? [String: Any],
              let deviceCode = object["device_code"] as? String, !deviceCode.isEmpty,
              let userCode = object["user_code"] as? String, !userCode.isEmpty,
              let verification = (object["verification_url"] as? String).flatMap(URL.init(string:)),
              verification.scheme == "https", let expiresIn = int(object["expires_in"]), expiresIn > 0 else {
            throw TraktFailure.invalidResponse
        }
        return TraktDeviceAuthorization(deviceCode: deviceCode, userCode: userCode, verificationURL: verification,
            expiresAt: now.addingTimeInterval(TimeInterval(min(expiresIn, 1800))),
            interval: TimeInterval(max(int(object["interval"]) ?? 5, 5)))
    }

    static func parsePoll(status: Int, json: Any?, now: Date) throws -> TraktTokenPoll {
        switch status {
        case 200..<300: return .approved(try parseTokens(json, now: now))
        case 400: return .pending
        case 404: return .invalidCode
        case 409: return .alreadyUsed
        case 410: return .expired
        case 418: return .denied
        case 429: return .slowDown
        case 401, 403: throw TraktFailure.notConfigured
        case 500..<600: throw TraktFailure.unavailable
        default: throw TraktFailure.invalidResponse
        }
    }

    /// Expiry counts from `created_at` when Trakt sends it and the device's
    /// clock roughly agrees, and never from later than now.
    static func parseTokens(_ json: Any?, now: Date) throws -> TraktTokens {
        func valid(_ value: Any?) -> String? {
            guard let token = value as? String, !token.isEmpty, token.count <= 4096,
                  !token.contains(where: { $0.isWhitespace }) else { return nil }
            return token
        }
        guard let object = json as? [String: Any], let access = valid(object["access_token"]),
              let refresh = valid(object["refresh_token"]), let expiresIn = int(object["expires_in"]), expiresIn > 0,
              (object["token_type"] as? String).map({ $0.lowercased() == "bearer" }) ?? true else {
            throw TraktFailure.invalidResponse
        }
        var issued = now
        if let created = int(object["created_at"]).map({ Date(timeIntervalSince1970: TimeInterval($0)) }),
           abs(created.timeIntervalSince(now)) < 86_400 {
            issued = min(now, created)
        }
        return TraktTokens(accessToken: access, refreshToken: refresh,
                           expiresAt: issued.addingTimeInterval(TimeInterval(expiresIn)))
    }

    /// Accepts `null` or an empty reply for an empty watchlist.
    static func parseWatchlist(_ json: Any?, kind: TraktKind) throws -> [TraktWatchlistItem] {
        guard let json, !(json is NSNull) else { return [] }
        guard let rows = json as? [[String: Any]] else {
            if let array = json as? [Any], array.isEmpty { return [] }
            throw TraktFailure.invalidResponse
        }
        var items: [TraktWatchlistItem] = []
        for row in rows {
            // A movie list only holds movies and a show list shows, but a
            // season or episode row is skipped rather than misread.
            if let type = row["type"] as? String, type != kind.rawValue { continue }
            guard let media = row[kind.rawValue] as? [String: Any] else { throw TraktFailure.invalidResponse }
            let ids = TraktIDs(json: media["ids"] as? [String: Any])
            guard let trakt = ids.trakt else { throw TraktFailure.invalidResponse }
            items.append(TraktWatchlistItem(trakt: trakt, kind: kind, ids: ids,
                                            title: media["title"] as? String ?? "", year: int(media["year"])))
        }
        return items
    }

    static func historyBody(_ entries: [TraktHistoryEntry]) -> [String: Any] {
        grouped(entries, isMovie: \.isMovie) { $0.payload }
    }

    static func listBody(_ items: [TraktListItem]) -> [String: Any] {
        grouped(items, isMovie: { $0.kind == .movie }) { $0.payload }
    }

    /// Every write body is a `movies` list and a `shows` list, in the order
    /// the entries came. A list with nothing in it is left out.
    private static func grouped<Entry>(_ entries: [Entry], isMovie: (Entry) -> Bool,
                                       payload: (Entry) -> [String: Any]) -> [String: Any] {
        var body: [String: [[String: Any]]] = [:]
        for entry in entries { body[isMovie(entry) ? "movies" : "shows", default: []].append(payload(entry)) }
        return body
    }

    /// Entries Trakt lists in `not_found` are left out; the rest are
    /// accepted. A `not_found` row Vivid can't tie to an entry, or `added`
    /// counts lower than what was accepted, count as unconfirmed.
    static func historyResult(_ json: Any?, entries: [TraktHistoryEntry]) throws -> TraktHistoryResult {
        guard let object = json as? [String: Any], let added = object["added"] as? [String: Any] else {
            throw TraktFailure.invalidResponse
        }
        let notFound = try notFoundObject(object)
        var missing = Set<Int>()
        var unknown = 0
        for (bucket, movies) in [("movies", true), ("shows", false)] {
            for row in try rows(notFound[bucket]) {
                let ids = TraktIDs(json: row["ids"] as? [String: Any])
                let hits = entries.indices.filter { entries[$0].isMovie == movies && entries[$0].ids.matches(ids) }
                if ids.isEmpty || hits.isEmpty { unknown += 1 } else { missing.formUnion(hits) }
            }
        }
        // Seasons and episodes come back with their own IDs, which Vivid
        // never sent, so they can't be tied to an entry.
        for bucket in ["seasons", "episodes"] { unknown += try rows(notFound[bucket]).count }
        let accepted = Set(entries.indices).subtracting(missing)
        let recorded = (int(added["movies"]) ?? 0) + (int(added["episodes"]) ?? 0)
        return TraktHistoryResult(accepted: accepted,
                                  unconfirmed: min(accepted.count, max(unknown, accepted.count - recorded)))
    }

    /// The entries Trakt didn't list in `not_found`.
    static func listResult(_ json: Any?, items: [TraktListItem], key: String) throws -> Set<Int> {
        guard let object = json as? [String: Any], object[key] is [String: Any] else {
            throw TraktFailure.invalidResponse
        }
        let notFound = try notFoundObject(object)
        var missing = Set<Int>()
        for (bucket, kind) in [("movies", TraktKind.movie), ("shows", .show)] {
            for row in try rows(notFound[bucket]) {
                let ids = TraktIDs(json: row["ids"] as? [String: Any])
                guard !ids.isEmpty else { continue }
                missing.formUnion(items.indices.filter { items[$0].kind == kind && items[$0].ids.matches(ids) })
            }
        }
        return Set(items.indices).subtracting(missing)
    }

    private static func rows(_ raw: Any?) throws -> [[String: Any]] {
        guard let raw, !(raw is NSNull) else { return [] }
        guard let rows = raw as? [[String: Any]] else { throw TraktFailure.invalidResponse }
        return rows
    }

    private static func notFoundObject(_ object: [String: Any]) throws -> [String: Any] {
        guard let raw = object["not_found"], !(raw is NSNull) else { return [:] }
        if let array = raw as? [Any], array.isEmpty { return [:] }
        guard let value = raw as? [String: Any] else { throw TraktFailure.invalidResponse }
        return value
    }
}

/// The two-way watchlist rules. Trakt's watchlist is a plain list, and
/// taking a title off it never touches watched history, so a removal in
/// Vivid always goes to Trakt. Trakt takes a title off its watchlist by
/// itself once it's watched, so a removal on Trakt only reaches Vivid while
/// the server shows the title unstarted.
enum TraktWatchlistPolicy {
    /// Any season with an episode watched or in progress. A season whose
    /// server sends no episode counts (Emby's seasons, for one) can't show
    /// that, so it counts as started and the title is never removed on a
    /// guess.
    static func seriesStarted(_ seasons: [SeasonUserData?]) -> Bool {
        seasons.contains { data in
            guard let data else { return true }
            if data.watchedCount == nil, data.unplayedCount == nil, data.inProgressCount == nil { return true }
            return data.played || (data.watchedCount ?? 0) > 0 || (data.inProgressCount ?? 0) > 0
        }
    }

    enum Action: Equatable { case none, addRemote, removeRemote, addLocal, removeLocal }

    /// `previousLocal` and `previousRemote` are the confirmed state from the
    /// last sync, nil before the first one. `sendable` is whether Trakt can
    /// be sent the title's IDs; `started` whether the server shows any of
    /// it watched.
    static func action(local: Bool, remote: Bool, sendable: Bool, started: Bool,
                       previousLocal: Bool?, previousRemote: Bool?) -> Action {
        guard let previousLocal, let previousRemote else {
            if local && !remote && sendable { return .addRemote }
            if !local && remote { return .addLocal }
            return .none
        }
        let localAdded = !previousLocal && local
        let localRemoved = previousLocal && !local
        let remoteAdded = !previousRemote && remote
        let remoteRemoved = previousRemote && !remote
        // Changes on both sides at once cancel out. The next sync records the result.
        if (localAdded || localRemoved) && (remoteAdded || remoteRemoved) { return .none }
        if localRemoved && remote { return .removeRemote }
        if localAdded && !remote && sendable { return .addRemote }
        if remoteRemoved && local && !started { return .removeLocal }
        if remoteAdded && !local { return .addLocal }
        return .none
    }
}

/// Guards against a watchlist reply missing most of what was there. It's more
/// likely a bad answer than a mass removal, so it's read again. Movies and
/// shows are read separately, so each is judged alone.
enum TraktRemovalCheck {
    static func isSuspicious(expected: Set<String>, present: Set<String>) -> Bool {
        [TraktKind.movie, .show].contains { kind in
            let expected = expected.filter { $0.hasPrefix(kind.rawValue + ":") }
            let gone = expected.subtracting(present)
            let isEmpty = !present.contains { $0.hasPrefix(kind.rawValue + ":") }
            return (isEmpty && !gone.isEmpty) || gone.count > max(5, expected.count / 4)
        }
    }
}

/// Trakt's progress line reads the same as Simkl's.
typealias TraktSyncProgress = SimklSyncProgress
