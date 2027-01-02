#if os(tvOS)
import SwiftUI
import XCTest
@testable import VividTV

/// The guide in Apple TV's live player: where it opens, where the remote may
/// go, what a press does, and that it keeps away from multiview.
@MainActor
final class TVLivePlayerGuideTests: XCTestCase {
    private typealias Stop = TVLivePlayerGuideModel.Stop

    private final class Saved {
        var data: Data?
        var passwords: [String: String] = [:]
    }

    private var service: StandInXtream!
    private var store: LivePlaylistStore!
    private var playlist: LivePlaylist!
    private var playback: LiveBroadcastPlayback!

    override func setUp() async throws {
        let saved = Saved()
        service = StandInXtream()
        service.guide = #"{"epg_listings":[]}"#
        service.groups = #"[{"category_id":"1","category_name":"General"},{"category_id":"2","category_name":"News"}]"#
        service.channels = [(1, "Harbour One", "1"), (2, "Harbour Two", "1"), (3, "Kestrel Nature", "1"), (4, "Saltmarsh News", "2"), (5, "Harbour News", "2")]
            .map { ["stream_id": $0.0, "name": $0.1, "category_id": $0.2] as [String: Any] }
        store = LivePlaylistStore(environment: LivePlaylistEnvironment(
            scope: { LiveScope(server: "server", profile: "one") }, client: service.client, disk: LivePlaylistDiskCache(folder: nil),
            load: { _ in saved.data }, save: { data, _ in saved.data = data }, password: { saved.passwords[$0] },
            savePassword: { password, id in
                saved.passwords[id] = password
                return true
            },
            removePassword: { saved.passwords[$0] = nil }))
        playlist = try await store.add(LivePlaylistForm(address: "http://tv.example:8080", username: "harbour", password: "tide-4417"))
        let own = LivePlayback(timetable: .init(channels: { [] }, on: { _, _ in nil }, after: { _ in nil }, couldNotPlay: { _ in })) { PlayerViewModel() }
        playback = LiveBroadcastPlayback(feed: .init(
            streams: { _ in
                try? await Task.sleep(for: .seconds(60))
                return []
            },
            programme: { _, _ in nil }
        ), own: { own }) { $0.controller.setMuted(true) }
    }

    override func tearDown() async throws {
        playback.stop()
        playback = nil
        store = nil
        service = nil
    }

    /// A playlist with more channels than a row takes: 1,050 in one category
    /// and three in another.
    private func addLongPlaylist() async throws -> LivePlaylist {
        service.channels = (100..<1_153).map { ["stream_id": $0, "name": "Lantern \($0)", "category_id": $0 < 1_150 ? "1" : "2"] as [String: Any] }
        return try await store.add(LivePlaylistForm(address: "http://long.example:8080", username: "harbour", password: "tide-4417"))
    }

    private func channel(_ number: Int) throws -> LiveBroadcast {
        try XCTUnwrap(store.broadcasts(in: .playlist(id: playlist.id)).first { $0.streamID == number })
    }

    private func kind(_ group: String) -> TVLivePlayerGuideModel.Kind { .section(.group(playlistID: playlist.id, groupID: group)) }

