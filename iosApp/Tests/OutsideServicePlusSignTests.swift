import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A plus sign sent outside the media servers' own requests: to
/// OpenSubtitles, MDBList and Simkl, and in the address an AirPlay receiver
/// fetches. `QueryPlusSignTests` covers the media servers. Trakt's queries
/// are page numbers and TMDb's are IDs, dates and codes, so neither can hold
/// one.
final class OutsideServicePlusSignTests: XCTestCase {
    override func tearDown() {
        OutsidePlusSignStub.reset()
        super.tearDown()
    }

    // MARK: Queries

    func testAnOpenSubtitlesSearchEscapesAPlusSignAndLeavesTheKeyAlone() async throws {
        let query = OpenSubtitleQuery(title: "Romeo + Juliet 100% %2B", type: "movie", season: nil, episode: nil)
        _ = try await OpenSubtitlesClient(configuration: configuration()).search(query, language: "en", key: "k+/=")
        let sent = try XCTUnwrap(OutsidePlusSignStub.requests().first)
        XCTAssertEqual(try XCTUnwrap(sent.url).query(percentEncoded: true),
                       "languages=en&query=romeo%20%2B%20juliet%20100%25%20%252b&type=movie")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Api-Key"), "k+/=", "a header isn't a query")
    }

    /// The cursor is MDBList's own, and has to go back as it came.
    func testMDBListsCursorAndKeyKeepTheirPlusSigns() async throws {
        _ = try await MDBListClient(configuration: configuration()).history(key: "k+1")
        let sent = try OutsidePlusSignStub.requests().map { try formValues(XCTUnwrap($0.url)) }
        XCTAssertEqual(sent.map { $0["cursor"] }, [nil, OutsidePlusSignStub.cursor, nil])
        XCTAssertEqual(sent.map { $0["mediatype"] }, ["movie", "movie", "episode"])
        XCTAssertEqual(sent.map { $0["apikey"] }, ["k+1", "k+1", "k+1"])
    }

    /// The date is Simkl's own timestamp, sent back as it came.
    func testSimklsDateKeepsAPlusSignInItsOffset() async throws {
        let date = "2026-12-24T10:00:00+11:00"
        _ = try await SimklClient(configuration: configuration(), clientID: "test-client")
            .library("movies", dateFrom: date, token: "token")
        let url = try XCTUnwrap(OutsidePlusSignStub.requests().first?.url)
        XCTAssertEqual(formValues(url)["date_from"], date)
        XCTAssertEqual(formValues(url)["client_id"], "test-client")
    }

    // MARK: AirPlay

    /// The server's own address reaches the receiver byte for byte, less its
    /// credential, and Vivid's token is escaped once.
    func testAReceiverAddressKeepsTheServersEncoding() throws {
        let kept = "Tag=a%2Bb&Name=a+b&Sig=c%2Fd%3D&Codecs=h264%2Caac&Flag"
        let path = "https://media.example.test/base/videos/a%2Bb+c/master.m3u8"
        let stream = try XCTUnwrap(URL(string: path + "?" + kept + "&ApiKey=old&api%5Fkey=old"))
        let token = "t+1/=%2B"
        let encoded = "t%2B1/%3D%252B"
        for (name, url) in try [("ApiKey", JellyfinPlayback.receiverURL(stream, token: token)),
                                ("api_key", EmbyPlayback.receiverURL(stream, token: token))] {
            XCTAssertEqual(url.absoluteString, path + "?" + kept + "&\(name)=\(encoded)")
            XCTAssertEqual(formValues(url)[name], token)
        }
        let again = try JellyfinPlayback.receiverURL(JellyfinPlayback.receiverURL(stream, token: token), token: token)
        XCTAssertEqual(again.absoluteString, path + "?" + kept + "&ApiKey=" + encoded, "nothing is encoded twice")
    }

    // MARK: Fixtures

    private func configuration() -> URLSessionConfiguration {
        OutsidePlusSignStub.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OutsidePlusSignStub.self]
        return configuration
    }

    /// The query as a server reads it: `+` is a space, then percent escapes.
    private func formValues(_ url: URL) -> [String: String] {
        var values: [String: String] = [:]
        for pair in (url.query(percentEncoded: true) ?? "").split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "" }
            values[parts[0]] = parts.count > 1 ? parts[1] : ""
        }
        return values
    }
}

/// Records each request and answers with an empty list. MDBList's first
/// page of movies names a second.
private final class OutsidePlusSignStub: URLProtocol {
    static let cursor = "page+2/=="
    private static let recorded = Mutex<[URLRequest]>([])

    static func reset() { recorded.withLock { $0 = [] } }
    static func requests() -> [URLRequest] { recorded.withLock { $0 } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        Self.recorded.withLock { $0.append(request) }
        let query = url.query(percentEncoded: true) ?? ""
        let body = switch url.host() {
        case "api.opensubtitles.com": #"{"data":[]}"#
        case "api.mdblist.com" where query.contains("mediatype=movie") && !query.contains("cursor="):
            #"{"movies":[],"episodes":[],"pagination":{"next_cursor":"\#(Self.cursor)"}}"#
        case "api.mdblist.com": #"{"movies":[],"episodes":[]}"#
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
