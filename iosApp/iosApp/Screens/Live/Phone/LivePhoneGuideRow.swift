#if os(iOS)
import SwiftUI
import UIKit

/// The guide's fonts at one text size, made once.
@MainActor
final class LivePhoneGuideFonts {
    let clock, mark, name, nameTuned, title, later, add, addFirst: UIFont

    init(_ metrics: LivePhoneGuideMetrics) {
        clock = metrics.font(LivePhoneGuideMetrics.clock)
        mark = metrics.font(LivePhoneGuideMetrics.mark)
        name = metrics.font(LivePhoneGuideMetrics.name)
        nameTuned = metrics.font(LivePhoneGuideMetrics.nameTuned)
        title = metrics.font(LivePhoneGuideMetrics.title)
        later = metrics.font(LivePhoneGuideMetrics.later)
        add = metrics.font(LivePhoneGuideMetrics.add)
        addFirst = metrics.font(LivePhoneGuideMetrics.addFirst)
    }
}

/// Where the clock stands: one value every row draws from.
struct LivePhoneGuideMoment {
    /// Where the guide's line is measured from.
    let base: Date
    let now: Date
    let moment: Date
    let isTurned: Bool

    /// Points from `base` to `date` along the line.
    func position(_ date: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(base) / 60) * LivePhoneGuideMetrics.pointsPerMinute
    }
}

/// One channel. What's on stands beside its name, a line runs out of it for as
/// long as it has left, and what follows sits on that line at its real start.
///
/// Turning the clock only moves `track`. Its titles are drawn once and reused,
/// and only those near the screen exist.
@MainActor
final class LivePhoneGuideRow: UIView {
    let channelID: String
    private(set) var state: LivePhoneGuideRowState
    private(set) var timeline = LivePhoneTimeline(programmes: [])

    private let name = UILabel()
    private let meta = UILabel()
    private let ring = LivePhoneRingView()
    private var title = UILabel()
    private var leavingTitle = UILabel()
    /// Clips the line where time starts.
    private let lane = UIView()
    /// Everything on the line, moved as one.
    let track = UIView()
    private let waitingLine = CAGradientLayer()

    private var metrics: LivePhoneGuideMetrics
    private var fonts: LivePhoneGuideFonts
    /// The title on at the clock's moment, by its place in `timeline`.
    private var current: Int?
    private var items: [Int: LivePhoneGuideItem] = [:]
    private var spareItems: [LivePhoneGuideItem] = []
    private var visible: ClosedRange<Int>?
    private var isTuned = false
    private var isTurned = false
    private var lastMoment: LivePhoneGuideMoment?
    private var metaKey = ""

    weak var guide: LivePhoneGuideView?

