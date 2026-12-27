import Foundation

/// A title on the viewer's own server that might be the one the group is
/// watching. Everything here stays on the device: the item ID is the
/// server's own and is only used to play it.
struct PrismCandidate: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case movie
        case series
        case episode
    }

    var itemID: String
    var kind: Kind
    var title: String
    var seriesTitle: String?
    var year: Int?
    var tmdbId: String?
    var imdbId: String?
    var tvdbId: String?
    var seasonNumber: Int?
    var episodeNumber: Int?
    var durationSeconds: Double?
    /// True for a search result whose details couldn't be read: its IDs are
    /// unknown, so it can't be matched, but it can still make a name
    /// ambiguous.
    var detailsUnavailable = false

    init(
        itemID: String, kind: Kind, title: String, seriesTitle: String? = nil, year: Int? = nil,
        tmdbId: String? = nil, imdbId: String? = nil, tvdbId: String? = nil,
        seasonNumber: Int? = nil, episodeNumber: Int? = nil, durationSeconds: Double? = nil
    ) {
        self.itemID = itemID
        self.kind = kind
        self.title = title
        self.seriesTitle = seriesTitle
        self.year = year
        self.tmdbId = tmdbId
        self.imdbId = imdbId
        self.tvdbId = tvdbId
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.durationSeconds = durationSeconds
    }
}

/// One playable file or media source of a title, as the viewer's server
/// lists it.
struct PrismVersion: Equatable, Sendable {
    /// The server's own file or media source ID. Stays on the device.
    var id: String
    var name: String
    var durationSeconds: Double?
}

/// A provider ID to look a title up by, in Prism's matching order.
enum PrismProviderID: Equatable, Sendable {
    case tmdb(String)
    case imdb(String)
    case tvdb(String)

    var value: String {
        switch self {
        case .tmdb(let id), .imdb(let id), .tvdb(let id): id
        }
    }

    /// True when the candidate carries exactly this ID.
    func matches(_ candidate: PrismCandidate) -> Bool {
        switch self {
        case .tmdb(let id): PrismTitle.idKey(candidate.tmdbId) == PrismTitle.idKey(id)
        case .imdb(let id): PrismTitle.idKey(candidate.imdbId) == PrismTitle.idKey(id)
        case .tvdb(let id): PrismTitle.idKey(candidate.tvdbId) == PrismTitle.idKey(id)
        }
    }
}

/// How one server core finds titles for Prism. Each core implements it
/// with its own requests (Silo, Emby and Jellyfin keep their endpoints and
/// authentication apart); the matching rules live once, in
/// `PrismContentResolver`.
protocol PrismLibraryLookup: Sendable {
    /// Movies (`kind == .movie`) or series (`kind == .series`) the server
    /// links to this provider ID, from a fast path such as a saved index.
    /// Returning extra titles, or none, is harmless: the resolver keeps
    /// only exact matches and goes on to the name search.
    func titles(kind: PrismCandidate.Kind, providerID: PrismProviderID) async throws -> [PrismCandidate]
    /// Movies or series whose name matches the search text, with the
    /// provider IDs the server holds for each filled in, so the resolver
    /// can match them by ID before falling back to the name and year.
    func titles(kind: PrismCandidate.Kind, named name: String) async throws -> [PrismCandidate]
    /// The series' episode with these numbers, when the server has it.
    func episode(seriesItemID: String, season: Int, episode: Int) async throws -> PrismCandidate?
    /// The title's playable versions, when the server lists them.
    func versions(of item: PrismCandidate) async throws -> [PrismVersion]
}

/// Why a title couldn't be looked up at all.
enum PrismUnavailableReason: Equatable, Sendable {
    /// No server account is signed in on this device.
    case signedOut
    /// Vivid's PIN lock or the profile picker is in front of the library.
    case locked
    /// The server couldn't be reached or answered with an error.
    case serverError
}

/// How a title was matched, strongest first.
enum PrismMatchMethod: String, Equatable, Sendable {
    case tmdb
    case imdb
    case tvdb
    case title
}

/// A title found on the viewer's server.
struct PrismResolution: Equatable, Sendable {
    var item: PrismCandidate
    /// The series, for an episode.
    var series: PrismCandidate?
    var matchedBy: PrismMatchMethod
    /// The version closest to the sharer's running time, when the server
    /// lists versions.
    var version: PrismVersion?
    /// Every version, for switching.
    var versions: [PrismVersion]
    /// Seconds between the chosen copy and the sharer's, when that is more
    /// than `PrismContentResolver.runtimeMismatchThreshold`: probably a
    /// different cut, such as Theatrical and Extended.
    var runtimeDifference: Double?

