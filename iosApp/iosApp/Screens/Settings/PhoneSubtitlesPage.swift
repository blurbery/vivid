#if os(iOS)
import SwiftUI

extension SettingsView {
    struct SubtitlesPage: View {
        let model: SettingsViewModel

        private var appearanceLabel: String {
            if model.followsDeviceCaptions { return String(localized: "Device") }
            if model.usesCustomSubtitleAppearance { return String(localized: "Custom") }
            return String(localized: "Default")
        }

        var body: some View {
            HomeSettingsContent(header: SettingsPageHeader(title: "Subtitles", subtitle: "", systemImage: "captions.bubble")) {
                HomeSettingsGroup {
                    Toggle(isOn: Binding(get: { model.followsDeviceCaptions }, set: { follows in
                        model.followsDeviceCaptions = follows
                        Task { model.setFollowsDeviceCaptions(follows) }
                    })) {
                        described("Use Device Settings",
                                  "Follow the subtitle language and style set in Accessibility on this device.")
                    }
                    .homeSettingsRow()
                }
                languageSection
                HomeSettingsGroup {
                    Toggle(isOn: Binding(get: { model.replaysSubtitlesOnSkipBack },
                                         set: { model.replaysSubtitlesOnSkipBack = $0 })) {
                        described("Show Subtitles on Skip Back",
                                  "When subtitles are off, skipping back up to a minute shows them until playback returns to where you were.")
                    }
                    .homeSettingsRow()
                }
                HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Appearance"), footer: HomeSettingsCopy.local) {
                    NavigationLink {
                        SubtitleAppearancePage(model: model)
                    } label: {
                        SettingsPanelRow(title: Text("Appearance"), value: Text(verbatim: appearanceLabel),
                                         separatorInset: nil) { EmptyView() }
                    }
                    .buttonStyle(SettingsPanelRowStyle())
                }
            }
            .subtitleFilm(model)
        }