    init(state: LivePhoneGuideRowState, metrics: LivePhoneGuideMetrics, fonts: LivePhoneGuideFonts) {
        self.state = state
        self.metrics = metrics
        self.fonts = fonts
        channelID = state.id
        super.init(frame: .zero)
        lane.clipsToBounds = true
        lane.isUserInteractionEnabled = false
        lane.addSubview(track)
        waitingLine.isHidden = true
        waitingLine.cornerRadius = 1
        lane.layer.addSublayer(waitingLine)
        addSubview(lane)
        for label in [title, leavingTitle, name, meta] {
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
        }
        leavingTitle.alpha = 0
        addSubview(ring)
        name.textColor = LivePhoneGuideInk.secondary
        meta.textColor = LivePhoneGuideInk.secondary
        title.textColor = LivePhoneGuideInk.strong
        isAccessibilityElement = true
        accessibilityTraits = [.button, .adjustable]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Content

    /// Takes a new timetable, options or size. Drawing follows with the next
    /// `show`.
    func apply(state: LivePhoneGuideRowState, timeline: LivePhoneTimeline, metrics: LivePhoneGuideMetrics, fonts: LivePhoneGuideFonts) {
        self.state = state
        self.timeline = timeline
        self.metrics = metrics
        self.fonts = fonts
        items.values.forEach(recycle)
        items.removeAll(keepingCapacity: true)
        visible = nil
        current = nil
        metaKey = ""
        layoutFrames()
    }

    /// Drops what's over and adds what has come within reach, leaving
    /// everything on screen where it is. False when the row has to start
    /// again instead.
    func extend(with later: [LiveProgramme]) -> Bool {
        guard let current else { return false }
        var next = timeline
        guard let gone = next.extend(with: later), current >= gone, current - gone < later.count else { return false }
        timeline = next
        guard gone > 0 else { return true }
        self.current = current - gone
        metaKey = ""
        var kept: [Int: LivePhoneGuideItem] = [:]
        for (place, item) in items {
            if place >= gone { kept[place - gone] = item } else { recycle(item) }
        }
        items = kept
        if let visible { self.visible = max(0, visible.lowerBound - gone)...max(0, visible.upperBound - gone) }
        return true
    }

    /// The channel is playing, at times of its own, and they or the title
    /// changed. What stands on the line stays drawn, and the next title steps
    /// into the column as it does when the clock reaches it. False when the
    /// row has to start again instead.
    func follow(_ titles: [LiveProgramme], state next: LivePhoneGuideRowState) -> Bool {
        guard let current, let first = titles.first, let place = timeline.programmes.firstIndex(where: { $0.id == first.id }),
              place == current || place == current + 1 else { return false }
        let line = Array(timeline.programmes.dropFirst(place))
        guard zip(line, titles).allSatisfy({ $0.id == $1.id }) else { return false }
        if place != current { step(to: place, animated: !UIAccessibility.isReduceMotionEnabled) }
        guard extend(with: titles) else { return false }
        state = next
        // Only a title with other times than it was drawn at is drawn again.
        for (index, item) in items where line.indices.contains(index) && titles.indices.contains(index)
            && (line[index].start != titles[index].start || line[index].end != titles[index].end) {
            items[index] = nil
            recycle(item)
        }
        visible = nil
        metaKey = ""
        return true
    }

    private func layoutFrames() {
        let width = metrics.width
        name.text = state.channel.name
        name.font = isTuned ? fonts.nameTuned : fonts.name
        name.textAlignment = metrics.isRightToLeft ? .right : .left
        meta.font = fonts.mark
        meta.textAlignment = metrics.isRightToLeft ? .left : .right
        for label in [title, leavingTitle] {
            label.font = fonts.title
            label.textAlignment = metrics.isRightToLeft ? .right : .left
        }
        // Anchored where time starts, so a reveal can grow the lane's width
        // without moving what's in it.
        let laneWidth = metrics.lineWidthAvailable
        lane.layer.anchorPoint = CGPoint(x: metrics.isRightToLeft ? 1 : 0, y: 0)
        lane.bounds = CGRect(x: 0, y: 0, width: laneWidth, height: metrics.rowHeight)
        lane.center = CGPoint(x: metrics.isRightToLeft ? laneWidth : width - laneWidth, y: 0)
        // `track` may be turned already, so its frame can't be set.
        track.bounds = CGRect(x: 0, y: 0, width: 0, height: metrics.rowHeight)
        track.center = CGPoint(x: metrics.isRightToLeft ? laneWidth : 0, y: metrics.rowHeight / 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        waitingLine.frame = CGRect(x: 0, y: lineY, width: laneWidth, height: LivePhoneGuideMetrics.lineWidth)
        let bright = LivePhoneGuideInk.lineNow.cgColor
        let dim = UIColor(white: 1, alpha: 0.06).cgColor
        waitingLine.colors = [bright, dim]
        waitingLine.startPoint = CGPoint(x: metrics.isRightToLeft ? 1 : 0, y: 0.5)
        waitingLine.endPoint = CGPoint(x: metrics.isRightToLeft ? 0 : 1, y: 0.5)
        waitingLine.isHidden = !timeline.programmes.isEmpty
        CATransaction.commit()
        let size = LivePhoneGuideMetrics.ringSize
        ring.frame = metrics.place(CGRect(
            x: metrics.columnEnd - size, y: metrics.titleTop + (metrics.titleHeight - size) / 2, width: size, height: size
        ), in: width)
        if timeline.programmes.isEmpty { showStatus() }
    }

    private var lineY: CGFloat { metrics.titleTop + metrics.titleHeight / 2 - LivePhoneGuideMetrics.lineWidth / 2 }

    /// A channel with nothing to show says why, in the place of a title.
    private func showStatus() {
        title.layer.removeAllAnimations()
        title.alpha = 1
        title.text = statusText
        title.textColor = LivePhoneGuideInk.secondary
        title.frame = titleFrame(isTurned: true)
        leavingTitle.alpha = 0
        ring.isHidden = true
        meta.text = state.status == .failed ? String(localized: "Try Again") : nil
        layoutNameAndMeta()
    }

    var statusText: String {
        switch state.status {
        case .loading, .ready: ""
        case .failed: String(localized: "Couldn’t Load", comment: "A Live channel whose titles couldn't be loaded")
        case .unavailable: String(localized: "Unavailable", comment: "A Live channel the server no longer has")
        case .allWatched: String(localized: "All Watched", comment: "A Live channel set to Unwatched Only with nothing left to watch")
        case .empty: String(localized: "Nothing to Play", comment: "A Live channel with nothing in it that can play")
        }
    }

    // MARK: The clock

    /// Draws the row at a moment. It runs for every frame while the clock
    /// turns, so it moves the line and only touches text when a title begins
    /// or comes into view.
    func show(_ moment: LivePhoneGuideMoment, animated: Bool) {
        lastMoment = moment
        guard !timeline.programmes.isEmpty else { return }
        let shift = moment.position(moment.moment)
        track.transform = CGAffineTransform(translationX: metrics.isRightToLeft ? shift : -shift, y: 0)
        let index = timeline.index(at: moment.moment, near: current ?? 0) ?? 0
        let modeChanged = isTurned != moment.isTurned
        isTurned = moment.isTurned
        if index != current {
            step(to: index, animated: animated && current != nil)
        } else if modeChanged {
            title.frame = titleFrame(isTurned: isTurned)
        }
        materialise(around: index, moment: moment, shift: shift, animated: animated)
        if modeChanged {
            for (place, item) in items { colour(item, at: place, animated: true) }
        }
        showMeta(moment)
    }

    /// The time left and its ring, or the start once the clock is turned.
    private func showMeta(_ moment: LivePhoneGuideMoment) {
        guard let programme = currentProgramme else { return }
        let key: String
        if moment.isTurned {
            key = "s\(current ?? 0)"
        } else {
            let progress = Int((programme.progress(at: moment.now) * 100).rounded())
            key = "n\(current ?? 0).\(LivePhoneText.minutesLeft(programme, at: moment.now)).\(progress)"
        }
        guard key != metaKey else { return }
        metaKey = key
        ring.isHidden = moment.isTurned
        if moment.isTurned {
            meta.text = guide?.timeText(programme.start) ?? LivePhoneText.time(programme.start)
            layoutNameAndMeta()
        } else {
            ring.progress = programme.progress(at: moment.now)
            let minutes = LivePhoneText.minutesLeft(programme, at: moment.now)
            meta.text = LivePhoneText.left(minutes: minutes)
            // In a language or text size too long for both, the ring says
            // it's the time left and the name keeps its room.
            if !layoutNameAndMeta() {
                meta.text = LivePhoneText.length(minutes: minutes)
                layoutNameAndMeta()
            }
        }
    }

    /// False when the name lost room it needed.
    @discardableResult
    private func layoutNameAndMeta() -> Bool {
        let width = metrics.width
        let metaWidth = meta.text == nil ? 0 : ceil(meta.intrinsicContentSize.width)
        let designWidth = max(60, metrics.timeStart - metrics.leading - 92)
        let free = metrics.columnEnd - metrics.columnStart - metaWidth - 6
        let nameWidth = metaWidth == 0 ? metrics.columnEnd - metrics.columnStart : min(designWidth, max(40, free))
        name.frame = metrics.place(CGRect(x: metrics.columnStart, y: metrics.nameTop, width: nameWidth, height: metrics.nameHeight), in: width)
        meta.frame = metrics.place(CGRect(
            x: metrics.columnEnd - metaWidth, y: metrics.nameTop, width: metaWidth, height: metrics.nameHeight
        ), in: width)
        // A letter or two less is the design's own truncation.
        return nameWidth >= min(designWidth, ceil(name.intrinsicContentSize.width)) - 14
    }

    private func titleFrame(isTurned: Bool) -> CGRect {
        let end = isTurned ? metrics.timeStart - 12 : metrics.timeStart - 28
        return metrics.place(CGRect(
            x: metrics.columnStart, y: metrics.titleTop, width: end - metrics.columnStart, height: metrics.titleHeight
        ), in: metrics.width)
    }

    /// A title that begins leaves the line and steps into the column, and the
    /// one before it makes way. Turning back sends it to the line again.
    private func step(to index: Int, animated: Bool) {
        let forward = index > (current ?? -1)
        current = index
        let programme = timeline.programmes[index]
        if animated { swap(&title, &leavingTitle) }
        title.layer.removeAllAnimations()
        leavingTitle.layer.removeAllAnimations()
        title.text = LivePhoneText.rowTitle(programme, in: state.channel)
        title.textColor = isTuned ? .white : LivePhoneGuideInk.strong
        title.frame = titleFrame(isTurned: isTurned)
        title.alpha = 1
        leavingTitle.alpha = 0
        guard animated else { return }
        let side: CGFloat = metrics.isRightToLeft ? -1 : 1
        let toLine = side * (metrics.timeStart - metrics.columnStart)
        let away = side * -46
        LivePhoneMotion.run(title.layer, "transform.translation.x", from: forward ? toLine : away, to: 0, duration: 0.42)
        LivePhoneMotion.run(title.layer, "opacity", from: forward ? 0.9 : 0, to: 1, duration: 0.42)
        let leaving = forward ? 0.2 : 0.3
        LivePhoneMotion.run(leavingTitle.layer, "transform.translation.x", from: 0, to: forward ? away : toLine, duration: leaving)
        LivePhoneMotion.run(leavingTitle.layer, "opacity", from: 1, to: 0, duration: leaving)
    }

    // MARK: The line

    /// Makes the titles that are on screen, or nearly, and takes back the
    /// rest.
    private func materialise(around index: Int, moment: LivePhoneGuideMoment, shift: CGFloat, animated: Bool) {
        let programmes = timeline.programmes
        let edge = shift + metrics.lineWidthAvailable + 80
        var last = max(index, min(visible?.upperBound ?? index, programmes.count - 1))
        while last > index, moment.position(programmes[last].start) > edge { last -= 1 }
        while last + 1 < programmes.count, moment.position(programmes[last + 1].start) <= edge { last += 1 }
        let range = index...last
        guard range != visible else { return }
        let before = visible
        visible = range
        for place in Array(items.keys) where !range.contains(place) {
            if let item = items.removeValue(forKey: place) { recycle(item) }
        }
        for place in range where items[place] == nil {
            let item = spareItems.popLast() ?? LivePhoneGuideItem()
            let programme = programmes[place]
            let start = moment.position(programme.start)
            let width = moment.position(programme.end) - start
            let side = metrics.isRightToLeft
            item.frame = CGRect(x: side ? -start - width : start, y: metrics.titleTop, width: width, height: metrics.titleHeight)
            item.show(
                title: LivePhoneText.rowTitle(programme, in: state.channel),
                time: guide?.timeText(programme.start) ?? LivePhoneText.time(programme.start),
                isTonightsFilm: programme.isTonightsFilm, fonts: fonts, isRightToLeft: side
            )
            item.isHidden = false
            if item.superview == nil { track.addSubview(item) }
            items[place] = item
            colour(item, at: place, animated: false)
        }
        if let before, before.lowerBound != index {
            if let item = items[index] { colour(item, at: index, animated: animated) }
            if let item = items[before.lowerBound] { colour(item, at: before.lowerBound, animated: animated) }
        }
    }

    private func colour(_ item: LivePhoneGuideItem, at place: Int, animated: Bool) {
        let isOn = place == current
        let line = !isOn ? LivePhoneGuideInk.lineLater : isTuned && !isTurned ? UIColor.white : LivePhoneGuideInk.lineNow
        item.set(isOn: isOn, line: line, animated: animated)
    }

    private func recycle(_ item: LivePhoneGuideItem) {
        item.isHidden = true
        spareItems.append(item)
    }

    // MARK: State

    /// The channel in the preview is white.
    func setTuned(_ tuned: Bool, animated: Bool) {
        guard tuned != isTuned else { return }
        isTuned = tuned
        let change = { [self] in
            name.font = tuned ? fonts.nameTuned : fonts.name
            name.textColor = tuned ? .white : LivePhoneGuideInk.secondary
            meta.textColor = tuned ? .white : LivePhoneGuideInk.secondary
            if !timeline.programmes.isEmpty { title.textColor = tuned ? .white : LivePhoneGuideInk.strong }
        }
        if animated {
            for label in [name, meta, title] {
                UIView.transition(with: label, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction], animations: nil)
            }
        }
        change()
        if let current, let item = items[current] { colour(item, at: current, animated: animated) }
        accessibilityTraits = tuned ? [.button, .adjustable, .selected] : [.button, .adjustable]
    }

    /// Draws the line out from where time starts, as the page opens, after a
    /// shuffle and when a channel is added.
    func revealLine(duration: CFTimeInterval, delay: CFTimeInterval = 0) {
        let width = metrics.lineWidthAvailable
        LivePhoneMotion.run(lane.layer, "bounds.size.width", from: 0, to: width, duration: duration, delay: delay)
        if metrics.isRightToLeft {
            LivePhoneMotion.run(lane.layer, "bounds.origin.x", from: width, to: 0, duration: duration, delay: delay)
        }
    }

    func appear(delay: CFTimeInterval) {
        LivePhoneMotion.run(layer, "opacity", from: 0, to: 1, duration: 0.3, delay: delay, key: "appear")
        revealLine(duration: 0.66, delay: delay + 0.06)
    }

    /// A new channel's line draws out while its titles fly to it.
    func arrive() {
        revealLine(duration: 1, delay: 0.16)
        LivePhoneMotion.run(title.layer, "opacity", from: 0, to: 1, duration: 0.45, delay: 0.55)
    }

    func shuffled() {
        revealLine(duration: 0.7)
        LivePhoneMotion.run(title.layer, "opacity", from: 0, to: 1, duration: 0.42)
        LivePhoneMotion.run(title.layer, "transform.translation.x", from: metrics.isRightToLeft ? -40 : 40, to: 0, duration: 0.42)
    }

    // MARK: Finding titles

    var currentProgramme: LiveProgramme? {
        guard let current, timeline.programmes.indices.contains(current) else { return nil }
        return timeline.programmes[current]
    }

    /// The later title under a tap, or what's on at the clock's moment.
    func programme(at point: CGPoint) -> LiveProgramme? {
        for (place, item) in items where place != current && lane.bounds.contains(convert(point, to: lane)) {
            let x = convert(point, to: track).x
            if item.frame.minX <= x, x < item.frame.maxX { return timeline.programmes[place] }
        }
        return currentProgramme
    }

    /// Where a programme's title is drawn, in this row, or nil when it's out
    /// of sight.
    func titleRect(_ id: LiveProgramme.ID) -> CGRect? {
        if let programme = currentProgramme, programme.id == id {
            let size = min(title.bounds.width, ceil(title.intrinsicContentSize.width))
            let frame = title.frame
            return CGRect(x: metrics.isRightToLeft ? frame.maxX - size : frame.minX, y: frame.minY, width: size, height: frame.height)
        }
        guard let place = items.keys.first(where: { timeline.programmes[$0].id == id }), let item = items[place] else { return nil }
        let shift = track.transform.tx + track.center.x + lane.center.x - (metrics.isRightToLeft ? lane.bounds.width : 0)
        let frame = item.frame.offsetBy(dx: shift, dy: 0)
        let visibleStart = metrics.isRightToLeft ? frame.maxX > 16 : frame.minX < metrics.width - 16
        return visibleStart ? frame : nil
    }

    // MARK: VoiceOver

    override var accessibilityLabel: String? {
        get { state.channel.name }
        set { super.accessibilityLabel = newValue }
    }

    override var accessibilityValue: String? {
        get {
            guard let programme = currentProgramme, let moment = lastMoment else { return statusText }
            var parts = [programme.title.title]
            let detail = programme.episode == nil ? "" : LivePhoneText.detail(programme)
            if !detail.isEmpty { parts.append(detail) }
            if moment.isTurned {
                let day = Calendar.current.isDate(programme.start, inSameDayAs: moment.now)
                    ? nil : programme.start.formatted(.dateTime.weekday(.wide))
                parts.append([day, LivePhoneText.time(programme.start)].compactMap { $0 }.joined(separator: " "))
            } else {
                parts.append(LivePhoneText.left(minutes: LivePhoneText.minutesLeft(programme, at: moment.now)))
            }
            if programme.isTonightsFilm { parts.append(LivePhoneText.tonightsFilm) }
            return parts.joined(separator: ", ")
        }
        set { super.accessibilityValue = newValue }
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get { guide?.accessibilityActions(for: self) }
        set { super.accessibilityCustomActions = newValue }
    }

    override func accessibilityActivate() -> Bool {
        guide?.open(self, programme: currentProgramme)
        return true
    }

    override func accessibilityIncrement() { guide?.turnToTitle(after: true, in: self) }
    override func accessibilityDecrement() { guide?.turnToTitle(after: false, in: self) }
}

/// A later title on the line: its name, its start, and a line as long as it
/// runs.
@MainActor
final class LivePhoneGuideItem: UIView {
    private let title = UILabel()
    private let time = UILabel()
    private let line = CALayer()
    private var textEnd: CGFloat = 0
    private var isRightToLeft = false
    private var isOn = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        title.lineBreakMode = .byTruncatingTail
        title.textColor = LivePhoneGuideInk.body
        line.cornerRadius = 1
        layer.addSublayer(line)
        addSubview(title)
        addSubview(time)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(title text: String, time start: String, isTonightsFilm: Bool, fonts: LivePhoneGuideFonts, isRightToLeft: Bool) {
        self.isRightToLeft = isRightToLeft
        let gap = LivePhoneGuideMetrics.lineGap
        let width = bounds.width
        let height = bounds.height
        title.font = fonts.later
        title.text = text
        title.textAlignment = isRightToLeft ? .right : .left
        let facts = NSMutableAttributedString(string: start, attributes: [
            .font: fonts.mark, .foregroundColor: LivePhoneGuideInk.tertiary
        ])
        if isTonightsFilm {
            facts.append(NSAttributedString(string: "  \(LivePhoneText.tonightsFilm)", attributes: [
                .font: fonts.mark, .foregroundColor: LivePhoneGuideInk.primary
            ]))
        }
        time.attributedText = facts
        let natural = ceil(title.intrinsicContentSize.width)
        let timeWidth = ceil(time.intrinsicContentSize.width)
        let timeGap = (fonts.mark.pointSize * 0.6).rounded()
        // The start shows only when it, the whole title and some line fit.
        let fits = natural + timeWidth + fonts.title.pointSize * 2.1 < width
        let room = max(0, width - 2 * gap)
        let titleWidth = min(natural, room)
        // A sliver of a title is only an ellipsis, so the line stands alone.
        title.isHidden = titleWidth < 12
        time.isHidden = !fits
        place(title, x: 0, width: titleWidth, height: height)
        // The smaller text shares the title's baseline.
        let drop = ((fonts.later.ascender + fonts.later.descender) - (fonts.mark.ascender + fonts.mark.descender)) / 2
        place(time, x: titleWidth + timeGap, width: timeWidth, height: height)
        time.frame.origin.y += drop
        textEnd = title.isHidden ? 0 : (fits ? titleWidth + timeGap + timeWidth : titleWidth) + gap
    }

