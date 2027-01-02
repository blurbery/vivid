import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The frozen contract for Vivid's Settings screens.
///
/// The Settings screens are being redesigned, and the redesign is
/// presentation only: every setting has to keep its storage key, scope,
/// default and value, and stay reachable from a Settings screen on the
/// platforms that have it today. This suite is the lock. `FrozenSettings.all`
/// lists the 129 behaviours of the Settings inventory taken at `ab82921ee`
/// and those added since, such as SDR, HDR and Dolby Vision Brightness
/// (S16 to S18), Auto-Skip Recaps (P24), Still Watching (P25) and Prefer
/// SDH (S19),
/// and the tests below fail when a redesign change breaks one of them:
///
/// 1. A storage key is no longer declared in the file that owns it.
/// 2. A setting is no longer on a Settings screen on iPhone and iPad, or on
///    Apple TV. Each row names the binding, call or label its control uses,
///    and the test looks for it in the Settings screen sources as each
///    platform compiles them.
/// 3. A default changes, or a value stops being written under its key or
///    read back from it. This runs against the real stores wherever a store
///    takes its own `UserDefaults`, so nothing here touches saved data.
/// 4. A saved enum value is respelt.
/// 5. The retired Theme choice is read again, or its saved value is removed.
///
/// A row that moves to another page needs no change here. A row whose
/// control is rebuilt needs its `touch` or `appleTV` text updated, in the
/// same change and for a reason. Its key, scope and default never change.
///
/// This is separate from `SettingsConformanceTests`, which checks the server
/// contract's resolved values and knows nothing about local keys or screens.
@MainActor
final class SettingsContractManifestTests: XCTestCase {

    #if os(iOS)
    func testPlaybackSearchAliasesOpenTheMatchingSettings() {
        let play = String(localized: "Auto-Play Next Episode")
        let skip = [String(localized: "Auto-Skip Intros"), String(localized: "Auto-Skip Recaps"), String(localized: "Auto-Skip Credits")]
        let quality = String(localized: "Quality")
        for (query, expected) in [
            ("autoplay", [play]), ("auto play", [play]), ("autoskip", skip),
            ("auto skip", skip), ("buffering", [quality]), ("buffer ahead", [quality])
        ] {
            let hits = SettingsSearchIndex.matches(query)
            for title in expected {
                XCTAssertTrue(hits.contains { $0.page == .playback && !$0.isPage && $0.title == title }, query)
            }
        }
    }
    #endif

    // MARK: - The manifest

    func testTheManifestListsEveryInventoryBehaviourOnce() {
        let ids = FrozenSettings.all.map(\.id)
        XCTAssertEqual(ids.count, 144)
        XCTAssertEqual(Set(ids).count, ids.count, "An inventory ID is listed twice")
        let groups = Dictionary(grouping: ids) { String($0.prefix { $0.isLetter }) }.mapValues(\.count)
        XCTAssertEqual(groups, ["O": 2, "A": 14, "R": 9, "G": 11, "H": 10, "N": 6, "D": 7, "P": 25,
                                "S": 19, "V": 17, "I": 11, "M": 1, "X": 6, "B": 6])
        for setting in FrozenSettings.all where setting.home != .retired {
            XCTAssertEqual(setting.touch.isEmpty, setting.platforms == .appleTV, "\(setting.id): touch homes don't match its platforms")
            XCTAssertEqual(setting.appleTV.isEmpty, setting.platforms == .touch, "\(setting.id): Apple TV homes don't match its platforms")
        }
    }

    // MARK: - Keys

    func testEveryStoredKeyIsStillDeclaredByItsOwner() throws {
        let sources = try SettingsSources()
        for setting in FrozenSettings.all {
            for (fragment, owner) in setting.keys {
                XCTAssertTrue(try sources.text(owner).contains(fragment),
                              "\(setting.id) \(setting.label): \(fragment) is no longer in \(owner)")
            }
        }
    }

    // MARK: - Reachability

    func testEverySettingIsStillOnAScreenOnIPhoneAndIPad() throws {
        try assertEverySettingHasAHome(on: .iOS)
    }

    func testEverySettingIsStillOnAScreenOnAppleTV() throws {
        try assertEverySettingHasAHome(on: .tvOS)
    }

    private func assertEverySettingHasAHome(on platform: SettingsSources.Platform) throws {
        let sources = try SettingsSources()
        let settingsScreens = try sources.screens(SettingsSources.settingsScreens, platform)
        let otherScreens = try sources.screens(SettingsSources.screensElsewhere, platform)
        XCTAssertGreaterThan(settingsScreens.count, 20, "The Settings screen sources weren't found")
        for setting in FrozenSettings.all where setting.home != .retired {
            let homes = platform == .iOS ? setting.touch : setting.appleTV
            let screens = setting.home == .settings ? settingsScreens : otherScreens
            for home in homes {
                let parts = home.components(separatedBy: "::")
                let file = parts.count == 2 ? parts[0] : nil
                let text = parts[parts.count - 1]
                let found = screens.contains { (file == nil || $0.name == file) && $0.text.contains(text) }
                XCTAssertTrue(found, "\(setting.id) \(setting.label) is no longer on a screen on \(platform.rawValue): nothing uses \(home)")
            }
        }
    }

    func testTheSourceReaderFollowsPlatformBlocks() {
        let source = """
        shared
        #if os(tvOS)
        television
        #else
        // a comment
        touch
        #if !os(iOS) || DEBUG
        nested
        #endif
        #endif
        #if os(iOS) && !targetEnvironment(macCatalyst)
        phone
        #elseif os(tvOS)
        tv
        #endif
        """
        XCTAssertEqual(SettingsSources.visible(source, on: .iOS), "shared\ntouch\nnested\nphone")
        XCTAssertEqual(SettingsSources.visible(source, on: .tvOS), "shared\ntelevision\ntv")
    }

    // MARK: - Defaults and values: playback, subtitles and the player

    func testPlaybackAndSubtitleSettingsKeepTheirKeysDefaultsAndValues() throws {
        let store = try ThrowawayDefaults()
        let settings = PlayerSettings(defaults: store.defaults)
        for probe in Self.playerProbes {
            XCTAssertTrue(probe.holdsDefault(settings), "\(probe.id): the default of \(probe.key) changed")
        }
        for probe in Self.playerProbes {
            probe.change(settings)
            XCTAssertEqual(store.playerValue(probe.key) as? NSObject, probe.stored,
                           "\(probe.id): the new value isn't saved under \(probe.key)")
        }
        let restored = PlayerSettings(defaults: store.defaults)
        for probe in Self.playerProbes {
            XCTAssertTrue(probe.holdsChange(restored), "\(probe.id): the saved value of \(probe.key) isn't read back")
        }

        // Nothing is written under a key the manifest doesn't know, and the
        // per-profile partition keeps its format.
        let written = store.writtenKeys()
        XCTAssertFalse(written.isEmpty)
        for key in written {
            let bare = Self.playerKeys.first { key == $0 || (key.hasPrefix("player.serverDeviceSettings.") && key.hasSuffix("." + $0)) }
                ?? Self.playerKeys.first { $0 == "vivid.playback.skipSource" && key.hasPrefix($0 + ".") }
            XCTAssertNotNil(bare, "PlayerSettings wrote an unknown key: \(key)")
        }
    }

    /// Apple TV keeps Intro & Credit Skipper for the whole device; iPhone and
    /// iPad keep it for the profile.
    func testIntroAndCreditSkipperKeepsItsScope() throws {
        let store = try ThrowawayDefaults()
        let settings = PlayerSettings(defaults: store.defaults)
        XCTAssertTrue(settings.introDBEnabled)
        settings.introDBEnabled = false
        #if os(tvOS)
        XCTAssertEqual(VividSkipSource.defaultsKey, "vivid.playback.skipSource")
        #else
        let scope = PlayerSettings.currentScopeIdentifier
        XCTAssertEqual(VividSkipSource.defaultsKey, scope.map { "vivid.playback.skipSource.\($0)" } ?? "vivid.playback.skipSource")
        #endif
        XCTAssertEqual(store.defaults.string(forKey: VividSkipSource.defaultsKey), "off")
    }

