import UIKit

/// Live's guide, drawn: the time header, every channel's tile, name and
/// what's on left of the now line, and the rest of the evening to scale on
/// its right, each later title set on its channel's line at its start time.
/// What stands left of the line is a playlist's own row (`LivePlaylistGuideCell`),
/// so Vivid's own channels and a playlist's look the same.
///
/// It is a passive picture. It takes rows and an offset, never takes focus
/// or touches, and is hidden from VoiceOver; the page that owns it decides
/// what a press means. Apple TV moves it one glide at a time and draws its
/// one focus box here; iPad and the open iPhone Duo put it under a scroll
/// view and pass that view's offset on.
///
/// Moving costs no layout. Words are labels drawn once when their title
/// comes within reach of the screen, pooled, and afterwards only moved. A
/// glide is handed to the render server whole, so it stays smooth whatever
/// the main thread is doing.
@MainActor
final class LiveGuideCanvas: UIView {
    /// What the focus box is on.
    enum Focus: Hashable {
        /// A channel and what's on it, left of the line.
        case channel(String)
        /// A later title, by `LiveProgramme.id`.
        case programme(String)
        case add
    }

    /// What a point is over.
    enum Hit: Hashable {
        case channel(String)
        case programme(LiveProgramme)
        case add
        /// The clock, which returns the guide to now.
        case clock
    }

    /// A moment worth animating.
    enum Arrival {
        /// Live opens: the names arrive, then each line is drawn out of the
        /// now line.
        case opening
        /// A new channel's line is drawn while its titles fly to it.
        case added(String)
        /// A channel was shuffled again.
        case reshuffled(String)
        /// My Channels takes a playlist's place: the guide comes up from
        /// faint, as a playlist's does.
        case change
    }

    var metrics: LiveGuideMetrics {
        didSet {
            guard metrics != oldValue else { return }
            rowMetrics = metrics.rows
            rebuild()
        }
    }
    /// The sizes of what stands left of the now line: a playlist's rows'.
    private(set) var rowMetrics: LivePlaylistGuideMetrics
    /// The logo or backdrop on each channel's tile.
    let tiles: LiveGuideTiles
    /// It was on screen and has left it. One that was never on screen, as in
    /// a test, reads as it's given rows.
    private var isDetached = false

    private(set) var rows: [LiveGuideRow] = []
    private(set) var showsAdd = false
    private(set) var now = Date()
    /// How far the guide is scrolled: `x` past now, `y` past the first row.
    private(set) var offset: CGPoint = .zero
    private(set) var focus: Focus?
    /// The channel that's playing: it has a lighter shape behind it, and
    /// still bars after its name.
    var tunedChannelID: String? {
        didSet { if tunedChannelID != oldValue { applyTuned(animated: true) } }
    }
    /// What's on changed on this channel, because its title ended.
    var onHandover: ((String) -> Void)?
    /// What a title is called in the guide. A page that hides episode
    /// spoilers gives its own, and calls `redrawWords()` when the setting
    /// changes.
    var titleFor: @MainActor (LiveProgramme) -> String = LiveGuideText.title

    // MARK: Parts

    @MainActor
    final class Row {
        let id: String
        var data: LiveGuideRow
        var index = 0
        /// What's on now, as an index into `data.programmes`.
        var currentIndex = 0
        /// The title the cell shows, so a new one is noticed.
        var currentID: String?
        let cell: LivePlaylistGuideCell
        let strip = UIView()
        /// The bright line from now to the next title.
        let wait = CALayer()
        /// Later titles on screen or near it, by start time.
        var blocks: [TimeInterval: LiveGuideBlock] = [:]

        init(data: LiveGuideRow, mirrored: Bool) {
            id = data.id
            self.data = data
            cell = LivePlaylistGuideCell(mirrored: mirrored)
            strip.liveGuidePin()
            strip.isUserInteractionEnabled = false
            wait.backgroundColor = LiveGuideTone.white(LiveGuideTone.strong).cgColor
            wait.anchorPoint = CGPoint(x: 0, y: 0.5)
            strip.layer.addSublayer(wait)
        }

        var current: LiveProgramme? {
            data.programmes.indices.contains(currentIndex) ? data.programmes[currentIndex] : nil
        }
    }

    let content = UIView()
    private let rowsClip = UIView()
    let stripContainer = UIView()
    private let pinnedBackground = UIView()
    let pinnedContainer = UIView()
    private let spine = CALayer()
    private let waitingSpine = CAGradientLayer()
    private let rowsFade = CAGradientLayer()
    private let header = UIView()
    let marksContainer = UIView()
    private let cornerBackground = UIView()
    private let cornerFade = CAGradientLayer()
    private let clockLabel: LiveGuideLabel
    private let bottomFade = CAGradientLayer()
    private(set) var addCell: LiveGuideAddCell?
    private var marks: [TimeInterval: LiveGuideLabel] = [:]

