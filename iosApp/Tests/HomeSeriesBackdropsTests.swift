import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Home's series backgrounds for Continue Watching and Next Up episodes:
/// which card shows what, the lookups a Silo row makes, how long a saved
/// link is trusted, and that each server and profile keeps its own.
///
/// The server, profile, provider and lookup are stand-ins, and the saved
/// file lives in a temporary folder of the test's own, so nothing here reads
/// the signed-in session or writes to the app's caches.
@MainActor
final class HomeSeriesBackdropsTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("HomeSeriesBackdropsTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    // MARK: Which rows and cards

    #if os(tvOS)
    func testSpotlightOmitsAnEpisodeRuntimeOutsideTheMinuteRange() throws {
        let episode = try Self.item(#"{"contentId":"e","type":"episode","title":"Pilot","durationSeconds":1e24}"#)
        XCTAssertEqual(episode.durationSeconds, 1e24)
        XCTAssertEqual(TVMarqueeContent(item: episode, backdropUrl: nil, rowTitle: "").metaParts, ["Pilot"])
        let ordinary = try Self.item(#"{"contentId":"e","type":"episode","title":"Pilot","durationSeconds":90}"#)
        XCTAssertEqual(TVMarqueeContent(item: ordinary, backdropUrl: nil, rowTitle: "").metaParts.count, 2)
    }
    #endif

    func testOnlyHomesProgressRowsUseSeriesBackgrounds() {
        for type in ["continue_watching", "in_progress", "next_up", "NEXT_UP"] {
            XCTAssertTrue(HomeSeriesBackdrops.applies(toSectionType: type), type)
        }
        for type in ["recently_added", "favorites", "watchlist", ""] {
            XCTAssertFalse(HomeSeriesBackdrops.applies(toSectionType: type), type)
        }
    }

    func testASiloEpisodeShowsItsSeriesBackgroundOnceItHasBeenLookedUp() async throws {
        let lookups = BackdropTestLookups()
        let seriesURL = Self.signedURL("series-one", expiresIn: 6 * 3_600)
        await lookups.set("series-one", backdrop: seriesURL, thumbhash: "series-hash")
        let store = makeStore(lookups: lookups)
        let episode = try Self.episode("episode-1", series: "series-one")
        let sameSeries = try Self.episode("episode-2", series: "series-one")
        var carriesItsOwn = try Self.episode("episode-3", series: "series-two")
        carriesItsOwn.seriesBackdropUrl = "https://img.invalid/carried.jpg"
        let movie = try Self.item(#"{"contentId":"movie","type":"movie","title":"Film","seriesId":"series-three","backdropUrl":"https://img.invalid/movie.jpg"}"#)
        let noSeries = try Self.item(#"{"contentId":"orphan","type":"episode","title":"Orphan","posterUrl":"https://img.invalid/orphan-poster.jpg","posterThumbhash":"orphan-hash"}"#)

        XCTAssertEqual(store.art(for: episode).url, "https://img.invalid/episode-1-still.jpg", "the still until the series is known")
        XCTAssertNil(store.seriesArt(for: episode), "an episode still is never offered as the series background")

        store.prepare([episode, sameSeries, carriesItsOwn, movie, noSeries])
        await waitUntil { store.revision == 1 }

        let requested = await lookups.requested
        XCTAssertEqual(requested, ["series-one"], "one lookup per series, and none for a movie or a card that carries its own")
        XCTAssertEqual(store.art(for: episode).url, seriesURL)
        XCTAssertEqual(store.art(for: episode).thumbhash, "series-hash")
        XCTAssertEqual(store.art(for: sameSeries).url, seriesURL)
        XCTAssertEqual(store.seriesArt(for: episode)?.url, seriesURL)
        XCTAssertEqual(store.art(for: carriesItsOwn).url, "https://img.invalid/carried.jpg")
        XCTAssertEqual(store.art(for: movie).url, "https://img.invalid/movie.jpg", "a movie keeps its own background")
        XCTAssertEqual(store.art(for: noSeries).url, "https://img.invalid/orphan-poster.jpg", "the poster when there is no background")
        XCTAssertEqual(store.art(for: noSeries).thumbhash, "orphan-hash")
    }

    // MARK: Lookups

    func testASeriesIsNotAskedForAgainWhileItsLookupIsOutOrStraightAfterItAnswers() async throws {
        let lookups = BackdropTestLookups()
        await lookups.hold()
        let store = makeStore(lookups: lookups)
        let episode = try Self.episode("episode-1", series: "series-one")

        store.prepare([episode])
        await lookups.waitForRequests(1)
        store.prepare([episode])
        try await Task.sleep(for: .milliseconds(50))
        var requested = await lookups.requested
        XCTAssertEqual(requested, ["series-one"], "the lookup that is out is enough")

        // With 80 minutes left the link is still shown but already inside
        // the 90 minutes in which it's renewed, so only the wait after a
        // lookup holds the next one back.
        let nearRenewal = Self.signedURL("series-one", expiresIn: 80 * 60)
        await lookups.set("series-one", backdrop: nearRenewal)
        await lookups.release()
        await waitUntil { store.revision == 1 }
        XCTAssertEqual(store.art(for: episode).url, nearRenewal)
        store.prepare([episode])
        try await Task.sleep(for: .milliseconds(50))
        requested = await lookups.requested
        XCTAssertEqual(requested, ["series-one"], "a series just looked up isn't asked for again at once")
    }

    func testAFailedLookupOrASeriesWithoutABackgroundKeepsTheStillAndWaitsBeforeAskingAgain() async throws {
        let lookups = BackdropTestLookups()
        await lookups.set("no-backdrop", backdrop: nil)
        let store = makeStore(lookups: lookups)
        let failed = try Self.episode("episode-1", series: "unreachable")
        let bare = try Self.episode("episode-2", series: "no-backdrop")

        store.prepare([failed, bare])
        await waitUntil { store.revision == 1 }
        XCTAssertEqual(store.art(for: failed).url, "https://img.invalid/episode-1-still.jpg")
        XCTAssertEqual(store.art(for: bare).url, "https://img.invalid/episode-2-still.jpg")

        store.prepare([failed, bare])
        try await Task.sleep(for: .milliseconds(50))
        let requested = await lookups.requested
        XCTAssertEqual(requested.sorted(), ["no-backdrop", "unreachable"], "neither is asked for again straight away")
    }

    func testEveryWantedSeriesIsLookedUpEvenWhenThereAreMoreThanOneBatch() async throws {
        let lookups = BackdropTestLookups()
        let series = (1...9).map { "series-\($0)" }
        for id in series {
            await lookups.set(id, backdrop: Self.signedURL(id, expiresIn: 6 * 3_600))
        }
        let store = makeStore(lookups: lookups)
        let episodes = try series.map { try Self.episode("episode-of-\($0)", series: $0) }

        store.prepare(episodes)
        await waitUntil { store.revision == 1 }

        let requested = await lookups.requested
        XCTAssertEqual(requested.sorted(), series.sorted())
        for (episode, id) in zip(episodes, series) {
            XCTAssertEqual(store.art(for: episode).url, Self.signedURL(id, expiresIn: 6 * 3_600), id)
        }
    }

    // MARK: Expiry

    func testALinkAboutToExpireIsNotShown() async throws {
        let lookups = BackdropTestLookups()
        let expiring = Self.signedURL("expiring", expiresIn: 30 * 60)
        let lasting = Self.signedURL("lasting", expiresIn: 2 * 3_600)
        let unsigned = "https://img.invalid/unsigned-backdrop.jpg"
        await lookups.set("expiring", backdrop: expiring)
        await lookups.set("lasting", backdrop: lasting)
        await lookups.set("unsigned", backdrop: unsigned)
        let store = makeStore(lookups: lookups)
        let short = try Self.episode("episode-1", series: "expiring")
        let long = try Self.episode("episode-2", series: "lasting")
        let plain = try Self.episode("episode-3", series: "unsigned")

        store.prepare([short, long, plain])
        await waitUntil { store.revision == 1 }

        XCTAssertEqual(store.art(for: short).url, "https://img.invalid/episode-1-still.jpg",
                       "a link with under an hour left would stop working while the card shows it")
        XCTAssertNil(store.seriesArt(for: short))
        XCTAssertEqual(store.art(for: long).url, lasting)
        XCTAssertEqual(store.art(for: plain).url, unsigned, "a link without an expiry is trusted")
    }

    // MARK: Each server and profile keeps its own

    func testSavedBackgroundsAreKeptApartForEachServerAndProfile() async throws {
        let lookups = BackdropTestLookups()
        let scope = BackdropTestScope(server: "server-a", profile: "profile-a")
        let store = makeStore(lookups: lookups, scope: scope)
        let episode = try Self.episode("episode-1", series: "series-one")
        let firstURL = Self.signedURL("for-profile-a", expiresIn: 6 * 3_600)
        let secondURL = Self.signedURL("for-profile-b", expiresIn: 6 * 3_600)
        let thirdURL = Self.signedURL("for-server-b", expiresIn: 6 * 3_600)

        await lookups.set("series-one", backdrop: firstURL)
        store.prepare([episode])
        await waitUntil { store.revision == 1 }
        XCTAssertEqual(store.art(for: episode).url, firstURL)

        scope.value = ("server-a", "profile-b")
        XCTAssertEqual(store.art(for: episode).url, "https://img.invalid/episode-1-still.jpg",
                       "another profile never sees the first profile's saved link")
        await lookups.set("series-one", backdrop: secondURL)
        store.prepare([episode])
        await waitUntil { store.revision == 2 }
        XCTAssertEqual(store.art(for: episode).url, secondURL, "it looks the series up for itself")

        scope.value = ("server-b", "profile-a")
        XCTAssertNil(store.seriesArt(for: episode), "nor does the same profile ID on another server")
        await lookups.set("series-one", backdrop: thirdURL)
        store.prepare([episode])
        await waitUntil { store.revision == 3 }

        // Each scope reads back its own answer from disk, in a new store
        // too, without asking again.
        scope.value = ("server-a", "profile-a")
        XCTAssertEqual(store.art(for: episode).url, firstURL)
        let relaunched = makeStore(lookups: lookups, scope: scope)
        XCTAssertEqual(relaunched.art(for: episode).url, firstURL)
        scope.value = ("server-a", "profile-b")
        XCTAssertEqual(relaunched.art(for: episode).url, secondURL)
        scope.value = ("server-b", "profile-a")
        XCTAssertEqual(relaunched.art(for: episode).url, thirdURL)
        let requested = await lookups.requested
        XCTAssertEqual(requested.count, 3)
    }

    func testALookupThatAnswersAfterAProfileSwitchIsDropped() async throws {
        let lookups = BackdropTestLookups()
        await lookups.hold()
        await lookups.set("series-one", backdrop: Self.signedURL("for-profile-a", expiresIn: 6 * 3_600))
        let scope = BackdropTestScope(server: "server-a", profile: "profile-a")
        let store = makeStore(lookups: lookups, scope: scope)
        let episode = try Self.episode("episode-1", series: "series-one")

        store.prepare([episode])
        await lookups.waitForRequests(1)
        scope.value = ("server-a", "profile-b")
        // The new profile's Home draws its cards, which loads its scope.
        XCTAssertNil(store.seriesArt(for: episode))
        await lookups.release()
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(store.revision, 0, "nothing landed")
        XCTAssertNil(store.seriesArt(for: episode), "the first profile's answer isn't shown to the second")
        scope.value = ("server-a", "profile-a")
        XCTAssertNil(makeStore(lookups: lookups, scope: scope).seriesArt(for: episode),
                     "and it wasn't saved under either profile")
    }

    func testRemovingAnAccountsCacheRemovesOnlyThatProfilesFile() async throws {
        let lookups = BackdropTestLookups()
        let scope = BackdropTestScope(server: "server-a", profile: "profile-a")
        let store = makeStore(lookups: lookups, scope: scope)
        let episode = try Self.episode("episode-1", series: "series-one")
        let keptURL = Self.signedURL("kept", expiresIn: 6 * 3_600)
        await lookups.set("series-one", backdrop: Self.signedURL("removed", expiresIn: 6 * 3_600))
        store.prepare([episode])
        await waitUntil { store.revision == 1 }
        scope.value = ("server-a", "profile-b")
        await lookups.set("series-one", backdrop: keptURL)
        store.prepare([episode])
        await waitUntil { store.revision == 2 }

        HomeSeriesBackdrops.removeCache(server: "server-a", profile: "profile-a", cachesFolder: folder)

        scope.value = ("server-a", "profile-a")
        XCTAssertNil(makeStore(lookups: lookups, scope: scope).seriesArt(for: episode))
        scope.value = ("server-a", "profile-b")
        XCTAssertEqual(makeStore(lookups: lookups, scope: scope).seriesArt(for: episode)?.url, keptURL)
    }

    func testASavedFileOfAnotherVersionOrThatCantBeReadIsIgnored() async throws {
        let lookups = BackdropTestLookups()
        await lookups.set("series-one", backdrop: Self.signedURL("series-one", expiresIn: 6 * 3_600))
        let scope = BackdropTestScope(server: "server-a", profile: "profile-a")
        let store = makeStore(lookups: lookups, scope: scope)
        let episode = try Self.episode("episode-1", series: "series-one")
        store.prepare([episode])
        await waitUntil { store.revision == 1 }

        let saved = try XCTUnwrap(try FileManager.default.contentsOfDirectory(
            at: folder.appendingPathComponent("HomeSeriesBackdrops"), includingPropertiesForKeys: nil).first)
        let text = try String(contentsOf: saved, encoding: .utf8)
        XCTAssertTrue(text.contains(#""version":1"#), text)
        XCTAssertNotNil(makeStore(lookups: lookups, scope: scope).seriesArt(for: episode), "the file as saved is read back")

        try text.replacingOccurrences(of: #""version":1"#, with: #""version":2"#)
            .write(to: saved, atomically: true, encoding: .utf8)
        XCTAssertNil(makeStore(lookups: lookups, scope: scope).seriesArt(for: episode), "a later format isn't guessed at")

        try Data("not json".utf8).write(to: saved)
        XCTAssertNil(makeStore(lookups: lookups, scope: scope).seriesArt(for: episode))
    }

    // MARK: Signed out and other providers

    func testNothingIsLookedUpWithoutAServerAndProfile() async throws {
        let lookups = BackdropTestLookups()
        await lookups.set("series-one", backdrop: Self.signedURL("series-one", expiresIn: 6 * 3_600))
        let scope = BackdropTestScope(server: "server-a", profile: "profile-a")
        scope.value = nil
        let store = makeStore(lookups: lookups, scope: scope)
        let episode = try Self.episode("episode-1", series: "series-one")

        store.prepare([episode])
        try await Task.sleep(for: .milliseconds(50))

        let requested = await lookups.requested
        XCTAssertEqual(requested, [])
        XCTAssertEqual(store.art(for: episode).url, "https://img.invalid/episode-1-still.jpg")
        XCTAssertEqual(store.revision, 0)
    }

    func testEmbyAndJellyfinNeverLookUpAndUseWhatTheirRowsSend() async throws {
        let lookups = BackdropTestLookups()
        await lookups.set("series-one", backdrop: Self.signedURL("series-one", expiresIn: 6 * 3_600))
        let episode = try Self.episode("episode-1", series: "series-one")
        var jellyfinEpisode = episode
        jellyfinEpisode.seriesBackdropUrl = "https://img.invalid/jellyfin-series.jpg"
        jellyfinEpisode.seriesBackdropThumbhash = "jellyfin-hash"

        let emby = makeStore(lookups: lookups, provider: .emby)
        emby.prepare([episode])
        XCTAssertEqual(emby.seriesArt(for: episode)?.url, "https://img.invalid/episode-1-still.jpg",
                       "Emby's episode backdrop is the series background")

        let jellyfin = makeStore(lookups: lookups, provider: .jellyfin)
        jellyfin.prepare([episode, jellyfinEpisode])
        XCTAssertEqual(jellyfin.seriesArt(for: jellyfinEpisode)?.url, "https://img.invalid/jellyfin-series.jpg")
        XCTAssertEqual(jellyfin.art(for: jellyfinEpisode).thumbhash, "jellyfin-hash")
        XCTAssertNil(jellyfin.seriesArt(for: episode), "Jellyfin's episode still is never the series background")
        XCTAssertEqual(jellyfin.art(for: episode).url, "https://img.invalid/episode-1-still.jpg")

        try await Task.sleep(for: .milliseconds(50))
        let requested = await lookups.requested
        XCTAssertEqual(requested, [])
    }

    // MARK: Keeping a row prepared

    func testKeepingARowPreparedEndsWithItsTaskAndAtOnceWhenNothingWillBeDue() async throws {
        let lookups = BackdropTestLookups()
        await lookups.set("series-one", backdrop: Self.signedURL("series-one", expiresIn: 6 * 3_600))
        let episode = try Self.episode("episode-1", series: "series-one")

        // Emby rows have nothing to renew.
        let emby = makeStore(lookups: lookups, provider: .emby)
        let nothingDue = expectation(description: "returns at once")
        Task {
            await emby.keepPrepared([episode])
            nothingDue.fulfill()
        }
        await fulfillment(of: [nothingDue], timeout: 2)

        let silo = makeStore(lookups: lookups)
        let ended = expectation(description: "ends when the row's task does")
        let row = Task {
            await silo.keepPrepared([episode])
            ended.fulfill()
        }
        await waitUntil { silo.revision == 1 }
        XCTAssertEqual(silo.art(for: episode).url, Self.signedURL("series-one", expiresIn: 6 * 3_600))
        row.cancel()
        await fulfillment(of: [ended], timeout: 2)
    }

    // MARK: Helpers

    private func makeStore(
        lookups: BackdropTestLookups,
        scope: BackdropTestScope? = nil,
        provider: MediaServerProvider = .silo
    ) -> HomeSeriesBackdrops {
        let scope = scope ?? BackdropTestScope(server: "server-a", profile: "profile-a")
        let folder = folder
        return HomeSeriesBackdrops(source: HomeSeriesBackdrops.Source(
            scope: { scope.value },
            provider: { provider },
            seriesDetail: { await lookups.detail($0) },
            cachesFolder: { folder }
        ))
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting", file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// A signed link as Silo sends it, expiring `seconds` from the start of
    /// this test run, so the same name and life give the same link.
    private static func signedURL(_ name: String, expiresIn seconds: Int) -> String {
        "https://img.invalid/\(name).jpg?sig=signature&exp=\(runStart + seconds)"
    }

    private static let runStart = Int(Date().timeIntervalSince1970)

    private static func episode(_ id: String, series: String) throws -> SectionItem {
        try item(#"""
        {"contentId":"\#(id)","type":"episode","title":"Episode","seriesId":"\#(series)",
         "backdropUrl":"https://img.invalid/\#(id)-still.jpg","backdropThumbhash":"still-hash"}
        """#)
    }

    private static func item(_ json: String) throws -> SectionItem {
        try JSONDecoder().decode(SectionItem.self, from: Data(json.utf8))
    }
}

/// The server and profile in use, changed by the test.
@MainActor
private final class BackdropTestScope {
    var value: (server: String, profile: String)?

    init(server: String, profile: String) {
        value = (server, profile)
    }
}

/// Answers series lookups. A series with nothing set fails; one set without
/// a backdrop answers with a series that has none.
private actor BackdropTestLookups {
    private(set) var requested: [String] = []
    private var backdrops: [String: (url: String?, thumbhash: String?)] = [:]
    private var isHeld = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func set(_ seriesID: String, backdrop: String?, thumbhash: String? = nil) {
        backdrops[seriesID] = (backdrop, thumbhash)
    }

    func hold() { isHeld = true }

    func release() {
        isHeld = false
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }

    nonisolated func waitForRequests(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while await requested.count < count {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for \(count) lookups", file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func detail(_ seriesID: String) async -> ItemDetail? {
        requested.append(seriesID)
        if isHeld {
            await withCheckedContinuation { waiters.append($0) }
        }
        guard let answer = backdrops[seriesID] else { return nil }
        var fields = [#""contentId":"\#(seriesID)""#, #""type":"series""#, #""title":"Show""#]
        if let url = answer.url { fields.append(#""backdropUrl":"\#(url)""#) }
        if let thumbhash = answer.thumbhash { fields.append(#""backdropThumbhash":"\#(thumbhash)""#) }
        return try? JSONDecoder().decode(ItemDetail.self, from: Data("{\(fields.joined(separator: ","))}".utf8))
    }
}
