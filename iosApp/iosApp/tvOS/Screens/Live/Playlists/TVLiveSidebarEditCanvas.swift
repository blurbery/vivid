#if os(tvOS)
import UIKit

/// Edit Sidebar's list, drawn: only the rows on screen and on the way there
/// exist, and a step moves them without laying anything else out. It takes no
/// focus and isn't there for VoiceOver, which has a list of buttons instead.
final class TVLiveSidebarEditCanvas: UIView {
    typealias Row = TVLiveSidebarEditing.Row

    static let rowHeight: CGFloat = 68
    static let noteHeight: CGFloat = 28
    static let gap: CGFloat = 16
    /// Each side of a row, which a picked-up one grows into.
    static let inset: CGFloat = 12
    /// Room for the last row to clear the fade.
    private static let bottomRoom: CGFloat = 30
    /// The list scrolls once the box is this close to either end.
    private static let sight: CGFloat = 90
    /// How much a picked-up row grows.
    private static let lift: CGFloat = 1.035
    private static let glide: CFTimeInterval = 0.3
    private static let ease = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.2, 1)

    private(set) var rows: [Row] = []
    private var tops: [CGFloat] = []
    private(set) var box: Int?
    private(set) var lifted: Int?
    private(set) var offset: CGFloat = 0
    /// Whether the list is away from its top.
    var onScrolled: (Bool) -> Void = { _ in }

    private let mirrored: Bool
    private let content = UIView()
    private var shown: [Row.ID: TVLiveSidebarEditRow] = [:]
    private var idle: [TVLiveSidebarEditRow] = []
    private var laidOut = CGSize.zero
    private var isCentring = false

    init(mirrored: Bool) {
        self.mirrored = mirrored
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        clipsToBounds = true
        // From its top, so its place is where the list has scrolled to.
        content.layer.anchorPoint = CGPoint(x: 0.5, y: 0)
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows the list with the box on a row, and that row in view. `centred`
    /// brings it to the middle, as the list opens.
    func show(_ rows: [Row], box: Int?, lifted: Int?, animated: Bool, centred: Bool = false) {
        if rows != self.rows {
            self.rows = rows
            var top: CGFloat = 0
            tops = rows.map { row in
                if row.hasGapAbove { top += Self.gap }
                defer { top += Self.height(of: row) }
                return top
            }
        }
        self.box = box
        self.lifted = lifted
        isCentring = isCentring || centred
        guard bounds.height > 0 else { return }
        draw(animated: animated && window != nil && !UIAccessibility.isReduceMotionEnabled)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOut, bounds.height > 0 else { return }
        laidOut = bounds.size
        content.bounds.size = CGSize(width: bounds.width, height: 1)
        draw(animated: false)
    }

    /// Where a row is in the list, whether or not it's drawn.
    func frame(ofRow row: Int) -> CGRect {
        CGRect(x: Self.inset, y: tops[row], width: bounds.width - Self.inset * 2, height: Self.height(of: rows[row]))
    }

    /// The rows drawn now, for tests.
    var drawn: Set<Row.ID> { Set(shown.keys) }

    private static func height(of row: Row) -> CGFloat { row.isNote ? noteHeight : rowHeight }

    private var target: CGFloat {
        let contentHeight = rows.isEmpty ? 0 : tops[rows.count - 1] + Self.height(of: rows[rows.count - 1]) + Self.bottomRoom
        let end = max(0, contentHeight - bounds.height)
        guard let box else { return min(offset, end) }
        let row = frame(ofRow: box)
        if isCentring { return min(max(0, row.midY - bounds.height / 2), end) }
        let least = max(0, min(end, row.maxY + Self.sight - bounds.height)), most = max(0, row.minY - Self.sight)
        return min(max(offset, least), max(least, most), end)
    }

    private func draw(animated: Bool) {
        let to = target
        isCentring = false
        // From where the list is on screen, part-way through a glide or not.
        let from = animated ? Self.near(to, from: -(content.layer.presentation()?.position.y ?? -offset), height: bounds.height) : to
        offset = to
        onScrolled(to > 2)

        let first = min(from, to), last = max(from, to) + bounds.height
        var needed: [Row.ID: Int] = [:]
        var place = firstRow(below: first)
        while place < rows.count, tops[place] < last {
            needed[rows[place].id] = place
            place += 1
        }
        // One that's carried is always there, whatever the list is doing.
        if let lifted { needed[rows[lifted].id] = lifted }
        for (id, view) in shown where needed[id] == nil {
            view.isHidden = true
            view.layer.removeAllAnimations()
            shown[id] = nil
            idle.append(view)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (id, place) in needed {
            let frame = frame(ofRow: place), isLifted = place == lifted
            let isNew = shown[id] == nil
            let view = shown[id] ?? idle.popLast() ?? TVLiveSidebarEditRow(mirrored: mirrored)
            if isNew {
                if view.superview == nil { content.addSubview(view) }
                view.isHidden = false
                shown[id] = view
            }
            let layer = view.layer, scale: CGFloat = isLifted ? Self.lift : 1
            let was = Self.near(frame.midY, from: layer.presentation()?.position.y ?? layer.position.y, height: bounds.height)
            let grows = isLifted != view.isLifted
            view.bounds.size = frame.size
            view.show(rows[place], isFocused: place == box, isLifted: isLifted)
            view.center = CGPoint(x: frame.midX, y: frame.midY)
            view.transform = isLifted ? CGAffineTransform(scaleX: scale, y: scale) : .identity
            LiveGuideMotion.fade(layer, to: lifted == nil || isLifted ? 1 : 0.34, animated: animated && !isNew)
            guard animated, !isNew else {
                layer.removeAnimation(forKey: "arrival.position.y")
                continue
            }
            if abs(was - frame.midY) > 0.5 { LiveGuideMotion.run(layer, "position.y", values: [was, frame.midY], duration: Self.glide, timing: Self.ease) }
            if grows { LiveGuideMotion.run(layer, "transform.scale", values: [isLifted ? 1 : Self.lift, scale], duration: 0.2, timing: Self.ease) }
        }
        content.layer.position = CGPoint(x: bounds.width / 2, y: -to)
        // One glide from wherever the list is on screen, handed over whole.
        content.layer.removeAnimation(forKey: "arrival.position.y")
        if animated, abs(from - to) > 0.5 {
            LiveGuideMotion.run(content.layer, "position.y", values: [-from, -to], duration: Self.glide, timing: Self.ease)
        }
        CATransaction.commit()
    }

    /// Where a glide starts: never more than two panels off, as every row on
    /// the way is made for it. Back can take a category home past thousands.
    static func near(_ to: CGFloat, from: CGFloat, height: CGFloat) -> CGFloat { min(max(from, to - 2 * height), to + 2 * height) }

    /// The first row that reaches below a point, without going through the
    /// ones before it.
    private func firstRow(below y: CGFloat) -> Int {
        var low = 0, high = rows.count
        while low < high {
            let middle = (low + high) / 2
            if tops[middle] + Self.height(of: rows[middle]) > y { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

/// One of its rows: a playlist with its button, the line under it, or a
/// category with its eye and its grip.
private final class TVLiveSidebarEditRow: UIView {
    private let mirrored: Bool
    private let plate = UIView()
    private let symbol = UIImageView()
    private let name = UILabel()
    /// A category's count, or a playlist's button.
    private let note = UILabel()
    private let grip = UIImageView()
    private var row: TVLiveSidebarEditing.Row?
    private var isFocusedRow = false
    private(set) var isLifted = false
    private var drawnSize = CGSize.zero

    private static let ink = UIColor(red: 237 / 255, green: 237 / 255, blue: 237 / 255, alpha: 1)
    private static let light = UIColor(white: 236 / 255, alpha: 1)
    private static let radius: CGFloat = 20

    private static func image(_ name: String, _ size: CGFloat, _ weight: UIImage.SymbolWeight) -> UIImage? {
        // One tone, as the sidebar's own rows have them.
        let style = UIImage.SymbolConfiguration(pointSize: size, weight: weight).applying(UIImage.SymbolConfiguration.preferringMonochrome())
        return UIImage(systemName: name, withConfiguration: style)?.withRenderingMode(.alwaysTemplate)
    }

    private static let playlist = image("tv", 30, .medium)
    private static let pins = image("pin", 30, .medium)
    private static let pinned = image("pin.fill", 27, .medium)
    private static let open = image("eye", 27, .medium)
    private static let closed = image("eye.slash", 27, .medium)
    private static let still = image("line.3.horizontal", 21, .semibold)
    private static let carried = image("arrow.up.arrow.down", 24, .semibold)

    init(mirrored: Bool) {
        self.mirrored = mirrored
        super.init(frame: .zero)
        plate.backgroundColor = Self.light
        plate.layer.cornerRadius = Self.radius
        plate.layer.cornerCurve = .continuous
        for view in [plate, symbol, name, note, grip] { addSubview(view) }
        for image in [symbol, grip] { image.contentMode = .center }
        for label in [name, note] { label.lineBreakMode = .byTruncatingTail }
        name.textAlignment = mirrored ? .right : .left
        note.textAlignment = mirrored ? .left : .right
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 26)
        layer.shadowRadius = 30
        layer.shadowOpacity = 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ row: TVLiveSidebarEditing.Row, isFocused: Bool, isLifted: Bool) {
        guard row != self.row || isFocused != isFocusedRow || isLifted != self.isLifted || bounds.size != drawnSize else { return }
        if row != self.row || bounds.size != drawnSize {
            self.row = row
            drawnSize = bounds.size
            fill(row)
        }
        isFocusedRow = isFocused
        self.isLifted = isLifted
        plate.isHidden = !isFocused
        let ink = isFocused ? UIColor.black : Self.ink, quiet = (isFocused ? UIColor.black : .white).withAlphaComponent(0.6)
        name.textColor = row.isNote ? quiet : ink
        symbol.tintColor = ink
        note.textColor = quiet
        grip.image = isLifted ? Self.carried : Self.still
        grip.tintColor = isLifted ? .black : isFocused ? quiet : .white.withAlphaComponent(0.5)
        // The words step back and the closed eye stays bright, so it can be
        // found again.
        let words: CGFloat = row.isHidden ? isFocused ? 0.62 : 0.42 : 1
        name.alpha = words
        note.alpha = words
        layer.zPosition = isLifted ? 5 : 0
        layer.shadowOpacity = isLifted ? 0.75 : 0
    }

    private func fill(_ row: TVLiveSidebarEditing.Row) {
        let width = bounds.width, height = bounds.height, trailing = width - 24
        plate.frame = bounds
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: Self.radius).cgPath
        name.text = row.title
        guard !row.isNote else {
            // Tucked up under its playlist's name.
            name.font = .systemFont(ofSize: 21)
            place(name, 70, -10, trailing - 70, 26)
            for view in [symbol, note, grip] { view.isHidden = true }
            return
        }
        name.font = .systemFont(ofSize: 28, weight: .medium)
        symbol.isHidden = false
        // The eye stands where a playlist has its symbol, so no name moves.
        symbol.image = row.isHeading ? Self.pins : !row.isCategory ? Self.playlist : row.isPinned ? Self.pinned : row.isHidden ? Self.closed : Self.open
        place(symbol, 22, 0, 30, height)
        grip.isHidden = !row.isCategory
        place(grip, trailing - 30, 0, 30, height)
        note.font = .systemFont(ofSize: row.isCategory ? 22 : 24, weight: .medium)
        note.text = row.isHeading ? nil : row.isCategory ? row.words : TVLiveSidebarEditing.allTitle(showsAll: row.showsAll)
        note.isHidden = note.text == nil
        var end = row.isCategory ? trailing - 48 : trailing
        if !note.isHidden {
            let room = min(ceil(note.intrinsicContentSize.width), (end - 70) / 2)
            place(note, end - room, 0, room, height)
            end -= room + 18
        }
        place(name, 70, 0, end - 70, height)
    }

    /// Laid out from the leading side.
    private func place(_ view: UIView, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        view.frame = CGRect(x: mirrored ? bounds.width - x - width : x, y: y, width: width, height: height)
    }
}
#endif
