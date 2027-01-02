import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// What live TV says a channel is, and when it asks Apple TV for another mode.
final class LiveBroadcastFormatTests: XCTestCase {
    private func reading(_ claimed: Double?, _ measured: Double?, doubled: Bool = false, transfer: String? = "bt.1886",
                         width: Int = 1_920, height: Int = 1_080) -> LiveBroadcastReading {
        var new = LiveBroadcastReading()
        new.width = width
        new.height = height
        new.claimedRate = claimed
        new.measuredRate = measured
        new.isDoubled = doubled
        new.isInterlaced = doubled
        new.transfer = transfer
        return new
    }

    // MARK: The rate

    func testTheRateIsWhatsMeasured() {
        XCTAssertEqual(reading(25, 25).rate, 25)
        XCTAssertEqual(reading(50, 50.02).rate, 50)
        XCTAssertEqual(reading(30_000 / 1_001, 29.97).rate, 29.97)
        XCTAssertEqual(reading(60_000 / 1_001, 59.94).rate, 59.94)
        XCTAssertEqual(reading(60, 59.99).rate, 60)
        XCTAssertEqual(reading(24_000 / 1_001, 23.98).rate, 23.976)
        XCTAssertEqual(reading(25, 50, doubled: true).rate, 50, "1080i is asked for at the rate its fields are shown")
        XCTAssertEqual(reading(30_000 / 1_001, 59.9, doubled: true).rate, 59.94)
    }

    func testTheClaimOnlyChoosesBetweenTwoCloseRates() {
        XCTAssertEqual(reading(60, 59.93).rate, 60)
        XCTAssertEqual(reading(60_000 / 1_001, 60.05).rate, 59.94)
        XCTAssertEqual(reading(nil, 59.94).rate, 59.94)
    }

    func testAWrongClaimIsIgnored() {
        for wrong in [nil, 0, -1, .infinity, .nan, 1_000, 90_000, 25, 37.5] as [Double?] {
            XCTAssertEqual(reading(wrong, 50).rate, 50, "\(String(describing: wrong))")
        }
    }

    func testARateNoTVHasIsNotOne() {
        for odd in [nil, 0, .nan, 15, 37.5, 55, 90_000] as [Double?] {
            XCTAssertNil(reading(25, odd).rate, "\(String(describing: odd))")
        }
    }

    // MARK: Asking the TV

    /// Twice a second, as the player reads it. The modes asked for, and when.
    private func asks(_ plan: inout LiveBroadcastDisplayPlan, from start: Double = 0, for seconds: Double, open: Bool = true,
                      _ now: (Double) -> LiveBroadcastReading) -> [(mode: LiveBroadcastDisplayPlan.Mode, at: Double)] {
        stride(from: start, to: start + seconds, by: 0.5).compactMap { time in
            plan.consider(now(time), at: time, isOpen: open).map {
                plan.answered($0, wasAsked: true, at: time)
                return ($0, time)
            }
        }
    }

    func testItAsksOnceAtFullScreenAndNeverInThePreview() {
        var plan = LiveBroadcastDisplayPlan()
        XCTAssertTrue(asks(&plan, for: 30, open: false) { _ in reading(25, 25) }.isEmpty)
        let asked = asks(&plan, from: 30, for: 3_600) { _ in reading(25, 25) }
        XCTAssertEqual(asked.map(\.mode), [.init(rate: 25, range: .sdr)])
        XCTAssertEqual(asked.first?.at, 30, "it was known already")
    }

    func testItWaitsUntilTheRateIsKnown() {
        var plan = LiveBroadcastDisplayPlan()
        let asked = asks(&plan, for: 60) { time in
            time < 1 ? self.reading(nil, nil) : time < 1.5 ? self.reading(25, 41) : self.reading(25, 50)
        }
        XCTAssertEqual(asked.map(\.mode), [.init(rate: 50, range: .sdr)])
        XCTAssertEqual(asked.first?.at, 2.5)
    }

    func testAnOddOrMissingRateLeavesTheTVAlone() {
        for odd in [nil, 15, 37.5, 90_000] as [Double?] {
            var plan = LiveBroadcastDisplayPlan()
            XCTAssertTrue(asks(&plan, for: 600) { _ in self.reading(odd, odd) }.isEmpty)
        }
    }

