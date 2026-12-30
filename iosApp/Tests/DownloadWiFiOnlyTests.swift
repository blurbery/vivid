// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import Network
import XCTest
@testable import Vivid

/// Download over Wi-Fi Only on a Personal Hotspot and in Low Data Mode, what
/// a held download says, and Use Mobile Data for one of them.
///
/// Every test has its own manager, server ID and transfer session. Resume
/// data comes from a small server on this device; nothing else is contacted.
@MainActor
final class DownloadWiFiOnlyTests: XCTestCase {
    private typealias Disk = DownloadEngine.Disk
    private typealias Request = DownloadEngine.TransferRequest
    private typealias Live = DownloadEngine.Transfers.LiveTransfer

    private let server = UUID().uuidString
    private var scope: DownloadScope { DownloadScope(serverId: server, profileId: "a") }
    private var viewer = DownloadScope(serverId: "", profileId: "")
    private var managers: [DownloadManager] = []

    override func tearDown() async throws {
        for manager in managers { manager.deactivate() }
        managers = []
        try? FileManager.default.removeItem(at: Disk.scopeDirectory(scope).deletingLastPathComponent())
        try await super.tearDown()
    }

    // MARK: Fixtures

    private func film(_ id: String = "film", bytes: Int64 = 0, wifiOnly: Bool? = true) -> DownloadRecord {
        var film = DownloadRecord(
            id: id, contentId: id, episodeId: nil, mediaFileId: 1, format: "original", serverStatus: "ready",
            localStatus: .downloading, fileSize: 10_000, bytesDownloaded: bytes,
            registeredAt: Date(timeIntervalSinceReferenceDate: 1_000)
        )
        film.taskIdentifier = 7
        film.isWiFiOnlyTransfer = wifiOnly
        return film
    }

    /// `isAllowed` is the account's download permission.
    private func opened(_ films: [DownloadRecord], isOnMobileData: Bool = true, isAllowed: Bool = true) async throws -> DownloadManager {
        var state = DownloadStoreFile.empty
        state.capability = DownloadCapability(
            enabled: true, downloadAllowed: isAllowed, qualityPresets: ["original"], transcodeEnabled: false,
            transcodeUserAllowed: false, seasonDownload: true, seriesMonitoring: false, monitoringModes: []
        )
        for film in films { state.records[film.id] = film }
        try JSONEncoder().encode(state).write(to: Disk.storeFile(scope))
        viewer = scope
        let manager = DownloadManager(
            store: DownloadEngine.Store(), transfers: DownloadEngine.Transfers(configuration: .ephemeral),
            activeScope: { [unowned self] in viewer }, notifications: NotificationCenter()
        )
        manager.isOnMobileData = { isOnMobileData }
        manager.isOnCellular = { isOnMobileData }
        manager.isServerReachable = { true }
        manager.liveTransfer = { _, record in Live(bytes: record.bytesDownloaded, rule: .wifiOnly) }
        managers.append(manager)
        let loaded = await manager.activateScopeIfNeeded()
        XCTAssertTrue(loaded)
        return manager
    }

    /// Use Mobile Data, and yes to losing what has arrived.
    private func agree(to id: String, in manager: DownloadManager) async {
        let question = await manager.useMobileData(recordId: id)
        if let question { await manager.useMobileData(recordId: id, answered: question) }
    }

    private func saved(by manager: DownloadManager) async throws -> DownloadStoreFile {
        await withCheckedContinuation { continuation in
            manager.enqueueStoreChange { continuation.resume() }
        }
        return try JSONDecoder().decode(DownloadStoreFile.self, from: Data(contentsOf: Disk.storeFile(scope)))
    }

    // MARK: The request

    func testWiFiOnlyKeepsOffHotspotsAndLowDataMode() throws {
        var request = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1/file")))
        Request.setMobileData(false, on: &request)
        XCTAssertFalse(request.allowsCellularAccess)
        XCTAssertFalse(request.allowsExpensiveNetworkAccess, "a Personal Hotspot is Wi-Fi to an iPad")
        XCTAssertFalse(request.allowsConstrainedNetworkAccess)

        Request.setMobileData(true, on: &request)
        XCTAssertTrue(request.allowsCellularAccess)
        XCTAssertTrue(request.allowsExpensiveNetworkAccess)
        XCTAssertTrue(request.allowsConstrainedNetworkAccess)
    }

