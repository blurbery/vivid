import AVFoundation
import Foundation
import Network
import UIKit
import XCTest
@testable import Vivid

@MainActor
final class VividPlaybackBoundaryTests: XCTestCase {
    func testUnusedControllerStopDoesNotReleaseSharedAudioSession() throws {
        let controller = try VividPlaybackController()
        controller.stop()
        controller.stop()
        XCTAssertFalse(controller.engine.deactivatesAudioSessionOnStop)
        XCTAssertFalse(controller.hasActiveLoad)

        let spec = try VividLoadSpec(directURL: URL(string: "https://example.invalid/video.mp4")!,
                                    headers: [:], startPosition: 0, audioOnly: false)
        _ = controller.beginLoad(spec)
        controller.stop()
        XCTAssertFalse(controller.engine.deactivatesAudioSessionOnStop,
                       "Preparing a spec without starting the engine does not own shared audio")
        XCTAssertFalse(controller.hasActiveLoad)
    }

    // MARK: Background Playback while a video is running

    /// A controller on its own settings, so the test never writes the
    /// signed-in profile's.
    private func backgroundPlaybackController() throws -> (controller: VividPlaybackController, settings: PlayerSettings) {
        let suite = "vivid-background-playback-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let settings = PlayerSettings(defaults: defaults)
        settings.setBackgroundPlaybackEnabled(true)
        return (try VividPlaybackController(settings: settings), settings)
    }

    /// Lets the controller's own reaction to a settings change run.
    private func waitForBackgroundPlayback(_ expected: Bool, on engine: VividEngine) async {
        for _ in 0..<200 where engine.backgroundPlaybackEnabled != expected {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Settings > Playback stays reachable while Picture in Picture plays,
    /// and the engine only looks at the choice when the app is backgrounded,
    /// so an edit has to reach the running controller, every time.
    func testBackgroundPlaybackEditReachesTheRunningPlayer() async throws {
        let (controller, settings) = try backgroundPlaybackController()
        defer { controller.stop() }
        let spec = try VividLoadSpec(directURL: URL(string: "https://example.invalid/video.mp4")!,
                                    headers: [:], startPosition: 0, audioOnly: false)
        _ = controller.beginLoad(spec)
        XCTAssertFalse(controller.engine.pausesWhenBackgrounded)

        settings.setBackgroundPlaybackEnabled(false)
        await waitForBackgroundPlayback(false, on: controller.engine)
        XCTAssertTrue(controller.engine.pausesWhenBackgrounded, "The next time the app is backgrounded, this video pauses")

        settings.setBackgroundPlaybackEnabled(true)
        await waitForBackgroundPlayback(true, on: controller.engine)
        XCTAssertFalse(controller.engine.pausesWhenBackgrounded, "A second edit is followed too")
    }

    /// Picture in Picture keeps playing whatever the setting says, and
    /// turning the setting off doesn't end it.
    func testBackgroundPlaybackEditLeavesPictureInPictureAlone() async throws {
        let (controller, settings) = try backgroundPlaybackController()
        defer { controller.stop() }
        controller.engine.pictureInPictureActive = true
        defer { controller.engine.pictureInPictureActive = false }

        settings.setBackgroundPlaybackEnabled(false)
        await waitForBackgroundPlayback(false, on: controller.engine)

        XCTAssertFalse(controller.engine.backgroundPlaybackEnabled)
        XCTAssertTrue(controller.engine.pictureInPictureActive)
        XCTAssertFalse(controller.engine.pausesWhenBackgrounded)
        controller.engine.pictureInPictureActive = false
        XCTAssertTrue(controller.engine.pausesWhenBackgrounded, "Once Picture in Picture ends, the setting applies")
    }

    /// During an AirPlay video hand-off the engine has to stay allowed in the
    /// background, or leaving the app tears down the receiver's audio session.
    func testBackgroundPlaybackEditWaitsForAnAirPlayHandOffToEnd() async throws {
        let (controller, settings) = try backgroundPlaybackController()
        defer { controller.stop() }
        controller.debugCommitAirPlayReceiver(at: 12)
        XCTAssertTrue(controller.isAirPlayHandOffEngaged)

        settings.setBackgroundPlaybackEnabled(false)
        // Long enough for the controller to have reacted, had it been going to.
        for _ in 0..<20 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(controller.engine.backgroundPlaybackEnabled)

        // Still following edits once the hand-off is over.
        controller.stop()
        XCTAssertFalse(controller.isAirPlayHandOffEngaged)
        XCTAssertFalse(controller.engine.backgroundPlaybackEnabled)
        settings.setBackgroundPlaybackEnabled(true)
        await waitForBackgroundPlayback(true, on: controller.engine)
        XCTAssertTrue(controller.engine.backgroundPlaybackEnabled)
    }

    /// The pause on leaving the app is the player's own, so the play intent
    /// follows it, coming back starts nothing and the first Play plays.
    func testLeavingTheAppWithBackgroundPlaybackOffPausesUntilPlay() async throws {
        let file = try embeddedMediaFixture(durationSeconds: 30)
        defer { try? FileManager.default.removeItem(at: file) }
        let (controller, settings) = try backgroundPlaybackController()
        settings.setBackgroundPlaybackEnabled(false)
        let window = playbackWindow(for: controller.engine)
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.setMuted(true)
        defer { controller.stop() }
        func waitFor(_ state: PlaybackState) async throws {
            let deadline = Date().addingTimeInterval(5)
            while controller.engine.state != state && Date() < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(controller.engine.state, state)
        }
        let spec = try VividLoadSpec(offlineURL: file, startPosition: 0, audioOnly: true)
        let epoch = controller.beginLoad(spec)
        try await controller.finishLoad(epoch)
        controller.applyPlayIntentAfterLoad()
        try await waitFor(.playing)

        // What the core calls first as its scene enters the background.
        XCTAssertTrue(controller.engine.debugEnterBackground())
        try await waitFor(.paused)
        XCTAssertFalse(controller.shouldPlayWhenReady)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(controller.engine.state, .paused)

        controller.play()
        XCTAssertTrue(controller.shouldPlayWhenReady)
        try await waitFor(.playing)
    }

    func testLucidRejectsInPlaceCredentialUpdateWithoutChangingPausedSession() async throws {
        try await assertCredentialUpdatePreservesSession(paused: true)
    }

    func testLucidRejectsInPlaceCredentialUpdateWithoutInterruptingPlayingSession() async throws {
        try await assertCredentialUpdatePreservesSession(paused: false)
    }

    private func assertCredentialUpdatePreservesSession(paused: Bool) async throws {
        let file = try embeddedMediaFixture(durationSeconds: 30)
        defer { try? FileManager.default.removeItem(at: file) }
        let server = try CredentialPlaybackServer(media: Data(contentsOf: file))
        let url = try await server.start()
        defer { server.stop() }
        let old = ["Authorization": "Bearer fixture-old"]
        let next = ["Authorization": "Bearer fixture-new"]
        let controller = try VividPlaybackController()
        let window = playbackWindow(for: controller.engine)
        defer { window.isHidden = true; window.rootViewController = nil }

        controller.setMuted(true)
        defer { controller.stop() }
        let spec = try VividLoadSpec(directURL: url, headers: old, startPosition: 0, audioOnly: true)
        let epoch = controller.beginLoad(spec, shouldPlayWhenReady: !paused)
        try await controller.finishLoad(epoch)
        if !paused { controller.play() }
        let expectedState: PlaybackState = paused ? .paused : .playing
        let deadline = Date().addingTimeInterval(5)
        while controller.engine.state != expectedState && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(controller.engine.state, expectedState)
        let time = controller.engine.currentTime
        let track = controller.engine.activeAudioTrackIndex
        // A rejected header update must leave the current reader intact.
        XCTAssertFalse(controller.updateSourceHeaders(next, for: epoch, expectedHeaders: old, sourceURL: url))
        XCTAssertEqual(controller.activeLoadEpoch, epoch)
        XCTAssertEqual(controller.activeSpec?.options.httpHeaders, old)
        XCTAssertEqual(controller.engine.state, expectedState)
        XCTAssertEqual(controller.engine.currentTime, time)
        XCTAssertEqual(controller.engine.activeAudioTrackIndex, track)
        XCTAssertEqual(controller.shouldPlayWhenReady, !paused)
        if !paused {
            let advanceDeadline = Date().addingTimeInterval(5)
            while controller.engine.currentTime <= time && Date() < advanceDeadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertGreaterThan(controller.engine.currentTime, time)
            XCTAssertEqual(controller.activeLoadEpoch, epoch)
            XCTAssertNil(controller.engine.errorInfo)
        }
        _ = controller.beginLoad(spec, shouldPlayWhenReady: false)
        XCTAssertFalse(controller.updateSourceHeaders(next, for: epoch, expectedHeaders: old, sourceURL: url))
    }

    func testCredentialFixtureServesFullAndOpenEndedRangeRequests() async throws {
        let media = Data((0..<32).map(UInt8.init))
        let server = try CredentialPlaybackServer(media: media)
        let url = try await server.start()
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let cases: [(String?, Int, Data, String?)] = [
            (nil, 200, media, nil),
            ("bytes=0-", 206, media, "bytes 0-31/32"),
            ("bytes=4-", 206, media.subdata(in: 4..<32), "bytes 4-31/32"),
            ("bytes=4-7", 206, media.subdata(in: 4..<8), "bytes 4-7/32"),
            ("bytes=4-99", 206, media.subdata(in: 4..<32), "bytes 4-31/32"),
            ("bytes=32-", 416, Data(), "bytes */32")
        ]
        for (range, status, expectedBody, expectedRange) in cases {
            var request = URLRequest(url: url)
            request.timeoutInterval = 5
            request.setValue(range, forHTTPHeaderField: "Range")
            let (body, response) = try await session.data(for: request)
            let http = try XCTUnwrap(response as? HTTPURLResponse)
            XCTAssertEqual(http.statusCode, status)
            XCTAssertEqual(body, expectedBody)
            XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Range"), expectedRange)
        }
    }

    func testASSSidecarRetainsAuthoredStylesAndDialogue() async throws {
        let text = "[Script Info]\nScriptType: v4.00+\n[Events]\nDialogue: 0,0:00:00.00,0:00:03.00,Default,,0,0,0,,{\\pos(100,200)\\k20}Caption"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("ass")
        try text.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let document = try await VividSubtitleLoader.load(ExternalSubtitleTrack(url: file))
        guard case .ass(let nativeText) = document else {
            return XCTFail("Authored ASS must use native rendering, not plain cues")
        }
        XCTAssertEqual(nativeText, text)
    }

    func testPlainSubtitleCueContainingASSHeaderRemainsText() async throws {
        for (extensionName, text) in [
            ("srt", "1\n00:00:01,000 --> 00:00:03,000\n[Script Info]\n"),
            ("vtt", "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\n[Script Info]\n")
        ] {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(extensionName)
            try text.write(to: file, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: file) }
            let document = try await VividSubtitleLoader.load(ExternalSubtitleTrack(url: file, formatHint: extensionName))
            guard case .cues(let cues) = document else {
                return XCTFail("A caption mentioning an ASS header must remain a text cue")
            }
            XCTAssertEqual(cues.count, 1)
            guard let cue = cues.first, case .text(let caption) = cue.body else {
                return XCTFail("Expected the original caption")
            }
            XCTAssertEqual(caption, "[Script Info]")
            XCTAssertEqual(cue.startTime, 1)
            XCTAssertEqual(cue.endTime, 3)
        }
    }

    func testASSDetectionAcceptsLeadingHeaderOrExplicitFormat() async throws {
        let cases: [(String, String?, String)] = [
            ("txt", nil, "\u{FEFF} \n  [sCrIpT InFo]\r\nScriptType: v4.00+"),
            ("ASS", nil, "; Authored subtitle document\n[Script Info]"),
            ("txt", "SSA", "; Authored subtitle document\n[Script Info]")
        ]
        for (extensionName, hint, text) in cases {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(extensionName)
            try text.write(to: file, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: file) }
            let document = try await VividSubtitleLoader.load(ExternalSubtitleTrack(url: file, formatHint: hint))
            guard case .ass(let original) = document else {
                return XCTFail("An ASS header or explicit format must retain native rendering")
            }
            // Foundation versions differ in whether decoding preserves a leading BOM.
            XCTAssertEqual(original.drop(while: { $0 == "\u{FEFF}" }),
                           text.drop(while: { $0 == "\u{FEFF}" }))
        }
    }

