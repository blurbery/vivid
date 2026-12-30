import SwiftUI

/// The Audio section's footer in Settings > Playback, on iPhone, iPad and
/// Apple TV. It names only what the linked engine can do: Night Mode needs
/// its compressor, and with its limiter a boosted peak no longer distorts.
enum AudioSettingsCopy {
    static func footer(_ capabilities: LucidAudioCapabilities) -> String {
        var sentences = [
            String(localized: "Changes apply straight away, including to a video that’s playing."),
            capabilities.compressor
                ? String(localized: "While Volume Boost, Enhanced Dialogue or Night Mode is on, Dolby Atmos plays as standard surround sound.")
                : String(localized: "While Volume Boost or Enhanced Dialogue is on, Dolby Atmos plays as standard surround sound."),
        ]
        if !capabilities.limiter {
            sentences.append(String(localized: "The loudest moments can distort at higher boost levels."))
        }
        return sentences.joined(separator: " ")
    }
}

/// The Still Watching choices, worded alike on iPhone, iPad and Apple TV.
enum StillWatchingCopy {
    static func label(_ episodes: Int) -> String {
        episodes == 0 ? String(localized: "Off") : String(localized: "\(episodes) episodes")
    }
}

/// Reads and choices shared by the iPhone, iPad and Apple TV settings
/// models. Everything is stored by `PlayerSettings`; nothing here keeps a
/// value of its own.
private enum PlaybackChoices {
    static var settings: PlayerSettings { .shared }

    /// The stored preset's id, when it's one Settings offers.
    static func selectablePresetID(_ settings: PlayerSettings) -> String? {
        guard let id = settings.currentQualityPreset?.id else { return nil }
        return VividQualityPresets.selectable.contains { $0.id == id } ? id : nil
    }

    static func audioOptions(current: String) -> [PlaybackLanguageOption] {
        PlaybackLanguageOption.options(for: .playbackAudioLanguage, currentValue: current, runtimeValues: [])
    }

    static func subtitleOptions(current: String) -> [PlaybackLanguageOption] {
        PlaybackLanguageOption.options(for: .playbackSubtitleLanguage, currentValue: current, runtimeValues: [])
    }

    /// Subtitle languages for the backup, without the main language.
    static func backupOptions() -> [PlaybackLanguageOption] {
        let language = settings.preferredSubtitleLanguage
        return subtitleOptions(current: settings.preferredSubtitleBackupLanguage)
            .filter { !SubtitleAutoResolver.languagesMatch($0.code, language) }
    }

    static var backupApplies: Bool {
        settings.preferredSubtitleLanguage != PlaybackPrefSentinel.none
            && settings.preferredSubtitleMode != SubtitleMode.off.rawValue
    }

    /// Stores the subtitle language, and drops a backup that's now the same
    /// language.
    static func setSubtitleLanguage(_ value: String) {
        settings.preferredSubtitleLanguage = value
        if SubtitleAutoResolver.languagesMatch(settings.preferredSubtitleBackupLanguage, value) {
            settings.preferredSubtitleBackupLanguage = PlaybackPrefSentinel.none
        }
    }
}

