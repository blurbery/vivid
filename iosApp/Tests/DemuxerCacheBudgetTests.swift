// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import Libmpv
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The packet cache's split between read-ahead and back buffer for each
/// device size, the check against the memory the process has left, and,
/// through Lucid itself, that a skip back inside the back buffer is served
/// from memory and that a memory warning's options shrink it at once.
final class DemuxerCacheBudgetTests: XCTestCase {
    private let mib = VividDemuxerCacheBudget.mebibyte

    /// Bytes per second of a stream at this many megabits per second.
    private func bytesPerSecond(megabits: Double) -> Double { megabits * 1_000_000 / 8 }

    // MARK: - Targets

    func testEachDeviceSizeHasItsSplit() {
        let expected: [(VividDemuxerCacheBudget.Platform, UInt64, Int, Int)] = [
            (.tvOS, 2_000_000_000, 192, 80),   // Apple TV HD
            (.tvOS, 3_000_000_000, 192, 128),  // Apple TV 4K, first and second generations
            (.tvOS, 4_000_000_000, 256, 160),  // Apple TV 4K, third generation
            (.iOS, 2_900_000_000, 192, 80),
            (.iOS, 3_900_000_000, 256, 128),
            (.iOS, 5_900_000_000, 256, 192),
            (.iOS, 7_900_000_000, 256, 256),
            (.iOS, 16_000_000_000, 256, 256),
        ]
        for (platform, memory, forward, back) in expected {
            let budget = VividDemuxerCacheBudget.target(platform: platform, physicalMemory: memory)
            XCTAssertEqual(budget.forwardBytes, forward * mib, "\(platform) \(memory)")
            XCTAssertEqual(budget.backBytes, back * mib, "\(platform) \(memory)")
        }
    }

    func testTheSmallestDevicesKeepTheCeilingTheyHadBefore() {
        // 256 MiB ahead and 16 MiB behind until this budget.
        let before = 272 * mib
        XCTAssertEqual(VividDemuxerCacheBudget.target(platform: .tvOS, physicalMemory: 2_000_000_000).totalBytes, before)
        XCTAssertEqual(VividDemuxerCacheBudget.target(platform: .iOS, physicalMemory: 2_900_000_000).totalBytes, before)
    }

    func testA4KDeviceKeepsATenSecondSkipBackOfAnEightyMegabitRemux() {
        let needed = 10 * bytesPerSecond(megabits: 80)
        for (platform, memory) in [(VividDemuxerCacheBudget.Platform.tvOS, UInt64(3_000_000_000)),
                                   (.tvOS, 4_000_000_000), (.iOS, 3_900_000_000), (.iOS, 5_900_000_000),
                                   (.iOS, 7_900_000_000)] {
            let budget = VividDemuxerCacheBudget.target(platform: platform, physicalMemory: memory)
            XCTAssertGreaterThanOrEqual(Double(budget.backBytes), needed, "\(platform) \(memory)")
        }
        // Apple TV HD decodes up to 1080p: ten seconds of a 40 Mbps Blu-ray remux.
        let hd = VividDemuxerCacheBudget.target(platform: .tvOS, physicalMemory: 2_000_000_000)
        XCTAssertGreaterThanOrEqual(Double(hd.backBytes), 10 * bytesPerSecond(megabits: 40))
    }

    func testMoreMemoryNeverMeansASmallerCache() {
        for platform in [VividDemuxerCacheBudget.Platform.iOS, .tvOS] {
            var previous = VividDemuxerCacheBudget.target(platform: platform, physicalMemory: 0)
            for gigabytes in stride(from: 0.5, through: 24, by: 0.25) {
                let budget = VividDemuxerCacheBudget.target(platform: platform,
                                                           physicalMemory: UInt64(gigabytes * 1_000_000_000))
                XCTAssertGreaterThanOrEqual(budget.forwardBytes, previous.forwardBytes, "\(platform) \(gigabytes)")
                XCTAssertGreaterThanOrEqual(budget.backBytes, previous.backBytes, "\(platform) \(gigabytes)")
                XCTAssertGreaterThanOrEqual(budget.forwardBytes, VividDemuxerCacheBudget.floor.forwardBytes)
                previous = budget
            }
        }
    }

    // MARK: - The memory the process has left

