import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

final class TraktClientTests: XCTestCase {
    // MARK: Availability

    func testTraktNeedsAClientIDAndKeepsASecretOnlyWhenOneIsSet() {
        XCTAssertNil(TraktApp.parse(info: [:]))
        XCTAssertNil(TraktApp.parse(info: ["VividTraktClientID": "  ", "VividTraktClientSecret": "secret"]))
        XCTAssertNil(TraktApp.parse(info: ["VividTraktClientID": "$(VIVID_TRAKT_CLIENT_ID)",
                                           "VividTraktClientSecret": "$(VIVID_TRAKT_CLIENT_SECRET)"]),
                     "A build setting Xcode didn't expand is not a credential")
        XCTAssertNil(TraktApp.parse(info: ["VividTraktClientID": "a b", "VividTraktClientSecret": "secret"]))
        XCTAssertEqual(TraktApp.parse(info: ["VividTraktClientID": " id ", "VividTraktClientSecret": "secret"]),
                       TraktApp.Credentials(clientID: "id", clientSecret: "secret"))
        XCTAssertEqual(TraktApp.parse(info: ["VividTraktClientID": "id", "VividTraktClientSecret": ""]),
                       TraktApp.Credentials(clientID: "id", clientSecret: nil),
                       "Trakt's current apps have no secret, so a client ID alone is enough")
        XCTAssertEqual(TraktApp.parse(info: ["VividTraktClientID": "id",
                                             "VividTraktClientSecret": "$(VIVID_TRAKT_CLIENT_SECRET)"]),
                       TraktApp.Credentials(clientID: "id", clientSecret: nil))
    }

    func testAnUnconfiguredClientNeverSendsARequest() async {
        let stub = TraktTestTransport()
        stub.handler = { _ in XCTFail("An unconfigured client must not reach Trakt"); return (500, "{}", [:]) }
        TraktStubProtocol.transport = stub
        for (id, secret) in [("", ""), ("", "secret")] {
            do {
                _ = try await client(id: id, secret: secret).requestDeviceCode()
                XCTFail("Expected notConfigured")
            } catch { XCTAssertEqual(error as? TraktFailure, .notConfigured) }
        }
        XCTAssertTrue(stub.requests.isEmpty)
    }

    func testAnAppWithoutASecretSignsInRefreshesAndRevokesWithoutOne() async throws {
        let bodies = try await signInRefreshAndRevokeBodies(secret: nil)
        for body in bodies {
            XCTAssertEqual(body["client_id"] as? String, "test-client")
            XCTAssertNil(body["client_secret"], "A public app sends no secret, not an empty one")
        }
        let emptySecret = try await signInRefreshAndRevokeBodies(secret: "")
        XCTAssertTrue(emptySecret.allSatisfy { $0["client_secret"] == nil }, "An empty secret is treated as none")
    }

    func testAnAppWithASecretStillSendsItToSignInRefreshAndRevoke() async throws {
        let bodies = try await signInRefreshAndRevokeBodies(secret: "test-secret")
        for body in bodies {
            XCTAssertEqual(body["client_id"] as? String, "test-client")
            XCTAssertEqual(body["client_secret"] as? String, "test-secret")
        }
    }

