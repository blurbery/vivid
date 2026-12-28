import Foundation

/// The server and profile Live's channels belong to.
struct LiveScope: Hashable, Sendable {
    let server: String
    let profile: String

    @MainActor
    static var current: LiveScope? {
        guard let server = ServerRegistry.shared.activeServerId,
              let profile = AuthService.shared.profileId, !profile.isEmpty else { return nil }
        return LiveScope(server: server, profile: profile)
    }
}

/// What Live asks of a server. The app uses `live`; tests and the mock-up's
/// library in debug builds supply their own.
struct LiveServer: Sendable {
    typealias Auth = CapturedOrdinaryRequestAuth

    /// A source's titles, with the episodes the source itself lists.
    struct Listing: Sendable {
        var titles: [LiveTitle] = []
        var episodes: [String: [LiveEpisode]] = [:]
        /// When the watched marks in it were true, for titles that come from
        /// Home's index rather than from the server now.
        var watchedAsOf: Date?
    }

    struct SeriesEpisodes: Sendable {
        var episodes: [LiveEpisode]
        /// Silo only.
        var seasons: [LiveSeasonMark] = []
    }

    struct SeasonPlace: Sendable {
        let seriesID: String
        let number: Int
    }

    /// One page of the picker's series.
    struct CandidatePage: Sendable {
        var candidates: [LiveCandidate]
        var nextOffset: Int
        var snapshot: String?
        var hasMore: Bool
    }

    /// The studio index hasn't been matched with the library yet.
    struct StudioNotReady: Error {}

    /// The most requests Live has in flight, everything together.
    static let gate = RequestGate(limit: 4)

    /// The sign-in the requests that follow are pinned to. A switch of server
    /// or profile part-way through fails them rather than mixing accounts.
    var signIn: @Sendable () async throws -> Auth?
    var listing: @Sendable (LiveSource, Auth?) async throws -> Listing
    /// The previous read lets Silo skip seasons that haven't changed.
    var episodes: @Sendable (_ seriesID: String, _ previous: SeriesEpisodes?, Auth?) async throws -> SeriesEpisodes
    /// A film's, episode's or series' own page.
    var title: @Sendable (_ contentID: String, Auth?) async throws -> LiveTitle
    /// What a season's own ID stands for. Nil when it isn't a season's.
    var season: @Sendable (_ contentID: String, Auth?) async throws -> SeasonPlace?
    /// The first few titles of a collection.
    var look: @Sendable (LiveSource, Auth?) async throws -> LiveCandidate.Look
    var series: @Sendable (_ query: String, _ offset: Int, _ snapshot: String?, Auth?) async throws -> CandidatePage
    var people: @Sendable (_ query: String, Auth?) async throws -> [LiveCandidate]
    /// What the viewer has watched and put on their lists.
    var own: @Sendable (Auth?) async throws -> LiveTaste.Own
    /// The library's best rated films, for when nothing better is known.
    var bestRated: @Sendable (Auth?) async throws -> [LiveTitle]
    /// The leads of these titles. Casts already on the device come along, so
    /// they aren't asked for again.
    var leads: @Sendable ([LiveTaste.Pick], [String: [CastMember]], Auth?) async throws -> [LiveCandidate]
    var playlists: @Sendable (Auth?) async throws -> [LiveCandidate]
    /// A title's poster and background, at the sizes its own page has.
    struct Artwork: Equatable, Sendable {
        var poster: String?
        var backdrop: String?
    }

    var artwork: @Sendable (LiveTitle, Auth?) async throws -> Artwork = { title, _ in title.listedArtwork }

    static let live = LiveLibraryReader().server
}

extension LiveServer {
    /// The sign-in, only while it's still this scope's. What's read is kept
    /// under the scope, so another profile's answer must never reach it.
    func signIn(for scope: LiveScope?) async throws -> Auth? {
        let auth = try await signIn()
        if let auth, let scope, auth.account.serverId != scope.server || auth.profileId != scope.profile {
            throw HTTPError.requestIdentityChanged
        }
        return auth
    }
}

extension LiveServer {
    func isStill(_ scope: LiveScope?) async -> Bool {
        do {
            _ = try await signIn(for: scope)
            return true
        } catch {
            return false
        }
    }
}