    func testUnknownOrAmpleMemoryKeepsTheTarget() {
        let target = VividDemuxerCacheBudget.target(platform: .iOS, physicalMemory: 7_900_000_000)
        XCTAssertEqual(VividDemuxerCacheBudget.make(platform: .iOS, physicalMemory: 7_900_000_000,
                                                    availableMemory: nil), target)
        XCTAssertEqual(VividDemuxerCacheBudget.make(platform: .iOS, physicalMemory: 7_900_000_000,
                                                    availableMemory: UInt64(target.totalBytes) * 3), target)
    }

    func testShortMemoryShrinksBothSidesInProportion() {
        // A 4 GB Apple TV with 600 MiB left may use 200 MiB of its 416 MiB.
        let budget = VividDemuxerCacheBudget.make(platform: .tvOS, physicalMemory: 4_000_000_000,
                                                  availableMemory: UInt64(600 * mib))
        XCTAssertLessThanOrEqual(budget.totalBytes, 200 * mib)
        XCTAssertGreaterThan(budget.totalBytes, 195 * mib)
        XCTAssertEqual(budget.forwardBytes % mib, 0)
        XCTAssertEqual(budget.backBytes % mib, 0)
        XCTAssertEqual(Double(budget.backBytes) / Double(budget.totalBytes), 160.0 / 416, accuracy: 0.01)
    }

    func testVeryShortMemoryStopsAtTheFloor() {
        let budget = VividDemuxerCacheBudget.make(platform: .iOS, physicalMemory: 3_900_000_000,
                                                  availableMemory: UInt64(60 * mib))
        XCTAssertEqual(budget, VividDemuxerCacheBudget.floor)
        XCTAssertEqual(VividDemuxerCacheBudget.floor.backBytes, 16 * mib)
    }

    func testASideRaisedToTheFloorComesOutOfTheOtherSide() {
        // An 8 GB iPhone with 300 MiB left may use 100 MiB. Shrinking 256/256
        // in proportion gives 50/50, below the 64 MiB read-ahead floor, so the
        // back buffer gives up the difference.
        let budget = VividDemuxerCacheBudget.make(platform: .iOS, physicalMemory: 7_900_000_000,
                                                  availableMemory: UInt64(300 * mib))
        XCTAssertEqual(budget, VividDemuxerCacheBudget(forwardBytes: 64 * mib, backBytes: 36 * mib))
        // Every split stays within a third of what's left whenever the floor fits in it.
        for platform in [VividDemuxerCacheBudget.Platform.iOS, .tvOS] {
            for memory: UInt64 in [2_000_000_000, 3_000_000_000, 3_900_000_000, 5_900_000_000, 7_900_000_000] {
                for availableMiB in stride(from: 240, through: 1_600, by: 7) {
                    let budget = VividDemuxerCacheBudget.make(platform: platform, physicalMemory: memory,
                                                              availableMemory: UInt64(availableMiB * mib))
                    XCTAssertLessThanOrEqual(budget.totalBytes, availableMiB * mib / 3, "\(platform) \(memory) \(availableMiB)")
                    XCTAssertGreaterThanOrEqual(budget.forwardBytes, VividDemuxerCacheBudget.floor.forwardBytes)
                    XCTAssertGreaterThanOrEqual(budget.backBytes, VividDemuxerCacheBudget.floor.backBytes)
                }
            }
        }
    }

    func testNoMemoryLeftOnADeviceMeansTheFloor() {
        // os_proc_available_memory reports 0 once a process is over its limit.
        for platform in [VividDemuxerCacheBudget.Platform.iOS, .tvOS] {
            XCTAssertEqual(VividDemuxerCacheBudget.make(platform: platform, physicalMemory: 7_900_000_000,
                                                        availableMemory: 0), VividDemuxerCacheBudget.floor)
        }
    }

    // MARK: - Reloads of the same title

    func testAReloadOfTheSameTitleReusesItsSplit() throws {
        let film = try XCTUnwrap(URL(string: "https://media.example/Videos/1/stream.mkv?MediaSourceId=a"))
        var measurements = 0
        // A 3 GB iPhone with 600 MiB left: 200 MiB of its 272 MiB target.
        let first = VividDemuxerCacheBudget.forLoad(source: film, previous: nil, platform: .iOS,
                                                    physicalMemory: 2_900_000_000) {
            measurements += 1
            return UInt64(600 * self.mib)
        }
        XCTAssertFalse(first.reused)
        XCTAssertEqual(measurements, 1)
        XCTAssertLessThanOrEqual(first.memo.budget.totalBytes, 200 * mib)
        // A reconnect reloads the film while the old load's cache still
        // counts against the process: it keeps the split instead of measuring.
        let reload = VividDemuxerCacheBudget.forLoad(source: film, previous: first.memo, platform: .iOS,
                                                     physicalMemory: 2_900_000_000) {
            measurements += 1
            return UInt64(300 * self.mib)
        }
        XCTAssertTrue(reload.reused)
        XCTAssertEqual(measurements, 1)
        XCTAssertEqual(reload.memo, first.memo)
    }

