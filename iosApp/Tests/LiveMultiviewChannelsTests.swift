import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The channels multiview offers, over a stand-in service: which categories
/// there are, the order of the cards and what they say as time passes.
@MainActor
final class LiveMultiviewChannelsTests: XCTestCase {
    private typealias Kind = LiveMultiviewChannels.Category.Kind

    private var service: StandInXtream!
    private var store: LivePlaylistStore!
    private var now = Date()
    private var library: [LiveChannel] = []

    /// 31 December 2026, 8:12 pm in GMT.
    private static let evening = Date(timeIntervalSince1970: 1_798_747_920)

    override func setUp() async throws {
        now = Self.evening
        service = StandInXtream()
        service.guide = #"{"epg_listings":[]}"#
        service.groups = """
        [{"category_id":"1","category_name":"Sport Events"},{"category_id":"2","category_name":"General"},\
        {"category_id":"3","category_name":"Nothing Here"},{"category_id":"4","category_name":"News"}]
        """
        service.channels = [
            Self.channel(1, "Breakwater 01: Ferntree v Bluegum @ 31 Dec 01:00 PM UTC", "1"),
            Self.channel(2, "Hoops 09: NO EVENT", "1"),
            Self.channel(3, "Breakwater 08: Juniper v Sandstone @ 31 Dec 08:30 PM UTC", "1"),
            Self.channel(4, "##### LATER #####", "1"),
            Self.channel(5, "Lantern Sport", "1"),
            Self.channel(6, "Breakwater 03: Ironbark v Saltmarsh @ 31 Dec 07:30 PM UTC", "1"),
            Self.channel(7, "Hoops 06: Tideline v Lowood @ 31 Dec 07:00 PM UTC", "1"),
            Self.channel(8, "Harbour One", "2"),
            Self.channel(9, "Pitwall 01: The Headland 200 @ 31 Dec 08:00 PM UTC", "2"),
            Self.channel(10, "Saltmarsh News", "4")
        ]
        let saved = Saved()
        store = LivePlaylistStore(environment: LivePlaylistEnvironment(
            scope: { LiveScope(server: "server", profile: "one") }, now: { [weak self] in self?.now ?? Date() }, client: service.client,
            disk: LivePlaylistDiskCache(folder: nil), load: { _ in saved.data }, save: { data, _ in saved.data = data },
            password: { saved.passwords[$0] },
            savePassword: { password, id in
                saved.passwords[id] = password
                return true
            },
            removePassword: { saved.passwords[$0] = nil }, library: { [weak self] in self?.library ?? [] }
        ))
    }

    @MainActor
    private final class Saved {
        var data: Data?
        var passwords: [String: String] = [:]
    }

    private static func channel(_ id: Int, _ name: String, _ group: String) -> [String: Any] { ["stream_id": id, "name": name, "category_id": group] }

    private func add() async throws -> LivePlaylist {
        try await store.add(LivePlaylistForm(address: "http://tv.example:8080", username: "harbour", password: "tide-4417"), name: "Sunrise")
    }

    private func group(_ id: String, in playlist: LivePlaylist) -> LiveSection { .group(playlistID: playlist.id, groupID: id) }

    // MARK: Categories

    func testCategoriesAreTheSidebarsWithLiveNowFirst() async throws {
        let playlist = try await add()
        store.choose(.playlist(id: playlist.id))
        store.pinCategory("4", in: playlist.id)
        let channels = LiveMultiviewChannels(store: store, at: now)
        XCTAssertEqual(channels.categories.map(\.title), [LiveMultiviewText.liveNow, String(localized: "Favourites"), "News", "Sunrise", "Sport Events", "General"],
                       "Without My Channels, or the category with nothing in it")
        XCTAssertEqual(channels.categories.first?.kind, .liveNow)

        store.hideCategory("2", in: playlist.id)
        channels.tick(at: now)
        XCTAssertFalse(channels.categories.contains { $0.title == "General" })
    }

    func testItOpensOnTheCategoryTheViewerIsIn() async throws {
        let playlist = try await add()
        store.choose(group("1", in: playlist))
        XCTAssertEqual(LiveMultiviewChannels(store: store, at: now).chosen, .section(group("1", in: playlist)))
        store.choose(.library)
        XCTAssertEqual(LiveMultiviewChannels(store: store, at: now).chosen, .liveNow, "The viewer's own channels aren't here")
    }

