import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Refreshing a playlist and its guide, by hand and by the clock, and what
/// that does to a guide someone is looking at.
@MainActor
final class LiveRefreshTests: XCTestCase {
    private var folder: URL!
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var services: [String: StandInXtream] = [:]
    private var service: StandInXtream { services["tv.example"]! }
    private var whole: StandInGuides!
    private var saved: [LiveScope: Data] = [:]
    private var passwords: [String: String] = [:]
    private var isOn = true
    /// The Keychain can't be read, or won't be written to.
    private var isLocked = false, refusesPasswords = false
    private var scope = LiveScope(server: "server-a", profile: "one")

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LiveRefreshTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        whole = StandInGuides(folder)
        services = ["tv.example": StandInXtream(), "slow.example": StandInXtream()]
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func makeStore() -> LivePlaylistStore {
        let services = services
        var client = XtreamClient(send: { request in
            guard let service = services[request.url?.host() ?? ""] else { throw URLError(.cannotFindHost) }
            return try await service.client.send(request)
        }, wait: { _ in })
        if service.whole != nil { client.download = whole.downloader }
        return LivePlaylistStore(environment: LivePlaylistEnvironment(
            scope: { [weak self] in self?.scope }, isOn: { [weak self] in self?.isOn ?? false }, now: { [weak self] in self?.now ?? Date() },
            client: client, disk: LivePlaylistDiskCache(folder: folder.appendingPathComponent("lists")),
            load: { [weak self] in self?.saved[$0] }, save: { [weak self] in self?.saved[$1] = $0 },
            password: { [weak self] id in
                if self?.isLocked == true { throw KeychainReadFailure(status: errSecInteractionNotAllowed) }
                return self?.passwords[id]
            },
            savePassword: { [weak self] password, id in
                guard let self, !refusesPasswords else { return false }
                passwords[id] = password
                return true
            },
            removePassword: { [weak self] in self?.passwords[$0] = nil }, guides: whole.downloader, guidePatience: .milliseconds(30)
        ))
    }

    private func add(_ store: LivePlaylistStore, _ host: String = "tv.example") async throws -> String {
        let id = try await store.add(.init(address: "http://" + host, username: "harbour", password: "tide-4417")).id
        try await settled(store, id)
        return id
    }

    private func settled(_ store: LivePlaylistStore, _ id: String) async throws {
        try await wait("it to finish") { store.refreshState(of: id)?.running == nil }
    }

    private func wait(_ what: String, for condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Still waiting for \(what)", file: file, line: line)
    }

    private func actions(_ service: StandInXtream) -> [String] {
        service.requests.map { url in
            URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems?.first { $0.name == "action" }?.value ?? url.lastPathComponent
        }
    }

    // MARK: By the clock

    func testItRefreshesItselfAsOftenAsItIsToldTo() async throws {
        let store = makeStore(), id = try await add(store)
        XCTAssertEqual(store.refreshInterval(of: id), .day)
        XCTAssertEqual(store.refreshState(of: id), LivePlaylistRefresh(channelsReadAt: now, guideReadAt: now))
        service.clear()
        for (interval, hours) in [(LiveRefreshInterval.sixHours, 6.0), (.twelveHours, 12), (.day, 24)] {
            store.setRefreshInterval(interval, of: id)
            XCTAssertEqual(makeStore().refreshInterval(of: id), interval)
            now += hours * 3600 - 60
            store.pageAppeared()
            XCTAssertNil(store.refreshState(of: id)?.running, "Not a minute early")
            store.pageDisappeared()
            now += 60
            store.pageAppeared()
            XCTAssertEqual(store.refreshState(of: id)?.running, .channels, "The channels come first")
            try await settled(store, id)
            try await wait("the guide") { store.refreshState(of: id)?.guideReadAt == self.now }
            XCTAssertEqual(store.refreshState(of: id)?.channelsReadAt, now)
            store.pageDisappeared()
        }
        XCTAssertEqual(actions(service).filter { $0 == "get_live_streams" }.count, 3)
    }

    func testComingBackToTheFrontLooksAgain() async throws {
        let store = makeStore(), id = try await add(store)
        store.pageAppeared()
        service.clear()
        now += 25 * 3600
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        try await wait("the refresh") { store.readAt(id) == self.now }
        store.pageDisappeared()
    }

    /// Someone with no playlist costs nothing, and nothing begins by itself
    /// until Live is on screen.
    func testNothingHappensWithoutAReason() async throws {
        let empty = makeStore()
        empty.pageAppeared()
        XCTAssertTrue(service.requests.isEmpty)
        empty.pageDisappeared()
        let id = try await add(makeStore())
        service.clear()
        now += 48 * 3600
        let store = makeStore()
        XCTAssertEqual(store.playlists.map(\.id), [id])
        _ = store.refreshState(of: id)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertTrue(service.requests.isEmpty)
        isOn = false
        store.pageAppeared()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertTrue(service.requests.isEmpty)
        store.pageDisappeared()
    }

