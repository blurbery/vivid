import Foundation

/// Reads the Top Shelf rows from a Silo server for one viewing profile.
struct SiloShelfSource: Sendable {
    private let transport: SiloTransport
    private let tokens: SiloAccessTokens
    private let profileID: String
    private let profileToken: String?

    /// - Parameters:
    ///   - refreshToken: read only if the server turns the access token down.
    ///   - stillAllowed: whether the viewer may still be shown, asked before
    ///     every request.
    init(
        server: String,
        accessToken: String,
        profileID: String,
        profileToken: String?,
        refreshToken: @escaping @Sendable () -> String?,
        session: URLSession = SiloTransport.session,
        stillAllowed: @escaping @Sendable () -> Bool
    ) {
        let transport = SiloTransport(server: server, session: session, stillAllowed: stillAllowed)
        self.transport = transport
        self.profileID = profileID
        self.profileToken = profileToken
        tokens = SiloAccessTokens(current: accessToken) {
            try await Self.freshAccessToken(from: transport, refreshToken: refreshToken())
        }
    }

    func fetchFeed() async throws -> ShelfFeed {
        // A server that can't say which artwork sizes it has still has rows.
        let capability = try? await get(.imageCapability).decoded(
            ImageSizeCapabilityResponse.self,
            keys: .convertFromSnakeCase
        )
        let imageQuery = ImageSizeSelection.queryEntries(capability: capability, prefersLargeImages: true)

        let reply = try await get(.homeSections, query: imageQuery)
        let home = try reply.decoded(SiloHomePayload.self)
        let isResume: (String) -> Bool = { $0 == "continue_watching" || $0 == "in_progress" }
        let isUpNext: (String) -> Bool = { $0.contains("next") }
        guard !home.isUnreadable(where: { isResume($0) || isUpNext($0) }) else { throw ShelfFailure.badResponse }
        func entries(where matches: (String) -> Bool) -> [ShelfEntry] {
            home.sections.filter { matches($0.kind) }.flatMap(\.items).map { entry(from: $0, relativeTo: reply.url) }
        }
        var feed = ShelfFeed(resume: entries(where: isResume), upNext: entries(where: isUpNext))

        let series = Set((feed.resume + feed.upNext).filter { $0.kind == .episode }.compactMap(\.seriesID))
        let art = await seriesArtwork(for: series, imageQuery: imageQuery)
        feed.resume = feed.resume.map { $0.withSeriesArtwork(from: art) }
        feed.upNext = feed.upNext.map { $0.withSeriesArtwork(from: art) }
        return feed
    }

    private func entry(from item: SiloHomePayload.Item, relativeTo url: URL) -> ShelfEntry {
        let kind: ShelfEntry.Kind
        switch item.type {
        case "movie": kind = .movie
        case "episode": kind = .episode
        default: kind = .other
        }
        // An episode's series background when the row sends it, and its own
        // still otherwise. The series lookup replaces either when it works.
        let rowBackdrop = (kind == .episode ? item.seriesBackdropURL : nil) ?? item.backdropURL
        return ShelfEntry(
            id: item.contentID,
            kind: kind,
            title: item.title,
            seriesID: item.seriesID,
            seriesTitle: item.seriesTitle,
            season: item.seasonNumber,
            episode: item.episodeNumber,
            progress: ShelfEntry.progress(positionSeconds: item.positionSeconds, durationSeconds: item.durationSeconds),
            remainingSeconds: ShelfEntry.remaining(
                positionSeconds: item.positionSeconds,
                durationSeconds: item.durationSeconds
            ),
            durationSeconds: ShelfEntry.duration(seconds: item.durationSeconds),
            summary: ShelfEntry.summary(item.overview),
            poster: Self.artwork(item.posterURL, relativeTo: url),
            backdrop: Self.artwork(rowBackdrop, relativeTo: url)
        )
    }

    // MARK: - Episode artwork

    /// A series' own poster and background.
    struct SeriesArtwork: Equatable, Sendable {
        var poster: ShelfArtwork?
        var backdrop: ShelfArtwork?
    }

