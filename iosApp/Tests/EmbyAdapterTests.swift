import Synchronization
import XCTest
@testable import Vivid

final class EmbyAdapterTests: XCTestCase {
    private var testSession: URLSession?

    override func tearDown() {
        testSession?.invalidateAndCancel()
        testSession = nil
        EmbyReviewRequestStub.handler = nil
        super.tearDown()
    }

    private func stubbedAdapter(_ handler: @escaping (URLRequest) throws -> (Int, Any)) -> EmbyAdapter {
        EmbyReviewRequestStub.handler = handler
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [EmbyReviewRequestStub.self]
        let session = URLSession(configuration: config)
        testSession = session
        return EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://media.example.test", token: nil, userID: "user-1", identity: nil,
            sessionOverride: session
        ))
    }

    func testEmbyConnectSignsInAsTheLinkedUserOfThisServerOnly() async throws {
        var requests: [String] = []
        EmbyReviewRequestStub.handler = { request in
            let url = request.url!
            requests.append("\(url.host!) \(url.path)")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            switch (url.host!, url.path) {
            case ("media.example.test", "/emby/System/Info/Public"):
                return (200, ["Id": "this-server", "Version": "4.9.1.80"])
            case ("connect.emby.media", "/service/servers"):
                XCTAssertEqual(query.first { $0.name == "userId" }?.value, "connect-user")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Connect-UserToken"), "connect-token")
                XCTAssertTrue(request.value(forHTTPHeaderField: "X-Application")?.hasPrefix("Vivid/") == true)
                return (200, [
                    ["SystemId": "other-server", "AccessKey": "other-key", "Url": "https://other.example.test"],
                    ["SystemId": "this-server", "AccessKey": "this-key", "Url": "https://reported.example.test"],
                ])
            case ("media.example.test", "/emby/Connect/Exchange"):
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Emby-Token"), "this-key")
                XCTAssertEqual(query.first { $0.name == "ConnectUserId" }?.value, "connect-user")
                return (200, ["LocalUserId": "local-user", "AccessToken": "local-token"])
            case ("media.example.test", "/emby/Users/local-user"):
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Emby-Token"), "local-token")
                return (200, ["Id": "local-user", "Name": "connect-only"])
            default:
                return (404, [:])
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [EmbyReviewRequestStub.self]
        let session = URLSession(configuration: config)
        testSession = session
        let account = EmbyConnectAccount(userID: "connect-user", token: "connect-token")

        let login = try await EmbyConnection.login(serverURL: "https://media.example.test", connect: account, session: session)

        XCTAssertEqual(login, EmbyLogin(token: "local-token", userID: "local-user", username: "connect-only"))
        XCTAssertFalse(requests.contains { $0.hasPrefix("reported.example.test") }, "The address Emby Connect reports is never used")

        EmbyReviewRequestStub.handler = { request in
            if request.url!.host == "connect.emby.media" {
                return (200, [["SystemId": "other-server", "AccessKey": "other-key"]])
            }
            return (200, ["Id": "this-server", "Version": "4.9.1.80"])
        }
        do {
            _ = try await EmbyConnection.login(serverURL: "https://media.example.test", connect: account, session: session)
            XCTFail("An account not linked to this server must not sign in")
        } catch EmbyError.connectServerNotLinked { }
    }

    func testHiddenHomeRowsSkipLoadingButRemainAvailableForSettingsAndSpotlight() async throws {
        // Rows load concurrently, so record them thread-safely and compare as sets.
        let loaded = LoadedRows()
        let requests = ["visible", "hidden", "spotlight"].map { id in
            EmbyAdapter.HomeSectionRequest(section: adapter.section(id, id, [:])) {
                loaded.append(id)
                return ["items": [["contentId": id]], "total": 1]
            }
        }
        let rows = try await adapter.loadHomeSections(
            requests, hidden: ["hidden", "spotlight"], spotlight: ["spotlight"], combine: false
        )
        XCTAssertEqual(loaded.take(), ["spotlight", "visible"])
        XCTAssertEqual(rows.compactMap { $0["id"] as? String }, ["visible", "hidden", "spotlight"])
        XCTAssertEqual(rows[1]["title"] as? String, "hidden")
        XCTAssertTrue((rows[1]["items"] as? [Any])?.isEmpty == true)
        XCTAssertNil(rows[1]["totalCount"])

        _ = try await adapter.loadHomeSections(requests, hidden: [], spotlight: ["spotlight"], combine: false)
        XCTAssertEqual(loaded.take(), ["hidden", "spotlight", "visible"])
    }

    func testHomeRowsLoadConcurrentlyInOrder() async throws {
        let tracker = ConcurrencyTracker()
        let ids = ["a", "b", "c", "d", "e"]
        let requests = ids.enumerated().map { index, id in
            EmbyAdapter.HomeSectionRequest(section: adapter.section(id, id, [:])) {
                tracker.begin()
                defer { tracker.end() }
                // Later rows finish first, so ordering can't come from completion.
                try await Task.sleep(for: .milliseconds(80 - index * 15))
                return ["items": [["contentId": id]], "total": 1]
            }
        }
        let rows = try await adapter.loadHomeSections(requests, hidden: [], spotlight: [], combine: false)
        XCTAssertEqual(rows.compactMap { $0["id"] as? String }, ids)
        XCTAssertEqual(rows.compactMap { (($0["items"] as? [[String: Any]])?.first?["contentId"]) as? String }, ids)
        XCTAssertGreaterThan(tracker.peak, 1, "Rows should overlap")
        XCTAssertLessThanOrEqual(tracker.peak, EmbyAdapter.homeRowConcurrency)
    }

    /// Home rows that answer as `failures` says, by row ID; the rest load
    /// one item named after the row and `version`.
    private func homeRows(
        _ ids: [String], version: String = "1", failures: [String: Error] = [:]
    ) -> [EmbyAdapter.HomeSectionRequest] {
        ids.enumerated().map { index, id in
            EmbyAdapter.HomeSectionRequest(section: adapter.section(id, id, [:])) {
                // Later rows finish first, so the earliest failure can't come from completion.
                try await Task.sleep(for: .milliseconds(40 - index * 8))
                if let failure = failures[id] { throw failure }
                return ["items": [["contentId": id + version]], "total": 1]
            }
        }
    }

    private func firstContentIDs(_ rows: [[String: Any]]) -> [String?] {
        rows.map { (($0["items"] as? [[String: Any]])?.first?["contentId"]) as? String }
    }

    func testHomeLoadsWhenTheServerRejectsRowsItHasNeverShown() async throws {
        HomeRowMemory.shared.removeAll()
        let ids = ["a", "b", "c", "d", "e"]
        let failures: [String: Error] = [
            "b": HTTPError.http(statusCode: 500, body: nil), "d": EmbyError.invalidResponse,
        ]
        let rows = try await adapter.loadHomeSections(
            homeRows(ids, failures: failures), hidden: [], spotlight: [], combine: false, shown: HomeRowRecovery.ShownRows.none
        )
        XCTAssertEqual(rows.compactMap { $0["id"] as? String }, ids, "Every row keeps its place and name")
        XCTAssertEqual(firstContentIDs(rows), ["a1", nil, "c1", nil, "e1"])
        XCTAssertNil(rows[1]["totalCount"], "A row that failed reads as not loaded, like a hidden one")
        XCTAssertEqual(rows[0]["totalCount"] as? Int, 1)
    }

    func testHomeFailsWhenTheServerRejectsARowHomeHasShown() async throws {
        HomeRowMemory.shared.removeAll()
        defer { HomeRowMemory.shared.removeAll() }
        let ids = ["a", "b"]
        let rejected: [String: Error] = ["b": HTTPError.http(statusCode: 503, body: nil)]

        // In the saved Home: Home keeps what it shows and tries again.
        do {
            _ = try await adapter.loadHomeSections(
                homeRows(ids, failures: rejected), hidden: [], spotlight: [], combine: false,
                shown: HomeRowRecovery.ShownRows(ids: ["b"], sectionTypes: ["b"])
            )
            XCTFail("A row on screen must not be emptied")
        } catch HTTPError.http(let status, _) {
            XCTAssertEqual(status, 503)
        }

        // Loaded earlier in this run: the same.
        _ = try await adapter.loadHomeSections(homeRows(ids), hidden: [], spotlight: [], combine: false)
        XCTAssertEqual(HomeRowMemory.shared.rows(scope: adapter.storagePrefix).ids, ["a", "b"])
        do {
            _ = try await adapter.loadHomeSections(homeRows(ids, version: "2", failures: rejected), hidden: [], spotlight: [], combine: false)
            XCTFail("A row loaded earlier must not be emptied")
        } catch HTTPError.http(let status, _) {
            XCTAssertEqual(status, 503)
        }
    }

    func testNextUpCountsAsShownInsideACombinedContinueWatchingRow() {
        let shown = HomeRowRecovery.ShownRows(ids: ["resume-row"], sectionTypes: ["continue_watching"])
        let failure = { (id: String, type: String) in
            HomeRowRecovery.Failure(id: id, sectionType: type, error: HTTPError.http(statusCode: 500, body: nil))
        }
        XCTAssertTrue(shown.contains(failure("resume-row", "continue_watching")))
        XCTAssertTrue(shown.contains(failure("next-row", "next_up")))
        XCTAssertFalse(shown.contains(failure("latest-row", "latestmedia")))
        XCTAssertFalse(HomeRowRecovery.ShownRows.none.contains(failure("next-row", "next_up")))
    }

    func testOnlyRowsWithSomethingInThemCountAsShown() throws {
        let sections = try JSONDecoder().decode([ResolvedSection].self, from: Data(#"""
        [
          {"id":"resume-row","sectionType":"continue_watching","title":"Continue Watching",
           "items":[{"contentId":"a","type":"movie","title":"A"}]},
          {"id":"latestmedia_library1","sectionType":"latestmedia_library1","title":"Latest Films","items":[]}
        ]
        """#.utf8))
        let shown = HomeRowRecovery.ShownRows(sections: sections)
        XCTAssertEqual(shown.ids, ["resume-row"])
        XCTAssertEqual(shown.sectionTypes, ["continue_watching"], "An empty row was never on screen")
    }

    func testTheLogNamesARowsKindAndStatusButNoLibraryID() {
        XCTAssertEqual(HomeRowRecovery.logKind("latestmedia_0123456789abcdef"), "latestmedia")
        XCTAssertEqual(HomeRowRecovery.logKind("next_up"), "next_up")
        XCTAssertEqual(HomeRowRecovery.logReason(HTTPError.http(statusCode: 500, body: "private")), "HTTP 500")
        XCTAssertEqual(HomeRowRecovery.logReason(EmbyError.invalidResponse), "EmbyError")
    }

    func testHomeStillFailsWhenEveryRowFailsOrTheFailureIsNotAboutOneRow() async throws {
        HomeRowMemory.shared.removeAll()
        let ids = ["a", "b", "c"]
        let none = HomeRowRecovery.ShownRows.none

        let everyRow: [String: Error] = [
            "a": HTTPError.http(statusCode: 500, body: nil),
            "b": HTTPError.http(statusCode: 502, body: nil),
            "c": HTTPError.http(statusCode: 503, body: nil),
        ]
        do {
            _ = try await adapter.loadHomeSections(homeRows(ids, failures: everyRow), hidden: [], spotlight: [], combine: false, shown: none)
            XCTFail("Home with no row loaded must fail")
        } catch HTTPError.http(let status, _) {
            XCTAssertEqual(status, 500, "The earliest failing row wins, as when rows loaded in turn")
        }

        // The Next Up row that combining adds skips its own failure, so it
        // doesn't count as a row that loaded.
        let combining = stubbedAdapter { _ in (500, [:]) }
        let combinedRows = ids.map { id in
            EmbyAdapter.HomeSectionRequest(section: combining.section(id, id, [:])) {
                throw HTTPError.http(statusCode: 500, body: nil)
            }
        }
        do {
            _ = try await combining.loadHomeSections(combinedRows, hidden: [], spotlight: [], combine: true, shown: none)
            XCTFail("Home with no row loaded must fail with Next Up combined too")
        } catch HTTPError.http(let status, _) {
            XCTAssertEqual(status, 500)
        }

        let notAboutARow: [(Error, String)] = [
            (URLError(.notConnectedToInternet), "no connection"),
            (URLError(.timedOut), "a timeout"),
            (CancellationError(), "a cancelled load"),
            (HTTPError.requestIdentityChanged, "a changed account"),
            (EmbyError.signInRequired, "an ended sign-in"),
            (HTTPError.http(statusCode: 401, body: nil), "a refused session"),
            (HTTPError.http(statusCode: 408, body: nil), "a request the server timed out"),
            (HTTPError.http(statusCode: 429, body: nil), "rate limiting"),
        ]
        for (failure, name) in notAboutARow {
            do {
                _ = try await adapter.loadHomeSections(
                    homeRows(ids, failures: ["a": HTTPError.http(statusCode: 500, body: nil), "c": failure]),
                    hidden: [], spotlight: [], combine: false, shown: none
                )
                XCTFail("\(name) must fail Home")
            } catch {
                XCTAssertTrue(HomeRowRecovery.failsHome(error), "\(name) is reported, not the row error before it")
            }
        }
    }

    func testEpisodeFilesRouteReadsEverySourceFromTheItem() async throws {
        let paths = LoadedRows()
        let adapter = stubbedAdapter { request in
            paths.append(request.url!.path)
            func source(_ id: String, width: Int, height: Int, range: String) -> [String: Any] {
                ["Id": id, "Container": "mkv", "Size": 1_000,
                 "MediaStreams": [["Type": "Video", "Codec": "hevc", "Width": width, "Height": height, "VideoRange": range]]]
            }
            return (200, ["Id": "12345", "MediaSources": [
                source("mediasource_1", width: 3840, height: 2160, range: "DolbyVision"),
                source("mediasource_2", width: 3840, height: 2160, range: "DolbyVision"),
                source("mediasource_3", width: 1920, height: 1080, range: "SDR")
            ]])
        }
        let raw = try await adapter.route(method: "GET", path: "/api/v1/catalog/items/12345/files", query: [:], body: nil)
        let files = try EmbyAdapter.decode(raw, as: EpisodeFilesResponse.self).files
        XCTAssertEqual(paths.take(sorted: false), ["/emby/Users/user-1/Items/12345"])
        XCTAssertEqual(files.map(\.resolution), ["2160p", "2160p", "1080p"])
        XCTAssertEqual(files.map(\.hdr), [true, true, false])
        XCTAssertEqual(files.map(\.fileId), ["mediasource_1", "mediasource_2", "mediasource_3"].map(EmbyAdapter.numberID))
        XCTAssertEqual(DownloadVersionPreference.options(for: files).map(\.label), ["4K HDR", "1080p"])
    }

    func testProgressRouteReadsTheCurrentStateOfTheNamedItems() async throws {
        let paths = LoadedRows()
        let ids = LoadedRows()
        let fields = LoadedRows()
        let adapter = stubbedAdapter { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            paths.append(components.path)
            ids.append(components.queryItems?.first { $0.name == "Ids" }?.value ?? "")
            fields.append(components.queryItems?.first { $0.name == "Fields" }?.value ?? "")
            return (200, ["Items": [
                // Emby clears the position when it marks an item played.
                ["Id": "episode-1", "SeriesId": "series-1", "RunTimeTicks": 26_000_000_000,
                 "UserData": ["Played": true, "PlaybackPositionTicks": 0, "LastPlayedDate": "2026-10-11T22:14:03.0000000Z"]],
                ["Id": "episode-2", "SeriesId": "series-1", "RunTimeTicks": 26_000_000_000,
                 "UserData": ["Played": false, "PlaybackPositionTicks": 6_000_000_000]],
                ["Id": "../episode-3", "UserData": ["Played": true]]
            ], "TotalRecordCount": 3])
        }
        let raw = try await adapter.route(method: "GET", path: "/api/v1/progress", query: ["ids": "episode-1,episode-2"], body: nil)
        let data = try JSONSerialization.data(withJSONObject: raw)
        let progress = try HTTPClient.makeJSONDecoder().decode(ProgressPullResponse.self, from: data).progress
        XCTAssertEqual(paths.take(sorted: false), ["/emby/Users/user-1/Items"])
        XCTAssertEqual(ids.take(sorted: false), ["episode-1,episode-2"])
        XCTAssertEqual(fields.take(sorted: false), ["UserDataLastPlayedDate"], "Emby's lists leave the date out unless asked")
        XCTAssertEqual(progress.map(\.updatedAt), [CalendarStore.serverDate("2026-10-11T22:14:03Z"), nil])
        XCTAssertEqual(progress.map(\.mediaItemId), ["episode-1", "episode-2"], "Unsafe IDs are dropped")
        XCTAssertEqual(progress.map(\.completed), [true, false])
        XCTAssertEqual(progress.map(\.positionSeconds), [0, 600])
        XCTAssertEqual(progress.map(\.durationSeconds), [2_600, 2_600])
    }

    func testProgressRouteNeedsSafeItemIDsAndStillHasNoChangeFeed() async throws {
        let adapter = stubbedAdapter { _ in (200, ["Items": []]) }
        do {
            _ = try await adapter.route(method: "GET", path: "/api/v1/progress", query: ["ids": "episode-1,../users"], body: nil)
            XCTFail("An unsafe ID must not reach Emby")
        } catch EmbyError.invalidResponse {}
        do {
            _ = try await adapter.route(method: "GET", path: "/api/v1/progress", query: ["since": "cursor"], body: nil)
            XCTFail("Emby has no progress change feed")
        } catch EmbyError.unsupportedFeature {}
    }

    @MainActor
    func testHandoffRetiresOnlyStartedEmbySessionsWithoutAResumeWrite() async throws {
        for method in ["DirectPlay", "Transcode"] {
            for started in [false, true] {
                let requests = LoadedRows()
                let adapter = stubbedAdapter { request in
                    let url = try XCTUnwrap(request.url)
                    requests.append("\(request.httpMethod ?? "") \(url.path)")
                    if url.path.hasSuffix("/Stopped") {
                        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody))
                        let fields = try XCTUnwrap(body as? [String: Any])
                        XCTAssertEqual(Set(fields.keys), ["ItemId", "MediaSourceId", "PlaySessionId", "Failed"])
                        XCTAssertEqual(fields["ItemId"] as? String, "item")
                        XCTAssertEqual(fields["MediaSourceId"] as? String, "edition")
                        XCTAssertEqual(fields["PlaySessionId"] as? String, "sender")
                        XCTAssertEqual(fields["Failed"] as? Bool, true)
                    } else if request.httpMethod == "DELETE" {
                        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                        XCTAssertEqual(query?.first { $0.name == "PlaySessionId" }?.value, "sender")
                    }
                    return (204, [:])
                }
                let url = try XCTUnwrap(URL(string: "https://media.example.test"))
                let playback = EmbyPlayback(
                    connection: adapter.connection, itemID: "item", sourceID: "edition", playSessionID: "sender",
                    stream: StreamRequest(url: url, headers: [:], serverUrl: url.absoluteString),
                    method: method, audioIndex: nil, subtitleIndex: nil, position: 42
                )
                if started { try await playback.report(position: 43, isPaused: false) }
                try await playback.stopWithoutProgress()
                try await playback.stopWithoutProgress()
                try await playback.report(position: 44, isPaused: true)
                var expected = started ? ["POST /emby/Sessions/Playing", "POST /emby/Sessions/Playing/Progress",
                                          "POST /emby/Sessions/Playing/Stopped"] : []
                if method == "Transcode" { expected.append("DELETE /emby/Videos/ActiveEncodings") }
                XCTAssertEqual(requests.take(sorted: false), expected)
                testSession?.invalidateAndCancel()
            }
        }
    }

    func testOfflineProgressSyncSendsAStopReportSoEmbyAppliesItsResumeSettings() async throws {
        let requests = LoadedRows()
        let adapter = stubbedAdapter { request in
            let body = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: request.httpBody ?? Data()), options: [.sortedKeys])
            requests.append("\(request.httpMethod ?? "") \(request.url!.path) \(String(decoding: body, as: UTF8.self))")
            return (204, [:])
        }
        let raw = try await adapter.route(method: "POST", path: "/api/v1/sync/progress", query: [:], body: ["items": [
            ["media_item_id": "episode-1", "position": 600.0, "duration": 2_600.0, "force_overwrite": false],
            ["media_item_id": "episode-2", "position": 12.5, "duration": 2_600.0, "force_overwrite": false]
        ]])
        // No PlaySessionId (it could end a transcode on this device), no
        // MediaSourceId and no Failed flag, which would skip the update.
        XCTAssertEqual(requests.take(sorted: false), [
            #"POST /emby/Sessions/Playing/Stopped {"ItemId":"episode-1","PositionTicks":6000000000}"#,
            #"POST /emby/Sessions/Playing/Stopped {"ItemId":"episode-2","PositionTicks":125000000}"#
        ])
        let data = try JSONSerialization.data(withJSONObject: raw)
        let results = try HTTPClient.makeJSONDecoder().decode(SyncProgressResultsResponse.self, from: data).results
        XCTAssertEqual(results.map(\.mediaItemId), ["episode-1", "episode-2"])
        XCTAssertTrue(results.allSatisfy(\.isOK))
    }

    func testOfflineProgressSyncKeepsTheStopsAlreadyAcceptedWhenOneFails() async throws {
        var failing = "episode-2"
        let adapter = stubbedAdapter { request in
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
            return body?["ItemId"] as? String == failing ? (500, [:]) : (204, [:])
        }
        let body: [String: Any] = ["items": ["episode-1", "episode-2"].map { ["media_item_id": $0, "position": 600.0] as [String: Any] }]
        let raw = try await adapter.route(method: "POST", path: "/api/v1/sync/progress", query: [:], body: body)
        let results = try XCTUnwrap((raw as? [String: Any])?["results"] as? [[String: Any]])
        XCTAssertEqual(results.compactMap { $0["mediaItemId"] as? String }, ["episode-1"], "A stop isn't safe to repeat, so the accepted one is kept")

        failing = "episode-1"
        do {
            _ = try await adapter.route(method: "POST", path: "/api/v1/sync/progress", query: [:], body: body)
            XCTFail("With nothing accepted the batch fails as a whole and stays queued")
        } catch HTTPError.http(let status, _) {
            XCTAssertEqual(status, 500)
        }
    }

    func testOfflineProgressSyncReportsARefusedStopAndCarriesOn() async throws {
        let adapter = stubbedAdapter { request in
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
            return body?["ItemId"] as? String == "episode-1" ? (404, [:]) : (204, [:])
        }
        let body: [String: Any] = ["items": ["episode-1", "episode-2"].map { ["media_item_id": $0, "position": 600.0] as [String: Any] }]
        let raw = try await adapter.route(method: "POST", path: "/api/v1/sync/progress", query: [:], body: body)
        let data = try JSONSerialization.data(withJSONObject: raw)
        let results = try HTTPClient.makeJSONDecoder().decode(SyncProgressResultsResponse.self, from: data).results
        XCTAssertEqual(results.map(\.mediaItemId), ["episode-1", "episode-2"])
        XCTAssertEqual(results.map(\.isOK), [false, true], "A refused stop is reported so its retries run out, and the rest still send")
    }

    func testBrowseAndHomeRequestLeanerFieldsThanDetail() async throws {
        let fields = LoadedRows()
        let adapter = stubbedAdapter { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            fields.append(query.first { $0.name == "Fields" }?.value ?? "")
            return (200, ["Items": [], "TotalRecordCount": 0])
        }
        _ = try await adapter.catalog(["offset": "0", "limit": "60"])
        _ = try await adapter.items("/Shows/NextUp", query: ["Limit": "20", "Fields": EmbyAdapter.homeFields])
        let sent = fields.take(sorted: false)
        XCTAssertEqual(sent, [EmbyAdapter.browseFields, EmbyAdapter.homeFields])
        for heavy in ["People", "Chapters", "Taglines", "MediaSources", "MediaStreams",
                      "ChildCount", "RecursiveItemCount", "PrimaryImageAspectRatio"] {
            XCTAssertFalse(EmbyAdapter.browseFields.contains(heavy))
            XCTAssertFalse(EmbyAdapter.homeFields.contains(heavy))
            XCTAssertTrue(EmbyAdapter.fields.contains(heavy), "Detail keeps \(heavy)")
        }
        XCTAssertTrue(EmbyAdapter.homeFields.contains("UserData"))
    }

    /// Emby's lists send these only when `Fields` names them, unlike a
    /// single item, so the stub leaves out whatever isn't asked for.
    func testListsAskForTheRatingsAndDatesTheirCardsRead() async throws {
        let optional: [String: Any] = [
            "OfficialRating": "M", "CommunityRating": 7.5, "CriticRating": 88, "PremiereDate": "2024-03-01T00:00:00.0000000Z",
        ]
        let adapter = stubbedAdapter { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let asked = Set((query.first { $0.name == "Fields" }?.value ?? "").split(separator: ",").map(String.init))
            var user: [String: Any] = ["Played": false, "PlaybackPositionTicks": 6_000_000_000]
            if asked.contains("UserDataLastPlayedDate") { user["LastPlayedDate"] = "2026-12-20T08:00:00.0000000Z" }
            let path = request.url!.path
            if path.hasSuffix("/System/Info/Public") { return (200, ["Version": "4.8.11.0"]) }
            var row: [String: Any] = ["Id": "one", "Name": "One", "UserData": user, "IndexNumber": 1]
            row["Type"] = path.hasSuffix("/Seasons") ? "Season" : path.hasSuffix("/Episodes") ? "Episode" : "Movie"
            row["ParentIndexNumber"] = 1
            row.merge(optional.filter { asked.contains($0.key) }) { _, new in new }
            return (200, ["Items": [row], "TotalRecordCount": 1])
        }
        let grid: CatalogResponse = try EmbyAdapter.decode(try await adapter.catalog(["offset": "0"]))
        let card = try XCTUnwrap(grid.items.first)
        XCTAssertEqual(card.contentRating, "M")
        XCTAssertEqual(card.ratingTmdb, 7.5)
        XCTAssertEqual(card.ratingRtCritic, 88)
        XCTAssertEqual(card.releaseDate, "2024-03-01T00:00:00.0000000Z")

        let home = try await adapter.homePage(id: "next_up", offset: "0", limit: "20")
        let homeCard = try XCTUnwrap((home["items"] as? [[String: Any]])?.first)
        XCTAssertEqual(homeCard["contentRating"] as? String, "M")
        XCTAssertEqual(homeCard["progressUpdatedAt"] as? String, "2026-12-20T08:00:00.0000000Z")

        let seasons = "/api/v1/catalog/series/show/seasons"
        let season = try await adapter.route(method: "GET", path: seasons, query: [:], body: nil) as? [String: Any]
        XCTAssertEqual((season?["seasons"] as? [[String: Any]])?.first?["airDate"] as? String, "2024-03-01T00:00:00.0000000Z")
        let page = try await adapter.route(method: "GET", path: seasons + "/1/episodes", query: [:], body: nil) as? [String: Any]
        XCTAssertEqual((page?["episodes"] as? [[String: Any]])?.first?["airDate"] as? String, "2024-03-01T00:00:00.0000000Z",
                       "Next Up names a missing episode only when it has aired")
    }

    func testFavouritesListSeasonsAndEpisodesToo() async throws {
        let adapter = stubbedAdapter { _ in (200, [:]) }
        for (input, types) in [
            (["source": "favorites"], "Movie,Series,Season,Episode"), (["source": "favorites", "type": "movie"], "Movie"),
            (["source": "query"], "Movie,Series"),
        ] {
            guard case .items(let query) = try await adapter.catalogPlan(input) else { return XCTFail("\(input)") }
            XCTAssertEqual(query["IncludeItemTypes"], types)
        }
    }

    func testAFavouriteEpisodeReadsAsItDoesInAPlaylist() async throws {
        let adapter = stubbedAdapter { _ in
            (200, ["Items": [["Id": "1", "Name": "Pilot", "Type": "Episode", "SeriesId": "7", "SeriesName": "Northern Line",
                              "ParentIndexNumber": 1, "IndexNumber": 2],
                             ["Id": "2", "Name": "Heat", "Type": "Movie", "ProductionYear": 1995]], "TotalRecordCount": 2])
        }
        let typed = try await adapter.typedAnswer(method: "GET", path: "/api/v1/favorites", query: [:], expecting: CatalogResponse.self)
        XCTAssertNil(typed, "the JSON route adds the series")
        let raw = try await adapter.route(method: "GET", path: "/api/v1/favorites", query: [:], body: nil)
        let items = try EmbyAdapter.decode(raw, as: CatalogResponse.self).items
        XCTAssertEqual(items.map(\.posterTitle), ["Northern Line", "Heat"])
        XCTAssertEqual(items.map(\.posterCaption), ["S1 E2 \u{00B7} Pilot", "1995"])
        XCTAssertTrue(items[0].posterUrl?.contains("/Items/7/Images/Primary") == true)
    }

    func testSearchAllScopeIncludesMoviesAndSeries() async throws {
        let types = LoadedRows()
        let adapter = stubbedAdapter { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            types.append(query.first { $0.name == "IncludeItemTypes" }?.value ?? "")
            return (200, ["Items": [], "TotalRecordCount": 0])
        }
        let cases: [(String?, String)] = [("video", "Movie,Series"), (nil, "Movie,Series"), ("unknown", "Movie,Series"),
                                          ("movie", "Movie"), ("series", "Series"), ("episode", "Episode")]
        for (type, expected) in cases {
            var input = ["source": "query", "q": "night"]
            input["type"] = type
            _ = try await adapter.catalog(input)
            XCTAssertEqual(types.take(), [expected], "type=\(type ?? "none")")
        }
    }

    /// Emby matches the start of each word in a title, so `spiderman` misses
    /// Spider-Man. Search's piece `spide` reaches it as a `SearchTerm`.
    func testSearchPieceFindsTitlesThatSplitTheQuery() async throws {
        let sent = LoadedRows()
        let adapter = stubbedAdapter { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            sent.append(["SearchTerm", "IncludeItemTypes", "StartIndex", "Limit"]
                .map { name in query.first { $0.name == name }?.value ?? "" }.joined(separator: "|"))
            return (200, ["Items": [["Id": "1", "Name": "Spider-Man", "Type": "Movie"],
                                    ["Id": "2", "Name": "Spiders", "Type": "Movie"],
                                    ["Id": "3", "Name": "The Amazing Spider-Man", "Type": "Movie"]],
                          "TotalRecordCount": 3])
        }
        let pieces = SearchMatching.pieces(of: "spiderman")
        XCTAssertEqual(pieces, ["spide"])
        let raw = try await adapter.catalog(SearchViewModel.pieceQuery(pieces[0], type: SearchMediaType.all.queryValue))
        XCTAssertEqual(sent.take(), ["spide|Movie,Series|0|100"])
        let page = try EmbyAdapter.decode(raw, as: CatalogResponse.self)
        XCTAssertEqual(SearchMatching.matches(in: [page.items], query: "spiderman").map(\.title),
                       ["Spider-Man", "The Amazing Spider-Man"])
    }

    func testCombinedHomeFetchRetainsHiddenNextUpOnlyWhenConsumed() {
        let definitions = [
            adapter.homeSection(["Id": "resume", "SectionType": "Resume"], catalog: [:]),
            adapter.homeSection(["Id": "next", "SectionType": "NextUp"], catalog: [:])
        ]
        XCTAssertEqual(EmbyAdapter.requiredHomeSectionIDs(
            definitions, hidden: ["next"], spotlight: [], combine: true
        ), ["resume", "next"])
        XCTAssertEqual(EmbyAdapter.requiredHomeSectionIDs(
            definitions, hidden: ["resume"], spotlight: [], combine: true
        ), [])
        XCTAssertEqual(EmbyAdapter.requiredHomeSectionIDs(
            definitions, hidden: ["resume", "next"], spotlight: ["next"], combine: true
        ), ["next"])
        // Choosing the combined row for Spotlight needs both.
        XCTAssertEqual(EmbyAdapter.requiredHomeSectionIDs(
            definitions, hidden: ["resume"], spotlight: ["resume"], combine: true
        ), ["resume", "next"])
    }

    func testHomeFetchMatchesInitialAndMissingSpotlightSelectionFallback() {
        let definitions = ["a", "b", "c", "d"].map { adapter.section($0, $0, [:]) }
        XCTAssertEqual(EmbyAdapter.requiredHomeSectionIDs(
            definitions, hidden: ["a", "b", "c", "d"], spotlight: nil, combine: false
        ), ["a", "b", "c", "d"])
        // A missing choice asks for hidden rows only when it has to: see
        // SpotlightRowChoiceTests.
        for selected in [[], ["removed"]] {
            XCTAssertEqual(EmbyAdapter.requiredHomeSectionIDs(
                definitions, hidden: ["a", "b", "c", "d"], spotlight: selected, combine: false
            ), [])
        }
    }

    func testHiddenCombinedHomeDoesNotFetchSupplementalNextUp() async throws {
        var nextUpRequests = 0
        let adapter = stubbedAdapter { request in
            nextUpRequests += 1
            XCTAssertEqual(request.url?.path, "/emby/Shows/NextUp")
            return (200, ["Items": [], "TotalRecordCount": 0])
        }
        var resumeRequests = 0
        let requests = [EmbyAdapter.HomeSectionRequest(
            section: adapter.section("continue_watching", "Continue Watching", [:])
        ) {
            resumeRequests += 1
            return ["items": [], "total": 0]
        }]
        _ = try await adapter.loadHomeSections(
            requests, hidden: ["continue_watching"], spotlight: [], combine: true
        )
        XCTAssertEqual(resumeRequests, 0)
        XCTAssertEqual(nextUpRequests, 0)
        _ = try await adapter.loadHomeSections(requests, hidden: [], spotlight: [], combine: true)
        XCTAssertEqual(resumeRequests, 1)
        XCTAssertEqual(nextUpRequests, 1)
    }

    func testSmallerDownloadsNeedDownloadAndTranscodePermissions() async throws {
        let cases: [(downloads: Bool, conversion: Bool, playback: Bool, smaller: Bool)] = [
            (false, false, true, false), (false, true, true, false), (true, false, false, false), (true, false, true, true)
        ]
        for permission in cases {
            let adapter = stubbedAdapter { request in
                XCTAssertEqual(request.url?.path, "/emby/Users/user-1")
                return (200, ["Policy": ["EnableContentDownloading": permission.downloads, "EnableSyncTranscoding": permission.conversion,
                    "EnableVideoPlaybackTranscoding": permission.playback]])
            }
            let raw = try await adapter.route(method: "GET", path: "/api/v1/downloads/capability", query: [:], body: nil)
            let capability: DownloadCapability = try EmbyAdapter.decode(raw)
            XCTAssertEqual(capability.downloadAllowed, permission.downloads)
            // Playback transcoding alone is enough: the server streams the smaller file.
            XCTAssertEqual(capability.qualityPresets, permission.smaller ? DownloadFormat.allCases.map(\.rawValue) : ["original"])
            XCTAssertEqual(capability.transcodeEnabled, permission.smaller)
            XCTAssertEqual(capability.bulkQuality, permission.smaller, "Seasons offer the same qualities as single items")
            XCTAssertEqual(capability.versionTranscodes, permission.smaller, "A streamed transcode uses the chosen version")
            XCTAssertTrue(capability.seasonDownload)
            XCTAssertFalse(capability.seriesMonitoring)
            testSession?.invalidateAndCancel()
        }
    }

    /// Regression: the capability check sent no `ItemIds`, Emby answered
    /// 500, and converted qualities were never offered.
    func testCapabilityOffersConvertedQualitiesWhenEmbyAllowsConversion() async throws {
        let adapter = stubbedAdapter { request in
            let url = try XCTUnwrap(request.url)
            let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            switch url.path {
            case "/emby/Users/user-1":
                return (200, ["Policy": ["EnableContentDownloading": true, "EnableSyncTranscoding": true,
                                         "EnableVideoPlaybackTranscoding": false]])
            case "/emby/Users/user-1/Items": return (200, ["Items": [["Id": "sample-1"]]])
            case "/emby/Sessions": return (200, [["Id": "current-session", "DeviceId": EmbyConnection.deviceID, "UserId": "user-1"]])
            case "/emby/Sessions/Capabilities/Full": return (200, [:])
            case "/emby/Sync/Options":
                guard query["ItemIds"] == "sample-1" else { return (500, [:]) }
                return (200, [
                    "ProfileOptions": [["Id": "mobile", "EnableQualityOptions": true, "IsDefault": true]],
                    "QualityOptions": [["Id": "original", "IsOriginalQuality": true], ["Id": "high", "IsDefault": true]]
                ])
            default: throw URLError(.badURL)
            }
        }
        let raw = try await adapter.route(method: "GET", path: "/api/v1/downloads/capability", query: [:], body: nil)
        let capability: DownloadCapability = try EmbyAdapter.decode(raw)
        XCTAssertEqual(capability.qualityPresets, DownloadFormat.allCases.map(\.rawValue))
        XCTAssertFalse(capability.versionTranscodes, "Emby's conversion service picks its own source")
        XCTAssertTrue(capability.transcodeEnabled)
    }

    func testUnavailableEmbyConversionPreservesOriginalDownloads() async throws {
        for failure in [500, 404] {
            let adapter = stubbedAdapter { request in
                if request.url?.path == "/emby/Users/user-1" {
                    return (200, ["Policy": ["EnableContentDownloading": true, "EnableSyncTranscoding": true,
                                             "EnableVideoPlaybackTranscoding": false]])
                }
                return (failure, [:])
            }
            let raw = try await adapter.route(method: "GET", path: "/api/v1/downloads/capability", query: [:], body: nil)
            let capability: DownloadCapability = try EmbyAdapter.decode(raw)
            XCTAssertTrue(capability.isUsable)
            XCTAssertEqual(capability.qualityPresets, ["original"])
            XCTAssertFalse(capability.transcodeEnabled)
            testSession?.invalidateAndCancel()
        }
    }

    func testDownloadConversionNegotiatesOnlyThisDeviceAndAccount() async throws {
        var paths: [String] = []
        var syncItems: [String] = []
        let adapter = stubbedAdapter { request in
            let url = try XCTUnwrap(request.url)
            paths.append(url.path)
            let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            switch url.path {
            case "/emby/Sessions":
                XCTAssertEqual(query["DeviceId"], EmbyConnection.deviceID)
                return (200, [
                    ["Id": "other-account", "DeviceId": EmbyConnection.deviceID, "UserId": "user-2"],
                    ["Id": "other-device", "DeviceId": "not-this-device", "UserId": "user-1"],
                    ["Id": "current-session", "DeviceId": EmbyConnection.deviceID, "UserId": "user-1"]
                ])
            case "/emby/Sessions/Capabilities/Full":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(query["Id"], "current-session")
                return (200, [:])
            case "/emby/Users/user-1/Items":
                XCTAssertEqual(query["Limit"], "1")
                XCTAssertEqual(query["IncludeItemTypes"], "Movie,Episode")
                return (200, ["Items": [["Id": "sample-1"]]])
            case "/emby/Sync/Options":
                XCTAssertEqual(query["UserId"], "user-1")
                XCTAssertEqual(query["TargetId"], EmbyConnection.deviceID)
                // Emby 4.9 builds the options from the items and fails with
                // a 500 when none are named.
                guard let items = query["ItemIds"] else { return (500, [:]) }
                syncItems.append(items)
                return (200, [
                    "ProfileOptions": [["Id": "original", "EnableQualityOptions": false], ["Id": "mobile", "EnableQualityOptions": true]],
                    "QualityOptions": [["Id": "original", "IsOriginalQuality": true], ["Id": "high", "IsDefault": true, "IsOriginalQuality": false]]
                ])
            default: throw URLError(.badURL)
            }
        }
        let options = try await EmbyDownloadConversion.availableOptions(connection: adapter.connection)
        XCTAssertEqual(options.profile, "mobile")
        XCTAssertEqual(options.quality, "high")
        XCTAssertEqual(paths, ["/emby/Users/user-1/Items", "/emby/Sessions", "/emby/Sessions/Capabilities/Full", "/emby/Sync/Options"])
        paths.removeAll()
        // Registration names the item it will convert, so no sample lookup.
        _ = try await EmbyDownloadConversion.availableOptions(connection: adapter.connection, itemID: "episode-7")
        XCTAssertEqual(paths, ["/emby/Sessions", "/emby/Sessions/Capabilities/Full", "/emby/Sync/Options"])
        XCTAssertEqual(syncItems, ["sample-1", "episode-7"])
        let body = try EmbyDownloadConversion.request(itemID: "movie-1", userID: "user-1", format: .twoMbps, options: options)
        XCTAssertEqual(body["Bitrate"] as? Int, 2_000_000)
        XCTAssertEqual(body["ItemIds"] as? [String], ["movie-1"])
        XCTAssertEqual(body["TargetId"] as? String, EmbyConnection.deviceID)
        XCTAssertEqual(body["Profile"] as? String, "mobile")
        XCTAssertEqual(body["Container"] as? String, "mp4")
        XCTAssertEqual(body["VideoCodec"] as? String, "h264")
        XCTAssertEqual(body["SyncNewContent"] as? Bool, false)
        XCTAssertThrowsError(try EmbyDownloadConversion.request(itemID: "movie-1", userID: "user-1", format: .original, options: options))
    }

    func testConversionDoesNotRegisterAnotherAccountsSession() async throws {
        let adapter = stubbedAdapter { request in
            XCTAssertEqual(request.url?.path, "/emby/Sessions")
            return (200, [["Id": "other-account", "DeviceId": EmbyConnection.deviceID, "UserId": "user-2"]])
        }
        do {
            _ = try await EmbyDownloadConversion.availableOptions(connection: adapter.connection, itemID: "movie-1")
            XCTFail("A different account's session must never be changed")
        } catch EmbyError.unsupportedFeature { }
    }

    func testConversionCreationRejectsMismatchedJobsAndTargets() throws {
        let valid: [String: Any] = ["Job": ["Id": 12], "JobItems": [["Id": 34, "JobId": 12, "TargetId": EmbyConnection.deviceID]]]
        let result = try EmbyDownloadConversion.creation(valid)
        XCTAssertEqual(result.jobID, "12")
        XCTAssertEqual(result.itemID, "34")
        for item in [["Id": 34, "JobId": 99, "TargetId": EmbyConnection.deviceID],
                     ["Id": 34, "JobId": 12, "TargetId": "other-device"]] as [[String: Any]] {
            XCTAssertThrowsError(try EmbyDownloadConversion.creation(["Job": ["Id": 12], "JobItems": [item]]))
        }
        for value: Any in [true, 1.5, -1, "../wrong", ""] {
            XCTAssertThrowsError(try EmbyDownloadConversion.identifier(value))
        }
    }

    func testConversionRequiresCompleteMetadataBeforeDownloadStarts() throws {
        for status in ["Queued", "Converting"] {
            XCTAssertEqual(try EmbyDownloadConversion.status(of: ["Status": status]), "preparing")
            XCTAssertThrowsError(try EmbyDownloadConversion.readySource(from: ["Status": status], sourceID: "source-1"))
        }
        XCTAssertEqual(try EmbyDownloadConversion.status(of: ["Status": "Failed"]), "failed")
        XCTAssertThrowsError(try EmbyDownloadConversion.status(of: ["Status": "Unknown"]))
        XCTAssertThrowsError(try EmbyDownloadConversion.readySource(from: ["Status": "ReadyToTransfer"], sourceID: "source-1"))
        let source = try EmbyDownloadConversion.readySource(from: ["Status": "ReadyToTransfer", "MediaSource": ["Container": "mp4", "Size": 1234]], sourceID: "source-1")
        XCTAssertEqual(source["Container"] as? String, "mp4")
        XCTAssertEqual(source["Id"] as? String, "source-1")
        XCTAssertEqual(source["Size"] as? Int, 1234)
    }

    func testBatchDownloadsKeepOnlyPresentEpisodesWithAUsableSource() {
        let sources: [[String: Any]] = [["Id": "source-1"]]
        let items: [[String: Any]] = [
            ["Id": "episode-1", "Type": "Episode", "MediaSources": sources],
            ["Id": "episode-2", "Type": "Episode", "LocationType": "Virtual", "MediaSources": sources],
            ["Id": "episode-3", "Type": "Episode", "IsMissing": true, "MediaSources": sources],
            ["Id": "episode-4", "Type": "Episode"],
            ["Id": "episode-5", "Type": "Episode", "MediaSources": []],
            ["Id": "episode-6", "Type": "Episode", "MediaSources": [["Id": "../source"]]],
            ["Id": "season-1", "Type": "Season", "MediaSources": sources],
            ["Id": "episode-1", "Type": "Episode", "MediaSources": sources],
            ["Id": "episode-7", "Type": "Episode", "LocationType": "FileSystem", "IsMissing": false, "MediaSources": sources]
        ]
        XCTAssertEqual(EmbyDownloads.downloadableEpisodes(items).compactMap { $0["Id"] as? String }, ["episode-1", "episode-7"])
    }

    func testBatchDownloadRejectsUnpermittedQualityAndFileChoicesBeforeListingEpisodes() async throws {
        let base: [String: Any] = ["content_id": "series-1", "series": true, "batch_id": "batch-1"]
        for extra in [["quality": "2mbps"], ["file_id": 7], ["episode_id": "episode-1"], ["season_number": "2"]] as [[String: Any]] {
            let paths = LoadedRows()
            let adapter = stubbedAdapter { request in
                paths.append(request.url?.path ?? "")
                return (200, ["Policy": ["EnableContentDownloading": true, "EnableSyncTranscoding": false,
                                         "EnableVideoPlaybackTranscoding": false]])
            }
            do {
                _ = try await adapter.route(method: "POST", path: "/api/v1/downloads", query: [:], body: base.merging(extra) { _, new in new })
                XCTFail("A smaller batch quality needs transcode permission, and batches choose each episode's file")
            } catch EmbyError.unsupportedFeature { }
            XCTAssertEqual(paths.take(), ["/emby/Users/user-1"], "No episode listing or Sync job")
            testSession?.invalidateAndCancel()
        }
    }

    func testBatchEpisodesStreamTheChosenQualityWithoutConversion() throws {
        let adapter = stubbedAdapter { _ in XCTFail("Building registrations makes no requests"); return (500, [:]) }
        let sources: [[String: Any]] = [["Id": "source-1", "Size": 1234, "RunTimeTicks": 18_000_000_000]]
        let items: [[String: Any]] = [["Id": "episode-1", "Name": "One", "Type": "Episode", "MediaSources": sources]]
        let built = try EmbyDownloads.batchEpisodes(items, body: ["content_id": "series-1", "season_number": 1],
                                                    format: .twoMbps, adapter: adapter)
        let episode = try XCTUnwrap(built.first)
        XCTAssertEqual(StreamedTranscodeDownload.format(of: episode.entry), .twoMbps)
        XCTAssertEqual(episode.row["quality"] as? String, "2mbps")
        XCTAssertEqual(episode.row["fileSize"] as? Int64, StreamedTranscodeDownload.estimatedBytes(format: .twoMbps, durationSeconds: 1800))
        XCTAssertNil(episode.entry["syncJobID"], "A streamed episode needs no conversion job")
        let original = try XCTUnwrap(EmbyDownloads.batchEpisodes(items, body: ["content_id": "series-1"], adapter: adapter).first)
        XCTAssertNil(StreamedTranscodeDownload.format(of: original.entry))
        XCTAssertEqual(original.row["quality"] as? String, "original")
    }

    func testSeriesAndSeasonBatchesListPresentEpisodesInOneRequest() async throws {
        for season in [2, nil] as [Int?] {
            var listed: [[String: String]] = []
            let adapter = stubbedAdapter { request in
                let url = try XCTUnwrap(request.url)
                if url.path == "/emby/Users/user-1" { return (200, ["Policy": ["EnableContentDownloading": true]]) }
                XCTAssertEqual(url.path, "/emby/Shows/series-1/Episodes")
                listed.append(Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }))
                return (200, ["Items": [["Id": "episode-1", "Type": "Episode", "LocationType": "Virtual", "MediaSources": [["Id": "source-1"]]]]])
            }
            var body: [String: Any] = ["content_id": "series-1", "series": true, "quality": "original", "batch_id": "batch-1"]
            body["season_number"] = season
            do {
                _ = try await adapter.route(method: "POST", path: "/api/v1/downloads", query: [:], body: body)
                XCTFail("Only missing episodes leaves nothing to download")
            } catch EmbyDownloads.BatchError.noEpisodes { }
            XCTAssertEqual(listed.count, 1)
            let query = try XCTUnwrap(listed.first)
            XCTAssertEqual(query["Season"], season.map { String($0) })
            XCTAssertEqual(query["IsMissing"], "false")
            XCTAssertEqual(query["UserId"], "user-1")
            XCTAssertEqual(query["EnableUserData"], "true")
            XCTAssertEqual(query["Fields"], EmbyAdapter.fields)
            XCTAssertEqual(query["SortBy"], "ParentIndexNumber,IndexNumber")
            testSession?.invalidateAndCancel()
        }
        XCTAssertEqual(EmbyDownloads.BatchError.noEpisodes.localizedDescription, "No downloadable episodes were found.")
        XCTAssertEqual(EmbyDownloads.BatchError.alreadyDownloaded.localizedDescription, "All available episodes are already downloaded.")
    }

    /// Offline subtitle files keep the stream index, label and default flag
    /// the online sidecar uses, and WebVTT files are kept too.
    func testDownloadManifestKeepsServerSubtitleFiles() throws {
        let streams: [[String: Any]] = [
            ["Type": "Subtitle", "Index": 3, "Codec": "subrip", "IsExternal": true, "Language": "eng",
             "DisplayTitle": "English (SRT)", "IsDefault": true],
            ["Type": "Subtitle", "Index": 4, "Codec": "webvtt", "IsExternal": true, "Language": "fre"],
            ["Type": "Subtitle", "Index": 5, "Codec": "pgssub", "IsExternal": true],
            ["Type": "Subtitle", "Index": 6, "Codec": "subrip", "IsExternal": false],
        ]
        let items: [[String: Any]] = [["Id": "episode-1", "Name": "One", "Type": "Episode",
                                       "MediaSources": [["Id": "source-1", "Size": 1234, "MediaStreams": streams]]]]
        let built = try EmbyDownloads.batchEpisodes(items, body: ["content_id": "series-1", "series": true], adapter: adapter)
        let manifest = try XCTUnwrap(built.first?.entry["manifest"] as? [String: Any])
        let subtitles = try XCTUnwrap(manifest["subtitles"] as? [[String: Any]])
        XCTAssertEqual(subtitles.map { $0["index"] as? Int }, [3, 4], "Image and embedded subtitles aren't files to save")
        XCTAssertEqual(subtitles.map { $0["format"] as? String }, ["srt", "vtt"])
        XCTAssertEqual(subtitles[0]["title"] as? String, "English (SRT)")
        XCTAssertEqual(subtitles[0]["isDefault"] as? Bool, true)
        XCTAssertTrue((subtitles[1]["fetchUrl"] as? String)?.hasSuffix("/Subtitles/4/Stream.vtt") == true)
    }

    func testBatchEpisodesCarryTheRequestBatchIDInServerOrder() throws {
        let sources: [[String: Any]] = [["Id": "source-1", "Size": 1234]]
        let items: [[String: Any]] = [
            ["Id": "episode-2", "Name": "Two", "Type": "Episode", "MediaSources": sources],
            ["Id": "episode-3", "Type": "Episode", "MediaSources": sources],
            ["Id": "episode-1", "Name": "One", "Type": "Episode", "MediaSources": sources]
        ]
        let body: [String: Any] = ["content_id": "series-1", "series": true, "batch_id": "batch-1"]
        let built = try EmbyDownloads.batchEpisodes(items, body: body, adapter: adapter)
        XCTAssertEqual(built.map { $0.itemID }, ["episode-2", "episode-1"], "An episode without a title can't be mapped and is skipped")
        XCTAssertEqual(Set(built.map { $0.id }).count, 2)
        for episode in built {
            XCTAssertTrue(episode.id.hasPrefix("emby-"))
            XCTAssertEqual(episode.entry["itemID"] as? String, episode.itemID)
            let stored = try XCTUnwrap(episode.entry["row"] as? [String: Any])
            for row in [episode.row, stored] {
                XCTAssertEqual(row["id"] as? String, episode.id)
                XCTAssertEqual(row["contentId"] as? String, "series-1", "Episode rows name their series")
                XCTAssertEqual(row["episodeId"] as? String, episode.itemID)
                XCTAssertEqual(row["batchId"] as? String, "batch-1")
                XCTAssertEqual(row["status"] as? String, "ready")
                XCTAssertEqual(row["quality"] as? String, "original")
            }
        }
    }

    func testBatchRetriesUnfinishedStoredEpisodesAndSkipsTheRest() {
        func built(_ itemID: String) -> EmbyDownloads.BatchEpisode {
            let row: [String: Any] = ["id": "new-" + itemID, "episodeId": itemID, "status": "ready", "batchId": "batch-2"]
            let entry: [String: Any] = ["itemID": itemID, "row": row]
            return (itemID: itemID, id: "new-" + itemID, entry: entry, row: row)
        }
        func entry(_ id: String, _ itemID: String, _ status: String, deletionPending: Bool = false) -> [String: Any] {
            let row: [String: Any] = ["id": id, "episodeId": itemID, "status": status, "batchId": "batch-1"]
            return ["itemID": itemID, "deletionPending": deletionPending, "row": row]
        }
        let stored: [String: [String: Any]] = [
            "old-2": entry("old-2", "episode-2", "ready"),
            "old-3": entry("old-3", "episode-3", "downloading"),
            "old-4": entry("old-4", "episode-4", "ready", deletionPending: true),
            "old-5": entry("old-5", "episode-5", "preparing"),
            "old-6": entry("old-6", "episode-6", "completed"),
            "old-7a": entry("old-7a", "episode-7", "completed"),
            "old-7b": entry("old-7b", "episode-7", "downloading"),
            "old-7c": entry("old-7c", "episode-7", "ready")
        ]
        let result = EmbyDownloads.batchResult(built: (1...7).map { built("episode-\($0)") }, stored: stored)
        XCTAssertEqual(result.fresh.map { $0.id }, ["new-episode-1", "new-episode-4"], "A copy awaiting deletion doesn't count")
        XCTAssertEqual(result.fresh.map { $0.entry["itemID"] as? String }, ["episode-1", "episode-4"])
        XCTAssertEqual(result.rows.compactMap { $0["id"] as? String }, ["new-episode-1", "old-2", "old-3", "new-episode-4", "old-7b"],
                       "One row per episode in built order, reusing unfinished stored copies and skipping converting or completed ones")
        XCTAssertEqual(result.rows.compactMap { $0["status"] as? String }, Array(repeating: "ready", count: 5))
        XCTAssertEqual(result.rows.compactMap { $0["batchId"] as? String }, ["batch-2", "batch-1", "batch-1", "batch-2", "batch-1"])
        let skipped = EmbyDownloads.batchResult(built: [built("episode-5"), built("episode-6")], stored: stored)
        XCTAssertTrue(skipped.fresh.isEmpty)
        XCTAssertTrue(skipped.rows.isEmpty, "Nothing to return, so the request fails as already downloaded")
    }

    func testFilterRoutePagesBothEndpointsAndPreservesLibraryScope() async throws {
        let adapter = stubbedAdapter { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/Views") { return (200, ["Items": [["Id": "12"]]]) }
            let query = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
            XCTAssertEqual(query["ParentId"], "12")
            XCTAssertEqual(query["UserId"], "user-1")
            XCTAssertEqual(query["Limit"], "1000")
            XCTAssertEqual(query["Recursive"], "true")
            let start = try XCTUnwrap(Int(query["StartIndex"]!))
            XCTAssertLessThan(start, 2)
            let names = url.path.hasSuffix("/Genres") ? ["Action", "Drama"] : ["PG", "R"]
            return (200, ["Items": [["Name": names[min(start, 1)]]], "TotalRecordCount": 2])
        }
        let result = try await adapter.route(method: "GET", path: "/api/v1/catalog/filters", query: ["library_id": "12"], body: nil)
        let filters: CatalogFilters = try EmbyAdapter.decode(result)
        XCTAssertEqual(filters.genres, ["Action", "Drama"])
        XCTAssertEqual(filters.contentRatings, ["PG", "R"])
    }

    func testFilterRouteMapsHTTPFailuresAtEachStep() async throws {
        for (suffix, step) in [("/Views", "Library lookup"), ("/Genres", "Genres"), ("/OfficialRatings", "Ratings")] {
            let adapter = stubbedAdapter { request in
                if request.url!.path.hasSuffix(suffix) { return (503, [:]) }
                if request.url!.path.hasSuffix("/Views") { return (200, ["Items": [["Id": "12"]]]) }
                return (200, ["Items": [], "TotalRecordCount": 0])
            }
            do {
                _ = try await adapter.route(method: "GET", path: "/api/v1/catalog/filters", query: ["library_id": "12"], body: nil)
                XCTFail("Expected a filter request failure")
            } catch EmbyError.filterRequestFailed(let actualStep, let status) {
                XCTAssertEqual(actualStep, step)
                XCTAssertEqual(status, 503)
            }
            testSession?.invalidateAndCancel()
        }
    }

    func testFilterRouteRejectsMissingItems() async throws {
        let adapter = stubbedAdapter { _ in (200, ["TotalRecordCount": 1]) }
        do {
            _ = try await adapter.route(method: "GET", path: "/api/v1/catalog/filters", query: [:], body: nil)
            XCTFail("Expected an invalid response")
        } catch EmbyError.invalidResponse {}
    }

    func testFilterRouteStopsEmptyPageDespiteInflatedTotal() async throws {
        let adapter = stubbedAdapter { _ in (200, ["Items": [], "TotalRecordCount": Int.max]) }
        let raw = try await adapter.route(method: "GET", path: "/api/v1/catalog/filters", query: [:], body: nil)
        let filters: CatalogFilters = try EmbyAdapter.decode(raw)
        XCTAssertTrue(filters.genres.isEmpty)
        XCTAssertTrue(filters.contentRatings.isEmpty)
    }

    func testFilterRouteBoundsRowsAndShortPages() async throws {
        for (pageSize, expectedRequests) in [(1000, 10), (1, 100), (10_001, 1)] {
            var requests = 0
            let adapter = stubbedAdapter { _ in
                requests += 1
                guard requests <= expectedRequests else { throw URLError(.badServerResponse) }
                return (200, ["Items": Array(repeating: ["Name": "Drama"], count: pageSize), "TotalRecordCount": Int.max])
            }
            do {
                _ = try await adapter.route(method: "GET", path: "/api/v1/catalog/filters", query: [:], body: nil)
                XCTFail("Expected the paging bound to reject the response")
            } catch EmbyError.invalidResponse {}
            XCTAssertEqual(requests, expectedRequests)
            testSession?.invalidateAndCancel()
        }
    }

    func testFilterRouteAcceptsExactlyTenThousandRows() async throws {
        let adapter = stubbedAdapter { request in
            if request.url!.path.hasSuffix("/OfficialRatings") { return (200, ["Items": []]) }
            return (200, ["Items": Array(repeating: ["Name": "Drama"], count: 1000), "TotalRecordCount": 10_000])
        }
        let raw = try await adapter.route(method: "GET", path: "/api/v1/catalog/filters", query: [:], body: nil)
        let filters: CatalogFilters = try EmbyAdapter.decode(raw)
        XCTAssertEqual(filters.genres, ["Drama"])
    }

    func testSupplementalNextUpPreservesLoadedSectionsOnHTTPNetworkAndMalformedResponse() async throws {
        let sections: [[String: Any]] = [["id": "resume", "sectionType": "continue_watching", "items": []]]
        for failure in 0..<3 {
            let adapter = stubbedAdapter { _ in
                if failure == 0 { throw URLError(.notConnectedToInternet) }
                if failure == 1 { return (200, []) }
                return (503, [:])
            }
            let result = try await adapter.supplyingCombinedNextUp(sections, enabled: true)
            XCTAssertTrue(NSArray(array: result).isEqual(to: sections))
            testSession?.invalidateAndCancel()
        }
    }

    func testSupplementalNextUpPreservesCancellationAndSignInFailure() async throws {
        for cancelled in [false, true] {
            let adapter = stubbedAdapter { _ in
                if cancelled { throw URLError(.cancelled) }
                return (401, [:])
            }
            do {
                _ = try await adapter.supplyingCombinedNextUp([], enabled: true)
                XCTFail("Expected cancellation or sign-in failure")
            } catch EmbyError.signInRequired {
                XCTAssertFalse(cancelled)
            } catch let error as URLError {
                XCTAssertTrue(cancelled)
                XCTAssertEqual(error.code, .cancelled)
            }
            testSession?.invalidateAndCancel()
        }
    }

    func testSupplementalNextUpOnlyLoadsWhenNeeded() async throws {
        var requests = 0
        let adapter = stubbedAdapter { request in
            requests += 1
            XCTAssertEqual(request.url?.path, "/emby/Shows/NextUp")
            return (200, ["Items": [], "TotalRecordCount": 0])
        }
        let existing: [[String: Any]] = [["id": "next", "sectionType": "next_up"]]
        let disabled = try await adapter.supplyingCombinedNextUp([], enabled: false)
        let unchanged = try await adapter.supplyingCombinedNextUp(existing, enabled: true)
        XCTAssertTrue(disabled.isEmpty)
        XCTAssertTrue(NSArray(array: unchanged).isEqual(to: existing))
        XCTAssertEqual(requests, 0)
        let loaded = try await adapter.supplyingCombinedNextUp([], enabled: true)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(loaded.last?["sectionType"] as? String, "next_up")
    }


    private var adapter: EmbyAdapter {
        EmbyAdapter(connection:EmbyConnection(serverURL:"https://media.example.test",token:nil,userID:"user-1",identity:nil))
    }

    func testFilterOptionsDecodeNamesAndStringValues() throws {
        let raw: [String: Any] = [
            "Genres": ["Drama", ["Name": "Action"], "Drama"],
            "OfficialRatings": [["Name": "PG"], "R"]
        ]
        let filters: CatalogFilters = try EmbyAdapter.decode(EmbyAdapter.catalogFilterOptions(raw))
        XCTAssertEqual(filters.genres, ["Action", "Drama"])
        XCTAssertEqual(filters.contentRatings, ["PG", "R"])
        let empty: CatalogFilters = try EmbyAdapter.decode(EmbyAdapter.catalogFilterOptions([:]))
        XCTAssertTrue(empty.genres.isEmpty)
    }

    func testServerAddressPreservesProxyPrefixAndAvoidsDuplicateAPIPrefix() throws {
        XCTAssertEqual(try EmbyConnection.url(serverURL:"https://media.example.test:443/proxy",path:"/Users/AuthenticateByName").absoluteString,
                       "https://media.example.test:443/proxy/emby/Users/AuthenticateByName")
        XCTAssertEqual(try EmbyConnection.url(serverURL:"https://media.example.test/emby/",path:"/System/Info/Public").path,"/emby/System/Info/Public")
        XCTAssertEqual(try EmbyConnection.url(serverURL:"https://media.example.test",path:"/Items",query:["SearchTerm":"a&b #c"]).query,"SearchTerm=a%26b%20%23c")
    }

    func testRejectsCredentialURLsAndPathInjection() {
        for base in ["file:///tmp/server", "https://user:password@media.example.test", "https://media.example.test?api_key=secret"] {
            XCTAssertThrowsError(try EmbyConnection.url(serverURL:base,path:"/Items"))
        }
        for path in ["//other.example.test/Items", "/../Users", "https://other.example.test/Items"] {
            XCTAssertThrowsError(try EmbyConnection.url(serverURL:"https://media.example.test",path:path))
        }
        for id in ["", "../1", "1?token=x", "1/2", "%2f"] { XCTAssertThrowsError(try EmbyConnection.id(id)) }
    }

    func testProviderNamespacesKeepExistingServerIdentity() {
        XCTAssertEqual(MediaServerProvider.forServerID("existing-id"),.silo)
        XCTAssertEqual(MediaServerProvider.forServerID("emby:existing-id"),.emby)
        XCTAssertEqual(EmbyAdapter.numberID("12345"),12345)
        XCTAssertEqual(EmbyAdapter.numberID("source-a"),EmbyAdapter.numberID("source-a"))
        XCTAssertNotEqual(EmbyAdapter.numberID("source-a"),EmbyAdapter.numberID("source-b"))
    }

    func testRuntimeRejectsOutOfRangeJSONNumbersWithoutTrapping() throws {
        for value in ["1e100", "1e308", "5.5340232221128655e27"] {
            let json = Data("{\"Id\":\"1\",\"Name\":\"Movie\",\"Type\":\"Movie\",\"RunTimeTicks\":\(value)}".utf8)
            let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
            XCTAssertThrowsError(try adapter.item(raw)) { error in
                guard case EmbyError.invalidResponse = error else { return XCTFail("Unexpected error: \(error)") }
            }
        }
    }

    func testRuntimePreservesOrdinaryFractionalMissingAndLargeIntegerTicks() throws {
        for (ticks, minutes) in [(0.0, 0), (-100.0, 0), (899_000_000.0, 1), (Double(Int64.max), 15_372_286_728)] {
            let mapped = try adapter.item(["Id": "1", "Name": "Movie", "Type": "Movie", "RunTimeTicks": ticks])
            XCTAssertEqual(mapped["runtime"] as? Int, minutes)
        }
        let missing = try adapter.item(["Id": "1", "Name": "Movie", "Type": "Movie"])
        XCTAssertEqual(missing["runtime"] as? Int, 0)
    }

    func testEpisodeMappingDecodesExistingScreensAndConvertsTicks() throws {
        let raw: [String:Any] = ["Id":"123", "Name":"Episode", "Type":"Episode", "SeriesId":"456", "SeriesName":"Series",
            "ParentIndexNumber":2,"IndexNumber":3,"RunTimeTicks":36_000_000_000 as Int64,
            "UserData":["PlaybackPositionTicks":900_000_000,"Played":false,"IsFavorite":true],
            "ImageTags":["Primary":"tag-a"],"MediaSources":[["Id":"source-a","Container":"mkv","RunTimeTicks":36_000_000_000 as Int64,
                "MediaStreams":[["Type":"Video","Index":0,"Codec":"hevc","Height":2160],
                                ["Type":"Audio","Index":2,"Codec":"aac","Language":"eng"],
                                ["Type":"Audio","Index":4,"Codec":"flac","Language":"eng"],
                                ["Type":"Subtitle","Index":6,"Codec":"srt","IsExternal":true]]]]]
        let mapped = try adapter.item(raw)
        let browse: BrowseItem = try EmbyAdapter.decode(mapped)
        let section: SectionItem = try EmbyAdapter.decode(mapped)
        let detail: ItemDetail = try EmbyAdapter.decode(mapped)
        let watch: WatchDetail = try EmbyAdapter.decode(mapped)
        let episode: EpisodeListItem = try EmbyAdapter.decode(mapped)
        XCTAssertEqual(browse.runtime,60)
        XCTAssertEqual(section.positionSeconds,90)
        XCTAssertEqual(detail.seriesId,"456")
        XCTAssertEqual(episode.episodeNumber,3)
        XCTAssertEqual(watch.versions[0].audioTracks?.compactMap(\.index),[0,1])
        XCTAssertEqual(watch.versions[0].subtitleTracks?.first?.index,6)
        XCTAssertEqual(watch.versions[0].duration,3600)
        XCTAssertTrue(browse.userState?.isFavorite == true)
        XCTAssertFalse(browse.posterUrl?.contains("api_key") == true)
    }

    func testMinimalMovieAndSeasonHaveRequiredFields() throws {
        let movie = try adapter.item(["Id":"1","Name":"Movie","Type":"Movie"])
        let watch: WatchDetail = try EmbyAdapter.decode(movie)
        XCTAssertEqual(watch.versions.count,0)
        let season: Season = try EmbyAdapter.decode(adapter.item(["Id":"2","Name":"Specials","Type":"Season","IndexNumber":0,"RecursiveItemCount":4]))
        XCTAssertEqual(season.seasonNumber,0)
        XCTAssertEqual(season.episodeCount,4)
    }

    func testProgressTicksAreBounded() {
        XCTAssertEqual(EmbyPlayback.ticks(90.25),902_500_000)
        XCTAssertEqual(EmbyPlayback.ticks(-1),0)
        XCTAssertEqual(EmbyPlayback.ticks(.nan),0)
        XCTAssertEqual(EmbyPlayback.ticks(.infinity),0)
        XCTAssertEqual(EmbyPlayback.ticks(.greatestFiniteMagnitude),Int64.max)
    }

    func testUnsupportedServerFeatureDoesNotSendSiloRequest() async throws {
        do {
            _ = try await adapter.route(method:"POST",path:"/api/v1/playback/start",query:[:],body:[:])
            XCTFail("A Silo playback route must not reach Emby")
        } catch EmbyError.unsupportedFeature { }
    }
    func testSubtitleSettingsReachWatchAndSeriesOverridesWin() throws {
        let raw: [String:Any] = ["Id":"1","Name":"Movie","Type":"Movie"]
        let prefs: [String:Any] = ["playback.subtitle_language":"eng","playback.subtitle_mode":"always","playback.show_forced_subtitles":true]
        let watch: WatchDetail = try EmbyAdapter.decode(adapter.watch(raw,preferences:prefs))
        XCTAssertEqual(watch.effectiveSubtitleLanguage,"eng")
        XCTAssertEqual(watch.effectiveSubtitleMode,"always")
        XCTAssertEqual(watch.effectiveShowForcedSubtitles,true)
        let overridden: WatchDetail = try EmbyAdapter.decode(adapter.watch(raw,preferences:prefs,subtitle:["subtitle_mode":"off","show_forced_subtitles":false]))
        XCTAssertEqual(overridden.effectiveSubtitleMode,"off")
        XCTAssertEqual(overridden.effectiveShowForcedSubtitles,false)
    }

    func testSubtitlePreferencesPersistAndDeviceOverridesCanBeRemoved() async throws {
        let suite = "Vivid.EmbyTests." + UUID().uuidString
        // UserDefaults is thread-safe but not marked Sendable; the test reads
        // the suite while the preferences actor also holds it.
        nonisolated(unsafe) let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        defaults.set(try JSONSerialization.data(withJSONObject: [
            "nav.shortcuts.profile": ["key": "nav.shortcuts", "value": ["items": []]]
        ]), forKey: "account-a")
        let store = EmbyLocalPreferences(defaults:defaults)
        let capabilities = try await store.apply(storageKey: "account-a", user: "user", method: "GET",
            path: ["capabilities"], query: [:], body: [:]) as? [String: Any]
        XCTAssertEqual(capabilities?["definition_count"] as? Int, EmbyLocalPreferences.contractDefaults.count)
        XCTAssertNil(EmbyLocalPreferences.contractDefaults["nav.shortcuts"])

        let path = ["api","v1","settings","values","playback.subtitle_language"]
        _ = try await store.apply(storageKey:"account-a",user:"user",method:"PUT",path:path,query:["scope":"profile"],body:["value":"eng"])
        _ = try await store.apply(storageKey:"account-a",user:"user",method:"PUT",path:path,query:["scope":"profile_device"],body:["value":"fra"])
        let migrated = try XCTUnwrap(defaults.data(forKey: "account-a"))
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: migrated) as? [String: Any])
        XCTAssertNil(rows["nav.shortcuts.profile"])
        let reopened = EmbyLocalPreferences(defaults:defaults)
        func effective(_ account: String) async throws -> String? {
            let result = try await reopened.apply(storageKey:account,user:"user",method:"GET",path:["effective"],query:["keys":"playback.subtitle_language"],body:[:]) as? [String:Any]
            return (result?["settings"] as? [[String:Any]])?.first?["value"] as? String
        }
        let device = try await effective("account-a")
        XCTAssertEqual(device,"fra")
        let otherAccount = try await effective("account-b")
        XCTAssertNil(otherAccount)
        _ = try await reopened.apply(storageKey:"account-a",user:"user",method:"DELETE",path:path,query:["scope":"profile_device"],body:[:])
        let inherited = try await effective("account-a")
        XCTAssertEqual(inherited,"eng")
    }

    /// When Emby doesn't confirm drawing a PGS pick in, playback goes on with
    /// its first answer, without subtitles, rather than failing.
    @MainActor
    func testAnUnconfirmedBurnInPlaysTheFirstTranscodeWithoutIt() async throws {
        var bodies: [[String:Any]] = []
        let media: [String:Any] = ["Id":"source-1","Container":"mkv","RunTimeTicks":6_000_000_000,
            "SupportsDirectPlay":false,"SupportsTranscoding":true,
            "MediaStreams":[["Type":"Video","Index":0,"Codec":"h264","Width":1920,"Height":1080],
                            ["Type":"Audio","Index":1,"Codec":"aac"],
                            ["Type":"Subtitle","Index":2,"Codec":"PGSSUB","Language":"eng"]]]
        let adapter = stubbedAdapter { request in
            guard request.url!.path.hasSuffix("/PlaybackInfo") else { return (200, [:]) }
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            bodies.append(body)
            let index = body["SubtitleStreamIndex"] as? Int ?? -1
            var playable = media
            playable["TranscodingUrl"] = "/videos/item-1/master.m3u8?MediaSourceId=source-1&TranscodeReasons=ContainerNotSupported"
                + (index < 0 ? "" : "&SubtitleStreamIndex=\(index)&SubtitleMethod=Hls")
                + "&api_key=secret&ApiKey=secret"
            return (200, ["MediaSources":[playable],"PlaySessionId":index < 0 ? "probe" : "unconfirmed"])
        }
        let raw: [String:Any] = ["Id":"item-1","Name":"Example","Type":"Movie","MediaSources":[media]]
        let detail: WatchDetail = try EmbyAdapter.decode(adapter.watch(raw, preferences:[:]))
        let metadata = EmbyPlayback.Metadata(connection:adapter.connection,raw:raw,detail:detail)
        let version = try XCTUnwrap(detail.versions.first)
        let (prepared, playback) = try await EmbyPlayback.prepare(metadata:metadata,detail:detail,version:version,start:0,
            audioOrdinal:0,subtitleIndex:nil,bitrateKbps:nil,quality:nil,
            burnInSubtitleIndex:ServerSubtitleBurnIn.bitmapStreamIndex(2, in: version))
        XCTAssertEqual(bodies.map { $0["SubtitleStreamIndex"] as? Int }, [-1, 2])
        XCTAssertEqual(prepared.session.sessionId, "probe")
        XCTAssertNil(playback.subtitleIndex)
        // Emby's `TranscodingUrl` is relative to its `/emby` base.
        XCTAssertEqual(playback.stream.url.path, "/emby/videos/item-1/master.m3u8")
        let query = try XCTUnwrap(playback.stream.url.query)
        XCTAssertFalse(query.lowercased().contains("api_key"))
        XCTAssertFalse(query.lowercased().contains("apikey"))
        let items = try XCTUnwrap(URLComponents(url: playback.stream.url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertFalse(items.contains { StreamRequest.credentialQueryNames.contains($0.name.lowercased()) })
        XCTAssertEqual(prepared.transcodeSubtitles, ServerTranscodeSubtitles(burnedIndex: nil, failedIndex: 2, copiesVideo: true))
        XCTAssertEqual(prepared.conversionReason, .fileFormat)
        XCTAssertEqual(prepared.serverHLSDelivery, PlaybackProtocolV3.PlanDelivery.remuxHLS)
        XCTAssertEqual(prepared.session.subtitleUrls?.count, 0)
    }

    /// The playback request asks for fragmented MP4 HLS from Emby 4.7.0.16,
    /// and MPEG-TS from an older server or one whose version can't be read.
    @MainActor
    func testPlaybackAsksForFragmentedMP4FromEmby4_7_0_16() async throws {
        func container(version: String?, refusal: Int = 500) async throws -> String? {
            var bodies: [[String: Any]] = []
            let media: [String: Any] = ["Id": "source-1", "Container": "mkv", "RunTimeTicks": 6_000_000_000,
                "SupportsDirectPlay": false, "SupportsTranscoding": true,
                "MediaStreams": [["Type": "Video", "Index": 0, "Codec": "h264", "Width": 1920, "Height": 1080],
                                 ["Type": "Audio", "Index": 1, "Codec": "aac"]]]
            let adapter = stubbedAdapter { request in
                if request.url!.path == "/emby/System/Info/Public" {
                    guard let version else { return (refusal, [:]) }
                    return (200, ["Id": "server", "Version": version])
                }
                guard request.url!.path.hasSuffix("/PlaybackInfo") else { return (200, [:]) }
                bodies.append(try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]))
                var playable = media
                playable["TranscodingUrl"] = "/videos/item-1/master.m3u8?MediaSourceId=source-1"
                return (200, ["MediaSources": [playable], "PlaySessionId": "session"])
            }
            let raw: [String: Any] = ["Id": "item-1", "Name": "Example", "Type": "Movie", "MediaSources": [media]]
            let detail: WatchDetail = try EmbyAdapter.decode(adapter.watch(raw, preferences: [:]))
            let metadata = EmbyPlayback.Metadata(connection: adapter.connection, raw: raw, detail: detail)
            _ = try await EmbyPlayback.prepare(metadata: metadata, detail: detail, version: XCTUnwrap(detail.versions.first),
                                               start: 0, audioOrdinal: 0, subtitleIndex: nil, bitrateKbps: nil, quality: nil)
            let profile = try XCTUnwrap(bodies.first?["DeviceProfile"] as? [String: Any])
            let transcodes = try XCTUnwrap(profile["TranscodingProfiles"] as? [[String: Any]])
            XCTAssertEqual(transcodes.count, 1)
            XCTAssertEqual(transcodes.first?["Protocol"] as? String, "hls")
            return transcodes.first?["Container"] as? String
        }
        let current = try await container(version: "4.9.1.90")
        XCTAssertEqual(current, "m4s,ts")
        let older = try await container(version: "4.7.0.15")
        XCTAssertEqual(older, "ts")
        let unknown = try await container(version: nil)
        XCTAssertEqual(unknown, "ts")
        // A Jellyfin server saved as an Emby account answers with its own
        // version, and keeps MPEG-TS rather than Emby's `m4s`.
        let jellyfin = try await container(version: "10.10.3")
        XCTAssertEqual(jellyfin, "ts")
        // A proxy refusing the lookup doesn't stop playback; that the sign-in
        // survives is checked in `testRefusedVersionLookupKeepsTheSignIn`.
        let refused = try await container(version: nil, refusal: 401)
        XCTAssertEqual(refused, "ts")
    }

    func testQualityAndHDRPreferencesConstrainEmbyNegotiation() {
        let source: [String:Any] = ["MediaStreams":[["Type":"Video","Height":2160,"VideoRange":"HDR10"]]]
        var limited: [String:Any] = ["EnableDirectPlay":true,"DeviceProfile":["TranscodingProfiles":[["Type":"Video"]]]]
        EmbyPlayback.applyPlaybackLimits(to:&limited,source:source,quality:"720p",hdr:true,dolbyVision:true,device:.declared)
        XCTAssertEqual(limited["EnableDirectPlay"] as? Bool,false)
        XCTAssertEqual(limited["AllowVideoStreamCopy"] as? Bool,false)
        let profile = limited["DeviceProfile"] as? [String:Any]
        XCTAssertEqual((profile?["TranscodingProfiles"] as? [[String:Any]])?.first?["MaxHeight"] as? Int,720)
        var sdr: [String:Any] = ["EnableDirectPlay":true]
        EmbyPlayback.applyPlaybackLimits(to:&sdr,source:source,quality:"auto",hdr:false,dolbyVision:true,device:.declared)
        XCTAssertEqual(sdr["EnableDirectPlay"] as? Bool,false)
        var original: [String:Any] = ["EnableDirectPlay":true]
        EmbyPlayback.applyPlaybackLimits(to:&original,source:source,quality:"original",hdr:true,dolbyVision:true,device:.declared)
        XCTAssertEqual(original["EnableDirectPlay"] as? Bool,true)
    }

    func testHomeSectionPreservesServerIdentityAndTitle() throws {
        let mapped = adapter.homeSection(["Id":"custom-row","Name":"My chosen row","SectionType":"Resume"],catalog:["items":[],"total":0])
        let row: ResolvedSection = try EmbyAdapter.decode(mapped)
        XCTAssertEqual(row.id,"custom-row")
        XCTAssertEqual(row.title,"My chosen row")
        XCTAssertEqual(row.sectionType,"continue_watching")
        XCTAssertTrue(row.items.isEmpty)
    }

    func testEmbyCollectionsBecomePosterCardsAndExcludeNavigationFolders() throws {
        XCTAssertNil(adapter.collection(["Id":"1","Name":"Movies","Type":"CollectionFolder"]))
        XCTAssertNil(adapter.collection(["Id":"2","Name":"Playlist","Type":"Playlist"]))
        let mapped = try XCTUnwrap(adapter.collection(["Id":"3","Name":"Film collection","Type":"BoxSet","ChildCount":4,"ImageTags":["Primary":"poster-tag"]]))
        let card: LibraryCollection = try EmbyAdapter.decode(mapped)
        XCTAssertEqual(card.id,"3")
        XCTAssertEqual(card.name,"Film collection")
        XCTAssertEqual(card.itemCount,4)
        XCTAssertEqual(card.kind,.regular)
        XCTAssertNotNil(card.posterUrl)
    }

    func testCollectionListsAskForCountsOnlyWhenRequested() async throws {
        var requests: [[String: String]] = []
        let adapter = stubbedAdapter { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            requests.append(Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") }))
            return (200, ["Items": [["Id": "3", "Name": "Film collection", "Type": "BoxSet", "ChildCount": 4]], "TotalRecordCount": 1])
        }
        _ = try await adapter.route(method: "GET", path: "/api/v1/collections", query: [:], body: nil)
        _ = try await adapter.route(method: "GET", path: "/api/v1/collections", query: ["counts": "true"], body: nil)
        XCTAssertEqual(requests.count, 2)
        XCTAssertNil(requests[0]["Fields"], "Counting each collection's titles is what makes Emby slow")
        XCTAssertEqual(requests[1]["Fields"], "ChildCount")
        XCTAssertEqual(requests.map { $0["IncludeItemTypes"] }, ["BoxSet", "BoxSet"])
    }

    func testSeasonTabsExcludeEpisodeRecordsAndPreserveCounts() throws {
        let rows: [[String:Any]] = [
            ["Id":"season-4","Name":"Gone Tomorrow","Type":"Season","IndexNumber":4,"ChildCount":8],
            ["Id":"episode-1","Name":"Pilot","Type":"Episode","IndexNumber":1,"ParentIndexNumber":1],
            ["Id":"season-0","Name":"Behind the Scenes","Type":"Season","IndexNumber":0,"ChildCount":2]]
        let response: SeasonsResponse = try EmbyAdapter.decode(["seasons":adapter.seasonRows(rows)])
        XCTAssertEqual(response.seasons.map(\.contentId),["season-4","season-0"])
        XCTAssertEqual(response.seasons.map(\.title),["Season 4","Specials"])
        XCTAssertEqual(response.seasons.map(\.episodeCount),[8,2])
        XCTAssertEqual(response.seasons.last?.isSpecials,true)
    }

    func testCroppedVersionsUseDisplayResolutionClass() throws {
        for (width,height,expected) in [(3840,1606,"2160p"),(1920,802,"1080p"),(1280,534,"720p"),(1920,1080,"1080p")] {
            let raw: [String:Any] = ["Id":"source","MediaStreams":[["Type":"Video","Width":width,"Height":height]]]
            let version: FileVersion = try EmbyAdapter.decode(adapter.version(raw))
            XCTAssertEqual(version.resolution,expected)
            XCTAssertEqual(version.videoTracks?.first?.height,height)
            XCTAssertEqual(version.videoTracks?.first?.width,width)
        }
    }

    func testHomeUsesLegacyEndpointsBefore41004() {
        XCTAssertFalse(EmbyAdapter.usesServerHomeSections(version:"4.9.5.0"))
        XCTAssertFalse(EmbyAdapter.usesServerHomeSections(version:"4.10.0.3"))
        XCTAssertTrue(EmbyAdapter.usesServerHomeSections(version:"4.10.0.4"))
        XCTAssertTrue(EmbyAdapter.usesServerHomeSections(version:"4.11.0.0"))
    }

    func testCollectionDisplayOrderNeedsEmby48016() {
        XCTAssertFalse(EmbyAdapter.sortsCollectionsByDisplayOrder(version:""))
        XCTAssertFalse(EmbyAdapter.sortsCollectionsByDisplayOrder(version:"4.7.14.0"))
        XCTAssertFalse(EmbyAdapter.sortsCollectionsByDisplayOrder(version:"4.8.0.15"))
        XCTAssertTrue(EmbyAdapter.sortsCollectionsByDisplayOrder(version:"4.8.0.16"))
        XCTAssertTrue(EmbyAdapter.sortsCollectionsByDisplayOrder(version:"4.10.0.40"))
    }

    func testLastEpisodeSortsMapToEmbySeriesSorts() async throws {
        func sortBy(_ sort: String, version: String) async throws -> [String?] {
            var sent: [String?] = []
            let adapter = stubbedAdapter { request in
                let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                if components.path == "/emby/System/Info/Public" { return (200, ["Id": "server", "Version": version]) }
                let query = components.queryItems ?? []
                sent.append(query.first { $0.name == "SortBy" }?.value)
                XCTAssertEqual(query.first { $0.name == "IncludeItemTypes" }?.value, "Series")
                return (200, ["Items": [], "TotalRecordCount": 0])
            }
            _ = try await adapter.catalog(["source": "query", "type": "series", "sort": sort, "order": "desc"])
            return sent
        }
        let released = try await sortBy("last_air_date", version: "4.10.2.0")
        XCTAssertEqual(released, ["LastContentPremiereDate,SortName"])
        let older = try await sortBy("last_air_date", version: "4.9.0.16")
        XCTAssertEqual(older, ["DateLastContentAdded,SortName"], "Before 4.9.0.17 it falls back to the newest episode's arrival")
        let added = try await sortBy("latest_episode_added", version: "4.7.14.0")
        XCTAssertEqual(added, ["DateLastContentAdded,SortName"])
    }

    func testCollectionsFollowEachCollectionsDisplayOrder() async throws {
        var version: String? = "4.10.0.40"
        var requests: [[String: String]] = []
        let adapter = stubbedAdapter { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            if components.path == "/emby/System/Info/Public" {
                guard let version else { return (500, [:]) }
                return (200, ["Id": "server", "Version": version])
            }
            XCTAssertEqual(components.path, "/emby/Users/user-1/Items")
            requests.append(Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") }))
            return (200, ["Items": [], "TotalRecordCount": 0])
        }
        func load() async throws {
            _ = try await adapter.catalog(["source": "library_collection", "collection_id": "12345", "offset": "60", "limit": "60"])
            _ = try await adapter.route(method: "GET", path: "/api/v1/collections/12345/items", query: [:], body: nil)
        }

        try await load()
        XCTAssertEqual(requests.count, 2)
        for query in requests {
            XCTAssertEqual(query["ParentId"], "12345")
            XCTAssertEqual(query["Recursive"], "false")
            XCTAssertEqual(query["GroupItemsIntoCollections"], "false")
            XCTAssertEqual(query["SortBy"], "DisplayOrder")
            XCTAssertNil(query["SortOrder"], "The collection's display order sets the direction")
        }
        XCTAssertEqual(requests.first?["StartIndex"], "60")
        XCTAssertEqual(requests.first?["Fields"], EmbyAdapter.browseFields)

        for older in ["4.7.14.0", ""] {
            version = older
            requests.removeAll()
            try await load()
            XCTAssertEqual(requests.count, 2)
            XCTAssertTrue(requests.allSatisfy { $0["SortBy"] == nil && $0["SortOrder"] == nil }, "version \"\(older)\"")
        }

        // A page in a different order would repeat or skip titles, so a failed check fails the page.
        version = nil
        requests.removeAll()
        do {
            _ = try await adapter.catalog(["source": "library_collection", "collection_id": "12345", "offset": "60", "limit": "60"])
            XCTFail("A failed version check must not load the page in another order")
        } catch {}
        XCTAssertTrue(requests.isEmpty)
    }

    func testLegacyHomePreservesConfiguredOrderAndDisabledRows() {
        let settings: [String:Any] = ["homesection0":"collections","homesection1":"nextup","homesection2":"resume","homesection3":"none","homesection4":"none","homesection5":"none","homesection6":"none"]
        XCTAssertEqual(EmbyAdapter.legacyHomeSectionTypes(settings:settings),["collections","nextup","resume"])
    }

    /// Emby's chapters come from the item's main file, so only versions of
    /// the same cut get its markers.
    func testChapterMarkersOnlyReachTheSameCut() throws {
        let item: [String: Any] = ["RunTimeTicks": 60_000_000_000, "MediaSources": [
            ["Id": "main", "RunTimeTicks": 60_000_000_000],
            ["Id": "uhd", "RunTimeTicks": 60_015_000_000],
            ["Id": "extended", "RunTimeTicks": 72_000_000_000],
            ["Id": "unknown"],
        ]]
        let sources = EmbyAdapter.versionSources(item, duration: 6_000)
        XCTAssertEqual(sources.map { $0.source["Id"] as? String }, ["main", "uhd", "extended", "unknown"])
        XCTAssertEqual(sources.map(\.usesItemChapters), [true, true, false, false])

        let single: [String: Any] = ["RunTimeTicks": 60_000_000_000, "MediaSources": [["Id": "only", "RunTimeTicks": 72_000_000_000]]]
        XCTAssertEqual(EmbyAdapter.versionSources(single, duration: 6_000).map(\.usesItemChapters), [true],
                       "A single version always gets the item's markers")
        XCTAssertTrue(EmbyAdapter.versionSources(["MediaSources": "bad"], duration: 6_000).isEmpty)

        // Through the item builder: the extended cut gets no markers.
        let chapters: [[String: Any]] = [
            ["Name": "Intro", "StartPositionTicks": 300_000_000, "MarkerType": "IntroStart"],
            ["Name": "Intro End", "StartPositionTicks": 1_200_000_000, "MarkerType": "IntroEnd"],
            ["Name": "Credits", "StartPositionTicks": 55_000_000_000, "MarkerType": "CreditsStart"],
        ]
        let raw: [String: Any] = ["Id": "movie", "Name": "Example", "Type": "Movie", "RunTimeTicks": 60_000_000_000,
                                  "Chapters": chapters, "MediaSources": [
                                      ["Id": "main", "RunTimeTicks": 60_000_000_000],
                                      ["Id": "extended", "RunTimeTicks": 72_000_000_000]]]
        let versions = try XCTUnwrap(adapter.item(raw, watchlist: [])["versions"] as? [[String: Any]])
        let decoded: [FileVersion] = try versions.map { try EmbyAdapter.decode($0) }
        XCTAssertEqual(decoded.map(\.intro), [TimeRange(start: 30, end: 120), nil])
        XCTAssertEqual(decoded.map(\.credits), [TimeRange(start: 5500, end: 6000), nil])
    }

    func testChapterMarkersBecomeTheVersionsSkipMarkers() throws {
        let chapters: [[String: Any]] = [
            ["Name": "Chapter 1", "StartPositionTicks": 0, "MarkerType": "Chapter"],
            ["Name": "Intro", "StartPositionTicks": 300_000_000, "MarkerType": "IntroStart"],
            ["Name": "Intro End", "StartPositionTicks": 1_200_000_000, "MarkerType": "IntroEnd"],
            ["Name": "Credits", "StartPositionTicks": 24_000_000_000, "MarkerType": "CreditsStart"],
        ]
        let raw: [String: Any] = ["Id": "source", "RunTimeTicks": 25_000_000_000]
        let version: FileVersion = try EmbyAdapter.decode(adapter.version(raw, chapters: chapters))
        XCTAssertEqual(version.intro, TimeRange(start: 30, end: 120))
        XCTAssertEqual(version.credits, TimeRange(start: 2400, end: 2500), "Credits run to the end of the file")
        XCTAssertNil(version.recap)
        let plain: FileVersion = try EmbyAdapter.decode(adapter.version(raw, chapters: [chapters[0], chapters[1]]))
        XCTAssertNil(plain.intro, "An intro start with nothing after it is no marker")
        let nextChapter: [String: Any] = ["Name": "Chapter 2", "StartPositionTicks": 900_000_000, "MarkerType": "Chapter"]
        let unended: FileVersion = try EmbyAdapter.decode(
            adapter.version(raw, chapters: [chapters[0], chapters[1], nextChapter]))
        XCTAssertEqual(unended.intro, TimeRange(start: 30, end: 90), "Without an IntroEnd the intro runs to the next chapter")
        let distantChapter: [String: Any] = ["Name": "Chapter 2", "StartPositionTicks": 6_000_000_000, "MarkerType": "Chapter"]
        let distant: FileVersion = try EmbyAdapter.decode(
            adapter.version(raw, chapters: [chapters[0], chapters[1], distantChapter]))
        XCTAssertNil(distant.intro, "A next chapter minutes away never becomes the intro's end")
        XCTAssertNil(plain.credits)
    }

    func testOneNullProviderIDKeepsTheOthers() throws {
        let value = try adapter.item([
            "Id": "series", "Name": "Show", "Type": "Series",
            "ProviderIds": ["Tmdb": "1396", "Imdb": "tt0903747", "TvRage": NSNull()],
        ])
        XCTAssertEqual(value["tmdbId"] as? String, "1396")
        XCTAssertEqual(value["imdbId"] as? String, "tt0903747")

        // Some series carry their IMDb ID under an upper-case `IMDB` key,
        // and no TMDB ID; the skip lookup then falls back to IMDb.
        let upper = try adapter.item([
            "Id": "series", "Name": "Show", "Type": "Series",
            "ProviderIds": ["Tvdb": "313131", "IMDB": "tt9876543", "TV Maze": "5151"],
        ])
        XCTAssertEqual(upper["imdbId"] as? String, "tt9876543")
        XCTAssertNil(upper["tmdbId"])
        let lookup = VividIntroDBClient.Episode(
            imdbID: upper["imdbId"] as? String ?? "", season: 1, episode: 2,
            tmdbID: (upper["tmdbId"] as? String).flatMap(Int.init)
        )
        XCTAssertEqual(lookup.theIntroDBIdentifier, URLQueryItem(name: "imdb_id", value: "tt9876543"))
    }

    // MARK: - Skip lookups, end to end

    /// A Series item in the shape a real Emby 4.10 server returns for
    /// `/Users/{id}/Items/{id}` with `EmbyAdapter.fields`. Titles and IDs
    /// are made up.
    private static let embySeriesJSON = """
    {"Name":"Example Show","ServerId":"server-a","Id":"700001","Etag":"etag-a",
     "DateCreated":"2024-01-02T03:04:05.0000000Z","PremiereDate":"2019-04-01T00:00:00.0000000Z",
     "OfficialRating":"TV-MA","Overview":"An example.","Taglines":[],"Genres":["Drama","Crime"],
     "CommunityRating":8.4,"RunTimeTicks":27000000000,"ProductionYear":2019,
     "ProviderIds":{"Tvdb":"313131","Imdb":"tt9876543","Tmdb":"424242","TvMaze":"5151",
                    "Official Website":"https://show.example.test"},
     "IsFolder":true,"ParentId":"600001","Type":"Series",
     "People":[{"Name":"Actor One","Id":"800001","Role":"Lead","Type":"Actor","PrimaryImageTag":"tag-p"},
               {"Name":"Director One","Id":"800002","Type":"Director"}],
     "Studios":[{"Name":"Example Network","Id":900001}],"GenreItems":[{"Name":"Drama","Id":900002}],
     "UserData":{"UnplayedItemCount":10,"PlaybackPositionTicks":0,"PlayCount":0,"IsFavorite":false,"Played":false},
     "ChildCount":2,"RecursiveItemCount":20,"Status":"Continuing","AirDays":["Sunday"],
     "ImageTags":{"Primary":"tag-a","Logo":"tag-b"},"BackdropImageTags":["tag-c"],"SortName":"Example Show"}
    """

    /// An Episode item in the same shape, with one media source and Emby's
    /// chapter markers mixed in with ordinary chapters.
    private static let embyEpisodeJSON = """
    {"Name":"Example Episode","ServerId":"server-a","Id":"700101","DateCreated":"2024-01-02T03:04:05.0000000Z",
     "Container":"mkv","PremiereDate":"2019-04-08T00:00:00.0000000Z","Overview":"An example.",
     "CommunityRating":7.9,"RunTimeTicks":30120000000,"ProductionYear":2019,"IndexNumber":2,"ParentIndexNumber":1,
     "ProviderIds":{"Tvdb":"717171","Imdb":"tt9876544","Tmdb":"1234567"},
     "IsFolder":false,"ParentId":"700011","Type":"Episode","People":[],"Studios":[],"GenreItems":[],
     "ParentLogoItemId":"700001","ParentLogoImageTag":"tag-b",
     "ParentBackdropItemId":"700001","ParentBackdropImageTags":["tag-c"],
     "UserData":{"PlaybackPositionTicks":0,"PlayCount":0,"IsFavorite":false,"Played":false},
     "SeriesName":"Example Show","SeriesId":"700001","SeasonId":"700011","SeriesPrimaryImageTag":"tag-a",
     "SeasonName":"Season 1",
     "MediaSources":[{"Protocol":"File","Id":"mediasource_700101","Path":"/media/example.mkv","Type":"Default",
       "Container":"mkv","Size":1500000000,"Name":"Example Episode","IsRemote":false,"RunTimeTicks":30120000000,
       "SupportsTranscoding":true,"SupportsDirectStream":true,"SupportsDirectPlay":true,"IsInfiniteStream":false,
       "RequiresOpening":false,"RequiresClosing":false,"RequiresLooping":false,"SupportsProbing":false,
       "MediaStreams":[
         {"Codec":"h264","IsInterlaced":false,"BitRate":3800000,"RefFrames":1,"IsDefault":true,"IsForced":false,
          "Height":1080,"Width":1920,"Type":"Video","Index":0,"VideoRange":"SDR","DisplayTitle":"1080p H264"},
         {"Codec":"eac3","Language":"eng","ChannelLayout":"5.1","BitRate":640000,"Channels":6,"SampleRate":48000,
          "IsDefault":true,"IsForced":false,"Type":"Audio","Index":1,"DisplayTitle":"English EAC3 5.1"},
         {"Codec":"subrip","Language":"eng","IsDefault":false,"IsForced":false,"IsExternal":false,
          "IsHearingImpaired":false,"Type":"Subtitle","Index":2,"DisplayTitle":"English (SUBRIP)"}],
       "Formats":[],"Bitrate":4440000,"RequiredHttpHeaders":{},"DefaultAudioStreamIndex":1}],
     "Chapters":[
       {"StartPositionTicks":0,"Name":"Chapter 1","MarkerType":"Chapter","ChapterIndex":0},
       {"StartPositionTicks":450000000,"Name":"Intro","MarkerType":"IntroStart","ChapterIndex":1},
       {"StartPositionTicks":1350000000,"Name":"Intro End","MarkerType":"IntroEnd","ChapterIndex":2},
       {"StartPositionTicks":6000000000,"Name":"Chapter 2","MarkerType":"Chapter","ChapterIndex":3},
       {"StartPositionTicks":28800000000,"Name":"Credits","MarkerType":"CreditsStart","ChapterIndex":4}]}
    """

    private static func embyJSON(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    /// The player reads the series through the catalogue route and the
    /// shared HTTP decoder, then builds TheIntroDB's lookup from its IDs.
    func testSeriesDetailRouteGivesTheSkipLookupTheSeriesIDs() async throws {
        let paths = LoadedRows()
        let series = try Self.embyJSON(Self.embySeriesJSON)
        let adapter = stubbedAdapter { request in
            paths.append(request.url!.path)
            return (200, series)
        }
        let routed = try await adapter.route(method: "GET", path: "/api/v1/catalog/items/700001", query: [:], body: nil)
        // Trailers and extras are only fetched for a page that asks for them.
        XCTAssertEqual(paths.take(sorted: false), ["/emby/Users/user-1/Items/700001"])
        let data = try JSONSerialization.data(withJSONObject: routed, options: [.fragmentsAllowed])
        let detail = try HTTPClient.makeJSONDecoder().decode(ItemDetail.self, from: data)
        XCTAssertNil(detail.extras)
        XCTAssertEqual(detail.type, "series")
        XCTAssertEqual(detail.tmdbId, "424242")
        XCTAssertEqual(detail.imdbId, "tt9876543")
        XCTAssertEqual(detail.tvdbId, "313131")

        // As `PlayerViewModel.loadVividMarkers` builds it.
        let episode = VividIntroDBClient.Episode(
            imdbID: detail.imdbId ?? "", season: 1, episode: 2, tmdbID: detail.tmdbId.flatMap(Int.init)
        )
        XCTAssertEqual(episode.tmdbID, 424242)
        XCTAssertEqual(episode.theIntroDBIdentifier, URLQueryItem(name: "tmdb_id", value: "424242"))
    }

    /// The episode's watch detail, converted and decoded as
    /// `EmbyPlayback.loadMetadata` does, carries what the skip lookup needs
    /// and the selected version's own markers.
    func testEpisodeWatchDetailCarriesTheLookupFieldsAndChapterMarkers() throws {
        let raw = try Self.embyJSON(Self.embyEpisodeJSON)
        let payload = try adapter.watch(raw, preferences: [:])
        let detail = try JSONDecoder().decode(WatchDetail.self, from: JSONSerialization.data(withJSONObject: payload))
        XCTAssertEqual(detail.type, "episode")
        XCTAssertEqual(detail.seriesId, "700001")
        XCTAssertEqual(detail.seasonNumber, 1)
        XCTAssertEqual(detail.episodeNumber, 2)

        let version = try XCTUnwrap(detail.versions.first)
        XCTAssertEqual(detail.versions.count, 1)
        XCTAssertEqual(version.fileId, EmbyAdapter.numberID("mediasource_700101"))
        XCTAssertEqual(version.duration, 3012)
        XCTAssertEqual(version.chapters?.count, 5)
        XCTAssertEqual(version.intro, TimeRange(start: 45, end: 135))
        XCTAssertEqual(version.credits, TimeRange(start: 2880, end: 3012))
        XCTAssertNil(version.recap)

        // The server markers the player publishes first.
        let server = VividIntroDBClient.Segments(
            imdb_id: "", season: 1, episode: 2,
            intro: .init(range: version.intro), outro: .init(range: version.credits), recap: .init(range: version.recap)
        )
        XCTAssertEqual(server.intro?.range(duration: 3012), TimeRange(start: 45, end: 135))
        XCTAssertEqual(server.outro?.range(duration: 3012), TimeRange(start: 2880, end: 3012))
        XCTAssertNil(server.recap)
    }

    // MARK: Local trailers and special features

    private static var embyLocalTrailers: [[String: Any]] {
        [
            ["Id": "501", "Name": "Theatrical Trailer", "Type": "Trailer", "MediaType": "Video",
             "RunTimeTicks": 1_460_000_000, "ImageTags": ["Primary": "p501"]],
            ["Id": "../502", "Name": "Unusable ID"],
        ]
    }

    private static var embySpecialFeatures: [[String: Any]] {
        [
            ["Id": "601", "Name": "Making Of", "Type": "Video", "MediaType": "Video", "ExtraType": "BehindTheScenes",
             "RunTimeTicks": 6_004_000_000, "ImageTags": ["Thumb": "t601"]],
            ["Id": "602", "Name": "Cut Ending", "ExtraType": "DeletedScene", "BackdropImageTags": ["b602"]],
            ["Id": "603", "Name": "", "ExtraType": "Featurette"],
            ["Id": "604", "Name": "Cast Chat", "ExtraType": "Interview"],
            ["Id": "605", "Name": "Loose File"],
            ["Id": "606", "Name": "Theme", "ExtraType": "ThemeVideo"],
            ["Id": "607", "Name": "Score", "MediaType": "Audio"],
            // Already in the trailers list: kept once, as a trailer.
            ["Id": "501", "Name": "Theatrical Trailer", "ExtraType": "Clip"],
        ]
    }

    func testExtrasMapLocalTrailersAndSpecialFeaturesIntoItemExtras() throws {
        let rows = EmbyExtras.extras(
            trailers: try JSONSerialization.data(withJSONObject: Self.embyLocalTrailers),
            features: try JSONSerialization.data(withJSONObject: Self.embySpecialFeatures),
            serverURL: "https://media.example.test")
        let extras: [ItemExtra] = try EmbyAdapter.decode(rows)
        let images = "https://media.example.test/emby/Items"
        XCTAssertEqual(extras, [
            ItemExtra(contentId: "501", kind: "trailer", title: "Theatrical Trailer", durationSeconds: 146,
                      thumbnailUrl: "\(images)/501/Images/Primary?maxWidth=780&quality=90&tag=p501"),
            ItemExtra(contentId: "601", kind: "behind_the_scenes", title: "Making Of", durationSeconds: 600,
                      thumbnailUrl: "\(images)/601/Images/Thumb?maxWidth=780&quality=90&tag=t601"),
            ItemExtra(contentId: "602", kind: "deleted_scene", title: "Cut Ending",
                      thumbnailUrl: "\(images)/602/Images/Backdrop?maxWidth=780&quality=90&tag=b602"),
            ItemExtra(contentId: "603", kind: "featurette"),
            ItemExtra(contentId: "604", kind: "interview", title: "Cast Chat"),
            ItemExtra(contentId: "605", kind: "other", title: "Loose File"),
        ])
        XCTAssertEqual(extras.map { TrailerRailEntry.local($0).title },
                       ["Theatrical Trailer", "Making Of", "Cut Ending", "Featurette", "Cast Chat", "Loose File"])
        XCTAssertEqual(ExtraKindLabels.label(for: extras[4].kind), "Extra")

        XCTAssertEqual(EmbyExtras.kind(extraType: nil, fallback: "trailer"), "trailer")
        XCTAssertEqual(EmbyExtras.kind(extraType: "Unknown", fallback: "other"), "other")
        XCTAssertEqual(EmbyExtras.kind(extraType: "clip", fallback: "other"), "clip")
        XCTAssertNil(EmbyExtras.kind(extraType: "ThemeSong", fallback: "other"))

        // A list that failed, or isn't a list, adds nothing.
        XCTAssertTrue(EmbyExtras.extras(trailers: nil, features: nil, serverURL: "https://media.example.test").isEmpty)
        XCTAssertTrue(EmbyExtras.extras(trailers: Data("oops".utf8), features: Data("{}".utf8),
                                        serverURL: "https://media.example.test").isEmpty)
        let item: [String: Any] = ["contentId": "700001"]
        XCTAssertNil(EmbyExtras.merging([], into: item)["extras"])
    }

    func testExtrasAreAskedForOnlyWhereTheItemCanHaveThem() {
        func wanted(_ raw: [String: Any]) -> [Bool] {
            let wanted = EmbyExtras.wanted(raw)
            return [wanted.trailers, wanted.features]
        }
        XCTAssertEqual(wanted(["Type": "Movie"]), [true, true], "Counts the server didn't send still try")
        XCTAssertEqual(wanted(["Type": "Series", "LocalTrailerCount": 0, "SpecialFeatureCount": 3]), [false, true])
        XCTAssertEqual(wanted(["Type": "Movie", "LocalTrailerCount": 1, "SpecialFeatureCount": 0]), [true, false])
        XCTAssertEqual(wanted(["Type": "Movie", "LocalTrailerCount": 0, "SpecialFeatureCount": 0]), [false, false])
        for type in ["Episode", "Season", "BoxSet", "Person"] {
            XCTAssertEqual(wanted(["Type": type, "LocalTrailerCount": 2, "SpecialFeatureCount": 2]), [false, false], type)
        }
    }

    /// The detail route asks for the two counts, reads both lists under the
    /// account's user and returns them on the detail. A list that is
    /// refused, fails or is missing leaves the detail without it.
    func testDetailRouteAddsExtrasAndSurvivesEitherListFailing() async throws {
        let series = try Self.embyJSON(Self.embySeriesJSON)
            .merging(["LocalTrailerCount": 1, "SpecialFeatureCount": 6]) { _, new in new }
        let item = "/emby/Users/user-1/Items/700001"
        let paths = LoadedRows()
        let fields = LoadedRows()
        func detail(trailers: Int, features: Int, counts: [String: Any] = [:]) async throws -> ItemDetail {
            let raw = series.merging(counts) { _, new in new }
            let adapter = stubbedAdapter { request in
                let path = request.url!.path
                paths.append(path)
                switch path {
                case item:
                    let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                    fields.append(query.first { $0.name == "Fields" }?.value ?? "")
                    return (200, raw)
                case item + "/LocalTrailers":
                    if trailers == 0 { throw URLError(.timedOut) }
                    return (trailers, trailers == 200 ? Self.embyLocalTrailers : [])
                case item + "/SpecialFeatures":
                    if features == 0 { throw URLError(.timedOut) }
                    return (features, features == 200 ? Self.embySpecialFeatures : [])
                default:
                    return (404, [:])
                }
            }
            let routed = try await adapter.route(method: "GET", path: "/api/v1/catalog/items/700001", query: ["extras": "1"], body: nil)
            testSession?.invalidateAndCancel()
            return try HTTPClient.makeJSONDecoder().decode(
                ItemDetail.self, from: JSONSerialization.data(withJSONObject: routed, options: [.fragmentsAllowed]))
        }

        let both = try await detail(trailers: 200, features: 200)
        XCTAssertEqual(both.extras?.map(\.contentId), ["501", "601", "602", "603", "604", "605"])
        XCTAssertEqual(both.extras?.first?.kind, "trailer")
        XCTAssertEqual(paths.take(), [item, item + "/LocalTrailers", item + "/SpecialFeatures"])
        XCTAssertEqual(fields.take(), [EmbyAdapter.fields + ",LocalTrailerCount,SpecialFeatureCount"])

        // A status of 0 stands for a request that fails without an answer.
        for status in [0, 401, 403, 404, 500] {
            let featuresOnly = try await detail(trailers: status, features: 200)
            XCTAssertEqual(featuresOnly.title, "Example Show", "\(status)")
            XCTAssertEqual(featuresOnly.extras?.map(\.contentId), ["601", "602", "603", "604", "605", "501"], "\(status)")
            let trailersOnly = try await detail(trailers: 200, features: status)
            XCTAssertEqual(trailersOnly.extras?.map(\.contentId), ["501"], "\(status)")
            let neither = try await detail(trailers: status, features: status)
            XCTAssertEqual(neither.title, "Example Show", "\(status)")
            XCTAssertNil(neither.extras, "\(status)")
        }

        // A count of zero skips that list's request.
        _ = paths.take()
        let noTrailers = try await detail(trailers: 200, features: 200, counts: ["LocalTrailerCount": 0])
        XCTAssertEqual(noTrailers.extras?.map(\.contentId), ["601", "602", "603", "604", "605", "501"])
        XCTAssertEqual(paths.take(), [item, item + "/SpecialFeatures"])
        let none = try await detail(trailers: 200, features: 200, counts: ["LocalTrailerCount": 0, "SpecialFeatureCount": 0])
        XCTAssertNil(none.extras)
        XCTAssertEqual(paths.take(), [item])
    }

    /// The extras requests carry a real captured sign-in. A 401 there must
    /// not retire it or post a session expiry, and the detail still loads.
    func testRefusedExtrasRequestsKeepTheSignInAndTheDetail() async throws {
        let identity = try await installThemeTestSession(serverID: "emby:extras-test-\(UUID().uuidString)", token: "secret-token")
        let series = try Self.embyJSON(Self.embySeriesJSON)
        let paths = LoadedRows()
        let stub = stubbedAdapter { request in
            paths.append(request.url!.path)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Emby-Token"), "secret-token")
            return request.url!.path.hasSuffix("/700001") ? (200, series) : (401, [:])
        }
        let adapter = EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://media.example.test", token: identity.accessToken, userID: "user-1",
            identity: identity, sessionOverride: stub.connection.sessionOverride))
        let expired = expectation(forNotification: .vividSessionExpired, object: nil)
        expired.isInverted = true

        let routed = try await adapter.route(method: "GET", path: "/api/v1/catalog/items/700001", query: ["extras": "1"], body: nil)
        let detail = try HTTPClient.makeJSONDecoder().decode(
            ItemDetail.self, from: JSONSerialization.data(withJSONObject: routed, options: [.fragmentsAllowed]))
        XCTAssertEqual(detail.title, "Example Show")
        XCTAssertNil(detail.extras)
        XCTAssertEqual(paths.take(), [
            "/emby/Users/user-1/Items/700001",
            "/emby/Users/user-1/Items/700001/LocalTrailers",
            "/emby/Users/user-1/Items/700001/SpecialFeatures",
        ])

        await fulfillment(of: [expired], timeout: 0.5)
        let current = await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: identity)
        XCTAssertEqual(current, identity, "The token, account and profile are unchanged")
        try await adapter.connection.validate()
    }

    /// The version lookup that picks the HLS container carries a real
    /// captured sign-in. A 401 from a proxy there must not retire it or post
    /// a session expiry; playback just keeps MPEG-TS.
    func testRefusedVersionLookupKeepsTheSignIn() async throws {
        let identity = try await installThemeTestSession(serverID: "emby:version-test-\(UUID().uuidString)", token: "secret-token")
        let paths = LoadedRows()
        let stub = stubbedAdapter { request in
            paths.append(request.url!.path)
            return (401, [:])
        }
        let connection = EmbyConnection(
            serverURL: "https://media.example.test", token: identity.accessToken, userID: "user-1",
            identity: identity, sessionOverride: stub.connection.sessionOverride)
        let expired = expectation(forNotification: .vividSessionExpired, object: nil)
        expired.isInverted = true

        let version = await EmbyPlayback.hlsServerVersion(connection)
        XCTAssertEqual(version, "")
        XCTAssertEqual(paths.take(), ["/emby/System/Info/Public"])

        await fulfillment(of: [expired], timeout: 0.5)
        let current = await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: identity)
        XCTAssertEqual(current, identity, "The token, account and profile are unchanged")
        try await connection.validate()
    }

    // MARK: Theme music

    func testThemeSongLookupInheritsOnlyForSeasonsAndEpisodesAndReadsNumericOwner() async throws {
        var queries: [[String: String]] = []
        let adapter = stubbedAdapter { request in
            XCTAssertEqual(request.url?.path, "/emby/Items/100/ThemeSongs")
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            queries.append(Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") }))
            return (200, [
                "Items": [["Id": "200", "MediaSources": [["Container": "MP3"]]]],
                "TotalRecordCount": 1, "OwnerId": 55,
            ])
        }
        for type in ["movie", "series", "season", "episode"] {
            let item = ThemeMusicItem(contentID: "100", type: type, seriesID: nil)
            let lookup = await EmbyThemeMusic.lookup(for: item, connection: adapter.connection)
            XCTAssertEqual(lookup, .found(ThemeSongLookup(ownerID: "55", songID: "200", container: "mp3")), type)
        }
        XCTAssertEqual(queries.map { $0["InheritFromParent"] }, ["false", "false", "true", "true"],
                       "A movie or series without a theme must not walk up into its folders")
        XCTAssertEqual(Set(queries.compactMap { $0["UserId"] }), ["user-1"])
        XCTAssertEqual(Set(queries.compactMap { $0["Fields"] }), ["MediaSources"])

        // No owner (or Emby's zero) means the title itself.
        EmbyReviewRequestStub.handler = { _ in (200, ["Items": [["Id": "200", "Container": "flac"]], "OwnerId": 0]) }
        let own = await EmbyThemeMusic.lookup(for: ThemeMusicItem(contentID: "100", type: "movie", seriesID: nil),
                                              connection: adapter.connection)
        XCTAssertEqual(own, .found(ThemeSongLookup(ownerID: "100", songID: "200", container: "flac")))
    }

    /// Only a 2xx reply with an empty list says the title has no theme. No
    /// answer at all (a refusal, a server error, a network failure or an
    /// unreadable reply) is a failure, which doesn't cut a song already
    /// playing.
    func testThemeSongLookupTellsNoThemeFromNoAnswer() async throws {
        let item = ThemeMusicItem(contentID: "100", type: "episode", seriesID: "90")
        let adapter = stubbedAdapter { _ in (200, ["Items": [], "TotalRecordCount": 0, "OwnerId": 100]) }
        let none = await EmbyThemeMusic.lookup(for: item, connection: adapter.connection)
        XCTAssertEqual(none, ThemeSongLookupResult.none)

        let failures: [(String, (URLRequest) throws -> (Int, Any))] = [
            ("401", { _ in (401, [:]) }),
            ("500", { _ in (500, [:]) }),
            ("timeout", { _ in throw URLError(.timedOut) }),
            ("no Items list", { _ in (200, ["TotalRecordCount": 0]) }),
            ("unusable song ID", { _ in (200, ["Items": [["Id": "../200"]]]) }),
        ]
        for (name, handler) in failures {
            EmbyReviewRequestStub.handler = handler
            let failed = await EmbyThemeMusic.lookup(for: item, connection: adapter.connection)
            XCTAssertEqual(failed, .failed, name)
        }
    }

    /// The theme requests carry a real captured sign-in, installed in the
    /// shared token store the connection checks before and after each
    /// request, so a 401 there could retire it. It must not: the sign-in
    /// and its token stay, and no session expiry is posted.
    func testRefusedThemeRequestsKeepTheSignInAndPostNoSessionExpiry() async throws {
        let identity = try await installThemeTestSession(serverID: "emby:theme-test-\(UUID().uuidString)", token: "secret-token")
        var requests: [String] = []
        let stub = stubbedAdapter { request in
            requests.append(request.url!.path)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Emby-Token"), "secret-token")
            return (401, [:])
        }
        let connection = EmbyConnection(serverURL: "https://media.example.test", token: identity.accessToken, userID: "user-1",
                                        identity: identity, sessionOverride: stub.connection.sessionOverride)
        let expired = expectation(forNotification: .vividSessionExpired, object: nil)
        expired.isInverted = true

        let lookup = await EmbyThemeMusic.lookup(
            for: ThemeMusicItem(contentID: "100", type: "episode", seriesID: "90"), connection: connection)
        XCTAssertEqual(lookup, .failed)
        let stream = await EmbyThemeMusic.stream(
            for: ThemeSongLookup(ownerID: "100", songID: "200", container: "mp3"), connection: connection)
        XCTAssertNil(stream)
        XCTAssertEqual(requests, ["/emby/Items/100/ThemeSongs", "/emby/Audio/200/stream.mp3"],
                       "Both requests went out under the captured sign-in")

        await fulfillment(of: [expired], timeout: 0.5)
        let current = await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: identity)
        XCTAssertEqual(current, identity, "The token, account and profile are unchanged")
        let token = await TokenStore.shared.getAccessToken()
        XCTAssertEqual(token, "secret-token")
        try await connection.validate()

        // The same refusal on an ordinary request is the one that signs out
        // (shown without a captured sign-in, so no real expiry is posted).
        EmbyReviewRequestStub.handler = { _ in (401, [:]) }
        do {
            _ = try await stub.connection.data("GET", "/Items/100/ThemeSongs")
            XCTFail("An ordinary request treats a 401 as an expired sign-in")
        } catch EmbyError.signInRequired { }
    }

    func testThemeSongDownloadStopsAtTheSizeCap() async throws {
        let body: [String: Any] = ["song": String(repeating: "a", count: 200)]
        let adapter = stubbedAdapter { _ in (200, body) }
        let session = try XCTUnwrap(adapter.connection.sessionOverride)
        let request = URLRequest(url: try EmbyConnection.url(serverURL: "https://media.example.test", path: "/Audio/200/stream.mp3"))
        // The stub sends no Content-Length, so only the running total can stop it.
        let whole = await ThemeSongFiles.download(request, session: session, maximumBytes: 1_000)
        XCTAssertEqual(whole?.data, try JSONSerialization.data(withJSONObject: body))
        XCTAssertEqual(whole?.contentType, "application/json")
        let capped = await ThemeSongFiles.download(request, session: session, maximumBytes: 100)
        XCTAssertNil(capped)
        EmbyReviewRequestStub.handler = { _ in (404, body) }
        let refused = await ThemeSongFiles.download(request, session: session, maximumBytes: 1_000)
        XCTAssertNil(refused)
    }

    func testThemeSongStreamDownloadsWithHeaderAuthToAPlayableFile() async throws {
        var requests: [String] = []
        let stub = stubbedAdapter { request in
            requests.append(request.url!.absoluteString)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Emby-Token"), "secret-token")
            XCTAssertFalse(request.url!.absoluteString.lowercased().contains("api_key"))
            XCTAssertFalse(request.url!.absoluteString.contains("secret-token"))
            return (200, ["song": "bytes"])
        }
        let connection = EmbyConnection(serverURL: "https://media.example.test", token: "secret-token", userID: "user-1",
                                        identity: nil, sessionOverride: stub.connection.sessionOverride)
        let stream = await EmbyThemeMusic.stream(
            for: ThemeSongLookup(ownerID: "100", songID: "200", container: "mp3"), connection: connection)
        let file = try XCTUnwrap(stream?.url)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(file.isFileURL)
        XCTAssertEqual(file.pathExtension, "mp3")
        XCTAssertEqual(stream?.headers, [:], "A local file needs no headers")
        XCTAssertEqual(try Data(contentsOf: file), try JSONSerialization.data(withJSONObject: ["song": "bytes"]))
        XCTAssertEqual(requests, ["https://media.example.test/emby/Audio/200/stream.mp3?Static=true"])

        // An unnamed container whose download isn't a playable format is asked for again as mp3.
        requests.removeAll()
        let converted = await EmbyThemeMusic.stream(
            for: ThemeSongLookup(ownerID: "100", songID: "200", container: nil), connection: connection)
        let convertedFile = try XCTUnwrap(converted?.url)
        defer { try? FileManager.default.removeItem(at: convertedFile) }
        XCTAssertEqual(convertedFile.pathExtension, "mp3")
        XCTAssertEqual(requests, [
            "https://media.example.test/emby/Audio/200/stream?Static=true",
            "https://media.example.test/emby/Audio/200/stream.mp3?AudioCodec=mp3",
        ])

        // A refusal is quiet, and a bad song ID never reaches the server.
        requests.removeAll()
        EmbyReviewRequestStub.handler = { request in requests.append(request.url!.absoluteString); return (401, [:]) }
        let refused = await EmbyThemeMusic.stream(
            for: ThemeSongLookup(ownerID: "100", songID: "200", container: "flac"), connection: connection)
        XCTAssertNil(refused)
        let invalid = await EmbyThemeMusic.stream(
            for: ThemeSongLookup(ownerID: "100", songID: "../200", container: "mp3"), connection: connection)
        XCTAssertNil(invalid)
        XCTAssertEqual(requests.count, 1)

        XCTAssertEqual(try EmbyThemeMusic.streamURL(serverURL: "https://media.example.test", songID: "200", container: "ogg").absoluteString,
                       "https://media.example.test/emby/Audio/200/stream.mp3?AudioCodec=mp3")
    }

    func testThemeSongFilesKeepTheNewestThreeAndNameTheFormat() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ThemeMusicTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var files: [URL] = []
        for index in 0..<5 {
            files.append(try XCTUnwrap(ThemeSongFiles.store(Data([UInt8(index)]), fileExtension: "MP3", in: folder)))
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, ThemeSongFiles.keptFiles)
        XCTAssertEqual(files.map { FileManager.default.fileExists(atPath: $0.path) }, [false, false, true, true, true])
        XCTAssertEqual(files.last?.pathExtension, "mp3")
        XCTAssertNil(ThemeSongFiles.store(Data(), fileExtension: "mp3", in: folder))
        XCTAssertNil(ThemeSongFiles.store(Data([1]), fileExtension: "../mp3", in: folder))
        XCTAssertNil(ThemeSongFiles.store(Data(count: ThemeSongFiles.maximumBytes + 1), fileExtension: "mp3", in: folder))

        XCTAssertEqual(ThemeSongFiles.fileExtension(contentType: "audio/MPEG; charset=binary", data: Data()), "mp3")
        XCTAssertEqual(ThemeSongFiles.fileExtension(contentType: "application/octet-stream", data: Data("fLaC....".utf8)), "flac")
        XCTAssertEqual(ThemeSongFiles.fileExtension(contentType: nil, data: Data("RIFF....WAVE".utf8)), "wav")
        XCTAssertEqual(ThemeSongFiles.fileExtension(contentType: nil, data: Data("....ftypM4A ".utf8)), "m4a")
        XCTAssertEqual(ThemeSongFiles.fileExtension(contentType: nil, data: Data([0xFF, 0xFB, 0x90, 0x00])), "mp3")
        XCTAssertNil(ThemeSongFiles.fileExtension(contentType: "audio/ogg", data: Data("OggS".utf8)))
    }
}

extension XCTestCase {
    /// Installs a throwaway sign-in in `TokenStore.shared`, which every Emby
    /// and Jellyfin request checks, and returns its captured identity. The
    /// store's previous server and address come back when the test ends.
    func installThemeTestSession(serverID: String, token: String) async throws -> CapturedOrdinaryRequestAuth {
        let store = TokenStore.shared
        let previousServer = await store.getActiveServerId()
        let previousURL = await store.getServerUrl()
        await store.switchActiveServer(serverId: serverID)
        await store.setServerUrl("https://media.example.test")
        await store.saveTokens(accessToken: token, refreshToken: "", nativeUserID: "user-1")
        addTeardownBlock {
            await store.deleteTokens(for: serverID)
            await store.switchActiveServer(serverId: previousServer)
            await store.setServerUrl(previousURL)
        }
        let identity = await store.captureOrdinaryRequestAuth()
        return try XCTUnwrap(identity)
    }
}

private final class LoadedRows: Sendable {
    private let values = Mutex<[String]>([])
    func append(_ value: String) { values.withLock { $0.append(value) } }
    func take(sorted: Bool = true) -> [String] {
        values.withLock { values in
            defer { values = [] }
            return sorted ? values.sorted() : values
        }
    }
}

private final class ConcurrencyTracker: Sendable {
    private let counts = Mutex((active: 0, peak: 0))
    var peak: Int { counts.withLock { $0.peak } }
    func begin() { counts.withLock { $0.active += 1; $0.peak = max($0.peak, $0.active) } }
    func end() { counts.withLock { $0.active -= 1 } }
}

private final class EmbyReviewRequestStub: URLProtocol {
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
        do {
            guard let handler = Self.handler else { throw URLError(.badServerResponse) }
            // URLSession hands a POST body to the protocol as a stream.
            var request = request
            if request.httpBody == nil, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    guard count >= 0 else { throw URLError(.cannotDecodeContentData) }
                    if count == 0 { break }
                    data.append(contentsOf: buffer.prefix(count))
                }
                request.httpBody = data
            }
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
