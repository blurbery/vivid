// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The summary at the top of the Downloads page, and Retry All.
///
/// Every test builds its own records and progress. Nothing reads the
/// downloads store, the active server or a file.
final class DownloadReadySummaryTests: XCTestCase {
    // MARK: Fixtures

    private func record(_ id: String, status: LocalDownloadStatus = .completed, media: String? = "media.mp4",
                        length: Double? = 3600, episode: String? = nil,
                        manifest: String? = "manifest.json") -> DownloadRecord {
        DownloadRecord(
            id: id, contentId: id, episodeId: episode, mediaFileId: 1, format: "original",
            serverStatus: "completed", localStatus: status, fileSize: 100, bytesDownloaded: 100, mediaFilename: media,
            manifestFilename: manifest, title: "Film", type: episode == nil ? "movie" : "episode",
            duration: length, registeredAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func progress(_ position: Double, of duration: Double = 0, completed: Bool = false) -> SavedProgress {
        SavedProgress(position: position, duration: duration, completed: completed,
                      updatedAt: Date(timeIntervalSince1970: 0))
    }

    private func summary(_ records: [DownloadRecord], _ progress: [String: SavedProgress] = [:])
        -> DownloadEngine.ReadySummary {
        DownloadEngine.ReadySummary(records: records, progress: progress)
    }

    // MARK: Ready

    func testOnlyADownloadWithItsVideoOnTheDeviceIsReady() {
        var missing = record("missing")
        missing.mediaWentMissing()
        var refused = record("refused", status: .downloading, media: nil)
        refused.markRevoked()
        let result = summary([
            record("finished"),
            record("kept-after-revocation", status: .revoked),
            record("finished-without-video", media: nil),
            // Play needs the playback details saved with the video.
            record("finished-without-playback-details", manifest: nil),
            record("revoked-without-video", status: .revoked, media: nil),
            record("downloading", status: .downloading, media: nil),
            record("paused", status: .paused, media: nil),
            record("queued", status: .queued, media: nil),
            record("preparing", status: .preparing, media: nil),
            // A saved file name alone isn't enough: the download must have finished.
            record("queued-with-a-file-name", status: .queued),
            missing,
            refused,
        ])

        XCTAssertEqual(result.ready, 2, "the finished one, and the copy kept after the server revoked it")
        XCTAssertEqual(result.failed, 2, "the one whose video is gone and the unfinished one the server revoked")
        XCTAssertEqual(result.secondsToWatch, 7200, "only the ready ones add time")
    }

    func testNothingReadyAndNothingFailedSaysNothing() {
        let result = summary([record("downloading", status: .downloading, media: nil)])
        XCTAssertEqual(result.ready, 0)
        XCTAssertEqual(result.failed, 0)
        XCTAssertNil(result.minutesToWatch)
        XCTAssertEqual(summary([]), summary([record("queued", status: .queued, media: nil)]))
    }

    // MARK: Time to watch

    func testTheTimeIsWhatIsLeftToWatch() {
        let records = [
            record("unwatched", length: 3600),
            record("finished", length: 1800),
            record("halfway", length: 6000),
            record("barely-started", length: 1200),
            record("at-the-end", length: 2400),
            record("series", length: 1500, episode: "episode"),
        ]
        let result = summary(records, [
            "finished": progress(1700, completed: true),
            "halfway": progress(3000),
            // Play starts these two from the beginning.
            "barely-started": progress(10),
            "at-the-end": progress(2399),
            // An episode's progress is saved under the episode.
            "episode": progress(500),
            "series": progress(1500, completed: true),
        ])

        XCTAssertEqual(result.ready, 6, "a finished title is still ready")
        XCTAssertEqual(result.unwatched, 5)
        XCTAssertEqual(result.secondsToWatch, 3600 + 3000 + 1200 + 2400 + 1000)
        XCTAssertEqual(result.minutesToWatch, 187)
    }

    func testEveryReadyTitleFinishedLeavesNoTime() {
        let result = summary([record("a"), record("b", length: nil)], [
            "a": progress(3600, completed: true), "b": progress(0, completed: true),
        ])
        XCTAssertEqual(result.ready, 2)
        XCTAssertEqual(result.unwatched, 0)
        XCTAssertEqual(result.secondsToWatch, 0, "a finished title's length doesn't matter")
        XCTAssertNil(result.minutesToWatch)
    }

    func testAnUnknownLengthLeavesTheTimeOutRatherThanShowItTooSmall() {
        for length in [nil, 0, -5, .infinity, .nan, 86_400] as [Double?] {
            let result = summary([record("known"), record("unknown", length: length)])
            XCTAssertEqual(result.ready, 2)
            XCTAssertNil(result.secondsToWatch, "\(String(describing: length))")
            XCTAssertNil(result.minutesToWatch)
        }
        // The length the player saved stands in for a manifest without one.
        let learned = summary([record("known"), record("unknown", length: 0)], ["unknown": progress(600, of: 1800)])
        XCTAssertEqual(learned.secondsToWatch, 3600 + 1200)
        // A failed or unfinished download's length is never asked for.
        let others = summary([record("known"), record("failed", status: .failed, media: nil, length: nil),
                              record("queued", status: .queued, media: nil, length: nil)])
        XCTAssertEqual(others.secondsToWatch, 3600)
    }

    func testLessThanAMinuteLeftStillShowsOneMinute() {
        XCTAssertEqual(summary([record("short", length: 20)]).minutesToWatch, 1)
        XCTAssertEqual(summary([record("film", length: 5370)]).minutesToWatch, 90)
    }

    // MARK: Another cut's place

    /// A copy plays from its beginning when the saved place was made on
    /// another cut, so that place isn't taken off its length.
    @MainActor
    func testAPlaceSavedOnAnotherCutIsNotTakenOffTheTime() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let memory = EditionMemory(defaults: defaults) { "one" }
        let film = UUID().uuidString
        memory.keep(EditionState.Place(edition: "theatrical", position: 3_600), contentId: film)
        func copy(_ edition: String?) -> DownloadRecord {
            var made = record(film, length: 9_000)
            made.edition = edition
            return made
        }
        func seconds(_ edition: String?, at position: Double = 3_600) -> Double? {
            DownloadEngine.ReadySummary(records: [copy(edition)], progress: [film: progress(position)],
                                        choices: memory.activeChoices).secondsToWatch
        }

        XCTAssertEqual(seconds("extended"), 9_000, "it starts from its beginning")
        XCTAssertEqual(seconds("theatrical"), 5_400, "the cut the place was saved on")
        XCTAssertEqual(seconds(nil), 5_400, "a cut that can't be told resumes, as Play does")
        XCTAssertEqual(seconds("extended", at: 900), 8_100, "its own place")
        // With no rule to ask, the place comes off whichever cut the copy is.
        XCTAssertEqual(summary([copy("extended")], [film: progress(3_600)]).secondsToWatch, 5_400)
    }

    func testTheCutIsOnlyAskedAboutAPlacePlayWouldResume() {
        var asked: [String] = []
        let result = DownloadEngine.ReadySummary(
            records: [record("resumable"), record("finished"), record("barely-started"), record("untouched")],
            progress: ["resumable": progress(600), "finished": progress(600, completed: true),
                       "barely-started": progress(10)]
        ) { record, _ in
            asked.append(record.id)
            return true
        }
        XCTAssertEqual(asked, ["resumable"])
        XCTAssertEqual(result.secondsToWatch, 3 * 3600)
    }

    // MARK: Wording

    #if os(iOS)
    func testTheLineSaysOnlyWhatThereIs() {
        func raw(_ records: [DownloadRecord], _ saved: [String: SavedProgress] = [:]) -> String? {
            DownloadScreens.summaryLine(summary(records, saved))
        }
        /// The line as it reads, with ordinary spaces.
        func line(_ records: [DownloadRecord], _ saved: [String: SavedProgress] = [:]) -> String? {
            raw(records, saved)?.replacingOccurrences(of: "\u{00A0}", with: " ")
        }
        let failed = record("failed", status: .failed, media: nil)

        XCTAssertNil(line([]))
        XCTAssertNil(line([record("downloading", status: .downloading, media: nil)]),
                     "downloads in progress have the header's own line")
        XCTAssertEqual(line([record("a", length: 2400)]), "1 ready · 40 min to watch")
        XCTAssertEqual(line([record("a"), record("b", length: 1800), failed]),
                       "2 ready · 1 hr 30 min to watch · 1 failed")
        XCTAssertEqual(line([record("a"), record("b")]), "2 ready · 2 hr 0 min to watch")
        XCTAssertEqual(line([record("a")], ["a": progress(3600, completed: true)]), "1 ready · all watched")
        XCTAssertEqual(line([record("a"), record("b", length: nil)]), "2 ready", "no time when a length isn't known")
        XCTAssertEqual(line([failed]), "1 failed")
        // Larger text wraps the line between its parts, never inside one.
        XCTAssertEqual(raw([record("a"), record("b", length: 1800), failed])?.components(separatedBy: " "),
                       ["2\u{00A0}ready", "·", "1\u{00A0}hr\u{00A0}30\u{00A0}min\u{00A0}to\u{00A0}watch", "·", "1\u{00A0}failed"])
    }
    #endif

    // MARK: Retry All

    func testRetryAllChangesEachFailedDownloadExactlyAsItsOwnRetryDoes() {
        var gone = record("gone")
        gone.mediaWentMissing()
        var worn = record("worn-out", status: .failed, media: nil)
        worn.retryCount = 4
        worn.lastError = "timed out"
        worn.resumeDataFilename = "resume.bin"
        var before = DownloadStoreFile.empty
        let saved = [gone, worn, record("finished"), record("paused", status: .paused, media: nil),
                     record("downloading", status: .downloading, media: nil), record("kept", status: .revoked)]
        for entry in saved { before.records[entry.id] = entry }

        var oneByOne = before
        XCTAssertTrue(oneByOne.retryFailed(recordId: "gone"))
        XCTAssertTrue(oneByOne.retryFailed(recordId: "worn-out"))

        var together = before
        XCTAssertTrue(together.retryEveryFailed())
        XCTAssertEqual(together.records, oneByOne.records)
        XCTAssertEqual(together.records["worn-out"]?.localStatus, .queued)
        XCTAssertEqual(together.records["worn-out"]?.retryCount, 0)
        XCTAssertEqual(together.records["worn-out"]?.resumeDataFilename, "resume.bin", "it picks up where it stopped")
        for id in ["finished", "paused", "downloading", "kept"] {
            XCTAssertEqual(together.records[id], before.records[id], "\(id) is left alone")
        }
        XCTAssertEqual(DownloadEngine.ReadySummary(records: together.records.values, progress: [:]).failed, 0)

        // Once each: a second Retry All finds nothing to do.
        let settled = together.records
        XCTAssertFalse(together.retryEveryFailed())
        XCTAssertEqual(together.records, settled)
    }

    func testRetryAllWithNothingFailedChangesNothing() {
        var state = DownloadStoreFile.empty
        state.records["finished"] = record("finished")
        state.records["paused"] = record("paused", status: .paused, media: nil)
        let before = state.records
        XCTAssertFalse(state.retryEveryFailed())
        XCTAssertEqual(state.records, before)
    }
}