    /// Yesterday's event that's still in the list isn't today's, even when the
    /// list is read again before anyone has opened it, or signed in to again.
    func testYesterdaysEventIsntTodaysAfterARefresh() async throws {
        service.channels.append(["stream_id": 80, "name": "LIVE EVENT 02 - 8pm Harbour Slam", "category_id": "1", "epg_channel_id": ""])
        let first = makeStore(), id = try await add(first), event = "broadcast.\(id).80"
        XCTAssertNotNil(first.guide.event(event)?.start, "Its day is the one it's first read on")
        now += 25 * 3600
        let store = makeStore()
        store.pageAppeared()
        try await wait("the list") { store.refreshState(of: id)?.channelsReadAt == self.now && store.broadcast(event) != nil }
        func shown() throws -> [String?] {
            let shown = try XCTUnwrap(store.guide.event(event))
            XCTAssertEqual(shown.stage(at: now), .unplaced)
            return [shown.title, shown.when]
        }
        XCTAssertEqual(try shown(), ["Harbour Slam", "8pm"])
        try await store.signIn(id, LivePlaylistForm(address: "http://tv.example", username: "harbour", password: "tide-4417"))
        XCTAssertEqual(try shown(), ["Harbour Slam", "8pm"])
        // Nor is it once it has gone from the list and is still a favourite.
        store.setFavourite(event, true)
        service.channels.removeAll { $0["stream_id"] as? Int == 80 }
        await store.refresh(id)
        XCTAssertNotNil(store.broadcast(event))
        XCTAssertNil(store.guide.event(event)?.start)
        XCTAssertTrue(store.guide.programmes(event, from: now - 86_400, to: now + 86_400).allSatisfy { $0.eventChannel == nil })
        store.pageDisappeared()
    }

    func testAFailedRefreshWaitsBeforeAnother() async throws {
        let store = makeStore(), id = try await add(store), readAt = now
        now += 25 * 3600
        service.isDown = true
        store.pageAppeared()
        try await wait("the failure") { store.refreshState(of: id)?.channelsProblem == .unreachable }
        let state = store.refreshState(of: id)
        XCTAssertNil(state?.running)
        XCTAssertEqual(state?.channelsReadAt, readAt)
        XCTAssertEqual(store.broadcasts(in: .playlist(id: id)).count, 6)
        service.clear()
        now += 9 * 60
        store.open(id)
        // One begun too early has had its chance to ask.
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(service.requests.isEmpty)
        now += 60
        service.isDown = false
        store.open(id)
        try await wait("another go") { store.refreshState(of: id)?.channelsProblem == nil && store.readAt(id) == self.now }
        store.pageDisappeared()
    }

    /// The guide's trouble is its own: the channels aren't read again for it,
    /// and what's kept is still used.
    func testAGuideThatFailsLeavesTheChannelsAlone() async throws {
        bigPlaylist(20)
        let id = try await add(makeStore())
        now += 25 * 3600
        service.guide = "<html>"
        whole.next = .problem(.unreachable)
        // Never opened before Live refreshes it.
        let store = makeStore()
        store.pageAppeared()
        try await wait("the guide's turn") { store.refreshState(of: id)?.channelsReadAt == self.now && self.whole.asked.count == 2 }
        try await settled(store, id)
        XCTAssertEqual(store.refreshState(of: id)?.guideProblem, .playlist(.unreachable))
        XCTAssertEqual(title(store, id, 3), "Whole 3 26", "The kept guide is there")
        service.clear()
        for _ in 0..<5 {
            now += 11 * 60
            store.open(id)
        }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(actions(service), [])
        XCTAssertEqual(whole.asked.count, 2)
        now += 6 * 60
        store.open(id)
        try await wait("another go") { self.whole.asked.count == 3 }
        try await settled(store, id)
        XCTAssertEqual(actions(service), [])
        store.pageDisappeared()
    }