    /// Polls a device code, refreshes and revokes through a client, and
    /// returns the three request bodies in that order.
    private func signInRefreshAndRevokeBodies(secret: String?) async throws -> [[String: Any]] {
        let stub = TraktTestTransport()
        stub.handler = { request in
            switch request.url?.path {
            case "/oauth/device/token": return (400, "{}", [:])
            case "/oauth/token":
                return (200, #"{"access_token":"new-access","refresh_token":"new-refresh","token_type":"bearer","expires_in":86400}"#, [:])
            case "/oauth/revoke": return (200, "{}", [:])
            default: XCTFail("Unexpected request \(request.url?.path ?? "")"); return (500, "{}", [:])
            }
        }
        TraktStubProtocol.transport = stub
        let client = client(secret: secret)
        let poll = try await client.pollToken(deviceCode: "device")
        XCTAssertEqual(poll, .pending)
        let tokens = try await client.refresh(refreshToken: "old-refresh")
        XCTAssertEqual(tokens.refreshToken, "new-refresh")
        await client.revoke(token: "access")
        XCTAssertEqual(stub.requests.map { $0.url?.path ?? "" }, ["/oauth/device/token", "/oauth/token", "/oauth/revoke"])
        let bodies = try stub.bodies.map { try XCTUnwrap($0) }
        XCTAssertEqual(bodies[0]["code"] as? String, "device")
        XCTAssertEqual(bodies[1]["refresh_token"] as? String, "old-refresh")
        XCTAssertEqual(bodies[1]["redirect_uri"] as? String, "urn:ietf:wg:oauth:2.0:oob")
        XCTAssertEqual(bodies[2]["token"] as? String, "access")
        return bodies
    }

    // MARK: Sign-in

    func testDeviceCodeAndTokenPollStatuses() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let code = try TraktClient.parseDeviceAuthorization(["device_code": "secret-device", "user_code": "5055CC52",
            "verification_url": "https://trakt.tv/activate", "expires_in": 600, "interval": 1], now: now)
        XCTAssertEqual(code.userCode, "5055CC52")
        XCTAssertEqual(code.verificationURL.absoluteString, "https://trakt.tv/activate")
        XCTAssertEqual(code.interval, 5, "Never poll faster than five seconds")
        XCTAssertEqual(code.expiresAt, now.addingTimeInterval(600))
        XCTAssertThrowsError(try TraktClient.parseDeviceAuthorization(["device_code": "a", "user_code": "b",
            "verification_url": "http://trakt.tv/activate", "expires_in": 600], now: now), "Only an https page is opened")

        let approved = try TraktClient.parsePoll(status: 200, json: ["access_token": "at", "refresh_token": "rt",
            "token_type": "bearer", "expires_in": 86_400, "scope": "public", "created_at": 1_000_000], now: now)
        XCTAssertEqual(approved, .approved(TraktTokens(accessToken: "at", refreshToken: "rt",
                                                        expiresAt: now.addingTimeInterval(86_400))))
        XCTAssertEqual(try TraktClient.parsePoll(status: 400, json: nil, now: now), .pending)
        XCTAssertEqual(try TraktClient.parsePoll(status: 404, json: nil, now: now), .invalidCode)
        XCTAssertEqual(try TraktClient.parsePoll(status: 409, json: nil, now: now), .alreadyUsed)
        XCTAssertEqual(try TraktClient.parsePoll(status: 410, json: nil, now: now), .expired)
        XCTAssertEqual(try TraktClient.parsePoll(status: 418, json: nil, now: now), .denied)
        XCTAssertEqual(try TraktClient.parsePoll(status: 429, json: nil, now: now), .slowDown)
        XCTAssertThrowsError(try TraktClient.parsePoll(status: 401, json: nil, now: now)) {
            XCTAssertEqual($0 as? TraktFailure, .notConfigured)
        }
        XCTAssertThrowsError(try TraktClient.parsePoll(status: 503, json: nil, now: now)) {
            XCTAssertEqual($0 as? TraktFailure, .unavailable)
        }
    }

    func testTokenExpiryUsesCreatedAtOnlyWhenTheClockRoughlyAgrees() throws {
        let now = Date(timeIntervalSince1970: 2_000_000)
        func tokens(_ created: Int) throws -> TraktTokens {
            try TraktClient.parseTokens(["access_token": "a", "refresh_token": "r", "token_type": "bearer",
                                         "expires_in": 86_400, "created_at": created], now: now)
        }
        XCTAssertEqual(try tokens(2_000_000 - 600).expiresAt, now.addingTimeInterval(86_400 - 600))
        XCTAssertEqual(try tokens(2_000_000 + 600).expiresAt, now.addingTimeInterval(86_400), "Never counts from later than now")
        XCTAssertEqual(try tokens(2_000_000 - 10 * 86_400).expiresAt, now.addingTimeInterval(86_400),
                       "A clock days out is ignored rather than refreshing on every request")
        XCTAssertThrowsError(try TraktClient.parseTokens(["access_token": "a b", "refresh_token": "r", "expires_in": 10], now: now))
        XCTAssertThrowsError(try TraktClient.parseTokens(["access_token": "a", "refresh_token": "r", "token_type": "mac",
                                                          "expires_in": 10], now: now))
    }

    func testRefreshSendsTheRefreshTokenAndClientSecret() {
        let body = TraktClient.refreshBody(refreshToken: "rt", clientID: "id", clientSecret: "secret")
        XCTAssertEqual(body["refresh_token"] as? String, "rt")
        XCTAssertEqual(body["client_id"] as? String, "id")
        XCTAssertEqual(body["client_secret"] as? String, "secret")
        XCTAssertEqual(body["redirect_uri"] as? String, "urn:ietf:wg:oauth:2.0:oob")
        XCTAssertEqual(body["grant_type"] as? String, "refresh_token")
    }

