import MediaPlayer
import SwiftUI
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Several of the playlists' channels at once, on real engines and a loopback
/// server that counts the streams it has open. What the accounts allow, that a
/// swap asks for nothing, and that one picture going never takes anything from
/// the others.
@MainActor
final class LiveMultiviewTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        try XCTSkipIf((LiveMultiview.deviceLimit ?? 0) < 4, "This device isn't given four pictures")
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    // MARK: Fixtures

    /// The Live page with a stand-in for each playlist, by its ID.
    @MainActor
    private final class Room {
        let server: StreamServer
        private(set) var playback: LiveBroadcastPlayback!
        private(set) var players: [LiveBroadcastPlayer] = []
        /// Whose each playlist is, and how many streams that account says it
        /// may have.
        var accounts = ["list": "harbour", "twin": "harbour", "other": "island"]
        var allowances: [String: Int] = [:]
        var unlisted: Set<String> = []
        /// The channels whose service has nothing but HLS.
        var onlyHLS: Set<Int> = []
        var viewer = "ann"
        var multiview: LiveMultiview { get throws { try XCTUnwrap(playback.multiview) } }

        init(_ test: XCTestCase) async throws {
            server = try StreamServer(clip: "v3_h264_aac")
            let base = try await server.start()
            var quick = LiveBroadcastPlayer.Patience()
            quick.opening = [0.1, 0.1, 0.1]
            quick.reconnecting = [0.1, 0.1, 0.1]
            quick.busy = [0.1, 0.1, 0.1, 0.1, 0.1]
            quick.settling = 0.02
            quick.stalePause = 0.3
            let own = LivePlayback(timetable: .init(channels: { [] }, on: { _, _ in nil }, after: { _ in nil }, couldNotPlay: { _ in }))
            playback = LiveBroadcastPlayback(
                feed: .init(
                    streams: { [unowned self] in [base.appendingPathComponent("live/harbour/pass/\($0.streamID).\(self.onlyHLS.contains($0.streamID) ? "m3u8" : "ts")")] },
                    account: { [unowned self] in self.accounts[$0.playlistID].map { [$0] } },
                    allowance: { [unowned self] in self.allowances[$0.playlistID] },
                    programme: { _, _ in nil },
                    viewer: { [unowned self] in [self.viewer] },
                    isListed: { [unowned self] in !self.unlisted.contains($0.playlistID) }
                ),
                patience: quick, own: { own }
            ) { [unowned self] player in
                player.controller.setMuted(true)
                self.players.append(player)
            }
            playback.asksWhoIsWatching = { false }
            let window = UIWindow(windowScene: try await TestWindowScene.connected())
            window.rootViewController = UIHostingController(rootView: LiveBroadcastHost(playback: playback) {
                Color.black.overlay(alignment: .topLeading) {
                    Color.clear.frame(width: 320, height: 180).livePreviewSlot(cornerRadius: 12)
                }
            }.environment(AppRouter()))
            window.isHidden = false
            test.addTeardownBlock { @MainActor in
                self.playback.stop()
                window.isHidden = true
                window.rootViewController = nil
                await VividMPVPlayer.retiredStreamsClosed(within: 5)
                self.server.stop()
                self.playback = nil
                self.players = []
            }
        }

        func state(_ channel: LiveBroadcast) -> LiveMultiviewTile.State? { playback.multiview?.tile(channel.id)?.state }
        func player(_ channel: LiveBroadcast) -> LiveBroadcastPlayer? { playback.multiview?.tile(channel.id)?.player }
    }

    private func channel(_ number: Int, in list: String = "list") -> LiveBroadcast {
        LiveBroadcast(playlistID: list, streamID: number, name: "Channel \(number)")
    }

    private func settle(_ what: String, within seconds: Double = 12, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), what)
        if !condition() { throw CancellationError() }
    }

    /// Multiview over full screen, with these on, the first the large one.
    private func show(_ channels: [LiveBroadcast], in room: Room) async throws {
        room.playback.press(channels[0])
        try await settle("a picture") { room.playback.hasPicture }
        room.playback.expand()
        try await settle("full screen") { room.playback.phase == .fullScreen }
        room.playback.openMultiview()
        XCTAssertEqual(try room.multiview.stage, .choosing)
        for channel in channels.dropFirst() { XCTAssertTrue(try room.multiview.add(channel)) }
        try await settle("all of them play") { channels.allSatisfy { room.state($0) == .playing } }
        try await stand(still: room)
    }

    /// The roles change once the pictures stop moving.
    private func stand(still room: Room) async throws {
        try await settle("they stand still") {
            guard let tiles = room.playback.multiview?.tiles else { return true }
            return tiles.first?.player?.isSmall != true && tiles.dropFirst().allSatisfy { $0.player?.isSmall != false }
        }
    }

    // MARK: Nothing for those who don't use it

    func testOrdinaryViewingMakesOnePlayerAndNoMultiview() async throws {
        let room = try await Room(self)
        room.playback.press(channel(1))
        try await settle("a picture") { room.playback.hasPicture }
        room.playback.expand()
        try await settle("full screen") { room.playback.phase == .fullScreen }
        room.playback.press(channel(2))
        room.playback.returnToPreview()
        try await settle("back") { room.playback.phase == .preview && room.playback.hasPicture }
        XCTAssertNil(room.playback.multiview)
        XCTAssertEqual(room.players.count, 1)
        XCTAssertEqual(room.players[0].role, .alone)
        XCTAssertFalse(room.players[0].controller.engine.isBesideOthers)
        XCTAssertFalse(room.players[0].controller.engine.isSilenced)
    }

    // MARK: The swap

    func testASwapAsksForNothingAndKeepsEveryLoad() async throws {
        let room = try await Room(self)
        let one = channel(1), two = channel(2), three = channel(3)
        try await show([one, two, three], in: room)
        let multiview = try room.multiview
        XCTAssertEqual(room.server.nowOpen, 3)
        XCTAssertEqual(multiview.heardID, one.id)
        let asked = room.server.opened, loads = room.players.map(\.controller.activeLoadEpoch)
        let surfaces = room.players.map { $0.controller.engine.surface.superview }

        multiview.makeLarge(three.id)
        XCTAssertEqual(multiview.tiles.map(\.id), [three.id, two.id, one.id], "they change places, and nothing else moves")
        XCTAssertTrue(room.playback.player === room.player(three), "the page goes by the large one at once")
        XCTAssertEqual(room.playback.channelID, three.id)
        XCTAssertEqual(multiview.heardID, three.id)
        XCTAssertTrue(room.player(one)?.controller.engine.isSilenced == true)
        XCTAssertFalse(room.player(three)?.controller.engine.isSilenced == true)
        // And straight back again, part-way.
        try await Task.sleep(for: .milliseconds(150))
        multiview.makeLarge(one.id)
        XCTAssertEqual(multiview.tiles.map(\.id), [one.id, two.id, three.id])
        try await stand(still: room)
        multiview.makeLarge(two.id)
        try await stand(still: room)

        XCTAssertEqual(room.server.opened, asked)
        XCTAssertEqual(room.players.map(\.controller.activeLoadEpoch), loads)
        XCTAssertTrue(room.players.allSatisfy { $0.hasPicture && !$0.isPaused })
        for (player, before) in zip(room.players, surfaces) {
            XCTAssertNotNil(before)
            XCTAssertTrue(player.controller.engine.surface.superview === before, "the engine's view never changes hands")
        }
        XCTAssertEqual(room.player(two)?.role, .large(canPause: false))
        XCTAssertEqual(room.player(one)?.role, .beside)
    }

    /// The layout changes where they are and nothing else, and where they're
    /// even a press only moves the sound.
    func testTheLayoutChangesWithoutALoadAndEvenOnesStayPut() async throws {
        let room = try await Room(self)
        let one = channel(1), two = channel(2), three = channel(3)
        try await show([one, two, three], in: room)
        let multiview = try room.multiview, screen = LiveMultiviewLayout.Room(size: CGSize(width: 1920, height: 1080))
        let asked = room.server.opened, loads = room.players.map(\.controller.activeLoadEpoch)
        func places() -> [String: CGRect] {
            Dictionary(uniqueKeysWithValues: zip(multiview.shown.map(\.id), multiview.places(in: screen).map(\.frame)))
        }

        multiview.hear(two.id)
        multiview.setStyle(.even)
        XCTAssertEqual(multiview.shown.map(\.id), [one.id, two.id, three.id])
        XCTAssertEqual(multiview.large?.id, two.id, "the page goes by the one that's heard")
        XCTAssertTrue(room.playback.player === room.player(two))
        try await stand(still: room)

        let even = places()
        multiview.makeLarge(three.id)
        XCTAssertEqual(multiview.heardID, three.id)
        XCTAssertEqual(room.playback.channelID, three.id)
        XCTAssertEqual(places(), even, "nothing moves")
        try await stand(still: room)
        multiview.hear(one.id)
        XCTAssertEqual(room.playback.channelID, one.id)
        XCTAssertEqual(places(), even)
        multiview.putChannelsAway()
        try await stand(still: room)
        let watching = places()
        multiview.openFullScreen(three.id)
        XCTAssertEqual(places()[three.id]?.size, screen.size)
        try await settle("full screen") { room.player(three)?.role == .large(canPause: true) }
        multiview.returnToPictures()
        // A screen with a list under the pictures brings that back by itself.
        try await settle("it goes back to its own place") { places() == watching }
        try await stand(still: room)

        multiview.setStyle(.large)
        XCTAssertEqual(multiview.shown.first?.id, three.id, "the one that's heard is the large one")
        try await stand(still: room)
        XCTAssertEqual(room.server.opened, asked)
        XCTAssertEqual(room.players.map(\.controller.activeLoadEpoch), loads)
        XCTAssertTrue(room.players.allSatisfy { $0.hasPicture && !$0.isPaused })

        multiview.setStyle(.even)
        multiview.remove(two.id)
        XCTAssertEqual(multiview.shown.map(\.id), [one.id, three.id])
        XCTAssertEqual(multiview.heardID, three.id)
    }

    /// On Apple TV the others have no output, as HomePods play whichever
    /// opened last.
    func testOnlyOneIsHeardAtItsOutput() async throws {
        let room = try await Room(self)
        let one = channel(1), two = channel(2)
        try await show([one, two], in: room)
        #if os(tvOS)
        let property = "current-ao", silent = "null", heard = "avfoundation"
        #else
        let property = "ao-mute", silent = "yes", heard = "no"
        #endif
        func read(_ channel: LiveBroadcast) async throws -> String? {
            let core = try XCTUnwrap(room.player(channel)?.controller.engine.surface.core)
            return try? await withCheckedThrowingContinuation { continuation in
                core.getPropertyAsync(property) { continuation.resume(with: $0) }
            }
        }
        func waitFor(_ channel: LiveBroadcast, _ wanted: String) async throws {
            let deadline = Date().addingTimeInterval(8)
            var found = try await read(channel)
            while found != wanted, Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
                found = try await read(channel)
            }
            XCTAssertEqual(found, wanted, channel.name)
        }
        try await waitFor(one, heard)
        try await waitFor(two, silent)
        let time = try XCTUnwrap(room.player(two)?.controller.engine).currentTime
        try await settle("the silent one plays on") { (room.player(two)?.controller.engine.currentTime ?? 0) > time + 1 }
        try room.multiview.hear(two.id)
        XCTAssertEqual(try room.multiview.tiles.first?.id, one.id, "hearing one moves nothing")
        try await waitFor(one, silent)
        try await waitFor(two, heard)
        try room.multiview.openFullScreen(one.id)
        XCTAssertEqual(try room.multiview.heardID, one.id, "full screen gives the sound back")
        try await waitFor(two, silent)
        try await waitFor(one, heard)
    }

    // MARK: What accounts allow

    func testAFullAccountAddsNothingAndAnotherCan() async throws {
        let room = try await Room(self)
        room.allowances = ["list": 2, "twin": 2]
        try await show([channel(1), channel(2)], in: room)
        let multiview = try room.multiview
        XCTAssertNil(multiview.limit, "the screen itself has room")
        XCTAssertEqual(multiview.limit(adding: channel(3)), .playlist(2))
        XCTAssertEqual(multiview.limit(adding: channel(3, in: "twin")), .playlist(2), "two playlists on one account are one account")
        XCTAssertFalse(multiview.add(channel(3)))
        XCTAssertNil(multiview.limit(adding: channel(1)), "it's on")
        XCTAssertTrue(multiview.add(channel(4, in: "other")))
        try await settle("the other account's") { room.state(self.channel(4, in: "other")) == .playing }
        XCTAssertTrue(multiview.add(channel(5, in: "other")))
        XCTAssertEqual(multiview.limit, .four)
        XCTAssertFalse(multiview.add(channel(6, in: "other")))
        XCTAssertFalse(room.server.opened.contains("3.ts"))
        XCTAssertFalse(room.server.opened.contains("6.ts"))
    }

    func testAOneStreamAccountStillOpensAndSaysWhy() async throws {
        let room = try await Room(self)
        room.allowances = ["list": 1]
        try await show([channel(1)], in: room)
        XCTAssertTrue(room.playback.offersMultiview)
        XCTAssertEqual(try room.multiview.limit(adding: channel(2)), .playlist(1))
    }

    /// The place of one that goes is free at once, and its stream has closed
    /// before the next opens.
    func testReplacingAtTheLimitNeverHasOneTooMany() async throws {
        let room = try await Room(self)
        room.allowances = ["list": 2]
        try await show([channel(1), channel(2)], in: room)
        let multiview = try room.multiview
        multiview.remove(channel(2).id)
        XCTAssertNil(multiview.limit(adding: channel(3)))
        XCTAssertTrue(multiview.add(channel(3)))
        try await settle("the new one") { room.state(self.channel(3)) == .playing }
        XCTAssertEqual(room.server.mostOpen, 2)
        XCTAssertEqual(room.server.opened, ["1.ts", "2.ts", "3.ts"])
    }

    func testARefusalClosesNothingElse() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        let multiview = try room.multiview
        let loads = room.players.map(\.controller.activeLoadEpoch)
        room.server.refusals = Array(repeating: 458, count: 20)
        XCTAssertTrue(multiview.add(channel(3)))
        try await settle("it says so") { room.state(self.channel(3)) == .closed(.refused) }
        XCTAssertEqual(room.server.opened.filter { $0 == "3.ts" }.count, 3, "asked once, and twice more")
        XCTAssertEqual(Array(room.players.prefix(2)).map(\.controller.activeLoadEpoch), loads)
        XCTAssertEqual(room.state(channel(1)), .playing)
        XCTAssertEqual(room.state(channel(2)), .playing)
        XCTAssertEqual(multiview.tiles.count, 3, "its place stays")
        XCTAssertEqual(multiview.limit(adding: channel(4)), .inUse)
        XCTAssertNil(multiview.limit(adding: channel(4, in: "other")))

        room.server.refusals = []
        multiview.tryAgain(channel(3).id)
        try await settle("once more") { room.state(self.channel(3)) == .playing }
        XCTAssertNil(multiview.limit(adding: channel(4)))
    }

    /// Some services end the stream that's on for the one that has just opened.
    func testAServiceThatCutsOffTheOlderStreamLosesTheNewer() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        room.server.drop("1.ts")
        try await settle("the newer one goes") { room.state(self.channel(2)) == .closed(.refused) }
        try await settle("the older one is back") { room.state(self.channel(1)) == .playing }
        XCTAssertEqual(try room.multiview.limit(adding: channel(3)), .playlist(1), "and that's what the account allows")
    }

    // MARK: One of them going

    func testClosingASmallOneLeavesTheOthersAndWhatTheyShareAlone() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2), channel(3)], in: room)
        let multiview = try room.multiview
        let first = room.players[0]
        XCTAssertTrue(first.controller.engine.debugOwnsAudioSession)
        XCTAssertFalse(room.players[1].controller.engine.debugOwnsAudioSession)
        multiview.remove(channel(2).id)
        XCTAssertEqual(multiview.tiles.map(\.id), [channel(1).id, channel(3).id])
        try await settle("its stream has closed") { room.server.nowOpen == 2 }
        await VividMPVPlayer.retiredStreamsClosed(within: 5)
        XCTAssertTrue(first.controller.engine.debugOwnsAudioSession, "the session isn't given back")
        XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Channel 1")
        XCTAssertEqual(room.server.opened.count, 3)
        XCTAssertFalse(first.isPaused)
    }

    func testTheSmallOneTakesTheLargeOnesPlaceAndWhatItLookedAfter() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        let multiview = try room.multiview
        room.players[0].sleepTimer.start(minutes: 15)
        multiview.remove(channel(1).id)
        XCTAssertEqual(room.playback.channelID, channel(2).id)
        XCTAssertEqual(multiview.heardID, channel(2).id)
        XCTAssertTrue(room.players[1].sleepTimer.isActive, "the sleep timer goes with the large one")
        try await settle("the old one has closed") { room.server.nowOpen == 1 && room.players[0].isClosed }
        XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Channel 2")
        multiview.remove(channel(2).id)
        XCTAssertEqual(multiview.tiles.count, 1, "the last one stays")
        // One on its own is the ordinary full screen.
        multiview.putChannelsAway()
        XCTAssertNil(room.playback.multiview)
        XCTAssertEqual(room.playback.phase, .fullScreen)
        XCTAssertEqual(room.players[1].role, .alone)
        XCTAssertTrue(room.players[1].controller.engine.debugOwnsAudioSession, "the one that's left gives the session back")
        XCTAssertEqual(room.server.opened, ["1.ts", "2.ts"])
    }

    func testAPlaylistThatGoesTakesOnlyItsSmallOnes() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2, in: "other"), channel(3)], in: room)
        room.unlisted = ["other"]
        XCTAssertTrue(room.playback.hasPicturesWithoutPlaylist)
        room.playback.removePicturesWithoutPlaylist()
        XCTAssertEqual(try room.multiview.tiles.map(\.id), [channel(1).id, channel(3).id])
    }

    /// The same number on another account is another channel.
    func testAPlaylistOnAnotherAccountTakesItsSmallOnes() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2, in: "other"), channel(3)], in: room)
        XCTAssertFalse(room.playback.hasPicturesWithoutPlaylist)
        room.accounts["other"] = "mainland"
        XCTAssertTrue(room.playback.hasPicturesWithoutPlaylist)
        room.playback.removePicturesWithoutPlaylist()
        XCTAssertEqual(try room.multiview.tiles.map(\.id), [channel(1).id, channel(3).id])
    }

    /// Two that are on their way out still have their streams, whatever room
    /// the account has on paper.
    func testReplacingSeveralAtOnceNeverHasOneTooMany() async throws {
        let room = try await Room(self)
        room.allowances = ["list": 3]
        try await show([channel(1), channel(2), channel(3)], in: room)
        let multiview = try room.multiview
        multiview.remove(channel(2).id)
        multiview.remove(channel(3).id)
        XCTAssertTrue(multiview.add(channel(4)))
        try await settle("the new one") { room.state(self.channel(4)) == .playing }
        XCTAssertEqual(room.server.mostOpen, 3)
    }

    /// The one that's playing takes the large one's place, and one that failed
    /// isn't asked for again beside it.
    func testRemovingTheLargeOnePutsOneThatPlaysInItsPlace() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2), channel(3)], in: room)
        let multiview = try room.multiview
        for large in [2, 3, 1] { multiview.makeLarge(channel(large).id) }
        XCTAssertEqual(multiview.tiles.map(\.id), [channel(1).id, channel(3).id, channel(2).id])
        try await stand(still: room)
        // One that stops sooner is taken for one its service cut off for the
        // last that opened.
        try await Task.sleep(for: .seconds(LiveStreamLedger.cutOff + 0.5))
        room.server.refusals = Array(repeating: 404, count: 20)
        room.server.drop("3.ts")
        try await settle("it gives up") { if case .closed = room.state(self.channel(3)) { true } else { false } }
        XCTAssertEqual(room.state(channel(2)), .playing)
        room.server.refusals = []
        let asked = room.server.opened.count
        multiview.remove(channel(1).id)
        XCTAssertEqual(multiview.tiles.map(\.id), [channel(2).id, channel(3).id])
        XCTAssertEqual(room.playback.channelID, channel(2).id)
        try await settle("the old one has closed") { room.players[0].isClosed }
        XCTAssertEqual(room.server.opened.count, asked, "nothing is opened for it")
    }

    func testOneThatFailsGivesTheSoundBack() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        let multiview = try room.multiview
        multiview.hear(channel(2).id)
        room.server.refusals = Array(repeating: 404, count: 20)
        room.server.drop("2.ts")
        try await settle("it gives up") { if case .closed = room.state(self.channel(2)) { true } else { false } }
        XCTAssertEqual(multiview.heardID, channel(1).id)
        XCTAssertFalse(room.player(channel(1))?.controller.engine.isSilenced == true)
    }

    func testAMemoryWarningClosesTheNewestSmallOneFirst() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2), channel(3)], in: room)
        let multiview = try room.multiview
        multiview.care.closesAtFirstWarning = false
        // The newest is the large one now, so the one before it goes.
        multiview.makeLarge(channel(3).id)
        try await stand(still: room)
        multiview.memoryIsShort()
        XCTAssertEqual(room.state(channel(2)), .playing, "the first only cuts what they hold")
        multiview.memoryIsShort()
        XCTAssertEqual(room.state(channel(2)), .closed(.eased))
        XCTAssertEqual(room.state(channel(1)), .playing)
        XCTAssertEqual(room.state(channel(3)), .playing)
        multiview.memoryIsShort()
        XCTAssertEqual(room.state(channel(1)), .closed(.eased))
        multiview.memoryIsShort()
        XCTAssertEqual(room.state(channel(3)), .playing, "never the large one")
        XCTAssertEqual(multiview.tiles.count, 3, "their places stay")
        multiview.remove(channel(1).id)
        multiview.remove(channel(2).id)
        XCTAssertNil(multiview.limit, "and can be tried again")
    }

    /// The 2nd generation Apple TV 4K may be closed before a second one.
    func testATightDeviceClosesOneAtTheFirstWarning() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2), channel(3)], in: room)
        let multiview = try room.multiview
        multiview.care.closesAtFirstWarning = true
        multiview.memoryIsShort()
        XCTAssertEqual(room.state(channel(3)), .closed(.eased))
        XCTAssertEqual(room.state(channel(2)), .playing)
        multiview.memoryIsShort()
        multiview.memoryIsShort()
        XCTAssertEqual(room.state(channel(1)), .playing, "never the large one")
    }

    /// They open one at a time, as when Vivid is back from the background.
    func testAMemoryWarningStopsTheOnesStillWaitingToOpen() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2), channel(3)], in: room)
        let multiview = try room.multiview
        multiview.care.closesAtFirstWarning = true
        multiview.leftApp()
        multiview.memoryIsShort()
        multiview.cameBack()
        multiview.memoryIsShort()
        XCTAssertEqual(room.state(channel(2)), .closed(.eased))
        XCTAssertEqual(room.state(channel(3)), .closed(.eased))
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(room.state(channel(2)), .closed(.eased), "its turn never comes")
        XCTAssertEqual(room.state(channel(1)), .playing)
        multiview.tryAgain(channel(2).id)
        XCTAssertNotEqual(room.state(channel(2)), .closed(.eased), "until the viewer asks")
    }

    // MARK: Leaving and coming back

    func testLeavingTheAppClosesTheSmallOnesAndTheyComeBack() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2), channel(3)], in: room)
        room.playback.leftApp()
        XCTAssertNil(room.player(channel(2)))
        XCTAssertNil(room.player(channel(3)))
        // Apple TV plays nothing outside Vivid, so there the large one goes too.
        #if os(tvOS)
        let playsOn = false
        #else
        let playsOn = PlayerSettings.shared.backgroundPlaybackEnabled
        #endif
        try await settle("the streams have closed") { room.server.nowOpen == (playsOn ? 1 : 0) }
        room.playback.returnedToApp()
        try await settle("all back") { [1, 2, 3].allSatisfy { room.state(self.channel($0)) == .playing } }
        XCTAssertEqual(try room.multiview.tiles.map(\.id), [1, 2, 3].map { channel($0).id })
        // The large one is first. The small ones are asked for together, so
        // either can reach the service before the other.
        let opened = room.server.opened, back = Array(opened.dropFirst(3))
        XCTAssertEqual(opened.first, "1.ts")
        XCTAssertEqual(opened.prefix(3).sorted(), ["1.ts", "2.ts", "3.ts"])
        XCTAssertEqual(back.first == "1.ts", !playsOn)
        XCTAssertEqual(back.sorted(), (playsOn ? [] : ["1.ts"]) + ["2.ts", "3.ts"])
    }

    /// From a channel's menu on the page: the one that's playing is large, the
    /// chosen one small, and the last set stays away.
    func testAChannelAddedFromThePageStartsANewPair() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        room.playback.leaveMultiview()
        try await settle("the page") { room.playback.phase == .preview }
        room.playback.openMultiview(adding: channel(3))
        XCTAssertEqual(try room.multiview.tiles.map(\.id), [channel(1).id, channel(3).id])
        #if os(tvOS)
        XCTAssertEqual(try room.multiview.stage, .watching, "There's nothing left to choose")
        #endif
        try await settle("both") { [1, 3].allSatisfy { room.state(self.channel($0)) == .playing } && room.playback.phase == .fullScreen }
        XCTAssertEqual(room.server.opened, ["1.ts", "2.ts", "3.ts"])
    }

    func testThePageHasTheLargeOneAndBackBringsTheOthers() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        try room.multiview.putChannelsAway()
        XCTAssertEqual(try room.multiview.stage, .watching)
        try room.multiview.makeLarge(channel(2).id)
        room.playback.leaveMultiview()
        try await settle("the page") { room.playback.phase == .preview }
        XCTAssertNil(room.playback.multiview)
        XCTAssertEqual(room.playback.channelID, channel(2).id)
        XCTAssertTrue(room.playback.hasPicture, "it played on")
        XCTAssertEqual(room.players[1].role, .alone)
        try await settle("the other has closed") { room.server.nowOpen == 1 }

        room.playback.expand()
        XCTAssertEqual(try room.multiview.stage, .watching)
        XCTAssertEqual(try room.multiview.tiles.map(\.id), [channel(2).id, channel(1).id])
        try await settle("both") { room.state(self.channel(1)) == .playing && room.playback.phase == .fullScreen }
        XCTAssertEqual(room.server.opened, ["1.ts", "2.ts", "1.ts"])

        // Another channel, and there's nothing to bring back.
        room.playback.leaveMultiview()
        try await settle("the page") { room.playback.phase == .preview }
        room.playback.press(channel(5))
        room.playback.expand()
        XCTAssertNil(room.playback.multiview)
    }

    /// Back to Guide keeps the set and its layout. Close Multiview stops them
    /// all and keeps nothing.
    func testClosingMultiviewBringsNothingBack() async throws {
        let room = try await Room(self)
        let one = channel(1), two = channel(2), three = channel(3)
        try await show([one, two, three], in: room)
        try room.multiview.setStyle(.even)
        try room.multiview.makeLarge(two.id)
        try await stand(still: room)
        room.playback.leaveMultiview()
        try await settle("the page") { room.playback.phase == .preview }
        XCTAssertEqual(room.playback.channelID, two.id)
        room.playback.expand()
        XCTAssertEqual(try room.multiview.style, .even)
        XCTAssertEqual(try room.multiview.shown.map(\.id), [one.id, two.id, three.id], "each in its own place")
        try await settle("all of them") { [one, two, three].allSatisfy { room.state($0) == .playing } && room.playback.phase == .fullScreen }

        room.playback.closeMultiview()
        XCTAssertEqual(room.playback.phase, .idle)
        XCTAssertNil(room.playback.multiview)
        XCTAssertNil(room.playback.player)
        XCTAssertTrue(room.players.allSatisfy(\.isClosed))
        try await settle("every stream") { room.server.nowOpen == 0 }

        room.playback.press(two)
        try await settle("a picture") { room.playback.hasPicture }
        room.playback.expand()
        XCTAssertNil(room.playback.multiview)
        try await settle("full screen") { room.playback.phase == .fullScreen }
        room.playback.openMultiview()
        XCTAssertEqual(try room.multiview.tiles.map(\.id), [two.id])
    }

    func testAnotherViewerHasNoneOfTheLastOnesSet() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        room.playback.leaveMultiview()
        try await settle("the page") { room.playback.phase == .preview }
        room.viewer = "ben"
        room.playback.expand()
        XCTAssertNil(room.playback.multiview)
    }

    func testStoppingClosesThemAll() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2), channel(3)], in: room)
        room.playback.stop()
        XCTAssertNil(room.playback.multiview)
        XCTAssertTrue(room.players.allSatisfy(\.isClosed))
        try await settle("every stream") { room.server.nowOpen == 0 }
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)
    }

    // MARK: No pausing

    func testACallStopsThemAllAndOnePlayStartsThemAtLive() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        let multiview = try room.multiview
        room.playback.togglePause()
        XCTAssertFalse(room.players.contains(where: \.isPaused), "there's nothing to pause")
        VividPlaybackHold.shared.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(multiview.isStoppedFromOutside)
        try await settle("both paused") { room.players.allSatisfy(\.isPaused) }
        VividPlaybackHold.shared.audioSessionChanged(.interruptionEnded)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(room.players.allSatisfy(\.isPaused), "nothing starts by itself")
        multiview.makeLarge(channel(2).id)
        XCTAssertEqual(multiview.tiles.first?.id, channel(1).id, "a press only starts them")
        XCTAssertFalse(multiview.isStoppedFromOutside)
        try await settle("both play") { room.players.allSatisfy { $0.isPlaying && $0.hasPicture } }
        XCTAssertTrue(room.players.allSatisfy(\.isLive))
        XCTAssertFalse(VividPlaybackHold.shared.isHeld)
    }

    /// The others start once the large one has a picture. One that's made large
    /// before its turn starts there and then, whichever way it got there.
    func testOneMadeLargeAsTheyStartAgainIsNotLeftPaused() async throws {
        for way in ["press", "layout", "remove"] {
            let room = try await Room(self)
            try await show([channel(1), channel(2), channel(3)], in: room)
            let multiview = try room.multiview
            multiview.hear(channel(2).id)
            VividPlaybackHold.shared.audioSessionChanged(.interruptionBegan)
            try await settle("all paused") { room.players.allSatisfy(\.isPaused) }
            VividPlaybackHold.shared.audioSessionChanged(.interruptionEnded)
            // Long enough that each has to ask for its stream again.
            try await Task.sleep(for: .milliseconds(500))
            room.server.isHeld = true
            multiview.startAgain()
            switch way {
            case "press": multiview.makeLarge(channel(2).id)
            case "layout": multiview.setStyle(.even)
            default: multiview.remove(channel(1).id)
            }
            XCTAssertEqual(multiview.large?.id, channel(2).id, way)
            try await Task.sleep(for: .milliseconds(300))
            room.server.isHeld = false
            try await settle("all play, \(way)") { multiview.tiles.allSatisfy { $0.player?.isPlaying == true && $0.player?.hasPicture == true } }
            room.playback.stop()
            VividPlaybackHold.shared.resetForTesting()
        }
    }

    /// The service goes on counting an HLS viewer for a while, whether the
    /// channel was large or small when multiview closed.
    func testClosingMultiviewRemembersWhomTheServiceStillCounts() async throws {
        let room = try await Room(self)
        room.onlyHLS = [1, 2]
        try await show([channel(1), channel(2)], in: room)
        let memory = try room.multiview.memory
        room.playback.closeMultiview()
        XCTAssertEqual(memory.ledger.lingering(on: ["harbour"], at: ProcessInfo.processInfo.systemUptime), 2)
    }

    #if os(tvOS)
    /// A playlist can go while a picture's hold menu is open, and the others
    /// close up. The menu never passes to another channel.
    func testTheHoldMenuClosesWhenItsPlaceIsAnothers() async throws {
        let room = try await Room(self)
        try await show([channel(1, in: "other"), channel(2), channel(3)], in: room)
        let multiview = try room.multiview
        multiview.setStyle(.even)
        multiview.makeLarge(channel(2).id)
        let model = TVLiveMultiviewModel(playback: room.playback, multiview: multiview)
        model.hold(1)
        XCTAssertEqual(model.navigation.menu, 1)
        model.tilesChanged()
        XCTAssertEqual(model.navigation.menu, 1, "nothing has moved")
        room.unlisted = ["other"]
        room.playback.removePicturesWithoutPlaylist()
        XCTAssertEqual(multiview.shown.map(\.id), [channel(2).id, channel(3).id])
        model.tilesChanged()
        XCTAssertNil(model.navigation.menu)
        XCTAssertEqual(model.navigation.current, .place(0), "the remote stays with its channel")
    }

    /// A press can come before the page has heard that the pictures moved.
    func testTheHoldMenuNeverActsOnAnotherChannel() async throws {
        let room = try await Room(self)
        try await show([channel(1, in: "other"), channel(2), channel(3)], in: room)
        let multiview = try room.multiview
        multiview.setStyle(.even)
        multiview.makeLarge(channel(2).id)
        let model = TVLiveMultiviewModel(playback: room.playback, multiview: multiview)
        model.hold(1)
        room.unlisted = ["other"]
        room.playback.removePicturesWithoutPlaylist()
        model.perform(.remove, on: 1)
        XCTAssertNil(model.navigation.menu)
        XCTAssertEqual(multiview.shown.map(\.id), [channel(2).id, channel(3).id], "3 has the place now, and the menu was for 2")
    }

    /// One that hasn't got a player yet can't be heard, so nothing says it is.
    func testOnlyASoundThatMovedIsSpokenOf() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        try room.multiview.setStyle(.even)
        try await stand(still: room)
        room.playback.leaveMultiview()
        try await settle("the page") { room.playback.phase == .preview }
        room.playback.expand()
        let multiview = try room.multiview
        let model = TVLiveMultiviewModel(playback: room.playback, multiview: multiview)
        var said: [String] = []
        model.say = { said.append($0) }
        XCTAssertNil(multiview.shown[1].player)
        model.press(1)
        XCTAssertEqual(said, [])
        XCTAssertEqual(multiview.heardID, channel(1).id)
        try await settle("both") { room.state(self.channel(2)) == .playing && room.playback.phase == .fullScreen }
        model.press(1)
        XCTAssertEqual(said, [LiveMultiviewText.isNowHeard("Channel 2")])
        XCTAssertEqual(multiview.heardID, channel(2).id)
    }
    #endif

    func testFullScreenCanBePausedAndThePicturesAreAtLiveAgain() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        let multiview = try room.multiview
        multiview.openFullScreen(channel(2).id)
        XCTAssertEqual(multiview.stage, .fullScreen)
        try await settle("the ordinary player") { room.players[1].role == .large(canPause: true) }
        room.playback.togglePause()
        try await settle("paused") { room.players[1].isPaused }
        XCTAssertFalse(room.players[0].isPaused)
        try await Task.sleep(for: .milliseconds(500))
        room.playback.leaveFullScreen()
        XCTAssertEqual(multiview.stage, .watching)
        try await settle("live") { room.players[1].isPlaying && room.players[1].hasPicture && room.players[1].isLive }
        XCTAssertEqual(room.players[1].role, .large(canPause: false))
    }

    func testTheSleepTimerLeavesTheLargeOnePaused() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        room.players[0].sleepTimerFired()
        XCTAssertNil(room.playback.multiview)
        XCTAssertEqual(room.playback.phase, .fullScreen)
        try await settle("paused") { room.players[0].isPaused }
        try await settle("the other has closed") { room.players[1].isClosed }
    }

    /// The timer runs out as the large one is on its way back to the page.
    func testTheSleepTimerDoesntStopItOnItsWayBack() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        room.playback.leaveMultiview()
        XCTAssertEqual(room.playback.phase, .returning)
        room.players[0].sleepTimerFired()
        try await settle("the page") { room.playback.phase == .preview }
        XCTAssertNil(room.playback.multiview)
        try await settle("paused") { room.players[0].isPaused }
    }

    /// The account was filled by another while it was down.
    func testARetryAtFullScreenKeepsToTheAccount() async throws {
        let room = try await Room(self)
        room.allowances = ["list": 2]
        try await show([channel(1), channel(2)], in: room)
        let multiview = try room.multiview
        multiview.gaveUp(try XCTUnwrap(multiview.large))
        XCTAssertTrue(multiview.add(channel(3)))
        try await settle("the new one") { room.state(self.channel(3)) == .playing }
        room.players[0].retry()
        try await settle("it says why") { room.state(self.channel(1)) == .closed(.refused) }
        XCTAssertEqual(room.state(channel(2)), .playing)
        XCTAssertEqual(room.state(channel(3)), .playing)
        XCTAssertEqual(room.server.opened, ["1.ts", "2.ts", "3.ts"], "its service was never asked")
    }

    /// So is one that was paused in the preview, where it was.
    func testAPausedPreviewDoesntBringTheOthersBack() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        room.playback.leaveMultiview()
        try await settle("the page") { room.playback.phase == .preview }
        room.playback.togglePause()
        try await settle("paused") { room.players[0].isPaused }
        try await Task.sleep(for: .seconds(3))
        room.playback.expand()
        try await settle("full screen") { room.playback.phase == .fullScreen }
        XCTAssertTrue(room.players[0].isPaused)
        XCTAssertFalse(room.players[0].isLive)
        XCTAssertNil(room.playback.multiview)
    }

    /// A past programme chosen after multiview is opened as it is.
    func testAPastProgrammeDoesntBringTheOthersBack() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        room.playback.leaveMultiview()
        try await settle("the page") { room.playback.phase == .preview }
        room.players[0].spot = .past(Date().addingTimeInterval(-7_200))
        room.playback.expand()
        XCTAssertNil(room.playback.multiview)
    }

    /// Full screen's Retry asks the player, and its stream counts from then.
    func testARetryAtFullScreenCountsBeforeItsPicture() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        let multiview = try room.multiview
        multiview.gaveUp(try XCTUnwrap(multiview.large))
        XCTAssertFalse(multiview.memory.ledger.isOpen(channel(1).id))
        room.players[0].retry()
        try await settle("counted") { multiview.memory.ledger.isOpen(self.channel(1).id) }
        XCTAssertNotEqual(room.state(channel(1)), .playing)
    }

    /// The page says why, as it does of a channel on its own.
    func testTheLargeOneThatFailsOnItsWayBackSaysWhy() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        room.playback.leaveMultiview()
        XCTAssertEqual(room.playback.phase, .returning)
        room.players[0].listener.gaveUp("It stopped")
        XCTAssertEqual(room.playback.failure, "It stopped")
        XCTAssertNil(room.playback.player)
    }

    /// A small one that was still trying gives up while it fades out.
    func testOneThatFailsOnItsWayOutLeavesTheLargeOnePlaying() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        room.playback.leaveMultiview()
        try await settle("on its way out") { room.playback.multiview == nil }
        room.players[1].listener.gaveUp("It didn't answer")
        try await settle("the page") { room.playback.phase == .preview }
        XCTAssertNil(room.playback.failure)
        XCTAssertTrue(room.playback.player === room.players[0])
        XCTAssertTrue(room.playback.hasPicture, "it played on")
    }

    /// Heat says no to one that's asked for again, as it does to a new one.
    func testAHotDeviceOpensNothingAgain() async throws {
        let room = try await Room(self)
        try await show([channel(1), channel(2)], in: room)
        let multiview = try room.multiview
        for _ in 0..<2 { multiview.memoryIsShort() }
        XCTAssertEqual(room.state(channel(2)), .closed(.eased))
        multiview.care.heat = { .critical }
        multiview.tryAgain(channel(2).id)
        XCTAssertEqual(room.state(channel(2)), .closed(.eased))
        multiview.care.heat = { .nominal }
        multiview.tryAgain(channel(2).id)
        try await settle("once more") { room.state(self.channel(2)) == .playing }
    }
}

