import Foundation

/// What an Emby or Jellyfin adapter answers for one of the `/api/v1` routes
/// Vivid's screens are written against.
///
/// `typed` is already the model the caller asked for (an `ItemDetail`, say),
/// decoded from the server's own reply through typed DTOs and mapped
/// directly, so it skips the JSON round trip. `json` is the older answer: a
/// Silo-shaped JSON object the shared HTTP client serialises and decodes like
/// a Silo reply. Routes without a typed mapping, and readers that want the
/// raw bytes (`requestData`), get `json`.
enum MediaServerAnswer {
    case typed(any Sendable)
    case json(Any)
}

/// An Emby or Jellyfin core that answers Vivid's `/api/v1` routes. Each
/// server keeps its own adapter, DTOs and mapping; this is only the shape the
/// shared HTTP client calls.
protocol MediaServerClient {
    /// The answer for `path` when the core maps it directly for the model
    /// `expecting`, or nil to use ``route(method:path:query:body:)``. A
    /// typed answer must equal what the JSON route decodes to; the parity
    /// tests (`EmbyTypedAdapterTests`, `JellyfinTypedAdapterTests`) hold
    /// the two together. A core may still answer `json` from the reply it
    /// already has, for a case only the JSON route handles.
    func typedAnswer(method: String, path: String, query: [String: String], expecting: Any.Type) async throws -> MediaServerAnswer?

    /// The Silo-shaped JSON object for any route the core supports.
    func route(method: String, path: String, query: [String: String], body: Any?) async throws -> Any
}

extension MediaServerClient {
    /// The typed answer when there is one for `expecting`, otherwise the
    /// JSON route's.
    func answer(method: String, path: String, query: [String: String], body: Any?, expecting: Any.Type?) async throws -> MediaServerAnswer {
        if let expecting, let answer = try await typedAnswer(method: method, path: path, query: query, expecting: expecting) {
            return answer
        }
        return .json(try await route(method: method, path: path, query: query, body: body))
    }
}

// MARK: - Mapped items

/// One Emby or Jellyfin item mapped to Vivid's terms: the typed form of the
/// Silo-shaped item object the adapters' JSON routes build, holding every
/// field any of the item models reads. Each core fills it from its own DTOs;
/// the projections below give the models the screens decode, with the values
/// the JSON route would have decoded to.
struct MediaServerItem {
    struct UserData {
        var played: Bool
        var isFavorite: Bool?
        var isInProgress: Bool?
        var positionSeconds: Double?
        var durationSeconds: Double?
        var watchedCount: Int?
        var unplayedCount: Int?
    }

    var contentId: String
    var title: String
    /// Lowercased server type, with a box set as `collection`.
    var type: String
    var runtime: Int
    var userState: MediaItemUserState
    var userData: UserData
    var versions: [FileVersion]
    var year: Int?
    var overview: String?
    var contentRating: String?
    var genres: [String]?
    /// Only the title's explicit language. Neither a metadata preference
    /// nor the language of a default audio track identifies the original.
    var originalLanguage: String?
    var ratingTmdb: Double?
    var ratingRtCritic: Int?
    var releaseDate: String?
    var addedAt: String?
    var seriesId: String?
    var seriesTitle: String?
    var seasonNumber: Int?
    var episodeNumber: Int?
    var episodeCount: Int?
    var seasonCount: Int?
    var showStatus: String?
    var sortTitle: String?
    var endDate: String?
    var cast: [CastMember]
    var crew: [CrewMember]?
    var posterUrl: String?
    var stillUrl: String?
    var backdropUrl: String?
    var logoUrl: String?
    var airDate: String?
    var studios: [String]?
    var imdbId: String?
    var tmdbId: String?
    var tvdbId: String?
    var isSpecials: Bool?
    /// Episodes list their versions again as `files`.
    var files: [FileVersion]?

    /// Every adapter item is available to play.
    static let status = "available"

    /// Keep billing order within each group, with guest stars after regular actors.
    static func credits<Person>(_ people: [Person], type: (Person) -> String?) -> (cast: [Person], crew: [Person]) {
        var actors = [Person]()
        var guests = [Person]()
        var crew = [Person]()
        for person in people {
            switch type(person) {
            case "Actor": actors.append(person)
            case "GuestStar": guests.append(person)
            default: crew.append(person)
            }
        }
        return (actors + guests, crew)
    }

    static func crewJob(role: String?, type: String?) -> String? {
        guard let job = role?.trimmingCharacters(in: .whitespacesAndNewlines), !job.isEmpty else { return type }
        return job
    }

