#!/bin/bash
# Runs Vivid's real Simkl client and sync store against a simulated Simkl and
# a simulated media server: sign-in, the first sync, completed watches, the
# watchlist rules, changes undone before the next check, wrong and genuine
# watchlist drops, token renewal, busy replies, the daily limit and
# disconnecting, then what happens to watches finished after a sign-in ends, and
# to answers that arrive after a profile switch. The parts don't depend on each
# other, so they run at the same time. Vivid's own waits move a simulated clock
# on instead of taking the time. Nothing reaches the network.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
test_dir="$(mktemp -d /private/tmp/vivid-simkl-check.XXXXXX)"
# Each part is a process with its own settings domain, named after it and this
# run, so that two runs at once can't disturb each other. Removed afterwards.
run="${test_dir##*.}"
parts=(account lost-saved lost-cleared removals upgrades undone ended)
trap 'rm -rf "$test_dir"; for part in "${parts[@]}"; do defaults delete "vivid-simkl-$part-$run" >/dev/null 2>&1 || true; rm -f "$HOME/Library/Preferences/vivid-simkl-$part-$run.plist"; done' EXIT
python3 - "$repo_root" "$test_dir" <<'PY'
from pathlib import Path
import sys
root, temporary = map(Path, sys.argv[1:])
store = (root/'iosApp/iosApp/Plugins/SimklSyncStore.swift').read_text()
assert store.startswith('#if os(iOS) || os(tvOS)\n') and store.endswith('#endif\n')
assert 'init(client: SimklClient = SimklClient())' in store
(temporary/'Store.swift').write_text(store.removeprefix('#if os(iOS) || os(tvOS)\n').removesuffix('#endif\n'))
pending = (root/'iosApp/iosApp/tvOS/Profiles/PendingCredentialDeletions.swift').read_text()
(temporary/'Pending.swift').write_text(pending.removeprefix('#if os(tvOS) || os(iOS)\n').removesuffix('#endif\n'))
# The client escapes plus signs with the helper the media servers use.
request = (root/'iosApp/iosApp/Networking/HTTPClient+RequestBuilding.swift').read_text()
start = request.index('extension URLComponents {')
end = request.index('\n}\n', start) + 3
(temporary/'Client.swift').write_text((root/'iosApp/iosApp/Plugins/SimklClient.swift').read_text() + request[start:end])
page = (root/'iosApp/iosApp/Plugins/SyncCatalogPage.swift').read_text()
(temporary/'Page.swift').write_text(page.removeprefix('#if os(iOS) || os(tvOS)\n').removesuffix('#endif\n'))
trackers = (root/'iosApp/iosApp/Plugins/SiloServerTrackers.swift').read_text()
start = trackers.index('@MainActor\nfinal class TrackerSyncWakeup {')
end = trackers.index('\n}\n', start) + 3
(temporary/'Wakeup.swift').write_text('import Foundation\n' + trackers[start:end])
PY
cat > "$test_dir/Simulation.swift" <<'SWIFT'
import Foundation

// MARK: Stand-ins for the app
// check-trakt-sync.sh uses this section too.

/// The simulation's clock. Vivid paces its writes and waits before trying again,
/// and a wait here moves the clock on instead of taking the time, so Vivid's own
/// intervals are checked in full. The app's files and the simulation are
/// one module, so the extensions below replace `Date()` and `Task.sleep(for:)`
/// in both.
enum SimulatedTime {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var skipped: TimeInterval = 0
    nonisolated(unsafe) private static var sleepers: [UUID: Date] = [:]
    private static var real: Date { Date(timeIntervalSinceReferenceDate: CFAbsoluteTimeGetCurrent()) }
    static var now: Date { lock.withLock { real.addingTimeInterval(skipped) } }

    /// The one due first goes first, as it would in real time.
    static func sleep(_ seconds: TimeInterval) async throws {
        let id = UUID()
        let due = lock.withLock { () -> Date in
            let due = real.addingTimeInterval(skipped + seconds)
            sleepers[id] = due
            return due
        }
        defer { lock.withLock { sleepers[id] = nil } }
        await Task.yield()
        // A cancelled wait ends without moving the clock, as it would in real time.
        try Task.checkCancellation()
        while !lock.withLock({ () -> Bool in
            guard !Task.isCancelled, sleepers.values.min() == due else { return false }
            skipped = max(skipped, due.timeIntervalSince(real))
            return true
        }) { try await Task.sleep(nanoseconds: 1_000_000) }
        try Task.checkCancellation()
    }
}
extension Date {
    init() { self = SimulatedTime.now }
    static var now: Date { SimulatedTime.now }
    var timeIntervalSinceNow: TimeInterval { timeIntervalSince(SimulatedTime.now) }
}
extension Task where Success == Never, Failure == Never {
    static func sleep(for duration: Duration) async throws { try await SimulatedTime.sleep(duration / .seconds(1)) }
}
/// Really waits, for something that's still under way.
func pause() async { try? await Task.sleep(nanoseconds: 5_000_000) }

struct Account: Equatable { var serverId = "server"; var serverURL = "https://media.example"; var credentialGenerationID = UUID() }
struct CapturedOrdinaryRequestAuth { var account = Account(); var profileId: String? = "profile"; var accessToken: String? = "server-token" }
@MainActor final class TokenStore {
    static let shared = TokenStore()
    var auth = CapturedOrdinaryRequestAuth()
    func captureOrdinaryRequestAuth() async -> CapturedOrdinaryRequestAuth? { auth }
}
struct HTTPRequestIdentity { let serverId: String; let serverURL: String; let profileId: String; let clientFamily: String; let credentialGenerationID: UUID }
enum HTTPError: Error { case http(statusCode: Int, body: String) }
enum ServerTracker { case mdblist, simkl, trakt }
enum ServerTrackerFailure: Error { case unavailable, refused, settingsNotApplied }
enum MediaServerProvider { case silo, emby, jellyfin; nonisolated(unsafe) static var current = Self.silo; static func forServerID(_ id: String?) -> Self { current } }
/// The profile's Silo server and its own tracker sync, as each check sets it.
@MainActor final class SiloServerTrackers {
    static let shared = SiloServerTrackers()
    var offered: Set<ServerTracker> = []
    var connected: Set<ServerTracker> = []
    var disconnected: [ServerTracker] = []
    struct DeviceSignIn { let id = "session"; let userCode = "CODE"; let verificationURL = URL(string: "https://tracker.example/pin")!; let interval: TimeInterval = 1; let expiresAt = Date() }
    enum PollResult { case pending, slowDown, connected, expired, declined }
    var failRefresh = false
    /// Keeps the next check waiting, then fails it once released.
    var holdsRefresh = false
    var isHoldingRefresh = false
    /// Keeps only the next check waiting, until it's told how to end.
    var holdsOneRefresh = false
    var oneRefreshFails: Bool?
    static func activeContext() async -> (scope: String, auth: CapturedOrdinaryRequestAuth)? {
        guard let account = VividCloudPreferences.matchingActiveAccount, let profile = account.profile?.id,
              let auth = await TokenStore.shared.captureOrdinaryRequestAuth(), auth.profileId == profile else { return nil }
        return (VividCloudPreferences.pluginScope(server: account.serverID, user: account.userID, profile: profile), auth)
    }
    func offers(_ tracker: ServerTracker, scope: String?) -> Bool { offered.contains(tracker) }
    func isConnected(_ tracker: ServerTracker, scope: String?) -> Bool { connected.contains(tracker) }
    func status(_ tracker: ServerTracker, scope: String?) -> String { "Your server syncs this for the profile." }
    func refresh(scope: String, auth: CapturedOrdinaryRequestAuth, force: Bool = false) async throws {
        if holdsRefresh {
            isHoldingRefresh = true
            while holdsRefresh { await pause() }
            throw ServerTrackerFailure.unavailable
        }
        if holdsOneRefresh {
            holdsOneRefresh = false
            isHoldingRefresh = true
            while oneRefreshFails == nil { await pause() }
            defer { oneRefreshFails = nil }
            if oneRefreshFails == true { throw ServerTrackerFailure.unavailable }
            return
        }
        if failRefresh { throw ServerTrackerFailure.unavailable }
    }
    func connect(_ tracker: ServerTracker, apiKey: String, scope: String, auth: CapturedOrdinaryRequestAuth) async throws { connected.insert(tracker) }
    func startSignIn(_ tracker: ServerTracker, auth: CapturedOrdinaryRequestAuth) async throws -> DeviceSignIn { DeviceSignIn() }
    func poll(_ tracker: ServerTracker, signIn: DeviceSignIn, scope: String, auth: CapturedOrdinaryRequestAuth) async throws -> PollResult { .connected }
    func disconnect(_ tracker: ServerTracker, scope: String, auth: CapturedOrdinaryRequestAuth) async throws { connected.remove(tracker); disconnected.append(tracker) }
}
/// Asks the simulated server about each title its listing doesn't show, as
/// Vivid asks Silo one title at a time.
@MainActor enum SyncWatchlistEntries {
    static func complete(listed: Set<String>, alsoCheck candidates: some Sequence<String>, auth: CapturedOrdinaryRequestAuth,
                         identity: HTTPRequestIdentity, validate: () async throws -> Void) async throws -> Set<String> {
        listed.union(Set(candidates).filter { HTTPClient.shared.watchlist.contains($0) })
    }
}
typealias SharedDefaults = UserDefaults
extension UserDefaults { static let shared = UserDefaults.standard }
struct SharedKeychain {
    enum Audience { case currentUser }
    nonisolated(unsafe) static var values: [String: String] = [:]
    init(audience: Audience) {}
    func get(_ key: String) -> String? { Self.values[key] }
    func getChecked(_ key: String) throws -> String? { get(key) }
    nonisolated(unsafe) static var replacements: [String: String] = [:]
    func matchesReplacement(_ retirement: String, for account: String) throws -> Bool { Self.replacements[account] == retirement }
    /// Runs before each save, which is refused when it returns false.
    nonisolated(unsafe) static var willSet: (() -> Bool)?
    @discardableResult func set(_ value: String, for key: String, replacing retirement: String? = nil) -> Bool {
        if let willSet = Self.willSet, !willSet() { return false }
        Self.values[key] = value
        Self.replacements[key] = retirement
        return true
    }
    @discardableResult func delete(_ key: String) -> Bool { Self.values[key] = nil; return true }
}
@MainActor final class VividCloudPreferences {
    struct Profile { var id = "profile" }
    struct Saved { var serverID = "server"; var userID = "user"; var profile: Profile? = Profile() }
    static var matchingActiveAccount: Saved? = Saved()
    static let testScope = "simulation-" + UUID().uuidString.lowercased()
    static func pluginScope(server: String, user: String, profile: String) -> String { profile == "profile" ? testScope : testScope + "-" + profile }
    static let shared = VividCloudPreferences()
    func refreshProviderWatchlists() async {}
    func removedProviderWatchlistIDs() -> Set<String> { [] }
}
struct UserData: Codable { var played: Bool?; var isInProgress: Bool?; var positionSeconds: Double? }
struct ItemDetail: Codable {
    var contentId: String
    var type: String
    var title: String
    var tmdbId: String?
    var imdbId: String?
    var tvdbId: String?
    var seriesId: String?
    var seasonNumber: Int?
    var episodeNumber: Int?
    var userData: UserData?
}
struct Listing: Codable { var items: [ItemDetail]; var hasMore: Bool?; var total: Int?; var snapshot: String? }
@MainActor final class ResponseCache { static let shared = ResponseCache(); func remove(_ key: String) {}; func invalidateAllItemMetadata() {} }
enum CacheKey { static let watchlist = "watchlist" }

/// The media server: a catalogue, a watchlist and the watched flags.
@MainActor final class HTTPClient {
    static let shared = HTTPClient()
    struct Response { let data: Data }
    var items: [String: ItemDetail] = [:]
    /// The title whose details are being waited for, and answered 404 once
    /// released.
    var heldItem: String?
    /// The same for a series' seasons.
    var heldSeasons: String?
    var isHoldingItem = false
    var watchlist: [String] = []
    /// On the watchlist but left out of its listing, as Silo leaves out a
    /// fully watched series.
    var hidden: Set<String> = []
    /// Watchlist writes, as "PUT id" or "DELETE id".
    var writes: [String] = []
    /// How many pages of the watchlist and of each title search were read.
    var pagesRead: [String: Int] = [:]
    /// Titles asked for by themselves, in order.
    var itemsRead: [String] = []
    /// Titles an Emby or Jellyfin listing leaves the IDs out of.
    var listedWithoutIDs: Set<String> = []

    /// A listing's row. Only Emby's and Jellyfin's say what a title's own answer does.
    private func row(_ id: String) -> ItemDetail {
        guard var item = items[id] else { return ItemDetail(contentId: id, type: "movie", title: "") }
        if MediaServerProvider.current == .silo { return ItemDetail(contentId: id, type: item.type, title: item.title) }
        if listedWithoutIDs.contains(id) { (item.tmdbId, item.imdbId, item.tvdbId) = (nil, nil, nil) }
        return item
    }

