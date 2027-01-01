#if os(tvOS)
import SwiftUI
import XCTest
@testable import VividTV

/// How the remote moves through Live's guide on Apple TV.
final class TVLiveGuideNavigationTests: XCTestCase {
    private typealias Navigation = TVLiveGuideNavigation
    private typealias Focus = LiveGuideCanvas.Focus

    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func programmes(_ channel: String, _ minutes: [Int], startedAgo: Int = 10) -> [LiveProgramme] {
        var time = now.addingTimeInterval(Double(-startedAgo) * 60)
        var list: [LiveProgramme] = []
        for (index, length) in minutes.enumerated() {
            let end = time.addingTimeInterval(Double(length) * 60)
            let title = LiveTitle(id: "\(channel)\(index)", kind: .movie, title: "\(channel) \(index)")
            list.append(LiveProgramme(channelID: channel, start: time, end: end, title: title, episode: nil))
            time = end
        }
        return list
    }

    /// Three channels whose titles start at different times.
    private var guide: Navigation.Guide {
        let rows = [
            LiveGuideRow(id: "a", name: "A", status: .ready, programmes: programmes("a", [60, 90, 120, 100])),
            LiveGuideRow(id: "b", name: "B", status: .ready, programmes: programmes("b", [200, 45, 200])),
            LiveGuideRow(id: "c", name: "C", status: .ready, programmes: programmes("c", [30, 30, 150, 150]))
        ]
        return Navigation.Guide(rows: rows, canAdd: true, now: now)
    }

    private func later(_ channel: String, _ index: Int) -> LiveProgramme {
        guide.rows.first { $0.id == channel }!.programmes[index]
    }

    func testRightGoesToTheNextTitleAndLeftComesBack() {
        let guide = guide
        var step = Navigation.move(.right, from: .channel("a"), anchor: nil, in: guide)
        XCTAssertEqual(step.result, .focus(.programme(later("a", 1).id)))
        XCTAssertEqual(step.anchor, later("a", 1).start)
        step = Navigation.move(.right, from: .programme(later("a", 1).id), anchor: step.anchor, in: guide)
        XCTAssertEqual(step.result, .focus(.programme(later("a", 2).id)))
        step = Navigation.move(.left, from: .programme(later("a", 2).id), anchor: step.anchor, in: guide)
        XCTAssertEqual(step.result, .focus(.programme(later("a", 1).id)))
        XCTAssertEqual(step.anchor, later("a", 1).start)
        // Left of the first later title is what's on now: one stop with its
        // channel, and the moment is let go.
        step = Navigation.move(.left, from: .programme(later("a", 1).id), anchor: step.anchor, in: guide)
        XCTAssertEqual(step.result, .focus(.channel("a")))
        XCTAssertNil(step.anchor)
        XCTAssertEqual(Navigation.move(.left, from: .channel("a"), anchor: nil, in: guide).result, .stay)
    }

    func testRightStopsAtTheEndOfTheGuide() {
        let guide = guide
        let step = Navigation.move(.right, from: .programme(later("a", 3).id), anchor: nil, in: guide)
        XCTAssertEqual(step.result, .stay)
    }

    func testDownKeepsTheMomentInTime() {
        let guide = guide
        // A's third title starts 140 minutes from now. Then, B is still on
        // its first title, which is what's on now, so the box takes B's
        // channel; C is on its third title.
        let from = later("a", 2)
        var step = Navigation.move(.down, from: .programme(from.id), anchor: from.start, in: guide)
        XCTAssertEqual(step.result, .focus(.channel("b")))
        XCTAssertEqual(step.anchor, from.start)
        // A's fourth title starts 260 minutes from now, when B is on its
        // third.
        let last = later("a", 3)
        step = Navigation.move(.down, from: .programme(last.id), anchor: last.start, in: guide)
        XCTAssertEqual(step.result, .focus(.programme(later("b", 2).id)))
        XCTAssertEqual(step.anchor, last.start)
    }