    func testANewTitleVersionOrMemoryClassMeasuresAgain() throws {
        let film = try XCTUnwrap(URL(string: "https://media.example/Videos/1/stream.mkv?MediaSourceId=a"))
        let otherVersion = try XCTUnwrap(URL(string: "https://media.example/Videos/1/stream.mkv?MediaSourceId=b"))
        let nextEpisode = try XCTUnwrap(URL(string: "https://media.example/Videos/2/stream.mkv?MediaSourceId=c"))
        let first = VividDemuxerCacheBudget.forLoad(source: film, previous: nil, platform: .iOS,
                                                    physicalMemory: 7_900_000_000) { nil }
        for (url, memory) in [(otherVersion, UInt64(7_900_000_000)), (nextEpisode, 7_900_000_000),
                              (film, 3_900_000_000)] {
            var measured = false
            let next = VividDemuxerCacheBudget.forLoad(source: url, previous: first.memo, platform: .iOS,
                                                       physicalMemory: memory) {
                measured = true
                return UInt64(450 * self.mib)
            }
            XCTAssertFalse(next.reused, "\(url) \(memory)")
            XCTAssertTrue(measured)
            XCTAssertEqual(next.memo.source, url)
            XCTAssertLessThanOrEqual(next.memo.budget.totalBytes, 150 * mib)
        }
    }

    // MARK: - The options Lucid gets

    func testAMemoryWarningKeepsOnlyTheFloorBehindThePlayhead() {
        let options = Dictionary(uniqueKeysWithValues: VividDemuxerCacheBudget.memoryWarningOptions.map { ($0.name, $0.value) })
        XCTAssertEqual(options, ["demuxer-donate-buffer": "no", "demuxer-max-back-bytes": "16777216"])
    }

    func testTheBudgetForThisDeviceIsItsTarget() {
        // The Simulator reports no memory limit, so the device's target applies.
        let available = VividDemuxerCacheBudget.availableMemory()
        #if targetEnvironment(simulator)
        XCTAssertNil(available)
        #endif
        let url = URL(fileURLWithPath: "/tmp/film.mkv")
        let choice = VividDemuxerCacheBudget.forLoad(source: url, previous: nil, platform: .current,
                                                     physicalMemory: ProcessInfo.processInfo.physicalMemory,
                                                     availableMemory: VividDemuxerCacheBudget.availableMemory)
        XCTAssertEqual(choice.memo.budget, VividDemuxerCacheBudget.make(
            platform: .current, physicalMemory: ProcessInfo.processInfo.physicalMemory, availableMemory: available))
        #if targetEnvironment(simulator)
        XCTAssertEqual(choice.memo.budget, VividDemuxerCacheBudget.target(
            platform: .current, physicalMemory: ProcessInfo.processInfo.physicalMemory))
        #endif
    }

    // MARK: - Through Lucid

    func testLucidAcceptsEverySplit() throws {
        var budgets = [VividDemuxerCacheBudget.floor]
        for platform in [VividDemuxerCacheBudget.Platform.iOS, .tvOS] {
            for memory: UInt64 in [2_000_000_000, 3_000_000_000, 4_000_000_000, 6_000_000_000, 8_000_000_000] {
                budgets.append(VividDemuxerCacheBudget.target(platform: platform, physicalMemory: memory))
            }
        }
        for budget in budgets {
            let handle = try XCTUnwrap(mpv_create())
            defer { mpv_terminate_destroy(handle) }
            for (name, value) in [("cache", "yes"), ("demuxer-max-bytes", String(budget.forwardBytes)),
                                  ("demuxer-max-back-bytes", String(budget.backBytes))] {
                XCTAssertGreaterThanOrEqual(mpv_set_option_string(handle, name, value), 0, "\(name)=\(value)")
            }
            XCTAssertGreaterThanOrEqual(mpv_initialize(handle), 0)
            // A memory warning's options are written at run time.
            for option in VividDemuxerCacheBudget.memoryWarningOptions {
                XCTAssertGreaterThanOrEqual(mpv_set_property_string(handle, option.name, option.value), 0, option.name)
            }
        }
    }

