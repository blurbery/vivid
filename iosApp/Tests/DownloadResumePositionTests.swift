// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
@testable import Vivid

/// Where a title page's own Play starts a downloaded copy while an offline
/// viewing is still waiting to sync, and the page shows the server's position.
///
/// Every test has its own records and progress. Nothing reads the downloads
/// store, the active server or the connection monitor.
@MainActor
final class DownloadResumePositionTests: XCTestCase {
    /// What the page starts: straight from the copy with the server away, or
    /// through Play Downloaded when it answers.
    private struct Start {
        let player: AppRouter.PlayerPresentation
        /// The position the player opens at, as the offline builder reads it.
        let position: Double
    }

    private let duration = 6_000.0

    private func copies(isReachable: Bool, saved: Double?, isUnsent: Bool, state: DownloadStoreFile? = nil,
                        registeredAt: Date = Date(timeIntervalSince1970: 0), replacedAt: Date? = nil,
                        copyDuration: Double? = 6_000) -> DownloadedCopies {
        let scope = DownloadScope(serverId: "server", profileId: "profile")
        let record = DownloadRecord(
            id: "copy", contentId: "film", episodeId: nil, mediaFileId: 42, format: "original", serverStatus: "ready",
            localStatus: .completed, fileSize: 100, bytesDownloaded: 100, mediaFilename: "media.mp4",
            manifestFilename: "manifest.json", type: "movie", duration: copyDuration,
            registeredAt: registeredAt,
            replacedAt: replacedAt
        )
        let progress = saved.map {
            SavedProgress(position: $0, duration: duration, completed: false, updatedAt: Date(timeIntervalSince1970: 1_000))
        }
        return DownloadedCopies(
            isServerReachable: { isReachable }, isServerStillAway: { !isReachable }, activeScope: { scope },
            loadedScope: { scope }, load: {}, isLocked: { false }, records: { [record] }, hasFiles: { _ in true },
            savedProgress: { $0 == "film" ? progress : nil }, lastWatchedVersion: { _ in nil },
            rememberVersion: { _, _, _ in },
            hasUnsentViewing: { id in state?.progressQueue.contains { $0.mediaItemId == id } ?? (isUnsent && id == "film") },
            hasUnsentPosition: { state?.hasUnsentPosition(for: $0) ?? (isUnsent && $0 == "film") }
        )
    }

