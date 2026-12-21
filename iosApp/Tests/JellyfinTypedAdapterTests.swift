import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The typed Jellyfin answers (`JellyfinProvider+Typed.swift`) must decode
/// to the same models as the JSON routes they replace. Each test serves the
/// same Jellyfin replies to both and compares the models field for field.
final class JellyfinTypedAdapterTests: XCTestCase {
    private var session: URLSession?
    private let user = "typedparityuser"

    override func tearDown() async throws {
        // Any test that maps people leaves a save in the people store half a
        // second later; let it land so the key below can be removed.
        try await Task.sleep(for: .milliseconds(700))
        if let session {
            let prefix = JellyfinAdapter(connection: JellyfinConnection(
                serverURL: "https://media.example.test/jellyfin", token: "test-token", userID: user, identity: nil,
                sessionOverride: session
            )).storagePrefix
            UserDefaults.standard.removeObject(forKey: ProviderWatchlistStore.listKey(prefix))
            UserDefaults.standard.removeObject(forKey: ProviderWatchlistStore.changesKey(prefix))
            UserDefaults.standard.removeObject(forKey: JellyfinPeopleStore.key(prefix))
        }
        session?.invalidateAndCancel()
        session = nil
        TypedJellyfinStub.handler = nil
        try await super.tearDown()
    }

    // MARK: - Fixtures

    private static let movie = """
    {
      "Id": "1001", "Name": "The Long Cut", "Type": "Movie", "RunTimeTicks": 72345678901,
      "ProductionYear": 2024, "Overview": "A film.", "OfficialRating": "M", "Genres": ["Drama"],
      "CommunityRating": 7.4, "CriticRating": 88, "PremiereDate": "2024-03-01T00:00:00.0000000Z",
      "DateCreated": "2025-01-02T03:04:05.0000000Z", "SortName": "Long Cut",
      "UserData": {"Played": false, "IsFavorite": true, "PlaybackPositionTicks": 1234567890},
      "ProviderIds": {"Imdb": "tt0001", "Tmdb": "42", "Tvdb": null},
      "ImageTags": {"Primary": "p-tag", "Logo": "l-tag"}, "BackdropImageTags": ["b-tag"],
      "Studios": [{"Name": "Studio A"}],
      "People": [
        {"Name": "Lead Actor", "Id": "5001", "Role": "Hero", "Type": "Actor", "PrimaryImageTag": "face"},
        {"Name": "The Director", "Id": "5003", "Type": "Director", "PrimaryImageTag": "dir"},
        {"Name": "Credited Writer", "Id": "5004", "Role": "Screenplay", "Type": "Writer"},
        {"Name": "Null Role", "Id": "5005", "Role": null, "Type": "Producer"},
        {"Name": "No ID", "Type": "Composer"}
      ],
      "Chapters": [{"Name": "Opening", "StartPositionTicks": 0}, {"StartPositionTicks": 600000000}],
      "MediaSources": [
        {
          "Id": "a1b2c3", "Name": "The Long Cut", "Path": "/movies/The Long Cut (2020)/The Long Cut (2020).mkv", "Container": "mkv", "Size": 64000000000, "Bitrate": 48000000,
          "RunTimeTicks": 72345678901, "DefaultAudioStreamIndex": 1,
          "MediaStreams": [
            {"Type": "Video", "Index": 0, "Codec": "hevc", "Width": 3840, "Height": 2160, "VideoRange": "HDR",
             "VideoRangeType": "DOVIWithHDR10", "DvProfile": 8, "DvBlSignalCompatibilityId": 1,
             "Hdr10PlusPresentFlag": false, "DisplayTitle": "4K DoVi"},
            {"Type": "Audio", "Index": 1, "Codec": "truehd", "Language": "eng", "DisplayTitle": "TrueHD",
             "IsDefault": true, "Channels": 8, "ChannelLayout": "7.1", "SampleRate": 48000},
            {"Type": "Subtitle", "Index": 2, "Codec": "subrip", "Language": "eng", "IsForced": true},
            {"Type": "Subtitle", "Codec": "ass", "IsExternal": true, "Title": "Signs"}
          ]
        },
        {"Id": "d4e5f6", "Name": "1080p", "Path": "/movies/The Long Cut (2020) - Theatrical.mkv",
         "RunTimeTicks": 60000000000, "MediaStreams": [
          {"Type": "Video", "Index": 0, "Codec": "h264", "Width": 1920, "Height": 1040, "DvProfile": "8"}
        ]}
      ]
    }
    """

