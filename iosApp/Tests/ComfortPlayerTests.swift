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

/// Forced lines with Language set to None, Prefer SDH, and audio description
/// asked for by the device.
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

    func testForcedLinesShowInTheAudiosLanguageWithNoLanguageChosen() throws {
        let full = track(1, "eng", isDefault: true)
        let forced = track(2, "eng", forced: true)
        let french = track(3, "fra", forced: true)
        for sdh in [true, false] {
            let chosen = try settings(sdh: sdh)
            XCTAssertEqual(pick([full, french, forced], audio: "en", chosen), .select(forced))
            XCTAssertEqual(pick([full, french, forced], audio: "fre", chosen), .select(french), "Switched mid-film")
            // Never the full track, another language's or a guess.
            XCTAssertEqual(pick([full, french], audio: "eng", chosen), .disable)
            for unknown in [nil, "und", ""] as [String?] {
                XCTAssertEqual(pick([full, forced], audio: unknown, chosen), .disable)
            }
        }
        XCTAssertEqual(pick([full, forced], audio: "eng", try settings(forced: false)), .disable)
        XCTAssertEqual(pick([full, forced], audio: "eng", try settings(mode: "off")), .disable)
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

// MARK: - Forced lines nobody asked for

@MainActor
final class ComfortAutomaticForcedLineTests: XCTestCase {
    private var saved: (language: String, mode: String, forced: Bool, device: Bool)!

    override func setUp() async throws {
        try await super.setUp()
        let settings = PlayerSettings.shared
        saved = (settings.preferredSubtitleLanguage, settings.preferredSubtitleMode, settings.showForcedSubtitles,
                 settings.subtitleMatchesSystemAppearance)
        settings.setSubtitleMatchesSystemAppearance(false)
        settings.preferredSubtitleLanguage = PlaybackPrefSentinel.none
        settings.preferredSubtitleMode = "auto"
        settings.showForcedSubtitles = true
    }

    override func tearDown() async throws {
        let settings = PlayerSettings.shared
        settings.preferredSubtitleLanguage = saved.language
        settings.preferredSubtitleMode = saved.mode
        settings.showForcedSubtitles = saved.forced
        settings.setSubtitleMatchesSystemAppearance(saved.device)
        try await super.tearDown()
    }

    private func track(_ id: Int64, forced: Bool, external: Bool = false) -> PlayerTrack {
        PlayerTrack(trackId: id, kind: .sub, title: nil, lang: "eng", codec: external ? "pgssub" : "subrip",
                    audioChannelCount: nil, bitrate: nil, isDefault: false, isForced: forced, isHearingImpaired: false,
                    isExternal: external, isSelected: false, ffIndex: Int(id), srcId: nil)
    }

    private func model(selecting id: Int64? = nil) throws -> PlayerViewModel {
        let model = try PlayerPolishFixture.make(in: self).model
        model.hasStartedPlayback = true
        model.audioTracks = [PlayerTrack(
            trackId: 1, kind: .audio, title: nil, lang: "eng", codec: "aac", audioChannelCount: 2, bitrate: nil,
            isDefault: true, isForced: false, isHearingImpaired: false, isExternal: false, isSelected: true,
            ffIndex: 1, srcId: nil)]
        model.selectedAudioId = 1
        model.prefsForCurrentItem = model.automaticSubtitlePrefsSnapshot()
        model.selectedSubtitleId = id
        return model
    }

    /// A server would have to encode the video for it, and playback would
    /// load again just after it began.
    func testAServerIsNeverAskedToDrawThem() throws {
        let row = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 3)
        for (language, isPicked) in [(PlaybackPrefSentinel.none, false), ("en", true)] {
            PlayerSettings.shared.preferredSubtitleLanguage = language
            let model = try self.model()
            model.debugFreshLoadInterceptor = { _, _ in true }
            model.serverTranscodeSubtitles = ServerTranscodeSubtitles(burnedIndex: nil, failedIndex: nil, copiesVideo: false)
            model.serverBurnInRows = [track(row, forced: true, external: true)]
            model.subtitleTracks = model.serverBurnInRows
            model.applyAutoSubtitlePreferencesIfNeeded(forceReevaluation: true)
            XCTAssertEqual(model.selectedSubtitleId, isPicked ? row : nil, "Language \(language)")
        }
    }

    func testAReloadPicksThemAfreshAndAPickByHandIsCarried() throws {
        let model = try self.model(selecting: 4)
        model.subtitleTracks = [track(4, forced: true)]
        var request = try XCTUnwrap(model.lastLoadRequest)
        request.preferredSubtitleTrackIndex = 4
        request.keepsAutomaticSubtitles = true
        XCTAssertNil(model.leavingOutAutomaticForcedLines(request).preferredSubtitleTrackIndex)

        // A full track the system's own Automatic Subtitles asked for stays.
        model.subtitleTracks = [track(4, forced: false)]
        XCTAssertEqual(model.leavingOutAutomaticForcedLines(request).preferredSubtitleTrackIndex, 4)

        model.subtitleTracks = [track(4, forced: true)]
        model.hasExplicitSubtitleChoice = true
        request.keepsAutomaticSubtitles = false
        XCTAssertEqual(model.leavingOutAutomaticForcedLines(request).preferredSubtitleTrackIndex, 4)
        // Nor is a chosen language's own pick left out.
        model.hasExplicitSubtitleChoice = false
        request.keepsAutomaticSubtitles = true
        PlayerSettings.shared.preferredSubtitleLanguage = "en"
        model.prefsForCurrentItem = model.automaticSubtitlePrefsSnapshot()
        XCTAssertEqual(model.leavingOutAutomaticForcedLines(request).preferredSubtitleTrackIndex, 4)
    }

    /// A quality change is the load that would carry them to a transcode.
    func testAQualityChangeNeverSendsThemToTheServer() throws {
        let model = try self.model(selecting: 4)
        model.subtitleTracks = [track(4, forced: true)]
        var request = try XCTUnwrap(model.lastLoadRequest)
        request.preferredSubtitleTrackIndex = 4
        request.keepsAutomaticSubtitles = true
        var asked: PlayerViewModel.LoadRequest?
        model.debugFreshLoadInterceptor = { request, _ in
            asked = request
            return true
        }
        model.beginFreshLoad(request: request, progressPosition: nil, resumePositionOverride: 1_200)
        XCTAssertNil(try XCTUnwrap(asked).preferredSubtitleTrackIndex)
        XCTAssertNil(PlayerViewModel.serverBurnInCandidate(for: try XCTUnwrap(asked), usesNativeUser: true, failures: []))
    }

    /// Off for this title, or kept from the episode before, holds.
    func testOffByHandStaysOff() throws {
        let model = try self.model(selecting: 4)
        model.subtitleTracks = [track(4, forced: true)]
        model.disableSubtitles()
        model.reapplyAutomaticSubtitlePolicy()
        XCTAssertNil(model.selectedSubtitleId)
        // The next episode starts from what this viewing chose.
        model.hasExplicitSubtitleChoice = false
        model.reapplyAutomaticSubtitlePolicy()
        XCTAssertNil(model.selectedSubtitleId)
        // So does an episode of a series remembered as Off.
        model.viewingSubtitlePrefs = nil
        model.seriesSubtitlePrefsForCurrentItem = PlayerViewModel.viewingSubtitlePrefs(for: nil)
        model.reapplyAutomaticSubtitlePolicy()
        XCTAssertNil(model.selectedSubtitleId)
        model.seriesSubtitlePrefsForCurrentItem = nil
        model.reapplyAutomaticSubtitlePolicy()
        XCTAssertEqual(model.selectedSubtitleId, 4, "And with neither they show")
    }

    /// Someone asking a remote for subtitles gets the dialogue, as before.
    func testOnStillMeansFullSubtitles() throws {
        let forced = track(SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 4), forced: true, external: true)
        let full = track(SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 5), forced: false, external: true)
        let model = try self.model(selecting: forced.trackId)
        model.serverBurnInRows = [forced, full]
        model.subtitleTracks = [forced, full]
        XCTAssertEqual(model.subtitleToTurnOn()?.trackId, full.trackId)
        model.hasExplicitSubtitleChoice = true
        XCTAssertEqual(model.subtitleToTurnOn()?.trackId, forced.trackId, "Chosen by hand")
    }

    func testPictureBasedOnesNeverStopATransfer() throws {
        let row = track(SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: 4), forced: true, external: true)
        let model = try self.model(selecting: row.trackId)
        model.subtitleTracks = [row]
        XCTAssertEqual(model.handoffSubtitleIndex, -1)
        model.hasExplicitSubtitleChoice = true
        XCTAssertNil(model.handoffSubtitleIndex, "A pick the other device can't be given still does")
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

