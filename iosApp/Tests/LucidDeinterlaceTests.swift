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

/// Deinterlacing through Lucid itself: the shipped mpv and FFmpeg play the
/// generated fixtures in `Fixtures/Deinterlace` with the player's own video
/// filter options and its per-file decision, made in mpv's `on_preloaded`
/// hook as the player makes it, decoding in software as the simulator does,
/// and step through them a picture at a time.
/// Interlaced MPEG-2 and H.264 must be deinterlaced at the field rate;
/// progressive video and field-coded HEVC must not enter the filter.
/// VideoToolbox frames take an extra copy on devices, which only a device
/// can check (patch spec 14.2).
final class LucidDeinterlaceTests: XCTestCase {
    private struct Played {
        var deinterlacedEver = false
        var deinterlacedAtEnd: Bool?
        var containerFps: Double?
        /// How far `time-pos` moved on each single-frame step.
        var steps: [Double] = []
        var mode: String?
        var started = false
        var endFileReason: mpv_end_file_reason?
        var problems: [String] = []
    }

    // MARK: - The player's options and per-file decision

    func testThePlayerAsksForAutomaticDeinterlacing() {
        let options = Dictionary(uniqueKeysWithValues: VividPlayerCoreBase.videoFilterOptions.map { ($0.name, $0.value) })
        XCTAssertEqual(options, ["deinterlace": "auto"])
    }

    func testHEVCVideoKeepsDeinterlacingOffAndEverythingElseGetsAuto() {
        func mode(_ tracks: [[String: Any]]) -> String { VividPlayerCoreBase.deinterlaceMode(forTracks: tracks) }
        XCTAssertEqual(mode([["type": "video", "codec": "hevc"], ["type": "audio", "codec": "eac3"]]), "no")
        XCTAssertEqual(mode([["type": "video", "codec": "HEVC"]]), "no")
        for codec in ["mpeg2video", "h264", "vc1", "av1", "vp9", "mpeg4"] {
            XCTAssertEqual(mode([["type": "video", "codec": codec]]), "auto", codec)
        }
        // Cover art and other track types don't count.
        XCTAssertEqual(mode([["type": "video", "codec": "hevc", "albumart": true], ["type": "audio", "codec": "aac"]]),
                       "auto")
        XCTAssertEqual(mode([["type": "sub", "codec": "hevc"]]), "auto")
        XCTAssertEqual(mode([]), "auto")
    }

    // MARK: - Through Lucid

    func testInterlacedMPEG2IsDeinterlacedAtTheFieldRate() throws {
        let played = try Self.play("deinterlace_mpeg2_tff.ts")
        XCTAssertEqual(played.mode, "auto")
        Self.assertDeinterlaced(played)
    }

    func testInterlacedH264IsDeinterlacedAtTheFieldRate() throws {
        let played = try Self.play("deinterlace_h264_tff.mkv")
        XCTAssertEqual(played.mode, "auto")
        Self.assertDeinterlaced(played)
    }

    func testProgressiveVideoNeverEntersTheDeinterlacer() throws {
        let played = try Self.play("deinterlace_h264_progressive.mkv")
        XCTAssertEqual(played.mode, "auto")
        Self.assertUntouched(played)
    }

    /// Each HEVC field comes out of FFmpeg as its own picture flagged
    /// interlaced; the player keeps the filter off for HEVC.
    func testFieldCodedHEVCNeverEntersTheDeinterlacer() throws {
        let played = try Self.play("deinterlace_hevc_fields_tff.mkv")
        XCTAssertEqual(played.mode, "no")
        Self.assertUntouched(played)
    }

    /// The control: without the player's options mpv leaves interlaced video
    /// alone, so the tests above measure the options and not a default.
    func testWithoutThePlayerOptionsInterlacedVideoIsLeftAlone() throws {
        let played = try Self.play("deinterlace_mpeg2_tff.ts", applyPlayerOptions: false)
        XCTAssertNil(played.mode)
        Self.assertUntouched(played)
    }

