#if os(tvOS)
import CoreGraphics
import Foundation

/// How the remote moves through a playlist's guide on Apple TV. Like
/// `TVLiveGuideNavigation`, whose rules these are, it's plain values in and
/// out: the guide is one focus target, and this decides where its box goes.
///
/// What's different is the list. Left from a channel asks for the sidebar,
/// headings are passed over, time a guide says nothing about is skipped, and
/// holding Up or Down gathers speed, as a playlist can have 50,000 channels.
/// A direction that's held never leaves the guide: it stops at the end, and
/// the next press goes on from there.
@MainActor
enum LivePlaylistGuideNavigation {
    typealias Focus = LivePlaylistGuideFocus

    enum Direction: Equatable, Sendable {
        case up, down, left, right
    }

    /// The guide as the rules see it. A row's titles are asked for only when
    /// the box is on it or about to be.
    struct Guide {
        var list: LivePlaylistGuideList
        var now: Date
        var data: @MainActor (Int) -> LivePlaylistGuideRow?

        @MainActor
        func later(_ focus: Focus) -> (titles: [LiveProgramme], index: Int)? {
            guard let id = focus.programmeID, let data = data(focus.row) else { return nil }
            let titles = Array(data.programmes.dropFirst(data.laterIndex(at: now)))
            return titles.firstIndex { $0.id == id }.map { (titles, $0) }
        }
    }

    struct Step: Equatable {
        enum Result: Equatable {
            case focus(Focus)
            /// Up from the first channel: the top bar takes over.
            case topBar
            /// Left from a channel: the sidebar opens.
            case sidebar
            /// Nothing that way.
            case stay
        }

        var result: Result
        /// The moment Up and Down hold on to. Nil once Left has come back to
        /// what's on now.
        var anchor: Date?
    }

    /// One press of a direction, or one repeat while it's held. `repeats` is
    /// how many times it has repeated, and 0 for the press itself. `loops`
    /// when Down from the last channel goes round to the first.
    static func move(_ direction: Direction, from focus: Focus, anchor: Date?, repeats: Int = 0, loops: Bool = false, in guide: Guide) -> Step {
        let step = step(direction, from: focus, anchor: anchor, repeats: repeats, in: guide)
        guard loops, direction == .down, step.result == .stay, let first = landing(from: -1, by: 1, in: guide.list), first != focus.row else { return step }
        return Step(result: .focus(.channel(guide.list[first].id, row: first)), anchor: nil)
    }

    private static func step(_ direction: Direction, from focus: Focus, anchor: Date?, repeats: Int, in guide: Guide) -> Step {
        let stay = Step(result: .stay, anchor: anchor)
        switch direction {
        case .up, .down:
            return vertical(direction, from: focus, anchor: anchor, repeats: repeats, in: guide)
        case .right:
            let next: LiveProgramme?
            if focus.programmeID == nil {
                next = guide.data(focus.row).flatMap { data in data.programmes.dropFirst(data.laterIndex(at: guide.now)).first }
            } else {
                next = guide.later(focus).flatMap { $0.index + 1 < $0.titles.count ? $0.titles[$0.index + 1] : nil }
            }
            guard let next else { return stay }
            return Step(result: .focus(.programme(next, row: focus.row)), anchor: next.start)
        case .left:
            guard focus.programmeID != nil else {
                return repeats > 0 ? stay : Step(result: .sidebar, anchor: anchor)
            }
            guard let found = guide.later(focus), found.index > 0 else {
                return Step(result: .focus(.channel(focus.channelID, row: focus.row)), anchor: nil)
            }
            let previous = found.titles[found.index - 1]
            return Step(result: .focus(.programme(previous, row: focus.row)), anchor: previous.start)
        }
    }