    func playbackWindow(for engine: VividEngine) -> UIWindow {
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        }
        let host = UIViewController()
        window.rootViewController = host
        host.view.addSubview(engine.surface)
        engine.surface.frame = host.view.bounds
        engine.surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    func embeddedMediaFixture(secondAudio: Bool = false, durationSeconds: Int = 3) throws -> URL {
        func integer(_ value: UInt64, width: Int? = nil) -> Data {
            let count = width ?? max(1, (64 - value.leadingZeroBitCount + 7) / 8)
            return Data((0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
        }
        func element(_ id: UInt64, _ data: Data) -> Data {
            var count = 1
            while UInt64(data.count) >= (UInt64(1) << (count * 7)) - 1 { count += 1 }
            return integer(id) + integer(UInt64(data.count) | (UInt64(1) << (count * 7)), width: count) + data
        }
        func number(_ id: UInt64, _ value: UInt64) -> Data { element(id, integer(value)) }
        let header = number(0x4286, 1) + number(0x42F7, 1) + number(0x42F2, 4) + number(0x42F3, 8)
            + element(0x4282, Data("matroska".utf8)) + number(0x4287, 4) + number(0x4285, 2)
        let info = number(0x2AD7B1, 1_000_000)
            + element(0x4489, integer(Double(durationSeconds * 1000).bitPattern, width: 8))
        let audio = number(0xD7, 1) + number(0x73C5, 1) + number(0x83, 2)
            + element(0x86, Data("A_PCM/INT/LIT".utf8))
            + element(0xE1, element(0xB5, integer(Double(48000).bitPattern, width: 8))
                + number(0x9F, 1) + number(0x6264, 16))
        func subtitle(_ id: UInt64, _ language: String) -> Data {
            element(0xAE, number(0xD7, id) + number(0x73C5, id) + number(0x83, 17)
                + element(0x86, Data("S_TEXT/UTF8".utf8)) + element(0x22B59C, Data(language.utf8)))
        }
        let alternative = number(0xD7, 4) + number(0x73C5, 4) + number(0x83, 2)
            + element(0x86, Data("A_PCM/INT/LIT".utf8))
            + element(0xE1, element(0xB5, integer(Double(48000).bitPattern, width: 8))
                + number(0x9F, 2) + number(0x6264, 16))
        let alternateTrack = secondAudio ? element(0xAE, alternative) : Data()
        var segment = element(0x1549A966, info)
            + element(0x1654AE6B, element(0xAE, audio) + subtitle(2, "eng") + subtitle(3, "fra") + alternateTrack)
        for index in 0..<(durationSeconds * 10) {
            var cluster = number(0xE7, UInt64(index * 100))
            cluster += element(0xA3, Data([0x81, 0, 0, 0x80]) + Data(repeating: 0, count: 9600))
            if secondAudio {
                cluster += element(0xA3, Data([0x84, 0, 0, 0x80]) + Data(repeating: 0, count: 19200))
            }
            if index == 0 {
                for (id, text) in [(UInt8(0x82), "First embedded caption"), (UInt8(0x83), "Second embedded caption")] {
                    cluster += element(0xA0, element(0xA1, Data([id, 0, 0, 0]) + Data(text.utf8)) + number(0x9B, 3000))
                }
            }
            segment += element(0x1F43B675, cluster)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mkv")
        try (element(0x1A45DFA3, header) + element(0x18538067, segment)).write(to: url)
        return url
    }

    // MARK: Loads while Picture in Picture has the video

    /// The window stays up across a reload, so nothing assigns the flag again
    /// for the new core. Without it the window shows no subtitles.
    func testNewCoreTakesUpPictureInPicture() async throws {
        let url = try embeddedMediaFixture()
        defer { try? FileManager.default.removeItem(at: url) }
        let engine = try VividEngine()
        engine.volume = 0
        let window = playbackWindow(for: engine)
        defer { engine.stop(); window.isHidden = true; window.rootViewController = nil }
        func compositing() async throws -> String? {
            let core = try XCTUnwrap(engine.surface.core)
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String?, Error>) in
                core.getPropertyAsync("avfoundation-pip-composite-osd") { continuation.resume(with: $0) }
            }
        }

        try await engine.load(url: url, options: LoadOptions(autoplay: false))
        XCTAssertEqual(engine.surface.core?.isPipActive, false)
        let ordinary = try await compositing()
        XCTAssertEqual(ordinary, "no")

        engine.pictureInPictureActive = true
        let first = try XCTUnwrap(engine.surface.core)
        try await engine.load(url: url, options: LoadOptions(autoplay: false))
        XCTAssertFalse(engine.surface.core === first)
        XCTAssertEqual(engine.surface.core?.isPipActive, true)
        let duringPictureInPicture = try await compositing()
        XCTAssertEqual(duringPictureInPicture, "yes")

        engine.pictureInPictureActive = false
        XCTAssertEqual(engine.surface.core?.isPipActive, false)
        let afterwards = try await compositing()
        XCTAssertEqual(afterwards, "no")
    }

    /// The Picture in Picture button closes the player, which takes the
    /// surface out of its window. A load due then waits for the player.
    func testLoadWaitsForThePlayerPictureInPictureClosed() async throws {
        let url = try embeddedMediaFixture()
        defer { try? FileManager.default.removeItem(at: url) }
        let engine = try VividEngine()
        engine.volume = 0
        let window = playbackWindow(for: engine)
        defer { engine.stop(); window.isHidden = true; window.rootViewController = nil }
        let host = try XCTUnwrap(engine.surface.superview)
        engine.surface.removeFromSuperview()
        engine.pictureInPictureActive = true

        let load = Task { try await engine.load(url: url, options: LoadOptions(autoplay: false)) }
        // Past the five seconds a player on screen has to show its surface.
        try await Task.sleep(for: .seconds(7))
        XCTAssertNil(engine.errorInfo)
        XCTAssertEqual(engine.state, .loading)

        host.addSubview(engine.surface)
        engine.pictureInPictureActive = false
        try await load.value
        XCTAssertTrue(engine.isSessionReady)
        XCTAssertNil(engine.errorInfo)
    }

    /// Closing the Picture in Picture window stops the engine, and the load
    /// that was waiting for the player goes with it.
    func testStoppingEndsALoadWaitingForThePlayer() async throws {
        let engine = try VividEngine()
        engine.pictureInPictureActive = true
        let load = Task {
            try await engine.load(url: URL(string: "https://example.invalid/video.mp4")!)
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(engine.state, .loading)
        engine.pictureInPictureActive = false
        engine.stop()
        do {
            try await load.value
            XCTFail("A stopped load must not go on")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertNil(engine.errorInfo)
    }

    func testEmbeddedPickerTracksRemainSelectableAfterPrimaryClears() async throws {
        let url = try embeddedMediaFixture()
        defer { try? FileManager.default.removeItem(at: url) }
        let controller = try VividPlaybackController()
        let window = playbackWindow(for: controller.engine)
        defer { window.isHidden = true; window.rootViewController = nil }

        controller.setMuted(true)
        defer { controller.stop() }
        let epoch = controller.beginLoad(try VividLoadSpec(offlineURL: url, startPosition: 0, audioOnly: false))
        try await controller.finishLoad(epoch)
        let tracks = controller.engine.nativeSubtitleTracks
        XCTAssertEqual(tracks.map(\.id), [1, 2])
        for track in tracks {
            XCTAssertTrue(controller.containsSubtitle(appTrackID: Int64(track.id)))
            XCTAssertEqual(controller.vividSubtitleID(forAppID: Int64(track.id)), track.id)
        }
        XCTAssertFalse(controller.containsSubtitle(appTrackID: 99))
        XCTAssertFalse(controller.containsSubtitle(appTrackID: SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 2)))
        controller.selectSubtitleTrack(id: 2)
        XCTAssertEqual(controller.engine.activeSubtitleTrackIndex, 2)
        XCTAssertTrue(controller.engine.isSubtitleActive)
        XCTAssertTrue(tracks.allSatisfy(\.isNativelyRenderedSubtitle))
        controller.selectSubtitleTrack(id: nil)
        XCTAssertFalse(controller.engine.isSubtitleActive)
        XCTAssertTrue(controller.containsSubtitle(appTrackID: 2))
        XCTAssertEqual(controller.vividSubtitleID(forAppID: 2), 2)
        controller.selectSecondarySubtitleTrack(id: 2)
        XCTAssertTrue(controller.engine.isSecondarySubtitleActive)
        controller.selectSecondarySubtitleTrack(id: nil)
        XCTAssertFalse(controller.engine.isSecondarySubtitleActive)
        XCTAssertNil(controller.engine.errorInfo)
        controller.stop()
        XCTAssertFalse(controller.containsSubtitle(appTrackID: 2))
    }

    private struct LiveStreamFixture: Decodable {
        let label: String?
        let url: URL
        let headers: [String: String]
    }

    private struct LiveStreamFixtureEnvelope: Decodable {
        let streams: [LiveStreamFixture]
    }

    func testLocalAudioLanguageSelectsTrackBeforeServerPlanning() {
        let tracks = [makeAudioTrack(language: "eng", isDefault: true), makeAudioTrack(language: "jpn", isDefault: false)]
        XCTAssertEqual(VividInitialAudioPreference.selectedOrdinal(manual: nil, tracks: tracks, preferredLanguage: "ja"), 1)
        XCTAssertEqual(VividInitialAudioPreference.selectedOrdinal(manual: 0, tracks: tracks, preferredLanguage: "ja"), 0)
        XCTAssertEqual(VividInitialAudioPreference.selectedOrdinal(manual: nil, tracks: tracks, preferredLanguage: "fr"), 0)
        XCTAssertNil(VividInitialAudioPreference.selectedOrdinal(manual: nil, tracks: [], preferredLanguage: "ja"))
    }

    func testMissingPreferredAudioUsesEnglishBeforeNonEnglishDefault() {
        let tracks = [makeAudioTrack(language: "jpn", isDefault: true), makeAudioTrack(language: "eng", isDefault: false)]
        XCTAssertEqual(VividInitialAudioPreference.selectedOrdinal(manual: nil, tracks: tracks, preferredLanguage: "fr"), 1)
        XCTAssertEqual(VividInitialAudioPreference.selectedOrdinal(manual: 0, tracks: tracks, preferredLanguage: "fr"), 0)
        XCTAssertEqual(VividInitialAudioPreference.languages(selectedOrdinal: nil, tracks: tracks, fallbackLanguage: "fr"), ["fr", "en"])
    }

    func testExplicitV3AudioSelectionOverridesProfileLanguageForInitialLoad() {
        let languages = VividInitialAudioPreference.languages(
            selectedOrdinal: 0,
            tracks: [
                makeAudioTrack(language: "pt", isDefault: true),
                makeAudioTrack(language: "en", isDefault: false),
            ],
            fallbackLanguage: "en"
        )

        XCTAssertEqual(languages, ["pt"])
    }

    func testUnlabeledExplicitAudioSelectionDoesNotFallBackToProfileLanguage() {
        let languages = VividInitialAudioPreference.languages(
            selectedOrdinal: 0,
            tracks: [makeAudioTrack(language: nil, isDefault: false)],
            fallbackLanguage: "en"
        )

        XCTAssertEqual(languages, [])
    }

    func testUnavailableExplicitAudioInventoryDoesNotResurrectProfileLanguage() {
        for tracks in [
            [AudioTrack](),
            [makeAudioTrack(language: "pt", isDefault: true)],
        ] {
            let languages = VividInitialAudioPreference.languages(
                selectedOrdinal: 1,
                tracks: tracks,
                fallbackLanguage: "en"
            )

            XCTAssertEqual(languages, [])
        }
    }

    func testWhitespaceOnlyExplicitAudioLanguageDoesNotBecomeAnVividHint() {
        let languages = VividInitialAudioPreference.languages(
            selectedOrdinal: 0,
            tracks: [makeAudioTrack(language: "  ", isDefault: false)],
            fallbackLanguage: "en"
        )

        XCTAssertEqual(languages, [])
    }

    func testProfileAudioLanguageRemainsFallbackWithoutExplicitSelection() {
        let languages = VividInitialAudioPreference.languages(
            selectedOrdinal: nil,
            tracks: [makeAudioTrack(language: "pt", isDefault: true)],
            fallbackLanguage: " en "
        )

        XCTAssertEqual(languages, ["en"])
    }

    func testInitialAudioOrdinalResolvesInsideTheFirstOpen() async throws {
        let url = try embeddedMediaFixture(secondAudio: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let controller = try VividPlaybackController()
        let window = playbackWindow(for: controller.engine)
        defer { window.isHidden = true; window.rootViewController = nil }

        controller.setMuted(true)
        defer { controller.stop() }
        var opens = 0
        let observation = controller.engine.$startupProgress.sink { progress in
            if progress?.checkpoint == "opening" { opens += 1 }
        }
        defer { observation.cancel() }
        let spec = try VividLoadSpec(offlineURL: url, startPosition: 0, audioOnly: true, audioTrackOrdinal: 1)
        let epoch = controller.beginLoad(spec)
        try await controller.finishLoad(epoch)
        // Track selection is published by mpv after the file-loaded event.
        let selectionDeadline = Date().addingTimeInterval(5)
        while controller.engine.activeAudioTrackIndex != 3 && Date() < selectionDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(controller.engine.audioTracks.map(\.id), [0, 3])
        XCTAssertEqual(controller.engine.activeAudioTrackIndex, 3)
        XCTAssertEqual(opens, 1)
        XCTAssertNil(controller.engine.errorInfo)
    }

    func testAutoAudioPrefersCompatibilityTrackInTheSameLanguage() {
        let tracks = [makeAudioTrack(language: "eng", isDefault: true, codec: "truehd"),
            makeAudioTrack(language: "eng", isDefault: false, codec: "ac3")]
        XCTAssertEqual(VividInitialAudioPreference.selectedOrdinal(manual: nil, tracks: tracks, preferredLanguage: "en"), 1)
        XCTAssertEqual(VividInitialAudioPreference.selectedOrdinal(manual: nil, tracks: tracks, preferredLanguage: ""), 1)
        XCTAssertEqual(VividInitialAudioPreference.selectedOrdinal(manual: 0, tracks: tracks, preferredLanguage: "en"), 0)
    }

    func testAutoAudioKeepsLanguageAndFallsBackWhenNoAlternativeExists() {
        let tracks = [makeAudioTrack(language: "eng", isDefault: true, codec: "truehd"),
            makeAudioTrack(language: "fra", isDefault: false, codec: "aac")]
        XCTAssertEqual(VividInitialAudioPreference.selectedOrdinal(manual: nil, tracks: tracks, preferredLanguage: "en"), 0)
        XCTAssertEqual(VividInitialAudioPreference.selectedOrdinal(manual: nil, tracks: tracks, preferredLanguage: "fr"), 1)
        XCTAssertEqual(VividInitialAudioPreference.selectedOrdinal(manual: nil, tracks: [tracks[0]], preferredLanguage: "en"), 0)
    }

    private func makeAudioTrack(language: String?, isDefault: Bool, codec: String = "eac3") -> AudioTrack {
        AudioTrack(
            index: nil,
            codec: codec,
            channels: 6,
            channelLayout: "5.1(side)",
            bitrate: 640,
            sampleRate: 48_000,
            language: language,
            title: nil,
            embeddedTitle: nil,
            isDefault: isDefault
        )
    }

    func testHeaderAuthenticatedStreamResolutionStaysOnAPIMediaOrigin() throws {
        let request = try XCTUnwrap(StreamRequest.resolve(
            rawURL: "/playback/transcode/session-1/master.m3u8?seek=12",
            serverURL: "https://dev.example.test/",
            additionalHeaders: [
                "authorization": "Bearer stale-wire-token",
                "X-Transport": "preserved",
            ],
            accessToken: "current-token",
            requiresHeaderAuthenticatedMedia: true
        ))

        XCTAssertEqual(
            request.url.absoluteString,
            "https://dev.example.test/api/v1/playback/transcode/session-1/master.m3u8?seek=12"
        )
        XCTAssertEqual(request.headers["Authorization"], "Bearer current-token")
        XCTAssertNil(request.headers["authorization"])
        XCTAssertEqual(request.headers["X-Transport"], "preserved")
    }

    func testExpiredBearerRecoveryRecognizesTypedSourceAndAVPlayer401Failures() {
        XCTAssertTrue(VividAuthenticationRecoveryPolicy.isExpiredBearerFailure(
            PlaybackErrorInfo(kind: .sourceRefused, message: "engine failure",
                underlyingDomain: NSURLErrorDomain, underlyingCode: 401)
        ))
        XCTAssertTrue(VividAuthenticationRecoveryPolicy.isExpiredBearerFailure(
            PlaybackErrorInfo(
                kind: .sourceRefused,
                message: "origin refused source",
                underlyingCode: 401
            )
        ))
        XCTAssertTrue(VividAuthenticationRecoveryPolicy.isExpiredBearerFailure(
            PlaybackErrorInfo(
                kind: .nativeItemFailed,
                message: "localized AVPlayer failure",
                underlyingDomain: NSURLErrorDomain,
                underlyingCode: NSURLErrorUserAuthenticationRequired
            )
        ))
    }

    func testTransientRecoveryRequiresRecognisedSourceDomainAndCode() {
        XCTAssertEqual(PlaybackErrorInfo(kind: .sourceRefused, message: "read failed",
            underlyingDomain: NSURLErrorDomain, underlyingCode: NSURLErrorTimedOut).transientSourceCode,
            NSURLErrorTimedOut)
        for failure in [
            PlaybackErrorInfo(kind: .sourceRefused, message: "auth", underlyingDomain: NSURLErrorDomain, underlyingCode: 401),
            PlaybackErrorInfo(kind: .sourceRefused, message: "unrelated", underlyingDomain: "Decoder", underlyingCode: 503),
            PlaybackErrorInfo(kind: .softwarePipelineFailed, message: "decoder", underlyingDomain: NSURLErrorDomain, underlyingCode: 503),
            PlaybackErrorInfo(kind: .sourceRefused, message: "unknown", underlyingCode: 503),
            PlaybackErrorInfo(kind: .sourceRateLimited, message: "limited", underlyingDomain: NSURLErrorDomain, underlyingCode: 429)
        ] {
            XCTAssertNil(failure.transientSourceCode)
        }
    }

    func testAudioSessionActivationRetriesBrieflyExceptForPermanentRefusals() {
        let delays = VividMPVPlayer.audioSessionActivationRetryDelays
        XCTAssertEqual(delays.count, 4)
        XCTAssertLessThanOrEqual(delays.reduce(Duration.zero, +), .seconds(4),
                                 "A refused activation must still fail promptly")
        for code: AVAudioSession.ErrorCode in [.cannotStartPlaying, .insufficientPriority,
                                               .cannotInterruptOthers, .isBusy, .mediaServicesFailed] {
            XCTAssertTrue(VividMPVPlayer.isRetryableAudioSessionActivationError(
                NSError(domain: NSOSStatusErrorDomain, code: code.rawValue)), "\(code.rawValue)")
        }
        for code: AVAudioSession.ErrorCode in [.badParam, .missingEntitlement, .incompatibleCategory] {
            XCTAssertFalse(VividMPVPlayer.isRetryableAudioSessionActivationError(
                NSError(domain: NSOSStatusErrorDomain, code: code.rawValue)), "\(code.rawValue)")
        }
    }

    func testRouteIndependentLoadFailuresDoNotStepDownTheV3Route() {
        func disposition(_ kind: PlaybackErrorKind) -> (Bool, String) {
            let failure = PlaybackErrorInfo(kind: kind, message: "failed")
            let recovery = PlayerViewModel.protocolV3LoadFailureRecovery(
                VividPlaybackController.LoadFailure(failure: failure, underlying: failure))
            return (recovery.shouldAdvanceRoute, recovery.classification)
        }
        // A refused audio session fails the same way on every route, so it
        // must not ask the server for a lower-quality recipe.
        XCTAssertEqual(disposition(.audioSessionUnavailable).0, false)
        XCTAssertEqual(disposition(.audioSessionUnavailable).1, "audioSessionUnavailable")
        XCTAssertEqual(disposition(.sourceRateLimited).0, false)
        // Genuine media failures still move down the ladder.
        for kind: PlaybackErrorKind in [.softwarePipelineFailed, .nativeItemFailed, .sourceRefused,
                                        .vodSourceFailed, .dolbyVisionRequiresHardware] {
            XCTAssertEqual(disposition(kind).0, true, kind.rawValue)
        }
    }

    func testExpiredBearerRecoveryRejectsNonAuthenticationFailures() {
        XCTAssertFalse(PlaybackErrorInfo.isHTTPAuthenticationFailure(
            NSError(domain: "UnrelatedDecoder", code: 401)
        ))
        XCTAssertFalse(PlaybackErrorInfo.isHTTPAuthenticationFailure(
            PlaybackErrorInfo(kind: .sourceRefused, message: "unrelated",
                underlyingDomain: "UnrelatedDecoder", underlyingCode: 401)
        ))
        for failure in [
            PlaybackErrorInfo(
                kind: .sourceRefused,
                message: "forbidden",
                underlyingCode: 403
            ),
            PlaybackErrorInfo(
                kind: .nativeItemFailed,
                message: "timed out",
                underlyingDomain: NSURLErrorDomain,
                underlyingCode: NSURLErrorTimedOut
            ),
            PlaybackErrorInfo(
                kind: .vodSourceFailed,
                message: "read failed",
                underlyingCode: 401
            ),
        ] {
            XCTAssertFalse(VividAuthenticationRecoveryPolicy.isExpiredBearerFailure(failure))
        }
    }

    func testExpiredBearerRecoveryRequiresAChangedAuthorizationHeader() {
        XCTAssertTrue(VividAuthenticationRecoveryPolicy.shouldReload(
            failedHeaders: ["authorization": "Bearer old-token"],
            refreshedHeaders: ["Authorization": "Bearer new-token"]
        ))
        XCTAssertFalse(VividAuthenticationRecoveryPolicy.shouldReload(
            failedHeaders: ["Authorization": "Bearer current-token"],
            refreshedHeaders: ["authorization": "Bearer current-token"]
        ))
        XCTAssertFalse(VividAuthenticationRecoveryPolicy.shouldReload(
            failedHeaders: ["Authorization": "Bearer old-token"],
            refreshedHeaders: [:]
        ))
    }

    func testAuthenticationFailureSurvivesKnownUnderlyingErrorChains() {
        XCTAssertTrue(PlaybackErrorInfo.isHTTPAuthenticationFailure(PlaybackErrorInfo(kind: .sourceRefused, message: "Unauthorised", underlyingCode: 401)))
        XCTAssertTrue(PlaybackErrorInfo.isHTTPAuthenticationFailure(NSError(
            domain: AVFoundationErrorDomain, code: -11800,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain,
                code: NSURLErrorUserAuthenticationRequired)]
        )))
        XCTAssertFalse(PlaybackErrorInfo.isHTTPAuthenticationFailure(NSError(
            domain: AVFoundationErrorDomain, code: -11800,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: "Decoder", code: 401)]
        )))
    }

    func testAuthenticationRecoveryBudgetSurvivesReconstructionAndRejectsStaleCompletion() {
        var budget = VividAuthenticationRecoveryBudget()
        XCTAssertFalse(budget.attempted)
        XCTAssertTrue(budget.begin(generation: 1))
        XCTAssertFalse(budget.begin(generation: 1))
        XCTAssertFalse(budget.begin(generation: 1))
        XCTAssertTrue(budget.begin(generation: 2))
        budget.recovered(generation: 1)
        XCTAssertFalse(budget.begin(generation: 2))
        budget.recovered(generation: 2)
        XCTAssertTrue(budget.begin(generation: 2))
    }

    func testAuthenticationRecoveryRequiresAdvancementAndDoesNotCountASeek() {
        var readiness = VividAuthenticationRecoveryReadiness()
        for time in [10.0, 10.0, 10.0, 40.0] {
            XCTAssertFalse(readiness.observe(time: time, ready: true, wantsPlayback: true,
                playing: true, paused: false, seeking: false))
        }
        XCTAssertFalse(readiness.observe(time: 40.2, ready: true, wantsPlayback: true,
            playing: true, paused: false, seeking: true))
        XCTAssertFalse(readiness.observe(time: 40.4, ready: true, wantsPlayback: true,
            playing: true, paused: false, seeking: false))
        XCTAssertTrue(readiness.observe(time: 40.8, ready: true, wantsPlayback: true,
            playing: true, paused: false, seeking: false))
    }

    func testPausedAuthenticationRecoveryRequiresUsableSession() {
        var readiness = VividAuthenticationRecoveryReadiness()
        XCTAssertFalse(readiness.observe(time: 20, ready: false, wantsPlayback: false,
            playing: false, paused: true, seeking: false))
        XCTAssertTrue(readiness.observe(time: 20, ready: true, wantsPlayback: false,
            playing: false, paused: true, seeking: false))
    }

    func testAuthenticationRecoverySurfacesReplacementFailureRatherThanOriginal401() {
        let final = PlaybackErrorInfo(kind: .softwarePipelineFailed, message: "Decoder failed",
            underlyingDomain: "Decoder", underlyingCode: -5)
        let wrapped = VividPlaybackController.LoadFailure(failure: final, underlying: NSError(domain: "LucidTest", code: -5))
        XCTAssertEqual(VividAuthenticationRecoveryPolicy.finalFailure(wrapped), final)
        XCTAssertFalse(VividAuthenticationRecoveryPolicy.isExpiredBearerFailure(final))
        let network = VividAuthenticationRecoveryPolicy.finalFailure(
            HTTPError.network(underlying: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)))
        XCTAssertEqual(network.kind, .vodSourceFailed)
        XCTAssertEqual(network.underlyingCode, NSURLErrorTimedOut)
        XCTAssertFalse(VividAuthenticationRecoveryPolicy.isExpiredBearerFailure(network))
        XCTAssertTrue(VividAuthenticationRecoveryPolicy.isExpiredBearerFailure(
            VividAuthenticationRecoveryPolicy.finalFailure(HTTPError.http(statusCode: 401, body: nil))))
    }

    func testPeriodicProgressUpdatesHeadersOnlyAfterSuccessWithChangedAuthorization() {
        let active = ["Authorization": "Bearer old-token"]
        let refreshed = ["authorization": "Bearer new-token"]

        XCTAssertTrue(VividAuthenticationRecoveryPolicy.shouldUpdateHeadersAfterProgress(
            .success,
            activeHeaders: active,
            currentHeaders: refreshed
        ))
        XCTAssertFalse(VividAuthenticationRecoveryPolicy.shouldUpdateHeadersAfterProgress(
            .success,
            activeHeaders: refreshed,
            currentHeaders: refreshed
        ))
        XCTAssertFalse(VividAuthenticationRecoveryPolicy.shouldUpdateHeadersAfterProgress(
            .missingSession,
            activeHeaders: active,
            currentHeaders: refreshed
        ))
        XCTAssertFalse(VividAuthenticationRecoveryPolicy.shouldUpdateHeadersAfterProgress(
            .transientFailure,
            activeHeaders: active,
            currentHeaders: refreshed
        ))
    }

    func testHeaderAuthenticatedStreamRejectsAbsoluteAndNonMediaRoutes() {
        for raw in [
            "https://dev.example.test/api/v1/stream/session-1",
            "https://cdn.example.test/stream/session-1",
            "//cdn.example.test/stream/session-1",
            "/admin/settings",
            "/api/v1/stream/session-1",
            "/stream/../admin/settings",
            "/stream/%2e%2e/admin/settings",
            "/stream/session-1?st=legacy-secret",
            "/stream/session-1?token=legacy-secret",
            "/stream/session-1?access_token=legacy-secret",
            "/stream/session-1?credential=legacy-secret",
            "/stream/session-1?seek=not-a-number",
            "/stream/session-1?seek=-1",
            "/stream/session-1?seek=12&seek=13",
            "/stream/session-1#token=legacy-secret",
            "file:///private/movie.mkv",
        ] {
            XCTAssertNil(StreamRequest.resolve(
                rawURL: raw,
                serverURL: "https://dev.example.test",
                additionalHeaders: [:],
                accessToken: "private-token",
                requiresHeaderAuthenticatedMedia: true
            ), "unexpectedly accepted \(raw)")
        }
    }

    func testHeaderAuthenticatedStreamAcceptsSubtitleArtifactIdentifiers() throws {
        for raw in [
            "/stream/session-1/subtitles/2.vtt?file_id=631745",
            "/stream/session-1/subtitles/2.vtt?file_id=631745&downloaded_subtitle_id=8",
            "/stream/session-1/subtitles/2/fonts?file_id=631745",
            // Silo external subtitle files carry the hex key of their path.
            "/stream/session-1/subtitles/0.vtt?file_id=631745&external_subtitle_key=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa0123456789abcdef0123456789abcdef",
            // The file's own streams carry their stream index, on the
            // sidecar and on its font bundle.
            "/stream/session-1/subtitles/3.vtt?file_id=631745&embedded_stream_index=4",
            "/stream/session-1/subtitles/3.ass?file_id=631745&embedded_stream_index=0",
            "/stream/session-1/subtitles/3/fonts?file_id=631745&embedded_stream_index=0",
        ] {
            let request = try XCTUnwrap(StreamRequest.resolve(
                rawURL: raw,
                serverURL: "https://dev.example.test",
                additionalHeaders: [:],
                accessToken: "current-token",
                requiresHeaderAuthenticatedMedia: true
            ), "unexpectedly rejected \(raw)")
            XCTAssertEqual(
                request.url.absoluteString,
                "https://dev.example.test/api/v1" + raw
            )
            XCTAssertEqual(request.headers["Authorization"], "Bearer current-token")
        }
    }

    func testHeaderAuthenticatedStreamRejectsSubtitleIdentifiersOnMediaAndMalformedValues() {
        for raw in [
            // Media routes keep the seek-only rule.
            "/stream/session-1?file_id=631745",
            "/stream/session-1/master.m3u8?file_id=631745",
            "/playback/transcode/session-1/master.m3u8?downloaded_subtitle_id=8",
            // Unknown names stay rejected on the subtitle artifact family.
            "/stream/session-1/subtitles/2.vtt?st=legacy-secret",
            "/stream/session-1/subtitles/2.vtt?file_id=631745&token=legacy-secret",
            // Non-negative integers only, and no duplicates.
            "/stream/session-1/subtitles/2.vtt?file_id=-1",
            "/stream/session-1/subtitles/2.vtt?file_id=abc",
            "/stream/session-1/subtitles/2.vtt?file_id=1.5",
            "/stream/session-1/subtitles/2.vtt?file_id=",
            "/stream/session-1/subtitles/2.vtt?downloaded_subtitle_id=-8",
            "/stream/session-1/subtitles/2.vtt?file_id=1&file_id=2",
            "/stream/session-1/subtitles/2.vtt?file_id=1#token=legacy-secret",
            // External keys: subtitle artifacts only, 64 lowercase hex, one identity.
            "/stream/session-1?external_subtitle_key=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa0123456789abcdef0123456789abcdef",
            "/stream/session-1/subtitles/0.vtt?external_subtitle_key=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA0123456789ABCDEF0123456789ABCDEF",
            "/stream/session-1/subtitles/0.vtt?external_subtitle_key=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa0123456789abcdef0123456789abcde",
            "/stream/session-1/subtitles/0.vtt?external_subtitle_key=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa0123456789abcdef0123456789abcdeg",
            "/stream/session-1/subtitles/0.vtt?external_subtitle_key=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa0123456789abcdef0123456789abcdef&downloaded_subtitle_id=8",
            // Stream indexes: subtitle artifacts only, non-negative integers, one identity.
            "/stream/session-1?embedded_stream_index=4",
            "/playback/transcode/session-1/master.m3u8?embedded_stream_index=4",
            "/stream/session-1/subtitles/3.vtt?file_id=1&embedded_stream_index=-1",
            "/stream/session-1/subtitles/3.vtt?file_id=1&embedded_stream_index=abc",
            "/stream/session-1/subtitles/3.vtt?file_id=1&embedded_stream_index=",
            "/stream/session-1/subtitles/3.vtt?file_id=1&embedded_stream_index=4&embedded_stream_index=5",
            "/stream/session-1/subtitles/3.vtt?file_id=1&embedded_stream_index=4&downloaded_subtitle_id=8",
            "/stream/session-1/subtitles/3.vtt?embedded_stream_index=4&external_subtitle_key=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa0123456789abcdef0123456789abcdef",
        ] {
            XCTAssertNil(StreamRequest.resolve(
                rawURL: raw,
                serverURL: "https://dev.example.test",
                additionalHeaders: [:],
                accessToken: "private-token",
                requiresHeaderAuthenticatedMedia: true
            ), "unexpectedly accepted \(raw)")
        }
    }

    // MARK: - authorized_media_origins_v1

    private static let proxyOrigin = "https://proxy.example.test:8443"

    func testAuthorizedOriginsStillAcceptRelativeAPIMediaURLs() throws {
        for raw in [
            "/stream/v3/session-1",
            "/stream/v3/session-1/master.m3u8?seek=12",
            "/playback/transcode/session-1/master.m3u8",
            "/stream/session-1/subtitles/2.vtt?file_id=631745",
        ] {
            let request = try XCTUnwrap(StreamRequest.resolve(
                rawURL: raw,
                serverURL: "https://dev.example.test",
                additionalHeaders: [:],
                accessToken: "current-token",
                requiresHeaderAuthenticatedMedia: true,
                authorizedMediaOriginSessionId: "session-1"
            ), "unexpectedly rejected \(raw)")
            XCTAssertEqual(request.url.absoluteString, "https://dev.example.test/api/v1" + raw)
            XCTAssertEqual(request.headers["Authorization"], "Bearer current-token")
        }
    }

    func testAuthorizedOriginsAcceptProxyMediaFamilyVerbatim() throws {
        for raw in [
            "\(Self.proxyOrigin)/stream/v3/session-1",
            "\(Self.proxyOrigin)/stream/v3/session-1?seek=12.5",
            "\(Self.proxyOrigin)/stream/v3/session-1/master.m3u8",
            "\(Self.proxyOrigin)/stream/v3/session-1/master.m3u8?seek=0",
            "\(Self.proxyOrigin)/stream/v3/session-1/segment/seg-00042.m4s",
        ] {
            let request = try XCTUnwrap(StreamRequest.resolve(
                rawURL: raw,
                serverURL: "https://dev.example.test",
                additionalHeaders: ["X-Transport": "preserved"],
                accessToken: "current-token",
                requiresHeaderAuthenticatedMedia: true,
                authorizedMediaOriginSessionId: "session-1"
            ), "unexpectedly rejected \(raw)")
            // Used exactly as handed: no `/api/v1` prefix, no rewriting.
            XCTAssertEqual(request.url.absoluteString, raw)
            XCTAssertEqual(request.headers["Authorization"], "Bearer current-token")
            XCTAssertEqual(request.headers["X-Transport"], "preserved")
            XCTAssertEqual(request.serverUrl, "https://dev.example.test")
        }
    }

    func testAuthorizedOriginsAcceptHTTPProxyWhenServerIsHTTP() throws {
        let raw = "http://proxy.example.test:8080/stream/v3/session-1"
        let request = try XCTUnwrap(StreamRequest.resolve(
            rawURL: raw,
            serverURL: "http://dev.example.test",
            additionalHeaders: ["X-Transport": "preserved"],
            accessToken: "current-token",
            requiresHeaderAuthenticatedMedia: true,
            authorizedMediaOriginSessionId: "session-1"
        ), "unexpectedly rejected \(raw) with an http server")
        XCTAssertEqual(request.url.absoluteString, raw)
        XCTAssertEqual(request.headers["Authorization"], "Bearer current-token")
        XCTAssertEqual(request.headers["X-Transport"], "preserved")
    }

    func testAuthorizedOriginsRejectHTTPProxyWhenServerIsHTTPS() {
        let raw = "http://proxy.example.test:8080/stream/v3/session-1"
        XCTAssertNil(StreamRequest.resolve(
            rawURL: raw,
            serverURL: "https://dev.example.test",
            additionalHeaders: [:],
            accessToken: "current-token",
            requiresHeaderAuthenticatedMedia: true,
            authorizedMediaOriginSessionId: "session-1"
        ), "an https deployment must never downgrade the bearer to an http proxy origin")
    }

    func testProxyMediaURLsAreRejectedWithoutNegotiatedOrigins() {
        for raw in [
            "\(Self.proxyOrigin)/stream/v3/session-1",
            "\(Self.proxyOrigin)/stream/v3/session-1/master.m3u8",
            "\(Self.proxyOrigin)/stream/v3/session-1/segment/seg-1.m4s",
        ] {
            XCTAssertNil(StreamRequest.resolve(
                rawURL: raw,
                serverURL: "https://dev.example.test",
                additionalHeaders: [:],
                accessToken: "private-token",
                requiresHeaderAuthenticatedMedia: true
            ), "unexpectedly accepted \(raw) without negotiated origins")

            XCTAssertNil(StreamRequest.resolve(
                rawURL: raw,
                serverURL: "https://dev.example.test",
                additionalHeaders: [:],
                accessToken: "private-token",
                requiresHeaderAuthenticatedMedia: false
            ), "unexpectedly accepted \(raw) in legacy mode")
        }
    }

    func testAuthorizedOriginsRejectEverythingOutsideTheProxyMediaFamily() {
        for raw in [
            // Wrong route family, or the API family spelled absolutely.
            "\(Self.proxyOrigin)/stream/session-1",
            "\(Self.proxyOrigin)/api/v1/stream/v3/session-1",
            "\(Self.proxyOrigin)/playback/transcode/session-1/master.m3u8",
            "\(Self.proxyOrigin)/stream/v3",
            "\(Self.proxyOrigin)/stream/v3/",
            "\(Self.proxyOrigin)/stream/v3/session-1/",
            "\(Self.proxyOrigin)/stream/v3/session-1/index.m3u8",
            "\(Self.proxyOrigin)/stream/v3/session-1/master.m3u8/extra",
            "\(Self.proxyOrigin)/stream/v3/session-1/segment",
            "\(Self.proxyOrigin)/stream/v3/session-1/segment/seg-1/extra",
            "\(Self.proxyOrigin)/stream/v3/session-1/subtitles/0.vtt",
            // Traversal and encoded separators.
            "\(Self.proxyOrigin)/stream/v3/session-1/../../admin/settings",
            "\(Self.proxyOrigin)/stream/v3/session-1/segment/%2e%2e",
            "\(Self.proxyOrigin)/stream/v3/session-1/segment/a%2fb",
            "\(Self.proxyOrigin)/stream/v3/session-1/segment/a%5cb",
            // Credentials, fragments, foreign schemes, scheme-relative.
            "https://user:pass@proxy.example.test/stream/v3/session-1",
            "\(Self.proxyOrigin)/stream/v3/session-1#token=legacy-secret",
            "ftp://proxy.example.test/stream/v3/session-1",
            "//proxy.example.test/stream/v3/session-1",
            // Query allowlist: `seek` only, and subtitle identifiers never
            // travel on an absolute URL.
            "\(Self.proxyOrigin)/stream/v3/session-1?st=legacy-secret",
            "\(Self.proxyOrigin)/stream/v3/session-1?token=legacy-secret",
            "\(Self.proxyOrigin)/stream/v3/session-1?access_token=legacy-secret",
            "\(Self.proxyOrigin)/stream/v3/session-1?file_id=631745",
            "\(Self.proxyOrigin)/stream/v3/session-1?downloaded_subtitle_id=8",
            "\(Self.proxyOrigin)/stream/v3/session-1?seek=12&token=legacy-secret",
            "\(Self.proxyOrigin)/stream/v3/session-1?seek=12&seek=13",
            "\(Self.proxyOrigin)/stream/v3/session-1?seek=not-a-number",
            "\(Self.proxyOrigin)/stream/v3/session-1?seek=-1",
            "\(Self.proxyOrigin)/stream/v3/session-1?seek",
        ] {
            XCTAssertNil(StreamRequest.resolve(
                rawURL: raw,
                serverURL: "https://dev.example.test",
                additionalHeaders: [:],
                accessToken: "private-token",
                requiresHeaderAuthenticatedMedia: true,
                authorizedMediaOriginSessionId: "session-1"
            ), "unexpectedly accepted \(raw)")
        }
    }

    func testAuthorizedOriginsRejectAnotherSessionsGrant() throws {
        let foreign = "\(Self.proxyOrigin)/stream/v3/session-2/master.m3u8"
        XCTAssertNil(StreamRequest.resolve(
            rawURL: foreign,
            serverURL: "https://dev.example.test",
            additionalHeaders: [:],
            accessToken: "current-token",
            requiresHeaderAuthenticatedMedia: true,
            authorizedMediaOriginSessionId: "session-1"
        ))
    }

    func testAuthorizedOriginsRejectEmptySessionId() {
        let raw = "\(Self.proxyOrigin)/stream/v3/session-1/master.m3u8"
        XCTAssertNil(StreamRequest.resolve(
            rawURL: raw,
            serverURL: "https://dev.example.test",
            additionalHeaders: [:],
            accessToken: "current-token",
            requiresHeaderAuthenticatedMedia: true,
            authorizedMediaOriginSessionId: ""
        ), "empty session id must not enable absolute proxy URLs")
    }

    func testAuthorizedOriginsRejectWhitespaceOnlySessionId() {
        let raw = "\(Self.proxyOrigin)/stream/v3/session-1/master.m3u8"
        XCTAssertNil(StreamRequest.resolve(
            rawURL: raw,
            serverURL: "https://dev.example.test",
            additionalHeaders: [:],
            accessToken: "current-token",
            requiresHeaderAuthenticatedMedia: true,
            authorizedMediaOriginSessionId: " "
        ), "whitespace-only session id must not enable absolute proxy URLs")
    }

    func testAuthorizedOriginsDoNotRelaxTheRelativeMediaContract() {
        for raw in [
            "/admin/settings",
            "/api/v1/stream/v3/session-1",
            "/stream/../admin/settings",
            "/stream/v3/session-1?st=legacy-secret",
            "/stream/v3/session-1#token=legacy-secret",
            "file:///private/movie.mkv",
        ] {
            XCTAssertNil(StreamRequest.resolve(
                rawURL: raw,
                serverURL: "https://dev.example.test",
                additionalHeaders: [:],
                accessToken: "private-token",
                requiresHeaderAuthenticatedMedia: true,
                authorizedMediaOriginSessionId: "session-1"
            ), "unexpectedly accepted \(raw)")
        }
    }

    // MARK: - authorized_media_origins_v1 on native v2

    private static let nativeV2ProfileHeaders = [
        "X-Profile-Id": "profile-7",
        "X-Profile-Token": "profile-secret",
    ]

    /// A native v2 stream request as `makeStreamRequest` builds one. The
    /// start path reads `requiresHeaderAuthenticatedMedia` from the server's
    /// features, which a v2 server may leave out, so both values must agree.
    private func resolveNativeV2(
        _ raw: String,
        server: String = "https://dev.example.test",
        session: String? = "session-1",
        requiresHeaders: Bool,
        headers: [String: String] = nativeV2ProfileHeaders
    ) -> StreamRequest? {
        StreamRequest.resolve(
            rawURL: raw,
            serverURL: server,
            additionalHeaders: headers,
            accessToken: "current-token",
            requiresHeaderAuthenticatedMedia: requiresHeaders,
            authorizedMediaOriginSessionId: session,
            nativeApiMajor: 2
        )
    }

    func testNativeV2AuthorizedOriginsAcceptProxyMediaFamilyVerbatim() throws {
        for requiresHeaders in [true, false] {
            for raw in [
                "\(Self.proxyOrigin)/stream/v3/session-1",
                "\(Self.proxyOrigin)/stream/v3/session-1?seek=12.5",
                "\(Self.proxyOrigin)/stream/v3/session-1/master.m3u8",
                "\(Self.proxyOrigin)/stream/v3/session-1/master.m3u8?seek=0",
                "\(Self.proxyOrigin)/stream/v3/session-1/segment/seg-00042.m4s",
                "https://proxy.example.test/stream/v3/session-1",
            ] {
                let request = try XCTUnwrap(
                    resolveNativeV2(raw, requiresHeaders: requiresHeaders,
                                    headers: Self.nativeV2ProfileHeaders.merging(["X-Transport": "preserved"]) { a, _ in a }),
                    "unexpectedly rejected \(raw) (requiresHeaders \(requiresHeaders))"
                )
                // Used exactly as handed: no `/api/v2` prefix, no rewriting.
                XCTAssertEqual(request.url.absoluteString, raw)
                XCTAssertEqual(request.headers["Authorization"], "Bearer current-token")
                XCTAssertEqual(request.headers["X-Transport"], "preserved")
                XCTAssertEqual(request.serverUrl, "https://dev.example.test")
                // The proxy reads only the bearer; the profile stays on the API.
                XCTAssertNil(request.headers["X-Profile-Id"])
                XCTAssertNil(request.headers["X-Profile-Token"])
                // Subtitle files on the API origin still get the full set.
                let apiHeaders = try XCTUnwrap(request.apiOriginHeaders)
                XCTAssertEqual(apiHeaders["Authorization"], "Bearer current-token")
                XCTAssertEqual(apiHeaders["X-Profile-Id"], "profile-7")
                XCTAssertEqual(apiHeaders["X-Profile-Token"], "profile-secret")
                XCTAssertEqual(apiHeaders["X-Transport"], "preserved")
            }
        }
    }

    func testNativeV2ProxyDropsProfileHeadersWhateverTheirCase() throws {
        let request = try XCTUnwrap(resolveNativeV2(
            "\(Self.proxyOrigin)/stream/v3/session-1",
            requiresHeaders: true,
            headers: ["x-profile-id": "profile-7", "X-PROFILE-TOKEN": "profile-secret", "authorization": "Bearer stale"]
        ))
        XCTAssertEqual(request.headers, ["Authorization": "Bearer current-token"])
    }

    func testNativeV2RelativeMediaKeepsProfileHeadersWhenOriginsAreNegotiated() throws {
        // A server with no proxy (or one that kept this plan on its own
        // origin) still answers a negotiated attempt with relative v2 paths,
        // which must resolve and carry the profile exactly as before.
        for session in ["session-1", nil] {
            for raw in [
                "/api/v2/stream/session-1",
                "/api/v2/stream/session-1?st=signed&seek=12",
                "/api/v2/playback/transcode/session-1/master.m3u8",
            ] {
                let request = try XCTUnwrap(
                    resolveNativeV2(raw, session: session, requiresHeaders: true),
                    "unexpectedly rejected \(raw)"
                )
                XCTAssertEqual(request.url.absoluteString, "https://dev.example.test" + raw)
                XCTAssertEqual(request.headers["Authorization"], "Bearer current-token")
                XCTAssertEqual(request.headers["X-Profile-Id"], "profile-7")
                XCTAssertEqual(request.headers["X-Profile-Token"], "profile-secret")
                XCTAssertNil(request.apiOriginHeaders, "an API-origin stream's own headers are the API headers")
            }
        }
    }

    func testProxiedStreamKeepsProfileHeadersForAPIOriginSubtitleFiles() throws {
        let stream = try XCTUnwrap(resolveNativeV2("\(Self.proxyOrigin)/stream/v3/session-1", requiresHeaders: true))
        let sidecar = try XCTUnwrap(URL(string: "https://dev.example.test/api/v2/stream/session-1/subtitles/2.vtt?file_id=9"))
        let trusted = try XCTUnwrap(URL(string: stream.serverUrl))
        let headers = VividLoadSpec.subtitleRequestHeaders(
            stream.apiOriginHeaders ?? stream.headers, resourceURL: sidecar, trustedOriginURLs: [trusted]
        )
        XCTAssertEqual(headers, [
            "Authorization": "Bearer current-token",
            "X-Profile-Id": "profile-7",
            "X-Profile-Token": "profile-secret",
        ])
        // The API-origin set never travels to the proxy.
        let proxyFile = try XCTUnwrap(URL(string: "\(Self.proxyOrigin)/stream/v3/session-1/subtitles/2.vtt"))
        XCTAssertEqual(VividLoadSpec.subtitleRequestHeaders(
            stream.apiOriginHeaders ?? stream.headers, resourceURL: proxyFile, trustedOriginURLs: [trusted]
        ), [:])
    }

    func testNativeV2RejectsProxyMediaWithoutNegotiatedOrigins() {
        for session in [nil, "", " "] as [String?] {
            for raw in [
                "\(Self.proxyOrigin)/stream/v3/session-1",
                "\(Self.proxyOrigin)/stream/v3/session-1/master.m3u8",
                "https://dev.example.test/api/v2/stream/session-1",
            ] {
                XCTAssertNil(resolveNativeV2(raw, session: session, requiresHeaders: true),
                             "unexpectedly accepted \(raw) with session \(String(describing: session))")
            }
        }
    }

    func testNativeV2ProxySchemeFollowsTheServer() throws {
        let raw = "http://proxy.example.test:8080/stream/v3/session-1"
        let plain = try XCTUnwrap(resolveNativeV2(raw, server: "http://dev.example.test", requiresHeaders: true))
        XCTAssertEqual(plain.url.absoluteString, raw)
        XCTAssertNil(resolveNativeV2(raw, server: "https://dev.example.test", requiresHeaders: true),
                     "an https deployment must never downgrade the bearer to an http proxy origin")
    }

    func testNativeV2AuthorizedOriginsRejectEverythingOutsideTheProxyMediaFamily() {
        for raw in [
            "\(Self.proxyOrigin)/stream/v3/session-2",
            "\(Self.proxyOrigin)/stream/v3/session-2/master.m3u8",
            "\(Self.proxyOrigin)/stream/session-1",
            "\(Self.proxyOrigin)/api/v2/stream/session-1",
            "\(Self.proxyOrigin)/playback/transcode/session-1/master.m3u8",
            "\(Self.proxyOrigin)/stream/v3/session-1/",
            "\(Self.proxyOrigin)/stream/v3/session-1/index.m3u8",
            "\(Self.proxyOrigin)/stream/v3/session-1/subtitles/0.vtt",
            "\(Self.proxyOrigin)/stream/v3/session-1/../../admin/settings",
            "\(Self.proxyOrigin)/stream/v3/session-1/segment/a%2fb",
            "https://user:pass@proxy.example.test/stream/v3/session-1",
            "\(Self.proxyOrigin)/stream/v3/session-1#token=secret",
            "ftp://proxy.example.test/stream/v3/session-1",
            "//proxy.example.test/stream/v3/session-1",
            "\(Self.proxyOrigin)/stream/v3/session-1?st=signed",
            "\(Self.proxyOrigin)/stream/v3/session-1?token=secret",
            "\(Self.proxyOrigin)/stream/v3/session-1?file_id=631745",
            "\(Self.proxyOrigin)/stream/v3/session-1?seek=12&seek=13",
            "\(Self.proxyOrigin)/stream/v3/session-1?seek=-1",
        ] {
            for requiresHeaders in [true, false] {
                XCTAssertNil(resolveNativeV2(raw, requiresHeaders: requiresHeaders),
                             "unexpectedly accepted \(raw)")
            }
        }
    }

    func testNativeV2NegotiationDoesNotRelaxTheRelativeMediaContract() {
        for raw in [
            "/stream/v3/session-1",
            "/api/v1/stream/session-1",
            "/api/v2/admin/settings",
            "/api/v2/stream/../admin/settings",
            "/api/v2/stream/session-1?token=secret",
            "/api/v2/stream/session-1#token=secret",
            "file:///private/movie.mkv",
        ] {
            XCTAssertNil(resolveNativeV2(raw, requiresHeaders: true), "unexpectedly accepted \(raw)")
        }
    }

    func testLegacyResolutionStillNeverForwardsBearerAcrossOrigins() {
        XCTAssertNil(StreamRequest.resolve(
            rawURL: "https://cdn.example.test/movie.mkv",
            serverURL: "https://dev.example.test",
            additionalHeaders: ["Authorization": "Bearer private-token"],
            accessToken: "private-token",
            requiresHeaderAuthenticatedMedia: false
        ))

        let offline = StreamRequest.resolve(
            rawURL: "file:///private/movie.mkv",
            serverURL: "https://dev.example.test",
            additionalHeaders: ["Authorization": "Bearer private-token"],
            accessToken: "private-token",
            requiresHeaderAuthenticatedMedia: false
        )
        XCTAssertEqual(offline?.url.absoluteString, "file:///private/movie.mkv")
        XCTAssertEqual(offline?.headers, [:])
    }

    func testV3FixtureMapsToAuthenticatedVividLoad() throws {
        let response = try PlaybackV3FixtureTestSupport.decode(
            PlaybackV3DecisionResponse.self,
            named: "decision_response",
            bundleClass: Self.self
        )
        guard case .playable(let plan, let sessionID) = response.validatedForApple() else {
            return XCTFail("Expected a playable fixture")
        }
        let resolvedSource = try XCTUnwrap(URL(string: "https://dev.example.test/media/file"))
        let spec = try VividLoadSpec(
            validating: plan,
            sessionID: sessionID,
            matchContentEnabled: true,
            sourceURLOverride: resolvedSource,
            requestHeaders: [
                "X-Plan-Header": "preserved",
                "Authorization": "Bearer current-token",
            ],
            resolveURL: { URL(string: $0, relativeTo: URL(string: "https://dev.example.test")) },
            audioSourceStreamIndex: 7,
            preferredAudioLanguages: ["eng"]
        )

        XCTAssertEqual(spec.sourceURL, resolvedSource)
        XCTAssertEqual(spec.timeline.vividStartPosition, 12.5)
        XCTAssertEqual(spec.options.httpHeaders, [
            "X-Plan-Header": "preserved",
            "Authorization": "Bearer current-token",
        ])
        XCTAssertEqual(spec.options.preferredAudioLanguages, ["eng"])
        XCTAssertEqual(
            spec.options.preferredSubtitleLanguages,
            [],
            "the V3 plan's exact subtitle artifact must not be overridden by engine language policy"
        )
        XCTAssertEqual(spec.options.nativeSubtitlePreferredLanguages, [])
        XCTAssertEqual(spec.audioSourceStreamIndex, 7)
        XCTAssertFalse(spec.options.audioOnly)
        XCTAssertFalse(spec.options.autoplay)
        XCTAssertFalse(spec.options.nativeRemoteHLS)
    }

    func testServerHLSUsesVividAuthenticatedRemoteBypass() throws {
        let fixtureURL = try PlaybackV3FixtureTestSupport.fixtureURL(
            named: "decision_response",
            bundleClass: Self.self
        )
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as? [String: Any]
        )
        var planObject = try XCTUnwrap(object["playback_plan"] as? [String: Any])
        planObject["delivery"] = PlaybackProtocolV3.PlanDelivery.transcodeHLS
        var streamObject = try XCTUnwrap(planObject["stream"] as? [String: Any])
        streamObject["protocol"] = "hls"
        streamObject["container"] = "mpegts"
        streamObject["mime_type"] = "application/vnd.apple.mpegurl"
        streamObject["headers"] = ["Authorization": "Bearer test"]
        planObject["stream"] = streamObject
        object["playback_plan"] = planObject
        let response = try PlaybackV3FixtureTestSupport.decoder.decode(
            PlaybackV3DecisionResponse.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        guard case .playable(let plan, let sessionID) = response.validatedForApple() else {
            return XCTFail("Expected a playable HLS fixture")
        }

        let spec = try VividLoadSpec(
            validating: plan,
            sessionID: sessionID,
            matchContentEnabled: true,
            resolveURL: { URL(string: $0, relativeTo: URL(string: "https://dev.example.test")) }
        )

        XCTAssertTrue(spec.options.nativeRemoteHLS)
        XCTAssertEqual(spec.options.httpHeaders["Authorization"], "Bearer test")
    }

    func testV3CredentialReloadTranslatesCurrentSourcePositionOntoPlanTimeline() throws {
        let fixtureURL = try PlaybackV3FixtureTestSupport.fixtureURL(
            named: "decision_response",
            bundleClass: Self.self
        )
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as? [String: Any]
        )
        var planObject = try XCTUnwrap(object["playback_plan"] as? [String: Any])
        var timeline = try XCTUnwrap(planObject["timeline"] as? [String: Any])
        timeline["source_start_seconds"] = 42.5
        timeline["stream_origin_seconds"] = 30.0
        timeline["player_start_seconds"] = 12.5
        timeline["timeline_offset_seconds"] = 30.0
        planObject["timeline"] = timeline
        object["playback_plan"] = planObject

        let response = try PlaybackV3FixtureTestSupport.decoder.decode(
            PlaybackV3DecisionResponse.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        guard case .playable(let plan, let sessionID) = response.validatedForApple() else {
            return XCTFail("Expected a playable fixture")
        }
        let spec = try VividLoadSpec(
            validating: plan,
            sessionID: sessionID,
            matchContentEnabled: false,
            sourceURLOverride: URL(string: "https://dev.example.test/api/v1/stream/session"),
            requestHeaders: ["Authorization": "Bearer refreshed-token"],
            resumeSourcePosition: 92.0,
            panelIsInHDRMode: false
        )

        XCTAssertEqual(spec.timeline.vividStartPosition, 12.5)
        XCTAssertEqual(spec.vividStartPosition, 62.0)
    }

    func testV3MediaKeepsCurrentHeadersWithoutLoadingSubtitleArtifacts() throws {
        let fixtureURL = try PlaybackV3FixtureTestSupport.fixtureURL(
            named: "decision_response",
            bundleClass: Self.self
        )
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as? [String: Any]
        )
        var planObject = try XCTUnwrap(object["playback_plan"] as? [String: Any])
        var selectedTracks = try XCTUnwrap(planObject["selected_tracks"] as? [String: Any])
        selectedTracks["subtitle"] = [
            "id": "file:42:subtitle:0",
            "index": 0,
        ]
        planObject["selected_tracks"] = selectedTracks
        var subtitle = try XCTUnwrap(planObject["subtitle"] as? [String: Any])
        subtitle["mode"] = "render"
        subtitle["track_id"] = "file:42:subtitle:0"
        subtitle["artifact"] = [
            "url": "/stream/session/subtitles/0.vtt",
            "mime_type": "text/vtt",
            "format": "vtt",
            "timing_origin_seconds": 0,
        ]
        planObject["subtitle"] = subtitle
        object["playback_plan"] = planObject

        let response = try PlaybackV3FixtureTestSupport.decoder.decode(
            PlaybackV3DecisionResponse.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        guard case .playable(let plan, let sessionID) = response.validatedForApple() else {
            return XCTFail("Expected a playable subtitle fixture")
        }
        let currentHeaders = [
            "X-Plan-Header": "preserved",
            "Authorization": "Bearer refreshed-token",
        ]
        let spec = try VividLoadSpec(
            validating: plan,
            sessionID: sessionID,
            matchContentEnabled: true,
            sourceURLOverride: URL(string: "https://dev.example.test/media")!,
            requestHeaders: currentHeaders,
            resolveURL: {
                StreamRequest.resolve(
                    rawURL: $0,
                    serverURL: "https://dev.example.test",
                    additionalHeaders: [:],
                    accessToken: nil,
                    requiresHeaderAuthenticatedMedia: true
                )?.url
            }
        )

        XCTAssertEqual(spec.options.httpHeaders, currentHeaders)
        XCTAssertTrue(spec.options.externalSubtitles.isEmpty)
    }

    func testV3ProxyMediaDoesNotMountServerSubtitles() throws {
        let fixtureURL = try PlaybackV3FixtureTestSupport.fixtureURL(
            named: "decision_response",
            bundleClass: Self.self
        )
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as? [String: Any]
        )
        var planObject = try XCTUnwrap(object["playback_plan"] as? [String: Any])
        var selectedTracks = try XCTUnwrap(planObject["selected_tracks"] as? [String: Any])
        selectedTracks["subtitle"] = ["id": "file:42:subtitle:0", "index": 0]
        planObject["selected_tracks"] = selectedTracks
        var subtitle = try XCTUnwrap(planObject["subtitle"] as? [String: Any])
        subtitle["mode"] = "render"
        subtitle["track_id"] = "file:42:subtitle:0"
        subtitle["artifact"] = [
            "url": "/stream/session/subtitles/0.vtt",
            "mime_type": "text/vtt",
            "format": "vtt",
            "timing_origin_seconds": 0,
        ]
        planObject["subtitle"] = subtitle
        object["playback_plan"] = planObject

        let response = try PlaybackV3FixtureTestSupport.decoder.decode(
            PlaybackV3DecisionResponse.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        guard case .playable(let plan, let sessionID) = response.validatedForApple() else {
            return XCTFail("Expected a playable subtitle fixture")
        }
        let currentHeaders = ["Authorization": "Bearer current-token"]
        let proxySource = try XCTUnwrap(
            URL(string: "\(Self.proxyOrigin)/stream/v3/\(sessionID)")
        )
        let spec = try VividLoadSpec(
            validating: plan,
            sessionID: sessionID,
            matchContentEnabled: true,
            sourceURLOverride: proxySource,
            requestHeaders: currentHeaders,
            resolveURL: {
                StreamRequest.resolve(
                    rawURL: $0,
                    serverURL: "https://dev.example.test",
                    additionalHeaders: [:],
                    accessToken: nil,
                    requiresHeaderAuthenticatedMedia: true
                )?.url
            },
            apiOriginURL: URL(string: "https://dev.example.test")
        )

        XCTAssertEqual(spec.options.httpHeaders, currentHeaders)
        XCTAssertTrue(spec.options.externalSubtitles.isEmpty)
    }

    func testV3IgnoresExternalSubtitleArtifactURLs() throws {
        let fixtureURL = try PlaybackV3FixtureTestSupport.fixtureURL(
            named: "decision_response",
            bundleClass: Self.self
        )
        let fixtureObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as? [String: Any]
        )

        for artifactURL in [
            "https://subtitles.example.net/movie.vtt",
            "/admin/settings",
            "/stream/session/../admin/settings",
            "/stream/session/subtitle.vtt?st=legacy-secret",
            "/stream/session/subtitle.vtt?credential=legacy-secret",
        ] {
            var object = fixtureObject
            var planObject = try XCTUnwrap(object["playback_plan"] as? [String: Any])
            var selectedTracks = try XCTUnwrap(planObject["selected_tracks"] as? [String: Any])
            selectedTracks["subtitle"] = ["id": "file:42:subtitle:0", "index": 0]
            planObject["selected_tracks"] = selectedTracks
            var subtitle = try XCTUnwrap(planObject["subtitle"] as? [String: Any])
            subtitle["mode"] = "render"
            subtitle["track_id"] = "file:42:subtitle:0"
            subtitle["artifact"] = [
                "url": artifactURL,
                "mime_type": "text/vtt",
                "format": "vtt",
                "timing_origin_seconds": 0,
            ]
            planObject["subtitle"] = subtitle
            object["playback_plan"] = planObject
            let response = try PlaybackV3FixtureTestSupport.decoder.decode(
                PlaybackV3DecisionResponse.self,
                from: JSONSerialization.data(withJSONObject: object)
            )
            guard case .playable(let plan, let sessionID) = response.validatedForApple() else {
                return XCTFail("Expected a playable subtitle fixture")
            }

            let spec = try VividLoadSpec(
                validating: plan,
                sessionID: sessionID,
                matchContentEnabled: true,
                sourceURLOverride: URL(string: "https://dev.example.test/api/v1/stream/session")!,
                requestHeaders: ["Authorization": "Bearer current-token"],
                resolveURL: {
                    StreamRequest.resolve(
                        rawURL: $0,
                        serverURL: "https://dev.example.test",
                        additionalHeaders: [:],
                        accessToken: nil,
                        requiresHeaderAuthenticatedMedia: true
                    )?.url
                }
            )
            XCTAssertTrue(spec.options.externalSubtitles.isEmpty, "Mounted an external subtitle")
        }
    }

    func testOfflineLoadUsesEmbeddedSubtitlesOnly() throws {
        let media = URL(fileURLWithPath: "/tmp/vivid-offline/movie.mkv")
        let spec = try VividLoadSpec(
            offlineURL: media,
            startPosition: 91,
            audioOnly: false,
            audioSourceStreamIndex: 7,
            preferredAudioLanguages: ["eng"],
            forwardBufferSegments: Int.max
        )

        XCTAssertEqual(spec.sourceURL, media)
        XCTAssertEqual(spec.timeline.vividStartPosition, 91)
        XCTAssertEqual(spec.audioSourceStreamIndex, 7)
        XCTAssertEqual(spec.options.preferredAudioLanguages, ["eng"])
        XCTAssertEqual(spec.options.forwardBufferSegments, Int.max)
        XCTAssertTrue(spec.options.externalSubtitles.isEmpty)
        XCTAssertThrowsError(try VividLoadSpec(
            offlineURL: URL(string: "https://example.test/movie.mkv")!,
            startPosition: 0,
            audioOnly: false
        ))
    }

    func testDirectLoadKeepsMediaBearerWithoutMountingExternalSubtitles() throws {
        let media = try XCTUnwrap(URL(string: "https://dev.example.test/media/movie.mkv"))
        let spec = try VividLoadSpec(
            directURL: media,
            headers: ["Authorization": "Bearer media-token"],
            startPosition: 0,
            audioOnly: false
        )

        XCTAssertEqual(spec.options.httpHeaders["Authorization"], "Bearer media-token")
        XCTAssertTrue(spec.options.externalSubtitles.isEmpty)
    }

    /// The reproduction for the ordering mismatch: a plan whose subtitle mode
    /// is `off` declares no external track to Vivid, so it must publish no
    /// alias either — even when a stale artifact and `track_id` survive on the
    /// decision. An alias here would claim Vivid id `base + 0`, which belongs
    /// to whichever sidecar is registered first afterwards (Arabic), so picking
    /// English would render Arabic.
    func testSubtitlesOffPublishesNoDeclaredAliasDespiteStaleArtifact() throws {
        let plan = try sidecarInventoryPlan(
            mode: "off",
            selectedTrackId: "file:42:subtitle:2",
            includeArtifact: true
        )
        let spec = try Self.loadSpec(for: plan.plan, sessionID: plan.sessionID)

        XCTAssertTrue(spec.options.externalSubtitles.isEmpty)
    }

    /// Server inventory must not become player tracks or subtitle aliases.
    func testServerSubtitleInventoryDoesNotCreatePlayerTracks() throws {
        let plan = try sidecarInventoryPlan(
            mode: "off",
            selectedTrackId: "file:42:subtitle:2",
            includeArtifact: true
        )
        let spec = try Self.loadSpec(for: plan.plan, sessionID: plan.sessionID)
        let controller = try VividPlaybackController()
        defer { controller.stop() }
        controller.beginLoad(spec)

        XCTAssertTrue(spec.options.externalSubtitles.isEmpty)
        XCTAssertTrue(controller.engine.subtitleTracks.isEmpty)
        for item in plan.plan.subtitle.inventory {
            let serverTrackID = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: item.combinedIndex)
            XCTAssertFalse(controller.containsSubtitle(appTrackID: serverTrackID))
            XCTAssertNil(controller.vividSubtitleID(forAppID: serverTrackID))
        }
    }

    /// Server artifacts are not registered as local subtitle tracks.
    func testServerSelectedSubtitleArtifactCreatesNoPlayerTrack() throws {
        let plan = try sidecarInventoryPlan(mode: "render", selectedTrackId: "file:42:subtitle:2", includeArtifact: true)
        let spec = try Self.loadSpec(for: plan.plan, sessionID: plan.sessionID)
        XCTAssertTrue(spec.options.externalSubtitles.isEmpty)
        let controller = try VividPlaybackController()
        defer { controller.stop() }
        controller.beginLoad(spec)
        for index in 0...3 {
            XCTAssertFalse(controller.containsSubtitle(appTrackID: SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: index)))
        }
    }

    func testServerSubtitleIdentityDoesNotCreateALocalAlias() throws {
        let plan = try sidecarInventoryPlan(
            mode: "render",
            selectedTrackId: "file:42:subtitle:3",
            includeArtifact: true,
            decisionTrackId: "opaque-selected-track"
        )
        let spec = try Self.loadSpec(for: plan.plan, sessionID: plan.sessionID)

        XCTAssertTrue(spec.options.externalSubtitles.isEmpty)
    }

    /// The four-sidecar inventory from the reported file: ar, da, en, es at
    /// combined indices 0...3 plus an embedded PGS track at 4.
    private func sidecarInventoryPlan(
        mode: String,
        selectedTrackId: String,
        includeArtifact: Bool,
        decisionTrackId: String? = nil
    ) throws -> (plan: PlaybackV3Plan, sessionID: String) {
        let selectedCombinedIndex = try XCTUnwrap(
            Int(selectedTrackId.split(separator: ":").last ?? "")
        )
        let fixtureURL = try PlaybackV3FixtureTestSupport.fixtureURL(
            named: "decision_response",
            bundleClass: Self.self
        )
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as? [String: Any]
        )
        var planObject = try XCTUnwrap(object["playback_plan"] as? [String: Any])
        var inventory: [[String: Any]] = [
            ("ara", "Arabic"), ("dan", "Danish"), ("eng", "English"), ("spa", "Spanish"),
        ].enumerated().map { combinedIndex, entry in
            [
                "track_id": "file:42:subtitle:\(combinedIndex)",
                "combined_index": combinedIndex,
                "source": "external",
                "codec": "srt",
                "language": entry.0,
                "label": entry.1,
                "forced": false,
                "default": false,
                "hearing_impaired": false,
                "delivery": "sidecar",
                "url": "/stream/session/subtitles/\(combinedIndex).srt?file_id=42",
            ]
        }
        inventory.append([
            "track_id": "file:42:subtitle:4",
            "combined_index": 4,
            "source": "embedded",
            "codec": "pgs",
            "language": "jpn",
            "label": "Japanese",
            "forced": false,
            "default": false,
            "hearing_impaired": false,
            "delivery": "burn_in_only",
        ])
        var subtitle: [String: Any] = [
            "mode": mode,
            "track_id": decisionTrackId ?? selectedTrackId,
            "inventory": inventory,
        ]
        if includeArtifact {
            subtitle["artifact"] = [
                "url": "/stream/session/subtitles/\(selectedCombinedIndex).srt?file_id=42",
                "mime_type": "application/x-subrip",
                "format": "srt",
                "timing_origin_seconds": 0,
            ]
        }
        planObject["subtitle"] = subtitle
        var selectedTracks = try XCTUnwrap(planObject["selected_tracks"] as? [String: Any])
        selectedTracks["subtitle"] = [
            "id": selectedTrackId,
            "index": selectedCombinedIndex,
        ]
        planObject["selected_tracks"] = selectedTracks
        object["playback_plan"] = planObject

        let response = try PlaybackV3FixtureTestSupport.decoder.decode(
            PlaybackV3DecisionResponse.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        guard case .playable(let plan, let sessionID) = response.validatedForApple() else {
            throw XCTSkip("Expected a playable sidecar-inventory fixture")
        }
        return (plan, sessionID)
    }

    private static func loadSpec(
        for plan: PlaybackV3Plan,
        sessionID: String
    ) throws -> VividLoadSpec {
        try VividLoadSpec(
            validating: plan,
            sessionID: sessionID,
            matchContentEnabled: false,
            sourceURLOverride: URL(string: "https://dev.example.test/api/v1/stream/session"),
            requestHeaders: ["Authorization": "Bearer current-token"],
            resolveURL: {
                StreamRequest.resolve(
                    rawURL: $0,
                    serverURL: "https://dev.example.test",
                    additionalHeaders: [:],
                    accessToken: nil,
                    requiresHeaderAuthenticatedMedia: true
                )?.url
            },
            panelIsInHDRMode: false
        )
    }

    func testMissingEmbeddedStreamIsRejectedBeforePlanCommit() throws {
        let controller = try VividPlaybackController()
        defer { controller.stop() }
        XCTAssertThrowsError(try controller.validateEmbeddedSubtitleSelection(11)) { error in
            XCTAssertTrue(error is VividPlaybackController.EmbeddedSubtitleSelectionError)
        }
    }

    /// Opt-in local fixture: two embedded SRT tracks, with the second stream
    /// at FFmpeg index 3 and text "Native track 2". No sidecar is registered.
    func testOriginalHTTPSelectsExactEmbeddedSubtitleWithoutSidecar() async throws {
        guard let rawURL = ProcessInfo.processInfo.environment["VIVID_EMBEDDED_FIXTURE_URL"],
              let url = URL(string: rawURL) else {
            throw XCTSkip("Set VIVID_EMBEDDED_FIXTURE_URL to the local two-track MKV fixture")
        }
        let controller = try VividPlaybackController()
        let window = playbackWindow(for: controller.engine)
        defer { window.isHidden = true; window.rootViewController = nil }
        defer { controller.stop() }
        let spec = try VividLoadSpec(directURL: url, headers: [:], startPosition: 0, audioOnly: false)
        XCTAssertTrue(spec.options.externalSubtitles.isEmpty)
        let epoch = controller.beginLoad(spec)
        try await controller.finishLoad(epoch)
        try controller.validateEmbeddedSubtitleSelection(3)
        controller.selectSubtitleTrack(id: 3)
        controller.play()
        XCTAssertEqual(controller.engine.activeSubtitleTrackIndex, 3)
        let selected = try XCTUnwrap(controller.engine.subtitleTracks.first { $0.id == 3 })
        XCTAssertFalse(selected.isExternal)
        XCTAssertTrue(selected.isNativelyRenderedSubtitle)
        XCTAssertTrue(controller.engine.isSubtitleActive)
        XCTAssertNil(controller.engine.errorInfo)
    }

    func testMovieTimelineUsesExternalTrackStateWithoutRequiringAnAlias() throws {
        let controller = try VividPlaybackController()
        defer { controller.stop() }
        let raw = controller.engine.addExternalSubtitleTrack(
            ExternalSubtitleTrack(url: URL(fileURLWithPath: "/tmp/unaliased-subtitle.srt")))
        XCTAssertFalse(controller.containsSubtitle(appTrackID: Int64(raw.id)))
        XCTAssertTrue(controller.subtitleUsesMovieTimeline(appTrackID: Int64(raw.id), slot: .primary))
        XCTAssertTrue(controller.subtitleUsesMovieTimeline(appTrackID: Int64(raw.id), slot: .secondary))
        controller.engine.selectSubtitleTrack(index: raw.id)
        XCTAssertTrue(controller.subtitleUsesMovieTimeline(appTrackID: nil, slot: .primary))
        XCTAssertFalse(controller.subtitleUsesMovieTimeline(appTrackID: nil, slot: .secondary))
        XCTAssertFalse(controller.subtitleUsesMovieTimeline(appTrackID: 3, slot: .primary))
        XCTAssertFalse(controller.subtitleUsesMovieTimeline(
            appTrackID: Int64.max, slot: .primary))
        let alias = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 4)
        controller.addExternalSubtitleTrack(
            ExternalSubtitleTrack(url: URL(fileURLWithPath: "/tmp/aliased-subtitle.srt")), appTrackID: alias)
        XCTAssertTrue(controller.subtitleUsesMovieTimeline(appTrackID: alias, slot: .primary))
    }

    func testControllerConstructsOnlyVividEngine() throws {
        let controller = try VividPlaybackController()
        XCTAssertEqual(controller.engine.state, .idle)
        controller.setVolume(0.4)
        controller.setMuted(true)
        controller.setVolume(0.7)
        XCTAssertTrue(controller.isMuted)
        XCTAssertEqual(controller.volume, 0.7, accuracy: 0.001)
        XCTAssertEqual(controller.engine.volume, 0, accuracy: 0.001)
        controller.setMuted(false)
        XCTAssertEqual(controller.engine.volume, 0.7, accuracy: 0.001)

        let appTrackID = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 42)
        controller.addExternalSubtitleTrack(
            ExternalSubtitleTrack(url: URL(fileURLWithPath: "/tmp/subtitle.srt")),
            appTrackID: appTrackID
        )
        XCTAssertTrue(controller.containsSubtitle(appTrackID: appTrackID))
        XCTAssertEqual(
            controller.appSubtitleID(forVividID: try XCTUnwrap(controller.engine.subtitleTracks.first(where: \.isExternal)).id),
            appTrackID
        )
        controller.stop()
    }

    func testReplacementPreparationInvalidatesOutgoingLoadAndAllowsSuccessorEpoch() throws {
        let controller = try VividPlaybackController()
        defer { controller.stop() }
        let spec = try VividLoadSpec(
            directURL: URL(string: "https://dev.example.test/api/v1/stream/session")!,
            headers: [:],
            startPosition: 0,
            audioOnly: false
        )

        let outgoingEpoch = controller.beginLoad(spec)
        XCTAssertEqual(controller.activeLoadEpoch, outgoingEpoch)
        XCTAssertNotNil(controller.activeSpec)
        XCTAssertTrue(controller.shouldPlayWhenReady)

        controller.prepareForReplacement()

        XCTAssertNil(controller.activeLoadEpoch)
        XCTAssertNil(controller.activeSpec)
        XCTAssertEqual(controller.engine.state, .idle)
        XCTAssertTrue(controller.shouldPlayWhenReady)

        let successorEpoch = controller.beginLoad(spec)
        XCTAssertNotEqual(successorEpoch, outgoingEpoch)
        XCTAssertEqual(controller.activeLoadEpoch, successorEpoch)
    }

    func testNextEpisodeRequiresItsOwnNativePicture() {
        let outgoing = NSObject()
        let successor = NSObject()
        XCTAssertFalse(VividNativeFrameReadiness.accepts(item: outgoing, current: outgoing,
                                                        outgoing: outgoing, alreadyPresented: false))
        XCTAssertFalse(VividNativeFrameReadiness.accepts(item: outgoing, current: successor,
                                                        outgoing: outgoing, alreadyPresented: false))
        XCTAssertTrue(VividNativeFrameReadiness.accepts(item: successor, current: successor,
                                                       outgoing: outgoing, alreadyPresented: false))
        XCTAssertFalse(VividNativeFrameReadiness.accepts(item: successor, current: successor,
                                                        outgoing: outgoing, alreadyPresented: true))
        XCTAssertFalse(VividNativeFrameReadiness.accepts(item: successor, current: nil,
                                                        outgoing: outgoing, alreadyPresented: false))
    }

    func testNativeSubtitleHandoffReappliesOnlyAtPresentationBoundaries() {
        var handoff = VividNativeSubtitleHandoff()
        let original = NSObject()
        let replacement = NSObject()
        XCTAssertTrue(handoff.needsUpdate(item: original, track: 3, active: false))
        XCTAssertFalse(handoff.needsUpdate(item: original, track: 3, active: false))
        XCTAssertTrue(handoff.needsUpdate(item: original, track: 3, active: true))
        XCTAssertFalse(handoff.needsUpdate(item: original, track: 3, active: true))
        // Track switches and Off must reach the receiver while it stays active.
        XCTAssertTrue(handoff.needsUpdate(item: original, track: 8, active: true))
        XCTAssertTrue(handoff.needsUpdate(item: original, track: nil, active: true))
        // An audio switch can rebuild the item without changing the subtitle.
        XCTAssertTrue(handoff.needsUpdate(item: replacement, track: nil, active: true))
        XCTAssertTrue(handoff.needsUpdate(item: replacement, track: 8, active: true))
        XCTAssertTrue(handoff.needsUpdate(item: replacement, track: 8, active: false))
        XCTAssertFalse(handoff.needsUpdate(item: replacement, track: 8, active: false))
        handoff.reset()
        XCTAssertTrue(handoff.needsUpdate(item: replacement, track: 8, active: false))
    }

    func testNativeRoutesKeepSessionAndReceiverAuthenticationBoundaries() {
        XCTAssertTrue(VideoRoute.loopback.usesNativeVideoSession)
        XCTAssertTrue(VideoRoute.remoteBypass.usesNativeVideoSession)
        XCTAssertTrue(VideoRoute.loopback.isReceiverFetchable(hasCommittedLoad: true, hasCustomHeaders: true))
        XCTAssertFalse(VideoRoute.loopback.isReceiverFetchable(hasCommittedLoad: false, hasCustomHeaders: false))
        XCTAssertFalse(VideoRoute.remoteBypass.isReceiverFetchable(hasCommittedLoad: true, hasCustomHeaders: true))
        XCTAssertTrue(VideoRoute.remoteBypass.isReceiverFetchable(hasCommittedLoad: true, hasCustomHeaders: false))
        for route in [VideoRoute.none, .sampleBuffer, .audio] {
            XCTAssertFalse(route.usesNativeVideoSession)
            XCTAssertFalse(route.isReceiverFetchable(hasCommittedLoad: true, hasCustomHeaders: false))
        }
    }

    func testReplacementExternalPlaybackPolicyOnlyWinsForReceiverSafeSuccessor() {
        XCTAssertTrue(VividPlaybackController.externalPlaybackAllowed(
            activePolicy: false,
            preservedReplacementPolicy: true,
            preservedPolicyIsReceiverSafe: true
        ))
        XCTAssertFalse(VividPlaybackController.externalPlaybackAllowed(
            activePolicy: false,
            preservedReplacementPolicy: true,
            preservedPolicyIsReceiverSafe: false
        ))
        XCTAssertFalse(VividPlaybackController.externalPlaybackAllowed(
            activePolicy: true,
            preservedReplacementPolicy: false,
            preservedPolicyIsReceiverSafe: true
        ))
        XCTAssertTrue(VividPlaybackController.externalPlaybackAllowed(
            activePolicy: true,
            preservedReplacementPolicy: nil,
            preservedPolicyIsReceiverSafe: false
        ))
    }

    /// Opt-in shared-dev proof for the complete server -> StreamRequest ->
    /// Vivid boundary. The fixture stays outside the repository because it
    /// contains a short-lived bearer credential. Normal test runs skip this;
    /// validation supplies only its mode-0600 path through the test process
    /// environment.
    func testLiveHeaderAuthenticatedStreamLoadsAndAdvancesInVivid() async throws {
        guard let fixturePath = ProcessInfo.processInfo.environment["VIVID_LIVE_FIXTURE_PATH"],
              !fixturePath.isEmpty else {
            throw XCTSkip("Set VIVID_LIVE_FIXTURE_PATH for shared-dev playback proof")
        }

        let fixtureURL = URL(fileURLWithPath: fixturePath)
        let data = try Data(contentsOf: fixtureURL)
        let decoder = JSONDecoder()
        let fixtures: [LiveStreamFixture]
        if let envelope = try? decoder.decode(LiveStreamFixtureEnvelope.self, from: data) {
            fixtures = envelope.streams
        } else {
            fixtures = [try decoder.decode(LiveStreamFixture.self, from: data)]
        }
        XCTAssertFalse(fixtures.isEmpty, "Live fixture envelope must contain at least one stream")

        for fixture in fixtures {
            try await assertLiveFixtureLoadsAndAdvances(fixture)
        }
    }

    private func assertLiveFixtureLoadsAndAdvances(_ fixture: LiveStreamFixture) async throws {
        let label = fixture.label ?? "live stream"
        guard let scheme = fixture.url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              fixture.url.host != nil else {
            return XCTFail("\(label): URL must be an absolute HTTP(S) URL")
        }
        XCTAssertNotNil(
            fixture.headers.first { $0.key.caseInsensitiveCompare("Authorization") == .orderedSame },
            "\(label): fixture must exercise Vivid's authenticated HTTP transport"
        )

        let controller = try VividPlaybackController()
        let window = playbackWindow(for: controller.engine)
        defer { window.isHidden = true; window.rootViewController = nil }
        defer { controller.stop() }
        let spec = try VividLoadSpec(
            directURL: fixture.url,
            headers: fixture.headers,
            startPosition: 0,
            audioOnly: false
        )
        let epoch = controller.beginLoad(spec)
        try await controller.finishLoad(epoch)

        XCTAssertNotEqual(controller.engine.videoRoute, .none)
        XCTAssertGreaterThan(controller.engine.duration, 0)
        XCTAssertFalse(controller.engine.audioTracks.isEmpty)

        controller.play()
        let deadline = Date().addingTimeInterval(15)
        while controller.engine.clock.currentTime <= 0.25, Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertGreaterThan(
            controller.engine.clock.currentTime,
            0.25,
            "\(label): Vivid loaded the authenticated source but its playback clock never advanced"
        )
    }

    // MARK: - Deferred track selection

    // Vivid publishes its track inventory during startup, before it has
    // dispatched the source onto a decode backend. A deferred pick applied
    // there makes the engine rebuild its pipeline on a route it has not chosen
    // yet, which on a software-decode source (VC-1) is rejected for the codec
    // and takes the in-flight load down with it — the player then sits on the
    // spinner forever. The gate is what keeps that pick held.

    func testDeferredTrackSelectionIsHeldUntilTheLoadIsEstablished() {
        XCTAssertEqual(
            DeferredTrackSelectionGate.outcome(
                isLoadEstablished: false,
                engineAlreadyMatches: false
            ),
            .deferUntilEstablished
        )
        XCTAssertEqual(
            DeferredTrackSelectionGate.outcome(
                isLoadEstablished: false,
                engineAlreadyMatches: true
            ),
            .deferUntilEstablished,
            "an unestablished load must not consume the pending pick even when it looks satisfied"
        )
    }

    func testEstablishedLoadSkipsTheEngineCallWhenTheTrackAlreadyMatches() {
        XCTAssertEqual(
            DeferredTrackSelectionGate.outcome(
                isLoadEstablished: true,
                engineAlreadyMatches: true
            ),
            .adoptWithoutEngineCall
        )
    }

    func testEstablishedLoadDrivesTheEngineWhenTheTrackDiffers() {
        XCTAssertEqual(
            DeferredTrackSelectionGate.outcome(
                isLoadEstablished: true,
                engineAlreadyMatches: false
            ),
            .applyToEngine
        )
    }

    // MARK: - Play during in-flight load

    // `beginLoad` installs spec/epoch before `engine.load` returns. That
    // window looks like a background teardown (route `.none`, session not
    // ready). Play in that window must not call `reloadAtCurrentPosition()`,
    // which starts a second `load` and cancels startup.

    func testPlayDuringUncommittedLoadDoesNotRestore() {
        XCTAssertEqual(
            VividPlayIntent.action(
                hasCommittedActiveLoad: false,
                sessionRequiresRestore: true
            ),
            .ignore
        )
        XCTAssertEqual(
            VividPlayIntent.action(
                hasCommittedActiveLoad: false,
                sessionRequiresRestore: false
            ),
            .ignore,
            "an uncommitted load must not start transport even when the route looks live"
        )
    }

    func testReplacementAndSpeedSettingsPreserveExplicitPause() async throws {
        let file = try embeddedMediaFixture()
        defer { try? FileManager.default.removeItem(at: file) }
        let controller = try VividPlaybackController()
        let window = playbackWindow(for: controller.engine)
        defer { window.isHidden = true; window.rootViewController = nil }

        func waitForInitialSeek() async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while controller.engine.state == .seeking && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        controller.setMuted(true)
        defer { controller.stop() }
        let spec = try VividLoadSpec(
            directURL: file, headers: [:], startPosition: 0, audioOnly: true)
        let first = controller.beginLoad(spec, shouldPlayWhenReady: false)
        try await controller.finishLoad(first)
        controller.pause()
        controller.setSpeed(1.5)
        XCTAssertFalse(controller.shouldPlayWhenReady)
        try await waitForInitialSeek()
        XCTAssertEqual(controller.engine.state, .paused)
        controller.prepareForReplacement()
        XCTAssertFalse(controller.shouldPlayWhenReady)
        let replacement = controller.beginLoad(spec, shouldPlayWhenReady: controller.shouldPlayWhenReady)
        try await controller.finishLoad(replacement)
        controller.setSpeed(1.5)
        XCTAssertFalse(controller.shouldPlayWhenReady)
        try await waitForInitialSeek()
        XCTAssertEqual(controller.engine.state, .paused)
        controller.play()
        let deadline = Date().addingTimeInterval(5)
        while controller.engine.currentTime <= 0 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertGreaterThan(controller.engine.currentTime, 0)
        XCTAssertTrue(controller.shouldPlayWhenReady)
        XCTAssertNil(controller.engine.errorInfo)
    }

    func testTransportIntentCanChangeDuringAnUncommittedLoad() throws {
        let controller = try VividPlaybackController()
        defer { controller.stop() }
        let spec = try VividLoadSpec(
            directURL: URL(string: "https://dev.example.test/media.mp4")!,
            headers: [:],
            startPosition: 0,
            audioOnly: false
        )

        controller.beginLoad(spec, shouldPlayWhenReady: false)
        XCTAssertFalse(controller.shouldPlayWhenReady)

        // Play is deliberately ignored by the engine until finishLoad, but
        // the user's intent must still be retained for the commit boundary.
        controller.play()
        XCTAssertTrue(controller.shouldPlayWhenReady)

        controller.pause()
        XCTAssertFalse(controller.shouldPlayWhenReady)
    }

    func testPlayAfterCommitRestoresATornDownSession() {
        XCTAssertEqual(
            VividPlayIntent.action(
                hasCommittedActiveLoad: true,
                sessionRequiresRestore: true
            ),
            .restoreThenPlay
        )
    }

    func testPlayAfterCommitStartsTransportWhenTheSessionIsLive() {
        XCTAssertEqual(
            VividPlayIntent.action(
                hasCommittedActiveLoad: true,
                sessionRequiresRestore: false
            ),
            .play
        )
    }
}

