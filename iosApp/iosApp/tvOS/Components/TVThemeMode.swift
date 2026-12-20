#if os(tvOS)
import SwiftUI
import UIKit

/// Settings > General > Appearance > Theme Mode, on Apple TV only: what
/// colours the background over Vivid's black canvas.
enum TVThemeMode: String, CaseIterable, Identifiable {
    /// Only the black canvas.
    case off
    /// Home's first screen takes the Spotlight slide's colour.
    case spotlightOnly
    /// The root pages take the colour of whatever poster has focus.
    case adaptive

    static let storageKey = "vivid.tv.themeMode"
    /// The On and Off setting this replaced. Off stays Off.
    private static let legacyKey = "vivid.tv.spotlightGradient"

    /// The value until one is chosen, carried over from the old setting.
    static var defaultValue: TVThemeMode { defaultValue(in: .standard) }

    static func defaultValue(in defaults: UserDefaults) -> TVThemeMode {
        defaults.object(forKey: legacyKey) as? Bool == false ? .off : .spotlightOnly
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: String(localized: "Off")
        case .spotlightOnly: String(localized: "Spotlight Only", comment: "Apple TV theme mode")
        case .adaptive: String(localized: "Adaptive", comment: "Apple TV theme mode")
        }
    }

    /// The one-line description under the Theme Mode row for this mode.
    var detail: LocalizedStringResource {
        switch self {
        case .off: "The background stays black."
        case .spotlightOnly: "The background matches the Spotlight’s colours."
        case .adaptive: "The background matches whatever has focus."
        }
    }
}

/// The Spotlight and Adaptive backdrops' shading, shared so both look the same.
enum TVThemeWash {
    /// Opaque shades of the slide's own hue, so the canvas behind doesn't
    /// show through: near black at the bottom left, lit at the top right.
    /// Matte rather than glossy: the colour stays saturated all the way
    /// down instead of greying out in the dark, the top right is a soft
    /// lift rather than a sheen, and hues that look dim at the same
    /// brightness (blue, red, purple) are lifted to match bright ones
    /// (yellow, green), so no part reads paler than the colour.
    static func gradient(_ tint: Color) -> LinearGradient {
        gradient(shades: shades(tint))
    }

    /// The gradient's four colours, bottom left to top right.
    static func gradient(shades: [Color]) -> LinearGradient {
        LinearGradient(
            stops: zip(shades, locations).map { Gradient.Stop(color: $0, location: $1) },
            startPoint: .bottomLeading, endPoint: .topTrailing
        )
    }

    private static let locations: [CGFloat] = [0, 0.45, 0.8, 1]

    static func shades(_ tint: Color) -> [Color] {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(tint).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        // A neutral tint (black and white artwork) stays neutral; any real
        // colour gets enough saturation to hold its hue in the dark.
        let edge = min(1, max(0, (saturation - 0.06) / 0.14))
        let lift = edge * edge * (3 - 2 * edge)
        let rich = min(0.9, saturation * 1.25 + 0.12 * lift)
        // How bright the hue looks at full brightness, from its linear
        // luminance; dim hues get up to 30% more brightness.
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        UIColor(hue: hue, saturation: rich, brightness: 1, alpha: 1).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        let evenness = min(1.3, max(1, pow(1 / max(luminance, 0.01), 0.2)))
        func shade(_ value: CGFloat, saturationBoost: CGFloat = 0) -> Color {
            Color(hue: hue, saturation: min(0.95, rich + saturationBoost * lift), brightness: min(1, value * evenness))
        }
        return [
            shade(0.035, saturationBoost: 0.08),
            shade(0.075, saturationBoost: 0.05),
            shade(0.15, saturationBoost: 0.02),
            shade(0.21)
        ]
    }

    static let grainTile: UIImage = {
        let size = 128
        var seed: UInt32 = 0x4D415454
        var pixels = [UInt8](repeating: 0, count: size * size)
        for index in pixels.indices {
            seed = seed &* 1664525 &+ 1013904223
            // 0 to 15% grey: at 4% that's at most 1.5 levels, enough to
            // dither the ramp while barely lifting the darkest corner.
            pixels[index] = UInt8(truncatingIfNeeded: (seed >> 24) * 38 / 255)
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: size, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return UIImage() }
        return UIImage(cgImage: image)
    }()
}

#endif
