import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The store over a stand-in server, with its channel list in memory.
@MainActor
final class LiveStoreTests: XCTestCase {
    private var server: StandInServer!
    private var saved: [LiveScope: Data] = [:]
    private var scope: LiveScope? = LiveScope(server: "server-a", profile: "one")
    private var folder: URL!

    override func setUp() async throws {
        server = StandInServer(LiveSample(films: 12, series: 3).lineup)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LiveStoreTests-" + UUID().uuidString)
    }

    override func tearDown() async throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func makeStore() -> LiveStore {
        LiveStore(environment: LiveEnvironment(
            scope: { [weak self] in self?.scope }, server: server.server, disk: LiveDiskCache(folder: folder),
            load: { [weak self] scope in self?.saved[scope] },
            save: { [weak self] data, scope in self?.saved[scope] = data }
        ))
    }

    private static func candidate(_ id: String = "c1") -> LiveCandidate {
        LiveCandidate(source: .collection(id: id, kind: .regular, libraryID: 1), name: id)
    }

    private static let series = LiveCandidate(source: .series(id: "s0"), name: "Series 0")

    private func wait(_ what: String, for condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Still waiting for \(what)", file: file, line: line)
    }

    private func mark(_ id: String, _ played: Bool, profile: String = "one") {
        NotificationCenter.default.post(name: .watchedMarkDidChange, object: WatchedMarkChange(
            contentId: id, played: played, serverId: "server-a", profileId: profile))
    }

