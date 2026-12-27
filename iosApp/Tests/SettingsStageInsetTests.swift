#if os(iOS)
import XCTest
@testable import Vivid

/// The previews at the top of Settings pages take the top safe area off the
/// padding of the page they measure it on. Opening a title link over Settings
/// froze Vivid when rounding made two readings take turns.
final class SettingsStageInsetTests: XCTestCase {
    func testReadingsThatOnlyDifferByRoundingSettle() {
        // The two readings logged during the freeze, as Settings slid away.
        let readings: [CGFloat] = [78.33333333333333, 78.33333333333327]
        XCTAssertNotEqual(readings[0], readings[1])
        var inset = SettingsStageInset.settled(116, reading: readings[0])
        XCTAssertEqual(inset, readings[0], "a real change is followed")
        for turn in 1...6 {
            let next = SettingsStageInset.settled(inset, reading: readings[turn % 2])
            XCTAssertEqual(next, inset, "turn \(turn) lays the page out again")
            inset = next
        }
    }

    func testEveryChangeSomeoneCouldSeeIsFollowed() {
        // A third of a point is one pixel on the sharpest iPhone.
        for reading in [CGFloat(0), 59, 115.67, 116.33, 170] {
            XCTAssertEqual(SettingsStageInset.settled(116, reading: reading), reading)
        }
    }
}
#endif
