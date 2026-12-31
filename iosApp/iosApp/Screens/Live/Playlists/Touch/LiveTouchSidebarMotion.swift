#if os(iOS)
import CoreGraphics
import Foundation

/// Where Live's sidebar stands on a touch page, closed and open, in points
/// from the page's leading edge. Mirroring for a right-to-left page is done
/// by whoever draws it.
struct LiveTouchSidebarMetrics: Equatable {
    /// The slim capsule that says there's something to open.
    var grabber: CGRect
    /// The open panel.
    var panel: CGRect
    var radius: CGFloat
    /// From the panel's top to its first row, which clears the status bar.
    var contentTop: CGFloat
    /// Where a drag from the edge may start.
    var edge: CGRect

    static let grabberSize = CGSize(width: 6, height: 72)
    /// How wide the handle is to a finger, whatever it looks.
    static let hitWidth: CGFloat = 32
    /// How far inside the open panel's far edge the grabber rests, to be
    /// dragged back.
    static let grabberRest: CGFloat = 4.5
    static let edgeWidth: CGFloat = 18

    /// - Parameters:
    ///   - size: the whole window.
    ///   - leading: what the page keeps clear at its leading edge, such as
    ///     the iPhone Duo's strip or a camera housing in landscape.
    ///   - guideTop: the top of the guide, and `rowsTop` of its first row.
    ///   - isWide: iPad and the open Duo's layout.
    ///   - isPhone: an iPhone's own screen, whose corners the panel follows.
    init(size: CGSize, leading: CGFloat, safeTop: CGFloat, guideTop: CGFloat, rowsTop: CGFloat, isWide: Bool, isPhone: Bool) {
        let margin: CGFloat = isWide ? 8 : 6
        let design: CGFloat = !isWide ? 312 : size.width < LiveWideLayout.compactWidth ? 300 : 320
        // A narrow window keeps some of the page in reach beside the panel.
        let width = max(200, min(design, size.width - leading - margin - 44))
        panel = CGRect(x: leading + margin, y: margin, width: width, height: max(0, size.height - margin * 2))
        radius = isPhone && !isWide ? 49 : 30
        contentTop = isWide ? max(38, safeTop + 14 - margin) : max(20, safeTop + 2 - margin)
        // Centred on the guide's rows, clear of the tab bar under them.
        let clear: CGFloat = isWide ? 60 : 90
        let middle = rowsTop + max(0, size.height - rowsTop - clear) / 2
        let grab = Self.grabberSize
        grabber = CGRect(x: leading + (isWide ? 3 : 2), y: (middle - grab.height / 2).rounded(), width: grab.width, height: grab.height)
        edge = CGRect(x: leading, y: guideTop, width: Self.edgeWidth, height: max(0, size.height - guideTop))
    }

    /// Where a finger takes the handle: around the grabber, and never past
    /// the page's leading edge, so all of it is in reach in the margin.
    func hitArea(around grabber: CGRect) -> CGRect {
        let spare = (Self.hitWidth - grabber.width) / 2
        var area = grabber.insetBy(dx: -spare, dy: -10)
        area.origin.x = max(edge.minX, area.minX)
        return area
    }

    /// How far a finger travels to open it all the way.
    var travel: CGFloat { max(1, panel.width - grabber.width) }
}

/// The sidebar part-way open. One number, `p`, runs from 0 (the grabber) to
/// 1 (the panel), and everything drawn follows from it.
struct LiveTouchSidebarFrame: Equatable {
    /// The glass: the grabber's own shape, grown.
    var glass: CGRect
    var radius: CGFloat
    var grabber: CGRect
    var glassOpacity: CGFloat
    var shadowOpacity: CGFloat
    var contentOpacity: CGFloat
    /// The contents settle this far from the leading side.
    var contentShift: CGFloat

    init(_ metrics: LiveTouchSidebarMetrics, p: CGFloat) {
        let e = max(0, p)
        let grab = metrics.grabber, panel = metrics.panel
        // Height runs ahead of width, so it's a tall pill well before it's
        // wide: it opens out of the grabber, and doesn't slide in.
        let ahead = min(1, e / 0.62)
        let tall = 1 - pow(1 - ahead, 3)
        let width = Self.mix(grab.width, panel.width, e)
        let height = Self.mix(grab.height, panel.height, tall)
        let x = Self.mix(grab.minX, panel.minX, min(1, e * 2.5))
        let y = Self.mix(grab.minY, panel.minY, tall)
        glass = CGRect(x: x, y: y, width: width, height: height)
        // Its corners grow with it, never rounder than a capsule.
        radius = min(width / 2, Self.mix(grab.width / 2, metrics.radius, min(1, e * 1.6)))
        // The grabber stays on the glass's far edge: where the finger is.
        let rest = Self.mix(0, LiveTouchSidebarMetrics.grabberRest, min(1, e * 4))
        grabber = CGRect(x: x + width - grab.width - rest, y: grab.minY, width: grab.width, height: grab.height)
        glassOpacity = Self.ramp(e, 0, 0.1)
        shadowOpacity = Self.ramp(e, 0.05, 0.5)
        contentOpacity = Self.ramp(e, 0.42, 0.9)
        contentShift = -16 * (1 - min(1, e))
    }

    private static func mix(_ from: CGFloat, _ to: CGFloat, _ part: CGFloat) -> CGFloat { from + (to - from) * part }

    private static func ramp(_ value: CGFloat, _ from: CGFloat, _ to: CGFloat) -> CGFloat {
        min(1, max(0, (value - from) / (to - from)))
    }
}

/// The spring that opens and closes the sidebar. It starts at the finger's
/// speed, can be sent the other way at any moment, and closes without a
/// bounce.
struct LiveTouchSidebarSpring: Equatable {
    var p: CGFloat
    /// In `p` a second.
    var velocity: CGFloat
    var target: CGFloat

    static let response: Double = 0.44
    static let openDamping: Double = 0.86

    var isSettled: Bool { abs(p - target) < 0.0012 && abs(velocity) < 0.02 }

    /// Moves it on by `seconds`. Long frames are taken in small steps, so a
    /// dropped frame can't throw it.
    mutating func advance(by seconds: Double) {
        let stiffness = 2 * Double.pi / Self.response
        let damping = target > 0.5 ? Self.openDamping : 1
        var left = min(0.1, max(0, seconds))
        while left > 0 {
            let step = min(left, 1.0 / 480)
            left -= step
            let pull = -stiffness * stiffness * Double(p - target) - 2 * damping * stiffness * Double(velocity)
            velocity += CGFloat(pull * step)
            p += velocity * CGFloat(step)
        }
        if isSettled {
            p = target
            velocity = 0
        }
    }

    /// Where a drag that ends here settles: where it is, plus 0.16 s of its
    /// speed.
    static func target(p: CGFloat, velocity: CGFloat) -> CGFloat {
        p + velocity * 0.16 > 0.5 ? 1 : 0
    }

    /// A finger's travel as `p`. Past fully open it gives a little.
    static func dragged(from start: CGFloat, by travel: CGFloat, over length: CGFloat) -> CGFloat {
        let p = start + travel / length
        return max(0, p > 1 ? 1 + (p - 1) * 0.12 : p)
    }
}
#endif
