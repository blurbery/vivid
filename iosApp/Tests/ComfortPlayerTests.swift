// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

// MARK: - Subtitles and audio with nothing chosen

/// Language set to None, Prefer SDH, and audio description asked for by the
/// device.
@MainActor
final class ComfortTrackChoiceTests: XCTestCase {
    private typealias Audio = VividInitialAudioPreference

    private func settings(language: String = PlaybackPrefSentinel.none, mode: String = "auto",
                          forced: Bool = true, sdh: Bool = false) throws -> PlayerSettings {
        let name = "vivid-comfort-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        let settings = PlayerSettings(defaults: defaults, activeScope: { nil })
        settings.preferredSubtitleLanguage = language
        settings.preferredSubtitleMode = mode
        settings.showForcedSubtitles = forced
        settings.preferSDHSubtitles = sdh
        return settings
    }

    private func track(_ id: Int64, _ language: String?, forced: Bool = false, sdh: Bool = false,
                       isDefault: Bool = false) -> PlayerTrack {
        PlayerTrack(trackId: id, kind: .sub, title: nil, lang: language, codec: "subrip", audioChannelCount: nil,
                    bitrate: nil, isDefault: isDefault, isForced: forced, isHearingImpaired: sdh, isExternal: false,
                    isSelected: false, ffIndex: Int(id), srcId: nil)
    }

    private func pick(_ tracks: [PlayerTrack], audio: String?, _ settings: PlayerSettings) -> SubtitleAutoSelection {
        let prefs = PlayerViewModel.localSubtitlePrefs(settings)
        return SubtitleAutoResolver.resolve(.init(
            preferredLanguage: prefs.preferredLanguage, additionalPreferredLanguages: prefs.additionalPreferredLanguages,
            mode: prefs.mode, showForced: prefs.showForced, forcedOnly: prefs.forcedOnly,
            forcedFollowsAudio: prefs.forcedFollowsAudio, preferAccessibilityTracks: prefs.preferAccessibilityTracks,
            disableWhenNoLanguageMatch: prefs.disableWhenNoLanguageMatch, trackSignature: prefs.trackSignature,
            fallbackLanguages: prefs.fallbackLanguages, availableSubtitles: tracks, currentAudioLanguage: audio
        ))
    }

    func testNoLanguageStillShowsNothingByItself() throws {
        let full = track(1, "eng", isDefault: true)
        let forced = track(2, "eng", forced: true)
        for sdh in [true, false] {
            XCTAssertEqual(pick([full, forced], audio: "eng", try settings(sdh: sdh)), .disable)
        }
    }

    func testAChosenLanguageAndAlwaysAreUnchanged() throws {
        let full = track(1, "eng")
        let forced = track(2, "eng", forced: true)
        XCTAssertEqual(pick([full, forced], audio: "jpn", try settings(language: "en")), .select(full))
        XCTAssertEqual(pick([full, forced], audio: "eng", try settings(language: "en")), .select(forced))
        XCTAssertEqual(pick([full], audio: "eng", try settings(mode: "always")), .select(full))
    }

    func testPreferSDHChoosesItWithinTheChosenLanguageOnly() throws {
        let plain = track(1, "eng")
        let sdh = track(2, "eng", sdh: true)
        let frenchSDH = track(3, "fra", sdh: true)
        XCTAssertEqual(pick([plain, sdh], audio: "jpn", try settings(language: "en")), .select(plain))
        let preferring = try settings(language: "en", sdh: true)
        XCTAssertEqual(pick([plain, sdh, frenchSDH], audio: "jpn", preferring), .select(sdh))
        XCTAssertEqual(pick([plain, frenchSDH], audio: "jpn", preferring), .select(plain))
    }

    private func audio(_ language: String?, _ title: String? = nil, isDefault: Bool = false) -> AudioTrack {
        AudioTrack(index: nil, codec: "ac3", channels: 6, channelLayout: nil, bitrate: nil, sampleRate: nil,
                   language: language, title: title, embeddedTitle: nil, isDefault: isDefault)
    }

