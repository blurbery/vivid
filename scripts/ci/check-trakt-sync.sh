#!/bin/bash
# Runs Vivid's real Trakt client and sync store against a simulated Trakt and
# a simulated media server, to check what a wrong or a genuinely shorter Trakt
# watchlist does to Vivid's, and what happens to watches finished after a
# sign-in ends and to answers that arrive after a profile switch. Vivid's own
# waits move a simulated clock on instead of taking the time. Nothing reaches
# the network.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
test_dir="$(mktemp -d /private/tmp/vivid-trakt-check.XXXXXX)"
# The simulation's settings live in their own domain, named after the process
# and this run, so that two runs at once can't disturb each other. Removed afterwards.
simulation="vivid-trakt-simulation-${test_dir##*.}"
trap 'rm -rf "$test_dir"; defaults delete "$simulation" >/dev/null 2>&1 || true; rm -f "$HOME/Library/Preferences/$simulation.plist"' EXIT
python3 - "$repo_root" "$test_dir" <<'PY'
from pathlib import Path
import sys
root, temporary = map(Path, sys.argv[1:])
plugins = root/'iosApp/iosApp/Plugins'
store = (plugins/'TraktSyncStore.swift').read_text()
assert store.startswith('#if os(iOS) || os(tvOS)\n') and store.endswith('#endif\n')
(temporary/'Store.swift').write_text(store.removeprefix('#if os(iOS) || os(tvOS)\n').removesuffix('#endif\n'))
pending = (root/'iosApp/iosApp/tvOS/Profiles/PendingCredentialDeletions.swift').read_text()
(temporary/'Pending.swift').write_text(pending.removeprefix('#if os(tvOS) || os(iOS)\n').removesuffix('#endif\n'))
for name in ['TraktClient.swift', 'SimklClient.swift']:
    (temporary/name).write_text((plugins/name).read_text())
# The Simkl client escapes plus signs with the helper the media servers use.
request = (root/'iosApp/iosApp/Networking/HTTPClient+RequestBuilding.swift').read_text()
start = request.index('extension URLComponents {')
end = request.index('\n}\n', start) + 3
with (temporary/'SimklClient.swift').open('a') as client:
    client.write(request[start:end])
# Trakt stays off without a client ID, which only the app's build settings have.
client = (temporary/'TraktClient.swift').read_text()
unset = 'static let credentials = parse(info: Bundle.main.infoDictionary ?? [:])'
assert unset in client
(temporary/'TraktClient.swift').write_text(client.replace(unset, 'static let credentials = parse(info: ["VividTraktClientID": "test-client"])'))
page = (plugins/'SyncCatalogPage.swift').read_text()
(temporary/'Page.swift').write_text(page.removeprefix('#if os(iOS) || os(tvOS)\n').removesuffix('#endif\n'))
trackers = (plugins/'SiloServerTrackers.swift').read_text()
start = trackers.index('@MainActor\nfinal class TrackerSyncWakeup {')
end = trackers.index('\n}\n', start) + 3
(temporary/'Wakeup.swift').write_text('import Foundation\n' + trackers[start:end])
simkl = (root/'scripts/ci/check-simkl-sync.sh').read_text()
start = simkl.index('// MARK: Stand-ins for the app')
ended = simkl.index('// MARK: A sign-in the tracker ends')
(temporary/'StandIns.swift').write_text('import Foundation\n' + simkl[start:simkl.index('// MARK: Simulated Simkl', start)]
                                         + simkl[ended:simkl.index('// MARK: The simulation', ended)])
PY
cat > "$test_dir/Simulation.swift" <<'SWIFT'
import Foundation

struct SeasonUserData: Codable { var played: Bool; var watchedCount: Int?; var unplayedCount: Int?; var inProgressCount: Int? }
struct SeasonsResponse: Codable { struct Season: Codable { var userData: SeasonUserData? }; var seasons: [Season] }

