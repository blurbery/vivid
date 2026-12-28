import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Live's one player: what a press plays and from where, what follows, what
/// happens to a title that won't play, and how it stays with the timetable.
/// No title is really loaded: each start is recorded and then "played".
@MainActor
final class LivePlaybackTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    // MARK: Fixtures

    private struct Start: Equatable {
        let contentID: String
        let position: Double?
        let fromBeginning: Bool
        let isAutomatic: Bool
    }

    /// Two channels of ten films each, back to back, and the player on them.
    @MainActor
    private final class Room {
        var plans: [String: [LiveProgramme]] = [:]
        private(set) var leftOut: [String] = []
        private(set) var starts: [Start] = []
        private(set) var players: [PlayerViewModel] = []
        private(set) var playback: LivePlayback!
        var last: Start? { starts.last }
        var player: PlayerViewModel { players[players.count - 1] }

        init(_ test: XCTestCase, elapsed: Double = 1_200, length: Double = 3_600, listed: Double? = nil) {
            for channel in ["a", "b"] {
                plans[channel] = Room.plan(channel, first: .now.addingTimeInterval(-elapsed), length: listed ?? length)
            }
            let timetable = LivePlayback.Timetable(
                channels: { [unowned self] in self.plans.keys.sorted() },
                on: { [unowned self] id, date in self.plans[id]?.first { $0.isOn(at: date) } },
                after: { [unowned self] programme in
                    guard let plan = self.plans[programme.channelID] else { return nil }
                    guard let index = plan.firstIndex(where: { $0.id == programme.id }) else {
                        return plan.first { $0.isOn(at: programme.end) }
                    }
                    return plan.indices.contains(index + 1) ? plan[index + 1] : nil
                },
                couldNotPlay: { [unowned self] programme in self.leftOut.append(programme.contentID) }
            )
            playback = LivePlayback(timetable: timetable) { [unowned self] in
                let model = (try? PlayerPolishFixture.make(in: test, position: 0).model) ?? PlayerViewModel()
                model.vividPlaybackController.activateAudioSession = { true }
                model.debugFreshLoadInterceptor = { [unowned self, unowned model] request, origin in
                    self.starts.append(Start(contentID: request.contentId, position: model.testRecorder?.freshResumePosition,
                                             fromBeginning: request.startFromBeginning, isAutomatic: origin.isAutomatic))
                    return true
                }
                self.players.append(model)
                return model
            }
            playback.asksWhoIsWatching = { false }
            test.addTeardownBlock { @MainActor in self.playback.stop() }
        }

        static func plan(_ channel: String, first: Date, length: Double, count: Int = 10) -> [LiveProgramme] {
            (0..<count).map { index in
                let start = first.addingTimeInterval(Double(index) * length)
                return LiveProgramme(channelID: channel, start: start, end: start.addingTimeInterval(length),
                                     title: LiveTitle(id: "\(channel)\(index)", kind: .movie, title: "\(channel) \(index)"),
                                     episode: nil)
            }
        }

        /// The last start opens and shows its first picture.
        func showPicture(length: Double = 3_600) {
            let model = player
            model.isPlaying = true
            model.isLoading = false
            model.duration = length
            model.currentTime = last?.position ?? 0
            model.hasReachedEndOfFile = false
            playback.playerShowedPicture()
        }

        /// Time passes for the title and the clock alike, by moving the
        /// timetable back instead of waiting.
        func pass(_ seconds: Double, playing: Bool = true) {
            for (channel, plan) in plans {
                plans[channel] = plan.map {
                    LiveProgramme(channelID: $0.channelID, start: $0.start.addingTimeInterval(-seconds),
                                  end: $0.end.addingTimeInterval(-seconds), title: $0.title, episode: $0.episode)
                }
            }
            playback.shiftProgrammeForTesting(by: -seconds)
            if playing { player.currentTime += seconds }
            playback.describeForTesting(position: player.currentTime, duration: player.duration)
        }
    }

    private func settle(_ what: String, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), what)
    }

    private func open(_ room: Room) async throws {
        room.playback.expand()
        try await settle("full screen") { room.playback.phase == .fullScreen }
    }

    // MARK: Pressing

    func testTheFirstPressJoinsTheChannelAndTheSecondOpensIt() async throws {
        let room = Room(self, elapsed: 1_200)
        room.playback.press(channel: "a")
        XCTAssertEqual(room.playback.phase, .preview)
        XCTAssertEqual(room.playback.channelID, "a")
        XCTAssertFalse(room.playback.hasPicture)
        XCTAssertFalse(room.playback.isPaused, "a title that's opening isn't paused")
        XCTAssertTrue(room.playback.isWithTimetable)
        XCTAssertEqual(room.playback.minutesLeft, 40)
        XCTAssertEqual(room.last?.contentID, "a0")
        XCTAssertEqual(try XCTUnwrap(room.last?.position), 1_200, accuracy: 2)
        XCTAssertEqual(room.last?.fromBeginning, false)

        room.showPicture()
        XCTAssertTrue(room.playback.hasPicture)
        room.playback.press(channel: "a")
        XCTAssertTrue(room.playback.isFullScreen)
        try await settle("grown") { room.playback.phase == .fullScreen }
        room.playback.returnToPreview()
        try await settle("shrunk") { room.playback.phase == .preview }
        XCTAssertEqual(room.starts.count, 1, "neither move loads anything")
        XCTAssertEqual(room.players.count, 1)
    }

    func testPressingAChannelThatsAFewSecondsLateOpensIt() throws {
        let room = Room(self, elapsed: 3_590)
        room.playback.press(channel: "a")
        room.showPicture()
        // The timetable has moved on, the picture hasn't quite.
        room.pass(12, playing: false)
        XCTAssertTrue(room.playback.isWithTimetable)
        room.playback.press(channel: "a")
        XCTAssertTrue(room.playback.isFullScreen)
        XCTAssertEqual(room.starts.count, 1)
    }

    func testTappingAroundLandsOnTheLastChannel() throws {
        let room = Room(self)
        for channel in ["a", "b", "a", "b", "a", "b"] { room.playback.press(channel: channel) }
        XCTAssertEqual(room.playback.channelID, "b")
        XCTAssertEqual(room.last?.contentID, "b0")
        XCTAssertEqual(room.players.count, 1, "one player for all of it")
        XCTAssertFalse(room.playback.hasPicture)
        XCTAssertTrue(room.playback.artworkStandsIn, "no other title's picture shows")
    }

    func testStartingOverAndGoingBackToLive() throws {
        let room = Room(self, elapsed: 1_200)
        room.playback.press(channel: "a")
        room.showPicture()
        room.playback.startOver(channel: "a")
        XCTAssertEqual(room.last, Start(contentID: "a0", position: nil, fromBeginning: true, isAutomatic: false))
        XCTAssertFalse(room.playback.isWithTimetable)
        XCTAssertEqual(room.playback.minutesLeft, 60)
        room.showPicture()
        // The timetable moves on without it. Its row still names it, so a
        // press there opens it.
        room.pass(2_500)
        room.playback.press(channel: "a")
        XCTAssertTrue(room.playback.isFullScreen)
        XCTAssertEqual(room.starts.count, 2)
        room.pass(-2_500)
        room.playback.backToLive(channel: "a")
        XCTAssertTrue(room.playback.isWithTimetable)
        XCTAssertEqual(try XCTUnwrap(room.last?.position), 1_200, accuracy: 2)
    }

    func testALaterTitlePlaysFromItsBeginning() throws {
        let room = Room(self)
        let later = try XCTUnwrap(room.plans["a"]?[3])
        room.playback.play(later)
        XCTAssertEqual(room.last, Start(contentID: "a3", position: nil, fromBeginning: true, isAutomatic: false))
        XCTAssertFalse(room.playback.isWithTimetable)
        room.playback.play(later)
        XCTAssertTrue(room.playback.isFullScreen, "the second press opens it")
    }

    // MARK: The clock

    /// The engine stops a moment before it says a title has ended.
    func testATitleThatPlayedOutIsntPaused() throws {
        let room = Room(self, elapsed: 1_200)
        room.playback.press(channel: "a")
        room.showPicture()
        XCTAssertFalse(room.playback.isPaused)
        room.player.isPlaying = false
        XCTAssertTrue(room.playback.isPaused)
        room.player.currentTime = 3_599
        XCTAssertFalse(room.playback.isPaused)
    }

    func testPausingLeavesTheTimetableAndMinutesCountDown() throws {
        let room = Room(self, elapsed: 1_200)
        room.playback.press(channel: "a")
        room.showPicture()
        room.pass(55)
        XCTAssertEqual(room.playback.minutesLeft, 40, "40 to 39 comes a minute after")
        room.pass(10)
        XCTAssertEqual(room.playback.minutesLeft, 39)
        XCTAssertTrue(room.playback.isWithTimetable)
        room.player.isPlaying = false
        XCTAssertTrue(room.playback.isPaused)
        room.pass(30, playing: false)
        XCTAssertTrue(room.playback.isWithTimetable, "a moment's pause isn't leaving")
        room.pass(30, playing: false)
        XCTAssertFalse(room.playback.isWithTimetable)
        XCTAssertEqual(room.playback.minutesLeft, 39, "a paused title has as much left as before")
    }

    // MARK: What follows

    func testThePreviewRollsOnWhateverAutoPlaySays() throws {
        for autoPlay in [true, false] {
            let room = Room(self, elapsed: 3_598)
            room.playback.press(channel: "a")
            PlayerSettings.shared.setAutoPlayNextEpisode(autoPlay)
            room.showPicture()
            room.pass(3)
            room.playback.playerReachedEnd(sleepTimerStopped: false)
            XCTAssertEqual(room.last, Start(contentID: "a1", position: nil, fromBeginning: true, isAutomatic: true))
            XCTAssertEqual(room.playback.programme?.title.id, "a1")
            XCTAssertTrue(room.playback.isWithTimetable)
            XCTAssertEqual(room.playback.phase, .preview)
            XCTAssertTrue(room.playback.followsOn)
        }
    }

    func testTheSameTitleTwiceInARowPlaysTwice() throws {
        let room = Room(self, elapsed: 3_598)
        room.plans["a"] = room.plans["a"]?.map {
            LiveProgramme(channelID: $0.channelID, start: $0.start, end: $0.end,
                          title: LiveTitle(id: "same", kind: .movie, title: "Same"), episode: nil)
        }
        room.playback.press(channel: "a")
        room.showPicture()
        let first = room.playback.programme?.id
        room.playback.playerReachedEnd(sleepTimerStopped: false)
        XCTAssertEqual(room.starts.map(\.contentID), ["same", "same"])
        XCTAssertNotEqual(room.playback.programme?.id, first)
        room.playback.playerReachedEnd(sleepTimerStopped: false)
        XCTAssertEqual(room.starts.count, 3)
    }

    func testTheSleepTimerEndsLive() throws {
        let room = Room(self)
        room.playback.press(channel: "a")
        room.showPicture()
        room.playback.playerReachedEnd(sleepTimerStopped: true)
        XCTAssertEqual(room.playback.phase, .idle)
        XCTAssertNil(room.playback.player)
        XCTAssertEqual(room.starts.count, 1)
    }

    /// Opening each title takes a moment, and nothing makes that up: every
    /// title starts at its beginning, as the one before ends. Only a channel
    /// a quarter of an hour behind passes titles over, and only between two.
    func testALongRunNeverMissesABeginningAndNeverFallsFarBehind() throws {
        let room = Room(self, elapsed: 0, length: 120)
        room.plans["a"] = Room.plan("a", first: .now, length: 120, count: 2_000)
        room.playback.press(channel: "a")
        var worst = 0.0
        for _ in 0..<1_500 {
            room.showPicture(length: 120)
            // Each title takes three seconds to open and then plays out.
            room.pass(3, playing: false)
            room.pass(120)
            XCTAssertTrue(room.playback.isWithTimetable)
            room.playback.playerReachedEnd(sleepTimerStopped: false)
            worst = max(worst, abs(Date.now.timeIntervalSince(try XCTUnwrap(room.playback.programme).start)))
        }
        XCTAssertTrue(room.starts.dropFirst().allSatisfy { $0.fromBeginning && $0.position == nil })
        XCTAssertLessThanOrEqual(worst, LivePlayback.furthestBehind + 5)
        let places = room.starts.compactMap { Int($0.contentID.dropFirst()) }
        let steps = zip(places, places.dropFirst()).map { $1 - $0 }
        XCTAssertTrue(steps.allSatisfy { $0 >= 1 }, "never the same title again")
        XCTAssertEqual(steps.prefix(290).max(), 1, "small drift passes nothing over")
        XCTAssertTrue((4...5).contains(steps.filter { $0 > 1 }.count), "it catches up once in a quarter of an hour's drift")
        XCTAssertEqual(room.players.count, 1)
    }

    /// A viewer who has moved about gets each title from its beginning.
    func testOffTheTimetableTheNextTitleStartsAtItsBeginning() throws {
        let room = Room(self, elapsed: 1_200)
        room.playback.press(channel: "a")
        room.showPicture()
        room.pass(600, playing: false)
        XCTAssertFalse(room.playback.isWithTimetable)
        room.pass(2_400)
        room.playback.playerReachedEnd(sleepTimerStopped: false)
        XCTAssertEqual(room.last, Start(contentID: "a1", position: nil, fromBeginning: true, isAutomatic: true))
        XCTAssertFalse(room.playback.isWithTimetable)
    }

    /// Files aren't as long as they're listed. The next title starts at its
    /// beginning as the one before ends, early or late, and a viewer who only
    /// watched hasn't left the channel.
    func testTheNextTitleStartsAtOnceFromItsBeginningEarlyOrLate() throws {
        for difference in [-40.0, -12, 40, 400] {
            let room = Room(self, elapsed: 3_000)
            room.playback.press(channel: "a")
            room.showPicture(length: 3_600 + difference)
            room.pass(600 + difference)
            room.playback.playerReachedEnd(sleepTimerStopped: false)
            XCTAssertEqual(room.last, Start(contentID: "a1", position: nil, fromBeginning: true, isAutomatic: true), "\(difference)")
            XCTAssertEqual(room.starts.count, 2, "\(difference): nothing waits")
            XCTAssertTrue(room.playback.isWithTimetable, "\(difference)")
            XCTAssertEqual(room.playback.minutesLeft, 60, "\(difference)")
            room.showPicture()
            room.pass(300)
            XCTAssertTrue(room.playback.isWithTimetable, "\(difference)")
            // The page gives the times it's really on.
            let airing = try XCTUnwrap(room.playback.airing)
            XCTAssertEqual(airing.id, room.plans["a"]?[1].id)
            XCTAssertEqual(airing.start.timeIntervalSinceNow, -300, accuracy: LivePlayback.airingSlack)
            XCTAssertEqual(airing.end.timeIntervalSinceNow, 3_300, accuracy: LivePlayback.airingSlack)
            // A pause is the viewer's own doing.
            room.pass(100, playing: false)
            XCTAssertFalse(room.playback.isWithTimetable, "\(difference)")
        }
    }

    /// Far behind, it moves to the title listed nearest to now, and plays
    /// that from its beginning.
    func testFarBehindItCatchesUpAtTheStartOfATitle() throws {
        /// Half-hour titles, and a first file that runs this much over.
        func run(over: Double, second: String = "a1", third: String = "a2", length: Double = 1_800) throws -> Room {
            let room = Room(self, elapsed: 0, length: length)
            for (index, id) in [(1, second), (2, third)] {
                guard let slot = room.plans["a"]?[index] else { continue }
                room.plans["a"]?[index] = LiveProgramme(channelID: "a", start: slot.start, end: slot.end,
                                                       title: LiveTitle(id: id, kind: .movie, title: id), episode: nil)
            }
            room.playback.press(channel: "a")
            room.showPicture(length: length + over)
            room.pass(length + over)
            return room
        }
        let caughtUp = try run(over: 1_000)
        XCTAssertEqual(caughtUp.playback.following?.contentId, "a2", "Next Up offers the same")
        caughtUp.playback.playerReachedEnd(sleepTimerStopped: false)
        XCTAssertEqual(caughtUp.last, Start(contentID: "a2", position: nil, fromBeginning: true, isAutomatic: true))
        XCTAssertTrue(caughtUp.playback.isWithTimetable)

        let nearly = try run(over: 890)
        nearly.playback.playerReachedEnd(sleepTimerStopped: false)
        XCTAssertEqual(nearly.last?.contentID, "a1", "under a quarter of an hour passes nothing over")

        let long = try run(over: 1_000, length: 7_200)
        long.playback.playerReachedEnd(sleepTimerStopped: false)
        XCTAssertEqual(long.last?.contentID, "a1", "the next one is still the nearest")

        let same = try run(over: 1_000, third: "a0")
        same.playback.playerReachedEnd(sleepTimerStopped: false)
        XCTAssertEqual(same.last?.contentID, "a1", "never the title that has just ended")

        // Someone who paused gets what comes next, however late.
        let paused = try run(over: 0)
        paused.pass(1_500, playing: false)
        paused.playback.playerReachedEnd(sleepTimerStopped: false)
        XCTAssertEqual(paused.last?.contentID, "a1")

        // Next Up's own move, over a title it offered just before.
        let atFullScreen = try run(over: 1_000)
        let offered = try XCTUnwrap(atFullScreen.playback.following)
        atFullScreen.playback.playerMovedOn(to: offered)
        XCTAssertEqual(atFullScreen.playback.programme?.contentID, "a2")
        XCTAssertTrue(atFullScreen.playback.isWithTimetable)
        XCTAssertEqual(atFullScreen.playback.minutesLeft, 30)
    }

    /// The row in the guide: what's really playing, then what can really
    /// follow it, then the timetable.
    func testTheChannelsRowSaysWhatIsReallyPlaying() throws {
        func row(_ room: Room, from place: Int = 0) -> [LiveProgramme] {
            room.playback.asItAirs((room.plans["a"] ?? []).filter { $0.end > .now }, on: "a")
        }
        let onTime = Room(self, elapsed: 1_200)
        XCTAssertEqual(row(onTime), onTime.plans["a"], "nothing plays")
        onTime.playback.press(channel: "a")
        onTime.showPicture()
        onTime.pass(5)
        XCTAssertEqual(row(onTime), onTime.plans["a"])
        XCTAssertEqual(onTime.playback.asItAirs(onTime.plans["b"] ?? [], on: "b"), onTime.plans["b"])

        // Ten minutes ahead: the title that plays has left the evening.
        let ahead = Room(self, elapsed: 1_200)
        ahead.playback.press(channel: "a")
        ahead.showPicture(length: 3_000)
        ahead.pass(1_800)
        ahead.playback.playerReachedEnd(sleepTimerStopped: false)
        XCTAssertEqual(row(ahead).map(\.id), ahead.plans["a"]?.dropFirst().map(\.id))
        XCTAssertEqual(try XCTUnwrap(row(ahead).first).start.timeIntervalSinceNow, 0, accuracy: 1)
        XCTAssertEqual(row(ahead)[1].start, ahead.plans["a"]?[2].start, "the rest keeps its listed places")
        XCTAssertEqual(row(ahead)[1].end.timeIntervalSince(row(ahead)[0].end), 3_600, accuracy: 1,
                       "and what starts early has its whole length left")
        XCTAssertEqual(row(ahead)[2], ahead.plans["a"]?[3])

        // Ten minutes late, past its listed end: it's still what's on, and the
        // next one starts when it can.
        let late = Room(self, elapsed: 3_000)
        late.playback.press(channel: "a")
        late.showPicture(length: 4_200)
        late.pass(900)
        let rows = row(late)
        XCTAssertEqual(rows.map(\.id), late.plans["a"]?.map(\.id))
        XCTAssertEqual(rows[0].end.timeIntervalSinceNow, 300, accuracy: 1)
        XCTAssertEqual(rows[1].start, rows[0].end)
        XCTAssertEqual(rows[1].end, late.plans["a"]?[1].end)
        XCTAssertEqual(rows[2], late.plans["a"]?[2])
        // Pressed there, it's the title from the timetable.
        late.playback.play(rows[1])
        XCTAssertEqual(late.playback.programme, late.plans["a"]?[1])

        // Started over an hour late: what follows has its whole length.
        let over = Room(self, elapsed: 3_500)
        over.playback.startOver(channel: "a")
        over.showPicture()
        over.pass(5)
        let started = row(over)
        XCTAssertEqual(started.prefix(2).map(\.contentID), ["a0", "a1"])
        XCTAssertEqual(started[1].start, started[0].end)
        XCTAssertEqual(started[1].seconds, 3_600, accuracy: 1)
        XCTAssertTrue(zip(started, started.dropFirst()).allSatisfy { $0.end <= $1.start })

        // Picked from hours later on: what follows it moves up with it, and
        // the row has no hole until its listed time.
        let picked = Room(self, elapsed: 1_200)
        picked.playback.play(try XCTUnwrap(picked.plans["a"]?[5]))
        picked.showPicture()
        picked.pass(60)
        let moved = row(picked)
        XCTAssertEqual(moved.map(\.contentID), ["a5", "a6", "a7", "a8", "a9"])
        XCTAssertEqual(moved[0].start.timeIntervalSinceNow, -60, accuracy: 1)
        for (one, next) in zip(moved, moved.dropFirst()) { XCTAssertEqual(next.start.timeIntervalSince(one.end), 0, accuracy: 1) }
        XCTAssertEqual(moved.map(\.id), picked.plans["a"]?.suffix(5).map(\.id), "the same places in the timetable")
    }

    /// Another device shuffled, edited or removed the channel while Next Up
    /// was offering its next title.
    func testNextUpLoadsWhatTheChannelHasNowNotWhatItOffered() async throws {
        for channelIsGone in [false, true] {
            let room = Room(self, elapsed: 3_000)
            room.playback.press(channel: "a")
            room.showPicture()
            try await open(room)
            let model = room.player
            model.loadNextUpCandidate(for: try XCTUnwrap(model.currentWatchDetail))
            XCTAssertEqual(model.nextUpEpisode?.contentId, "a1")
            let playing = try XCTUnwrap(room.playback.programme)
            if channelIsGone {
                room.plans["a"] = nil
            } else {
                // Another title in the very same place.
                room.plans["a"]?[1] = LiveProgramme(
                    channelID: "a", start: playing.end, end: playing.end.addingTimeInterval(1_800),
                    title: LiveTitle(id: "other", kind: .movie, title: "Other"), episode: nil)
            }
            model.playNextEpisodeNow()
            if channelIsGone {
                XCTAssertEqual(room.starts.count, 1, "nothing loads")
                XCTAssertNil(model.nextUpEpisode, "the offer is gone")
                XCTAssertEqual(room.playback.programme, playing)
            } else {
                XCTAssertEqual(room.last?.contentID, "other")
                XCTAssertEqual(room.playback.programme?.contentID, "other", "what loads is what Live says is on")
                XCTAssertEqual(model.programmeEntry?.contentId, "other")
            }
        }
    }

    #if os(iOS)
    /// A film left in its own window from its Picture in Picture button.
    func testStartingThePreviewEndsAnotherVideosWindow() throws {
        final class Film {}
        let film = Film()
        let engine = VividMPVPlayer()
        var closed = 0
        let window = PictureInPictureCoordinator.shared
        window.bind(engine: engine, owner: film, onEngagementEnded: { closed += 1 })
        window.engageForTesting()
        XCTAssertTrue(window.ownsEngagedSession(film))
        let room = Room(self)
        room.playback.press(channel: "a")
        XCTAssertFalse(window.isEngaged)
        XCTAssertEqual(closed, 1, "its put-off cleanup runs, once")
        XCTAssertFalse(engine.pictureInPictureActive)

        // Live's own window stays up as one title follows another.
        room.showPicture()
        window.bind(engine: room.player.vividEngine, owner: room.player)
        window.engageForTesting()
        defer { window.endSession(owner: room.player) }
        room.playback.playerReachedEnd(sleepTimerStopped: false)
        XCTAssertTrue(window.ownsEngagedSession(room.player))
    }
    #endif

    func testAShuffledOrEditedChannelIsJoinedOnlyIfItsTitleMoved() throws {
        let room = Room(self, elapsed: 1_200)
        room.playback.press(channel: "a")
        room.showPicture(length: 3_000)
        room.pass(1_800)
        room.playback.playerReachedEnd(sleepTimerStopped: false)
        room.playback.timetableChanged(channel: "a")
        XCTAssertEqual(room.starts.count, 2, "only its name changed, and running ahead isn't a new timetable")
        room.plans["a"] = Room.plan("b", first: .now.addingTimeInterval(-700), length: 3_600)
        room.playback.timetableChanged(channel: "a")
        XCTAssertEqual(room.last?.contentID, "b0")
        XCTAssertEqual(try XCTUnwrap(room.last?.position), 700, accuracy: 1)
        // Unwatched Only, with everything watched.
        room.showPicture()
        XCTAssertEqual(room.playback.channelID, "b")
        room.plans["b"] = []
        room.playback.timetableChanged(channel: "b")
        XCTAssertEqual(room.playback.phase, .idle)
        XCTAssertEqual(room.playback.asItAirs([], on: "b"), [])
    }

    /// A sheet can be open on a title that has since been replaced in its
    /// place, and that place can be the one playing.
    func testALaterTitleIsNeverAnotherInItsPlace() throws {
        let room = Room(self)
        let shown = try XCTUnwrap(room.plans["a"]?[0])
        room.plans["a"]?[0] = LiveProgramme(channelID: "a", start: shown.start, end: shown.end,
                                            title: LiveTitle(id: "other", kind: .movie, title: "Other"), episode: nil)
        room.playback.press(channel: "a")
        XCTAssertEqual(room.last?.contentID, "other")
        room.showPicture()
        room.playback.play(shown)
        XCTAssertEqual(room.last?.contentID, shown.contentID)
        XCTAssertEqual(room.playback.phase, .preview)
    }

    /// Lengths can be listed minutes too long. The next title begins at once
    /// then, ahead of the timetable, which still has the one that ended. That
    /// one is over for this viewer, so nothing may start it again.
    func testATitleThatEndedMinutesEarlyIsNeverStartedAgain() async throws {
        let room = Room(self, elapsed: 1_200)
        room.playback.press(channel: "a")
        room.showPicture(length: 3_000)
        room.pass(1_800)
        room.playback.playerReachedEnd(sleepTimerStopped: false)
        let next = Start(contentID: "a1", position: nil, fromBeginning: true, isAutomatic: true)
        XCTAssertEqual(room.last, next, "ten minutes early: it doesn't wait")
        XCTAssertTrue(room.playback.isWithTimetable, "there's nothing to go back to")

        // A press opens it, still opening or playing.
        room.playback.press(channel: "a")
        XCTAssertTrue(room.playback.isFullScreen)
        try await settle("full screen") { room.playback.phase == .fullScreen }
        room.showPicture()
        room.pass(60)
        XCTAssertTrue(room.playback.isWithTimetable)
        room.playback.returnToPreview()
        try await settle("the preview") { room.playback.phase == .preview }
        room.playback.press(channel: "a")
        XCTAssertTrue(room.playback.isFullScreen)
        XCTAssertEqual(room.starts, [room.starts[0], next])

        // Neither does Back to Live, wherever it's pressed from.
        room.playback.backToLive(channel: "a")
        XCTAssertEqual(room.last?.contentID, "a1")
        XCTAssertEqual(room.last?.fromBeginning, true)
        room.playback.startOver(channel: "a")
        XCTAssertTrue(room.playback.isWithTimetable, "still ahead of it")

        // Another channel and back is a fresh start.
        room.playback.press(channel: "b")
        room.playback.press(channel: "a")
        XCTAssertEqual(room.last?.contentID, "a0")
    }

    func testAheadOfTheTimetableAFailureAndAReturnGoForwards() async throws {
        let room = Room(self, elapsed: 1_200)
        room.playback.press(channel: "a")
        room.showPicture(length: 3_000)
        room.pass(1_800)
        room.playback.playerReachedEnd(sleepTimerStopped: false)
        room.showPicture()
        room.pass(120)
        room.playback.leftApp()
        XCTAssertEqual(room.playback.phase, .idle)
        room.playback.returnedToApp()
        XCTAssertEqual(room.last?.contentID, "a1")
        XCTAssertEqual(try XCTUnwrap(room.last?.position), 120, accuracy: 1, "where it was left")

        room.playback.playerFailed(.title, message: "Broken")
        try await settle("the title after it") { room.last?.contentID == "a2" }
        room.playback.press(channel: "a")
        XCTAssertTrue(room.playback.isFullScreen, "ahead by a whole title, and still that channel")
        XCTAssertEqual(room.last?.contentID, "a2")
    }

    /// Ahead isn't for ever: the time it gained goes to the next long one.
    func testAheadOfTheTimetableItFallsBackInStep() throws {
        let room = Room(self, elapsed: 3_000)
        room.playback.press(channel: "a")
        room.showPicture(length: 3_300)
        room.pass(300)
        room.playback.playerReachedEnd(sleepTimerStopped: false)
        XCTAssertEqual(room.last?.fromBeginning, true)
        // Five minutes ahead, and this one runs five minutes over.
        room.showPicture(length: 3_900)
        room.pass(3_900)
        XCTAssertTrue(room.playback.isWithTimetable)
        room.playback.playerReachedEnd(sleepTimerStopped: false)
        XCTAssertEqual(room.last?.contentID, "a2")
        XCTAssertEqual(try XCTUnwrap(room.playback.programme).start.timeIntervalSinceNow, 0, accuracy: 1)
        // Then a long pause, which is falling behind as ever.
        room.showPicture()
        room.pass(300, playing: false)
        XCTAssertFalse(room.playback.isWithTimetable)
        room.playback.press(channel: "a")
        XCTAssertTrue(room.playback.isFullScreen, "the same title is still on")
    }

    /// A title picked from the guide isn't one the channel ran on to.
    func testAPickedLaterTitleLeavesTheChannelWhereItIs() throws {
        let room = Room(self, elapsed: 1_200)
        room.playback.play(try XCTUnwrap(room.plans["a"]?[2]))
        room.showPicture()
        XCTAssertFalse(room.playback.isWithTimetable)
        room.playback.press(channel: "a")
        XCTAssertTrue(room.playback.isFullScreen, "the channel's row names it")
        XCTAssertEqual(room.starts.count, 1)
        room.playback.backToLive(channel: "a")
        XCTAssertEqual(room.last?.contentID, "a0")
        XCTAssertEqual(try XCTUnwrap(room.last?.position), 1_200, accuracy: 1)
    }

    // MARK: Titles that won't play

    func testATitleThatWontPlayIsLeftOutAndSkipped() async throws {
        let room = Room(self, elapsed: 1_200)
        room.playback.press(channel: "a")
        room.playback.playerFailed(.title, message: "Broken")
        try await settle("the next one") { room.starts.count == 2 }
        XCTAssertEqual(room.leftOut, ["a0"])
        XCTAssertEqual(room.last?.contentID, "a1")
        room.showPicture()
        XCTAssertNil(room.playback.failure)
    }

    func testAnEndlessRunOfFailuresStops() async throws {
        let room = Room(self)
        room.playback.press(channel: "a")
        for _ in 0..<6 where room.playback.phase != .idle {
            let count = room.starts.count
            room.playback.playerFailed(.title, message: "Broken")
            try await settle("moved on or stopped") { room.starts.count > count || room.playback.phase == .idle }
        }
        XCTAssertEqual(room.starts.count, LivePlayback.failuresBeforeStopping)
        XCTAssertEqual(room.playback.phase, .idle)
        XCTAssertEqual(room.playback.failure, "Broken")
        // Another press tries again, and the message goes.
        room.playback.press(channel: "a")
        XCTAssertNil(room.playback.failure)
        XCTAssertEqual(room.playback.phase, .preview)
    }

    func testAServerThatsAwayStopsAtOnceAndBlamesNoTitle() async throws {
        let room = Room(self)
        room.playback.press(channel: "a")
        room.playback.playerFailed(.service, message: "No server")
        try await settle("stopped") { room.playback.phase == .idle }
        XCTAssertEqual(room.leftOut, [])
        XCTAssertEqual(room.starts.count, 1)
        XCTAssertEqual(room.playback.failure, "No server")
    }

    /// A failure heard after the viewer has moved on changes nothing.
    func testALateFailureDoesntTouchTheNewChannel() async throws {
        let room = Room(self)
        room.playback.press(channel: "a")
        room.playback.playerFailed(.title, message: "Broken")
        room.playback.press(channel: "b")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(room.last?.contentID, "b0")
        XCTAssertEqual(room.starts.count, 2)
    }

    // MARK: Leaving and coming back

    func testComingBackRejoinsTheChannelWhereItIsNow() throws {
        let room = Room(self, elapsed: 1_200)
        room.playback.press(channel: "a")
        room.showPicture()
        room.playback.leftApp()
        XCTAssertEqual(room.playback.phase, .idle, "the preview doesn't play to nobody")
        // Five hours on.
        room.plans["a"] = Room.plan("a", first: .now.addingTimeInterval(-19_200), length: 3_600)
        room.playback.returnedToApp()
        XCTAssertEqual(room.last?.contentID, "a5")
        XCTAssertEqual(try XCTUnwrap(room.last?.position), 1_200, accuracy: 2)
        XCTAssertEqual(room.last?.isAutomatic, true, "nobody pressed Play")
        XCTAssertTrue(room.playback.isWithTimetable)
    }

    /// Until the new title has a picture the player still says where the last
    /// one was.
    func testLeavingStraightAfterAStartComesBackToThatStart() throws {
        let room = Room(self)
        room.playback.press(channel: "a")
        room.showPicture()
        room.pass(300)
        room.playback.startOver(channel: "a")
        room.playback.leftApp()
        room.playback.returnedToApp()
        XCTAssertEqual(room.last?.contentID, "a0")
        XCTAssertEqual(room.last?.position ?? 0, 0)
        room.showPicture()
        room.pass(300)
        room.playback.play(try XCTUnwrap(room.plans["a"]?[3]))
        room.playback.leftApp()
        room.playback.returnedToApp()
        XCTAssertEqual(room.last?.contentID, "a3")
        XCTAssertEqual(room.last?.position ?? 0, 0)
    }

    /// Home, pressed as the picture shrinks or grows.
    func testLeavingDuringAMoveGoesByWhereItsGoing() async throws {
        let room = Room(self)
        room.playback.press(channel: "a")
        room.showPicture()
        try await open(room)
        room.playback.returnToPreview()
        XCTAssertEqual(room.playback.phase, .returning)
        room.playback.leftApp()
        XCTAssertEqual(room.playback.phase, .idle, "nothing plays to nobody")
        room.playback.returnedToApp()
        XCTAssertEqual(room.playback.phase, .preview)
        room.showPicture()
        room.playback.expand()
        room.playback.leftApp()
        XCTAssertNotEqual(room.playback.phase, .idle)
        try await settle("full screen") { room.playback.phase == .fullScreen }
    }

    /// Another profile may be chosen, and this channel may not be theirs.
    func testComingBackWaitsForWhoIsWatching() throws {
        let room = Room(self)
        room.playback.press(channel: "a")
        room.showPicture()
        room.playback.leftApp()
        room.playback.asksWhoIsWatching = { true }
        room.playback.returnedToApp()
        XCTAssertEqual(room.playback.phase, .idle)
        XCTAssertEqual(room.starts.count, 1)
    }

    func testComingBackFindsAnEarlierPlaceWhereItWas() throws {
        let room = Room(self)
        room.playback.startOver(channel: "a")
        room.showPicture()
        room.player.currentTime = 300
        room.playback.leftApp()
        room.playback.returnedToApp()
        XCTAssertEqual(room.last?.contentID, "a0")
        XCTAssertEqual(room.last?.position, 300)
        // Paused, it's left as it is.
        room.showPicture()
        room.player.isPlaying = false
        room.playback.leftApp()
        XCTAssertEqual(room.playback.phase, .preview)
    }

    func testFullScreenRejoinsOnlyWhenItHasFallenBehind() async throws {
        let room = Room(self)
        room.playback.press(channel: "a")
        room.showPicture()
        try await open(room)
        // It played on without the picture.
        room.playback.leftApp()
        XCTAssertEqual(room.playback.phase, .fullScreen)
        room.pass(600)
        room.playback.returnedToApp()
        XCTAssertEqual(room.starts.count, 1)
        // It slept.
        room.playback.leftApp()
        room.pass(4_000, playing: false)
        room.playback.returnedToApp()
        XCTAssertEqual(room.starts.count, 2)
        XCTAssertEqual(room.last?.contentID, "a1")
        XCTAssertEqual(room.playback.phase, .fullScreen)
    }

    func testRemovingTheChannelEndsThePreview() async throws {
        let room = Room(self)
        room.playback.press(channel: "a")
        room.showPicture()
        XCTAssertFalse(room.playback.hasLostItsChannel)
        try await open(room)
        room.plans["a"] = nil
        XCTAssertFalse(room.playback.hasLostItsChannel, "it plays on at full screen")
        room.playback.returnToPreview()
        try await settle("shrunk") { room.playback.phase == .preview }
        XCTAssertTrue(room.playback.hasLostItsChannel)
    }

    // MARK: Next Up at full screen

    func testNextUpOffersTheChannelsNextTitle() throws {
        let programme = LiveProgrammeStub(isPreview: false)
        programme.following = programme.entry("film", slot: "a@2")
        let model = try PlayerPolishFixture.make(in: self, position: 3_580).model
        model.programme = programme
        var asked: [PlayerViewModel.LoadRequest] = []
        model.debugFreshLoadInterceptor = { request, _ in asked.append(request); return true }
        // An episode is ending and a film follows it.
        model.loadNextUpCandidate(for: try XCTUnwrap(model.currentWatchDetail))
        XCTAssertEqual(model.nextUpEpisode?.contentId, "film")
        XCTAssertTrue(model.showNextUpScreen, "inside the prompt window it opens as it does for any episode")
        XCTAssertTrue(PlayerNextUpScreen(viewModel: model, onClose: {}).isMovie)
        XCTAssertEqual(PlayerNextUpScreen(viewModel: model, onClose: {}).titleName, "Title film")
        model.playNextEpisodeNow()
        XCTAssertEqual(asked.map(\.contentId), ["film"])
        XCTAssertEqual(asked.first?.startFromBeginning, true, "never the viewer's own place in it")
        XCTAssertEqual(programme.movedOn, ["a@2"])
    }

    func testThePreviewNeverOpensNextUp() throws {
        let programme = LiveProgrammeStub(isPreview: true)
        programme.following = programme.entry("film", slot: "a@2")
        let fixture = try PlayerPolishFixture.make(in: self, position: 3_580)
        let model = fixture.model
        model.programme = programme
        model.loadNextUpCandidate(for: try XCTUnwrap(model.currentWatchDetail))
        model.handleVividEvent(.init(epoch: fixture.epoch, event: .playerTime(3_595)))
        XCTAssertFalse(model.showNextUpScreen)
        XCTAssertEqual(model.testRecorder?.preparedNextStarts.map(\.contentId), ["film"], "its start is worked out")
        model.handleVividEvent(.init(epoch: fixture.epoch, event: .playerTime(3_599)))
        model.handleVividEvent(.init(epoch: fixture.epoch, event: .ended))
        XCTAssertFalse(model.showNextUpScreen)
        XCTAssertEqual(programme.ends, [false])
        XCTAssertEqual(model.testRecorder?.preparedNextStarts.count, 1, "and only once")
    }

    /// The channel's next title can be the one that's ending.
    func testNextUpPlaysTheSameTitleAgain() throws {
        let programme = LiveProgrammeStub(isPreview: false)
        programme.following = programme.entry(PlayerPolishFixture.contentId, slot: "again")
        let model = try PlayerPolishFixture.make(in: self, position: 3_580).model
        model.programme = programme
        var asked = 0
        model.debugFreshLoadInterceptor = { _, _ in asked += 1; return true }
        model.loadNextUpCandidate(for: try XCTUnwrap(model.currentWatchDetail))
        model.playNextEpisode(startOrigin: .automatic)
        XCTAssertEqual(asked, 1, "it isn't taken for the title already on screen")
    }

    func testLeavingFullScreenClosesNextUp() throws {
        let programme = LiveProgrammeStub(isPreview: false)
        programme.following = programme.entry("film", slot: "a@2")
        let model = try PlayerPolishFixture.make(in: self, position: 3_580).model
        model.programme = programme
        model.loadNextUpCandidate(for: try XCTUnwrap(model.currentWatchDetail))
        model.showNextUpNow()
        XCTAssertEqual(model.programmeLeftFullScreen(), .playing)
        XCTAssertFalse(model.showNextUpScreen)
        XCTAssertNil(model.nextUpCountdownSeconds)
        model.beginNextUpPostroll(videoEnded: true)
        XCTAssertEqual(model.programmeLeftFullScreen(), .ended)
    }

    /// A title that fails in the preview goes to Live, not to Retry.
    func testAFailedStartInThePreviewGoesToTheProgramme() async throws {
        struct ServerDown: Error {}
        let programme = LiveProgrammeStub(isPreview: true)
        let model = try PlayerPolishFixture.make(in: self, position: 0).model
        model.programme = programme
        for (error, failure) in [(PlaybackErrorInfo(kind: .vodSourceFailed, message: "Broken") as Error, ProgrammeFailure.title),
                                 (URLError(.cannotConnectToHost), .service), (ServerDown(), .service),
                                 (HTTPError.http(statusCode: 404, body: nil), .title),
                                 (HTTPError.http(statusCode: 503, body: nil), .service),
                                 (PlaybackErrorInfo(kind: .audioSessionUnavailable, message: "Busy"), .service)] {
            model.testRecorder?.prepareFreshPlayback = { _ in throw error }
            model.playProgramme(programme.entry("film", slot: "a@1"), at: 0, followingOn: false, startOrigin: .automatic)
            await model.freshLoadTask?.value
            XCTAssertEqual(programme.failures.last, failure, "\(error)")
            XCTAssertNil(model.error)
            XCTAssertFalse(model.showNextUpScreen)
        }
        programme.isPreview = false
        model.testRecorder?.prepareFreshPlayback = { _ in throw ServerDown() }
        model.playProgramme(programme.entry("film", slot: "a@1"), at: 0, followingOn: false, startOrigin: .automatic)
        await model.freshLoadTask?.value
        XCTAssertNotNil(model.error, "at full screen it's the normal Retry")
    }
}
