import AVFoundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

final class PlaybackSessionAccumulatorTests: XCTestCase {
    private func playing(at start: TimeInterval = 0) -> PlaybackSessionAccumulator {
        var accumulator = PlaybackSessionAccumulator(startedAt: start)
        accumulator.setPlaying(true, at: start)
        accumulator.position(nil, at: start) // the playhead is moving
        return accumulator
    }

    func testDropsDuringWarmupAreKeptSeparately() {
        var session = playing()
        session.counter(.dropped, value: 0, at: 0.5)
        session.counter(.dropped, value: 12, at: 2) // start-up
        session.counter(.dropped, value: 12, at: 6)
        session.counter(.dropped, value: 20, at: 7) // real drops
        XCTAssertEqual(session.totals.droppedFrames, 8)
        XCTAssertEqual(session.totals.warmupDroppedFrames, 12)
    }

    func testSeekStartsANewWarmup() {
        var session = playing()
        session.counter(.dropped, value: 0, at: 10)
        session.seeked(at: 20)
        session.counter(.dropped, value: 30, at: 22)
        XCTAssertEqual(session.totals.droppedFrames, 0)
        XCTAssertEqual(session.totals.warmupDroppedFrames, 30)
        XCTAssertEqual(session.totals.seeks, 1)
    }

    func testCounterResetAfterReloadNeverGoesNegativeOrDoubles() {
        var session = playing()
        session.counter(.dropped, value: 0, at: 6)
        session.counter(.dropped, value: 50, at: 10)
        session.reloaded(at: 11)
        session.counter(.dropped, value: 2, at: 20) // new core starts again from zero
        session.counter(.dropped, value: 5, at: 21)
        XCTAssertEqual(session.totals.droppedFrames, 53)
        XCTAssertEqual(session.totals.reloads, 1)
    }

    func testUnreportedCounterStaysUnmeasured() {
        var session = playing()
        session.counter(.dropped, value: 0, at: 6)
        session.counter(.delayed, value: nil, at: 6)
        XCTAssertEqual(session.totals.droppedFrames, 0)
        XCTAssertNil(session.totals.delayedFrames, "a counter the player never reported isn't zero")
    }

    func testStartupBufferingIsNotARebuffer() {
        var session = PlaybackSessionAccumulator(startedAt: 0)
        session.setBuffering(true, at: 0)
        session.setBuffering(false, at: 3)
        session.setPlaying(true, at: 3)
        session.position(nil, at: 3)
        session.tick(at: 40)
        session.setBuffering(true, at: 40)
        session.setBuffering(false, at: 44)
        XCTAssertEqual(session.totals.rebuffers, 1)
        XCTAssertEqual(session.totals.rebufferSeconds, 4, accuracy: 0.001)
    }

    /// The player only reports playing once the first frame is on screen, so
    /// a slow open that buffers first adds no played time, rebuffers or drops.
    func testSlowStartBeforeFirstFrameIsNotCountedAsPlayback() {
        var session = PlaybackSessionAccumulator(startedAt: 0)
        session.counter(.dropped, value: 0, at: 0.5)
        session.setBuffering(true, at: 1)
        session.counter(.dropped, value: 10, at: 7)
        session.setBuffering(false, at: 8)
        session.setPlaying(true, at: 8)
        session.position(nil, at: 8)
        for second in 9...20 { session.tick(at: TimeInterval(second)) } // the player ticks once a second
        XCTAssertEqual(session.totals.playedSeconds, 12, accuracy: 0.001)
        XCTAssertEqual(session.totals.rebuffers, 0)
        XCTAssertEqual(session.totals.droppedFrames, 0)
        XCTAssertEqual(session.totals.warmupDroppedFrames, 10)
    }

    func testAvSyncIgnoresWarmupAndCountsTimeOverThreshold() {
        var session = playing()
        session.avSync(ms: 400, at: 1) // warm-up
        session.avSync(ms: 150, at: 10)
        session.tick(at: 12)
        session.avSync(ms: 20, at: 12)
        session.tick(at: 14)
        XCTAssertEqual(session.totals.maxAvSyncMs, 150)
        XCTAssertEqual(session.totals.avSyncOver100msSeconds, 2, accuracy: 0.001)
    }

    /// The audio output's first steps are kept, in order and as tokens only.
    func testAudioStartKeepsTheFirstStepsAsTokens() throws {
        var session = PlaybackSessionAccumulator(startedAt: 100)
        XCTAssertNil(session.totals.audioStart)
        session.audioStartEvent("previous_player_closed", at: 100.26)
        session.audioStartEvent("player_waiting:evaluating_buffering_rate", at: 101)
        session.audioFault("decode_error", at: 101.5)
        session.audioFault("compressed_start_failed", at: 102.44)
        session.audioStartEvent("https://server.example.com/x", at: 103)
        let steps = try XCTUnwrap(session.totals.audioStart)
        XCTAssertEqual(steps.prefix(3), ["previous_player_closed at 0.3 s",
                                         "player_waiting:evaluating_buffering_rate at 1.0 s",
                                         "compressed_start_failed at 2.4 s"])
        XCTAssertFalse(steps.contains { $0.contains("example") })
        for second in 0..<100 { session.audioStartEvent("player_playing", at: 110 + Double(second)) }
        XCTAssertEqual(session.totals.audioStart?.count, PlaybackSessionAccumulator.maxAudioStartEvents)
        XCTAssertEqual(session.totals.audioStart?.first, steps.first)
    }

    func testTimelineKeepsOnlyMinutesWithProblems() {
        var session = playing()
        session.counter(.dropped, value: 0, at: 6)
        for second in stride(from: 6.0, through: 130, by: 1) { session.tick(at: second) }
        session.counter(.dropped, value: 9, at: 131)
        session.audioFault("decode_error", at: 132)
        XCTAssertEqual(session.timeline.map(\.minute), [2])
        XCTAssertEqual(session.timeline.first?.droppedFrames, 9)
        XCTAssertEqual(session.timeline.first?.faults, ["decode_error": 1])
    }

    /// Every played minute keeps its highest memory reading, so a quiet
    /// session still shows memory climbing towards the system's limit.
    func testEveryMinuteKeepsItsHighestMemoryReading() {
        var session = playing()
        for second in stride(from: 1.0, through: 179, by: 1) {
            session.tick(at: second)
            session.memory(mb: 600 + Int(second))
        }
        session.memory(mb: nil) // an unreadable sample changes nothing
        XCTAssertEqual(session.timeline.map(\.minute), [0, 1, 2])
        XCTAssertEqual(session.timeline.map(\.memoryMB), [659, 719, 779])
        XCTAssertTrue(session.timeline.allSatisfy(\.isQuiet), "memory use isn't a problem")
    }

    func testSummaryShowsFirstAndHighestMemory() throws {
        var report = PlaybackSessionReport(
            startedAt: Date(), updatedAt: Date(),
            app: AppHealthAppInfo(version: "0.14.3", build: "78", os: "tvOS 27.0", device: "AppleTV14,1"),
            setup: .init(), media: .init(), totals: .init(), timeline: [], notMeasured: [])
        XCTAssertNil(report.memorySummary)
        report.timeline = [.init(minute: 0, memoryMB: 640), .init(minute: 9, memoryMB: 1690), .init(minute: 10, memoryMB: 1500)]
        // Counts use the locale's number format, for example 1,690 in English.
        XCTAssertEqual(report.memorySummary, "640 MB in minute 0, highest \(1690.formatted()) MB in minute 9")
        XCTAssertTrue(report.summaryRows.contains { $0.label == "Memory" && $0.value == report.memorySummary })

        // A minute saved before readings existed still loads, without one.
        let old = #"{"minute":2,"droppedFrames":9,"decoderDroppedFrames":0,"delayedFrames":0,"rebufferSeconds":0,"stallSeconds":0,"faults":{}}"#
        XCTAssertNil(try JSONDecoder().decode(PlaybackSessionReport.Minute.self, from: Data(old.utf8)).memoryMB)
    }

