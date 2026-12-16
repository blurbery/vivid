import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Library's History and Playlists: what the Emby and Jellyfin adapters ask
/// their servers for and how they answer, how an episode reads in a poster
/// grid, and which sub-tabs each server offers.
final class WatchHistoryPlaylistsTests: XCTestCase {
    private var session: URLSession?
    private let jellyfinUser = "11111111111111111111111111111111"

    override func tearDown() {
        session?.invalidateAndCancel()
        session = nil
        HistoryPlaylistsRequestStub.handler = nil
        super.tearDown()
    }

    // MARK: - Emby playlists

    func testEmbyListsOnlyVideoPlaylistsAsCollectionCards() async throws {
        let sent = SentRequests()
        let adapter = embyAdapter { request in
            sent.record(request)
            return (200, ["Items": [
                ["Id": "101", "Name": "Weekend Films", "Type": "Playlist", "MediaType": "Video",
                 "ChildCount": 3, "ImageTags": ["Primary": "poster-tag"]],
                ["Id": "102", "Name": "Road Trip Songs", "Type": "Playlist", "MediaType": "Audio", "ChildCount": 40],
                ["Id": "103", "Name": "Mixed", "Type": "Playlist"],
                ["Id": "104", "Name": "Not a playlist", "Type": "BoxSet", "MediaType": "Video"],
            ], "TotalRecordCount": 4])
        }

        let raw = try await adapter.route(method: "GET", path: "/api/v1/playlists", query: [:], body: nil)
        let playlists = try Self.decode(LibraryCollectionsWireResponse.self, raw).collections

        let request = try XCTUnwrap(sent.only)
        XCTAssertEqual(request.path, "/emby/Users/user-1/Items")
        XCTAssertEqual(request.query["IncludeItemTypes"], "Playlist")
        XCTAssertEqual(request.query["Recursive"], "true")
        XCTAssertEqual(request.query["Fields"], "ChildCount")
        XCTAssertEqual(request.query["SortBy"], "SortName")

        XCTAssertEqual(playlists.map(\.id), ["101", "103"], "Audio playlists and other items are left out")
        let films = try XCTUnwrap(playlists.first)
        XCTAssertEqual(films.name, "Weekend Films")
        XCTAssertEqual(films.kind, .playlist)
        XCTAssertEqual(films.collectionType, "playlist")
        XCTAssertEqual(films.itemCount, 3)
        let poster = try XCTUnwrap(films.posterUrl.flatMap(URLComponents.init(string:)))
        XCTAssertEqual(poster.path, "/emby/Items/101/Images/Primary")
        XCTAssertEqual(poster.queryItems?.first { $0.name == "tag" }?.value, "poster-tag")
        XCTAssertNil(playlists.last?.posterUrl, "A playlist without an image has no poster")
    }

    func testEmbyPlaylistItemsKeepTheirOrderAndShowSeriesPosters() async throws {
        let sent = SentRequests()
        let adapter = embyAdapter { request in
            sent.record(request)
            return (200, ["Items": [
                ["Id": "201", "Name": "Heat", "Type": "Movie", "ProductionYear": 1995, "ImageTags": ["Primary": "movie-tag"]],
                ["Id": "202", "Name": "Pilot", "Type": "Episode", "SeriesId": "300", "SeriesName": "Northern Line",
                 "SeriesPrimaryImageTag": "series-tag", "ParentIndexNumber": 1, "IndexNumber": 2,
                 "ImageTags": ["Primary": "still-tag"]],
            ], "TotalRecordCount": 70])
        }

        let raw = try await adapter.route(
            method: "GET", path: "/api/v1/playlists/101/items", query: ["offset": "60", "limit": "60"], body: nil
        )
        let page = try Self.decode(CatalogResponse.self, raw)

        let request = try XCTUnwrap(sent.only)
        XCTAssertEqual(request.path, "/emby/Playlists/101/Items")
        XCTAssertEqual(request.query["UserId"], "user-1")
        XCTAssertEqual(request.query["StartIndex"], "60")
        XCTAssertEqual(request.query["Limit"], "60")
        XCTAssertEqual(request.query["Fields"], EmbyAdapter.browseFields)
        XCTAssertNil(request.query["SortBy"], "No sort, so the playlist's own order stays")
        XCTAssertNil(request.query["Recursive"])

        XCTAssertEqual(page.items.map(\.contentId), ["201", "202"])
        XCTAssertEqual(page.hasMore, true, "60 + 2 of 70 has more to come")
        let movie = try XCTUnwrap(page.items.first)
        XCTAssertEqual(URLComponents(string: movie.posterUrl ?? "")?.path, "/emby/Items/201/Images/Primary")
        let episode = try XCTUnwrap(page.items.last)
        let poster = try XCTUnwrap(URLComponents(string: episode.posterUrl ?? ""))
        XCTAssertEqual(poster.path, "/emby/Items/300/Images/Primary", "An episode shows its series' poster, not its still")
        XCTAssertEqual(poster.queryItems?.first { $0.name == "tag" }?.value, "series-tag")
        XCTAssertEqual(episode.seriesTitle, "Northern Line")
        XCTAssertEqual(episode.seasonNumber, 1)
        XCTAssertEqual(episode.episodeNumber, 2)
    }

