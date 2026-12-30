import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// New seasons of finished shows at the front of Next Up, on Emby and Jellyfin.
final class ReturningShowsTests: XCTestCase {
    private let scope = "vivid.test.server.user"
    private var session: URLSession?

    override func tearDown() {
        session?.invalidateAndCancel()
        session = nil
        ReturningShowsStub.answer = nil
        super.tearDown()
    }

    private static func daysAgo(_ days: Double) -> Date { Date().addingTimeInterval(-days * 86_400) }

    private func suite() throws -> UserDefaults {
        let name = "returning-shows-" + UUID().uuidString
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return try XCTUnwrap(UserDefaults(suiteName: name))
    }

    private func store() throws -> NextUpReturns { NextUpReturns(defaults: try suite()) }

    /// A server item, as Emby and Jellyfin both write one.
    private static func raw(
        _ id: String, season: Int = 2, episode: Int = 1, added: Date? = ReturningShowsTests.daysAgo(1),
        played: Bool = false, place: Int = 0, plays: Int = 0
    ) -> [String: Any] {
        var row: [String: Any] = [
            "Id": id, "Name": id, "Type": "Episode", "SeriesId": "show-" + id, "SeasonId": "season-" + id,
            "ParentIndexNumber": season, "IndexNumber": episode,
            "UserData": ["Played": played, "PlaybackPositionTicks": place, "PlayCount": plays],
        ]
        row["DateCreated"] = added.map { ISO8601DateFormatter().string(from: $0) }
        return row
    }

