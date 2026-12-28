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

    var id: String { source.channelID }
    var name: String { options.name ?? sourceName }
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

    /// A place in the timetable, so the same title later has another ID.
    var id: String { "\(channelID)@\(Int(start.timeIntervalSince1970))" }
    /// What the player loads.
    var contentID: String { episode?.id ?? title.id }
    var seconds: Double { end.timeIntervalSince(start) }

    func isOn(at date: Date) -> Bool { start <= date && date < end }
    func progress(at date: Date) -> Double {
        seconds > 0 ? min(1, max(0, date.timeIntervalSince(start) / seconds)) : 0
    }
}
