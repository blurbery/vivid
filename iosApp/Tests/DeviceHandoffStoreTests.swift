import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

final class DeviceHandoffStoreTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000)

    func testUnreadableSlotsRecoverOnlyAfterTheGracePeriod() throws {
        for payload in [nil, Data("truncated".utf8)] {
            XCTAssertThrowsError(try DeviceHandoffStore.decode(payload, modified: nil, now: now))
            XCTAssertThrowsError(try DeviceHandoffStore.decode(payload, modified: now.addingTimeInterval(-180), now: now))
            XCTAssertNil(try DeviceHandoffStore.decode(payload, modified: now.addingTimeInterval(-181), now: now))
        }
    }

    func testUnknownPhaseRespectsReadableExpiryAndCommitGrace() throws {
        let payload = Data(#"{"phase":"future","expires":1050}"#.utf8)
        let old = now.addingTimeInterval(-300)
        XCTAssertThrowsError(try DeviceHandoffStore.decode(payload, modified: old, now: now))
        XCTAssertThrowsError(try DeviceHandoffStore.decode(payload, modified: old, now: now.addingTimeInterval(59)))
        XCTAssertNil(try DeviceHandoffStore.decode(payload, modified: old, now: now.addingTimeInterval(61)))
    }

    func testReadableSlotIsNeverDiscardedByAgeAlone() throws {
        let record = DeviceHandoffRecord(id: UUID(), expires: now, phase: .cancelled)
        let data = try JSONEncoder().encode(record)
        XCTAssertEqual(try DeviceHandoffStore.decode(data, modified: .distantPast, now: now), record)
    }
}
