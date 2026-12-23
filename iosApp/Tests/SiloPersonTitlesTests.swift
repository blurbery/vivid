import Security
import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A person's titles past the first page, from the page's model through the
/// request mapping to a stand-in server that refuses unknown query names as
/// Silo v2 does.
@MainActor
final class SiloPersonTitlesTests: XCTestCase {
    func testSiloV2LoadsTheSixtyFirstTitle() async throws {
        let model = try await makeModel(titles: 61, legacy: false)
        await model.loadMore()
        XCTAssertEqual(model.items.count, 60)
        XCTAssertTrue(model.hasMore)

        await model.loadMore()
        await model.loadMore()

        XCTAssertNil(model.error)
        XCTAssertEqual(model.items.map(\.contentId), PersonTitlesStub.contentIDs(61))
        XCTAssertFalse(model.hasMore)
        XCTAssertEqual(model.total, 61)
        XCTAssertEqual(PersonTitlesStub.catalogueQueries(), [
            Self.modernPage(seek: nil),
            Self.modernPage(seek: "60"),
        ])
    }

    func testSiloV2SendsTheWindowsCursorWithEveryLaterPage() async throws {
        let model = try await makeModel(titles: 121, legacy: false)
        for _ in 1...4 { await model.loadMore() }

        XCTAssertNil(model.error)
        XCTAssertEqual(model.items.map(\.contentId), PersonTitlesStub.contentIDs(121))
        XCTAssertFalse(model.hasMore)
        XCTAssertEqual(PersonTitlesStub.catalogueQueries(), [
            Self.modernPage(seek: nil),
            Self.modernPage(seek: "60"),
            Self.modernPage(seek: "120"),
        ])
    }

    /// Each type is a different list, so its pages carry its own cursor.
    func testSiloV2StartsANewWindowForAnotherFilter() async throws {
        let model = try await makeModel(titles: 61, legacy: false)
        await model.loadMore()
        await model.applyFilter(.movies)
        await model.loadMore()

        XCTAssertNil(model.error)
        XCTAssertEqual(model.items.count, 61)
        XCTAssertEqual(PersonTitlesStub.catalogueQueries(), [
            Self.modernPage(seek: nil),
            Self.modernPage(seek: nil, type: "movie"),
            Self.modernPage(seek: "60", type: "movie"),
        ])
    }

    func testSiloV1PagesByOffsetAndSnapshot() async throws {
        let model = try await makeModel(titles: 121, legacy: true)
        for _ in 1...4 { await model.loadMore() }

        XCTAssertNil(model.error)
        XCTAssertEqual(model.items.map(\.contentId), PersonTitlesStub.contentIDs(121))
        XCTAssertFalse(model.hasMore)
        XCTAssertEqual(PersonTitlesStub.catalogueQueries(), [
            Self.legacyPage(offset: "0", snapshot: nil),
            Self.legacyPage(offset: "60", snapshot: PersonTitlesStub.legacySnapshot),
            Self.legacyPage(offset: "120", snapshot: PersonTitlesStub.legacySnapshot),
        ])
    }