    /// The same skip back, ten seconds from a pause at 16 s, with a back
    /// buffer that holds it and one that doesn't. The read-ahead is held at
    /// 2 MiB so it's always full, as a high-bitrate stream's is.
    func testASkipBackInsideTheBackBufferIsServedFromMemory() throws {
        let held = try Self.playThenSkipBack(backBytes: 32 * mib)
        XCTAssertEqual(held.seek, .memory, "\(held)")
        // 16 s of a 12.3 Mbps stream is about 23 MiB.
        XCTAssertGreaterThan(held.backBytesBefore, 20 * mib)
        let short = try Self.playThenSkipBack(backBytes: 2 * mib)
        XCTAssertEqual(short.seek, .file, "\(short)")
        // 2 MiB, plus up to 2 MiB of read-ahead not yet refilled after the pause.
        XCTAssertLessThanOrEqual(short.backBytesBefore, 4 * mib + mib / 2)
    }

    func testAMemoryWarningShrinksTheBackBufferWhenTheDemuxerNextRuns() throws {
        let result = try Self.playThenSkipBack(backBytes: 32 * mib, seconds: 14, shedBeforeSeek: true)
        XCTAssertGreaterThan(result.backBytesBefore, 20 * mib)
        let shed = try XCTUnwrap(result.backBytesAfterShed)
        XCTAssertLessThanOrEqual(shed, VividDemuxerCacheBudget.floor.backBytes + mib)
        // 16 MiB is about 11 s of this stream, so 14 s back now reads the file again.
        XCTAssertEqual(result.seek, .file, "\(result)")
    }

    // MARK: - Helpers

    private struct SkipBack: CustomStringConvertible {
        enum Seek { case memory, file }
        var backBytesBefore = 0
        var backBytesAfterShed: Int?
        /// Where the demuxer said it would seek, or nil if it said neither.
        var seek: Seek?
        var cacheLines: [String] = []
        var description: String {
            "seek=\(String(describing: seek)) back=\(backBytesBefore) shed=\(String(describing: backBytesAfterShed)) "
                + "lines=\(cacheLines)"
        }
    }

    /// Plays 20 s of 8-channel 48 kHz float silence (12.3 Mbps) to 16 s as
    /// fast as Lucid can, then seeks back and reads which kind of seek
    /// Lucid's demuxer chose.
    private static func playThenSkipBack(backBytes: Int, seconds: Int = 10,
                                         shedBeforeSeek: Bool = false) throws -> SkipBack {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DemuxerCacheBudgetTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appendingPathComponent("silence.wav")
        try silentWAV(seconds: 20, channels: 8, rate: 48_000).write(to: input)

        let handle = try XCTUnwrap(mpv_create())
        defer { mpv_terminate_destroy(handle) }
        let options = [
            "config": "no", "terminal": "no", "vid": "no", "vo": "null", "ao": "null",
            "ao-null-untimed": "yes", "keep-open": "yes", "end": "16", "pause": "no",
            "cache": "yes", "demuxer-max-bytes": String(2 * VividDemuxerCacheBudget.mebibyte),
            "demuxer-max-back-bytes": String(backBytes),
        ]
        for (name, value) in options {
            XCTAssertGreaterThanOrEqual(mpv_set_option_string(handle, name, value), 0, "option \(name)")
        }
        XCTAssertGreaterThanOrEqual(mpv_request_log_messages(handle, "v"), 0)
        XCTAssertGreaterThanOrEqual(mpv_initialize(handle), 0)
        XCTAssertGreaterThanOrEqual(mpv_command_string(handle, "loadfile \"\(input.path)\""), 0)

        var result = SkipBack()
        // Wait for keep-open to pause playback at `end`.
        try waitFor(handle, seconds: 20, lines: &result.cacheLines) {
            flag(handle, "pause") && (double(handle, "time-pos") ?? 0) >= 15.5
        }
        result.backBytesBefore = backBufferBytes(handle)
        if shedBeforeSeek {
            for option in VividDemuxerCacheBudget.memoryWarningOptions {
                XCTAssertGreaterThanOrEqual(mpv_set_property_string(handle, option.name, option.value), 0, option.name)
            }
            // mpv applies demuxer options only when its demuxer thread next
            // runs: during playback the next packet read, and while paused
            // the next seek. Seeking to where playback is wakes it.
            XCTAssertGreaterThanOrEqual(mpv_command_string(handle, "seek 16 absolute+exact"), 0)
            // Its log lines arrive after the fact, so they're drained here
            // rather than read as the skip back's.
            var nudged = false
            try waitFor(handle, seconds: 5, lines: &result.cacheLines) {
                nudged && backBufferBytes(handle) <= VividDemuxerCacheBudget.floor.backBytes + VividDemuxerCacheBudget.mebibyte
            } onLine: { text in
                if text.contains("in-cache seek") { nudged = true }
            }
            try? waitFor(handle, seconds: 0.5, lines: &result.cacheLines) { false }
            result.backBytesAfterShed = backBufferBytes(handle)
        }
        // Opening the file logs a seek of its own, and on a busy machine it
        // can still be unread here. Only lines after this are the skip back's.
        try readLog(handle, seconds: 5)
        XCTAssertGreaterThanOrEqual(mpv_command_string(handle, "seek -\(seconds) relative"), 0)
        var seekLines: [String] = []
        var seek: SkipBack.Seek?
        try? waitFor(handle, seconds: 5, lines: &seekLines) {
            seek != nil
        } onLine: { text in
            if text.contains("using this range for in-cache seek") { seek = .memory }
            // Outside the cache the demuxer seeks the file itself.
            if text.contains("execute seek") { seek = .file }
        }
        result.seek = seek
        result.cacheLines = seekLines
        return result
    }