    func testACategoryThatGoesLeavesLiveNow() async throws {
        let playlist = try await add()
        store.choose(.playlist(id: playlist.id))
        let channels = LiveMultiviewChannels(store: store, at: now)
        channels.choose(.section(group("2", in: playlist)), at: now)
        XCTAssertEqual(channels.cards.map(\.name), ["Pitwall 01", "Harbour One"])
        store.hideCategory("2", in: playlist.id)
        channels.tick(at: now)
        XCTAssertEqual(channels.chosen, .liveNow)
        XCTAssertEqual(channels.cards.map(\.name), ["Breakwater 03", "Hoops 06"], "A hidden category's aren't live now either")
    }

    // MARK: Cards

    /// A card says the viewer's own name, with the event still the playlist's.
    func testCardsGoByTheViewersNames() async throws {
        let playlist = try await add(), section = group("1", in: playlist), id = "broadcast.\(playlist.id).6"
        store.choose(section)
        let channels = LiveMultiviewChannels(store: store, at: now)
        let before = try XCTUnwrap(channels.cards.first { $0.id == id })
        XCTAssertEqual(before.name, "Breakwater 03")
        XCTAssertTrue(store.rename(try XCTUnwrap(store.renaming(channel: id)), to: "Footy Night"))
        XCTAssertTrue(store.rename(try XCTUnwrap(store.renaming(section)), to: "Match Night"))
        channels.tick(at: now)
        XCTAssertTrue(channels.categories.contains { $0.title == "Match Night" })
        channels.show([id], at: now)
        let after = try XCTUnwrap(channels.cards.first { $0.id == id })
        XCTAssertEqual(after.name, "Footy Night")
        XCTAssertEqual([after.title, after.note], [before.title, before.note])
        XCTAssertTrue(after.isLive)
        XCTAssertEqual(after.channel, before.channel)
    }

    func testLiveOnesComeFirstAndEmptyOnesLast() async throws {
        let playlist = try await add()
        store.choose(group("1", in: playlist))
        let channels = LiveMultiviewChannels(store: store, at: now)
        XCTAssertEqual(channels.cards.map(\.name), ["Breakwater 03", "Hoops 06", "Lantern Sport", "Breakwater 08", "Breakwater 01", "Hoops 09"], "And no heading")
        XCTAssertEqual(channels.cards.map(\.isLive), [true, true, false, false, false, false])
        XCTAssertEqual(channels.cards.map(\.isDim), [false, false, false, false, true, true])
        XCTAssertEqual(channels.cards.map(\.title), ["Ironbark v Saltmarsh", "Tideline v Lowood", nil, "Juniper v Sandstone", "Ferntree v Bluegum", LiveEventText.none])
        XCTAssertEqual(channels.cards.map(\.note), [nil, nil, nil, LiveGuideText.time(now.addingTimeInterval(18 * 60)), LiveEventText.ended, nil])
    }

    func testLiveNowHasWhatsLiveEverywhereAndNothingElse() async throws {
        _ = try await add()
        let channels = LiveMultiviewChannels(store: store, at: now)
        channels.choose(.liveNow, at: now)
        XCTAssertEqual(channels.cards.map(\.name), ["Breakwater 03", "Hoops 06", "Pitwall 01"])
        XCTAssertTrue(channels.cards.allSatisfy(\.isLive))
    }

    func testFavouritesLeaveOutTheViewersOwnChannels() async throws {
        let playlist = try await add()
        let own = LiveChannel(source: .series(id: "9"), sourceName: "Night Ferry", seed: 1, anchor: Self.evening)
        library = [own]
        let sport = try XCTUnwrap(store.broadcasts(in: .playlist(id: playlist.id)).first { $0.name == "Lantern Sport" })
        store.setFavourite(own.id, true)
        store.setFavourite(sport.id, true)
        let channels = LiveMultiviewChannels(store: store, at: now)
        channels.choose(.section(.favourites), at: now)
        XCTAssertEqual(channels.cards.map(\.id), [sport.id])
    }

    func testTimePassesWithoutMovingTheCards() async throws {
        let playlist = try await add()
        store.choose(group("1", in: playlist))
        let channels = LiveMultiviewChannels(store: store, at: now), order = channels.cards.map(\.id)
        channels.show(Array(order.prefix(5)), at: now)
        now = now.addingTimeInterval(30 * 60)
        channels.tick(at: now)
        XCTAssertEqual(channels.cards.map(\.id), order)
        XCTAssertTrue(channels.cards[3].isLive, "It has started")
        XCTAssertNil(channels.cards[3].note)
        now = now.addingTimeInterval(8 * 3600)
        channels.tick(at: now)
        XCTAssertEqual(channels.cards.map(\.id), order)
        XCTAssertEqual(channels.cards[0].note, LiveEventText.ended)
        XCTAssertTrue(channels.cards[0].isDim)
        channels.choose(channels.chosen, at: now)
        XCTAssertEqual(channels.cards.first?.name, "Lantern Sport", "Opened again, the row is in order again")
    }

