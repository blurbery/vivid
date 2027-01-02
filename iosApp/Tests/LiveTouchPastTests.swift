#if os(iOS)
import SwiftUI
import XCTest
@testable import Vivid

/// A channel's past on iPhone and iPad: who gets the mark, what the menu
/// offers, and what's said and asked for.
@MainActor
final class LiveTouchPastTests: XCTestCase {
    private let channel = LiveBroadcast(playlistID: "p", streamID: 1, name: "Harbour One", catchUpDays: 7)
    /// 8:24 pm on Friday 1 January 2027, in UTC.
    private let now = Date(timeIntervalSince1970: 1_798_835_040)
    private let day: TimeInterval = 86_400

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private func programme(_ from: TimeInterval, _ to: TimeInterval, isFiller: Bool = false) -> LiveProgramme {
        LiveProgramme(channelID: channel.id, start: now + from * 60, end: now + to * 60,
                      title: LiveTitle(id: "a", kind: .movie, title: "Night Ferry"), episode: nil, isFiller: isFiller)
    }

    private func standing(behind: TimeInterval = 0, isLive: Bool = false, held: TimeInterval = 0, reach: TimeInterval? = 7 * 86_400) -> LiveStanding {
        LiveStanding(moment: now - behind, now: now, isLive: isLive, held: held, reach: reach)
    }

    // MARK: The menu

    func testTheMenuOffersThePastOnlyWhereThereIsOne() {
        func offered(hasPast: Bool = true, canStartOver: Bool = true, _ standing: LiveStanding? = nil) -> [LiveTouchPastOffer] {
            LiveTouchPastOffer.rows(for: channel, hasPast: hasPast, canStartOver: canStartOver, standing: standing)
        }
        XCTAssertEqual(offered(), [.startOver(channel), .programmes(channel)])
        XCTAssertEqual(offered(canStartOver: false), [.programmes(channel)])
        XCTAssertEqual(offered(standing(isLive: true)), [.startOver(channel), .programmes(channel)])
        XCTAssertEqual(offered(standing(behind: 360)), [.startOver(channel), .programmes(channel), .backToLive(channel)])
        // Nothing for any other channel, paused or not.
        XCTAssertEqual(offered(hasPast: false, standing(behind: 360, reach: nil)), [])
    }

    /// A channel nobody has on a playlist, and one of Vivid's own, have the
    /// menu they always had.
    func testAChannelWithNoPastHasItsOwnMenu() {
        let section = LiveSection.playlist(id: "nobody's")
        for item in [LivePlaylistGuideItem(id: "broadcast.nobody's.1", name: "One"), LivePlaylistGuideItem(id: "own", name: "Two", kind: .own)] {
            XCTAssertEqual(LiveTouchPastOffer.rows(for: item), [])
            let menu = LiveTouchChannels.menu(for: item, in: section, onEditOrder: {})
            XCTAssertTrue(menu.children.allSatisfy { !$0.title.isEmpty }, "No divider, and nothing over it")
            XCTAssertEqual(menu.children.map(\.title), [LiveFavouriteMark.addTitle, LiveGroups.addTitle] + (item.kind == .own ? [] : [LiveRename.channel, LiveTouchSidebarWords.hideChannel]))
        }
    }

    // MARK: The mark on iPhone

    private func row(strip: CGFloat = 0, isRightToLeft: Bool = false) -> (LiveTouchPhoneRow, LiveTouchPhoneMetrics, LiveTouchPhoneFonts) {
        let metrics = LiveTouchPhoneMetrics(page: LivePhoneGuideMetrics(width: 402, leading: 0, timeStart: 190, isShort: false, typeSize: .large,
                                                                        isRightToLeft: isRightToLeft), trailingStrip: strip)
        let fonts = LiveTouchPhoneFonts(metrics), row = LiveTouchPhoneRow(metrics: metrics, fonts: fonts)
        row.frame = CGRect(x: 0, y: 0, width: 402, height: metrics.rowHeight)
        return (row, metrics, fonts)
    }

