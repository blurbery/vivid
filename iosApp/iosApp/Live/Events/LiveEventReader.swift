import Foundation

/// Reads the event in a channel's name.
///
/// Only a name that's plainly written that way is read: a channel with its
/// number, then a colon or a bar, then the event. Any other is left alone.
///
/// Each way playlists have of writing one is a rule of its own, tried in the
/// order of `rules`. To read another, write a rule and add it there, with names
/// like the ones it's for in `LiveEventTests`.
@MainActor
struct LiveEventReader {
    var now = Date()
    /// When the playlist was first read with this name, which is the day a
    /// time with no date is on, and when it was last. Never for both when
    /// that isn't known.
    var listed: Date?
    var again: Date?

    /// Nil for a name that isn't written this way.
    func read(_ name: String) -> LiveEvent? {
        // Most names are turned away here, before anything is matched.
        guard name.utf8.count < 400, name.utf8.contains(where: { $0 == 0x3A || $0 == 0x7C || $0 == 0x2D }) else { return nil }
        // Any number of spaces is one, which also keeps the rules quick.
        let name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if let event = fixture(name) { return event }
        guard let parts = parts(of: name) else { return nil }
        guard !parts.rest.isEmpty else { return .nothing(on: parts.channel, isBlank: true) }
        for rule in Self.rules {
            switch rule(self)(parts) {
            case .event(let event): return event
            case .nothing: return nil
            case .another: continue
            }
        }
        return .written(Self.tidied(parts.rest[...]), on: parts.channel)
    }

    /// Whether a name could say a time and no day, looked at for every channel
    /// as a list is read.
    nonisolated static func mayHaveNoDay(_ name: String) -> Bool {
        ["event", "ppv", "pay-per-view", "game", "match"].contains { name.range(of: $0, options: .caseInsensitive) != nil }
    }

    /// Whether a name has a time in it at all, as one whose event can be placed
    /// does. Search looks at every channel it finds, and most have none.
    nonisolated static func saysATime(_ name: String) -> Bool {
        // The digit before, its colon, and the "p" of its "pm".
        var digit = false, colon = false, half = false
        for letter in name.unicodeScalars {
            let isDigit = ("0"..."9").contains(letter)
            if colon, isDigit { return true }
            if half, letter == "M" || letter == "m" { return true }
            (colon, half) = (digit && letter == ":", digit && ["A", "a", "P", "p"].contains(letter))
            // "7 PM" as well as "7PM", with any space that `read(_:)` takes.
            digit = isDigit || (digit && letter.properties.isWhitespace)
        }
        return false
    }

    // MARK: The channel

    /// A name, taken apart where its channel ends.
    private struct Parts {
        /// "Harbour AU 01".
        let channel: String
        /// "Albion v Harbour @ 31 Dec 07:00 PM ET".
        let rest: String
        /// The channel says it's for events.
        let isForEvents: Bool
        let sport: LiveEventSport
    }

    private func parts(of name: String) -> Parts? {
        func parts(_ channel: Substring, _ rest: Substring, _ isForEvents: Bool) -> Parts {
            let channel = Self.tidied(channel)
            return Parts(channel: channel, rest: rest.trimmingCharacters(in: .whitespaces), isForEvents: isForEvents || channel.firstMatch(of: Self.events) != nil,
                         sport: LiveEventSport(of: name))
        }
        // The dash first, as an event can have a number and a colon too.
        if let head = name.firstMatch(of: Self.dashed) { return parts(head.1, head.2, true) }
        if let head = name.firstMatch(of: Self.head) { return parts(head.1, head.2, false) }
        return name.wholeMatch(of: Self.blank).map { parts($0.1, "", false) }
    }

    /// A channel, its number, and a colon or a bar. "Wanderers 12:00 Albion" is
    /// a time and not a channel.
    private static let head = #/^([^:|]{2,40}?\s\d{1,4})\s?(?::(?=\s|$)|\|)\s*(.*)$/#
    /// "LIVE EVENT 01 - Six Kings Slam". A dash is only taken after a channel
    /// that says it's for events: "TIDE 101 - Harbour" is a radio station.
    private static let dashed = #/^((?i:(?:[^:|]*\s)?(?:events?|ppv|pay-per-view|games?|match(?:es)?))\s\d{1,3})\s+-\s+(.*)$/#
    /// "FA Cup 04 |", "LIVE EVENT 31 -".
    private static let blank = #/([^:|]{2,40}?\d{1,4})\s?[:|\-]\s*/#
    private static let events = #/(?i)\b(?:events?|ppv|pay-per-view)\b/#

    // MARK: The event

    private enum Answer {
        case event(LiveEvent)
        /// It isn't an event's name after all.
        case nothing
        /// It isn't written this rule's way.
        case another
    }

    private static let rules: [(LiveEventReader) -> (Parts) -> Answer] = [noEvent, datedInBrackets, dayAndTime, datedInFull, timeAlone, timeAtTheEnd]

