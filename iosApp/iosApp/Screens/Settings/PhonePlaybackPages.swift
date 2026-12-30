#if os(iOS)
import SwiftUI

extension SettingsView {
    /// Settings > Playback: quality, audio and episode behaviour for this
    /// device and profile.
    struct PlaybackPage: View {
        let model: SettingsViewModel
        @State private var player = PlayerSettings.shared
        /// The Theme Music volume while the slider is being dragged.
        @State private var themeVolumeDraft: Double?
        /// Which preview the film frame shows: the one for the control
        /// touched last.
        @State private var filmMode = FilmMode.quality
        @State private var showsReset = false

        private enum FilmMode { case quality, mobileData, audio, themeMusic, nextUp, skip, spoilers }

        private var film: SettingsFilmContent {
            switch filmMode {
            case .quality:
                return QualityPage.film(for: model)
            case .mobileData:
                return MobileDataPage.film(for: player, model: model)
            case .audio:
                return .audio(boostPercent: model.volumeBoostEnabled ? model.volumeBoostPercent : nil,
                              dialogue: model.enhancedDialogueEnabled,
                              night: model.nightModeAvailable && model.nightModeEnabled)
            case .themeMusic:
                return .themeMusic(percent: model.themeMusicEnabled ? Int(themeVolumeDraft ?? Double(model.themeMusicVolumePercent)) : nil)
            case .nextUp:
                return .nextUp(seconds: model.nextUpPromptSeconds, label: nextUpLabel, autoPlays: model.autoPlayNextEpisode)
            case .skip:
                return .skip(intro: model.autoSkipIntro, credits: model.autoSkipCredits, looksUp: player.introDBEnabled)
            case .spoilers:
                return .spoilers(scope: player.episodeSpoilerScope, hiding: player.episodeSpoilerContent,
                                 titles: player.hidesEpisodeTitles)
            }
        }

        private var audioUnsetLabel: String {
            SettingPresentationMetadata.definitions[.playbackAudioLanguage]?.displayUnsetLabel ?? String(localized: "No preference")
        }

        private var audioOptions: [(value: String, label: String)] {
            [("", audioUnsetLabel)] + model.audioLanguageOptions.map { ($0.code, $0.label) }
        }

        private static func percent(_ level: Int) -> String {
            (Double(level) / 100).formatted(.percent)
        }

        private static var nextUpOptions: [(value: Int, label: String)] {
            [
                (0, String(localized: "At end")),
                (10, String(localized: "10 seconds before end")),
                (30, String(localized: "30 seconds before end")),
                (60, String(localized: "1 minute before end")),
                (120, String(localized: "2 minutes before end")),
            ]
        }

        private var nextUpLabel: String {
            let seconds = model.nextUpPromptSeconds
            return Self.nextUpOptions.first { $0.value == seconds }?.label
                ?? String(localized: "\(seconds) seconds before end")
        }

        // Split so older compilers type-check the page in reasonable time.
        var body: some View {
            filmFollowsThemeMusicAndEpisodes(filmFollowsStreamingAndAudio(page))
        }

        @ViewBuilder private var page: some View {
            let scope = HomeSettingsCopy.local
            HomeSettingsContent(header: SettingsPageHeader(
                title: "Playback", subtitle: "Playback, buffering, and episode preferences saved on this device.",
                systemImage: "play.rectangle"
            )) {
                streamingSection(scope: scope)
                if model.offersDirectConnections {
                    connectionSection
                }
                audioSection(scope: scope)
                themeMusicSection(scope: scope)
                episodesSection(scope: HomeSettingsCopy.footer(
                    scope, String(localized: "Hide Episode Spoilers and its options sync through iCloud.")
                ))
                skipTimesSection(scope: scope)
                resetSection
            }
            .settingsFilmStage(film)
        }

