import SwiftUI

// The Translate Subtitles entry in the player's subtitle menus, shown while
// a Silo server that translates is streaming: a sheet on iPhone and iPad, a
// native menu on Apple TV. Both set the language, then list the tracks; a
// track starts its translation.

#if os(iOS)
/// The sheet the Subtitles popover's Translate Subtitles row opens.
struct SiloTranslateSubtitlesView: View {
    let viewModel: PlayerViewModel
    /// Runs once a translation has started, to close the popover behind.
    let onStart: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Translate to", selection: Binding(
                        get: { viewModel.siloTranslationTargetLanguage },
                        set: { viewModel.siloTranslationTargetLanguage = $0 }
                    )) {
                        ForEach(viewModel.siloTranslationLanguageOptions) { option in
                            Text(option.label).tag(option.code)
                        }
                    }
                    .pickerStyle(.navigationLink)
                }
                Section {
                    ForEach(viewModel.siloTranslationSources) { source in
                        TrackSelectionRow(
                            name: source.row.languageFirstPrimaryLabel,
                            detail: source.row.languageFirstDetailLabel,
                            attributes: nil,
                            pills: source.row.attributePillLabels(includeLanguage: source.row.normalizedLanguageCode == nil),
                            isSelected: false
                        ) {
                            viewModel.startSiloSubtitleTranslation(from: source)
                            dismiss()
                            onStart()
                        }
                    }
                } header: {
                    Text("Translate From")
                } footer: {
                    Text("Your server translates the subtitle you choose. Lines near where you’re watching appear first.")
                }
            }
            .vividScrollContentBackgroundHidden()
            .background(Color.clear)
            .navigationTitle("Translate Subtitles")
            .toolbar { VividSheetCloseItem { dismiss() } }
        }
    }
}
#endif

#if os(tvOS)
/// A native submenu like OpenSubtitles': the language in its own submenu,
/// then the tracks straight under it.
struct SiloTranslateSubtitlesMenu: View {
    let viewModel: PlayerViewModel
    /// Runs once a translation has started.
    var onStart: () -> Void = {}

    var body: some View {
        Menu("Translate Subtitles") {
            let options = viewModel.siloTranslationLanguageOptions
            let language = viewModel.siloTranslationTargetLanguage
            let languageName = options.first { $0.code == language }?.label ?? language
            Menu(String(localized: "Language · \(languageName)")) {
                Picker("Language", selection: Binding(
                    get: { viewModel.siloTranslationTargetLanguage },
                    set: { viewModel.siloTranslationTargetLanguage = $0 }
                )) {
                    ForEach(options) { option in
                        Text(option.label).tag(option.code)
                    }
                }
            }
            Divider()
            ForEach(viewModel.siloTranslationSources) { source in
                Button(Self.label(source.row)) {
                    viewModel.startSiloSubtitleTranslation(from: source)
                    onStart()
                }
            }
        }
    }

    /// A track's name with its title, when it has one that says more, and
    /// its attributes, such as "Japanese · Commentary · SDH".
    private static func label(_ row: PlayerTrack) -> String {
        let pills = row.attributePillLabels(includeLanguage: row.normalizedLanguageCode == nil)
        let detail = row.languageFirstDetailLabel.map { [$0] } ?? []
        return ([row.languageFirstPrimaryLabel] + detail + pills).joined(separator: " · ")
    }
}
#endif