    @MainActor
    func testFiveHourSessionWithProblemsEveryMinuteStaysSmall() throws {
        var session = playing()
        session.counter(.dropped, value: 0, at: 6)
        var dropped = 0
        for second in stride(from: 6.0, through: 5 * 3600, by: 1) {
            session.tick(at: second)
            session.memory(mb: 700 + Int(second) / 60)
            if Int(second) % 60 == 30 {
                dropped += 3
                session.counter(.dropped, value: dropped, at: second)
                session.avSync(ms: 180, at: second)
                session.audioFault("decode_error", at: second)
            }
        }
        XCTAssertLessThanOrEqual(session.timeline.count, PlaybackSessionAccumulator.maxTimelineMinutes)
        let report = PlaybackSessionRecorder.finish(
            PlaybackSessionReport(startedAt: Date(), updatedAt: Date(),
                                  app: AppHealthAppInfo(version: "0.14.3", build: "57", os: "tvOS 27.0", device: "AppleTV14,1"),
                                  setup: .init(), media: .init(), totals: .init(), timeline: [], notMeasured: []),
            session)
        let size = try XCTUnwrap(PlaybackSessionRecorder.encode(report)).count
        XCTAssertLessThan(size, 64 * 1024, "the report stays small however long or big the movie")
    }

    func testWarmupOnlyCountsDroppedFrames() {
        var session = playing()
        session.counter(.dropped, value: 2, at: 0.5)
        session.counter(.delayed, value: 9, at: 0.5)
        session.counter(.dropped, value: 5, at: 2)
        session.counter(.delayed, value: 30, at: 2)
        session.counter(.decoderDropped, value: 0, at: 2)
        session.counter(.decoderDropped, value: 4, at: 3)
        XCTAssertEqual(session.totals.warmupDroppedFrames, 5)
        XCTAssertEqual(session.totals.delayedFrames, 0)
        XCTAssertEqual(session.totals.decoderDroppedFrames, 0)
    }

    @MainActor
    func testWorstCaseFaultTimelineIsTrimmedToFit() throws {
        var session = playing()
        for minute in 0..<PlaybackSessionAccumulator.maxTimelineMinutes {
            let second = 10 + Double(minute) * 60
            for seconds in stride(from: second - 59, through: second, by: 1) where seconds > 0 { session.tick(at: seconds) }
            for kind in 0..<PlaybackSessionAccumulator.maxFaultKinds + 4 { session.audioFault("audio_fault_kind_\(kind)", at: second) }
        }
        let report = PlaybackSessionRecorder.finish(
            PlaybackSessionReport(startedAt: Date(), updatedAt: Date(),
                                  app: AppHealthAppInfo(version: "0.14.3", build: "57", os: "tvOS 27.0", device: "AppleTV14,1"),
                                  setup: .init(), media: .init(), totals: .init(), timeline: [], notMeasured: []),
            session)
        let size = try XCTUnwrap(PlaybackSessionRecorder.encode(report)).count
        XCTAssertLessThanOrEqual(size, PlaybackSessionRecorder.maxEncodedBytes)
        XCTAssertFalse(report.timeline.isEmpty, "the newest problem minutes are kept")
        XCTAssertEqual(report.timeline.last?.minute, PlaybackSessionAccumulator.maxTimelineMinutes - 1)
    }

    func testRefillingRightAfterASeekIsNotARebuffer() {
        var session = playing()
        for second in 1...30 { session.tick(at: TimeInterval(second)) }
        session.seeked(at: 30)
        session.setBuffering(true, at: 31)
        session.setBuffering(false, at: 33)
        XCTAssertEqual(session.totals.rebuffers, 0)
        for second in 34...60 { session.tick(at: TimeInterval(second)) }
        session.setBuffering(true, at: 60) // a stall in steady playback
        session.setBuffering(false, at: 62)
        XCTAssertEqual(session.totals.rebuffers, 1)
    }

    func testHiddenVideoDoesNotCountDropsOrSync() {
        var session = playing()
        session.counter(.dropped, value: 0, at: 6)
        session.setVideoVisible(false, at: 10)
        session.counter(.dropped, value: 500, at: 30)
        session.avSync(ms: 900, at: 30)
        session.setVideoVisible(true, at: 40)
        session.counter(.dropped, value: 503, at: 50)
        XCTAssertEqual(session.totals.droppedFrames, 3)
        XCTAssertNil(session.totals.maxAvSyncMs)
    }

    /// On AirPlay the first frame is held until the speakers start; that
    /// wait is startup, not playback.
    func testHeldFirstFrameIsStartupNotPlayback() {
        var session = PlaybackSessionAccumulator(startedAt: 0)
        session.setPlaying(true, at: 1)
        for second in 1...4 { session.position(0, at: TimeInterval(second)) }
        for second in 5...10 { session.position(Double(second - 4), at: TimeInterval(second)) }
        XCTAssertEqual(session.totals.firstFrameSeconds, 1)
        XCTAssertEqual(session.totals.playbackStartSeconds, 5)
        XCTAssertEqual(session.totals.playedSeconds, 5, accuracy: 0.001)
        XCTAssertEqual(session.totals.stalls, 0)
    }

    /// A stopped playhead with no buffering is how a parked audio clock
    /// shows, since video waits for it and A/V sync stays near zero.
    func testStoppedPlayheadInSteadyPlaybackIsAStall() {
        var session = playing()
        for second in 1...20 { session.position(Double(second), at: TimeInterval(second)) }
        for second in 21...25 { session.position(20, at: TimeInterval(second)) }
        for second in 26...30 { session.position(Double(second - 5), at: TimeInterval(second)) }
        XCTAssertEqual(session.totals.stalls, 1)
        XCTAssertEqual(session.totals.stallSeconds, 5, accuracy: 0.001)
        XCTAssertEqual(session.timeline.map(\.minute), [0])
    }

    func testHoldsDuringWarmupBufferingOrPauseAreNotStalls() {
        var session = playing()
        for second in 1...20 { session.position(Double(second), at: TimeInterval(second)) }
        session.seeked(at: 20)
        for second in 21...24 { session.position(100, at: TimeInterval(second)) } // AirPlay engaging after a seek
        session.setBuffering(true, at: 30)
        for second in 31...40 { session.position(100, at: TimeInterval(second)) }
        session.setBuffering(false, at: 40)
        session.setPlaying(false, at: 41)
        for second in 42...60 { session.position(100, at: TimeInterval(second)) }
        XCTAssertEqual(session.totals.stalls, 0)
    }

    func testFrameRateMatchFlagsJudder() {
        var report = PlaybackSessionReport(
            startedAt: Date(), updatedAt: Date(),
            app: AppHealthAppInfo(version: "0.14.3", build: "57", os: "tvOS 27.0", device: "AppleTV14,1"),
            setup: .init(), media: .init(), totals: .init(), timeline: [], notMeasured: [])
        XCTAssertNil(report.frameRateMatched)
        for (fps, hz, matched) in [(23.976, 59.94, false), (24, 60, false), (23.976, 23.976, true), (25, 50, true), (29.97, 59.94, true)] {
            report.media.contentFps = fps
            report.setup.displayRefreshHz = hz
            XCTAssertEqual(report.frameRateMatched, matched, "\(fps) fps on \(hz) Hz")
        }
    }

    func testDolbyVisionOutputIsReportedAsWhatTheDisplayCanShow() {
        func shown(_ output: String, base: String, _ display: [String]?) -> String {
            PlaybackSessionRecorder.shownDynamicRange(output: output, base: base, displayHDR: display)
        }
        // A Dolby Vision display shows Dolby Vision.
        XCTAssertEqual(shown("dolby_vision", base: "hdr10", ["hdr10", "dolby_vision", "hlg"]), "dolby_vision")
        // An HDR10-only display shows the HDR10 base picture.
        XCTAssertEqual(shown("dolby_vision", base: "hdr10", ["hdr10"]), "hdr10")
        // Profile 8.4 has an HLG base.
        XCTAssertEqual(shown("dolby_vision", base: "hlg", ["hdr10", "hlg"]), "hlg")
        // A display without the base picture's range, or without HDR, shows SDR.
        XCTAssertEqual(shown("dolby_vision", base: "hlg", ["hdr10"]), "sdr")
        XCTAssertEqual(shown("dolby_vision", base: "hdr10", []), "sdr")
        // Unknown display formats leave the player's label alone.
        XCTAssertEqual(shown("dolby_vision", base: "hdr10", nil), "dolby_vision")
        // Only Dolby Vision is corrected.
        XCTAssertEqual(shown("hdr10", base: "hdr10", ["hlg"]), "hdr10")
        XCTAssertEqual(shown("sdr", base: "sdr", []), "sdr")
    }