    func requestData(method: String, path: String, query: [String: String] = [:],
                     requestIdentity: HTTPRequestIdentity) async throws -> Response {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        func page(_ ids: [String]) throws -> Response {
            pagesRead[query["q"] ?? path, default: 0] += 1
            let offset = Int(query["offset"] ?? "") ?? 0
            let part = ids.dropFirst(offset).prefix(Int(query["limit"] ?? "") ?? ids.count)
            return Response(data: try encoder.encode(Listing(items: part.map(row),
                                                             hasMore: offset + part.count < ids.count, total: ids.count, snapshot: "snapshot")))
        }
        if method == "GET" && path == "/api/v1/watchlist" { return try page(watchlist.filter { !hidden.contains($0) }) }
        if method == "GET" && path == "/api/v1/catalog" {
            let words = (query["q"] ?? "").lowercased()
            return try page(items.values.filter { $0.type == query["type"] && $0.title.lowercased().contains(words) }
                .map(\.contentId).sorted())
        }
        if method == "GET", let heldItem, path == "/api/v1/catalog/items/" + heldItem {
            isHoldingItem = true
            while self.heldItem != nil { await pause() }
            throw HTTPError.http(statusCode: 404, body: "")
        }
        if method == "GET", let heldSeasons, path == "/api/v1/catalog/series/" + heldSeasons + "/seasons" {
            isHoldingItem = true
            while self.heldSeasons != nil { await pause() }
            throw HTTPError.http(statusCode: 404, body: "")
        }
        if method == "GET", path.hasPrefix("/api/v1/catalog/items/") {
            let id = String(path.dropFirst("/api/v1/catalog/items/".count))
            itemsRead.append(id)
            guard let item = items[id] else {
                throw HTTPError.http(statusCode: 404, body: "")
            }
            return Response(data: try encoder.encode(item))
        }
        if method == "GET", path.hasSuffix("/seasons") { return Response(data: Data(#"{"seasons":[]}"#.utf8)) }
        if path.hasPrefix("/api/v1/watchlist/") {
            let id = String(path.dropFirst("/api/v1/watchlist/".count))
            writes.append(method + " " + id)
            if method == "PUT", !watchlist.contains(id) { watchlist.append(id) }
            if method == "DELETE" { watchlist.removeAll { $0 == id } }
            return Response(data: Data())
        }
        fatalError("Unexpected media-server request \(method) \(path)")
    }
}

// MARK: Simulated Simkl

/// Follows Simkl's documented API: the device sign-in, activity timestamps,
/// `date_from` deltas, ID-only lists, the write endpoints and their
/// `not_found` answers, token renewal and the daily allowance header. It
/// also records anything Vivid does that Simkl asks apps not to.
final class FakeSimkl: @unchecked Sendable {
    static let shared = FakeSimkl()
    let lock = NSLock()

    struct Title { let simkl: Int; let type: String; let ids: [String: Any]; let listed: [String: Any]; let name: String; let animeType: String? }
    struct Entry { var status: String; var watched: Int; var lastWatched: String?; var changed: String }

    var titles: [Int: Title] = [:]
    var library: [Int: Entry] = [:]
    var stamps: [String: [String: String]] = [:]
    var clock = 0
    var tokenNumber = 1
    var accessToken = "simkl_at_1"
    let refreshToken = "simkl_rt_1"
    var refreshAllowed = true
    /// The account that approves a sign-in, and whether it does so before the first check.
    var accountID = 4242
    var approvesAtOnce = false
    /// Records the next batch of watches, then drops the connection.
    var losesHistoryReply = false
    /// Turns the next batch of watches down, but only once released.
    var holdsHistory = false
    var isHoldingHistory = false
    /// Fails the next ID lookup, but only once released.
    var holdsLookup = false
    var isHoldingLookup = false
    /// Every watch received, with its time.
    var plays: [String] = []
    var polls = 0
    var remaining = 450
    var brokenIDsReply = false
    /// Whether each of the next library replies for a type comes back empty,
    /// and activities without a single timestamp.
    var lost: [String: [Bool]] = [:]
    var missingTimestamps = false
    /// Replies for the next ID lookups, before they work again.
    var lookupFailures: [Int] = []
    var failedActivities = 0
    /// Titles a full read leaves out by mistake, though the ID list has them.
    var omitted: Set<Int> = []
    /// Library replies are cut short, so they aren't JSON.
    var cutShort = false

    /// The status of each of the next writes, turned down as one too many.
    var busy: [Int] = []

    var requests: [String] = []
    var writesReceived: [Date] = []
    var lastHistoryBody: [String: Any] = [:]
    var watches: [String] = []
    var planAdds: [String] = []
    var removals: [String] = []
    var revoked: [String] = []
    var problems: [String] = []
    /// When the last write was answered, before Vivid could read the reply.
    var lastPostAnswered: Date?
    var shortestPostGap = Double.infinity
    var inFlight = 0
    var mostInFlight = 0

    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return formatter
    }()

    static func domain(_ type: String) -> String { type == "shows" ? "tv_shows" : type }
    static func string(_ value: Any?) -> String? { (value as? String) ?? (value as? NSNumber)?.stringValue }

    func touch(_ type: String, _ key: String) -> String {
        clock += 1
        let stamp = formatter.string(from: Date(timeIntervalSince1970: 1_793_318_400 + Double(clock)))
        stamps[Self.domain(type), default: [:]][key] = stamp
        return stamp
    }

    func put(_ simkl: Int, _ status: String, watched: Int = 0, lastWatched: String? = nil) {
        library[simkl] = Entry(status: status, watched: watched, lastWatched: lastWatched, changed: touch(titles[simkl]!.type, status))
    }

    func expireAccessToken() { tokenNumber += 1; accessToken = "simkl_at_\(tokenNumber)" }

    /// The person watching or deleting something with another Simkl app.
    func watchedElsewhere(_ simkl: Int) { put(simkl, "completed", lastWatched: "2026-10-30T09:00:00Z") }
    func deletedElsewhere(_ simkl: Int) { library[simkl] = nil; _ = touch(titles[simkl]!.type, "removed_from_list") }

    private func tokens() -> [String: Any] {
        ["access_token": accessToken, "refresh_token": refreshToken, "token_type": "Bearer",
         "expires_in": 604_800, "scope": "media:read media:write"]
    }

    private func resolve(_ ids: [String: Any], movie: Bool) -> Title? {
        titles.values.first { title in
            (title.type == "movies") == movie && ["simkl", "tmdb", "imdb", "tvdb"].contains { key in
                Self.string(ids[key]) != nil && Self.string(ids[key]) == Self.string(title.ids[key])
            }
        }
    }

    func handle(_ request: URLRequest, body: Data?) -> (Int, [String: String], Any?) {
        let method = request.httpMethod ?? "GET"
        let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        let path = components.path
        let query = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { first, _ in first }
        let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        var summary = "\(method) \(path)"
        if query["date_from"] != nil { summary += " since last sync" }
        if query["extended"] == "simkl_ids_only" { summary += " (IDs only)" }
        if path == "/oauth2/token", let grant = json?["grant_type"] as? String { summary += grant == "refresh_token" ? " (renew)" : " (poll)" }
        requests.append(summary)

        if components.host != "api.simkl.com" { problems.append("request to \(components.host ?? "?")") }
        if query["client_id"] != "test-client" || query["app-name"] != "vivid" || (query["app-version"] ?? "").isEmpty {
            problems.append("\(summary) was missing client_id, app-name or app-version")
        }
        if request.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Vivid/") != true { problems.append("\(summary) had no User-Agent") }
        if method == "POST" {
            writesReceived.append(Date())
            if let lastPostAnswered { shortestPostGap = min(shortestPostGap, Date().timeIntervalSince(lastPostAnswered)) }
        }

        switch (method, path) {
        case ("POST", "/oauth2/device"):
            polls = 0
            if json?["scope"] as? String != "media:read media:write" { problems.append("sign-in didn't ask to update lists") }
            return (200, [:], ["device_code": "device-secret", "user_code": "TEST-CODE", "verification_uri": "https://simkl.com/pin",
                               "verification_uri_complete": "https://simkl.com/pin?user_code=TEST-CODE", "expires_in": 900, "interval": 5])
        case ("POST", "/oauth2/token"):
            switch json?["grant_type"] as? String {
            case "urn:ietf:params:oauth:grant-type:device_code"?:
                guard json?["device_code"] as? String == "device-secret" else { return (400, [:], ["error": "invalid_grant"]) }
                polls += 1
                // The person hasn't approved it yet on the first check.
                if polls == 1, !approvesAtOnce { return (400, [:], ["error": "authorization_pending"]) }
                return (200, [:], tokens())
            case "refresh_token"?:
                guard refreshAllowed, json?["refresh_token"] as? String == refreshToken else { return (400, [:], ["error": "invalid_grant"]) }
                expireAccessToken()
                return (200, [:], tokens())
            default:
                return (400, [:], ["error": "unsupported_grant_type"])
            }
        case ("POST", "/oauth2/revoke"):
            revoked.append(json?["token"] as? String ?? "")
            return (200, [:], [String: Any]())
        case ("GET", "/redirect"):
            if request.value(forHTTPHeaderField: "Authorization") != nil { problems.append("the ID lookup sent the sign-in token") }
            if !lookupFailures.isEmpty { return (lookupFailures.removeFirst(), [:], nil) }
            let movie = query["type"] == "movie"
            let found = titles.values.first { title in
                (title.type == "movies") == movie && ["tmdb", "imdb", "tvdb"].contains { query[$0] != nil && Self.string(title.ids[$0]) == query[$0] }
            }
            guard let found else { return (301, ["Location": "https://simkl.com/search/?q="], nil) }
            let section = found.type == "movies" ? "movies" : found.type == "shows" ? "tv" : "anime"
            return (301, ["Location": "https://simkl.com/\(section)/\(found.simkl)/title"], nil)
        default: break
        }

        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer \(accessToken)" else {
            return (401, [:], ["error": "invalid_token", "code": 401])
        }
        remaining -= 1
        let headers = ["X-RateLimit-Remaining": String(remaining)]
        if method == "POST", !busy.isEmpty { return (busy.removeFirst(), headers, ["error": "rate_limit"]) }
        switch (method, path) {
        case ("GET", "/users/settings"):
            return (200, headers, ["user": ["name": "tester"], "account": ["id": accountID, "type": "free"]])
        case ("GET", "/sync/activities"):
            if failedActivities > 0 {
                failedActivities -= 1
                return (503, headers, ["error": "unavailable"])
            }
            if missingTimestamps { return (200, headers, ["all": NSNull()]) }
            var object: [String: Any] = ["settings": ["all": NSNull()]]
            var all: String?
            for domain in ["movies", "tv_shows", "anime"] {
                var block: [String: Any] = [:]
                for key in SimklActivities.statusKeys + ["removed_from_list"] { block[key] = stamps[domain]?[key] ?? NSNull() }
                let latest = stamps[domain]?.values.max()
                block["all"] = latest ?? NSNull()
                object[domain] = block
                if let latest, latest > (all ?? "") { all = latest }
            }
            object["all"] = all ?? NSNull()
            return (200, headers, object)
        case ("POST", "/sync/history"):
            let reply = history(json ?? [:])
            if losesHistoryReply {
                losesHistoryReply = false
                return (0, headers, nil)
            }
            return (201, headers, reply)
        case ("POST", "/sync/add-to-list"):
            return (201, headers, addToPlan(json ?? [:]))
        case ("POST", "/sync/history/remove"):
            return (201, headers, remove(json ?? [:]))
        default:
            if method == "GET", path.hasPrefix("/sync/all-items/") { return (200, headers, allItems(path, query)) }
            problems.append("unexpected request \(summary)")
            return (404, headers, ["error": "id_err"])
        }
    }

    private func allItems(_ path: String, _ query: [String: String]) -> Any {
        let parts = path.split(separator: "/").map(String.init)
        let type = parts[2]
        let status = parts.count > 3 ? parts[3] : nil
        let key = type == "movies" ? "movie" : "show"
        if cutShort { return Data("{\"\(type)\":[{\"sta".utf8) }
        if lost[type]?.isEmpty == false, lost[type]!.removeFirst() { return [String: Any]() }
        let rows = library.filter { simkl, entry in
            titles[simkl]?.type == type && (status == nil || entry.status == status)
                && (query["date_from"].map { entry.changed > $0 } ?? true)
        }.sorted { $0.key < $1.key }
        if query["extended"] == "simkl_ids_only" {
            if brokenIDsReply || rows.isEmpty { return [String: Any]() }
            let ids: [[String: Any]] = rows.map { row in [key: ["ids": ["simkl": row.key]]] }
            return [type: ids]
        }
        let full = rows.filter { !omitted.contains($0.key) }
        guard !full.isEmpty else { return [String: Any]() }
        return [type: full.map { simkl, entry -> [String: Any] in
            let title = titles[simkl]!
            var row: [String: Any] = ["status": entry.status, "watched_episodes_count": entry.watched,
                                      "last_watched_at": entry.lastWatched ?? NSNull(),
                                      key: ["title": title.name, "year": 2000, "ids": title.listed]]
            if let animeType = title.animeType { row["anime_type"] = animeType }
            return row
        }]
    }

    private func history(_ json: [String: Any]) -> [String: Any] {
        lastHistoryBody = json
        var counts = ["movies": 0, "shows": 0, "episodes": 0]
        var statuses: [[String: Any]] = []
        var notFound: [String: [[String: Any]]] = ["movies": [], "shows": [], "episodes": []]
        for (bucket, movie) in [("movies", true), ("shows", false)] {
            for item in json[bucket] as? [[String: Any]] ?? [] {
                if item["title"] != nil || item["year"] != nil { problems.append("a watch was sent with a title") }
                guard let title = resolve(item["ids"] as? [String: Any] ?? [:], movie: movie) else {
                    notFound[bucket]!.append(item)
                    continue
                }
                var entry = library[title.simkl] ?? Entry(status: "plantowatch", watched: 0, lastWatched: nil, changed: "")
                if movie {
                    entry.status = "completed"
                    entry.lastWatched = item["watched_at"] as? String
                    entry.changed = touch(title.type, "completed")
                    counts["movies"]! += 1
                    watches.append(title.name)
                    plays.append("\(title.name) at \(item["watched_at"] as? String ?? "?")")
                } else {
                    if item["use_tvdb_anime_seasons"] as? Bool != true { problems.append("an episode was sent without TVDB season numbering") }
                    for season in item["seasons"] as? [[String: Any]] ?? [] {
                        for episode in season["episodes"] as? [[String: Any]] ?? [] {
                            entry.watched += 1
                            entry.lastWatched = episode["watched_at"] as? String
                            counts["episodes"]! += 1
                            watches.append("\(title.name) S\(season["number"] ?? "?")E\(episode["number"] ?? "?")")
                        }
                    }
                    entry.status = "watching"
                    entry.changed = touch(title.type, "watching")
                }
                library[title.simkl] = entry
                var echoed = item
                echoed["type"] = movie ? "movie" : "show"
                statuses.append(["request": echoed, "response": ["status": entry.status,
                    "simkl_type": title.type == "movies" ? "movie" : title.type == "shows" ? "tv" : "anime",
                    "anime_type": title.animeType ?? NSNull()]])
            }
        }
        var added: [String: Any] = counts
        added["statuses"] = statuses
        return ["added": added, "not_found": notFound]
    }

    private func addToPlan(_ json: [String: Any]) -> [String: Any] {
        var added: [String: [[String: Any]]] = ["movies": [], "shows": []]
        var notFound: [String: [[String: Any]]] = ["movies": [], "shows": []]
        for (bucket, movie) in [("movies", true), ("shows", false)] {
            for item in json[bucket] as? [[String: Any]] ?? [] {
                if item["title"] != nil { problems.append("a watchlist add was sent with a title") }
                guard item["to"] as? String == "plantowatch" else { problems.append("a title was moved to \(item["to"] ?? "?")"); continue }
                guard let title = resolve(item["ids"] as? [String: Any] ?? [:], movie: movie) else {
                    notFound[bucket]!.append(item)
                    continue
                }
                if let existing = library[title.simkl] { problems.append("\(title.name) was moved from \(existing.status) to Plan to Watch") }
                put(title.simkl, "plantowatch")
                added[bucket]!.append(item)
                planAdds.append(title.name)
            }
        }
        return ["added": added, "not_found": notFound]
    }

    private func remove(_ json: [String: Any]) -> [String: Any] {
        var deleted = ["movies": 0, "shows": 0, "episodes": 0]
        var notFound: [String: [[String: Any]]] = ["movies": [], "shows": [], "episodes": []]
        for bucket in ["movies", "shows"] {
            for item in json[bucket] as? [[String: Any]] ?? [] {
                let ids = item["ids"] as? [String: Any] ?? [:]
                if Set(ids.keys) != ["simkl"] || item["seasons"] != nil || item["episodes"] != nil {
                    problems.append("a removal wasn't by Simkl ID alone")
                }
                guard let simkl = Self.string(ids["simkl"]).flatMap({ Int($0) }), let entry = library[simkl],
                      let title = titles[simkl] else { notFound[bucket]!.append(item); continue }
                if entry.watched > 0 || entry.lastWatched != nil { problems.append("the watch history of \(title.name) was deleted") }
                if entry.status != "plantowatch" { problems.append("\(title.name) was removed from \(entry.status)") }
                library[simkl] = nil
                _ = touch(title.type, "removed_from_list")
                deleted[bucket]! += 1
                removals.append(title.name)
            }
        }
        return ["deleted": deleted, "not_found": notFound]
    }
}

final class FakeSimklProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let fake = FakeSimkl.shared
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            var data = Data()
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            body = data
        }
        if request.httpMethod == "POST", request.url?.path == "/sync/history", fake.lock.withLock({ fake.holdsHistory }) {
            fake.lock.withLock { fake.isHoldingHistory = true }
            Thread.detachNewThread { [self] in
                while fake.lock.withLock({ fake.holdsHistory }) { usleep(5_000) }
                client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: "HTTP/1.1",
                    headerFields: nil)!, cacheStoragePolicy: .notAllowed)
                client?.urlProtocolDidFinishLoading(self)
            }
            return
        }
        if request.url?.path == "/redirect", fake.lock.withLock({ fake.holdsLookup }) {
            fake.lock.withLock { fake.isHoldingLookup = true }
            Thread.detachNewThread { [self] in
                while fake.lock.withLock({ fake.holdsLookup }) { usleep(5_000) }
                client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: "HTTP/1.1",
                    headerFields: nil)!, cacheStoragePolicy: .notAllowed)
                client?.urlProtocolDidFinishLoading(self)
            }
            return
        }
        // Holding each request briefly shows any that overlap. The thread that
        // calls this starts every request, so it mustn't be the one that waits.
        fake.lock.withLock { fake.inFlight += 1; fake.mostInFlight = max(fake.mostInFlight, fake.inFlight) }
        Thread.detachNewThread { [self] in
            usleep(5_000)
            let (status, headers, json) = fake.lock.withLock { fake.handle(request, body: body) }
            fake.lock.withLock {
                fake.inFlight -= 1
                if request.httpMethod == "POST" { fake.lastPostAnswered = Date() }
            }
            guard status != 0 else {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            }
            let data = json as? Data ?? json.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: headers.merging(["Content-Type": "application/json"]) { current, _ in current })!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}

