import Foundation

/// One day of a channel's past, by the viewer's own calendar.
struct LivePastDay: Identifiable, Hashable, Sendable {
    /// Midnight, or the day's first moment where the clocks skip that.
    let date: Date
    /// The newest first.
    let programmes: [LivePastProgramme]

    var id: Date { date }
}

/// What has been on a channel, put together from what there is to go by.
enum LivePast {
    /// Services say days and some mean other things: one sends 60 for an hour.
    /// Nobody is taken to keep more than this, and a number no month has is
    /// taken for no number at all.
    static let longestDays = 14
    /// For one that says it keeps its past and not how much.
    static let unsaidDays = 1
    /// What's at the far edge is gone by the time it's asked for.
    static let edge: TimeInterval = 10 * 60

    /// How far back a channel's past can be played. Nil when it keeps none.
    static func reach(days: Int?) -> TimeInterval? {
        guard let days else { return nil }
        let kept = (1...31).contains(days) ? min(days, longestDays) : unsaidDays
        return TimeInterval(kept) * 24 * 3600 - edge
    }

    /// Everything that began within `reach` and is over, the newest first and
    /// with no gaps. The service's table says what was on. Where that says
    /// nothing the guide kept here does, and where nothing does it's plain
    /// hours, by the viewer's clock.
    ///
    /// Both lists are in order with no overlaps. What's on now isn't in it,
    /// and nor is an hour that isn't over.
    static func programmes(_ table: [XtreamPastListing], guide: [XtreamListing], reach: TimeInterval, now: Date,
                           hourOffset: Int = TimeZone.current.secondsFromGMT() % 3600) -> [LivePastProgramme] {
        let from = now.addingTimeInterval(-reach)
        var timeline = LivePlaylistTimeline(channelID: "", name: "")
        timeline.setWhole(table.map { XtreamListing(start: $0.start, end: $0.end, title: $0.title, overview: $0.overview) }, keepsRecent: false)
        timeline.setExternal(guide)
        // One service says no of everything it keeps. It's only believed of a
        // programme when it says yes of another.
        let refused = table.contains { $0.isKept == true } ? Set(table.lazy.filter { $0.isKept == false }.map(\.start)) : []
        return timeline.programmes(from: from, to: now, hourOffset: hourOffset).reversed().compactMap { programme in
            guard programme.start >= from, programme.end <= now else { return nil }
            let title = programme.title.title
            return LivePastProgramme(start: programme.start, end: programme.end, title: programme.isFiller || title.isEmpty ? nil : title,
                                     overview: programme.title.overview,
                                     isKept: !refused.contains(Int(programme.start.timeIntervalSince1970)))
        }
    }

    /// When what's on now is over, and joins the list.
    static func nextEnd(_ table: [XtreamPastListing], guide: [XtreamListing], now: Date, hourOffset: Int = TimeZone.current.secondsFromGMT() % 3600) -> Date? {
        var timeline = LivePlaylistTimeline(channelID: "", name: "")
        timeline.setWhole(table.map { XtreamListing(start: $0.start, end: $0.end, title: $0.title, overview: nil) }, keepsRecent: false)
        timeline.setExternal(guide)
        return timeline.programmes(from: now, to: now + 1, hourOffset: hourOffset).first { $0.end > now }?.end
    }

    /// By the day each one began, the newest day first. `programmes` are the
    /// newest first.
    static func days(_ programmes: [LivePastProgramme], calendar: Calendar) -> [LivePastDay] {
        var days: [(date: Date, programmes: [LivePastProgramme])] = []
        for programme in programmes {
            let date = calendar.startOfDay(for: programme.start)
            if days.last?.date == date { days[days.count - 1].programmes.append(programme) } else { days.append((date, [programme])) }
        }
        return days.map { LivePastDay(date: $0.date, programmes: $0.programmes) }
    }
}
