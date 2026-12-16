import Foundation

// Cinema intros: the trailers and pre-rolls an Emby or Jellyfin server plays
// before a movie. `GET /Users/{userId}/Items/{id}/Intros` lists them (on
// Jellyfin 10.9 and later, `GET /Items/{id}/Intros`). Each is an item with
// its own ID, so it plays through the normal watch route, as a title's local
// trailers do. Silo has no equivalent.
//
// The lookup is optional from start to finish: a refusal, an error, a slow
// answer or an empty list plays the movie straight away.

/// One of the server's intros for a movie.
struct CinemaIntro: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// A trailer for another title.
        case trailer
        /// Anything else the server plays first, such as a custom intro video.
        case preRoll
    }

    let contentId: String
    let kind: Kind
}

/// The intros to play before a movie, and the movie's title for "Up next".
struct CinemaIntroPlan: Equatable, Sendable {
    let featureTitle: String?
    let intros: [CinemaIntro]
}

/// When intros play. Kept outside the player so every rule can be tested.
enum CinemaIntroPolicy {
    /// A server's list is cut to this many, so a misconfigured one can't put
    /// an evening of trailers in front of the movie.
    static let maximumIntros = 10

    /// Whether the signed-in server can have intros, which is when the
    /// setting shows. Silo has none.
    static var isOffered: Bool {
        let provider = MediaServerProvider.active
        return provider == .emby || provider == .jellyfin
    }

    /// Whether a start may ask the server for intros at all. Only a streamed
    /// start from the beginning on Emby or Jellyfin does: a resume, a
    /// download, a shuffle, a Prism session and an AirPlay route all go
    /// straight to the title.
    static func mayAsk(
        enabled: Bool,
        provider: MediaServerProvider,
        isDownload: Bool,
        resumePositionOverride: Double?,
        isShuffle: Bool,
        prismActive: Bool,
        airPlayActive: Bool
    ) -> Bool {
        guard enabled, provider == .emby || provider == .jellyfin else { return false }
        guard !isDownload, !isShuffle, !prismActive, !airPlayActive else { return false }
        if let resumePositionOverride, resumePositionOverride > 0 { return false }
        return true
    }

    /// Whether the item itself gets intros: a movie that will start at its
    /// beginning. A saved resume point only counts when the start isn't a
    /// Play from Beginning.
    static func featureQualifies(_ feature: CinemaIntroFeature, startFromBeginning: Bool) -> Bool {
        guard feature.type == "Movie" else { return false }
        return startFromBeginning || feature.resumePositionTicks <= 0
    }
}

/// What the lookup needs to know about the item being played.
struct CinemaIntroFeature: Equatable, Sendable {
    let type: String
    let title: String?
    let resumePositionTicks: Double
}

/// Reads the two replies of a lookup. Anything missing or unreadable is no
/// feature and no intros.
enum CinemaIntroParsing {
    static func feature(_ data: Data?) -> CinemaIntroFeature? {
        guard let data, let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = raw["Type"] as? String else { return nil }
        let userData = raw["UserData"] as? [String: Any]
        let ticks = (userData?["PlaybackPositionTicks"] as? NSNumber)?.doubleValue ?? 0
        let name = (raw["Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return CinemaIntroFeature(
            type: type,
            title: name?.isEmpty == false ? name : nil,
            resumePositionTicks: ticks.isFinite ? ticks : 0
        )
    }

    /// The list's playable videos in server order, each once, without the
    /// movie itself. `pathID` returns an ID that is safe in a request path,
    /// or nil for one that isn't.
    static func intros(_ data: Data?, featureID: String, pathID: (String) -> String?) -> [CinemaIntro] {
        guard let data, let reply = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let rows = reply as? [[String: Any]] ?? (reply as? [String: Any])?["Items"] as? [[String: Any]] ?? []
        var seen: Set<String> = [featureID]
        var intros: [CinemaIntro] = []
        for row in rows {
            guard let id = (row["Id"] as? String).flatMap(pathID),
                  (row["MediaType"] as? String ?? "Video") == "Video",
                  seen.insert(id).inserted else { continue }
            let isTrailer = row["Type"] as? String == "Trailer"
                || (row["ExtraType"] as? String)?.lowercased() == "trailer"
            intros.append(CinemaIntro(contentId: id, kind: isTrailer ? .trailer : .preRoll))
            if intros.count == CinemaIntroPolicy.maximumIntros { break }
        }
        return intros
    }
}

/// Asks the signed-in server for a movie's intros.
enum CinemaIntroLookup {
    /// How long the whole lookup may take. The player waits for it before it
    /// starts the movie, so the bound is short.
    static let lookupSeconds: Double = 3

    /// The intros to play before `contentId`, or nil to play it straight
    /// away: not a movie, a movie with a resume point, no intros, or no
    /// answer in time.
    static func plan(contentId: String, startFromBeginning: Bool, provider: MediaServerProvider) async -> CinemaIntroPlan? {
        await ThemeSongFiles.withDeadline(seconds: lookupSeconds) {
            switch provider {
            case .silo:
                return nil
            case .emby:
                guard let connection = try? await EmbyConnection.current() else { return nil }
                return await plan(contentId: contentId, startFromBeginning: startFromBeginning, emby: connection)
            case .jellyfin:
                guard let connection = try? await JellyfinConnection.current() else { return nil }
                return await plan(
                    contentId: contentId, startFromBeginning: startFromBeginning, jellyfin: connection,
                    legacy: JellyfinLegacyRoutes.shared.prefersLegacy(connection.serverURL)
                )
            }
        }
    }

    static func plan(contentId: String, startFromBeginning: Bool, emby connection: EmbyConnection) async -> CinemaIntroPlan? {
        guard let id = try? EmbyConnection.id(contentId),
              let userID = connection.userID.flatMap({ try? EmbyConnection.id($0) }) else { return nil }
        let base = "/Users/\(userID)/Items/\(id)"
        return await plan(featureID: id, startFromBeginning: startFromBeginning,
                          pathID: { try? EmbyConnection.id($0) }) { suffix in
            await connection.optionalData(base + suffix)
        }
    }

    static func plan(contentId: String, startFromBeginning: Bool, jellyfin connection: JellyfinConnection,
                     legacy: Bool) async -> CinemaIntroPlan? {
        guard let id = try? JellyfinConnection.id(contentId),
              let base = JellyfinExtras.basePath(itemID: id, userID: connection.userID, legacy: legacy)
        else { return nil }
        return await plan(featureID: id, startFromBeginning: startFromBeginning,
                          pathID: { try? JellyfinConnection.id($0) }) { suffix in
            await connection.optionalData(base + suffix)
        }
    }

    /// The item and its intros are asked for together, so a movie waits for
    /// one round trip. Anything that isn't a movie about to start from its
    /// beginning returns as soon as the item answers, and drops the list.
    private static func plan(
        featureID: String,
        startFromBeginning: Bool,
        pathID: (String) -> String?,
        get: @escaping @Sendable (_ suffix: String) async -> Data?
    ) async -> CinemaIntroPlan? {
        async let list = get("/Intros")
        guard let feature = CinemaIntroParsing.feature(await get("")),
              CinemaIntroPolicy.featureQualifies(feature, startFromBeginning: startFromBeginning) else { return nil }
        let intros = CinemaIntroParsing.intros(await list, featureID: featureID, pathID: pathID)
        return intros.isEmpty ? nil : CinemaIntroPlan(featureTitle: feature.title, intros: intros)
    }
}
