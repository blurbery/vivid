import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The typed Emby answers (`EmbyProvider+Typed.swift`) must decode to the
/// same models as the JSON routes they replace. Each test serves the same
/// Emby replies to both and compares the models field for field.
final class EmbyTypedAdapterTests: XCTestCase {
    private var session: URLSession?
    private let user = "typedparityuser"

    override func tearDown() {
        if let session {
            let prefix = EmbyAdapter(connection: EmbyConnection(
                serverURL: "https://media.example.test", token: nil, userID: user, identity: nil, sessionOverride: session
            )).storagePrefix
            UserDefaults.standard.removeObject(forKey: ProviderWatchlistStore.listKey(prefix))
            UserDefaults.standard.removeObject(forKey: ProviderWatchlistStore.changesKey(prefix))
        }
        session?.invalidateAndCancel()
        session = nil
        TypedEmbyStub.handler = nil
        super.tearDown()
    }

    // MARK: - Fixtures

    private static let movie = """
    {
      "Id": "1001", "Name": "The Long Cut", "Type": "Movie", "RunTimeTicks": 72345678901,
      "ProductionYear": 2024, "Overview": "A film.", "OfficialRating": "M", "Genres": ["Drama", "Thriller"],
      "CommunityRating": 7.4, "CriticRating": 88, "PremiereDate": "2024-03-01T00:00:00.0000000Z",
      "DateCreated": "2025-01-02T03:04:05.0000000Z", "SortName": "Long Cut", "Status": null,
      "UserData": {"Played": false, "IsFavorite": true, "PlaybackPositionTicks": 1234567890, "LastPlayedDate": "2026-01-01T00:00:00Z"},
      "ProviderIds": {"Imdb": "tt0001", "Tmdb": "42", "Tvdb": null, "Other": 5},
      "ImageTags": {"Primary": "p-tag", "Logo": "l-tag"}, "BackdropImageTags": ["b-tag", "b2"],
      "Studios": [{"Name": "Studio A"}, {"Id": "x"}],
      "People": [
        {"Name": "Guest", "Id": "5010", "Role": "Visitor", "Type": "GuestStar", "PrimaryImageTag": "guest"},
        {"Name": "Lead Actor", "Id": "5001", "Role": "Hero", "Type": "Actor", "PrimaryImageTag": "face"},
        {"Name": "No Photo", "Id": "5002", "Type": "Actor"},
        {"Name": "The Director", "Id": "5003", "Type": "Director", "Role": "", "PrimaryImageTag": "dir"},
        {"Name": "Writer", "Id": "5005", "Type": "Writer", "Role": "Screenplay"},
        {"Name": "Producer", "Type": "Producer", "Role": null},
        {"Name": "Second Writer", "Type": "Writer", "Role": "   "},
        {"Id": "5004", "Type": "Actor"}
      ],
      "Chapters": [
        {"Name": "Opening", "StartPositionTicks": 0},
        {"StartPositionTicks": 300000000, "MarkerType": "IntroStart"},
        {"Name": "Intro end", "StartPositionTicks": 900000000, "MarkerType": "IntroEnd"},
        {"Name": "Credits", "StartPositionTicks": 70000000000, "MarkerType": "CreditsStart"},
        {"Name": "No start"}
      ],
      "MediaSources": [
        {
          "Id": "src-main", "Name": "The Long Cut 2160p", "Path": "/movies/The Long Cut (2020)/The Long Cut (2020) - 2160p.mkv",
          "Container": "mkv", "Size": 64000000000,
          "Bitrate": 48000000, "RunTimeTicks": 72345678901, "DefaultAudioStreamIndex": 2,
          "MediaStreams": [
            {"Type": "Video", "Index": 0, "Codec": "hevc", "Width": 3840, "Height": 1608, "BitRate": 40000000,
             "VideoRange": "HDR", "ExtendedVideoType": "DolbyVision", "ExtendedVideoSubtype": "DoviProfile81",
             "DisplayTitle": "4K Dolby Vision", "Language": "und"},
            {"Type": "Audio", "Index": 1, "Codec": "eac3", "Language": "eng", "DisplayTitle": "English EAC3 5.1",
             "Title": "Main", "IsDefault": false, "Channels": 6, "ChannelLayout": "5.1", "SampleRate": 48000, "BitRate": 768000},
            {"Type": "Audio", "Index": 2, "Codec": "truehd", "Language": "eng", "DisplayTitle": "English TrueHD Atmos",
             "IsDefault": true, "Channels": 8, "ChannelLayout": "7.1"},
            {"Type": "Subtitle", "Index": 3, "Codec": "pgssub", "Language": "eng", "DisplayTitle": "English PGS",
             "IsForced": true, "IsHearingImpaired": false, "IsDefault": false, "IsExternal": false},
            {"Type": "Subtitle", "Codec": "srt", "Language": "fre", "IsExternal": true, "Title": "French SDH",
             "IsHearingImpaired": true}
          ]
        },
        {
          "Id": "src-same", "Name": "The Long Cut 1080p", "Container": "mp4", "RunTimeTicks": 72355678901,
          "MediaStreams": [{"Type": "Video", "Index": 0, "Codec": "h264", "Width": 1920, "Height": 800, "VideoRange": "SDR"}]
        },
        {
          "Id": "src-extended", "Name": "Extended", "Path": "/movies/The Long Cut (2020)/The Long Cut (2020) - Extended.mkv",
          "RunTimeTicks": 90000000000,
          "MediaStreams": [{"Type": "Video", "Codec": "hevc", "Width": 1280, "Height": 536,
                            "VideoRange": "Dolby Vision", "ExtendedVideoSubType": "DoviProfile50"}]
        }
      ]
    }
    """