    /// The recorder works the output out again each time either the video
    /// format or the display's formats arrive, so the order doesn't matter.
    func testDolbyVisionOutputIsTheSameWhicheverOfFormatAndDisplayArrivesFirst() {
        var displayHDR: [String]?
        var reported: String?
        func apply() {
            reported = PlaybackSessionRecorder.shownDynamicRange(output: "dolby_vision", base: "hdr10", displayHDR: displayHDR)
        }
        // The video format first: the player's label stands until the display is known.
        apply()
        XCTAssertEqual(reported, "dolby_vision")
        displayHDR = ["hdr10"]
        apply()
        XCTAssertEqual(reported, "hdr10")
        // The display first.
        reported = nil
        apply()
        XCTAssertEqual(reported, "hdr10")
        // A display switch to a Dolby Vision mode list restores the label.
        displayHDR = ["hdr10", "dolby_vision"]
        apply()
        XCTAssertEqual(reported, "dolby_vision")
    }

    func testNetworkSpeedIsOnlyReadWhileTheDemuxerIsFilling() {
        let settled = VividMPVPlayer.networkSettleSamples
        let filling: [String: Any] = ["idle": false, "eof": false, "raw-input-rate": Int64(2_500_000)]
        XCTAssertTrue(VividMPVPlayer.demuxerIsFilling(filling))
        XCTAssertEqual(VividMPVPlayer.networkKbps(filling, fillingSamples: settled), 20_000)
        // The rate still covers time before the demuxer started filling.
        XCTAssertNil(VividMPVPlayer.networkKbps(filling, fillingSamples: settled - 1))

        // A full cache: the demuxer only replaces what playback uses.
        let idle: [String: Any] = ["idle": true, "eof": false, "raw-input-rate": Int64(98_500)]
        XCTAssertFalse(VividMPVPlayer.demuxerIsFilling(idle))
        XCTAssertNil(VividMPVPlayer.networkKbps(idle, fillingSamples: settled))

        // The end of the file.
        let ended: [String: Any] = ["idle": false, "eof": true, "raw-input-rate": Int64(98_500)]
        XCTAssertFalse(VividMPVPlayer.demuxerIsFilling(ended))
        XCTAssertNil(VividMPVPlayer.networkKbps(ended, fillingSamples: settled))

        // Missing keys: no state yet, no idle flag, no rate.
        XCTAssertFalse(VividMPVPlayer.demuxerIsFilling([:]))
        XCTAssertNil(VividMPVPlayer.networkKbps([:], fillingSamples: settled))
        XCTAssertFalse(VividMPVPlayer.demuxerIsFilling(["raw-input-rate": Int64(2_500_000)]))
        XCTAssertNil(VividMPVPlayer.networkKbps(["idle": false], fillingSamples: settled))
        // Without an eof flag, a demuxer that isn't idle is filling.
        XCTAssertEqual(VividMPVPlayer.networkKbps(["idle": false, "raw-input-rate": 125_000.0], fillingSamples: settled), 1000)
        // A stalled read isn't a speed.
        XCTAssertNil(VividMPVPlayer.networkKbps(["idle": false, "raw-input-rate": Int64(0)], fillingSamples: settled))
    }

    func testFullCacheReadRateNeverBecomesTheLowestNetworkSpeed() {
        var session = playing()
        let settled = VividMPVPlayer.networkSettleSamples
        let filling: [String: Any] = ["idle": false, "eof": false, "raw-input-rate": Int64(2_500_000)]
        let idle: [String: Any] = ["idle": true, "eof": false, "raw-input-rate": Int64(98_500)]
        session.networkKbps(VividMPVPlayer.networkKbps(filling, fillingSamples: settled))
        session.networkKbps(VividMPVPlayer.networkKbps(idle, fillingSamples: 0))
        XCTAssertEqual(session.totals.lowestNetworkKbps, 20_000)
    }

    /// At the end the player stops counting playback; the last frame held
    /// under Next Up isn't a stall or played time.
    func testHeldLastFrameAfterTheEndIsNotAStallOrPlayback() {
        var session = playing()
        for second in 1...30 { session.position(Double(second), at: TimeInterval(second)) }
        session.setPlaying(false, at: 30)
        for second in 31...90 { session.position(30, at: TimeInterval(second)) }
        session.ended(reason: "ended", at: 90)
        XCTAssertEqual(session.totals.stalls, 0)
        XCTAssertEqual(session.totals.playedSeconds, 30, accuracy: 0.001)
    }

    func testPausedTimeIsNotPlayedTime() {
        var session = playing()
        for second in 1...10 { session.tick(at: TimeInterval(second)) }
        session.setPlaying(false, at: 10)
        for second in 11...100 { session.tick(at: TimeInterval(second)) }
        XCTAssertEqual(session.totals.playedSeconds, 10, accuracy: 0.001)
    }

    func testFormatTokensRejectFreeTextAndAddresses() {
        XCTAssertEqual(VividMPVPlayer.formatToken("HEVC"), "hevc")
        XCTAssertEqual(VividMPVPlayer.formatToken("spdif-eac3"), "spdif-eac3")
        XCTAssertNil(VividMPVPlayer.formatToken("https://media.example.com/video.mkv"))
        XCTAssertNil(VividMPVPlayer.formatToken("My Movie Title"))
        XCTAssertNil(VividMPVPlayer.formatToken("192.168.1.20:8096/x"))
        XCTAssertNil(VividMPVPlayer.formatToken("192.168.1.20"))
        XCTAssertNil(VividMPVPlayer.formatToken("nas.local"))
    }

    func testFaultNamesStayBounded() {
        var session = playing()
        for index in 0..<500 { session.audioFault("fault_\(index)", at: 10) }
        session.audioFault("https://server.example.com/x", at: 10)
        XCTAssertLessThanOrEqual(session.totals.audioFaults.count, PlaybackSessionAccumulator.maxFaultKinds + 1)
        XCTAssertEqual(session.totals.audioFaults.values.reduce(0, +), 501)
        XCTAssertFalse(session.totals.audioFaults.keys.contains { $0.contains("example") })
    }

    @MainActor
    func testStuckLoadingAfterASeekIsRecordedAsAWaitAndHeadlined() {
        var session = playing()
        for second in 1...10 { session.tick(at: TimeInterval(second)) }
        session.seeked(at: 10)
        session.setBuffering(true, at: 11)
        for second in 12...31 { session.tick(at: TimeInterval(second)) }
        session.ended(reason: "stopped", at: 31)
        XCTAssertEqual(session.totals.rebuffers, 0, "Loading after a seek still isn't a rebuffer")
        XCTAssertEqual(session.totals.playedSeconds, 11, accuracy: 0.001, "Including the second before loading began")
        XCTAssertEqual(session.totals.waitSeconds ?? 0, 20, accuracy: 0.001)
        XCTAssertEqual(session.totals.longestWaitSeconds ?? 0, 20, accuracy: 0.001)
        XCTAssertEqual(session.totals.pausedSeconds, 0)
        let report = PlaybackSessionReport(
            startedAt: Date(timeIntervalSince1970: 1_790_000_000), updatedAt: Date(timeIntervalSince1970: 1_790_000_000),
            app: AppHealthAppInfo(version: "0.14.3", build: "65", os: "iOS 27.0", device: "iPhone18,2"),
            setup: .init(), media: .init(), totals: session.totals, timeline: [], notMeasured: [])
        XCTAssertTrue(report.headline.contains("waited 20 s to load"))
        XCTAssertTrue(report.summaryRows.contains { $0.label == "Waiting to load" && $0.value == "20 s, longest 20 s" })
    }

    func testShortWaitsAreRecordedButNotHeadlined() {
        var session = playing()
        session.seeked(at: 10)
        session.setBuffering(true, at: 10)
        session.setBuffering(false, at: 12)
        XCTAssertEqual(session.totals.waitSeconds ?? 0, 2, accuracy: 0.001)
        XCTAssertEqual(session.totals.longestWaitSeconds ?? 0, 2, accuracy: 0.001)
        let report = PlaybackSessionReport(
            startedAt: Date(timeIntervalSince1970: 1_790_000_000), updatedAt: Date(timeIntervalSince1970: 1_790_000_000),
            app: AppHealthAppInfo(version: "0.14.3", build: "65", os: "iOS 27.0", device: "iPhone18,2"),
            setup: .init(), media: .init(), totals: session.totals, timeline: [], notMeasured: [])
        XCTAssertFalse(report.headline.contains("waited"))
    }

