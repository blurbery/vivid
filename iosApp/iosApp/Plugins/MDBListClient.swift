import Foundation

/// A leaf identifier. Episode IDs always refer to the episode, never its show.
struct MDBListItemID: Codable, Hashable, Sendable {
    let type: String
    let provider: String
    let value: String

    init?(type: String, provider: String, value: String?) {
        guard type == "movie" || type == "episode", let rawValue = value else { return nil }
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if provider == "imdb" {
            guard type == "movie", value.hasPrefix("tt"),
                  value.dropFirst(2).allSatisfy(\.isNumber), value.count > 2 else { return nil }
        } else {
            guard provider == "tmdb" || (type == "episode" && provider == "tvdb"),
                  let number = Int(value), number > 0 else { return nil }
        }
        self.type = type
        self.provider = provider
        self.value = provider == "imdb" ? value : String(Int(value)!)
    }

    var key: String { "\(type):\(provider):\(value)" }
    var payload: [String: Any] {
        ["ids": [provider: provider == "imdb" ? value as Any : Int(value)! as Any]]
    }
}

struct MDBListHistoryItem: Sendable {
    let ids: Set<MDBListItemID>
}

enum MDBListFailure: LocalizedError {
    case invalidKey, invalidResponse, quota, unavailable, storage, noProfile, incomplete
    var errorDescription: String? {
        switch self {
        case .invalidKey: return String(localized: "Check your MDBList API key and try again.")
        case .invalidResponse: return String(localized: "MDBList returned an unreadable response. Sync will try again later.")
        case .quota: return String(localized: "MDBList’s request limit was reached. Sync will try again later.")
        case .unavailable: return String(localized: "MDBList is unavailable. Sync will try again later.")
        case .storage: return String(localized: "Vivid couldn’t save the MDBList connection securely.")
        case .noProfile: return String(localized: "Select a signed-in server account and viewing profile first.")
        case .incomplete: return String(localized: "Sync is incomplete. It will continue on the next check.")
        }
    }
}

