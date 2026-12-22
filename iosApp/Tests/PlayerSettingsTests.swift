import XCTest
@testable import Vivid

@MainActor
final class PlayerSettingsTests: XCTestCase {
    func testRemovedScopeCannotImportLegacyAutoplayAgain() throws {
        let name = "player-autoplay-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = PlayerSettings(defaults: defaults)
        defaults.set(false, forKey: "player.autoPlayNextEpisode")
        defaults.set(false, forKey: "player.serverDeviceSettings.removed.autoPlayNext")
        settings.forget(scopeID: "removed")

        // savedBool only consults the legacy key when this scoped value is absent.
        XCTAssertEqual(defaults.object(forKey: "player.serverDeviceSettings.removed.autoPlayNext") as? Bool, true)
        XCTAssertNil(defaults.object(forKey: "player.serverDeviceSettings.other.autoPlayNext"))
        XCTAssertFalse(defaults.bool(forKey: "player.autoPlayNextEpisode"))
    }

    func testRemovalResetsNextUpEvenWhenALegacyValueIsImported() throws {
        let name = "player-removal-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = PlayerSettings(defaults: defaults)
        // Exercise the same legacy fallback as tvOS, even on a signed-out test host.
        let scope = PlayerSettings.currentScopeIdentifier
        defaults.set(scope, forKey: "player.legacyMigrationOwner")
        defaults.set(false, forKey: "player.autoPlayNextEpisode")
        if let scope {
            defaults.removeObject(forKey: "player.serverDeviceSettings.\(scope).autoPlayNext")
        } else {
            // Without a profile the registered bare key shadows the legacy key.
            defaults.set(false, forKey: "autoPlayNext")
        }
        settings.reloadAfterRemoval()
        XCTAssertTrue(settings.autoPlayNextEpisode)
        XCTAssertFalse(defaults.bool(forKey: "player.autoPlayNextEpisode"))
    }

    func testCompletionAtNinetyPercent() {
        for duration in [30.0, 60, 1_800, 7_200] {
            XCTAssertFalse(PlaybackCompletionPolicy.isComplete(position: duration * 0.899, duration: duration))
            XCTAssertTrue(PlaybackCompletionPolicy.isComplete(position: duration * 0.9, duration: duration))
        }
    }

    func testCreditsCanCompleteBeforeNinetyPercent() {
        let credits = TimeRange(start: 80, end: 99)
        XCTAssertFalse(PlaybackCompletionPolicy.isComplete(position: 79.9, duration: 100, credits: credits))
        XCTAssertTrue(PlaybackCompletionPolicy.isComplete(position: 80, duration: 100, credits: credits))
        XCTAssertTrue(PlaybackCompletionPolicy.isComplete(position: 85, duration: 100, credits: credits))
    }

    func testInvalidCreditsCannotCompleteEarly() {
        for credits in [TimeRange(start: 0, end: 99), TimeRange(start: -1, end: 99),
                        TimeRange(start: 80, end: 80), TimeRange(start: 80, end: 101),
                        TimeRange(start: .nan, end: 99), TimeRange(start: 80, end: .infinity)] {
            XCTAssertFalse(PlaybackCompletionPolicy.isComplete(position: 85, duration: 100, credits: credits))
        }
    }

    /// Credits that start in the first half are taken to be wrong, so they
    /// can't mark anything watched early.
    func testEarlyCreditsCannotComplete() {
        XCTAssertFalse(PlaybackCompletionPolicy.isComplete(position: 45, duration: 100, credits: TimeRange(start: 40, end: 99)))
        XCTAssertFalse(PlaybackCompletionPolicy.isComplete(position: 55, duration: 100, credits: TimeRange(start: 49.9, end: 99)))
        XCTAssertTrue(PlaybackCompletionPolicy.isComplete(position: 55, duration: 100, credits: TimeRange(start: 50, end: 99)))
        XCTAssertTrue(PlaybackCompletionPolicy.isComplete(position: 95, duration: 100, credits: TimeRange(start: 10, end: 99)),
                      "90% still completes")
    }

    /// The file's own credits come first, but an unusable one gives way to
    /// the looked-up credits Skip Credits is using.
    func testCompletionUsesTheFirstUsableCredits() {
        let early = TimeRange(start: 20, end: 100), file = TimeRange(start: 88, end: 100), lookedUp = TimeRange(start: 80, end: 100)
        XCTAssertEqual(PlaybackCompletionPolicy.usableCredits([file, lookedUp], duration: 100), file)
        XCTAssertEqual(PlaybackCompletionPolicy.usableCredits([early, lookedUp], duration: 100), lookedUp)
        XCTAssertEqual(PlaybackCompletionPolicy.usableCredits([nil, lookedUp], duration: 100), lookedUp)
        XCTAssertEqual(PlaybackCompletionPolicy.usableCredits([TimeRange(start: 80, end: 101), lookedUp], duration: 100), lookedUp)
        XCTAssertNil(PlaybackCompletionPolicy.usableCredits([early, nil], duration: 100))
        XCTAssertNil(PlaybackCompletionPolicy.usableCredits([file], duration: 0))
    }

    func testCreditsPlausibility() {
        XCTAssertTrue(CreditsPlausibility.isPlausible(TimeRange(start: 50, end: 100), duration: 100))
        XCTAssertFalse(CreditsPlausibility.isPlausible(TimeRange(start: 49, end: 100), duration: 100))
        XCTAssertFalse(CreditsPlausibility.isPlausible(TimeRange(start: 90, end: 100), duration: 0))
        XCTAssertFalse(CreditsPlausibility.isPlausible(TimeRange(start: 90, end: 100), duration: .nan))
        XCTAssertFalse(CreditsPlausibility.isPlausible(TimeRange(start: .nan, end: 100), duration: 100))
    }

    /// Early credits from any source never reach Skip Credits or automatic
    /// skipping, and plausible ones still do.
    func testEarlyCreditsMarkersAreIgnored() {
        let model = PlayerViewModel()
        defer { model.cleanup() }
        model.duration = 100
        model.updateIntroDBSegments(.init(imdb_id: "", season: 1, episode: 1,
            intro: .init(start_ms: 5_000, end_ms: 20_000), outro: .init(start_ms: 30_000, end_ms: 100_000)))
        XCTAssertNil(model.creditsRange)
        XCTAssertEqual(model.introRange, TimeRange(start: 5, end: 20), "Only the credits are dropped")
        model.updateIntroDBSegments(.init(imdb_id: "", season: 1, episode: 1,
            intro: nil, outro: .init(start_ms: 85_000, end_ms: 100_000)))
        XCTAssertEqual(model.creditsRange, TimeRange(start: 85, end: 100))
    }