    private struct Timeout: Error {}

    /// Handles events until `done` is true, collecting the log lines about seeking.
    private static func waitFor(_ handle: OpaquePointer, seconds: Double, lines: inout [String],
                                until done: () -> Bool, onLine: (String) -> Void = { _ in }) throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            guard Date() < deadline else { throw Timeout() }
            guard let event = mpv_wait_event(handle, 0.05)?.pointee, event.event_id == MPV_EVENT_LOG_MESSAGE,
                  let message = event.data?.load(as: mpv_event_log_message.self) else { continue }
            let text = message.text.map { String(cString: $0) } ?? ""
            guard text.contains("seek") else { continue }
            lines.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
            onLine(text)
        }
    }

    /// Reads every log line written so far. mpv delivers its log in order, so
    /// once a line printed now arrives, everything before it has been read.
    private static func readLog(_ handle: OpaquePointer, seconds: Double) throws {
        let marker = "DemuxerCacheBudgetTests-\(UUID().uuidString)"
        XCTAssertGreaterThanOrEqual(mpv_command_string(handle, "print-text \(marker)"), 0)
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            guard let event = mpv_wait_event(handle, 0.05)?.pointee, event.event_id == MPV_EVENT_LOG_MESSAGE,
                  let message = event.data?.load(as: mpv_event_log_message.self) else { continue }
            if let text = message.text.map({ String(cString: $0) }), text.contains(marker) { return }
        }
        throw Timeout()
    }

    /// Everything mpv holds that isn't ahead of the playhead.
    private static func backBufferBytes(_ handle: OpaquePointer) -> Int {
        var node = mpv_node()
        guard mpv_get_property(handle, "demuxer-cache-state", MPV_FORMAT_NODE, &node) >= 0 else { return -1 }
        defer { mpv_free_node_contents(&node) }
        let state = VividPlayerMPVConversion.value(of: node) as? [String: Any] ?? [:]
        guard let total = (state["total-bytes"] as? NSNumber)?.intValue,
              let forward = (state["fw-bytes"] as? NSNumber)?.intValue else { return -1 }
        return total - forward
    }

    private static func flag(_ handle: OpaquePointer, _ name: String) -> Bool {
        var value: Int32 = 0
        return mpv_get_property(handle, name, MPV_FORMAT_FLAG, &value) >= 0 && value != 0
    }

    private static func double(_ handle: OpaquePointer, _ name: String) -> Double? {
        var value = 0.0
        return mpv_get_property(handle, name, MPV_FORMAT_DOUBLE, &value) >= 0 ? value : nil
    }

    /// A 32-bit float WAV of silence, which demuxes to full-size packets.
    private static func silentWAV(seconds: Int, channels: Int, rate: Int) -> Data {
        let dataSize = seconds * rate * channels * 4
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + dataSize))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(3)) // IEEE float
        append(UInt16(channels))
        append(UInt32(rate))
        append(UInt32(rate * channels * 4))
        append(UInt16(channels * 4))
        append(UInt16(32))
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(dataSize))
        data.append(Data(count: dataSize))
        return data
    }
}
