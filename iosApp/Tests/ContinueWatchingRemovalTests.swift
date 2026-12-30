import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Which cards offer removal from Continue Watching on each server, what the
/// menu calls it, and what Emby is asked.
final class ContinueWatchingRemovalTests: XCTestCase {
    private func makeItem(
        _ contentId: String, type: String, position: Double? = nil, stamp: String? = nil, series: String? = nil
    ) throws -> SectionItem {
        var json: [String: Any] = ["contentId": contentId, "type": type, "title": "Test Item"]
        json["positionSeconds"] = position
        json["progressUpdatedAt"] = stamp
        json["seriesId"] = series
        return try JSONDecoder().decode(SectionItem.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testEmbyOffersRemovalOnPartWatchedCardsOnly() throws {
        let film = try makeItem("1", type: "movie", position: 600)
        let episode = try makeItem("2", type: "episode", position: 90, series: "10")
        // Played before, so it has a date, but Next Up put it there.
        let nextUp = try makeItem("3", type: "episode", position: 0, stamp: "2026-12-01T10:00:00Z", series: "10")
        XCTAssertTrue(film.canLeaveContinueWatching(on: .emby))
        XCTAssertTrue(episode.canLeaveContinueWatching(on: .emby))
        XCTAssertFalse(nextUp.canLeaveContinueWatching(on: .emby))
        XCTAssertFalse(try makeItem("4", type: "episode").canLeaveContinueWatching(on: .emby))
        for item in [film, episode, nextUp] {
            XCTAssertTrue(item.canLeaveContinueWatching(on: .silo))
            // Jellyfin clears a place, so it needs one, as Emby does.
            XCTAssertEqual(item.canLeaveContinueWatching(on: .jellyfin), item.canLeaveContinueWatching(on: .emby))
        }
    }

    /// Emby's Home rows leave the last played date out, and a card without a
    /// stamp would go to Next Up's removal, which Emby doesn't have.
    func testAPartWatchedEmbyCardWithoutADateStillGoesToContinueWatching() throws {
        let film = try makeItem("1", type: "movie", position: 600)
        XCTAssertNotNil(film.dismissalStamp(on: .emby))
        XCTAssertNotNil(film.dismissalStamp(on: .jellyfin))
        XCTAssertNil(film.dismissalStamp(on: .silo))
        XCTAssertNil(try makeItem("2", type: "episode", series: "10").dismissalStamp(on: .emby))
        XCTAssertEqual(try makeItem("3", type: "movie", stamp: "now").dismissalStamp(on: .silo), "now")
    }

    func testAnEpisodeIsNamedAsItsShowOnSiloAndEmby() throws {
        let episode = try makeItem("2", type: "episode", position: 90, series: "10")
        let film = try makeItem("1", type: "movie", position: 600)
        for provider in [MediaServerProvider.silo, .emby] {
            XCTAssertTrue(episode.dismissesShow(on: provider))
            XCTAssertFalse(film.dismissesShow(on: provider))
        }
        XCTAssertFalse(episode.dismissesShow(on: .jellyfin))
    }

    func testEmbyIsAskedToHideTheTitle() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HideFromResumeStub.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let adapter = EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://media.example.test", token: nil, userID: "removaluser", identity: nil, sessionOverride: session
        ))
        _ = HideFromResumeStub.log.take()
        _ = try await adapter.route(
            method: "PUT", path: "/api/v1/home/dismissals/continue_watching/2001", query: [:],
            body: ["progressUpdatedAt": ""]
        )
        XCTAssertEqual(HideFromResumeStub.log.take(), ["POST /emby/Users/removaluser/Items/2001/HideFromResume Hide=true"])
    }

    /// Two people on one server share its item IDs, so a reply that lands
    /// after a switch would take the title off the wrong person's Home.
    @MainActor
    func testAReplyAfterAProfileSwitchLeavesTheNewRowsAlone() async throws {
        let item = try makeItem("1", type: "movie", position: 600, stamp: "2026-12-01T10:00:00Z")
        let row = ResolvedSection(
            id: "resume", sectionType: "continue_watching", title: "Continue Watching", featured: nil,
            itemLimit: nil, totalCount: 1, isCustom: nil, customized: nil, items: [item]
        )
        var scope = "first"
        let model = HomeViewModel(
            dismissContinueWatching: { _, _, _ in scope = "second" },
            fetchHomeSections: { throw CancellationError() },
            currentScope: { scope }
        )
        model.sections = [row]
        await model.dismissContinueWatchingItem(item)
        XCTAssertEqual(scope, "second")
        XCTAssertEqual(model.sections, [row])
        XCTAssertNil(model.actionError)
    }

    /// Tapped in one profile, then switched before the request went out.
    @MainActor
    func testASwitchBeforeTheRequestSendsNothing() async throws {
        let item = try makeItem("1", type: "movie", position: 600, stamp: "2026-12-01T10:00:00Z")
        var scope = "first"
        var sent = 0
        let model = HomeViewModel(
            dismissContinueWatching: { _, _, _ in sent += 1 },
            fetchHomeSections: { throw CancellationError() },
            currentScope: { scope },
            captureAuth: {
                scope = "second"
                return nil
            }
        )
        await model.dismissContinueWatchingItem(item)
        scope = "second"
        await model.dismissContinueWatchingItem(item, chosenIn: "first")
        XCTAssertEqual(sent, 0)
        XCTAssertNil(model.actionError)
    }

    /// The first page keeps the row's own cards when the server's answer is
    /// empty, which would keep a film removed before it came.
    @MainActor
    func testARemovedFilmStaysOffAPageWhoseFirstReplyIsEmpty() async throws {
        let film = try makeItem("1", type: "movie", position: 600, stamp: "now")
        let request = HomeRowPageRequest(sectionId: "a", sectionType: "continue_watching", title: "A", seedItems: [film])
        weak var page: HomeRowPageModel?
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { _, _ in
            page?.removeDismissed(film)
            return .init(items: [], hasMore: false, snapshot: nil)
        }
        page = model
        await model.load()
        XCTAssertEqual(model.items, [])
        XCTAssertNil(model.error)
    }

    @MainActor
    func testRemovingAFilmKeepsPagingFromTheSamePlace() async throws {
        let films = try ["1", "2", "3"].map { try makeItem($0, type: "movie", position: 600, stamp: "now") }
        let request = HomeRowPageRequest(sectionId: "a", sectionType: "continue_watching", title: "A", seedItems: [])
        var starts: [Int] = []
        let model = HomeRowPageModel(request: request, isCurrent: { true }) { start, _ in
            starts.append(start)
            return start == 0 ? .init(items: Array(films[..<2]), hasMore: true, snapshot: nil)
                : .init(items: [films[2]], hasMore: false, snapshot: nil)
        }
        await model.load()
        model.removeDismissed(films[0])
        await model.loadMore()
        XCTAssertEqual(model.items.map(\.contentId), ["2", "3"])
        XCTAssertEqual(starts, [0, 2])
    }
}

private final class HideFromResumeStub: URLProtocol {
    static let log = TypedAdapterRequestLog()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.log.append("\(request.httpMethod ?? "") \(url.path) \(url.query ?? "")")
        let response = HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
