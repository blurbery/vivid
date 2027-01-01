#if os(tvOS)
import UIKit

/// Past Programmes, drawn: only the rows on screen and on the way there exist,
/// and a step moves them without laying anything else out. It takes no focus
/// and isn't there for VoiceOver, which has a list of buttons instead.
final class TVLivePastCanvas: UIView {
    typealias Row = TVLivePastList.Row

    struct Section: Equatable {
        let title: String
        let rows: Range<Int>
    }

    // The approved design's own sums, from the guide's leading edge.
    static let rowHeight: CGFloat = 72
    /// Between one day and the next.
    static let gap: CGFloat = 26
    static let topInset: CGFloat = 9
    /// The box is kept this far down at most, so the next row shows.
    static let sight: CGFloat = 500
    static let rowX: CGFloat = 320
    static let rowWidth: CGFloat = 1450
    fileprivate static let inset: CGFloat = 30
    fileprivate static let timeWidth: CGFloat = 170
    private static let headingX: CGFloat = 30
    private static let headingWidth: CGFloat = 280
    private static let radius: CGFloat = 26
    /// The box over the row that's playing, whose shape shows through.
    private static let playingBox = UIColor(red: 56 / 255, green: 56 / 255, blue: 58 / 255, alpha: 1)

    private(set) var rows: [Row] = []
    private(set) var sections: [Section] = []
    private(set) var box: Int?
    private(set) var playing: Int?
    private(set) var offset: CGFloat = 0
    /// What a row with no title is called.
    private var filler = ""
    private var tops: [CGFloat] = []

    private let mirrored: Bool
    /// The rows, and the box and the playing shape under their words.
    private let content = UIView()
    private let boxLayer = LiveGuideFocusBox()
    private let plate = CALayer()
    private let notice = LiveGuideLabel(mirrored: false)
    private var shown: [Row.ID: TVLivePastRow] = [:]
    private var idle: [TVLivePastRow] = []
    private var headings: [Int: LiveGuideLabel] = [:]
    private var idleHeadings: [LiveGuideLabel] = []
    private var laidOut = CGSize.zero