/// Trakt's activities and its watchlist, movies up to 10 and shows after, whose replies can come back empty.
final class FakeTrakt: @unchecked Sendable {
    static let shared = FakeTrakt()
    let lock = NSLock()
    var listed = Set<Int>()
    var stamp = 0
    /// Whether each of the next replies for a type comes back empty.
    var lost: [String: [Bool]] = [:]
    /// Titles the next reply for their type leaves out.
    var omittedOnce = Set<Int>()
    var requests: [String] = []
    var tokenNumber = 1
    var refreshAllowed = true
    var account = "tester"
    /// Records the next batch of watches, then drops the connection.
    var losesHistoryReply = false
    /// Every watch received, with its time.
    var plays: [String] = []
    /// How many of the next writes are turned down as one too many.
    var busy = 0
    /// When each write arrived, and when the last one was answered.
    var writesReceived: [Date] = []
    var lastPostAnswered: Date?
    var shortestPostGap = Double.infinity
    /// How many titles Vivid has put on the watchlist or taken off it.
    var changes = 0
    var accessToken: String { tokenNumber == 1 ? "access" : "access-\(tokenNumber)" }
    var refreshToken: String { tokenNumber == 1 ? "refresh" : "refresh-\(tokenNumber)" }

    func set(_ numbers: some Sequence<Int>) { lock.withLock { listed = Set(numbers); stamp += 1 } }

    private func rows(_ type: String, _ kind: String, _ numbers: Set<Int>) -> Any {
        if lost[type]?.isEmpty == false, lost[type]!.removeFirst() { return [Any]() }
        defer { omittedOnce.subtract(numbers) }
        return numbers.subtracting(omittedOnce).sorted().map { number -> [String: Any] in
            ["type": kind, kind: ["title": "Title \(number)", "ids": ["trakt": number, "tmdb": 1000 + number]]]
        }
    }

    /// The status, 0 for a lost reply, and the body.
    func handle(_ request: URLRequest, body: Data?) -> (Int, Any) {
        let path = request.url!.path
        let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        requests.append("\(request.httpMethod ?? "GET") \(path)")
        if request.httpMethod == "POST" {
            writesReceived.append(Date())
            if let lastPostAnswered { shortestPostGap = min(shortestPostGap, Date().timeIntervalSince(lastPostAnswered)) }
        }
        defer { if request.httpMethod == "POST" { lastPostAnswered = Date() } }
        func tokens() -> [String: Any] {
            tokenNumber += 1
            return ["access_token": accessToken, "refresh_token": refreshToken, "expires_in": 86_400, "token_type": "bearer",
                    "scope": "public", "created_at": Int(Date().timeIntervalSince1970)]
        }
        switch path {
        case "/oauth/device/code":
            return (200, ["device_code": "device-secret", "user_code": "CODE", "verification_url": "https://trakt.tv/activate",
                          "expires_in": 600, "interval": 5])
        case "/oauth/device/token": return (200, tokens())
        case "/oauth/token":
            guard refreshAllowed, json["refresh_token"] as? String == refreshToken else { return (400, ["error": "invalid_grant"]) }
            return (200, tokens())
        case "/oauth/revoke": return (200, [String: Any]())
        default: break
        }
        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer \(accessToken)" else { return (401, [String: Any]()) }
        if request.httpMethod == "POST", busy > 0 {
            busy -= 1
            return (429, [String: Any]())
        }
        if path == "/sync/history" {
            let movies = json["movies"] as? [[String: Any]] ?? []
            for movie in movies {
                let tmdb = ((movie["ids"] as? [String: Any])?["tmdb"] as? NSNumber)?.intValue ?? 0
                plays.append("Title \(tmdb - 1000) at \(movie["watched_at"] as? String ?? "?")")
            }
            defer { losesHistoryReply = false }
            return (losesHistoryReply ? 0 : 201, ["added": ["movies": movies.count, "episodes": 0], "not_found": [String: Any]()])
        }
        return (200, watchlist(path, json))
    }

