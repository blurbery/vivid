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

/// Volume Boost, Enhanced Dialogue and Night Mode through Lucid itself: the
/// shipped mpv and FFmpeg decode a generated tone file with the adapter's
/// exact options, built for the filters the linked engine has, and write it
/// to mpv's PCM file output, whose channel levels are measured.
/// The tones are -21.07 dBFS RMS (a 1/8 amplitude sine) unless a test says so.
///
/// The limiter and compressor tests measure them when the linked engine has
/// them, as Lucid Engine 0.3.0, which the app pins, does. Their branches for
/// an engine without them (0.2.0 and earlier, which have neither) check that
/// Volume Boost builds no graph, that Night Mode sets nothing and that Lucid
/// plays without a filter error; they stay for a deliberate pin back, which
/// the probe test fails.
final class LucidAudioEnhancementTests: XCTestCase {
    private static let toneLevel = -21.07
    private static let tolerance = 0.3
    private static let linked = LucidAudioCapabilities.linked

    // MARK: - What the linked engine has

    func testTheProbeReadsTheLinkedFilterTable() {
        // Enhanced Dialogue's filter is in every Lucid Engine; `delogo` is
        // GPL-only and never is.
        XCTAssertTrue(LucidAudioCapabilities.hasFilter("firequalizer"))
        XCTAssertTrue(LucidAudioCapabilities.hasFilter("aresample"))
        XCTAssertFalse(LucidAudioCapabilities.hasFilter("delogo"))
        XCTAssertFalse(LucidAudioCapabilities.hasFilter(""))
        XCTAssertFalse(LucidAudioCapabilities.hasFilter("no_such_filter"))
        XCTAssertEqual(Self.linked.limiter, LucidAudioCapabilities.hasFilter("alimiter"))
        XCTAssertEqual(Self.linked.compressor, LucidAudioCapabilities.hasFilter("acompressor"))
        // The engine pipeline enables the two together.
        XCTAssertEqual(Self.linked.limiter, Self.linked.compressor)
        // Lucid Engine 0.3.0, which both apps pin, is the first with them.
        XCTAssertTrue(Self.linked.limiter, "the pinned Lucid Engine should have alimiter")
        XCTAssertTrue(Self.linked.compressor, "the pinned Lucid Engine should have acompressor")
    }

    // MARK: - Volume Boost and Enhanced Dialogue

    func testUnchangedWhenBothAreOff() throws {
        let result = try Self.render(channels: 2, mask: 0x3, frequency: 1_000, enhancement: .off)
        XCTAssertFalse(result.usedFilter)
        Self.assertLevels(result.levels, [Self.toneLevel, Self.toneLevel])
    }

    func testVolumeBoostDoublesTheLevelAtTwoHundredPercent() throws {
        let result = try Self.render(channels: 2, mask: 0x3, frequency: 1_000,
                                     enhancement: VividAudioEnhancement(boostPercent: 200))
        Self.assertLevels(result.levels, [Self.toneLevel + 6.02, Self.toneLevel + 6.02])
    }

    func testEnhancedDialogueKeepsTheCentreAndLowersTheRestOfFivePointOne() throws {
        // 5.1(side): FL FR FC LFE SL SR, with Volume Boost at 150% on top.
        let result = try Self.render(channels: 6, mask: 0x60F, frequency: 1_000,
                                     enhancement: VividAudioEnhancement(boostPercent: 150, enhancedDialogue: true))
        XCTAssertTrue(result.usedFilter)
        let others = Self.toneLevel + 3.52 - 6
        Self.assertLevels(result.levels, [others, others, Self.toneLevel + 3.52, others, others, others])
    }

    func testEnhancedDialogueFavoursTheSpeechBandWithoutACentre() throws {
        let dialogue = VividAudioEnhancement(enhancedDialogue: true)
        for (frequency, gain) in [(3_000.0, 0.0), (1_000, -2), (60, -8)] {
            let result = try Self.render(channels: 2, mask: 0x3, frequency: frequency, enhancement: dialogue)
            XCTAssertTrue(result.usedFilter)
            Self.assertLevels(result.levels, [Self.toneLevel + gain, Self.toneLevel + gain], "\(frequency) Hz")
        }
    }

