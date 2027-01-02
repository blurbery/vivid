import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// What Search's Live tab finds: channels by their names, and what's on them
/// now and later by their guides and by the events in their names.
@MainActor
final class LiveSearchTests: XCTestCase {
    private var folder: URL!
    private var service: StandInXtream!
    private var whole: StandInGuides!
    private var saved: Data?
    private var passwords: [String: String] = [:]
    /// 31 December 2026, 7:30 pm in New York.
    private var now = Date(timeIntervalSince1970: 1_798_763_400)

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LiveSearchTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        whole = StandInGuides(folder)
        service = StandInXtream()
        service.whole = whole
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func makeStore() -> LivePlaylistStore {
        LivePlaylistStore(environment: LivePlaylistEnvironment(
            scope: { LiveScope(server: "server", profile: "one") }, now: { [weak self] in self?.now ?? Date() }, client: service.client,
            disk: LivePlaylistDiskCache(folder: folder.appendingPathComponent("lists")), load: { [weak self] _ in self?.saved },
            save: { [weak self] data, _ in self?.saved = data }, password: { [weak self] in self?.passwords[$0] },
            savePassword: { [weak self] password, id in
                self?.passwords[id] = password
                return true
            }, removePassword: { [weak self] in self?.passwords[$0] = nil }, guides: whole.downloader, guidePatience: .milliseconds(30)
        ))
    }

    private func add(_ store: LivePlaylistStore) async throws -> String {
        let id = try await store.add(.init(address: "http://tv.example", username: "harbour", password: "tide-4417")).id
        try await wait("the guide") { store.refreshState(of: id)?.running == nil }
        return id
    }

    private func wait(_ what: String, line: UInt = #line, for condition: () -> Bool) async throws {
        // A whole service's guide takes a slow machine a while.
        for _ in 0..<4_000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Still waiting for \(what)", line: line)
    }

    /// Programmes by the guide's channel and minutes from now.
    private func guide(_ programmes: [(channel: String, start: Int, end: Int, title: String)], names: [(String, String)] = []) -> Data {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "yyyyMMddHHmmss Z"
        func stamp(_ minutes: Int) -> String { format.string(from: now.addingTimeInterval(Double(minutes) * 60)) }
        return Data(("<tv>" + names.map { "<channel id=\"\($0.0)\"><display-name>\($0.1)</display-name></channel>" }.joined() + programmes.map {
            "<programme start=\"\(stamp($0.start))\" stop=\"\(stamp($0.end))\" channel=\"\($0.channel)\"><title>\($0.title)</title></programme>"
        }.joined() + "</tv>").utf8)
    }

    private func words(_ showings: [LiveShowing]) -> [String] { showings.map { "\($0.channel.name): \($0.title)" } }

    func testWhatsOnAndWhatsToComeInTheGuide() async throws {
        whole.answer = guide([
            ("one", -90, -30, "Night Ferry"), ("one", -30, 30, "Night Ferry"), ("one", 30, 90, "News"), ("one", 300, 360, "Night Ferry"),
            ("lan", 0, 60, "The Night Ferry"), ("lan", 60, 120, "Ferry Night Special"), ("gull", -10, 50, "Café Society")
        ], names: [("lan", "Lantern"), ("gull", "Gull")])
        let store = makeStore(), id = try await add(store)
        var finds = await store.find("night ferry")
        XCTAssertEqual(words(finds.onNow), ["Harbour One: Night Ferry", "Lantern: The Night Ferry"], "What starts with it first, and nothing that's over")
        XCTAssertEqual(words(finds.upcoming), ["Lantern: Ferry Night Special", "Harbour One: Night Ferry"], "The soonest first")
        XCTAssertEqual([finds.onNowCount, finds.upcomingCount, finds.channelCount], [2, 2, 0])
        XCTAssertEqual(finds.upcoming.last?.start, now.addingTimeInterval(300 * 60))
        XCTAssertEqual(finds.onNow.first?.end, now.addingTimeInterval(30 * 60))
        // Accents don't matter, and neither do a few letters of a word.
        finds = await store.find("cafe soc")
        XCTAssertEqual(words(finds.onNow), ["Gull: Café Society"])
        finds = await store.find("n")
        XCTAssertTrue(finds.onNow.isEmpty && finds.upcoming.isEmpty, "One letter is in everything")
        XCTAssertFalse(finds.channels.isEmpty)
        // A hidden channel is nowhere, and neither is a hidden category's.
        store.hideChannel("broadcast.\(id).1")
        store.hideCategory("3", in: id)
        finds = await store.find("night ferry")
        XCTAssertTrue(finds.isEmpty)
        let plain = await store.search("night ferry")
        XCTAssertEqual(plain, [], "Names only, as it was")
    }

