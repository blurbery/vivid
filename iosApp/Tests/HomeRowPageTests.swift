import XCTest
@testable import Vivid

@MainActor
final class HomeRowPageTests: XCTestCase {
    private func item(_ id: String, type: String = "movie") throws -> SectionItem {
        let data = try JSONSerialization.data(withJSONObject: ["contentId": id, "type": type, "title": id])
        return try JSONDecoder().decode(SectionItem.self, from: data)
    }

    private func row(_ id: String, type: String? = nil, count: Int = 20,
                     limit: Int? = nil, total: Int? = nil) throws -> ResolvedSection {
        ResolvedSection(id: id, sectionType: type ?? id, title: "Row", featured: false,
                        itemLimit: limit, totalCount: total, isCustom: nil, customized: nil,
                        items: try (0..<count).map { try item("seed-\($0)") })
    }

    func testSmartRowsNeedASupportedDefinitionAndAFullRow() throws {
        var smart = SmartHomeRow(id: "smart:1", name: "Row", libraryId: 9, libraryName: "Films",
                                 filters: .none, mediaType: .movie)
        smart.filters.genres = ["Horror"]
        let section = try row(smart.id, type: "smart")
        let short = try row(smart.id, type: "smart", count: 19)
        for server in ["silo", "emby:1", "jellyfin:1"] {
            XCTAssertNil(HomeRowPageRequest.make(for: short, serverID: server, smartRows: [smart]))
            XCTAssertNil(HomeRowPageRequest.make(for: section, serverID: server))
            let request = try XCTUnwrap(HomeRowPageRequest.make(for: section, serverID: server, smartRows: [smart]))
            XCTAssertEqual(request.seedItems, section.items)
            let query = request.query(offset: 60, snapshot: "window")
            XCTAssertEqual(query["limit"], "60")
            XCTAssertEqual(query["offset"], "60")
            XCTAssertEqual(query["snapshot"], "window")
            XCTAssertEqual(query["library_id"], "9")
            XCTAssertEqual(query[server == "silo" ? "groups[0][rules][0][value]" : "genre"], "Horror")
        }
        smart.filters.resolutions = ["4K"]
        XCTAssertNil(HomeRowPageRequest.make(for: section, serverID: "emby:1", smartRows: [smart]))
    }

    func testLatestRowsRequireAnUnambiguousParentAndUseDateAdded() throws {
        for (server, id, library) in [
            ("emby:1", "latest-12", 12), ("emby:1", "latestmedia_50", 50),
            ("jellyfin:1", "latestmedia_abc", JellyfinAdapter.numberID("abc")),
        ] {
            XCTAssertNil(HomeRowPageRequest.make(for: try row(id, count: 19), serverID: server))
            let request = try XCTUnwrap(HomeRowPageRequest.make(for: row(id), serverID: server))
            let query = request.query(offset: 0, snapshot: nil)
            XCTAssertEqual(query["library_id"], String(library))
            XCTAssertEqual(query["sort"], "added_at")
            XCTAssertEqual(query["order"], "desc")
        }
        for id in ["latestmedia_", "latestmedia_bad/id", "collections", "latestmoviereleases"] {
            XCTAssertNil(HomeRowPageRequest.make(for: try row(id), serverID: "emby:1"))
        }
        XCTAssertNil(HomeRowPageRequest.make(for: try row("latest-12"), serverID: "jellyfin:1"))
        XCTAssertNil(HomeRowPageRequest.make(for: try row("42", type: "LatestMedia"), serverID: "emby:1"))
    }

    func testOnlySeparatePlaybackRowsCanPageOnNativeServers() throws {
        for server in ["emby:1", "jellyfin:1"] {
            for id in ["continue_watching", "next_up"] {
                XCTAssertNil(HomeRowPageRequest.make(for: try row(id, count: 10), serverID: server))
                XCTAssertNotNil(HomeRowPageRequest.make(for: try row(id, count: 10, total: 11), serverID: server))
                XCTAssertNotNil(HomeRowPageRequest.make(for: try row(id), serverID: server))
                XCTAssertNil(HomeRowPageRequest.make(for: try row(id), serverID: server, combined: true))
            }
        }
        let modern = try row("server-row", type: "continue_watching")
        XCTAssertNotNil(HomeRowPageRequest.make(for: modern, serverID: "emby:1"))
        XCTAssertNil(HomeRowPageRequest.make(for: modern, serverID: "jellyfin:1"))
    }

