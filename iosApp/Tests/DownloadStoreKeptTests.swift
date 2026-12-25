// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
@testable import Vivid

/// A profile's saved downloads and unsent progress stay in its file while
/// profiles are switched and while the file can't be read.
///
/// Every test has its own manager, server ID and transfer session. Nothing
/// reads the active server or profile, and nothing goes to a server.
@MainActor
final class DownloadStoreKeptTests: XCTestCase {
    private typealias Disk = DownloadEngine.Disk

    /// The device's files, with reads a test can hold or make fail, and saves
    /// that can fail.
    private final class Reads: @unchecked Sendable {
        final class Hold: Sendable {
            private let arrived = DispatchSemaphore(value: 0)
            private let released = DispatchSemaphore(value: 0)

            func pause() {
                arrived.signal()
                _ = released.wait(timeout: .now() + 20)
            }

            func release() { released.signal() }

            func arrival() async -> Bool {
                await withCheckedContinuation { continuation in
                    DispatchQueue.global().async { [arrived] in
                        continuation.resume(returning: arrived.wait(timeout: .now() + 10) == .success)
                    }
                }
            }
        }

        private let lock = NSLock()
        private var holds: [(suffix: String, skipping: Int, hold: Hold)] = []
        private var unreadable: Set<String> = []
        private var isFull = false

        /// Holds the next read of a file whose path ends in `suffix`, after
        /// letting `skipping` of them through.
        func hold(_ suffix: String, skipping: Int = 0) -> Hold {
            let hold = Hold()
            lock.withLock { holds.append((suffix, skipping, hold)) }
            return hold
        }

        func setReadable(_ readable: Bool, _ url: URL) {
            lock.withLock {
                if readable { unreadable.remove(url.path) } else { unreadable.insert(url.path) }
            }
        }

        /// No save fits while the device is full.
        func setFull(_ full: Bool) { lock.withLock { isFull = full } }

        func write(_ data: Data, to url: URL) throws {
            if lock.withLock({ isFull }) { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
        }

        func read(_ url: URL) throws -> Data {
            let (hold, fails) = lock.withLock { () -> (Hold?, Bool) in
                let fails = unreadable.contains(url.path)
                guard let index = holds.firstIndex(where: { url.path.hasSuffix($0.suffix) }) else { return (nil, fails) }
                if holds[index].skipping > 0 {
                    holds[index].skipping -= 1
                    return (nil, fails)
                }
                return (holds.remove(at: index).hold, fails)
            }
            hold?.pause()
            if fails { throw CocoaError(.fileReadNoPermission) }
            return try Data(contentsOf: url)
        }
    }