    init(mirrored: Bool) {
        self.mirrored = mirrored
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        clipsToBounds = true
        content.liveGuidePin()
        addSubview(content)
        plate.backgroundColor = LivePlaylistGuideCell.Tile.shapeTone.cgColor
        plate.zPosition = -2
        boxLayer.zPosition = -1
        boxLayer.borderColor = UIColor.white.cgColor
        boxLayer.borderWidth = 4
        for layer in [plate, boxLayer] {
            layer.cornerRadius = Self.radius
            layer.cornerCurve = .continuous
            layer.opacity = 0
            content.layer.addSublayer(layer)
        }
        notice.font = .systemFont(ofSize: 28, weight: .semibold)
        notice.alpha = LiveGuideTone.secondary
        notice.textAlignment = mirrored ? .right : .left
        addSubview(notice)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows the list with the box on a row, and that row in view.
    func show(_ rows: [Row], sections: [Section], filler: String, notice: String?, box: Int?, playing: Int?, animated: Bool) {
        if rows != self.rows || sections.map(\.rows) != self.sections.map(\.rows) {
            var top: CGFloat = 0
            tops = []
            tops.reserveCapacity(rows.count)
            for (place, section) in sections.enumerated() {
                if place > 0 { top += Self.gap }
                for _ in section.rows {
                    tops.append(top)
                    top += Self.rowHeight
                }
            }
        }
        self.rows = rows
        self.sections = sections
        self.filler = filler
        self.box = box
        self.playing = playing
        if self.notice.text != notice { self.notice.text = notice }
        guard bounds.height > 0 else { return }
        draw(animated: animated && window != nil && !LiveGuideMotion.isReduced)
    }

    /// Every word is written again, as when the clock changes style.
    func forget() {
        for view in shown.values { view.forget() }
        for view in idle { view.forget() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOut, bounds.height > 0 else { return }
        laidOut = bounds.size
        content.bounds.size = CGSize(width: bounds.width, height: 1)
        content.layer.position.x = 0
        draw(animated: false)
    }

    /// The rows drawn now, for tests.
    var drawn: Set<Row.ID> { Set(shown.keys) }

    /// Where a row is in the list, whether or not it's drawn.
    func frame(ofRow row: Int) -> CGRect { across(CGRect(x: Self.rowX, y: tops[row], width: Self.rowWidth, height: Self.rowHeight)) }

    /// Laid out from the leading side.
    private func across(_ frame: CGRect) -> CGRect {
        mirrored ? CGRect(x: bounds.width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height) : frame
    }

    /// The list goes as far as it has to, a whole row at a time.
    private var target: CGFloat {
        guard let last = tops.last else { return 0 }
        func bringing(_ row: CGFloat) -> CGFloat {
            let least = row + Self.rowHeight - Self.sight
            return least <= 0 ? 0 : tops[firstRow { tops[$0] >= least } ?? tops.count - 1]
        }
        let end = bringing(last)
        guard let box else { return min(offset, end) }
        let top = tops[box]
        if top < offset { return top }
        if top + Self.rowHeight > offset + Self.sight { return bringing(top) }
        return min(offset, end)
    }

    private func draw(animated: Bool) {
        let to = target
        // From where the list is on screen, part-way through a glide or not.
        let from = animated ? TVLiveSidebarEditCanvas.near(to, from: Self.topInset - (content.layer.presentation()?.position.y ?? Self.topInset - offset), height: bounds.height) : to
        offset = to
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drawRows(from: min(from, to) - Self.topInset, to: max(from, to) + bounds.height - Self.topInset, animated: animated)
        drawHeadings(from: from, to: to, animated: animated)
        place(plate, on: playing, isShown: playing != nil, animated: false)
        boxLayer.backgroundColor = (box != nil && box == playing ? Self.playingBox : LiveGuideTone.box).cgColor
        place(boxLayer, on: box, isShown: box != nil, animated: animated)
        notice.place(x: across(CGRect(x: Self.rowX + Self.inset, y: 0, width: Self.rowWidth - Self.inset * 2, height: 0)).minX, y: Self.topInset,
                     width: Self.rowWidth - Self.inset * 2, height: Self.rowHeight)
        content.layer.position = CGPoint(x: 0, y: Self.topInset - to)
        content.layer.removeAnimation(forKey: "arrival.position.y")
        // One glide from wherever the list is on screen, handed over whole.
        if animated, abs(from - to) > 0.5 { glide(content.layer, from: Self.topInset - from, to: Self.topInset - to) }
        CATransaction.commit()
    }

    private func glide(_ layer: CALayer, from: CGFloat, to: CGFloat) {
        LiveGuideMotion.run(layer, "position.y", values: [from, to], duration: LiveGuideMotion.glide)
    }

    private func place(_ layer: CALayer, on row: Int?, isShown: Bool, animated: Bool) {
        let was = layer.opacity > 0 ? layer.presentation()?.position.y ?? layer.position.y : nil
        layer.opacity = isShown ? 1 : 0
        layer.removeAnimation(forKey: "arrival.position.y")
        guard isShown, let row else { return }
        layer.frame = frame(ofRow: row)
        guard animated, let was, abs(was - layer.position.y) > 0.5 else { return }
        glide(layer, from: TVLiveSidebarEditCanvas.near(layer.position.y, from: was, height: bounds.height), to: layer.position.y)
    }

    private func drawRows(from first: CGFloat, to last: CGFloat, animated: Bool) {
        var needed: [Row.ID: Int] = [:]
        var place = firstRow { tops[$0] + Self.rowHeight > first } ?? rows.count
        while place < rows.count, tops[place] < last {
            needed[rows[place].id] = place
            place += 1
        }
        for (id, view) in shown where needed[id] == nil {
            view.isHidden = true
            shown[id] = nil
            idle.append(view)
        }
        for (id, place) in needed {
            let isNew = shown[id] == nil
            let view = shown[id] ?? idle.popLast() ?? TVLivePastRow(mirrored: mirrored)
            if isNew {
                if view.superview == nil { content.addSubview(view) }
                view.isHidden = false
                shown[id] = view
            }
            view.frame = frame(ofRow: place)
            view.show(rows[place], filler: filler, isFocused: place == box, isPlaying: place == playing, animated: animated && !isNew)
        }
    }

    /// A day's heading goes with its first row, stays at the top while the day
    /// fills the list, and leaves with its last.
    static func headingTop(first: CGFloat, last: CGFloat, offset: CGFloat) -> CGFloat { max(first - offset, min(0, last - offset)) }

    private func drawHeadings(from: CGFloat, to: CGFloat, animated: Bool) {
        var needed: [Int: (from: CGFloat, to: CGFloat)] = [:]
        for (place, section) in sections.enumerated() where !section.rows.isEmpty {
            let first = tops[section.rows.lowerBound], last = tops[section.rows.upperBound - 1]
            let start = Self.headingTop(first: first, last: last, offset: from), end = Self.headingTop(first: first, last: last, offset: to)
            guard max(start, end) > -Self.rowHeight, min(start, end) < bounds.height else { continue }
            needed[place] = (start, end)
        }
        for (place, label) in headings where needed[place] == nil {
            label.isHidden = true
            headings[place] = nil
            idleHeadings.append(label)
        }
        for (place, tops) in needed {
            let isNew = headings[place] == nil
            let label = headings[place] ?? idleHeadings.popLast() ?? heading()
            headings[place] = label
            label.isHidden = false
            if label.text != sections[place].title { label.text = sections[place].title }
            let x = across(CGRect(x: Self.headingX, y: 0, width: Self.headingWidth, height: 0)).minX
            label.place(x: x, y: tops.to + Self.topInset, width: Self.headingWidth, height: Self.rowHeight)
            let isCurrent = box.map { sections[place].rows.contains($0) } ?? false
            LiveGuideMotion.fade(label.layer, to: isCurrent ? LiveGuideTone.strong : LiveGuideTone.tertiary, animated: animated && !isNew)
            label.layer.removeAnimation(forKey: "arrival.position.y")
            if animated, abs(tops.from - tops.to) > 0.5 {
                glide(label.layer, from: label.layer.position.y + tops.from - tops.to, to: label.layer.position.y)
            }
        }
    }

    private func heading() -> LiveGuideLabel {
        let label = LiveGuideLabel(mirrored: false)
        label.font = .systemFont(ofSize: 23, weight: .semibold)
        label.textAlignment = mirrored ? .right : .left
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        addSubview(label)
        return label
    }

    /// The first row something is true of, where it's true of every one after
    /// it as well, without going through those before.
    private func firstRow(where isFound: (Int) -> Bool) -> Int? {
        var low = 0, high = tops.count
        while low < high {
            let middle = (low + high) / 2
            if isFound(middle) { high = middle } else { low = middle + 1 }
        }
        return low < tops.count ? low : nil
    }
}

/// One of its rows: when it was on, its title and how long it ran.
private final class TVLivePastRow: UIView {
    private let mirrored: Bool
    private let time = LiveGuideLabel(mirrored: false)
    private let title = LiveGuideLabel(mirrored: false)
    private let length = LiveGuideLabel(mirrored: false)
    private let bars = UIImageView(image: LivePlaylistGuideCell.Tile.bars)
    private var row: TVLivePastList.Row?
    private var filler = ""
    private var isPlaying = false

    private static let barsSize = CGSize(width: 17, height: 14)
    private static let barsGap: CGFloat = 14
    /// A title its service says it hasn't kept.
    private static let gone: CGFloat = 0.34

    init(mirrored: Bool) {
        self.mirrored = mirrored
        super.init(frame: .zero)
        let small = UIFont.monospacedDigitSystemFont(ofSize: 23, weight: .medium)
        time.font = small
        length.font = small
        title.font = .systemFont(ofSize: 28, weight: .semibold)
        for label in [time, title] { label.textAlignment = mirrored ? .right : .left }
        length.textAlignment = mirrored ? .left : .right
        for view in [time, title, length, bars] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func forget() { row = nil }

    func show(_ row: TVLivePastList.Row, filler: String, isFocused: Bool, isPlaying: Bool, animated: Bool) {
        if row != self.row || filler != self.filler || isPlaying != self.isPlaying {
            self.row = row
            self.filler = filler
            self.isPlaying = isPlaying
            fill(row)
        }
        let isKept = row.programme?.isKept ?? true
        let name = isFocused ? isKept ? LiveGuideTone.focused : LiveGuideTone.secondary : !isKept ? Self.gone : isPlaying ? LiveGuideTone.primary : LiveGuideTone.body
        let quiet = isFocused ? LiveGuideTone.body : isKept ? LiveGuideTone.tertiary : Self.gone
        LiveGuideMotion.fade(title.layer, to: name, animated: animated)
        for label in [time, length] { LiveGuideMotion.fade(label.layer, to: quiet, animated: animated) }
    }

    private func fill(_ row: TVLivePastList.Row) {
        let programme = row.programme
        time.text = programme.map { LiveGuideText.time($0.start) }
        title.text = programme.map { $0.title ?? TVLivePastText.unknown } ?? row.words
        length.text = programme.map { $0.isKept ? LiveGuideText.length(seconds: $0.end.timeIntervalSince($0.start)) : TVLivePastText.notKept }
        bars.isHidden = !isPlaying
        let inset = TVLivePastCanvas.inset, height = TVLivePastCanvas.rowHeight, end = TVLivePastCanvas.rowWidth - inset
        place(time, inset, TVLivePastCanvas.timeWidth - 10, height)
        let lengthWidth = length.naturalWidth
        place(length, end - lengthWidth, lengthWidth, height)
        let start = inset + TVLivePastCanvas.timeWidth, mark = isPlaying ? Self.barsGap + Self.barsSize.width : 0
        let width = min(title.naturalWidth, end - lengthWidth - 30 - start - mark)
        place(title, start, width, height)
        place(bars, start + width + Self.barsGap, Self.barsSize.width, Self.barsSize.height)
    }

    /// Laid out from the leading side, on the middle of the row.
    private func place(_ view: UIView, _ x: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        view.frame = CGRect(x: mirrored ? TVLivePastCanvas.rowWidth - x - width : x, y: (TVLivePastCanvas.rowHeight - height) / 2, width: width, height: height)
    }
}
#endif
