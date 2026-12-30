import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Mark as Watched on posters.
@MainActor
final class CardWatchedMarkTests: XCTestCase {
    func testOnlyFilmsOfferMarkAsWatched() {
        XCTAssertTrue(CardWatchedMark.isOffered(mediaType: "movie", contentId: "1"))
        for type in ["series", "episode", "season", "collection", "boxset", ""] {
            XCTAssertFalse(CardWatchedMark.isOffered(mediaType: type, contentId: "1"), type)
        }
        XCTAssertFalse(CardWatchedMark.isOffered(mediaType: nil, contentId: "1"))
        XCTAssertFalse(CardWatchedMark.isOffered(mediaType: "movie", contentId: nil))
    }

    /// Two that land before the screen updates both count.
    func testEveryMarkIsHeardNotOnlyTheLast() async throws {
        let center = NotificationCenter()
        let marks = CardWatchedMarks(center: center, isCurrent: { _, _ in true })
        var heard: [String] = []
        let listening = marks.made.sink { heard.append($0.contentId) }
        for id in ["1", "2"] {
            center.post(name: .watchedMarkDidChange, object: WatchedMarkChange(contentId: id, played: true, serverId: "s", profileId: "p"))
        }
        try await Task.sleep(for: .milliseconds(50))
        listening.cancel()
        XCTAssertEqual(heard, ["1", "2"])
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
}
