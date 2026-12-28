#if os(iOS)
import SwiftUI

/// Where everything on Live's iPhone page goes, in the whole window's
/// coordinates from its leading edge.
struct LivePhoneLayout: Equatable {
    /// The preview fills the width with its words under it, or, where height
    /// is short, stands beside them over the start of time.
    let isShort: Bool
    let preview: CGRect
    let info: CGRect
    let guideTop: CGFloat
    /// How far the guide moves up into the words' place while nothing plays.
    let idleRise: CGFloat
    let metrics: LivePhoneGuideMetrics

    static let previewShare: CGFloat = 9 / 16

    init(size: CGSize, insets: EdgeInsets, strip: PhoneDuo.SideStrip?, typeSize: DynamicTypeSize, layoutDirection: LayoutDirection) {
        let width = size.width - insets.leading - insets.trailing
        let share = Self.previewShare
        isShort = width >= 360 && (size.height < 760 || width * share > size.height * 0.42)
        // The words over what's on now grow with the text, so their column
        // does too.
        let growth = LivePhoneGuideMetrics.title.scaledSize(for: typeSize) / LivePhoneGuideMetrics.title.size
        // Beside the Duo's strip there's less width, so the preview takes a
        // little more of it.
        let column: CGFloat = isShort && strip == nil ? 206 : 190
        let start = insets.leading + max(column, min(column * growth, width * 0.54)).rounded()
        if isShort {
            // The strip's icons have a margin of their own, so the preview
            // comes closer to them than to a screen's edge.
            let margin: CGFloat = strip == nil ? 16 : 4
            let top = max(insets.top + 4, PhoneDuo.statusPlatterInset)
            let previewWidth = size.width - insets.trailing - margin - start
            preview = CGRect(x: start, y: top, width: previewWidth, height: (previewWidth * share).rounded())
            let words = LivePhoneInfo.shortHeight(typeSize)
            info = CGRect(x: insets.leading + 16, y: top, width: start - insets.leading - 32, height: max(preview.height, words))
            guideTop = info.maxY + 12
            idleRise = 0
        } else {
            preview = CGRect(x: insets.leading, y: insets.top, width: width, height: (width * share).rounded())
            info = CGRect(x: insets.leading + 16, y: preview.maxY, width: width - 32, height: LivePhoneInfo.height(typeSize))
            guideTop = info.maxY
            idleRise = info.height - 12
        }
        metrics = LivePhoneGuideMetrics(
            width: size.width, leading: insets.leading, timeStart: start, isShort: isShort,
            typeSize: typeSize, isRightToLeft: layoutDirection == .rightToLeft
        )
    }
}
#endif