// MARK: A sign-in the tracker ends
// check-trakt-sync.sh uses this section too.

@MainActor protocol TrackerStore: AnyObject {
    var isConnected: Bool { get }
    var isSyncing: Bool { get }
    var signInMessage: String? { get }
    var localStatus: String { get }
    func reload()
    func run() async
    func beginSignIn()
    func disconnect() async throws
    func sync(force: Bool) async
    func completedWatch(contentID: String, watchedAt: Date, expected: CapturedOrdinaryRequestAuth?) async
    func watchlistChanged(expected: CapturedOrdinaryRequestAuth?) async
}
extension TrackerStore {
    func completedWatch(contentID: String, expected: CapturedOrdinaryRequestAuth?) async {
        await completedWatch(contentID: contentID, watchedAt: Date(), expected: expected)
    }
}

/// What the checks below need from one tracker's store and its simulated
/// service, which knows Title 1 to Title 9 (TMDb 1001 to 1009).
@MainActor struct EndedSignInCheck {
    let name: String
    let tracker: ServerTracker
    let checkpointKey: String
    let accountID: Any
    /// Whether a batch whose reply is lost is sent again.
    let resendsLostReply: Bool
    /// The store as Vivid opens, from what's saved.
    let open: () -> any TrackerStore
    /// Saves a working sign-in to the first account.
    let connect: () -> Void
    /// The service refuses the sign-in and its renewal.
    let refuse: () -> Void
    /// The service takes sign-ins again, from the first account or another.
    let accept: (_ firstAccount: Bool) -> Void
    let loseNextReply: () -> Void
    let plays: () -> [String]
    let forget: () -> Void

    private var saved: [String: Any] {
        get {
            UserDefaults.standard.data(forKey: checkpointKey)
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        }
        nonmutating set { UserDefaults.standard.set(try! JSONSerialization.data(withJSONObject: newValue), forKey: checkpointKey) }
    }
    private var queue: [String: String] {
        (saved["pendingCompletions"] as? [String: [String: Any]] ?? [:]).compactMapValues { $0["watchedAt"] as? String }
    }
    private var expired: String { "Your \(name) sign-in has ended. Sign in again to keep syncing." }

    private func finish(_ number: Int, _ store: any TrackerStore) async {
        await store.completedWatch(contentID: "t-\(number)", expected: TokenStore.shared.auth)
    }
    /// Opens Vivid with the next check due, and runs it.
    @discardableResult private func syncAfterOpening() async -> any TrackerStore {
        var state = saved
        state["lastAttempt"] = nil
        state["backoffUntil"] = nil
        saved = state
        let store = open()
        await store.sync(force: false)
        return store
    }
    /// Connected and synced, then refused at the next check.
    private func end() async -> any TrackerStore {
        accept(true)
        connect()
        if saved.isEmpty { saved = checkpoint() }
        await syncAfterOpening()
        refuse()
        return await syncAfterOpening()
    }
    private func checkpoint() -> [String: Any] {
        ["accountID": accountID, "watchlist": [String: Any](), "pendingCompletions": [String: Any](), "exported": [String: Any](),
         "unmatched": [String: Any](), "skipped": [Any](), "unmapped": [Any](),
         "watchlistWorkPending": false, "failures": 0]
    }
    private func signIn(_ store: any TrackerStore) async {
        store.beginSignIn()
        check(await waitUntil(20) { store.isConnected }, "signs in again")
        // Signing in starts a sync, unless one ran in the last minute. It
        // mustn't overlap the next one.
        check(await waitUntil(20) {
            guard !store.isSyncing, let last = saved["lastAttempt"] as? Double else { return false }
            return Date().timeIntervalSinceReferenceDate < last + 60
        }, "and any sync that starts is over")
        await syncAfterOpening()
    }
    private func sent(_ number: Int) -> Int { plays().filter { $0.hasPrefix("Title \(number) at ") }.count }

    func run() async throws {
        let server = HTTPClient.shared
        for number in 1...9 {
            server.items["t-\(number)"] = ItemDetail(contentId: "t-\(number)", type: "movie", title: "Title \(number)",
                                                     tmdbId: String(1000 + number), userData: UserData(played: true))
        }

        print("\n\(name) ends the sign-in, then Vivid is opened again")
        var store = await end()
        check(!store.isConnected && store.signInMessage == expired, "signs out and says so")
        store = open()
        store.reload()
        check(!store.isConnected && store.signInMessage == expired, "still says so: \(store.signInMessage ?? "no message")")
        await finish(1, store)
        check(queue["t-1"] != nil, "a finished film waits")
        var state = saved
        state["pendingCompletions"] = ["t-1": ["watchedAt": "2026-12-01T08:00:00Z", "attempts": 0]]
        saved = state
        store = open()
        await finish(1, store)
        await finish(2, store)
        check(queue.count == 2 && queue["t-1"] == "2026-12-01T08:00:00Z", "so does the next one, and the first keeps its time")
        await store.watchlistChanged(expected: TokenStore.shared.auth)
        await store.sync(force: true)
        check(plays().isEmpty && queue.count == 2, "nothing is sent meanwhile")

        print("\nAnother profile")
        VividCloudPreferences.matchingActiveAccount?.profile?.id = "other"
        TokenStore.shared.auth.profileId = "other"
        store.reload()
        check(store.signInMessage == nil, "doesn't get the message")
        await finish(3, store)
        check(queue.count == 2 && UserDefaults.standard.data(forKey: checkpointKey + "-other") == nil, "and its films don't wait")
        VividCloudPreferences.matchingActiveAccount?.profile?.id = "profile"
        TokenStore.shared.auth.profileId = "profile"
        store.reload()
        check(store.signInMessage == expired, "the first profile still has it")

        print("\nSign in to the same account")
        accept(true)
        await signIn(store)
        check(sent(1) == 1 && sent(2) == 1 && plays().count == 2, "sends both films (\(plays()))")
        check(plays().contains("Title 1 at 2026-12-01T08:00:00Z"), "with the time the first one was finished")
        store = await syncAfterOpening()
        await finish(1, store)
        store = await syncAfterOpening()
        check(plays().count == 2 && queue.isEmpty, "once each")
        check(store.signInMessage == nil && saved["signInEnded"] == nil, "and the message is gone")

        print("\nA batch arrives but its reply is lost, then the sign-in ends")
        await finish(4, store)
        loseNextReply()
        await syncAfterOpening()
        check(sent(4) == 1 && queue.isEmpty != resendsLostReply, resendsLostReply ? "the film waits for a reply" : "the film counts as sent")
        refuse()
        store = await syncAfterOpening()
        check(store.signInMessage == expired, "ends")
        await finish(4, store)
        accept(true)
        connect()
        await syncAfterOpening()
        await syncAfterOpening()
        check(sent(4) == (resendsLostReply ? 2 : 1), resendsLostReply ? "it's sent again, which \(name) ignores" : "it isn't sent again")

        print("\nSign in to a different account")
        store = await end()
        await finish(5, store)
        check(queue.count == 1, "a finished film waits")
        accept(false)
        SharedKeychain.willSet = { false }
        store.beginSignIn()
        check(await waitUntil(20) { store.signInMessage != nil && store.signInMessage != expired }, "a sign-in Keychain refuses fails")
        SharedKeychain.willSet = nil
        check(!store.isConnected && queue.count == 1 && saved["signInEnded"] as? Bool == true, "and the first account's film still waits")
        // Vivid may be closed just after the sign-in is saved.
        nonisolated(unsafe) var waiting = -1
        SharedKeychain.willSet = {
            MainActor.assumeIsolated { waiting = max(waiting, queue.count) }
            return true
        }
        await signIn(store)
        SharedKeychain.willSet = nil
        check(waiting == 0, "it's dropped before the other sign-in is saved, not after")
        check(sent(5) == 0 && queue.isEmpty && saved["signInEnded"] == nil, "the first account's film is never sent")
        store = open()
        await finish(6, store)
        await syncAfterOpening()
        check(sent(6) == 1, "the new account's own films are")
        saved = checkpoint()

        print("\nDisconnect")
        store = await end()
        await finish(7, store)
        check(queue.count == 1, "a finished film waits")
        try await store.disconnect()
        check(queue.isEmpty && store.signInMessage == nil, "drops the film and the message")
        store = open()
        await finish(7, store)
        check(queue.isEmpty && store.signInMessage == nil, "and after opening Vivid again, nothing waits")
        accept(true)
        connect()
        store = open()
        await finish(7, store)
        check(queue.count == 1, "while connected, a finished film waits for the next check")
        try await store.disconnect()
        connect()
        await syncAfterOpening()
        check(sent(7) == 1, "and after Disconnect and the same account again, it's sent once")

        print("\nThe Silo server takes over")
        store = await end()
        await finish(8, store)
        check(queue.count == 1, "a finished film waits")
        SiloServerTrackers.shared.connected = [tracker]
        store = open()
        let running = Task { await store.run() }
        check(await waitUntil(5) { UserDefaults.standard.data(forKey: checkpointKey) == nil }, "opening Vivid drops it")
        check(store.signInMessage == nil && store.isConnected, "and the message")
        await finish(8, store)
        check(queue.isEmpty, "nothing waits while the server syncs")
        running.cancel()
        SiloServerTrackers.shared.connected = []
        accept(true)
        connect()
        saved = checkpoint()
        await syncAfterOpening()
        check(sent(8) == 0, "and Vivid never sends it")

        print("\nSaved state")
        store = await end()
        state = saved
        state["pendingCompletions"] = Dictionary(uniqueKeysWithValues: (0..<500).map {
            ("old-\($0)", ["watchedAt": String(format: "2026-01-01T00:%02d:%02dZ", $0 / 60, $0 % 60), "attempts": 0] as [String: Any])
        })
        saved = state
        store = open()
        await finish(9, store)
        check(queue.count == 500 && queue["t-9"] != nil && queue["old-0"] == nil && queue["old-1"] != nil,
              "five hundred films wait at most, and the oldest goes first (\(queue.count))")
        forget()
        check(UserDefaults.standard.data(forKey: checkpointKey) == nil, "removing the profile removes them")
        state = checkpoint()
        state["pendingCompletions"] = ["t-9": ["watchedAt": "2026-12-02T08:00:00Z", "attempts": 0]]
        saved = state
        store = open()
        await finish(3, store)
        check(queue.count == 1 && store.signInMessage == nil, "a checkpoint from an older version signed out loads as it was")
        accept(true)
        connect()
        await syncAfterOpening()
        check(plays().contains("Title 9 at 2026-12-02T08:00:00Z") && sent(3) == 0, "and its own waiting film still goes")

        print("\nThe power goes just after another account signs in")
        forget()
        accept(true)
        connect()
        saved = checkpoint()
        store = open()
        await finish(5, store)
        check(queue.count == 1, "the first account's film waits")
        let lastWritten = saved
        try await store.disconnect()
        accept(false)
        await signIn(store)
        // About to expire, so the next check renews it.
        let tokenKey = checkpointKey.replacingOccurrences(of: ".state.", with: ".tokens.")
        var tokens = try JSONSerialization.jsonObject(with: Data(SharedKeychain.values[tokenKey]!.utf8)) as! [String: Any]
        let access = tokens["accessToken"] as? String
        tokens["expiresAt"] = 0
        SharedKeychain.values[tokenKey] = String(decoding: try JSONSerialization.data(withJSONObject: tokens), as: UTF8.self)
        await syncAfterOpening()
        check(SharedKeychain.values[tokenKey]?.contains("\"\(access!)\"") == false, "the other account's sign-in is renewed")
        // Keychain has it, but settings go back to what was last on disk.
        saved = lastWritten
        store = await syncAfterOpening()
        check(store.isConnected, "opens with the other account's sign-in")
        check(sent(5) == 0, "which isn't sent the first account's film")
        check(!(saved["accountID"] as! NSObject).isEqual(accountID), "or matched with the first account's lists")
        await finish(3, store)
        await syncAfterOpening()
        check(sent(3) == 1 && sent(5) == 0, "and its own films are sent")

        print("\nFilms saved without an account")
        forget()
        accept(true)
        connect()
        var unnamed = checkpoint()
        unnamed["accountID"] = accountID is String ? "" as Any : 0 as Any
        unnamed["pendingCompletions"] = ["t-8": ["watchedAt": "2026-12-03T08:00:00Z", "attempts": 0]]
        saved = unnamed
        await syncAfterOpening()
        check(sent(8) == 1, "someone already signed in still has theirs sent")
        forget()
        unnamed["pendingCompletions"] = ["t-7": ["watchedAt": "2026-12-04T08:00:00Z", "attempts": 0]]
        saved = unnamed
        let already = sent(7)
        store = open()
        store.reload()
        await signIn(store)
        store = await syncAfterOpening()
        check(sent(7) == already && queue["t-7"] == "2026-12-04T08:00:00Z", "a new sign-in isn't sent them, and they aren't deleted")
        await finish(7, store)
        await syncAfterOpening()
        check(sent(7) == already + 1 && !plays().contains("Title 7 at 2026-12-04T08:00:00Z"), "watching one again sends that watch")

        print("\nA download finished offline days before the server heard of it")
        store = await syncAfterOpening()
        await store.completedWatch(contentID: "t-4", watchedAt: ISO8601DateFormatter().date(from: "2026-12-04T21:15:00Z")!,
                                   expected: TokenStore.shared.auth)
        await syncAfterOpening()
        check(plays().last == "Title 4 at 2026-12-04T21:15:00Z", "goes with the time it finished (\(plays().last ?? "nothing"))")
        forget()
    }
}