// MARK: - Resuming a little early

@MainActor
final class ComfortResumeTests: XCTestCase {
    private typealias Bridge = PlaybackSessionBridge

    private func version(intro: TimeRange? = nil, recap: TimeRange? = nil) -> FileVersion {
        PlayerPolishFixture.version(intro: intro, recap: recap)
    }

    /// A player resumed at 893 of a title left at 900, now at `position`.
    private func resumed(at position: Double, offline: Bool = false) throws -> PlayerPolishFixture.Fixture {
        let fixture = try PlayerPolishFixture.make(in: self, position: position, offline: offline)
        fixture.model.hasStartedPlayback = true
        fixture.model.resumeStepBack = ResumeStepBack(place: 900, in: version())
        return fixture
    }

    func testAStartIsSevenSecondsEarlyButNeverBackInAnIntro() {
        XCTAssertEqual(ResumeStepBack(place: 900, in: version())?.start, 893)
        XCTAssertEqual(ResumeStepBack(place: 60, in: version())?.start, 53)
        for place in [0, 59.9, .nan, -.infinity] { XCTAssertNil(ResumeStepBack(place: place, in: version())) }
        let intro = version(intro: TimeRange(start: 100, end: 160))
        XCTAssertEqual(ResumeStepBack(place: 164, in: intro)?.start, 160)
        XCTAssertNil(ResumeStepBack(place: 160, in: intro))
        XCTAssertEqual(ResumeStepBack(place: 150, in: intro)?.start, 143, "Left inside it")
        XCTAssertEqual(ResumeStepBack(place: 164, in: version(recap: TimeRange(start: 0, end: 162)))?.start, 162)
    }