/// Who may have how many streams, without any streams.
final class LiveStreamLedgerTests: XCTestCase {
    private let home = ["harbour"], away = ["island"]

    func testItCountsByAccount() {
        var ledger = LiveStreamLedger()
        ledger.opens("1", on: home, isNew: false, at: 0)
        XCTAssertTrue(ledger.hasRoom(for: "2", on: home, saying: 2))
        XCTAssertFalse(ledger.hasRoom(for: "2", on: home, saying: 1))
        XCTAssertTrue(ledger.hasRoom(for: "1", on: home, saying: 1), "one that's on has its own")
        XCTAssertTrue(ledger.hasRoom(for: "2", on: away, saying: 1))
        XCTAssertTrue(ledger.hasRoom(for: "2", on: home, saying: nil), "nobody has said")
        XCTAssertEqual(ledger.share(of: "2", on: home, saying: 4), 3)
        XCTAssertNil(ledger.share(of: "2", on: home, saying: nil))
        ledger.closed("1", wasHLS: false, at: 1)
        XCTAssertTrue(ledger.hasRoom(for: "2", on: home, saying: 1))
    }

    func testAnHLSViewerWhoHasGoneIsCountedForAWhile() {
        var ledger = LiveStreamLedger()
        ledger.opens("1", on: home, isNew: false, at: 0)
        ledger.opens("2", on: home, isNew: false, at: 0)
        ledger.closed("2", wasHLS: true, at: 100)
        XCTAssertEqual(ledger.wait(for: "3", on: home, saying: 2, at: 101), 9)
        XCTAssertEqual(ledger.wait(for: "3", on: home, saying: 3, at: 101), 0, "there's room for both")
        XCTAssertEqual(ledger.wait(for: "3", on: away, saying: 1, at: 101), 0)
        XCTAssertEqual(ledger.wait(for: "3", on: home, saying: nil, at: 101), 0)
        XCTAssertEqual(ledger.wait(for: "3", on: home, saying: 2, at: 110), 0)
    }