/// A title search stops once it has more results than the hundred a match can
/// be chosen from. One with a hundred is still searched in full, and so is a
/// watchlist of any length.
@MainActor struct SearchLimitCheck {
    let checkpointKey: String
    let open: () -> any TrackerStore
    /// Puts Title 5, Title 6 and Title 7 (films) and the numbered series on the
    /// tracker's list, and nothing else.
    let list: (_ series: ClosedRange<Int>) -> Void

    func run() async {
        print("\nTitles that match many others on the server")
        let server = HTTPClient.shared
        let series = 11...160
        server.items = [:]
        // The right film is the last result each time.
        for (number, results) in [(5, 1050), (6, 100), (7, 101)] {
            for index in 1...results {
                let id = String(format: "f%d-%04d", number, index)
                server.items[id] = ItemDetail(contentId: id, type: "movie", title: "Title \(number)",
                                              tmdbId: index == results ? String(1000 + number) : nil, userData: UserData(played: false))
            }
        }
        for number in series {
            server.items["s-\(number)"] = ItemDetail(contentId: "s-\(number)", type: "series", title: "Title \(number)",
                                                     tmdbId: String(1000 + number), userData: UserData(played: false))
        }
        server.watchlist = series.map { "s-\($0)" }
        server.writes = []
        server.pagesRead = [:]
        UserDefaults.standard.removeObject(forKey: checkpointKey)
        list(series)
        await open().sync(force: true)
        let read = server.pagesRead
        check(read["Title 5"] == 2, "a film with 1,050 results is given up after 2 pages, not 11 (\(read["Title 5"] ?? 0))")
        check(read["Title 7"] == 2, "one with 101 needs both of its pages (\(read["Title 7"] ?? 0))")
        check(read["Title 6"] == 1 && server.writes == ["PUT f6-0100"], "one with 100 is still matched, and only that one (\(server.writes))")
        let saved = UserDefaults.standard.data(forKey: checkpointKey)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let baseline = saved["watchlist"] as? [String: Any] ?? [:]
        check(Set(baseline.keys) == Set(server.watchlist) && baseline.count == 151, "a watchlist of 150 is read to its end (\(baseline.count))")
        check(read["/api/v1/watchlist"] == 4, "twice, with the read-back after the new film (\(read["/api/v1/watchlist"] ?? 0) pages)")
        check((saved["unmatched"] as? [String: Any])?.count == 2, "the two others wait a day for another search")
        UserDefaults.standard.removeObject(forKey: checkpointKey)
    }
}

/// Emby's and Jellyfin's listings already say which title each row is, so the
/// titles aren't asked for again. The same ones are matched as on Silo, where
/// each is asked for, and look-alikes are still left alone.
@MainActor struct ListedTitlesCheck {
    let checkpointKey: String
    let open: () -> any TrackerStore
    /// As in `SearchLimitCheck`.
    let list: (_ series: ClosedRange<Int>) -> Void
    /// How many watchlist changes the tracker has received.
    let received: () -> Int
    let clearCache: () -> Void

    func run() async {
        let server = HTTPClient.shared
        let series = 11...160
        defer { MediaServerProvider.current = .silo; server.listedWithoutIDs = [] }
        for provider in [MediaServerProvider.silo, .emby, .jellyfin] {
            print("\nA watchlist of 150 and three searches on \(provider)")
            MediaServerProvider.current = provider
            server.items = [:]
            func film(_ id: String, _ number: Int, tmdb: Int) {
                server.items[id] = ItemDetail(contentId: id, type: "movie", title: "Title \(number)", tmdbId: String(tmdb),
                                              userData: UserData(played: false))
            }
            // Title 5 is only another film of that name, Title 7 is there twice.
            film("f5", 5, tmdb: 9005)
            for index in 1...50 { film(String(format: "f6-%04d", index), 6, tmdb: index == 50 ? 1006 : 9100 + index) }
            film("f7-a", 7, tmdb: 1007)
            film("f7-b", 7, tmdb: 1007)
            for number in series {
                server.items["s-\(number)"] = ItemDetail(contentId: "s-\(number)", type: "series", title: "Title \(number)",
                                                         tmdbId: String(1000 + number), userData: UserData(played: false))
            }
            server.watchlist = series.map { "s-\($0)" }
            server.listedWithoutIDs = ["s-12", "f6-0050"]
            server.writes = []
            server.itemsRead = []
            UserDefaults.standard.removeObject(forKey: checkpointKey)
            clearCache()
            list(series)
            let before = received()
            await open().sync(force: true)
            check(server.writes == ["PUT f6-0050"], "only the right Title 6 joins the watchlist (\(server.writes))")
            check(received() == before, "and nothing changes on the tracker (\(received() - before))")
            let saved = UserDefaults.standard.data(forKey: checkpointKey)
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            check((saved["watchlist"] as? [String: Any])?.count == 151, "all 151 are matched")
            if provider == .silo {
                check(server.itemsRead.count == 203, "each title is asked for (\(server.itemsRead.count))")
            } else {
                check(server.itemsRead.sorted() == ["f6-0050", "s-12"], "only the two listed without an ID are asked for (\(server.itemsRead.count))")
            }
        }
        UserDefaults.standard.removeObject(forKey: checkpointKey)
    }
}

/// The viewer switches profile while the last answer a sync needs is still on
/// its way. That answer is about the first profile, so it changes nothing for
/// the second one, and both keep every watch that waits.
@MainActor struct ProfileSwitchCheck {
    let name: String
    let checkpointKey: String
    let accountID: Any
    let open: () -> any TrackerStore
    /// Saves a working sign-in for a scope.
    let connect: (_ scope: String) -> Void
    /// How many watches and watchlist changes the service has received.
    let received: () -> Int
    /// Removes both profiles' saved library or watchlist.
    let clearCache: () -> Void

    private func checkpoint(attempts: Int) -> [String: Any] {
        func waiting(_ day: Int) -> [String: Any] { ["watchedAt": "2026-12-0\(day)T08:00:00Z", "attempts": attempts] }
        return ["accountID": accountID, "watchlist": [String: Any](), "exported": [String: Any](), "unmatched": [String: Any](),
                "skipped": [Any](), "unmapped": [Any](), "watchlistWorkPending": false, "failures": 0,
                "pendingCompletions": ["t-1": waiting(1), "e-1": waiting(2)]]
    }
    private func saved(_ key: String) -> [String: Any] {
        UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }
    private func save(_ state: [String: Any], _ key: String) {
        UserDefaults.standard.set(try! JSONSerialization.data(withJSONObject: state), forKey: key)
    }
    private func become(_ profile: String) {
        VividCloudPreferences.matchingActiveAccount?.profile?.id = profile
        TokenStore.shared.auth.profileId = profile
    }

    /// `waiting` is what the first profile's queue holds, and `baseline` its
    /// watchlist as last confirmed.
    func during(_ what: String, waiting: [String], baseline: [String: Any] = [:], watchlist: [String] = [],
                isHeld: () -> Bool, release: () -> Void) async {
        print("\nAnother profile takes over while \(what)")
        let server = HTTPClient.shared
        let otherKey = checkpointKey + "-other"
        server.isHoldingItem = false
        server.watchlist = watchlist
        clearCache()
        connect(VividCloudPreferences.testScope)
        connect(VividCloudPreferences.testScope + "-other")
        var first = checkpoint(attempts: 0)
        first["pendingCompletions"] = (first["pendingCompletions"] as! [String: Any]).filter { waiting.contains($0.key) }
        first["watchlist"] = baseline
        save(first, checkpointKey)
        // One more failed try would drop these.
        let other = checkpoint(attempts: 4)
        save(other, otherKey)
        let before = received()

        let store = open()
        let sync = Task { await store.sync(force: true) }
        check(await waitUntil(20, isHeld), "the answer is on its way")
        become("other")
        store.reload()
        check(store.isConnected, "the other profile has its own sign-in")
        release()
        await sync.value
        // Saves whatever the late answer left in memory, too.
        await store.completedWatch(contentID: "t-9", expected: TokenStore.shared.auth)
        var after = saved(otherKey)
        var queue = after["pendingCompletions"] as? [String: Any] ?? [:]
        check(queue.removeValue(forKey: "t-9") != nil, "which still takes a finished film")
        check(NSDictionary(dictionary: queue).isEqual(to: other["pendingCompletions"] as! [String: Any]),
              "and its waiting watches aren't touched (\(queue.keys.sorted()))")
        after["pendingCompletions"] = other["pendingCompletions"]
        check(NSDictionary(dictionary: after).isEqual(to: other), "nor is anything else it saved")
        check(received() == before, "\(name) is sent nothing (\(received() - before))")
        become("profile")
        store.reload()
        check(NSDictionary(dictionary: saved(checkpointKey)["pendingCompletions"] as? [String: Any] ?? [:])
            .isEqual(to: first["pendingCompletions"] as! [String: Any]), "the first profile's watches still wait, with no try used up")
        SharedKeychain.values = [:]
        UserDefaults.standard.removeObject(forKey: checkpointKey)
        UserDefaults.standard.removeObject(forKey: otherKey)
        server.watchlist = []
    }

    func run() async {
        let server = HTTPClient.shared
        server.items["t-1"] = ItemDetail(contentId: "t-1", type: "movie", title: "Title 1", tmdbId: "1001", userData: UserData(played: true))
        server.items["t-2"] = ItemDetail(contentId: "t-2", type: "movie", title: "Title 2", tmdbId: "1002", userData: UserData(played: true))
        server.items["e-1"] = ItemDetail(contentId: "e-1", type: "episode", title: "Episode 1", seriesId: "s-1",
                                         seasonNumber: 1, episodeNumber: 1, userData: UserData(played: true))
        for (what, id, waiting) in [("a finished film is looked up", "t-1", "t-1"), ("a finished episode's series is", "s-1", "e-1")] {
            server.heldItem = id
            await during(what, waiting: [waiting], isHeld: { server.isHoldingItem }, release: { server.heldItem = nil })
        }
        server.heldItem = "t-2"
        await during("the last watchlist title is looked up", waiting: ["t-1"], watchlist: ["t-1", "t-2"],
                     isHeld: { server.isHoldingItem }, release: { server.heldItem = nil })
        await lateServerFailure()
        await overlappingChecks()
    }

