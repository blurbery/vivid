import SwiftUI

/// Lays children out left to right at their ideal sizes, wrapping onto a new
/// line when the next one wouldn't fit. With `centresLines` each line is
/// centred in the width. A child wider than the width is held to it.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var centresLines = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let availableWidth = proposal.width ?? .infinity
        let arrangement = arrange(subviews, availableWidth: availableWidth)
        return CGSize(width: min(arrangement.size.width, availableWidth), height: arrangement.size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = arrange(subviews, availableWidth: bounds.width)
        for (index, subview) in subviews.enumerated() {
            let origin = arrangement.origins[index]
            guard centresLines else {
                subview.place(
                    at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                    proposal: ProposedViewSize(arrangement.sizes[index])
                )
                continue
            }
            let lineWidth = arrangement.lineWidths[arrangement.lines[index]]
            subview.place(
                at: CGPoint(x: bounds.minX + origin.x + (bounds.width - lineWidth) / 2, y: bounds.minY + origin.y),
                proposal: ProposedViewSize(arrangement.sizes[index])
            )
        }
    }

    private struct Arrangement {
        var origins: [CGPoint] = []
        var sizes: [CGSize] = []
        /// The line each child is on, and how wide each line is.
        var lines: [Int] = []
        var lineWidths: [CGFloat] = [0]
        var size: CGSize = .zero
    }

    /// Where each child goes, and the size of the whole.
    private func arrange(_ subviews: Subviews, availableWidth: CGFloat) -> Arrangement {
        var result = Arrangement()
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            // A child wider than the line is held to it, so it can't run out
            // of the layout.
            if size.width > availableWidth {
                size.width = availableWidth
                size.height = subview.sizeThatFits(ProposedViewSize(width: availableWidth, height: nil)).height
            }
            if x > 0 && x + size.width > availableWidth {
                y += lineHeight + spacing
                x = 0
                lineHeight = 0
                result.lineWidths.append(0)
            }
            result.origins.append(CGPoint(x: x, y: y))
            result.sizes.append(size)
            result.lines.append(result.lineWidths.count - 1)
            result.lineWidths[result.lineWidths.count - 1] = x + size.width
            widest = max(widest, x + size.width)
            lineHeight = max(lineHeight, size.height)
            x += size.width + spacing
        }
        result.size = CGSize(width: max(widest, 0), height: y + lineHeight)
        return result
    }
}
