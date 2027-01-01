import XCTest
@testable import Vivid

final class JellyfinAdapterTests: XCTestCase {
    private var session: URLSession?
    private let user = "11111111111111111111111111111111"
    private let item = "22222222222222222222222222222222"
    private let source = "33333333333333333333333333333333"
    private var transcodeAllowed = false

    override func tearDown() {
        session?.invalidateAndCancel()
        session = nil
        JellyfinRequestStub.handler = nil
        JellyfinLegacyRoutes.shared.reset()
        super.tearDown()
    }

    func testOlderServerRoutesAreRememberedOnlyAfterTheOlderRouteSucceeds() async throws {
        var paths: [String] = []
        let adapter = adapter { request in
            paths.append(request.url!.path)
            return request.url!.path == "/jellyfin/UserViews" ? (404, [:]) : (200, ["Items": []])
        }
        _ = try await adapter.connection.data("GET", "/UserViews")
        XCTAssertEqual(paths, ["/jellyfin/UserViews", "/jellyfin/Users/\(user)/Views"])
        paths.removeAll()
        _ = try await adapter.connection.data("GET", "/UserViews")
        XCTAssertEqual(paths, ["/jellyfin/Users/\(user)/Views"], "A known older server skips the missing route")
    }

    func testMissingItemDoesNotMarkTheServerAsOlder() async throws {
        let adapter = adapter { _ in (404, [:]) }
        do {
            _ = try await adapter.connection.data("GET", "/Items/" + item)
            XCTFail("A missing item must still fail")
        } catch {}
        XCTAssertFalse(JellyfinLegacyRoutes.shared.prefersLegacy(adapter.connection.serverURL))
    }

    func testRememberedOlderServerReturnsToCurrentRoutesAfterAnUpgrade() async throws {
        var paths: [String] = []
        let adapter = adapter { request in
            paths.append(request.url!.path)
            return request.url!.path.hasPrefix("/jellyfin/Users/") ? (404, [:]) : (200, ["Items": []])
        }
        JellyfinLegacyRoutes.shared.remember(adapter.connection.serverURL)
        _ = try await adapter.connection.data("GET", "/UserViews")
        XCTAssertEqual(paths, ["/jellyfin/Users/\(user)/Views", "/jellyfin/UserViews"])
        XCTAssertFalse(JellyfinLegacyRoutes.shared.prefersLegacy(adapter.connection.serverURL))
    }

    func testPeopleStoreMovesOlderPerPersonKeysIntoOneMap() throws {
        let suite = "jellyfin-people-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("native-one", forKey: "partition.person.101")
        defaults.set("native-two", forKey: "partition.person.202")
        defaults.set("other", forKey: "elsewhere.person.303")
        let store = JellyfinPeopleStore(defaults: defaults)
        XCTAssertEqual(store.nativeID(routeID: "101", partition: "partition"), "native-one")
        XCTAssertEqual(store.nativeID(routeID: "202", partition: "partition"), "native-two")
        XCTAssertNil(defaults.object(forKey: "partition.person.101"))
        XCTAssertNil(defaults.object(forKey: "partition.person.202"))
        XCTAssertEqual(defaults.string(forKey: "elsewhere.person.303"), "other", "Other partitions are untouched")
        XCTAssertEqual(defaults.dictionary(forKey: JellyfinPeopleStore.key("partition")) as? [String: String],
                       ["101": "native-one", "202": "native-two"])
        let reloaded = JellyfinPeopleStore(defaults: defaults)
        XCTAssertEqual(reloaded.nativeID(routeID: "101", partition: "partition"), "native-one")
    }

    func testPeopleStoreIsBoundedAndKeepsRecentPeople() throws {
        let suite = "jellyfin-people-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["1": "old-one", "2": "old-two"], forKey: JellyfinPeopleStore.key("p"))
        let store = JellyfinPeopleStore(defaults: defaults, limit: 3)
        for id in 3...5 { store.remember(routeID: String(id), nativeID: "new-\(id)", partition: "p") }
        XCTAssertNil(store.nativeID(routeID: "1", partition: "p"))
        XCTAssertNil(store.nativeID(routeID: "2", partition: "p"))
        for id in 3...5 { XCTAssertEqual(store.nativeID(routeID: String(id), partition: "p"), "new-\(id)") }
        store.save("p")
        XCTAssertEqual((defaults.dictionary(forKey: JellyfinPeopleStore.key("p")) ?? [:]).count, 3)
    }

    private func adapter(_ handler: @escaping (URLRequest) throws -> (Int, Any)) -> JellyfinAdapter {
        let session = JellyfinRequestStub.session(answering: handler)
        self.session = session
        return JellyfinAdapter(connection: JellyfinConnection(
            serverURL: "https://media.example.test/jellyfin", token: "test-token", userID: user,
            identity: nil, sessionOverride: session))
    }