    private(set) var rowViews: [Row] = []
    private var rowsByID: [String: Row] = [:]
    private var blockPool: [LiveGuideBlock] = []
    private var fonts: LiveGuideFonts
    /// Drawn right to left: the whole guide is flipped, and each label
    /// flipped back.
    let isMirrored: Bool
    /// The moment the evening is measured from. Fixed, so a title's place
    /// along its line never has to be worked out twice.
    private var origin: Date?
    private var isScrolled = false
    private var shownMinute = -1
    private var firstMark: TimeInterval = 0
    private var placedDrift: CGFloat = -1
    private var laidOutSize: CGSize = .zero

    private var boxes: [LiveGuideFocusBox] = []
    private var boxIndex = 0
    private var boxFocus: Focus?
    private(set) var ringColour = UIColor.white

    var waitingArrival: Arrival?
    /// A glide drew only what it showed, so the titles beyond are still to
    /// be drawn once it ends.
    var fillAtRest = false

    // Glides, in LiveGuideCanvas+Motion.
    var glideEnd: CFTimeInterval = 0
    var glideDrift: CGFloat = 0
    var glidingBlocks: [LiveGuideBlock] = []

    /// `mirrored` is the app's own direction unless a caller knows better,
    /// and a test can bring its own tiles.
    init(metrics: LiveGuideMetrics, mirrored: Bool? = nil, tiles: LiveGuideTiles? = nil) {
        self.metrics = metrics
        rowMetrics = metrics.rows
        self.tiles = tiles ?? LiveGuideTiles()
        fonts = LiveGuideFonts(metrics)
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
            fade.zPosition = 5
        }
        pinnedContainer.layer.addSublayer(rowsFade)
        header.layer.addSublayer(cornerFade)
        spine.backgroundColor = LiveGuideTone.white(LiveGuideTone.spine).cgColor
        spine.zPosition = 6
        pinnedContainer.layer.addSublayer(spine)
        waitingSpine.colors = [LiveGuideTone.white(LiveGuideTone.spine).cgColor, UIColor.white.withAlphaComponent(0).cgColor]
        waitingSpine.isHidden = true
        rowsClip.layer.addSublayer(waitingSpine)
        bottomFade.colors = [clear, black]
        content.layer.addSublayer(bottomFade)

        boxes = (0..<3).map { _ in LiveGuideFocusBox() }
        applyBoxStyle()
        self.tiles.onArrival = { [weak self] in self?.tilesArrived() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Sizes

    /// The whole guide, for a scroll view's content size.
    var contentSize: CGSize {
        metrics.contentSize(rows: rowViews.count + (showsAdd ? 1 : 0))
    }

    /// The furthest the guide scrolls.
    var maximumOffset: CGPoint {
        let size = contentSize
        return CGPoint(x: max(0, size.width - bounds.width), y: max(0, size.height - bounds.height))
    }

    /// The part of the screen right of the now line.
    private var eveningWidth: CGFloat { max(0, bounds.width - metrics.pinnedWidth) }

    private var scale: CGFloat { max(1, traitCollection.displayScale) }

    private func snapped(_ value: CGFloat) -> CGFloat {
        (value * scale).rounded() / scale
    }

    /// How far along the evening `date` is, from the fixed origin.
    func place(of date: Date) -> CGFloat {
        guard let origin else { return 0 }
        return snapped(metrics.distance(from: origin, to: date))
    }

    /// How far now has moved along the evening since the origin.
    var drift: CGFloat { place(of: now) }

    // MARK: Rows

    /// Shows these channels. A row whose timetable is the one it had, moved
    /// on by the clock, keeps everything it has drawn and only gains the
    /// titles that are new at the far end, so asking again every minute
    /// costs next to nothing. With `animated`, rows that changed place glide
    /// there.
    func apply(rows newRows: [LiveGuideRow], showsAdd: Bool, now: Date, animated: Bool = false) {
        if origin == nil { origin = now }
        let gap = abs(now.timeIntervalSince(self.now))
        self.now = now
        var oldTops: [String: CGFloat] = [:]
        if animated {
            for row in rowViews { oldTops[row.id] = CGFloat(row.index) * metrics.rowHeight }
        }
        var next: [Row] = []
        var nextByID: [String: Row] = [:]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, data) in newRows.enumerated() {
            let row: Row
            if let known = rowsByID[data.id] {
                row = known
                let redraw = known.data.name != data.name || known.data.status != data.status
                    || known.data.revision != data.revision
                    || !Self.keepsEvening(of: known.data.programmes, in: data.programmes, at: now)
                known.data = data
                if redraw {
                    release(blocksOf: known, keepingFocused: false)
                    configure(known)
                }
            } else {
                row = Row(data: data, mirrored: isMirrored)
                pinnedContainer.addSubview(row.cell)
                stripContainer.addSubview(row.strip)
                configure(row)
            }
            row.index = index
            next.append(row)
            nextByID[data.id] = row
        }
        for row in rowViews where nextByID[row.id] == nil {
            release(blocksOf: row, keepingFocused: false)
            row.cell.removeFromSuperview()
            row.strip.removeFromSuperview()
        }
        rowViews = next
        rowsByID = nextByID
        rows = newRows
        self.showsAdd = showsAdd
        layoutRows()
        updateMarks()
        updateClock()
        updateRowsInTime(crossing: gap < Self.longGap)
        layoutScroll()
        CATransaction.commit()
        applyTuned(animated: false)
        refreshFocus()
        // A title can gain its logo with nothing else about its row changing,
        // and a logo that's ready already brings no arrival to draw it.
        for row in rowViews { applyTile(row, animated: window != nil) }
        wantTiles()
        if animated { glideRows(from: oldTops) }
    }

