import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// My Requests and Calendar Trending's request actions: Silo's `mine` and
/// `cancel` routes, the Seerr client's list and cancel, the rules that
/// decide what is offered, and what is dropped after an account switch.
final class MyRequestsTests: XCTestCase {
    private func record(
        _ id: String = "r-1", status: RequestStatus = .pending, outcome: RequestOutcome = .active,
        type: RequestMediaType = .movie, libraryID: String? = nil
    ) -> MediaRequest {
        MediaRequest(
            id: id, mediaType: type, tmdbId: 949, title: "Heat", year: 1995, overview: nil,
            posterPath: "/heat.jpg", backdropPath: nil, status: status, outcome: outcome, targets: nil,
            libraryContentId: libraryID, lastError: nil,
            createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2), completedAt: nil
        )
    }

    #if os(iOS)
    func testRequestAlertDoesNotAnnounceExistingItemsOrReannounceAfterRelaunch() throws {
        var state = RequestAlertSnapshot(source: "one")
        XCTAssertFalse(state.observe("present", playable: true))
        XCTAssertFalse(state.observe("missing", playable: false))
        // No observation on a failed lookup. The previous baseline survives.
        let saved = try JSONEncoder().encode(state)
        var restored = try JSONDecoder().decode(RequestAlertSnapshot.self, from: saved)
        XCTAssertTrue(restored.observe("missing", playable: true))
        XCTAssertFalse(restored.observe("missing", playable: true))
        XCTAssertFalse(restored.observe("present", playable: false))
        XCTAssertFalse(restored.observe("present", playable: true))
    }

    func testUnknownSourceAndOldTrackingRecords() {
        for status in [RequestsFeatureStore.Availability.failed, .unknown] {
            XCTAssertTrue(RequestAlertScanner.pending(provider: .silo, status: status))
            XCTAssertFalse(RequestAlertScanner.pending(provider: .emby, status: status))
            XCTAssertFalse(RequestAlertScanner.pending(provider: .jellyfin, status: status))
        }
        var state = RequestAlertSnapshot(source: "one")
        state.seen = ["old": .distantPast, "new": Date()]
        state.finished = ["old"]
        state.waiting = ["new"]
        state.progress["old"] = .init()
        state.prune(now: Date())
        XCTAssertTrue(state.finished.isEmpty)
        XCTAssertTrue(state.progress.isEmpty)
        XCTAssertEqual(state.waiting, ["new"])
    }

    @MainActor
    func testRequestScanResumesAfterInsertionsAndExpiredCursor() async throws {
        var rows = (1...6).map { MyMediaRequest(request: record(String($0)), canCancel: false, isOwn: true) }
        var visited: [String] = []
        var snapshot: Data?
        var playable = false
        func step() async throws -> RequestAlertScanner.Result {
            let result = await RequestAlertScanner.scan(previous: snapshot, source: "one", page: { cursor in
                if let cursor {
                    XCTAssertEqual(cursor, "next")
                    throw HTTPError.http(statusCode: 400, body: nil)
                }
                return MyMediaRequestsPage(requests: rows, nextCursor: "next")
            }, lookup: { request, _ in
                visited.append(request.id)
                return .observed(playable ? AvailabilityHit(contentID: request.id, seriesID: nil, season: nil, episode: nil) : nil)
            })
            let value = try XCTUnwrap(result)
            snapshot = value.0
            return value
        }
        _ = try await step()
        XCTAssertEqual(visited, ["1", "2", "3", "4"])
        rows.insert(MyMediaRequest(request: record("new"), canCancel: false, isOwn: true), at: 0)
        _ = try await step()
        XCTAssertEqual(visited, ["1", "2", "3", "4", "5", "6"])
        let expired = try await step()
        XCTAssertTrue(expired.2)
        playable = true
        let result = try await step()
        // The newly inserted row is already playable. Only observed transitions count.
        XCTAssertEqual(result.1.map(\.contentID), ["1", "2", "3"])
        XCTAssertEqual(result.1.first?.requestedTMDbID, 949)
    }

    @MainActor
    func testHiddenSiloIDFallsBackToVerifiedSearchAndSkipsPlaceholders() async throws {
        let request = record(libraryID: "hidden")
        var progress = RequestAlertSnapshot.Lookup()
        var library = RequestAlertScanner.Library(search: { _, offset in
            offset == 0 ? (["a", "b", "c", "d", "e"], true) : (["e", "movie.1"], false)
        }, matches: { id, _ in
            if id == "hidden" { throw HTTPError.http(statusCode: 404, body: nil) }
            return id == "movie.1"
        }, seasons: { _ in [] }, episodes: { _, _ in [] }, check: { _ in false })
        guard case .more = try await RequestAlertScanner.resolve(request, progress: &progress, library: library) else {
            return XCTFail("A partial search is not evidence of absence")
        }
        XCTAssertEqual(progress.searchOffset, 5)
        guard case .more = try await RequestAlertScanner.resolve(request, progress: &progress, library: library) else {
            return XCTFail("A resumed negative must not arm the alert")
        }
        guard case .observed(nil) = try await RequestAlertScanner.resolve(
            request, progress: &progress, library: library, passes: 3
        ) else { return XCTFail("A complete fresh search should arm the alert") }
        library.check = { _ in true }
        guard case .observed(let hit) = try await RequestAlertScanner.resolve(request, progress: &progress, library: library, passes: 3) else {
            return XCTFail("Expected a match")
        }
        XCTAssertEqual(hit?.contentID, "movie.1")
    }

    @MainActor
    func testSeriesRequestContinuesPastFirstTwoSeasonsAndPlaceholderEpisodes() async throws {
        var request = record(type: .series, libraryID: "series")
        request.seasons = [2, 3, 4]
        var progress = RequestAlertSnapshot.Lookup()
        var visited: [Int] = []
        let library = RequestAlertScanner.Library(search: { _, _ in
            XCTFail("Direct match should skip search")
            return ([], false)
        }, matches: { id, _ in id == "series" }, seasons: { _ in [4, 2, 3, 1] }, episodes: { id, number in
            visited.append(number)
            guard number == 4 else { return [] }
            return (1...5).map { AvailabilityHit(contentID: String($0), seriesID: id, season: number, episode: $0) }
        }, check: { $0.episode == 5 })
        for _ in 0..<2 {
            guard case .more = try await RequestAlertScanner.resolve(request, progress: &progress, library: library) else {
                return XCTFail("Expected a partial check")
            }
        }
        guard case .observed(let hit) = try await RequestAlertScanner.resolve(request, progress: &progress, library: library) else {
            return XCTFail("Expected a verified episode")
        }
        XCTAssertEqual(visited, [2, 3, 4, 4])
        XCTAssertEqual(hit?.episode, 5)
    }

    @MainActor
    func testSuccessivePagesReturnToHeadAndSourceSwitchStartsSilently() async throws {
        let first = MyMediaRequest(request: record("first"), canCancel: false, isOwn: true)
        let second = MyMediaRequest(request: record("second"), canCancel: false, isOwn: true)
        var previous: Data?
        var cursors: [String?] = []
        for pass in 0...4 {
            let result = await RequestAlertScanner.scan(previous: previous, source: pass == 4 ? "other" : "one",
                page: { cursor in
                    cursors.append(cursor)
                    return MyMediaRequestsPage(requests: [cursor == nil ? first : second], nextCursor: cursor == nil ? "b" : nil)
                }, lookup: { request, _ in
                    .observed(pass < 2 ? nil : AvailabilityHit(contentID: request.id, seriesID: nil, season: nil, episode: nil))
                })
            let (snapshot, hits, _) = try XCTUnwrap(result)
            previous = snapshot
            XCTAssertEqual(hits.map(\.contentID), pass == 2 ? ["first"] : pass == 3 ? ["second"] : [])
        }
        XCTAssertEqual(cursors, [nil, "b", nil, "b", nil])
    }

    @MainActor
    func testWholeSeriesWithNoSeasonSelectionStartsAtEarliestRegularSeason() async throws {
        for selection in [nil, []] as [[Int]?] {
            var request = record(type: .series, libraryID: "series")
            request.seasons = selection
            var progress = RequestAlertSnapshot.Lookup()
            let library = RequestAlertScanner.Library(search: { _, _ in ([], false) },
                matches: { _, _ in true }, seasons: { _ in [5, 0, 1] },
                episodes: { id, season in
                    [AvailabilityHit(contentID: "first", seriesID: id, season: season, episode: 1)]
                }, check: { _ in true })
            guard case .observed(let hit) = try await RequestAlertScanner.resolve(request, progress: &progress, library: library) else {
                return XCTFail("Expected a verified episode")
            }
            XCTAssertEqual(hit?.season, 1)
        }
    }

    @MainActor
    func testShiftedSearchAndResumedEpisodeNegativesCannotArm() async throws {
        var progress = RequestAlertSnapshot.Lookup(searchOffset: 8, boundary: "old")
        let library = RequestAlertScanner.Library(search: { _, offset in
            XCTAssertTrue(offset == 7 || offset == 0)
            return (offset == 7 ? ["different"] : [], false)
        }, matches: { _, request in request.mediaType == .series }, seasons: { _ in [1] },
           episodes: { id, season in
               (1...5).map { AvailabilityHit(contentID: String($0), seriesID: id, season: season, episode: $0) }
           }, check: { _ in false })
        let series = record(type: .series, libraryID: "series")
        for request in [record(libraryID: "hidden"), series, series] {
            guard case .more = try await RequestAlertScanner.resolve(request, progress: &progress, library: library) else {
                return XCTFail("A stale observation cannot arm a request")
            }
            XCTAssertEqual(progress.searchOffset, 0)
        }
        XCTAssertEqual(progress.episodeIndex, 0)
    }

    @MainActor
    func testUnreadableMatchingSeriesDoesNotArmOrHideAnotherMatch() async throws {
        let request = record(type: .series, libraryID: "a")
        var progress = RequestAlertSnapshot.Lookup()
        var library = RequestAlertScanner.Library(search: { _, _ in (["a"], false) },
            matches: { _, _ in true }, seasons: { id in
                if id == "a" { throw HTTPError.http(statusCode: 404, body: nil) }
                return [1]
            }, episodes: { id, season in
                [1, 2].map { AvailabilityHit(contentID: String($0), seriesID: id, season: season, episode: $0) }
            }, check: { hit in
                if hit.episode == 1 { throw HTTPError.http(statusCode: 404, body: nil) }
                return true
            })
        guard case .more = try await RequestAlertScanner.resolve(request, progress: &progress, library: library) else {
            return XCTFail("A failed read is not absence")
        }
        library.search = { _, _ in (["a", "b"], false) }
        guard case .observed(let hit) = try await RequestAlertScanner.resolve(request, progress: &progress, library: library) else {
            return XCTFail("Expected the later playable match")
        }
        XCTAssertEqual(hit?.seriesID, "b")
        XCTAssertEqual(hit?.episode, 2)
    }

    @MainActor
    func testChangedSeasonAndEpisodeListsRestartPartialChecks() async throws {
        let request = record(type: .series, libraryID: "series")
        for changeSeason in [false, true] {
            var changed = false
            var progress = RequestAlertSnapshot.Lookup()
            let library = RequestAlertScanner.Library(search: { _, _ in ([], false) },
                matches: { _, _ in true }, seasons: { _ in
                    changeSeason ? (changed ? [1, 2, 3, 4] : [2, 3, 4]) : [1]
                }, episodes: { id, season in
                    guard season == 1 else { return [] }
                    return (1...6).filter { !changed || $0 != 1 }.map {
                        AvailabilityHit(contentID: String($0), seriesID: id, season: season, episode: $0)
                    }
                }, check: { $0.episode == 5 })
            guard case .more = try await RequestAlertScanner.resolve(request, progress: &progress, library: library) else {
                return XCTFail("Expected a partial pass")
            }
            changed = true
            guard case .observed(let hit) = try await RequestAlertScanner.resolve(request, progress: &progress, library: library) else {
                return XCTFail("Expected the newly visible candidate")
            }
            XCTAssertEqual(hit?.episode, 5)
        }
    }

    func testRequestAlertsRequireOwnershipAndActiveOutcomeEvenAfterCompletion() {
        let completed = record(status: .completed)
        XCTAssertFalse(RequestAlertScanner.eligible(MyMediaRequest(
            request: completed, canCancel: false, isOwn: true, requires4K: true
        )))
        XCTAssertTrue(RequestAlertScanner.eligible(MyMediaRequest(request: completed, canCancel: false, isOwn: true)))
        XCTAssertFalse(RequestAlertScanner.eligible(MyMediaRequest(request: completed, canCancel: false, isOwn: false)))
        XCTAssertFalse(RequestAlertScanner.eligible(MyMediaRequest(
            request: completed, canCancel: false, isOwn: true, hasTitle: false
        )))
        for outcome in [RequestOutcome.cancelled, .declined, .failed, .unknown] {
            let request = record(status: .completed, outcome: outcome)
            XCTAssertFalse(RequestAlertScanner.eligible(MyMediaRequest(request: request, canCancel: false, isOwn: true)))
        }
    }
    #endif

    // MARK: - Rules

    func testCancelIsOfferedOnlyForAnOwnPendingActiveRequest() {
        XCTAssertTrue(MyMediaRequest.canCancel(status: .pending, outcome: .active, isOwn: true))
        XCTAssertFalse(MyMediaRequest.canCancel(status: .pending, outcome: .active, isOwn: false))
        for status in [RequestStatus.approved, .queued, .downloading, .completed, .failed, .unknown] {
            XCTAssertFalse(MyMediaRequest.canCancel(status: status, outcome: .active, isOwn: true), "\(status)")
        }
        for outcome in [RequestOutcome.declined, .cancelled, .failed, .unknown] {
            XCTAssertFalse(MyMediaRequest.canCancel(status: .pending, outcome: outcome, isOwn: true), "\(outcome)")
        }
    }

    func testStatusNamesFollowTheOutcomeThenTheStatus() {
        XCTAssertEqual(MyRequestStatus(status: .pending, outcome: .active), .pending)
        for status in [RequestStatus.approved, .queued, .downloading, .unknown] {
            XCTAssertEqual(MyRequestStatus(status: status, outcome: .active), .approved, "\(status)")
        }
        XCTAssertEqual(MyRequestStatus(status: .completed, outcome: .active), .available)
        XCTAssertEqual(MyRequestStatus(status: .failed, outcome: .active), .failed)
        XCTAssertEqual(MyRequestStatus(status: .downloading, outcome: .declined), .declined)
        XCTAssertEqual(MyRequestStatus(status: .pending, outcome: .cancelled), .cancelled)
        XCTAssertEqual(MyRequestStatus(status: .completed, outcome: .failed), .failed)
        XCTAssertEqual(MyRequestStatus(status: .pending, outcome: .unknown), .pending)
        XCTAssertEqual(
            [MyRequestStatus.pending, .approved, .available, .declined].map(\.label),
            ["Pending", "Approved", "Available", "Declined"]
        )
    }

    /// Silo's own requests win whenever Silo says they're usable, with or
    /// without a Seerr connection, and a refused profile gets neither.
    func testSiloWinsOverAConfiguredSeerrConnection() {
        typealias Source = MediaRequestsSource
        XCTAssertEqual(Source.backend(for: .usable, isSilo: true, hasSeerr: true), .silo)
        XCTAssertEqual(Source.backend(for: .usable, isSilo: true, hasSeerr: false), .silo)
        XCTAssertEqual(Source.backend(for: .unavailable, isSilo: true, hasSeerr: true), .seerr)
        XCTAssertNil(Source.backend(for: .unavailable, isSilo: true, hasSeerr: false))
        XCTAssertNil(Source.backend(for: .denied, isSilo: true, hasSeerr: true))
        // Emby and Jellyfin never have Silo's requests.
        XCTAssertEqual(Source.backend(for: .unavailable, isSilo: false, hasSeerr: true), .seerr)
        XCTAssertNil(Source.backend(for: .unavailable, isSilo: false, hasSeerr: false))
    }

    func testACancelledRecordFreesTheTitleOnOtherScreens() {
        let cancelled = record().cancelled(at: Date(timeIntervalSince1970: 9))
        XCTAssertEqual(cancelled.outcome, .cancelled)
        XCTAssertEqual(cancelled.id, "r-1")
        XCTAssertEqual(cancelled.updatedAt, Date(timeIntervalSince1970: 9))
        let state = RequestRecordPatch.state(for: cancelled)
        XCTAssertTrue(state.requestable)
        XCTAssertNil(state.status)
    }

    func testARequestBecomesTheSameCardSearchShows() {
        let pending = record().cardResult
        XCTAssertEqual(pending.id, "movie:949")
        XCTAssertEqual(pending.posterPath, "/heat.jpg")
        XCTAssertEqual(pending.availability, .missing)
        XCTAssertEqual(record(status: .completed).cardResult.availability, .available)
        XCTAssertEqual(record(status: .completed, outcome: .failed).cardResult.availability, .missing)
    }

    @MainActor
    func testLibraryLookupSkipsStaleAndRepeatedIDsAndChecksTheTitleIdentity() async throws {
        let item = try JSONDecoder().decode(ItemDetail.self, from: Data("""
        {"contentId":"film","title":"Heat","type":"movie","tmdbId":"949"}
        """.utf8))
        var checked: [String] = []
        let result = await RequestLibraryLookup.find(
            preferred: ["stale"], search: { ["../bad", "stale", "other", "film"] },
            matches: { id in
                checked.append(id)
                if id == "stale" { throw HTTPError.invalidResponse }
                return RequestLibraryLookup.matches(item, id: id, type: .movie, tmdbId: 949)
            }
        )
        XCTAssertEqual(result, "film")
        XCTAssertEqual(checked, ["stale", "other", "film"])
        XCTAssertFalse(RequestLibraryLookup.matches(item, id: "film", type: .series, tmdbId: 949))
        XCTAssertFalse(RequestLibraryLookup.matches(item, id: "film", type: .movie, tmdbId: 950))
    }

    // MARK: - Calendar Trending

    func testATrendingTitleInTheLibraryOpensThereAndIsNotRequested() {
        for hasBackend in [true, false] {
            XCTAssertEqual(
                TrendingTitleAction.resolve(kind: .movie, tmdbId: 949, libraryContentId: "c-9", hasRequestBackend: hasBackend),
                .openInLibrary(contentId: "c-9")
            )
        }
    }

    func testATrendingTitleOutsideTheLibraryCanBeRequestedOnlyWithABackend() {
        XCTAssertEqual(
            TrendingTitleAction.resolve(kind: .movie, tmdbId: 949, libraryContentId: nil, hasRequestBackend: true),
            .request(mediaType: .movie, tmdbId: 949)
        )
        XCTAssertEqual(
            TrendingTitleAction.resolve(kind: .series, tmdbId: 1399, libraryContentId: "", hasRequestBackend: true),
            .request(mediaType: .series, tmdbId: 1399)
        )
        XCTAssertNil(TrendingTitleAction.resolve(kind: .movie, tmdbId: 949, libraryContentId: nil, hasRequestBackend: false))
        XCTAssertNil(TrendingTitleAction.resolve(kind: .movie, tmdbId: 0, libraryContentId: nil, hasRequestBackend: true))
    }

    func testAFilteredTrendingListLeadsWithPopularTitlesAndShowsEachOnce() {
        func title(_ id: Int, _ kind: TrendingTitle.Kind = .movie) -> TrendingTitle {
            TrendingTitle(tmdbId: id, kind: kind, title: "Title \(id)", overview: nil, posterURL: nil, day: Date(timeIntervalSince1970: 0))
        }
        let mixed = TrendingTitle.mixed([title(1), title(2)], [title(2), title(3), title(1, .series)])
        XCTAssertEqual(mixed.map(\.id), ["movie:1", "movie:2", "movie:3", "series:1"])
    }

    // MARK: - Silo coding

    func testMinePageDecodesAndOffersCancelForPendingRequests() throws {
        let page = try SiloRequestsCoding.decoder.decode(SiloMyRequestsPage.self, from: Data("""
        {"items":[
          {"id":"r-2","provider":"tmdb","media_type":"movie","tmdb_id":949,"title":"Heat","year":1995,
           "poster_path":"/heat.jpg","status":"pending","outcome":"active","state":"pending","seasons":[],
           "season_progress":[],"source":"direct","is_anime":false,"targets":[],
           "created_at":"2026-01-02T03:04:05.678Z","updated_at":"2026-01-02T03:04:05.678Z"},
          {"id":"r-1","provider":"tmdb","media_type":"series","tmdb_id":1399,"title":"Example Series",
           "status":"downloading","outcome":"active","state":"processing","seasons":[1],
           "season_progress":[],"source":"direct","is_anime":false,
           "targets":[{"id":"4","request_id":"r-1","quality":"1080p","is_anime":false,"status":"downloading",
                       "created_at":"2026-01-02T03:04:05.678Z","updated_at":"2026-01-02T03:04:05.678Z"}],
           "created_at":"2026-01-01T03:04:05.678Z","updated_at":"2026-01-02T03:04:05.678Z"},
          {"id":"r-0","provider":"tmdb","media_type":"movie","tmdb_id":2,"title":"Declined","status":"pending",
           "outcome":"declined","outcome_reason":"No room","state":"declined","seasons":[],"season_progress":[],
           "source":"direct","is_anime":false,"targets":[],
           "created_at":"2026-01-01T03:04:05.678Z","updated_at":"2026-01-02T03:04:05.678Z"}
        ],"page":{"has_more":true,"next_cursor":"eyJvIjo1MH0"}}
        """.utf8))
        let mine = page.myRequests
        XCTAssertEqual(mine.requests.map(\.id), ["r-2", "r-1", "r-0"])
        XCTAssertEqual(mine.requests.map(\.canCancel), [true, false, false])
        XCTAssertTrue(mine.requests.allSatisfy(\.isOwn))
        XCTAssertEqual(mine.requests[1].request.seasons, [1])
        XCTAssertEqual(mine.requests[1].request.mediaType, .series)
        XCTAssertEqual(mine.requests[1].request.targets?.first?.status, .downloading)
        XCTAssertEqual(mine.requests[2].request.outcome, .declined)
        XCTAssertEqual(mine.nextCursor, "eyJvIjo1MH0")
    }

    func testTheLastMinePageHasNoCursor() throws {
        func cursor(_ json: String) throws -> String? {
            try SiloRequestsCoding.decoder.decode(SiloMyRequestsPage.self, from: Data(json.utf8)).myRequests.nextCursor
        }
        XCTAssertNil(try cursor(#"{"items":[]}"#))
        XCTAssertNil(try cursor(#"{"items":[],"page":{"has_more":false}}"#))
        XCTAssertNil(try cursor(#"{"items":[],"page":{"has_more":false,"next_cursor":"stale"}}"#))
    }

    func testCancelBodyIsEmptyWithoutAReason() throws {
        let empty = try SiloRequestsCoding.encoder.encode(CancelRequestInput(reason: nil))
        XCTAssertEqual(String(decoding: empty, as: UTF8.self), "{}")
        let reasoned = try SiloRequestsCoding.encoder.encode(CancelRequestInput(reason: "Changed my mind"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: reasoned) as? [String: String])
        XCTAssertEqual(object, ["reason": "Changed my mind"])
    }

    func testCancelPathEscapesTheRequestIDAsOneSegment() {
        XCTAssertEqual(VividAPI.siloCancelRequestPath(id: "1834729"), "/api/v2/requests/1834729/cancel")
        XCTAssertEqual(VividAPI.siloCancelRequestPath(id: "a/b?c#d"), "/api/v2/requests/a%2Fb%3Fc%23d/cancel")
        XCTAssertEqual(VividAPI.siloCancelRequestPath(id: "../status"), "/api/v2/requests/..%2Fstatus/cancel")
        XCTAssertNil(VividAPI.siloCancelRequestPath(id: ""))
        // Dot segments would resolve to another route.
        XCTAssertNil(VividAPI.siloCancelRequestPath(id: "."))
        XCTAssertNil(VividAPI.siloCancelRequestPath(id: ".."))
        XCTAssertEqual(VividAPI.siloCancelRequestPath(id: "..."), "/api/v2/requests/.../cancel")
        XCTAssertEqual(VividAPI.siloCancelRequestPath(id: "r.1"), "/api/v2/requests/r.1/cancel")
    }

    // MARK: - Silo routes

    private static let requestJSON = """
    {"id":"r-1","provider":"tmdb","media_type":"movie","tmdb_id":949,"title":"Heat","status":"pending",
     "outcome":"OUTCOME","state":"pending","seasons":[],"season_progress":[],"source":"direct",
     "is_anime":false,"targets":[],"created_at":"2026-01-02T03:04:05.678Z","updated_at":"2026-01-02T03:04:05.678Z"}
    """

    func testSiloRequestCallsUseTheSignedV2Routes() async throws {
        let api = await makeSiloAPI(serverID: "server-a")
        let active = Self.requestJSON.replacingOccurrences(of: "OUTCOME", with: "active")
        let cancelled = Self.requestJSON.replacingOccurrences(of: "OUTCOME", with: "cancelled")
        RequestsStub.configure { request in
            switch (request.httpMethod ?? "", request.url!.path) {
            case ("GET", "/api/v2/system/info"): return (200, #"{"api_major":2}"#)
            case ("GET", "/api/v2/requests/status"):
                return (200, #"{"state":"available","allowed":true,"requests_enabled":true}"#)
            case ("GET", "/api/v2/requests/search"):
                return (200, #"{"page":1,"total_pages":1,"total_results":0,"results":[]}"#)
            case ("GET", "/api/v2/requests/detail/movie/949"):
                return (200, #"{"media_type":"movie","tmdb_id":949,"title":"Heat","availability":"missing","request":{"requestable":true}}"#)
            case ("POST", "/api/v2/requests"): return (201, active)
            case ("GET", "/api/v2/requests/mine"): return (200, #"{"items":[\#(active)],"page":{"has_more":false}}"#)
            case ("POST", "/api/v2/requests/r-1/cancel"): return (200, cancelled)
            default: throw URLError(.badURL)
            }
        }

        let status = try await api.siloRequestsStatus()
        XCTAssertEqual(status?.isUsable, true)
        _ = try await api.siloRequestsSearch("heat & more", mediaType: .movie)
        let detail = try await api.siloRequestDetail(type: .movie, tmdbId: 949)
        XCTAssertEqual(detail?.title, "Heat")
        let created = try await api.siloCreateRequest(CreateRequestInput(
            mediaType: .movie, tmdbId: 949, tvdbId: nil, imdbId: nil, title: "Heat", year: 1995,
            overview: nil, posterPath: nil, backdropPath: nil
        ))
        XCTAssertEqual(created?.id, "r-1")
        let mine = try await api.siloMyRequests()
        XCTAssertEqual(mine?.items.map(\.id), ["r-1"])
        _ = try await api.siloMyRequests(cursor: "next page", limit: 500)
        let withdrawn = try await api.siloCancelRequest(id: "r-1")
        XCTAssertEqual(withdrawn?.outcome, .cancelled)

        let requests = RequestsStub.requests().filter { $0.url!.path != "/api/v2/system/info" }
        XCTAssertEqual(requests.map { "\($0.httpMethod ?? "") \($0.url!.path)" }, [
            "GET /api/v2/requests/status",
            "GET /api/v2/requests/search",
            "GET /api/v2/requests/detail/movie/949",
            "POST /api/v2/requests",
            "GET /api/v2/requests/mine",
            "GET /api/v2/requests/mine",
            "POST /api/v2/requests/r-1/cancel",
        ])
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fake")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "profile-a")
        }
        func query(_ request: URLRequest) -> [String: String] {
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        }
        XCTAssertEqual(query(requests[1]), ["q": "heat & more", "media_type": "movie", "page": "1"])
        XCTAssertEqual(query(requests[4]), ["limit": "50"])
        XCTAssertEqual(query(requests[5]), ["limit": "50", "cursor": "next page"])

        let createBody = try XCTUnwrap(RequestsStub.body(of: requests[3]))
        let createObject = try XCTUnwrap(JSONSerialization.jsonObject(with: createBody) as? [String: Any])
        XCTAssertEqual(createObject["media_type"] as? String, "movie")
        XCTAssertEqual(createObject["tmdb_id"] as? Int, 949)
        XCTAssertEqual(requests[6].value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(RequestsStub.body(of: requests[6]).map { String(decoding: $0, as: UTF8.self) }, "{}")
    }

    /// Silo's request routes are never sent to an Emby or Jellyfin server.
    func testEmbyAndJellyfinAccountsSendNoSiloRequestCalls() async throws {
        for serverID in ["emby:server-b", "jellyfin:server-c"] {
            let api = await makeSiloAPI(serverID: serverID)
            RequestsStub.configure { _ in (200, "{}") }
            let status = try await api.siloRequestsStatus()
            let search = try await api.siloRequestsSearch("heat", mediaType: .all)
            let detail = try await api.siloRequestDetail(type: .movie, tmdbId: 949)
            let mine = try await api.siloMyRequests()
            let cancelled = try await api.siloCancelRequest(id: "r-1")
            XCTAssertNil(status, serverID)
            XCTAssertNil(search, serverID)
            XCTAssertNil(detail, serverID)
            XCTAssertNil(mine, serverID)
            XCTAssertNil(cancelled, serverID)
            XCTAssertTrue(RequestsStub.requests().isEmpty, serverID)
        }
    }

    /// A v1-only Silo server has no requests in Vivid.
    func testAV1SiloServerSendsNoRequestCalls() async throws {
        let api = await makeSiloAPI(serverID: "server-a")
        RequestsStub.configure { request in
            request.url!.path == "/api/v2/system/info" ? (404, "{}") : (500, "{}")
        }
        let mine = try await api.siloMyRequests()
        let cancelled = try await api.siloCancelRequest(id: "r-1")
        XCTAssertNil(mine)
        XCTAssertNil(cancelled)
        XCTAssertFalse(RequestsStub.requests().contains { $0.url!.path.hasPrefix("/api/v2/requests") })
    }

    private func makeSiloAPI(serverID: String) async -> VividAPI {
        let name = "MyRequestsTests." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        let tokens = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                                defaults: SharedDefaults(suite: suite, standard: suite))
        await tokens.switchActiveServer(serverId: serverID)
        await tokens.setServerUrl("http://silo-requests-test.invalid")
        await tokens.setProfileId("profile-a")
        await tokens.saveTokens(accessToken: "fake", refreshToken: "dummy")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestsStub.self]
        let session = URLSession(configuration: config)
        addTeardownBlock {
            session.invalidateAndCancel()
            UserDefaults().removePersistentDomain(forName: name)
        }
        let http = HTTPClient(apiDiscovery: SiloAPIDiscovery(), session: session, tokenStore: tokens)
        return VividAPI(http: http, tokenStore: tokens)
    }

    // MARK: - Seerr

    private func makeSeerrClient(titleCacheLimit: Int = 300) throws -> TVSeerrClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestsStub.self]
        return try TVSeerrClient(
            configuration: TVSeerrConfiguration(
                url: "https://seerr-test.invalid/base", username: "person@example.invalid", password: "fake-test-only"),
            sessionConfiguration: config,
            titleCacheLimit: titleCacheLimit
        )
    }

    /// Answers the login, a list of movie requests for each `skip`, and a
    /// detail named after its TMDb ID.
    private static func configureSeerrList(total: Int, pages: [String: [Int]]) {
        RequestsStub.configure { request in
            let path = request.url!.path
            if path == "/base/api/v1/auth/local" { return (200, #"{"id":7,"permissions":32}"#) }
            if path == "/base/api/v1/user/7/requests" {
                let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let skip = items.first { $0.name == "skip" }?.value ?? "0"
                let results = (pages[skip] ?? []).enumerated().map { index, tmdbId in
                    #"{"id":\#(1000 - index),"status":1,"type":"movie","media":{"tmdbId":\#(tmdbId),"mediaType":"movie","status":2},"requestedBy":{"id":7}}"#
                }
                return (200, #"{"pageInfo":{"results":\#(total)},"results":[\#(results.joined(separator: ","))]}"#)
            }
            if path.hasPrefix("/base/api/v1/movie/") {
                let id = path.split(separator: "/").last.map(String.init) ?? ""
                return (200, #"{"id":\#(id),"title":"Movie \#(id)"}"#)
            }
            throw URLError(.badURL)
        }
    }

    private static func detailCount(_ tmdbId: Int? = nil) -> Int {
        RequestsStub.requests().filter { request in
            let path = request.url!.path
            return tmdbId.map { path == "/base/api/v1/movie/\($0)" } ?? path.hasPrefix("/base/api/v1/movie/")
        }.count
    }

    /// Making room in the title cache keeps the titles the page being
    /// shown needs, so none of its cards turn into "Untitled".
    func testACachedTitleSurvivesTheCacheFillingUp() async throws {
        Self.configureSeerrList(total: 4, pages: ["0": [603, 604], "2": [603, 605]])
        let client = try makeSeerrClient(titleCacheLimit: 2)
        let first = try await client.myRequests()
        XCTAssertEqual(first.requests.map(\.request.title), ["Movie 603", "Movie 604"])
        XCTAssertEqual(first.nextCursor, "2")

        let second = try await client.myRequests(skip: 2)
        XCTAssertEqual(second.requests.map(\.request.title), ["Movie 603", "Movie 605"])
        XCTAssertEqual(Self.detailCount(603), 1)
        XCTAssertEqual(Self.detailCount(), 3)
    }

    /// A server that ignores `take` still gets one page's worth of lookups.
    func testAnOverlongSeerrPageIsCutToThePageSize() async throws {
        Self.configureSeerrList(total: 25, pages: ["0": Array(1...25)])
        let client = try makeSeerrClient()
        let page = try await client.myRequests()
        XCTAssertEqual(page.requests.count, TVSeerrClient.myRequestsPageSize)
        XCTAssertEqual(page.requests.map(\.request.tmdbId), Array(1...20))
        XCTAssertEqual(Self.detailCount(), 20)
        XCTAssertEqual(page.nextCursor, "20")
        XCTAssertFalse(page.requests.contains { $0.request.title == "Untitled" })
    }

    func testSeerrStatusesMapToTheSharedStatusAndOutcome() {
        func state(_ request: Int, _ media: Int?) -> MyRequestStatus {
            let mapped = TVSeerrClient.recordState(request: request, media: media)
            return MyRequestStatus(status: mapped.status, outcome: mapped.outcome)
        }
        XCTAssertEqual(state(1, 2), .pending)
        XCTAssertEqual(state(2, 3), .approved)
        XCTAssertEqual(state(2, 4), .approved)
        XCTAssertEqual(state(2, 5), .available)
        XCTAssertEqual(state(3, 1), .declined)
        XCTAssertEqual(state(4, nil), .failed)
        XCTAssertEqual(state(5, nil), .available)
    }

    /// The list is the signed-in user's own (`/user/{id}/requests`, with the
    /// ID from the login reply), titles are looked up once each, and Cancel
    /// is offered only for the user's own pending requests.
    func testSeerrListsTheSignedInUsersRequestsAndResolvesTitlesOnce() async throws {
        RequestsStub.configure { request in
            switch (request.httpMethod ?? "", request.url!.path) {
            case ("POST", "/base/api/v1/auth/local"): return (200, #"{"id":7,"permissions":32}"#)
            case ("GET", "/base/api/v1/user/7/requests"):
                return (200, """
                {"pageInfo":{"pages":1,"pageSize":20,"results":3,"page":1},"results":[
                {"id":91,"status":1,"is4k":false,"type":"movie","createdAt":"2026-01-02T03:04:05.000Z",
                 "updatedAt":"2026-01-03T03:04:05.000Z","media":{"tmdbId":603,"mediaType":"movie","status":2},
                 "requestedBy":{"id":7}},
                {"id":90,"status":2,"type":"tv","seasons":[{"seasonNumber":2}],"media":{"tmdbId":8,"mediaType":"tv","status":5},"requestedBy":{"id":7}},
                {"id":89,"status":1,"is4k":true,"type":"movie","media":{"tmdbId":603,"mediaType":"movie","status":2},
                 "requestedBy":{"id":9}}]}
                """)
            case ("GET", "/base/api/v1/movie/603"):
                return (200, #"{"id":603,"title":"Movie","releaseDate":"1999-03-31","posterPath":"/p.jpg"}"#)
            case ("GET", "/base/api/v1/tv/8"): return (200, #"{"id":8,"name":"Series"}"#)
            default: throw URLError(.badURL)
            }
        }
        let client = try makeSeerrClient()
        let page = try await client.myRequests()
        XCTAssertEqual(page.requests.map(\.id), ["91", "90", "89"])
        XCTAssertNil(page.nextCursor)
        XCTAssertEqual(page.requests.map(\.request.title), ["Movie", "Series", "Movie"])
        XCTAssertEqual(page.requests.map(\.request.mediaType), [.movie, .series, .movie])
        XCTAssertEqual(page.requests[0].request.posterPath, "/p.jpg")
        XCTAssertEqual(page.requests[0].request.year, 1999)
        XCTAssertEqual(page.requests[0].request.createdAt.timeIntervalSince1970, 1_767_323_045, accuracy: 0.001)
        XCTAssertEqual(page.requests.map { MyRequestStatus(status: $0.request.status, outcome: $0.request.outcome) },
                       [.pending, .available, .pending])
        // Own and pending; own but approved; pending but someone else's.
        XCTAssertEqual(page.requests.map(\.canCancel), [true, false, false])
        XCTAssertEqual(page.requests.map(\.isOwn), [true, true, false])
        XCTAssertEqual(page.requests.map(\.requires4K), [false, false, true])
        XCTAssertEqual(page.requests[1].request.seasons, [2])

        _ = try await client.myRequests()
        let requests = RequestsStub.requests()
        XCTAssertEqual(requests.filter { $0.url!.path == "/base/api/v1/movie/603" }.count, 1)
        XCTAssertEqual(requests.filter { $0.url!.path == "/base/api/v1/tv/8" }.count, 1)
        XCTAssertEqual(requests.filter { $0.url!.path == "/base/api/v1/auth/local" }.count, 1)
        let list = try XCTUnwrap(requests.first { $0.url!.path == "/base/api/v1/user/7/requests" })
        let items = URLComponents(url: list.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(Set(items), [URLQueryItem(name: "take", value: "20"), URLQueryItem(name: "skip", value: "0")])
        for request in requests {
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Api-Key"))
        }
    }

    func testSeerrCancelDeletesTheRequestAndReportsARefusalWithoutItsBody() async throws {
        RequestsStub.configure { request in
            switch (request.httpMethod ?? "", request.url!.path) {
            case ("POST", "/base/api/v1/auth/local"): return (200, #"{"id":7,"permissions":32}"#)
            case ("DELETE", "/base/api/v1/request/91"): return (204, "")
            case ("DELETE", "/base/api/v1/request/92"): return (404, #"{"message":"Request not found."}"#)
            case ("DELETE", "/base/api/v1/request/90"): return (401, "fake-test-only")
            default: throw URLError(.badURL)
            }
        }
        let client = try makeSeerrClient()
        try await client.cancel(requestID: "91")
        // Already gone counts as cancelled.
        try await client.cancel(requestID: "92")
        do {
            try await client.cancel(requestID: "90")
            XCTFail("A refused cancel should throw")
        } catch let error as TVSeerrError {
            XCTAssertFalse(error.message.contains("fake-test-only"))
            XCTAssertEqual(error.message, "Seerr doesn't allow this request to be cancelled.")
            XCTAssertTrue(error.refusesCancel)
            XCTAssertTrue(MyRequestsModel.isRefusal(error))
        }
        do {
            try await client.cancel(requestID: "../auth/logout")
            XCTFail("An ID that isn't a number should throw")
        } catch is TVSeerrError {}
        let deletes = RequestsStub.requests().filter { $0.httpMethod == "DELETE" }.map { $0.url!.path }
        XCTAssertEqual(deletes, [
            "/base/api/v1/request/91", "/base/api/v1/request/92",
            // Signed in once more before the 401 counts as a refusal.
            "/base/api/v1/request/90", "/base/api/v1/request/90",
        ])
    }

    // MARK: - Account switches

    @MainActor
    private final class FakeSource {
        var identity = "silo:1:server:profile-a"
        var pages = Gate<MyMediaRequestsPage>()
        var cancels = Gate<MediaRequest>()
        var requestedCursors: [String?] = []
        var cancelledIDs: [String] = []
        var published: [MediaRequest] = []
        /// True for a source that deletes a cancelled request, as Seerr does.
        var removes = false

        var source: MyRequestsModel.Source {
            MyRequestsModel.Source(
                identity: { self.identity },
                page: { cursor in
                    self.requestedCursors.append(cursor)
                    return try await self.pages.wait()
                },
                cancel: { request in
                    self.cancelledIDs.append(request.id)
                    return try await self.cancels.wait()
                },
                publish: { self.published.append($0) },
                removesCancelled: { self.removes }
            )
        }
    }

    /// Holds callers, oldest first, until the test answers them.
    @MainActor
    private final class Gate<Value: Sendable> {
        private var waiting: [CheckedContinuation<Value, Error>] = []

        func wait() async throws -> Value {
            try await withCheckedThrowingContinuation { waiting.append($0) }
        }

        /// Answers the caller at `index` among those still waiting.
        func answer(_ result: Result<Value, Error>, at index: Int = 0) async {
            while waiting.count <= index { await Task.yield() }
            waiting.remove(at: index).resume(with: result)
        }
    }

    private func page(_ ids: [String], next: String? = nil) -> MyMediaRequestsPage {
        MyMediaRequestsPage(
            requests: ids.map { MyMediaRequest(request: record($0), canCancel: true) }, nextCursor: next
        )
    }

    @MainActor
    private func loaded(_ fake: FakeSource, ids: [String], next: String? = nil) async -> MyRequestsModel {
        let model = MyRequestsModel(source: fake.source)
        let load = Task { await model.load() }
        await fake.pages.answer(.success(page(ids, next: next)))
        await load.value
        return model
    }

    @MainActor
    func testAListThatArrivesAfterAnAccountSwitchIsDropped() async {
        let fake = FakeSource()
        let model = MyRequestsModel(source: fake.source)
        let load = Task { await model.load() }
        while fake.requestedCursors.isEmpty { await Task.yield() }
        fake.identity = "silo:2:server:profile-b"
        await fake.pages.answer(.success(page(["r-1"])))
        await load.value
        XCTAssertTrue(model.requests.isEmpty)
        XCTAssertFalse(model.hasLoaded)
        XCTAssertNil(model.error)
    }

    @MainActor
    func testTheNextAccountNeverSeesTheLastAccountsList() async {
        let fake = FakeSource()
        let model = await loaded(fake, ids: ["r-1", "r-2"])
        XCTAssertEqual(model.requests.map(\.id), ["r-1", "r-2"])

        fake.identity = "seerr:other"
        let load = Task { await model.load() }
        while fake.requestedCursors.count < 2 { await Task.yield() }
        // Cleared before the next account's list arrives.
        XCTAssertTrue(model.requests.isEmpty)
        XCTAssertFalse(model.hasLoaded)
        await fake.pages.answer(.success(page(["s-9"])))
        await load.value
        XCTAssertEqual(model.requests.map(\.id), ["s-9"])
    }

    @MainActor
    func testAFurtherPageForThePreviousAccountIsDropped() async {
        let fake = FakeSource()
        let model = await loaded(fake, ids: ["r-1"], next: "cursor-2")
        let more = Task { await model.loadMoreIfNeeded(after: model.requests[0]) }
        while fake.requestedCursors.count < 2 { await Task.yield() }
        XCTAssertEqual(fake.requestedCursors, [nil, "cursor-2"])
        fake.identity = "silo:2:server:profile-b"
        await fake.pages.answer(.success(page(["r-2"])))
        await more.value
        XCTAssertEqual(model.requests.map(\.id), ["r-1"])
    }

    @MainActor
    func testFurtherPagesAreAddedOnceEach() async {
        let fake = FakeSource()
        let model = await loaded(fake, ids: ["r-1"], next: "cursor-2")
        let more = Task { await model.loadMoreIfNeeded(after: model.requests[0]) }
        await fake.pages.answer(.success(page(["r-1", "r-2"])))
        await more.value
        XCTAssertEqual(model.requests.map(\.id), ["r-1", "r-2"])
        // The last page had no cursor, so nothing more is asked for.
        await model.loadMoreIfNeeded(after: model.requests[1])
        XCTAssertEqual(fake.requestedCursors, [nil, "cursor-2"])
    }

    @MainActor
    func testCancelUpdatesTheListAndTellsOtherScreens() async {
        let fake = FakeSource()
        let model = await loaded(fake, ids: ["r-1", "r-2"])
        let cancel = Task { await model.cancel(model.requests[0]) }
        while fake.cancelledIDs.isEmpty { await Task.yield() }
        XCTAssertEqual(model.cancellingID, "r-1")
        let cancelled = record("r-1").cancelled()
        await fake.cancels.answer(.success(cancelled))
        await cancel.value
        XCTAssertNil(model.cancellingID)
        XCTAssertEqual(model.requests[0].request.outcome, .cancelled)
        XCTAssertFalse(model.requests[0].canCancel)
        XCTAssertEqual(fake.published, [cancelled])
        XCTAssertEqual(fake.cancelledIDs, ["r-1"])
        // A source that keeps the cancelled request isn't asked again, and
        // the model's own broadcast doesn't reload the list either.
        model.handleBroadcast(cancelled)
        await Task.yield()
        XCTAssertEqual(fake.requestedCursors, [nil])
    }

    // MARK: - Cancel and paging races

    /// A confirmation opened on one connection can't cancel the request
    /// with the same ID that another connection lists after a switch.
    @MainActor
    func testACancelChosenOnOneConnectionIsNeverSentToAnother() async throws {
        let fake = FakeSource()
        fake.identity = "seerr:scope:connection-a"
        let model = await loaded(fake, ids: ["91"])
        let chosen = try XCTUnwrap(model.cancelTarget(for: model.requests[0]))
        XCTAssertTrue(model.isCurrent(chosen))

        fake.identity = "seerr:scope:connection-b"
        XCTAssertFalse(model.isCurrent(chosen))
        let reload = Task { await model.load() }
        await fake.pages.answer(.success(page(["91"])))
        await reload.value
        XCTAssertEqual(model.requests.map(\.canCancel), [true])

        await model.cancel(chosen)
        XCTAssertFalse(model.isCurrent(chosen))
        XCTAssertTrue(fake.cancelledIDs.isEmpty)
        XCTAssertTrue(fake.published.isEmpty)
        XCTAssertNil(model.cancellingID)

        // Chosen again on the new connection, it is sent.
        let again = try XCTUnwrap(model.cancelTarget(for: model.requests[0]))
        let cancel = Task { await model.cancel(again) }
        await fake.cancels.answer(.success(record("91").cancelled()))
        await cancel.value
        XCTAssertEqual(fake.cancelledIDs, ["91"])
    }

    @MainActor
    func testNoCancelTargetForAnotherAccountsListOrAnUncancellableRequest() async {
        let fake = FakeSource()
        let model = await loaded(fake, ids: ["r-1"])
        XCTAssertNil(model.cancelTarget(for: MyMediaRequest(request: record("r-1"), canCancel: false)))
        fake.identity = "seerr:other"
        XCTAssertNil(model.cancelTarget(for: model.requests[0]))
    }

    /// A refresh asked for before a cancel still lists the request as
    /// pending; it's dropped, and the list is asked for again.
    @MainActor
    func testARefreshStartedBeforeACancelCannotBringThePendingRequestBack() async {
        let fake = FakeSource()
        let model = await loaded(fake, ids: ["r-1"])
        let refresh = Task { await model.load() }
        while fake.requestedCursors.count < 2 { await Task.yield() }

        let cancel = Task { await model.cancel(model.requests[0]) }
        await fake.cancels.answer(.success(record("r-1").cancelled()))
        // The cancel asks for the list again in place of the stale refresh.
        while fake.requestedCursors.count < 3 { await Task.yield() }
        XCTAssertEqual(model.requests[0].request.outcome, .cancelled)

        await fake.pages.answer(.success(page(["r-1"])))
        await refresh.value
        XCTAssertEqual(model.requests[0].request.outcome, .cancelled)
        XCTAssertFalse(model.requests[0].canCancel)

        await fake.pages.answer(.success(MyMediaRequestsPage(
            requests: [MyMediaRequest(request: record("r-1").cancelled(), canCancel: false)], nextCursor: nil
        )))
        await cancel.value
        XCTAssertEqual(model.requests.map(\.request.outcome), [.cancelled])
        XCTAssertEqual(model.requests.map(\.canCancel), [false])
        XCTAssertEqual(fake.requestedCursors, [nil, nil, nil])
    }

    /// The same for a further page asked for before the cancel.
    @MainActor
    func testAFurtherPageStartedBeforeACancelIsDroppedAndTheListAskedForAgain() async {
        let fake = FakeSource()
        let model = await loaded(fake, ids: ["r-1"], next: "cursor-2")
        let more = Task { await model.loadMoreIfNeeded(after: model.requests[0]) }
        while fake.requestedCursors.count < 2 { await Task.yield() }

        let cancel = Task { await model.cancel(model.requests[0]) }
        await fake.cancels.answer(.success(record("r-1").cancelled()))
        while fake.requestedCursors.count < 3 { await Task.yield() }

        await fake.pages.answer(.success(page(["r-1", "r-2"])))
        await more.value
        XCTAssertEqual(model.requests.map(\.id), ["r-1"])
        XCTAssertEqual(model.requests[0].request.outcome, .cancelled)

        await fake.pages.answer(.success(page(["r-3"], next: "cursor-2")))
        await cancel.value
        XCTAssertEqual(model.requests.map(\.id), ["r-3"])
        XCTAssertEqual(fake.requestedCursors, [nil, "cursor-2", nil])
    }

    /// A slow further page from before a reload neither blocks the reloaded
    /// list's own next page nor frees its claim when it finally ends.
    @MainActor
    func testAnObsoleteFurtherPageDoesNotBlockTheReloadedListsPaging() async {
        let fake = FakeSource()
        let model = await loaded(fake, ids: ["r-1"], next: "cursor-2")
        let revision = model.listRevision
        let stale = Task { await model.loadMoreIfNeeded(after: model.requests[0]) }
        while fake.requestedCursors.count < 2 { await Task.yield() }

        let reload = Task { await model.load() }
        await fake.pages.answer(.success(page(["r-1"], next: "cursor-2")), at: 1)
        await reload.value
        XCTAssertEqual(model.listRevision, revision + 1)

        // The last card asks again, and is not turned away.
        let fresh = Task { await model.loadMoreIfNeeded(after: model.requests[0]) }
        while fake.requestedCursors.count < 4 { await Task.yield() }
        XCTAssertEqual(fake.requestedCursors, [nil, "cursor-2", nil, "cursor-2"])

        // The obsolete page ends first: it's dropped, and the reloaded
        // list's page keeps its claim, so no duplicate is started.
        await fake.pages.answer(.success(page(["r-9"])), at: 0)
        await stale.value
        XCTAssertEqual(model.requests.map(\.id), ["r-1"])
        await model.loadMoreIfNeeded(after: model.requests[0])
        XCTAssertEqual(fake.requestedCursors.count, 4)

        await fake.pages.answer(.success(page(["r-2"])))
        await fresh.value
        XCTAssertEqual(model.requests.map(\.id), ["r-1", "r-2"])
    }

    /// Seerr deletes a cancelled request, which moves every later request
    /// up one, so the list is fetched again instead of paging on from a
    /// cursor that would skip one.
    @MainActor
    func testCancellingOnASourceThatDeletesReloadsSoNoRequestIsSkipped() async {
        let fake = FakeSource()
        fake.removes = true
        let firstPage = (1...20).map { "r-\($0)" }
        let model = await loaded(fake, ids: firstPage, next: "20")
        let cancel = Task { await model.cancel(model.requests[0]) }
        let cancelled = record("r-1").cancelled()
        await fake.cancels.answer(.success(cancelled))
        while fake.requestedCursors.count < 2 { await Task.yield() }
        // Gone at once, as it is on the server.
        XCTAssertEqual(model.requests.count, 19)
        XCTAssertFalse(model.requests.contains { $0.id == "r-1" })

        await fake.pages.answer(.success(page((2...21).map { "r-\($0)" })))
        await cancel.value
        XCTAssertEqual(fake.requestedCursors, [nil, nil])
        XCTAssertEqual(model.requests.count, 20)
        XCTAssertEqual(model.requests.last?.id, "r-21")
        XCTAssertEqual(fake.published, [cancelled])
        // Its own broadcast doesn't fetch the list a third time.
        model.handleBroadcast(cancelled)
        await Task.yield()
        XCTAssertEqual(fake.requestedCursors, [nil, nil])
    }

    /// With the reload after a cancel failing, the old cursor would skip
    /// the request that moved up into the first page's window.
    @MainActor
    func testAFailedReloadAfterADeletingCancelNeverPagesFromTheOldCursor() async {
        let fake = FakeSource()
        fake.removes = true
        let model = await loaded(fake, ids: (1...20).map { "r-\($0)" }, next: "20")
        let cancel = Task { await model.cancel(model.requests[0]) }
        await fake.cancels.answer(.success(record("r-1").cancelled()))
        while fake.requestedCursors.count < 2 { await Task.yield() }
        // No further page while the reload is on its way.
        await model.loadMoreIfNeeded(after: model.requests[model.requests.count - 1])
        XCTAssertEqual(fake.requestedCursors, [nil, nil])
        await fake.pages.answer(.failure(URLError(.timedOut)))
        await cancel.value
        XCTAssertEqual(model.requests.count, 19)

        // The last request appearing again asks for the first page, not cursor 20.
        let retry = Task { await model.loadMoreIfNeeded(after: model.requests[model.requests.count - 1]) }
        while fake.requestedCursors.count < 3 { await Task.yield() }
        XCTAssertEqual(fake.requestedCursors, [nil, nil, nil])
        await fake.pages.answer(.success(page((2...21).map { "r-\($0)" }, next: "20")))
        await retry.value
        XCTAssertEqual(model.requests.last?.id, "r-21")

        // With a fresh first page, paging carries on from its cursor.
        let more = Task { await model.loadMoreIfNeeded(after: model.requests[model.requests.count - 1]) }
        while fake.requestedCursors.count < 4 { await Task.yield() }
        XCTAssertEqual(fake.requestedCursors.last ?? nil, "20")
        await fake.pages.answer(.success(page(["r-22"])))
        await more.value
        XCTAssertEqual(model.requests.last?.id, "r-22")
    }

    /// A further page asked for before the cancel is obsolete. While it is
    /// still on its way it must not hold up the retry of a failed reload.
    @MainActor
    func testAnObsoleteFurtherPageDoesNotHoldUpTheFirstPageRetry() async {
        let fake = FakeSource()
        fake.removes = true
        let model = await loaded(fake, ids: (1...20).map { "r-\($0)" }, next: "20")
        let obsolete = Task { await model.loadMoreIfNeeded(after: model.requests[model.requests.count - 1]) }
        while fake.requestedCursors.count < 2 { await Task.yield() }
        let cancel = Task { await model.cancel(model.requests[0]) }
        await fake.cancels.answer(.success(record("r-1").cancelled()))
        while fake.requestedCursors.count < 3 { await Task.yield() }
        // The reload fails while the obsolete further page is still waiting.
        await fake.pages.answer(.failure(URLError(.timedOut)), at: 1)
        await cancel.value

        let retry = Task { await model.loadMoreIfNeeded(after: model.requests[model.requests.count - 1]) }
        while fake.requestedCursors.count < 4 { await Task.yield() }
        XCTAssertEqual(fake.requestedCursors, [nil, "20", nil, nil])
        await fake.pages.answer(.success(page((2...21).map { "r-\($0)" })), at: 1)
        await retry.value
        XCTAssertEqual(model.requests.last?.id, "r-21")
        // The obsolete page's late answer changes nothing.
        await fake.pages.answer(.success(page(["r-99"])))
        await obsolete.value
        XCTAssertEqual(model.requests.count, 20)
        XCTAssertFalse(model.requests.contains { $0.id == "r-99" })
    }

    /// The same for a first page asked for before the cancel, such as a
    /// refresh that was still on its way.
    @MainActor
    func testAnObsoleteFirstPageDoesNotHoldUpTheFirstPageRetry() async {
        let fake = FakeSource()
        fake.removes = true
        let model = await loaded(fake, ids: (1...20).map { "r-\($0)" }, next: "20")
        let obsolete = Task { await model.load() }
        while fake.requestedCursors.count < 2 { await Task.yield() }
        let cancel = Task { await model.cancel(model.requests[0]) }
        await fake.cancels.answer(.success(record("r-1").cancelled()))
        while fake.requestedCursors.count < 3 { await Task.yield() }
        // The reload fails while the refresh from before the cancel is still waiting.
        await fake.pages.answer(.failure(URLError(.timedOut)), at: 1)
        await cancel.value

        let retry = Task { await model.loadMoreIfNeeded(after: model.requests[model.requests.count - 1]) }
        while fake.requestedCursors.count < 4 { await Task.yield() }
        XCTAssertEqual(fake.requestedCursors, [nil, nil, nil, nil])
        await fake.pages.answer(.success(page((2...21).map { "r-\($0)" })), at: 1)
        await retry.value
        XCTAssertEqual(model.requests.last?.id, "r-21")
        // The obsolete refresh still lists the cancelled request; its answer is dropped.
        await fake.pages.answer(.success(page((1...20).map { "r-\($0)" }, next: "20")))
        await obsolete.value
        XCTAssertFalse(model.requests.contains { $0.id == "r-1" })
        XCTAssertEqual(model.requests.last?.id, "r-21")
    }

    @MainActor
    func testACancelAnswerForThePreviousAccountIsDroppedAndNotPublished() async {
        let fake = FakeSource()
        let model = await loaded(fake, ids: ["r-1"])
        let cancel = Task { await model.cancel(model.requests[0]) }
        while fake.cancelledIDs.isEmpty { await Task.yield() }
        fake.identity = "silo:2:server:profile-b"
        await fake.cancels.answer(.success(record("r-1").cancelled()))
        await cancel.value
        XCTAssertTrue(fake.published.isEmpty)
        XCTAssertEqual(model.requests[0].request.outcome, .active)
        XCTAssertNil(model.actionMessage)
    }

    @MainActor
    func testCancelIsNotSentForAnotherAccountsListOrAnUncancellableRequest() async {
        let fake = FakeSource()
        let model = await loaded(fake, ids: ["r-1"])
        await model.cancel(MyMediaRequest(request: record("r-1"), canCancel: false))
        fake.identity = "seerr:other"
        await model.cancel(model.requests[0])
        XCTAssertTrue(fake.cancelledIDs.isEmpty)
        XCTAssertTrue(fake.published.isEmpty)
    }

    @MainActor
    func testARefusedCancelShowsItsMessageAndKeepsTheRequest() async {
        let fake = FakeSource()
        let model = await loaded(fake, ids: ["r-1"])
        let cancel = Task { await model.cancel(model.requests[0]) }
        await fake.cancels.answer(.failure(TVSeerrError(message: "Seerr doesn't allow this request to be cancelled.")))
        await cancel.value
        XCTAssertEqual(model.actionMessage, "Seerr doesn't allow this request to be cancelled.")
        XCTAssertEqual(model.requests[0].request.outcome, .active)
        XCTAssertTrue(fake.published.isEmpty)
    }

    /// A cancel Seerr refuses means the shown request is out of date, so
    /// the list is fetched again, as it is after Silo's 404 or 409.
    @MainActor
    func testARefusedSeerrCancelReloadsTheList() async {
        let fake = FakeSource()
        let model = await loaded(fake, ids: ["r-1"])
        let cancel = Task { await model.cancel(model.requests[0]) }
        await fake.cancels.answer(.failure(TVSeerrError(message: "Refused", refusesCancel: true)))
        while fake.requestedCursors.count < 2 { await Task.yield() }
        await fake.pages.answer(.success(MyMediaRequestsPage(
            requests: [MyMediaRequest(request: record("r-1", status: .approved), canCancel: false)], nextCursor: nil
        )))
        await cancel.value
        XCTAssertEqual(model.actionMessage, "Refused")
        XCTAssertEqual(model.requests.map(\.canCancel), [false])
        XCTAssertEqual(model.requests[0].request.status, .approved)
        XCTAssertTrue(fake.published.isEmpty)
    }

    func testOnlyARefusalReloadsTheList() {
        XCTAssertTrue(MyRequestsModel.isRefusal(TVSeerrError(message: "Refused", refusesCancel: true)))
        XCTAssertFalse(MyRequestsModel.isRefusal(TVSeerrError(message: "Offline")))
        XCTAssertFalse(MyRequestsModel.isRefusal(URLError(.timedOut)))
    }

    @MainActor
    func testAFailedFirstLoadShowsAnErrorAndAFailedReloadKeepsTheList() async {
        let fake = FakeSource()
        let model = MyRequestsModel(source: fake.source)
        let first = Task { await model.load() }
        await fake.pages.answer(.failure(TVSeerrError(message: "Offline")))
        await first.value
        XCTAssertEqual(model.error?.message, "Offline")
        XCTAssertFalse(model.hasLoaded)

        let second = Task { await model.load() }
        await fake.pages.answer(.success(page(["r-1"])))
        await second.value
        XCTAssertNil(model.error)

        let third = Task { await model.load() }
        await fake.pages.answer(.failure(TVSeerrError(message: "Offline")))
        await third.value
        XCTAssertNil(model.error)
        XCTAssertEqual(model.requests.map(\.id), ["r-1"])
    }
}

private final class RequestsStub: URLProtocol {
    typealias Reply = (Int, String)
    private struct State {
        var handler: (@Sendable (URLRequest) throws -> Reply)?
        var recorded: [URLRequest] = []
    }

    private static let state = Mutex(State())

    static func configure(_ body: @escaping @Sendable (URLRequest) throws -> Reply) {
        state.withLock {
            $0.handler = body
            $0.recorded = []
        }
    }

    static func requests() -> [URLRequest] {
        state.withLock { $0.recorded }
    }

    /// A URLProtocol sees an uploaded body as a stream, not `httpBody`.
    static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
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

    private static func response(for request: URLRequest) throws -> Reply {
        let body = state.withLock { state -> (@Sendable (URLRequest) throws -> Reply)? in
            state.recorded.append(request)
            return state.handler
        }
        guard let body else { throw URLError(.badServerResponse) }
        return try body(request)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, body) = try Self.response(for: request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