    func testProgressRouteReadsTheCurrentStateOfTheNamedItems() async throws {
        let unwatched = "44444444444444444444444444444444"
        var requests: [(path: String, query: [String: String])] = []
        let adapter = adapter { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            requests.append((components.path, Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })))
            return (200, ["Items": [
                // Jellyfin clears the position when it marks an item played.
                ["Id": self.item, "SeriesId": self.source, "RunTimeTicks": 26_000_000_000,
                 "UserData": ["Played": true, "PlaybackPositionTicks": 0, "LastPlayedDate": "2026-10-11T22:14:03.1234567Z"]],
                ["Id": unwatched, "SeriesId": self.source, "RunTimeTicks": 26_000_000_000,
                 "UserData": ["Played": false, "PlaybackPositionTicks": 6_000_000_000]]
            ], "TotalRecordCount": 2])
        }
        let raw = try await adapter.route(method: "GET", path: "/api/v1/progress", query: ["ids": "\(item),\(unwatched)"], body: nil)
        let data = try JSONSerialization.data(withJSONObject: raw)
        let progress = try HTTPClient.makeJSONDecoder().decode(ProgressPullResponse.self, from: data).progress
        XCTAssertEqual(requests.map(\.path), ["/jellyfin/Items"])
        XCTAssertEqual(requests.first?.query["UserId"], user)
        XCTAssertEqual(requests.first?.query["Ids"], "\(item),\(unwatched)")
        XCTAssertEqual(requests.first?.query["EnableUserData"], "true")
        XCTAssertEqual(progress.map(\.mediaItemId), [item, unwatched])
        XCTAssertEqual(progress.map(\.completed), [true, false])
        XCTAssertEqual(progress.map(\.positionSeconds), [0, 600])
        XCTAssertEqual(progress.map(\.durationSeconds), [2_600, 2_600])
        XCTAssertEqual(progress.map(\.updatedAt), [CalendarStore.serverDate("2026-10-11T22:14:03Z"), nil])

        do {
            _ = try await adapter.route(method: "GET", path: "/api/v1/progress", query: ["since": "cursor"], body: nil)
            XCTFail("Jellyfin has no progress change feed")
        } catch JellyfinError.unsupportedFeature {}
        XCTAssertEqual(requests.count, 1)
    }

    func testOfflineProgressSyncSendsAStopReportSoJellyfinAppliesItsResumeSettings() async throws {
        let other = "44444444444444444444444444444444"
        var requests: [String] = []
        let adapter = adapter { request in
            let body = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: request.httpBody ?? Data()), options: [.sortedKeys])
            requests.append("\(request.httpMethod ?? "") \(request.url!.path) \(String(decoding: body, as: UTF8.self))")
            return (204, [:])
        }
        let raw = try await adapter.route(method: "POST", path: "/api/v1/sync/progress", query: [:], body: ["items": [
            ["media_item_id": item, "position": 600.0, "duration": 2_600.0, "force_overwrite": false],
            ["media_item_id": other, "position": 12.5, "duration": 2_600.0, "force_overwrite": false]
        ]])
        // No PlaySessionId (it could end a transcode on this device), no
        // MediaSourceId and no Failed flag, which would skip the update.
        XCTAssertEqual(requests, [
            #"POST /jellyfin/Sessions/Playing/Stopped {"ItemId":"\#(item)","PositionTicks":6000000000}"#,
            #"POST /jellyfin/Sessions/Playing/Stopped {"ItemId":"\#(other)","PositionTicks":125000000}"#
        ])
        let data = try JSONSerialization.data(withJSONObject: raw)
        let results = try HTTPClient.makeJSONDecoder().decode(SyncProgressResultsResponse.self, from: data).results
        XCTAssertEqual(results.map(\.mediaItemId), [item, other])
        XCTAssertTrue(results.allSatisfy(\.isOK))
    }

    func testOfflineProgressSyncKeepsTheStopsAlreadyAcceptedWhenOneFails() async throws {
        let other = "44444444444444444444444444444444"
        var failing = other
        let adapter = adapter { request in
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
            return body?["ItemId"] as? String == failing ? (500, [:]) : (204, [:])
        }
        let body: [String: Any] = ["items": [item, other].map { ["media_item_id": $0, "position": 600.0] as [String: Any] }]
        let raw = try await adapter.route(method: "POST", path: "/api/v1/sync/progress", query: [:], body: body)
        let results = try XCTUnwrap((raw as? [String: Any])?["results"] as? [[String: Any]])
        XCTAssertEqual(results.compactMap { $0["mediaItemId"] as? String }, [item], "A stop isn't safe to repeat, so the accepted one is kept")

        failing = item
        do {
            _ = try await adapter.route(method: "POST", path: "/api/v1/sync/progress", query: [:], body: body)
            XCTFail("With nothing accepted the batch fails as a whole and stays queued")
        } catch HTTPError.http(let status, _) {
            XCTAssertEqual(status, 500)
        }
    }

    func testOfflineProgressSyncReportsARefusedStopAndCarriesOn() async throws {
        let other = "44444444444444444444444444444444"
        let refused = item
        let adapter = adapter { request in
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
            return body?["ItemId"] as? String == refused ? (404, [:]) : (204, [:])
        }
        let body: [String: Any] = ["items": [item, other].map { ["media_item_id": $0, "position": 600.0] as [String: Any] }]
        let raw = try await adapter.route(method: "POST", path: "/api/v1/sync/progress", query: [:], body: body)
        let data = try JSONSerialization.data(withJSONObject: raw)
        let results = try HTTPClient.makeJSONDecoder().decode(SyncProgressResultsResponse.self, from: data).results
        XCTAssertEqual(results.map(\.mediaItemId), [item, other])
        XCTAssertEqual(results.map(\.isOK), [false, true], "A refused stop is reported so its retries run out, and the rest still send")
    }

    func testPeopleNavigationRoundTripsNativeIDsAndKeepsAccountsSeparate() async throws {
        let nativeID = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let adapter = adapter { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            if request.url!.path.hasSuffix("/Items") {
                XCTAssertEqual(query.first { $0.name == "PersonIds" }?.value, nativeID)
                return (200, ["Items": [], "TotalRecordCount": 0])
            }
            XCTAssertEqual(request.url!.path, "/jellyfin/Items/" + nativeID)
            return (200, ["Id": nativeID, "Name": "Example Person", "Type": "Person"])
        }
        let mapped = try adapter.item(["Id": item, "Name": "Film", "Type": "Movie", "People": [
            ["Id": nativeID, "Name": "Example Person", "Type": "Actor", "Role": "Lead"],
            ["Id": nativeID, "Name": "Example Person", "Type": "Director"]
        ]])
        let cast = try XCTUnwrap(mapped["cast"] as? [[String: Any]])
        let crew = try XCTUnwrap(mapped["crew"] as? [[String: Any]])
        let routeID = try XCTUnwrap(cast.first?["personId"] as? String)
        XCTAssertNotNil(Int(routeID))
        XCTAssertEqual(crew.first?["personId"] as? String, routeID)
        XCTAssertEqual(crew.first?["job"] as? String, "Director")
        let person = try await adapter.route(method: "GET", path: "/api/v1/people/" + routeID, query: [:], body: nil)
        let decoded: Person = try JellyfinAdapter.decode(person)
        XCTAssertEqual(decoded.id, Int(routeID))
        _ = try await adapter.route(method: "GET", path: "/api/v1/catalog", query: ["person_id": routeID], body: nil)
        let other = JellyfinAdapter(connection: JellyfinConnection(serverURL: adapter.connection.serverURL,
            token: "another-token", userID: "other-user", identity: nil, sessionOverride: session))
        do {
            _ = try await other.route(method: "GET", path: "/api/v1/people/" + routeID, query: [:], body: nil)
            XCTFail("A different profile must not inherit the first profile's person mapping")
        } catch JellyfinError.invalidResponse { }
        UserDefaults.standard.removeObject(forKey: JellyfinPeopleStore.key("vivid.jellyfin." + adapter.connection.serverURL + "." + user))
    }

    func testLocalSettingsAreIsolatedAndPersistAcrossReload() async throws {
        let suite = "jellyfin-settings-test." + UUID().uuidString
        // UserDefaults is thread-safe but not marked Sendable; both
        // preferences actors hold this suite, and the test clears it at the end.
        nonisolated(unsafe) let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = JellyfinLocalPreferences(defaults: defaults)
        for (key, value) in [("playback.subtitle_language", "eng"), ("playback.subtitle_mode", "always"), ("playback.audio_language", "fra")] {
            _ = try await preferences.apply(storageKey: JellyfinLocalPreferences.storageKey(serverID: "account-one", userID: "one"), user: "one", method: "PUT",
                path: ["api", "v1", "settings", "values", key], query: ["scope": "profile_device"], body: ["value": value])
        }
        let reloaded = JellyfinLocalPreferences(defaults: defaults)
        func read(server: String, user: String) async throws -> [[String: Any]] {
            let raw = try await reloaded.apply(storageKey: JellyfinLocalPreferences.storageKey(serverID: server, userID: user), user: user, method: "GET",
                path: ["api", "v1", "settings", "values", "effective"],
                query: ["keys": "playback.subtitle_language,playback.subtitle_mode,playback.audio_language"], body: [:])
            let result = try XCTUnwrap(raw as? [String: Any])
            return try XCTUnwrap(result["settings"] as? [[String: Any]])
        }
        let first = try await read(server: "account-one", user: "one")
        XCTAssertEqual(first.map { $0["value"] as? String }, ["eng", "always", "fra"])
        for (server, user) in [("account-one", "two"), ("account-two", "one")] {
            let second = try await read(server: server, user: user)
            XCTAssertTrue(second[0]["value"] is NSNull)
            XCTAssertEqual(second[1]["value"] as? String, "auto")
            XCTAssertTrue(second[2]["value"] is NSNull)
        }
    }

    func testQualityCapRequiresResizeForHigherResolutionSource() throws {
        var body: [String: Any] = ["EnableDirectPlay": true, "EnableDirectStream": true,
            "DeviceProfile": ["TranscodingProfiles": [["Type": "Video"]]]]
        JellyfinPlayback.applyPlaybackLimits(to: &body,
            source: ["MediaStreams": [["Type": "Video", "Height": 2160]]],
            quality: "1080p-high", hdr: true, dolbyVision: true, device: .declared)
        XCTAssertEqual(body["EnableDirectPlay"] as? Bool, false)
        XCTAssertEqual(body["AllowVideoStreamCopy"] as? Bool, false)
        let profile = try XCTUnwrap(body["DeviceProfile"] as? [String: Any])
        XCTAssertEqual((profile["TranscodingProfiles"] as? [[String: Any]])?.first?["MaxHeight"] as? Int, 1080)
    }

    func testEpisodeAndSeasonWatchStateSurvivesDetailMapping() async throws {
        let adapter = adapter { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            XCTAssertEqual(query.first { $0.name == "UserId" }?.value, self.user)
            XCTAssertEqual(query.first { $0.name == "EnableUserData" }?.value, "true")
            if request.url!.path.hasSuffix("/Seasons") {
                if query.first(where: { $0.name == "Fields" })?.value == "ChildCount" {
                    return (200, ["Items": [["Id": "season3", "Name": "Season 3", "Type": "Season", "IndexNumber": 3, "ChildCount": 50]]])
                }
                return (200, ["Items": [["Id": "season3", "Name": "Season 3", "Type": "Season", "IndexNumber": 3,
                    "RecursiveItemCount": 50, "UserData": ["Played": false, "UnplayedItemCount": 24]]]])
            }
            guard query.contains(where: { $0.name == "Season" }) else {
                XCTFail("A season without versions must not list the whole series")
                return (200, ["Items": []])
            }
            XCTAssertEqual(query.first { $0.name == "Season" }?.value, "3")
            return (200, ["Items": [
                ["Id": "watched", "Name": "Watched", "Type": "Episode", "ParentIndexNumber": 3, "IndexNumber": 38,
                 "RunTimeTicks": 4_000_000_000, "UserData": ["Played": true, "PlaybackPositionTicks": 0]],
                ["Id": self.item, "Name": "Resume", "Type": "Episode", "ParentIndexNumber": 3, "IndexNumber": 39,
                 "RunTimeTicks": 4_000_000_000, "UserData": ["Played": false, "PlaybackPositionTicks": 2_981_729_964]]
            ]])
        }
        let seasons = try await adapter.route(method: "GET", path: "/api/v1/catalog/series/show/seasons", query: [:], body: nil)
        let seasonResponse: SeasonsResponse = try JellyfinAdapter.decode(seasons)
        XCTAssertEqual(seasonResponse.seasons.first?.seasonNumber, 3)
        XCTAssertEqual(seasonResponse.seasons.first?.userData?.watchedCount, 26)
        XCTAssertEqual(seasonResponse.seasons.first?.userData?.unplayedCount, 24)
        let episodes = try await adapter.route(method: "GET", path: "/api/v1/catalog/series/show/seasons/3/episodes", query: [:], body: nil)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(EpisodesResponse.self, from: JSONSerialization.data(withJSONObject: episodes))
        XCTAssertEqual(response.episodes[0].userData?.played, true)
        XCTAssertEqual(response.episodes[1].userData?.played, false)
        XCTAssertEqual(response.episodes[1].userData?.isInProgress, true)
        XCTAssertEqual(try XCTUnwrap(response.episodes[1].userData?.positionSeconds), 298.1729964, accuracy: 0.0001)
        XCTAssertEqual(response.episodes[1].seasonNumber, 3)
        XCTAssertEqual(response.episodes[1].episodeNumber, 39)
    }

    /// Jellyfin 12.2 counts each version of an episode in a season's totals, so seasons
    /// whose episodes have several versions are recounted from the grouped episode rows.
    private func versionedSeasons(episodeStatus: Int = 200) -> JellyfinAdapter {
        func episode(_ season: Int, _ number: Int, versions: Int?, played: Bool = false, seasonID: String? = nil, virtual: Bool = false) -> [String: Any] {
            var row: [String: Any] = ["Id": "s\(season)e\(number)", "Name": "Episode \(number)", "Type": "Episode",
                "ParentIndexNumber": season, "IndexNumber": number, "LocationType": virtual ? "Virtual" : "FileSystem",
                "UserData": ["Played": played]]
            row["MediaSourceCount"] = versions
            row["SeasonId"] = seasonID
            return row
        }
        return adapter { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            if request.url!.path.hasSuffix("/Seasons") {
                // Without RecursiveItemCount, Jellyfin reports ChildCount with versions grouped.
                if query.first(where: { $0.name == "Fields" })?.value == "ChildCount" {
                    return (200, ["Items": [("season1", 8), ("library-a-season2", 4), ("season3", 5)].map {
                        ["Id": $0.0, "Name": "Season", "Type": "Season", "ChildCount": $0.1] }])
                }
                return (200, ["Items": [
                    // 8 episodes with two versions each, 2 watched: every count is doubled.
                    ["Id": "season1", "Name": "Season 1", "Type": "Season", "IndexNumber": 1, "RecursiveItemCount": 16,
                     "ChildCount": 16, "UserData": ["Played": false, "UnplayedItemCount": 12]],
                    // Merged across libraries, and one episode has only one version: not a doubling.
                    ["Id": "library-a-season2", "Name": "Season 2", "Type": "Season", "IndexNumber": 2, "RecursiveItemCount": 7,
                     "ChildCount": 7, "UserData": ["Played": false, "UnplayedItemCount": 5]],
                    // No versions: the server's counts stay as they are.
                    ["Id": "season3", "Name": "Season 3", "Type": "Season", "IndexNumber": 3, "RecursiveItemCount": 5,
                     "ChildCount": 5, "UserData": ["Played": false, "UnplayedItemCount": 3]]
                ]])
            }
            XCTAssertNil(query.first { $0.name == "Season" }, "One request covers every season")
            XCTAssertEqual(query.first { $0.name == "EnableImages" }?.value, "false")
            guard episodeStatus == 200 else { return (episodeStatus, [:]) }
            return (200, ["Items":
                (1...8).map { episode(1, $0, versions: 2, played: $0 <= 2) } + [episode(1, 9, versions: nil, virtual: true)]
                + [2, 2, 2, 1].enumerated().map { episode(2, $0 + 1, versions: $1, played: $0 == 0, seasonID: "library-b-season2") }
                + (1...5).map { episode(3, $0, versions: nil, played: $0 == 1) }])
        }
    }

    func testSeasonCountsGroupVersionsOfEachEpisode() async throws {
        let raw = try await versionedSeasons().route(method: "GET", path: "/api/v1/catalog/series/show/seasons", query: [:], body: nil)
        let seasons = try JellyfinAdapter.decode(raw, as: SeasonsResponse.self).seasons
        XCTAssertEqual(seasons.map(\.episodeCount), [8, 4, 5])
        XCTAssertEqual(seasons.map { $0.userData?.watchedCount }, [2, 1, 2])
        XCTAssertEqual(seasons.map { $0.userData?.unplayedCount }, [6, 3, 3])
        XCTAssertEqual(seasons.map { $0.userData?.played }, [false, false, false])
    }

    func testSeasonCountsKeepServerValuesWhenEpisodeListFails() async throws {
        let raw = try await versionedSeasons(episodeStatus: 500).route(method: "GET", path: "/api/v1/catalog/series/show/seasons", query: [:], body: nil)
        let seasons = try JellyfinAdapter.decode(raw, as: SeasonsResponse.self).seasons
        XCTAssertEqual(seasons.map(\.episodeCount), [16, 7, 5])
        XCTAssertEqual(seasons.map { $0.userData?.watchedCount }, [4, 2, 2])
    }

    func testOnlySeasonsCountingVersionsListTheWholeSeries() {
        let seasons: [[String: Any]] = [["Id": "a", "RecursiveItemCount": 16], ["Id": "b", "RecursiveItemCount": 5]]
        XCTAssertTrue(JellyfinAdapter.countsVersions(seasons, grouped: [["Id": "a", "ChildCount": 8], ["Id": "b", "ChildCount": 5]]))
        XCTAssertFalse(JellyfinAdapter.countsVersions(seasons, grouped: [["Id": "a", "ChildCount": 16], ["Id": "b", "ChildCount": 5]]))
        XCTAssertFalse(JellyfinAdapter.countsVersions(seasons, grouped: []), "A failed check keeps the server's counts")
    }

    func testSeasonDetailCountsGroupVersionsOfEachEpisode() async throws {
        // A grouped ChildCount of 16 means no versions, so the season detail skips the episode list.
        for (groupedCount, expected) in [(8, 8), (16, 16)] {
            let adapter = adapter { request in
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
                if request.url!.path.hasSuffix("/Episodes") {
                    XCTAssertEqual(groupedCount, 8, "A season without versions must not list its episodes")
                    XCTAssertEqual(query.first { $0.name == "Season" }?.value, "2")
                    return (200, ["Items": (1...8).map { ["Id": "e\($0)", "Name": "Episode \($0)", "Type": "Episode", "ParentIndexNumber": 2,
                        "IndexNumber": $0, "MediaSourceCount": 2, "UserData": ["Played": true]] }])
                }
                if query.first(where: { $0.name == "Fields" })?.value == "ChildCount" {
                    return (200, ["Id": "season2", "Name": "Season 2", "Type": "Season", "ChildCount": groupedCount])
                }
                return (200, ["Id": "season2", "Name": "Season 2", "Type": "Season", "SeriesId": "show", "IndexNumber": 2,
                    "RecursiveItemCount": 16, "UserData": ["Played": true, "UnplayedItemCount": 0]])
            }
            let detail = try await adapter.route(method: "GET", path: "/api/v1/catalog/items/season2", query: [:], body: nil) as? [String: Any]
            XCTAssertEqual(detail?["episodeCount"] as? Int, expected)
            XCTAssertEqual((detail?["userData"] as? [String: Any])?["watchedCount"] as? Int, expected)
        }
    }

    func testResumeEpisodeUsesExactVersionInsteadOfSeasonRepresentative() async throws {
        let adapter = adapter { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            XCTAssertEqual(query.first { $0.name == "UserId" }?.value, self.user)
            XCTAssertFalse(query.contains { $0.name == "resume_episode_id" })
            if request.url!.path.hasSuffix("/Episodes") {
                return (200, ["Items": [
                    ["Id": "earlier", "Name": "Earlier", "Type": "Episode", "SeriesId": "show",
                     "ParentIndexNumber": 2, "IndexNumber": 1, "UserData": ["Played": false]],
                    ["Id": "representative", "Name": "Episode", "Type": "Episode", "SeriesId": "show",
                     "ParentIndexNumber": 2, "IndexNumber": 3,
                     "UserData": ["Played": false, "PlaybackPositionTicks": 0]]
                ]])
            }
            XCTAssertEqual(request.url!.path, "/jellyfin/Items/" + self.item)
            return (200, ["Id": self.item, "Name": "Resume version", "Type": "Episode", "SeriesId": "show",
                "ParentIndexNumber": 2, "IndexNumber": 3, "RunTimeTicks": 30_000_000_000,
                "UserData": ["Played": false, "PlaybackPositionTicks": 13_077_083_599],
                "MediaSources": [["Id": self.source, "Name": "1080p", "MediaStreams": [
                    ["Type": "Video", "Index": 0, "Codec": "h264", "Height": 1080],
                    ["Type": "Audio", "Index": 1, "Codec": "aac", "Language": "eng"],
                    ["Type": "Subtitle", "Index": 2, "Codec": "srt", "Language": "eng"]]]]])
        }
        let raw = try await adapter.route(method: "GET", path: "/api/v1/catalog/series/show/seasons/2/episodes",
            query: ["resume_episode_id": item], body: nil)
        let response: EpisodesResponse = try JellyfinAdapter.decode(raw)
        XCTAssertEqual(response.episodes.count, 2)
        XCTAssertEqual(response.episodes[0].contentId, "earlier")
        XCTAssertEqual(response.episodes[0].userData?.played, false)
        let selected = try XCTUnwrap(response.episodes.first { $0.contentId == item })
        XCTAssertEqual(selected.seasonNumber, 2)
        XCTAssertEqual(selected.episodeNumber, 3)
        XCTAssertEqual(selected.userData?.isInProgress, true)
        XCTAssertEqual(try XCTUnwrap(selected.userData?.positionSeconds), 1307.7083599, accuracy: 0.0001)
        XCTAssertEqual(selected.files?.first?.fileId, JellyfinAdapter.numberID(source))
        let watch: WatchDetail = try JellyfinAdapter.decode(try adapter.watch(
            try await adapter.rawItem(item), preferences: [:]))
        XCTAssertEqual(watch.versions.first?.audioTracks?.count, 1)
        XCTAssertEqual(watch.versions.first?.subtitleTracks?.count, 1)
        XCTAssertEqual(watch.userData?.positionSeconds, selected.userData?.positionSeconds)
    }

    func testResumeEpisodeRejectsDifferentSeriesOrSeason() async throws {
        for (series, season) in [("other-show", 2), ("show", 1)] {
            let adapter = adapter { request in
                if request.url!.path.hasSuffix("/Episodes") { return (200, ["Items": []]) }
                return (200, ["Id": self.item, "Name": "Wrong route", "Type": "Episode", "SeriesId": series,
                              "ParentIndexNumber": season, "IndexNumber": 3])
            }
            do {
                _ = try await adapter.episodes(seriesID: "show", seasonNumber: "2", resumeEpisodeID: item)
                XCTFail("A different series or season must not be inserted into this page")
            } catch JellyfinError.invalidResponse { }
            session?.invalidateAndCancel()
        }
    }

    func testMissingResumeVersionPreservesSeasonRowsAndTheirWatchState() async throws {
        let adapter = adapter { request in
            if request.url!.path.hasSuffix("/Episodes") {
                return (200, ["Items": [["Id": "earlier", "Name": "Earlier", "Type": "Episode",
                    "SeriesId": "show", "ParentIndexNumber": 2, "IndexNumber": 1,
                    "UserData": ["Played": true, "PlaybackPositionTicks": 0]]]])
            }
            XCTAssertTrue(request.url!.path.hasSuffix("/Items/" + self.item))
            return (404, [:]) // Both the current and legacy item routes are absent.
        }
        let response: EpisodesResponse = try JellyfinAdapter.decode(try await adapter.episodes(
            seriesID: "show", seasonNumber: "2", resumeEpisodeID: item))
        XCTAssertEqual(response.episodes.map(\.contentId), ["earlier"])
        XCTAssertEqual(response.episodes.first?.userData?.played, true)
        XCTAssertEqual(response.episodes.first?.userData?.positionSeconds, 0)
        XCTAssertFalse(response.episodes.contains { $0.contentId == item })
    }

    func testResumeFetchDoesNotHideAuthenticationOrServerFailures() async throws {
        for status in [401, 403, 500] {
            let adapter = adapter { request in
                request.url!.path.hasSuffix("/Episodes") ? (200, ["Items": []]) : (status, [:])
            }
            do {
                _ = try await adapter.episodes(seriesID: "show", seasonNumber: "2", resumeEpisodeID: item)
                XCTFail("Resume failure must propagate: \(status)")
            } catch JellyfinError.signInRequired {
                XCTAssertEqual(status, 401)
            } catch HTTPError.http(let actual, _) {
                XCTAssertEqual(actual, status)
            }
            session?.invalidateAndCancel()
        }
    }

    func testResumeFetchDoesNotHideTransportFailureOrCancellation() async throws {
        for code in [URLError.timedOut, URLError.cancelled] {
            let adapter = adapter { request in
                if request.url!.path.hasSuffix("/Episodes") { return (200, ["Items": []]) }
                throw URLError(code)
            }
            do {
                _ = try await adapter.episodes(seriesID: "show", seasonNumber: "2", resumeEpisodeID: item)
                XCTFail("Transport failures must propagate")
            } catch let error as URLError {
                XCTAssertEqual(error.code, code)
            }
            session?.invalidateAndCancel()
        }
    }

    func testMissingSeasonStillFailsWhenResumeIsMissing() async throws {
        let adapter = adapter { _ in (404, [:]) }
        do {
            _ = try await adapter.episodes(seriesID: "show", seasonNumber: "2", resumeEpisodeID: item)
            XCTFail("Only the optional resume item may be absent")
        } catch HTTPError.http(let status, _) {
            XCTAssertEqual(status, 404)
        }
    }

    func testResumeEpisodeMissingFromSeasonListIsRetained() async throws {
        let adapter = adapter { request in
            if request.url!.path.hasSuffix("/Episodes") { return (200, ["Items": []]) }
            return (200, ["Id": self.item, "Name": "Resume", "Type": "Episode", "SeriesId": "show",
                          "ParentIndexNumber": 2, "IndexNumber": 3,
                          "UserData": ["Played": false, "PlaybackPositionTicks": 50_000_000]])
        }
        let response: EpisodesResponse = try JellyfinAdapter.decode(try await adapter.episodes(
            seriesID: "show", seasonNumber: "2", resumeEpisodeID: item))
        XCTAssertEqual(response.episodes.map(\.contentId), [item])
        XCTAssertEqual(response.episodes.first?.userData?.positionSeconds, 5)
    }

    func testSeriesCardsUseMainPosterAndKeepEpisodeStillsSeparate() throws {
        let adapter = adapter { _ in XCTFail("Artwork mapping needs no metadata request"); return (200, [:]) }
        for kind in ["Episode", "Season"] {
            let raw: [String: Any] = ["Id": item, "Name": "Episode or season", "Type": kind,
                "SeriesId": "parent-series", "ImageTags": ["Primary": "own-art"],
                "SeriesPrimaryImageTag": "series-art"]
            let mapped = try adapter.item(raw)
            let poster = try XCTUnwrap(URLComponents(string: try XCTUnwrap(mapped["posterUrl"] as? String)))
            XCTAssertEqual(poster.path, "/jellyfin/Items/parent-series/Images/Primary")
            XCTAssertEqual(poster.queryItems?.first { $0.name == "tag" }?.value, "series-art")
            let still = try XCTUnwrap(URLComponents(string: try XCTUnwrap(mapped["stillUrl"] as? String)))
            XCTAssertEqual(still.path, "/jellyfin/Items/" + item + "/Images/Primary")
            var missingTag = raw
            missingTag.removeValue(forKey: "SeriesPrimaryImageTag")
            let untagged = try XCTUnwrap(URLComponents(string: try XCTUnwrap(adapter.poster(missingTag))))
            XCTAssertEqual(untagged.path, poster.path)
            XCTAssertNil(untagged.queryItems?.first { $0.name == "tag" })
        }
        for kind in ["Series", "Movie"] {
            let mapped = try adapter.item(["Id": item, "Name": "Title", "Type": kind,
                                           "ImageTags": ["Primary": "own-art"]])
            let poster = try XCTUnwrap(URLComponents(string: try XCTUnwrap(mapped["posterUrl"] as? String)))
            XCTAssertEqual(poster.path, "/jellyfin/Items/" + item + "/Images/Primary")
        }
    }

    func testResumeAndNextUpCardsUseEpisodePreviewWithoutReplacingSeriesPoster() throws {
        let adapter = adapter { _ in return (200, [:]) }
        let mapped = try adapter.item(["Id": item, "Name": "Episode", "Type": "Episode",
            "SeriesId": "parent-series", "ImageTags": ["Primary": "episode-preview"],
            "SeriesPrimaryImageTag": "series-poster", "ParentBackdropItemId": "parent-series",
            "ParentBackdropImageTags": ["series-backdrop"]])
        for row in ["continue_watching", "next_up", "latestmedia_library"] {
            let section = adapter.section(row, row, ["items": [mapped]])
            let card = try XCTUnwrap((section["items"] as? [[String: Any]])?.first)
            XCTAssertEqual(card["posterUrl"] as? String, mapped["posterUrl"] as? String)
            XCTAssertEqual(card["backdropUrl"] as? String,
                mapped[row == "latestmedia_library" ? "backdropUrl" : "stillUrl"] as? String)
            // Home's cards show the series background from the same row.
            XCTAssertEqual(card["seriesBackdropUrl"] as? String,
                row == "latestmedia_library" ? nil : mapped["backdropUrl"] as? String)
        }
        let backdrop = try XCTUnwrap(URLComponents(string: try XCTUnwrap(mapped["backdropUrl"] as? String)))
        XCTAssertEqual(backdrop.path, "/jellyfin/Items/parent-series/Images/Backdrop")
    }

    func testBrowseRequestsOnlyCardMetadataAndKeepsWatchState() async throws {
        let adapter = adapter { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            let fields = query.first { $0.name == "Fields" }?.value ?? ""
            XCTAssertEqual(fields, JellyfinAdapter.browseFields)
            for omitted in ["People", "MediaSources", "MediaStreams", "Chapters"] {
                XCTAssertFalse(fields.split(separator: ",").contains(Substring(omitted)))
            }
            XCTAssertEqual(query.first { $0.name == "EnableUserData" }?.value, "true")
            XCTAssertEqual(query.first { $0.name == "StartIndex" }?.value, "60")
            return (200, ["Items": [["Id": self.item, "Name": "Film", "Type": "Movie",
                "UserData": ["Played": true, "IsFavorite": true]]], "TotalRecordCount": 120])
        }
        let response: CatalogResponse = try JellyfinAdapter.decode(try await adapter.catalog(["offset": "60", "limit": "60"]))
        XCTAssertEqual(response.items.first?.userState?.played, true)
        XCTAssertEqual(response.items.first?.userState?.isFavorite, true)
        XCTAssertEqual(response.total, 120)
        XCTAssertEqual(response.hasMore, true)
    }

    func testLastEpisodeAddedMapsToJellyfinSort() async throws {
        var sortBy: [String?] = []
        let adapter = adapter { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            sortBy.append(query.first { $0.name == "SortBy" }?.value)
            XCTAssertEqual(query.first { $0.name == "IncludeItemTypes" }?.value, "Series")
            return (200, ["Items": [], "TotalRecordCount": 0])
        }
        _ = try await adapter.catalog(["source": "query", "type": "series", "sort": "latest_episode_added", "order": "desc"])
        XCTAssertEqual(sortBy, ["DateLastContentAdded,SortName"])
    }

    func testSearchAllScopeIncludesMoviesAndSeries() async throws {
        var types: [String] = []
        let adapter = adapter { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            types.append(query.first { $0.name == "IncludeItemTypes" }?.value ?? "")
            return (200, ["Items": [], "TotalRecordCount": 0])
        }
        let cases: [(String?, String)] = [("video", "Movie,Series"), (nil, "Movie,Series"), ("unknown", "Movie,Series"),
                                          ("movie", "Movie"), ("series", "Series"), ("episode", "Episode")]
        for (type, expected) in cases {
            var input = ["source": "query", "q": "night"]
            input["type"] = type
            _ = try await adapter.catalog(input)
            XCTAssertEqual(types, [expected], "type=\(type ?? "none")")
            types.removeAll()
        }
    }

    /// Jellyfin turns a title's punctuation into spaces and matches the query
    /// inside it, so `oceans eleven` misses "ocean s eleven". Search's piece
    /// `oce` reaches it as a `SearchTerm`.
    func testSearchPieceFindsTitlesThatSplitTheQuery() async throws {
        var sent: [String] = []
        let adapter = adapter { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            sent.append(["SearchTerm", "IncludeItemTypes", "StartIndex", "Limit"]
                .map { name in query.first { $0.name == name }?.value ?? "" }.joined(separator: "|"))
            return (200, ["Items": [["Id": "33333333333333333333333333333333", "Name": "Ocean's Eleven", "Type": "Movie"],
                                    ["Id": "44444444444444444444444444444444", "Name": "Ocean Waves", "Type": "Movie"],
                                    ["Id": "55555555555555555555555555555555", "Name": "Ocean's Twelve", "Type": "Movie"]],
                          "TotalRecordCount": 3])
        }
        let pieces = SearchMatching.pieces(of: "oceans eleven")
        XCTAssertEqual(pieces, ["oceans", "oce"])
        let raw = try await adapter.catalog(SearchViewModel.pieceQuery(pieces[1], type: SearchMediaType.all.queryValue))
        XCTAssertEqual(sent, ["oce|Movie,Series|0|100"])
        let page: CatalogResponse = try JellyfinAdapter.decode(raw)
        XCTAssertEqual(SearchMatching.matches(in: [page.items], query: "oceans eleven").map(\.title), ["Ocean's Eleven"])
    }

    func testLibraryBrowseAsksJellyfinNotToGroupTitlesIntoCollections() async throws {
        var browse: [String: String] = [:]
        let adapter = adapter { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            if components.path == "/jellyfin/UserViews" {
                return (200, ["Items": [["Id": self.source, "Name": "Movies", "CollectionType": "movies"]]])
            }
            browse = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            return (200, ["Items": [], "TotalRecordCount": 0])
        }
        _ = try await adapter.catalog(["library_id": String(JellyfinAdapter.numberID(source)), "type": "movie"])
        XCTAssertEqual(browse["ParentId"], source)
        XCTAssertEqual(browse["IncludeItemTypes"], "Movie")
        XCTAssertEqual(browse["CollapseBoxSetItems"], "false")
    }

    func testCollectionItemsFollowTheServersDisplayOrder() async throws {
        var requests: [[String: String]] = []
        let adapter = adapter { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            requests.append(Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") }))
            return (200, ["Items": [], "TotalRecordCount": 0])
        }
        _ = try await adapter.catalog(["source": "library_collection", "collection_id": item, "offset": "60", "limit": "60"])
        _ = try await adapter.route(method: "GET", path: "/api/v1/collections/\(item)/items", query: [:], body: nil)
        XCTAssertEqual(requests.count, 2)
        for query in requests {
            XCTAssertEqual(query["ParentId"], item)
            XCTAssertEqual(query["Recursive"], "false")
            XCTAssertEqual(query["CollapseBoxSetItems"], "false")
            XCTAssertNil(query["SortBy"], "A sort would replace the collection's own order")
            XCTAssertNil(query["SortOrder"])
        }
        XCTAssertEqual(requests.first?["StartIndex"], "60")
    }

    func testLibraryDirectoryIsIsolatedByUserServerAndLoginEpochAndExpires() async throws {
        let directory = JellyfinLibraryDirectory()
        let epoch = UUID()
        func connection(server: String = "jellyfin:one", user: String = "one", generation: UUID) -> JellyfinConnection {
            let account = RefreshAccountIdentity(serverId: server, serverURL: "https://media.example.test", credentialGenerationID: generation)
            let auth = CapturedOrdinaryRequestAuth(account: account, credentialOwner: .persistentServer(serverId: server),
                accessToken: "test-token", profileId: user, profileToken: nil)
            return JellyfinConnection(serverURL: account.serverURL, token: auth.accessToken, userID: user, identity: auth)
        }
        let original = connection(generation: epoch)
        let start = Date(timeIntervalSince1970: 1000)
        await directory.remember([["Id": "library-one"]], connection: original, now: start)
        let id = String(JellyfinAdapter.numberID("library-one"))
        let cached = await directory.nativeID(id, connection: original, now: start)
        XCTAssertEqual(cached, "library-one")
        for other in [connection(user: "two", generation: epoch), connection(server: "jellyfin:two", generation: epoch), connection(generation: UUID())] {
            let leaked = await directory.nativeID(id, connection: other, now: start)
            XCTAssertNil(leaked)
        }
        let expired = await directory.nativeID(id, connection: original, now: start.addingTimeInterval(301))
        XCTAssertNil(expired)
    }

    func testDownloadStatusRejectsDelayedAndReplayedUpdates() throws {
        let row: [String: Any] = ["status": "completed", "revision": 2, "updatedAt": "2026-09-20T06:00:02.000Z"]
        XCTAssertNil(try JellyfinDownloads.updatedStatus(row: row, body: ["status": "downloading", "revision": 1, "updated_at": "2026-09-20T06:00:03.000Z"]))
        XCTAssertNil(try JellyfinDownloads.updatedStatus(row: row, body: ["status": "downloading", "revision": 2, "updated_at": "2026-09-20T06:00:01.000Z"]))
        XCTAssertNil(try JellyfinDownloads.updatedStatus(row: row, body: ["status": "downloading", "revision": 2, "updated_at": "2026-09-20T06:00:03.000Z"]))
        let next = try XCTUnwrap(JellyfinDownloads.updatedStatus(row: row, body: ["status": "downloading", "revision": 3, "updated_at": "2026-09-20T06:00:03.000Z"]))
        XCTAssertEqual(next["revision"] as? Int, 3)
        XCTAssertEqual(next["updatedAt"] as? String, "2026-09-20T06:00:03.000Z")
        let completed = try XCTUnwrap(JellyfinDownloads.updatedStatus(row: next, body: ["status": "completed", "revision": 3, "updated_at": "2026-09-20T06:00:04.000Z"]))
        XCTAssertEqual(completed["status"] as? String, "completed")
        XCTAssertThrowsError(try JellyfinDownloads.updatedStatus(row: row, body: ["status": "completed", "updated_at": "invalid-date"]))
    }

    func testLegacySettingsWithoutCapturedIdentityKeepTheirKeyFormat() async throws {
        let adapter = adapter { _ in XCTFail("Local settings must not request the server"); return (500, [:]) }
        let key = "test." + UUID().uuidString
        let path = "/api/v1/settings/" + key
        defer { UserDefaults.standard.removeObject(forKey: "vivid.jellyfin.setting." + adapter.connection.serverURL + "." + user + "." + key) }
        _ = try await adapter.route(method: "PUT", path: path, query: [:], body: ["value": "saved"])
        let value = try await adapter.route(method: "GET", path: path, query: [:], body: nil)
        XCTAssertEqual((value as? [String: Any])?["value"] as? String, "saved")
    }

    @MainActor
    func testReplacementRetiresLastQualifiedPositionAndPreservesPreviewState() async throws {
        var bodies: [[String: Any]] = []
        let adapter = adapter { request in
            bodies.append(try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]))
            return (200, [:])
        }
        let stream = StreamRequest(url: URL(string: "https://media.example.test/stream")!, headers: [:], serverUrl: adapter.connection.serverURL)
        let qualified = JellyfinPlayback(connection: adapter.connection, itemID: item, sourceID: source,
            playSessionID: "old-session", stream: stream, method: "DirectPlay", audioIndex: nil, subtitleIndex: nil, position: 0)
        try await qualified.report(position: 72, isPaused: false)
        try await qualified.retireForReplacement()
        XCTAssertEqual(bodies.last?["PlaySessionId"] as? String, "old-session")
        XCTAssertEqual(bodies.last?["PositionTicks"] as? Int64, 720_000_000)
        let count = bodies.count
        try await qualified.retireForReplacement()
        XCTAssertEqual(bodies.count, count)
        let preview = JellyfinPlayback(connection: adapter.connection, itemID: item, sourceID: source,
            playSessionID: "preview", stream: stream, method: "DirectPlay", audioIndex: nil, subtitleIndex: nil, position: 12)
        try await preview.retireForReplacement()
        XCTAssertEqual(bodies.last?["Failed"] as? Bool, true)
        XCTAssertNil(bodies.last?["PositionTicks"])
    }

    func testProviderIdentityAndBasePathsStaySeparate() throws {
        XCTAssertEqual(MediaServerProvider.forServerID("jellyfin:one"), .jellyfin)
        XCTAssertEqual(MediaServerProvider.forServerID("emby:one"), .emby)
        XCTAssertEqual(MediaServerProvider.forServerID("one"), .silo)
        XCTAssertEqual(try JellyfinConnection.url(serverURL: "https://media.example.test", path: "/Items").path, "/Items")
        XCTAssertEqual(try JellyfinConnection.url(serverURL: "https://media.example.test/media/", path: "/Items").path, "/media/Items")
        XCTAssertEqual(try EmbyConnection.url(serverURL: "https://media.example.test", path: "/Items").path, "/emby/Items")
        XCTAssertThrowsError(try JellyfinConnection.url(serverURL: "https://media.example.test", path: "//other.example/Items"))
        XCTAssertThrowsError(try JellyfinConnection.url(serverURL: "https://media.example.test", path: "/../Items"))
    }

    func testNativeAuthenticationAndUserScope() async throws {
        let adapter = adapter { request in
            XCTAssertEqual(request.url?.path, "/jellyfin/Items")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(query.first { $0.name == "UserId" }?.value, self.user)
            XCTAssertFalse(query.contains { $0.name.lowercased().contains("token") || $0.name == "api_key" })
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("MediaBrowser ") == true)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"test-token\"") == true)
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Profile-Token"))
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Emby-Token"))
            return (200, ["Items": [], "TotalRecordCount": 0])
        }
        _ = try await adapter.items(query: ["UserId":"other-account"])
    }

    private func signInConnection(_ handler: @escaping (URLRequest) throws -> (Int, Any)) -> JellyfinConnection {
        let session = JellyfinRequestStub.session(answering: handler)
        self.session = session
        return JellyfinConnection(serverURL: "https://media.example.test/jellyfin", token: nil, userID: nil,
                                  identity: nil, sessionOverride: session)
    }

    func testQuickConnectStartsWaitsForApprovalAndSignsIn() async throws {
        var requests: [String] = []
        let connection = signInConnection { request in
            requests.append("\(request.httpMethod ?? "") \(request.url!.path)")
            XCTAssertFalse(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=") ?? true)
            switch request.url!.path {
            case "/jellyfin/QuickConnect/Enabled":
                return (200, true)
            case "/jellyfin/QuickConnect/Initiate":
                // Jellyfin 10.8 only accepts GET here.
                return request.httpMethod == "POST" ? (405, [:]) : (200, ["Code": "123456", "Secret": "secret-1", "Authenticated": false])
            case "/jellyfin/QuickConnect/Connect":
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
                XCTAssertEqual(query.first { $0.name == "secret" }?.value, "secret-1")
                return (200, ["Authenticated": true])
            case "/jellyfin/Users/AuthenticateWithQuickConnect":
                let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String]
                XCTAssertEqual(body, ["Secret": "secret-1"])
                return (200, ["AccessToken": "quick-connect-token", "User": ["Id": self.user, "Name": "oidc-user"]])
            default:
                return (404, [:])
            }
        }
        let enabled = try await connection.quickConnectEnabled()
        XCTAssertTrue(enabled)
        let code = try await connection.initiateQuickConnect()
        XCTAssertEqual(code, JellyfinQuickConnectCode(code: "123456", secret: "secret-1"))
        let approved = try await connection.quickConnectApproved(secret: code.secret)
        XCTAssertTrue(approved)
        let login = try await connection.authenticate(quickConnectSecret: code.secret)
        XCTAssertEqual(login, JellyfinLogin(token: "quick-connect-token", userID: user, username: "oidc-user"))
        XCTAssertEqual(requests, [
            "GET /jellyfin/QuickConnect/Enabled",
            "POST /jellyfin/QuickConnect/Initiate",
            "GET /jellyfin/QuickConnect/Initiate",
            "GET /jellyfin/QuickConnect/Connect",
            "POST /jellyfin/Users/AuthenticateWithQuickConnect",
        ])
    }

    func testQuickConnectReportsMissingDisabledAndExpiredRequests() async throws {
        let connection = signInConnection { request in
            switch request.url!.path {
            case "/jellyfin/QuickConnect/Initiate": return (401, [:])
            case "/jellyfin/QuickConnect/Connect": return (404, [:])
            default: return (404, [:])
            }
        }
        do {
            _ = try await connection.quickConnectEnabled()
            XCTFail("A server without the route doesn't offer Quick Connect")
        } catch JellyfinError.quickConnectUnavailable { }
        // Another server's web page for an unknown route isn't "turned off".
        JellyfinRequestStub.handler = { _ in (200, "<html>") }
        do {
            _ = try await connection.quickConnectEnabled()
            XCTFail("An answer other than true or false isn't Jellyfin")
        } catch JellyfinError.quickConnectUnavailable { }
        JellyfinRequestStub.handler = { request in
            switch request.url!.path {
            case "/jellyfin/QuickConnect/Enabled": return (200, false)
            case "/jellyfin/QuickConnect/Initiate": return (401, [:])
            default: return (404, [:])
            }
        }
        let enabled = try await connection.quickConnectEnabled()
        XCTAssertFalse(enabled, "Jellyfin with Quick Connect turned off says false")
        do {
            _ = try await connection.initiateQuickConnect()
            XCTFail("A refused request means Quick Connect is turned off")
        } catch JellyfinError.quickConnectDisabled { }
        do {
            _ = try await connection.quickConnectApproved(secret: "forgotten")
            XCTFail("A forgotten request means the code expired")
        } catch JellyfinError.quickConnectExpired { }
        // Only failures that say nothing about the code keep the wait going.
        for status in [408, 429, 500, 503] {
            XCTAssertTrue(CodeSignIn.isTemporary(HTTPError.http(statusCode: status, body: nil)), "\(status)")
        }
        XCTAssertTrue(CodeSignIn.isTemporary(URLError(.timedOut)))
        XCTAssertFalse(CodeSignIn.isTemporary(URLError(.cancelled)))
        XCTAssertFalse(CodeSignIn.isTemporary(HTTPError.http(statusCode: 400, body: nil)))
        XCTAssertFalse(CodeSignIn.isTemporary(JellyfinError.quickConnectExpired))
        XCTAssertTrue(CodeSignIn.isTemporary(EmbyError.connectUnavailable))
        XCTAssertFalse(CodeSignIn.isTemporary(EmbyError.connectPINExpired))
    }

    func testLegacyJellyfinRetryOnlyForMapped404() async throws {
        var paths: [String] = []
        let adapter = adapter { request in
            paths.append(request.url!.path)
            if paths.count == 1 { return (404, [:]) }
            return (200, ["Id":self.item,"Name":"Example","Type":"Movie"])
        }
        _ = try await adapter.rawItem(item)
        XCTAssertEqual(paths, ["/jellyfin/Items/" + item, "/jellyfin/Users/" + user + "/Items/" + item])
        paths.removeAll()
        JellyfinRequestStub.handler = { request in paths.append(request.url!.path); return (401, [:]) }
        do {
            _ = try await adapter.rawItem(item)
            XCTFail("Rejected credentials must fail without another route or provider")
        } catch JellyfinError.signInRequired { }
        XCTAssertEqual(paths.count, 1)
    }

    func testHomeUsesJellyfinRowsAndArrayLatestResponse() async throws {
        let adapter = adapter { request in
            if ["/jellyfin/UserItems/Resume", "/jellyfin/Shows/NextUp", "/jellyfin/Items/Latest"].contains(request.url!.path) {
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
                let fields = Set((query.first { $0.name == "Fields" }?.value ?? "").split(separator: ",").map(String.init))
                XCTAssertFalse(fields.contains("People"))
                XCTAssertFalse(fields.contains("Chapters"))
                XCTAssertTrue(fields.isDisjoint(with: ["MediaSources", "MediaStreams", "ChildCount",
                                                       "RecursiveItemCount", "PrimaryImageAspectRatio"]))
                XCTAssertEqual(fields, Set(JellyfinAdapter.browseFields.split(separator: ",").map(String.init)))
                XCTAssertEqual(query.first { $0.name == "EnableUserData" }?.value, "true")
            }
            switch request.url!.path {
            case "/jellyfin/UserViews":
                return (200, ["Items":[["Id":"library1","Name":"Films","CollectionType":"movies"]]])
            case "/jellyfin/UserItems/Resume", "/jellyfin/Shows/NextUp":
                return (200, ["Items":[],"TotalRecordCount":0])
            case "/jellyfin/Users/" + self.user:
                return (200, ["Configuration":["LatestItemsExcludes":[]]])
            case "/jellyfin/Items/Latest":
                return (200, [["Id":self.item,"Name":"Example","Type":"Movie"]])
            default:
                XCTFail("Unexpected home endpoint: \(request.url!.path)")
                return (500, [:])
            }
        }
        let result = try await adapter.home()
        let rows = try XCTUnwrap(result["sections"] as? [[String:Any]])
        XCTAssertEqual(rows.compactMap { $0["sectionType"] as? String }, ["continue_watching","next_up","latestmedia_library1"])
        XCTAssertEqual((rows.last?["items"] as? [[String:Any]])?.first?["contentId"] as? String, item)
    }

    /// A Home server with two libraries. `latest` answers each library's
    /// Latest request by its ID; `playback` answers Resume and Next Up.
    private func homeAdapter(
        latest: @escaping (_ library: String) throws -> (Int, Any),
        playback: @escaping () throws -> (Int, Any) = { (200, ["Items": [], "TotalRecordCount": 0]) }
    ) -> JellyfinAdapter {
        adapter { request in
            switch request.url!.path {
            case "/jellyfin/UserViews":
                return (200, ["Items": [
                    ["Id": "library1", "Name": "Films", "CollectionType": "movies"],
                    ["Id": "library2", "Name": "Shows", "CollectionType": "tvshows"],
                ]])
            case "/jellyfin/Users/" + self.user:
                return (200, ["Configuration": ["LatestItemsExcludes": []]])
            case "/jellyfin/UserItems/Resume", "/jellyfin/Shows/NextUp":
                return try playback()
            case "/jellyfin/Items/Latest":
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
                return try latest(query.first { $0.name == "ParentId" }?.value ?? "")
            default:
                XCTFail("Unexpected home endpoint: \(request.url!.path)")
                return (500, [:])
            }
        }
    }

    private func homeRows(_ adapter: JellyfinAdapter) async throws -> [(id: String, titles: [String], count: Int?)] {
        let home = try await adapter.home()
        let sections = try XCTUnwrap(home["sections"] as? [[String: Any]])
        return sections.map { section in
            let items = section["items"] as? [[String: Any]] ?? []
            return (section["id"] as? String ?? "", items.compactMap { $0["title"] as? String }, section["totalCount"] as? Int)
        }
    }

    func testHomeLoadsWhenTheServerRejectsALibraryItHasNeverShown() async throws {
        HomeRowMemory.shared.removeAll()
        defer { HomeRowMemory.shared.removeAll() }
        var failing = true
        let adapter = homeAdapter { library in
            if library == "library2", failing { return (500, [:]) }
            return (200, [["Id": self.item, "Name": "Example", "Type": "Movie"]])
        }
        var rows = try await homeRows(adapter)
        XCTAssertEqual(rows.map(\.id), ["continue_watching", "next_up", "latestmedia_library1", "latestmedia_library2"])
        XCTAssertEqual(rows[2].titles, ["Example"])
        XCTAssertEqual(rows[3].titles, [], "The rejected row stays empty and the rest of Home loads")
        XCTAssertNil(rows[3].count, "A row that failed has an unknown count; zero would read as an empty library")
        XCTAssertEqual(rows[0].count, 0, "A row that loaded with nothing in it is empty for sure")

        failing = false
        rows = try await homeRows(adapter)
        XCTAssertEqual(rows[3].titles, ["Example"])

        // Now Home has shown it, a rejection fails Home as before, so Home
        // keeps the row it shows and tries again.
        failing = true
        do {
            _ = try await adapter.home()
            XCTFail("A row on screen must not be emptied")
        } catch HTTPError.http(let status, _) {
            XCTAssertEqual(status, 500)
        }
    }

    func testARejectedRowHomeHasShownStopsTheLibrariesAfterIt() async throws {
        HomeRowMemory.shared.removeAll()
        let asked = LockedList()
        let libraries = (1...5).map { "library\($0)" }
        let item = self.item
        let adapter = adapter { request in
            switch request.url!.path {
            case "/jellyfin/UserViews":
                return (200, ["Items": libraries.map { ["Id": $0, "Name": $0, "CollectionType": "movies"] }])
            case "/jellyfin/Users/" + self.user:
                return (200, ["Configuration": ["LatestItemsExcludes": []]])
            case "/jellyfin/UserItems/Resume", "/jellyfin/Shows/NextUp":
                return (200, ["Items": [], "TotalRecordCount": 0])
            default:
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
                let library = query.first { $0.name == "ParentId" }?.value ?? ""
                asked.append(library)
                return library == "library1" ? (500, [:]) : (200, [["Id": item, "Name": "Example", "Type": "Movie"]])
            }
        }
        do {
            _ = try await adapter.home(shown: HomeRowRecovery.ShownRows(ids: ["latestmedia_library1"]))
            XCTFail("A row on screen must not be emptied")
        } catch HTTPError.http(let status, _) {
            XCTAssertEqual(status, 500)
        }
        // The second request of the pair is cancelled, so it may or may not
        // have reached the server; nothing after the pair is asked for.
        let requested = Set(asked.values)
        XCTAssertTrue(requested.contains("library1"))
        XCTAssertTrue(requested.isSubset(of: ["library1", "library2"]), "Only the failed row's pair is asked for, as before")

        // A row Home has never shown doesn't stop the rest.
        asked.removeAll()
        _ = try await adapter.home(shown: HomeRowRecovery.ShownRows.none)
        XCTAssertEqual(Set(asked.values), Set(libraries))
        HomeRowMemory.shared.removeAll()
    }

    func testHomeStillFailsWhenEveryRowFailsOrTheFailureIsNotAboutOneRow() async throws {
        HomeRowMemory.shared.removeAll()
        let item = self.item
        let none = HomeRowRecovery.ShownRows.none
        let loaded: (String) throws -> (Int, Any) = { _ in (200, [["Id": item, "Name": "Example", "Type": "Movie"]]) }

        do {
            _ = try await homeAdapter(latest: { _ in (500, [:]) }, playback: { (500, [:]) }).home(shown: none)
            XCTFail("Home with no row loaded must fail")
        } catch HTTPError.http(let status, _) {
            XCTAssertEqual(status, 500)
        }
        do {
            _ = try await homeAdapter(latest: { library in
                if library == "library2" { throw URLError(.notConnectedToInternet) }
                return try loaded(library)
            }).home(shown: none)
            XCTFail("A lost connection must fail Home")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }
        do {
            _ = try await homeAdapter(latest: loaded, playback: { (401, [:]) }).home(shown: none)
            XCTFail("An ended sign-in must fail Home")
        } catch JellyfinError.signInRequired { }
        for status in [408, 429] {
            do {
                _ = try await homeAdapter(latest: { library in
                    library == "library2" ? (status, [:]) : try loaded(library)
                }).home(shown: none)
                XCTFail("HTTP \(status) isn't about one row and must fail Home")
            } catch HTTPError.http(let failed, _) {
                XCTAssertEqual(failed, status)
            }
        }
        HomeRowMemory.shared.removeAll()
    }

    func testFiltersAndDownloadCapabilitiesAvoidEmbyServices() async throws {
        let adapter = adapter { request in
            switch request.url!.path {
            case "/jellyfin/Items/Filters": return (200, ["Genres":["Drama"],"OfficialRatings":["PG"]])
            case "/jellyfin/Users/" + self.user:
                return (200, ["Policy":["EnableContentDownloading":true,"EnableVideoPlaybackTranscoding":self.transcodeAllowed]])
            default: XCTFail("Unexpected endpoint"); return (500, [:])
            }
        }
        let filters = try await adapter.route(method:"GET",path:"/api/v1/catalog/filters",query:[:],body:nil) as? [String:Any]
        XCTAssertEqual(filters?["genres"] as? [String], ["Drama"])
        // Smaller qualities come from the playback transcoder, so they follow
        // the account's transcoding permission, for single items and batches.
        for allowed in [false, true] {
            transcodeAllowed = allowed
            let capability = try await adapter.route(method:"GET",path:"/api/v1/downloads/capability",query:[:],body:nil) as? [String:Any]
            XCTAssertEqual(capability?["qualityPresets"] as? [String], allowed ? DownloadFormat.allCases.map(\.rawValue) : ["original"])
            XCTAssertEqual(capability?["transcodeEnabled"] as? Bool, allowed)
            XCTAssertEqual(capability?["bulkQuality"] as? Bool, allowed)
            XCTAssertEqual(capability?["seasonDownload"] as? Bool, true)
            XCTAssertEqual(capability?["seriesMonitoring"] as? Bool, false)
        }
    }

    func testBatchDownloadsKeepOnlyPresentEpisodesWithAUsableSource() {
        let sources: [[String: Any]] = [["Id": source]]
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
        XCTAssertEqual(JellyfinDownloads.downloadableEpisodes(items).compactMap { $0["Id"] as? String }, ["episode-1", "episode-7"])
    }

    func testBatchDownloadRejectsUnpermittedQualityAndFileChoicesBeforeListingEpisodes() async throws {
        let base: [String: Any] = ["content_id": item, "series": true, "batch_id": "batch-1"]
        for extra in [["quality": "2mbps"], ["file_id": 7], ["episode_id": item], ["season_number": "2"]] as [[String: Any]] {
            var paths: [String] = []
            let adapter = adapter { request in
                paths.append(request.url!.path)
                return (200, ["Policy": ["EnableContentDownloading": true, "EnableVideoPlaybackTranscoding": false]])
            }
            do {
                _ = try await adapter.route(method: "POST", path: "/api/v1/downloads", query: [:], body: base.merging(extra) { _, new in new })
                XCTFail("A smaller batch quality needs transcode permission, and batches choose each episode's file")
            } catch JellyfinError.unsupportedFeature { }
            XCTAssertEqual(paths, ["/jellyfin/Users/\(user)"], "No episode listing")
            session?.invalidateAndCancel()
        }
    }

    func testSeriesAndSeasonBatchesListPresentEpisodesInOneRequest() async throws {
        for season in [2, nil] as [Int?] {
            var listed: [[String: String]] = []
            let adapter = adapter { request in
                let url = try XCTUnwrap(request.url)
                if url.path == "/jellyfin/Users/" + self.user { return (200, ["Policy": ["EnableContentDownloading": true]]) }
                XCTAssertEqual(url.path, "/jellyfin/Shows/\(self.item)/Episodes")
                listed.append(Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }))
                return (200, ["Items": [["Id": self.item, "Type": "Episode", "IsMissing": true, "MediaSources": [["Id": self.source]]]]])
            }
            var body: [String: Any] = ["content_id": item, "series": true, "quality": "original", "batch_id": "batch-1"]
            body["season_number"] = season
            do {
                _ = try await adapter.route(method: "POST", path: "/api/v1/downloads", query: [:], body: body)
                XCTFail("Only missing episodes leaves nothing to download")
            } catch JellyfinDownloads.BatchError.noEpisodes { }
            XCTAssertEqual(listed.count, 1)
            let query = try XCTUnwrap(listed.first)
            XCTAssertEqual(query["Season"], season.map { String($0) })
            XCTAssertEqual(query["IsMissing"], "false")
            XCTAssertEqual(query["UserId"], user)
            XCTAssertEqual(query["EnableUserData"], "true")
            XCTAssertEqual(query["Fields"], JellyfinAdapter.fields)
            XCTAssertEqual(query["SortBy"], "ParentIndexNumber,IndexNumber")
            session?.invalidateAndCancel()
        }
        XCTAssertEqual(JellyfinDownloads.BatchError.noEpisodes.localizedDescription, "No downloadable episodes were found.")
        XCTAssertEqual(JellyfinDownloads.BatchError.alreadyDownloaded.localizedDescription, "All available episodes are already downloaded.")
    }

    func testBatchEpisodesCarryTheRequestBatchIDInServerOrder() throws {
        let adapter = adapter { _ in XCTFail("Building registrations makes no requests"); return (500, [:]) }
        let sources: [[String: Any]] = [["Id": source, "Size": 1234]]
        let items: [[String: Any]] = [
            ["Id": "episode-2", "Name": "Two", "Type": "Episode", "MediaSources": sources],
            ["Id": "episode-3", "Type": "Episode", "MediaSources": sources],
            ["Id": "episode-1", "Name": "One", "Type": "Episode", "MediaSources": sources]
        ]
        let body: [String: Any] = ["content_id": item, "series": true, "batch_id": "batch-1"]
        let built = try JellyfinDownloads.batchEpisodes(items, body: body, adapter: adapter)
        XCTAssertEqual(built.map { $0.itemID }, ["episode-2", "episode-1"], "An episode without a title can't be mapped and is skipped")
        XCTAssertEqual(Set(built.map { $0.id }).count, 2)
        for episode in built {
            XCTAssertTrue(episode.id.hasPrefix("jellyfin-"))
            XCTAssertEqual(episode.entry["itemID"] as? String, episode.itemID)
            let stored = try XCTUnwrap(episode.entry["row"] as? [String: Any])
            for row in [episode.row, stored] {
                XCTAssertEqual(row["id"] as? String, episode.id)
                XCTAssertEqual(row["contentId"] as? String, item, "Episode rows name their series")
                XCTAssertEqual(row["episodeId"] as? String, episode.itemID)
                XCTAssertEqual(row["batchId"] as? String, "batch-1")
                XCTAssertEqual(row["status"] as? String, "ready")
                XCTAssertEqual(row["quality"] as? String, "original")
            }
        }
    }

    func testBatchEpisodesStreamTheChosenQuality() throws {
        let adapter = adapter { _ in XCTFail("Building registrations makes no requests"); return (500, [:]) }
        let streams: [[String: Any]] = [
            ["Type": "Subtitle", "Index": 3, "Codec": "subrip", "Language": "eng", "IsExternal": false],
            ["Type": "Subtitle", "Index": 4, "Codec": "PGSSUB", "Language": "eng", "IsExternal": false]
        ]
        let sources: [[String: Any]] = [["Id": source, "Size": 1234, "RunTimeTicks": 36_000_000_000, "DefaultAudioStreamIndex": 2,
                                         "MediaStreams": streams]]
        let items: [[String: Any]] = [["Id": "episode-1", "Name": "One", "Type": "Episode", "MediaSources": sources]]
        let body: [String: Any] = ["content_id": item, "season_number": 1, "batch_id": "batch-1"]
        // An original file already carries its embedded subtitles; a transcode
        // leaves them out, so the text one is saved beside it (never the bitmap).
        let original = try XCTUnwrap(JellyfinDownloads.batchEpisodes(items, body: body, adapter: adapter).first)
        XCTAssertEqual(((original.entry["manifest"] as? [String: Any])?["subtitles"] as? [[String: Any]])?.count, 0)
        let built = try JellyfinDownloads.batchEpisodes(items, body: body, format: .fiveMbps, adapter: adapter)
        let subtitles = try XCTUnwrap((built.first?.entry["manifest"] as? [String: Any])?["subtitles"] as? [[String: Any]])
        XCTAssertEqual(subtitles.map { $0["index"] as? Int }, [3])
        XCTAssertEqual(subtitles.first?["external"] as? Bool, false)
        XCTAssertEqual(subtitles.first?["format"] as? String, "srt")
        let episode = try XCTUnwrap(built.first)
        XCTAssertEqual(StreamedTranscodeDownload.format(of: episode.entry), .fiveMbps)
        XCTAssertEqual(episode.entry["audioStreamIndex"] as? Int, 2)
        for row in [episode.row, try XCTUnwrap(episode.entry["row"] as? [String: Any])] {
            XCTAssertEqual(row["quality"] as? String, "5mbps")
            XCTAssertEqual(row["contentId"] as? String, item, "Episode rows still name their series")
            XCTAssertEqual(row["batchId"] as? String, "batch-1")
            XCTAssertEqual(row["fileSize"] as? Int64, StreamedTranscodeDownload.estimatedBytes(format: .fiveMbps, durationSeconds: 3600))
        }
        XCTAssertEqual((episode.entry["manifest"] as? [String: Any])?["container"] as? String, "mp4")
    }

    func testBatchRetriesUnfinishedStoredEpisodesAndSkipsTheRest() {
        func built(_ itemID: String) -> JellyfinDownloads.BatchEpisode {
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
            "old-5": entry("old-5", "episode-5", "completed"),
            "old-6a": entry("old-6a", "episode-6", "completed"),
            "old-6b": entry("old-6b", "episode-6", "downloading"),
            "old-6c": entry("old-6c", "episode-6", "ready")
        ]
        let result = JellyfinDownloads.batchResult(built: (1...6).map { built("episode-\($0)") }, stored: stored)
        XCTAssertEqual(result.fresh.map { $0.id }, ["new-episode-1", "new-episode-4"], "A copy awaiting deletion doesn't count")
        XCTAssertEqual(result.fresh.map { $0.entry["itemID"] as? String }, ["episode-1", "episode-4"])
        XCTAssertEqual(result.rows.compactMap { $0["id"] as? String }, ["new-episode-1", "old-2", "old-3", "new-episode-4", "old-6b"],
                       "One row per episode in built order, reusing unfinished stored copies and skipping completed ones")
        XCTAssertEqual(result.rows.compactMap { $0["status"] as? String }, Array(repeating: "ready", count: 5))
        XCTAssertEqual(result.rows.compactMap { $0["batchId"] as? String }, ["batch-2", "batch-1", "batch-1", "batch-2", "batch-1"])
        let skipped = JellyfinDownloads.batchResult(built: [built("episode-5")], stored: stored)
        XCTAssertTrue(skipped.fresh.isEmpty)
        XCTAssertTrue(skipped.rows.isEmpty, "Nothing to return, so the request fails as already downloaded")
    }

    /// The Jellyfin core asks for fragmented MP4 only from a server that
    /// reports a Jellyfin version (10 or later). An Emby server saved as a
    /// Jellyfin account, or one whose version can't be read, keeps the
    /// earlier MPEG-TS H.264 profile.
    @MainActor
    func testPlaybackAsksForFragmentedMP4OnlyFromAConfirmedJellyfinServer() async throws {
        func profiles(version: String?) async throws -> [[String: Any]] {
            var bodies: [[String: Any]] = []
            let media: [String: Any] = ["Id": source, "Container": "mkv", "RunTimeTicks": 6_000_000_000,
                "SupportsDirectPlay": false, "SupportsTranscoding": true,
                "MediaStreams": [["Type": "Video", "Index": 0, "Codec": "h264"], ["Type": "Audio", "Index": 1, "Codec": "aac"]]]
            let stub = adapter { request in
                if request.url!.path.hasSuffix("/System/Info/Public") {
                    guard let version else { return (500, [:]) }
                    return (200, ["Id": "server", "Version": version])
                }
                guard request.url!.path.hasSuffix("/PlaybackInfo") else { return (200, [:]) }
                bodies.append(try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]))
                var playable = media
                playable["TranscodingUrl"] = "/videos/\(self.item)/master.m3u8?MediaSourceId=\(self.source)"
                return (200, ["MediaSources": [playable], "PlaySessionId": "session"])
            }
            // Each call is a new server address, so no cached version carries over.
            let connection = JellyfinConnection(
                serverURL: "https://media-\(UUID().uuidString.lowercased()).example.test/jellyfin", token: "test-token",
                userID: user, identity: nil, sessionOverride: stub.connection.sessionOverride)
            let adapter = JellyfinAdapter(connection: connection)
            let raw: [String: Any] = ["Id": item, "Name": "Example", "Type": "Movie", "MediaSources": [media]]
            let detail: WatchDetail = try JellyfinAdapter.decode(adapter.watch(raw, preferences: [:]))
            let metadata = JellyfinPlayback.Metadata(connection: connection, raw: raw, detail: detail)
            _ = try await JellyfinPlayback.prepare(metadata: metadata, detail: detail, version: XCTUnwrap(detail.versions.first),
                                                   start: 0, audioOrdinal: 0, subtitleIndex: nil, bitrateKbps: nil, quality: nil)
            let profile = try XCTUnwrap(bodies.first?["DeviceProfile"] as? [String: Any])
            return try XCTUnwrap(profile["TranscodingProfiles"] as? [[String: Any]])
        }
        let jellyfin = try await profiles(version: "10.11.11")
        XCTAssertEqual(jellyfin.map { $0["Container"] as? String }, ["mp4", "ts"])
        for version in ["4.9.1.90", nil] as [String?] {
            let legacy = try await profiles(version: version)
            XCTAssertEqual(legacy.map { $0["Container"] as? String }, ["ts"], version ?? "unreadable")
            XCTAssertEqual(legacy.first?["VideoCodec"] as? String, "h264", version ?? "unreadable")
            XCTAssertEqual(legacy.first?["MaxAudioChannels"] as? String, "2", version ?? "unreadable")
        }
    }

    @MainActor
    func testPlaybackNegotiationReportingAndPreviewRetirement() async throws {
        var requests: [URLRequest] = []
        let media: [String:Any] = ["Id":source,"Container":"mkv","RunTimeTicks":6_000_000_000,
            "SupportsDirectPlay":true,"SupportsTranscoding":false,
            "MediaStreams":[["Type":"Video","Index":0,"Codec":"h264"],["Type":"Audio","Index":2,"Codec":"aac"]]]
        let adapter = adapter { request in
            requests.append(request)
            if request.url!.path.hasSuffix("/PlaybackInfo") {
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
                XCTAssertEqual(body["AutoOpenLiveStream"] as? Bool, false, "Negotiation must not allocate an open stream")
                XCTAssertEqual(body["UserId"] as? String, self.user)
                XCTAssertEqual(body["MediaSourceId"] as? String, self.source)
                XCTAssertEqual(body["AudioStreamIndex"] as? Int, 2)
                return (200, ["MediaSources":[media],"PlaySessionId":"play-session"])
            }
            return (200, [:])
        }
        let raw: [String:Any] = ["Id":item,"Name":"Example","Type":"Movie","MediaSources":[media]]
        let detail: WatchDetail = try JellyfinAdapter.decode(adapter.watch(raw, preferences:[:]))
        let metadata = JellyfinPlayback.Metadata(connection:adapter.connection,raw:raw,detail:detail)
        let (prepared, playback) = try await JellyfinPlayback.prepare(metadata:metadata,detail:detail,
            version:XCTUnwrap(detail.versions.first),start:10,audioOrdinal:0,subtitleIndex:nil,bitrateKbps:nil,quality:nil)
        XCTAssertEqual(prepared.session.playMethod, "DirectPlay")
        XCTAssertEqual(playback.stream.url.path, "/jellyfin/Videos/" + item + "/stream")
        try await playback.ping()
        try await playback.stopWithoutProgress()
        XCTAssertEqual(requests.suffix(2).map { $0.url!.path }, ["/jellyfin/Sessions/Playing/Ping","/jellyfin/Sessions/Playing/Stopped"])
        let stop = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(requests.last?.httpBody)) as? [String:Any])
        XCTAssertEqual(stop["Failed"] as? Bool, true)
        XCTAssertNil(stop["PositionTicks"])

        let reporting = JellyfinPlayback(connection:adapter.connection,itemID:item,sourceID:source,playSessionID:"reporting",
            stream:playback.stream,method:"DirectPlay",audioIndex:2,subtitleIndex:nil,position:0,
            audioStreamIndexes:[2,3])
        try await reporting.report(position:65,isPaused:false)
        let started = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(requests.last?.httpBody)) as? [String:Any])
        XCTAssertEqual(started["AudioStreamIndex"] as? Int, 2)
        XCTAssertEqual(started["SubtitleStreamIndex"] as? Int, -1)
        // After a switch to the second audio track and a server subtitle file,
        // progress names them rather than the tracks the session started with.
        reporting.update(playingTracks: .init(audioOrdinal: 1, subtitle: .serverStream(6)))
        try await reporting.report(position:68,isPaused:false)
        let switched = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(requests.last?.httpBody)) as? [String:Any])
        XCTAssertEqual(switched["AudioStreamIndex"] as? Int, 3)
        XCTAssertEqual(switched["SubtitleStreamIndex"] as? Int, 6)
        try await reporting.report(position:70,isPaused:true,stopping:true)
        XCTAssertEqual(requests.suffix(4).map { $0.url!.path }, ["/jellyfin/Sessions/Playing","/jellyfin/Sessions/Playing/Progress","/jellyfin/Sessions/Playing/Progress","/jellyfin/Sessions/Playing/Stopped"])
        let final = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(requests.last?.httpBody)) as? [String:Any])
        XCTAssertEqual(final["PositionTicks"] as? Int64, 700_000_000)
    }

    /// A transcode carries only text subtitles beside it, so a PGS pick is
    /// asked for again as a burn-in once the server says it will transcode.
    @MainActor
    func testATranscodeDrawsABitmapPickInAndMountsOnlyTextBeside() async throws {
        var bodies: [[String:Any]] = []
        let media: [String:Any] = ["Id":source,"Container":"mkv","RunTimeTicks":6_000_000_000,
            "SupportsDirectPlay":false,"SupportsTranscoding":true,
            "MediaStreams":[["Type":"Video","Index":0,"Codec":"hevc","Width":3840,"Height":2160],
                            ["Type":"Audio","Index":1,"Codec":"truehd"],
                            ["Type":"Subtitle","Index":2,"Codec":"subrip","Language":"eng"],
                            ["Type":"Subtitle","Index":3,"Codec":"PGSSUB","Language":"eng","IsForced":true]]]
        let adapter = adapter { request in
            guard request.url!.path.hasSuffix("/PlaybackInfo") else { return (200, [:]) }
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            bodies.append(body)
            let index = body["SubtitleStreamIndex"] as? Int ?? -1
            let session = index < 0 ? "probe" : "burned"
            var playable = media
            playable["TranscodingUrl"] = "/videos/\(self.item)/master.m3u8?MediaSourceId=\(self.source)&PlaySessionId=\(session)"
                + (index < 0 ? "&TranscodeReasons=ContainerBitrateExceedsLimit" : "&SubtitleStreamIndex=\(index)&SubtitleMethod=Encode")
                + "&api_key=secret&ApiKey=secret"
            return (200, ["MediaSources":[playable],"PlaySessionId":session])
        }
        let raw: [String:Any] = ["Id":item,"Name":"Example","Type":"Movie","MediaSources":[media]]
        let detail: WatchDetail = try JellyfinAdapter.decode(adapter.watch(raw, preferences:[:]))
        let metadata = JellyfinPlayback.Metadata(connection:adapter.connection,raw:raw,detail:detail)
        let version = try XCTUnwrap(detail.versions.first)
        let burnIn = ServerSubtitleBurnIn.bitmapStreamIndex(3, in: version)
        XCTAssertEqual(burnIn, 3)
        let (prepared, playback) = try await JellyfinPlayback.prepare(metadata:metadata,detail:detail,version:version,start:10,
            audioOrdinal:0,subtitleIndex:nil,bitrateKbps:4_000,quality:"720p",burnInSubtitleIndex:burnIn)
        XCTAssertEqual(bodies.map { $0["SubtitleStreamIndex"] as? Int }, [-1, 3])
        XCTAssertEqual(prepared.session.playMethod, "Transcode")
        XCTAssertEqual(prepared.session.sessionId, "burned")
        XCTAssertEqual(playback.subtitleIndex, 3, "Progress reports name the burned-in stream")
        // Jellyfin's `TranscodingUrl` is relative to the server's base path.
        XCTAssertEqual(playback.stream.url.path, "/jellyfin/videos/\(item)/master.m3u8")
        let query = try XCTUnwrap(playback.stream.url.query)
        XCTAssertTrue(query.contains("SubtitleMethod=Encode"))
        XCTAssertFalse(query.contains("api_key"))
        XCTAssertFalse(query.lowercased().contains("apikey"), "Jellyfin 10.11 appends the token as ApiKey")
        let items = try XCTUnwrap(URLComponents(url: playback.stream.url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertFalse(items.contains { StreamRequest.credentialQueryNames.contains($0.name.lowercased()) })
        XCTAssertEqual(prepared.transcodeSubtitles, ServerTranscodeSubtitles(burnedIndex: 3, failedIndex: nil, copiesVideo: false))
        XCTAssertEqual(prepared.conversionReason, .selectedQuality, "A 4K film at 720p")
        XCTAssertEqual(prepared.serverHLSDelivery, PlaybackProtocolV3.PlanDelivery.transcodeHLS)
        XCTAssertEqual(prepared.session.subtitleUrls?.map(\.index), [2], "Only text travels beside the transcode")
    }

    // MARK: - Skip markers

    func testMediaSegmentsBecomeTheVersionsSkipMarkers() async throws {
        var paths: [String] = []
        let adapter = adapter { request in
            paths.append(request.url!.path)
            return (200, ["Items": [
                ["Type": "Outro", "StartTicks": 25_000_000_000, "EndTicks": 26_000_000_000],
                ["Type": "Intro", "StartTicks": 900_000_000, "EndTicks": 1_800_000_000],
                ["Type": "Intro", "StartTicks": 100_000_000, "EndTicks": 600_000_000],
                ["Type": "Recap", "StartTicks": 0, "EndTicks": 0],
                ["Type": "Commercial", "StartTicks": 0, "EndTicks": 50_000_000],
            ]])
        }
        let raw = await adapter.addingMediaSegments(to: ["MediaSources": [["Id": source]]])
        XCTAssertEqual(paths, ["/jellyfin/MediaSegments/\(source)"])
        let sources = try XCTUnwrap(raw["MediaSources"] as? [[String: Any]])
        let version: FileVersion = try JSONDecoder().decode(
            FileVersion.self, from: JSONSerialization.data(withJSONObject: adapter.version(sources[0])))
        XCTAssertEqual(version.intro, TimeRange(start: 10, end: 60), "The earliest intro wins")
        XCTAssertEqual(version.credits, TimeRange(start: 2500, end: 2600))
        XCTAssertNil(version.recap, "An empty segment is ignored")
    }

    /// A download asks for its own file's segments as its transfer starts.
    func testADownloadsManifestGetsItsFilesSkipMarkers() async throws {
        let ticks = 10_000_000
        var paths: [String] = []
        let answering = adapter { request in
            paths.append(request.url?.path ?? "")
            return (200, ["Items": [["Type": "Intro", "StartTicks": 60 * ticks, "EndTicks": 150 * ticks],
                                    ["Type": "Outro", "StartTicks": 3_300 * ticks, "EndTicks": 3_600 * ticks],
                                    ["Type": "Recap", "StartTicks": 0, "EndTicks": 45 * ticks]]])
        }
        let markers = await JellyfinDownloads.skipMarkers(sourceID: source, adapter: answering)
        XCTAssertEqual(paths, ["/jellyfin/MediaSegments/\(source)"])
        XCTAssertEqual(markers, ["intro": ["start": 60, "end": 150], "credits": ["start": 3_300, "end": 3_600],
                                 "recap": ["start": 0, "end": 45]])

        // Saved beside the rest, they reach the offline file.
        let raw: [String: Any] = ["Id": "episode-1", "Name": "Pilot", "Type": "Episode", "RunTimeTicks": 3_600 * ticks]
        let fields = try JellyfinDownloads.manifest(
            id: "download", raw: raw, source: ["Id": source, "RunTimeTicks": 3_600 * ticks], adapter: answering)
        let saved = try JSONDecoder().decode(OfflineManifest.self, from: JSONSerialization.data(
            withJSONObject: fields.merging(markers) { _, marker in marker }))
        XCTAssertEqual(saved.title, "Pilot")
        XCTAssertEqual(saved.intro, TimeRange(start: 60, end: 150))
        XCTAssertEqual(saved.credits, TimeRange(start: 3_300, end: 3_600))
        XCTAssertEqual(saved.recap, TimeRange(start: 0, end: 45))

        // An older server, or a refusal, leaves the download as it was.
        for status in [401, 404, 500] {
            let refused = await JellyfinDownloads.skipMarkers(sourceID: source, adapter: adapter { _ in (status, [:]) })
            XCTAssertTrue(refused.isEmpty, "\(status)")
        }
    }

    func testMissingMediaSegmentsNeverFailPlayback() async {
        let adapter = adapter { _ in (404, [:]) }
        let raw: [String: Any] = ["Id": item, "MediaSources": [["Id": source]]]
        let result = await adapter.addingMediaSegments(to: raw)
        let sources = result["MediaSources"] as? [[String: Any]]
        XCTAssertNil(sources?.first?[JellyfinAdapter.mediaSegmentsKey])
    }

    /// A refused segments request is sent, then quietly leaves the source
    /// without markers. `optionalData` never goes through `handle()`, the 401
    /// handling that retires the token and signs out, while the main requests
    /// still do.
    func testRefusedMediaSegmentsNeverSignOut() async throws {
        for status in [401, 403, 500] {
            var paths: [String] = []
            let adapter = adapter { request in paths.append(request.url!.path); return (status, [:]) }
            let raw: [String: Any] = ["Id": item, "MediaSources": [["Id": source]]]
            let result = await adapter.addingMediaSegments(to: raw)
            XCTAssertNil((result["MediaSources"] as? [[String: Any]])?.first?[JellyfinAdapter.mediaSegmentsKey], "\(status)")
            let optional = await adapter.connection.optionalData("/MediaSegments/\(source)")
            XCTAssertNil(optional, "\(status)")
            XCTAssertEqual(paths, Array(repeating: "/jellyfin/MediaSegments/\(source)", count: 2), "\(status)")
            session?.invalidateAndCancel()
        }
        let adapter = adapter { _ in (401, [:]) }
        do {
            _ = try await adapter.rawItem(item)
            XCTFail("A main request still reports the refused sign-in")
        } catch JellyfinError.signInRequired { }
    }

    func testOneNullProviderIDKeepsTheOthers() throws {
        let adapter = adapter { _ in (200, [:]) }
        let value = try adapter.item([
            "Id": item, "Name": "Show", "Type": "Series",
            "ProviderIds": ["Tmdb": "1396", "Imdb": "tt0903747", "TvRage": NSNull()],
        ])
        XCTAssertEqual(value["tmdbId"] as? String, "1396")
        XCTAssertEqual(value["imdbId"] as? String, "tt0903747")
    }

    /// Replies shaped as Jellyfin 10.10 and 10.11 serialise them (PascalCase,
    /// N-format GUIDs, string enums, tick counts as numbers, nulls left out)
    /// go through playback's metadata load and the skip lookup's series read
    /// exactly as `JellyfinPlayback.loadMetadata` and `loadVividMarkers` use
    /// them, and end with a TheIntroDB identity.
    func testRealJellyfinRepliesReachTheSkipLookup() async throws {
        let series = "6f2c5d1e8b3a4c7d9e0f1a2b3c4d5e6f"
        let season = "0a1b2c3d4e5f60718293a4b5c6d7e8f9"
        let episode = "9e8d7c6b5a4f40312e1d0c9b8a7f6e5d"
        let episodeJSON = """
        {"Name":"Pilot","ServerId":"0123456789abcdef0123456789abcdef","Id":"\(episode)",
         "Etag":"5b3f0e2c9a8d7e6f","DateCreated":"2024-03-02T10:15:30.1234567Z","CanDelete":false,"CanDownload":true,
         "HasSubtitles":true,"Container":"mkv","SortName":"001 - 0001 - Pilot",
         "PremiereDate":"2008-01-20T00:00:00.0000000Z","ExternalUrls":[],
         "MediaSources":[{"Protocol":"File","Id":"\(episode)","Path":"/media/tv/Show/Season 01/S01E01.mkv",
           "Type":"Default","Container":"mkv","Size":2147483648,"Name":"S01E01","IsRemote":false,
           "ETag":"7c1d","RunTimeTicks":34923520000,"ReadAtNativeFramerate":false,"IgnoreDts":false,
           "IgnoreIndex":false,"GenPtsInput":false,"SupportsTranscoding":true,"SupportsDirectStream":true,
           "SupportsDirectPlay":true,"IsInfiniteStream":false,"RequiresOpening":false,"RequiresClosing":false,
           "RequiresLooping":false,"SupportsProbing":true,"VideoType":"VideoFile",
           "MediaStreams":[
             {"Codec":"h264","TimeBase":"1/1000","VideoRange":"SDR","VideoRangeType":"SDR","DisplayTitle":"1080p H264 SDR",
              "IsInterlaced":false,"BitRate":7300000,"BitDepth":8,"RefFrames":1,"IsDefault":true,"IsForced":false,
              "IsHearingImpaired":false,"Height":1080,"Width":1920,"AverageFrameRate":23.976025,
              "RealFrameRate":23.976025,"Profile":"High","Type":"Video","AspectRatio":"16:9","Index":0,
              "IsExternal":false,"IsTextSubtitleStream":false,"SupportsExternalStream":false,"PixelFormat":"yuv420p",
              "Level":41,"IsAnamorphic":false},
             {"Codec":"ac3","Language":"eng","TimeBase":"1/1000","DisplayTitle":"English - Dolby Digital - 5.1 - Default",
              "IsInterlaced":false,"ChannelLayout":"5.1","BitRate":640000,"Channels":6,"SampleRate":48000,
              "IsDefault":true,"IsForced":false,"IsHearingImpaired":false,"Type":"Audio","Index":1,"IsExternal":false,
              "IsTextSubtitleStream":false,"SupportsExternalStream":false,"Level":0},
             {"Codec":"subrip","Language":"eng","TimeBase":"1/1000","DisplayTitle":"English - SUBRIP",
              "IsInterlaced":false,"IsDefault":false,"IsForced":false,"IsHearingImpaired":false,"Type":"Subtitle",
              "Index":2,"IsExternal":false,"IsTextSubtitleStream":true,"SupportsExternalStream":true,"Level":0}],
           "MediaAttachments":[],"Formats":[],"Bitrate":7940000,"RequiredHttpHeaders":{},
           "TranscodingSubProtocol":"http","DefaultAudioStreamIndex":1,"DefaultSubtitleStreamIndex":-1,
           "HasSegments":true}],
         "Path":"/media/tv/Show/Season 01/S01E01.mkv","Overview":"A teacher turns to crime.","Taglines":[],
         "Genres":["Drama"],"CommunityRating":8.2,"RunTimeTicks":34923520000,"PlayAccess":"Full",
         "ProductionYear":2008,"IndexNumber":1,"ParentIndexNumber":1,"RemoteTrailers":[],
         "ProviderIds":{"Tvdb":"349232","Imdb":"tt0959621","Tmdb":"62085"},"IsHD":true,"IsFolder":false,
         "ParentId":"\(season)","Type":"Episode","People":[],"Studios":[],"GenreItems":[],
         "ParentLogoItemId":"\(series)","ParentBackdropItemId":"\(series)","ParentBackdropImageTags":["b4c1"],
         "LocalTrailerCount":0,"UserData":{"PlaybackPositionTicks":0,"PlayCount":0,"IsFavorite":false,
           "Played":false,"Key":"81189001001","ItemId":"\(episode)"},
         "SeriesName":"Show","SeriesId":"\(series)","SeasonId":"\(season)","SpecialFeatureCount":0,
         "PrimaryImageAspectRatio":1.7777777777777777,"SeriesPrimaryImageTag":"a9e2","SeasonName":"Season 1",
         "VideoType":"VideoFile","ImageTags":{"Primary":"e3f4"},"BackdropImageTags":[],"ParentLogoImageTag":"c7d8",
         "Chapters":[{"StartPositionTicks":0,"Name":"Chapter 1","ImageDateModified":"0001-01-01T00:00:00.0000000Z"}],
         "LocationType":"FileSystem","MediaType":"Video","LockedFields":[],"LockData":false,"Width":1920,"Height":1080}
        """
        let seriesJSON = """
        {"Name":"Show","ServerId":"0123456789abcdef0123456789abcdef","Id":"\(series)","Etag":"1f2e",
         "DateCreated":"2024-03-02T10:15:30.1234567Z","DateLastMediaAdded":"2024-03-02T10:20:00.0000000Z",
         "CanDelete":false,"CanDownload":false,"SortName":"Show","PremiereDate":"2008-01-20T00:00:00.0000000Z",
         "ExternalUrls":[{"Name":"IMDb","Url":"https://www.imdb.com/title/tt0903747"}],"Path":"/media/tv/Show",
         "EnableMediaSourceDisplay":true,"OfficialRating":"TV-MA","Overview":"A chemistry teacher.",
         "Taglines":[],"Genres":["Drama","Crime"],"CommunityRating":8.9,"CriticRating":96,
         "CumulativeRunTimeTicks":2700000000000,"RunTimeTicks":27000000000,"PlayAccess":"Full",
         "ProductionYear":2008,"RemoteTrailers":[],
         "ProviderIds":{"Tmdb":"1396","Imdb":"tt0903747","Tvdb":"81189","TvRage":"18164"},
         "IsFolder":true,"ParentId":"f0e1d2c3b4a5968778695a4b3c2d1e0f","Type":"Series",
         "People":[{"Name":"Lead Actor","Id":"1234abcd5678ef901234abcd5678ef90","Role":"Teacher","Type":"Actor",
           "PrimaryImageTag":"9a8b"}],
         "Studios":[{"Name":"Network","Id":"abcdefabcdefabcdefabcdefabcdefab"}],"GenreItems":[],
         "LocalTrailerCount":0,"UserData":{"UnplayedItemCount":62,"PlaybackPositionTicks":0,"PlayCount":0,
           "IsFavorite":false,"Played":false,"Key":"81189","ItemId":"\(series)"},
         "RecursiveItemCount":62,"ChildCount":5,"SpecialFeatureCount":0,"Status":"Ended","AirDays":[],
         "PrimaryImageAspectRatio":0.6666666666666666,"ImageTags":{"Primary":"p1","Logo":"l1"},
         "BackdropImageTags":["b1"],"LocationType":"FileSystem","MediaType":"Unknown",
         "EndDate":"2013-09-29T00:00:00.0000000Z","LockedFields":[],"LockData":false}
        """
        // Intro Skipper's segments as `GET /MediaSegments/{itemId}` returns them.
        let segmentsJSON = """
        {"Items":[
          {"Id":"5d4c3b2a19087f6e5d4c3b2a19087f6e","ItemId":"\(episode)","Type":"Intro",
           "StartTicks":612000000,"EndTicks":1129000000},
          {"Id":"6e5d4c3b2a19087f6e5d4c3b2a19087f","ItemId":"\(episode)","Type":"Outro",
           "StartTicks":33000000000,"EndTicks":34923520000}],
         "TotalRecordCount":2,"StartIndex":0}
        """
        var paths: [String] = []
        let adapter = adapter { request in
            let path = request.url!.path
            paths.append(path)
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            XCTAssertEqual(query.first { $0.name == "UserId" }?.value, self.user)
            let body: String
            switch path {
            case "/jellyfin/Items/\(episode)": body = episodeJSON
            case "/jellyfin/Items/\(series)": body = seriesJSON
            case "/jellyfin/MediaSegments/\(episode)": body = segmentsJSON
            default: return (404, [:])
            }
            return (200, try JSONSerialization.jsonObject(with: Data(body.utf8)))
        }

        // Playback's metadata load: the item, its segments, then the watch
        // detail through a plain decoder.
        let raw = await adapter.addingMediaSegments(to: try await adapter.rawItem(episode))
        let watch = try JSONDecoder().decode(
            WatchDetail.self,
            from: JSONSerialization.data(withJSONObject: adapter.watch(raw, preferences: [:])))
        XCTAssertEqual(watch.type, "episode")
        XCTAssertEqual(watch.seriesId, series)
        XCTAssertEqual(watch.seasonNumber, 1)
        XCTAssertEqual(watch.episodeNumber, 1)
        let version = try XCTUnwrap(watch.versions.first)
        XCTAssertEqual(version.fileId, JellyfinAdapter.numberID(episode))
        XCTAssertEqual(try XCTUnwrap(version.duration), 3492.352, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(version.intro?.start), 61.2, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(version.intro?.end), 112.9, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(version.credits?.start), 3300, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(version.credits?.end), 3492.352, accuracy: 0.0001)

        // The lookup's series read: the catalogue route, decoded as the
        // shared HTTP client decodes it.
        let seriesID = try XCTUnwrap(watch.seriesId)
        let reply = try await adapter.route(method: "GET", path: "/api/v1/catalog/items/\(seriesID)", query: [:], body: nil)
        let detail = try HTTPClient.makeJSONDecoder().decode(
            ItemDetail.self, from: JSONSerialization.data(withJSONObject: reply, options: [.fragmentsAllowed]))
        XCTAssertEqual(detail.type, "series")
        XCTAssertEqual(detail.tmdbId, "1396", "The series' TMDB ID, never the episode's")
        XCTAssertEqual(detail.imdbId, "tt0903747")
        let identity = VividIntroDBClient.Episode(
            imdbID: detail.imdbId ?? "", season: try XCTUnwrap(watch.seasonNumber),
            episode: try XCTUnwrap(watch.episodeNumber), tmdbID: detail.tmdbId.flatMap(Int.init))
        XCTAssertEqual(identity.theIntroDBIdentifier, URLQueryItem(name: "tmdb_id", value: "1396"))
        XCTAssertEqual(paths, [
            "/jellyfin/Items/\(episode)", "/jellyfin/MediaSegments/\(episode)", "/jellyfin/Items/\(series)",
        ])
    }

    // MARK: Local trailers and special features

    private static let trailerID = "a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1"
    private static let makingOfID = "b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2"
    private static let deletedID = "c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3"
    private static let shortID = "d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4"
    private static let looseID = "e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5"

    private static var localTrailers: [[String: Any]] {
        [
            ["Id": trailerID, "Name": "Official Trailer", "Type": "Trailer", "MediaType": "Video",
             "RunTimeTicks": 1_460_000_000, "ImageTags": ["Primary": "p1"]],
            ["Id": "../bad", "Name": "Unusable ID"],
        ]
    }

    private static var specialFeatures: [[String: Any]] {
        [
            ["Id": makingOfID, "Name": "Making Of", "Type": "Video", "MediaType": "Video", "ExtraType": "BehindTheScenes",
             "RunTimeTicks": 6_004_000_000, "ImageTags": ["Thumb": "t2"]],
            ["Id": deletedID, "Name": "Cut Ending", "ExtraType": "DeletedScene", "BackdropImageTags": ["b3"]],
            ["Id": shortID, "Name": "", "ExtraType": "Short"],
            ["Id": looseID, "Name": "Loose File", "ExtraType": "Unknown"],
            ["Id": "f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6", "Name": "Theme", "ExtraType": "ThemeVideo"],
            ["Id": "a7a7a7a7a7a7a7a7a7a7a7a7a7a7a7a7", "Name": "Score", "MediaType": "Audio"],
            // Already in the trailers list: kept once, as a trailer.
            ["Id": trailerID, "Name": "Official Trailer", "ExtraType": "Clip"],
        ]
    }

    private static func movieWithExtras(_ id: String, counts: [String: Any] = [:]) -> [String: Any] {
        let movie: [String: Any] = ["Id": id, "Name": "Example Film", "Type": "Movie", "RunTimeTicks": 60_000_000_000,
                                    "LocalTrailerCount": 1, "SpecialFeatureCount": 4]
        return movie.merging(counts) { _, new in new }
    }

    func testExtrasMapLocalTrailersAndSpecialFeaturesIntoItemExtras() throws {
        let base = "https://media.example.test/jellyfin"
        let rows = JellyfinExtras.extras(
            trailers: try JSONSerialization.data(withJSONObject: Self.localTrailers),
            features: try JSONSerialization.data(withJSONObject: Self.specialFeatures),
            serverURL: base)
        let extras: [ItemExtra] = try JellyfinAdapter.decode(rows)
        XCTAssertEqual(extras, [
            ItemExtra(contentId: Self.trailerID, kind: "trailer", title: "Official Trailer", durationSeconds: 146,
                      thumbnailUrl: "\(base)/Items/\(Self.trailerID)/Images/Primary?maxWidth=780&quality=90&tag=p1"),
            ItemExtra(contentId: Self.makingOfID, kind: "behind_the_scenes", title: "Making Of", durationSeconds: 600,
                      thumbnailUrl: "\(base)/Items/\(Self.makingOfID)/Images/Thumb?maxWidth=780&quality=90&tag=t2"),
            ItemExtra(contentId: Self.deletedID, kind: "deleted_scene", title: "Cut Ending",
                      thumbnailUrl: "\(base)/Items/\(Self.deletedID)/Images/Backdrop?maxWidth=780&quality=90&tag=b3"),
            ItemExtra(contentId: Self.shortID, kind: "short"),
            ItemExtra(contentId: Self.looseID, kind: "other", title: "Loose File"),
        ])
        XCTAssertEqual(extras.map { TrailerRailEntry.local($0).title },
                       ["Official Trailer", "Making Of", "Cut Ending", "Extra", "Loose File"])

        XCTAssertEqual(JellyfinExtras.kind(extraType: nil, fallback: "trailer"), "trailer")
        XCTAssertEqual(JellyfinExtras.kind(extraType: "Featurette", fallback: "other"), "featurette")
        XCTAssertEqual(JellyfinExtras.kind(extraType: "Clip", fallback: "other"), "clip")
        XCTAssertNil(JellyfinExtras.kind(extraType: "ThemeSong", fallback: "other"))

        // A list that failed, or isn't a list, adds nothing.
        XCTAssertTrue(JellyfinExtras.extras(trailers: nil, features: nil, serverURL: base).isEmpty)
        XCTAssertTrue(JellyfinExtras.extras(trailers: Data("oops".utf8), features: Data("{}".utf8), serverURL: base).isEmpty)
        let item: [String: Any] = ["contentId": self.item]
        XCTAssertNil(JellyfinExtras.merging([], into: item)["extras"])
    }

    func testExtrasAreAskedForOnlyWhereTheItemCanHaveThem() {
        func wanted(_ raw: [String: Any]) -> [Bool] {
            let wanted = JellyfinExtras.wanted(raw)
            return [wanted.trailers, wanted.features]
        }
        XCTAssertEqual(wanted(["Type": "Movie"]), [true, true], "Counts the server didn't send still try")
        XCTAssertEqual(wanted(["Type": "Series", "LocalTrailerCount": 0, "SpecialFeatureCount": 3]), [false, true])
        XCTAssertEqual(wanted(["Type": "Movie", "LocalTrailerCount": 1, "SpecialFeatureCount": 0]), [true, false])
        XCTAssertEqual(wanted(["Type": "Movie", "LocalTrailerCount": 0, "SpecialFeatureCount": 0]), [false, false])
        for type in ["Episode", "Season", "BoxSet", "Person"] {
            XCTAssertEqual(wanted(["Type": type, "LocalTrailerCount": 2, "SpecialFeatureCount": 2]), [false, false], type)
        }

        XCTAssertEqual(JellyfinExtras.basePath(itemID: item, userID: user, legacy: false), "/Items/\(item)")
        XCTAssertEqual(JellyfinExtras.basePath(itemID: item, userID: user, legacy: true), "/Users/\(user)/Items/\(item)")
        XCTAssertNil(JellyfinExtras.basePath(itemID: item, userID: nil, legacy: true))
    }

    /// The detail route asks for the two counts, reads both lists as the
    /// account's user and returns them on the detail. A list that is
    /// refused, fails or is missing leaves the detail without it.
    func testDetailRouteAddsExtrasAndSurvivesEitherListFailing() async throws {
        let itemPath = "/jellyfin/Items/\(item)"
        let paths = RecordedValues()
        let fields = RecordedValues()
        func detail(trailers: Int, features: Int, counts: [String: Any] = [:]) async throws -> ItemDetail {
            let raw = Self.movieWithExtras(item, counts: counts)
            let adapter = adapter { request in
                let path = request.url!.path
                paths.append(path)
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertEqual(query.first { $0.name == "UserId" }?.value, self.user)
                switch path {
                case itemPath:
                    fields.append(query.first { $0.name == "Fields" }?.value ?? "")
                    return (200, raw)
                case itemPath + "/LocalTrailers":
                    if trailers == 0 { throw URLError(.timedOut) }
                    return (trailers, trailers == 200 ? Self.localTrailers : [])
                case itemPath + "/SpecialFeatures":
                    if features == 0 { throw URLError(.timedOut) }
                    return (features, features == 200 ? Self.specialFeatures : [])
                default:
                    return (404, [:])
                }
            }
            let routed = try await adapter.route(method: "GET", path: "/api/v1/catalog/items/\(item)", query: ["extras": "1"], body: nil)
            session?.invalidateAndCancel()
            return try HTTPClient.makeJSONDecoder().decode(
                ItemDetail.self, from: JSONSerialization.data(withJSONObject: routed, options: [.fragmentsAllowed]))
        }
        let featureIDs = [Self.makingOfID, Self.deletedID, Self.shortID, Self.looseID]

        let both = try await detail(trailers: 200, features: 200)
        XCTAssertEqual(both.extras?.map(\.contentId), [Self.trailerID] + featureIDs)
        XCTAssertEqual(both.extras?.first?.kind, "trailer")
        XCTAssertEqual(paths.take(), [itemPath, itemPath + "/LocalTrailers", itemPath + "/SpecialFeatures"])
        XCTAssertEqual(fields.take(), [JellyfinAdapter.fields + ",LocalTrailerCount,SpecialFeatureCount"])

        // A status of 0 stands for a request that fails without an answer.
        for status in [0, 401, 403, 404, 500] {
            let featuresOnly = try await detail(trailers: status, features: 200)
            XCTAssertEqual(featuresOnly.title, "Example Film", "\(status)")
            XCTAssertEqual(featuresOnly.extras?.map(\.contentId), featureIDs + [Self.trailerID], "\(status)")
            let trailersOnly = try await detail(trailers: 200, features: status)
            XCTAssertEqual(trailersOnly.extras?.map(\.contentId), [Self.trailerID], "\(status)")
            let neither = try await detail(trailers: status, features: status)
            XCTAssertEqual(neither.title, "Example Film", "\(status)")
            XCTAssertNil(neither.extras, "\(status)")
        }

        // A count of zero skips that list's request.
        _ = paths.take()
        let noTrailers = try await detail(trailers: 200, features: 200, counts: ["LocalTrailerCount": 0])
        XCTAssertEqual(noTrailers.extras?.map(\.contentId), featureIDs + [Self.trailerID])
        XCTAssertEqual(paths.take(), [itemPath, itemPath + "/SpecialFeatures"])
        let none = try await detail(trailers: 200, features: 200, counts: ["LocalTrailerCount": 0, "SpecialFeatureCount": 0])
        XCTAssertNil(none.extras)
        XCTAssertEqual(paths.take(), [itemPath])
    }

    /// The extras requests carry a real captured sign-in. A 401 there must
    /// not retire it or post a session expiry, and the detail still loads.
    func testRefusedExtrasRequestsKeepTheSignInAndTheDetail() async throws {
        let identity = try await installThemeTestSession(serverID: "jellyfin:extras-test-\(UUID().uuidString)", token: "test-token")
        let itemPath = "/jellyfin/Items/\(item)"
        let movie = Self.movieWithExtras(item)
        let paths = RecordedValues()
        let stub = adapter { request in
            paths.append(request.url!.path)
            return request.url!.path == itemPath ? (200, movie) : (401, [:])
        }
        let signedIn = JellyfinAdapter(connection: JellyfinConnection(
            serverURL: stub.connection.serverURL, token: identity.accessToken, userID: user,
            identity: identity, sessionOverride: stub.connection.sessionOverride))
        let expired = expectation(forNotification: .vividSessionExpired, object: nil)
        expired.isInverted = true

        let routed = try await signedIn.route(method: "GET", path: "/api/v1/catalog/items/\(item)", query: ["extras": "1"], body: nil)
        let detail = try HTTPClient.makeJSONDecoder().decode(
            ItemDetail.self, from: JSONSerialization.data(withJSONObject: routed, options: [.fragmentsAllowed]))
        XCTAssertEqual(detail.title, "Example Film")
        XCTAssertNil(detail.extras)
        XCTAssertEqual(paths.take(), [itemPath, itemPath + "/LocalTrailers", itemPath + "/SpecialFeatures"])

        await fulfillment(of: [expired], timeout: 0.5)
        let current = await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: identity)
        XCTAssertEqual(current, identity, "The token, account and profile are unchanged")
        try await signedIn.connection.validate()
    }

    // MARK: Theme music

    func testThemeSongLookupInheritsOnlyForSeasonsAndEpisodesAndReadsGUIDOwner() async throws {
        let owner = "44444444444444444444444444444444"
        var queries: [[String: String]] = []
        let adapter = adapter { request in
            XCTAssertEqual(request.url?.path, "/jellyfin/Items/\(self.item)/ThemeSongs")
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            queries.append(Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") }))
            return (200, ["Items": [["Id": self.source, "Container": "ogg,mp3"]], "TotalRecordCount": 1, "OwnerId": owner])
        }
        for type in ["movie", "series", "season", "episode"] {
            let lookup = await JellyfinThemeMusic.lookup(
                for: ThemeMusicItem(contentID: item, type: type, seriesID: nil), connection: adapter.connection)
            XCTAssertEqual(lookup, .found(ThemeSongLookup(ownerID: owner, songID: source, container: "mp3")), type)
        }
        XCTAssertEqual(queries.map { $0["inheritFromParent"] }, ["false", "false", "true", "true"],
                       "A movie or series without a theme must not walk up into its folders")
        XCTAssertEqual(Set(queries.compactMap { $0["UserId"] }), [user], "The connection adds the account's own user")

        // An empty GUID means the title itself, and a container may only be on the media source.
        JellyfinRequestStub.handler = { _ in
            (200, ["Items": [["Id": self.source, "MediaSources": [["Container": "flac"]]]],
                   "OwnerId": "00000000-0000-0000-0000-000000000000"])
        }
        let own = await JellyfinThemeMusic.lookup(
            for: ThemeMusicItem(contentID: item, type: "movie", seriesID: nil), connection: adapter.connection)
        XCTAssertEqual(own, .found(ThemeSongLookup(ownerID: item, songID: source, container: "flac")))
    }

    /// Only a 2xx reply with an empty list says the title has no theme; a
    /// refusal tries no older route and, like any other missing answer, is
    /// a failure that doesn't cut a song already playing.
    func testThemeSongLookupTellsNoThemeFromNoAnswerAndTriesNoOtherRoute() async throws {
        var paths: [String] = []
        let adapter = adapter { request in paths.append(request.url!.path); return (401, [:]) }
        let lookup = await JellyfinThemeMusic.lookup(
            for: ThemeMusicItem(contentID: item, type: "season", seriesID: nil), connection: adapter.connection)
        XCTAssertEqual(lookup, .failed)
        XCTAssertEqual(paths, ["/jellyfin/Items/\(item)/ThemeSongs"])
        JellyfinRequestStub.handler = { _ in (200, ["Items": [], "TotalRecordCount": 0]) }
        let none = await JellyfinThemeMusic.lookup(
            for: ThemeMusicItem(contentID: item, type: "movie", seriesID: nil), connection: adapter.connection)
        XCTAssertEqual(none, ThemeSongLookupResult.none)

        let failures: [(String, (URLRequest) throws -> (Int, Any))] = [
            ("404", { _ in (404, [:]) }),
            ("network", { _ in throw URLError(.notConnectedToInternet) }),
            ("not an object", { _ in (200, []) }),
        ]
        for (name, handler) in failures {
            JellyfinRequestStub.handler = handler
            let failed = await JellyfinThemeMusic.lookup(
                for: ThemeMusicItem(contentID: item, type: "movie", seriesID: nil), connection: adapter.connection)
            XCTAssertEqual(failed, .failed, name)
        }
    }

    /// The theme requests carry a real captured sign-in, installed in the
    /// shared token store the connection checks before and after each
    /// request, so a 401 there could retire it. It must not: the sign-in
    /// and its token stay, and no session expiry is posted.
    func testRefusedThemeRequestsKeepTheSignInAndPostNoSessionExpiry() async throws {
        let identity = try await installThemeTestSession(serverID: "jellyfin:theme-test-\(UUID().uuidString)", token: "test-token")
        var paths: [String] = []
        let stub = adapter { request in paths.append(request.url!.path); return (401, [:]) }
        let connection = JellyfinConnection(serverURL: stub.connection.serverURL, token: identity.accessToken, userID: user,
                                            identity: identity, sessionOverride: stub.connection.sessionOverride)
        let expired = expectation(forNotification: .vividSessionExpired, object: nil)
        expired.isInverted = true

        let lookup = await JellyfinThemeMusic.lookup(
            for: ThemeMusicItem(contentID: item, type: "episode", seriesID: nil), connection: connection)
        XCTAssertEqual(lookup, .failed)
        let stream = await JellyfinThemeMusic.stream(
            for: ThemeSongLookup(ownerID: item, songID: source, container: "mp3"), connection: connection)
        XCTAssertNil(stream)
        XCTAssertEqual(paths, ["/jellyfin/Items/\(item)/ThemeSongs", "/jellyfin/Audio/\(source)/stream.mp3"],
                       "Both requests went out under the captured sign-in")

        await fulfillment(of: [expired], timeout: 0.5)
        let current = await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: identity)
        XCTAssertEqual(current, identity, "The token, account and profile are unchanged")
        let token = await TokenStore.shared.getAccessToken()
        XCTAssertEqual(token, "test-token")
        try await connection.validate()
    }

    func testThemeSongStreamDownloadsWithHeaderAuthToAPlayableFile() async throws {
        var requests: [String] = []
        let adapter = adapter { request in
            requests.append(request.url!.absoluteString)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"test-token\"") == true)
            XCTAssertFalse(request.url!.absoluteString.lowercased().contains("api_key"))
            XCTAssertFalse(request.url!.absoluteString.contains("test-token"))
            return (200, ["song": "bytes"])
        }
        let base = "https://media.example.test/jellyfin"
        let stream = await JellyfinThemeMusic.stream(
            for: ThemeSongLookup(ownerID: item, songID: source, container: "m4a"), connection: adapter.connection)
        let file = try XCTUnwrap(stream?.url)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(file.isFileURL)
        XCTAssertEqual(file.pathExtension, "m4a")
        XCTAssertEqual(stream?.headers, [:], "A local file needs no headers")
        XCTAssertEqual(requests, ["\(base)/Audio/\(source)/stream.m4a?UserId=\(user)&static=true"])

        // An unnamed container whose download isn't a playable format is asked for again as mp3.
        requests.removeAll()
        let converted = await JellyfinThemeMusic.stream(
            for: ThemeSongLookup(ownerID: item, songID: source, container: nil), connection: adapter.connection)
        let convertedFile = try XCTUnwrap(converted?.url)
        defer { try? FileManager.default.removeItem(at: convertedFile) }
        XCTAssertEqual(convertedFile.pathExtension, "mp3")
        XCTAssertEqual(requests, [
            "\(base)/Audio/\(source)/stream?UserId=\(user)&static=true",
            "\(base)/Audio/\(source)/stream.mp3?UserId=\(user)&audioCodec=mp3",
        ])

        // A refusal is quiet, and a bad song ID never reaches the server.
        requests.removeAll()
        JellyfinRequestStub.handler = { request in requests.append(request.url!.path); return (401, [:]) }
        let refused = await JellyfinThemeMusic.stream(
            for: ThemeSongLookup(ownerID: item, songID: source, container: "mp3"), connection: adapter.connection)
        XCTAssertNil(refused)
        let invalid = await JellyfinThemeMusic.stream(
            for: ThemeSongLookup(ownerID: item, songID: "a/b", container: "mp3"), connection: adapter.connection)
        XCTAssertNil(invalid)
        XCTAssertEqual(requests.count, 1)

        XCTAssertEqual(try JellyfinThemeMusic.streamURL(serverURL: base, songID: source, container: "opus").absoluteString,
                       "\(base)/Audio/\(source)/stream.mp3?audioCodec=mp3")
    }
}

