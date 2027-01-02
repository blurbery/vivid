import UIKit

/// The words Live's pages share for the event in a channel's name. Times are
/// the viewer's own, and when an event ends is never said, as it's a guess.
enum LiveEventText {
    /// What a row says in place of a title when there's no event.
    static var none: String {
        String(localized: "No Event", comment: "Live: a channel kept for single events, whose playlist says it has none now")
    }

    static var live: String { String(localized: "LIVE") }

    static var ended: String {
        String(localized: "live.event.ended", defaultValue: "Ended", comment: "Live: a match or other event in a channel's name is over")
    }

    /// Where a title goes until the event starts: "Starts in 48m".
    static func wait(until start: Date, at now: Date) -> String {
        String(localized: "Starts in \(length(until: start, at: now))",
               comment: "Live guide: how long until a match or other event starts, for example Starts in 1h 48m")
    }

    /// Under the event: "Started 7:30 pm", "Starts 8:30 pm · in 48m", its time
    /// as the playlist wrote it when it can't be placed, or that it's over.
    /// `isWhole` where there's room to say when one that's over started.
    static func line(_ event: LiveEvent, at now: Date, isWhole: Bool = false) -> String? {
        switch event.stage(at: now) {
        case .none: return none
        case .unplaced: return event.when
        case .live: return event.start.map(started)
        case .upcoming: return event.start.map { starts($0, at: now) }
        case .over:
            guard isWhole, let start = event.start, Calendar.current.isDate(start, inSameDayAs: now) else { return ended }
            return "\(started(start)) · \(ended)"
        }
    }

    private static func started(_ start: Date) -> String {
        String(localized: "Started \(LiveGuideText.time(start))", comment: "Live: when the match or other event that's on started, for example Started 7:30 pm")
    }

    static func starts(_ start: Date, at now: Date) -> String {
        if start.timeIntervalSince(now) < 24 * 3600 {
            return String(localized: "Starts \(LiveGuideText.time(start)) · in \(length(until: start, at: now))",
                          comment: "Live: when a match or other event starts and how long that is, for example Starts 8:30 pm · in 48m")
        }
        return String(localized: "Starts \(start.formatted(dayStyle(start, at: now).hour().minute()))",
                      comment: "Live: the day and time a match or other event starts, for example Starts Saturday 8:30 pm")
    }

    /// "Saturday", or "9 Jan" from six days away.
    static func day(_ date: Date, at now: Date) -> String { date.formatted(dayStyle(date, at: now)) }

    /// A weekday alone could be this week's or next.
    private static func dayStyle(_ date: Date, at now: Date) -> Date.FormatStyle {
        date.timeIntervalSince(now) < 6 * 24 * 3600 ? .dateTime.weekday(.wide) : .dateTime.day().month(.abbreviated)
    }

    private static func length(until start: Date, at now: Date) -> String {
        LiveGuideText.length(minutes: max(1, Int((start.timeIntervalSince(now) / 60).rounded(.up))))
    }

    // MARK: The mark

    static let tone = UIColor(red: 255 / 255, green: 69 / 255, blue: 58 / 255, alpha: 1)

    /// "LIVE" in red, beside a channel's name of `size`.
    static func mark(beside size: CGFloat) -> NSAttributedString {
        let size = (size * 0.88).rounded()
        return NSAttributedString(string: live, attributes: [.font: UIFont.systemFont(ofSize: size, weight: .bold), .kern: size * 0.04, .foregroundColor: tone])
    }
}