    func testDownAndUpReturnToTheSameTitle() {
        let guide = guide
        // From A's fourth title down to B's third, which started earlier.
        let from = later("a", 3)
        let down = Navigation.move(.down, from: .programme(from.id), anchor: from.start, in: guide)
        XCTAssertEqual(down.result, .focus(.programme(later("b", 2).id)))
        // Going back up uses the moment that was chosen, not B's start, or
        // the box would land on A's third title.
        XCTAssertLessThan(later("b", 2).start, from.start)
        let up = Navigation.move(.up, from: .programme(later("b", 2).id), anchor: down.anchor, in: guide)
        XCTAssertEqual(up.result, .focus(.programme(from.id)))
    }

    func testAMomentOutsideTheTitleIsLetGo() {
        let guide = guide
        // A stale moment from another title: the title's own start is used.
        let from = later("a", 3)
        let step = Navigation.move(.down, from: .programme(from.id), anchor: now.addingTimeInterval(60), in: guide)
        XCTAssertEqual(step.anchor, from.start)
    }

    func testChannelsMoveStraightUpAndDown() {
        let guide = guide
        XCTAssertEqual(Navigation.move(.down, from: .channel("a"), anchor: nil, in: guide).result, .focus(.channel("b")))
        XCTAssertEqual(Navigation.move(.up, from: .channel("c"), anchor: nil, in: guide).result, .focus(.channel("b")))
    }

    func testUpFromTheFirstRowLeavesForTheTopBar() {
        let guide = guide
        XCTAssertEqual(Navigation.move(.up, from: .channel("a"), anchor: nil, in: guide).result, .topBar)
        XCTAssertEqual(Navigation.move(.up, from: .programme(later("a", 1).id), anchor: nil, in: guide).result, .topBar)
    }

    func testDownFromTheLastRowGoesRoundToTheFirst() {
        XCTAssertEqual(Navigation.move(.down, from: .add, anchor: nil, loops: true, in: guide), .init(result: .focus(.channel("a")), anchor: nil))
        XCTAssertEqual(Navigation.move(.down, from: .channel("a"), anchor: nil, loops: true, in: guide).result, .focus(.channel("b")))
        var full = guide
        full.canAdd = false
        XCTAssertEqual(Navigation.move(.down, from: .channel("c"), anchor: nil, loops: true, in: full).result, .focus(.channel("a")))
        XCTAssertEqual(Navigation.move(.down, from: .channel("c"), anchor: nil, loops: true, in: guide).result, .focus(.add))
        XCTAssertEqual(Navigation.move(.down, from: .channel("c"), anchor: nil, in: full).result, .stay)
    }

    func testAddChannelIsTheLastRow() {
        var guide = guide
        XCTAssertEqual(Navigation.move(.down, from: .channel("c"), anchor: nil, in: guide).result, .focus(.add))
        XCTAssertEqual(Navigation.move(.down, from: .programme(later("c", 2).id), anchor: nil, in: guide).result, .focus(.add))
        XCTAssertEqual(Navigation.move(.up, from: .add, anchor: nil, in: guide).result, .focus(.channel("c")))
        XCTAssertEqual(Navigation.move(.right, from: .add, anchor: nil, in: guide).result, .stay)
        XCTAssertEqual(Navigation.move(.down, from: .add, anchor: nil, in: guide).result, .stay)
        // Full: there is no Add Channel row to go to.
        guide.canAdd = false
        XCTAssertEqual(Navigation.move(.down, from: .channel("c"), anchor: nil, in: guide).result, .stay)
        // Empty: only Add Channel, and Up leaves for the top bar.
        let empty = Navigation.Guide(rows: [], canAdd: true, now: now)
        XCTAssertEqual(Navigation.move(.up, from: .add, anchor: nil, in: empty).result, .topBar)
    }

    func testAChannelWithNothingOnIsStillAStop() {
        var guide = guide
        guide.rows[1] = LiveGuideRow(id: "b", name: "B", status: .failed, programmes: [])
        let from = later("a", 3)
        XCTAssertEqual(Navigation.move(.down, from: .programme(from.id), anchor: from.start, in: guide).result, .focus(.channel("b")))
        XCTAssertEqual(Navigation.move(.right, from: .channel("b"), anchor: nil, in: guide).result, .stay)
    }