    /// Time has moved on. Call about once a second while the guide shows.
    /// Most calls only compare a few numbers: the words change once a
    /// minute, the now line's place every few seconds, and a row is touched
    /// when its title ends.
    func tick(_ now: Date) {
        let gap = abs(now.timeIntervalSince(self.now))
        self.now = now
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateMarks()
        updateClock()
        let moved = updateRowsInTime(crossing: gap < Self.longGap)
        if moved || drift != placedDrift || (fillAtRest && CACurrentMediaTime() >= glideEnd) { layoutScroll() }
        CATransaction.commit()
    }

    /// Longer than this between two looks at the clock (the app was away)
    /// and rows change to what's on without the hand-over animation.
    private static let longGap: TimeInterval = 5

    /// Whether what `old` has drawn right of the line stands in `new`. A
    /// title that's playing at times of its own can change without moving
    /// anything there.
    static func keepsEvening(of old: [LiveProgramme], in new: [LiveProgramme], at now: Date) -> Bool {
        guard old.first?.listedStart != nil || new.first?.listedStart != nil else { return isSameTimetable(old, new) }
        let current = new.first { $0.end > now }?.id
        let before = old.drop { $0.end <= now }.dropFirst().filter { $0.id != current }
        let after = new.drop { $0.end <= now }.dropFirst()
        return zip(before, after).allSatisfy { $0.id == $1.id && $0.start == $1.start && $0.end == $1.end }
    }

    /// Whether `new` is `old` moved on by the clock: wherever the two
    /// overlap they hold the same titles at the same times.
    static func isSameTimetable(_ old: [LiveProgramme], _ new: [LiveProgramme]) -> Bool {
        var a = 0
        var b = 0
        while a < old.count, b < new.count {
            let first = old[a]
            let second = new[b]
            if first.start < second.start {
                a += 1
            } else if second.start < first.start {
                b += 1
            } else {
                guard first.end == second.end, first.contentID == second.contentID,
                      first.isTonightsFilm == second.isTonightsFilm else { return false }
                a += 1
                b += 1
            }
        }
        return true
    }

    private func configure(_ row: Row) {
        row.currentIndex = row.data.programmes.firstIndex { $0.end > now } ?? row.data.programmes.count
        row.cell.bounds = CGRect(x: 0, y: 0, width: metrics.pinnedWidth, height: metrics.rowHeight)
        row.cell.configure(LivePlaylistGuideItem(id: row.id, name: row.data.name, kind: .own), metrics: rowMetrics, fonts: fonts)
        showCurrent(row, animated: false)
        row.strip.bounds = CGRect(x: 0, y: 0, width: 1, height: metrics.rowHeight)
        row.wait.cornerRadius = metrics.waitThickness / 2
    }

    /// What's on, in words and on the tile.
    private func showCurrent(_ row: Row, animated: Bool) {
        let current = row.current
        row.currentID = current?.id
        row.cell.show(title: current.map(titleFor),
                      words: current == nil ? LiveGuideText.message(for: row.data.status) ?? "" : "", metrics: rowMetrics)
        applyTile(row, animated: animated)
    }

    // MARK: Tiles

