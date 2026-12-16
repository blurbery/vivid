// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Prism's NTP-style clock estimate. A ping leaves at `t0`, reaches the
/// peer at `t1`, is answered at `t2` and the answer arrives at `t3`; the
/// values below are chosen to be exact in binary so the sums can be
/// compared without a tolerance.
final class PrismClockSyncTests: XCTestCase {
    /// Records a sample with the given offset and round trip: the peer
    /// answers at once and the delay is the same both ways.
    @discardableResult
    private func record(
        _ clock: inout PrismClockSync, peer: PrismPeerID = "B",
        offset: Double, roundTrip: Double, sentAt t0: Double = 1_000
    ) -> PrismClockSync.Sample? {
        let peerTime = t0 + roundTrip / 2 + offset
        return clock.record(
            peer: peer, pingSentAt: t0, receivedAt: peerTime, repliedAt: peerTime, arrivedAt: t0 + roundTrip
        )
    }

    // MARK: Defaults

    func testAnUnknownPeerIsAssumedToShareThisClock() {
        let clock = PrismClockSync()
        XCTAssertEqual(clock.offset(for: "B"), 0)
        XCTAssertNil(clock.roundTrip(for: "B"))
        XCTAssertFalse(clock.hasEstimate(for: "B"))
        XCTAssertEqual(clock.localTime(fromPeer: "B", time: 1_234.5), 1_234.5)
    }

    func testLimits() {
        XCTAssertEqual(PrismClockSync.sampleLimit, 8)
        XCTAssertEqual(PrismClockSync.maximumRoundTrip, 5)
    }

    // MARK: The arithmetic

    func testOffsetAndRoundTripFromOneExchange() {
        var clock = PrismClockSync()
        // The peer's clock is 10 s ahead, it held the ping for 0.25 s and
        // each leg of the trip took 0.25 s.
        let sample = clock.record(peer: "B", pingSentAt: 100, receivedAt: 110.25, repliedAt: 110.5, arrivedAt: 100.75)

        XCTAssertEqual(sample, PrismClockSync.Sample(offset: 10, roundTrip: 0.5))
        XCTAssertEqual(clock.offset(for: "B"), 10)
        XCTAssertEqual(clock.roundTrip(for: "B"), 0.5)
        XCTAssertTrue(clock.hasEstimate(for: "B"))
    }

    func testAPeerWhoseClockIsBehindGivesANegativeOffset() {
        var clock = PrismClockSync()
        let sample = clock.record(peer: "B", pingSentAt: 100, receivedAt: 70.5, repliedAt: 70.5, arrivedAt: 101)

        XCTAssertEqual(sample, PrismClockSync.Sample(offset: -30, roundTrip: 1))
        XCTAssertEqual(clock.offset(for: "B"), -30)
    }

    func testTheTimeThePeerHeldThePingIsNotCountedAsRoundTrip() {
        var clock = PrismClockSync()
        // 3 s between send and arrival, 2 s of it spent on the peer.
        let sample = clock.record(peer: "B", pingSentAt: 0, receivedAt: 0.5, repliedAt: 2.5, arrivedAt: 3)

        XCTAssertEqual(sample, PrismClockSync.Sample(offset: 0, roundTrip: 1))
    }

    func testAnUnevenTripSkewsTheOffsetByHalfTheDifference() {
        var clock = PrismClockSync()
        // Clocks match; the ping took 0.75 s out and 0.25 s back.
        let sample = clock.record(peer: "B", pingSentAt: 0, receivedAt: 0.75, repliedAt: 0.75, arrivedAt: 1)

        XCTAssertEqual(sample, PrismClockSync.Sample(offset: 0.25, roundTrip: 1))
    }

    func testAnInstantExchangeIsUsable() {
        var clock = PrismClockSync()
        let sample = clock.record(peer: "B", pingSentAt: 50, receivedAt: 50, repliedAt: 50, arrivedAt: 50)

        XCTAssertEqual(sample, PrismClockSync.Sample(offset: 0, roundTrip: 0))
        XCTAssertTrue(clock.hasEstimate(for: "B"))
    }

    // MARK: Choosing a sample