private final class MDBListRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// MDBList's API, on its own session: media-server credentials never enter
/// MDBList requests, and the personal key goes only in the `apikey` query.
final class MDBListClient: @unchecked Sendable {
    private let session: URLSession
    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        session = URLSession(configuration: configuration, delegate: MDBListRedirectPolicy(), delegateQueue: nil)
    }

    func validate(key: String) async throws -> Int {
        let response = try await request("/user", key: key)
        guard let id = response["user_id"] as? Int, id > 0 else { throw MDBListFailure.invalidResponse }
        return id
    }

    func history(key: String) async throws -> [MDBListHistoryItem] {
        try await allPages("/sync/watched", types: ["movie", "episode"], key: key,
                           parse: Self.parseHistory, nextCursor: Self.historyNextCursor)
    }

    /// Every page of a cursor-paged list, for each media type in turn. A
    /// repeated cursor, or more than 1,000 pages, means the list can't be
    /// read in full.
    private func allPages<Item>(
        _ path: String, types: [String], key: String,
        parse: ([String: Any], String) throws -> [Item],
        nextCursor: ([String: Any], Int) throws -> String?
    ) async throws -> [Item] {
        var result: [Item] = []
        for type in types {
            var cursor: String?
            var seen = Set<String>()
            for page in 0..<1000 {
                var query = ["mediatype": type, "limit": "1000"]
                if let cursor { query["cursor"] = cursor }
                let response = try await request(path, key: key, query: query)
                let items = try parse(response, type)
                result += items
                guard let next = try nextCursor(response, items.count) else { break }
                guard seen.insert(next).inserted, page < 999 else { throw MDBListFailure.incomplete }
                cursor = next
            }
        }
        return result
    }

    /// MDBList sends IDs as strings or numbers.
    private static func idString(_ value: Any?) -> String? {
        (value as? String) ?? (value as? NSNumber)?.stringValue
    }

    static func historyNextCursor(_ response: [String: Any], itemCount: Int) throws -> String? {
        if let pagination = response["pagination"], !(pagination is [String: Any]) {
            throw MDBListFailure.invalidResponse
        }
        let pagination = response["pagination"] as? [String: Any]
        let raw = response["next_cursor"] ?? pagination?["next_cursor"]
        if let raw, !(raw is NSNull) {
            guard let next = raw as? String else { throw MDBListFailure.invalidResponse }
            if !next.isEmpty { return next }
        }
        guard response["_vividHasMore"] as? Bool != true else { throw MDBListFailure.incomplete }
        if let total = pagination?["total"] as? Int {
            let offset = pagination?["offset"] as? Int ?? 0
            guard total >= 0, offset >= 0, offset + itemCount >= total else { throw MDBListFailure.incomplete }
        } else if itemCount >= 1000 {
            throw MDBListFailure.incomplete
        }
        return nil
    }

    static func parseHistory(_ response: [String: Any], type: String) throws -> [MDBListHistoryItem] {
        let bucket = type == "movie" ? "movies" : "episodes"
        let rows: [[String: Any]]
        if let raw = response[bucket] {
            guard let values = raw as? [[String: Any]] else { throw MDBListFailure.invalidResponse }
            rows = values
        } else {
            let buckets = ["movies", "shows", "seasons", "episodes"].compactMap { response[$0] }
            let total = (response["pagination"] as? [String: Any])?["total"] as? Int
            guard total == 0 || (!buckets.isEmpty && buckets.allSatisfy { ($0 as? [Any])?.isEmpty == true }) else {
                throw MDBListFailure.invalidResponse
            }
            rows = []
        }
        return try rows.map { row in
            guard let item = row[type] as? [String: Any], let ids = item["ids"] as? [String: Any] else {
                throw MDBListFailure.invalidResponse
            }
            let resolved = Set(["tmdb", "imdb", "tvdb"].compactMap { provider in
                MDBListItemID(type: type, provider: provider, value: idString(ids[provider]))
            })
            return MDBListHistoryItem(ids: resolved)
        }
    }

    func add(_ item: MDBListItemID, watchedAt: String, key: String) async throws {
        let accepted = try await addBatch([(item, watchedAt)], key: key)
        guard accepted.contains(item) else { throw MDBListFailure.incomplete }
    }

    /// Only confirmed entries advance the checkpoint; unresolved IDs can be retried later.
    func addBatch(_ items: [(MDBListItemID, String)], key: String) async throws -> Set<MDBListItemID> {
        guard !items.isEmpty else { return [] }
        guard items.count <= 50 else { throw MDBListFailure.incomplete }
        var body: [String: [[String: Any]]] = [:]
        for (item, date) in items {
            var entry = item.payload
            entry["watched_at"] = date
            body[item.type == "movie" ? "movies" : "episodes", default: []].append(entry)
        }
        let response = try await request("/sync/watched", key: key, method: "POST", body: body)
        guard let updated = response["updated"] as? [String: Any], !updated.isEmpty,
              let missing = response["not_found"] as? [String: Any] else { throw MDBListFailure.invalidResponse }
        let errors = response["errors"] as? [Any] ?? []
        if response["errors"] != nil && !(response["errors"] is [Any]) { throw MDBListFailure.invalidResponse }
        var hasMissing = false
        for value in missing.values {
            if let array = value as? [Any] { hasMissing = hasMissing || !array.isEmpty }
            else if let count = value as? Int, count >= 0 { hasMissing = hasMissing || count > 0 }
            else { throw MDBListFailure.invalidResponse }
        }
        if !hasMissing && errors.isEmpty { return Set(items.map { $0.0 }) }
        var confirmed = Set<MDBListItemID>()
        for play in response["plays"] as? [[String: Any]] ?? [] {
            guard let type = play["type"] as? String, let ids = play["ids"] as? [String: Any] else { continue }
            for (provider, value) in ids {
                if let id = MDBListItemID(type: type, provider: provider, value: Self.idString(value)) { confirmed.insert(id) }
            }
        }
        return Set(items.map { $0.0 }).intersection(confirmed)
    }

    func watchlist(key: String) async throws -> [MDBListWatchlistItem] {
        try await allPages("/watchlist/items", types: ["movie", "show"], key: key,
                           parse: Self.parseWatchlist, nextCursor: Self.watchlistNextCursor)
    }

    static func watchlistNextCursor(_ response: [String: Any], itemCount: Int) throws -> String? {
        if let pagination = response["pagination"], !(pagination is [String: Any]) {
            throw MDBListFailure.invalidResponse
        }
        let raw = response["next_cursor"] ?? (response["pagination"] as? [String: Any])?["next_cursor"]
        if let raw, !(raw is NSNull) {
            guard let next = raw as? String else { throw MDBListFailure.invalidResponse }
            if !next.isEmpty { return next }
        }
        guard response["_vividHasMore"] as? Bool != true, itemCount < 1000 else {
            throw MDBListFailure.incomplete
        }
        return nil
    }

    static func parseWatchlist(_ response: [String: Any], type: String) throws -> [MDBListWatchlistItem] {
        let bucket = type == "movie" ? "movies" : "shows"
        let rows: [[String: Any]]
        if let raw = response[bucket] {
            guard let values = raw as? [[String: Any]] else { throw MDBListFailure.invalidResponse }
            rows = values
        } else {
            let buckets = ["movies", "shows"].compactMap { response[$0] }
            let total = (response["pagination"] as? [String: Any])?["total"] as? Int
            guard total == 0 || (!buckets.isEmpty && buckets.allSatisfy { ($0 as? [Any])?.isEmpty == true }) else {
                throw MDBListFailure.invalidResponse
            }
            rows = []
        }
        return try rows.map { row in
            let ids = row["ids"] as? [String: Any] ?? [:]
            guard let item = MDBListWatchlistItem(type: type, title: row["title"] as? String ?? "",
                tmdb: idString(ids["tmdb"] ?? row["id"]), imdb: idString(ids["imdb"] ?? row["imdb_id"])) else {
                throw MDBListFailure.invalidResponse
            }
            return item
        }
    }

    func setWatchlist(_ item: MDBListWatchlistItem, present: Bool, key: String) async throws {
        // The shared remove schema is inconsistent about result counters. The sync
        // coordinator verifies membership with a fresh snapshot before acknowledging.
        _ = try await request(present ? "/watchlist/items/add" : "/watchlist/items/remove",
            key: key, method: "POST",
            body: [item.type == "movie" ? "movies" : "shows": [["ids": item.payload]]])
    }

    private func request(_ path: String, key: String, method: String = "GET",
                         query: [String: String] = [:], body: [String: Any]? = nil) async throws -> [String: Any] {
        try Task.checkCancellation()
        var components = URLComponents(string: "https://api.mdblist.com" + path)!
        components.queryItems = (query.merging(["apikey": key]) { _, key in key }).sorted { $0.key < $1.key }
            .map { URLQueryItem(name: $0.key, value: $0.value) }
        components.escapePlusSigns()
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Vivid/\(AppleDeviceIdentity.bundleAppVersion)", forHTTPHeaderField: "User-Agent")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch {
            try Task.checkCancellation()
            // Never surface URLSession's URL, which includes the personal API key.
            throw MDBListFailure.unavailable
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw MDBListFailure.invalidResponse }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403: throw MDBListFailure.invalidKey
        case 429: throw MDBListFailure.quota
        default: throw MDBListFailure.unavailable
        }
        let decoded = try? JSONSerialization.jsonObject(with: data)
        var value: [String: Any]
        if let object = decoded as? [String: Any] {
            value = object
        } else if ["/sync/watched", "/watchlist/items"].contains(path), let array = decoded as? [Any], array.isEmpty {
            value = ["movies": [], "episodes": [], "shows": []]
        } else { throw MDBListFailure.invalidResponse }

        value["_vividHasMore"] = ["true", "1"].contains(http.value(forHTTPHeaderField: "X-Has-More")?.lowercased() ?? "")
        return value
    }
}