    /// The player reports "not playing" while a seek runs, before any
    /// buffering; that is loading the viewer waits on, not a pause.
    func testSlowSeekWithoutBufferingIsAWaitNotAPause() {
        var session = playing()
        for second in 1...10 { session.tick(at: TimeInterval(second)) }
        session.seeked(at: 10)
        session.setPlaying(false, at: 10)
        session.setSeeking(true, at: 10)
        for second in 11...30 { session.tick(at: TimeInterval(second)) }
        session.setSeeking(false, at: 30)
        session.setPlaying(true, at: 30)
        XCTAssertEqual(session.totals.pausedSeconds ?? 0, 0, accuracy: 0.001)
        XCTAssertEqual(session.totals.waitSeconds ?? 0, 20, accuracy: 0.001)
        XCTAssertEqual(session.totals.longestWaitSeconds ?? 0, 20, accuracy: 0.001)
        XCTAssertEqual(session.totals.playedSeconds, 10, accuracy: 0.001)
    }

    /// A wait that spans the seek and the buffering after it is one wait.
    func testSeekThenBufferingIsOneWait() {
        var session = playing()
        session.seeked(at: 10)
        session.setPlaying(false, at: 10)
        session.setSeeking(true, at: 10)
        for second in 11...14 { session.tick(at: TimeInterval(second)) }
        session.setBuffering(true, at: 14)
        session.setSeeking(false, at: 14)
        for second in 15...22 { session.tick(at: TimeInterval(second)) }
        session.setBuffering(false, at: 22)
        session.setPlaying(true, at: 22)
        session.setSeeking(true, at: 40)
        session.setSeeking(false, at: 42)
        XCTAssertEqual(session.totals.waitSeconds ?? 0, 14, accuracy: 0.001)
        XCTAssertEqual(session.totals.longestWaitSeconds ?? 0, 12, accuracy: 0.001)
    }

    /// The app being suspended mid-load mustn't turn into an hour-long wait.
    func testLongestWaitUsesTheSameCappedTimeAsTheTotal() {
        var session = PlaybackSessionAccumulator(startedAt: 0)
        session.setBuffering(true, at: 1)
        session.tick(at: 3_601)
        XCTAssertEqual(session.totals.waitSeconds ?? 0, 5, accuracy: 0.001)
        XCTAssertEqual(session.totals.longestWaitSeconds ?? 0, 5, accuracy: 0.001)
    }

    func testPausedTimeIsRecordedOnlyAfterPlaybackStarts() {
        var session = PlaybackSessionAccumulator(startedAt: 0)
        for second in 1...5 { session.tick(at: TimeInterval(second)) } // still opening
        XCTAssertEqual(session.totals.pausedSeconds, 0)
        session.setPlaying(true, at: 5)
        session.position(nil, at: 5)
        for second in 6...10 { session.tick(at: TimeInterval(second)) }
        session.setPlaying(false, at: 10)
        for second in 11...40 { session.tick(at: TimeInterval(second)) }
        session.ended(reason: "stopped", at: 40)
        XCTAssertEqual(session.totals.pausedSeconds ?? 0, 30, accuracy: 0.001)
        XCTAssertEqual(session.totals.playedSeconds, 5, accuracy: 0.001)
        XCTAssertEqual(session.totals.waitSeconds, 0)
    }

