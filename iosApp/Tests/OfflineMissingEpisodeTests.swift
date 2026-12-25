// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Offline Next Up when an episode in between isn't downloaded: it says so and
/// waits for Play Now, as streaming does, but only when the gap is certain.
@MainActor
final class OfflineMissingEpisodeTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    private func record(_ season: Int?, _ episode: Int?, status: LocalDownloadStatus = .completed,
                        series: String = "show") -> DownloadRecord {
        let name = "s\(season.map(String.init) ?? "x")e\(episode.map(String.init) ?? "x")"
        return DownloadRecord(
            id: "download-\(name)", contentId: series, episodeId: "leaf-\(name)", mediaFileId: 1,
            format: "original", serverStatus: "ready", localStatus: status, fileSize: 100, bytesDownloaded: 100,
            mediaFilename: "media.mp4", manifestFilename: "manifest.json", title: nil, type: "episode",
            seriesId: series, seriesTitle: "Show", seasonNumber: season, episodeNumber: episode,
            registeredAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func current(_ season: Int, _ episode: Int) -> OfflineNextUp.Current {
        OfflineNextUp.Current(leafId: "leaf-s\(season)e\(episode)", seriesId: "show",
                              seasonNumber: season, episodeNumber: episode)
    }

    // MARK: When a gap is certain

    func testOnlyAJumpInsideARegularSeasonIsAGap() {
        func gap(_ playing: (Int, Int), last: Int?, next: (Int?, Int?)) -> Int? {
            OfflineNextUp.missingEpisodeNumber(after: current(playing.0, playing.1), lastNumber: last,
                                               before: record(next.0, next.1))
        }
        XCTAssertEqual(gap((1, 1), last: 1, next: (1, 3)), 2)
        XCTAssertEqual(gap((1, 1), last: 1, next: (1, 6)), 2, "The first of several")
        XCTAssertNil(gap((1, 1), last: 1, next: (1, 2)))
        XCTAssertNil(gap((1, 10), last: 10, next: (2, 1)), "Across seasons")
        XCTAssertNil(gap((1, 10), last: 10, next: (2, 12)), "Across seasons, by number")
        XCTAssertNil(gap((0, 1), last: 1, next: (0, 3)), "Specials")
        XCTAssertNil(gap((1, 0), last: 0, next: (1, 2)), "No number")
        XCTAssertNil(gap((1, 1), last: 1, next: (1, nil)))
        // A double episode.
        XCTAssertNil(gap((1, 1), last: 2, next: (1, 3)))
        XCTAssertEqual(gap((1, 1), last: 2, next: (1, 4)), 3)
        XCTAssertNil(gap((1, 1), last: nil, next: (1, 3)), "May be a double episode")
        XCTAssertNil(gap((1, 1), last: 1, next: (1, Int.min)))
        XCTAssertEqual(gap((1, 1), last: 1, next: (1, Int.max)), 2)
    }

    func testAnUnnumberedDownloadOfTheSeasonMakesAGapUncertain() {
        func unnumbered(_ other: DownloadRecord, hasFiles: Bool = true) -> Bool {
            OfflineNextUp.hasUnnumberedEpisode(besides: current(1, 1), in: [record(1, 1), record(1, 3), other]) {
                hasFiles || $0.id != other.id
            }
        }
        XCTAssertTrue(unnumbered(record(1, nil)))
        XCTAssertTrue(unnumbered(record(1, 0)))
        XCTAssertTrue(unnumbered(record(nil, 2)))
        XCTAssertTrue(unnumbered(record(0, 0)), "Emby and Jellyfin, with neither number")
        XCTAssertFalse(unnumbered(record(0, 1)))
        XCTAssertFalse(unnumbered(record(2, 0)))
        XCTAssertFalse(unnumbered(record(1, nil, status: .downloading)), "Not on the device yet")
        XCTAssertFalse(unnumbered(record(1, nil, series: "other")))
        XCTAssertFalse(unnumbered(record(1, nil), hasFiles: false), "Its video or manifest has gone")
    }

    // MARK: What the file holds

    private func manifest(_ changes: [String: Any]) throws -> OfflineManifest {
        var fields: [String: Any] = ["downloadId": "download", "contentId": "show", "type": "episode", "title": "Pilot",
                                     "seasonNumber": 1, "episodeNumber": 1]
        fields.merge(changes) { _, new in new }
        return try JSONDecoder().decode(OfflineManifest.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    func testSilosFilesHoldOneEpisodeUnlessTheyRunLong() throws {
        func last(minutes: Double?, runtime: Int?) throws -> Int? {
            var fields: [String: Any] = ["stableIdentity": ["season": 1, "episode": 1]]
            fields["durationSeconds"] = minutes.map { $0 * 60 }
            fields["runtime"] = runtime
            return try manifest(fields).lastEpisodeNumber
        }
        XCTAssertEqual(try last(minutes: 44, runtime: 42), 1)
        XCTAssertEqual(try last(minutes: 42, runtime: 60), 1)
        XCTAssertNil(try last(minutes: 88, runtime: 44))
        XCTAssertNil(try last(minutes: 44, runtime: 30), "Two episodes listed with their advert breaks")
        XCTAssertNil(try last(minutes: nil, runtime: 42))
        XCTAssertNil(try last(minutes: 44, runtime: nil))
        XCTAssertNil(try last(minutes: 44, runtime: 0))
    }

    /// Emby and Jellyfin give the file's own length as its runtime, so an
    /// older download can't rule out a double episode.
    func testAnOlderEmbyOrJellyfinDownloadDoesNotSay() throws {
        XCTAssertNil(try manifest(["durationSeconds": 5_280, "runtime": 88]).lastEpisodeNumber)
    }

    func testEmbyAndJellyfinDownloadsKeepTheLastEpisodeNumber() throws {
        let emby = EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://media.example.test", token: nil, userID: "user-1", identity: nil))
        let jellyfin = JellyfinAdapter(connection: JellyfinConnection(
            serverURL: "https://media.example.test", token: nil, userID: "user-1", identity: nil))
        let source: [String: Any] = ["Id": "source-1", "Size": 1234, "RunTimeTicks": 18_000_000_000,
                                     "MediaStreams": [[String: Any]]()]
        func item(end: Int?) -> [String: Any] {
            var raw: [String: Any] = ["Id": "episode-1", "Name": "Pilot", "Type": "Episode", "SeriesId": "series-1",
                                      "ParentIndexNumber": 1, "IndexNumber": 1, "RunTimeTicks": 18_000_000_000,
                                      "MediaSources": [source]]
            raw["IndexNumberEnd"] = end
            return raw
        }
        for (end, expected) in [(nil, 1), (2, 2)] as [(Int?, Int)] {
            for fields in [
                try EmbyDownloads.manifest(id: "download", raw: item(end: end), source: source, adapter: emby),
                try JellyfinDownloads.manifest(id: "download", raw: item(end: end), source: source, adapter: jellyfin),
            ] {
                let saved = try JSONDecoder().decode(OfflineManifest.self, from: JSONSerialization.data(withJSONObject: fields))
                XCTAssertEqual(saved.lastEpisodeNumber, expected)
                // As it is written to the device and read back.
                let again = try JSONDecoder().decode(OfflineManifest.self, from: JSONEncoder().encode(saved))
                XCTAssertEqual(again.lastEpisodeNumber, expected)
            }
        }
    }

    // MARK: The player

    /// The titles a player asked to load. They stop there, so nothing opens.
    @MainActor
    private final class Starts {
        var all: [String?] = []
    }

    /// What the stubbed downloads answer from now on.
    @MainActor
    private final class Downloads {
        var next: DownloadRecord?
        var hasUnnumbered = false
    }

    private func player(position: Double, next: DownloadRecord, lastNumber: Int? = 1, unnumbered: Bool = false) throws
        -> (model: PlayerViewModel, epoch: VividPlaybackController.LoadEpoch, downloads: Downloads, starts: Starts) {
        let fixture = try PlayerPolishFixture.make(in: self, position: position, offline: true)
        let model = fixture.model
        let downloads = Downloads()
        downloads.next = next
        downloads.hasUnnumbered = unnumbered
        model.vividPlaybackController.activateAudioSession = { true }
        model.offlinePlaybackContext?.lastEpisodeNumber = lastNumber
        model.offlineNextUpLookup = { _ in downloads.next }
        model.offlineUnnumberedLookup = { _ in downloads.hasUnnumbered }
        model.offlineWatchedLookup = { _ in false }
        let starts = Starts()
        model.debugFreshLoadInterceptor = { request, _ in
            starts.all.append(request.offlineDownloadId)
            return true
        }
        model.loadNextUpCandidate(for: try XCTUnwrap(model.currentWatchDetail))
        return (model, fixture.epoch, downloads, starts)
    }

    func testAGapNamesTheEpisodeAndWaitsForPlayNow() throws {
        let (model, epoch, _, starts) = try player(position: 3_590, next: record(1, 3))
        let missing = try XCTUnwrap(model.nextUpEpisode?.missingEpisode)
        XCTAssertEqual(missing, PlayerNextUpMissingEpisode(seasonNumber: 1, episodeNumber: 2, isInAnotherSeason: false,
                                                           isNotDownloaded: true))
        XCTAssertEqual(missing.message, String(localized: "Episode \("2") isn't downloaded"))

        model.updateNextUpPresentation(for: 3_590)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertNil(model.nextUpCountdownSeconds)
        model.updateNextUpPresentation(for: 3_599.9)
        model.currentTime = 3_599.9
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
        XCTAssertTrue(model.nextUpScreenVideoEnded)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertEqual(starts.all, [])

        model.playNextEpisodeNow()
        XCTAssertEqual(starts.all, ["download-s1e3"], "Play Now plays the later download")
    }

    func testAnUncertainGapPlaysOnAsBefore() throws {
        let cases: [(String, DownloadRecord, Int?, Bool)] = [
            ("double episode", record(1, 3), 2, false),
            ("may be a double episode", record(1, 3), nil, false),
            ("an unnumbered download", record(1, 3), 1, true),
            ("another season", record(2, 4), 1, false),
        ]
        for (label, next, last, unnumbered) in cases {
            let (model, _, _, starts) = try player(position: 3_590, next: next, lastNumber: last, unnumbered: unnumbered)
            XCTAssertNil(model.nextUpEpisode?.missingEpisode, label)
            model.updateNextUpPresentation(for: 3_590)
            XCTAssertNotNil(model.nextUpCountdownSeconds, label)
            model.updateNextUpPresentation(for: 3_599.9)
            XCTAssertEqual(starts.all, [next.id], label)
        }
    }

    /// The next download goes while Next Up counts down to it.
    func testAGapThatOpensDuringTheCountIsNotPlayedAcross() throws {
        let (model, _, downloads, starts) = try player(position: 3_590, next: record(1, 2))
        model.updateNextUpPresentation(for: 3_590)
        XCTAssertNotNil(model.nextUpCountdownSeconds)

        downloads.next = record(1, 3)
        model.updateNextUpPresentation(for: 3_599.9)

        XCTAssertEqual(starts.all, [])
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertNil(model.nextUpCountdownSeconds)
        XCTAssertEqual(model.nextUpEpisode?.missingEpisode?.episodeNumber, 2)
    }

    /// The missing episode finishes downloading before Next Up opens.
    func testAGapFilledDuringPlaybackCountsDownAgain() throws {
        let (model, _, downloads, _) = try player(position: 1_200, next: record(1, 3))
        XCTAssertNotNil(model.nextUpEpisode?.missingEpisode)
        downloads.next = record(1, 2)
        model.currentTime = 3_590
        model.updateNextUpPresentation(for: 3_590)
        XCTAssertNil(model.nextUpEpisode?.missingEpisode)
        XCTAssertNotNil(model.nextUpCountdownSeconds)
    }
}