    /// The guide and multiview go from channel to channel without the TV
    /// resting between them.
    func testAChannelThatCantBeMatchedLeavesTheModeOfTheOneBefore() {
        for (before, leaves) in [(25, true), (23.976, true), (50, false), (59.94, false)] as [(Double, Bool)] {
            var old = LiveBroadcastDisplayPlan()
            XCTAssertEqual(asks(&old, for: 10) { _ in self.reading(before, before) }.count, 1)
            var plan = LiveBroadcastDisplayPlan(after: old)
            let asked = asks(&plan, for: 600) { _ in self.reading(15, 15) }
            XCTAssertEqual(asked.map(\.mode), leaves ? [.init(rate: 60, range: .sdr)] : [], "\(before)")
            if leaves { XCTAssertEqual(asked.first?.at, LiveBroadcastDisplayPlan.givesUp) }
            var known = LiveBroadcastDisplayPlan(after: old)
            XCTAssertEqual(asks(&known, for: 600) { self.reading(50, $0 < 3 ? nil : 50) }.map(\.mode), [.init(rate: 50, range: .sdr)], "matched as soon as it's known")
            var through = LiveBroadcastDisplayPlan(after: LiveBroadcastDisplayPlan(after: old))
            XCTAssertEqual(asks(&through, for: 60) { _ in self.reading(nil, nil) }.count, leaves ? 1 : 0, "through one that was never matched")
            old.rested()
            var rested = LiveBroadcastDisplayPlan(after: old)
            XCTAssertTrue(asks(&rested, for: 60) { _ in self.reading(15, 15) }.isEmpty, "the page had it back at 60")
        }
        var late = LiveBroadcastDisplayPlan()
        _ = asks(&late, for: 10) { _ in self.reading(25, 25) }
        late = LiveBroadcastDisplayPlan(after: late)
        let asked = asks(&late, for: 60) { self.reading(50, $0 < 20 ? nil : 50) }
        XCTAssertEqual(asked.map(\.mode.rate), [60, 50], "one that's known late is matched then")
        XCTAssertEqual(asked.last?.at, 20 + LiveBroadcastDisplayPlan.settles)
    }

    func testARateThatWontSettleLeavesTheTVAlone() {
        var plan = LiveBroadcastDisplayPlan()
        XCTAssertTrue(asks(&plan, for: 600) { self.reading(25, $0.truncatingRemainder(dividingBy: 1) == 0 ? 25 : 50) }.isEmpty)
    }

    func testAdvertsInAnotherFormatDontBlackOutTheScreen() {
        var plan = LiveBroadcastDisplayPlan()
        // Four minutes of adverts in every fifteen, for three hours.
        let asked = asks(&plan, for: 10_800) { time in
            time.truncatingRemainder(dividingBy: 900) < 660 ? self.reading(25, 50, doubled: true) : self.reading(29.97, 29.97)
        }
        XCTAssertEqual(asked.map(\.mode), [.init(rate: 50, range: .sdr)])
    }

    func testAChannelJoinedInABreakIsPutRightOnce() {
        var plan = LiveBroadcastDisplayPlan()
        let asked = asks(&plan, for: 3_600) { $0 < 120 ? self.reading(29.97, 29.97) : self.reading(50, 50) }
        XCTAssertEqual(asked.map(\.mode.rate), [29.97, 50])
        XCTAssertEqual(asked.last?.at, 120 + LiveBroadcastDisplayPlan.holds)
    }

    func testAChangeOfSizeAloneIsNoReasonToAsk() {
        var plan = LiveBroadcastDisplayPlan()
        let asked = asks(&plan, for: 3_600) { self.reading(50, 50, width: $0 < 600 ? 1_920 : 1_280, height: $0 < 600 ? 1_080 : 720) }
        XCTAssertEqual(asked.count, 1)
    }

    func testHDRChannelsAreMatchedForTheirRange() {
        for (transfer, range) in [("hlg", .hlg), ("pq", .hdr10)] as [(String, VividPlayerDisplayCriteria.DynamicRange)] {
            var plan = LiveBroadcastDisplayPlan()
            XCTAssertEqual(asks(&plan, for: 60) { _ in self.reading(50, 50, transfer: transfer) }.map(\.mode), [.init(rate: 50, range: range)])
            var unsure = LiveBroadcastDisplayPlan()
            let asked = asks(&unsure, for: 60) { _ in self.reading(nil, nil, transfer: transfer) }
            XCTAssertEqual(asked.map(\.mode), [.init(rate: 60, range: range)], "its range is worth matching without a rate")
            XCTAssertEqual(asked.first?.at, LiveBroadcastDisplayPlan.givesUp)
        }
    }

    func testATVThatCouldntBeAskedIsAskedAgain() {
        var plan = LiveBroadcastDisplayPlan()
        var tries: [Double] = []
        for time in stride(from: 0.0, to: 12, by: 0.5) {
            guard let mode = plan.consider(reading(25, 25), at: time, isOpen: true) else { continue }
            tries.append(time)
            plan.answered(mode, wasAsked: tries.count == 2, at: time)
        }
        XCTAssertEqual(tries, [1, 6], "a little later, and not once it has been")
        XCTAssertEqual(plan.asked, .init(rate: 25, range: .sdr))
        // A picture whose height isn't known yet is nothing to ask about.
        var early = LiveBroadcastDisplayPlan()
        XCTAssertTrue(asks(&early, for: 30) { _ in self.reading(25, 25, height: 0) }.isEmpty)
    }

