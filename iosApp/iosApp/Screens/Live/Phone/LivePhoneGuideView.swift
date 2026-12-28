#if os(iOS)
import SwiftUI
import UIKit

/// What the page tells the guide.
struct LivePhoneGuideInput: Equatable {
    var rows: [LivePhoneGuideRowState]
    /// The channel in the preview.
    var playing: String?
    var metrics: LivePhoneGuideMetrics
    /// Which episode names Hide Episode Spoilers covers.
    var spoilers = ""
    /// Room under the last row.
    var bottomRoom: CGFloat
    /// Where the guide's top edge comes to rest in the window. The page may
    /// still be moving when the line-up asks where a title is.
    var restingTop: CGFloat
    /// False while the app is away.
    var isActive: Bool
    /// The player has the whole screen, so nobody can see the guide.
    var isCovered = false
}

enum LivePhoneGuideAction {
    case press(LiveChannel)
    case programme(LiveProgramme)
    case edit(LiveChannel)
    case add
    case retry(LiveChannel)
}

/// Live's guide on iPhone. Up and down is the channel. Dragging sideways turns
/// the clock for every channel at once.
///
/// The clock is a horizontal scroll view the size of the guide with a day of
/// room, and everything drawn stands still inside it. So the finger, the
/// momentum, catching it with a touch, and telling a turn from a scroll, a tap
/// and a hold are all the system's own.
@MainActor
final class LivePhoneGuideView: UIView, UIScrollViewDelegate, UIContextMenuInteractionDelegate {
    private let clockScroller = LivePhoneScrollView()
    /// Holds everything drawn, and stays on screen as the clock scrolls.
    private let pane = UIView()
    private let header = LivePhoneGuideHeader()
    private let list = LivePhoneScrollView()
    private let focusBox = UIImageView()
    private let addRow = LivePhoneAddRow()
    private(set) var rows: [String: LivePhoneGuideRow] = [:]

    private var input: LivePhoneGuideInput?
    private var fonts: LivePhoneGuideFonts?
    private let model: LivePhoneGuideModel
    var perform: (LivePhoneGuideAction) -> Void = { _ in }

    private var base = Date.distantPast
    private(set) var now: Date
    private(set) var moment: Date
    private var timer: Timer?
    private var slide: Slide?
    private var isMovingScroller = false
    private var isApplying = false
    private var timeTexts: [Int: String] = [:]
    /// The channel whose menu is open, and what the page said meanwhile. Rows
    /// keep their places until the lifted one is back in its own.
    private var menuChannel: String?
    private var waitingInput: LivePhoneGuideInput?

    private struct Slide {
        let from: Date
        /// Nil is now.
        let to: Date?
        let start: CFTimeInterval
        let link: CADisplayLink
        static let duration: CFTimeInterval = 0.46
    }

    /// The time, and a channel's titles between two times. Tests bring their
    /// own.
    private let clock: () -> Date
    private let programmes: (String, Date, Date) -> [LiveProgramme]

