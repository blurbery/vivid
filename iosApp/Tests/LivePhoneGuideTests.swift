#if os(iOS)
import SwiftUI
import XCTest
@testable import Vivid

/// The iPhone guide's sums: which title is on as its clock turns, where
/// VoiceOver steps to, and that every window size leaves room for the guide.
final class LivePhoneGuideTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// 60, 30 and 90 minute titles, the first 20 minutes in.
    private var timeline: LivePhoneTimeline {
        var start = now.addingTimeInterval(-20 * 60)
        return LivePhoneTimeline(programmes: [60, 30, 90].enumerated().map { index, minutes in
            let end = start.addingTimeInterval(Double(minutes) * 60)
            defer { start = end }
            let title = LiveTitle(id: "t\(index)", kind: .movie, title: "Title \(index)")
            return LiveProgramme(channelID: "c", start: start, end: end, title: title, episode: nil)
        })
    }

    func testTitleChangesExactlyAtItsStartFromAnyDirection() {
        let second = timeline.programmes[1].start
        for hint in 0...2 {
            XCTAssertEqual(timeline.index(at: second, near: hint), 1)
            XCTAssertEqual(timeline.index(at: second.addingTimeInterval(-5), near: hint), 0)
            XCTAssertEqual(timeline.index(at: now, near: hint), 0)
        }
        XCTAssertEqual(timeline.index(at: now.addingTimeInterval(-86400)), 0)
        XCTAssertEqual(timeline.index(at: now.addingTimeInterval(86400)), 2)
        XCTAssertNil(LivePhoneTimeline(programmes: []).index(at: now))
    }

    func testVoiceOverStepsThroughTitlesAndBackToNow() {
        let starts = timeline.programmes.map(\.start)
        let far = now.addingTimeInterval(86400)
        XCTAssertEqual(timeline.start(after: now, limit: far), starts[1])
        XCTAssertEqual(timeline.start(after: starts[1], limit: far), starts[2])
        XCTAssertNil(timeline.start(after: starts[2], limit: far))
        XCTAssertNil(timeline.start(after: now, limit: now.addingTimeInterval(60)))
        XCTAssertEqual(timeline.start(before: starts[2].addingTimeInterval(600), now: now), starts[2])
        XCTAssertEqual(timeline.start(before: starts[2], now: now), starts[1])
        // The title before is the one that's on, so the clock goes to now.
        XCTAssertNil(timeline.start(before: starts[1], now: now))
    }

    @MainActor
    func testEveryWindowLeavesRoomForThePreviewAndTheGuide() {
        let strip = PhoneDuo.SideStrip(edge: .trailing, width: 84, isInnerScreen: false)
        let windows: [(CGSize, EdgeInsets, PhoneDuo.SideStrip?)] = [
            (CGSize(width: 402, height: 874), EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0), nil),
            (CGSize(width: 375, height: 667), EdgeInsets(top: 20, leading: 0, bottom: 0, trailing: 0), nil),
            (CGSize(width: 375, height: 812), EdgeInsets(top: 50, leading: 0, bottom: 34, trailing: 0), nil),
            (CGSize(width: 466, height: 678), EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 84), strip),
            (CGSize(width: 669, height: 951), EdgeInsets(top: 82, leading: 0, bottom: 20, trailing: 0), nil),
            (CGSize(width: 320, height: 1032), EdgeInsets(top: 32, leading: 0, bottom: 20, trailing: 0), nil),
            (CGSize(width: 694, height: 760), EdgeInsets(top: 32, leading: 0, bottom: 20, trailing: 0), nil)
        ]
        for (size, insets, strip) in windows {
            for typeSize in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
                let layout = LivePhoneLayout(size: size, insets: insets, strip: strip, typeSize: typeSize, layoutDirection: .leftToRight)
                let name = "\(size) \(typeSize)"
                XCTAssertGreaterThanOrEqual(layout.preview.width, 120, name)
                XCTAssertLessThanOrEqual(layout.preview.maxX, size.width - insets.trailing, name)
                XCTAssertGreaterThanOrEqual(layout.preview.minY, insets.top, name)
                XCTAssertGreaterThanOrEqual(layout.guideTop, layout.preview.maxY, name)
                let room = size.height - layout.guideTop - layout.metrics.headerHeight
                XCTAssertGreaterThanOrEqual(room, 3 * layout.metrics.rowHeight, name)
                XCTAssertGreaterThanOrEqual(layout.metrics.lineWidthAvailable, 120, name)
            }
        }
    }

    @MainActor
    func testDefaultSizesAreTheDesigns() {
        let layout = LivePhoneLayout(
            size: CGSize(width: 402, height: 874), insets: EdgeInsets(top: 54, leading: 0, bottom: 34, trailing: 0),
            strip: nil, typeSize: .large, layoutDirection: .leftToRight
        )
        XCTAssertFalse(layout.isShort)
        XCTAssertEqual(layout.metrics.rowHeight, 62)
        XCTAssertEqual(layout.metrics.headerHeight, 50)
        XCTAssertEqual(layout.metrics.timeStart, 190)
        XCTAssertEqual(layout.info.height, 128)
        XCTAssertEqual(layout.idleRise, 116)
    }

    // MARK: Time passing

    /// A channel of 40 and 25 minute titles that never ends, worked out from
    /// the clock alone.
    private nonisolated static func endless(_ id: String, _ from: Date, _ to: Date) -> [LiveProgramme] {
        let pair = 65 * 60.0
        let offset = id == "studio.a" ? 0 : 600.0
        var start = ((from.timeIntervalSince1970 - offset) / pair).rounded(.down) * pair + offset
        var list: [LiveProgramme] = []
        var isLong = true
        while start < to.timeIntervalSince1970 {
            let end = start + (isLong ? 40 : 25) * 60
            if end > from.timeIntervalSince1970 {
                let title = LiveTitle(id: "\(Int(start))", kind: .movie, title: "\(id) \(Int(start))")
                list.append(LiveProgramme(
                    channelID: id, start: Date(timeIntervalSince1970: start), end: Date(timeIntervalSince1970: end), title: title, episode: nil
                ))
            }
            start = end
            isLong.toggle()
        }
        return list
    }

    @MainActor
    private final class Guide {
        var time: Date
        var asked = 0
        /// A channel's titles as they really run, in place of the endless ones.
        var playing: [String: [LiveProgramme]] = [:]
        private(set) var view: LivePhoneGuideView!
        let model = LivePhoneGuideModel()
        var input: LivePhoneGuideInput!

        init(at time: Date, isRightToLeft: Bool = false) {
            self.time = time
            view = LivePhoneGuideView(model: model, clock: { [unowned self] in self.time }, programmes: { [unowned self] in
                self.asked += 1
                return self.playing[$0] ?? LivePhoneGuideTests.endless($0, $1, $2)
            })
            let rows = ["a", "b"].map { brand in
                LivePhoneGuideRowState(
                    channel: LiveChannel(source: .studio(brandID: brand), sourceName: brand, seed: 1, anchor: time), status: .ready, revision: 0
                )
            }
            let metrics = LivePhoneGuideMetrics(
                width: 402, leading: 0, timeStart: 190, isShort: false, typeSize: .large, isRightToLeft: isRightToLeft
            )
            input = LivePhoneGuideInput(rows: rows, playing: nil, metrics: metrics, bottomRoom: 104, restingTop: 0, isActive: true)
            view.apply(input)
            resize(width: 402)
        }

        func resize(width: CGFloat) {
            view.frame = CGRect(x: 0, y: 0, width: width, height: 500)
            view.layoutIfNeeded()
        }

        var titles: [String] { view.rows.keys.sorted().map { view.rows[$0]?.currentProgramme?.title.title ?? "" } }
        var clockScroller: UIScrollView { view.subviews[0] as! UIScrollView }
        func pass(_ seconds: TimeInterval) {
            time.addTimeInterval(seconds)
            view.tick()
        }
    }

    private nonisolated static func expected(at date: Date) -> [String] {
        ["studio.a", "studio.b"].map { id in endless(id, date, date.addingTimeInterval(1)).first { $0.isOn(at: date) }?.title.title ?? "?" }
    }

    @MainActor
    func testAnOpenPageMovesOnThroughDaysWithoutStartingRowsAgain() {
        let guide = Guide(at: now)
        let rows = guide.view.rows
        let first = guide.asked
        for minute in 1...(3 * 24 * 60) {
            guide.pass(60)
            if minute % 7 == 0 { XCTAssertEqual(guide.titles, Self.expected(at: guide.time), "minute \(minute)") }
            for row in guide.view.rows.values {
                guard let last = row.timeline.programmes.last else { return XCTFail("A row ran out") }
                XCTAssertGreaterThan(last.end.timeIntervalSince(guide.time), LivePhoneGuideMetrics.furthestTurn)
                XCTAssertLessThan(row.track.subviews.count, 20)
            }
        }
        for (id, row) in guide.view.rows { XCTAssertTrue(row === rows[id]) }
        // Two channels over three days: a request for each every hour or two.
        XCTAssertLessThan(guide.asked - first, 2 * 72)
    }

    /// The channel that's playing runs at times of its own, and its row
    /// follows without starting again.
    @MainActor
    func testAPlayingChannelsRowFollowsWhatIsReallyOn() throws {
        let guide = Guide(at: now)
        let row = try XCTUnwrap(guide.view.rows["studio.a"])
        let listed = row.timeline.programmes
        func play(_ airing: LiveProgramme, then later: [LiveProgramme]) {
            guide.playing["studio.a"] = [airing] + later
            guide.input.rows[0].airing = airing
            guide.view.apply(guide.input)
        }
        let first = listed[0].airing(from: listed[0].start, to: listed[0].end.addingTimeInterval(-240))
        play(first, then: Array(listed.dropFirst()))
        XCTAssertEqual(row.currentProgramme, first)
        let line = row.track.subviews
        // It ended before its listed end, and the next follows at once.
        guide.time = first.end.addingTimeInterval(-1)
        guide.view.tick()
        let second = listed[1].airing(from: guide.time, to: guide.time.addingTimeInterval(listed[1].seconds))
        play(second, then: Array(listed.dropFirst(2)))
        XCTAssertEqual(row.currentProgramme, second)
        XCTAssertEqual(row.timeline.programmes.first, second)
        XCTAssertTrue(row.track.subviews.contains { view in line.contains { $0 === view } }, "what stood on the line stays")
        guide.pass(120)
        XCTAssertEqual(row.currentProgramme?.id, second.id)
        // Another channel plays: the row is the timetable's again.
        guide.playing = [:]
        guide.input.rows[0].airing = nil
        guide.view.apply(guide.input)
        XCTAssertEqual(guide.titles, Self.expected(at: guide.time))
    }

    @MainActor
    func testTheLineOnlyEverMovesByTheTimeThatPassed() {
        let guide = Guide(at: now)
        guard let row = guide.view.rows["studio.a"] else { return XCTFail("No row") }
        var last = row.track.transform.tx
        for _ in 0..<2000 {
            guide.pass(8)
            let moved = last - row.track.transform.tx
            XCTAssertEqual(moved, 8 / 60 * LivePhoneGuideMetrics.pointsPerMinute, accuracy: 0.01)
            last = row.track.transform.tx
        }
    }

    @MainActor
    func testATurnedClockStaysUntilItsTimeHasPassed() {
        let guide = Guide(at: now)
        guide.clockScroller.contentOffset.x = 3 * 60 * LivePhoneGuideMetrics.pointsPerMinute
        let chosen = guide.view.moment
        XCTAssertEqual(chosen.timeIntervalSince(now), 3 * 3600, accuracy: 1)
        XCTAssertTrue(guide.model.isTurned)
        let shown = guide.titles
        for _ in 0..<170 {
            guide.pass(60)
            XCTAssertEqual(guide.view.moment, chosen)
            XCTAssertEqual(guide.titles, shown)
        }
        XCTAssertEqual(guide.clockScroller.contentOffset.x, 10 * LivePhoneGuideMetrics.pointsPerMinute, accuracy: 0.5)
        for _ in 0..<11 { guide.pass(60) }
        XCTAssertEqual(guide.view.moment, guide.time)
        XCTAssertFalse(guide.model.isTurned)
        XCTAssertEqual(guide.titles, Self.expected(at: guide.time))
    }

    /// The scroll view fits its offset to a new size by itself, which once
    /// opened the page hours ahead.
    @MainActor
    func testLayingOutNeverTurnsTheClock() {
        for isRightToLeft in [false, true] {
            let guide = Guide(at: now, isRightToLeft: isRightToLeft)
            for width in [402.0, 690, 320, 402] {
                guide.resize(width: width)
                XCTAssertEqual(guide.view.moment, now, "\(width) \(isRightToLeft)")
                XCTAssertFalse(guide.model.isTurned)
            }
        }
    }

    @MainActor
    func testComingBackAfterHoursOrDaysShowsWhatsOnThen() {
        for away in [2.0, 9, 24, 200] {
            let guide = Guide(at: now)
            guide.pass(away * 3600)
            XCTAssertEqual(guide.view.moment, guide.time, "\(away) hours")
            XCTAssertEqual(guide.titles, Self.expected(at: guide.time), "\(away) hours")
            guide.pass(60)
            XCTAssertEqual(guide.titles, Self.expected(at: guide.time), "\(away) hours")
        }
        // The clock set back shows the earlier time's titles.
        let guide = Guide(at: now)
        guide.pass(-5 * 3600)
        XCTAssertEqual(guide.titles, Self.expected(at: guide.time))
    }

    @MainActor
    func testFullScreenReturnsToAGuideAlreadyAtNow() {
        let guide = Guide(at: now)
        guide.input.isCovered = true
        guide.view.apply(guide.input)
        guide.time.addTimeInterval(3 * 3600)
        guide.input.isCovered = false
        guide.view.apply(guide.input)
        XCTAssertEqual(guide.view.moment, guide.time)
        XCTAssertEqual(guide.titles, Self.expected(at: guide.time))
    }

    @MainActor
    func testTheClockWakesForTheNextChange() {
        let guide = Guide(at: Date(timeIntervalSince1970: 1_800_000_057))
        XCTAssertLessThan(guide.view.wait(from: guide.time), 3.1)
        guide.pass(4)
        XCTAssertLessThanOrEqual(guide.view.wait(from: guide.time), 24.1)
        XCTAssertGreaterThan(guide.view.wait(from: guide.time), 1)
    }
}
#endif