    /// It opened beside the other long ago, and has only come back.
    func testOneThatComesBackIsntNew() {
        var ledger = LiveStreamLedger()
        ledger.opens("1", on: home, isNew: false, at: 0)
        ledger.opens("2", on: home, isNew: true, at: 2)
        ledger.showedPicture("2", at: 3)
        // The line drops for both, and the second is back first.
        XCTAssertNil(ledger.lost("2", at: 598))
        ledger.asks("2", at: 600)
        ledger.showedPicture("2", at: 601)
        XCTAssertNil(ledger.lost("1", at: 598))
        XCTAssertNil(ledger.allowed(home, saying: nil), "nothing is learned from a line that dropped")
    }

    /// An account that says four and allows one. Each ends the other, and would
    /// for as long as both asked.
    func testTwoThatKeepEndingEachOtherAreOneTooMany() {
        var ledger = LiveStreamLedger()
        ledger.opens("1", on: home, isNew: false, at: 0)
        ledger.opens("2", on: home, isNew: true, at: 2)
        ledger.showedPicture("2", at: 3)
        ledger.asks("2", at: 100)
        XCTAssertNil(ledger.lost("1", at: 100.5))
        ledger.asks("1", at: 101)
        XCTAssertNil(ledger.lost("2", at: 101.5), "once can be chance")
        ledger.asks("2", at: 102)
        XCTAssertEqual(ledger.lost("1", at: 102.5), "2", "the one that was added last goes")
        XCTAssertEqual(ledger.allowed(home, saying: 4), 1)
        XCTAssertNil(ledger.allowed(away, saying: nil))
        ledger.forgetSuspicions()
        XCTAssertEqual(ledger.allowed(home, saying: 4), 4, "only for this multiview, as it's a guess")
    }

