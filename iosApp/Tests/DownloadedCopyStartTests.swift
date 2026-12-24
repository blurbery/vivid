// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
@testable import Vivid

/// Play from Home, a widget or a link while the server can't be reached: the
/// downloaded copy of exactly that title plays, for the server and profile
/// in use, and nothing changes while the server answers. A title page that
/// can't load offers the same copy.
///
/// Every test has its own device, profile and server state. Nothing reads
/// the downloads store, the active server or the connection monitor.
@MainActor
final class DownloadedCopyStartTests: XCTestCase {
    private nonisolated static let idPrefix = "downloaded-copy-test-"
    private nonisolated static let mine = DownloadScope(serverId: "server", profileId: "mine")
    private nonisolated static let other = DownloadScope(serverId: "server", profileId: "other")

    override func tearDown() async throws {
        ResponseCache.shared.removeAll(withPrefix: "item:" + Self.idPrefix)
        try await super.tearDown()
    }

    // MARK: Fixtures

    /// The device and the connection as one test sets them.
    @MainActor
    private final class Device {
        var isReachable = false
        /// What asking the server once more finds.
        var isStillAway = true
        var timesAsked = 0
        var active: DownloadScope? = DownloadedCopyStartTests.mine
        var loaded: DownloadScope? = DownloadedCopyStartTests.mine
        var isLocked = false
        var records: [DownloadRecord] = []
        var missing: Set<String> = []
        var progress: [String: SavedProgress] = [:]
        var lastWatched: WantedVersion?
        /// The saved store, for the versions streamed.
        var file = DownloadStoreFile.empty
        var notedFor: [DownloadScope] = []
        var details: ReadDetails?
        var onLoad: @MainActor () -> Void = {}
        var onAsk: @MainActor () -> Void = {}

        var copies: DownloadedCopies {
            DownloadedCopies(
                isServerReachable: { self.isReachable },
                isServerStillAway: {
                    self.timesAsked += 1
                    self.onAsk()
                    return self.isStillAway
                },
                activeScope: { self.active },
                loadedScope: { self.loaded },
                load: { self.onLoad() },
                isLocked: { self.isLocked },
                records: { self.records },
                hasFiles: { !self.missing.contains($0.id) },
                savedProgress: { self.progress[$0] },
                lastWatchedVersion: { _ in self.lastWatched },
                rememberVersion: { self.lastWatched = $1 },
                streamed: { self.file.streamedVersions?[$0] },
                noteStreamed: { scope, contentId, version in
                    self.notedFor.append(scope)
                    self.file.noteStreamed(version, contentId: contentId)
                },
                details: { _ in self.details }
            )
        }
    }

    private func movie(_ contentId: String, id: String? = nil, file: Int = 42, status: LocalDownloadStatus = .completed,
                       media: String? = "media.mp4", registered: TimeInterval = 0) -> DownloadRecord {
        DownloadRecord(
            id: id ?? "download-\(contentId)", contentId: contentId, episodeId: nil, mediaFileId: file,
            format: "original", serverStatus: "ready", localStatus: status, fileSize: 100, bytesDownloaded: 100,
            mediaFilename: media, manifestFilename: "manifest.json", type: "movie",
            registeredAt: Date(timeIntervalSince1970: registered)
        )
    }

    private func episode(_ episodeId: String, series: String) -> DownloadRecord {
        DownloadRecord(
            id: "download-\(episodeId)", contentId: series, episodeId: episodeId, mediaFileId: 7,
            format: "original", serverStatus: "ready", localStatus: .completed, fileSize: 100, bytesDownloaded: 100,
            mediaFilename: "media.mp4", manifestFilename: "manifest.json", type: "episode", seriesId: series,
            seasonNumber: 1, episodeNumber: 1, registeredAt: Date(timeIntervalSince1970: 0)
        )
    }

    /// Two files of the theatrical cut and one extended.
    private func versions() throws -> [FileVersion] {
        try JSONDecoder().decode([FileVersion].self, from: Data(Self.versionsJSON.utf8))
    }

    private nonisolated static let versionsJSON = """
        [{"fileId":42,"editionRaw":"Theatrical","editionKey":"theatrical"},
         {"fileId":43,"editionRaw":"Theatrical","editionKey":"theatrical"},
         {"fileId":50,"editionRaw":"Extended","editionKey":"extended"}]
        """

    private func play(_ contentId: String, on device: Device, router: AppRouter = AppRouter(),
                      card: Double? = nil, cardSavedAt: Date? = nil) -> AppRouter.PlayerPresentation? {
        router.presentPlayerOrDownload(
            contentId: contentId, cardPosition: card, cardSavedAt: cardSavedAt, prefersLastUsedVersion: true,
            viewerStart: VividPlaybackHold.shared.viewerStamp(), copies: device.copies
        )
        return router.presentedPlayer
    }

    // MARK: Home and play links

    func testAServerThatIsAwayPlaysTheCopy() throws {
        let device = Device()
        device.records = [movie("film"), episode("pilot", series: "show")]

        let film = try XCTUnwrap(play("film", on: device))
        XCTAssertEqual(film.offlineDownloadId, "download-film")
        XCTAssertEqual(film.contentId, "film")
        XCTAssertNotNil(film.viewerStart, "still the viewer's own start")
        XCTAssertEqual(play("pilot", on: device)?.offlineDownloadId, "download-pilot")
        XCTAssertEqual(device.timesAsked, 0, "nothing is asked of the server first")
    }

