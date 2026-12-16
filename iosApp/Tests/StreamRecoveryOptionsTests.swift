// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// What Lucid's reader is told about dropped connections, how many reloads a
/// typed connection error may have, and how the adapter reports a failed end.
@MainActor
final class StreamRecoveryOptionsTests: XCTestCase {
    // MARK: Lucid's reader

    func testReaderReconnectsAndTimesOutWithinHalfAMinute() {
        let options = VividMPVNetwork.options(reconnects: true)
        XCTAssertEqual(options.map(\.name), ["network-timeout", "stream-lavf-o"])
        XCTAssertEqual(options.map(\.value), ["30", "reconnect=1,reconnect_delay_max=7"])
        // Never a piped stream (it would restart from the first byte), and
        // never a source that can't be opened at all.
        for unsafe in ["reconnect_streamed", "reconnect_at_eof", "reconnect_on_network_error", "reconnect_on_http_error"] {
            XCTAssertFalse(options.contains { $0.value.contains(unsafe) }, unsafe)
        }
    }

    func testDirectPathKeepsTheTimeoutButNotTheReconnect() {
        XCTAssertEqual(VividMPVNetwork.options(reconnects: false).map(\.name), ["network-timeout"])
    }

    func testOnlySiloDirectPathLoadsTurnTheReconnectOff() throws {
        var spec = try VividLoadSpec(
            directURL: try XCTUnwrap(URL(string: "https://media.example.invalid/videos/1/stream?Static=true")),
            headers: [:], startPosition: 0, audioOnly: false, panelIsInHDRMode: false
        )
        XCTAssertTrue(spec.options.reconnectsDroppedConnections)
        spec.usesDirectTransport = true
        XCTAssertFalse(spec.options.reconnectsDroppedConnections)
        spec.usesDirectTransport = false
        XCTAssertTrue(spec.options.reconnectsDroppedConnections)
        XCTAssertTrue(LoadOptions().reconnectsDroppedConnections)
    }

    // MARK: Typed connection errors

    func testTransientBudgetRefillsAfterSteadyPlayback() {
        let budget = VividTransientRecoveryBudget()
        var uptime = 100.0
        XCTAssertTrue(budget.beginReload())
        XCTAssertFalse(budget.beginReload(), "no playback since the last reload")

        play(budget, from: 600, seconds: 10, uptime: &uptime)
        XCTAssertFalse(budget.beginReload(), "ten seconds isn't enough")

        play(budget, from: 610, seconds: 31, uptime: &uptime)
        XCTAssertTrue(budget.beginReload(), "a later drop of the same title")
        XCTAssertFalse(budget.beginReload())
    }

    func testTransientBudgetIgnoresPausedTimeAndStopsWhenCancelled() {
        let budget = VividTransientRecoveryBudget()
        var uptime = 100.0
        XCTAssertTrue(budget.beginReload())
        play(budget, from: 600, seconds: 120, playing: false, uptime: &uptime)
        XCTAssertFalse(budget.beginReload(), "paused time doesn't count")

        play(budget, from: 600, seconds: 45, uptime: &uptime)
        budget.cancel()
        XCTAssertFalse(budget.beginReload(), "cancelled with its episode")

        let fresh = VividTransientRecoveryBudget()
        fresh.cancel()
        XCTAssertFalse(fresh.beginReload())
    }

    // MARK: How the adapter reports a failed end

    /// Lucid's end with an error is an engine failure, never a typed
    /// connection error, so a connection lost mid-playback reaches recovery
    /// as an early end instead (`handleEndOfFile`).
    func testFailedEndIsAnEngineFailureWithoutAConnectionCode() async throws {
        let player = VividMPVPlayer()
        let retained = TeardownBox(player)
        addTeardownBlock { @MainActor in
            retained.object?.stop()
            retained.object = nil
        }
        player.debugReceiveEvent("file-loaded")
        player.debugReceiveEvent("playback-restart")

        player.debugReceiveEvent("end-file", data: ["reason": 4, "error": -13])

        let failure = try XCTUnwrap(player.errorInfo)
        XCTAssertEqual(failure.kind, .softwarePipelineFailed)
        XCTAssertNil(failure.transientSourceCode)
    }

    // MARK: - Helpers

    private func play(_ budget: VividTransientRecoveryBudget, from start: Double, seconds: Int,
                      playing: Bool = true, uptime: inout Double) {
        for step in 0...seconds {
            budget.observe(position: start + Double(step), uptime: uptime, playing: playing, rate: 1)
            uptime += 1
        }
    }
}