    /// Resume data carries the request it began with, with the rule an
    /// earlier version gave it.
    func testATransferContinuesOnlyUnderTheRuleItWasStartedWith() async throws {
        let media = try PartialMediaServer()
        let url = try await media.start()
        defer { media.stop() }

        func part(_ change: (inout URLRequest) -> Void) async throws -> Data {
            var request = URLRequest(url: url)
            change(&request)
            let transfers = DownloadEngine.Transfers(configuration: .ephemeral)
            let task = transfers.start(request, description: nil)
            for await event in transfers.events {
                if case .progress(_, let written, _, _) = event, written > 0 { break }
                if case .failed(_, _, _, let message, _, _) = event { throw TransferFailed(message: message) }
            }
            let data = await transfers.pause(task)
            return try XCTUnwrap(data, "the local server's transfers can be resumed")
        }
        func resumed(_ data: Data, allowsMobileData: Bool) async -> DownloadEngine.Transfers.Resumed {
            let transfers = DownloadEngine.Transfers(configuration: .ephemeral)
            let answer = transfers.resume(from: data, description: nil, allowsCellular: allowsMobileData)
            if case .started(let task, _) = answer { await transfers.cancel(task) }
            return answer
        }
        func isRefused(_ answer: DownloadEngine.Transfers.Resumed) -> Bool {
            if case .refused = answer { true } else { false }
        }
        func rule(_ answer: DownloadEngine.Transfers.Resumed) -> DownloadEngine.Transfers.NetworkRule? {
            if case .started(_, let rule) = answer { rule } else { nil }
        }

        let strict = try await part { Request.setMobileData(false, on: &$0) }
        var answer = await resumed(strict, allowsMobileData: false)
        XCTAssertEqual(rule(answer), .wifiOnly, "the progress made is kept")
        answer = await resumed(strict, allowsMobileData: true)
        XCTAssertEqual(rule(answer), .wifiOnly, "still held to Wi-Fi with the setting off")

        // Made as 1.47 and earlier made it: only cellular is ruled out.
        let earlier = try await part { $0.allowsCellularAccess = false }
        answer = await resumed(earlier, allowsMobileData: false)
        XCTAssertEqual(rule(answer), .notCellular, "what arrived before the update is kept")
        answer = await resumed(earlier, allowsMobileData: true)
        XCTAssertEqual(rule(answer), .notCellular)

        let open = try await part { Request.setMobileData(true, on: &$0) }
        answer = await resumed(open, allowsMobileData: false)
        XCTAssertTrue(isRefused(answer))
        answer = await resumed(open, allowsMobileData: true)
        XCTAssertEqual(rule(answer), .any)
    }

    /// The whole way: a download paused in an earlier version, on disk as it
    /// left it, asks the server for the rest once this one opens it.
    func testAPausedDownloadFromAnEarlierVersionContinues() async throws {
        let media = try PartialMediaServer()
        let url = try await media.start()
        defer { media.stop() }
        var request = URLRequest(url: url)
        request.allowsCellularAccess = false
        let earlier = DownloadEngine.Transfers(configuration: .ephemeral)
        let task = earlier.start(request, description: nil)
        for await event in earlier.events {
            if case .progress(_, let written, _, _) = event, written > 0 { break }
            if case .failed(_, _, _, let message, _, _) = event { throw TransferFailed(message: message) }
        }
        let paused = await earlier.pause(task)
        let data = try XCTUnwrap(paused)

        var film = film(bytes: 900, wifiOnly: nil)
        film.localStatus = .paused
        film.taskIdentifier = nil
        film.resumeDataFilename = Disk.resumeFileName
        let file = Disk.file(Disk.resumeFileName, scope: scope, downloadId: film.id)
        try data.write(to: file)
        let manager = try await opened([film], isOnMobileData: false)
        manager.resumeTransfer(recordId: film.id)

        let resumed = try XCTUnwrap(manager.file.records[film.id])
        XCTAssertEqual(resumed.localStatus, .downloading)
        XCTAssertNotNil(resumed.taskIdentifier)
        XCTAssertEqual(resumed.bytesDownloaded, 900)
        try await eventually { media.requests.count == 2 }
        let offset = try XCTUnwrap(media.ranges.last ?? nil, "only the rest is asked for")
        XCTAssertGreaterThan(offset, 0)
        // The bytes from before the update count, and more come after them.
        try await eventually { (manager.file.records[film.id]?.bytesDownloaded ?? 0) > offset }
        XCTAssertEqual(media.requests.count, 2)
        XCTAssertEqual(manager.file.records[film.id]?.allowsHotspot, true)
        manager.remove(recordId: film.id)
    }

