#if os(iOS)
import UserNotifications
import XCTest
@testable import Vivid

/// Request Alerts: what they say, who they may say it to, Play, and a
/// declined request. Every test has its own defaults and stand-ins, and
/// nothing reaches the notification centre, a server or a saved profile.
@MainActor
final class RequestAlertTests: XCTestCase {
    private nonisolated static let day: TimeInterval = 86_400

    // MARK: Fixtures

    @MainActor
    private final class World {
        let scope = EpisodeAirScope(serverID: "server", profileID: "profile")
        let suite = "RequestAlertTests." + UUID().uuidString
        lazy var defaults = UserDefaults(suiteName: suite)!
        /// Absent means no PIN; nil means it can't be told.
        var pins: [String: Bool?] = [:]
        /// The profiles on this device.
        var saved = ["profile"]
        var hits: [AvailabilityHit] = []
        var locked = false
        var playable = true
        var failing: Set<Bool> = []
        var episode: String?
        var item: ItemDetail?
        var duringPost: (() -> Void)?
        var posted: [UNNotificationRequest] = []
        var removed: [String] = []
        var hidden: [Set<String>] = []
        var showsTitle = false
        var pinReads = 0
        lazy var coordinator = makeCoordinator()

        init() { defaults.set(true, forKey: scope.requestsKey) }

        private func makeCoordinator() -> AvailabilityNotifications {
            var env = AvailabilityNotifications.Dependencies()
            env.defaults = defaults
            env.currentScope = { [unowned self] in self.scope }
            env.account = { _ in "owner" }
            env.locked = { [unowned self] in self.locked }
            env.source = { "silo" }
            env.pending = { false }
            env.authorised = { true }
            env.delivered = { [] }
            env.remove = { [unowned self] in self.removed += $0 }
            env.hasPIN = { [unowned self] scope in
                // As `ProfilePINCheck` answers for no profile.
                if scope.profileID.isEmpty { return nil }
                return self.pins.keys.contains(scope.profileID) ? self.pins[scope.profileID]! : false
            }
            env.anyNamesTitle = { [unowned self] in self.showsTitle }
            env.scopesWithoutPIN = { [unowned self] in
                self.pinReads += 1
                return self.saved.filter { !self.pins.keys.contains($0) || self.pins[$0]! == false }
                    .map { EpisodeAirScope(serverID: "server", profileID: $0) }
            }
            env.hideTitles = { [unowned self] in self.hidden.append($0) }
            env.capture = {
                CapturedOrdinaryRequestAuth(
                    account: RefreshAccountIdentity(serverId: "server", serverURL: "https://example.invalid",
                                                    credentialGenerationID: UUID()),
                    credentialOwner: .persistentServer(serverId: "server"),
                    accessToken: nil, profileId: "profile", profileToken: nil)
            }
            env.current = { _ in true }
            env.scan = { [unowned self] _, _, _ in (Data([1]), self.hits, false) }
            env.post = { [unowned self] request in
                if self.failing.contains(request.content.categoryIdentifier.isEmpty) { throw URLError(.timedOut) }
                self.posted.append(request)
                self.duringPost?()
            }
            env.playable = { [unowned self] _, _ in self.playable }
            env.requestItem = { [unowned self] _, _ in self.item }
            env.episodeToPlay = { [unowned self] _, _ in self.episode }
            return AvailabilityNotifications(env)
        }

        func check() async { await coordinator.refresh(scope: scope, force: true).value }
        func link(_ index: Int = 0) throws -> URL {
            try XCTUnwrap(NotificationDeepLinkCoordinator.deepLinkURL(from: posted[index].content.userInfo))
        }
        func clean() { defaults.removePersistentDomain(forName: suite) }
    }

    private func film(_ title: String?, id: Int = 1, by requester: String? = nil) -> AvailabilityHit {
        AvailabilityHit(contentID: "film-\(id)", seriesID: nil, season: nil, episode: nil, requestedTMDbID: id,
                        requestKey: "key-\(id)", title: title, requesterID: requester)
    }

    private func declined(_ title: String?, id: Int) -> AvailabilityHit {
        AvailabilityHit(contentID: "row-\(id)", seriesID: nil, season: nil, episode: nil, requestedTMDbID: id,
                        requestKey: "declined:key-\(id)", title: title, isDeclined: true)
    }

