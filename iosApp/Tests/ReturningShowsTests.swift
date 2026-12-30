import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Shows that come back: the front of Next Up on Emby and Jellyfin, and the
/// Calendar's daily look at shows finished long ago.
final class ReturningShowsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let scope = "vivid.test.server.user"

    private func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    private func entry(_ id: String, season: Int = 2, episode: Int = 1, added: Date?, inProgress: Bool = false) throws -> NextUpReturnPolicy.Entry {
        var row: [String: Any] = [
            "contentId": id, "type": "episode", "seriesId": "show-" + id, "seasonNumber": season, "episodeNumber": episode,
            "userData": ["isInProgress": inProgress],
        ]
        row["addedAt"] = added.map { ISO8601DateFormatter().string(from: $0) }
        return try JSONDecoder().decode(NextUpReturnPolicy.Entry.self, from: JSONSerialization.data(withJSONObject: row))
    }

    private func store() throws -> NextUpReturns {
        let name = "returning-shows-" + UUID().uuidString
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return NextUpReturns(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
    }

    // MARK: Which shows

    func testOnlyANewSeasonNotStartedYetIsACandidate() throws {
        let entries = try [
            entry("old", added: daysAgo(400)),
            entry("back", added: daysAgo(3)),
            entry("first-season", season: 1, added: daysAgo(1)),
            entry("weekly", season: 4, episode: 6, added: daysAgo(1)),
            entry("started", added: daysAgo(1), inProgress: true),
            entry("undated", added: nil),
            entry("newer", season: 5, added: daysAgo(1)),
        ]
        XCTAssertEqual(NextUpReturnPolicy.candidates(entries, now: now).map(\.episodeId), ["newer", "back"])
    }

    /// A show given up part-way, or one added in one go, was last watched
    /// after its files arrived or has no date, so it stays where it was.
    func testOnlyASeasonThatArrivedAfterTheShowWasLastWatchedReturns() throws {
        let candidates = NextUpReturnPolicy.candidates(
            try [entry("back", added: daysAgo(3)), entry("binge", added: daysAgo(20)), entry("unknown", added: daysAgo(2))], now: now
        )
        let returned = NextUpReturnPolicy.returned(
            candidates, lastWatched: ["show-back": daysAgo(700), "show-binge": daysAgo(5)]
        )
        XCTAssertEqual(returned.map(\.episodeId), ["back"])
    }

    // MARK: Pages

    /// Reads every page as See All does: the offset counts every card sent,
    /// and repeats are dropped.
    private func readAll(
        _ store: NextUpReturns, server: [String], limit: Int, next: @escaping (String) -> String?
    ) async throws -> [String] {
        func page(_ ids: [String], total: Int, end: Int) -> [String: Any] {
            ["items": ids.map { ["contentId": $0] }, "total": total, "hasMore": end < total]
        }
        var seen = Set<String>()
        var shown: [String] = []
        var offset = 0
        while true {
            let reply = try await store.page(scope: scope, offset: offset, load: { start in
                let ids = Array(server.dropFirst(start).prefix(limit))
                return page(ids, total: server.count, end: start + ids.count)
            }, next: { series in
                let ids = next(series).map { [$0] } ?? []
                return page(ids, total: ids.count, end: ids.count)
            })
            let ids = (reply["items"] as? [[String: Any]] ?? []).compactMap { $0["contentId"] as? String }
            shown += ids.filter { seen.insert($0).inserted }
            offset += ids.count
            guard reply["hasMore"] as? Bool == true, !ids.isEmpty else { return shown }
        }
    }

    func testReturningShowsComeFirstAndNoPageLosesAnything() async throws {
        let server = (0..<130).map { "e\($0)" }
        for front in [["e90"], ["e3"], ["e129", "e19", "e64"], ["e0", "e1"], ["e20", "e21", "e22", "e23", "e24"]] {
            for limit in [20, 60] {
                let store = try store()
                let shows = front.map { ReturningShow(seriesId: "s-" + $0, episodeId: $0, addedAt: Date().addingTimeInterval(-60)) }
                await store.refreshIfDue(scope) { shows }
                let shown = try await readAll(store, server: server, limit: limit) { String($0.dropFirst(2)) }
                XCTAssertEqual(shown, front + server.filter { !front.contains($0) }, "\(front) by \(limit)")
            }
        }
    }

    private func ids(_ page: [String: Any]) -> [String] {
        (page["items"] as? [[String: Any]] ?? []).compactMap { $0["contentId"] as? String }
    }

    /// Home loads again while it's open, so a search that ends meanwhile
    /// changes nothing until Vivid has left the screen.
    func testAFindWaitsUntilVividHasLeftTheScreen() async throws {
        let store = try store()
        let load: (Int) -> [String: Any] = { _ in ["items": ["e0", "e1", "back"].map { ["contentId": $0] }] }
        let show = ReturningShow(seriesId: "s", episodeId: "back", addedAt: Date().addingTimeInterval(-60))
        let first = try await store.page(scope: scope, offset: 0, load: load, next: { _ in [:] })
        await store.refreshIfDue(scope) { [show] }
        let open = try await store.page(scope: scope, offset: 0, load: load, next: { _ in [:] })
        await store.useLatest()
        let returned = try await store.page(scope: scope, offset: 0, load: load, next: { _ in [:] })
        XCTAssertEqual(ids(first), ["e0", "e1", "back"])
        XCTAssertEqual(ids(open), ["e0", "e1", "back"])
        XCTAssertEqual(ids(returned), ["back", "e0", "e1"])
    }

    /// The row loads but the show's own request times out: it stays in front.
    func testASlowAnswerDoesNotTakeAShowOffAnOpenHome() async throws {
        let store = try store()
        await store.refreshIfDue(scope) { [ReturningShow(seriesId: "s", episodeId: "back", addedAt: Date().addingTimeInterval(-60))] }
        let load: (Int) -> [String: Any] = { _ in ["items": [["contentId": "e0"]]] }
        let failing: (String) throws -> [String: Any] = { _ in throw URLError(.timedOut) }
        let unknown = try await store.page(scope: scope, offset: 0, load: load, next: failing)
        XCTAssertEqual(ids(unknown), ["e0"], "nothing to show before the first answer")
        let first = try await store.page(scope: scope, offset: 0, load: load, next: { _ in ["items": [["contentId": "back"]]] })
        let second = try await store.page(scope: scope, offset: 0, load: load, next: failing)
        XCTAssertEqual(ids(first), ["back", "e0"])
        XCTAssertEqual(ids(second), ["back", "e0"])
    }

    /// Started, then removed from Continue Watching, which on Jellyfin makes
    /// the server offer it as not started again.
    func testAShowOnceStartedNeverComesForwardAgain() async throws {
        let show = ReturningShow(seriesId: "s", episodeId: "back", addedAt: Date().addingTimeInterval(-60))
        let row: (Int) -> [String: Any] = { _ in ["items": [["contentId": "film", "userData": ["isInProgress": true]], ["contentId": "e0"]]] }
        let unstarted: (String) -> [String: Any] = { _ in ["items": [["contentId": "back"]]] }
        let started: [String: Any] = ["contentId": "back", "userData": ["isInProgress": true]]

        // Out of Next Up while it's in progress, as on Jellyfin.
        let jellyfin = try store()
        await jellyfin.refreshIfDue(scope) { [show] }
        let before = try await jellyfin.page(scope: scope, offset: 0, load: { _ in ["items": [["contentId": "e0"]]] }, next: unstarted)
        XCTAssertEqual(ids(before), ["back", "e0"])
        _ = try await jellyfin.page(scope: scope, offset: 0, load: row, next: { _ in ["items": [[String: Any]]()] })
        for _ in 0..<2 {
            let after = try await jellyfin.page(scope: scope, offset: 0, load: row, next: unstarted)
            XCTAssertEqual(ids(after), ["film", "e0"])
            await jellyfin.useLatest()
            await jellyfin.refreshIfDue(scope, now: Date().addingTimeInterval(7_200)) { [show] }
        }

        // First in the row Emby merges: it keeps the server's place.
        let emby = try store()
        await emby.refreshIfDue(scope) { [show] }
        let merged = try await emby.page(scope: scope, offset: 0, afterStarted: true, load: { offset in
            ["items": [started] + (row(offset)["items"] as? [[String: Any]] ?? [])]
        }, next: unstarted)
        XCTAssertEqual(ids(merged), ["back", "film", "e0"])
    }

    /// See All has read its first page when Home loads with a new find.
    func testALaterPageKeepsAShowItsFirstPageNeverHad() async throws {
        let store = try store()
        let server = (0..<100).map { "e\($0)" }
        let load: (Int) -> [String: Any] = { start in
            ["items": server.dropFirst(start).prefix(60).map { ["contentId": $0] }]
        }
        let first = ids(try await store.page(scope: scope, offset: 0, load: load, next: { _ in [:] }))
        await store.refreshIfDue(scope) { [ReturningShow(seriesId: "s", episodeId: "e91", addedAt: Date().addingTimeInterval(-60))] }
        await store.useLatest()
        _ = try await store.page(scope: scope, offset: 0, load: load, next: { _ in ["items": [["contentId": "e91"]]] })
        let second = ids(try await store.page(scope: scope, offset: first.count, load: load, next: { _ in [:] }))
        XCTAssertEqual(Set(first + second), Set(server))
    }

    func testInARowEmbyMergedTheyFollowWhatIsStarted() async throws {
        let store = try store()
        await store.refreshIfDue(scope) { [ReturningShow(seriesId: "s", episodeId: "back", addedAt: Date().addingTimeInterval(-60))] }
        let page = try await store.page(scope: scope, offset: 0, afterStarted: true, load: { _ in
            ["items": [["contentId": "film", "userData": ["isInProgress": true]], ["contentId": "next"], ["contentId": "back"]]]
        }, next: { _ in [:] })
        XCTAssertEqual(ids(page), ["film", "back", "next"])
    }

    func testAShowWatchedOrRemovedSinceIsNotBroughtBack() async throws {
        let server = (0..<40).map { "e\($0)" }
        let store = try store()
        let shows = ["e30", "gone"].map { ReturningShow(seriesId: "s-" + $0, episodeId: $0, addedAt: Date().addingTimeInterval(-60)) }
        await store.refreshIfDue(scope) { shows }
        // One has moved on to its second episode; the server lists nothing
        // for the other.
        let shown = try await readAll(store, server: server, limit: 20) { $0 == "s-e30" ? "e30-next" : nil }
        XCTAssertEqual(shown, server)
    }

    func testWithoutReturningShowsTheServersPagesAreUntouched() async throws {
        let server = (0..<50).map { "e\($0)" }
        let store = try store()
        let shown = try await readAll(store, server: server, limit: 20) { _ in XCTFail("nothing to ask for"); return nil }
        XCTAssertEqual(shown, server)
    }

    func testTheSearchRunsAtMostHourlyAndAFailureKeepsWhatIsSaved() async throws {
        let store = try store()
        let show = ReturningShow(seriesId: "s", episodeId: "e", addedAt: daysAgo(1))
        actor Count { var value = 0; func add() { value += 1 } }
        let count = Count()
        await store.refreshIfDue(scope, now: now) { await count.add(); return [show] }
        await store.refreshIfDue(scope, now: now.addingTimeInterval(1_800)) { await count.add(); return [] }
        await store.refreshIfDue(scope, now: now.addingTimeInterval(3_700)) { await count.add(); throw URLError(.timedOut) }
        await store.refreshIfDue(scope, now: now.addingTimeInterval(3_800)) { await count.add(); return [] }
        let asked = await count.value
        XCTAssertEqual(asked, 2)
        let kept = await store.shows(for: scope, now: now)
        XCTAssertEqual(kept, [show])
        await store.forget(serverID: "server", accountID: "someone")
        let untouched = await store.shows(for: scope, now: now)
        XCTAssertEqual(untouched, [show])
        let other = await store.shows(for: "vivid.test.server.other", now: now)
        XCTAssertEqual(other, [])
        await store.useLatest()
        let later = await store.shows(for: scope, now: now.addingTimeInterval(40 * 86_400))
        XCTAssertEqual(later, [], "a season left alone goes back to its own place")
        await store.forget(serverID: "server", accountID: "user")
        await store.useLatest()
        let deleted = await store.shows(for: scope, now: now)
        XCTAssertEqual(deleted, [], "a deleted account leaves nothing behind")
    }

    // MARK: The Calendar

    func testFinishedShowsAreCheckedAFewADayLongestWaitFirst() {
        let finished = (0..<25).map { "s\($0)" }
        let first = CalendarStore.finishedToCheck(finished, checked: [:], following: ["s0"])
        XCTAssertEqual(first, (1...10).map { "s\($0)" })
        var checked = Dictionary(uniqueKeysWithValues: first.map { ($0, now) })
        let second = CalendarStore.finishedToCheck(finished, checked: checked, following: ["s0"])
        XCTAssertEqual(second, (11...20).map { "s\($0)" })
        for id in second { checked[id] = now.addingTimeInterval(86_400) }
        let third = CalendarStore.finishedToCheck(finished, checked: checked, following: ["s0"])
        XCTAssertEqual(third, (21...24).map { "s\($0)" } + (1...6).map { "s\($0)" })

        XCTAssertTrue(CalendarStore.finishedCheckIsDue(last: nil, now: now))
        XCTAssertFalse(CalendarStore.finishedCheckIsDue(last: daysAgo(0.9), now: now))
        XCTAssertTrue(CalendarStore.finishedCheckIsDue(last: daysAgo(1), now: now))
        XCTAssertTrue(CalendarStore.finishedCheckIsDue(last: daysAgo(-3), now: now), "a clock set back never stops it")
        let failed = CalendarStore.finishedRetryDate(after: now)
        XCTAssertFalse(CalendarStore.finishedCheckIsDue(last: failed, now: now.addingTimeInterval(3_000)))
        XCTAssertTrue(CalendarStore.finishedCheckIsDue(last: failed, now: now.addingTimeInterval(3_600)))
    }

    func testOnlyAFinishedShowWithADateJoinsTheList() {
        let window = CalendarStore.upcomingWindow()
        func series(_ id: String, day: Date?) -> CalendarStore.SavedSeries {
            CalendarStore.SavedSeries(
                show: id, seriesContentId: id, title: id, posterUrl: nil, posterThumbhash: nil,
                episodes: day.map { [.init(season: 2, number: 1, name: nil, day: $0, airsAt: nil)] } ?? [], refreshAfter: .distantFuture
            )
        }
        let saved = ["back": series("back", day: window.start.addingTimeInterval(86_400)), "quiet": series("quiet", day: nil)]
        let following = [CalendarStore.Candidate(contentId: "now", source: .continueWatching),
                         CalendarStore.Candidate(contentId: "listed", source: .watchlist)]
        let finished = ["back": now, "quiet": now, "never-read": now]
        let list = CalendarStore.adding(finished: finished, saved: saved, window: window, to: following)
        XCTAssertEqual(list.map(\.contentId), ["now", "back", "listed"])
        XCTAssertEqual(CalendarStore.adding(finished: nil, saved: saved, window: window, to: following), following)
        XCTAssertEqual(CalendarStore.upcoming(for: list, saved: saved, window: window).map(\.seriesContentId), ["back"])
    }

    func testAFullListStillMakesRoomForAShowComingBack() {
        let window = CalendarStore.upcomingWindow()
        let full = (0..<40).map { CalendarStore.Candidate(contentId: "w\($0)", source: .continueWatching) }
            + (0..<20).map { CalendarStore.Candidate(contentId: "l\($0)", source: .watchlist) }
        let back = CalendarStore.SavedSeries(
            show: "back", seriesContentId: "back", title: "Back", posterUrl: nil, posterThumbhash: nil,
            episodes: [.init(season: 2, number: 1, name: nil, day: window.start, airsAt: nil)], refreshAfter: .distantFuture
        )
        let list = CalendarStore.adding(finished: ["back": now], saved: ["back": back], window: window, to: full)
        XCTAssertEqual(list.count, 61)
        XCTAssertEqual(list[40].contentId, "back")
    }

    func testAFileFromBeforeTheCheckStillReads() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(CalendarStore.Saved())) as? [String: Any])
        object["finished"] = nil
        object["finishedCheckedAt"] = nil
        object["upcomingLoadedAt"] = 1
        let saved = CalendarStore.decodeSaved(try JSONSerialization.data(withJSONObject: object))
        XCTAssertNotNil(saved.upcomingLoadedAt)
        XCTAssertNil(saved.finished)
    }
}