    func testADeviceAskingForAudioDescriptionGetsItInTheSameLanguage() {
        let tracks = [audio("fra", "Audio Description"), audio("eng", isDefault: true), audio("eng", "Audio Description")]
        func start(_ language: String, manual: Int? = nil, asks: Bool = true) -> Int? {
            Audio.selectedOrdinal(manual: manual, tracks: tracks, preferredLanguage: language, prefersDescription: asks)
        }
        XCTAssertEqual(start("en"), 2)
        XCTAssertEqual(start(""), 2, "The file's default sets the language")
        XCTAssertEqual(start("en", asks: false), 1, "Everyone else is as before")
        XCTAssertEqual(start("en", manual: 1), 1, "A pick wins")
        // Without a default the first normal track sets the language.
        let unmarked = [audio("fra", "Audio Description"), audio("eng"), audio("eng", "AD")]
        XCTAssertEqual(Audio.selectedOrdinal(manual: nil, tracks: unmarked, preferredLanguage: "", prefersDescription: true), 2)
        // Only one in another language: the chosen language stays.
        XCTAssertEqual(Audio.selectedOrdinal(manual: nil, tracks: Array(tracks.prefix(2)), preferredLanguage: "en",
                                             prefersDescription: true), 1)
    }

    /// The next episode keeps the normal track picked over the description.
    func testANormalTrackPickedByHandCarriesOn() {
        let tracks = [audio("eng", isDefault: true), audio("eng", "Audio Description")]
        let carried = Audio.carriedLanguage("eng", purpose: .main, prefersDescription: true)
        XCTAssertEqual(Audio.selectedOrdinal(manual: nil, tracks: tracks, preferredLanguage: carried,
                                             prefersDescription: true), 0)
        XCTAssertTrue(SubtitleAutoResolver.languagesMatch(carried, "en"))
        XCTAssertEqual(Audio.carriedLanguage("eng", purpose: .main, prefersDescription: false), "eng")
    }

    func testOnlyDescribedVideoCountsAsAskingForIt() {
        XCTAssertTrue(AudioDescriptionPreference.asksForDescription(["public.accessibility.describes-video"]))
        XCTAssertFalse(AudioDescriptionPreference.asksForDescription(["public.auxiliary-content"]))
        XCTAssertFalse(AudioDescriptionPreference.asksForDescription([]))
    }
}

// MARK: - The settings themselves

@MainActor
final class ComfortSettingsTests: XCTestCase {
    /// The recap switch was part of Auto-Skip Intros & Recaps.
    func testTheRecapSwitchCopiesTheOldChoiceOnce() throws {
        for old in [true, false] {
            let name = "vivid-comfort-" + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            defaults.set(old, forKey: "player.serverDeviceSettings.one.skipIntros")
            #if os(iOS)
            defaults.set("one", forKey: "player.legacyMigrationOwner")
            #endif
            func load() -> PlayerSettings { PlayerSettings(defaults: defaults, activeScope: { "one" }) }
            let first = load()
            XCTAssertEqual(first.autoSkipRecap, old)
            // From then on each has its own.
            first.setAutoSkipIntro(!old)
            let second = load()
            XCTAssertEqual(second.autoSkipIntro, !old)
            XCTAssertEqual(second.autoSkipRecap, old)
        }
    }

    func testStillWatchingIsOffUntilChosenAndKeepsToItsChoices() throws {
        let name = "vivid-comfort-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        func load() -> PlayerSettings { PlayerSettings(defaults: defaults, activeScope: { nil }) }
        XCTAssertEqual(load().stillWatchingEpisodes, 0)
        load().stillWatchingEpisodes = 5
        XCTAssertEqual(load().stillWatchingEpisodes, 5)
        defaults.set(-4, forKey: "player.stillWatchingEpisodes")
        XCTAssertEqual(load().stillWatchingEpisodes, 0)
    }

    func testARecapFollowsItsOwnSwitch() throws {
        for (intros, recaps) in [(true, false), (false, true)] {
            let model = try PlayerPolishFixture.make(in: self, position: 20).model
            let settings = model.settings
            let saved = settings.autoSkipRecap
            defer { settings.autoSkipRecap = saved }
            VividPlaybackHold.shared.resetForTesting()
            settings.autoSkipIntro = intros
            settings.autoSkipRecap = recaps
            model.recapRange = TimeRange(start: 10, end: 60)
            model.introRange = TimeRange(start: 80, end: 140)
            model.autoSkipIntroIfNeeded(at: 20)
            XCTAssertEqual(model.introAutoSkipCountdownSeconds != nil, recaps)
            model.currentTime = 90
            model.autoSkipIntroIfNeeded(at: 90)
            XCTAssertEqual(model.introAutoSkipCountdownSeconds != nil, intros)
            XCTAssertTrue(model.showIntroSkip, "The button is there either way")
        }
    }
}

