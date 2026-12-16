import SwiftUI

// The pieces that give first-run setup and sign-in the look of the rest of
// Vivid: the server's own logo where a title's logo sits on a detail page,
// chips like the genre chips, round glass actions like Favourite and
// Watchlist, and a soft glow at the top of the theme backdrop.

extension VividTextStyle {
    /// A first-run page's title. It follows Dynamic Type on iPhone and iPad.
    #if os(tvOS)
    static let firstRunTitle = VividTextStyle.title
    #else
    static let firstRunTitle = VividTextStyle(size: 28, weight: .bold, design: .rounded)
    #endif
}

extension Font {
    /// The fixed font of `VividTextStyle.firstRunTitle`, for Apple TV.
    static let firstRunTitle = VividTextStyle.firstRunTitle.fixedFont
}

/// A media server's own logo, as its provider card shows it.
struct ProviderLogo: View {
    let provider: MediaServerProvider
    var height: CGFloat

    private var imageName: String {
        switch provider {
        case .silo: "SiloWordmark"
        case .emby: "EmbyLogo"
        case .jellyfin: "JellyfinLogo"
        }
    }

    /// Silo's wordmark has more empty space around it than the others.
    private var scale: CGFloat { provider == .silo ? 1.45 : 1 }

    var body: some View {
        Image(imageName)
            .resizable()
            .scaledToFit()
            .frame(height: height * scale)
            .frame(height: height)
            .accessibilityLabel(Text(verbatim: provider.name))
    }
}

/// A soft light at the top of a first-run page, over the theme backdrop, in
/// the place a detail page's artwork colours its top. It never moves.
struct FirstRunGlow: View {
    var body: some View {
        GeometryReader { proxy in
            EllipticalGradient(
                stops: [
                    .init(color: Color(.sRGB, red: 150 / 255, green: 170 / 255, blue: 205 / 255, opacity: 0.30), location: 0),
                    .init(color: Color(.sRGB, red: 110 / 255, green: 125 / 255, blue: 160 / 255, opacity: 0.12), location: 0.45),
                    .init(color: .clear, location: 1),
                ],
                center: .top,
                startRadiusFraction: 0,
                endRadiusFraction: 0.9
            )
            .frame(width: proxy.size.width, height: proxy.size.height * 0.55)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A small label in a rounded box, like a detail page's genre chips. A
/// selected chip is filled, for a row of choices.
struct FirstRunChip: View {
    private let label: Text
    private let isSelected: Bool
    private let isFocused: Bool

    init(_ label: Text, isSelected: Bool = false, isFocused: Bool = false) {
        self.label = label
        self.isSelected = isSelected
        self.isFocused = isFocused
    }

    #if os(tvOS)
    private static let fontSize: CGFloat = 21
    private static let horizontalPadding: CGFloat = 20
    private static let verticalPadding: CGFloat = 11
    private static let cornerRadius: CGFloat = 14
    #else
    private static let fontSize: CGFloat = 13
    private static let horizontalPadding: CGFloat = 11
    private static let verticalPadding: CGFloat = 6
    private static let cornerRadius: CGFloat = 9
    #endif

    private var filled: Bool { isSelected || isFocused }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius)
        label
            .vividFont(size: Self.fontSize, weight: filled ? .semibold : .medium)
            .lineLimit(1)
            .foregroundStyle(filled ? FirstRunMetrics.activeInk : Color.auroraInk.opacity(0.9))
            .padding(.horizontal, Self.horizontalPadding)
            .padding(.vertical, Self.verticalPadding)
            .background {
                shape.fill(filled ? FirstRunMetrics.activeFill.opacity(isFocused ? 1 : 0.92) : Color.white.opacity(0.10))
            }
            .overlay {
                shape.strokeBorder(Color.white.opacity(filled ? 0 : 0.14), lineWidth: 1)
            }
            .animation(VividTheme.springAnimation, value: isFocused)
    }
}

#if os(iOS)
/// A round glass button over a short label, like Favourite and Watchlist on
/// a detail page, for a first-run page's secondary actions.
struct FirstRunRoundAction: View {
    let title: Text
    let systemImage: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: systemImage)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(Color.auroraInk)
                    .frame(width: 52, height: 52)
                    .vividGlass(in: Circle(), interactive: true)
                    .overlay { Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1) }
                title
                    .vividFont(size: 12, weight: .medium)
                    .foregroundStyle(Color.auroraInk.opacity(0.78))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minWidth: 84)
            .contentShape(Rectangle())
        }
        .plainOrDuoPressButtonStyle()
        .opacity(isEnabled ? 1 : 0.4)
    }
}
#endif