    func testSubtitleAppearanceKeepsItsSavedShape() throws {
        // What an existing install holds under `player.subtitleAppearance`.
        let saved = ##"{"fontSize":"xlarge","fontColor":"#facc15","backgroundColor":"#374151","backgroundStyle":"shadow","backgroundOpacity":40,"textOutline":true,"textOutlineColor":"#ffffff","position":"lower-third"}"##
        let appearance = SubtitleAppearance.decode(from: saved)
        XCTAssertEqual(appearance.fontSize, .xlarge)
        XCTAssertEqual(appearance.fontColor, "#facc15")
        XCTAssertEqual(appearance.backgroundColor, "#374151")
        XCTAssertEqual(appearance.backgroundStyle, .shadow)
        XCTAssertEqual(appearance.backgroundOpacity, 40)
        XCTAssertTrue(appearance.textOutline)
        XCTAssertEqual(appearance.textOutlineColor, "#ffffff")
        XCTAssertEqual(appearance.position, .lowerThird)

        let fresh = SubtitleAppearance.default
        XCTAssertEqual(fresh.fontSize, .large)
        XCTAssertEqual(fresh.fontColor, "#ffffff")
        XCTAssertEqual(fresh.backgroundColor, "#000000")
        XCTAssertEqual(fresh.backgroundStyle, .box)
        XCTAssertEqual(fresh.backgroundOpacity, 75)
        XCTAssertFalse(fresh.textOutline)
        XCTAssertEqual(fresh.textOutlineColor, "#000000")
        XCTAssertEqual(fresh.position, .bottom)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(fresh.jsonString.utf8)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["fontSize", "fontFamily", "fontColor", "backgroundColor", "backgroundStyle",
                                        "backgroundOpacity", "textOutline", "textOutlineColor", "position"])
    }

    // MARK: - Defaults and values: the other stores that take their own defaults

    func testSearchAllProfilesKeepsItsKeyAndDefault() throws {
        let store = try ThrowawayDefaults()
        XCTAssertEqual(OtherProfileSearchSettings.storageKey, "vivid.search.otherProfiles.v1")
        let settings = OtherProfileSearchSettings(defaults: store.defaults)
        XCTAssertTrue(settings.isEnabled)
        settings.isEnabled = false
        XCTAssertEqual(store.defaults.object(forKey: "vivid.search.otherProfiles.v1") as? Bool, false)
        XCTAssertFalse(OtherProfileSearchSettings(defaults: store.defaults).isEnabled)
    }

    func testDirectConnectionsKeepsItsKeyAndDefault() throws {
        let store = try ThrowawayDefaults()
        let live = SiloDirectFeature.defaults
        SiloDirectFeature.defaults = store.defaults
        defer { SiloDirectFeature.defaults = live }
        XCTAssertEqual(SiloDirectFeature.defaultsKey, "player.siloDirectConnectionsEnabled")
        XCTAssertTrue(SiloDirectFeature.isEnabled)
        // Written to the store directly: `setEnabled` also stops the live
        // connection, which a test on a signed-in simulator must not do.
        store.defaults.set(false, forKey: "player.siloDirectConnectionsEnabled")
        XCTAssertFalse(SiloDirectFeature.isEnabled)
    }

    #if os(iOS)
    func testDownloadSettingsKeepTheirKeysDefaultsAndValues() throws {
        let store = try ThrowawayDefaults()
        let settings = DownloadSettings(defaults: store.defaults)
        XCTAssertTrue(settings.wifiOnlyTransfers)
        XCTAssertFalse(settings.monitoringDeletesWatchedByDefault)
        XCTAssertEqual(settings.monitoringLimitGBByDefault, 0)
        XCTAssertEqual(settings.monitoringKeepUnwatchedByDefault, 3)
        XCTAssertEqual(settings.listOrder, .biggestFirst)
        XCTAssertFalse(settings.keepsWatchedDownloads)

        func change() {
            settings.wifiOnlyTransfers = false
            settings.monitoringDeletesWatchedByDefault = true
            settings.monitoringLimitGBByDefault = 25
            settings.monitoringKeepUnwatchedByDefault = 5
            settings.listOrder = .byName
            settings.keepsWatchedDownloads = true
        }
        func assertSaved(prefix: String, _ message: String) {
            XCTAssertEqual(store.defaults.object(forKey: prefix + "downloads.wifiOnly") as? Bool, false, message)
            XCTAssertEqual(store.defaults.object(forKey: prefix + "downloads.defaultDeleteWatched") as? Bool, true, message)
            XCTAssertEqual(store.defaults.object(forKey: prefix + "downloads.defaultMaxStorageGB") as? Int, 25, message)
            XCTAssertEqual(store.defaults.object(forKey: prefix + "downloads.defaultKeepUnwatched") as? Int, 5, message)
            XCTAssertEqual(store.defaults.string(forKey: prefix + "downloads.sortOption"), "alphabetical", message)
            XCTAssertEqual(store.defaults.object(forKey: prefix + "downloads.keepWatchedDownloads") as? Bool, true, message)
        }
        change()
        assertSaved(prefix: "", "before a profile is loaded")

        // A profile's values sit under its own partition and start at the defaults.
        settings.load(scope: "contract")
        XCTAssertTrue(settings.wifiOnlyTransfers)
        XCTAssertEqual(settings.monitoringKeepUnwatchedByDefault, 3)
        change()
        assertSaved(prefix: "downloads.profile.contract.", "for a profile")

        let restored = DownloadSettings(defaults: store.defaults)
        restored.load(scope: "contract")
        XCTAssertFalse(restored.wifiOnlyTransfers)
        XCTAssertEqual(restored.listOrder, .byName)
    }

    func testShowLibraryInSearchKeepsItsKeyAndDefault() throws {
        let store = try ThrowawayDefaults()
        XCTAssertEqual(LibrarySpotlightPreferences.storageKey, "vivid.spotlight.library.v1")
        XCTAssertTrue(LibrarySpotlightPreferences(defaults: store.defaults).isEnabled)
        store.defaults.set(false, forKey: "vivid.spotlight.library.v1")
        XCTAssertFalse(LibrarySpotlightPreferences(defaults: store.defaults).isEnabled)
    }
    #endif

    #if os(tvOS)
    func testThemeModeKeepsItsKeyAndValues() {
        XCTAssertEqual(TVThemeMode.storageKey, "vivid.tv.themeMode")
        XCTAssertEqual(TVThemeMode.allCases.map(\.rawValue), ["off", "spotlightOnly", "adaptive"])
    }

    /// G3's default: Spotlight Only, or Off when the old switch was turned off.
    func testThemeModeKeepsItsDefault() throws {
        let store = try ThrowawayDefaults()
        XCTAssertEqual(TVThemeMode.defaultValue(in: store.defaults), .spotlightOnly)
        store.defaults.set(true, forKey: "vivid.tv.spotlightGradient")
        XCTAssertEqual(TVThemeMode.defaultValue(in: store.defaults), .spotlightOnly)
        store.defaults.set(false, forKey: "vivid.tv.spotlightGradient")
        XCTAssertEqual(TVThemeMode.defaultValue(in: store.defaults), .off)
    }

    func testSpotlightLayoutKeepsItsKeyValuesAndDefault() {
        XCTAssertEqual(TVSpotlightStyle.storageKey, "vivid.tv.spotlightStyle")
        XCTAssertEqual(TVSpotlightStyle.allCases.map(\.rawValue), ["centreStage", "original"])
        XCTAssertEqual(TVSpotlightStyle.defaultValue, .original)
    }

    func testDetailPagesKeepsItsKeyValuesAndDefault() {
        XCTAssertEqual(TVDetailPageStyle.storageKey, "vivid.tv.detailPageStyle")
        XCTAssertEqual(TVDetailPageStyle.allCases.map(\.rawValue), ["centreStage", "original"])
        XCTAssertEqual(TVDetailPageStyle.defaultValue, .centreStage)
    }
    #endif

    func testEpisodesAndExtrasKeepsItsKeyValuesAndDefault() {
        XCTAssertEqual(TVDetailExtrasStyle.storageKey, "vivid.tv.detailExtrasStyle")
        XCTAssertEqual(TVDetailExtrasStyle.allCases.map(\.rawValue), ["shelves", "list"])
        XCTAssertEqual(TVDetailExtrasStyle.defaultValue, .shelves)
    }

    // MARK: - Saved enum values

    func testSavedChoicesKeepTheirSpelling() {
        XCTAssertEqual(CardCaptionStyle.allCases.map(\.rawValue), ["title_metadata", "title", "artwork"])
        XCTAssertEqual(SubtitleFontSizePreset.allCases.map(\.rawValue), ["small", "medium", "large", "xlarge", "xxlarge"])
        XCTAssertEqual(SubtitleBackgroundStylePreset.allCases.map(\.rawValue), ["box", "shadow", "outline", "none"])
        XCTAssertEqual(SubtitlePositionPreset.allCases.map(\.rawValue), ["bottom", "lower-third", "top"])
        XCTAssertEqual(VideoGravity.fit.rawValue, "fit")
        XCTAssertEqual(VideoGravity.fill.rawValue, "fill")
        XCTAssertEqual(VideoGravity.stretch.rawValue, "stretch")
        XCTAssertEqual(PlayerOrientationMode.landscapeLocked.rawValue, "landscapeLocked")
        XCTAssertEqual(PlayerOrientationMode.rotateFreely.rawValue, "rotateFreely")
        XCTAssertEqual(BufferAheadMode.automatic.rawValue, "automatic")
        XCTAssertEqual(PlaybackPrefSentinel.none, "__none__")
        XCTAssertEqual(VividAudioEnhancement.boostLevels, [125, 150, 175, 200])
        XCTAssertEqual(PlayerSettings.themeMusicVolumeRange, 5...100)
        XCTAssertEqual(HomeSectionPreferences.maximumVisibleRows, 12)
        #if os(iOS)
        XCTAssertEqual(DownloadListOrder.allCases.map(\.rawValue), ["largestFirst", "recentlyAdded", "alphabetical"])
        #endif
    }

    // MARK: - The retired Theme choice

    /// Vivid has one canvas, black. Builds before the Settings redesign
    /// saved Graphite, Black or Native under `vivid.appearance.theme.v1`.
    /// The key stays where it is, unread, so nobody's saved data is touched.
    func testTheRetiredThemeChoiceIsIgnoredAndItsSavedValueIsLeftAlone() throws {
        let sources = try SettingsSources()
        let users = try sources.appFilesUsing("vivid.appearance.theme.v1")
        XCTAssertEqual(users, [], "The retired theme key is read, written or removed again")
        let canvas = try sources.code("Theme/VividAppTheme.swift")
        XCTAssertTrue(canvas.contains("Color.black"), "The app canvas is no longer plain black")
        XCTAssertFalse(canvas.contains("AppStorage") || canvas.contains("UserDefaults"), "The app canvas reads a saved value again")
    }
}

// MARK: - Player probes

private struct PlayerProbe {
    let id: String
    let key: String
    let stored: NSObject
    let holdsDefault: (PlayerSettings) -> Bool
    let change: (PlayerSettings) -> Void
    let holdsChange: (PlayerSettings) -> Bool

    init<Value: Equatable>(_ id: String, _ key: String, _ path: ReferenceWritableKeyPath<PlayerSettings, Value>,
                           default defaultValue: Value, change changed: Value, stored: NSObject) {
        self.id = id
        self.key = key
        self.stored = stored
        holdsDefault = { $0[keyPath: path] == defaultValue }
        change = { $0[keyPath: path] = changed }
        holdsChange = { $0[keyPath: path] == changed }
    }
}

