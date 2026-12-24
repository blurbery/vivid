import Security
import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Servers read a bare `+` in a query as a space, so one that was typed, or
/// that is part of a rating, has to go out as `%2B`.
final class QueryPlusSignTests: XCTestCase {
    private let query = ["SearchTerm": "Romeo + Juliet", "OfficialRatings": "MA15+|R18+", "Other": "100% %2B a&b=c"]
    private let encoded = "OfficialRatings=MA15%2B%7CR18%2B&Other=100%25%20%252B%20a%26b%3Dc&SearchTerm=Romeo%20%2B%20Juliet"

    override func tearDown() {
        PlusSignStub.reset()
        super.tearDown()
    }

    // MARK: Emby and Jellyfin

    func testEmbyAndJellyfinEscapeAPlusSignOnceAndNothingElseChanges() throws {
        for url in [
            try EmbyConnection.url(serverURL: "https://media.example.test/a+b", path: "/Items", query: query),
            try JellyfinConnection.url(serverURL: "https://media.example.test/a+b", path: "/Items", query: query),
        ] {
            XCTAssertEqual(url.query(percentEncoded: true), encoded)
            XCTAssertTrue(url.path(percentEncoded: true).hasPrefix("/a+b/"), "A plus sign in the path is itself already")
            XCTAssertEqual(PlusSignStub.formValues(url), query)
        }
        XCTAssertNil(try JellyfinConnection.url(serverURL: "https://media.example.test", path: "/Items").query)
    }

    /// An address the server sent keeps its meaning: its bare `+` is a space
    /// and its `%2B` a plus sign.
    func testAnArtworkAddressFromEmbyOrJellyfinKeepsItsMeaning() async throws {
        let session = makeSession()
        let raw = "/Items/1/Images/Primary?label=a+b&tag=c%2Bd%2Fe%3D"
        _ = try await EmbyConnection(serverURL: "https://media.example.test", token: "t", userID: "u", identity: nil,
                                     sessionOverride: session).assetData("https://media.example.test/emby" + raw)
        _ = try await JellyfinConnection(serverURL: "https://media.example.test", token: "t", userID: nil, identity: nil,
                                         sessionOverride: session).assetData("https://media.example.test" + raw)
        let sent = PlusSignStub.urls()
        XCTAssertEqual(sent.count, 2)
        for url in sent { XCTAssertEqual(PlusSignStub.formValues(url), ["label": "a b", "tag": "c+d/e="]) }
    }

    func testADownloadsArtworkAddressKeepsItsMeaning() throws {
        let location = try DownloadEngine.AssetLocation("/api/v1/images/poster?label=a+b&sig=c%2Bd&note=100%25",
                                                        serverURL: "https://media.example.test")
        XCTAssertEqual(location.query, ["label": "a b", "sig": "c+d", "note": "100%"])
    }

    // MARK: Silo

    func testSiloV1EscapesAPlusSign() async throws {
        let http = await makeClient(legacy: true)
        _ = try await http.requestData(method: "GET", path: "/api/v1/catalog", query: query)
        XCTAssertEqual(PlusSignStub.urls().last?.query(percentEncoded: true), encoded)
    }

    /// v2 rebuilds the query for its filters and again for a later page's
    /// cursor, which itself comes from the server.
    func testSiloV2KeepsPlusSignsThroughItsFiltersAndPaging() async throws {
        let http = await makeClient(legacy: false)
        _ = try await http.requestData(method: "GET", path: "/api/v1/catalog", query: [
            "q": "Romeo + 100% Juliet", "offset": "60", "limit": "60",
            "groups[0][match]": "all",
            "groups[0][rules][0][field]": "content_rating",
            "groups[0][rules][0][op]": "is",
            "groups[0][rules][0][value]": "MA15+",
        ])
        let pages = PlusSignStub.urls().filter { $0.path == "/api/v2/catalog" }
        XCTAssertEqual(pages.count, 2, "The first page for its cursor, then the page asked for")
        for url in pages {
            XCTAssertFalse(try XCTUnwrap(url.query(percentEncoded: true)).contains("+"))
            let values = PlusSignStub.formValues(url)
            XCTAssertEqual(values["q"], "Romeo + 100% Juliet")
            XCTAssertTrue(try XCTUnwrap(values["groups"]).contains("MA15+"))
        }
        XCTAssertEqual(pages.last.map(PlusSignStub.formValues)?["cursor"], PlusSignStub.cursor)
    }

    func testARequestWithoutAPlusSignIsLeftAlone() throws {
        var request = URLRequest(url: try XCTUnwrap(URL(string: "https://media.example.test/a+b?sig=c%2Bd%20e&x=%7C")))
        request.setValue("1", forHTTPHeaderField: "X-Test")
        XCTAssertEqual(HTTPClient.escapingPlusSigns(in: request), request)
        request.url = URL(string: "https://media.example.test/a+b")
        XCTAssertEqual(HTTPClient.escapingPlusSigns(in: request), request)
    }

    // MARK: Fixtures

    private func makeSession() -> URLSession {
        PlusSignStub.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlusSignStub.self]
        let session = URLSession(configuration: configuration)
        addTeardownBlock { session.invalidateAndCancel() }
        return session
    }

    private func makeClient(legacy: Bool) async -> HTTPClient {
        let name = "QueryPlusSignTests." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        let tokens = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                                defaults: SharedDefaults(suite: suite, standard: suite))
        await tokens.switchActiveServer(serverId: "server-a")
        await tokens.setServerUrl("http://silo-plus.invalid")
        await tokens.setProfileId("profile-a")
        await tokens.saveTokens(accessToken: "fake", refreshToken: "dummy")
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: name)
            let items: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: name,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            ]
            SecItemDelete(items as CFDictionary)
        }
        return HTTPClient(apiDiscovery: SiloAPIDiscovery(legacyOnly: legacy), session: makeSession(), tokenStore: tokens)
    }
}

/// Records each address, and answers as a Silo server or with an empty object.
private final class PlusSignStub: URLProtocol {
    static let cursor = "window+cursor/=="
    private static let recorded = Mutex<[URL]>([])

    static func reset() { recorded.withLock { $0 = [] } }
    static func urls() -> [URL] { recorded.withLock { $0 } }

    /// The query as a server reads it: `+` is a space, then percent escapes.
    static func formValues(_ url: URL) -> [String: String] {
        var values: [String: String] = [:]
        for pair in (url.query(percentEncoded: true) ?? "").split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "" }
            values[parts[0]] = parts.count > 1 ? parts[1] : ""
        }
        return values
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        Self.recorded.withLock { $0.append(url) }
        let body = switch url.path {
        case "/api/v2/system/info": #"{"api_major":2}"#
        case "/api/v2/catalog": #"{"items":[],"total":0,"window_cursor":"\#(Self.cursor)"}"#
        default: "{}"
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