/// Request details gathered from the stub's thread while requests run
/// side by side.
private final class RecordedValues: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func append(_ value: String) { lock.lock(); defer { lock.unlock() }; values.append(value) }
    /// The values so far, sorted, and starts again.
    func take() -> [String] {
        lock.lock(); defer { lock.unlock() }
        defer { values = [] }
        return values.sorted()
    }
}

/// Strings recorded from the request stub's thread and read by the test.
private final class LockedList: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var values: [String] { lock.withLock { stored } }
    func append(_ value: String) { lock.withLock { stored.append(value) } }
    func removeAll() { lock.withLock { stored.removeAll() } }
}

private final class JellyfinRequestStub: URLProtocol {
    // Read and written only while `lock` is held. Not a `Mutex`, because the
    // handler is a test's closure returning `Any`, which isn't Sendable.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedHandler: ((URLRequest) throws -> (Int, Any))?
    static var handler: ((URLRequest) throws -> (Int, Any))? {
        get { lock.lock(); defer { lock.unlock() }; return storedHandler }
        set { lock.lock(); defer { lock.unlock() }; storedHandler = newValue }
    }
    /// The session whose requests are answered. A request a test left behind
    /// can start after the next test has set its handler, and must not reach it.
    nonisolated(unsafe) private static var storedSession: String?
    private static let sessionHeader = "X-Stub-Session"
    static func session(answering handler: @escaping (URLRequest) throws -> (Int, Any)) -> URLSession {
        let id = UUID().uuidString
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [JellyfinRequestStub.self]
        configuration.httpAdditionalHeaders = [sessionHeader: id]
        lock.withLock { (storedSession, storedHandler) = (id, handler) }
        return URLSession(configuration: configuration)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            var request = request
            if request.httpBody == nil, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating:0,count:4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer,maxLength:buffer.count)
                    guard count >= 0 else { throw URLError(.cannotDecodeContentData) }
                    if count == 0 { break }
                    data.append(contentsOf:buffer.prefix(count))
                }
                request.httpBody = data
            }
            // A request still in flight after its test ended fails on its own
            // instead of asserting into the next test.
            // Both are read at once, or the next test could set its own between.
            let (current, answer) = Self.lock.withLock { (Self.storedSession, Self.storedHandler) }
            guard let handler = answer, request.value(forHTTPHeaderField: Self.sessionHeader) == current else {
                client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
                return
            }
            let (status, body) = try handler(request)
            let response = HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:nil,headerFields:nil)!
            client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client?.urlProtocol(self,didLoad:try JSONSerialization.data(withJSONObject:body,options:.fragmentsAllowed))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self,didFailWithError:error) }
    }
    override func stopLoading() { }
}