private extension SettingsContractManifestTests {
    /// Every value `PlayerSettings` keeps, by inventory ID, with the bare
    /// key it is saved under, its default, and a second value to save.
    static var playerProbes: [PlayerProbe] {
        var appearance = SubtitleAppearance.default
        appearance.fontSize = .xxlarge
        appearance.position = .top
        return [
            PlayerProbe("P1", "preferredQuality", \.preferredQualityResolution, default: "auto", change: "1080p", stored: "1080p" as NSString),
            PlayerProbe("P1", "playback.maxBitrateKbps", \.maxBitrateKbps, default: nil, change: 10_000, stored: 10_000 as NSNumber),
            PlayerProbe("P2", "player.bufferAhead", \.bufferAhead, default: .automatic, change: .seconds30, stored: "seconds30" as NSString),
            PlayerProbe("P3", "player.backgroundPlaybackEnabled", \.backgroundPlaybackEnabled, default: true, change: false, stored: false as NSNumber),
            PlayerProbe("P5", "player.cinemaIntrosEnabled", \.cinemaIntrosEnabled, default: false, change: true, stored: true as NSNumber),
            PlayerProbe("P6", "preferredAudioLanguage", \.audioLanguage, default: "", change: "fr", stored: "fr" as NSString),
            PlayerProbe("P7", "player.volumeBoostEnabled", \.volumeBoostEnabled, default: false, change: true, stored: true as NSNumber),
            PlayerProbe("P8", "player.volumeBoostPercent", \.volumeBoostPercent, default: 150, change: 200, stored: 200 as NSNumber),
            PlayerProbe("P9", "player.enhancedDialogueEnabled", \.enhancedDialogueEnabled, default: false, change: true, stored: true as NSNumber),
            PlayerProbe("P10", "player.nightModeEnabled", \.nightModeEnabled, default: false, change: true, stored: true as NSNumber),
            PlayerProbe("P11", "player.themeMusicEnabled", \.themeMusicEnabled, default: true, change: false, stored: false as NSNumber),
            PlayerProbe("P12", "player.themeMusicVolumePercent", \.themeMusicVolumePercent, default: 30, change: 45, stored: 45 as NSNumber),
            PlayerProbe("P13", "autoPlayNext", \.autoPlayNextEpisode, default: true, change: false, stored: false as NSNumber),
            PlayerProbe("P14", "player.nextUpPromptSeconds", \.nextUpPromptSeconds, default: 30, change: 60, stored: 60 as NSNumber),
            PlayerProbe("P15", "vivid.playback.skipSource", \.introDBEnabled, default: true, change: false, stored: "off" as NSString),
            PlayerProbe("P16", "skipIntros", \.autoSkipIntro, default: false, change: true, stored: true as NSNumber),
            PlayerProbe("P17", "skipCredits", \.autoSkipCredits, default: false, change: true, stored: true as NSNumber),
            PlayerProbe("P24", "skipRecaps", \.autoSkipRecap, default: false, change: true, stored: true as NSNumber),
            PlayerProbe("P25", "player.stillWatchingEpisodes", \.stillWatchingEpisodes, default: 0, change: 5, stored: 5 as NSNumber),
            PlayerProbe("P18", "player.hideFutureEpisodeSpoilers", \.hideFutureEpisodeSpoilers, default: false, change: true, stored: true as NSNumber),
            PlayerProbe("P20", "player.hideFutureEpisodeTitles", \.hideFutureEpisodeTitles, default: false, change: true, stored: true as NSNumber),
            PlayerProbe("P18", "player.hideAllUnwatchedEpisodes", \.hideAllUnwatchedEpisodes, default: false, change: true, stored: true as NSNumber),
            PlayerProbe("P22", "player.episodeSpoilerContent", \.episodeSpoilerContent, default: .imagesAndDescriptions, change: .descriptions, stored: "descriptions" as NSString),
            PlayerProbe("P23", "player.hideEpisodeSpoilersOnHome", \.hideEpisodeSpoilersOnHome, default: false, change: true, stored: true as NSNumber),
            PlayerProbe("P21", "player.mobileDataQuality", \.mobileDataQualityID, default: nil, change: "vivid-720p", stored: "vivid-720p" as NSString),
            PlayerProbe("S1", "vivid.subtitle.language", \.preferredSubtitleLanguage, default: "__none__", change: "en", stored: "en" as NSString),
            PlayerProbe("S2", "vivid.subtitle.backupLanguage", \.preferredSubtitleBackupLanguage, default: "__none__", change: "fr", stored: "fr" as NSString),
            PlayerProbe("S3", "vivid.subtitle.mode", \.preferredSubtitleMode, default: "auto", change: "always", stored: "always" as NSString),
            PlayerProbe("S4", "vivid.subtitle.forced", \.showForcedSubtitles, default: true, change: false, stored: false as NSNumber),
            PlayerProbe("S19", "vivid.subtitle.preferSDH", \.preferSDHSubtitles, default: false, change: true, stored: true as NSNumber),
            PlayerProbe("S5", "player.replaySubtitlesOnSkipBack", \.replaySubtitlesOnSkipBack, default: true, change: false, stored: false as NSNumber),
            PlayerProbe("S6", "player.subtitleMatchesSystemAppearance", \.subtitleMatchesSystemAppearance, default: false, change: true, stored: true as NSNumber),
            PlayerProbe("S7", "player.subtitleUsesDeviceAppearanceOverride", \.subtitleUsesDeviceAppearanceOverride, default: false, change: true, stored: true as NSNumber),
            PlayerProbe("S9 to S14", "player.subtitleAppearance", \.subtitleAppearance, default: .default, change: appearance,
                        stored: appearance.jsonString as NSString),
            PlayerProbe("S16", "player.subtitleSDRBrightness", \.subtitleSDRBrightness, default: 100, change: 60, stored: 60 as NSNumber),
            PlayerProbe("S17", "player.subtitleHDRBrightness", \.subtitleHDRBrightness, default: 100, change: 60, stored: 60 as NSNumber),
            PlayerProbe("S18", "player.subtitleDolbyVisionBrightness", \.subtitleDolbyVisionBrightness, default: 100, change: 60, stored: 60 as NSNumber),
            PlayerProbe("V2", "player.playbackSpeed", \.playbackSpeed, default: 1.0, change: 1.5, stored: 1.5 as NSNumber),
            PlayerProbe("V3", "player.videoGravity", \.videoGravity, default: .fit, change: .fill, stored: "fill" as NSString),
            PlayerProbe("V4", "player.playerOrientationMode", \.playerOrientationMode, default: .landscapeLocked, change: .rotateFreely,
                        stored: "rotateFreely" as NSString),
            PlayerProbe("V8", "player.audioDelayMs", \.audioDelayMs, default: 0, change: VividAudioDelay.snapped(100),
                        stored: VividAudioDelay.snapped(100) as NSNumber),
        ]
    }

    /// Every bare key `PlayerSettings` may write.
    static let playerKeys: [String] = playerProbes.map(\.key) + [
        "vivid.quality.fallbackMode", "player.preferLosslessAudio", "player.autoPlayNextEpisode", "player.legacyMigrationOwner",
    ]
}

// MARK: - A defaults store of the test's own

private final class ThrowawayDefaults {
    let name = "vivid-settings-contract-" + UUID().uuidString
    let defaults: UserDefaults

    init() throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    }

    deinit { defaults.removePersistentDomain(forName: name) }

    /// The value under a `PlayerSettings` key, in the active profile's
    /// partition when there is one, as `PlayerSettings` writes it.
    func playerValue(_ bare: String) -> Any? {
        let saved = defaults.persistentDomain(forName: name) ?? [:]
        let partitioned = saved.first {
            ($0.key.hasPrefix("player.serverDeviceSettings.") && $0.key.hasSuffix("." + bare))
                || (bare == "vivid.playback.skipSource" && $0.key.hasPrefix(bare + "."))
        }
        return partitioned?.value ?? saved[bare]
    }

    func writtenKeys() -> [String] {
        Array((defaults.persistentDomain(forName: name) ?? [:]).keys)
    }
}

// MARK: - Reading the app's sources

/// Reads the app's Swift sources beside this test file, as each platform
/// compiles them. The tests run on the machine that built them, in the
/// simulator, which reads the Mac's files.
private struct SettingsSources {
    enum Platform: String {
        case iOS, tvOS
    }

    struct Screen {
        let name: String
        let text: String
    }

    /// Where a Settings row can live, relative to `iosApp/iosApp`.
    static let settingsScreens = [
        "Screens/Settings", "tvOS/Screens/Settings", "Downloads/Screens/DownloadsPreferencesPage.swift", "Plugins",
        "Screens/Home/PhoneStudiosNetworks.swift", "Screens/Home/PhoneHomeCollections.swift", "Screens/Home/SmartHomeRow.swift",
        "Screens/Servers/SavedServersPage.swift", "Screens/Requests/MyRequestsView.swift",
        "tvOS/Components/TVStudiosNetworks.swift", "tvOS/Components/TVHomeCollections.swift",
        "tvOS/Profiles/TVSavedAccountViews.swift",
    ]

    /// Where the player's and setup's own controls live. They stay there.
    static let screensElsewhere = [
        "Screens/Player", "Downloads/Screens/DownloadsPage.swift", "Plugins/OpenSubtitlesViews.swift", "Screens/Auth",
    ]

    /// The Settings models: they declare every value, so finding a binding
    /// there says nothing about whether a screen still shows it.
    private static let models: Set<String> = ["SettingsEditorModels.swift"]

    let root: URL

