// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
@testable import Vivid

/// Viewing queued offline goes up when the connection comes back while Vivid
/// stays open.
///
/// Every test has its own manager, server ID and notification centre, and
/// counts the sends instead of making them.
@MainActor
final class ProgressAfterOutageTests: XCTestCase {
    private typealias Disk = DownloadEngine.Disk

    private let scope = DownloadScope(serverId: UUID().uuidString, profileId: "a")
    private let center = NotificationCenter()
    private var managers: [DownloadManager] = []
    private var sends = 0
    private var isReachable = true

    override func tearDown() async throws {
        for manager in managers {
            manager.progressAfterOutage?.cancel()
            manager.deactivate()
        }
        managers = []
        try? FileManager.default.removeItem(at: Disk.scopeDirectory(scope).deletingLastPathComponent())
        try await super.tearDown()
    }

    /// A profile that may download, with one film watched offline. Its sends
    /// fail, so the queue stays, unless `takes`.
    private func opened(takes: Bool = false, spacing: Duration = .zero) async throws -> DownloadManager {
        var state = DownloadStoreFile.empty
        state.capability = DownloadCapability(
            enabled: true, downloadAllowed: true, qualityPresets: ["original"], transcodeEnabled: false,
            transcodeUserAllowed: false, seasonDownload: true, seriesMonitoring: false, monitoringModes: []
        )
        state.recordOfflineProgress(mediaItemId: "film", position: 600, duration: 5_400, completed: false)
        try JSONEncoder().encode(state).write(to: Disk.storeFile(scope))
        let scope = scope
        let manager = DownloadManager(
            store: DownloadEngine.Store(), transfers: DownloadEngine.Transfers(configuration: .ephemeral),
            activeScope: { scope }, notifications: center
        )
        manager.progressAfterOutageWaits = (.milliseconds(100), spacing)
        manager.isServerReachable = { [unowned self] in isReachable }
        manager.sendProgressAfterOutage = { [unowned self] manager in
            sends += 1
            if takes { manager.file.progressQueue = [] }
        }
        managers.append(manager)
        let loaded = await manager.activateScopeIfNeeded()
        XCTAssertTrue(loaded)
        return manager
    }

    private func connectionReturns() {
        center.post(name: .vividConnectionReturned, object: nil)
    }

    private func settle(_ milliseconds: Int = 400) async throws {
        try await Task.sleep(for: .milliseconds(milliseconds))
    }

    func testQueuedViewingIsSentWhenTheConnectionReturns() async throws {
        _ = try await opened(takes: true)
        connectionReturns()
        XCTAssertEqual(sends, 0, "not before the connection has settled")
        try await settle()
        XCTAssertEqual(sends, 1)

        // Nothing is left to send.
        connectionReturns()
        try await settle()
        XCTAssertEqual(sends, 1)
    }

    func testAFlappingConnectionSendsOnce() async throws {
        _ = try await opened()
        for _ in 0..<20 { connectionReturns() }
        try await settle()
        XCTAssertEqual(sends, 1)
    }

    func testSendsAreSpacedOutWhileTheyFail() async throws {
        _ = try await opened(spacing: .milliseconds(1_500))
        for _ in 0..<3 {
            connectionReturns()
            try await settle(300)
        }
        XCTAssertEqual(sends, 1, "the next one waits its turn")
        try await settle(1_800)
        XCTAssertEqual(sends, 2, "and isn't lost")
    }

    func testAConnectionLostAgainWaitsForItsReturn() async throws {
        _ = try await opened()
        connectionReturns()
        isReachable = false
        try await settle()
        XCTAssertEqual(sends, 0)
        isReachable = true
        connectionReturns()
        try await settle()
        XCTAssertEqual(sends, 1)
    }

    /// Its finish could otherwise be marked watched twice.
    func testAnOpenDownloadIsSentOnceItsPlayerCloses() async throws {
        let manager = try await opened()
        let player = NSObject()
        manager.holdForPlayback(downloadId: "film", owner: ObjectIdentifier(player))
        connectionReturns()
        try await settle()
        XCTAssertEqual(sends, 0)
        manager.releasePlaybackHold(owner: ObjectIdentifier(player))
        try await settle()
        XCTAssertEqual(sends, 1)

        // Closing another player later sends nothing by itself.
        manager.holdForPlayback(downloadId: "film", owner: ObjectIdentifier(player))
        manager.releasePlaybackHold(owner: ObjectIdentifier(player))
        try await settle()
        XCTAssertEqual(sends, 1)
    }

    /// A history read before the send would put back the older place.
    func testASendWaitsForAHistoryBeingRead() async throws {
        let manager = try await opened()
        manager.pullingProgress = true
        connectionReturns()
        try await settle()
        XCTAssertEqual(sends, 0)
        manager.pullingProgress = false
        // Nor does it join a foreground sync, whose own read could pass it.
        manager.flushingProgress = true
        try await settle()
        XCTAssertEqual(sends, 0)
        manager.flushingProgress = false
        try await settle()
        XCTAssertEqual(sends, 1)
    }

    func testReadingHistoryWaitsForTheSend() async throws {
        let manager = try await opened()
        var events: [String] = []
        manager.sendProgressAfterOutage = { _ in
            try? await Task.sleep(for: .milliseconds(300))
            events.append("sent")
        }
        connectionReturns()
        while manager.progressAfterOutageSend == nil { try await Task.sleep(for: .milliseconds(5)) }
        // This profile isn't signed in, so nothing is asked of a server.
        await manager.pullProgress()
        events.append("read")
        XCTAssertEqual(events, ["sent", "read"])
    }

    /// Its place is from before the viewing, which the queue no longer holds.
    func testAnOpenTitlePageIsReadAgainOnlyOnceItsViewingIsTaken() async throws {
        var refreshes = 0
        let watch = center.addObserver(forName: .titlePagesShouldRefresh, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { refreshes += 1 }
        }
        defer { center.removeObserver(watch) }
        let manager = try await opened()
        connectionReturns()
        try await settle()
        XCTAssertEqual(sends, 1)
        XCTAssertEqual(refreshes, 0, "the server didn't take it")

        manager.sendProgressAfterOutage = { $0.file.progressQueue = [] }
        connectionReturns()
        try await settle()
        XCTAssertEqual(refreshes, 1)
    }

    func testNothingIsSentForAProfileThatWasLeft() async throws {
        let manager = try await opened()
        connectionReturns()
        manager.deactivate()
        try await settle()
        XCTAssertEqual(sends, 0)
    }

    /// One the server keeps turning down mustn't ask for refreshes for ever.
    func testOnlyViewingNotYetTurnedDownAsksForASoonerRefresh() async throws {
        let manager = try await opened()
        XCTAssertTrue(manager.hasUnsentViewing)
        manager.file.progressQueue[0].attempts = 1
        XCTAssertFalse(manager.hasUnsentViewing)
        manager.file.progressQueue = []
        XCTAssertFalse(manager.hasUnsentViewing)
    }
}