    func testAReachableServerStreamsAsBefore() throws {
        let device = Device()
        device.isReachable = true
        device.records = [movie("film")]

        let player = try XCTUnwrap(play("film", on: device, card: 720))
        XCTAssertNil(player.offlineDownloadId)
        XCTAssertEqual(player.cardPosition, 720)
        XCTAssertNil(player.resumePosition)
        XCTAssertTrue(player.prefersLastUsedVersion)
        XCTAssertEqual(player.downloadStandIn, DownloadStandIn(scope: Self.mine))
        XCTAssertEqual(device.timesAsked, 0)
    }

    func testOnlyAPlayableCopyOfExactlyThatTitleCounts() throws {
        let device = Device()
        device.records = [
            episode("pilot", series: "show"),
            movie("partial", status: .downloading),
            movie("paused", status: .paused, media: nil),
            movie("revoked", status: .revoked, media: nil),
            movie("deleted"),
        ]
        device.missing = ["download-deleted"]
        for id in ["show", "another", "partial", "paused", "revoked", "deleted"] {
            let player = try XCTUnwrap(play(id, on: device))
            XCTAssertNil(player.offlineDownloadId, id)
            XCTAssertEqual(player.contentId, id)
        }
        // A second copy whose files are there still plays.
        device.records.append(movie("deleted", id: "second", registered: -1))
        XCTAssertEqual(play("deleted", on: device)?.offlineDownloadId, "second")
    }

    func testAnotherEditionThanTheOneLastWatchedNeverPlays() throws {
        let device = Device()
        device.records = [movie("film", file: 42)]
        device.lastWatched = WantedVersion(fileId: 50, versions: try versions())
        XCTAssertNil(play("film", on: device)?.offlineDownloadId)
        // Another file of the same cut does, and the exact file comes first.
        device.lastWatched = WantedVersion(fileId: 43, versions: try versions())
        XCTAssertEqual(play("film", on: device)?.offlineDownloadId, "download-film")
        device.records.append(movie("film", id: "exact", file: 43, registered: -1))
        XCTAssertEqual(play("film", on: device)?.offlineDownloadId, "exact")
    }

    /// The server can replace a file, so the downloaded one may not be listed.
    func testADownloadedFileTheServerNoLongerListsGoesByItsSavedEdition() throws {
        let several = WantedVersion(fileId: 50, versions: try versions())
        let single = WantedVersion(fileId: 50, versions: try versions().filter { $0.fileId == 50 })
        var copy = movie("film", file: 99)
        XCTAssertTrue(single.allows(copy), "one edition, and nothing saved says otherwise")
        XCTAssertFalse(several.allows(copy), "it could be either")
        copy.edition = "theatrical"
        XCTAssertFalse(single.allows(copy))
        XCTAssertFalse(several.allows(copy))
        copy.edition = "extended"
        XCTAssertTrue(single.allows(copy))
        XCTAssertTrue(several.allows(copy))
    }

    func testADownloadKeepsTheEditionTheServerNamed() throws {
        let adapter = EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://media.example.test", token: nil, userID: "user-1", identity: nil, sessionOverride: nil))
        let source: [String: Any] = ["Id": "source-1", "Name": "Film", "Path": "/films/Film (2001) {edition-Extended}.mkv"]
        let saved = try EmbyDownloads.manifest(
            id: "download", raw: ["Id": "film", "Name": "Film", "Type": "Movie", "MediaSources": [source]],
            source: source, adapter: adapter
        )
        let manifest = try JSONDecoder().decode(OfflineManifest.self, from: JSONSerialization.data(withJSONObject: saved))
        let again = try JSONDecoder().decode(OfflineManifest.self, from: JSONEncoder().encode(manifest))
        var record = movie("film")
        DownloadManager.copyDisplayFields(from: again, into: &record)
        let key = try XCTUnwrap(MediaEditionNames.edition(sourceName: "Film", path: source["Path"] as? String)?.key)
        XCTAssertEqual(record.edition, key)
        // As a record saved by this version is read back.
        XCTAssertEqual(try JSONDecoder().decode(DownloadRecord.self, from: JSONEncoder().encode(record)).edition, key)
    }

    func testAnotherProfilesCopyNeverPlays() {
        let device = Device()
        device.records = [movie("film")]
        // Switched, with the previous profile's downloads still in memory.
        device.active = Self.other
        XCTAssertNil(device.copies.copy(of: "film"))
        device.active = nil
        XCTAssertNil(device.copies.copy(of: "film"))
        XCTAssertNil(play("film", on: device)?.offlineDownloadId)
    }

    // MARK: Downloads still being read

    /// A start made before the active profile's downloads are in memory.
    private func startWhileLoading(_ device: Device, router: AppRouter) async {
        device.loaded = nil
        let read = expectation(description: "the downloads were read")
        let finish = device.onLoad
        device.onLoad = {
            finish()
            read.fulfill()
        }
        XCTAssertNil(play("film", on: device, router: router), "waits for the device, not the server")
        await fulfillment(of: [read], timeout: 5)
        for _ in 0..<20 { await Task.yield() }
    }