    private static let episode = """
    {
      "Id": "2001", "Name": "Pilot", "Type": "Episode", "RunTimeTicks": 26000000000, "SeriesId": "S1",
      "SeriesName": "The Show", "SeriesPrimaryImageTag": "series-tag", "ParentIndexNumber": 1, "IndexNumber": 1,
      "ImageTags": {"Primary": "still-tag"}, "ParentBackdropItemId": "S1", "ParentBackdropImageTags": ["series-backdrop"],
      "UserData": {"Played": true},
      "MediaSources": [{"Id": "e1", "Container": "mkv", "Size": 1000, "MediaStreams": []}]
    }
    """

    private static let secondEpisode = """
    {"Id": "2002", "Name": "Second", "Type": "Episode", "SeriesId": "S1", "ParentIndexNumber": 1, "IndexNumber": 2,
     "SeriesPrimaryImageTag": ""}
    """

    /// Another version of episode 1, which a season's resume point is in.
    private static let resumeVersion = """
    {"Id": "2005", "Name": "Pilot (Director's Cut)", "Type": "Episode", "SeriesId": "S1", "ParentIndexNumber": 1,
     "IndexNumber": 1, "UserData": {"PlaybackPositionTicks": 50000000}}
    """

    private static let season = """
    {"Id": "3001", "Name": "Season Two", "Type": "Season", "IndexNumber": 2, "SeriesId": "S1",
     "RecursiveItemCount": 10, "ChildCount": 8, "UserData": {"Played": false, "UnplayedItemCount": 4}}
    """

    private static let seasonWithoutSeries = """
    {"Id": "3002", "Name": "Loose Season", "Type": "Season", "IndexNumber": 0, "RecursiveItemCount": 3,
     "UserData": {"Played": true}}
    """

    private static let series = """
    {"Id": "4001", "Name": "The Show", "Type": "Series", "Status": "Ended", "EndDate": "2026-01-01T00:00:00Z",
     "Genres": null, "ProviderIds": {"Tmdb": 99}, "UserData": []}
    """

    private static func page(_ rows: [String], total: Int) -> String {
        "{\"Items\": [\(rows.joined(separator: ","))], \"TotalRecordCount\": \(total)}"
    }

    /// The fixture Jellyfin reply for a request.
    private static func fixture(_ request: URLRequest) -> (Int, String) {
        let path = request.url!.path
        let query = Dictionary(
            (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        ) { _, last in last }
        if path.hasSuffix("/Items/1001") { return (200, movie) }
        if path.hasSuffix("/Items/2001") { return (200, episode) }
        if path.hasSuffix("/Items/2005") { return (200, resumeVersion) }
        if path.hasSuffix("/Items/3001") { return (200, season) }
        if path.hasSuffix("/Items/3002") { return (200, seasonWithoutSeries) }
        if path.hasSuffix("/Items/4001") { return (200, series) }
        if path.hasSuffix("/Items") { return (200, page([movie, episode, series, season], total: 9)) }
        if path.hasSuffix("/Shows/S1/Episodes") {
            if query["Fields"] == "MediaSourceCount" {
                // Season two's grouped rows: two episodes with two versions each.
                return (200, page([
                    "{\"Id\": \"g1\", \"ParentIndexNumber\": 2, \"MediaSourceCount\": 2, \"UserData\": {\"Played\": true}}",
                    "{\"Id\": \"g2\", \"ParentIndexNumber\": 2, \"MediaSourceCount\": 2}",
                ], total: 2))
            }
            return (200, page([episode, secondEpisode], total: 2))
        }
        return (404, "{}")
    }

    // MARK: - Harness

    private func adapter(_ handler: @escaping (URLRequest) -> (Int, String) = JellyfinTypedAdapterTests.fixture) -> JellyfinAdapter {
        TypedJellyfinStub.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TypedJellyfinStub.self]
        let session = URLSession(configuration: configuration)
        self.session = session
        return JellyfinAdapter(connection: JellyfinConnection(
            serverURL: "https://media.example.test/jellyfin", token: "test-token", userID: user, identity: nil,
            sessionOverride: session
        ))
    }

