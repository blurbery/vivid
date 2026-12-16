import XCTest
@testable import Vivid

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
