import SwiftUI

/// One of multiview's layouts as a small drawing of the screen: its lines are
/// where the pictures meet, so it follows how many there are.
struct LiveMultiviewLayoutIcon: View {
    let style: LiveMultiviewLayout.Style
    let count: Int
    /// The small ones stand under the large one, as on an upright iPhone.
    var isUpright = false
    let height: CGFloat

    var body: some View {
        let line = height * 0.092
        Lines(style: style, count: count, isUpright: isUpright)
            .stroke(style: StrokeStyle(lineWidth: line, lineJoin: .round))
            .overlay { RoundedRectangle(cornerRadius: height * 0.19, style: .continuous).stroke(lineWidth: line) }
            .padding(line / 2)
            .frame(width: height * 34 / 24, height: height)
            // The large one is where the app begins to read.
            .flipsForRightToLeftLayoutDirection(true)
            .accessibilityHidden(true)
    }

    private struct Lines: Shape {
        let style: LiveMultiviewLayout.Style
        let count: Int
        let isUpright: Bool

        /// From and to, each as a share of the screen.
        private var lines: [(CGPoint, CGPoint)] {
            func down(_ x: CGFloat, _ top: CGFloat = 0, _ bottom: CGFloat = 1) -> (CGPoint, CGPoint) { (CGPoint(x: x, y: top), CGPoint(x: x, y: bottom)) }
            func across(_ y: CGFloat, _ left: CGFloat = 0) -> (CGPoint, CGPoint) { (CGPoint(x: left, y: y), CGPoint(x: 1, y: y)) }
            let small = max(1, count - 1)
            switch (style, isUpright) {
            case (.even, false) where count < 3: return [down(0.5)]
            case (.even, true) where count < 3: return [across(0.5)]
            case (.even, _): return [across(0.5), down(0.5, 0, count == 3 ? 0.5 : 1)]
            case (.large, false): return [down(0.66)] + (1..<small).map { across(CGFloat($0) / CGFloat(small), 0.66) }
            case (.large, true): return [across(0.7)] + (1..<small).map { down(CGFloat($0) / CGFloat(small), 0.7) }
            }
        }

        func path(in rect: CGRect) -> Path {
            Path { path in
                for (from, to) in lines {
                    path.move(to: CGPoint(x: rect.minX + from.x * rect.width, y: rect.minY + from.y * rect.height))
                    path.addLine(to: CGPoint(x: rect.minX + to.x * rect.width, y: rect.minY + to.y * rect.height))
                }
            }
        }
    }
}