    private func signedInRouter() -> AppRouter {
        let router = AppRouter()
        router.authState = .authenticated
        return router
    }

    func testAStartBeforeTheDownloadsAreReadPlaysTheCopyOnceTheyAre() async {
        let device = Device()
        device.onLoad = {
            device.loaded = Self.mine
            device.records = [self.movie("film")]
        }
        let router = signedInRouter()
        await startWhileLoading(device, router: router)
        XCTAssertEqual(router.presentedPlayer?.offlineDownloadId, "download-film")
    }

    func testDownloadsThatCantBeReadLeaveTheStartToTheServer() async {
        let device = Device()
        let router = signedInRouter()
        await startWhileLoading(device, router: router)
        XCTAssertEqual(router.presentedPlayer?.contentId, "film")
        XCTAssertNil(router.presentedPlayer?.offlineDownloadId)
    }

    func testASwitchOrALockWhileReadingEndsTheStart() async {
        let changes: [(String, @MainActor (Device, AppRouter) -> Void)] = [
            ("another profile", { device, _ in (device.active, device.loaded) = (Self.other, Self.other) }),
            ("Who's watching is due", { device, _ in device.isLocked = true }),
            ("signed out", { _, router in router.authState = .needsProfile }),
        ]
        for (name, change) in changes {
            let device = Device()
            let router = signedInRouter()
            device.records = [movie("film")]
            device.onLoad = {
                device.loaded = Self.mine
                change(device, router)
            }
            await startWhileLoading(device, router: router)
            XCTAssertNil(router.presentedPlayer, name)
        }
    }

    func testTheNewestOfTwoWaitingStartsWins() async {
        let device = Device()
        device.loaded = nil
        device.records = [movie("film"), movie("newer")]
        // Both wait for the same read.
        device.onLoad = { device.loaded = Self.mine }
        let router = signedInRouter()
        XCTAssertNil(play("film", on: device, router: router))
        XCTAssertNil(play("newer", on: device, router: router))
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(router.presentedPlayer?.offlineDownloadId, "download-newer")

        // A newer start that needn't wait wins as well.
        device.loaded = nil
        let other = signedInRouter()
        XCTAssertNil(play("film", on: device, router: other))
        device.isReachable = true
        XCTAssertEqual(play("newer", on: device, router: other)?.contentId, "newer")
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(other.presentedPlayer?.contentId, "newer")
    }

    // MARK: Where the copy resumes

    func testTheNewerOfTheSavedAndTheCardsPositionWins() {
        let device = Device()
        device.records = [movie("film")]
        let savedAt = Date(timeIntervalSince1970: 1_000)
        func resume(_ card: Double?, at offset: TimeInterval?) -> Double? {
            play("film", on: device, card: card, cardSavedAt: offset.map { savedAt.addingTimeInterval($0) })?.resumePosition
        }
        XCTAssertEqual(resume(720, at: nil), 720, "nothing is saved on the device")

        device.progress["film"] = SavedProgress(position: 3_000, duration: 6_000, completed: false, updatedAt: savedAt)
        // Nil leaves the start to the position saved with the download.
        XCTAssertNil(resume(720, at: -60), "watched offline since Home was read")
        XCTAssertNil(resume(720, at: nil))
        XCTAssertEqual(resume(4_200, at: 60), 4_200, "watched further on another device")
        XCTAssertNil(resume(0, at: 60), "Emby and Jellyfin cards without progress carry a zero")
        XCTAssertNil(resume(.nan, at: 60))
    }

    func testCardTimesAreReadAsEachServerWritesThem() {
        let expected = Date(timeIntervalSince1970: 1_783_684_800)
        for text in ["2026-07-10T12:00:00Z", "2026-07-10T12:00:00.0000000Z", "2026-07-10T12:00:00.000+00:00"] {
            XCTAssertEqual(DownloadStandIn.date(text), expected, text)
        }
        XCTAssertNil(DownloadStandIn.date("yesterday"))
        XCTAssertNil(DownloadStandIn.date(nil))
    }

    // MARK: Links

    func testAPlayLinkPlaysTheCopyOnlyOnceTheProfileIsUnlocked() async throws {
        let device = Device()
        device.records = [movie("film")]
        let model = AppRootModel()
        model.router.authState = .authenticated
        model.selectingAccount = { false }
        model.selectedAccount = { "owner" }
        model.returnLocked = { true }
        model.downloadedCopies = device.copies
        let link = try XCTUnwrap(URL(string: "vivid://play/film"))

        model.handleDeepLink(link)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertNil(model.router.presentedPlayer)
        XCTAssertEqual(model.pendingDeepLink, link)

        model.returnLocked = { false }
        model.openPendingDeepLink()
        for _ in 0..<200 where model.router.presentedPlayer == nil { await Task.yield() }
        XCTAssertEqual(model.router.presentedPlayer?.offlineDownloadId, "download-film")
    }

    // MARK: A start the server never answers

    private struct Outcome {
        var copyLoads: [PlayerViewModel.LoadRequest] = []
        var origins: [PlaybackStartOrigin] = []
        var error: String?
        var resume: Double?
    }

