import SwiftUI
import UIKit

/// Vivid's type scale as fixed fonts. These never follow Dynamic Type: on
/// iPhone and iPad, apply a size with `vividFont(_:)` instead, so the text
/// grows with the user's text size. Apple TV keeps every size fixed.
extension Font {
    #if os(tvOS)
    static let vividTitle = Font.system(size: 48, weight: .bold)
    static let vividHeadline = Font.system(size: 36, weight: .semibold)
    static let vividSubheadline = Font.system(size: 28, weight: .semibold)
    /// Captions under portrait posters.
    static let vividPosterTitle = TVCardCaptionText.posterTitle.font
    static let vividPosterMetadata = TVCardCaptionText.posterMetadata.font
    /// Captions under landscape cards: Continue Watching, Next Up, episode
    /// rows and the Library tab's library cards.
    static let vividLandscapeCardTitle = TVCardCaptionText.landscapeTitle.font
    static let vividLandscapeCardMetadata = TVCardCaptionText.landscapeMetadata.font
    static let vividBody = Font.system(size: 26)
    static let vividCaption = Font.system(size: 22, weight: .regular)
    static let vividSmall = Font.system(size: 20, weight: .regular)
    static let vividPIN = Font.system(size: 64, weight: .bold, design: .monospaced)
    #else
    static let vividTitle = Font.system(size: 18, weight: .bold)
    static let vividHeadline = Font.system(size: 16, weight: .semibold)
    static let vividSubheadline = Font.system(size: 14, weight: .bold)
    static let vividBody = Font.system(size: 14)
    static let vividCaption = Font.system(size: 12, weight: .regular)
    static let vividSmall = Font.system(size: 11, weight: .regular)
    static let vividPIN = Font.system(size: 32, weight: .bold, design: .monospaced)
    #endif
}

/// One size in Vivid's type scale: the point size it's drawn at with the
/// default text size, and the text style whose Dynamic Type curve it
/// follows on iPhone and iPad.
struct VividTextStyle: Hashable, Sendable {
    let size: CGFloat
    let weight: Font.Weight?
    let design: Font.Design?
    let relativeTo: Font.TextStyle

    /// `relativeTo` defaults to the text style nearest `size`
    /// (`textStyle(nearest:)`), so small captions grow like captions and
    /// headings grow like headings.
    init(size: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil, relativeTo: Font.TextStyle? = nil) {
        self.size = size
        self.weight = weight
        self.design = design
        self.relativeTo = relativeTo ?? Self.textStyle(nearest: size)
    }

    /// The font at `pointSize`, with this style's weight and design.
    func font(pointSize: CGFloat) -> Font {
        .system(size: pointSize, weight: weight, design: design)
    }

    /// The font at the default text size, which is what Apple TV draws.
    var fixedFont: Font { font(pointSize: size) }

    /// The iOS text style whose default size is nearest `size`. Each style's
    /// default (large) size: caption2 11, caption 12, footnote 13,
    /// subheadline 15, callout 16, body 17, title3 20, title2 22, title 28,
    /// largeTitle 34.
    static func textStyle(nearest size: CGFloat) -> Font.TextStyle {
        switch size {
        case ..<11.75: return .caption2
        case ..<12.75: return .caption
        case ..<14: return .footnote
        case ..<15.75: return .subheadline
        case ..<16.75: return .callout
        case ..<18.5: return .body
        case ..<21: return .title3
        case ..<25: return .title2
        case ..<31: return .title
        default: return .largeTitle
        }
    }

    #if os(tvOS)
    static let title = VividTextStyle(size: 48, weight: .bold)
    static let headline = VividTextStyle(size: 36, weight: .semibold)
    static let subheadline = VividTextStyle(size: 28, weight: .semibold)
    static let body = VividTextStyle(size: 26)
    static let caption = VividTextStyle(size: 22, weight: .regular)
    static let small = VividTextStyle(size: 20, weight: .regular)
    static let pin = VividTextStyle(size: 64, weight: .bold, design: .monospaced)
    #else
    static let title = VividTextStyle(size: 18, weight: .bold)
    static let headline = VividTextStyle(size: 16, weight: .semibold)
    static let subheadline = VividTextStyle(size: 14, weight: .bold)
    static let body = VividTextStyle(size: 14)
    static let caption = VividTextStyle(size: 12, weight: .regular)
    static let small = VividTextStyle(size: 11, weight: .regular)
    static let pin = VividTextStyle(size: 32, weight: .bold, design: .monospaced)
    #endif
}

extension View {
    /// Sets a size from Vivid's type scale. On iPhone and iPad it follows
    /// Dynamic Type along its text style's curve between the default text
    /// size and xxxLarge (`VividTextStyle.growthRange`), so it draws at
    /// exactly `style.size` unless the user has chosen larger text. On
    /// Apple TV it stays fixed.
    func vividFont(_ style: VividTextStyle) -> some View {
        #if os(tvOS)
        font(style.fixedFont)
        #else
        modifier(VividScaledFont(style: style))
        #endif
    }

    /// `font(.system(size:weight:design:))` that follows Dynamic Type on
    /// iPhone and iPad (see `vividFont(_:)`).
    func vividFont(size: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil, relativeTo: Font.TextStyle? = nil) -> some View {
        vividFont(VividTextStyle(size: size, weight: weight, design: design, relativeTo: relativeTo))
    }