#if os(iOS)
/// The values the iPhone and iPad Playback and Subtitles pages show, and
/// the changes they make.
@MainActor @Observable
final class SettingsViewModel {
    var qualityPresetID: String?
    var qualityLabel: String
    var audioLanguage: String
    var autoPlayNextEpisode: Bool
    var nextUpPromptSeconds: Int
    var autoSkipIntro: Bool
    var autoSkipCredits: Bool
    var backgroundPlaybackEnabled: Bool
    // The audio switches read `PlayerSettings` itself rather than a copy:
    // the player's Audio controls change them too, while this page may be
    // open behind Picture in Picture or kept mounted in its tab.
    var volumeBoostEnabled: Bool {
        get { PlayerSettings.shared.volumeBoostEnabled }
        set { PlayerSettings.shared.setVolumeBoostEnabled(newValue) }
    }
    var volumeBoostPercent: Int {
        get { PlayerSettings.shared.volumeBoostPercent }
        set { PlayerSettings.shared.setVolumeBoostPercent(newValue) }
    }
    var enhancedDialogueEnabled: Bool {
        get { PlayerSettings.shared.enhancedDialogueEnabled }
        set { PlayerSettings.shared.setEnhancedDialogueEnabled(newValue) }
    }
    var nightModeEnabled: Bool {
        get { PlayerSettings.shared.nightModeEnabled }
        set { PlayerSettings.shared.setNightModeEnabled(newValue) }
    }
    /// Whether the linked engine can apply Night Mode; its row is left out when it can't.
    var nightModeAvailable: Bool { PlayerSettings.shared.nightModeAvailable }
    var themeMusicEnabled: Bool
    var themeMusicVolumePercent: Int
    /// Silo's direct connections: the switch itself. See `SiloDirectFeature`.
    var directConnectionsEnabled: Bool
    var subtitleAppearance: SubtitleAppearance
    var usesCustomSubtitleAppearance: Bool
    var followsDeviceCaptions: Bool

    init() {
        let settings = PlayerSettings.shared
        qualityPresetID = PlaybackChoices.selectablePresetID(settings)
        qualityLabel = settings.preferredQualityLabel
        audioLanguage = settings.audioLanguage
        autoPlayNextEpisode = settings.autoPlayNextEpisode
        nextUpPromptSeconds = settings.nextUpPromptSeconds
        autoSkipIntro = settings.autoSkipIntro
        autoSkipCredits = settings.autoSkipCredits
        backgroundPlaybackEnabled = settings.backgroundPlaybackEnabled
        themeMusicEnabled = settings.themeMusicEnabled
        themeMusicVolumePercent = settings.themeMusicVolumePercent
        directConnectionsEnabled = SiloDirectFeature.isEnabled
        subtitleAppearance = settings.subtitleAppearance
        usesCustomSubtitleAppearance = settings.subtitleUsesDeviceAppearanceOverride
        followsDeviceCaptions = settings.subtitleMatchesSystemAppearance
    }

    private var settings: PlayerSettings { .shared }

    // MARK: Read live

    var effectiveSubtitleAppearance: SubtitleAppearance { settings.effectiveSubtitleAppearance }

    var editorSubtitleLanguage: String {
        get { settings.preferredSubtitleLanguage }
        set { PlaybackChoices.setSubtitleLanguage(newValue) }
    }

    var subtitleBackupLanguage: String {
        get { settings.preferredSubtitleBackupLanguage }
        set { settings.preferredSubtitleBackupLanguage = newValue }
    }

    var subtitleMode: String {
        get { settings.preferredSubtitleMode }
        set { settings.preferredSubtitleMode = newValue }
    }

    var showsForcedSubtitles: Bool {
        get { settings.showForcedSubtitles }
        set { settings.showForcedSubtitles = newValue }
    }

    var prefersSDHSubtitles: Bool {
        get { settings.preferSDHSubtitles }
        set { settings.preferSDHSubtitles = newValue }
    }

    var autoSkipRecap: Bool {
        get { settings.autoSkipRecap }
        set { settings.setAutoSkipRecap(newValue) }
    }

    var stillWatchingEpisodes: Int {
        get { settings.stillWatchingEpisodes }
        set { settings.stillWatchingEpisodes = newValue }
    }

    var subtitleSDRBrightness: Int {
        get { settings.subtitleSDRBrightness }
        set { settings.subtitleSDRBrightness = newValue }
    }

    var subtitleHDRBrightness: Int {
        get { settings.subtitleHDRBrightness }
        set { settings.subtitleHDRBrightness = newValue }
    }

    var subtitleDolbyVisionBrightness: Int {
        get { settings.subtitleDolbyVisionBrightness }
        set { settings.subtitleDolbyVisionBrightness = newValue }
    }

    var replaysSubtitlesOnSkipBack: Bool {
        get { settings.replaySubtitlesOnSkipBack }
        set { settings.replaySubtitlesOnSkipBack = newValue }
    }