// MARK: - Falling asleep

@MainActor
final class ComfortStillWatchingTests: XCTestCase {
    private var saved = 0

    override func setUp() async throws {
        try await super.setUp()
        saved = PlayerSettings.shared.stillWatchingEpisodes
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        PlayerSettings.shared.stillWatchingEpisodes = saved
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    private func player(limit: Int, starts: Int) throws -> (model: PlayerViewModel, epoch: VividPlaybackController.LoadEpoch) {
        let fixture = try PlayerPolishFixture.make(in: self)
        fixture.model.hasStartedPlayback = true
        fixture.model.settings.stillWatchingEpisodes = limit
        fixture.model.unattendedStarts = starts
        return (fixture.model, fixture.epoch)
    }

    private func end(_ model: PlayerViewModel, _ epoch: VividPlaybackController.LoadEpoch) {
        model.currentTime = PlayerPolishFixture.duration - 3
        model.handleVividEvent(.init(epoch: epoch, event: .ended))
    }

    func testNextUpWaitsAfterTheChosenNumberAndAppleTVMaySleep() throws {
        let (model, epoch) = try player(limit: 3, starts: 3)
        model.updateNextUpPresentation(for: 3_580)
        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertNil(model.nextUpCountdownSeconds)
        model.updateNextUpPresentation(for: 3_599.9)
        let loads = model.freshLoadGeneration
        end(model, epoch)
        XCTAssertTrue(model.nextUpScreenVideoEnded)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertEqual(model.freshLoadGeneration, loads)
        XCTAssertTrue(model.settings.autoPlayNextEpisode)
        XCTAssertTrue(model.allowsDeviceSleep)
    }

    /// Turning it on part-way through a run of episodes starts afresh.
    func testNothingIsCountedWhileItsOff() throws {
        let (model, _) = try player(limit: 0, starts: 0)
        for _ in 0..<4 { model.noteNextTitle(.automatic) }
        model.settings.stillWatchingEpisodes = 3
        XCTAssertFalse(model.stillWatchingStopsAutoplay)
        for _ in 0..<3 { model.noteNextTitle(.automatic) }
        XCTAssertTrue(model.stillWatchingStopsAutoplay)
    }

    func testOffAndFewerStartsPlayOn() throws {
        for (limit, starts) in [(0, 50), (3, 2)] {
            let (model, epoch) = try player(limit: limit, starts: starts)
            end(model, epoch)
            XCTAssertNotNil(model.nextUpCountdownTask, "\(limit), \(starts)")
        }
    }

    func testOnlyStartsNobodyAskedForCount() throws {
        let (model, _) = try player(limit: 3, starts: 1)
        model.debugFreshLoadInterceptor = { _, _ in true }
        model.playNextEpisode(startOrigin: .automatic)
        XCTAssertEqual(model.unattendedStarts, 2)
        model.playNextEpisodeNow()
        XCTAssertEqual(model.unattendedStarts, 0)
    }

    func testAnyPressStartsTheCountAgain() throws {
        let presses: [(String, (PlayerViewModel) -> Void)] = [
            ("controls", { $0.toggleControls(cause: .videoTap) }),
            ("play or pause", { $0.togglePlayPause() }),
            ("skip", { $0.skipBackward(10, revealingControls: false) }),
            ("scrub", { $0.beginScrub(fraction: 0.5) }),
            ("Lock Screen", { $0.handleNowPlayingPlay() }),
            ("sleep timer", { $0.setSleepTimer(.off) }),
            ("menu", { $0.openHUD() }),
            ("picture mode", { $0.setVideoGravity($0.settings.videoGravity) }),
        ]
        for (name, press) in presses {
            let (model, _) = try player(limit: 3, starts: 3)
            press(model)
            XCTAssertEqual(model.unattendedStarts, 0, name)
        }
    }

    func testAnAutomaticSkipIsNotAPress() throws {
        let (model, _) = try player(limit: 3, starts: 2)
        // Controls that stay up would otherwise be refreshed by the seek.
        model.showControls = true
        model.settings.autoSkipCredits = true
        model.nextUpEpisode = nil
        model.creditsRange = TimeRange(start: 3_000, end: 3_100)
        model.currentTime = 3_010
        model.autoSkipCreditsIfNeeded(at: 3_010)
        XCTAssertEqual(model.currentTime, 3_100)
        XCTAssertEqual(model.unattendedStarts, 2)
    }

    /// A load puts subtitle choices back through the viewer's own calls.
    func testWhatThePlayerDoesByItselfIsNotAPress() throws {
        let (model, _) = try player(limit: 3, starts: 2)
        model.withoutNotingViewer {
            model.withoutNotingViewer { model.scheduleHideControls() }
            model.disableSubtitles()
        }
        XCTAssertEqual(model.unattendedStarts, 2)
        model.disableSubtitles()
        XCTAssertEqual(model.unattendedStarts, 0)
    }

    func testWatchingTogetherCounts() throws {
        let (model, _) = try player(limit: 3, starts: 3)
        model.prismSessionEnded()
        XCTAssertEqual(model.unattendedStarts, 0)
    }

    func testAPrismGroupsPlayAndPauseCount() throws {
        for command in [PrismPlayerCommand.play, .pause] {
            let (model, _) = try player(limit: 3, starts: 3)
            model.prismApply(command)
            XCTAssertEqual(model.unattendedStarts, 0)
        }
    }

    func testARunningSleepTimerDecidesAlone() throws {
        let (model, epoch) = try player(limit: 3, starts: 0)
        model.setSleepTimer(.minutes(60))
        model.unattendedStarts = 9
        end(model, epoch)
        XCTAssertNotNil(model.nextUpCountdownTask)
    }
}

// MARK: - A pause that was too long, and offline Next Up

@MainActor
final class ComfortLongPauseTests: XCTestCase {
    func testALongPauseIsNotAFailureAndLetsAppleTVSleep() throws {
        for (reason, isLongPause) in [(SiloPlaybackSessionEnd.Reason.pausedTimeout, true), (.ended, false)] {
            let model = try PlayerPolishFixture.make(in: self).model
            XCTAssertTrue(model.leaveServerEndedSession(
                .init(reason: reason, serverMessage: nil), source: "progress",
                expectedSessionId: model.activePlaybackSessionId))
            XCTAssertEqual(model.endedByLongPause, isLongPause)
            XCTAssertEqual(model.allowsDeviceSleep, isLongPause)
            XCTAssertNil(model.freshLoadTask, "Nothing starts again by itself")
        }
    }