    func testTheSampleWithTheShortestRoundTripIsUsed() {
        var clock = PrismClockSync()
        record(&clock, offset: 10, roundTrip: 0.5)
        XCTAssertEqual(clock.offset(for: "B"), 10)

        // A quicker exchange replaces the estimate.
        record(&clock, offset: 12, roundTrip: 0.25)
        XCTAssertEqual(clock.offset(for: "B"), 12)
        XCTAssertEqual(clock.roundTrip(for: "B"), 0.25)

        // A slower one, even though it is newer, doesn't.
        record(&clock, offset: 20, roundTrip: 2)
        XCTAssertEqual(clock.offset(for: "B"), 12)
        XCTAssertEqual(clock.roundTrip(for: "B"), 0.25)
    }

    func testOnlyTheLastEightSamplesCount() {
        var clock = PrismClockSync()
        // The best sample comes first...
        record(&clock, offset: 5, roundTrip: 0.25)
        // ...and stays the estimate while it is among the last eight.
        for _ in 0..<7 {
            record(&clock, offset: 7, roundTrip: 1)
        }
        XCTAssertEqual(clock.offset(for: "B"), 5)
        XCTAssertEqual(clock.roundTrip(for: "B"), 0.25)

        // The ninth sample pushes it out.
        record(&clock, offset: 7, roundTrip: 1)
        XCTAssertEqual(clock.offset(for: "B"), 7)
        XCTAssertEqual(clock.roundTrip(for: "B"), 1)
    }

    func testOldSamplesLeaveOneAtATime() {
        var clock = PrismClockSync()
        // Round trips 0.5, 1.0, 1.5 ... each with its own offset.
        for index in 1...8 {
            record(&clock, offset: Double(index), roundTrip: Double(index) * 0.5)
        }
        XCTAssertEqual(clock.offset(for: "B"), 1)

        record(&clock, offset: 100, roundTrip: 5)
        XCTAssertEqual(clock.offset(for: "B"), 2)

        record(&clock, offset: 100, roundTrip: 5)
        XCTAssertEqual(clock.offset(for: "B"), 3)
    }

    func testEachPeerHasItsOwnEstimate() {
        var clock = PrismClockSync()
        record(&clock, peer: "B", offset: 10, roundTrip: 0.5)
        record(&clock, peer: "C", offset: -4, roundTrip: 0.25)

        XCTAssertEqual(clock.offset(for: "B"), 10)
        XCTAssertEqual(clock.offset(for: "C"), -4)
        XCTAssertEqual(clock.offset(for: "D"), 0)
        XCTAssertFalse(clock.hasEstimate(for: "D"))
    }

    // MARK: Unusable samples

    func testAReplyThatArrivesBeforeThePingLeftIsRejected() {
        var clock = PrismClockSync()
        XCTAssertNil(clock.record(peer: "B", pingSentAt: 100, receivedAt: 100, repliedAt: 100, arrivedAt: 99))
        XCTAssertFalse(clock.hasEstimate(for: "B"))
        XCTAssertEqual(clock.offset(for: "B"), 0)
    }

    func testAReplySentBeforeThePingWasReceivedIsRejected() {
        var clock = PrismClockSync()
        XCTAssertNil(clock.record(peer: "B", pingSentAt: 100, receivedAt: 110, repliedAt: 109, arrivedAt: 101))
        XCTAssertFalse(clock.hasEstimate(for: "B"))
    }

    func testANegativeRoundTripIsRejected() {
        var clock = PrismClockSync()
        // The peer claims to have held the ping for longer than the whole
        // exchange took.
        XCTAssertNil(clock.record(peer: "B", pingSentAt: 0, receivedAt: 0, repliedAt: 2, arrivedAt: 1))
        XCTAssertFalse(clock.hasEstimate(for: "B"))
    }

    func testARoundTripOverTheLimitIsRejected() {
        var clock = PrismClockSync()
        XCTAssertNil(clock.record(peer: "B", pingSentAt: 0, receivedAt: 3, repliedAt: 3, arrivedAt: 5.5))
        XCTAssertNil(clock.record(peer: "B", pingSentAt: 0, receivedAt: 500, repliedAt: 500, arrivedAt: 1_000))
        XCTAssertFalse(clock.hasEstimate(for: "B"))

        // Exactly the limit still counts.
        let atLimit = clock.record(peer: "B", pingSentAt: 0, receivedAt: 2.5, repliedAt: 2.5, arrivedAt: 5)
        XCTAssertEqual(atLimit, PrismClockSync.Sample(offset: 0, roundTrip: 5))
        XCTAssertTrue(clock.hasEstimate(for: "B"))
    }