    // MARK: - The limiter and Night Mode

    func testEveryEnhancementPlaysWithoutAFilterErrorOnEveryLayout() throws {
        // Mono, stereo, 5.1(side) and 7.1. `render` fails on any error line
        // or disabled filter, whichever stages the linked engine has.
        let everything = VividAudioEnhancement(boostPercent: 200, enhancedDialogue: true, nightMode: true)
        for (channels, mask) in [(1, UInt32(0x4)), (2, 0x3), (6, 0x60F), (8, 0x63F)] {
            let result = try Self.render(channels: channels, mask: mask, frequency: 1_000, enhancement: everything)
            XCTAssertEqual(result.levels.count, channels, "the graph keeps the channel count")
            XCTAssertTrue(result.usedFilter)
        }
    }

    func testBoostedFullScalePeaksStayUnderTheLimiterCeiling() throws {
        // A full-scale sine at 200% would reach twice full scale.
        let result = try Self.render(channels: 2, mask: 0x3, frequency: 1_000, amplitude: 1,
                                     enhancement: VividAudioEnhancement(boostPercent: 200))
        let boosted = VividMPVAudio.filterChain(VividAudioEnhancement(boostPercent: 200), capabilities: Self.linked)
        guard Self.linked.limiter else {
            // Lucid Engine 0.2.0 and earlier: mpv's gain alone, with no graph.
            XCTAssertEqual(boosted, "")
            XCTAssertFalse(result.usedFilter)
            XCTAssertGreaterThanOrEqual(result.peak, 0.999, "no limiter, so the boosted peak reaches full scale")
            return
        }
        XCTAssertTrue(result.usedFilter)
        XCTAssertLessThanOrEqual(result.peak, VividMPVAudio.limiterCeiling + 0.001)
        XCTAssertGreaterThan(result.peak, VividMPVAudio.limiterCeiling - 0.05, "limited, not turned down further")
        // Below the ceiling the boost is exact: the quiet tone doubles.
        let quiet = try Self.render(channels: 2, mask: 0x3, frequency: 1_000,
                                    enhancement: VividAudioEnhancement(boostPercent: 200))
        Self.assertLevels(quiet.levels, [Self.toneLevel + 6.02, Self.toneLevel + 6.02])
    }

    func testNightModeTurnsLoudSoundDownAndQuietSoundUp() throws {
        let night = VividAudioEnhancement(nightMode: true).supported(by: Self.linked)
        guard Self.linked.compressor else {
            // Lucid Engine 0.2.0 and earlier: nothing to apply, so the
            // options are the defaults and passthrough is kept.
            XCTAssertEqual(night, .off)
            XCTAssertTrue(VividMPVAudio.enhancementOptions(night, capabilities: Self.linked).isEmpty)
            XCTAssertEqual(VividMPVAudio.spdifCodecs(rate: 1, enhancement: night), "ac3,eac3")
            return
        }
        let makeUp = Self.linked.limiter ? 6.02 : 0
        // A 1/100 amplitude sine is -43.01 dBFS RMS, far below the threshold.
        let quiet = try Self.render(channels: 6, mask: 0x60F, frequency: 1_000, amplitude: 0.01, enhancement: night)
        Self.assertLevels(quiet.levels, [Double](repeating: -43.01 + makeUp, count: 6))
        // A full-scale sine is -3.01 dBFS RMS, 17 dB above it: it rises a
        // quarter as fast, so it comes out about 12 to 15 dB lower than it
        // would at a constant gain.
        let loud = try Self.render(channels: 6, mask: 0x60F, frequency: 1_000, amplitude: 1, enhancement: night)
        for level in loud.levels {
            XCTAssertEqual(level, -3.01 + makeUp - 14.6, accuracy: 1.5)
        }
        XCTAssertLessThanOrEqual(loud.peak, 1)
    }

