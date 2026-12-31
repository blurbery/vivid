#if os(tvOS)
import XCTest
@testable import VividTV

/// The sidebar's glass at each moment of opening, against the approved
/// design's own numbers.
@MainActor
final class TVLiveSidebarLayoutTests: XCTestCase {
    func testClosedItIsTheGrabberCentredOnTheGuidesRows() {
        XCTAssertEqual(TVLiveSidebarLayout.guideTop, TVLiveModel.canvasFrame.minY)
        let grabber = TVLiveSidebarLayout.grabber
        XCTAssertEqual(grabber, CGRect(x: 24, y: 790, width: 8, height: 72))
        let closed = TVLiveSidebarLayout(progress: 0)
        XCTAssertEqual(closed.glass, grabber)
        XCTAssertEqual(closed.radius, 4)
        XCTAssertEqual(closed.glassOpacity, 0)
        XCTAssertEqual(closed.shadowOpacity, 0)
        XCTAssertEqual(closed.contentOpacity, 0)
        XCTAssertEqual(closed.grabberFrame, grabber)
        XCTAssertEqual(closed.grabberOpacity, 1)
    }

    func testOpenItIsThePanelWithTheGrabberGone() {
        let open = TVLiveSidebarLayout(progress: 1)
        XCTAssertEqual(open.glass, CGRect(x: 40, y: 40, width: 480, height: 1000))
        XCTAssertEqual(open.radius, 44)
        XCTAssertEqual(open.glassOpacity, 1)
        XCTAssertEqual(open.shadowOpacity, 1)
        XCTAssertEqual(open.contentOpacity, 1)
        XCTAssertEqual(open.contentShift, 0)
        XCTAssertEqual(open.grabberOpacity, 0)
    }

    /// It's a tall pill well before it is wide, which is what makes it read
    /// as opening out of the grabber and not sliding in.
    func testTheHeightRunsAheadOfTheWidth() {
        let part = TVLiveSidebarLayout(progress: 0.62)
        XCTAssertEqual(part.glass.height, 1000, accuracy: 0.001)
        XCTAssertEqual(part.glass.minY, 40, accuracy: 0.001)
        XCTAssertEqual(part.glass.width, 8 + 472 * 0.62, accuracy: 0.001)
        let early = TVLiveSidebarLayout(progress: 0.2)
        XCTAssertGreaterThan(early.glass.height / 1000, early.glass.width / 480)
        // Its corners grow from the grabber's to the panel's, and are never
        // more than half its width.
        XCTAssertEqual(early.radius, 4 + 40 * 0.32, accuracy: 0.001)
        XCTAssertEqual(TVLiveSidebarLayout(progress: 0.7).radius, 44, accuracy: 0.001)
    }

    func testWhatIsInsideIsRevealedLateAndTheGrabberMeltsIntoTheGlass() {
        XCTAssertEqual(TVLiveSidebarLayout(progress: 0.42).contentOpacity, 0)
        XCTAssertEqual(TVLiveSidebarLayout(progress: 0.9).contentOpacity, 1)
        XCTAssertEqual(TVLiveSidebarLayout(progress: 0.66).contentOpacity, 0.5, accuracy: 0.001)
        XCTAssertEqual(TVLiveSidebarLayout(progress: 0.5).grabberOpacity, 1)
        XCTAssertEqual(TVLiveSidebarLayout(progress: 0.75).grabberOpacity, 0.5, accuracy: 0.001)
        XCTAssertEqual(TVLiveSidebarLayout(progress: 0.95).grabberOpacity, 0)
        // It stays on the glass's leading edge the whole way.
        for progress in stride(from: 0.0, through: 1.0, by: 0.1) {
            let layout = TVLiveSidebarLayout(progress: progress)
            XCTAssertLessThanOrEqual(layout.grabberFrame.maxX, layout.glass.maxX + 0.001)
            XCTAssertGreaterThanOrEqual(layout.grabberFrame.maxX, layout.glass.maxX - 10.001)
        }
    }

    /// The shell can draw the page a little off the screen's top. The grabber
    /// goes with the guide's rows; the open panel keeps the screen's margins.
    func testThePanelKeepsItsMarginsFromTheScreen() {
        let open = TVLiveSidebarLayout(progress: 1, pageTop: -30)
        XCTAssertEqual(open.glass, CGRect(x: 40, y: 70, width: 480, height: 1000))
        let closed = TVLiveSidebarLayout(progress: 0, pageTop: -30)
        XCTAssertEqual(closed.glass, TVLiveSidebarLayout.grabber)
        XCTAssertEqual(closed.grabberFrame, TVLiveSidebarLayout.grabber)
    }

    /// The spring passes fully open by a hair on the way: nothing breaks.
    func testPastOpenAndBeforeClosedAreWhole() {
        let past = TVLiveSidebarLayout(progress: 1.003)
        XCTAssertEqual(past.glass.width, 480 + 472 * 0.003, accuracy: 0.001)
        XCTAssertEqual(past.glass.height, 1000, accuracy: 0.001)
        XCTAssertEqual(past.contentShift, 0)
        XCTAssertEqual(TVLiveSidebarLayout(progress: -0.01), TVLiveSidebarLayout(progress: 0))
    }
}
#endif