    func testTheMarkStandsAtTheEndOfTheNamesLine() throws {
        let (row, metrics, fonts) = row()
        func show(_ name: String, hasPast: Bool, isEditing: Bool = false) {
            row.configure(LivePlaylistGuideItem(id: "c", name: name), index: 0, metrics: metrics, fonts: fonts, isEditing: isEditing)
            row.show(LiveTouchNowNext([programme(-10, 50)], at: now), message: "", isWaiting: false, chosen: nil, hasPast: hasPast, animated: false)
        }
        show("Harbour One", hasPast: true)
        let short = try XCTUnwrap(row.pastMark)
        XCTAssertEqual(short.frame.maxX, 402 - LiveTouchPhoneMetrics.trailing, accuracy: 0.01)
        XCTAssertEqual(row.accessibilityValue, "Night Ferry, Catch-up")
        // A long name stops before it, and it hasn't moved.
        show(String(repeating: "Kestrel Nature ", count: 9), hasPast: true)
        let long = try XCTUnwrap(row.pastMark)
        XCTAssertEqual(long.frame, short.frame)
        XCTAssertLessThan(long.nameEnd, long.frame.minX)
        // Gone in Edit Order, and for a channel that keeps none, whose row was
        // another's a moment ago.
        show("Harbour One", hasPast: true, isEditing: true)
        XCTAssertNil(row.pastMark)
        show("Saltmarsh News", hasPast: false)
        XCTAssertNil(row.pastMark)
        XCTAssertEqual(row.accessibilityValue, "Night Ferry")
        // With no guide there's only the name, and the mark.
        show("Harbour One", hasPast: true)
        row.show(.nothing, message: "", isWaiting: false, chosen: nil, hasPast: true, animated: false)
        XCTAssertNotNil(row.pastMark)
        XCTAssertEqual(row.accessibilityValue, "Catch-up")
    }

    func testTheMarkKeepsClearOfTheClosedDuosStripAndMirrors() throws {
        for (strip, isMirrored) in [(CGFloat(85), false), (0, true), (85, true)] {
            let (row, metrics, fonts) = row(strip: strip, isRightToLeft: isMirrored)
            row.configure(LivePlaylistGuideItem(id: "c", name: "Harbour One"), index: 0, metrics: metrics, fonts: fonts, isEditing: false)
            row.show(.nothing, message: "", isWaiting: false, chosen: nil, hasPast: true, animated: false)
            let mark = try XCTUnwrap(row.pastMark).frame, end = max(strip, LiveTouchPhoneMetrics.trailing)
            XCTAssertEqual(isMirrored ? mark.minX : 402 - mark.maxX, end, accuracy: 0.01)
        }
    }

    // MARK: Days

    func testDayHeadings() {
        func heading(_ date: Date, at now: Date? = nil, _ locale: String = "en_AU") -> String {
            LiveTouchPastText.heading(date, now: now ?? self.now, calendar: calendar, locale: Locale(identifier: locale))
        }
        XCTAssertEqual(heading(now), "Earlier Today")
        XCTAssertEqual(heading(now - day), "Yesterday")
        // Last year's, with the day and the date as the language has them.
        let wednesday = heading(now - 2 * day)
        XCTAssertTrue(wednesday.contains("Wednesday") && wednesday.contains("30") && wednesday.contains("December"), wednesday)
        let german = heading(now - 2 * day, "de_DE")
        XCTAssertTrue(german.contains("Mittwoch") && german.contains("Dezember"), german)
        // Just after midnight what was on an hour ago is yesterday's.
        let midnight = calendar.startOfDay(for: now) + 60
        XCTAssertEqual(heading(midnight - 3600, at: midnight), "Yesterday")
        XCTAssertEqual(heading(midnight - 30, at: midnight), "Earlier Today")
    }

    /// A day is 23 hours long when the clocks go on.
    func testYesterdayIsTheDayBeforeHoweverLongItWas() throws {
        var paris = Calendar(identifier: .gregorian)
        paris.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Paris"))
        func at(_ day: Int, _ hour: Int) throws -> Date { try XCTUnwrap(paris.date(from: DateComponents(year: 2027, month: 3, day: day, hour: hour, minute: 30))) }
        XCTAssertEqual(LiveTouchPastText.heading(try at(28, 0), now: try at(29, 0), calendar: paris), "Yesterday")
        XCTAssertNotEqual(LiveTouchPastText.heading(try at(27, 23), now: try at(29, 0), calendar: paris), "Yesterday")
    }