    /// Both stop together and come back, twice.
    func testALineThatKeepsDroppingIsNoFeud() {
        var ledger = LiveStreamLedger()
        ledger.opens("1", on: home, isNew: false, at: 0)
        ledger.opens("2", on: home, isNew: true, at: 2)
        ledger.showedPicture("2", at: 3)
        for start in stride(from: 100.0, through: 400, by: 10) {
            XCTAssertNil(ledger.lost("1", at: start))
            XCTAssertNil(ledger.lost("2", at: start + 0.1))
            ledger.asks("1", at: start + 1)
            ledger.asks("2", at: start + 1.2)
        }
        XCTAssertNil(ledger.allowed(home, saying: nil))
    }

    /// It stood still before the other was asked for, and was only noticed after.
    func testAStreamThatHadAlreadyStoppedWasntCutOff() {
        var ledger = LiveStreamLedger()
        ledger.opens("1", on: home, isNew: false, at: 0)
        ledger.opens("2", on: home, isNew: true, at: 100)
        ledger.asks("2", at: 100)
        XCTAssertNil(ledger.lost("1", at: 96))
        XCTAssertNil(ledger.allowed(home, saying: nil))
        XCTAssertEqual(ledger.lost("1", at: 96, isHLS: true), "2", "an HLS channel's last piece can be that old")
    }