    /// Live shows an added guide only where the playlist's own says nothing.
    func testAnAddedGuideFillsInWhereThePlaylistsOwnSaysNothing() async throws {
        whole.answer = guide([("one", -30, 30, "Evening Report")])
        let store = makeStore(), id = try await add(store)
        whole.answer = guide([("one", -30, 30, "Evening Extra"), ("one", 60, 90, "Evening Extra"), ("two", -5, 25, "Evening Extra")], names: [("two", "Harbour Two")])
        try await store.addExternalGuide("http://epg.example/guide", to: id)
        let finds = await store.find("evening")
        XCTAssertEqual(words(finds.onNow), ["Harbour One: Evening Report", "Harbour Two: Evening Extra"])
        XCTAssertEqual(words(finds.upcoming), ["Harbour One: Evening Extra"])
    }

    /// Playlists name a channel for the event that's on it. It's found as the
    /// event, and not as a channel too.
    func testEventsInChannelsNames() async throws {
        service.channels[0]["name"] = "Arena 01: Ironbark v Saltmarsh @ 31 Dec 07:00 PM ET"
        service.channels[1]["name"] = "Arena 02: Harbour v Ironbark @ 31 Dec 09:30 PM ET"
        service.channels[3]["name"] = "Ironbark TV"
        let store = makeStore(), id = try await add(store)
        var finds = await store.find("ironbark")
        XCTAssertEqual(finds.channels.map(\.name), ["Ironbark TV"])
        XCTAssertEqual(finds.channelCount, 1)
        XCTAssertEqual(finds.onNow.map(\.title), ["Ironbark v Saltmarsh"])
        XCTAssertEqual(finds.onNow.first?.channelName, "Arena 01")
        XCTAssertEqual(finds.upcoming.map(\.title), ["Harbour v Ironbark"])
        XCTAssertEqual([finds.onNowCount, finds.upcomingCount], [1, 1])
        XCTAssertTrue(finds.onNow.allSatisfy(\.isEvent))
        // The channel's own name still finds the channel.
        finds = await store.find("arena 01")
        XCTAssertEqual(finds.channels.map(\.streamID), [1])
        XCTAssertTrue(finds.onNow.isEmpty)
        _ = id
    }

    /// Live shows the event in a channel's name in place of its guide, so what
    /// the guide says isn't found, whether the event itself is or not.
    func testAGuideUnderAnEventIsntFound() async throws {
        service.channels[0]["name"] = "Arena 01: Ironbark v Saltmarsh @ 31 Dec 07:00 PM ET"
        whole.answer = guide([("one", -30, 30, "Night Ferry"), ("one", 60, 120, "Night Ferry"), ("lan", -30, 30, "Night Ferry")], names: [("lan", "Lantern")])
        let store = makeStore()
        _ = try await add(store)
        var finds = await store.find("night ferry")
        XCTAssertEqual(words(finds.onNow), ["Lantern: Night Ferry"])
        XCTAssertEqual([finds.onNowCount, finds.upcomingCount], [1, 0])
        finds = await store.find("ironbark")
        XCTAssertEqual(finds.onNow.map(\.title), ["Ironbark v Saltmarsh"])
    }

