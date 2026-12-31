import Foundation

/// The words Live's guide and pages share, so a time or a title reads the
/// same wherever it appears. Times follow the viewer's locale and clock.
enum LiveGuideText {
    /// "7:42 pm", or "19:42" on a 24-hour clock.
    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    /// The hour and minutes by the device's 12 or 24 hour clock, with no AM or
    /// PM: "5:00" or "17:00". Taken from the locale's own pattern, because
    /// iOS 26 writes the hour as "05" once a format style leaves AM out.
    static func bareTime(_ date: Date, weekday: Bool = false, calendar: Calendar = .current, locale: Locale = .autoupdatingCurrent) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(weekday ? "EEEjmm" : "jmm")
        var isQuoted = false
        let pattern = (formatter.dateFormat ?? "H:mm").filter { character in
            if character == "'" { isQuoted.toggle() }
            return isQuoted || !"abB".contains(character)
        }
        // With no gap where AM stood, at the end or between day and hour.
        formatter.dateFormat = pattern.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return formatter.string(from: date)
    }

    /// "Tuesday".
    static func day(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide))
    }

    /// The day's name when `date` falls on another day than `reference`.
    static func dayIfAnother(_ date: Date, than reference: Date) -> String? {
        Calendar.current.isDate(date, inSameDayAs: reference) ? nil : day(date)
    }

    /// "2h 8m", "2h" or "28m".
    static func length(minutes: Int) -> String {
        let minutes = max(0, minutes)
        let hours = minutes / 60
        let remainder = minutes % 60
        if hours == 0 { return String(localized: "\(remainder)m") }
        return remainder == 0 ? String(localized: "\(hours)h") : String(localized: "\(hours)h \(remainder)m")
    }

    static func length(seconds: Double) -> String {
        length(minutes: Int((seconds / 60).rounded()))
    }

    /// Whole minutes until `programme` ends, rounded up.
    static func minutesLeft(_ programme: LiveProgramme, at now: Date) -> Int {
        max(0, Int((programme.end.timeIntervalSince(now) / 60).rounded(.up)))
    }

    /// "28m left".
    static func left(minutes: Int) -> String {
        String(localized: "\(length(minutes: minutes)) left")
    }

    /// "7:10 pm to 8:10 pm".
    static func range(_ programme: LiveProgramme) -> String {
        String(localized: "\(time(programme.start)) to \(time(programme.end))",
               comment: "When a title on a Live channel starts and ends, for example 7:10 pm to 8:10 pm")
    }

    /// How much a set-up would play, counting only what Unwatched Only
    /// leaves, and how long it runs when that's known.
    static func amount(of draft: LiveDraft, unwatchedOnly: Bool) -> (words: String, seconds: Double?) {
        let amount: String
        let seconds: Double?
        if draft.candidate.source.kind == .series {
            let unwatched = draft.episodes.filter { !$0.isWatched }
            if unwatchedOnly, unwatched.count < draft.episodes.count {
                amount = String(localized: "\(unwatched.count) episodes")
                seconds = Self.total(unwatched.map(\.seconds))
            } else {
                amount = String(localized: "\(draft.count) episodes")
                seconds = draft.totalSeconds
            }
        } else {
            let unwatched = draft.titles.filter { !$0.isWatched }
            if unwatchedOnly, unwatched.count < draft.titles.count {
                amount = String(localized: "\(unwatched.count) titles")
                // A series' length isn't known here, so a mix shows no total.
                seconds = Self.total(unwatched.map(\.seconds))
            } else {
                amount = String(localized: "\(draft.count) titles")
                seconds = draft.totalSeconds
            }
        }
        return (amount, seconds)
    }

    private static func total(_ lengths: [Double?]) -> Double? {
        var sum = 0.0
        for length in lengths {
            guard let length else { return nil }
            sum += length
        }
        return sum
    }

    /// "S4:E8".
    static func episodeLabel(_ episode: LiveEpisode) -> String {
        String(localized: "S\(String(episode.season)):E\(String(episode.number))",
               comment: "Season and episode number, for example S1:E3")
    }

    static var tonightsFilm: String {
        String(localized: "Tonight’s Film",
               comment: "Marks the first film to start after 8:30 pm on a Live channel")
    }

    /// A series channel plays one series, so its episodes go by their own
    /// names.
    static func isOwnSeries(_ programme: LiveProgramme) -> Bool {
        programme.episode != nil && LiveSource.series(id: programme.title.id).channelID == programme.channelID
    }

    /// What the guide calls a title: the film or series, or the episode on
    /// a series' own channel, where Hide Episode Spoilers allows it.
    @MainActor
    static func title(_ programme: LiveProgramme) -> String {
        isOwnSeries(programme) ? LiveSpoilers.title(of: programme) : programme.title.title
    }

    /// The line under a title's logo: "S1:E3 · Bliss", or "2025 · Horror,
    /// Mystery" for a film.
    @MainActor
    static func detail(_ programme: LiveProgramme) -> String {
        if let episode = programme.episode {
            let hidesName = PlayerSettings.shared.hidesEpisodeTitles && LiveSpoilers.covers(episode)
            let label = episodeLabel(episode)
            return hidesName || episode.title.isEmpty ? label : "\(label) · \(episode.title)"
        }
        var parts: [String] = []
        if let year = programme.title.year { parts.append(String(year)) }
        let genres = programme.title.genres.prefix(2)
        if !genres.isEmpty { parts.append(genres.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    /// What a channel's row says in place of a title when it has nothing to
    /// show. Nil while it's ready.
    static func message(for status: LiveStore.Status) -> String? {
        switch status {
        case .ready: nil
        case .loading: String(localized: "Loading…")
        case .failed: String(localized: "Couldn’t Load", comment: "A Live channel whose titles couldn't be loaded")
        case .unavailable: String(localized: "Unavailable")
        case .allWatched: String(localized: "All Watched",
                                 comment: "A Live channel set to Unwatched Only whose titles have all been watched")
        case .empty: String(localized: "Nothing to Play", comment: "A Live channel with no titles that can play")
        }
    }
}

/// One channel as the guide draws it.
struct LiveGuideRow: Identifiable, Equatable, Sendable {
    /// The channel's ID.
    let id: String
    var name: String
    var status: LiveStore.Status
    /// What's on now first, then the rest of the evening in order.
    var programmes: [LiveProgramme]
    /// `LiveStore.revision`: goes up when the timetable changes for a
    /// reason other than time passing, so the row is drawn again.
    var revision = 0

    /// What's on at `now`, once titles that have ended are passed over.
    func current(at now: Date) -> LiveProgramme? {
        programmes.first { $0.end > now }
    }

    /// Every channel's row from the store, from `now` to the guide's end.
    /// Ask again about once a minute: the guide keeps what it has drawn and
    /// takes in the titles that have come within reach at the far end. The
    /// channel that's playing has what's really on it.
    @MainActor
    static func all(from store: LiveStore, at now: Date) -> [LiveGuideRow] {
        let end = now.addingTimeInterval(Double(LiveStore.hoursAhead) * 3600)
        return store.channels.map { channel in
            let status = store.status(channel.id)
            let listed = status == .ready ? store.programmes(channel.id, from: now, to: end) : []
            let programmes = LivePlayback.shared.asItAirs(listed, on: channel.id)
            return LiveGuideRow(id: channel.id, name: channel.name, status: status, programmes: programmes,
                                revision: store.revision(channel.id))
        }
    }
}
