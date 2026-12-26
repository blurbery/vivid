#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
test_dir="$(mktemp -d /private/tmp/vivid-mdblist-check.XXXXXX)"
trap 'rm -rf "$test_dir"' EXIT
python3 - "$repo_root" "$test_dir" <<'PY'
from pathlib import Path
import sys
root, temporary = map(Path, sys.argv[1:])
source=(root/'iosApp/iosApp/Plugins/MDBListSyncStore.swift').read_text()
assert 'client.history(' not in source and '"source": "history"' not in source
assert 'func decorate' not in source
(temporary/'Store.swift').write_text(source.removeprefix('#if os(iOS) || os(tvOS)\n').removesuffix('#endif\n'))
client=(root/'iosApp/iosApp/Plugins/MDBListClient.swift').read_text()
a=client.index('final class MDBListClient:'); b=client.index('\nenum MDBListImportPolicy',a)
(temporary/'Models.swift').write_text(client[:a]+client[b:])
trackers=(root/'iosApp/iosApp/Plugins/SiloServerTrackers.swift').read_text()
a=trackers.index('@MainActor\nfinal class TrackerSyncWakeup {'); b=trackers.index('\n}\n',a)+3
(temporary/'Wakeup.swift').write_text('import Foundation\n'+trackers[a:b])
page = (root/'iosApp/iosApp/Plugins/SyncCatalogPage.swift').read_text()
(temporary/'Page.swift').write_text(page.removeprefix('#if os(iOS) || os(tvOS)\n').removesuffix('#endif\n'))
view=(root/'iosApp/iosApp/Plugins/PluginsSettingsView.swift').read_text()
assert 'await store.sync(' not in view
api=(root/'iosApp/iosApp/Networking/VividAPI.swift').read_text()
method=api[api.index('    func setWatched('):api.index('    // --- Collections')]
assert method.index('try await http.requestData') < method.index('completedWatch(')
assert 'requestIdentity: identity' in method
bridge=(root/'iosApp/iosApp/Screens/Player/PlaybackSessionBridge+Progress.swift').read_text()
assert 'completedWatch(contentID: contentId, expected: connection.identity)' in bridge
PY
cat > "$test_dir/Checks.swift" <<'SWIFT'
import Foundation
struct Account: Equatable { var serverId = "server"; var serverURL = "url"; var credentialGenerationID = UUID() }
struct CapturedOrdinaryRequestAuth { var account = Account(); var profileId: String? = "profile"; var accessToken: String? = "token" }
@MainActor final class TokenStore { static let shared = TokenStore(); var auth = CapturedOrdinaryRequestAuth(); func captureOrdinaryRequestAuth() async -> CapturedOrdinaryRequestAuth? { auth } }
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
            while holdsRefresh { try? await Task.sleep(for: .milliseconds(5)) }
            throw ServerTrackerFailure.unavailable
        }
        if failRefresh { throw ServerTrackerFailure.unavailable }
    }
    func connect(_ tracker: ServerTracker, apiKey: String, scope: String, auth: CapturedOrdinaryRequestAuth) async throws { connected.insert(tracker) }
    func startSignIn(_ tracker: ServerTracker, auth: CapturedOrdinaryRequestAuth) async throws -> DeviceSignIn { DeviceSignIn() }
    func poll(_ tracker: ServerTracker, signIn: DeviceSignIn, scope: String, auth: CapturedOrdinaryRequestAuth) async throws -> PollResult { .connected }
    func disconnect(_ tracker: ServerTracker, scope: String, auth: CapturedOrdinaryRequestAuth) async throws { connected.remove(tracker); disconnected.append(tracker) }
}
/// Every title the simulated server lists is its whole watchlist.
@MainActor enum SyncWatchlistEntries {
    static func complete(listed: Set<String>, alsoCheck candidates: some Sequence<String>, auth: CapturedOrdinaryRequestAuth,
                         identity: HTTPRequestIdentity, validate: () async throws -> Void) async throws -> Set<String> { listed }
}
struct SharedKeychain {
    enum Audience { case currentUser }
    @MainActor static var values: [String: String] = [:]
    init(audience: Audience) {}
    @MainActor func get(_ key: String) -> String? { Self.values[key] }
}
@MainActor final class VividCloudPreferences {
    static let shared = VividCloudPreferences()
    static let testScope = "test-" + UUID().uuidString
    struct Profile { var id = "profile" }
    struct Saved { var serverID = "server"; var userID = "user"; var profile: Profile? = Profile() }
    static var matchingActiveAccount: Saved? = Saved()
    static func pluginScope(server: String, user: String, profile: String) -> String { testScope + profile }
    func setPluginCredential(_ value: String?, for key: String) throws { SharedKeychain.values[key] = value }
    func schedule() {}
    func refreshProviderWatchlists() async {}
    func removedProviderWatchlistIDs() -> Set<String> { [] }
}
struct ItemDetail: Codable { var type = "movie"; var title = "Movie"; var tmdbId: String? = "123"; var imdbId: String?; var tvdbId: String?; var userData: UserData? = UserData() }
struct UserData: Codable { var played = true }
struct Row: Codable { var contentId: String; var type: String; var title: String; var tmdbId: String?; var userData: UserData? }
struct Listing: Codable { var items: [Row] = []; var hasMore: Bool? = false; var total: Int? = 0; var snapshot: String? }
@MainActor final class HTTPClient {
    static let shared = HTTPClient()
    /// How many titles a search finds, as "c-1", "c-2" and so on (TMDb 5001, 5002).
    var crowds: [String: Int] = [:]
    /// Accepts watchlist changes without making them.
    var ignoresWrites = false
    /// How many pages of the watchlist and of each title search were read.
    var pagesRead: [String: Int] = [:]
    var paths: [String] = []; var played = true
    /// The server watchlist: "w-7" is "Title 7", a movie up to 10 and a series after.
    var watchlist = Set<String>()
    /// The title whose details are being waited for, and answered 404 once released.
    var heldItem: String?
    var isHoldingItem = false
    /// Movies with IDs of their own, by content ID.
    var movies: [String: (tmdb: String?, imdb: String?)] = [:]
    /// Titles a search finds, by the name searched for, with a TMDb ID their
    /// watchlist row doesn't have.
    var renumbered: [String: (id: String, tmdb: String)] = [:]
    /// Titles an Emby or Jellyfin listing leaves the IDs out of.
    var listedWithoutIDs = Set<String>()
    struct Response { let data: Data }
    private func detail(_ id: String) -> ItemDetail {
        var detail = ItemDetail(); detail.userData?.played = played
        if let ids = movies[id] { detail.title = id; detail.tmdbId = ids.tmdb; detail.imdbId = ids.imdb }
        if id == "unmatched" { detail.tmdbId = "999" }
        if id == "next" { detail.tmdbId = "456" }
        if id.hasPrefix("w-"), let number = Int(id.dropFirst(2)) {
            detail.title = "Title \(number)"; detail.tmdbId = String(1000 + number)
            if number > 10 { detail.type = "series" }
        }
        if id.hasPrefix("c-"), let number = Int(id.dropFirst(2)) { detail.tmdbId = String(5000 + number) }
        return detail
    }
    /// A listing's row. Only Emby's and Jellyfin's say what a title's own answer does.
    private func row(_ id: String) -> Row {
        let detail = detail(id)
        if MediaServerProvider.current == .silo { return Row(contentId: id, type: detail.type, title: detail.title) }
        return Row(contentId: id, type: detail.type, title: detail.title,
                   tmdbId: listedWithoutIDs.contains(id) ? nil : detail.tmdbId, userData: detail.userData)
    }
    func requestData(method: String, path: String, query: [String:String] = [:], requestIdentity: HTTPRequestIdentity) async throws -> Response {
        paths.append(path)
        func page(_ ids: [String]) throws -> Response {
            pagesRead[query["q"] ?? path, default: 0] += 1
            let offset = Int(query["offset"] ?? "") ?? 0
            let part = ids.dropFirst(offset).prefix(Int(query["limit"] ?? "") ?? ids.count)
            return Response(data: try JSONEncoder().encode(Listing(items: part.map(row),
                                                                   hasMore: offset + part.count < ids.count, total: ids.count)))
        }
        if path == "/api/v1/watchlist" { return try page(watchlist.sorted()) }
        if path == "/api/v1/catalog", let results = crowds[query["q"] ?? ""] { return try page((1...results).map { "c-\($0)" }) }
        if path == "/api/v1/catalog", let found = renumbered[query["q"] ?? ""] {
            var row = row(found.id); row.tmdbId = found.tmdb
            return Response(data: try JSONEncoder().encode(Listing(items: [row])))
        }
        if path == "/api/v1/catalog" {
            let id = (query["q"] ?? "").replacingOccurrences(of: "Title ", with: "w-")
            return Response(data: try JSONEncoder().encode(Listing(items: [row(id)])))
        }
        if path.hasPrefix("/api/v1/watchlist/") {
            let id = String(path.dropFirst("/api/v1/watchlist/".count))
            if ignoresWrites { return Response(data: Data()) }
            if method == "PUT" { watchlist.insert(id) } else { watchlist.remove(id) }
            return Response(data: Data())
        }
        precondition(path.hasPrefix("/api/v1/catalog/items/"), "Unexpected historical scan")
        if let heldItem, path.hasSuffix("/" + heldItem) {
            isHoldingItem = true
            while self.heldItem != nil { try? await Task.sleep(for: .milliseconds(5)) }
            throw HTTPError.http(statusCode: 404, body: "")
        }
        return Response(data: try JSONEncoder().encode(detail(String(path.dropFirst("/api/v1/catalog/items/".count)))))
    }
}
@MainActor final class ResponseCache { static let shared = ResponseCache(); func remove(_ key: String) {}; func invalidateAllItemMetadata() {} }
enum CacheKey { static let watchlist = "watchlist" }
@MainActor final class MDBListClient {
    static var additions: [String] = []; static var attempts: [String] = []
    static var fail = false; static var quota = false; static var validations = 0
    static var afterAdd: (() -> Void)?
    func validate(key: String) async throws -> Int { Self.validations += 1; if Self.quota { throw MDBListFailure.quota }; return 1 }
    /// MDBList's watchlist, and the types each of the next reads loses.
    static var remote: [MDBListWatchlistItem] = []; static var lost: [Set<String>] = []; static var reads = 0
    func watchlist(key: String) async throws -> [MDBListWatchlistItem] {
        Self.reads += 1
        let missing = Self.lost.isEmpty ? [] : Self.lost.removeFirst()
        return Self.remote.filter { !missing.contains($0.type) }
    }
    func setWatchlist(_ item: MDBListWatchlistItem, present: Bool, key: String) async throws {
        Self.remote.removeAll { $0.matches(item) }
        if present { Self.remote.append(item) }
    }
    func add(_ item: MDBListItemID, watchedAt: String, key: String) async throws {
        Self.attempts.append(watchedAt)
        if item.value == "999" { throw MDBListFailure.incomplete }
        if Self.fail { throw MDBListFailure.unavailable }
        Self.additions.append(watchedAt)
        let callback = Self.afterAdd; Self.afterAdd = nil; callback?()
    }
}
@main struct Checks {
    @MainActor static func main() async throws {
        let scope = VividCloudPreferences.testScope + "profile"
        let checkpointKey = "vivid.mdblist.history.v1." + scope
        defer {
            for suffix in ["profile", "other"] {
                for prefix in ["vivid.mdblist.history.v1.", "vivid.mdblist.watchlist.v1."] {
                    UserDefaults.standard.removeObject(forKey: prefix + VividCloudPreferences.testScope + suffix)
                }
            }
        }
        let old = Data(#"{"userID":1,"acknowledged":[],"exportedContentIDs":[],"pending":{},"remoteWatched":[]}"#.utf8)
        let checkpoint = try JSONDecoder().decode(MDBListSyncStore.Checkpoint.self, from: old)
        precondition(checkpoint.pendingCompletions == nil && checkpoint.quotaRetryAfter == nil)
        let store = MDBListSyncStore()
        try await store.connect("test-key")
        precondition(store.isConnected && !store.isSyncing && MDBListClient.validations == 1)
        precondition(HTTPClient.shared.paths.isEmpty && MDBListClient.additions.isEmpty, "Connect only validates the key")
        await store.sync(force: true)
        precondition(HTTPClient.shared.paths == ["/api/v1/watchlist"])
        let auth = TokenStore.shared.auth
        await store.completedWatch(contentID: "movie", expected: auth)
        MDBListClient.fail = true
        await store.sync(force: true)
        let failedTimestamp = MDBListClient.attempts.last
        let reloaded = MDBListSyncStore()
        MDBListClient.fail = false
        await reloaded.sync(force: true)
        precondition(MDBListClient.additions.count == 1 && MDBListClient.additions.last == failedTimestamp)
        await reloaded.completedWatch(contentID: "movie", expected: auth)
        await reloaded.sync(force: true)
        precondition(MDBListClient.additions.count == 1)
        var wrong = auth; wrong.profileId = "other"
        await reloaded.completedWatch(contentID: "wrong", expected: wrong)
        await reloaded.sync(force: true)
        precondition(!HTTPClient.shared.paths.contains("/api/v1/catalog/items/wrong"))
        await reloaded.completedWatch(contentID: "unwatched", expected: auth)
        HTTPClient.shared.played = false
        await reloaded.sync(force: true)
        precondition(MDBListClient.additions.count == 1)
        try await reloaded.disconnect()
        await reloaded.completedWatch(contentID: "disconnected", expected: auth)
        await reloaded.sync(force: true)
        precondition(!HTTPClient.shared.paths.contains("/api/v1/catalog/items/disconnected"))
        try await reloaded.connect("test-key")
        HTTPClient.shared.played = true
        let queued = MDBListSyncStore.Checkpoint(userID: 1, pendingCompletions: [
            "unmatched": "2026-09-18T01:00:00Z", "next": "2026-09-18T02:00:00Z"])
        UserDefaults.standard.set(try JSONEncoder().encode(queued), forKey: checkpointKey)
        let partial = MDBListSyncStore()
        let reads = HTTPClient.shared.paths.filter { $0 == "/api/v1/watchlist" }.count
        await partial.sync(force: true)
        precondition(MDBListClient.additions.count == 2)
        precondition(HTTPClient.shared.paths.filter { $0 == "/api/v1/watchlist" }.count == reads + 1)
        let remaining = try JSONDecoder().decode(MDBListSyncStore.Checkpoint.self, from: UserDefaults.standard.data(forKey: checkpointKey)!)
        precondition(remaining.pendingCompletions?.count == 1 && remaining.pendingCompletions?["unmatched"] != nil)
        UserDefaults.standard.set(try JSONEncoder().encode(MDBListSyncStore.Checkpoint(userID: 1)), forKey: checkpointKey)
        let race = MDBListSyncStore()
        await race.completedWatch(contentID: "next", expected: auth)
        MDBListClient.afterAdd = {
            TokenStore.shared.auth.profileId = "other"
            VividCloudPreferences.matchingActiveAccount?.profile?.id = "other"
        }
        await race.sync(force: true)
        let original = try JSONDecoder().decode(MDBListSyncStore.Checkpoint.self, from: UserDefaults.standard.data(forKey: checkpointKey)!)
        precondition(original.pendingCompletions?["next"] != nil)
        precondition(UserDefaults.standard.data(forKey: "vivid.mdblist.history.v1." + VividCloudPreferences.testScope + "other") == nil)
        TokenStore.shared.auth = auth
        VividCloudPreferences.matchingActiveAccount?.profile?.id = "profile"
        MDBListClient.quota = true
        await reloaded.sync(force: true)
        let attempts = MDBListClient.validations
        await reloaded.sync(force: true)
        precondition(MDBListClient.validations == attempts)
        let restarted = MDBListSyncStore()
        await restarted.sync(force: true)
        precondition(MDBListClient.validations == attempts, "Restart must retain quota backoff")
        TokenStore.shared.auth.profileId = "other"
        VividCloudPreferences.matchingActiveAccount?.profile?.id = "other"
        restarted.reload()
        TokenStore.shared.auth = auth
        VividCloudPreferences.matchingActiveAccount?.profile?.id = "profile"
        await restarted.sync(force: true)
        precondition(MDBListClient.validations == attempts, "Returning to a profile must retain quota backoff")
        SharedKeychain.values["vivid.mdblist.key.v1." + scope] = "refreshed-key"
        await restarted.sync(force: true)
        precondition(MDBListClient.validations == attempts, "Credential reload must retain quota backoff")
        var expired = try JSONDecoder().decode(MDBListSyncStore.Checkpoint.self, from: UserDefaults.standard.data(forKey: checkpointKey)!)
        expired.quotaRetryAfter = Date().addingTimeInterval(-1)
        UserDefaults.standard.set(try JSONEncoder().encode(expired), forKey: checkpointKey)
        MDBListClient.quota = false
        let recovered = MDBListSyncStore()
        await recovered.sync(force: true)
        precondition(MDBListClient.validations == attempts + 1, "Expired quota backoff must allow recovery")
        // Watchlist drops. Every pass is a new launch, so only the saved
        // baseline says what MDBList had.
        let watchlistKey = "vivid.mdblist.watchlist.v1." + scope
        let all = Set((1...40).map { "w-\($0)" })
        func titles(_ numbers: [Int]) -> [MDBListWatchlistItem] {
            numbers.map { MDBListWatchlistItem(type: $0 > 10 ? "show" : "movie", title: "Title \($0)", tmdb: String(1000 + $0), imdb: nil)! }
        }
        func pass() async { await MDBListSyncStore().sync(force: true) }
        func matched() async throws {
            UserDefaults.standard.set(try JSONEncoder().encode(MDBListSyncStore.Checkpoint(userID: 1)), forKey: checkpointKey)
            UserDefaults.standard.removeObject(forKey: watchlistKey)
            HTTPClient.shared.watchlist = all
            MDBListClient.remote = titles(Array(1...40))
            await pass()
            let baseline = try JSONDecoder().decode([String: MDBListSyncStore.WatchlistEntry].self,
                                                    from: UserDefaults.standard.data(forKey: watchlistKey)!)
            precondition(baseline.count == 40 && baseline.values.allSatisfy { $0.local && $0.remote })
        }
        // A title search stops once it has more results than the hundred a
        // match can be chosen from. One with a hundred is still searched in
        // full, and so is a watchlist of any length.
        func crowded(_ title: String, _ results: Int) -> MDBListWatchlistItem {
            HTTPClient.shared.crowds[title] = results
            return MDBListWatchlistItem(type: "movie", title: title, tmdb: String(5000 + results), imdb: nil)!
        }
        let long = Set((1...150).map { "w-\($0)" })
        UserDefaults.standard.set(try JSONEncoder().encode(MDBListSyncStore.Checkpoint(userID: 1)), forKey: checkpointKey)
        UserDefaults.standard.removeObject(forKey: watchlistKey)
        HTTPClient.shared.watchlist = long
        MDBListClient.remote = titles(Array(1...150)) + [crowded("Hundred", 100), crowded("Hundred and one", 101), crowded("Crowd", 1050)]
        HTTPClient.shared.pagesRead = [:]
        await pass()
        func pages(_ title: String) -> Int { HTTPClient.shared.pagesRead[title] ?? 0 }
        precondition(pages("Crowd") == 2, "1,050 results are given up after 2 pages, not 11: \(pages("Crowd"))")
        precondition(pages("Hundred and one") == 2 && pages("Hundred") == 1)
        precondition(HTTPClient.shared.watchlist == long.union(["c-100"]), "The one with a hundred is still matched, and only that one")
        let whole = try JSONDecoder().decode([String: MDBListSyncStore.WatchlistEntry].self, from: UserDefaults.standard.data(forKey: watchlistKey)!)
        precondition(Set(whole.keys) == long.union(["c-100"]) && pages("/api/v1/watchlist") == 4, "A watchlist of 150 is read to its end")
        // The checks after that import wait an hour before searching for the
        // skipped titles again, the second with another change to make. Sync
        // now doesn't wait.
        let settled = pages("Crowd")
        let imported = try JSONDecoder().decode(MDBListSyncStore.Checkpoint.self, from: UserDefaults.standard.data(forKey: checkpointKey)!)
        precondition(imported.watchlistCheck == nil && imported.unmatchedUntil?.count == 2, "The next check still compares the whole lists")
        await MDBListSyncStore().sync()
        precondition(pages("Crowd") == settled && pages("Hundred and one") == settled, "but doesn't search for the skipped titles again")
        HTTPClient.shared.watchlist.remove("w-150")
        await MDBListSyncStore().sync()
        precondition(!MDBListClient.remote.contains { $0.title == "Title 150" }, "The change goes through")
        precondition(pages("Crowd") == settled && pages("Hundred and one") == settled, "Skipped titles aren't searched for again straight away")
        await pass()
        precondition(pages("Crowd") == settled + 2)
        // Emby's and Jellyfin's listings already say which title each row is,
        // so only one listed without an ID is asked for by itself, and the
        // same titles are matched.
        for provider in [MediaServerProvider.silo, .emby, .jellyfin] {
            MediaServerProvider.current = provider
            UserDefaults.standard.set(try JSONEncoder().encode(MDBListSyncStore.Checkpoint(userID: 1)), forKey: checkpointKey)
            UserDefaults.standard.removeObject(forKey: watchlistKey)
            HTTPClient.shared.watchlist = long
            HTTPClient.shared.listedWithoutIDs = ["w-12"]
            MDBListClient.remote = titles(Array(1...150)) + [crowded("Hundred", 100)]
            HTTPClient.shared.paths = []
            await pass()
            precondition(HTTPClient.shared.watchlist == long.union(["c-100"]) && MDBListClient.remote.count == 151, "Only the right one of a hundred is added")
            let asked = HTTPClient.shared.paths.filter { $0.hasPrefix("/api/v1/catalog/items/") }
            precondition(provider == .silo ? asked.count == 250 : asked == ["/api/v1/catalog/items/w-12"], "\(provider) was asked for \(asked.count) titles")
        }
        MediaServerProvider.current = .silo
        // Which titles are the same one goes by their IDs. Two server copies
        // of a movie, and one whose other ID MDBList disagrees with, are left
        // alone on both sides. One shared ID is enough when the other is
        // missing, and a series never stands in for a movie.
        func film(_ tmdb: String?, _ imdb: String?, type: String = "movie") -> MDBListWatchlistItem {
            MDBListWatchlistItem(type: type, title: "Film", tmdb: tmdb, imdb: imdb)!
        }
        UserDefaults.standard.set(try JSONEncoder().encode(MDBListSyncStore.Checkpoint(userID: 1)), forKey: checkpointKey)
        UserDefaults.standard.removeObject(forKey: watchlistKey)
        HTTPClient.shared.movies = ["copy-a": ("7001", nil), "copy-b": ("7001", "tt7001"), "conflict": ("7002", "tt7002"),
                                    "partial": ("7003", "tt7003"), "new": ("7004", "tt7004"), "no-ids": (nil, "tt")]
        HTTPClient.shared.watchlist = Set(HTTPClient.shared.movies.keys)
        let unlike = [film("7002", "tt1"), film(nil, "tt7003"), film("7004", "tt7004", type: "show")]
        // Listed twice, and only on MDBList: the first search settles both.
        MDBListClient.remote = unlike + titles([5, 5])
        HTTPClient.shared.paths = []
        await pass()
        precondition(HTTPClient.shared.paths.filter { $0 == "/api/v1/catalog" }.count == 3,
                     "Only the conflict, the series and the first of the two are searched for")
        precondition(HTTPClient.shared.watchlist == Set(HTTPClient.shared.movies.keys).union(["w-5"]), "Only that one is added")
        precondition(MDBListClient.remote == unlike + titles([5, 5]) + [MDBListWatchlistItem(type: "movie", title: "new", tmdb: "7004", imdb: "tt7004")!],
                     "Copies, conflicts and matches change nothing on MDBList")
        let mixed = try JSONDecoder().decode([String: MDBListSyncStore.WatchlistEntry].self, from: UserDefaults.standard.data(forKey: watchlistKey)!)
        precondition(Set(mixed.keys) == ["partial", "new", "w-5"], "Only settled titles are remembered: \(mixed.keys.sorted())")
        HTTPClient.shared.movies = [:]
        // A search can answer with other IDs for a title already on the
        // watchlist. The title keeps the ones its row gave, so the one on
        // MDBList still has no match and its second copy is searched for too.
        MediaServerProvider.current = .emby
        UserDefaults.standard.set(try JSONEncoder().encode(MDBListSyncStore.Checkpoint(userID: 1)), forKey: checkpointKey)
        UserDefaults.standard.removeObject(forKey: watchlistKey)
        HTTPClient.shared.watchlist = ["w-1"]
        HTTPClient.shared.renumbered = ["Film": ("w-1", "7005")]
        MDBListClient.remote = [film("7005", nil), film("7005", nil)]
        HTTPClient.shared.paths = []
        await pass()
        precondition(HTTPClient.shared.paths.filter { $0 == "/api/v1/catalog" }.count == 2, "Both copies are searched for")
        precondition(HTTPClient.shared.watchlist == ["w-1"] && MDBListClient.remote == [film("7005", nil), film("7005", nil)] + titles([1]),
                     "The title goes to MDBList with its first ID")
        let first = try JSONDecoder().decode([String: MDBListSyncStore.WatchlistEntry].self, from: UserDefaults.standard.data(forKey: watchlistKey)!)
        precondition(first.mapValues(\.item) == ["w-1": titles([1])[0]], "and is remembered with it")
        HTTPClient.shared.renumbered = [:]
        MediaServerProvider.current = .silo
        // A download finished offline goes with the time it finished, not the
        // time the server heard of it.
        let offline = MDBListSyncStore()
        await offline.completedWatch(contentID: "next", watchedAt: ISO8601DateFormatter().date(from: "2026-12-04T21:15:00Z")!, expected: auth)
        await offline.sync(force: true)
        precondition(MDBListClient.additions.last == "2026-12-04T21:15:00Z", "Sent \(MDBListClient.additions.last ?? "nothing")")
        // A title the server doesn't add is tried again, without searching
        // for the skipped one again.
        UserDefaults.standard.set(try JSONEncoder().encode(MDBListSyncStore.Checkpoint(userID: 1)), forKey: checkpointKey)
        UserDefaults.standard.removeObject(forKey: watchlistKey)
        HTTPClient.shared.watchlist = []
        MDBListClient.remote = titles([1]) + [crowded("Crowd", 1050)]
        HTTPClient.shared.pagesRead = [:]
        HTTPClient.shared.ignoresWrites = true
        await MDBListSyncStore().sync()
        HTTPClient.shared.ignoresWrites = false
        let refused = try JSONDecoder().decode(MDBListSyncStore.Checkpoint.self, from: UserDefaults.standard.data(forKey: checkpointKey)!)
        precondition(pages("Crowd") == 2 && refused.lastSync == nil && refused.watchlistCheck == nil, "The change isn't confirmed")
        await MDBListSyncStore().sync()
        precondition(HTTPClient.shared.watchlist == ["w-1"], "The next check makes it")
        precondition(pages("Crowd") == 2, "Without searching for the skipped title again")
        HTTPClient.shared.crowds = [:]
        let everything: Set<String> = ["movie", "show"]
        try await matched()
        MDBListClient.lost = [everything]
        await pass()
        precondition(HTTPClient.shared.watchlist == all && MDBListClient.remote.count == 40, "One empty reply takes nothing off either list")
        MDBListClient.lost = [everything, everything]
        await pass()
        precondition(HTTPClient.shared.watchlist.count == 30 && MDBListClient.remote.count == 40, "Two empty replies take ten titles at most")
        for _ in 0..<2 { await pass() }
        precondition(HTTPClient.shared.watchlist == all && MDBListClient.remote.count == 40, "The full list brings them back")
        // A title taken off in Vivid during an empty reply still goes from MDBList.
        HTTPClient.shared.watchlist.remove("w-3")
        MDBListClient.lost = [everything]
        await pass()
        for _ in 0..<2 { await pass() }
        precondition(HTTPClient.shared.watchlist == all.subtracting(["w-3"]) && MDBListClient.remote.count == 39,
                     "A deliberate removal isn't undone")
        try await matched()
        HTTPClient.shared.watchlist.subtract(["w-1", "w-9"])
        MDBListClient.lost = [everything, everything]
        for _ in 0..<3 { await pass() }
        precondition(HTTPClient.shared.watchlist == all.subtracting(["w-1", "w-9"]) && MDBListClient.remote.count == 38,
                     "Nor is one made while two replies were empty")
        // Half the list really goes, and the second read loses the rest.
        try await matched()
        let kept = Set((1...20).map { "w-\($0)" })
        MDBListClient.remote = titles(Array(1...20))
        MDBListClient.lost = [[], everything]
        await pass()
        precondition(HTTPClient.shared.watchlist.isSuperset(of: kept), "A title in either reply stays")
        for _ in 0..<2 { await pass() }
        precondition(HTTPClient.shared.watchlist == kept && MDBListClient.remote.count == 20, "and the genuine removals still arrive")
        try await matched()
        MDBListClient.lost = [["movie"]]
        await pass()
        precondition(HTTPClient.shared.watchlist == all && MDBListClient.remote.count == 40, "Ten movies missing beside thirty shows are read again")
        try await matched()
        MDBListClient.remote = []
        var left: [Int] = []
        for _ in 0..<5 { await pass(); left.append(HTTPClient.shared.watchlist.count) }
        precondition(left == [30, 20, 10, 0, 0] && MDBListClient.remote.isEmpty, "A cleared list arrives over several passes: \(left)")
        let settledReads = MDBListClient.reads
        await pass()
        precondition(MDBListClient.reads == settledReads + 1, "A settled empty list is read once")
        try await matched()
        MDBListClient.remote = titles(Array(4...40))
        let smallReads = MDBListClient.reads
        await pass()
        precondition(HTTPClient.shared.watchlist == all.subtracting(["w-1", "w-2", "w-3"]) && MDBListClient.reads == smallReads + 1,
                     "A small removal applies at once, without a second read")
        // Another profile takes over while the last title is looked up, and
        // the late 404 is about the first one. Nothing of it is kept for the
        // second, whether the title came from Vivid's list or from MDBList's.
        let otherScope = VividCloudPreferences.testScope + "other"
        func become(_ profile: String) {
            TokenStore.shared.auth.profileId = profile
            VividCloudPreferences.matchingActiveAccount?.profile?.id = profile
        }
        func hold(_ condition: () -> Bool) async {
            for _ in 0..<4000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
            precondition(condition(), "The answer is on its way")
        }
        SharedKeychain.values["vivid.mdblist.key.v1." + otherScope] = "other-key"
        for listedInVivid in [true, false] {
            let other = MDBListSyncStore.Checkpoint(userID: 1, acknowledged: ["movie:tmdb:7"], pendingCompletions: ["next": "2026-12-01T08:00:00Z"])
            for (key, value) in [(checkpointKey, MDBListSyncStore.Checkpoint(userID: 1)), ("vivid.mdblist.history.v1." + otherScope, other)] {
                UserDefaults.standard.set(try JSONEncoder().encode(value), forKey: key)
            }
            UserDefaults.standard.removeObject(forKey: watchlistKey)
            HTTPClient.shared.watchlist = listedInVivid ? ["w-1"] : []
            MDBListClient.remote = listedInVivid ? [] : titles([1])
            HTTPClient.shared.isHoldingItem = false
            HTTPClient.shared.heldItem = "w-1"
            let switched = MDBListSyncStore()
            let pass = Task { await switched.sync(force: true) }
            await hold { HTTPClient.shared.isHoldingItem }
            become("other")
            switched.reload()
            HTTPClient.shared.heldItem = nil
            await pass.value
            // Saves whatever the late answer left in memory, too.
            await switched.completedWatch(contentID: "later", expected: TokenStore.shared.auth)
            let after = try JSONDecoder().decode(MDBListSyncStore.Checkpoint.self,
                                                 from: UserDefaults.standard.data(forKey: "vivid.mdblist.history.v1." + otherScope)!)
            precondition(after.watchlistCheck == nil && after.unmatchedUntil == nil, "A late 404 leaves no watchlist check for the other profile")
            precondition(after.lastSync == nil && after.acknowledged == other.acknowledged
                         && Set(after.pendingCompletions!.keys) == ["next", "later"], "Nor does it touch the rest of what it saved")
            become("profile")
        }
        // The same while the server is asked who syncs MDBList: its late
        // failure is the first profile's, not the second's.
        SiloServerTrackers.shared.holdsRefresh = true
        let asked = MDBListSyncStore()
        let asking = Task { await asked.sync(force: true) }
        await hold { SiloServerTrackers.shared.isHoldingRefresh }
        become("other")
        asked.reload()
        let otherStatus = asked.localStatus
        SiloServerTrackers.shared.holdsRefresh = false
        await asking.value
        precondition(asked.localStatus == otherStatus, "A late failure doesn't show for the other profile")
        let beforeOther = MDBListClient.validations
        await asked.sync()
        precondition(MDBListClient.validations == beforeOther + 1, "Nor does it put its next check off")
        become("profile")
        // A Silo server that doesn't answer the check holds Vivid's pass back,
        // and Vivid keeps its own connection.
        SiloServerTrackers.shared.failRefresh = true
        let beforeUnanswered = MDBListClient.validations
        await recovered.sync(force: true)
        precondition(MDBListClient.validations == beforeUnanswered, "No MDBList call while the server doesn't answer")
        precondition(recovered.hasLocalConnection && SharedKeychain.values["vivid.mdblist.key.v1." + scope] != nil,
                     "A server that didn't answer never removes Vivid's own connection")
        SiloServerTrackers.shared.failRefresh = false
        // A Silo server that syncs MDBList for the profile owns it: Vivid's
        // own key and sync position go, and the page shows the server's.
        SiloServerTrackers.shared.connected = [.mdblist]
        let beforeServer = MDBListClient.validations
        await recovered.sync(force: true)
        precondition(MDBListClient.validations == beforeServer, "No MDBList call once the server owns it")
        precondition(SharedKeychain.values["vivid.mdblist.key.v1." + scope] == nil, "Vivid's own key goes")
        precondition(UserDefaults.standard.data(forKey: checkpointKey) == nil, "and its sync position")
        precondition(!recovered.hasLocalConnection && recovered.isConnected && recovered.isServerManaged)
        try await recovered.disconnect()
        precondition(SiloServerTrackers.shared.disconnected == [.mdblist] && !recovered.isConnected, "Disconnect goes to the server")
        print("MDBList checks passed: connect-only validation, no history scans, legacy checkpoint, retry/reload, timestamp preservation, duplicates, shared and conflicting IDs, disconnect, unwatch, partial exports, watchlist drops and clears, account switching, a late 404 and a late server failure after a profile switch, persistent quota backoff/recovery, a Silo server that didn't answer and one that syncs MDBList itself")
    }
}
SWIFT
# swiftc's own module cache saves rebuilding the SDK modules on every run. A
# sandbox may not let it write there, so fall back to a throwaway one.
if ! { cache_dir="$(getconf DARWIN_USER_CACHE_DIR)" && module_cache="${cache_dir}clang/ModuleCache" && mkdir -p "$module_cache" && probe="$(mktemp "$module_cache/vivid-check.XXXXXX")" && rm -f "$probe"; } 2>/dev/null; then
  export CLANG_MODULE_CACHE_PATH="$test_dir/module-cache"
fi
swiftc -parse-as-library "$test_dir/Store.swift" "$test_dir/Page.swift" "$test_dir/Models.swift" "$test_dir/Wakeup.swift" "$test_dir/Checks.swift" -o "$test_dir/checks"
"$test_dir/checks"
