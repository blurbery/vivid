import Foundation

/// The saved subtitle appearance, with any system caption settings applied,
/// as the values `VividSubtitleOverlay` draws with. Sizes are in points on a
/// 1080-line picture and scale with the video.
struct VividSubtitleRenderStyle: Equatable {
    struct RGB: Equatable {
        let red: Double
        let green: Double
        let blue: Double

        init(hex: String, fallback: RGB) {
            let value = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            guard value.count == 6, let packed = UInt64(value, radix: 16) else {
                self = fallback
                return
            }
            red = Double((packed >> 16) & 0xFF) / 255
            green = Double((packed >> 8) & 0xFF) / 255
            blue = Double(packed & 0xFF) / 255
        }

        init(red: Double, green: Double, blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        func dimmed(to level: Double) -> RGB {
            RGB(red: red * level, green: green * level, blue: blue * level)
        }

        static let black = RGB(red: 0, green: 0, blue: 0)
        static let white = RGB(red: 1, green: 1, blue: 1)
    }

    enum FontFamily: Equatable {
        case sansSerif
        case serif
        case monospace
        case custom(String)
    }

    enum Position: Equatable {
        case bottom
        case lowerThird
        case top
    }

    let fontSizeAt1080Lines: Double
    let fontFamily: FontFamily
    let foreground: RGB
    let foregroundOpacity: Double
    let drawsBox: Bool
    let boxColor: RGB
    let boxOpacity: Double
    let drawsOutline: Bool
    let outlineColor: RGB
    let drawsRaisedEdge: Bool
    let raisedEdgeColor: RGB
    let drawsDepressedEdge: Bool
    let drawsDropShadow: Bool
    let windowColor: RGB
    let windowOpacity: Double
    let windowCornerRadiusAt1080Lines: Double
    let position: Position
    let contentOverrides: SystemCaptionContentOverrides
    /// How much of each colour's brightness is kept: the viewer's
    /// choice for the kind of video playing.
    let brightness: Double

    /// Subtitles are drawn as standard-range content over the video, so their
    /// white can glare beside a dark picture, HDR most of all. The viewer's
    /// brightness for the video's range dims every colour drawn; opacity is
    /// unchanged, so the picture never shows through the text.
    init(appearance: SubtitleAppearance, range: SubtitleVideoRange = .sdr) {
        let appearance = appearance.sanitized()
        let brightness = Self.fraction(appearance.brightness(for: range))
        self.brightness = brightness
        fontSizeAt1080Lines = appearance.systemRelativeFontScale.map {
            SubtitleAppearance.default.fontSize.pointSize * $0
        } ?? appearance.fontSize.pointSize
        switch appearance.fontFamily {
        case .serif:
            fontFamily = .serif
        case .monospace:
            fontFamily = .monospace
        case .sansSerif:
            fontFamily = .sansSerif
        default:
            fontFamily = .custom(appearance.fontFamily.assFontName)
        }
        foreground = RGB(hex: appearance.fontColor, fallback: .white).dimmed(to: brightness)
        foregroundOpacity = Self.fraction(appearance.fontOpacity)
        drawsBox = appearance.backgroundStyle == .box && appearance.backgroundOpacity > 0
        boxColor = RGB(hex: appearance.backgroundColor, fallback: .black).dimmed(to: brightness)
        boxOpacity = Self.fraction(appearance.backgroundOpacity)
        outlineColor = RGB(hex: appearance.textOutlineColor, fallback: .black).dimmed(to: brightness)
        raisedEdgeColor = RGB.white.dimmed(to: brightness)
        windowColor = RGB(hex: appearance.captionWindowColor, fallback: .black).dimmed(to: brightness)
        windowOpacity = Self.fraction(appearance.captionWindowOpacity)
        windowCornerRadiusAt1080Lines = appearance.captionWindowCornerRadius
        contentOverrides = appearance.systemContentOverrides

        switch appearance.position {
        case .bottom: position = .bottom
        case .lowerThird: position = .lowerThird
        case .top: position = .top
        }

        if let systemEdge = appearance.systemTextEdgeStyle {
            drawsOutline = systemEdge == .uniform
            drawsRaisedEdge = systemEdge == .raised
            drawsDepressedEdge = systemEdge == .depressed
            drawsDropShadow = systemEdge == .dropShadow
        } else {
            drawsOutline = appearance.textOutline
            drawsRaisedEdge = false
            drawsDepressedEdge = false
            drawsDropShadow = appearance.backgroundStyle == .shadow
        }
    }

    private static func fraction(_ percent: Int) -> Double {
        Double(max(0, min(100, percent))) / 100
    }
}
