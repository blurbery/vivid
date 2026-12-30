#if os(tvOS)
import SwiftUI

extension TVSettingsView {
    /// Settings > Playback on Apple TV.
    struct PlaybackPane: View {
        let model: TVSettingsViewModel
        let focus: FocusState<Focus?>.Binding
        @State private var player = PlayerSettings.shared

        /// The menu entry for a stored quality Settings doesn't offer.
        private static let storedQualityID = "vivid.quality.stored"

        private var qualityOptions: [MenuOption] {
            let presets = VividQualityPresets.selectable.map {
                MenuOption(id: $0.id, label: $0.menuLabel, detail: $0.description)
            }
            guard model.qualityPresetID == nil else { return presets }
            return [MenuOption(id: Self.storedQualityID, label: model.qualityLabel)] + presets
        }

        private var audioOptions: [MenuOption] {
            [MenuOption(id: "", label: String(localized: "No preference"))]
                + model.audioLanguageOptions.map { MenuOption(id: $0.code, label: $0.label) }
        }

        private static var boostOptions: [MenuOption] {
            VividAudioEnhancement.boostLevels.map { MenuOption(id: String($0), label: String(localized: "\($0)%")) }
        }

        private var themeVolumeOptions: [MenuOption] {
            let saved = model.themeMusicVolumePercent
            var levels = Array(stride(from: 5, through: 100, by: 5))
            if !levels.contains(saved) { levels.insert(saved, at: 0) }
            return levels.map { MenuOption(id: String($0), label: String(localized: "\($0)%")) }
        }

        private static var nextUpOptions: [MenuOption] {
            [
                MenuOption(id: "0", label: String(localized: "At end")),
                MenuOption(id: "10", label: String(localized: "10 seconds before end")),
                MenuOption(id: "30", label: String(localized: "30 seconds before end")),
                MenuOption(id: "60", label: String(localized: "1 minute before end")),
                MenuOption(id: "120", label: String(localized: "2 minutes before end")),
            ]
        }