    func testSiloSectionsUseTheProfilesCatalogueWindow() throws {
        for type in ["recently_added", "continue_watching", "next_up", "custom_filter"] {
            let short = try row("abc", type: type, count: 3, limit: 4)
            XCTAssertNil(HomeRowPageRequest.make(for: short, serverID: "silo"))
            let full = try row("abc", type: type, count: 4, limit: 4)
            let request = try XCTUnwrap(HomeRowPageRequest.make(for: full, serverID: "silo"))
            let query = request.query(offset: 60, snapshot: "window")
            var url = URLComponents(string: "https://media.example.test/api/v1/catalog")!
            url.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            let mapped = try SiloAPICompatibility.request(URLRequest(url: XCTUnwrap(url.url)))
            let v2 = try XCTUnwrap(URLComponents(url: XCTUnwrap(mapped.url), resolvingAgainstBaseURL: false))
            XCTAssertEqual(v2.path, "/api/v2/catalog")
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: (v2.queryItems ?? []).map { ($0.name, $0.value ?? "") }),
                           ["source": "section", "scope": "home", "section_id": "abc",
                            "seek": "60", "limit": "60", "cursor": "window"])
        }
        XCTAssertNil(HomeRowPageRequest.make(for: try row("collection_posters", limit: 20), serverID: "silo"))
    }

    func testPagingDropsRepeatsAndUsesRawOffsetsAcrossFilteredPages() async throws {
        let request = try XCTUnwrap(HomeRowPageRequest.make(for: row("next_up", limit: 20), serverID: "silo"))
        var starts = [Int]()
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { start, cursor in
            starts.append(start)
            XCTAssertEqual(cursor, start == 0 ? nil : "first")
            switch start {
            case 0: return try .init(items: [self.item("a"), self.item("a"), self.item("b", type: "book")],
                                     hasMore: true, snapshot: "first")
            case 3: return try .init(items: [self.item("a")], hasMore: true, snapshot: "second")
            default: return try .init(items: [self.item("a"), self.item("c")], hasMore: false, snapshot: nil)
            }
        }
        XCTAssertEqual(model.items, request.seedItems)
        await model.loadMore()
        await model.load()
        XCTAssertEqual(model.items.map(\.id), ["a"])
        await model.loadMore()
        await model.loadMore()
        XCTAssertEqual(model.items.map(\.id), ["a", "c"])
        XCTAssertFalse(model.hasMore)
        await model.refresh()
        XCTAssertEqual(starts, [0, 3, 4, 0])
        XCTAssertEqual(model.items.map(\.id), ["a"])
        XCTAssertTrue(model.hasMore)
    }

    func testOverlappingCallsAndAStaleServerCannotReplaceSeed() async throws {
        let request = try XCTUnwrap(HomeRowPageRequest.make(for: row("next_up", limit: 20), serverID: "silo"))
        var server = "silo"
        var calls = 0
        weak var loading: HomeRowPageModel?
        let model = HomeRowPageModel(request: request, isCurrent: { server == request.serverID }) { _, _ in
            calls += 1
            if calls == 1 {
                let page = try XCTUnwrap(loading)
                XCTAssertTrue(page.isLoading)
                await page.refresh()
                await page.load()
                await page.loadMore()
                server = "other"
            }
            return try .init(items: [self.item("late")], hasMore: false, snapshot: nil)
        }
        loading = model
        await model.load()
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.items, request.seedItems)
        XCTAssertNil(model.error)
    }

    func testFailureKeepsVisibleCardsAndOnlyReportsAnEmptyPage() async throws {
        for count in [0, 1] {
            let request = HomeRowPageRequest(sectionId: "a", sectionType: "next_up", title: "A",
                                             seedItems: try row("a", count: count).items)
            let model = HomeRowPageModel(request: request, isCurrent: { true }) { _, _ in
                throw URLError(.timedOut)
            }
            await model.load()
            XCTAssertFalse(model.hasMore)
            XCTAssertEqual(model.items, request.seedItems)
            XCTAssertEqual(model.error != nil, count == 0)
        }
    }

    func testTheFirstPageKeepsTheRowsOwnCardsButARefreshDoesNot() async throws {
        let seed = try row("a", count: 2).items
        let request = HomeRowPageRequest(sectionId: "a", sectionType: "trending", title: "A", seedItems: seed)
        let reloaded = try JSONDecoder().decode(SectionItem.self, from: JSONSerialization.data(
            withJSONObject: ["contentId": "seed-0", "type": "movie", "title": "seed-0", "posterUrl": "https://new/0"]
        ))
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { _, _ in
            try .init(items: [reloaded, self.item("new")], hasMore: false, snapshot: nil)
        }
        await model.load()
        XCTAssertEqual(model.items.map(\.contentId), ["seed-0", "new"])
        XCTAssertEqual(model.items.first, seed.first)
        await model.refresh()
        XCTAssertEqual(model.items.first?.posterUrl, "https://new/0")
    }

    func testAnEmptyFirstPageKeepsTheRowsCards() async throws {
        let request = HomeRowPageRequest(sectionId: "a", sectionType: "trending", title: "A",
                                         seedItems: try row("a", count: 3).items)
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { _, _ in
            .init(items: [], hasMore: false, snapshot: nil)
        }
        await model.load()
        XCTAssertEqual(model.items, request.seedItems)
        XCTAssertFalse(model.hasMore)
        XCTAssertNil(model.error)
    }

    func testCancellationDiscardsAResponseAndAllowsRetry() async throws {
        let request = try XCTUnwrap(HomeRowPageRequest.make(for: row("next_up"), serverID: "emby:1"))
        var calls = 0
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { _, _ in
            calls += 1
            if calls == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            return try .init(items: [self.item("ok")], hasMore: false, snapshot: nil)
        }
        await Task { await model.load() }.value
        XCTAssertEqual(model.items, request.seedItems)
        XCTAssertNil(model.error)
        await model.load()
        XCTAssertEqual(model.items.map(\.id), ["ok"])
    }
}