/// Imports never infer an unwatched item from missing server state.
enum MDBListImportPolicy {
    static func isEligible(played: Bool?, inProgress: Bool?, position: Double?, locallyStarted: Bool) -> Bool {
        guard !locallyStarted, played == false, inProgress != true,
              let position, position.isFinite, position == 0 else { return false }
        return true
    }

    static func matches(_ ids: [MDBListItemID], records: [[MDBListItemID]]) -> Bool {
        let local = Set(ids)
        guard !local.isEmpty else { return false }
        let candidates = Set(records.map(Set.init)).filter { !$0.isDisjoint(with: local) }
        guard candidates.count == 1, let candidate = candidates.first else { return false }
        // An overlapping ID cannot override a contradictory ID from the same provider.
        return !local.contains { id in
            candidate.contains { $0.type == id.type && $0.provider == id.provider && $0.value != id.value }
        }
    }
}

/// Separate movie/show IDs keep watchlist matching out of episode history imports.
struct MDBListWatchlistItem: Codable, Hashable, Sendable {
    let type: String
    let title: String
    let tmdb: String?
    let imdb: String?

    init?(type: String, title: String, tmdb: String?, imdb: String?) {
        guard type == "movie" || type == "show" else { return nil }
        self.type = type
        self.title = title
        self.tmdb = MDBListItemID(type: "movie", provider: "tmdb", value: tmdb)?.value
        self.imdb = MDBListItemID(type: "movie", provider: "imdb", value: imdb)?.value
        guard self.tmdb != nil || self.imdb != nil else { return nil }
    }
    var keys: Set<String> {
        Set([tmdb.map { "\(type):tmdb:\($0)" }, imdb.map { "\(type):imdb:\($0)" }].compactMap { $0 })
    }
    var payload: [String: Any] {
        var result: [String: Any] = [:]
        if let tmdb { result["tmdb"] = Int(tmdb)! }
        if let imdb { result["imdb"] = imdb }
        return result
    }
    func matches(_ other: Self) -> Bool {
        guard type == other.type, !keys.isDisjoint(with: other.keys) else { return false }
        if let tmdb, let theirs = other.tmdb, tmdb != theirs { return false }
        if let imdb, let theirs = other.imdb, imdb != theirs { return false }
        return true
    }
}