/// A page of titles in Live's own shape. It keeps the logo, exact length and
/// series that `BrowseItem` drops.
struct LiveTitlePage: Decodable, Sendable {
    struct Row: Decodable, Sendable {
        struct State: Decodable, Sendable {
            var played: Bool?
            var watchedCount: Int?
        }

        let contentId: String
        let type: String
        var title: String?
        var year: Int?
        var overview: String?
        var genres: [String]?
        var runtime: Double?
        var durationSeconds: Double?
        var seriesId: String?
        var seriesTitle: String?
        var seasonNumber: Int?
        var episodeNumber: Int?
        var episodeCount: Int?
        var posterUrl: String?
        var posterThumbhash: String?
        var backdropUrl: String?
        var backdropThumbhash: String?
        var stillUrl: String?
        var stillThumbhash: String?
        var logoUrl: String?
        var userState: State?
    }

    let items: [Row]
    var total: Int?
    var hasMore: Bool?
    var snapshot: String?
}

/// Reads Live's line-ups through the app's own API, for every provider.
struct LiveLibraryReader: Sendable {
    /// Silo sends 200 titles at most, and older ones 100, so every read
    /// follows `hasMore` whatever it asked for.
    static let pageSize = 200
    /// A million titles, so a server that never says it has no more can't
    /// keep a read going for ever.
    private static let maxPages = 5_000
    /// How much of the viewer's history and of each list is looked at.
    static let historyRows = 100
    static let listRows = 60
    /// One slow list doesn't hold up the picker.
    static let ownPatience = Duration.seconds(4)

    var api = VividAPI.shared
    var gate = LiveServer.gate
    var signIn: @Sendable () async -> LiveServer.Auth? = { await TokenStore.shared.captureOrdinaryRequestAuth() }
    /// A brand's titles from Home's own index, which needs no request.
    var studioTitles: @Sendable (_ brandID: String) async throws -> [BrowseItem] = { try await studioTitles(for: $0) }
    var studioIndexReadAt: @Sendable () async -> Date? = { await StudiosNetworksStore.shared.libraryReadAt }

    var server: LiveServer {
        LiveServer(
            signIn: { try await requiredSignIn() },
            listing: { try await listing($0, auth: $1) },
            episodes: { try await episodes(of: $0, previous: $1, auth: $2) },
            title: { try await title($0, auth: $1) },
            season: { try await season($0, auth: $1) },
            look: { try await look($0, auth: $1) },
            series: { try await seriesPage(query: $0, offset: $1, snapshot: $2, auth: $3) },
            people: { try await people(matching: $0, auth: $1) },
            own: { try await own(auth: $0) },
            bestRated: { try await bestRated(auth: $0) },
            leads: { try await leads(of: $0, casts: $1, auth: $2) },
            playlists: { try await playlists(auth: $0) },
            artwork: { try await artwork(of: $0, auth: $1) }
        )
    }

    private func requiredSignIn() async throws -> LiveServer.Auth {
        guard let auth = await signIn() else { throw HTTPError.requestIdentityChanged }
        return auth
    }

    private static func provider(_ auth: LiveServer.Auth?) -> MediaServerProvider {
        .forServerID(auth?.account.serverId)
    }

    // MARK: Titles

    func listing(_ source: LiveSource, auth: LiveServer.Auth?) async throws -> LiveServer.Listing {
        switch source {
        case .series(let id):
            return LiveServer.Listing(titles: [try await title(id, auth: auth)])
        case .studio(let brandID):
            let titles = try await studioTitles(brandID).compactMap(LiveTitle.init)
            return LiveServer.Listing(titles: titles, watchedAsOf: await studioIndexReadAt() ?? .distantPast)
        case .collection, .person:
            return try await listing(rows: rows(of: source, auth: auth), auth: auth)
        }
    }

    private func rows(of source: LiveSource, auth: LiveServer.Auth?) async throws -> [LiveTitlePage.Row] {
        var rows: [LiveTitlePage.Row] = []
        var snapshot: String?
        for _ in 0..<Self.maxPages {
            let page = try await page(of: source, offset: rows.count, limit: Self.pageSize, snapshot: snapshot, auth: auth)
            rows += page.items
            snapshot = snapshot ?? page.snapshot
            guard page.hasMore == true, !page.items.isEmpty else { break }
        }
        return rows
    }

