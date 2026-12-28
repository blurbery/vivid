#if os(iOS)
import SwiftUI
import UIKit

/// The guide's clock, and the half hours running out from it.
@MainActor
final class LivePhoneGuideHeader: UIView {
    private let clock = UILabel()
    private let ahead = UILabel()
    private let lane = UIView()
    private let track = UIView()
    private var marks: [Int: UILabel] = [:]
    private var spareMarks: [UILabel] = []
    private var metrics: LivePhoneGuideMetrics?
    private var fonts: LivePhoneGuideFonts?
    /// Half hours between marks: every one, or every hour with large text.
    private var stride = 1
    private var firstShown = Int.min
    private var clockText = ""
    private var aheadText = ""

    weak var guide: LivePhoneGuideView?

    private static let halfHour: TimeInterval = 1800
    private static let step = CGFloat(halfHour / 60) * LivePhoneGuideMetrics.pointsPerMinute

    override init(frame: CGRect) {
        super.init(frame: frame)
        lane.clipsToBounds = true
        lane.addSubview(track)
        addSubview(lane)
        addSubview(clock)
        addSubview(ahead)
        clock.textColor = LivePhoneGuideInk.primary
        clock.adjustsFontSizeToFitWidth = true
        clock.minimumScaleFactor = 0.7
        ahead.textColor = LivePhoneGuideInk.secondary
        isAccessibilityElement = true
        accessibilityTraits = [.button, .adjustable, .header]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Starts again at a new size, base or time format.
    func reset(metrics: LivePhoneGuideMetrics, fonts: LivePhoneGuideFonts, base: Date) {
        self.metrics = metrics
        self.fonts = fonts
        for mark in marks.values { retire(mark) }
        marks.removeAll()
        firstShown = .min
        clockText = ""
        aheadText = ""
        clock.font = fonts.clock
        ahead.font = fonts.mark
        clock.textAlignment = metrics.isRightToLeft ? .right : .left
        ahead.textAlignment = clock.textAlignment
        let laneWidth = metrics.lineWidthAvailable
        lane.frame = metrics.place(CGRect(x: metrics.timeStart, y: 0, width: laneWidth, height: metrics.headerHeight), in: metrics.width)
        track.bounds = CGRect(x: 0, y: 0, width: 0, height: metrics.headerHeight)
        track.center = CGPoint(x: metrics.isRightToLeft ? laneWidth : 0, y: metrics.headerHeight / 2)
        let sample = LivePhoneText.time(base.addingTimeInterval(Self.halfHour)) as NSString
        stride = sample.size(withAttributes: [.font: fonts.mark]).width > Self.step - 8 ? 2 : 1
        layoutClock()
    }

    func show(_ moment: LivePhoneGuideMoment, animated: Bool) {
        guard let metrics, let fonts else { return }
        let shift = moment.position(moment.moment)
        track.transform = CGAffineTransform(translationX: metrics.isRightToLeft ? shift : -shift, y: 0)
        showMarks(moment, shift: shift, metrics: metrics, fonts: fonts, animated: animated)
        let time = guide?.timeText(moment.moment) ?? LivePhoneText.time(moment.moment)
        if time != clockText {
            clockText = time
            clock.text = time
        }
        let words = moment.isTurned ? LivePhoneText.ahead(moment.moment, now: moment.now) : ""
        if words != aheadText {
            let isEmptied = words.isEmpty != aheadText.isEmpty
            aheadText = words
            ahead.text = words
            if isEmptied { layoutClock() }
        }
    }

    /// The clock stands in the middle, and moves up for the line under it.
    private func layoutClock() {
        guard let metrics, let fonts else { return }
        let clockHeight = (fonts.clock.pointSize * 1.1).rounded(.up)
        let aheadHeight = max(14, fonts.mark.lineHeight.rounded(.up))
        let total = aheadText.isEmpty ? clockHeight : clockHeight + aheadHeight
        let top = ((metrics.headerHeight - total) / 2).rounded()
        let width = metrics.columnEnd - metrics.columnStart
        clock.frame = metrics.place(CGRect(x: metrics.columnStart, y: top, width: width, height: clockHeight), in: metrics.width)
        ahead.frame = metrics.place(CGRect(x: metrics.columnStart, y: top + clockHeight, width: width, height: aheadHeight), in: metrics.width)
    }

    /// Half hours that have gone by fade as they reach the clock.
    private func showMarks(_ moment: LivePhoneGuideMoment, shift: CGFloat, metrics: LivePhoneGuideMetrics, fonts: LivePhoneGuideFonts, animated: Bool) {
        let place = shift / Self.step
        let first = Int((place - 0.02).rounded(.up))
        let last = Int(((shift + metrics.lineWidthAvailable) / Self.step).rounded(.up))
        // One mark stays behind the first to fade out.
        let range = (first - 1)...max(first, last)
        for (index, mark) in marks where !range.contains(index) {
            marks[index] = nil
            retire(mark)
        }
        for index in range where index % stride == 0 && marks[index] == nil {
            let mark = spareMarks.popLast() ?? UILabel()
            mark.font = fonts.mark
            mark.textColor = LivePhoneGuideInk.tertiary
            let date = moment.base.addingTimeInterval(Double(index) * Self.halfHour)
            mark.text = guide?.timeText(date) ?? LivePhoneText.time(date)
            let width = ceil(mark.intrinsicContentSize.width)
            let x = CGFloat(index) * Self.step
            mark.frame = CGRect(x: metrics.isRightToLeft ? -x - width : x, y: 0, width: width, height: metrics.headerHeight)
            mark.alpha = index < first ? 0 : 1
            mark.isHidden = false
            if mark.superview == nil { track.addSubview(mark) }
            marks[index] = mark
        }
        guard first != firstShown else { return }
        firstShown = first
        for (index, mark) in marks {
            let alpha: CGFloat = index < first ? 0 : 1
            guard mark.alpha != alpha else { continue }
            if animated {
                UIView.animate(withDuration: 0.2, delay: 0, options: [.allowUserInteraction]) { mark.alpha = alpha }
            } else {
                mark.alpha = alpha
            }
        }
    }

    private func retire(_ mark: UILabel) {
        mark.layer.removeAllAnimations()
        mark.isHidden = true
        spareMarks.append(mark)
    }

    // MARK: VoiceOver

    override var accessibilityLabel: String? {
        get { String(localized: "Guide Time", comment: "VoiceOver name of the Live guide's clock") }
        set { super.accessibilityLabel = newValue }
    }

    override var accessibilityValue: String? {
        get { aheadText.isEmpty ? clockText : "\(clockText), \(aheadText)" }
        set { super.accessibilityValue = newValue }
    }

    override var accessibilityHint: String? {
        get { aheadText.isEmpty ? nil : String(localized: "Double-tap to go back to now") }
        set { super.accessibilityHint = newValue }
    }

    override func accessibilityActivate() -> Bool {
        guide?.goHome()
        return true
    }

    override func accessibilityIncrement() { guide?.turn(by: Self.halfHour) }
    override func accessibilityDecrement() { guide?.turn(by: -Self.halfHour) }
}

/// The last row: Add Channel, and how many of the ten are taken.
@MainActor
final class LivePhoneAddRow: UIView {
    private let icon = UIImageView()
    private let label = UILabel()
    private let count = UILabel()
    private let line = CAGradientLayer()
    var activate: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        icon.contentMode = .center
        line.cornerRadius = 1
        line.colors = [LivePhoneGuideInk.lineNow.cgColor, UIColor(white: 1, alpha: 0.06).cgColor]
        layer.addSublayer(line)
        addSubview(icon)
        addSubview(label)
        addSubview(count)
        label.text = String(localized: "Add Channel")
        count.textColor = LivePhoneGuideInk.secondary
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(channels: Int, metrics: LivePhoneGuideMetrics, fonts: LivePhoneGuideFonts) {
        let isFirst = channels == 0
        let font = isFirst ? fonts.addFirst : fonts.add
        let ink = isFirst ? UIColor.white : LivePhoneGuideInk.body
        let height = metrics.rowHeight
        icon.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: font.pointSize * 0.95, weight: .medium))
        icon.tintColor = ink
        label.font = font
        label.textColor = ink
        count.font = fonts.mark
        count.text = isFirst ? nil : String(localized: "\(channels) of \(LiveStore.maxChannels)")
        let iconSize = (font.pointSize * 1.125).rounded()
        icon.frame = metrics.place(CGRect(x: metrics.columnStart, y: 0, width: iconSize, height: height), in: metrics.width)
        let labelStart = metrics.columnStart + iconSize + 9
        // The count, or the line, starts where time does.
        let labelWidth = min(ceil(label.intrinsicContentSize.width), metrics.timeStart - labelStart - 6)
        label.frame = metrics.place(CGRect(x: labelStart, y: 0, width: labelWidth, height: height), in: metrics.width)
        count.frame = metrics.place(CGRect(
            x: metrics.timeStart, y: 0, width: ceil(count.intrinsicContentSize.width), height: height
        ), in: metrics.width)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.isHidden = !isFirst
        line.startPoint = CGPoint(x: metrics.isRightToLeft ? 1 : 0, y: 0.5)
        line.endPoint = CGPoint(x: metrics.isRightToLeft ? 0 : 1, y: 0.5)
        line.frame = metrics.place(CGRect(
            x: metrics.timeStart, y: (height - LivePhoneGuideMetrics.lineWidth) / 2,
            width: metrics.lineWidthAvailable, height: LivePhoneGuideMetrics.lineWidth
        ), in: metrics.width)
        CATransaction.commit()
        accessibilityLabel = label.text
        accessibilityValue = count.text
    }

    override func accessibilityActivate() -> Bool {
        activate()
        return true
    }
}
#endif