    /// Two checks for one profile start together, and the older one hears from
    /// the server only after the newer one has finished.
    private func overlappingChecks() async {
        let trackers = SiloServerTrackers.shared
        let server = HTTPClient.shared
        for fails in [true, false] {
            print("\nAn older \(name) check is answered after a newer one has finished, and \(fails ? "fails" : "may go on")")
            clearCache()
            connect(VividCloudPreferences.testScope)
            save(checkpoint(attempts: 0), checkpointKey)
            let store = open()
            trackers.isHoldingRefresh = false
            trackers.holdsOneRefresh = true
            let older = Task { await store.sync(force: true) }
            check(await waitUntil(20) { trackers.isHoldingRefresh }, "the older one waits")
            await store.sync(force: true)
            let status = store.localStatus
            let attempt = saved(checkpointKey)["lastAttempt"] as? Double
            let reads = server.pagesRead["/api/v1/watchlist"]
            check(attempt != nil, "the newer one finishes")
            trackers.oneRefreshFails = fails
            await older.value
            check(store.localStatus == status, "its status stays (\(store.localStatus))")
            check(server.pagesRead["/api/v1/watchlist"] == reads && saved(checkpointKey)["lastAttempt"] as? Double == attempt,
                  "and nothing is checked twice")
            SharedKeychain.values = [:]
            UserDefaults.standard.removeObject(forKey: checkpointKey)
        }
    }

    /// The first profile's Silo server fails to say whether it syncs the
    /// tracker, but only after the switch.
    private func lateServerFailure() async {
        print("\nAnother profile takes over while the server is asked about \(name)")
        let trackers = SiloServerTrackers.shared
        let otherKey = checkpointKey + "-other"
        clearCache()
        connect(VividCloudPreferences.testScope)
        connect(VividCloudPreferences.testScope + "-other")
        for key in [checkpointKey, otherKey] {
            var state = checkpoint(attempts: 0)
            state["pendingCompletions"] = (state["pendingCompletions"] as! [String: Any]).filter { $0.key == "t-1" }
            save(state, key)
        }
        let store = open()
        trackers.isHoldingRefresh = false
        trackers.holdsRefresh = true
        let sync = Task { await store.sync(force: true) }
        check(await waitUntil(20) { trackers.isHoldingRefresh }, "the answer is on its way")
        become("other")
        store.reload()
        let status = store.localStatus
        trackers.holdsRefresh = false
        await sync.value
        check(store.localStatus == status, "the other profile's status stays (\(store.localStatus))")
        let before = received()
        await store.sync(force: false)
        check(received() > before, "and its own check, already due, isn't put off")

        // The profile that asked, still in use, does wait after a failure.
        become("profile")
        store.reload()
        trackers.failRefresh = true
        await store.sync(force: true)
        trackers.failRefresh = false
        check(store.localStatus != status, "a failure for the profile in use still shows (\(store.localStatus))")
        let waiting = received()
        await store.sync(force: false)
        check(received() == waiting, "and its next check waits")
        SharedKeychain.values = [:]
        UserDefaults.standard.removeObject(forKey: checkpointKey)
        UserDefaults.standard.removeObject(forKey: otherKey)
    }
}

/// Stops a sync while it waits for the media server, by leaving Vivid or by
/// switching profile, before the answer arrives.
@MainActor func interrupt(_ store: any TrackerStore, bySwitchingProfile switches: Bool, release: () -> Void) async {
    HTTPClient.shared.isHoldingItem = false
    let sync = Task { await store.sync(force: false) }
    check(await waitUntil(20) { HTTPClient.shared.isHoldingItem }, "the answer is on its way")
    if switches {
        VividCloudPreferences.matchingActiveAccount?.profile?.id = "other"
        TokenStore.shared.auth.profileId = "other"
        store.reload()
    } else {
        sync.cancel()
    }
    release()
    await sync.value
    VividCloudPreferences.matchingActiveAccount?.profile?.id = "profile"
    TokenStore.shared.auth.profileId = "profile"
}

@MainActor var failures = 0
@MainActor func check(_ ok: Bool, _ what: String) {
    if !ok { failures += 1 }
    print(ok ? "  ✓ \(what)" : "  ✗ \(what)")
}
/// In real seconds.
@MainActor func waitUntil(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
    let end = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < end {
        if condition() { return true }
        await pause()
    }
    return condition()
}

// MARK: The simulation

extension SimklSyncStore: TrackerStore {}