    private func page(of source: LiveSource, offset: Int, limit: Int, snapshot: String?,
                      auth: LiveServer.Auth?) async throws -> LiveTitlePage {
        var query = ["offset": String(offset), "limit": String(limit)]
        switch source {
        case .collection(let id, .playlist, _):
            return try await gate.run { [api] in
                try await api.playlistItems(playlistId: id, offset: offset, limit: limit, as: LiveTitlePage.self, expectedAuth: auth)
            }
        case .collection(let id, let kind, _):
            query["source"] = (kind ?? .regular).catalogSource
            query["collection_id"] = id
            query["include_total"] = "false"
        case .person(let id, let nativeID):
            Self.rememberPerson(id, nativeID: nativeID, auth: auth)
            query["source"] = "person"
            query["person_id"] = String(id)
            query["sort"] = "year"
            query["order"] = "desc"
        case .series, .studio:
            return LiveTitlePage(items: [])
        }
        if let snapshot { query["snapshot"] = snapshot }
        return try await gate.run { [api, query] in
            try await api.catalog(query: query, as: LiveTitlePage.self, expectedAuth: auth)
        }
    }

    private func listing(rows: [LiveTitlePage.Row], auth: LiveServer.Auth?) async -> LiveServer.Listing {
        let isNative = Self.provider(auth).usesNativeUser
        var listing = LiveServer.Listing()
        var seen = Set<String>()
        // A series that's here whole plays whole, whichever of its episodes
        // are listed as well.
        let whole = Set(rows.lazy.filter { $0.type == "series" }.map(\.contentId))
        for row in rows {
            if let title = row.liveTitle(isNative: isNative) {
                if seen.insert(title.id).inserted { listing.titles.append(title) }
            } else if let (series, episode) = row.liveEpisode(isNative: isNative), !whole.contains(series.id),
                      seen.insert(episode.id).inserted {
                if seen.insert(series.id).inserted { listing.titles.append(series) }
                listing.episodes[series.id, default: []].append(episode)
            }
        }
        for index in listing.titles.indices {
            guard let episodes = listing.episodes[listing.titles[index].id] else { continue }
            listing.titles[index].isWatched = episodes.allSatisfy(\.isWatched)
        }
        return listing
    }

    func title(_ contentID: String, auth: LiveServer.Auth?) async throws -> LiveTitle {
        let detail = try await gate.run { [api] in try await api.itemDetail(contentId: contentID, expectedAuth: auth) }
        return LiveTitle(detail)
    }

    /// Silo's lists carry a card's artwork, 300 pixels wide, unless they're
    /// asked for large artwork as they are on Apple TV. The title's own page
    /// has it larger. It doesn't wait behind line-ups being read, because
    /// it's for the one title on screen.
    func artwork(of title: LiveTitle, auth: LiveServer.Auth?) async throws -> LiveServer.Artwork {
        guard !Self.provider(auth).usesNativeUser, !ImageSizeCapability.platformPrefersLargeImages else { return title.listedArtwork }
        let detail = try await api.itemDetail(contentId: title.id, expectedAuth: auth)
        return .init(poster: detail.posterUrl ?? title.posterURL, backdrop: detail.backdropUrl ?? title.backdropURL)
    }

    // MARK: Episodes

    /// Every playable episode of the regular seasons, in order. A series the
    /// server no longer has gives none rather than failing its channel.
    func episodes(of seriesID: String, previous: LiveServer.SeriesEpisodes?,
                  auth: LiveServer.Auth?) async throws -> LiveServer.SeriesEpisodes {
        do {
            if Self.provider(auth).usesNativeUser {
                let list = try await gate.run { [api] in try await api.wholeSeriesEpisodes(seriesId: seriesID, expectedAuth: auth) }
                return .init(episodes: Self.live(list.episodes, seriesID: seriesID, isNative: true))
            }
            return try await seasonEpisodes(of: seriesID, previous: previous, auth: auth)
        } catch where Self.isGone(error) {
            return .init(episodes: [])
        }
    }