    var audioLanguageOptions: [PlaybackLanguageOption] { PlaybackChoices.audioOptions(current: audioLanguage) }
    var subtitleLanguageOptions: [PlaybackLanguageOption] { PlaybackChoices.subtitleOptions(current: editorSubtitleLanguage) }
    var backupLanguageOptions: [PlaybackLanguageOption] { PlaybackChoices.backupOptions() }
    var backupApplies: Bool { PlaybackChoices.backupApplies }

    var serverDisplayName: String {
        ServerRegistry.shared.activeServer?.displayName ?? String(localized: "Not configured")
    }

    /// The address this device uses for the active server, which can be one
    /// of its extra addresses.
    var serverAddress: String { ServerRegistry.shared.activeServerRoute }

    // MARK: Changes

    func load() async {
        await settings.reloadForCurrentProfile()
        readAll()
    }

    func selectQuality(_ id: String) {
        guard let preset = VividQualityPresets.preset(id: id) else { return }
        settings.setQualityPreset(preset)
        readQuality()
    }

    func setAudioLanguage(_ value: String) {
        settings.setAudioLanguage(value)
        audioLanguage = settings.audioLanguage
    }

    func setAutoPlayNextEpisode(_ value: Bool) {
        settings.setAutoPlayNextEpisode(value)
        autoPlayNextEpisode = settings.autoPlayNextEpisode
    }

    func setNextUpPromptSeconds(_ value: Int) {
        settings.setNextUpPromptSeconds(value)
        nextUpPromptSeconds = settings.nextUpPromptSeconds
    }

    func setAutoSkipIntro(_ value: Bool) {
        settings.setAutoSkipIntro(value)
        autoSkipIntro = settings.autoSkipIntro
    }

    func setAutoSkipCredits(_ value: Bool) {
        settings.setAutoSkipCredits(value)
        autoSkipCredits = settings.autoSkipCredits
    }

    func setBackgroundPlaybackEnabled(_ value: Bool) {
        settings.setBackgroundPlaybackEnabled(value)
        backgroundPlaybackEnabled = settings.backgroundPlaybackEnabled
    }

    func setThemeMusicEnabled(_ value: Bool) {
        settings.setThemeMusicEnabled(value)
        themeMusicEnabled = settings.themeMusicEnabled
    }

    func setThemeMusicVolumePercent(_ value: Int) {
        settings.setThemeMusicVolumePercent(value)
        themeMusicVolumePercent = settings.themeMusicVolumePercent
    }

    /// The Direct Connections row is offered only while the active server is
    /// Silo, the one provider that has them, and only in a build that
    /// carries the engine, since it does nothing without one.
    var offersDirectConnections: Bool { SiloDirectFeature.isOffered }

    func setDirectConnectionsEnabled(_ value: Bool) {
        SiloDirectFeature.setEnabled(value)
        directConnectionsEnabled = SiloDirectFeature.isEnabled
    }

    func setSubtitleAppearance(_ appearance: SubtitleAppearance) async {
        await settings.setSubtitleAppearance(appearance)
        subtitleAppearance = settings.subtitleAppearance
        usesCustomSubtitleAppearance = settings.subtitleUsesDeviceAppearanceOverride
        followsDeviceCaptions = settings.subtitleMatchesSystemAppearance
    }

    func setUsesCustomSubtitleAppearance(_ enabled: Bool) async {
        await settings.setSubtitleDeviceOverrideEnabled(enabled)
        subtitleAppearance = settings.subtitleAppearance
        usesCustomSubtitleAppearance = settings.subtitleUsesDeviceAppearanceOverride
    }

    func setFollowsDeviceCaptions(_ enabled: Bool) {
        settings.setSubtitleMatchesSystemAppearance(enabled)
        followsDeviceCaptions = settings.subtitleMatchesSystemAppearance
    }