        private var languageSection: some View {
            HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Language"), footer: HomeSettingsCopy.local) {
                languageLink("Language", unset: String(localized: "No preference"), options: model.subtitleLanguageOptions,
                             selection: Binding(get: { model.editorSubtitleLanguage }, set: { model.editorSubtitleLanguage = $0 }))
                    .subtitleDisabled(model.followsDeviceCaptions)
                languageLink("Backup Language", unset: String(localized: "None"), options: model.backupLanguageOptions, divided: true,
                             selection: Binding(get: { model.subtitleBackupLanguage }, set: { model.subtitleBackupLanguage = $0 }))
                    .subtitleDisabled(model.followsDeviceCaptions || !model.backupApplies)
                SubtitleMenu(title: "Show Subtitles", divided: true, selection: Binding(get: { model.subtitleMode }, set: { model.subtitleMode = $0 })) {
                    ForEach(SubtitleMode.allCases, id: \.self) { Text(verbatim: $0.displayLabel).tag($0.rawValue) }
                }
                .subtitleDisabled(model.followsDeviceCaptions)
                Toggle("Show Forced Subtitles", isOn: Binding(get: { model.showsForcedSubtitles },
                                                              set: { model.showsForcedSubtitles = $0 }))
                    .subtitleDisabled(model.followsDeviceCaptions || model.subtitleMode == SubtitleMode.off.rawValue)
                    .homeSettingsRow(divided: true)
                Toggle("Prefer SDH", isOn: Binding(get: { model.prefersSDHSubtitles },
                                                   set: { model.prefersSDHSubtitles = $0 }))
                    .subtitleDisabled(model.followsDeviceCaptions)
                    .homeSettingsRow(divided: true)
            }
        }

        private func languageLink(_ title: LocalizedStringKey, unset: String, options: [PlaybackLanguageOption],
                                  divided: Bool = false, selection: Binding<String>) -> some View {
            let choices = [(value: PlaybackPrefSentinel.none, label: unset)] + options.map { (value: $0.code, label: $0.label) }
            let value = choices.first { $0.value == selection.wrappedValue }?.label ?? unset
            return NavigationLink {
                OptionPage(title: title, options: choices, selection: selection.wrappedValue) { selection.wrappedValue = $0 }
                    .subtitleFilm(model)
            } label: {
                SettingsPanelRow(title: Text(title), value: Text(verbatim: value), separatorInset: divided ? 16 : nil) { EmptyView() }
            }
            .buttonStyle(SettingsPanelRowStyle())
        }

        private func described(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(SettingsStagePalette.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    struct SubtitleAppearancePage: View {
        let model: SettingsViewModel
        @State private var opacityDraft: Double?
        /// The sample shows the brightness changed last, HDR to begin with.
        @State private var previewedRange = SubtitleVideoRange.hdr

        private var appearance: SubtitleAppearance { model.subtitleAppearance }
        private var usesBox: Bool { appearance.backgroundStyle == .box }

        /// Project a drag onto the sample without writing the preference until release.
        private var preview: SubtitleAppearance {
            var sample = model.effectiveSubtitleAppearance
            if model.editsAppearance, usesBox, let opacityDraft {
                sample.backgroundOpacity = Int(opacityDraft.rounded(.down))
            }
            sample.hdrBrightness = sample.brightness(for: previewedRange)
            return sample
        }

        var body: some View {
            HomeSettingsContent(header: SettingsPageHeader(title: "Appearance", subtitle: "", systemImage: "captions.bubble")) {
                HomeSettingsGroup {
                    Toggle("Custom Appearance", isOn: Binding(get: { model.usesCustomSubtitleAppearance }, set: { custom in
                        model.usesCustomSubtitleAppearance = custom
                        Task { await model.setUsesCustomSubtitleAppearance(custom) }
                    }))
                    .subtitleDisabled(model.followsDeviceCaptions)
                    .homeSettingsRow()
                }
                HomeSettingsGroup(footer: String(localized: "Dims subtitles to suit each kind of video.")) {
                    brightnessMenu("SDR Brightness", \.subtitleSDRBrightness, .sdr)
                    brightnessMenu("HDR Brightness", \.subtitleHDRBrightness, .hdr, divided: true)
                    brightnessMenu("Dolby Vision Brightness", \.subtitleDolbyVisionBrightness, .dolbyVision, divided: true)
                }
                textSection
                backgroundSection
                HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Position"), footer: HomeSettingsCopy.local) {
                    SubtitleMenu(title: "Position", selection: appearanceValue(\.position)) {
                        ForEach(SubtitlePositionPreset.allCases) { Text(verbatim: $0.label).tag($0) }
                    }
                    .subtitleDisabled(!model.editsAppearance)
                }
            }
            .subtitleFilm(model, preview: preview)
        }

        /// These follow the screen, not the style, so they also apply to the
        /// default appearance and the device's.
        private func brightnessMenu(_ title: LocalizedStringKey, _ value: ReferenceWritableKeyPath<SettingsViewModel, Int>,
                                    _ range: SubtitleVideoRange, divided: Bool = false) -> some View {
            SubtitleMenu(title: title, divided: divided, selection: Binding(get: { model[keyPath: value] }, set: {
                previewedRange = range
                model[keyPath: value] = $0
            })) {
                ForEach(SubtitleAppearance.brightnessLevels, id: \.self) {
                    Text(verbatim: SubtitleAppearance.brightnessLabel($0)).tag($0)
                }
            }
        }

        private var textSection: some View {
            let warning = model.editsAppearance && preview.isLowLegibilityRisk
                ? String(localized: "Low contrast: dark text without a box or outline can be hard to read.") : nil
            return HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Text"), footer: warning) {
                fontLink
                    .subtitleDisabled(!model.editsAppearance)
                SubtitleMenu(title: "Size", divided: true, selection: appearanceValue(\.fontSize)) {
                    ForEach(SubtitleFontSizePreset.allCases) { Text(verbatim: $0.label).tag($0) }
                }
                .subtitleDisabled(!model.editsAppearance)
                ColourSwatches(options: SubtitleAppearance.fontColors, hex: appearance.fontColor) { hex in
                    change { $0.fontColor = hex }
                }
                .subtitleDisabled(!model.editsAppearance)
                .homeSettingsRow(divided: true)
                Toggle("Outline", isOn: appearanceValue(\.textOutline))
                    .subtitleDisabled(!model.editsAppearance)
                    .homeSettingsRow(divided: true)
                ColourSwatches(title: "Outline Colour", options: SubtitleAppearance.outlineColors, hex: appearance.textOutlineColor) { hex in
                    change { $0.textOutlineColor = hex }
                }
                .subtitleDisabled(!model.editsAppearance || !appearance.textOutline)
                .homeSettingsRow(divided: true)
            }
        }

        /// Every installed family is on the list, too many for a menu.
        private var fontLink: some View {
            NavigationLink {
                OptionPage(title: "Font", systemImage: "textformat",
                           options: SubtitleFontFamilyPreset.allCases.map { (value: $0, label: $0.label) },
                           selection: appearance.fontFamily) { font in
                    change { $0.fontFamily = font }
                }
                .subtitleFilm(model, preview: preview)
            } label: {
                // The other rows in this group are regular weight.
                SettingsPanelRow(title: Text("Font").fontWeight(.regular), value: Text(verbatim: appearance.fontFamily.label),
                                 separatorInset: nil) { EmptyView() }
            }
            .buttonStyle(SettingsPanelRowStyle())
        }

        private var backgroundSection: some View {
            HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Background")) {
                SubtitleMenu(title: "Style", selection: Binding(get: { appearance.backgroundStyle }, set: { style in
                    change {
                        $0.backgroundStyle = style
                        if style == .box && $0.backgroundOpacity == 0 {
                            $0.backgroundOpacity = SubtitleAppearance.default.backgroundOpacity
                        }
                    }
                })) {
                    ForEach(SubtitleBackgroundStylePreset.selectableCases) { Text(verbatim: $0.label).tag($0) }
                }
                .subtitleDisabled(!model.editsAppearance)
                opacityRow
                    .subtitleDisabled(!model.editsAppearance || !usesBox)
                    .homeSettingsRow(divided: true)
                ColourSwatches(options: SubtitleAppearance.backgroundColors, hex: appearance.backgroundColor) { hex in
                    change { $0.backgroundColor = hex }
                }
                .subtitleDisabled(!model.editsAppearance || !usesBox)
                .homeSettingsRow(divided: true)
            }
        }

        private var opacityRow: some View {
            let value = opacityDraft ?? Double(appearance.backgroundOpacity)
            return HStack(spacing: 12) {
                Text("Opacity")
                Slider(value: Binding(get: { value }, set: { opacityDraft = $0 }), in: 0...100, step: 5, onEditingChanged: { editing in
                    guard !editing, let draft = opacityDraft else { return }
                    opacityDraft = nil
                    guard model.editsAppearance, usesBox else { return }
                    change { $0.backgroundOpacity = Int(draft.rounded(.down)) }
                })
                .tint(.white)
                Text((value / 100).formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit()
                    .foregroundStyle(SettingsStagePalette.secondary)
                    .frame(minWidth: 46, alignment: .trailing)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Background Opacity")
            .accessibilityValue(Text("\(Int(value)) percent"))
        }

        private func appearanceValue<Value: Equatable>(_ keyPath: WritableKeyPath<SubtitleAppearance, Value>) -> Binding<Value> {
            Binding(get: { appearance[keyPath: keyPath] }, set: { value in change { $0[keyPath: keyPath] = value } })
        }

        private func change(_ edit: (inout SubtitleAppearance) -> Void) {
            var updated = appearance
            edit(&updated)
            guard updated != appearance else { return }
            model.subtitleAppearance = updated
            Task { await model.setSubtitleAppearance(updated) }
        }
    }

    private struct ColourSwatches: View {
        var title: LocalizedStringKey = "Colour"
        let options: [(hex: String, label: String)]
        let hex: String
        let choose: (String) -> Void

        private var selection: Int? {
            options.firstIndex { $0.hex.lowercased() == hex.lowercased() }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(title, value: selection.map { options[$0].label } ?? hex)
                FlowLayout(spacing: 2) {
                    ForEach(options.indices, id: \.self) { index in
                        let option = options[index]
                        Button { choose(option.hex) } label: {
                            Circle()
                                .fill(Color(hex: option.hex))
                                .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 1))
                                .frame(width: 28, height: 28)
                                .frame(width: 40, height: 40)
                                .overlay {
                                    if index == selection {
                                        Circle().inset(by: 1).strokeBorder(.white, lineWidth: 2)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: option.label))
                        .accessibilityAddTraits(index == selection ? .isSelected : [])
                    }
                }
                .padding(.horizontal, -6)
            }
        }
    }
}

