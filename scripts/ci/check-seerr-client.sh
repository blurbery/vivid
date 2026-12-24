#!/bin/bash
# Offline API-contract checks using the production client and an isolated URLProtocol.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
test_dir="$(mktemp -d /private/tmp/vivid-seerr-check.XXXXXX)"
trap 'rm -rf "$test_dir"' EXIT
python3 - "$repo_root" "$test_dir" <<'PY'
from pathlib import Path
import sys
root, temporary = map(Path, sys.argv[1:])
source=(root/'iosApp/iosApp/tvOS/Requests/TVSeerrConnection.swift').read_text()
source=source.split('@Observable @MainActor')[0].replace('#if os(tvOS) || os(iOS)\n','',1)
(temporary/'Client.swift').write_text(source)
(temporary/'Models.swift').write_text((root/'iosApp/iosApp/Networking/RequestsModels.swift').read_text())
PY
cat > "$test_dir/Checks.swift" <<'SWIFT'
import Foundation

final class Stub: URLProtocol, @unchecked Sendable {
    static var handler: (URLRequest) throws -> (Int, String) = { _ in fatalError("Unexpected request") }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, body) = try Self.handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

/// A count the stub's handler changes from URLSession's threads.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

@main struct Checks {
    static func client(_ username: String = "test@example.invalid", url: String = "https://example.invalid/seerr") throws -> TVSeerrClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        return try TVSeerrClient(configuration: TVSeerrConfiguration(url: url, username: username, password: "fake-test-only"), sessionConfiguration: config)
    }
    static func main() async throws {
        for invalid in ["file:///tmp/test", "https://name:secret@example.invalid", "https://example.invalid?secret=x", "https://example.invalid#fragment", "example.invalid"] {
            do { _ = try TVSeerrClient.validatedURL(invalid); fatalError("Accepted invalid URL") }
            catch is TVSeerrError {}
        }
        var loginCount = 0
        var searchCount = 0
        Stub.handler = { request in
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
            let path = request.url!.path
            if path == "/seerr/api/v1/auth/local" {
                loginCount += 1
                return (200, "{\"permissions\":32}")
            }
            precondition(path == "/seerr/api/v1/search")
            precondition(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first!.value == "a & b")
            searchCount += 1
            if searchCount == 1 { return (401, "{}") }
            return (200, """
            {"page":1,"totalPages":1,"totalResults":4,"results":[
            {"id":1,"mediaType":"movie","title":"Available","mediaInfo":{"status":5}},
            {"id":2,"mediaType":"tv","name":"Pending","mediaInfo":{"status":2,"requests":[{"id":44,"status":1,"is4k":false}]}},
            {"id":3,"mediaType":"person","name":"Person"},
            {"id":4,"mediaType":"movie","title":"Blocked","mediaInfo":{"status":6}}]}
            """)
        }
        let local = try client()
        let page = try await local.search("a & b")
        precondition(loginCount == 2 && searchCount == 2)
        precondition(page.results.count == 3)
        precondition(page.results[0].availability == .available)
        precondition(page.results[1].mediaType == .series && page.results[1].request.status == .pending)
        precondition(!page.results[2].request.requestable)
        // The raw query is what Seerr checks for reserved characters, and the
        // decoded one is what it searches for, so each is encoded just once.
        var searched = ""
        Stub.handler = { request in
            precondition(request.url!.path == "/seerr/api/v1/search")
            searched = request.url!.absoluteString
            return (200, "{\"page\":1,\"totalPages\":0,\"totalResults\":0,\"results\":[]}")
        }
        for (typed, encoded) in [
            ("Mission: Impossible", "Mission%3A%20Impossible"),
            ("Monsters, Inc.", "Monsters%2C%20Inc."),
            ("Moulin Rouge!", "Moulin%20Rouge%21"),
            ("Ocean's Eleven", "Ocean%27s%20Eleven"),
            ("Romeo + Juliet", "Romeo%20%2B%20Juliet"),
            ("100% Wolf", "100%25%20Wolf"),
            ("Mission%3A", "Mission%253A"),
            ("Fast & Furious = 1?#", "Fast%20%26%20Furious%20%3D%201%3F%23"),
            ("(a)*[b]/$;@\\\"", "%28a%29%2A%5Bb%5D%2F%24%3B%40%5C%22"),
            ("Amélie", "Am%C3%A9lie"),
            ("Schitt’s", "Schitt%E2%80%99s"),
            ("千と千尋 🎬", "%E5%8D%83%E3%81%A8%E5%8D%83%E5%B0%8B%20%F0%9F%8E%AC"),
            ("WALL·E ٣", "WALL%C2%B7E%20%D9%A3"),
            ("aZ09-._~", "aZ09-._~"),
        ] {
            _ = try await local.search(typed)
            precondition(searched == "https://example.invalid/seerr/api/v1/search?query=\(encoded)&page=1", "Wrong query for \(typed): \(searched)")
            let items = URLComponents(string: searched)!.queryItems!
            precondition(items == [URLQueryItem(name: "query", value: typed), URLQueryItem(name: "page", value: "1")])
        }
        // An address with an escaped base path, a port or a trailing slash
        // keeps it, and one without a base path gets none.
        for (address, start) in [
            ("https://example.invalid", "https://example.invalid/api"),
            ("http://example.invalid:5055/", "http://example.invalid:5055/api"),
            ("https://example.invalid/my%20apps/seerr/", "https://example.invalid/my%20apps/seerr/api"),
        ] {
            Stub.handler = { request in
                if request.url!.path.hasSuffix("/auth/local") { return (200, "{\"permissions\":32}") }
                searched = request.url!.absoluteString
                return (200, "{\"page\":1,\"totalPages\":0,\"totalResults\":0,\"results\":[]}")
            }
            _ = try await client(url: address).search("Alien: Earth")
            precondition(searched == start + "/v1/search?query=Alien%3A%20Earth&page=1", "Wrong address: \(searched)")
        }
        Stub.handler = { request in
            switch request.url!.path {
            case "/seerr/api/v1/auth/jellyfin": return (200, "{\"permissions\":0}")
            case "/seerr/api/v1/tv/8": return (200, "{\"id\":8,\"name\":\"Series\",\"seasons\":[{\"seasonNumber\":0},{\"seasonNumber\":1}],\"externalIds\":{\"tvdbId\":123}}")
            default: fatalError("Wrong login or detail route")
            }
        }
        let imported = try client("imported-user")
        let detail = try await imported.detail(type: .series, id: 8)
        precondition(detail.title == "Series" && detail.numberOfSeasons == 1 && !detail.request.requestable)
        Stub.handler = { request in
            precondition(request.url!.path == "/seerr/api/v1/request" && request.httpMethod == "POST")
            let stream = request.httpBodyStream!
            stream.open(); defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 8192)
            let count = stream.read(&bytes, maxLength: bytes.count)
            let body = try JSONSerialization.jsonObject(with: Data(bytes.prefix(count))) as! [String: Any]
            precondition(body["mediaType"] as? String == "tv" && body["seasons"] as? String == "all")
            precondition(body["mediaId"] as? Int == 8)
            return (201, "{\"id\":55,\"status\":1}")
        }
        let record = try await local.create(CreateRequestInput(mediaType: .series, tmdbId: 8, tvdbId: nil, imdbId: nil, title: "Series", year: nil, overview: nil, posterPath: nil, backdropPath: nil))
        precondition(record.id == "55" && record.status == .pending)
        var skip = "0"
        let detailCount = Counter()
        let meCount = Counter()
        Stub.handler = { request in
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
            precondition(request.value(forHTTPHeaderField: "X-Api-Key") == nil)
            switch request.url!.path {
            case "/seerr/api/v1/auth/local": return (200, "{\"permissions\":32}")
            case "/seerr/api/v1/auth/me":
                meCount.add()
                return (200, "{\"id\":7,\"permissions\":32}")
            case "/seerr/api/v1/user/7/requests":
                precondition(request.httpMethod == "GET")
                precondition(["take=20&skip=0", "take=20&skip=20"].contains(request.url!.query))
                let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
                precondition(items.contains(URLQueryItem(name: "take", value: "20")))
                precondition(items.contains(URLQueryItem(name: "skip", value: skip)))
                return (200, """
                {"pageInfo":{"pages":2,"pageSize":20,"results":24,"page":1},"results":[
                {"id":91,"status":1,"is4k":false,"type":"movie","createdAt":"2026-01-02T03:04:05.000Z","updatedAt":"2026-01-03T03:04:05.000Z","media":{"tmdbId":603,"mediaType":"movie","status":2},"requestedBy":{"id":7}},
                {"id":90,"status":2,"type":"tv","media":{"tmdbId":8,"mediaType":"tv","status":5},"requestedBy":{"id":7}},
                {"id":89,"status":3,"type":"movie","media":{"tmdbId":603,"mediaType":"movie","status":1},"requestedBy":{"id":7}},
                {"id":88,"status":1,"type":"movie","media":{"tmdbId":603,"mediaType":"movie","status":2},"requestedBy":{"id":9}},
                {"id":87,"status":1,"media":{"mediaType":"movie"},"requestedBy":{"id":7}}]}
                """)
            case "/seerr/api/v1/movie/603":
                detailCount.add()
                return (200, "{\"id\":603,\"title\":\"Movie\",\"releaseDate\":\"1999-03-31\",\"posterPath\":\"/p.jpg\"}")
            case "/seerr/api/v1/tv/8":
                detailCount.add()
                return (200, "{\"id\":8,\"name\":\"Series\"}")
            default: fatalError("Wrong My Requests route")
            }
        }
        let mine = try client()
        let requests = try await mine.myRequests()
        precondition(meCount.value == 1 && detailCount.value == 2)
        precondition(requests.requests.map(\.id) == ["91", "90", "89", "88"] && requests.nextCursor == "5")
        precondition(requests.requests[0].request.title == "Movie" && requests.requests[0].request.year == 1999)
        precondition(requests.requests[0].request.posterPath == "/p.jpg" && requests.requests[0].request.mediaType == .movie)
        precondition(requests.requests[0].request.status == .pending && requests.requests[0].canCancel)
        precondition(requests.requests[0].request.createdAt.timeIntervalSince1970 == 1_767_323_045)
        precondition(requests.requests[1].request.mediaType == .series && requests.requests[1].request.status == .completed)
        precondition(!requests.requests[1].canCancel)
        precondition(requests.requests[2].request.outcome == .declined && !requests.requests[2].canCancel)
        precondition(requests.requests[3].request.status == .pending && !requests.requests[3].canCancel)
        skip = "20"
        _ = try await mine.myRequests(skip: 20)
        precondition(meCount.value == 1 && detailCount.value == 2)
        precondition(TVSeerrClient.recordState(request: 2, media: 3).status == .approved)
        precondition(TVSeerrClient.recordState(request: 4, media: nil).outcome == .failed)
        precondition(TVSeerrClient.recordState(request: 5, media: nil).status == .completed)
        let deleteCount = Counter()
        Stub.handler = { request in
            precondition(request.url!.path == "/seerr/api/v1/request/91" && request.httpMethod == "DELETE")
            precondition(request.httpBodyStream == nil && request.httpBody == nil)
            deleteCount.add()
            return (204, "")
        }
        try await mine.cancel(requestID: "91")
        precondition(deleteCount.value == 1)
        do { try await mine.cancel(requestID: "../user/1"); fatalError("Accepted an invalid request ID") }
        catch is TVSeerrError { precondition(deleteCount.value == 1) }
        Stub.handler = { request in
            if request.url!.path == "/seerr/api/v1/auth/local" { return (200, "{\"id\":7,\"permissions\":32}") }
            precondition(request.url!.path == "/seerr/api/v1/request/90" && request.httpMethod == "DELETE")
            deleteCount.add()
            return (401, "fake-test-only")
        }
        do { try await mine.cancel(requestID: "90"); fatalError("Accepted a refused cancel") }
        catch let error as TVSeerrError {
            precondition(deleteCount.value == 3 && !error.localizedDescription.contains("fake-test-only"))
            precondition(error.localizedDescription.contains("cancelled"))
        }
        Stub.handler = { _ in (403, "fake-test-only") }
        do { try await client().authenticate(); fatalError("Accepted failed login") }
        catch let error as TVSeerrError { precondition(!error.localizedDescription.contains("fake-test-only")) }
        print("PASS: URL validation, private headers, base paths, query encoding, session renewal, local/imported login routes, media/permission mapping, TV request body, My Requests routes, bounded title lookups, status mapping, the cancel rule and redacted errors")
    }
}
SWIFT
swiftc -swift-version 5 -parse-as-library "$test_dir/Client.swift" "$test_dir/Models.swift" "$test_dir/Checks.swift" -o "$test_dir/checks"
"$test_dir/checks"
