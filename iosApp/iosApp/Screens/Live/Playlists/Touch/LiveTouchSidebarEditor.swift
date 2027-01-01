#if os(iOS)
import SwiftUI
import UIKit

/// The words Edit Sidebar and the menus that lead to it share.
enum LiveTouchSidebarWords {
    static let editSymbol = "slider.horizontal.3"
    static let hideSymbol = "eye.slash"
    static let pinSymbol = LiveSidebarModel.pinSymbol, unpinSymbol = "pin.slash", pinnedSymbol = "pin.fill"

    static var edit: String { String(localized: "Edit Sidebar", comment: "Live: lets the viewer hide, show and move the sidebar's categories") }
    static var moveToTop: String { String(localized: "Move to Top", comment: "Live's sidebar: puts a category first in its playlist") }
    static var pinCategory: String { String(localized: "Pin Category", comment: "Live's sidebar: puts a playlist's category under Favourites, where it stays") }
    static var unpinCategory: String { String(localized: "Unpin Category", comment: "Live's sidebar: puts a pinned category back in its playlist") }
    static var hideCategory: String { String(localized: "Hide Category", comment: "Live's sidebar: leaves a playlist's category out of the lists") }
    static var hideChannel: String { String(localized: "Hide Channel", comment: "Live: leaves a playlist's channel out of the lists") }
    static var showAll: String { String(localized: "Show All", comment: "Live: shows every hidden category or channel of a playlist again") }
    static var hideAll: String { String(localized: "Hide All", comment: "Live, Edit Sidebar: hides every category of a playlist") }
    static var newStayHidden: String {
        String(localized: "New categories stay hidden.",
               comment: "Live, Edit Sidebar: under a playlist after Hide All, about categories its service adds later")
    }
    static var everythingHidden: String {
        String(localized: "Every channel here is hidden.", comment: "Live: a playlist or category whose channels are all hidden")
    }

    static func hidden(_ name: String) -> String {
        String(localized: "\(name) hidden",
               comment: "Live: a short note, beside Undo, after a category or channel is hidden. The placeholder is its name")
    }

    /// What VoiceOver says of an eye.
    static func state(isHidden: Bool) -> String {
        isHidden ? String(localized: "Hidden", comment: "VoiceOver, Live: a category or channel that's hidden")
            : String(localized: "Shown", comment: "VoiceOver, Live: a category or channel that isn't hidden")
    }
}

/// Edit Sidebar's list, in the panel where the sections were: an eye and a
/// grip on every category, hidden ones too, and Hide All or Show All on each
/// playlist. What's changed is saved at once.
struct LiveTouchSidebarEditor: UIViewRepresentable {
    let model: LiveSidebarModel
    /// The row to start at, and where it was on the panel, when Edit Sidebar
    /// was chosen from its menu. Nil starts at the top.
    let start: LiveTouchSidebarStage.EditStart?
    @Binding var isScrolled: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection

    func makeUIView(context: Context) -> LiveTouchSidebarEditView {
        let view = LiveTouchSidebarEditView()
        view.start = start
        return view
    }

    func updateUIView(_ view: LiveTouchSidebarEditView, context: Context) {
        let model = model
        view.setHidden = { model.setHidden($0, $1, in: $2) }
        view.toggleAll = { model.toggleAll(in: $0) }
        view.place = { model.place($0, in: $1, at: $2, of: $3) }
        view.scrolled = { [isScrolled = $isScrolled] scrolled in
            guard isScrolled.wrappedValue != scrolled else { return }
            // The list can be moved while SwiftUI is still drawing.
            Task { isScrolled.wrappedValue = scrolled }
        }
        view.show(model.editing, typeSize: typeSize, isRightToLeft: layoutDirection == .rightToLeft)
    }

    static func dismantleUIView(_ view: LiveTouchSidebarEditView, coordinator: ()) { view.stop() }
}

