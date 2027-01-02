import UIKit

/// A playlist's guide, drawn: the time header, every channel's logo, name and
/// what's on left of the now line, and the evening to scale on its right.
/// Favourites uses it too, with Vivid's own channels among the rest.
///
/// It stands beside `LiveGuideCanvas`, which draws Vivid's own channels, and
/// is made of the same parts at the same sizes. Like that one it's a passive
/// picture: it takes a list and an offset, never takes focus or touches, and
/// is hidden from VoiceOver. Apple TV moves it a glide at a time; iPad and
/// the open iPhone Duo put it under a scroll view and pass that view's offset
/// on.
///
/// A playlist can have 50,000 channels. Only the rows on screen and a screen
/// either side have views or a guide, and those views are used again as the
/// rows change. Nothing here goes through the whole list.
@MainActor
final class LivePlaylistGuideCanvas: UIView {
    typealias Focus = LivePlaylistGuideFocus
    typealias Item = LivePlaylistGuideItem

    /// What a point is over. A heading is nothing.
    enum Hit: Hashable {
        /// A channel and what's on it.
        case channel(id: String, row: Int)
        case programme(LiveProgramme, row: Int)
        /// The clock, which returns the guide to now.
        case clock
    }

    enum Arrival {
        /// Live opens on a playlist: the names arrive, then each line is
        /// drawn out of the now line.
        case opening
        /// Another section, or another order: the guide comes up from faint.
        case change
    }

    /// Edit Order, as far as the drawing goes. `nil` on the canvas when it's
    /// closed.
    struct Editing: Equatable {
        /// The channel that's picked up.
        var lifted: String?
    }

    var metrics: LivePlaylistGuideMetrics {
        didSet { if metrics != oldValue { rebuild() } }
    }
    /// The shipped part of the sizes, which nearly everything here uses.
    var guide: LiveGuideMetrics { metrics.guide }

    private(set) var list = LivePlaylistGuideList.empty
    private(set) var now = Date()
    /// How far the guide is scrolled: `x` past now, `y` past the first row.
    private(set) var offset: CGPoint = .zero
    private(set) var focus: Focus?
    private(set) var editing: Editing?
    /// The channel that's playing: its name is bright, with a play mark.
    var tunedChannelID: String? {
        didSet { if tunedChannelID != oldValue { applyTuned(animated: true) } }
    }

    // MARK: What it asks for

    /// What's on a channel from a moment to the guide's end. Asked only for
    /// rows on or near the screen, and again about once a minute.
    var read: @MainActor (Item, Date) -> LivePlaylistGuideRow = { _, _ in LivePlaylistGuideRow() }
    /// The channels on screen, top to bottom, and whether they're moving.
    /// Told each time either changes, and once more when they stop.
    var onShowing: (([String], Bool) -> Void)?
    /// What's on changed on this channel, because its title ended.
    var onHandover: ((String) -> Void)?
    /// What a title is called. A page that hides episode spoilers gives its
    /// own, and calls `redrawWords()` when the setting changes.
    var titleFor: @MainActor (LiveProgramme) -> String = LiveGuideText.title
    let logos: LiveChannelLogos

    // MARK: Parts

    @MainActor
    final class Row {
        var item = Item(id: "", name: "")
        var index = 0
        var data = LivePlaylistGuideRow()
        var readAt = Date.distantPast
        /// What's on now, as an index into `data.programmes`.
        var currentIndex: Int?
        var laterIndex = 0
        /// The title the cell shows, so a new one is noticed.
        var currentID: String?
        /// Where the event in its channel's name stood when its words were
        /// last written.
        var stage: LiveEvent.Stage?
        let cell: LivePlaylistGuideCell
        let strip = UIView()
        /// The bright line from now to the next title. It fades where an
        /// event is guessed to end.
        let wait = CAGradientLayer()
        /// Later titles on screen or near it, by start time.
        var blocks: [TimeInterval: LiveGuideBlock] = [:]
        /// The dim lines through time its guide says nothing about, by the
        /// start of the title that ends each.
        var gaps: [TimeInterval: CALayer] = [:]
        /// Where along the evening the guide was when this row's titles a
        /// screen either side were last drawn.
        var filledAt: CGFloat?

        init(mirrored: Bool) {
            cell = LivePlaylistGuideCell(mirrored: mirrored)
            strip.liveGuidePin()
            strip.isUserInteractionEnabled = false
            wait.backgroundColor = LiveGuideTone.white(LiveGuideTone.strong).cgColor
            wait.anchorPoint = CGPoint(x: 0, y: 0.5)
            wait.startPoint = CGPoint(x: 0, y: 0.5)
            wait.endPoint = CGPoint(x: 1, y: 0.5)
            strip.layer.addSublayer(wait)
        }

        var current: LiveProgramme? { currentIndex.map { data.programmes[$0] } }
    }

    let content = UIView()
    private let rowsClip = UIView()
    let stripContainer = UIView()
    private let pinnedBackground = UIView()
    let pinnedContainer = UIView()
    private let spine = CALayer()
    private let rowsFade = CAGradientLayer()
    private let header = UIView()
    let marksContainer = UIView()
    private let cornerBackground = UIView()
    private let cornerFade = CAGradientLayer()
    private let clockLabel: LiveGuideLabel
    private let bottomFade = CAGradientLayer()
    private var marks: [TimeInterval: LiveGuideLabel] = [:]

    /// The rows that exist, by their place in the list.
    private(set) var near: [Int: Row] = [:]
    private var idleRows: [Row] = []
    private var idleBlocks: [LiveGuideBlock] = []
    private var idleGaps: [CALayer] = []
    private var fonts: LiveGuideFonts
    /// Rows are placed from this one and not from the first: 50,000 rows down
    /// is further than the screen's own arithmetic keeps whole pixels.
    private(set) var baseRow = 0
    private static let baseReach = 500

    /// Drawn right to left: the whole guide is flipped, and each label
    /// flipped back.
    let isMirrored: Bool
    /// The moment the evening is measured from, as in `LiveGuideCanvas`.
    private var origin: Date?
    private var isScrolled = false
    /// The minute events were last counted down at.
    private var countedMinute = -1
    private var shownMinute = -1
    private var firstMark: TimeInterval = 0
    private var placedDrift: CGFloat = -1
    private var laidOutSize: CGSize = .zero

    private var boxes: [LiveGuideFocusBox] = []
    private var boxIndex = 0
    private var boxFocus: Focus?
    private(set) var ringColour = UIColor.white

    private var waitingArrival: Arrival?
    /// What's beyond the screen is still to be drawn, once the guide is
    /// still.
    private var fillAtRest = false
    /// The scroll view says it's moving. A glide is known here.
    private var isScrolling = false
    private var shown: [String] = []
    private var shownMoving: Bool?
    private var logoReach = LiveLogoReach()

    private var glideEnd: CFTimeInterval = 0
    private var glideDrift: CGFloat = 0
    private var glidingBlocks: [LiveGuideBlock] = []

    /// Longer than this between two looks at the clock (the app was away) and
    /// rows change to what's on without the hand-over animation.
    private static let longGap: TimeInterval = 5
    /// A row's guide is asked for again this often, for the titles that have
    /// come within reach at the far end.
    private static let rowLifetime: TimeInterval = 60
    /// How long drawing what's beyond the screen may take at a time, so a
    /// frame is never late for something nobody sees yet.
    private static let sliceLength: CFTimeInterval = 0.004

