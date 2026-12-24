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
}
