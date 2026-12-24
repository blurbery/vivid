import XCTest
@testable import Vivid

/// One unreadable record in `store.json` no longer empties the scope.
final class DownloadEngineStoreFileTests: XCTestCase {
    private func record(_ id: String) -> DownloadRecord {
        DownloadRecord(
            id: id, contentId: "movie-\(id)", episodeId: nil, mediaFileId: 1, format: "original", serverStatus: "ready",
            localStatus: .completed, fileSize: 10, bytesDownloaded: 10, mediaFilename: "media.mp4",
            registeredAt: Date(timeIntervalSinceReferenceDate: 1_000)
        )
    }

    func testSignOutMatchesTaggedTasksBeforeFallingBackToLegacyIdentifiers() {
        let scope = DownloadScope(serverId: "server", profileId: "departing")
        func matches(_ server: String, _ profile: String, task: Int) -> Bool {
            let tag = DownloadTaskTag(serverId: server, profileId: profile, recordId: "movie")
            return DownloadEngine.Transfers.shouldCancel(task: task, tag: tag, for: scope, legacyTasks: [1])
        }
        XCTAssertFalse(matches("server", "previous", task: 1))
        XCTAssertFalse(matches("other", "departing", task: 1))
        XCTAssertTrue(matches("server", "departing", task: 2))
        XCTAssertTrue(DownloadEngine.Transfers.shouldCancel(task: 1, tag: nil, for: scope, legacyTasks: [1]))
        XCTAssertFalse(DownloadEngine.Transfers.shouldCancel(task: 2, tag: nil, for: scope, legacyTasks: [1]))
    }

    func testSignOutStopsSavedWorkWithoutLosingCompletedFiles() throws {
        var state = DownloadStoreFile.empty
        state.records["done"] = record("done")
        let active: [LocalDownloadStatus] = [.registering, .preparing, .queued, .fetchingAssets, .downloading, .paused]
        for status in active {
            var item = record(status.rawValue)
            item.localStatus = status
            item.mediaFilename = nil
            if status == .downloading { item.taskIdentifier = 42 }
            state.records[item.id] = item
        }
        state.waitingDownloads = [WaitingDownload(id: "episode", seriesId: "series", title: nil, subtitle: nil,
            seriesTitle: nil, seasonNumber: nil, episodeNumber: nil, posterThumbhash: nil, preferredPosterPath: nil,
            fileId: nil, quality: "original", queuedAt: Date())]
        XCTAssertEqual(state.stopForSignOut(), [42])
        let reloaded = try JSONDecoder().decode(DownloadStoreFile.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(reloaded.records["done"], record("done"))
        XCTAssertNil(reloaded.waitingDownloads)
        for status in active {
            let item = try XCTUnwrap(reloaded.records[status.rawValue])
            XCTAssertEqual(item.localStatus, .paused)
            XCTAssertNil(item.taskIdentifier, "A late callback cannot match the stopped record")
        }
    }

    func testActivationDuringSignOutIsReplayedOnceAfterCleanup() {
        var gate = DownloadEngine.ScopeActivation()
        gate.beginSignOut()
        gate.beginSignOut()
        XCTAssertFalse(gate.request())
        XCTAssertFalse(gate.request())
        XCTAssertFalse(gate.endSignOut())
        XCTAssertTrue(gate.endSignOut())
        XCTAssertTrue(gate.request())
        gate.beginSignOut()
        XCTAssertFalse(gate.endSignOut())
    }

    func testFailedSignOutWriteBlocksActivationUntilThePauseIsSaved() async throws {
        let scope = DownloadScope(serverId: UUID().uuidString, profileId: "failed-write")
        let url = DownloadEngine.Disk.storeFile(scope)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }
        var original = DownloadStoreFile.empty
        var running = record("running")
        running.localStatus = .downloading
        running.taskIdentifier = 14
        original.records[running.id] = running
        try JSONEncoder().encode(original).write(to: url)
        let failing = DownloadEngine.Store { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        let tasks = await failing.stopForSignOut(scope)
        XCTAssertEqual(tasks, [14])
        let blocked = await failing.loadForActivation(scope)
        XCTAssertNil(blocked)
        let retried = await DownloadEngine.Store().loadForActivation(scope)
        XCTAssertEqual(retried?.records[running.id]?.localStatus, .paused)
        XCTAssertNil(retried?.records[running.id]?.taskIdentifier)
    }

    func testSignOutRetriesAnUnreadableStoreBeforeRestoringDownloads() async throws {
        let scope = DownloadScope(serverId: UUID().uuidString, profileId: "departing")
        let url = DownloadEngine.Disk.storeFile(scope)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }
        var original = DownloadStoreFile.empty
        var running = record("running")
        running.localStatus = .downloading
        running.taskIdentifier = 42
        original.records = ["running": running, "done": record("done")]
        original.waitingDownloads = [WaitingDownload(id: "episode", seriesId: "series", title: nil, subtitle: nil,
            seriesTitle: nil, seasonNumber: nil, episodeNumber: nil, posterThumbhash: nil, preferredPosterPath: nil,
            fileId: nil, quality: "original", queuedAt: Date())]

        try Data("unreadable".utf8).write(to: url)
        _ = await DownloadEngine.Store().stopForSignOut(scope)
        try JSONEncoder().encode(original).write(to: url)
        let loaded = await DownloadEngine.Store().loadForActivation(scope)
        let recovered = try XCTUnwrap(loaded)
        XCTAssertEqual(recovered.records["running"]?.localStatus, .paused)
        XCTAssertNil(recovered.records["running"]?.taskIdentifier)
        XCTAssertNil(recovered.waitingDownloads)
        XCTAssertEqual(recovered.records["done"], original.records["done"])
        let saved = try JSONDecoder().decode(DownloadStoreFile.self, from: Data(contentsOf: url))
        XCTAssertEqual(saved.records["running"]?.localStatus, .paused)
        XCTAssertNil(saved.waitingDownloads)
    }