    private static func json(_ value: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: value)) ?? Data() }

    /// What the optional reads are answered with. Nil is a failed read.
    private final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var rows: [String: [String: Any]] = [:]
        private var order: [String] = []
        private var excluded: [String] = []
        private var isDown = false
        private var failsHistory = false
        private var history: [String: Date] = [:]
        private var asked: [String] = []
        private var gate: AsyncStream<Void>?

        init(_ rows: [[String: Any]] = [], lastWatched: Date = ReturningShowsTests.daysAgo(400)) {
            for row in rows { put(row, lastWatched: lastWatched) }
        }

        func put(_ row: [String: Any], lastWatched: Date? = nil) {
            lock.withLock {
                let id = row["Id"] as? String ?? ""
                if rows[id] == nil { order.append(id) }
                rows[id] = row
                if let lastWatched { history[row["SeriesId"] as? String ?? ""] = lastWatched }
            }
        }

        func remove(_ id: String) { lock.withLock { rows[id] = nil; order.removeAll { $0 == id } } }
        func leaveOut(_ libraries: [String]) { lock.withLock { excluded = libraries } }
        func setDown(_ down: Bool) { lock.withLock { isDown = down } }
        func setFailsHistory(_ fails: Bool) { lock.withLock { failsHistory = fails } }
        /// Searches and checks wait until the returned continuation finishes.
        func hold() -> AsyncStream<Void>.Continuation {
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            lock.withLock { gate = stream }
            return continuation
        }
        var requests: [String] { lock.withLock { asked } }

        var reads: NextUpReturns.Reads {
            NextUpReturns.Reads(
                user: { [self] in
                    lock.withLock { isDown ? nil : ReturningShowsTests.json(["Configuration": ["LatestItemsExcludes": excluded]]) }
                },
                nextUp: { [self] in
                    let (answer, gate) = lock.withLock { () -> (Data?, AsyncStream<Void>?) in
                        asked.append("nextUp")
                        let listed = order.compactMap { rows[$0] }
                        return (isDown ? nil : ReturningShowsTests.json(["Items": listed]), self.gate)
                    }
                    if let gate { for await _ in gate {} }
                    return answer
                },
                lastPlayed: { [self] series in
                    lock.withLock {
                        asked.append("history " + series)
                        guard !isDown, !failsHistory, let date = history[series] else { return nil }
                        let state = ["LastPlayedDate": ISO8601DateFormatter().string(from: date)]
                        return ReturningShowsTests.json(["Items": [["SeriesId": series, "UserData": state]]])
                    }
                },
                episodes: { [self] ids in
                    // Read first: a held answer is one from before what followed.
                    let (answer, gate) = lock.withLock { () -> (Data?, AsyncStream<Void>?) in
                        asked.append("episodes " + ids.joined(separator: ","))
                        return (isDown ? nil : ReturningShowsTests.json(["Items": ids.compactMap { rows[$0] }]), self.gate)
                    }
                    if let gate { for await _ in gate {} }
                    return answer
                },
                card: { raw in
                    ["contentId": raw["Id"] as? String ?? "", "seriesId": raw["SeriesId"] as? String ?? "",
                     "userData": ["isInProgress": false]]
                }
            )
        }
    }

    private static func item(_ id: String, series: String? = nil, started: Bool = false) -> [String: Any] {
        ["contentId": id, "seriesId": series ?? "show-" + id, "userData": ["isInProgress": started]]
    }

    private func ids(_ items: [[String: Any]]) -> [String] { items.compactMap { $0["contentId"] as? String } }

    private func ids(_ page: [String: Any]) -> [String] { ids(page["items"] as? [[String: Any]] ?? []) }

    /// A store whose search has ended, with its rows still to choose.
    private func searched(_ server: Server, _ store: NextUpReturns? = nil) async throws -> NextUpReturns {
        let store = try store ?? self.store()
        await store.searchIfDue(for: scope, reads: server.reads)?.value
        return store
    }

    private func row(_ store: NextUpReturns, _ items: [[String: Any]] = [ReturningShowsTests.item("e0"), ReturningShowsTests.item("e1")],
                     beside watching: [[String: Any]] = []) -> [String] {
        ids(store.arranged(items, beside: watching, for: scope))
    }

    // MARK: Which shows

    func testOnlyANewSeasonNeverStartedIsACandidate() {
        let now = Date()
        var missing = Self.raw("missing")
        missing["LocationType"] = "Virtual"
        let rows = [
            Self.raw("old", added: Self.daysAgo(400)), Self.raw("back", added: Self.daysAgo(3)),
            Self.raw("first-season", season: 1), Self.raw("weekly", season: 4, episode: 6),
            Self.raw("in-progress", place: 5), Self.raw("undated", added: nil), missing,
            Self.raw("removed-after-a-start", plays: 1), Self.raw("watched", played: true, plays: 1),
            Self.raw("newer", season: 5, added: Self.daysAgo(1)),
        ]
        XCTAssertEqual(NextUpReturnPolicy.candidates(rows, now: now).map(\.episodeId), ["newer", "back"])
    }

    /// A show given up part-way, or added in one go, was last watched after
    /// its files arrived or has no date, so it stays where it was.
    func testOnlyASeasonThatArrivedAfterTheShowWasLastWatchedReturns() async throws {
        let server = Server([Self.raw("back", added: Self.daysAgo(3))])
        server.put(Self.raw("binge", added: Self.daysAgo(20)), lastWatched: Self.daysAgo(5))
        server.put(Self.raw("unknown", added: Self.daysAgo(2)))
        let store = try await searched(server)
        XCTAssertEqual(row(store), ["back", "e0", "e1"])
    }

    func testTheSearchRunsAtMostHourlyAndAFailureKeepsWhatIsSaved() async throws {
        let server = Server([Self.raw("back")])
        let store = try await searched(server)
        XCTAssertNil(store.searchIfDue(for: scope, reads: server.reads, now: Date().addingTimeInterval(1_800)))

        server.setDown(true)
        let later = Date().addingTimeInterval(3_700)
        let failing = store.searchIfDue(for: scope, reads: server.reads, now: later)
        XCTAssertNotNil(failing)
        await failing?.value
        XCTAssertNil(store.searchIfDue(for: scope, reads: server.reads, now: later.addingTimeInterval(60)))
        XCTAssertEqual(row(store), ["back", "e0", "e1"])

        // A show found before isn't asked about again, so it can't be lost
        // to that one request.
        server.setDown(false)
        server.setFailsHistory(true)
        let before = server.requests.count
        let retry = store.searchIfDue(for: scope, reads: server.reads, now: later.addingTimeInterval(700))
        XCTAssertNotNil(retry)
        await retry?.value
        XCTAssertTrue(server.requests.dropFirst(before).contains { $0.hasPrefix("nextUp") }, "\(server.requests)")
        XCTAssertEqual(server.requests.dropFirst(before).filter { $0.hasPrefix("history") }, [])
        await comeBack(store, server)
        XCTAssertEqual(row(store), ["back", "e0", "e1"])
    }

    /// Vivid leaves the screen and returns, and Home's check answers in time.
    private func comeBack(_ store: NextUpReturns, _ server: Server) async {
        store.useLatest()
        await store.check(for: scope, reads: server.reads)?.value
    }

    /// Played, or its library left out of Home, while Vivid was away. The
    /// server's own row knows, and what was known before mustn't win.
    func testAShowCheckedBeforeVividLeftTheScreenIsCheckedAgain() async throws {
        let server = Server([Self.raw("back")])
        let store = try await searched(server)
        XCTAssertEqual(row(store), ["back", "e0", "e1"])
        store.useLatest()
        let answer = server.hold()
        let check = store.check(for: scope, reads: server.reads)
        XCTAssertEqual(row(store), ["e0", "e1"], "Not known yet, so not shown")
        answer.finish()
        await check?.value
    }

    /// Vivid left the screen while the search was still going.
    func testASearchFromBeforeVividLeftTheScreenBringsNothingForward() async throws {
        let server = Server([Self.raw("back")])
        let store = try store()
        let answer = server.hold()
        let search = store.searchIfDue(for: scope, reads: server.reads)
        XCTAssertNotNil(search)
        store.useLatest()
        answer.finish()
        await search?.value
        XCTAssertEqual(row(store), ["e0", "e1"])
        XCTAssertNotNil(store.searchIfDue(for: scope, reads: server.reads), "It's asked again")
    }

    /// The same, while a search that read the old list was under way.
    func testASearchFromBeforeAShowWasMarkedUnwatchedIsDropped() async throws {
        let server = Server([Self.raw("back")])
        let store = try store()
        _ = row(store)
        let answer = server.hold()
        let search = store.searchIfDue(for: scope, reads: server.reads)
        store.viewerUnwatched(show: "show-back", serverID: "server", userID: "user")
        answer.finish()
        await search?.value
        await comeBack(store, server)
        XCTAssertEqual(row(store), ["e0", "e1"])
    }

    /// Home is open all along, and its check answers before its rows.
    func testAShowRemovedOrLeftOutStaysAwayFromAnOpenHome() async throws {
        for change in ["removed", "left out", "a month old"] {
            let server = Server([Self.raw("back", added: Self.daysAgo(3))])
            let store = try await searched(server)
            XCTAssertEqual(row(store), ["back", "e0", "e1"])
            var now = Date()
            switch change {
            case "removed": store.viewerRemoved(["another", "show-back"], serverID: "server", userID: "user")
            case "left out": store.noteExcluded(["shows"], for: scope)
            default: now = now.addingTimeInterval(28 * 86_400)
            }
            await store.check(for: scope, reads: server.reads, now: now)?.value
            XCTAssertEqual(ids(store.arranged([Self.item("e0")], for: scope, now: now)), ["e0"], change)
        }
    }

    /// Older Emby puts Next Up after what's started, which can fill a page.
    func testAPageOfStartedTitlesKeepsItsOrder() async throws {
        let store = try await searched(Server([Self.raw("back")]))
        let started = [Self.item("a", started: true), Self.item("b", started: true)]
        XCTAssertEqual(ids(store.arranged(started, afterStarted: true, for: scope)), ["a", "b"])
        XCTAssertEqual(ids(store.arranged(started + [Self.item("e0")], afterStarted: true, for: scope)), ["a", "b", "back", "e0"])
    }

    /// Its first season was marked unwatched, so the new one isn't next.
    func testAShowMarkedUnwatchedIsNoLongerInFront() async throws {
        let server = Server([Self.raw("back")])
        let store = try await searched(server)
        XCTAssertEqual(row(store), ["back", "e0", "e1"])
        store.viewerUnwatched(show: "show-back", serverID: "server", userID: "someone")
        XCTAssertEqual(row(store), ["back", "e0", "e1"], "Another profile's")
        store.viewerUnwatched(show: "show-back", serverID: "server", userID: "user")
        // Home reads its rows again, and its check answers first.
        await store.check(for: scope, reads: server.reads)?.value
        XCTAssertEqual(row(store), ["e0", "e1"])
        await comeBack(store, server)
        XCTAssertEqual(row(store), ["e0", "e1"])
    }

    /// A removal still on its way when its profile is deleted.
    func testNothingIsSavedAgainForAProfileJustDeleted() async throws {
        let server = Server([Self.raw("back")]), defaults = try suite()
        let store = try await searched(server, NextUpReturns(defaults: defaults))
        store.forget(serverID: "server", userID: "user")
        store.viewerRemoved(["back", "show-back"], serverID: "server", userID: "user")
        XCTAssertNil(store.searchIfDue(for: scope, reads: server.reads))
        XCTAssertNil(store.check(for: scope, reads: server.reads))
        let kept = defaults.data(forKey: "vivid.nextUp.returningShows.v1").map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(kept, "{}")
    }

    // MARK: Home never waits, and never moves

    func testRowsNeverWaitForACheckAndALateAnswerDoesNotMoveThem() async throws {
        let server = Server([Self.raw("back")]), defaults = try suite()
        _ = try await searched(server, NextUpReturns(defaults: defaults))

        let store = NextUpReturns(defaults: defaults)
        let answer = server.hold()
        let check = store.check(for: scope, reads: server.reads)
        XCTAssertNotNil(check)
        XCTAssertEqual(row(store), ["e0", "e1"], "Not checked since Vivid opened, so not shown")
        // See All starts its own check and doesn't wait for it either.
        let page = try await store.page(for: scope, offset: "0", reads: server.reads) { _ in
            ["items": [Self.item("e0"), Self.item("e1")]]
        }
        XCTAssertEqual(ids(page), ["e0", "e1"])

        answer.finish()
        await check?.value
        XCTAssertEqual(row(store), ["e0", "e1"], "Home is open")
        await comeBack(store, server)
        XCTAssertEqual(row(store), ["back", "e0", "e1"])
    }

    func testAShowFoundEarlierIsThereAtTheNextLaunch() async throws {
        let server = Server([Self.raw("back")]), defaults = try suite()
        _ = try await searched(server, NextUpReturns(defaults: defaults))

        let relaunched = NextUpReturns(defaults: defaults)
        await relaunched.check(for: scope, reads: server.reads)?.value
        XCTAssertEqual(row(relaunched), ["back", "e0", "e1"])
        XCTAssertEqual(server.requests.last, "episodes back", "One request for the saved shows")

        // A later check that fails leaves it there.
        server.setDown(true)
        await relaunched.check(for: scope, reads: server.reads)?.value
        XCTAssertEqual(row(relaunched), ["back", "e0", "e1"])
    }

    func testSavedShowsAreCheckedInOneRequest() async throws {
        let server = Server((0..<4).map { Self.raw("s\($0)", added: Self.daysAgo(Double($0) + 1)) })
        let store = try await searched(server)
        await store.check(for: scope, reads: server.reads)?.value
        XCTAssertEqual(server.requests.last, "episodes s0,s1,s2,s3")
        XCTAssertEqual(row(store), ["s0", "s1", "s2", "s3", "e0", "e1"])
    }

    func testAShowFoundWhileHomeIsOpenWaitsUntilVividHasLeftTheScreen() async throws {
        let server = Server([Self.raw("back")])
        let store = try store()
        XCTAssertEqual(row(store), ["e0", "e1"])
        _ = try await searched(server, store)
        XCTAssertEqual(row(store), ["e0", "e1"])
        await comeBack(store, server)
        XCTAssertEqual(row(store), ["back", "e0", "e1"])
    }

    // MARK: What takes one away

    func testAShowStartedOrGoneSinceLeavesAndAStartedOneStaysAway() async throws {
        let server = Server([Self.raw("started", added: Self.daysAgo(1)), Self.raw("gone", added: Self.daysAgo(2))])
        let store = try await searched(server)
        XCTAssertEqual(row(store), ["started", "gone", "e0", "e1"])

        // Started on another device, then removed from Continue Watching
        // there: no place is left, but the play still counts.
        server.put(Self.raw("started", added: Self.daysAgo(1), plays: 1))
        server.remove("gone")
        await store.check(for: scope, reads: server.reads)?.value
        XCTAssertEqual(row(store), ["e0", "e1"])

        // Even if the server were to call it new again.
        server.put(Self.raw("started", added: Self.daysAgo(1)))
        await store.searchIfDue(for: scope, reads: server.reads, now: Date().addingTimeInterval(3_700))?.value
        await comeBack(store, server)
        XCTAssertEqual(row(store), ["e0", "e1"])
    }

    func testATitleOrShowTheViewerRemovedNeverComesForwardAgain() async throws {
        for removed in ["back", "show-back"] {
            let server = Server([Self.raw("back")]), defaults = try suite()
            let store = try await searched(server, NextUpReturns(defaults: defaults))
            XCTAssertEqual(row(store), ["back", "e0", "e1"])
            store.viewerRemoved([removed, nil], serverID: "server", userID: "someone")
            XCTAssertEqual(row(store), ["back", "e0", "e1"], "Another profile's removal")
            store.viewerRemoved([removed, nil], serverID: "server", userID: "user")
            XCTAssertEqual(row(store), ["e0", "e1"], removed)

            let relaunched = NextUpReturns(defaults: defaults)
            await relaunched.searchIfDue(for: scope, reads: server.reads, now: Date().addingTimeInterval(3_700))?.value
            XCTAssertEqual(row(relaunched), ["e0", "e1"], removed)
        }
    }

    func testARemovedShowReturnsForALaterSeason() async throws {
        let server = Server([Self.raw("back")])
        let store = try store()
        store.check(for: scope, reads: server.reads)
        store.viewerRemoved(["show-back"], serverID: "server", userID: "user", now: Self.daysAgo(2))
        _ = try await searched(server, store)
        XCTAssertEqual(row(store), ["back", "e0", "e1"])
    }

    /// The premiere can be the only episode out, so nothing in the server's
    /// own rows says it has been watched.
    func testAWatchedPremiereLeavesStraightAwayAndUndoPutsItBack() async throws {
        let server = Server([Self.raw("back")])
        for marked in ["back", "season-back", "show-back"] {
            let store = try await searched(server)
            XCTAssertEqual(row(store), ["back", "e0", "e1"])
            store.marked(marked, watched: true, serverID: "server", userID: "user")
            XCTAssertEqual(row(store), ["e0", "e1"], marked)
            // The server names the next episode meanwhile.
            XCTAssertEqual(row(store, [Self.item("next", series: "show-back"), Self.item("e0")]), ["next", "e0"])
            store.marked(marked, watched: false, serverID: "server", userID: "user")
            XCTAssertEqual(row(store), ["back", "e0", "e1"], marked)
        }

        // The same once a check has seen it watched.
        let store = try await searched(server)
        XCTAssertEqual(row(store), ["back", "e0", "e1"])
        server.put(Self.raw("back", played: true, plays: 1))
        await store.check(for: scope, reads: server.reads)?.value
        XCTAssertEqual(row(store), ["e0", "e1"])
        store.marked("back", watched: false, serverID: "server", userID: "user")
        XCTAssertEqual(row(store), ["back", "e0", "e1"])
    }

    /// The hourly search ends while Undo is still offered, and leaves the
    /// watched episode out.
    func testUndoAfterASearchStillPutsThePremiereBack() async throws {
        let server = Server([Self.raw("back")])
        let store = try await searched(server)
        XCTAssertEqual(row(store), ["back", "e0", "e1"])
        store.marked("back", watched: true, serverID: "server", userID: "user")
        server.put(Self.raw("back", played: true, plays: 1))
        let later = Date().addingTimeInterval(3_700)
        await store.searchIfDue(for: scope, reads: server.reads, now: later)?.value
        XCTAssertEqual(row(store), ["e0", "e1"])
        store.marked("back", watched: false, serverID: "server", userID: "user")
        XCTAssertEqual(row(store), ["back", "e0", "e1"])
        // Nor one that read it as watched and ends after the Undo.
        store.marked("back", watched: true, serverID: "server", userID: "user")
        let answer = server.hold(), before = server.requests.count
        let search = store.searchIfDue(for: scope, reads: server.reads, now: later.addingTimeInterval(3_700))
        XCTAssertNotNil(search)
        let deadline = ContinuousClock.now + .seconds(5)
        while server.requests.count == before, ContinuousClock.now < deadline { await Task.yield() }
        store.marked("back", watched: false, serverID: "server", userID: "user")
        answer.finish()
        await search?.value
        XCTAssertEqual(row(store), ["back", "e0", "e1"])
        // Unless its library was left out meanwhile.
        store.marked("back", watched: true, serverID: "server", userID: "user")
        store.noteExcluded(["shows"], for: scope)
        store.marked("back", watched: false, serverID: "server", userID: "user")
        XCTAssertEqual(row(store), ["e0", "e1"])
    }

    /// Home reads the new setting while a check and a search that read the
    /// old one are still out.
    func testAnswersFromBeforeALibraryWasLeftOutAreDropped() async throws {
        let server = Server([Self.raw("back")])
        let store = try await searched(server)
        XCTAssertEqual(row(store), ["back", "e0", "e1"])
        let answer = server.hold()
        let later = Date().addingTimeInterval(3_700)
        let check = store.check(for: scope, reads: server.reads)
        let search = store.searchIfDue(for: scope, reads: server.reads, now: later)
        XCTAssertNotNil(search)
        // Both have read the setting once their lists are asked for.
        let deadline = ContinuousClock.now + .seconds(5)
        while server.requests.filter({ $0 == "nextUp" }).count < 2 || !server.requests.contains("episodes back"),
              ContinuousClock.now < deadline { await Task.yield() }
        try await Task.sleep(for: .milliseconds(20))
        store.noteExcluded(["shows"], for: scope)
        answer.finish()
        await check?.value
        await search?.value
        XCTAssertEqual(row(store), ["e0", "e1"])
    }

    /// The setting is read on every Home load, but only counts once.
    func testAFailedSearchAfterALibraryWasLeftOutStillWaits() async throws {
        let server = Server([Self.raw("back")])
        let store = try await searched(server)
        store.noteExcluded(["shows"], for: scope)
        server.setDown(true)
        let now = Date()
        let search = store.searchIfDue(for: scope, reads: server.reads, now: now)
        XCTAssertNotNil(search, "Asked again at once")
        await search?.value
        store.noteExcluded(["shows"], for: scope)
        XCTAssertNil(store.searchIfDue(for: scope, reads: server.reads, now: now.addingTimeInterval(60)))
        XCTAssertNotNil(store.searchIfDue(for: scope, reads: server.reads, now: now.addingTimeInterval(700)))
    }

    func testACheckFromBeforeAMarkDoesNotBringAWatchedEpisodeBack() async throws {
        let server = Server([Self.raw("back")])
        let store = try await searched(server)
        XCTAssertEqual(row(store), ["back", "e0", "e1"])
        let answer = server.hold()
        let check = store.check(for: scope, reads: server.reads)
        // Let it read what the server holds now.
        let deadline = ContinuousClock.now + .seconds(5)
        while server.requests.last != "episodes back" || server.requests.count < 4, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertEqual(server.requests.last, "episodes back")
        store.marked("back", watched: true, serverID: "server", userID: "user")
        answer.finish()
        await check?.value
        XCTAssertEqual(row(store), ["e0", "e1"])
    }

    func testTheServersOwnRowsWin() async throws {
        let server = Server([Self.raw("back")])
        let another = Self.item("later", series: "show-back")
        let started = Self.item("back", started: true)
        let store = try await searched(server)
        XCTAssertEqual(row(store, [Self.item("e0"), another]), ["e0", "later"])
        XCTAssertEqual(row(store), ["e0", "e1"], "It doesn't come back while Home is open")
        for watching in [another, started] {
            await comeBack(store, server)
            XCTAssertEqual(row(store, beside: [watching]), ["e0", "e1"])
        }
        await comeBack(store, server)
        XCTAssertEqual(row(store, [Self.item("e0"), Self.item("back")]), ["back", "e0"], "Moved, not repeated")
    }

    func testALibraryLeftOutOfHomeSinceTheSearchBringsNothingForward() async throws {
        let server = Server([Self.raw("back")]), defaults = try suite()
        _ = try await searched(server, NextUpReturns(defaults: defaults))

        // The server still answers for the show when it's asked by ID.
        server.leaveOut(["shows"])
        let store = NextUpReturns(defaults: defaults)
        await store.check(for: scope, reads: server.reads)?.value
        XCTAssertEqual(row(store), ["e0", "e1"])
        // Its own Next Up leaves the library out, and is asked again now.
        server.remove("back")
        let search = store.searchIfDue(for: scope, reads: server.reads)
        XCTAssertNotNil(search)
        await search?.value
        await comeBack(store, server)
        XCTAssertEqual(row(store), ["e0", "e1"])
        XCTAssertNil(store.searchIfDue(for: scope, reads: server.reads))
    }

    func testASeasonLeftAloneForAMonthGoesBackToItsOwnPlace() async throws {
        let store = try await searched(Server([Self.raw("back", added: Self.daysAgo(3))]))
        let items = [Self.item("e0")]
        XCTAssertEqual(ids(store.arranged(items, for: scope, now: Date().addingTimeInterval(28 * 86_400))), ["e0"])
    }

    // MARK: Profiles

    func testAnotherProfileSeesNothingAndADeletedOneLeavesNothing() async throws {
        let server = Server([Self.raw("back")]), defaults = try suite()
        let store = try await searched(server, NextUpReturns(defaults: defaults))
        XCTAssertEqual(ids(store.arranged([Self.item("e0")], for: "vivid.test.server.other")), ["e0"])
        store.forget(serverID: "server", userID: "other")
        XCTAssertEqual(row(store), ["back", "e0", "e1"])
        store.forget(serverID: "server", userID: "user")
        XCTAssertEqual(row(store), ["e0", "e1"])
        XCTAssertNil(NextUpReturns(defaults: defaults).check(for: scope, reads: server.reads))
    }

    func testASearchStillRunningWhenAProfileIsDeletedSavesNothing() async throws {
        let server = Server([Self.raw("back")]), defaults = try suite()
        let store = NextUpReturns(defaults: defaults)
        let answer = server.hold()
        let search = store.searchIfDue(for: scope, reads: server.reads)
        store.forget(serverID: "server", userID: "user")
        answer.finish()
        await search?.value
        XCTAssertNil(NextUpReturns(defaults: defaults).check(for: scope, reads: server.reads))
        XCTAssertEqual(row(store), ["e0", "e1"])
    }

    // MARK: Pages

    /// Reads every page as See All does: the offset counts every card sent,
    /// and repeats are dropped.
    private func readAll(_ store: NextUpReturns, _ reads: NextUpReturns.Reads, server: [String], limit: Int) async throws -> [String] {
        var seen = Set<String>()
        var shown: [String] = []
        var offset = 0
        while true {
            let reply = try await store.page(for: scope, offset: String(offset), reads: reads) { from in
                let start = Int(from) ?? 0
                let page = Array(server.dropFirst(start).prefix(limit))
                return ["items": page.map { Self.item($0) }, "hasMore": start + page.count < server.count]
            }
            shown += ids(reply).filter { seen.insert($0).inserted }
            offset += ids(reply).count
            guard reply["hasMore"] as? Bool == true, !ids(reply).isEmpty else { return shown }
        }
    }

    func testReturningShowsComeFirstAndNoPageLosesAnything() async throws {
        let all = (0..<130).map { "e\($0)" }
        for front in [["e90"], ["e3"], ["e129", "e19", "e64"], ["e0", "e1"], ["e20", "e21", "e22", "e23", "e24"], []] {
            for limit in [20, 60] {
                let server = Server(front.enumerated().map { Self.raw($1, added: Self.daysAgo(Double($0) + 1)) })
                let store = try await searched(server)
                let shown = try await readAll(store, server.reads, server: all, limit: limit)
                XCTAssertEqual(shown, front + all.filter { !front.contains($0) }, "\(front) by \(limit)")
            }
        }
    }

    /// See All has read its first page when Home loads with a new find.
    func testALaterPageKeepsAShowItsFirstPageNeverHad() async throws {
        let all = (0..<100).map { "e\($0)" }
        let server = Server([Self.raw("e91")])
        let store = try store()
        let load: (String) -> [String: Any] = { start in
            ["items": all.dropFirst(Int(start) ?? 0).prefix(60).map { Self.item($0) }]
        }
        let first = ids(try await store.page(for: scope, offset: "0", reads: server.reads, load: load))
        _ = try await searched(server, store)
        await comeBack(store, server)
        XCTAssertEqual(row(store).first, "e91")
        let second = ids(try await store.page(for: scope, offset: String(first.count), reads: server.reads, load: load))
        XCTAssertEqual(Set(first + second), Set(all))
    }

    func testInARowEmbyMergedTheyFollowWhatIsStarted() async throws {
        let store = try await searched(Server([Self.raw("back")]))
        let items = [Self.item("film", started: true), Self.item("next"), Self.item("back")]
        XCTAssertEqual(ids(store.arranged(items, afterStarted: true, for: scope)), ["film", "back", "next"])
    }

    // MARK: The servers' own requests

    private func stubbedSession(_ answer: @escaping (_ path: String, _ query: [String: String]) -> Any?) -> URLSession {
        ReturningShowsStub.answer = answer
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReturningShowsStub.self]
        let session = URLSession(configuration: configuration)
        self.session = session
        return session
    }

    /// What both servers answer alike. Without `checksAnswer` a check by ID
    /// never gets one.
    private static func common(_ path: String, _ query: [String: String], checksAnswer: Bool) -> [String: Any]? {
        if let ids = query["Ids"] {
            XCTAssertEqual(ids, "back")
            guard checksAnswer else { return nil }
            return ["Items": [raw("back")]]
        }
        if path.hasSuffix("/Shows/NextUp") {
            if query["Limit"] == "200" { return ["Items": [raw("e0", episode: 4), raw("back")]] }
            return page(query)
        }
        if query["Filters"] == "IsPlayed" {
            XCTAssertEqual(query["ParentId"], "show-back")
            let state = ["LastPlayedDate": ISO8601DateFormatter().string(from: daysAgo(500))]
            return ["Items": [["SeriesId": "show-back", "UserData": state]]]
        }
        if path.hasSuffix("/Users/viewer") { return ["Configuration": ["LatestItemsExcludes": [String]()]] }
        return ["Items": [Any](), "TotalRecordCount": 0]
    }

    private static func page(_ query: [String: String]) -> [String: Any] {
        let all = (0..<70).map { raw("e\($0)", episode: 4) }
        let start = Int(query["StartIndex"] ?? "") ?? 0
        return ["Items": Array(all.dropFirst(start).prefix(Int(query["Limit"] ?? "") ?? 0)), "TotalRecordCount": all.count]
    }

    private func homeRow(_ home: [String: Any], _ type: String) throws -> [String] {
        let sections = try XCTUnwrap(home["sections"] as? [[String: Any]])
        return ids(try XCTUnwrap(sections.first { $0["sectionType"] as? String == type }))
    }

    func testJellyfinHomeAndSeeAllShowAReturningShowWithoutWaiting() async throws {
        let checks = CheckSwitch()
        let session = stubbedSession { Self.common($0, $1, checksAnswer: checks.isOn) }
        let adapter = JellyfinAdapter(connection: JellyfinConnection(
            serverURL: "https://returning.example.test", token: "token", userID: "viewer", identity: nil, sessionOverride: session
        ))
        let store = try store()
        await store.searchIfDue(for: adapter.storagePrefix, reads: adapter.returnReads)?.value
        // From here the check never answers.
        checks.isOn = false
        let home = try await adapter.home(shown: HomeRowRecovery.ShownRows.none, returns: store)
        XCTAssertEqual(try homeRow(home, "next_up"), ["back"] + (0..<20).map { "e\($0)" })
        let first = ids(try await adapter.homePage(id: "next_up", offset: "0", limit: "60", returns: store))
        XCTAssertEqual(first.first, "back")
        let last = ids(try await adapter.homePage(id: "next_up", offset: String(first.count), limit: "60", returns: store))
        XCTAssertEqual(Set(first + last), Set(["back"] + (0..<70).map { "e\($0)" }))
    }

    func testEmbysOwnNextUpSectionShowsAReturningShow() async throws {
        let session = stubbedSession { path, query in
            if path.hasSuffix("/System/Info/Public") { return ["Version": "4.10.0.4"] }
            if path.hasSuffix("/HomeSections") {
                return [["Id": "resume1", "Name": "Continue", "SectionType": "resume"],
                        ["Id": "next1", "Name": "Next", "SectionType": "nextup"]]
            }
            if path.hasSuffix("/Sections/next1/Items") { return Self.page(query) }
            return Self.common(path, query, checksAnswer: true)
        }
        let adapter = EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://returning.example.test", token: "token", userID: "viewer", identity: nil, sessionOverride: session
        ))
        let store = try store()
        await store.searchIfDue(for: adapter.storagePrefix, reads: adapter.returnReads)?.value
        let home = try await adapter.home(returns: store)
        XCTAssertEqual(try homeRow(home, "next_up").prefix(3), ["back", "e0", "e1"])
        XCTAssertEqual(try homeRow(home, "continue_watching"), [])
        // See All asks for that section by Emby's own ID, or by its type.
        for id in ["next1", "next_up"] {
            let page = try await adapter.homePage(id: id, offset: "0", limit: "60", returns: store)
            XCTAssertEqual(ids(page).prefix(2), ["back", "e0"], id)
        }
        let resume = try await adapter.homePage(id: "resume1", offset: "0", limit: "60", returns: store)
        XCTAssertEqual(ids(resume), [])
    }
}

private final class CheckSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = true
    var isOn: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Answers with JSON, or not at all for a nil answer.
private final class ReturningShowsStub: URLProtocol {
    // Read and written only while `lock` is held.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored: ((String, [String: String]) -> Any?)?
    static var answer: ((String, [String: String]) -> Any?)? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let answer = Self.answer else {
            client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
            return
        }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let body = answer(url.path, Dictionary(items.map { ($0.name, $0.value ?? "") }) { _, last in last }) else { return }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