    private func watchlist(_ path: String, _ json: [String: Any]) -> Any {
        switch path {
        case "/users/settings":
            return ["user": ["username": account, "ids": ["slug": account]]]
        case "/sync/last_activities":
            return ["all": "stamp-\(stamp)", "movies": ["watchlisted_at": "stamp-\(stamp)"]]
        case "/sync/watchlist/movies":
            return rows("movies", "movie", listed.filter { $0 <= 10 })
        case "/sync/watchlist/shows":
            return rows("shows", "show", listed.filter { $0 > 10 })
        case "/sync/watchlist/remove":
            let gone = ["movies", "shows"].flatMap { json[$0] as? [[String: Any]] ?? [] }.compactMap { ($0["ids"] as? [String: Any])?["trakt"] as? Int }
            changes += gone.count
            listed.subtract(gone)
            stamp += 1
            return ["deleted": ["movies": gone.count, "shows": 0], "not_found": ["movies": [Any](), "shows": [Any]()]]
        case "/sync/watchlist":
            let movies = (json["movies"] as? [Any] ?? []).count, shows = (json["shows"] as? [Any] ?? []).count
            changes += movies + shows
            return ["added": ["movies": movies, "shows": shows], "not_found": ["movies": [Any](), "shows": [Any]()]]
        default:
            fatalError("Unexpected Trakt request \(path)")
        }
    }
}

final class FakeTraktProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            var data = Data()
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(contentsOf: buffer.prefix(count)) }
            body = data
        }
        let fake = FakeTrakt.shared
        let (status, json) = fake.lock.withLock { fake.handle(request, body: body) }
        guard status != 0 else {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: json))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension TraktSyncStore: TrackerStore {}

