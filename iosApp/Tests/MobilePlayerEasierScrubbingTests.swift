// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
#if os(iOS)
import XCTest
@testable import Vivid

/// The progress bar's larger touch area, and the double-tap skip's running
/// total.
@MainActor
final class MobilePlayerEasierScrubbingTests: XCTestCase {
    private typealias SkipBadge = MobilePlayerGestureLayer.SkipBadge

    // MARK: Touch area

    func testTheAreaFillsTheGapsAroundTheBar() {
        XCTAssertEqual(MobileTimelineTouch(isDeck: false).height, 42)
        // The round buttons end 10 points above the bar.
        XCTAssertEqual(MobileTimelineTouch(isDeck: false).above, 10)
        XCTAssertEqual(MobileTimelineTouch(isDeck: true).height, 44)
    }

    func testATouchOnTheBarScrubsAsItLands() {
        for touch in [MobileTimelineTouch(isDeck: false), MobileTimelineTouch(isDeck: true)] {
            for y in [touch.above, touch.above + 10, touch.above + 20] {
                XCTAssertTrue(touch.startsScrub(startY: y, translation: .zero))
            }
        }
    }

    func testATapInTheAddedAreaNeverScrubs() {
        for touch in [MobileTimelineTouch(isDeck: false), MobileTimelineTouch(isDeck: true)] {
            for y in [0, touch.above - 1, touch.above + 21, touch.height] {
                XCTAssertFalse(touch.startsScrub(startY: y, translation: .zero))
                XCTAssertFalse(touch.startsScrub(startY: y, translation: CGSize(width: 9, height: 0)))
                XCTAssertFalse(touch.startsScrub(startY: y, translation: CGSize(width: 12, height: -30)))
            }
        }
    }

    func testASidewaysDragInTheAddedAreaScrubs() {
        let touch = MobileTimelineTouch(isDeck: false)
        for y in [CGFloat(0), touch.height] {
            XCTAssertTrue(touch.startsScrub(startY: y, translation: CGSize(width: 10, height: 3)))
            XCTAssertTrue(touch.startsScrub(startY: y, translation: CGSize(width: -10, height: 3)))
        }
    }

    // MARK: Interrupted drag

    func testAnInterruptedDragEndsTheScrubWithoutSeeking() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        model.beginScrub(fraction: 0.75)
        model.updateScrub(fraction: 0.5)

        model.abandonTimelineDrag()

        XCTAssertFalse(model.isScrubbing)
        XCTAssertEqual(model.currentTime, 1_200)
        XCTAssertEqual(model.scrubPreviewTime, 1_200)
        XCTAssertNil(model.seekTargetTime)
    }

    func testAnInterruptedDragLeavesAWaitingSkipAlone() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        model.skipForward(10, revealingControls: false)

        model.abandonTimelineDrag()

        XCTAssertNotNil(model.skipDebounceTask)
        XCTAssertTrue(model.isScrubbing)
        XCTAssertEqual(model.scrubPreviewTime, 1_210)
    }

    /// The drag used to move the waiting skip's target, and the skip then
    /// landed there even though the drag was interrupted.
    func testADragStartedWhileASkipWaitsDropsTheSkip() async throws {
        let model = try PlayerPolishFixture.make(in: self).model
        model.skipForward(10, revealingControls: false)

        model.dragTimeline(to: 0.75)
        XCTAssertNil(model.skipDebounceTask)
        XCTAssertTrue(model.isTimelineScrubbing)
        model.abandonTimelineDrag()

        try await Task.sleep(nanoseconds: model.skipDebounceNanos * 2)
        XCTAssertFalse(model.isScrubbing)
        XCTAssertEqual(model.currentTime, 1_200)
        XCTAssertNil(model.seekTargetTime)
    }

    func testAnInterruptionAfterAReleaseKeepsItsSeek() throws {
        let model = try PlayerPolishFixture.make(in: self).model
        model.beginScrub(fraction: 0.25)
        model.endScrub()

        model.abandonTimelineDrag()

        XCTAssertEqual(model.currentTime, 900)
        XCTAssertEqual(model.seekTargetTime, 900)
    }

    // MARK: Skip badge

    func testRepeatedSkipsAddUp() {
        let first = SkipBadge(forward: true, movedBy: 10, after: nil)
        let second = SkipBadge(forward: true, movedBy: 10, after: first)
        let third = SkipBadge(forward: true, movedBy: 10, after: second)
        XCTAssertEqual([first, second, third].map(\.seconds), [10, 20, 30])
        // The numbered symbol would contradict the total.
        XCTAssertEqual([first, second, third].map(\.symbol), ["goforward.10", "goforward", "goforward"])
    }

    func testAChangeOfDirectionOrAFadedBadgeStartsAgainAtTen() {
        let forward = SkipBadge(forward: true, movedBy: 10, after: SkipBadge(forward: true, movedBy: 10, after: nil))
        let back = SkipBadge(forward: false, movedBy: -10, after: forward)
        XCTAssertEqual(back.seconds, 10)
        XCTAssertEqual(back.symbol, "gobackward.10")
        XCTAssertEqual(SkipBadge(forward: true, movedBy: 10, after: nil).seconds, 10)
    }

    func testASkipWithNowhereToGoRepeatsTheTotal() {
        // From 0:15: back 10 seconds, back the last 5, then pressed against
        // the start while playback moves on between the taps.
        let first = SkipBadge(forward: false, movedBy: -10, after: nil)
        let second = SkipBadge(forward: false, movedBy: -5, after: first)
        let third = SkipBadge(forward: false, movedBy: -0.5, after: second)
        let fourth = SkipBadge(forward: false, movedBy: 0, after: third)
        XCTAssertEqual([first, second, third, fourth].map(\.seconds), [10, 20, 20, 20])
        // Each still restarts the fade and the haptic.
        XCTAssertNotEqual(third.token, fourth.token)
    }

    func testASkipAtTheVeryStartStillSaysTen() {
        XCTAssertEqual(SkipBadge(forward: false, movedBy: 0, after: nil).seconds, 10)
    }
}
#endif
