import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// What Live reads from each kind of server. Silo's go through the app's own
/// client. Emby's and Jellyfin's are answered by their adapters, which need
/// no live sign-in, and turned into Live's titles as the reader does.
final class LiveLibraryReaderTests: XCTestCase {
    // MARK: Silo

    /// Older servers cut a page to 100 whatever was asked for.
    func testSiloCollectionsAreReadToTheEnd() async throws {
        let (reader, auth) = try await silo { url in
            guard url.path == "/api/v2/catalog" else { return nil }
            let query = Self.query(url), offset = Int(query["seek"] ?? "0") ?? 0
            let items = (offset..<min(offset + 100, 230)).map { index in
                #"{"content_id":"m\#(index)","type":"\#(index == 5 ? "audiobook" : "movie")","title":"Film \#(index)","runtime":95,"logo_url":"/l/\#(index).png","duration_seconds":5000,"position_seconds":10,"user_state":{"played":\#(index == 1),"is_favorite":false,"in_watchlist":false}}"#
            }
            return #"{"items":[\#(items.joined(separator: ","))],"page":{"has_more":\#(offset + 100 < 230)},"window_cursor":"w"}"#
        }
        let listing = try await reader.listing(.collection(id: "c1", kind: .regular, libraryID: 3), auth: auth)
        XCTAssertEqual(listing.titles.count, 229, "An audiobook isn't a title Live plays")
        XCTAssertEqual(listing.titles[1].isWatched, true)
        XCTAssertEqual(listing.titles[0].seconds, 95 * 60, "Not the length a part-watched title reports, which comes and goes")
        XCTAssertEqual(listing.titles[0].logoURL, "http://live-reader-test.invalid/l/0.png")
        let pages = LiveReaderStub.urls("/api/v2/catalog").map(Self.query)
        XCTAssertEqual(pages.map { $0["limit"] }, ["200", "200", "200"])
        XCTAssertTrue(pages.allSatisfy { $0["source"] == "library_collection" && $0["collection_id"] == "c1" })
        _ = try await reader.listing(.collection(id: "mine", kind: .userCollections, libraryID: 0), auth: auth)
        XCTAssertEqual(LiveReaderStub.urls("/api/v2/catalog").last.map(Self.query)?["source"], "user_collection")
    }

    /// A list has a card's artwork, so iPhone and iPad read the title's own
    /// page for the larger. Apple TV's lists have it already.
    func testSilosFullArtworkComesFromTheTitlesPage() async throws {
        let (reader, auth) = try await silo { url in
            guard url.path == "/api/v2/catalog/items/m1" else { return nil }
            return #"{"content_id":"m1","type":"movie","title":"Film","poster_url":"/p/w500.jpg","backdrop_url":"/b/w1920.jpg"}"#
        }
        let host = "http://live-reader-test.invalid"
        let title = LiveTitle(id: "m1", kind: .movie, title: "Film", posterURL: host + "/p/w300.jpg", backdropURL: host + "/b/w300.jpg")
        let artwork = try await reader.artwork(of: title, auth: auth)
        #if os(tvOS)
        XCTAssertEqual(artwork, title.listedArtwork)
        #else
        XCTAssertEqual(artwork, .init(poster: host + "/p/w500.jpg", backdrop: host + "/b/w1920.jpg"))
        #endif
    }