    /// `syncsWhileAsking` sends the offline viewing between Play and the
    /// answer to the page's question.
    private func play(page: Double, saved: Double?, isUnsent: Bool, isReachable: Bool, fromBeginning: Bool = false,
                      syncsWhileAsking: Bool = false, state: DownloadStoreFile? = nil,
                      registeredAt: Date = Date(timeIntervalSince1970: 0), replacedAt: Date? = nil,
                      copyDuration: Double? = 6_000, cuts: String = "null", memory: EditionMemory? = nil,
                      playedFile: Int? = nil) throws -> Start {
        let lastFile = playedFile.map { #","lastFileId":\#($0)"# } ?? ""
        let json = #"{"contentId":"film","type":"movie","title":"Film","versions":\#(cuts),"userData":{"played":false,"isInProgress":true,"positionSeconds":\#(page),"durationSeconds":\#(duration)\#(lastFile)}}"#
        let detail = try JSONDecoder().decode(ItemDetail.self, from: Data(json.utf8))
        let session = MobileDetailSession(model: ItemDetailViewModel())
        if let memory { session.editionMemory = memory }
        session.copies = copies(isReachable: isReachable, saved: saved, isUnsent: isUnsent, state: state,
                                registeredAt: registeredAt, replacedAt: replacedAt, copyDuration: copyDuration)
        let router = AppRouter()
        session.playMovie(contentId: "film", detail: detail, fromBeginning: fromBeginning, router: router)
        if isReachable {
            XCTAssertNil(router.presentedPlayer, "the page asks first")
            if syncsWhileAsking { session.copies = copies(isReachable: true, saved: saved, isUnsent: false) }
            let choice = try XCTUnwrap(session.pendingOffline)
            if memory == nil {
                XCTAssertEqual(choice.request.resumePosition, fromBeginning ? nil : page, "streaming keeps the server's")
            }
            session.playOffline(choice, router: router)
        }
        let player = try XCTUnwrap(router.presentedPlayer)
        XCTAssertEqual(player.offlineDownloadId, "copy")
        let progress = saved.map {
            SavedProgress(position: $0, duration: duration, completed: false, updatedAt: Date(timeIntervalSince1970: 1_000))
        }
        return Start(player: player, position: OfflinePlaybackBuilder.startPosition(
            saved: progress, manifestDuration: copyDuration ?? duration, startFromBeginning: player.startFromBeginning,
            override: player.resumePosition, keepsOverride: false
        ))
    }

    func testAnUnsentOfflineViewingIsNotTakenBackToTheServersPosition() throws {
        for isReachable in [false, true] {
            XCTAssertEqual(try play(page: 1_200, saved: 2_700, isUnsent: true, isReachable: isReachable).position, 2_700)
        }
        XCTAssertEqual(
            try play(page: 1_200, saved: 2_700, isUnsent: true, isReachable: true, syncsWhileAsking: true).position,
            2_700, "sent while the page was asking"
        )
    }

    func testWatchingFurtherOnAnotherDeviceStillWins() throws {
        for isReachable in [false, true] {
            XCTAssertEqual(try play(page: 4_200, saved: 2_700, isUnsent: true, isReachable: isReachable).position, 4_200)
        }
    }

    func testThePagesPositionStandsWhenNothingWaitsToSync() throws {
        for isReachable in [false, true] {
            XCTAssertEqual(try play(page: 1_200, saved: 2_700, isUnsent: false, isReachable: isReachable).position, 1_200)
            XCTAssertEqual(try play(page: 1_200, saved: nil, isUnsent: false, isReachable: isReachable).position, 1_200)
        }
    }

    /// The film was finished offline and the server took the position, but not
    /// the watched mark. Then it was watched again on another device.
    func testAnAcknowledgedPositionGivesWayWhileItsWatchedMarkWaits() throws {
        var state = DownloadStoreFile.empty
        state.recordOfflineProgress(mediaItemId: "film", position: 5_700, duration: duration, completed: true)
        for isReachable in [false, true] {
            XCTAssertEqual(try play(page: 1_200, saved: 5_700, isUnsent: true, isReachable: isReachable, state: state).position, 5_700)
        }

        state.progressQueue = DownloadEngine.ProgressRules.queueAfterFlush(
            state.progressQueue, sent: state.progressQueue,
            results: ["film": SyncProgressResult(mediaItemId: "film", status: "ok", error: nil)],
            watchedFailed: ["film"], completed: ["film"], retryLimit: 4
        )
        XCTAssertEqual(state.progressQueue.map(\.positionSent), [true], "still queued for its watched mark")
        for isReachable in [false, true] {
            XCTAssertEqual(try play(page: 1_200, saved: 5_700, isUnsent: true, isReachable: isReachable, state: state).position, 1_200)
        }
    }

    /// Progress is kept by title, so an earlier copy's can outlive it.
    func testAnEarlierCopysViewingIsNotThisOnes() throws {
        let later = Date(timeIntervalSince1970: 2_000)
        for isReachable in [false, true] {
            XCTAssertEqual(
                try play(page: 1_200, saved: 2_700, isUnsent: true, isReachable: isReachable, registeredAt: later).position, 1_200
            )
        }
    }

    func testAViewingFromBeforeTheServerReplacedTheFileIsNotThisCopys() throws {
        for isReachable in [false, true] {
            XCTAssertEqual(
                try play(page: 1_200, saved: 2_700, isUnsent: true, isReachable: isReachable,
                         replacedAt: Date(timeIntervalSince1970: 2_000)).position, 1_200
            )
            XCTAssertEqual(
                try play(page: 1_200, saved: 2_700, isUnsent: true, isReachable: isReachable,
                         replacedAt: Date(timeIntervalSince1970: 500)).position, 2_700, "watched since"
            )
        }
    }

    /// A record saved before replacements were dated still loads.
    func testTheReplacementDateIsSavedAndOptional() throws {
        var record = try XCTUnwrap(copies(isReachable: true, saved: nil, isUnsent: false).records().first)
        XCTAssertNil(try JSONDecoder().decode(DownloadRecord.self, from: JSONEncoder().encode(record)).replacedAt)
        record.replacedAt = Date(timeIntervalSince1970: 2_000)
        XCTAssertEqual(try JSONDecoder().decode(DownloadRecord.self, from: JSONEncoder().encode(record)), record)
    }

    /// The player starts a position in the last five seconds from the
    /// beginning, so Resume keeps the page's.
    func testAViewingThatStoppedAtTheVeryEndDoesNotRestartTheTitle() throws {
        for isReachable in [false, true] {
            XCTAssertEqual(try play(page: 1_200, saved: 5_998, isUnsent: true, isReachable: isReachable).position, 1_200)
            XCTAssertEqual(try play(page: 1_200, saved: 5_994, isUnsent: true, isReachable: isReachable).position, 5_994)
        }
    }

    /// The offline viewing was of a longer cut, or the player measured the
    /// file as a little longer than the manifest says.
    func testAPlacePastThisCopysEndDoesNotRestartTheTitle() throws {
        for isReachable in [false, true] {
            XCTAssertEqual(
                try play(page: 1_200, saved: 5_700, isUnsent: true, isReachable: isReachable, copyDuration: 5_400).position, 1_200)
            XCTAssertEqual(
                try play(page: 1_200, saved: 5_990, isUnsent: true, isReachable: isReachable, copyDuration: 5_993).position, 1_200)
            XCTAssertEqual(
                try play(page: 1_200, saved: 5_100, isUnsent: true, isReachable: isReachable, copyDuration: 5_400).position, 5_100)
        }
    }

    /// With more than one cut the page itself resumes at the unsent viewing,
    /// which still has to be of this copy.
    func testAFilmWithSeveralCutsKeepsTheServersPlaceForAReplacedCopy() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let memory = EditionMemory(defaults: defaults) { "one" }
        memory.keep(.init(edition: "extended", position: 5_700), contentId: "film")
        let cuts = #"[{"fileId":42,"editionKey":"extended"},{"fileId":2,"editionKey":"theatrical"}]"#
        for lastFile in [42, nil] as [Int?] {
            for isReachable in [false, true] {
                func position(replacedAt: Date? = nil, length: Double = 6_000) throws -> Double {
                    try play(page: 1_200, saved: 5_700, isUnsent: true, isReachable: isReachable, replacedAt: replacedAt,
                             copyDuration: length, cuts: cuts, memory: memory, playedFile: lastFile).position
                }
                XCTAssertEqual(try position(), 5_700)
                XCTAssertEqual(try position(length: 5_400), 1_200, "past this copy's end")
                XCTAssertEqual(try position(replacedAt: Date(timeIntervalSince1970: 2_000)), 1_200)
            }
        }
    }