    func testEmbyRejectsAPlaylistIDThatCannotGoInAPath() async {
        let adapter = embyAdapter { _ in (200, ["Items": []]) }
        do {
            _ = try await adapter.route(method: "GET", path: "/api/v1/playlists/a.b/items", query: [:], body: nil)
            XCTFail("An unsafe ID must not reach the server")
        } catch {}
    }

    // MARK: - Emby history

    func testEmbyHistoryAsksForPlayedTitlesNewestFirst() async throws {
        let sent = SentRequests()
        let adapter = embyAdapter { request in
            sent.record(request)
            return (200, ["Items": [
                ["Id": "202", "Name": "Pilot", "Type": "Episode", "SeriesId": "300", "SeriesName": "Northern Line",
                 "ParentIndexNumber": 1, "IndexNumber": 2, "ImageTags": ["Primary": "still-tag"]],
            ], "TotalRecordCount": 1])
        }
        let cases: [(String?, String)] = [(nil, "Movie,Episode"), ("movie", "Movie"), ("series", "Episode"), ("episode", "Episode")]
        for (type, expected) in cases {
            var input = ["source": "history", "offset": "0", "limit": "100"]
            input["type"] = type
            // Through Vivid's History route, as the app asks.
            input.removeValue(forKey: "source")
            let page = try Self.decode(CatalogResponse.self,
                                       try await adapter.route(method: "GET", path: VividAPI.nativeHistoryPath, query: input, body: nil))
            let request = try XCTUnwrap(sent.take().first)
            XCTAssertEqual(request.path, "/emby/Users/user-1/Items")
            XCTAssertEqual(request.query["IncludeItemTypes"], expected, "type=\(type ?? "none")")
            XCTAssertEqual(request.query["Filters"], "IsPlayed")
            XCTAssertEqual(request.query["SortBy"], "DatePlayed")
            XCTAssertEqual(request.query["SortOrder"], "Descending")
            XCTAssertEqual(request.query["Recursive"], "true")
            XCTAssertEqual(request.query["Limit"], "100")
            XCTAssertEqual(URLComponents(string: page.items.first?.posterUrl ?? "")?.path, "/emby/Items/300/Images/Primary")
        }

        // Vivid's own History route keeps each episode's series and numbers.
        let page = try Self.decode(CatalogResponse.self, try await adapter.route(
            method: "GET", path: VividAPI.nativeHistoryPath, query: ["offset": "0", "limit": "100", "type": "series"], body: nil))
        XCTAssertEqual(sent.take().first?.query["IncludeItemTypes"], "Episode")
        let episode = try XCTUnwrap(page.items.first)
        XCTAssertEqual(episode.seriesTitle, "Northern Line")
        XCTAssertEqual(episode.seasonNumber, 1)
        XCTAssertEqual(episode.episodeNumber, 2)
    }

    // MARK: - Jellyfin playlists

    func testJellyfinListsOnlyVideoPlaylistsAsCollectionCards() async throws {
        let sent = SentRequests()
        let video = "44444444444444444444444444444444"
        let audio = "55555555555555555555555555555555"
        let mixed = "66666666666666666666666666666666"
        let adapter = jellyfinAdapter { request in
            sent.record(request)
            return (200, ["Items": [
                ["Id": video, "Name": "Weekend Films", "Type": "Playlist", "MediaType": "Video",
                 "ChildCount": 5, "ImageTags": ["Primary": "poster-tag"]],
                ["Id": audio, "Name": "Road Trip Songs", "Type": "Playlist", "MediaType": "Audio"],
                ["Id": mixed, "Name": "Mixed", "Type": "Playlist", "MediaType": "Unknown", "RecursiveItemCount": 2],
            ], "TotalRecordCount": 3])
        }

        let raw = try await adapter.route(method: "GET", path: "/api/v1/playlists", query: [:], body: nil)
        let playlists = try Self.decode(LibraryCollectionsWireResponse.self, raw).collections

        let request = try XCTUnwrap(sent.only)
        XCTAssertEqual(request.path, "/jellyfin/Items")
        XCTAssertEqual(request.query["UserId"], jellyfinUser)
        XCTAssertEqual(request.query["IncludeItemTypes"], "Playlist")
        XCTAssertEqual(request.query["Recursive"], "true")

        XCTAssertEqual(playlists.map(\.id), [video], "Audio and mixed playlists are left out")
        XCTAssertEqual(playlists.map(\.kind), [.playlist])
        XCTAssertEqual(playlists.map(\.itemCount), [5])
        let poster = try XCTUnwrap(playlists.first?.posterUrl.flatMap(URLComponents.init(string:)))
        XCTAssertEqual(poster.path, "/jellyfin/Items/\(video)/Images/Primary")
        XCTAssertEqual(poster.queryItems?.first { $0.name == "tag" }?.value, "poster-tag")
    }

