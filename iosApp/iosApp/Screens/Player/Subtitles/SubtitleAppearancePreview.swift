import SwiftUI

/// A sample subtitle line in the chosen style over a dark stand-in for a
/// film frame, in Settings > Subtitles on iPhone, iPad and Apple TV. It
/// follows `VividSubtitleOverlay`'s font, colour, edge, background, caption
/// window and position closely enough to judge a change without playing
/// anything.
struct SubtitleAppearancePreview: View {
    let appearance: SubtitleAppearance
    var height: CGFloat = Self.defaultHeight
    /// Draws only the line, placed as it would sit on a picture of this
    /// height, for the film frame at the top of Settings > Subtitles.
    var overFilm = false
    var line: String = Self.sampleLine

    static var sampleLine: String {
        String(localized: "A little dialogue, a lot of story.", comment: "Sample subtitle line in the appearance preview")
    }
    static let defaultHeight: CGFloat = 150
    private static let fontScale: CGFloat = 0.5

    var body: some View {
        if overFilm {
            Color.clear
                .frame(height: height)
                .overlay(alignment: alignment) {
                    sampleText
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(.horizontal, 16)
                        .padding(.top, appearance.position == .top ? height * 0.24 : 0)
                        .padding(.bottom, appearance.position == .lowerThird ? height * 0.30
                                 : appearance.position == .bottom ? height * 0.09 : 0)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Subtitle preview")
                .accessibilityValue(Text(line))
        } else {
            framed
        }
    }

    private var framed: some View {
        ZStack(alignment: alignment) {
            LinearGradient(
                colors: [Color(white: 0.32), Color(white: 0.06)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            sampleText
                .padding(.vertical, appearance.position == .lowerThird ? height * 0.22 : 12)
                .padding(.horizontal, 16)
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Subtitle preview")
        .accessibilityValue(Text(line))
    }

    /// Shows HDR Brightness too, as the line would look over HDR video.
    private var style: VividSubtitleRenderStyle {
        VividSubtitleRenderStyle(appearance: appearance, range: .hdr)
    }

    private var alignment: Alignment {
        switch appearance.position {
        case .top: return .top
        case .lowerThird, .bottom: return .bottom
        }
    }

    private var sampleText: some View {
        glyphText
            .padding(.horizontal, appearance.captionWindowOpacity > 0 ? 6 : 0)
            .padding(.vertical, appearance.captionWindowOpacity > 0 ? 4 : 0)
            .background { captionWindowBackground }
    }

    private var glyphText: some View {
        let systemEdge = appearance.systemTextEdgeStyle
        let hasOutline = appearance.textOutline || appearance.backgroundStyle == .outline
            || systemEdge == .uniform
        let outlineColor = hasOutline ? color(style.outlineColor) : .clear
        // Four hard shadows, one per diagonal, approximate the cue overlay's
        // uniform outline; a soft radius would read as a glow. The 1 to 2
        // point clamp is set for the 1080-line playfield, so it takes the
        // unscaled size and the result is scaled into the preview. Clamping
        // after scaling would flatten every size to the same outline.
        let outlineOffset = CGFloat(
            max(1, min(2, Double(playfieldFontSize) * 0.03))
        ) * Self.fontScale

        let raisedColor = systemEdge == .raised ? color(style.raisedEdgeColor).opacity(0.8) : .clear
        let depressedColor = systemEdge == .depressed ? Color.black.opacity(0.9) : .clear
        let dropShadowColor = systemEdge == .dropShadow
            || appearance.backgroundStyle == .shadow ? Color.black.opacity(0.85) : .clear

        return Text(line)
            .font(sampleFont)
            .multilineTextAlignment(.center)
            .foregroundStyle(
                color(style.foreground)
                    .opacity(Double(appearance.fontOpacity) / 100)
            )
            .shadow(color: outlineColor, radius: 0, x: outlineOffset, y: outlineOffset)
            .shadow(color: outlineColor, radius: 0, x: -outlineOffset, y: outlineOffset)
            .shadow(color: outlineColor, radius: 0, x: outlineOffset, y: -outlineOffset)
            .shadow(color: outlineColor, radius: 0, x: -outlineOffset, y: -outlineOffset)
            .shadow(color: raisedColor, radius: 0, x: -outlineOffset, y: -outlineOffset)
            .shadow(color: depressedColor, radius: 0, x: outlineOffset, y: outlineOffset)
            .shadow(color: dropShadowColor, radius: 3, y: 2)
            .padding(.horizontal, appearance.backgroundStyle == .box ? 10 : 0)
            .padding(.vertical, appearance.backgroundStyle == .box ? 4 : 0)
            .background {
                if appearance.backgroundStyle == .box {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(color(style.boxColor)
                            .opacity(Double(appearance.backgroundOpacity) / 100))
                }
            }
    }

    @ViewBuilder
    private var captionWindowBackground: some View {
        if appearance.captionWindowOpacity > 0 {
            RoundedRectangle(
                cornerRadius: appearance.captionWindowCornerRadius * Self.fontScale,
                style: .continuous
            )
            .fill(
                color(style.windowColor)
                    .opacity(Double(appearance.captionWindowOpacity) / 100)
            )
        }
    }

    /// The size playback would use in the 1080-line ASS playfield, before
    /// the preview's own downscale. Shared styling formulas are calibrated
    /// against this, not against `sampleFontSize`.
    private var playfieldFontSize: CGFloat {
        style.fontSizeAt1080Lines
    }

    private func color(_ rgb: VividSubtitleRenderStyle.RGB) -> Color {
        Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    private var sampleFontSize: CGFloat {
        playfieldFontSize * Self.fontScale
    }

    private var sampleFont: Font {
        switch appearance.fontFamily {
        case .serif: return .system(size: sampleFontSize, weight: .semibold, design: .serif)
        case .monospace: return .system(size: sampleFontSize, weight: .semibold, design: .monospaced)
        case .sansSerif: return .system(size: sampleFontSize, weight: .semibold)
        // A fixed size, as in playback, which doesn't follow Dynamic Type.
        default: return .custom(appearance.fontFamily.assFontName, fixedSize: sampleFontSize)
        }
    }
}
