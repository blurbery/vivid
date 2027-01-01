import Foundation

/// A match, fight or other event on a playlist's channel, read from the
/// channel's name: "Harbour AU 01: Albion v Harbour @ 31 Dec 07:00 PM ET".
///
/// Playlists keep channels for one event at a time and name them for it. Those
/// seldom have a guide, and one they do have is often another channel's, so
/// the name is what's shown. `LiveEventReader` reads it, `LiveEventClock`
/// says when it is and `LiveEventSport` how long it's taken to run. None of it
/// looks anything up. docs/live-events.md has the whole of it.
struct LiveEvent: Equatable, Sendable {
    /// Where an event stands at a moment.
    enum Stage: Equatable, Sendable {
        /// The playlist says there's none.
        case none
        /// Its name has no time, or one that could be anywhere's.
        case unplaced
        case upcoming
        case live
        case over
    }

    /// The channel by itself: "Harbour AU 01". The viewer's own name for it
    /// takes its place once the event has been read.
    var channel: String
    /// Nil when there's no event.
    let title: String?
    /// "31 Dec 07:00 PM ET", as written. Nil when the name has no time.
    let when: String?
    /// When it starts. Nil when that can't be told.
    let start: Date?
    /// When it's surely over. Nil when the name has no time. A name never says
    /// when its event ends, so for one that's placed this is a guess by its
    /// sport, and isn't shown.
    let ends: Date?
    /// What its channel's guide says it's about.
    var overview: String?
    /// The name is a channel with nothing after it, "TIDE SE 04 :", and doesn't
    /// say there's no event.
    let isBlank: Bool

    private init(channel: String, title: String? = nil, when: String? = nil, start: Date? = nil, ends: Date? = nil, isBlank: Bool = false) {
        self.channel = channel
        self.title = title
        self.when = when
        self.start = start
        self.ends = ends
        self.isBlank = isBlank
    }

    /// A channel with no event on it.
    static func nothing(on channel: String, isBlank: Bool = false) -> Self { Self(channel: channel, isBlank: isBlank) }

    /// An event whose time is known.
    static func placed(_ title: String, on channel: String, when: String, at start: Date, _ sport: LiveEventSport) -> Self {
        let start = LiveEventClock.rounded(start)
        return Self(channel: channel, title: title, when: when, start: start, ends: start.addingTimeInterval(sport.length))
    }

    /// An event whose time isn't, shown as the playlist wrote it, if it did.
    /// `middle` is that time in GMT. Playlists leave old names in place, so
    /// it's over once it must be wherever it was.
    static func written(_ title: String, on channel: String, when: String? = nil, middle: Date? = nil, _ sport: LiveEventSport = .other) -> Self {
        Self(channel: channel, title: title, when: when, ends: middle?.addingTimeInterval(LiveEventClock.furthest + sport.length))
    }

    func stage(at now: Date) -> Stage {
        guard title != nil else { return .none }
        if let ends, now >= ends { return .over }
        guard let start else { return .unplaced }
        return start <= now ? .live : .upcoming
    }
}
