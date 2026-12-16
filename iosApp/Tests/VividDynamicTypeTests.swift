import SwiftUI
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// iPhone and iPad text follows Dynamic Type through `vividFont`, drawing at
/// exactly its design size with the default text size. Apple TV keeps every
/// size fixed.
final class VividDynamicTypeTests: XCTestCase {
    /// Each type-scale token keeps the size and weight of the fixed font it
    /// replaced.
    func testTokensKeepTheirDesignSizes() {
        #if os(tvOS)
        let expected: [(VividTextStyle, CGFloat, Font.Weight?)] = [
            (.title, 48, .bold), (.headline, 36, .semibold), (.subheadline, 28, .semibold),
            (.body, 26, nil), (.caption, 22, .regular), (.small, 20, .regular), (.pin, 64, .bold),
        ]
        #else
        let expected: [(VividTextStyle, CGFloat, Font.Weight?)] = [
            (.title, 18, .bold), (.headline, 16, .semibold), (.subheadline, 14, .bold),
            (.body, 14, nil), (.caption, 12, .regular), (.small, 11, .regular), (.pin, 32, .bold),
        ]
        #endif
        for (style, size, weight) in expected {
            XCTAssertEqual(style.size, size)
            XCTAssertEqual(style.weight, weight)
        }
        XCTAssertEqual(VividTextStyle.pin.design, .monospaced)
    }

    /// Each token's fixed font is exactly the old `Font.vivid*` token, which
    /// is what Apple TV keeps drawing.
    func testTokensMatchTheFixedFonts() {
        XCTAssertEqual(VividTextStyle.title.fixedFont, Font.vividTitle)
        XCTAssertEqual(VividTextStyle.headline.fixedFont, Font.vividHeadline)
        XCTAssertEqual(VividTextStyle.subheadline.fixedFont, Font.vividSubheadline)
        XCTAssertEqual(VividTextStyle.body.fixedFont, Font.vividBody)
        XCTAssertEqual(VividTextStyle.caption.fixedFont, Font.vividCaption)
        XCTAssertEqual(VividTextStyle.small.fixedFont, Font.vividSmall)
        XCTAssertEqual(VividTextStyle.pin.fixedFont, Font.vividPIN)
    }

    /// Tokens grow along the same curve as a literal of the same size, so
    /// text that matches with the default text size still matches when grown.
    func testTokensFollowTheNearestTextStyle() {
        #if os(tvOS)
        let expected: [(VividTextStyle, Font.TextStyle)] = [
            (.title, .largeTitle), (.headline, .largeTitle), (.subheadline, .title), (.body, .title),
            (.caption, .title2), (.small, .title3), (.pin, .largeTitle),
        ]
        #else
        let expected: [(VividTextStyle, Font.TextStyle)] = [
            (.title, .body), (.headline, .callout), (.subheadline, .subheadline), (.body, .subheadline),
            (.caption, .caption), (.small, .caption2), (.pin, .largeTitle),
        ]
        #endif
        for (style, textStyle) in expected {
            XCTAssertEqual(style.relativeTo, textStyle, "\(style.size) pt")
            XCTAssertEqual(VividTextStyle(size: style.size).relativeTo, textStyle, "\(style.size) pt literal")
        }
    }

    /// A size follows the text style nearest it, so captions grow like
    /// captions and headings like headings.
    func testSizesFollowTheNearestTextStyle() {
        let cases: [(CGFloat, Font.TextStyle)] = [
            (8, .caption2), (9.5, .caption2), (11, .caption2), (11.5, .caption2),
            (12, .caption), (12.5, .caption), (13, .footnote), (13.5, .footnote),
            (14, .subheadline), (15, .subheadline), (16, .callout), (17, .body),
            (18, .body), (19, .title3), (20, .title3), (22, .title2), (24, .title2),
            (26, .title), (30, .title), (32, .largeTitle), (44, .largeTitle),
        ]
        for (size, style) in cases {
            XCTAssertEqual(VividTextStyle.textStyle(nearest: size), style, "\(size) pt")
        }
        XCTAssertEqual(VividTextStyle(size: 15, relativeTo: .headline).relativeTo, .headline)
    }