/// The list itself. Only the rows near the screen exist, as some services
/// have hundreds of categories, and the row that's held stays for as long as
/// the finger does, however far the list scrolls under it.
final class LiveTouchSidebarEditView: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    typealias Layout = LiveTouchSidebarEditLayout

    var setHidden: (_ isHidden: Bool, _ categoryID: String, _ playlistID: String) -> Bool = { _, _, _ in true }
    var toggleAll: (_ playlistID: String) -> Void = { _ in }
    var place: (_ categoryID: String, _ playlistID: String, _ place: Int, _ listed: [String]) -> Bool = { _, _, _, _ in true }
    var scrolled: (Bool) -> Void = { _ in }
    var start: LiveTouchSidebarStage.EditStart?

    /// How wide a grip is to a finger, from the row's end.
    static let gripWidth: CGFloat = 44

    private(set) var playlists: [LiveSidebarModel.Editing] = []
    private(set) var layout = Layout([], rowHeight: 44, noteHeight: 15)
    private(set) var held: LiveTouchSidebarLift?
    private var look: LiveTouchSidebarEditRow.Look?
    private var rows: [Layout.Row: LiveTouchSidebarEditRow] = [:]
    private let tap = UITapGestureRecognizer()
    /// What the finger that's down went down on. The list can change before it
    /// comes up, and then it isn't a press on whatever is there.
    private var pressed: (category: LiveSidebarCategory, playlistID: String)?
    private let lift = UILongPressGestureRecognizer()
    private let edgeScroll = LiveTouchEdgeScroll()
    /// Where the finger is on the panel, for when the list scrolls under it.
    private var touch: CGFloat = 0
    private var laidOut = CGSize.zero

    private static var still: Bool { UIAccessibility.isReduceMotionEnabled }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        alwaysBounceVertical = true
        contentInsetAdjustmentBehavior = .never
        delegate = self
        tap.addTarget(self, action: #selector(tapped))
        tap.delegate = self
        addGestureRecognizer(tap)
        lift.addTarget(self, action: #selector(liftChanged))
        lift.minimumPressDuration = 0
        lift.delegate = self
        addGestureRecognizer(lift)
        edgeScroll.step = { [weak self] in self?.scrollUnderLift(for: $0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The page has gone, or Done was pressed.
    func stop() {
        edgeScroll.stop()
        held = nil
    }

    // MARK: What's listed

    func show(_ next: [LiveSidebarModel.Editing], typeSize: DynamicTypeSize, isRightToLeft: Bool) {
        let nextLook = LiveTouchSidebarEditRow.Look(typeSize: typeSize, isRightToLeft: isRightToLeft)
        let isResized = nextLook != look
        guard isResized || next != playlists else { return }
        // The list came in changed from another device, or was read again,
        // while a row was held: it's put down where it was, and the order
        // stays as it came in.
        if let held, isResized || !held.isStillGood(in: next) || isMoved(by: next) { putDown(animated: false) }
        let isFirst = look == nil
        look = nextLook
        if isResized {
            for row in rows.values { row.removeFromSuperview() }
            rows = [:]
        }
        relayout(next, animated: !isFirst && !isResized)
        if isFirst { openAtStart() }
    }

    /// Whether what's listed above the held row has changed its place, as when
    /// another device moves a playlist: the finger is measured from there.
    private func isMoved(by next: [LiveSidebarModel.Editing]) -> Bool {
        guard let look, let row = heldRow, let old = layout.index(of: row) else { return false }
        let after = Layout(next, rowHeight: look.rowHeight, noteHeight: look.noteHeight(width: bounds.width))
        return after.index(of: row).map { after.lines[$0].y } != layout.lines[old].y
    }

    private func relayout(_ next: [LiveSidebarModel.Editing], animated: Bool, follows: Bool = true) {
        guard let look else { return }
        let anchor = follows ? anchor : nil, offset = contentOffset.y
        playlists = next
        layout = Layout(next, rowHeight: look.rowHeight, noteHeight: look.noteHeight(width: bounds.width))
        contentSize = CGSize(width: bounds.width, height: layout.height)
        let known = Set(layout.lines.map(\.row))
        for (key, row) in rows where !known.contains(key) {
            rows[key] = nil
            leave(row, animated: animated)
        }
        // Whoever is part-way down keeps the row at the top of the panel.
        if let anchor, let index = layout.index(of: anchor.row) {
            contentOffset.y = min(max(0, layout.lines[index].y - anchor.y), furthest)
        } else if contentOffset.y > furthest {
            contentOffset.y = furthest
        }
        let arrange = { self.arrange(refills: true) }
        // Rows only glide while the list itself stands still.
        if animated, !Self.still, contentOffset.y == offset {
            UIView.animate(withDuration: 0.3, delay: 0, options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction], animations: arrange)
        } else {
            arrange()
        }
    }

    private func leave(_ row: LiveTouchSidebarEditRow, animated: Bool) {
        guard animated, !Self.still else { return row.removeFromSuperview() }
        UIView.animate(withDuration: 0.2) { row.alpha = 0 } completion: { _ in row.removeFromSuperview() }
    }

    private var furthest: CGFloat { max(0, contentSize.height - bounds.height) }

    /// The first whole row on the panel, and how far down it is. Nil at the
    /// top of the list, which stays the top.
    private var anchor: (row: Layout.Row, y: CGFloat)? {
        guard contentOffset.y > 0.5, let index = layout.rows(from: contentOffset.y, to: contentOffset.y + bounds.height).first(where: {
            layout.lines[$0].y >= contentOffset.y
        }) else { return nil }
        return (layout.lines[index].row, layout.lines[index].y - contentOffset.y)
    }

    /// From a category's menu its row is where it was on the panel, so it
    /// doesn't have to be looked for.
    private func openAtStart() {
        guard bounds.height > 0, let start else { return }
        self.start = nil
        guard let index = layout.index(of: start.row) else { return }
        contentOffset.y = min(max(0, layout.lines[index].y - start.y), furthest)
        arrange()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard laidOut != bounds.size else { return }
        laidOut = bounds.size
        // The panel is another size, as when the iPhone Duo is folded.
        putDown(animated: false)
        relayout(playlists, animated: false)
        openAtStart()
    }

    // MARK: Rows

    /// Puts every row near the panel where it belongs, making the ones that
    /// have come near and letting go of the ones that have gone.
    private func arrange(refills: Bool = false) {
        guard let look, bounds.height > 0 else { return }
        let wanted = layout.rows(from: contentOffset.y - bounds.height, to: contentOffset.y + 2 * bounds.height)
        let keys = Set(layout.lines[wanted].map(\.row)), heldKey = heldRow
        for (key, row) in rows where !keys.contains(key) && key != heldKey {
            rows[key] = nil
            row.removeFromSuperview()
        }
        var listed: [Any] = []
        for index in wanted {
            let line = layout.lines[index]
            let isNew = rows[line.row] == nil
            let row = rows[line.row] ?? make(line.row, look: look)
            let frame = CGRect(x: 0, y: line.y, width: bounds.width, height: line.height)
            let settle = {
                row.bounds.size = frame.size
                row.center = CGPoint(x: frame.midX, y: frame.midY)
                row.layoutIfNeeded()
            }
            if isNew || refills { fill(row, line.row) }
            if isNew {
                UIView.performWithoutAnimation {
                    settle()
                    // One that's new to the list fades in.
                    if refills { row.alpha = 0 }
                }
                row.alpha = 1
            } else if row.bounds.size != frame.size || row.center.y != frame.midY { settle() }
            if line.row != heldKey { row.transform = CGAffineTransform(translationX: 0, y: room(for: line.row)) }
            listed += row.spoken
        }
        accessibilityElements = listed
    }

    private func make(_ key: Layout.Row, look: LiveTouchSidebarEditRow.Look) -> LiveTouchSidebarEditRow {
        let row = LiveTouchSidebarEditRow(look: look)
        rows[key] = row
        // Under the one that's held.
        insertSubview(row, at: 0)
        return row
    }

    private func fill(_ row: LiveTouchSidebarEditRow, _ key: Layout.Row) {
        switch key {
        case .playlist(let id):
            guard let playlist = playlists.first(where: { $0.id == id }) else { return }
            // With no categories read there's nothing to hide.
            let offers = !playlist.isPins && (playlist.hasHidden || !playlist.categories.isEmpty)
            row.show(playlist: playlist, offersAll: offers) { [weak self] in
                self?.toggleAll(id)
                return true
            }
        case .note:
            row.showNote()
        case .category(let id, let playlistID):
            guard let category = playlists.first(where: { $0.id == playlistID })?.categories.first(where: { $0.id == id }) else { return }
            row.show(category: category, onPress: { [weak self] in self?.flip(id, in: playlistID) ?? false },
                     actions: { [weak self] in self?.moves(id, in: playlistID) ?? [] })
        }
    }

    private func category(_ id: String, _ playlistID: String) -> LiveSidebarCategory? {
        playlists.first { $0.id == playlistID }?.categories.first { $0.id == id }
    }

    /// False when nothing was changed.
    @discardableResult
    private func flip(_ id: String, in playlistID: String) -> Bool {
        guard let category = category(id, playlistID) else { return false }
        guard setHidden(!category.isHidden, id, playlistID) else {
            LiveToast.show(LiveSidebarModel.noRoom, low: true)
            return false
        }
        // Its row is another one now, further down.
        if category.isPinned {
            UIAccessibility.post(notification: .layoutChanged, argument: nil)
        } else {
            UIAccessibility.post(notification: .announcement, argument: LiveTouchSidebarWords.state(isHidden: !category.isHidden))
        }
        return true
    }

    /// Move Up and Move Down, for VoiceOver and a keyboard, which can't drag.
    private func moves(_ id: String, in playlistID: String) -> [UIAccessibilityCustomAction] {
        guard let order = playlists.first(where: { $0.id == playlistID })?.categories.map(\.id), let from = order.firstIndex(of: id) else { return [] }
        func action(_ name: String, to: Int) -> UIAccessibilityCustomAction? {
            guard order.indices.contains(to) else { return nil }
            return UIAccessibilityCustomAction(name: name) { [weak self] _ in
                MainActor.assumeIsolated { self?.place(id, playlistID, to, order) ?? false }
            }
        }
        return [action(String(localized: "Move Up"), to: from - 1), action(String(localized: "Move Down"), to: from + 1)].compactMap { $0 }
    }

    // MARK: Scrolling

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        arrange()
        scrolled(contentOffset.y > 0.5)
    }

    /// A drag that starts on Hide All still scrolls the list.
    override func touchesShouldCancel(in view: UIView) -> Bool { true }

    // MARK: Taps

    private func isOnGrip(_ x: CGFloat) -> Bool {
        look?.isRightToLeft == true ? x <= Self.gripWidth : x >= bounds.width - Self.gripWidth
    }

    private func category(at point: CGPoint) -> (id: String, playlistID: String)? {
        guard let index = layout.row(at: point.y), case .category(let id, let playlistID) = layout.lines[index].row else { return nil }
        return (id, playlistID)
    }

    func gestureRecognizer(_ recogniser: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let point = touch.location(in: self)
        if recogniser === lift { return isOnGrip(point.x) && category(at: point) != nil }
        // The touch that stops a moving list presses nothing.
        if recogniser === tap {
            pressed = nil
            return !isDecelerating && !(touch.view is UIControl) && !isOnGrip(point.x) && pressBegan(at: point)
        }
        return true
    }

    @objc private func tapped(_ recogniser: UITapGestureRecognizer) {
        guard recogniser.state == .ended else { return }
        pressEnded(at: recogniser.location(in: self))
    }

    /// A finger goes down. False with no category under it.
    func pressBegan(at point: CGPoint) -> Bool {
        pressed = category(at: point).flatMap { found in category(found.id, found.playlistID).map { ($0, found.playlistID) } }
        return pressed != nil
    }

    /// The finger comes up: a press, if it's on the row it went down on and
    /// that would still do what it did then.
    func pressEnded(at point: CGPoint) {
        defer { self.pressed = nil }
        guard let pressed, let found = category(at: point), found == (pressed.category.id, pressed.playlistID),
              category(found.id, found.playlistID)?.isHidden == pressed.category.isHidden else { return }
        flip(found.id, in: found.playlistID)
    }

    // MARK: Dragging

    private var heldRow: Layout.Row? { held.map { .category($0.id, in: $0.playlistID) } }

    private func room(for row: Layout.Row) -> CGFloat {
        guard let held, case .category(let id, held.playlistID) = row else { return 0 }
        return held.room(for: id)
    }

    /// A row follows the finger from its grip, and the others make room as it
    /// passes them. Held near the top or bottom, the list scrolls under it.
    @objc private func liftChanged(_ recogniser: UILongPressGestureRecognizer) {
        let point = recogniser.location(in: self)
        touch = point.y - contentOffset.y
        switch recogniser.state {
        case .began: pickUp(at: point)
        case .changed: follow()
        case .ended: letGo()
        case .cancelled, .failed: putDown(animated: true)
        default: break
        }
    }

    func pickUp(at point: CGPoint) {
        guard held == nil, let found = category(at: point), let playlist = playlists.first(where: { $0.id == found.playlistID }),
              let lifted = LiveTouchSidebarLift(found.id, in: playlist, rowHeight: layout.rowHeight, at: point.y) else { return }
        touch = point.y - contentOffset.y
        held = lifted
        if let row = heldRow.flatMap({ rows[$0] }) {
            bringSubviewToFront(row)
            row.setLifted(true, animated: true)
        }
        edgeScroll.start()
    }

    /// Follows the finger to `y` on the panel. The gesture sets it as it goes.
    func drag(to y: CGFloat) {
        touch = y
        follow()
    }

    private func follow() {
        guard var lifted = held else { return }
        let before = lifted.place
        lifted.finger = touch + contentOffset.y
        held = lifted
        heldRow.flatMap { rows[$0] }?.transform = CGAffineTransform(translationX: 0, y: lifted.travel)
        guard lifted.place != before else { return }
        UIView.animate(withDuration: Self.still ? 0 : 0.26, delay: 0, options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction]) {
            for (key, row) in self.rows where key != self.heldRow { row.transform = CGAffineTransform(translationX: 0, y: self.room(for: key)) }
        }
    }

    private func scrollUnderLift(for seconds: CFTimeInterval) {
        guard let held, let place = heldRow.flatMap(layout.index) else { return }
        let speed = LiveTouchEdgeScroll.speed(touch: touch, top: 0, bottom: bounds.height)
        // As far as its own playlist goes and no further, or the row, which
        // stays among its own, would be left behind.
        let first = layout.lines[place].y - CGFloat(held.from) * held.rowHeight, last = first + CGFloat(held.order.count) * held.rowHeight
        let top = min(contentOffset.y, max(0, first - held.rowHeight)), bottom = max(contentOffset.y, min(furthest, last + held.rowHeight - bounds.height))
        let next = min(bottom, max(top, contentOffset.y + speed * CGFloat(seconds)))
        guard speed != 0, next != contentOffset.y else { return }
        contentOffset.y = next
        follow()
    }

    /// Gives it its place. The list here takes the new order at once, so
    /// nothing springs back while the store's own reading comes round.
    func letGo() {
        guard let lifted = held, let key = heldRow else { return }
        edgeScroll.stop()
        held = nil
        let row = rows[key]
        // From where it's drawn, with nothing left of the drag in it.
        UIView.performWithoutAnimation {
            row?.transform = .identity
            row?.center.y += lifted.travel
            for (other, view) in rows where other != key {
                view.center.y += view.transform.ty
                view.transform = .identity
            }
        }
        row?.setLifted(false, animated: true)
        guard lifted.place != lifted.from else { return relayout(playlists, animated: true) }
        let before = playlists
        var next = before
        if let index = next.firstIndex(where: { $0.id == lifted.playlistID }) {
            var categories = next[index].categories
            categories.insert(categories.remove(at: lifted.from), at: lifted.place)
            next[index] = LiveSidebarModel.Editing(id: next[index].id, name: next[index].name, categories: categories, hidesNew: next[index].hidesNew)
        }
        // Nothing has scrolled, whichever row is at the top now.
        relayout(next, animated: true, follows: false)
        // One that couldn't be kept goes back.
        if !place(lifted.id, lifted.playlistID, lifted.place, lifted.order) { relayout(before, animated: true, follows: false) }
    }

    /// Back where it was, with nothing changed: the drag was interrupted, or
    /// the list changed under it.
    private func putDown(animated: Bool) {
        edgeScroll.stop()
        guard held != nil else { return }
        let row = heldRow.flatMap { rows[$0] }
        held = nil
        row?.setLifted(false, animated: animated)
        UIView.animate(withDuration: animated && !Self.still ? 0.25 : 0, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
            for row in self.rows.values { row.transform = .identity }
        }
        // The rest of this touch moves nothing.
        lift.isEnabled = false
        lift.isEnabled = true
    }
}