    func testTheDayBesideATime() {
        func day(_ days: Double) -> String? {
            LiveTouchPastText.day(now - days * self.day, now: now, calendar: calendar, locale: Locale(identifier: "en_AU"))
        }
        XCTAssertNil(day(0))
        XCTAssertEqual(day(1), "Yesterday")
        XCTAssertEqual(day(6), "Saturday")
        // A weekday alone would be this week's.
        XCTAssertTrue(day(8)?.contains("24") == true, day(8) ?? "")
    }

    // MARK: How far behind

    func testWhatsSaidOfAViewerWhoIsntAtLive() {
        func words(_ standing: LiveStanding, _ programme: LiveProgramme? = nil, isPaused: Bool = false, hasRunOut: Bool = false, isLost: Bool = false) -> String? {
            LiveBehindText.words(standing, programme: programme ?? self.programme(-54, 36), isPaused: isPaused, hasRunOut: hasRunOut, isLost: isLost)
        }
        XCTAssertNil(words(standing(isLive: true)))
        XCTAssertNil(words(standing(behind: 1), isPaused: true), "A pause this short is none")
        XCTAssertEqual(words(standing(behind: 45)), "45s behind live")
        XCTAssertEqual(words(standing(behind: 6 * 60 + 50)), "6m behind live")
        XCTAssertEqual(words(standing(behind: 65 * 60), isPaused: true), "1h 5m behind live")
        // Something that's over says when it was on instead.
        let over = programme(-150, -60)
        XCTAssertEqual(words(standing(behind: 7_200), over), LiveGuideText.time(over.start))
        // A channel with no past: held while it's paused, behind once it plays,
        // and how much there is when there's room for no more.
        XCTAssertEqual(words(standing(behind: 360, held: 360, reach: nil), isPaused: true), "6m held")
        XCTAssertEqual(words(standing(behind: 360, held: 360, reach: nil)), "6m behind live")
        XCTAssertEqual(words(standing(behind: 1_260, held: 725, reach: nil), isPaused: true, hasRunOut: true), "12m held, then live")
        XCTAssertEqual(words(standing(behind: 1_260, held: 725, reach: nil), hasRunOut: true), "12m left, then live")
        XCTAssertNil(words(standing(behind: 1_260, held: 725, reach: nil), isPaused: true, isLost: true), "Play goes to live")
        // One with a past never runs out: its service has the rest.
        XCTAssertEqual(words(standing(behind: 360, held: 725), isPaused: true, hasRunOut: true), "6m behind live")
    }

    // MARK: The line

    func testWhereAFingerOnTheLineIs() throws {
        let line = try XCTUnwrap(LiveBroadcastLine(programme(-54, 36)))
        XCTAssertEqual(line.share(now), 0.6, accuracy: 0.001)
        XCTAssertEqual(line.share(now - 2 * 3600), 0)
        XCTAssertEqual(line.moment(at: 0.5, now: now, oldest: nil), now - 9 * 60)
        // What's still to come can't be chosen, nor what has gone.
        XCTAssertEqual(line.moment(at: 0.9, now: now, oldest: nil), now)
        XCTAssertEqual(line.moment(at: 0, now: now, oldest: now - 1800), now - 1800)
        // Off its start is the programme before, and not for ever.
        XCTAssertEqual(line.moment(at: -0.1, now: now, oldest: nil), now - 63 * 60)
        XCTAssertEqual(line.moment(at: -9, now: now, oldest: nil).timeIntervalSince(now), -(54 + 0.35 * 90) * 60, accuracy: 0.01)
        XCTAssertNil(LiveBroadcastLine(nil))
        XCTAssertNil(LiveBroadcastLine(programme(5, 5)))
    }

    func testWhatLettingGoAsksFor() {
        let live = standing(isLive: true), behind = standing(behind: 360)
        XCTAssertEqual(LiveBroadcastLine.ask(for: now - 600, standing: live), .jump(now - 600))
        // At the end of what has been broadcast, which is where it was.
        XCTAssertEqual(LiveBroadcastLine.ask(for: now - 4, standing: live), .nothing)
        XCTAssertEqual(LiveBroadcastLine.ask(for: now - 4, standing: behind), .live)
        XCTAssertEqual(LiveBroadcastLine.ask(for: now - 360, standing: behind), .jump(now - 360))
        // The programme ended under the finger: it's still the time it was over.
        let later = LiveStanding(moment: now, now: now + 3600, isLive: true, reach: 7 * day)
        XCTAssertEqual(LiveBroadcastLine.ask(for: now, standing: later), .jump(now))
    }