    func testOnlyAStreamLostJustAfterAnotherOpenedWasCutOff() {
        var ledger = LiveStreamLedger()
        ledger.opens("1", on: home, isNew: false, at: 0)
        XCTAssertNil(ledger.lost("1", at: 50))
        ledger.opens("2", on: home, isNew: true, at: 100)
        XCTAssertNil(ledger.lost("2", at: 102), "the new one says nothing of the old")
        ledger.showedPicture("2", at: 108)
        XCTAssertNil(ledger.lost("1", at: 114))
        ledger.opens("3", on: away, isNew: true, at: 120)
        XCTAssertNil(ledger.lost("1", at: 80), "it had stopped long before the other was asked for")
        XCTAssertNil(ledger.lost("1", at: 121), "another account's")
        ledger.opens("4", on: home, isNew: true, at: 125)
        XCTAssertNil(ledger.lost("1", at: 127), "its service hasn't been asked for it yet")
        ledger.asks("4", at: 130)
        XCTAssertEqual(ledger.lost("1", at: 133), "4")
        XCTAssertEqual(ledger.allowed(home, saying: nil), 2)
        XCTAssertEqual(ledger.allowed(home, saying: 1), 1)
        XCTAssertEqual(ledger.allowed(away, saying: nil), nil)
    }
}

