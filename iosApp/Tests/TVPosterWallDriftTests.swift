import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The Who's watching wall places its columns by the clock. A drift that
/// was set going once stopped for good at the first shuffle of posters.
final class TVPosterWallDriftTests: XCTestCase {
    private let loop: CGFloat = 1_000

    private func offset(_ elapsed: TimeInterval, column: Int, reduceMotion: Bool = false) -> CGFloat {
        TVPosterWallDrift.offset(elapsed: elapsed, column: column, loop: loop, reduceMotion: reduceMotion)
    }

    func testColumnsStartWhereTheOldDriftDid() {
        XCTAssertEqual(offset(0, column: 0), 0)
        XCTAssertEqual(offset(0, column: 1), -loop)
        XCTAssertEqual(offset(0, column: 2), 0)
        XCTAssertEqual(offset(0, column: 3), -loop)
    }

    func testEvenColumnsRiseAndOddColumnsFall() {
        XCTAssertLessThan(offset(10, column: 0), offset(5, column: 0))
        XCTAssertLessThan(offset(10, column: 8), offset(5, column: 8))
        XCTAssertGreaterThan(offset(10, column: 1), offset(5, column: 1))
        XCTAssertGreaterThan(offset(10, column: 7), offset(5, column: 7))
    }

    func testEvenColumnsTake95SecondsAndOddColumns120() {
        XCTAssertEqual(TVPosterWallDrift.period(column: 0), 95)
        XCTAssertEqual(TVPosterWallDrift.period(column: 1), 120)
        XCTAssertEqual(offset(47.5, column: 0), -loop / 2, accuracy: 0.001)
        XCTAssertEqual(offset(60, column: 1), -loop / 2, accuracy: 0.001)
        XCTAssertEqual(offset(19, column: 4), -loop / 5, accuracy: 0.001)
        XCTAssertEqual(offset(30, column: 5), -loop * 3 / 4, accuracy: 0.001)
    }

    func testAColumnWrapsToItsStartAfterAFullLoop() {
        XCTAssertEqual(offset(94.999, column: 0), -loop, accuracy: 0.02)
        XCTAssertEqual(offset(95, column: 0), 0, accuracy: 0.001)
        XCTAssertEqual(offset(95 * 3 + 19, column: 0), offset(19, column: 0), accuracy: 0.001)
        XCTAssertEqual(offset(119.999, column: 1), 0, accuracy: 0.02)
        XCTAssertEqual(offset(120, column: 1), -loop, accuracy: 0.001)
        XCTAssertEqual(offset(120 * 3 + 30, column: 1), offset(30, column: 1), accuracy: 0.001)
    }

    func testAColumnNeverLeavesItsLoop() {
        for column in 0..<9 {
            for elapsed in stride(from: 0.0, through: 400, by: 0.37) {
                let offset = offset(elapsed, column: column)
                XCTAssertLessThanOrEqual(offset, 0)
                XCTAssertGreaterThanOrEqual(offset, -loop)
            }
        }
    }

    func testDriftAdvancesWithContinuousTimeBetweenRedraws() {
        let start = ContinuousClock.now
        let first = TVPosterWallDrift.elapsed(since: start, at: start + .seconds(12))
        let next = TVPosterWallDrift.elapsed(since: start, at: start + .milliseconds(12_500))
        XCTAssertEqual(first, 12)
        XCTAssertEqual(next, 12.5)
        XCTAssertLessThan(offset(next, column: 0), offset(first, column: 0))
        XCTAssertGreaterThan(offset(next, column: 1), offset(first, column: 1))
    }

    func testReduceMotionHoldsTheStartingPlaces() {
        for elapsed in [0, 12.5, 95, 400] {
            XCTAssertEqual(offset(elapsed, column: 0, reduceMotion: true), 0)
            XCTAssertEqual(offset(elapsed, column: 1, reduceMotion: true), -loop)
        }
    }
}