        private static var stillWatchingOptions: [MenuOption] {
            PlayerSettings.stillWatchingChoices.map { MenuOption(id: String($0), label: StillWatchingCopy.label($0)) }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
                TVSettingsSectionHeader("STREAMING")
                TVSettingsGroup {
                    ChoiceRow(title: "Quality", detail: "Preferred playback resolution and bitrate.",
                              value: model.qualityLabel, options: qualityOptions,
                              selection: model.qualityPresetID ?? Self.storedQualityID, storedOnly: Self.storedQualityID) { id in
                        guard id != Self.storedQualityID else { return }
                        model.qualityPresetID = id
                        Task { model.selectQuality(id) }
                    }
                    .accessibilityCustomContent("Buffer Ahead", "Automatic")
                    .focused(focus, equals: .top)
                    if CinemaIntroPolicy.isOffered {
                        TVSettingsToggleRow(
                            title: "Cinema Intros", isOn: player.cinemaIntrosEnabled,
                            detail: "Play your server’s trailers and pre-rolls before a movie you start from the beginning."
                        ) {
                            player.cinemaIntrosEnabled.toggle()
                        }
                    }
                }
                TVSettingsFooter(TVSettingsScope.footer(String(localized: "Vivid manages buffering automatically."), TVSettingsScope.profile))
                if model.offersDirectConnections {
                    TVSettingsSectionHeader("CONNECTION")
                    TVSettingsGroup {
                        TVSettingsToggleRow(
                            title: "Direct Connections", isOn: model.directConnectionsEnabled,
                            detail: "Play over a direct connection when your Silo server allows it. Turn off to always use the normal connection."
                        ) {
                            let enabled = !model.directConnectionsEnabled
                            model.directConnectionsEnabled = enabled
                            Task { model.setDirectConnectionsEnabled(enabled) }
                        }
                    }
                    TVSettingsFooter(TVSettingsScope.device)
                }
                TVSettingsSectionHeader("AUDIO")
                TVSettingsGroup {
                    ChoiceRow(title: "Audio Language", detail: "The language Vivid picks first when a title has several audio tracks.",
                              value: TVSettingsView.optionLabel(audioOptions, model.audioLanguage),
                              options: audioOptions, selection: model.audioLanguage) { code in
                        model.audioLanguage = code
                        Task { model.setAudioLanguage(code) }
                    }
                    .focused(focus, equals: .audioLanguage)
                    TVSettingsToggleRow(title: "Volume Boost", isOn: model.volumeBoostEnabled,
                                        detail: "Play louder than Vivid’s standard volume.") {
                        let enabled = !model.volumeBoostEnabled
                        model.volumeBoostEnabled = enabled
                    }
                    ChoiceRow(title: "Boost Level", detail: "How much louder Volume Boost makes audio.",
                              value: TVSettingsView.optionLabel(Self.boostOptions, String(model.volumeBoostPercent)),
                              options: Self.boostOptions, selection: String(model.volumeBoostPercent)) { id in
                        guard let level = Int(id) else { return }
                        model.volumeBoostPercent = level
                    }
                    .tvSettingsEnabled(model.volumeBoostEnabled)
                    .focused(focus, equals: .boostLevel)
                    TVSettingsToggleRow(title: "Enhanced Dialogue", isOn: model.enhancedDialogueEnabled,
                                        detail: "Lower music and effects so voices are easier to hear.") {
                        let enabled = !model.enhancedDialogueEnabled
                        model.enhancedDialogueEnabled = enabled
                    }
                    if model.nightModeAvailable {
                        TVSettingsToggleRow(title: "Night Mode", isOn: model.nightModeEnabled,
                                            detail: "Turn loud sounds down and quiet sounds up.") {
                            let enabled = !model.nightModeEnabled
                            model.nightModeEnabled = enabled
                        }
                    }
                }
                TVSettingsFooter(TVSettingsScope.footer(AudioSettingsCopy.footer(player.audioCapabilities), TVSettingsScope.profile))
                TVSettingsSectionHeader("THEME MUSIC")
                themeMusicGroup
                TVSettingsFooter(TVSettingsScope.footer(String(localized: "Theme songs come from your server and stop when a video starts."), TVSettingsScope.profile))
                TVSettingsSectionHeader("EPISODES")
                episodesGroup
                TVSettingsFooter(TVSettingsScope.footer(
                    TVSettingsScope.profile, String(localized: "Hide Episode Spoilers and its options sync through iCloud.")
                ))
                TVSettingsSectionHeader("SKIP TIMES")
                TVSettingsGroup {
                    TVSettingsToggleRow(title: "Intro & Credit Skipper", isOn: player.introDBEnabled,
                                        detail: "Look up skip timestamps on TheIntroDB and IntroDB. When it’s off, only your server’s own markers are used.") {
                        player.introDBEnabled.toggle()
                    }
                }
                TVSettingsFooter(TVSettingsScope.device)
            }
        }

        private var themeMusicGroup: some View {
            TVSettingsGroup {
                TVSettingsToggleRow(title: "Play Theme Music", isOn: model.themeMusicEnabled,
                                    detail: "Play a title’s theme song quietly while its page is open.") {
                    let enabled = !model.themeMusicEnabled
                    model.themeMusicEnabled = enabled
                    Task { model.setThemeMusicEnabled(enabled) }
                }
                let saved = model.themeMusicVolumePercent
                ChoiceRow(title: "Volume", detail: "How loud theme music plays.",
                          value: String(localized: "\(saved)%"),
                          options: themeVolumeOptions, selection: String(saved),
                          storedOnly: saved.isMultiple(of: 5) ? nil : String(saved)) { id in
                    guard let percent = Int(id) else { return }
                    model.themeMusicVolumePercent = percent
                    Task { model.setThemeMusicVolumePercent(percent) }
                }
                .tvSettingsEnabled(model.themeMusicEnabled)
                .focused(focus, equals: .themeMusicVolume)
            }
        }

