#if os(tvOS)
import SwiftUI

/// Round from the end of either guide to its top.
///
/// Holding Down stops at the last channel, and so does a swipe or a run of
/// quick presses. One more press, made once the box has stood still, goes to
/// the first. There's no way round from the top: Up from there is the top bar.
struct TVLiveLoop {
    /// How long Down has to have been left alone.
    static let rest: TimeInterval = 0.3
    /// What's kept clear under the last row, for the words that say so.
    static let room: CGFloat = 44

    private var last = -TimeInterval.infinity

    /// Whether this step of Down may go round: a press of its own, and not one
    /// of a held button's or a swipe. Told of every step, any other way too, as
    /// the box has to have stood still.
    mutating func takes(isPress: Bool, at time: TimeInterval) -> Bool {
        defer { last = time }
        return isPress && time - last >= Self.rest
    }
}

/// What the end of a long guide says.
struct TVLiveLoopHint: View {
    let isShown: Bool

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "arrow.up.to.line").font(.system(size: 22, weight: .semibold))
            Text("Press Down again for the top", comment: "Live on Apple TV: under the last channel. Another press of Down on the remote goes to the first")
                .font(.system(size: 24, weight: .medium))
        }
        .lineLimit(1)
        .foregroundStyle(Color.white.opacity(0.6))
        .frame(height: TVLiveLoop.room)
        .padding(.bottom, 16)
        .opacity(isShown ? 1 : 0)
        .animation(.easeOut(duration: 0.2), value: isShown)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