    /// The logo of what's on, its backdrop when it has no logo, or Live's
    /// symbol when it has neither. Nothing is read here.
    private func applyTile(_ row: Row, animated: Bool) {
        let cell = row.cell
        switch tiles.look(row.current?.title, metrics: rowMetrics, scale: scale) {
        case .symbol:
            cell.showArtwork(nil, metrics: rowMetrics, animated: false)
            cell.showLogo(nil, isMissing: true, metrics: rowMetrics, animated: animated)
        case .waiting:
            cell.showArtwork(nil, metrics: rowMetrics, animated: false)
            cell.showLogo(nil, isMissing: false, metrics: rowMetrics, animated: false)
        case .logo(let image):
            cell.showArtwork(nil, metrics: rowMetrics, animated: false)
            cell.showLogo(image, isMissing: false, metrics: rowMetrics, animated: animated)
        case .backdrop(let image):
            cell.showLogo(nil, isMissing: false, metrics: rowMetrics, animated: false)
            cell.showArtwork(image, metrics: rowMetrics, animated: animated)
        }
    }

    /// Asks for the tiles of what's on, then of what follows on each
    /// channel, so a tile is there when its title starts.
    private func wantTiles() {
        // Nothing is read for a guide that's off the screen.
        guard !isDetached else { return }
        var titles: [LiveTitle] = []
        var following: [LiveTitle] = []
        for row in rowViews {
            if let current = row.current { titles.append(current.title) }
            let next = row.currentIndex + 1
            if row.data.programmes.indices.contains(next) { following.append(row.data.programmes[next].title) }
        }
        tiles.want(titles + following, metrics: rowMetrics, scale: scale)
    }

    private func tilesArrived() {
        for row in rowViews { applyTile(row, animated: window != nil) }
        // A title whose logo couldn't be read has its backdrop read instead.
        wantTiles()
    }

    private func layoutRows() {
        let height = metrics.rowHeight
        for row in rowViews {
            let top = CGFloat(row.index) * height
            row.cell.layer.position = CGPoint(x: 0, y: top)
            row.strip.layer.position = CGPoint(x: 0, y: top)
        }
        let channels = CGFloat(rowViews.count) * height
        spine.frame = CGRect(x: metrics.pinnedWidth - metrics.spineWidth, y: 0, width: metrics.spineWidth, height: channels)
        spine.isHidden = rowViews.isEmpty
        rowsFade.frame = CGRect(x: metrics.pinnedWidth, y: 0, width: metrics.fadeWidth, height: channels)
        waitingSpine.isHidden = !rowViews.isEmpty
        waitingSpine.frame = CGRect(x: metrics.pinnedWidth - metrics.spineWidth, y: 0,
                                    width: metrics.spineWidth, height: metrics.waitHeight)
        if showsAdd {
            let cell: LiveGuideAddCell
            if let addCell {
                cell = addCell
            } else {
                cell = LiveGuideAddCell(mirrored: isMirrored)
                cell.liveGuidePin()
                pinnedContainer.addSubview(cell)
                addCell = cell
            }
            cell.bounds = CGRect(x: 0, y: 0, width: metrics.pinnedWidth, height: height)
            // How many there are of the most allowed, once there are any.
            let counted = rowViews.isEmpty ? nil : String(localized: "\(rowViews.count) of \(LiveStore.maxChannels)")
            cell.configure(metrics: rowMetrics, fonts: fonts, counted: counted)
            cell.layer.position = CGPoint(x: 0, y: channels)
        } else if let addCell {
            if boxFocus == .add { hideBox(animated: false) }
            addCell.removeFromSuperview()
            self.addCell = nil
        }
    }

    /// What's on and the bright line, for now. True when a row moved on to
    /// its next title.
    @discardableResult
    private func updateRowsInTime(crossing: Bool) -> Bool {
        let nowPlace = drift
        var handed: [Row] = []
        for row in rowViews {
            let programmes = row.data.programmes
            row.currentIndex = programmes.firstIndex { $0.end > now } ?? programmes.count
            let current = row.current
            if current?.id != row.currentID {
                // Its title ended. The next one leaves the evening for the
                // left of the line.
                if let current, let (key, block) = row.blocks.first(where: { $0.value.programmeID == current.id }) {
                    if case .programme(let id)? = boxFocus, id == block.programmeID { hideBox(animated: false) }
                    row.blocks[key] = nil
                    recycle(block)
                }
                // Its tile changes with it.
                showCurrent(row, animated: crossing)
                handed.append(row)
            }
            if let current {
                // Starts just under the names, so it always meets the line.
                let from = nowPlace - 2
                let width = place(of: current.end) - metrics.gap - from
                row.wait.isHidden = width <= 2
                row.wait.bounds = CGRect(x: 0, y: 0, width: max(0, width), height: metrics.waitThickness)
                row.wait.position = CGPoint(x: from, y: metrics.lineY)
            } else {
                row.wait.isHidden = true
            }
        }
        for row in handed {
            if crossing { cross(row) }
            onHandover?(row.id)
        }
        if !handed.isEmpty { wantTiles() }
        return !handed.isEmpty
    }