    func testBackAtFullScreenItAsksAgain() {
        var plan = LiveBroadcastDisplayPlan()
        XCTAssertEqual(asks(&plan, for: 10) { _ in reading(25, 25) }.count, 1)
        plan.rested()
        XCTAssertTrue(asks(&plan, from: 10, for: 10, open: false) { _ in reading(25, 25) }.isEmpty)
        XCTAssertEqual(asks(&plan, from: 20, for: 10) { _ in reading(25, 25) }.map(\.at), [20])
    }

    // MARK: The words

    func testThePicturesName() {
        func name(_ width: Int, _ height: Int, _ interlaced: Bool = false) -> String? {
            LiveBroadcastFormat.picture(width: width, height: height, isInterlaced: interlaced)
        }
        XCTAssertEqual(name(3_840, 2_160), "4K")
        XCTAssertEqual(name(2_560, 1_440), "1440p")
        XCTAssertEqual(name(1_920, 1_080), "1080p")
        XCTAssertEqual(name(1_920, 1_088, true), "1080i")
        XCTAssertEqual(name(1_440, 1_080, true), "1080i", "narrow pictures are stretched to the full width")
        XCTAssertEqual(name(1_920, 800), "1080p", "a wide film without its black bars")
        XCTAssertEqual(name(1_280, 720), "720p")
        XCTAssertEqual(name(960, 540), "540p")
        XCTAssertEqual(name(720, 576, true), "576i")
        XCTAssertEqual(name(544, 576, true), "576i")
        XCTAssertEqual(name(720, 480), "480p")
        XCTAssertEqual(name(640, 360), "360p")
        XCTAssertEqual(name(400, 300), "300p")
        XCTAssertNil(name(0, 0))
    }

    func testTheRateIsAWholeNumber() {
        func frames(_ number: String) -> String { String(localized: "\(number) fps").uppercased() }
        XCTAssertEqual(LiveBroadcastFormat.rate(reading(25, 50, doubled: true)), frames("50"))
        XCTAssertEqual(LiveBroadcastFormat.rate(reading(29.97, 29.97)), frames("30"))
        XCTAssertEqual(LiveBroadcastFormat.rate(reading(nil, 59.94)), frames("60"))
        XCTAssertEqual(LiveBroadcastFormat.rate(reading(nil, 15.01)), frames("15"), "it's still what's being shown")
        XCTAssertNil(LiveBroadcastFormat.rate(reading(25, nil)))
        XCTAssertNil(LiveBroadcastFormat.rate(reading(25, 90_000)))
    }

    func testTheSoundsName() {
        func name(_ layout: String?, _ channels: Int, _ atmos: Bool = false) -> String? {
            LiveBroadcastFormat.sound(layout: layout, channels: channels, isAtmos: atmos)
        }
        XCTAssertEqual(name("mono", 1), String(localized: "Mono"))
        XCTAssertEqual(name("stereo", 2), String(localized: "Stereo"))
        XCTAssertEqual(name("3.0", 3), "3.0", "left, centre and right have no subwoofer")
        XCTAssertEqual(name("2.1", 3), "2.1")
        XCTAssertEqual(name("5.1(side)", 6), "5.1")
        XCTAssertEqual(name("7.1(wide-side)", 8), "7.1")
        XCTAssertEqual(name("5.1", 6, true), "Atmos")
        // Speakers with no name of their own, and none given at all.
        XCTAssertEqual(name("fl-fr-tc", 3), String(localized: "\(3) ch"))
        XCTAssertEqual(name("hexagonal", 6), String(localized: "\(6) ch"))
        XCTAssertEqual(name(nil, 3), String(localized: "\(3) ch"))
        XCTAssertEqual([1, 2, 6, 8].map { name(nil, $0) }, [String(localized: "Mono"), String(localized: "Stereo"), "5.1", "7.1"])
        XCTAssertNil(name(nil, 0))
    }

    func testNoPillMovesWhenAnotherAppears() {
        var format = LiveBroadcastFormat()
        XCTAssertEqual(format.words, [])
        format.sound = "5.1"
        XCTAssertEqual(format.words, [])
        format.picture = "4K"
        XCTAssertEqual(format.words, ["4K"])
        format.range = "HLG"
        format.rate = "50 FPS"
        XCTAssertEqual(format.words, ["4K", "50 FPS", "5.1", "HLG"])
        format.rate = nil
        XCTAssertEqual(format.words, ["4K"])
        format.isSettled = true
        XCTAssertEqual(format.words, ["4K", "5.1", "HLG"], "what hasn't come by now won't")
    }

    func testAMomentsDifferenceIsntAChange() {
        var steady = LiveBroadcastSteady<String>()
        steady.take("1080i", at: 0, for: 0)
        steady.take("1080p", at: 1, for: 2)
        steady.take("1080i", at: 1.5, for: 2)
        steady.take("1080p", at: 2, for: 2)
        steady.take(nil, at: 3, for: 2)
        XCTAssertEqual(steady.value, "1080i")
        steady.take("1080p", at: 4, for: 2)
        steady.take("1080p", at: 6, for: 2)
        XCTAssertEqual(steady.value, "1080p")
    }
}
