#if os(iOS)
import SwiftUI
import XCTest
@testable import Vivid

/// The iPhone guide's sums: which title is on as time passes and as a time is
/// chosen, that Vivid's own channels keep their rows, and that every window
/// size leaves room for the guide.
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
        let windows: [(CGSize, EdgeInsets)] = [
            (CGSize(width: 402, height: 874), EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0)),
            (CGSize(width: 375, height: 667), EdgeInsets(top: 20, leading: 0, bottom: 0, trailing: 0)),
            (CGSize(width: 375, height: 812), EdgeInsets(top: 50, leading: 0, bottom: 34, trailing: 0)),
            // The closed iPhone Duo, with its strip at the side.
            (CGSize(width: 466, height: 678), EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 84)),
            (CGSize(width: 669, height: 951), EdgeInsets(top: 82, leading: 0, bottom: 20, trailing: 0)),
            (CGSize(width: 320, height: 1032), EdgeInsets(top: 32, leading: 0, bottom: 20, trailing: 0)),
            (CGSize(width: 694, height: 760), EdgeInsets(top: 32, leading: 0, bottom: 20, trailing: 0))
        ]
        for (size, insets) in windows {
            for typeSize in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
                let layout = LiveTouchPhoneLayout.page(size: size, insets: insets, typeSize: typeSize, layoutDirection: .leftToRight, isEditingOrder: false)
                let name = "\(size) \(typeSize)"
                // The preview runs from edge to edge under the status bar,
                // on the closed Duo under its strip too.
                XCTAssertEqual(layout.preview.minX, 0, name)
                XCTAssertEqual(layout.preview.width, size.width, name)
                XCTAssertEqual(layout.preview.minY, insets.top, name)
                XCTAssertEqual(layout.preview.height, (size.width * 9 / 16).rounded(), name)
                // With nothing under it, the guide stands just below.
                let guideTop = layout.guideTop - layout.idleRise
                XCTAssertEqual(guideTop, layout.preview.maxY + 12, name)
                let rows = LiveTouchPhoneMetrics(page: layout.metrics)
                let room = size.height - guideTop - rows.headerHeight
                XCTAssertGreaterThanOrEqual(room, (typeSize == .large ? 3 : 1.5) * rows.rowHeight, name)
            }
        }
    }

    @MainActor
    func testDefaultSizesAreTheDesigns() {
        let layout = LiveTouchPhoneLayout.page(
            size: CGSize(width: 402, height: 874), insets: EdgeInsets(top: 54, leading: 0, bottom: 34, trailing: 0),
            typeSize: .large, layoutDirection: .leftToRight, isEditingOrder: false
        )
        XCTAssertEqual(layout.preview, CGRect(x: 0, y: 54, width: 402, height: 226))
        XCTAssertEqual(layout.info.height, 128)
        XCTAssertEqual(layout.idleRise, 116)
        let rows = LiveTouchPhoneMetrics(page: layout.metrics)
        XCTAssertEqual(rows.rowHeight, 78)
        XCTAssertEqual(rows.headerHeight, 58)
        // A playlist's page and Vivid's own channels have one layout, so
        // going between them moves neither the preview nor the time bar.
        XCTAssertTrue(LiveTouchPhoneLayout.showsWords(in: .library, isEditingOrder: false, hasChannels: false))
        XCTAssertFalse(LiveTouchPhoneLayout.showsWords(in: .library, isEditingOrder: false, hasChannels: true))
        XCTAssertFalse(LiveTouchPhoneLayout.showsWords(in: .playlist(id: "p"), isEditingOrder: false, hasChannels: false))
        XCTAssertTrue(LiveTouchPhoneLayout.showsWords(in: .favourites, isEditingOrder: true, hasChannels: true))
        // Full Screen stands on the Duo's line of clock and tabs, and at
        // the usual inset everywhere else.
        let strip = PhoneDuo.SideStrip(edge: .trailing, width: 84, isInnerScreen: false)
        let slot = CGRect(x: 0, y: 0, width: 466, height: 262)
        XCTAssertEqual(LiveTouchPreviewCorner.trailingInset(12, slot: slot, pageWidth: 466, isWide: false, strip: strip, direction: .leftToRight), 26)
        XCTAssertEqual(LiveTouchPreviewCorner.trailingInset(12, slot: slot, pageWidth: 466, isWide: false, strip: nil, direction: .leftToRight), 12)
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

    /// Vivid's own channels in the guide every section shares on iPhone, with
    /// a clock and timetables of the test's own.
    @MainActor
    private final class Guide {
        var time: Date
        var asked = 0
        /// A channel's titles as they really run, in place of the endless ones.
        var playing: [String: [LiveProgramme]] = [:]
        private(set) var view: LiveTouchPhoneGuideView!
        let model = LiveTouchPhoneGuideModel()
        var input: LiveTouchPhoneGuideInput!
        var channels = ["studio.a", "studio.b"]

        init(at time: Date, isRightToLeft: Bool = false) {
            self.time = time
            LiveTouchPhoneGuideView.forgetGuides()
            var source = LiveTouchPhoneGuideView.Source()
            source.clock = { [unowned self] in self.time }
            // Half hours counted in a zone of the test's own, wherever it runs.
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(identifier: "UTC")!
            source.calendar = utc
            source.scope = { "test" }
            source.list = { [unowned self] _ in
                LivePlaylistGuideList(items: self.channels.map { LivePlaylistGuideItem(id: $0, name: $0, kind: .own) })
            }
            source.read = { [unowned self] item, from, to in
                self.asked += 1
                return (self.playing[item.id] ?? LivePhoneGuideTests.endless(item.id, from, to), "", 0)
            }
            source.showing = { _, _ in }
            source.revision = { _ in 0 }
            source.isKnown = { _ in true }
            source.isReading = { false }
            view = LiveTouchPhoneGuideView(model: model, source: source)
            let page = LivePhoneGuideMetrics(width: 402, leading: 0, timeStart: 190, isShort: false, typeSize: .large, isRightToLeft: isRightToLeft)
            input = LiveTouchPhoneGuideInput(section: .library, listKey: "1", playing: nil, metrics: LiveTouchPhoneMetrics(page: page),
                                             bottomRoom: 104, isActive: true)
            view.apply(input)
            resize(width: 402)
        }

        func resize(width: CGFloat) {
            view.frame = CGRect(x: 0, y: 0, width: width, height: 500)
            view.layoutIfNeeded()
        }

        /// The list was read again: a channel moved, or what plays changed.
        func relist() {
            input.listKey += "+"
            view.apply(input)
        }

        var titles: [String] { view.rows.keys.sorted().map { view.rows[$0]?.content.on?.title.title ?? "" } }
        func pass(_ seconds: TimeInterval) {
            time.addTimeInterval(seconds)
            view.passTime()
        }
    }

    private nonisolated static func expected(at date: Date) -> [String] {
        ["studio.a", "studio.b"].map { id in endless(id, date, date.addingTimeInterval(1)).first { $0.isOn(at: date) }?.title.title ?? "?" }
    }

    @MainActor
    func testAnOpenPageMovesOnThroughDaysWithoutStartingRowsAgain() {
        let guide = Guide(at: now)
        let rows = guide.view.rows
        XCTAssertEqual(guide.titles, Self.expected(at: now))
        let first = guide.asked
        for minute in 1...(3 * 24 * 60) {
            guide.pass(60)
            if minute % 7 == 0 { XCTAssertEqual(guide.titles, Self.expected(at: guide.time), "minute \(minute)") }
        }
        for (index, row) in guide.view.rows { XCTAssertTrue(row === rows[index]) }
        // A row is looked up again only as its title ends: about twice an
        // hour for each of the two channels, and never every minute.
        XCTAssertLessThan(guide.asked - first, 2 * 72 * 3)
    }

    /// The channel that's playing runs at times of its own, and its row
    /// follows without starting again.
    @MainActor
    func testAPlayingChannelsRowFollowsWhatIsReallyOn() throws {
        let guide = Guide(at: now)
        let row = try XCTUnwrap(guide.view.rows[0])
        let listed = Self.endless("studio.a", now, now.addingTimeInterval(6 * 3600))
        func play(_ airing: LiveProgramme, then later: [LiveProgramme]) {
            guide.playing["studio.a"] = [airing] + later
            guide.relist()
        }
        let first = listed[0].airing(from: listed[0].start, to: listed[0].end.addingTimeInterval(-240))
        play(first, then: Array(listed.dropFirst()))
        XCTAssertEqual(row.content.on, first)
        XCTAssertTrue(guide.view.rows[0] === row)
        // It ended before its listed end, and the next follows at once.
        guide.time = first.end.addingTimeInterval(-1)
        guide.view.passTime()
        let second = listed[1].airing(from: guide.time, to: guide.time.addingTimeInterval(listed[1].seconds))
        play(second, then: Array(listed.dropFirst(2)))
        XCTAssertEqual(row.content.on, second)
        XCTAssertEqual(row.content.next?.id, listed[2].id)
        guide.pass(120)
        XCTAssertEqual(row.content.on?.id, second.id)
        // Another channel plays: the row is the timetable's again.
        guide.playing = [:]
        guide.relist()
        XCTAssertEqual(guide.titles, Self.expected(at: guide.time))
    }

    @MainActor
    func testAChosenTimeStaysUntilItHasPassed() throws {
        let guide = Guide(at: now)
        let chosen = try XCTUnwrap(guide.model.slots.dropFirst(5).first?.date)
        guide.model.choose(chosen)
        XCTAssertEqual(guide.view.chosen, chosen)
        XCTAssertEqual(guide.titles, Self.expected(at: chosen))
        let shown = guide.titles
        let minutes = Int(chosen.timeIntervalSince(now) / 60)
        for _ in 0..<(minutes - 1) {
            guide.pass(60)
            XCTAssertEqual(guide.view.chosen, chosen)
            XCTAssertEqual(guide.titles, shown)
        }
        // Its time comes: the guide is back at now, which is that time.
        guide.pass(120)
        XCTAssertNil(guide.view.chosen)
        XCTAssertNil(guide.model.chosen)
        XCTAssertEqual(guide.titles, Self.expected(at: guide.time))
    }

    /// Another size lays the rows out again and never changes the time.
    @MainActor
    func testLayingOutNeverChangesTheTime() throws {
        for isRightToLeft in [false, true] {
            let guide = Guide(at: now, isRightToLeft: isRightToLeft)
            for width in [402.0, 690, 320, 402] {
                guide.resize(width: width)
                XCTAssertNil(guide.view.chosen, "\(width) \(isRightToLeft)")
                XCTAssertEqual(guide.titles, Self.expected(at: now))
            }
            let chosen = try XCTUnwrap(guide.model.slots.first?.date)
            guide.model.choose(chosen)
            guide.resize(width: 466)
            XCTAssertEqual(guide.view.chosen, chosen)
        }
    }

    @MainActor
    func testComingBackAfterHoursOrDaysShowsWhatsOnThen() {
        for away in [2.0, 9, 24, 200] {
            let guide = Guide(at: now)
            guide.model.choose(guide.model.slots.first?.date)
            guide.pass(away * 3600)
            XCTAssertNil(guide.view.chosen, "\(away) hours")
            XCTAssertEqual(guide.titles, Self.expected(at: guide.time), "\(away) hours")
            XCTAssertFalse(guide.model.slots.contains { $0.date <= guide.time }, "\(away) hours")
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
        XCTAssertEqual(guide.view.now, guide.time)
        XCTAssertEqual(guide.titles, Self.expected(at: guide.time))
    }

    @MainActor
    func testTheClockWakesAsTheNextMinuteBegins() {
        let view = Guide(at: now).view!
        XCTAssertEqual(view.wait(from: Date(timeIntervalSince1970: 1_800_000_057)), 3.02, accuracy: 0.01)
        XCTAssertEqual(view.wait(from: Date(timeIntervalSince1970: 1_800_000_001)), 59.02, accuracy: 0.01)
        XCTAssertGreaterThan(view.wait(from: Date(timeIntervalSince1970: 1_800_000_059.99)), 0.09)
    }

    // MARK: Vivid's own channels

    @MainActor
    func testVividsOwnChannelsEndWithAddChannelAndGlideWhenTheyMove() throws {
        let guide = Guide(at: now)
        XCTAssertTrue(guide.view.showsAddChannel)
        let scroller = guide.view.channelScroller
        // VoiceOver presses Add Channel itself: the row takes no touches of
        // its own, and a finger's tap is the list's.
        let add = try XCTUnwrap(scroller.subviews.compactMap { $0 as? LiveTouchPhoneAddRow }.first)
        var added = 0
        guide.view.onOwn = { request in
            if case .add = request { added += 1 }
        }
        XCTAssertTrue(add.accessibilityActivate())
        XCTAssertEqual(added, 1)
        // Two rows and Add Channel, with room for the tab bar under them.
        XCTAssertEqual(scroller.contentSize.height, 3 * 78 + 104)
        let first = try XCTUnwrap(guide.view.rows[0]), second = try XCTUnwrap(guide.view.rows[1])
        // Move Down: the same two rows change places, and say what they said.
        guide.channels = ["studio.b", "studio.a"]
        guide.relist()
        XCTAssertTrue(guide.view.rows[0] === second)
        XCTAssertTrue(guide.view.rows[1] === first)
        XCTAssertEqual(first.frame.minY, 78)
        XCTAssertEqual(guide.titles, Self.expected(at: now).reversed())
        // A channel removed leaves one row, and Add Channel moves up.
        guide.channels = ["studio.a"]
        guide.relist()
        XCTAssertEqual(guide.view.rows.count, 1)
        XCTAssertEqual(scroller.contentSize.height, 2 * 78 + 104)
        // The times run as far as the timetable has been seen to.
        XCTAssertTrue(guide.model.showsBar)
        XCTAssertFalse(guide.model.slots.isEmpty)
        XCTAssertLessThanOrEqual(guide.model.slots.count, 48)
    }

    /// Edit Order has no times. VoiceOver's swipe sideways mustn't choose
    /// one behind it: after Done a tap would play a later title from its
    /// beginning, not join the channel.
    @MainActor
    func testVoiceOverCannotChooseATimeDuringEditOrder() {
        let guide = Guide(at: now)
        XCTAssertFalse(guide.model.slots.isEmpty)
        guide.input.isEditing = true
        guide.view.apply(guide.input)
        XCTAssertFalse(guide.view.accessibilityScroll(.left))
        XCTAssertNil(guide.view.chosen)
        // Done: the swipe goes one time on again.
        guide.input.isEditing = false
        guide.view.apply(guide.input)
        XCTAssertTrue(guide.view.accessibilityScroll(.left))
        XCTAssertEqual(guide.view.chosen, guide.model.slots.first?.date)
    }

    /// A title between two half hours can't be reached from the time bar, so
    /// a row's own menu opens the one it says is next, for VoiceOver as well.
    @MainActor
    func testARowOpensTheTitleItSaysIsNext() throws {
        let guide = Guide(at: now)
        let row = try XCTUnwrap(guide.view.channelScroller.subviews.compactMap { $0 as? LiveTouchPhoneRow }.first { $0.item.id == "studio.a" })
        let next = try XCTUnwrap(row.content.next)
        XCTAssertGreaterThan(next.start, now)
        var opened: [LiveProgramme] = []
        guide.view.onOwn = { if case .programme(let programme) = $0 { opened.append(programme) } }
        let action = try XCTUnwrap(guide.view.accessibilityActions(for: row).first)
        XCTAssertTrue(action.name.contains(guide.view.titleText(next, in: row.item)), action.name)
        XCTAssertEqual(action.actionHandler?(action), true)
        XCTAssertEqual(opened.map(\.id), [next.id])
        // It has begun since, so it's no longer one to open early.
        guide.time = next.start
        XCTAssertFalse(guide.view.accessibilityActions(for: row).contains { $0.name == action.name })
    }

    /// Rows of several series show only the series. VoiceOver says which
    /// episode it is too, or one after another would sound the same.
    @MainActor
    func testVoiceOverSaysWhichEpisodeOfASeriesIsOn() throws {
        let guide = Guide(at: now)
        let item = LivePlaylistGuideItem(id: "studio.a", name: "Studio", kind: .own)
        let series = LiveTitle(id: "s", kind: .series, title: "Fleabag")
        let episode = LiveEpisode(id: "e", seriesID: "s", season: 1, number: 3, title: "Bliss")
        let programme = LiveProgramme(channelID: "studio.a", start: now, end: now.addingTimeInterval(1800), title: series, episode: episode)
        XCTAssertEqual(guide.view.titleText(programme, in: item), "Fleabag")
        XCTAssertEqual(guide.view.spokenTitle(programme, in: item), "Fleabag, \(LivePhoneText.detail(programme))")
        let film = LiveProgramme(channelID: "studio.a", start: now, end: now.addingTimeInterval(1800),
                                 title: LiveTitle(id: "f", kind: .movie, title: "Heat"), episode: nil)
        XCTAssertEqual(guide.view.spokenTitle(film, in: item), "Heat")
        // And its row says it, for what's on and for what follows.
        let metrics = LiveTouchPhoneMetrics(page: LivePhoneGuideMetrics(width: 402, leading: 0, timeStart: 190, isShort: false, typeSize: .large, isRightToLeft: false))
        let fonts = LiveTouchPhoneFonts(metrics), row = LiveTouchPhoneRow(metrics: metrics, fonts: fonts)
        let after = LiveProgramme(channelID: "studio.a", start: programme.end, end: programme.end.addingTimeInterval(1800), title: series,
                                  episode: LiveEpisode(id: "e4", seriesID: "s", season: 1, number: 4, title: "Afterwards"))
        row.guide = guide.view
        row.configure(item, index: 0, metrics: metrics, fonts: fonts, isEditing: false)
        row.show(LiveTouchNowNext([programme, after], at: now), message: "", isWaiting: false, chosen: nil, animated: false)
        let says = try XCTUnwrap(row.accessibilityValue)
        for words in ["E3", "E4"] { XCTAssertTrue(says.contains(words), says) }
    }

    /// A playlist's rows have no Add Channel.
    @MainActor
    func testOnlyVividsOwnChannelsOfferAddChannel() throws {
        let guide = Guide(at: now)
        guide.input.section = .playlist(id: "p")
        guide.view.apply(guide.input)
        XCTAssertFalse(guide.view.showsAddChannel)
        let add = try XCTUnwrap(guide.view.channelScroller.subviews.compactMap { $0 as? LiveTouchPhoneAddRow }.first)
        XCTAssertFalse(add.accessibilityActivate(), "It isn't there to press")
    }
}
#endif