private extension SettingsViewModel {
    var editsAppearance: Bool { usesCustomSubtitleAppearance && !followsDeviceCaptions }
}

private struct SubtitleMenu<Selection: Hashable, Choices: View>: View {
    let title: LocalizedStringKey
    var divided = false
    let selection: Binding<Selection>
    @ViewBuilder let choices: Choices

    var body: some View {
        LabeledContent(title) {
            Picker(title, selection: selection) { choices }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(SettingsStagePalette.secondary)
        }
        .homeSettingsRow(divided: divided)
    }
}

private extension View {
    /// All four destinations share the same pinned sample and note priority.
    func subtitleFilm(_ model: SettingsViewModel, preview: SubtitleAppearance? = nil) -> some View {
        let sample = preview ?? model.effectiveSubtitleAppearance
        let note: String?
        if model.followsDeviceCaptions {
            note = String(localized: "Device settings", comment: "The subtitle preview follows the device’s Accessibility settings")
        } else if model.subtitleMode == SubtitleMode.off.rawValue {
            note = String(localized: "Subtitles off", comment: "The viewer has turned off subtitles")
        } else if model.editsAppearance && sample.isLowLegibilityRisk {
            note = String(localized: "Low contrast")
        } else {
            note = nil
        }
        return settingsFilmStage(.subtitles(sample, note: note))
    }

    func subtitleDisabled(_ disabled: Bool) -> some View {
        self.disabled(disabled).opacity(disabled ? 0.45 : 1)
    }
}
#endif