    var hasRuntimeMismatch: Bool { runtimeDifference != nil }

    /// True when the versions are different cuts (their running times are
    /// further apart than the mismatch threshold), so the closest one has to
    /// be asked for. Versions of one cut (4K and 1080p files, say) are left
    /// to the viewer's quality choice.
    var pinsVersion: Bool {
        let durations = versions.compactMap(\.durationSeconds).filter { $0 > 0 }
        guard durations.count > 1, let shortest = durations.min(), let longest = durations.max() else { return false }
        return longest - shortest > PrismContentResolver.runtimeMismatchThreshold
    }
}

enum PrismResolveOutcome: Equatable, Sendable {
    case found(PrismResolution)
    case notInLibrary
    case unavailable(PrismUnavailableReason)
}

/// Finds the group's title on the viewer's own server.
///
/// It tries TMDb, then IMDb, then TVDb, and finally the title and year;
/// for an episode it finds the series that way and then the episode by its
/// season and episode numbers. Only exact ID matches count, whatever a
/// server's search returns. When the title has several versions it picks
/// the one whose running time is closest to the sharer's, and reports a
/// difference over `runtimeMismatchThreshold`.
struct PrismContentResolver: Sendable {
    /// Running times further apart than this, in seconds, are treated as
    /// different cuts.
    static let runtimeMismatchThreshold: Double = 20

    let lookup: any PrismLibraryLookup

    func resolve(_ shared: PrismTitle) async -> PrismResolveOutcome {
        let title = shared.sanitised()
        guard title.isResolvable else { return .notInLibrary }
        do {
            switch title.mediaType {
            case .movie:
                guard let (movie, method) = try await findTitle(title, kind: .movie) else { return .notInLibrary }
                return .found(try await resolution(for: movie, series: nil, method: method, target: title.durationSeconds))
            case .episode:
                guard let season = title.seasonNumber, let number = title.episodeNumber,
                      let (series, method) = try await findTitle(title, kind: .series),
                      let episode = try await lookup.episode(seriesItemID: series.itemID, season: season, episode: number)
                else { return .notInLibrary }
                return .found(try await resolution(for: episode, series: series, method: method, target: title.durationSeconds))
            }
        } catch is CancellationError {
            return .unavailable(.serverError)
        } catch {
            return .unavailable(.serverError)
        }
    }

    /// The movie or series, by provider ID in priority order and then by
    /// name and year. A shared link looks its title up with this too.
    func findTitle(
        _ title: PrismTitle, kind: PrismCandidate.Kind
    ) async throws -> (PrismCandidate, PrismMatchMethod)? {
        let ids: [(PrismProviderID, PrismMatchMethod)] = [
            title.tmdbId.map { (.tmdb($0), .tmdb) },
            title.imdbId.map { (.imdb($0), .imdb) },
            title.tvdbId.map { (.tvdb($0), .tvdb) },
        ].compactMap { $0 }
        for (id, method) in ids {
            try Task.checkCancellation()
            let found = try await lookup.titles(kind: kind, providerID: id)
                .filter { $0.kind == kind && id.matches($0) }
            if let best = Self.preferred(found, year: title.year) {
                return (best, method)
            }
        }
        // An episode's own title never names its series.
        let name = kind == .series ? (title.seriesTitle ?? "") : title.title
        guard !name.isEmpty else { return nil }
        try Task.checkCancellation()
        let named = try await lookup.titles(kind: kind, named: name).filter { $0.kind == kind }
        // A search result that carries one of the shared IDs is matched by
        // it, in the same order, whatever its name is on this server.
        for (id, method) in ids {
            if let best = Self.preferred(named.filter { id.matches($0) }, year: title.year) {
                return (best, method)
            }
        }
        // Otherwise the name and year, among results whose IDs don't say
        // they're a different title (a remake with the same name, say).
        let unconflicted = named.filter { !Self.conflicts($0, with: title) }
        guard let best = Self.bestNameMatch(unconflicted, kind: kind, name: name, year: title.year) else { return nil }
        return (best, .title)
    }