    // MARK: Offline Next Up

    func testTheLastDownloadNamesTheEpisodeThatIsNotDownloaded() throws {
        let model = try PlayerPolishFixture.make(in: self, offline: true).model
        model.offlineUnnumberedLookup = { _ in false }
        let key = CacheKey.itemEpisodes(seriesId: "fixture-series", seasonNumber: 1)
        let kept = ResponseCache.shared.get(key, as: EpisodesResponse.self)
        defer {
            ResponseCache.shared.remove(key)
            if let kept { ResponseCache.shared.set(kept, for: key) }
        }
        ResponseCache.shared.remove(key)
        model.offlinePlaybackContext?.lastEpisodeNumber = 1
        XCTAssertNil(model.nextEpisodeNotDownloaded, "Not known")
        let season = try JSONDecoder().decode(EpisodesResponse.self, from: Data(#"""
        {"episodes":[{"contentId":"a","seasonNumber":1,"episodeNumber":1,"title":"One"},
                     {"contentId":"b","seasonNumber":1,"episodeNumber":2,"title":"Two"}]}
        """#.utf8))
        ResponseCache.shared.set(season, for: key)
        XCTAssertEqual(model.nextEpisodeNotDownloaded?.message, "Episode 2 isn't downloaded")
        // A double episode holds it.
        model.offlinePlaybackContext?.lastEpisodeNumber = 2
        XCTAssertNil(model.nextEpisodeNotDownloaded)
    }
}

#if os(iOS)
// MARK: - Switch Control

@MainActor
final class ComfortSwitchControlTests: XCTestCase {
    func testControlsWaitForSwitchControlAndCanBeBroughtBack() throws {
        for running in [true, false] {
            let model = try PlayerPolishFixture.make(in: self).model
            model.isVoiceOverRunning = { false }
            model.isSwitchControlRunning = { running }
            model.revealControlsForVoiceOver()
            XCTAssertTrue(model.showControls)
            XCTAssertEqual(model.hideControlsTask == nil, running)
            model.dismissControls()
            XCTAssertTrue(model.needsVoiceOverReveal(isHalfFolded: false))
        }
    }
}
#endif

private extension PlaybackSessionBridge {
    func startAs(profile: String) { debugStartProfileId = profile }
}
