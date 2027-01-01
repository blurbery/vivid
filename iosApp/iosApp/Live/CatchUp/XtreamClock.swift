import Foundation

/// The clock an Xtream service runs on, from its sign-in reply.
///
/// Its archive is asked for by the time on that clock, written with nothing
/// to say which zone it's in. An hour out is the wrong programme with no
/// error, so this is worked out from what the service sent and never from the
/// device's own zone.
struct XtreamClock: Codable, Hashable, Sendable {
    /// How far its clock was ahead of UTC, in seconds, and when that was. Nil
    /// when it didn't give a time and a stamp that go together.
    private(set) var measured: Int?
    private(set) var measuredAt: Int?
    /// The zone it says it's in, which can be the wrong one.
    private(set) var zone: String?

    /// One that says nothing, whose times are taken for UTC.
    init() {}

    /// Nil when there's nothing in it to go by.
    init?(zone: String?, timeNow: String?, timestampNow: Int?) {
        let zone = zone?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.zone = Self.zone(named: zone) == nil ? nil : zone
        if let stamp = timestampNow, stamp > 0, let time = timeNow.flatMap(Self.seconds) {
            // A moment can pass between the two. Minutes can't, and then
            // they aren't the same clock.
            let ahead = Int((Double(time - stamp) / Double(Self.quarter)).rounded()) * Self.quarter
            if Self.isOffset(ahead), abs(time - stamp - ahead) <= 300 { (measured, measuredAt) = (ahead, stamp) }
        }
        guard measured != nil || self.zone != nil else { return nil }
    }

    // MARK: How far ahead

    /// How far ahead of UTC its clock is at a moment, which can be before or
    /// after a night the clocks change.
    ///
    /// What was measured comes first. It was only true then, so when the zone
    /// it names says the same of that moment, the zone is right and is asked
    /// about this one. A zone that says otherwise is the wrong one.
    func offset(at moment: Int) -> Int {
        let zone = zone.flatMap(Self.zone)
        func named(_ moment: Int) -> Int? { zone?.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(moment))) }
        guard let measured else { return named(moment) ?? 0 }
        guard let measuredAt, named(measuredAt) == measured else { return measured }
        return named(moment) ?? measured
    }

    /// The same, by the channel's own programmes where they can say. The time
    /// written beside a programme comes from the clock the archive is named
    /// by, and is right on both sides of a change. `listings` are in order.
    func offset(at moment: Int, in listings: [XtreamPastListing]) -> Int {
        guard let place = listings.lastIndex(where: { $0.start <= moment }), moment < listings[place].end,
              let written = accepted(listings[place].offset) else { return offset(at: moment) }
        // Part-way through the one that was on as the clocks changed. Only a
        // zone that says the same as both programmes knows when that was, or,
        // where the next one says nothing, as this one and the clock measured.
        let here = offset(at: moment)
        guard here != written, offset(at: listings[place].start) == written else { return written }
        let next = listings.indices.contains(place + 1) ? accepted(listings[place + 1].offset) : nil
        return next == here || (next == nil && measured != nil) ? here : written
    }

    /// An hour either way is the clocks changing. Further out, the times were
    /// written in some other zone.
    private func accepted(_ offset: Int?) -> Int? {
        guard let offset else { return nil }
        return measured.map { abs(offset - $0) <= 3600 } ?? true ? offset : nil
    }

    // MARK: Text

    private static let quarter = 15 * 60

    private static func isOffset(_ seconds: Int) -> Bool { (-12 * 3600...14 * 3600).contains(seconds) }

    /// How far ahead the clock was that wrote `text` for the moment `stamp`.
    /// Nil when that's no whole number of quarter hours, or too many of them.
    static func offset(of text: String, at stamp: Int) -> Int? {
        guard let seconds = seconds(text), (seconds - stamp) % quarter == 0, isOffset(seconds - stamp) else { return nil }
        return seconds - stamp
    }

    /// "2026-12-31 20:00:00" as if it were UTC, with the seconds left out by
    /// some. Nil for anything else, and for one that says its zone.
    static func seconds(_ text: String) -> Int? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.split(omittingEmptySubsequences: false) { "-/:_ T".contains($0) }
        guard (5...6).contains(parts.count), parts[0].count == 4, parts.dropFirst().allSatisfy({ $0.count == 2 }),
              parts.allSatisfy({ $0.utf8.allSatisfy { (0x30...0x39).contains($0) } }) else { return nil }
        return Array(parts.joined().utf8).withUnsafeBytes(XMLTVText.time)
    }

    /// The same way back, as an archive's start is written: whole minutes, as
    /// "2026-12-31:20-00". Worked out here, as a calendar or a locale of the
    /// device's own would write other numbers.
    static func text(_ moment: Int, offset: Int) -> String {
        let local = moment + offset, day = Int((Double(local) / 86_400).rounded(.down)), minute = (local - day * 86_400) / 60
        // Days since 1 March of the year 0, in years that end in February.
        let days = day + 719_468, era = days / 146_097, inEra = days % 146_097
        let year = (inEra - inEra / 1460 + inEra / 36_524 - inEra / 146_096) / 365
        let inYear = inEra - (365 * year + year / 4 - year / 100), shifted = (5 * inYear + 2) / 153
        let month = shifted < 10 ? shifted + 3 : shifted - 9
        func two(_ number: Int) -> String { number < 10 ? "0" + String(number) : String(number) }
        return [String(era * 400 + year + (month <= 2 ? 1 : 0)), two(month), two(inYear - (153 * shifted + 2) / 5 + 1)].joined(separator: "-")
            + ":" + two(minute / 60) + "-" + two(minute % 60)
    }

    /// Only a place or UTC. The system also takes short names, and reads
    /// "BST" as Bangladesh's.
    private static func zone(named name: String) -> TimeZone? {
        guard name.contains("/") || ["UTC", "GMT"].contains(where: name.uppercased().hasPrefix) else { return nil }
        return TimeZone(identifier: name)
    }
}