    private static func vertical(_ direction: Direction, from focus: Focus, anchor: Date?, repeats: Int, in guide: Guide) -> Step {
        let step = direction == .down ? 1 : -1
        guard let row = landing(from: focus.row, by: step * stride(repeats: repeats, count: guide.list.count), in: guide.list) else {
            let leaves = direction == .up && repeats == 0
            return Step(result: leaves ? .topBar : .stay, anchor: anchor)
        }
        let id = guide.list[row].id
        guard let found = guide.later(focus) else { return Step(result: .focus(.channel(id, row: row)), anchor: anchor) }
        // The same moment on the next channel. It is the moment Right or Left
        // last chose, for as long as the box stays on titles that hold it, so
        // going down and back up returns to the same title.
        let programme = found.titles[found.index]
        var moment = programme.start
        if let anchor, programme.start <= anchor, anchor < programme.end { moment = anchor }
        if let data = guide.data(row),
           let there = data.programmes.dropFirst(data.laterIndex(at: guide.now)).first(where: { $0.isOn(at: moment) }) {
            return Step(result: .focus(.programme(there, row: row)), anchor: moment)
        }
        return Step(result: .focus(.channel(id, row: row)), anchor: moment)
    }

    /// The channel `rows` away, or the last one there is that way. Headings
    /// are passed over. Nil when there's none that way.
    static func landing(from row: Int, by rows: Int, in list: LivePlaylistGuideList) -> Int? {
        guard rows != 0, !list.isEmpty else { return nil }
        let step = rows > 0 ? 1 : -1
        let target = min(max(0, row + rows), list.count - 1)
        var place = target
        while list.indices.contains(place) {
            if !list.isHeading(place) { return (place - row) * step > 0 ? place : nil }
            place += step
        }
        // Only headings from there on: back towards where it was.
        place = target - step
        while (place - row) * step > 0 {
            if !list.isHeading(place) { return place }
            place -= step
        }
        return nil
    }

    // MARK: Holding a direction

    /// How many rows a step of a held Up or Down moves. The first second goes
    /// row by row. After that it doubles every half second, to a hundredth of
    /// the list, so any list is crossed in a quarter of a minute or so and a
    /// short one is never skipped through.
    static func stride(repeats: Int, count: Int) -> Int {
        let slow = 8
        guard repeats > slow, count > 40 else { return 1 }
        let fastest = max(3, count / 100)
        let doublings = min(20, (repeats - slow + 3) / 4)
        return min(fastest, 1 << doublings)
    }

    // MARK: Keeping the box on something

    /// Where the box belongs once the guide has changed under it. A title
    /// that has started is now what's on, so the box goes with it to its
    /// channel; a channel that has gone gives way to the one in its place.
    /// `preferred` is the channel to land on when there's nothing to keep.
    /// Nil when the list has nothing that plays.
    static func settle(_ focus: Focus?, in guide: Guide, preferred: String? = nil) -> Focus? {
        if var focus, let row = guide.list.index(of: focus.channelID, near: focus.row), !guide.list.isHeading(row) {
            focus.row = row
            if focus.programmeID != nil, guide.later(focus) == nil { focus.programmeID = nil }
            return focus
        }
        if let preferred, let row = guide.list.index(of: preferred), !guide.list.isHeading(row) { return .channel(preferred, row: row) }
        return guide.list.playable(from: focus?.row ?? 0).map { .channel(guide.list[$0].id, row: $0) }
    }

