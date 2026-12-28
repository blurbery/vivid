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
    /// From the page's leading edge to the preview.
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

    var previewOrigin: CGPoint {
        CGPoint(x: Self.margin, y: topShift + (isCompact ? 40 : 46))
    }

    /// 16:9, on whole points so the video's edge never lands between pixels.
    var previewSize: CGSize {
        let width = (size.width * (isCompact ? 0.41 : 0.36)).rounded()
        return CGSize(width: width, height: (width * 9 / 16).rounded())
    }

    var previewBottom: CGFloat { previewOrigin.y + previewSize.height }

    /// The words beside the preview. They sit on the bottom of this box.
    var infoFrame: CGRect {
        CGRect(
            x: Self.margin + previewSize.width + (isCompact ? 28 : 40),
            y: topShift + 40,
            width: (size.width * 0.38).rounded(),
            height: previewSize.height + 6
        )
    }

    /// The title's backdrop, behind the words and out to the far edge.
    var artworkFrame: CGRect {
        let x = (size.width * 0.46).rounded()
        return CGRect(x: x, y: 0, width: size.width - x, height: topShift + previewSize.height + 84)
    }

    var guideTop: CGFloat { previewBottom + 12 }
    /// The guide starts a little inside the page, so the box around what's
    /// playing has room for its rim.
    static let guideLeading: CGFloat = 8

    /// The logo's area and widest width.
    var logoArea: CGFloat { isCompact ? 9000 : 17000 }
    var logoMaxWidth: CGFloat { isCompact ? 230 : 380 }
}
#endif
