import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// How often a title's page asks Emby and Jellyfin for the same item, and
/// what season and episode lists ask for. The requests are counted at a
/// stubbed server, through the real adapters, with the page asking each
/// question separately (as Silo's still does) and asking once.
@MainActor
final class FewerDetailRequestsTests: XCTestCase {
    private static let idPrefix = "fewer-requests-"

    override func tearDown() async throws {
        ResponseCache.shared.removeAll(withPrefix: "item:" + Self.idPrefix)
        ItemServerStub.reset()
        try await super.tearDown()
    }

    // MARK: Opening a title

    func testAFilmsPageAsksForItsItemOnceAndShowsTheSame() async throws {
        for provider in [MediaServerProvider.emby, .jellyfin] {
            for isFavorite in [true, false] {
                let setup = try await makeSetup(provider)
                let id = makeID()
                let track: [String: Any] = ["language": "fre", "forced": true, "hearing_impaired": false]
                try setup.save(["subtitle_mode": "always", "track_signature": track], kind: "subtitle-prefs", id: id)
                try setup.save(["audio_language": "fr"], kind: "audio-prefs", id: id)
                ItemServerStub.serve(["/Items/\(id)": Self.movie(id, isFavorite: isFavorite)])

                let separate = try await open(id, with: setup.requests(asksOnce: false))
                XCTAssertEqual(ItemServerStub.count(ofPathsEndingIn: "/Items/\(id)"), 3, "\(provider)")
                ResponseCache.shared.removeAll(withPrefix: "item:" + Self.idPrefix)
                ItemServerStub.clearLog()

                let once = try await open(id, with: setup.requests(asksOnce: true))
                XCTAssertEqual(ItemServerStub.count(ofPathsEndingIn: "/Items/\(id)"), 1, "\(provider)")

                XCTAssertEqual(once, separate, "\(provider)")
                XCTAssertEqual(once.isFavorite, isFavorite)
                // The page really has what only the watch route adds.
                XCTAssertTrue(once.detail.contains(#""effectiveSubtitleMode" : "always""#), once.detail)
                XCTAssertTrue(once.detail.contains(#""effectiveAudioLanguage" : "fr""#), once.detail)
                XCTAssertFalse(once.detail.contains("pageDetails"))

                // Opened again with everything cached. Apple TV may also ask
                // for the playback details beside the item, as before.
                ItemServerStub.clearLog()
                _ = try await open(id, with: setup.requests(asksOnce: true))
                #if os(tvOS)
                XCTAssertLessThanOrEqual(ItemServerStub.count(ofPathsEndingIn: "/Items/\(id)"), 2, "\(provider)")
                #else
                XCTAssertEqual(ItemServerStub.count(ofPathsEndingIn: "/Items/\(id)"), 1, "\(provider)")
                #endif
            }
        }
    }

    func testASeriesPageGetsItsFavouriteWithTheItem() async throws {
        for provider in [MediaServerProvider.emby, .jellyfin] {
            let setup = try await makeSetup(provider)
            let id = makeID()
            ItemServerStub.serve(["/Items/\(id)": """
            {"Id": "\(id)", "Name": "Show", "Type": "Series", "LocalTrailerCount": 0, "SpecialFeatureCount": 0,
             "UserData": {"IsFavorite": true}}
            """])

            let separate = try await open(id, with: setup.requests(asksOnce: false))
            XCTAssertEqual(ItemServerStub.count(ofPathsEndingIn: "/Items/\(id)"), 2, "\(provider)")
            ResponseCache.shared.removeAll(withPrefix: "item:" + Self.idPrefix)
            ItemServerStub.clearLog()

            let once = try await open(id, with: setup.requests(asksOnce: true))
            XCTAssertEqual(ItemServerStub.count(ofPathsEndingIn: "/Items/\(id)"), 1, "\(provider)")
            XCTAssertEqual(once, separate, "\(provider)")
            XCTAssertTrue(once.isFavorite)
            XCTAssertNil(once.watch, "a series has no playback details of its own")
        }
    }

    func testPlaybackDetailsThatCannotBeReadAreAskedForSeparately() async throws {
        let id = makeID()
        let server = DetailTestServer()
        await server.set("watch:\(id)", #"{"contentId":"\#(id)","type":"movie","title":"Film","versions":[{"fileId":7}]}"#)
        await server.set("watchlist:\(id)", "false")
        var requests = server.requests
        requests.pageDetail = {
            { id, _, _ in
                try Self.decode(ItemDetail.self, """
                {"contentId": "\(id)", "type": "movie", "title": "Film",
                 "pageDetails": {"isFavorite": true, "watch": {"contentId": 5}}}
                """)
            }
        }
        let model = ItemDetailViewModel(requests: requests)

        await model.loadDetail(contentId: id)
        await model.watchDetailFollowUp?.value

        XCTAssertNil(model.error, "the page still opens")
        XCTAssertTrue(model.isFavorite)
        XCTAssertEqual(model.detail?.versions?.map(\.fileId), [7])
        let asked = await [server.count("watch:\(id)"), server.count("favorite:\(id)"), server.count("detail:\(id)")]
        XCTAssertEqual(asked, [1, 0, 0])
    }

    func testAFavouriteChangedWhileThePageLoadsWinsOverItsReply() async throws {
        let id = makeID()
        let server = DetailTestServer()
        await server.set("watchlist:\(id)", "false")
        let page = PageBox()
        var requests = server.requests
        requests.pageDetail = {
            { id, _, _ in
                await MainActor.run {
                    page.model?.localChangeTurn += 1
                    page.model?.isFavorite = false
                }
                return try Self.decode(ItemDetail.self, """
                {"contentId": "\(id)", "type": "movie", "title": "Film", "pageDetails": {"isFavorite": true}}
                """)
            }
        }
        let model = ItemDetailViewModel(requests: requests)
        page.model = model

        await model.loadDetail(contentId: id)
        await model.watchDetailFollowUp?.value

        XCTAssertEqual(model.detail?.title, "Film")
        XCTAssertFalse(model.isFavorite)
        XCTAssertNil(ResponseCache.shared.get(CacheKey.itemUserState(id), as: UserItemState.self))
    }

    func testMarkingWatchedWhileThePageLoadsKeepsOlderPlaybackDetailsOutOfTheCache() async throws {
        let id = makeID()
        func title(_ userData: String, _ more: String = "") -> String {
            #"{"contentId":"\#(id)","type":"movie","title":"Film","userData":\#(userData)\#(more)}"#
        }
        let older = #"{"played":false,"isInProgress":true,"positionSeconds":600}"#
        let newer = #"{"played":true,"isInProgress":false,"positionSeconds":0}"#
        let reply = title(older, #","pageDetails":{"isFavorite":false,"watch":\#(title(older))}"#)
        let shown = try Self.decode(ItemDetail.self, title(older))
        let server = DetailTestServer()
        await server.set("watch:\(id)", title(newer))
        await server.set("watchlist:\(id)", "false")
        let page = PageBox()
        var requests = server.requests
        requests.setWatched = { _, _ in }
        requests.pageDetail = {
            { id, _, _ in
                // The title is on screen and marked watched before the reply.
                let model = await page.model
                await MainActor.run { model?.detail = shown; return }
                _ = await model?.setEpisodeWatched(contentId: id, played: true)
                return try Self.decode(ItemDetail.self, reply)
            }
        }
        let model = ItemDetailViewModel(requests: requests)
        page.model = model

        await model.loadDetail(contentId: id)
        await model.watchDetailFollowUp?.value

        let cached = ResponseCache.shared.get(CacheKey.itemWatchDetail(id), as: WatchDetail.self)
        XCTAssertEqual(cached?.userData?.positionSeconds, 0)
        XCTAssertEqual(cached?.userData?.played, true)
        XCTAssertEqual(model.detail?.userData?.positionSeconds, 0)
        XCTAssertTrue(model.isWatched)
        let asked = await server.count("watch:\(id)")
        XCTAssertEqual(asked, 1)
    }

    // MARK: Sharing

    func testAPageAskingAfterAChangeNeverJoinsARequestSentBeforeIt() async throws {
        let server = HeldPageServer()
        let pool = MetadataRequestPool(source: server.source)

        async let before = pool.itemDetail(contentId: "movie", pageDetails: true)
        await server.waitForReads(1)
        pool.noteUserDataWrite()
        async let after = pool.itemDetail(contentId: "movie", pageDetails: true)
        await server.waitForReads(2)
        await server.open()

        let titles = try await [before.title, after.title]
        XCTAssertEqual(Set(titles), ["page 1", "page 2"])
    }

    func testOnePageLeavingDoesNotCancelTheRequestAnotherWaitsFor() async throws {
        let server = HeldPageServer()
        let pool = MetadataRequestPool(source: server.source)

        let leaving = Task { try await pool.itemDetail(contentId: "movie", pageDetails: true) }
        await server.waitForReads(1)
        let staying = Task { try await pool.itemDetail(contentId: "movie", pageDetails: true) }
        try await Task.sleep(for: .milliseconds(50))
        leaving.cancel()
        try await Task.sleep(for: .milliseconds(50))
        await server.open()

        let kept = try await staying.value
        XCTAssertEqual(kept.title, "page 1")
        let counts = await [server.reads, server.cancelled]
        XCTAssertEqual(counts, [1, 0])
    }

    func testAPageNeverSharesAReadThatLacksItsDetails() async throws {
        let server = HeldPageServer()
        let pool = MetadataRequestPool(source: server.source)

        async let plain = pool.itemDetail(contentId: "movie")
        async let page = pool.itemDetail(contentId: "movie", pageDetails: true)
        await server.waitForReads(2)
        await server.open()

        let favourites = try await [plain.pageDetails?.isFavorite, page.pageDetails?.isFavorite]
        XCTAssertEqual(favourites, [nil, true])
    }

    func testFavouriteAndWatchedChangesEndSharingWithEarlierRequests() async throws {
        for provider in [MediaServerProvider.emby, .jellyfin] {
            let setup = try await makeSetup(provider)
            ItemServerStub.serve(["Items/one": "{}"])
            for (method, kind) in [("PUT", "favorites"), ("DELETE", "favorites"), ("POST", "watched"), ("DELETE", "watched")] {
                let writes = MetadataRequestPool.shared.userDataWrites
                try await setup.write(method, "/api/v1/\(kind)/one")
                XCTAssertGreaterThanOrEqual(MetadataRequestPool.shared.userDataWrites, writes + 2, "\(provider) \(method) \(kind)")
            }
        }
    }

    // MARK: Season and episode lists

    func testListsLeaveOutOnlyWhatTheirRowsNeverHold() {
        func names(_ fields: String) -> Set<String> { Set(fields.split(separator: ",").map(String.init)) }
        let cast: Set<String> = ["People", "Chapters"]
        let files: Set<String> = ["MediaSources", "MediaStreams"]
        for (all, episodes, seasons) in [
            (EmbyAdapter.fields, EmbyAdapter.episodeFields, EmbyAdapter.seasonFields),
            (JellyfinAdapter.fields, JellyfinAdapter.episodeFields, JellyfinAdapter.seasonFields),
        ] {
            XCTAssertEqual(names(episodes), names(all).subtracting(cast))
            XCTAssertEqual(names(seasons), names(all).subtracting(cast).subtracting(files))
        }
    }

    /// The same rows whether the server sends every field, as it did before,
    /// or only the ones asked for.
    func testListsShowTheSameRowsWithoutTheFieldsTheyNoLongerAskFor() async throws {
        let bodies = ["/Shows/S1/Episodes": Self.episodes, "/Shows/S1/Seasons": Self.seasons]
        for provider in [MediaServerProvider.emby, .jellyfin] {
            let setup = try await makeSetup(provider)
            func lists() async throws -> [String] {
                let base = "/api/v1/catalog/series/S1/seasons"
                let seasons = try await setup.read(base, as: SeasonsResponse.self)
                let episodes = try await setup.read(base + "/1/episodes", as: EpisodesResponse.self)
                XCTAssertEqual(seasons.seasons.map(\.episodeCount), [2])
                XCTAssertEqual(episodes.episodes.first?.files?.map(\.resolution), ["1080p"], "Play and downloads read the files")
                XCTAssertEqual(episodes.episodes.first?.tvdbId, "777")
                return [try Self.encoded(seasons), try Self.encoded(episodes)]
            }
            ItemServerStub.serve(bodies, onlyFieldsAskedFor: false)
            let everything = try await lists()
            ItemServerStub.serve(bodies, onlyFieldsAskedFor: true)
            let trimmed = try await lists()

            XCTAssertEqual(trimmed, everything, "\(provider)")
            XCTAssertFalse(ItemServerStub.askedFields.isEmpty)
            for fields in ItemServerStub.askedFields {
                XCTAssertFalse(fields.contains("People"), "\(provider) \(fields)")
                XCTAssertFalse(fields.contains("Chapters"), "\(provider) \(fields)")
            }
        }
    }

    // MARK: Helpers

    /// What the page and the caches it fills hold once a title has opened.
    private struct Opened: Equatable {
        let detail: String
        let cachedDetail: String
        let watch: String?
        let isFavorite: Bool
        let isWatched: Bool
    }

    private func open(_ id: String, with requests: ItemDetailRequests) async throws -> Opened {
        let model = ItemDetailViewModel(requests: requests)
        await model.loadDetail(contentId: id)
        await model.watchDetailFollowUp?.value
        let cache = ResponseCache.shared
        let cached = try XCTUnwrap(cache.get(CacheKey.itemDetail(id), as: ItemDetail.self))
        return Opened(
            detail: try Self.encoded(try XCTUnwrap(model.detail)), cachedDetail: try Self.encoded(cached),
            watch: try cache.get(CacheKey.itemWatchDetail(id), as: WatchDetail.self).map { try Self.encoded($0) },
            isFavorite: model.isFavorite, isWatched: model.isWatched
        )
    }

    private func makeID() -> String { Self.idPrefix + UUID().uuidString }

    /// An adapter signed in to the stubbed server with a sign-in of its own.
    private func makeSetup(_ provider: MediaServerProvider) async throws -> AdapterSetup {
        let name = "FewerDetailRequestsTests." + UUID().uuidString
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        let store = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                               defaults: SharedDefaults(suite: suite, standard: suite))
        let serverID = provider.rawValue + ":" + name
        await store.switchActiveServer(serverId: serverID)
        await store.setServerUrl("https://media.example.test")
        await store.saveTokens(accessToken: "secret-token", refreshToken: "", nativeUserID: "user-1")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ItemServerStub.self]
        let session = URLSession(configuration: configuration)
        let captured = await store.captureOrdinaryRequestAuth()
        let auth = try XCTUnwrap(captured)
        let check = NativeSignInCheck(tokenStore: store, savedServer: { _ in nil }, saveIdentity: { _, _ in },
                                      sessionExpired: { _ in }, serverUnconfirmed: { _ in })
        let setup: AdapterSetup
        if provider == .emby {
            let adapter = EmbyAdapter(connection: EmbyConnection(
                serverURL: auth.account.serverURL, token: auth.accessToken, userID: "user-1", identity: auth,
                sessionOverride: session, signInCheck: check))
            setup = AdapterSetup(client: adapter, storagePrefix: adapter.storagePrefix)
        } else {
            let adapter = JellyfinAdapter(connection: JellyfinConnection(
                serverURL: auth.account.serverURL, token: auth.accessToken, userID: "user-1", identity: auth,
                sessionOverride: session, signInCheck: check))
            setup = AdapterSetup(client: adapter, storagePrefix: adapter.storagePrefix)
        }
        let prefix = setup.storagePrefix
        addTeardownBlock {
            session.invalidateAndCancel()
            await store.deleteTokens(for: serverID)
            UserDefaults().removePersistentDomain(forName: name)
            for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        return setup
    }

    nonisolated fileprivate static func decode<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private static func encoded<Value: Encodable>(_ value: Value) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private static func movie(_ id: String, isFavorite: Bool) -> String {
        """
        {"Id": "\(id)", "Name": "Film", "Type": "Movie", "RunTimeTicks": 60000000000, "Overview": "A film.",
         "LocalTrailerCount": 0, "SpecialFeatureCount": 0,
         "UserData": {"Played": true, "IsFavorite": \(isFavorite), "PlaybackPositionTicks": 1200000000},
         "People": [{"Name": "Lead", "Type": "Actor", "Role": "Hero"}],
         "Chapters": [{"Name": "Opening", "StartPositionTicks": 0}],
         "MediaSources": [{"Id": "source-1", "Name": "Film", "Container": "mkv", "RunTimeTicks": 60000000000, "MediaStreams": [
           {"Type": "Video", "Index": 0, "Codec": "hevc", "Width": 1920, "Height": 1080},
           {"Type": "Audio", "Index": 1, "Codec": "eac3", "Language": "eng"},
           {"Type": "Audio", "Index": 2, "Codec": "eac3", "Language": "fra"}]}]}
        """
    }

    private static let episodes = """
    {"TotalRecordCount": 1, "Items": [
      {"Id": "e1", "Name": "Pilot", "Type": "Episode", "SeriesId": "S1", "ParentIndexNumber": 1, "IndexNumber": 1,
       "RunTimeTicks": 26000000000, "Overview": "It begins.", "PremiereDate": "2020-01-01T00:00:00Z",
       "ProviderIds": {"Tvdb": "777"}, "ImageTags": {"Primary": "still"},
       "UserData": {"Played": false, "IsFavorite": true, "PlaybackPositionTicks": 600000000},
       "People": [{"Name": "Lead", "Type": "Actor", "Role": "Hero"}, {"Name": "Boss", "Type": "Director"}],
       "Chapters": [{"MarkerType": "IntroStart", "StartPositionTicks": 0}, {"MarkerType": "IntroEnd", "StartPositionTicks": 300000000}],
       "MediaSources": [{"Id": "s1", "Container": "mkv", "Size": 1000, "RunTimeTicks": 26000000000, "MediaStreams": [
         {"Type": "Video", "Index": 0, "Codec": "h264", "Width": 1920, "Height": 1080}]}]}]}
    """

    private static let seasons = """
    {"TotalRecordCount": 1, "Items": [
      {"Id": "season-1", "Name": "Season 1", "Type": "Season", "SeriesId": "S1", "IndexNumber": 1, "Overview": "The first.",
       "RecursiveItemCount": 2, "ChildCount": 2, "PremiereDate": "2020-01-01T00:00:00Z", "ImageTags": {"Primary": "poster"},
       "UserData": {"Played": false, "UnplayedItemCount": 1}, "MediaSources": [],
       "People": [{"Name": "Lead", "Type": "Actor", "Role": "Hero"}], "Chapters": []}]}
    """
}

// MARK: - Stand-ins

@MainActor
private final class PageBox {
    var model: ItemDetailViewModel?
}

/// One adapter, and the reads a detail page makes through it.
///
/// `@unchecked Sendable`: the adapters hold only constants and actors.
private struct AdapterSetup: @unchecked Sendable {
    let client: any MediaServerClient
    let storagePrefix: String

    func save(_ choice: [String: Any], kind: String, id: String) throws {
        UserDefaults.standard.set(try JSONSerialization.data(withJSONObject: choice), forKey: "\(storagePrefix).\(kind).\(id)")
    }

    func write(_ method: String, _ path: String) async throws {
        _ = try await client.route(method: method, path: path, query: [:], body: nil)
    }

    /// Reads a route as the shared HTTP client does.
    func read<Value: Decodable>(_ path: String, _ query: [String: String] = [:], as type: Value.Type) async throws -> Value {
        switch try await client.answer(method: "GET", path: path, query: query, body: nil, expecting: type) {
        case .typed(let value):
            return try XCTUnwrap(value as? Value)
        case .json(let object):
            let data = try JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed])
            return try HTTPClient.makeJSONDecoder().decode(type, from: data)
        }
    }

    /// The page's reads, with the queries `VividAPI` sends.
    func requests(asksOnce: Bool) -> ItemDetailRequests {
        @Sendable func detail(_ id: String, extras: Bool, page: Bool) async throws -> ItemDetail {
            var query: [String: String] = [:]
            if extras { query["extras"] = "1" }
            if page { query["page_details"] = "1" }
            return try await read("/api/v1/catalog/items/\(id)", query, as: ItemDetail.self)
        }
        return ItemDetailRequests(
            itemDetail: { id, extras, _ in try await detail(id, extras: extras, page: false) },
            pageDetail: {
                guard asksOnce else { return nil }
                return { id, extras, _ in try await detail(id, extras: extras, page: true) }
            },
            watchDetail: { id, _ in try await read("/api/v1/watch/\(id)", as: WatchDetail.self) },
            seasons: { _, _ in throw URLError(.cannotConnectToHost) },
            episodes: { _, _, _, _ in throw URLError(.cannotConnectToHost) },
            isFavorite: { id in
                do {
                    _ = try await client.route(method: "GET", path: "/api/v1/favorites/\(id)", query: [:], body: nil)
                    return true
                } catch HTTPError.http(statusCode: 404, body: _) {
                    return false
                }
            },
            isInWatchlist: { _ in false },
            noteIntentToPlay: {}
        )
    }
}

/// Answers the pool's detail reads, numbered, once the test opens it.
private actor HeldPageServer {
    private(set) var reads = 0
    private(set) var cancelled = 0
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    nonisolated var source: MetadataRequestPool.Source {
        MetadataRequestPool.Source(
            signIn: { nil },
            itemDetail: { id, _ in try await self.read(id, page: false) },
            seasons: { _ in throw URLError(.cannotConnectToHost) },
            episodes: { _, _ in throw URLError(.cannotConnectToHost) },
            watchDetail: { _ in throw URLError(.cannotConnectToHost) },
            pageDetail: { id, _ in try await self.read(id, page: true) }
        )
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }

    nonisolated func waitForReads(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while await reads < count {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for read \(count)", file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func read(_ id: String, page: Bool) async throws -> ItemDetail {
        reads += 1
        let title = "\(page ? "page" : "plain") \(reads)"
        if !isOpen { await withCheckedContinuation { waiters.append($0) } }
        if Task.isCancelled {
            cancelled += 1
            throw CancellationError()
        }
        let details = page ? #", "pageDetails": {"isFavorite": true}"# : ""
        return try FewerDetailRequestsTests.decode(
            ItemDetail.self, #"{"contentId": "\#(id)", "type": "movie", "title": "\#(title)"\#(details)}"#)
    }
}

/// Serves the JSON set for a path's ending, logging each request.
private final class ItemServerStub: URLProtocol {
    private struct State {
        var bodies: [String: String] = [:]
        var onlyFieldsAskedFor = false
        var log: [URL] = []
    }

    private static let state = Mutex(State())
    /// What Emby and Jellyfin send on an item only when it's asked for.
    private static let optionalFields = ["People", "Chapters", "MediaSources"]

    static func serve(_ bodies: [String: String], onlyFieldsAskedFor: Bool = false) {
        state.withLock { $0 = State(bodies: bodies, onlyFieldsAskedFor: onlyFieldsAskedFor) }
    }

    static func reset() { serve([:]) }

    static func clearLog() { state.withLock { $0.log = [] } }

    static func count(ofPathsEndingIn ending: String) -> Int {
        state.withLock { $0.log.filter { $0.path.hasSuffix(ending) }.count }
    }

    /// The `Fields` of each request, split.
    static var askedFields: [[String]] { state.withLock { $0.log }.map { fields(of: $0) } }

    private static func fields(of url: URL) -> [String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return (items.first { $0.name == "Fields" }?.value ?? "").split(separator: ",").map(String.init)
    }

    private static func body(for url: URL) -> Data? {
        let (body, trims) = state.withLock { state in
            state.log.append(url)
            return (state.bodies.first { url.path.hasSuffix($0.key) }?.value, state.onlyFieldsAskedFor)
        }
        guard let body else { return nil }
        guard trims, var reply = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              let items = reply["Items"] as? [[String: Any]] else { return Data(body.utf8) }
        let asked = fields(of: url)
        reply["Items"] = items.map { item in
            item.filter { !optionalFields.contains($0.key) || asked.contains($0.key) }
        }
        return try? JSONSerialization.data(withJSONObject: reply)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let body = Self.body(for: url)
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body ?? Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
