import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Choosing seasons on a Seerr series' request page, through the real client
/// and page model: what each request asks for, and that no season is asked
/// for twice.
@MainActor
final class TVRequestSeasonChoiceTests: XCTestCase {
    private func makeClient() throws -> TVSeerrClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SeasonChoiceStub.self]
        return try TVSeerrClient(
            configuration: TVSeerrConfiguration(
                url: "https://seerr-test.invalid", username: "person@example.invalid", password: "fake-test-only"),
            sessionConfiguration: config)
    }

    private func makeModel() throws -> RequestDetailModel {
        let client = try makeClient()
        return RequestDetailModel(mediaType: .series, tmdbId: 7, source: .init(
            identity: { "test" },
            detail: { try await client.detail(type: $0, id: $1) },
            create: { try await client.create($0) },
            publish: { _ in },
            keepAnswer: { _, _ in },
            logo: { _, _ in nil }
        ))
    }

    private func requested(_ model: RequestDetailModel) -> [Int] {
        model.seasons.filter(\.requested).map(\.seasonNumber)
    }

    /// The whole series is still one press, with the body it always had.
    func testEverySeasonStartsChosenAndNamesNone() async throws {
        SeasonChoiceStub.reset()
        let model = try makeModel()
        await model.load()
        XCTAssertEqual(model.primaryAction, .request)
        XCTAssertEqual(model.seasons.map(\.seasonNumber), [1, 2, 3])
        XCTAssertEqual(model.selectedSeasons, [1, 2, 3])
        await model.submit()
        XCTAssertEqual(SeasonChoiceStub.sentSeasons(), ["all"])
        XCTAssertEqual(model.primaryAction, .status(.pending))
        await model.submit()
        XCTAssertEqual(SeasonChoiceStub.sentSeasons(), ["all"])
    }

    func testNothingChosenSendsNothing() async throws {
        SeasonChoiceStub.reset()
        let model = try makeModel()
        await model.load()
        for season in 1...3 { model.toggleSeason(season) }
        XCTAssertFalse(model.hasSeasonsToRequest)
        await model.submit()
        XCTAssertEqual(SeasonChoiceStub.sentSeasons(), [])
        XCTAssertEqual(model.primaryAction, .request)
    }

    /// Season 1 is in the library and season 2 is asked for on its own.
    func testTheRestOfAPartlyRequestedSeriesCanBeAskedForOnce() async throws {
        SeasonChoiceStub.reset(inLibrary: [1])
        let model = try makeModel()
        await model.load()
        XCTAssertEqual(model.selectedSeasons, [2, 3])
        model.toggleSeason(1)
        XCTAssertEqual(model.selectedSeasons, [2, 3], "A season in the library can't be chosen")
        model.toggleSeason(3)
        await model.submit()
        XCTAssertEqual(SeasonChoiceStub.sentSeasons(), ["2"])

        // The page has read the series again by now.
        XCTAssertEqual(model.primaryAction, .request)
        XCTAssertEqual(requested(model), [2])
        #if os(tvOS)
        XCTAssertEqual(model.selectedSeasons, [], "Left out on purpose, with the button still in focus")
        await model.submit()
        XCTAssertEqual(SeasonChoiceStub.sentSeasons(), ["2"], "so a second press sends nothing")
        model.toggleSeason(3)
        #endif
        model.toggleSeason(2)
        XCTAssertEqual(model.selectedSeasons, [3], "A requested season can't be chosen")
        await model.submit()
        XCTAssertEqual(SeasonChoiceStub.sentSeasons(), ["2", "3"])
        XCTAssertEqual(model.primaryAction, .status(.pending))
        XCTAssertEqual(requested(model), [2, 3])
    }

    func testAFailedReloadKeepsTheAcceptedSeasonMarked() async throws {
        SeasonChoiceStub.reset(failsReloads: true)
        let model = try makeModel()
        await model.load()
        model.toggleSeason(1)
        model.toggleSeason(3)
        await model.submit()
        XCTAssertEqual(model.primaryAction, .request)
        XCTAssertEqual(requested(model), [2])
        #if os(tvOS)
        XCTAssertEqual(model.selectedSeasons, [])
        for season in [1, 3] { model.toggleSeason(season) }
        #endif
        model.toggleSeason(2)
        XCTAssertEqual(model.selectedSeasons, [1, 3])
        await model.submit()
        XCTAssertEqual(SeasonChoiceStub.sentSeasons(), ["2", "1,3"])
        XCTAssertEqual(model.primaryAction, .status(.pending))
    }

    /// A page opened later, and the series page's Request More Seasons,
    /// offer the seasons left.
    func testAnOpenRequestForSomeSeasonsLeavesTheRestOnOffer() async throws {
        SeasonChoiceStub.reset(requested: [2])
        let detail = try await makeClient().detail(type: .series, id: 7)
        XCTAssertNil(detail.requestBadge)
        XCTAssertTrue(detail.offersMoreSeasons)
        XCTAssertEqual(detail.requestableSeasons, [1, 3])
        XCTAssertEqual(detail.seasonsToName(selected: [1, 3]), [1, 3])

        SeasonChoiceStub.reset(requested: [1, 2, 3])
        let whole = try await makeClient().detail(type: .series, id: 7)
        XCTAssertEqual(whole.requestBadge, .pending)
        XCTAssertFalse(whole.offersMoreSeasons)
    }
}

