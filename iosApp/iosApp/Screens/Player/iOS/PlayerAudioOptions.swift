import SwiftUI

#if os(iOS)

/// The audio settings under the track list in the player's Audio popover on
/// iPhone and iPad, the Duo's deck included: Audio Delay, Volume Boost with
/// its level, Enhanced Dialogue and, when the engine has a compressor, Night
/// Mode. They are the settings in Settings > Playback > Audio (Audio Delay
/// is only here), and each change reaches the playing video straight away:
/// the player watches `PlayerSettings`, so nothing is applied from this view.
struct PlayerAudioOptions: View {
    let viewModel: PlayerViewModel

    var body: some View {
        let settings = viewModel.settings
        VStack(alignment: .leading, spacing: 0) {
            delayRow(settings)
            Toggle("Volume Boost", isOn: Binding(get: { settings.volumeBoostEnabled },
                                                 set: { settings.setVolumeBoostEnabled($0) }))
                .modifier(Row())
                .accessibilityIdentifier("player.audio.volumeBoost")
            LabeledContent("Boost Level") {
                Picker("Boost Level", selection: Binding(get: { settings.volumeBoostPercent },
                                                         set: { settings.setVolumeBoostPercent($0) })) {
                    ForEach(VividAudioEnhancement.boostLevels, id: \.self) { level in
                        Text((Double(level) / 100).formatted(.percent)).tag(level)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
            .modifier(Row())
            .disabled(!settings.volumeBoostEnabled)
            .opacity(settings.volumeBoostEnabled ? 1 : 0.4)
            .accessibilityIdentifier("player.audio.boostLevel")
            Toggle("Enhanced Dialogue", isOn: Binding(get: { settings.enhancedDialogueEnabled },
                                                      set: { settings.setEnhancedDialogueEnabled($0) }))
                .modifier(Row())
                .accessibilityIdentifier("player.audio.enhancedDialogue")
            if settings.nightModeAvailable {
                Toggle("Night Mode", isOn: Binding(get: { settings.nightModeEnabled },
                                                   set: { settings.setNightModeEnabled($0) }))
                    .modifier(Row())
                    .accessibilityIdentifier("player.audio.nightMode")
            }
        }
        .tint(.vividAccent)
        // An AirPlay receiver plays its own stream, which these don't reach.
        .disabled(viewModel.isAirPlayVideoHandedOff)
        .opacity(viewModel.isAirPlayVideoHandedOff ? 0.4 : 1)
    }

    /// One 50 ms step per tap. The value sits under the title, with Reset
    /// beside it once it isn't zero, so the row fits the popover's width in
    /// every language. Reset is outside the stepper, so VoiceOver reaches it.
    private func delayRow(_ settings: PlayerSettings) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Audio Delay")
                HStack(spacing: 10) {
                    Text(VividAudioDelay.label(settings.audioDelayMs))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    if settings.audioDelayMs != 0 {
                        Button("Reset") { settings.setAudioDelayMs(0) }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("player.audio.delay.reset")
                    }
                }
                .font(.subheadline)
            }
            Spacer(minLength: 8)
            Stepper("Audio Delay",
                    value: Binding(get: { settings.audioDelayMs }, set: { settings.setAudioDelayMs($0) }),
                    in: VividAudioDelay.rangeMs, step: VividAudioDelay.stepMs)
                .labelsHidden()
                .accessibilityValue(VividAudioDelay.label(settings.audioDelayMs))
                .accessibilityIdentifier("player.audio.delay")
        }
        .modifier(Row())
    }

    /// The track rows' height and spacing.
    private struct Row: ViewModifier {
        func body(content: Content) -> some View {
            content
                .frame(minHeight: 44)
                .padding(.vertical, 4)
        }
    }
}

#endif