    /// Each series' main artwork, one lookup per series, all at once. An
    /// episode's own image is a 16:9 still that would look wrong in a poster
    /// tile, and the series background suits the full screen better than a
    /// frame from the episode. A series whose lookup fails is left out, and
    /// its episodes keep their own images.
    private func seriesArtwork(for seriesIDs: Set<String>, imageQuery: [String: String]) async -> [String: SeriesArtwork] {
        await withTaskGroup(of: (String, SeriesArtwork?).self) { group in
            for id in seriesIDs {
                group.addTask {
                    guard let reply = try? await get(.item(id), query: imageQuery),
                          let payload = try? reply.decoded(SiloItemPayload.self)
                    else { return (id, nil) }
                    return (id, SeriesArtwork(
                        poster: Self.artwork(payload.posterURL, relativeTo: reply.url),
                        backdrop: Self.artwork(payload.backdropURL, relativeTo: reply.url)
                    ))
                }
            }
            var found: [String: SeriesArtwork] = [:]
            for await (id, art) in group {
                if let art { found[id] = art }
            }
            return found
        }
    }

    /// A server-relative path is resolved against the server it came from;
    /// the shared helper refuses one that would resolve to another host.
    /// Silo builds the size into the address it sends, so the one picture
    /// serves both screen scales.
    private static func artwork(_ raw: String?, relativeTo url: URL) -> ShelfArtwork? {
        guard let raw, !raw.isEmpty else { return nil }
        return SiloAPICompatibility.artworkURL(raw, relativeTo: url).map { ShelfArtwork($0) }
    }

    // MARK: - Requests

    /// A signed GET. When the server answers 401 the request is tried once
    /// more with a refreshed access token, if one can be had.
    private func get(_ route: SiloRoute, query: [String: String] = [:]) async throws -> SiloTransport.Reply {
        let token = await tokens.current
        var reply = try await send(route, query: query, accessToken: token)
        if reply.status == 401, let fresh = try await tokens.replacement(for: token) {
            reply = try await send(route, query: query, accessToken: fresh)
        }
        guard reply.succeeded else { throw ShelfFailure.http(reply.status) }
        return reply
    }

    private func send(
        _ route: SiloRoute,
        query: [String: String],
        accessToken: String
    ) async throws -> SiloTransport.Reply {
        try await transport.send(route, query: query) { request in
            request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
            request.setValue(profileID, forHTTPHeaderField: "X-Profile-Id")
            if let profileToken { request.setValue(profileToken, forHTTPHeaderField: "X-Profile-Token") }
        }
    }

    /// Trades the stored refresh token for a new access token. The request
    /// carries no bearer or profile headers: the refresh token is the proof.
    private static func freshAccessToken(from transport: SiloTransport, refreshToken: String?) async throws -> String {
        guard let refreshToken, !refreshToken.isEmpty else { throw ShelfFailure.refreshRefused }
        let body = try JSONEncoder().encode(["refresh_token": refreshToken])
        let reply = try await transport.send(.refresh, mapsReply: false) { request in
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        switch reply.status {
        case 200..<300:
            let token = try reply.decoded(SiloRefreshPayload.self).accessToken
            guard !token.isEmpty else { throw ShelfFailure.badResponse }
            return token
        case 400, 401, 403:
            // The sign-in itself has ended. Only the app can fix that.
            throw ShelfFailure.refreshRefused
        default:
            throw ShelfFailure.http(reply.status)
        }
    }
}

private extension SiloTransport.Reply {
    func decoded<Payload: Decodable>(
        _ type: Payload.Type,
        keys: JSONDecoder.KeyDecodingStrategy = .useDefaultKeys
    ) throws -> Payload {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = keys
        return try decoder.decode(type, from: body)
    }
}

extension ShelfEntry {
    /// An episode shows its series' main poster and background when they're
    /// known. Films and anything else keep their own.
    func withSeriesArtwork(from artwork: [String: SiloShelfSource.SeriesArtwork]) -> ShelfEntry {
        guard kind == .episode, let seriesID, let series = artwork[seriesID] else { return self }
        var entry = self
        if let poster = series.poster { entry.poster = poster }
        if let backdrop = series.backdrop { entry.backdrop = backdrop }
        return entry
    }
}
