import Synchronization
import XCTest
@testable import Vivid

final class SiloV2TransportTests: XCTestCase {
    func testHomeArtworkResolvesSignedRelativeURLBeforeDecoding() async throws {
        let http = await makeClient()
        SiloV2TransportStub.configure { request in
            switch request.url!.path {
            case "/api/v2/system/info":
                return (200, [:], #"{"api_major":2}"#)
            case "/api/v2/home/sections":
                return (200, [:], #"{"sections":[{"id":"recent","section_type":"recent","title":"Recent","items":[{"content_id":"movie:one","type":"movie","title":"One","poster_url":"/api/v2/artwork/poster?exp=123&sig=a%2Fb"}]}]}"#)
            default:
                throw URLError(.badURL)
            }
        }

        let sections: SectionsResponse = try await http.get("/api/v1/home/sections")
        XCTAssertEqual(sections.sections.first?.items.first?.posterUrl,
                       "http://silo-v2-test.invalid/api/v2/artwork/poster?exp=123&sig=a%2Fb")
        XCTAssertEqual(SiloV2TransportStub.requests().map { $0.url!.path },
                       ["/api/v2/system/info", "/api/v2/home/sections"])
    }

    func testProfileListLeavesOutTheActiveProfile() async throws {
        let http = await makeClient()
        SiloV2TransportStub.configure { request in
            switch request.url!.path {
            case "/api/v2/system/info": return (200, [:], #"{"api_major":2}"#)
            case "/api/v2/profiles": return (200, [:], #"{"items":[]}"#)
            case "/api/v2/home/sections": return (200, [:], #"{"sections":[]}"#)
            default: throw URLError(.badURL)
            }
        }

        _ = try await VividAPI(http: http).listProfiles()
        let _: SectionsResponse = try await http.get("/api/v1/home/sections")

        let requests = SiloV2TransportStub.requests()
        let profiles = try XCTUnwrap(requests.first { $0.url!.path == "/api/v2/profiles" })
        XCTAssertNotNil(profiles.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(profiles.value(forHTTPHeaderField: "X-Profile-Id"))
        let home = try XCTUnwrap(requests.first { $0.url!.path == "/api/v2/home/sections" })
        XCTAssertEqual(home.value(forHTTPHeaderField: "X-Profile-Id"), "profile-a")
    }

    func testDiscoveredDownloadsFollowCursorAndMergePages() async throws {
        let http = await makeClient()
        SiloV2TransportStub.configure { request in
            switch request.url!.path {
            case "/api/v2/system/info": return (200, [:], #"{"api_major":2}"#)
            case "/api/v2/downloads":
                let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "cursor" }?.value
                if cursor == nil {
                    return (200, [:], #"{"items":[{"id":"download-a"}],"page":{"has_more":true,"next_cursor":"page-2"}}"#)
                }
                XCTAssertEqual(cursor, "page-2")
                return (200, [:], #"{"items":[{"id":"download-b"}],"page":{"has_more":false}}"#)
            default: throw URLError(.badURL)
            }
        }
        let response = try await http.requestData(method: "GET", path: "/api/v1/downloads")
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: response.data) as? [String: Any])
        let rows = try XCTUnwrap(document["downloads"] as? [[String: Any]])
        XCTAssertEqual(rows.compactMap { $0["id"] as? String }, ["download-a", "download-b"])
        let requests = SiloV2TransportStub.requests()
        XCTAssertEqual(requests.map { $0.url!.path }, ["/api/v2/system/info", "/api/v2/downloads", "/api/v2/downloads"])
        XCTAssertNil(requests.first?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "X-Profile-Id"), "profile-a")
    }

    func testSubscriptionPatchUsesValidatorFromPrecedingGet() async throws {
        let http = await makeClient()
        SiloV2TransportStub.configure { request in
            if request.url!.path == "/api/v2/system/info" { return (200, [:], #"{"api_major":2}"#) }
            XCTAssertEqual(request.url!.path, "/api/v2/downloads/subscriptions/sub-a")
            if request.httpMethod == "GET" {
                return (200, ["ETag": "\"revision-7\""], #"{"id":"sub-a","active":true}"#)
            }
            XCTAssertEqual(request.httpMethod, "PATCH")
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"revision-7\"")
            return (200, [:], #"{"id":"sub-a","active":false}"#)
        }
        _ = try await http.requestData(method: "PATCH", path: "/api/v1/downloads/subscriptions/sub-a", body: Data(#"{"active":false}"#.utf8))
        XCTAssertEqual(SiloV2TransportStub.requests().map(\.httpMethod), ["GET", "GET", "PATCH"])
    }

    func testDiscoveryTransportFailureKeepsHTTPNetworkErrorContract() async throws {
        let http = await makeClient()
        SiloV2TransportStub.configure { _ in throw URLError(.notConnectedToInternet) }
        do {
            _ = try await http.requestData(method: "GET", path: "/api/v1/downloads")
            XCTFail("Expected a transport failure")
        } catch HTTPError.network(let underlying) {
            XCTAssertEqual((underlying as? URLError)?.code, .notConnectedToInternet)
        }
        XCTAssertEqual(SiloV2TransportStub.requests().count, 1)
    }

    /// A proxy answering for a server that is down is the server's failure,
    /// as it is once discovery has an answer. Nothing goes out as v1.
    func testDiscoveryMeetingADownServerIsAnHTTPFailure() async throws {
        for status in [408, 429, 500, 502, 503, 504, 522, 530] {
            let http = await makeClient()
            SiloV2TransportStub.configure { _ in (status, [:], "<html></html>") }
            do {
                _ = try await http.requestData(method: "GET", path: "/api/v1/downloads")
                XCTFail("Expected HTTP \(status)")
            } catch {
                XCTAssertEqual((error as? HTTPError)?.statusCode, status)
                XCTAssertEqual(ErrorState(error).statusCode, status)
            }
            XCTAssertEqual(SiloV2TransportStub.requests().map { $0.url?.path }, ["/api/v2/system/info"])
        }
    }

    func testOtherDiscoveryStatusesRemainCompatibilityFailures() async throws {
        for status in [401, 403, 501] {
            let http = await makeClient()
            SiloV2TransportStub.configure { _ in (status, [:], "{}") }
            do {
                _ = try await http.requestData(method: "GET", path: "/api/v1/downloads")
                XCTFail("Expected a compatibility failure")
            } catch SiloAPICompatibility.Failure.unsupportedStatus(let code) {
                XCTAssertEqual(code, status)
            }
            XCTAssertEqual(SiloV2TransportStub.requests().count, 1)
        }
    }

    /// A sign-in moves on to the server's next address, and a sign-out that
    /// never reached the server is known not to have.
    func testSignInAndSignOutKnowADownServerFromDiscovery() async throws {
        let http = await makeClient()
        SiloV2TransportStub.configure { _ in (502, [:], "") }
        do {
            _ = try await http.loginSavedAccount(
                serverURL: "http://silo-v2-test.invalid", username: "viewer", password: "test")
            XCTFail("Expected HTTP 502")
        } catch {
            XCTAssertEqual(LoginPreparationFailure.classify(error, enteredPIN: false), .unreachable)
        }
        let delivered = await http.logoutSession(serverURL: "http://silo-v2-test.invalid", accessToken: "fake")
        XCTAssertFalse(delivered)
    }

    /// The Where to Watch panel forgets its sign-in once this says it ended.
    func testASignOutCountsOnlyOnceTheServerHasTakenIt() async {
        let http = await makeClient()
        func delivered(_ reply: @escaping @Sendable () throws -> Int) async -> Bool {
            SiloV2TransportStub.configure { request in
                if request.url?.path.hasSuffix("system/info") == true { return (404, [:], "{}") }
                return (try reply(), [:], "{}")
            }
            return await http.logoutSession(serverURL: "http://silo-v2-test.invalid", accessToken: "fake")
        }
        for status in [429, 500, 503] {
            let ended = await delivered { status }
            XCTAssertFalse(ended, "\(status)")
        }
        // Refused before it goes out: a server not asked about its API yet.
        for status in [429, 500, 403] {
            let http = await makeClient()
            SiloV2TransportStub.configure { _ in (status, [:], "{}") }
            let ended = await http.logoutSession(serverURL: "http://silo-v2-test.invalid", accessToken: "fake")
            XCTAssertFalse(ended, "\(status) from the check")
            XCTAssertEqual(SiloV2TransportStub.requests().compactMap { $0.url?.path }, ["/api/v2/system/info"])
        }
        let offline = await delivered { throw URLError(.notConnectedToInternet) }
        XCTAssertFalse(offline)
        for status in [200, 401] {
            let ended = await delivered { status }
            XCTAssertTrue(ended, "\(status)")
        }
    }

    private func makeClient() async -> HTTPClient {
        let name = "SiloV2TransportTests." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        let tokens = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                                defaults: SharedDefaults(suite: suite, standard: suite))
        await tokens.switchActiveServer(serverId: "server-a")
        await tokens.setServerUrl("http://silo-v2-test.invalid")
        await tokens.setProfileId("profile-a")
        await tokens.saveTokens(accessToken: "fake", refreshToken: "dummy")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SiloV2TransportStub.self]
        let session = URLSession(configuration: config)
        addTeardownBlock {
            session.invalidateAndCancel()
            UserDefaults().removePersistentDomain(forName: name)
        }
        return HTTPClient(apiDiscovery: SiloAPIDiscovery(), session: session, tokenStore: tokens)
    }
}

private final class SiloV2TransportStub: URLProtocol {
    typealias Reply = (Int, [String: String], String)
    private struct State {
        var handler: (@Sendable (URLRequest) throws -> Reply)?
        var recorded: [URLRequest] = []
    }

    private static let state = Mutex(State())

    static func configure(_ body: @escaping @Sendable (URLRequest) throws -> Reply) {
        state.withLock {
            $0.handler = body
            $0.recorded = []
        }
    }
    static func requests() -> [URLRequest] {
        state.withLock { $0.recorded }
    }
    private static func response(for request: URLRequest) throws -> Reply {
        let body = state.withLock { state -> (@Sendable (URLRequest) throws -> Reply)? in
            state.recorded.append(request)
            return state.handler
        }
        guard let body else { throw URLError(.badServerResponse) }
        return try body(request)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, headers, body) = try Self.response(for: request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: headers.merging(["Content-Type": "application/json"]) { existing, _ in existing })!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
