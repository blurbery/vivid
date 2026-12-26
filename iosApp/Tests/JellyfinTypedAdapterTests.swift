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
    private static let user = "typedparityuser"
    /// Where the people store saves for each adapter a test made. Only one
    /// test runs at a time.
    nonisolated(unsafe) private static var peopleKeys = Set<String>()

    override func tearDown() async throws {
        if let session {
            let prefix = JellyfinAdapter(connection: JellyfinConnection(
                serverURL: "https://media.example.test/jellyfin", token: "test-token", userID: Self.user, identity: nil,
                sessionOverride: session
            )).storagePrefix
            UserDefaults.standard.removeObject(forKey: ProviderWatchlistStore.listKey(prefix))
            UserDefaults.standard.removeObject(forKey: ProviderWatchlistStore.changesKey(prefix))
        }
        session?.invalidateAndCancel()
        session = nil
        TypedJellyfinStub.handler = nil
        try await super.tearDown()
    }

    /// Any test that maps people leaves a save in the people store half a
    /// second later, on the main queue. One wait after the last test lets them
    /// all land, for every server address a test used, before they're removed.
    override class func tearDown() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.7))
        for key in peopleKeys { UserDefaults.standard.removeObject(forKey: key) }
        peopleKeys = []
        super.tearDown()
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
        {"Name": "Guest", "Id": "5010", "Role": "Visitor", "Type": "GuestStar", "PrimaryImageTag": "guest"},
        {"Name": "Lead Actor", "Id": "5001", "Role": "Hero", "Type": "Actor", "PrimaryImageTag": "face"},
        {"Name": "The Director", "Id": "5003", "Type": "Director", "Role": "   ", "PrimaryImageTag": "dir"},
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
     "ChildCount": 5, "RecursiveItemCount": 62, "Genres": null, "ProviderIds": {"Tmdb": 99}, "UserData": []}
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
            let special = #"{"Id":"special","Name":"Extra","Type":"Episode","ParentIndexNumber":0,"IndexNumber":1}"#
            return (200, page([special, episode, secondEpisode], total: 3))
        }
        return (404, "{}")
    }

    // MARK: - Harness

    private func adapter(
        serverURL: String = "https://media.example.test/jellyfin",
        _ handler: @escaping (URLRequest) -> (Int, String) = JellyfinTypedAdapterTests.fixture
    ) -> JellyfinAdapter {
        TypedJellyfinStub.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TypedJellyfinStub.self]
        let session = URLSession(configuration: configuration)
        self.session = session
        let adapter = JellyfinAdapter(connection: JellyfinConnection(
            serverURL: serverURL, token: "test-token", userID: Self.user, identity: nil,
            sessionOverride: session
        ))
        Self.peopleKeys.insert(JellyfinPeopleStore.key(adapter.storagePrefix))
        return adapter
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

    func testSeriesCountsAndStatus() async throws {
        let detail = try await legacy(adapter(), "/api/v1/catalog/items/4001", [:], as: ItemDetail.self)
        XCTAssertEqual(detail.seasonCount, 5)
        XCTAssertEqual(detail.episodeCount, 62)
        XCTAssertEqual(detail.status, "available")
        #if !os(tvOS)
        XCTAssertEqual(MobileHeroRules.eyebrow(detail), String(localized: "Complete Series"))
        #endif
    }

    func testBooleanRatingsAndCountsAndNegativeTotalsAreAbsentOnBothPaths() throws {
        let adapter = adapter()
        let series = #"{"Id":"1","Name":"Show","Type":"Series","CommunityRating":true,"CriticRating":true,"SeasonCount":-1,"ChildCount":-1}"#
        let data = Data(series.utf8)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let detail = try adapter.mapped(JellyfinAdapter.decodeDTO(data), watchlist: []).itemDetail
        let json = try JellyfinAdapter.decode(adapter.item(raw), as: ItemDetail.self)
        XCTAssertEqual(try encoded(detail), try encoded(json))
        XCTAssertNil(detail.ratingRtCritic)
        XCTAssertNil(detail.ratingTmdb)
        XCTAssertNil(detail.seasonCount)
        XCTAssertNil(detail.episodeCount)

        let season = #"{"Id":"2","Type":"Season","Name":"Two","IndexNumber":2,"ChildCount":10,"UserData":{"UnplayedItemCount":true}}"#
        let seasonData = Data(season.utf8)
        let row = try XCTUnwrap(JSONSerialization.jsonObject(with: seasonData) as? [String: Any])
        let mapped = try adapter.mapped(JellyfinAdapter.decodeDTO(seasonData), watchlist: [])
        let typed = try XCTUnwrap(mapped.season)
        let decoded = try JellyfinAdapter.decode(adapter.item(row), as: Season.self)
        XCTAssertEqual(try encoded(typed), try encoded(decoded))
        XCTAssertNil(typed.userData?.unplayedCount)
        XCTAssertNil(typed.userData?.watchedCount)
    }

    func testSeasonProgressBoundsOnBothPaths() throws {
        let adapter = adapter()
        let cases: [(Int?, Int, Int?, Int?)] = [
            (10, 4, 6, 4), (10, Int.min, 10, 0), (10, Int.max, nil, nil),
            (10, 10, nil, nil), (nil, 3, nil, nil), (0, 0, 0, 0)
        ]
        for (total, remaining, watched, unplayed) in cases {
            var raw: [String: Any] = ["Type": "Season", "Id": "42", "Name": "Two", "IndexNumber": 2,
                                      "UserData": ["Played": false, "UnplayedItemCount": remaining]]
            raw["ChildCount"] = total
            let data = try JSONSerialization.data(withJSONObject: raw)
            let mapped = try adapter.mapped(JellyfinAdapter.decodeDTO(data), watchlist: [])
            let season = try XCTUnwrap(mapped.season)
            let json = try JellyfinAdapter.decode(adapter.item(raw), as: Season.self)
            XCTAssertEqual(try encoded(season), try encoded(json))
            XCTAssertEqual(season.userData?.watchedCount, watched)
            XCTAssertEqual(season.userData?.unplayedCount, unplayed)
            for result in [season, json] {
                if watched == nil {
                    XCTAssertTrue(TraktWatchlistPolicy.seriesStarted([result.userData]))
                }
                if total == 0 {
                    XCTAssertNil(EpisodeSpoilerPolicy.currentPosition(seasons: [result], pages: [:]))
                }
            }
        }
    }

    func testGroupedSeasonWithAStartedEpisodeStaysOnTheWatchlist() throws {
        let raw = JellyfinAdapter.countingGroupedVersions(
            ["contentId": "42", "seasonNumber": 2], seasonNumber: 2,
            episodes: [["ParentIndexNumber": 2, "MediaSourceCount": 2,
                        "UserData": ["Played": false, "PlaybackPositionTicks": 100000000]]]
        )
        let season = try JellyfinAdapter.decode(raw, as: Season.self)
        XCTAssertEqual(season.episodeCount, 1)
        XCTAssertNil(season.userData?.watchedCount)
        XCTAssertNil(season.userData?.unplayedCount)
        XCTAssertTrue(TraktWatchlistPolicy.seriesStarted([season.userData]))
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
        XCTAssertEqual(detail.cast?.map(\.name), ["Lead Actor", "Guest"])
        XCTAssertEqual(detail.cast?.last?.character, "Visitor")
        XCTAssertEqual(detail.cast?.last?.personId, String(JellyfinAdapter.numberID("5010")))
        XCTAssertEqual(detail.cast?.first?.personId, String(JellyfinAdapter.numberID("5001")))
        XCTAssertEqual(detail.crew?.map(\.name), ["The Director", "Credited Writer", "Null Role", "No ID"])
        // A blank role uses the type. An explicit null still leaves the job unset.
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
            ("/api/v1/watchlist", [:]),
        ]
        for (path, query) in routes {
            try await assertSameModel(adapter, path, query: query, as: CatalogResponse.self)
        }
    }

    private func olderServer(_ handler: @escaping (URLRequest) -> (Int, String)) -> JellyfinAdapter {
        adapter { request in
            if request.url!.path.hasSuffix("/System/Info/Public") { return (200, #"{"Version":"10.11.6"}"#) }
            return handler(request)
        }
    }

    func testInProgressUsesNativeSeriesFilteringFromJellyfin12() async throws {
        for version in ["12.0", "12.2.0", "10.11.6", ""] {
            let log = TypedAdapterRequestLog()
            let native = version.hasPrefix("12.")
            let adapter = adapter(serverURL: "https://\(UUID().uuidString).example.test") { request in
                log.append(request.url!.lastPathComponent)
                if request.url!.path.hasSuffix("/System/Info/Public") {
                    return version.isEmpty ? (404, "{}") : (200, #"{"Version":"\#(version)"}"#)
                }
                if native {
                    let fields = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                    XCTAssertEqual(fields.first { $0.name == "IncludeItemTypes" }?.value, "Movie,Series")
                    XCTAssertEqual(fields.first { $0.name == "Filters" }?.value, "IsResumable")
                    return (200, Self.page([Self.series], total: 1))
                }
                return (200, Self.page([#"{"SeriesId":"4001"}"#], total: 1))
            }
            defer { session?.invalidateAndCancel() }
            var input = ["type": "series", "jellyfin_watch_status": "inProgress"]
            for offset in ["0", "60"] {
                input["offset"] = offset
                let query = try await adapter.catalogQuery(input)
                XCTAssertEqual(query?["Filters"], native ? "IsResumable" : nil)
                XCTAssertEqual(query?["Ids"], native ? nil : "4001")
            }
            XCTAssertEqual(log.take(), native ? ["Public"] : ["Public", "Items"])
            if native {
                let query = ["jellyfin_watch_status": "inProgress"]
                let result = try await assertSameModel(adapter, "/api/v1/catalog", query: query, as: CatalogResponse.self)
                XCTAssertEqual(result?.0.items.map(\.contentId), ["4001"])
                XCTAssertEqual(log.take(), ["Items", "Items"], "Both routes reuse the cached version")
            }
        }
    }

    func testInProgressSeriesResolveBeforeCataloguePaging() async throws {
        let adapter = olderServer { request in
            if request.url!.path.hasSuffix("/UserViews") {
                return (200, Self.page([#"{"Id":"17"}"#], total: 1))
            }
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(query["ParentId"], "17")
            XCTAssertEqual(query["Recursive"], "true")
            if query["IncludeItemTypes"] == "Episode" {
                XCTAssertEqual(query["Filters"], "IsResumable")
                XCTAssertNil(query["Genres"])
                switch query["StartIndex"] {
                case "0": return (200, Self.page([#"{"SeriesId":"4001"}"#, #"{"SeriesId":"4001"}"#], total: 3))
                case "2": return (200, Self.page([#"{"SeriesId":"4002"}"#], total: 3))
                default: return (400, "{}")
                }
            }
            XCTAssertEqual(query["IncludeItemTypes"], "Series")
            XCTAssertEqual(query["Ids"], "4001,4002")
            XCTAssertNil(query["Filters"])
            XCTAssertEqual(query["Genres"], "Drama")
            XCTAssertEqual(query["SortBy"], "ProductionYear")
            XCTAssertEqual(query["SortOrder"], "Descending")
            XCTAssertEqual(query["StartIndex"], "1")
            XCTAssertEqual(query["Limit"], "1")
            return (200, Self.page([Self.series], total: 2))
        }
        let input = ["library_id": "17", "type": "series", "jellyfin_watch_status": "inProgress",
                     "genre": "Drama", "sort": "year", "order": "desc", "offset": "1", "limit": "1"]
        let result = try await assertSameModel(adapter, "/api/v1/catalog", query: input, as: CatalogResponse.self)
        XCTAssertEqual(result?.0.total, 2)
        XCTAssertEqual(result?.0.hasMore, false)
        XCTAssertEqual(result?.0.items.map(\.contentId), ["4001"])
    }

    func testInProgressKeepsMixedMoviesAndNeverSendsAnEmptyIDFilter() async throws {
        let adapter = olderServer { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            let types = query.first { $0.name == "IncludeItemTypes" }?.value
            if types == "Movie,Episode" {
                return (200, Self.page([#"{"Type":"Movie","Id":"1"}"#, #"{"Type":"Episode","SeriesId":"2"}"#], total: 2))
            }
            XCTAssertEqual(types, "Episode")
            return (200, Self.page([], total: 0))
        }
        let mixed = try await adapter.catalogQuery(["jellyfin_watch_status": "inProgress"])
        XCTAssertEqual(mixed?["Ids"], "1,2")
        let input = ["type": "series", "jellyfin_watch_status": "inProgress"]
        let result = try await assertSameModel(adapter, "/api/v1/catalog", query: input, as: CatalogResponse.self)
        XCTAssertEqual(result?.0.total, 0)
        XCTAssertEqual(result?.0.hasMore, false)
    }

    func testInProgressWatchlistIntersectsTitlesAndSkipsEmptyWatchlists() async throws {
        let log = TypedAdapterRequestLog()
        let adapter = olderServer { request in
            log.append(request.url!.path)
            return (200, Self.page([#"{"SeriesId":"2"}"#, #"{"SeriesId":"3"}"#], total: 2))
        }
        let key = ProviderWatchlistStore.listKey(adapter.storagePrefix)
        let input = ["source": "watchlist", "type": "series", "jellyfin_watch_status": "inProgress"]
        UserDefaults.standard.set([String](), forKey: key)
        var empty = input
        empty["library_id"] = "17"
        let noList = try await adapter.catalogQuery(empty)
        XCTAssertNil(noList)
        XCTAssertTrue(log.take().isEmpty)

        UserDefaults.standard.set(["1", "2"], forKey: key)
        let intersection = try await adapter.catalogQuery(input)
        XCTAssertEqual(intersection?["Ids"], "2")
        XCTAssertNil(intersection?["Filters"])
        UserDefaults.standard.set(["1"], forKey: key)
        let noMatches = try await adapter.catalogQuery(input)
        XCTAssertNil(noMatches)
    }

    func testInProgressMovieQueriesNeverLookUpEpisodes() async throws {
        let log = TypedAdapterRequestLog()
        let adapter = adapter { request in
            log.append(request.url!.lastPathComponent)
            return (200, Self.page([#"{"Id":"17","CollectionType":"movies"}"#], total: 1))
        }
        let movies = try await adapter.catalogQuery(["type": "movie", "jellyfin_watch_status": "inProgress"])
        XCTAssertTrue(log.take().isEmpty)
        let mobile = try await adapter.catalogQuery(["library_id": "17", "jellyfin_watch_status": "inProgress"])
        XCTAssertEqual(log.take(), ["UserViews"])
        for query in [movies, mobile] {
            XCTAssertEqual(query?["IncludeItemTypes"], "Movie")
            XCTAssertEqual(query?["Filters"], "IsResumable")
            XCTAssertNil(query?["Ids"])
        }
    }

    /// Before Jellyfin 12, a series counts as watched by its episodes only
    /// when Series is the one type asked for, and mobile Browse names none.
    func testWatchedFiltersAskForTheLibrarysOwnType() async throws {
        for (collection, type) in [("tvshows", "Series"), ("movies", "Movie"), ("", "Movie,Series")] {
            let adapter = adapter { _ in (200, Self.page([#"{"Id":"17","CollectionType":"\#(collection)"}"#], total: 1)) }
            defer { session?.invalidateAndCancel() }
            for (status, played) in [("watched", "true"), ("unwatched", "false")] {
                let query = try await adapter.catalogQuery(["library_id": "17", "jellyfin_watch_status": status])
                XCTAssertEqual(query?["IncludeItemTypes"], type, "\(collection) \(status)")
                XCTAssertEqual(query?["IsPlayed"], played)
            }
            let all = try await adapter.catalogQuery(["library_id": "17"])
            XCTAssertEqual(all?["IncludeItemTypes"], "Movie,Series", "Only a watch status needs the one type")
        }
    }

    func testFavouritesListSeasonsAndEpisodesToo() async throws {
        let adapter = adapter()
        let every = try await adapter.catalogQuery(["source": "favorites"])
        XCTAssertEqual(every?["IncludeItemTypes"], "Movie,Series,Season,Episode")
        XCTAssertEqual(every?["Filters"], "IsFavorite")
        let movies = try await adapter.catalogQuery(["source": "favorites", "type": "movie"])
        XCTAssertEqual(movies?["IncludeItemTypes"], "Movie")
    }

    func testAFavouriteEpisodeReadsAsItDoesInAPlaylist() async throws {
        let id = "dddddddddddddddddddddddddddddddd"
        let adapter = adapter { _ in
            (200, Self.page([#"{"Id":"\#(id)","Name":"Pilot","Type":"Episode","SeriesName":"Northern Line","ParentIndexNumber":1,"IndexNumber":2}"#], total: 1))
        }
        let typed = try await adapter.typedAnswer(method: "GET", path: "/api/v1/favorites", query: [:], expecting: CatalogResponse.self)
        XCTAssertNil(typed, "the JSON route adds the series")
        let raw = try await adapter.route(method: "GET", path: "/api/v1/favorites", query: [:], body: nil)
        let item = try JellyfinAdapter.decode(raw, as: CatalogResponse.self).items.first
        XCTAssertEqual(item?.posterTitle, "Northern Line")
        XCTAssertEqual(item?.posterCaption, "S1 E2 \u{00B7} Pilot")
    }

    // MARK: - Versions on Jellyfin 12

    private static let primary = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private static let alternate = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    private static let olderAlternate = "cccccccccccccccccccccccccccccccc"

    /// A film with three versions: each has its own place and favourite flag,
    /// and the lists hold only the primary.
    private func versionedFilm(server version: String, log: TypedAdapterRequestLog) -> JellyfinAdapter {
        func film(_ id: String, favourite: Bool = false) -> String {
            let sources = [(Self.primary, 72_000_000_000), (Self.alternate, 66_000_000_000), (Self.olderAlternate, 60_000_000_000)]
                .map { #"{"Id":"\#($0.0)","RunTimeTicks":\#($0.1),"MediaStreams":[]}"# }.joined(separator: ",")
            return #"{"Id":"\#(id)","Name":"Film","Type":"Movie","RunTimeTicks":72000000000,"MediaSources":[\#(sources)],"#
                + #""UserData":{"Played":false,"PlaybackPositionTicks":0,"IsFavorite":\#(favourite)}}"#
        }
        return adapter(serverURL: "https://\(UUID().uuidString).example.test") { request in
            let path = request.url!.path
            let method = request.httpMethod ?? "GET"
            if path.hasSuffix("/System/Info/Public") { return (200, #"{"Version":"\#(version)"}"#) }
            log.append((method == "GET" ? "" : method + " ") + path)
            if path.hasSuffix("/UserItems/\(Self.alternate)/UserData") {
                return (200, #"{"PlaybackPositionTicks":24000000000,"LastPlayedDate":"2026-12-20T08:00:00.0000000Z"}"#)
            }
            if path.hasSuffix("/UserItems/\(Self.olderAlternate)/UserData") {
                return (200, #"{"PlaybackPositionTicks":6000000000,"LastPlayedDate":"2026-12-01T08:00:00.0000000Z"}"#)
            }
            if path == "/Items" {
                let ids = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name == "Ids" }?.value ?? ""
                return ids.contains(Self.primary)
                    ? (200, Self.page([film(Self.primary, favourite: true)], total: 1)) : (200, Self.page([], total: 0))
            }
            if path.hasPrefix("/Items/") { return (200, film(request.url!.lastPathComponent)) }
            return (200, "{}")
        }
    }

    func testATitlePartWatchedInAnotherVersionResumesThere() async throws {
        let path = "/api/v1/catalog/items/" + Self.primary
        for version in ["12.0.0", "12.3.0"] {
            let adapter = versionedFilm(server: version, log: TypedAdapterRequestLog())
            defer { session?.invalidateAndCancel() }
            let answer = try await assertSameModel(adapter, path, as: ItemDetail.self)
            // What the player starts from, without the account's own settings,
            // which need a sign-in.
            let raw = try await adapter.addingVersionState(to: adapter.rawItem(Self.primary))
            let watch = try HTTPClient.makeJSONDecoder().decode(
                WatchDetail.self, from: JSONSerialization.data(withJSONObject: adapter.watch(raw, preferences: [:])))
            for state in [answer?.0.userData, watch.userData] {
                XCTAssertEqual(state?.positionSeconds, 2_400, "The version played last")
                XCTAssertEqual(state?.resumeFileId, JellyfinAdapter.numberID(Self.alternate))
                XCTAssertEqual(state?.durationSeconds, 6_600)
                XCTAssertEqual(state?.isInProgress, true)
            }
        }
    }

    func testOlderServersAreNotAskedAboutEachVersion() async throws {
        let log = TypedAdapterRequestLog()
        let adapter = versionedFilm(server: "10.11.6", log: log)
        let answer = try await assertSameModel(adapter, "/api/v1/catalog/items/" + Self.primary, as: ItemDetail.self)
        XCTAssertEqual(answer?.typed, true)
        XCTAssertEqual(answer?.0.userData?.positionSeconds, 0)
        XCTAssertNil(answer?.0.userData?.lastFileId)
        _ = try await adapter.route(method: "PUT", path: "/api/v1/favorites/" + Self.alternate, query: [:], body: nil)
        XCTAssertEqual(Set(log.take()), ["/Items/" + Self.primary, "POST /UserFavoriteItems/" + Self.alternate])
    }

    func testAVersionTheListsLeaveOutIsSavedAsTheOneTheyShow() async throws {
        let log = TypedAdapterRequestLog()
        let adapter = versionedFilm(server: "12.2.0", log: log)
        let prefix = adapter.storagePrefix
        defer {
            UserDefaults.standard.removeObject(forKey: ProviderWatchlistStore.listKey(prefix))
            UserDefaults.standard.removeObject(forKey: ProviderWatchlistStore.changesKey(prefix))
        }
        func send(_ method: String, _ list: String, _ id: String) async throws {
            _ = try await adapter.route(method: method, path: "/api/v1/\(list)/\(id)", query: [:], body: nil)
        }
        for (method, verb) in [("PUT", "POST"), ("DELETE", "DELETE")] {
            _ = log.take()
            try await send(method, "favorites", Self.alternate)
            let writes = Set(log.take().filter { $0.hasPrefix(verb) })
            XCTAssertEqual(writes, ["\(verb) /UserFavoriteItems/\(Self.primary)", "\(verb) /UserFavoriteItems/\(Self.alternate)"])
            try await send(method, "favorites", Self.primary)
            XCTAssertEqual(log.take().filter { $0.hasPrefix(verb) }, ["\(verb) /UserFavoriteItems/\(Self.primary)"])
        }
        // The other version's page shows the flag Favourites goes by.
        let page = try await legacy(adapter, "/api/v1/catalog/items/" + Self.alternate, ["page_details": "1"], as: ItemDetail.self)
        XCTAssertEqual(page.pageDetails?.isFavorite, true)

        try await send("PUT", "watchlist", Self.alternate)
        XCTAssertEqual(adapter.watchlistIDs, [Self.primary])
        try await send("GET", "watchlist", Self.alternate)
        try await send("DELETE", "watchlist", Self.alternate)
        XCTAssertEqual(adapter.watchlistIDs, [])
    }

    func testInProgressReusesLaterPagesAndRefreshesOnResetOrFilterChange() async throws {
        let log = TypedAdapterRequestLog()
        let adapter = olderServer { request in
            log.append(request.url!.lastPathComponent)
            return (200, Self.page([#"{"SeriesId":"1"}"#, #"{"SeriesId":"2"}"#], total: 2))
        }
        var input = ["type": "series", "jellyfin_watch_status": "inProgress", "limit": "1", "offset": "0"]
        let first = try await adapter.catalogQuery(input)
        input["offset"] = "1"
        let next = try await adapter.catalogQuery(input)
        XCTAssertEqual(first?["Ids"], "1,2")
        XCTAssertEqual(next?["Ids"], first?["Ids"])
        XCTAssertEqual(next?["StartIndex"], "1")
        XCTAssertEqual(log.take(), ["Items"])
        input["genre"] = "Drama"
        _ = try await adapter.catalogQuery(input)
        input["offset"] = "0"
        _ = try await adapter.catalogQuery(input)
        XCTAssertEqual(log.take(), ["Items", "Items"])
    }

    func testInProgressFallsBackForTooManyIDsAndTooManyPages() async throws {
        let log = TypedAdapterRequestLog()
        let adapter = olderServer { request in
            log.append(request.url!.lastPathComponent)
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            if items.first(where: { $0.name == "IncludeItemTypes" })?.value == "Movie,Episode" {
                return (200, Self.page([#"{"SeriesId":"1"}"#], total: 11))
            }
            let rows = (1...49).map { #"{"SeriesId":"\#($0)"}"# }
            return (200, Self.page(rows, total: rows.count))
        }
        var input = ["type": "series", "jellyfin_watch_status": "inProgress"]
        let capped = try await adapter.catalogQuery(input)
        input["offset"] = "60"
        let next = try await adapter.catalogQuery(input)
        XCTAssertEqual(log.take().count, 1)
        let tooManyPages = try await adapter.catalogQuery(["jellyfin_watch_status": "inProgress"])
        XCTAssertEqual(log.take().count, 10)
        for query in [capped, next, tooManyPages] {
            XCTAssertEqual(query?["Filters"], "IsResumable")
            XCTAssertNil(query?["Ids"])
        }
    }

    func testInProgressBoundsTheEncodedURLAsWellAsTheIDCount() async throws {
        let adapter = olderServer { _ in
            let rows = (1...40).map { #"{"SeriesId":"\#(String(repeating: "a", count: 56))\#($0)"}"# }
            return (200, Self.page(rows, total: rows.count))
        }
        let query = try await adapter.catalogQuery(["type": "series", "jellyfin_watch_status": "inProgress"])
        XCTAssertEqual(query?["Filters"], "IsResumable")
        XCTAssertNil(query?["Ids"])
    }

    func testInProgressRejectsIncompleteOrMisalignedLookupPages() async throws {
        let adapter = olderServer { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            if items.first(where: { $0.name == "IncludeItemTypes" })?.value == "Episode" {
                return (200, Self.page([], total: 1))
            }
            return (200, #"{"Items":[{"SeriesId":"1"}],"TotalRecordCount":1,"StartIndex":1}"#)
        }
        for type in ["series", "mixed"] {
            do {
                _ = try await adapter.catalogQuery(["type": type, "jellyfin_watch_status": "inProgress"])
                XCTFail("Expected the invalid page to fail")
            } catch JellyfinError.invalidResponse {}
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
        XCTAssertEqual(resumed?.0.episodes.map(\.contentId), ["special", "2005", "2002"])
        // A deleted resume version leaves the season as it is.
        let missing = try await assertSameModel(adapter, path, query: ["resume_episode_id": "2099"], as: EpisodesResponse.self)
        XCTAssertEqual(missing?.0.episodes.map(\.contentId), ["special", "2001", "2002"])
    }

    /// A missing episode arrives marked as such, with a placeholder media
    /// source. It must read as having no file, so Next Up names it instead
    /// of trying to play it. A file that isn't on the server's own disks
    /// (Remote) is still a file.
    @MainActor
    func testAMissingEpisodeHasNoFileAndNextUpNamesIt() async throws {
        func row(_ id: String, _ number: Int, source: String, marker: String) -> String {
            #"{"Id":"\#(id)","Name":"Part \#(number)","Type":"Episode","ParentIndexNumber":1,"IndexNumber":\#(number),"#
                + #""PremiereDate":"2020-01-0\#(number)T00:00:00.0000000Z",\#(marker),"#
                + #""MediaSources":[{"Id":"\#(id)","Type":"\#(source)","MediaStreams":[]}]}"#
        }
        let present = #""LocationType":"FileSystem""#
        let path = "/api/v1/catalog/series/S1/seasons/1/episodes"
        let markers = [
            (#""LocationType":"Virtual""#, 0), (#""LocationType":"Offline""#, 0), (#""IsMissing":true"#, 0),
            (#""IsPlaceHolder":true"#, 0), (#""IsVirtualItem":true"#, 0), (#""LocationType":"Remote""#, 1),
        ]
        for (marker, files) in markers {
            let rows = [
                row("3101", 1, source: "Default", marker: present),
                row("3102", 2, source: files == 0 ? "Placeholder" : "Default", marker: marker),
                row("3103", 3, source: "Default", marker: present),
            ]
            let adapter = adapter { request in
                request.url!.path.hasSuffix("/Episodes") ? (200, "{\"Items\": [\(rows.joined(separator: ","))]}") : (404, "{}")
            }
            try await assertSameModel(adapter, path, as: EpisodesResponse.self)
            let episodes = try await legacy(adapter, path, [:], as: EpisodesResponse.self).episodes
            XCTAssertEqual(episodes.map { $0.files?.count }, [1, files, 1], marker)

            let next = try await PlayerViewModel.resolveNextUpEpisode(
                contentId: "3101", seriesId: "S1", seriesTitle: nil, seasonNumber: 1, episodeNumber: 1,
                fetchSeasons: { _ in [] }, fetchEpisodes: { _, _ in episodes }
            )
            XCTAssertEqual(next?.contentId, files == 0 ? "3103" : "3102", marker)
            XCTAssertEqual(next?.missingEpisode?.episodeNumber, files == 0 ? 2 : nil, marker)
        }
    }

    func testResumeKeepsSpecialsAndPrefersAnExactIDOverTheSameEpisodeNumber() async throws {
        let special = #"{"Id":"special","Name":"Extra","Type":"Episode","ParentIndexNumber":0,"IndexNumber":1}"#
        let adapter = adapter { request in
            if request.url!.path.hasSuffix("/Episodes") {
                return (200, Self.page([special, Self.episode, Self.resumeVersion], total: 3))
            }
            return Self.fixture(request)
        }
        let result = try await assertSameModel(
            adapter, "/api/v1/catalog/series/S1/seasons/1/episodes", query: ["resume_episode_id": "2005"], as: EpisodesResponse.self
        )
        XCTAssertEqual(result?.0.episodes.map(\.contentId), ["special", "2001", "2005"])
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

    func testAFractionalCriticRatingNoLongerFailsTheDetail() async throws {
        let adapter = adapter { _ in
            (200, #"{"Id":"9","Name":"Odd","Type":"Movie","CriticRating":87.5,"CommunityRating":7.5,"LocalTrailerCount":0,"SpecialFeatureCount":0}"#)
        }
        let path = "/api/v1/catalog/items/9"
        try await assertSameModel(adapter, path, as: ItemDetail.self)
        let detail = try await legacy(adapter, path, ["extras": "1"], as: ItemDetail.self)
        XCTAssertEqual(detail.title, "Odd")
        XCTAssertNil(detail.ratingRtCritic)
        XCTAssertEqual(detail.ratingTmdb, 7.5)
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