/// Watchlist items by the IDs they carry. Items can only match when they share
/// an ID, so a title is compared with those few rather than the whole list.
struct MDBListWatchlistIndex {
    private struct ID: Hashable { let type, value: String }

    private var items: [MDBListWatchlistItem] = []
    /// Where each ID is in `items`, in the order they were added.
    private var tmdb: [ID: [Int]] = [:]
    private var imdb: [ID: [Int]] = [:]

    init(_ items: some Sequence<MDBListWatchlistItem>) {
        for item in items { insert(item) }
    }

    mutating func insert(_ item: MDBListWatchlistItem) {
        if let value = item.tmdb { tmdb[ID(type: item.type, value: value), default: []].append(items.count) }
        if let value = item.imdb { imdb[ID(type: item.type, value: value), default: []].append(items.count) }
        items.append(item)
    }

    /// Whether any item `matches` this one.
    func hasMatch(for item: MDBListWatchlistItem) -> Bool {
        var found = false
        visitSharing(item) { found = $0.matches(item); return !found }
        return found
    }

    /// Whether exactly one item `matches` this one. Two copies count as two.
    func hasOnlyOneMatch(for item: MDBListWatchlistItem) -> Bool {
        var count = 0
        visitSharing(item) { if $0.matches(item) { count += 1 }; return count < 2 }
        return count == 1
    }

    /// Every item with at least one of the same IDs, even when its other ID
    /// disagrees.
    func sharingID(with item: MDBListWatchlistItem) -> [MDBListWatchlistItem] {
        var shared: [MDBListWatchlistItem] = []
        visitSharing(item) { shared.append($0); return true }
        return shared
    }

    /// Goes through the items sharing an ID with this one, each once and in
    /// the order they were added, until `body` returns false. Keeping that
    /// order means it never looks at more of them than a plain search would.
    private func visitSharing(_ item: MDBListWatchlistItem, _ body: (MDBListWatchlistItem) -> Bool) {
        let first = item.tmdb.flatMap { tmdb[ID(type: item.type, value: $0)] } ?? []
        let second = item.imdb.flatMap { imdb[ID(type: item.type, value: $0)] } ?? []
        var i = 0, j = 0
        while i < first.count || j < second.count {
            let position = min(i < first.count ? first[i] : .max, j < second.count ? second[j] : .max)
            if i < first.count, first[i] == position { i += 1 }
            if j < second.count, second[j] == position { j += 1 }
            guard body(items[position]) else { return }
        }
    }
}

enum MDBListWatchlistPolicy {
    static func desired(local: Bool, remote: Bool, previousLocal: Bool?, previousRemote: Bool?) -> Bool {
        if previousLocal == true && !local { return false }
        if previousRemote == true && !remote { return false }
        return local || remote
    }
}

/// Guards against a watchlist reply missing most of what the last sync
/// confirmed. It's more likely a bad answer than a mass removal, so it's
/// read again. Movies and shows are read separately, so each is judged alone.
enum MDBListRemovalCheck {
    static func isSuspicious(confirmed: [MDBListWatchlistItem], remote: [MDBListWatchlistItem]) -> Bool {
        ["movie", "show"].contains { type in
            let expected = confirmed.filter { $0.type == type }
            let present = Set(remote.filter { $0.type == type }.flatMap(\.keys))
            let gone = expected.filter { $0.keys.isDisjoint(with: present) }.count
            return (present.isEmpty && gone > 0) || gone > max(5, expected.count / 4)
        }
    }
}

struct MDBListSyncProgress: Equatable, Sendable {
    let step: Int
    let label: String
    var completed: Int = 0
    var total: Int? = nil

    var fraction: Double? {
        guard let total else { return nil }
        guard total > 0 else { return 1 }
        return min(1, max(0, Double(completed) / Double(total)))
    }
    var description: String {
        let stage = String(localized: "Step \(step) of 2 · \(label)", comment: "MDBList sync progress, e.g. Step 2 of 2 · Reading watchlists")
        guard let total else { return stage }
        let done = min(max(0, completed), max(0, total))
        let count = max(0, total)
        return String(localized: "\(stage) · \(done) of \(count)", comment: "MDBList sync progress with a count, e.g. Step 2 of 2 · Matching · 5 of 20")
    }
}
