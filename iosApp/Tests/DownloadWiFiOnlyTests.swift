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
        manager.isServerReachable = { true }
        manager.liveTransfer = { _, record in Live(bytes: record.bytesDownloaded, isWiFiOnly: true) }
        managers.append(manager)
        let loaded = await manager.activateScopeIfNeeded()
        XCTAssertTrue(loaded)
        return manager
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
        XCTAssertFalse(Request.allowsMobileData(request))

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
                if case .failed(_, _, _, let message, _, _) = event { throw XCTSkip("The local server failed: \(message)") }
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
        func isWiFiOnly(_ answer: DownloadEngine.Transfers.Resumed) -> Bool? {
            if case .started(_, let isWiFiOnly) = answer { isWiFiOnly } else { nil }
        }

        let strict = try await part { Request.setMobileData(false, on: &$0) }
        var answer = await resumed(strict, allowsMobileData: false)
        XCTAssertEqual(isWiFiOnly(answer), true, "the progress made is kept")
        answer = await resumed(strict, allowsMobileData: true)
        XCTAssertEqual(isWiFiOnly(answer), true, "still held to Wi-Fi with the setting off")

        // An earlier version's Wi-Fi only.
        let earlier = try await part { $0.allowsCellularAccess = false }
        answer = await resumed(earlier, allowsMobileData: false)
        XCTAssertTrue(isRefused(answer), "it would carry on over a hotspot")

        let open = try await part { Request.setMobileData(true, on: &$0) }
        answer = await resumed(open, allowsMobileData: false)
        XCTAssertTrue(isRefused(answer))
        answer = await resumed(open, allowsMobileData: true)
        XCTAssertEqual(isWiFiOnly(answer), false)
    }

    // MARK: Saying why

    func testOnlyATransferHeldToWiFiWaitsForIt() {
        func waits(_ record: DownloadRecord, mobile: Bool = true, moving: Bool = false, setting: Bool = true) -> Bool {
            record.waitsForWiFi(isOnMobileData: mobile, isMoving: moving, wifiOnly: setting)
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

        await manager.useMobileData(recordId: "one")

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

    func testNothingIsLostWhenWiFiCameBackFirst() async throws {
        let manager = try await opened([film(bytes: 900)], isOnMobileData: false)
        await manager.useMobileData(recordId: "film")
        XCTAssertNil(manager.file.records["film"]?.usesMobileData)
        XCTAssertEqual(manager.file.records["film"]?.bytesDownloaded, 900)
        XCTAssertEqual(manager.file.records["film"]?.taskIdentifier, 7)
    }

    /// It may have just finished, and its number can be another download's.
    func testATransferThatCantBeFoundIsNotStopped() async throws {
        let manager = try await opened([film(bytes: 900)])
        manager.liveTransfer = { _, _ in nil }
        await manager.useMobileData(recordId: "film")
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
        await transfers.cancel(task)
        XCTAssertEqual(mine?.isWiFiOnly, true)
        XCTAssertNil(another)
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
            ["new": 0, "part": 900, "open": 0, "behind": 800][record.id].map { Live(bytes: $0, isWiFiOnly: true) }
        }
        await manager.startAgainWhatWaitsForWiFi()
        for id in ["behind", "gone"] {
            XCTAssertEqual(manager.file.records[id]?.taskIdentifier, 7, id)
        }
        let behind = await manager.bytesReceived(by: film("behind"))
        XCTAssertEqual(behind, 800, "Use Mobile Data asks before throwing it away")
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

    /// With the setting off, only the transfer itself still tells.
    func testAnEarlierVersionsPartDownloadStillSaysItWaits() async throws {
        let manager = try await opened([film("held", bytes: 900, wifiOnly: nil), film("open", wifiOnly: nil)])
        manager.liveTransfer = { _, record in Live(bytes: record.bytesDownloaded, isWiFiOnly: record.id == "held") }
        await manager.startAgainWhatWaitsForWiFi()
        XCTAssertEqual(manager.file.records["held"]?.isWiFiOnlyTransfer, true)
        XCTAssertEqual(manager.file.records["held"]?.bytesDownloaded, 900)
        XCTAssertEqual(manager.file.records["open"]?.isWiFiOnlyTransfer, false)
        XCTAssertEqual(manager.file.records["open"]?.taskIdentifier, 7)
    }
}

/// Answers every request with the first part of a large file and leaves the
/// connection open, so a download is cut short part way. Unchecked because
/// its state is only touched on `queue`.
private final class PartialMediaServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "VividTests.partialMedia")
    private var connections: [NWConnection] = []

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
                connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { _, _, _, _ in
                    let head = "HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nContent-Length: 50000000\r\n"
                        + "Accept-Ranges: bytes\r\nETag: \"film\"\r\n\r\n"
                    connection.send(content: Data(head.utf8) + Data(count: 1_000_000), completion: .contentProcessed { _ in })
                }
            }
            listener.start(queue: queue)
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
