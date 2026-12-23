// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Downloads whose saved state and files could part ways: one Silo refused
/// with a 409 before its file arrived, and a watched one deleted while a
/// player had it open.
@MainActor
final class DownloadStateRecoveryTests: XCTestCase {
    // MARK: Fixtures

    private func record(_ id: String, status: LocalDownloadStatus, media: String? = "media.mp4",
                        series: String? = nil) -> DownloadRecord {
        DownloadRecord(
            id: id, contentId: series ?? id, episodeId: series == nil ? nil : "\(id)-leaf", mediaFileId: 1,
            format: "2mbps", serverStatus: "ready", localStatus: status, fileSize: 100, bytesDownloaded: 100,
            mediaFilename: media, type: series == nil ? "movie" : "episode", seriesId: series,
            registeredAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func row(_ status: String) throws -> ServerDownloadRow {
        try JSONDecoder().decode(ServerDownloadRow.self, from: Data("""
            {"id":"d1","contentId":"c1","mediaFileId":1,"status":"\(status)","quality":"2mbps","revision":1}
            """.utf8))
    }

    private func reloaded(_ records: [DownloadRecord]) throws -> DownloadStoreFile {
        var state = DownloadStoreFile.empty
        for record in records { state.records[record.id] = record }
        return try JSONDecoder().decode(DownloadStoreFile.self, from: JSONEncoder().encode(state))
    }

    // MARK: What counts as downloaded

    func testOnlyADownloadWithItsFileIsOnTheDevice() {
        let onDevice = DownloadEngine.Shelf.onDevice([
            record("done", status: .completed),
            record("kept", status: .revoked),
            record("empty", status: .revoked, media: nil),
            record("moving", status: .downloading, media: nil),
        ])
        XCTAssertEqual(Set(onDevice.map(\.id)), ["done", "kept"])
    }

    func testARevokedRowWithNoFileStartsAsFailed() {
        XCTAssertEqual(DownloadManager.initialStatus("revoked"), .failed)
        XCTAssertEqual(DownloadManager.initialStatus("revoked", hasMedia: true), .revoked)
    }

    func testARevocationKeepsAPlayableCopyAndFailsAnUnfinishedOne() {
        var kept = record("kept", status: .completed)
        kept.markRevoked()
        XCTAssertEqual(kept.localStatus, .revoked)
        XCTAssertTrue(kept.isPlayableOffline)

        var unfinished = record("unfinished", status: .downloading, media: nil)
        unfinished.markRevoked()
        XCTAssertEqual(unfinished.localStatus, .failed)
        XCTAssertEqual(unfinished.lastError, "revoked")
    }

    // MARK: Rows saved by earlier versions

    func testASavedRevocationWithNoFileReopensAsFailed() throws {
        let kept = record("kept", status: .revoked)
        let state = try reloaded([kept, record("empty", status: .revoked, media: nil)])
        XCTAssertEqual(state.records["empty"]?.localStatus, .failed, "It shows with Retry, not as downloaded")
        XCTAssertEqual(state.records["kept"], kept, "A revoked copy with its file is left as it was")
    }

    func testAReopenedDownloadFollowsTheServersState() throws {
        let saved = try XCTUnwrap(reloaded([record("empty", status: .revoked, media: nil)]).records["empty"])
        func settled(_ status: String) -> DownloadRecord {
            var record = saved
            record.settleUncheckedConflict(serverStatus: status)
            return record
        }
        for status in ["ready", "downloading", "completed"] {
            XCTAssertEqual(settled(status).localStatus, .queued, status)
        }
        XCTAssertEqual(settled("preparing").localStatus, .preparing)
        var running = saved
        running.taskIdentifier = 7
        running.settleUncheckedConflict(serverStatus: "downloading")
        XCTAssertEqual(running.localStatus, .downloading, "A transfer still running isn't started twice")
        XCTAssertEqual(settled("revoked").localStatus, .failed)
        XCTAssertEqual(settled("revoked").lastError, "revoked")
    }

    func testOtherFailuresAreNotRestarted() {
        for reason in ["revoked", "http_409", "not_found"] {
            var failed = record("failed", status: .failed, media: nil)
            failed.lastError = reason
            failed.settleUncheckedConflict(serverStatus: "ready")
            XCTAssertEqual(failed.localStatus, .failed, reason)
        }
    }

    // MARK: Answering a 409

    private func answer(_ first: String?, then second: Result<String, Error>? = nil) async throws
        -> (DownloadEngine.ConflictAnswer, asked: Int) {
        var asked = 0
        let firstRow = try first.map { try self.row($0) }
        let answer = try await DownloadManager.conflictAnswer(
            readRow: { firstRow },
            prepareAgain: { current in
                asked += 1
                guard let second else { return current }
                return try self.row(second.get())
            }
        )
        return (answer, asked)
    }

    func testASettledRowIsNotPreparedAgain() async throws {
        let cases: [(String?, DownloadEngine.ConflictAnswer)] = [
            ("revoked", .revoked), ("preparing", .preparing(try row("preparing"))),
            ("failed", .failed("server_failed")), (nil, .failed("removed_on_server")),
        ]
        for (status, expected) in cases {
            let result = try await answer(status)
            XCTAssertEqual(result.0, expected)
            XCTAssertEqual(result.asked, 0, status ?? "missing")
        }
    }

    func testAnExpiredFileIsPreparedAgainOnce() async throws {
        // Silo leaves the row as it was after cleaning up its file.
        for status in ["ready", "downloading", "completed"] {
            let result = try await answer(status, then: .success("preparing"))
            XCTAssertEqual(result.0, .preparing(try row("preparing")), status)
            XCTAssertEqual(result.asked, 1, status)
        }
    }

    func testAFileStillOnTheServerIsFetchedAgain() async throws {
        let result = try await answer("ready")
        XCTAssertEqual(result.0, .ready(try row("ready")))
    }

    func testAnOlderServerIsAskedForTheFileAgain() async throws {
        for code in [404, 405] {
            let result = try await answer("ready", then: .failure(HTTPError.http(statusCode: code, body: nil)))
            XCTAssertEqual(result.0, .ready(try row("ready")), "\(code)")
        }
    }

    func testABusyServerGivesNoAnswer() async throws {
        do {
            _ = try await answer("ready", then: .failure(HTTPError.http(statusCode: 429, body: nil)))
            XCTFail("A refusal is not an answer, so the caller waits and tries again")
        } catch let error as HTTPError {
            XCTAssertEqual(error.statusCode, 429)
        }
    }

    // MARK: Delete Watched Episodes on Silo

    private func watchedState(mode: String = MonitoringRule.everySeason.rawValue,
                              deleteWatched: Bool = true) -> DownloadStoreFile {
        var state = DownloadStoreFile.empty
        for id in ["first", "second", "unwatched"] {
            state.records[id] = record(id, status: .completed, series: "show")
        }
        for id in ["first", "second"] {
            state.localProgress["\(id)-leaf"] = SavedProgress(position: 0, duration: 10, completed: true, updatedAt: Date())
        }
        state.subscriptions = [MonitoredSeries(
            id: "rule", seriesId: "show", seriesTitle: nil, mode: mode, targetSeason: nil, seasonNumbers: nil,
            deleteWatched: deleteWatched, maxStorageBytes: 0, active: true
        )]
        return state
    }

    func testAnOpenEpisodeWaitsForItsPlayer() {
        typealias Rules = DownloadEngine.MonitoringRules
        let held = Rules.watchedToDelete(in: watchedState(), held: ["first"])
        XCTAssertEqual(held.ids, ["second"])
        XCTAssertTrue(held.deferred, "It's judged again once the player lets go")

        let released = Rules.watchedToDelete(in: watchedState(), held: [])
        XCTAssertEqual(released.ids, ["first", "second"], "Nothing is kept for ever")
        XCTAssertFalse(released.deferred)

        XCTAssertFalse(Rules.watchedToDelete(in: watchedState(), held: ["unwatched"]).deferred)
    }

    func testOnlySiloSubscriptionsThatAskDeleteAnything() {
        typealias Rules = DownloadEngine.MonitoringRules
        XCTAssertEqual(Rules.watchedToDelete(in: watchedState(deleteWatched: false), held: []).ids, [])
        let deviceRule = watchedState(mode: MonitoringRule.nextUnwatched.rawValue)
        XCTAssertEqual(Rules.watchedToDelete(in: deviceRule, held: []).ids, [])
    }

    func testADeferredDeletionNeedsTheSameServerAndProfile() {
        typealias Check = DownloadEngine.ScopeCheck
        let loaded = DownloadScope(serverId: "server", profileId: "a")
        XCTAssertTrue(Check.allowsDeferredDeletion(loaded: loaded, active: loaded))
        XCTAssertFalse(Check.allowsDeferredDeletion(loaded: loaded, active: DownloadScope(serverId: "server", profileId: "b")))
        XCTAssertFalse(Check.allowsDeferredDeletion(loaded: loaded, active: nil))
        XCTAssertFalse(Check.allowsDeferredDeletion(loaded: nil, active: nil), "Its records are still being read")
    }
}
