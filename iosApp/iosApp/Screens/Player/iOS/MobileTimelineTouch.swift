#if os(iOS)
import SwiftUI

/// The progress bar's touch area on iPhone and iPad. It reaches past the
/// bar's own 20-point row into the gaps around it, without moving anything.
///
/// A touch on the row scrubs as soon as it lands. One in the added area
/// scrubs only once it's dragged sideways, so a tap meant for a button beside
/// the bar never jumps to another part of the title.
struct MobileTimelineTouch: Equatable {
    /// The row the bar is laid out in.
    static let barHeight: CGFloat = 20
    /// How far a touch in the added area moves before it's a drag.
    static let dragDistance: CGFloat = 10

    let above: CGFloat
    /// Two points of this reach under the time row, which is drawn on top
    /// and keeps its own touches.
    let below: CGFloat = 12

    /// Over the video the round buttons end 10 points above the bar, and the
    /// bar is drawn on top of them, so the area stops there. The half-folded
    /// deck has nothing that close above it.
    init(isDeck: Bool) {
        above = isDeck ? 12 : 10
    }

    var height: CGFloat { above + Self.barHeight + below }

    func startsScrub(_ drag: DragGesture.Value) -> Bool {
        startsScrub(startY: drag.startLocation.y, translation: drag.translation)
    }

    /// `startY` counts from the top of the touch area.
    func startsScrub(startY: CGFloat, translation: CGSize) -> Bool {
        if startY >= above && startY <= above + Self.barHeight { return true }
        return abs(translation.width) >= Self.dragDistance
            && abs(translation.width) > abs(translation.height)
    }
}
#endif