final class HomeRowPageAdapterTests: XCTestCase {
    func testPlaybackPagesKeepHomesOptionsAndPassThroughTheOffset() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HomePageStub.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        for (host, id, expected) in [
            ("legacy", "continue_watching", "resume"),
            ("separate", "continue_watching", "resume"),
            ("legacy", "next_up", "next"),
            ("modern", "server-row", "section"),
            ("jellyfin", "continue_watching", "resume"),
            ("jellyfin", "next_up", "next"),
        ] {
            let server = "https://\(host).example.test"
            let adapter: any MediaServerClient
            if host == "jellyfin" {
                adapter = JellyfinAdapter(connection: JellyfinConnection(
                    serverURL: server, token: nil, userID: "viewer", identity: nil, sessionOverride: session
                ))
            } else {
                adapter = EmbyAdapter(connection: EmbyConnection(
                    serverURL: server, token: nil, userID: "viewer", identity: nil, sessionOverride: session
                ))
            }
            let query = ["source": "section", "scope": "home", "section_id": id, "limit": "60", "offset": "60"]
            let result = try await adapter.route(method: "GET", path: "/api/v1/catalog", query: query, body: nil)
            let page = try JSONDecoder().decode(SmartHomeQuery.Page.self, from: JSONSerialization.data(withJSONObject: result))
            XCTAssertEqual(page.items?.map(\.contentId), [expected])
            XCTAssertEqual(page.hasMore, true)
        }
    }
}

private final class HomePageStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let host = url.host?.split(separator: ".").first
        let body: String
        switch url.path {
        case "/emby/System/Info/Public":
            body = host == "modern" ? #"{"Version":"4.10.0.4"}"# : #"{"Version":"4.9.0.23"}"#
        case "/emby/usersettings/viewer":
            body = host == "separate" ? #"{"homesection3":"nextup"}"# : "{}"
        default:
            let pairs = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(uniqueKeysWithValues: pairs.map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(query["StartIndex"], "60")
            XCTAssertEqual(query["Limit"], "60")
            XCTAssertEqual(query["UserId"], "viewer")
            XCTAssertEqual(query["EnableUserData"], "true")
            XCTAssertEqual(query["Fields"], host == "jellyfin" ? JellyfinAdapter.homeFields : EmbyAdapter.homeFields)
            let id: String
            switch url.path {
            case "/emby/Users/viewer/Items/Resume":
                XCTAssertEqual(query["IncludeNextUp"], host == "separate" ? "false" : "true")
                XCTAssertEqual(query["MediaTypes"], "Video")
                id = "resume"
            case "/emby/Shows/NextUp":
                XCTAssertEqual(query["LegacyNextUp"], "true")
                id = "next"
            case "/emby/Users/viewer/Sections/server-row/Items":
                id = "section"
            case "/UserItems/Resume":
                XCTAssertEqual(query["MediaTypes"], "Video")
                XCTAssertNil(query["EnableResumable"])
                id = "resume"
            case "/Shows/NextUp":
                XCTAssertEqual(query["MediaTypes"], "Video")
                XCTAssertEqual(query["EnableResumable"], "false")
                id = "next"
            default:
                XCTFail("Unexpected path \(url.path)")
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            body = #"{"Items":[{"Id":"\#(id)","Name":"Film","Type":"Movie"}],"TotalRecordCount":65}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