    private func detail(_ id: String, type: String, tmdb: Int) throws -> ItemDetail {
        try JSONDecoder().decode(ItemDetail.self, from: Data(
            #"{"contentId":"\#(id)","type":"\#(type)","title":"T","tmdbId":"\#(tmdb)"}"#.utf8))
    }

    // MARK: Text and privacy

    func testATitleIsNamedOnlyForAProfileKnownToHaveNoPIN() async throws {
        for (pin, title, body) in [(false, "Heat", "Your request is ready to watch."),
                                   (true, "", "A request is ready to watch."),
                                   (nil, "", "A request is ready to watch.")] as [(Bool?, String, String)] {
            let w = World()
            defer { w.clean() }
            w.pins = ["profile": pin]
            w.hits = [film("Heat")]
            await w.check()
            let content = try XCTUnwrap(w.posted.first?.content)
            XCTAssertEqual(content.title, title)
            XCTAssertEqual(content.body, body)
            XCTAssertFalse(content.categoryIdentifier.isEmpty, "Play is offered either way")
            XCTAssertFalse("\(content.userInfo)".contains("Heat"))
            let saved = try XCTUnwrap(w.defaults.data(forKey: w.scope.requestStateKey))
            XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("Heat"), "titles are never saved")
        }
    }

    func testARequestAnotherProfileMadeFollowsThatProfilesPIN() async throws {
        for (pin, named) in [(false, true), (true, false), (nil, false)] as [(Bool?, Bool)] {
            let w = World()
            defer { w.clean() }
            w.pins = ["child": pin]
            w.hits = [film("Heat", by: "child")]
            await w.check()
            XCTAssertEqual(w.posted.first?.content.title, named ? "Heat" : "")
        }

        // Silo leaves the profile out when it recorded none, so it can't be
        // told. Seerr never says, and its list is the profile's own.
        let page = try SiloRequestsCoding.decoder.decode(SiloMyRequestsPage.self, from: Data("""
        {"items":[{"id":"r","media_type":"movie","tmdb_id":1,"title":"Heat","status":"pending","outcome":"active",
                   "created_at":"2026-12-01T00:00:00Z","updated_at":"2026-12-01T00:00:00Z"}]}
        """.utf8))
        let unrecorded = try XCTUnwrap(page.myRequests.requests.first).request.requestedByProfileId
        for (requester, title) in [(unrecorded, ""), (nil, "Heat")] {
            let w = World()
            defer { w.clean() }
            w.hits = [film("Heat", by: requester)]
            await w.check()
            XCTAssertEqual(w.posted.first?.content.title, title)
        }
    }

    func testAPINSetWhileAnAlertIsPostedTakesItBackAndTheNextNamesNothing() async {
        let w = World()
        defer { w.clean() }
        w.hits = [film("Heat")]
        w.duringPost = { [unowned w] in w.pins = ["profile": true] }
        await w.check()
        XCTAssertEqual(w.removed, w.posted.map(\.identifier))
        await w.check()
        XCTAssertEqual(w.posted.map(\.content.title), ["Heat", ""])
        await w.check()
        XCTAssertEqual(w.posted.count, 2)
    }

    func testAnAlertKeepsItsTitleOnlyWhileEveryProfileInItHasNoPIN() async throws {
        let w = World()
        defer { w.clean() }
        let child = EpisodeAirScope(serverID: "server", profileID: "child")
        w.saved = ["profile", "child", "unknown"]
        w.pins = ["profile": true, "unknown": nil]
        await w.coordinator.profilePINsMayHaveChanged().value
        XCTAssertEqual(w.pinReads, 0, "no alert names anything, so no PIN is read")
        XCTAssertEqual(w.hidden, [])
        w.showsTitle = true
        await w.coordinator.profilePINsMayHaveChanged().value
        XCTAssertEqual(w.hidden, [[child.identifierComponent]])

        let mine = w.scope.identifierComponent
        let theirs = child.identifierComponent
        func request(_ hit: AvailabilityHit, names: Bool, id: String = "vivid.available.one") throws -> UNNotificationRequest {
            let content = UNMutableNotificationContent()
            try XCTUnwrap(RequestAlert.plan([hit]).first).write(to: content, scope: w.scope, namesTitles: names)
            return UNNotificationRequest(identifier: id, content: content, trigger: nil)
        }
        let named = try request(film("Heat", by: "child"), names: true)
        XCTAssertTrue(RequestAlert.named([named], unlessAllIn: [mine, theirs, "other"]).isEmpty)
        // Either one gets a PIN, or is removed from this device.
        for open in [[mine], [theirs], []] as [Set<String>] {
            XCTAssertEqual(RequestAlert.named([named], unlessAllIn: open).count, 1)
        }
        let plain = try request(film("Heat"), names: false)
        XCTAssertTrue(RequestAlert.named([plain], unlessAllIn: []).isEmpty)
        let download = try request(film("Heat"), names: true, id: "download-completed-1")
        XCTAssertTrue(RequestAlert.named([download], unlessAllIn: []).isEmpty)

        let result = try XCTUnwrap(RequestAlert.hidingTitles(in: named))
        XCTAssertEqual(result.identifier, named.identifier)
        XCTAssertEqual(result.content.title, "")
        XCTAssertEqual(result.content.body, "A request is ready to watch.")
        XCTAssertEqual(result.content.categoryIdentifier, named.content.categoryIdentifier)
    }

    // MARK: Several at once

    func testSeveralRequestsMakeOneAlertForEachOutcome() async throws {
        let w = World()
        defer { w.clean() }
        w.hits = (1...4).map { film("Film \($0)", id: $0) } + (5...24).map { declined("Film \($0)", id: $0) }
        await w.check()
        XCTAssertEqual(w.posted.map(\.content.body), ["4 requests are ready to watch.", "20 requests were declined."])
        XCTAssertEqual(w.posted.first?.content.title,
                       (1...4).map { "Film \($0)" }.formatted(.list(type: .and)))
        for index in 0...1 {
            XCTAssertEqual(w.posted[index].content.categoryIdentifier, "", "there is no one title to play")
            let target = await w.coordinator.resolve(try w.link(index))
            XCTAssertEqual(target, .myRequests)
        }
        await w.check()
        XCTAssertEqual(w.posted.count, 2)
    }

    func testAFailedAlertIsTriedAgainWithoutRepeatingTheOther() async {
        let w = World()
        defer { w.clean() }
        w.hits = [film("Heat"), declined("Ronin", id: 2)]
        w.failing = [true]
        await w.check()
        XCTAssertEqual(w.posted.map(\.content.title), ["Heat"])
        w.failing = []
        await w.check()
        XCTAssertEqual(w.posted.map(\.content.title), ["Heat", "Ronin"])
        XCTAssertEqual(w.posted.last?.content.body, "Your request was declined.")
        XCTAssertEqual(w.posted.last?.content.categoryIdentifier, "")
    }

    // MARK: Play

    func testPlayPassesTheChecksATapDoes() async throws {
        let w = World()
        defer { w.clean() }
        w.hits = [film("Heat", id: 949)]
        await w.check()
        let tap = try w.link()
        let play = RequestAlert.playLink(tap)
        w.item = try detail("film-949", type: "movie", tmdb: 949)
        var target = await w.coordinator.resolve(tap)
        XCTAssertEqual(target, .item("film-949"))
        target = await w.coordinator.resolve(play)
        XCTAssertEqual(target, .play("film-949"))

        w.locked = true
        target = await w.coordinator.resolve(play)
        XCTAssertNil(target)
        w.locked = false
        w.playable = false
        target = await w.coordinator.resolve(play)
        XCTAssertNil(target)
        w.playable = true
        w.item = try detail("film-949", type: "movie", tmdb: 1)
        target = await w.coordinator.resolve(play)
        XCTAssertNil(target)
        w.defaults.removeObject(forKey: w.scope.requestsKey)
        target = await w.coordinator.resolve(play)
        XCTAssertNil(target)
    }

    func testPlayOnASeriesStartsThePagesEpisodeOrOpensThePage() async throws {
        let w = World()
        defer { w.clean() }
        w.hits = [AvailabilityHit(contentID: "s4e1", seriesID: "show", season: 4, episode: 1, requestedTMDbID: 7,
                                  requestKey: "show", title: "Show")]
        w.item = try detail("show", type: "series", tmdb: 7)
        await w.check()
        let play = RequestAlert.playLink(try w.link())
        w.episode = "s1e2"
        var target = await w.coordinator.resolve(play)
        XCTAssertEqual(target, .play("s1e2"))
        w.episode = nil
        target = await w.coordinator.resolve(play)
        XCTAssertEqual(target, .item("show"))
    }

    func testTheSeriesEpisodeFollowsThePagesOwnRules() async throws {
        func season(_ number: Int, watched: Int) throws -> Season {
            try JSONDecoder().decode(Season.self, from: Data("""
            {"contentId":"s\(number)","seasonNumber":\(number),"episodeCount":2,
             "userData":{"played":\(watched == 2),"watchedCount":\(watched),"inProgressCount":0}}
            """.utf8))
        }
        func episode(_ number: Int, played: Bool) throws -> EpisodeListItem {
            try JSONDecoder().decode(EpisodeListItem.self, from: Data("""
            {"contentId":"e\(number)","seasonNumber":2,"episodeNumber":\(number),"title":"T","airDate":"2020-01-01",
             "userData":{"played":\(played),"positionSeconds":0,"durationSeconds":100}}
            """.utf8))
        }
        let seasons = try [season(3, watched: 0), season(2, watched: 1), season(1, watched: 2)]
        let page = try [episode(2, played: false), episode(1, played: true)]
        var asked: [Int] = []
        var library = SeriesPlayEpisode.Library(
            seasons: { _ in seasons }, episodes: { _, number in asked.append(number); return page },
            playable: { $0.season == 2 && $0.episode == 2 && $0.seriesID == "show" })
        var found = await SeriesPlayEpisode.find(series: "show", library: library)
        XCTAssertEqual(found, "e2")
        XCTAssertEqual(asked, [2])
        library.playable = { _ in false }
        found = await SeriesPlayEpisode.find(series: "show", library: library)
        XCTAssertNil(found)
        library.playable = { _ in true }
        library.episodes = { _, _ in throw URLError(.timedOut) }
        found = await SeriesPlayEpisode.find(series: "show", library: library)
        XCTAssertNil(found)
        library.seasons = { _ in [] }
        found = await SeriesPlayEpisode.find(series: "show", library: library)
        XCTAssertNil(found)
    }

    func testThePlayButtonsLinkWaitsForUnlockThenStartsThePlayer() async throws {
        let model = AppRootModel()
        model.router.authState = .authenticated
        model.selectingAccount = { false }
        model.selectedAccount = { "owner" }
        model.returnLocked = { true }
        model.downloadedCopies.isServerReachable = { true }
        model.downloadedCopies.activeScope = { nil }
        var asked: [URL] = []
        model.resolveAvailability = { asked.append($0); return .play("film") }
        let play = RequestAlert.playLink(try XCTUnwrap(URL(string: "vivid://availability/" + UUID().uuidString)))
        model.handleDeepLink(play)
        XCTAssertNil(model.availabilityTap)
        XCTAssertEqual(model.pendingDeepLink, play)
        XCTAssertNotNil(model.pendingLinkStart, "the press is stamped when it arrives")
        model.returnLocked = { false }
        model.openPendingDeepLink()
        await model.availabilityTap?.value
        XCTAssertEqual(asked, [play])
        XCTAssertEqual(model.router.presentedPlayer?.contentId, "film")
        XCTAssertNotNil(model.router.presentedPlayer?.viewerStart)
        XCTAssertNil(model.router.presentedItemDetail)
    }

    func testAnAlertForSeveralTitlesOpensMyRequestsOverAnOpenTitle() async throws {
        let model = AppRootModel()
        model.router.authState = .authenticated
        model.selectingAccount = { false }
        model.selectedAccount = { "owner" }
        model.returnLocked = { false }
        model.router.presentItemDetail(contentId: "open")
        model.resolveAvailability = { _ in .myRequests }
        model.handleDeepLink(try XCTUnwrap(URL(string: "vivid://availability/" + UUID().uuidString)))
        await model.availabilityTap?.value
        XCTAssertNil(model.router.presentedItemDetail)
        XCTAssertTrue(model.router.requestsMyRequests)
    }

    // MARK: Declined

    private func row(_ id: String, _ outcome: RequestOutcome, created: Date, own: Bool = true, is4K: Bool = false) -> MyMediaRequest {
        MyMediaRequest(request: MediaRequest(
            id: id, mediaType: .movie, tmdbId: 949, title: "Film \(id)", year: nil, overview: nil, posterPath: nil,
            backdropPath: nil, status: .pending, outcome: outcome, targets: nil, libraryContentId: nil, lastError: nil,
            createdAt: created, updatedAt: created, completedAt: nil, requestedByProfileId: "child"
        ), canCancel: false, isOwn: own, requires4K: is4K)
    }

    /// One check of a single page, where nothing is ever playable.
    private func scan(_ rows: [MyMediaRequest], _ previous: Data?) async throws -> (data: Data, declined: [String]) {
        let result = await RequestAlertScanner.scan(previous: previous, source: "one", page: { _ in
            MyMediaRequestsPage(requests: rows, nextCursor: nil)
        }, lookup: { _, _ in .observed(nil) })
        let (data, hits, _) = try XCTUnwrap(result)
        XCTAssertTrue(hits.allSatisfy { $0.isDeclined && $0.requesterID == "child" })
        return (data, hits.compactMap(\.title))
    }

    func testOnlyRequestsDeclinedAfterTheFirstCheckAlertAndOnlyOnce() async throws {
        let old = Date(timeIntervalSinceNow: -Self.day)
        var result = try await scan([row("open", .active, created: old), row("past", .declined, created: old)], nil)
        XCTAssertEqual(result.declined, [])
        // Made and declined between two checks.
        let made = Date()
        try await Task.sleep(for: .milliseconds(5))
        let rows = [row("quick", .declined, created: made), row("open", .declined, created: old),
                    row("past", .declined, created: old), row("theirs", .declined, created: made, own: false),
                    row("undated", .declined, created: Date(timeIntervalSinceNow: 60)),
                    row("withdrawn", .cancelled, created: made), row("4k", .declined, created: made, is4K: true)]
        result = try await scan(rows, result.data)
        XCTAssertEqual(result.declined, ["Film quick", "Film open", "Film 4k"])
        let again = try await scan(rows, result.data)
        XCTAssertEqual(again.declined, [])
        // Approved after all, then declined again.
        let approved = try await scan([row("open", .active, created: old)], again.data)
        let last = try await scan([row("open", .declined, created: old)], approved.data)
        XCTAssertEqual(last.declined, [])
    }

    func testTheFirstRequestEverIsToldWhenItIsDeclinedBetweenTwoChecks() async throws {
        let empty = try await scan([], nil)
        XCTAssertEqual(empty.declined, [])
        try await Task.sleep(for: .milliseconds(5))
        let made = Date()
        try await Task.sleep(for: .milliseconds(5))
        let rows = [row("first", .declined, created: made)]
        let next = try await scan(rows, empty.data)
        XCTAssertEqual(next.declined, ["Film first"])
        let again = try await scan(rows, next.data)
        XCTAssertEqual(again.declined, [])
    }

    func testARequestDeclinedBeforeTheUpdateStaysSilentHoweverLongItWasWatched() async throws {
        let old = Date(timeIntervalSinceNow: -Self.day)
        let key = EpisodeAirNotifications.shortHash("movie:949:one")
        // As the last version saved it: tracked as not ready yet, and nothing
        // about declines.
        let saved = Data("""
        {"source":"one","offset":0,"waiting":["\(key)"],"finished":[],"seen":{"\(key)":\(Date().timeIntervalSinceReferenceDate)},"progress":{}}
        """.utf8)
        let first = try await scan([row("one", .declined, created: old)], saved)
        XCTAssertEqual(first.declined, [])
        let kept = try JSONDecoder().decode(RequestAlertSnapshot.self, from: first.data)
        XCTAssertEqual(kept.waiting, [key], "the update keeps what was being tracked")
    }

    func testForgettingAnOldDeclineDoesNotAnnounceItAgain() {
        let now = Date()
        var state = RequestAlertSnapshot(source: "one")
        XCTAssertFalse(state.observe("a", isDeclined: false, createdAt: now, checkStarted: now))
        state.seen["a"] = now
        XCTAssertTrue(state.observe("a", isDeclined: true, createdAt: now, checkStarted: now + 10))
        let later = now + 100 * Self.day
        state.prune(now: later)
        XCTAssertEqual(state.declined, [])
        XCTAssertFalse(state.observe("a", isDeclined: true, createdAt: now + 5, checkStarted: later + 1))
        XCTAssertTrue(state.observe("new", isDeclined: true, createdAt: later - Self.day, checkStarted: later + 1),
                      "one made and declined lately is still told")
    }

    func testForgettingADeclineNeverMovesTheStartOfWatchingBack() {
        let start = Date()
        var state = RequestAlertSnapshot(source: "one")
        state.declinesSince = start
        state.declined = ["gone"]
        state.prune(now: start + Self.day)
        XCTAssertEqual(state.declinesSince, start)
    }

    func testARequestMadeWhileTheListIsReadIsDecidedByTheNextCheck() {
        let first = Date()
        var state = RequestAlertSnapshot(source: "one")
        XCTAssertFalse(state.observe("past", isDeclined: true, createdAt: first + 1, checkStarted: first))
        let second = first + 100
        XCTAssertFalse(state.observe("quick", isDeclined: true, createdAt: second + 1, checkStarted: second))
        let third = second + 100
        XCTAssertTrue(state.observe("quick", isDeclined: true, createdAt: second + 1, checkStarted: third))
        XCTAssertFalse(state.observe("quick", isDeclined: true, createdAt: second + 1, checkStarted: third + 100))
        XCTAssertFalse(state.observe("past", isDeclined: true, createdAt: first + 1, checkStarted: third),
                       "declined by the first check, so never told")
        // With no date of its own it always carries the time it was read.
        for check in [third, third + 100] {
            XCTAssertFalse(state.observe("undated", isDeclined: true, createdAt: check + 1, checkStarted: check))
        }
    }
}
#endif
