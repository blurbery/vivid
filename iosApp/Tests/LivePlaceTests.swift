import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Where a viewer who isn't at live is, and what's asked for to go on from
/// there. Sums only: nothing plays.
final class LivePlaceTests: XCTestCase {
    /// On a whole minute.
    private let eight = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: The clock

    func testAPlaceIsWhatWasAskedForAndWhatHasPlayed() {
        var clock = LivePlaceClock(moment: eight)
        for time in [7_203.5, 7_204, 7_206] { clock.moved(to: time) }
        XCTAssertEqual(clock.moment, eight + 2.5, "a stream's clock starts anywhere")
        // Its own jumps aren't time that has played, either way.
        clock.moved(to: 90_000)
        clock.moved(to: 90_001)
        clock.moved(to: 4)
        clock.moved(to: 5)
        clock.moved(to: .nan)
        XCTAssertEqual(clock.moment, eight + 4.5)
    }

    func testASeekCountsOnceHoweverItsReported() throws {
        var clock = LivePlaceClock(moment: eight, stream: 100)
        XCTAssertEqual(try XCTUnwrap(clock.seek(to: eight + 3)), 103)
        XCTAssertEqual(clock.moment, eight + 3)
        // A step back too short to tell from the time before by itself.
        var near = clock
        _ = near.seek(to: near.moment - 1)
        let wanted = near.moment, time = try XCTUnwrap(near.stream)
        near.moved(to: time + 1.1)
        near.moved(to: time + 0.1)
        XCTAssertEqual(near.moment.timeIntervalSince(wanted), 0.1, accuracy: 0.001)
        // The old time is still heard for a moment, then where it landed.
        clock.moved(to: 100.1)
        XCTAssertEqual(clock.moment, eight + 3)
        clock.moved(to: 103.2)
        clock.moved(to: 104.2)
        XCTAssertEqual(clock.moment.timeIntervalSince(eight), 4.2, accuracy: 0.001)
        // It can land somewhere else.
        _ = clock.seek(to: eight + 60)
        clock.landed(at: 150)
        XCTAssertEqual(clock.moment.timeIntervalSince(eight), 50, accuracy: 0.001)
        var unheard = LivePlaceClock(moment: eight)
        XCTAssertNil(unheard.seek(to: eight + 3), "before the stream has a time there's nothing to seek by")
        XCTAssertEqual(unheard.moment, eight)
    }

    // MARK: What's held

    private func held(_ bytes: Int, _ end: Double?, over: Bool = false, _ ranges: [[Double]] = [], asks: Int = 0) -> LiveHeld {
        var state: [String: Any] = ["fw-bytes": Int64(bytes), "eof": over, "debug-low-level-seeks": Int64(asks),
                                    "seekable-ranges": ranges.map { ["start": $0[0], "end": $0[1]] }]
        state["cache-end"] = end
        return LiveHeld(state)
    }

    func testOnlyASeekThatsSureToLandIsMade() {
        let some = held(9, 50, [[10, 50], [70, 90]])
        XCTAssertEqual(some.reachable(around: 20), 11...49, "an exact seek starts looking before its place")
        XCTAssertEqual(some.reachable(around: 80), 71...89, "the range it's in, not the first")
        XCTAssertNil(some.reachable(around: 60))
        XCTAssertNil(held(9, 12, [[10, 12]]).reachable(around: 11))
        XCTAssertNil(LiveHeld([:]).reachable(around: 0))
    }

    func testWhenTheRoomHasRunOut() {
        var full = LiveRoom(bytes: 1_000)
        full.take(held(500, 20), at: 0)
        full.take(held(999, 40), at: 20)
        XCTAssertFalse(full.hasRunOut)
        full.take(held(1_000, 41), at: 21)
        XCTAssertTrue(full.hasRunOut)
        XCTAssertEqual(full.end, 41)
        full.take(held(1_200, 60), at: 22)
        XCTAssertEqual(full.end, 41, "what comes after may have a gap before it")

        var dropped = LiveRoom(bytes: 1_000)
        dropped.take(held(500, 20, over: true), at: 0)
        XCTAssertTrue(dropped.hasRunOut)

        var quiet = LiveRoom(bytes: 1_000)
        quiet.take(held(500, 20), at: 0)
        quiet.take(held(500, 20), at: LiveRoom.quiet)
        XCTAssertFalse(quiet.hasRunOut)
        quiet.take(held(500, 20), at: LiveRoom.quiet + 1)
        XCTAssertTrue(quiet.hasRunOut)

        var stopped = LiveRoom(bytes: 1_000)
        stopped.take(held(500, 20), at: 0)
        stopped.take(held(510, 21), at: 600)
        XCTAssertTrue(stopped.hasRunOut, "Vivid wasn't running, so there's a gap")

        var twice = LiveRoom(bytes: 1_000)
        twice.take(held(500, 20), at: 0)
        twice.pausedAgain()
        twice.take(held(500, 320), at: 300)
        XCTAssertFalse(twice.hasRunOut, "the time between two pauses isn't one")
        // The same stretch paused again is still watched.
        twice.pausedAgain()
        twice.take(held(500, 320), at: 900)
        XCTAssertFalse(twice.hasRunOut)
        twice.take(held(500, 320), at: 901 + LiveRoom.quiet)
        XCTAssertTrue(twice.hasRunOut)
    }