    // MARK: Header

    private func updateClock() {
        let minute = Int((now.timeIntervalSinceReferenceDate / 60).rounded(.down))
        guard minute != shownMinute else { return }
        shownMinute = minute
        clockLabel.font = fonts.clock
        clockLabel.text = LiveGuideText.time(now)
        clockLabel.alpha = LiveGuideTone.primary
        clockLabel.place(x: metrics.inset + metrics.nameWidth, y: 0, width: clockLabel.naturalWidth, height: metrics.headerHeight)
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
                let date = Date(timeIntervalSinceReferenceDate: time)
                let label = LiveGuideLabel(mirrored: isMirrored)
                let base: [NSAttributedString.Key: Any] = [.font: fonts.mark, .foregroundColor: LiveGuideTone.white(LiveGuideTone.tertiary)]
                let text = NSMutableAttributedString()
                if !Calendar.current.isDate(date, inSameDayAs: date.addingTimeInterval(-hour)) {
                    text.append(NSAttributedString(string: LiveGuideText.day(date), attributes: [
                        .font: fonts.markStrong, .foregroundColor: LiveGuideTone.white(LiveGuideTone.strong)
                    ]))
                    text.append(NSAttributedString(string: "\u{2002}", attributes: base))
                }
                text.append(NSAttributedString(string: LiveGuideText.time(date), attributes: base))
                label.attributedText = text
                label.place(x: place(of: date), y: 0, width: label.naturalWidth, height: metrics.headerHeight)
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
        guard window != nil else {
            // Left the screen: what its tiles were still reading is dropped,
            // and nothing more is asked for until it's back.
            isDetached = true
            tiles.stop()
            return
        }
        isDetached = false
        setNeedsLayout()
        // The screen's own scale is known now, which is what tiles are made at.
        tilesArrived()
    }

    /// An arrival asked for before the guide was on screen plays once it
    /// is, when there are titles drawn to animate.
    private func playWaitingArrival() {
        guard let arrival = waitingArrival, window != nil, !bounds.isEmpty else { return }
        waitingArrival = nil
        play(arrival)
    }

    private func layoutFrame() {
        let size = bounds.size
        content.bounds = CGRect(origin: .zero, size: size)
        content.center = CGPoint(x: size.width / 2, y: size.height / 2)
        let top = metrics.headerHeight
        header.frame = CGRect(x: 0, y: 0, width: size.width, height: top)
        rowsClip.frame = CGRect(x: 0, y: top, width: size.width, height: max(0, size.height - top))
        pinnedBackground.frame = CGRect(x: 0, y: 0, width: metrics.pinnedWidth, height: rowsClip.bounds.height)
        cornerBackground.frame = CGRect(x: 0, y: 0, width: metrics.pinnedWidth, height: top)
        cornerFade.frame = CGRect(x: metrics.pinnedWidth, y: 0, width: metrics.fadeWidth, height: top)
        bottomFade.isHidden = metrics.bottomFade <= 0
        bottomFade.frame = CGRect(x: 0, y: size.height - metrics.bottomFade, width: size.width, height: metrics.bottomFade)
    }

