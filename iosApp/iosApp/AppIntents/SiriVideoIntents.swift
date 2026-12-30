// Siri's video requests need the 27.3 SDK, so GitHub's older Xcode leaves this
// file out. TestFlight and App Store builds must be made with Xcode 27.3 or
// later, or Siri can't play titles in Vivid.
#if os(iOS) && canImport(MediaIntents) && compiler(>=6.4.4)
import AppIntents
import Foundation
import MediaIntents

/// "Play Severance in Vivid" on iOS 27.3 and later.
///
/// Siri sends requests to play a film or series only to apps with Apple's
/// video schemas: an ordinary App Shortcut phrase, as `PlayTitleIntent` has,
/// is passed over for Music or the Apple TV app. Siri asks
/// `SiriVideoQuery` what the words mean, then runs this with the title chosen.
///
/// The library, its privacy rules and the link are `PlayTitleLibrary`'s. These
/// type names are kept in people's shortcuts: don't change them. The queries
/// need names of their own, as Apple's export refuses two called the same, and
/// their own `@available`, which it doesn't read from the type around them.
@available(iOS 27.3, *)
@AppIntent(schema: .video.playContent)
struct PlayVideoContentIntent {
    static let supportedModes: IntentModes = .foreground(.immediate)

    var content: SiriVideoContent

    @MainActor
    func perform() async throws -> some IntentResult {
        try await PlayTitleIntent.play(content.titleID)
        return .result()
    }
}

/// What Siri can be given: a film or a whole series, which plays the episode
/// its page's Play would.
@available(iOS 27.3, *)
@UnionValue
enum SiriVideoContent {
    case movie(SiriMovie)
    case tvShow(SiriShow)

    init(_ title: PlayTitleLibrary.Title) {
        let isSeries = PlayTitleLibrary.Reference(id: title.id)?.isSeries == true
        self = isSeries ? .tvShow(SiriShow(title)) : .movie(SiriMovie(title))
    }

    var titleID: String {
        switch self {
        case .movie(let movie): movie.id
        case .tvShow(let show): show.id
        }
    }
}

@available(iOS 27.3, *)
struct SiriVideoQuery: IntentValueQuery {
    func values(for search: VideoSearch) async throws -> [SiriVideoContent] {
        // Only words name a title here. A bare "play something" isn't
        // answered with a guess, and Vivid's links aren't on the web.
        guard case .searchQuery(let words) = search.criteria else { return [] }
        return await PlayTitleLibrary.shared.titles(asked: words).map(SiriVideoContent.init)
    }
}

/// A film, with no more about it than the shortcut gives: its name, and its
/// kind and year.
@available(iOS 27.3, *)
@AppEntity(schema: .video.movie)
struct SiriMovie {
    static let defaultQuery = SiriMovieQuery()

    let id: String
    var title: String
    var description: String?
    var genres: [String]
    var castAndCrew: [SiriVideoPerson]
    var images: [SiriVideoImage]
    var trailers: [URL]
    var releaseDate: Date?
    var duration: Duration?

    init(_ found: PlayTitleLibrary.Title) {
        id = found.id
        title = found.name
        description = found.detail
        genres = []
        castAndCrew = []
        images = []
        trailers = []
    }

    var displayRepresentation: DisplayRepresentation {
        guard let description else { return DisplayRepresentation(title: "\(title)") }
        return DisplayRepresentation(title: "\(title)", subtitle: "\(description)")
    }

    @available(iOS 27.3, *)
    struct SiriMovieQuery: EntityStringQuery {
        func entities(for identifiers: [String]) async throws -> [SiriMovie] {
            await PlayTitleLibrary.shared.titles(withIDs: identifiers).filter { !$0.isSeries }.map(SiriMovie.init)
        }

        func entities(matching string: String) async throws -> [SiriMovie] {
            await PlayTitleLibrary.shared.titles(asked: string).filter { !$0.isSeries }.map(SiriMovie.init)
        }
    }
}

@available(iOS 27.3, *)
@AppEntity(schema: .video.tvShow)
struct SiriShow {
    static let defaultQuery = SiriShowQuery()

    let id: String
    var title: String
    var description: String?
    var genres: [String]
    var premiereDate: Date?
    var finaleDate: Date?
    var castAndCrew: [SiriVideoPerson]
    var images: [SiriVideoImage]
    var trailers: [URL]
    var seasonCount: Int?

    init(_ found: PlayTitleLibrary.Title) {
        id = found.id
        title = found.name
        description = found.detail
        genres = []
        castAndCrew = []
        images = []
        trailers = []
    }

    var displayRepresentation: DisplayRepresentation {
        guard let description else { return DisplayRepresentation(title: "\(title)") }
        return DisplayRepresentation(title: "\(title)", subtitle: "\(description)")
    }

    @available(iOS 27.3, *)
    struct SiriShowQuery: EntityStringQuery {
        func entities(for identifiers: [String]) async throws -> [SiriShow] {
            await PlayTitleLibrary.shared.titles(withIDs: identifiers).filter(\.isSeries).map(SiriShow.init)
        }

        func entities(matching string: String) async throws -> [SiriShow] {
            await PlayTitleLibrary.shared.titles(asked: string).filter(\.isSeries).map(SiriShow.init)
        }
    }
}

// MARK: - Required by the schemas, never given

/// The film and series schemas need types for people and pictures. Vivid gives
/// Siri neither, so nothing makes one of these.
@available(iOS 27.3, *)
@AppEntity(schema: .video.person)
struct SiriVideoPerson {
    static let defaultQuery = SiriVideoPersonQuery()

    let id: String
    var name: String
    var roles: [SiriVideoPersonRole]
    var image: SiriVideoImage?
    var url: URL?
    var description: String?
    var characterNames: [String]

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    @available(iOS 27.3, *)
    struct SiriVideoPersonQuery: EntityQuery {
        func entities(for _: [String]) async throws -> [SiriVideoPerson] { [] }
    }
}

@available(iOS 27.3, *)
@AppEntity(schema: .video.image)
struct SiriVideoImage {
    static let defaultQuery = SiriVideoImageQuery()

    let id: String
    var url: URL
    var type: SiriVideoImageType
    var width: Int?
    var height: Int?

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(id)") }

    @available(iOS 27.3, *)
    struct SiriVideoImageQuery: EntityQuery {
        func entities(for _: [String]) async throws -> [SiriVideoImage] { [] }
    }
}

@available(iOS 27.3, *)
@AppEnum(schema: .video.imageType)
enum SiriVideoImageType: String {
    case standardPoster, widePoster, hero, headshot, logo

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .standardPoster: "Posters", .widePoster: "Posters", .hero: "Posters", .headshot: "Posters", .logo: "Posters",
    ]
}

@available(iOS 27.3, *)
@AppEnum(schema: .video.personRole)
enum SiriVideoPersonRole: String {
    case actor, director, producer, writer, creator, executiveProducer, other

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .actor: "Cast", .director: "Director", .producer: "Cast & Crew", .writer: "Writer",
        .creator: "Creator", .executiveProducer: "Cast & Crew", .other: "Cast & Crew",
    ]
}
#endif
