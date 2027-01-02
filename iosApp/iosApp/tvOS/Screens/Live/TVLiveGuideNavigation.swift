#if os(tvOS)
import CoreGraphics
import Foundation

/// How the remote moves through Live's guide on Apple TV. The guide is one
/// focus target, so nothing here is the focus engine's: these rules decide
/// where the one box goes, and they are plain values in and out so they can
/// be tested without a screen.
///
/// A channel and what's on it are one stop, left of the now line. Every
/// later title is a stop of its own to the right. Up and Down keep the
/// moment in time, Right goes to the next title, Left comes back towards
/// what's on now, and Up from the first row leaves for the top bar.
enum TVLiveGuideNavigation {
    typealias Focus = LiveGuideCanvas.Focus

    enum Direction: Equatable, Sendable {
        case up, down, left, right
    }

    /// The guide as the rules see it.
    struct Guide: Sendable {
        /// Each channel's titles, what's on now first.
        var rows: [LiveGuideRow]
        /// Whether the Add Channel row is offered.
        var canAdd: Bool
        var now: Date

        func index(of channelID: String) -> Int? {
            rows.firstIndex { $0.id == channelID }
        }

        /// What's on a channel at a moment, as long as the guide reaches it.
        func programme(on row: LiveGuideRow, at date: Date) -> LiveProgramme? {
            row.programmes.first { $0.start <= date && date < $0.end }
        }

        /// A later title by its ID, with its row.
        func later(_ programmeID: String) -> (row: Int, index: Int)? {
            guard let at = programmeID.lastIndex(of: "@"), let row = index(of: String(programmeID[..<at])) else { return nil }
            let programmes = rows[row].programmes
            // One started a few seconds early leads its row already.
            guard let index = programmes.firstIndex(where: { $0.id == programmeID }), programmes[index].start > now,
                  index != programmes.firstIndex(where: { $0.end > now }) else {
                return nil
            }
            return (row, index)
        }
    }

    struct Step: Equatable, Sendable {
        enum Result: Equatable, Sendable {
            case focus(Focus)
            /// Up from the first row: the top bar takes over.
            case topBar
            /// Nothing that way.
            case stay
        }

        var result: Result
        /// The moment Up and Down hold on to. Nil once Left has come back to
        /// what's on now.
        var anchor: Date?
    }

    /// One press of a direction. `loops` when Down from the end goes round to
    /// the first channel.
    static func move(_ direction: Direction, from focus: Focus, anchor: Date?, loops: Bool = false, in guide: Guide) -> Step {
        let step = step(direction, from: focus, anchor: anchor, in: guide)
        guard loops, direction == .down, step.result == .stay, guide.rows.count + (guide.canAdd ? 1 : 0) > 1, let first = guide.rows.first else { return step }
        return Step(result: .focus(.channel(first.id)), anchor: nil)
    }

    private static func step(_ direction: Direction, from focus: Focus, anchor: Date?, in guide: Guide) -> Step {
        switch focus {
        case .add:
            guard direction == .up else { return Step(result: .stay, anchor: anchor) }
            if let last = guide.rows.last { return Step(result: .focus(.channel(last.id)), anchor: anchor) }
            return Step(result: .topBar, anchor: anchor)
        case .channel(let id):
            guard let row = guide.index(of: id) else { return Step(result: .stay, anchor: anchor) }
            switch direction {
            case .up, .down:
                return vertical(direction, fromRow: row, programme: nil, anchor: anchor, in: guide)
            case .right:
                // The title after what's on.
                let programmes = guide.rows[row].programmes
                guard let current = programmes.firstIndex(where: { $0.end > guide.now }),
                      programmes.indices.contains(current + 1) else { return Step(result: .stay, anchor: anchor) }
                let next = programmes[current + 1]
                return Step(result: .focus(.programme(next.id)), anchor: next.start)
            case .left:
                return Step(result: .stay, anchor: anchor)
            }
        case .programme(let id):
            guard let found = guide.later(id) else { return Step(result: .stay, anchor: anchor) }
            let programmes = guide.rows[found.row].programmes
            let programme = programmes[found.index]
            switch direction {
            case .up, .down:
                return vertical(direction, fromRow: found.row, programme: programme, anchor: anchor, in: guide)
            case .right:
                guard programmes.indices.contains(found.index + 1) else { return Step(result: .stay, anchor: anchor) }
                let next = programmes[found.index + 1]
                return Step(result: .focus(.programme(next.id)), anchor: next.start)
            case .left:
                guard found.index > 0 else { return Step(result: .focus(.channel(guide.rows[found.row].id)), anchor: nil) }
                let previous = programmes[found.index - 1]
                if previous.start <= guide.now {
                    return Step(result: .focus(.channel(guide.rows[found.row].id)), anchor: nil)
                }
                return Step(result: .focus(.programme(previous.id)), anchor: previous.start)
            }
        }
    }