    /// The guide's offset with the box on `focus`, starting from `current`:
    /// `TVLiveGuideNavigation.offset`'s rules. Rows move a whole row at a
    /// time, and only when they have to, and a heading comes into view with
    /// the first channel under it.
    static func offset(for focus: Focus, from current: CGPoint, in guide: Guide, metrics: LiveGuideMetrics, viewport: CGSize) -> CGPoint {
        var target = CGPoint(x: 0, y: current.y)
        if let found = guide.later(focus) {
            let start = metrics.distance(from: guide.now, to: found.titles[found.index].start)
            let evening = viewport.width - metrics.pinnedWidth
            let lead = TVLiveGuideNavigation.lead
            target.x = current.x
            if start - lead < current.x || start > current.x + evening - TVLiveGuideNavigation.trailingRoom {
                target.x = max(0, start - lead)
            }
            // The box on a short last title is wider than what's left.
            target.x = min(target.x, max(0, metrics.timelineWidth + metrics.tinyWidth * 2 - evening))
        }
        let row = focus.row
        var first = row
        while first > 0, row - first < 2, guide.list.isHeading(first - 1) { first -= 1 }
        let top = CGFloat(first) * metrics.rowHeight, bottom = CGFloat(row + 1) * metrics.rowHeight
        let room = viewport.height - metrics.headerHeight - metrics.rowsTopInset - metrics.rowsBottomInset
        if top < target.y {
            target.y = top
        } else if bottom > target.y + room {
            target.y = ((bottom - room) / metrics.rowHeight).rounded(.up) * metrics.rowHeight
        }
        // No further than the last row's own bottom margin.
        let furthest = max(0, metrics.contentSize(rows: guide.list.count).height - viewport.height)
        target.y = min(max(0, target.y), furthest)
        // Headings can follow the last channel, which stays in sight over them.
        if furthest > 0, landing(from: row, by: 1, in: guide.list) == nil { target.y = min(furthest + TVLiveLoop.room, top) }
        return target
    }
}

extension LivePlaylistGuideNavigation {
    /// Whether the box is on the last channel of a list that scrolls.
    static func isAtEnd(_ focus: Focus, in list: LivePlaylistGuideList, metrics: LiveGuideMetrics, viewport: CGSize) -> Bool {
        metrics.contentSize(rows: list.count).height > viewport.height && landing(from: focus.row, by: 1, in: list) == nil
    }
}

/// Edit Order with the remote. One rule covers both ways of moving a channel:
///
/// - A press picks up the row the box is on.
/// - Moved while the button is still down, it's put down as the button comes
///   up.
/// - Let go without moving, it stays up. Up and Down carry it, a press puts it
///   down, and Back takes it home to where it was.
/// - With nothing picked up, Up and Down move the box and Back leaves.
///
/// The sidebar's Edit Sidebar goes by it as well. There a press hides, so it's
/// a hold that picks up, and `selectDown` is said as the hold lands.
struct LiveEditOrderRemote: Equatable {
    enum Event: Equatable, Sendable {
        /// The button went down, and came up.
        case selectDown, selectUp
        case up, down
        case back
    }

    enum Action: Equatable {
        case stay
        case pickUp(String)
        /// The box goes to another row.
        case moveBox(to: Int)
        /// The picked-up channel goes to another row, and the box with it.
        case carry(String, to: Int)
        /// It stays where it is now.
        case putDown(String)
        /// It goes back to the row it was picked up from, and is put down.
        case takeHome(String, to: Int)
        case leave
    }

    /// The channel that's picked up, for `LivePlaylistGuideCanvas.Editing`.
    private(set) var lifted: String?
    private var home = 0
    private var isButtonDown = false
    private var hasMoved = false

    /// `row` and `id` are the box's, and `count` the list's. `rows` is how far
    /// one step goes, for a long list with Up or Down held.
    mutating func handle(_ event: Event, row: Int, id: String, count: Int, by rows: Int = 1) -> Action {
        switch event {
        case .selectDown:
            if let lifted {
                self.lifted = nil
                isButtonDown = false
                return .putDown(lifted)
            }
            lifted = id
            home = row
            isButtonDown = true
            hasMoved = false
            return .pickUp(id)
        case .selectUp:
            defer { isButtonDown = false }
            guard isButtonDown, hasMoved, let lifted else { return .stay }
            self.lifted = nil
            return .putDown(lifted)
        case .up, .down:
            let next = min(max(0, row + (event == .down ? rows : -rows)), count - 1)
            guard next != row, next >= 0 else { return .stay }
            guard let lifted else { return .moveBox(to: next) }
            if isButtonDown { hasMoved = true }
            return .carry(lifted, to: next)
        case .back:
            guard let lifted else { return .leave }
            self.lifted = nil
            isButtonDown = false
            return row == home ? .putDown(lifted) : .takeHome(lifted, to: home)
        }
    }

    /// The list changed and the channel that was up has gone.
    mutating func drop() {
        lifted = nil
        isButtonDown = false
    }
}
#endif