    /// A page that opens again at every moment of a refresh doesn't start
    /// another, even when what it brings is out of date.
    func testOpeningAgainWhileItRefreshes() async throws {
        let store = makeStore(), id = try await add(store)
        whole.answer = Self.guide([("one", "Added")])
        try await store.addExternalGuide("http://epg.example/guide", to: id)
        service.clear()
        // By then everything in it is over.
        now += 40 * 3600
        store.pageAppeared()
        for _ in 0..<400 {
            store.open(id)
            await Task.yield()
            if store.externalGuide(of: id)?.problem != nil, store.refreshState(of: id)?.running == nil { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertEqual(store.externalGuide(of: id)?.problem, .outOfDate)
        for _ in 0..<20 {
            store.open(id)
            await Task.yield()
        }
        try await settled(store, id)
        XCTAssertEqual(whole.asked.count, 2)
        XCTAssertEqual(actions(service).filter { $0 == "get_live_streams" }.count, 1)
        store.pageDisappeared()
    }

    /// One store's refresh is its own, and a profile switch part-way through
    /// ends it: the other profile's playlists aren't touched, and nothing
    /// lands in them.
    func testAnotherProfileIsLeftAlone() async throws {
        let store = makeStore(), id = try await add(store), mine = scope
        scope = LiveScope(server: "server-a", profile: "two")
        let theirs = try await add(store, "slow.example"), other = services["slow.example"]!
        scope = mine
        let kept = saved[LiveScope(server: "server-a", profile: "two")]
        other.clear()
        whole.answer = Self.guide([("one", "Added")])
        try await store.addExternalGuide("http://epg.example/guide", to: id)
        now += 25 * 3600
        whole.isHeld = true
        let refresh = Task { await store.refreshGuide(id) }
        try await wait("the guide") { self.whole.running == 1 }
        scope = LiveScope(server: "server-a", profile: "two")
        XCTAssertEqual(store.playlists.map(\.id), [theirs])
        XCTAssertNil(store.refreshState(of: theirs)?.running)
        whole.isHeld = false
        await refresh.value
        try await wait("it to stop") { self.whole.running == 0 }
        // Another store, looking at the same settings, starts nothing here.
        let second = makeStore()
        scope = mine
        await second.refresh(id)
        scope = LiveScope(server: "server-a", profile: "two")
        XCTAssertEqual(store.playlists.map(\.id), [theirs])
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(actions(other), [])
        XCTAssertEqual(saved[scope], kept)
        XCTAssertNil(store.externalGuide(of: theirs))
    }

    /// Signing in again while a guide is on its way starts it over.
    func testSigningInStartsTheGuideAgain() async throws {
        bigPlaylist(20)
        whole.isHeld = true
        let store = makeStore(), form = LivePlaylistForm(address: "http://tv.example", username: "harbour", password: "tide-4417")
        let id = try await store.add(form).id
        try await wait("the guide") { self.whole.running == 1 }
        try await store.signIn(id, form)
        whole.isHeld = false
        try await settled(store, id)
        XCTAssertEqual(title(store, id, 3), "Whole 3 1")
        XCTAssertEqual(whole.asked.count, 2)
    }

    /// Low Data Mode keeps a guide from being fetched by itself. A press
    /// fetches it, even while the refresh it joins is still waiting.
    func testOnlyAPressFetchesAGuideInLowDataMode() async throws {
        bigPlaylist(20)
        whole.next = .later
        let store = makeStore(), id = try await add(store)
        XCTAssertEqual(whole.automatic, [true])
        XCTAssertNil(store.guideReceipt(of: id))
        XCTAssertNil(store.refreshState(of: id)?.guideProblem)
        now += 25 * 3600
        store.pageAppeared()
        try await wait("the guide's turn") { store.refreshState(of: id)?.running == .guide }
        await store.refreshGuide(id)
        XCTAssertEqual(whole.automatic, [true, false])
        XCTAssertEqual(title(store, id, 3), "Whole 3 26")
        store.pageDisappeared()
    }

    /// The system can clear Caches at any time, and what the list was read is
    /// no help without it.
    func testAListThatWasClearedIsReadAgain() async throws {
        let id = try await add(makeStore()), lists = folder.appendingPathComponent("lists")
        try await wait("the saved list") { FileManager.default.subpaths(atPath: lists.path)?.contains { $0.contains("channels-v1-") } == true }
        try FileManager.default.removeItem(at: lists)
        service.clear()
        service.isDown = true
        now += 60
        let store = makeStore()
        store.open(id)
        try await wait("the failure") { store.status(of: id) == .failed(.unreachable) }
        let asked = service.requests.count
        store.open(id)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(service.requests.count, asked, "It waits before another go")
        service.isDown = false
        now += LivePlaylistStore.retryAfter
        store.open(id)
        try await wait("the list") { store.status(of: id) == .ready }
        XCTAssertEqual(store.broadcasts(in: .playlist(id: id)).count, 6)
    }

    /// A guide nobody could ask for hasn't been refreshed.
    func testAGuideWhoseLoginCantBeReadIsTriedAgain() async throws {
        bigPlaylist(20)
        let store = makeStore(), id = try await add(store), readAt = now
        XCTAssertEqual(store.refreshState(of: id)?.guideReadAt, readAt)
        now += 60
        isLocked = true
        await store.refreshGuide(id)
        XCTAssertEqual(store.refreshState(of: id)?.guideReadAt, readAt)
        XCTAssertEqual(store.refreshState(of: id)?.guideProblem, .playlist(.unreachable))
        XCTAssertEqual(title(store, id, 3), "Whole 3 1", "The one from before is used")
        isLocked = false
        now += LivePlaylistStore.guideRetryAfter
        store.open(id)
        try await wait("another go") { store.refreshState(of: id)?.guideReadAt == self.now }
        XCTAssertNil(store.refreshState(of: id)?.guideProblem)
    }

    /// Put off in Low Data Mode while everything else worked, an external
    /// guide is still to be read.
    func testAnExternalGuideThatIsPutOffHasAnotherTurn() async throws {
        let store = makeStore(), id = try await add(store)
        whole.answer = Self.guide([("one", "Added")], hours: 60)
        try await store.addExternalGuide("http://epg.example/guide", to: id)
        now += 25 * 3600
        whole.next = .later
        store.open(id)
        try await wait("its turn") { self.whole.asked.count == 2 && store.refreshState(of: id)?.guideReadAt == self.now }
        try await settled(store, id)
        XCTAssertNil(store.refreshState(of: id)?.guideProblem)
        now += LivePlaylistStore.guideRetryAfter
        store.open(id)
        try await wait("another go") { store.externalGuide(of: id)?.readAt == self.now }
        XCTAssertEqual(whole.asked.count, 3)
    }

    /// A whole guide the service had and now turns away hasn't been refreshed,
    /// with nobody looking at a row that could say otherwise.
    func testARefusedGuideThatWasThereIsntARefresh() async throws {
        bigPlaylist(20)
        let store = makeStore(), id = try await add(store), readAt = now
        now += 60
        whole.next = .problem(.refused)
        await store.refreshGuide(id)
        XCTAssertEqual(store.refreshState(of: id)?.guideReadAt, readAt)
        XCTAssertEqual(store.refreshState(of: id)?.guideProblem, .playlist(.unreachable))
        now += LivePlaylistStore.guideRetryAfter
        store.open(id)
        try await wait("another go") { store.refreshState(of: id)?.guideReadAt == self.now }
        XCTAssertNil(store.refreshState(of: id)?.guideProblem)
    }

    /// Nor has it when a row on screen got an answer of its own, which says
    /// nothing for all the others.
    func testARowsAnswerDoesntStandInForTheWholeGuide() async throws {
        bigPlaylist(20)
        let store = makeStore(), id = try await add(store), readAt = now
        now += 60
        store.guide.show(["broadcast.\(id).5"])
        whole.next = .problem(.refused)
        await store.refreshGuide(id)
        XCTAssertEqual(title(store, id, 5), "Tides Tonight")
        XCTAssertEqual(store.refreshState(of: id)?.guideReadAt, readAt)
        XCTAssertNil(store.refreshState(of: id)?.guideProblem, "There's nothing to do about it")
        now += LivePlaylistStore.guideRetryAfter
        store.open(id)
        try await wait("another go") { store.refreshState(of: id)?.guideReadAt == self.now }
        store.guide.stop()
    }

    /// Trouble with an external guide goes with it.
    func testAGuideThatWasTakenAwayHasNoProblem() async throws {
        let store = makeStore(), id = try await add(store)
        whole.answer = Self.guide([("one", "Added")])
        for isReplaced in [true, false] {
            try await store.addExternalGuide("http://epg.example/one", to: id)
            whole.next = .problem(.unreachable)
            await store.refreshGuide(id)
            XCTAssertEqual(store.refreshState(of: id)?.guideProblem, .external(.unreachable))
            if isReplaced { try await store.addExternalGuide("http://epg.example/two", to: id) } else { store.removeExternalGuide(from: id) }
            XCTAssertNil(store.refreshState(of: id)?.guideProblem)
        }
    }

    /// Refreshed before the list that's kept has been opened, it's no less
    /// that list's categories that would go.
    func testCategoriesAreKeptWhenTheyAreRefusedBeforeTheListIsOpen() async throws {
        let id = try await add(makeStore()), lists = folder.appendingPathComponent("lists")
        try await wait("the saved list") { FileManager.default.subpaths(atPath: lists.path)?.contains { $0.contains("channels-v1-") } == true }
        now += 25 * 3600
        service.refusesGroups = true
        let store = makeStore()
        store.pageAppeared()
        try await wait("the failure") { store.problem(with: id) == .unreachable }
        store.pageDisappeared()
        store.open(id)
        try await wait("the list") { store.status(of: id) == .ready }
        XCTAssertEqual(store.groups(in: id).count, 4)
        // Signing in again to the same account loses none either.
        try await store.signIn(id, .init(address: "http://tv.example", username: "harbour", password: "tide-4417"))
        XCTAssertEqual(store.groups(in: id).count, 4)
        XCTAssertFalse(store.broadcasts(in: .group(playlistID: id, groupID: "3")).isEmpty)
    }

    /// A list can give a number to another channel, which has none of the
    /// programmes of the one before. A new name alone is the same channel.
    func testANumberGivenToAnotherChannelStartsAgain() async throws {
        let store = makeStore(), id = try await add(store), row = "broadcast.\(id).1"
        store.guide.show([row])
        try await wait("its guide") { self.title(store, id, 1) == "Tides Tonight" }
        service.channels[0]["name"] = "Harbour 1"
        await store.refresh(id)
        XCTAssertEqual(title(store, id, 1), "Tides Tonight")
        service.guide = #"{"epg_listings":[]}"#
        service.channels[0]["name"] = "Elsewhere"
        service.channels[0]["epg_channel_id"] = "elsewhere"
        await store.refresh(id)
        XCTAssertNil(title(store, id, 1))
        try await wait("its own answer") { store.guide.knowledge(row) == .read }
        XCTAssertNil(title(store, id, 1))
        store.guide.stop()
    }

    // MARK: Another account

    /// Nor are its channels there after a relaunch when the new list couldn't
    /// be kept, and the old one's file is still where it was.
    func testTheOldListIsNeverOpenedForAnotherAccount() async throws {
        let store = makeStore(), id = try await add(store), lists = folder.appendingPathComponent("lists")
        try await wait("the saved list") { FileManager.default.subpaths(atPath: lists.path)?.contains { $0.contains("channels-v1-") } == true }
        let kept = try XCTUnwrap(FileManager.default.subpaths(atPath: lists.path)?.first { $0.contains("channels-v1-") })
        let place = lists.appendingPathComponent(kept).deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: place)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: place) }
        services["slow.example"]!.channels = [["stream_id": 1, "name": "Elsewhere One", "category_id": "2"]]
        try await store.signIn(id, .init(address: "http://slow.example", username: "harbour", password: "tide-4417"))
        try await settled(store, id)
        services["slow.example"]!.isDown = true
        let again = makeStore()
        again.open(id)
        try await wait("the failure") { again.status(of: id) == .failed(.unreachable) }
        XCTAssertEqual(again.broadcasts(in: .playlist(id: id)), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: lists.appendingPathComponent(kept).path), "It couldn't be deleted")
    }

    /// What the old account's service says late is about the old account.
    func testALateReplyAboutTheAccountBeforeIsDropped() async throws {
        let store = makeStore(), id = try await add(store), old = service, gate = Gate()
        services["slow.example"]!.account =
            #"{"user_info":{"auth":1,"status":"Active","exp_date":"1900000000","max_connections":"4","allowed_output_formats":["ts"]}}"#
        old.clear()
        // The third request is the one about the account.
        old.beforeAnswer = { [weak old] in if old?.requests.count == 2 { gate.wait() } }
        await store.refresh(id)
        try await wait("the question") { gate.isReached }
        try await store.signIn(id, .init(address: "http://slow.example", username: "harbour", password: "tide-4417"))
        XCTAssertEqual(store.maxConnections(of: id), 4)
        gate.open()
        try await wait("the late reply") { old.requests.count == 3 }
        try await settled(store, id)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(store.maxConnections(of: id), 4)
    }

    /// Its channels can have the same numbers, and never the old programmes.
    func testAnotherAccountHasNoneOfTheOldGuide() async throws {
        bigPlaylist(20)
        let store = makeStore(), id = try await add(store)
        XCTAssertEqual(title(store, id, 2), "Whole 2 1")
        store.guide.show(["broadcast.\(id).2"])
        whole.next = .problem(.refused)
        try await store.signIn(id, .init(address: "http://slow.example", username: "harbour", password: "tide-4417"))
        XCTAssertEqual(store.broadcast("broadcast.\(id).2")?.name, "Harbour Two")
        XCTAssertNotEqual(title(store, id, 2), "Whole 2 1")
        try await settled(store, id)
        try await wait("its own guide") { self.title(store, id, 2) == "Tides Tonight" }
        store.guide.stop()
        // Nor is it there after a relaunch.
        let again = makeStore()
        again.open(id)
        try await wait("the list") { again.status(of: id) == .ready && again.refreshState(of: id)?.running == nil }
        XCTAssertNil(title(again, id, 2))
    }

    /// The first thing asked after a switch can be a row, and the old
    /// profile's is gone by then.
    func testARowIsNeverAnotherProfiles() async throws {
        bigPlaylist(20)
        let store = makeStore(), id = try await add(store)
        XCTAssertEqual(title(store, id, 3), "Whole 3 1")
        scope = LiveScope(server: "server-a", profile: "two")
        XCTAssertNil(title(store, id, 3))
    }

    // MARK: Adding a guide

    func testAReplacementThatCantBeKeptChangesNothing() async throws {
        let store = makeStore(), id = try await add(store), first = "http://epg.example/one", second = "http://epg.example/two"
        whole.answer = Self.guide([("one", "First")])
        try await store.addExternalGuide(first, to: id)
        let before = store.externalGuide(of: id), lists = folder.appendingPathComponent("lists")
        let kept = try XCTUnwrap(FileManager.default.subpaths(atPath: lists.path)?.first { $0.contains("guide-v2-") })
        let place = lists.appendingPathComponent(kept).deletingLastPathComponent().path
        whole.answer = Self.guide([("one", "Second")])
        for isFull in [true, false] {
            if isFull { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: place) } else { refusesPasswords = true }
            do {
                try await store.addExternalGuide(second, to: id)
                XCTFail("It should have thrown")
            } catch { XCTAssertEqual(error as? LiveExternalGuideProblem, .notSaved) }
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: place)
            refusesPasswords = false
            XCTAssertEqual(passwords[id + ".guide"], first)
            XCTAssertEqual(store.externalGuide(of: id), before)
            let again = makeStore()
            again.open(id)
            try await wait("the one from before") { self.title(again, id, 1) == "First 1" }
        }
        try await store.addExternalGuide(second, to: id)
        XCTAssertEqual(passwords[id + ".guide"], second)
        XCTAssertEqual(title(store, id, 1), "Second 1")
    }

    /// A check holds only what the channels of the time had, so once they've
    /// changed the guide is read again.
    func testAGuideCheckedBeforeTheListChangedIsReadAgain() async throws {
        let store = makeStore(), id = try await add(store), address = "http://epg.example/guide"
        whole.answer = Self.guide([("one", "Old"), ("two", "New")])
        _ = try await store.checkExternalGuide(address, for: id)
        service.channels[0]["epg_channel_id"] = "two"
        await store.refresh(id)
        try await store.addExternalGuide(address, to: id)
        XCTAssertEqual(whole.asked.count, 2)
        XCTAssertEqual(title(store, id, 1), "New 1")
    }

    /// A whole guide that only knows about later says nothing of now.
    func testAGapNowIsAskedForByItself() async throws {
        service.whole = whole
        whole.answer = Data("""
        <tv><programme start="20270115130000 +0000" stop="20270115150000 +0000" channel="one"><title>Later</title></programme></tv>
        """.utf8)
        let store = makeStore(), id = try await add(store)
        XCTAssertNil(title(store, id, 1))
        store.guide.show(["broadcast.\(id).1"])
        try await wait("what's on now") { self.title(store, id, 1) == "Tides Tonight" }
        store.guide.stop()
    }

    // MARK: By hand

    func testBothTogetherAndOneAtATimeWhenThatIsRefused() async throws {
        let store = makeStore(), id = try await add(store)
        service.clear()
        service.takesOne = true
        // The first is still being answered when the second comes.
        service.beforeAnswer = { [service] in
            for _ in 0..<200 where service.turnedAway == 0 && !service.isCrowded { Thread.sleep(forTimeInterval: 0.002) }
        }
        service.channels.append(["stream_id": 70, "name": "New"])
        await store.refresh(id)
        XCTAssertGreaterThan(service.turnedAway, 0)
        XCTAssertNil(store.problem(with: id))
        XCTAssertEqual(store.broadcasts(in: .playlist(id: id)).last?.name, "New")
        // It isn't asked for two at once again.
        service.clear()
        let turnedAway = service.turnedAway
        await store.refresh(id)
        XCTAssertEqual(service.turnedAway, turnedAway)
        XCTAssertEqual(actions(service).prefix(2), ["get_live_categories", "get_live_streams"])
        XCTAssertNil(store.problem(with: id))
    }

    func testAPressWhileItIsRunningStartsNothing() async throws {
        let store = makeStore(), id = try await add(store)
        service.clear()
        service.beforeAnswer = { Thread.sleep(forTimeInterval: 0.03) }
        let presses = (0..<3).map { _ in Task { await store.refresh(id) } }
        for press in presses { await press.value }
        XCTAssertEqual(actions(service).filter { $0 == "get_live_streams" }.count, 1)
    }

    /// An unchanged list is left alone, and so is everything drawn from it.
    func testOnlyAChangeIsAChange() async throws {
        let store = makeStore(), id = try await add(store), version = store.listVersion(of: id)
        now += 600
        await store.refresh(id)
        XCTAssertEqual(store.readAt(id), now)
        XCTAssertEqual(store.listVersion(of: id), version)
        service.channels[0]["name"] = "EVENT | Harbour v Gulls"
        await store.refresh(id)
        XCTAssertEqual(store.listVersion(of: id), version + 1)
        XCTAssertEqual(store.broadcasts(in: .playlist(id: id)).first?.name, "EVENT | Harbour v Gulls")
        // A list that says the password is wrong is an answer about that.
        service.password = "other"
        await store.refresh(id)
        XCTAssertEqual(store.problem(with: id), .wrongLogin)
    }

    /// One that's slow holds up neither the page nor the others.
    func testRefreshingEverything() async throws {
        let store = makeStore(), slow = try await add(store, "slow.example"), quick = try await add(store)
        store.choose(.playlist(id: slow))
        let gate = Gate()
        services["slow.example"]!.beforeAnswer = { gate.wait() }
        for service in services.values {
            service.clear()
            service.channels[0]["name"] = "Changed"
        }
        XCTAssertEqual(store.refreshingEverything, .idle)
        store.refreshEverything()
        store.refreshEverything()
        XCTAssertEqual(store.refreshingEverything, .running)
        try await wait("the quick one") { store.broadcasts(in: .playlist(id: quick)).first?.name == "Changed" }
        XCTAssertEqual(store.broadcasts(in: .playlist(id: slow)).first?.name, "Harbour One")
        XCTAssertEqual(store.refreshingEverything, .running)
        gate.open()
        try await wait("all of it") { store.refreshingEverything == .done }
        XCTAssertEqual(store.broadcasts(in: .playlist(id: slow)).first?.name, "Changed")

        services["slow.example"]!.isDown = true
        store.refreshEverything()
        try await wait("the failure") { store.refreshingEverything != .running }
        XCTAssertEqual(store.refreshingEverything, .failed(playlistID: slow, .channels(.unreachable)))
    }

    // MARK: The whole guide

    private static func guide(_ programmes: [(channel: String, title: String)], names: [(String, String)] = [], hours: Int = 30) -> Data {
        let start = 1_800_000_000 - 3600
        func stamp(_ seconds: Int) -> String {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.timeZone = TimeZone(secondsFromGMT: 0)
            format.dateFormat = "yyyyMMddHHmmss Z"
            return format.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
        }
        var text = "<tv>" + names.map { "<channel id=\"\($0.0)\"><display-name>\($0.1)</display-name></channel>" }.joined()
        for (channel, title) in programmes {
            for hour in 0..<hours {
                text += "<programme start=\"\(stamp(start + hour * 3600))\" stop=\"\(stamp(start + hour * 3600 + 3600))\" channel=\"\(channel)\">"
                    + "<title>\(title) \(hour)</title><desc>About \(title)</desc></programme>"
            }
        }
        return Data((text + "</tv>").utf8)
    }

    private func bigPlaylist(_ count: Int = 400) {
        service.channels = (1...count).map { ["stream_id": $0, "name": "C\($0)", "category_id": "2", "epg_channel_id": "c\($0)"] }
        service.whole = whole
        whole.answer = Self.guide((1...count).filter { $0 != 5 }.map { ("c\($0)", "Whole \($0)") })
    }

    private func title(_ store: LivePlaylistStore, _ id: String, _ stream: Int) -> String? {
        store.guide.programme("broadcast.\(id).\(stream)", at: now).flatMap { $0.isFiller ? nil : $0.title.title }
    }

    /// Every channel's guide is on the device, so moving through them asks for
    /// nothing, and a row has it the moment it's made.
    func testEveryRowIsFilledFromTheDevice() async throws {
        bigPlaylist()
        let store = makeStore(), id = try await add(store)
        XCTAssertEqual(store.guideReceipt(of: id)?.programmes, 399 * 30)
        XCTAssertEqual(store.refreshState(of: id)?.guideReadAt, now)
        XCTAssertNil(store.externalGuide(of: id), "It's the playlist's own")
        service.clear()
        let ids = store.broadcasts(in: .playlist(id: id)).map(\.id)
        for start in stride(from: 0, to: 390, by: 7) {
            store.guide.show(Array(ids[start..<(start + 10)]), isMoving: true)
            for place in start..<(start + 10) where place != 4 { XCTAssertEqual(title(store, id, place + 1), "Whole \(place + 1) 1") }
        }
        store.guide.show(Array(ids[8..<18]))
        try await wait("the descriptions") { store.guide.programme(ids[8], at: self.now)?.title.overview == "About Whole 9" }
        XCTAssertTrue(service.requests.isEmpty)
        // The one it hasn't got is asked for by itself.
        store.guide.show(Array(ids[0..<8]))
        try await wait("that one") { self.title(store, id, 5) == "Tides Tonight" }
        XCTAssertEqual(actions(service), ["get_short_epg"])
        store.guide.stop()

        // It's there at once after a relaunch, without the service.
        services.values.forEach { $0.isDown = true }
        let again = makeStore()
        again.open(id)
        try await wait("the kept guide") { self.title(again, id, 300) == "Whole 300 1" }
        XCTAssertEqual(whole.asked.count, 1)
    }

    /// New, renamed and removed channels are matched to the guide that's here
    /// before another arrives, and a channel only the service knows has it
    /// sent again.
    func testANewListIsMatchedStraightAway() async throws {
        bigPlaylist(20)
        whole.etag = "a"
        let store = makeStore(), id = try await add(store)
        service.channels[0]["name"] = "EVENT"
        service.channels.append(["stream_id": 99, "name": "C9 HD", "epg_channel_id": "C9"])
        await store.refresh(id)
        XCTAssertEqual(title(store, id, 99), "Whole 9 1")
        await store.refreshGuide(id)
        XCTAssertEqual(whole.sent, 1, "It hasn't changed, and has everything")
        whole.answer = Self.guide((1...21).map { ("c\($0)", "Whole \($0)") })
        whole.etag = "b"
        service.channels.append(["stream_id": 21, "name": "C21", "epg_channel_id": "c21"])
        await store.refreshGuide(id)
        XCTAssertEqual(whole.sent, 2)
        XCTAssertEqual(title(store, id, 21), "Whole 21 1")
    }

    /// Without a whole guide, or with one that's no use, rows are asked for one
    /// by one, and nothing is said to be wrong.
    func testServicesWithoutAWholeGuide() async throws {
        service.whole = whole
        for answer in [StandInGuides.Answer.problem(.unreachable), .problem(.refused), .data(Data("<html>".utf8)), .data(Self.guide([("elsewhere", "No")]))] {
            whole.next = answer
            saved = [:]
            let store = makeStore(), id = try await add(store), row = "broadcast.\(id).1"
            store.guide.show([row])
            try await wait("the row") { self.title(store, id, 1) == "Tides Tonight" }
            whole.next = answer
            await store.refreshGuide(id)
            XCTAssertNil(store.refreshState(of: id)?.guideProblem)
            XCTAssertEqual(title(store, id, 1), "Tides Tonight")
            store.guide.stop()
        }
        // One that stops half-way is used for what it has.
        whole.answer = Self.guide([("one", "Whole")]).dropLast(40)
        saved = [:]
        let store = makeStore(), id = try await add(store)
        XCTAssertEqual(title(store, id, 1), "Whole 1")
    }

    /// The playlist's own whole guide still comes before one that was added.
    func testItsOwnComesBeforeAnExternalOne() async throws {
        service.whole = whole
        whole.answer = Self.guide([("one", "Own")], hours: 3)
        let store = makeStore(), id = try await add(store)
        whole.answer = Self.guide([("one", "Added"), ("x", "Added")], names: [("x", "Lantern")], hours: 6)
        try await store.addExternalGuide("http://epg.example/guide", to: id)
        let titles = store.guide.programmes("broadcast.\(id).1", from: now, to: now + 4 * 3600).map { $0.isFiller ? "·" : $0.title.title }
        XCTAssertEqual(titles, ["Own 1", "Own 2", "Added 3", "Added 4"])
        XCTAssertEqual(title(store, id, 4), "Added 1")
        // It has ended there, so the service is asked for what follows.
        XCTAssertEqual(whole.asked.map(\.path), ["/xmltv.php", "/guide"])
        XCTAssertEqual(whole.automatic.last, false)
    }

    // MARK: On screen

    private func makeFeed(_ store: LivePlaylistStore, _ id: String) -> (LivePlaylistGuideFeed, UIWindow) {
        let feed = LivePlaylistGuideFeed(metrics: .television, mirrored: false, store: store)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 700))
        feed.canvas.frame = window.bounds
        window.addSubview(feed.canvas)
        window.isHidden = false
        store.choose(.playlist(id: id))
        feed.show(.playlist(id: id), at: now)
        feed.canvas.layoutIfNeeded()
        return (feed, window)
    }

    /// The row someone is on, by where it is on the screen.
    private func top(_ feed: LivePlaylistGuideFeed, _ id: String) -> CGFloat? {
        feed.list.index(of: id).map { CGFloat($0) * feed.canvas.guide.rowHeight - feed.canvas.offset.y }
    }

    func testARefreshMovesNothingOnScreen() async throws {
        bigPlaylist(200)
        let store = makeStore(), id = try await add(store), (feed, window) = makeFeed(store, id)
        defer { window.isHidden = true }
        let channel = { (stream: Int) in "broadcast.\(id).\(stream)" }
        feed.canvas.setOffset(CGPoint(x: 0, y: 50 * feed.canvas.guide.rowHeight), animated: false)
        feed.canvas.setFocus(.channel(channel(53), row: 52), animated: false)
        let before = top(feed, channel(53))

        // Two events at the top, one channel gone from above and one renamed.
        service.channels.insert(contentsOf: [["stream_id": 901, "name": "EVENT 1"], ["stream_id": 902, "name": "EVENT 2"], ["stream_id": 903, "name": "EVENT 3"]], at: 0)
        service.channels.remove(at: 20)
        service.channels[54]["name"] = "EVENT | Harbour v Gulls"
        await store.refresh(id)
        try await wait("the list") { feed.list.count == 202 }
        XCTAssertEqual(feed.list.index(of: channel(53)), 54)
        XCTAssertEqual(top(feed, channel(53)), before)
        XCTAssertEqual(feed.list[54].name, "EVENT | Harbour v Gulls")
        XCTAssertEqual(feed.followed(.channel(channel(53), row: 52)), .channel(channel(53), row: 54))
        XCTAssertEqual(feed.canvas.currentProgramme(channel(53))?.title.title, "Whole 53 1")

        // It goes, and the next one is in its place.
        feed.canvas.setFocus(feed.followed(.channel(channel(53), row: 52)), animated: false)
        service.channels.removeSubrange(54...55)
        service.channels.insert(["stream_id": 904, "name": "EVENT 4"], at: 0)
        await store.refresh(id)
        try await wait("the list") { feed.list.count == 201 }
        XCTAssertEqual(feed.followed(.channel(channel(53), row: 54)).row, 55)
        XCTAssertEqual(feed.list[55].id, channel(55))
        XCTAssertEqual(top(feed, channel(55)), before)
        XCTAssertNil(feed.list.index(of: channel(53)))
        feed.stop()
    }

    func testAListThatArrivesWhileMovingWaits() async throws {
        bigPlaylist(200)
        let store = makeStore(), id = try await add(store), (feed, window) = makeFeed(store, id)
        defer { window.isHidden = true }
        let height = feed.canvas.guide.rowHeight
        feed.canvas.setOffset(CGPoint(x: 0, y: 30 * height), animated: false, isMoving: true)
        service.channels.insert(["stream_id": 901, "name": "EVENT 1"], at: 0)
        service.channels[34]["name"] = "Renamed"
        await store.refresh(id)
        for row in 31..<36 {
            feed.canvas.setOffset(CGPoint(x: 0, y: CGFloat(row) * height), animated: false, isMoving: true)
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(feed.list.count, 200)
        XCTAssertEqual(feed.canvas.currentProgramme("broadcast.\(id).40")?.title.title, "Whole 40 1", "Rows are filled while it moves")
        feed.canvas.setOffset(CGPoint(x: 0, y: 35 * height), animated: false, isMoving: false)
        try await wait("the list") { feed.list.count == 201 }
        XCTAssertEqual(feed.canvas.offset.y, 36 * height, "The same channel is at the top")
        XCTAssertEqual(feed.list[34].name, "Renamed")
        feed.stop()
    }

    // MARK: Logos

    func testLogosAreReadAheadOfTheScroll() {
        func rows(_ from: Int, _ to: Int, after: TimeInterval = 0.125, landing: Range<Int>? = nil, count: Int = 1000) -> [Int]? {
            var reach = LiveLogoReach()
            _ = reach.rows(onScreen: from..<(from + 10), y: CGFloat(from) * 50, rowHeight: 50, count: count, at: 5)
            reach.landing = landing
            return reach.rows(onScreen: to..<(to + 10), y: CGFloat(to) * 50, rowHeight: 50, count: count, at: 5 + after)
        }
        // Two rows in an eighth of a second: four more will have gone by.
        XCTAssertEqual(rows(100, 102), Array(106..<136))
        XCTAssertEqual(rows(102, 100), Array((76..<106).reversed()))
        XCTAssertEqual(rows(4, 2), Array((0..<8).reversed()))
        XCTAssertEqual(rows(985, 988), Array(993..<1000))
        // Too soon to look again, or at rest.
        XCTAssertNil(rows(100, 101, after: 0.02))
        XCTAssertEqual(rows(100, 100), Array(100..<110))
        // Going by too fast to be seen, only where it will stop matters.
        XCTAssertEqual(rows(100, 200), [])
        XCTAssertEqual(rows(100, 200, landing: 400..<410), Array(400..<410))
        XCTAssertEqual(rows(100, 102, landing: 996..<1020)?.prefix(5), [996, 997, 998, 999, 106])
        var reach = LiveLogoReach()
        XCTAssertNil(reach.rows(onScreen: 0..<0, y: 0, rowHeight: 50, count: 0, at: 1))
    }

    /// The guide's rows have their logos as they come in, and the ones that
    /// were passed by are given up.
    func testLogosArriveBeforeTheirRows() async throws {
        LiveChannelLogos.forgetAll()
        bigPlaylist(300)
        for place in service.channels.indices { service.channels[place]["stream_icon"] = "http://logos.example/\(place).png" }
        let store = makeStore(), id = try await add(store), shelf = LogoShelf()
        let feed = LivePlaylistGuideFeed(metrics: .television, mirrored: false, store: store, logos: LiveChannelLogos(read: { try await shelf.read($0) }))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 700))
        defer { window.isHidden = true }
        feed.canvas.frame = window.bounds
        window.addSubview(feed.canvas)
        window.isHidden = false
        feed.show(.playlist(id: id), at: now)
        feed.canvas.layoutIfNeeded()
        let height = feed.canvas.guide.rowHeight
        for step in 1...60 {
            feed.canvas.setOffset(CGPoint(x: 0, y: CGFloat(step) * height / 2), animated: false, isMoving: true)
            XCTAssertLessThanOrEqual(feed.canvas.logos.load.reading, LiveChannelLogos.atOnce)
            try await Task.sleep(for: .milliseconds(30))
        }
        let below = feed.canvas.rowsOnScreen.upperBound
        XCTAssertTrue(shelf.asked.contains(below + 2), "The next ones are read before they're on screen")
        XCTAssertFalse(shelf.wasOnMain)
        // A leap past hundreds asks for none of them.
        let before = shelf.asked.count
        feed.canvas.setOffset(CGPoint(x: 0, y: 200 * height), animated: false, isMoving: true)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertLessThan(shelf.asked.count, before + LiveChannelLogos.atOnce * 2)
        feed.canvas.setOffset(CGPoint(x: 0, y: 200 * height), animated: false)
        try await wait("the logos at rest") { shelf.asked.contains(200) && feed.canvas.logos.load.reading == 0 }
        feed.stop()
        LiveChannelLogos.forgetAll()
    }

    /// Not read yet is one thing, and nothing in it another.
    func testAChannelWithNoGuideIsntOneThatIsntReadYet() async throws {
        let store = makeStore(), id = try await add(store), (feed, window) = makeFeed(store, id)
        defer { window.isHidden = true }
        XCTAssertEqual(store.guide.knowledge("broadcast.\(id).1"), .unread)
        XCTAssertEqual(feed.canvas.data(at: 0)?.state, .reading)
        service.guide = #"{"epg_listings":[]}"#
        try await wait("Lantern, which says it has none") { feed.canvas.data(at: 3)?.state == .listed }
        try await wait("the answer") { feed.canvas.data(at: 1)?.state == .listed }
        XCTAssertEqual(store.guide.knowledge("broadcast.\(id).2"), .read)
        feed.stop()
    }
}

private final class LogoShelf: @unchecked Sendable {
    private let lock = NSLock()
    private var places: Set<Int> = []
    private var isMain = false
    var asked: Set<Int> { lock.withLock { places } }
    var wasOnMain: Bool { lock.withLock { isMain } }

    func read(_ url: URL) async throws -> Data {
        lock.withLock {
            places.insert(Int(url.deletingPathExtension().lastPathComponent) ?? -1)
            if pthread_main_np() != 0 { isMain = true }
        }
        try await Task.sleep(for: .milliseconds(10))
        return UIGraphicsImageRenderer(size: CGSize(width: 30, height: 20)).pngData { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 4, y: 4, width: 20, height: 10))
        }
    }
}

/// Holds a stand-in's answers until it's opened.
private final class Gate: @unchecked Sendable {
    private let condition = NSCondition()
    private var isOpen = false, arrived = 0

    var isReached: Bool {
        condition.lock()
        defer { condition.unlock() }
        return arrived > 0
    }

    func wait() {
        condition.lock()
        arrived += 1
        while !isOpen { condition.wait() }
        condition.unlock()
    }

    func open() {
        condition.lock()
        isOpen = true
        condition.broadcast()
        condition.unlock()
    }
}