    func testAnEngineThatWentBackToTheServerHoldsNothing() {
        let room = LiveRoom(bytes: 1_000, asks: 2)
        XCTAssertFalse(room.wasLost(held(1, 1, asks: 2)))
        XCTAssertTrue(room.wasLost(held(1, 1, asks: 3)))
    }

    // MARK: Jumps

    private func way(_ target: TimeInterval, from place: TimeInterval = -3_600, held: ClosedRange<Double>? = nil, reach: TimeInterval? = 86_400) -> LiveJump {
        .way(to: eight + target, from: eight + place, now: eight, held: held.map { (eight + $0.lowerBound)...(eight + $0.upperBound) }, reach: reach)
    }

    func testAJumpIsMadeInMemoryWhereItCanBe() {
        XCTAssertEqual(way(-3_570, held: -3_700 ... -3_500), .held(eight - 3_570))
        XCTAssertEqual(way(-3_400, held: -3_700 ... -3_500), .past(eight - 3_400))
        XCTAssertEqual(way(-3_610), .past(eight - 3_610))
    }

    func testCloseToNowIsLive() {
        XCTAssertEqual(way(-120, from: -150), .past(eight - 120))
        XCTAssertEqual(way(-119, from: -150), .live, "a service may not have it yet")
        XCTAssertEqual(way(30, from: -5), .live)
        XCTAssertEqual(way(-30, from: -60, held: -100 ... -1), .held(eight - 30), "unless it's right here")
    }

    func testGoingBackFromLiveGoesAsNearAsItCan() {
        XCTAssertEqual(way(-10, from: 0, held: -40 ... 3), .held(eight - 10))
        XCTAssertEqual(way(-60, from: 0, held: -40 ... 3), .held(eight - 40))
        XCTAssertEqual(way(-10, from: 0), .past(eight - 120), "the nearest its service will have")
        XCTAssertEqual(way(-10, from: 0, held: -40 ... 3, reach: nil), .held(eight - 10))
        XCTAssertEqual(way(-10, from: 0, reach: nil), .stay)
        XCTAssertEqual(way(-600, from: 0, reach: 60), .stay, "a past shorter than that is none")
    }

    func testAJumpStopsAtEitherEnd() {
        XCTAssertEqual(way(-90_000), .past(eight - 86_400))
        XCTAssertEqual(way(-90_000, from: -86_400), .stay)
        XCTAssertEqual(way(900, from: -3_600), .live)
    }

    // MARK: What's asked for

    private func stretch(_ place: TimeInterval, _ end: TimeInterval?) -> [TimeInterval] {
        let span = LiveArchiveSpan.stretch(from: eight + place, programmeEnds: end.map { eight + $0 })
        return [span.start.timeIntervalSince(eight), span.end.timeIntervalSince(eight)]
    }

    func testAStretchIsWholeMinutesToTheProgrammesEndAndABit() {
        XCTAssertEqual(stretch(0, 1_800), [0, 2_100])
        XCTAssertEqual(stretch(450, 1_810), [420, 2_160])
        XCTAssertEqual(stretch(30, nil), [0, 3_960], "an hour when nobody knows")
        XCTAssertEqual(stretch(1_800, 1_800), [1_800, 5_700], "one that's over says nothing")
        XCTAssertEqual(stretch(0, 90_000), [0, 43_200], "twelve hours at most")
    }

    // MARK: When it won't play

    private func tries() -> LiveArchiveTries { LiveArchiveTries(busyWaits: [1, 2], waits: [3, 4], steadyPlay: 20) }

    func testEveryFormIsAskedForOnceAndTheOneThatWorkedIsKept() {
        var some = tries()
        XCTAssertEqual(some.next(after: .refused(404), forms: 3, isAtEdge: false), .ask(after: 0))
        XCTAssertEqual(some.form, 1)
        some.startAgain()
        XCTAssertEqual(some.form, 1)
        XCTAssertEqual(some.next(after: .wontOpen, forms: 3, isAtEdge: false), .ask(after: 0))
        XCTAssertEqual(some.form, 2)
        XCTAssertEqual(some.next(after: .refused(400), forms: 3, isAtEdge: false), .ask(after: 0))
        XCTAssertEqual(some.form, 0)
        XCTAssertEqual(some.next(after: .refused(410), forms: 3, isAtEdge: false), .stop(.gone))
        var none = tries()
        XCTAssertEqual(none.next(after: .noAddress, forms: 0, isAtEdge: false), .stop(.noAddress))
        XCTAssertEqual(none.next(after: .wontOpen, forms: 0, isAtEdge: false), .stop(.gone))
    }