    func testSignOutWhileSwitchingStopsOnlyTheDepartingProfilesFile() async throws {
        let server = UUID().uuidString
        let departing = DownloadScope(serverId: server, profileId: "departing")
        let previous = DownloadScope(serverId: server, profileId: "previous")
        let folder = DownloadEngine.Disk.scopeDirectory(departing).deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadEngine.Store()
        for (scope, task) in [(previous, 1), (departing, 2)] {
            var state = DownloadStoreFile.empty
            var item = record("same")
            item.localStatus = .downloading
            item.taskIdentifier = task
            state.records[item.id] = item
            try await store.write(state, to: scope)
        }
        let tasks = await store.stopForSignOut(departing)
        XCTAssertEqual(tasks, [2])
        let other = await store.loadForActivation(previous)
        XCTAssertEqual(other?.records["same"]?.taskIdentifier, 1)
        XCTAssertEqual(other?.records["same"]?.localStatus, .downloading)
        let loaded = await store.loadForActivation(departing)
        let stopped = try XCTUnwrap(loaded)
        XCTAssertNil(stopped.records["same"]?.taskIdentifier)
        XCTAssertEqual(stopped.records["same"]?.localStatus, .paused)
    }

    /// The scope file as a JSON object, ready to be damaged.
    private func storeObject() throws -> [String: Any] {
        var state = DownloadStoreFile.empty
        state.records = ["good": record("good"), "bad": record("bad")]
        let data = try JSONEncoder().encode(state)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testAnUnreadableRecordIsSkippedAndTheRestKept() throws {
        var object = try storeObject()
        var records = try XCTUnwrap(object["records"] as? [String: Any])
        var bad = try XCTUnwrap(records["bad"] as? [String: Any])
        bad["format"] = nil
        records["bad"] = bad
        object["records"] = records

        let loaded = try JSONDecoder().decode(DownloadStoreFile.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(Array(loaded.records.keys), ["good"])
        XCTAssertEqual(loaded.records["good"], record("good"))
    }

    func testOtherDamageStillFailsTheWholeFile() throws {
        var object = try storeObject()
        object["subscriptions"] = nil
        XCTAssertThrowsError(try JSONDecoder().decode(DownloadStoreFile.self, from: JSONSerialization.data(withJSONObject: object)))
    }
}
