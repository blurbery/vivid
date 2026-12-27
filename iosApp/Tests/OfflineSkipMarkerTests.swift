// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A download plays with the intro, credits and recap markers saved in its
/// manifest, and never asks the public marker services.
@MainActor
final class OfflineSkipMarkerTests: XCTestCase {
    private let intro = TimeRange(start: 60, end: 150)
    private let credits = TimeRange(start: 3_300, end: 3_450)

    func testOfflinePlaybackPublishesTheSavedMarkersWithoutAPublicLookup() throws {
        let model = try makeOfflineModel(position: 0)
        let detail = try XCTUnwrap(model.currentWatchDetail)
        // The skipper is on, so only the download itself holds the lookup back.
        model.settings.introDBEnabled = true
        XCTAssertTrue(VividSkipSource.isEnabled)

        model.loadVividMarkers(for: detail)

        XCTAssertEqual(model.introRange?.start, 60)
        XCTAssertEqual(model.introRange?.end, 150)
        XCTAssertEqual(model.creditsRange?.start, 3_300)
        XCTAssertEqual(model.creditsRange?.end, 3_450)
        // This file carries no recap.
        XCTAssertNil(model.recapRange)
        // The episode has a series and numbers and the skipper may be on,
        // but a download still starts no public lookup.
        XCTAssertNil(model.introDBLookupTask)
    }

    func testTheSameEpisodeStreamedStartsThePublicLookup() throws {
        let model = try PlayerPolishFixture.make(
            in: self, position: 0, version: PlayerPolishFixture.version(intro: intro, credits: credits)
        ).model
        model.settings.introDBEnabled = true

        model.loadVividMarkers(for: try XCTUnwrap(model.currentWatchDetail))

        // The file's markers are up at once, and the lookup is under way.
        XCTAssertEqual(model.introRange?.start, 60)
        XCTAssertNotNil(model.introDBLookupTask)
        model.introDBLookupTask?.cancel()
    }

    func testOfflinePlaybackPublishesASavedRecap() throws {
        let model = try PlayerPolishFixture.make(
            in: self, position: 10, offline: true,
            version: PlayerPolishFixture.version(intro: intro, credits: credits, recap: TimeRange(start: 0, end: 45))
        ).model
        model.settings.autoSkipIntro = false

        model.loadVividMarkers(for: try XCTUnwrap(model.currentWatchDetail))

        XCTAssertEqual(model.recapRange?.start, 0)
        XCTAssertEqual(model.recapRange?.end, 45)
        XCTAssertTrue(model.showIntroSkip)
        XCTAssertNil(model.introDBLookupTask)
    }

    func testOfflineManualPromptsFollowThePlayhead() throws {
        let model = try makeOfflineModel(position: 0)
        model.settings.autoSkipIntro = false
        model.settings.autoSkipCredits = false
        model.loadVividMarkers(for: try XCTUnwrap(model.currentWatchDetail))

        XCTAssertFalse(model.showIntroSkip)
        model.currentTime = 90
        XCTAssertTrue(model.showIntroSkip)
        XCTAssertFalse(model.showCreditsSkip)
        model.currentTime = 150
        XCTAssertFalse(model.showIntroSkip)
        model.currentTime = 3_350
        XCTAssertTrue(model.showCreditsSkip)
        model.currentTime = 3_450
        XCTAssertFalse(model.showCreditsSkip)
    }

    func testOfflineAutomaticIntroSkipStartsItsCountdown() throws {
        let model = try makeOfflineModel(position: 90)
        model.settings.autoSkipIntro = true
        model.settings.autoSkipCredits = false

        model.loadVividMarkers(for: try XCTUnwrap(model.currentWatchDetail))

        XCTAssertEqual(model.introAutoSkipCountdownSeconds, PlayerViewModel.introAutoSkipCountdownDefaultSeconds)
        XCTAssertNotNil(model.pendingAutoSkipIntroKey)
        model.cancelIntroAutoSkip()
        XCTAssertNil(model.introAutoSkipCountdownSeconds)
    }

    func testOfflineAutomaticCreditsSkipActsOncePerMarker() throws {
        let model = try makeOfflineModel(position: 3_350)
        model.settings.autoSkipIntro = false
        model.settings.autoSkipCredits = true

        model.loadVividMarkers(for: try XCTUnwrap(model.currentWatchDetail))

        let key = try XCTUnwrap(model.currentCreditsSkipKey(for: credits))
        XCTAssertEqual(model.autoSkippedCreditsKey, key)
    }

    func testAManifestWithoutMarkersPublishesNone() throws {
        let fixture = try PlayerPolishFixture.make(in: self, position: 90, offline: true)
        let model = fixture.model

        model.loadVividMarkers(for: try XCTUnwrap(model.currentWatchDetail))

        XCTAssertNil(model.introRange)
        XCTAssertNil(model.creditsRange)
        XCTAssertNil(model.recapRange)
        XCTAssertFalse(model.showIntroSkip)
        XCTAssertNil(model.introDBLookupTask)
    }