    /// `mirrored` is the app's own direction unless a caller knows better.
    init(metrics: LivePlaylistGuideMetrics, mirrored: Bool? = nil, logos: LiveChannelLogos? = nil) {
        self.metrics = metrics
        // A logo on a tile is judged against the tile, not the black page.
        self.logos = logos ?? LiveChannelLogos(ground: metrics.tile == nil ? 0 : LivePlaylistGuideCell.Tile.ground)
        fonts = LiveGuideFonts(metrics.guide)
        let mirrored = mirrored ?? (UIApplication.shared.userInterfaceLayoutDirection == .rightToLeft)
        isMirrored = mirrored
        clockLabel = LiveGuideLabel(mirrored: mirrored)
        super.init(frame: .zero)
        backgroundColor = .black
        isOpaque = true
        clipsToBounds = true
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true

        if mirrored { content.transform = CGAffineTransform(scaleX: -1, y: 1) }
        addSubview(content)
        rowsClip.clipsToBounds = true
        header.clipsToBounds = true
        header.backgroundColor = .black
        pinnedBackground.backgroundColor = .black
        cornerBackground.backgroundColor = .black
        for view in [stripContainer, pinnedContainer, marksContainer] { view.liveGuidePin() }
        content.addSubview(rowsClip)
        content.addSubview(header)
        rowsClip.addSubview(stripContainer)
        rowsClip.addSubview(pinnedBackground)
        rowsClip.addSubview(pinnedContainer)
        header.addSubview(marksContainer)
        header.addSubview(cornerBackground)
        header.addSubview(clockLabel)

        let black = UIColor.black.cgColor
        let clear = UIColor.black.withAlphaComponent(0).cgColor
        for fade in [rowsFade, cornerFade] {
            fade.colors = [black, black, clear]
            fade.locations = [0, 0.12, 1]
            fade.startPoint = CGPoint(x: 0, y: 0.5)
            fade.endPoint = CGPoint(x: 1, y: 0.5)
            fade.opacity = 0
        }
        // Between the evening and the words left of the line.
        rowsClip.layer.insertSublayer(rowsFade, above: pinnedBackground.layer)
        header.layer.addSublayer(cornerFade)
        spine.backgroundColor = LiveGuideTone.white(LiveGuideTone.spine).cgColor
        spine.zPosition = 3
        pinnedContainer.layer.addSublayer(spine)
        bottomFade.colors = [clear, black]
        content.layer.addSublayer(bottomFade)

        boxes = (0..<3).map { _ in LiveGuideFocusBox() }
        applyBoxStyle()
        self.logos.onArrival = { [weak self] address in self?.logoArrived(address) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Sizes

    /// The whole guide, for a scroll view's content size.
    var contentSize: CGSize { guide.contentSize(rows: list.count) }

    /// The furthest the guide scrolls.
    var maximumOffset: CGPoint {
        let size = contentSize
        return CGPoint(x: max(0, size.width - bounds.width), y: max(0, size.height - bounds.height))
    }

    private var eveningWidth: CGFloat { max(0, bounds.width - guide.pinnedWidth) }
    private var rowsHeight: CGFloat { max(0, bounds.height - guide.headerHeight) }
    private var scale: CGFloat { max(1, traitCollection.displayScale) }

    private func snapped(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }

    /// How far along the evening `date` is, from the fixed origin.
    func place(of date: Date) -> CGFloat {
        guard let origin else { return 0 }
        return snapped(guide.distance(from: origin, to: date))
    }

    /// How far now has moved along the evening since the origin.
    var drift: CGFloat { place(of: now) }

    // MARK: The list

    /// Shows a list. Rows near the screen that are in both keep what they
    /// have drawn, and with `animated` they glide to their new places. The
    /// offset stays unless another is given, as for another section.
    func apply(_ list: LivePlaylistGuideList, at offset: CGPoint? = nil, now: Date, animated: Bool = false) {
        if let offset {
            endGlide()
            self.offset = offset
            isScrolling = false
        }
        let offset = self.offset
        if origin == nil { origin = now }
        self.now = now
        self.list = list
        var known: [String: Row] = [:], old: [ObjectIdentifier: CGFloat] = [:]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for row in near.values {
            if animated { old[ObjectIdentifier(row)] = shownTop(of: row) }
            if known[row.item.id] == nil { known[row.item.id] = row } else { letGo(row) }
        }
        updateMarks()
        updateClock()
        rebaseIfNeeded(around: offset.y)
        layoutScroll(keeping: known)
        CATransaction.commit()
        if animated { glideRows(from: old) }
    }

    /// The guide of these channels has changed: those with rows are read
    /// again.
    func refresh(_ ids: Set<String>) {
        let rows = near.values.filter { ids.contains($0.item.id) }
        guard !rows.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var changed = false
        for row in rows where take(read(row.item, now), into: row) { changed = true }
        if changed { layoutScroll(reachingFrom: isGliding ? offset : nil) }
        CATransaction.commit()
    }

    /// A guide every row may be in has changed: the rows on screen and near it
    /// are read again.
    func refreshAll() { refresh(Set(near.values.map(\.item.id))) }

    /// Time has moved on. Call about once a second while the guide shows.
    /// Most calls only compare a few numbers.
    func tick(_ now: Date) {
        let gap = abs(now.timeIntervalSince(self.now))
        self.now = now
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateMarks()
        updateClock()
        // First what's on, so a title that ended hands over to the next.
        var moved = updateRowsInTime(crossing: gap < Self.longGap)
        if !isMoving {
            for row in near.values where abs(now.timeIntervalSince(row.readAt)) >= Self.rowLifetime {
                if take(read(row.item, now), into: row) { moved = true }
            }
        }
        if moved || drift != placedDrift || (fillAtRest && !isGliding) {
            layoutScroll(reachingFrom: isGliding ? offset : nil)
        }
        CATransaction.commit()
    }

    /// Takes a row's guide. What it has drawn stays when the evening is the
    /// one it had, moved on by the clock. True when there's more to draw.
    private func take(_ data: LivePlaylistGuideRow, into row: Row) -> Bool {
        let old = row.data
        row.readAt = now
        guard data != old else { return false }
        let keeps = data.isContinuous
            ? LiveGuideCanvas.keepsEvening(of: old.programmes, in: data.programmes, at: now)
            : LiveGuideCanvas.isSameTimetable(old.programmes, data.programmes)
        row.data = data
        if !keeps || data.revision != old.revision { release(blocksOf: row) }
        row.currentIndex = data.currentIndex(at: now)
        row.laterIndex = data.laterIndex(at: now)
        showCurrent(row)
        placeWait(row)
        row.filledAt = nil
        // The line after the last title starts later when there are more.
        if let last = row.gaps.removeValue(forKey: .infinity) { recycle(last) }
        if let start = row.current?.start.timeIntervalSinceReferenceDate, let block = row.blocks.removeValue(forKey: start) {
            if boxFocus?.programmeID == block.programmeID { hideBox(animated: false) }
            recycle(block)
        }
        return true
    }

    // MARK: Rows near the screen

    /// The rows between two offsets, and `margin` beyond.
    private func rows(from first: CGFloat, to second: CGFloat, margin: CGFloat) -> Range<Int> {
        guard !list.isEmpty, guide.rowHeight > 0 else { return 0..<0 }
        let top = min(first, second) - guide.rowsTopInset - margin
        let bottom = max(first, second) - guide.rowsTopInset + rowsHeight + margin
        let low = min(max(0, Int((top / guide.rowHeight).rounded(.down))), list.count)
        let high = min(max(low, Int((bottom / guide.rowHeight).rounded(.up))), list.count)
        return low..<high
    }

    /// The rows any part of which is on screen.
    var rowsOnScreen: Range<Int> { bounds.isEmpty ? 0..<0 : rows(from: offset.y, to: offset.y, margin: 0) }

    /// Makes the rows on screen and on the way to it exist, and lets the ones
    /// more than a screen away go, to be used again. The rest of what's near
    /// is made by `fill`.
    private func reconcileRows(from: CGFloat, to: CGFloat, known: [String: Row]?) {
        let wanted = rows(from: from, to: to, margin: guide.rowHeight)
        let kept = rows(from: from, to: to, margin: rowsHeight)
        var known = known
        if known != nil {
            // Another list: each row goes to where its channel is now.
            near.removeAll(keepingCapacity: true)
        } else {
            for (index, row) in near where !kept.contains(index) {
                near[index] = nil
                letGo(row)
            }
        }
        for index in wanted where near[index] == nil {
            let item = list[index]
            if let row = known?.removeValue(forKey: item.id) {
                near[index] = row
                if row.item != item {
                    release(blocksOf: row)
                    configure(row, as: item)
                } else {
                    _ = take(read(item, now), into: row)
                }
                put(row, at: index)
            } else {
                addRow(item, at: index)
            }
        }
        for row in (known ?? [:]).values { letGo(row) }
    }

    @discardableResult
    private func addRow(_ item: Item, at index: Int) -> Row {
        let row = idleRows.popLast() ?? makeRow()
        near[index] = row
        configure(row, as: item)
        put(row, at: index)
        return row
    }

    private func makeRow() -> Row {
        let row = Row(mirrored: isMirrored)
        row.cell.bounds = CGRect(x: 0, y: 0, width: guide.pinnedWidth, height: guide.rowHeight)
        row.strip.bounds = CGRect(x: 0, y: 0, width: 1, height: guide.rowHeight)
        row.wait.cornerRadius = guide.waitThickness / 2
        pinnedContainer.addSubview(row.cell)
        stripContainer.addSubview(row.strip)
        return row
    }

    private func configure(_ row: Row, as item: Item) {
        row.item = item
        row.cell.setPlace(.usual, metrics: metrics, width: bounds.width, animated: false)
        row.cell.setFocused(false, animated: false)
        row.cell.configure(item, metrics: metrics, fonts: fonts)
        row.cell.setTuned(item.id == tunedChannelID, metrics: metrics, animated: false)
        row.cell.isHidden = false
        row.strip.isHidden = item.kind == .heading
        row.data = item.kind == .heading ? LivePlaylistGuideRow(state: .listed) : read(item, now)
        row.readAt = now
        row.currentIndex = row.data.currentIndex(at: now)
        row.laterIndex = row.data.laterIndex(at: now)
        showCurrent(row)
        placeWait(row)
        applyLogo(row, animated: false)
        applyPlace(row, animated: false)
    }

    private func put(_ row: Row, at index: Int) {
        row.index = index
        let place = CGPoint(x: 0, y: top(of: index))
        // One that's there already may still be gliding to it.
        for layer in [row.cell.layer, row.strip.layer] where layer.position != place {
            layer.removeAnimation(forKey: "arrival.position.y")
            layer.position = place
        }
        if liftTravel != 0, editing?.lifted == row.item.id { row.cell.layer.position.y += liftTravel }
    }

    private func letGo(_ row: Row) {
        if boxFocus?.channelID == row.item.id { hideBox(animated: false) }
        release(blocksOf: row)
        row.cell.isHidden = true
        row.strip.isHidden = true
        row.cell.showLogo(nil, isMissing: false, metrics: metrics, animated: false)
        for layer in [row.cell.layer, row.strip.layer, row.wait] { layer.removeAllAnimations() }
        idleRows.append(row)
    }

    private func showCurrent(_ row: Row) {
        let current = row.current
        row.currentID = current?.id
        row.stage = row.data.event?.stage(at: now)
        let words = row.data.words(at: now)
        row.cell.show(title: current.map(titleFor), words: words.text, tone: words.tone, metrics: metrics)
        showEvent(row)
        row.cell.showPast(row.data.hasPast, metrics: metrics)
        row.cell.showRecording(row.data.isRecording || current.flatMap { row.data.recordings[$0.id] } == .recording, metrics: metrics)
    }

    /// The event in the channel's name, for the few channels that have one.
    private func showEvent(_ row: Row) {
        let event = row.item.kind == .broadcast ? row.data.event : nil
        row.cell.showEvent(event, isLive: row.current?.eventChannel != nil, metrics: metrics)
    }

    /// A row's top inside the containers.
    private func top(of index: Int) -> CGFloat { CGFloat(index - baseRow) * guide.rowHeight }

    /// Where a row is on its way to its place, or is.
    private func shownTop(of row: Row) -> CGFloat {
        let layer = row.cell.layer
        guard layer.animation(forKey: "arrival.position.y") != nil, let shown = layer.presentation() else { return layer.position.y }
        return shown.position.y
    }

    /// Moves the row everything is placed from once the guide is far from it.
    private func rebaseIfNeeded(around y: CGFloat) {
        guard guide.rowHeight > 0 else { return }
        let row = max(0, Int(y / guide.rowHeight))
        guard abs(row - baseRow) > Self.baseReach else { return }
        baseRow = row
        for (index, row) in near { put(row, at: index) }
    }

    /// What's on and the bright line, for now. True when a row moved on to
    /// its next title.
    @discardableResult
    private func updateRowsInTime(crossing: Bool) -> Bool {
        var handed: [Row] = []
        let minute = Int((now.timeIntervalSinceReferenceDate / 60).rounded(.down)), isNewMinute = minute != countedMinute
        countedMinute = minute
        for row in near.values where row.item.kind != .heading {
            row.currentIndex = row.data.currentIndex(at: now)
            row.laterIndex = row.data.laterIndex(at: now)
            let current = row.current
            if current?.id != row.currentID {
                // Its title ended. The next one leaves the evening for the
                // left of the line.
                if let current, let (key, block) = row.blocks.first(where: { $0.value.programmeID == current.id }) {
                    if boxFocus?.programmeID == block.programmeID { hideBox(animated: false) }
                    row.blocks[key] = nil
                    recycle(block)
                }
                showCurrent(row)
                handed.append(row)
            }
            // The minutes until an event count down, and one that can't be
            // placed is over some hours after it must have begun.
            if let stage = row.data.event?.stage(at: now), stage != row.stage || (isNewMinute && stage == .upcoming) { showCurrent(row) }
            placeWait(row)
        }
        for row in handed {
            if crossing, row.current != nil { cross(row) }
            onHandover?(row.item.id)
        }
        return !handed.isEmpty
    }

    private func placeWait(_ row: Row) {
        guard let current = row.current else {
            row.wait.isHidden = true
            return
        }
        // Starts just under the words, so it always meets the line.
        let from = drift - 2
        let width = place(of: current.end) - guide.gap - from
        row.wait.isHidden = width <= 2
        row.wait.bounds = CGRect(x: 0, y: 0, width: max(0, width), height: guide.waitThickness)
        row.wait.position = CGPoint(x: from, y: guide.lineY)
        // Nothing says when an event ends.
        let fades = current.eventChannel != nil
        guard fades != (row.wait.colors != nil) else { return }
        let tone = LiveGuideTone.white(LiveGuideTone.strong)
        row.wait.backgroundColor = fades ? nil : tone.cgColor
        row.wait.colors = fades ? [tone.cgColor, tone.cgColor, tone.withAlphaComponent(0).cgColor] : nil
        row.wait.locations = fades ? [0, 0.72, 1] : nil
    }

    // MARK: Header

    private func updateClock() {
        let minute = Int((now.timeIntervalSinceReferenceDate / 60).rounded(.down))
        guard minute != shownMinute else { return }
        shownMinute = minute
        clockLabel.font = fonts.clock
        clockLabel.text = LiveGuideText.time(now)
        clockLabel.alpha = LiveGuideTone.primary
        clockLabel.place(x: metrics.wordsX, y: 0, width: clockLabel.naturalWidth, height: guide.headerHeight)
    }

    /// One mark at each hour to the guide's end. The first hour of another
    /// day carries the day's name.
    private func updateMarks() {
        let hour: TimeInterval = 3600
        let first = (now.timeIntervalSinceReferenceDate / hour).rounded(.up) * hour
        let end = now.timeIntervalSinceReferenceDate + TimeInterval(LiveGuideMetrics.hours) * hour
        // The marks only change when an hour passes.
        guard first != firstMark || marks.isEmpty else { return }
        firstMark = first
        var wanted: Set<TimeInterval> = []
        var time = first
        while time < end {
            wanted.insert(time)
            if marks[time] == nil {
                let label = LiveGuideHeaderText.mark(at: Date(timeIntervalSinceReferenceDate: time), fonts: fonts, mirrored: isMirrored)
                label.place(x: place(of: Date(timeIntervalSinceReferenceDate: time)), y: 0, width: label.naturalWidth,
                            height: guide.headerHeight)
                marksContainer.addSubview(label)
                marks[time] = label
            }
            time += hour
        }
        for (time, label) in marks where !wanted.contains(time) {
            label.removeFromSuperview()
            marks[time] = nil
        }
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != laidOutSize {
            laidOutSize = bounds.size
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layoutFrame()
            layoutScroll()
            CATransaction.commit()
        }
        playWaitingArrival()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { setNeedsLayout() }
    }

    private func layoutFrame() {
        let size = bounds.size
        content.bounds = CGRect(origin: .zero, size: size)
        content.center = CGPoint(x: size.width / 2, y: size.height / 2)
        let top = guide.headerHeight
        header.frame = CGRect(x: 0, y: 0, width: size.width, height: top)
        rowsClip.frame = CGRect(x: 0, y: top, width: size.width, height: max(0, size.height - top))
        pinnedBackground.frame = CGRect(x: 0, y: 0, width: guide.pinnedWidth, height: rowsClip.bounds.height)
        rowsFade.frame = CGRect(x: guide.pinnedWidth, y: 0, width: guide.fadeWidth, height: rowsClip.bounds.height)
        cornerBackground.frame = CGRect(x: 0, y: 0, width: guide.pinnedWidth, height: top)
        cornerFade.frame = CGRect(x: guide.pinnedWidth, y: 0, width: guide.fadeWidth, height: top)
        bottomFade.isHidden = guide.bottomFade <= 0
        bottomFade.frame = CGRect(x: 0, y: size.height - guide.bottomFade, width: size.width, height: guide.bottomFade)
    }

    /// Everything that follows the offset and the time. A glide passes
    /// `reachingFrom`, so what it crosses on the way is drawn too; what lies
    /// beyond it waits until the guide is at rest.
    private func layoutScroll(reachingFrom start: CGPoint? = nil, keeping known: [String: Row]? = nil) {
        placeContainers(at: offset)
        guard bounds.width > 0, origin != nil else {
            for row in (known ?? [:]).values { letGo(row) }
            if known != nil { near = [:] }
            return
        }
        let atRest = start == nil && !isScrolling
        let from = start ?? offset
        reconcileRows(from: from.y, to: offset.y, known: known)
        placeSpine()
        for row in near.values where row.item.kind != .heading {
            layoutEvening(row, low: min(from.x, offset.x) + drift, high: max(from.x, offset.x) + drift + eveningWidth, atRest: atRest)
        }
        fillAtRest = !atRest
        if atRest { fillLater() }
        let edge = stickyEdge(at: offset.x)
        for row in near.values {
            for block in row.blocks.values where !block.words.isHidden {
                block.words.layer.position = CGPoint(x: block.wordsOffset(forEdge: edge), y: 0)
            }
        }
        let scrolled = offset.x > 2
        if scrolled != isScrolled {
            isScrolled = scrolled
            LiveGuideMotion.fade(rowsFade, to: scrolled ? 1 : 0, animated: true, duration: 0.25)
            LiveGuideMotion.fade(cornerFade, to: scrolled ? 1 : 0, animated: true, duration: 0.25)
        }
        refreshFocus()
        report(isMoving: !atRest)
    }

    private func stripPosition(at offset: CGPoint, drift: CGFloat) -> CGPoint {
        CGPoint(x: snapped(guide.pinnedWidth - offset.x) - drift,
                y: snapped(guide.rowsTopInset - (offset.y - CGFloat(baseRow) * guide.rowHeight)))
    }

    private func placeContainers(at offset: CGPoint) {
        placedDrift = drift
        let strip = stripPosition(at: offset, drift: placedDrift)
        stripContainer.layer.position = strip
        pinnedContainer.layer.position = CGPoint(x: 0, y: strip.y)
        marksContainer.layer.position = CGPoint(x: strip.x, y: 0)
    }

    /// The now line runs from the first row to the last. Only the stretch
    /// around where rows are placed from is drawn.
    private func placeSpine() {
        let first = max(0, baseRow - Self.baseReach * 2), last = min(list.count, baseRow + Self.baseReach * 2)
        spine.isHidden = last <= first
        spine.frame = CGRect(x: guide.pinnedWidth - guide.spineWidth, y: top(of: first), width: guide.spineWidth,
                             height: CGFloat(max(0, last - first)) * guide.rowHeight)
    }

    /// Where along the evening words are held beside the now line.
    private func stickyEdge(at offsetX: CGFloat) -> CGFloat { offsetX + drift + guide.inset }

    /// Tells the page which channels are on screen, when that or whether
    /// they're moving has changed, and asks for their logos once they're
    /// still.
    private func report(isMoving: Bool) {
        let ids = rowsOnScreen.compactMap { near[$0]?.item }.filter { $0.kind != .heading }.map(\.id)
        guard ids != shown || isMoving != shownMoving else { return }
        shown = ids
        shownMoving = isMoving
        onShowing?(ids, isMoving)
        if isMoving { readLogosAhead() } else { readLogos() }
    }

    /// Says it all again, for a page that has come back.
    func reportAgain() {
        shownMoving = nil
        report(isMoving: isMoving)
    }

    // MARK: Logos

    private func applyLogo(_ row: Row, animated: Bool) {
        guard row.item.kind != .heading else { return }
        switch logos.look(row.item.logoURL, room: metrics.logoRoom, scale: scale) {
        case .none: row.cell.showLogo(nil, isMissing: true, metrics: metrics, animated: animated)
        case .waiting: row.cell.showLogo(nil, isMissing: false, metrics: metrics, animated: false)
        case .ready(let image): row.cell.showLogo(image, isMissing: false, metrics: metrics, animated: animated)
        }
    }

    /// The rows this will come to rest on, once a finger has let go. Their
    /// logos are read while it's still on its way.
    func willLand(at y: CGFloat) { logoReach.landing = rows(from: y, to: y, margin: 0) }

    /// The page has gone: no logo is asked for and nothing more is drawn off
    /// screen until it's back. What a pass still to come would have drawn,
    /// and the logos it would have asked for, wait for `resumeReading()`.
    private(set) var isReadingStopped = false

    func stopReading() {
        isReadingStopped = true
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(fillSlice), object: nil)
        logoReach.stop()
        logos.stop()
    }

    /// The page is back. Whoever calls this lays the guide out again, which
    /// asks for what it shows.
    func resumeReading() { isReadingStopped = false }

    private func readLogosAhead() {
        guard !isReadingStopped else { return }
        guard let rows = logoReach.rows(onScreen: rowsOnScreen, y: offset.y, rowHeight: guide.rowHeight, count: list.count,
                                        at: CACurrentMediaTime()) else { return }
        logos.want(rows.compactMap { list[$0].logoURL }, room: metrics.logoRoom, scale: scale)
    }

    /// The ones on screen first, then the ones either side.
    private func readLogos() {
        guard !isReadingStopped else { return }
        logoReach.stop()
        let onScreen = rowsOnScreen
        let beside = near.keys.filter { !onScreen.contains($0) }.sorted { abs($0 - onScreen.lowerBound) < abs($1 - onScreen.lowerBound) }
        logos.want((Array(onScreen) + beside).compactMap { near[$0]?.item.logoURL }, room: metrics.logoRoom, scale: scale)
    }

    private func logoArrived(_ address: String) {
        for row in near.values where row.item.logoURL == address { applyLogo(row, animated: true) }
    }

    // MARK: Titles on and near the screen

    /// Draws what lies a screen either side of what's on screen, ready for the
    /// next move, a few milliseconds at a time.
    @objc private func fillSlice() {
        guard !isReadingStopped, !isMoving, !bounds.isEmpty, origin != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let isDone = fill(until: CACurrentMediaTime() + Self.sliceLength)
        CATransaction.commit()
        if isDone { readLogos() } else { fillLater() }
    }

    private func fillLater() {
        guard !isReadingStopped else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(fillSlice), object: nil)
        perform(#selector(fillSlice), with: nil, afterDelay: 0.008, inModes: [.common])
    }

    /// True once there's nothing left to draw.
    private func fill(until deadline: CFTimeInterval) -> Bool {
        let x = offset.x + drift
        let onScreen = rowsOnScreen
        let beside = rows(from: offset.y, to: offset.y, margin: rowsHeight).filter { !onScreen.contains($0) }
        // Along the rows on screen first, as Right and a swipe go there.
        for index in Array(onScreen) + beside {
            var row = near[index]
            if row == nil {
                guard CACurrentMediaTime() < deadline else { return false }
                row = addRow(list[index], at: index)
            }
            guard let row, row.item.kind != .heading else { continue }
            if let filledAt = row.filledAt, abs(filledAt - x) < eveningWidth / 10 { continue }
            guard CACurrentMediaTime() < deadline else { return false }
            layoutEvening(row, low: x - eveningWidth, high: x + eveningWidth * 2, atRest: true)
            row.filledAt = x
        }
        return true
    }

    /// Draws all of it now, for tests.
    func fillNow() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        _ = fill(until: .infinity)
        CATransaction.commit()
    }