    private func savedLineups() -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []).filter { $0.contains("lineup") }
    }

    /// The channel list as another device left it.
    private func sync(_ store: LiveStore, _ change: (inout LiveChannelsDocument) -> Void) {
        var document = saved[scope!].flatMap(LiveChannelsDocument.decoded) ?? LiveChannelsDocument()
        change(&document)
        saved[scope!] = document.encoded
        store.reloadChannels()
    }

    private func add(_ candidate: LiveCandidate, to store: LiveStore, options: LiveOptions = .init()) async throws -> LiveChannel {
        let draft = try await store.draft(for: candidate)
        return try XCTUnwrap(store.add(draft, options: options))
    }

    // MARK: Adding

    /// The cards fly to the row, so it has to be there with the same titles.
    func testAddingGivesWhatTheLineUpShowed() async throws {
        let store = makeStore()
        for (candidate, options) in [(Self.candidate(), LiveOptions(unwatchedOnly: true)), (Self.series, LiveOptions(playsInOrder: true))] {
            let draft = try await store.draft(for: candidate)
            let shown = store.preview(draft, options: options, limit: 12)
            XCTAssertEqual(shown.count, 12)
            let channel = try XCTUnwrap(store.add(draft, options: options))
            XCTAssertEqual(store.status(channel.id), .ready)
            XCTAssertEqual(store.programmes(channel.id, from: .now, to: shown[11].end).map(\.id), shown.map(\.id))
            XCTAssertEqual(store.programme(channel.id)?.id, shown[0].id)
        }
        XCTAssertEqual(store.channels.count, 2)
    }

    func testASeriesInOrderBeginsWithItsFirstEpisode() async throws {
        let store = makeStore()
        let channel = try await add(Self.series, to: store, options: LiveOptions(playsInOrder: true))
        XCTAssertEqual(store.programme(channel.id)?.episode?.id, "s0x1x1")
        XCTAssertLessThan(Date.now.timeIntervalSince(try XCTUnwrap(store.programme(channel.id)).start), 5)
    }

    func testAnEditGivesWhatItsLineUpShowed() async throws {
        let store = makeStore()
        let channel = try await add(Self.series, to: store)
        let onNow = try XCTUnwrap(store.programme(channel.id))
        let draft = try await store.draft(editing: channel)
        let options = LiveOptions(name: "Mine", playsInOrder: true)
        let shown = store.preview(draft, options: options, limit: 8)
        XCTAssertEqual(shown.first?.contentID, onNow.contentID, "What's on isn't cut short")
        XCTAssertEqual(shown.dropFirst().first?.episode?.id, "s0x1x1")
        store.update(channel.id, options: options)
        XCTAssertEqual(store.programmes(channel.id, from: .now, to: shown[7].end).map(\.id), shown.map(\.id))
        XCTAssertEqual(store.channel(channel.id)?.name, "Mine")
    }

    func testTenIsTheMostButAMergeKeepsMore() async throws {
        let store = makeStore()
        for index in 0..<10 { _ = try await add(Self.candidate("c\(index)"), to: store) }
        XCTAssertTrue(store.isFull)
        let draft = try await store.draft(for: Self.candidate("c10"))
        XCTAssertNil(store.add(draft, options: .init()))
        let quick = await store.quickAdd(Self.candidate("c11"))
        XCTAssertNil(quick)

        var other = LiveChannelsDocument()
        other.set(LiveChannel(source: Self.candidate("elsewhere").source, sourceName: "Elsewhere", seed: 1, anchor: .now))
        let mine = try XCTUnwrap(LiveChannelsDocument.decoded(XCTUnwrap(saved[XCTUnwrap(scope)])))
        saved[scope!] = LiveChannelsDocument.merged(mine, other).encoded
        store.reloadChannels()
        XCTAssertEqual(store.channels.count, 10)
        store.remove("collection.regular.c3")
        XCTAssertEqual(store.channels.count, 10, "The eleventh takes the place")
    }

    func testQuickAddMovingAndRemoving() async throws {
        let store = makeStore()
        XCTAssertFalse(store.contains(Self.candidate().source))
        let quick = await store.quickAdd(Self.candidate())
        XCTAssertNotNil(quick)
        XCTAssertTrue(store.contains(.collection(id: "c1", kind: nil, libraryID: 5)), "The same collection, however it was found")
        let twice = await store.quickAdd(Self.candidate())
        XCTAssertNil(twice)
        _ = try await add(Self.series, to: store)
        store.move("series.s0", by: -1)
        XCTAssertEqual(store.channels.map(\.id), ["series.s0", "collection.regular.c1"])
        store.move("series.s0", by: -1)
        XCTAssertEqual(store.channels.map(\.id), ["series.s0", "collection.regular.c1"])
        store.remove("series.s0")
        XCTAssertEqual(makeStore().channels.map(\.id), ["collection.regular.c1"], "Saved as it changes")
    }

    // MARK: What the guide sees

    func testStatuses() async throws {
        let store = makeStore()
        let channel = try await add(Self.candidate(), to: store)
        for id in server.titleIDs { server.setWatched(id) }
        store.update(channel.id, options: LiveOptions(unwatchedOnly: true))
        store.pageAppeared()
        store.retry(channel.id)
        try await wait("all watched") { store.status(channel.id) == .allWatched }
        server.failure = HTTPError.http(statusCode: 404, body: nil)
        store.retry(channel.id)
        try await wait("unavailable") { store.status(channel.id) == .unavailable }
        XCTAssertNotNil(store.channel(channel.id), "It's never taken away by itself")
        server.failure = URLError(.notConnectedToInternet)
        store.retry(channel.id)
        try await wait("failed") { store.status(channel.id) == .failed }
        server.failure = nil
        store.update(channel.id, options: LiveOptions())
        store.retry(channel.id)
        try await wait("ready") { store.status(channel.id) == .ready }
        server.lineup.titles = []
        store.retry(channel.id)
        try await wait("empty") { store.status(channel.id) == .empty }
    }

    /// The guide shows at once from the saved line-up, with no server.
    func testASavedLineUpShowsWithoutTheServer() async throws {
        let first = makeStore()
        let channel = try await add(Self.candidate(), to: first)
        first.pageAppeared()
        try await wait("saving") { !savedLineups().isEmpty }
        let expected = first.programmes(channel.id, from: .now, to: .now.addingTimeInterval(20 * 3600))
        server.failure = URLError(.notConnectedToInternet)
        let reads = server.listings
        let second = makeStore()
        second.pageAppeared()
        try await wait("the saved line-up") { second.status(channel.id) == .ready }
        XCTAssertEqual(second.programmes(channel.id, from: expected[0].start, to: expected.last!.end).map(\.id), expected.map(\.id))
        XCTAssertEqual(server.listings, reads, "A line-up read today isn't read again")
    }

    func testNothingIsReadUntilLiveIsUsed() async throws {
        let store = makeStore()
        _ = store.channels
        _ = store.contains(Self.candidate().source)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(server.listings, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testAnotherProfileNeverSeesTheseChannels() async throws {
        let store = makeStore()
        let channel = try await add(Self.candidate(), to: store)
        store.pageAppeared()
        let draft = try await store.draft(for: Self.series)
        scope = LiveScope(server: "server-a", profile: "two")
        XCTAssertEqual(store.channels, [])
        XCTAssertNil(store.programme(channel.id))
        XCTAssertNotNil(draft)
        scope = LiveScope(server: "server-a", profile: "one")
        XCTAssertEqual(store.channels.map(\.id), [channel.id])
        try await wait("its timetable") { store.programme(channel.id) != nil }
        scope = nil
        XCTAssertEqual(store.channels, [])
        XCTAssertNil(store.add(draft, options: .init()))
    }

    /// An answer that comes back after a switch is dropped.
    func testAReadFromTheLastAccountIsDropped() async throws {
        let store = makeStore()
        server.delay = .milliseconds(150)
        let read = Task { try await store.draft(for: Self.candidate()) }
        try await Task.sleep(for: .milliseconds(50))
        scope = LiveScope(server: "server-b", profile: "one")
        // Nothing has looked at Live since.
        let result = await read.result
        XCTAssertThrowsError(try result.get())
    }

    /// Add to Live, then another profile before it's done.
    func testAChannelIsNeverAddedToTheNextProfile() async throws {
        let store = makeStore(), two = LiveScope(server: "server-a", profile: "two")
        server.delay = .milliseconds(150)
        let adding = Task { await store.quickAdd(Self.candidate()) }
        try await Task.sleep(for: .milliseconds(50))
        scope = two
        let channel = await adding.value
        XCTAssertNil(channel)
        XCTAssertNil(saved[two])
        XCTAssertEqual(store.channels, [])
        // The same for a set-up that's still open.
        server.delay = .zero
        let draft = try await store.draft(for: Self.candidate())
        scope = LiveScope(server: "server-a", profile: "three")
        XCTAssertNil(store.add(draft, options: .init()))
        XCTAssertTrue(saved.isEmpty)
    }

    /// What's read is kept under the profile it was asked for, so another
    /// profile's sign-in must never answer.
    func testAnotherProfilesSignInIsRefused() async throws {
        let worker = LiveWorker(scope: scope!, server: server.server, disk: LiveDiskCache(folder: folder))
        let channel = LiveChannel(source: Self.candidate().source, sourceName: "c1", seed: 1, anchor: .now)
        server.auth = Self.auth("two")
        let refused = await worker.refresh(channel, showing: nil)
        XCTAssertEqual(refused?.status, .failed)
        XCTAssertEqual(server.listings, 0)
        server.auth = Self.auth("one")
        let read = await worker.refresh(channel, showing: nil)
        XCTAssertEqual(read?.status, .ready)
    }

    private static func auth(_ profile: String) -> LiveServer.Auth {
        LiveServer.Auth(
            account: RefreshAccountIdentity(serverId: "server-a", serverURL: "https://media.example.test", credentialGenerationID: UUID()),
            credentialOwner: .persistentServer(serverId: "server-a"), accessToken: nil, profileId: profile, profileToken: nil)
    }

    /// Another profile watching the same film leaves this one's channel, and
    /// what's saved for it, alone.
    func testAnotherProfilesWatchedMarkIsIgnored() async throws {
        let store = makeStore()
        let channel = try await add(Self.candidate(), to: store, options: LiveOptions(unwatchedOnly: true))
        store.pageAppeared()
        try await wait("saving") { !savedLineups().isEmpty }
        let list = store.programmes(channel.id, from: .now, to: .now.addingTimeInterval(24 * 3600))
        for programme in list { mark(programme.contentID, true, profile: "two") }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(store.programmes(channel.id, from: .now, to: .now.addingTimeInterval(24 * 3600)), list)
        let second = makeStore()
        second.pageAppeared()
        try await wait("the saved line-up") { second.status(channel.id) == .ready }
        XCTAssertEqual(second.programmes(channel.id, from: .now, to: .now.addingTimeInterval(24 * 3600)).map(\.id), list.map(\.id))
    }

    /// A cast card has only the number, and this device may have forgotten
    /// the ID that goes with it.
    func testAPersonIsTheSameChannelWithoutTheirNativeID() async throws {
        let store = makeStore()
        let known = LiveSource.person(id: 918_273, nativeID: "native-918273")
        let channel = try await add(LiveCandidate(source: known, name: "Someone"), to: store)
        XCTAssertEqual(store.channel(for: .person(id: 918_273, nativeID: nil))?.id, channel.id)
        XCTAssertNil(store.channel(for: .person(id: 918_274, nativeID: nil)))
    }

    // MARK: Changes

    func testNewTitlesMoveTheChannelOnceAndSaveItsPlace() async throws {
        let store = makeStore()
        let channel = try await add(Self.candidate(), to: store)
        store.pageAppeared()
        let onNow = try XCTUnwrap(store.programme(channel.id)), revision = store.revision(channel.id)
        store.retry(channel.id)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(store.revision(channel.id), revision, "The same titles change nothing")
        server.lineup.titles.append(LiveSample.film("new", seconds: 6000))
        store.retry(channel.id)
        try await wait("its new place") { store.channel(channel.id)?.positions.isEmpty == false }
        XCTAssertEqual(store.programme(channel.id)?.id, onNow.id)
        XCTAssertGreaterThan(store.revision(channel.id), revision)
        let place = store.channel(channel.id)?.positions
        store.retry(channel.id)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(store.channel(channel.id)?.positions, place)
        XCTAssertEqual(makeStore().channels.first?.positions, place)
    }

    func testAWatchedTitleLeavesAnUnwatchedChannel() async throws {
        let store = makeStore()
        let channel = try await add(Self.candidate(), to: store, options: LiveOptions(unwatchedOnly: true))
        store.pageAppeared()
        let list = store.programmes(channel.id, from: .now, to: .now.addingTimeInterval(24 * 3600))
        let film = try XCTUnwrap(list.dropFirst().first { $0.episode == nil })
        mark(film.contentID, true)
        try await wait("it to go") {
            !store.programmes(channel.id, from: .now, to: .now.addingTimeInterval(24 * 3600)).contains { $0.contentID == film.contentID }
        }
        XCTAssertEqual(store.programme(channel.id)?.id, list[0].id)
    }

    func testATitleThatCouldntPlayIsLeftOut() async throws {
        let store = makeStore()
        let channel = try await add(Self.candidate(), to: store)
        let onNow = try XCTUnwrap(store.programme(channel.id))
        store.couldNotPlay(onNow)
        let instead = try XCTUnwrap(store.programme(channel.id))
        XCTAssertNotEqual(instead.contentID, onNow.contentID)
        XCTAssertEqual(instead.start, onNow.start)
        XCTAssertNotNil(store.programme(after: instead))
        XCTAssertNotEqual(store.programme(after: instead)?.contentID, instead.contentID)
    }

    func testShuffleAgain() async throws {
        let store = makeStore()
        let channel = try await add(Self.candidate(), to: store)
        let before = store.programmes(channel.id, from: .now, to: .now.addingTimeInterval(24 * 3600))
        store.shuffleAgain(channel.id)
        let after = store.programmes(channel.id, from: .now, to: .now.addingTimeInterval(24 * 3600))
        XCTAssertEqual(after.first?.id, before.first?.id)
        XCTAssertNotEqual(after.map(\.contentID), before.map(\.contentID))
        XCTAssertNotEqual(store.channel(channel.id)?.seed, channel.seed)
        let ordered = try await add(Self.series, to: store, options: LiveOptions(playsInOrder: true))
        store.shuffleAgain(ordered.id)
        XCTAssertEqual(store.channel(ordered.id), ordered)
    }

    /// The player can be hours behind, or paused since yesterday.
    func testWhatFollowsATitleFromYesterday() async throws {
        let store = makeStore()
        let channel = try await add(Self.candidate(), to: store)
        let old = try XCTUnwrap(store.programme(channel.id, at: .now.addingTimeInterval(-40 * 3600)))
        let next = try XCTUnwrap(store.programme(after: old))
        XCTAssertEqual(next.start, old.end)
        XCTAssertNotEqual(next.contentID, old.contentID)
    }
}

/// Answers for `LiveServer` from a sample library.
private final class StandInServer: @unchecked Sendable {
    private let lock = NSLock()
    private var _lineup: LiveLineup
    private var _failure: Error?
    private var _delay: Duration = .zero
    private var _listings = 0
    private var _episodeReads = 0
    private var _others = 0
    private var _auth: LiveServer.Auth?

    init(_ lineup: LiveLineup) { _lineup = lineup }

    var lineup: LiveLineup {
        get { lock.withLock { _lineup } }
        set { lock.withLock { _lineup = newValue } }
    }
    var failure: Error? {
        get { lock.withLock { _failure } }
        set { lock.withLock { _failure = newValue } }
    }
    var delay: Duration {
        get { lock.withLock { _delay } }
        set { lock.withLock { _delay = newValue } }
    }
    var auth: LiveServer.Auth? {
        get { lock.withLock { _auth } }
        set { lock.withLock { _auth = newValue } }
    }
    var listings: Int { lock.withLock { _listings } }
    var episodeReads: Int { lock.withLock { _episodeReads } }
    var requests: Int { lock.withLock { _listings + _episodeReads + _others } }

    var titleIDs: [String] { lineup.titles.map(\.id) }
    func setWatched(_ id: String) { lock.withLock { _ = _lineup.setWatched(id, true) } }

    private func answer() async throws -> LiveLineup {
        try await Task.sleep(for: delay)
        if let failure { throw failure }
        return lineup
    }

    var server: LiveServer {
        LiveServer(
            signIn: { self.auth },
            listing: { source, _ in
                self.lock.withLock { self._listings += 1 }
                let titles = try await self.answer().titles
                if case .series(let id) = source { return .init(titles: titles.filter { $0.id == id }) }
                return .init(titles: titles)
            },
            episodes: { id, _, _ in
                self.lock.withLock { self._episodeReads += 1 }
                return .init(episodes: try await self.answer().episodes[id] ?? [])
            },
            title: { id, _ in
                self.lock.withLock { self._others += 1 }
                guard let title = try await self.answer().titles.first(where: { $0.id == id }) else { throw HTTPError.http(statusCode: 404, body: nil) }
                return title
            },
            season: { _, _ in
                self.lock.withLock { self._others += 1 }
                return nil
            }, look: { _, _ in .init() },
            series: { _, _, _, _ in .init(candidates: [], nextOffset: 0, hasMore: false) },
            people: { _, _ in [] }, own: { _ in .init() }, bestRated: { _ in [] }, leads: { _, _, _ in [] }, playlists: { _ in [] }
        )
    }
}