    init(
        model: LivePhoneGuideModel, clock: @escaping () -> Date = { .now },
        programmes: @escaping (String, Date, Date) -> [LiveProgramme] = { LiveStore.shared.programmes($0, from: $1, to: $2) }
    ) {
        self.model = model
        self.clock = clock
        self.programmes = programmes
        now = clock()
        moment = now
        super.init(frame: .zero)
        model.view = self
        for scroller in [clockScroller, list] {
            scroller.contentInsetAdjustmentBehavior = .never
            scroller.showsHorizontalScrollIndicator = false
            scroller.showsVerticalScrollIndicator = false
            scroller.delegate = self
        }
        clockScroller.scrollsToTop = false
        // The clock never turns back past now.
        clockScroller.bounces = false
        list.alwaysBounceVertical = true
        addSubview(clockScroller)
        clockScroller.addSubview(pane)
        pane.addSubview(list)
        pane.addSubview(header)
        header.guide = self
        focusBox.alpha = 0
        list.addSubview(focusBox)
        addRow.activate = { [weak self] in self?.perform(.add) }
        list.addSubview(addRow)
        addGestures()
        let centre = NotificationCenter.default
        for name in [NSLocale.currentLocaleDidChangeNotification, .NSSystemTimeZoneDidChange] {
            centre.addObserver(self, selector: #selector(timeFormatChanged), name: name, object: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        guard clockScroller.frame.size != bounds.size else { return }
        // The scroll view moves its own offset to fit a new size, which isn't
        // a turn of the clock.
        isMovingScroller = true
        clockScroller.frame = bounds
        layoutPane()
        moveScroller()
    }

    private func layoutPane() {
        guard let metrics = input?.metrics else { return }
        isMovingScroller = true
        defer { isMovingScroller = false }
        let size = bounds.size
        clockScroller.contentSize = CGSize(width: size.width + furthest, height: size.height)
        pane.bounds = CGRect(origin: .zero, size: size)
        pane.center = CGPoint(x: clockScroller.contentOffset.x + size.width / 2, y: size.height / 2)
        header.frame = CGRect(x: 0, y: 0, width: size.width, height: metrics.headerHeight)
        list.frame = CGRect(x: 0, y: metrics.headerHeight, width: size.width, height: max(0, size.height - metrics.headerHeight))
    }

    /// How far the clock scrolls, in points.
    private var furthest: CGFloat {
        (CGFloat(LivePhoneGuideMetrics.furthestTurn / 60) * LivePhoneGuideMetrics.pointsPerMinute).rounded()
    }

    private var isRightToLeft: Bool { input?.metrics.isRightToLeft ?? false }

    /// How far the clock is turned, in points, whichever way time runs.
    private var turned: CGFloat {
        isRightToLeft ? furthest - clockScroller.contentOffset.x : clockScroller.contentOffset.x
    }

    private var isTurned: Bool { moment.timeIntervalSince(now) > 1 }

    /// Puts the scroll view where the clock is, without turning it.
    private func moveScroller() {
        let points = CGFloat(max(0, moment.timeIntervalSince(now)) / 60) * LivePhoneGuideMetrics.pointsPerMinute
        let offset = isRightToLeft ? furthest - points : points
        isMovingScroller = true
        clockScroller.contentOffset = CGPoint(x: min(max(0, offset), furthest), y: 0)
        isMovingScroller = false
        pane.center.x = clockScroller.contentOffset.x + bounds.width / 2
    }

    // MARK: Input

    func apply(_ next: LivePhoneGuideInput) {
        if menuChannel != nil {
            waitingInput = next
            return
        }
        guard next != input else { return }
        isApplying = true
        defer { isApplying = false }
        let previous = input
        input = next
        let isResized = previous?.metrics != next.metrics
        if isResized {
            let fonts = LivePhoneGuideFonts(next.metrics)
            self.fonts = fonts
            focusBox.image = Self.focusImage(next.metrics)
            layoutPane()
        }
        if isResized || previous?.spoilers != next.spoilers {
            startAgain(at: clock())
        } else if previous?.rows != next.rows || previous?.bottomRoom != next.bottomRoom {
            syncRows(from: previous?.rows)
            draw(animated: false)
        }
        if isResized || previous?.rows != next.rows || previous?.playing != next.playing {
            showPlaying(animated: previous != nil && !isResized)
        }
        // The picture shrinks back onto a guide that's already at now.
        if previous?.isCovered == true, !next.isCovered { tick(slides: false) }
        updateTimer()
        if isResized { moveScroller() }
    }

    /// Lays every row out again: at first, and at another size or time format.
    /// Time passing never does this; see `keepAhead()`.
    private func startAgain(at date: Date) {
        guard let input, let fonts else { return }
        now = date
        if moment < now || !isTurnedByHand { moment = now }
        let hour = Calendar.current.dateInterval(of: .hour, for: now)?.start ?? now
        base = now.timeIntervalSince(hour) >= 1800 ? hour.addingTimeInterval(1800) : hour
        timeTexts.removeAll()
        header.reset(metrics: input.metrics, fonts: fonts, base: base)
        syncRows(from: rows.isEmpty ? nil : input.rows, reloadsAll: true)
        draw(animated: false)
    }

    /// True once the clock has been turned, so a resize keeps its place.
    private var isTurnedByHand = false

    private func syncRows(from previous: [LivePhoneGuideRowState]?, reloadsAll: Bool = false) {
        guard let input, let fonts else { return }
        let metrics = input.metrics
        let moves = !UIAccessibility.isReduceMotionEnabled
        let isFirst = previous == nil
        let kept = Set(input.rows.map(\.id))
        for (id, row) in rows where !kept.contains(id) {
            rows[id] = nil
            row.isAccessibilityElement = false
            UIView.animate(withDuration: moves ? 0.2 : 0, animations: { row.alpha = 0 }, completion: { _ in row.removeFromSuperview() })
        }
        for (index, state) in input.rows.enumerated() {
            let frame = CGRect(x: 0, y: CGFloat(index) * metrics.rowHeight, width: metrics.width, height: metrics.rowHeight)
            if let row = rows[state.id] {
                let old = row.state
                let hadTitles = !row.timeline.programmes.isEmpty
                let drop = row.frame.minY - frame.minY
                row.frame = frame
                if reloadsAll || old != state { load(row, state) }
                if moves, !isFirst, !reloadsAll, drop != 0 {
                    LivePhoneMotion.run(row.layer, "transform.translation.y", from: drop, to: 0, duration: 0.42, key: "move")
                }
                if moves, !row.timeline.programmes.isEmpty {
                    if !hadTitles {
                        row.revealLine(duration: 0.66)
                    } else if old.channel.seed != state.channel.seed {
                        row.shuffled()
                    }
                }
            } else {
                let row = LivePhoneGuideRow(state: state, metrics: metrics, fonts: fonts)
                row.guide = self
                row.frame = frame
                rows[state.id] = row
                list.addSubview(row)
                load(row, state)
                if isFirst, moves { row.appear(delay: Double(index) * 0.034) }
            }
        }
        let count = input.rows.count
        let isFull = count >= LiveStore.maxChannels
        let addFrame = CGRect(x: 0, y: CGFloat(count) * metrics.rowHeight, width: metrics.width, height: metrics.rowHeight)
        let addDrop = addRow.frame.minY - addFrame.minY
        addRow.isHidden = isFull
        addRow.frame = addFrame
        addRow.show(channels: count, metrics: metrics, fonts: fonts)
        if moves, !isFirst, !reloadsAll, addDrop != 0 {
            LivePhoneMotion.run(addRow.layer, "transform.translation.y", from: addDrop, to: 0, duration: 0.42, key: "move")
        }
        list.contentSize = CGSize(width: metrics.width, height: CGFloat(count + (isFull ? 0 : 1)) * metrics.rowHeight + input.bottomRoom)
        let elements = input.rows.compactMap { rows[$0.id] as UIView? }
        list.accessibilityElements = isFull ? elements : elements + [addRow]
        pane.accessibilityElements = [header, list]
    }

    private func load(_ row: LivePhoneGuideRow, _ state: LivePhoneGuideRowState) {
        guard let input, let fonts else { return }
        let titles = programmes(state.id, now, now.addingTimeInterval(LivePhoneGuideMetrics.loadsAhead))
        row.apply(state: state, timeline: LivePhoneTimeline(programmes: titles), metrics: input.metrics, fonts: fonts)
    }

    /// Keeps the timetable running for as long as the page is open: a row
    /// whose far end has come within reach takes more titles there, and
    /// leaves out what's over. One row at a time, about once in two hours
    /// each, and nothing on screen moves.
    private func keepAhead() {
        guard let input else { return }
        let reach = now.addingTimeInterval(input.metrics.reach)
        for state in input.rows {
            guard let row = rows[state.id], let first = row.timeline.programmes.first, let last = row.timeline.programmes.last,
                  first.start > now || last.end < reach else { continue }
            let titles = programmes(state.id, now, now.addingTimeInterval(LivePhoneGuideMetrics.loadsAhead))
            // Nothing more to come: the row keeps what it has.
            guard !titles.isEmpty, titles.last?.id != last.id || first.start > now else { continue }
            if !row.extend(with: titles) {
                row.apply(state: state, timeline: LivePhoneTimeline(programmes: titles), metrics: input.metrics, fonts: fonts ?? LivePhoneGuideFonts(input.metrics))
            }
            return
        }
    }

    /// The box and the white line belong to the channel in the preview.
    private func showPlaying(animated: Bool) {
        guard let input else { return }
        let metrics = input.metrics
        for (id, row) in rows { row.setTuned(id == input.playing, animated: animated) }
        let index = input.rows.firstIndex { $0.id == input.playing }
        guard let index else {
            UIView.animate(withDuration: animated ? 0.2 : 0) { self.focusBox.alpha = 0 }
            return
        }
        let frame = metrics.place(CGRect(
            x: metrics.leading + 5, y: CGFloat(index) * metrics.rowHeight,
            width: metrics.timeStart - metrics.leading - 9, height: metrics.rowHeight
        ), in: metrics.width)
        let drop = focusBox.frame.minY - frame.minY
        let wasShown = focusBox.alpha > 0
        focusBox.frame = frame
        UIView.animate(withDuration: animated ? 0.2 : 0) { self.focusBox.alpha = 1 }
        if animated, wasShown, drop != 0, !UIAccessibility.isReduceMotionEnabled {
            LivePhoneMotion.run(focusBox.layer, "transform.translation.y", from: drop, to: 0, duration: 0.3, key: "move")
        }
    }

    /// Vivid's capsule from the episode list, drawn once.
    private static func focusImage(_ metrics: LivePhoneGuideMetrics) -> UIImage {
        let size = CGSize(width: metrics.timeStart - metrics.leading - 9, height: metrics.rowHeight)
        let rim: CGFloat = 1.5
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let shape = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: LivePhoneGuideMetrics.capRadius)
            context.cgContext.saveGState()
            shape.addClip()
            let colours = [UIColor(white: 1, alpha: 0.1).cgColor, UIColor(white: 1, alpha: 0.05).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colours, locations: nil) {
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            context.cgContext.restoreGState()
            let line = UIBezierPath(
                roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: rim / 2, dy: rim / 2),
                cornerRadius: LivePhoneGuideMetrics.capRadius - rim / 2
            )
            line.lineWidth = rim
            UIColor.white.setStroke()
            line.stroke()
        }
        return image
    }