    // MARK: - Harness

    private static func assertDeinterlaced(_ played: Played, file: StaticString = #filePath, line: UInt = #line) {
        assertPlayed(played, file: file, line: line)
        XCTAssertTrue(played.deinterlacedEver, "deinterlace-active never became true", file: file, line: line)
        XCTAssertEqual(played.deinterlacedAtEnd, true, file: file, line: line)
        // bwdif in send_field mode: one picture per field, 20 ms apart.
        for step in played.steps { XCTAssertEqual(step, 0.02, accuracy: 0.002, file: file, line: line) }
    }

    private static func assertUntouched(_ played: Played, file: StaticString = #filePath, line: UInt = #line) {
        assertPlayed(played, file: file, line: line)
        XCTAssertFalse(played.deinterlacedEver, "deinterlace-active was true", file: file, line: line)
        XCTAssertEqual(played.deinterlacedAtEnd, false, file: file, line: line)
        // One picture per coded picture, 40 ms apart.
        for step in played.steps { XCTAssertEqual(step, 0.04, accuracy: 0.002, file: file, line: line) }
    }

    private static func assertPlayed(_ played: Played, file: StaticString, line: UInt) {
        XCTAssertTrue(played.started, "playback never started", file: file, line: line)
        XCTAssertNil(played.endFileReason, "the file ended", file: file, line: line)
        XCTAssertEqual(played.problems, [], file: file, line: line)
        XCTAssertEqual(played.containerFps ?? 0, 25, accuracy: 0.5, file: file, line: line)
        XCTAssertEqual(played.steps.count, stepCount, "single-frame steps", file: file, line: line)
    }

    private static let stepCount = 6

    private static func fixture(_ name: String) throws -> URL {
        let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
        return try XCTUnwrap(Bundle(for: LucidDeinterlaceTests.self).url(forResource: parts[0], withExtension: parts[1]),
                             name)
    }

    /// Opens a fixture paused, with no audio and the null video output, then
    /// steps through it one picture at a time and records how far `time-pos`
    /// moves on each step: the time between the pictures mpv presents, which
    /// halves when the deinterlacer outputs every field. With
    /// `applyPlayerOptions`, the player's options are set and its per-file
    /// decision is made in `on_preloaded`.
    private static func play(_ name: String, applyPlayerOptions: Bool = true) throws -> Played {
        let input = try fixture(name)
        let mpv = try XCTUnwrap(mpv_create())
        defer { mpv_terminate_destroy(mpv) }
        var options: [(String, String)] = [
            ("config", "no"), ("terminal", "no"), ("audio", "no"), ("vo", "null"), ("ao", "null"),
            ("hwdec", "no"), ("pause", "yes"), ("keep-open", "yes"),
        ]
        if applyPlayerOptions { options += VividPlayerCoreBase.videoFilterOptions.map { ($0.name, $0.value) } }
        for (option, value) in options {
            XCTAssertGreaterThanOrEqual(mpv_set_option_string(mpv, option, value), 0, "option \(option)")
        }
        XCTAssertGreaterThanOrEqual(mpv_request_log_messages(mpv, "warn"), 0)
        XCTAssertGreaterThanOrEqual(mpv_initialize(mpv), 0)
        XCTAssertGreaterThanOrEqual(mpv_observe_property(mpv, 1, "deinterlace-active", MPV_FORMAT_FLAG), 0)
        if applyPlayerOptions {
            XCTAssertGreaterThanOrEqual(mpv_hook_add(mpv, 0, "on_preloaded", 0), 0)
        }
        XCTAssertGreaterThanOrEqual(command(mpv, ["loadfile", input.path]), 0)

        var played = Played()
        let deadline = Date().addingTimeInterval(30)
        // Paused on the first picture.
        while !played.started, played.endFileReason == nil, Date() < deadline {
            guard let event = mpv_wait_event(mpv, 1)?.pointee else { continue }
            if event.event_id == MPV_EVENT_PLAYBACK_RESTART { played.started = true }
            record(event, mpv: mpv, into: &played)
        }
        played.containerFps = doubleProperty(mpv, "container-fps")
        var position = doubleProperty(mpv, "time-pos")
        // Each step shows exactly one more picture and pauses again.
        while played.started, played.endFileReason == nil, played.steps.count < stepCount, Date() < deadline,
              let before = position {
            XCTAssertGreaterThanOrEqual(command(mpv, ["frame-step"]), 0)
            var after: Double?
            while after == nil, played.endFileReason == nil, Date() < deadline {
                if let event = mpv_wait_event(mpv, 0.05)?.pointee, event.event_id != MPV_EVENT_NONE {
                    record(event, mpv: mpv, into: &played)
                }
                if let now = doubleProperty(mpv, "time-pos"), now > before + 0.0005,
                   flagProperty(mpv, "pause") == true {
                    after = now
                }
            }
            guard let after else { break }
            played.steps.append(after - before)
            position = after
        }
        played.deinterlacedAtEnd = flagProperty(mpv, "deinterlace-active")
        // Whatever is still queued, log messages included, before asserting.
        while let event = mpv_wait_event(mpv, 0)?.pointee, event.event_id != MPV_EVENT_NONE {
            record(event, mpv: mpv, into: &played)
        }
        return played
    }