    /// Starts "film" as Home or a link would, while the app still believes
    /// the server is there, and the session start fails with `error`.
    ///
    /// `chosen` is the file the start picked from the title's details before
    /// its stream failed. `whileAsking` runs as the server is asked again.
    private func start(
        failingWith error: Error, on device: Device, standIn: DownloadStandIn? = DownloadStandIn(scope: DownloadedCopyStartTests.mine),
        card: Double? = nil, origin: PlaybackStartOrigin = .automatic, chosen: Int? = nil, afterIntro: Bool = false,
        whileAsking: @escaping @MainActor (PlayerViewModel) -> Void = { _ in }
    ) async throws -> Outcome {
        let model = try PlayerPolishFixture.make(in: self).model
        model.downloadedCopies = device.copies
        let asked = device.onAsk
        device.onAsk = { [weak model] in
            asked()
            if let model { whileAsking(model) }
        }
        defer { device.onAsk = asked }
        if let chosen { await model.sessionBridge.noteResolvedVersion(detail: try watchDetail("film"), fileId: chosen) }
        model.testRecorder?.prepareFreshPlayback = { _ in throw error }
        var outcome = Outcome()
        model.debugFreshLoadInterceptor = { request, origin in
            guard request.offlineDownloadId != nil else { return false }
            outcome.copyLoads.append(request)
            outcome.origins.append(origin)
            return true
        }
        var request = PlayerViewModel.LoadRequest(
            contentId: "film", preferredFileId: nil, preferredAudioTrackIndex: nil,
            preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: false
        )
        request.cardPosition = card
        request.downloadStandIn = standIn
        if afterIntro {
            // An intro has played, and the film's own start follows it.
            let intro = CinemaIntro(contentId: "intro", kind: .preRoll)
            model.lastLoadRequest = .cinemaIntro(intro)
            model.hasStartedPlayback = true
            model.cinemaIntroQueue = PlayerViewModel.CinemaIntroQueue(
                feature: request, featureResumePositionOverride: nil, featureTitle: "Film", intros: [intro])
            model.leaveCinemaIntro(startOrigin: origin)
        } else {
            model.beginFreshLoad(request: request, progressPosition: nil, startOrigin: origin)
        }
        await model.freshLoadTask?.value
        outcome.error = model.error
        outcome.resume = model.testRecorder?.freshResumePosition
        return outcome
    }

    func testAStartTheServerNeverAnswersMovesToTheCopy() async throws {
        let press = PlaybackStartOrigin.viewer(VividPlaybackHold.shared.viewerStamp())
        // Emby and Jellyfin throw the system's error, Silo wraps it.
        for error in [URLError(.cannotConnectToHost), HTTPError.network(underlying: URLError(.timedOut))] as [Error] {
            let device = Device()
            device.isReachable = true
            device.records = [movie("film")]
            let outcome = try await start(failingWith: error, on: device, card: 720, origin: press)
            XCTAssertEqual(outcome.copyLoads.map(\.offlineDownloadId), ["download-film"])
            XCTAssertEqual(outcome.copyLoads.first?.contentId, "film")
            XCTAssertEqual(outcome.origins, [press], "the same press")
            XCTAssertEqual(outcome.resume, 720)
            XCTAssertNil(outcome.error, "no Retry screen on the way")
        }
    }

    private func watchDetail(_ contentId: String) throws -> WatchDetail {
        let json = #"{"contentId":"\#(contentId)","type":"movie","title":"Film","versions":\#(Self.versionsJSON)}"#
        return try JSONDecoder().decode(WatchDetail.self, from: Data(json.utf8))
    }

    func testAStartWithoutACopyEndsAtRetryWithoutAskingTheServerAgain() async throws {
        let device = Device()
        let outcome = try await start(failingWith: URLError(.cannotConnectToHost), on: device)
        XCTAssertTrue(outcome.copyLoads.isEmpty)
        XCTAssertNotNil(outcome.error)
        XCTAssertEqual(device.timesAsked, 0, "nothing holds the failure back")
    }

    func testAStreamThatFailsNeverMovesToAnotherEditionThanTheStartChose() async throws {
        let device = Device()
        device.records = [movie("film", file: 42)]
        let extended = try await start(failingWith: URLError(.timedOut), on: device, chosen: 50)
        XCTAssertTrue(extended.copyLoads.isEmpty)
        XCTAssertNotNil(extended.error)
        // Pressing Play on Home again finds the server marked away.
        XCTAssertNil(play("film", on: device)?.offlineDownloadId)

        let theatrical = try await start(failingWith: URLError(.timedOut), on: device, chosen: 43)
        XCTAssertEqual(theatrical.copyLoads.map(\.offlineDownloadId), ["download-film"])
        XCTAssertEqual(play("film", on: device)?.offlineDownloadId, "download-film")
    }