    /// Everything that follows the offset and the time: where the three
    /// moving parts sit, which titles are drawn and where their words are.
    /// A glide passes `reachingFrom`, so what it crosses on the way is
    /// drawn too; what lies beyond it waits until the guide is at rest.
    func layoutScroll(reachingFrom start: CGPoint? = nil) {
        placeContainers(at: offset)
        if let start {
            reconcile(from: start, to: offset, atRest: false)
            fillAtRest = true
        } else {
            reconcile(from: offset, to: offset, atRest: true)
            fillAtRest = false
        }
        let edge = stickyEdge(at: offset.x)
        for row in rowViews {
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
    }

    func stripPosition(at offset: CGPoint, drift: CGFloat) -> CGPoint {
        CGPoint(x: snapped(metrics.pinnedWidth - offset.x) - drift, y: snapped(metrics.rowsTopInset - offset.y))
    }

    private func placeContainers(at offset: CGPoint) {
        placedDrift = drift
        let strip = stripPosition(at: offset, drift: placedDrift)
        stripContainer.layer.position = strip
        pinnedContainer.layer.position = CGPoint(x: 0, y: strip.y)
        marksContainer.layer.position = CGPoint(x: strip.x, y: 0)
    }

    /// Where along the evening words are held beside the now line.
    func stickyEdge(at offsetX: CGFloat) -> CGFloat {
        offsetX + drift + metrics.inset
    }

    // MARK: Titles on and near the screen

    /// Draws the later titles within reach of the screen anywhere between
    /// two offsets. At rest that reach is a whole screen either side, and
    /// the labels of titles beyond it are given back, so most single steps
    /// find their titles already drawn. On the way somewhere only what the
    /// glide shows is added and nothing is given back: the rest is caught
    /// up on once the guide is still.
    func reconcile(from: CGPoint, to: CGPoint, atRest: Bool) {
        guard bounds.width > 0, origin != nil else { return }
        let reach = atRest ? eveningWidth : 0
        let nowPlace = drift
        let low = min(from.x, to.x) + nowPlace - reach
        let high = max(from.x, to.x) + nowPlace + eveningWidth + reach
        let rowHeight = metrics.rowHeight
        let view = max(0, bounds.height - metrics.headerHeight)
        let top = min(from.y, to.y) - metrics.rowsTopInset - rowHeight
        let bottom = max(from.y, to.y) - metrics.rowsTopInset + view + rowHeight
        let focusedStart = focusedProgrammeStart()
        for row in rowViews {
            let rowTop = CGFloat(row.index) * rowHeight
            guard rowTop + rowHeight > top, rowTop < bottom else {
                if atRest, !row.blocks.isEmpty { release(blocksOf: row, keepingFocused: true) }
                continue
            }
            let programmes = row.data.programmes
            var wanted: Set<TimeInterval> = []
            var index = firstLater(in: row, endingAfter: low)
            while index < programmes.count {
                let programme = programmes[index]
                let start = place(of: programme.start)
                if start >= high { break }
                let key = programme.start.timeIntervalSinceReferenceDate
                wanted.insert(key)
                if row.blocks[key] == nil {
                    row.blocks[key] = makeBlock(programme, start: start, in: row)
                }
                index += 1
            }
            guard atRest else { continue }
            for (key, block) in row.blocks where !wanted.contains(key) {
                if row.id == focusedStart?.channel, key == focusedStart?.start { continue }
                row.blocks[key] = nil
                recycle(block)
            }
        }
    }

    /// The first title after what's on that ends past `place`, by halving.
    private func firstLater(in row: Row, endingAfter low: CGFloat) -> Int {
        let programmes = row.data.programmes
        var lower = min(row.currentIndex + 1, programmes.count)
        var upper = programmes.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if place(of: programmes[middle].end) > low { upper = middle } else { lower = middle + 1 }
        }
        return lower
    }

    private func makeBlock(_ programme: LiveProgramme, start: CGFloat, in row: Row) -> LiveGuideBlock {
        let block = blockPool.popLast() ?? LiveGuideBlock(mirrored: isMirrored)
        let length = max(0, place(of: programme.end) - start - metrics.gap)
        block.configure(programme, title: titleFor(programme), start: start, length: length, metrics: metrics, fonts: fonts)
        row.strip.addSubview(block)
        return block
    }

    private func recycle(_ block: LiveGuideBlock) {
        block.removeFromSuperview()
        blockPool.append(block)
    }

    private func release(blocksOf row: Row, keepingFocused: Bool) {
        let focused = keepingFocused ? focusedProgrammeStart() : nil
        for (key, block) in row.blocks {
            if let focused, focused.channel == row.id, focused.start == key { continue }
            row.blocks[key] = nil
            recycle(block)
        }
    }

    // MARK: Finding things

    /// A later title's row and place in it, from its ID.
    func locate(_ programmeID: String) -> (row: Row, index: Int)? {
        guard let at = programmeID.lastIndex(of: "@"),
              let seconds = Int(programmeID[programmeID.index(after: at)...]),
              let row = rowsByID[String(programmeID[..<at])] else { return nil }
        let programmes = row.data.programmes
        var index = row.currentIndex + 1
        while index < programmes.count {
            let listed = programmes[index].listedStart ?? programmes[index].start
            let start = Int(listed.timeIntervalSince1970)
            if start == seconds { return (row, index) }
            if start > seconds { return nil }
            index += 1
        }
        return nil
    }

    private func focusedProgrammeStart() -> (channel: String, start: TimeInterval)? {
        guard case .programme(let id)? = focus, let found = locate(id) else { return nil }
        return (found.row.id, found.row.data.programmes[found.index].start.timeIntervalSinceReferenceDate)
    }

