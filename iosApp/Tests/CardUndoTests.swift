import Synchronization
import SwiftUI
import XCTest
@testable import Vivid

/// Undo after Remove from Continue Watching and Mark as Watched on iPhone
/// and iPad: what it sends, whose it is, and where the card goes back.
@MainActor
final class CardUndoTests: XCTestCase {
    private struct Refused: Error {}
    private var suites: [String] = []

    override func tearDown() async throws {
        for name in suites { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        suites = []
        UndoStub.log.withLock { $0 = .init() }
        ResponseCache.shared.remove(CacheKey.homeSections)
        CardUndo.shared.dismiss()
        try await super.tearDown()
    }

    private func item(_ id: String, type: String = "movie", series: String? = nil) throws -> SectionItem {
        var json: [String: Any] = ["contentId": id, "type": type, "title": id, "positionSeconds": 600, "progressUpdatedAt": "now"]
        json["seriesId"] = series
        return try JSONDecoder().decode(SectionItem.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func row(_ id: String, _ type: String, _ items: [SectionItem]) -> ResolvedSection {
        ResolvedSection(id: id, sectionType: type, title: id, featured: nil, itemLimit: nil, totalCount: items.count,
                        isCustom: nil, customized: nil, items: items)
    }

    // MARK: The pill

    private func offer(_ id: String = "1", scope: String? = "first", undo: @escaping @MainActor () async throws -> Void = {}) -> CardUndo.Offer {
        .init(contentId: id, change: .removed, scope: scope, undo: undo)
    }

    func testUndoRunsOnceAndGoes() async {
        var runs = 0
        let undo = CardUndo(currentScope: { "first" })
        undo.show(offer { runs += 1 })
        await undo.undo()
        await undo.undo()
        XCTAssertEqual(runs, 1)
        XCTAssertFalse(undo.isShowing)
    }

    func testAFailedUndoSaysSoAndCanBeTriedAgain() async {
        var fails = true
        let undo = CardUndo(currentScope: { "first" })
        undo.show(offer { if fails { throw Refused() } })
        await undo.undo()
        XCTAssertTrue(undo.hasFailed)
        XCTAssertNotNil(undo.offer)
        fails = false
        await undo.undo()
        XCTAssertFalse(undo.isShowing)
    }

    func testNothingIsUndoneForSomeoneElse() async {
        var scope = "first"
        var runs = 0
        let undo = CardUndo(currentScope: { scope })
        undo.show(offer { runs += 1 })
        scope = "second"
        await undo.undo()
        XCTAssertEqual(runs, 0)
        XCTAssertFalse(undo.isShowing)
        undo.show(offer(scope: "first"))
        XCTAssertFalse(undo.isShowing, "A change that finished after the switch shows nothing")
    }

    func testItGoesByItselfAndAtASwitch() async throws {
        var scope = "first"
        let brief = CardUndo(stay: { .milliseconds(50) }, currentScope: { scope })
        brief.show(offer())
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(brief.isShowing)

        let long = CardUndo(stay: { .seconds(60) }, currentScope: { scope })
        long.show(offer())
        scope = "second"
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertFalse(long.isShowing)
    }

    // MARK: Home

    /// The show's cards go back to the places they had, in the rows they left.
    func testUndoPutsARemovedShowsCardsBackWhereTheyWere() async throws {
        let film = try item("film")
        let first = try item("e1", type: "episode", series: "show")
        let next = try item("e2", type: "episode", series: "show")
        let other = try item("other")
        let rows = [
            row("resume", "continue_watching", [film, first, other]),
            row("next", "next_up", [next]),
            row("new", "latest", [film, other]),
        ]
        let auth = CapturedOrdinaryRequestAuth.undoTest
        var sent: [String] = []
        var offered: CardUndo.Offer?
        let model = HomeViewModel(
            dismissContinueWatching: { id, _, _ in sent.append("remove \(id)") },
            fetchHomeSections: { throw CancellationError() },
            captureAuth: { auth }
        )
        model.undoDismissalRequest = { id, nextUp, used in
            XCTAssertEqual(used, auth)
            sent.append("undo \(id) nextUp=\(nextUp)")
        }
        model.showUndo = { offered = $0 }
        model.sections = rows
        try XCTSkipIf(MediaServerProvider.active == .jellyfin, "Jellyfin removes one episode, not the show")
        await model.dismissContinueWatchingItem(first)
        XCTAssertEqual(model.sections.map { $0.items.map(\.contentId) }, [["film", "other"], [], ["film", "other"]])
        try await XCTUnwrap(offered).undo()
        XCTAssertEqual(model.sections, rows)
        XCTAssertEqual(sent, ["remove e1", "undo e1 nextUp=false"])
    }

    func testAFailedUndoLeavesTheCardOff() async throws {
        let film = try item("film")
        var offered: CardUndo.Offer?
        let model = HomeViewModel(
            dismissContinueWatching: { _, _, _ in }, fetchHomeSections: { throw CancellationError() },
            captureAuth: { .undoTest }
        )
        model.undoDismissalRequest = { _, _, _ in throw Refused() }
        model.showUndo = { offered = $0 }
        model.sections = [row("resume", "continue_watching", [film])]
        await model.dismissContinueWatchingItem(film)
        do {
            try await XCTUnwrap(offered).undo()
            XCTFail("The failure has to reach the pill")
        } catch is Refused {}
        XCTAssertEqual(model.sections.first?.items, [])
    }

    func testPuttingBackLeavesRowsTheServerHasSinceChanged() throws {
        let a = try item("a"), b = try item("b"), c = try item("c")
        let before = [row("resume", "continue_watching", [a, b])]
        let after = [row("resume", "continue_watching", [b])]
        let now = [row("resume", "continue_watching", [c, b, a]), row("new", "latest", [c])]
        XCTAssertEqual(HomeSectionsMutation.puttingBack(before, after: after, into: now), now, "It's there already")
        XCTAssertEqual(HomeSectionsMutation.puttingBack(before, after: after, into: []), [])
    }

    /// A series' mark covers episodes that were watched already, so taking
    /// it back would unwatch those too.
    func testOnlyFilmsAndEpisodesAreReadForUndo() async throws {
        var read: [String] = []
        var offers = 0
        let model = HomeViewModel(
            setWatched: { _, _, _ in }, fetchHomeSections: { throw CancellationError() }, captureAuth: { .undoTest }
        )
        model.stateBeforeWatched = { id, auth in
            read.append(id)
            return StateBeforeWatched(contentId: id, auth: auth, saved: .place(.init(position: 1, duration: 2, played: false)))
        }
        model.showUndo = { _ in offers += 1 }
        for (id, type) in [("film", "movie"), ("episode", "episode"), ("show", "series")] {
            _ = await model.setWatched(try item(id, type: type), played: true)
        }
        _ = await model.setWatched(try item("film"), played: false)
        XCTAssertEqual(read, ["film", "episode"])
        XCTAssertEqual(offers, 2)
    }

    // MARK: Posters

    func testOnlyFilmsOfferMarkAsWatched() {
        XCTAssertTrue(CardWatchedMark.isOffered(mediaType: "movie", contentId: "1"))
        for type in ["series", "episode", "season", "collection", "boxset", ""] {
            XCTAssertFalse(CardWatchedMark.isOffered(mediaType: type, contentId: "1"), type)
        }
        XCTAssertFalse(CardWatchedMark.isOffered(mediaType: nil, contentId: "1"))
        XCTAssertFalse(CardWatchedMark.isOffered(mediaType: "movie", contentId: nil))
    }

    func testAnotherProfilesMarkChangesNoCard() async throws {
        let center = NotificationCenter()
        let marks = CardWatchedMarks(center: center, isCurrent: { $0 == "server" && $1 == "me" })
        let start = Date()
        func post(_ id: String, server: String?, profile: String?) async throws {
            center.post(name: .watchedMarkDidChange, object: WatchedMarkChange(
                contentId: id, played: true, serverId: server, profileId: profile
            ))
            try await Task.sleep(for: .milliseconds(20))
        }
        try await post("1", server: "server", profile: "someone")
        try await post("2", server: nil, profile: nil)
        XCTAssertNil(marks.latest)
        try await post("3", server: "server", profile: "me")
        let mark = try XCTUnwrap(marks.latest)
        XCTAssertEqual(mark.contentId, "3")
        XCTAssertEqual(mark.shown(over: false), true)
        XCTAssertNil(mark.shown(over: true), "The server already says so")
        XCTAssertEqual(marks.played("3", since: start), true)
        XCTAssertNil(marks.played("3", since: Date()), "A later answer from the server wins")
    }

    // MARK: Requests

    private func api(_ profile: String = "profile-a") async throws -> (VividAPI, TokenStore, CapturedOrdinaryRequestAuth) {
        let suiteName = "vivid.tests.card-undo.\(UUID().uuidString)"
        suites.append(suiteName)
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let store = TokenStore(keychain: SharedKeychain(service: suiteName, accessGroup: nil),
                               defaults: SharedDefaults(suite: suite, standard: suite))
        await store.switchActiveServer(serverId: "server-a")
        await store.setServerUrl("https://a.example.test")
        await store.saveTokens(accessToken: "access", refreshToken: "refresh")
        await store.setProfileId(profile)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UndoStub.self]
        let http = HTTPClient(apiDiscovery: SiloAPIDiscovery(legacyOnly: true),
                              session: URLSession(configuration: configuration), tokenStore: store)
        let captured = await store.captureOrdinaryRequestAuth()
        return (VividAPI(http: http, tokenStore: store), store, try XCTUnwrap(captured))
    }

    func testSiloIsAskedToShowTheCardAgain() async throws {
        let (api, store, auth) = try await api()
        try await api.undoDismissal(contentId: "e1", nextUp: false, expectedAuth: auth)
        try await api.undoDismissal(contentId: "e2", nextUp: true, expectedAuth: auth)
        XCTAssertEqual(UndoStub.requests, [
            "DELETE /api/v1/home/dismissals/continue_watching/e1", "DELETE /api/v1/home/dismissals/next_up/e2",
        ])
        await store.clearTokens()
    }

    private func before(_ place: StateBeforeWatched.Place, _ auth: CapturedOrdinaryRequestAuth) -> StateBeforeWatched {
        StateBeforeWatched(contentId: "film", auth: auth, saved: .place(place))
    }

    /// Unwatched first, because that clears the place, then the place, then
    /// the Watchlist only if the server took the film off it.
    func testUndoingAWatchedMarkPutsThePlaceBack() async throws {
        UndoStub.log.withLock { $0.film = .init(played: true, position: 0) }
        let (api, store, auth) = try await api()
        try await api.undoWatched(before(.init(position: 3_012.5, duration: 7_200, played: false, wasOnWatchlist: true), auth))
        XCTAssertEqual(UndoStub.requests, [
            "GET /api/v1/catalog/items/film", "DELETE /api/v1/watched/film", "POST /api/v1/sync/progress",
            "GET /api/v1/watchlist/film", "PUT /api/v1/watchlist/film",
        ])
        XCTAssertEqual(UndoStub.log.withLock { $0.film }, .init(played: false, position: 3_012.5))
        let body = UndoStub.log.withLock { $0.progress }
        XCTAssertTrue(body.contains("\"force_overwrite\":true"), body)
        await store.clearTokens()
    }

    /// Played further on another device while the pill was up.
    func testUndoLeavesAPlaceMadeSince() async throws {
        UndoStub.log.withLock { $0.film = .init(played: true, position: 5_000) }
        let (api, store, auth) = try await api()
        try await api.undoWatched(before(.init(position: 60, duration: 7_200, played: false), auth))
        XCTAssertEqual(UndoStub.requests, ["GET /api/v1/catalog/items/film"])
        await store.clearTokens()
    }

    /// The server answers 200 even when it refuses the title. The place is
    /// still known, so the next press only has that left to do.
    func testARefusedPlaceIsAFailureThatCanBeTriedAgain() async throws {
        UndoStub.log.withLock {
            $0.film = .init(played: true, position: 0)
            $0.progressStatus = "error"
        }
        let (api, store, auth) = try await api()
        let state = before(.init(position: 60, duration: 600, played: false), auth)
        do {
            try await api.undoWatched(state)
            XCTFail("The place isn't back")
        } catch {}
        XCTAssertEqual(UndoStub.requests.filter { $0.hasPrefix("POST") }.count, 3)
        UndoStub.log.withLock {
            $0.progressStatus = "ok"
            $0.requests = []
        }
        try await api.undoWatched(state)
        XCTAssertEqual(UndoStub.requests, ["GET /api/v1/catalog/items/film", "POST /api/v1/sync/progress"])
        XCTAssertEqual(UndoStub.log.withLock { $0.film }, .init(played: false, position: 60))
        await store.clearTokens()
    }

    /// The place was saved but the answer lost, and another device has played
    /// on by the time it would be sent again.
    func testALostAnswerIsNotSentOverANewerPlace() async throws {
        UndoStub.log.withLock {
            $0.film = .init(played: true, position: 0)
            $0.playedOnAfterLostAnswer = 2_100
        }
        let (api, store, auth) = try await api()
        try await api.undoWatched(before(.init(position: 1_200, duration: 7_200, played: false), auth))
        XCTAssertEqual(UndoStub.log.withLock { $0.film }, .init(played: false, position: 2_100))
        XCTAssertEqual(UndoStub.requests.filter { $0.hasPrefix("POST") }.count, 1)
        await store.clearTokens()
    }

    /// Silo leaves the watched state out for a title nobody has started.
    func testAFilmNeverStartedStillGetsUndo() async throws {
        let (api, store, auth) = try await api()
        let state = await api.stateBeforeWatched(contentId: "film", expectedAuth: auth)
        guard case .place(let place)? = state?.saved else { return XCTFail("No Undo for the most ordinary mark") }
        XCTAssertEqual(place, .init(position: 0, duration: 0, played: false))
        await store.clearTokens()
    }

    func testAnUndoAfterAProfileSwitchSendsNothing() async throws {
        let (api, store, auth) = try await api()
        await store.setProfileId("profile-b")
        let place = StateBeforeWatched.Place(position: 60, duration: 600, played: false)
        for undo in [
            { try await api.undoWatched(StateBeforeWatched(contentId: "film", auth: auth, saved: .place(place))) },
            { try await api.undoDismissal(contentId: "film", nextUp: false, expectedAuth: auth) },
        ] {
            do {
                try await undo()
                XCTFail("Sent for another profile")
            } catch {}
        }
        XCTAssertEqual(UndoStub.requests, [])
        await store.clearTokens()
    }
}

extension CapturedOrdinaryRequestAuth {
    fileprivate static let undoTest = Self(
        account: RefreshAccountIdentity(serverId: "server", serverURL: "https://a.example.test", credentialGenerationID: UUID()),
        credentialOwner: .persistentServer(serverId: "server"), accessToken: nil, profileId: "me", profileToken: nil
    )
}

private final class UndoStub: URLProtocol {
    struct Film: Equatable {
        var played: Bool
        var position: Double
    }

    struct Log {
        /// Nil until it's started, when Silo leaves its state out.
        var film: Film?
        var requests: [String] = []
        var progress = ""
        var progressStatus = "ok"
        var playedOnAfterLostAnswer: Double?
    }

    static let log = Mutex(Log())
    static var requests: [String] { log.withLock { $0.requests } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url!.path
        let method = request.httpMethod ?? ""
        var sent = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { sent.append(buffer, count: count) }
            stream.close()
        } else if let body = request.httpBody {
            sent = body
        }
        let answer = Self.log.withLock { log -> (Int, String) in
            log.requests.append("\(method) \(path)")
            if path.hasSuffix("/sync/progress") {
                log.progress = String(decoding: sent, as: UTF8.self)
                let items = (try? JSONSerialization.jsonObject(with: sent) as? [String: Any])?["items"] as? [[String: Any]]
                if log.progressStatus == "ok", let position = items?.first?["position"] as? Double { log.film?.position = position }
                if let newer = log.playedOnAfterLostAnswer {
                    log.film?.position = newer
                    return (503, "")
                }
                return (200, #"{"results":[{"media_item_id":"film","status":"\#(log.progressStatus)"}]}"#)
            }
            if path.hasSuffix("/catalog/items/film") {
                let state = log.film.map { #","user_data":{"played":\#($0.played),"position_seconds":\#($0.position),"duration_seconds":7200}"# }
                return (200, #"{"content_id":"film","type":"movie","title":"Film"\#(state ?? "")}"#)
            }
            if method == "DELETE", path.hasSuffix("/watched/film") { log.film = .init(played: false, position: 0) }
            return (method == "GET" ? 404 : 204, "")
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: answer.0, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
