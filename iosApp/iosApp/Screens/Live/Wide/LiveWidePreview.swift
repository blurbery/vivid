#if os(iOS)
import SwiftUI

/// The preview's place on the page. It's black and empty until a channel is
/// chosen, and a tap on it opens what's playing full screen.
struct LiveWidePreview: View {
    let size: CGSize

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LiveWideLayout.previewCornerRadius, style: .continuous)
        Color.clear
            .frame(width: size.width, height: size.height)
            // The picture is drawn above the page, so the buttons are handed
            // to the player to draw over it.
            .livePreviewSlot(cornerRadius: LiveWideLayout.previewCornerRadius) { LiveWidePreviewControls() }
            // The empty preview's edge. The player draws its own over the
            // picture.
            .overlay { shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1).allowsHitTesting(false) }
            .contentShape(shape)
            .onTapGesture { LivePlayback.shared.expand() }
            .accessibilityHidden(true)
    }
}

/// The round buttons that stand on the preview: Start Over and AirPlay at
/// one corner, which become Back to Live once the viewer has left the
/// timetable, and Full Screen at the other. None show while nothing plays.
/// They fill whatever they're given, which is the preview.
struct LiveWidePreviewControls: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let playback = LivePlayback.shared
        let channelID = playback.channelID
        ZStack {
            Color.clear
            if let channelID {
                Group {
                    if playback.isWithTimetable {
                        HStack(spacing: 8) {
                            roundButton("arrow.counterclockwise", label: Text("Start Over")) {
                                playback.startOver(channel: channelID)
                            }
                            airPlayButton
                        }
                        .transition(.opacity)
                    } else {
                        Button { playback.backToLive(channel: channelID) } label: {
                            Text("Back to Live", comment: "Button that rejoins a Live channel where its timetable is")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 18)
                        }
                        .buttonStyle(MobilePlayerGlassButtonStyle())
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .transition(.opacity)
                roundButton("arrow.down.left.and.arrow.up.right", label: Text("Full Screen")) { playback.expand() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .transition(.opacity)
            }
        }
        .padding(LiveWideLayout.buttonInset)
        .animation(reduceMotion ? nil : .easeOut(duration: VividTheme.normalDuration), value: channelID != nil)
        .animation(reduceMotion ? nil : .easeOut(duration: VividTheme.normalDuration), value: playback.isWithTimetable)
    }

    private func roundButton(_ symbol: String, label: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: VividTheme.topBarIconHitSize, height: VividTheme.topBarIconHitSize)
        }
        // Without a size the glass takes a tap only near its middle.
        .buttonStyle(MobilePlayerGlassButtonStyle(hitSize: VividTheme.topBarIconHitSize))
        .accessibilityLabel(label)
    }

    /// The system's own AirPlay button, in the same glass as its neighbours.
    private var airPlayButton: some View {
        AirPlayRoutePicker(onPresentingRoutes: { _ in }, onEscape: { false })
            .frame(width: VividTheme.topBarIconHitSize, height: VividTheme.topBarIconHitSize)
            .vividPlayerGlass(in: Circle(), interactive: true)
    }
}
#endif