    private func place(_ view: UIView, x: CGFloat, width: CGFloat, height: CGFloat) {
        view.frame = CGRect(x: isRightToLeft ? bounds.width - x - width : x, y: 0, width: width, height: height)
    }

    /// A title that's on has left the line, which then runs its whole length.
    func set(isOn: Bool, line colour: UIColor, animated: Bool) {
        self.isOn = isOn
        let start = isOn ? 0 : textEnd
        let length = max(0, bounds.width - LivePhoneGuideMetrics.lineGap - start)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.frame = CGRect(
            x: isRightToLeft ? bounds.width - start - length : start,
            y: (bounds.height - LivePhoneGuideMetrics.lineWidth) / 2, width: length, height: LivePhoneGuideMetrics.lineWidth
        )
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.3)
        CATransaction.setDisableActions(!animated)
        line.backgroundColor = colour.cgColor
        CATransaction.commit()
        let opacity: CGFloat = isOn ? 0 : 1
        guard title.alpha != opacity else { return }
        if animated, !isOn {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.allowUserInteraction]) { [self] in
                title.alpha = opacity
                time.alpha = opacity
            }
        } else {
            title.layer.removeAllAnimations()
            time.layer.removeAllAnimations()
            title.alpha = opacity
            time.alpha = opacity
        }
    }
}

/// How much of what's on has played, filling clockwise.
@MainActor
final class LivePhoneRingView: UIView {
    private let trackLayer = CAShapeLayer()
    private let fill = CAShapeLayer()

    var progress: Double = 0 {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fill.strokeEnd = max(0.03, progress)
            CATransaction.commit()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        for shape in [trackLayer, fill] {
            shape.fillColor = nil
            layer.addSublayer(shape)
        }
        trackLayer.strokeColor = LivePhoneGuideInk.ringTrack.cgColor
        fill.strokeColor = LivePhoneGuideInk.strong.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let unit = bounds.width / 24
        let path = UIBezierPath(
            arcCenter: CGPoint(x: bounds.midX, y: bounds.midY), radius: 9.5 * unit,
            startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true
        ).cgPath
        for shape in [trackLayer, fill] {
            shape.frame = bounds
            shape.lineWidth = 3.2 * unit
            shape.path = path
        }
    }
}
#endif
