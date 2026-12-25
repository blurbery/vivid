import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// My Requests on Silo v2, which completes a request when its downloads
/// finish and says in `state` whether the library has the title yet. The JSON
/// is as Silo's Go code writes it.
final class SiloRequestStateTests: XCTestCase {
    /// One request as `GET /api/v2/requests/mine` lists it. Nil leaves
    /// `state` out, as servers from before it do.
    private func request(
        _ state: String?, status: String = "completed", outcome: String = "active", type: String = "movie"
    ) throws -> MediaRequest {
        let isSeries = type == "series"
        let stateField = state.map { #""state":"\#($0)","# } ?? ""
        let page = try SiloRequestsCoding.decoder.decode(SiloMyRequestsPage.self, from: Data(#"""
            {"items":[{"id":"1834729","provider":"tmdb","media_type":"\#(type)","tmdb_id":949,"title":"Heat","year":1995,
             "poster_path":"/heat.jpg","status":"\#(status)","outcome":"\#(outcome)",\#(stateField)
             "seasons":\#(isSeries ? "[1,2]" : "[]"),
             "season_progress":\#(isSeries ? #"[{"season_number":1,"episodes_aired":10,"episodes_available":4}]"# : "[]"),
             "source":"direct","requested_by_user_id":"1","requested_by_profile_id":"p-owner","is_anime":false,
             "targets":[],"created_at":"2026-01-02T03:04:05.000Z","updated_at":"2026-01-02T03:04:05.000Z",
             "completed_at":"2026-01-02T03:04:05.000Z"}],"page":{"has_more":false}}
            """#.utf8))
        return try XCTUnwrap(page.myRequests.requests.first?.request)
    }

    /// The label is what My Requests shows, and the card says the same.
    private func assertShows(
        _ expected: MyRequestStatus, badge: RequestBadge, _ request: MediaRequest,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let status = MyRequestStatus(status: request.shownStatus, outcome: request.outcome)
        XCTAssertEqual(status, expected, file: file, line: line)
        XCTAssertEqual(
            RequestBadge.forRecord(status: request.shownStatus, outcome: request.outcome, reason: nil), badge,
            file: file, line: line)
        let card = request.cardResult
        XCTAssertEqual(card.availability, expected == .available ? .available : .missing, file: file, line: line)
        if request.outcome == .active {
            XCTAssertEqual(RequestBadge.forCard(availability: card.availability, request: card.request), badge,
                           file: file, line: line)
        }
    }

    func testACompletedRequestWaitsForTheLibrary() throws {
        assertShows(.approved, badge: .onTheWay, try request("processing"))
        assertShows(.approved, badge: .onTheWay, try request("partially_available", type: "series"))
        assertShows(.available, badge: .inLibrary, try request("available"))
        // Every season asked for is in while a target still reports a download.
        assertShows(.available, badge: .inLibrary, try request("available", status: "downloading", type: "series"))
    }

    func testAnEarlierStatusIsUnchangedByTheState() throws {
        assertShows(.pending, badge: .pending, try request("pending", status: "pending"))
        assertShows(.approved, badge: .onTheWay, try request("approved", status: "approved"))
        assertShows(.approved, badge: .onTheWay, try request("processing", status: "queued"))
        assertShows(.approved, badge: .onTheWay, try request("partially_available", status: "downloading", type: "series"))
    }

    func testAFinalOutcomeStillWins() throws {
        assertShows(.declined, badge: .needsAttention(reason: nil), try request("declined", outcome: "declined"))
        assertShows(.cancelled, badge: .unavailable(reason: nil), try request("cancelled", outcome: "cancelled"))
        assertShows(.failed, badge: .needsAttention(reason: nil), try request("failed", outcome: "failed"))
        assertShows(.failed, badge: .needsAttention(reason: nil), try request("processing", outcome: "failed"))
    }

    /// Older servers and Seerr send no state, and a newer one may add some.
    func testWithoutAKnownStateTheStatusDecides() throws {
        for state in [nil, "", "archived"] as [String?] {
            assertShows(.available, badge: .inLibrary, try request(state))
            assertShows(.approved, badge: .onTheWay, try request(state, status: "downloading"))
        }
    }

    // MARK: - The request page and cards

    /// A title as `GET /api/v2/requests/detail` or a search page sends it,
    /// with its open request. `seasons` is each season's availability and
    /// whether the request covers it.
    private func title<T: Decodable>(
        _ type: T.Type = RequestMediaDetail.self, availability: String = "available", status: String, state: String?,
        seasons: [(String, Bool)] = []
    ) throws -> T {
        let stateField = state.map { #""state":"\#($0)","# } ?? ""
        let list = seasons.enumerated().map { index, season in
            #"{"season_number":\#(index + 1),"episode_count":10,"availability":"\#(season.0)","requested":\#(season.1)}"#
        }.joined(separator: ",")
        return try SiloRequestsCoding.decoder.decode(T.self, from: Data(#"""
            {"media_type":"\#(seasons.isEmpty ? "movie" : "series")","tmdb_id":949,"title":"Heat","availability":"\#(availability)",
             "library_content_id":"c-9","in_watchlist":false,"seasons":[\#(list)],
             "request":{"status":"\#(status)",\#(stateField)"requestable":false,"reason":"already_requested",
                        "request_id":"1834729","following":true,"requested_by_viewer":true}}
            """#.utf8))
    }

    /// For each state, a title already in the library reads the same on My
    /// Requests, its card and its page, and the page still looks for it
    /// there to offer Open in Library.
    func testThePageTheCardAndMyRequestsAgree() throws {
        let cases: [(state: String, status: String, shown: MyRequestStatus, badge: RequestBadge)] = [
            ("pending", "pending", .pending, .pending),
            ("approved", "approved", .approved, .onTheWay),
            ("processing", "queued", .approved, .onTheWay),
            ("processing", "completed", .approved, .onTheWay),
            ("partially_available", "completed", .approved, .onTheWay),
            ("available", "downloading", .available, .inLibrary),
            ("available", "completed", .available, .inLibrary),
        ]
        for (state, status, shown, badge) in cases {
            let name = "\(state), \(status)"
            let mine = try request(state, status: status)
            XCTAssertEqual(MyRequestStatus(status: mine.shownStatus, outcome: mine.outcome), shown, name)
            let page: RequestMediaDetail = try title(status: status, state: state)
            XCTAssertEqual(page.requestBadge, badge, name)
            XCTAssertTrue(page.mayBeInLibrary, name)
            let card = try title(RequestMediaResult.self, status: status, state: state)
            XCTAssertEqual(RequestBadge.forCard(availability: card.availability, request: card.request), badge, name)
            // And a card on another screen once it hears of the request.
            let told = RequestRecordPatch.apply(mine, to: card)
            XCTAssertEqual(RequestBadge.forCard(availability: told.availability, request: told.request), badge, name)
        }
    }

    func testAPartlyOwnedSeriesFollowsItsState() throws {
        let partly = [("available", false), ("partial", true), ("missing", false)]
        let open: RequestMediaDetail = try title(status: "downloading", state: "partially_available", seasons: partly)
        XCTAssertEqual(open.requestBadge, .onTheWay)
        XCTAssertFalse(open.mayBeInLibrary, "The wait for a season shows as it did")
        XCTAssertFalse(open.offersMoreSeasons)

        let finished: RequestMediaDetail = try title(status: "completed", state: "partially_available", seasons: partly)
        XCTAssertEqual(finished.requestBadge, .onTheWay)
        XCTAssertTrue(finished.mayBeInLibrary, "What's there can still be opened")

        // The seasons asked for are in, and others still aren't.
        let arrived = [("missing", false), ("available", true)]
        let delivered: RequestMediaDetail = try title(status: "downloading", state: "available", seasons: arrived)
        XCTAssertEqual(delivered.requestBadge, .inLibrary)
        let whole: RequestMediaDetail = try title(status: "downloading", state: "processing", seasons: arrived)
        XCTAssertEqual(whole.requestBadge, .onTheWay)
        XCTAssertTrue(whole.mayBeInLibrary)
    }

    /// Without a known state the page and cards are as they were, and the
    /// library is looked in exactly when the page says it's there.
    func testWithoutAKnownStateThePageIsAsBefore() throws {
        for state in [nil, "archived"] as [String?] {
            for status in ["pending", "approved", "queued", "downloading", "completed", "failed"] {
                for availability in ["missing", "available"] {
                    for seasons in [[], [("available", true)], [("available", false), ("partial", true)]] as [[(String, Bool)]] {
                        let name = "\(state ?? "-") \(status) \(availability) \(seasons)"
                        let page: RequestMediaDetail = try title(
                            availability: availability, status: status, state: state, seasons: seasons)
                        let waits = availability == "available" && seasons.contains { $0.1 && $0.0 != "available" }
                        let expected = availability == "available" && !waits ? RequestBadge.inLibrary : .forRecord(
                            status: try XCTUnwrap(RequestStatus(rawValue: status)), outcome: .active, reason: "already_requested")
                        XCTAssertEqual(page.requestBadge, expected, name)
                        XCTAssertEqual(page.mayBeInLibrary, expected == .inLibrary, name)
                    }
                }
            }
        }
    }
}