    func testTheOfflineBuilderCarriesTheManifestMarkersToTheSelectedFile() throws {
        let fields: [String: Any] = [
            "download_id": "fixture-download", "content_id": PlayerPolishFixture.contentId, "type": "episode",
            "title": "Pilot", "quality": "original", "media_file_id": 42, "container": "mkv",
            "codec_video": "hevc", "codec_audio": "eac3", "file_size": 1_000_000_000, "duration_seconds": 3_600,
            "intro": ["start": 60, "end": 150], "credits": ["start": 3_300, "end": 3_450],
            "recap": ["start": 0, "end": 45],
        ]
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let manifest = try decoder.decode(OfflineManifest.self, from: JSONSerialization.data(withJSONObject: fields))
        let record = DownloadRecord(
            id: manifest.downloadId, contentId: PlayerPolishFixture.contentId, episodeId: nil,
            mediaFileId: 42, format: "original", serverStatus: "ready", localStatus: .completed,
            fileSize: 100, bytesDownloaded: 100, registeredAt: .distantPast
        )
        let prepared = OfflinePlaybackBuilder.loadPreparedPlayback(
            record: record, manifest: manifest,
            mediaURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fixture-episode.mp4"),
            sidecars: [], resumePosition: nil, preferredAudioTrackIndex: nil, viewingAudioLanguage: nil,
            audioLanguage: nil
        ).prepared

        XCTAssertEqual(prepared.selectedVersion.intro?.start, 60)
        XCTAssertEqual(prepared.selectedVersion.intro?.end, 150)
        XCTAssertEqual(prepared.selectedVersion.credits?.start, 3_300)
        XCTAssertEqual(prepared.selectedVersion.credits?.end, 3_450)
        XCTAssertEqual(prepared.selectedVersion.recap?.start, 0)
        XCTAssertEqual(prepared.selectedVersion.recap?.end, 45)
    }

