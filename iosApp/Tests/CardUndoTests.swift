import Synchronization
import SwiftUI
import XCTest
@testable import Vivid

/// Undo after Remove from Continue Watching and Mark as Watched on iPhone
/// and iPad: which change it's for, whose it is and what it sends.
@MainActor
final class CardUndoTests: XCTestCase {
    private struct Refused: Error {}
    private var suites: [String] = []

    private var isChoosing: @MainActor () -> Bool = { false }

    /// The app these run in can be at Who's watching itself.
    override func setUp() async throws {
        try await super.setUp()
        isChoosing = CardUndo.shared.isChoosing
        CardUndo.shared.isChoosing = { false }
    }

    override func tearDown() async throws {
        CardUndo.shared.isChoosing = isChoosing
        for name in suites { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        suites = []
        UndoStub.log.withLock { $0 = .init() }
        ResponseCache.shared.remove(CacheKey.homeSections)
        CardUndo.shared.dismiss()
        try await super.tearDown()
    }

    private func wait(until condition: @MainActor () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
    }

    // MARK: The pill

    private func pill(stay: Duration = .seconds(60), center: NotificationCenter = .init(),
                      scope: @escaping @MainActor () -> String? = { "first" },
                      isChoosing: @escaping @MainActor () -> Bool = { false }) -> CardUndo {
        CardUndo(center: center, stay: { stay }, currentScope: scope, isChoosing: isChoosing, isCurrent: { server, _ in server == "server" })
    }

    private func offer(_ id: String = "1", scope: String? = "first", change: CardUndo.Change = .removed,
                       undo: @escaping @MainActor () async throws -> Void = {}) -> CardUndo.Offer {
        .init(contentId: id, title: "Film \(id)", change: change, scope: scope, undo: undo)
    }

    func testUndoRunsOnceAndGoes() async {
        var runs = 0
        let undo = pill()
        undo.show(offer { runs += 1 }, for: undo.press("1"))
        await undo.undo()
        await undo.undo()
        XCTAssertEqual(runs, 1)
        XCTAssertFalse(undo.isShowing)
    }

    /// Film A's answer comes after film B was marked: B's Undo is the one up.
    func testOnlyTheNewestPressOffersUndo() {
        let undo = pill()
        let first = undo.press("a")
        let second = undo.press("b")
        undo.show(offer("b"), for: second)
        undo.show(offer("a"), for: first)
        XCTAssertEqual(undo.offer?.title, "Film b")
        _ = undo.press("c")
        XCTAssertFalse(undo.isShowing, "It went as soon as something newer was chosen")
    }

    func testAFailedUndoSaysSoAndCanBeTriedAgain() async {
        var fails = true
        let undo = pill()
        undo.show(offer { if fails { throw Refused() } }, for: undo.press("1"))
        await undo.undo()
        XCTAssertTrue(undo.hasFailed)
        XCTAssertNotNil(undo.offer)
        fails = false
        await undo.undo()
        XCTAssertFalse(undo.isShowing)
    }

    /// It can be all that still knows film A's place, so it's shown again
    /// once film B's has gone.
    func testAFailedUndoComesBackAfterANewerOne() async {
        let undo = pill()
        undo.show(offer("a") { throw Refused() }, for: undo.press("a"))
        await undo.undo()
        // Another change that has no Undo of its own, or that fails.
        _ = undo.press("other")
        XCTAssertEqual(undo.offer?.contentId, "a")
        undo.show(offer("c"), for: undo.press("c"))
        _ = undo.press("other")
        XCTAssertEqual(undo.offer?.contentId, "a", "Also behind one that had its own")
        undo.show(offer("b"), for: undo.press("b"))
        XCTAssertEqual(undo.offer?.contentId, "b")
        await undo.undo()
        XCTAssertEqual(undo.offer?.contentId, "a")
        XCTAssertTrue(undo.hasFailed)
        undo.show(offer("b"), for: undo.press("b"))
        _ = undo.press("a")
        XCTAssertFalse(undo.isShowing, "Marked again, so its old place no longer fits")
    }

    /// Two failed ones, then a third change: both come back.
    func testEveryFailedUndoComesBack() async {
        let undo = pill()
        for id in ["a", "b"] {
            undo.show(offer(id) { throw Refused() }, for: undo.press(id))
            await undo.undo()
        }
        undo.show(offer("c"), for: undo.press("c"))
        var seen: [String?] = []
        for _ in 0..<4 {
            seen.append(undo.offer?.contentId)
            undo.dismiss()
        }
        XCTAssertEqual(seen, ["c", "b", "a", nil])
    }

    func testALateFailureBringsThePillBack() async {
        let undo = pill()
        undo.failedLate(offer("1", scope: "another"))
        XCTAssertFalse(undo.isShowing)
        undo.show(offer("2"), for: undo.press("2"))
        undo.failedLate(offer("1"))
        XCTAssertEqual(undo.offer?.contentId, "2")
        undo.dismiss()
        XCTAssertEqual(undo.offer?.contentId, "1")
        XCTAssertTrue(undo.hasFailed)
    }

    /// The film was marked, brought back, then removed from Continue
    /// Watching before its Watchlist turned out to have failed.
    func testALateFailureWaitsBehindAnotherChangeToTheSameTitle() async {
        let undo = pill()
        undo.show(offer("1"), for: undo.press("1"))
        undo.failedLate(offer("1", change: .watched))
        XCTAssertEqual(undo.offer?.change, .removed)
        undo.dismiss()
        XCTAssertEqual(undo.offer?.change, .watched)
        XCTAssertTrue(undo.hasFailed)
        // Marked again since, so the older mark has nothing left to undo.
        undo.show(offer("1", change: .watched), for: undo.press("1"))
        undo.failedLate(offer("1", change: .watched))
        undo.dismiss()
        XCTAssertFalse(undo.isShowing)
    }

    /// Who's watching can open with the last profile still signed in.
    func testNothingIsOfferedWhileSomeoneIsChoosing() async throws {
        var isChoosing = false, runs = 0
        let undo = pill(isChoosing: { isChoosing })
        undo.show(offer("1") { throw URLError(.timedOut) }, for: undo.press("1"))
        await undo.undo()
        undo.show(offer("2") { runs += 1 }, for: undo.press("2"))
        XCTAssertTrue(undo.isShowing)
        isChoosing = true
        await undo.undo()
        XCTAssertEqual(runs, 0)
        XCTAssertFalse(undo.isShowing, "nor the failed one behind it")
        undo.show(offer("3"), for: undo.press("3"))
        undo.failedLate(offer("4"))
        XCTAssertFalse(undo.isShowing)
        // It goes by itself too.
        isChoosing = false
        undo.show(offer("5"), for: undo.press("5"))
        isChoosing = true
        await wait { !undo.isShowing }
        XCTAssertFalse(undo.isShowing)
    }

    /// The place is known nowhere else, so a second change the server turns
    /// down mustn't take it along.
    func testAFailedUndoSurvivesAChangeTheServerRefuses() async throws {
        let center = NotificationCenter()
        let undo = pill(center: center)
        func failOnce(_ id: String) async {
            undo.show(offer(id, change: .watched) { throw URLError(.timedOut) }, for: undo.press(id))
            await undo.undo()
            XCTAssertTrue(undo.hasFailed)
        }
        await failOnce("1")
        let refused = undo.press("1")
        XCTAssertFalse(undo.isShowing, "not while the new one is on its way")
        undo.failed(refused)
        XCTAssertEqual(undo.offer?.contentId, "1")
        XCTAssertTrue(undo.hasFailed)

        // The server took it, so the old place is no longer wanted.
        let taken = undo.press("1")
        center.post(name: .watchedMarkDidChange, object: WatchedMarkChange(contentId: "1", played: true, serverId: "server", profileId: "me"))
        try await Task.sleep(for: .milliseconds(50))
        undo.failed(taken)
        XCTAssertFalse(undo.isShowing)

        // Taking its card away isn't about the mark.
        await failOnce("1")
        undo.show(offer("1", change: .removed), for: undo.press("1"))
        XCTAssertEqual(undo.offer?.change, .removed)
        undo.dismiss()
        XCTAssertEqual(undo.offer?.change, .watched)
    }

    func testNothingIsUndoneForSomeoneElse() async {
        var scope = "first"
        var runs = 0
        let undo = pill(scope: { scope })
        undo.show(offer { runs += 1 }, for: undo.press("1"))
        scope = "second"
        await undo.undo()
        XCTAssertEqual(runs, 0)
        XCTAssertFalse(undo.isShowing)
        undo.show(offer(scope: "first"), for: undo.press("1"))
        XCTAssertFalse(undo.isShowing, "A change that finished after the switch shows nothing")
    }

    func testItGoesByItselfAndAtASwitch() async {
        var scope = "first"
        let brief = pill(stay: .milliseconds(50), scope: { scope })
        brief.show(offer(), for: brief.press("1"))
        await wait { !brief.isShowing }
        XCTAssertFalse(brief.isShowing)

        let long = pill(scope: { scope })
        long.show(offer(), for: long.press("1"))
        scope = "second"
        await wait { !long.isShowing }
        XCTAssertFalse(long.isShowing)
    }

    /// The title belongs to whoever was watching, however slow the server is.
    func testAnUndoBeingSentLeavesTheScreenAtASwitch() async {
        var scope = "first"
        let undo = pill(stay: .milliseconds(50), scope: { scope })
        let (held, release) = AsyncStream<Void>.makeStream()
        undo.show(offer { for await _ in held {} }, for: undo.press("1"))
        let undoing = Task { await undo.undo() }
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(undo.isShowing, "It stays while it's being sent")
        scope = "second"
        await wait { !undo.isShowing }
        XCTAssertFalse(undo.isShowing)
        release.finish()
        await undoing.value
        XCTAssertFalse(undo.isShowing)
    }

    /// Marked again on its own page while the pill is up.
    func testAnotherMarkForTheTitleTakesTheOfferAway() async {
        let center = NotificationCenter()
        let undo = pill(center: center)
        undo.show(offer("1"), for: undo.press("1"))
        func post(_ id: String, _ server: String) {
            center.post(name: .watchedMarkDidChange, object: WatchedMarkChange(contentId: id, played: false, serverId: server, profileId: "p"))
        }
        post("2", "server")
        post("1", "another")
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(undo.isShowing, "Another title, and another viewer's")
        post("1", "server")
        await wait { !undo.isShowing }
        XCTAssertFalse(undo.isShowing)
    }

    // MARK: What can be put back

    /// Finished on another device while the menu was open, or before the
    /// title was read again. Silo leaves the first as it was, so the mark
    /// wasn't what finished it.
    func testAWatchFromJustBeforeOrAfterTheMarkOffersNoUndo() throws {
        let reply = CardWatchedMark.serverTime(["date": "Wed, 30 Dec 2026 10:00:09 GMT"])
        let before = [state("film", 60)]
        for (changed, isOffered) in [("2026-12-30T10:00:08Z", true), ("2026-12-30T10:00:07Z", false),
                                     ("2026-12-30T10:00:10Z", true), ("2026-12-30T10:00:12Z", false)] {
            let undo = WatchedUndo(contentId: "film", auth: .undoTest, before: before,
                                   marked: [state(played: true, at: changed)], markedAt: try XCTUnwrap(reply))
            XCTAssertEqual(undo != nil, isOffered, changed)
        }
    }

    private func state(_ id: String = "film", _ position: Double = 0, played: Bool = false, count: Int? = nil,
                       at date: String? = nil) -> SavedWatchState {
        SavedWatchState(itemID: id, position: position, played: played, playCount: count, changedAt: date)
    }

    /// The read before a mark can lose the race with it. Then the old place
    /// isn't known, and an Undo would lose it.
    func testAnAnswerFromAfterTheMarkOffersNoUndo() {
        let marked = [state(played: true)]
        XCTAssertNotNil(WatchedUndo(contentId: "film", auth: .undoTest, before: [state("film", 60)], marked: marked))
        XCTAssertNotNil(WatchedUndo(contentId: "film", auth: .undoTest, before: [state()], marked: marked))
        XCTAssertNil(WatchedUndo(contentId: "film", auth: .undoTest, before: marked, marked: marked))
        XCTAssertNil(WatchedUndo(contentId: "film", auth: .undoTest, before: [state("film", 60)], marked: [state("film", 60)]))
        XCTAssertNil(WatchedUndo(contentId: "film", auth: .undoTest, before: [], marked: marked))
    }

    /// Played somewhere else between the mark and the read after it.
    func testAPlayRightAfterTheMarkOffersNoUndo() {
        XCTAssertNil(WatchedUndo(contentId: "film", auth: .undoTest, before: [state("film", 60), state("cut", 30)],
                                 marked: [state(played: true), state("cut", 9)]), "Its other version was resumed")
        XCTAssertNil(WatchedUndo(contentId: "film", auth: .undoTest, before: [state("film", 60, count: 1)],
                                 marked: [state(played: true, count: 3)]), "Watched again")
    }

    func testAnotherWatchIsToldApart() {
        let marked = state(played: true, count: 1, at: "2026-12-30T10:00:00.1234567Z")
        XCTAssertTrue(state(played: true, count: 1, at: "2026-12-30T10:00:00.1234567Z").isSame(as: marked))
        XCTAssertFalse(state(played: true, count: 2, at: "2026-12-30T10:00:00.1234567Z").isSame(as: marked))
        XCTAssertFalse(state(played: true, count: 1, at: "2026-12-30T10:00:01Z").isSame(as: marked), "Watched again at once")
        XCTAssertFalse(state("film", 0.5, played: true, count: 1, at: "2026-12-30T10:00:00.1234567Z").isSame(as: marked))
        XCTAssertFalse(state(played: true, count: 1).isSame(as: marked))
    }

    // MARK: Requests

    private func api(_ profile: String = "profile-a") async throws -> (VividAPI, TokenStore, CapturedOrdinaryRequestAuth) {
        let suiteName = "vivid.tests.card-undo.\(UUID().uuidString)"
        suites.append(suiteName)
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let store = TokenStore(keychain: SharedKeychain(service: suiteName, accessGroup: nil),
                               defaults: SharedDefaults(suite: suite, standard: suite))
        await store.switchActiveServer(serverId: "server-a")
        await store.setServerUrl("https://a.example.test")
        await store.saveTokens(accessToken: "access", refreshToken: "refresh")
        await store.setProfileId(profile)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UndoStub.self]
        let http = HTTPClient(apiDiscovery: SiloAPIDiscovery(legacyOnly: true),
                              session: URLSession(configuration: configuration), tokenStore: store)
        let captured = await store.captureOrdinaryRequestAuth()
        return (VividAPI(http: http, tokenStore: store), store, try XCTUnwrap(captured))
    }