    private func resolve(_ change: (inout Bridge.StartRequest) -> Void) async throws -> Bridge.ResolvedStart {
        let detail = try JSONDecoder().decode(WatchDetail.self, from: Data(#"""
        {"contentId":"film","type":"movie","title":"Film",
         "versions":[{"fileId":1,"codecVideo":"hevc","codecAudio":"aac","hdr":false,"container":"mkv","duration":3600}],
         "userData":{"played":false,"positionSeconds":900,"lastFileId":1}}
        """#.utf8))
        var request = Bridge.StartRequest(contentId: "film", startFromBeginning: false)
        change(&request)
        let bridge = Bridge()
        await bridge.startAs(profile: "test-profile")
        return try await bridge.resolveStart(request, prepared: Bridge.PreparedStart(
            request: request,
            stamp: .init(contentId: "film", provider: .silo, profileId: nil, serverAddress: nil, networkGeneration: 0),
            preparedAt: 0, metadata: .silo(detail), negotiated: nil), attempt: UUID())
    }

    private func position(_ start: Bridge.ResolvedStart) throws -> Double? {
        guard case .silo(let plan) = start.route else { throw CancellationError() }
        return plan.startPosition
    }

    func testTheServersPlaceStepsBackOnlyWhenAsked() async throws {
        let asked = try await resolve { $0.stepsBack = true }
        XCTAssertEqual(try position(asked), 893)
        XCTAssertEqual(asked.stepBack, ResumeStepBack(place: 900, in: version()))
        let exact = try await resolve { _ in }
        XCTAssertEqual(try position(exact), 900)
        XCTAssertNil(exact.stepBack)
        let over = try await resolve { $0.stepsBack = true; $0.startFromBeginning = true }
        XCTAssertEqual(try position(over), 0)
        let ending = try await resolve { $0.stepsBack = true; $0.resumePosition = 3_598 }
        XCTAssertEqual(try position(ending), 0, "The last seconds still start again")
        let near = try await resolve { $0.stepsBack = true; $0.resumePosition = 3_590 }
        XCTAssertEqual(try position(near), 3_583)
    }

    /// The load hands the saved place over with the early start.
    func testTheOpenedTitleKnowsItsSavedPlace() async throws {
        for (start, isAnotherCut, isKept) in [(893.0, false, true), (0, false, false), (895, true, false)] {
            let model = try PlayerPolishFixture.make(in: self).model
            var prepared = PreparedPlayback(
                watchDetail: try PlayerPolishFixture.watchDetail(type: "movie"), selectedVersion: version(),
                // Names nothing to open, so the load ends there.
                session: PlaybackSessionResponse(
                    sessionId: "session", userId: nil, profileId: nil, mediaFileId: 42, playMethod: "DirectPlay",
                    position: start, isPaused: false, streamUrl: "", audioTrackIndex: nil, durationSeconds: 3_600,
                    subtitleUrls: nil, playbackInfo: nil))
            if isAnotherCut {
                // The start before this one failed with its own.
                model.resumeStepBack = ResumeStepBack(place: 900, in: version())
                prepared.isAtAnotherCutsPlace = true
            } else {
                prepared.resumeStepBack = ResumeStepBack(place: 900, in: version())
            }
            model.downloadedCopies.rememberVersion = { _, _, _ in }
            model.testRecorder?.prepareFreshPlayback = { [prepared] _ in prepared }
            model.beginFreshLoad(request: try XCTUnwrap(model.lastLoadRequest), progressPosition: nil, stepsBack: true)
            await model.freshLoadTask?.value
            XCTAssertEqual(model.currentTime, start)
            XCTAssertEqual(model.resumeStepBack != nil, isKept, "Silo started somewhere else")
        }
    }

    /// Opening and closing again and again never walks the place back.
    func testTheSavedPlaceIsSavedUntilPlaybackIsBackThere() throws {
        let fixture = try resumed(at: 893)
        let model = fixture.model
        XCTAssertTrue(model.progressIsEligible)
        XCTAssertEqual(model.placeToSave(at: 893), 900)
        XCTAssertEqual(model.placeToSave(at: 885), 900, "The keyframe before it")
        XCTAssertEqual(model.recoveryReportPosition(894), 900)
        XCTAssertEqual(model.placeToSave(at: 600), 600, "Somebody's choice")
        model.handleVividEvent(.init(epoch: fixture.epoch, event: .playerTime(900.5)))
        XCTAssertEqual(model.placeToSave(at: model.currentTime), 900.5)
        // A replacement stream asked for before then opens behind it again.
        XCTAssertEqual(model.placeToSave(at: 898), 900)
    }

    /// Close within the first seconds, with the ten-second report never sent,
    /// on a Silo server of either kind. Then lose the connection instead.
    func testClosingOrLosingTheConnectionEarlyKeepsThePlaceOnSilo() async throws {
        for isV2 in [true, false] {
            for closes in [true, false] {
                var server = FakeSilo(saved: .init(file: 2, position: 900))
                server.isV2 = isV2
                server.start("live", file: 2, at: 893)
                FakeSiloTransport.server = server
                let model = try resumed(at: 896).model
                await model.sessionBridge.playSilo("live", on: try await FakeSiloTransport.api(in: self))
                if closes {
                    model.cleanup()
                    await model.waitForCleanupCompletion()
                } else {
                    model.flushPlaybackProgressNow(reason: "test")
                    await reported()
                }
                FakeSiloTransport.with { $0.expire() }
                let label = "v\(isV2 ? 2 : 1) closes \(closes) \(FakeSiloTransport.server.writes)"
                XCTAssertTrue(FakeSiloTransport.server.writes.contains { $0.hasSuffix("@900") }, "It was told: \(label)")
                XCTAssertEqual(FakeSiloTransport.server.saved, .init(file: 2, position: 900), label)
                XCTAssertFalse(FakeSiloTransport.server.writes.contains("stop@0"), label)
            }
        }
    }

    /// Waits for a report sent from a task of its own.
    private func reported() async {
        for _ in 0..<200 where FakeSiloTransport.server.writes.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    #if os(iOS)
    /// An older server would otherwise save where the session began.
    func testAnOlderSiloServerHearsThePlaceStraightAway() async throws {
        var server = FakeSilo(saved: .init(file: 2, position: 900))
        server.isV2 = false
        server.start("live", file: 2, at: 893)
        FakeSiloTransport.server = server
        let model = try resumed(at: 893).model
        await model.sessionBridge.playSilo("live", on: try await FakeSiloTransport.api(in: self))
        let plan = PlaybackEndFixtures.plan(sessionId: "live", durationSeconds: FakeSilo.duration)
        model.activePreparedProtocolV3 = PreparedPlaybackV3(
            playbackAttemptId: "apple:live", planAttemptId: "apple-plan:live", planAttemptKey: plan.planAttemptKey,
            outputContextId: ApplePlaybackV3Capabilities.snapshot().outputContextId,
            serverFeatures: [PlaybackProtocolV3.planFeature], plan: plan)
        model.startProgressReporting()
        await reported()
        XCTAssertEqual(FakeSiloTransport.server.writes, ["progress@900"])
        FakeSiloTransport.with { $0.expire() }
        XCTAssertEqual(FakeSiloTransport.server.saved, .init(file: 2, position: 900))
    }
    #endif

    func testAPlaceTheViewerChoseIsSaved() throws {
        let model = try resumed(at: 894).model
        model.commitSeek(to: 885, source: "test")
        XCTAssertEqual(model.placeToSave(at: 885), 885)
    }

    /// Skipping the end of an intro by itself isn't the viewer moving.
    func testAnAutomaticSkipKeepsThePlace() throws {
        let model = try resumed(at: 894).model
        model.withoutNotingViewer { model.seekTo(seconds: 897, revealingControls: false) }
        XCTAssertEqual(model.currentTime, 897)
        XCTAssertEqual(model.placeToSave(at: 897), 900)
    }

    func testADownloadKeepsItsPlaceToo() throws {
        let model = try resumed(at: 894, offline: true).model
        let context = try XCTUnwrap(model.offlinePlaybackContext)
        model.recordOfflineProgress(context: context)
        model.currentTime = 901
        model.recordOfflineProgress(context: context)
        XCTAssertEqual(model.testRecorder?.entries, [
            .offlineProgress(position: 900, completed: false), .offlineProgress(position: 901, completed: false),
        ])
    }

    /// Left paused in those seconds with Vivid away, it still isn't saved
    /// again over a place another device has moved on.
    func testAPlaceLeftPausedIsSavedOnce() throws {
        let model = try resumed(at: 896, offline: true).model
        let context = try XCTUnwrap(model.offlinePlaybackContext)
        model.isPlaying = false
        model.leftScreenSinceMoving = true
        model.recordOfflineProgress(context: context)
        model.recordOfflineProgress(context: context)
        XCTAssertEqual(model.testRecorder?.entries, [.offlineProgress(position: 900, completed: false)])
    }

    /// A reload in the first seconds, such as a new quality, isn't a new
    /// start and must not save the early position either.
    func testAReloadKeepsThePlaceAndAsksForItsOwnPosition() throws {
        // Before the first picture too, as when a burned-in subtitle fails.
        for hasStarted in [true, false] {
            let model = try resumed(at: 894).model
            model.hasStartedPlayback = hasStarted
            let request = try XCTUnwrap(model.lastLoadRequest)
            model.beginFreshLoad(request: request.resumingInPlace(), progressPosition: nil,
                                 resumePositionOverride: 894, allowNearEndResume: true)
            XCTAssertEqual(model.placeToSave(at: 894), 900)
            XCTAssertEqual(model.testRecorder?.freshResumePosition, 894)
            XCTAssertEqual(model.lastLoadRequest?.startIntent?.stepsBack, false)
            model.freshLoadTask?.cancel()
        }
    }

    func testAnotherTitleOrStartOverForgetsThePlace() throws {
        for (contentId, fromBeginning) in [("another", false), (PlayerPolishFixture.contentId, true)] {
            let model = try resumed(at: 894).model
            model.beginFreshLoad(request: .init(
                contentId: contentId, preferredFileId: nil, preferredAudioTrackIndex: nil,
                preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil,
                startFromBeginning: fromBeginning
            ), progressPosition: nil)
            XCTAssertNil(model.resumeStepBack)
            model.freshLoadTask?.cancel()
        }
    }

    /// A pick from the queue is a Resume. Next Up, Play Now too, starts the
    /// title where it was left.
    func testOnlyAPickFromTheQueueItselfStepsBack() throws {
        for fromQueue in [true, false] {
            let model = try PlayerPolishFixture.make(in: self).model
            model.hasStartedPlayback = true
            model.playbackQueue = PlaybackQueue { .init(server: "s", profile: "p", account: nil) }
            model.attachPlaybackQueue(to: PlayerPolishFixture.contentId, offline: false)
            let film = PlaybackQueueEntry(contentId: "film", title: "Film")
            model.playbackQueue.add(film, next: false)
            if fromQueue {
                model.playQueuedItem(film)
            } else {
                model.loadNextUpCandidate(for: try XCTUnwrap(model.currentWatchDetail))
                model.playNextEpisodeNow()
            }
            XCTAssertEqual(model.lastLoadRequest?.contentId, "film")
            XCTAssertEqual(model.lastLoadRequest?.startIntent?.stepsBack, fromQueue)
            model.freshLoadTask?.cancel()
        }
    }

    func testTheViewersOwnStartAsksForItAndItsRetryRepeatsIt() async throws {
        struct ServerDown: Error {}
        let model = PlayerViewModel()
        let recorder = PlayerTestRecorder()
        recorder.prepareFreshPlayback = { _ in throw ServerDown() }
        model.testRecorder = recorder
        defer { model.cleanup() }
        model.loadAndPlay(contentId: "film", startFromBeginning: false, resumePositionOverride: 900)
        XCTAssertEqual(model.lastLoadRequest?.startIntent?.stepsBack, true)
        XCTAssertEqual(recorder.freshResumePosition, 900, "The saved place is what's asked for")
        await model.freshLoadTask?.value
        model.retry()
        XCTAssertEqual(model.lastLoadRequest?.startIntent?.stepsBack, true)
        await model.freshLoadTask?.value
    }

    func testATransferFromAnotherDeviceStartsWhereItSays() async throws {
        struct ServerDown: Error {}
        let model = PlayerViewModel()
        let recorder = PlayerTestRecorder()
        recorder.prepareFreshPlayback = { _ in throw ServerDown() }
        model.testRecorder = recorder
        model.acceptHandoff(.init(contentId: "film", fileId: 2, sourceID: nil, position: 900, speed: 1,
                                  audioTrackIndex: nil, subtitleTrackIndex: -1), requestID: UUID())
        model.loadAndPlay(contentId: "film", startFromBeginning: false, resumePositionOverride: 900)
        XCTAssertEqual(model.lastLoadRequest?.startIntent?.stepsBack, false)
        await model.freshLoadTask?.value
        model.cleanup()
        await model.waitForCleanupCompletion()
    }

    func testLateIntroTimesMoveOnToTheEndOfAnIntroAlreadyPassed() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 158).model
        model.hasStartedPlayback = true
        model.settings.autoSkipIntro = false
        model.resumeStepBack = ResumeStepBack(place: 165, in: version())
        model.introRange = TimeRange(start: 100, end: 163)
        model.leaveIntroAlreadyPassed(at: 158)
        XCTAssertEqual(model.currentTime, 163)
        XCTAssertEqual(model.placeToSave(at: 163), 165, "Still short of the saved place")
    }

    /// The first picture can come from just before the place asked for.
    func testAStartAtTheEndOfAnIntroDoesNotShowItsLastSeconds() throws {
        let intro = TimeRange(start: 100, end: 160)
        let model = try PlayerPolishFixture.make(in: self, position: 158).model
        model.hasStartedPlayback = true
        model.settings.autoSkipIntro = false
        model.resumeStepBack = ResumeStepBack(place: 164, in: version(intro: intro))
        XCTAssertEqual(model.resumeStepBack?.start, 160)
        model.introRange = intro
        model.leaveIntroAlreadyPassed(at: 158)
        XCTAssertEqual(model.currentTime, 160)
    }

    /// One the viewer was in the middle of is theirs to skip.
    func testAnIntroLeftPartWayIsNotMovedOnFrom() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 143).model
        model.hasStartedPlayback = true
        model.resumeStepBack = ResumeStepBack(place: 150, in: version())
        model.introRange = TimeRange(start: 100, end: 163)
        model.leaveIntroAlreadyPassed(at: 143)
        XCTAssertEqual(model.currentTime, 143)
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