    private func seasonEpisodes(of seriesID: String, previous: LiveServer.SeriesEpisodes?,
                                auth: LiveServer.Auth?) async throws -> LiveServer.SeriesEpisodes {
        let list = try await gate.run { [api] in try await api.seasons(seriesId: seriesID, expectedAuth: auth) }
        let seasons = list.seasons.filter { !($0.isSpecials ?? false) && $0.seasonNumber > 0 }.map(LiveSeasonMark.init)
        let kept = Dictionary(grouping: previous?.episodes ?? [], by: \.season)
        var marks: [LiveSeasonMark] = []
        var bySeason: [Int: [LiveEpisode]] = [:]
        // Any season that fails fails the series, so one is never quietly
        // left out.
        try await withThrowingTaskGroup(of: (Int, [LiveEpisode]).self) { group in
            for season in seasons {
                if let mark = previous?.seasons.first(where: { $0.stillDescribes(season) }),
                   let episodes = kept[season.number], episodes.count == season.episodeCount {
                    bySeason[season.number] = episodes
                    marks.append(mark)
                    continue
                }
                marks.append(season)
                group.addTask { [api, gate] in
                    let answer = try await gate.run {
                        try await api.episodes(seriesId: seriesID, seasonNumber: season.number, expectedAuth: auth)
                    }
                    return (season.number, Self.live(answer.episodes, seriesID: seriesID, isNative: false))
                }
            }
            for try await (number, episodes) in group { bySeason[number] = episodes }
        }
        return .init(episodes: seasons.flatMap { bySeason[$0.number] ?? [] }, seasons: marks)
    }

    static func live(_ episodes: [EpisodeListItem], seriesID: String, isNative: Bool, now: Date = Date()) -> [LiveEpisode] {
        EpisodeShuffleQueue.playable(episodes, now: now).map { episode in
            LiveEpisode(
                id: episode.contentId, seriesID: seriesID, season: episode.seasonNumber, number: episode.episodeNumber,
                title: episode.title ?? String(localized: "Episode \(String(episode.episodeNumber))"),
                overview: episode.overview,
                seconds: LiveTitle.usableSeconds(isNative ? episode.userData?.durationSeconds : episode.runtime.map { Double($0) * 60 }),
                isWatched: episode.userData?.played ?? false,
                stillURL: episode.stillUrl, stillThumbhash: episode.stillThumbhash
            )
        }
    }

    /// The server answered that the title isn't there or isn't allowed. An
    /// Emby account outside its hours isn't that: it gets back in later.
    static func isGone(_ error: Error) -> Bool {
        let state = ErrorState(error)
        return state.isNotFound || state.isForbidden
    }

    /// Emby is keeping this account out for now, by its hours.
    static func isRestricted(_ error: Error) -> Bool { ErrorState(error).isAccountRestricted }

    /// The series and number of a season, or nil for anything else.
    func season(_ contentID: String, auth: LiveServer.Auth?) async throws -> LiveServer.SeasonPlace? {
        let detail = try await gate.run { [api] in try await api.itemDetail(contentId: contentID, expectedAuth: auth) }
        guard detail.type.lowercased() == "season", let series = detail.seriesId, let number = detail.seasonNumber else { return nil }
        return .init(seriesID: series, number: number)
    }

    // MARK: Studios

    /// Waits for Home's studio index while it's being built, which the first
    /// time can take minutes on a large library.
    @MainActor
    private static func studioTitles(for brandID: String) async throws -> [BrowseItem] {
        let store = StudiosNetworksStore.shared
        store.refresh()
        // Home's index as well, so its load carries on if this is cancelled.
        Task { await store.loadIfNeeded() }
        while store.results[brandID]?.allIDs.isEmpty != false {
            switch store.status {
            case .failed, .needsAccount:
                throw LiveServer.StudioNotReady()
            case .ready where !store.isLoading:
                // Matched, and the library has nothing from this brand.
                return []
            default:
                break
            }
            try await Task.sleep(for: .milliseconds(400))
        }
        let titles = await store.libraryTitles(for: brandID)
        // The system can clear the library behind the matches. It's being
        // read again, and until then this isn't an empty studio.
        if titles.isEmpty {
            try Task.checkCancellation()
            throw LiveServer.StudioNotReady()
        }
        return titles
    }

    // MARK: People

    /// Jellyfin's numeric person ID is only known on the device that made
    /// it. A channel from another device brings the ID it stands for.
    private static func rememberPerson(_ id: Int, nativeID: String?, auth: LiveServer.Auth?) {
        guard let nativeID, let partition = peoplePartition(auth) else { return }
        JellyfinPeopleStore.shared.remember(routeID: String(id), nativeID: nativeID, partition: partition)
    }

    private static func peoplePartition(_ auth: LiveServer.Auth?) -> String? {
        guard let auth, provider(auth) == .jellyfin, let user = auth.profileId else { return nil }
        return ProviderWatchlistStore.storagePrefix(provider: .jellyfin, serverID: auth.account.serverId, userID: user)
    }

