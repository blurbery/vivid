#if os(iOS)
import Foundation

/// The times a playlist's guide can be asked about on iPhone and the closed
/// iPhone Duo: now, then each half hour for as far as the guide is known to
/// go, a day at most. Plain values, so the rules can be checked by
/// themselves.
struct LiveTouchTimes: Equatable {
    static let step: TimeInterval = 30 * 60
    static let furthest: TimeInterval = 24 * 3600

    let now: Date
    /// The half hours after now, soonest first. One that has passed isn't
    /// here any more.
    let slots: [Date]

    /// - Parameter reach: when the guide runs out, as far as anyone has
    ///   seen. Nil when nothing is known of it, which leaves only now.
    init(now: Date, reach: Date?, calendar: Calendar = .current) {
        self.now = now
        guard let reach, let first = Self.halfHour(after: now, calendar: calendar) else {
            slots = []
            return
        }
        let last = min(reach, now.addingTimeInterval(Self.furthest))
        var slots: [Date] = []
        var slot = first
        // A programme has to be on at a time for it to be worth choosing.
        while slot < last {
            slots.append(slot)
            slot = slot.addingTimeInterval(Self.step)
        }
        self.slots = slots
    }

    /// The next half hour on the clock, never the one that's just struck.
    ///
    /// Counted on from the moment itself. Putting the date together again
    /// from its clock reading goes wrong in the hour a clock goes back
    /// through twice: the reading is the first time round's as well, and the
    /// half hour that follows that one is already past.
    static func halfHour(after date: Date, calendar: Calendar) -> Date? {
        let minute = calendar.component(.minute, from: date)
        // Every zone's clock is a whole number of minutes from the next.
        let start = (date.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60
        return Date(timeIntervalSinceReferenceDate: start + Double(30 - minute % 30) * 60)
    }

    /// The chosen time as time passes: once it's gone by, or isn't offered
    /// any more, the guide is back at now, which is nil.
    func kept(_ chosen: Date?) -> Date? {
        guard let chosen, chosen > now, slots.contains(chosen) else { return nil }
        return chosen
    }

    /// Where one swipe goes.
    enum Step: Equatable {
        /// Nil is now.
        case to(Date?)
        /// There's nothing later, so it only gives a little.
        case resist
        /// Back from now is the sidebar.
        case sidebar
    }

    func step(from chosen: Date?, forward: Bool) -> Step {
        let place = chosen.flatMap { slots.firstIndex(of: $0) }
        if forward {
            let next = (place ?? -1) + 1
            return next < slots.count ? .to(slots[next]) : .resist
        }
        guard let place else { return .sidebar }
        return .to(place == 0 ? nil : slots[place - 1])
    }

    /// A swipe towards the leading side goes on to the next time, so right
    /// to left it's the other way about.
    static func isForward(travel: CGFloat, isRightToLeft: Bool) -> Bool {
        isRightToLeft ? travel > 0 : travel < 0
    }

    /// What the bar calls a time: the hour and minutes by the device's 12 or
    /// 24 hour clock, with no AM or PM. The first time after midnight has
    /// its weekday too, so tomorrow is clear.
    func title(of slot: Date, calendar: Calendar = .current, locale: Locale = .autoupdatingCurrent) -> String {
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .hour(.defaultDigits(amPM: .omitted)).minute(.twoDigits)
        if slot == firstTomorrow(calendar: calendar) { style = style.weekday(.abbreviated) }
        return slot.formatted(style)
    }

    private func firstTomorrow(calendar: Calendar) -> Date? {
        slots.first { !calendar.isDate($0, inSameDayAs: now) }
    }
}

/// What a channel's row says at a time: what's on then, and what follows
/// it. Either may be missing: a guide has gaps, and some channels have none.
struct LiveTouchNowNext: Equatable {
    var on: LiveProgramme?
    var next: LiveProgramme?
    /// When this stops being true as time passes.
    var until = Date.distantFuture
    /// The end of the last programme looked at, for how far the guide goes.
    var reach: Date?

    static let nothing = LiveTouchNowNext()

    init() {}

    /// - Parameter programmes: a stretch of the channel's timetable from
    ///   `time` on, in order. The blocks a playlist fills its gaps with are
    ///   time nothing is known about.
    /// - Parameter runsOn: one of Vivid's own channels, where each title
    ///   follows straight on from the last. A file that ends a little before
    ///   its listed time leaves no gap: the next title is what's on.
    init(_ programmes: [LiveProgramme], at time: Date, runsOn: Bool = false) {
        for programme in programmes where !programme.isFiller {
            reach = programme.end
            if programme.isOn(at: time) {
                on = programme
            } else if next == nil, programme.start > time {
                next = programme
            }
        }
        if runsOn, on == nil, let first = next {
            on = first
            next = programmes.first { !$0.isFiller && $0.start >= first.end }
        }
        until = on?.end ?? next?.start ?? .distantFuture
    }
}
#endif