    /// The start notes its choice before it asks for a stream, which is the
    /// step that then fails.
    func testAStartNotesTheVersionItChose() async throws {
        let bridge = PlaybackSessionBridge()
        let request = PlaybackSessionBridge.StartRequest(contentId: "film", preferredFileId: 50, startFromBeginning: false)
        let metadata = PlaybackSessionBridge.PreparedStart(
            request: request,
            stamp: .init(contentId: "film", provider: .silo, profileId: nil, serverAddress: nil, networkGeneration: 0),
            preparedAt: 0, metadata: .silo(try watchDetail("film")), negotiated: nil
        )
        _ = try? await bridge.resolveStart(request, prepared: metadata, attempt: nil)
        let prepared = await bridge.lastResolvedVersion
        XCTAssertNil(prepared, "preparing the next episode isn't a start")
        // It can still fail afterwards without a profile, as on a test device.
        _ = try? await bridge.resolveStart(request, prepared: metadata, attempt: UUID())
        let resolved = await bridge.lastResolvedVersion
        XCTAssertEqual(resolved?.fileId, 50)
        XCTAssertEqual(resolved?.detail.versions.count, 3)
    }

    func testTheFilmAfterCinemaIntrosMovesToItsCopy() async throws {
        let device = Device()
        device.records = [movie("film")]
        let outcome = try await start(failingWith: URLError(.cannotConnectToHost), on: device, afterIntro: true)
        XCTAssertEqual(outcome.copyLoads.map(\.offlineDownloadId), ["download-film"])
        XCTAssertNil(outcome.error)
    }

    func testClosingLockingOrReplacingThePlayerWhileAskingNeverPlaysTheCopy() async throws {
        let group = PlayerViewModel.LoadRequest(
            contentId: "group", preferredFileId: nil, preferredAudioTrackIndex: nil,
            preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: false
        )
        let changes: [(String, @MainActor (Device, PlayerViewModel) -> Void)] = [
            ("closed", { _, model in model.cleanup() }),
            ("Who's watching is due", { device, _ in device.isLocked = true }),
            ("the file was deleted", { device, _ in device.missing = ["download-film"] }),
            // As Prism's title or a queued one does in the open player.
            ("another title", { _, model in model.beginFreshLoad(request: group, progressPosition: nil) }),
        ]
        for (name, change) in changes {
            let device = Device()
            device.records = [movie("film")]
            let outcome = try await start(failingWith: URLError(.cannotConnectToHost), on: device) { change(device, $0) }
            XCTAssertEqual(device.timesAsked, 1, name)
            XCTAssertTrue(outcome.copyLoads.isEmpty, name)
        }
        // Due already when the start failed: the server isn't even asked.
        let device = Device()
        device.records = [movie("film")]
        device.isLocked = true
        let locked = try await start(failingWith: URLError(.cannotConnectToHost), on: device)
        XCTAssertTrue(locked.copyLoads.isEmpty)
        XCTAssertEqual(device.timesAsked, 0)
    }

    func testAReplyFromTheServerIsNeverReplacedByTheCopy() async throws {
        let device = Device()
        device.records = [movie("film")]
        let replies: [Error] = [
            EmbyError.accountRestricted, HTTPError.http(statusCode: 403, body: nil),
            HTTPError.http(statusCode: 500, body: nil), APIError.httpError(statusCode: 404),
            // A 401 Emby or Jellyfin gave and Vivid couldn't confirm, even
            // when the server then stops answering.
            URLError.unconfirmedRefusal,
        ]
        for reply in replies {
            let outcome = try await start(failingWith: reply, on: device)
            XCTAssertTrue(outcome.copyLoads.isEmpty, "\(reply)")
            XCTAssertNotNil(outcome.error)
        }
        XCTAssertEqual(device.timesAsked, 0)

        // It still reads like a server that can't be reached.
        XCTAssertEqual(ErrorState(URLError.unconfirmedRefusal).message, ErrorState(URLError(.cannotConnectToHost)).message)

        // One dropped request isn't an outage.
        device.isStillAway = false
        let dropped = try await start(failingWith: URLError(.cannotConnectToHost), on: device)
        XCTAssertTrue(dropped.copyLoads.isEmpty)
        XCTAssertNotNil(dropped.error)
        XCTAssertEqual(device.timesAsked, 1)
    }

    func testOnlyAStartFromHomeOrALinkMovesToTheCopy() async throws {
        let device = Device()
        device.records = [movie("film")]
        // Prism, a device handoff, the queue and Stream from Server.
        let outcome = try await start(failingWith: URLError(.cannotConnectToHost), on: device, standIn: nil)
        XCTAssertTrue(outcome.copyLoads.isEmpty)
        XCTAssertNotNil(outcome.error)
    }

    func testAProfileSwitchDuringTheStartNeverPlaysTheNextProfilesCopy() async throws {
        let device = Device()
        device.records = [movie("film")]
        device.onAsk = { (device.active, device.loaded) = (Self.other, Self.other) }
        let outcome = try await start(failingWith: URLError(.cannotConnectToHost), on: device)
        XCTAssertEqual(device.timesAsked, 1)
        XCTAssertTrue(outcome.copyLoads.isEmpty)
    }

    func testThePlayerIsToldWhoseCopyMayStandIn() throws {
        let model = PlayerViewModel()
        defer { model.cleanup() }
        var loads: [PlayerViewModel.LoadRequest] = []
        model.debugFreshLoadInterceptor = { request, _ in
            loads.append(request)
            return true
        }
        let standIn = DownloadStandIn(scope: Self.mine)
        model.loadAndPlay(contentId: "film", startFromBeginning: false, cardPosition: 720, downloadStandIn: standIn)
        XCTAssertEqual(loads.first?.downloadStandIn, standIn)
        let recovery = try XCTUnwrap(loads.first).copyForRecovery(
            preferredFileId: nil, preferredAudioTrackIndex: nil, preferredSubtitleTrackIndex: nil,
            preferredSidecarSubtitleTrackId: nil, offlineDownloadId: nil
        )
        XCTAssertNil(recovery.downloadStandIn)
    }