    /// Every match is looked at before a heading is cut short: hundreds of
    /// events can't hide a channel that isn't one.
    func testManyEventsLeaveTheChannelsTheirPlace() async throws {
        service.channels = (1...300).map { ["stream_id": $0, "name": "Arena \($0): Ironbark v Tide \($0) @ 31 Dec 0\($0 % 2 == 0 ? 7 : 9):00 PM ET", "category_id": "2"] }
            + [["stream_id": 900, "name": "The Ironbark Channel", "category_id": "2"]]
        let store = makeStore()
        _ = try await add(store)
        let finds = await store.find("ironbark")
        XCTAssertEqual(finds.channels.map(\.streamID), [900])
        XCTAssertEqual([finds.channelCount, finds.onNowCount, finds.upcomingCount], [1, 150, 150])
        XCTAssertEqual(finds.onNow.count, 150)
    }

    func testOnlyANameWithATimeIsReadForAnEvent() {
        for name in ["EPL 02: Albion 19:30 Wanderers 30/12", "Arena 1: A v B @ 7PM", "Arena 1: A v B @ 7 pm ET", "A (2026-12-31 19:00:00)", "LIVE EVENT 01: 8\u{00A0}pm Harbour Slam"] {
            XCTAssertTrue(LiveEventReader.saysATime(name), name)
        }
        for name in ["UK: Harbour One", "Channel 4 HD", "Arena 01: NO EVENT", "24/7 | Ferry", "Radio 101 - Harbour", ""] {
            XCTAssertFalse(LiveEventReader.saysATime(name), name)
        }
    }

    /// As far ahead as a guide is kept.
    func testAProgrammeThreeDaysOffIsFound() async throws {
        whole.answer = guide([("one", -30, 30, "News"), ("one", 70 * 60, 71 * 60, "Night Ferry")])
        let store = makeStore()
        _ = try await add(store)
        let finds = await store.find("night ferry")
        XCTAssertEqual(words(finds.upcoming), ["Harbour One: Night Ferry"])
    }

    /// An added guide's programme that the playlist's own only covers the start
    /// of is found for the rest of it, as Live shows it.
    func testTheRestOfAProgrammeInAnAddedGuideIsFound() async throws {
        whole.answer = guide([("one", -30, -20, "Evening Report"), ("one", 300, 360, "News")])
        let store = makeStore(), id = try await add(store)
        whole.answer = guide([("one", -30, 30, "Evening Extra")])
        try await store.addExternalGuide("http://epg.example/guide", to: id)
        let finds = await store.find("evening")
        XCTAssertEqual(words(finds.onNow), ["Harbour One: Evening Extra"])
        XCTAssertEqual(finds.onNow.first?.start, now.addingTimeInterval(-20 * 60))
    }

    /// It runs on to what the added guide has next, as it does in Live.
    func testAShortGapBetweenTwoGuidesIsStillOn() async throws {
        whole.answer = guide([("one", -60, -2, "Evening Report"), ("one", 300, 360, "News")])
        let store = makeStore(), id = try await add(store)
        whole.answer = guide([("one", 2, 60, "Night Ferry")])
        try await store.addExternalGuide("http://epg.example/guide", to: id)
        let finds = await store.find("evening report")
        XCTAssertEqual(words(finds.onNow), ["Harbour One: Evening Report"])
        XCTAssertEqual(finds.onNow.first?.end, now.addingTimeInterval(2 * 60))
    }

    /// Left open, each goes to its own heading as time passes.
    func testHeadingsFollowTheClock() async throws {
        whole.answer = guide([("one", -60, 0, "Night Ferry"), ("lan", 1, 60, "Night Ferry")], names: [("lan", "Lantern")])
        now -= 1
        let store = makeStore()
        _ = try await add(store)
        let model = LiveSearchModel(store: store, pause: .milliseconds(1))
        model.search("night ferry")
        try await wait("the search") { model.found == "night ferry" }
        XCTAssertEqual(words(model.finds.onNow), ["Harbour One: Night Ferry"])
        XCTAssertEqual(words(model.finds.upcoming), ["Lantern: Night Ferry"])
        now += 62
        try await wait("the next look") { words(model.finds.onNow) == ["Lantern: Night Ferry"] }
        XCTAssertTrue(model.finds.upcoming.isEmpty)
        model.disappeared()
    }

