#if os(tvOS)
import AVKit
#endif
import MediaPlayer
import Network
import OSLog
import SwiftUI
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Live TV's own player on the real engine and a loopback server that counts
/// the streams it has open. What a press does, one connection and one picture
/// at a time, drops and refusals, and that the login in a stream's address goes
/// nowhere.
@MainActor
final class LiveBroadcastPlayerTests: XCTestCase {
    private static let password = "tide-4417-xyzzy"

    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    // MARK: Fixtures

    /// The Live page with both of its players, on a stand-in playlist.
    @MainActor
    private final class Room {
        let server: StreamServer
        let router = AppRouter()
        private(set) var playback: LiveBroadcastPlayback!
        /// Vivid's own channels, on the normal player.
        private(set) var own: LivePlayback!
        private(set) var ownStarts: [String] = []
        private(set) var players: [LiveBroadcastPlayer] = []
        var paths = [".ts", ".m3u8"]
        /// What its past comes as.
        var pastPath = ".ts"
        var shows: [LiveProgramme] = []
        private let shelf = Shelf()
        var isListed: Bool {
            get { shelf.isListed }
            set { shelf.isListed = newValue }
        }
        /// The channels as a refresh left them, by ID.
        var refreshed: [String: LiveBroadcast] = [:]
        var hasPlaylists: Bool {
            get { shelf.hasPlaylists }
            set { shelf.hasPlaylists = newValue }
        }
        var allowance: Int?
        /// How far back the service has each channel, nil for not at all.
        var reach: TimeInterval?
        private(set) var spans: [LiveArchiveSpan] = []
        var account = ["harbour"]
        var password = LiveBroadcastPlayerTests.password
        var player: LiveBroadcastPlayer { players[players.count - 1] }

        init(_ test: XCTestCase, clip: String = "v3_h264_aac", _ change: (inout LiveBroadcastPlayer.Patience) -> Void = { _ in }) async throws {
            server = try StreamServer(clip: clip)
            let base = try await server.start()
            var quick = LiveBroadcastPlayer.Patience()
            quick.opening = [0.1, 0.1, 0.1]
            quick.reconnecting = [0.1, 0.1, 0.1]
            quick.busy = [0.1, 0.1, 0.1]
            quick.settling = 0.02
            quick.stalePause = 0.3
            change(&quick)
            let film = LiveProgramme(channelID: "own", start: .now.addingTimeInterval(-60), end: .now.addingTimeInterval(3_600),
                                     title: LiveTitle(id: "film", kind: .movie, title: "Film"), episode: nil)
            own = LivePlayback(timetable: .init(channels: { ["own"] }, on: { id, _ in id == "own" ? film : nil },
                                                after: { _ in nil }, couldNotPlay: { _ in })) { [unowned self] in
                let model = PlayerViewModel()
                model.vividPlaybackController.setMuted(true)
                model.debugFreshLoadInterceptor = { [unowned self] request, _ in
                    self.ownStarts.append(request.contentId)
                    return true
                }
                return model
            }
            playback = LiveBroadcastPlayback(
                feed: .init(
                    streams: { [unowned self] channel in
                        self.paths.map { base.appendingPathComponent("live/harbour/\(self.password)/\(channel.streamID)\($0)") }
                    },
                    account: { [unowned self] _ in self.account },
                    allowance: { [unowned self] _ in self.allowance },
                    programme: { [unowned self] channel, date in self.shows.first { $0.channelID == channel.id && $0.isOn(at: date) } },
                    current: { [unowned self] in self.refreshed[$0.id] },
                    hasPlaylists: { [unowned self] in self.hasPlaylists },
                    reach: { [unowned self] _ in self.reach },
                    archive: { [unowned self] channel, span in
                        self.spans.append(span)
                        return [base.appendingPathComponent("live/harbour/\(self.password)/\(channel.streamID)-past\(self.pastPath)")]
                    },
                    isListed: { [unowned self] _ in self.isListed }
                ),
                patience: quick, own: { [unowned self] in self.own }
            ) { [unowned self] player in
                player.controller.setMuted(true)
                self.players.append(player)
            }
            playback.asksWhoIsWatching = { false }
            let window = UIWindow(windowScene: try await TestWindowScene.connected())
            window.rootViewController = UIHostingController(rootView: LiveBroadcastHost(playback: playback) {
                LivePlayerHost(playback: own) {
                    Color.black.overlay(alignment: .topLeading) {
                        Color.clear.frame(width: 320, height: 180).livePreviewSlot(cornerRadius: 12)
                    }
                }
            }.environment(router))
            window.isHidden = false
            test.addTeardownBlock { @MainActor in
                self.playback.stop()
                self.own.stop()
                window.isHidden = true
                window.rootViewController = nil
                await VividMPVPlayer.retiredStreamsClosed(within: 5)
                self.server.stop()
                // XCTest lets go of this block, and the Room with it, on a
                // queue of its own. What it made has to end on main, where
                // `DisplayModeChange` and the players expect to.
                self.playback = nil
                self.own = nil
                self.players = []
            }
        }

        /// The viewer sees a picture, or did until a moment ago.
        var hasPicture: Bool { playback.player?.hasPicture == true }
        var isReconnecting: Bool { playback.player?.stage == .reconnecting }
    }

    private func channel(_ number: Int, _ name: String = "Harbour News") -> LiveBroadcast {
        LiveBroadcast(playlistID: "list", streamID: number, name: name)
    }

