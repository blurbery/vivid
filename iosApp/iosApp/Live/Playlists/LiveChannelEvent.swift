import Foundation

/// The event a playlist puts in a channel's name, for the channels it opens
/// for one match at a time and has no guide for:
/// "Kayo AU 01: South Africa v India @ 31 Dec 07:00 PM ET".
///
/// Only a name that's plainly written that way is read: a channel with its
/// number, a colon or a bar, then the event. Any other is left alone. The time
/// is shown in the playlist's own words, time zone and all. It's worked out
/// here only to tell an event that's over, as playlists leave old names in
/// place, and one that can't be placed counts as over once it must be.
struct LiveChannelEvent: Equatable, Sendable {
    /// How long after its start an event counts as over. A name never says
    /// when it ends.
    static let length: TimeInterval = 4 * 3600

    /// The channel by itself: "Kayo AU 01".
    let channel: String
    /// Nil when the playlist says there's no event.
    let title: String?
    /// "31 Dec 07:00 PM ET", as written. Nil when the name has no time.
    let when: String?
    /// When it's surely over. Nil when the name has no time.
    let ends: Date?

    func isOver(at now: Date) -> Bool { ends.map { now >= $0 } ?? false }

    /// What a row says in place of a title when there's no event.
    static var none: String {
        String(localized: "No Event", comment: "Live: a channel kept for single events, whose playlist says it has none now")
    }

    // MARK: Reading a name

