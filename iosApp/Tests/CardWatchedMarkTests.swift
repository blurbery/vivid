import Synchronization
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

    // MARK: Quick presses

    private func mark(_ played: Bool) -> CardWatchedMarks.Mark { .init(contentId: "1", played: played) }

    /// Watched, then Unwatched before the first is saved.
    func testTheNewestPressStaysOnScreenUntilItsOwnAnswer() {
        var card = CardWatchedState()
        card.press(true)
        card.press(false)
        card.marked(mark(true), over: false)
        XCTAssertEqual(card.shown, false)
        card.finish(confirmed: true)
        XCTAssertEqual(card.shown, false)
        var refused = card
        card.marked(mark(false), over: false)
        card.finish(confirmed: false)
        XCTAssertEqual(card.shown, false)
        refused.finish(confirmed: nil)
        XCTAssertEqual(refused.shown, true, "back to what the server did take")
    }

    func testARefusedPressGoesBackAndAMarkMadeElsewhereShows() {
        var card = CardWatchedState()
        card.press(true)
        card.finish(confirmed: nil)
        XCTAssertNil(card.shown)
        card.marked(mark(true), over: false)
        XCTAssertEqual(card.shown, true)
        card.refreshed()
        XCTAssertNil(card.shown, "the server's own answer")
    }

    // MARK: Lists read before a mark

    private func item(askedAt date: Date, played: Bool = false, inWatchlist: Bool = false) throws -> BrowseItem {
        let row: [String: Any] = ["contentId": "film", "type": "movie", "title": "Film",
                                  "userState": ["played": played, "isFavorite": false, "inWatchlist": inWatchlist]]
        let data = try JSONSerialization.data(withJSONObject: row)
        return try ListReadTime.$asked.withValue(date) { try JSONDecoder().decode(BrowseItem.self, from: data) }
    }

    private func marks(_ changes: [(String, Bool)]) async throws -> CardWatchedMarks {
        let center = NotificationCenter()
        let marks = CardWatchedMarks(center: center, isCurrent: { _, _ in true })
        for (id, played) in changes {
            center.post(name: .watchedMarkDidChange, object: WatchedMarkChange(contentId: id, played: played, serverId: "s", profileId: "p"))
        }
        try await Task.sleep(for: .milliseconds(20))
        return marks
    }

    /// The answer was on its way when the title was marked.
    func testAMarkMadeAfterAListWasAskedForShowsOnIt() async throws {
        let before = Date()
        let marks = try await marks([("film", true)])
        let older = try item(askedAt: before), newer = try item(askedAt: Date())
        XCTAssertEqual(marks.state(of: older)?.played, true)
        XCTAssertEqual(marks.state(of: newer)?.played, false, "asked for since, so the server knows")
        XCTAssertEqual(older, newer, "the time makes no two titles different")
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(older)) as? [String: Any])
        XCTAssertNil(saved["readAt"])
        XCTAssertEqual(saved["contentId"] as? String, "film")
    }

    func testOnlyTheNewestMarkCounts() async throws {
        let marks = try await marks([("film", true), ("film", false)])
        XCTAssertFalse(marks.isLatest("film", played: true))
        XCTAssertTrue(marks.isLatest("film", played: false))
        XCTAssertTrue(marks.isLatest("other", played: true))
    }

    /// The save that ends late can belong to a profile no longer in use.
    func testAnotherProfilesNewestMarkIsStillKnown() async throws {
        let center = NotificationCenter()
        let marks = CardWatchedMarks(center: center, isCurrent: { _, profile in profile == "b" })
        for (played, profile) in [(true, "a"), (false, "a"), (true, "b")] {
            center.post(name: .watchedMarkDidChange, object: WatchedMarkChange(contentId: "film", played: played, serverId: "s", profileId: profile))
        }
        // However many others come after it.
        for id in 0..<600 {
            center.post(name: .watchedMarkDidChange, object: WatchedMarkChange(contentId: "\(id)", played: true, serverId: "s", profileId: "b"))
        }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(marks.isLatest("film", played: true, server: "s", profile: "a"))
        XCTAssertTrue(marks.isLatest("film", played: false, server: "s", profile: "a"))
        XCTAssertTrue(marks.isLatest("film", played: true, server: "s", profile: "b"))
        XCTAssertTrue(marks.isLatest("film", played: true, server: "other", profile: "a"))
    }

    // MARK: Silo's Watchlist

    func testAFilmSiloTookOffTheWatchlistSaysSo() async throws {
        let key = CacheKey.itemUserState("film")
        defer { ResponseCache.shared.remove(key) }
        let asked = try item(askedAt: Date(), inWatchlist: true)
        // Still there at first: Silo takes it off after it has replied.
        for (answers, leaves) in [([true, false], true), ([true, true], false)] {
            ResponseCache.shared.remove(key)
            let marks = try await marks([("film", true)])
            let listed = Answers(answers)
            let left = await marks.checkWatchlist(contentId: "film", isFavorite: true, isListed: { _ in listed.next() }, pause: { _ in })
            XCTAssertEqual(left, leaves)
            XCTAssertEqual(marks.leftWatchlist?.contentId, leaves ? "film" : nil)
            XCTAssertEqual(marks.state(of: asked)?.inWatchlist, !leaves)
        }
    }

    /// Undone while the question was on its way: its late answer mustn't take
    /// back what Undo put on the list again.
    func testAnAnswerAfterAnUndoChangesNothing() async throws {
        let center = NotificationCenter()
        let marks = CardWatchedMarks(center: center, isCurrent: { _, _ in true })
        func mark(_ played: Bool) {
            center.post(name: .watchedMarkDidChange, object: WatchedMarkChange(contentId: "film", played: played, serverId: "s", profileId: "p"))
        }
        mark(true)
        try await Task.sleep(for: .milliseconds(50))
        let (asked, ask) = AsyncStream<Void>.makeStream()
        let (answered, answer) = AsyncStream<Void>.makeStream()
        let check = Task {
            await marks.checkWatchlist(contentId: "film", isFavorite: false, isListed: { _ in
                ask.finish()
                for await _ in answered {}
                return false
            }, pause: { _ in })
        }
        for await _ in asked {}
        mark(false)
        try await Task.sleep(for: .milliseconds(50))
        answer.finish()
        let left = await check.value
        XCTAssertFalse(left)
        XCTAssertNil(marks.leftWatchlist)
    }

    /// Taken off by hand before Silo's own removal was asked about.
    func testAFilmTakenOffByHandIsNotSilosDoing() async throws {
        let marks = try await marks([("film", true)])
        let left = await marks.checkWatchlist(contentId: "film", isFavorite: false, isListed: { _ in false },
                                              isTakenOff: { _ in true }, pause: { _ in })
        XCTAssertFalse(left)
        XCTAssertNil(marks.leftWatchlist)
    }

    func testAFilmMarkedUnwatchedAgainKeepsItsPlace() async throws {
        let marks = try await marks([("film", true), ("film", false)])
        let left = await marks.checkWatchlist(contentId: "film", isFavorite: false, isListed: { _ in false }, pause: { _ in })
        XCTAssertFalse(left)
        XCTAssertNil(marks.leftWatchlist)
    }

    /// Silo can still be taking the film off when the mark is taken back.
    func testUndoPutsTheFilmBackOnTheWatchlist() async throws {
        let key = CacheKey.itemUserState("film")
        defer { ResponseCache.shared.remove(key) }
        for (answers, adds) in [([true, false, true], 1), ([false, true, true], 1), ([true, true, true], 0)] {
            ResponseCache.shared.remove(key)
            let marks = try await marks([("film", true), ("film", false)])
            let listed = Answers(answers)
            var added = 0
            await marks.returnToWatchlist(contentId: "film", isFavorite: false, scope: VividCacheScope.current, isListed: { _ in listed.next() },
                                          add: { _, _ in added += 1; return true }, pause: { _ in })
            XCTAssertEqual(added, adds)
            XCTAssertEqual(marks.leftWatchlist?.isBack, adds > 0 ? true : nil)
        }
    }

    /// Put back, then taken off by hand before the second look.
    func testAFilmRemovedAfterUndoPutItBackStaysOff() async throws {
        defer { ResponseCache.shared.remove(CacheKey.itemUserState("film")) }
        let marks = try await marks([("film", true), ("film", false)])
        var added = 0
        await marks.returnToWatchlist(
            contentId: "film", isFavorite: false, scope: VividCacheScope.current, isListed: { _ in false },
            add: { _, _ in added += 1; return true }, isTakenOff: { _ in added > 0 }, pause: { _ in }
        )
        XCTAssertEqual(added, 1)
    }

    /// Its page was opened after Silo took it off, and read that it's off.
    func testReadingThatSiloTookItOffIsNotTakingItOff() async throws {
        let key = CacheKey.itemUserState("film")
        defer { ResponseCache.shared.remove(key) }
        let marks = try await marks([("film", true), ("film", false)])
        ResponseCache.shared.set(UserItemState(isFavorite: false, inWatchlist: false), for: key)
        let listed = Answers([false, true, true])
        var added = 0
        await marks.returnToWatchlist(contentId: "film", isFavorite: false, scope: VividCacheScope.current,
                                      isListed: { _ in listed.next() }, add: { _, _ in added += 1; return true }, pause: { _ in })
        XCTAssertEqual(added, 1)
    }

    /// Someone else started watching before it ran.
    func testNothingGoesOnAnotherProfilesWatchlist() async throws {
        let marks = try await marks([("film", true), ("film", false)])
        await marks.returnToWatchlist(contentId: "film", isFavorite: false, scope: "another", isListed: { _ in false },
                                      add: { _, _ in XCTFail("Added for someone else"); return true }, pause: { _ in })
    }

    /// Added from the card's own menu, whose row is from before that.
    func testACardKnowsWhatWasJustDoneToTheWatchlist() {
        let (server, profile) = ("server", "me")
        let marks = CardWatchedMarks(center: .init(), viewer: { (server, profile) })
        XCTAssertFalse(marks.isListed("film", inRow: false))
        marks.noteWatchlistChange("film", isListed: true, server: server, profile: "another")
        XCTAssertFalse(marks.isListed("film", inRow: false))
        marks.noteWatchlistChange("film", isListed: true, server: server, profile: profile)
        XCTAssertTrue(marks.isListed("film", inRow: false))
        marks.noteWatchlistChange("film", isListed: false, server: server, profile: profile)
        XCTAssertFalse(marks.isListed("film", inRow: true))
        XCTAssertTrue(marks.isTakenOffByHand("film", since: .distantPast))
        XCTAssertFalse(marks.isTakenOffByHand("film", since: Date()), "before the mark being undone")
        // Asked for before the change, then after it was put back elsewhere.
        marks.noteListed(["film"], askedAt: .distantPast)
        XCTAssertFalse(marks.isListed("film", inRow: true))
        marks.noteListed(["other"], askedAt: Date())
        XCTAssertFalse(marks.isListed("film", inRow: true))
        marks.noteListed(["film"], askedAt: Date())
        XCTAssertTrue(marks.isListed("film", inRow: true))
    }

    /// Taken off by hand while Undo's own addition is on its way: that one
    /// has to reach the server first, and nothing puts the film back after.
    func testAChangeByHandHasTheLastWord() async {
        let marks = CardWatchedMarks(center: .init(), viewer: { ("server", "me") })
        let (sent, finishSending) = AsyncStream<Void>.makeStream()
        var order: [String] = []
        let adding = Task {
            await marks.putBack("film", server: "server", profile: "me") {
                order.append("adding")
                for await _ in sent {}
                order.append("added")
                return true
            }
        }
        defer { finishSending.finish() }
        func wait(until condition: () -> Bool) async {
            let deadline = ContinuousClock.now + .seconds(5)
            while !condition(), ContinuousClock.now < deadline { await Task.yield() }
            XCTAssertTrue(condition(), "Timed out waiting")
        }
        await wait { !order.isEmpty }
        XCTAssertFalse(marks.isTakenOffByHand("film", since: .distantPast))
        let removing = Task {
            let hasWaited = await marks.beginWatchlistChange("film", server: "server", profile: "me")
            order.append("removing")
            return hasWaited
        }
        await wait { marks.isTakenOffByHand("film", since: .distantPast) }
        XCTAssertEqual(order, ["adding"])
        finishSending.finish()
        let (isAdded, hasWaited) = await (adding.value, removing.value)
        XCTAssertTrue(isAdded)
        XCTAssertTrue(hasWaited)
        XCTAssertEqual(order, ["adding", "added", "removing"])

        // One the server turned down leaves nothing behind.
        marks.endWatchlistChange("film", isListed: nil, server: "server", profile: "me")
        XCTAssertFalse(marks.isTakenOffByHand("film", since: .distantPast))
        let waitsAgain = await marks.beginWatchlistChange("film", server: "server", profile: "me")
        XCTAssertFalse(waitsAgain)
        marks.endWatchlistChange("film", isListed: false, server: "server", profile: "me")
        XCTAssertTrue(marks.isTakenOffByHand("film", since: .distantPast))
    }

    /// The film was marked again while it was going back: that mark takes it
    /// off, so nothing is said or tried again.
    func testAFilmMarkedAgainWhileGoingBackIsNoFailure() async throws {
        defer { ResponseCache.shared.remove(CacheKey.itemUserState("film")) }
        for isAdded in [true, false] {
            let center = NotificationCenter()
            let marks = CardWatchedMarks(center: center, isCurrent: { _, _ in true })
            func mark(_ played: Bool) async throws {
                center.post(name: .watchedMarkDidChange, object: WatchedMarkChange(contentId: "film", played: played, serverId: "s", profileId: "p"))
                try await Task.sleep(for: .milliseconds(50))
            }
            try await mark(false)
            let isBack = await marks.returnToWatchlist(
                contentId: "film", isFavorite: false, scope: VividCacheScope.current, waits: [.zero], isListed: { _ in false },
                add: { _, _ in
                    try? await mark(true)
                    return isAdded
                }, isTakenOff: { _ in false }, pause: { _ in }
            )
            XCTAssertTrue(isBack)
            XCTAssertNil(marks.leftWatchlist)
        }
    }

    /// The server took it, but its answer was lost: the cards hear once a
    /// look finds it there.
    func testAFilmFoundBackAfterALostAnswerIsShownBack() async throws {
        let key = CacheKey.itemUserState("film")
        defer { ResponseCache.shared.remove(key) }
        let marks = try await marks([("film", true), ("film", false)])
        let listed = Answers([false, true, true])
        let isBack = await marks.returnToWatchlist(
            contentId: "film", isFavorite: false, scope: VividCacheScope.current, isListed: { _ in listed.next() },
            add: { _, _ in false }, isTakenOff: { _ in false }, pause: { _ in }
        )
        XCTAssertTrue(isBack)
        XCTAssertEqual(marks.leftWatchlist?.isBack, true)
        XCTAssertEqual(ResponseCache.shared.get(key, as: UserItemState.self)?.inWatchlist, true)
    }

    func testAFilmThatCouldNotGoBackOnTheWatchlistIsAFailure() async throws {
        defer { ResponseCache.shared.remove(CacheKey.itemUserState("film")) }
        // A read that fails, one that finds it gone, and one that finds it.
        let cases: [(listed: [Bool?], taken: Bool, isBack: Bool)] = [
            ([nil, nil, nil], true, false), ([false, false, false], false, false), ([false, nil, nil], true, true),
            ([nil, nil, true], false, true), ([true, true, false], false, false),
        ]
        for test in cases {
            let marks = try await marks([("film", true), ("film", false)])
            let listed = Mutex(test.listed)
            let isBack = await marks.returnToWatchlist(
                contentId: "film", isFavorite: false, scope: VividCacheScope.current,
                isListed: { _ in
                    guard let answer = listed.withLock({ $0.removeFirst() }) else { throw URLError(.timedOut) }
                    return answer
                }, add: { _, _ in test.taken }, pause: { _ in }
            )
            XCTAssertEqual(isBack, test.isBack, "\(test)")
        }
    }

    /// Taken off by hand while the pill was up.
    func testUndoLeavesOffAFilmTheViewerRemoved() async throws {
        let marks = try await marks([("film", true), ("film", false)])
        await marks.returnToWatchlist(
            contentId: "film", isFavorite: false, scope: VividCacheScope.current, isListed: { _ in false },
            add: { _, _ in XCTFail("The viewer took it off"); return true }, isTakenOff: { _ in true }, pause: { _ in }
        )
    }

    private final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var left: [Bool]
        init(_ answers: [Bool]) { left = answers }
        func next() -> Bool { lock.withLock { left.isEmpty ? false : left.removeFirst() } }
    }
}