    func testACardOnScreenSaysWhatItsGuideHas() async throws {
        let title = Data("Evening Report".utf8).base64EncodedString(), start = Int(Self.evening.timeIntervalSince1970) - 600
        service.guide = #"{"epg_listings":[{"title":"\#(title)","start_timestamp":"\#(start)","stop_timestamp":"\#(start + 3600)"}]}"#
        let playlist = try await add()
        store.choose(group("4", in: playlist))
        let channels = LiveMultiviewChannels(store: store, at: now)
        XCTAssertEqual(channels.cards.map(\.title), [nil])
        channels.show(channels.cards.map(\.id), at: now)
        for _ in 0..<500 where channels.cards.first?.title == nil {
            try await Task.sleep(for: .milliseconds(10))
            channels.tick(at: now)
        }
        XCTAssertEqual(channels.cards.first?.title, "Evening Report")
        XCTAssertEqual(channels.cards.first?.name, "Saltmarsh News")
        channels.stop()
    }

    func testAChannelThatsHiddenGoesAndTheRestStay() async throws {
        let playlist = try await add()
        store.choose(group("1", in: playlist))
        let channels = LiveMultiviewChannels(store: store, at: now), before = channels.cards
        store.hideChannel(before[1].id)
        channels.tick(at: now)
        XCTAssertEqual(channels.cards.map(\.id), before.map(\.id).filter { $0 != before[1].id })
    }

    // MARK: Names looked through quickly

    /// What's passed over in a hurry has to be something the reader passes
    /// over as well.
    func testNoEventIsPassedOver() {
        let names = [
            "Harbour AU 01: Albion v Harbour @ 31 Dec 07:00 PM ET", "LIVE EVENT 01 - Six Kings Slam", "LIVE EVENT 02  -  8pm Harbour Slam", "FA Cup 04 |", "TIDE SE 04 :",
            "EPL02: Albion 19:30 Wanderers 30/12", "EFL 04| Wanderers 15:00 Albion (CH) 19/09", "Tide 01: NO EVENT", "EPL 02 UK: Albion 19:30 Wanderers 30/12"
        ]
        for name in names {
            XCTAssertNotNil(LiveEventReader(now: Self.evening).read(name), name)
            XCTAssertTrue(LiveMultiviewChannels.mayBeEvent(name), name)
            if LiveEventReader(now: Self.evening).read(name)?.start != nil { XCTAssertTrue(LiveMultiviewChannels.maySayATime(name), name) }
        }
        for name in ["UK| Harbour One", "Lantern Sport 2", "US: Saltmarsh News HD", ""] { XCTAssertFalse(LiveMultiviewChannels.mayBeEvent(name), name) }
        for name in ["Tide 01: NO EVENT", "Tide 24/7: Programme Two", "Tide 01: Camp"] { XCTAssertFalse(LiveMultiviewChannels.maySayATime(name), name) }
    }

    // MARK: Words

    func testWhyNothingCanBeAdded() {
        XCTAssertEqual(LiveMultiviewText.line(.four), "Remove one to add another.")
        XCTAssertEqual(LiveMultiviewText.line(.playlist(1)), "This playlist allows one stream at a time.")
        XCTAssertEqual(LiveMultiviewText.line(.playlist(2)), "This playlist allows 2 streams at a time.")
        #if os(tvOS)
        XCTAssertEqual(LiveMultiviewText.line(.device(2)), "This Apple TV can show 2 at a time.")
        #endif
        for reason in [LiveMultiviewTile.Reason.wontLoad, .refused, .eased] {
            XCTAssertFalse(LiveMultiviewText.words(reason).why.isEmpty)
            XCTAssertEqual(LiveMultiviewText.words(reason).action, String(localized: "Try Again"))
        }
    }

    func testAPictureSaysWhatItIs() {
        let words = LiveMultiviewText.Words(name: "Breakwater 03", title: "Ironbark v Saltmarsh", isLive: true)
        XCTAssertEqual(words.spoken, "Breakwater 03, Ironbark v Saltmarsh, live")
        XCTAssertEqual(LiveMultiviewText.place(0, of: 4, isHeard: true), "Large picture, playing sound")
        XCTAssertEqual(LiveMultiviewText.place(1, of: 4, isHeard: false), "Small picture 1 of 3")
        XCTAssertEqual(LiveMultiviewText.added("Pitwall 01", 3, of: 4), "Pitwall 01 added, 3 of 4")
        let channel = LiveBroadcast(playlistID: "p", streamID: 1, name: "Lantern Sport", groupID: nil, logoURL: nil)
        XCTAssertEqual(LiveMultiviewText.Words(channel, nil), .init(name: nil, title: "Lantern Sport"))
    }
}
