// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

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
    private var reads = 0
    private var canRead = true
    private var tries = 0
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
        manager.isServerReachable = { [unowned self] in
            tries += 1
            return isReachable
        }
        // This profile isn't signed in, so nothing is asked of a server.
        manager.readPlacesAfterOutage = { [unowned self] in
            reads += 1
            if canRead { $0.file.owesPlaces = nil }
        }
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

    /// Waits until the return has been dealt with, whether or not it sent
    /// anything. Fails rather than waiting for ever.
    private func handled(by manager: DownloadManager, line: UInt = #line) async throws {
        try await until(line: line) { manager.progressAfterOutage == nil && manager.progressAfterOutageSend == nil }
    }

    private func until(line: UInt = #line, _ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<1_000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out", line: line)
    }

    func testQueuedViewingIsSentWhenTheConnectionReturns() async throws {
        let manager = try await opened(takes: true)
        connectionReturns()
        XCTAssertEqual(sends, 0, "not before the connection has settled")
        try await handled(by: manager)
        XCTAssertEqual(sends, 1)

        // Nothing is left to send.
        connectionReturns()
        try await handled(by: manager)
        XCTAssertEqual(sends, 1)
    }

    func testAFlappingConnectionSendsOnce() async throws {
        let manager = try await opened()
        for _ in 0..<20 { connectionReturns() }
        try await handled(by: manager)
        XCTAssertEqual(sends, 1)
    }

    func testSendsAreSpacedOutWhileTheyFail() async throws {
        let manager = try await opened(spacing: .seconds(2))
        connectionReturns()
        try await handled(by: manager)
        XCTAssertEqual(sends, 1)
        let first = try XCTUnwrap(manager.lastProgressAfterOutage)
        for _ in 0..<3 { connectionReturns() }
        try await handled(by: manager)
        XCTAssertEqual(sends, 2, "the next one isn't lost")
        let second = try XCTUnwrap(manager.lastProgressAfterOutage)
        XCTAssertGreaterThanOrEqual(second - first, .seconds(2), "and waits its turn")
    }

    func testAConnectionLostAgainWaitsForItsReturn() async throws {
        let manager = try await opened()
        isReachable = false
        connectionReturns()
        try await handled(by: manager)
        XCTAssertEqual(sends, 0)
        isReachable = true
        connectionReturns()
        try await handled(by: manager)
        XCTAssertEqual(sends, 1)
    }

    /// Its finish could otherwise be marked watched twice.
    func testAnOpenDownloadIsSentOnceItsPlayerCloses() async throws {
        let manager = try await opened()
        let player = NSObject()
        manager.holdForPlayback(downloadId: "film", owner: ObjectIdentifier(player))
        connectionReturns()
        try await handled(by: manager)
        XCTAssertEqual(sends, 0)
        XCTAssertTrue(manager.owesProgressAfterPlayback)
        manager.releasePlaybackHold(owner: ObjectIdentifier(player))
        try await handled(by: manager)
        XCTAssertEqual(sends, 1)

        // Closing another player later sends nothing by itself.
        manager.holdForPlayback(downloadId: "film", owner: ObjectIdentifier(player))
        manager.releasePlaybackHold(owner: ObjectIdentifier(player))
        XCTAssertNil(manager.progressAfterOutage)
        XCTAssertEqual(sends, 1)
    }

    /// A history read before the send would put back the older place.
    func testASendWaitsForAHistoryBeingRead() async throws {
        let manager = try await opened()
        manager.pullingProgress = true
        connectionReturns()
        // Each try asks first whether the server can be reached.
        try await until { tries >= 2 }
        XCTAssertEqual(sends, 0)
        manager.pullingProgress = false
        // Nor does it join a foreground sync, whose own read could pass it.
        manager.flushingProgress = true
        let before = tries
        try await until { tries >= before + 2 }
        XCTAssertEqual(sends, 0)
        manager.flushingProgress = false
        try await until { sends == 1 }
    }

    func testReadingHistoryWaitsForTheSend() async throws {
        let manager = try await opened()
        var events: [String] = []
        var release: CheckedContinuation<Void, Never>?
        manager.sendProgressAfterOutage = { _ in
            await withCheckedContinuation { release = $0 }
            events.append("sent")
        }
        connectionReturns()
        try await until { release != nil }
        var hasAsked = false
        let read = Task {
            hasAsked = true
            await manager.pullProgress()
            events.append("read")
        }
        try await until { hasAsked }
        // Long enough to have begun, or given up, had it not waited.
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(manager.pullingProgress)
        XCTAssertEqual(events, [])
        release?.resume()
        await read.value
        XCTAssertEqual(events, ["sent", "read"])
    }

    /// Another device went further, so the server kept its place and the
    /// queued one was dropped. The downloaded copy has to take the server's.
    func testTheServersPlaceIsReadBackOnceASendIsTaken() async throws {
        let manager = try await opened()
        var refreshes: [Double?] = []
        let watch = center.addObserver(forName: .titlePagesShouldRefresh, object: nil, queue: nil) { [weak manager] _ in
            MainActor.assumeIsolated { refreshes.append(manager?.file.localProgress["film"]?.position) }
        }
        defer { center.removeObserver(watch) }
        connectionReturns()
        try await handled(by: manager)
        XCTAssertEqual(sends, 1)
        XCTAssertEqual(reads, 0, "the server didn't take it, so the place here is still the newest")
        XCTAssertEqual(refreshes, [])

        manager.sendProgressAfterOutage = { $0.file.progressQueue = [] }
        manager.readPlacesAfterOutage = {
            XCTAssertNil($0.progressAfterOutageSend, "reading waits for the send, so it has to be over")
            $0.file.localProgress["film"]?.position = 3_000
        }
        connectionReturns()
        try await until { !refreshes.isEmpty }
        XCTAssertEqual(refreshes, [3_000], "an open title page is read again after the copy has the server's place")
    }

    /// Its position went up before and only the watched mark was left. The
    /// server can have given that title another device's place since.
    func testAWatchedMarkSentLateReadsThePlacesBackToo() async throws {
        let manager = try await opened(takes: true)
        manager.file.progressQueue[0].positionSent = true
        manager.file.progressQueue[0].needsWatchedWrite = true
        connectionReturns()
        try await until { reads == 1 }
    }

    /// The connection went again between the send and the read.
    func testPlacesThatCouldntBeReadAreReadAtTheNextReturn() async throws {
        let manager = try await opened(takes: true)
        canRead = false
        connectionReturns()
        try await until { reads == 1 }
        XCTAssertTrue(manager.file.progressQueue.isEmpty)
        // Kept on disk, for a relaunch in between.
        await withCheckedContinuation { continuation in manager.enqueueStoreChange { continuation.resume() } }
        let saved = try JSONDecoder().decode(DownloadStoreFile.self, from: Data(contentsOf: Disk.storeFile(scope)))
        XCTAssertEqual(saved.owesPlaces, true)
        canRead = true
        connectionReturns()
        try await until { reads == 2 }
        XCTAssertEqual(sends, 1, "nothing was left to send")
        connectionReturns()
        try await handled(by: manager)
        XCTAssertEqual(reads, 2)
    }

    /// A history half read before the send would put back the older place.
    func testAHistoryLeftHalfReadIsNotUsedAfterASend() async throws {
        let manager = try await opened(takes: true)
        manager.file.progressBootstrap = DownloadEngine.SnapshotStage(
            requestId: "before", createdAt: Date(), installationId: "i", accountId: "1", profileId: "a", generation: .number(1),
            page: nil, items: [:]
        )
        connectionReturns()
        try await until { reads == 1 }
        XCTAssertNil(manager.file.progressBootstrap)
    }

    /// Kept as the queue lets go of its own, before anything else is read.
    func testANewerPlaceFromAnotherDeviceIsKeptWithTheDownload() async throws {
        let manager = try await opened()
        let queued = manager.file.progressQueue
        func place(_ id: String) -> ProgressPullItem {
            ProgressPullItem(mediaItemId: id, positionSeconds: 3_000, durationSeconds: 5_400, completed: false,
                             updatedAt: Date().addingTimeInterval(3_600))
        }
        manager.takeServerPlaces([place("film")])
        XCTAssertEqual(manager.file.localProgress["film"]?.position, 600, "watched again here since, so ours still goes up")
        await DownloadManager.sendProgressQueue(
            queued, completed: [], isCurrent: { true }, readQueue: { manager.file.progressQueue },
            saveQueue: { manager.file.progressQueue = $0 }, serverPlaces: { _ in [place("film")] },
            keepPlaces: { manager.takeServerPlaces($0) }, markWatched: { _, _ in }, sendPositions: { _ in [] }
        )
        XCTAssertTrue(manager.file.progressQueue.isEmpty)
        XCTAssertEqual(manager.file.localProgress["film"]?.position, 3_000)
    }

    func testNothingIsSentForAProfileThatWasLeft() async throws {
        let manager = try await opened()
        connectionReturns()
        manager.deactivate()
        try await handled(by: manager)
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