    /// Nil for a name that isn't written this way.
    @MainActor init?(name: String, now: Date = Date()) {
        // Most names are turned away here, before anything is matched.
        guard name.utf8.count < 400, name.utf8.contains(where: { $0 == 0x3A || $0 == 0x7C || $0 == 0x2D }),
              let head = name.firstMatch(of: Self.head) ?? name.firstMatch(of: Self.dashed) else { return nil }
        let rest = String(head.2).trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return nil }
        channel = Self.tidied(head.1)
        if rest.range(of: "no event", options: [.anchored, .caseInsensitive]) != nil {
            title = nil
            when = nil
            ends = nil
            return
        }
        // "(2026-12-31 13:30:00)", which has its year and never its zone.
        if let dated = rest.firstMatch(of: Self.dated), let middle = try? Date(String(dated.2) + "T" + String(dated.3) + "Z", strategy: .iso8601) {
            let title = Self.tidied(rest[..<dated.range.lowerBound])
            guard !title.isEmpty else { return nil }
            self.title = title
            when = String(dated.1)
            ends = middle.addingTimeInterval(12 * 3600 + Self.length)
            return
        }
        guard let stamp = rest.firstMatch(of: Self.stamp), let start = Self.latest(stamp.output, now: now) else {
            title = Self.tidied(rest[...])
            when = nil
            ends = nil
            return
        }
        let title = Self.tidied(rest[..<stamp.range.lowerBound])
        guard !title.isEmpty else { return nil }
        self.title = title
        when = Self.tidied(stamp.words)
        ends = start.addingTimeInterval(Self.length)
    }

    /// A channel, its number, and a colon or a bar. "Wanderers 12:00 Albion" is
    /// a time and not a channel.
    @MainActor private static let head = #/^([^:|]{2,40}?\s\d{1,4})\s?(?::(?=\s|$)|\|)\s*(.*)$/#
    /// "LIVE EVENT 01 - Six Kings Slam". A dash is only taken after a channel
    /// that says it's for events: "BIG 101 - Barrie" is a radio station.
    @MainActor private static let dashed = #/^((?i:(?:[^:|]*\s)?(?:events?|ppv|pay-per-view|games?|match(?:es)?))\s\d{1,3})\s+-\s+(.*)$/#
    /// At the very end: "@ 31 Dec 07:00 PM ET", "@ Dec 31 1:40AM AEST",
    /// "Nov 28 04:00PM ET", "@ 30 Dec 01:30 PM Oslo".
    @MainActor private static let stamp =
        #/\s*@?\s*(?<words>(?:(?<day>\d{1,2})\s+(?<month>[A-Za-z]{3,9})|(?<monthFirst>[A-Za-z]{3,9})\s+(?<daySecond>\d{1,2})),?\s+(?<hour>\d{1,2}):(?<minute>\d\d)\s*(?<half>[AaPp][Mm])?\s*(?<zone>[A-Za-z][A-Za-z0-9+\-]{0,14})?)\s*$/#

    @MainActor private static let dated = #/\s*\(((\d{4}-\d\d-\d\d) (\d\d:\d\d:\d\d))\)\s*$/#

    private static func tidied(_ text: Substring) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " @|-–:,"))
    }

    /// The latest moment a time could mean.
    @MainActor private static func latest(_ stamp: Regex<(Substring, words: Substring, day: Substring?, month: Substring?, monthFirst: Substring?,
                                             daySecond: Substring?, hour: Substring, minute: Substring, half: Substring?, zone: Substring?)>.RegexOutput,
                               now: Date) -> Date? {
        guard let month = months.firstIndex(of: String((stamp.month ?? stamp.monthFirst ?? "").prefix(3)).lowercased()),
              let day = Int(stamp.day ?? stamp.daySecond ?? ""), (1...31).contains(day),
              var hour = Int(stamp.hour), hour < 24, let minute = Int(stamp.minute), minute < 60 else { return nil }
        if let half = stamp.half?.lowercased(), hour <= 12 { hour = hour % 12 + (half == "pm" ? 12 : 0) }
        /// The year isn't written, so it's the one that puts it nearest.
        /// Playlists leave old names in place, and name nothing far ahead.
        func date(in zone: TimeZone) -> Date? {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let year = calendar.component(.year, from: now)
            return (year - 1...year + 1).compactMap { year -> Date? in
                let parts = DateComponents(year: year, month: month + 1, day: day, hour: hour, minute: minute)
                guard let date = calendar.date(from: parts), calendar.component(.day, from: date) == day,
                      date.timeIntervalSince(now) < 30 * 24 * 3600 else { return nil }
                return date
            }.min { abs($0.timeIntervalSince(now)) < abs($1.timeIntervalSince(now)) }
        }
        let zone = stamp.zone.map { $0.uppercased() } ?? ""
        if let place = places[zone].flatMap(TimeZone.init(identifier:)) { return date(in: place) }
        if let (hours, place) = abbreviations[zone], let fixed = TimeZone(secondsFromGMT: Int(hours * 3600)) {
            // "EST" in summer: that hour, or the clock on the wall.
            return [date(in: fixed), place.flatMap(TimeZone.init(identifier:)).flatMap(date)].compactMap { $0 }.max()
        }
        return date(in: .gmt)?.addingTimeInterval(12 * 3600)
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// Names that mean a place's own clock, summer or winter.
    private static let places = [
        "ET": "America/New_York", "CT": "America/Chicago", "MT": "America/Denver", "PT": "America/Los_Angeles",
        "TORONTO": "America/Toronto", "LONDON": "Europe/London", "DUBLIN": "Europe/Dublin", "LISBON": "Europe/Lisbon",
        "PARIS": "Europe/Paris", "MADRID": "Europe/Madrid", "ROME": "Europe/Rome", "BERLIN": "Europe/Berlin",
        "AMSTERDAM": "Europe/Amsterdam", "BRUSSELS": "Europe/Brussels", "ZURICH": "Europe/Zurich", "VIENNA": "Europe/Vienna",
        "OSLO": "Europe/Oslo", "STOCKHOLM": "Europe/Stockholm", "COPENHAGEN": "Europe/Copenhagen", "HELSINKI": "Europe/Helsinki",
        "WARSAW": "Europe/Warsaw", "ATHENS": "Europe/Athens", "ISTANBUL": "Europe/Istanbul", "DUBAI": "Asia/Dubai",
        "SYDNEY": "Australia/Sydney", "MELBOURNE": "Australia/Melbourne", "BRISBANE": "Australia/Brisbane", "PERTH": "Australia/Perth",
        "AUCKLAND": "Pacific/Auckland"
    ]

    /// Names for one offset, and the place whose clock they're loosely used
    /// for. Australia's are used exactly: "AEST" in summer is Brisbane's time.
    private static let abbreviations: [String: (Double, String?)] = [
        "UTC": (0, nil), "GMT": (0, "Europe/London"), "BST": (1, "Europe/London"), "CET": (1, "Europe/Paris"), "CEST": (2, "Europe/Paris"),
        "EST": (-5, "America/New_York"), "EDT": (-4, "America/New_York"), "PST": (-8, "America/Los_Angeles"),
        "PDT": (-7, "America/Los_Angeles"), "AWST": (8, nil), "AEST": (10, nil), "AEDT": (11, nil), "NZST": (12, "Pacific/Auckland"), "NZDT": (13, "Pacific/Auckland")
    ]
}

extension LiveChannelEvent {
    /// Whether the name knows better than the channel's guide, going by its
    /// titles for the next day: it has none, they say nothing is on, or one
    /// title fills the day. A guide with different programmes always wins, and
    /// so does any guide over a name with no time in it.
    func replaces(_ titles: [String]) -> Bool {
        guard let first = titles.first else { return true }
        if titles.allSatisfy(Self.saysNothing) { return title == nil || when != nil }
        guard title != nil, when != nil, titles.count > 2 else { return false }
        return titles.allSatisfy { $0.compare(first, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    /// "No EVENT Today", "No Game Today", "Signing Off".
    static func saysNothing(_ title: String) -> Bool {
        title.wholeMatch(of: #/(?i)\W*(?:no (?:live )?(?:event|game|match|programme|program|broadcast)s?(?: (?:today|scheduled|available|now))?|sign(?:ing)? ?off|off ?air)\W*/#) != nil
    }
}