    private let reads = Reads()
    private let server = UUID().uuidString
    private var viewer = DownloadScope(serverId: "", profileId: "")
    private var a: DownloadScope { DownloadScope(serverId: server, profileId: "a") }
    private var b: DownloadScope { DownloadScope(serverId: server, profileId: "b") }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: Disk.scopeDirectory(a).deletingLastPathComponent())
        try await super.tearDown()
    }

    // MARK: Fixtures

    private func makeManager() -> DownloadManager {
        DownloadManager(
            store: DownloadEngine.Store(writeData: { [reads] in try reads.write($0, to: $1) },
                                        readData: { [reads] in try reads.read($0) }),
            transfers: DownloadEngine.Transfers(configuration: .ephemeral),
            activeScope: { [unowned self] in viewer }
        )
    }

    /// A film with its video and manifest on the device.
    private func film(_ id: String, in scope: DownloadScope, duration: Double?) throws -> DownloadRecord {
        try Data([1]).write(to: Disk.file("media.mp4", scope: scope, downloadId: id))
        try Data("""
            {"downloadId":"\(id)","contentId":"\(id)","type":"movie","quality":"original","title":"Film",
             "mediaFileId":1,"durationSeconds":5400}
            """.utf8).write(to: Disk.file(Disk.manifestFileName, scope: scope, downloadId: id))
        return DownloadRecord(
            id: id, contentId: id, episodeId: nil, mediaFileId: 1, format: "original", serverStatus: "completed",
            localStatus: .completed, fileSize: 1, bytesDownloaded: 1, mediaFilename: "media.mp4",
            manifestFilename: Disk.manifestFileName, duration: duration,
            registeredAt: Date(timeIntervalSinceReferenceDate: 1_000)
        )
    }

    /// Saves films and one unsent viewing as the scope's file. Films from
    /// before the App Store update have no saved length.
    @discardableResult
    private func save(_ ids: [String], in scope: DownloadScope, duration: Double? = 5_400) throws -> Data {
        var state = DownloadStoreFile.empty
        for id in ids { state.records[id] = try film(id, in: scope, duration: duration) }
        state.recordOfflineProgress(mediaItemId: ids[0], position: 600, duration: 5_400, completed: false)
        return try write(state, to: scope)
    }

    @discardableResult
    private func write(_ state: DownloadStoreFile, to scope: DownloadScope) throws -> Data {
        let data = try JSONEncoder().encode(state)
        try data.write(to: Disk.storeFile(scope))
        return data
    }

    private func onDisk(_ scope: DownloadScope) throws -> DownloadStoreFile {
        try JSONDecoder().decode(DownloadStoreFile.self, from: Data(contentsOf: Disk.storeFile(scope)))
    }

    private func bytes(_ scope: DownloadScope) throws -> Data { try Data(contentsOf: Disk.storeFile(scope)) }

    private func capability() -> DownloadCapability {
        DownloadCapability(
            enabled: true, downloadAllowed: true, qualityPresets: ["original"], transcodeEnabled: false,
            transcodeUserAllowed: false, seasonDownload: false, seriesMonitoring: false, monitoringModes: []
        )
    }

    /// Every save asked for so far has finished.
    private func saves(of manager: DownloadManager) async {
        await withCheckedContinuation { continuation in
            manager.enqueueStoreChange { continuation.resume() }
        }
    }

    private func isCurrent(_ scope: DownloadScope, in manager: DownloadManager) async {
        for _ in 0..<2_000 where manager.currentScope != scope { try? await Task.sleep(for: .milliseconds(1)) }
        XCTAssertEqual(manager.currentScope, scope)
    }

    // MARK: Leaving a profile while its old downloads are filled in

    func testASwitchDuringTheUpgradeScanKeepsTheNextProfilesFile() async throws {
        try save(["a1", "a2"], in: a, duration: nil)
        let saved = try save(["b1"], in: b)
        let manager = makeManager()
        let lastManifest = reads.hold("/" + Disk.manifestFileName, skipping: 1)
        viewer = a
        let first = Task { await manager.activateScopeIfNeeded() }
        let scanning = await lastManifest.arrival()
        XCTAssertTrue(scanning)

        let loadOfB = reads.hold("/b/" + Disk.storeFileName)
        viewer = b
        let second = Task { await manager.activateScopeIfNeeded() }
        await isCurrent(b, in: manager)
        lastManifest.release()
        let activatedA = await first.value
        XCTAssertFalse(activatedA, "A was left before it finished")
        loadOfB.release()
        let activatedB = await second.value
        XCTAssertTrue(activatedB)
        await saves(of: manager)

        XCTAssertEqual(try bytes(b), saved)
        XCTAssertEqual(Array(manager.file.records.keys), ["b1"])
        XCTAssertEqual(manager.file.progressQueue.map(\.mediaItemId), ["b1"])
        XCTAssertEqual(Set(try onDisk(a).records.keys), ["a1", "a2"])
    }

    /// Back in the same profile, so a check of the profile alone passes.
    func testComingStraightBackDuringTheUpgradeScanKeepsTheFile() async throws {
        let saved = try save(["a1", "a2"], in: a, duration: nil)
        try save(["b1"], in: b)
        let manager = makeManager()
        let lastManifest = reads.hold("/" + Disk.manifestFileName, skipping: 1)
        viewer = a
        let first = Task { await manager.activateScopeIfNeeded() }
        let scanning = await lastManifest.arrival()
        XCTAssertTrue(scanning)

        let secondLoadOfA = reads.hold("/a/" + Disk.storeFileName)
        viewer = b
        let second = Task { await manager.activateScopeIfNeeded() }
        await isCurrent(b, in: manager)
        viewer = a
        let third = Task { await manager.activateScopeIfNeeded() }
        await isCurrent(a, in: manager)
        lastManifest.release()
        _ = await first.value
        // The new scan is held too: finishing it would save a good file over
        // whatever the interrupted one left.
        let newScan = reads.hold("/" + Disk.manifestFileName)
        secondLoadOfA.release()
        let scanningAgain = await newScan.arrival()
        XCTAssertTrue(scanningAgain)
        XCTAssertEqual(try bytes(a), saved)
        newScan.release()
        _ = await second.value
        let back = await third.value
        XCTAssertTrue(back)
        await saves(of: manager)

        let state = try onDisk(a)
        XCTAssertEqual(Set(state.records.keys), ["a1", "a2"])
        XCTAssertEqual(state.records.values.map(\.duration), [5_400, 5_400], "filled in this time")
        XCTAssertEqual(state.progressQueue.map(\.mediaItemId), ["a1"])
    }

    // MARK: Saves while a profile loads

    func testNothingIsSavedWhileAProfileLoads() async throws {
        let saved = try save(["b1"], in: b)
        let manager = makeManager()
        let load = reads.hold("/b/" + Disk.storeFileName)
        viewer = b
        let activation = Task { await manager.activateScopeIfNeeded() }
        let loading = await load.arrival()
        XCTAssertTrue(loading)

        manager.file.pendingServerDeletes = nil
        manager.persist()
        let checked = Task { try await manager.checkedSave(manager.file) }
        for _ in 0..<20 { await Task.yield() }
        load.release()
        _ = await activation.value
        let result = await checked.result
        XCTAssertThrowsError(try result.get(), "the snapshot must not go on as if it was saved")
        await saves(of: manager)

        XCTAssertEqual(try bytes(b), saved)
        XCTAssertEqual(Array(manager.file.records.keys), ["b1"])
    }

    func testAChangeAskedForWhileAProfileLoadsIsKept() async throws {
        try save(["b1"], in: b)
        let manager = makeManager()
        let load = reads.hold("/b/" + Disk.storeFileName)
        viewer = b
        let activation = Task { await manager.activateScopeIfNeeded() }
        let loading = await load.arrival()
        XCTAssertTrue(loading)
        let change = Task { await manager.changeState(of: b) { $0.progressCursor = "changed" } }
        for _ in 0..<20 { await Task.yield() }
        load.release()
        _ = await activation.value
        await change.value
        await saves(of: manager)

        XCTAssertEqual(manager.file.progressCursor, "changed")
        XCTAssertEqual(try onDisk(b).progressCursor, "changed")
        XCTAssertEqual(Array(try onDisk(b).records.keys), ["b1"])
    }

    /// A save still waiting its turn when the profile is left and opened
    /// again is in what's loaded.
    func testComingBackReadsWhatWasStillBeingSaved() async throws {
        try save(["a1"], in: a)
        let manager = makeManager()
        viewer = a
        _ = await manager.activateScopeIfNeeded()
        let (earlier, finish) = AsyncStream.makeStream(of: Void.self)
        manager.enqueueStoreChange { for await _ in earlier {} }
        manager.file.progressCursor = "unsaved"
        manager.persist()

        viewer = b
        let away = Task { await manager.activateScopeIfNeeded() }
        await isCurrent(b, in: manager)
        viewer = a
        let back = Task { await manager.activateScopeIfNeeded() }
        await isCurrent(a, in: manager)
        // Long enough for a read that doesn't wait to have finished.
        try await Task.sleep(for: .milliseconds(200))
        finish.finish()
        _ = await away.value
        _ = await back.value

        XCTAssertEqual(manager.file.progressCursor, "unsaved")
    }

    /// The final position of a download still open when the profile changed.
    func testAViewingThatEndsAfterASwitchIsSavedToItsOwnProfile() async throws {
        try save(["a1"], in: a)
        let saved = try save(["b1"], in: b)
        let manager = makeManager()
        viewer = a
        _ = await manager.activateScopeIfNeeded()
        viewer = b
        _ = await manager.activateScopeIfNeeded()
        manager.recordOfflineProgress(mediaItemId: "a1", position: 1_200, duration: 5_400, completed: false, scope: a)
        for _ in 0..<1_000 where try onDisk(a).progressQueue.first?.position != 1_200 {
            try await Task.sleep(for: .milliseconds(2))
        }

        XCTAssertEqual(try onDisk(a).progressQueue.map(\.position), [1_200])
        XCTAssertEqual(try onDisk(a).localProgress["a1"]?.position, 1_200)
        XCTAssertNil(manager.file.localProgress["a1"])
        XCTAssertEqual(try bytes(b), saved)
    }

    /// A viewing that waited for its file is dated when it was watched, which
    /// a server compares with viewings elsewhere, and can't undo a later one.
    func testAViewingThatWaitedKeepsItsTimeAndItsPlaceInOrder() {
        let watched = Date(timeIntervalSinceReferenceDate: 5_000)
        var state = DownloadStoreFile.empty
        func record(_ position: Double, _ offset: Double, finished: Bool = false) {
            state.recordOfflineProgress(mediaItemId: "a1", position: position, duration: 5_400, completed: finished,
                                        watchedAt: watched.addingTimeInterval(offset))
        }
        record(1_010, 10)
        XCTAssertEqual(state.progressQueue.map(\.updatedAt), [watched.addingTimeInterval(10)])
        XCTAssertEqual(state.localProgress["a1"]?.updatedAt, watched.addingTimeInterval(10))
        record(1_000, 0)
        XCTAssertEqual(state.progressQueue.map(\.position), [1_010])
        XCTAssertEqual(state.localProgress["a1"]?.position, 1_010)
        record(5_400, 5, finished: true)
        XCTAssertEqual(state.localProgress["a1"]?.completed, true, "a finish always counts")
        // The later stop keeps its place, and now owes the server the watch.
        XCTAssertEqual(state.localProgress["a1"]?.position, 1_010)
        XCTAssertEqual(state.localProgress["a1"]?.updatedAt, watched.addingTimeInterval(10))
        XCTAssertEqual(state.progressQueue.map(\.position), [1_010])
        XCTAssertEqual(state.progressQueue.map(\.updatedAt), [watched.addingTimeInterval(10)])
        XCTAssertEqual(DownloadEngine.ProgressRules.watchedWrites(state.progressQueue, local: [:]), ["a1"])
    }

    /// The later stop was being sent when the finish arrived.
    func testALateFinishOutlivesASyncOfTheLaterStop() {
        let watched = Date(timeIntervalSinceReferenceDate: 5_000)
        var state = DownloadStoreFile.empty
        state.recordOfflineProgress(mediaItemId: "a1", position: 1_010, duration: 5_400, completed: false,
                                    watchedAt: watched.addingTimeInterval(10))
        let sent = state.progressQueue
        state.recordOfflineProgress(mediaItemId: "a1", position: 5_400, duration: 5_400, completed: true, watchedAt: watched)
        let left = DownloadEngine.ProgressRules.queueAfterFlush(
            state.progressQueue, sent: sent, results: ["a1": SyncProgressResult(mediaItemId: "a1", status: "ok", error: nil)],
            watchedFailed: [], completed: [], retryLimit: 4
        )
        XCTAssertEqual(DownloadEngine.ProgressRules.watchedWrites(left, local: [:]), ["a1"])
    }

    // MARK: A server that answers 404 while it's away

    /// A proxy answers 404 for everything while the server behind it is
    /// stopped.
    func testA404KeepsDownloadsOnOnceTheServerHasAllowedThem() async throws {
        try save(["a1"], in: a)
        let manager = makeManager()
        viewer = a
        _ = await manager.activateScopeIfNeeded()
        manager.takeDownloadCheck(.success(capability()))
        for status in [404, 501] {
            manager.takeDownloadCheck(.failure(HTTPError.http(statusCode: status, body: nil)))
            XCTAssertTrue(manager.downloadsEnabled, "\(status)")
            XCTAssertTrue(manager.isDownloaded(contentId: "a1"), "\(status)")
            XCTAssertTrue(manager.serverLostDownloads, "deletes, waiting episodes and the queue wait for the server")
        }
        await saves(of: manager)
        XCTAssertEqual(try onDisk(a).capability, capability(), "still on after a relaunch")

        manager.takeDownloadCheck(.success(capability()))
        XCTAssertFalse(manager.serverLostDownloads)
    }

    func testAServersOwnRefusalStillTurnsDownloadsOff() async throws {
        try save(["a1"], in: a)
        let manager = makeManager()
        viewer = a
        _ = await manager.activateScopeIfNeeded()
        manager.takeDownloadCheck(.failure(HTTPError.http(statusCode: 404, body: nil)))
        XCTAssertTrue(manager.downloadsOffForAccount, "a server that never offered downloads")
        XCTAssertFalse(manager.serverLostDownloads)

        manager.takeDownloadCheck(.success(capability()))
        XCTAssertTrue(manager.downloadsEnabled)
        let refusal = DownloadCapability(
            enabled: true, downloadAllowed: false, qualityPresets: [], transcodeEnabled: false,
            transcodeUserAllowed: false, seasonDownload: false, seriesMonitoring: false, monitoringModes: []
        )
        manager.takeDownloadCheck(.success(refusal))
        XCTAssertTrue(manager.downloadsOffForAccount)
        XCTAssertEqual(manager.capability, refusal)
    }

    // MARK: A file that can't be read

    func testAFailedReadIsNeverSavedOverAndIsTriedAgain() async throws {
        let saved = try save(["a1", "a2"], in: a)
        reads.setReadable(false, Disk.storeFile(a))
        let manager = makeManager()
        viewer = a
        let opened = await manager.activateScopeIfNeeded()
        XCTAssertFalse(opened)
        XCTAssertNil(manager.loadedScope)
        XCTAssertTrue(manager.hasFailedCheck, "the Downloads page offers Try Again")

        // What a capability check alone does.
        manager.file.capability = capability()
        manager.persist()
        await saves(of: manager)
        XCTAssertEqual(try bytes(a), saved)

        reads.setReadable(true, Disk.storeFile(a))
        let reopened = await manager.activateScopeIfNeeded()
        XCTAssertTrue(reopened)
        XCTAssertFalse(manager.hasFailedCheck)
        XCTAssertEqual(Set(manager.file.records.keys), ["a1", "a2"])
        XCTAssertEqual(manager.file.progressQueue.map(\.mediaItemId), ["a1"])
    }

    func testADamagedFileIsKeptAsItIs() async throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: save(["a1"], in: a)) as? [String: Any])
        object["subscriptions"] = nil
        let damaged = try JSONSerialization.data(withJSONObject: object)
        try damaged.write(to: Disk.storeFile(a))
        let manager = makeManager()
        viewer = a
        for _ in 0..<2 {
            let opened = await manager.activateScopeIfNeeded()
            XCTAssertFalse(opened)
            manager.file.capability = capability()
            manager.persist()
            await manager.changeState(of: a) { $0.progressCursor = "changed" }
        }
        await saves(of: manager)
        XCTAssertEqual(try bytes(a), damaged)
    }

    func testAProfileWithNoFileStartsEmptyAndSaves() async throws {
        let manager = makeManager()
        viewer = a
        let opened = await manager.activateScopeIfNeeded()
        XCTAssertTrue(opened)
        XCTAssertFalse(manager.hasFailedCheck)
        manager.file.capability = capability()
        manager.persist()
        await saves(of: manager)
        XCTAssertEqual(try onDisk(a).capability, capability())
    }

    func testAChangeToAnotherProfilesUnreadableFileWaitsForIt() async throws {
        try save(["a1"], in: a)
        let saved = try save(["b1"], in: b)
        reads.setReadable(false, Disk.storeFile(b))
        let manager = makeManager()
        viewer = a
        _ = await manager.activateScopeIfNeeded()
        await manager.changeState(of: b) { $0.progressCursor = "first" }
        await manager.changeState(of: b) { $0.progressCursor? += ", second" }
        await saves(of: manager)
        XCTAssertEqual(try bytes(b), saved)

        reads.setReadable(true, Disk.storeFile(b))
        viewer = b
        _ = await manager.activateScopeIfNeeded()
        await saves(of: manager)
        XCTAssertEqual(manager.file.progressCursor, "first, second")
        XCTAssertEqual(try onDisk(b).progressCursor, "first, second")
        XCTAssertEqual(Array(try onDisk(b).records.keys), ["b1"])
        XCTAssertEqual(try onDisk(b).progressQueue.map(\.mediaItemId), ["b1"])
    }

    /// One change waits for an unreadable file, the next meets a full device,
    /// and both are still made, once each and in order, when there's room.
    func testChangesWaitForASaveThatSucceeds() async throws {
        try save(["a1"], in: a)
        let saved = try save(["b1"], in: b)
        reads.setReadable(false, Disk.storeFile(b))
        let manager = makeManager()
        viewer = a
        _ = await manager.activateScopeIfNeeded()
        await manager.changeState(of: b) { $0.progressCursor = ($0.progressCursor ?? "") + "1" }
        await saves(of: manager)
        reads.setReadable(true, Disk.storeFile(b))
        reads.setFull(true)
        await manager.changeState(of: b) { $0.progressCursor = ($0.progressCursor ?? "") + "2" }
        await saves(of: manager)
        XCTAssertEqual(try bytes(b), saved)

        reads.setFull(false)
        await manager.changeState(of: b) { $0.progressCursor = ($0.progressCursor ?? "") + "3" }
        await saves(of: manager)
        XCTAssertEqual(try onDisk(b).progressCursor, "123")
        viewer = b
        _ = await manager.activateScopeIfNeeded()
        XCTAssertEqual(manager.file.progressCursor, "123")
    }

    /// The device is still full when the profile is opened: its list has the
    /// change at once, and leaving before a save fits doesn't lose it.
    func testAChangeSurvivesOpeningItsProfileOnAFullDevice() async throws {
        try save(["a1"], in: a)
        try save(["b1"], in: b)
        let manager = makeManager()
        viewer = a
        _ = await manager.activateScopeIfNeeded()
        reads.setFull(true)
        await manager.changeState(of: b) { $0.progressCursor = ($0.progressCursor ?? "") + "1" }
        for _ in 0..<2 {
            viewer = b
            _ = await manager.activateScopeIfNeeded()
            manager.persist()
            await saves(of: manager)
            XCTAssertEqual(manager.file.progressCursor, "1")
            viewer = a
            _ = await manager.activateScopeIfNeeded()
        }
        XCTAssertNil(try onDisk(b).progressCursor)

        // Once either kind of save fits, opening it again doesn't repeat it.
        for (checked, expected) in [(false, "1"), (true, "11")] {
            if checked { await manager.changeState(of: b) { $0.progressCursor = ($0.progressCursor ?? "") + "1" } }
            viewer = b
            _ = await manager.activateScopeIfNeeded()
            await saves(of: manager)
            reads.setFull(false)
            if checked { try await manager.checkedSave(manager.file) } else { manager.persist() }
            await saves(of: manager)
            XCTAssertEqual(try onDisk(b).progressCursor, expected)
            viewer = a
            _ = await manager.activateScopeIfNeeded()
            viewer = b
            _ = await manager.activateScopeIfNeeded()
            XCTAssertEqual(manager.file.progressCursor, expected)
            viewer = a
            _ = await manager.activateScopeIfNeeded()
            await saves(of: manager)
            reads.setFull(true)
        }
    }

    /// The transfer finishes for a profile that isn't open, whose file can't
    /// be read at that moment.
    func testAFinishedTransferWaitsForItsProfilesFile() async throws {
        try save(["b1"], in: b)
        var state = DownloadStoreFile.empty
        var running = try film("a1", in: a, duration: 5_400)
        running.localStatus = .downloading
        running.mediaFilename = nil
        running.taskIdentifier = 7
        state.records["a1"] = running
        Disk.remove(Disk.file("media.mp4", scope: a, downloadId: "a1"))
        let saved = try write(state, to: a)
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: staged) }
        try Data([1, 2, 3]).write(to: staged)

        reads.setReadable(false, Disk.storeFile(a))
        let manager = makeManager()
        viewer = b
        _ = await manager.activateScopeIfNeeded()
        manager.redeliver(.finished(
            task: 7, staged: staged, status: 200,
            tag: DownloadTaskTag(serverId: a.serverId, profileId: a.profileId, recordId: "a1")
        ))
        await saves(of: manager)
        XCTAssertEqual(try bytes(a), saved)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.path), "the video isn't thrown away")

        reads.setReadable(true, Disk.storeFile(a))
        _ = await manager.activateScopeIfNeeded()
        await saves(of: manager)
        let finished = try XCTUnwrap(onDisk(a).records["a1"])
        XCTAssertEqual(finished.localStatus, .completed)
        XCTAssertNil(finished.taskIdentifier)
        XCTAssertEqual(try Data(contentsOf: Disk.file("media.mp4", scope: a, downloadId: "a1")), Data([1, 2, 3]))
    }

    func testVideosAnEarlierLaunchLeftStagedAreDeleted() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let staged = folder.appendingPathComponent("task-7.bin"), other = folder.appendingPathComponent("7.keep")
        for file in [staged, other] { try Data([1]).write(to: file) }
        Disk.clearStaging(folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    func testSigningOutWithAnUnreadableFileKeepsItAndPausesItLater() async throws {
        var state = DownloadStoreFile.empty
        state.records["done"] = try film("done", in: a, duration: 5_400)
        var running = try film("running", in: a, duration: 5_400)
        running.localStatus = .downloading
        running.mediaFilename = nil
        running.taskIdentifier = 7
        state.records["running"] = running
        let saved = try write(state, to: a)
        reads.setReadable(false, Disk.storeFile(a))
        let manager = makeManager()
        viewer = a
        _ = await manager.activateScopeIfNeeded()
        await manager.clearForSignOut(scope: a)
        XCTAssertEqual(try bytes(a), saved)

        reads.setReadable(true, Disk.storeFile(a))
        let store = DownloadEngine.Store(readData: { [reads] in try reads.read($0) })
        let loaded = await store.loadForActivation(a)
        XCTAssertEqual(loaded?.records["done"], state.records["done"])
        XCTAssertEqual(loaded?.records["running"]?.localStatus, .paused)
        XCTAssertNil(loaded?.records["running"]?.taskIdentifier)
    }
}
