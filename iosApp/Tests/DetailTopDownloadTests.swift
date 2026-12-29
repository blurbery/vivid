import SwiftUI
import XCTest
@testable import Vivid

/// Download stands in a detail page's top chrome, and the actions under
/// Play are circles alone on one line. Choose for me keeps its captions.
@MainActor
final class DetailTopDownloadTests: XCTestCase {
    private func fittedSize(of view: some View, in proposal: CGSize = CGSize(width: 400, height: 1000)) -> CGSize {
        UIHostingController(rootView: view).sizeThatFits(in: proposal)
    }

    private func actions(_ count: Int) -> some View {
        ForEach(0..<count, id: \.self) { _ in
            MobileNamedAction(icon: "heart", caption: "Favourite") {}
        }
    }

    /// A detail page's action is its 52-point circle and nothing else, so
    /// its whole hit area is at least 44 points each way.
    func testDetailActionIsTheCircleAlone() {
        let action = MobileNamedAction(icon: "heart", caption: "Favourite") {}
            .environment(\.mobileActionShowsCaptions, false)
        let size = fittedSize(of: action)
        XCTAssertEqual(size.width, 52, accuracy: 0.5)
        XCTAssertEqual(size.height, 52, accuracy: 0.5)
    }

    /// Choose for me doesn't set anything, and keeps the caption under the
    /// circle.
    func testActionsKeepTheirCaptionByDefault() {
        XCTAssertTrue(EnvironmentValues().mobileActionShowsCaptions)
        let size = fittedSize(of: MobileNamedAction(icon: "die.face.5", caption: "Another", announcesState: false) {})
        XCTAssertGreaterThanOrEqual(size.height, 58)
    }

    /// A series page's five circles stay on one line with the rule under
    /// them, at an iPhone's width and in the narrowest window, at any text
    /// size.
    func testDetailRowStaysOnOneLine() {
        for width in [288.0, 361.0] {
            for textSize in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
                let row = PhoneLabeledActionRow(showsCaptions: false) { self.actions(5) }
                    .environment(\.horizontalSizeClass, .compact)
                    .environment(\.dynamicTypeSize, textSize)
                let size = fittedSize(of: row, in: CGSize(width: width, height: 1000))
                XCTAssertEqual(size.width, width, accuracy: 0.5, "\(width) at \(textSize)")
                XCTAssertEqual(size.height, 52 + 12 + 0.5, accuracy: 0.5, "\(width) at \(textSize)")
            }
        }
        let narrow = MobileActionRowLayout.placement(widths: Array(repeating: 52, count: 5), available: 288,
                                                     spacing: 14, minSpacing: 4)
        XCTAssertEqual(narrow.widths, Array(repeating: 52, count: 5))
        XCTAssertGreaterThanOrEqual(narrow.gap, 4)
        XCTAssertLessThanOrEqual(narrow.widths.reduce(0, +) + 4 * narrow.gap, 288)
    }

    /// The download control's face is the close control's 44-point circle,
    /// and wider content makes it a capsule of the same height.
    func testTopChromeControlMatchesTheCloseControl() {
        let circle = fittedSize(of: MobileChromeControlFace { Color.clear.frame(width: 17, height: 17) })
        XCTAssertEqual(circle.width, VividTheme.topBarIconHitSize, accuracy: 0.5)
        XCTAssertEqual(circle.height, VividTheme.topBarIconHitSize, accuracy: 0.5)

        let capsule = fittedSize(of: MobileChromeControlFace { Color.clear.frame(width: 80, height: 17) })
        XCTAssertEqual(capsule.width, 80, accuracy: 0.5)
        XCTAssertEqual(capsule.height, VividTheme.topBarIconHitSize, accuracy: 0.5)
    }

    /// Share and Download stand end to end, on their side in the Duo's side
    /// strip, and Share alone is the close control's circle.
    func testShareAndDownloadShareOnePill() {
        func pill(isVertical: Bool, size: CGFloat, showsDownload: Bool) -> some View {
            MobileChromePillLayout(isVertical: isVertical, anchorIsFirst: isVertical) {
                Color.clear.frame(width: size, height: size)
                Color.clear.frame(width: showsDownload ? size : 0, height: showsDownload ? size : 0)
            }
        }
        XCTAssertEqual(fittedSize(of: pill(isVertical: false, size: 44, showsDownload: true)), CGSize(width: 88, height: 44))
        XCTAssertEqual(fittedSize(of: pill(isVertical: true, size: 50, showsDownload: true)), CGSize(width: 50, height: 100))
        XCTAssertEqual(fittedSize(of: pill(isVertical: false, size: 44, showsDownload: false)), CGSize(width: 44, height: 44))
        XCTAssertEqual(fittedSize(of: pill(isVertical: true, size: 50, showsDownload: false)), CGSize(width: 50, height: 50))
    }

    /// Only the page types that had a Download action get one in the top
    /// chrome.
    func testWhichPagesOfferADownload() {
        for type in ["movie", "episode", "series", "season"] {
            XCTAssertTrue(MobileDetailDownloadControl.offers(type: type), type)
        }
        for type in ["boxset", "person", "collection", ""] {
            XCTAssertFalse(MobileDetailDownloadControl.offers(type: type), type)
        }
    }
}
