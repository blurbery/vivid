// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
#if os(tvOS)
import UIKit
import XCTest
@testable import VividTV

/// While the film is paused, only a clear sideways swipe on the clickpad
/// starts choosing a time. Drags are replayed 60 samples a second, in the
/// points `UIPanGestureRecognizer` reports, where the clickpad is about 1,000
/// across.
final class TVPausedSwipeTests: XCTestCase {
    private typealias Sample = TVPausedSwipeRule.Sample

    /// Whether the rule fires at any moment of a drag that is at `position`
    /// after each fraction of `seconds`.
    private func starts(seconds: Double, _ position: (Double) -> (x: Double, y: Double)) -> Bool {
        let count = max(1, Int(seconds * 60))
        var path: [Sample] = []
        for index in 0...count {
            let done = Double(index) / Double(count)
            let place = position(done)
            path.append(Sample(x: place.x, y: place.y, time: 50 + done * seconds))
            if TVPausedSwipeRule.isClearSwipe(path) { return true }
        }
        return false
    }

    private func startsStraight(_ x: Double, _ y: Double, seconds: Double = 0.3) -> Bool {
        starts(seconds: seconds) { (x * $0, y * $0) }
    }

    // MARK: Swipes that start

    func testASidewaysSwipeStartsEitherWay() {
        for direction in [-1.0, 1.0] {
            XCTAssertTrue(startsStraight(direction * 600, 0))
            XCTAssertTrue(startsStraight(direction * 600, 0, seconds: 0.05), "A flick")
            XCTAssertTrue(startsStraight(direction * 600, 0, seconds: 1.5), "An unhurried drag")
            XCTAssertTrue(startsStraight(direction * 600, 200), "A little downhill")
            XCTAssertTrue(startsStraight(direction * 600, -200), "A little uphill")
        }
    }

    /// A thumb swings from its joint, so a natural swipe is a shallow arc.
    func testAThumbsArcStarts() {
        let radius = 1_800.0
        XCTAssertTrue(starts(seconds: 0.3) { done in
            let angle = (done - 0.5) * 0.4
            return (radius * (sin(angle) + sin(0.2)), radius * (cos(0.2) - cos(angle)))
        })
    }

    /// The thumb may have rested or wandered first.
    func testASwipeAfterARestStarts() {
        XCTAssertTrue(starts(seconds: 4) { done in
            done < 0.9 ? (done * 20, -done * 20) : (18 + (done - 0.9) * 6_000, -18)
        })
    }

    // MARK: Everything else

    func testShortMovementDoesNotStart() {
        XCTAssertFalse(startsStraight(12, 3), "Click jitter")
        XCTAssertFalse(startsStraight(120, 0), "A click with a sliding thumb")
        XCTAssertFalse(startsStraight(290, 0), "Not yet a swipe")
    }

    func testARestingThumbThatDriftsDoesNotStart() {
        XCTAssertFalse(startsStraight(500, 0, seconds: 10))
        XCTAssertFalse(starts(seconds: 10) { (8 * sin($0 * 90), 8 * cos($0 * 70)) })
    }

    func testASwipeTowardsTheCirclesDoesNotStart() {
        for sideways in [0.0, 100, 250, 400] {
            XCTAssertFalse(startsStraight(sideways, -600))
            XCTAssertFalse(startsStraight(-sideways, -600))
        }
        XCTAssertFalse(startsStraight(500, -500), "A diagonal")
        XCTAssertFalse(starts(seconds: 0.4) { done in
            (250 * done * done, -600 * done)
        }, "Up, veering off at the end")
    }

    func testCirclingTheRingDoesNotStartFromAnywhereAtAnySpeed() {
        let radius = 450.0
        for degrees in stride(from: 0.0, to: 360, by: 5) {
            for way in [-1.0, 1.0] {
                for secondsPerTurn in [0.4, 0.8, 1.5, 3] {
                    let from = degrees * .pi / 180
                    XCTAssertFalse(starts(seconds: secondsPerTurn * 2) { done in
                        let angle = from + way * done * 4 * .pi
                        return (radius * (cos(angle) - cos(from)), radius * (sin(angle) - sin(from)))
                    }, "From \(degrees) degrees, \(secondsPerTurn) s a turn")
                }
            }
        }
    }

    func testNoMovementDoesNotStart() {
        XCTAssertFalse(TVPausedSwipeRule.isClearSwipe([]))
        XCTAssertFalse(TVPausedSwipeRule.isClearSwipe([Sample(x: 900, y: 0, time: 1)]))
    }

    // MARK: Following the finger

    /// A pan the test moves by hand.
    private final class FakePan: UIPanGestureRecognizer {
        var stage = UIGestureRecognizer.State.possible
        var x: CGFloat = 0
        override var state: UIGestureRecognizer.State {
            get { stage }
            set { stage = newValue }
        }
        override func translation(in view: UIView?) -> CGPoint { CGPoint(x: x, y: 0) }
    }

    /// What the observer reports for a drag through these stages.
    @MainActor
    private func reports(_ stages: [(UIGestureRecognizer.State, CGFloat)], opensInTime: Bool = true) -> [String] {
        var heard: [String] = []
        let observer = TVPausedSwipeObserverView()
        observer.settings = TVPausedSwipeObserver(
            isActive: true, isFollowing: opensInTime,
            onSwipe: { heard.append("swipe"); return true },
            onSwipeMoved: { heard.append("moved \(Int($0))") },
            onSwipeEnded: { heard.append("ended") }
        )
        let pan = FakePan()
        for (stage, x) in stages {
            pan.stage = stage
            pan.x = x
            observer.panned(pan)
        }
        return heard
    }

    @MainActor
    func testASwipeLongEnoughOnlyAsTheFingerLiftsStarts() {
        XCTAssertEqual(reports([(.began, 0), (.changed, 200), (.ended, 420)]), ["swipe", "ended"])
    }

    /// SwiftUI hasn't opened the selection by the time the finger lifts.
    @MainActor
    func testAQuickSwipeKeepsTheMovementAfterItWasRecognised() {
        XCTAssertEqual(
            reports([(.began, 0), (.changed, 320), (.changed, 400), (.ended, 450)], opensInTime: false),
            ["swipe", "moved 130", "ended"]
        )
        XCTAssertEqual(reports([(.began, 0), (.changed, 320), (.ended, 320)], opensInTime: false), ["swipe", "ended"])
        XCTAssertEqual(reports([(.began, 0), (.changed, 320), (.cancelled, 450)], opensInTime: false), ["swipe", "ended"])
    }

    @MainActor
    func testACancelledDragNeitherStartsNorMoves() {
        XCTAssertEqual(reports([(.began, 0), (.changed, 200), (.cancelled, 420)]), [])
        XCTAssertEqual(reports([(.began, 0), (.changed, 320), (.cancelled, 600)]), ["swipe", "ended"])
    }

    @MainActor
    func testTheSwipeThatStartsGoesOnToMove() {
        XCTAssertEqual(
            reports([(.began, 0), (.changed, 320), (.changed, 400), (.ended, 450)]),
            ["swipe", "moved 80", "moved 50", "ended"]
        )
    }
}
#endif