    /// Draws a row's later titles and the lines through its gaps between two
    /// places along the evening. At rest what's more than a screen away is
    /// given back.
    private func layoutEvening(_ row: Row, low: CGFloat, high: CGFloat, atRest: Bool) {
        let programmes = row.data.programmes
        var index = firstLater(in: row, endingAfter: low)
        while index <= programmes.count {
            let next = index < programmes.count ? programmes[index] : nil
            let gapEnd = next.map { place(of: $0.start) }
            layoutGap(row, before: index, end: gapEnd)
            guard let next, let start = gapEnd, start < high else { break }
            let key = next.start.timeIntervalSinceReferenceDate
            if row.blocks[key] == nil { row.blocks[key] = makeBlock(next, start: start, in: row) }
            index += 1
        }
        guard atRest else { return }
        let first = offset.x + drift - eveningWidth, last = first + eveningWidth * 3
        for (key, gap) in row.gaps where gap.frame.maxX < first || gap.frame.minX > last {
            row.gaps[key] = nil
            recycle(gap)
        }
        let focused = focusedStart(in: row)
        for (key, block) in row.blocks where (block.start + block.length < first || block.start > last) && key != focused {
            row.blocks[key] = nil
            recycle(block)
        }
    }

    /// The dim line up to the title at `index`, from the one before it. With
    /// nothing on now it starts at the now line, and after the last title it
    /// runs to the guide's end.
    private func layoutGap(_ row: Row, before index: Int, end: CGFloat?) {
        let programmes = row.data.programmes
        let from: CGFloat
        if index > row.laterIndex || row.currentIndex != nil {
            guard index > 0 else { return }
            let before = programmes[index - 1]
            if before.eventChannel != nil {
                // After an event that's on, its own line fades out. One still
                // to come has the line run on, with no gap at a guessed end.
                if index - 1 == row.currentIndex {
                    if let done = row.gaps.removeValue(forKey: .infinity) { recycle(done) }
                    return
                }
                from = place(of: before.end) - guide.gap
            } else {
                from = place(of: before.end)
            }
        } else {
            from = drift + guide.gap
        }
        let to = end.map { $0 - guide.gap } ?? place(of: now.addingTimeInterval(TimeInterval(LiveGuideMetrics.hours) * 3600))
        let key = index < programmes.count ? programmes[index].start.timeIntervalSinceReferenceDate : .infinity
        // Titles a minute apart meet, as the timetable is only so exact.
        guard to - from > max(guide.gap, guide.pointsPerMinute * 2) else {
            if let done = row.gaps.removeValue(forKey: key) { recycle(done) }
            return
        }
        let line: CALayer
        if let known = row.gaps[key] {
            line = known
        } else {
            line = idleGaps.popLast() ?? CALayer()
            line.backgroundColor = LiveGuideTone.white(LiveGuideTone.line).cgColor
            row.strip.layer.insertSublayer(line, at: 0)
            row.gaps[key] = line
        }
        line.frame = CGRect(x: from, y: guide.lineY - guide.lineThickness / 2, width: to - from, height: guide.lineThickness)
        line.cornerRadius = guide.lineThickness / 2
    }