    /// The server never answers the read, and the mark is sent all the same.
    func testNothingHoldsUpTheMark() async throws {
        UndoStub.log.withLock { $0.neverAnswersLists = true }
        let (api, store, _) = try await api()
        let start = ContinuousClock.now
        try await CardWatchedMark.send(contentId: "film", played: true, card: .init(title: "Film", type: "movie", lists: nil),
                                       api: api, tokens: store)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3))
        XCTAssertTrue(UndoStub.requests.contains("POST /api/v1/watched/film"))
        XCTAssertFalse(CardUndo.shared.isShowing)
        await store.clearTokens()
    }

    /// Marked from a card, then undone, with the place it had.
    func testAMarkedFilmGetsUndoWithItsName() async throws {
        let (api, store, _) = try await api()
        for (type, isOffered) in [("series", false), ("movie", true)] {
            UndoStub.log.withLock {
                $0.film = .init(played: false, position: 3_012)
                $0.marksAfterRead = isOffered
            }
            try await CardWatchedMark.send(contentId: "film", played: true, card: .init(title: "Heat", type: type, lists: nil),
                                           api: api, tokens: store)
            if isOffered { await wait { CardUndo.shared.isShowing } }
            XCTAssertEqual(CardUndo.shared.offer?.title, isOffered ? "Heat" : nil, type)
        }
        await store.clearTokens()
    }

    /// Neither says where the film was, so nothing is promised about it.
    func testAnAnswerThatIsNotAListIsNotAnEmptyOne() async throws {
        let (api, store, auth) = try await api()
        for reply in [#"{"ok":true}"#, #"{"progress":[{"media_item_id":"film","completed":false}]}"#] {
            UndoStub.log.withLock { $0.listReply = reply }
            let state = await api.watchState(of: "film", .beforeMark, expectedAuth: auth)
            XCTAssertNil(state, reply)
        }
        await store.clearTokens()
    }

    /// Silo's lists are cut at 200 titles, so a title in neither isn't known
    /// to have had no place unless they were read before the mark.
    func testATitleInNeitherLongListIsOnlyTrustedBeforeTheMark() async throws {
        UndoStub.log.withLock { $0.othersListed = 200 }
        let (api, store, auth) = try await api()
        let beside = await api.watchState(of: "film", .besideMark, expectedAuth: auth)
        XCTAssertNil(beside)
        let before = await api.watchState(of: "film", .beforeMark, expectedAuth: auth)
        XCTAssertEqual(before, [SavedWatchState(itemID: "film")])
        await store.clearTokens()
    }

    /// Read as the menu opened, before a mark the server took at once.
    func testAReadFromWhenTheMenuOpenedIsUsedOnce() async throws {
        UndoStub.log.withLock { $0.film = .init(played: false, position: 60) }
        let (api, store, _) = try await api()
        let reads = WatchedUndoReads()
        reads.prepare("film", api: api, tokens: store)
        await wait { UndoStub.log.withLock { $0.listsAnswered } == 2 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(reads.take("other", scope: VividCacheScope.current))
        reads.prepare("film", api: api, tokens: store)
        await wait { UndoStub.log.withLock { $0.listsAnswered } == 4 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(reads.take("film", scope: VividCacheScope.current)?.first?.position, 60)
        XCTAssertNil(reads.take("film", scope: VividCacheScope.current))
        await store.clearTokens()
    }

    func testSiloIsAskedToShowTheCardAgain() async throws {
        let (api, store, auth) = try await api()
        try await api.undoDismissal(contentId: "e1", nextUp: false, expectedAuth: auth)
        try await api.undoDismissal(contentId: "e2", nextUp: true, expectedAuth: auth)
        XCTAssertEqual(UndoStub.requests, [
            "DELETE /api/v1/home/dismissals/continue_watching/e1", "DELETE /api/v1/home/dismissals/next_up/e2",
        ])
        await store.clearTokens()
    }

    /// A film marked while it had `position`, as Silo then lists it.
    private func marked(_ api: VividAPI, _ auth: CapturedOrdinaryRequestAuth, position: Double) async throws -> WatchedUndo {
        UndoStub.log.withLock { $0.film = position > 0 ? .init(played: false, position: position) : nil }
        let before = await api.watchState(of: "film", .beforeMark, expectedAuth: auth)
        UndoStub.log.withLock { $0.film = .init(played: true, position: 0, changed: 1) }
        let after = await api.watchState(of: "film", .afterChange, expectedAuth: auth)
        UndoStub.log.withLock { $0.requests = [] }
        return try XCTUnwrap(WatchedUndo(contentId: "film", auth: auth, before: XCTUnwrap(before), marked: XCTUnwrap(after)))
    }

    private var changes: [String] { UndoStub.requests.filter { !$0.hasPrefix("GET") } }

    /// Unwatched first, because that clears the place, then the place.
    func testUndoingAWatchedMarkPutsThePlaceBack() async throws {
        let (api, store, auth) = try await api()
        let now = try await api.undoWatched(marked(api, auth, position: 3_012.5), tries: .init())
        XCTAssertFalse(now.played)
        XCTAssertEqual(now.position, 3_012.5)
        XCTAssertEqual(changes, ["DELETE /api/v1/watched/film", "POST /api/v1/sync/progress"])
        XCTAssertEqual(UndoStub.log.withLock { $0.film?.position }, 3_012.5)
        let body = UndoStub.log.withLock { $0.progress }
        XCTAssertTrue(body.contains("\"force_overwrite\":true"), body)
        await store.clearTokens()
    }

    /// Silo lists nothing for a title nobody has started.
    func testAFilmNeverStartedIsOnlyUnwatched() async throws {
        let (api, store, auth) = try await api()
        _ = try await api.undoWatched(marked(api, auth, position: 0), tries: .init())
        XCTAssertEqual(changes, ["DELETE /api/v1/watched/film"])
        await store.clearTokens()
    }

    /// Finished or played further on another device while the pill was up.
    func testUndoLeavesAnythingNewer() async throws {
        let (api, store, auth) = try await api()
        // The last is marked unwatched there, which clears it.
        let changes: [UndoStub.Film?] = [
            .init(played: true, position: 0, changed: 40), .init(played: true, position: 5_000, changed: 1), nil,
        ]
        for newer in changes {
            let undo = try await marked(api, auth, position: 60)
            UndoStub.log.withLock { $0.film = newer }
            let now = try await api.undoWatched(undo, tries: .init())
            XCTAssertEqual(now.played, newer?.played ?? false)
            XCTAssertEqual(now.position, newer?.position ?? 0)
            XCTAssertEqual(self.changes, [])
            XCTAssertEqual(UndoStub.log.withLock { $0.film }, newer)
        }
        await store.clearTokens()
    }

    /// Played on another device between Undo's two requests.
    /// The cards heard "unwatched" from Undo itself, so they hear this too.
    func testAFilmFinishedElsewhereDuringUndoIsWatchedOnItsCards() async throws {
        let (api, store, auth) = try await api()
        let undo = try await marked(api, auth, position: 60)
        UndoStub.log.withLock { $0.finishedAfterUnwatched = true }
        let heard = Mutex([Bool]())
        let watch = NotificationCenter.default.addObserver(forName: .watchedMarkDidChange, object: nil, queue: nil) { note in
            guard let change = note.object as? WatchedMarkChange, change.contentId == "film" else { return }
            heard.withLock { $0.append(change.played) }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        let now = try await api.undoWatched(undo, tries: .init())
        XCTAssertTrue(now.played)
        XCTAssertEqual(changes, ["DELETE /api/v1/watched/film"])
        XCTAssertEqual(heard.withLock { $0.last }, true)
        await store.clearTokens()
    }

    /// No server should send these, and arithmetic on them would crash.
    func testAbsurdNumbersOfferNoUndo() {
        let auth = CapturedOrdinaryRequestAuth(
            account: RefreshAccountIdentity(serverId: "s", serverURL: "https://s.example.test", credentialGenerationID: UUID()),
            credentialOwner: .persistentServer(serverId: "s"), accessToken: nil, profileId: "me", profileToken: nil
        )
        func undo(_ before: SavedWatchState, _ count: Int?) -> WatchedUndo? {
            WatchedUndo(contentId: "film", auth: auth, before: [before], marked: [.init(itemID: "film", played: true, playCount: count)])
        }
        XCTAssertNotNil(undo(.init(itemID: "film", position: 60, playCount: 1), 2))
        XCTAssertNil(undo(.init(itemID: "film", position: 60, playCount: .max), .max))
        XCTAssertNil(undo(.init(itemID: "film", position: Double(Int64.max) / 10_000_000, playCount: 1), 2))
    }

    func testAPlaceMadeDuringUndoIsKept() async throws {
        let (api, store, auth) = try await api()
        let undo = try await marked(api, auth, position: 60)
        UndoStub.log.withLock { $0.playedOnAfterUnwatched = 2_100 }
        let now = try await api.undoWatched(undo, tries: .init())
        XCTAssertEqual(changes, ["DELETE /api/v1/watched/film"])
        XCTAssertEqual(UndoStub.log.withLock { $0.film?.position }, 2_100)
        XCTAssertEqual(now.position, 2_100, "What a downloaded copy is given")
        await store.clearTokens()
    }

    /// The server answers 200 even when it refuses the title. The place is
    /// still known, so the next press only has that left to do.
    func testARefusedPlaceIsAFailureThatCanBeTriedAgain() async throws {
        let (api, store, auth) = try await api()
        let undo = try await marked(api, auth, position: 60)
        let tries = WatchedUndoTries()
        UndoStub.log.withLock { $0.progressStatus = "error" }
        do {
            _ = try await api.undoWatched(undo, tries: tries)
            XCTFail("The place isn't back")
        } catch {
            XCTAssertEqual((error as? PartlyUndone)?.state.played, false, "What a downloaded copy is told meanwhile")
        }
        XCTAssertEqual(changes.filter { $0.hasPrefix("POST") }.count, 3)
        UndoStub.log.withLock {
            $0.progressStatus = "ok"
            $0.requests = []
        }
        _ = try await api.undoWatched(undo, tries: tries)
        XCTAssertEqual(changes, ["POST /api/v1/sync/progress"])
        XCTAssertEqual(UndoStub.log.withLock { $0.film?.position }, 60)
        await store.clearTokens()
    }

    /// The read failed before anything was sent, then the film was marked
    /// unwatched on another device.
    func testAFailedReadDoesNotMakeTheNextTryItsOwn() async throws {
        let (api, store, auth) = try await api()
        let undo = try await marked(api, auth, position: 60)
        let tries = WatchedUndoTries()
        UndoStub.log.withLock { $0.refusesLists = true }
        do {
            _ = try await api.undoWatched(undo, tries: tries)
            XCTFail("Nothing could be read")
        } catch {}
        UndoStub.log.withLock {
            $0.refusesLists = false
            $0.film = nil
        }
        let now = try await api.undoWatched(undo, tries: tries)
        XCTAssertEqual(now.position, 0)
        XCTAssertEqual(changes, [])
        await store.clearTokens()
    }

    /// The server refused outright, then the film was unwatched elsewhere.
    func testARefusedChangeDoesNotMakeTheNextTryItsOwn() async {
        let tries = WatchedUndoTries()
        for (status, isOwn) in [(403, false), (503, true)] {
            try? await tries.send("film") { throw HTTPError.http(statusCode: status, body: nil) }
            XCTAssertEqual(tries.hasWritten("film"), isOwn, "\(status)")
            XCTAssertFalse(tries.hasWritten("cut"), "Another version")
        }
    }

    /// The server unwatched it and only the answer was lost, so the second
    /// try is what tells the cards and the downloaded copy.
    func testALostAnswerIsStillHeardAbout() async throws {
        let (api, store, auth) = try await api()
        let undo = try await marked(api, auth, position: 60)
        let tries = WatchedUndoTries()
        UndoStub.log.withLock { $0.losesUnwatchAnswer = true }
        do {
            _ = try await api.undoWatched(undo, tries: tries)
            XCTFail("The answer was lost")
        } catch {}
        let heard = expectation(forNotification: .watchedMarkDidChange, object: nil) {
            ($0.object as? WatchedMarkChange)?.played == false
        }
        let now = try await api.undoWatched(undo, tries: tries)
        await fulfillment(of: [heard], timeout: 5)
        XCTAssertEqual(now.position, 60)
        await store.clearTokens()
    }

    func testAnUndoAfterAProfileSwitchSendsNothing() async throws {
        let (api, store, auth) = try await api()
        let undo = try await marked(api, auth, position: 60)
        await store.setProfileId("profile-b")
        do {
            _ = try await api.undoWatched(undo, tries: .init())
            XCTFail("Sent for another profile")
        } catch {}
        do {
            try await api.undoDismissal(contentId: "film", nextUp: false, expectedAuth: auth)
            XCTFail("Sent for another profile")
        } catch {}
        XCTAssertEqual(UndoStub.requests, [])
        await store.clearTokens()
    }

    /// Marked again while its Undo is still being sent: the mark is sent
    /// after it, so the old place can't come back over it.
    func testAMarkMadeDuringAnUndoIsSentAfterIt() async throws {
        let undo = try XCTUnwrap(WatchedUndo(contentId: "film", auth: .undoTest, before: [state("film", 60)],
                                             marked: [state(played: true)]))
        var order: [String] = []
        let (sending, hasBegun) = AsyncStream<Void>.makeStream()
        let (release, finish) = AsyncStream<Void>.makeStream()
        let offer = CardWatchedMark.offer(undo, card: .init(title: "Film", type: "movie", lists: nil), scope: VividCacheScope.current) { _, _ in
            hasBegun.finish()
            for await _ in release {}
            order.append("undo")
            return SavedWatchState(itemID: "film")
        }
        let undoing = Task { try await offer.undo() }
        for await _ in sending {}
        let marking = Task { try await CardWatchedMark.ordered(contentId: "film") { order.append("mark") } }
        await Task.yield()
        XCTAssertEqual(order, [])
        finish.finish()
        try await marking.value
        try await undoing.value
        XCTAssertEqual(order, ["undo", "mark"])
    }

    // MARK: Home

    private func item(_ id: String, type: String = "movie", series: String? = nil) throws -> SectionItem {
        var json: [String: Any] = ["contentId": id, "type": type, "title": id, "positionSeconds": 600, "progressUpdatedAt": "now"]
        json["seriesId"] = series
        json["seriesTitle"] = series
        return try JSONDecoder().decode(SectionItem.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testARemovalFromHomeOffersUndoWithTheShowsName() async throws {
        let episode = try item("e1", type: "episode", series: "Show")
        let model = HomeViewModel(
            dismissContinueWatching: { _, _, _ in }, fetchHomeSections: { throw CancellationError() }, captureAuth: { .undoTest }
        )
        let undo = CardUndo(center: .init(), stay: { .seconds(60) }, isChoosing: { false })
        model.undo = undo
        model.sections = [ResolvedSection(id: "r", sectionType: "continue_watching", title: "r", featured: nil, itemLimit: nil,
                                          totalCount: 1, isCustom: nil, customized: nil, items: [episode])]
        await model.dismissContinueWatchingItem(episode)
        XCTAssertEqual(undo.offer?.title, "Show")
    }

    func testAFailedRemovalOffersNoUndo() async throws {
        let film = try item("film")
        let model = HomeViewModel(
            dismissContinueWatching: { _, _, _ in throw Refused() }, fetchHomeSections: { throw CancellationError() },
            captureAuth: { .undoTest }
        )
        let undo = CardUndo(center: .init(), stay: { .seconds(60) }, isChoosing: { false })
        model.undo = undo
        await model.dismissContinueWatchingItem(film)
        XCTAssertFalse(undo.isShowing)
    }

    // MARK: Downloads

    func testADownloadedCopyGetsItsPlaceBack() {
        var file = DownloadStoreFile.empty
        file.localProgress["film"] = SavedProgress(position: 0, duration: 7_200, completed: true, updatedAt: .distantPast)
        file.applyUndo(contentId: "film", position: 60, played: false)
        XCTAssertEqual(file.localProgress["film"]?.position, 60)
        XCTAssertEqual(file.localProgress["film"]?.completed, false)
        file.applyUndo(contentId: "film", position: 10, played: false)
        XCTAssertEqual(file.localProgress["film"]?.position, 60, "Played offline since")
        file.applyUndo(contentId: "other", position: 10, played: false)
        XCTAssertNil(file.localProgress["other"])
    }
}

extension CapturedOrdinaryRequestAuth {
    fileprivate static let undoTest = Self(
        account: RefreshAccountIdentity(serverId: "server", serverURL: "https://a.example.test", credentialGenerationID: UUID()),
        credentialOwner: .persistentServer(serverId: "server"), accessToken: nil, profileId: "me", profileToken: nil
    )
}

/// A small Silo with one film's progress.
private final class UndoStub: URLProtocol {
    struct Film: Equatable {
        var played: Bool
        var position: Double
        /// Seconds after noon.
        var changed = 0
    }

    struct Log {
        /// Nil until it's started, when Silo lists nothing for it.
        var film: Film?
        var requests: [String] = []
        var progress = ""
        var progressStatus = "ok"
        var playedOnAfterUnwatched: Double?
        /// Finished on another device just after Undo's own change.
        var finishedAfterUnwatched = false
        var neverAnswersLists = false
        var refusesLists = false
        var listReply: String?
        var losesUnwatchAnswer = false
        /// Holds a mark until the two lists asked for beside it are answered.
        var marksAfterRead = false
        var listsAnswered = 0
        /// Titles that changed after the film.
        var othersListed = 0
    }

    static let log = Mutex(Log())
    static var requests: [String] { log.withLock { $0.requests } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url!.path
        let method = request.httpMethod ?? ""
        let sent = body()
        if path.hasSuffix("/progress"), method == "GET", Self.log.withLock({ $0.neverAnswersLists }) { return }
        if method == "POST", path.hasSuffix("/watched/film"), Self.log.withLock({ $0.marksAfterRead && $0.listsAnswered < 2 }) {
            // The mark was sent already; only its turn at the server waits.
            nonisolated(unsafe) let stub = self
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { stub.startLoading() }
            return
        }
        let answer = Self.log.withLock { log -> (Int, String) in
            log.requests.append("\(method) \(path)")
            if path.hasSuffix("/sync/progress") {
                log.progress = String(decoding: sent, as: UTF8.self)
                let items = (try? JSONSerialization.jsonObject(with: sent) as? [String: Any])?["items"] as? [[String: Any]]
                if log.progressStatus == "ok", let position = items?.first?["position"] as? Double {
                    log.film = .init(played: false, position: position, changed: 3)
                }
                return (200, #"{"results":[{"media_item_id":"film","status":"\#(log.progressStatus)"}]}"#)
            }
            if method == "GET", path.hasSuffix("/progress") {
                if log.refusesLists { return (503, "") }
                if let reply = log.listReply { return (200, reply) }
                log.listsAnswered += 1
                let film = log.film.map {
                    #"{"media_item_id":"film","position_seconds":\#($0.position),"duration_seconds":7200,"#
                        + #""completed":\#($0.played),"updated_at":"2026-12-30T12:00:\#(String(format: "%02d", $0.changed))Z"}"#
                }
                let isWhole = request.url!.query?.contains("in_progress") == true
                let others = (0..<(isWhole ? 0 : log.othersListed)).map { #"{"media_item_id":"o\#($0)","completed":true}"# }
                return (200, #"{"progress":[\#((others + [film].compactMap { $0 }).joined(separator: ","))]}"#)
            }
            if path.hasSuffix("/watched/film") {
                // Unwatched takes the title off Silo's list.
                log.film = method == "POST" ? .init(played: true, position: 0, changed: 1)
                    : log.finishedAfterUnwatched ? .init(played: true, position: 0, changed: 40)
                    : log.playedOnAfterUnwatched.map { .init(played: false, position: $0, changed: 2) }
                log.listsAnswered = 0
                if method == "DELETE", log.losesUnwatchAnswer {
                    log.losesUnwatchAnswer = false
                    return (503, "")
                }
            }
            return (method == "GET" ? 404 : 204, "")
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: answer.0, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func body() -> Data {
        guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
        var sent = Data()
        stream.open()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { sent.append(buffer, count: count) }
        stream.close()
        return sent
    }
}