    func testJellyfinPlaylistItemsKeepTheirOrderAndShowSeriesPosters() async throws {
        let sent = SentRequests()
        let playlist = "44444444444444444444444444444444"
        let episodeID = "77777777777777777777777777777777"
        let series = "88888888888888888888888888888888"
        let adapter = jellyfinAdapter { request in
            sent.record(request)
            return (200, ["Items": [
                ["Id": episodeID, "Name": "Pilot", "Type": "Episode", "SeriesId": series, "SeriesName": "Northern Line",
                 "SeriesPrimaryImageTag": "series-tag", "ParentIndexNumber": 1, "IndexNumber": 2,
                 "ImageTags": ["Primary": "still-tag"]],
            ], "TotalRecordCount": 1])
        }

        let raw = try await adapter.route(
            method: "GET", path: "/api/v1/playlists/\(playlist)/items", query: ["offset": "0", "limit": "60"], body: nil
        )
        let page = try Self.decode(CatalogResponse.self, raw)

        let request = try XCTUnwrap(sent.only)
        XCTAssertEqual(request.path, "/jellyfin/Playlists/\(playlist)/Items")
        XCTAssertEqual(request.query["UserId"], jellyfinUser)
        XCTAssertEqual(request.query["StartIndex"], "0")
        XCTAssertEqual(request.query["Limit"], "60")
        XCTAssertEqual(request.query["Fields"], JellyfinAdapter.browseFields)
        XCTAssertNil(request.query["SortBy"], "No sort, so the playlist's own order stays")

        let episode = try XCTUnwrap(page.items.first)
        XCTAssertEqual(URLComponents(string: episode.posterUrl ?? "")?.path, "/jellyfin/Items/\(series)/Images/Primary")
        XCTAssertEqual(episode.seriesTitle, "Northern Line")
        XCTAssertEqual(page.hasMore, false)
    }

    // MARK: - Jellyfin history

    func testJellyfinHistoryAsksForPlayedTitlesNewestFirst() async throws {
        let sent = SentRequests()
        let adapter = jellyfinAdapter { request in
            sent.record(request)
            return (200, ["Items": [
                ["Id": "77777777777777777777777777777777", "Name": "Pilot", "Type": "Episode",
                 "SeriesId": "88888888888888888888888888888888", "SeriesName": "Northern Line",
                 "ParentIndexNumber": 1, "IndexNumber": 2],
            ], "TotalRecordCount": 1])
        }
        let cases: [(String?, String)] = [(nil, "Movie,Episode"), ("movie", "Movie"), ("series", "Episode"), ("episode", "Episode")]
        for (type, expected) in cases {
            var input = ["offset": "0", "limit": "100"]
            input["type"] = type
            // Vivid's own History route, which keeps each episode's series and numbers.
            let page = try Self.decode(CatalogResponse.self, try await adapter.route(
                method: "GET", path: VividAPI.nativeHistoryPath, query: input, body: nil))
            XCTAssertEqual(page.items.first?.seriesTitle, "Northern Line")
            XCTAssertEqual(page.items.first?.seasonNumber, 1)
            XCTAssertEqual(page.items.first?.episodeNumber, 2)
            let request = try XCTUnwrap(sent.take().first)
            XCTAssertEqual(request.path, "/jellyfin/Items")
            XCTAssertEqual(request.query["IncludeItemTypes"], expected, "type=\(type ?? "none")")
            XCTAssertEqual(request.query["Filters"], "IsPlayed")
            XCTAssertEqual(request.query["SortBy"], "DatePlayed")
            XCTAssertEqual(request.query["SortOrder"], "Descending")
            XCTAssertEqual(request.query["Recursive"], "true")
            XCTAssertEqual(request.query["UserId"], jellyfinUser)
        }
    }

