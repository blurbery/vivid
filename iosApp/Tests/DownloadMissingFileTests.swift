// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A finished download whose video is gone from the device fails and waits
/// for Retry. One that only can't be read right now stays Downloaded.
///
/// Every test has its own folder and records. Nothing reads the downloads
/// store, the active server or the connection monitor.
@MainActor
final class DownloadMissingFileTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-download-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: store)
    }

    override func tearDown() async throws {
        try? permissions(0o755, on: folder)
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    // MARK: Fixtures

    private var store: URL { folder.appendingPathComponent(DownloadEngine.Disk.storeFileName) }

    private func video(_ id: String) -> URL {
        folder.appendingPathComponent(id, isDirectory: true).appendingPathComponent("media.mp4")
    }

    private func save(_ id: String) throws {
        try FileManager.default.createDirectory(at: video(id).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: video(id))
    }

    private func permissions(_ mode: Int, on url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    private func record(_ id: String, status: LocalDownloadStatus = .completed, media: String? = "media.mp4",
                        content: String? = nil) -> DownloadRecord {
        DownloadRecord(
            id: id, contentId: content ?? id, episodeId: nil, mediaFileId: 1, format: "original",
            serverStatus: "completed", localStatus: status, fileSize: 100, bytesDownloaded: 100, mediaFilename: media,
            manifestFilename: "manifest.json", posterFilename: "poster.jpg", title: "Film", type: "movie",
            registeredAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func state(_ records: [DownloadRecord]) -> DownloadStoreFile {
        var state = DownloadStoreFile.empty
        for record in records { state.records[record.id] = record }
        return state
    }

    /// The scan off the main actor, then its result as the manager takes it.
    private func scan(_ state: DownloadStoreFile) -> DownloadStoreFile {
        let missing = DownloadEngine.Disk.missingMedia(state.savedVideos, in: folder)
        return state.markingMissingMedia(missing) { DownloadEngine.Disk.missingMedia($0, in: self.folder) } ?? state
    }

    // MARK: Gone

    func testADownloadWhoseVideoIsGoneFailsAndRetryFetchesItAgain() throws {
        try save("here")
        try save("gone")
        try FileManager.default.removeItem(at: video("gone"))
        var before = state([record("here"), record("gone"), record("folder-gone"), record("kept", status: .revoked)])
        before.localProgress["gone"] = SavedProgress(position: 90, duration: 100, completed: false, updatedAt: Date())

        var after = scan(before)
        XCTAssertEqual(after.records.count, 4, "no record is deleted")
        XCTAssertEqual(after.records["here"], before.records["here"])
        for id in ["gone", "folder-gone", "kept"] {
            let record = try XCTUnwrap(after.records[id])
            XCTAssertEqual(record.localStatus, .failed, id)
            XCTAssertFalse(record.isPlayableOffline, id)
            XCTAssertEqual(record.title, "Film")
            XCTAssertEqual(record.posterFilename, "poster.jpg")
        }
        XCTAssertEqual(DownloadEngine.Shelf.onDevice(Array(after.records.values)).map(\.id), ["here"])
        XCTAssertEqual(after.localProgress["gone"]?.position, 90)

        // The server's own row says completed, and doesn't start it again.
        after.records["gone"]?.follow(serverStatus: "completed")
        XCTAssertEqual(after.records["gone"]?.localStatus, .failed)
        after = try JSONDecoder().decode(DownloadStoreFile.self, from: JSONEncoder().encode(after))
        XCTAssertEqual(after.records["gone"]?.localStatus, .failed, "still failed after a relaunch")
        XCTAssertTrue(after.retryFailed(recordId: "gone"))
        XCTAssertEqual(after.records["gone"]?.localStatus, .queued)
        XCTAssertEqual(after.records["gone"]?.bytesDownloaded, 0)
        XCTAssertEqual(DownloadManager.restartStatus("completed", hasMedia: after.records["gone"]?.mediaFilename != nil), .queued)
    }

    /// Retry skips every subtitle that has a saved name.
    func testSubtitleFilesGoneWithTheVideoAreFetchedAgain() throws {
        let names = ["/first": "subtitle-0.srt", "/second": "subtitle-1.srt"]
        try save("here")
        try save("gone")
        try FileManager.default.removeItem(at: video("gone"))
        try Data([1]).write(to: video("gone").deletingLastPathComponent().appendingPathComponent("subtitle-0.srt"))
        let records = ["here", "gone", "folder-gone"].map { id -> DownloadRecord in
            var saved = record(id)
            saved.subtitleFilenames = names
            saved.subtitlesChecked = true
            return saved
        }

        let after = scan(state(records)).records
        XCTAssertEqual(after["gone"]?.subtitleFilenames, ["/first": "subtitle-0.srt"], "the one still there is kept")
        XCTAssertEqual(after["folder-gone"]?.subtitleFilenames, [:])
        XCTAssertNil(after["gone"]?.subtitlesChecked, "a fetch that fails is tried again later")
        XCTAssertEqual(after["here"], records[0], "a download with its video is left alone")
    }

    func testTheServersRowNeitherRenamesNorStartsAMissingDownload() {
        var lost = record("film")
        lost.mediaWentMissing()
        lost.follow(serverStatus: "failed")
        XCTAssertEqual(lost.lastError, DownloadRecord.missingMedia, "a title page still passes it over")
        lost.startOver(as: .queued)
        XCTAssertEqual(lost.localStatus, .failed, "a newer revision waits for Retry too")
        XCTAssertEqual(lost.lastError, DownloadRecord.missingMedia)

        // Other downloads follow the server as before.
        var finished = record("finished")
        finished.follow(serverStatus: "failed")
        XCTAssertEqual(finished.localStatus, .completed)
        var moving = record("moving", status: .preparing, media: nil)
        moving.follow(serverStatus: "failed")
        XCTAssertEqual(moving.localStatus, .failed)
        XCTAssertEqual(moving.lastError, "server_failed")
        moving.startOver(as: .queued)
        XCTAssertEqual(moving.localStatus, .queued)
        XCTAssertNil(moving.lastError)
    }

    // MARK: Only out of reach

    func testAVideoThatCantBeOpenedIsNotMissing() throws {
        try save("film")
        try permissions(0, on: video("film"))
        XCTAssertEqual(scan(state([record("film")])).records["film"]?.localStatus, .completed)
    }

    func testAFolderThatCantBeOpenedSaysNothing() throws {
        try save("film")
        try permissions(0, on: folder)
        XCTAssertEqual(scan(state([record("film"), record("other")])).records.values.map(\.localStatus), [.completed, .completed])
    }

    func testNothingIsMissingWhileTheStoreCantBeRead() throws {
        try permissions(0, on: store)
        XCTAssertEqual(scan(state([record("film")])).records["film"]?.localStatus, .completed, "still locked")
        try FileManager.default.removeItem(at: store)
        XCTAssertEqual(scan(state([record("film")])).records["film"]?.localStatus, .completed, "not this profile's folder")
    }

    func testOnlyFinishedDownloadsAreLookedFor() {
        let state = state([
            record("moving", status: .downloading, media: nil), record("waiting", status: .queued),
            record("failed", status: .failed, media: nil),
        ])
        XCTAssertTrue(state.savedVideos.isEmpty)
        XCTAssertEqual(scan(state).records, state.records)
    }

    /// What the scan found can be out of date by the time it's used.
    func testADownloadReplacedOrBackSinceTheScanStays() throws {
        let missing = DownloadEngine.Disk.missingMedia(["back": "media.mp4", "again": "media.mp4", "deleted": "media.mp4"], in: folder)
        XCTAssertEqual(missing.count, 3)
        try save("back")
        let now = state([record("back"), record("again", status: .downloading, media: nil)])
        XCTAssertNil(now.markingMissingMedia(missing) { DownloadEngine.Disk.missingMedia($0, in: self.folder) })
    }

    // MARK: Another copy of the title

    func testATitlePageStillPlaysItsOtherCopy() {
        var lost = record("lost", content: "film")
        lost.mediaWentMissing()
        let other = record("other", content: "film")
        let scope = DownloadScope(serverId: "server", profileId: "profile")
        func pageCopy(_ records: [DownloadRecord]) -> String? {
            DownloadedCopies(
                isServerReachable: { false }, isServerStillAway: { true }, activeScope: { scope },
                loadedScope: { scope }, load: {}, isLocked: { false }, records: { records }, hasFiles: { _ in true },
                savedProgress: { _ in nil }, lastWatchedVersion: { _ in nil }, rememberVersion: { _, _, _ in },
                hasUnsentViewing: { _ in false }
            ).titlePageCopy(of: "film")?.id
        }
        XCTAssertEqual(pageCopy([lost, other]), "other")
        // Retry puts it back in the queue, and the server can then refuse it.
        var asked = state([lost])
        XCTAssertTrue(asked.retryFailed(recordId: "lost"))
        XCTAssertEqual(asked.records["lost"].map { pageCopy([$0, other]) }, "other")
        asked.records["lost"]?.markRevoked()
        XCTAssertEqual(asked.records["lost"].map { pageCopy([$0, other]) }, "other")
        XCTAssertNil(pageCopy([lost]))
    }
}