    private func block(for programmeID: String) -> (row: Row, block: LiveGuideBlock)? {
        guard let found = locate(programmeID) else { return nil }
        let programme = found.row.data.programmes[found.index]
        let key = programme.start.timeIntervalSinceReferenceDate
        if let block = found.row.blocks[key] { return (found.row, block) }
        let block = makeBlock(programme, start: place(of: programme.start), in: found.row)
        found.row.blocks[key] = block
        return (found.row, block)
    }

    func row(_ channelID: String) -> Row? { rowsByID[channelID] }

    /// What's on now on a channel, as the guide shows it.
    func currentProgramme(_ channelID: String) -> LiveProgramme? { rowsByID[channelID]?.current }

    /// What's at a point in the canvas.
    func hit(at point: CGPoint) -> Hit? {
        let spot = content.convert(point, from: self)
        if spot.y < metrics.headerHeight { return spot.x < metrics.pinnedWidth ? .clock : nil }
        let y = spot.y - metrics.headerHeight - metrics.rowsTopInset + offset.y
        guard y >= 0 else { return nil }
        let index = Int(y / metrics.rowHeight)
        if index == rowViews.count { return showsAdd && spot.x < metrics.pinnedWidth ? .add : nil }
        guard rowViews.indices.contains(index) else { return nil }
        let row = rowViews[index]
        if spot.x < metrics.pinnedWidth { return .channel(row.id) }
        let x = spot.x - metrics.pinnedWidth + offset.x + drift
        let programmes = row.data.programmes
        var later = row.currentIndex + 1
        while later < programmes.count {
            let start = place(of: programmes[later].start)
            if x < start { return nil }
            if x <= place(of: programmes[later].end) - metrics.gap { return .programme(programmes[later]) }
            later += 1
        }
        return nil
    }

    /// A channel's row in the canvas, wherever it's scrolled to.
    func rowFrame(_ channelID: String) -> CGRect? {
        guard let row = rowsByID[channelID] else { return nil }
        let frame = CGRect(x: 0, y: metrics.rowTop(row.index) - offset.y, width: bounds.width, height: metrics.rowHeight)
        return convert(frame, from: content)
    }

    /// The focus box's frame for a target, in the canvas.
    func frame(of focus: Focus) -> CGRect? {
        guard let host = boxHost(for: focus) else { return nil }
        return convert(host.frame, from: host.view)
    }

    /// Where a title's words sit, in the window's coordinates, for a card
    /// that flies to them. Nil when they're off screen.
    func titleFrame(for programmeID: String) -> CGRect? {
        guard window != nil, let at = programmeID.lastIndex(of: "@"),
              let row = rowsByID[String(programmeID[..<at])] else { return nil }
        var frame: CGRect
        if row.current?.id == programmeID {
            frame = row.cell.convert(row.cell.titleLabel.frame, to: nil)
        } else if let found = block(for: programmeID) {
            let words = found.block.words
            frame = words.convert(words.bounds, to: nil)
        } else {
            return nil
        }
        let visible = convert(bounds, to: nil)
        guard frame.minX < visible.maxX - 40, frame.maxX > visible.minX, frame.maxY > visible.minY + metrics.headerHeight,
              frame.minY < visible.maxY else { return nil }
        if isMirrored { frame = frame.standardized }
        return frame
    }

    // MARK: Focus

    /// Moves the focus box. The old one fades as the new one arrives.
    func setFocus(_ focus: Focus?, animated: Bool = true) {
        guard focus != self.focus || boxFocus != focus else { return }
        self.focus = focus
        refreshFocus(animated: animated)
    }

    /// The box's colour: white, or the focused title's own with Theme Mode
    /// Adaptive.
    func setRingColour(_ colour: UIColor, animated: Bool) {
        guard colour != ringColour else { return }
        ringColour = colour
        for box in boxes {
            let from = box.presentation()?.borderColor ?? box.borderColor
            box.borderColor = colour.cgColor
            box.removeAnimation(forKey: "ring")
            guard animated, !UIAccessibility.isReduceMotionEnabled, box.opacity > 0 else { continue }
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
            box.borderWidth = metrics.rimWidth
            box.borderColor = ringColour.cgColor
        }
    }

    private func boxHost(for focus: Focus) -> (view: UIView, frame: CGRect, block: LiveGuideBlock?)? {
        switch focus {
        case .channel(let id):
            guard let row = rowsByID[id] else { return nil }
            return (row.cell, rowMetrics.playingFrame, nil)
        case .add:
            guard let addCell else { return nil }
            return (addCell, rowMetrics.playingFrame, nil)
        case .programme(let id):
            guard let found = block(for: id) else { return nil }
            return (found.row.strip, metrics.blockFocusFrame(x: found.block.start, width: found.block.focusLength), found.block)
        }
    }