    // MARK: The clock

    private var guideMoment: LivePhoneGuideMoment {
        LivePhoneGuideMoment(base: base, now: now, moment: moment, isTurned: isTurned)
    }

    private func draw(animated: Bool) {
        guard input != nil else { return }
        let state = guideMoment
        let moves = animated && !UIAccessibility.isReduceMotionEnabled
        header.show(state, animated: moves)
        for row in rows.values { row.show(state, animated: moves) }
        publish()
    }

    /// Tells the page about the clock, but never while the page is drawing.
    private func publish() {
        let turned = isTurned
        let lead = input?.rows.first.flatMap { rows[$0.id] }.flatMap { row in
            turned ? model.lead : row.currentProgramme
        }
        let minutes = lead.map { LivePhoneText.minutesLeft($0, at: now) } ?? 0
        guard model.isTurned != turned || model.lead != lead || model.leadMinutes != minutes else { return }
        let send: @MainActor @Sendable () -> Void = { [model] in
            if model.isTurned != turned { model.isTurned = turned }
            if model.lead != lead { model.lead = lead }
            if model.leadMinutes != minutes { model.leadMinutes = minutes }
        }
        if isApplying { DispatchQueue.main.async(execute: send) } else { send() }
    }

    func timeText(_ date: Date) -> String {
        let minute = Int((date.timeIntervalSince1970 / 60).rounded(.down))
        if let text = timeTexts[minute] { return text }
        if timeTexts.count > 4000 { timeTexts.removeAll(keepingCapacity: true) }
        let text = LivePhoneText.time(date)
        timeTexts[minute] = text
        return text
    }