/// One row of Edit Sidebar. The eye stands where a playlist has its symbol,
/// so every name lines up. A hidden category's name is dim and its closed eye
/// stays bright.
final class LiveTouchSidebarEditRow: UIView, UIPointerInteractionDelegate {
    /// The sizes, fonts and direction every row has.
    struct Look: Equatable {
        let typeSize: DynamicTypeSize
        let isRightToLeft: Bool

        private func font(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
            .systemFont(ofSize: VividTextStyle(size: size).scaledSize(for: typeSize), weight: weight)
        }

        var name: UIFont { font(17) }
        var all: UIFont { font(15, .medium) }
        var small: UIFont { font(13) }
        /// As the sidebar's own rows are.
        var rowHeight: CGFloat { max(44, name.lineHeight.rounded(.up)) }

        func noteSize(width: CGFloat) -> CGSize {
            let room = CGSize(width: max(40, width - 44 - 14), height: .greatestFiniteMagnitude)
            let size = (LiveTouchSidebarWords.newStayHidden as NSString)
                .boundingRect(with: room, options: [.usesLineFragmentOrigin], attributes: [.font: small], context: nil).size
            return CGSize(width: room.width, height: size.height.rounded(.up))
        }

        /// It stands close under its playlist's name, in the room the row
        /// leaves below it.
        func noteHeight(width: CGFloat) -> CGFloat { noteSize(width: width).height - LiveTouchSidebarEditRow.noteRise + 6 }
    }