@main @MainActor struct TraktSimulation {
    static let scope = VividCloudPreferences.testScope
    static let checkpointKey = "vivid.trakt.state.v1." + scope
    /// The first profile's and the other one's.
    static var cacheFiles: [URL] {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return [] }
        return [scope, scope + "-other"].map {
            caches.appendingPathComponent("Trakt", isDirectory: true).appendingPathComponent("watchlist-v1-\($0).json")
        }
    }
    static func removeCacheFiles() { for file in cacheFiles { try? FileManager.default.removeItem(at: file) } }

    static func main() async {
        do {
            try await run()
            try await ended()
        } catch { check(false, "the simulation stopped: \(error)") }
        UserDefaults.standard.removeObject(forKey: checkpointKey)
        UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
        removeCacheFiles()
        print(failures == 0 ? "Trakt simulation passed." : "Trakt simulation failed: \(failures) checks.")
        exit(failures == 0 ? 0 : 1)
    }

    static func ended() async throws {
        let fake = FakeTrakt.shared
        fake.set([])
        HTTPClient.shared.watchlist = []
        UserDefaults.standard.removeObject(forKey: checkpointKey)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeTraktProtocol.self]
        let client = TraktClient(configuration: configuration, clientID: "test-client", clientSecret: nil)
        try await EndedSignInCheck(
            name: "Trakt", tracker: .trakt, checkpointKey: checkpointKey, accountID: "tester", resendsLostReply: false,
            open: { TraktSyncStore(client: client) },
            connect: {
                let tokens = fake.lock.withLock {
                    TraktTokens(accessToken: fake.accessToken, refreshToken: fake.refreshToken, expiresAt: Date().addingTimeInterval(86_400))
                }
                check(TraktTokenVault().write(tokens, scope: scope), "signed in")
            },
            refuse: { fake.lock.withLock { fake.refreshAllowed = false; fake.tokenNumber += 1 } },
            accept: { first in fake.lock.withLock { fake.refreshAllowed = true; fake.account = first ? "tester" : "someone-else" } },
            loseNextReply: { fake.lock.withLock { fake.losesHistoryReply = true } },
            plays: { fake.lock.withLock { fake.plays } },
            forget: { TraktSyncStore.forget(scope: scope) }
        ).run()

        print("\nAnother account signs in while the waiting titles are read")
        TraktSyncStore.forget(scope: scope)
        fake.lock.withLock { fake.refreshAllowed = true; fake.account = "tester"; fake.plays = [] }
        let first = fake.lock.withLock {
            TraktTokens(accessToken: fake.accessToken, refreshToken: fake.refreshToken, expiresAt: Date().addingTimeInterval(86_400))
        }
        check(TraktTokenVault().write(first, scope: scope), "signed in")
        // The last of the two is no longer in the library.
        UserDefaults.standard.set(try JSONSerialization.data(withJSONObject: [
            "accountID": "tester", "watchlist": [String: Any](), "exported": [String: Any](), "unmatched": [String: Any](),
            "skipped": [Any](), "unmapped": [Any](), "watchlistWorkPending": false, "failures": 0,
            "pendingCompletions": ["t-1": ["watchedAt": "2026-12-01T08:00:00Z", "attempts": 0],
                                   "t-2": ["watchedAt": "2026-12-02T08:00:00Z", "attempts": 0]],
        ] as [String: Any]), forKey: checkpointKey)
        let store = TraktSyncStore(client: client)
        HTTPClient.shared.heldItem = "t-2"
        let sync = Task { await store.sync(force: true) }
        check(await waitUntil(20) { HTTPClient.shared.isHoldingItem }, "the last title is being read")
        try await store.disconnect()
        fake.lock.withLock { fake.account = "someone-else" }
        store.beginSignIn()
        check(await waitUntil(20) { store.isConnected }, "the other account signs in")
        // Its own sync takes its turn first, and is skipped while the old one
        // runs. Later, it would still be running when the next check starts.
        await pause()
        HTTPClient.shared.heldItem = nil
        await sync.value
        _ = await waitUntil(20) { !store.isSyncing }
        check(fake.lock.withLock { fake.plays }.isEmpty, "the first account's film isn't sent to it")
        TraktSyncStore.forget(scope: scope)

        let profiles = ProfileSwitchCheck(
            name: "Trakt", checkpointKey: checkpointKey, accountID: "tester",
            open: { TraktSyncStore(client: client) },
            connect: { scope in
                let tokens = fake.lock.withLock {
                    TraktTokens(accessToken: fake.accessToken, refreshToken: fake.refreshToken, expiresAt: Date().addingTimeInterval(86_400))
                }
                check(TraktTokenVault().write(tokens, scope: scope), "signed in")
            },
            received: { fake.lock.withLock { fake.plays.count + fake.changes } },
            clearCache: { removeCacheFiles() })
        await profiles.run()
        // Taken off Trakt, so its seasons say whether that's because it was started.
        let server = HTTPClient.shared
        server.items["s-1"] = ItemDetail(contentId: "s-1", type: "series", title: "Title 11", tmdbId: "1011", userData: UserData(played: false))
        let series = TraktSyncStore.WatchlistEntry(kind: .show, ids: TraktIDs(trakt: 11, tmdb: "1011"), local: true, remote: true)
        server.heldSeasons = "s-1"
        await profiles.during("a series' seasons are read", waiting: ["t-1"],
                              baseline: ["s-1": try JSONSerialization.jsonObject(with: JSONEncoder().encode(series))],
                              watchlist: ["s-1", "t-1"], isHeld: { server.isHoldingItem }, release: { server.heldSeasons = nil })

        profiles.connect(scope)
        profiles.clearCache()
        await SearchLimitCheck(checkpointKey: checkpointKey, open: { TraktSyncStore(client: client) },
                               list: { series in fake.set([5, 6, 7] + Array(series)) }).run()
        await ListedTitlesCheck(checkpointKey: checkpointKey, open: { TraktSyncStore(client: client) },
                                list: { series in fake.set([5, 6, 7] + Array(series)) },
                                received: { fake.lock.withLock { fake.changes } }, clearCache: { removeCacheFiles() }).run()
    }

    static func run() async throws {
        let fake = FakeTrakt.shared
        let server = HTTPClient.shared
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeTraktProtocol.self]
        let client = TraktClient(configuration: configuration, clientID: "test-client", clientSecret: nil)
        let tokens = TraktTokens(accessToken: "access", refreshToken: "refresh", expiresAt: Date().addingTimeInterval(86_400))
        check(TraktTokenVault().write(tokens, scope: scope), "signed in")
        let all = Set((1...40).map { "w-\($0)" })
        for number in 1...40 {
            server.items["w-\(number)"] = ItemDetail(contentId: "w-\(number)", type: number > 10 ? "series" : "movie", title: "Title \(number)",
                                                     tmdbId: String(1000 + number), userData: UserData(played: false))
        }
        func state() throws -> TraktSyncStore.Checkpoint {
            try JSONDecoder().decode(TraktSyncStore.Checkpoint.self, from: UserDefaults.standard.data(forKey: checkpointKey)!)
        }
        func clearCache() { removeCacheFiles() }
        /// A check just after Vivid is opened again, with the next one due.
        func reopened() throws -> TraktSyncStore {
            var saved = try state()
            saved.lastAttempt = nil
            saved.backoffUntil = nil
            UserDefaults.standard.set(try JSONEncoder().encode(saved), forKey: checkpointKey)
            return TraktSyncStore(client: client)
        }
        func pass() async throws { await (try reopened()).sync() }
        func planned() -> Int { fake.lock.withLock { fake.listed.count } }
        func reads() -> Int { fake.lock.withLock { fake.requests.filter { $0 == "GET /sync/watchlist/movies" }.count } }
        /// Both lists hold all forty, and a sync has confirmed it.
        func matched(_ cached: Bool) async throws {
            UserDefaults.standard.set(try JSONEncoder().encode(TraktSyncStore.Checkpoint(accountID: "tester")), forKey: checkpointKey)
            clearCache()
            server.watchlist = all.sorted()
            fake.set(1...40)
            try await pass()
            let baseline = try state().watchlist
            check(baseline.count == 40 && baseline.values.allSatisfy { $0.local && $0.remote }, "forty titles are matched")
            if !cached { clearCache() }
        }

        for cached in [true, false] {
            func lose(_ replies: [Bool], types: [String] = ["movies", "shows"]) async throws {
                if !cached { clearCache() }
                fake.lock.withLock { for type in types { fake.lost[type] = replies }; fake.stamp += 1 }
                try await pass()
                fake.lock.withLock { fake.lost = [:] }
            }
            print(cached ? "\nWith the saved watchlist" : "\nWith the saved watchlist cleared")
            try await matched(cached)
            try await lose([true])
            check(Set(server.watchlist) == all && planned() == 40, "one empty answer takes nothing off (\(server.watchlist.count) left)")
            try await lose([true, true])
            check(server.watchlist.count == 30, "two of them take ten at most (\(server.watchlist.count) left)")
            try await pass()
            check(Set(server.watchlist) == all && planned() == 40, "the next check reads again and puts them back (\(server.watchlist.count))")
            server.watchlist.removeAll { $0 == "w-3" }
            try await lose([true])
            for _ in 0..<2 { try await pass() }
            check(Set(server.watchlist) == all.subtracting(["w-3"]) && planned() == 39, "a title taken off in Vivid meanwhile stays off, and leaves Trakt")

            try await matched(cached)
            server.watchlist.removeAll { ["w-1", "w-9"].contains($0) }
            try await lose([true, true])
            for _ in 0..<3 { try await pass() }
            check(Set(server.watchlist) == all.subtracting(["w-1", "w-9"]) && planned() == 38,
                  "two taken off in Vivid during a whole check of empty answers stay off, and leave Trakt")

            try await matched(cached)
            let kept = Set((1...20).map { "w-\($0)" })
            fake.set(1...20)
            try await lose([false, true])
            check(Set(server.watchlist).isSuperset(of: kept), "half the list goes and a second answer is empty: titles in either answer stay")
            for _ in 0..<2 { try await pass() }
            check(Set(server.watchlist) == kept && planned() == 20, "and the genuine removals still arrive (\(server.watchlist.count) left)")

            for type in ["movies", "shows"] {
                try await matched(cached)
                try await lose([true], types: [type])
                check(Set(server.watchlist) == all && planned() == 40, "only \(type) missing is noticed beside the rest (\(server.watchlist.count) left)")
            }

            try await matched(cached)
            fake.set([])
            var left: [Int] = []
            for _ in 0..<5 { try await pass(); left.append(server.watchlist.count) }
            check(left == [30, 20, 10, 0, 0], "a genuine clear arrives over several checks: \(left)")
            let settled = reads()
            try await pass()
            check(reads() == settled, "then an idle check doesn't read the watchlist")

            try await matched(cached)
            fake.set(4...40)
            let before = reads()
            try await pass()
            // With nothing saved, any missing title is asked about twice.
            check(Set(server.watchlist) == all.subtracting(["w-1", "w-2", "w-3"]) && reads() == before + (cached ? 1 : 2),
                  "three titles taken off Trakt leave Vivid at the next check, \(cached ? "without" : "after") a second read")
        }

        for provider in [MediaServerProvider.silo, .emby] {
            print("\nThree films leave Trakt, one finished and one started in Vivid (\(provider))")
            MediaServerProvider.current = provider
            defer { MediaServerProvider.current = .silo }
            try await matched(true)
            server.items["w-1"]?.userData = UserData(played: true)
            server.items["w-2"]?.userData = UserData(played: false, positionSeconds: 60)
            server.itemsRead = []
            fake.set(4...40)
            try await pass()
            check(Set(server.watchlist) == all.subtracting(["w-3"]), "only the one nobody has started leaves Vivid (\(server.watchlist.count) left)")
            check(server.itemsRead.count == (provider == .silo ? 40 : 0), "after asking for \(server.itemsRead.count) titles one by one")
            for number in 1...2 { server.items["w-\(number)"]?.userData = UserData(played: false) }
        }

        print("\nApp Store 1.0.3 saved an empty watchlist just before the update, and Trakt has recovered")
        server.items["t-90"] = ItemDetail(contentId: "t-90", type: "movie", title: "Title 90", tmdbId: "1090", userData: UserData(played: true))
        /// What 1.0.3 saved for the first six films, in its own format.
        func upgrade() {
            server.watchlist = (1...6).map { "w-\($0)" }
            server.writes = []
            fake.set(1...6)
            fake.lock.withLock { fake.plays = [] }
            let stamp = "stamp-\(fake.lock.withLock { fake.stamp })"
            try! Data(#"{"accountID":"tester","activities":{"all":"\#(stamp)","watchlist":{"movies":"\#(stamp)"}},"items":{}}"#.utf8).write(to: cacheFiles[0])
            let entries = (1...6).map { #""w-\#($0)":{"ids":{"tmdb":\#(1000 + $0),"trakt":\#($0)},"kind":"movie","local":true,"remote":true}"# }
            let checked = Date().addingTimeInterval(-25 * 3600).timeIntervalSinceReferenceDate
            let old = #"{"accountID":"tester","exported":{},"failures":0,"lastFullWatchlistCheck":\#(checked),"pendingCompletions":{"t-90":{"attempts":0,"watchedAt":"2026-12-01T08:00:00Z"}},"skipped":[],"unmapped":[],"unmatched":{},"watchlist":{\#(entries.joined(separator: ","))},"watchlistWorkPending":false}"#
            UserDefaults.standard.set(Data(old.utf8), forKey: checkpointKey)
        }
        for stopped in [false, true] {
            upgrade()
            if stopped {
                server.heldItem = "w-6"
                await interrupt(try reopened(), bySwitchingProfile: false) { server.heldItem = nil }
            }
            for _ in 0..<2 { try await pass() }
            check(server.watchlist.count == 6 && server.writes.isEmpty && planned() == 6,
                  "nothing leaves either list\(stopped ? ", even if the first check is stopped" : "") (\(server.watchlist.count) left)")
            check(fake.lock.withLock { fake.plays } == ["Title 90 at 2026-12-01T08:00:00Z"], "and the waiting watch is sent")
        }
        let readsOnce = reads()
        try await pass()
        check(reads() == readsOnce, "the watchlist is read again only once")
        upgrade()
        // No new timestamp, so only dropping the old copy shows the change.
        fake.lock.withLock { fake.listed = [3, 4, 5, 6] }
        try await pass()
        check(server.watchlist == ["w-3", "w-4", "w-5", "w-6"], "two really taken off Trakt leave Vivid at the first check (\(server.watchlist))")
        fake.lock.withLock { fake.plays = [] }

        for cleared in [false, true] {
            print("\nThe first read \(cleared ? "after the saved watchlist is cleared" : "after an update") leaves a title out")
            /// 1.0.3 and later versions before this one saved the same fields.
            func dropCopy() throws {
                if cleared { return clearCache() }
                var saved = try JSONSerialization.jsonObject(with: Data(contentsOf: cacheFiles[0])) as! [String: Any]
                saved["isChecked"] = nil
                check(Set(saved.keys) == ["accountID", "activities", "items"], "the saved watchlist is as an older version left it")
                try JSONSerialization.data(withJSONObject: saved).write(to: cacheFiles[0])
            }
            try await matched(true)
            try dropCopy()
            server.writes = []
            let before = reads()
            fake.lock.withLock { fake.listed.remove(2); fake.omittedOnce = [12] }
            try await pass()
            check(server.writes == ["DELETE w-2"], "only Title 2, really taken off Trakt, leaves Vivid (\(server.writes))")
            for _ in 0..<2 { try await pass() }
            check(server.writes == ["DELETE w-2"] && planned() == 39 && reads() == before + 2, "with one more read, and none later (\(reads() - before))")

            try await matched(true)
            server.watchlist.removeAll { $0 == "w-12" }
            try dropCopy()
            fake.lock.withLock { fake.omittedOnce = [12] }
            try await pass()
            fake.lock.withLock { fake.stamp += 1 }
            for _ in 0..<2 { try await pass() }
            check(Set(server.watchlist) == all.subtracting(["w-12"]) && planned() == 39, "one just taken off in Vivid stays off, and leaves Trakt")
        }

        for switches in [false, true] {
            let stop = switches ? "a profile switch" : "leaving Vivid"
            print("\nA check that sees a removal is stopped by \(stop)")
            try await matched(true)
            fake.set((1...40).filter { $0 != 11 })
            server.heldSeasons = "w-11"
            await interrupt(try reopened(), bySwitchingProfile: switches) { server.heldSeasons = nil }
            try await pass()
            check(Set(server.watchlist) == all.subtracting(["w-11"]),
                  "while the series' seasons are read: it leaves Vivid at the next check (\(server.watchlist.count) left)")

            try await matched(true)
            fake.set(2...40)
            server.heldItem = "w-9"
            await interrupt(try reopened(), bySwitchingProfile: switches) { server.heldItem = nil }
            try await pass()
            check(Set(server.watchlist) == all.subtracting(["w-1"]),
                  "while the last title is looked up: it leaves Vivid at the next check (\(server.watchlist.count) left)")
        }

        print("\nTrakt is too busy for a write")
        try await matched(true)
        server.watchlist.removeAll { $0 == "w-2" }
        fake.lock.withLock { fake.busy = 3; fake.writesReceived = [] }
        try await pass()
        let writes = fake.lock.withLock { fake.writesReceived }
        let waits = zip(writes.dropFirst(), writes).map { $0.timeIntervalSince($1) }
        check(writes.count == 3 && waits.allSatisfy { $0 >= 1.5 }, "tries 3 times, at least 1.5 s apart (\(writes.count))")
        check(planned() == 40, "then leaves it for a later check")
        fake.lock.withLock { fake.busy = 2 }
        try await pass()
        check(planned() == 39, "where the last try goes through")
        let shortest = fake.lock.withLock { fake.shortestPostGap }
        // Infinite with fewer than two writes, which would show nothing.
        check(shortest >= 1.1 && shortest.isFinite, String(format: "each write starts 1.1 s or more after the last one was answered (shortest %.2f s)", shortest))
    }
}
SWIFT
# swiftc's own module cache saves rebuilding the SDK modules on every run. A
# sandbox may not let it write there, so fall back to a throwaway one.
if ! { cache_dir="$(getconf DARWIN_USER_CACHE_DIR)" && module_cache="${cache_dir}clang/ModuleCache" && mkdir -p "$module_cache" && probe="$(mktemp "$module_cache/vivid-check.XXXXXX")" && rm -f "$probe"; } 2>/dev/null; then
  export CLANG_MODULE_CACHE_PATH="$test_dir/module-cache"
fi
swiftc -wmo -parse-as-library \
  "$test_dir/TraktClient.swift" "$test_dir/SimklClient.swift" "$test_dir/Store.swift" "$test_dir/Page.swift" "$test_dir/Pending.swift" "$test_dir/Wakeup.swift" \
  "$test_dir/StandIns.swift" "$test_dir/Simulation.swift" -o "$test_dir/$simulation"
# The saved watchlists go in this run's own home folder.
mkdir "$test_dir/home"
CFFIXED_USER_HOME="$test_dir/home" "$test_dir/$simulation"