    // MARK: Saying why

    func testOnlyATransferHeldToWiFiWaitsForIt() {
        func waits(_ record: DownloadRecord, mobile: Bool = true, cellular: Bool = true, moving: Bool = false,
                   setting: Bool = true) -> Bool {
            record.waitsForWiFi(isOnMobileData: mobile, isOnCellular: cellular, isMoving: moving, wifiOnly: setting)
        }
        XCTAssertTrue(waits(film()))
        XCTAssertTrue(waits(film(bytes: 900)), "Wi-Fi went part way through")
        XCTAssertTrue(waits(film(), setting: false), "the system still holds it to Wi-Fi")
        XCTAssertFalse(waits(film(), mobile: false), "on Wi-Fi, or with no network at all, that isn't why")
        XCTAssertFalse(waits(film(), moving: true))
        XCTAssertFalse(waits(film(wifiOnly: false)), "the server is just slow")

        var film = film()
        film.taskIdentifier = nil
        XCTAssertFalse(waits(film), "waiting for its next try")
        for status in [LocalDownloadStatus.paused, .preparing, .queued, .failed, .completed] {
            film = self.film()
            film.localStatus = status
            XCTAssertFalse(waits(film), "\(status)")
        }

        // On a hotspot or in Low Data Mode only a new one waits: an earlier
        // version's may use it, whether it's running or was resumed since.
        XCTAssertTrue(waits(self.film(), cellular: false))
        XCTAssertFalse(waits(self.film(wifiOnly: nil), cellular: false))
        var resumed = self.film()
        resumed.take(.notCellular)
        XCTAssertFalse(waits(resumed, cellular: false))
        XCTAssertTrue(waits(resumed))
        resumed.take(.wifiOnly)
        XCTAssertTrue(waits(resumed, cellular: false))

        // Started by an earlier version, which didn't say.
        XCTAssertTrue(waits(self.film(wifiOnly: nil)))
        XCTAssertFalse(waits(self.film(wifiOnly: nil), setting: false))
    }

    func testTheLiveActivitySaysSoOnlyWhenNothingElseMoves() {
        func state(waiting: Set<String>) -> DownloadActivityAttributes.ContentState {
            DownloadLiveActivityController.state(active: [film("a"), film("b")], finishedCount: 0, waitingForWiFi: waiting,
                                                 totalRate: 0, hidesTitles: false)
        }
        XCTAssertEqual(state(waiting: ["a", "b"]).waitsForWiFi, true)
        XCTAssertNil(state(waiting: ["a"]).waitsForWiFi)
        XCTAssertNil(state(waiting: []).waitsForWiFi)
        XCTAssertFalse(DownloadLiveActivityController.progressOnly(from: state(waiting: []), to: state(waiting: ["a", "b"])),
                       "shown at once")
    }

    func testAnActivityFromAnEarlierBuildStillReads() throws {
        let json = #"{"phase":"downloading","title":"A","fraction":0.5,"bytesDownloaded":1,"bytesExpected":2,"completedCount":0,"totalCount":1}"#
        let state = try JSONDecoder().decode(DownloadActivityAttributes.ContentState.self, from: Data(json.utf8))
        XCTAssertNil(state.waitsForWiFi)
    }