    /// JSON booleans bridge to NSNumber too, but the typed decoders reject them.
    static func number(_ raw: Any?) -> NSNumber? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number
    }

    /// An item's last played date for a progress row, or nil when the server
    /// sent none that reads as a date, so one bad date can't fail the page.
    static func playedAt(_ raw: Any?) -> String? {
        (raw as? String).flatMap(CalendarStore.serverDate)?.ISO8601Format()
    }

    static func count(_ value: Int?) -> Int? {
        guard let value, value >= 0 else { return nil }
        return value
    }

    static func jsonCount(_ raw: Any?) -> Int? {
        count(number(raw) as? Int)
    }

    static func seasonProgress(total: Int?, unplayed: Int?) -> (watched: Int?, unplayed: Int?) {
        guard let unplayed else { return (nil, nil) }
        guard let total, total >= 0 else { return (nil, max(0, unplayed)) }
        let remaining = min(total, max(0, unplayed))
        return (total - remaining, remaining)
    }

    var browseItem: BrowseItem {
        BrowseItem(
            contentId: contentId, type: type, title: title, year: year, genres: genres, contentRating: contentRating,
            status: Self.status, ratingTmdb: ratingTmdb, ratingRtCritic: ratingRtCritic, ratingRtAudience: nil,
            runtime: runtime, originalLanguage: originalLanguage, studios: studios, networks: nil, showStatus: showStatus,
            overview: overview, posterUrl: posterUrl, posterThumbhash: nil, backdropUrl: backdropUrl,
            backdropThumbhash: nil, addedAt: addedAt, releaseDate: releaseDate, lastAirDate: nil, endDate: endDate,
            userState: userState, overlaySummary: nil
        )
    }

    var itemDetail: ItemDetail {
        ItemDetail(
            contentId: contentId, type: type, status: Self.status, title: title, sortTitle: sortTitle,
            originalTitle: nil, originalLanguage: originalLanguage, showStatus: showStatus, year: year, overview: overview,
            tagline: nil, runtime: runtime, contentRating: contentRating, genres: genres, ratingTmdb: ratingTmdb,
            ratingRtCritic: ratingRtCritic, ratingRtAudience: nil, imdbId: imdbId, tmdbId: tmdbId, tvdbId: tvdbId,
            cast: cast, crew: crew, studios: studios, networks: nil, countries: nil, releaseDate: releaseDate,
            firstAirDate: nil, lastAirDate: nil, posterUrl: posterUrl, posterThumbhash: nil, backdropUrl: backdropUrl,
            backdropThumbhash: nil, logoUrl: logoUrl, seasonCount: seasonCount, seriesId: seriesId, seriesTitle: seriesTitle,
            seasonNumber: seasonNumber, episodeNumber: episodeNumber, episodeCount: episodeCount, airDate: airDate,
            isSpecials: isSpecials, userData: leafUserData, versions: versions, subtitles: nil, intro: nil,
            credits: nil, effectiveSubtitleMode: nil, effectiveShowForcedSubtitles: nil,
            effectiveSubtitleTrackSignature: nil, overlaySummary: nil
        )
    }

    /// The season row, or nil when the item has no season number, which the
    /// JSON route's `Season` decode would have refused.
    var season: Season? {
        guard let seasonNumber else { return nil }
        return Season(
            contentId: contentId, seasonNumber: seasonNumber, isSpecials: isSpecials, title: title,
            overview: overview, airDate: airDate, episodeCount: episodeCount ?? 0, posterUrl: posterUrl,
            posterThumbhash: nil,
            userData: SeasonUserData(
                played: userData.played, watchedCount: userData.watchedCount,
                unplayedCount: userData.unplayedCount, inProgressCount: nil
            )
        )
    }

    /// The episode row, or nil when the item has no season or episode
    /// number, which the JSON route's `EpisodeListItem` decode would have
    /// refused.
    var episodeListItem: EpisodeListItem? {
        guard let seasonNumber, let episodeNumber else { return nil }
        return EpisodeListItem(
            contentId: contentId, seasonNumber: seasonNumber, episodeNumber: episodeNumber, title: title,
            overview: overview, airDate: airDate, runtime: runtime, imdbId: imdbId, tmdbId: tmdbId, tvdbId: tvdbId,
            stillUrl: stillUrl, stillThumbhash: nil, userData: leafUserData, files: files?.map(\.episodeFile),
            isFavorite: userData.isFavorite
        )
    }

    private var leafUserData: LeafItemUserData {
        LeafItemUserData(
            played: userData.played, isInProgress: userData.isInProgress, positionSeconds: userData.positionSeconds,
            durationSeconds: userData.durationSeconds, lastFileId: nil, lastResolution: nil, lastHdr: nil,
            lastCodecVideo: nil
        )
    }

    /// The error the JSON route's decode raised when a row was missing a
    /// field its model requires, so a typed answer fails the same way.
    static func missingField(_ field: String, in type: String) -> HTTPError {
        let context = DecodingError.Context(codingPath: [], debugDescription: "No value for \(field)")
        return .decodingFailed(type: type, underlying: DecodingError.keyNotFound(AnyCodingKey(field), context))
    }

    /// A catalogue page in the shape the JSON route's `items` reply decodes to.
    static func catalogPage(items: [BrowseItem], total: Int?, startIndex: Int) -> CatalogResponse {
        let total = total ?? items.count
        return CatalogResponse(
            total: total, totalExact: true, hasMore: startIndex + items.count < total, items: items,
            source: nil, title: nil, snapshot: nil
        )
    }
}