    private static let episode = """
    {
      "Id": "2001", "Name": "Pilot", "Type": "Episode", "RunTimeTicks": 26000000000, "SeriesId": "S1",
      "SeriesName": "The Show", "SeriesPrimaryImageTag": "series-tag", "ParentIndexNumber": 1, "IndexNumber": 1,
      "ParentBackdropItemId": "S1", "ParentBackdropImageTags": ["series-backdrop"], "ParentLogoItemId": "S1",
      "ParentLogoImageTag": "series-logo", "PremiereDate": "2020-01-01T00:00:00.0000000Z",
      "UserData": {"Played": true, "IsFavorite": false},
      "ProviderIds": {"Tvdb": "777"},
      "MediaSources": [{"Id": "ep-src", "Container": "mkv", "Size": 1000, "RunTimeTicks": 26000000000,
                        "MediaStreams": [{"Type": "Video", "Index": 0, "Codec": "h264", "Width": 1920, "Height": 1080}]}]
    }
    """

    private static let unnumberedEpisode = """
    {"Id": "2002", "Name": "Special", "Type": "Episode", "SeriesId": "S1", "UserData": {"PlaybackPositionTicks": 10000000}}
    """

    private static let specials = """
    {"Id": "3000", "Name": "Specials", "Type": "Season", "IndexNumber": 0, "SeriesId": "S1", "ChildCount": 3,
     "ImageTags": {"Primary": "season-tag"}, "UserData": {"Played": false}}
    """

    private static let season = """
    {"Id": "3001", "Name": "Season Two", "Type": "Season", "IndexNumber": 2, "SeriesId": "S1",
     "SeriesPrimaryImageTag": "series-tag", "RecursiveItemCount": 10, "ChildCount": 8, "UserData": {"Played": true}}
    """

    private static let unnumberedSeason = """
    {"Id": "3002", "Name": "Odd Season", "Type": "Season", "SeriesId": "S1"}
    """

    private static let series = """
    {"Id": "4001", "Name": "The Show", "Type": "Series", "Status": "Continuing", "EndDate": "2026-01-01T00:00:00Z",
     "ChildCount": 2, "RecursiveItemCount": 20, "Genres": null, "Studios": "not a list", "ProviderIds": "not an object",
     "ImageTags": {"Primary": 12}, "UserData": "not an object"}
    """

    private static let boxSet = """
    {"Id": "4002", "Name": "The Collection", "Type": "BoxSet", "ChildCount": 4}
    """

    private static func page(_ rows: [String], total: Int) -> String {
        "{\"Items\": [\(rows.joined(separator: ","))], \"TotalRecordCount\": \(total)}"
    }

    // MARK: - Harness

