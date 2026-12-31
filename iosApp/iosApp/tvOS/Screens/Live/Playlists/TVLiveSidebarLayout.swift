#if os(tvOS)
import CoreGraphics

/// Where the sidebar's glass is at one moment of opening, on the 1920 by
/// 1080 screen. One number runs from 0, the grabber at the page's leading
/// edge, to 1, the open panel, and the glass is the grabber's own shape
/// grown: its width follows that number, its height runs ahead, so it is a
/// tall pill well before it is wide and reads as opening out of the grabber
/// rather than sliding in. These are the approved design's own sums.
struct TVLiveSidebarLayout: Equatable {
    static let screen = CGSize(width: 1920, height: 1080)
    static let panel = CGRect(x: 40, y: 40, width: 480, height: 1000)
    static let panelRadius: CGFloat = 44
    /// The guide's top on the page: `TVLiveModel.canvasFrame`'s, repeated
    /// so these sums can be done off the main actor.
    static let guideTop: CGFloat = 498
    /// The grabber's own opacity at rest, and while Left would open it.
    static let grabberRest = 0.3
    static let grabberNear = 0.62

    /// The grabber at rest: centred on the guide's rows, not on the screen,
    /// because that is where a Left press comes from.
    static let grabber: CGRect = {
        let rowsTop = guideTop + LiveGuideMetrics.television.headerHeight
        let middle = rowsTop + (screen.height - rowsTop) / 2 + 8
        return CGRect(x: 24, y: (middle - 36).rounded(), width: 8, height: 72)
    }()

    /// The glass.
    let glass: CGRect
    let radius: CGFloat
    /// The glass fades in over the first tenth, its shadow over the first
    /// half.
    let glassOpacity: CGFloat
    let shadowOpacity: CGFloat
    /// What's in the panel is laid out at its final size and revealed, never
    /// squeezed. It settles this far from the leading side.
    let contentOpacity: CGFloat
    let contentShift: CGFloat
    /// The grabber stays on the glass's leading edge the whole way, and
    /// melts into it as the panel opens: nothing drags on Apple TV.
    let grabberFrame: CGRect
    /// A share of the grabber's own opacity at rest.
    let grabberOpacity: CGFloat

    /// `pageTop` is where the page's own top edge is on the screen. The
    /// grabber belongs to the guide's rows and goes where the page goes; the
    /// open panel keeps its margins from the screen's edges.
    init(progress: CGFloat, pageTop: CGFloat = 0) {
        let grabber = Self.grabber, panel = Self.panel.offsetBy(dx: 0, dy: -pageTop)
        let open = max(0, progress)
        let ahead = min(1, open / 0.62)
        // Eased out, and at full height when the number reaches 0.62.
        let height = 1 - (1 - ahead) * (1 - ahead) * (1 - ahead)
        let width = Self.between(grabber.width, panel.width, open)
        let x = Self.between(grabber.minX, panel.minX, min(1, open * 2.5))
        glass = CGRect(x: x, y: Self.between(grabber.minY, panel.minY, height), width: width,
                       height: Self.between(grabber.height, panel.height, height))
        // The grabber's round ends grow into the panel's corners, and are
        // never more than half its width.
        radius = min(width / 2, Self.between(grabber.width / 2, Self.panelRadius, min(1, open * 1.6)))
        glassOpacity = Self.ramp(open, 0, 0.1)
        shadowOpacity = Self.ramp(open, 0.05, 0.5)
        contentOpacity = Self.ramp(open, 0.42, 0.9)
        contentShift = -16 * (1 - min(1, open))
        let inset = Self.between(0, 10, min(1, open * 4))
        grabberFrame = CGRect(x: x + width - grabber.width - inset, y: grabber.minY, width: grabber.width, height: grabber.height)
        grabberOpacity = open > 0 ? 1 - Self.ramp(open, 0.55, 0.95) : 1
    }

    private static func between(_ from: CGFloat, _ to: CGFloat, _ share: CGFloat) -> CGFloat {
        from + (to - from) * share
    }

    private static func ramp(_ value: CGFloat, _ from: CGFloat, _ to: CGFloat) -> CGFloat {
        min(1, max(0, (value - from) / (to - from)))
    }
}
#endif