    // MARK: - Changing them during playback

    func testEnhancementsAndDelaySetDuringPlaybackApplyWithoutAFilterError() throws {
        // Loads paused with nothing on, then sets the properties the adapter
        // sets on a live change and plays: the levels are the new ones.
        let live = VividAudioEnhancement(boostPercent: 150, enhancedDialogue: true)
        let result = try Self.render(channels: 6, mask: 0x60F, frequency: 1_000, enhancement: .off, liveChange: live)
        XCTAssertTrue(result.usedFilter)
        let others = Self.toneLevel + 3.52 - 6
        Self.assertLevels(result.levels, [others, others, Self.toneLevel + 3.52, others, others, others],
                          "after the live change", diagnostics: result.diagnostics)
        // And back off again before playing: the tone is untouched.
        let cleared = try Self.render(channels: 2, mask: 0x3, frequency: 1_000,
                                      enhancement: VividAudioEnhancement(boostPercent: 200, enhancedDialogue: true),
                                      liveChange: .off)
        Self.assertLevels(cleared.levels, [Self.toneLevel, Self.toneLevel], "after clearing", diagnostics: cleared.diagnostics)
    }

    func testNightModeSetDuringPlaybackAppliesWithoutAFilterError() throws {
        try XCTSkipUnless(Self.linked.compressor && Self.linked.limiter, "The linked engine lacks the compressor or the limiter")
        // Night Mode on during playback: the quiet tone comes up by the
        // compressor's make-up gain, through the limiter stage after it.
        let night = VividAudioEnhancement(nightMode: true)
        let quiet = try Self.render(channels: 2, mask: 0x3, frequency: 1_000, amplitude: 0.01,
                                    enhancement: .off, liveChange: night)
        XCTAssertTrue(quiet.usedFilter)
        Self.assertLevels(quiet.levels, [-43.01 + 6.02, -43.01 + 6.02], "after the live change", diagnostics: quiet.diagnostics)
        // And off again before playing: the tone is untouched.
        let cleared = try Self.render(channels: 2, mask: 0x3, frequency: 1_000, amplitude: 0.01,
                                      enhancement: night, liveChange: .off)
        Self.assertLevels(cleared.levels, [-43.01, -43.01], "after clearing", diagnostics: cleared.diagnostics)
    }

    // MARK: - Harness

    private struct Rendered {
        var levels: [Double]
        /// The largest sample magnitude on any channel; 1 is full scale.
        var peak: Double
        var usedFilter: Bool
        /// What the render did and when, and the output's level over time.
        /// Only read when the levels come out wrong.
        var diagnostics: String
    }

    /// With `diagnostics`, wrong levels also print them and attach them to
    /// the test: the live-change tests fail intermittently in CI for a
    /// reason not yet known, and this is what should say why.
    private static func assertLevels(_ levels: [Double], _ expected: [Double], _ context: String = "",
                                     diagnostics: @autoclosure () -> String = "",
                                     file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(levels.count, expected.count, context, file: file, line: line)
        for (index, (level, target)) in zip(levels, expected).enumerated() {
            XCTAssertEqual(level, target, accuracy: tolerance, "channel \(index) \(context)", file: file, line: line)
        }
        let matches = levels.count == expected.count
            && zip(levels, expected).allSatisfy { abs($0 - $1) <= tolerance }
        let report = matches ? "" : diagnostics()
        guard !report.isEmpty else { return }
        print("LucidAudioEnhancementTests diagnostics (\(context)):\n\(report)")
        XCTContext.runActivity(named: "Audio render diagnostics \(context)") { activity in
            let attachment = XCTAttachment(string: report)
            attachment.name = "audio-render-diagnostics"
            attachment.lifetime = .keepAlways
            activity.add(attachment)
        }
    }