// A real loopback server exercises Lucid's native HTTP transport, including
// full requests and the bounded or open-ended ranges used by media readers.
// Unchecked because `connections` is a plain array; it's only touched on
// `queue`, where the listener and its connections deliver their callbacks.
private final class CredentialPlaybackServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "VividTests.credentialPlayback")
    private let media: Data
    private var connections: [NWConnection] = []

    init(media: Data) throws {
        self.media = media
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            // Only read and written on `queue`, where the listener reports
            // its state, so the continuation resumes once.
            nonisolated(unsafe) var waiting = true
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, waiting else { return }
                switch state {
                case .ready:
                    guard let port = self.listener.port else { return }
                    waiting = false
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(port.rawValue)/media.mkv")!)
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
                self.receive(connection, accumulated: Data())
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

    private func receive(_ connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, complete, error in
            guard let self else { connection.cancel(); return }
            var request = accumulated
            if let data { request.append(data) }
            guard request.count <= 32_768, error == nil else { connection.cancel(); return }
            if let text = String(data: request, encoding: .utf8), text.contains("\r\n\r\n") {
                self.respond(connection, request: text)
            } else if complete {
                connection.cancel()
            } else {
                self.receive(connection, accumulated: request)
            }
        }
    }

    private func respond(_ connection: NWConnection, request: String) {
        let rangeLine = request.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("range:") }
        var start = 0
        var end = media.count - 1
        if let rangeLine {
            let value = rangeLine.dropFirst("range:".count).trimmingCharacters(in: .whitespaces)
            let bounds = value.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
            guard value.lowercased().hasPrefix("bytes="), bounds.count == 2,
                  let lower = Int(bounds[0]), lower >= 0, lower < media.count,
                  bounds[1].isEmpty || Int(bounds[1]).map({ $0 >= lower }) == true else {
                let headers = "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(media.count)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(headers.utf8), completion: .contentProcessed { _ in connection.cancel() })
                return
            }
            start = lower
            end = min(Int(bounds[1]) ?? end, end)
        }
        let status = rangeLine == nil ? "200 OK" : "206 Partial Content"
        let contentRange = rangeLine == nil ? "" : "Content-Range: bytes \(start)-\(end)/\(media.count)\r\n"
        let headers = "HTTP/1.1 \(status)\r\nContent-Type: application/octet-stream\r\nAccept-Ranges: bytes\r\n\(contentRange)Content-Length: \(end - start + 1)\r\nETag: \"playback-fixture\"\r\nConnection: close\r\n\r\n"
        let response = Data(headers.utf8) + media.subdata(in: start..<(end + 1))
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
}