        private func filmFollowsStreamingAndAudio(_ content: some View) -> some View {
            content
            .onChange(of: TVSavedAccountStore.shared.activeID) { showsReset = false }
            .onChange(of: model.qualityPresetID) { filmMode = .quality }
            .onChange(of: model.backgroundPlaybackEnabled) { filmMode = .quality }
            .onChange(of: player.cinemaIntrosEnabled) { filmMode = .quality }
            .onChange(of: model.directConnectionsEnabled) { filmMode = .quality }
            .onChange(of: model.audioLanguage) { filmMode = .quality }
            .onChange(of: model.volumeBoostEnabled) { filmMode = .audio }
            .onChange(of: model.volumeBoostPercent) { filmMode = .audio }
            .onChange(of: model.enhancedDialogueEnabled) { filmMode = .audio }
            .onChange(of: model.stillWatchingEpisodes) { filmMode = .nextUp }
            .onChange(of: model.autoSkipRecap) { filmMode = .skip }
        }

        private func filmFollowsThemeMusicAndEpisodes(_ content: some View) -> some View {
            content
            .onChange(of: model.nightModeEnabled) { filmMode = .audio }
            .onChange(of: model.themeMusicEnabled) { filmMode = .themeMusic }
            .onChange(of: model.themeMusicVolumePercent) { filmMode = .themeMusic }
            .onChange(of: themeVolumeDraft) { if themeVolumeDraft != nil { filmMode = .themeMusic } }
            .onChange(of: model.autoPlayNextEpisode) { filmMode = .nextUp }
            .onChange(of: model.nextUpPromptSeconds) { filmMode = .nextUp }
            .onChange(of: model.autoSkipIntro) { filmMode = .skip }
            .onChange(of: model.autoSkipCredits) { filmMode = .skip }
            .onChange(of: player.introDBEnabled) { filmMode = .skip }
            .onChange(of: player.episodeSpoilerScope) { filmMode = .spoilers }
            .onChange(of: player.episodeSpoilerContent) { filmMode = .spoilers }
            .onChange(of: player.hideEpisodeSpoilersOnHome) { filmMode = .spoilers }
            .onChange(of: player.hideFutureEpisodeTitles) { filmMode = .spoilers }
        }

        private func streamingSection(scope: String?) -> some View {
            let footer = HomeSettingsCopy.footer(String(localized: "Vivid manages buffering automatically."), scope)
            return HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Streaming"), footer: footer) {
                NavigationLink { QualityPage(model: model) } label: {
                    SettingsPanelRow(title: Text("Quality"), value: Text(verbatim: QualityPage.value(for: model)),
                                     separatorInset: nil) { EmptyView() }
                }
                .buttonStyle(SettingsPanelRowStyle())
                .accessibilityCustomContent("Buffer Ahead", "Automatic")
                .simultaneousGesture(TapGesture().onEnded { filmMode = .quality })
                NavigationLink { MobileDataPage(model: model) } label: {
                    SettingsPanelRow(title: Text("Mobile Data"), value: Text(verbatim: MobileDataPage.value(for: player)),
                                     separatorInset: 16) { EmptyView() }
                }
                .buttonStyle(SettingsPanelRowStyle())
                .simultaneousGesture(TapGesture().onEnded { filmMode = .mobileData })
                Toggle("Background Playback", isOn: live(\.backgroundPlaybackEnabled, model.setBackgroundPlaybackEnabled))
                    .homeSettingsRow(divided: true)
                if CinemaIntroPolicy.isOffered {
                    Toggle(isOn: $player.cinemaIntrosEnabled) {
                        described("Cinema Intros",
                                  "Play your server’s trailers and pre-rolls before a movie you start from the beginning.")
                    }
                    .homeSettingsRow(divided: true)
                }
            }
        }

