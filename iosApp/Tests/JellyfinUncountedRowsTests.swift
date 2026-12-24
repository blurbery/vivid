import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Jellyfin 10.11 finds each started series' next episode one at a time and
/// stops at the limit, unless the total is wanted, when it looks up every one.
/// The stub server counts those lookups.
final class JellyfinUncountedRowsTests: XCTestCase {
    private var session: URLSession?

    override func tearDown() {
        session?.invalidateAndCancel()
        session = nil
        CountingJellyfinStub.reset()
        super.tearDown()
    }

    func testHomeDoesNotHaveEverySeriesLookedUp() async throws {
        let home = try await makeAdapter().home(shown: HomeRowRecovery.ShownRows.none)

        let sections = try XCTUnwrap(home["sections"] as? [[String: Any]])
        XCTAssertEqual(sections.compactMap { $0["id"] as? String }, ["continue_watching", "next_up"])
        for section in sections {
            XCTAssertEqual(ids(section), Array(CountingJellyfinStub.ids.prefix(20)))
            XCTAssertEqual(section["totalCount"] as? Int, 20)
        }
        XCTAssertEqual(CountingJellyfinStub.lookups(), ["/Shows/NextUp": 20, "/UserItems/Resume": 20])
    }

    /// See All pages on `hasMore`, which comes from the total.
    func testSeeAllStillReachesTheLastTitle() async throws {
        let adapter = makeAdapter()
        for row in ["next_up", "continue_watching"] {
            let first = try await adapter.homePage(id: row, offset: "0", limit: "60")
            let last = try await adapter.homePage(id: row, offset: "60", limit: "60")
            XCTAssertEqual(ids(first) + ids(last), CountingJellyfinStub.ids)
            XCTAssertEqual(first["hasMore"] as? Bool, true)
            XCTAssertEqual(last["hasMore"] as? Bool, false)
            XCTAssertEqual(first["total"] as? Int, CountingJellyfinStub.ids.count)
        }
    }

    private func ids(_ page: [String: Any]) -> [String] {
        (page["items"] as? [[String: Any]] ?? []).compactMap { $0["contentId"] as? String }
    }

    private func makeAdapter() -> JellyfinAdapter {
        CountingJellyfinStub.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CountingJellyfinStub.self]
        let session = URLSession(configuration: configuration)
        self.session = session
        return JellyfinAdapter(connection: JellyfinConnection(
            serverURL: "https://uncounted.example.test", token: "test-token", userID: "viewer", identity: nil,
            sessionOverride: session
        ))
    }
}

/// 65 started series, answered as Jellyfin 10.11's `TVSeriesManager` does: an
/// uncounted reply's total is 0.
private final class CountingJellyfinStub: URLProtocol {
    static let ids = (0..<65).map { "title-\($0)" }
    private static let counts = Mutex<[String: Int]>([:])

    static func reset() { counts.withLock { $0 = [:] } }
    static func lookups() -> [String: Int] { counts.withLock { $0 } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let body: [String: Any]
        switch url.path {
        case "/UserViews":
            body = ["Items": [[String: Any]]()]
        case "/Users/viewer":
            body = ["Configuration": ["LatestItemsExcludes": [String]()]]
        case "/Shows/NextUp", "/UserItems/Resume":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(items.map { ($0.name, $0.value ?? "") }) { _, last in last }
            let counted = query["EnableTotalRecordCount"] != "false"
            let start = Int(query["StartIndex"] ?? "") ?? 0
            let page = Self.ids.dropFirst(start).prefix(Int(query["Limit"] ?? "") ?? Self.ids.count)
            Self.counts.withLock { $0[url.path, default: 0] += counted ? Self.ids.count : start + page.count }
            body = ["Items": page.map { ["Id": $0, "Name": $0, "Type": "Movie"] },
                    "TotalRecordCount": counted ? Self.ids.count : 0]
        default:
            XCTFail("Unexpected path \(url.path)")
            body = [:]
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