@main @MainActor struct SimklSimulation {
    static let scope = VividCloudPreferences.testScope
    static let checkpointKey = "vivid.simkl.state.v1." + scope
    static let tokenKey = "vivid.simkl.tokens.v1." + scope
    /// The first profile's and the other one's.
    static var cacheFiles: [URL] {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return [] }
        return [scope, scope + "-other"].map {
            caches.appendingPathComponent("Simkl", isDirectory: true).appendingPathComponent("library-v1-\($0).json")
        }
    }
    static func removeCacheFiles() { for file in cacheFiles { try? FileManager.default.removeItem(at: file) } }

    @MainActor static func main() async {
        do {
            switch CommandLine.arguments.last {
            case "account": try await account()
            case "lost-saved": try await lostReplies([true])
            case "lost-cleared": try await lostReplies([false])
            case "removals": try await removals()
            case "upgrades": try await upgrades()
            case "undone": try await undone()
            case "ended": try await ended()
            default: check(false, "there's no such part")
            }
        } catch { check(false, "the simulation stopped: \(error)") }
        UserDefaults.standard.removeObject(forKey: checkpointKey)
        UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
        removeCacheFiles()
        print(failures == 0 ? "Simkl simulation passed." : "Simkl simulation failed: \(failures) checks.")
        exit(failures == 0 ? 0 : 1)
    }

    /// Like opening Vivid again: the checkpoint, the cached library and the
    /// Keychain carry over, and the next sync is due straight away unless
    /// `keepingSchedule` leaves the times saved by the last one.
    @MainActor static func relaunch(_ client: SimklClient, keepingSchedule: Bool = false) throws -> SimklSyncStore {
        if !keepingSchedule, let data = UserDefaults.standard.data(forKey: checkpointKey) {
            var state = try JSONDecoder().decode(SimklSyncStore.Checkpoint.self, from: data)
            state.lastAttempt = nil
            state.backoffUntil = nil
            UserDefaults.standard.set(try JSONEncoder().encode(state), forKey: checkpointKey)
        }
        return SimklSyncStore(client: client)
    }

    @MainActor static func ended() async throws {
        let fake = FakeSimkl.shared
        fake.lock.withLock {
            fake.remaining = 5000
            fake.approvesAtOnce = true
            for number in 1001...1009 {
                let ids: [String: Any] = ["simkl": number, "tmdb": String(number)]
                fake.titles[number] = .init(simkl: number, type: "movies", ids: ids, listed: ids, name: "Title \(number - 1000)", animeType: nil)
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeSimklProtocol.self]
        let client = SimklClient(configuration: configuration, clientID: "test-client")
        try await EndedSignInCheck(
            name: "Simkl", tracker: .simkl, checkpointKey: checkpointKey, accountID: 4242, resendsLostReply: true,
            open: { SimklSyncStore(client: client) },
            connect: {
                let tokens = SimklTokens(accessToken: fake.lock.withLock { fake.accessToken }, refreshToken: fake.refreshToken,
                                         expiresAt: Date().addingTimeInterval(604_800), scope: "media:read media:write")
                check(SimklSyncStore.writeTokens(tokens, key: tokenKey, SharedKeychain(audience: .currentUser)), "signed in")
            },
            refuse: { fake.lock.withLock { fake.refreshAllowed = false; fake.expireAccessToken() } },
            accept: { first in fake.lock.withLock { fake.refreshAllowed = true; fake.accountID = first ? 4242 : 5555 } },
            loseNextReply: { fake.lock.withLock { fake.losesHistoryReply = true } },
            plays: { fake.lock.withLock { fake.plays } },
            forget: { SimklSyncStore.forget(scope: scope) }
        ).run()

        print("\nSimkl turns a batch down late, after another account signed in")
        UserDefaults.standard.removeObject(forKey: checkpointKey)
        fake.lock.withLock { fake.refreshAllowed = true; fake.accountID = 4242; fake.plays = [] }
        let first = SimklTokens(accessToken: fake.lock.withLock { fake.accessToken }, refreshToken: fake.refreshToken,
                                expiresAt: Date().addingTimeInterval(604_800), scope: "media:read media:write")
        check(SimklSyncStore.writeTokens(first, key: tokenKey, SharedKeychain(audience: .currentUser)), "signed in")
        let store = SimklSyncStore(client: client)
        await store.completedWatch(contentID: "t-1", expected: TokenStore.shared.auth)
        fake.lock.withLock { fake.holdsHistory = true }
        let sync = Task { await store.sync(force: true) }
        check(await waitUntil(20) { fake.lock.withLock { fake.isHoldingHistory } }, "the batch is on its way")
        try await store.disconnect()
        fake.lock.withLock { fake.accountID = 5555 }
        store.beginSignIn()
        check(await waitUntil(20) { store.isConnected }, "the other account signs in")
        // Its own sync takes its turn first, and is skipped while the old one
        // runs. Later, it would still be running when the next check starts.
        await pause()
        fake.lock.withLock { fake.holdsHistory = false }
        await sync.value
        _ = await waitUntil(20) { !store.isSyncing }
        check(fake.lock.withLock { fake.plays }.isEmpty, "the first account's film isn't sent to it")
        SimklSyncStore.forget(scope: scope)

        let profiles = ProfileSwitchCheck(
            name: "Simkl", checkpointKey: checkpointKey, accountID: 4242,
            open: { SimklSyncStore(client: client) },
            connect: { scope in
                let tokens = SimklTokens(accessToken: fake.lock.withLock { fake.accessToken }, refreshToken: fake.refreshToken,
                                         expiresAt: Date().addingTimeInterval(604_800), scope: "media:read media:write")
                check(SimklSyncStore.writeTokens(tokens, key: "vivid.simkl.tokens.v1." + scope, SharedKeychain(audience: .currentUser)), "signed in")
            },
            received: { fake.lock.withLock { fake.plays.count + fake.watches.count + fake.planAdds.count + fake.removals.count } },
            clearCache: { removeCacheFiles() })
        fake.lock.withLock { fake.library = [:] }
        await profiles.run()
        fake.lock.withLock { fake.library = [:]; fake.holdsLookup = true }
        await profiles.during("Simkl looks up the last watchlist title, and fails", waiting: ["t-1"], watchlist: ["t-1"],
                              isHeld: { fake.lock.withLock { fake.isHoldingLookup } },
                              release: { fake.lock.withLock { fake.holdsLookup = false } })

        profiles.connect(scope)
        profiles.clearCache()
        let list: (ClosedRange<Int>) -> Void = { series in
            fake.lock.withLock {
                fake.library = [:]
                for number in series {
                    let ids: [String: Any] = ["simkl": 1000 + number, "tmdb": String(1000 + number)]
                    fake.titles[1000 + number] = .init(simkl: 1000 + number, type: "shows", ids: ids, listed: ids, name: "Title \(number)", animeType: nil)
                }
                for number in [5, 6, 7] + Array(series) { fake.put(1000 + number, "plantowatch") }
            }
        }
        await SearchLimitCheck(checkpointKey: checkpointKey, open: { SimklSyncStore(client: client) }, list: list).run()
        await ListedTitlesCheck(checkpointKey: checkpointKey, open: { SimklSyncStore(client: client) }, list: list,
                                received: { fake.lock.withLock { fake.planAdds.count + fake.removals.count } },
                                clearCache: { removeCacheFiles() }).run()

        let problems = fake.lock.withLock { fake.problems }
        check(problems.isEmpty, "nothing Simkl asks apps not to do: \(problems.joined(separator: "; "))")
    }

    nonisolated static let fake = FakeSimkl.shared
    static let server = HTTPClient.shared
    static let configuration = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeSimklProtocol.self]
        return configuration
    }()
    static var mark = 0
    static func since() -> [String] { fake.lock.withLock { Array(fake.requests[mark...]) } }
    static func step(_ title: String) { print(title); mark = fake.lock.withLock { fake.requests.count } }

    /// Signing in, the first sync, watches, single changes and disconnecting.
    static func account() async throws {
        let before = Date()
        let cancelled = Task { try await Task.sleep(for: .seconds(3600)) }
        cancelled.cancel()
        _ = await cancelled.result
        check(Date().timeIntervalSince(before) < 60, "a cancelled wait doesn't move the simulated clock on")
        let auth = TokenStore.shared.auth
        func movie(_ id: String, _ title: String, tmdb: String, imdb: String? = nil) -> ItemDetail {
            ItemDetail(contentId: id, type: "movie", title: title, tmdbId: tmdb, imdbId: imdb, userData: UserData(played: false))
        }
        server.items = [
            "m-inception": movie("m-inception", "Inception", tmdb: "27205", imdb: "tt1375666"),
            "m-arrival": movie("m-arrival", "Arrival", tmdb: "329865"),
            "m-heat": movie("m-heat", "Heat", tmdb: "949"),
            "m-tenet": movie("m-tenet", "Tenet", tmdb: "577922"),
            "m-dune": movie("m-dune", "Dune", tmdb: "693134"),
            "m-up": movie("m-up", "Up", tmdb: "14160"),
            "s-bebop": ItemDetail(contentId: "s-bebop", type: "series", title: "Cowboy Bebop", tmdbId: "30991"),
            "s-bb": ItemDetail(contentId: "s-bb", type: "series", title: "Breaking Bad", tmdbId: "1396", imdbId: "tt0903747", tvdbId: "81189"),
            "e-bb-101": ItemDetail(contentId: "e-bb-101", type: "episode", title: "Pilot", seriesId: "s-bb",
                                   seasonNumber: 1, episodeNumber: 1, userData: UserData(played: false)),
        ]
        server.watchlist = ["m-arrival", "s-bebop", "m-inception"]
        fake.lock.withLock {
            func title(_ simkl: Int, _ type: String, _ name: String, _ ids: [String: Any], listed: [String: Any]? = nil, anime: String? = nil) {
                var all = ids
                all["simkl"] = simkl
                var shown = listed ?? ids
                shown["simkl"] = simkl
                fake.titles[simkl] = .init(simkl: simkl, type: type, ids: all, listed: shown, name: name, animeType: anime)
            }
            title(472214, "movies", "Inception", ["tmdb": "27205", "imdb": "tt1375666"])
            title(1015859, "movies", "Dune", ["tmdb": "693134"])
            title(500, "movies", "Heat", ["tmdb": "949"])
            title(600, "movies", "Arrival", ["tmdb": "329865"])
            title(700, "movies", "Tenet", ["tmdb": "577922"])
            title(800, "movies", "Up", ["tmdb": "14160"])
            title(11121, "shows", "Breaking Bad", ["tmdb": "1396", "tvdb": "81189", "imdb": "tt0903747"])
            // Simkl often lists anime under anime IDs only.
            title(37089, "anime", "Cowboy Bebop", ["tmdb": "30991", "mal": "1"], listed: ["mal": "1"], anime: "tv")
            fake.put(472214, "plantowatch")
            fake.put(500, "plantowatch")
            fake.put(700, "plantowatch")
            fake.put(37089, "completed", watched: 26, lastWatched: "2026-01-02T00:00:00Z")
            fake.put(11121, "watching", watched: 3, lastWatched: "2026-02-03T00:00:00Z")
        }
        let client = SimklClient(configuration: configuration, clientID: "test-client")
        print("Simkl: Inception, Heat and Tenet on Plan to Watch; Cowboy Bebop completed (anime IDs only); Breaking Bad watching.")
        print("Server watchlist: Arrival, Cowboy Bebop, Inception.\n")

        step("1. Sign in with a code")
        var store = SimklSyncStore(client: client)
        store.reload()
        store.beginSignIn()
        check(await waitUntil(5) { store.signIn != nil }, "shows a code to approve")
        check(store.signIn?.userCode == "TEST-CODE" && store.signIn?.approvalURL.absoluteString == "https://simkl.com/pin?user_code=TEST-CODE",
              "the code is TEST-CODE and the approval link has it filled in")
        check(await waitUntil(20) { store.isConnected }, "connects once the code is approved, after one 'not yet' answer")
        check(since().filter { $0 == "POST /oauth2/token (poll)" }.count == 2, "checked for approval twice, five seconds apart")
        check(SharedKeychain.values[tokenKey]?.contains("simkl_rt_1") == true, "keeps the sign-in in this device's Keychain")

        step("\n2. First sync (starts by itself after signing in)")
        check(await waitUntil(30) { !store.isSyncing && store.status == "Watched history and watchlist are synced." },
              "finishes: \(store.status)")
        // It starts the moment sign-in finishes, so count from the start.
        let first = fake.lock.withLock { fake.requests }
        check(["movies", "shows", "anime"].allSatisfy { type in first.filter { $0 == "GET /sync/all-items/\(type)" }.count == 1 },
              "reads the whole library once, one type at a time")
        check(fake.planAdds == ["Arrival"], "adds Arrival, only on the server watchlist, to Plan to Watch (added: \(fake.planAdds))")
        check(server.watchlist.contains("m-heat") && server.watchlist.contains("m-tenet"), "adds Heat and Tenet from Plan to Watch to the server watchlist")
        check(fake.lock.withLock { fake.library[37089]?.status } == "completed", "leaves Cowboy Bebop completed: matched through Simkl's ID lookup, not moved back")
        check(!server.watchlist.contains("s-bb"), "doesn't add Breaking Bad, which Simkl has as Watching")
        check(fake.removals.isEmpty, "removes nothing")

        step("\n3. Sync now straight after")
        await store.sync(force: true)
        check(since().isEmpty, "waits a minute before another manual sync")

        step("\n4. Finish Dune and Breaking Bad S1E1")
        server.items["m-dune"]?.userData = UserData(played: true)
        server.items["e-bb-101"]?.userData = UserData(played: true)
        await store.completedWatch(contentID: "m-dune", expected: auth)
        await store.completedWatch(contentID: "e-bb-101", expected: auth)
        store = try relaunch(client)
        await store.sync()
        let watched = since()
        check(fake.watches == ["Dune", "Breaking Bad S1E1"], "sends both watches in one batch (\(fake.watches))")
        check(watched.filter { $0 == "POST /sync/history" }.count == 1, "uses one history request")
        let body = fake.lock.withLock { fake.lastHistoryBody }
        let sentMovie = (body["movies"] as? [[String: Any]])?.first
        let sentShow = (body["shows"] as? [[String: Any]])?.first
        check((sentMovie?["ids"] as? [String: Any])?["tmdb"] as? String == "693134" && sentMovie?["watched_at"] != nil,
              "Dune goes by its TMDb ID with the time it finished")
        check((sentShow?["ids"] as? [String: Any])?["tvdb"] as? String == "81189"
              && ((sentShow?["seasons"] as? [[String: Any]])?.first?["number"] as? Int) == 1,
              "the episode goes by the show's IDs with season 1, episode 1")
        check(watched.contains("GET /sync/all-items/movies since last sync") && !watched.contains("GET /sync/all-items/movies"),
              "reads only what changed since the last sync")
        check(fake.lock.withLock { fake.library[11121]?.watched } == 4, "Simkl now counts four Breaking Bad episodes")

        step("\n5. Nothing changed")
        await store.completedWatch(contentID: "m-dune", expected: auth)
        store = try relaunch(client)
        await store.sync()
        mark = fake.lock.withLock { fake.requests.count }
        store = try relaunch(client)
        await store.sync()
        check(since() == ["GET /sync/activities"], "an idle sync is one request: \(since())")
        check(fake.watches.count == 2, "doesn't send Dune again")

        step("\n6. Take Inception (unwatched) off the server watchlist")
        server.watchlist.removeAll { $0 == "m-inception" }
        await store.watchlistChanged(expected: auth)
        store = try relaunch(client)
        await store.sync()
        check(fake.removals == ["Inception"], "removes Inception from Plan to Watch, by its Simkl ID")

        step("\n6b. Tenet stays on the server watchlist but its listing hides it")
        server.hidden = ["m-tenet"]
        let writesBefore = server.writes
        for _ in 0..<2 {
            store = try relaunch(client)
            await store.sync()
        }
        check(server.watchlist.contains("m-tenet") && server.writes == writesBefore,
              "doesn't add Tenet to the server again or remove it (\(server.writes.dropFirst(writesBefore.count)))")
        check(fake.removals == ["Inception"], "and doesn't take it off Plan to Watch (removed: \(fake.removals))")
        server.hidden = []

        step("\n7. Heat is watched in another app, then taken off the server watchlist")
        fake.lock.withLock { fake.watchedElsewhere(500) }
        store = try relaunch(client)
        await store.sync()
        check(server.watchlist.contains("m-heat"), "keeps Heat on the server watchlist after Simkl moves it to Completed")
        server.watchlist.removeAll { $0 == "m-heat" }
        store = try relaunch(client)
        await store.sync()
        check(fake.removals == ["Inception"] && fake.lock.withLock { fake.library[500]?.status } == "completed",
              "never removes Heat from Simkl, because it has been watched")

        step("\n8. Tenet is deleted on Simkl")
        fake.lock.withLock { fake.deletedElsewhere(700) }
        store = try relaunch(client)
        await store.sync()
        check(since().contains("GET /sync/all-items/movies (IDs only)"), "compares the list of Simkl IDs")
        check(!server.watchlist.contains("m-tenet"), "takes Tenet off the server watchlist")

        step("\n9. Simkl answers the removal check with an empty list")
        fake.lock.withLock {
            fake.brokenIDsReply = true
            _ = fake.touch("movies", "removed_from_list")
        }
        store = try relaunch(client)
        await store.sync()
        fake.lock.withLock { fake.brokenIDsReply = false }
        let reread = since()
        check(reread.contains("GET /sync/all-items/movies (IDs only)") && reread.contains("GET /sync/all-items/movies"),
              "doesn't trust it, and reads the movies again in full")
        check(server.watchlist.contains("m-arrival"), "Arrival stays on the server watchlist")

        step("\n9b. Simkl's ID lookup fails for a new watchlist title")
        server.watchlist.append("m-up")
        fake.lock.withLock { fake.lookupFailures = [408, 503, 429] }
        await store.watchlistChanged(expected: auth)
        store = try relaunch(client)
        await store.sync()
        check(since().filter { $0 == "GET /redirect" }.count == 1 && !fake.planAdds.contains("Up"),
              "leaves Up alone after a timed-out lookup")
        // Nothing else changes, so only the failed lookup brings the watchlist back.
        mark = fake.lock.withLock { fake.requests.count }
        store = try relaunch(client)
        await store.sync()
        check(since().contains("GET /redirect") && !fake.planAdds.contains("Up"), "tries again on the next check, and leaves it alone when Simkl is down")
        store = try relaunch(client)
        await store.sync()
        check(store.status == "Simkl is busy. Sync will try again shortly." && !fake.planAdds.contains("Up"),
              "a throttled lookup pauses the check for a few minutes: \(store.status)")
        store = try relaunch(client)
        await store.sync()
        check(fake.planAdds.last == "Up", "adds Up to Plan to Watch once the lookup works, without waiting for the daily reset")

        step("\n9c. A sync fails, then Vivid is opened again")
        fake.lock.withLock { fake.failedActivities = 1 }
        server.items["m-up"]?.userData = UserData(played: true)
        store = try relaunch(client)
        await store.sync()
        check(since() == ["GET /sync/activities"] && store.status == "Simkl is unavailable. Sync will try again later.",
              "stops at the failed request: \(store.status)")
        mark = fake.lock.withLock { fake.requests.count }
        await store.completedWatch(contentID: "m-up", expected: auth)
        store = try relaunch(client, keepingSchedule: true)
        await store.sync()
        check(since().isEmpty, "waits out the backoff after opening again, even with a watch to send")
        store = try relaunch(client)
        await store.sync()
        check(fake.watches.last == "Up" && store.status == "Watched history and watchlist are synced.",
              "sends Up once the backoff ends: \(store.status)")

        step("\n10. The access token expires")
        fake.lock.withLock { fake.expireAccessToken() }
        store = try relaunch(client)
        await store.sync()
        check(since().contains("POST /oauth2/token (renew)"), "renews the token once")
        check(store.isConnected && store.status == "Watched history and watchlist are synced.", "and finishes the sync: \(store.status)")
        check(SharedKeychain.values[tokenKey]?.contains(fake.lock.withLock { fake.accessToken }) == true, "saves the new token")

        step("\n11. Vivid is removed from Simkl's Connected Apps")
        fake.lock.withLock {
            fake.refreshAllowed = false
            fake.expireAccessToken()
        }
        store = try relaunch(client)
        await store.sync()
        check(!store.isConnected && store.signInMessage == "Your Simkl sign-in has ended. Sign in again to keep syncing.",
              "signs out and says so: \(store.signInMessage ?? "no message")")
        check(SharedKeychain.values[tokenKey] == nil, "deletes the sign-in from Keychain")

        step("\n12. Sign in again")
        fake.lock.withLock { fake.refreshAllowed = true }
        store.beginSignIn()
        check(await waitUntil(20) { store.isConnected }, "connects")
        store = try relaunch(client)
        await store.sync()
        let again = since()
        check(!again.contains { $0.hasPrefix("GET /sync/all-items/") && !$0.contains("since last sync") && !$0.contains("IDs only") },
              "carries on from the saved library instead of reading it all again")
        check(fake.planAdds == ["Arrival", "Up"] && fake.removals == ["Inception"], "and changes nothing on either list")

        step("\n13. Simkl's daily allowance runs low")
        fake.lock.withLock {
            fake.remaining = 20
            fake.watchedElsewhere(600)
        }
        store = try relaunch(client)
        await store.sync()
        check(store.status == "Simkl’s daily request limit was reached. Sync will continue after it resets.",
              "stops before it runs out: \(store.status)")
        let used = fake.lock.withLock { fake.requests.count }
        store = try relaunch(client)
        await store.sync()
        await store.sync(force: true)
        check(fake.lock.withLock { fake.requests.count } == used, "and doesn't try again until Simkl resets it")

        step("\n14. Disconnect")
        let signedIn = SharedKeychain.values[tokenKey]
        try await store.disconnect()
        check(await waitUntil(5) { fake.lock.withLock { fake.revoked } == ["simkl_rt_1"] }, "ends the sign-in on Simkl")
        check(!store.isConnected && SharedKeychain.values[tokenKey] == nil, "and removes it from this device")

        step("\n15. A Silo server that syncs Simkl itself")
        SharedKeychain.values[tokenKey] = signedIn
        store.reload()
        check(store.hasLocalConnection, "starts from this device's own sign-in")
        SiloServerTrackers.shared.connected = [.simkl]
        let beforeServer = fake.lock.withLock { fake.requests.count }
        await store.refreshServer()
        check(await waitUntil(5) { fake.lock.withLock { fake.revoked }.count == 2 }, "ends this device's sign-in on Simkl")
        check(SharedKeychain.values[tokenKey] == nil && UserDefaults.standard.data(forKey: checkpointKey) == nil,
              "and removes it and its sync state from this device")
        check(!store.hasLocalConnection && store.isConnected && store.isServerManaged, "shows the server's connection")
        check(fake.lock.withLock { fake.requests.count } == beforeServer + 1, "with no Simkl call but the revoke")
        try await store.disconnect()
        check(SiloServerTrackers.shared.disconnected == [.simkl] && !store.isConnected, "Disconnect goes to the server")
        acrossTheRun()
    }

    // The parts below each sign in and start from forty matched titles.
    static let all = Set((1...40).map { "w-\($0)" })
    static let client = SimklClient(configuration: configuration, clientID: "test-client")
    static var store = SimklSyncStore(client: client)

    static func setUpLists() {
        let tokens = SimklTokens(accessToken: fake.accessToken, refreshToken: fake.refreshToken,
                                 expiresAt: Date().addingTimeInterval(604_800), scope: "media:read media:write")
        check(SimklSyncStore.writeTokens(tokens, key: tokenKey, SharedKeychain(audience: .currentUser)), "signed in")
        // Ten movies, then shows, then eight anime.
        for number in 1...40 {
            server.items["w-\(number)"] = ItemDetail(contentId: "w-\(number)", type: number > 10 ? "series" : "movie",
                                                     title: "Title \(number)", tmdbId: String(1000 + number))
        }
        fake.lock.withLock {
            fake.remaining = 5000
            for number in 1001...1040 {
                let ids: [String: Any] = ["simkl": number, "tmdb": String(number)]
                fake.titles[number] = .init(simkl: number, type: number > 1032 ? "anime" : number > 1010 ? "shows" : "movies", ids: ids, listed: ids,
                                             name: "Title \(number - 1000)", animeType: number > 1032 ? "tv" : nil)
            }
        }
    }
    static func clearCache() { removeCacheFiles() }
    static func pass() async throws { store = try relaunch(client); await store.sync() }
    /// Both lists hold all forty, and a sync has confirmed it.
    static func matched() async throws {
        UserDefaults.standard.set(try JSONEncoder().encode(SimklSyncStore.Checkpoint(accountID: 4242)), forKey: checkpointKey)
        clearCache()
        server.watchlist = all.sorted()
        fake.lock.withLock {
            fake.library = [:]
            for number in 1...40 { fake.put(1000 + number, "plantowatch") }
        }
        try await pass()
        let state = try JSONDecoder().decode(SimklSyncStore.Checkpoint.self, from: UserDefaults.standard.data(forKey: checkpointKey)!)
        check(state.watchlist.count == 40 && state.watchlist.values.allSatisfy { $0.local && $0.remote }, "forty titles are matched")
        fake.lock.withLock { fake.removals = [] }
    }
    static func planned() -> Int { fake.lock.withLock { fake.library.count } }

    /// Each type is read twice in a pass: the ID list then the full read
    /// with a cache. Without one there are two full reads, then the ID list.
    static func lostReplies(_ savedLibrary: [Bool]) async throws {
        step("\n16. Forty matched titles, and Simkl loses them for a moment")
        setUpLists()
        for cached in savedLibrary {
            let what = cached ? "with the saved library" : "with the saved library cleared"
            func lose(_ replies: [Bool], types: [String] = ["movies", "shows", "anime"]) async throws {
                if !cached { clearCache() }
                fake.lock.withLock {
                    for type in types {
                        fake.lost[type] = replies
                        _ = fake.touch(type, "removed_from_list")
                    }
                }
                try await pass()
                fake.lock.withLock { fake.lost = [:] }
            }
            try await matched()
            try await lose([true])
            check(Set(server.watchlist) == all && planned() == 40, "\(what), one empty answer takes nothing off (\(server.watchlist.count) left)")
            if !cached {
                try await lose([true, true])
                check(Set(server.watchlist) == all && planned() == 40,
                      "\(what), two empty full reads take nothing off that the ID list still has (\(server.watchlist.count) left)")
            }
            if !cached {
                // The ID list puts back what was planned, not what was
                // watched, so the library is read again before it's trusted.
                try await matched()
                server.items["w-41"] = ItemDetail(contentId: "w-41", type: "movie", title: "Title 41", tmdbId: "1041")
                fake.lock.withLock {
                    let ids: [String: Any] = ["simkl": 1041, "tmdb": "1041"]
                    fake.titles[1041] = .init(simkl: 1041, type: "movies", ids: ids, listed: ids, name: "Title 41", animeType: nil)
                    fake.put(1041, "completed", lastWatched: "2026-01-02T00:00:00Z")
                }
                for addsFirst in [false, true] {
                    if addsFirst { server.watchlist.append("w-41") }
                    try await lose([true, true])
                    if !addsFirst { server.watchlist.append("w-41") }
                    for _ in 0..<2 { try await pass() }
                    check(fake.lock.withLock { fake.library[1041]?.status } == "completed",
                          "\(what), a finished title both reads left out isn't moved to Plan to Watch when it's added in Vivid \(addsFirst ? "before" : "after") them")
                    server.watchlist.removeAll { $0 == "w-41" }
                    try await pass()
                }
                // The same for two whole checks in a row.
                server.watchlist.append("w-41")
                try await lose([true, true])
                fake.lock.withLock { for type in ["movies", "shows", "anime"] { fake.lost[type] = [true, true] } }
                try await pass()
                fake.lock.withLock { fake.lost = [:] }
                try await pass()
                check(fake.lock.withLock { fake.library[1041]?.status } == "completed", "nor when two checks in a row leave it out")

                // A film Vivid never had, left out of the read on its own:
                // everything expected is there, so nothing looks wrong.
                try await matched()
                fake.lock.withLock {
                    fake.put(1041, "completed", lastWatched: "2026-01-02T00:00:00Z")
                    fake.omitted = [1041]
                }
                clearCache()
                server.watchlist.append("w-41")
                try await pass()
                fake.lock.withLock { fake.omitted = [] }
                check(fake.lock.withLock { fake.library[1041]?.status } == "completed", "nor when it's the only one a read leaves out")

                // Everything else is really gone, from the server too, so the
                // library stays empty, which mustn't hold a new title back.
                let everything = server.items
                for number in 1...41 { server.items["w-\(number)"] = nil }
                fake.lock.withLock { for number in 1...41 { fake.deletedElsewhere(1000 + number) } }
                clearCache()
                server.items["w-42"] = ItemDetail(contentId: "w-42", type: "movie", title: "Title 42", tmdbId: "1042")
                fake.lock.withLock {
                    let ids: [String: Any] = ["simkl": 1042, "tmdb": "1042"]
                    fake.titles[1042] = .init(simkl: 1042, type: "movies", ids: ids, listed: ids, name: "Title 42", animeType: nil)
                }
                server.watchlist = ["w-42"]
                for _ in 0..<3 { try await pass() }
                check(fake.lock.withLock { fake.library[1042]?.status } == "plantowatch", "a new title still goes to Simkl after everything else has gone")
                let settled = fake.lock.withLock { fake.requests.count }
                try await pass()
                check(fake.lock.withLock { fake.requests.count } - settled <= 1, "and the library isn't read again and again")
                server.items = everything
                server.items["w-41"] = nil
                fake.lock.withLock { fake.titles[1041] = nil; fake.titles[1042] = nil }
                try await matched()
            }
            try await lose(cached ? [true, true] : [true, true, true])
            check(server.watchlist.count == 30, "\(what), a whole check of them takes ten at most (\(server.watchlist.count) left)")
            try await pass()
            check(Set(server.watchlist) == all && planned() == 40, "and the next check reads again and puts them back (\(server.watchlist.count))")
            server.watchlist.removeAll { $0 == "w-3" }
            try await lose([true])
            for _ in 0..<2 { try await pass() }
            check(Set(server.watchlist) == all.subtracting(["w-3"]) && planned() == 39, "a title taken off in Vivid meanwhile stays off, and leaves Simkl")

            // Every reply cut short, for as many reads as a check makes.
            try await matched()
            if !cached { clearCache() }
            fake.lock.withLock {
                fake.cutShort = true
                for type in ["movies", "shows", "anime"] { _ = fake.touch(type, "removed_from_list") }
            }
            try? await pass()
            fake.lock.withLock { fake.cutShort = false }
            check(Set(server.watchlist) == all && planned() == 40,
                  "\(what), replies cut short take nothing off (\(server.watchlist.count) left)")

            // Finished on Simkl, which leaves it out of what changed, and
            // taken off in Vivid. A removal would delete that watch.
            try await matched()
            fake.lock.withLock { fake.watchedElsewhere(1005) }
            server.watchlist.removeAll { $0 == "w-5" }
            fake.lock.withLock { fake.lost["movies"] = [true] }
            if cached {
                for _ in 0..<3 {
                    try await pass()
                    fake.lock.withLock { fake.lost = [:] }
                }
                check(fake.lock.withLock { fake.library[1005]?.status } == "completed",
                      "\(what), a film finished on Simkl keeps its history when Simkl leaves it out of what changed")
                check(!server.watchlist.contains("w-5"), "and it stays off in Vivid")
            }
            fake.lock.withLock { fake.lost = [:] }

            try await matched()
            server.watchlist.removeAll { ["w-1", "w-9"].contains($0) }
            try await lose([true, true])
            for _ in 0..<3 { try await pass() }
            check(Set(server.watchlist) == all.subtracting(["w-1", "w-9"]) && planned() == 38,
                  "two taken off in Vivid during a whole check of empty answers stay off, and leave Simkl")

            try await matched()
            let kept = Set((1...20).map { "w-\($0)" })
            fake.lock.withLock { for number in 21...40 { fake.deletedElsewhere(1000 + number) } }
            try await lose([false, true])
            check(Set(server.watchlist).isSuperset(of: kept), "half the list goes and a second answer is empty: titles in either answer stay")
            for _ in 0..<2 { try await pass() }
            check(Set(server.watchlist) == kept && planned() == 20, "and the genuine removals still arrive (\(server.watchlist.count) left)")

            for type in ["movies", "shows", "anime"] {
                try await matched()
                try await lose([true], types: [type])
                check(Set(server.watchlist) == all && planned() == 40, "only \(type) missing is noticed beside the rest (\(server.watchlist.count) left)")
            }
        }

        acrossTheRun()
    }

    static func removals() async throws {
        setUpLists()
        step("\n17. Simkl leaves out its timestamps while the saved library is cleared")
        try await matched()
        clearCache()
        fake.lock.withLock { fake.missingTimestamps = true }
        try await pass()
        fake.lock.withLock { fake.missingTimestamps = false }
        check(Set(server.watchlist) == all, "reads the library rather than calling it empty (\(server.watchlist.count) left)")

        step("\n18. Plan to Watch is really cleared")
        for cached in [true, false] {
            try await matched()
            if !cached { clearCache() }
            fake.lock.withLock { for number in 1...40 { fake.deletedElsewhere(1000 + number) } }
            var left: [Int] = []
            for _ in 0..<5 { try await pass(); left.append(server.watchlist.count) }
            check(left == [30, 20, 10, 0, 0], "arrives over several checks: \(left)")
            mark = fake.lock.withLock { fake.requests.count }
            try await pass()
            check(since() == ["GET /sync/activities"], "then an idle check is one request again: \(since())")
        }

        step("\n18b. A title taken off in Vivid was watched elsewhere, and a full read leaves it out")
        try await matched()
        server.watchlist.removeAll { $0 == "w-1" }
        fake.lock.withLock {
            for number in 2...10 { fake.deletedElsewhere(1000 + number) }
            // Watched after Vivid asked what had changed, so nothing says so yet.
            fake.library[1001]?.status = "completed"
            fake.library[1001]?.lastWatched = "2026-12-01T09:00:00Z"
            fake.omitted = [1001]
        }
        try await pass()
        check(fake.lock.withLock { fake.removals.isEmpty }, "nothing is taken off Simkl on what the last check knew")
        fake.lock.withLock { fake.omitted = [] }
        for _ in 0..<2 { try await pass() }
        check(fake.lock.withLock { fake.removals.isEmpty && fake.library[1001]?.lastWatched != nil }, "and its watch history stays once it's read again")

        step("\n18c. The same, but it's taken off in Vivid only after that check")
        try await matched()
        fake.lock.withLock {
            for number in 2...10 { fake.deletedElsewhere(1000 + number) }
            fake.library[1001]?.status = "completed"
            fake.library[1001]?.lastWatched = "2026-12-01T09:00:00Z"
            fake.omitted = [1001]
        }
        try await pass()
        fake.lock.withLock { fake.omitted = [] }
        server.watchlist.removeAll { $0 == "w-1" }
        for _ in 0..<3 { try await pass() }
        check(fake.lock.withLock { fake.removals.isEmpty && fake.library[1001]?.lastWatched != nil }, "its watch history stays")

        for later in ["a day later", "after it changes on Simkl"] {
            step("\n18d. The same, never watched, and every full read leaves it out until \(later)")
            try await matched()
            fake.lock.withLock {
                for number in 2...10 { fake.deletedElsewhere(1000 + number) }
                fake.omitted = [1001]
            }
            try await pass()
            server.watchlist.removeAll { $0 == "w-1" }
            for _ in 0..<3 { try await pass() }
            mark = fake.lock.withLock { fake.requests.count }
            for _ in 0..<2 { try await pass() }
            check(!since().contains { $0.hasPrefix("GET /sync/all-items/") }, "the library isn't read over and over for it: \(since())")
            fake.lock.withLock { fake.omitted = [] }
            if later == "a day later" {
                var library = try JSONSerialization.jsonObject(with: Data(contentsOf: cacheFiles[0])) as! [String: Any]
                if library["rereadAfter"] != nil { library["rereadAfter"] = 0 }
                try JSONSerialization.data(withJSONObject: library).write(to: cacheFiles[0])
            } else {
                fake.lock.withLock { fake.put(1001, "plantowatch") }
            }
            for _ in 0..<3 { try await pass() }
            check(!server.watchlist.contains("w-1"), "it doesn't come back to Vivid")
            check(fake.lock.withLock { fake.library[1001] == nil && fake.removals == ["Title 1"] }, "and leaves Simkl")
        }

        step("\n18e. A title has left both the server and Simkl, and was the last of its type")
        try await matched()
        fake.lock.withLock { for number in 34...40 { fake.deletedElsewhere(1000 + number) } }
        for _ in 0..<3 { try await pass() }
        let kept33 = server.items.removeValue(forKey: "w-33")
        server.watchlist.removeAll { $0 == "w-33" }
        fake.lock.withLock { fake.deletedElsewhere(1033) }
        clearCache()
        server.watchlist.removeAll { $0 == "w-1" }
        for _ in 0..<4 { try await pass() }
        check(fake.lock.withLock { fake.library[1001] == nil }, "another title taken off in Vivid still leaves Simkl")
        mark = fake.lock.withLock { fake.requests.count }
        try await pass()
        check(since() == ["GET /sync/activities"], "and an idle check is one request again: \(since())")
        server.items["w-33"] = kept33
        acrossTheRun()
    }

    static func upgrades() async throws {
        setUpLists()
        /// What App Store 1.0.3 saved for these titles, in its own format, with
        /// a watch waiting. Only `cache` says whether it kept the library.
        func upgrade(_ numbers: [Int], cache keepsLibrary: Bool, complete: Bool = false) async throws {
            server.watchlist = numbers.map { "w-\($0)" }
            fake.lock.withLock {
                fake.library = [:]
                for number in numbers { fake.put(1000 + number, "plantowatch") }
                fake.removals = []
                fake.plays = []
            }
            clearCache()
            // For Simkl's current timestamps only.
            UserDefaults.standard.set(try JSONEncoder().encode(SimklSyncStore.Checkpoint(accountID: 4242)), forKey: checkpointKey)
            try await pass()
            let library = try JSONSerialization.jsonObject(with: Data(contentsOf: cacheFiles[0])) as! [String: Any]
            clearCache()
            if keepsLibrary {
                try JSONSerialization.data(withJSONObject: ["accountID": 4242, "activities": library["activities"]!,
                                                            "items": complete ? library["items"]! : [String: Any]()] as [String: Any])
                    .write(to: cacheFiles[0])
            }
            let entries = numbers.map { number in
                #""w-\#(number)":{"ids":{"simkl":\#(1000 + number),"tmdb":"\#(1000 + number)"},"kind":"\#(number > 10 ? "show" : "movie")","local":true,"remote":true}"#
            }
            let checked = Date().addingTimeInterval(-25 * 3600).timeIntervalSinceReferenceDate
            let old = #"{"accountID":4242,"exported":{},"failures":0,"lastFullWatchlistCheck":\#(checked),"pendingCompletions":{"t-40":{"attempts":0,"watchedAt":"2026-12-01T08:00:00Z"}},"skipped":[],"unmapped":[],"unmatched":{},"watchlist":{\#(entries.joined(separator: ","))},"watchlistWorkPending":false}"#
            UserDefaults.standard.set(Data(old.utf8), forKey: checkpointKey)
            server.items["t-40"] = ItemDetail(contentId: "t-40", type: "movie", title: "Title 40", tmdbId: "1009", userData: UserData(played: true))
            server.writes = []
        }

        step("\n18f. App Store 1.0.3 kept no library and no types, and the anime list comes back empty once")
        try await upgrade([11, 33], cache: false)
        fake.lock.withLock { fake.lost = ["anime": [true]] }
        try await pass()
        fake.lock.withLock { fake.lost = [:] }
        check(server.watchlist == ["w-11", "w-33"] && server.writes.isEmpty, "the anime stays beside the ordinary series (\(server.watchlist))")
        check(fake.lock.withLock { fake.plays.count } == 1, "and the waiting watch is sent")
        try await upgrade([11, 33], cache: false)
        fake.lock.withLock { fake.deletedElsewhere(1033) }
        try await pass()
        check(server.watchlist == ["w-11"], "one really taken off Simkl still leaves Vivid at that check")

        step("\n18g. App Store 1.0.3 saved an empty library just before the update, and Simkl has recovered")
        for stopped in [false, true] {
            try await upgrade(Array(1...6), cache: true)
            if stopped {
                server.heldItem = "w-6"
                await interrupt(try relaunch(client), bySwitchingProfile: false) { server.heldItem = nil }
            }
            for _ in 0..<2 { try await pass() }
            check(server.watchlist.count == 6 && server.writes.isEmpty && planned() >= 6,
                  "nothing leaves either list\(stopped ? ", even if the first check is stopped" : "") (\(server.watchlist.count) left)")
            check(store.isConnected && fake.lock.withLock { fake.plays.count } == 1, "the sign-in is kept and the waiting watch is sent")
        }
        mark = fake.lock.withLock { fake.requests.count }
        try await pass()
        check(since() == ["GET /sync/activities"], "and the library is read again only once: \(since())")
        try await upgrade(Array(1...6), cache: true)
        fake.lock.withLock { for number in 1...2 { fake.deletedElsewhere(1000 + number) } }
        try await pass()
        check(server.watchlist == ["w-3", "w-4", "w-5", "w-6"], "two really taken off Simkl leave Vivid at the first check (\(server.watchlist))")

        /// The saved library as the version before `isChecked` left it.
        func makeOlder() throws {
            var library = try JSONSerialization.jsonObject(with: Data(contentsOf: cacheFiles[0])) as! [String: Any]
            library["isChecked"] = nil
            library["rereadAfter"] = nil
            try JSONSerialization.data(withJSONObject: library).write(to: cacheFiles[0])
        }
        func fullReads() -> Int { since().filter { $0 == "GET /sync/all-items/movies" }.count }
        for copy in ["App Store 1.0.3 left a good library", "The last version left a good library", "The saved library is cleared"] {
            // An ordinary series, and an anime 1.0.3 kept no type for.
            for number in [12, 35] {
                step("\n18h. \(copy), and full reads leave out Title \(number)")
                let untyped = copy.contains("1.0.3")
                let numbers = untyped ? Array(1...20) + Array(33...40) : Array(1...40)
                if untyped { try await upgrade(numbers, cache: true, complete: true) } else { try await matched() }
                if copy.contains("last version") { try makeOlder() } else if !untyped { clearCache() }
                server.writes = []
                server.pagesRead = [:]
                mark = fake.lock.withLock { fake.requests.count }
                fake.lock.withLock { fake.omitted = [1000 + number]; fake.library[1002] = nil }
                try await pass()
                check(server.writes == ["DELETE w-2"] && server.watchlist.count == numbers.count - 1,
                      "only Title 2, really taken off Simkl, leaves Vivid (\(server.writes))")
                let state = try JSONDecoder().decode(SimklSyncStore.Checkpoint.self, from: UserDefaults.standard.data(forKey: checkpointKey)!)
                check(state.watchlist["w-\(number)"]?.type == (number == 35 ? "anime" : "shows"), "Title \(number)'s type is known")
                for _ in 0..<2 { try await pass() }
                check(server.writes == ["DELETE w-2"] && fullReads() == (untyped ? 2 : 1),
                      "later checks change nothing and don't read the library again (\(fullReads()))")
                check(server.pagesRead[""] == nil, "the server isn't searched for a title with no name")
                fake.lock.withLock { fake.omitted = []; fake.deletedElsewhere(1000 + number) }
                try await pass()
                check(!server.watchlist.contains("w-\(number)"), "once it's really taken off Simkl, it leaves Vivid")
            }
        }

        for cleared in [false, true] {
            step("\n18i. A title taken off in Vivid is waiting when the saved library is \(cleared ? "cleared" : "from an older version")")
            try await matched()
            fake.lock.withLock {
                for number in 2...10 { fake.deletedElsewhere(1000 + number) }
                fake.omitted = [1001]
            }
            try await pass()
            server.watchlist.removeAll { $0 == "w-1" }
            try await pass()
            if cleared { clearCache() } else { try makeOlder() }
            for _ in 0..<2 { try await pass() }
            mark = fake.lock.withLock { fake.requests.count }
            for _ in 0..<2 { try await pass() }
            check(!since().contains { $0.hasPrefix("GET /sync/all-items/") }, "one more read, then it waits: \(since())")
            fake.lock.withLock { fake.omitted = []; fake.put(1001, "plantowatch") }
            for _ in 0..<2 { try await pass() }
            check(!server.watchlist.contains("w-1"), "it doesn't come back to Vivid")
            check(fake.lock.withLock { fake.library[1001] == nil && fake.removals == ["Title 1"] }, "and leaves Simkl")
        }

        acrossTheRun()
    }

    static func undone() async throws {
        setUpLists()
        step("\n19. Three titles are taken off Plan to Watch")
        for cached in [true, false] {
            try await matched()
            if !cached { clearCache() }
            fake.lock.withLock { for number in 1...3 { fake.deletedElsewhere(1000 + number) } }
            mark = fake.lock.withLock { fake.requests.count }
            try await pass()
            check(Set(server.watchlist) == all.subtracting(["w-1", "w-2", "w-3"]), "leaves Vivid at the next check")
            check(since().filter { $0 == "GET /sync/all-items/movies" }.count == (cached ? 0 : 1), "without a second read")
        }

        step("\n20. A title is taken off Plan to Watch, and the check that sees it is stopped at the last title")
        for switches in [false, true] {
            try await matched()
            fake.lock.withLock { fake.deletedElsewhere(1001) }
            server.heldItem = "w-9"
            await interrupt(try relaunch(client), bySwitchingProfile: switches) { server.heldItem = nil }
            try await pass()
            check(Set(server.watchlist) == all.subtracting(["w-1"]),
                  "it leaves Vivid at the next check after \(switches ? "a profile switch" : "leaving Vivid") (\(server.watchlist.count) left)")
        }

        for provider in [MediaServerProvider.silo, .emby] {
            step("\n21. A watchlist change is undone in Vivid before the next check (\(provider))")
            MediaServerProvider.current = provider
            defer { MediaServerProvider.current = .silo }
            server.items["w-43"] = ItemDetail(contentId: "w-43", type: "movie", title: "Title 43", tmdbId: "1043", userData: UserData(played: false))
            func status(_ simkl: Int) -> String? { fake.lock.withLock { fake.library[simkl]?.status } }
            func removals() -> [String] { fake.lock.withLock { fake.removals } }
            /// Title 43 is known to Simkl, but isn't on either list.
            func start() async throws {
                fake.lock.withLock {
                    let ids: [String: Any] = ["simkl": 1043, "tmdb": "1043"]
                    fake.titles[1043] = .init(simkl: 1043, type: "movies", ids: ids, listed: ids, name: "Title 43", animeType: nil)
                }
                try await matched()
            }
            for cleared in provider == .silo ? [false, true] : [false] {
                let when = cleared ? " with the saved library cleared" : ""
                try await start()
                server.watchlist.append("w-43")
                try await pass()
                check(status(1043) == "plantowatch", "Title 43 is added in Vivid, and goes to Simkl")
                server.watchlist.removeAll { $0 == "w-43" }
                if cleared { clearCache() }
                for _ in 0..<2 { try await pass() }
                check(status(1043) == nil && removals() == ["Title 43"], "taken off again, it leaves Simkl\(when) (\(removals()))")
                check(Set(server.watchlist) == all, "and doesn't come back to Vivid")

                try await start()
                server.watchlist.removeAll { $0 == "w-2" }
                try await pass()
                check(status(1002) == nil, "Title 2 is taken off in Vivid, and leaves Simkl")
                server.watchlist.append("w-2")
                if cleared { clearCache() }
                for _ in 0..<2 { try await pass() }
                check(status(1002) == "plantowatch" && Set(server.watchlist) == all, "added back, it returns to Simkl\(when)")
            }

            try await start()
            server.watchlist.append("w-43")
            try await pass()
            fake.lock.withLock { fake.watchedElsewhere(1043) }
            server.watchlist.removeAll { $0 == "w-43" }
            for _ in 0..<2 { try await pass() }
            check(status(1043) == "completed" && removals().isEmpty, "one finished on Simkl since Vivid added it keeps its history")

            // Simkl already plans it, which the read leaves out, so Vivid
            // doesn't add it and mustn't take it off either.
            try await start()
            fake.lock.withLock { fake.put(1043, "plantowatch"); fake.omitted = [1043]; fake.planAdds = [] }
            server.watchlist.append("w-43")
            try await pass()
            check(fake.lock.withLock { fake.planAdds.isEmpty }, "one Simkl already plans isn't added")
            fake.lock.withLock { fake.omitted = []; fake.put(1043, "plantowatch") }
            server.watchlist.removeAll { $0 == "w-43" }
            for _ in 0..<2 { try await pass() }
            check(status(1043) == "plantowatch" && removals().isEmpty, "nor taken off, as Vivid never put it there")
            server.items["w-43"] = nil
        }

        for (status, tries, wait) in [(429, 3, 1.5), (400, 4, 5.0)] {
            step("\n22. Simkl is too busy for a write (\(status))")
            try await matched()
            server.watchlist.removeAll { $0 == "w-2" }
            fake.lock.withLock { fake.busy = Array(repeating: status, count: tries); fake.writesReceived = [] }
            try await pass()
            let writes = fake.lock.withLock { fake.writesReceived }
            let waits = zip(writes.dropFirst(), writes).map { $0.timeIntervalSince($1) }
            check(writes.count == tries && waits.allSatisfy { $0 >= wait }, "tries \(tries) times, at least \(wait) s apart (\(writes.count))")
            check(planned() == 40 && store.status == "Simkl is busy. Sync will try again shortly.", "then leaves it for a later check: \(store.status)")
            fake.lock.withLock { fake.busy = Array(repeating: status, count: tries - 1) }
            try await pass()
            check(planned() == 39 && fake.lock.withLock { fake.removals } == ["Title 2"], "where the last try goes through")
        }
        acrossTheRun()
    }

    static func acrossTheRun() {
        print("\nAcross the whole run")
        let summary = fake.lock.withLock { (fake.problems, fake.shortestPostGap, fake.mostInFlight, fake.requests.count) }
        check(summary.0.isEmpty, "nothing Simkl asks apps not to do: \(summary.0.isEmpty ? "none" : summary.0.joined(separator: "; "))")
        // Infinite with fewer than two writes, which would show nothing.
        check(summary.1 >= 1.1 && summary.1.isFinite, String(format: "each write starts 1.1 s or more after the last one was answered (shortest %.2f s)", summary.1))
        check(summary.2 == 1, "one request at a time")
        print("  \(summary.3) Simkl requests in total")
    }
}
SWIFT
# swiftc's own module cache saves rebuilding the SDK modules on every run. A
# sandbox may not let it write there, so fall back to a throwaway one.
if ! { cache_dir="$(getconf DARWIN_USER_CACHE_DIR)" && module_cache="${cache_dir}clang/ModuleCache" && mkdir -p "$module_cache" && probe="$(mktemp "$module_cache/vivid-check.XXXXXX")" && rm -f "$probe"; } 2>/dev/null; then
  export CLANG_MODULE_CACHE_PATH="$test_dir/module-cache"
fi
swiftc -wmo -parse-as-library \
  "$test_dir/Client.swift" "$test_dir/Store.swift" "$test_dir/Page.swift" "$test_dir/Pending.swift" "$test_dir/Wakeup.swift" "$test_dir/Simulation.swift" -o "$test_dir/vivid-simkl-simulation"
# The saved libraries go in this run's own home folder.
mkdir "$test_dir/home"
running=()
for part in "${parts[@]}"; do
  cp "$test_dir/vivid-simkl-simulation" "$test_dir/vivid-simkl-$part-$run"
  CFFIXED_USER_HOME="$test_dir/home" "$test_dir/vivid-simkl-$part-$run" "$part" > "$test_dir/$part.log" 2>&1 &
  running+=("$!")
done
status=0
for index in "${!parts[@]}"; do
  wait "${running[$index]}" || status=1
  cat "$test_dir/${parts[$index]}.log"
done
exit "$status"