extension FileVersion {
    /// The file as an episode row lists it. The adapters never send an
    /// audio channel count at file level.
    var episodeFile: EpisodeFile {
        EpisodeFile(
            fileId: fileId, resolution: resolution, codecVideo: codecVideo, hdr: hdr, audioChannels: nil,
            container: container, fileSize: fileSize
        )
    }
}

/// A coding key for any name.
struct AnyCodingKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

// MARK: - Lenient DTO decoding

extension KeyedDecodingContainer {
    /// The value at `key`, or nil when it is missing, null or of another
    /// type. This mirrors the `as?` casts the JSON routes make on Emby's and
    /// Jellyfin's replies, so one odd field never fails a whole reply.
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }

    /// A flag read the way the JSON routes' `as? Bool` read it: `true` or
    /// `false`, or the numbers 1 and 0, which bridge to a Bool too.
    func lenientBool(_ key: Key) -> Bool? {
        if let value = lenient(Bool.self, key) { return value }
        switch lenient(Int.self, key) {
        case 1: return true
        case 0: return false
        default: return nil
        }
    }

    /// The text values of an object at `key`, skipping any that aren't text
    /// (`ProviderIds` can hold nulls and numbers).
    func lenientStrings(_ key: Key) -> [String: String]? {
        guard let nested = try? nestedContainer(keyedBy: AnyCodingKey.self, forKey: key) else { return nil }
        var values: [String: String] = [:]
        for name in nested.allKeys {
            if let value = nested.lenient(String.self, name) { values[name.stringValue] = value }
        }
        return values
    }
}

// MARK: - Memberwise initialisers

// These models decode with their own `init(from:)`, which removes Swift's
// memberwise initialiser. The typed adapter answers build them directly.

extension BrowseItem {
    init(
        contentId: String, type: String, title: String, year: Int?, genres: [String]?, contentRating: String?,
        status: String?, ratingTmdb: Double?, ratingRtCritic: Int?, ratingRtAudience: Int?, runtime: Int?,
        originalLanguage: String?, studios: [String]?, networks: [String]?, showStatus: String?, overview: String?,
        posterUrl: String?, posterThumbhash: String?, backdropUrl: String?, backdropThumbhash: String?,
        addedAt: String?, releaseDate: String?, lastAirDate: String?, endDate: String?,
        userState: MediaItemUserState?, overlaySummary: OverlaySummary?
    ) {
        self.contentId = contentId
        self.type = type
        self.title = title
        self.year = year
        self.genres = genres
        self.contentRating = contentRating
        self.status = status
        self.ratingTmdb = ratingTmdb
        self.ratingRtCritic = ratingRtCritic
        self.ratingRtAudience = ratingRtAudience
        self.runtime = runtime
        self.originalLanguage = originalLanguage
        self.studios = studios
        self.networks = networks
        self.showStatus = showStatus
        self.overview = overview
        self.posterUrl = posterUrl
        self.posterThumbhash = posterThumbhash
        self.backdropUrl = backdropUrl
        self.backdropThumbhash = backdropThumbhash
        self.addedAt = addedAt
        self.releaseDate = releaseDate
        self.lastAirDate = lastAirDate
        self.endDate = endDate
        self.userState = userState
        self.overlaySummary = overlaySummary
    }
}

extension CatalogResponse {
    init(
        total: Int?, totalExact: Bool?, hasMore: Bool?, items: [BrowseItem], source: String?, title: String?,
        snapshot: String?
    ) {
        self.total = total
        self.totalExact = totalExact
        self.hasMore = hasMore
        self.items = items
        self.source = source
        self.title = title
        self.snapshot = snapshot
    }
}

extension Season {
    init(
        contentId: String, seasonNumber: Int, isSpecials: Bool?, title: String?, overview: String?,
        airDate: String?, episodeCount: Int, posterUrl: String?, posterThumbhash: String?,
        userData: SeasonUserData?
    ) {
        self.contentId = contentId
        self.seasonNumber = seasonNumber
        self.isSpecials = isSpecials
        self.title = title
        self.overview = overview
        self.airDate = airDate
        self.episodeCount = episodeCount
        self.posterUrl = posterUrl
        self.posterThumbhash = posterThumbhash
        self.userData = userData
    }
}

extension SeasonUserData {
    init(played: Bool, watchedCount: Int?, unplayedCount: Int?, inProgressCount: Int?) {
        self.played = played
        self.watchedCount = watchedCount
        self.unplayedCount = unplayedCount
        self.inProgressCount = inProgressCount
    }
}

extension LeafItemUserData {
    init(
        played: Bool, isInProgress: Bool?, positionSeconds: Double?, durationSeconds: Double?, lastFileId: Int?,
        lastResolution: String?, lastHdr: Bool?, lastCodecVideo: String?
    ) {
        self.played = played
        self.isInProgress = isInProgress
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.lastFileId = lastFileId
        self.lastResolution = lastResolution
        self.lastHdr = lastHdr
        self.lastCodecVideo = lastCodecVideo
    }
}

extension SeasonsResponse {
    init(seasons: [Season]) {
        self.seasons = seasons
    }
}

extension EpisodesResponse {
    init(episodes: [EpisodeListItem]) {
        self.episodes = episodes
    }
}
