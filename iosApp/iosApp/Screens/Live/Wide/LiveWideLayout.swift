#if os(iOS)
import SwiftUI

/// Where the top of the wide Live page puts things. Lengths the design gives
/// as a share of the window follow the page's own width, so the page keeps
/// its proportions in Split View, in a Stage Manager window and beside the
/// iPhone Duo's side strip.
struct LiveWideLayout: Equatable {
    /// Under this width the page uses the open Duo's sizes, on any device.
    static let compactWidth: CGFloat = 1000
    static let previewCornerRadius: CGFloat = 18
    /// From the page's edges to the poster and the preview.
    static let margin: CGFloat = 32
    /// The preview's buttons stand this far inside its corners.
    static let buttonInset: CGFloat = 12
    /// The design's status bar. A taller one moves the page down by the
    /// difference.
    private static let designStatusBar: CGFloat = 28

    let size: CGSize
    let isCompact: Bool
    /// How far a tall status bar moves everything down.
    let topShift: CGFloat
    /// Room the guide keeps clear under its last row, for the tab bar.
    let bottomClearance: CGFloat

    init(size: CGSize, safeArea: EdgeInsets) {
        self.size = size
        isCompact = size.width < Self.compactWidth
        topShift = max(0, safeArea.top - Self.designStatusBar)
        bottomClearance = safeArea.bottom + 34
    }

    private var top: CGFloat { topShift + (isCompact ? 40 : 46) }

    var previewOrigin: CGPoint {
        CGPoint(x: size.width - Self.margin - previewSize.width, y: top)
    }

    /// As tall as the preview, at the other end of the page.
    var posterFrame: CGRect {
        let width = (previewSize.height * 2 / 3).rounded()
        return CGRect(x: Self.margin, y: top, width: width, height: previewSize.height)
    }

    /// 16:9, on whole points so the video's edge never lands between pixels.
    var previewSize: CGSize {
        let width = (size.width * (isCompact ? 0.41 : 0.36)).rounded()
        return CGSize(width: width, height: (width * 9 / 16).rounded())
    }

    var previewBottom: CGFloat { previewOrigin.y + previewSize.height }

    /// The words between the poster and the preview, on their centre line.
    var infoFrame: CGRect {
        let gap: CGFloat = isCompact ? 22 : 32
        let x = posterFrame.maxX + gap
        return CGRect(x: x, y: top, width: max(0, previewOrigin.x - gap - x), height: previewSize.height)
    }

    var guideTop: CGFloat { previewBottom + 12 }
    /// The guide starts a little inside the page, so the box around what's
    /// playing has room for its rim.
    static let guideLeading: CGFloat = 8

    /// How far towards the iPhone Duo's side strip the preview moves from
    /// where the page puts it: to 2 points past the strip's own edge, which
    /// is about 14 from its icons, as the strip's icons have a margin of
    /// their own. Only when the strip is on the preview's side.
    static func previewNudge(strip: PhoneDuo.SideStrip?, direction: LayoutDirection) -> CGFloat {
        guard let strip else { return 0 }
        let previewSide: HorizontalEdge = direction == .rightToLeft ? .leading : .trailing
        return strip.edge == previewSide ? margin + 2 : 0
    }

    /// The logo's area and widest width.
    var logoArea: CGFloat { isCompact ? 9000 : 17000 }
    var logoMaxWidth: CGFloat { isCompact ? 230 : 380 }
}
#endif