    private func legacy<T: Decodable>(_ adapter: JellyfinAdapter, _ path: String, _ query: [String: String], as _: T.Type) async throws -> T {
        let object = try await adapter.route(method: "GET", path: path, query: query, body: nil)
        return try HTTPClient.makeJSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed]))
    }

    /// The typed answer's model, decoding a `json` answer as the shared
    /// client would.
    private func answered<T: Decodable>(_ adapter: JellyfinAdapter, _ path: String, _ query: [String: String], as _: T.Type) async throws -> (T, typed: Bool)? {
        switch try await adapter.typedAnswer(method: "GET", path: path, query: query, expecting: T.self) {
        case .typed(let value)?:
            return (value as? T).map { ($0, true) }
        case .json(let object)?:
            let data = try JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed])
            return (try HTTPClient.makeJSONDecoder().decode(T.self, from: data), false)
        case nil:
            return nil
        }
    }

    private func encoded<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    @discardableResult
    private func assertSameModel<T: Codable>(
        _ adapter: JellyfinAdapter, _ path: String, query: [String: String] = [:], as type: T.Type,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws -> (T, typed: Bool)? {
        let expected = try await legacy(adapter, path, query, as: type)
        let actual = try await answered(adapter, path, query, as: type)
        let answer = try XCTUnwrap(actual, "no typed answer for \(path)", file: file, line: line)
        XCTAssertEqual(try encoded(answer.0), try encoded(expected), path, file: file, line: line)
        return answer
    }

    // MARK: - Parity

    func testMixedCatalogueUsesOnlyServerStudioNames() async throws {
        let series = #"{"Id":"4001","Name":"Show","Type":"Series","Studios":[{"Name":"Studio B"},{"Id":"9"}]}"#
        let unnamed = #"{"Id":"4002","Name":"Other","Type":"Series"}"#
        let adapter = adapter { request in
            let fields = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(fields.first { $0.name == "IncludeItemTypes" }?.value, "Movie,Series")
            XCTAssertTrue(fields.first { $0.name == "Fields" }?.value?.split(separator: ",").contains("Studios") == true)
            return (200, Self.page([Self.movie, series, unnamed], total: 3))
        }
        let query = CatalogQueryBuilder.build(.none, libraryId: nil, mediaType: .mixed, offset: 0, limit: 32, provider: .jellyfin)
        let path = "/api/v1/catalog"
        try await assertSameModel(adapter, path, query: query, as: CatalogResponse.self)
        let page = try await legacy(adapter, path, query, as: CatalogResponse.self)
        XCTAssertEqual(page.items.map(\.type), ["movie", "series", "series"])
        XCTAssertEqual(page.items.map(\.studios), [["Studio A"], ["Studio B"], nil])
        XCTAssertTrue(page.items.allSatisfy { $0.networks == nil })
    }

    func testOnlyExplicitOriginalLanguageReachesCatalogueAndDetail() async throws {
        // The movie has English audio and a Spanish metadata preference.
        let unknown = Self.movie.replacingOccurrences(of: #""ProductionYear": 2024"#, with: #""PreferredMetadataLanguage": "es""#)
        let explicit = unknown.replacingOccurrences(of: #""Id": "1001""#, with: #""Id": "1002", "OriginalLanguage": "fr""#)
        let adapter = adapter { request in
            let path = request.url!.path
            if path.hasSuffix("/Items/1001") { return (200, unknown) }
            if path.hasSuffix("/Items/1002") { return (200, explicit) }
            return (200, Self.page([unknown, explicit], total: 2))
        }
        let catalogue = "/api/v1/catalog"
        try await assertSameModel(adapter, catalogue, as: CatalogResponse.self)
        let page = try await legacy(adapter, catalogue, [:], as: CatalogResponse.self)
        XCTAssertEqual(page.items.map(\.originalLanguage), [nil, "fr"])
        for row in page.items {
            let path = catalogue + "/items/" + row.contentId
            try await assertSameModel(adapter, path, as: ItemDetail.self)
            let detail = try await legacy(adapter, path, [:], as: ItemDetail.self)
            XCTAssertEqual(detail.originalLanguage, row.originalLanguage)
        }
    }

    func testItemDetailMatchesTheJSONRoute() async throws {
        let adapter = adapter()
        UserDefaults.standard.set(["2001"], forKey: ProviderWatchlistStore.listKey(adapter.storagePrefix))
        for id in ["1001", "2001", "3002", "4001"] {
            let answer = try await assertSameModel(adapter, "/api/v1/catalog/items/\(id)", as: ItemDetail.self)
            XCTAssertEqual(answer?.typed, true, id)
        }
    }

    func testMovieListsSkipEditionsButDetailReadsThePathOnBothRoutes() async throws {
        let adapter = adapter()
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Self.movie.utf8)) as? [String: Any])
        let row = try XCTUnwrap(adapter.convert([raw]).first)
        let source = try XCTUnwrap((row["versions"] as? [[String: Any]])?.last)
        XCTAssertNil(source["editionRaw"])
        XCTAssertNil(source["editionKey"])

        let page = try await adapter.typedItems()
        let file = try XCTUnwrap(page.items.first?.versions.last)
        XCTAssertNil(file.editionRaw)
        XCTAssertNil(file.editionKey)
        let answer = try await assertSameModel(adapter, "/api/v1/catalog/items/1001", as: ItemDetail.self)
        XCTAssertEqual(answer?.typed, true)
        let detail = try XCTUnwrap(answer?.0)
        XCTAssertEqual(detail.versions?.last?.fileId, file.fileId)
        XCTAssertEqual(detail.versions?.last?.editionRaw, "Theatrical")
        XCTAssertEqual(detail.versions?.last?.editionKey, "theatrical")
    }

    func testTheMovieDetailCarriesCrewRouteIDsAndRanges() async throws {
        let adapter = adapter()
        let answer = try await answered(adapter, "/api/v1/catalog/items/1001", [:], as: ItemDetail.self)
        let detail = try XCTUnwrap(answer?.0)
        XCTAssertEqual(detail.cast?.first?.personId, String(JellyfinAdapter.numberID("5001")))
        XCTAssertEqual(detail.crew?.map(\.name), ["The Director", "Credited Writer", "Null Role", "No ID"])
        // A sent role is the job, even when it's null; otherwise the type.
        XCTAssertEqual(detail.crew?.map(\.job), ["Director", "Screenplay", nil, "Composer"])
        XCTAssertNil(detail.crew?.last?.personId)
        // The cast member's route ID round-trips to Jellyfin's own ID.
        XCTAssertEqual(try adapter.nativePersonID(String(JellyfinAdapter.numberID("5001"))), "5001")
        let video = try XCTUnwrap(detail.versions?.first?.videoTracks?.first)
        XCTAssertEqual(video.videoRangeType, "DOVIWithHDR10")
        XCTAssertEqual(video.dvProfile, 8)
        XCTAssertEqual(video.hdr10Plus, false)
        XCTAssertNil(detail.versions?.last?.videoTracks?.first?.dvProfile)
        XCTAssertEqual(detail.versions?.last?.chapters?.count, 2)
        XCTAssertNil(detail.versions?.first?.intro)
        // A title ending in "Cut" isn't an edition.
        XCTAssertNil(detail.versions?.first?.editionKey)
    }

    func testASeasonThatCountsVersionsIsRecountedByTheJSONRoute() async throws {
        let adapter = adapter()
        let answer = try await assertSameModel(adapter, "/api/v1/catalog/items/3001", as: ItemDetail.self)
        XCTAssertEqual(answer?.typed, false)
        XCTAssertEqual(answer?.0.episodeCount, 2)
    }

    func testCatalogueRoutesMatchTheJSONRoute() async throws {
        let adapter = adapter()
        UserDefaults.standard.set(["1001"], forKey: ProviderWatchlistStore.listKey(adapter.storagePrefix))
        let routes: [(String, [String: String])] = [
            ("/api/v1/catalog", [:]),
            ("/api/v1/catalog", ["type": "series", "offset": "8", "limit": "4", "order": "desc"]),
            ("/api/v1/catalog", ["collection_id": "c0ffee", "offset": "0"]),
            ("/api/v1/catalog", ["jellyfin_watch_status": "unwatched", "name_prefix": "T"]),
            ("/api/v1/favorites", ["offset": "0", "limit": "20"]),
            ("/api/v1/watchlist", [:]),
        ]
        for (path, query) in routes {
            try await assertSameModel(adapter, path, query: query, as: CatalogResponse.self)
        }
    }

    func testAnEmptyWatchlistMatchesTheJSONRoute() async throws {
        try await assertSameModel(adapter(), "/api/v1/watchlist", as: CatalogResponse.self)
    }

    func testEpisodesMatchTheJSONRouteWithAndWithoutAResumeVersion() async throws {
        let adapter = adapter()
        let path = "/api/v1/catalog/series/S1/seasons/1/episodes"
        try await assertSameModel(adapter, path, as: EpisodesResponse.self)
        let resumed = try await assertSameModel(adapter, path, query: ["resume_episode_id": "2005"], as: EpisodesResponse.self)
        XCTAssertEqual(resumed?.0.episodes.map(\.contentId), ["2005", "2002"])
        // A deleted resume version leaves the season as it is.
        let missing = try await assertSameModel(adapter, path, query: ["resume_episode_id": "2099"], as: EpisodesResponse.self)
        XCTAssertEqual(missing?.0.episodes.map(\.contentId), ["2001", "2002"])
    }

    func testAResumeVersionFromAnotherSeasonFailsOnBothPaths() async throws {
        let adapter = adapter()
        let path = "/api/v1/catalog/series/S1/seasons/2/episodes"
        do {
            _ = try await adapter.route(method: "GET", path: path, query: ["resume_episode_id": "2005"], body: nil)
            XCTFail("expected the JSON route to refuse it")
        } catch JellyfinError.invalidResponse {}
        do {
            _ = try await adapter.typedAnswer(method: "GET", path: path, query: ["resume_episode_id": "2005"], expecting: EpisodesResponse.self)
            XCTFail("expected the typed answer to refuse it")
        } catch JellyfinError.invalidResponse {}
    }

    func testTheTypedRoutesSendTheSameRequests() async throws {
        let log = TypedAdapterRequestLog()
        let adapter = adapter { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            let query = (components.queryItems ?? []).map { "\($0.name)=\($0.value ?? "")" }.sorted().joined(separator: "&")
            log.append("\(request.httpMethod ?? "GET") \(components.path)?\(query)")
            return Self.fixture(request)
        }
        let routes: [(String, [String: String], Any.Type)] = [
            ("/api/v1/catalog/items/1001", [:], ItemDetail.self),
            // The season recount reuses the reply it already read.
            ("/api/v1/catalog/items/3001", [:], ItemDetail.self),
            ("/api/v1/catalog", ["type": "movie", "offset": "2"], CatalogResponse.self),
            ("/api/v1/catalog/series/S1/seasons/1/episodes", [:], EpisodesResponse.self),
        ]
        for (path, query, type) in routes {
            _ = log.take()
            _ = try await adapter.route(method: "GET", path: path, query: query, body: nil)
            let viaJSON = log.take()
            _ = try await adapter.typedAnswer(method: "GET", path: path, query: query, expecting: type)
            XCTAssertEqual(log.take(), viaJSON, path)
            XCTAssertFalse(viaJSON.isEmpty, path)
        }
        // The resume version is read alongside the page, so only the set
        // of requests is fixed.
        let path = "/api/v1/catalog/series/S1/seasons/1/episodes"
        _ = log.take()
        _ = try await adapter.route(method: "GET", path: path, query: ["resume_episode_id": "2005"], body: nil)
        let viaJSON = log.take().sorted()
        _ = try await adapter.typedAnswer(method: "GET", path: path, query: ["resume_episode_id": "2005"], expecting: EpisodesResponse.self)
        XCTAssertEqual(log.take().sorted(), viaJSON)
    }

    // MARK: - Routes the typed answers leave alone

    func testRoutesWithoutATypedMappingFallBackToJSON() async throws {
        let adapter = adapter()
        let unmapped: [(String, String, [String: String], Any.Type)] = [
            ("GET", "/api/v1/catalog/items/1001", ["extras": "1"], ItemDetail.self),
            ("DELETE", "/api/v1/catalog/items/1001", [:], ItemDetail.self),
            ("GET", "/api/v1/catalog", [:], BrowseItem.self),
            ("GET", "/api/v1/catalog/series/S1/seasons", [:], SeasonsResponse.self),
            ("GET", "/api/v1/catalog/items/2001/files", [:], EpisodeFilesResponse.self),
            ("GET", "/api/v1/home/sections", [:], CatalogResponse.self),
        ]
        for (method, path, query, type) in unmapped {
            let answer = try await adapter.typedAnswer(method: method, path: path, query: query, expecting: type)
            XCTAssertNil(answer, "\(method) \(path)")
        }
    }

    func testAnEpisodeRowWithoutNumbersFailsAsTheJSONDecodeDoes() async throws {
        let adapter = adapter { request in
            request.url!.path.hasSuffix("/Episodes")
                ? (200, "{\"Items\": [{\"Id\": \"9\", \"Name\": \"Stray\", \"Type\": \"Movie\"}]}")
                : (404, "{}")
        }
        let path = "/api/v1/catalog/series/S1/seasons/1/episodes"
        do {
            _ = try await legacy(adapter, path, [:], as: EpisodesResponse.self)
            XCTFail("expected the JSON decode to fail")
        } catch is DecodingError {}
        do {
            _ = try await adapter.typedAnswer(method: "GET", path: path, query: [:], expecting: EpisodesResponse.self)
            XCTFail("expected the typed answer to fail")
        } catch HTTPError.decodingFailed(let type, _) {
            XCTAssertEqual(type, "EpisodesResponse")
        }
    }

    /// The one intended difference: a field of the wrong type reads as nil
    /// instead of failing the whole reply's decode.
    func testAFractionalCriticRatingNoLongerFailsTheDetail() async throws {
        let adapter = adapter { _ in (200, "{\"Id\": \"9\", \"Name\": \"Odd\", \"Type\": \"Movie\", \"CriticRating\": 87.5}") }
        do {
            _ = try await legacy(adapter, "/api/v1/catalog/items/9", [:], as: ItemDetail.self)
            XCTFail("the JSON route's decode refuses a fractional critic rating")
        } catch is DecodingError {}
        let detail = try await answered(adapter, "/api/v1/catalog/items/9", [:], as: ItemDetail.self)?.0
        XCTAssertEqual(detail?.title, "Odd")
        XCTAssertNil(detail?.ratingRtCritic)
    }

    func testRepliesThatArentObjectsFailAsTheJSONRouteDoes() throws {
        XCTAssertThrowsError(try JellyfinAdapter.decodeDTO(Data("\"text\"".utf8), as: JellyfinItemDTO.self))
        XCTAssertThrowsError(try JellyfinAdapter.decodeDTO(Data("[]".utf8), as: JellyfinItemDTO.self)) { error in
            guard case JellyfinError.invalidResponse = error else { return XCTFail("got \(error)") }
        }
        XCTAssertNil(try JellyfinAdapter.decodeDTO(Data(), as: JellyfinItemDTO.self).id)
    }
}

/// Serves each request's body from the test's handler, as raw JSON text.
private final class TypedJellyfinStub: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedHandler: ((URLRequest) -> (Int, String))?
    static var handler: ((URLRequest) -> (Int, String))? {
        get { lock.lock(); defer { lock.unlock() }; return storedHandler }
        set { lock.lock(); defer { lock.unlock() }; storedHandler = newValue }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let (status, body) = handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