    func testNonFiniteReadingsAreRejected() {
        var clock = PrismClockSync()
        let bad: [Double] = [.nan, .infinity, -.infinity]
        for value in bad {
            XCTAssertNil(clock.record(peer: "B", pingSentAt: value, receivedAt: 1, repliedAt: 1, arrivedAt: 2))
            XCTAssertNil(clock.record(peer: "B", pingSentAt: 0, receivedAt: value, repliedAt: 1, arrivedAt: 2))
            XCTAssertNil(clock.record(peer: "B", pingSentAt: 0, receivedAt: 1, repliedAt: value, arrivedAt: 2))
            XCTAssertNil(clock.record(peer: "B", pingSentAt: 0, receivedAt: 1, repliedAt: 1, arrivedAt: value))
            XCTAssertNil(clock.record(peer: "B", pingSentAt: value, receivedAt: value, repliedAt: value, arrivedAt: value))
        }
        XCTAssertFalse(clock.hasEstimate(for: "B"))
        XCTAssertEqual(clock.offset(for: "B"), 0)
        XCTAssertTrue(clock.offset(for: "B").isFinite)
    }

    func testARejectedSampleLeavesTheEstimateAlone() {
        var clock = PrismClockSync()
        record(&clock, offset: 10, roundTrip: 0.5)

        XCTAssertNil(clock.record(peer: "B", pingSentAt: 0, receivedAt: 900, repliedAt: 900, arrivedAt: 60))
        XCTAssertNil(clock.record(peer: "B", pingSentAt: .nan, receivedAt: 1, repliedAt: 1, arrivedAt: 2))

        XCTAssertEqual(clock.offset(for: "B"), 10)
        XCTAssertEqual(clock.roundTrip(for: "B"), 0.5)
    }

    func testRejectedSamplesDoNotTakeUpRoomAmongTheLastEight() {
        var clock = PrismClockSync()
        record(&clock, offset: 5, roundTrip: 0.25)
        for _ in 0..<20 {
            XCTAssertNil(clock.record(peer: "B", pingSentAt: 0, receivedAt: 0, repliedAt: 0, arrivedAt: 60))
        }
        XCTAssertEqual(clock.offset(for: "B"), 5)
    }

    // MARK: Converting times

    func testLocalTimeTakesThePeerOffsetAway() {
        var clock = PrismClockSync()
        record(&clock, peer: "B", offset: 10, roundTrip: 0.5)
        record(&clock, peer: "C", offset: -30, roundTrip: 0.5)

        // 510 on a clock 10 s ahead is 500 here.
        XCTAssertEqual(clock.localTime(fromPeer: "B", time: 510), 500)
        // 470 on a clock 30 s behind is 500 here.
        XCTAssertEqual(clock.localTime(fromPeer: "C", time: 470), 500)
        XCTAssertEqual(clock.localTime(fromPeer: "unknown", time: 500), 500)
    }

    // MARK: Forgetting

    func testForgetDropsOnePeerOnly() {
        var clock = PrismClockSync()
        record(&clock, peer: "B", offset: 10, roundTrip: 0.5)
        record(&clock, peer: "C", offset: -4, roundTrip: 0.25)

        clock.forget("B")

        XCTAssertFalse(clock.hasEstimate(for: "B"))
        XCTAssertEqual(clock.offset(for: "B"), 0)
        XCTAssertNil(clock.roundTrip(for: "B"))
        XCTAssertEqual(clock.localTime(fromPeer: "B", time: 510), 510)
        XCTAssertTrue(clock.hasEstimate(for: "C"))
        XCTAssertEqual(clock.offset(for: "C"), -4)

        // Forgetting someone unknown changes nothing.
        clock.forget("nobody")
        XCTAssertEqual(clock.offset(for: "C"), -4)
    }

    func testAForgottenPeerStartsAgainFromNothing() {
        var clock = PrismClockSync()
        record(&clock, offset: 5, roundTrip: 0.25)
        clock.forget("B")

        // The old, better sample must not come back.
        record(&clock, offset: 9, roundTrip: 2)
        XCTAssertEqual(clock.offset(for: "B"), 9)
        XCTAssertEqual(clock.roundTrip(for: "B"), 2)
    }

    func testResetDropsEveryPeer() {
        var clock = PrismClockSync()
        record(&clock, peer: "B", offset: 10, roundTrip: 0.5)
        record(&clock, peer: "C", offset: -4, roundTrip: 0.25)

        clock.reset()

        for peer in ["B", "C"] {
            XCTAssertFalse(clock.hasEstimate(for: peer))
            XCTAssertEqual(clock.offset(for: peer), 0)
            XCTAssertNil(clock.roundTrip(for: peer))
        }
    }
}