    /// The first later title that ends past `place`, by halving.
    private func firstLater(in row: Row, endingAfter low: CGFloat) -> Int {
        let programmes = row.data.programmes
        var lower = min(row.laterIndex, programmes.count), upper = programmes.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if place(of: programmes[middle].end) > low { upper = middle } else { lower = middle + 1 }
        }
        return lower
    }

    private func makeBlock(_ programme: LiveProgramme, start: CGFloat, in row: Row) -> LiveGuideBlock {
        let block = idleBlocks.popLast() ?? LiveGuideBlock(mirrored: isMirrored)
        let length = max(0, place(of: programme.end) - start - guide.gap)
        block.configure(programme, title: titleFor(programme), start: start, length: length, recording: row.data.recordings[programme.id], metrics: guide, fonts: fonts)
        row.strip.addSubview(block)
        return block
    }

    private func recycle(_ block: LiveGuideBlock) {
        block.removeFromSuperview()
        idleBlocks.append(block)
    }

    private func recycle(_ gap: CALayer) {
        gap.removeFromSuperlayer()
        idleGaps.append(gap)
    }

    private func release(blocksOf row: Row) {
        if boxFocus?.programmeID != nil, boxFocus?.channelID == row.item.id { hideBox(animated: false) }
        for block in row.blocks.values { recycle(block) }
        for gap in row.gaps.values { recycle(gap) }
        row.blocks = [:]
        row.gaps = [:]
        row.filledAt = nil
    }

    // MARK: Finding things

    /// The row a channel has, when it's near the screen.
    func row(_ channelID: String) -> Row? { near.values.first { $0.item.id == channelID } }

    /// What's on a channel, as drawn when it has a row and read afresh when it
    /// hasn't. Nil for a heading and past either end.
    func data(at index: Int) -> LivePlaylistGuideRow? {
        if let row = near[index] { return row.item.kind == .heading ? nil : row.data }
        guard let item = list.item(at: index), item.kind != .heading else { return nil }
        return read(item, now)
    }

    /// What's on now on a channel near the screen.
    func currentProgramme(_ channelID: String) -> LiveProgramme? { row(channelID)?.current }

    /// What's at a point in the canvas.
    func hit(at point: CGPoint) -> Hit? {
        let spot = content.convert(point, from: self)
        if spot.y < guide.headerHeight { return spot.x < guide.pinnedWidth ? .clock : nil }
        let y = spot.y - guide.headerHeight - guide.rowsTopInset + offset.y
        guard y >= 0, guide.rowHeight > 0 else { return nil }
        guard let row = near[Int(y / guide.rowHeight)], row.item.kind != .heading else { return nil }
        if spot.x < guide.pinnedWidth { return .channel(id: row.item.id, row: row.index) }
        let x = spot.x - guide.pinnedWidth + offset.x + drift
        for programme in row.data.programmes.dropFirst(row.laterIndex) {
            if x < place(of: programme.start) { return nil }
            if x <= place(of: programme.end) - guide.gap { return .programme(programme, row: row.index) }
        }
        return nil
    }

    /// A row in the canvas, wherever the guide is scrolled to.
    func rowFrame(_ index: Int) -> CGRect {
        convert(CGRect(x: 0, y: guide.rowTop(index) - offset.y, width: bounds.width, height: guide.rowHeight), from: content)
    }

    /// The part of it left of the now line, for the row a menu lifts.
    func channelFrame(_ index: Int) -> CGRect {
        convert(CGRect(x: 0, y: guide.rowTop(index) - offset.y, width: guide.pinnedWidth - 4, height: guide.rowHeight), from: content)
    }

    /// The focus box's frame for a target, in the canvas. Nil when its row
    /// isn't near the screen.
    func frame(of focus: Focus) -> CGRect? {
        guard let host = boxHost(for: focus) else { return nil }
        return convert(host.frame, from: host.view)
    }

    // MARK: Focus

    /// Moves the focus box. The old one fades as the new one arrives. A row
    /// that isn't there yet gets it once the offset has brought it near.
    func setFocus(_ focus: Focus?, animated: Bool = true) {
        self.focus = focus
        refreshFocus(animated: animated)
    }

    /// The box's colour: white, or the title's own with Theme Mode Adaptive.
    func setRingColour(_ colour: UIColor, animated: Bool) {
        guard colour != ringColour else { return }
        ringColour = colour
        for box in boxes {
            let from = box.presentation()?.borderColor ?? box.borderColor
            box.borderColor = colour.cgColor
            box.removeAnimation(forKey: "ring")
            guard animated, !LiveGuideMotion.isReduced, box.opacity > 0 else { continue }
            let change = CABasicAnimation(keyPath: "borderColor")
            change.fromValue = from
            change.toValue = colour.cgColor
            change.duration = 0.9
            change.timingFunction = CAMediaTimingFunction(name: .default)
            box.add(change, forKey: "ring")
        }
    }

    private func applyBoxStyle() {
        for box in boxes {
            box.borderWidth = guide.rimWidth
            box.borderColor = ringColour.cgColor
        }
    }

    private func focusedStart(in row: Row) -> TimeInterval? {
        guard let focus, focus.channelID == row.item.id, let id = focus.programmeID else { return nil }
        return row.data.programmes.dropFirst(row.laterIndex).first { $0.id == id }?.start.timeIntervalSinceReferenceDate
    }

    private func nearRow(for focus: Focus) -> Row? {
        if let row = near[focus.row], row.item.id == focus.channelID { return row }
        return row(focus.channelID)
    }

    private func boxHost(for focus: Focus) -> (view: UIView, frame: CGRect, block: LiveGuideBlock?)? {
        guard let row = nearRow(for: focus), row.item.kind != .heading else { return nil }
        guard let id = focus.programmeID else { return (row.cell, metrics.channelFocusBox, nil) }
        guard let programme = row.data.programmes.dropFirst(row.laterIndex).first(where: { $0.id == id }) else { return nil }
        let key = programme.start.timeIntervalSinceReferenceDate
        let block = row.blocks[key] ?? makeBlock(programme, start: place(of: programme.start), in: row)
        row.blocks[key] = block
        return (row.strip, guide.blockFocusFrame(x: block.start, width: block.focusLength), block)
    }

    private func refreshFocus(animated: Bool = false) {
        // A row that's picked up is lit whole, so it has no box.
        let wanted = editing?.lifted == nil ? focus : nil
        let host = wanted.flatMap(boxHost(for:))
        if let wanted, let host, let old = boxFocus, old.channelID == wanted.channelID, old.programmeID == wanted.programmeID {
            // The same thing, perhaps in a new place or drawn again.
            let box = boxes[boxIndex]
            if box.superlayer !== host.view.layer { attach(box, to: host.view, over: host.block != nil) }
            box.frame = host.frame
            boxFocus = wanted
            styleFocus(wanted, host.block, focused: true, animated: false)
            return
        }
        if boxFocus != nil { hideBox(animated: animated) }
        guard let wanted, let host else { return }
        boxIndex = (boxIndex + 1) % boxes.count
        let box = boxes[boxIndex]
        box.removeAllAnimations()
        box.opacity = 0
        attach(box, to: host.view, over: host.block != nil)
        box.frame = host.frame
        box.cornerRadius = min(guide.focusRadius, host.frame.height / 2)
        box.borderColor = ringColour.cgColor
        LiveGuideMotion.fade(box, to: 1, animated: animated)
        boxFocus = wanted
        styleFocus(wanted, host.block, focused: true, animated: animated)
    }

    private func attach(_ box: LiveGuideFocusBox, to view: UIView, over: Bool) {
        box.removeFromSuperlayer()
        if over {
            // Over the row's other titles, under the focused one's words.
            box.zPosition = 1
            view.layer.addSublayer(box)
        } else {
            box.zPosition = 0
            view.layer.insertSublayer(box, at: 0)
        }
    }

    private func hideBox(animated: Bool) {
        guard let old = boxFocus else { return }
        boxFocus = nil
        styleFocus(old, nil, focused: false, animated: animated)
        LiveGuideMotion.fade(boxes[boxIndex], to: 0, animated: animated)
    }

    private func styleFocus(_ focus: Focus, _ known: LiveGuideBlock?, focused: Bool, animated: Bool) {
        if let known {
            known.setFocused(focused, animated: animated)
        } else if let row = nearRow(for: focus) {
            if let id = focus.programmeID {
                row.blocks.values.first { $0.programmeID == id }?.setFocused(focused, animated: animated)
            } else {
                row.cell.setFocused(focused, animated: animated)
            }
        }
    }

    private func applyTuned(animated: Bool) {
        for row in near.values {
            row.cell.setTuned(row.item.id == tunedChannelID, metrics: metrics, animated: animated)
        }
    }

    /// What has the box on screen, for tests.
    var shownFocus: Focus? { boxFocus }

    // MARK: Edit Order

    /// Opens, changes or closes Edit Order: the evening steps back, each row
    /// gets a grip, and a row that's picked up is the one bright thing on the
    /// page. Moving it is a new list, shown with `animated`.
    func setEditing(_ editing: Editing?, animated: Bool) {
        guard editing != self.editing else { return }
        if liftTravel != 0, let id = self.editing?.lifted, editing?.lifted != id, let row = row(id) {
            // Let go: from under the finger into its place.
            let from = row.cell.layer.position.y
            liftTravel = 0
            if animated, !LiveGuideMotion.isReduced {
                LiveGuideMotion.run(row.cell.layer, "position.y", values: [from, row.cell.layer.position.y], duration: 0.3)
            }
        }
        self.editing = editing
        for row in near.values { applyPlace(row, animated: animated) }
        let isUp = editing?.lifted != nil
        let evening: CGFloat = editing == nil ? 1 : metrics.liftsLight ? 0.16 * (isUp ? 0.42 : 1) : 0
        LiveGuideMotion.fade(stripContainer.layer, to: evening, animated: animated, duration: 0.25)
        let quiet: CGFloat = editing == nil ? 1 : metrics.liftsLight ? 0.16 : 0
        LiveGuideMotion.fade(marksContainer.layer, to: quiet, animated: animated, duration: 0.25)
        LiveGuideMotion.fade(spine, to: editing == nil ? 1 : 0.16, animated: animated, duration: 0.25)
        refreshFocus(animated: animated)
    }

    private func applyPlace(_ row: Row, animated: Bool) {
        guard row.item.kind != .heading else { return }
        let place: LivePlaylistGuideCell.Place
        if let editing {
            place = editing.lifted == nil ? .editing : editing.lifted == row.item.id ? .lifted : .waiting
        } else {
            place = .usual
        }
        row.cell.setPlace(place, metrics: metrics, width: bounds.width, animated: animated)
        row.strip.isHidden = place == .lifted
    }

    /// How far a finger holds the picked-up row from its place in the list,
    /// for touch. Putting the row down with `setEditing` sets it back to zero.
    var liftTravel: CGFloat = 0 {
        didSet {
            guard liftTravel != oldValue, let id = editing?.lifted, let row = row(id) else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            row.cell.layer.removeAnimation(forKey: "arrival.position.y")
            row.cell.layer.position.y = top(of: row.index) + liftTravel
            CATransaction.commit()
        }
    }

    // MARK: Offset

    /// Scrolls the guide. An animated move is one glide, which a later one may
    /// take over from wherever it has got to. A scroll view passes `isMoving`
    /// while a finger or a fling moves it, and calls once more without it
    /// when it stops: until then nothing is read from the service.
    func setOffset(_ target: CGPoint, animated: Bool, isMoving: Bool = false) {
        isScrolling = isMoving
        if animated, window != nil, !LiveGuideMotion.isReduced {
            glide(to: target)
            return
        }
        endGlide()
        offset = target
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rebaseIfNeeded(around: target.y)
        layoutScroll()
        CATransaction.commit()
    }

    var isGliding: Bool { CACurrentMediaTime() < glideEnd }
    var isMoving: Bool { isScrolling || isGliding }

    /// Where the guide is on screen right now, part-way through a glide or at
    /// rest.
    var shownOffset: CGPoint {
        guard isGliding, let position = stripContainer.layer.presentation()?.position else { return offset }
        return CGPoint(x: guide.pinnedWidth - position.x - glideDrift,
                       y: guide.rowsTopInset - position.y + CGFloat(baseRow) * guide.rowHeight)
    }

    /// One glide from wherever the guide is to `target`, worked out here and
    /// handed to the render server whole, as `LiveGuideCanvas` does, so
    /// nothing runs per frame.
    private func glide(to target: CGPoint) {
        var from = shownOffset
        // A long way off: only the last stretch is drawn on the way there.
        // Holding Down in a long list steps many rows at a time, and draws no
        // more for it.
        let reachX = max(bounds.width, 1) * 1.5, reachY = max(rowsHeight, 1) * 0.35
        if abs(target.x - from.x) > reachX { from.x = target.x + (from.x > target.x ? reachX : -reachX) }
        if abs(target.y - from.y) > reachY { from.y = target.y + (from.y > target.y ? reachY : -reachY) }
        endGlide()
        offset = target
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rebaseIfNeeded(around: target.y)
        guard abs(from.x - target.x) > 0.25 || abs(from.y - target.y) > 0.25 else {
            layoutScroll()
            CATransaction.commit()
            return
        }
        glideEnd = CACurrentMediaTime() + LiveGuideMotion.glide
        layoutScroll(reachingFrom: from)
        CATransaction.commit()

        let steps = 24
        let nowPlace = drift
        let offsets = (0...steps).map { step -> CGPoint in
            let eased = 1 - pow(1 - CGFloat(step) / CGFloat(steps), 3)
            return CGPoint(x: from.x + (target.x - from.x) * eased, y: from.y + (target.y - from.y) * eased)
        }
        let strip = offsets.map { stripPosition(at: $0, drift: nowPlace) }
        add(strip.map { NSValue(cgPoint: $0) }, "position", to: stripContainer.layer)
        add(strip.map { NSValue(cgPoint: CGPoint(x: 0, y: $0.y)) }, "position", to: pinnedContainer.layer)
        add(strip.map { NSValue(cgPoint: CGPoint(x: $0.x, y: 0)) }, "position", to: marksContainer.layer)
        if from.x != target.x { glideWords(offsets.map { stickyEdge(at: $0.x) }) }
        glideDrift = nowPlace
        // Once it has come to rest, what's a screen either side is drawn. A step before then starts this wait again,
        // so a held direction never pays for it.
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(fillWhenAtRest), object: nil)
        perform(#selector(fillWhenAtRest), with: nil, afterDelay: LiveGuideMotion.glide + 0.06, inModes: [.common])
    }

    /// Words that are held beside the line, or let go of, on the way.
    private func glideWords(_ edges: [CGFloat]) {
        guard let first = edges.first, let last = edges.last else { return }
        let furthest = max(first, last), middle = edges[edges.count / 2]
        for row in near.values {
            for block in row.blocks.values where !block.words.isHidden && block.start < furthest {
                let end = block.wordsOffset(forEdge: last)
                if block.wordsOffset(forEdge: first) == end, block.wordsOffset(forEdge: middle) == end { continue }
                add(edges.map { NSNumber(value: Double(block.wordsOffset(forEdge: $0))) }, "position.x", to: block.words.layer)
                glidingBlocks.append(block)
            }
        }
    }

    @objc private func fillWhenAtRest() {
        guard fillAtRest, !isMoving else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutScroll()
        CATransaction.commit()
    }

    private func add(_ values: [Any], _ keyPath: String, to layer: CALayer) {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values
        animation.calculationMode = .linear
        animation.duration = LiveGuideMotion.glide
        layer.add(animation, forKey: "glide")
    }

    /// Stops a glide where the next one will pick it up from.
    private func endGlide() {
        guard glideEnd > 0 else { return }
        glideEnd = 0
        for layer in [stripContainer.layer, pinnedContainer.layer, marksContainer.layer] { layer.removeAnimation(forKey: "glide") }
        for block in glidingBlocks { block.words.layer.removeAnimation(forKey: "glide") }
        glidingBlocks.removeAll(keepingCapacity: true)
    }

    // MARK: Motion

    /// After a channel was moved, removed or sorted: rows glide from where
    /// they were.
    private func glideRows(from old: [ObjectIdentifier: CGFloat]) {
        guard window != nil, !LiveGuideMotion.isReduced else { return }
        for row in near.values {
            let top = row.cell.layer.position.y
            guard let from = old[ObjectIdentifier(row)], abs(from - top) > 1 else { continue }
            if row.item.id == editing?.lifted, liftTravel != 0 { continue }
            for layer in [row.cell.layer, row.strip.layer] {
                LiveGuideMotion.run(layer, "position.y", values: [from, top], duration: 0.3)
            }
        }
    }

    /// An arrival asked for before the guide is on screen plays once it is.
    private func playWaitingArrival() {
        guard let arrival = waitingArrival, window != nil, !bounds.isEmpty else { return }
        waitingArrival = nil
        play(arrival)
    }

    func play(_ arrival: Arrival) {
        guard !LiveGuideMotion.isReduced else { return }
        guard window != nil, !bounds.isEmpty else {
            waitingArrival = arrival
            return
        }
        switch arrival {
        case .opening:
            let first = rowsOnScreen.lowerBound
            for index in rowsOnScreen {
                guard let row = near[index] else { continue }
                let delay = Double(index - first) * 0.045
                LiveGuideMotion.run(row.cell.layer, "opacity", values: [0, 1], duration: 0.48, delay: delay)
                LiveGuideMotion.run(row.cell.layer, "transform.translation.y", values: [14, 0], duration: 0.48, delay: delay)
                draw(row, delay: delay)
            }
        case .change:
            LiveGuideMotion.run(content.layer, "opacity", values: [0.25, 1], duration: 0.26, timing: CAMediaTimingFunction(name: .easeOut))
        }
    }

    /// A channel's line drawn out of the now line, its titles appearing along
    /// it in turn.
    private func draw(_ row: Row, delay: CFTimeInterval) {
        LiveGuideMotion.run(row.wait, "transform.scale.x", values: [0, 1], duration: 0.7, delay: delay + 0.16)
        let nowPlace = drift
        for block in row.blocks.values where block.start - nowPlace < 2400 {
            LiveGuideMotion.run(block.layer, "opacity", values: [0, 1], duration: 0.42,
                                delay: delay + 0.26 + Double(max(0, block.start - nowPlace)) * 0.00022)
        }
    }

    /// One title handing over to the next, across the line.
    private func cross(_ row: Row) {
        guard window != nil, !LiveGuideMotion.isReduced else { return }
        let title = row.cell.titleLabel.layer
        LiveGuideMotion.run(title, "opacity", values: [0, title.opacity], duration: 0.62)
        LiveGuideMotion.run(title, "transform.translation.x", values: [guide.crossDistance, 0], duration: 0.62)
        LiveGuideMotion.run(row.wait, "transform.scale.x", values: [0, 0, 1], keyTimes: [0, 0.3, 1], duration: 0.9)
    }

    // MARK: Starting again

    /// Draws every title's words again, for when what they may say has
    /// changed. Nothing moves and the box stays where it is.
    func redrawWords() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for row in near.values {
            release(blocksOf: row)
            showCurrent(row)
        }
        layoutScroll()
        CATransaction.commit()
    }

    /// Writes every time again, for another time zone or a 12 or 24-hour
    /// clock. Nothing moves.
    func redrawTimes() {
        clearHeader()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateMarks()
        updateClock()
        CATransaction.commit()
        redrawWords()
    }

    private func clearHeader() {
        for label in marks.values { label.removeFromSuperview() }
        marks = [:]
        firstMark = 0
        shownMinute = -1
    }

    /// New sizes: everything is drawn again.
    private func rebuild() {
        fonts = LiveGuideFonts(guide)
        endGlide()
        hideBox(animated: false)
        for row in Array(near.values) + idleRows {
            row.cell.removeFromSuperview()
            row.strip.removeFromSuperview()
        }
        near = [:]
        idleRows = []
        idleBlocks = []
        idleGaps = []
        clearHeader()
        if origin != nil { origin = now }
        applyBoxStyle()
        laidOutSize = .zero
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutFrame()
        CATransaction.commit()
        if origin != nil { apply(list, now: now) }
        setNeedsLayout()
    }

    /// How many views exist, for tests: rows in use and waiting to be used
    /// again, and the titles in them.
    var load: (rows: Int, idleRows: Int, titles: Int, idleTitles: Int) {
        (near.count, idleRows.count, near.values.reduce(0) { $0 + $1.blocks.count }, idleBlocks.count)
    }
}

/// The hours along the top, drawn the same by the guide and by the now line's
/// move between two guides.
@MainActor
enum LiveGuideHeaderText {
    static func mark(at date: Date, fonts: LiveGuideFonts, mirrored: Bool) -> LiveGuideLabel {
        let label = LiveGuideLabel(mirrored: mirrored)
        let base: [NSAttributedString.Key: Any] = [.font: fonts.mark, .foregroundColor: LiveGuideTone.white(LiveGuideTone.tertiary)]
        let text = NSMutableAttributedString()
        if !Calendar.current.isDate(date, inSameDayAs: date.addingTimeInterval(-3600)) {
            text.append(NSAttributedString(string: LiveGuideText.day(date), attributes: [
                .font: fonts.markStrong, .foregroundColor: LiveGuideTone.white(LiveGuideTone.strong)
            ]))
            text.append(NSAttributedString(string: "\u{2002}", attributes: base))
        }
        text.append(NSAttributedString(string: LiveGuideText.time(date), attributes: base))
        label.attributedText = text
        return label
    }
}
