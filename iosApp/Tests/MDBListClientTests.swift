import XCTest
@testable import Vivid

final class MDBListClientTests: XCTestCase {
    func testMDBListShortcutRequiresSameListsAndBaselineAndExpires() throws {
        typealias Check = MDBListSyncStore.WatchlistCheck
        let old = try JSONDecoder().decode(MDBListSyncStore.Checkpoint.self,
            from: Data(#"{"userID":1,"acknowledged":[],"exportedContentIDs":[]}"#.utf8))
        XCTAssertNil(old.watchlistCheck)
        let item = try XCTUnwrap(MDBListWatchlistItem(type: "movie", title: "A", tmdb: "1", imdb: nil))
        let inputs = Check.Inputs(local: ["a"], remote: [item], removed: [], baseline: [:])
        let now = Date()
        let check = Check(digest: try Check.fingerprint(inputs), checkedAt: now)
        XCTAssertTrue(try check.covers(inputs, now: now.addingTimeInterval(600)))
        XCTAssertFalse(try check.covers(inputs, now: now.addingTimeInterval(Check.recheckInterval)))
        XCTAssertFalse(try check.covers(.init(local: [], remote: [item], removed: [], baseline: [:]), now: now))
        XCTAssertFalse(try check.covers(.init(local: ["a"], remote: [], removed: [], baseline: [:]), now: now))
        XCTAssertFalse(try check.covers(.init(local: ["a"], remote: [item], removed: [],
            baseline: ["a": .init(item: item, local: true, remote: true)]), now: now))
    }

    func testSubtitleDownloadCacheReusesDataAndBoundsStorage() {
        var cache = OpenSubtitleDownloadCache(byteLimit: 6, countLimit: 2)
        cache.insert(Data([1, 2, 3]), for: 1)
        cache.insert(Data([4, 5, 6]), for: 2)
        XCTAssertEqual(cache.value(for: 1), Data([1, 2, 3]))
        cache.insert(Data([7, 8, 9]), for: 3)
        XCTAssertNil(cache.value(for: 2))
        XCTAssertEqual(cache.entries.count, 2)
        cache.insert(Data([0]), for: 1)
        XCTAssertEqual(cache.entries.count, 2)
        XCTAssertEqual(cache.value(for: 1), Data([0]))
        cache.insert(Data(repeating: 1, count: 7), for: 4)
        XCTAssertNil(cache.value(for: 4))
        cache = OpenSubtitleDownloadCache(byteLimit: 6, countLimit: 2)
        XCTAssertNil(cache.value(for: 1))
    }

    func testMDBListProgressOnlyShowsKnownTotalsAndClampsCounts() {
        XCTAssertNil(MDBListSyncProgress(step: 2, label: "Movies").fraction)
        XCTAssertEqual(MDBListSyncProgress(step: 2, label: "Movies", completed: 5, total: 20).fraction, 0.25)
        XCTAssertEqual(MDBListSyncProgress(step: 2, label: "Episodes", completed: 25, total: 20).fraction, 1)
        XCTAssertEqual(MDBListSyncProgress(step: 1, label: "Watchlist", completed: 0, total: 0).fraction, 1)
        XCTAssertEqual(MDBListSyncProgress(step: 2, label: "Movies", completed: 5, total: 20).description, "Step 2 of 2 · Movies · 5 of 20")
    }

    func testOpenSubtitlesConnectionUsesDocumentedLanguagesResponse() {
        runAsync {
            let stub = MDBListTestTransport()
            stub.handler = { request in
                XCTAssertEqual(request.url?.path, "/api/v1/infos/languages")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Api-Key"), "test-key")
                return (200, #"{"data":[{"language_code":"en","language_name":"English"},{"language_code":"pt-br","language_name":"Portuguese (Brazilian)"}]}"#)
            }
            MDBListStubProtocol.transport = stub
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [MDBListStubProtocol.self]
            try await OpenSubtitlesClient(configuration: configuration).validate(key: "test-key")
            XCTAssertEqual(stub.requests.count, 1)
        }
    }

    func testOpenSubtitlesConnectionRejectsMalformedAndUnauthorisedResponses() {
        runAsync {
            for (status, body) in [(200, #"{"data":{"output_formats":["srt"]}}"#),
                                   (200, #"{"data":[]}"#), (200, #"{"data":[{"language_code":"en"}]}"#),
                                   (401, #"{"message":"Invalid API key"}"#)] {
                let stub = MDBListTestTransport()
                stub.handler = { _ in (status, body) }
                MDBListStubProtocol.transport = stub
                let configuration = URLSessionConfiguration.ephemeral
                configuration.protocolClasses = [MDBListStubProtocol.self]
                do {
                    try await OpenSubtitlesClient(configuration: configuration).validate(key: "test-key")
                    XCTFail("Expected validation failure")
                } catch let error as OpenSubtitlesError {
                    if status == 401 { guard case .credentials = error else { XCTFail("Wrong error"); continue } }
                    else { guard case .response = error else { XCTFail("Wrong error"); continue } }
                }
                XCTAssertEqual(stub.requests.count, 1)
            }
        }
    }

    func testOpenSubtitlesSearchPreservesHTTPFailureCodeWithoutResponseDetails() {
        runAsync {
            for status in [400, 422, 500, 503] {
                let stub = MDBListTestTransport()
                stub.handler = { _ in (status, #"{"message":"private-response-detail"}"#) }
                MDBListStubProtocol.transport = stub
                let configuration = URLSessionConfiguration.ephemeral
                configuration.protocolClasses = [MDBListStubProtocol.self]
                do {
                    _ = try await OpenSubtitlesClient(configuration: configuration).search(
                        OpenSubtitleQuery(title: "Series", type: "episode", season: 1, episode: 2), language: "en", key: "test-key")
                    XCTFail("Expected HTTP failure")
                } catch let error as OpenSubtitlesError {
                    guard case .httpStatus(let actual) = error else { XCTFail("Lost status code"); continue }
                    XCTAssertEqual(actual, status)
                    XCTAssertFalse(error.localizedDescription.contains("private-response-detail"))
                    XCTAssertFalse(error.localizedDescription.contains("test-key"))
                }
            }
        }
    }

    func testUnconfiguredOpenSubtitlesSearchDoesNotSendARequest() {
        runAsync {
            let stub = MDBListTestTransport()
            stub.handler = { _ in XCTFail("Must not send a request"); return (500, "{}") }
            MDBListStubProtocol.transport = stub
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [MDBListStubProtocol.self]
            do {
                _ = try await OpenSubtitlesClient(configuration: configuration).search(
                    OpenSubtitleQuery(title: "Movie", type: "movie", season: nil, episode: nil), language: "en", key: " ")
                XCTFail("Expected missing configuration")
            } catch let error as OpenSubtitlesError {
                guard case .notConfigured = error else { XCTFail("Wrong error"); return }
            }
            XCTAssertTrue(stub.requests.isEmpty)
        }
    }

    func testOpenSubtitlesCanonicalSearchRedirectKeepsKeyOnExactHTTPSAPIEndpoint() throws {
        var original = URLRequest(url: URL(string: "https://api.opensubtitles.com/api/v1/subtitles?query=Moana")!)
        original.setValue("test-key", forHTTPHeaderField: "Api-Key")
        let canonical = URLRequest(url: URL(string: "https://api.opensubtitles.com/api/v1/subtitles?query=moana")!)
        let redirected = try XCTUnwrap(OpenSubtitlesClient.canonicalSearchRedirect(original: original, proposed: canonical))
        XCTAssertEqual(redirected.value(forHTTPHeaderField: "Api-Key"), "test-key")
        for destination in ["http://api.opensubtitles.com/api/v1/subtitles", "https://evil.test/api/v1/subtitles",
                            "https://api.opensubtitles.com:8443/api/v1/subtitles", "https://api.opensubtitles.com/api/v1/download",
                            "https://user:pass@api.opensubtitles.com/api/v1/subtitles"] {
            XCTAssertNil(OpenSubtitlesClient.canonicalSearchRedirect(original: original, proposed: URLRequest(url: URL(string: destination)!)))
        }
        original.httpMethod = "POST"
        XCTAssertNil(OpenSubtitlesClient.canonicalSearchRedirect(original: original, proposed: canonical))
    }

    /// Every code sent is one from `GET /api/v1/infos/languages`, which has
    /// Chinese and Portuguese only by region.
    func testOpenSubtitlesSearchAsksForLanguagesItLists() {
        let query = OpenSubtitleQuery(title: "Film", type: "movie", season: nil, episode: nil)
        for (code, sent) in [
            ("zh", "zh-cn"), ("zh-hans", "zh-cn"), ("zh-hans-hk", "zh-cn"), ("zh-hant", "zh-tw"), ("zh-hant-hk", "zh-tw"),
            ("zh-hk", "zh-tw"), ("zh-cn", "zh-cn"), ("zh-tw", "zh-tw"), ("zh-ca", "zh-ca"), ("ze", "ze"),
            ("pt", "pt-br,pt-pt"), ("pt-br", "pt-br"), ("pt-pt", "pt-pt"),
            ("en", "en"), ("az-az", "az-az"), ("en,pt", "en,pt-br,pt-pt"), ("zh-cn,zh-tw", "zh-cn,zh-tw"),
        ] {
            XCTAssertEqual(query.parameters(language: code)["languages"], sent, code)
        }
    }

    func testOpenSubtitlesUsesCanonicalSearchTextForMoana() {
        let query = OpenSubtitleQuery(title: "  Moana  ", type: "movie", season: nil, episode: nil)
        XCTAssertEqual(query.parameters(language: "en")["query"], "moana")
    }

    func testOpenSubtitlesEpisodeSearchKeepsSeasonAndEpisode() {
        let query = OpenSubtitleQuery(title: "Series", type: "episode", season: 2, episode: 3).parameters(language: "en")
        XCTAssertEqual(query["type"], "episode")
        XCTAssertEqual(query["season_number"], "2")
        XCTAssertEqual(query["episode_number"], "3")
        XCTAssertNil(OpenSubtitleQuery(title: "Film", type: "movie", season: 2, episode: 3).parameters(language: "en")["episode_number"])
    }

    func testOpenSubtitlesOnlyDownloadsHTTPSFromProviderHosts() {
        for url in ["https://dl.opensubtitles.com/file.srt", "https://dl.opensubtitles.org/file.srt"] {
            XCTAssertTrue(OpenSubtitlesClient.isDownloadURL(URL(string: url)!))
        }
        for url in ["http://dl.opensubtitles.com/file", "https://opensubtitles.com.evil.test/file", "https://evilopensubtitles.com/file", "https://user:pass@opensubtitles.com/file", "file:///tmp/file", "https://opensubtitles.com:8080/file"] {
            XCTAssertFalse(OpenSubtitlesClient.isDownloadURL(URL(string: url)!))
        }
    }

    func testOpenSubtitlesRejectsErrorPagesAndInvalidFiles() {
        XCTAssertTrue(OpenSubtitlesClient.isSubtitle(Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8)))
        for text in ["", "<html>error --> error</html>", "unreadable", "\0 --> invalid"] {
            XCTAssertFalse(OpenSubtitlesClient.isSubtitle(Data(text.utf8)))
        }
    }

    func testOpenSubtitlesParsesFilesAndDeduplicatesIDs() throws {
        let file: [String: Any] = ["file_id": 12, "file_name": "Film.srt"]
        let result = try OpenSubtitlesClient.parseResults(["data": [["attributes": ["language": "en", "hearing_impaired": true, "files": [file, file]]]]])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.id, 12)
        XCTAssertEqual(result.first?.name, "Film.srt")
        XCTAssertEqual(result.first?.hearingImpaired, true)
        XCTAssertThrowsError(try OpenSubtitlesClient.parseResults(["error": "invalid"]))
    }

    func testOpenSubtitlesDownloadNeverSendsAPIKeyToFileHost() {
        runAsync {
            let stub = MDBListTestTransport()
            stub.handler = { request in
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                if request.url?.host == "api.opensubtitles.com" {
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Api-Key"), "test-key")
                    XCTAssertEqual(request.url?.path, "/api/v1/download")
                    XCTAssertEqual(request.httpMethod, "POST")
                    return (200, #"{"link":"https://dl.opensubtitles.com/file.srt"}"#)
                }
                XCTAssertNil(request.value(forHTTPHeaderField: "Api-Key"))
                return (200, "1\n00:00:01,000 --> 00:00:02,000\nHello\n")
            }
            MDBListStubProtocol.transport = stub
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [MDBListStubProtocol.self]
            let result = OpenSubtitleResult(id: 12, name: "Film", language: "en", hearingImpaired: false)
            let data = try await OpenSubtitlesClient(configuration: configuration).download(result, key: "test-key")
            XCTAssertTrue(OpenSubtitlesClient.isSubtitle(data))
            XCTAssertEqual(stub.requests.count, 2)
        }
    }

    func testEmptyHistoryWithoutPaginationRemainsAValidConnectedAccount() {
        runAsync {
            let stub = MDBListTestTransport()
            stub.handler = { request in
                if request.url?.path == "/user" { return (200, #"{"user_id":123}"#) }
                return (200, #"{"movies":[],"episodes":[]}"#)
            }
            MDBListStubProtocol.transport = stub
            let client = self.client()
            let userID = try await client.validate(key: "test-key")
            let history = try await client.history(key: "test-key")
            XCTAssertEqual(userID, 123)
            XCTAssertTrue(history.isEmpty)
            XCTAssertEqual(stub.requests.count, 3)
        }
    }

    func testBareEmptyHistoryAndWatchlistArraysAreValid() {
        runAsync {
            let stub = MDBListTestTransport()
            stub.handler = { _ in (200, "[]") }
            MDBListStubProtocol.transport = stub
            let history = try await self.client().history(key: "test-key")
            let watchlist = try await self.client().watchlist(key: "test-key")
            XCTAssertTrue(history.isEmpty)
            XCTAssertTrue(watchlist.isEmpty)
        }
    }

    func testEmptyHistoryWithZeroTotalAndOmittedBuckets() throws {
        let page: [String: Any] = ["pagination": ["total": 0]]
        XCTAssertTrue(try MDBListClient.parseHistory(page, type: "episode").isEmpty)
        XCTAssertNil(try MDBListClient.historyNextCursor(page, itemCount: 0))
        XCTAssertThrowsError(try MDBListClient.parseHistory(["episodes": NSNull()], type: "episode"))
        XCTAssertThrowsError(try MDBListClient.parseHistory([:], type: "movie"))
        XCTAssertThrowsError(try MDBListClient.historyNextCursor(["pagination": ["total": 10, "offset": 0]], itemCount: 0))
        XCTAssertThrowsError(try MDBListClient.historyNextCursor(["_vividHasMore": true], itemCount: 0))
        XCTAssertThrowsError(try MDBListClient.historyNextCursor([:], itemCount: 1000))
    }

    func testWatchlistIncompletePagesCannotBecomeRemovalSnapshots() throws {
        XCTAssertThrowsError(try MDBListClient.watchlistNextCursor(["pagination": 42], itemCount: 1))
        XCTAssertThrowsError(try MDBListClient.watchlistNextCursor(["next_cursor": 42], itemCount: 1))
        XCTAssertThrowsError(try MDBListClient.watchlistNextCursor(["next_cursor": "", "_vividHasMore": true], itemCount: 1))
        XCTAssertThrowsError(try MDBListClient.watchlistNextCursor([:], itemCount: 1000))
        XCTAssertNil(try MDBListClient.watchlistNextCursor([:], itemCount: 12))
        XCTAssertEqual(try MDBListClient.watchlistNextCursor(["pagination": ["next_cursor": "page2"]], itemCount: 1000), "page2")
    }

    func testWatchlistFirstSyncMergesWithoutDeletingEitherList() {
        for local in [false, true] {
            for remote in [false, true] {
                XCTAssertEqual(MDBListWatchlistPolicy.desired(local: local, remote: remote,
                    previousLocal: nil, previousRemote: nil), local || remote)
            }
        }
    }

    func testWatchlistRemovalsPropagateFromEitherSideAndDoNotReappear() {
        XCTAssertFalse(MDBListWatchlistPolicy.desired(local: false, remote: true, previousLocal: true, previousRemote: true))
        XCTAssertFalse(MDBListWatchlistPolicy.desired(local: true, remote: false, previousLocal: true, previousRemote: true))
        XCTAssertFalse(MDBListWatchlistPolicy.desired(local: false, remote: false, previousLocal: false, previousRemote: false))
        XCTAssertTrue(MDBListWatchlistPolicy.desired(local: true, remote: false, previousLocal: false, previousRemote: false))
        XCTAssertTrue(MDBListWatchlistPolicy.desired(local: false, remote: true, previousLocal: false, previousRemote: false))
    }

    func testWatchlistReplyMissingMostConfirmedTitlesIsReadAgain() throws {
        let forty = try (1...40).map { try XCTUnwrap(MDBListWatchlistItem(type: "movie", title: "", tmdb: String($0), imdb: "tt\($0)")) }
        XCTAssertTrue(MDBListRemovalCheck.isSuspicious(confirmed: forty, remote: []))
        XCTAssertTrue(MDBListRemovalCheck.isSuspicious(confirmed: Array(forty.prefix(1)), remote: []))
        XCTAssertTrue(MDBListRemovalCheck.isSuspicious(confirmed: forty, remote: Array(forty.prefix(29))))
        XCTAssertFalse(MDBListRemovalCheck.isSuspicious(confirmed: forty, remote: Array(forty.prefix(30))))
        let shows = try (1...30).map { try XCTUnwrap(MDBListWatchlistItem(type: "show", title: "", tmdb: String($0), imdb: nil)) }
        XCTAssertTrue(MDBListRemovalCheck.isSuspicious(confirmed: shows + forty.prefix(10), remote: shows), "Each type is judged alone")
        XCTAssertFalse(MDBListRemovalCheck.isSuspicious(confirmed: [], remote: []), "Nothing confirmed, nothing missing")
        // One shared ID is enough for a title to count as still listed.
        let imdbOnly = try (1...40).map { try XCTUnwrap(MDBListWatchlistItem(type: "movie", title: "", tmdb: nil, imdb: "tt\($0)")) }
        XCTAssertFalse(MDBListRemovalCheck.isSuspicious(confirmed: forty, remote: imdbOnly))
    }

    func testWatchlistInterruptedSyncReplaysTheSameRemoval() {
        XCTAssertFalse(MDBListWatchlistPolicy.desired(local: false, remote: false, previousLocal: true, previousRemote: true))
        XCTAssertTrue(MDBListWatchlistPolicy.desired(local: true, remote: true, previousLocal: nil, previousRemote: nil))
    }

    func testWatchlistMatchingRequiresSameMediaTypeAndConsistentExternalIDs() throws {
        let movie = try XCTUnwrap(MDBListWatchlistItem(type: "movie", title: "Same title", tmdb: "123", imdb: "tt123"))
        let show = try XCTUnwrap(MDBListWatchlistItem(type: "show", title: "Same title", tmdb: "123", imdb: "tt123"))
        let conflict = try XCTUnwrap(MDBListWatchlistItem(type: "movie", title: "Same title", tmdb: "123", imdb: "tt456"))
        XCTAssertFalse(movie.matches(show))
        XCTAssertFalse(movie.matches(conflict))
        XCTAssertTrue(movie.matches(MDBListWatchlistItem(type: "movie", title: "Localised title", tmdb: nil, imdb: "tt123")!))
        XCTAssertNil(MDBListWatchlistItem(type: "episode", title: "Episode", tmdb: "123", imdb: nil))
        XCTAssertNil(MDBListWatchlistItem(type: "show", title: "Show", tmdb: "0", imdb: "invalid"))
    }

    /// Sync looks titles up by ID rather than comparing every pair, so the
    /// index has to give the answers those comparisons gave.
    func testWatchlistIndexFindsWhatComparingEveryTitleFinds() throws {
        func item(_ type: String, _ tmdb: String?, _ imdb: String?) throws -> MDBListWatchlistItem {
            try XCTUnwrap(MDBListWatchlistItem(type: type, title: "T", tmdb: tmdb, imdb: imdb))
        }
        let both = try item("movie", "1", "tt1"), tmdbOnly = try item("movie", " 01 ", nil)
        let imdbOnly = try item("movie", "bad", "tt1"), conflict = try item("movie", "1", "tt2")
        let show = try item("show", "1", "tt1")
        var index = MDBListWatchlistIndex([both, tmdbOnly, imdbOnly, conflict, show])
        // A title sharing both IDs is listed once and is one match, not two.
        XCTAssertEqual(index.sharingID(with: both), [both, tmdbOnly, imdbOnly, conflict])
        XCTAssertTrue(index.hasOnlyOneMatch(for: show))
        XCTAssertTrue(MDBListWatchlistIndex([both]).hasOnlyOneMatch(for: both))
        XCTAssertFalse(index.hasOnlyOneMatch(for: both))
        // A copy counts again, and a conflicting title isn't a match.
        index.insert(show)
        XCTAssertFalse(index.hasOnlyOneMatch(for: show))
        XCTAssertFalse(MDBListWatchlistIndex([conflict]).hasMatch(for: both))
        XCTAssertFalse(index.hasMatch(for: try item("movie", "2", "tt3")))
        XCTAssertFalse(MDBListWatchlistIndex([]).hasMatch(for: both))
        // An older saved baseline may hold no IDs at all: it matches nothing, itself included.
        let bare = try JSONDecoder().decode(MDBListWatchlistItem.self, from: Data(#"{"type":"movie","title":"T"}"#.utf8))
        XCTAssertFalse(bare.matches(bare))
        XCTAssertTrue(MDBListWatchlistIndex([bare]).sharingID(with: bare).isEmpty)

        // Few enough IDs that shared, repeated and conflicting ones are common.
        var items: [MDBListWatchlistItem] = [bare]
        for type in ["movie", "show"] {
            for tmdb in [nil, "1", "2", "3", "0"] {
                for imdb in [nil, "tt1", "tt2", "tt3", "tt"] {
                    if let made = MDBListWatchlistItem(type: type, title: "T", tmdb: tmdb, imdb: imdb) { items.append(made) }
                }
            }
        }
        items += items.reversed()
        let all = MDBListWatchlistIndex(items)
        for item in items {
            XCTAssertEqual(all.sharingID(with: item), items.filter { !$0.keys.isDisjoint(with: item.keys) })
            XCTAssertEqual(all.hasMatch(for: item), items.contains { $0.matches(item) })
            XCTAssertEqual(all.hasOnlyOneMatch(for: item), items.filter { $0.matches(item) }.count == 1)
            XCTAssertEqual(MDBListWatchlistIndex([item]).hasOnlyOneMatch(for: item), item.matches(item))
        }
    }

    func testWatchlistParsesNestedAndLegacyIDs() throws {
        let movies = try MDBListClient.parseWatchlist(["movies": [["title": "Film", "id": 44, "ids": ["tmdb": 123, "imdb": "tt123"]]]], type: "movie")
        XCTAssertEqual(movies.first?.tmdb, "123")
        let shows = try MDBListClient.parseWatchlist(["shows": [["title": "Series", "id": 456, "imdb_id": "tt456"]]], type: "show")
        XCTAssertEqual(shows.first?.type, "show")
        XCTAssertEqual(shows.first?.tmdb, "456")
        XCTAssertThrowsError(try MDBListClient.parseWatchlist(["error": "unavailable"], type: "movie"))
        XCTAssertThrowsError(try MDBListClient.parseWatchlist(["movies": [["title": "No IDs"]]], type: "movie"))
    }

    func testWatchlistPaginationAndRepeatedCursorProtection() {
        runAsync {
            let stub = MDBListTestTransport()
            stub.handler = { request in
                XCTAssertEqual(request.url?.path, "/watchlist/items")
                return (200, #"{"movies":[{"id":123,"title":"Film"}],"pagination":{"next_cursor":"same"}}"#)
            }
            MDBListStubProtocol.transport = stub
            do { _ = try await self.client().watchlist(key: "test-key"); XCTFail("Expected repeated cursor failure") }
            catch { XCTAssertTrue(error is MDBListFailure) }
            XCTAssertEqual(stub.requests.count, 2)
        }
    }

    func testWatchlistAddAndRemoveUseSeparateRoutesWithoutHistoryWrites() {
        runAsync {
            let stub = MDBListTestTransport()
            stub.handler = { request in
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertTrue(["/watchlist/items/add", "/watchlist/items/remove"].contains(request.url!.path))
                return (200, #"{"added":1,"existing":0,"not_found":0}"#)
            }
            MDBListStubProtocol.transport = stub
            let item = MDBListWatchlistItem(type: "show", title: "Series", tmdb: "123", imdb: nil)!
            try await self.client().setWatchlist(item, present: true, key: "test-key")
            try await self.client().setWatchlist(item, present: false, key: "test-key")
            XCTAssertEqual(stub.requests.map { $0.url!.path }, ["/watchlist/items/add", "/watchlist/items/remove"])
        }
    }

    func testImportOnlyAllowsKnownUnwatchedZeroProgress() {
        XCTAssertTrue(MDBListImportPolicy.isEligible(played: false, inProgress: false, position: 0, locallyStarted: false))
        XCTAssertFalse(MDBListImportPolicy.isEligible(played: true, inProgress: false, position: 0, locallyStarted: false))
        XCTAssertFalse(MDBListImportPolicy.isEligible(played: nil, inProgress: false, position: 0, locallyStarted: false))
        XCTAssertFalse(MDBListImportPolicy.isEligible(played: false, inProgress: false, position: nil, locallyStarted: false))
    }

    func testImportPreservesWatchesRewatchesAndPlaybackBeforeFirstReport() {
        for played in [false, true] {
            for position in [0.1, 60, 1800] {
                XCTAssertFalse(MDBListImportPolicy.isEligible(played: played, inProgress: false, position: position, locallyStarted: false))
            }
        }
        XCTAssertFalse(MDBListImportPolicy.isEligible(played: false, inProgress: true, position: 0, locallyStarted: false))
        XCTAssertFalse(MDBListImportPolicy.isEligible(played: false, inProgress: false, position: 0, locallyStarted: true))
        XCTAssertFalse(MDBListImportPolicy.isEligible(played: false, inProgress: false, position: .nan, locallyStarted: false))
        XCTAssertFalse(MDBListImportPolicy.isEligible(played: false, inProgress: false, position: -1, locallyStarted: false))
    }

    func testImportRejectsAmbiguousAndConflictingExternalIDs() {
        let tmdb = MDBListItemID(type: "movie", provider: "tmdb", value: "123")!
        let imdb = MDBListItemID(type: "movie", provider: "imdb", value: "tt12345")!
        let wrongIMDb = MDBListItemID(type: "movie", provider: "imdb", value: "tt54321")!
        XCTAssertTrue(MDBListImportPolicy.matches([tmdb, imdb], records: [[tmdb, imdb]]))
        XCTAssertTrue(MDBListImportPolicy.matches([tmdb, imdb], records: [[imdb]]))
        XCTAssertFalse(MDBListImportPolicy.matches([tmdb, imdb], records: [[tmdb, wrongIMDb]]))
        XCTAssertFalse(MDBListImportPolicy.matches([tmdb, imdb], records: [[tmdb, imdb], [tmdb, wrongIMDb]]))
        XCTAssertFalse(MDBListImportPolicy.matches([], records: [[tmdb]]))
    }

    func testImportDoesNotConfuseMoviesEpisodesOrSeriesIDs() {
        let movie = MDBListItemID(type: "movie", provider: "tmdb", value: "123")!
        let episode = MDBListItemID(type: "episode", provider: "tmdb", value: "123")!
        XCTAssertFalse(MDBListImportPolicy.matches([episode], records: [[movie]]))
        XCTAssertTrue(MDBListImportPolicy.matches([episode], records: [[episode], [episode]]))
    }

    func testEpisodeIDsNeverUseSeriesIMDb() throws {
        XCTAssertNil(MDBListItemID(type: "episode", provider: "imdb", value: "tt0903747"))
        XCTAssertNil(MDBListItemID(type: "show", provider: "tmdb", value: "1396"))
        XCTAssertNotEqual(MDBListItemID(type: "episode", provider: "tmdb", value: "123"),
                          MDBListItemID(type: "movie", provider: "tmdb", value: "123"))
    }

    func testRejectsMalformedIdentifiers() {
        for value in ["", "0", "-1", "nan", "12/34"] {
            XCTAssertNil(MDBListItemID(type: "movie", provider: "tmdb", value: value))
        }
        XCTAssertNil(MDBListItemID(type: "movie", provider: "imdb", value: "tt"))
        XCTAssertEqual(MDBListItemID(type: "movie", provider: "tmdb", value: "00123")?.value, "123")
    }

    func testReadsEpisodeOwnIDsInsteadOfParentIDs() throws {
        let page: [String: Any] = ["episodes": [["episode": [
            "ids": ["tmdb": 777, "tvdb": 888],
            "show": ["ids": ["tmdb": 123]], "season": 1, "number": 2
        ]]]]
        let item = try XCTUnwrap(MDBListClient.parseHistory(page, type: "episode").first)
        XCTAssertEqual(item.ids.count, 2)
        XCTAssertTrue(item.ids.contains(MDBListItemID(type: "episode", provider: "tmdb", value: "777")!))
        XCTAssertFalse(item.ids.contains(MDBListItemID(type: "episode", provider: "tmdb", value: "123")!))
    }

    func testMalformedSnapshotIsNotAnEmptyHistory() {
        XCTAssertThrowsError(try MDBListClient.parseHistory(["error": "unavailable"], type: "movie"))
        XCTAssertThrowsError(try MDBListClient.parseHistory(["movies": [["wrong": true]]], type: "movie"))
        XCTAssertNoThrow(try MDBListClient.parseHistory(["movies": []], type: "movie"))
    }

    func testCursorPaginationAndSeparateMediaTypes() {
        runAsync {
            let stub = MDBListTestTransport()
            stub.handler = { request in
                let q = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
                let type = q.first { $0.name == "mediatype" }?.value
                let cursor = q.first { $0.name == "cursor" }?.value
                if type == "episode" { return (200, #"{"episodes":[],"pagination":{"next_cursor":null}}"#) }
                if cursor == nil { return (200, #"{"movies":[{"movie":{"ids":{"tmdb":1}}}],"pagination":{"next_cursor":"next"}}"#) }
                return (200, #"{"movies":[{"movie":{"ids":{"tmdb":2}}}],"pagination":{"next_cursor":null}}"#)
            }
            MDBListStubProtocol.transport = stub
            let history = try await self.client().history(key: "test-key")
            XCTAssertEqual(history.count, 2)
            XCTAssertEqual(stub.requests.count, 3)
            XCTAssertTrue(stub.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
        }
    }

    func testMalformedCursorAbortsInsteadOfAcceptingPartialSnapshot() {
        runAsync {
            let stub = MDBListTestTransport()
            stub.handler = { _ in (200, #"{"movies":[],"pagination":{"next_cursor":123}}"#) }
            MDBListStubProtocol.transport = stub
            do { _ = try await self.client().history(key: "test-key"); XCTFail("Expected invalid cursor") }
            catch { XCTAssertTrue(error is MDBListFailure) }
            XCTAssertEqual(stub.requests.count, 1)
        }
    }

    func testRepeatedCursorAbortsInsteadOfDuplicatingHistory() {
        runAsync {
            let stub = MDBListTestTransport()
            stub.handler = { _ in (200, #"{"movies":[],"pagination":{"next_cursor":"same"}}"#) }
            MDBListStubProtocol.transport = stub
            do { _ = try await self.client().history(key: "test-key"); XCTFail("Expected pagination failure") }
            catch { XCTAssertTrue(error is MDBListFailure) }
            XCTAssertEqual(stub.requests.count, 2)
        }
    }

    func testUncertainWriteUsesTheSuppliedStableDateAndDoesNotRetry() {
        runAsync {
            let stub = MDBListTestTransport()
            stub.handler = { _ in (500, #"{"error":"unavailable"}"#) }
            MDBListStubProtocol.transport = stub
            do {
                try await self.client().add(MDBListItemID(type: "episode", provider: "tmdb", value: "777")!,
                                            watchedAt: "2026-09-11T00:00:00Z", key: "test-key")
                XCTFail("Expected server failure")
            } catch { XCTAssertTrue(error is MDBListFailure) }
            XCTAssertEqual(stub.requests.count, 1)
            let body = try XCTUnwrap(stub.bodies.first)
            let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            XCTAssertNil(json["shows"])
            let entry = (json["episodes"] as! [[String: Any]])[0]
            XCTAssertEqual(entry["watched_at"] as? String, "2026-09-11T00:00:00Z")
        }
    }

    func testHistoryBatchUploadsFiftyEpisodesInOneRequest() {
        runAsync {
            let stub = MDBListTestTransport()
            stub.handler = { _ in (200, #"{"updated":{"episodes":50},"not_found":{},"errors":[]}"#) }
            MDBListStubProtocol.transport = stub
            let items = (1...50).map { MDBListItemID(type: "episode", provider: "tmdb", value: String($0))! }
            let accepted = try await self.client().addBatch(items.map { ($0, "stable-date") }, key: "test-key")
            let body = try JSONSerialization.jsonObject(with: XCTUnwrap(stub.bodies.first)) as! [String: Any]
            let episodes = body["episodes"] as! [[String: Any]]
            XCTAssertEqual(episodes.count, 50)
            XCTAssertNil(body["shows"])
            XCTAssertEqual(episodes.last?["watched_at"] as? String, "stable-date")
            XCTAssertEqual(accepted, Set(items))
            XCTAssertEqual(stub.requests.count, 1)
        }
    }

    func testUnmatchedEpisodeDoesNotAbortBatchOrAcknowledgeUnconfirmedItems() {
        runAsync {
            let stub = MDBListTestTransport()
            stub.handler = { _ in
                (200, #"{"updated":{"episodes":1},"not_found":{"episodes":[{"ids":{"tmdb":43}}]},"errors":[],"plays":[{"type":"episode","ids":{"tmdb":44}}]}"#)
            }
            MDBListStubProtocol.transport = stub
            let missing = MDBListItemID(type: "episode", provider: "tmdb", value: "43")!
            let found = MDBListItemID(type: "episode", provider: "tmdb", value: "44")!
            let accepted = try await self.client().addBatch([(missing, "date"), (found, "date")], key: "test-key")
            XCTAssertEqual(accepted, [found])
        }
    }

    func testPartialHistoryBatchWithoutPlaysRemainsUnconfirmed() {
        runAsync {
            let stub = MDBListTestTransport()
            stub.handler = { _ in (200, #"{"updated":{"episodes":0},"not_found":{},"errors":[{"message":"unresolved"}]}"#) }
            MDBListStubProtocol.transport = stub
            let item = MDBListItemID(type: "episode", provider: "tmdb", value: "43")!
            let accepted = try await self.client().addBatch([(item, "date")], key: "test-key")
            XCTAssertTrue(accepted.isEmpty)
        }
    }

    func testNullOrEmptyHistoryCursorCannotHideAnUnprovenFullPage() throws {
        for cursor: Any in [NSNull(), ""] {
            XCTAssertThrowsError(try MDBListClient.historyNextCursor(["next_cursor": cursor], itemCount: 1000))
            XCTAssertNil(try MDBListClient.historyNextCursor(["next_cursor": cursor, "pagination": ["total": 1000, "offset": 0]], itemCount: 1000))
            XCTAssertNil(try MDBListClient.historyNextCursor(["next_cursor": cursor], itemCount: 3))
        }
    }

    func testDownloadedSubtitleAndSelectionSurviveSameItemReplacement() {
        var files = OpenSubtitleSessionFiles()
        XCTAssertTrue(files.prepare(contentID: "movie").isEmpty)
        let url = URL(fileURLWithPath: "/tmp/test-subtitle.srt")
        _ = files.register(.init(id: 7, url: url, name: "Subtitle", language: "en", hearingImpaired: false))
        files.selectedID = 7
        XCTAssertTrue(files.prepare(contentID: "movie").isEmpty)
        XCTAssertEqual(files.entries[7]?.url, url)
        XCTAssertEqual(files.selectedID, 7)
        files.selectedID = nil
        XCTAssertTrue(files.prepare(contentID: "movie").isEmpty)
        XCTAssertNil(files.selectedID, "Off must remain off after replacement")
    }

    func testDownloadedSubtitlesNeverCarryIntoAnotherEpisodeOrSurviveFinalCleanup() {
        var files = OpenSubtitleSessionFiles()
        _ = files.prepare(contentID: "episode-1")
        let url = URL(fileURLWithPath: "/tmp/test-subtitle.srt")
        _ = files.register(.init(id: 7, url: url, name: "Subtitle", language: "en", hearingImpaired: false))
        files.selectedID = 7
        XCTAssertEqual(files.prepare(contentID: "episode-2"), [url])
        XCTAssertTrue(files.entries.isEmpty)
        XCTAssertNil(files.selectedID)
        _ = files.register(.init(id: 8, url: url, name: "Other", language: "en", hearingImpaired: false))
        XCTAssertEqual(files.clear(), [url])
        XCTAssertTrue(files.entries.isEmpty)
        XCTAssertNil(files.contentID)
    }

    @MainActor
    func testChosenSubtitleIsRememberedPerFileUntilForgottenOrDisconnected() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("vivid.tests.opensubtitles.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let result = OpenSubtitleResult(id: 42, name: "Release", language: "en", hearingImpaired: true)
        let data = Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8)

        var memory = OpenSubtitlesSelectionMemory(directory: directory)
        memory.remember(result, data: data, scope: "scope", contentID: "episode", fileID: 3)
        XCTAssertNil(memory.restore(scope: "scope", contentID: "episode", fileID: 4), "Another file has different timing")
        XCTAssertNil(memory.restore(scope: "other", contentID: "episode", fileID: 3))

        // A fresh instance reads the same index, as after relaunching the app.
        memory = OpenSubtitlesSelectionMemory(directory: directory)
        let restored = try XCTUnwrap(memory.restore(scope: "scope", contentID: "episode", fileID: 3))
        XCTAssertEqual(restored.data, data)
        XCTAssertEqual(restored.result.id, 42)
        XCTAssertEqual(restored.result.name, "Release")
        XCTAssertTrue(restored.result.hearingImpaired)
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        memory.forget(scope: "scope", contentID: "episode", fileID: 3)
        XCTAssertNil(memory.restore(scope: "scope", contentID: "episode", fileID: 3))

        memory.remember(result, data: data, scope: "scope", contentID: "movie", fileID: nil)
        memory.clear(scope: "scope")
        XCTAssertNil(memory.restore(scope: "scope", contentID: "movie", fileID: nil))
        XCTAssertNil(OpenSubtitlesSelectionMemory(directory: directory).record(scope: "scope", contentID: "movie", fileID: nil))
    }

    @MainActor
    func testARememberedSubtitleKeepsItsOwnTimingOffset() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("vivid.tests.opensubtitles.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8)
        let first = OpenSubtitleResult(id: 42, name: "Release", language: "en", hearingImpaired: false)
        var memory = OpenSubtitlesSelectionMemory(directory: directory)
        memory.remember(first, data: data, scope: "scope", contentID: "movie", fileID: 3)
        XCTAssertEqual(memory.offset(scope: "scope", contentID: "movie", fileID: 3, resultID: 42), 0)
        memory.setOffset(-3_500, scope: "scope", contentID: "movie", fileID: 3, resultID: 42)

        // Choosing the same file again, or relaunching, keeps the offset.
        memory.remember(first, data: data, scope: "scope", contentID: "movie", fileID: 3)
        memory = OpenSubtitlesSelectionMemory(directory: directory)
        XCTAssertEqual(memory.offset(scope: "scope", contentID: "movie", fileID: 3, resultID: 42), -3_500)
        XCTAssertEqual(memory.offset(scope: "scope", contentID: "movie", fileID: 4, resultID: 42), 0, "Another version has its own timing")

        // A different file has its own timing, so it starts at zero.
        let second = OpenSubtitleResult(id: 7, name: "Other", language: "en", hearingImpaired: false)
        memory.setOffset(900, scope: "scope", contentID: "movie", fileID: 3, resultID: 7)
        XCTAssertEqual(memory.offset(scope: "scope", contentID: "movie", fileID: 3, resultID: 42), -3_500, "Only the remembered file's offset changes")
        memory.remember(second, data: data, scope: "scope", contentID: "movie", fileID: 3)
        XCTAssertEqual(memory.offset(scope: "scope", contentID: "movie", fileID: 3, resultID: 7), 0)
        XCTAssertEqual(memory.offset(scope: "scope", contentID: "movie", fileID: 3, resultID: 42), 0)
    }

    @MainActor
    func testRememberedSubtitlesAreBoundedAndDropMissingFiles() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("vivid.tests.opensubtitles.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var clock = Date(timeIntervalSince1970: 0)
        let memory = OpenSubtitlesSelectionMemory(directory: directory, now: { clock })
        let data = Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8)
        for index in 0...OpenSubtitlesSelectionMemory.countLimit {
            clock = clock.addingTimeInterval(1)
            memory.remember(OpenSubtitleResult(id: index, name: "\(index)", language: "en", hearingImpaired: false),
                data: data, scope: "scope", contentID: "item-\(index)", fileID: 1)
        }
        XCTAssertNil(memory.restore(scope: "scope", contentID: "item-0", fileID: 1), "The oldest choice is dropped")
        XCTAssertNotNil(memory.restore(scope: "scope", contentID: "item-1", fileID: 1))

        // tvOS can purge a cached file while its index entry survives.
        let purged = directory.appendingPathComponent("scope", isDirectory: true)
            .appendingPathComponent(OpenSubtitlesSelectionMemory.key(contentID: "item-2", fileID: 1) + ".srt")
        try FileManager.default.removeItem(at: purged)
        XCTAssertNil(memory.record(scope: "scope", contentID: "item-2", fileID: 1), "A purged file is not reported as remembered")
        XCTAssertNil(memory.restore(scope: "scope", contentID: "item-2", fileID: 1))
        XCTAssertNotNil(memory.record(scope: "scope", contentID: "item-3", fileID: 1))
    }

    private func client() -> MDBListClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MDBListStubProtocol.self]
        return MDBListClient(configuration: configuration)
    }

    private func runAsync(_ operation: @escaping () async throws -> Void) {
        let done = expectation(description: "request finished")
        // The operation runs in the task while this thread waits for it, so
        // nothing else uses what it captures until it's finished.
        nonisolated(unsafe) let operation = operation
        Task {
            do { try await operation() } catch { XCTFail("Unexpected error: \(error)") }
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
    }
}

private final class MDBListTestTransport {
    var handler: ((URLRequest) -> (Int, String))!
    var requests: [URLRequest] = []
    var bodies: [Data] = []
}

private final class MDBListStubProtocol: URLProtocol {
    // Each test sets this before its first request and reads it once its
    // requests have finished, so URLSession orders every access to it.
    nonisolated(unsafe) static var transport: MDBListTestTransport!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let transport = Self.transport!
        transport.requests.append(request)
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 1024)
            var body = Data()
            while stream.hasBytesAvailable {
                let count = stream.read(&bytes, maxLength: bytes.count)
                if count <= 0 { break }
                body.append(contentsOf: bytes.prefix(count))
            }
            transport.bodies.append(body)
        } else if let body = request.httpBody { transport.bodies.append(body) }
        let (status, body) = transport.handler(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
                            httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension MDBListClientTests {
    /// Removing a saved profile removes MDBList's sync position for it:
    /// both checkpoints and the import records older versions left. Another
    /// profile's stay.
    @MainActor
    func testRemovingAProfileForgetsItsMDBListSyncPosition() throws {
        let name = "mdblist-forget-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let stems = ["vivid.mdblist.history.v1.", "vivid.mdblist.watchlist.v1.", "vivid.mdblist.imports.v1."]
        func keys(_ scope: String) -> [String] { stems.map { $0 + scope } + ["vivid.mdblist.imports.v1." + scope + ".ignored"] }
        for key in keys("removed") + keys("sibling") { defaults.set(Data([1]), forKey: key) }

        MDBListSyncStore.forget(scope: "removed", defaults: defaults)

        for key in keys("removed") { XCTAssertNil(defaults.object(forKey: key), key) }
        for key in keys("sibling") { XCTAssertNotNil(defaults.object(forKey: key), key) }
        // Running it again changes nothing.
        MDBListSyncStore.forget(scope: "removed", defaults: defaults)
        for key in keys("sibling") { XCTAssertNotNil(defaults.object(forKey: key), key) }
    }
}