    private static func vertical(_ direction: Direction, fromRow row: Int, programme: LiveProgramme?,
                                 anchor: Date?, in guide: Guide) -> Step {
        let target = row + (direction == .down ? 1 : -1)
        if target < 0 { return Step(result: .topBar, anchor: anchor) }
        if target >= guide.rows.count {
            return Step(result: guide.canAdd ? .focus(.add) : .stay, anchor: anchor)
        }
        let next = guide.rows[target]
        guard let programme else { return Step(result: .focus(.channel(next.id)), anchor: anchor) }
        // The same moment on the next channel. It is the moment Right or
        // Left last chose, for as long as the box stays on titles that hold
        // it, so going down and back up returns to the same title.
        var moment = programme.start
        if let anchor, programme.start <= anchor, anchor < programme.end { moment = anchor }
        guard let there = guide.programme(on: next, at: moment), there.start > guide.now else {
            return Step(result: .focus(.channel(next.id)), anchor: moment)
        }
        return Step(result: .focus(.programme(there.id)), anchor: moment)
    }

    /// Where the box belongs once the guide has changed under it: a title
    /// that has started is now what's on, so the box goes with it to its
    /// channel; a channel that has gone gives way to the one in its place.
    /// `preferred` is the channel to land on when there's nothing to keep.
    static func settle(_ focus: Focus?, in guide: Guide, preferred: String? = nil, fallbackRow: Int = 0) -> Focus {
        func fallback() -> Focus {
            if let preferred, guide.index(of: preferred) != nil { return .channel(preferred) }
            guard !guide.rows.isEmpty else { return .add }
            return .channel(guide.rows[min(max(0, fallbackRow), guide.rows.count - 1)].id)
        }
        switch focus {
        case nil:
            return fallback()
        case .add?:
            return guide.canAdd ? .add : fallback()
        case .channel(let id)?:
            return guide.index(of: id) == nil ? fallback() : .channel(id)
        case .programme(let id)?:
            if guide.later(id) != nil { return .programme(id) }
            if let at = id.lastIndex(of: "@"), guide.index(of: String(id[..<at])) != nil {
                return .channel(String(id[..<at]))
            }
            return fallback()
        }
    }

    /// The guide's offset with the box on `focus`, starting from `current`.
    /// A later title is brought to rest a short way past the now line when
    /// it starts under the line or too near the screen's right edge;
    /// otherwise the guide stays where it is. A channel returns to now.
    /// Rows move a whole row at a time, and only when they have to.
    static func offset(for focus: Focus, from current: CGPoint, in guide: Guide,
                       metrics: LiveGuideMetrics, viewport: CGSize) -> CGPoint {
        var target = CGPoint(x: 0, y: current.y)
        let row: Int
        switch focus {
        case .add:
            row = guide.rows.count
        case .channel(let id):
            row = guide.index(of: id) ?? 0
        case .programme(let id):
            guard let found = guide.later(id) else {
                row = 0
                break
            }
            row = found.row
            let start = metrics.distance(from: guide.now, to: guide.rows[found.row].programmes[found.index].start)
            let evening = viewport.width - metrics.pinnedWidth
            target.x = current.x
            if start - lead < current.x || start > current.x + evening - trailingRoom {
                target.x = max(0, start - lead)
            }
            // The box on a short last title is wider than what's left.
            target.x = min(target.x, max(0, metrics.timelineWidth + metrics.tinyWidth * 2 - evening))
        }
        let top = CGFloat(row) * metrics.rowHeight
        let room = viewport.height - metrics.headerHeight - metrics.rowsTopInset - metrics.rowsBottomInset
        if top < target.y {
            target.y = top
        } else if top + metrics.rowHeight > target.y + room {
            target.y = ((top + metrics.rowHeight - room) / metrics.rowHeight).rounded(.up) * metrics.rowHeight
        }
        // No further than the last row's own bottom margin.
        let rows = guide.rows.count + (guide.canAdd ? 1 : 0)
        let furthest = max(0, metrics.contentSize(rows: rows).height - viewport.height)
        target.y = min(max(0, target.y), furthest)
        if row == rows - 1, furthest > 0 { target.y = furthest + TVLiveLoop.room }
        return target
    }

    /// Whether the box is on the last row of a guide that scrolls.
    static func isAtEnd(_ focus: Focus, in guide: Guide, metrics: LiveGuideMetrics, viewport: CGSize) -> Bool {
        let rows = guide.rows.count + (guide.canAdd ? 1 : 0), row: Int? = switch focus {
        case .add: guide.rows.count
        case .channel(let id): guide.index(of: id)
        case .programme(let id): guide.later(id)?.row
        }
        return metrics.contentSize(rows: rows).height > viewport.height && row == rows - 1
    }

    /// How far past the now line a title comes to rest.
    static let lead: CGFloat = 84
    /// A title that starts within this much of the right edge is brought in.
    static let trailingRoom: CGFloat = 430
}
#endif
