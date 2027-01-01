#if os(iOS)
import Foundation

/// The words a channel's past has on iPhone, iPad and iPhone Duo, and when
/// each is said.
enum LiveTouchPastText {
    static var programmes: String {
        String(localized: "Past Programmes", comment: "Live: the list of what a channel has already broadcast, which can be played")
    }

    /// What VoiceOver adds to a channel's row in place of its mark.
    static var catchUp: String {
        String(localized: "Catch-up", comment: "VoiceOver, Live: a channel whose past programmes can be played")
    }

    /// Two different ones in a row wouldn't play.
    static var seemsDown: String {
        String(localized: "Past programmes aren’t playing at the moment.",
               comment: "Live: over a channel's Past Programmes, once two of them in a row wouldn't play")
    }

    static var yesterday: String {
        String(localized: "Yesterday", comment: "Live: the day a past programme was on")
    }

    private static func isYesterday(_ date: Date, now: Date, calendar: Calendar) -> Bool {
        calendar.date(byAdding: .day, value: -1, to: now).map { calendar.isDate(date, inSameDayAs: $0) } ?? false
    }

    private static func style(_ calendar: Calendar, _ locale: Locale) -> Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }

    /// Over a day's programmes: "Earlier Today", "Yesterday", then
    /// "Wednesday 30 December" as the viewer's language writes it. The list
    /// goes back further than a week, so a weekday alone could be either.
    static func heading(_ day: Date, now: Date, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
        if calendar.isDate(day, inSameDayAs: now) {
            return String(localized: "Earlier Today", comment: "Live: over the programmes that have already been on today")
        }
        if isYesterday(day, now: now, calendar: calendar) { return yesterday }
        return day.formatted(style(calendar, locale).weekday(.wide).day().month(.wide))
    }

    /// The day a programme was on, where a time alone would say today. Nil for
    /// today's.
    static func day(_ date: Date, now: Date, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String? {
        if calendar.isDate(date, inSameDayAs: now) { return nil }
        if isYesterday(date, now: now, calendar: calendar) { return yesterday }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        let style = style(calendar, locale)
        return date.formatted(days < 7 ? style.weekday(.wide) : style.weekday(.abbreviated).day().month(.abbreviated))
    }

    /// "Yesterday, 7:30 pm to 9:00 pm · 1h 30m", for a programme that's over.
    static func when(_ programme: LiveProgramme, now: Date) -> String {
        let times = "\(LiveGuideText.range(programme)) · \(LiveGuideText.length(seconds: programme.seconds))"
        return day(programme.start, now: now).map { "\($0), \(times)" } ?? times
    }

    /// "1 hour, 30 minutes".
    static func spokenLength(_ seconds: TimeInterval) -> String {
        let whole = Duration.seconds(max(60, (seconds / 60).rounded() * 60))
        return whole.formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }
}
#endif
