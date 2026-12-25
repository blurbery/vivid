import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Calendar's days stay right across a clock change. An episode with no time
/// sits at the start of its day, and the strip and the month grid find it by
/// that exact moment.
final class CalendarClockChangeTests: XCTestCase {
    private static let identifiers: [Calendar.Identifier] = [.gregorian, .buddhist, .persian, .islamicUmmAlQura]

    /// Each zone's clock changes in 2026, or an ordinary day where there are none.
    private static let changeDays: [String: [String]] = [
        "Etc/UTC": ["2026-09-06"],
        "Australia/Brisbane": ["2026-10-04"],
        // At 2 or 3 am.
        "Australia/Sydney": ["2026-04-05", "2026-10-04"],
        "America/New_York": ["2026-03-08", "2026-11-01"],
        "Australia/Lord_Howe": ["2026-04-05", "2026-10-04"],
        // Forward at midnight, so the day starts at 1 am.
        "America/Santiago": ["2026-04-04", "2026-09-06"],
        "Asia/Beirut": ["2026-03-29", "2026-10-24"],
        "Africa/Cairo": ["2026-04-24", "2026-10-29"],
        // Midnight also comes twice when they go back.
        "America/Havana": ["2026-03-08", "2026-11-01"],
        "Atlantic/Azores": ["2026-03-29", "2026-10-25"],
    ]

    private func calendar(_ identifier: Calendar.Identifier, _ zone: String) throws -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        return calendar
    }

    /// `text` moved by whole days, worked out in UTC.
    private func date(_ text: String, plus days: Int) throws -> String {
        let utc = try calendar(.gregorian, "Etc/UTC")
        let day = try XCTUnwrap(CalendarStore.localDay(text, calendar: utc))
        return CalendarStore.dayString(try XCTUnwrap(utc.date(byAdding: .day, value: days, to: day)), calendar: utc)
    }

    func testWeekStripFindsEveryDayOnlyEpisode() throws {
        for (zone, changes) in Self.changeDays {
            for identifier in Self.identifiers {
                let calendar = try calendar(identifier, zone)
                for change in changes {
                    for offset in [-7, -1, 0, 1] {
                        let first = try date(change, plus: offset)
                        let noon = try XCTUnwrap(CalendarStore.localDay(first, calendar: calendar)).addingTimeInterval(12 * 60 * 60)
                        let strip = CalendarMonthGrid.days(14, from: calendar.startOfDay(for: noon), calendar: calendar)
                        let episodes = try (0..<14).map { index in
                            try XCTUnwrap(CalendarStore.airing(
                                airdate: date(first, plus: index), airtime: "", airstamp: nil, calendar: calendar)).day
                        }
                        XCTAssertEqual(strip, episodes, "\(first) \(identifier) \(zone)")
                    }
                }
            }
        }
    }

    /// The Coptic calendar's five-day last month starts on Chile's clock
    /// change in 2026.
    func testMonthThatStartsAtOneInTheMorningFindsItsDays() throws {
        let calendar = try calendar(.coptic, "America/Santiago")
        let first = try XCTUnwrap(CalendarStore.localDay("2026-09-06", calendar: calendar))
        let month = try XCTUnwrap(calendar.dateInterval(of: .month, for: first)?.start)
        XCTAssertEqual(month, first)
        let days = try (0..<5).map { try XCTUnwrap(CalendarStore.localDay(date("2026-09-06", plus: $0), calendar: calendar)) }
        XCTAssertEqual(CalendarMonthGrid.cells(for: month, calendar: calendar).compactMap { $0 }, days)
    }

    /// Calendar loads again when this key changes, so a page left open
    /// overnight, or taken to another time zone, doesn't stay on the old day.
    func testTheCalendarsDayChangesAtMidnightAndWithTheTimeZone() throws {
        for (zone, changes) in Self.changeDays {
            let calendar = try calendar(.gregorian, zone)
            for change in changes {
                let start = try XCTUnwrap(CalendarStore.localDay(change, calendar: calendar))
                let next = try XCTUnwrap(calendar.dateInterval(of: .day, for: start)?.end)
                let key = CalendarDay(now: start, calendar: calendar).key
                XCTAssertEqual(CalendarDay(now: next.addingTimeInterval(-1), calendar: calendar).key, key, zone)
                XCTAssertNotEqual(CalendarDay(now: next, calendar: calendar).key, key, zone)
            }
        }
        // The same moment and the same midnight, in two zones.
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-07-01T04:00:00Z"))
        XCTAssertNotEqual(
            CalendarDay(now: now, calendar: try calendar(.gregorian, "Australia/Brisbane")).key,
            CalendarDay(now: now, calendar: try calendar(.gregorian, "Australia/Sydney")).key
        )
    }

    /// A finale on US television on Sunday 5 April airs on Monday in Sydney,
    /// where that Sunday was 25 hours long.
    func testSeasonThatEndedOnATwentyFiveHourDayIsStillRead() throws {
        for identifier in Self.identifiers {
            let sydney = try calendar(identifier, "Australia/Sydney")
            let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-04-05T22:00:00Z")) // Monday, 8 am
            let window = CalendarStore.upcomingWindow(now: now, calendar: sydney)
            let finale = try XCTUnwrap(CalendarStore.airing(
                airdate: "2026-04-05", airtime: "21:00", airstamp: "2026-04-06T01:00:00+00:00", calendar: sydney))
            XCTAssertTrue(window.contains(finale.day))
            XCTAssertTrue(CalendarStore.seasonOverlaps(
                premiereDate: "2026-02-01", endDate: "2026-04-05", window: window, calendar: sydney), "\(identifier)")
            XCTAssertFalse(CalendarStore.seasonOverlaps(
                premiereDate: "2026-02-01", endDate: "2026-04-04", window: window, calendar: sydney), "\(identifier)")
        }
    }

    /// The day either side is one whole day, whatever the clocks do.
    func testSeasonsADayEitherSideOfTheWindowAreRead() throws {
        for (zone, changes) in Self.changeDays {
            for identifier in Self.identifiers {
                let calendar = try calendar(identifier, zone)
                for change in changes {
                    for offset in [-1, 0, 1, 2] {
                        let day = try date(change, plus: offset)
                        let label = "\(day) \(identifier) \(zone)"
                        let start = try XCTUnwrap(CalendarStore.localDay(day, calendar: calendar))
                        func overlaps(_ premiere: String, _ end: String?, _ window: DateInterval) -> Bool {
                            CalendarStore.seasonOverlaps(premiereDate: premiere, endDate: end, window: window, calendar: calendar)
                        }
                        let opening = CalendarStore.upcomingWindow(now: start.addingTimeInterval(12 * 60 * 60), calendar: calendar)
                        XCTAssertTrue(overlaps("2025-01-01", try date(day, plus: -1), opening), label)
                        XCTAssertFalse(overlaps("2025-01-01", try date(day, plus: -2), opening), label)
                        let closing = DateInterval(start: start.addingTimeInterval(-90 * 24 * 60 * 60), end: start)
                        XCTAssertTrue(overlaps(try date(day, plus: 1), nil, closing), label)
                        XCTAssertFalse(overlaps(try date(day, plus: 2), nil, closing), label)
                    }
                }
            }
        }
    }
}
