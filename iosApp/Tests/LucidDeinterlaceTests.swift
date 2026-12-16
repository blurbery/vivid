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
/// filter options, decoding in software as the simulator does, and the test
/// reads what mpv reports. Interlaced MPEG-2 and H.264 must be deinterlaced
/// at the field rate; progressive video must not enter the filter.
/// VideoToolbox frames take an extra copy on devices, which only a device
/// can check (patch spec 14.2).
final class LucidDeinterlaceTests: XCTestCase {
    private struct Played {
        var deinterlaced = false
        var filterFps: Double?
        var containerFps: Double?
        var ended: mpv_end_file_reason?
        var problems: [String] = []
    }

    func testThePlayerAsksForAutomaticDeinterlacing() {
        let options = Dictionary(uniqueKeysWithValues: VividPlayerCoreBase.videoFilterOptions.map { ($0.name, $0.value) })
        XCTAssertEqual(options, ["deinterlace": "auto"])
    }

    func testInterlacedMPEG2IsDeinterlacedAtTheFieldRate() throws {
        let played = try Self.play("deinterlace_mpeg2_tff.ts")
        Self.assertDeinterlaced(played)
    }

    func testInterlacedH264IsDeinterlacedAtTheFieldRate() throws {
        let played = try Self.play("deinterlace_h264_tff.mkv")
        Self.assertDeinterlaced(played)
    }

    func testProgressiveVideoNeverEntersTheDeinterlacer() throws {
        let played = try Self.play("deinterlace_h264_progressive.mkv")
        XCTAssertEqual(played.ended, MPV_END_FILE_REASON_EOF)
        XCTAssertEqual(played.problems, [])
        XCTAssertFalse(played.deinterlaced, "deinterlace-active was true for progressive video")
        XCTAssertEqual(try XCTUnwrap(played.filterFps), 25, accuracy: 1)
    }

    /// The control: without the player's options mpv leaves interlaced video
    /// alone, so the tests above measure the option and not a default.
    func testWithoutThePlayerOptionsInterlacedVideoIsLeftAlone() throws {
        let played = try Self.play("deinterlace_mpeg2_tff.ts", options: [])
        XCTAssertEqual(played.ended, MPV_END_FILE_REASON_EOF)
        XCTAssertFalse(played.deinterlaced)
        XCTAssertEqual(try XCTUnwrap(played.filterFps), 25, accuracy: 1)
    }

    // MARK: - Harness

    private static func assertDeinterlaced(_ played: Played, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(played.ended, MPV_END_FILE_REASON_EOF, file: file, line: line)
        XCTAssertEqual(played.problems, [], file: file, line: line)
        XCTAssertTrue(played.deinterlaced, "deinterlace-active never became true", file: file, line: line)
        XCTAssertEqual(played.containerFps ?? 0, 25, accuracy: 0.5, file: file, line: line)
        // bwdif in send_field mode: one output frame per field.
        XCTAssertEqual(played.filterFps ?? 0, 50, accuracy: 2, file: file, line: line)
    }

    private static func fixture(_ name: String) throws -> URL {
        let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
        return try XCTUnwrap(Bundle(for: LucidDeinterlaceTests.self).url(forResource: parts[0], withExtension: parts[1]),
                             name)
    }

    /// Plays a fixture to its end with no audio and the null video output,
    /// as fast as it decodes. Keeps the last frame rates mpv reported, and
    /// whether the deinterlacer was ever active.
    private static func play(_ name: String,
                             options filterOptions: [(name: String, value: String)] = VividPlayerCoreBase.videoFilterOptions)
        throws -> Played {
        let input = try fixture(name)
        let handle = try XCTUnwrap(mpv_create())
        defer { mpv_terminate_destroy(handle) }
        var options: [(String, String)] = [
            ("config", "no"), ("terminal", "no"), ("audio", "no"), ("vo", "null"), ("ao", "null"),
            ("hwdec", "no"), ("untimed", "yes"), ("keep-open", "no"),
        ]
        options += filterOptions.map { ($0.name, $0.value) }
        for (option, value) in options {
            XCTAssertGreaterThanOrEqual(mpv_set_option_string(handle, option, value), 0, "option \(option)")
        }
        XCTAssertGreaterThanOrEqual(mpv_request_log_messages(handle, "warn"), 0)
        XCTAssertGreaterThanOrEqual(mpv_initialize(handle), 0)
        XCTAssertGreaterThanOrEqual(mpv_observe_property(handle, 1, "deinterlace-active", MPV_FORMAT_FLAG), 0)
        XCTAssertGreaterThanOrEqual(mpv_observe_property(handle, 2, "estimated-vf-fps", MPV_FORMAT_DOUBLE), 0)
        XCTAssertGreaterThanOrEqual(mpv_observe_property(handle, 3, "container-fps", MPV_FORMAT_DOUBLE), 0)
        XCTAssertGreaterThanOrEqual(mpv_command_string(handle, "loadfile \"\(input.path)\""), 0)

        var played = Played()
        let deadline = Date().addingTimeInterval(30)
        while played.ended == nil, Date() < deadline {
            guard let event = mpv_wait_event(handle, 1)?.pointee else { continue }
            switch event.event_id {
            case MPV_EVENT_LOG_MESSAGE:
                guard let message = event.data?.load(as: mpv_event_log_message.self) else { break }
                let prefix = message.prefix.map { String(cString: $0) } ?? ""
                let level = message.level.map { String(cString: $0) } ?? ""
                let text = message.text.map { String(cString: $0) } ?? ""
                if level == "error" || level == "fatal" || text.contains("deinterlace") {
                    played.problems.append("[\(prefix)] \(text)")
                }
            case MPV_EVENT_PROPERTY_CHANGE:
                guard let property = event.data?.load(as: mpv_event_property.self),
                      let data = property.data else { break }
                let propertyName = String(cString: property.name)
                switch (propertyName, property.format) {
                case ("deinterlace-active", MPV_FORMAT_FLAG):
                    played.deinterlaced = played.deinterlaced || data.load(as: Int32.self) != 0
                case ("estimated-vf-fps", MPV_FORMAT_DOUBLE):
                    played.filterFps = data.load(as: Double.self)
                case ("container-fps", MPV_FORMAT_DOUBLE):
                    played.containerFps = data.load(as: Double.self)
                default:
                    break
                }
            case MPV_EVENT_END_FILE:
                played.ended = event.data?.load(as: mpv_event_end_file.self).reason
            default:
                break
            }
        }
        return played
    }
}