    /// A person with the ID that works on every device.
    static func person(id: Int, server: String, profile: String) -> LiveSource {
        let partition = MediaServerProvider.forServerID(server) == .jellyfin
            ? ProviderWatchlistStore.storagePrefix(provider: .jellyfin, serverID: server, userID: profile) : nil
        return .person(id: id, nativeID: partition.flatMap { JellyfinPeopleStore.shared.nativeID(routeID: String(id), partition: $0) })
    }

    private static func person(id: Int, auth: LiveServer.Auth?) -> LiveSource {
        person(id: id, server: auth?.account.serverId ?? "", profile: auth?.profileId ?? "")
    }

    func people(matching query: String, auth: LiveServer.Auth?) async throws -> [LiveCandidate] {
        let people = try await gate.run { [api] in try await api.searchPeople(query, expectedAuth: auth) }
        return people.map { person in
            LiveCandidate(source: Self.person(id: person.id, auth: auth), name: person.name,
                          photo: person.photoUrl.map { .init(url: $0, thumbhash: person.photoThumbhash) })
        }
    }

    /// The viewer's history and lists, one request each and side by side. One
    /// that fails or takes too long is simply missing.
    func own(auth: LiveServer.Auth?) async throws -> LiveTaste.Own {
        async let watched = promptly { try await history(auth: auth) }
        async let favourites = promptly { try await list(.favorites, limit: Self.listRows, auth: auth) }
        async let watchlist = promptly { try await list(.watchlist, limit: Self.listRows, auth: auth) }
        let own = await LiveTaste.Own(watched: watched ?? [], favourites: favourites ?? [], watchlist: watchlist ?? [])
        try Task.checkCancellation()
        return own
    }

    private func list(_ list: VividAPI.PersonalList, limit: Int, auth: LiveServer.Auth?) async throws -> [LiveTitle] {
        let page = try await gate.run { [api] in
            try await api.personalList(list, limit: limit, as: LiveTitlePage.self, expectedAuth: auth)
        }
        return Self.titles(page.items, isNative: Self.provider(auth).usesNativeUser)
    }

    /// Silo's history shows an episode as its series' card. A server without
    /// v2's list has none to give.
    private func history(auth: LiveServer.Auth?) async throws -> [LiveTitle] {
        guard let auth, Self.provider(auth) == .silo else { return try await list(.history, limit: Self.historyRows, auth: auth) }
        guard let profile = auth.profileId, let reply = try await gate.run({ [api] in
            try await api.http.optionalSiloV2Exchange(
                method: "GET", path: "/api/v2/history", query: ["limit": String(Self.historyRows)], expected: (auth.account, profile))
        }), (200..<300).contains(reply.statusCode) else { return [] }
        let page = try HTTPClient.makeJSONDecoder().decode(LiveTitlePage.self, from: reply.data)
        let server = URL(string: auth.account.serverURL)
        func link(_ raw: String?) -> String? { raw.flatMap { SiloAPICompatibility.artworkURL($0, relativeTo: server)?.absoluteString } }
        return Self.titles(page.items, isNative: false).map { title in
            var title = title
            title.posterURL = link(title.posterURL)
            title.backdropURL = link(title.backdropURL)
            title.logoURL = link(title.logoURL)
            return title
        }
    }

    private static func titles(_ rows: [LiveTitlePage.Row], isNative: Bool) -> [LiveTitle] {
        var seen = Set<String>()
        return rows.compactMap { $0.ownTitle(isNative: isNative) }.filter { seen.insert($0.id).inserted }
    }