/// What gives way when the device can't keep up.
final class LiveMultiviewGuardTests: XCTestCase {
    private func picture(_ id: String, dropped: Int? = 0) -> LiveMultiviewGuard.Picture {
        .init(id: id, rate: 50, dropped: dropped)
    }

    /// Of 250 pictures a look. One that opens badly, or a service that
    /// stutters, closes nothing.
    func testOnlyLongTroubleClosesTheNewestSmallOne() {
        var guarding = LiveMultiviewGuard()
        func look(_ dropped: Int, at time: TimeInterval) -> LiveMultiviewGuard.Order? {
            guarding.look([picture("1", dropped: dropped), picture("2")], newest: ["2"], heat: .nominal, at: time)
        }
        XCTAssertNil(look(0, at: 0))
        XCTAssertNil(look(100, at: 5))
        XCTAssertNil(look(200, at: 10))
        XCTAssertNil(look(210, at: 15), "better again")
        XCTAssertNil(look(310, at: 20))
        XCTAssertNil(look(410, at: 25))
        XCTAssertEqual(look(510, at: 30), .init(close: "2", why: .drops), "whichever drops them")
        XCTAssertNil(guarding.look([picture("1", dropped: 900)], newest: [], heat: .critical, at: 35), "never the large one")
    }

    /// Nor do three bad looks that aren't in a row.
    func testAPauseInTheLooksBeginsAgain() {
        var guarding = LiveMultiviewGuard()
        func look(_ dropped: Int?, at time: TimeInterval) -> LiveMultiviewGuard.Order? {
            guarding.look([picture("1", dropped: dropped), picture("2")], newest: ["2"], heat: .nominal, at: time)
        }
        for (dropped, time) in [(0, 0.0), (100, 5), (200, 10)] { XCTAssertNil(look(dropped, at: time)) }
        XCTAssertNil(look(nil, at: 15), "it's reconnecting")
        for (dropped, time) in [(300, 60.0), (400, 65), (500, 70)] { XCTAssertNil(look(dropped, at: time)) }
        XCTAssertNil(look(10, at: 75), "its count began again")
        for (dropped, time) in [(110, 80.0), (210, 85)] { XCTAssertNil(look(dropped, at: time)) }
        XCTAssertEqual(look(310, at: 90)?.why, .drops)
    }

