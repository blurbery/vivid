import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Silo's v2 request replies decode into the models the request screens
/// share with Seerr, and a request body encodes the way Silo expects. The
/// samples follow Silo's `/api/v2/requests` contract.
final class SiloRequestsCodingTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try SiloRequestsCoding.decoder.decode(T.self, from: Data(json.utf8))
    }

    func testStatusIsUsableOnlyWhenOnConfiguredAndAllowed() throws {
        let on = """
        {"revision":"r","state":"available","allowed":true,"requests_enabled":true,
         "rating_restrictions_enforced":true,"follow_supported":true,"season_requests_supported":true,
         "missing_seasons_requestable":false,"download_progress_supported":true,
         "watchlist_titles_supported":false,"watchlist_requests":false,
         "discover_rows_supported":true,"remove_failed_supported":true}
        """
        XCTAssertTrue(try decode(SiloRequestsStatus.self, on).isUsable)

        let blocked = #"{"state":"available","allowed":false,"requests_enabled":true}"#
        XCTAssertFalse(try decode(SiloRequestsStatus.self, blocked).isUsable)

        let off = #"{"state":"disabled","allowed":false,"requests_enabled":false}"#
        XCTAssertFalse(try decode(SiloRequestsStatus.self, off).isUsable)

        let notConfigured = #"{"state":"not_configured","allowed":true,"requests_enabled":true}"#
        XCTAssertFalse(try decode(SiloRequestsStatus.self, notConfigured).isUsable)
    }

    /// A refusal is kept apart from "off", so a blocked profile gets no
    /// request service at all instead of falling back to Seerr.
    func testAvailabilitySeparatesADenialFromOff() throws {
        func availability(_ json: String) throws -> RequestsFeatureStore.Availability {
            RequestsFeatureStore.availability(for: try decode(SiloRequestsStatus.self, json))
        }
        XCTAssertEqual(try availability(#"{"state":"available","allowed":true,"requests_enabled":true}"#), .usable)
        XCTAssertEqual(try availability(#"{"state":"available","allowed":false,"requests_enabled":true}"#), .denied)
        XCTAssertEqual(try availability(#"{"state":"disabled","allowed":false,"requests_enabled":false}"#), .unavailable)
        XCTAssertEqual(try availability(#"{"state":"not_configured","allowed":true,"requests_enabled":true}"#), .unavailable)
        XCTAssertEqual(try availability(#"{"state":"unsupported","allowed":false,"requests_enabled":false}"#), .unavailable)
        XCTAssertEqual(RequestsFeatureStore.availability(for: nil), .unavailable)
    }

    /// Silo when usable; nothing for a refusal or a Silo check still
    /// running; otherwise Seerr when there's a connection.
    func testBackendChoiceForEachAnswer() {
        typealias Source = MediaRequestsSource
        for hasSeerr in [true, false] {
            let seerr: Source.Backend? = hasSeerr ? .seerr : nil
            XCTAssertEqual(Source.backend(for: .usable, isSilo: true, hasSeerr: hasSeerr), .silo)
            XCTAssertNil(Source.backend(for: .denied, isSilo: true, hasSeerr: hasSeerr))
            XCTAssertNil(Source.backend(for: .unknown, isSilo: true, hasSeerr: hasSeerr))
            XCTAssertEqual(Source.backend(for: .failed, isSilo: true, hasSeerr: hasSeerr), seerr)
            XCTAssertEqual(Source.backend(for: .unavailable, isSilo: true, hasSeerr: hasSeerr), seerr)
            XCTAssertEqual(Source.backend(for: .unknown, isSilo: false, hasSeerr: hasSeerr), seerr)
            XCTAssertEqual(Source.backend(for: .unavailable, isSilo: false, hasSeerr: hasSeerr), seerr)
        }
    }

    /// A new or reset store hasn't asked yet, so Silo requests start off.
    @MainActor
    func testStoreStartsUnknownAndOff() {
        let store = RequestsFeatureStore()
        XCTAssertEqual(store.availability, .unknown)
        XCTAssertFalse(store.isEnabled)
    }

    func testSearchPageDecodes() throws {
        let page = try decode(RequestMediaPage.self, """
        {"page":1,"total_pages":2,"total_results":3,"results":[
          {"media_type":"movie","tmdb_id":949,"title":"Heat","year":1995,"release_date":"1995-12-15",
           "poster_path":"/heat.jpg","vote_average":7.9,"popularity":40.1,"availability":"missing",
           "in_watchlist":false,
           "request":{"requestable":true,"following":false,"requested_by_viewer":false}},
          {"media_type":"series","tmdb_id":1399,"title":"Example Series","availability":"missing",
           "in_watchlist":false,
           "request":{"status":"downloading","state":"processing","requestable":false,
                      "reason":"already_requested","request_id":"r-1","following":false,
                      "requested_by_viewer":true,
                      "download":{"phase":"downloading","downloads":1,"percent":40,
                                  "updated_at":"2026-01-02T03:04:05.678Z"}}},
          {"media_type":"movie","tmdb_id":2,"title":"Owned","availability":"available",
           "library_content_id":"c-9","in_watchlist":true,
           "request":{"requestable":false,"reason":"already_available","following":false,
                      "requested_by_viewer":false}}
        ]}
        """)
        XCTAssertEqual(page.totalPages, 2)
        XCTAssertEqual(page.results.map(\.mediaType), [.movie, .series, .movie])

        let movie = page.results[0]
        XCTAssertEqual(movie.tmdbId, 949)
        XCTAssertEqual(movie.posterPath, "/heat.jpg")
        XCTAssertEqual(movie.availability, .missing)
        XCTAssertNil(RequestBadge.forCard(availability: movie.availability, request: movie.request))

        let series = page.results[1]
        XCTAssertEqual(series.request.status, .downloading)
        XCTAssertEqual(series.request.requestId, "r-1")
        XCTAssertEqual(RequestBadge.forCard(availability: series.availability, request: series.request), .onTheWay)

        let owned = page.results[2]
        XCTAssertEqual(owned.libraryContentId, "c-9")
        XCTAssertEqual(RequestBadge.forCard(availability: owned.availability, request: owned.request), .inLibrary)
    }

    func testDetailDecodes() throws {
        let detail = try decode(RequestMediaDetail.self, """
        {"media_type":"series","tmdb_id":1399,"tvdb_id":121361,"imdb_id":"tt0944947",
         "title":"Example Series","tagline":"A tagline","overview":"Overview",
         "first_air_date":"2011-04-17","year":2011,"genres":["Drama","Fantasy"],
         "production_companies":[],"networks":["HBO"],"creators":["A","B"],
         "cast":[{"name":"Someone","order":0}],"number_of_seasons":8,"number_of_episodes":73,
         "vote_average":8.4,"vote_count":20000,"content_rating":"TV-MA",
         "recommendations":[{"media_type":"series","tmdb_id":1,"title":"Other",
                             "availability":"missing","in_watchlist":false,
                             "request":{"requestable":true,"following":false,"requested_by_viewer":false}}],
         "availability":"missing","in_watchlist":false,
         "seasons":[{"season_number":1,"episode_count":10,"availability":"partial","requested":false}],
         "request":{"requestable":false,"reason":"quota_exceeded","following":false,
                    "requested_by_viewer":false}}
        """)
        XCTAssertEqual(detail.mediaType, .series)
        XCTAssertEqual(detail.tvdbId, 121361)
        XCTAssertEqual(detail.imdbId, "tt0944947")
        XCTAssertEqual(detail.genres, ["Drama", "Fantasy"])
        XCTAssertEqual(detail.networks, ["HBO"])
        XCTAssertEqual(detail.numberOfSeasons, 8)
        XCTAssertEqual(detail.contentRating, "TV-MA")
        XCTAssertEqual(detail.recommendations?.count, 1)
        XCTAssertEqual(
            RequestBadge.forCard(availability: detail.availability, request: detail.request),
            .unavailable(reason: "quota_exceeded")
        )
    }

    func testCreatedRequestDecodesWithMillisecondDates() throws {
        let record = try decode(MediaRequest.self, """
        {"id":"r-new","provider":"tmdb","media_type":"movie","tmdb_id":12345,"title":"Example",
         "year":1995,"status":"pending","outcome":"active","state":"pending","seasons":[],
         "season_progress":[],"source":"direct","requested_by_user_id":"1",
         "requested_by_profile_id":"p-owner","is_anime":false,"targets":[],
         "created_at":"2026-01-02T03:04:05.678Z","updated_at":"2026-01-02T03:04:05.678Z"}
        """)
        XCTAssertEqual(record.id, "r-new")
        XCTAssertEqual(record.status, .pending)
        XCTAssertEqual(record.outcome, .active)
        XCTAssertEqual(record.targets, [])
        XCTAssertEqual(record.createdAt.timeIntervalSince1970, 1_767_323_045.678, accuracy: 0.001)
        XCTAssertNil(record.completedAt)
    }

    func testCreateBodyUsesSnakeCaseAndLeavesOutMissingFields() throws {
        let input = CreateRequestInput(
            mediaType: .series, tmdbId: 1399, tvdbId: 121361, imdbId: nil, title: "Example Series",
            year: 2011, overview: nil, posterPath: "/poster.jpg", backdropPath: nil
        )
        let data = try SiloRequestsCoding.encoder.encode(input)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["media_type", "tmdb_id", "tvdb_id", "title", "year", "poster_path"])
        XCTAssertEqual(object["media_type"] as? String, "series")
        XCTAssertEqual(object["tmdb_id"] as? Int, 1399)
        // No seasons, so Silo requests every aired season not yet in the library.
        XCTAssertNil(object["seasons"])
    }
}