    // MARK: Use Mobile Data

    func testUseMobileDataIsForOneDownloadAndKeptThroughARelaunch() async throws {
        let manager = try await opened([film("one", bytes: 900), film("two", bytes: 900)])
        let resumeFile = Disk.file(Disk.resumeFileName, scope: scope, downloadId: "one")
        try Data([1]).write(to: resumeFile)
        manager.file.records["one"]?.resumeDataFilename = Disk.resumeFileName

        let asked = await manager.useMobileData(recordId: "one")
        XCTAssertEqual(asked?.bytes, 900)
        XCTAssertNil(manager.file.records["one"]?.usesMobileData, "not before the answer")
        await manager.useMobileData(recordId: "one", answered: asked)

        let state = try await saved(by: manager)
        let one = try XCTUnwrap(state.records["one"])
        XCTAssertEqual(one.usesMobileData, true)
        XCTAssertEqual(one.bytesDownloaded, 0, "it starts again under its new rule")
        XCTAssertNil(one.taskIdentifier)
        XCTAssertNil(one.resumeDataFilename)
        XCTAssertFalse(FileManager.default.fileExists(atPath: resumeFile.path))
        XCTAssertTrue(manager.intentionalCancels.contains(7), "the old transfer's end isn't a failure")
        XCTAssertTrue(manager.mayUseMobileData(one))

        let two = try XCTUnwrap(state.records["two"])
        XCTAssertNil(two.usesMobileData)
        XCTAssertEqual(two.taskIdentifier, 7)
        XCTAssertEqual(two.bytesDownloaded, 900)
    }

    /// The first bytes can arrive between the tap and the check.
    func testNothingIsThrownAwayWithoutAsking() async throws {
        let manager = try await opened([film()])
        manager.liveTransfer = { [weak manager] _, _ in
            manager?.file.records["film"]?.bytesDownloaded = 500
            return Live(bytes: 700, rule: .wifiOnly)
        }
        let question = await manager.useMobileData(recordId: "film")
        XCTAssertEqual(question?.bytes, 700)
        XCTAssertEqual(manager.file.records["film"]?.taskIdentifier, 7)
        XCTAssertNil(manager.file.records["film"]?.usesMobileData)
        // More came while the question was up.
        manager.liveTransfer = { _, _ in Live(bytes: 800, rule: .wifiOnly) }
        let again = await manager.useMobileData(recordId: "film", answered: question)
        XCTAssertEqual(again?.bytes, 800, "asked again")
        XCTAssertEqual(manager.file.records["film"]?.taskIdentifier, 7)
        let left = await manager.useMobileData(recordId: "film", answered: again)
        XCTAssertNil(left)
        XCTAssertNil(manager.file.records["film"]?.taskIdentifier)
    }

    /// The question was about the file the server had then.
    func testAnAnswerIsOnlyForTheFileItWasAskedAbout() async throws {
        for change in [{ $0.revision = 2 }, { $0.mediaFileId = 2 }, { $0.format = "2mbps" }, { $0.taskIdentifier = 8 }]
            as [(inout DownloadRecord) -> Void] {
            let manager = try await opened([film(bytes: 900)])
            let asked = await manager.useMobileData(recordId: "film")
            let question = try XCTUnwrap(asked)
            var replaced = film()
            change(&replaced)
            manager.file.records["film"] = replaced
            await manager.useMobileData(recordId: "film", answered: question)
            XCTAssertEqual(manager.file.records["film"], replaced, "it keeps to Wi-Fi")
        }
    }

    /// The server stopped offering downloads for a while, as during an update.
    func testAChoiceMadeWhileDownloadsWereAwayCountsOnceTheyAreBack() async throws {
        let manager = try await opened([film(bytes: 900), film("new")])
        manager.wifiOnlyIsOff = { _ in true }
        let capability = try XCTUnwrap(manager.file.capability)
        manager.takeDownloadCheck(.failure(HTTPError.http(statusCode: 404, body: nil)))
        XCTAssertTrue(manager.serverLostDownloads)
        await agree(to: "film", in: manager)
        manager.followWiFiOnlyTurnedOff()
        await manager.wifiOnlyLook?.value
        for id in ["film", "new"] { XCTAssertEqual(manager.file.records[id]?.taskIdentifier, 7, id) }
        manager.takeDownloadCheck(.success(capability))
        try await eventually { ["film", "new"].allSatisfy { manager.file.records[$0]?.taskIdentifier == nil } }
    }

