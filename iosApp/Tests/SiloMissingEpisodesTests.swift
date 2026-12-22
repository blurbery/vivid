import Security
import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Next Up on Silo, whose episode lists leave out the episodes no library has
/// a file for. The replies are shaped as Silo sends them: the missing episode
/// is absent from the season's own list, and its row in the
/// `unavailable-episodes` list has no `files`.
@MainActor
final class SiloMissingEpisodesTests: XCTestCase {
    private static let capability = SiloMissingEpisodes.capabilityPath
    private static let available = #"{"revision":"r1","state":"available","allowed":true}"#

    private var http: HTTPClient!
    private var tokens: TokenStore!
    private var missingEpisodes: SiloMissingEpisodes!

    // MARK: - Gaps

    func testAGapInsideTheSeasonIsNamed() async throws {
        await signIn()
        serve([1: ListedSeason([1, 4], missing: [(2, "2020-01-08"), (3, "2020-01-15")])])
        let next = try await nextUp(season: 1, episode: 1)
        XCTAssertEqual(next?.contentId, "episode:s1e4")
        XCTAssertEqual(next?.missingEpisode?.message, "Episode 2 isn't available")
        XCTAssertEqual(MissingEpisodesStub.paths(), [
            "/api/v2/catalog/series/series:1/seasons/1/episodes",
            Self.capability,
            "/api/v2/catalog/series/series:1/seasons",
            "/api/v2/catalog/items/season:1/unavailable-episodes",
        ])
        // Signed as the other Next Up requests are.
        for request in MissingEpisodesStub.requests() {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fake")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "profile-a")
        }
    }

    /// The current season is searched before any later one is asked for, and a
    /// gap found in it needs no later list.
    func testAGapAtTheEndOfTheSeasonIsNamedAcrossTheBoundary() async throws {
        await signIn()
        serve([1: ListedSeason([1], missing: [(2, "2020-01-08")]), 2: ListedSeason([2], missing: [(1, "2021-01-01")])])
        let next = try await nextUp(season: 1, episode: 1)
        XCTAssertEqual(next?.contentId, "episode:s2e2")
        XCTAssertEqual(next?.missingEpisode?.message, "Episode 2 isn't available")
        XCTAssertEqual(MissingEpisodesStub.paths(), [
            "/api/v2/catalog/series/series:1/seasons/1/episodes",
            "/api/v2/catalog/series/series:1/seasons",
            "/api/v2/catalog/series/series:1/seasons/2/episodes",
            Self.capability,
            "/api/v2/catalog/items/season:1/unavailable-episodes",
        ])
    }

    func testAGapAtTheStartOfALaterSeasonIsNamed() async throws {
        await signIn()
        serve([1: ListedSeason([1]), 2: ListedSeason([3], missing: [(1, "2021-01-01"), (2, "2021-01-08")])])
        let next = try await nextUp(season: 1, episode: 1)
        XCTAssertEqual(next?.contentId, "episode:s2e3")
        XCTAssertEqual(next?.missingEpisode?.message, "Season 2, Episode 1 isn't available")
    }

    /// A season with nothing to play counts when Silo lists it.
    func testAMissingSeasonIsNamed() async throws {
        await signIn()
        serve([1: ListedSeason([1]), 2: ListedSeason([], missing: [(1, "2021-01-01")]), 3: ListedSeason([1])])
        let next = try await nextUp(season: 1, episode: 1)
        XCTAssertEqual(next?.contentId, "episode:s3e1")
        XCTAssertEqual(next?.missingEpisode?.message, "Season 2, Episode 1 isn't available")
        XCTAssertEqual(MissingEpisodesStub.count("/api/v2/catalog/items/season:3/unavailable-episodes"), 0,
                       "Nothing in season 3 comes before its first episode")
    }