    /// The picker's look at a collection is one small page.
    func testALookAtACollectionIsOneRequest() async throws {
        let (reader, auth) = try await silo { url in
            guard url.path == "/api/v2/catalog" else { return nil }
            let isSmall = Self.query(url)["collection_id"] == "small"
            let items = (0..<(isSmall ? 2 : 6)).map { #"{"content_id":"m\#($0)","type":"movie","title":"Film \#($0)","runtime":90,"poster_url":"/p/\#($0).jpg","backdrop_url":"/b/\#($0).jpg"}"# }
            return #"{"items":[\#(items.joined(separator: ","))],"page":{"has_more":\#(!isSmall)}}"#
        }
        let large = try await reader.look(.collection(id: "large", kind: .regular, libraryID: 1), auth: auth)
        XCTAssertEqual(large.posters.count, 3)
        XCTAssertEqual(large.contents?.lead?.backdropURL, "http://live-reader-test.invalid/b/0.jpg")
        XCTAssertNil(large.contents?.count)
        XCTAssertNil(large.contents?.seconds)
        let small = try await reader.look(.collection(id: "small", kind: .regular, libraryID: 1), auth: auth)
        XCTAssertEqual(small.contents?.count, 2)
        XCTAssertEqual(small.contents?.seconds, 2 * 90 * 60)
        XCTAssertEqual(LiveReaderStub.urls("/api/v2/catalog").count, 2)
    }

    func testSiloSeriesAreReadBySeasonAndOnlyChangedOnesAgain() async throws {
        let counts = Mutex([1: 2, 2: 3])
        let (reader, auth) = try await silo { url in
            let counts = counts.withLock { $0 }
            if url.path == "/api/v2/catalog/series/s1/seasons" {
                let seasons = [(0, 1)] + counts.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
                return #"{"items":[\#(seasons.map { #"{"content_id":"sn\#($0.0)","season_number":\#($0.0),"episode_count":\#($0.1),"user_data":{"played":false,"watched_count":0}}"# }.joined(separator: ","))]}"#
            }
            guard let season = Int(url.pathComponents.dropLast().last ?? ""), let count = counts[season] else { return nil }
            return #"{"items":[\#((1...count).map { #"{"content_id":"e\#(season)-\#($0)","season_number":\#(season),"episode_number":\#($0),"title":"T","runtime":45,"air_date":"2020-01-01"}"# }.joined(separator: ","))]}"#
        }
        let first = try await reader.episodes(of: "s1", previous: nil, auth: auth)
        XCTAssertEqual(first.episodes.map(\.id), ["e1-1", "e1-2", "e2-1", "e2-2", "e2-3"], "In order, without the specials")
        XCTAssertEqual(first.episodes[0].seconds, 2700)
        XCTAssertEqual(LiveReaderStub.urls("/api/v2/catalog/series/s1/seasons/0/episodes").count, 0)

        LiveReaderStub.clear()
        counts.withLock { $0[2] = 4 }
        let second = try await reader.episodes(of: "s1", previous: first, auth: auth)
        XCTAssertEqual(second.episodes.count, 6)
        XCTAssertEqual(LiveReaderStub.urls("/api/v2/catalog/series/s1/seasons/1/episodes").count, 0, "Nothing changed in season 1")
        XCTAssertEqual(LiveReaderStub.urls("/api/v2/catalog/series/s1/seasons/2/episodes").count, 1)
    }

    /// One marked unwatched and another watched leave the season's counts as
    /// they were, so a part-watched season is always read.
    func testAPartWatchedSeasonIsReadAgain() async throws {
        let watched = Mutex(1)
        let (reader, auth) = try await silo { url in
            func data(_ played: Bool, _ count: Int?) -> String {
                #""user_data":{"played":\#(played),"is_favorite":false\#(count.map { ",\"watched_count\":\($0)" } ?? "")}"#
            }
            if url.path.hasSuffix("/seasons") {
                return #"{"items":[{"content_id":"a","season_number":1,"episode_count":2,\#(data(false, 1))},{"content_id":"b","season_number":2,"episode_count":2,\#(data(true, 2))},{"content_id":"c","season_number":3,"episode_count":2,\#(data(false, 0))}]}"#
            }
            guard let season = Int(url.pathComponents.dropLast().last ?? "") else { return nil }
            let items = [1, 2].map { number in
                #"{"content_id":"e\#(season)-\#(number)","season_number":\#(season),"episode_number":\#(number),"title":"T","runtime":45,"air_date":"2020-01-01",\#(data(season == 2 || season == 1 && number == watched.withLock { $0 }, nil))}"#
            }
            return #"{"items":[\#(items.joined(separator: ","))]}"#
        }
        let first = try await reader.episodes(of: "s1", previous: nil, auth: auth)
        XCTAssertEqual(first.episodes.filter(\.isWatched).map(\.id), ["e1-1", "e2-1", "e2-2"])
        LiveReaderStub.clear()
        watched.withLock { $0 = 2 }
        let second = try await reader.episodes(of: "s1", previous: first, auth: auth)
        XCTAssertEqual(second.episodes.filter(\.isWatched).map(\.id), ["e1-2", "e2-1", "e2-2"])
        XCTAssertEqual(LiveReaderStub.urls("/episodes").count, 1, "All or none watched can't hide anything")
        // Even those are read again in time, as names and pictures change.
        var old = second
        for index in old.seasons.indices { old.seasons[index].readAt = Date(timeIntervalSinceNow: -LiveSeasonMark.lifetime - 1) }
        LiveReaderStub.clear()
        _ = try await reader.episodes(of: "s1", previous: old, auth: auth)
        XCTAssertEqual(LiveReaderStub.urls("/episodes").count, 3)
    }

    func testAFailedSeasonFailsTheSeriesAndAMissingSeriesIsEmpty() async throws {
        let (reader, auth) = try await silo { url in
            url.path.hasSuffix("/seasons") && url.path.contains("s1")
                ? #"{"items":[{"content_id":"a","season_number":1,"episode_count":1},{"content_id":"b","season_number":2,"episode_count":1}]}"#
                : url.path.hasSuffix("1/episodes") ? #"{"items":[]}"# : url.path.contains("s1") ? "500" : nil
        }
        do {
            _ = try await reader.episodes(of: "s1", previous: nil, auth: auth)
            XCTFail("Half a series was taken for all of it")
        } catch {
            XCTAssertFalse(LiveLibraryReader.isGone(error))
        }
        let gone = try await reader.episodes(of: "s2", previous: nil, auth: auth)
        XCTAssertEqual(gone.episodes, [])
    }

    /// Requests stay with the account they began under.
    func testARequestAfterAProfileSwitchIsRefused() async throws {
        let (reader, auth) = try await silo { _ in #"{"items":[],"page":{"has_more":false}}"# }
        await tokens?.setProfileId("profile-b")
        do {
            _ = try await reader.listing(.collection(id: "c1", kind: .regular, libraryID: 1), auth: auth)
            XCTFail("It answered for another profile")
        } catch {
            XCTAssertEqual(LiveReaderStub.urls("/api/v2/catalog").count, 0)
        }
        // Nor does what was typed for one profile go out for another.
        do {
            _ = try await reader.people(matching: "somebody", auth: auth)
            XCTFail("It searched for another profile")
        } catch {
            XCTAssertEqual(LiveReaderStub.urls("/people").count, 0)
        }
    }

    /// Four at a time, for everything Live reads.
    func testNoMoreThanFourRequestsAtOnce() async throws {
        let running = Mutex((now: 0, most: 0))
        let gate = RequestGate(limit: 4)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<30 {
                group.addTask {
                    try? await gate.run {
                        running.withLock {
                            $0.now += 1
                            $0.most = max($0.most, $0.now)
                        }
                        try await Task.sleep(for: .milliseconds(5))
                        running.withLock { $0.now -= 1 }
                    }
                }
            }
        }
        XCTAssertEqual(running.withLock { $0.most }, 4)
    }

    /// The picker gives a list four seconds. One still waiting for its turn
    /// has to let go then, without its place being lost to anyone else.
    func testARequestWaitingItsTurnCanBeCancelled() async throws {
        let gate = RequestGate(limit: 1), started = expectation(description: "The slow one has the only slot")
        let slow = Task {
            try? await gate.run {
                started.fulfill()
                try await Task.sleep(for: .seconds(2))
            }
        }
        await fulfillment(of: [started], timeout: 2)
        let begun = ContinuousClock.now
        let waiting = Task { try await gate.run { true } }
        let patient = Task { try await gate.run { true } }
        try await Task.sleep(for: .milliseconds(50))
        waiting.cancel()
        let result = await waiting.result
        XCTAssertThrowsError(try result.get())
        XCTAssertLessThan(ContinuousClock.now - begun, .seconds(1))
        slow.cancel()
        let ran = try await patient.value
        XCTAssertTrue(ran, "The next in line still has its turn")
        let after = try await gate.run { true }
        XCTAssertTrue(after)
    }

    // MARK: Emby and Jellyfin

    func testEmbyAndJellyfinReadAWholeSeriesInOneRequest() async throws {
        for provider in [MediaServerProvider.emby, .jellyfin] {
            let client = try await adapter(provider)
            LiveReaderStub.serve { url in url.path.hasSuffix("/Shows/S1/Episodes") ? Self.seriesReply : nil }
            // As the app asks for it, and as the dictionary route answers.
            let answer = try await client.value.answer(
                method: "GET", path: "/api/v1/catalog/series/S1/episodes", query: [:], body: nil, expecting: EpisodesResponse.self)
            guard case .typed(let value) = answer else { return XCTFail("\(provider) has no direct answer") }
            let typed = try XCTUnwrap(value as? EpisodesResponse)
            let json = try await client.value.route(method: "GET", path: "/api/v1/catalog/series/S1/episodes", query: [:], body: nil)
            let decoded = try HTTPClient.makeJSONDecoder().decode(EpisodesResponse.self, from: JSONSerialization.data(withJSONObject: json))
            for response in [typed, decoded] {
                let episodes = LiveLibraryReader.live(response.episodes, seriesID: "S1", isNative: true)
                XCTAssertEqual(episodes.map(\.id), ["e1", "e2"], "\(provider): no special, and none without a file or still to air")
                XCTAssertEqual(episodes[0].seconds, 2605, "\(provider): the file's own length")
                XCTAssertEqual(episodes.map(\.isWatched), [true, false])
            }
            let asked = try XCTUnwrap(LiveReaderStub.urls("/Shows/S1/Episodes").first.map(Self.query))
            XCTAssertNil(asked["Season"])
            XCTAssertEqual(asked["IsMissing"], "false")
            XCTAssertTrue(asked["Fields"]?.contains("MediaSources") == true, "Without its files an episode reads as missing")
            XCTAssertFalse(asked["Fields"]?.contains("MediaStreams") == true)
        }
    }

    func testEmbyAndJellyfinPagesKeepWhatLiveNeeds() async throws {
        for provider in [MediaServerProvider.emby, .jellyfin] {
            let client = try await adapter(provider)
            LiveReaderStub.serve { url in
                url.path.hasSuffix("/System/Info/Public") || url.path.hasSuffix("/System/Info") ? #"{"Version":"4.9.1.0"}"# : Self.listReply
            }
            for path in ["/api/v1/catalog", "/api/v1/playlists/P1/items"] {
                let query = path.hasSuffix("catalog") ? ["source": "library_collection", "collection_id": "C1", "limit": "200"] : ["limit": "200"]
                let json = try await client.value.route(method: "GET", path: path, query: query, body: nil)
                let page = try HTTPClient.makeJSONDecoder().decode(LiveTitlePage.self, from: JSONSerialization.data(withJSONObject: json))
                XCTAssertEqual(page.hasMore, false)
                let film = try XCTUnwrap(page.items[0].liveTitle(isNative: true))
                XCTAssertEqual(film.seconds, 6005, "\(provider): to the second")
                XCTAssertNotNil(film.logoURL)
                XCTAssertNotNil(film.backdropURL)
                let (series, episode) = try XCTUnwrap(page.items[1].liveEpisode(isNative: true))
                XCTAssertEqual([series.id, series.title, episode.id, episode.seriesID], ["S9", "Show", "E9", "S9"])
                XCTAssertEqual([episode.season, episode.number], [2, 3])
            }
        }
    }

    // MARK: People

    func testLeadsOfSeveralFilmsComeFirst() {
        func member(_ id: Int, photo: Bool = true) -> CastMember {
            CastMember(name: "P\(id)", character: nil, order: nil, personId: String(id), tmdbId: nil, tvdbId: nil, imdbId: nil,
                       photoUrl: photo ? "p\(id)" : nil, photoThumbhash: nil)
        }
        func pick(_ id: String, isOwn: Bool = false) -> LiveTaste.Pick {
            .init(title: LiveTitle(id: id, kind: .movie, title: id), isOwn: isOwn)
        }
        let films = [(pick("a"), [member(1), member(2)]), (pick("b"), [member(3), member(2)]), (pick("c"), [member(4)])]
        let leads = LiveTaste.leads(of: films, limit: 3)
        XCTAssertEqual(leads.map(\.id), [2, 1, 3])
        XCTAssertEqual(leads.map { $0.titles.map(\.id) }, [["a", "b"], ["a"], ["b"]], "And which films they're in")
        // The viewer's own title comes before any well-known one, and nobody
        // without a photo is offered.
        let mine = films + [(pick("d", isOwn: true), [member(5, photo: false), member(6), member(7)])]
        XCTAssertEqual(LiveTaste.leads(of: mine).map(\.id), [6, 7, 2, 1, 3, 4])
    }

    // MARK: The viewer's own titles

    /// One request for each of three lists. An episode or a season stands for
    /// its series, and a play that was taken back counts for nothing.
    func testSilosHistoryAndListsNameTheViewersTitles() async throws {
        let (reader, auth) = try await silo { url in
            // The lists are read through the catalogue, as the app's own are.
            switch Self.query(url)["source"] ?? url.path {
            case "/api/v2/history":
                #"{"items":[{"content_id":"s1","type":"series","title":"Severance","poster_url":"/p/s1.jpg","user_state":{"played":false,"watched_count":3},"watch":{"watched_at":"2026-12-01T00:00:00Z"}},{"content_id":"m1","type":"movie","title":"Dune","user_state":{"played":true}},{"content_id":"s1","type":"series","title":"Severance"},{"content_id":"s2","type":"series","title":"Taken Back","user_state":{"played":false,"watched_count":0}}],"page":{"has_more":false}}"#
            case "favorites":
                #"{"items":[{"content_id":"m2","type":"movie","title":"Sinners"},{"content_id":"e1","type":"episode","title":"Pilot","series_id":"s3","series_title":"The Penguin"}],"page":{"has_more":false}}"#
            default: nil
            }
        }
        let own = try await reader.own(auth: auth)
        XCTAssertEqual(own.watched.map(\.id), ["s1", "m1"])
        XCTAssertEqual(own.watched[0].posterURL, "http://live-reader-test.invalid/p/s1.jpg")
        XCTAssertEqual(own.favourites.map(\.title), ["Sinners", "The Penguin"])
        XCTAssertEqual(own.watchlist, [], "A list that fails is only missing")
        XCTAssertEqual(LiveReaderStub.urls("/history").count, 1)
        XCTAssertEqual(Set(LiveReaderStub.urls("/api/v2/catalog").compactMap { Self.query($0)["source"] }), ["favorites", "watchlist"])
        XCTAssertEqual(LiveReaderStub.urls("/api/v2/catalog").count, 2)
        XCTAssertEqual(LiveReaderStub.urls("/history").first.map(Self.query)?["limit"], "100")
    }

    func testEmbyAndJellyfinHistoryNamesTheSeries() async throws {
        for provider in [MediaServerProvider.emby, .jellyfin] {
            let client = try await adapter(provider)
            LiveReaderStub.serve { _ in Self.listReply }
            let json = try await client.value.route(method: "GET", path: "/api/v1/history", query: ["limit": "100", "offset": "0"], body: nil)
            let page = try HTTPClient.makeJSONDecoder().decode(LiveTitlePage.self, from: JSONSerialization.data(withJSONObject: json))
            let titles = page.items.compactMap { $0.ownTitle(isNative: true) }
            XCTAssertEqual(titles.map(\.id), ["M1", "S9"])
            XCTAssertEqual(titles[1].title, "Show")
            XCTAssertTrue(titles[1].posterURL?.contains("/Items/S9/Images/Primary") == true, "\(provider): the series' poster, not the episode's still")
            let asked = try XCTUnwrap(LiveReaderStub.urls("/Items").first.map(Self.query))
            XCTAssertEqual([asked["Filters"], asked["SortBy"], asked["SortOrder"], asked["Limit"]], ["IsPlayed", "DatePlayed", "Descending", "100"])
            XCTAssertEqual(asked["IncludeItemTypes"], "Movie,Episode")
        }
    }

    /// Casts already on the device aren't asked for, and one title that fails
    /// isn't missed.
    func testOnlyMissingCastsAreRead() async throws {
        let (reader, auth) = try await silo { url in
            url.path == "/api/v2/catalog/items/b"
                ? #"{"content_id":"b","type":"movie","title":"b","cast":[{"name":"Read","person_id":"2","photo_url":"/x.jpg"}]}"# : nil
        }
        let picks = ["a", "b", "c"].map { LiveTaste.Pick(title: LiveTitle(id: $0, kind: .movie, title: $0), isOwn: false) }
        let known = CastMember(name: "Known", character: nil, order: nil, personId: "1", tmdbId: nil, tvdbId: nil, imdbId: nil,
                               photoUrl: "p", photoThumbhash: nil)
        let people = try await reader.leads(of: picks, casts: ["a": [known]], auth: auth)
        XCTAssertEqual(people.map(\.name), ["Known", "Read"])
        XCTAssertEqual(people[0].contents?.lead?.id, "a")
        XCTAssertNil(people[0].contents?.count, "More may be in the library")
        XCTAssertEqual(LiveReaderStub.urls("/items/a").count, 0)
        do {
            _ = try await reader.leads(of: [picks[2]], casts: [:], auth: auth)
            XCTFail("Nothing could be read")
        } catch {}
    }

    // MARK: Stand-ins

    private var tokens: TokenStore?

    private func silo(_ answer: @escaping LiveReaderStub.Answer) async throws -> (LiveLibraryReader, LiveServer.Auth) {
        let store = try await signIn("server-a", url: "http://live-reader-test.invalid")
        tokens = store
        LiveReaderStub.serve(answer)
        let api = VividAPI(http: HTTPClient(apiDiscovery: SiloAPIDiscovery(), session: Self.session, tokenStore: store), tokenStore: store)
        let captured = await store.captureOrdinaryRequestAuth()
        let auth = try XCTUnwrap(captured)
        return (LiveLibraryReader(api: api, gate: RequestGate(limit: 4), signIn: { auth }), auth)
    }

    private struct Client: @unchecked Sendable { let value: any MediaServerClient }

    private func adapter(_ provider: MediaServerProvider) async throws -> Client {
        let store = try await signIn(provider.rawValue + ":live-reader", url: "https://media.example.test")
        let captured = await store.captureOrdinaryRequestAuth()
        let auth = try XCTUnwrap(captured)
        let check = NativeSignInCheck(tokenStore: store, savedServer: { _ in nil }, saveIdentity: { _, _ in },
                                      sessionExpired: { _ in }, serverUnconfirmed: { _ in })
        if provider == .emby {
            return Client(value: EmbyAdapter(connection: EmbyConnection(
                serverURL: auth.account.serverURL, token: auth.accessToken, userID: "user-1", identity: auth,
                sessionOverride: Self.session, signInCheck: check)))
        }
        return Client(value: JellyfinAdapter(connection: JellyfinConnection(
            serverURL: auth.account.serverURL, token: auth.accessToken, userID: "user-1", identity: auth,
            sessionOverride: Self.session, signInCheck: check)))
    }

    private func signIn(_ server: String, url: String) async throws -> TokenStore {
        let name = "LiveLibraryReaderTests." + UUID().uuidString
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        let store = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil), defaults: SharedDefaults(suite: suite, standard: suite))
        await store.switchActiveServer(serverId: server)
        await store.setServerUrl(url)
        if server == "server-a" { await store.setProfileId("profile-a") }
        await store.saveTokens(accessToken: "fake", refreshToken: "", nativeUserID: server == "server-a" ? nil : "user-1")
        addTeardownBlock {
            await store.deleteTokens(for: server)
            UserDefaults().removePersistentDomain(forName: name)
        }
        return store
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LiveReaderStub.self]
        return URLSession(configuration: configuration)
    }()

    private static func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }) { _, last in last }
    }

    private static let seriesReply = #"""
    {"TotalRecordCount": 5, "Items": [
      {"Id": "sp", "Name": "Special", "Type": "Episode", "SeriesId": "S1", "ParentIndexNumber": 0, "IndexNumber": 1, "RunTimeTicks": 26050000000,
       "PremiereDate": "2020-01-01T00:00:00Z", "MediaSources": [{"Id": "m0", "Container": "mkv", "RunTimeTicks": 26050000000}]},
      {"Id": "e1", "Name": "One", "Type": "Episode", "SeriesId": "S1", "ParentIndexNumber": 1, "IndexNumber": 1, "RunTimeTicks": 26050000000,
       "PremiereDate": "2020-01-01T00:00:00Z", "UserData": {"Played": true, "IsFavorite": false, "PlaybackPositionTicks": 0},
       "MediaSources": [{"Id": "m1", "Container": "mkv", "RunTimeTicks": 26050000000}]},
      {"Id": "e2", "Name": "Two", "Type": "Episode", "SeriesId": "S1", "ParentIndexNumber": 2, "IndexNumber": 1, "RunTimeTicks": 26050000000,
       "PremiereDate": "2021-01-01T00:00:00Z", "UserData": {"Played": false, "IsFavorite": false, "PlaybackPositionTicks": 0},
       "MediaSources": [{"Id": "m2", "Container": "mkv", "RunTimeTicks": 26050000000}]},
      {"Id": "e3", "Name": "No File", "Type": "Episode", "SeriesId": "S1", "ParentIndexNumber": 2, "IndexNumber": 2, "RunTimeTicks": 26050000000,
       "PremiereDate": "2021-01-08T00:00:00Z", "MediaSources": []},
      {"Id": "e4", "Name": "Later", "Type": "Episode", "SeriesId": "S1", "ParentIndexNumber": 2, "IndexNumber": 3, "RunTimeTicks": 26050000000,
       "PremiereDate": "2099-01-01T00:00:00Z", "MediaSources": [{"Id": "m4", "Container": "mkv", "RunTimeTicks": 26050000000}]}]}
    """#

    private static let listReply = #"""
    {"TotalRecordCount": 2, "Items": [
      {"Id": "M1", "Name": "Film", "Type": "Movie", "RunTimeTicks": 60050000000, "ProductionYear": 2020, "Overview": "A film.",
       "ImageTags": {"Primary": "p", "Logo": "l"}, "BackdropImageTags": ["b"], "UserData": {"Played": false, "IsFavorite": false, "PlaybackPositionTicks": 0}},
      {"Id": "E9", "Name": "Third", "Type": "Episode", "SeriesId": "S9", "SeriesName": "Show", "ParentIndexNumber": 2, "IndexNumber": 3,
       "RunTimeTicks": 26050000000, "ImageTags": {"Primary": "s"}, "UserData": {"Played": false, "IsFavorite": false, "PlaybackPositionTicks": 0}}]}
    """#
}

/// Answers each request by its address. Nil answers 404, and "500" fails.
private final class LiveReaderStub: URLProtocol {
    typealias Answer = @Sendable (URL) -> String?

    private struct State {
        var answer: Answer?
        var log: [URL] = []
    }

    private static let state = Mutex(State())

    static func serve(_ answer: @escaping Answer) { state.withLock { $0 = State(answer: answer) } }
    static func clear() { state.withLock { $0.log = [] } }
    static func urls(_ ending: String) -> [URL] { state.withLock { $0.log }.filter { $0.path.hasSuffix(ending) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let answer = Self.state.withLock { state in
            state.log.append(url)
            return state.answer
        }
        let body = url.path == "/api/v2/system/info" ? #"{"api_major":2}"# : answer?(url)
        let status = body == nil ? 404 : body == "500" ? 500 : 200
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