    private func settle(_ what: String, within seconds: Double = 10, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), what)
        if !condition() { throw CancellationError() }
    }

    private func watch(_ number: Int, in room: Room) async throws {
        room.playback.press( channel(number))
        try await settle("channel \(number) has a picture") { room.hasPicture }
    }

    private func open(_ room: Room) async throws {
        room.playback.expand()
        try await settle("full screen") { room.playback.phase == .fullScreen }
    }

    // MARK: Pressing

    func testTheFirstPressPlaysTheSecondOpensAndBackReloadsNothing() async throws {
        let room = try await Room(self)
        let news = channel(1)
        room.playback.press( news)
        XCTAssertEqual(room.playback.phase, .preview)
        XCTAssertEqual(room.playback.channelID, news.id)
        XCTAssertEqual(room.playback.channel, news)
        XCTAssertEqual(room.playback.programme?.title.title, "Harbour News", "its name stands in for what's on")
        try await settle("a picture") { room.hasPicture }
        XCTAssertFalse(room.player.isPaused)

        room.playback.press( news)
        XCTAssertTrue(room.playback.isFullScreen)
        try await settle("grown") { room.playback.phase == .fullScreen }
        room.playback.returnToPreview()
        try await settle("shrunk") { room.playback.phase == .preview }
        XCTAssertEqual(room.server.opened, ["1.ts"], "neither move loads anything")
        XCTAssertEqual(room.players.count, 1)
    }

    // MARK: One picture at a time

    func testOnlyOneOfLivesTwoPlayersPlays() async throws {
        let room = try await Room(self)
        room.own.press(channel: "own")
        XCTAssertEqual(room.ownStarts, ["film"])
        try await watch(1, in: room)
        XCTAssertEqual(room.own.phase, .idle, "a playlist's channel stops Vivid's own")
        XCTAssertNil(room.own.player)

        let first = room.player
        room.own.press(channel: "own")
        try await settle("Vivid's own stops the playlist's") { room.playback.phase == .idle }
        XCTAssertTrue(first.isClosed)
        XCTAssertEqual(room.own.channelID, "own")
        try await settle("its stream has closed") { room.server.nowOpen == 0 }

        try await watch(2, in: room)
        XCTAssertEqual(room.own.phase, .idle)
        XCTAssertEqual(room.playback.channelID, channel(2).id)
        XCTAssertEqual(room.server.mostOpen, 1)
    }

    /// The first playlist can arrive from another device, and the last one go,
    /// while one of Vivid's own channels plays on the same page.
    func testPlaylistsComingAndGoingLeaveVividsOwnChannelPlaying() async throws {
        let room = try await Room(self)
        room.hasPlaylists = false
        try await Task.sleep(for: .milliseconds(200))
        room.own.press(channel: "own")
        let player = try XCTUnwrap(room.own.player)
        for hasPlaylists in [true, false] {
            room.hasPlaylists = hasPlaylists
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertEqual(room.own.phase, .preview, "playlists: \(hasPlaylists)")
            XCTAssertTrue(room.own.player === player)
        }
        XCTAssertEqual(room.ownStarts, ["film"], "nothing was loaded again")
    }

    func testTheLastPlaylistGoingEndsItsChannelOnceTheViewerIsBack() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        try await open(room)
        room.isListed = false
        room.hasPlaylists = false
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(room.playback.phase, .fullScreen)
        XCTAssertTrue(room.hasPicture)
        room.playback.returnToPreview()
        try await settle("it ends") { room.playback.phase == .idle }
    }

    func testWhyAChannelFailedGoesWhenVividsOwnPlays() async throws {
        let room = try await Room(self)
        room.server.refusals = [404, 404]
        room.playback.press(channel(1))
        try await settle("it says why") { room.playback.failure != nil }
        room.own.press(channel: "own")
        try await settle("the words go") { room.playback.failure == nil }
        XCTAssertEqual(room.own.phase, .preview)
        XCTAssertEqual(room.playback.state, .off)
    }

    func testAVideoStartingAnywhereStopsIt() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        room.router.presentPlayer(contentId: "film")
        XCTAssertTrue(room.router.path.isEmpty, "the video is over the page, not a page of its own")
        try await settle("stopped") { room.playback.phase == .idle }
        try await settle("its stream has closed") { room.server.nowOpen == 0 }
    }

    func testAnotherPageStopsIt() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        room.router.path.append(Route.settings)
        try await settle("stopped") { room.playback.phase == .idle }
        try await settle("its stream has closed") { room.server.nowOpen == 0 }
    }

    func testAPlaylistThatGoesTakesItsChannelWithIt() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        XCTAssertFalse(room.playback.hasLostItsPlaylist)
        room.isListed = false
        try await settle("it stops") { room.playback.phase == .idle }
        try await settle("its stream has closed") { room.server.nowOpen == 0 }
        XCTAssertNil(room.playback.failure)
    }

    // MARK: One connection

    func testTheOldStreamClosesBeforeTheNextOpens() async throws {
        let room = try await Room(self)
        for number in 1...4 { try await watch(number, in: room) }
        XCTAssertEqual(room.server.opened, ["1.ts", "2.ts", "3.ts", "4.ts"])
        XCTAssertEqual(room.server.mostOpen, 1)
        XCTAssertEqual(room.players.count, 1)
        room.playback.stop()
        try await settle("closed") { room.server.nowOpen == 0 }
    }

    func testQuickPressesOpenOnlyTheLast() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        for number in 2...7 {
            room.playback.press( channel(number))
            try await Task.sleep(for: .milliseconds(30))
        }
        try await settle("the last one") { room.hasPicture }
        XCTAssertEqual(room.playback.channelID, channel(7).id)
        XCTAssertEqual(room.server.opened, ["1.ts", "7.ts"])
        XCTAssertEqual(room.server.mostOpen, 1)
    }

    // MARK: Drops and refusals

    func testAStreamThatEndsIsOpenedAgain() async throws {
        let room = try await Room(self)
        room.server.endsAfterClip = 1
        try await watch(1, in: room)
        try await settle("noticed") { room.isReconnecting }
        XCTAssertFalse(room.hasPicture)
        XCTAssertFalse(room.player.isPaused, "reconnecting isn't paused")
        try await settle("back") { room.hasPicture && !room.isReconnecting }
        XCTAssertEqual(room.server.opened, ["1.ts", "1.ts"], "the address that worked comes first")
        XCTAssertEqual(room.server.mostOpen, 1)
        XCTAssertNil(room.playback.failure)
    }

    func testAStreamThatKeepsEndingGivesUpAndSaysSo() async throws {
        let room = try await Room(self)
        room.server.endsAfterClip = .max
        room.server.refusals = [nil] + Array(repeating: 503, count: 20)
        try await watch(1, in: room)
        try await settle("given up", within: 20) { room.playback.phase == .idle }
        XCTAssertNotNil(room.playback.failure)
        XCTAssertNil(room.playback.channel)
        let asked = room.server.opened.count
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(room.server.opened.count, asked, "nothing is tried after that")
    }

    func testAnAddressThatWontOpenGoesToTheNext() async throws {
        let room = try await Room(self)
        room.server.refusals = [404]
        try await watch(1, in: room)
        XCTAssertEqual(room.server.opened, ["1.ts", "1.m3u8"])
    }

    /// Lucid reads a playlist twice, which a strict service would count as two
    /// streams if both went to the channel's own address.
    func testAPlaylistsAddressIsAskedForOnce() async throws {
        let room = try await Room(self)
        room.paths = [".m3u8"]
        try await watch(1, in: room)
        XCTAssertEqual(room.server.opened, ["1.m3u8"])
        XCTAssertGreaterThanOrEqual(room.server.kept, 1)
        room.server.refusals = [404]
        room.playback.press( channel(2))
        try await settle("given up") { room.playback.phase == .idle }
        XCTAssertEqual(room.playback.failure, LiveBroadcastPlayer.message(for: .refused(404), hadPicture: false))
    }

    func testAChannelThatIsntThereStopsAtOnce() async throws {
        let room = try await Room(self)
        room.server.refusals = [404, 404]
        room.playback.press( channel(1))
        try await settle("given up") { room.playback.phase == .idle }
        XCTAssertEqual(room.server.opened, ["1.ts", "1.m3u8"])
        XCTAssertEqual(room.playback.failure, LiveBroadcastPlayer.message(for: .refused(404), hadPicture: false))
    }

    func testABusyServerIsAskedAgainForTheSameAddress() async throws {
        let room = try await Room(self)
        room.server.refusals = [458, 429]
        try await watch(1, in: room)
        XCTAssertEqual(room.server.opened, ["1.ts", "1.ts", "1.ts"])
    }

    func testARefusedNameTriesTheOther() async throws {
        let room = try await Room(self)
        room.server.refusals = [403]
        try await watch(1, in: room)
        XCTAssertEqual(room.server.opened, ["1.ts", "1.ts"])
        XCTAssertTrue(room.server.agents.first?.hasPrefix("Vivid/") == true, "\(room.server.agents)")
        XCTAssertNotEqual(room.server.agents.first, room.server.agents.last)
    }

    func testAFailureAtFullScreenOffersRetry() async throws {
        let room = try await Room(self)
        room.server.endsAfterClip = 1
        room.server.refusals = [nil] + Array(repeating: 404, count: 4)
        try await watch(1, in: room)
        try await open(room)
        try await settle("the panel", within: 20) { room.player.failure != nil }
        XCTAssertEqual(room.playback.phase, .fullScreen)
        XCTAssertEqual(room.playback.channelID, channel(1).id)
        XCTAssertTrue(room.player.allowsSleep)
        room.player.retry()
        XCTAssertNil(room.player.failure)
        try await settle("back") { room.hasPicture }
        XCTAssertEqual(room.server.mostOpen, 1)
    }

    func testBackFromAFailureEndsItInThePreview() async throws {
        let room = try await Room(self)
        room.server.endsAfterClip = 1
        room.server.refusals = [nil] + Array(repeating: 404, count: 9)
        try await watch(1, in: room)
        try await open(room)
        try await settle("the panel", within: 20) { room.player.failure != nil }
        let message = room.player.failure
        room.playback.returnToPreview()
        XCTAssertEqual(room.playback.phase, .idle)
        XCTAssertEqual(room.playback.failure, message)
    }

    // MARK: Always at live

    func testPlayAfterAPauseOpensTheStreamAgain() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        room.playback.togglePause()
        try await settle("paused") { room.player.isPaused }
        room.playback.togglePause()
        try await settle("a short pause carries on") { !room.player.isPaused }
        XCTAssertEqual(room.server.opened.count, 1)

        room.playback.togglePause()
        try await settle("paused") { room.player.isPaused }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(room.server.opened.count, 1, "nothing happens while it's paused")
        // It carries on where it was, on the same stream, and is behind now.
        room.playback.togglePause()
        XCTAssertTrue(room.hasPicture)
        try await settle("carries on") { room.player.isPlaying }
        XCTAssertFalse(room.player.isLive)
        XCTAssertEqual(room.server.opened, ["1.ts"])
        room.playback.backToLive()
        XCTAssertFalse(room.hasPicture)
        try await settle("live again") { room.hasPicture && room.player.isPlaying }
        XCTAssertTrue(room.player.isLive)
        XCTAssertEqual(room.server.opened, ["1.ts", "1.ts"])
        XCTAssertEqual(room.server.mostOpen, 1)
    }

    // MARK: Paused and behind

    /// There's no more room, so what was kept plays and then the channel joins
    /// live.
    func testAPauseLongerThanTheRoomPlaysWhatsHeldThenJoinsLive() async throws {
        let room = try await Room(self) {
            $0.room = 350_000
            $0.glance = 0.2
        }
        try await watch(1, in: room)
        room.player.pause()
        try await settle("paused") { room.player.isPaused }
        XCTAssertFalse(room.player.allowsSleep)
        try await settle("the room runs out", within: 30) { room.player.allowsSleep }
        XCTAssertEqual(room.server.opened, ["1.ts"])
        room.player.play()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(room.player.isPlaying)
        XCTAssertFalse(room.player.allowsSleep)
        XCTAssertEqual(room.server.opened.count, 1, "what was held comes first")
        try await settle("live", within: 30) { room.server.opened.count == 2 && room.hasPicture }
        XCTAssertTrue(room.player.isLive)
        XCTAssertEqual(room.server.mostOpen, 1)
    }

    /// The engine has no pictures left after Vivid has been off the screen.
    func testLeavingLetsGoOfWhatAPauseHeld() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        try await open(room)
        room.player.pause()
        try await Task.sleep(for: .milliseconds(500))
        room.playback.leftApp()
        try await settle("its stream closes") { room.server.nowOpen == 0 }
        room.playback.returnedToApp()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(room.player.isPaused)
        XCTAssertEqual(room.playback.state, .paused)
        XCTAssertEqual(room.server.opened.count, 1)
        room.playback.togglePause()
        try await settle("live") { room.hasPicture && room.player.isPlaying }
        XCTAssertTrue(room.player.isLive)
        XCTAssertEqual(room.server.opened, ["1.ts", "1.ts"])
    }

    func testAMemoryWarningEndsWhatAPauseHeld() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(room.player.isPlaying, "a channel at live has nothing to give up")
        room.player.pause()
        try await Task.sleep(for: .milliseconds(500))
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        try await settle("it lets go") { room.server.nowOpen == 0 }
        XCTAssertTrue(room.player.isPaused)
        room.player.play()
        try await settle("live") { room.hasPicture && room.player.isPlaying }
        XCTAssertEqual(room.server.opened, ["1.ts", "1.ts"])
        XCTAssertEqual(room.server.mostOpen, 1)
    }

    // MARK: A channel's past

    private func news(_ ago: TimeInterval) -> LivePastProgramme {
        let start = Date(timeIntervalSince1970: ((Date.now.timeIntervalSince1970 - ago) / 60).rounded(.down) * 60)
        return LivePastProgramme(start: start, end: start + 1_800, title: "Morning Report", overview: nil)
    }

    func testAPastProgrammePlaysAndBackToLiveLeavesIt() async throws {
        let room = try await Room(self)
        room.reach = 86_400
        try await watch(1, in: room)
        let show = news(7_200)
        room.playback.press(show, on: channel(1))
        XCTAssertEqual(room.playback.phase, .preview)
        XCTAssertEqual(room.playback.programme?.title.title, "Morning Report")
        try await settle("a picture") { room.hasPicture && room.player.isPlaying }
        XCTAssertEqual(room.server.opened, ["1.ts", "1-past.ts"])
        XCTAssertNil(room.server.ranges.last ?? "none asked", "never for part of it")
        XCTAssertEqual(room.spans.first, LiveArchiveSpan(start: show.start, end: show.end + 300))
        XCTAssertFalse(room.player.isLive)
        XCTAssertGreaterThan(try XCTUnwrap(room.player.standing).behind, 7_000)
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo
        XCTAssertEqual(info?[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, false)
        XCTAssertEqual(info?[MPMediaItemPropertyPlaybackDuration] as? Double, 1_800)
        XCTAssertTrue(MPRemoteCommandCenter.shared().skipForwardCommand.isEnabled)

        room.playback.press(channel(1))
        try await settle("live") { room.hasPicture && room.player.isPlaying }
        XCTAssertTrue(room.player.isLive)
        XCTAssertEqual(room.playback.phase, .preview, "the channel's own press doesn't open it here")
        XCTAssertEqual(room.server.opened, ["1.ts", "1-past.ts", "1.ts"])
        XCTAssertEqual(room.server.mostOpen, 1)
        info = MPNowPlayingInfoCenter.default().nowPlayingInfo
        XCTAssertEqual(info?[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, true)
        XCTAssertFalse(MPRemoteCommandCenter.shared().skipForwardCommand.isEnabled)
    }

    /// Some services answer that with other bytes than were asked for. The
    /// HLS reader asks for its pieces by rules of its own.
    func testAPastProgrammeInPiecesIsNeverAskedForInPart() async throws {
        let room = try await Room(self)
        room.reach = 86_400
        room.pastPath = ".m3u8"
        room.server.late = [999]
        room.playback.press(news(7_200), on: channel(1))
        try await settle("a picture") { room.hasPicture }
        try await settle("its pieces") { room.server.pieces.count > 2 }
        XCTAssertEqual(room.server.opened, ["1-past.m3u8"])
        XCTAssertEqual(room.server.pieceRanges, [])
    }

    func testAPastProgrammeThatDropsGoesOnFromThere() async throws {
        let room = try await Room(self)
        room.reach = 86_400
        room.playback.press(news(7_200), on: channel(1))
        try await settle("a picture") { room.hasPicture }
        try await Task.sleep(for: .seconds(3))
        let place = try XCTUnwrap(room.player.moment)
        room.server.dropAll()
        try await settle("opened again", within: 15) { room.server.opened.count == 2 && room.hasPicture }
        XCTAssertEqual(room.server.opened, ["1-past.ts", "1-past.ts"], "and not the channel at live")
        XCTAssertGreaterThan(try XCTUnwrap(room.player.moment), place - 1.5, "and not from its start")
        XCTAssertEqual(room.server.mostOpen, 1)
        XCTAssertFalse(room.player.isLive)
    }

    /// The real engine's own seek, in what it holds.
    func testASkipInWhatsHeldOpensNothing() async throws {
        let room = try await Room(self)
        room.reach = 86_400
        room.playback.press(news(7_200), on: channel(1))
        try await settle("a picture") { room.hasPicture }
        try await Task.sleep(for: .seconds(6))
        let place = try XCTUnwrap(room.player.moment)
        room.player.jump(to: place - 3)
        try await Task.sleep(for: .seconds(1))
        let now = try XCTUnwrap(room.player.moment)
        XCTAssertEqual(now.timeIntervalSince(place), -2, accuracy: 1.2)
        XCTAssertTrue(room.player.isPlaying)
        XCTAssertEqual(room.server.opened, ["1-past.ts"])
    }

    /// The viewer went back on it, though the service was never asked.
    func testAPressAfterASkipBackInWhatsHeldIsAtLive() async throws {
        let room = try await Room(self)
        room.reach = 86_400
        try await watch(1, in: room)
        try await Task.sleep(for: .seconds(6))
        room.player.jump(to: try XCTUnwrap(room.player.standing?.now) - 4)
        try await settle("behind") { !room.player.isLive }
        XCTAssertFalse(room.player.isInPast)
        XCTAssertEqual(room.server.opened, ["1.ts"])
        room.playback.press(channel(1))
        try await settle("live") { room.player.isLive && room.hasPicture }
        XCTAssertEqual(room.playback.phase, .preview)
    }

    /// Behind only because it was paused, so its press opens it where it is,
    /// from memory and once the rest has to be asked for.
    func testAPressAfterAPauseKeepsThePlace() async throws {
        let room = try await Room(self)
        room.reach = 86_400
        try await watch(1, in: room)
        room.playback.togglePause()
        try await settle("paused") { room.player.isPaused }
        // Well past a pause too short to count, for a slow machine as well.
        try await Task.sleep(for: .milliseconds(1_500))
        room.playback.togglePause()
        try await settle("carries on") { room.player.isPlaying }
        XCTAssertFalse(room.player.isLive)
        room.playback.press(channel(1))
        try await settle("full screen") { room.playback.phase == .fullScreen }
        XCTAssertFalse(room.player.isLive)
        XCTAssertEqual(room.server.opened, ["1.ts"])
        room.playback.returnToPreview()
        try await settle("the preview") { room.playback.phase == .preview }
        // As after a pause too long for the room there was.
        room.player.clock = LivePlaceClock(moment: .now - 600, stream: room.player.lastTime)
        room.player.carryOn(.automatic, isPress: false)
        try await settle("from the service") { room.hasPicture }
        XCTAssertTrue(room.player.isInPast)
        room.playback.press(channel(1))
        try await settle("full screen") { room.playback.phase == .fullScreen }
        XCTAssertTrue(room.player.isInPast)
        XCTAssertEqual(room.server.opened, ["1.ts", "1-past.ts"])
    }

    /// Multiview is always live, so a skip that was still waiting goes nowhere.
    func testASkipThatIsWaitingIsForgottenAsItJoinsLive() async throws {
        let room = try await Room(self)
        room.reach = 86_400
        try await watch(1, in: room)
        room.player.skip(by: -3_600)
        XCTAssertNotNil(room.player.pressed)
        room.player.joinLive()
        XCTAssertNil(room.player.pressed)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertTrue(room.player.isLive)
        XCTAssertEqual(room.server.opened, ["1.ts"])
    }

    /// A second jump, made before the first has a picture, is still a paused
    /// viewer's.
    func testJumpsWhilePausedStayPaused() async throws {
        let room = try await Room(self)
        room.reach = 86_400
        room.playback.press(news(7_200), on: channel(1))
        try await settle("a picture") { room.hasPicture && room.player.isPlaying }
        room.player.pause()
        try await settle("paused") { room.player.isPaused }
        room.player.jump(to: .now - 20_000)
        XCTAssertFalse(room.hasPicture)
        room.player.jump(to: .now - 30_000)
        try await settle("a picture") { room.hasPicture }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(room.player.isPaused)
        XCTAssertEqual(try XCTUnwrap(room.player.standing).behind, 30_000, accuracy: 90)
        room.player.play()
        try await settle("Play plays it") { room.player.isPlaying }
    }

    /// The guide can have something else at the same time, which Past
    /// Programmes didn't believe.
    func testWhatWasPressedIsWhatsNamed() async throws {
        let room = try await Room(self)
        room.reach = 86_400
        let show = news(7_200)
        room.shows = [LiveProgramme(channelID: channel(1).id, start: show.start - 60, end: show.start + 900,
                                    title: LiveTitle(id: "other", kind: .movie, title: "Not This"), episode: nil)]
        room.playback.press(show, on: channel(1))
        XCTAssertEqual(room.playback.programme?.title.title, "Morning Report")
        XCTAssertEqual(room.playback.programme(at: show.start + 600)?.title.title, "Morning Report")
        XCTAssertEqual(room.playback.programme(at: show.start - 30)?.title.title, "Not This", "before it, the guide's is all there is")
    }

    /// The same channel number on another account is another channel, with
    /// its own past.
    func testAnotherAccountHasNoneOfTheLastOnesPast() async throws {
        let room = try await Room(self)
        room.reach = 86_400
        let first = news(7_200), second = news(14_400)
        for show in [first, second] {
            room.server.refusals = [404]
            room.playback.press(show, on: channel(1))
            try await settle("refused") { room.playback.failure != nil }
        }
        XCTAssertTrue(room.playback.pastSeemsDown(channel(1)))
        room.account = ["harbour", "another"]
        XCTAssertFalse(room.playback.pastSeemsDown(channel(1)))
        try await watch(1, in: room)
        XCTAssertNotEqual(room.playback.programme(at: second.start + 60)?.title.title, "Morning Report")
    }

    func testAPastProgrammeThatIsGoneSaysSo() async throws {
        let room = try await Room(self)
        room.reach = 86_400
        room.server.refusals = [404]
        room.playback.press(news(7_200), on: channel(1))
        try await settle("it says so") { room.playback.failure != nil }
        XCTAssertEqual(room.playback.failure, LiveBroadcastPlayer.message(for: .gone, isStillOn: false))
        XCTAssertEqual(room.server.opened, ["1-past.ts"])
    }

    /// Finding out where an HLS channel is kept can take a second, and a pause
    /// meanwhile counts.
    func testAPauseWhileHLSConnectsIsKept() async throws {
        let room = try await Room(self)
        room.paths = [".m3u8"]
        room.server.isSlow = true
        room.playback.press(channel(1))
        try await settle("asked for") { room.server.opened == ["1.m3u8"] }
        room.player.pause()
        try await Task.sleep(for: .seconds(2))
        XCTAssertFalse(room.player.isPlaying)
        XCTAssertFalse(room.player.isWaiting)
        XCTAssertEqual(room.server.kept, 1, "Lucid never opened it")
        XCTAssertEqual(room.server.nowOpen, 0)
        // Nor does leaving Vivid and coming back undo it.
        room.playback.leftApp()
        room.playback.returnedToApp()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(room.playback.phase, .preview)
        XCTAssertEqual(room.server.opened.count, 1)
        room.server.isSlow = false
        room.player.play()
        try await settle("Play opens it") { room.hasPicture && room.player.isPlaying }
        XCTAssertEqual(room.server.opened.count, 2)
    }

    /// One button does both, and there's no picture yet to go by.
    func testTheButtonPausesAChannelThatsStillOpening() async throws {
        let room = try await Room(self) { $0.reconnecting = [1.5, 1.5] }
        room.paths = [".m3u8"]
        room.server.isSlow = true
        room.playback.press(channel(1))
        room.playback.togglePause()
        try await settle("it waits for Play") { !room.player.isWaiting }
        XCTAssertFalse(room.player.controller.shouldPlayWhenReady)
        XCTAssertEqual(room.server.nowOpen, 0)
        room.playback.togglePause()
        try await settle("it plays") { room.hasPicture && room.player.isPlaying }

        room.server.dropAll()
        try await settle("reconnecting", within: 15) { room.isReconnecting }
        let opened = room.server.opened.count
        room.playback.togglePause()
        try await settle("it waits again") { !room.player.isWaiting }
        XCTAssertEqual(room.server.opened.count, opened)
        room.playback.togglePause()
        try await settle("it plays again") { room.hasPicture && room.player.isPlaying }
    }

    func testTheButtonPlaysAChannelACallPausedWhileItOpened() async throws {
        let room = try await Room(self)
        room.paths = [".m3u8"]
        room.server.isSlow = true
        room.playback.press(channel(1))
        VividPlaybackHold.shared.audioSessionChanged(.interruptionBegan)
        VividPlaybackHold.shared.audioSessionChanged(.interruptionEnded)
        room.playback.togglePause()
        try await settle("it plays") { room.hasPicture && room.player.isPlaying }
        XCTAssertEqual(room.server.opened, ["1.m3u8"])
    }

    func testAPauseBetweenTriesIsKept() async throws {
        let room = try await Room(self) { $0.busy = [0.6, 0.6, 0.6] }
        room.server.refusals = [429]
        room.playback.press(channel(1))
        try await settle("refused") { room.server.refusals.isEmpty }
        room.player.pause()
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(room.server.opened.count, 1, "it isn't tried again")
        XCTAssertFalse(room.player.isPlaying)
        room.player.play()
        try await settle("Play opens it") { room.hasPicture && room.player.isPlaying }
    }

    func testAStreamThatEndsWhilePausedWaitsForPlay() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        room.playback.togglePause()
        try await settle("paused") { room.player.isPaused }
        room.server.dropAll()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(room.server.opened.count, 1)
        XCTAssertTrue(room.player.isPaused)
    }

    func testTheSleepTimerPausesItAndLetsTheScreenSleep() async throws {
        let room = try await Room(self) { $0.tick = .milliseconds(10) }
        try await watch(1, in: room)
        room.player.sleepTimer.start(minutes: 1)
        XCTAssertTrue(room.player.isPlaying)
        try await settle("it ran out") { room.player.isPaused }
        XCTAssertTrue(room.player.allowsSleep)
        XCTAssertFalse(room.player.sleepTimer.isActive)
        XCTAssertEqual(room.server.opened.count, 1)
        room.player.play()
        try await settle("Play brings it back") { room.hasPicture && room.player.isPlaying }
        XCTAssertFalse(room.player.allowsSleep)
    }

    func testAChannelThatStopsTakesItsSleepTimerWithIt() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        XCTAssertFalse(room.player.allowsSleep)
        room.player.pause()
        try await settle("paused") { room.player.isPaused }
        XCTAssertFalse(room.player.allowsSleep, "someone who paused is expected back")
        room.player.sleepTimer.start(minutes: 15)
        XCTAssertTrue(room.player.sleepTimer.isActive)
        room.playback.stop()
        XCTAssertFalse(room.player.sleepTimer.isActive)
    }

    func testLeavingThePreviewEndsItAndComingBackPlaysTheChannel() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        room.playback.leftApp()
        XCTAssertEqual(room.playback.phase, .idle)
        room.playback.returnedToApp()
        XCTAssertEqual(room.playback.channelID, channel(1).id)
        try await settle("a picture") { room.hasPicture }
        XCTAssertEqual(room.server.mostOpen, 1)
    }

    /// The same number on another account is another channel.
    func testComingBackDoesntPlayAnotherAccountsChannel() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        room.playback.leftApp()
        XCTAssertEqual(room.playback.phase, .idle)
        room.account = ["lantern"]
        room.playback.returnedToApp()
        XCTAssertEqual(room.playback.phase, .idle)
        XCTAssertNil(room.playback.channel)
        XCTAssertNil(room.playback.failure)
        try await settle("the old stream has closed") { room.server.nowOpen == 0 }
        XCTAssertEqual(room.server.opened.count, 1)
    }

    #if os(iOS)
    /// AVKit can't open a window here, so its part is stood in for.
    func testAChannelInAWindowPlaysOnOutsideTheApp() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        let window = PictureInPictureCoordinator.shared
        window.bind(engine: room.player.controller.engine, owner: room.player)
        window.engageForTesting()
        room.playback.leftApp()
        XCTAssertEqual(room.playback.phase, .preview, "the window has it")
        XCTAssertTrue(room.playback.returnFromWindow())
        XCTAssertEqual(room.playback.phase, .preview, "back where it was, not at full screen")
        room.playback.returnedToApp()
        XCTAssertEqual(room.server.opened.count, 1)
        room.playback.stop()
        XCTAssertFalse(window.isEngaged)
    }

    private func setBackgroundPlayback(_ isOn: Bool) {
        let settings = PlayerSettings.shared
        let usual = settings.backgroundPlaybackEnabled
        addTeardownBlock { @MainActor in settings.setBackgroundPlaybackEnabled(usual) }
        settings.setBackgroundPlaybackEnabled(isOn)
    }

    /// AVKit opens a window by itself as Vivid leaves the screen, and full
    /// screen stays full screen under it.
    func testClosingAWindowOverFullScreenGoesByBackgroundPlayback() async throws {
        setBackgroundPlayback(false)
        let room = try await Room(self)
        try await watch(1, in: room)
        try await open(room)
        room.playback.leftApp()
        room.playback.windowClosed(inBackground: true)
        XCTAssertEqual(room.playback.phase, .fullScreen)
        try await settle("nothing plays out of sight") { room.player.isPaused }
        XCTAssertFalse(room.player.controller.shouldPlayWhenReady)
        room.playback.returnedToApp()
        try await settle("live again") { room.hasPicture && room.player.isPlaying }

        // One the viewer paused in the window stays paused.
        room.playback.leftApp()
        room.player.pause()
        room.playback.windowClosed(inBackground: true)
        try await settle("paused") { room.player.isPaused }
        let opened = room.server.opened.count
        room.playback.returnedToApp()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(room.player.isPaused)
        XCTAssertEqual(room.server.opened.count, opened)
    }

    func testClosingAWindowLeavesTheSoundWithBackgroundPlaybackOn() async throws {
        setBackgroundPlayback(true)
        let room = try await Room(self)
        try await watch(1, in: room)
        try await open(room)
        room.playback.leftApp()
        room.playback.windowClosed(inBackground: true)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(room.player.isPlaying)
        XCTAssertTrue(room.player.controller.shouldPlayWhenReady)
    }

    func testAChannelStillOpeningWaitsForTheViewerToComeBack() async throws {
        setBackgroundPlayback(false)
        for path in [".m3u8", ".ts"] {
            let room = try await Room(self)
            room.paths = [path]
            room.server.isSlow = true
            room.playback.press(channel(1))
            room.playback.expand()
            room.playback.leftApp()
            try await Task.sleep(for: .seconds(2.5))
            XCTAssertFalse(room.player.isPlaying, path)
            XCTAssertFalse(room.player.controller.shouldPlayWhenReady, path)
            room.playback.returnedToApp()
            try await settle("\(path) plays") { room.hasPicture && room.player.isPlaying }
            room.playback.stop()
            try await settle("closed") { room.server.nowOpen == 0 }
        }
    }

    func testBackBeforeItHasOpenedItJustPlays() async throws {
        setBackgroundPlayback(false)
        let room = try await Room(self)
        room.paths = [".m3u8"]
        room.server.isSlow = true
        room.playback.press(channel(1))
        room.playback.expand()
        room.playback.leftApp()
        room.playback.returnedToApp()
        try await settle("it plays") { room.hasPicture && room.player.isPlaying }
        XCTAssertEqual(room.server.opened, ["1.m3u8"], "asked for once")
    }

    /// The call is over by the time Vivid is back, and still only Play ends
    /// the pause.
    func testACallWhileItOpensIsntUndoneByComingBack() async throws {
        setBackgroundPlayback(false)
        let room = try await Room(self)
        room.paths = [".m3u8"]
        room.server.isSlow = true
        room.playback.press(channel(1))
        room.playback.expand()
        VividPlaybackHold.shared.audioSessionChanged(.interruptionBegan)
        room.playback.leftApp()
        try await Task.sleep(for: .seconds(1.5))
        VividPlaybackHold.shared.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(VividPlaybackHold.shared.isHeld)
        room.playback.returnedToApp()
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertFalse(room.player.isPlaying)
        room.player.play()
        try await settle("Play ends it") { room.hasPicture && room.player.isPlaying }
    }

    /// With Background Playback off, Vivid pauses a channel as it leaves the
    /// screen, and that one plays again. A pause in the window is the viewer's.
    func testOnlyVividsOwnPauseEndsOnComingBack() async throws {
        setBackgroundPlayback(false)
        let room = try await Room(self)
        try await watch(1, in: room)
        try await open(room)
        let engine = room.player.controller.engine
        XCTAssertFalse(engine.backgroundPlaybackEnabled)

        engine.pictureInPictureActive = true
        room.playback.leftApp()
        engine.windowTransportRequested(playing: false)
        try await settle("paused in the window") { room.player.isPaused }
        engine.pictureInPictureActive = false
        room.playback.returnedToApp()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(room.player.isPaused)
        XCTAssertEqual(room.server.opened.count, 1)

        room.player.play()
        try await settle("playing") { room.hasPicture && room.player.isPlaying }
        let opened = room.server.opened.count
        room.playback.leftApp()
        engine.pauseForBackground()
        try await settle("paused by Vivid") { room.player.isPaused }
        room.playback.returnedToApp()
        try await settle("live again") { room.hasPicture && room.player.isPlaying }
        XCTAssertEqual(room.server.opened.count, opened + 1)
    }

    func testAWindowOpenedFromFullScreenGoesBackThere() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        try await open(room)
        room.playback.leaveForWindow()
        try await settle("the page is back") { room.playback.phase == .preview }
        XCTAssertTrue(room.playback.returnFromWindow())
        try await settle("full screen") { room.playback.phase == .fullScreen }
        room.playback.stop()
        XCTAssertFalse(room.playback.returnFromWindow())
    }

    func testClosingTheWindowOutsideTheAppEndsTheChannel() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        room.playback.windowClosed(inBackground: false)
        XCTAssertEqual(room.playback.phase, .preview, "over the page it carries on")
        room.playback.windowClosed(inBackground: true)
        XCTAssertEqual(room.playback.phase, .idle)
        try await settle("its stream closes") { room.server.nowOpen == 0 }
        room.playback.returnedToApp()
        XCTAssertEqual(room.playback.channelID, channel(1).id)
    }
    #endif

    /// Left open, the service would go on counting it for as long as Vivid
    /// isn't running.
    func testLeavingFullScreenClosesAStreamThatWontPlayOn() async throws {
        #if os(iOS)
        setBackgroundPlayback(false)
        #endif
        let room = try await Room(self)
        try await watch(1, in: room)
        try await open(room)
        room.playback.leftApp()
        try await settle("the stream has closed") { room.server.nowOpen == 0 }
        room.playback.returnedToApp()
        try await settle("live again") { room.hasPicture && room.player.isPlaying }
        XCTAssertEqual(room.playback.phase, .fullScreen)
        XCTAssertTrue(room.player.isLive)
        XCTAssertEqual(room.server.opened, ["1.ts", "1.ts"])
        XCTAssertEqual(room.server.mostOpen, 1)
        // Before its first picture, too.
        room.playback.leftApp()
        try await settle("closed again") { room.server.nowOpen == 0 }
        room.playback.returnedToApp()
        room.playback.leftApp()
        try await settle("and while it opens") { room.server.nowOpen == 0 }
        room.playback.returnedToApp()
        try await settle("a picture") { room.hasPicture && room.player.isPlaying }
    }

    func testAPausedChannelStaysPausedAcrossLeaving() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        try await open(room)
        room.player.controller.pause()
        try await settle("paused") { room.player.isPaused }
        room.playback.leftApp()
        room.playback.returnedToApp()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(room.player.isPaused)
        XCTAssertEqual(room.server.opened.count, 1)
        try await settle("its stream has closed") { room.server.nowOpen == 0 }
        room.playback.togglePause()
        try await settle("live again") { room.hasPicture && room.player.isPlaying }
    }

    func testACallPausesItAndPlayGoesBackToLive() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        VividPlaybackHold.shared.audioSessionChanged(.interruptionBegan)
        try await settle("paused") { room.player.isPaused }
        VividPlaybackHold.shared.audioSessionChanged(.interruptionEnded)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(room.player.isPaused, "only the viewer's Play ends it")
        XCTAssertEqual(room.server.opened.count, 1)
        room.playback.togglePause()
        try await settle("live again") { room.hasPicture && room.player.isPlaying }
        XCTAssertEqual(room.server.opened, ["1.ts", "1.ts"])
    }

    /// A call while it opens is the same: nobody paused it to come back to.
    func testACallWhileItOpensHoldsNothing() async throws {
        let room = try await Room(self)
        room.playback.press(channel(1))
        VividPlaybackHold.shared.audioSessionChanged(.interruptionBegan)
        VividPlaybackHold.shared.audioSessionChanged(.interruptionEnded)
        try await settle("its first picture") { room.hasPicture }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(room.player.isPaused)
        XCTAssertNil(room.player.clock)
        room.playback.togglePause()
        try await settle("live") { room.hasPicture && room.player.isPlaying }
        XCTAssertTrue(room.player.isLive)
    }

    func testARestartOfTheMediaServicesWaitsForPlay() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        room.player.controller.pause()
        room.player.controller.onControllerEvent?(.mediaServicesWereReset)
        try await settle("the dead stream closes") { room.server.nowOpen == 0 }
        XCTAssertEqual(room.server.opened.count, 1)
        XCTAssertFalse(room.player.isWaiting)
        room.playback.togglePause()
        try await settle("live again") { room.player.isPlaying && room.server.opened.count == 2 }
        XCTAssertEqual(room.server.mostOpen, 1)
    }

    func testStoppingWhileItOpensLeavesNothingBehind() async throws {
        let room = try await Room(self)
        room.playback.press( channel(1))
        try await settle("asked for") { !room.server.opened.isEmpty }
        let player = room.player
        room.playback.stop()
        XCTAssertTrue(player.isClosed)
        try await settle("closed") { room.server.nowOpen == 0 }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(room.server.opened, ["1.ts"])
        XCTAssertEqual(room.playback.phase, .idle)
        XCTAssertNil(room.playback.failure)
    }

    /// Plays, fills the screen, and gives up there, where it keeps the channel
    /// for Retry.
    private func failAtFullScreen(_ room: Room) async throws {
        try await watch(1, in: room)
        try await open(room)
        room.server.refusals = Array(repeating: 404, count: 20)
        room.server.dropAll()
        try await settle("it gives up", within: 20) { room.player.failure != nil }
        room.server.refusals = []
    }

    func testRetryDoesntOpenAnotherAccountsChannel() async throws {
        let room = try await Room(self)
        try await failAtFullScreen(room)
        let opened = room.server.opened.count
        room.account = ["lantern"]
        room.player.retry()
        let message = LiveBroadcastPlayer.message(for: .noAddress, hadPicture: false)
        try await settle("it has nowhere to go") { room.player.failure == message }
        XCTAssertEqual(room.server.opened.count, opened)
    }

    func testRetryOpensAChannelWithANewName() async throws {
        let room = try await Room(self)
        try await failAtFullScreen(room)
        room.refreshed[channel(1).id] = channel(1, "Harbour v Lantern")
        room.player.retry()
        try await settle("it plays") { room.hasPicture && room.player.isPlaying }
    }

    /// It's changed on another device while the channel plays.
    func testReconnectingUsesTheNewPassword() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        room.password = "tide-new"
        room.server.dropAll()
        try await settle("opened again", within: 15) { room.server.opened.count == 2 && room.hasPicture }
        XCTAssertEqual(room.server.passwords, [Self.password, "tide-new"])
        XCTAssertEqual(room.server.opened, ["1.ts", "1.ts"])
        XCTAssertEqual(room.server.mostOpen, 1)
    }

    /// Four seconds of picture and then nothing, over and over. The wait
    /// before it's noticed isn't steady play.
    func testAStreamThatKeepsStallingRunsOutOfTries() async throws {
        let room = try await Room(self) {
            $0.steadyPlay = 6
            $0.stall = 3
            $0.reconnecting = [0.1]
            $0.dryAllowed = 100
        }
        room.paths = [".ts"]
        room.server.isHeld = true
        try await watch(1, in: room)
        try await settle("it gives up", within: 40) { room.playback.failure != nil }
        XCTAssertEqual(room.server.opened, ["1.ts", "1.ts"])
    }

    /// One address is gone and the other's server has a moment's trouble. The
    /// one that's gone, asked again, would have counted for both.
    func testAnAddressThatIsGoneCountsOnce() async throws {
        let room = try await Room(self)
        room.server.refusals = [404, 503]
        try await watch(1, in: room)
        XCTAssertEqual(room.server.opened, ["1.ts", "1.m3u8", "1.m3u8"])
    }

    // MARK: What the engine says went wrong

    private func refuse(_ room: Room, with status: Int) {
        room.player.controller.engine.debugReceiveEvent("log-message", data: ["prefix": "ffmpeg/http", "level": "warn",
                                                                              "text": "HTTP error \(status) Refused\n"])
    }

    /// A 403 has it try under Lucid's own name, so the next name says whether
    /// the failure was taken for one.
    func testAnErrorThatWasPutRightExplainsNothingLater() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        let engine = room.player.controller.engine
        refuse(room, with: 403)
        XCTAssertEqual(engine.broadcastRefusal, 403)
        engine.debugReceiveProperty("demuxer-cache-state", value: ["cache-end": 1_000_000.0])
        engine.debugReceiveEvent("end-file", data: ["reason": 4, "error": -17])
        try await settle("opened again") { room.server.opened.count == 2 && room.hasPicture }
        XCTAssertTrue(room.server.agents.allSatisfy { $0.hasPrefix("Vivid/") }, "\(room.server.agents)")
    }

    func testAnErrorThatEndsItIsStillWhy() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        refuse(room, with: 403)
        room.player.controller.engine.debugReceiveEvent("end-file", data: ["reason": 4, "error": -17])
        try await settle("opened again") { room.server.opened.count == 2 && room.hasPicture }
        XCTAssertFalse(room.server.agents.last?.hasPrefix("Vivid/") ?? true, "\(room.server.agents)")
    }

    // MARK: What it says and what it doesn't

    func testItSaysTheChannelAndWhatsOn() async throws {
        let room = try await Room(self)
        let news = channel(1)
        try await watch(1, in: room)
        var words = LiveBroadcastCaption(room.player)
        XCTAssertEqual(words.title, "Harbour News")
        XCTAssertNil(words.channel)
        room.shows = [LiveProgramme(channelID: news.id, start: .now.addingTimeInterval(-600), end: .now.addingTimeInterval(600),
                                    title: LiveTitle(id: "e1", kind: .movie, title: "Evening Report"), episode: nil)]
        try await settle("the guide arrives", within: 8) { room.playback.programme?.title.title == "Evening Report" }
        words = LiveBroadcastCaption(room.player)
        XCTAssertEqual(words.title, "Evening Report")
        XCTAssertEqual(words.channel, "Harbour News")
        XCTAssertEqual(room.playback.minutesLeft, 10)

        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo
        XCTAssertEqual(info?[MPMediaItemPropertyTitle] as? String, "Evening Report")
        XCTAssertEqual(info?[MPMediaItemPropertyArtist] as? String, "Harbour News")
        XCTAssertEqual(info?[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, true)
        XCTAssertTrue(MPRemoteCommandCenter.shared().pauseCommand.isEnabled)
        room.playback.stop()
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertFalse(MPRemoteCommandCenter.shared().pauseCommand.isEnabled)
    }

    /// An event channel goes by its event, and a refresh brings the next one.
    func testARefreshGivesAChannelItsNewNameWithoutOpeningItAgain() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        XCTAssertEqual(LiveBroadcastCaption(room.player).title, "Harbour News")
        room.refreshed[channel(1).id] = channel(1, "Harbour v Lantern")
        try await settle("its new name", within: 8) { room.playback.channel?.name == "Harbour v Lantern" }
        XCTAssertEqual(LiveBroadcastCaption(room.player).title, "Harbour v Lantern")
        XCTAssertEqual(room.playback.programme?.title.title, "Harbour v Lantern")
        XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Harbour v Lantern")
        XCTAssertTrue(room.player.isPlaying)
        XCTAssertEqual(room.server.opened, ["1.ts"])
    }

    /// The clip has sound and subtitles in English and in French.
    func testAPickIsKeptWhenTheStreamComesBack() async throws {
        let room = try await Room(self, clip: "v3_h264_tracks")
        try await watch(1, in: room)
        let player = room.player
        try await settle("both of each") { player.audioTracks.count == 2 && player.subtitleTracks.count == 2 }
        // Whatever it starts with on this device, the others are picked.
        let usualSound = player.audioID, usualSubtitles = player.subtitleID
        let sound = try XCTUnwrap(player.audioTracks.last { $0.trackId != usualSound })
        let subtitles = try XCTUnwrap(player.subtitleTracks.last { $0.trackId != usualSubtitles })
        player.selectAudio(sound)
        player.selectSubtitle(subtitles)
        let engine = player.controller.engine
        try await settle("both are on") {
            engine.activeAudioTrackIndex == Int(sound.trackId) && engine.activeSubtitleTrackIndex == Int(subtitles.trackId)
        }

        room.server.dropAll()
        try await settle("noticed", within: 15) { room.isReconnecting }
        XCTAssertTrue(player.audioTracks.isEmpty)
        try await settle("back") { room.hasPicture }
        XCTAssertEqual(room.server.opened.count, 2)
        XCTAssertEqual(player.audioID, sound.trackId)
        try await settle("on in the new stream") {
            engine.activeAudioTrackIndex == Int(sound.trackId) && engine.activeSubtitleTrackIndex == Int(subtitles.trackId)
        }
        XCTAssertEqual(player.subtitleID, subtitles.trackId)
    }

    func testTheLoginIsNeverLoggedOrShown() async throws {
        let began = Date()
        let room = try await Room(self)
        room.server.endsAfterClip = 1
        room.server.refusals = [nil, 403, 500, 404, 404, 404, 404]
        try await watch(1, in: room)
        for address in ["http://127.0.0.1:9/live/harbour/\(Self.password)/1.m3u8", "http://harbour.invalid/live/harbour/\(Self.password)/1.m3u8"] {
            let refused = await LiveBroadcastAddress.settle(try XCTUnwrap(URL(string: address)), agent: nil)
            XCTAssertEqual(refused, .failure(.init(status: nil)))
        }
        try await open(room)
        room.player.showsStats = true
        try await settle("stats") { room.player.stats.hasRows }
        var shown = ["\(room.player.stats)", "\(LiveBroadcastCaption(room.player))",
                     "\(MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:])"]
        try await settle("the panel", within: 20) { room.player.failure != nil }
        shown.append(room.player.failure ?? "")
        let report = try XCTUnwrap(PlaybackSessionRecorder.shared.latest())
        shown.append(String(decoding: try XCTUnwrap(PlaybackSessionRecorder.encode(report)), as: UTF8.self))
        XCTAssertThrowsError(try VividLoadSpec(broadcast: XCTUnwrap(URL(string: "ftp://h/\(Self.password)")), agent: nil)) {
            shown.append("\($0) \($0.localizedDescription)")
        }
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let logged = try store.getEntries(at: store.position(date: began)).map(\.composedMessage)
        XCTAssertTrue(logged.contains { $0.contains("Live stream lost") }, "the log was read")
        for text in shown + logged {
            XCTAssertFalse(text.contains(Self.password), text)
            XCTAssertFalse(text.contains("/live/harbour"), text)
        }
    }

    // MARK: What it really is

    func testThePillsSayWhatsBeingDecoded() async throws {
        let room = try await Room(self)
        try await watch(1, in: room)
        try await settle("all three") { room.player.format.words.count == 3 }
        XCTAssertEqual(room.player.format.words, ["180p", String(localized: "\("24") fps").uppercased(), String(localized: "Mono")])
        try await watch(2, in: room)
        try await settle("the next channel's") { room.player.format.words.count == 3 }
    }

    #if os(tvOS)
    /// A TV with Match Content on, which the simulator can't be.
    func testTheTVIsMatchedOnceAtFullScreenAndPutBack() async throws {
        typealias Criteria = VividPlayerDisplayCriteria
        var preferred: AVDisplayCriteria?
        var asked = 0
        Criteria.forgetWrittenIdentityForTesting()
        Criteria.displayManagerForTesting = { _ in
            .init(isMatchingEnabled: { true }, preferredCriteria: { preferred }, setPreferredCriteria: { preferred = $0; asked += 1 })
        }
        addTeardownBlock { @MainActor in
            Criteria.displayManagerForTesting = nil
            Criteria.forgetWrittenIdentityForTesting()
        }
        let room = try await Room(self)
        try await watch(1, in: room)
        try await settle("its rate is known") { room.player.reading.rate == 24 }
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(asked, 0, "never for the preview")

        try await open(room)
        try await settle("the TV is asked") { asked > 0 }
        XCTAssertEqual(Criteria.writtenIdentityForTesting?.rate, 24)
        XCTAssertEqual(Criteria.writtenIdentityForTesting?.range, .sdr)
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(asked, 1)

        room.playback.returnToPreview()
        try await settle("shrunk") { room.playback.phase == .preview }
        XCTAssertEqual(Criteria.writtenIdentityForTesting?.rate, 60)
        XCTAssertEqual(asked, 2)
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(asked, 2)
        room.playback.stop()
        XCTAssertNil(preferred, "the TV is let go")
    }
    #endif

    // MARK: A bad line

    func testItGathersMoreEachTimeItRunsDry() async throws {
        let room = try await Room(self) {
            $0.gettingGoing = 0
            $0.cushions = [0.5, 1.5]
        }
        try await watch(1, in: room)
        for cushion in ["0.500000", "1.500000"] {
            room.server.isHeld = true
            try await settle("it ran dry", within: 15) { room.player.isWaiting }
            let core = try XCTUnwrap(room.player.controller.engine.surface.core)
            try await Task.sleep(for: .milliseconds(200))
            let wait = try await withCheckedThrowingContinuation { continuation in
                core.getPropertyAsync("cache-pause-wait") { continuation.resume(with: $0) }
            }
            XCTAssertEqual(wait, cushion)
            room.server.isHeld = false
            try await settle("it carries on") { !room.player.isWaiting }
        }
        XCTAssertEqual(room.server.opened, ["1.ts"], "on the same stream")
    }

    /// FFmpeg's own way with a piece that isn't there yet is to leave it out.
    func testALatePieceIsAskedForAgain() async throws {
        let room = try await Room(self)
        room.paths = [".m3u8"]
        room.server.late = [5, 7]
        try await watch(1, in: room)
        XCTAssertEqual(room.server.pieces.first, 2, "the oldest one listed, as they're so short")
        try await settle("the late ones come", within: 15) { room.server.pieces.contains(8) }
        XCTAssertEqual(Array(room.server.pieces.prefix(9)), [2, 3, 4, 5, 5, 6, 7, 7, 8])
        XCTAssertEqual(room.server.opened, ["1.m3u8"])
        XCTAssertFalse(room.player.isWaiting, "what was in hand covered it")
    }

    func testTooManyStopsMoveItToItsOtherAddress() async throws {
        let room = try await Room(self) {
            $0.gettingGoing = 0
            $0.dryAllowed = 0
            $0.provesItself = 60
        }
        try await watch(1, in: room)
        room.server.isHeld = true
        try await settle("it moves", within: 15) { room.isReconnecting }
        room.server.isHeld = false
        try await settle("a picture") { room.hasPicture }
        XCTAssertEqual(room.server.opened, ["1.ts", "1.m3u8"])
        XCTAssertEqual(room.server.mostOpen, 1)
        // The other address is no better, so it's the line. It stays put.
        room.server.isHeld = true
        try await settle("it ran dry again", within: 15) { room.player.isWaiting }
        room.server.isHeld = false
        try await settle("it carries on") { !room.player.isWaiting }
        XCTAssertEqual(room.server.opened.count, 2)
        // Joining it again after a pause is no reason to go back. One the
        // viewer makes carries on where it was, and a call's joins it again.
        room.player.controller.pause()
        try await settle("paused") { room.player.isPaused }
        try await Task.sleep(for: .milliseconds(500))
        room.player.play()
        try await settle("a fresh picture") { room.server.opened.count == 3 && room.hasPicture }
        XCTAssertEqual(room.server.opened.last, "1.m3u8")

        try await watch(2, in: room)
        XCTAssertEqual(room.server.opened.last, "2.ts", "the second address stopped too, so it isn't remembered")
    }

    func testWhatPlaysWithoutStoppingGoesFirstNextTime() async throws {
        let room = try await Room(self) {
            $0.gettingGoing = 0
            $0.dryAllowed = 0
            $0.provesItself = 0.5
        }
        try await watch(1, in: room)
        room.server.isHeld = true
        try await settle("it moves", within: 15) { room.isReconnecting }
        room.server.isHeld = false
        try await settle("a picture") { room.hasPicture }
        try await Task.sleep(for: .seconds(2))
        try await watch(2, in: room)
        XCTAssertEqual(room.server.opened, ["1.ts", "1.m3u8", "2.m3u8"])
    }

    /// It opens sooner, and is never counted after it has closed.
    func testTheEndlessStreamGoesFirstHoweverManyTheAccountAllows() async throws {
        let room = try await Room(self)
        room.allowance = 5
        try await watch(1, in: room)
        try await watch(2, in: room)
        XCTAssertEqual(room.server.opened, ["1.ts", "2.ts"])
    }

    func testAnHLSViewerWhoIsStillCountedIsAskedForOnce() async throws {
        let room = try await Room(self)
        room.allowance = 5
        room.paths = [".m3u8", ".ts"]
        try await watch(1, in: room)
        try await watch(2, in: room)
        // The service still counts the last viewer. Not twice, though.
        room.server.refusals = [458]
        try await watch(3, in: room)
        try await watch(4, in: room)
        XCTAssertEqual(room.server.opened, ["1.m3u8", "2.m3u8", "3.m3u8", "3.m3u8", "4.ts"])
        XCTAssertLessThanOrEqual(room.server.mostOpen, 2, "the old one may still be closing")
    }

    /// Some services list HLS and don't give it.
    func testAServiceThatRefusesHLSPlaysAsOneStream() async throws {
        let room = try await Room(self)
        room.allowance = 5
        room.paths = [".m3u8", ".ts"]
        room.server.refusals = [403, 403]
        try await watch(1, in: room)
        XCTAssertEqual(room.server.opened, ["1.m3u8", "1.m3u8", "1.ts"], "under both of Vivid's names first")
        try await watch(2, in: room)
        XCTAssertEqual(room.server.opened.last, "2.ts")
    }

    func testHowFarBehindLiveItStarts() {
        func behind(_ piece: Double, _ listed: Int) -> Int { LiveBroadcastPlaylist(piece: piece, listed: listed).piecesBehind }
        XCTAssertEqual(LiveBroadcastPlaylist().piecesBehind, 3, "nothing known")
        XCTAssertEqual(behind(10, 6), 3)
        XCTAssertEqual(behind(6, 5), 3)
        XCTAssertEqual(behind(2, 10), 7, "short pieces need more of them")
        XCTAssertEqual(behind(2, 7), 6, "not the oldest, which is about to go")
        XCTAssertEqual(behind(4, 3), 3, "unless there'd be too little without it")
        XCTAssertEqual(behind(10, 3), 2)
        XCTAssertEqual(behind(10, 1), 1)

        let text = "HTTP/1.1 200 OK\r\n\r\n#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:5.760,\na.ts\n#EXTINF:6.24, News, at six\nb.ts\n"
        XCTAssertEqual(LiveBroadcastPlaylist(text), LiveBroadcastPlaylist(piece: 6, listed: 2))
        XCTAssertEqual(LiveBroadcastPlaylist("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nhigh.m3u8"), LiveBroadcastPlaylist())
    }

    /// A playlist is read to its end, and a stream that never ends isn't.
    func testHowMuchOfAnAnswerIsRead() {
        func isWhole(_ text: String) -> Bool { LiveBroadcastAddress.isWhole(Data(text.utf8)) }
        XCTAssertFalse(isWhole("HTTP/1.1 200 OK\r\nContent-"))
        XCTAssertTrue(isWhole("HTTP/1.1 302 Found\r\nLocation: /a\r\n\r\n"))
        XCTAssertTrue(isWhole("HTTP/1.1 458 Busy\r\n\r\n"))
        XCTAssertFalse(isWhole("HTTP/1.1 200 OK\r\n\r\n"))
        XCTAssertTrue(isWhole("HTTP/1.1 200 OK\r\n\r\nG@@@@@@@@@@@@@@@@@@"))
        XCTAssertFalse(isWhole("HTTP/1.1 200 OK\r\nContent-Length: 40\r\n\r\n#EXTM3U\n#EXTINF:6,\n"))
        XCTAssertTrue(isWhole("HTTP/1.1 200 OK\r\ncontent-length: 19\r\n\r\n#EXTM3U\n#EXTINF:6,\n"))
        XCTAssertFalse(isWhole("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n13\r\n#EXTM3U\n#EXTINF:6,\n"))
        XCTAssertTrue(isWhole("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n13\r\n#EXTM3U\n#EXTINF:6,\n\r\n0\r\n\r\n"))
        // A playlist's first word in two chunks still says it's one.
        let split = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\n#EXT\r\nf\r\nM3U\n#EXTINF:6,\n\r\n"
        XCTAssertFalse(isWhole(split))
        XCTAssertTrue(isWhole(split + "0\r\n\r\n"))
        // And something that's over before a word can be made out is over.
        XCTAssertTrue(isWhole("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nBusy\r\n0\r\n\r\n"))
    }

    /// Each length is split between two chunks.
    func testAPlaylistSentInChunksIsPutTogether() {
        let playlist = "#EXTM3U\n" + (0..<10).map { "#EXTINF:2.000,\nseg\($0).ts\n" }.joined()
        var sent = "HTTP/1.1 200 OK\r\nTransfer-Encoding: Chunked\r\n\r\n", rest = Substring(playlist)
        while !rest.isEmpty {
            let size = rest.count == playlist.count ? 11 : 23
            let part = rest.prefix(size)
            sent += String(part.count, radix: 16) + ";note=1\r\n" + part + "\r\n"
            rest = rest.dropFirst(size)
        }
        sent += "0\r\n\r\n"
        XCTAssertEqual(LiveBroadcastPlaylist(sent).listed, 0, "or this proves nothing")
        let body = LiveBroadcastAddress.body(of: Data(sent.utf8))
        XCTAssertEqual(String(decoding: body, as: UTF8.self), playlist)
        XCTAssertEqual(LiveBroadcastPlaylist(playlist), LiveBroadcastPlaylist(piece: 2, listed: 10))
        XCTAssertEqual(LiveBroadcastAddress.body(of: Data("HTTP/1.1 200 OK\r\n\r\n\(playlist)".utf8)), Data(playlist.utf8))
        // Cut short, it gives what there is.
        let cut = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nff\r\n#EXTM3U\n"
        XCTAssertEqual(LiveBroadcastAddress.body(of: Data(cut.utf8)), Data("#EXTM3U\n".utf8))
        XCTAssertEqual(LiveBroadcastAddress.body(of: Data("HTTP/1.1 200 OK".utf8)), Data())
    }

    // MARK: What the page sees

    func testThePageHearsEveryState() async throws {
        let room = try await Room(self)
        XCTAssertEqual(room.playback.state, .off)
        room.playback.press(channel(1))
        XCTAssertEqual(room.playback.state, .opening)
        try await settle("playing") { room.playback.state == .playing }
        room.playback.togglePause()
        try await settle("paused") { room.playback.state == .paused }
        room.playback.togglePause()
        try await settle("playing again") { room.playback.state == .playing }
        room.server.dropAll()
        try await settle("reconnecting", within: 15) { room.playback.state == .reconnecting }
        try await settle("back") { room.playback.state == .playing }
        room.server.refusals = [404, 404]
        room.playback.press(channel(2))
        let message = String(localized: "This channel isn’t available at the moment.")
        try await settle("failed") { room.playback.state == .failed(message) }
        XCTAssertNil(room.playback.channel)
        room.playback.stop()
        XCTAssertEqual(room.playback.state, .off)
    }

    /// Without a playlist the page is the page, down to its last view.
    func testWithoutAPlaylistItAddsNothingToThePage() async throws {
        let room = try await Room(self)
        room.hasPlaylists = false
        let window = UIWindow(windowScene: try await TestWindowScene.connected())
        defer { window.isHidden = true }
        func views(_ root: some View) async throws -> [String] {
            window.rootViewController = UIHostingController(rootView: root)
            window.isHidden = false
            try await Task.sleep(for: .milliseconds(200))
            func names(_ view: UIView) -> [String] { ["\(type(of: view)) \(view.frame)"] + view.subviews.flatMap(names) }
            return names(try XCTUnwrap(window.rootViewController?.view)).dropFirst().map { $0 }
        }
        let page = Color.black.overlay { Text(verbatim: "Guide").livePreviewSlot(cornerRadius: 12) }
        let alone = try await views(page)
        let hosted = try await views(LiveBroadcastHost(playback: room.playback) { page }.environment(room.router))
        XCTAssertEqual(hosted, alone)
        room.hasPlaylists = true
        let withOne = try await views(LiveBroadcastHost(playback: room.playback) { page }.environment(room.router))
        XCTAssertNotEqual(withOne, alone, "or this proves nothing")
        XCTAssertTrue(room.players.isEmpty)
    }

    // MARK: Everything else as it was

    /// What a film, an episode, a download or one of Vivid's own channels
    /// opens with. The values are the engine's own, read back after a load on
    /// the build before live TV.
    func testATitlesLoadIsUntouched() async throws {
        let film = try VividLoadSpec(directURL: XCTUnwrap(URL(string: "http://127.0.0.1:9/stream.mkv?Static=true")),
                                     headers: ["X-Test": "a,b"], startPosition: 0, audioOnly: false, panelIsInHDRMode: false)
        XCTAssertFalse(film.options.isLiveBroadcast)
        let read = try await engineOptions(after: film)
        XCTAssertEqual(read, Self.titleOptions)
        let broadcast = try VividLoadSpec(broadcast: XCTUnwrap(URL(string: "http://127.0.0.1:9/1.ts")), agent: "Vivid/1",
                                          panelIsInHDRMode: false)
        let live = try await engineOptions(after: broadcast)
        for option in LiveBroadcastEngine.options(for: nil) where Self.titleOptions[option.name] != nil {
            XCTAssertNotEqual(live[option.name], Self.titleOptions[option.name], option.name)
        }
        // And Lucid reads what an HLS channel asks for as it was meant.
        let pieces = try await engineOptions(after: VividLoadSpec(
            broadcast: XCTUnwrap(URL(string: "http://127.0.0.1:9/1.m3u8")), agent: nil, playlist: .init(piece: 2, listed: 10),
            panelIsInHDRMode: false))
        XCTAssertEqual(pieces["network-timeout"], "20.000000")
        // It holds nothing behind the picture, and a memory warning's floor
        // for a title would be more than that.
        XCTAssertEqual(LiveBroadcastEngine.memory.backBytes, 0)
        XCTAssertEqual(pieces["demuxer-lavf-o"], "live_start_index=-7,seg_max_retry=1")
        XCTAssertEqual(pieces["stream-lavf-o"]?.contains("404,408,425,5xx"), true, pieces["stream-lavf-o"] ?? "")
    }

    /// A stretch of a channel's past has the room a film has, and is never
    /// asked for in parts.
    func testWhatAPastProgrammeOpensWith() async throws {
        for past in [LiveBroadcastPlaylist.Past.stream, .pieces] {
            let read = try await engineOptions(after: VividLoadSpec(
                broadcast: XCTUnwrap(URL(string: "http://127.0.0.1:9/1.ts")), agent: nil, playlist: .init(past: past), panelIsInHDRMode: false))
            XCTAssertEqual(read["stream-lavf-o"]?.contains("seekable=0"), true, read["stream-lavf-o"] ?? "")
            XCTAssertEqual(read["demuxer-donate-buffer"], "yes")
        }
    }

    /// A player beside others, and what it goes back to on its own.
    func testAPlayerBesideOthersIsStereoAndLeavesWhatTheyShareAlone() async throws {
        let address = try XCTUnwrap(URL(string: "http://127.0.0.1:9/1.ts"))
        let small = try VividLoadSpec(broadcast: address, agent: nil, isSmall: true, panelIsInHDRMode: false)
        let beside = try await engineOptions(after: small, besideOthers: true)
        XCTAssertEqual(beside["audio-spdif"], "")
        XCTAssertEqual(beside["audio-channels"], "stereo")
        let alone = try await engineOptions(after: VividLoadSpec(broadcast: address, agent: nil, panelIsInHDRMode: false))
        XCTAssertEqual(alone["audio-spdif"], "ac3,eac3")
        XCTAssertEqual(alone["audio-channels"], "auto-safe")
        XCTAssertEqual(LiveBroadcastEngine.options(for: nil).map(\.name), LiveBroadcastEngine.options(for: nil, isSmall: true).map(\.name))
    }

    private static let titleOptions: [String: String] = {
        var options = [
            "network-timeout": "30.000000",
            "cache": "yes",
            "cache-pause": "yes",
            "cache-pause-initial": "no",
            "cache-pause-wait": "1.000000",
            "demuxer-readahead-secs": "1.000000",
            "demuxer-donate-buffer": "yes",
            "demuxer-seekable-cache": "auto",
            "demuxer-lavf-analyzeduration": "0.000000",
            "demuxer-lavf-probesize": "0",
            "demuxer-lavf-probe-info": "auto",
            "demuxer-lavf-linearize-timestamps": "auto",
            "demuxer-lavf-o": "",
            "stream-lavf-o": "reconnect=1,reconnect_delay_max=7",
            "user-agent": "libmpv",
            "http-header-fields": "X-Test: a,b",
            "keep-open": "yes",
            "deinterlace": "auto",
            "hr-seek": "default",
            "video-sync": "audio",
            "framedrop": "vo",
            "rebase-start-time": "yes",
            "hls-bitrate": "max",
            "audio-spdif": "ac3,eac3",
            "audio-channels": "auto-safe",
        ]
        #if os(tvOS)
        options["cache-secs"] = "60.000000"
        #else
        options["cache-secs"] = "3600000.000000"
        #endif
        return options
    }()

    private func engineOptions(after spec: VividLoadSpec, besideOthers: Bool = false) async throws -> [String: String] {
        let controller = try VividPlaybackController()
        controller.engine.isBesideOthers = besideOthers
        defer { controller.stop() }
        controller.setMuted(true)
        let window = UIWindow(windowScene: try await TestWindowScene.connected())
        let host = UIViewController()
        window.rootViewController = host
        host.view.addSubview(controller.engine.surface)
        window.isHidden = false
        defer { window.isHidden = true }
        let epoch = controller.beginLoad(spec, shouldPlayWhenReady: false)
        // Nothing listens there. The engine keeps the options it opened with.
        try? await controller.finishLoad(epoch)
        XCTAssertEqual(controller.engine.debugOwnsAudioSession, !besideOthers)
        let core = try XCTUnwrap(controller.engine.surface.core)
        var values: [String: String] = [:]
        for name in Self.titleOptions.keys {
            values[name] = try await withCheckedThrowingContinuation { continuation in
                core.getPropertyAsync("options/\(name)") { continuation.resume(with: $0) }
            }
        }
        return values
    }
}