    func testHeatTakesThemOneAtATime() {
        var guarding = LiveMultiviewGuard()
        let pictures = [picture("1"), picture("2"), picture("3")]
        XCTAssertNil(guarding.look(pictures, newest: ["3", "2"], heat: .serious, at: 0))
        XCTAssertNil(guarding.look(pictures, newest: ["3", "2"], heat: .serious, at: 25))
        let order = guarding.look(pictures, newest: ["3", "2"], heat: .serious, at: 30)
        XCTAssertEqual(order, .init(close: "3", why: .heat))
        XCTAssertNil(guarding.look(pictures, newest: ["2"], heat: .serious, at: 35))
        XCTAssertEqual(guarding.look(pictures, newest: ["2"], heat: .critical, at: 40)?.close, "2")
    }

    func testA4KPictureHasOneOtherAtMost() {
        XCTAssertTrue(LiveMultiviewGuard.isFourK(width: 3_840, height: 2_160))
        XCTAssertFalse(LiveMultiviewGuard.isFourK(width: 1_920, height: 1_088))
        XCTAssertEqual(LiveMultiviewDevice.limitWithFourK(model: "AppleTV14,1", limit: 4), 2)
        XCTAssertEqual(LiveMultiviewDevice.limitWithFourK(model: "AppleTV11,1", limit: 4), 1, "alone on the 2nd generation Apple TV 4K")
        XCTAssertEqual(LiveMultiviewDevice.limitWithFourK(model: "AppleTV6,2", limit: 4), 1, "and on the 1st")
        XCTAssertEqual(LiveMultiviewDevice.limitWithFourK(model: "iPhone14,2", limit: 2), 1)
        XCTAssertEqual(LiveMultiviewDevice.limitWithFourK(model: "iPhone19,1", limit: 4), 2)
        XCTAssertTrue(LiveMultiviewGuard.saysFourK("Harbour Sport 1 4K"))
        XCTAssertTrue(LiveMultiviewGuard.saysFourK("[UHD] Harbour"))
        XCTAssertFalse(LiveMultiviewGuard.saysFourK("Harbour 24KM Run"))
    }

    func testWhatEachDeviceShows() {
        func limit(_ model: String) -> Int? { LiveMultiviewDevice.limit(model: model, memory: 4 * 1_073_741_824) }
        XCTAssertNil(limit("AppleTV5,3"))
        XCTAssertEqual(limit("AppleTV6,2"), 4)
        XCTAssertEqual(limit("AppleTV11,1"), 4)
        XCTAssertEqual(limit("AppleTV14,1"), 4)
        XCTAssertEqual(limit("AppleTV99,1"), 4)
        XCTAssertEqual(limit("iPhone14,2"), 2, "under 6 GB")
    }
}