    init(file: StaticString = #filePath) throws {
        root = URL(fileURLWithPath: "\(file)").deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("iosApp")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SettingsSourcesMissing("The app's sources aren't at \(root.path), so the Settings contract can't be checked")
        }
    }

    func text(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// A file without its comment lines, whichever platform compiles them.
    func code(_ path: String) throws -> String {
        Self.withoutComments(try text(path))
    }

    func screens(_ paths: [String], _ platform: Platform) throws -> [Screen] {
        try files(paths).filter { !Self.models.contains($0.lastPathComponent) }.map {
            Screen(name: $0.lastPathComponent, text: Self.visible(try String(contentsOf: $0, encoding: .utf8), on: platform))
        }
    }

    /// The app files whose code, not comments, contains the text.
    func appFilesUsing(_ needle: String) throws -> [String] {
        try files([""]).filter { Self.withoutComments(try String(contentsOf: $0, encoding: .utf8)).contains(needle) }
            .map(\.lastPathComponent)
    }

    private func files(_ paths: [String]) throws -> [URL] {
        var found: [URL] = []
        for path in paths {
            let url = path.isEmpty ? root : root.appendingPathComponent(path)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                throw SettingsSourcesMissing("\(path) is missing from the app's sources")
            }
            if !isDirectory.boolValue {
                found.append(url)
            } else if let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) {
                for case let file as URL in walker where file.pathExtension == "swift" { found.append(file) }
            }
        }
        return found.sorted { $0.path < $1.path }
    }

    private static func withoutComments(_ source: String) -> String {
        source.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// The lines a platform compiles, without comment lines.
    static func visible(_ source: String, on platform: Platform) -> String {
        struct Block {
            var taken: Bool
            var active: Bool
        }
        var blocks: [Block] = []
        var kept: [Substring] = []
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#if ") {
                let active = holds(String(trimmed.dropFirst(4)), on: platform)
                blocks.append(Block(taken: active, active: active))
            } else if trimmed.hasPrefix("#elseif "), !blocks.isEmpty {
                let active = !blocks[blocks.count - 1].taken && holds(String(trimmed.dropFirst(8)), on: platform)
                blocks[blocks.count - 1].active = active
                blocks[blocks.count - 1].taken = blocks[blocks.count - 1].taken || active
            } else if trimmed == "#else", !blocks.isEmpty {
                blocks[blocks.count - 1].active = !blocks[blocks.count - 1].taken
                blocks[blocks.count - 1].taken = true
            } else if trimmed == "#endif", !blocks.isEmpty {
                blocks.removeLast()
            } else if blocks.allSatisfy(\.active), !trimmed.hasPrefix("//") {
                kept.append(line)
            }
        }
        return kept.joined(separator: "\n")
    }

    /// Whether a `#if` condition holds on a platform. Anything that isn't an
    /// `os()` test (`DEBUG`, `canImport`, `targetEnvironment`) is unknown,
    /// and a condition that stays unknown counts as holding.
    private static func holds(_ condition: String, on platform: Platform) -> Bool {
        let pattern = #"os\(\w+\)|[A-Za-z_]\w*\([^)]*\)|[A-Za-z_]\w*|\|\||&&|!|\(|\)"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return true }
        let range = NSRange(condition.startIndex..., in: condition)
        let tokens = expression.matches(in: condition, range: range).compactMap { Range($0.range, in: condition).map { String(condition[$0]) } }
        var index = 0
        func atom() -> Bool? {
            guard index < tokens.count else { return nil }
            let token = tokens[index]
            index += 1
            if token == "!" { return atom().map { !$0 } }
            if token == "(" {
                let value = either()
                index += 1
                return value
            }
            if token.hasPrefix("os(") { return token == "os(\(platform.rawValue))" }
            return nil
        }
        func both() -> Bool? {
            var value = atom()
            while index < tokens.count, tokens[index] == "&&" {
                index += 1
                let next = atom()
                value = value == false || next == false ? false : (value == nil || next == nil ? nil : true)
            }
            return value
        }
        func either() -> Bool? {
            var value = both()
            while index < tokens.count, tokens[index] == "||" {
                index += 1
                let next = both()
                value = value == true || next == true ? true : (value == nil || next == nil ? nil : false)
            }
            return value
        }
        return either() ?? true
    }
}

/// Thrown when the sources can't be read. A failure, never a skip: a lock
/// that quietly stopped checking is worse than none.
private struct SettingsSourcesMissing: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

// MARK: - The frozen manifest

/// One behaviour from the Settings inventory.
struct FrozenSetting {
    enum Platforms {
        /// iPhone, iPad and iPhone Duo, and Apple TV.
        case both
        /// iPhone, iPad and iPhone Duo only.
        case touch
        case appleTV
    }

    enum Home {
        /// A row on a Settings screen.
        case settings
        /// A control in the player, the Downloads tab or first-run setup.
        case elsewhere
        /// Removed on the owner's decision. Its saved value is left alone.
        case retired
    }

    /// The inventory ID. Never a storage key.
    let id: String
    let label: String
    let platforms: Platforms
    /// D device, P profile on this device, L local to server and profile,
    /// C profile and synced through iCloud, A saved account, K Keychain,
    /// R saved server, Session for nothing saved, Bundle for build facts.
    let scope: String
    /// The value before anyone changes it.
    let defaultValue: String
    /// Text of each storage key, and the file that owns it.
    let keys: [(String, String)]
    /// What the row's control uses on iPhone and iPad, and on Apple TV.
    /// `File.swift::text` pins the text to one file.
    let touch: [String]
    let appleTV: [String]
    let home: Home

    init(_ id: String, _ label: String, _ platforms: Platforms, scope: String, default defaultValue: String,
         keys: [(String, String)], touch: [String], appleTV: [String], home: Home) {
        self.id = id
        self.label = label
        self.platforms = platforms
        self.scope = scope
        self.defaultValue = defaultValue
        self.keys = keys
        self.touch = touch
        self.appleTV = appleTV
        self.home = home
    }
}

