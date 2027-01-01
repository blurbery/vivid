import Foundation

/// What a Live channel plays: a server collection, a whole series, a studio
/// or network from Home's catalogue, or a person. Never a single film.
enum LiveSource: Codable, Hashable, Sendable {
    /// `libraryID` is the library the collection was read from, and
    /// `HomeCollection.personalLibraryID` for a profile's own on Silo.
    case collection(id: String, kind: LibraryCollectionKind?, libraryID: Int)
    case series(id: String)
    case studio(brandID: String)
    /// Jellyfin's numeric person ID only resolves on the device that made
    /// it, so its native ID travels with the channel.
    case person(id: Int, nativeID: String?)

    enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case collection, series, studio, person
        var id: Self { self }
    }

    var kind: Kind {
        switch self {
        case .collection: .collection
        case .series: .series
        case .studio: .studio
        case .person: .person
        }
    }

    /// The channel's ID. It comes from the source, so the same thing added
    /// on two devices is one channel.
    var channelID: String {
        switch self {
        case .collection(let id, let kind, _): "collection.\(kind?.rawValue ?? "regular").\(id)"
        case .series(let id): "series.\(id)"
        case .studio(let brandID): "studio.\(brandID)"
        case .person(let id, let nativeID): "person.\(nativeID ?? String(id))"
        }
    }
}

/// What the viewer can change about a channel.
struct LiveOptions: Codable, Hashable, Sendable {
    /// Nil shows the source's own name.
    var name: String?
    /// Series only: episodes in order instead of shuffled.
    var playsInOrder = false
    var unwatchedOnly = false
    /// Marks the first film to start after 8:30 pm.
    var tonightsFilm = false
}

struct LiveChannel: Codable, Identifiable, Hashable, Sendable {
    let source: LiveSource
    /// The collection's, series', studio's or person's name when added.
    var sourceName: String
    var options = LiveOptions()
    /// Picks the shuffle. Shuffle Again replaces it.
    var seed: UInt64
    /// Where the timetable starts counting from, in whole seconds.
    var anchor: Date
    /// Set when it has more series than it can play at once.
    var rotation: LiveRotation?
    /// Where the channel stood when its titles last changed, by set. A
    /// channel without a rotation has one set, 0.
    var positions: [Int: LivePosition] = [:]
    /// What was on when the channel last changed. It plays to its end even
    /// when the new titles or order wouldn't have it there, on every device
    /// and after a restart.
    var handover: LiveHandover?

    var id: String { source.channelID }
    var name: String { options.name ?? sourceName }
}

struct LiveHandover: Codable, Hashable, Sendable {
    struct Slot: Codable, Hashable, Sendable {
        /// Seconds since 1970.
        let start: Int
        let end: Int
        let contentID: String
    }

    var slots: [Slot]
    /// Whose turn it was, for a channel that takes turns.
    var turn: Int?

    init(_ programmes: [LiveProgramme], turn: Int? = nil) {
        self.turn = turn
        slots = programmes.map {
            Slot(start: Int($0.start.timeIntervalSince1970), end: Int($0.end.timeIntervalSince1970), contentID: $0.contentID)
        }
    }
}

/// A channel's place at one moment, from which every other moment follows.
/// Everything else comes from the clock, so this is all that's kept.
struct LivePosition: Codable, Hashable, Sendable {
    /// Seconds since 1970, or into the set's own time in a rotation.
    var time: Int
    var round = 0
    /// How far into the round's shuffle it was. Nil at the round's start.
    var after: UInt64?
    /// How many episodes on each series is from where the round's number
    /// alone would put it, for those that aren't.
    var skips: [String: Int] = [:]
    /// The titles this was worked out for (`LivePool.fingerprint`), so a
    /// second device that sees the same change doesn't move the channel too.
    var lineup: UInt64?
}

/// A film or series as Live needs it.
struct LiveTitle: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case movie, series }
    let id: String
    let kind: Kind
    let title: String
    var year: Int?
    var overview: String?
    var genres: [String] = []
    /// A film's running time. Nil for a series or when unknown.
    var seconds: Double?
    var isWatched = false
    var posterURL: String?
    var posterThumbhash: String?
    var backdropURL: String?
    var backdropThumbhash: String?
    var logoURL: String?
}

struct LiveEpisode: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let seriesID: String
    let season: Int
    let number: Int
    let title: String
    var overview: String?
    var seconds: Double?
    var isWatched = false
    var stillURL: String?
    var stillThumbhash: String?
}

/// One title at its time on a channel.
struct LiveProgramme: Identifiable, Hashable, Sendable {
    let channelID: String
    let start: Date
    let end: Date
    let title: LiveTitle
    let episode: LiveEpisode?
    var isTonightsFilm = false
    /// Its start in the timetable, when it's really on at other times: the
    /// title that's playing, on a channel that has drifted.
    var listedStart: Date?
    /// Time on a playlist's channel its guide says nothing about. Its title
    /// is the channel's name.
    var isFiller = false
    /// The short name of the channel whose name this event was read from, or
    /// what the viewer calls it.
    /// Nothing says when one ends, so `end` is a guess and isn't shown.
    var eventChannel: String?

    /// A place in the timetable, so the same title later has another ID.
    var id: String { "\(channelID)@\(Int((listedStart ?? start).timeIntervalSince1970))" }
    /// What the player loads.
    var contentID: String { episode?.id ?? title.id }
    var seconds: Double { end.timeIntervalSince(start) }

    func isOn(at date: Date) -> Bool { start <= date && date < end }

    /// The same place in the timetable, at the times it's really on.
    func airing(from start: Date, to end: Date) -> LiveProgramme {
        LiveProgramme(channelID: channelID, start: start, end: end, title: title, episode: episode,
                      isTonightsFilm: isTonightsFilm, listedStart: listedStart ?? self.start, isFiller: isFiller,
                      eventChannel: eventChannel)
    }

    func progress(at date: Date) -> Double {
        seconds > 0 ? min(1, max(0, date.timeIntervalSince(start) / seconds)) : 0
    }
}