    func testAChannelIsFoundByEitherOfItsNames() async throws {
        let store = makeStore(), id = try await add(store)
        XCTAssertTrue(store.rename(try XCTUnwrap(store.renaming(channel: "broadcast.\(id).5")), to: "Harbour Lights"))
        var found = await store.search("harbour")
        XCTAssertEqual(found.map(\.streamID), [1, 2, 5])
        found = await store.search("lights")
        XCTAssertEqual(found.map(\.streamID), [5])
        found = await store.search("tide")
        XCTAssertEqual(found.map(\.streamID), [5])
        XCTAssertEqual(found.first.flatMap(store.categoryName(of:)), "UK| Sport")
    }

    /// The same thing on several channels is there once before any is twice.
    func testTheBestFew() {
        func showing(_ stream: Int, _ title: String, _ minutes: Double = 0) -> LiveShowing {
            LiveShowing(channel: LiveBroadcast(playlistID: "p", streamID: stream, name: "\(stream)"), title: title, start: now + minutes * 60)
        }
        let all = [showing(1, "Match"), showing(2, "match"), showing(3, "Match"), showing(4, "Match", 30), showing(5, "News")]
        XCTAssertEqual(LiveShowing.best(all, 3).map(\.channel.streamID), [1, 4, 5])
        XCTAssertEqual(LiveShowing.best(all, 4).map(\.channel.streamID), [1, 2, 4, 5], "Room for more, in their own order")
        XCTAssertEqual(LiveShowing.best(all, 9), all)
    }

    func testTheTabKeepsWhatItHasUntilThereIsMore() async throws {
        let store = makeStore()
        _ = try await add(store)
        let model = LiveSearchModel(store: store, pause: .milliseconds(1))
        model.search("harb")
        try await wait("the channels") { model.found == "harb" }
        XCTAssertEqual(model.finds.channels.map(\.name), ["Harbour One", "Harbour Two"])
        XCTAssertTrue(model.isOpen(.channels), "It's the only section")
        model.search("zzz")
        XCTAssertEqual(model.finds.channels.count, 2, "Nothing blinks between two letters")
        try await wait("nothing") { model.found == "zzz" }
        XCTAssertTrue(model.finds.isEmpty)
        model.search("  ")
        XCTAssertEqual(model.found, "")
    }

    /// A whole service's worth: 28,000 channels and 84,000 programmes, each on
    /// four of them.
    func testALargeGuideIsSearchedQuickly() async throws {
        let count = 7_000
        service.channels = (0..<28_000).map { ["stream_id": $0 + 1, "name": "Channel \($0)", "category_id": "2", "epg_channel_id": "c\($0 % count)"] }
        whole.answer = guide((0..<count).flatMap { channel in (0..<12).map { (channel: "c\(channel)", start: $0 * 30 - 15, end: $0 * 30 + 15, title: "Show \((channel * 7 + $0) % 20_000)") } })
        let store = makeStore()
        _ = try await add(store)
        _ = await store.find("show 1")
        let clock = ContinuousClock(), began = clock.now
        let finds = await store.find("show 12")
        let took = clock.now - began
        XCTAssertGreaterThan(finds.upcomingCount, 1_000)
        XCTAssertEqual(finds.upcoming.count, 200)
        // Debug code on a busy Mac. A release build takes a fraction of it.
        XCTAssertLessThan(took, .seconds(2))
        print("LiveSearch: \(took) for \(finds.onNowCount + finds.upcomingCount) programmes")
    }
}
