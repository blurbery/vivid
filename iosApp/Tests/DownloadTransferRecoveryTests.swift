// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// What a running download keeps when its transfer is cut short, and what it
/// shows when the transfer stops moving.
///
/// Every test has its own manager, server ID and transfer session. The
/// transfer's events are handed in, and nothing goes to a server.
@MainActor
final class DownloadTransferRecoveryTests: XCTestCase {
    private typealias Disk = DownloadEngine.Disk

    private let scope = DownloadScope(serverId: UUID().uuidString, profileId: "a")
    private var managers: [DownloadManager] = []

    override func tearDown() async throws {
        for manager in managers { manager.deactivate() }
        managers = []
        try? FileManager.default.removeItem(at: Disk.scopeDirectory(scope).deletingLastPathComponent())
        try await super.tearDown()
    }

    // MARK: Fixtures

    private var tag: DownloadTaskTag { DownloadTaskTag(serverId: scope.serverId, profileId: scope.profileId, recordId: "film") }
    private var resumeFile: URL { Disk.file(Disk.resumeFileName, scope: scope, downloadId: "film") }

    /// A manager with one film whose transfer is running as task 7.
    private func opened(retryCount: Int = 0) async throws -> DownloadManager {
        var state = DownloadStoreFile.empty
        var film = DownloadRecord(
            id: "film", contentId: "film", episodeId: nil, mediaFileId: 1, format: "original", serverStatus: "ready",
            localStatus: .downloading, fileSize: 10_000, bytesDownloaded: 9_000,
            registeredAt: Date(timeIntervalSinceReferenceDate: 1_000)
        )
        film.taskIdentifier = 7
        film.retryCount = retryCount
        state.records["film"] = film
        try JSONEncoder().encode(state).write(to: Disk.storeFile(scope))
        let scope = scope
        let manager = DownloadManager(
            store: DownloadEngine.Store(), transfers: DownloadEngine.Transfers(configuration: .ephemeral),
            activeScope: { scope }
        )
        managers.append(manager)
        let loaded = await manager.activateScopeIfNeeded()
        XCTAssertTrue(loaded)
        return manager
    }

    private func fail(_ manager: DownloadManager, _ code: URLError.Code) {
        manager.redeliver(.failed(task: 7, status: nil, resumeData: Data([1, 2, 3]), message: "lost",
                                  urlErrorCode: code.rawValue, tag: tag))
    }

    /// The film as a relaunch would read it.
    private func saved(by manager: DownloadManager) async throws -> DownloadRecord {
        await withCheckedContinuation { continuation in
            manager.enqueueStoreChange { continuation.resume() }
        }
        let state = try JSONDecoder().decode(DownloadStoreFile.self, from: Data(contentsOf: Disk.storeFile(scope)))
        return try XCTUnwrap(state.records["film"])
    }

    // MARK: The part already downloaded

    func testAnInterruptedDownloadIsSavedBeforeItsRetry() async throws {
        let manager = try await opened()
        fail(manager, .networkConnectionLost)
        let film = try await saved(by: manager)
        XCTAssertEqual(film.localStatus, .downloading, "its retry is waiting")
        XCTAssertEqual(film.resumeDataFilename, Disk.resumeFileName, "closing Vivid now doesn't lose it")
        XCTAssertEqual(try Data(contentsOf: resumeFile), Data([1, 2, 3]))
        XCTAssertEqual(film.bytesDownloaded, 9_000)

        // The retry uses it up.
        manager.heldRetries = [DownloadEngine.HeldRetry(
            recordId: "film", status: .downloading, generation: manager.generation, resumeData: nil, refreshesSignIn: false
        )]
        manager.startHeldRetries()
        XCTAssertNil(manager.file.records["film"]?.resumeDataFilename)
        XCTAssertFalse(FileManager.default.fileExists(atPath: resumeFile.path))
    }

    func testAWornOutDownloadKeepsItsPartForRetry() async throws {
        let manager = try await opened(retryCount: 4)
        fail(manager, .networkConnectionLost)
        var film = try await saved(by: manager)
        XCTAssertEqual(film.localStatus, .failed)
        XCTAssertEqual(film.resumeDataFilename, Disk.resumeFileName)
        XCTAssertEqual(try Data(contentsOf: resumeFile), Data([1, 2, 3]))

        var state = manager.file
        XCTAssertTrue(state.retryFailed(recordId: "film"))
        film = try XCTUnwrap(state.records["film"])
        XCTAssertEqual(film.localStatus, .queued)
        XCTAssertEqual(film.resumeDataFilename, Disk.resumeFileName, "Retry continues from it")
    }

    /// It would continue at the address that stopped answering.
    func testADownloadWhoseServerCantBeReachedStartsAgain() async throws {
        let manager = try await opened(retryCount: 4)
        fail(manager, .cannotConnectToHost)
        let film = try await saved(by: manager)
        XCTAssertEqual(film.localStatus, .failed)
        XCTAssertNil(film.resumeDataFilename)
        XCTAssertFalse(FileManager.default.fileExists(atPath: resumeFile.path))
    }

    func testAnUnclearFailureKeepsThePartOnlyAfterProgress() {
        for code in [URLError.Code.timedOut.rawValue, URLError.Code.cannotWriteToFile.rawValue, nil] {
            XCTAssertTrue(DownloadManager.keepsResumeData(urlErrorCode: code, moved: true))
            XCTAssertFalse(DownloadManager.keepsResumeData(urlErrorCode: code, moved: false))
        }
        XCTAssertFalse(DownloadManager.keepsResumeData(urlErrorCode: URLError.Code.cannotFindHost.rawValue, moved: true))
    }

    // MARK: Speed

    private func receive(_ manager: DownloadManager, _ bytes: Int64) {
        manager.redeliver(.progress(task: 7, written: bytes, expected: 10_000, tag: tag))
    }

    func testATransferThatStopsMovingLosesItsSpeedUntilItMovesAgain() async throws {
        let manager = try await opened()
        manager.rateWatchInterval = .milliseconds(20)
        for bytes in [Int64(9_100), 9_400] {
            receive(manager, bytes)
            try await Task.sleep(for: .milliseconds(600))
            receive(manager, bytes + 100)
            XCTAssertNotNil(manager.smoothedRate(forRecord: "film"), "measured from two samples")

            for _ in 0..<500 where manager.smoothedRate(forRecord: "film") != nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNil(manager.smoothedRate(forRecord: "film"), "nothing has arrived since")
            XCTAssertEqual(manager.file.records["film"]?.localStatus, .downloading, "it's still waiting for the network")
        }
    }
}