/// A Seerr server with one three-season series, which keeps the requests it
/// is sent.
private final class SeasonChoiceStub: URLProtocol {
    private struct State {
        var inLibrary: Set<Int> = []
        var requested: Set<Int> = []
        var failsReloads = false
        var sent: [String] = []
    }

    private static let state = Mutex(State())

    static func reset(inLibrary: Set<Int> = [], requested: Set<Int> = [], failsReloads: Bool = false) {
        state.withLock { $0 = State(inLibrary: inLibrary, requested: requested, failsReloads: failsReloads) }
    }

    /// The `seasons` of each request sent, in order: "all", or its numbers.
    static func sentSeasons() -> [String] { state.withLock { $0.sent } }

    private static func reply(to request: URLRequest) throws -> String {
        switch request.url?.path {
        case "/api/v1/auth/local": return #"{"id":7,"permissions":32}"#
        case "/api/v1/tv/7": return try state.withLock { try series($0) }
        case "/api/v1/request":
            let sent = try JSONSerialization.jsonObject(with: body(of: request)) as? [String: Any]
            let named = sent?["seasons"] as? [Int]
            let text = named?.map(String.init).joined(separator: ",") ?? sent?["seasons"] as? String ?? ""
            state.withLock {
                $0.sent.append(text)
                $0.requested.formUnion(named ?? [1, 2, 3])
            }
            return #"{"id":50,"status":1,"type":"tv"}"#
        default: throw URLError(.badURL)
        }
    }

    private static func series(_ state: State) throws -> String {
        if state.failsReloads, !state.sent.isEmpty { throw URLError(.timedOut) }
        let listed = (0...3).map { #"{"seasonNumber":\#($0),"episodeCount":8}"# }.joined(separator: ",")
        let start = #"{"id":7,"name":"Series","seasons":[\#(listed)]"#
        if state.inLibrary.isEmpty, state.requested.isEmpty { return start + "}" }
        // 5 is a season in the library, and 4 a series with some there.
        let owned = state.inLibrary.sorted().map { #"{"seasonNumber":\#($0),"status":5}"# }.joined(separator: ",")
        let asked = state.requested.sorted().map { #"{"seasonNumber":\#($0)}"# }.joined(separator: ",")
        let requests = state.requested.isEmpty ? "" : #"{"id":50,"status":1,"is4k":false,"type":"tv","seasons":[\#(asked)]}"#
        let status = state.inLibrary.isEmpty ? 2 : 4
        return start + #","mediaInfo":{"status":\#(status),"seasons":[\#(owned)],"requests":[\#(requests)]}}"#
    }

    /// A URLProtocol sees an uploaded body as a stream, not `httpBody`.
    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let body = try Self.reply(to: request)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