    /// `lineLimit(_:)` that allows `lines + extra` lines once the user's
    /// text is larger than the default, so grown text wraps instead of
    /// truncating. `reservesGrownSpace` keeps those lines even when the
    /// text is shorter, so the cards of a rail stay level. With the default
    /// text size, and on Apple TV, it's exactly
    /// `lineLimit(lines, reservesSpace:)`.
    func vividLineLimit(_ lines: Int, growing extra: Int = 1, reservesSpace: Bool = false,
                        reservesGrownSpace: Bool = false) -> some View {
        #if os(tvOS)
        lineLimit(lines, reservesSpace: reservesSpace)
        #else
        modifier(VividGrowingLineLimit(lines: lines, extra: extra, reservesSpace: reservesSpace,
                                       reservesGrownSpace: reservesGrownSpace))
        #endif
    }
}

extension Text {
    /// `vividFont(_:)` for a `Text` that has to stay a `Text`, such as one
    /// interpolated into another `Text`. A `Text` can't read the
    /// environment, so pass the view's `dynamicTypeSize`. On Apple TV it's
    /// the fixed font.
    func vividFont(_ style: VividTextStyle, at dynamicTypeSize: DynamicTypeSize) -> Text {
        #if os(tvOS)
        font(style.fixedFont)
        #else
        font(style.font(pointSize: style.scaledSize(for: dynamicTypeSize)))
        #endif
    }
}

#if !os(tvOS)
/// Draws a type-scale size at the environment's Dynamic Type size, held to
/// `VividTextStyle.growthRange`.
private struct VividScaledFont: ViewModifier {
    let style: VividTextStyle
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content.font(style.font(pointSize: style.scaledSize(for: dynamicTypeSize)))
    }
}

private struct VividGrowingLineLimit: ViewModifier {
    let lines: Int
    let extra: Int
    let reservesSpace: Bool
    let reservesGrownSpace: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        let grown = VividTextStyle.textIsGrown(dynamicTypeSize)
        content.lineLimit(grown ? lines + extra : lines, reservesSpace: reservesSpace || (grown && reservesGrownSpace))
    }
}

extension VividTextStyle {
    /// The Dynamic Type sizes Vivid's own text follows. It never draws
    /// smaller than its design size, and it stops growing at xxxLarge, the
    /// largest size before the accessibility sizes, so dense rails, cards
    /// and the player keep their layout.
    static let growthRange: ClosedRange<DynamicTypeSize> = .large ... .xxxLarge

    /// True when the user's text size makes Vivid's text larger than its
    /// design size, which is when titles may take another line.
    static func textIsGrown(_ dynamicTypeSize: DynamicTypeSize) -> Bool {
        dynamicTypeSize > growthRange.lowerBound
    }

    /// The point size at `dynamicTypeSize`, which is what `vividFont(_:)`
    /// draws. Layouts that reserve room for text use it too.
    func scaledSize(for dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let held = min(max(dynamicTypeSize, Self.growthRange.lowerBound), Self.growthRange.upperBound)
        guard held != .large else { return size }
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(held))
        return UIFontMetrics(forTextStyle: UIFont.TextStyle(relativeTo))
            .scaledValue(for: size, compatibleWith: traits)
    }

    /// The height of one line at `dynamicTypeSize`, rounded up to a whole
    /// point, in the default design (it ignores `design`).
    func lineHeight(for dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let uiWeight: UIFont.Weight
        switch weight {
        case .ultraLight?: uiWeight = .ultraLight
        case .thin?: uiWeight = .thin
        case .light?: uiWeight = .light
        case .medium?: uiWeight = .medium
        case .semibold?: uiWeight = .semibold
        case .bold?: uiWeight = .bold
        case .heavy?: uiWeight = .heavy
        case .black?: uiWeight = .black
        default: uiWeight = .regular
        }
        return UIFont.systemFont(ofSize: scaledSize(for: dynamicTypeSize), weight: uiWeight).lineHeight.rounded(.up)
    }
}

extension UIFont.TextStyle {
    init(_ style: Font.TextStyle) {
        switch style {
        case .largeTitle: self = .largeTitle
        case .title: self = .title1
        case .title2: self = .title2
        case .title3: self = .title3
        case .headline: self = .headline
        case .subheadline: self = .subheadline
        case .callout: self = .callout
        case .footnote: self = .footnote
        case .caption: self = .caption1
        case .caption2: self = .caption2
        default: self = .body
        }
    }
}
#endif

#if os(tvOS)
/// One line of an Apple TV card caption. The size and weight are defined
/// once here, for both the font a card draws and the line height Home rows
/// reserve for it.
struct TVCardCaptionText: Sendable {
    enum Weight: Sendable {
        case regular
        case medium
    }

    let size: CGFloat
    let weight: Weight
    /// The height of one line, rounded up to a whole point.
    let lineHeight: CGFloat

    private init(size: CGFloat, weight: Weight) {
        self.size = size
        self.weight = weight
        let fontWeight: UIFont.Weight
        switch weight {
        case .regular: fontWeight = .regular
        case .medium: fontWeight = .medium
        }
        lineHeight = UIFont.systemFont(ofSize: size, weight: fontWeight).lineHeight.rounded(.up)
    }

    static let posterTitle = TVCardCaptionText(size: 24, weight: .medium)
    static let posterMetadata = TVCardCaptionText(size: 22, weight: .regular)
    static let landscapeTitle = TVCardCaptionText(size: 24, weight: .medium)
    static let landscapeMetadata = TVCardCaptionText(size: 22, weight: .regular)

    var font: Font {
        switch weight {
        case .regular: return Font.system(size: size, weight: .regular)
        case .medium: return Font.system(size: size, weight: .medium)
        }
    }
}
#endif