        private var connectionSection: some View {
            HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Connection"), footer: HomeSettingsCopy.everyone) {
                Toggle(isOn: live(\.directConnectionsEnabled, model.setDirectConnectionsEnabled)) {
                    described("Direct Connections",
                              "Play over a direct connection when your Silo server allows it. Turn off to always use the normal connection.")
                }
                .homeSettingsRow()
            }
        }

        private func audioSection(scope: String?) -> some View {
            let footer = HomeSettingsCopy.footer(AudioSettingsCopy.footer(PlayerSettings.shared.audioCapabilities), scope)
            return HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Audio"), footer: footer) {
                NavigationLink {
                    OptionPage(title: "Audio Language", options: audioOptions, selection: model.audioLanguage) { code in
                        model.audioLanguage = code
                        Task { model.setAudioLanguage(code) }
                    }
                } label: {
                    SettingsPanelRow(title: Text("Audio Language"),
                                     value: Text(verbatim: audioOptions.first { $0.value == model.audioLanguage }?.label ?? audioUnsetLabel),
                                     separatorInset: nil) { EmptyView() }
                }
                .buttonStyle(SettingsPanelRowStyle())
                .simultaneousGesture(TapGesture().onEnded { filmMode = .quality })
                Toggle(isOn: direct(\.volumeBoostEnabled)) {
                    described("Volume Boost", "Play louder than Vivid’s standard volume.")
                }
                .homeSettingsRow(divided: true)
                PlaybackSettingsMenu(title: "Boost Level", value: Self.percent(model.volumeBoostPercent),
                                     selection: direct(\.volumeBoostPercent)) {
                    ForEach(VividAudioEnhancement.boostLevels, id: \.self) { level in
                        Text(verbatim: Self.percent(level)).tag(level)
                    }
                }
                .simultaneousGesture(TapGesture().onEnded { filmMode = .audio })
                .disabled(!model.volumeBoostEnabled)
                .opacity(model.volumeBoostEnabled ? 1 : 0.45)
                Toggle(isOn: direct(\.enhancedDialogueEnabled)) {
                    described("Enhanced Dialogue", "Lower music and effects so voices are easier to hear.")
                }
                .homeSettingsRow(divided: true)
                if model.nightModeAvailable {
                    Toggle(isOn: direct(\.nightModeEnabled)) {
                        described("Night Mode", "Turn loud sounds down and quiet sounds up.")
                    }
                    .homeSettingsRow(divided: true)
                }
            }
        }

        private func themeMusicSection(scope: String?) -> some View {
            let footer = HomeSettingsCopy.footer(String(localized: "Theme songs come from your server and stop when a video starts."), scope)
            return HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Theme Music"), footer: footer) {
                Toggle(isOn: live(\.themeMusicEnabled, model.setThemeMusicEnabled)) {
                    described("Play Theme Music", "Play a title’s theme song quietly while its page is open.")
                }
                .homeSettingsRow()
                themeVolumeRow
                    .homeSettingsRow(divided: true)
                    .disabled(!model.themeMusicEnabled)
                    .opacity(model.themeMusicEnabled ? 1 : 0.45)
            }
        }

        private var themeVolumeRow: some View {
            let value = themeVolumeDraft ?? Double(model.themeMusicVolumePercent)
            return HStack(spacing: 12) {
                Text("Volume")
                Slider(value: Binding(get: { value }, set: { themeVolumeDraft = $0 }), in: 5...100, step: 5, onEditingChanged: { editing in
                    if editing { filmMode = .themeMusic }
                    guard !editing, let draft = themeVolumeDraft else { return }
                    themeVolumeDraft = nil
                    let percent = Int(draft.rounded())
                    model.themeMusicVolumePercent = percent
                    Task { model.setThemeMusicVolumePercent(percent) }
                })
                .tint(.white)
                Text((value / 100).formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit()
                    .foregroundStyle(SettingsStagePalette.secondary)
                    .frame(minWidth: 46, alignment: .trailing)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Theme Music Volume")
            .accessibilityValue(Text("\(Int(value)) percent"))
        }

        @ViewBuilder private var spoilerRows: some View {
            let spoilerScope = player.episodeSpoilerScope
            let isOn = spoilerScope != .off
            PlaybackSettingsMenu(
                title: "Hide Episode Spoilers", detail: Text(spoilerScope.explanation), value: spoilerScope.label,
                selection: Binding(get: { player.episodeSpoilerScope.rawValue },
                                   set: { player.episodeSpoilerScope = EpisodeSpoilerScope(rawValue: $0) ?? .off })
            ) {
                ForEach(EpisodeSpoilerScope.allCases, id: \.rawValue) { choice in
                    Text(verbatim: choice.label).tag(choice.rawValue)
                }
            }
            .simultaneousGesture(TapGesture().onEnded { filmMode = .spoilers })
            PlaybackSettingsMenu(
                title: "What to Hide", value: player.episodeSpoilerContent.label,
                selection: Binding(
                    get: { EpisodeSpoilerContent.allCases.firstIndex(of: player.episodeSpoilerContent) ?? 0 },
                    set: { player.episodeSpoilerContent = EpisodeSpoilerContent.allCases[$0] }
                )
            ) {
                ForEach(Array(EpisodeSpoilerContent.allCases.enumerated()), id: \.offset) { index, choice in
                    Text(verbatim: choice.label).tag(index)
                }
            }
            .disabled(!isOn)
            .opacity(isOn ? 1 : 0.45)
            Toggle(isOn: $player.hideFutureEpisodeTitles) {
                described("Hide Episode Titles Too", "Show only the episode number in episode lists, Calendar and new episode alerts.")
            }
            .homeSettingsRow(divided: true)
            .disabled(!isOn)
            .opacity(isOn ? 1 : 0.45)
            Toggle(isOn: $player.hideEpisodeSpoilersOnHome) {
                described("Hide on Home Too", "With All Unwatched, also covers episodes on Home. Series artwork stays as it is.")
            }
            .homeSettingsRow(divided: true)
            .disabled(spoilerScope != .allUnwatched)
            .opacity(spoilerScope == .allUnwatched ? 1 : 0.45)
        }

        private func episodesSection(scope: String?) -> some View {
            HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Episodes"), footer: scope) {
                Toggle("Auto-Play Next Episode", isOn: live(\.autoPlayNextEpisode, model.setAutoPlayNextEpisode))
                    .homeSettingsRow()
                PlaybackSettingsMenu(
                    title: "Still Watching",
                    detail: Text("Next Up waits for you after this many episodes play in a row without a press or touch."),
                    value: StillWatchingCopy.label(model.stillWatchingEpisodes), selection: direct(\.stillWatchingEpisodes)
                ) {
                    ForEach(PlayerSettings.stillWatchingChoices, id: \.self) { episodes in
                        Text(verbatim: StillWatchingCopy.label(episodes)).tag(episodes)
                    }
                }
                .simultaneousGesture(TapGesture().onEnded { filmMode = .nextUp })
                .disabled(!model.autoPlayNextEpisode)
                .opacity(model.autoPlayNextEpisode ? 1 : 0.45)
                PlaybackSettingsMenu(title: "Show Next Up", value: nextUpLabel,
                                     selection: live(\.nextUpPromptSeconds, { model.setNextUpPromptSeconds($0) })) {
                    // Older clients can store a time between the five choices.
                    if !Self.nextUpOptions.contains(where: { $0.value == model.nextUpPromptSeconds }) {
                        Text(verbatim: nextUpLabel).tag(model.nextUpPromptSeconds).disabled(true)
                    }
                    ForEach(Self.nextUpOptions, id: \.value) { option in
                        Text(verbatim: option.label).tag(option.value)
                    }
                }
                .simultaneousGesture(TapGesture().onEnded { filmMode = .nextUp })
                Toggle(isOn: live(\.autoSkipIntro, model.setAutoSkipIntro)) {
                    described("Auto-Skip Intros", "Automatically skip intros when timestamps are available.")
                }
                .homeSettingsRow(divided: true)
                Toggle(isOn: direct(\.autoSkipRecap)) {
                    described("Auto-Skip Recaps", "Automatically skip recaps when timestamps are available.")
                }
                .homeSettingsRow(divided: true)
                Toggle(isOn: live(\.autoSkipCredits, model.setAutoSkipCredits)) {
                    described("Auto-Skip Credits", "Automatically skip credits when timestamps are available.")
                }
                .homeSettingsRow(divided: true)
                spoilerRows
            }
        }

        private func skipTimesSection(scope: String?) -> some View {
            HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Skip Times"), footer: scope) {
                Toggle(isOn: $player.introDBEnabled) {
                    described("Intro & Credit Skipper", "Look up skip timestamps on TheIntroDB and IntroDB. When it’s off, only your server’s own markers are used.")
                }
                .homeSettingsRow()
            }
        }

        private var resetSection: some View {
            let name = HomeSettingsCopy.profile ?? String(localized: "Profile")
            let footer = model.offersDirectConnections
                ? String(localized: "Also resets subtitles for \(name) and turns Direct Connections back on.")
                : String(localized: "Also resets subtitles for \(name).")
            return HomeSettingsGroup(footer: footer) {
                Button(role: .destructive) {
                    showsReset = true
                } label: {
                    Text("Reset Playback Settings")
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity)
                        .homeSettingsRow()
                }
                .buttonStyle(SettingsPanelRowStyle())
                .confirmationDialog("Reset Playback Settings?", isPresented: $showsReset, titleVisibility: .visible) {
                    Button("Reset Playback Settings", role: .destructive) {
                        Task { await model.resetPlaybackSettings() }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    // Reset affects the whole device even when this provider hides the switch.
                    if SiloDirectEngineLoader.isEmbedded {
                        Text("This resets playback and subtitle settings for \(name), Direct Connections for every profile on this \(HomeSettingsCopy.device), and the player’s Audio Delay, Subtitle Delay, Speed and Fit.")
                    } else {
                        Text("This resets playback and subtitle settings for \(name) and the player’s Audio Delay, Subtitle Delay, Speed and Fit.")
                    }
                }
            }
        }

        private func described(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(SettingsStagePalette.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }

        /// For a value the model reads from `PlayerSettings` itself: setting
        /// it stores it, so there is nothing to store afterwards.
        private func direct<Value>(_ keyPath: ReferenceWritableKeyPath<SettingsViewModel, Value>) -> Binding<Value> {
            Binding(get: { model[keyPath: keyPath] }, set: { model[keyPath: keyPath] = $0 })
        }

        /// Shows a change at once, then stores it.
        private func live<Value>(_ keyPath: ReferenceWritableKeyPath<SettingsViewModel, Value>,
                                 _ store: @escaping @MainActor (Value) -> Void) -> Binding<Value> {
            Binding(get: { model[keyPath: keyPath] }, set: { value in
                model[keyPath: keyPath] = value
                Task { store(value) }
            })
        }
    }

    /// The preferred quality. Stays open after a choice.
    struct QualityPage: View {
        let model: SettingsViewModel
        private static let storedTag = "vivid.quality.stored"

        private static func preset(for model: SettingsViewModel) -> VividQualityPreset? {
            VividQualityPresets.selectable.first { $0.id == model.qualityPresetID }
        }

        static func value(for model: SettingsViewModel) -> String {
            preset(for: model).map { value(of: $0) } ?? model.qualityLabel
        }

        static func value(of preset: VividQualityPreset) -> String {
            preset.id == VividQualityPresets.resolutionAuto ? preset.label : preset.menuLabel
        }

        static func film(for model: SettingsViewModel) -> SettingsFilmContent {
            guard let preset = preset(for: model) else {
                return .quality(label: model.qualityLabel, detail: nil, share: 1, softness: 0)
            }
            return film(of: preset)
        }

        static func film(of preset: VividQualityPreset) -> SettingsFilmContent {
            // The bar compares caps with an illustrative reference, never a measured library bitrate.
            let share = preset.bitrateKbps.map { min(1, Double($0) / 62_000) } ?? 1
            let detail: String
            if let cap = preset.bitrateKbps {
                detail = String(localized: "Up to \(ApplePlaybackQuality.formatBitrate(kbps: cap))")
            } else if preset.id == VividQualityPresets.resolutionOriginal {
                detail = String(localized: "No transcoding")
            } else {
                detail = String(localized: "Plays the original when your network allows")
            }
            return .quality(label: preset.label, detail: detail, share: share,
                            softness: share >= 1 ? 0 : share > 0.1 ? 0.45 : 1)
        }

        var body: some View {
            let presets = VividQualityPresets.selectable
            HomeSettingsContent(header: SettingsPageHeader(title: "Quality", subtitle: "", systemImage: "play.rectangle")) {
                HomeSettingsGroup {
                    if model.qualityPresetID == nil {
                        PlaybackOption(label: model.qualityLabel, selected: selection.wrappedValue == Self.storedTag) {}
                            .disabled(true)
                            .opacity(0.45)
                    }
                    ForEach(presets) { preset in
                        PlaybackOption(label: preset.menuLabel, detail: preset.description,
                                       selected: selection.wrappedValue == preset.id,
                                       divided: model.qualityPresetID == nil || preset.id != presets.first?.id) {
                            selection.wrappedValue = preset.id
                        }
                    }
                }
            }
            .settingsFilmStage(Self.film(for: model))
        }

        private var selection: Binding<String> {
            Binding(get: { model.qualityPresetID ?? Self.storedTag }, set: { id in
                guard id != Self.storedTag else { return }
                model.qualityPresetID = id
                Task { model.selectQuality(id) }
            })
        }
    }

    /// The quality a title starts with on mobile data. Quality's twin: the
    /// same choices and film, with Same as Wi-Fi first.
    struct MobileDataPage: View {
        let model: SettingsViewModel
        @State private var player = PlayerSettings.shared

        private static var sameAsWiFi: String { String(localized: "Same as Wi-Fi") }

        static func value(for player: PlayerSettings) -> String {
            player.mobileDataPreset.map { QualityPage.value(of: $0) } ?? sameAsWiFi
        }

        static func film(for player: PlayerSettings, model: SettingsViewModel) -> SettingsFilmContent {
            player.mobileDataPreset.map { QualityPage.film(of: $0) } ?? QualityPage.film(for: model)
        }

        var body: some View {
            let footer = String(localized: "Used when a video starts on mobile data, a Personal Hotspot or Wi-Fi in Low Data Mode. AirPlay and Watch with Prism use Quality.")
            HomeSettingsContent(header: SettingsPageHeader(title: "Mobile Data", subtitle: "", systemImage: "play.rectangle")) {
                HomeSettingsGroup(footer: footer) {
                    PlaybackOption(label: Self.sameAsWiFi, detail: QualityPage.value(for: model),
                                   selected: player.mobileDataPreset == nil) {
                        player.mobileDataQualityID = nil
                    }
                    ForEach(VividQualityPresets.selectable) { preset in
                        PlaybackOption(label: preset.menuLabel, detail: preset.description,
                                       selected: player.mobileDataPreset?.id == preset.id, divided: true) {
                            player.mobileDataQualityID = preset.id
                        }
                    }
                }
            }
            .settingsFilmStage(Self.film(for: player, model: model))
        }
    }

    /// A list of choices that stores one and goes back.
    struct OptionPage<Value: Hashable>: View {
        let title: LocalizedStringKey
        var systemImage = "globe"
        let options: [(value: Value, label: String)]
        let selection: Value
        let choose: (Value) -> Void
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            HomeSettingsContent(header: SettingsPageHeader(title: title, subtitle: "", systemImage: systemImage)) {
                HomeSettingsGroup {
                    ForEach(options.indices, id: \.self) { index in
                        let option = options[index]
                        PlaybackOption(label: option.label, selected: selection == option.value, divided: index != 0) {
                            choose(option.value)
                            dismiss()
                        }
                    }
                }
            }
        }
    }
}

