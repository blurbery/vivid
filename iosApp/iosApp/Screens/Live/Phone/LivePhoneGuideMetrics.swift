#if os(iOS)
import SwiftUI
import UIKit

/// The guide's sizes and type at the viewer's text size. At the default size
/// they're the design's own.
struct LivePhoneGuideMetrics: Equatable {
    /// How much line a minute takes.
    static let pointsPerMinute: CGFloat = 2.5
    /// How far ahead of now the clock turns.
    static let furthestTurn: TimeInterval = 25 * 3600
    /// How far ahead a row asks for titles. It asks again when it has less
    /// than an hour to spare past the end of the line at the furthest turn.
    static let loadsAhead: TimeInterval = Double(LiveStore.hoursAsked) * 3600
    static let textInset: CGFloat = 16
    static let lineGap: CGFloat = 8
    static let lineWidth: CGFloat = 2
    static let ringSize: CGFloat = 14
    /// Between the end of what's on now and the start of its line.
    static let ringInset: CGFloat = 9
    static let capRadius: CGFloat = 20
    /// Room under the last row for the tab bar.
    static let bottomRoom: CGFloat = 104

    let width: CGFloat
    /// The iPhone Duo's strip, when it stands on the leading side.
    let leading: CGFloat
    /// Where time starts, from the leading edge.
    let timeStart: CGFloat
    let rowHeight: CGFloat
    let headerHeight: CGFloat
    let nameTop: CGFloat = 11
    let nameHeight: CGFloat
    let titleTop: CGFloat
    let titleHeight: CGFloat
    let typeSize: DynamicTypeSize
    let isRightToLeft: Bool

    init(width: CGFloat, leading: CGFloat, timeStart: CGFloat, isShort: Bool, typeSize: DynamicTypeSize, isRightToLeft: Bool) {
        self.width = width
        self.leading = leading
        self.timeStart = timeStart
        self.typeSize = typeSize
        self.isRightToLeft = isRightToLeft
        nameHeight = max(16, Self.name.lineHeight(for: typeSize))
        titleHeight = max(22, Self.title.lineHeight(for: typeSize) + 3)
        titleTop = nameTop + nameHeight + 1
        rowHeight = titleTop + titleHeight + (isShort ? 10 : 12)
        headerHeight = max(50, Self.clock.lineHeight(for: typeSize) + Self.mark.lineHeight(for: typeSize) + 4)
    }

    var lineWidthAvailable: CGFloat { max(0, width - timeStart) }
    /// The furthest moment the line can show while the clock stands at now.
    var reach: TimeInterval {
        Self.furthestTurn + Double((lineWidthAvailable + 80) / Self.pointsPerMinute) * 60
    }
    var columnStart: CGFloat { leading + Self.textInset }
    /// What's on now ends where its ring does.
    var columnEnd: CGFloat { timeStart - Self.ringInset }

    /// Mirrors a frame laid out from the leading edge in `container` points.
    func place(_ frame: CGRect, in container: CGFloat) -> CGRect {
        guard isRightToLeft else { return frame }
        return CGRect(x: container - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
    }

    // MARK: Type

    static let clock = VividTextStyle(size: 24, weight: .bold)
    static let mark = VividTextStyle(size: 12, weight: .medium)
    static let name = VividTextStyle(size: 13, weight: .medium)
    static let nameTuned = VividTextStyle(size: 13, weight: .semibold)
    static let title = VividTextStyle(size: 15, weight: .semibold)
    static let later = VividTextStyle(size: 14, weight: .medium)
    static let add = VividTextStyle(size: 16, weight: .medium)
    static let addFirst = VividTextStyle(size: 16, weight: .semibold)

    /// Every digit in the guide is the same width, so nothing jitters as the
    /// clock turns.
    func font(_ style: VividTextStyle) -> UIFont {
        let weight: UIFont.Weight = switch style.weight {
        case .bold?: .bold
        case .semibold?: .semibold
        default: .medium
        }
        return .monospacedDigitSystemFont(ofSize: style.scaledSize(for: typeSize), weight: weight)
    }
}

enum LivePhoneGuideInk {
    static let primary = UIColor(Color.vividTextPrimary)
    static let strong = UIColor(Color.vividTextStrong)
    static let body = UIColor(Color.vividTextBody)
    static let secondary = UIColor(Color.vividSecondaryText)
    static let tertiary = UIColor(Color.vividTextTertiary)
    static let lineLater = UIColor(white: 1, alpha: 0.17)
    static let lineNow = UIColor(white: 1, alpha: 0.42)
    static let ringTrack = UIColor(white: 1, alpha: 0.24)
}

/// The design's one curve, and the few ways the guide moves.
enum LivePhoneMotion {
    static var curve: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.22, 0.8, 0.24, 1) }
    static let animation = Animation.timingCurve(0.22, 0.8, 0.24, 1, duration: 0.4)

    static func run(_ layer: CALayer, _ keyPath: String, from: CGFloat, to: CGFloat, duration: CFTimeInterval,
                    delay: CFTimeInterval = 0, key: String? = nil) {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = curve
        if delay > 0 {
            animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
            animation.fillMode = .backwards
        }
        layer.add(animation, forKey: key ?? keyPath)
    }
}
#endif