    /// Unaired rows, and missing episodes before the one playing or after the
    /// next one, are no gap.
    func testUnairedAndOutsideRowsAreNotAGap() async throws {
        await signIn()
        serve([1: ListedSeason([2, 4], missing: [(1, "2020-01-01"), (3, "2099-01-01"), (5, "2020-02-01")])])
        let next = try await nextUp(season: 1, episode: 2)
        XCTAssertEqual(next?.contentId, "episode:s1e4")
        XCTAssertNil(next?.missingEpisode)
    }

    // MARK: - Nothing to ask

    func testConsecutiveEpisodesAskForNothingMore() async throws {
        await signIn()
        serve([1: ListedSeason([1, 2], missing: [(3, "2020-01-15")])])
        let next = try await nextUp(season: 1, episode: 1)
        XCTAssertEqual(next?.contentId, "episode:s1e2")
        XCTAssertEqual(MissingEpisodesStub.paths(), ["/api/v2/catalog/series/series:1/seasons/1/episodes"])
    }

    func testASpecialNeverAsks() async throws {
        await signIn()
        serve([0: ListedSeason([1], missing: [(2, "2020-01-08")]), 1: ListedSeason([1])])
        let next = try await nextUp(season: 0, episode: 1)
        XCTAssertEqual(next?.contentId, "episode:s1e1")
        XCTAssertNil(next?.missingEpisode)
        XCTAssertEqual(MissingEpisodesStub.count(Self.capability), 0)
    }

    func testEmbyAndJellyfinSendNothing() async throws {
        for server in ["emby:server-a", "jellyfin:server-a"] {
            await signIn(server: server)
            serve([1: ListedSeason([1, 3], missing: [(2, "2020-01-08")])])
            let list = await missingEpisodes.seasonList()
            XCTAssertNil(list, server)
            XCTAssertEqual(MissingEpisodesStub.requests().count, 0, server)
        }
    }

    func testAV1ServerIsNotAsked() async throws {
        await signIn()
        MissingEpisodesStub.configure { path in path == "/api/v2/system/info" ? (404, "{}") : (500, "{}") }
        let list = await missingEpisodes.seasonList()
        XCTAssertNil(list)
        XCTAssertEqual(MissingEpisodesStub.paths(), [])
    }

    // MARK: - Failures

    /// Next Up is the same as without the list.
    private func assertNoGap(_ label: String, limit: Duration = .seconds(30),
                             file: StaticString = #filePath, line: UInt = #line) async throws {
        let next = try await nextUp(season: 1, episode: 1, limit: limit)
        XCTAssertEqual(next?.contentId, "episode:s1e3", label, file: file, line: line)
        XCTAssertNil(next?.missingEpisode, label, file: file, line: line)
    }

    private let gap = [1: ListedSeason([1, 3], missing: [(2, "2020-01-08")])]

