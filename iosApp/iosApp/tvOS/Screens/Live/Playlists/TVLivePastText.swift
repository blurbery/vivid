#if os(tvOS)
import Foundation

/// The words for a channel's past on Apple TV: its days, when something was
/// on, and where a viewer who isn't at live has got to.
enum TVLivePastText {
    /// The mark a channel with a past has, which opens it everywhere.
    static let symbol = "clock.arrow.circlepath"

    static var title: String {
        String(localized: "Past Programmes", comment: "Live TV: what has been on a channel, for one whose service keeps it")
    }

    static var catchUp: String {
        String(localized: "Catch-up", comment: "Live TV: VoiceOver says it of a channel whose past programmes can be played")
    }

    /// Two different programmes in a row wouldn't play.
    static var seemsDown: String {
        String(localized: "Past programmes aren’t playing at the moment.",
               comment: "Live TV: over the list of a channel's past programmes, after more than one of them wouldn't play")
    }

    /// For one its service says it hasn't kept.
    static var notKept: String { String(localized: "Unavailable") }

    /// For an hour nothing is known about, which still plays.
    static var unknown: String { String(localized: "No Guide", comment: "A live channel whose playlist doesn't say what's on") }

    // MARK: Days

    /// A day's heading: "Earlier Today", "Yesterday" or "Wednesday 30 December".
    static func heading(_ day: Date, now: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        if calendar.isDate(day, inSameDayAs: now) {
            return String(localized: "Earlier Today", comment: "Live TV: heading over today's past programmes")
        }
        return isYesterday(day, now: now, calendar) ? yesterday : date(day, calendar)
    }

    /// The day something was on, nil for today: "Yesterday", "Tuesday", or the
    /// date once a weekday could mean two of them.
    static func day(_ date: Date, now: Date, calendar: Calendar = .autoupdatingCurrent) -> String? {
        if calendar.isDate(date, inSameDayAs: now) { return nil }
        if isYesterday(date, now: now, calendar) { return yesterday }
        guard let week = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)), date >= week else {
            return Self.date(date, calendar)
        }
        return LiveGuideText.day(date)
    }

    private static var yesterday: String { String(localized: "Yesterday", comment: "Live TV: the day a past programme was on") }

    private static func isYesterday(_ date: Date, now: Date, _ calendar: Calendar) -> Bool {
        calendar.date(byAdding: .day, value: -1, to: now).map { calendar.isDate(date, inSameDayAs: $0) } ?? false
    }

    private static func date(_ date: Date, _ calendar: Calendar) -> String {
        var style = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    // MARK: A past programme

    /// "Yesterday, 7:30 pm to 9:00 pm · 1h 30m".
    static func when(start: Date, end: Date, isKept: Bool = true, now: Date) -> String {
        let range = String(localized: "\(LiveGuideText.time(start)) to \(LiveGuideText.time(end))",
                           comment: "When a title on a Live channel starts and ends, for example 7:10 pm to 8:10 pm")
        let tail = isKept ? LiveGuideText.length(seconds: end.timeIntervalSince(start)) : notKept
        return [day(start, now: now), "\(range) · \(tail)"].compactMap { $0 }.joined(separator: ", ")
    }

    // MARK: Where the viewer is

    /// What Live's player knows, in plain values.
    struct Place: Equatable {
        var standing: LiveStanding
        /// What's on the screen, and when it ends.
        var start: Date?
        var end: Date?
        var isPaused: Bool
        /// Seconds still held, once no more of the channel is being kept.
        var left: TimeInterval?

        /// What's on the screen has ended, and comes from the channel's past.
        var isPast: Bool { standing.reach != nil && end.map { $0 <= standing.now } == true }
        /// Far enough from live to say so.
        var isBehind: Bool { !standing.isLive && standing.behind >= 1.5 }

        /// Beside the channel's name at full screen: "16m behind live", when a
        /// past programme was on, or what's held for Play on a channel with no
        /// past. Nil at live.
        var words: String? {
            guard !standing.isLive else { return nil }
            if isPast, let start { return [day(start, now: standing.now), LiveGuideText.time(start)].compactMap { $0 }.joined(separator: ", ") }
            if standing.reach == nil, let left {
                return isPaused
                    ? String(localized: "\(gap(left)) held, then live", comment: "Live TV, paused: no more of the channel is being kept. Play shows this much and then joins it live, for example 12m held, then live")
                    : String(localized: "\(gap(left)) left, then live", comment: "Live TV: how much of what was kept during a pause is still to play before the channel is live again")
            }
            guard isBehind else { return nil }
            return standing.reach == nil && isPaused
                ? String(localized: "\(gap(standing.behind)) held", comment: "Live TV, paused: how much of the channel is being kept for Play, for example 6m held")
                : String(localized: "\(gap(standing.behind)) behind live", comment: "Live TV: how far behind the broadcast the viewer is, for example 16m behind live")
        }

        /// VoiceOver's value for the timeline: "8:24 pm, 6 minutes behind live".
        var spoken: String {
            let time = LiveGuideText.time(standing.moment)
            guard isBehind else { return "\(time), \(String(localized: "Live"))" }
            let units: Set<Duration.UnitsFormatStyle.Unit> = standing.behind < 60 ? [.seconds] : [.days, .hours, .minutes]
            let gap = Duration.seconds(standing.behind.rounded(.down)).formatted(.units(allowed: units, width: .wide, fractionalPart: .hide(rounded: .down)))
            return "\(time), \(String(localized: "\(gap) behind live", comment: "Live TV: how far behind the broadcast the viewer is, for example 16m behind live"))"
        }
    }

    /// "45s" for less than a minute, then whole minutes: "6m", "1h 4m".
    static func gap(_ seconds: TimeInterval) -> String {
        guard seconds >= 60 else { return Duration.seconds(max(0, seconds.rounded(.down))).formatted(.units(allowed: [.seconds], width: .narrow)) }
        return LiveGuideText.length(minutes: Int(seconds / 60))
    }
}

extension TVLivePastText.Place {
    /// Nil on a channel with no past that's at live, where there's nothing to
    /// say. `programme` is what's on the screen.
    @MainActor
    init?(_ player: LiveBroadcastPlayer, showing programme: LiveProgramme?) {
        guard let standing = player.standing else { return nil }
        var left: TimeInterval?
        if let room = player.room, room.hasRunOut, !player.isInPast { left = max(0, (room.end ?? player.lastTime) - player.lastTime) }
        self.init(standing: standing, start: programme?.start, end: programme?.end, isPaused: player.isPaused, left: left)
    }
}
#endif
