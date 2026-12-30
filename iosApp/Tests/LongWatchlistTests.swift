import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A watchlist too long for one address must read exactly as one reply
/// would: the same titles, order, pages and totals, or an error. The stub
/// server answers as Jellyfin and Emby do, and refuses a request line over
/// 8,192 bytes with 414.
final class LongWatchlistTests: XCTestCase {
    private enum Provider: CaseIterable { case jellyfin, emby }

    /// Both servers' adapters, asked the same way.
    private struct Client {
        let route: ([String: String]) async throws -> CatalogResponse
        let typed: ([String: String]) async throws -> CatalogResponse
        let storagePrefix: String
    }

    private let user = "00000000000000longwatchlistuser0"
    private var session: URLSession?
    private var prefixes = Set<String>()

    override func tearDown() async throws {
        for prefix in prefixes {
            UserDefaults.standard.removeObject(forKey: ProviderWatchlistStore.listKey(prefix))
            UserDefaults.standard.removeObject(forKey: ProviderWatchlistStore.changesKey(prefix))
        }
        session?.invalidateAndCancel()
        session = nil
        LongWatchlistStub.server = nil
        try await super.tearDown()
    }

    private func client(_ provider: Provider, server: LongWatchlistServer, basePath: String = "") -> Client {
        LongWatchlistStub.server = server
        session?.invalidateAndCancel()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LongWatchlistStub.self]
        let session = URLSession(configuration: configuration)
        self.session = session
        let address = "https://media.example.test" + basePath
        let client: Client
        switch provider {
        case .jellyfin:
            let adapter = JellyfinAdapter(connection: JellyfinConnection(
                serverURL: address, token: "test-token", userID: user, identity: nil, sessionOverride: session
            ))
            client = Self.client(adapter, prefix: adapter.storagePrefix)
        case .emby:
            let adapter = EmbyAdapter(connection: EmbyConnection(
                serverURL: address, token: "test-token", userID: user, identity: nil, sessionOverride: session
            ))
            client = Self.client(adapter, prefix: adapter.storagePrefix)
        }
        prefixes.insert(client.storagePrefix)
        return client
    }

    private static func client(_ adapter: some MediaServerClient, prefix: String) -> Client {
        Client(
            route: { query in
                let object = try await adapter.route(method: "GET", path: "/api/v1/watchlist", query: query, body: nil)
                return try HTTPClient.makeJSONDecoder().decode(CatalogResponse.self, from: JSONSerialization.data(withJSONObject: object))
            },
            typed: { query in
                let answer = try await adapter.typedAnswer(
                    method: "GET", path: "/api/v1/watchlist", query: query, expecting: CatalogResponse.self
                )
                guard case .typed(let value)? = answer else { throw URLError(.cannotParseResponse) }
                return try XCTUnwrap(value as? CatalogResponse)
            },
            storagePrefix: prefix
        )
    }

    private func save(_ ids: [String], _ client: Client) {
        UserDefaults.standard.set(ids, forKey: ProviderWatchlistStore.listKey(client.storagePrefix))
    }

    /// Every page, read as tracker sync does: a repeat or an empty page that
    /// promises more is a failure.
    private func readAll(
        _ read: ([String: String]) async throws -> CatalogResponse, _ query: [String: String] = [:], limit: Int = 100
    ) async throws -> (ids: [String], total: Int?) {
        var ids: [String] = []
        while true {
            let page = try await read(query.merging(["offset": String(ids.count), "limit": String(limit)]) { _, new in new })
            ids += page.items.map(\.contentId)
            XCTAssertEqual(Set(ids).count, ids.count)
            guard page.hasMore == true else { return (ids, page.total) }
            guard !page.items.isEmpty, page.items.count <= limit else { throw URLError(.cannotParseResponse) }
        }
    }

    private func watchStatusKey(_ provider: Provider) -> String {
        provider == .emby ? "emby_watch_status" : "jellyfin_watch_status"
    }

    // MARK: - One request

    func testAListThatFitsStillSendsTheSameSingleRequest() async throws {
        let jellyfin = LongWatchlistServer(count: 239)
        let jellyfinClient = client(.jellyfin, server: jellyfin)
        save(jellyfin.ids, jellyfinClient)
        _ = try await jellyfinClient.route(["offset": "0", "limit": "100"])
        _ = try await jellyfinClient.typed(["offset": "100", "limit": "100"])
        XCTAssertEqual(jellyfin.requests.map(\.absoluteString), try ["0", "100"].map { offset in
            try JellyfinConnection.url(serverURL: "https://media.example.test", path: "/Items", query: [
                "CollapseBoxSetItems": "false", "EnableUserData": "true", "Fields": JellyfinAdapter.browseFields,
                "Ids": jellyfin.ids.joined(separator: ","), "Limit": "100", "Recursive": "true", "SortBy": "SortName",
                "SortOrder": "Ascending", "StartIndex": offset, "UserId": user,
            ]).absoluteString
        })

        // Emby's own IDs are short numbers, so 400 of them fit easily.
        let emby = LongWatchlistServer(count: 400, shortIDs: true, ignoresCase: true)
        let embyClient = client(.emby, server: emby)
        save(emby.ids, embyClient)
        _ = try await embyClient.route(["offset": "0", "limit": "100"])
        _ = try await embyClient.typed(["offset": "100", "limit": "100"])
        XCTAssertEqual(emby.requests.map(\.absoluteString), try ["0", "100"].map { offset in
            try EmbyConnection.url(serverURL: "https://media.example.test", path: "/Users/\(user)/Items", query: [
                "EnableUserData": "true", "Fields": EmbyAdapter.browseFields, "Ids": emby.ids.joined(separator: ","),
                "Limit": "100", "Recursive": "true", "SortBy": "SortName", "SortOrder": "Ascending",
                "StartIndex": offset, "UserId": user,
            ]).absoluteString
        })
    }

    // MARK: - Batches

    func testEveryLengthAndSortReadsAsOneReplyWould() async throws {
        for provider in Provider.allCases {
            for count in [239, 241, 250, 400] {
                let server = LongWatchlistServer(count: count, ignoresCase: provider == .emby)
                let client = client(provider, server: server)
                // Titles the server no longer has stay on Vivid's list.
                save(server.ids + ["ffffffffffffffffffffffffffffffff"], client)
                var sorts = ["title", "year", "release_date", "added_at", "rating", "runtime"]
                if provider == .jellyfin { sorts.append("latest_episode_added") }
                for sort in sorts {
                    for order in ["asc", "desc"] {
                        let expected = server.reference(sort: sort, descending: order == "desc")
                        let query = ["sort": sort, "order": order]
                        let label = "\(provider) \(count) \(sort) \(order)"
                        let route = try await readAll(client.route, query)
                        XCTAssertEqual(route.ids, expected, label)
                        XCTAssertEqual(route.total, count, label)
                        let typed = try await readAll(client.typed, query, limit: 37)
                        XCTAssertEqual(typed.ids, expected, label)
                        XCTAssertEqual(typed.total, count, label)
                    }
                }
                XCTAssertFalse(server.refusedARequest, "\(provider) \(count)")
            }
        }
    }

    func testOlderJellyfinReleaseDatesWithoutAYearFallback() async throws {
        let server = LongWatchlistServer(count: 400, yearFillsReleaseDate: false)
        let client = client(.jellyfin, server: server)
        save(server.ids, client)
        for order in ["asc", "desc"] {
            let read = try await readAll(client.route, ["sort": "release_date", "order": order])
            XCTAssertEqual(read.ids, server.reference(sort: "release_date", descending: order == "desc"))
        }
    }

    /// A filter can leave only titles without the value a list is sorted by.
    func testAListWhoseTitlesAllLackAReleaseDateStillLoads() async throws {
        for fallback in [true, false] {
            let server = LongWatchlistServer(count: 1_800, yearFillsReleaseDate: fallback)
            let client = client(.jellyfin, server: server)
            let undated = Set(server.titles.filter { $0.premiere == nil }.map(\.id))
            save(server.ids.filter(undated.contains), client)
            let read = try await readAll(client.route, ["sort": "release_date", "order": "asc"])
            XCTAssertEqual(Set(read.ids), undated)
            if fallback {
                XCTAssertEqual(read.ids, server.reference(sort: "release_date", descending: false) { undated.contains($0.id) })
            }
        }
    }

    func testFiltersAndTotalsApplyAcrossBatches() async throws {
        for provider in Provider.allCases {
            let server = LongWatchlistServer(count: 400, ignoresCase: provider == .emby)
            let client = client(provider, server: server)
            save(server.ids, client)
            let filters: [([String: String], (LongWatchlistServer.Title) -> Bool)] = [
                (["type": "series"], { $0.type == "Series" }),
                (["genre": "Drama"], { $0.genre == "Drama" }),
                ([watchStatusKey(provider): "unwatched", "type": "movie"], { !$0.played && $0.type == "Movie" }),
                (["genre": "Nothing"], { _ in false }),
            ]
            for (query, keeps) in filters {
                let expected = server.reference(sort: "title", descending: false, where: keeps)
                for read in [client.route, client.typed] {
                    let result = try await readAll(read, query)
                    XCTAssertEqual(result.ids, expected)
                    XCTAssertEqual(result.total, expected.count)
                }
            }
        }
    }

    func testShortEmbyIDsAreBatchedOnceTheyAreTooLong() async throws {
        let server = LongWatchlistServer(count: 1_300, shortIDs: true, ignoresCase: true)
        let client = client(.emby, server: server)
        save(server.ids, client)
        let read = try await readAll(client.route)
        XCTAssertEqual(read.ids, server.reference(sort: "title", descending: false))
        XCTAssertFalse(server.refusedARequest)
    }

    func testALongBasePathCountsTowardsTheAddress() async throws {
        let server = LongWatchlistServer(count: 230)
        let client = client(.jellyfin, server: server, basePath: "/" + String(repeating: "media", count: 200))
        save(server.ids, client)
        let read = try await readAll(client.route)
        XCTAssertEqual(read.ids, server.reference(sort: "title", descending: false))
        XCTAssertFalse(server.refusedARequest)
        XCTAssertGreaterThan(server.requests.count, 1)
    }

    func testAProxyWithALowerLimitGetsBatches() async throws {
        let server = LongWatchlistServer(count: 200, longestLine: 4_096)
        let client = client(.jellyfin, server: server)
        save(server.ids, client)
        let read = try await readAll(client.route)
        XCTAssertEqual(read.ids, server.reference(sort: "title", descending: false))
        // Only the first page tries the whole list.
        XCTAssertEqual(server.requests.filter { LongIDListRequest.lineLength($0) > 4_096 }.count, 1)
    }

    func testEmbyRefusesASortItsItemsCannotRepeat() async throws {
        let query = ["sort": "latest_episode_added", "order": "desc", "offset": "0", "limit": "100"]
        let server = LongWatchlistServer(count: 400, ignoresCase: true)
        let long = client(.emby, server: server)
        save(server.ids, long)
        for read in [long.route, long.typed] {
            do {
                _ = try await read(query)
                XCTFail("expected an unsupported sort")
            } catch EmbyError.unsupportedFeature {}
        }
        XCTAssertTrue(server.requests.isEmpty)

        let short = LongWatchlistServer(count: 50, ignoresCase: true)
        let fits = client(.emby, server: short)
        save(short.ids, fits)
        let page = try await fits.route(query)
        XCTAssertEqual(page.total, 50)
    }

    // MARK: - Newest first

    /// Every page of a list of any length: the newest title first, then the
    /// ones with no saved date A to Z, each once.
    func testTheWatchlistPageShowsTheNewestFirstOnEveryPage() async throws {
        for provider in Provider.allCases {
            for count in [3, 100, 239, 241, 400] {
                let server = LongWatchlistServer(count: count, ignoresCase: provider == .emby)
                let client = client(provider, server: server)
                // Every fourth title is from before changes were dated, some
                // share a time, and one has left the server.
                var document: ProviderWatchlistDocument = ["ffffffffffffffffffffffffffffffff": 9_999_999]
                for (index, id) in server.ids.enumerated() where index % 4 != 0 {
                    document[id] = Int64(1_000 + (index * 7_919) % 97)
                }
                save(server.ids + ["ffffffffffffffffffffffffffffffff"], client)
                UserDefaults.standard.set(
                    ProviderWatchlistPolicy.encoded(document), forKey: ProviderWatchlistStore.changesKey(client.storagePrefix)
                )
                let expected = server.reference(sort: "title", descending: false).enumerated().sorted {
                    let left = document[$0.element] ?? 0, right = document[$1.element] ?? 0
                    return left == right ? $0.offset < $1.offset : left > right
                }.map(\.element)
                let query = ["sort": WatchlistOrder.sort]
                for (read, limit) in [(client.route, 100), (client.typed, 37), (client.typed, 200)] {
                    let result = try await readAll(read, query, limit: limit)
                    XCTAssertEqual(result.ids, expected, "\(provider) \(count) \(limit)")
                    XCTAssertEqual(result.total, count)
                }
                let movies = try await readAll(client.typed, query.merging(["type": "movie"]) { _, new in new }, limit: 70)
                let kinds = Dictionary(uniqueKeysWithValues: server.titles.map { ($0.id, $0.type) })
                XCTAssertEqual(movies.ids, expected.filter { kinds[$0] == "Movie" })
                XCTAssertFalse(server.refusedARequest)
                XCTAssertFalse(server.requests.contains { $0.absoluteString.contains(WatchlistOrder.requestSort) })
            }
        }
    }

    func testTheNewestFirstOrderIsReadOnceForAllItsPages() async throws {
        for provider in Provider.allCases {
            let server = LongWatchlistServer(count: 200, ignoresCase: provider == .emby)
            let client = client(provider, server: server)
            save(server.ids, client)
            _ = try await client.typed(["sort": WatchlistOrder.sort, "offset": "0", "limit": "200"])
            XCTAssertEqual(server.requests.count, 1, "a list that fits its page is one request")
            _ = try await readAll(client.typed, ["sort": WatchlistOrder.sort], limit: 50)
            XCTAssertEqual(server.requests.count, 1 + 1 + 4)

            // A title added since then moves to the front, with a new order.
            ProviderWatchlistStore.set(server.ids[150], present: false, prefix: client.storagePrefix)
            ProviderWatchlistStore.set(server.ids[150], present: true, prefix: client.storagePrefix)
            let page = try await client.typed(["sort": WatchlistOrder.sort, "offset": "0", "limit": "50"])
            XCTAssertEqual(page.items.first?.contentId, server.ids[150])
        }
    }

    /// A library taken away between two pages leaves a gap as long as a
    /// page, and takes a title already shown. What follows is still reached.
    func testTitlesThatLeaveTheServerBetweenPagesNeverEndTheListEarly() async throws {
        for provider in Provider.allCases {
            let server = LongWatchlistServer(count: 230, ignoresCase: provider == .emby)
            let client = client(provider, server: server)
            save(server.ids, client)
            for (index, id) in server.ids.enumerated() {
                ProviderWatchlistStore.set(id, present: false, prefix: client.storagePrefix)
                ProviderWatchlistStore.set(id, present: true, prefix: client.storagePrefix, now: Date(timeIntervalSince1970: 2_000_000_000 - Double(index)))
            }
            let read: (Int) async throws -> CatalogResponse = { offset in
                try await client.typed(["sort": WatchlistOrder.sort, "offset": String(offset), "limit": "50"])
            }
            var shown = try await read(0).items.map(\.contentId)
            XCTAssertEqual(shown, Array(server.ids[..<50]))
            server.remove(Set(server.ids[50..<150]).union([server.ids[10]]))
            while true {
                let page = try await read(shown.count)
                shown += page.items.map(\.contentId)
                guard page.hasMore == true, !page.items.isEmpty else { break }
            }
            XCTAssertEqual(shown, Array(server.ids[..<50] + server.ids[150...]), "\(provider)")
        }
    }

    /// Trackers, Live and the Calendar read the list without the sort, and
    /// must keep getting the server's own order.
    func testAReadWithoutTheSortIsUnchanged() async throws {
        for provider in Provider.allCases {
            let server = LongWatchlistServer(count: 50, ignoresCase: provider == .emby)
            let client = client(provider, server: server)
            for id in server.ids { ProviderWatchlistStore.set(id, present: true, prefix: client.storagePrefix) }
            let read = try await readAll(client.route)
            XCTAssertEqual(read.ids, server.reference(sort: "title", descending: false))
        }
    }

    func testAFailedNewestFirstReadShowsNothingPartial() async throws {
        for provider in Provider.allCases {
            for fault in [LongWatchlistServer.Fault.status(500), .missingRow, .noItems, .empty] {
                let server = LongWatchlistServer(count: 90, ignoresCase: provider == .emby)
                let client = client(provider, server: server)
                save(server.ids, client)
                server.setFault(fault, onBatchWith: server.ids[10])
                do {
                    let page = try await client.typed(["sort": WatchlistOrder.sort, "offset": "0", "limit": "40"])
                    XCTFail("\(provider) \(fault) gave \(page.items.count)")
                } catch {}
            }
        }
    }

    // MARK: - Failures

    func testOneBadBatchFailsTheWholeRead() async throws {
        for provider in Provider.allCases {
            for fault in [LongWatchlistServer.Fault.status(500), .status(414), .missingRow, .noItems, .empty] {
                let server = LongWatchlistServer(count: 400, ignoresCase: provider == .emby)
                let client = client(provider, server: server)
                save(server.ids, client)
                server.setFault(fault, onBatchWith: server.ids[399])
                for read in [client.route, client.typed] {
                    for offset in ["0", "100"] {
                        do {
                            let page = try await read(["offset": offset, "limit": "100"])
                            XCTFail("\(provider) \(fault) gave \(page.items.count) of \(page.total ?? -1)")
                        } catch {
                            XCTAssertFalse(error is CancellationError, "\(provider) \(fault)")
                        }
                    }
                }
                // Nothing partial was kept for the next read.
                server.setFault(nil, onBatchWith: "")
                let read = try await readAll(client.route)
                XCTAssertEqual(read.ids, server.reference(sort: "title", descending: false))
            }
        }
    }

    // MARK: - Reuse

    func testLaterPagesReuseTheReadUntilTheWatchlistChanges() async throws {
        for provider in Provider.allCases {
            let server = LongWatchlistServer(count: 400, ignoresCase: provider == .emby)
            let client = client(provider, server: server)
            save(Array(server.ids.dropLast()), client)
            let first = try await client.route(["offset": "0", "limit": "100"])
            XCTAssertEqual(first.total, 399)
            let batches = server.requests.count
            XCTAssertGreaterThan(batches, 1)
            _ = try await client.typed(["offset": "100", "limit": "100"])
            XCTAssertEqual(server.requests.count, batches)

            // A change is read again, at any page.
            save(server.ids, client)
            let changed = try await client.route(["offset": "100", "limit": "100"])
            XCTAssertEqual(changed.total, 400)
            XCTAssertEqual(server.requests.count, batches * 2)

            // So is a refresh, which starts from the first page.
            _ = try await client.route(["offset": "0", "limit": "100"])
            XCTAssertEqual(server.requests.count, batches * 3)
        }
    }

    private func identity(server: String = "jellyfin:one", address: String = "https://media.example.test",
                          generation: UUID, profile: String = "one") -> CapturedOrdinaryRequestAuth {
        CapturedOrdinaryRequestAuth(
            account: RefreshAccountIdentity(serverId: server, serverURL: address, credentialGenerationID: generation),
            credentialOwner: .persistentServer(serverId: server), accessToken: "token", profileId: profile, profileToken: nil
        )
    }

    func testASavedListAnswersOnlyItsOwnSignInAndExpires() async throws {
        let listings = LongIDListings()
        let generation = UUID()
        let address = URL(string: "https://media.example.test/Items")!
        func key(_ identity: CapturedOrdinaryRequestAuth, _ ids: String = "1,2") -> LongIDListings.Key {
            LongIDListings.Key(identity: identity, address: address, query: ["Ids": ids])
        }
        let saved = key(identity(generation: generation))
        _ = try await listings.rows(for: saved, offset: 0) { [Data("1".utf8)] }
        let kept = await listings.rows(for: saved)
        XCTAssertEqual(kept, [Data("1".utf8)])
        let others = [
            key(identity(server: "jellyfin:two", generation: generation)),
            key(identity(address: "https://other.example.test", generation: generation)),
            key(identity(generation: UUID())),
            key(identity(generation: generation, profile: "two")),
            key(identity(generation: generation), "1"),
        ]
        for other in others {
            let rows = await listings.rows(for: other)
            XCTAssertNil(rows)
        }
        let expired = await listings.rows(for: saved, now: Date().addingTimeInterval(LongIDListings.lifetime + 1))
        XCTAssertNil(expired)
    }

    func testAnOlderReadNeverReplacesANewerOne() async throws {
        let listings = LongIDListings()
        let key = LongIDListings.Key(identity: nil, address: URL(string: "https://media.example.test")!, query: [:])
        let (started, startedSignal) = AsyncStream.makeStream(of: Void.self)
        let (release, releaseSignal) = AsyncStream.makeStream(of: Void.self)
        let older = Task {
            try await listings.rows(for: key, offset: 0) {
                startedSignal.finish()
                for await _ in release {}
                return [Data("old".utf8)]
            }
        }
        for await _ in started {}
        _ = try await listings.rows(for: key, offset: 0) { [Data("new".utf8)] }
        releaseSignal.finish()
        _ = try await older.value
        let kept = await listings.rows(for: key)
        XCTAssertEqual(kept, [Data("new".utf8)])
    }

    /// A proxy can take the first page's address and refuse a later page's,
    /// which is a little longer.
    func testARefreshReadInOnePieceDropsTheOlderMerge() async throws {
        actor Asked {
            private(set) var count = 0
            func add() { count += 1 }
        }
        let asked = Asked()
        let ids = (0..<200).map { String(format: "%032x", $0) }
        func request(offset: Int) -> LongIDListRequest {
            LongIDListRequest(
                query: ["Ids": ids.joined(separator: ","), "SortBy": "SortName", "StartIndex": String(offset), "Limit": "100"],
                identity: nil, sortFields: ["SortName": .init(property: "SortName", kind: .name)],
                unsupportedSort: JellyfinError.unsupportedFeature, invalidResponse: JellyfinError.invalidResponse,
                url: { try JellyfinConnection.url(serverURL: "https://media.example.test", path: "/Items", query: $0) },
                fetch: { query in
                    await asked.add()
                    guard query["StartIndex"] == "0" else { throw HTTPError.http(statusCode: 414, body: nil) }
                    let rows = (query["Ids"] ?? "").split(separator: ",").map { #"{"Id":"\#($0)","SortName":"\#($0)"}"# }
                    return Data("{\"Items\":[\(rows.joined(separator: ","))],\"TotalRecordCount\":\(rows.count)}".utf8)
                }
            )
        }
        let listings = LongIDListings()
        _ = try await request(offset: 100).page(listings: listings)
        let merged = await asked.count
        _ = try await request(offset: 100).page(listings: listings)
        let reused = await asked.count
        XCTAssertEqual(reused, merged)
        _ = try await request(offset: 0).page(listings: listings)
        _ = try await request(offset: 100).page(listings: listings)
        let refreshed = await asked.count
        XCTAssertEqual(refreshed, merged * 2 + 1, "the later page is read again after the refresh")
    }

    func testBatchesAreAskedForAFewAtATime() async throws {
        actor Gauge {
            private(set) var highest = 0
            private(set) var total = 0
            private var current = 0
            func enter() { current += 1; total += 1; highest = max(highest, current) }
            func leave() { current -= 1 }
        }
        let gauge = Gauge()
        let ids = (0..<1_000).map { String(format: "%032x", $0) }
        let request = LongIDListRequest(
            query: ["Ids": ids.joined(separator: ","), "SortBy": "SortName", "StartIndex": "0", "Limit": "100"],
            identity: nil, sortFields: ["SortName": .init(property: "SortName", kind: .name)],
            unsupportedSort: JellyfinError.unsupportedFeature, invalidResponse: JellyfinError.invalidResponse,
            url: { try JellyfinConnection.url(serverURL: "https://media.example.test", path: "/Items", query: $0) },
            fetch: { query in
                await gauge.enter()
                try await Task.sleep(for: .milliseconds(10))
                await gauge.leave()
                let rows = (query["Ids"] ?? "").split(separator: ",").map { #"{"Id":"\#($0)","SortName":"\#($0)"}"# }
                return Data("{\"Items\":[\(rows.joined(separator: ","))],\"TotalRecordCount\":\(rows.count)}".utf8)
            }
        )
        _ = try await request.page(listings: LongIDListings())
        let (highest, total) = await (gauge.highest, gauge.total)
        XCTAssertEqual(highest, LongIDListRequest.concurrentBatches)
        XCTAssertGreaterThan(total, highest)
    }
}

/// A library that filters, sorts and pages an ID query as the servers' own
/// database does, missing values lowest, and keeps the addresses it was asked.
private final class LongWatchlistServer: @unchecked Sendable {
    struct Title {
        let id: String
        let name: String
        let sortName: String
        let type: String
        let genre: String
        let year: Int
        let premiere: String?
        let created: String
        let rating: Double?
        let runtime: Int
        let lastAdded: String?
        let played: Bool
    }

    enum Fault { case status(Int), missingRow, noItems, empty }

    let titles: [Title]
    private let ignoresCase: Bool
    private let yearFillsReleaseDate: Bool
    private let longestLine: Int
    private let lock = NSLock()
    private var asked: [URL] = []
    private var refused = false
    private var fault: (kind: Fault, id: String)?
    private var removed = Set<String>()

    var ids: [String] { titles.map(\.id) }
    var requests: [URL] { lock.withLock { asked } }
    var refusedARequest: Bool { lock.withLock { refused } }

    init(count: Int, shortIDs: Bool = false, ignoresCase: Bool = false, yearFillsReleaseDate: Bool = true, longestLine: Int = 8_192) {
        self.ignoresCase = ignoresCase
        self.yearFillsReleaseDate = yearFillsReleaseDate
        self.longestLine = longestLine
        titles = (0..<count).map { index in
            // Spread so neighbours on the watchlist land far apart in every
            // order, with plenty of titles sharing a value.
            let spread = (index * 7_919) % 1_009
            let series = index % 3 == 0
            let year = 1980 + spread % 40
            let letter = String(UnicodeScalar(UInt8(97 + spread % 26)))
            let word = letter + (spread % 5 == 0 ? "é" : "") + " film \(String(format: "%04d", spread / 4))"
            return Title(
                id: shortIDs ? String(100_000 + index) : String(format: "%032x", 0xabc000 + index),
                name: "Title \(String(format: "%05d", (index * 31) % 10_007))",
                sortName: ignoresCase && index % 2 == 0 ? word.uppercased() : word,
                type: series ? "Series" : "Movie", genre: index % 4 == 0 ? "Drama" : "Comedy", year: year,
                premiere: index % 7 == 0 ? nil : "\(year)-0\(1 + spread % 9)-11T00:00:00.0000000Z",
                // Jellyfin writes the fraction in full or trimmed.
                created: "2025-01-0\(1 + spread % 9)T10:00:00." + (index % 2 == 0 ? "5000000Z" : "\(spread % 10)25Z"),
                rating: index % 11 == 0 ? nil : Double(spread % 90) / 10, runtime: (spread % 120) * 600_000_000,
                lastAdded: !series ? nil : index % 9 == 0 ? "0001-01-01T00:00:00.0000000Z" : "2026-0\(1 + spread % 9)-02T00:00:00.0000000Z",
                played: index % 5 == 0
            )
        }
    }

    func setFault(_ kind: Fault?, onBatchWith id: String) {
        lock.withLock { fault = kind.map { ($0, id) } }
    }

    func remove(_ ids: Set<String>) { lock.withLock { removed = ids } }

    // MARK: - Order

    private enum Key {
        case missing, number(Double), text(String)

        static func compare(_ lhs: Key, _ rhs: Key) -> Int {
            switch (lhs, rhs) {
            case (.missing, .missing): return 0
            case (.missing, _): return -1
            case (_, .missing): return 1
            case (.number(let lhs), .number(let rhs)): return lhs < rhs ? -1 : lhs > rhs ? 1 : 0
            case (.text(let lhs), .text(let rhs)):
                if Array(lhs.utf8) == Array(rhs.utf8) { return 0 }
                return lhs.utf8.lexicographicallyPrecedes(rhs.utf8) ? -1 : 1
            default: return 0
            }
        }
    }

    /// A date as the database holds it, with its full fraction.
    private static func date(_ value: String) -> Key {
        guard !value.hasPrefix("0001") else { return .missing }
        return .text(value.replacingOccurrences(of: "Z", with: "").padding(toLength: 27, withPad: "0", startingAt: 0))
    }

    private func keys(_ title: Title, sortBy: String) -> [Key] {
        let sortName = Key.text(ignoresCase ? title.sortName.lowercased() : title.sortName)
        switch sortBy {
        case "ProductionYear": return [.number(Double(title.year))]
        case "PremiereDate":
            if let premiere = title.premiere { return [Self.date(premiere)] }
            return [yearFillsReleaseDate ? Self.date("\(title.year)-01-01T00:00:00.0000000Z") : .missing]
        case "DateCreated": return [Self.date(title.created)]
        case "CommunityRating": return [title.rating.map(Key.number) ?? .missing]
        case "Runtime": return [.number(Double(title.runtime))]
        case "DateLastContentAdded,SortName": return [title.lastAdded.map(Self.date) ?? .missing, sortName]
        default: return [sortName, .text(title.name)]
        }
    }

    private func sorted(_ titles: [Title], sortBy: String, descending: Bool) -> [Title] {
        titles.enumerated().map { (offset: $0.offset, title: $0.element, keys: keys($0.element, sortBy: sortBy)) }.sorted { lhs, rhs in
            for (left, right) in zip(lhs.keys, rhs.keys) {
                let result = Key.compare(left, right)
                if result != 0 { return descending ? result > 0 : result < 0 }
            }
            return lhs.offset < rhs.offset
        }.map(\.title)
    }

    /// The IDs one request for the whole list would give.
    func reference(sort: String, descending: Bool, where keeps: (Title) -> Bool = { _ in true }) -> [String] {
        let names = [
            "year": "ProductionYear", "release_date": "PremiereDate", "added_at": "DateCreated", "rating": "CommunityRating",
            "runtime": "Runtime", "latest_episode_added": "DateLastContentAdded,SortName",
        ]
        return sorted(titles.filter(keeps), sortBy: names[sort] ?? "SortName", descending: descending).map(\.id)
    }

    // MARK: - Requests

    func reply(to url: URL) -> (Int, Data) {
        let query = Dictionary(
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        ) { _, last in last }
        let ids = Set((query["Ids"] ?? "").split(separator: ",").map(String.init))
        let line = "GET \(url.absoluteString.replacingOccurrences(of: "https://media.example.test", with: "")) HTTP/1.1\r\n"
        let tooLong = line.utf8.count > longestLine
        let fault = lock.withLock { () -> Fault? in
            asked.append(url)
            if tooLong { refused = true }
            return self.fault.flatMap { ids.contains($0.id) ? $0.kind : nil }
        }
        if tooLong { return (414, Data()) }
        if case .status(let status)? = fault { return (status, Data()) }
        if case .empty? = fault { return (200, Data()) }
        if case .noItems? = fault { return (200, Data("{}".utf8)) }

        let removed = lock.withLock { self.removed }
        let kept = titles.filter { title in
            ids.contains(title.id) && !removed.contains(title.id)
                && query["IncludeItemTypes"].map { $0.split(separator: ",").contains(Substring(title.type)) } ?? true
                && query["Genres"].map { $0 == title.genre } ?? true
                && query["IsPlayed"].map { $0 == String(title.played) } ?? true
        }
        let ordered = sorted(kept, sortBy: query["SortBy"] ?? "", descending: query["SortOrder"] == "Descending")
        var page = ordered.dropFirst(Int(query["StartIndex"] ?? "") ?? 0).prefix(Int(query["Limit"] ?? "") ?? .max)
        if case .missingRow? = fault { page = page.dropLast() }
        let fields = Set((query["Fields"] ?? "").split(separator: ",").map(String.init))
        let rows = page.map { title -> [String: Any] in
            var row: [String: Any] = [
                "Id": title.id, "Name": title.name, "Type": title.type, "ProductionYear": title.year,
                "RunTimeTicks": title.runtime, "UserData": ["Played": title.played],
            ]
            row["PremiereDate"] = title.premiere
            row["CommunityRating"] = title.rating
            if fields.contains("SortName") { row["SortName"] = title.sortName }
            if fields.contains("DateCreated") { row["DateCreated"] = title.created }
            if fields.contains("DateLastMediaAdded") { row["DateLastMediaAdded"] = title.lastAdded }
            return row
        }
        let body: [String: Any] = ["Items": rows, "TotalRecordCount": ordered.count]
        return (200, (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
    }
}

private final class LongWatchlistStub: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored: LongWatchlistServer?
    static var server: LongWatchlistServer? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let server = Self.server, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let (status, body) = server.reply(to: url)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