    #if !os(tvOS)
    private static let designSizes: [CGFloat] = [8, 9, 9.5, 10, 11, 11.5, 12, 12.5, 13, 13.5, 14, 15, 16, 17, 18, 19, 20, 21, 22, 24, 26, 28, 30, 32, 44]

    /// With the default text size every size draws exactly as the fixed font
    /// did, so the default layout doesn't move by a point.
    func testDefaultTextSizeKeepsEveryDesignSize() {
        for size in Self.designSizes {
            let style = VividTextStyle(size: size, weight: .semibold)
            XCTAssertEqual(style.scaledSize(for: .large), size, "\(size) pt")
            XCTAssertEqual(style.lineHeight(for: .large),
                           UIFont.systemFont(ofSize: size, weight: .semibold).lineHeight.rounded(.up),
                           "\(size) pt")
        }
    }

    /// Larger text sizes grow every size up to xxxLarge, each step at
    /// least as big as the last. Smaller text sizes never shrink it, and
    /// the accessibility sizes draw it at xxxLarge.
    func testSizesGrowOnlyBetweenTheDefaultAndXXXLarge() {
        for size in Self.designSizes {
            let style = VividTextStyle(size: size)
            let scaled = DynamicTypeSize.allCases.map { style.scaledSize(for: $0) }
            XCTAssertEqual(scaled, scaled.sorted(), "\(size) pt")
            for small in [DynamicTypeSize.xSmall, .small, .medium] {
                XCTAssertEqual(style.scaledSize(for: small), size, "\(size) pt at \(small)")
            }
            XCTAssertGreaterThan(style.scaledSize(for: .xLarge), size)
            XCTAssertGreaterThan(style.scaledSize(for: .xxxLarge), style.scaledSize(for: .xLarge))
            for large in [DynamicTypeSize.accessibility1, .accessibility3, .accessibility5] {
                XCTAssertEqual(style.scaledSize(for: large), style.scaledSize(for: .xxxLarge), "\(size) pt at \(large)")
            }
        }
    }

    /// Titles take another line only once the text has grown.
    func testTitlesWrapOnlyWhenTheTextHasGrown() {
        XCTAssertFalse(VividTextStyle.textIsGrown(.xSmall))
        XCTAssertFalse(VividTextStyle.textIsGrown(.large))
        XCTAssertTrue(VividTextStyle.textIsGrown(.xLarge))
        XCTAssertTrue(VividTextStyle.textIsGrown(.accessibility5))
    }

    // MARK: Detail action row

    /// Wrapped actions fill each line in order, and a line always holds at
    /// least one action, even one wider than the row.
    func testActionRowWrapsInOrder() {
        let five = Array(repeating: CGFloat(80), count: 5)
        XCTAssertEqual(MobileActionRowLayout.wrappedLines(widths: five, available: 370, spacing: 14),
                       [[0, 1, 2, 3], [4]])
        XCTAssertEqual(MobileActionRowLayout.wrappedLines(widths: five, available: 200, spacing: 14),
                       [[0, 1], [2, 3], [4]])
        XCTAssertEqual(MobileActionRowLayout.wrappedLines(widths: [52, 400, 52], available: 300, spacing: 14),
                       [[0], [1], [2]])
        XCTAssertEqual(MobileActionRowLayout.wrappedLines(widths: [], available: 300, spacing: 14), [])
        XCTAssertEqual(MobileActionRowLayout.wrappedLines(widths: [52, 52], available: 118, spacing: 14),
                       [[0, 1]], "Exactly full still fits")
        XCTAssertEqual(MobileActionRowLayout.wrappedLines(widths: [52.3, 52.3], available: 118.4, spacing: 14),
                       [[0, 1]], "Rounding never moves an action to another line")
    }
    #endif
}