    /// Nil when it fails or isn't done in time.
    private func promptly<Value: Sendable>(_ read: @escaping @Sendable () async throws -> Value) async -> Value? {
        await withTaskGroup(of: Value?.self) { group in
            group.addTask { try? await read() }
            group.addTask {
                try? await Task.sleep(for: Self.ownPatience)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// No provider sends how many people voted, so a big library's best rated
    /// films can be ones hardly anyone has seen. This is the last resort.
    func bestRated(auth: LiveServer.Auth?) async throws -> [LiveTitle] {
        let isNative = Self.provider(auth).usesNativeUser
        let page = try await gate.run { [api] in
            try await api.catalog(query: [
                "source": "query", "type": "movie", "offset": "0", "limit": "60", "include_total": "false",
                "sort": isNative ? "rating" : "rating_tmdb", "order": "desc",
            ], as: LiveTitlePage.self, expectedAuth: auth)
        }
        return page.items.compactMap { $0.liveTitle(isNative: isNative) }
    }

    /// No server lists people by how much of the library they're in, so the
    /// first ones offered are the leads of titles that matter to the viewer.
    func leads(of picks: [LiveTaste.Pick], casts known: [String: [CastMember]], auth: LiveServer.Auth?) async throws -> [LiveCandidate] {
        var casts = picks.map { known[$0.title.id] }
        var failure: Error?
        await withTaskGroup(of: (Int, Result<[CastMember], Error>).self) { group in
            for (index, pick) in picks.enumerated() where casts[index] == nil {
                group.addTask { [api, gate] in
                    do {
                        let detail = try await gate.run { try await api.itemDetail(contentId: pick.title.id, expectedAuth: auth) }
                        return (index, .success(detail.cast ?? []))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            for await (index, result) in group {
                switch result {
                case .success(let cast): casts[index] = cast
                case .failure(let error): failure = error
                }
            }
        }
        try Task.checkCancellation()
        // One title that can't be read isn't missed. All of them is a server
        // that isn't answering.
        if let failure, casts.allSatisfy({ $0 == nil }) { throw failure }
        return LiveTaste.leads(of: zip(picks, casts).map { ($0, $1 ?? []) }).map { member, id, titles in
            LiveCandidate(source: Self.person(id: id, auth: auth), name: member.name,
                          photo: member.photoUrl.map { .init(url: $0, thumbhash: member.photoThumbhash) },
                          contents: .init(titles, count: nil, isWhole: false))
        }
    }

    // MARK: Picker

    /// A collection's first few titles. They're in the order its line-up
    /// starts with, so what stands for it here still does once it's opened.
    func look(_ source: LiveSource, auth: LiveServer.Auth?) async throws -> LiveCandidate.Look {
        // Three posters are shown. A few more titles are asked for in case
        // some have none, and to name what's in a small collection.
        let page = try await page(of: source, offset: 0, limit: 6, snapshot: nil, auth: auth)
        let posters = page.items.compactMap { row in row.posterUrl.map { LiveCandidate.Artwork(url: $0, thumbhash: row.posterThumbhash) } }
        let listing = await listing(rows: page.items, auth: auth)
        // Several episodes of one series are one title here, and then the
        // server's count says nothing about how many titles there are.
        let isOneEach = listing.titles.count == page.items.count
        return .init(posters: Array(posters.prefix(3)), contents: .init(
            listing.titles, episodes: listing.episodes, count: isOneEach ? page.total : nil, isWhole: page.hasMore != true))
    }

    func seriesPage(query text: String, offset: Int, snapshot: String?, auth: LiveServer.Auth?) async throws -> LiveServer.CandidatePage {
        var query = [
            "source": "query", "type": "series", "offset": String(offset), "limit": text.isEmpty ? "60" : "30",
            "include_total": "false",
        ]
        if text.isEmpty {
            query["sort"] = "title"
            query["order"] = "asc"
        } else {
            query["q"] = text
        }
        if let snapshot { query["snapshot"] = snapshot }
        let page = try await gate.run { [api, query] in
            try await api.catalog(query: query, as: LiveTitlePage.self, expectedAuth: auth)
        }
        let isNative = Self.provider(auth).usesNativeUser
        let candidates = page.items.filter { $0.type == "series" }.map { row in
            LiveCandidate(source: .series(id: row.contentId), name: row.title ?? "",
                          posters: row.posterUrl.map { [.init(url: $0, thumbhash: row.posterThumbhash)] } ?? [], count: row.episodeCount,
                          contents: row.liveTitle(isNative: isNative).map(LiveCandidate.Contents.init(series:)))
        }
        return .init(candidates: candidates, nextOffset: offset + page.items.count, snapshot: snapshot ?? page.snapshot,
                     hasMore: page.hasMore == true && !page.items.isEmpty)
    }

    func playlists(auth: LiveServer.Auth?) async throws -> [LiveCandidate] {
        guard Self.provider(auth).supportsPlaylists else { return [] }
        let playlists = try await gate.run { [api] in try await api.playlists(expectedAuth: auth) }
        guard let current = await signIn(), let auth, current.isSameSignIn(as: auth) else { throw HTTPError.requestIdentityChanged }
        return playlists.map(LiveCandidate.init(playlist:))
    }
}

// MARK: - Into Live's own types

extension LiveTitlePage.Row {
    /// Emby and Jellyfin send the file's own length. Silo's list has whole
    /// minutes from the title's metadata, and an exact length only while the
    /// title is part-watched, which would move the timetable as it came and
    /// went.
    private func seconds(isNative: Bool) -> Double? {
        LiveTitle.usableSeconds(isNative ? durationSeconds : runtime.map { $0 * 60 })
    }

    func liveTitle(isNative: Bool) -> LiveTitle? {
        guard let kind = LiveTitle.Kind(rawValue: type.lowercased()) else { return nil }
        return LiveTitle(
            id: contentId, kind: kind, title: title ?? "", year: year, overview: overview, genres: genres ?? [],
            seconds: kind == .movie ? seconds(isNative: isNative) : nil, isWatched: userState?.played ?? false,
            posterURL: posterUrl, posterThumbhash: posterThumbhash,
            backdropURL: backdropUrl, backdropThumbhash: backdropThumbhash, logoURL: logoUrl
        )
    }

    /// An episode listed by itself, with its series. The list gives an
    /// episode its series' poster, background and logo.
    func liveEpisode(isNative: Bool) -> (series: LiveTitle, episode: LiveEpisode)? {
        guard type.lowercased() == "episode", let seriesId, !seriesId.isEmpty else { return nil }
        let series = LiveTitle(
            id: seriesId, kind: .series, title: seriesTitle ?? title ?? "", genres: genres ?? [],
            posterURL: posterUrl, posterThumbhash: posterThumbhash,
            backdropURL: backdropUrl, backdropThumbhash: backdropThumbhash, logoURL: logoUrl
        )
        let episode = LiveEpisode(
            id: contentId, seriesID: seriesId, season: seasonNumber ?? 0, number: episodeNumber ?? 0, title: title ?? "",
            overview: overview, seconds: seconds(isNative: isNative), isWatched: userState?.played ?? false,
            stillURL: stillUrl, stillThumbhash: stillThumbhash
        )
        return (series, episode)
    }
}

extension LiveTitle {
    var listedArtwork: LiveServer.Artwork { .init(poster: posterURL, backdrop: backdropURL) }

    init?(_ item: BrowseItem) {
        guard let kind = Kind(rawValue: item.type.lowercased()) else { return nil }
        self.init(
            id: item.contentId, kind: kind, title: item.title, year: item.year, overview: item.overview, genres: item.genres ?? [],
            seconds: kind == .movie ? Self.usableSeconds(item.runtime.map { Double($0) * 60 }) : nil,
            isWatched: item.userState?.played ?? false,
            posterURL: item.posterUrl, posterThumbhash: item.posterThumbhash,
            backdropURL: item.backdropUrl, backdropThumbhash: item.backdropThumbhash
        )
    }

    init(_ detail: ItemDetail) {
        let kind: Kind = detail.type.lowercased() == "series" ? .series : .movie
        let runtime = detail.runtime.map { Double($0) * 60 }
        self.init(
            id: detail.contentId, kind: kind, title: detail.title, year: detail.year, overview: detail.overview,
            genres: detail.genres ?? [],
            seconds: kind == .movie ? Self.usableSeconds(runtime) ?? Self.usableSeconds(detail.versions?.first?.duration) : nil,
            isWatched: detail.userData?.played ?? false,
            posterURL: detail.posterUrl, posterThumbhash: detail.posterThumbhash,
            backdropURL: detail.backdropUrl, backdropThumbhash: detail.backdropThumbhash, logoURL: detail.logoUrl
        )
    }
}

extension LiveSeasonMark {
    init(_ season: Season) {
        self.init(number: season.seasonNumber, episodeCount: season.episodeCount, played: season.userData?.played ?? false,
                  watchedCount: season.userData?.watchedCount, readAt: Date())
    }
}

extension LiveCandidate {
    init(playlist: LibraryCollection) {
        self.init(source: .collection(id: playlist.id, kind: .playlist, libraryID: 0), name: playlist.name, count: playlist.itemCount)
    }

    init(_ collection: HomeCollection) {
        self.init(
            source: .collection(id: collection.collection.id, kind: collection.collection.kind, libraryID: collection.libraryID),
            name: collection.collection.name, count: collection.collection.itemCount
        )
    }
}