    @objc private func timeFormatChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.startAgain(at: self.clock())
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateTimer()
        guard window == nil else { return }
        endSlide()
        menuChannel = nil
    }

    private var runs: Bool { window != nil && input?.isActive == true && input?.isCovered == false }

    /// The clock runs only while the page can be seen.
    private func updateTimer() {
        guard runs != (timer != nil) else { return }
        timer?.invalidate()
        timer = nil
        guard runs else { return }
        DispatchQueue.main.async { [weak self] in self?.tick() }
        schedule()
    }

    /// Wakes for the next thing that shows: the clock's minute, a title
    /// ending, a minute less left on one, or the lines moving by a pixel,
    /// about every eight seconds.
    private func schedule() {
        timer?.invalidate()
        let timer = Timer(timeInterval: wait(from: clock()), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func wait(from date: Date) -> TimeInterval {
        let second = date.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
        var wait = 60 - second
        guard !isTurned else { return wait + 0.02 }
        let pixel = 60 / Double(LivePhoneGuideMetrics.pointsPerMinute * max(1, traitCollection.displayScale))
        wait = min(wait, pixel)
        for row in rows.values {
            guard let end = row.currentProgramme?.end else { continue }
            let left = end.timeIntervalSince(date).truncatingRemainder(dividingBy: 60)
            if left > 0.05 { wait = min(wait, left) }
        }
        return max(0.1, wait + 0.02)
    }

    /// Moves time on. A finger on the clock, its momentum and a slide are
    /// never disturbed: the clock catches up straight after.
    func tick(slides: Bool = true) {
        defer { if runs { schedule() } }
        guard input != nil, slide == nil, !clockScroller.isTracking, !clockScroller.isDragging, !clockScroller.isDecelerating else { return }
        let time = clock()
        let lag = time.timeIntervalSince(moment)
        let isBehind = rows.values.contains { row in row.timeline.programmes.last.map { $0.end <= time } ?? false }
        now = time
        if isTurnedByHand, moment.timeIntervalSince(now) > 1 {
            // The time the viewer chose stays put while now comes closer.
            moveScroller()
        } else if slides, lag > 90, !isBehind, !UIAccessibility.isReduceMotionEnabled, window != nil {
            // The app was away: time catches up instead of jumping.
            return startSlide(to: nil)
        } else {
            isTurnedByHand = false
            moment = now
            moveScroller()
        }
        if isBehind || lag < -90, !isTurnedByHand {
            startAgain(at: now)
        } else {
            keepAhead()
            draw(animated: true)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === clockScroller else { return }
        pane.center.x = scrollView.contentOffset.x + bounds.width / 2
        guard !isMovingScroller, input != nil else { return }
        let points = max(0, turned)
        isTurnedByHand = points > 0.4
        moment = isTurnedByHand ? now.addingTimeInterval(Double(points / LivePhoneGuideMetrics.pointsPerMinute) * 60) : now
        draw(animated: true)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        if scrollView === clockScroller { endSlide() }
    }

    /// Letting go within eight minutes of now goes back to now.
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard scrollView === clockScroller else { return }
        let home = isRightToLeft ? furthest : 0
        if abs(targetContentOffset.pointee.x - home) < 8 * LivePhoneGuideMetrics.pointsPerMinute {
            targetContentOffset.pointee.x = home
        }
    }

    /// Back to now.
    func goHome() { startSlide(to: nil) }

    func turn(by seconds: TimeInterval) {
        let target = moment.addingTimeInterval(seconds)
        let limit = now.addingTimeInterval(LivePhoneGuideMetrics.furthestTurn)
        startSlide(to: target > now.addingTimeInterval(1) ? min(target, limit) : nil)
    }

    /// VoiceOver moves through a channel's titles a title at a time.
    func turnToTitle(after: Bool, in row: LivePhoneGuideRow) {
        let limit = now.addingTimeInterval(LivePhoneGuideMetrics.furthestTurn)
        if after {
            guard let start = row.timeline.start(after: moment, limit: limit) else { return }
            startSlide(to: start)
        } else if isTurned {
            startSlide(to: row.timeline.start(before: moment, now: now))
        }
    }

    /// An eased slide that can be sent somewhere else, or caught, at any
    /// moment.
    private func startSlide(to target: Date?) {
        endSlide()
        // Stops any momentum where it is.
        clockScroller.setContentOffset(clockScroller.contentOffset, animated: false)
        now = clock()
        isTurnedByHand = target != nil
        guard window != nil, !UIAccessibility.isReduceMotionEnabled, !UIAccessibility.isVoiceOverRunning else {
            moment = target ?? now
            moveScroller()
            return draw(animated: false)
        }
        let link = CADisplayLink(target: self, selector: #selector(slideFrame))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        slide = Slide(from: moment, to: target, start: CACurrentMediaTime(), link: link)
        link.add(to: .main, forMode: .common)
    }

    @objc private func slideFrame() {
        guard let slide else { return }
        let part = min(1, max(0, (slide.link.targetTimestamp - slide.start) / Slide.duration))
        let left = 1 - part
        let eased = 1 - left * left * left
        let target = slide.to ?? now
        moment = part >= 1 ? target : slide.from.addingTimeInterval(target.timeIntervalSince(slide.from) * eased)
        moveScroller()
        draw(animated: true)
        if part >= 1 { endSlide() }
    }

    private func endSlide() {
        guard let slide else { return }
        slide.link.invalidate()
        self.slide = nil
        isTurnedByHand = isTurned
    }

    // MARK: Touches

    private func addGestures() {
        pane.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        // The system tells a hold from a scroll, a turn and a tap, and gives
        // a pointer its secondary click.
        list.addInteraction(UIContextMenuInteraction(delegate: self))
    }

    /// The row at a point in the list.
    private func row(at point: CGPoint) -> LivePhoneGuideRow? {
        guard let input, list.bounds.contains(point) else { return nil }
        let index = Int((point.y / input.metrics.rowHeight).rounded(.down))
        guard input.rows.indices.contains(index) else { return nil }
        return rows[input.rows[index].id]
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard let input else { return }
        let metrics = input.metrics
        let point = gesture.location(in: pane)
        if header.frame.contains(point) {
            let clock = metrics.place(CGRect(x: metrics.leading, y: 0, width: metrics.columnEnd - metrics.leading, height: metrics.headerHeight), in: metrics.width)
            if clock.contains(point) { goHome() }
        } else if let row = row(at: gesture.location(in: list)) {
            open(row, programme: row.programme(at: gesture.location(in: row)))
        } else if !addRow.isHidden, addRow.frame.contains(gesture.location(in: list)) {
            perform(.add)
        }
    }

    /// What's on now plays. A later title opens its sheet.
    func open(_ row: LivePhoneGuideRow, programme: LiveProgramme?) {
        let channel = row.state.channel
        if let programme {
            perform(programme.isOn(at: clock()) ? .press(channel) : .programme(programme))
            return
        }
        switch row.state.status {
        case .failed, .unavailable, .empty: perform(.retry(channel))
        // Unwatched Only is what emptied it, and is changed there.
        case .allWatched: perform(.edit(channel))
        case .loading, .ready: break
        }
    }

    // MARK: The channel's menu

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard slide == nil, let row = row(at: location) else { return nil }
        let channel = row.state.channel
        return UIContextMenuConfiguration(identifier: channel.id as NSString, previewProvider: nil) { [weak self] _ in
            LiveChannelMenu.uiMenu(for: channel, onEdit: { self?.perform(.edit(channel)) })
        }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
        highlightPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
        liftedRow(identifier)
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
        liftedRow(identifier)
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        menuChannel = configuration.identifier as? String
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        let finish = { [weak self] in
            guard let self else { return }
            // Another row's menu may have opened as this one closed.
            guard self.menuChannel == configuration.identifier as? String else { return }
            self.menuChannel = nil
            let waiting = self.waitingInput
            self.waitingInput = nil
            if let waiting { self.apply(waiting) }
        }
        if let animator { animator.addCompletion(finish) } else { finish() }
    }

    /// Just the row, on a card of its own, as the app's posters and episodes
    /// lift.
    private func liftedRow(_ identifier: any NSCopying) -> UITargetedPreview? {
        guard let id = identifier as? String, let row = rows[id], row.window != nil else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = UIColor(Color.vividSurfaceElevated)
        parameters.visiblePath = UIBezierPath(
            roundedRect: row.bounds.insetBy(dx: 6, dy: 0), cornerRadius: LivePhoneGuideMetrics.capRadius
        )
        return UITargetedPreview(view: row, parameters: parameters)
    }

    // MARK: VoiceOver

    func accessibilityActions(for row: LivePhoneGuideRow) -> [UIAccessibilityCustomAction] {
        let id = row.channelID
        let playback = LivePlayback.shared
        var actions = [UIAccessibilityCustomAction(name: String(localized: "Start Over")) { _ in
            playback.startOver(channel: id)
            return true
        }]
        if playback.channelID == id, !playback.isWithTimetable {
            actions.append(UIAccessibilityCustomAction(name: String(localized: "Back to Live")) { _ in
                playback.backToLive(channel: id)
                return true
            })
        }
        let channel = row.state.channel
        actions.append(UIAccessibilityCustomAction(name: String(localized: "Edit Channel")) { [weak self] _ in
            self?.perform(.edit(channel))
            return true
        })
        if !channel.options.playsInOrder {
            actions.append(UIAccessibilityCustomAction(name: String(localized: "Shuffle Again")) { _ in
                LiveStore.shared.shuffleAgain(id)
                return true
            })
        }
        let place = input?.rows.firstIndex { $0.id == id } ?? 0
        if place > 0 {
            actions.append(UIAccessibilityCustomAction(name: String(localized: "Move Up")) { _ in
                LiveStore.shared.move(id, by: -1)
                return true
            })
        }
        if place < (input?.rows.count ?? 0) - 1 {
            actions.append(UIAccessibilityCustomAction(name: String(localized: "Move Down")) { _ in
                LiveStore.shared.move(id, by: 1)
                return true
            })
        }
        actions.append(UIAccessibilityCustomAction(name: String(localized: "Remove")) { _ in
            LiveStore.shared.remove(id)
            return true
        })
        return actions
    }

    /// A three-finger swipe sideways turns the clock an hour.
    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let later: UIAccessibilityScrollDirection = isRightToLeft ? .right : .left
        let earlier: UIAccessibilityScrollDirection = isRightToLeft ? .left : .right
        guard direction == later || direction == earlier else { return super.accessibilityScroll(direction) }
        guard direction == later || isTurned else { return false }
        turn(by: direction == later ? 3600 : -3600)
        UIAccessibility.post(notification: .pageScrolled, argument: header.accessibilityValue)
        return true
    }

    // MARK: The line-up's landing

    /// Brings a new or edited channel's row into sight and draws its line out
    /// while its titles fly to it.
    func arrive(_ channel: LiveChannel) {
        // The page may not have caught up with the store yet.
        if var next = input {
            next.rows = LivePhoneGuideRowState.all(in: .shared)
            apply(next)
        }
        guard let row = rows[channel.id] else { return }
        endSlide()
        isTurnedByHand = false
        now = clock()
        moment = now
        moveScroller()
        draw(animated: false)
        layoutIfNeeded()
        let limit = max(0, list.contentSize.height - list.bounds.height)
        list.setContentOffset(CGPoint(x: 0, y: min(max(0, row.frame.minY - 130), limit)), animated: false)
        if !UIAccessibility.isReduceMotionEnabled { row.arrive() }
    }

    /// Where a title is in the window once the page has settled, or nil when
    /// it's out of sight.
    func titleRect(_ id: LiveProgramme.ID) -> CGRect? {
        guard let input else { return nil }
        for row in rows.values {
            guard let rect = row.titleRect(id) else { continue }
            let y = input.restingTop + list.frame.minY + row.frame.minY + rect.minY - list.contentOffset.y
            guard y > input.restingTop + list.frame.minY - rect.height, y < input.restingTop + bounds.height else { return nil }
            let left = convert(CGPoint.zero, to: nil).x
            return CGRect(x: left + rect.minX, y: y, width: rect.width, height: rect.height)
        }
        return nil
    }
}

/// A drag that starts on a row or the clock scrolls like any other.
private final class LivePhoneScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}
#endif