    private func adapter(_ handler: @escaping (URLRequest) -> (Int, String)) -> EmbyAdapter {
        TypedEmbyStub.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TypedEmbyStub.self]
        let session = URLSession(configuration: configuration)
        self.session = session
        return EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://media.example.test", token: nil, userID: user, identity: nil, sessionOverride: session
        ))
    }

    /// The fixture Emby reply for a request.
    private static func fixture(_ request: URLRequest) -> (Int, String) {
        let path = request.url!.path
        if path.hasSuffix("/Items/1001") { return (200, movie) }
        if path.hasSuffix("/Items/2001") { return (200, episode) }
        if path.hasSuffix("/Items/3001") { return (200, season) }
        if path.hasSuffix("/Items/4001") { return (200, series) }
        if path.hasSuffix("/Items") { return (200, page([movie, episode, series, boxSet, season], total: 12)) }
        if path.hasSuffix("/Shows/S1/Seasons") { return (200, page([specials, season, episode], total: 3)) }
        if path.hasSuffix("/Shows/S1/Episodes") { return (200, page([episode], total: 1)) }
        return (404, "{}")
    }

    private func standardAdapter() -> EmbyAdapter {
        adapter(Self.fixture)
    }

    /// The model the JSON route decodes to, through the shared client's decoder.
    private func legacy<T: Decodable>(_ adapter: EmbyAdapter, _ path: String, _ query: [String: String], as _: T.Type) async throws -> T {
        let object = try await adapter.route(method: "GET", path: path, query: query, body: nil)
        return try HTTPClient.makeJSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed]))
    }

    private func typed<T>(_ adapter: EmbyAdapter, _ path: String, _ query: [String: String], as _: T.Type) async throws -> T? {
        guard case .typed(let value)? = try await adapter.typedAnswer(method: "GET", path: path, query: query, expecting: T.self) else {
            return nil
        }
        return value as? T
    }

    private func encoded<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func assertSameModel<T: Codable>(
        _ adapter: EmbyAdapter, _ path: String, query: [String: String] = [:], as type: T.Type,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let expected = try await legacy(adapter, path, query, as: type)
        let actual = try await typed(adapter, path, query, as: type)
        let typedValue = try XCTUnwrap(actual, "no typed answer for \(path)", file: file, line: line)
        XCTAssertEqual(try encoded(typedValue), try encoded(expected), path, file: file, line: line)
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
        let query = CatalogQueryBuilder.build(.none, libraryId: nil, mediaType: .mixed, offset: 0, limit: 32, provider: .emby)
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
        let detail = try await legacy(standardAdapter(), "/api/v1/catalog/items/4001", [:], as: ItemDetail.self)
        XCTAssertEqual(detail.seasonCount, 2)
        XCTAssertEqual(detail.episodeCount, 20)
        XCTAssertEqual(detail.status, "available")
        #if !os(tvOS)
        XCTAssertEqual(MobileHeroRules.eyebrow(detail), String(localized: "Continuing Series"))
        #endif
    }

    func testBooleanRatingsAndCountsAndNegativeTotalsAreAbsentOnBothPaths() throws {
        let adapter = standardAdapter()
        let series = #"{"Id":"1","Name":"Show","Type":"Series","CommunityRating":true,"CriticRating":true,"SeasonCount":-1,"ChildCount":-1}"#
        let data = Data(series.utf8)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let detail = try adapter.mapped(EmbyAdapter.decodeDTO(data), watchlist: []).itemDetail
        let json = try EmbyAdapter.decode(adapter.item(raw), as: ItemDetail.self)
        XCTAssertEqual(try encoded(detail), try encoded(json))
        XCTAssertNil(detail.ratingRtCritic)
        XCTAssertNil(detail.ratingTmdb)
        XCTAssertNil(detail.seasonCount)
        XCTAssertNil(detail.episodeCount)

        let season = #"{"Id":"2","Type":"Season","Name":"Two","IndexNumber":2,"ChildCount":10,"UserData":{"UnplayedItemCount":true}}"#
        let seasonData = Data(season.utf8)
        let row = try XCTUnwrap(JSONSerialization.jsonObject(with: seasonData) as? [String: Any])
        let mapped = try adapter.mapped(EmbyAdapter.decodeDTO(seasonData), watchlist: [])
        let typed = try XCTUnwrap(mapped.season)
        let decoded = try EmbyAdapter.decode(adapter.item(row), as: Season.self)
        XCTAssertEqual(try encoded(typed), try encoded(decoded))
        XCTAssertNil(typed.userData?.unplayedCount)
        XCTAssertNil(typed.userData?.watchedCount)
    }

    func testSeasonProgressBoundsOnBothPaths() throws {
        let adapter = standardAdapter()
        // A season with nothing watched keeps its counts unknown: Emby counts
        // a started episode as unplayed, and the watchlist rule needs to know.
        let cases: [(Int?, Int, Int?, Int?)] = [(10, 4, 6, 4), (10, Int.min, 10, 0), (10, Int.max, nil, nil), (nil, 3, nil, nil)]
        for (total, remaining, watched, unplayed) in cases {
            var raw: [String: Any] = ["Type": "Season", "Id": "42", "Name": "Two", "IndexNumber": 2,
                                      "UserData": ["Played": false, "UnplayedItemCount": remaining]]
            raw["ChildCount"] = total
            let data = try JSONSerialization.data(withJSONObject: raw)
            let mapped = try adapter.mapped(EmbyAdapter.decodeDTO(data), watchlist: [])
            let season = try XCTUnwrap(mapped.season)
            let json = try EmbyAdapter.decode(adapter.item(raw), as: Season.self)
            XCTAssertEqual(try encoded(season), try encoded(json))
            XCTAssertEqual(season.userData?.watchedCount, watched)
            XCTAssertEqual(season.userData?.unplayedCount, unplayed)
            if watched == nil {
                XCTAssertTrue(TraktWatchlistPolicy.seriesStarted([season.userData]),
                              "Unknown progress keeps a series on the watchlist")
            }
        }
    }

    func testExplicitSeasonCountTakesPrecedenceAndMissingEpisodesStayUnknown() async throws {
        let adapter = adapter { _ in (200, #"{"Type":"Series","Id":"9","Name":"Show","SeasonCount":2,"ChildCount":3}"#) }
        let path = "/api/v1/catalog/items/9"
        try await assertSameModel(adapter, path, as: ItemDetail.self)
        let detail = try await typed(adapter, path, [:], as: ItemDetail.self)
        XCTAssertEqual(detail?.seasonCount, 2)
        XCTAssertNil(detail?.episodeCount)
    }

    #if !os(tvOS)
    func testSiloSeriesStatusFallback() throws {
        let data = Data(#"{"contentId":"9","title":"Show","type":"series","status":"Returning Series","showStatus":" "}"#.utf8)
        let detail = try JSONDecoder().decode(ItemDetail.self, from: data)
        XCTAssertEqual(MobileHeroRules.eyebrow(detail), String(localized: "Continuing Series"))
    }
    #endif

    func testNativeResolutionLabelsBadgesAndVersionRanking() throws {
        let sizes = [(1920, 802, 1080), (2560, 1080, 1080), (2560, 1440, 1440), (3840, 1606, 2160),
                     (7680, 3212, 4320), (7680, 4320, 4320)]
        let adapter = standardAdapter()
        var versions = [FileVersion]()
        for (width, height, expected) in sizes {
            XCTAssertEqual(EmbyAdapter.resolutionLabel(width: width, height: height), expected)
            XCTAssertEqual(JellyfinAdapter.resolutionLabel(width: width, height: height), expected)
            let source: [String: Any] = ["Id": "1", "MediaStreams": [["Type": "Video", "Width": width, "Height": height]]]
            let file = try EmbyAdapter.decode(adapter.version(source), as: FileVersion.self)
            let badge = [2160: "4K", 4320: "8K"][expected] ?? "\(expected)P"
            #if os(tvOS)
            XCTAssertEqual(TVHeroMetadata.sourceBadges(file).first, badge)
            #else
            XCTAssertEqual(MobileHeroRules.qualityBadges(version: file, summary: nil).first, badge)
            #endif
            if expected == 1440 || expected == 4320 {
                XCTAssertTrue(DetailPlaybackFormatting.mobileVersionSummary(file).hasPrefix(badge))
                XCTAssertEqual(PlayerMetadata.badgeLabel(forResolution: "\(expected)p"), badge)
                #if os(tvOS)
                XCTAssertEqual(TVDetailPlaybackSummaryValues.quality(file.resolution), badge)
                #endif
            }
            versions.append(file)
            let best = DetailVersionSelection.displayVersion(versions: versions, selectedFileId: nil, lastFileId: nil)
            XCTAssertEqual(best?.resolution, "\(expected)p")
        }
        let capped = DetailVersionSelection.displayVersion(versions: versions, selectedFileId: nil, lastFileId: nil, preferredQualityId: "1080p")
        XCTAssertEqual(capped?.resolution, "1080p")
    }

    func testPlayerAndDetailChooseTheSameResolution() throws {
        let cases: [(String, String, String?, Int)] = [
            ("720p", "1440p", nil, 2), ("1080p", "1440p", "original", 2),
            ("2160p", "4320p", nil, 2), ("8K", "4K", "1080p", 1),
            ("4320p", "2160p", "1080p", 1), ("4320p", "1080p", "1080p", 2),
            ("720p", "1440x1080", "1080p", 2), ("1440p", "1080p", "1080p", 2)
        ]
        for (first, second, quality, expected) in cases {
            let raw: [[String: Any]] = [["fileId": 1, "resolution": first], ["fileId": 2, "resolution": second]]
            let files = try EmbyAdapter.decode(raw, as: [FileVersion].self)
            let player = PlaybackSessionBridge.selectVersion(from: files, lastFileId: nil, preferredQuality: quality)
            let page = DetailVersionSelection.displayVersion(
                versions: files, selectedFileId: nil, lastFileId: nil, preferredQualityId: quality
            )
            XCTAssertEqual(player.fileId, expected, "Choosing between \(first) and \(second)")
            XCTAssertEqual(player.fileId, page?.fileId)
        }
    }

    func testOverCapVersionsAlwaysRankBelowUnknownResolutions() throws {
        let adapter = standardAdapter()
        let unknownLabels: [String?] = ["576p", nil]
        for height in [2160, 4320] {
            let source: [String: Any] = ["Id": "1", "Bitrate": 10000000, "MediaStreams": [["Type": "Video", "Height": height]]]
            let high = try EmbyAdapter.decode(adapter.version(source), as: FileVersion.self)
            for label in unknownLabels {
                var raw: [String: Any] = ["fileId": 2, "bitrate": 1000]
                raw["resolution"] = label
                let unknown = try EmbyAdapter.decode(raw, as: FileVersion.self)
                for cap in ["1080p", "720p"] {
                    let best = DetailVersionSelection.displayVersion(
                        versions: [high, unknown], selectedFileId: nil, lastFileId: nil, preferredQualityId: cap
                    )
                    XCTAssertEqual(best?.fileId, 2)
                    let player = PlaybackSessionBridge.selectVersion(from: [high, unknown], lastFileId: nil, preferredQuality: cap)
                    XCTAssertEqual(player.fileId, best?.fileId)
                }
            }
        }
    }

    func testSavedResolutionSortOnlyAppliesToSilo() {
        var state = CatalogFilterState()
        state.sort = .resolution
        state.order = .desc
        XCTAssertEqual(state.normalized(for: .silo), state)
        XCTAssertTrue(CatalogSortKey.available(for: .movie, provider: .silo).contains(.resolution))
        for provider in [MediaServerProvider.emby, .jellyfin] {
            XCTAssertFalse(CatalogSortKey.available(for: .movie, provider: provider).contains(.resolution))
            XCTAssertEqual(state.normalized(for: provider).sort, .title)
            XCTAssertNil(state.normalized(for: provider).order)
        }
    }

    func testItemDetailMatchesTheJSONRoute() async throws {
        let adapter = standardAdapter()
        UserDefaults.standard.set(["1001"], forKey: ProviderWatchlistStore.listKey(adapter.storagePrefix))
        for id in ["1001", "2001", "3001", "4001"] {
            try await assertSameModel(adapter, "/api/v1/catalog/items/\(id)", as: ItemDetail.self)
        }
    }

    func testMovieListsSkipEditionsButDetailKeepsThem() async throws {
        let adapter = standardAdapter()
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Self.movie.utf8)) as? [String: Any])
        let row = try XCTUnwrap(adapter.convert([raw]).first)
        let source = try XCTUnwrap((row["versions"] as? [[String: Any]])?.last)
        XCTAssertNil(source["editionRaw"])
        XCTAssertNil(source["editionKey"])

        let page = try await adapter.typedItems()
        let file = try XCTUnwrap(page.items.first?.versions.last)
        XCTAssertNil(file.editionRaw)
        XCTAssertNil(file.editionKey)
        let detail = try await legacy(adapter, "/api/v1/catalog/items/1001", [:], as: ItemDetail.self)
        XCTAssertEqual(detail.versions?.last?.fileId, file.fileId)
        XCTAssertEqual(detail.versions?.last?.editionRaw, "Extended")
        XCTAssertEqual(detail.versions?.last?.editionKey, "extended")
    }

    func testTheMovieDetailCarriesItsVersionsTracksAndMarkers() async throws {
        let adapter = standardAdapter()
        let answer = try await typed(adapter, "/api/v1/catalog/items/1001", [:], as: ItemDetail.self)
        let detail = try XCTUnwrap(answer)
        let versions = try XCTUnwrap(detail.versions)
        XCTAssertEqual(versions.count, 3)
        XCTAssertEqual(versions[0].resolution, "2160p")
        XCTAssertEqual(versions[0].effectiveAudioTrackIndex, 1)
        XCTAssertEqual(versions[0].videoTracks?.first?.videoRangeType, "DOVI")
        XCTAssertEqual(versions[0].videoTracks?.first?.dvProfile, 8)
        XCTAssertEqual(versions[0].videoTracks?.first?.dvBlCompatId, 1)
        XCTAssertEqual(versions[0].subtitleTracks?.last?.index, -1)
        XCTAssertEqual(versions[0].intro, TimeRange(start: 30, end: 90))
        XCTAssertEqual(versions[0].credits?.start, 7000)
        // The 1080p copy is the same cut, so it shares the markers; the
        // extended cut gets none.
        XCTAssertEqual(versions[1].intro, versions[0].intro)
        XCTAssertNil(versions[2].intro)
        XCTAssertEqual(versions[2].chapters?.count, 0)
        XCTAssertEqual(versions[2].videoTracks?.first?.dvProfile, 5)
        // Editions come from the paths: the 4K copy is the standard cut,
        // the third source the Extended one, and the 1080p copy, with no
        // path, isn't taken for an edition from its name.
        XCTAssertNil(versions[0].editionKey)
        XCTAssertNil(versions[1].editionKey)
        XCTAssertEqual(versions[2].editionKey, "extended")
        XCTAssertEqual(versions[2].editionRaw, "Extended")
        XCTAssertEqual(detail.imdbId, "tt0001")
        XCTAssertEqual(detail.tmdbId, "42")
        XCTAssertNil(detail.tvdbId)
        XCTAssertEqual(detail.cast?.map(\.name), ["Lead Actor", "No Photo", "Guest"])
        XCTAssertEqual(detail.cast?.last?.character, "Visitor")
        XCTAssertEqual(detail.cast?.last?.personId, "5010")
        XCTAssertEqual(detail.crew?.map(\.job), ["Director", "Screenplay", "Producer", "Writer"])
        let groups = CastCrewGrouping.groups(cast: [], crew: detail.crew ?? [])
        XCTAssertEqual(groups.map(\.id), ["directors", "writers"])
        XCTAssertEqual(groups.first?.people.map(\.name), ["The Director"])
        XCTAssertEqual(groups.last?.people.map(\.name), ["Writer", "Second Writer"])
        #if !os(tvOS)
        XCTAssertTrue(MobileHeroRules.credit(detail)?.contains("The Director") == true)
        #endif
        XCTAssertEqual(detail.crew?.first?.personId, "5003")
        XCTAssertTrue(detail.crew?.first?.photoUrl?.contains("/Items/5003/Images/Primary") == true)
        XCTAssertEqual(detail.studios, ["Studio A"])
    }

    func testCatalogueRoutesMatchTheJSONRoute() async throws {
        let adapter = standardAdapter()
        UserDefaults.standard.set(["1001", "4002"], forKey: ProviderWatchlistStore.listKey(adapter.storagePrefix))
        let routes: [(String, [String: String])] = [
            ("/api/v1/catalog", [:]),
            ("/api/v1/catalog", ["type": "movie", "sort": "title", "order": "desc", "offset": "5", "limit": "7"]),
            ("/api/v1/catalog", ["emby_watch_status": "inProgress", "name_prefix": "#"]),
            ("/api/v1/favorites", ["offset": "0", "limit": "20"]),
            ("/api/v1/watchlist", [:]),
        ]
        for (path, query) in routes {
            try await assertSameModel(adapter, path, query: query, as: CatalogResponse.self)
        }
    }

    func testAnEmptyWatchlistMatchesTheJSONRoute() async throws {
        let adapter = standardAdapter()
        try await assertSameModel(adapter, "/api/v1/watchlist", as: CatalogResponse.self)
    }

    func testSeasonsEpisodesAndFilesMatchTheJSONRoute() async throws {
        let adapter = standardAdapter()
        try await assertSameModel(adapter, "/api/v1/catalog/series/S1/seasons", as: SeasonsResponse.self)
        try await assertSameModel(adapter, "/api/v1/catalog/series/S1/seasons/1/episodes", as: EpisodesResponse.self)
        try await assertSameModel(adapter, "/api/v1/catalog/items/2001/files", as: EpisodeFilesResponse.self)
    }

    func testTheTypedRoutesSendTheSameRequests() async throws {
        let log = TypedAdapterRequestLog()
        let recording = adapter { request in
            log.append(Self.describe(request))
            return Self.fixture(request)
        }
        let routes: [(String, [String: String], Any.Type)] = [
            ("/api/v1/catalog/items/1001", [:], ItemDetail.self),
            ("/api/v1/catalog", ["type": "series", "offset": "10"], CatalogResponse.self),
            ("/api/v1/catalog/series/S1/seasons", [:], SeasonsResponse.self),
            ("/api/v1/catalog/series/S1/seasons/1/episodes", [:], EpisodesResponse.self),
            ("/api/v1/catalog/items/2001/files", [:], EpisodeFilesResponse.self),
        ]
        for (path, query, type) in routes {
            _ = log.take()
            _ = try await recording.route(method: "GET", path: path, query: query, body: nil)
            let viaJSON = log.take()
            _ = try await recording.typedAnswer(method: "GET", path: path, query: query, expecting: type)
            XCTAssertEqual(log.take(), viaJSON, path)
            XCTAssertFalse(viaJSON.isEmpty, path)
        }
    }

    // MARK: - Routes the typed answers leave alone

    func testRoutesWithoutATypedMappingFallBackToJSON() async throws {
        let adapter = standardAdapter()
        let unmapped: [(String, String, [String: String], Any.Type)] = [
            ("GET", "/api/v1/catalog/items/1001", ["extras": "1"], ItemDetail.self),
            ("POST", "/api/v1/catalog/items/1001", [:], ItemDetail.self),
            ("GET", "/api/v1/catalog/items/1001", [:], BrowseItem.self),
            ("GET", "/api/v1/catalog", ["collection_id": "4002"], CatalogResponse.self),
            ("GET", "/api/v1/home/sections", [:], CatalogResponse.self),
            ("GET", "/api/v1/catalog/items/1001/files", [:], ItemDetail.self),
        ]
        for (method, path, query, type) in unmapped {
            let answer = try await adapter.typedAnswer(method: method, path: path, query: query, expecting: type)
            XCTAssertNil(answer, "\(method) \(path)")
        }
    }

    /// What the HTTP client calls: the typed answer when there is one, the
    /// JSON route's otherwise.
    func testAnswerFallsBackToTheJSONRouteWithoutATypedMapping() async throws {
        let adapter = standardAdapter()
        guard case .json(let object) = try await adapter.answer(
            method: "GET", path: "/api/v1/catalog/items/1001", query: ["extras": "1"], body: nil, expecting: ItemDetail.self
        ) else { return XCTFail("expected the JSON route's answer") }
        XCTAssertEqual((object as? [String: Any])?["contentId"] as? String, "1001")
        guard case .json = try await adapter.answer(
            method: "GET", path: "/api/v1/catalog/items/1001", query: [:], body: nil, expecting: nil
        ) else { return XCTFail("a request that names no model gets JSON") }
        guard case .typed(let value) = try await adapter.answer(
            method: "GET", path: "/api/v1/catalog/items/1001", query: [:], body: nil, expecting: ItemDetail.self
        ) else { return XCTFail("expected a typed answer") }
        XCTAssertEqual((value as? ItemDetail)?.contentId, "1001")
    }

    func testEpisodeFilesFailOrSucceedAsTheJSONRouteDoes() async throws {
        let path = "/api/v1/catalog/items/2001/files"
        // The item's own ID and name aren't needed, only its sources.
        let nameless = adapter { _ in (200, "{\"MediaSources\": [{\"Id\": \"s1\", \"Container\": \"mkv\"}]}") }
        try await assertSameModel(nameless, path, as: EpisodeFilesResponse.self)
        // A source without an ID fails both paths the same way.
        let broken = adapter { _ in (200, "{\"MediaSources\": [{\"Container\": \"mkv\"}]}") }
        do {
            _ = try await broken.route(method: "GET", path: path, query: [:], body: nil)
            XCTFail("expected the JSON route to fail")
        } catch EmbyError.invalidResponse {}
        do {
            _ = try await broken.typedAnswer(method: "GET", path: path, query: [:], expecting: EpisodeFilesResponse.self)
            XCTFail("expected the typed answer to fail")
        } catch EmbyError.invalidResponse {}
    }

    // MARK: - Failures

    func testAMissingIDOrNameFailsAsTheJSONRouteDoes() async throws {
        let adapter = adapter { _ in (200, "{\"Name\": \"No ID\"}") }
        do {
            _ = try await adapter.typedAnswer(method: "GET", path: "/api/v1/catalog/items/9", query: [:], expecting: ItemDetail.self)
            XCTFail("expected a failure")
        } catch EmbyError.invalidResponse {}
    }

    func testRepliesThatArentObjectsFailAsTheJSONRouteDoes() throws {
        XCTAssertThrowsError(try EmbyAdapter.decodeDTO(Data("[1, 2]".utf8), as: EmbyItemDTO.self)) { error in
            guard case EmbyError.invalidResponse = error else { return XCTFail("got \(error)") }
        }
        // Not JSON at all: the same parser error the dictionary path throws.
        XCTAssertThrowsError(try EmbyAdapter.decodeDTO(Data("<html>".utf8), as: EmbyItemDTO.self)) { error in
            XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
        }
        // An empty body reads as an empty object, as `request` does.
        XCTAssertNil(try EmbyAdapter.decodeDTO(Data(), as: EmbyItemDTO.self).id)
    }

    func testAnEpisodeRowWithoutNumbersFailsAsTheJSONDecodeDoes() async throws {
        // Emby's episode list numbers every row; a movie row with no
        // numbers can't become an episode row on either path.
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
        // An episode row without numbers reads them as 0 on both paths.
        let numbered = self.adapter { request in
            request.url!.path.hasSuffix("/Episodes") ? (200, "{\"Items\": [\(Self.unnumberedEpisode)]}") : (404, "{}")
        }
        try await assertSameModel(numbered, path, as: EpisodesResponse.self)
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

    func testAnUnnumberedSeasonMatchesTheJSONRoute() async throws {
        let adapter = adapter { request in
            request.url!.path.hasSuffix("/Seasons") ? (200, "{\"Items\": [\(Self.unnumberedSeason)]}") : (404, "{}")
        }
        try await assertSameModel(adapter, "/api/v1/catalog/series/S1/seasons", as: SeasonsResponse.self)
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

    private static func describe(_ request: URLRequest) -> String {
        let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        let query = (components.queryItems ?? []).map { "\($0.name)=\($0.value ?? "")" }.sorted().joined(separator: "&")
        return "\(request.httpMethod ?? "GET") \(components.path)?\(query)"
    }
}

/// Serves each request's body from the test's handler, as raw JSON text.
private final class TypedEmbyStub: URLProtocol {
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

/// The requests a stub saw, in order.
final class TypedAdapterRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    func append(_ entry: String) {
        lock.lock(); defer { lock.unlock() }
        entries.append(entry)
    }

    /// Everything logged so far, emptying the log.
    func take() -> [String] {
        lock.lock(); defer { lock.unlock() }
        defer { entries = [] }
        return entries
    }
}