    /// Before downloads came back, someone else used Vivid.
    func testAChoiceMadeWhileDownloadsWereAwaySurvivesAProfileSwitch() async throws {
        // Nil is one an earlier version started.
        for wifiOnly in [true, nil] as [Bool?] {
            viewer = DownloadScope(serverId: "", profileId: "")
            let manager = try await opened([film(bytes: 900, wifiOnly: wifiOnly)])
            let capability = try XCTUnwrap(manager.file.capability)
            manager.takeDownloadCheck(.failure(HTTPError.http(statusCode: 404, body: nil)))
            await agree(to: "film", in: manager)
            viewer = DownloadScope(serverId: server, profileId: "b")
            _ = await manager.activateScopeIfNeeded()
            viewer = scope
            _ = await manager.activateScopeIfNeeded()
            let film = manager.file.records["film"]
            XCTAssertEqual(film?.taskIdentifier, 7, "not before the server offers downloads")
            XCTAssertEqual(film?.usesMobileData, true)
            manager.takeDownloadCheck(.success(capability))
            try await eventually { manager.file.records["film"]?.taskIdentifier == nil }
            manager.deactivate()
            _ = try await saved(by: manager)
        }
    }

    func testNothingIsLostWhenWiFiCameBackFirst() async throws {
        let manager = try await opened([film(bytes: 900)], isOnMobileData: false)
        await agree(to: "film", in: manager)
        XCTAssertNil(manager.file.records["film"]?.usesMobileData)
        XCTAssertEqual(manager.file.records["film"]?.bytesDownloaded, 900)
        XCTAssertEqual(manager.file.records["film"]?.taskIdentifier, 7)
    }

    /// It may have just finished, and its number can be another download's.
    func testATransferThatCantBeFoundIsNotStopped() async throws {
        let manager = try await opened([film(bytes: 900)])
        manager.liveTransfer = { _, _ in nil }
        await agree(to: "film", in: manager)
        let film = try await saved(by: manager).records["film"]
        XCTAssertEqual(film?.taskIdentifier, 7, "a late finish still finds its download")
        XCTAssertEqual(film?.bytesDownloaded, 900)
        XCTAssertEqual(film?.usesMobileData, true, "for when the next reconcile queues it")
        XCTAssertFalse(manager.intentionalCancels.contains(7))
    }

    func testATransferIsFoundOnlyByItsOwnDownload() async throws {
        let media = try PartialMediaServer()
        let url = try await media.start()
        defer { media.stop() }
        var request = URLRequest(url: url)
        Request.setMobileData(false, on: &request)
        let transfers = DownloadEngine.Transfers(configuration: .ephemeral)
        let task = transfers.start(request, description: "mine")
        let mine = await transfers.live(task, description: "mine")
        let another = await transfers.live(task, description: "another")
        // Versions before 0.33 gave none.
        let unlabelled = transfers.start(request, description: nil)
        let old = await transfers.live(unlabelled, description: "mine")
        await transfers.cancel(task)
        await transfers.cancel(unlabelled)
        XCTAssertEqual(mine?.rule, .wifiOnly)
        XCTAssertNil(another)
        XCTAssertEqual(old?.rule, .wifiOnly)
    }

    /// Finished after a profile switch, so nothing is reported to a server.
    func testTheChoiceEndsWithTheDownload() async throws {
        var film = film(wifiOnly: false)
        film.usesMobileData = true
        let manager = try await opened([film])
        viewer = DownloadScope(serverId: server, profileId: "b")
        _ = await manager.activateScopeIfNeeded()

        let staged = Disk.stagedFile(taskIdentifier: 987_654)
        try Data([1, 2, 3]).write(to: staged)
        let tag = DownloadTaskTag(serverId: scope.serverId, profileId: scope.profileId, recordId: "film")
        manager.redeliver(.finished(task: 7, staged: staged, status: 200, tag: tag))

        let finished = try await saved(by: manager).records["film"]
        XCTAssertEqual(finished?.localStatus, .completed)
        XCTAssertNil(finished?.usesMobileData)
        XCTAssertNil(finished?.isWiFiOnlyTransfer)
    }

