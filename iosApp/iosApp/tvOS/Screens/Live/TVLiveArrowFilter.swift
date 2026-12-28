#if os(tvOS)
import Foundation
import SwiftUI

/// Tells an arrow press's own move command from a swipe's, so each counts
/// once.
///
/// The guide steps the moment an arrow goes down and repeats while it is
/// held, which it reads from the press itself. SwiftUI also sends one move
/// command for every arrow press, when the button comes up, so that command
/// is the press's echo and has to be dropped. A swipe on the clickpad sends
/// move commands with no press behind them, and those are the only word of
/// it, so they step.
struct TVLiveArrowFilter {
    /// How long after its arrow comes up a press's move command is still
    /// expected. Past that it never came, and the next move is a swipe.
    static let grace: TimeInterval = 0.6

    private struct Arrow {
        /// Presses whose move command hasn't turned up yet.
        var owed = 0
        var down = 0
        var lastRelease: TimeInterval = -.infinity
        /// The last move counted with no press behind it.
        var loneMove: TimeInterval = -.infinity
    }

    private var arrows: [MoveCommandDirection: Arrow] = [:]

    /// An arrow went down at `time`, the button's own time. Returns whether
    /// to step now. A press whose move command was somehow heard first has
    /// stepped already, so it doesn't step again.
    mutating func pressBegan(_ direction: MoveCommandDirection, at time: TimeInterval) -> Bool {
        var arrow = settled(direction, at: time)
        defer { arrows[direction] = arrow }
        arrow.down += 1
        if arrow.loneMove >= time {
            arrow.loneMove = -.infinity
            return false
        }
        arrow.owed += 1
        return true
    }

    mutating func pressEnded(_ direction: MoveCommandDirection, at time: TimeInterval) {
        guard var arrow = arrows[direction], arrow.down > 0 else { return }
        arrow.down -= 1
        arrow.lastRelease = time
        arrows[direction] = arrow
    }

    /// Whether a move command heard at `time` should step: true for a
    /// swipe's, false for the echo of an arrow press.
    mutating func counts(_ direction: MoveCommandDirection, at time: TimeInterval) -> Bool {
        var arrow = settled(direction, at: time)
        defer { arrows[direction] = arrow }
        guard arrow.owed > 0 else {
            arrow.loneMove = time
            return true
        }
        arrow.owed -= 1
        return false
    }

    /// The arrow's state with any press forgotten whose move command is
    /// long overdue.
    private func settled(_ direction: MoveCommandDirection, at time: TimeInterval) -> Arrow {
        var arrow = arrows[direction] ?? Arrow()
        if arrow.down == 0, arrow.owed > 0, time - arrow.lastRelease > Self.grace { arrow.owed = 0 }
        return arrow
    }
}
#endif
