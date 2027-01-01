import Foundation

/// Times as playlists write them: no year, often a place for a zone, and
/// sometimes no day.
enum LiveEventClock {
    /// How far a time that could be anywhere's can be from GMT's.
    static let furthest: TimeInterval = 12 * 3600

    /// The hour and minutes, from "7:30" and "pm".
    static func time(_ hour: Substring, _ minute: Substring?, _ half: Substring?) -> (hour: Int, minute: Int)? {
        guard var hour = Int(hour), hour < 24, let minute = Int(minute ?? "0"), minute < 60 else { return nil }
        if let half = half?.lowercased() {
            // "13:30 AM" and "0 pm" are no time at all.
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (half == "pm" ? 12 : 0)
        }
        return (hour, minute)
    }

    /// "Dec" or "December".
    static func month(_ name: Substring) -> Int? { months.firstIndex(of: name.prefix(3).lowercased()).map { $0 + 1 } }

    static func date(year: Int, month: Int, day: Int, _ time: (hour: Int, minute: Int), in zone: TimeZone) -> Date? {
        let calendar = calendar(zone)
        guard (1...12).contains(month), (1...31).contains(day),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: time.hour, minute: time.minute)),
              calendar.component(.day, from: date) == day, isAt(date, time, calendar) else { return nil }
        return date
    }

    /// Whether a date really is at a time. Half past two isn't on any clock on
    /// the night it goes forward, and is moved on an hour.
    private static func isAt(_ date: Date, _ time: (hour: Int, minute: Int), _ calendar: Calendar) -> Bool {
        calendar.component(.hour, from: date) == time.hour && calendar.component(.minute, from: date) == time.minute
    }

    /// The year isn't written, so it's the one that puts it nearest.
    /// Playlists leave old names in place, and name nothing far ahead.
    static func nearest(to now: Date, month: Int, day: Int, _ time: (hour: Int, minute: Int), in zone: TimeZone) -> Date? {
        let year = calendar(zone).component(.year, from: now)
        // By noon where the time isn't on that year's clock, which every day
        // has: it isn't taken for another year's.
        var nearest: (year: Int, away: TimeInterval)?
        for year in year - 1...year + 1 {
            guard let noon = date(year: year, month: month, day: day, (12, 0), in: zone) else { continue }
            let away = (date(year: year, month: month, day: day, time, in: zone) ?? noon).timeIntervalSince(now)
            if away < 30 * 24 * 3600, abs(away) < nearest?.away ?? .infinity { nearest = (year, abs(away)) }
        }
        return nearest.flatMap { date(year: $0.year, month: month, day: day, time, in: zone) }
    }

    /// A time with no day: that day's, when the playlist was read. One read
    /// after midnight can still name the night before's.
    static func onTheDay(of listed: Date, _ time: (hour: Int, minute: Int), in zone: TimeZone, length: TimeInterval) -> Date? {
        let calendar = calendar(zone)
        guard let start = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: listed),
              let before = calendar.date(byAdding: .day, value: -1, to: start), isAt(start, time, calendar) else { return nil }
        return rounded(before).addingTimeInterval(length) > listed ? before : start
    }

    /// The midnight after a moment, by the clock its time is on.
    static func nextDay(after date: Date, in zone: TimeZone) -> Date {
        let calendar = calendar(zone)
        return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date)) ?? date
    }

    /// Whether a title that names a day of the week is on that one: "Saturday
    /// Brawl". One that names none could be on any.
    static func isOn(_ start: Date, _ title: String, in zone: TimeZone) -> Bool {
        let calendar = calendar(zone), title = title.lowercased(), days = calendar.weekdaySymbols.map { $0.lowercased() }
        guard days.contains(where: title.contains) else { return true }
        return title.contains(days[calendar.component(.weekday, from: start) - 1])
    }

    /// Some playlists say when the picture starts, two minutes before the
    /// hour. That's the hour.
    static func rounded(_ start: Date) -> Date {
        let quarter = 900.0, past = start.timeIntervalSince1970.truncatingRemainder(dividingBy: quarter)
        return past >= quarter - 180 ? start.addingTimeInterval(quarter - past) : start
    }

    // MARK: Zones

    static let newYork = TimeZone(identifier: "America/New_York") ?? .gmt
    static let london = TimeZone(identifier: "Europe/London") ?? .gmt

    /// The clock a zone's name means, or nil for one that isn't known. Those
    /// with a place are loosely used for its clock, summer and winter.
    static func zone(_ name: Substring?) -> TimeZone? {
        guard let name = name?.uppercased() else { return nil }
        if let place = places[name] { return TimeZone(identifier: place) }
        return offsets[name].flatMap { TimeZone(secondsFromGMT: $0 * 3600) }
    }

    /// Whether a word right after a time may be its zone: a place, or a zone
    /// that's known by name and not by its clock. "UFC" and "AEW" aren't.
    static func mayBeZone(_ word: Substring) -> Bool {
        let name = word.uppercased()
        // "GMT-1".
        if let zone = name.wholeMatch(of: #/([A-Z]{2,4})[+\-]\d{1,2}(?::?\d\d)?/#)?.1 { return places[String(zone)] != nil || offsets[String(zone)] != nil }
        return places[name] != nil || (word == Substring(name) && others.contains(name))
    }

    /// Zones that are only told from a title, as their letters can mean two
    /// places or aren't kept above.
    private static let others: Set<String> = ["IST", "SGT", "HKT", "JST", "KST", "PKT", "GST", "MSK", "EET", "EEST", "WET", "WEST", "SAST", "BRT", "ART", "PHT", "WIB", "AKST", "AKDT", "HST"]

    private static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = zone
        return calendar
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// Names that mean a place's own clock, summer or winter.
    private static let places = [
        "ET": "America/New_York", "CT": "America/Chicago", "MT": "America/Denver", "PT": "America/Los_Angeles",
        "EST": "America/New_York", "EDT": "America/New_York", "PST": "America/Los_Angeles", "PDT": "America/Los_Angeles",
        "CST": "America/Chicago", "CDT": "America/Chicago", "MST": "America/Denver", "MDT": "America/Denver",
        "GMT": "Europe/London", "BST": "Europe/London", "CET": "Europe/Paris", "CEST": "Europe/Paris",
        "NZST": "Pacific/Auckland", "NZDT": "Pacific/Auckland",
        "TORONTO": "America/Toronto", "LONDON": "Europe/London", "DUBLIN": "Europe/Dublin", "LISBON": "Europe/Lisbon",
        "PARIS": "Europe/Paris", "MADRID": "Europe/Madrid", "ROME": "Europe/Rome", "BERLIN": "Europe/Berlin",
        "AMSTERDAM": "Europe/Amsterdam", "BRUSSELS": "Europe/Brussels", "ZURICH": "Europe/Zurich", "VIENNA": "Europe/Vienna",
        "OSLO": "Europe/Oslo", "STOCKHOLM": "Europe/Stockholm", "COPENHAGEN": "Europe/Copenhagen", "HELSINKI": "Europe/Helsinki",
        "WARSAW": "Europe/Warsaw", "ATHENS": "Europe/Athens", "ISTANBUL": "Europe/Istanbul", "DUBAI": "Asia/Dubai",
        "SYDNEY": "Australia/Sydney", "MELBOURNE": "Australia/Melbourne", "BRISBANE": "Australia/Brisbane", "PERTH": "Australia/Perth",
        "AUCKLAND": "Pacific/Auckland"
    ]

    /// Names for one offset. Australia's are used exactly: "AEST" in summer is
    /// Brisbane's time.
    private static let offsets = ["UTC": 0, "AWST": 8, "AEST": 10, "AEDT": 11]
}
