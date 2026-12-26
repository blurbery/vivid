// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Lucid gives up on compressed AirPlay audio a second after its recovery
/// seek, and the speakers can take longer. The adapter holds that decision
/// back for a while, only over AirPlay and only once the seek has run.
/// The tests open a silent file on a real engine and send it Lucid's line.
@MainActor
final class AirPlayStartHoldTests: XCTestCase {
    private let recoveryLine = "playback did not engage; seeking to the stream start"

    func testTheRecoverySeekHoldsLucidsFallbackAndTheNextSeekLetsGo() async throws {
        let engine = try await openEngine()
        try await expectHold(false, engine, "nothing is held before the recovery seek")

        engine.debugReceiveAudioLine(recoveryLine)
        try await expectHold(true, engine, "the start gets more time")
        XCTAssertNotNil(engine.airPlayStartHold)

        await engine.seek(to: 10)
        try await expectHold(false, engine, "a seek needs Lucid's own timing")
        XCTAssertNil(engine.airPlayStartHold)
    }

    func testTheHoldEndsByItself() async throws {
        let engine = try await openEngine()
        engine.debugReceiveAudioLine(recoveryLine)
        try await expectHold(true, engine, "held")
        let hold = try XCTUnwrap(engine.airPlayStartHold)
        await hold.value
        try await expectHold(false, engine, "Lucid may give up again")
        XCTAssertNil(engine.airPlayStartHold)
    }

    func testNothingElseHolds() async throws {
        let engine = try await openEngine()
        engine.debugReceiveAudioLine("native compressed playback did not start; falling back to PCM")
        engine.debugReceiveAudioLine("time control: playing reason=none pos=0.000")
        XCTAssertNil(engine.airPlayStartHold)
        engine.debugSetAirPlay(false)
        engine.debugReceiveAudioLine(recoveryLine)
        XCTAssertNil(engine.airPlayStartHold, "HDMI and the built-in speakers keep Lucid's timing")
        try await expectHold(false, engine, "never held")
    }

    func testStoppingLetsGoOfTheHold() async throws {
        let engine = try await openEngine()
        engine.debugReceiveAudioLine(recoveryLine)
        XCTAssertNotNil(engine.airPlayStartHold)
        engine.stop()
        XCTAssertNil(engine.airPlayStartHold)
    }

    /// Lucid's lines as the latest-playback record keeps them.
    func testThePassthroughPlayersStateIsReadFromLucidsOwnLines() {
        func state(_ text: String, prefix: String = "ao/avfoundation") -> String? {
            LucidLogDiagnostics.fields(from: ["prefix": prefix, "text": text + "\n"])
                .flatMap(LucidLogDiagnostics.passthroughPlayerState)
        }
        XCTAssertEqual(state("time control: playing reason=none pos=0.000"), "player_playing")
        XCTAssertEqual(state("time control: waiting reason=evaluating_buffering_rate pos=1.250"),
                       "player_waiting:evaluating_buffering_rate")
        XCTAssertNil(state("time control: playing reason=https://media.example.invalid pos=0.000"))
        XCTAssertNil(state("time control: playing reason=none pos=0.000", prefix: "cplayer"))
        XCTAssertNil(state(recoveryLine))
    }

    // MARK: Helpers

    private func openEngine() async throws -> VividMPVPlayer {
        let engine = try VividMPVPlayer()
        let window = TeardownBox(PlaybackHoldFixture.window(for: engine))
        let file = try PlaybackHoldFixture.audioFile(seconds: 30)
        addTeardownBlock { @MainActor in
            engine.stop()
            window.object?.isHidden = true
            window.object?.rootViewController = nil
            window.object = nil
            try? FileManager.default.removeItem(at: file)
        }
        engine.volume = 0
        try await engine.load(url: file, options: LoadOptions(audioOnly: true))
        engine.debugSetAirPlay(true)
        // Opening a file ends with its own seeking news; let that pass.
        for _ in 0..<250 where !engine.hasFirstFrameReadyForDisplay { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(200))
        return engine
    }

    private func expectHold(_ expected: Bool, _ engine: VividMPVPlayer, _ message: String) async throws {
        for _ in 0..<100 {
            if try await engine.debugEngineHoldsStart() == expected { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail(message)
    }
}