    func testTurningWiFiOnlyOffStartsWhatHasReceivedNothing() async throws {
        let manager = try await opened([
            film("new"), film("part", bytes: 900), film("open", wifiOnly: false), film("behind"), film("gone"),
        ])
        // "behind" downloaded while its profile wasn't the one open.
        manager.liveTransfer = { _, record in
            ["new": 0, "part": 900, "open": 0, "behind": 800][record.id].map { Live(bytes: $0, rule: .wifiOnly) }
        }
        await manager.startAgainWhatWaitsForWiFi()
        for id in ["behind", "gone"] {
            XCTAssertEqual(manager.file.records[id]?.taskIdentifier, 7, id)
        }
        let behind = await manager.useMobileData(recordId: "behind")
        XCTAssertEqual(behind?.bytes, 800, "Use Mobile Data asks before throwing it away")
        XCTAssertEqual(manager.file.records["behind"]?.taskIdentifier, 7)
        XCTAssertNil(manager.file.records["new"]?.taskIdentifier, "handed over again")
        XCTAssertNil(manager.file.records["new"]?.usesMobileData, "it follows the setting")
        XCTAssertEqual(manager.file.records["part"]?.taskIdentifier, 7, "nothing downloaded is thrown away")
        XCTAssertEqual(manager.file.records["part"]?.bytesDownloaded, 900)
        XCTAssertEqual(manager.file.records["open"]?.taskIdentifier, 7)
    }

    func testNothingStartsAgainOnceDownloadsAreTurnedOff() async throws {
        let manager = try await opened([film()], isAllowed: false)
        await manager.startAgainWhatWaitsForWiFi()
        XCTAssertEqual(manager.file.records["film"]?.taskIdentifier, 7)

        let away = try await opened([film()])
        away.isServerReachable = { false }
        await away.startAgainWhatWaitsForWiFi()
        XCTAssertEqual(away.file.records["film"]?.taskIdentifier, 7, "it still starts by itself on Wi-Fi")
    }

    // MARK: A series at its storage limit

    private func fullSeries(_ record: DownloadRecord) async throws -> DownloadManager {
        var record = record
        record.type = "episode"
        record.seriesId = "show"
        var done = film("done")
        done.localStatus = .completed
        done.taskIdentifier = nil
        done.type = "episode"
        done.seriesId = "show"
        done.mediaFilename = "media.mp4"
        try Data([1]).write(to: Disk.file("media.mp4", scope: scope, downloadId: "done"))
        let manager = try await opened([record, done])
        manager.file.subscriptions = [MonitoredSeries(
            id: "rule", seriesId: "show", seriesTitle: "Show", mode: "all", targetSeason: nil, seasonNumbers: nil,
            deleteWatched: false, maxStorageBytes: 15_000, active: true
        )]
        let now = try XCTUnwrap(manager.file.records[record.id])
        XCTAssertTrue(manager.exceedsSeriesCap(now), "the fixture's limit is reached")
        return manager
    }

    /// It was let through already. Queued like the rest, it would never
    /// start: not now, and not on Wi-Fi either.
    func testAFullSeriesKeepsThePlaceOfWhatStartsAgain() async throws {
        let manager = try await fullSeries(film())
        await manager.startAgainWhatWaitsForWiFi()
        XCTAssertNil(manager.file.records["film"]?.taskIdentifier)
        XCTAssertEqual(manager.file.records["film"]?.localStatus, .fetchingAssets)
    }

