#if os(tvOS)
import Foundation
import SwiftUI
import UIKit

/// Tells a deliberate sideways swipe from everything else a thumb does on the
/// clickpad while the film is paused.
enum TVPausedSwipeRule {
    /// Where the drag has got to, in points from where it began.
    struct Sample: Equatable {
        let x: CGFloat
        let y: CGFloat
        let time: TimeInterval
    }

    /// How far a swipe goes before it counts, about a third of the clickpad.
    /// A click only jitters the thumb a few points.
    static let distance: CGFloat = 300
    /// It must cover that within this time, so a resting thumb that drifts
    /// never adds up to a swipe.
    static let longest: TimeInterval = 1
    /// Sideways movement must be at least this many times the vertical.
    static let sidewaysRatio: CGFloat = 2
    /// How far a swipe may bend over the distance, in degrees. A thumb pivots
    /// in a wide arc of about 6; a circle on the ring bends more than twice
    /// that, wherever on the ring it starts.
    static let largestBend: Double = 10

    /// Whether the latest stretch of `path` is a clear sideways swipe. Only
    /// the last `distance` counts, so how the drag began doesn't matter.
    static func isClearSwipe(_ path: [Sample]) -> Bool {
        guard let end = path.last,
              let startIndex = path.lastIndex(where: { gap($0, end) >= distance }) else { return false }
        let start = path[startIndex]
        guard end.time - start.time <= longest,
              abs(end.x - start.x) >= sidewaysRatio * abs(end.y - start.y) else { return false }

        // The direction it set off in against the one it arrived in.
        let stretch = path[startIndex...]
        guard let early = stretch.first(where: { gap($0, start) >= distance / 3 }),
              let late = stretch.last(where: { gap($0, end) >= distance / 3 }) else { return false }
        return bend(from: heading(start, early), to: heading(late, end)) <= largestBend
    }

    private static func gap(_ a: Sample, _ b: Sample) -> CGFloat {
        hypot(b.x - a.x, b.y - a.y)
    }

    private static func heading(_ a: Sample, _ b: Sample) -> Double {
        atan2(Double(b.y - a.y), Double(b.x - a.x)) * 180 / .pi
    }

    private static func bend(from a: Double, to b: Double) -> Double {
        let turn = abs(b - a)
        return min(turn, 360 - turn)
    }
}

/// Watches for a clear sideways swipe while the paused timeline has focus, and
/// then follows the same finger until it lifts, so one swipe both opens the
/// time selection and moves it.
///
/// Separate from `TVSwipeObserver`, which only begins once a selection is
/// open and so never picks up the drag that opened it.
struct TVPausedSwipeObserver: UIViewRepresentable {
    /// Whether a swipe may start a selection.
    var isActive: Bool
    /// Whether the selection it started is open for the swipe to move.
    var isFollowing: Bool
    /// A clear swipe. Returns whether it started a selection.
    var onSwipe: () -> Bool = { false }
    /// Sideways movement in points since the last report, after `onSwipe`.
    var onSwipeMoved: (CGFloat) -> Void = { _ in }
    /// The finger that started a selection has lifted.
    var onSwipeEnded: () -> Void = {}

    func makeUIView(context: Context) -> TVPausedSwipeObserverView {
        let observer = TVPausedSwipeObserverView()
        observer.settings = self
        return observer
    }

    func updateUIView(_ uiView: TVPausedSwipeObserverView, context: Context) {
        uiView.settings = self
    }
}

final class TVPausedSwipeObserverView: TVWindowRemoteObserverView {
    var settings = TVPausedSwipeObserver(isActive: false, isFollowing: false)
    override var isActive: Bool { settings.isActive }

    private enum Drag {
        /// Still being judged.
        case watching([TVPausedSwipeRule.Sample])
        /// Started a selection. `reportedX` is where it had got to at the
        /// last report, and `hasOpened` is set once SwiftUI has opened it.
        case started(reportedX: CGFloat, hasOpened: Bool)
        /// Not a swipe, whatever it does next, until the finger lifts.
        case ignored
    }

    private var drag = Drag.ignored

    override func buildRecognizers() -> [UIGestureRecognizer] {
        // Clickpad touches only, and alongside everything else, as
        // `TVSwipeObserver` does: SwiftUI still gets Up and every click.
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        pan.allowedPressTypes = []
        pan.cancelsTouchesInView = false
        pan.delegate = self
        return [pan]
    }

    @objc func panned(_ pan: UIPanGestureRecognizer) {
        let translation = pan.translation(in: hostWindow)
        switch pan.state {
        case .began:
            drag = .watching([])
            follow(to: translation)
        case .changed:
            follow(to: translation)
        case .ended:
            // A quick swipe may only be long enough as the finger lifts.
            follow(to: translation)
            // The finger can lift before SwiftUI has opened the selection, and
            // there's no later report to carry the rest of its movement.
            if case .started(let reportedX, false) = drag, translation.x != reportedX {
                settings.onSwipeMoved(translation.x - reportedX)
            }
            finish()
        case .cancelled, .failed:
            finish()
        default:
            break
        }
    }

    private func finish() {
        if case .started = drag { settings.onSwipeEnded() }
        drag = .ignored
    }

    private func follow(to translation: CGPoint) {
        switch drag {
        case .watching(var path):
            // Playing again, a click or a move off the timeline ends it.
            guard isActive else {
                drag = .ignored
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            path.removeAll { now - $0.time > TVPausedSwipeRule.longest }
            path.append(.init(x: translation.x, y: translation.y, time: now))
            guard TVPausedSwipeRule.isClearSwipe(path) else {
                drag = .watching(path)
                return
            }
            drag = settings.onSwipe() ? .started(reportedX: translation.x, hasOpened: false) : .ignored
        case .started(let reportedX, let hasOpened):
            guard settings.isFollowing else {
                // Until SwiftUI has opened the selection, movement waits for
                // the next report: opening it resets whether the time has
                // moved. Once it has closed again, movement is dropped.
                if hasOpened { drag = .started(reportedX: translation.x, hasOpened: true) }
                return
            }
            drag = .started(reportedX: translation.x, hasOpened: true)
            settings.onSwipeMoved(translation.x - reportedX)
        case .ignored:
            break
        }
    }
}
#endif