    func testTheBoxGoesWithATitleThatStarts() {
        var guide = guide
        let next = later("a", 1)
        XCTAssertEqual(Navigation.settle(.programme(next.id), in: guide), .programme(next.id))
        // Its start arrives: it is what's on now, one stop with its channel.
        guide.now = next.start.addingTimeInterval(1)
        XCTAssertEqual(Navigation.settle(.programme(next.id), in: guide), .channel("a"))
        // A channel's own stop stays through the change.
        XCTAssertEqual(Navigation.settle(.channel("a"), in: guide), .channel("a"))
    }

    func testTheBoxLandsSomewhereWhenItsChannelGoes() {
        var guide = guide
        guide.rows.remove(at: 1)
        // The row that took its place.
        XCTAssertEqual(Navigation.settle(.channel("b"), in: guide, fallbackRow: 1), .channel("c"))
        XCTAssertEqual(Navigation.settle(.programme("b@12"), in: guide, fallbackRow: 1), .channel("c"))
        // The last row went: the one before it.
        XCTAssertEqual(Navigation.settle(.channel("z"), in: guide, fallbackRow: 2), .channel("c"))
        XCTAssertEqual(Navigation.settle(nil, in: guide, preferred: "c"), .channel("c"))
        XCTAssertEqual(Navigation.settle(nil, in: guide, preferred: "gone"), .channel("a"))
        guide.rows = []
        XCTAssertEqual(Navigation.settle(.channel("a"), in: guide), .add)
        guide = self.guide
        guide.canAdd = false
        XCTAssertEqual(Navigation.settle(.add, in: guide), .channel("a"))
    }

    func testTheGuideScrollsOnlyWhenItHasTo() {
        let guide = guide
        let metrics = LiveGuideMetrics.television
        let viewport = CGSize(width: 1860, height: 582)
        func offset(_ focus: Focus, from: CGPoint) -> CGPoint {
            Navigation.offset(for: focus, from: from, in: guide, metrics: metrics, viewport: viewport)
        }
        // A's second title starts 50 minutes away, 275 points along: in
        // view, so nothing moves.
        XCTAssertEqual(offset(.programme(later("a", 1).id), from: .zero), .zero)
        // Its third starts 770 points along, clear of the last 430 of the
        // 1,242 on screen now the rows have tiles: nothing moves either.
        XCTAssertEqual(offset(.programme(later("a", 2).id), from: .zero), .zero)
        // Its fourth starts 1,430 along, past them: it comes to rest 84 past
        // the now line.
        XCTAssertEqual(offset(.programme(later("a", 3).id), from: .zero).x, 1430 - 84)
        // Coming back, a title that starts under the line is brought out.
        XCTAssertEqual(offset(.programme(later("a", 1).id), from: CGPoint(x: 1346, y: 0)).x, 275 - 84)
        // A channel is back at now.
        XCTAssertEqual(offset(.channel("a"), from: CGPoint(x: 1346, y: 0)), .zero)
    }

    /// Started a few seconds early, a title leads its row before its listed
    /// time comes, and the box has to go with it.
    func testATitleStartedEarlyIsOnNow() {
        var guide = guide
        let next = later("a", 1)
        guide.rows[0].programmes.removeFirst()
        XCTAssertGreaterThan(next.start, guide.now)
        XCTAssertEqual(Navigation.settle(.programme(next.id), in: guide), .channel("a"))
        XCTAssertEqual(Navigation.settle(.programme(later("a", 2).id), in: guide), .programme(later("a", 2).id))
    }

    /// The very last title, seven minutes long, with room for its words.
    func testTheLastShortTitleComesIntoView() throws {
        let metrics = LiveGuideMetrics.television, viewport = CGSize(width: 1860, height: 582)
        let guide = Navigation.Guide(rows: [LiveGuideRow(id: "s", name: "S", status: .ready,
                                                         programmes: programmes("s", Array(repeating: 7, count: 240), startedAgo: 1))],
                                     canAdd: true, now: now)
        let last = try XCTUnwrap(guide.rows[0].programmes.last { metrics.distance(from: now, to: $0.start) < metrics.timelineWidth })
        let x = Navigation.offset(for: .programme(last.id), from: .zero, in: guide, metrics: metrics, viewport: viewport).x
        let start = metrics.distance(from: now, to: last.start) - x
        XCTAssertGreaterThanOrEqual(viewport.width - metrics.pinnedWidth - start, 200)
    }

    // MARK: Arrow presses against swipes

