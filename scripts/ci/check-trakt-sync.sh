#!/bin/bash
# Runs Vivid's real Trakt client and sync store against a simulated Trakt and
# a simulated media server, to check what a wrong or a genuinely shorter Trakt
# watchlist does to Vivid's. Nothing reaches the network.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
test_dir="$(mktemp -d /private/tmp/vivid-trakt-check.XXXXXX)"
# The simulation's settings live in their own domain, removed afterwards.
trap 'rm -rf "$test_dir"; defaults delete vivid-trakt-simulation >/dev/null 2>&1 || true; rm -f "$HOME/Library/Preferences/vivid-trakt-simulation.plist"' EXIT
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
# Trakt stays off without a client ID, which only the app's build settings have.
client = (temporary/'TraktClient.swift').read_text()
unset = 'static let credentials = parse(info: Bundle.main.infoDictionary ?? [:])'
assert unset in client
(temporary/'TraktClient.swift').write_text(client.replace(unset, 'static let credentials = parse(info: ["VividTraktClientID": "test-client"])'))
trackers = (plugins/'SiloServerTrackers.swift').read_text()
start = trackers.index('@MainActor\nfinal class TrackerSyncWakeup {')
end = trackers.index('\n}\n', start) + 3
(temporary/'Wakeup.swift').write_text('import Foundation\n' + trackers[start:end])
simkl = (root/'scripts/ci/check-simkl-sync.sh').read_text()
start = simkl.index('// MARK: Stand-ins for the app')
(temporary/'StandIns.swift').write_text('import Foundation\n' + simkl[start:simkl.index('// MARK: Simulated Simkl', start)])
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
    var requests: [String] = []

    func set(_ numbers: some Sequence<Int>) { lock.withLock { listed = Set(numbers); stamp += 1 } }

    private func rows(_ type: String, _ kind: String, _ numbers: Set<Int>) -> Any {
        if lost[type]?.isEmpty == false, lost[type]!.removeFirst() { return [Any]() }
        return numbers.sorted().map { number -> [String: Any] in
            ["type": kind, kind: ["title": "Title \(number)", "ids": ["trakt": number, "tmdb": 1000 + number]]]
        }
    }

    func handle(_ request: URLRequest, body: Data?) -> Any {
        let path = request.url!.path
        requests.append("\(request.httpMethod ?? "GET") \(path)")
        switch path {
        case "/sync/last_activities":
            return ["all": "stamp-\(stamp)", "movies": ["watchlisted_at": "stamp-\(stamp)"]]
        case "/sync/watchlist/movies":
            return rows("movies", "movie", listed.filter { $0 <= 10 })
        case "/sync/watchlist/shows":
            return rows("shows", "show", listed.filter { $0 > 10 })
        case "/sync/watchlist/remove":
            let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            let gone = ["movies", "shows"].flatMap { json?[$0] as? [[String: Any]] ?? [] }.compactMap { ($0["ids"] as? [String: Any])?["trakt"] as? Int }
            listed.subtract(gone)
            stamp += 1
            return ["deleted": ["movies": gone.count, "shows": 0], "not_found": ["movies": [Any](), "shows": [Any]()]]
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
        let json = fake.lock.withLock { fake.handle(request, body: body) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: json))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor var failures = 0
@MainActor func check(_ ok: Bool, _ what: String) {
    if !ok { failures += 1 }
    print(ok ? "  ✓ \(what)" : "  ✗ \(what)")
}

@main @MainActor struct TraktSimulation {
    static let scope = VividCloudPreferences.testScope
    static let checkpointKey = "vivid.trakt.state.v1." + scope
    static var cacheFile: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Trakt", isDirectory: true).appendingPathComponent("watchlist-v1-\(scope).json")
    }

    static func main() async {
        do { try await run() } catch { check(false, "the simulation stopped: \(error)") }
        UserDefaults.standard.removeObject(forKey: checkpointKey)
        UserDefaults.standard.removePersistentDomain(forName: "vivid-trakt-simulation")
        if let cacheFile {
            try? FileManager.default.removeItem(at: cacheFile)
            let folder = cacheFile.deletingLastPathComponent()
            if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: folder)
            }
        }
        print(failures == 0 ? "Trakt simulation passed." : "Trakt simulation failed: \(failures) checks.")
        exit(failures == 0 ? 0 : 1)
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
        func clearCache() { if let cacheFile { try? FileManager.default.removeItem(at: cacheFile) } }
        /// A check just after Vivid is opened again, with the next one due.
        func pass() async throws {
            var saved = try state()
            saved.lastAttempt = nil
            saved.backoffUntil = nil
            UserDefaults.standard.set(try JSONEncoder().encode(saved), forKey: checkpointKey)
            let store = TraktSyncStore(client: client)
            await store.sync()
        }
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
            check(Set(server.watchlist) == all.subtracting(["w-1", "w-2", "w-3"]) && reads() == before + 1,
                  "three titles taken off Trakt leave Vivid at the next check, without a second read")
        }
    }
}
SWIFT
swiftc -module-cache-path "$test_dir/module-cache" -parse-as-library \
  "$test_dir/TraktClient.swift" "$test_dir/SimklClient.swift" "$test_dir/Store.swift" "$test_dir/Pending.swift" "$test_dir/Wakeup.swift" \
  "$test_dir/StandIns.swift" "$test_dir/Simulation.swift" -o "$test_dir/vivid-trakt-simulation"
"$test_dir/vivid-trakt-simulation"
