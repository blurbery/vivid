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
    private var isOn = true
    /// Fixed, so a test that fails fails every time.
    private var seeds = LiveSeeds()

    override func setUp() async throws {
        server = StandInServer(LiveSample(films: 12, series: 3).lineup)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LiveStoreTests-" + UUID().uuidString)
    }

    override func tearDown() async throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func makeStore() -> LiveStore {
        LiveStore(environment: LiveEnvironment(
            scope: { [weak self] in self?.scope }, isOn: { [weak self] in self?.isOn ?? false },
            seed: { [weak self] in self?.seeds.next() ?? 0 }, server: server.server, disk: LiveDiskCache(folder: folder),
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

    /// Left open until what was on has ended, a set-up follows what's on now.
    func testAnEditLeftOpenStillFollowsWhatsOn() async throws {
        server.lineup = LiveSample(films: 0, series: 1).lineup
        for index in server.lineup.episodes["s0"]!.indices { server.lineup.episodes["s0"]![index].seconds = 60 }
        let store = makeStore()
        let channel = try await add(Self.series, to: store)
        let worker = LiveWorker(scope: scope!, server: server.server, disk: LiveDiskCache(folder: nil))
        // As if it had been opened five minutes ago.
        var draft = try await worker.draft(Self.series, channel: channel, isNew: false, showing: nil, now: .now.addingTimeInterval(-300))
        draft.scope = scope
        let onNow = try XCTUnwrap(store.programme(channel.id))
        let shown = store.preview(draft, options: LiveOptions(playsInOrder: true), limit: 4)
        // A title may end between the two.
        let isOn = shown.first?.contentID == onNow.contentID || shown.first?.contentID == store.programme(channel.id)?.contentID
        XCTAssertTrue(isOn)
        XCTAssertEqual(shown.dropFirst().first?.episode?.id, "s0x1x1")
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
        store.pageAppeared()
        store.remove("collection.regular.c3")
        XCTAssertEqual(store.channels.count, 10, "The eleventh takes the place")
        try await wait("the eleventh to load") { store.status("collection.regular.elsewhere") == .ready }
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

    /// With seeds 40, 99 and 171 it's the very next title, and the first two
    /// have changed places.
    func testAWatchedTitleLeavesAnUnwatchedChannel() async throws {
        for seed in [1, 2, 3, 40, 99, 171] {
            seeds = LiveSeeds(from: UInt64(seed))
            saved = [:]
            let store = makeStore()
            let channel = try await add(Self.candidate(), to: store, options: LiveOptions(unwatchedOnly: true))
            store.pageAppeared()
            let list = store.programmes(channel.id, from: .now, to: .now.addingTimeInterval(24 * 3600))
            let film = try XCTUnwrap(list.dropFirst().first { $0.episode == nil })
            if seed >= 40 { XCTAssertEqual(film.id, list[1].id, "Seed \(seed)") }
            mark(film.contentID, true)
            try await wait("it to go, seed \(seed)") {
                !store.programmes(channel.id, from: .now, to: .now.addingTimeInterval(24 * 3600)).contains { $0.contentID == film.contentID }
            }
            XCTAssertEqual(store.programme(channel.id)?.id, list[0].id)
        }
    }

    /// The server can have answered just before the mark was made.
    func testAMarkMadeDuringAReadIsKept() async throws {
        let worker = LiveWorker(scope: scope!, server: server.server, disk: LiveDiskCache(folder: nil))
        let channel = LiveChannel(source: Self.candidate().source, sourceName: "c1", options: LiveOptions(unwatchedOnly: true), seed: 1, anchor: .now)
        server.delay = .milliseconds(100)
        let reading = Task { await worker.refresh(channel, showing: nil) }
        try await Task.sleep(for: .milliseconds(30))
        _ = await worker.setWatched("f3", true, in: [channel])
        let first = await reading.value
        XCTAssertEqual(first?.status, .ready)
        XCTAssertFalse(try XCTUnwrap(first?.timeline?.pools[0]).plays("f3"))
        let second = await worker.refresh(channel, showing: nil)
        XCTAssertFalse(try XCTUnwrap(second?.timeline?.pools[0]).plays("f3"))
    }

    func testAMarkMadeDuringTheSetUpIsKept() async throws {
        let store = makeStore()
        _ = try await add(Self.candidate("first"), to: store)
        store.pageAppeared()
        let draft = try await store.draft(for: Self.candidate())
        let list = store.preview(draft, options: LiveOptions(unwatchedOnly: true))
        // Not the one that's on, which plays to its end.
        let film = try XCTUnwrap(list.last { $0.episode == nil && $0.contentID != list[0].contentID })
        mark(film.contentID, true)
        try await Task.sleep(for: .milliseconds(50))
        let channel = try XCTUnwrap(store.add(draft, options: LiveOptions(unwatchedOnly: true)))
        try await wait("it to go") {
            !store.programmes(channel.id, from: .now, to: .now.addingTimeInterval(28 * 3600)).contains { $0.contentID == film.contentID }
        }
    }

    /// A series' own mark can disagree with its episodes'. The set-up counts
    /// what will play.
    func testTheSetUpCountsWhatPlays() async throws {
        for index in server.lineup.titles.indices where server.lineup.titles[index].id == "s0" { server.lineup.titles[index].isWatched = true }
        for index in server.lineup.episodes["s1"]!.indices { server.lineup.episodes["s1"]![index].isWatched = true }
        for index in server.lineup.titles.indices where ["s1", "f2"].contains(server.lineup.titles[index].id) {
            server.lineup.titles[index].isWatched = server.lineup.titles[index].id == "f2"
        }
        let store = makeStore(), options = LiveOptions(unwatchedOnly: true)
        let draft = try await store.draft(for: Self.candidate())
        let playing = Set(store.preview(draft, options: options).map(\.title.id))
        XCTAssertEqual(Set(draft.titles.filter { !$0.isWatched }.map(\.id)), playing)
        XCTAssertTrue(playing.contains("s0"))
        XCTAssertFalse(playing.contains("s1"))
        // And it still does once it's been added and read again.
        let channel = try XCTUnwrap(store.add(draft, options: options))
        store.pageAppeared()
        store.retry(channel.id)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(Set(store.programmes(channel.id, from: .now, to: .now.addingTimeInterval(5 * 24 * 3600)).map(\.title.id)), playing)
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

    /// With nothing else to play, it follows itself straight away.
    func testTheOnlyTitleFollowsItself() async throws {
        server.lineup.titles = [LiveSample.film("only", seconds: 3600)]
        let store = makeStore()
        let channel = try await add(Self.candidate(), to: store)
        let onNow = try XCTUnwrap(store.programme(channel.id)), next = try XCTUnwrap(store.programme(after: onNow))
        XCTAssertEqual(next.start, onNow.end)
        XCTAssertEqual(next.contentID, "only")
    }

    func testAShuffleSurvivesOpeningTheAppAgain() async throws {
        server.lineup.titles = (0..<3).map { LiveSample.film("f\($0)", seconds: 7200) }
        let store = makeStore()
        let channel = try await add(Self.candidate(), to: store)
        store.pageAppeared()
        for _ in 0..<8 {
            store.shuffleAgain(channel.id)
            let shown = store.programmes(channel.id, from: .now, to: .now.addingTimeInterval(24 * 3600))
            let second = makeStore()
            second.pageAppeared()
            try await wait("the same titles") { second.status(channel.id) == .ready }
            XCTAssertEqual(second.programmes(channel.id, from: .now, to: .now.addingTimeInterval(24 * 3600)).map(\.id), shown.map(\.id))
        }
    }

    // MARK: Looking again

    /// Nothing asks a row with no titles what's on, so its next look can't
    /// wait to be asked.
    func testAnUnavailableChannelIsLookedAtAgain() async throws {
        let store = makeStore()
        let channel = try await add(Self.candidate(), to: store)
        store.pageAppeared()
        try await Task.sleep(for: .milliseconds(100))
        server.failure = HTTPError.http(statusCode: 404, body: nil)
        store.retry(channel.id)
        try await wait("unavailable") { store.status(channel.id) == .unavailable }
        server.failure = nil
        store.refreshDue(at: .now.addingTimeInterval(60))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(store.status(channel.id), .unavailable, "Not before it's due")
        store.refreshDue(at: .now.addingTimeInterval(LiveWorker.retryDelay + 1))
        try await wait("it to come back") { store.status(channel.id) == .ready }
    }

    /// A spoiler has to be hidden again, so the guide needs telling.
    func testAnEpisodeMarkedUnwatchedIsRedrawn() async throws {
        server.lineup = LiveSample(films: 0, series: 1).lineup
        for episode in server.lineup.episodes["s0"]! { server.setWatched(episode.id) }
        let store = makeStore()
        let channel = try await add(Self.series, to: store)
        store.pageAppeared()
        try await wait("its first look") { store.status(channel.id) == .ready }
        try await Task.sleep(for: .milliseconds(100))
        let onNow = try XCTUnwrap(store.programme(channel.id)), revision = store.revision(channel.id)
        XCTAssertEqual(onNow.episode?.isWatched, true)
        mark(onNow.contentID, false)
        try await wait("the mark") { store.programme(channel.id)?.episode?.isWatched == false }
        XCTAssertGreaterThan(store.revision(channel.id), revision)
        XCTAssertEqual(store.programme(channel.id)?.id, onNow.id)
    }

    func testAChannelRemovedElsewhereTakesItsLineUp() async throws {
        let store = makeStore()
        let gone = try await add(Self.candidate("gone"), to: store), stays = try await add(Self.candidate("stays"), to: store)
        store.pageAppeared()
        try await wait("both line-ups") { savedLineups().count == 2 }
        // Even with a read under way.
        server.delay = .milliseconds(100)
        store.retry(gone.id)
        sync(store) { $0.remove(gone.id) }
        try await wait("its line-up to go") { savedLineups().count == 1 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(savedLineups().count, 1)
        // Or while Vivid was closed.
        sync(makeStore()) { $0.remove(stays.id) }
        let second = makeStore()
        second.pageAppeared()
        try await wait("the other to go") { savedLineups().isEmpty }
    }

    private func worker(_ disk: LiveDiskCache? = nil) -> LiveWorker {
        LiveWorker(scope: scope!, server: server.server, disk: disk ?? LiveDiskCache(folder: nil))
    }

    /// Home's studio index is read once a day, and a film watched since then
    /// came back to the channel with the next refresh.
    func testAStudioKeepsMarksItsIndexIsTooOldToHave() async throws {
        let disk = LiveDiskCache(folder: folder), worker = worker(disk), start = Date.now
        let channel = LiveChannel(source: .studio(brandID: "b"), sourceName: "Studio", options: LiveOptions(unwatchedOnly: true),
                                  seed: 1, anchor: start)
        server.watchedAsOf = start.addingTimeInterval(-6 * 3600)
        let first = await worker.refresh(channel, showing: nil, now: start)
        XCTAssertTrue(try XCTUnwrap(first?.timeline?.pools[0]).plays("f3"))
        disk.noteMark("f3", watched: true, scope!, now: start)
        _ = await worker.setWatched("f3", true, in: [channel])
        for hours in [3.0, 9] {
            let later = await worker.refresh(channel, showing: nil, now: start.addingTimeInterval(hours * 3600))
            XCTAssertFalse(try XCTUnwrap(later?.timeline?.pools[0]).plays("f3"), "\(hours) hours on")
        }
        // Read again since, the index is right, whatever it says.
        server.watchedAsOf = start.addingTimeInterval(20 * 3600)
        let fresh = await worker.refresh(channel, showing: nil, now: start.addingTimeInterval(21 * 3600))
        XCTAssertTrue(try XCTUnwrap(fresh?.timeline?.pools[0]).plays("f3"))
    }

    /// A season is watched, then one of its episodes isn't after all, before
    /// the server has said which season that was.
    func testAnEpisodeMarkedAfterItsSeasonKeepsItsOwnMark() async throws {
        let worker = worker()
        let channel = LiveChannel(source: Self.series.source, sourceName: "s0", options: LiveOptions(unwatchedOnly: true), seed: 1, anchor: .now)
        server.auth = Self.auth("one")
        _ = await worker.refresh(channel, showing: nil)
        server.season = .init(seriesID: "s0", number: 1)
        server.seasonDelay = .milliseconds(150)
        let season = Task { await worker.setWatched("season", true, in: [channel]) }
        try await Task.sleep(for: .milliseconds(40))
        _ = await worker.setWatched("s0x1x3", false, in: [channel])
        _ = await season.value
        let reading = await worker.saved(channel)
        let pool = try XCTUnwrap(reading?.timeline?.pools[0])
        XCTAssertTrue(pool.plays("s0x1x3"))
        XCTAssertFalse(pool.plays("s0x1x4"))
    }

    /// Its counts can come back to what they were, with another episode
    /// watched.
    func testAMarkMakesASeasonsCountsUseless() {
        var line = LiveSample(films: 1, series: 1).lineup
        let mark = LiveSeasonMark(number: 1, episodeCount: 20, played: false, watchedCount: 0, readAt: .now)
        line.seasons["s0"] = [mark]
        XCTAssertTrue(line.setWatched("f0", true))
        XCTAssertEqual(line.seasons["s0"], [mark])
        XCTAssertTrue(line.setWatched("s0x1x1", true))
        XCTAssertNil(line.seasons["s0"])
    }

    func testAFilmTakenOutWhileItsOnIsStillOnAfterARestart() async throws {
        let disk = LiveDiskCache(folder: folder), first = worker(disk), start = Date.now
        var channel = LiveChannel(source: Self.candidate().source, sourceName: "c1", seed: 2, anchor: start)
        let before = await first.refresh(channel, showing: nil, now: start)
        let onNow = try XCTUnwrap(before?.timeline?.programme(at: start))
        server.lineup.titles.removeAll { $0.id == onNow.title.id }
        let after = await first.refresh(channel, showing: before?.timeline, force: true, now: start.addingTimeInterval(5))
        XCTAssertEqual(after?.timeline?.programme(at: start.addingTimeInterval(5)), onNow)
        channel = try XCTUnwrap(after?.timeline?.channel)
        let again = await worker(disk).saved(channel, now: start.addingTimeInterval(10))
        XCTAssertEqual(again?.timeline?.programme(at: start.addingTimeInterval(10)), onNow)
    }

    func testAWatchedChannelThatFailsWaitsFiveMinutes() async throws {
        for index in server.lineup.titles.indices { server.lineup.titles[index].isWatched = true }
        for id in server.lineup.episodes.keys {
            for index in server.lineup.episodes[id]!.indices { server.lineup.episodes[id]![index].isWatched = true }
        }
        let worker = worker(), start = Date.now, later = start.addingTimeInterval(3 * 3600)
        let channel = LiveChannel(source: Self.candidate().source, sourceName: "c1", options: LiveOptions(unwatchedOnly: true), seed: 1, anchor: start)
        let first = await worker.refresh(channel, showing: nil, now: start)
        XCTAssertEqual(first?.status, .allWatched)
        server.failure = HTTPError.http(statusCode: 500, body: nil)
        let failed = await worker.refresh(channel, showing: nil, now: later)
        XCTAssertEqual(try XCTUnwrap(failed).checkAt, later.addingTimeInterval(LiveWorker.retryDelay))
        // Outside an Emby account's hours nothing is shown, and it's kept.
        server.failure = EmbyError.accountRestricted
        let restricted = await worker.refresh(channel, showing: nil, now: later)
        XCTAssertEqual(restricted?.status, .unavailable)
        server.failure = nil
        let back = await worker.saved(channel, now: later)
        XCTAssertNil(back, "still all watched, from what it had")
    }

    // MARK: Turned off

    /// What's being read as it's turned off isn't followed by more.
    func testTurnedOffPartWayItStops() async throws {
        let store = makeStore()
        let channel = try await add(Self.candidate("c1"), to: store)
        server.delay = .milliseconds(80)
        store.pageAppeared()
        store.retry(channel.id)
        try await wait("a read to begin") { server.requests > 3 }
        isOn = false
        store.rest()
        let quick = await store.quickAdd(Self.candidate("late"))
        XCTAssertNil(quick)
        let requests = server.requests
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(server.requests, requests)
        XCTAssertEqual(saved[scope!].flatMap(LiveChannelsDocument.decoded)?.ordered.map(\.sourceName), ["c1"])
    }

    func testTurnedOffItAsksNothing() async throws {
        let store = makeStore()
        let channel = try await add(Self.series, to: store, options: LiveOptions(unwatchedOnly: true))
        store.pageAppeared()
        try await wait("its timetable") { store.status(channel.id) == .ready }
        try await Task.sleep(for: .milliseconds(100))
        isOn = false
        let requests = server.requests
        mark("a film nobody knows", true)
        NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
        sync(store) { $0.set(LiveChannel(source: Self.candidate().source, sourceName: "New", seed: 1, anchor: .now)) }
        store.refreshDue(at: .now.addingTimeInterval(48 * 3600))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(server.requests, requests)
        // What happened meanwhile is caught up with once it's back.
        server.lineup.titles.append(LiveSample.film("new", seconds: 6000))
        isOn = true
        store.pageAppeared()
        try await wait("both channels") { store.channels.allSatisfy { store.status($0.id) == .ready } }
        try await wait("a new read") { server.requests > requests + 2 }
    }

    // MARK: Big studios

    private func bigStudio(seed: UInt64, anchor: Date, unwatchedOnly: Bool = false) -> LiveChannel {
        LiveChannel(source: .studio(brandID: "b"), sourceName: "Studio", options: LiveOptions(unwatchedOnly: unwatchedOnly), seed: seed,
                    anchor: anchor, rotation: LiveRotation(server.lineup.titles))
    }

    /// However the seed deals them, and with nothing saved.
    func testABigStudioReadsTwoSetsOfSeriesAtMost() async throws {
        server.lineup = LiveSample(films: 0, series: 36, episodes: 6).lineup
        for seed in 0..<40 {
            let worker = LiveWorker(scope: scope!, server: server.server, disk: LiveDiskCache(folder: nil)), before = server.episodeReads
            let reading = await worker.refresh(bigStudio(seed: UInt64(seed), anchor: .now.addingTimeInterval(-24 * 3600)), showing: nil)
            XCTAssertEqual(reading?.status, .ready, "Seed \(seed)")
            XCTAssertLessThanOrEqual(server.episodeReads - before, LiveRotation.seriesLimit, "Seed \(seed)")
        }
    }

    /// The server says these series aren't watched, though each episode is.
    /// It's looked through a little at a time, and the one left is found.
    func testAStudioWatchedNearlyToTheEndIsLookedThroughSlowly() async throws {
        var lineup = LiveSample(films: 0, series: 120, episodes: 3).lineup
        for id in lineup.episodes.keys where id != "s77" {
            for index in lineup.episodes[id]!.indices { lineup.episodes[id]![index].isWatched = true }
        }
        server.lineup = lineup
        var most = 0
        for seed in 0..<6 {
            let worker = LiveWorker(scope: scope!, server: server.server, disk: LiveDiskCache(folder: nil))
            let channel = bigStudio(seed: UInt64(seed), anchor: .now, unwatchedOnly: true)
            var looks = 0, before = 0, reading: LiveReading?
            repeat {
                before = server.episodeReads
                reading = await worker.refresh(channel, showing: nil)
                looks += 1
                XCTAssertLessThanOrEqual(server.episodeReads - before, LiveRotation.seriesLimit)
                if reading?.status == .loading { XCTAssertLessThan(try XCTUnwrap(reading).checkAt.timeIntervalSinceNow, 60) }
            } while reading?.status == .loading && looks < 20
            XCTAssertEqual(reading?.status, .ready)
            XCTAssertEqual(reading?.window.programmes.first?.title.id, "s77")
            most = max(most, looks)
        }
        XCTAssertGreaterThan(most, 1)
    }

    /// Whatever a guide asks for has been worked out already, right up to the
    /// next time it's done.
    /// The page's artwork is read once at full size, and the listed one
    /// stands in for as long as it can't be.
    func testArtworkIsReadOnceAtFullSize() async throws {
        let store = makeStore()
        var title = LiveTitle(id: "f0", kind: .movie, title: "Film")
        let without = await store.artwork(of: title)
        XCTAssertEqual(without, .init())
        title.posterURL = "poster card"
        title.backdropURL = "card"
        server.failure = HTTPError.http(statusCode: 500, body: nil)
        let standIn = await store.artwork(of: title)
        XCTAssertEqual(standIn, .init(poster: "poster card", backdrop: "card"))
        server.failure = nil
        let before = server.requests
        for _ in 0..<3 {
            let full = await store.artwork(of: title)
            XCTAssertEqual(full, .init(poster: "poster-f0", backdrop: "full-f0"))
        }
        XCTAssertEqual(server.requests, before + 1)
        scope = LiveScope(server: "server-b", profile: "one")
        _ = await store.artwork(of: title)
        XCTAssertEqual(server.requests, before + 2, "Another server's artwork isn't this one's")
    }

    func testEveryGuideReadsWhatsPreparedForIt() {
        XCTAssertGreaterThanOrEqual(LiveWindow.ahead, Double(LiveStore.hoursAsked) * 3600 + LiveWindow.renewal)
        #if os(iOS)
        XCTAssertLessThanOrEqual(LivePhoneGuideMetrics.loadsAhead, TimeInterval(LiveStore.hoursAsked) * 3600)
        #endif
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
    private var _watchedAsOf: Date?
    private var _season: LiveServer.SeasonPlace?
    private var _seasonDelay: Duration = .zero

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
    /// Set for titles that come from an index read back then.
    var watchedAsOf: Date? {
        get { lock.withLock { _watchedAsOf } }
        set { lock.withLock { _watchedAsOf = newValue } }
    }
    /// What any season's ID stands for, and how long it takes to say.
    var season: LiveServer.SeasonPlace? {
        get { lock.withLock { _season } }
        set { lock.withLock { _season = newValue } }
    }
    var seasonDelay: Duration {
        get { lock.withLock { _seasonDelay } }
        set { lock.withLock { _seasonDelay = newValue } }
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
                return .init(titles: titles, watchedAsOf: self.watchedAsOf)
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
                try await Task.sleep(for: self.seasonDelay)
                return self.season
            }, look: { _, _ in .init() },
            series: { _, _, _, _ in .init(candidates: [], nextOffset: 0, hasMore: false) },
            people: { _, _ in [] }, own: { _ in .init() }, bestRated: { _ in [] }, leads: { _, _, _ in [] }, playlists: { _ in [] },
            artwork: { title, _ in
                self.lock.withLock { self._others += 1 }
                _ = try await self.answer()
                return .init(poster: "poster-" + title.id, backdrop: "full-" + title.id)
            }
        )
    }
}