    func testADisabledListMeansNoGap() async throws {
        await signIn()
        serve(gap, replies: [Self.capability: (200, #"{"revision":"r1","state":"disabled","allowed":true}"#)])
        try await assertNoGap("disabled")
        XCTAssertEqual(MissingEpisodesStub.count(Self.capability), 1)
        XCTAssertEqual(MissingEpisodesStub.count("/api/v2/catalog/series/series:1/seasons"), 0)
        XCTAssertEqual(MissingEpisodesStub.count("/api/v2/catalog/items/season:1/unavailable-episodes"), 0)

        // Turned back on, it's used straight away.
        serve(gap)
        let next = try await nextUp(season: 1, episode: 1)
        XCTAssertEqual(next?.missingEpisode?.episodeNumber, 2)
    }

    /// A server without the route is asked once for each sign-in and profile.
    func testAMissingRouteIsRememberedForThatServerAndProfileOnly() async throws {
        await signIn()
        serve(gap, replies: [Self.capability: (404, "{}")])
        try await assertNoGap("404")
        try await assertNoGap("404 again")
        XCTAssertEqual(MissingEpisodesStub.count(Self.capability), 1)

        await tokens.setProfileId("profile-b")
        try await assertNoGap("another profile")
        XCTAssertEqual(MissingEpisodesStub.count(Self.capability), 2)

        await tokens.switchActiveServer(serverId: "server-b")
        await tokens.setServerUrl("http://silo-missing-test-b.invalid")
        await tokens.setProfileId("profile-b")
        await tokens.saveTokens(accessToken: "fake", refreshToken: "dummy")
        serve(gap)
        let next = try await nextUp(season: 1, episode: 1)
        XCTAssertEqual(next?.missingEpisode?.episodeNumber, 2, "Another server has the list")
    }

    func testErrorsMeanNoGapAndAreAskedAgain() async throws {
        await signIn()
        let list = "/api/v2/catalog/items/season:1/unavailable-episodes"
        for (path, status, body) in [
            (Self.capability, 500, "{}"), (Self.capability, 401, "{}"), (Self.capability, 200, "not json"),
            (list, 404, "{}"), (list, 500, "{}"), (list, 200, "not json"),
            ("/api/v2/catalog/series/series:1/seasons", 500, "{}"),
        ] {
            serve(gap, replies: [path: (status, body)])
            try await assertNoGap("\(status) from \(path)")
        }
        serve(gap)
        let next = try await nextUp(season: 1, episode: 1)
        XCTAssertEqual(next?.missingEpisode?.episodeNumber, 2)
    }

    /// The next season is still found, and still checked, when the current
    /// season's list fails.
    func testAFailedListForOneSeasonLeavesTheNextOne() async throws {
        await signIn()
        serve([1: ListedSeason([1], missing: [(2, "2020-01-08")]), 2: ListedSeason([2], missing: [(1, "2021-01-01")])],
              replies: ["/api/v2/catalog/items/season:1/unavailable-episodes": (500, "{}")])
        let next = try await nextUp(season: 1, episode: 1)
        XCTAssertEqual(next?.contentId, "episode:s2e2")
        XCTAssertEqual(next?.missingEpisode?.message, "Season 2, Episode 1 isn't available")
    }

    func testASlowListIsNotWaitedFor() async throws {
        await signIn()
        for path in [Self.capability, "/api/v2/catalog/items/season:1/unavailable-episodes"] {
            serve(gap, silent: path)
            let started = ContinuousClock.now
            try await assertNoGap(path, limit: .milliseconds(500))
            XCTAssertLessThan(ContinuousClock.now - started, .seconds(10), path)
        }
    }

    // MARK: - Helpers

    /// A season's episode numbers with a file, and its missing ones with
    /// their air dates.
    private struct ListedSeason {
        let present: [Int]
        let missing: [(number: Int, airDate: String)]

        init(_ present: [Int], missing: [(Int, String)] = []) {
            self.present = present
            self.missing = missing.map { (number: $0.0, airDate: $0.1) }
        }
    }

    /// Next Up after an episode, with the season and episode lists read
    /// through the client as the player reads them.
    private func nextUp(season: Int, episode: Int, limit: Duration = .seconds(30)) async throws -> PlayerNextUpEpisode? {
        let http = http!
        let missingEpisodes = missingEpisodes!
        return try await PlayerViewModel.resolveNextUpEpisode(
            contentId: "episode:s\(season)e\(episode)", seriesId: "series:1", seriesTitle: nil,
            seasonNumber: season, episodeNumber: episode,
            fetchSeasons: {
                let response: SeasonsResponse = try await http.get("/api/v1/catalog/series/\($0)/seasons")
                return response.seasons
            },
            fetchEpisodes: {
                let response: EpisodesResponse = try await http.get("/api/v1/catalog/series/\($0)/seasons/\($1)/episodes")
                return response.episodes
            },
            openMissingList: { await missingEpisodes.seasonList() },
            missingListLimit: limit
        )
    }

    /// Answers as a Silo v2 server with these seasons. `replies` replaces a
    /// path's answer, and `silent` never answers.
    private func serve(_ seasons: [Int: ListedSeason], replies: [String: (Int, String)] = [:], silent: String? = nil) {
        func items(_ rows: [String]) -> (Int, String) { (200, "{\"items\":[\(rows.joined(separator: ","))]}") }
        var answers: [String: (Int, String)] = [
            "/api/v2/system/info": (200, #"{"api_major":2}"#),
            Self.capability: (200, Self.available),
        ]
        answers["/api/v2/catalog/series/series:1/seasons"] = items(seasons.sorted { $0.key < $1.key }.map { number, season in
            #"{"content_id":"season:\#(number)","season_number":\#(number),\#(number == 0 ? #""is_specials":true,"# : "")"#
                + #""title":"Season \#(number)","episode_count":\#(season.present.count)}"#
        })
        for (number, season) in seasons {
            answers["/api/v2/catalog/series/series:1/seasons/\(number)/episodes"] = items(season.present.map {
                #"{"content_id":"episode:s\#(number)e\#($0)","season_number":\#(number),"episode_number":\#($0),"title":"Part \#($0)","#
                    + #""air_date":"2020-01-01","runtime":50,"files":[{"file_id":"20\#($0)","resolution":"1080p","hdr":false,"file_size":1}]}"#
            })
            answers["/api/v2/catalog/items/season:\(number)/unavailable-episodes"] = items(season.missing.map {
                #"{"content_id":"episode:s\#(number)e\#($0.number)","season_number":\#(number),"episode_number":\#($0.number),"#
                    + #""title":"Part \#($0.number)","air_date":"\#($0.airDate)","runtime":0}"#
            })
        }
        answers.merge(replies) { _, reply in reply }
        let served = answers
        MissingEpisodesStub.configure { path in path == silent ? nil : served[path] ?? (404, "{}") }
    }

    private func signIn(server: String = "server-a") async {
        let name = "SiloMissingEpisodesTests." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        let tokens = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                                defaults: SharedDefaults(suite: suite, standard: suite))
        await tokens.switchActiveServer(serverId: server)
        await tokens.setServerUrl("http://silo-missing-test.invalid")
        await tokens.setProfileId("profile-a")
        await tokens.saveTokens(accessToken: "fake", refreshToken: "dummy")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MissingEpisodesStub.self]
        let session = URLSession(configuration: config)
        addTeardownBlock {
            session.invalidateAndCancel()
            UserDefaults().removePersistentDomain(forName: name)
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: name,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            ]
            SecItemDelete(query as CFDictionary)
        }
        let http = HTTPClient(apiDiscovery: SiloAPIDiscovery(), session: session, tokenStore: tokens)
        self.tokens = tokens
        self.http = http
        missingEpisodes = SiloMissingEpisodes(http: http, tokenStore: tokens)
    }
}

/// Answers each request by its path and keeps what was sent. A nil answer
/// never comes.
private final class MissingEpisodesStub: URLProtocol {
    typealias Handler = @Sendable (_ path: String) -> (Int, String)?
    private struct State {
        var handler: Handler?
        var recorded: [URLRequest] = []
    }

    private static let state = Mutex(State())

    static func configure(_ handler: @escaping Handler) {
        state.withLock {
            $0.handler = handler
            $0.recorded = []
        }
    }

    /// What was sent, without the public question whether the server speaks v2.
    static func requests() -> [URLRequest] {
        state.withLock { $0.recorded }.filter { $0.url?.path != "/api/v2/system/info" }
    }

    static func paths() -> [String] { requests().compactMap { $0.url?.path } }
    static func count(_ path: String) -> Int { paths().filter { $0 == path }.count }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = request
        let handler = Self.state.withLock { state -> Handler? in
            state.recorded.append(request)
            return state.handler
        }
        guard let handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        guard let (status, body) = handler(url.path) else { return }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