    // MARK: The edition last streamed

    private func streamed(_ file: Int, at date: Date = Date()) throws -> StreamedVersion {
        StreamedVersion(version: WantedVersion(fileId: file, versions: try versions()), at: date)
    }

    /// A player streaming "film" for the first profile, at its first picture.
    private func streaming(_ file: Int, on device: Device) throws -> PlayerViewModel {
        let fixture = try PlayerPolishFixture.make(in: self)
        let model = fixture.model
        model.downloadedCopies = device.copies
        model.streamScope = Self.mine
        model.currentWatchDetail = try watchDetail("film")
        model.currentSelectedVersion = try versions().first { $0.fileId == file }
        model.startedVividLoadEpoch = nil
        model.handleVividEvent(.init(epoch: fixture.epoch, event: .firstFrame))
        return model
    }

    /// Emby and Jellyfin never name the file, and no details were read.
    func testLeavingOneEditionPartWayNeverResumesAnothersCopy() async throws {
        let device = Device()
        device.records = [movie("film", file: 42)]
        let model = try streaming(50, on: device)
        XCTAssertNil(play("film", on: device, card: 2_400)?.offlineDownloadId, "from the first picture on")
        // The quality rule would stream the theatrical file, which says
        // nothing about where the viewer is.
        let unanswered = try await start(failingWith: URLError(.timedOut), on: device, chosen: 42)
        XCTAssertTrue(unanswered.copyLoads.isEmpty)

        // Switched to the theatrical file in the player, then closed.
        model.currentSelectedVersion = try versions().first { $0.fileId == 43 }
        model.cleanup()
        XCTAssertEqual(play("film", on: device)?.offlineDownloadId, "download-film")
        XCTAssertEqual(Set(device.notedFor.map(\.profileId)), ["mine"], "saved for the profile that streamed it")
    }

    func testAStreamIsNotedForTheProfileItOpenedFor() async throws {
        let device = Device()
        let detail = try watchDetail("film")
        let model = try PlayerPolishFixture.make(in: self).model
        model.downloadedCopies = device.copies
        // It names no stream, so it fails to open once it's prepared.
        let prepared = PreparedPlayback(
            watchDetail: detail, selectedVersion: detail.versions[0],
            session: PlaybackSessionResponse(
                sessionId: "session", userId: nil, profileId: nil, mediaFileId: 42, playMethod: "DirectPlay",
                position: 0, isPaused: false, streamUrl: "", audioTrackIndex: nil, durationSeconds: 6_000,
                subtitleUrls: nil, playbackInfo: nil))
        model.testRecorder?.prepareFreshPlayback = { _ in prepared }
        model.beginFreshLoad(request: PlayerViewModel.LoadRequest(
            contentId: "film", preferredFileId: nil, preferredAudioTrackIndex: nil,
            preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: false
        ), progressPosition: nil)
        await model.freshLoadTask?.value
        XCTAssertEqual(model.streamScope, Self.mine)
        XCTAssertTrue(device.notedFor.isEmpty, "it never played")
    }

    func testATitleStreamedToItsEndIsForgotten() throws {
        let device = Device()
        device.records = [movie("film", file: 42)]
        let model = try streaming(50, on: device)
        model.completedPlaybackContentId = "film"
        model.currentTime = 1_200
        model.noteStreamedVersion()
        XCTAssertNotNil(device.file.streamedVersions?["film"], "gone back to after its end")
        model.hasReachedEndOfFile = true
        model.cleanup()
        XCTAssertNil(device.file.streamedVersions)
        XCTAssertEqual(play("film", on: device)?.offlineDownloadId, "download-film")
    }

    func testNewerDetailsOrProgressReplaceTheVersionStreamed() throws {
        let device = Device()
        device.records = [movie("film", file: 42)]
        let stopped = Date(timeIntervalSince1970: 10_000)
        device.file.noteStreamed(try streamed(50, at: stopped), contentId: "film")
        func plays() -> Bool { play("film", on: device)?.offlineDownloadId != nil }
        func read(_ userData: String, after seconds: TimeInterval) throws -> ReadDetails {
            let json = #"{"contentId":"film","type":"movie","title":"Film","versions":\#(Self.versionsJSON),"userData":\#(userData)}"#
            return ReadDetails(try JSONDecoder().decode(WatchDetail.self, from: Data(json.utf8)),
                               readAt: stopped.addingTimeInterval(seconds))
        }
        let theatrical = #"{"played":false,"positionSeconds":900,"durationSeconds":6000,"lastFileId":42}"#
        let unnamed = #"{"played":false,"positionSeconds":900,"durationSeconds":6000}"#
        let nothingLeft = #"{"played":true,"positionSeconds":0}"#
        for (userData, seconds, expected) in [
            (theatrical, -60, false), (theatrical, 5, false), (theatrical, 600, true),
            (unnamed, 600, false), (nothingLeft, 5, false), (nothingLeft, 600, true),
        ] as [(String, TimeInterval, Bool)] {
            device.details = try read(userData, after: seconds)
            XCTAssertEqual(plays(), expected, "\(userData) after \(seconds)")
        }

        device.details = nil
        for (position, seconds, expected) in [(0, 5, false), (0, 600, true), (900, 600, false)] as [(Double, TimeInterval, Bool)] {
            device.progress["film"] = SavedProgress(position: position, duration: 6_000, completed: false,
                                                    updatedAt: stopped.addingTimeInterval(seconds))
            XCTAssertEqual(plays(), expected, "saved at \(position) after \(seconds)")
        }
    }