    private func openFullScreen(_ number: Int) async throws {
        playback.press(try channel(number))
        playback.press(try channel(number))
        for _ in 0..<300 where playback.phase != .fullScreen { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(playback.phase, .fullScreen)
    }

    private func openGuide() -> TVLivePlayerGuideModel {
        playback.openGuide()
        let model = TVLivePlayerGuideModel(playback: playback, store: store)
        model.say = { _ in }
        model.appeared()
        return model
    }

    func testItOpensOnTheChannelThatsOnWhicheverCategoryTheLivePageIsIn() async throws {
        store.choose(.group(playlistID: playlist.id, groupID: "1"))
        try await openFullScreen(5)
        let model = openGuide()
        defer { model.disappeared() }
        XCTAssertTrue(playback.showsGuide)
        XCTAssertEqual(model.channels.chosen, kind("2"))
        XCTAssertEqual(model.current, .card(try channel(5).id))
    }

    func testUpGoesByTheCategoriesToThePictureWhichCloses() async throws {
        store.choose(.group(playlistID: playlist.id, groupID: "1"))
        try await openFullScreen(2)
        let model = openGuide()
        defer { model.disappeared() }
        XCTAssertTrue(model.canTake(.card(try channel(3).id)))
        XCTAssertTrue(model.canTake(.category(kind("1"))))
        XCTAssertFalse(model.canTake(.category(kind("2"))), "Only the one that's shown, whatever is straight above")
        XCTAssertFalse(model.canTake(.picture))

        model.focused(.category(kind("1")))
        XCTAssertTrue(model.canTake(.category(kind("2"))))
        XCTAssertTrue(model.canTake(.card(try channel(2).id)), "The card that was left")
        XCTAssertFalse(model.canTake(.card(try channel(1).id)))
        XCTAssertTrue(playback.showsGuide)
        model.focused(.picture)
        XCTAssertFalse(playback.showsGuide)
        XCTAssertEqual(playback.channelID, try channel(2).id)
    }

    func testDownBeforeTheCardsHaveFollowedTakesTheNewOnes() async throws {
        store.choose(.group(playlistID: playlist.id, groupID: "1"))
        try await openFullScreen(1)
        let model = openGuide()
        defer { model.disappeared() }
        model.focused(.category(kind("1")))
        model.focused(.category(kind("2")))
        XCTAssertEqual(model.channels.chosen, kind("1"), "They follow once the remote rests")
        model.focused(.card(try channel(1).id))
        XCTAssertEqual(model.channels.chosen, kind("2"))
        XCTAssertEqual(model.current, .card(try XCTUnwrap(model.channels.cards.first).id))
    }

    func testAPressChangesTheChannelAndAnotherFillsTheScreen() async throws {
        store.choose(.group(playlistID: playlist.id, groupID: "1"))
        try await openFullScreen(1)
        let model = openGuide(), player = playback.player
        defer { model.disappeared() }
        let card = try XCTUnwrap(model.channels.cards.first { $0.channel.streamID == 3 })
        model.focused(.card(card.id))
        XCTAssertEqual(playback.channelID, try channel(1).id, "Going past one plays nothing")
        model.press(card)
        XCTAssertEqual(playback.channelID, card.id)
        XCTAssertTrue(playback.player === player, "One player and one stream")
        XCTAssertTrue(playback.showsGuide)
        XCTAssertEqual(playback.phase, .fullScreen)
        model.press(card)
        XCTAssertFalse(playback.showsGuide)
        XCTAssertEqual(playback.channelID, card.id)
    }

    func testTheChannelThatsOnIsInSightInALongPlaylist() async throws {
        playlist = try await addLongPlaylist()
        store.choose(.playlist(id: playlist.id))
        try await openFullScreen(1_152)
        let short = openGuide()
        XCTAssertEqual(short.channels.chosen, kind("2"), "The whole playlist has more than the row takes")
        XCTAssertEqual(short.current, .card(try channel(1_152).id))
        short.disappeared()
        playback.stop()

        try await openFullScreen(1_149)
        let long = openGuide()
        defer { long.disappeared() }
        for _ in 0..<300 where long.list.cards.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        long.cardsChanged()
        XCTAssertEqual(long.list.cards.first?.id, try channel(1_149).id, "Every category it's in is as long")
        XCTAssertEqual(long.current, .card(try channel(1_149).id))
    }

    func testCardsThatComeLateNeverTakeTheRemoteFromAViewerWhoWentOn() async throws {
        try await openFullScreen(1)
        let model = openGuide()
        defer { model.disappeared() }
        model.press(.liveNow)
        XCTAssertTrue(model.list.cards.isEmpty, "Nothing is live")
        XCTAssertEqual(model.current, .category(.liveNow))
        model.focused(.category(kind("2")))
        for _ in 0..<100 where model.channels.chosen != kind("2") { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.list.cards.isEmpty)
        model.cardsChanged()
        XCTAssertEqual(model.current, .category(kind("2")))
    }

    func testACardFromAnotherAccountPlaysNothing() async throws {
        store.choose(.group(playlistID: playlist.id, groupID: "1"))
        try await openFullScreen(1)
        let model = openGuide()
        defer { model.disappeared() }
        var card = try XCTUnwrap(model.list.cards.first { $0.channel.streamID == 3 })
        card.channel = LiveBroadcast(playlistID: playlist.id, streamID: 3, name: "What the old account had there")
        model.press(card)
        XCTAssertEqual(playback.channelID, try channel(1).id)
    }

    func testItNeverOpensBesideMultiview() async throws {
        try XCTSkipIf(LiveMultiview.deviceLimit == nil, "This Apple TV has no multiview")
        try await openFullScreen(1)
        playback.openMultiview(adding: try channel(4))
        XCTAssertFalse(playback.offersGuide)
        playback.openGuide()
        XCTAssertFalse(playback.showsGuide)
        try XCTUnwrap(playback.multiview).openFullScreen(try channel(1).id)
        playback.openGuide()
        XCTAssertFalse(playback.showsGuide, "Nor at the full screen that goes back to the pictures")
        XCTAssertEqual(playback.multiview?.tiles.count, 2)
    }

    func testStoppingTakesItAway() async throws {
        try await openFullScreen(1)
        playback.openGuide()
        XCTAssertTrue(playback.showsGuide)
        playback.stop()
        XCTAssertFalse(playback.showsGuide)
    }

    func testOnlyAClearSwipeDownCounts() {
        func opens(_ steps: [CGPoint]) -> Int {
            var swipe = TVLivePlayerGuideSwipe()
            return steps.count { swipe.move(by: $0) }
        }
        let down = Array(repeating: CGPoint(x: 5, y: 80), count: 12)
        XCTAssertEqual(opens(down), 1, "And once, however far it goes on")
        XCTAssertEqual(opens([CGPoint(x: 10, y: 60), CGPoint(x: -20, y: -40), CGPoint(x: 5, y: 90)]), 0, "A thumb that's resting")
        XCTAssertEqual(opens(Array(repeating: CGPoint(x: 80, y: 60), count: 12)), 0, "Sideways")
        XCTAssertEqual(opens(Array(repeating: CGPoint(x: 0, y: -80), count: 12)), 0, "Up")
    }

    func testThePictureIsWideAndClearOfTheChannels() {
        let place = TVLivePlayerGuide.place(in: CGSize(width: 1920, height: 1080))
        XCTAssertEqual(place.frame.width / place.frame.height, 16 / 9, accuracy: 0.001)
        XCTAssertEqual(place.frame.midX, 960)
        XCTAssertLessThan(place.frame.maxY, 640)
    }
}
#endif
