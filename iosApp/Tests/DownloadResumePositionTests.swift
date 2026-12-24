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

    private func copies(isReachable: Bool, saved: Double?, isUnsent: Bool) -> DownloadedCopies {
        let scope = DownloadScope(serverId: "server", profileId: "profile")
        let record = DownloadRecord(
            id: "copy", contentId: "film", episodeId: nil, mediaFileId: 42, format: "original", serverStatus: "ready",
            localStatus: .completed, fileSize: 100, bytesDownloaded: 100, mediaFilename: "media.mp4",
            manifestFilename: "manifest.json", type: "movie", registeredAt: Date(timeIntervalSince1970: 0)
        )
        let progress = saved.map {
            SavedProgress(position: $0, duration: duration, completed: false, updatedAt: Date(timeIntervalSince1970: 1_000))
        }
        return DownloadedCopies(
            isServerReachable: { isReachable }, isServerStillAway: { !isReachable }, activeScope: { scope },
            loadedScope: { scope }, load: {}, isLocked: { false }, records: { [record] }, hasFiles: { _ in true },
            savedProgress: { $0 == "film" ? progress : nil }, lastWatchedVersion: { _ in nil },
            rememberVersion: { _, _, _ in }, hasUnsentViewing: { isUnsent && $0 == "film" }
        )
    }

    /// `syncsWhileAsking` sends the offline viewing between Play and the
    /// answer to the page's question.
    private func play(page: Double, saved: Double?, isUnsent: Bool, isReachable: Bool, fromBeginning: Bool = false,
                      syncsWhileAsking: Bool = false) throws -> Start {
        let json = #"{"contentId":"film","type":"movie","title":"Film","userData":{"played":false,"isInProgress":true,"positionSeconds":\#(page),"durationSeconds":\#(duration)}}"#
        let detail = try JSONDecoder().decode(ItemDetail.self, from: Data(json.utf8))
        let session = MobileDetailSession(model: ItemDetailViewModel())
        session.copies = copies(isReachable: isReachable, saved: saved, isUnsent: isUnsent)
        let router = AppRouter()
        session.playMovie(contentId: "film", detail: detail, fromBeginning: fromBeginning, router: router)
        if isReachable {
            XCTAssertNil(router.presentedPlayer, "the page asks first")
            if syncsWhileAsking { session.copies = copies(isReachable: true, saved: saved, isUnsent: false) }
            let choice = try XCTUnwrap(session.pendingOffline)
            XCTAssertEqual(choice.request.resumePosition, fromBeginning ? nil : page, "streaming keeps the server's")
            session.playOffline(choice, router: router)
        }
        let player = try XCTUnwrap(router.presentedPlayer)
        XCTAssertEqual(player.offlineDownloadId, "copy")
        let progress = saved.map {
            SavedProgress(position: $0, duration: duration, completed: false, updatedAt: Date(timeIntervalSince1970: 1_000))
        }
        return Start(player: player, position: OfflinePlaybackBuilder.startPosition(
            saved: progress, manifestDuration: duration, startFromBeginning: player.startFromBeginning,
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

    func testStartOverStillStartsOver() throws {
        for isReachable in [false, true] {
            let start = try play(page: 1_200, saved: 2_700, isUnsent: true, isReachable: isReachable, fromBeginning: true)
            XCTAssertTrue(start.player.startFromBeginning)
            XCTAssertEqual(start.position, 0)
        }
    }
}