    func testAnArrowPressStepsOnceHoweverLongItIsHeld() {
        var filter = TVLiveArrowFilter()
        // A click: down, its move command as the button comes up, up.
        XCTAssertTrue(filter.pressBegan(.right, at: 10))
        XCTAssertFalse(filter.counts(.right, at: 10.01))
        filter.pressEnded(.right, at: 10.01)
        // Held for two seconds: the command comes at the end, and is still
        // only the press's echo.
        XCTAssertTrue(filter.pressBegan(.right, at: 11))
        XCTAssertFalse(filter.counts(.right, at: 13))
        filter.pressEnded(.right, at: 13)
        // The command a moment after the release is the press's too.
        XCTAssertTrue(filter.pressBegan(.down, at: 14))
        filter.pressEnded(.down, at: 14.1)
        XCTAssertFalse(filter.counts(.down, at: 14.3))
    }

    func testASwipeStepsForEveryMoveItSends() {
        var filter = TVLiveArrowFilter()
        XCTAssertTrue(filter.counts(.right, at: 1))
        XCTAssertTrue(filter.counts(.right, at: 1.1))
        XCTAssertTrue(filter.counts(.up, at: 1.2))
        // A click, then a swipe the same way straight after it.
        XCTAssertTrue(filter.pressBegan(.right, at: 2))
        XCTAssertFalse(filter.counts(.right, at: 2.05))
        filter.pressEnded(.right, at: 2.05)
        XCTAssertTrue(filter.counts(.right, at: 2.2))
        // Another arrow's press doesn't swallow this direction's swipe.
        XCTAssertTrue(filter.pressBegan(.down, at: 3))
        XCTAssertTrue(filter.counts(.left, at: 3.01))
    }

    func testAPressWhoseCommandNeverCameIsForgotten() {
        var filter = TVLiveArrowFilter()
        // Up from the first row hands the remote to the top bar, which
        // hears the press's move command instead.
        XCTAssertTrue(filter.pressBegan(.up, at: 5))
        filter.pressEnded(.up, at: 5.1)
        // Back in the guide later, a swipe up counts.
        XCTAssertTrue(filter.counts(.up, at: 5.1 + TVLiveArrowFilter.grace + 0.01))
        // While the arrow is still down, its command is waited for.
        XCTAssertTrue(filter.pressBegan(.left, at: 20))
        XCTAssertFalse(filter.counts(.left, at: 25))
    }

    func testAMoveCommandHeardBeforeItsPressCountsOnce() {
        var filter = TVLiveArrowFilter()
        // The command arrived first, for a button that went down at 30.
        XCTAssertTrue(filter.counts(.right, at: 30.02))
        XCTAssertFalse(filter.pressBegan(.right, at: 30))
        filter.pressEnded(.right, at: 30.1)
        // The next press is its own.
        XCTAssertTrue(filter.pressBegan(.right, at: 31))
        XCTAssertFalse(filter.counts(.right, at: 31.2))
    }

    func testRowsScrollAWholeRowAtATime() {
        let rows = (0..<10).map { LiveGuideRow(id: "r\($0)", name: "R", status: .ready, programmes: programmes("r\($0)", [120, 120])) }
        let guide = Navigation.Guide(rows: rows, canAdd: false, now: now)
        let metrics = LiveGuideMetrics.television
        let viewport = CGSize(width: 1860, height: 582)
        func offset(_ row: Int, from y: CGFloat) -> CGFloat {
            Navigation.offset(for: .channel("r\(row)"), from: CGPoint(x: 0, y: y), in: guide, metrics: metrics, viewport: viewport).y
        }
        // Five rows fit in the 487 points under the header.
        XCTAssertEqual(offset(4, from: 0), 0)
        XCTAssertEqual(offset(5, from: 0), 84)
        XCTAssertEqual(offset(7, from: 84), 3 * 84)
        // The last row stops at the guide's own end, 353 points down, with
        // its bottom margin showing, and a little further for the words under it.
        XCTAssertEqual(offset(9, from: 84), 353 + TVLiveLoop.room)
        XCTAssertEqual(offset(6, from: 353), 353)
        // Going up, the row comes to the top.
        XCTAssertEqual(offset(2, from: 353), 2 * 84)
    }
}
#endif