    /// Plays a generated tone through Lucid and returns each output channel's
    /// RMS level in dBFS. With `liveChange`, the file loads paused with
    /// `enhancement`, then takes the property changes the adapter makes to
    /// reach `liveChange`, and an Audio Delay. It then seeks back to the start
    /// before playing so the measurement uses freshly decoded samples.
    private static func render(channels: Int, mask: UInt32, frequency: Double, amplitude: Double = 0.125,
                               enhancement requested: VividAudioEnhancement,
                               liveChange: VividAudioEnhancement? = nil) throws -> Rendered {
        let enhancement = requested.supported(by: linked)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LucidAudioEnhancementTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appendingPathComponent("tone.wav")
        let output = folder.appendingPathComponent("out.wav")
        try toneWAV(channels: channels, mask: mask, frequency: frequency, amplitude: amplitude,
                    duration: liveChange == nil ? 1.5 : 4).write(to: input)

        let handle = try XCTUnwrap(mpv_create())
        var options = [
            "config": "no", "terminal": "no", "vid": "no", "vo": "null",
            "ao": "pcm", "ao-pcm-file": output.path, "ao-pcm-waveheader": "yes",
            "audio-format": "float", "audio-channels": layouts[channels] ?? "stereo",
            "audio-spdif": VividMPVAudio.spdifCodecs(rate: 1, enhancement: enhancement),
            "audio-delay": VividMPVAudio.audioDelay(milliseconds: 0),
            "pause": liveChange == nil ? "no" : "yes",
        ]
        for (name, value) in VividMPVAudio.enhancementOptions(enhancement, capabilities: linked) { options[name] = value }
        for (name, value) in options {
            XCTAssertGreaterThanOrEqual(mpv_set_option_string(handle, name, value), 0, "option \(name)")
        }
        XCTAssertGreaterThanOrEqual(mpv_request_log_messages(handle, "v"), 0)
        XCTAssertGreaterThanOrEqual(mpv_initialize(handle), 0)
        XCTAssertGreaterThanOrEqual(mpv_command_string(handle, "loadfile \"\(input.path)\""), 0)
        // For the diagnostics: what happened, timed from the load. The
        // engine's log is long, so only its newest lines are kept; the few
        // steps of a live change are kept apart so they are never dropped.
        let started = Date()
        var trace: [String] = []
        var steps: [String] = []
        func note(_ text: String, step: Bool = false) {
            let line = String(format: "+%.3fs ", Date().timeIntervalSince(started)) + text
            if step { steps.append(line) }
            trace.append(line)
            if trace.count > Self.traceLimit { trace.removeFirst(trace.count - Self.traceLimit) }
        }
        func state() -> String {
            Self.traceProperties.map { name -> String in
                guard let value = mpv_get_property_string(handle, name) else { return "\(name)=(none)" }
                defer { mpv_free(value) }
                return "\(name)=\(String(cString: value))"
            }.joined(separator: " ")
        }

        var problems: [String] = []
        var usedFilter = false
        var pendingLiveChange = liveChange
        var ended: mpv_end_file_reason?
        let deadline = Date().addingTimeInterval(30)
        while ended == nil, Date() < deadline {
            guard let event = mpv_wait_event(handle, 1)?.pointee else { continue }
            if event.event_id != MPV_EVENT_LOG_MESSAGE, event.event_id != MPV_EVENT_NONE {
                // With a live change, where playback is and what is set when
                // each of these arrives: the restart that takes the change
                // shows the state before it, and what follows the state after.
                let name = String(cString: mpv_event_name(event.event_id))
                let framesChange = liveChange != nil && Self.traceEvents.contains(event.event_id)
                note("event \(name)" + (framesChange ? ": " + state() : ""), step: framesChange)
            }
            switch event.event_id {
            case MPV_EVENT_LOG_MESSAGE:
                guard let message = event.data?.load(as: mpv_event_log_message.self) else { break }
                let prefix = message.prefix.map { String(cString: $0) } ?? ""
                let level = message.level.map { String(cString: $0) } ?? ""
                let text = message.text.map { String(cString: $0) } ?? ""
                note("[\(prefix)] \(level): \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
                if level == "error" || level == "fatal" || text.contains("Disabling filter") {
                    problems.append("[\(prefix)] \(text)")
                }
                // A graph cleared before playback starts was set up and removed.
                if prefix == "af", text.contains("lavfi") { usedFilter = liveChange.map(\.isActive) ?? true }
            case MPV_EVENT_PLAYBACK_RESTART where liveChange != nil:
                guard let change = pendingLiveChange else {
                    let status = mpv_set_property_string(handle, "pause", "no")
                    note("set pause=no -> \(status)", step: true)
                    XCTAssertGreaterThanOrEqual(status, 0)
                    break
                }
                pendingLiveChange = nil
                let changes = VividMPVAudio.liveChanges(from: enhancement, to: change.supported(by: linked),
                                                        rate: 1, passesThroughCodec: false, capabilities: linked)
                for change in changes {
                    let status = mpv_set_property_string(handle, change.name, change.value)
                    note("set \(change.name)=\(change.value) -> \(status)", step: true)
                    XCTAssertGreaterThanOrEqual(status, 0, "property \(change.name)")
                }
                let delay = VividMPVAudio.audioDelay(milliseconds: 250)
                let delayStatus = mpv_set_property_string(handle, "audio-delay", delay)
                note("set audio-delay=\(delay) -> \(delayStatus)", step: true)
                XCTAssertGreaterThanOrEqual(delayStatus, 0)
                // mpv buffers audio even while paused. Discard the samples
                // already queued with the old filters before resuming.
                let seekStatus = mpv_command_string(handle, "seek 0 absolute+exact")
                note("seek 0 absolute+exact -> \(seekStatus)", step: true)
                XCTAssertGreaterThanOrEqual(seekStatus, 0)
            case MPV_EVENT_END_FILE:
                ended = event.data?.load(as: mpv_event_end_file.self).reason
            default:
                break
            }
        }
        // Destroying the handle closes the file and writes its final header.
        mpv_terminate_destroy(handle)
        XCTAssertEqual(ended, MPV_END_FILE_REASON_EOF)
        XCTAssertNil(pendingLiveChange, "the live change should be applied during playback")
        XCTAssertEqual(problems, [])
        let measured = try levels(of: Data(contentsOf: output), tailOnly: liveChange != nil)
        let diagnostics = ([measured.profile, "The live change's steps, timed from the load:"] + steps
            + ["Events and engine log, newest \(Self.traceLimit) lines:"] + trace).joined(separator: "\n")
        return Rendered(levels: measured.rms, peak: measured.peak, usedFilter: usedFilter, diagnostics: diagnostics)
    }

    /// The newest engine log lines and events kept for the diagnostics.
    private static let traceLimit = 400
    /// The events that frame a live change: the state is read at each.
    private static let traceEvents = [MPV_EVENT_FILE_LOADED, MPV_EVENT_PLAYBACK_RESTART, MPV_EVENT_SEEK, MPV_EVENT_END_FILE]
    /// Where playback is and what is set, read around a live change.
    private static let traceProperties = [
        "pause", "core-idle", "eof-reached", "time-pos", "audio-pts", "af", "volume-gain", "audio-delay", "audio-out-params/format",
    ]

    private static let layouts = [1: "mono", 2: "stereo", 6: "5.1(side)", 8: "7.1"]

    /// A 48 kHz, 32-bit float tone with the same sine on every channel.
    private static func toneWAV(channels: Int, mask: UInt32, frequency: Double, amplitude: Double, duration: Double) -> Data {
        let rate = 48_000
        let frames = Int(Double(rate) * duration)
        var samples = Data(capacity: frames * channels * 4)
        for frame in 0..<frames {
            let value = Float32(amplitude * sin(2 * .pi * frequency * Double(frame) / Double(rate)))
            for _ in 0..<channels { withUnsafeBytes(of: value.bitPattern.littleEndian) { samples.append(contentsOf: $0) } }
        }
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(4 + 8 + 40 + 8 + samples.count))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(40))
        append(UInt16(0xFFFE)); append(UInt16(channels)); append(UInt32(rate))
        append(UInt32(rate * channels * 4)); append(UInt16(channels * 4)); append(UInt16(32))
        append(UInt16(22)); append(UInt16(32)); append(mask)
        // KSDATAFORMAT_SUBTYPE_IEEE_FLOAT
        data.append(contentsOf: [0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00,
                                 0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71])
        data.append(contentsOf: Array("data".utf8)); append(UInt32(samples.count))
        data.append(samples)
        return data
    }

    /// Each channel's RMS level in dBFS and the peak, excluding startup and EOF transients.
    /// `profile` is the first channel's level through the whole output, for
    /// the diagnostics.
    private static func levels(of wav: Data, tailOnly: Bool) throws -> (rms: [Double], peak: Double, profile: String) {
        func read<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
            wav.subdata(in: offset..<offset + MemoryLayout<T>.size).withUnsafeBytes { $0.loadUnaligned(as: T.self) }.littleEndian
        }
        var offset = 12, channels = 0, bits = 0, rate = 0
        var samples: Data?
        while offset + 8 <= wav.count {
            let id = String(decoding: wav.subdata(in: offset..<offset + 4), as: UTF8.self)
            var size = Int(read(UInt32.self, at: offset + 4))
            let body = offset + 8
            if id == "fmt " {
                channels = Int(read(UInt16.self, at: body + 2))
                rate = Int(read(UInt32.self, at: body + 4))
                bits = Int(read(UInt16.self, at: body + 14))
            } else if id == "data" {
                if size == 0 || body + size > wav.count { size = wav.count - body }
                samples = wav.subdata(in: body..<body + size)
                break
            }
            offset = body + size + (size & 1)
        }
        let pcm = try XCTUnwrap(samples, "no data chunk")
        XCTAssertEqual(bits, 32, "expected 32-bit float output")
        let frames = pcm.count / (4 * max(channels, 1))
        let skip = rate / 5
        // The PCM sink can write startup samples before the paused load
        // reaches the test. Measure the settled output after a live change.
        let end = frames - skip
        let start = tailOnly ? end - rate : skip
        guard rate > 0, channels > 0, frames > skip * 3, start >= skip else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSDebugDescriptionErrorKey: "PCM output too short"])
        }
        var sums = [Double](repeating: 0, count: channels)
        var peak = 0.0
        pcm.withUnsafeBytes { raw in
            for frame in start..<end {
                for channel in 0..<channels {
                    let bits = raw.loadUnaligned(fromByteOffset: (frame * channels + channel) * 4, as: UInt32.self)
                    let value = Double(Float32(bitPattern: UInt32(littleEndian: bits)))
                    sums[channel] += value * value
                    peak = max(peak, abs(value))
                }
            }
        }
        let counted = Double(end - start)
        // The first channel's RMS in each quarter second of the whole
        // output, which shows where a live change took effect.
        let window = max(rate / 4, 1)
        var windows: [String] = []
        pcm.withUnsafeBytes { raw in
            var frame = 0
            while frame < frames {
                let last = min(frame + window, frames)
                var sum = 0.0
                for index in frame..<last {
                    let bits = raw.loadUnaligned(fromByteOffset: index * channels * 4, as: UInt32.self)
                    let value = Double(Float32(bitPattern: UInt32(littleEndian: bits)))
                    sum += value * value
                }
                windows.append(String(format: "%.1f", 10 * log10(max(sum / Double(last - frame), 1e-20))))
                frame = last
            }
        }
        let profile = "Output: \(frames) frames at \(rate) Hz, \(channels) channels; measured frames \(start) to \(end). "
            + "Channel 0 dBFS RMS per quarter second: " + windows.joined(separator: " ")
        return (sums.map { 10 * log10(max($0 / counted, 1e-20)) }, peak, profile)
    }
}