    /// Restores this device and profile's playback defaults.
    func resetPlaybackSettings() async {
        await settings.resetAllDeviceSettings()
        // The reset names Speed, so the speeds remembered for series go too.
        if let profile = TVSavedAccountStore.shared.activeID {
            SeriesTrackPreferences.shared.clearSpeeds(profile: profile)
        }
        followsDeviceCaptions = settings.subtitleMatchesSystemAppearance
        readQuality()
        audioLanguage = settings.audioLanguage
        autoPlayNextEpisode = settings.autoPlayNextEpisode
        nextUpPromptSeconds = settings.nextUpPromptSeconds
        autoSkipIntro = settings.autoSkipIntro
        autoSkipCredits = settings.autoSkipCredits
        backgroundPlaybackEnabled = settings.backgroundPlaybackEnabled
        themeMusicEnabled = settings.themeMusicEnabled
        themeMusicVolumePercent = settings.themeMusicVolumePercent
        directConnectionsEnabled = SiloDirectFeature.isEnabled
        subtitleAppearance = settings.subtitleAppearance
        usesCustomSubtitleAppearance = settings.subtitleUsesDeviceAppearanceOverride
    }

    private func readQuality() {
        qualityPresetID = PlaybackChoices.selectablePresetID(settings)
        qualityLabel = settings.preferredQualityLabel
    }

    private func readAll() {
        readQuality()
        audioLanguage = settings.audioLanguage
        autoPlayNextEpisode = settings.autoPlayNextEpisode
        nextUpPromptSeconds = settings.nextUpPromptSeconds
        autoSkipIntro = settings.autoSkipIntro
        autoSkipCredits = settings.autoSkipCredits
        backgroundPlaybackEnabled = settings.backgroundPlaybackEnabled
        themeMusicEnabled = settings.themeMusicEnabled
        themeMusicVolumePercent = settings.themeMusicVolumePercent
        directConnectionsEnabled = SiloDirectFeature.isEnabled
        subtitleAppearance = settings.subtitleAppearance
        usesCustomSubtitleAppearance = settings.subtitleUsesDeviceAppearanceOverride
        followsDeviceCaptions = settings.subtitleMatchesSystemAppearance
    }
}
#endif

#if os(tvOS)
/// The values the Apple TV Playback and Subtitles panes show, and the
/// changes they make.
@MainActor @Observable
final class TVSettingsViewModel {
    var qualityPresetID: String?
    var qualityLabel: String
    var audioLanguage: String
    var autoPlayNextEpisode: Bool
    var nextUpPromptSeconds: Int
    var autoSkipIntro: Bool
    var autoSkipCredits: Bool
    // The audio switches read `PlayerSettings` itself rather than a copy:
    // the player's Audio controls change them too, while this page may be
    // open behind Picture in Picture or kept mounted in its tab.
    var volumeBoostEnabled: Bool {
        get { PlayerSettings.shared.volumeBoostEnabled }
        set { PlayerSettings.shared.setVolumeBoostEnabled(newValue) }
    }
    var volumeBoostPercent: Int {
        get { PlayerSettings.shared.volumeBoostPercent }
        set { PlayerSettings.shared.setVolumeBoostPercent(newValue) }
    }
    var enhancedDialogueEnabled: Bool {
        get { PlayerSettings.shared.enhancedDialogueEnabled }
        set { PlayerSettings.shared.setEnhancedDialogueEnabled(newValue) }
    }
    var nightModeEnabled: Bool {
        get { PlayerSettings.shared.nightModeEnabled }
        set { PlayerSettings.shared.setNightModeEnabled(newValue) }
    }
    /// Whether the linked engine can apply Night Mode; its row is left out when it can't.
    var nightModeAvailable: Bool { PlayerSettings.shared.nightModeAvailable }
    var themeMusicEnabled: Bool
    var themeMusicVolumePercent: Int
    /// Silo's direct connections: the switch itself. See `SiloDirectFeature`.
    var directConnectionsEnabled: Bool
    var subtitleAppearance: SubtitleAppearance
    var usesCustomSubtitleAppearance: Bool
    var followsDeviceCaptions: Bool

