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

    func testStoredFilesTimeOutWithinHalfAMinuteAndEverythingReconnects() {
        let options = VividMPVNetwork.options(storedFile: true, reconnects: true)
        XCTAssertEqual(options.map(\.name), ["network-timeout", "stream-lavf-o"])
        XCTAssertEqual(options.map(\.value), ["30", "reconnect=1,reconnect_delay_max=7"])
        // A server stream keeps mpv's minute, so a slow transcoded segment
        // isn't skipped.
        XCTAssertEqual(VividMPVNetwork.options(storedFile: false, reconnects: true).map(\.name), ["stream-lavf-o"])
        // Never a piped stream (it would restart from the first byte), and
        // never a source that can't be opened at all.
        for unsafe in ["reconnect_streamed", "reconnect_at_eof", "reconnect_on_network_error", "reconnect_on_http_error"] {
            XCTAssertFalse(options.contains { $0.value.contains(unsafe) }, unsafe)
        }
    }

    func testDirectPathKeepsTheTimeoutButNotTheReconnect() {
        XCTAssertEqual(VividMPVNetwork.options(storedFile: true, reconnects: false).map(\.name), ["network-timeout"])
        XCTAssertTrue(VividMPVNetwork.options(storedFile: false, reconnects: false).isEmpty)
        // A recording's key is for its own server.
        XCTAssertEqual(VividMPVNetwork.options(storedFile: false, reconnects: true, redirects: false).map(\.value), ["reconnect=1,reconnect_delay_max=7,max_redirects=0"])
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

    func testOnlyStoredFilesReadOverTheNetworkGetTheShorterTimeout() throws {
        let file = try VividLoadSpec(
            directURL: try XCTUnwrap(URL(string: "https://media.example.invalid/videos/1/stream?Static=true")),
            headers: [:], startPosition: 0, audioOnly: false, panelIsInHDRMode: false
        )
        XCTAssertTrue(file.options.readsStoredFile)
        let transcode = try VividLoadSpec(
            directURL: try XCTUnwrap(URL(string: "https://media.example.invalid/videos/1/master.m3u8")),
            headers: [:], startPosition: 0, audioOnly: false, nativeHLS: true, panelIsInHDRMode: false
        )
        XCTAssertFalse(transcode.options.readsStoredFile)
        let silo = try VividLoadSpec(
            validating: PlaybackEndFixtures.plan(sessionId: "s1", durationSeconds: 3_600),
            sessionID: "s1", matchContentEnabled: false,
            sourceURLOverride: URL(string: "https://media.example.invalid/stream/s1"), panelIsInHDRMode: false
        )
        XCTAssertTrue(silo.options.readsStoredFile, "Silo's original file")
        let remux = try VividLoadSpec(
            validating: PlaybackEndFixtures.plan(sessionId: "s1", durationSeconds: 3_600,
                                                 delivery: PlaybackProtocolV3.PlanDelivery.remuxProgressive),
            sessionID: "s1", matchContentEnabled: false,
            sourceURLOverride: URL(string: "https://media.example.invalid/stream/s1"), panelIsInHDRMode: false
        )
        XCTAssertFalse(remux.options.readsStoredFile, "Silo's remux comes from a transcoder")
        let download = try VividLoadSpec(
            offlineURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fixture.mp4"),
            startPosition: 0, audioOnly: false, panelIsInHDRMode: false
        )
        XCTAssertFalse(download.options.readsStoredFile, "a local file never waits on the network")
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