    /// An older episode of the series waits in the queue for the room the
    /// newer one has.
    func testAnEpisodeInTheQueueCantTakeThePlaceOfOneStartingAgain() async throws {
        var older = film("older")
        older.registeredAt = Date(timeIntervalSinceReferenceDate: 1)
        older.localStatus = .queued
        older.taskIdentifier = nil
        var newer = film("newer")
        for keyPath in [\DownloadRecord.type, \.seriesId] {
            older[keyPath: keyPath] = "show"
            newer[keyPath: keyPath] = "show"
        }
        let manager = try await opened([])
        // Room for one of the two.
        manager.file.subscriptions = [MonitoredSeries(
            id: "rule", seriesId: "show", seriesTitle: "Show", mode: "all", targetSeason: nil, seasonNumbers: nil,
            deleteWatched: false, maxStorageBytes: 15_000, active: true
        )]
        manager.file.records = ["older": older, "newer": newer]
        await manager.startAgainWhatWaitsForWiFi()
        XCTAssertEqual(manager.file.records["newer"]?.localStatus, .fetchingAssets)
        XCTAssertEqual(manager.file.records["older"]?.localStatus, .queued)
        // Failing gives the place up.
        newer.localStatus = .failed
        newer.keepsPlace = true
        XCTAssertFalse(newer.hasPlaceInSeries)
        manager.file.records["newer"] = newer
        XCTAssertTrue(manager.file.retryFailed(recordId: "newer"))
        XCTAssertNil(manager.file.records["newer"]?.keepsPlace, "Retry waits for room like the rest")
    }

    func testUseMobileDataStartsEvenInAFullSeries() async throws {
        let manager = try await fullSeries(film())
        await agree(to: "film", in: manager)
        XCTAssertNil(manager.file.records["film"]?.taskIdentifier)
        XCTAssertEqual(manager.file.records["film"]?.localStatus, .fetchingAssets, "started, not queued for ever")
    }

    // MARK: A replaced file

    func testUseMobileDataEndsWhenTheServerReplacesTheFile() async throws {
        let manager = try await opened([])
        var film = film(wifiOnly: false)
        film.revision = 1
        film.usesMobileData = true
        func row(_ revision: Int) throws -> ServerDownloadRow {
            try JSONDecoder().decode(ServerDownloadRow.self, from: Data("""
                {"id":"film","contentId":"film","mediaFileId":1,"status":"ready","quality":"original","revision":\(revision)}
                """.utf8))
        }
        manager.merge(try row(1), into: &film)
        XCTAssertEqual(film.usesMobileData, true, "the same file")
        var listed = film
        manager.merge(try row(2), into: &listed)
        XCTAssertNil(listed.usesMobileData)

        // A retry can hear of it first, from the manifest.
        let manifest = try JSONDecoder().decode(OfflineManifest.self, from: Data("""
            {"downloadId":"film","contentId":"film","type":"movie","quality":"original","title":"Film",
             "mediaFileId":1,"revision":2}
            """.utf8))
        DownloadManager.copyDisplayFields(from: manifest, into: &film)
        XCTAssertNil(film.usesMobileData)

        // Without revisions only the quality tells: a small copy, now Original.
        var small = self.film(wifiOnly: false)
        small.format = "2mbps"
        small.usesMobileData = true
        func revisionless(_ quality: String) throws -> OfflineManifest {
            try JSONDecoder().decode(OfflineManifest.self, from: Data("""
                {"downloadId":"film","contentId":"film","type":"movie","quality":"\(quality)","title":"Film","mediaFileId":1}
                """.utf8))
        }
        DownloadManager.copyDisplayFields(from: try revisionless("2mbps"), into: &small)
        XCTAssertEqual(small.usesMobileData, true)
        DownloadManager.copyDisplayFields(from: try revisionless("original"), into: &small)
        XCTAssertNil(small.usesMobileData)
    }

    // MARK: One look per change of network