enum FrozenSettings {
    static let all: [FrozenSetting] = [
        .init("O1", "Current profile, Profiles, Add Profile", .both, scope: "Session", default: "current profile",
              keys: [],
              touch: ["PhoneSettingsProfileRows("], appleTV: ["TVSettingsProfileSection("], home: .settings),
        .init("O2", "Settings destinations", .both, scope: "Session", default: "overview",
              keys: [],
              touch: ["GeneralPage()", "HomePage()", "PlaybackPage(model: model)", "SubtitlesPage(model: model)", "DownloadsSettingsView()", "ServersPage(model: model)", "RequestsPage()", "PluginsSettingsView()", "DiagnosticsSettingsView()", "AboutSettingsView()"], appleTV: ["GeneralPane(focus: $focus)", "HomePane(focus: $focus)", "PlaybackPane(model: model, focus: $focus)", "SubtitlesPane(model: model, focus: $focus)", "ServersPane(model: model, focus: $focus)", "TVSeerrSettingsPane()", "PluginsSettingsView()", "TVDiagnosticsSettingsPane()"], home: .settings),
        .init("A1", "Switch, unlock or open a profile", .both, scope: "D", default: "restored selection",
              keys: [("vivid.activeAccount.v1", "Shared/SharedStorage.swift"), ("vivid.accounts.v1", "Shared/SharedStorage.swift")],
              touch: ["PhoneSavedAccountPINSheet"], appleTV: ["TVSavedAccountPINPrompt"], home: .settings),
        .init("A2", "Arrange profiles", .both, scope: "A", default: "saved order",
              keys: [("accountOrder", "tvOS/Profiles/VividCloudAccountVault.swift")],
              touch: ["PhoneSettingsProfiles.swift::.onMove("], appleTV: ["press centre to drop and save"], home: .settings),
        .init("A3", "Search All Profiles", .both, scope: "D", default: "on",
              keys: [("vivid.search.otherProfiles.v1", "Screens/Search/OtherProfileSearchSettings.swift")],
              touch: [#""Search All Profiles""#], appleTV: [#""Search All Profiles""#], home: .settings),
        .init("A4", "Server provider and saved server", .both, scope: "Session", default: "Silo",
              keys: [],
              touch: [#"Picker("Server Provider""#], appleTV: [#""SERVER TYPE""#], home: .settings),
        .init("A5", "Server address, Server, Profile", .both, scope: "R", default: "new address or saved server",
              keys: [],
              touch: [#"TextField("Server address""#], appleTV: [#"TVSettingsFieldRow(title: "Server address""#], home: .settings),
        .init("A6", "Username, Password, sign in", .both, scope: "A", default: "saved username, empty password",
              keys: [(".session.v1", "tvOS/Profiles/TVSavedAccountStore.swift")],
              touch: [#"LabeledContent("Username")"#], appleTV: [#"TVSettingsFieldRow(title: "Username""#], home: .settings),
        .init("A7", "Code sign-in", .both, scope: "Session", default: "inactive",
              keys: [],
              touch: ["startCodeSignIn("], appleTV: ["codeSignIn.isActive"], home: .settings),
        .init("A8", "Open Approval Page Again", .touch, scope: "Session", default: "during approval",
              keys: [],
              touch: [#""Open Approval Page Again""#], appleTV: [], home: .settings),
        .init("A9", "Household", .both, scope: "A", default: "primary profile",
              keys: [],
              touch: [#""Search for Accounts""#], appleTV: [#""HOUSEHOLD""#], home: .settings),
        .init("A10", "PIN", .both, scope: "A", default: "no PIN",
              keys: [(".pin.v1", "Shared/SharedStorage.swift")],
              touch: [#"SecureField("New PIN""#], appleTV: [#"TVSettingsFieldRow(title: "New PIN""#], home: .settings),
        .init("A11", "Unlock with Face ID or Touch ID", .touch, scope: "D", default: "off",
              keys: [(".biometricPIN.v1", "Shared/SharedStorage.swift")],
              touch: ["biometricKind.unlockTitle"], appleTV: [], home: .settings),
        .init("A12", "Sign Out", .both, scope: "A", default: "signed in",
              keys: [],
              touch: [#"Text("Sign Out")"#], appleTV: [#"TVSettingsRowLabel(title: "Sign Out")"#], home: .settings),
        .init("A13", "Delete Profile", .both, scope: "A", default: "no deletion",
              keys: [],
              touch: [#"PhoneAccountEditor.swift::"Delete Profile?""#], appleTV: [#"TVSavedAccountViews.swift::"Delete Profile?""#], home: .settings),
        .init("A14", "Always Ask Who's Watching", .both, scope: "D", default: "off",
              keys: [("vivid.accounts.alwaysAsks.v1", "tvOS/Profiles/TVSavedAccountStore.swift")],
              touch: ["isOn: $store.alwaysAsks"], appleTV: ["store.alwaysAsks.toggle()"], home: .settings),
        .init("R1", "Server name for this profile", .both, scope: "A", default: "server's own name",
              keys: [("serverName", "tvOS/Profiles/TVSavedAccountModels.swift")],
              touch: [#".alert("Rename Server""#], appleTV: [#"TVSettingsRoot.swift::TVSettingsInlineField(title: "Name""#], home: .settings),
        .init("R2", "Addresses and Manage Servers links", .both, scope: "R", default: "address in use",
              keys: [("vivid.serverRoutes.v1", "Networking/ServerRegistry.swift")],
              touch: [#"LabeledContent("Addresses""#], appleTV: [#"TVSettingsRowLabel(title: "Addresses")"#], home: .settings),
        .init("R3", "Add Address", .both, scope: "R", default: "main address only",
              keys: [("vividServerRegistry.v1", "Networking/ServerRegistry.swift"), ("alternateURLs", "Networking/ServerRegistry.swift")],
              touch: [#".alert("Add Address""#], appleTV: [#"TVSettingsRowLabel(title: "Add Address")"#], home: .settings),
        .init("R4", "Remove an address", .both, scope: "R", default: "extras only",
              keys: [],
              touch: [#"PhoneServerAddressesPage.swift::"Remove this address?""#], appleTV: [#"TVServerAddressesPage.swift::"Remove this address?""#], home: .settings),
        .init("R5", "Saved servers, switch", .both, scope: "D", default: "current server",
              keys: [(#""activeServerId""#, "Shared/SharedStorage.swift"), (#""serverUrl""#, "Shared/SharedStorage.swift")],
              touch: [#"Text("Saved servers")"#], appleTV: [#""SAVED SERVERS""#], home: .settings),
        .init("R6", "Add Server", .both, scope: "R", default: "new connection",
              keys: [],
              touch: [#".navigationTitle("Add Server")"#], appleTV: [#"TVSettingsRowLabel(title: "Add Server")"#], home: .settings),
        .init("R7", "Remove a server", .both, scope: "R", default: "no deletion",
              keys: [],
              touch: [#""Remove this server?","#], appleTV: [#"String(localized: "Remove this server?")"#], home: .settings),
        .init("G1", "Language", .both, scope: "D", default: "System",
              keys: [(#""AppleLanguages""#, "Theme/VividAppLanguage.swift"), ("vivid.appLanguage.v1", "Shared/SharedStorage.swift")],
              touch: [#"Picker("Language", selection: languageSelection)"#], appleTV: ["choose: chooseLanguage"], home: .settings),
        .init("G2", "Theme (retired, Black only)", .both, scope: "D", default: "retired: stored value ignored",
              keys: [],
              touch: [], appleTV: [], home: .retired),
        .init("G3", "Theme Mode", .appleTV, scope: "D", default: "spotlightOnly, or off when the legacy switch was off",
              keys: [("vivid.tv.themeMode", "tvOS/Components/TVThemeMode.swift"), ("vivid.tv.spotlightGradient", "tvOS/Components/TVThemeMode.swift")],
              touch: [], appleTV: ["ChoiceRow(title: \"Theme Mode\""], home: .settings),
        .init("G4", "Poster Titles, Use Profile Default", .both, scope: "C", default: "title_metadata",
              keys: [("tvos.homeCards.v1.", "tvOS/Components/TVHomeSpotlightPreferences.swift"), (".captions", "tvOS/Components/TVHomeSpotlightPreferences.swift")],
              touch: ["cards.setCaptionStyle(", "cards.reset()"], appleTV: ["cards.setCaptionStyle(", "cards.reset()"], home: .settings),
        .init("G5", "Combine Next Up with Continue Watching", .both, scope: "C", default: "off",
              keys: [("tvos.homeSections.v2.", "Screens/Home/HomeLayoutStore.swift"), ("combineEmbyNextUp", "Screens/Home/HomeLayoutStore.swift"), ("combineJellyfinNextUp", "Screens/Home/HomeLayoutStore.swift")],
              touch: ["sections.setCombineNextUp("], appleTV: ["sections.setCombineNextUp("], home: .settings),
        .init("G6", "New Episode Alerts", .touch, scope: "L", default: "Off",
              keys: [("vivid.calendar.newEpisodeAlerts.profile.", "Notifications/EpisodeAirNotifications.swift"), ("vivid.available.episodes.", "Notifications/AvailabilityNotifications.swift")],
              touch: ["episodeAlerts.mode"], appleTV: [], home: .settings),
        .init("G7", "Request Alerts, Open Settings", .touch, scope: "L", default: "off",
              keys: [("vivid.available.requests.", "Notifications/AvailabilityNotifications.swift")],
              touch: ["episodeAlerts.requestsEnabled"], appleTV: [], home: .settings),
        .init("G8", "Show Library in iPhone or iPad Search", .touch, scope: "D", default: "on",
              keys: [("vivid.spotlight.library.v1", "Spotlight/LibrarySpotlightIndexer.swift")],
              touch: ["LibrarySpotlightIndexer.shared.setEnabled("], appleTV: [], home: .settings),
        .init("G9", "Detail Pages", .appleTV, scope: "D", default: "centreStage",
              keys: [("vivid.tv.detailPageStyle", "tvOS/Screens/Detail/TVDetailPageStyle.swift")],
              touch: [], appleTV: ["ChoiceRow(title: \"Detail Pages\""], home: .settings),
        .init("G10", "Episodes & Extras", .both, scope: "D", default: "shelves",
              keys: [("vivid.tv.detailExtrasStyle", "tvOS/Screens/Detail/TVDetailExtrasStyle.swift")],
              touch: ["Picker(\"Episodes & Extras\""], appleTV: ["ChoiceRow(title: \"Episodes & Extras\""], home: .settings),
        .init("G11", "Spotlight Layout", .appleTV, scope: "D", default: "original",
              keys: [("vivid.tv.spotlightStyle", "tvOS/Components/TVSpotlightStyle.swift")],
              touch: [], appleTV: ["ChoiceRow(title: \"Spotlight Layout\""], home: .settings),
        .init("H1", "Spotlight rows", .both, scope: "C", default: "first three rows with items",
              keys: [("tvos.homeSpotlight.v1.", "tvOS/Components/TVHomeSpotlightPreferences.swift")],
              touch: ["SpotlightPage()"], appleTV: ["HomeScreenPage()"], home: .settings),
        .init("H2", "Show or hide a Home row", .both, scope: "C", default: "none hidden, 12 at most",
              keys: [("tvos.homeSections.v2.", "Screens/Home/HomeLayoutStore.swift"), ("hiddenSectionIds", "Screens/Home/HomeLayoutStore.swift")],
              touch: ["PhoneInterfaceEditors.swift::preferences.setVisible("], appleTV: ["TVInterfaceEditors.swift::preferences.setVisible("], home: .settings),
        .init("H3", "Reorder Home rows", .both, scope: "C", default: "server order",
              keys: [("orderedSectionIds", "Screens/Home/HomeLayoutStore.swift"), ("seenSectionIds", "Screens/Home/HomeLayoutStore.swift"), ("tvos.homeSections.v1.", "Screens/Home/HomeLayoutStore.swift")],
              touch: ["PhoneInterfaceEditors.swift::preferences.setOrder("], appleTV: ["TVInterfaceEditors.swift::preferences.setOrder("], home: .settings),
        .init("H4", "Saved row name, Save, Remove", .both, scope: "C", default: "no saved rows",
              keys: [("smartRows", "Screens/Home/HomeLayoutStore.swift")],
              touch: [#"Label("Edit", systemImage: "pencil")"#], appleTV: [#"EditorSymbolButton(systemName: "pencil""#], home: .settings),
        .init("H5", "Saved row sort", .both, scope: "C", default: "title",
              keys: [],
              touch: ["ForEach(availableSorts"], appleTV: ["ForEach(availableSorts"], home: .settings),
        .init("H6", "Saved row filters", .both, scope: "C", default: "none, match all",
              keys: [],
              touch: ["CatalogFacet.available(for: row.mediaType)"], appleTV: [#""Match all filters""#], home: .settings),
        .init("H7", "Studios & Networks, Show on Home", .both, scope: "C", default: "on",
              keys: [("tvos.homeStudiosNetworks.v1.", "Components/StudiosNetworksStore.swift")],
              touch: ["PhoneStudiosNetworks.swift::store.setEnabled("], appleTV: ["TVStudiosNetworks.swift::store.setEnabled("], home: .settings),
        .init("H8", "Studios & Networks picks", .both, scope: "C", default: "automatic",
              keys: [],
              touch: ["store.toggle(brand.id)"], appleTV: ["store.toggle(brand.id)"], home: .settings),
        .init("H9", "Collections, Show on Home", .both, scope: "C", default: "on",
              keys: [("tvos.homeCollections.v1.", "Components/HomeCollectionsStore.swift")],
              touch: ["PhoneHomeCollections.swift::store.setEnabled("], appleTV: ["TVHomeCollections.swift::store.setEnabled("], home: .settings),
        .init("H10", "Collections picks", .both, scope: "C", default: "automatic",
              keys: [],
              touch: ["store.toggle(entry.id)"], appleTV: ["onToggle(entry.id)"], home: .settings),
        .init("N1", "Swap Search and Profile", .both, scope: "C", default: "off",
              keys: [("vivid.mobile.swapMenuUtilities", "Screens/Settings/MobileTabBar.swift"), (".profile.", "Navigation/ProfileScopedKeys.swift")],
              touch: [#"PhoneInterfaceEditors.swift::MobileProfilePreferenceKeys.key("vivid.mobile.swapMenuUtilities")"#], appleTV: [#"TVInterfaceEditors.swift::MobileProfilePreferenceKeys.key("vivid.mobile.swapMenuUtilities")"#], home: .settings),
        .init("N2", "Calendar tab", .both, scope: "C", default: "shown",
              keys: [("vivid.mobile.showCalendarTab", "App/MainTabShell.swift")],
              touch: [#"PhoneInterfaceEditors.swift::MobileProfilePreferenceKeys.key("vivid.mobile.showCalendarTab")"#], appleTV: [#"TVInterfaceEditors.swift::MobileProfilePreferenceKeys.key("vivid.mobile.showCalendarTab")"#], home: .settings),
        .init("N3", "Downloads tab", .touch, scope: "C", default: "shown",
              keys: [("vivid.mobile.showDownloadsTab", "App/MainTabShell.swift")],
              touch: [#"PhoneInterfaceEditors.swift::MobileProfilePreferenceKeys.key("vivid.mobile.showDownloadsTab")"#], appleTV: [], home: .settings),
        .init("N4", "Home and Library order", .both, scope: "C", default: "default menu",
              keys: [("nav.primary_menu", "Networking/SettingKeys.generated.swift"), ("vivid.uiCustomization.", "Navigation/InterfacePreferencesStore.swift")],
              touch: ["PhoneInterfaceEditors.swift::setPrimaryMenuItems("], appleTV: ["TVInterfaceEditors.swift::setPrimaryMenuItems("], home: .settings),
        .init("N6", "Live tab", .both, scope: "C", default: "hidden",
              keys: [("vivid.mobile.showLiveTab", "App/MainTabShell.swift")],
              touch: [#"PhoneLiveSettingsPages.swift::MobileProfilePreferenceKeys.key("vivid.mobile.showLiveTab")"#], appleTV: [#"TVLiveSettingsPane.swift::MobileProfilePreferenceKeys.key("vivid.mobile.showLiveTab")"#], home: .settings),
        .init("N5", "Use synced settings, clear the device override", .touch, scope: "C", default: "no override",
              keys: [],
              touch: ["preferences.useFamilySettings()"], appleTV: [], home: .settings),
        .init("D1", "Download over Wi-Fi only", .touch, scope: "L", default: "on",
              keys: [("downloads.wifiOnly", "Downloads/Engine/DownloadEngine+Preferences.swift"), ("downloads.profile.", "Downloads/Engine/DownloadEngine+Preferences.swift")],
              touch: ["$settings.wifiOnlyTransfers"], appleTV: [], home: .settings),
        .init("D2", "Episodes to Keep", .touch, scope: "L", default: "3",
              keys: [("downloads.defaultKeepUnwatched", "Downloads/Engine/DownloadEngine+Preferences.swift")],
              touch: ["$settings.monitoringKeepUnwatchedByDefault"], appleTV: [], home: .settings),
        .init("D3", "Delete watched episodes", .touch, scope: "L", default: "off",
              keys: [("downloads.defaultDeleteWatched", "Downloads/Engine/DownloadEngine+Preferences.swift")],
              touch: ["$settings.monitoringDeletesWatchedByDefault"], appleTV: [], home: .settings),
        .init("D4", "Storage limit", .touch, scope: "L", default: "0, unlimited",
              keys: [("downloads.defaultMaxStorageGB", "Downloads/Engine/DownloadEngine+Preferences.swift")],
              touch: ["$settings.monitoringLimitGBByDefault"], appleTV: [], home: .settings),
        .init("D5", "Keep watched downloads", .touch, scope: "L", default: "off",
              keys: [("downloads.keepWatchedDownloads", "Downloads/Engine/DownloadEngine+Preferences.swift")],
              touch: ["$settings.keepsWatchedDownloads"], appleTV: [], home: .settings),
        .init("D6", "Used, Remove All Downloads", .touch, scope: "Session", default: "no deletion",
              keys: [],
              touch: [#""Remove all downloaded files?""#], appleTV: [], home: .settings),
        .init("D7", "Downloads tab sort", .touch, scope: "L", default: "largestFirst",
              keys: [("downloads.sortOption", "Downloads/Engine/DownloadEngine+Preferences.swift")],
              touch: ["DownloadScreens.SortControl("], appleTV: [], home: .elsewhere),
        .init("P1", "Quality", .both, scope: "P", default: "auto, uncapped",
              keys: [(#""preferredQuality""#, "Screens/Player/PlayerSettings.swift"), ("playback.maxBitrateKbps", "Screens/Player/PlayerSettings.swift"), ("vivid.quality.fallbackMode", "Screens/Player/PlayerSettings.swift")],
              touch: ["model.selectQuality(", "model.qualityLabel"], appleTV: ["model.qualityLabel", "qualityOptions"], home: .settings),
        .init("P2", "Buffer Ahead", .both, scope: "P", default: "automatic",
              keys: [("player.bufferAhead", "Screens/Player/PlayerSettings.swift")],
              touch: [#""Buffer Ahead""#], appleTV: [#""Buffer Ahead""#], home: .settings),
        .init("P3", "Background Playback", .touch, scope: "P", default: "on",
              keys: [("player.backgroundPlaybackEnabled", "Screens/Player/PlayerSettings.swift")],
              touch: ["model.setBackgroundPlaybackEnabled"], appleTV: [], home: .settings),
        .init("P4", "Direct Connections", .both, scope: "D", default: "on",
              keys: [("player.siloDirectConnectionsEnabled", "Networking/SiloDirect/SiloDirectFeature.swift")],
              touch: ["model.setDirectConnectionsEnabled"], appleTV: ["model.directConnectionsEnabled"], home: .settings),
        .init("P5", "Cinema Intros", .both, scope: "P", default: "off",
              keys: [("player.cinemaIntrosEnabled", "Screens/Player/PlayerSettings.swift")],
              touch: ["$player.cinemaIntrosEnabled"], appleTV: ["player.cinemaIntrosEnabled"], home: .settings),
        .init("P6", "Audio Language", .both, scope: "P", default: "empty, No preference",
              keys: [(#""preferredAudioLanguage""#, "Screens/Player/PlayerSettings.swift")],
              touch: ["model.setAudioLanguage("], appleTV: ["model.audioLanguage"], home: .settings),
        .init("P7", "Volume Boost", .both, scope: "P", default: "off",
              keys: [("player.volumeBoostEnabled", "Screens/Player/PlayerSettings.swift")],
              touch: [#"direct(\.volumeBoostEnabled)"#], appleTV: ["model.volumeBoostEnabled"], home: .settings),
        .init("P8", "Boost Level", .both, scope: "P", default: "150",
              keys: [("player.volumeBoostPercent", "Screens/Player/PlayerSettings.swift")],
              touch: ["model.volumeBoostPercent"], appleTV: ["model.volumeBoostPercent"], home: .settings),
        .init("P9", "Enhanced Dialogue", .both, scope: "P", default: "off",
              keys: [("player.enhancedDialogueEnabled", "Screens/Player/PlayerSettings.swift")],
              touch: [#"direct(\.enhancedDialogueEnabled)"#], appleTV: ["model.enhancedDialogueEnabled"], home: .settings),
        .init("P10", "Night Mode", .both, scope: "P", default: "off",
              keys: [("player.nightModeEnabled", "Screens/Player/PlayerSettings.swift")],
              touch: [#"direct(\.nightModeEnabled)"#], appleTV: ["model.nightModeEnabled"], home: .settings),
        .init("P11", "Play Theme Music", .both, scope: "P", default: "on",
              keys: [("player.themeMusicEnabled", "Screens/Player/PlayerSettings.swift")],
              touch: ["model.setThemeMusicEnabled"], appleTV: ["model.themeMusicEnabled"], home: .settings),
        .init("P12", "Theme Music Volume", .both, scope: "P", default: "30",
              keys: [("player.themeMusicVolumePercent", "Screens/Player/PlayerSettings.swift")],
              touch: ["model.setThemeMusicVolumePercent("], appleTV: ["model.themeMusicVolumePercent"], home: .settings),
        .init("P13", "Auto-Play Next Episode", .both, scope: "P", default: "on",
              keys: [(#""autoPlayNext""#, "Screens/Player/PlayerSettings.swift"), ("player.autoPlayNextEpisode", "Screens/Player/PlayerSettings.swift"), ("player.legacyMigrationOwner", "Screens/Player/PlayerSettings.swift")],
              touch: ["model.setAutoPlayNextEpisode"], appleTV: ["model.autoPlayNextEpisode"], home: .settings),
        .init("P14", "Show Next Up", .both, scope: "P", default: "30",
              keys: [("player.nextUpPromptSeconds", "Screens/Player/PlayerSettings.swift")],
              touch: ["model.setNextUpPromptSeconds("], appleTV: ["model.nextUpPromptSeconds"], home: .settings),
        .init("P15", "Intro & Credit Skipper", .both, scope: "P on touch, D on Apple TV", default: "on (introdb)",
              keys: [("vivid.playback.skipSource", "Screens/Player/PlayerSettings.swift")],
              touch: ["$player.introDBEnabled"], appleTV: ["player.introDBEnabled"], home: .settings),
        .init("P16", "Auto-Skip Intros", .both, scope: "P", default: "off",
              keys: [(#""skipIntros""#, "Screens/Player/PlayerSettings.swift")],
              touch: ["model.setAutoSkipIntro"], appleTV: ["model.autoSkipIntro"], home: .settings),
        .init("P17", "Auto-Skip Credits", .both, scope: "P", default: "off",
              keys: [(#""skipCredits""#, "Screens/Player/PlayerSettings.swift")],
              touch: ["model.setAutoSkipCredits"], appleTV: ["model.autoSkipCredits"], home: .settings),
        .init("P18", "Hide Episode Spoilers", .both, scope: "P", default: "off",
              keys: [("player.hideFutureEpisodeSpoilers", "Screens/Player/PlayerSettings.swift"), ("player.hideAllUnwatchedEpisodes", "Screens/Player/PlayerSettings.swift")],
              touch: ["player.episodeSpoilerScope ="], appleTV: ["player.episodeSpoilerScope ="], home: .settings),
        .init("P19", "Reset Playback Settings", .touch, scope: "P", default: "restores defaults",
              keys: [],
              touch: ["model.resetPlaybackSettings()"], appleTV: [], home: .settings),
        .init("P20", "Hide Episode Titles Too", .both, scope: "P", default: "off",
              keys: [("player.hideFutureEpisodeTitles", "Screens/Player/PlayerSettings.swift")],
              touch: ["$player.hideFutureEpisodeTitles"], appleTV: ["player.hideFutureEpisodeTitles"], home: .settings),
        .init("P21", "Mobile Data", .touch, scope: "P", default: "nil, Same as Wi-Fi",
              keys: [("player.mobileDataQuality", "Screens/Player/PlayerSettings.swift")],
              touch: ["player.mobileDataQualityID = preset.id"], appleTV: [], home: .settings),
        .init("P22", "What to Hide", .both, scope: "P", default: "imagesAndDescriptions",
              keys: [("player.episodeSpoilerContent", "Screens/Player/PlayerSettings.swift")],
              touch: ["player.episodeSpoilerContent ="], appleTV: ["player.episodeSpoilerContent ="], home: .settings),
        .init("P23", "Hide on Home Too", .both, scope: "P", default: "off",
              keys: [("player.hideEpisodeSpoilersOnHome", "Screens/Player/PlayerSettings.swift")],
              touch: ["$player.hideEpisodeSpoilersOnHome"], appleTV: ["player.hideEpisodeSpoilersOnHome"], home: .settings),
        .init("P24", "Auto-Skip Recaps", .both, scope: "P", default: "the saved intro choice, otherwise off",
              keys: [(#""skipRecaps""#, "Screens/Player/PlayerSettings.swift")],
              touch: [#"direct(\.autoSkipRecap)"#], appleTV: ["model.autoSkipRecap"], home: .settings),
        .init("P25", "Still Watching", .both, scope: "P", default: "0, Off",
              keys: [("player.stillWatchingEpisodes", "Screens/Player/PlayerSettings.swift")],
              touch: [#"direct(\.stillWatchingEpisodes)"#], appleTV: ["model.stillWatchingEpisodes"], home: .settings),
        .init("S1", "Subtitle Language", .both, scope: "P", default: "__none__",
              keys: [("vivid.subtitle.language", "Screens/Player/PlayerSettings.swift")],
              touch: ["model.editorSubtitleLanguage"], appleTV: ["model.editorSubtitleLanguage"], home: .settings),
        .init("S2", "Backup Language", .both, scope: "P", default: "__none__",
              keys: [("vivid.subtitle.backupLanguage", "Screens/Player/PlayerSettings.swift")],
              touch: ["model.subtitleBackupLanguage"], appleTV: ["model.subtitleBackupLanguage"], home: .settings),
        .init("S3", "Show Subtitles (Behavior)", .both, scope: "P", default: "auto",
              keys: [("vivid.subtitle.mode", "Screens/Player/PlayerSettings.swift")],
              touch: ["model.subtitleMode"], appleTV: ["model.subtitleMode"], home: .settings),
        .init("S4", "Show Forced Subtitles", .both, scope: "P", default: "on",
              keys: [("vivid.subtitle.forced", "Screens/Player/PlayerSettings.swift")],
              touch: ["model.showsForcedSubtitles"], appleTV: ["model.showsForcedSubtitles"], home: .settings),
        .init("S19", "Prefer SDH", .both, scope: "P", default: "off",
              keys: [("vivid.subtitle.preferSDH", "Screens/Player/PlayerSettings.swift")],
              touch: ["model.prefersSDHSubtitles"], appleTV: ["model.prefersSDHSubtitles"], home: .settings),
        .init("S5", "Show Subtitles on Skip Back", .both, scope: "P", default: "on",
              keys: [("player.replaySubtitlesOnSkipBack", "Screens/Player/PlayerSettings.swift")],
              touch: ["model.replaysSubtitlesOnSkipBack"], appleTV: ["model.replaysSubtitlesOnSkipBack"], home: .settings),
        .init("S6", "Use Device Settings", .both, scope: "P", default: "off",
              keys: [("player.subtitleMatchesSystemAppearance", "Screens/Player/PlayerSettings.swift")],
              touch: ["model.followsDeviceCaptions"], appleTV: ["model.followsDeviceCaptions"], home: .settings),
        .init("S7", "Custom Appearance", .both, scope: "P", default: "off",
              keys: [("player.subtitleUsesDeviceAppearanceOverride", "Screens/Player/PlayerSettings.swift")],
              touch: ["model.usesCustomSubtitleAppearance"], appleTV: ["model.usesCustomSubtitleAppearance"], home: .settings),
        .init("S8", "Appearance sample and low-contrast warning", .both, scope: "Session", default: "derived",
              keys: [],
              touch: ["model.effectiveSubtitleAppearance"], appleTV: ["model.effectiveSubtitleAppearance"], home: .settings),
        .init("S9", "Subtitle size", .both, scope: "P", default: "large",
              keys: [("player.subtitleAppearance", "Screens/Player/PlayerSettings.swift")],
              touch: [#"appearanceValue(\.fontSize)"#], appleTV: ["appearance.fontSize"], home: .settings),
        .init("S10", "Subtitle text colour", .both, scope: "P", default: "#ffffff",
              keys: [],
              touch: ["appearance.fontColor"], appleTV: ["appearance.fontColor"], home: .settings),
        .init("S11", "Subtitle background style", .both, scope: "P", default: "box",
              keys: [],
              touch: ["appearance.backgroundStyle"], appleTV: ["appearance.backgroundStyle"], home: .settings),
        .init("S12", "Subtitle background opacity", .both, scope: "P", default: "75",
              keys: [],
              touch: ["backgroundOpacity"], appleTV: ["backgroundOpacity"], home: .settings),
        .init("S13", "Subtitle background colour", .both, scope: "P", default: "#000000",
              keys: [],
              touch: ["appearance.backgroundColor"], appleTV: ["appearance.backgroundColor"], home: .settings),
        .init("S14", "Subtitle position", .both, scope: "P", default: "bottom",
              keys: [],
              touch: [#"appearanceValue(\.position)"#], appleTV: ["appearance.position"], home: .settings),
        .init("S15", "Reset Custom Appearance", .appleTV, scope: "P", default: "only while editing",
              keys: [],
              touch: [], appleTV: [#""Reset Custom Appearance?""#], home: .settings),
        .init("S16", "SDR Brightness", .both, scope: "P", default: "100",
              keys: [("player.subtitleSDRBrightness", "Screens/Player/PlayerSettings.swift")],
              touch: [#"\.subtitleSDRBrightness"#], appleTV: [#"\.subtitleSDRBrightness"#], home: .settings),
        .init("S17", "HDR Brightness", .both, scope: "P", default: "100",
              keys: [("player.subtitleHDRBrightness", "Screens/Player/PlayerSettings.swift")],
              touch: [#"\.subtitleHDRBrightness"#], appleTV: [#"\.subtitleHDRBrightness"#], home: .settings),
        .init("S18", "Dolby Vision Brightness", .both, scope: "P", default: "100",
              keys: [("player.subtitleDolbyVisionBrightness", "Screens/Player/PlayerSettings.swift")],
              touch: [#"\.subtitleDolbyVisionBrightness"#], appleTV: [#"\.subtitleDolbyVisionBrightness"#], home: .settings),
        .init("V1", "Quality for this stream", .both, scope: "Session", default: "playback selection",
              keys: [],
              touch: ["viewModel.switchQuality("], appleTV: [#"TVPlayerHUDPanes.swift::title: "Quality""#], home: .elsewhere),
        .init("V2", "Playback speed", .both, scope: "P", default: "1.0",
              keys: [("player.playbackSpeed", "Screens/Player/PlayerSettings.swift")],
              touch: ["viewModel.setPlaybackSpeed("], appleTV: [#""Playback Speed""#], home: .elsewhere),
        .init("V3", "Aspect", .both, scope: "P", default: "fit",
              keys: [("player.videoGravity", "Screens/Player/PlayerSettings.swift")],
              touch: ["viewModel.setVideoGravity("], appleTV: ["viewModel.settings.videoGravity.label"], home: .elsewhere),
        .init("V4", "Rotate, Lock", .touch, scope: "P", default: "landscapeLocked",
              keys: [("player.playerOrientationMode", "Screens/Player/PlayerSettings.swift")],
              touch: ["hasRotateButton"], appleTV: [], home: .elsewhere),
        .init("V5", "Sleep Timer", .both, scope: "Session", default: "off",
              keys: [],
              touch: ["viewModel.sleepTimer.choice"], appleTV: [#""Sleep Timer""#], home: .elsewhere),
        .init("V6", "Version, Prism, handoff", .both, scope: "Session", default: "conditional",
              keys: [],
              touch: ["prism.resolution?.version?.name"], appleTV: ["PrismCenter.shared.switchableVersions"], home: .elsewhere),
        .init("V7", "Stats and Queue", .both, scope: "Session", default: "current session",
              keys: [],
              touch: [#""player.more.queue""#], appleTV: ["struct StatsPane"], home: .elsewhere),
        .init("V8", "Audio Delay", .both, scope: "P", default: "0",
              keys: [("player.audioDelayMs", "Screens/Player/PlayerSettings.swift")],
              touch: ["settings.setAudioDelayMs(0)"], appleTV: ["HUDPickerOptions.delayLabel(settings.audioDelayMs)"], home: .elsewhere),
        // Kept for the viewing only since December 2026, which blurbery
        // approved. The key stays declared, for what earlier versions saved.
        .init("V9", "Subtitle Delay", .both, scope: "Session", default: "0",
              keys: [("player.subtitleSyncMs", "Screens/Player/PlayerSettings.swift")],
              touch: [#"Text("Subtitle Delay")"#], appleTV: [#"title: "Subtitle Delay""#], home: .elsewhere),
        .init("V10", "Audio and subtitle tracks", .both, scope: "Session", default: "resolved tracks",
              keys: [],
              touch: ["private var audioRows"], appleTV: ["SeriesTrackActions(viewModel: viewModel, audio: true"], home: .elsewhere),
        .init("V11", "Remember audio for this series", .both, scope: "L", default: "nil",
              keys: [("vivid.seriesTracks.v1", "Screens/Player/SeriesTrackPreferences.swift")],
              touch: ["SeriesTrackActions(viewModel: viewModel, audio: true"], appleTV: ["SeriesTrackActions(viewModel: viewModel, audio: true"], home: .elsewhere),
        .init("V12", "Remember subtitles for this series", .both, scope: "L", default: "nil",
              keys: [],
              touch: ["SeriesTrackActions(viewModel: viewModel, audio: false"], appleTV: ["SeriesTrackActions(viewModel: viewModel, audio: false"], home: .elsewhere),
        .init("V13", "Find on OpenSubtitles", .both, scope: "L", default: "no file",
              keys: [],
              touch: [#""Find on OpenSubtitles""#], appleTV: ["OpenSubtitlesMenu(viewModel: viewModel)"], home: .elsewhere),
        .init("V14", "Translate Subtitles", .both, scope: "Session", default: "resolved language",
              keys: [],
              touch: [#"Picker("Translate to""#], appleTV: [#""Translate Subtitles""#], home: .elsewhere),
        // In Settings on every device since December 2026. The Apple TV player's
        // own copy, which nothing opened, is gone; blurbery approved both.
        .init("V15", "Subtitle Font", .both, scope: "P", default: "sansSerif",
              keys: [],
              touch: [#"PhoneSubtitlesPage.swift::SettingsPanelRow(title: Text("Font")"#],
              appleTV: [#"TVPlaybackPanes.swift::ChoiceRow(title: "Font","#], home: .settings),
        .init("V16", "Outline", .both, scope: "P", default: "off",
              keys: [],
              touch: [#"PhoneSubtitlesPage.swift::Toggle("Outline", isOn:"#],
              appleTV: [#"TVPlaybackPanes.swift::TVSettingsToggleRow(title: "Outline", isOn:"#], home: .settings),
        .init("V17", "Outline Colour", .both, scope: "P", default: "#000000",
              keys: [],
              touch: [#"PhoneSubtitlesPage.swift::ColourSwatches(title: "Outline Colour","#],
              appleTV: [#"TVPlaybackPanes.swift::ChoiceRow(title: "Outline Colour","#], home: .settings),
        .init("R8", "Add Server address page", .touch, scope: "Session", default: "Auto, empty port",
              keys: [],
              touch: [#"AuroraFieldLabel("Protocol")"#], appleTV: [], home: .elsewhere),
        .init("R9", "Add Server sign-in page", .touch, scope: "Session", default: "password concealed",
              keys: [],
              touch: [#""Open the approval page again""#], appleTV: [], home: .elsewhere),
        .init("I1", "TMDb status", .both, scope: "Session", default: "connected when available",
              keys: [],
              touch: ["PhoneTMDbSettingsView()"], appleTV: ["TVTMDbSettingsView()"], home: .settings),
        .init("I2", "OpenSubtitles key", .both, scope: "K+C", default: "disconnected",
              keys: [("vivid.opensubtitles.key.v1.", "Plugins/OpenSubtitlesStore.swift")],
              touch: [#""OpenSubtitles API key""#], appleTV: [#"OpenSubtitlesViews.swift::"Personal API key""#], home: .settings),
        .init("I3", "MDBList key", .both, scope: "K+C", default: "disconnected",
              keys: [("vivid.mdblist.key.v1.", "Plugins/MDBListSyncStore.swift")],
              touch: [#""MDBList API key""#], appleTV: [#"PluginsSettingsView.swift::"Personal API key""#], home: .settings),
        .init("I4", "MDBList sync", .both, scope: "L", default: "idle",
              keys: [("vivid.mdblist.history.v1.", "Plugins/MDBListSyncStore.swift"), ("vivid.mdblist.watchlist.v1.", "Plugins/MDBListSyncStore.swift"), ("vivid.mdblist.imports.v1.", "Plugins/MDBListSyncStore.swift")],
              touch: ["PluginsSettingsView.swift::store.syncNow()"], appleTV: ["PluginsSettingsView.swift::store.syncNow()"], home: .settings),
        .init("I5", "Simkl sign-in", .both, scope: "K", default: "disconnected",
              keys: [("vivid.simkl.tokens.v1.", "Plugins/SimklSyncStore.swift")],
              touch: [#""Sign in with Simkl""#], appleTV: [#""Sign in with Simkl""#], home: .settings),
        .init("I6", "Simkl sync", .both, scope: "L", default: "idle",
              keys: [("vivid.simkl.state.v1.", "Plugins/SimklSyncStore.swift")],
              touch: ["SimklSettingsView.swift::store.syncNow()"], appleTV: ["SimklSettingsView.swift::store.syncNow()"], home: .settings),
        .init("I7", "Trakt sign-in", .both, scope: "K", default: "disconnected",
              keys: [("vivid.trakt.tokens.v1.", "Plugins/TraktSyncStore.swift")],
              touch: [#""Sign in with Trakt""#], appleTV: [#""Sign in with Trakt""#], home: .settings),
        .init("I8", "Trakt sync", .both, scope: "L", default: "idle",
              keys: [("vivid.trakt.state.v1.", "Plugins/TraktSyncStore.swift")],
              touch: ["TraktSettingsView.swift::store.syncNow()"], appleTV: ["TraktSettingsView.swift::store.syncNow()"], home: .settings),
        .init("I9", "Seerr URL, username, password", .both, scope: "K+C", default: "unconfigured",
              keys: [("vivid.cloud.credential.", "Shared/VividCloudPreferences.swift")],
              touch: [#"TextField("Server URL""#], appleTV: [#"TVSettingsInlineField(title: "Seerr URL""#], home: .settings),
        .init("I10", "Seerr status, Save Connection, Disconnect", .both, scope: "K+C", default: "unconfigured",
              keys: [],
              touch: ["PhoneGeneralPages.swift::try store.disconnect()"], appleTV: ["TVSeerrSettingsPane.swift::Button(action: save)"], home: .settings),
        .init("I11", "My Requests", .both, scope: "Session", default: "shown when a request source exists",
              keys: [],
              touch: ["MediaRequestsSource.isAvailable"], appleTV: ["MediaRequestsSource.isAvailable"], home: .settings),
        .init("M1", "Home Cache (Metadata)", .both, scope: "L", default: "not cached",
              keys: [("HomeMetadata", "tvOS/Caching/TVHomeMetadataCache.swift")],
              touch: ["MetadataPage()"], appleTV: ["cache.statuses"], home: .settings),
        .init("X1", "Latest Playback", .both, scope: "D", default: "none recorded",
              keys: [("LatestPlayback.json", "Shared/Diagnostics/Playback/PlaybackSessionRecorder.swift")],
              touch: ["LatestPlaybackView(report:"], appleTV: [#""LATEST PLAYBACK""#], home: .settings),
        .init("X2", "Reports", .both, scope: "D", default: "empty",
              keys: [("vivid.health.sentReportIDs", "Shared/Diagnostics/Health/AppHealthSendState.swift")],
              touch: ["DiagnosticsReportDetailView(report:"], appleTV: [#"TVDiagnosticsSettingsPane.swift::"REPORTS""#], home: .settings),
        .init("X3", "Note and send", .both, scope: "Session", default: "empty note",
              keys: [],
              touch: [#""What happened? (optional)""#], appleTV: [#"TVSettingsInlineField(title: "What happened?""#], home: .settings),
        .init("X4", "Send one, Mail, Share", .touch, scope: "Session", default: "no export",
              keys: [],
              touch: [#""Send with Mail""#], appleTV: [], home: .settings),
        .init("X5", "Show QR Code", .appleTV, scope: "Session", default: "none",
              keys: [],
              touch: [], appleTV: [#""Show QR Code""#], home: .settings),
        .init("X6", "Delete All Reports", .both, scope: "D", default: "no deletion",
              keys: [],
              touch: [#"DiagnosticsSettingsView.swift::"Delete All Reports""#], appleTV: [#"TVDiagnosticsSettingsPane.swift::"Delete All Reports""#], home: .settings),
        .init("B1", "Version, build, source", .both, scope: "Bundle", default: "installed build",
              keys: [],
              touch: ["private var brand"], appleTV: ["private var brand"], home: .settings),
        .init("B2", "Open Source Licences", .both, scope: "Bundle", default: "bundled",
              keys: [],
              touch: [#""Open Source Licences""#], appleTV: [#"TVSettingsPageHeader(title: "Open Source Licences")"#], home: .settings),
        .init("B3", "Acknowledgements", .both, scope: "Bundle", default: "bundled",
              keys: [],
              touch: [#"Text("Acknowledgements").font(.largeTitle.bold())"#], appleTV: [#"Text("Acknowledgements").font(.tvSettings(42, weight: .bold))"#], home: .settings),
        .init("B4", "Privacy Policy", .both, scope: "Bundle", default: "bundled",
              keys: [],
              touch: ["PhoneVividPrivacyView()"], appleTV: ["TVPrivacyPolicyPage()"], home: .settings),
        .init("B5", "Contact", .both, scope: "Session", default: "blank message",
              keys: [],
              touch: ["VividAbout.email"], appleTV: ["VividAbout.email"], home: .settings),
        .init("B6", "Website", .touch, scope: "Bundle", default: "bundled",
              keys: [],
              touch: ["VividAbout.website"], appleTV: [], home: .settings),
    ]
}
