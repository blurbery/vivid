import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// What the guide in the live player says of time, which every device shares.
@MainActor
final class LivePlayerGuideListTests: XCTestCase {
    func testHowFarAndHowLongLeft() {
        let start = Date(timeIntervalSince1970: 1_798_747_200), times = LivePlayerGuideList.Times(start: start, end: start.addingTimeInterval(3_600), next: nil)
        XCTAssertEqual(times.part(at: start.addingTimeInterval(900)), 0.25)
        XCTAssertEqual(times.part(at: start.addingTimeInterval(9_000)), 1)
        XCTAssertEqual(times.part(at: start.addingTimeInterval(-60)), 0)
        XCTAssertEqual(times.left(at: start.addingTimeInterval(900)), LiveGuideText.left(minutes: 45))
        XCTAssertEqual(times.left(at: start.addingTimeInterval(9_000)), LiveGuideText.left(minutes: 0))
    }
}