    /// When a looked-up credits marker is ignored, the selected file's own
    /// credits take over if they're plausible.
    func testIgnoredLookedUpCreditsFallBackToTheFilesOwn() {
        let model = PlayerViewModel()
        defer { model.cleanup() }
        model.currentSelectedVersion = FileVersion(
            fileId: 1, fileName: nil, resolution: nil, codecVideo: nil, codecAudio: nil, hdr: nil, container: nil,
            fileSize: nil, duration: nil, bitrate: nil, videoTracks: nil, audioTracks: nil, subtitleTracks: nil,
            chapters: nil, credits: TimeRange(start: 88, end: 100))
        model.duration = 100
        model.updateIntroDBSegments(.init(imdb_id: "tt1234567", season: 1, episode: 1,
            intro: nil, outro: .init(start_ms: 20_000, end_ms: 100_000)))
        XCTAssertEqual(model.creditsRange, TimeRange(start: 88, end: 100))
        model.updateIntroDBSegments(nil)
        XCTAssertNil(model.creditsRange, "Nothing falls back once the markers are cleared")
    }

    func testNaturalShortEndAndUnresolvedDuration() {
        XCTAssertTrue(PlaybackCompletionPolicy.isComplete(position: 25, duration: 25, endedNaturally: true))
        XCTAssertTrue(PlaybackCompletionPolicy.isComplete(position: 25, duration: 0, endedNaturally: true))
        XCTAssertFalse(PlaybackCompletionPolicy.isComplete(position: 25, duration: 100))
        XCTAssertFalse(PlaybackCompletionPolicy.isComplete(position: 25, duration: 0))
        XCTAssertFalse(PlaybackCompletionPolicy.isComplete(position: 0, duration: 0, endedNaturally: true))
        XCTAssertFalse(PlaybackCompletionPolicy.isComplete(position: .nan, duration: 100, endedNaturally: true))
        XCTAssertFalse(PlaybackCompletionPolicy.isComplete(position: -1, duration: 100, endedNaturally: true))
    }

    func testRecapAndIntroRemainSeparatePrompts() {
        let model = PlayerViewModel()
        defer { model.cleanup() }
        model.duration = 200
        model.updateIntroDBSegments(.init(imdb_id: "tt1234567", season: 1, episode: 1,
            intro: .init(start_ms: 30_000, end_ms: 40_000), outro: nil,
            recap: .init(start_ms: 0, end_ms: 20_000)))
        model.currentTime = 10
        XCTAssertEqual(model.introSkipLabel, "Skip Recap")
        XCTAssertEqual(model.activeIntroSkipRange, TimeRange(start: 0, end: 20))
        model.currentTime = 35
        XCTAssertEqual(model.introSkipLabel, "Skip Intro")
        XCTAssertEqual(model.activeIntroSkipRange, TimeRange(start: 30, end: 40))
        XCTAssertEqual(model.openingSkipRanges.count, 2)
    }

    func testMarkerSkipsPreserveControlVisibilityAndSeekToRangeEnd() {
        for visible in [false, true] {
            for marker in ["intro", "recap", "credits"] {
                let model = PlayerViewModel()
                model.duration = 200
                model.currentTime = 10
                model.showControls = visible
                switch marker {
                case "intro": model.introRange = TimeRange(start: 0, end: 30)
                case "recap": model.recapRange = TimeRange(start: 0, end: 30)
                default: model.creditsRange = TimeRange(start: 0, end: 30)
                }
                if marker == "credits" { model.skipCredits() } else { model.skipIntro() }
                XCTAssertEqual(model.currentTime, 30, marker)
                XCTAssertEqual(model.showControls, visible, marker)
                model.cleanup()
            }
        }
    }

    func testOrdinaryTimestampSeekStillRevealsControls() {
        let model = PlayerViewModel()
        defer { model.cleanup() }
        model.duration = 200
        model.showControls = false
        model.seekTo(seconds: 30)
        XCTAssertEqual(model.currentTime, 30)
        XCTAssertTrue(model.showControls)
    }

    func testSelectedFileMarkersSurviveBeforeDurationAndRejectInvalidRanges() {
        let model = PlayerViewModel()
        defer { model.cleanup() }
        let intro = VividIntroDBClient.Segment(range: TimeRange(start: 454, end: 467))
        let credits = VividIntroDBClient.Segment(range: TimeRange(start: 2194, end: 2434))
        model.updateIntroDBSegments(.init(imdb_id: "", season: 4, episode: 6, intro: intro, outro: credits))
        XCTAssertNil(model.introRange)
        model.duration = 2434
        XCTAssertEqual(model.introRange, TimeRange(start: 454, end: 467))
        XCTAssertEqual(model.creditsRange, TimeRange(start: 2194, end: 2434))
        XCTAssertNil(VividIntroDBClient.Segment(range: TimeRange(start: -1, end: 10)))
        XCTAssertNil(VividIntroDBClient.Segment(range: TimeRange(start: 20, end: 10)))
        XCTAssertNil(VividIntroDBClient.Segment(range: TimeRange(start: 0, end: .infinity)))
    }

    func testFallbackPreservesEachPrimaryMarker() {
        typealias Client = VividIntroDBClient
        let fallback = Client.Segments(imdb_id: "tt1234567", season: 1, episode: 1,
            intro: .init(start_ms: 0, end_ms: 20_000),
            outro: .init(start_ms: 90_000, end_ms: nil))
        let primary = Client.Segments(imdb_id: "tt1234567", season: 1, episode: 1,
            intro: .init(start_ms: 10_000, end_ms: 30_000), outro: nil)
        let combined = primary.fillingMissing(from: fallback)
        XCTAssertEqual(combined.intro?.range(duration: 100), TimeRange(start: 10, end: 30))
        XCTAssertEqual(combined.outro?.range(duration: 100), TimeRange(start: 90, end: 100))
        let creditsOnly = Client.Segments(imdb_id: "tt1234567", season: 1, episode: 1,
            intro: nil, outro: .init(start_ms: 80_000, end_ms: 95_000))
        XCTAssertEqual(creditsOnly.fillingMissing(from: fallback).outro?.range(duration: 100),
                       TimeRange(start: 80, end: 95))
        XCTAssertNil(primary.fillingMissing(from: nil).outro)
        let wrongEpisode = Client.Segments(imdb_id: "tt1234567", season: 1, episode: 2,
            intro: nil, outro: fallback.outro)
        XCTAssertNil(primary.fillingMissing(from: wrongEpisode).outro)
    }

    func testLookedUpMarkersWinOverTheServersAndTheServersFillTheGaps() {
        typealias Client = VividIntroDBClient
        let server = Client.Segments(imdb_id: "", season: 1, episode: 1,
            intro: .init(start_ms: 5_000, end_ms: 25_000),
            outro: .init(start_ms: 80_000, end_ms: 100_000),
            recap: .init(start_ms: 0, end_ms: 4_000))
        let lookedUp = Client.Segments(imdb_id: "tt1234567", season: 1, episode: 1,
            intro: .init(start_ms: 10_000, end_ms: 30_000), outro: nil)
        let combined = PlayerViewModel.preferring(lookedUp, over: server)
        XCTAssertEqual(combined.intro?.range(duration: 100), TimeRange(start: 10, end: 30))
        XCTAssertEqual(combined.outro?.range(duration: 100), TimeRange(start: 80, end: 100))
        XCTAssertEqual(combined.recap?.range(duration: 100), TimeRange(start: 0, end: 4))
        XCTAssertEqual(combined.imdb_id, "tt1234567")
    }