    func testABusyAccountIsWaitedFor() {
        var some = tries()
        XCTAssertEqual(some.next(after: .refused(458), forms: 2, isAtEdge: false), .ask(after: 1))
        XCTAssertEqual(some.next(after: .refused(429), forms: 2, isAtEdge: false), .ask(after: 2))
        XCTAssertEqual(some.form, 0, "the same address")
        XCTAssertEqual(some.next(after: .refused(458), forms: 2, isAtEdge: false), .stop(.busy))
    }

    /// A refusal means the account, except where the service's past ends.
    func testWhatARefusalMeans() {
        var some = tries()
        XCTAssertEqual(some.next(after: .refused(403), forms: 1, isAtEdge: false), .ask(after: 1, usesOtherName: true))
        XCTAssertEqual(some.next(after: .refused(403), forms: 1, isAtEdge: false), .stop(.busy))
        var old = tries()
        XCTAssertEqual(old.next(after: .refused(403), forms: 1, isAtEdge: true), .stop(.gone))
    }

    func testAStreamThatKeepsStoppingAtOnceRunsOutOfTries() {
        var some = tries()
        XCTAssertEqual(some.next(after: .stopped(after: 2), forms: 1, isAtEdge: false), .ask(after: 3))
        XCTAssertEqual(some.next(after: .stopped(after: 900), forms: 1, isAtEdge: false), .ask(after: 0), "the end of a stretch")
        XCTAssertEqual(some.next(after: .stopped(after: 2), forms: 1, isAtEdge: false), .ask(after: 3))
        XCTAssertEqual(some.next(after: .stopped(after: 2), forms: 1, isAtEdge: false), .ask(after: 4))
        XCTAssertEqual(some.next(after: .stopped(after: 2), forms: 1, isAtEdge: false), .stop(.gone))
        var fault = tries()
        XCTAssertEqual(fault.next(after: .refused(502), forms: 2, isAtEdge: false), .ask(after: 3))
        XCTAssertEqual(fault.form, 1)
        XCTAssertEqual(fault.next(after: .refused(502), forms: 2, isAtEdge: false), .ask(after: 4))
        XCTAssertEqual(fault.next(after: .refused(502), forms: 2, isAtEdge: false), .stop(.fault))
    }

    /// The first 35 seconds are all there is, and they're sent every time.
    /// Seen once, they don't earn the tries back again.
    func testTheSameSecondsAgainArentSteadyPlay() {
        var some = tries()
        func stops(at place: TimeInterval, after played: TimeInterval) -> LiveArchiveTries.Step {
            some.next(after: .stopped(after: some.isNew(played, upTo: eight + place)), forms: 1, isAtEdge: false)
        }
        XCTAssertEqual(stops(at: 35, after: 35), .ask(after: 0))
        XCTAssertEqual(stops(at: 35, after: 35), .ask(after: 3))
        XCTAssertEqual(stops(at: 36, after: 36), .ask(after: 4))
        XCTAssertEqual(stops(at: 35, after: 35), .stop(.gone))
        // One that gets further each time goes on for as long as it does.
        some.startAgain()
        for minute in 1...9 { XCTAssertEqual(stops(at: TimeInterval(minute) * 60, after: 65), .ask(after: 0)) }
        // Another moment begins again, earlier ones too.
        some.startAgain()
        XCTAssertEqual(stops(at: 35, after: 35), .ask(after: 0))
    }

    // MARK: What the engine is told

    func testAChannelAtLiveOpensAsItAlwaysHas() {
        func words(_ options: [LiveBroadcastEngine.Option]) -> [String] { options.map { "\($0.name)=\($0.value)" } }
        XCTAssertEqual(words(LiveBroadcastEngine.options(for: nil)), [
            "demuxer-max-bytes=100663296", "demuxer-max-back-bytes=0", "demuxer-donate-buffer=no", "cache-pause-initial=yes",
            "demuxer-lavf-analyzeduration=2", "network-timeout=12",
        ])
        let past = words(LiveBroadcastEngine.options(for: .init(past: .stream)))
        XCTAssertTrue(past.contains("stream-lavf-o=seekable=0,reconnect=0"))
        XCTAssertFalse(past.contains { $0.hasPrefix("demuxer-max") }, "the room a film has")
        XCTAssertTrue(words(LiveBroadcastEngine.options(for: .init(past: .pieces))).contains("demuxer-lavf-o=live_start_index=0,seg_max_retry=1,http_seekable=0"),
                      "one still being added to starts at its start, and its pieces are asked for whole")
    }
}
