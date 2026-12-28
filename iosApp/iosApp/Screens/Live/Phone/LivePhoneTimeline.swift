#if os(iOS)
import Foundation

/// One channel's titles in order, and which of them is on at a moment.
struct LivePhoneTimeline: Equatable {
    private(set) var programmes: [LiveProgramme]

    /// Takes a later stretch of the same timetable: what's over goes and more
    /// comes in at the far end. Returns how many titles went, or nil when the
    /// two don't join up and the row has to start again.
    mutating func extend(with later: [LiveProgramme]) -> Int? {
        guard let first = later.first, let gone = programmes.firstIndex(where: { $0.id == first.id }) else { return nil }
        let shared = min(programmes.count - gone, later.count)
        guard programmes[gone + shared - 1].id == later[shared - 1].id else { return nil }
        programmes = later
        return gone
    }

    /// The title on at `moment`. A title counts as begun half a second early,
    /// so turning the clock to its start shows it. Starts looking at `hint`,
    /// because the clock moves a little at a time.
    func index(at moment: Date, near hint: Int = 0) -> Int? {
        guard !programmes.isEmpty else { return nil }
        let point = moment.addingTimeInterval(0.5)
        var index = min(max(0, hint), programmes.count - 1)
        while index > 0, programmes[index].start > point { index -= 1 }
        while index < programmes.count - 1, programmes[index].end <= point { index += 1 }
        return index
    }

    /// The start of the title after the one on at `moment`, for VoiceOver.
    func start(after moment: Date, limit: Date) -> Date? {
        guard let index = index(at: moment), programmes.indices.contains(index + 1) else { return nil }
        let start = programmes[index + 1].start
        return start < limit ? start : nil
    }

    /// The start of the title on at `moment`, or of the one before when it's
    /// already there. Nil means now.
    func start(before moment: Date, now: Date) -> Date? {
        guard let index = index(at: moment) else { return nil }
        let own = programmes[index].start
        if moment.timeIntervalSince(own) > 1.5 { return own > now ? own : nil }
        guard index > 0 else { return nil }
        let earlier = programmes[index - 1].start
        return earlier > now ? earlier : nil
    }
}

/// A channel as the guide draws it. The guide lays a row out again only when
/// this changes.
struct LivePhoneGuideRowState: Equatable, Identifiable {
    let channel: LiveChannel
    let status: LiveStore.Status
    let revision: Int
    /// What's playing on it, at the times it's really on.
    var airing: LiveProgramme?

    var id: String { channel.id }

    @MainActor
    static func all(in store: LiveStore) -> [LivePhoneGuideRowState] {
        store.channels.map { channel in
            let airing = LivePlayback.shared.airing
            return LivePhoneGuideRowState(channel: channel, status: store.status(channel.id), revision: store.revision(channel.id),
                                          airing: airing?.channelID == channel.id ? airing : nil)
        }
    }
}

/// The words Live's iPhone page writes. Times and lengths use the app's own
/// formats, so they follow the viewer's language and clock.
enum LivePhoneText {
    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    /// "1h 40m", and never less than a minute.
    static func length(minutes: Int) -> String {
        HomeFeedMeta.runtime(minutes: max(1, minutes)) ?? ""
    }

    static func left(minutes: Int) -> String {
        String(localized: "\(length(minutes: minutes)) left")
    }

    static func minutesLeft(_ programme: LiveProgramme, at now: Date) -> Int {
        max(1, Int((programme.end.timeIntervalSince(now) / 60).rounded(.up)))
    }

    static func range(_ programme: LiveProgramme) -> String {
        String(localized: "\(time(programme.start)) to \(time(programme.end))",
               comment: "When a title in the Live guide starts and ends, for example 7:10 pm to 8:10 pm")
    }

    /// How far ahead the clock is turned: "in 1h 40m", or the day once it's
    /// another one.
    static func ahead(_ moment: Date, now: Date) -> String {
        guard Calendar.current.isDate(moment, inSameDayAs: now) else {
            return moment.formatted(.dateTime.weekday(.wide))
        }
        let minutes = Int((moment.timeIntervalSince(now) / 60).rounded())
        return String(localized: "in \(length(minutes: minutes))",
                      comment: "Under the Live guide's clock: how far ahead it's turned, for example in 1h 40m")
    }

    /// What a row calls a title. On a series' own channel every title is the
    /// same series, so its episodes go by their names, where Hide Episode
    /// Spoilers allows it.
    @MainActor
    static func rowTitle(_ programme: LiveProgramme, in channel: LiveChannel) -> String {
        channel.source.kind == .series ? LiveSpoilers.title(of: programme) : programme.title.title
    }

    /// "S1:E3 · Bliss" for an episode, "2024 · Science Fiction, Adventure"
    /// for a film.
    @MainActor
    static func detail(_ programme: LiveProgramme) -> String {
        if let episode = programme.episode {
            let code = String(localized: "S\(String(episode.season)):E\(String(episode.number))",
                              comment: "Season and episode number, for example S1:E3")
            let hidesName = PlayerSettings.shared.hidesEpisodeTitles && LiveSpoilers.covers(episode)
            return episode.title.isEmpty || hidesName ? code : "\(code) · \(episode.title)"
        }
        let genres = programme.title.genres.prefix(2).joined(separator: ", ")
        return [programme.title.year.map { String($0) }, genres.isEmpty ? nil : genres]
            .compactMap { $0 }.joined(separator: " · ")
    }

    static var tonightsFilm: String {
        String(localized: "Tonight’s Film", comment: "Marks the first film to start after 8:30 pm on a Live channel")
    }
}
#endif