    /// "NO EVENT".
    private func noEvent(_ parts: Parts) -> Answer { parts.rest.firstMatch(of: Self.nothing) == nil ? .another : .event(.nothing(on: parts.channel)) }

    private static let nothing = #/^(?i:no (?:live |scheduled )?(?:events?|match(?:es)?|games?)(?: (?:today|tonight|scheduled|available|streaming|now|at this time|at the moment))*(?:\W*|\s*[-:|(].*)$)/#

    /// "(2026-12-31 13:30:00)", which has its year and never its zone.
    private func datedInBrackets(_ parts: Parts) -> Answer {
        guard let dated = parts.rest.firstMatch(of: Self.dated),
              let middle = try? Date(String(dated.2) + "T" + String(dated.3) + "Z", strategy: .iso8601) else { return .another }
        return answer(parts, parts.rest[..<dated.range.lowerBound]) { .written($0, on: parts.channel, when: String(dated.1), middle: middle, parts.sport) }
    }

    private static let dated = #/\s*\(((\d{4}-\d\d-\d\d) (\d\d:\d\d:\d\d))\)\s*$/#

    /// "@ 31 Dec 07:00 PM ET", and "@ Dec 31 08:15 PM ET - Second Feed" for
    /// another feed of one.
    private func dayAndTime(_ parts: Parts) -> Answer {
        let feed = parts.rest.firstMatch(of: Self.feed), body = feed.map { String($0.1) } ?? parts.rest
        guard let stamp = body.firstMatch(of: Self.stamp), let (date, isPlaced) = moment(stamp.output) else { return .another }
        var title = body[..<stamp.range.lowerBound]
        // Some write the time twice, in two places' time.
        if let first = title.firstMatch(of: Self.stamp), moment(first.output) != nil { title = title[..<first.range.lowerBound] }
        return answer(parts, title) { title in
            let title = feed.map { "\(title) - \(Self.tidied($0.2))" } ?? title, when = Self.tidied(stamp.words)
            return isPlaced ? .placed(title, on: parts.channel, when: when, at: date, parts.sport)
                : .written(title, on: parts.channel, when: when, middle: date, parts.sport)
        }
    }

    /// At the very end: "@ 31 Dec 07:00 PM ET", "@ Dec 31 1:40AM AEST",
    /// "Nov 28 04:00PM ET", "@ 30 Dec 01:30 PM Oslo".
    private static let stamp =
        #/\s*@?\s*(?<words>(?:(?<day>\d{1,2})\s+(?<month>[A-Za-z]{3,9})|(?<monthFirst>[A-Za-z]{3,9})\s+(?<daySecond>\d{1,2})),?\s+(?<hour>\d{1,2}):(?<minute>\d\d)\s*(?:(?<half>[AaPp][Mm])\b)?\s*(?<zone>[A-Za-z][A-Za-z0-9+\-]{0,14})?)\s*$/#
    /// "@ Dec 31 08:15 PM ET - Second Feed".
    private static let feed = #/^(.*@\s*[A-Za-z0-9 ]{3,14}\s\d{1,2}:\d\d\s*[AaPp][Mm]\s+[A-Z]{2,4})\s+-\s+(\S.{0,40})$/#

    /// The moment a time means, and whether its zone says so. For one that
    /// could be anywhere's it's GMT's.
    private func moment(_ stamp: Regex<(Substring, words: Substring, day: Substring?, month: Substring?, monthFirst: Substring?, daySecond: Substring?,
                                      hour: Substring, minute: Substring, half: Substring?, zone: Substring?)>.RegexOutput) -> (Date, isPlaced: Bool)? {
        guard let month = (stamp.month ?? stamp.monthFirst).flatMap(LiveEventClock.month), let day = Int(stamp.day ?? stamp.daySecond ?? ""),
              let time = LiveEventClock.time(stamp.hour, stamp.minute, stamp.half) else { return nil }
        let zone = LiveEventClock.zone(stamp.zone)
        return LiveEventClock.nearest(to: now, month: month, day: day, time, in: zone ?? .gmt).map { ($0, zone != nil) }
    }

    /// "| Saturday, 15 February 2025 15:00".
    private func datedInFull(_ parts: Parts) -> Answer {
        guard let dated = parts.rest.firstMatch(of: Self.fullDate), let month = LiveEventClock.month(dated.2), let day = Int(dated.1), let year = Int(dated.3),
              let time = LiveEventClock.time(dated.4, dated.5, nil), let middle = LiveEventClock.date(year: year, month: month, day: day, time, in: .gmt) else { return .another }
        return answer(parts, parts.rest[..<dated.range.lowerBound]) { .written($0, on: parts.channel, when: Self.tidied(dated.output.0), middle: middle, parts.sport) }
    }

    private static let fullDate = #/\s*\|?\s*(?:[A-Za-z]+day,?\s+)?(\d{1,2})\s+([A-Za-z]{3,9})\s+(\d{4})\s+(\d{1,2}):(\d\d)\s*$/#