    init() {
        let settings = PlayerSettings.shared
        qualityPresetID = PlaybackChoices.selectablePresetID(settings)
        qualityLabel = settings.preferredQualityLabel
        audioLanguage = settings.audioLanguage
        autoPlayNextEpisode = settings.autoPlayNextEpisode
        nextUpPromptSeconds = settings.nextUpPromptSeconds
        autoSkipIntro = settings.autoSkipIntro
        autoSkipCredits = settings.autoSkipCredits
        themeMusicEnabled = settings.themeMusicEnabled
        themeMusicVolumePercent = settings.themeMusicVolumePercent
        directConnectionsEnabled = SiloDirectFeature.isEnabled
        subtitleAppearance = settings.subtitleAppearance
        usesCustomSubtitleAppearance = settings.subtitleUsesDeviceAppearanceOverride
        followsDeviceCaptions = settings.subtitleMatchesSystemAppearance
    }

    private var settings: PlayerSettings { .shared }

    // MARK: Read live

    var effectiveSubtitleAppearance: SubtitleAppearance { settings.effectiveSubtitleAppearance }

    var editorSubtitleLanguage: String {
        get { settings.preferredSubtitleLanguage }
        set { PlaybackChoices.setSubtitleLanguage(newValue) }
    }

    var subtitleBackupLanguage: String {
        get { settings.preferredSubtitleBackupLanguage }
        set { settings.preferredSubtitleBackupLanguage = newValue }
    }

    var subtitleMode: String {
        get { settings.preferredSubtitleMode }
        set { settings.preferredSubtitleMode = newValue }
    }

    var showsForcedSubtitles: Bool {
        get { settings.showForcedSubtitles }
        set { settings.showForcedSubtitles = newValue }
    }

    var prefersSDHSubtitles: Bool {
        get { settings.preferSDHSubtitles }
        set { settings.preferSDHSubtitles = newValue }
    }

    var autoSkipRecap: Bool {
        get { settings.autoSkipRecap }
        set { settings.setAutoSkipRecap(newValue) }
    }

    var stillWatchingEpisodes: Int {
        get { settings.stillWatchingEpisodes }
        set { settings.stillWatchingEpisodes = newValue }
    }

    var subtitleSDRBrightness: Int {
        get { settings.subtitleSDRBrightness }
        set { settings.subtitleSDRBrightness = newValue }
    }

    var subtitleHDRBrightness: Int {
        get { settings.subtitleHDRBrightness }
        set { settings.subtitleHDRBrightness = newValue }
    }

    var subtitleDolbyVisionBrightness: Int {
        get { settings.subtitleDolbyVisionBrightness }
        set { settings.subtitleDolbyVisionBrightness = newValue }
    }

    var replaysSubtitlesOnSkipBack: Bool {
        get { settings.replaySubtitlesOnSkipBack }
        set { settings.replaySubtitlesOnSkipBack = newValue }
    }

    var audioLanguageOptions: [PlaybackLanguageOption] { PlaybackChoices.audioOptions(current: audioLanguage) }
    var subtitleLanguageOptions: [PlaybackLanguageOption] { PlaybackChoices.subtitleOptions(current: editorSubtitleLanguage) }
    var backupLanguageOptions: [PlaybackLanguageOption] { PlaybackChoices.backupOptions() }
    var backupApplies: Bool { PlaybackChoices.backupApplies }

    var serverDisplayName: String { ServerRegistry.shared.activeServer?.displayName ?? "" }
    /// The address this device uses for the active server, which can be one
    /// of its extra addresses.
    var serverAddress: String { ServerRegistry.shared.activeServerRoute }

    // MARK: Changes

    func load() async {
        await settings.reloadForCurrentProfile()
        readAll()
    }

    func selectQuality(_ id: String) {
        guard let preset = VividQualityPresets.preset(id: id) else { return }
        settings.setQualityPreset(preset)
        readQuality()
    }

    func setAudioLanguage(_ value: String) {
        settings.setAudioLanguage(value)
        audioLanguage = settings.audioLanguage
    }

    func setAutoPlayNextEpisode(_ value: Bool) {
        settings.setAutoPlayNextEpisode(value)
        autoPlayNextEpisode = settings.autoPlayNextEpisode
    }

    func setNextUpPromptSeconds(_ value: Int) {
        settings.setNextUpPromptSeconds(value)
        nextUpPromptSeconds = settings.nextUpPromptSeconds
    }