    private func refreshFocus(animated: Bool = false) {
        let host = focus.flatMap(boxHost(for:))
        // The same thing, perhaps in a new place or drawn again.
        if let focus, let host, boxFocus == focus {
            let box = boxes[boxIndex]
            if box.superlayer !== host.view.layer { attach(box, to: host.view, over: host.block != nil) }
            box.frame = host.frame
            styleFocus(focus, host.block, focused: true, animated: false)
            return
        }
        if let old = boxFocus {
            styleFocus(old, nil, focused: false, animated: animated)
            LiveGuideMotion.fade(boxes[boxIndex], to: 0, animated: animated)
        }
        boxFocus = nil
        guard let focus, let host else { return }
        boxIndex = (boxIndex + 1) % boxes.count
        let box = boxes[boxIndex]
        box.removeAllAnimations()
        box.opacity = 0
        attach(box, to: host.view, over: host.block != nil)
        box.frame = host.frame
        // Round a channel it is the shape the playing channel has.
        box.cornerRadius = host.block == nil ? rowMetrics.playingRadius : min(metrics.focusRadius, host.frame.height / 2)
        box.borderColor = ringColour.cgColor
        LiveGuideMotion.fade(box, to: 1, animated: animated)
        boxFocus = focus
        styleFocus(focus, host.block, focused: true, animated: animated)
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
        styleFocus(old, nil, focused: false, animated: animated)
        LiveGuideMotion.fade(boxes[boxIndex], to: 0, animated: animated)
        boxFocus = nil
    }

    private func styleFocus(_ focus: Focus, _ known: LiveGuideBlock?, focused: Bool, animated: Bool) {
        switch focus {
        case .channel(let id): rowsByID[id]?.cell.setFocused(focused, animated: animated)
        case .add: addCell?.setFocused(focused, animated: animated)
        case .programme(let id):
            if let known {
                known.setFocused(focused, animated: animated)
            } else if let found = locate(id) {
                let key = found.row.data.programmes[found.index].start.timeIntervalSinceReferenceDate
                found.row.blocks[key]?.setFocused(focused, animated: animated)
            }
        }
    }

    private func applyTuned(animated: Bool) {
        for row in rowViews {
            row.cell.setTuned(row.id == tunedChannelID, metrics: rowMetrics, animated: animated)
        }
    }

    // MARK: Offset

    /// Scrolls the guide. An animated move is one glide, which a later move
    /// may take over from wherever it has got to.
    func setOffset(_ target: CGPoint, animated: Bool) {
        if animated, window != nil, !UIAccessibility.isReduceMotionEnabled {
            glide(to: target)
            return
        }
        endGlide()
        offset = target
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutScroll()
        CATransaction.commit()
    }

    func commitOffset(_ target: CGPoint) { offset = target }

    // MARK: Starting again

    /// Draws every title's words again, for when what they may say has
    /// changed. Nothing moves and the box stays where it is.
    func redrawWords() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for row in rowViews {
            release(blocksOf: row, keepingFocused: false)
            showCurrent(row, animated: false)
        }
        updateRowsInTime(crossing: false)
        layoutScroll()
        CATransaction.commit()
        applyTuned(animated: false)
        refreshFocus()
    }

    /// Writes every time again, the clock and the hours above the guide
    /// included, for another time zone or a 12 or 24-hour clock. Nothing
    /// moves.
    func redrawTimes() {
        for label in marks.values { label.removeFromSuperview() }
        marks = [:]
        shownMinute = -1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateMarks()
        updateClock()
        CATransaction.commit()
        redrawWords()
    }

    /// New sizes: everything is drawn again.
    private func rebuild() {
        fonts = LiveGuideFonts(metrics)
        endGlide()
        let focus = self.focus
        hideBox(animated: false)
        for row in rowViews {
            release(blocksOf: row, keepingFocused: false)
            row.cell.removeFromSuperview()
            row.strip.removeFromSuperview()
        }
        rowViews = []
        rowsByID = [:]
        blockPool = []
        for label in marks.values { label.removeFromSuperview() }
        marks = [:]
        firstMark = 0
        shownMinute = -1
        origin = now
        applyBoxStyle()
        laidOutSize = .zero
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutFrame()
        CATransaction.commit()
        self.focus = focus
        apply(rows: rows, showsAdd: showsAdd, now: now)
        setNeedsLayout()
    }
}