    /// "8pm Harbour Slam": a time and no day, which is that day's and New
    /// York's. Only a channel for events changes its name each day. Others are
    /// written so for a whole week, or are left from months ago.
    private func timeAlone(_ parts: Parts) -> Answer {
        guard parts.isForEvents else { return .another }
        let isUndated = again == .distantFuture
        let first = parts.rest.wholeMatch(of: Self.hourFirst), last = first == nil ? parts.rest.firstMatch(of: Self.hourLast) : nil
        guard let hour = first?.hour ?? last?.hour, let words = first?.words ?? last?.words, let title = first?.title ?? last.map({ parts.rest[..<$0.range.lowerBound] }),
              let time = LiveEventClock.time(hour, first?.minute ?? last?.minute, first?.half ?? last?.half) else { return .another }
        return answer(parts, title) { title in
            let when = Self.tidied(words), written = first?.zone ?? last?.zone
            // None is New York's, and one that isn't known is nowhere's.
            let zone: TimeZone? = written == nil ? LiveEventClock.newYork : LiveEventClock.zone(written)
            let unplaced = LiveEvent.written(title, on: parts.channel, when: when)
            // "8pm London Derby" may be London's time, or only a match there.
            if first != nil, written == nil, let word = title.split(separator: " ").first, LiveEventClock.mayBeZone(word) { return unplaced }
            guard !isUndated, let zone, let start = LiveEventClock.onTheDay(of: listed ?? now, time, in: zone, length: parts.sport.length),
                  LiveEventClock.isOn(start, title, in: zone) else { return unplaced }
            // Still there the next day, it may be on again or only left
            // behind, so it's shown as it's written.
            if let again, again >= LiveEventClock.nextDay(after: start, in: zone), again > LiveEventClock.rounded(start).addingTimeInterval(parts.sport.length) { return unplaced }
            return .placed(title, on: parts.channel, when: when, at: start, parts.sport)
        }
    }

    /// "8pm Harbour Slam".
    private static let hourFirst =
        #/(?<words>(?<hour>\d{1,2})(?::(?<minute>\d\d))?\s?(?<half>[AaPp][Mm])(?:\s+(?<zone>(?i:[ECMP][SD]?T|GMT|UTC|BST|CES?T|A[EW][SD]T|NZ[SD]T))\b(?![+\-]\d))?)[\s:\-]+(?<title>\S.*)/#
    /// At the very end, with no day: "@ 06:30 pm".
    private static let hourLast =
        #/\s*@\s*(?<words>(?<hour>\d{1,2})(?::(?<minute>\d\d))?\s*(?<half>[AaPp][Mm])\s*(?<zone>[A-Za-z]{2,12})?)\s*$/#

    /// "@ 06:30 pm" on any other channel.
    private func timeAtTheEnd(_ parts: Parts) -> Answer {
        guard let last = parts.rest.firstMatch(of: Self.hourLast) else { return .another }
        return answer(parts, parts.rest[..<last.range.lowerBound]) { .written($0, on: parts.channel, when: Self.tidied(last.words)) }
    }

    /// "EPL02: Albion 19:30 Wanderers 30/12", which is how playlists write
    /// Britain's football, by its own clock. Its channel has no space before
    /// the number, so it's told apart from the rest by the whole name.
    private func fixture(_ name: String) -> LiveEvent? {
        guard let fixture = name.wholeMatch(of: Self.fixture), let day = Int(fixture.day), let month = Int(fixture.month),
              let time = LiveEventClock.time(fixture.hour, fixture.minute, nil),
              let start = LiveEventClock.nearest(to: now, month: month, day: day, time, in: LiveEventClock.london) else { return nil }
        let title = String(localized: "\(Self.tidied(fixture.home)) vs. \(Self.tidied(fixture.away))", comment: "Live guide: the two teams in a match, for example Albion vs. Wanderers")
        return .placed(title, on: Self.tidied(fixture.channel),
                       when: "\(fixture.day)/\(fixture.month) \(fixture.hour):\(fixture.minute)", at: start, .football)
    }

    /// "EFL 04| Wanderers 15:00 Albion (CH) 19/09".
    private static let fixture =
        #/(?<channel>(?i:[^:|]*\b(?:EPL|EFL|FA Cup|Premier League|Premiership|League Cup|Carabao Cup|Scottish (?:League )?Cup|SPFL)) ?\d{1,3})[^:|]{0,3}[:|]\s*(?<home>\S.*?)\s+(?<hour>\d{1,2}):(?<minute>\d\d)\s+(?<away>\S.*?)\s*(?:\([A-Z0-9]{1,4}\)\s*)?(?<day>\d{1,2})/(?<month>\d{1,2})\s*/#

    // MARK: Words

    /// The event with its title tidied. A time with nothing before it is no
    /// event.
    private func answer(_ parts: Parts, _ title: Substring, _ event: (String) -> LiveEvent) -> Answer {
        let title = Self.tidied(title)
        return title.isEmpty ? .nothing : .event(event(title))
    }

    private static func tidied(_ text: Substring) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " @|-–:,"))
    }
}