    func testFallbackDecodesNullBoundsAndKeepsSeparateSegments() throws {
        let data = Data(#"{"intro":[{"start_ms":-1,"end_ms":50},{"start_ms":null,"end_ms":20000}],"credits":[{"start_ms":90000,"end_ms":null},{"start_ms":70000,"end_ms":80000}]}"#.utf8)
        let response = try JSONDecoder().decode(VividIntroDBClient.TheIntroDBResponse.self, from: data)
        let markers = response.segments(for: .init(imdbID: "tt1234567", season: 1, episode: 1))
        XCTAssertEqual(markers.intro?.range(duration: 100), TimeRange(start: 0, end: 20))
        XCTAssertEqual(markers.outro?.range(duration: 100), TimeRange(start: 70, end: 80))
        let openCredits = VividIntroDBClient.TheIntroDBResponse.Timestamp(start_ms: 90_000, end_ms: nil)
            .segment(credits: true)
        XCTAssertNil(openCredits?.range(duration: 0))
        XCTAssertEqual(openCredits?.range(duration: 100), TimeRange(start: 90, end: 100))
        XCTAssertNil(VividIntroDBClient.TheIntroDBResponse.Timestamp(start_ms: 1, end_ms: nil).segment(credits: false))
        XCTAssertNil(VividIntroDBClient.TheIntroDBResponse.Timestamp(start_ms: nil, end_ms: 20).segment(credits: true))
        let empty = try JSONDecoder().decode(VividIntroDBClient.TheIntroDBResponse.self, from: Data("{}".utf8))
        XCTAssertNil(empty.segments(for: .init(imdbID: "tt1234567", season: 1, episode: 1)).intro)
    }

    func testIntroMarkersSurviveLookupBeforeDuration() {
        let model = PlayerViewModel()
        defer { model.cleanup() }
        model.updateIntroDBSegments(.init(imdb_id: "tt1234567", season: 1, episode: 1,
            intro: .init(start_ms: 10_000, end_ms: 50_000),
            outro: .init(start_ms: 90_000, end_ms: 100_000)))
        XCTAssertNil(model.introRange)
        model.duration = 100
        XCTAssertEqual(model.introRange, TimeRange(start: 10, end: 50))
        XCTAssertEqual(model.creditsRange, TimeRange(start: 90, end: 100))
        model.updateIntroDBSegments(nil)
        model.duration = 200
        XCTAssertNil(model.introRange)
        XCTAssertNil(model.creditsRange)
    }

    func testIntroMarkersDoNotCrossCleanupOrAcceptInvalidDuration() {
        let model = PlayerViewModel()
        defer { model.cleanup() }
        model.duration = .infinity
        model.updateIntroDBSegments(.init(imdb_id: "tt1234567", season: 1, episode: 1,
            intro: .init(start_ms: 10_000, end_ms: 50_000), outro: nil))
        XCTAssertNil(model.introRange)
        model.cleanup()
        model.duration = 100
        XCTAssertNil(model.introRange)
        XCTAssertNil(VividIntroDBClient.Segment(start_ms: 10_000, end_ms: 150_000).range(duration: 100))
    }

    func testFallbackNeedsEightContinuousSecondsAndRunsOnlyOnce() {
        var gate = PlaybackFallbackGate()
        gate.update(buffering: true, eligible: true, now: 100)
        XCTAssertFalse(gate.consumeIfReady(now: 107.99, eligible: true))
        XCTAssertTrue(gate.consumeIfReady(now: 108, eligible: true))
        gate.update(buffering: true, eligible: true, now: 120)
        XCTAssertFalse(gate.consumeIfReady(now: 140, eligible: true))
    }

    func testFallbackTimerResetsOnPlaybackRecoveryOrIneligibleState() {
        for stillBuffering in [false, true] {
            var gate = PlaybackFallbackGate()
            gate.update(buffering: true, eligible: true, now: 0)
            gate.update(buffering: stillBuffering, eligible: false, now: 7)
            XCTAssertFalse(gate.consumeIfReady(now: 20, eligible: true))
            gate.update(buffering: true, eligible: true, now: 30)
            XCTAssertFalse(gate.consumeIfReady(now: 37, eligible: true))
            XCTAssertTrue(gate.consumeIfReady(now: 38, eligible: true))
        }
    }

    func testFallbackRechecksEligibilityBeforeConsuming() {
        var gate = PlaybackFallbackGate()
        gate.update(buffering: true, eligible: true, now: 0)
        XCTAssertFalse(gate.consumeIfReady(now: 8, eligible: false))
        XCTAssertFalse(gate.consumed)
    }

    func testFallbackCannotActOnARejectedOrUnrelatedQualityChoice() {
        let mode = PlaybackFallbackMode.fullHD
        XCTAssertTrue(mode.isActive(qualityID: mode.rawValue))
        XCTAssertTrue(mode.isActive(qualityID: mode.fallbackID))
        for active in ["auto", "original", "1080p", PlaybackFallbackMode.ultraHD.rawValue] {
            XCTAssertFalse(mode.isActive(qualityID: active))
        }
    }

    func testFallbackModesSendSeparateResolutionAndBitrateCaps() {
        let expected = [(PlaybackFallbackMode.ultraHD, 80_000, 20_000),
                        (.fullHD, 10_000, 4_000), (.hd, 4_000, 1_500)]
        for (mode, maximum, fallback) in expected {
            for (id, cap) in [(mode.rawValue, maximum), (mode.fallbackID, fallback)] {
                let axes = AppleQualityAxes.split(id)
                XCTAssertEqual(axes.resolution, mode.resolution)
                XCTAssertEqual(axes.bitrateKbps, cap)
                let selection = ApplePlaybackQuality.protocolV3Selection(
                    requestedQualityId: id, availableQualities: [])
                XCTAssertEqual(selection.serverPreference, mode.resolution)
                XCTAssertEqual(selection.bandwidthCapKbps, cap)
                XCTAssertFalse(selection.isServerOwned)
                XCTAssertEqual(AppleQualityAxes.resolvedBitrateCap(
                    qualityOverride: id, fallbackBitrateKbps: 200_000), cap)
            }
        }
        XCTAssertNil(PlaybackFallbackMode.matching("auto"))
        XCTAssertNil(PlaybackFallbackMode.matching("original"))
        XCTAssertEqual(VividQualityPresets.selectable.count, 5)
    }

    func testFallbackIsOptInAndSurvivesSettingsReload() async throws {
        let harness = try PlayerSettingsHarness()
        let settings = harness.settings
        settings.setQualityPreset(try XCTUnwrap(VividQualityPresets.preset(id: "1080p-high")))
        XCTAssertNil(settings.fallbackMode)
        for mode in PlaybackFallbackMode.allCases {
            settings.setQualityPreset(mode.preset)
            let restored = PlayerSettings(defaults: harness.defaults)
            XCTAssertEqual(restored.fallbackMode, mode)
            XCTAssertEqual(restored.currentQualityPreset?.id, mode.rawValue)
            XCTAssertEqual(restored.preferredQuality, mode.rawValue)
            XCTAssertEqual(restored.maxBitrateKbps, mode.maximumKbps)
        }
        settings.setPreferredQuality("original")
        XCTAssertNil(PlayerSettings(defaults: harness.defaults).fallbackMode)
        XCTAssertNil(settings.maxBitrateKbps)
        settings.setQualityPreset(PlaybackFallbackMode.ultraHD.preset)
        await settings.resetAllDeviceSettings()
        XCTAssertNil(PlayerSettings(defaults: harness.defaults).fallbackMode)
    }

    func testIntroDBTogglePersistsAndResetRestoresIt() async throws {
        let harness = try PlayerSettingsHarness()
        harness.defaults.set("off", forKey: VividSkipSource.defaultsKey)
        let settings = PlayerSettings(defaults: harness.defaults)
        XCTAssertFalse(settings.introDBEnabled)
        settings.introDBEnabled = true
        XCTAssertTrue(PlayerSettings(defaults: harness.defaults).introDBEnabled)
        settings.introDBEnabled = false
        await settings.resetAllDeviceSettings()
        XCTAssertTrue(PlayerSettings(defaults: harness.defaults).introDBEnabled)
    }

    func testCustomSubtitleAppearanceSurvivesDisablingTheOverride() async throws {
        let harness = try PlayerSettingsHarness()
        var custom = SubtitleAppearance.default
        custom.fontSize = .large
        custom.position = .top
        await harness.settings.setSubtitleAppearance(custom)
        await harness.settings.setSubtitleDeviceOverrideEnabled(false)
        XCTAssertEqual(harness.settings.effectiveSubtitleAppearance, .default)
        XCTAssertEqual(harness.settings.subtitleAppearance, custom)
        let restored = PlayerSettings(defaults: harness.defaults)
        await restored.setSubtitleDeviceOverrideEnabled(true)
        XCTAssertEqual(restored.effectiveSubtitleAppearance, custom)
    }

    func testAudioEnhancementsPersistSnapToOfferedLevelsAndReset() async throws {
        let harness = try PlayerSettingsHarness()
        let settings = harness.settings
        XCTAssertEqual(settings.audioEnhancement, .off)
        XCTAssertEqual(settings.volumeBoostPercent, VividAudioEnhancement.defaultBoostLevel)
        settings.setVolumeBoostPercent(175)
        XCTAssertEqual(settings.audioEnhancement, .off, "A level alone must not boost")
        settings.setVolumeBoostEnabled(true)
        settings.setEnhancedDialogueEnabled(true)
        XCTAssertEqual(PlayerSettings(defaults: harness.defaults).audioEnhancement,
                       VividAudioEnhancement(boostPercent: 175, enhancedDialogue: true))
        settings.setVolumeBoostEnabled(false)
        XCTAssertEqual(settings.audioEnhancement, VividAudioEnhancement(enhancedDialogue: true))
        XCTAssertEqual(PlayerSettings(defaults: harness.defaults).volumeBoostPercent, 175,
                       "Turning the boost off keeps its level")
        settings.setVolumeBoostPercent(310)
        XCTAssertEqual(settings.volumeBoostPercent, 200)
        for (stored, offered) in [(0, 125), (100, 125), (140, 150), (160, 150), (190, 200),
                                  (Int.min, 125), (Int.max, 200)] {
            XCTAssertEqual(VividAudioEnhancement.boostLevel(stored), offered)
        }
        await settings.resetAllDeviceSettings()
        let reset = PlayerSettings(defaults: harness.defaults)
        XCTAssertEqual(reset.audioEnhancement, .off)
        XCTAssertFalse(reset.volumeBoostEnabled)
        XCTAssertFalse(reset.enhancedDialogueEnabled)
        XCTAssertEqual(reset.volumeBoostPercent, VividAudioEnhancement.defaultBoostLevel)
    }

    func testNightModeAndAudioDelayPersistSnapAndReset() async throws {
        let harness = try PlayerSettingsHarness()
        let settings = harness.settings
        XCTAssertFalse(settings.nightModeEnabled)
        XCTAssertEqual(settings.audioDelayMs, 0)

        // Night Mode is saved whatever the engine can do, and applied only
        // by an engine with a compressor.
        settings.audioCapabilities = .none
        settings.setNightModeEnabled(true)
        XCTAssertFalse(settings.nightModeAvailable)
        XCTAssertEqual(settings.audioEnhancement, .off, "Night Mode alone must not end passthrough without a compressor")
        settings.audioCapabilities = .all
        XCTAssertTrue(settings.nightModeAvailable)
        XCTAssertEqual(settings.audioEnhancement, VividAudioEnhancement(nightMode: true))
        XCTAssertTrue(PlayerSettings(defaults: harness.defaults).nightModeEnabled)

        settings.setAudioDelayMs(150)
        XCTAssertEqual(PlayerSettings(defaults: harness.defaults).audioDelayMs, 150)
        for (requested, stored) in [(-2_000, -2_000), (2_000, 2_000), (-2_050, -2_000), (9_999, 2_000),
                                    (74, 50), (76, 100), (-74, -50), (-76, -100), (Int.min, -2_000), (Int.max, 2_000)] {
            settings.setAudioDelayMs(requested)
            XCTAssertEqual(settings.audioDelayMs, stored, "\(requested)")
        }
        // A value another build stored reads back as one of the steps.
        settings.audioDelayMs = 333
        XCTAssertEqual(PlayerSettings(defaults: harness.defaults).audioDelayMs, 350)

        await settings.resetAllDeviceSettings()
        let reset = PlayerSettings(defaults: harness.defaults)
        XCTAssertFalse(reset.nightModeEnabled)
        XCTAssertEqual(reset.audioDelayMs, 0)
    }

    func testPlaybackAndSubtitlePreferencesSurviveLocalReload() async throws {
        let harness = try PlayerSettingsHarness()
        let settings = harness.settings
        XCTAssertFalse(settings.preferLosslessAudio)
        settings.preferLosslessAudio = true
        settings.setBufferAhead(.seconds30)
        settings.setBackgroundPlaybackEnabled(false)
        settings.setAutoPlayNextEpisode(false)
        XCTAssertFalse(settings.hideFutureEpisodeSpoilers)
        settings.hideFutureEpisodeSpoilers = true
        settings.setPlaybackSpeed(1.33)
        settings.preferredSubtitleLanguage = "ja"
        settings.preferredSubtitleMode = "always"
        settings.showForcedSubtitles = false
        XCTAssertTrue(settings.replaySubtitlesOnSkipBack)
        settings.replaySubtitlesOnSkipBack = false
        await settings.reloadForCurrentProfile()
        let restored = PlayerSettings(defaults: harness.defaults)
        XCTAssertTrue(restored.preferLosslessAudio)
        XCTAssertEqual(restored.bufferAhead, .seconds30)
        XCTAssertFalse(restored.backgroundPlaybackEnabled)
        XCTAssertFalse(restored.autoPlayNextEpisode)
        XCTAssertTrue(restored.hideFutureEpisodeSpoilers)
        XCTAssertEqual(restored.playbackSpeed, 1.35, accuracy: 0.001)
        XCTAssertEqual(restored.preferredSubtitleLanguage, "ja")
        XCTAssertEqual(restored.preferredSubtitleMode, "always")
        XCTAssertFalse(restored.showForcedSubtitles)
        XCTAssertFalse(restored.replaySubtitlesOnSkipBack)
    }

    func testResetRestoresLocalPlaybackDefaults() async throws {
        let harness = try PlayerSettingsHarness()
        harness.settings.preferLosslessAudio = true
        harness.settings.setBufferAhead(.seconds30)
        harness.settings.setPlaybackSpeed(2)
        harness.settings.preferredSubtitleLanguage = "ja"
        harness.settings.setSubtitleMatchesSystemAppearance(true)
        harness.settings.hideFutureEpisodeSpoilers = true
        harness.settings.cinemaIntrosEnabled = true
        harness.settings.replaySubtitlesOnSkipBack = false
        await harness.settings.resetAllDeviceSettings()
        let restored = PlayerSettings(defaults: harness.defaults)
        XCTAssertFalse(restored.preferLosslessAudio)
        XCTAssertFalse(restored.hideFutureEpisodeSpoilers)
        XCTAssertFalse(restored.cinemaIntrosEnabled)
        XCTAssertTrue(restored.replaySubtitlesOnSkipBack)
        XCTAssertEqual(restored.bufferAhead, .automatic)
        XCTAssertEqual(restored.playbackSpeed, 1)
        XCTAssertEqual(restored.preferredSubtitleLanguage, PlaybackPrefSentinel.none)
        XCTAssertEqual(restored.preferredSubtitleMode, "auto")
        XCTAssertTrue(restored.showForcedSubtitles)
        XCTAssertFalse(restored.subtitleMatchesSystemAppearance)
    }

    /// The levels suit the screen, so every style carries them, and Reset
    /// Playback Settings puts them back.
    func testSubtitleBrightnessAppliesToEveryStyleAndResets() async throws {
        let harness = try PlayerSettingsHarness()
        let settings = harness.settings
        settings.subtitleSDRBrightness = 80
        settings.subtitleHDRBrightness = 60
        settings.subtitleDolbyVisionBrightness = 40
        func levels(_ settings: PlayerSettings) -> [Int] {
            let appearance = settings.effectiveSubtitleAppearance
            return [appearance.sdrBrightness, appearance.hdrBrightness, appearance.dolbyVisionBrightness]
        }
        XCTAssertEqual(levels(settings), [80, 60, 40], "Default")
        await settings.setSubtitleAppearance(.default)
        XCTAssertEqual(levels(settings), [80, 60, 40], "Custom")
        settings.setSubtitleMatchesSystemAppearance(true)
        XCTAssertEqual(levels(settings), [80, 60, 40], "Device")
        XCTAssertEqual(levels(PlayerSettings(defaults: harness.defaults)), [80, 60, 40], "Reloaded")

        await settings.resetAllDeviceSettings()
        XCTAssertEqual(levels(settings), [100, 100, 100])
        XCTAssertEqual(levels(PlayerSettings(defaults: harness.defaults)), [100, 100, 100])
        XCTAssertEqual([.min, 0, 37, 62, 150].map(SubtitleAppearance.brightnessLevel), [40, 40, 40, 60, 100])
    }

    /// No player view is mounted here, as in Picture in Picture.
    func testSubtitleBrightnessReachesARunningPlayerWithoutItsView() async throws {
        let settings = PlayerSettings.shared
        let saved = settings.subtitleHDRBrightness
        defer { settings.subtitleHDRBrightness = saved }
        let model = PlayerViewModel()
        for level in [saved == 60 ? 70 : 60, 50] {
            XCTAssertNotEqual(model.vividEngine.debugAppliedSettings.appearance?.hdrBrightness, level)
            settings.subtitleHDRBrightness = level
            for _ in 0..<100 where model.vividEngine.debugAppliedSettings.appearance?.hdrBrightness != level {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(model.vividEngine.debugAppliedSettings.appearance?.hdrBrightness, level)
        }
    }

    func testBufferTargetsMatchTheSettingsLabels() {
        XCTAssertNil(BufferAheadMode.automatic.forwardBufferSegments)
        XCTAssertEqual(BufferAheadMode.automatic.label, "Automatic")
        XCTAssertEqual(BufferAheadMode.seconds20.forwardBufferSegments, 15)
        XCTAssertEqual(BufferAheadMode.seconds30.forwardBufferSegments, 20)
        #if os(tvOS)
        XCTAssertEqual(BufferAheadMode.seconds20.label, "1 minute")
        XCTAssertEqual(BufferAheadMode.seconds30.label, "80 seconds")
        XCTAssertEqual(BufferAheadMode.fiveMinutes.forwardBufferSegments, 75)
        XCTAssertEqual(BufferAheadMode.maximum.forwardBufferSegments, 150)
        XCTAssertEqual(BufferAheadMode.unlimited.forwardBufferSegments, Int.max)
        #else
        XCTAssertEqual(BufferAheadMode.seconds20.label, "30 seconds")
        XCTAssertEqual(BufferAheadMode.seconds30.label, "40 seconds")
        XCTAssertEqual(BufferAheadMode.allCases.map(\.label), ["Automatic", "30 seconds", "40 seconds"])
        #endif
        XCTAssertEqual(BufferAheadMode(rawValue: "seconds10") ?? .automatic, .automatic)
        XCTAssertEqual(BufferAheadMode(rawValue: "seconds20"), .seconds20)
        XCTAssertEqual(BufferAheadMode(rawValue: "seconds30"), .seconds30)
    }

    func testPlaybackSpeedRemainsWithinSupportedRange() throws {
        let harness = try PlayerSettingsHarness()
        harness.settings.setPlaybackSpeed(9)
        XCTAssertEqual(harness.settings.playbackSpeed, 3)
        harness.settings.setPlaybackSpeed(0.01)
        XCTAssertEqual(harness.settings.playbackSpeed, 0.25)
    }

    // MARK: - Quality axes

    func testEveryQualityTierRoundTripsThroughTheTwoAxes() throws {
        // Splitting and rejoining must be the identity for every id this
        // client's picker can produce, or a user's tier would silently drift a
        // rung on the first refresh after they set it.
        for option in ApplePlaybackQuality.settingsOptions {
            let axes = AppleQualityAxes.split(option.id)
            XCTAssertEqual(
                AppleQualityAxes.join(resolution: axes.resolution, bitrateKbps: axes.bitrateKbps),
                option.id,
                "\(option.id) did not survive the round trip"
            )
        }
    }

    func testSplitProducesOnlyContractEnumMembers() throws {
        // The whole reason for the split: the server validates this key against
        // its enum, so anything else is a permanent invalid_value.
        for option in ApplePlaybackQuality.settingsOptions {
            let resolution = AppleQualityAxes.split(option.id).resolution
            XCTAssertTrue(
                AppleQualityAxes.resolutionMembers.contains(resolution),
                "\(option.id) split to \(resolution), which the contract's enum does not allow"
            )
        }
    }

    func testTheTightestTierKeepsItsCapRatherThanWidening() throws {
        // 328p predates the contract's ladder and has no member of its own. It
        // maps up to 480p but keeps its 700 kbps cap, because dropping the cap
        // would uncap the connection of the user who asked for the least.
        let axes = AppleQualityAxes.split("328p")
        XCTAssertEqual(axes.resolution, "480p")
        XCTAssertEqual(axes.bitrateKbps, 700)
    }

    /// The stored resolution is what the join answers with, on every client.
    ///
    /// This is the cross-client contract: the V3 start request carries only a
    /// bare resolution, so a join that traded a resolution tier away to stay
    /// under the cap would send `720p` from a pair the web and Android send
    /// `1080p` from. Apple's ladder having no 1080p rung below 8 Mbps is a fact
    /// about its rung table, not about the user's choice.
    func testASharedPresetResolvesToItsOwnResolutionNotALowerOne() throws {
        for (resolution, bitrateKbps) in [("1080p", 10_000), ("1080p", 6_000), ("1080p", 3_000),
                                          ("720p", 4_000), ("720p", 2_000), ("480p", 1_500)] {
            let id = AppleQualityAxes.join(resolution: resolution, bitrateKbps: bitrateKbps)
            XCTAssertEqual(
                AppleQualityAxes.split(id).resolution, resolution,
                "\(resolution) at \(bitrateKbps) kbps joined to \(id), a different resolution"
            )
        }
    }

    /// The specific regression: the two most common shared presets used to
    /// resolve to 720p rungs here while the other clients kept 1080p.
    func testTheWebs1080pPresetsStay1080p() throws {
        XCTAssertEqual(AppleQualityAxes.join(resolution: "1080p", bitrateKbps: 6_000), "1080p-8")
        XCTAssertEqual(AppleQualityAxes.join(resolution: "1080p", bitrateKbps: 3_000), "1080p-8")
    }

    /// The bitrate axis still chooses *which* rung of the stored resolution.
    func testTheCapChoosesTheRungWithinTheStoredResolution() throws {
        XCTAssertEqual(AppleQualityAxes.join(resolution: "1080p", bitrateKbps: 12_000), "1080p-medium")
        XCTAssertEqual(AppleQualityAxes.join(resolution: "1080p", bitrateKbps: 20_000), "1080p-high")
        XCTAssertEqual(AppleQualityAxes.join(resolution: "720p", bitrateKbps: 3_000), "720p-medium")
    }

    func testACapBelowEveryRungKeepsTheResolutionAndTakesTheSmallestRung() throws {
        // The resolution is what the request carries, so it is kept; the cap is
        // enforced at request time instead of by shrinking the picture.
        XCTAssertEqual(AppleQualityAxes.join(resolution: "1080p", bitrateKbps: 300), "1080p-8")
        XCTAssertEqual(AppleQualityAxes.join(resolution: "480p", bitrateKbps: 300), "328p")
    }

    func testInitialOriginalSelectionIgnoresARememberedLowerResolutionSource() throws {
        let sevenTwenty = Self.version(fileId: 1, resolution: "720p", bitrateKbps: 4_000)
        let fourK = Self.version(fileId: 2, resolution: "2160p", bitrateKbps: 30_000)
        let versions = [sevenTwenty, fourK]

        XCTAssertEqual(
            PlaybackSessionBridge.selectVersion(
                from: versions,
                lastFileId: sevenTwenty.fileId,
                preferredQuality: "original"
            ).fileId,
            fourK.fileId
        )
        XCTAssertEqual(
            PlaybackSessionBridge.selectVersion(
                from: versions,
                lastFileId: sevenTwenty.fileId,
                preferredQuality: nil
            ).fileId,
            sevenTwenty.fileId,
            "Auto must retain the remembered-version fallback"
        )
    }

    func testTheHigherBitrateWinsBetweenVersionsOfTheSameResolution() {
        let web = Self.version(fileId: 1, resolution: "2160p", bitrateKbps: 18_000)
        let remux = Self.version(fileId: 2, resolution: "2160p", bitrateKbps: 60_000)
        let fullHD = Self.version(fileId: 3, resolution: "1080p", bitrateKbps: 80_000)
        let versions = [web, remux, fullHD]

        for quality in [nil, "original"] {
            XCTAssertEqual(
                PlaybackSessionBridge.selectVersion(from: versions, lastFileId: nil, preferredQuality: quality).fileId,
                remux.fileId
            )
        }
        XCTAssertEqual(
            DetailVersionSelection.displayVersion(versions: versions, selectedFileId: nil, lastFileId: nil)?.fileId,
            remux.fileId
        )
    }

    func testTheCapped1080pModeKeepsTheDetailPageWithinItsResolution() {
        let fullHD = Self.version(fileId: 1, resolution: "1080p", bitrateKbps: 8_000)
        let fourK = Self.version(fileId: 2, resolution: "2160p", bitrateKbps: 30_000)
        let versions = [fullHD, fourK]
        func shown(_ quality: String) -> Int? {
            DetailVersionSelection.displayVersion(
                versions: versions, selectedFileId: nil, lastFileId: nil, preferredQualityId: quality
            )?.fileId
        }

        XCTAssertEqual(shown(PlaybackFallbackMode.fullHD.rawValue), fullHD.fileId)
        XCTAssertEqual(shown(PlaybackFallbackMode.ultraHD.rawValue), fourK.fileId)
    }

    func testOnlyAPartWatchedTitleKeepsItsLastPlayedFile() throws {
        func userData(_ json: String) throws -> LeafItemUserData {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(LeafItemUserData.self, from: Data(json.utf8))
        }
        let finished = try userData(#"{"played":true,"position_seconds":0,"last_file_id":7}"#)
        let partWatched = try userData(#"{"played":false,"position_seconds":640,"last_file_id":7}"#)

        XCTAssertNil(finished.resumeFileId)
        XCTAssertEqual(partWatched.resumeFileId, 7)
    }

    func testAnUncappedResolutionPicksThatResolutionsBestTier() throws {
        XCTAssertEqual(AppleQualityAxes.join(resolution: "1080p", bitrateKbps: nil), "1080p-high")
        XCTAssertEqual(AppleQualityAxes.join(resolution: "720p", bitrateKbps: nil), "720p-high")
    }

    func testTheContracts4KResolutionRemainsDistinctFromAuto() throws {
        let option = try XCTUnwrap(
            ApplePlaybackQuality.settingsOptions.first(where: { $0.id == "2160p" })
        )
        XCTAssertEqual(option.labelWithBitrate, "4K")
        XCTAssertNil(option.subtitle)
        XCTAssertEqual(ApplePlaybackQuality.normalizeStoredId("2160p"), "2160p")
        XCTAssertEqual(ApplePlaybackQuality.normalizeStoredId("4K"), "2160p")
        XCTAssertEqual(AppleQualityAxes.join(resolution: "2160p", bitrateKbps: nil), "2160p")
        XCTAssertEqual(
            AppleQualityAxes.split("2160p"),
            .init(resolution: "2160p", bitrateKbps: nil)
        )
    }

    func testAnInPlayerQualityChoiceReplacesBothStoredAxes() throws {
        XCTAssertEqual(
            AppleQualityAxes.resolvedBitrateCap(
                qualityOverride: nil,
                fallbackBitrateKbps: 6_000
            ),
            6_000,
            "a foreign stored cap must survive exactly when there is no session override"
        )
        XCTAssertNil(
            AppleQualityAxes.resolvedBitrateCap(
                qualityOverride: "auto",
                fallbackBitrateKbps: 3_000
            ),
            "explicit Auto must clear a persisted cap"
        )
        XCTAssertNil(
            AppleQualityAxes.resolvedBitrateCap(
                qualityOverride: "original",
                fallbackBitrateKbps: 3_000
            ),
            "explicit Original must clear a persisted cap"
        )
        XCTAssertEqual(
            AppleQualityAxes.resolvedBitrateCap(
                qualityOverride: "1080p-high",
                fallbackBitrateKbps: 3_000
            ),
            20_000,
            "a higher in-player rung must replace, not retain, the lower persisted cap"
        )
    }

    func testCarriedQualityRepeatsTheCapPlaybackRanWith() {
        // Up Next and session renewal carry the active quality, which is often
        // a bare resolution. Splitting it again would cap an uncapped 1080p
        // preference at the 1080p tier's 10 Mbps and Auto on a 720p file at
        // 2 Mbps, so the server would transcode files it had sent as-is.
        XCTAssertNil(AppleQualityAxes.resolvedBitrateCap(
            qualityOverride: "1080p", carriedCap: .inEffect(nil), fallbackBitrateKbps: nil))
        XCTAssertNil(AppleQualityAxes.resolvedBitrateCap(
            qualityOverride: "720p", carriedCap: .inEffect(nil), fallbackBitrateKbps: nil))
        XCTAssertNil(AppleQualityAxes.resolvedBitrateCap(
            qualityOverride: "1080p-high", carriedCap: .inEffect(0), fallbackBitrateKbps: 6_000),
            "zero is the uncapped sentinel, never a cap")
        XCTAssertEqual(AppleQualityAxes.resolvedBitrateCap(
            qualityOverride: "1080p-8", carriedCap: .inEffect(6_000), fallbackBitrateKbps: nil), 6_000,
            "a foreign 1080p/6 Mbps cap must not widen to the 8 Mbps rung on renewal")
        XCTAssertEqual(AppleQualityAxes.resolvedBitrateCap(
            qualityOverride: "auto", carriedCap: .inEffect(6_000), fallbackBitrateKbps: 6_000), 6_000,
            "Auto with a stored cap keeps that cap on renewal")
        for mode in PlaybackFallbackMode.allCases {
            for (id, cap) in [(mode.rawValue, mode.maximumKbps), (mode.fallbackID, mode.fallbackKbps)] {
                XCTAssertEqual(AppleQualityAxes.resolvedBitrateCap(
                    qualityOverride: id, carriedCap: .inEffect(cap), fallbackBitrateKbps: nil), cap, id)
            }
        }
        // Not known for the current playback (an offline file): the saved cap.
        XCTAssertEqual(AppleQualityAxes.resolvedBitrateCap(
            qualityOverride: "1080p", carriedCap: .savedSetting, fallbackBitrateKbps: 4_000), 4_000)
        XCTAssertNil(AppleQualityAxes.resolvedBitrateCap(
            qualityOverride: "1080p", carriedCap: .savedSetting, fallbackBitrateKbps: nil))
        // A carried cap never applies without an override: that load is an
        // ordinary start and keeps the saved cap.
        XCTAssertEqual(AppleQualityAxes.resolvedBitrateCap(
            qualityOverride: nil, carriedCap: .inEffect(nil), fallbackBitrateKbps: 6_000), 6_000)
    }

    func testFreshInPlayerChoicesStillDeriveTheirOwnCap() {
        let cases: [(String, Int?)] = [
            ("vivid-2160p", 80_000), ("vivid-2160p-fallback", 20_000),
            ("vivid-1080p", 10_000), ("vivid-1080p-fallback", 4_000),
            ("vivid-720p", 4_000), ("vivid-720p-fallback", 1_500),
            ("original", nil), ("2160p", nil), ("auto", nil), ("1080p-high", 20_000),
        ]
        for (id, cap) in cases {
            let resolved = AppleQualityAxes.resolvedBitrateCap(
                qualityOverride: id, carriedCap: nil, fallbackBitrateKbps: 3_000)
            XCTAssertEqual(resolved, cap, id)
            XCTAssertEqual(resolved, AppleQualityAxes.resolvedBitrateCap(
                qualityOverride: id, fallbackBitrateKbps: 3_000), id)
        }
        XCTAssertEqual(AppleQualityAxes.resolvedBitrateCap(
            qualityOverride: nil, carriedCap: nil, fallbackBitrateKbps: 6_000), 6_000)
    }

    func testNextEpisodeOnAutoResolvesItsOwnBestVersion() {
        // Auto, a Settings tier or the current file's resolution must not pin
        // the next episode: a 4K-only next episode would otherwise be
        // transcoded down to this episode's 1080p.
        for active in ["auto", "", "1080p", "1080p-high", "1080p-8", "720p", "480p", "2160p", "4k"] {
            XCTAssertNil(ApplePlaybackQuality.nextEpisodeQualityOverride(activeQualityId: active), active)
        }
        XCTAssertEqual(ApplePlaybackQuality.nextEpisodeQualityOverride(activeQualityId: "original"), "original")
        for mode in PlaybackFallbackMode.allCases {
            for id in [mode.rawValue, mode.fallbackID] {
                XCTAssertEqual(ApplePlaybackQuality.nextEpisodeQualityOverride(activeQualityId: id), id)
            }
        }
    }

    func testUnknownResolutionsStillResolveToAuto() throws {
        XCTAssertEqual(AppleQualityAxes.join(resolution: nil, bitrateKbps: 4000), "auto")
        // A member added by a newer server that this build has never seen.
        XCTAssertEqual(AppleQualityAxes.join(resolution: "1440p", bitrateKbps: nil), "auto")
    }

    func testOriginalRemainsDistinctFromAuto() throws {
        XCTAssertEqual(ApplePlaybackQuality.normalizeStoredId("original"), "original")
        XCTAssertEqual(AppleQualityAxes.join(resolution: "original", bitrateKbps: nil), "original")
        XCTAssertEqual(AppleQualityAxes.split("original"), .init(resolution: "original", bitrateKbps: nil))
    }

    func testRecoveryLoadRequestsKeepTheSessionQualityOverride() throws {
        let original = PlayerViewModel.LoadRequest(
            contentId: "movie-1",
            preferredFileId: 10,
            preferredAudioTrackIndex: 2,
            preferredSubtitleTrackIndex: 3,
            preferredSidecarSubtitleTrackId: 4,
            startFromBeginning: true,
            offlineDownloadId: "download-1",
            preferredQualityOverride: "720p-high"
        )

        let recovery = original.copyForRecovery(
            preferredFileId: 11,
            preferredAudioTrackIndex: 5,
            preferredSubtitleTrackIndex: 6,
            preferredSidecarSubtitleTrackId: 7,
            offlineDownloadId: nil
        )

        XCTAssertEqual(recovery.contentId, "movie-1")
        XCTAssertEqual(recovery.preferredFileId, 11)
        XCTAssertEqual(recovery.preferredAudioTrackIndex, 5)
        XCTAssertEqual(recovery.preferredSubtitleTrackIndex, 6)
        XCTAssertEqual(recovery.preferredSidecarSubtitleTrackId, 7)
        XCTAssertFalse(recovery.startFromBeginning)
        XCTAssertNil(recovery.offlineDownloadId)
        XCTAssertEqual(recovery.preferredQualityOverride, "720p-high")
        XCTAssertNil(recovery.carriedBandwidthCap)
    }

    func testRecoveryLoadRequestsKeepTheCarriedCap() {
        var original = PlayerViewModel.LoadRequest(
            contentId: "episode-2", preferredFileId: nil, preferredAudioTrackIndex: nil,
            preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil,
            startFromBeginning: false, preferredQualityOverride: "1080p"
        )
        for cap in [CarriedBandwidthCap.inEffect(nil), .inEffect(6_000), .savedSetting] {
            original.carriedBandwidthCap = cap
            let recovery = original.copyForRecovery(
                preferredFileId: 12, preferredAudioTrackIndex: nil,
                preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil,
                offlineDownloadId: nil
            )
            XCTAssertEqual(recovery.preferredQualityOverride, "1080p")
            XCTAssertEqual(recovery.carriedBandwidthCap, cap)
        }
    }

    // MARK: - Helpers

    /// A source file with only the two fields the quality policy reads.
    private static func version(fileId: Int, resolution: String, bitrateKbps: Int) -> FileVersion {
        FileVersion(
            fileId: fileId,
            fileName: nil,
            resolution: resolution,
            codecVideo: "h264",
            codecAudio: "aac",
            hdr: false,
            container: "mp4",
            fileSize: nil,
            duration: nil,
            bitrate: bitrateKbps,
            videoTracks: nil,
            audioTracks: nil,
            subtitleTracks: nil,
            chapters: nil
        )
    }

    func testTimeFormatsHandleDurationsTooLargeForInt() {
        for seconds in [1e30, Double.greatestFiniteMagnitude] {
            XCTAssertFalse(PlayerTimeFormatter.formatHMS(seconds).isEmpty)
            XCTAssertFalse(PlayerTimeFormatter.formatRuntime(seconds).isEmpty)
        }
        XCTAssertEqual(PlayerTimeFormatter.formatHMS(3_661), "1:01:01")
        XCTAssertEqual(PlayerTimeFormatter.formatHMS(61), "1:01")
    }

    func testThemeMusicDefaultsPersistsClampsAndResets() async throws {
        let harness = try PlayerSettingsHarness()
        let settings = harness.settings
        XCTAssertTrue(settings.themeMusicEnabled, "Theme Music is on by default")
        XCTAssertEqual(settings.themeMusicVolumePercent, 30)
        settings.setThemeMusicEnabled(false)
        settings.setThemeMusicVolumePercent(65)
        let restored = PlayerSettings(defaults: harness.defaults)
        XCTAssertFalse(restored.themeMusicEnabled)
        XCTAssertEqual(restored.themeMusicVolumePercent, 65)
        for (requested, kept) in [(0, 5), (4, 5), (5, 5), (100, 100), (500, 100), (Int.min, 5), (Int.max, 100)] {
            settings.setThemeMusicVolumePercent(requested)
            XCTAssertEqual(settings.themeMusicVolumePercent, kept)
        }
        await settings.resetAllDeviceSettings()
        let reset = PlayerSettings(defaults: harness.defaults)
        XCTAssertTrue(reset.themeMusicEnabled)
        XCTAssertEqual(reset.themeMusicVolumePercent, 30)
    }
}

@MainActor
final class PlayerSettingsHarness {
    let settings: PlayerSettings
    // Unsafe only so the nonisolated deinit can clear the suite; UserDefaults
    // is thread-safe, and the reference itself never changes.
    nonisolated(unsafe) let defaults: UserDefaults
    private let suiteName: String
    init() throws {
        suiteName = "vivid-local-settings-tests-" + UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        settings = PlayerSettings(defaults: defaults)
    }
    deinit { defaults.removePersistentDomain(forName: suiteName) }
}

extension PlayerSettingsTests {
    func testRemovalScopeMatchesCurrentScopeIdentifier() {
        let scope = PlayerSettings.scopeIdentifier(
            serverURL: ServerRegistry.activeServerURLSnapshot,
            profileID: AuthService.shared.profileId ?? "",
            deviceID: AppleDeviceIdentity.current.id
        )
        // Keep the test host's identity out of failure messages.
        XCTAssertTrue(scope == PlayerSettings.currentScopeIdentifier)

        // Check the stored format even when the host is signed out.
        let server = " https://a.example.invalid\n"
        let profile = "\tviewer "
        let device = " device\n"
        XCTAssertEqual(
            PlayerSettings.scopeIdentifier(serverURL: server, profileID: profile, deviceID: device),
            Data("https://a.example.invalid|viewer|device".utf8).base64EncodedString()
        )
        XCTAssertNil(PlayerSettings.scopeIdentifier(serverURL: " ", profileID: profile, deviceID: device))
        XCTAssertNil(PlayerSettings.scopeIdentifier(serverURL: server, profileID: "\n", deviceID: device))
        XCTAssertNil(PlayerSettings.scopeIdentifier(serverURL: server, profileID: profile, deviceID: "\t"))
    }

    /// Removing a saved profile removes the player settings kept for its
    /// server address, profile and device, with iPhone and iPad's
    /// skip-marker switch. Another profile's settings, the plain keys and
    /// Apple TV's shared skip-marker switch stay.
    func testRemovingAProfileForgetsItsPlayerSettings() throws {
        let name = "player-settings-forget-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let a = try XCTUnwrap(PlayerSettings.scopeIdentifier(serverURL: " https://a.example.invalid ", profileID: "a", deviceID: "device"))
        let b = try XCTUnwrap(PlayerSettings.scopeIdentifier(serverURL: "https://a.example.invalid", profileID: "b", deviceID: "device"))
        // The partition is the one installed apps already use.
        XCTAssertEqual(a, Data("https://a.example.invalid|a|device".utf8).base64EncodedString())
        XCTAssertNil(PlayerSettings.scopeIdentifier(serverURL: "https://a.example.invalid", profileID: " ", deviceID: "device"))
        let bare = ["player.cinemaIntrosEnabled", "player.hideFutureEpisodeSpoilers", "player.nextUpPromptSeconds"]
        func keys(_ scope: String) -> [String] {
            bare.map { "player.serverDeviceSettings.\(scope).\($0)" } + ["vivid.playback.skipSource.\(scope)"]
        }
        let kept = keys(b) + bare + ["vivid.playback.skipSource", "vivid.siloDirect.enabled"]
        // Made first: loading writes the settings of whichever profile the
        // test host has active, which is neither of these.
        let settings = PlayerSettings(defaults: defaults)
        for key in keys(a) + kept { defaults.set("stored", forKey: key) }

        settings.forget(scopeID: a)

        for key in keys(a) { XCTAssertNil(defaults.object(forKey: key), key) }
        for key in kept { XCTAssertNotNil(defaults.object(forKey: key), key) }
    }
}
