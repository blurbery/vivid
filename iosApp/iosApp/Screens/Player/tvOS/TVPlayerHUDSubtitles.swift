#if os(tvOS)
import SwiftUI

// The menu the Subtitles shortcut opens in the Apple TV player. How subtitles
// look is set in Settings > Subtitles, and their delay in the Video pane.

extension TVPlayerInfoHUD {
    /// What the Subtitles shortcut opens: Off, the tracks, OpenSubtitles
    /// search and Translate Subtitles. Picking a track closes it.
    struct TVPlayerSubtitleMenu: View {
        let viewModel: PlayerViewModel
        let onDismiss: () -> Void

        var body: some View {
            VStack(spacing: 16) {
                Text("Subtitles").font(.title3.weight(.semibold))
                ScrollView {
                    VStack(spacing: 12) {
                        Button(viewModel.selectedSubtitleId == nil ? "✓ Off" : "Off") {
                            viewModel.disableSubtitles()
                            onDismiss()
                        }
                        ForEach(viewModel.orderedSubtitleTracks) { track in
                            Button(trackLabel(track)) {
                                viewModel.selectSubtitle(track)
                                onDismiss()
                            }
                        }
                        if viewModel.openSubtitleContext != nil {
                            OpenSubtitlesMenu(viewModel: viewModel)
                        }
                        if !viewModel.siloTranslationSources.isEmpty {
                            SiloTranslateSubtitlesMenu(viewModel: viewModel, onStart: onDismiss)
                        }
                        SeriesTrackActions(viewModel: viewModel, audio: false, menuButtons: true, dismiss: onDismiss)
                    }
                    .buttonStyle(SubtitleMenuButtonStyle())
                    .frame(maxWidth: .infinity)
                    .padding(16)
                }
                .frame(maxHeight: 300)
            }
            .padding(28)
            .frame(width: 760)
            .vividPlayerGlass(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { OpenSubtitlesStore.shared.reload() }
            .onExitCommand(perform: onDismiss)
        }

        private func trackLabel(_ track: PlayerTrack) -> String {
            let selected = viewModel.selectedSubtitleId == track.trackId ? "✓ " : ""
            let attributes = (viewModel.siloTranslationProgressLabel(for: track.trackId) ?? track.attributesLabel)
                .map { " (\($0))" } ?? ""
            return selected + track.primaryLabel + attributes
        }
    }

    private struct SubtitleMenuButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            SubtitleMenuButtonBody(configuration: configuration)
        }
    }

    private struct SubtitleMenuButtonBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(isFocused ? Color.black : Color.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isFocused ? Color.white : Color.black.opacity(0.28))
                )
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .focusEffectDisabled()
                .opacity(configuration.isPressed ? 0.85 : 1)
        }
    }
}
#endif