    func testAPlaylistHoldingATitleTwiceShowsItOnce() throws {
        let first = try Self.decode(BrowseItem.self, ["contentId": "a", "type": "movie", "title": "Heat"])
        let second = try Self.decode(BrowseItem.self, ["contentId": "b", "type": "movie", "title": "Ronin"])
        let page = LibraryCollectionDetailView.withoutRepeats([first, second, first], after: [])
        XCTAssertEqual(page.map(\.contentId), ["a", "b"])
        let next = LibraryCollectionDetailView.withoutRepeats([second, try Self.decode(BrowseItem.self,
            ["contentId": "c", "type": "movie", "title": "Collateral"])], after: page)
        XCTAssertEqual(next.map(\.contentId), ["c"], "A repeat across a page boundary keeps its first place")
    }

    // MARK: - Poster grid episodes

    func testAnEpisodeReadsAsItsSeriesWithItsEpisodeLine() throws {
        let episode = try Self.decode(BrowseItem.self, [
            "contentId": "202", "type": "episode", "title": "Pilot", "year": 2024,
            "episodeContext": ["seriesTitle": "Northern Line", "seasonNumber": 1, "episodeNumber": 2],
        ])
        XCTAssertEqual(episode.posterTitle, "Northern Line")
        XCTAssertEqual(episode.posterCaption, "S1 E2 \u{00B7} Pilot")
        XCTAssertEqual(EpisodeCardCaption.accessibilityLabel(for: episode), "Season 1, Episode 2, Pilot")

        let sameName = try Self.decode(BrowseItem.self, [
            "contentId": "203", "type": "episode", "title": "Northern Line",
            "episodeContext": ["seriesTitle": "Northern Line", "seasonNumber": 0, "episodeNumber": 1],
        ])
        XCTAssertEqual(sameName.posterCaption, "S0 E1", "A title that repeats the series is left out")

        // Other catalogue answers carry the series and numbers at the top
        // level, as they always have; they aren't read, so those pages
        // decode exactly as before.
        let catalogue = try Self.decode(BrowseItem.self, [
            "contentId": "204", "type": "episode", "title": "Pilot",
            "seriesTitle": "Northern Line", "seasonNumber": 1, "episodeNumber": 2,
        ])
        XCTAssertNil(catalogue.episodeContext)

        let movie = try Self.decode(BrowseItem.self, ["contentId": "201", "type": "movie", "title": "Heat", "year": 1995])
        XCTAssertEqual(movie.posterTitle, "Heat")
        XCTAssertEqual(movie.posterCaption, "1995")
        XCTAssertNil(EpisodeCardCaption.statusCardLine(for: movie))
        XCTAssertNil(EpisodeCardCaption.accessibilityLabel(for: movie))
    }

    func testAnUnexpectedEpisodeNumberDoesNotDropTheTitle() throws {
        let item = try Self.decode(BrowseItem.self, [
            "contentId": "204", "type": "episode", "title": "Pilot", "seasonNumber": "one",
        ])
        XCTAssertNil(item.seasonNumber)
        XCTAssertEqual(item.posterTitle, "Pilot", "Without a series title the episode keeps its own")
    }

    // MARK: - Which tabs each server offers

    func testOnlyEmbyAndJellyfinHavePlaylists() {
        XCTAssertFalse(MediaServerProvider.silo.supportsPlaylists)
        XCTAssertTrue(MediaServerProvider.emby.supportsPlaylists)
        XCTAssertTrue(MediaServerProvider.jellyfin.supportsPlaylists)
    }

    func testHistoryOnlyFiltersByShow() {
        XCTAssertEqual(PersonalListFilter.Choices.history, [.show])
        var filter = PersonalListFilter()
        filter.show = .series
        filter.originalLanguage = "ja"
        filter.anime = .only
        filter.source = .mine
        let limited = filter.limited(to: .history)
        XCTAssertEqual(limited.show, .series)
        XCTAssertNil(limited.originalLanguage)
        XCTAssertEqual(limited.anime, .any)
        XCTAssertEqual(limited.source, .all)

        var query: [String: String] = [:]
        limited.apply(to: &query)
        XCTAssertEqual(query, ["type": "series"], "Show alone leaves History in the order it was watched")
    }

    func testAPlaylistDecodesAsAPlaylistCard() throws {
        let card = try Self.decode(LibraryCollection.self, ["id": "101", "title": "Weekend Films", "kind": "playlist"])
        XCTAssertEqual(card.kind, .playlist)
        XCTAssertEqual(LibraryCollectionKind.playlist.catalogSource, "playlist")
    }