    func testTheStoreKeepsOnlyWhatCouldBeConfusedAndForgetsItOnceReplaced() throws {
        var file = DownloadStoreFile.empty
        let single = StreamedVersion(
            version: WantedVersion(fileId: 50, versions: try versions().filter { $0.fileId == 50 }), at: Date())
        XCTAssertFalse(file.noteStreamed(single, contentId: "film"), "one edition")
        var saved = movie("film", file: 99)
        saved.edition = "theatrical"
        file.records = [saved.id: saved]
        XCTAssertTrue(file.noteStreamed(single, contentId: "film"), "the copy is of one the server no longer lists")

        let extended = StreamedVersion(version: try streamed(50).version, at: Date(timeIntervalSince1970: 10_000))
        let changes: [(String, (inout DownloadStoreFile) -> Void)] = [
            ("the copy was watched", { $0.recordOfflineProgress(mediaItemId: "film", position: 60, duration: 6_000, completed: false) }),
            ("marked watched", { $0.applyWatchedChange(.init(contentId: "film", seriesId: nil, seasonNumber: nil), played: true) }),
            ("marked unwatched", { $0.applyWatchedChange(.init(contentId: "film", seriesId: nil, seasonNumber: nil), played: false) }),
        ]
        for (name, change) in changes {
            file.noteStreamed(extended, contentId: "film")
            file.noteStreamed(extended, contentId: "other")
            // Relaunched, with only the saved file to go by.
            file = try JSONDecoder().decode(DownloadStoreFile.self, from: JSONEncoder().encode(file))
            XCTAssertEqual(file.streamedVersions?["film"], extended)
            change(&file)
            XCTAssertNil(file.streamedVersions?["film"], name)
            XCTAssertEqual(file.streamedVersions?["other"], extended, name)
        }

        let pilot = episode("pilot", series: "show")
        file.records[pilot.id] = pilot
        file.noteStreamed(extended, contentId: "pilot")
        file.applyWatchedChange(.init(contentId: "show-s2", seriesId: "show", seasonNumber: 2), played: true)
        XCTAssertNotNil(file.streamedVersions?["pilot"])
        file.applyWatchedChange(.init(contentId: "show", seriesId: "show", seasonNumber: nil), played: true)
        XCTAssertNil(file.streamedVersions?["pilot"])
    }

    // MARK: Title pages

    private func requests(detail: @escaping @Sendable () throws -> ItemDetail) -> ItemDetailRequests {
        ItemDetailRequests(
            itemDetail: { _, _, _ in try detail() },
            watchDetail: { _, _ in throw URLError(.cannotConnectToHost) },
            seasons: { _, _ in throw URLError(.cannotConnectToHost) },
            episodes: { _, _, _, _ in throw URLError(.cannotConnectToHost) },
            isFavorite: { _ in false },
            isInWatchlist: { _ in false },
            noteIntentToPlay: {}
        )
    }

    /// A page whose title can't load.
    private func failedPage(_ error: any Error, id: String, device: Device) async -> MobileDetailSession {
        let session = MobileDetailSession(model: ItemDetailViewModel(requests: requests { throw error }))
        session.copies = device.copies
        await session.model.loadDetail(contentId: id)
        return session
    }

    func testAPageThatCantLoadOffersItsCopy() async throws {
        let id = Self.idPrefix + UUID().uuidString
        let device = Device()
        device.records = [movie(id)]
        let session = await failedPage(HTTPError.network(underlying: URLError(.timedOut)), id: id, device: device)
        let copy = try XCTUnwrap(session.copyForFailedPage(contentId: id, resumeContext: nil))
        XCTAssertEqual(copy.id, "download-\(id)")

        let router = AppRouter()
        session.playCopy(copy, router: router)
        XCTAssertEqual(router.presentedPlayer?.offlineDownloadId, copy.id)
        XCTAssertEqual(router.presentedPlayer?.contentId, id)
        XCTAssertNil(router.presentedPlayer?.resumePosition, "resumes where the download was left")
        XCTAssertTrue(session.refreshesWhenPlayerCloses)

        let failing = await failedPage(HTTPError.http(statusCode: 502, body: nil), id: id, device: device)
        XCTAssertNotNil(failing.copyForFailedPage(contentId: id, resumeContext: nil))
        device.missing = [copy.id]
        XCTAssertNil(session.copyForFailedPage(contentId: id, resumeContext: nil), "the file is gone")
    }