    /// Emby and Jellyfin page by offset alone. They never return a snapshot,
    /// and one in the query changes nothing.
    func testEmbyAndJellyfinPageByOffsetOnly() async throws {
        var page = Self.legacyPage(offset: "60", snapshot: nil)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        let emby = EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://media.example.test", token: nil, userID: "person-titles", identity: nil, sessionOverride: session
        ))
        func embyItems(_ input: [String: String]) async throws -> [String: String]? {
            guard case .items(let query) = try await emby.catalogPlan(input) else { return nil }
            return query
        }
        let embyPage = try await embyItems(page)
        XCTAssertEqual(embyPage?["StartIndex"], "60")
        XCTAssertEqual(embyPage?["Limit"], "60")
        XCTAssertEqual(embyPage?["PersonIds"], "7")
        page["snapshot"] = "unused"
        let embyPageWithSnapshot = try await embyItems(page)
        XCTAssertEqual(embyPageWithSnapshot, embyPage)

        let jellyfin = JellyfinAdapter(connection: JellyfinConnection(
            serverURL: "https://media.example.test", token: "test-token", userID: "person-titles", identity: nil,
            sessionOverride: session
        ))
        // Jellyfin looks the person up in the device's saved IDs, which
        // paging doesn't touch.
        page["person_id"] = nil
        let jellyfinPageWithSnapshot = try await jellyfin.catalogQuery(page)
        page["snapshot"] = nil
        let jellyfinPage = try await jellyfin.catalogQuery(page)
        XCTAssertEqual(jellyfinPage?["StartIndex"], "60")
        XCTAssertEqual(jellyfinPage?["Limit"], "60")
        XCTAssertEqual(jellyfinPageWithSnapshot, jellyfinPage)
    }

    // MARK: Helpers

    private static func modernPage(seek: String?, type: String? = nil) -> [String: String] {
        var query = ["source": "person", "person_id": "7", "limit": "60", "sort": "-year"]
        if let type { query["type"] = type }
        if let seek {
            query["seek"] = seek
            query["cursor"] = PersonTitlesStub.cursor(type: type)
        }
        return query
    }

    private static func legacyPage(offset: String, snapshot: String?) -> [String: String] {
        var query = ["source": "person", "person_id": "7", "limit": "60", "sort": "year", "order": "desc", "offset": offset]
        if let snapshot { query["snapshot"] = snapshot }
        return query
    }

    private func makeModel(titles: Int, legacy: Bool) async throws -> PersonPageModel {
        PersonTitlesStub.reset(titles: titles)
        let api = VividAPI(http: await makeClient(legacy: legacy))
        return PersonPageModel(
            personId: 7,
            fetchPerson: { _ in throw URLError(.unsupportedURL) },
            fetchCatalog: { id, type, offset, limit, snapshot in
                try await api.personCatalogItems(personId: id, type: type, offset: offset, limit: limit, snapshot: snapshot)
            }
        )
    }

    private func makeClient(legacy: Bool) async -> HTTPClient {
        let name = "SiloPersonTitlesTests." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        let tokens = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                                defaults: SharedDefaults(suite: suite, standard: suite))
        await tokens.switchActiveServer(serverId: "server-a")
        await tokens.setServerUrl("http://silo-person.invalid")
        await tokens.setProfileId("profile-a")
        await tokens.saveTokens(accessToken: "fake", refreshToken: "dummy")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PersonTitlesStub.self]
        let session = URLSession(configuration: configuration)
        addTeardownBlock {
            session.invalidateAndCancel()
            UserDefaults().removePersistentDomain(forName: name)
            let items: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: name,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            ]
            SecItemDelete(items as CFDictionary)
        }
        return HTTPClient(apiDiscovery: SiloAPIDiscovery(legacyOnly: legacy), session: session, tokenStore: tokens)
    }
}

/// A Silo server with one person's titles, on both of its APIs.
private final class PersonTitlesStub: URLProtocol {
    static let legacySnapshot = "2026-12-24T00:00:00Z"

    private struct State {
        var titles = 0
        var queries: [[String: String]] = []
    }

    private static let state = Mutex(State())

    /// The names `listCatalogItems` takes that Vivid could send for a person.
    private static let modernNames: Set<String> = [
        "source", "person_id", "type", "sort", "skip_total", "limit", "cursor", "seek", "image_size",
    ]

    static func reset(titles: Int) {
        state.withLock { $0 = State(titles: titles) }
    }

    static func catalogueQueries() -> [[String: String]] {
        state.withLock { $0.queries }
    }

    static func contentIDs(_ count: Int) -> [String] {
        (0..<count).map { "movie:\($0)" }
    }

    static func cursor(type: String?) -> String { "window-" + (type ?? "all") }

    private static func reply(to request: URLRequest) -> (Int, [String: Any]) {
        guard let url = request.url else { return (400, [:]) }
        if url.path == "/api/v2/system/info" { return (200, ["api_major": 2]) }
        let modern = url.path == "/api/v2/catalog"
        guard modern || url.path == "/api/v1/catalog" else { return (404, [:]) }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }) { _, last in last }
        let titles = state.withLock { state in
            // Sent once the simulator's own signed-in server offers sizes.
            state.queries.append(query.filter { $0.key != "image_size" })
            return state.titles
        }
        if modern {
            guard modernNames.isSuperset(of: query.keys) else { return (422, ["code": "validation_failed"]) }
            if query["seek"] != nil || query["cursor"] != nil {
                guard query["cursor"] == cursor(type: query["type"]) else { return (400, ["code": "invalid_cursor"]) }
            }
        }
        let start = Int(query[modern ? "seek" : "offset"] ?? "0") ?? 0
        let end = min(start + (Int(query["limit"] ?? "") ?? 0), titles)
        let ids = start < end ? Array(contentIDs(titles)[start..<end]) : []
        var body: [String: Any] = [
            "items": ids.map { ["content_id": $0, "type": "movie", "title": $0] },
            "total": titles,
            "total_exact": true,
        ]
        if modern {
            body["window_cursor"] = cursor(type: query["type"])
            body["page"] = ["has_more": end < titles]
        } else {
            body["snapshot"] = legacySnapshot
            body["has_more"] = end < titles
        }
        return (200, body)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.reply(to: request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
