// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
@testable import Vivid

/// Rewinding from the end of a title, where Lucid holds the last picture
/// paused: the rewind lands paused and waits for Play, whether or not Play
/// was pressed at the end first.
@MainActor
final class PlaybackEndSeekTests: XCTestCase {
    private final class EndCount {
        var value = 0
    }

    /// Where the rewinds go, leaving most of the two-second picture to play.
    private let target = 0.2

    private func wait(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }

    /// Whether `condition` stays true for `seconds`.
    private func holds(for seconds: TimeInterval, _ condition: () -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            guard condition() else { return false }
            try await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// Runs `body` with a muted controller playing the bundled two-second
    /// picture, and a count of the ends it has reported. With `toTheEnd`,
    /// the picture has played to its end first. Otherwise it plays at a
    /// quarter speed, on this controller only, so its end is seconds away.
    private func withTitle(
        toTheEnd: Bool = true,
        _ body: @MainActor (VividPlaybackController, EndCount) async throws -> Void
    ) async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "v3_h264_aac", withExtension: "mp4"))
        let controller = try VividPlaybackController()
        let window = VividPlaybackBoundaryTests().playbackWindow(for: controller.engine)
        defer { window.isHidden = true; window.rootViewController = nil }
        let ends = EndCount()
        controller.onEvent = { scoped in
            if case .ended = scoped.event { ends.value += 1 }
        }
        controller.setMuted(true)
        defer { controller.stop() }
        let spec = try VividLoadSpec(offlineURL: url, startPosition: 0, audioOnly: false)
        let epoch = controller.beginLoad(spec, shouldPlayWhenReady: true)
        try await controller.finishLoad(epoch)
        if !toTheEnd { controller.setRate(0.25) }
        controller.play()
        if toTheEnd {
            try await wait("The title reaches its end") { controller.engine.state == .ended }
            try await wait("The end is reported") { ends.value == 1 }
        } else {
            try await wait("The title plays") {
                controller.engine.state == .playing && controller.engine.currentTime > 0.4
            }
        }
        try await body(controller, ends)
    }

    /// Presses Play at the end and gives Lucid time to take it. Lucid pauses
    /// itself again and reports nothing, so there is nothing to wait on.
    private func playAtTheEnd(_ controller: VividPlaybackController) async throws {
        controller.play()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(controller.engine.state, .ended, "Play at the end does not restart the title")
    }

    /// Rewinds to the target and checks the seek lands there, paused, and
    /// stays there. Returns where it landed.
    private func rewindLandsPaused(
        _ controller: VividPlaybackController, file: StaticString = #filePath, line: UInt = #line
    ) async throws -> Double {
        let engine = controller.engine
        guard case .completed(let landed) = await controller.seek(toSourceTime: target) else {
            XCTFail("The rewind stays on the loaded file", file: file, line: line)
            return target
        }
        XCTAssertEqual(landed, target, accuracy: 0.15, "The rewind lands on its target", file: file, line: line)
        try await wait("The rewind lands paused", file: file, line: line) { engine.state == .paused }
        // The state alone isn't enough: it once said `playing` over a still clock.
        let stayed = try await holds(for: 1) {
            engine.state == .paused && abs(engine.currentTime - landed) < 0.05
        }
        XCTAssertTrue(stayed, "The rewind waits for Play with the clock still", file: file, line: line)
        XCTAssertTrue(controller.isPaused, file: file, line: line)
        return landed
    }

    /// Presses Play and checks the clock runs on to the title's next end.
    private func playCarriesOn(
        _ controller: VividPlaybackController, from landed: Double, ends: EndCount, expectedEnds: Int,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let engine = controller.engine
        controller.play()
        try await wait("Play carries on", file: file, line: line) { engine.currentTime > landed + 0.5 }
        XCTAssertFalse(controller.isPaused, file: file, line: line)
        try await wait("The next end is reported", file: file, line: line) {
            engine.state == .ended && ends.value == expectedEnds
        }
    }

    func testPlayAtTheEndThenARewindLandsPaused() async throws {
        try await withTitle { controller, ends in
            try await self.playAtTheEnd(controller)
            let landed = try await self.rewindLandsPaused(controller)
            try await self.playCarriesOn(controller, from: landed, ends: ends, expectedEnds: 2)
        }
    }

    func testARewindFromTheEndWithoutPlayLandsPaused() async throws {
        try await withTitle { controller, ends in
            let landed = try await self.rewindLandsPaused(controller)
            try await self.playCarriesOn(controller, from: landed, ends: ends, expectedEnds: 2)
        }
    }

    func testPlayThenPauseAtTheEndThenARewindLandsPaused() async throws {
        try await withTitle { controller, ends in
            try await self.playAtTheEnd(controller)
            controller.pause()
            XCTAssertEqual(controller.engine.state, .ended)
            let landed = try await self.rewindLandsPaused(controller)
            try await self.playCarriesOn(controller, from: landed, ends: ends, expectedEnds: 2)
        }
    }

    /// The quarter second between Lucid's end flag and the adapter
    /// reporting the end, where Play pressed then is still held. The flag is
    /// fed to the adapter while Lucid is really playing, so the rewind's own
    /// pause is what stops it: the rewind lands paused, and the end it called
    /// off is never reported.
    func testPlayPressedBeforeTheEndIsConfirmedThenARewindLandsPaused() async throws {
        try await withTitle(toTheEnd: false) { controller, ends in
            let engine = controller.engine
            engine.debugReceiveProperty("eof-reached", value: true)
            // Straight to the engine, so it lands inside the quarter second.
            engine.play()
            let landed = try await self.rewindLandsPaused(controller)
            XCTAssertEqual(ends.value, 0, "The end the rewind called off is not reported")
            controller.setRate(1)
            try await self.playCarriesOn(controller, from: landed, ends: ends, expectedEnds: 1)
        }
    }

    /// Playback that runs into an end flag that turns out to be false: the
    /// request to play was made before the end, so a seek inside the quarter
    /// second (a Prism group's, say) carries on playing.
    func testPlaybackRunningIntoAnUnconfirmedEndKeepsPlayingThroughASeek() async throws {
        try await withTitle(toTheEnd: false) { controller, ends in
            let engine = controller.engine
            engine.debugReceiveProperty("eof-reached", value: true)
            guard case .completed(let landed) = await controller.seek(toSourceTime: self.target) else {
                return XCTFail("The seek stays on the loaded file")
            }
            try await self.wait("Playback carries on from the seek") {
                engine.state == .playing && engine.currentTime > landed + 0.1
            }
            XCTAssertFalse(controller.isPaused)
            XCTAssertEqual(ends.value, 0, "The false end is not reported")
        }
    }

    /// An end flag that is called off before it's confirmed: Play pressed
    /// meanwhile is an ordinary request to play, so a seek long after it,
    /// with playback running on, keeps playing.
    func testPlayDuringAnEndThatIsCalledOffKeepsPlayingThroughALaterSeek() async throws {
        try await withTitle(toTheEnd: false) { controller, ends in
            let engine = controller.engine
            engine.debugReceiveProperty("eof-reached", value: true)
            engine.play()
            engine.debugReceiveProperty("eof-reached", value: false)
            let resumedFrom = engine.currentTime
            try await self.wait("Playback runs on after the end is called off") {
                engine.state == .playing && engine.currentTime > resumedFrom + 0.1
            }
            guard case .completed(let landed) = await controller.seek(toSourceTime: self.target) else {
                return XCTFail("The seek stays on the loaded file")
            }
            try await self.wait("Playback carries on from the seek") {
                engine.state == .playing && engine.currentTime > landed + 0.1
            }
            XCTAssertFalse(controller.isPaused)
            XCTAssertEqual(ends.value, 0)
        }
    }
}