        private var episodesGroup: some View {
            TVSettingsGroup {
                TVSettingsToggleRow(title: "Auto-Play Next Episode", isOn: model.autoPlayNextEpisode,
                                    detail: "Start the next episode when one finishes.") {
                    let enabled = !model.autoPlayNextEpisode
                    model.autoPlayNextEpisode = enabled
                    Task { model.setAutoPlayNextEpisode(enabled) }
                }
                ChoiceRow(title: "Still Watching",
                          detail: "Next Up waits for you after this many episodes play in a row without a press or touch.",
                          value: StillWatchingCopy.label(model.stillWatchingEpisodes),
                          options: Self.stillWatchingOptions, selection: String(model.stillWatchingEpisodes)) { id in
                    guard let episodes = Int(id) else { return }
                    model.stillWatchingEpisodes = episodes
                }
                .tvSettingsEnabled(model.autoPlayNextEpisode)
                ChoiceRow(title: "Show Next Up", detail: "When the next episode card appears.",
                          value: TVSettingsView.optionLabel(Self.nextUpOptions, String(model.nextUpPromptSeconds)),
                          options: Self.nextUpOptions, selection: String(model.nextUpPromptSeconds)) { id in
                    guard let seconds = Int(id) else { return }
                    model.nextUpPromptSeconds = seconds
                    Task { model.setNextUpPromptSeconds(seconds) }
                }
                .focused(focus, equals: .showNextUp)
                TVSettingsToggleRow(title: "Auto-Skip Intros", isOn: model.autoSkipIntro,
                                    detail: "Automatically skip intros when timestamps are available.") {
                    let enabled = !model.autoSkipIntro
                    model.autoSkipIntro = enabled
                    Task { model.setAutoSkipIntro(enabled) }
                }
                TVSettingsToggleRow(title: "Auto-Skip Recaps", isOn: model.autoSkipRecap,
                                    detail: "Automatically skip recaps when timestamps are available.") {
                    model.autoSkipRecap.toggle()
                }
                TVSettingsToggleRow(title: "Auto-Skip Credits", isOn: model.autoSkipCredits,
                                    detail: "Automatically skip credits when timestamps are available.") {
                    let enabled = !model.autoSkipCredits
                    model.autoSkipCredits = enabled
                    Task { model.setAutoSkipCredits(enabled) }
                }
                ChoiceRow(title: "Hide Episode Spoilers", detail: player.episodeSpoilerScope.explanation,
                          value: player.episodeSpoilerScope.label,
                          options: EpisodeSpoilerScope.allCases.map { MenuOption(id: String($0.rawValue), label: $0.label) },
                          selection: String(player.episodeSpoilerScope.rawValue)) { id in
                    player.episodeSpoilerScope = Int(id).flatMap(EpisodeSpoilerScope.init(rawValue:)) ?? .off
                }
                ChoiceRow(title: "What to Hide", detail: "Choose what is hidden on a covered episode.",
                          value: player.episodeSpoilerContent.label,
                          options: EpisodeSpoilerContent.allCases.map { MenuOption(id: $0.rawValue, label: $0.label) },
                          selection: player.episodeSpoilerContent.rawValue) { id in
                    player.episodeSpoilerContent = EpisodeSpoilerContent(rawValue: id) ?? .imagesAndDescriptions
                }
                .tvSettingsEnabled(player.hideFutureEpisodeSpoilers)
                TVSettingsToggleRow(title: "Hide Episode Titles Too", isOn: player.hideFutureEpisodeTitles,
                                    detail: "Show only the episode number in episode lists and Calendar.") {
                    player.hideFutureEpisodeTitles.toggle()
                }
                .tvSettingsEnabled(player.hideFutureEpisodeSpoilers)
                TVSettingsToggleRow(title: "Hide on Home Too", isOn: player.hideEpisodeSpoilersOnHome,
                                    detail: "With All Unwatched, also covers episodes on Home. Series artwork stays as it is.") {
                    player.hideEpisodeSpoilersOnHome.toggle()
                }
                .tvSettingsEnabled(player.episodeSpoilerScope == .allUnwatched)
            }
        }
    }

    /// Settings > Subtitles on Apple TV.
    struct SubtitlesPane: View {
        let model: TVSettingsViewModel
        let focus: FocusState<Focus?>.Binding
        @State private var entryFocus: Focus
        @State private var showsAppearance = false

        init(model: TVSettingsViewModel, focus: FocusState<Focus?>.Binding) {
            self.model = model
            self.focus = focus
            // The category remembers one of these two entry IDs. Keep the
            // chosen ID stable when the switch itself changes.
            _entryFocus = State(initialValue: model.followsDeviceCaptions ? .useDeviceSettings : .top)
        }

        private var followsDevice: Bool { model.followsDeviceCaptions }

        private var appearanceLabel: Text {
            if followsDevice { return Text("Device") }
            return model.usesCustomSubtitleAppearance ? Text("Custom") : Text("Default")
        }

        private var languageOptions: [MenuOption] {
            [MenuOption(id: PlaybackPrefSentinel.none, label: String(localized: "No preference"))]
                + model.subtitleLanguageOptions.map { MenuOption(id: $0.code, label: $0.label) }
        }

        private var backupOptions: [MenuOption] {
            [MenuOption(id: PlaybackPrefSentinel.none, label: String(localized: "None"))]
                + model.backupLanguageOptions.map { MenuOption(id: $0.code, label: $0.label) }
        }

        private static var modeOptions: [MenuOption] {
            SubtitleMode.allCases.map { MenuOption(id: $0.rawValue, label: $0.displayLabel) }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
                TVSettingsGroup {
                    TVSettingsToggleRow(title: "Use Device Settings", isOn: followsDevice,
                                        detail: "Follow the subtitle language and style set in Accessibility on this device.") {
                        let follows = !followsDevice
                        model.followsDeviceCaptions = follows
                        Task { model.setFollowsDeviceCaptions(follows) }
                    }
                    .focused(focus, equals: entryFocus)
                }
                TVSettingsSectionHeader("LANGUAGE")
                TVSettingsGroup {
                    ChoiceRow(title: "Language", detail: "The language Vivid picks first for subtitles.",
                              value: TVSettingsView.optionLabel(languageOptions, model.editorSubtitleLanguage),
                              options: languageOptions, selection: model.editorSubtitleLanguage) { model.editorSubtitleLanguage = $0 }
                        .tvSettingsEnabled(!followsDevice)
                    ChoiceRow(title: "Backup Language", detail: "Used when a title has no subtitles in your first language.",
                              value: TVSettingsView.optionLabel(backupOptions, model.subtitleBackupLanguage),
                              options: backupOptions, selection: model.subtitleBackupLanguage) { model.subtitleBackupLanguage = $0 }
                        .tvSettingsEnabled(!followsDevice && model.backupApplies)
                        .focused(focus, equals: .backupLanguage)
                    ChoiceRow(title: "Show Subtitles", detail: "Auto shows subtitles when the audio isn’t in your language.",
                              value: TVSettingsView.optionLabel(Self.modeOptions, model.subtitleMode),
                              options: Self.modeOptions, selection: model.subtitleMode) { model.subtitleMode = $0 }
                        .tvSettingsEnabled(!followsDevice)
                        .focused(focus, equals: .behavior)
                    TVSettingsToggleRow(title: "Show Forced Subtitles", isOn: model.showsForcedSubtitles,
                                        detail: "Subtitles for foreign-language lines and signs.") {
                        model.showsForcedSubtitles.toggle()
                    }
                    .tvSettingsEnabled(!followsDevice && model.subtitleMode != SubtitleMode.off.rawValue)
                    TVSettingsToggleRow(title: "Prefer SDH", isOn: model.prefersSDHSubtitles,
                                        detail: "Choose subtitles that also describe sounds when a title has them.") {
                        model.prefersSDHSubtitles.toggle()
                    }
                    .tvSettingsEnabled(!followsDevice)
                }
                TVSettingsFooter(TVSettingsScope.profile)
                TVSettingsGroup {
                    TVSettingsToggleRow(title: "Show Subtitles on Skip Back", isOn: model.replaysSubtitlesOnSkipBack,
                                        detail: "When subtitles are off, skipping back up to a minute shows them until playback returns to where you were.") {
                        model.replaysSubtitlesOnSkipBack.toggle()
                    }
                }
                .padding(.top, 20)
                TVSettingsSectionHeader("APPEARANCE")
                TVSettingsGroup {
                    Button { showsAppearance = true } label: {
                        TVSettingsValueLabel(title: Text("Appearance"), value: appearanceLabel, link: true)
                            .tvSettingsControl("Appearance", detail: "Font, size, colour, outline, background and position.")
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                }
                TVSettingsFooter(TVSettingsScope.profile)
            }
            .navigationDestination(isPresented: $showsAppearance) {
                SubtitleAppearancePage(model: model)
            }
        }
    }

    struct SubtitleAppearancePage: View {
        let model: TVSettingsViewModel
        @State private var asksToReset = false
        /// The sample shows the brightness whose row was used last, HDR's to begin with.
        @State private var previewedRange = SubtitleVideoRange.hdr
        @FocusState private var focus: Focus?
        private var followsDevice: Bool { model.followsDeviceCaptions }
        private var editsAppearance: Bool { model.usesCustomSubtitleAppearance && !followsDevice }
        private var appearance: SubtitleAppearance { model.subtitleAppearance }
        private var usesBox: Bool { appearance.backgroundStyle == .box }

        /// Every installed family, so it is read once.
        private static let fontFamilyOptions: [MenuOption] =
            SubtitleFontFamilyPreset.allCases.map { MenuOption(id: $0.rawValue, label: $0.label) }

        private static var fontSizeOptions: [MenuOption] {
            SubtitleFontSizePreset.allCases.map { MenuOption(id: $0.rawValue, label: $0.label) }
        }

        private static var fontColorOptions: [MenuOption] {
            SubtitleAppearance.fontColors.map { MenuOption(id: $0.hex.lowercased(), label: $0.label) }
        }

        private static var outlineColorOptions: [MenuOption] {
            SubtitleAppearance.outlineColors.map { MenuOption(id: $0.hex.lowercased(), label: $0.label) }
        }

        /// A colour saved by an older version may not be on the list, so it
        /// shows as its hex value, as in the player.
        private var outlineColorLabel: String {
            let hex = appearance.textOutlineColor
            return Self.outlineColorOptions.first { $0.id == hex.lowercased() }?.label ?? hex
        }

        private static var styleOptions: [MenuOption] {
            SubtitleBackgroundStylePreset.selectableCases.map { MenuOption(id: $0.rawValue, label: $0.label) }
        }

        private static var opacityOptions: [MenuOption] {
            stride(from: 0, through: 100, by: 5).map { MenuOption(id: String($0), label: String(localized: "\($0)%")) }
        }

        private static var backgroundColorOptions: [MenuOption] {
            SubtitleAppearance.backgroundColors.map { MenuOption(id: $0.hex.lowercased(), label: $0.label) }
        }

        private static var positionOptions: [MenuOption] {
            SubtitlePositionPreset.allCases.map { MenuOption(id: $0.rawValue, label: $0.label) }
        }

        private static var brightnessOptions: [MenuOption] {
            SubtitleAppearance.brightnessLevels.map {
                MenuOption(id: String($0), label: SubtitleAppearance.brightnessLabel($0))
            }
        }

        var body: some View {
            // The preview is drawn by Settings' shared pane, so it stays
            // put as this page opens and closes; the page keeps its place.
            HStack(spacing: 89) {
                Color.clear.frame(width: 640, height: 1)
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
                        TVSettingsPageHeader(title: "Appearance")
                        TVSettingsGroup {
                            TVSettingsToggleRow(title: "Custom Appearance", isOn: model.usesCustomSubtitleAppearance,
                                                detail: "Use your own subtitle style.") {
                                let custom = !model.usesCustomSubtitleAppearance
                                model.usesCustomSubtitleAppearance = custom
                                Task { await model.setUsesCustomSubtitleAppearance(custom) }
                            }
                            .tvSettingsEnabled(!followsDevice)
                        }
                        // Above the custom rows: with Use Device Settings on they're all
                        // disabled, and focus can't start on a row that's off screen.
                        brightnessGroup.padding(.top, 20)
                        TVSettingsSectionHeader("TEXT")
                        textGroup
                        if editsAppearance && appearance.isLowLegibilityRisk {
                            TVSettingsFooter("Low contrast: dark text without a box or outline can be hard to read.")
                        }
                        TVSettingsSectionHeader("BACKGROUND")
                        backgroundGroup
                        TVSettingsSectionHeader("POSITION")
                        positionGroup
                        TVSettingsFooter(TVSettingsScope.profile)
                        TVSettingsGroup {
                            Button { asksToReset = true } label: {
                                Text("Reset Custom Appearance")
                                    .font(.tvSettings(26, weight: .medium))
                                    .frame(maxWidth: .infinity)
                                    .tvSettingsControl("Reset Custom Appearance", detail: "Put your subtitle style back to its defaults.")
                            }
                            .buttonStyle(TVSettingsPaneRowStyle(isDestructive: true))
                            .tvSettingsEnabled(editsAppearance)
                        }
                        .padding(.top, 20)
                    }
                    .padding(.bottom, 260)
                }
                .frame(width: TVSettingsLayout.contentWidth)
                .padding(.top, 150)
            }
            .environment(\.tvSettingsHasPane, true)
            .ignoresSafeArea()
            .tvSettingsPageSurface()
            // The pane shows this page's live preview while the page is in
            // view, and drops it as soon as the page starts to leave.
            .tvSettingsPaneHost(override: .init(picture: preview))
            .tvSystemAlert("Reset Custom Appearance?", isPresented: $asksToReset,
                           message: "This restores all custom subtitle appearance options to their defaults.",
                           buttons: [
                               .destructive("Reset") { Task { await model.resetCustomAppearance() } },
                               .cancel("Cancel"),
                           ])
        }

        /// The style being edited, which the shared pane shows.
        private var preview: TVSettingsPanePictureKind {
            var sample = model.effectiveSubtitleAppearance
            sample.hdrBrightness = sample.brightness(for: previewedRange)
            return .film(.subtitles(sample, note: previewNote))
        }

        private var previewNote: String? {
            if followsDevice { return String(localized: "Device settings") }
            if model.subtitleMode == SubtitleMode.off.rawValue { return String(localized: "Subtitles off") }
            if editsAppearance && appearance.isLowLegibilityRisk { return String(localized: "Low contrast") }
            return nil
        }

        private var textGroup: some View {
            TVSettingsGroup {
                ChoiceRow(title: "Font", detail: "Subtitle font.", value: appearance.fontFamily.label,
                          options: Self.fontFamilyOptions, selection: appearance.fontFamily.rawValue) { id in
                    guard let font = SubtitleFontFamilyPreset(rawValue: id) else { return }
                    save { $0.fontFamily = font }
                }
                .focused($focus, equals: .fontFamily)
                ChoiceRow(title: "Size", detail: "Subtitle text size.",
                          value: TVSettingsView.optionLabel(Self.fontSizeOptions, appearance.fontSize.rawValue),
                          options: Self.fontSizeOptions, selection: appearance.fontSize.rawValue) { id in
                    guard let size = SubtitleFontSizePreset(rawValue: id) else { return }
                    save { $0.fontSize = size }
                }
                .focused($focus, equals: .fontSize)
                ChoiceRow(title: "Colour", detail: "Subtitle text colour.",
                          value: TVSettingsView.optionLabel(Self.fontColorOptions, appearance.fontColor.lowercased()),
                          options: Self.fontColorOptions, selection: appearance.fontColor.lowercased()) { hex in
                    save { $0.fontColor = hex }
                }
                .focused($focus, equals: .fontColor)
                TVSettingsToggleRow(title: "Outline", isOn: appearance.textOutline,
                                    detail: "An edge around the letters, so they stand out without a box.") {
                    save { $0.textOutline.toggle() }
                }
                .focused($focus, equals: .textOutline)
                ChoiceRow(title: "Outline Colour", detail: "The outline colour, used while Outline is on.",
                          value: appearance.textOutline ? outlineColorLabel : "–",
                          options: Self.outlineColorOptions, selection: appearance.textOutlineColor.lowercased()) { hex in
                    save { $0.textOutlineColor = hex }
                }
                .focused($focus, equals: .textOutlineColor)
                // The group already dims every row while Custom Appearance is off.
                .tvSettingsEnabled(appearance.textOutline || !editsAppearance)
            }
            .tvSettingsEnabled(editsAppearance)
        }

        private var backgroundGroup: some View {
            TVSettingsGroup {
                ChoiceRow(title: "Style", detail: "A box behind the text, a shadow, or neither.",
                          value: TVSettingsView.optionLabel(Self.styleOptions, appearance.backgroundStyle.rawValue),
                          options: Self.styleOptions, selection: appearance.backgroundStyle.rawValue) { id in
                    guard let style = SubtitleBackgroundStylePreset(rawValue: id) else { return }
                    save {
                        $0.backgroundStyle = style
                        if style == .box && $0.backgroundOpacity == 0 {
                            $0.backgroundOpacity = SubtitleAppearance.default.backgroundOpacity
                        }
                    }
                }
                .focused($focus, equals: .backgroundStyle)
                ChoiceRow(title: "Opacity", detail: "How solid the box is. Choosing a value above 0% turns the box on.",
                          value: usesBox ? String(localized: "\(appearance.backgroundOpacity)%") : "–",
                          options: Self.opacityOptions, selection: String(appearance.backgroundOpacity)) { id in
                    guard let opacity = Int(id) else { return }
                    save {
                        $0.backgroundOpacity = opacity
                        if opacity > 0 { $0.backgroundStyle = .box }
                    }
                }
                .focused($focus, equals: .backgroundOpacity)
                ChoiceRow(title: "Colour", detail: "The box colour. Choosing one turns the box on.",
                          value: usesBox ? TVSettingsView.optionLabel(Self.backgroundColorOptions, appearance.backgroundColor.lowercased()) : "–",
                          options: Self.backgroundColorOptions, selection: appearance.backgroundColor.lowercased()) { hex in
                    save {
                        $0.backgroundColor = hex
                        $0.backgroundStyle = .box
                        if $0.backgroundOpacity == 0 {
                            $0.backgroundOpacity = SubtitleAppearance.default.backgroundOpacity
                        }
                    }
                }
                .focused($focus, equals: .backgroundColor)
            }
            .tvSettingsEnabled(editsAppearance)
        }

        private var positionGroup: some View {
            TVSettingsGroup {
                ChoiceRow(title: "Position", detail: "Where subtitles sit on the picture.",
                          value: TVSettingsView.optionLabel(Self.positionOptions, appearance.position.rawValue),
                          options: Self.positionOptions, selection: appearance.position.rawValue) { id in
                    guard let position = SubtitlePositionPreset(rawValue: id) else { return }
                    save { $0.position = position }
                }
                .focused($focus, equals: .position)
            }
            .tvSettingsEnabled(editsAppearance)
        }

        /// These follow the screen, not the style, so they also apply to the
        /// default appearance and the device's.
        private var brightnessGroup: some View {
            TVSettingsGroup {
                brightnessRow("SDR Brightness", detail: "Dims subtitles while SDR video plays.",
                              \.subtitleSDRBrightness, focus: .sdrBrightness)
                brightnessRow("HDR Brightness", detail: "Dims subtitles while HDR video plays.",
                              \.subtitleHDRBrightness, focus: .hdrBrightness)
                brightnessRow("Dolby Vision Brightness", detail: "Dims subtitles while Dolby Vision video plays.",
                              \.subtitleDolbyVisionBrightness, focus: .dolbyVisionBrightness)
            }
            .onChange(of: focus) { _, row in
                switch row {
                case .sdrBrightness: previewedRange = .sdr
                case .hdrBrightness: previewedRange = .hdr
                case .dolbyVisionBrightness: previewedRange = .dolbyVision
                default: break
                }
            }
        }

        private func brightnessRow(_ title: LocalizedStringResource, detail: LocalizedStringResource,
                                   _ value: ReferenceWritableKeyPath<TVSettingsViewModel, Int>, focus row: Focus) -> some View {
            ChoiceRow(title: title, detail: detail, value: SubtitleAppearance.brightnessLabel(model[keyPath: value]),
                      options: Self.brightnessOptions, selection: String(model[keyPath: value])) { id in
                guard let level = Int(id) else { return }
                model[keyPath: value] = level
            }
            .focused($focus, equals: row)
        }

        /// Saves a copy of the appearance with one change. A choice equal to
        /// the current value is saved again.
        private func save(_ edit: (inout SubtitleAppearance) -> Void) {
            var updated = appearance
            edit(&updated)
            model.subtitleAppearance = updated
            Task { await model.setSubtitleAppearance(updated) }
        }
    }
}
#endif
