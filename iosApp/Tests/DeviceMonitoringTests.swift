// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Emby and Jellyfin series monitoring, run on the device: which episodes a
/// rule keeps, when it may download, what it deletes, how a pass stops, and
/// that Silo's server subscriptions are never treated as one.
@MainActor
final class DeviceMonitoringTests: XCTestCase {
    private typealias Monitoring = DownloadEngine.DeviceMonitoring

    // MARK: Fixtures

    private func episode(_ season: Int, _ number: Int, played: Bool = false, inProgress: Bool = false,
                         files: String = "[{\"fileId\":1}]", prefix: String = "") throws -> EpisodeListItem {
        let state = inProgress
            ? #"{"played":false,"isInProgress":true,"positionSeconds":300}"#
            : #"{"played":\#(played)}"#
        return try JSONDecoder().decode(EpisodeListItem.self, from: Data("""
            {"contentId":"\(prefix)s\(season)e\(number)","seasonNumber":\(season),"episodeNumber":\(number),
             "userData":\(state),"files":\(files)}
            """.utf8))
    }

    private func season(_ number: Int, played: Bool = false, watched: Int? = 0, inProgress: Int? = 0,
                        noCounts: Bool = false) throws -> Season {
        var state = #"{"played":\#(played)"#
        if let watched { state += #","watchedCount":\#(watched)"# }
        if let inProgress { state += #","inProgressCount":\#(inProgress)"# }
        state += "}"
        let userData = noCounts ? "" : #","userData":\#(state)"#
        return try JSONDecoder().decode(Season.self, from: Data("""
            {"contentId":"season-\(number)","seasonNumber":\(number),"isSpecials":\(number == 0)\(userData)}
            """.utf8))
    }

    private func rule(_ series: String = "show", keep: Int? = 3, deleteWatched: Bool = false, active: Bool = true,
                      mode: String = MonitoringRule.nextUnwatched.rawValue, id: String? = nil) -> MonitoredSeries {
        MonitoredSeries(
            id: id ?? "rule-\(series)", seriesId: series, seriesTitle: series.capitalized, mode: mode,
            targetSeason: nil, seasonNumbers: nil, deleteWatched: deleteWatched, maxStorageBytes: 0, active: active,
            keepUnwatched: keep
        )
    }

    private func record(_ id: String, series: String? = "show", status: LocalDownloadStatus = .completed) -> DownloadRecord {
        DownloadRecord(
            id: id, contentId: series ?? id, episodeId: series == nil ? nil : "\(id)-leaf", mediaFileId: 1,
            format: "original", serverStatus: "ready", localStatus: status, fileSize: 100, bytesDownloaded: 100,
            mediaFilename: "media.mp4", type: series == nil ? "movie" : "episode", seriesId: series,
            registeredAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func window(keep: Int, _ episodes: [EpisodeListItem],
                        existing: [String: Monitoring.Existing] = [:],
                        locallyWatched: Set<String> = []) -> Monitoring.Window {
        Monitoring.window(
            keep: keep, episodes: episodes,
            isWatched: { $0.userData?.played == true || locallyWatched.contains($0.contentId) },
            existing: { existing[$0.contentId] ?? .none }
        )
    }

    // MARK: Keep N

    func testANewSeriesKeepsItsFirstEpisodes() throws {
        let episodes = try (1...6).map { try episode(1, $0) }
        let result = window(keep: 3, episodes.reversed())
        XCTAssertEqual(result.kept, ["s1e1", "s1e2", "s1e3"])
        XCTAssertEqual(result.toDownload.map(\.contentId), ["s1e1", "s1e2", "s1e3"])
        XCTAssertTrue(result.isFull)
    }

    func testTheWindowStartsAfterTheFurthestEpisodeWatched() throws {
        // E2 was skipped, E3 watched: the window is what comes after E3.
        let episodes = try [episode(1, 1, played: true), episode(1, 2), episode(1, 3, played: true),
                            episode(1, 4), episode(1, 5), episode(1, 6)]
        XCTAssertEqual(window(keep: 2, episodes).kept, ["s1e4", "s1e5"])
    }

    func testAnEpisodeWatchedOfflineCountsAsWatched() throws {
        let episodes = try (1...4).map { try episode(1, $0) }
        XCTAssertEqual(window(keep: 2, episodes, locallyWatched: ["s1e2"]).kept, ["s1e3", "s1e4"])
    }

    func testAnEpisodeInProgressStaysInTheWindow() throws {
        let episodes = try [episode(1, 1, played: true), episode(1, 2, inProgress: true), episode(1, 3)]
        XCTAssertEqual(window(keep: 2, episodes).kept, ["s1e2", "s1e3"])
    }

    func testDownloadsAlreadyThereFillPlacesAndAreNotAskedForAgain() throws {
        let episodes = try (1...5).map { try episode(1, $0) }
        let result = window(keep: 3, episodes, existing: ["s1e1": .kept, "s1e3": .kept])
        XCTAssertEqual(result.kept, ["s1e1", "s1e2", "s1e3"])
        XCTAssertEqual(result.toDownload.map(\.contentId), ["s1e2"])
    }

    func testAFailedDownloadKeepsItsPlaceAndIsNotAskedForAgain() throws {
        let episodes = try (1...4).map { try episode(1, $0) }
        let result = window(keep: 2, episodes, existing: ["s1e1": .failed])
        XCTAssertEqual(result.kept, ["s1e1", "s1e2"])
        XCTAssertEqual(result.toDownload.map(\.contentId), ["s1e2"])
        // A failure that repeats can't walk the window through the series:
        // with every place failed, nothing more is asked for.
        let stuck = window(keep: 2, episodes, existing: ["s1e1": .failed, "s1e2": .failed])
        XCTAssertTrue(stuck.toDownload.isEmpty)
        XCTAssertTrue(stuck.isFull)
    }

    func testMissingEpisodesAndSpecialsAreLeftOut() throws {
        let episodes = try [episode(0, 1), episode(1, 1, files: "[]"), episode(1, 2), episode(2, 1)]
        let result = window(keep: 3, episodes)
        XCTAssertEqual(result.kept, ["s1e2", "s2e1"])
        XCTAssertFalse(result.isFull)
    }

    func testTheWindowRunsOnIntoTheNextSeason() throws {
        let episodes = try [episode(1, 9, played: true), episode(1, 10), episode(2, 1), episode(2, 2)]
        XCTAssertEqual(window(keep: 3, episodes).kept, ["s1e10", "s2e1", "s2e2"])
    }

    func testEverythingWatchedKeepsNothing() throws {
        let episodes = try [episode(1, 1, played: true), episode(1, 2, played: true)]
        let result = window(keep: 3, episodes)
        XCTAssertTrue(result.kept.isEmpty)
        XCTAssertTrue(result.toDownload.isEmpty)
    }

    func testTheSameEpisodeListedTwiceCountsOnce() throws {
        let episodes = try [episode(1, 1), episode(1, 1), episode(1, 2)]
        XCTAssertEqual(window(keep: 3, episodes).kept, ["s1e1", "s1e2"])
    }

    func testKeepingNoneAsksForNothing() throws {
        let result = window(keep: 0, try [episode(1, 1)])
        XCTAssertTrue(result.toDownload.isEmpty)
    }

    func testAnEpisodeWithAFailedAndARetriedDownloadIsKept() {
        func leafRecord(_ id: String, _ status: LocalDownloadStatus) -> DownloadRecord {
            DownloadRecord(
                id: id, contentId: "show", episodeId: "s1e2", mediaFileId: 1, format: "original",
                serverStatus: "ready", localStatus: status, fileSize: 1, bytesDownloaded: 1,
                registeredAt: Date(timeIntervalSince1970: 0)
            )
        }
        let failed = leafRecord("old", .failed)
        let retried = leafRecord("new", .completed)
        // Whichever order the records come in.
        XCTAssertEqual(Monitoring.existing(of: "s1e2", in: [failed, retried], inFlight: false), .kept)
        XCTAssertEqual(Monitoring.existing(of: "s1e2", in: [retried, failed], inFlight: false), .kept)
        XCTAssertEqual(Monitoring.existing(of: "s1e2", in: [failed], inFlight: false), .failed)
        XCTAssertEqual(Monitoring.existing(of: "s1e2", in: [], inFlight: false), .none)
        XCTAssertEqual(Monitoring.existing(of: "s1e2", in: [], inFlight: true), .kept)
        // A record of another episode, or of the series itself, doesn't count.
        XCTAssertEqual(Monitoring.existing(of: "show", in: [retried], inFlight: false), .none)
    }

    func testAnEpisodeFinishedOfflineCountsOnlyWhileTheDeviceStillTracksIt() {
        XCTAssertTrue(Monitoring.isWatched(playedOnServer: true, finishedHere: false, stillTracked: false))
        XCTAssertTrue(Monitoring.isWatched(playedOnServer: false, finishedHere: true, stillTracked: true))
        // Its download was deleted and the server now says unwatched (marked
        // unwatched to watch again), so the old offline note is ignored.
        XCTAssertFalse(Monitoring.isWatched(playedOnServer: false, finishedHere: true, stillTracked: false))
        XCTAssertFalse(Monitoring.isWatched(playedOnServer: false, finishedHere: false, stillTracked: true))
    }

    // MARK: Seasons

    func testOnlyRegularSeasonsAfterTheLastWatchedOneAreRead() throws {
        let seasons = try [season(3), season(0), season(1, played: true), season(2, played: false, watched: 4)]
        let regular = Monitoring.regularSeasons(seasons)
        XCTAssertEqual(regular.map(\.seasonNumber), [1, 2, 3])
        XCTAssertEqual(Monitoring.firstSeasonToRead(regular), 1)
        XCTAssertEqual(Monitoring.firstSeasonToRead(try [season(1), season(2)]), 0)
    }

    func testASeasonWithoutCountsMayHoldAWatchedEpisode() throws {
        XCTAssertFalse(Monitoring.mayHoldWatched(try season(2)))
        XCTAssertTrue(Monitoring.mayHoldWatched(try season(2, watched: 1)))
        XCTAssertTrue(Monitoring.mayHoldWatched(try season(2, inProgress: 1)))
        XCTAssertTrue(Monitoring.mayHoldWatched(try season(2, played: true)))
        XCTAssertTrue(Monitoring.mayHoldWatched(try season(2, watched: nil)))
        XCTAssertTrue(Monitoring.mayHoldWatched(try season(2, noCounts: true)))
    }

    // MARK: Wi-Fi

    func testWiFiOnlyWaitsForANetworkThatIsNotExpensive() {
        XCTAssertTrue(Monitoring.networkAllowsDownloads(isOnline: true, isExpensive: false, wifiOnly: true))
        XCTAssertFalse(Monitoring.networkAllowsDownloads(isOnline: true, isExpensive: true, wifiOnly: true))
        // With Wi-Fi only off, cellular is allowed, as for any download.
        XCTAssertTrue(Monitoring.networkAllowsDownloads(isOnline: true, isExpensive: true, wifiOnly: false))
        XCTAssertFalse(Monitoring.networkAllowsDownloads(isOnline: false, isExpensive: false, wifiOnly: false))
        XCTAssertFalse(Monitoring.networkAllowsDownloads(isOnline: false, isExpensive: false, wifiOnly: true))
    }

    // MARK: Deleting watched episodes

    func testOnlyWatchedFinishedDownloadsOfARuleThatDeletesGo() {
        let records = [
            record("watched"),
            record("unwatched"),
            record("watched-downloading", status: .downloading),
            record("watched-other", series: "other"),
            record("watched-movie", series: nil),
        ]
        let watched: Set<String> = ["watched", "watched-downloading", "watched-other", "watched-movie"]
        let result = Monitoring.watchedToDelete(records: records, seriesIds: ["show"], held: []) {
            watched.contains($0.id)
        }
        XCTAssertEqual(result.ids, ["watched"])
        XCTAssertFalse(result.deferred)

        XCTAssertTrue(Monitoring.watchedToDelete(records: records, seriesIds: [], held: []) { _ in true }.ids.isEmpty)
    }

    func testAWatchedDownloadWhoseProgressIsUnsentWaitsForTheSync() {
        // The sync failed, so the server doesn't know "s2e1" was watched yet.
        let records = [record("s1e3"), record("s2e1")]
        let result = Monitoring.watchedToDelete(
            records: records, seriesIds: ["show"], held: [], unsent: ["s2e1-leaf"]
        ) { _ in true }
        XCTAssertEqual(result.ids, ["s1e3"])
        XCTAssertFalse(result.deferred)
    }

    // MARK: Retention in a scope's saved state

    private func store(records: [DownloadRecord], rules: [MonitoredSeries],
                       progress: [String: SavedProgress] = [:], queued: [String] = []) -> DownloadStoreFile {
        var state = DownloadStoreFile.empty
        state.records = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        state.subscriptions = rules
        state.localProgress = progress
        state.progressQueue = queued.map {
            DownloadEngine.QueuedProgress(id: UUID(), mediaItemId: $0, position: 100, duration: 100,
                                          updatedAt: Date(timeIntervalSince1970: 50), attempts: 0, positionSent: nil)
        }
        return state
    }

    private func finished(at seconds: TimeInterval) -> SavedProgress {
        SavedProgress(position: 100, duration: 100, completed: true, updatedAt: Date(timeIntervalSince1970: seconds))
    }

    func testRetentionDeletesOnlyWhatTheSavedStateSaysIsWatched() {
        // Registered at 0 (the fixture's date); finished at 10.
        let state = store(
            records: [record("watched"), record("unwatched"), record("other", series: "other")],
            rules: [rule(deleteWatched: true)],
            progress: ["watched-leaf": finished(at: 10), "other-leaf": finished(at: 10)]
        )
        XCTAssertEqual(Monitoring.retention(in: state, held: []).ids, ["watched"])
        // A rule that keeps watched episodes, or a Silo subscription, deletes nothing.
        var keeping = state
        keeping.subscriptions = [rule(deleteWatched: false), rule("other", deleteWatched: true, mode: "all")]
        XCTAssertTrue(Monitoring.retention(in: keeping, held: []).ids.isEmpty)
    }

    func testRetentionKeepsADownloadWhoseProgressIsQueuedOrHeld() {
        let state = store(
            records: [record("queued"), record("playing"), record("done")],
            rules: [rule(deleteWatched: true)],
            progress: ["queued-leaf": finished(at: 10), "playing-leaf": finished(at: 10), "done-leaf": finished(at: 10)],
            queued: ["queued-leaf"]
        )
        let result = Monitoring.retention(in: state, held: ["playing"])
        XCTAssertEqual(result.ids, ["done"])
        XCTAssertTrue(result.deferred, "The held one is judged again when the player lets go")
    }

    func testAnEpisodeDownloadedAgainIsntDeletedForAnEarlierWatch() {
        // Watched at 10, deleted, marked unwatched on the server, then
        // downloaded again at 20: the old note doesn't count for the new copy.
        var again = record("again")
        again.registeredAt = Date(timeIntervalSince1970: 20)
        let state = store(records: [again], rules: [rule(deleteWatched: true)],
                          progress: ["again-leaf": finished(at: 10)])
        XCTAssertTrue(Monitoring.retention(in: state, held: []).ids.isEmpty)

        // Watched again after this download, it goes.
        var rewatched = state
        rewatched.localProgress["again-leaf"] = finished(at: 30)
        XCTAssertEqual(Monitoring.retention(in: rewatched, held: []).ids, ["again"])
    }

    func testAnEmbyEpisodeFiledUnderAnotherSeriesItemStillBelongsToItsRule() {
        // Asked for from series "show"; Emby's manifest names "show-part-2".
        var split = record("split")
        split.seriesId = "show-part-2"
        XCTAssertTrue(Monitoring.belongs(split, toSeries: "show"))
        XCTAssertTrue(Monitoring.belongs(split, toSeries: "show-part-2"))
        XCTAssertFalse(Monitoring.belongs(split, toSeries: "other"))
        // A movie's content id is itself, never a series.
        XCTAssertFalse(Monitoring.belongs(record("movie", series: nil), toSeries: "movie"))

        let state = store(records: [split], rules: [rule(deleteWatched: true)],
                          progress: ["split-leaf": finished(at: 10)])
        XCTAssertEqual(Monitoring.retention(in: state, held: []).ids, ["split"])
    }

    /// The pass after a failed sync: the download that was kept still tells
    /// the window where the viewer is, so later episodes are asked for, not
    /// earlier ones. This checks the window's side; the deletion rule that
    /// keeps the download is checked above.
    func testAKeptDownloadWithUnsentProgressStillMovesTheWindow() async throws {
        let rules = [rule("show", keep: 2)]
        let world = try world(rules: rules)
        // The server counts nothing in season 3, but S03E01 was finished
        // offline and its record is still on the device.
        world.finishedHere = ["show:3"]
        world.existing["s3e1"] = .kept

        let pass = Monitoring.Pass(
            rules: rules,
            seasons: { world.seasons[$0] ?? [] },
            episodes: { series, season in world.episodes[series]?[season] ?? [] },
            isCurrent: { true }, ruleIsActive: { _ in true }, networkAllows: { true },
            existing: { world.existing[$0.contentId] ?? .none },
            // The real check: the server's state, or a finish here that the
            // device still tracks through the record or the queue.
            isWatched: { $0.userData?.played == true || $0.contentId == "s3e1" },
            finishedHereInSeason: { world.finishedHere.contains("\($0):\($1)") },
            request: { rule, episodes in
                world.requested.append((rule.seriesId, episodes.map(\.contentId)))
                return episodes.count
            }
        )
        _ = await pass.run()

        XCTAssertEqual(world.requested.first?.ids, ["s3e2"])
        XCTAssertFalse(world.requested.contains { $0.ids.contains("s2e2") })
    }

    func testADownloadAPlayerHasOpenWaits() {
        let records = [record("playing"), record("done")]
        let result = Monitoring.watchedToDelete(records: records, seriesIds: ["show"], held: ["playing"]) { _ in true }
        XCTAssertEqual(result.ids, ["done"])
        XCTAssertTrue(result.deferred)
    }

    // MARK: Rules

    func testOnlyActiveDeviceRulesDownload() {
        let rules = [
            rule("a"),
            rule("b", active: false),
            rule("c", keep: nil),
            rule("d", keep: 0),
            rule("silo", mode: MonitoringRule.everySeason.rawValue),
        ]
        XCTAssertEqual(Monitoring.activeRules(rules).map(\.seriesId), ["a"])
    }

    func testANewRuleIsADeviceRule() {
        let made = Monitoring.makeRule(seriesId: "show", seriesTitle: "Show", keepUnwatched: 0, deleteWatched: true,
                                       maxStorageBytes: -5)
        XCTAssertTrue(made.id.hasPrefix("device-"))
        XCTAssertEqual(made.mode, "next_unwatched")
        XCTAssertEqual(made.keepUnwatched, 1)
        XCTAssertEqual(made.maxStorageBytes, 0)
        XCTAssertTrue(made.active)
        XCTAssertTrue(Monitoring.isDeviceRule(made))
        XCTAssertEqual(made.ruleTitle, "Next 1 Unwatched Episode")
        XCTAssertEqual(rule(keep: 5).ruleTitle, "Next 5 Unwatched Episodes")
    }

    func testThePickerKeepsACountThatIsNotAChoice() {
        XCTAssertEqual(Monitoring.keepChoices(including: 3), [1, 2, 3, 5, 10])
        XCTAssertEqual(Monitoring.keepChoices(including: 7), [1, 2, 3, 5, 7, 10])
    }

    // MARK: Silo is untouched

    func testSiloSubscriptionsAreNeverDeviceRules() {
        XCTAssertFalse(Monitoring.applies(to: .silo))
        XCTAssertTrue(Monitoring.applies(to: .emby))
        XCTAssertTrue(Monitoring.applies(to: .jellyfin))
        XCTAssertFalse(MonitoringRule.serverRules.contains(.nextUnwatched))
        XCTAssertEqual(MonitoringRule.serverRules, [.everySeason, .upcomingOnly, .latestSeasonOnward, .chosenSeasons])
        for mode in MonitoringRule.serverRules {
            XCTAssertFalse(Monitoring.isDeviceRule(rule(mode: mode.rawValue)))
        }
        XCTAssertTrue(Monitoring.activeRules([rule(mode: "all"), rule(mode: "future")]).isEmpty)
    }

    func testTheServersMirrorKeepsNoCountAndItsOwnTitle() {
        var saved: [MonitoredSeries] = []
        DownloadEngine.MonitoringRules.mirror(
            DownloadEngine.ServerSubscription(
                id: "subscription-1", seriesId: "series-1", mode: "latest_season", targetSeason: nil,
                seasonNumbers: nil, deleteWatched: true, maxStorageBytes: 0, active: true, createdAt: nil,
                updatedAt: nil
            ),
            seriesTitle: "Series", into: &saved
        )
        XCTAssertNil(saved.first?.keepUnwatched)
        XCTAssertEqual(saved.first?.ruleTitle, "Latest Season & Newer")
        XCTAssertFalse(Monitoring.isDeviceRule(saved[0]))
    }

    func testSavedSubscriptionsFromBeforeTheCountStillRead() throws {
        let json = #"""
        {"id":"subscription-1","seriesId":"series-1","mode":"all","deleteWatched":false,
         "maxStorageBytes":0,"active":true}
        """#
        let decoded = try JSONDecoder().decode(MonitoredSeries.self, from: Data(json.utf8))
        XCTAssertNil(decoded.keepUnwatched)
        XCTAssertEqual(decoded.mode, "all")

        let device = rule(keep: 5)
        let roundTrip = try JSONDecoder().decode(MonitoredSeries.self, from: JSONEncoder().encode(device))
        XCTAssertEqual(roundTrip, device)
    }

    // MARK: Quality

    func testARuleAsksForItsQualityAndNeverForALargerOne() throws {
        let offered = DownloadFormat.allCases.map(\.rawValue)
        func made(_ quality: String?) -> MonitoredSeries {
            Monitoring.makeRule(seriesId: "show", seriesTitle: "Show", keepUnwatched: 3, deleteWatched: false,
                                maxStorageBytes: 0, quality: quality)
        }
        XCTAssertEqual(Monitoring.quality(of: rule(), offered: offered), "original", "rules from before keep Original")
        XCTAssertEqual(Monitoring.quality(of: rule(), offered: ["original"]), "original")
        XCTAssertEqual(Monitoring.quality(of: made("5mbps"), offered: offered), "5mbps")
        XCTAssertNil(Monitoring.quality(of: made("5mbps"), offered: ["original"]),
                     "it waits while the server won't make smaller copies")

        // Original is saved as it was before the choice.
        XCTAssertNil(made("original").quality)
        let smaller = made("5mbps")
        var changed = smaller
        XCTAssertEqual(changed, smaller)
        changed.quality = "2mbps"
        XCTAssertNotEqual(changed, smaller, "a changed rule stops the pass that runs the old one")
        let saved = try JSONDecoder().decode(MonitoredSeries.self, from: JSONEncoder().encode(made("5mbps")))
        XCTAssertEqual(saved.quality, "5mbps")
    }

    // MARK: Preferences

    func testTheDefaultCountIsThreeAndStaysWithItsProfile() throws {
        let suiteName = "vivid.tests.device-monitoring.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = DownloadSettings(defaults: defaults)
        XCTAssertEqual(settings.monitoringKeepUnwatchedByDefault, 3)

        settings.load(scope: "emby:server/profile-a")
        settings.monitoringKeepUnwatchedByDefault = 5
        settings.load(scope: "emby:server/profile-b")
        XCTAssertEqual(settings.monitoringKeepUnwatchedByDefault, 3)
        settings.load(scope: "emby:server/profile-a")
        XCTAssertEqual(settings.monitoringKeepUnwatchedByDefault, 5)

        // A broken saved value falls back to the default.
        defaults.set(0, forKey: "downloads.profile.jellyfin:server/profile-c.downloads.defaultKeepUnwatched")
        settings.load(scope: "jellyfin:server/profile-c")
        XCTAssertEqual(settings.monitoringKeepUnwatchedByDefault, 3)
    }

    // MARK: A pass

    /// A fake server and device for one pass. Seasons and episodes come from
    /// the dictionaries; requests are recorded and, when `registers`, become
    /// kept downloads, as the real registration does.
    private final class World {
        var seasons: [String: [Season]] = [:]
        var episodes: [String: [Int: [EpisodeListItem]]] = [:]
        var failingSeries: Set<String> = []
        var existing: [String: Monitoring.Existing] = [:]
        var activeRuleIds: Set<String> = []
        var current = true
        var online = true
        var registers = true
        var requested: [(series: String, ids: [String])] = []
        var episodeReads: [(series: String, season: Int)] = []
        /// Seasons with an episode finished on the device, as "series:season".
        var finishedHere: Set<String> = []
        /// Runs after each season's episodes are read.
        var afterEpisodes: () -> Void = {}
        /// Runs after the seasons of a series are read.
        var afterSeasons: (String) -> Void = { _ in }
    }

    private func pass(_ rules: [MonitoredSeries], in world: World) -> Monitoring.Pass {
        Monitoring.Pass(
            rules: rules,
            seasons: { series in
                if world.failingSeries.contains(series) { throw URLError(.timedOut) }
                defer { world.afterSeasons(series) }
                return world.seasons[series] ?? []
            },
            episodes: { series, season in
                world.episodeReads.append((series, season))
                defer { world.afterEpisodes() }
                return world.episodes[series]?[season] ?? []
            },
            isCurrent: { world.current },
            ruleIsActive: { world.activeRuleIds.contains($0.id) },
            networkAllows: { world.online },
            existing: { world.existing[$0.contentId] ?? .none },
            isWatched: { $0.userData?.played == true },
            finishedHereInSeason: { world.finishedHere.contains("\($0):\($1)") },
            request: { rule, episodes in
                world.requested.append((rule.seriesId, episodes.map(\.contentId)))
                guard world.registers else { return 0 }
                for episode in episodes { world.existing[episode.contentId] = .kept }
                return episodes.count
            }
        )
    }

    private func world(rules: [MonitoredSeries]) throws -> World {
        let world = World()
        world.activeRuleIds = Set(rules.map(\.id))
        for rule in rules {
            // Each series' episodes have their own ids; "show" keeps the plain ones.
            let prefix = rule.seriesId == "show" ? "" : rule.seriesId + "-"
            world.seasons[rule.seriesId] = try [season(1, played: true), season(2, watched: 1), season(3)]
            world.episodes[rule.seriesId] = try [
                1: [episode(1, 1, played: true, prefix: prefix), episode(1, 2, played: true, prefix: prefix)],
                2: [episode(2, 1, played: true, prefix: prefix), episode(2, 2, prefix: prefix),
                    episode(2, 3, prefix: prefix)],
                3: [episode(3, 1, prefix: prefix), episode(3, 2, prefix: prefix)],
            ]
        }
        return world
    }

    func testAPassAsksForEachRulesMissingEpisodes() async throws {
        let rules = [rule("show"), rule("other", keep: 1)]
        let world = try world(rules: rules)
        world.existing["s2e2"] = .kept

        let outcome = await pass(rules, in: world).run()

        XCTAssertEqual(world.requested.map(\.series), ["show", "other"])
        // S02E02 is already downloaded and fills the first place.
        XCTAssertEqual(world.requested.first?.ids, ["s2e3", "s3e1"])
        XCTAssertEqual(world.requested.last?.ids, ["other-s2e2"])
        XCTAssertEqual(outcome.added, 3)
        XCTAssertEqual(outcome.seriesTitles, ["Show", "Other"])
        XCTAssertFalse(outcome.stopped)
        // Season 1 was watched to the end, so it isn't read.
        XCTAssertFalse(world.episodeReads.contains { $0.season == 1 })
    }

    func testASecondPassAsksForNothingAgain() async throws {
        let rules = [rule("show")]
        let world = try world(rules: rules)

        _ = await pass(rules, in: world).run()
        XCTAssertEqual(world.requested.count, 1)
        let second = await pass(rules, in: world).run()

        XCTAssertEqual(world.requested.count, 1, "Nothing is asked for twice")
        XCTAssertEqual(second.added, 0)
    }

    func testAPassReadsNoFurtherThanItNeeds() async throws {
        let rules = [rule("show", keep: 1)]
        let world = try world(rules: rules)

        _ = await pass(rules, in: world).run()

        // Season 2 fills the window and season 3 has nothing watched.
        XCTAssertEqual(world.episodeReads.map(\.season), [2])
        XCTAssertEqual(world.requested.first?.ids, ["s2e2"])
    }

    func testAPassReadsOnWhenALaterSeasonHasWatchedEpisodes() async throws {
        let rules = [rule("show", keep: 1)]
        let world = try world(rules: rules)
        world.seasons["show"] = try [season(1, played: true), season(2, watched: 1), season(3, watched: 1)]
        world.episodes["show"]?[3] = try [episode(3, 1, played: true), episode(3, 2)]

        _ = await pass(rules, in: world).run()

        XCTAssertEqual(world.episodeReads.map(\.season), [2, 3])
        XCTAssertEqual(world.requested.first?.ids, ["s3e2"])
    }

    func testAnEpisodeFinishedOfflineInALaterSeasonIsReadToo() async throws {
        let rules = [rule("show", keep: 1)]
        let world = try world(rules: rules)
        // S03E01 was finished offline and the server doesn't know yet.
        world.finishedHere = ["show:3"]

        _ = await pass(rules, in: world).run()

        XCTAssertEqual(world.episodeReads.map(\.season), [2, 3])
    }

    func testLosingWiFiBetweenSeasonReadsStopsReadingTheCatalogue() async throws {
        let rules = [rule("show", keep: 5)]
        let world = try world(rules: rules)
        world.afterEpisodes = { world.online = false }

        let outcome = await pass(rules, in: world).run()

        XCTAssertTrue(outcome.stopped)
        XCTAssertEqual(world.episodeReads.map(\.season), [2], "No further season is read off Wi-Fi")
        XCTAssertTrue(world.requested.isEmpty)
    }

    func testAScopeChangeStopsThePassBeforeAnythingIsAskedFor() async throws {
        let rules = [rule("show"), rule("other")]
        let world = try world(rules: rules)
        // The account or profile switches while the first series is read.
        world.afterSeasons = { _ in world.current = false }

        let outcome = await pass(rules, in: world).run()

        XCTAssertTrue(outcome.stopped)
        XCTAssertTrue(world.requested.isEmpty)
        XCTAssertTrue(world.episodeReads.isEmpty)
        XCTAssertEqual(outcome.added, 0)
    }

    func testLosingWiFiStopsThePass() async throws {
        let rules = [rule("show"), rule("other")]
        let world = try world(rules: rules)
        world.online = false

        let outcome = await pass(rules, in: world).run()

        XCTAssertTrue(outcome.stopped)
        XCTAssertTrue(world.requested.isEmpty)
    }

    func testARuleStoppedDuringThePassIsSkipped() async throws {
        let rules = [rule("show"), rule("other")]
        let world = try world(rules: rules)
        world.afterSeasons = { series in
            if series == "show" { world.activeRuleIds.remove("rule-show") }
        }

        let outcome = await pass(rules, in: world).run()

        XCTAssertEqual(world.requested.map(\.series), ["other"])
        XCTAssertFalse(outcome.stopped)
    }

    func testASeriesThatCantBeReadAsksForNothingAndTheRestCarryOn() async throws {
        let rules = [rule("show"), rule("other")]
        let world = try world(rules: rules)
        world.failingSeries = ["show"]

        let outcome = await pass(rules, in: world).run()

        XCTAssertEqual(world.requested.map(\.series), ["other"])
        XCTAssertFalse(outcome.stopped)
    }

    func testARegistrationThatAddsNothingIsNotAnnounced() async throws {
        let rules = [rule("show")]
        let world = try world(rules: rules)
        world.registers = false

        let outcome = await pass(rules, in: world).run()

        XCTAssertEqual(world.requested.count, 1)
        XCTAssertEqual(outcome.added, 0)
        XCTAssertTrue(outcome.seriesTitles.isEmpty)
    }
}
