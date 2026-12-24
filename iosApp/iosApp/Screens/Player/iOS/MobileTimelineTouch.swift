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

/// The drag that scrubs the progress bar, over its whole touch area.
struct MobileTimelineDrag: ViewModifier {
    let viewModel: PlayerViewModel
    let touch: MobileTimelineTouch
    let width: CGFloat

    @GestureState private var isDragging = false
    /// Whether a finger is down on the area. It holds the controls up, as on
    /// a button, before the touch is a scrub too.
    @State private var isHeld = false
    /// Whether this drag is scrubbing and hasn't been released.
    @State private var hasOpenScrub = false

    func body(content: Content) -> some View {
        content
            .padding(.top, touch.above)
            .padding(.bottom, touch.below)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDragging) { _, dragging, _ in dragging = true }
                    .onChanged { value in
                        if !isHeld {
                            isHeld = true
                            viewModel.touchControlPressChanged(true)
                        }
                        guard viewModel.isTimelineScrubbing || touch.startsScrub(value) else { return }
                        hasOpenScrub = true
                        viewModel.dragTimeline(to: min(max(value.location.x / width, 0), 1))
                    }
                    .onEnded { value in
                        let scrubbed = hasOpenScrub
                        hasOpenScrub = false
                        endHold()
                        if viewModel.isTimelineScrubbing || touch.startsScrub(value) {
                            // A quick flick can be long enough only here.
                            if !scrubbed { viewModel.dragTimeline(to: min(max(value.location.x / width, 0), 1)) }
                            viewModel.endScrub()
                        } else {
                            // A tap that just missed the bar or a button
                            // beside it keeps the controls up.
                            viewModel.revealControls()
                        }
                    }
            )
            // An interrupted drag (a system gesture, an alert, the iPhone Duo
            // folding) gets no `onEnded`, but GestureState still resets. A
            // release has closed its scrub by the time this runs.
            .onChange(of: isDragging) { _, dragging in
                if !dragging { endInterruptedDrag() }
            }
            .onDisappear { endInterruptedDrag() }
    }

    private func endInterruptedDrag() {
        if hasOpenScrub {
            hasOpenScrub = false
            viewModel.abandonTimelineDrag()
        }
        endHold()
    }

    private func endHold() {
        guard isHeld else { return }
        isHeld = false
        viewModel.touchControlPressChanged(false)
    }
}
#endif