    private static func record(_ event: mpv_event, mpv: OpaquePointer, into played: inout Played) {
        switch event.event_id {
        case MPV_EVENT_LOG_MESSAGE:
            guard let message = event.data?.load(as: mpv_event_log_message.self) else { return }
            let prefix = message.prefix.map { String(cString: $0) } ?? ""
            let level = message.level.map { String(cString: $0) } ?? ""
            let text = message.text.map { String(cString: $0) } ?? ""
            if level == "error" || level == "fatal" || text.contains("deinterlace") {
                played.problems.append("[\(prefix)] \(text)")
            }
        case MPV_EVENT_HOOK:
            guard let hook = event.data?.load(as: mpv_event_hook.self) else { return }
            // The player's own decision, from the same track list, before any decoder exists.
            var node = mpv_node()
            if mpv_get_property(mpv, "track-list", MPV_FORMAT_NODE, &node) >= 0 {
                let tracks = VividPlayerMPVConversion.value(of: node) as? [[String: Any]] ?? []
                mpv_free_node_contents(&node)
                let mode = VividPlayerCoreBase.deinterlaceMode(forTracks: tracks)
                played.mode = mode
                XCTAssertGreaterThanOrEqual(mpv_set_property_string(mpv, "deinterlace", mode), 0)
            }
            mpv_hook_continue(mpv, hook.id)
        case MPV_EVENT_PROPERTY_CHANGE:
            guard let property = event.data?.load(as: mpv_event_property.self),
                  property.format == MPV_FORMAT_FLAG, let data = property.data else { return }
            let on = data.load(as: Int32.self) != 0
            if String(cString: property.name) == "deinterlace-active" {
                played.deinterlacedEver = played.deinterlacedEver || on
            }
        case MPV_EVENT_END_FILE:
            played.endFileReason = event.data?.load(as: mpv_event_end_file.self).reason
        default:
            break
        }
    }

    private static func command(_ mpv: OpaquePointer, _ args: [String]) -> Int32 {
        var cStrings: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        defer { cStrings.forEach { free($0) } }
        cStrings.append(nil)
        return cStrings.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buffer.count) {
                mpv_command(mpv, $0)
            }
        }
    }

    private static func doubleProperty(_ mpv: OpaquePointer, _ name: String) -> Double? {
        var value = 0.0
        return mpv_get_property(mpv, name, MPV_FORMAT_DOUBLE, &value) >= 0 ? value : nil
    }

    private static func flagProperty(_ mpv: OpaquePointer, _ name: String) -> Bool? {
        var value: Int32 = 0
        return mpv_get_property(mpv, name, MPV_FORMAT_FLAG, &value) >= 0 ? value != 0 : nil
    }
}