    func testIPhoneAndIPadOfferPlaylistsOnlyOnEmbyAndJellyfin() {
        XCTAssertEqual(ForYouList.offered(for: .silo), [.watchlist, .favourites, .collections, .history])
        XCTAssertEqual(ForYouList.offered(for: .emby), [.watchlist, .favourites, .collections, .history, .playlists])
        XCTAssertEqual(ForYouList.offered(for: .jellyfin), ForYouList.offered(for: .emby))
        XCTAssertFalse(ForYouList.history.offersAlphabet, "History is in watched order, so it has no A–Z")
        XCTAssertTrue(ForYouList.playlists.offersAlphabet)
        XCTAssertEqual(ForYouList.history.filterChoices, .history)
        XCTAssertEqual(ForYouList.playlists.filterChoices, [])
        XCTAssertEqual(ForYouList.watchlist.filterChoices, .lists)
    }

    #if os(tvOS)
    func testAppleTVOffersPlaylistsOnlyOnEmbyAndJellyfin() {
        typealias Tab = TVMainTabView.ForYouTab
        XCTAssertEqual(Tab.offered(for: .silo), [.watchlist, .favourites, .collections, .history])
        XCTAssertEqual(Tab.offered(for: .emby), [.watchlist, .favourites, .collections, .history, .playlists])
        XCTAssertEqual(Tab.offered(for: .jellyfin), Tab.offered(for: .emby))
        XCTAssertFalse(Tab.history.offersAlphabet, "History is in watched order, so it has no A–Z")
        XCTAssertTrue(Tab.playlists.offersAlphabet)
        XCTAssertEqual(Tab.history.filterChoices, .history)
        XCTAssertEqual(Tab.playlists.filterChoices, [])
        XCTAssertEqual(Tab.history.source, "history")
        XCTAssertTrue(Tab.history.isCatalogueList)
        XCTAssertFalse(Tab.playlists.isCatalogueList)
    }
    #endif

    // MARK: - Helpers

    private static func decode<T: Decodable>(_ type: T.Type, _ value: Any) throws -> T {
        try HTTPClient.makeJSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: value))
    }

    private func stubbedSession(_ handler: @escaping (URLRequest) throws -> (Int, Any)) -> URLSession {
        HistoryPlaylistsRequestStub.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HistoryPlaylistsRequestStub.self]
        let session = URLSession(configuration: configuration)
        self.session = session
        return session
    }

    private func embyAdapter(_ handler: @escaping (URLRequest) throws -> (Int, Any)) -> EmbyAdapter {
        EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://media.example.test", token: nil, userID: "user-1", identity: nil,
            sessionOverride: stubbedSession(handler)
        ))
    }

    private func jellyfinAdapter(_ handler: @escaping (URLRequest) throws -> (Int, Any)) -> JellyfinAdapter {
        JellyfinAdapter(connection: JellyfinConnection(
            serverURL: "https://media.example.test/jellyfin", token: "test-token", userID: jellyfinUser,
            identity: nil, sessionOverride: stubbedSession(handler)
        ))
    }
}

/// The path and query of each request the stub answered.
private final class SentRequests: Sendable {
    struct Request: Sendable {
        let path: String
        let query: [String: String]
    }

    private let requests = Mutex<[Request]>([])

    func record(_ request: URLRequest) {
        let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
        let query = Dictionary((components?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { _, last in last }
        requests.withLock { $0.append(Request(path: components?.path ?? "", query: query)) }
    }

    /// The one request sent, or nil when there were none or several.
    var only: Request? {
        requests.withLock { $0.count == 1 ? $0[0] : nil }
    }

    func take() -> [Request] {
        requests.withLock { requests in
            defer { requests = [] }
            return requests
        }
    }
}

private final class HistoryPlaylistsRequestStub: URLProtocol {
    // Read and written only while `lock` is held. Not a `Mutex`, because the
    // handler is a test's closure returning `Any`, which isn't Sendable.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedHandler: ((URLRequest) throws -> (Int, Any))?
    static var handler: ((URLRequest) throws -> (Int, Any))? {
        get { lock.lock(); defer { lock.unlock() }; return storedHandler }
        set { lock.lock(); defer { lock.unlock() }; storedHandler = newValue }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        // A request still in flight after its test's tearDown cleared the
        // handler fails on its own instead of asserting into the next test.
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
            return
        }
        do {
            let (status, body) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            let data = try JSONSerialization.data(withJSONObject: body)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}
