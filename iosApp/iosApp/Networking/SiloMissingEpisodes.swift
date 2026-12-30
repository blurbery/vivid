import Foundation

/// Silo's list of the episodes in a season that have an air date but no file
/// in any library, aired or not. Its ordinary episode list leaves them out,
/// so Next Up reads this one to notice an episode it passes over, and the
/// detail pages read it for the episodes still to air (`UpcomingEpisodes`).
///
/// - `GET /api/v2/capabilities/unavailable-episodes` says whether the server
///   offers the list. An administrator can turn it off, and servers from
///   before 16 December 2026 don't have either route.
/// - `GET /api/v2/catalog/items/{season}/unavailable-episodes` is the list.
///
/// Both go through `HTTPClient.optionalSiloV2Exchange`, pinned to the account
/// and profile in use when the list is asked for. Nothing is sent to Emby, Jellyfin or
/// a Silo server that only speaks v1, a refusal never refreshes or ends the
/// session, and every failure reads as nothing missing.
actor SiloMissingEpisodes {
    static let shared = SiloMissingEpisodes()

    /// One season's missing episodes by the season's content ID, each with an
    /// empty file list, or none when the request fails.
    typealias SeasonList = @Sendable (_ seasonId: String) async -> [EpisodeListItem]

    static let capabilityPath = "/api/v2/capabilities/unavailable-episodes"

    private struct Key: Hashable {
        let account: RefreshAccountIdentity
        let profileId: String
    }

    private let http: HTTPClient
    private let tokenStore: TokenStore
    /// Whether the server offers the list, per sign-in and profile, until the
    /// app restarts. Only "available" and "no such route" are kept: a list
    /// turned off later is just empty, and one turned off now may come back.
    private var answers: [Key: Bool] = [:]

    init(http: HTTPClient = .shared, tokenStore: TokenStore = .shared) {
        self.http = http
        self.tokenStore = tokenStore
    }

    /// Reads seasons for the current account and profile, or nil when their
    /// server has no list to read.
    func seasonList() async -> SeasonList? {
        guard let auth = await tokenStore.captureOrdinaryRequestAuth(),
              MediaServerProvider.forServerID(auth.account.serverId) == .silo,
              let profileId = auth.profileId else { return nil }
        let key = Key(account: auth.account, profileId: profileId)
        guard await isOffered(key) == true else { return nil }
        return { [http] seasonId in
            await Self.episodes(seasonId: seasonId, key: key, http: http) ?? []
        }
    }

    /// One season's, as `auth` and nobody else. Emby and Jellyfin have none.
    /// Nil when Silo has no such list or couldn't be asked, as then nothing
    /// says which episodes are missing.
    func missing(from seasonId: String, as auth: CapturedOrdinaryRequestAuth) async -> [EpisodeListItem]? {
        guard MediaServerProvider.forServerID(auth.account.serverId) == .silo else { return [] }
        guard let profileId = auth.profileId else { return nil }
        let key = Key(account: auth.account, profileId: profileId)
        guard await isOffered(key) == true else { return nil }
        return await Self.episodes(seasonId: seasonId, key: key, http: http)
    }

    /// Nil when the server didn't answer.
    private func isOffered(_ key: Key) async -> Bool? {
        if let answer = answers[key] { return answer }
        let answered: HTTPRawResponse?
        do {
            answered = try await http.optionalSiloV2Exchange(
                method: "GET", path: Self.capabilityPath, expected: (key.account, key.profileId)
            )
        } catch {
            return nil
        }
        // A server that speaks only v1.
        guard let reply = answered else { return false }
        switch reply.statusCode {
        case 200..<300:
            // The same `state` and `allowed` document as theme music's.
            // Nil when it isn't that document at all.
            let isAllowed = SiloThemeMusic.capabilityAllowsPlayback(reply.data)
            if isAllowed == true { remember(true, for: key) }
            return isAllowed
        case 404, 405, 501:
            remember(false, for: key)
            return false
        default:
            return nil
        }
    }

    private func remember(_ answer: Bool, for key: Key) {
        if answers.count >= 16 { answers.removeAll() }
        answers[key] = answer
    }

    private struct Page: Decodable {
        let items: [Row]

        struct Row: Decodable {
            let contentId: String
            let seasonNumber: Int
            let episodeNumber: Int
            let title: String?
            let overview: String?
            let airDate: String?
        }
    }

    private static func episodes(seasonId: String, key: Key, http: HTTPClient) async -> [EpisodeListItem]? {
        guard let id = SiloThemeMusic.pathSegment(seasonId),
              let reply = try? await http.optionalSiloV2Exchange(
                  method: "GET", path: "/api/v2/catalog/items/\(id)/unavailable-episodes",
                  expected: (key.account, key.profileId)
              ),
              (200..<300).contains(reply.statusCode),
              let page = try? HTTPClient.makeJSONDecoder().decode(Page.self, from: reply.data)
        else { return nil }
        // Silo sends these rows without `files`, which elsewhere means the
        // server said nothing about them. Their stills are left out: only
        // some have one, so the cards use the series' own background.
        return page.items.map {
            EpisodeListItem(
                contentId: $0.contentId, seasonNumber: $0.seasonNumber, episodeNumber: $0.episodeNumber,
                title: $0.title, overview: $0.overview, airDate: $0.airDate, runtime: nil, imdbId: nil,
                tmdbId: nil, tvdbId: nil, stillUrl: nil, stillThumbhash: nil, userData: nil, files: []
            )
        }
    }
}