    @MainActor
    func testA401RefreshesOnceAndKeepsTheRotatedTokens() async throws {
        let stub = TraktTestTransport()
        stub.handler = { request in
            switch (request.url?.path, request.value(forHTTPHeaderField: "Authorization")) {
            case ("/sync/last_activities", "Bearer old-access"?): return (401, "{}", [:])
            case ("/oauth/token", _):
                return (200, #"{"access_token":"new-access","refresh_token":"new-refresh","token_type":"bearer","expires_in":86400}"#, [:])
            case ("/sync/last_activities", "Bearer new-access"?):
                return (200, #"{"all":"2026-12-01T00:00:00.000Z","watchlist":{"updated_at":"2026-12-01T00:00:00.000Z"}}"#, [:])
            default: XCTFail("Unexpected request \(request.url?.path ?? "")"); return (500, "{}", [:])
            }
        }
        TraktStubProtocol.transport = stub
        let vault = makeVault()
        defer { _ = vault.keychain.deleteAllItems() }
        let old = TraktTokens(accessToken: "old-access", refreshToken: "old-refresh", expiresAt: Date().addingTimeInterval(86_400))
        XCTAssertTrue(vault.write(old, scope: "scope-a"))
        let client = client()
        let session = TraktSession(scope: "scope-a", tokens: old, vault: vault, client: client)
        let activities = try await session.authorised { try await client.activities(token: $0) }
        XCTAssertEqual(activities.watchlist["watchlist"], "2026-12-01T00:00:00.000Z")
        XCTAssertEqual(stub.requests.map { $0.url?.path ?? "" }, ["/sync/last_activities", "/oauth/token", "/sync/last_activities"])
        XCTAssertEqual(session.tokens.refreshToken, "new-refresh")
        XCTAssertEqual(vault.read(scope: "scope-a")?.refreshToken, "new-refresh", "Trakt replaced the refresh token, so the new one is saved")
        let refresh = try XCTUnwrap(stub.bodies[1])
        XCTAssertEqual(refresh["refresh_token"] as? String, "old-refresh")
        XCTAssertEqual(refresh["client_secret"] as? String, "test-secret")
    }

    @MainActor
    func testARefreshStillRunningWhenTheProfileChangesKeepsTheNewPair() async throws {
        let stub = TraktTestTransport()
        stub.tokenGate = DispatchSemaphore(value: 0)
        stub.handler = { request in
            switch request.url?.path {
            case "/oauth/token":
                return (200, #"{"access_token":"new-access","refresh_token":"new-refresh","token_type":"bearer","expires_in":86400}"#, [:])
            default: return (200, "{}", [:])
            }
        }
        TraktStubProtocol.transport = stub
        let vault = makeVault()
        defer { _ = vault.keychain.deleteAllItems() }
        let old = TraktTokens(accessToken: "old-access", refreshToken: "old-refresh", expiresAt: Date().addingTimeInterval(86_400))
        XCTAssertTrue(vault.write(old, scope: "scope-a"))
        let session = TraktSession(scope: "scope-a", tokens: old, vault: vault, client: client())
        let refresh = Task { try await session.refresh() }
        // Wait until the refresh is with Trakt, then close while it waits.
        await Task.detached { stub.waitForTokenRequest() }.value
        // Another profile became active, which closes this one's session.
        session.close()
        stub.tokenGate?.signal()
        do {
            _ = try await refresh.value
            XCTFail("A closed session doesn't hand out tokens")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(vault.read(scope: "scope-a")?.refreshToken, "new-refresh",
                       "Trakt already replaced the old pair, so the new one is kept for this profile")
        XCTAssertFalse(stub.requests.contains { $0.url?.path == "/oauth/revoke" })
    }

    @MainActor
    func testARefreshStillRunningAfterDisconnectEndsTheNewGrant() async throws {
        let stub = TraktTestTransport()
        stub.tokenGate = DispatchSemaphore(value: 0)
        stub.handler = { request in
            switch request.url?.path {
            case "/oauth/token":
                return (200, #"{"access_token":"new-access","refresh_token":"new-refresh","token_type":"bearer","expires_in":86400}"#, [:])
            default: return (200, "{}", [:])
            }
        }
        TraktStubProtocol.transport = stub
        let vault = makeVault()
        defer { _ = vault.keychain.deleteAllItems() }
        let old = TraktTokens(accessToken: "old-access", refreshToken: "old-refresh", expiresAt: Date().addingTimeInterval(86_400))
        XCTAssertTrue(vault.write(old, scope: "scope-a"))
        let session = TraktSession(scope: "scope-a", tokens: old, vault: vault, client: client())
        let refresh = Task { try await session.refresh() }
        await Task.detached { stub.waitForTokenRequest() }.value
        // Disconnect deletes the sign-in, then closes the session.
        XCTAssertTrue(vault.delete(scope: "scope-a"))
        session.close()
        stub.tokenGate?.signal()
        _ = try? await refresh.value
        XCTAssertNil(vault.read(scope: "scope-a"), "Disconnect isn't undone")
        XCTAssertTrue(stub.requests.contains { $0.url?.path == "/oauth/revoke" })
    }

    @MainActor
    func testATokenNearExpiryRefreshesFirstAndARefusedRefreshEndsTheSignIn() async throws {
        let stub = TraktTestTransport()
        stub.handler = { request in
            request.url?.path == "/oauth/token" ? (401, #"{"error":"invalid_grant"}"#, [:]) : (200, "{}", [:])
        }
        TraktStubProtocol.transport = stub
        let vault = makeVault()
        defer { _ = vault.keychain.deleteAllItems() }
        let expiring = TraktTokens(accessToken: "a", refreshToken: "r", expiresAt: Date().addingTimeInterval(60))
        let client = client()
        let session = TraktSession(scope: "scope-a", tokens: expiring, vault: vault, client: client)
        do {
            _ = try await session.authorised { try await client.activities(token: $0) }
            XCTFail("Expected the sign-in to end")
        } catch { XCTAssertEqual(error as? TraktFailure, .signInExpired) }
        XCTAssertEqual(stub.requests.map { $0.url?.path ?? "" }, ["/oauth/token"], "The expiring token is never sent")
    }

    // MARK: Keychain

    func testEachScopeKeepsItsOwnSignInAndDisconnectingClearsOnlyItsOwn() {
        let vault = makeVault()
        defer { _ = vault.keychain.deleteAllItems() }
        let first = TraktTokens(accessToken: "a1", refreshToken: "r1", expiresAt: Date(timeIntervalSince1970: 1))
        let second = TraktTokens(accessToken: "a2", refreshToken: "r2", expiresAt: Date(timeIntervalSince1970: 2))
        XCTAssertTrue(vault.write(first, scope: "server|user|profile-a"))
        XCTAssertNil(vault.read(scope: "server|user|profile-b"), "Another profile doesn't see the sign-in")
        XCTAssertTrue(vault.write(second, scope: "server|user|profile-b"))
        XCTAssertEqual(vault.read(scope: "server|user|profile-a"), first)
        XCTAssertEqual(vault.read(scope: "server|user|profile-b"), second)
        XCTAssertTrue(vault.delete(scope: "server|user|profile-a"))
        XCTAssertNil(vault.read(scope: "server|user|profile-a"))
        XCTAssertEqual(vault.read(scope: "server|user|profile-b"), second)
        XCTAssertNotEqual(TraktTokenVault.key("x"), "vivid.simkl.tokens.v1.x", "Trakt never shares Simkl's items")
    }

    // MARK: Request bodies

    func testIDsAreNumbersWhereTraktWantsThemAndMatchWithoutAContradiction() {
        let ids = TraktIDs(tmdb: "00123", imdb: " tt0903747 ", tvdb: "0")
        XCTAssertEqual(ids.tmdb, 123)
        XCTAssertEqual(ids.imdb, "tt0903747")
        XCTAssertNil(ids.tvdb)
        XCTAssertEqual(ids.payload["tmdb"] as? Int, 123)
        XCTAssertTrue(ids.matches(TraktIDs(imdb: "tt0903747")))
        XCTAssertFalse(ids.matches(TraktIDs(tmdb: "123", imdb: "tt1111111")), "A contradicting ID is a different title")
        XCTAssertFalse(ids.matches(TraktIDs(tvdb: "81189")), "No shared ID is no match")
        XCTAssertTrue(TraktIDs(trakt: 7, tmdb: "1").matches(TraktIDs(trakt: 7, tmdb: "2")), "Trakt's own ID decides")
        XCTAssertEqual(TraktIDs(json: ["trakt": 16, "slug": "x", "tmdb": 1396, "imdb": "tt0903747", "tvdb": NSNull()]),
                       TraktIDs(trakt: 16, tmdb: "1396", imdb: "tt0903747"))
    }

    func testHistorySendsShowIDsWithSeasonAndEpisodeAndNeverTitles() throws {
        let movie = TraktHistoryEntry(ids: TraktIDs(tmdb: "27205", imdb: "tt1375666"), season: nil, episode: nil,
                                      watchedAt: "2026-12-01T10:00:00Z")
        let episode = TraktHistoryEntry(ids: TraktIDs(tmdb: "1396", tvdb: "81189"), season: 2, episode: 5,
                                        watchedAt: "2026-12-01T11:00:00Z")
        let body = TraktClient.historyBody([movie, episode])
        let movies = try XCTUnwrap(body["movies"] as? [[String: Any]])
        let shows = try XCTUnwrap(body["shows"] as? [[String: Any]])
        XCTAssertEqual(movies.first?["watched_at"] as? String, "2026-12-01T10:00:00Z")
        XCTAssertEqual((movies.first?["ids"] as? [String: Any])?["tmdb"] as? Int, 27205)
        XCTAssertEqual((shows.first?["ids"] as? [String: Any])?["tvdb"] as? Int, 81189)
        let season = try XCTUnwrap((shows.first?["seasons"] as? [[String: Any]])?.first)
        XCTAssertEqual(season["number"] as? Int, 2)
        let sent = try XCTUnwrap((season["episodes"] as? [[String: Any]])?.first)
        XCTAssertEqual(sent["number"] as? Int, 5)
        XCTAssertEqual(sent["watched_at"] as? String, "2026-12-01T11:00:00Z")
        XCTAssertNil(movies.first?["title"])
        XCTAssertNil(shows.first?["title"])
        XCTAssertNil(shows.first?["watched_at"])
    }

    func testALostHistoryReplyIsNeverSentAgainButANeverSentBatchIs() async throws {
        let entries = [
            TraktHistoryEntry(ids: TraktIDs(tmdb: "1"), season: nil, episode: nil, watchedAt: "a"),
            TraktHistoryEntry(ids: TraktIDs(tvdb: "3"), season: 1, episode: 1, watchedAt: "c"),
        ]
        let stub = TraktTestTransport()
        stub.handler = { _ in (201, "{}", [:]) }
        TraktStubProtocol.transport = stub
        // The connection broke after the batch may have reached Trakt.
        stub.failure = URLError(.timedOut)
        let lost = try await client().addHistory(entries, token: "token")
        XCTAssertEqual(lost, TraktHistoryResult(accepted: [0, 1], unconfirmed: 2),
                       "Reported as unconfirmed rather than sent twice")
        // Offline: the batch never left the device, so it's retried later.
        stub.failure = URLError(.notConnectedToInternet)
        do {
            _ = try await client().addHistory(entries, token: "token")
            XCTFail("Expected unavailable")
        } catch { XCTAssertEqual(error as? TraktFailure, .unavailable) }
        // Other writes stay retryable after any transport failure.
        stub.failure = URLError(.timedOut)
        do {
            _ = try await client().addToWatchlist([TraktListItem(kind: .movie, ids: TraktIDs(tmdb: "1"))], token: "token")
            XCTFail("Expected unavailable")
        } catch { XCTAssertEqual(error as? TraktFailure, .unavailable) }
    }

    func testHistoryRetriesOnlyNotFoundEntriesAndReportsWhatTraktDidntCount() throws {
        let entries = [
            TraktHistoryEntry(ids: TraktIDs(tmdb: "1"), season: nil, episode: nil, watchedAt: "a"),
            TraktHistoryEntry(ids: TraktIDs(tmdb: "2"), season: nil, episode: nil, watchedAt: "b"),
            TraktHistoryEntry(ids: TraktIDs(tvdb: "3"), season: 1, episode: 1, watchedAt: "c"),
        ]
        let partial = try TraktClient.historyResult(["added": ["movies": 1, "episodes": 1],
            "not_found": ["movies": [["ids": ["tmdb": 2]]], "shows": [], "seasons": [], "episodes": []]], entries: entries)
        XCTAssertEqual(partial, TraktHistoryResult(accepted: [0, 2], unconfirmed: 0))
        let short = try TraktClient.historyResult(["added": ["movies": 2, "episodes": 0], "not_found": [String: Any]()],
                                                  entries: entries)
        XCTAssertEqual(short, TraktHistoryResult(accepted: [0, 1, 2], unconfirmed: 1),
                       "Accepted but not counted: reported, not sent again")
        let stranger = try TraktClient.historyResult(["added": ["movies": 2, "episodes": 1],
            "not_found": ["movies": [["ids": ["tmdb": 999]]]]], entries: entries)
        XCTAssertEqual(stranger.unconfirmed, 1)
        XCTAssertThrowsError(try TraktClient.historyResult(["not_found": [String: Any]()], entries: entries))
        XCTAssertThrowsError(try TraktClient.historyResult(["added": [String: Any](), "not_found": ["movies": "x"]], entries: entries))
    }

    func testWatchlistWritesSendOnlyIDsAndConfirmFromNotFound() throws {
        let items = [TraktListItem(kind: .movie, ids: TraktIDs(tmdb: "27205")),
                     TraktListItem(kind: .show, ids: TraktIDs(trakt: 1390, tvdb: "121361"))]
        let body = TraktClient.listBody(items)
        XCTAssertEqual((body["movies"] as? [[String: Any]])?.first?["ids"] as? [String: Int], ["tmdb": 27205])
        XCTAssertEqual((body["shows"] as? [[String: Any]])?.first?["ids"] as? [String: Int], ["trakt": 1390, "tvdb": 121361])
        XCTAssertEqual(try TraktClient.listResult(["added": ["movies": 1, "shows": 1], "not_found": ["movies": [], "shows": []]],
                                                  items: items, key: "added"), [0, 1])
        XCTAssertEqual(try TraktClient.listResult(["deleted": ["movies": 0, "shows": 1], "not_found": ["movies": [["ids": ["tmdb": 27205]]]]],
                                                  items: items, key: "deleted"), [1])
        XCTAssertThrowsError(try TraktClient.listResult(["deleted": [String: Any]()], items: items, key: "added"))
    }

    func testWatchlistParsingNeedsTraktIDsAndAcceptsAnEmptyList() throws {
        let rows: [[String: Any]] = [
            ["rank": 1, "listed_at": "2026-12-01T00:00:00.000Z", "type": "movie",
             "movie": ["title": "Inception", "year": 2010, "ids": ["trakt": 16662, "slug": "inception-2010", "imdb": "tt1375666", "tmdb": 27205]]],
            ["type": "season", "season": ["number": 1, "ids": ["trakt": 1]]],
        ]
        let items = try TraktClient.parseWatchlist(rows, kind: .movie)
        XCTAssertEqual(items.count, 1, "Only rows of the requested kind are read")
        XCTAssertEqual(items.first?.key, "movie:16662")
        XCTAssertEqual(items.first?.ids.tmdb, 27205)
        XCTAssertNotEqual(TraktWatchlistItem.key(kind: .movie, trakt: 1), TraktWatchlistItem.key(kind: .show, trakt: 1))
        for empty: Any? in [nil, NSNull(), [Any]()] { XCTAssertTrue(try TraktClient.parseWatchlist(empty, kind: .show).isEmpty) }
        XCTAssertThrowsError(try TraktClient.parseWatchlist([["type": "show", "show": ["ids": ["tmdb": 1]]]], kind: .show))
        XCTAssertThrowsError(try TraktClient.parseWatchlist(["movies": []], kind: .movie))
    }

    func testActivitiesOnlyNoticeWatchlistChanges() throws {
        let old = try TraktActivities(json: ["all": "1", "movies": ["watched_at": "1", "watchlisted_at": "1"],
                                             "shows": ["watchlisted_at": "1"], "watchlist": ["updated_at": "1"]])
        let watched = try TraktActivities(json: ["all": "2", "movies": ["watched_at": "2", "watchlisted_at": "1"],
                                                 "shows": ["watchlisted_at": "1"], "watchlist": ["updated_at": "1"]])
        let removed = try TraktActivities(json: ["all": "3", "movies": ["watchlisted_at": "1"],
                                                 "shows": ["watchlisted_at": "1"], "watchlist": ["updated_at": "3"]])
        XCTAssertFalse(watched.watchlistMoved(since: old))
        XCTAssertTrue(removed.watchlistMoved(since: old))
        XCTAssertTrue(try TraktActivities(json: ["all": "4"]).watchlistMoved(since: old), "No stamps means read it every time")
        XCTAssertThrowsError(try TraktActivities(json: ["all": 4]))
        XCTAssertThrowsError(try TraktActivities(json: nil))
    }

    // MARK: Transport and errors

    func testErrorStatusesMapToClearFailures() {
        XCTAssertEqual(TraktClient.failure(status: 401, retryAfter: nil), .unauthorised)
        XCTAssertEqual(TraktClient.failure(status: 403, retryAfter: nil), .forbidden)
        XCTAssertEqual(TraktClient.failure(status: 420, retryAfter: nil), .accountLimit)
        XCTAssertEqual(TraktClient.failure(status: 423, retryAfter: nil), .locked)
        XCTAssertEqual(TraktClient.failure(status: 429, retryAfter: 30), .rateLimited(retryAfter: 30))
        XCTAssertEqual(TraktClient.failure(status: 404, retryAfter: nil), .invalidResponse)
        for status in [500, 502, 503, 504, 520, 522] {
            XCTAssertEqual(TraktClient.failure(status: status, retryAfter: nil), .unavailable)
        }
    }

    func testRequestsCarryTraktHeadersAndFollowWatchlistPages() async throws {
        let stub = TraktTestTransport()
        stub.handler = { request in
            let page = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "page" }?.value
            let id = page == "1" ? 1 : 2
            return (200, #"[{"type":"show","show":{"title":"S","ids":{"trakt":\#(id)}}}]"#, ["X-Pagination-Page-Count": "2"])
        }
        TraktStubProtocol.transport = stub
        let items = try await client().watchlist(.show, token: "token")
        XCTAssertEqual(items.map(\.trakt), [1, 2])
        let request = try XCTUnwrap(stub.requests.first)
        XCTAssertEqual(request.url?.host, "api.trakt.tv")
        XCTAssertEqual(request.url?.path, "/sync/watchlist/shows")
        XCTAssertEqual(request.value(forHTTPHeaderField: "trakt-api-version"), "2")
        XCTAssertEqual(request.value(forHTTPHeaderField: "trakt-api-key"), "test-client")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
        XCTAssertTrue(request.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Vivid/") == true)
        XCTAssertNil(request.value(forHTTPHeaderField: "trakt-api-secret"))
        XCTAssertFalse(request.url?.absoluteString.contains("test-secret") == true, "The secret never goes in a URL")
    }

    func testRateLimitsWaitBrieflyOrEndTheCheckAndOtherFailuresAreReported() async throws {
        let stub = TraktTestTransport()
        var calls = 0
        stub.handler = { request in
            calls += 1
            switch request.url?.path {
            case "/sync/last_activities": return calls == 1 ? (429, "{}", ["Retry-After": "1"]) : (200, #"{"all":"x"}"#, [:])
            case "/users/settings": return (429, "{}", ["Retry-After": "30"])
            case "/sync/watchlist": return (420, "{}", ["X-Account-Limit": "100"])
            case "/sync/history": return (423, "{}", [:])
            default: return (503, "", [:])
            }
        }
        TraktStubProtocol.transport = stub
        let client = client()
        let activities = try await client.activities(token: "t")
        XCTAssertEqual(activities.all, "x", "A short Retry-After is waited out and the request sent again")
        XCTAssertEqual(stub.requests.count, 2)
        do { _ = try await client.accountID(token: "t"); XCTFail("Expected a rate limit") }
        catch { XCTAssertEqual(error as? TraktFailure, .rateLimited(retryAfter: 30)) }
        XCTAssertEqual(stub.requests.count, 3, "A long wait ends the check instead of looping")
        do { _ = try await client.addToWatchlist([TraktListItem(kind: .movie, ids: TraktIDs(tmdb: "1"))], token: "t"); XCTFail() }
        catch { XCTAssertEqual(error as? TraktFailure, .accountLimit) }
        do {
            _ = try await client.addHistory([TraktHistoryEntry(ids: TraktIDs(tmdb: "1"), season: nil, episode: nil, watchedAt: "a")], token: "t")
            XCTFail()
        } catch { XCTAssertEqual(error as? TraktFailure, .locked) }
        do { _ = try await client.watchlist(.movie, token: "t"); XCTFail() }
        catch { XCTAssertEqual(error as? TraktFailure, .unavailable) }
    }

    // MARK: Watchlist rules

    func testWatchlistPolicy() {
        typealias P = TraktWatchlistPolicy
        // The first sync combines both lists.
        XCTAssertEqual(P.action(local: true, remote: false, sendable: true, started: false, previousLocal: nil, previousRemote: nil), .addRemote)
        XCTAssertEqual(P.action(local: true, remote: false, sendable: false, started: false, previousLocal: nil, previousRemote: nil), .none)
        XCTAssertEqual(P.action(local: false, remote: true, sendable: true, started: false, previousLocal: nil, previousRemote: nil), .addLocal)
        XCTAssertEqual(P.action(local: true, remote: true, sendable: true, started: false, previousLocal: nil, previousRemote: nil), .none)
        // A removal in Vivid always goes to Trakt: it never touches history.
        XCTAssertEqual(P.action(local: false, remote: true, sendable: true, started: true, previousLocal: true, previousRemote: true), .removeRemote)
        // A removal on Trakt comes back only while the title is unstarted.
        XCTAssertEqual(P.action(local: true, remote: false, sendable: true, started: false, previousLocal: true, previousRemote: true), .removeLocal)
        XCTAssertEqual(P.action(local: true, remote: false, sendable: true, started: true, previousLocal: true, previousRemote: true), .none,
                       "Trakt takes a watched title off its watchlist by itself")
        XCTAssertEqual(P.action(local: false, remote: true, sendable: true, started: false, previousLocal: false, previousRemote: false), .addLocal)
        XCTAssertEqual(P.action(local: true, remote: false, sendable: true, started: false, previousLocal: false, previousRemote: false), .addRemote)
        // Vivid's own add isn't repeated while Trakt catches up.
        XCTAssertEqual(P.action(local: true, remote: false, sendable: true, started: false, previousLocal: true, previousRemote: false), .none)
        // Changes on both sides at once leave things as they are.
        XCTAssertEqual(P.action(local: false, remote: false, sendable: true, started: false, previousLocal: true, previousRemote: true), .none)
        XCTAssertEqual(P.action(local: true, remote: true, sendable: true, started: false, previousLocal: false, previousRemote: false), .none)
    }

    func testAWatchlistReplyMissingMostTitlesIsReadAgain() {
        let forty = Set((1...40).map { "movie:\($0)" })
        XCTAssertTrue(TraktRemovalCheck.isSuspicious(expected: forty, present: []))
        XCTAssertTrue(TraktRemovalCheck.isSuspicious(expected: ["movie:1"], present: []))
        XCTAssertTrue(TraktRemovalCheck.isSuspicious(expected: forty, present: Set((1...29).map { "movie:\($0)" })))
        XCTAssertFalse(TraktRemovalCheck.isSuspicious(expected: forty, present: Set((1...30).map { "movie:\($0)" })))
        XCTAssertFalse(TraktRemovalCheck.isSuspicious(expected: forty, present: forty))
        let shows = Set((1...30).map { "show:\($0)" })
        XCTAssertTrue(TraktRemovalCheck.isSuspicious(expected: shows.union((1...10).map { "movie:\($0)" }), present: shows),
                      "Each type is judged alone")
        XCTAssertFalse(TraktRemovalCheck.isSuspicious(expected: [], present: []), "Nothing confirmed, nothing missing")
    }

    func testASeriesWithAnyEpisodeWatchedCountsAsStarted() throws {
        func season(_ json: String) throws -> SeasonUserData {
            try JSONDecoder().decode(SeasonUserData.self, from: Data(json.utf8))
        }
        XCTAssertFalse(TraktWatchlistPolicy.seriesStarted([]))
        XCTAssertFalse(TraktWatchlistPolicy.seriesStarted([try season(#"{"played":false,"watchedCount":0,"unplayedCount":8}"#)]))
        XCTAssertTrue(TraktWatchlistPolicy.seriesStarted([try season(#"{"played":false}"#)]),
                      "No counts (Emby's seasons): unknown, so the series stays on the watchlist")
        XCTAssertTrue(TraktWatchlistPolicy.seriesStarted([nil]))
        XCTAssertTrue(TraktWatchlistPolicy.seriesStarted([try season(#"{"played":false,"watchedCount":1}"#)]),
                      "One episode watched: Trakt drops the show, but it stays on the Vivid watchlist")
        XCTAssertTrue(TraktWatchlistPolicy.seriesStarted([try season(#"{"played":false,"inProgressCount":1}"#)]))
        XCTAssertTrue(TraktWatchlistPolicy.seriesStarted([nil, try season(#"{"played":true}"#)]))
    }

    // MARK: Helpers

    private func client(id: String = "test-client", secret: String? = "test-secret") -> TraktClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TraktStubProtocol.self]
        return TraktClient(configuration: configuration, clientID: id, clientSecret: secret)
    }

    private func makeVault() -> TraktTokenVault {
        TraktTokenVault(keychain: SharedKeychain(service: "vivid.test.trakt.\(UUID().uuidString)", accessGroup: nil))
    }
}

private final class TraktTestTransport: @unchecked Sendable {
    var handler: ((URLRequest) -> (Int, String, [String: String]))!
    var requests: [URLRequest] = []
    /// Each request's JSON body, in order. URLProtocol only sees it as a stream.
    var bodies: [[String: Any]?] = []
    /// Fails every request at the transport level instead of answering.
    var failure: URLError?
    /// Seconds each answer waits, to keep a request in flight.
    var delay: TimeInterval = 0
    /// Holds `/oauth/token` answers until the test signals it.
    var tokenGate: DispatchSemaphore?
    /// Signalled when a `/oauth/token` request arrives.
    let tokenArrived = DispatchSemaphore(value: 0)

    /// Blocks its thread until the refresh reaches the stub, or 5 seconds.
    func waitForTokenRequest() {
        _ = tokenArrived.wait(timeout: .now() + 5)
    }
}

private final class TraktStubProtocol: URLProtocol {
    // Each test sets this before its first request and reads it once its
    // requests have finished, so URLSession orders every access to it.
    nonisolated(unsafe) static var transport: TraktTestTransport!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let transport = Self.transport!
        transport.requests.append(request)
        transport.bodies.append(Self.body(of: request).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        if transport.delay > 0 { Thread.sleep(forTimeInterval: transport.delay) }
        if request.url?.path == "/oauth/token", let gate = transport.tokenGate {
            transport.tokenArrived.signal()
            gate.wait()
        }
        if let failure = transport.failure {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        let (status, body, headers) = transport.handler(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                            headerFields: headers.merging(["Content-Type": "application/json"]) { current, _ in current })!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    private static func body(of request: URLRequest) -> Data? {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