    /// Emby's markers come with the item, for the cut they belong to.
    func testAnEmbyDownloadSavesItsMarkers() throws {
        let adapter = EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://media.example.test", token: nil, userID: "user-1", identity: nil))
        func source(_ id: String, seconds: Int64) -> [String: Any] { ["Id": id, "RunTimeTicks": seconds * 10_000_000] }
        func chapter(_ type: String, _ seconds: Int64) -> [String: Any] {
            ["MarkerType": type, "StartPositionTicks": seconds * 10_000_000]
        }
        func saved(_ index: Int, of sources: [[String: Any]]) throws -> OfflineManifest {
            let raw: [String: Any] = [
                "Id": "episode-1", "Name": "Pilot", "Type": "Episode", "RunTimeTicks": Int64(36_000_000_000),
                "MediaSources": sources,
                "Chapters": [chapter("IntroStart", 60), chapter("IntroEnd", 150), chapter("CreditsStart", 3_300)],
            ]
            let fields = try EmbyDownloads.manifest(id: "download", raw: raw, source: sources[index], adapter: adapter)
            return try JSONDecoder().decode(OfflineManifest.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        let only = try saved(0, of: [source("main", seconds: 3_600)])
        XCTAssertEqual(only.intro, TimeRange(start: 60, end: 150))
        XCTAssertEqual(only.credits, TimeRange(start: 3_300, end: 3_600))
        XCTAssertNil(only.recap, "Emby has no recap marker")

        let versions = [source("main", seconds: 3_600), source("extended", seconds: 4_200)]
        XCTAssertEqual(try saved(0, of: versions).intro, TimeRange(start: 60, end: 150))
        XCTAssertNil(try saved(1, of: versions).intro, "Another cut never gets the main file's markers")
        XCTAssertNil(try saved(1, of: versions).credits)

        // A file Emby converted has its own ID, and may not say its length.
        func usesMarkers(_ converted: [String: Any]) -> Bool {
            EmbyAdapter.usesItemMarkers(["RunTimeTicks": Int64(36_000_000_000), "MediaSources": versions], for: converted)
        }
        XCTAssertTrue(usesMarkers(source("converted", seconds: 3_601)))
        XCTAssertFalse(usesMarkers(["Id": "converted"]))
    }

    /// The whole way, against a stand-in server: ask for the download, read
    /// its details as the transfer starts, and open the file offline.
    func testEmbyAndJellyfinDownloadsPlayOfflineWithTheirMarkers() async throws {
        for provider in [MediaServerProvider.emby, .jellyfin] {
            let manifest = try await downloadedManifest(from: provider)
            let model = try PlayerPolishFixture.make(
                in: self, position: 90, offline: true,
                version: PlayerPolishFixture.version(intro: manifest.intro, credits: manifest.credits, recap: manifest.recap)
            ).model
            model.settings.autoSkipIntro = false

            model.loadVividMarkers(for: try XCTUnwrap(model.currentWatchDetail))

            XCTAssertEqual(model.introRange, TimeRange(start: 60, end: 150), provider.rawValue)
            XCTAssertEqual(model.creditsRange, TimeRange(start: 3_300, end: 3_600), provider.rawValue)
            XCTAssertEqual(model.recapRange, provider == .jellyfin ? TimeRange(start: 0, end: 45) : nil, provider.rawValue)
            XCTAssertTrue(model.showIntroSkip, provider.rawValue)
        }
    }

    /// Registers one episode through the downloads route and reads its
    /// manifest, signed in to a stand-in server in a store of its own.
    private func downloadedManifest(from provider: MediaServerProvider) async throws -> OfflineManifest {
        let ticks: Int64 = 10_000_000
        let episode = "11111111111111111111111111111111", source = "22222222222222222222222222222222"
        func json(_ value: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
        var item: [String: Any] = [
            "Id": episode, "Name": "Pilot", "Type": "Episode", "RunTimeTicks": 3_600 * ticks,
            "MediaSources": [["Id": source, "Size": 1234, "RunTimeTicks": 3_600 * ticks, "Container": "mkv"] as [String: Any]],
        ]
        if provider == .emby {
            item["Chapters"] = [("IntroStart", 60), ("IntroEnd", 150), ("CreditsStart", 3_300)].map { type, start in
                ["MarkerType": type, "StartPositionTicks": Int64(start) * ticks] as [String: Any]
            }
        }
        let segments = [("Recap", 0, 45), ("Intro", 60, 150), ("Outro", 3_300, 3_600)].map { type, start, end in
            ["Type": type, "StartTicks": Int64(start) * ticks, "EndTicks": Int64(end) * ticks] as [String: Any]
        }
        let replies = [
            "/Users/user-1": try json(["Policy": ["EnableContentDownloading": true]]),
            "/Items/" + episode: try json(item),
            "/MediaSegments/" + source: try json(["Items": segments]),
        ]
        DownloadServerStub.replies.withLock { $0 = replies }

        let name = "OfflineSkipMarkerTests." + UUID().uuidString
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        let store = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                               defaults: SharedDefaults(suite: suite, standard: suite))
        let serverID = provider.rawValue + ":" + name
        await store.switchActiveServer(serverId: serverID)
        await store.setServerUrl("https://media.example.test")
        await store.saveTokens(accessToken: "secret-token", refreshToken: "", nativeUserID: "user-1")
        let captured = await store.captureOrdinaryRequestAuth()
        let auth = try XCTUnwrap(captured)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DownloadServerStub.self]
        let session = URLSession(configuration: configuration)
        let check = NativeSignInCheck(tokenStore: store, savedServer: { _ in nil }, saveIdentity: { _, _ in },
                                      sessionExpired: { _ in }, serverUnconfirmed: { _ in })
        addTeardownBlock {
            session.invalidateAndCancel()
            DownloadServerStub.replies.withLock { $0 = [:] }
            await store.deleteTokens(for: serverID)
            UserDefaults().removePersistentDomain(forName: name)
            for provider in ["emby", "jellyfin"] {
                UserDefaults.standard.removeObject(forKey: "vivid.\(provider).downloads.\(serverID).user-1")
            }
        }

        func route(_ method: String, _ path: [String]) async throws -> Any {
            let parts = ["api", "v1", "downloads"] + path
            if provider == .emby {
                let connection = EmbyConnection(serverURL: auth.account.serverURL, token: auth.accessToken, userID: "user-1",
                                                identity: auth, sessionOverride: session, signInCheck: check)
                return try await EmbyDownloads.shared.route(connection: connection, method: method, path: parts,
                                                            body: ["content_id": episode])
            }
            let connection = JellyfinConnection(serverURL: auth.account.serverURL, token: auth.accessToken, userID: "user-1",
                                                identity: auth, sessionOverride: session, signInCheck: check)
            return try await JellyfinDownloads.shared.route(connection: connection, method: method, path: parts,
                                                            body: ["content_id": episode])
        }
        let registered = try await route("POST", []) as? [String: Any]
        let id = try XCTUnwrap((registered?["downloads"] as? [[String: Any]])?.first?["id"] as? String)
        let fields = try await route("GET", [id, "manifest"])
        return try JSONDecoder().decode(OfflineManifest.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private func makeOfflineModel(position: Double) throws -> PlayerViewModel {
        try PlayerPolishFixture.make(
            in: self, position: position, offline: true,
            version: PlayerPolishFixture.version(intro: intro, credits: credits)
        ).model
    }
}

/// Answers each address with the reply set for how its path ends.
private final class DownloadServerStub: URLProtocol {
    static let replies = Mutex<[String: Data]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let body = Self.replies.withLock { replies in replies.first { url.path.hasSuffix($0.key) }?.value }
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