    /// True when the candidate and the shared title both have an ID of the
    /// same kind and the two differ.
    static func conflicts(_ candidate: PrismCandidate, with title: PrismTitle) -> Bool {
        let pairs: [(String?, String?)] = [
            (PrismTitle.idKey(candidate.tmdbId), PrismTitle.idKey(title.tmdbId)),
            (PrismTitle.idKey(candidate.imdbId), PrismTitle.idKey(title.imdbId)),
            (PrismTitle.idKey(candidate.tvdbId), PrismTitle.idKey(title.tvdbId)),
        ]
        return pairs.contains { lhs, rhs in
            guard let lhs, let rhs else { return false }
            return lhs != rhs
        }
    }

    private func resolution(
        for item: PrismCandidate, series: PrismCandidate?, method: PrismMatchMethod, target: Double?
    ) async throws -> PrismResolution {
        try Task.checkCancellation()
        // A server that won't list versions still plays its default copy.
        let versions = (try? await lookup.versions(of: item)) ?? []
        let chosen = Self.closestVersion(versions, to: target)
        // A version's duration is exact; a title's runtime is only whole
        // minutes, so it gets a minute more leeway before calling it
        // another cut.
        let difference: Double?
        if let exact = chosen?.durationSeconds, exact > 0 {
            difference = Self.runtimeDifference(local: exact, shared: target)
        } else {
            difference = Self.runtimeDifference(
                local: item.durationSeconds, shared: target, threshold: Self.runtimeMismatchThreshold + 60
            )
        }
        return PrismResolution(
            item: item, series: series, matchedBy: method, version: chosen, versions: versions,
            runtimeDifference: difference
        )
    }

    // MARK: - Rules

    /// Among titles with the same ID, the one released in the shared year
    /// (or nearest it), then the server's first.
    static func preferred(_ candidates: [PrismCandidate], year: Int?) -> PrismCandidate? {
        guard let year else { return candidates.first }
        return candidates.enumerated().min { lhs, rhs in
            let l = yearDistance(lhs.element.year, year) ?? Int.max
            let r = yearDistance(rhs.element.year, year) ?? Int.max
            return l == r ? lhs.offset < rhs.offset : l < r
        }?.element
    }

    /// A title whose normalised name is the shared one. With a shared year
    /// it must be released within a year of it (a title with no year of its
    /// own can't show that, so it doesn't match); without one, a name that
    /// several titles share is too ambiguous to pick from.
    static func bestNameMatch(
        _ candidates: [PrismCandidate], kind: PrismCandidate.Kind, name: String, year: Int?
    ) -> PrismCandidate? {
        let target = PrismTitle.normalisedName(name)
        guard !target.isEmpty else { return nil }
        let named = candidates.filter { $0.kind == kind && PrismTitle.normalisedName($0.title) == target }
        // A same-named result whose details couldn't be read might be the
        // right one or another title: no name-only match is made then.
        guard !named.contains(where: \.detailsUnavailable) else { return nil }
        guard let year else { return named.count == 1 ? named.first : nil }
        let close = named.filter { (yearDistance($0.year, year) ?? Int.max) <= 1 }
        return preferred(close, year: year)
    }

    /// Years apart, or nil when either year is missing or implausible (a
    /// malformed year mustn't overflow the subtraction).
    static func yearDistance(_ lhs: Int?, _ rhs: Int?) -> Int? {
        guard let lhs, let rhs, (1800...2300).contains(lhs), (1800...2300).contains(rhs) else { return nil }
        return abs(lhs - rhs)
    }

    /// The version whose running time is closest to the sharer's; the
    /// server's first when there's no running time to compare.
    static func closestVersion(_ versions: [PrismVersion], to target: Double?) -> PrismVersion? {
        guard let target, target > 0 else { return versions.first }
        let timed = versions.enumerated().filter { ($0.element.durationSeconds ?? 0) > 0 }
        guard let best = timed.min(by: { lhs, rhs in
            let l = abs((lhs.element.durationSeconds ?? 0) - target)
            let r = abs((rhs.element.durationSeconds ?? 0) - target)
            return l == r ? lhs.offset < rhs.offset : l < r
        }) else { return versions.first }
        return best.element
    }

    /// The difference in seconds when it is over the threshold, else nil.
    static func runtimeDifference(
        local: Double?, shared: Double?, threshold: Double = runtimeMismatchThreshold
    ) -> Double? {
        guard let local, let shared, local > 0, shared > 0 else { return nil }
        let difference = abs(local - shared)
        return difference > threshold ? difference : nil
    }
}