    func testTotalsSavedBeforeWaitAndPauseFieldsStillLoad() throws {
        let saved = Data(#"{"audioFaults":{},"audioOutputChanges":0,"avSyncOver100msSeconds":0,"decoderDroppedFrames":0,"delayedFrames":0,"displaySwitches":0,"droppedFrames":0,"endReason":"stopped","firstFrameSeconds":0.7,"lowestNetworkKbps":8,"playbackStartSeconds":2,"playedSeconds":1.5,"rebufferSeconds":0,"rebuffers":0,"reloads":0,"seeks":1,"stallSeconds":0,"stalls":0,"warmupSeconds":2.9}"#.utf8)
        let totals = try JSONDecoder().decode(PlaybackSessionReport.Totals.self, from: saved)
        XCTAssertEqual(totals.seeks, 1)
        XCTAssertNil(totals.pausedSeconds)
        XCTAssertNil(totals.waitSeconds)
        XCTAssertNil(totals.longestWaitSeconds)
        XCTAssertNil(totals.controlsShown)
        XCTAssertNil(totals.controlsHiddenEarly)
    }

    func testControlsHidingRightAfterAppearingIsRecordedWithCausesAndTime() {
        var session = playing()
        session.controlsChanged(visible: true, cause: "video_tap", at: 10)
        session.controlsChanged(visible: false, cause: "background_tap", at: 10.12)
        XCTAssertEqual(session.totals.controlsShown, 1)
        XCTAssertEqual(session.totals.shortestControlsVisibleMs, 120)
        XCTAssertEqual(session.totals.controlsHiddenEarly, ["video_tap>background_tap": 1])
        XCTAssertEqual(session.totals.recentEarlyControlsHides, ["video_tap>background_tap 120 ms"])
    }

    @MainActor
    func testNormalAutoHideIsNotAnEarlyHide() {
        var session = playing()
        session.controlsChanged(visible: true, cause: "video_tap", at: 10)
        session.controlsChanged(visible: false, cause: "auto_hide", at: 15.1)
        session.controlsChanged(visible: false, cause: "file_loaded", at: 20) // already hidden
        XCTAssertEqual(session.totals.controlsShown, 1)
        XCTAssertEqual(session.totals.shortestControlsVisibleMs, 5100)
        XCTAssertNil(session.totals.controlsHiddenEarly)
        XCTAssertNil(session.totals.recentEarlyControlsHides)
        var report = PlaybackSessionReport(
            startedAt: Date(timeIntervalSince1970: 1_790_000_000), updatedAt: Date(timeIntervalSince1970: 1_790_000_000),
            app: AppHealthAppInfo(version: "0.14.3", build: "76", os: "iPadOS 27.2", device: "iPad13,18"),
            setup: .init(), media: .init(), totals: .init(), timeline: [], notMeasured: [])
        report.totals = session.totals
        XCTAssertFalse(report.headline.contains("controls"))
        XCTAssertTrue(report.summaryRows.contains { $0.label == "Controls hid early" && $0.value == "None" })
    }

    #if os(iOS)
    @MainActor
    func testRecordTakesThePlayMethodAndSkipsTheEndOfVideoControls() throws {
        let recorder = PlaybackSessionRecorder.shared
        recorder.setPlayMethod("transcode") // set before the load starts the record
        recorder.begin(matchContentEnabled: false)
        defer { recorder.end(reason: "stopped") }
        XCTAssertEqual(recorder.latest()?.setup.playMethod, "transcode")

        let model = PlayerViewModel()
        defer { model.cleanup() }
        model.setControlsVisible(true, cause: .playbackEnded)
        model.setControlsVisible(false, cause: .nextUp)
        let afterEnd = try XCTUnwrap(recorder.latest()).totals
        XCTAssertNil(afterEnd.controlsShown)
        XCTAssertNil(afterEnd.controlsHiddenEarly)

        model.toggleControls(cause: .videoTap)
        model.toggleControls(cause: .backgroundTap)
        let afterTaps = try XCTUnwrap(recorder.latest()).totals
        XCTAssertEqual(afterTaps.controlsShown, 1)
        XCTAssertEqual(afterTaps.controlsHiddenEarly, ["video_tap>background_tap": 1])
    }
    #endif

    func testEarlyControlsHidesStayBoundedAndTokenised() {
        var session = playing()
        for index in 0..<40 {
            let time = 10 + Double(index)
            session.controlsChanged(visible: true, cause: "cause_\(index)", at: time)
            session.controlsChanged(visible: false, cause: "https://server.example.com/x", at: time + 0.1)
        }
        let early = session.totals.controlsHiddenEarly ?? [:]
        XCTAssertLessThanOrEqual(early.count, PlaybackSessionAccumulator.maxFaultKinds + 1)
        XCTAssertEqual(early.values.reduce(0, +), 40)
        XCTAssertEqual(session.totals.recentEarlyControlsHides?.count, PlaybackSessionAccumulator.maxRecentControlsHides)
        XCTAssertFalse((session.totals.recentEarlyControlsHides ?? []).contains { $0.contains("example") })
        XCTAssertFalse(early.keys.contains { $0.contains("example") })
    }

    // MARK: Interruptions, route changes, holds and stall context

    /// Plays steadily to `stopAt`, then holds the playhead there until `until`.
    private func stall(_ session: inout PlaybackSessionAccumulator, from start: Int, stopAt: Int, until: Int) {
        for second in start...stopAt { session.position(Double(second), at: TimeInterval(second)) }
        for second in (stopAt + 1)...until { session.position(Double(stopAt), at: TimeInterval(second)) }
    }

    func testInterruptionsAreCountedWithReasonsAndResumeAdvice() {
        var session = playing()
        XCTAssertEqual(session.totals.interruptionsBegan, 0, "zero, not nil, in a build that records them")
        session.audioInterruption(began: true, reason: "default", shouldResume: false, at: 100)
        session.audioInterruption(began: false, reason: nil, shouldResume: true, at: 160.4)
        session.audioInterruption(began: true, reason: nil, shouldResume: false, at: 200) // tvOS gives no reason
        session.audioInterruption(began: false, reason: nil, shouldResume: false, at: 210)
        XCTAssertEqual(session.totals.interruptionsBegan, 2)
        XCTAssertEqual(session.totals.interruptionsEnded, 2)
        XCTAssertEqual(session.totals.interruptionsEndedShouldResume, 1)
        XCTAssertEqual(session.totals.interruptionReasons, ["default": 1])
        XCTAssertEqual(session.totals.recentInterruptions, [
            "began:default at 100 s", "ended:should_resume at 160 s", "began at 200 s", "ended at 210 s",
        ])
    }

    func testInterruptionReasonAndRouteReasonTokens() {
        XCTAssertEqual(PlaybackSessionRecorder.interruptionReasonToken(nil), "not_reported")
        XCTAssertEqual(
            PlaybackSessionRecorder.interruptionReasonToken(AVAudioSession.InterruptionReason.default.rawValue), "default")
        XCTAssertEqual(
            PlaybackSessionRecorder.interruptionReasonToken(AVAudioSession.InterruptionReason.builtInMicMuted.rawValue),
            "built_in_mic_muted")
        XCTAssertEqual(
            PlaybackSessionRecorder.interruptionReasonToken(AVAudioSession.InterruptionReason.routeDisconnected.rawValue),
            "route_disconnected")
        XCTAssertEqual(PlaybackSessionRecorder.interruptionReasonToken(99), "other")
        XCTAssertEqual(PlaybackSessionRecorder.routeChangeReasonToken(.oldDeviceUnavailable), "old_device_unavailable")
        XCTAssertEqual(PlaybackSessionRecorder.routeChangeReasonToken(.routeConfigurationChange), "configuration_change")
        XCTAssertEqual(PlaybackSessionRecorder.routeChangeReasonToken(nil), "unknown")
        // Every token fits the report's token rule, so none is replaced.
        for reason in [AVAudioSession.RouteChangeReason.newDeviceAvailable, .oldDeviceUnavailable, .categoryChange,
                       .override, .wakeFromSleep, .noSuitableRouteForCategory, .routeConfigurationChange, .unknown] {
            let token = PlaybackSessionRecorder.routeChangeReasonToken(reason)
            XCTAssertEqual(VividMPVPlayer.formatToken(token), token)
        }
        for raw in [nil, 0, 1, 2, 3, 4, 5, 6] as [UInt?] {
            let token = PlaybackSessionRecorder.interruptionReasonToken(raw)
            XCTAssertEqual(VividMPVPlayer.formatToken(token), token)
        }
    }

    /// A route change as the recorder reports it: the count as it arrives,
    /// then the list entry once the output it changed to has been read.
    private func routeChange(
        _ session: inout PlaybackSessionAccumulator, _ reason: String, from old: String, to new: String,
        at time: TimeInterval
    ) {
        session.audioRouteChanged(reason: reason, at: time)
        session.audioRouteChangeOutputs(reason: reason, from: old, to: new, at: time)
    }

    func testRouteChangesKeepReasonAndPortTypesOnlyAndStayBounded() {
        var session = playing()
        // Counted as it arrives; the list waits for the output it changed to.
        session.audioRouteChanged(reason: "old_device_unavailable", at: 1325.2)
        XCTAssertEqual(session.totals.routeChanges, ["old_device_unavailable": 1])
        XCTAssertNil(session.totals.recentRouteChanges)
        session.audioRouteChangeOutputs(reason: "old_device_unavailable", from: "headphones", to: "speaker", at: 1325.2)
        XCTAssertEqual(session.totals.recentRouteChanges, ["old_device_unavailable:headphones>speaker at 1325 s"])
        XCTAssertEqual(session.totals.routeChanges, ["old_device_unavailable": 1], "the list entry isn't a second count")
        XCTAssertEqual(session.totals.audioOutputChanges, 0, "the existing count has its own call")
        // Anything that isn't a short token is replaced, never kept.
        routeChange(&session, "override", from: "Example Headphones", to: "https://x.example.com", at: 1330)
        XCTAssertEqual(session.totals.recentRouteChanges?.last, "override:other>other at 1330 s")
        for index in 0..<30 {
            routeChange(&session, "reason\(index)", from: "speaker", to: "airplay", at: 1400 + Double(index))
        }
        XCTAssertEqual(session.totals.recentRouteChanges?.count, PlaybackSessionAccumulator.maxRecentAudioEvents)
        XCTAssertEqual(session.totals.recentRouteChanges?.last, "reason29:speaker>airplay at 1429 s")
        XCTAssertLessThanOrEqual(session.totals.routeChanges?.count ?? 0, PlaybackSessionAccumulator.maxFaultKinds + 1)
        XCTAssertEqual(session.totals.routeChanges?.values.reduce(0, +), 32)
    }

    func testAHoldThatPausesIsCountedOnceWithHowItEndedAndHowLong() {
        var session = playing()
        session.localHoldBegan(reason: "interruption", pausing: true, at: 100)
        session.setPlaying(false, at: 100)
        // Headphones lost during the call: the open hold stays as it is.
        session.localHoldBegan(reason: "output_lost", pausing: false, at: 110)
        XCTAssertEqual(session.totals.localHolds, ["interruption": 1])
        XCTAssertNil(session.totals.recentLocalHolds, "an open hold isn't listed until it ends")
        session.localHoldEnded(by: "play", at: 142.3)
        session.localHoldEnded(by: "stop", at: 150) // nothing is held any more
        XCTAssertEqual(session.totals.localHoldEnds, ["play": 1])
        XCTAssertEqual(session.totals.localHeldSeconds ?? 0, 42.3, accuracy: 0.001)
        XCTAssertEqual(session.totals.recentLocalHolds, ["interruption>play 42 s at 100 s"])
    }

    func testHoldsOverAPausedPlayerAndLostOutputsAreToldApart() {
        var session = playing()
        session.setPlaying(false, at: 50)
        // A call over a paused player holds only until the call ends.
        session.localHoldBegan(reason: "interruption", pausing: false, at: 52)
        session.localHoldEnded(by: "interruption_ended", at: 56)
        // Headphones lost during a call keep the open hold, which the
        // controller then ends only on Play, not when the call ends.
        session.localHoldBegan(reason: "interruption", pausing: false, at: 60)
        session.localHoldBegan(reason: "output_lost", pausing: false, at: 65)
        session.localHoldEnded(by: "play", at: 70)
        session.localHoldBegan(reason: "output_lost", pausing: true, at: 80)
        session.localHoldEnded(by: "window_play", at: 90)
        session.localHoldBegan(reason: "interruption", pausing: true, at: 95)
        session.ended(reason: "stopped", at: 100)
        XCTAssertEqual(session.totals.localHolds, ["interruption_while_paused": 2, "output_lost": 1, "interruption": 1])
        XCTAssertEqual(
            session.totals.localHoldEnds, ["interruption_ended": 1, "play": 1, "window_play": 1, "session_end": 1])
        XCTAssertEqual(session.totals.localHeldSeconds ?? 0, 29, accuracy: 0.001)
        XCTAssertEqual(session.totals.recentLocalHolds, [
            "interruption_while_paused>interruption_ended 4 s at 52 s",
            "interruption_while_paused>play 10 s at 60 s",
            "output_lost>window_play 10 s at 80 s",
            "interruption>session_end 5 s at 95 s",
        ])
    }

    func testAStallRecordsItsLengthAudioPathAndWhatCameBefore() {
        var session = playing()
        session.setAudioPassthrough(true)
        XCTAssertEqual(session.totals.longestStallSeconds, 0)
        for second in 1...20 { session.position(Double(second), at: TimeInterval(second)) }
        session.audioInterruption(began: true, reason: "default", shouldResume: false, at: 18)
        for second in 21...32 { session.position(20, at: TimeInterval(second)) } // stopped at 20 for 12 s
        for second in 33...60 { session.position(Double(second - 12), at: TimeInterval(second)) }
        XCTAssertEqual(session.totals.stalls, 1)
        XCTAssertEqual(session.totals.stallSeconds, 12, accuracy: 0.001)
        XCTAssertEqual(session.totals.longestStallSeconds ?? 0, 12, accuracy: 0.001)
        XCTAssertEqual(session.totals.recentStalls, ["passthrough,after_interruption 12 s at 20 s"])
        XCTAssertEqual(session.totals.stallContexts, ["passthrough,after_interruption": 1])

        // A shorter stall long after the interruption, on decoded audio.
        session.setAudioPassthrough(false)
        for second in 61...64 { session.position(48, at: TimeInterval(second)) }
        for second in 65...70 { session.position(Double(second - 16), at: TimeInterval(second)) }
        XCTAssertEqual(session.totals.stalls, 2)
        XCTAssertEqual(session.totals.longestStallSeconds ?? 0, 12, accuracy: 0.001)
        XCTAssertEqual(session.totals.recentStalls, ["passthrough,after_interruption 12 s at 20 s", "pcm 4 s at 60 s"])
        XCTAssertEqual(session.totals.stallContexts, ["passthrough,after_interruption": 1, "pcm": 1])
    }

    /// Resuming starts 5 seconds of warm-up, when a stall can't begin, so a
    /// freeze straight after a hold's Play is first seen 6 seconds later and
    /// timed from the last warm-up reading.
    func testAFreezeRightAfterAHoldsPlayNamesTheHold() {
        var session = playing()
        for second in 1...30 { session.position(Double(second), at: TimeInterval(second)) }
        routeChange(&session, "old_device_unavailable", from: "bluetooth", to: "speaker", at: 30)
        session.localHoldBegan(reason: "output_lost", pausing: true, at: 30)
        session.setPlaying(false, at: 30)
        for second in 31...90 { session.position(30, at: TimeInterval(second)) }
        session.localHoldEnded(by: "play", at: 90)
        session.setPlaying(true, at: 90)
        for second in 91...110 { session.position(30, at: TimeInterval(second)) } // the clock never restarts
        XCTAssertEqual(session.totals.stalls, 1)
        XCTAssertEqual(session.totals.recentStalls, ["audio_unknown,after_hold 16 s at 94 s"])
        XCTAssertEqual(session.totals.longestStallSeconds ?? 0, 16, accuracy: 0.001)
        XCTAssertEqual(session.totals.recentRouteChanges, ["old_device_unavailable:bluetooth>speaker at 30 s"])
        XCTAssertEqual(session.totals.pausedSeconds ?? 0, 60, accuracy: 0.001)
    }

    /// A/V sync readings arrive between the once-a-second position samples
    /// and move the clock on. A stall is still timed by the position samples
    /// alone, so here it is as long as the time since the playhead stopped.
    func testAStallIsTimedFromWhenThePlayheadStoppedWhateverElseTicks() {
        var session = playing()
        for second in 1...20 { session.position(Double(second), at: TimeInterval(second)) }
        for second in 21...32 { // stopped at 20 for 12 s
            session.avSync(ms: 5, at: TimeInterval(second) - 0.6)
            session.avSync(ms: 5, at: TimeInterval(second) - 0.2)
            session.position(20, at: TimeInterval(second))
        }
        XCTAssertEqual(session.totals.stalls, 1)
        XCTAssertEqual(session.totals.longestStallSeconds ?? 0, 12, accuracy: 0.001)
        XCTAssertEqual(session.totals.recentStalls, ["audio_unknown 12 s at 20 s"])
        // The total and the timeline grow by the time between position samples too.
        XCTAssertEqual(session.totals.stallSeconds, 12, accuracy: 0.001)
        XCTAssertEqual(session.minutes.values.reduce(0) { $0 + $1.stallSeconds }, 12, accuracy: 0.001)

        // A shorter one afterwards leaves the longest alone and is listed with its own length.
        for second in 33...40 { session.position(Double(second - 12), at: TimeInterval(second)) }
        for second in 41...45 { // stopped at 28 for 5 s
            session.avSync(ms: 5, at: TimeInterval(second) - 0.5)
            session.position(28, at: TimeInterval(second))
        }
        XCTAssertEqual(session.totals.stalls, 2)
        XCTAssertEqual(session.totals.longestStallSeconds ?? 0, 12, accuracy: 0.001)
        XCTAssertEqual(session.totals.recentStalls, ["audio_unknown 12 s at 20 s", "audio_unknown 5 s at 40 s"])
        XCTAssertEqual(session.totals.stallSeconds, 17, accuracy: 0.001)
    }

    /// One stall so far, with the same length in the total, the timeline,
    /// the longest stall and its entry in the list.
    private func assertOneStall(
        _ session: PlaybackSessionAccumulator, seconds: Double, entry: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(session.totals.stalls, 1, file: file, line: line)
        XCTAssertEqual(session.totals.stallSeconds, seconds, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(
            session.minutes.values.reduce(0) { $0 + $1.stallSeconds }, seconds, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(session.totals.longestStallSeconds ?? 0, seconds, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(session.totals.recentStalls, [entry], file: file, line: line)
    }

    /// Position samples can stop for a while, as when the app is suspended.
    /// Each gap between two of them counts 5 seconds at most, like played
    /// time, and the same in every place a stall's length shows.
    func testALongGapBeforeAStallIsNoticedCountsFiveSecondsEverywhere() {
        var session = playing()
        for second in 1...20 { session.position(Double(second), at: TimeInterval(second)) }
        session.position(20, at: 80) // the next sample, a minute later
        assertOneStall(session, seconds: 5, entry: "audio_unknown 5 s at 20 s")
        session.position(20, at: 81)
        assertOneStall(session, seconds: 6, entry: "audio_unknown 6 s at 20 s")
    }

    func testALongGapAfterAStallIsNoticedCountsFiveSecondsEverywhere() {
        var session = playing()
        for second in 1...20 { session.position(Double(second), at: TimeInterval(second)) }
        session.position(20, at: 21)
        session.position(20, at: 22) // noticed
        assertOneStall(session, seconds: 2, entry: "audio_unknown 2 s at 20 s")
        session.position(20, at: 82) // the next sample, a minute later
        assertOneStall(session, seconds: 7, entry: "audio_unknown 7 s at 20 s")
        session.position(20, at: 83)
        assertOneStall(session, seconds: 8, entry: "audio_unknown 8 s at 20 s")
    }

    /// Without a position the playhead is taken to be moving, so a stall
    /// ends there. The same position afterwards is a new stall, timed from
    /// the last reading without one.
    func testAMissingPositionEndsAStall() {
        var session = playing()
        for second in 1...20 { session.position(Double(second), at: TimeInterval(second)) }
        for second in 21...25 { session.position(20, at: TimeInterval(second)) } // stopped at 20 for 5 s
        session.position(nil, at: 26)
        session.position(Double.nan, at: 27)
        session.position(20, at: 28)
        assertOneStall(session, seconds: 5, entry: "audio_unknown 5 s at 20 s")
        for second in 29...31 { session.position(20, at: TimeInterval(second)) }
        XCTAssertEqual(session.totals.stalls, 2)
        XCTAssertEqual(session.totals.recentStalls, ["audio_unknown 5 s at 20 s", "audio_unknown 4 s at 27 s"])
        XCTAssertEqual(session.totals.longestStallSeconds ?? 0, 5, accuracy: 0.001)
        XCTAssertEqual(session.totals.stallSeconds, 9, accuracy: 0.001)
        XCTAssertEqual(session.minutes.values.reduce(0) { $0 + $1.stallSeconds }, 9, accuracy: 0.001)
        XCTAssertEqual(session.totals.playedSeconds, 31, accuracy: 0.001, "a missing position is still played time")
    }

    /// Resuming starts a warm-up, as a seek and the end of buffering do, and
    /// a stall from before it ends there, even when no position sample came
    /// through the pause and the warm-up to end it.
    func testAStallBeforeAPauseIsNotCarriedPastTheResume() {
        var session = playing()
        for second in 1...20 { session.position(Double(second), at: TimeInterval(second)) }
        for second in 21...25 { session.position(20, at: TimeInterval(second)) } // stopped at 20 for 5 s
        session.setPlaying(false, at: 25.5)
        session.setPlaying(true, at: 60)
        assertOneStall(session, seconds: 5, entry: "audio_unknown 5 s at 20 s")
        // The first sample since the pause, after the warm-up, finds the
        // playhead where it was: a new stall, timed from the resume.
        session.position(20, at: 66)
        XCTAssertEqual(session.totals.stalls, 2)
        XCTAssertEqual(session.totals.recentStalls, ["audio_unknown 5 s at 20 s", "audio_unknown 5 s at 60 s"])
        XCTAssertEqual(session.totals.longestStallSeconds ?? 0, 5, accuracy: 0.001)
        XCTAssertEqual(session.totals.stallSeconds, 10, accuracy: 0.001)
        XCTAssertEqual(session.minutes.values.reduce(0) { $0 + $1.stallSeconds }, 10, accuracy: 0.001)
    }

    /// What a stall followed is worked out when it is noticed, 2 seconds
    /// after the playhead stopped, so an event in that gap counts too, and
    /// the audio path is the one at that moment. A route change counts from
    /// the moment it arrives, before its list entry.
    func testAStallNamesWhatHappenedUpToTheMomentItWasNoticed() {
        var session = playing()
        session.setAudioPassthrough(false)
        for second in 1...20 { session.position(Double(second), at: TimeInterval(second)) }
        session.position(20, at: 21)
        session.audioRouteChanged(reason: "override", at: 21.5) // after the playhead stopped at 20
        session.setAudioPassthrough(true)
        for second in 22...26 { session.position(20, at: TimeInterval(second)) }
        XCTAssertEqual(session.totals.recentStalls, ["passthrough,after_route_change 6 s at 20 s"])
        XCTAssertEqual(session.totals.stallContexts, ["passthrough,after_route_change": 1])
        XCTAssertNil(session.totals.recentRouteChanges, "the output it changed to hasn't been read yet")

        // Later events and a changed audio path don't rename a stall in progress.
        session.setAudioPassthrough(false)
        session.audioInterruption(began: true, reason: "default", shouldResume: false, at: 26.5)
        session.position(20, at: 27)
        XCTAssertEqual(session.totals.recentStalls, ["passthrough,after_route_change 7 s at 20 s"])
        XCTAssertEqual(session.totals.stallContexts, ["passthrough,after_route_change": 1])
    }

    func testRecentStallsStayBoundedAndPlainStallsNameOnlyTheAudioPath() {
        var session = playing()
        var clock = 0
        for _ in 0..<14 {
            stall(&session, from: clock + 1, stopAt: clock + 10, until: clock + 13)
            clock += 13
        }
        XCTAssertEqual(session.totals.stalls, 14)
        XCTAssertEqual(session.totals.recentStalls?.count, PlaybackSessionAccumulator.maxRecentAudioEvents)
        XCTAssertEqual(session.totals.stallContexts, ["audio_unknown": 14])
        XCTAssertEqual(session.totals.recentStalls?.last, "audio_unknown 3 s at 179 s")
    }

    /// Three audio paths, each with or without a hold, an interruption and
    /// a route change before the stall, make 24 contexts. All of them fit.
    func testEveryStallContextIsKeptUnderItsOwnName() {
        var session = playing()
        var clock = 0
        var expected: [String: Int] = [:]
        let paths: [(Bool?, String)] = [(true, "passthrough"), (false, "pcm"), (nil, "audio_unknown")]
        for (passthrough, name) in paths {
            for events in 0..<8 {
                session.setAudioPassthrough(passthrough)
                // Long enough that the stall before this one's events are out of reach.
                for second in (clock + 1)...(clock + 30) { session.position(Double(second), at: TimeInterval(second)) }
                clock += 30
                let time = TimeInterval(clock)
                var key = name
                if events & 1 != 0 {
                    session.localHoldBegan(reason: "interruption", pausing: false, at: time)
                    session.localHoldEnded(by: "interruption_ended", at: time)
                    key += ",after_hold"
                }
                if events & 2 != 0 {
                    session.audioInterruption(began: true, reason: nil, shouldResume: false, at: time)
                    key += ",after_interruption"
                }
                if events & 4 != 0 {
                    session.audioRouteChanged(reason: "override", at: time)
                    key += ",after_route_change"
                }
                for second in (clock + 1)...(clock + 3) { session.position(Double(clock), at: TimeInterval(second)) }
                clock += 3
                expected[key] = 1
            }
        }
        XCTAssertEqual(expected.count, PlaybackSessionAccumulator.maxStallContexts)
        XCTAssertEqual(session.totals.stalls, 24)
        XCTAssertEqual(session.totals.stallContexts, expected)
        XCTAssertNil(session.totals.stallContexts?["other"])
    }

    /// The new events never move played time, warm-up or the timeline.
    func testAudioEventsLeaveTheExistingTotalsAndTimelineAlone() {
        func run(withEvents: Bool) -> PlaybackSessionAccumulator {
            var session = playing()
            session.counter(.dropped, value: 0, at: 0.5)
            for second in 1...40 {
                let time = TimeInterval(second)
                if withEvents, second == 10 {
                    session.audioInterruption(began: true, reason: "default", shouldResume: false, at: time)
                    session.audioRouteChanged(reason: "override", at: time - 3)
                    session.audioRouteChangeOutputs(reason: "override", from: "speaker", to: "airplay", at: time - 3)
                    session.localHoldBegan(reason: "interruption", pausing: false, at: time)
                    session.localHoldEnded(by: "interruption_ended", at: time + 0.5)
                    session.setAudioPassthrough(true)
                }
                session.position(second < 25 ? Double(second) : 25, at: time)
                session.counter(.dropped, value: second, at: time)
                session.avSync(ms: 140, at: time)
            }
            return session
        }
        /// The totals without the fields the audio events fill in.
        func earlier(_ totals: PlaybackSessionReport.Totals) -> PlaybackSessionReport.Totals {
            var totals = totals
            totals.interruptionsBegan = nil; totals.interruptionsEnded = nil
            totals.interruptionsEndedShouldResume = nil; totals.interruptionReasons = nil
            totals.recentInterruptions = nil; totals.routeChanges = nil; totals.recentRouteChanges = nil
            totals.localHolds = nil; totals.localHoldEnds = nil; totals.localHeldSeconds = nil
            totals.recentLocalHolds = nil; totals.stallContexts = nil; totals.recentStalls = nil
            return totals
        }
        let (plain, eventful) = (run(withEvents: false), run(withEvents: true))
        XCTAssertEqual(eventful.totals.interruptionsBegan, 1)
        XCTAssertEqual(eventful.totals.recentStalls, ["passthrough,after_hold,after_interruption 15 s at 25 s"])
        XCTAssertGreaterThan(plain.totals.stalls, 0)
        XCTAssertGreaterThan(plain.totals.droppedFrames ?? 0, 0)
        XCTAssertEqual(eventful.timeline, plain.timeline)
        XCTAssertEqual(earlier(eventful.totals), earlier(plain.totals))
    }

    func testTotalsSavedBeforeTheAudioEventFieldsStillLoad() throws {
        let saved = Data(#"{"audioFaults":{},"audioOutputChanges":2,"avSyncOver100msSeconds":0,"controlsShown":3,"displaySwitches":0,"endReason":"stopped","pausedSeconds":4,"playedSeconds":1.5,"rebufferSeconds":0,"rebuffers":0,"reloads":0,"seeks":1,"stallSeconds":6,"stalls":1,"waitSeconds":0,"longestWaitSeconds":0,"warmupSeconds":2.9}"#.utf8)
        let totals = try JSONDecoder().decode(PlaybackSessionReport.Totals.self, from: saved)
        XCTAssertEqual(totals.stalls, 1)
        XCTAssertEqual(totals.audioOutputChanges, 2)
        XCTAssertNil(totals.interruptionsBegan)
        XCTAssertNil(totals.interruptionReasons)
        XCTAssertNil(totals.recentRouteChanges)
        XCTAssertNil(totals.localHolds)
        XCTAssertNil(totals.localHeldSeconds)
        XCTAssertNil(totals.longestStallSeconds)
        XCTAssertNil(totals.recentStalls)
    }

    @MainActor
    func testAudioEventFieldsRoundTripAndTheRecordStaysSmall() throws {
        var session = playing()
        session.setAudioPassthrough(true)
        var clock = 0
        for index in 0..<40 {
            let time = TimeInterval(clock)
            session.audioInterruption(began: true, reason: "reason_\(index)", shouldResume: false, at: time)
            session.audioInterruption(began: false, reason: nil, shouldResume: true, at: time)
            routeChange(&session, "reason_\(index)", from: "headphones", to: "speaker", at: time)
            session.localHoldBegan(reason: "reason_\(index)", pausing: index.isMultiple(of: 2), at: time)
            session.localHoldEnded(by: "cause_\(index)", at: time + 1)
            stall(&session, from: clock + 1, stopAt: clock + 10, until: clock + 13)
            clock += 13
        }
        let report = PlaybackSessionReport(
            startedAt: Date(timeIntervalSince1970: 1_790_000_000), updatedAt: Date(timeIntervalSince1970: 1_790_000_000),
            app: AppHealthAppInfo(version: "0.14.3", build: "57", os: "iOS 27.0", device: "iPhone18,1"),
            setup: .init(), media: .init(), totals: .init(), timeline: [], notMeasured: [])
        let finished = PlaybackSessionRecorder.finish(report, session)
        let totals = finished.totals
        for list in [totals.recentInterruptions, totals.recentRouteChanges, totals.recentLocalHolds, totals.recentStalls] {
            XCTAssertEqual(list?.count, PlaybackSessionAccumulator.maxRecentAudioEvents)
        }
        for counts in [totals.interruptionReasons, totals.routeChanges, totals.localHolds, totals.localHoldEnds] {
            XCTAssertLessThanOrEqual(counts?.count ?? 0, PlaybackSessionAccumulator.maxFaultKinds + 1)
        }
        // Stall contexts have their own limit, which every one of them fits.
        XCTAssertLessThanOrEqual(totals.stallContexts?.count ?? 0, PlaybackSessionAccumulator.maxStallContexts)
        XCTAssertEqual(totals.localHolds?.values.reduce(0, +), 40)
        let data = try XCTUnwrap(PlaybackSessionRecorder.encode(finished))
        XCTAssertLessThan(data.count, PlaybackSessionRecorder.maxEncodedBytes)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(PlaybackSessionReport.self, from: data).totals, totals)
    }

    func testAMediaServicesResetAndItsRebuildAreFixedTokensAndStayBounded() {
        var session = playing()
        session.mediaServicesReset(at: 1325)
        session.localHoldBegan(reason: "media_services_reset", pausing: true, at: 1325)
        session.mediaServicesRebuild("started", at: 1325.2)
        session.mediaServicesRebuild("rebuilt", at: 1326.4)
        XCTAssertEqual(session.totals.mediaServicesResets, 1)
        XCTAssertEqual(session.totals.localHolds, ["media_services_reset": 1])
        XCTAssertEqual(session.totals.mediaServicesRebuilds, ["started": 1, "rebuilt": 1])
        XCTAssertEqual(session.totals.recentMediaServicesRebuilds, ["started at 1325 s", "rebuilt at 1326 s"])
        // Neither is a reload, a seek or a fault of its own.
        XCTAssertEqual(session.totals.reloads, 0)
        XCTAssertEqual(session.totals.seeks, 0)
        XCTAssertEqual(session.totals.audioFaults, [:])

        // A reset over a paused player is told apart, as an interruption is.
        session.localHoldEnded(by: "play", at: 1400)
        session.mediaServicesReset(at: 1500)
        session.localHoldBegan(reason: "media_services_reset", pausing: false, at: 1500)
        XCTAssertEqual(session.totals.localHolds,
                       ["media_services_reset": 1, "media_services_reset_while_paused": 1])
        XCTAssertEqual(session.totals.mediaServicesResets, 2)

        // Anything that isn't a short token is replaced, never kept.
        session.mediaServicesRebuild("https://server.example.com/stream", at: 1501)
        XCTAssertEqual(session.totals.recentMediaServicesRebuilds?.last, "other at 1501 s")
        for index in 0..<30 {
            session.mediaServicesRebuild("outcome\(index)", at: 1600 + Double(index))
        }
        XCTAssertEqual(session.totals.recentMediaServicesRebuilds?.count,
                       PlaybackSessionAccumulator.maxRecentAudioEvents)
        XCTAssertLessThanOrEqual(session.totals.mediaServicesRebuilds?.count ?? 0,
                                 PlaybackSessionAccumulator.maxFaultKinds + 1)
        XCTAssertEqual(session.totals.mediaServicesRebuilds?.values.reduce(0, +), 33)
    }

    /// A record that saw no reset reads exactly as it did before these
    /// fields existed: they are left out, not written as zero or empty.
    @MainActor
    func testARecordWithoutAResetLeavesTheResetFieldsOut() throws {
        var session = playing()
        session.localHoldBegan(reason: "interruption", pausing: true, at: 10)
        session.localHoldEnded(by: "play", at: 20)
        XCTAssertNil(session.totals.mediaServicesResets)
        XCTAssertNil(session.totals.mediaServicesRebuilds)
        XCTAssertNil(session.totals.recentMediaServicesRebuilds)
        let report = PlaybackSessionReport(
            startedAt: Date(timeIntervalSince1970: 1_790_000_000), updatedAt: Date(timeIntervalSince1970: 1_790_000_000),
            app: AppHealthAppInfo(version: "0.14.3", build: "57", os: "iOS 27.0", device: "iPhone18,1"),
            setup: .init(), media: .init(), totals: .init(), timeline: [], notMeasured: [])
        let finished = PlaybackSessionRecorder.finish(report, session)
        let json = String(decoding: try XCTUnwrap(PlaybackSessionRecorder.encode(finished)), as: UTF8.self)
        XCTAssertFalse(json.contains("ediaServices"))
        XCTAssertFalse(json.contains("media_services"))

        // With one, the three fields are written and read back.
        session.mediaServicesReset(at: 30)
        session.mediaServicesRebuild("not_needed", at: 30)
        let withReset = PlaybackSessionRecorder.finish(report, session)
        let data = try XCTUnwrap(PlaybackSessionRecorder.encode(withReset))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let totals = try decoder.decode(PlaybackSessionReport.self, from: data).totals
        XCTAssertEqual(totals.mediaServicesResets, 1)
        XCTAssertEqual(totals.mediaServicesRebuilds, ["not_needed": 1])
        XCTAssertEqual(totals.recentMediaServicesRebuilds, ["not_needed at 30 s"])
    }

    @MainActor
    func testReportNeverContainsAddressesAndListsWhatWasNotMeasured() throws {
        var session = playing()
        session.counter(.dropped, value: 0, at: 6)
        var report = PlaybackSessionReport(
            startedAt: Date(timeIntervalSince1970: 1_790_000_000), updatedAt: Date(timeIntervalSince1970: 1_790_000_000),
            app: AppHealthAppInfo(version: "0.14.3", build: "57", os: "tvOS 27.0", device: "AppleTV14,1"),
            setup: .init(), media: .init(), totals: .init(), timeline: [], notMeasured: [])
        report.setup.audioOutput = "airplay"
        report.media.videoCodec = VividMPVPlayer.formatToken("https://server.example.com/stream")
        let finished = PlaybackSessionRecorder.finish(report, session)
        let json = String(decoding: try XCTUnwrap(PlaybackSessionRecorder.encode(finished)), as: UTF8.self)
        XCTAssertFalse(json.contains("example.com"))
        XCTAssertFalse(json.contains("http"))
        XCTAssertTrue(finished.notMeasured.contains("video_codec"))
        XCTAssertTrue(finished.notMeasured.contains("delayed_frames"))
        XCTAssertTrue(finished.notMeasured.contains("airplay_receiver_formats"))
        XCTAssertFalse(finished.notMeasured.contains("dropped_frames"))
    }
}