    func setAutoSkipIntro(_ value: Bool) {
        settings.setAutoSkipIntro(value)
        autoSkipIntro = settings.autoSkipIntro
    }

    func setAutoSkipCredits(_ value: Bool) {
        settings.setAutoSkipCredits(value)
        autoSkipCredits = settings.autoSkipCredits
    }

    func setThemeMusicEnabled(_ value: Bool) {
        settings.setThemeMusicEnabled(value)
        themeMusicEnabled = settings.themeMusicEnabled
    }

    func setThemeMusicVolumePercent(_ value: Int) {
        settings.setThemeMusicVolumePercent(value)
        themeMusicVolumePercent = settings.themeMusicVolumePercent
    }

    /// The Direct Connections row is offered only while the active server is
    /// Silo, the one provider that has them, and only in a build that
    /// carries the engine, since it does nothing without one.
    var offersDirectConnections: Bool { SiloDirectFeature.isOffered }

    func setDirectConnectionsEnabled(_ value: Bool) {
        SiloDirectFeature.setEnabled(value)
        directConnectionsEnabled = SiloDirectFeature.isEnabled
    }

    func setSubtitleAppearance(_ appearance: SubtitleAppearance) async {
        await settings.setSubtitleAppearance(appearance)
        subtitleAppearance = settings.subtitleAppearance
        usesCustomSubtitleAppearance = settings.subtitleUsesDeviceAppearanceOverride
        followsDeviceCaptions = settings.subtitleMatchesSystemAppearance
    }

    func setUsesCustomSubtitleAppearance(_ enabled: Bool) async {
        await settings.setSubtitleDeviceOverrideEnabled(enabled)
        subtitleAppearance = settings.subtitleAppearance
        usesCustomSubtitleAppearance = settings.subtitleUsesDeviceAppearanceOverride
    }

    func setFollowsDeviceCaptions(_ enabled: Bool) {
        settings.setSubtitleMatchesSystemAppearance(enabled)
        followsDeviceCaptions = settings.subtitleMatchesSystemAppearance
    }

    /// Puts the custom appearance back to the defaults, which also turns
    /// custom appearance on and following the device off.
    func resetCustomAppearance() async {
        await setSubtitleAppearance(.default)
    }

    private func readQuality() {
        qualityPresetID = PlaybackChoices.selectablePresetID(settings)
        qualityLabel = settings.preferredQualityLabel
    }

    private func readAll() {
        readQuality()
        audioLanguage = settings.audioLanguage
        autoPlayNextEpisode = settings.autoPlayNextEpisode
        nextUpPromptSeconds = settings.nextUpPromptSeconds
        autoSkipIntro = settings.autoSkipIntro
        autoSkipCredits = settings.autoSkipCredits
        themeMusicEnabled = settings.themeMusicEnabled
        themeMusicVolumePercent = settings.themeMusicVolumePercent
        directConnectionsEnabled = SiloDirectFeature.isEnabled
        subtitleAppearance = settings.subtitleAppearance
        usesCustomSubtitleAppearance = settings.subtitleUsesDeviceAppearanceOverride
        followsDeviceCaptions = settings.subtitleMatchesSystemAppearance
    }
}
#endif

extension ServerRouteCoordinator.AddressChangeFailure {
    /// What Settings > Servers > Addresses says when an address couldn't be
    /// added, on iPhone, iPad and Apple TV.
    var displayMessage: String {
        switch self {
        case .invalid: String(localized: "Enter a valid server address.")
        case .alreadyAdded: String(localized: "This server already has that address.")
        case .otherServer: String(localized: "That address belongs to another saved server.")
        case .limitReached: String(localized: "A server can have up to five addresses.")
        case .unreachable: String(localized: "Couldn’t reach that address. Check it and try again while the server is reachable there.")
        case .differentServer: String(localized: "That address reaches a different server.")
        case .mainAddressUnreachable:
            String(localized: "Couldn’t reach the server’s main address to check that address is the same server. Try again while the main address is reachable.")
        case .notSaved: String(localized: "Couldn’t save the address. Please try again.")
        }
    }
}
