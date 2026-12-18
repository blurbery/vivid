// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

@MainActor
final class QueueSubtitleTests: XCTestCase {
    func testRepeatSelectionsKeepIndependentFileScopedPicks() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        let queue = PlaybackQueue { .init(server: "s", profile: "p", account: nil) }
        model.playbackQueue = queue
        model.attachPlaybackQueue(to: PlayerPolishFixture.contentId, offline: false)
        let sidecar = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 2)
        let choices: [LucidSubtitleInventory.Choice?] = [
            .init(trackID: 3),
            .init(trackID: sidecar, label: "External"),
            .init(trackID: sidecar, storedSubtitleID: 42),
            .init(trackID: nil),
            nil
        ]
        for pick in choices {
            queue.add(.init(contentId: "film", title: "Film", preferredFileId: 9, subtitleChoice: pick),
                      next: false)
        }
        model.startedFromQueue = true
        XCTAssertEqual(queue.entries.count, choices.count)
        for (entry, expected) in zip(queue.entries, choices) {
            model.pendingQueueEntry = entry
            XCTAssertEqual(model.queuedSubtitleChoice(contentID: "film", fileID: 9), expected)
            XCTAssertNil(model.queuedSubtitleChoice(contentID: "film", fileID: 10))
            XCTAssertNil(model.queuedSubtitleChoice(contentID: "other", fileID: 9))
        }
    }

    func testRetryKeepsOffButCannotCrossViewingOrProfile() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        let queue = PlaybackQueue { .init(server: "s", profile: "p", account: nil) }
        model.playbackQueue = queue
        model.attachPlaybackQueue(to: PlayerPolishFixture.contentId, offline: false)
        let off = LucidSubtitleInventory.Choice(trackID: nil)
        model.failedQueueEntry = .init(contentId: "film", title: "Film", preferredFileId: 3, subtitleChoice: off)
        XCTAssertNil(model.queuedSubtitleChoice(contentID: "film", fileID: 3))
        model.startedFromQueue = true
        XCTAssertEqual(model.queuedSubtitleChoice(contentID: "film", fileID: 3), off)
        queue.sessionChanged(locked: true)
        XCTAssertNil(model.queuedSubtitleChoice(contentID: "film", fileID: 3))
    }

    func testRepeatedDownloadsAndAutoAreIndependentOfLaterPicks() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        let queue = PlaybackQueue { .init(server: "s", profile: "p", account: nil) }
        model.playbackQueue = queue
        model.attachPlaybackQueue(to: "film", offline: false)
        model.startedFromQueue = true
        let revision = UUID()
        for id in [1, 2] {
            let result = OpenSubtitleResult(id: id, name: "File", language: "en", hearingImpaired: false)
            let pick = QueuedOpenSubtitle(result: result, data: Data([UInt8(id)]), revision: revision)
            queue.add(.init(contentId: "film", title: "Film", preferredFileId: 9, downloadedSubtitle: pick),
                      next: false)
        }
        queue.add(.init(contentId: "film", title: "Film", preferredFileId: 9), next: false)
        for (index, entry) in queue.entries.enumerated() {
            model.pendingQueueEntry = entry
            XCTAssertTrue(model.isStartingQueuedSelection)
            let pick = model.queuedDownload(contentID: "film", fileID: 9, revision: revision)
            XCTAssertEqual(pick?.result.id, index == 2 ? nil : index + 1)
            XCTAssertNil(model.queuedDownload(contentID: "film", fileID: 10, revision: revision))
            XCTAssertNil(model.queuedDownload(contentID: "film", fileID: 9, revision: UUID()))
        }
    }

    func testFallbackEditionDisarmsQueuedSubtitleIndex() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        model.pendingQueueEntry = .init(contentId: "film", title: "Film", preferredFileId: 9, subtitleTrackIndex: 4)
        model.startedFromQueue = true
        model.pendingAudioFfIndex = 2
        model.pendingSubtitleFfIndex = 4
        model.hasExplicitSubtitleChoice = true
        model.validateQueuedEdition(fileID: 9)
        XCTAssertEqual(model.pendingAudioFfIndex, 2)
        XCTAssertEqual(model.pendingSubtitleFfIndex, 4)
        model.validateQueuedEdition(fileID: 10)
        XCTAssertNil(model.pendingAudioFfIndex)
        XCTAssertNil(model.pendingSubtitleFfIndex)
        XCTAssertFalse(model.hasExplicitSubtitleChoice)
    }
}