    nonisolated static let noteRise: CGFloat = 7
    /// What a hidden category's name dims to, as in Home Sections.
    private static let dimmed: CGFloat = 0.42
    private static let ink = UIColor(Color.vividTextPrimary)
    private static let secondary = UIColor(Color.vividSecondaryText)

    private enum Kind {
        case playlist, note, category
    }

    private let look: Look
    private var kind = Kind.category
    private let plate = UIView()
    private let symbol = UIImageView()
    private let name = UILabel()
    private let count = UILabel()
    private let grip = UIImageView()
    private let all = UIButton(type: .custom)
    private var press: () -> Bool = { false }
    /// What the playlist's button said as the finger went down on it.
    private var allTitle: String?
    private var actions: () -> [UIAccessibilityCustomAction] = { [] }

    init(look: Look) {
        self.look = look
        super.init(frame: .zero)
        plate.backgroundColor = UIColor(red: 50 / 255, green: 50 / 255, blue: 54 / 255, alpha: 1)
        plate.layer.cornerRadius = 13
        plate.layer.cornerCurve = .continuous
        plate.layer.shadowColor = UIColor.black.cgColor
        plate.layer.shadowOffset = CGSize(width: 0, height: 14)
        plate.layer.shadowRadius = 15
        plate.layer.shadowOpacity = 0.55
        plate.alpha = 0
        plate.isUserInteractionEnabled = false
        symbol.contentMode = .center
        symbol.tintColor = Self.ink
        name.lineBreakMode = .byTruncatingTail
        count.font = look.small
        count.textColor = Self.secondary
        grip.contentMode = .center
        grip.tintColor = UIColor(Color.vividTextTertiary)
        grip.image = UIImage(systemName: "line.3.horizontal", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        all.titleLabel?.font = look.all
        all.titleLabel?.adjustsFontSizeToFitWidth = true
        all.titleLabel?.minimumScaleFactor = 0.6
        all.setTitleColor(Self.ink, for: .normal)
        all.setTitleColor(Self.ink.withAlphaComponent(0.5), for: .highlighted)
        all.addTarget(self, action: #selector(allWentDown), for: .touchDown)
        all.addTarget(self, action: #selector(allLeft), for: [.touchCancel, .touchUpOutside])
        all.addTarget(self, action: #selector(allPressed), for: .primaryActionTriggered)
        all.isPointerInteractionEnabled = true
        for view in [plate, symbol, name, count, grip, all] { addSubview(view) }
        addInteraction(UIPointerInteraction(delegate: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: What it says

    func show(category: LiveSidebarCategory, onPress: @escaping () -> Bool, actions: @escaping () -> [UIAccessibilityCustomAction]) {
        kind = .category
        press = onPress
        self.actions = actions
        symbol.image = Self.symbol(category.isPinned ? LiveTouchSidebarWords.pinnedSymbol : category.isHidden ? LiveTouchSidebarWords.hideSymbol : "eye")
        set(name: category.name, font: look.name, colour: Self.ink)
        count.text = category.playlist ?? category.count.map(LiveSettingsCopy.channels)
        name.alpha = category.isHidden ? Self.dimmed : 1
        count.alpha = name.alpha
        all.isHidden = true
        grip.isHidden = false
        // Two with one name are told apart by their channels, or by their
        // playlists.
        accessibilityLabel = [category.name, count.text].compactMap { $0 }.joined(separator: ", ")
        accessibilityValue = category.isPinned ? LiveSidebarModel.pinnedState : LiveTouchSidebarWords.state(isHidden: category.isHidden)
        accessibilityTraits = .button
        isAccessibilityElement = true
        setNeedsLayout()
    }

    func show(playlist: LiveSidebarModel.Editing, offersAll: Bool, onAll: @escaping () -> Bool) {
        kind = .playlist
        press = onAll
        symbol.image = Self.symbol(playlist.isPins ? LiveTouchSidebarWords.pinSymbol : "tv")
        set(name: playlist.name, font: look.name, colour: Self.ink)
        count.text = nil
        grip.isHidden = true
        all.isHidden = !offersAll
        all.setTitle(playlist.hasHidden ? LiveTouchSidebarWords.showAll : LiveTouchSidebarWords.hideAll, for: .normal)
        all.accessibilityValue = playlist.name
        name.isAccessibilityElement = true
        name.accessibilityTraits = .header
        setNeedsLayout()
    }

    func showNote() {
        kind = .note
        symbol.image = nil
        set(name: LiveTouchSidebarWords.newStayHidden, font: look.small, colour: Self.secondary)
        name.numberOfLines = 0
        count.text = nil
        grip.isHidden = true
        all.isHidden = true
        name.isAccessibilityElement = true
        isUserInteractionEnabled = false
        setNeedsLayout()
    }

    private func set(name text: String, font: UIFont, colour: UIColor) {
        name.text = text
        name.font = font
        name.textColor = colour
        name.textAlignment = look.isRightToLeft ? .right : .left
    }

    private static func symbol(_ name: String) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17))
    }

    /// What VoiceOver lands on, in order.
    var spoken: [Any] {
        switch kind {
        case .category: [self]
        case .note: [name]
        case .playlist: all.isHidden ? [name] : [name, all]
        }
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get { actions() }
        set {}
    }

    override func accessibilityActivate() -> Bool {
        guard kind == .category else { return false }
        return press()
    }

    @objc private func allPressed() {
        // Another device can turn Hide All into Show All under the finger.
        defer { allTitle = nil }
        guard allTitle == nil || allTitle == all.title(for: .normal) else { return }
        _ = press()
    }

    @objc private func allWentDown() { allTitle = all.title(for: .normal) }
    @objc private func allLeft() { allTitle = nil }

    // MARK: Drawing

    func setLifted(_ lifted: Bool, animated: Bool) {
        grip.tintColor = lifted ? Self.ink : UIColor(Color.vividTextTertiary)
        UIView.animate(withDuration: animated ? 0.2 : 0) { self.plate.alpha = lifted ? 1 : 0 }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width, height = bounds.height
        plate.frame = bounds
        focusEffect = UIFocusHaloEffect(roundedRect: bounds, cornerRadius: 13, curve: .continuous)
        plate.layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 13).cgPath
        if kind == .note {
            let size = look.noteSize(width: width)
            name.frame = placed(CGRect(x: 44, y: -Self.noteRise, width: size.width, height: size.height))
            return
        }
        // The symbol is 20 points wide, 12 in, and the name 12 after it.
        symbol.frame = placed(CGRect(x: 0, y: 0, width: 44, height: height))
        let end: CGFloat
        if kind == .playlist, !all.isHidden {
            let wanted = ((all.title(for: .normal) ?? "") as NSString).size(withAttributes: [.font: look.all]).width.rounded(.up)
            let words = min(wanted, width * 0.45)
            // Centred, so the words end 14 points in.
            all.frame = placed(CGRect(x: width - words - 28, y: 0, width: words + 28, height: height))
            end = width - words - 28
        } else if kind == .category {
            grip.frame = placed(CGRect(x: width - 44, y: 0, width: 44, height: height))
            end = width - 44
        } else {
            end = width - 14
        }
        var nameEnd = end - (kind == .category ? 12 : 0)
        let countWidth = count.text == nil ? 0 : count.intrinsicContentSize.width.rounded(.up)
        // At the largest text a short name says more than a cut one.
        let showsCount = countWidth > 0 && nameEnd - countWidth - 12 - 44 > 60
        count.isHidden = !showsCount
        if showsCount {
            count.frame = placed(CGRect(x: nameEnd - countWidth, y: 0, width: countWidth, height: height))
            nameEnd -= countWidth + 12
        }
        name.frame = placed(CGRect(x: 44, y: 0, width: max(0, nameEnd - 44), height: height))
    }

    /// Mirrors a frame laid out from the leading side.
    private func placed(_ frame: CGRect) -> CGRect {
        guard look.isRightToLeft else { return frame }
        return CGRect(x: bounds.width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
    }

    // MARK: Keyboard and pointer

    /// Return or Space on a category presses its eye. A playlist's button
    /// takes the focus itself.
    override var canBecomeFocused: Bool { kind == .category }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if kind != .category || !presses.contains(where: { $0.type == .select }) { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if kind == .category, presses.contains(where: { $0.type == .select }) { _ = press() } else { super.pressesEnded(presses, with: event) }
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, regionFor request: UIPointerRegionRequest, defaultRegion: UIPointerRegion) -> UIPointerRegion? {
        kind == .category ? defaultRegion : nil
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        UIPointerStyle(effect: .highlight(UITargetedPreview(view: self)))
    }
}
#endif