private struct PlaybackOption: View {
    let label: String
    var detail: String?
    let selected: Bool
    var divided = false
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: label)
                    if let detail {
                        Text(verbatim: detail).font(.caption).foregroundStyle(SettingsStagePalette.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "checkmark")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .homeSettingsRow(divided: divided)
        }
        .buttonStyle(SettingsPanelRowStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Native menu with a tick on the current choice. The full row opens it.
struct PlaybackSettingsMenu<Options: View>: View {
    let title: LocalizedStringKey
    /// A line under the title saying what the current choice does.
    var detail: Text? = nil
    let value: String
    let selection: Binding<Int>
    var divided = true
    @ViewBuilder let options: Options

    var body: some View {
        Menu {
            Picker(title, selection: selection) { options }
                .labelsHidden()
                .pickerStyle(.inline)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let detail {
                        detail.font(.caption).foregroundStyle(SettingsStagePalette.secondary)
                            .multilineTextAlignment(.leading)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: value)
                    .foregroundStyle(SettingsStagePalette.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(SettingsStagePalette.chevron)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(SettingsStagePalette.ink)
            .homeSettingsRow(divided: divided)
        }
        .buttonStyle(SettingsPanelRowStyle())
        .menuIndicator(.hidden)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(verbatim: value))
        .accessibilityHint(detail ?? Text(verbatim: ""))
    }
}
#endif