    // MARK: The list

    /// The widest time and the gap after it fit their column at every size, or
    /// the titles beside them don't line up.
    func testTheTimesKeepTheirColumnWithLargerText() {
        for size in DynamicTypeSize.allCases {
            let font = UIFont.systemFont(ofSize: VividTextStyle(size: 15, weight: .medium).scaledSize(for: size), weight: .medium)
            let widest = ("12:30\u{202F}PM" as NSString).size(withAttributes: [.font: font]).width
            XCTAssertLessThanOrEqual(widest + 8, LiveTouchPastRowList.timeWidth(size), "\(size)")
        }
    }

    /// Rows as wide as the page leave no room beside them for a popover, which
    /// would stand off the screen, as on the open Duo held upright.
    func testThePageWithNoRoomBesideItsRowsHasASheet() {
        typealias Shape = LiveTouchPastPresenter.Shape
        XCTAssertEqual(Shape.next(after: .sheet, isRegular: true, isWide: true), .popover)
        XCTAssertEqual(Shape.next(after: .popover, isRegular: true, isWide: false), .sheet)
        // Folded shut, the system makes the change itself and the list stays.
        XCTAssertEqual(Shape.next(after: .popover, isRegular: false, isWide: false), .popover)
        XCTAssertEqual(Shape.next(after: .sheet, isRegular: false, isWide: false), .sheet)
    }

    func testTheListKeepsItsPlaceInItsOtherShape() {
        let past = LiveTouchPast(), seen = LiveTouchPastSeen()
        past.open(channel)
        past.keepPlace()
        XCTAssertNil(past.browsed, "Nothing was listed yet")
        past.seen = seen
        seen.rows = [Date(timeIntervalSince1970: 7_200), Date(timeIntervalSince1970: 3_600)]
        past.keepPlace()
        seen.rows = []
        XCTAssertEqual(past.browsed, Date(timeIntervalSince1970: 7_200))
        past.open(channel)
        XCTAssertNil(past.browsed, "Another list opens as it always has")
        past.close()
    }

    func testWhatsPlayingGoesByTheMoment() {
        func date(_ minutes: Double) -> Date { Date(timeIntervalSince1970: minutes * 60) }
        let hours = [LivePastProgramme(start: date(480), end: date(540), title: nil, overview: nil), LivePastProgramme(start: date(420), end: date(480), title: nil, overview: nil)]
        let days = [LivePastDay(date: date(0), programmes: hours)]
        XCTAssertEqual(LiveTouchPastRowList.playing(in: days, at: date(495)), date(480), "Though the guide's began in the hour before")
        XCTAssertEqual(LiveTouchPastRowList.playing(in: days, at: date(479)), date(420))
        XCTAssertNil(LiveTouchPastRowList.playing(in: days, at: date(540)))
        XCTAssertNil(LiveTouchPastRowList.playing(in: days, at: nil))
    }

    /// The row a popover points at is the guide's on the page, and a layout
    /// that's gone has no say.
    func testTheOpenListFollowsTheGuideOnThePage() async throws {
        final class Guide: UIView, LiveTouchPastRows {
            var row: CGRect?
            func rowInWindow(of channelID: String) -> CGRect? { window == nil ? nil : row }
        }
        let past = LiveTouchPast(), window = UIWindow(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
        let wide = Guide(), phone = Guide()
        wide.row = CGRect(x: 0, y: 200, width: 400, height: 60)
        phone.row = CGRect(x: 10, y: 300, width: 380, height: 78)
        window.addSubview(wide)
        past.stand(by: wide)
        past.stand(by: phone)
        past.open(channel)
        XCTAssertEqual(past.row, wide.row)
        wide.removeFromSuperview()
        window.addSubview(phone)
        past.stand(by: phone)
        for _ in 0..<50 where past.row != phone.row { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(past.row, phone.row)
        // Its playlist isn't the viewer's, so the page closes it.
        XCTAssertFalse(past.hasItsChannel)
        var order: [String] = []
        past.close { order.append("after") }
        XCTAssertNil(past.list)
        XCTAssertEqual(order, [])
        past.closed()
        past.closed()
        XCTAssertEqual(order, ["after"])
        XCTAssertTrue(past.hasItsChannel)
    }
}
#endif