    func testChangesOfNetworkShareALook() async throws {
        let manager = try await opened([film()])
        manager.wifiOnlyIsOff = { _ in true }
        var looks = 0
        // Nothing is known to have arrived, though the transfer says so, so it
        // stays as it is and each look asks once.
        manager.liveTransfer = { [weak manager] _, _ in
            looks += 1
            // More changes while a look is under way get one more between them.
            if looks == 1 { for _ in 0..<5 { manager?.followWiFiOnlyTurnedOff() } }
            return Live(bytes: 800, rule: .wifiOnly)
        }
        for _ in 0..<5 { manager.followWiFiOnlyTurnedOff() }
        await manager.wifiOnlyLook?.value
        XCTAssertEqual(looks, 2)
        XCTAssertNil(manager.wifiOnlyLook)

        // Turned back on before the look begins.
        manager.followWiFiOnlyTurnedOff()
        manager.wifiOnlyIsOff = { _ in false }
        await manager.wifiOnlyLook?.value
        XCTAssertEqual(looks, 2)
    }

    private func eventually(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    /// With the setting off, only the transfer itself still tells.
    func testAnEarlierVersionsPartDownloadStillSaysItWaits() async throws {
        let manager = try await opened([film("held", bytes: 900, wifiOnly: nil), film("open", wifiOnly: nil)])
        manager.liveTransfer = { _, record in Live(bytes: record.bytesDownloaded, rule: record.id == "held" ? .notCellular : .any) }
        await manager.startAgainWhatWaitsForWiFi()
        XCTAssertEqual(manager.file.records["held"]?.isWiFiOnlyTransfer, true)
        XCTAssertEqual(manager.file.records["held"]?.bytesDownloaded, 900)
        XCTAssertEqual(manager.file.records["open"]?.isWiFiOnlyTransfer, false)
        XCTAssertEqual(manager.file.records["open"]?.taskIdentifier, 7)
    }
}

/// Answers every request with the first part of what it asks for of a large
/// file and leaves the connection open, so a download is cut short part way. Unchecked because
/// its state is only touched on `queue`.
private struct TransferFailed: Error {
    let message: String
}

private final class PartialMediaServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "VividTests.partialMedia")
    private var connections: [NWConnection] = []
    private var heads: [String] = []
    /// The text of each request so far.
    var requests: [String] { queue.sync { heads } }
    /// Where each asked to start, nil for the whole file.
    var ranges: [Int64?] {
        requests.map { head in
            head.range(of: #"(?<=Range: bytes=)\d+"#, options: .regularExpression).flatMap { Int64(head[$0]) }
        }
    }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            // Only read and written on `queue`, so the continuation resumes once.
            nonisolated(unsafe) var waiting = true
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, waiting else { return }
                switch state {
                case .ready:
                    guard let port = self.listener.port else { return }
                    waiting = false
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(port.rawValue)/media.mp4")!)
                case .failed(let error):
                    waiting = false
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                self.connections.append(connection)
                connection.start(queue: self.queue)
                self.readHead(from: connection) { [weak self] request in
                    self?.heads.append(request)
                    let start = request.range(of: #"(?<=Range: bytes=)\d+"#, options: .regularExpression).flatMap { Int(request[$0]) }
                    let total = 50_000_000
                    let head = "HTTP/1.1 \(start == nil ? "200 OK" : "206 Partial Content")\r\nContent-Type: video/mp4\r\n"
                        + "Content-Length: \(total - (start ?? 0))\r\n"
                        + (start.map { "Content-Range: bytes \($0)-\(total - 1)/\(total)\r\n" } ?? "")
                        + "Accept-Ranges: bytes\r\nETag: \"film\"\r\n\r\n"
                    connection.send(content: Data(head.utf8) + Data(count: 1_000_000), completion: .contentProcessed { _ in })
                }
            }
            listener.start(queue: queue)
        }
    }

    /// A request can arrive in more than one piece.
    private func readHead(from connection: NWConnection, so far: Data = Data(), then answer: @escaping @Sendable (String) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            let all = far + (data ?? Data())
            guard all.range(of: Data("\r\n\r\n".utf8)) == nil, all.count < 65_536, !isComplete, error == nil else {
                return answer(String(decoding: all, as: UTF8.self))
            }
            self?.readHead(from: connection, so: all, then: answer)
        }
    }

    func stop() {
        queue.sync {
            listener.cancel()
            connections.forEach { $0.cancel() }
            connections.removeAll()
        }
    }
}