/// Whether there's a playlist, and the channel's own is still one of them,
/// watched by the page as the store's are.
@MainActor @Observable
private final class Shelf {
    var hasPlaylists = true
    var isListed = true
}

/// A loopback server whose every path is one short clip, over and over with
/// its clock moved on each time, about as fast as it plays. It counts how many
/// it has open. Unchecked because its state is only touched on `queue`.
final class StreamServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "VividTests.broadcasts")
    private let clip: Data
    private var open: [ObjectIdentifier: NWConnection] = [:]
    private var names: [ObjectIdentifier: String] = [:]
    private var state = (opened: [String](), agents: [String](), kept: 0, most: 0, ends: 0, refusals: [Int?](), isHeld: false,
                         late: Set<Int>(), pieces: [Int](), pieceRanges: [String](), began: Date?.none, isSlow: false, passwords: [String](), ranges: [String?]())

    /// What was asked for, in order, such as `1.ts`.
    var opened: [String] { queue.sync { state.opened } }
    var agents: [String] { queue.sync { state.agents } }
    /// The password each request in turn came with.
    var passwords: [String] { queue.sync { state.passwords } }
    /// The part each request in turn asked for, nil for all of it.
    var ranges: [String?] { queue.sync { state.ranges } }
    /// How often a playlist was read where it's kept.
    var kept: Int { queue.sync { state.kept } }
    var mostOpen: Int { queue.sync { state.most } }
    var nowOpen: Int { queue.sync { open.count } }
    /// How many streams end after the clip instead of staying open.
    var endsAfterClip: Int {
        get { queue.sync { state.ends } }
        set { queue.sync { state.ends = newValue } }
    }
    /// Pieces of a real HLS playlist that aren't there the first time they're
    /// asked for. With none, an `.m3u8` is one long stream like the rest.
    var late: Set<Int> {
        get { queue.sync { state.late } }
        set { queue.sync { state.late = newValue } }
    }
    /// The pieces asked for, in order.
    var pieces: [Int] { queue.sync { state.pieces } }
    /// Each time a piece was asked for in part.
    var pieceRanges: [String] { queue.sync { state.pieceRanges } }
    /// Open streams stay open and get nothing.
    var isHeld: Bool {
        get { queue.sync { state.isHeld } }
        set { queue.sync { state.isHeld = newValue } }
    }
    /// A playlist's address takes most of a second to answer.
    var isSlow: Bool {
        get { queue.sync { state.isSlow } }
        set { queue.sync { state.isSlow = newValue } }
    }
    /// The status each request in turn is refused with, nil to play.
    var refusals: [Int?] {
        get { queue.sync { state.refusals } }
        set { queue.sync { state.refusals = newValue } }
    }

    init(clip name: String) throws {
        let bundle = Bundle(for: LiveBroadcastPlayerTests.self)
        clip = try Data(contentsOf: XCTUnwrap(bundle.url(forResource: name, withExtension: "ts")))
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            // Only read and written on `queue`, so the continuation resumes once.
            nonisolated(unsafe) var waiting = true
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, waiting else { return }
                switch state {
                case .ready:
                    guard let port = self.listener.port else { return }
                    waiting = false
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(port.rawValue)")!)
                case .failed(let error):
                    waiting = false
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return connection.cancel() }
                connection.start(queue: self.queue)
                self.receive(connection, Data())
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
        dropAll()
    }

    func dropAll() {
        queue.sync { open.values.forEach { $0.cancel() }; open = [:] }
    }

    /// Ends one channel's streams, such as `1.ts`.
    func drop(_ name: String) {
        queue.sync {
            for (id, _) in names where names[id] == name { open.removeValue(forKey: id)?.cancel() }
        }
    }

    private func receive(_ connection: NWConnection, _ soFar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, complete, error in
            guard let self else { return connection.cancel() }
            let request = soFar + (data ?? Data())
            if let text = String(data: request, encoding: .utf8), text.contains("\r\n\r\n") {
                self.answer(connection, text)
            } else if complete || error != nil {
                connection.cancel()
            } else {
                self.receive(connection, request)
            }
        }
    }

    private func answer(_ connection: NWConnection, _ request: String) {
        let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let name = path.components(separatedBy: "/").last ?? ""
        guard !path.hasPrefix("/kept/") else {
            state.kept += 1
            return state.began == nil && state.late.isEmpty ? play(connection) : list(connection)
        }
        guard !path.hasPrefix("/piece/") else {
            state.pieceRanges += request.components(separatedBy: "\r\n").filter { $0.lowercased().hasPrefix("range:") }
            return piece(connection, Int(name.dropLast(3)) ?? 0)
        }
        state.opened.append(name)
        state.passwords.append(path.components(separatedBy: "/").dropLast().last ?? "")
        names[ObjectIdentifier(connection)] = name
        let agent = request.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("user-agent:") }
        state.ranges.append(request.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("range:") })
        state.agents.append(agent.map { String($0.dropFirst("user-agent:".count)).trimmingCharacters(in: .whitespaces) } ?? "")
        if let status = state.refusals.isEmpty ? nil : state.refusals.removeFirst() {
            let answer = Data("HTTP/1.1 \(status) Refused\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
            return connection.send(content: answer, completion: .contentProcessed { _ in connection.cancel() })
        }
        guard !name.hasSuffix(".m3u8") else {
            let answer = Data("HTTP/1.1 302 Found\r\nLocation: /kept/\(name)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
            return queue.asyncAfter(deadline: .now() + (state.isSlow ? 0.8 : 0)) {
                connection.send(content: answer, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        play(connection)
    }

    /// The last six pieces of two seconds each.
    private func list(_ connection: NWConnection) {
        let began = state.began ?? Date()
        state.began = began
        let first = 2 + Int(Date().timeIntervalSince(began) / 2)
        let lines = ["#EXTM3U", "#EXT-X-TARGETDURATION:2", "#EXT-X-MEDIA-SEQUENCE:\(first)"]
            + (first..<(first + 6)).flatMap { ["#EXTINF:2.0,", "/piece/\($0).ts"] }
        send(Data((lines.joined(separator: "\n") + "\n").utf8), as: "application/vnd.apple.mpegurl", over: connection)
    }

    private func piece(_ connection: NWConnection, _ number: Int) {
        state.pieces.append(number)
        guard state.late.remove(number) == nil else {
            let answer = Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
            return connection.send(content: answer, completion: .contentProcessed { _ in connection.cancel() })
        }
        send(turn(number), as: "video/mp2t", over: connection)
    }

    private func send(_ body: Data, as kind: String, over connection: NWConnection) {
        let head = "HTTP/1.1 200 OK\r\nContent-Type: \(kind)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func play(_ connection: NWConnection) {
        open[ObjectIdentifier(connection)] = connection
        state.most = max(state.most, open.count)
        let ends = state.ends > 0
        if ends { state.ends -= 1 }
        // Any more data is the player hanging up.
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, _, _ in
            self?.open[ObjectIdentifier(connection)] = nil
            connection.cancel()
        }
        let head = Data("HTTP/1.1 200 OK\r\nContent-Type: video/mp2t\r\nConnection: close\r\n\r\n".utf8)
        guard !ends else {
            return connection.send(content: head + clip, completion: .contentProcessed { [weak self] _ in
                self?.open[ObjectIdentifier(connection)] = nil
                connection.cancel()
            })
        }
        connection.send(content: head + turn(0) + turn(1), completion: .contentProcessed { _ in })
        carryOn(connection, from: 2)
    }

    private func carryOn(_ connection: NWConnection, from number: Int) {
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.open[ObjectIdentifier(connection)] != nil else { return }
            guard !self.state.isHeld else { return self.carryOn(connection, from: number) }
            connection.send(content: self.turn(number), completion: .contentProcessed { _ in })
            self.carryOn(connection, from: number + 1)
        }
    }

    /// The clip for the `number`th time: every clock in it two seconds later
    /// each time, and its packets still counting up.
    private func turn(_ number: Int) -> Data {
        guard number > 0 else { return clip }
        var bytes = [UInt8](clip)
        var packets: [Int: Int] = [:]
        for at in stride(from: 0, to: bytes.count - 187, by: 188) where bytes[at + 3] & 0x10 != 0 {
            packets[Int(bytes[at + 1] & 0x1F) << 8 | Int(bytes[at + 2]), default: 0] += 1
        }
        let shift = number * 180_000
        for at in stride(from: 0, to: bytes.count - 187, by: 188) {
            let id = Int(bytes[at + 1] & 0x1F) << 8 | Int(bytes[at + 2]), flags = bytes[at + 3]
            if flags & 0x10 != 0 {
                bytes[at + 3] = flags & 0xF0 | UInt8((Int(flags & 0x0F) + number * packets[id, default: 0]) & 0x0F)
            }
            var body = at + 4
            if flags & 0x20 != 0 {
                if bytes[body] > 0, bytes[body + 1] & 0x10 != 0 {
                    let clock = (0..<4).reduce(0) { $0 << 8 | Int(bytes[body + 2 + $1]) } << 1 | Int(bytes[body + 6] >> 7)
                    let moved = clock + shift
                    for index in 0..<4 { bytes[body + 2 + index] = UInt8(moved >> (25 - 8 * index) & 0xFF) }
                    bytes[body + 6] = UInt8(moved & 1) << 7 | bytes[body + 6] & 0x7F
                }
                body += 1 + Int(bytes[body])
            }
            guard bytes[at + 1] & 0x40 != 0, body + 19 <= at + 188, bytes[body] == 0, bytes[body + 1] == 0, bytes[body + 2] == 1,
                  bytes[body + 3] >= 0xBD else { continue }
            let stamps = bytes[body + 7] >> 6
            if stamps & 2 != 0 { Self.move(&bytes, body + 9, by: shift) }
            if stamps == 3 { Self.move(&bytes, body + 14, by: shift) }
        }
        return Data(bytes)
    }

    private static func move(_ bytes: inout [UInt8], _ at: Int, by shift: Int) {
        let high = Int(bytes[at] >> 1 & 7) << 30 | Int(bytes[at + 1]) << 22 | Int(bytes[at + 2] >> 1) << 15
        let time = (high | Int(bytes[at + 3]) << 7 | Int(bytes[at + 4] >> 1)) + shift
        bytes[at] = bytes[at] & 0xF1 | UInt8(time >> 30 & 7) << 1
        bytes[at + 1] = UInt8(time >> 22 & 0xFF)
        bytes[at + 2] = UInt8(time >> 15 & 0x7F) << 1 | 1
        bytes[at + 3] = UInt8(time >> 7 & 0xFF)
        bytes[at + 4] = UInt8(time & 0x7F) << 1 | 1
    }
}