    func testARefusedPageOffersNothing() async {
        let id = Self.idPrefix + UUID().uuidString
        let device = Device()
        device.records = [movie(id)]
        let refusals: [any Error] = [
            EmbyError.accountRestricted, HTTPError.http(statusCode: 401, body: nil),
            HTTPError.http(statusCode: 403, body: nil), HTTPError.http(statusCode: 404, body: nil),
            URLError.unconfirmedRefusal, HTTPError.network(underlying: URLError.unconfirmedRefusal),
        ]
        for refusal in refusals {
            let session = await failedPage(refusal, id: id, device: device)
            XCTAssertNotNil(session.model.error)
            XCTAssertNil(session.copyForFailedPage(contentId: id, resumeContext: nil), "\(refusal)")
        }
        // A request was dropped, but the server is up.
        device.isReachable = true
        let dropped = await failedPage(URLError(.cannotConnectToHost), id: id, device: device)
        XCTAssertNil(dropped.copyForFailedPage(contentId: id, resumeContext: nil))
    }

    func testAFailedSeriesPageOffersOnlyTheEpisodeItWasOpenedAt() async throws {
        let id = Self.idPrefix + UUID().uuidString
        let device = Device()
        device.records = [episode("pilot", series: id)]
        let session = await failedPage(URLError(.cannotConnectToHost), id: id, device: device)
        XCTAssertNil(session.copyForFailedPage(contentId: id, resumeContext: nil), "no episode was named")

        func context(_ episode: String) throws -> AppRouter.ItemDetailResumeContext {
            let item = try JSONDecoder().decode(SectionItem.self, from: Data(
                #"{"contentId":"\#(episode)","type":"episode","title":"Episode","seriesId":"\#(id)","seasonNumber":1}"#.utf8))
            return try XCTUnwrap(AppRouter.ItemDetailResumeContext(continueWatching: item))
        }
        XCTAssertEqual(session.copyForFailedPage(contentId: id, resumeContext: try context("pilot"))?.id, "download-pilot")
        XCTAssertNil(session.copyForFailedPage(contentId: id, resumeContext: try context("second")))
    }

    /// Whichever edition is picked, as before Home had the copy too.
    func testAPagesOwnPlayUsesItsCopyForAnyEdition() async throws {
        let id = Self.idPrefix + UUID().uuidString
        let json = #"{"contentId":"\#(id)","type":"movie","title":"Film","versions":\#(Self.versionsJSON)}"#
        let detail = try JSONDecoder().decode(ItemDetail.self, from: Data(json.utf8))
        let device = Device()
        // The page takes the first record of the title, not the newest.
        device.records = [movie(id, file: 42), movie(id, id: "newer", file: 43, registered: 60)]
        let session = MobileDetailSession(model: ItemDetailViewModel(requests: requests {
            try JSONDecoder().decode(ItemDetail.self, from: Data(json.utf8))
        }))
        session.copies = device.copies
        await session.model.loadDetail(contentId: id)
        func play() -> AppRouter {
            let router = AppRouter()
            session.pendingOffline = nil
            session.pendingUnreachable = nil
            session.playMovie(contentId: id, detail: detail, fromBeginning: false, router: router)
            return router
        }

        for file in [nil, 42, 43, 50] as [Int?] {
            session.chooseMovieVersion(file, detail: detail)
            device.isReachable = false
            XCTAssertEqual(play().presentedPlayer?.offlineDownloadId, "download-\(id)")
            // With the server there, the page asks.
            device.isReachable = true
            XCTAssertNil(play().presentedPlayer)
            XCTAssertEqual(session.pendingOffline?.downloadId, "download-\(id)")
        }

        device.missing = ["download-\(id)"]
        XCTAssertNil(play().presentedPlayer)
        XCTAssertEqual(session.pendingOffline?.downloadId, "newer", "a copy whose files are gone is passed over")
        device.missing.insert("newer")
        device.isReachable = false
        XCTAssertNil(play().presentedPlayer)
        XCTAssertNotNil(session.pendingUnreachable)
    }
}

/// What the connection monitor decides after a request got no reply. The
/// rule alone, as a monitor could reach the signed-in server.
@MainActor
final class ServerStillAwayTests: XCTestCase {
    private final class Server {
        var epoch = 0
        var probes = 0
    }

    private func isStillAway(_ server: Server, isReachable: Bool = true, runningCheck: Task<Bool, Never>? = nil,
                             probe: @escaping () -> Bool = { false }) async -> Bool {
        await ConnectionMonitor.isStillAway(
            isReachable: isReachable, runningCheck: runningCheck, epoch: { server.epoch },
            probe: {
                server.probes += 1
                return probe()
            }
        )
    }

    func testARunningCheckIsSharedAndAKnownOutageNeedsNone() async {
        let server = Server()
        for replies in [true, false] {
            let isAway = await isStillAway(server, runningCheck: Task { replies })
            XCTAssertEqual(isAway, !replies)
        }
        let known = await isStillAway(server, isReachable: false)
        XCTAssertTrue(known)
        XCTAssertEqual(server.probes, 0)
    }

    func testAnyReplyMeansTheServerIsUp() async {
        let server = Server()
        let silent = await isStillAway(server)
        XCTAssertTrue(silent)
        let answered = await isStillAway(server, probe: { true })
        XCTAssertFalse(answered)
        // An error status is a reply, though the probe itself failed.
        let refused = await isStillAway(server, probe: {
            server.epoch += 1
            return false
        })
        XCTAssertFalse(refused)
        XCTAssertEqual(server.probes, 3)
    }
}