    /// Just after an update, before the saved manifest has been read. The
    /// viewing's own length would let a place past this copy's end through.
    func testThePagesPositionStandsUntilTheCopysLengthIsKnown() throws {
        for isReachable in [false, true] {
            let start = try play(page: 1_200, saved: 5_700, isUnsent: true, isReachable: isReachable, copyDuration: nil)
            XCTAssertEqual(start.player.resumePosition, 1_200)
        }
        // A manifest that gives no length goes by the viewing's.
        XCTAssertEqual(try play(page: 1_200, saved: 2_700, isUnsent: true, isReachable: false, copyDuration: 0).player.resumePosition, 2_700)
    }

    /// Emby and Jellyfin put a watched title's position back to 0, and a sync
    /// can bring that while the page asks what to play.
    func testASyncWhileThePageAsksDoesNotMoveTheStart() throws {
        let start = try play(page: 1_200, saved: 5_700, isUnsent: true, isReachable: true, syncsWhileAsking: true)
        XCTAssertEqual(OfflinePlaybackBuilder.startPosition(
            saved: SavedProgress(position: 0, duration: duration, completed: true, updatedAt: Date()),
            manifestDuration: duration, startFromBeginning: start.player.startFromBeginning,
            override: start.player.resumePosition, keepsOverride: false
        ), 5_700)
    }

    /// Retry fetches the new file under the same download, before the list
    /// that would have said it was replaced.
    func testAFileReplacedBeforeARetryIsNotTheOneWatched() throws {
        func record(after json: String, revision: Int?) throws -> DownloadRecord {
            var record = try XCTUnwrap(copies(isReachable: true, saved: nil, isUnsent: false).records().first)
            record.revision = revision
            let base = #""downloadId":"copy","contentId":"film","type":"movie","quality":"original","title":"Film""#
            let manifest = try JSONDecoder().decode(OfflineManifest.self, from: Data("{\(base),\(json)}".utf8))
            DownloadManager.copyDisplayFields(from: manifest, into: &record)
            return record
        }
        XCTAssertNotNil(try record(after: #""mediaFileId":43,"revision":2"#, revision: 1).replacedAt)
        XCTAssertNil(try record(after: #""mediaFileId":42,"revision":1"#, revision: 1).replacedAt, "the same file again")
        XCTAssertNotNil(try record(after: #""mediaFileId":43"#, revision: nil).replacedAt)
        XCTAssertNil(try record(after: #""mediaFileId":42"#, revision: nil).replacedAt)
    }

    /// Records from before the length was kept, and manifests without one.
    func testTheCopysLengthIsSavedAndOptional() throws {
        var record = try XCTUnwrap(copies(isReachable: true, saved: nil, isUnsent: false, copyDuration: nil).records().first)
        XCTAssertNil(try JSONDecoder().decode(DownloadRecord.self, from: JSONEncoder().encode(record)).duration)
        record.duration = 5_400
        XCTAssertEqual(try JSONDecoder().decode(DownloadRecord.self, from: JSONEncoder().encode(record)), record)
    }

    func testStartOverStillStartsOver() throws {
        for isReachable in [false, true] {
            let start = try play(page: 1_200, saved: 2_700, isUnsent: true, isReachable: isReachable, fromBeginning: true)
            XCTAssertTrue(start.player.startFromBeginning)
            XCTAssertEqual(start.position, 0)
        }
    }
}
